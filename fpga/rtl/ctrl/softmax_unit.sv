////////////////////////////////////////////////////////////////////////////////
// softmax_unit
//   SOFTMAX execution unit, bit-exact with softmax() in
//   model/ref_int.py, in place on the C = 16 scores; positions after
//   pos become 0. The scores are read three times instead of stored:
//   MAX finds the maximum, EXP sums exp-table entries, RCP looks up
//   the reciprocal of the sum, and OUT multiplies each entry by it on
//   borrowed lane 0 and rounds. The sum's exponent b is 14 to 18 for
//   C = 16, so shifts by b are 5-way cases. About 3C + 20 cycles.
//   Shared outputs are 0 when unused (OR-bus, spec section 1).
////////////////////////////////////////////////////////////////////////////////

module softmax_unit
    import gpt_pkg::*;
    (input  logic        clk,
     input  logic        rst,
     input  instr_t      instr,
     input  logic [4:0]  letter,
     input  logic [3:0]  pos,
     input  logic        start,
     output logic        done,
     input  logic [15:0] ra_data,
     input  logic [31:0] l0_acc,
     input  logic [15:0] exp_data,
     input  logic [15:0] rcp_data,
     output logic [9:0]  ra_addr,
     output logic        w_en,
     output logic [9:0]  w_addr,
     output logic [15:0] w_data,
     output logic        l0_req,
     output logic [15:0] l0_a,
     output logic [15:0] l0_b,
     output logic        l0_clr,
     output logic        l0_en,
     output logic [7:0]  exp_addr,
     output logic [7:0]  rcp_addr);

    typedef enum logic [2:0] {
        S_IDLE,
        S_MAX,      // issue reads for the maximum
        S_MAXW,     // one cycle for the last maximum update (stage 2)
        S_EXP,      // issue reads for the sum of exponentials
        S_EXPW,     // wait for the last term of the sum
        S_RCP,      // scalar steps, counted by n
        S_OUT,      // issue reads for the outputs
        S_OUTW      // wait for the last write
    } state_t;

    state_t      state;
    logic        is_sm, go;
    logic [7:0]  i, last_i;
    logic [1:0]  n;
    logic        issue;

    // Element pipeline per stage: element index at stage 1; valid
    // (j <= pos), last and pass bits
    logic [7:0]  j1;
    // syn_preserve: not merged with MATVEC's distant copy of ra_data
    (* syn_preserve = 1 *) logic signed [15:0] s_q;
    // Counted, so no adder drives the shared address buses
    logic [9:0]  ra_ptr, wa_ptr;
    logic [10:1] vl, lst, mv, ev, ov;

    logic signed [15:0] m_n;      // ~m, the bitwise complement of the maximum
    logic        take_first, take_cand;
    logic signed [17:0] mrk;      // m + rk
    logic signed [16:0] s_plus_mn;
    logic signed [17:0] d_q;      // d + rk
    logic [15:0]        e_q;
    logic [19:0]        total;
    logic [4:0]         b;
    logic [15:0]        r_q;
    logic [18:0]        s8;       // l0_acc >> (b - 1)
    logic [17:0]        t9;
    logic [14:0]        rnd_k;
    logic [3:0]         k_q;      // instr.shift, held locally
    logic [17:0]        ovm;      // bits at or above k + 8

    // Write port registers
    logic        wv, wlast;
    logic [15:0] wd;
    logic [7:0]  wcnt;

    always_ff @(posedge clk)
        is_sm <= (instr.op == OP_SOFTMAX);

    assign go     = start && is_sm;
    assign last_i = {instr.cols_m1, 3'b111};
    assign issue  = (state == S_MAX || state == S_EXP || state == S_OUT);

    function automatic logic [4:0] flog2(input logic [19:0] v);
        logic [4:0] r;
        r = '0;
        for (int k = 0; k < 20; k++)
            if (v[k]) r = 5'(k);
        return r;
    endfunction

    // dr >>> k clipped to 0..255; the clip tests (sign, ovm) need no shift
    function automatic logic [7:0] exp_index(input logic signed [17:0] dr,
                                             input logic [3:0] k,
                                             input logic [17:0] ovm);
        if (dr[17])                    return 8'd0;
        else if ((dr & ovm) != '0)     return 8'd255;
        else                           return 8'(dr >> k);
    endfunction

    // ---------------------------------------------------------------------
    // Control
    // ---------------------------------------------------------------------

    always_ff @(posedge clk)
        if (rst) begin
            state <= S_IDLE;
            i     <= '0;
            n     <= '0;
        end else
            case (state)
                S_IDLE:
                    if (go) begin
                        i     <= '0;
                        state <= S_MAX;
                    end
                S_MAX: begin
                    i <= i + 8'd1;
                    if (i == last_i) begin
                        i     <= '0;
                        state <= S_MAXW;
                    end
                end
                S_MAXW:
                    state <= S_EXP;
                S_EXP: begin
                    i <= i + 8'd1;
                    if (i == last_i) state <= S_EXPW;
                end
                S_EXPW:
                    if (ev[4] && lst[4]) begin
                        n     <= '0;
                        state <= S_RCP;
                    end
                S_RCP: begin
                    n <= n + 2'd1;
                    if (n == 2'd3) begin
                        i     <= '0;
                        state <= S_OUT;
                    end
                end
                S_OUT: begin
                    i <= i + 8'd1;
                    if (i == last_i) state <= S_OUTW;
                end
                S_OUTW:
                    if (wv && wlast) state <= S_IDLE;
                default: state <= S_IDLE;
            endcase

    // ra_ptr = 8 dst + i whenever issue = 1: it reloads wherever i is
    // cleared and counts with i while reads issue.
    always_ff @(posedge clk)
        if (go || (state == S_MAX && i == last_i)
               || (state == S_RCP && n == 2'd3))
            ra_ptr <= {instr.dst, 3'b000};
        else if (issue)
            ra_ptr <= ra_ptr + 10'd1;

    assign ra_addr = issue ? ra_ptr : '0;

    // ---------------------------------------------------------------------
    // Element pipeline
    // ---------------------------------------------------------------------

    always_ff @(posedge clk)
        if (rst) begin
            mv  <= '0;
            ev  <= '0;
            ov  <= '0;
            vl  <= '0;
            lst <= '0;
        end else begin
            mv  <= {mv[9:1],  state == S_MAX};
            ev  <= {ev[9:1],  state == S_EXP};
            ov  <= {ov[9:1],  state == S_OUT};
            vl  <= {vl[9:1],  issue && i <= 8'(pos)};
            lst <= {lst[9:1], issue && i == last_i};
        end

    always_ff @(posedge clk) begin
        j1  <= i;
        s_q <= $signed(ra_data);
    end

    // The rounding constant of the table index, fixed per instruction
    always_ff @(posedge clk)
        k_q <= instr.shift;

    // ovm wraps to 0 for k >= 10, where the index cannot clip high
    always_ff @(posedge clk)
        ovm <= ~((18'd256 << k_q) - 18'd1);

    always_ff @(posedge clk)
        rnd_k <= (instr.shift == 4'd0) ? 15'd0
                                       : 15'd1 << (instr.shift - 4'd1);

    // Maximum in stage 2, held complemented (m_n = ~m) so s > m is the
    // sign of a plain add
    always_ff @(posedge clk) begin
        take_first <= mv[1] && j1 == 8'd0;
        take_cand  <= mv[1] && vl[1];
    end

    assign s_plus_mn = {s_q[15], s_q} + {m_n[15], m_n};

    always_ff @(posedge clk)
        if (take_first || (take_cand && !s_plus_mn[16])) begin
            m_n <= ~s_q;
            mrk <= 18'(s_q) + $signed({3'b000, rnd_k});
        end

    // Stage 1: d = (m + rk) - s
    always_ff @(posedge clk) begin
        d_q <= mrk - 18'($signed(ra_data));
    end

    // Stage 2: table address
    always_ff @(posedge clk)
        if (rst) exp_addr <= '0;
        else     exp_addr <= exp_index(d_q, k_q, ovm);

    // Stage 4: sum, or the multiplicand
    always_ff @(posedge clk) begin
        if (state == S_EXP && i == 8'd0)
            total <= '0;
        else if (ev[4] && vl[4])
            total <= total + 20'(exp_data);
        e_q <= vl[4] ? exp_data : 16'd0;
    end

    // Stage 5: lane 0
    assign l0_req = ov[5];
    assign l0_en  = ov[5];
    assign l0_clr = ov[5];
    assign l0_a   = ov[5] ? e_q : '0;
    assign l0_b   = ov[5] ? r_q : '0;

    // Stages 8 and 9: (y + 2^(b-1)) >> b as ((y >> (b-1)) + 1) >> 1;
    // y = e * r >= 0, so a logical shift is exact
    always_ff @(posedge clk) begin
        case (b)
            5'd14:   s8 <= 19'(l0_acc >> 13);
            5'd15:   s8 <= 19'(l0_acc >> 14);
            5'd16:   s8 <= 19'(l0_acc >> 15);
            5'd17:   s8 <= 19'(l0_acc >> 16);
            default: s8 <= 19'(l0_acc >> 17);       // b = 18
        endcase
        t9 <= 18'((20'(s8) + 20'd1) >> 1);
    end

    // ---------------------------------------------------------------------
    // RCP: scalar steps n = 0 .. 3
    // ---------------------------------------------------------------------

    always_ff @(posedge clk)
        if (rst)
            rcp_addr <= '0;
        else if (state == S_RCP && n == 2'd1)
            case (b)
                5'd14:   rcp_addr <= 8'(total >> 6);
                5'd15:   rcp_addr <= 8'(total >> 7);
                5'd16:   rcp_addr <= 8'(total >> 8);
                5'd17:   rcp_addr <= 8'(total >> 9);
                default: rcp_addr <= 8'(total >> 10);  // b = 18
            endcase

    // b and r_q: no reset, since each is written before it is read
    always_ff @(posedge clk)
        if (state == S_RCP)
            case (n)
                2'd0:    b   <= flog2(total);
                2'd3:    r_q <= rcp_data;
                default: ;
            endcase

    // ---------------------------------------------------------------------
    // Write port
    // ---------------------------------------------------------------------

    always_ff @(posedge clk)
        if (rst) begin
            wv    <= 1'b0;
            wlast <= 1'b0;
        end else begin
            wv    <= ov[10];
            wlast <= ov[10] && lst[10];
        end

    // Write data: no reset, read only while wv is set
    always_ff @(posedge clk)
        if (!vl[10])             wd <= 16'd0;
        else if (t9 > 18'd32767) wd <= 16'h7FFF;
        else                     wd <= t9[15:0];

    always_ff @(posedge clk)
        if (rst || go) begin
            wcnt   <= '0;
            wa_ptr <= {instr.dst, 3'b000};
        end else if (wv) begin
            wcnt   <= wcnt + 8'd1;
            wa_ptr <= wa_ptr + 10'd1;
        end

    assign w_en   = wv;
    assign w_addr = wv ? wa_ptr : '0;
    assign w_data = wv ? wd : '0;

    always_ff @(posedge clk)
        if (rst) done <= 1'b0;
        else     done <= wv && wlast;

endmodule
