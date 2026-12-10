////////////////////////////////////////////////////////////////////////////////
// rmsnorm_unit
//   RMSNORM execution unit, bit-exact with rmsnorm() in
//   model/ref_int.py. SUM squares (x >>> shift) on borrowed lane 0,
//   NORM finds the rsqrt table entry and output shift in 5 steps, and
//   OUT multiplies each x by that entry on lane 0, then rounds, shifts
//   and saturates. About 2C + 16 cycles; src may equal dst. Shared
//   outputs are 0 when unused (OR-bus, spec section 1).
////////////////////////////////////////////////////////////////////////////////

module rmsnorm_unit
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
     input  logic [15:0] lut_data,
     output logic [9:0]  ra_addr,
     output logic        w_en,
     output logic [9:0]  w_addr,
     output logic [15:0] w_data,
     output logic        l0_req,
     output logic [15:0] l0_a,
     output logic [15:0] l0_b,
     output logic        l0_clr,
     output logic        l0_en,
     output logic [7:0]  lut_addr);

    typedef enum logic [2:0] {
        S_IDLE,
        S_SUM,      // issue reads for the sum of squares
        S_SUMW,     // wait for the last square to land
        S_NORM,     // scalar steps, counted by n
        S_OUT,      // issue reads for the outputs
        S_OUTW      // wait for the last write
    } state_t;

    state_t      state;
    logic        is_rn, go;
    logic [7:0]  i, last_i;
    logic [2:0]  n;

    // Element pipeline: valid, last and first bits per stage
    logic [7:1]  sv, sl;      // SUM pass
    logic [8:1]  ov, ol;      // OUT pass
    logic [2:1]  sf;          // SUM pass, first element

    logic signed [15:0] x_q;
    logic [31:0]        sum_q;
    logic [24:0]        ms;
    logic [4:0]         b;
    logic [5:0]         shm1;     // sh - 1
    logic [24:0]        ms_n;     // ms with its leading one at bit 24
    logic [15:0]        r_q;
    logic signed [31:0] s5;
    // syn_preserve: otherwise LSE merges s6 into t6 and computes 3 x s6
    (* syn_preserve = 1 *) logic signed [31:0] s6;
    logic signed [32:0] t6;

    // Write port registers
    logic        wv, wlast;
    logic [15:0] wd;
    logic [7:0]  wcnt;

    always_ff @(posedge clk)
        is_rn <= (instr.op == OP_RMSNORM);

    assign go     = start && is_rn;
    assign last_i = {instr.cols_m1, 3'b111};

    // floor(log2(v)) for v > 0
    function automatic logic [4:0] flog2(input logic [24:0] v);
        logic [4:0] r;
        r = '0;
        for (int k = 0; k < 25; k++)
            if (v[k]) r = 5'(k);
        return r;
    endfunction

    function automatic logic [15:0] sat16(input logic signed [32:0] v);
        if (v > 33'sd32767)       return 16'h7FFF;
        else if (v < -33'sd32768) return 16'h8000;
        else                      return v[15:0];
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
                        state <= S_SUM;
                    end
                S_SUM: begin
                    i <= i + 8'd1;
                    if (i == last_i) state <= S_SUMW;
                end
                S_SUMW:
                    if (sv[5] && sl[5]) begin
                        n     <= '0;
                        state <= S_NORM;
                    end
                S_NORM: begin
                    n <= n + 3'd1;
                    if (n == 3'd4) begin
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

    assign ra_addr = (state == S_SUM || state == S_OUT)
                     ? {instr.src, 3'b000} + {2'b00, i} : '0;

    // ---------------------------------------------------------------------
    // Element pipeline
    // ---------------------------------------------------------------------

    always_ff @(posedge clk)
        if (rst) begin
            sv <= '0;
            sl <= '0;
            sf <= '0;
            ov <= '0;
            ol <= '0;
        end else begin
            sv <= {sv[6:1], state == S_SUM};
            sl <= {sl[6:1], state == S_SUM && i == last_i};
            sf <= {sf[1], state == S_SUM && i == 8'd0};
            ov <= {ov[7:1], state == S_OUT};
            ol <= {ol[7:1], state == S_OUT && i == last_i};
        end

    // Stage 1
    always_ff @(posedge clk)
        x_q <= ov[1] ? $signed(ra_data) : $signed(ra_data) >>> instr.shift;

    // Stage 2: lane 0
    assign l0_req = sv[2] | ov[2];
    assign l0_en  = l0_req;
    assign l0_clr = (sv[2] & sf[2]) | ov[2];
    assign l0_a   = l0_req ? x_q : '0;
    assign l0_b   = sv[2] ? x_q : ov[2] ? r_q : '0;

    // Stages 5 to 8 (OUT), sum capture (SUM). (y + 2^(sh-1)) >>> sh is
    // computed as ((y >>> (sh-1)) + 1) >>> 1, the shift split over two
    // stages since l0_acc arrives from across the device.
    always_ff @(posedge clk) begin
        if (sv[5] && sl[5]) sum_q <= l0_acc;
        s5 <= $signed(l0_acc) >>> {shm1[5:3], 3'b000};
        s6 <= s5 >>> shm1[2:0];
        t6 <= {s6[31], s6[31], s6[31:1]} + {32'd0, s6[0]};
    end

    // ---------------------------------------------------------------------
    // NORM: scalar steps n = 0 .. 4
    // ---------------------------------------------------------------------

    assign ms_n = ms << (5'd24 - b);

    // No reset: each is written before it is read; lut_addr is not shared
    always_ff @(posedge clk)
        if (state == S_NORM)
            case (n)
                3'd0: ms <= (sum_q[31:6] == '0) ? 25'd1 : sum_q[30:6];
                3'd1: b  <= flog2(ms);
                3'd2: begin
                    lut_addr <= {b[0], ms_n[23:17]};
                    shm1     <= 6'd2 + 6'(b >> 1) + 6'(instr.shift)
                                + 6'(instr.flags);
                end
                3'd3: ;                         // table read
                3'd4: r_q <= lut_data;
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
            wv    <= ov[8];
            wlast <= ol[8];
        end

    // Write data: no reset, read only while wv is set
    always_ff @(posedge clk)
        wd <= sat16(t6);

    always_ff @(posedge clk)
        if (rst || go) wcnt <= '0;
        else if (wv)   wcnt <= wcnt + 8'd1;

    assign w_en   = wv;
    assign w_addr = wv ? {instr.dst, 3'b000} + {2'b00, wcnt} : '0;
    assign w_data = wv ? wd : '0;

    always_ff @(posedge clk)
        if (rst) done <= 1'b0;
        else     done <= wv && wlast;

endmodule
