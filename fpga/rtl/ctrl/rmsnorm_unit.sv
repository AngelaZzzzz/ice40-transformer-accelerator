////////////////////////////////////////////////////////////////////////////////
// rmsnorm_unit
//   RMSNORM execution unit using the rsqrt table and lane 0
////////////////////////////////////////////////////////////////////////////////

// Bit-exact with rmsnorm() in model/ref_int.py, for x = vr[8src + i],
// i < C (C = 64 in the program), a = shift, o = flags:
//   ms = max(sum((x >>> a)^2) >> 6, 1)
//   b  = floor(log2(ms)), p = b & 1, e = b >> 1
//   t  = the 7 bits below the leading one of ms
//   r  = RS[128p + t]                               (rsqrt_lut.mem)
//   sh = 3 + e + a + o
//   vr[8dst + i] = sat16((x * r + 2^(sh - 1)) >>> sh)
// src may equal dst: every element is read before it is written.
//
// Three phases:
//   SUM   read x, square (x >>> a) on lane 0, accumulating (C reads)
//   NORM  ms, b, then the table address and sh; read r (5 cycles)
//   OUT   read x again, x * r on lane 0, round, shift, saturate, write
// Lane 0 is borrowed through l0_* (spec section 6); its products land in
// l0_acc 3 cycles after the inputs. Element pipeline, stage n = n cycles
// after the read address:
//   1  ra_data valid; x_q <= ra_data (OUT) or ra_data >>> a (SUM)
//   2  drive lane 0 with x_q
//   5  l0_acc valid; SUM: capture the sum after the last term;
//      OUT: arithmetic shift right by the multiple of 8 in sh - 1
//   6  arithmetic shift right by the rest of sh - 1 (0 to 7)
//   7  round: (s6 >>> 1) + s6[0]
//   8  saturate into the write register; the write happens in stage 9
// About 2C + 16 cycles (144 for C = 64).
//
// Rounding: since sh >= 3, (y + 2^(sh-1)) >>> sh equals
// ((y >>> (sh-1)) + 1) >>> 1 for every integer y, which needs no
// rounding constant and keeps the datapath at 33 bits. Stage 7 computes
// (z + 1) >>> 1 as (z >>> 1) + z[0], the same value for every integer
// z, as one add of two bit vectors: Radiant's LSE synthesized the
// literal ($signed({z[31], z}) + 1) >>> 1 as z + (z >>> 1), three
// times the result (seen on silicon and in LSE's netlist).
//
// The 32-bit lane-0 sum cannot overflow for the program's a = 3:
// (2^15 >> 3)^2 x 64 = 2^30. Every shared output (ra_addr, w_*, l0_*)
// is 0 while unused (OR-bus, spec section 1); done pulses one cycle
// after the last write.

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
    // syn_preserve keeps s6 a register: without it LSE moved s6 into
    // t6's adder and widened the carry-in s6[0] to all of s6, so t6
    // came out as s6 + (s6 >>> 1), three times the result.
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

    // Stages 5 to 8 (OUT), sum capture (SUM). The shift by sh - 1 is
    // split over two stages because l0_acc arrives from lane 0 across
    // the device.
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

    // No reset: each register is written at an earlier step than any read
    // (lut_addr at step 2, before the table read), and lut_addr addresses
    // only the rsqrt table, not a shared bus.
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
