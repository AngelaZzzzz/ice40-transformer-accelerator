////////////////////////////////////////////////////////////////////////////////
// softmax_unit
//   SOFTMAX execution unit using the exp and reciprocal tables
////////////////////////////////////////////////////////////////////////////////

// Bit-exact with softmax() in model/ref_int.py, in place on the C = 16
// scores s_j = vr[8dst + j], k = shift, positions j <= pos valid:
//   m     = max of the valid s_j
//   idx_j = d_j if k = 0, else (d_j + 2^(k-1)) >> k, with d_j = m - s_j,
//           clipped to 255
//   e_j   = E[idx_j] (exp_lut.mem) if valid, else 0
//   total = sum of e_j;  b = floor(log2(total))
//   r     = R[(total >> (b - 8)) & 255]                 (recip_lut.mem)
//   vr[8dst + j] = min((e_j * r + 2^(b-1)) >> b, 32767) if valid, else 0
// total >= E[0] = 32767 (the maximum has d = 0), so 14 <= b <= 18.
//
// Phases, each reading the scores once (no score storage):
//   MAX   running maximum of the valid scores, one read every other
//         cycle (see stages 2 and 3)
//   EXP   table lookups, summed into total
//   RCP   b, then the reciprocal address and rounding constant (4 cycles)
//   OUT   table lookups again, e * r on lane 0 (borrowed through l0_*),
//         round, shift, clamp, write back in place
// Element pipeline, stage n = n cycles after the read address:
//   1   ra_data valid; MAX: s_q <= s; EXP and OUT: d_q <= (m + rk) - s,
//       rk = 2^(k-1) or 0, with m + rk kept in mrk beside m
//   2   MAX: compare s_q with m into upd; EXP and OUT:
//       exp_addr <= clip(idx)
//   3   MAX: if upd, m and mrk take the score; EXP and OUT: table read
//   4   exp_data valid; EXP: add to total; OUT: e_q <= e or 0
//   5   OUT: drive lane 0 with e_q and r
//   8   l0_acc valid; shift right by b - 1
//   9   add 1, shift right by 1
//   10  clamp into the write register; the write happens in stage 11
// Rounding: since b >= 1, (y + 2^(b-1)) >> b equals ((y >> (b-1)) + 1) >> 1
// for every y >= 0, which needs no rounding constant. e <= 32767 and
// r <= 32704 (recip_lut.mem), so y = e * r < 2^30. Because b is one
// of 14..18, every shift by b (or b - 8 for the table address) is a
// 5-way case instead of a general shifter. b <= 18 relies on C = 16:
// total <= 16 x 32767 < 2^19.
//
// Reads in OUT run ahead of the in-place writes, so every score is read
// before it is overwritten. About 4C + 20 cycles (84 for C = 16).
//
// MAX issues a read only when ph = 0, every other cycle, so the compare
// (stage 2) and the update of m (stage 3) each get a full cycle: the
// next score reaches its compare in the cycle after m is updated. In one
// cycle, the 17-bit compare plus the enable of all 34 m_n and mrk
// flip-flops missed 48 MHz by 2.9 ns.
// Every shared output (ra_addr, w_*, l0_*) is 0 while unused (OR-bus,
// spec section 1); done pulses one cycle after the last write.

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
        S_MAXW,     // two cycles for the last maximum update (stage 3)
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
    logic        ph;          // MAX: read when 0, every other cycle

    // Element pipeline per stage: element index at stage 1; valid
    // (j <= pos), last and pass bits
    logic [7:0]  j1;
    // syn_preserve keeps s_q local: without it synthesis merged s_q with
    // MATVEC's identical copy of ra_data, 5.6 ns of routing away.
    (* syn_preserve = 1 *) logic signed [15:0] s_q;
    // Read and write addresses are counted, so no adder on instr.dst
    // drives the shared vector-register address buses.
    logic [9:0]  ra_ptr, wa_ptr;
    logic [10:1] vl, lst, mv, ev, ov;

    logic signed [15:0] m_n;      // ~m, the bitwise complement of the maximum
    logic        take_first, take_cand;
    logic        upd;         // stage 3: the score is the new maximum
    logic signed [15:0] s_q2; // the score, at stage 3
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
    assign issue  = (state == S_MAX && !ph) || state == S_EXP ||
                    state == S_OUT;

    function automatic logic [4:0] flog2(input logic [19:0] v);
        logic [4:0] r;
        r = '0;
        for (int k = 0; k < 20; k++)
            if (v[k]) r = 5'(k);
        return r;
    endfunction

    // Table index from dr = d + rk (stage 1): dr >>> k clipped to 0..255.
    // The clip tests need no shift: dr >>> k < 0 iff dr < 0, and for
    // dr >= 0, dr >>> k > 255 iff dr has a 1 at bit k + 8 or above (ovm).
    // Only 8 bits of the shift are kept, so the shift and the tests run in
    // parallel.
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
                S_MAX:
                    if (!ph) begin
                        i <= i + 8'd1;
                        if (i == last_i) begin
                            i     <= '0;
                            state <= S_MAXW;
                        end
                    end
                S_MAXW:
                    if (!ph) state <= S_EXP;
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
        if (go || (state == S_MAX && !ph && i == last_i)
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
            mv  <= {mv[9:1],  state == S_MAX && !ph};
            ev  <= {ev[9:1],  state == S_EXP};
            ov  <= {ov[9:1],  state == S_OUT};
            vl  <= {vl[9:1],  issue && i <= 8'(pos)};
            lst <= {lst[9:1], issue && i == last_i};
        end

    // ph toggles every cycle from 0 in the first MAX cycle; MAX issues
    // when it is 0, and S_MAXW lasts until it is 0 again (2 cycles).
    always_ff @(posedge clk)
        if (go) ph <= 1'b0;
        else    ph <= ~ph;

    always_ff @(posedge clk) begin
        j1  <= i;
        s_q <= $signed(ra_data);
    end

    // The rounding constant of the table index, fixed per instruction
    always_ff @(posedge clk)
        k_q <= instr.shift;

    // 256 << k wraps to 0 for k >= 10, giving ovm = 0: d + rk < 2^17
    // never reaches 256 << k there, so the index never clips high.
    always_ff @(posedge clk)
        ovm <= ~((18'd256 << k_q) - 18'd1);

    always_ff @(posedge clk)
        rnd_k <= (instr.shift == 4'd0) ? 15'd0
                                       : 15'd1 << (instr.shift - 4'd1);

    // Compare in stage 2, from the registered score s_q; update in stage 3
    // from the registered result upd, so the shared enable of m_n and mrk
    // starts at one flip-flop. Scores arrive every other cycle, so each
    // compare sees the update of the score before it. S_MAXW holds the
    // first EXP read until the cycle after the last update, when the
    // first EXP element reads mrk in its stage 1.
    // The maximum is held complemented, m_n = ~m = -m - 1, so the compare
    // is a plain add on the carry chain with no inverting LUTs ahead of it:
    // s + m_n = s - m - 1, which lies in [-65536, 65534] and fits 17 bits,
    // and s > m exactly when that sum is >= 0, i.e. bit 16 is clear.
    // take_first and take_cand are the stage-2 qualifiers, registered from
    // their stage-1 terms so only one LUT follows the sign bit.
    always_ff @(posedge clk) begin
        take_first <= mv[1] && j1 == 8'd0;
        take_cand  <= mv[1] && vl[1];
    end

    assign s_plus_mn = {s_q[15], s_q} + {m_n[15], m_n};

    always_ff @(posedge clk) begin
        upd  <= take_first || (take_cand && !s_plus_mn[16]);
        s_q2 <= s_q;
    end

    always_ff @(posedge clk)
        if (upd) begin
            m_n <= ~s_q2;
            mrk <= 18'(s_q2) + $signed({3'b000, rnd_k});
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

    // Stages 8 and 9: e * r >= 0, so a logical shift is exact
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
        else if (state == S_RCP)
            case (n)
                2'd0: b <= flog2(total);
                2'd1:
                    case (b)
                        5'd14:   rcp_addr <= 8'(total >> 6);
                        5'd15:   rcp_addr <= 8'(total >> 7);
                        5'd16:   rcp_addr <= 8'(total >> 8);
                        5'd17:   rcp_addr <= 8'(total >> 9);
                        default: rcp_addr <= 8'(total >> 10);  // b = 18
                    endcase
                2'd2: ;                         // table read
                2'd3: r_q <= rcp_data;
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
            if (!vl[10])            wd <= 16'd0;
            else if (t9 > 18'd32767) wd <= 16'h7FFF;
            else                    wd <= t9[15:0];
        end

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
