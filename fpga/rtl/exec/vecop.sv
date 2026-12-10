////////////////////////////////////////////////////////////////////////////////
// vecop
//   Element-wise unit for EMBED, VADD and VRELU (interface spec
//   section 3). EMBED reads the letter and position words, then
//   writes 8 lanes, one per cycle (11 cycles per word). VADD and VRELU
//   stream one element per cycle with reads ahead of writes, so src
//   may equal dst. VMUL has no datapath (unused; no LUTs to spare)
//   and only pulses done. Shared outputs are 0 when unused (OR-bus,
//   spec section 1).
////////////////////////////////////////////////////////////////////////////////

module vecop
    import gpt_pkg::*;
    (input  logic        clk,
     input  logic        rst,
     input  instr_t      instr,
     input  logic [4:0]  letter,
     input  logic [3:0]  pos,
     input  logic        start,
     output logic        done,
     input  logic [63:0] sp_rdata,
     input  logic [15:0] ra_data,
     input  logic [15:0] rb_data,
     output logic        sp_re,
     output logic [13:0] sp_addr,
     output logic [9:0]  ra_addr,
     output logic [9:0]  rb_addr,
     output logic        w_en,
     output logic [9:0]  w_addr,
     output logic [15:0] w_data);

    typedef enum logic [3:0] {
        S_IDLE,
        S_E_ADDR,   // EMBED: load the registered letter-word address
        S_E_TOK,    // EMBED: read the letter word
        S_E_POS,    // EMBED: read the position word, capture letter word
        S_E_CAP,    // EMBED: capture position word
        S_E_WR,     // EMBED: one lane per cycle
        S_STREAM,   // VADD, VRELU: one read per cycle
        S_DRAIN     // VADD, VRELU: last writes in flight
    } state_t;

    state_t      state;
    logic        is_vec, is_vadd, go;
    logic [7:0]  i;           // element index, 0 .. C-1
    logic [7:0]  last_i;
    logic [2:0]  lane;
    logic [13:0] tok_a, pos_a;  // EMBED SPRAM addresses of word k
    logic        sp_re_q;
    logic [13:0] sp_addr_q;
    logic [63:0] tok_q, pos_q;
    logic [9:0]  dst_a, src_a;

    // Write port registers
    logic        wv;
    logic [9:0]  wa;
    logic [15:0] wd;
    logic        wlast;

    // EMBED pipeline
    logic        e1, elast1;
    logic [9:0]  ea1;
    logic [8:0]  lane_sum, esum1;
    logic        sat_hi1, sat_lo1;
    // Shift split over two stages; one 16-way shift missed 48 MHz
    logic        e2, elast2, sat_hi2, sat_lo2;
    logic [9:0]  ea2;
    logic [15:0] esh2;
    logic [3:0]  sh_q;
    logic [8:0]  hi_q, lo_q;  // largest and smallest sums that fit

    // Stream pipeline (VADD, VRELU)
    logic        v1, last1, v2, last2;
    logic [9:0]  a1, a2;
    logic [16:0] x2;
    logic [9:0]  ra_base;     // dst for VADD, src for VRELU

    // VMUL: no datapath (see the header); done pulses without writes
    logic        skip;

    always_ff @(posedge clk)
        is_vec <= (instr.op == OP_EMBED || instr.op == OP_VADD ||
                   instr.op == OP_VMUL  || instr.op == OP_VRELU);

    // Registered decode: instr is stable from two cycles before start
    always_ff @(posedge clk)
        is_vadd <= (instr.op == OP_VADD);

    assign go = start && is_vec;
    assign lane_sum = embed_sum(tok_q[7:0], pos_q[7:0]);
    assign last_i = {instr.cols_m1, 3'b111};
    assign dst_a  = {instr.dst, 3'b000};
    assign src_a  = {instr.src, 3'b000};

    // ---------------------------------------------------------------------
    // Arithmetic
    // ---------------------------------------------------------------------

    function automatic logic [15:0] sat16(input logic signed [32:0] x);
        if (x > 33'sd32767)        return 16'h7FFF;
        else if (x < -33'sd32768)  return 16'h8000;
        else                       return x[15:0];
    endfunction

    // EMBED element: sign-extended byte sum (9 bits)
    function automatic logic [8:0] embed_sum(input logic [7:0] a,
                                             input logic [7:0] b);
        return $signed({a[7], a}) + $signed({b[7], b});
    endfunction

    // EMBED limits: largest and smallest 9-bit sums that fit after << s
    function automatic logic [8:0] embed_hi(input logic [3:0] s);
        logic [15:0] h;
        h = 16'h7FFF >> s;
        return (h > 16'd255) ? 9'd255 : h[8:0];
    endfunction

    function automatic logic [8:0] embed_lo(input logic [3:0] s);
        logic [16:0] m;
        m = 17'h08000 >> s;
        return (m > 17'd256) ? 9'h100 : 9'(-m);
    endfunction

    function automatic logic [16:0] vadd_sum(input logic [15:0] a,
                                             input logic [15:0] b);
        return 17'($signed(a)) + 17'($signed(b));
    endfunction

    function automatic logic [15:0] relu_elem(input logic [15:0] a);
        return a[15] ? 16'h0000 : a;
    endfunction

    // ---------------------------------------------------------------------
    // Control
    // ---------------------------------------------------------------------

    // Control registers: reset
    always_ff @(posedge clk)
        if (rst) begin
            state <= S_IDLE;
            i     <= '0;
            lane  <= '0;
            sp_re_q   <= 1'b0;
            sp_addr_q <= '0;
            wv     <= 1'b0;
            wlast  <= 1'b0;
            e1     <= 1'b0;
            elast1 <= 1'b0;
            e2     <= 1'b0;
            elast2 <= 1'b0;
            v1     <= 1'b0;
            last1  <= 1'b0;
            v2     <= 1'b0;
            last2  <= 1'b0;
            skip   <= 1'b0;
        end else begin
            wv     <= 1'b0;
            wlast  <= 1'b0;
            e1     <= 1'b0;
            elast1 <= 1'b0;
            e2     <= 1'b0;
            elast2 <= 1'b0;
            v1     <= 1'b0;
            last1  <= 1'b0;
            v2     <= 1'b0;
            last2  <= 1'b0;
            skip   <= 1'b0;

            if (e1) begin
                e2     <= 1'b1;
                elast2 <= elast1;
            end
            if (e2) begin
                wv    <= 1'b1;
                wlast <= elast2;
            end
            if (v1) begin
                v2    <= 1'b1;
                last2 <= last1;
            end
            if (v2) begin
                wv    <= 1'b1;
                wlast <= last2;
            end

            case (state)
                S_IDLE:
                    if (go) begin
                        i    <= '0;
                        lane <= '0;
                        case (instr.op)
                            OP_EMBED: state <= S_E_ADDR;
                            OP_VMUL:  skip  <= 1'b1;
                            default:  state <= S_STREAM;
                        endcase
                    end

                // EMBED; tok_a is precomputed so no adder feeds sp_addr
                S_E_ADDR: begin
                    sp_re_q   <= 1'b1;
                    sp_addr_q <= tok_a;
                    state     <= S_E_TOK;
                end
                S_E_TOK: begin
                    sp_addr_q <= pos_a;
                    state     <= S_E_POS;
                end
                S_E_POS: begin
                    sp_re_q   <= 1'b0;
                    sp_addr_q <= '0;
                    state     <= S_E_CAP;
                end
                S_E_CAP:
                    state <= S_E_WR;
                S_E_WR: begin
                    e1     <= 1'b1;
                    elast1 <= (i == last_i);
                    i      <= i + 8'd1;
                    lane   <= lane + 3'd1;
                    if (lane == 3'd7) begin
                        if (i == last_i) begin
                            state <= S_IDLE;
                        end else begin
                            sp_re_q   <= 1'b1;
                            sp_addr_q <= tok_a;
                            state     <= S_E_TOK;
                        end
                    end
                end

                // VADD, VRELU
                S_STREAM: begin
                    v1    <= 1'b1;
                    last1 <= (i == last_i);
                    i     <= i + 8'd1;
                    if (i == last_i) state <= S_DRAIN;
                end
                S_DRAIN:
                    if (!v1) state <= S_IDLE;

                default: state <= S_IDLE;
            endcase
        end

    // Data registers: no reset, since each is written before it is read
    always_ff @(posedge clk) begin
        // EMBED shift stage: lane sum registered last cycle
        if (e1) begin
            ea2     <= ea1;
            esh2    <= 16'($signed(esum1)) << sh_q[1:0];
            sat_hi2 <= sat_hi1;
            sat_lo2 <= sat_lo1;
        end

        // EMBED write stage
        if (e2) begin
            wa <= ea2;
            wd <= sat_hi2 ? 16'h7FFF
                : sat_lo2 ? 16'h8000
                :           esh2 << {sh_q[3:2], 2'b00};
        end

        // Stream sum stage: data read last cycle
        if (v1) begin
            a2 <= a1;
            x2 <= is_vadd ? vadd_sum(ra_data, rb_data)
                          : {ra_data[15], ra_data};
        end

        // Stream write stage
        if (v2) begin
            wa <= a2;
            wd <= is_vadd ? sat16(33'($signed(x2)))
                          : relu_elem(x2[15:0]);
        end

        case (state)
            S_IDLE: begin
                // Loaded every idle cycle; instr, letter, pos are stable
                tok_a <= instr.base + {6'b0, letter, 3'b000};
                pos_a <= instr.base + {5'b0, 1'b1, 1'b0, pos, 3'b000};
                if (go) begin
                    ra_base <= is_vadd ? dst_a : src_a;
                    sh_q    <= instr.shift;
                    hi_q    <= embed_hi(instr.shift);
                    lo_q    <= embed_lo(instr.shift);
                end
            end
            S_E_POS: begin
                tok_a <= tok_a + 14'd1;
                pos_a <= pos_a + 14'd1;
                tok_q <= sp_rdata;
            end
            S_E_CAP:
                pos_q <= sp_rdata;
            S_E_WR: begin
                ea1     <= dst_a + {2'b00, i};
                esum1   <= lane_sum;
                sat_hi1 <= $signed(lane_sum) > $signed(hi_q);
                sat_lo1 <= $signed(lane_sum) < $signed(lo_q);
                tok_q   <= tok_q >> 8;
                pos_q   <= pos_q >> 8;
            end
            S_STREAM:
                a1 <= dst_a + {2'b00, i};
            default: ;
        endcase
    end

    always_ff @(posedge clk)
        if (rst) done <= 1'b0;
        else     done <= (wv && wlast) || skip;

    // ---------------------------------------------------------------------
    // Ports (0 when unused)
    // ---------------------------------------------------------------------

    assign sp_re   = sp_re_q;
    assign sp_addr = sp_addr_q;

    always_comb begin
        ra_addr = '0;
        rb_addr = '0;
        case (state)
            S_STREAM: begin
                ra_addr = ra_base + {2'b00, i};
                rb_addr = is_vadd ? src_a + {2'b00, i} : '0;
            end
            default: ;
        endcase
    end

    assign w_en   = wv;
    assign w_addr = wv ? wa : '0;
    assign w_data = wv ? wd : '0;

endmodule
