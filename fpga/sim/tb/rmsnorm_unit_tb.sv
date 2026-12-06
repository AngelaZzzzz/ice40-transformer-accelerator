`timescale 1ns/1ps

////////////////////////////////////////////////////////////////////////////////
// rmsnorm_unit_tb
//   Testbench for rmsnorm_unit
////////////////////////////////////////////////////////////////////////////////

// Self-checking, with the real vreg_file, lut_rom (rsqrt_lut.mem) and
// lane 0 (mac_lane, muxed the way matvec_engine borrows it). Run vvp from
// fpga/mem; needs ../sim/vectors/unit/rmsnorm.mem from
// python model/export.py.
//
// Two sources of expected values:
//   - the 64 golden cases in rmsnorm.mem, computed by rmsnorm() in
//     model/ref_int.py (bit-exact reference), half with src = dst;
//   - 200 random cases against a model of the same formula written here
//     from ref_int.py, with a = 3 (the program) or 4 to 15, every o, and
//     inputs biased to edge values and scaled by random shifts;
//   - single-spike inputs (one element nonzero), the only inputs whose
//     outputs saturate (+-8.0 at o = 0).
// After every instruction the whole 1,024-word register file must match
// (only dst changes), done must pulse once, after exactly 64 writes.
// Every cycle the OR-bus rule (spec section 1) is checked: w_addr and
// w_data are 0 without w_en, the l0_* outputs are 0 without l0_req, and
// every shared output is 0 between instructions. Other opcodes must be
// ignored.
//
// Prints "TEST PASSED" or "TEST FAILED" on the last line.

module rmsnorm_unit_tb();

    import gpt_pkg::*;

    logic        clk, rst;
    instr_t      instr;
    logic        start, done;
    logic [15:0] ra_data, rb_data;
    logic [9:0]  ra_addr;
    logic        w_en;
    logic [9:0]  w_addr;
    logic [15:0] w_data;
    logic        l0_req, l0_clr, l0_en;
    logic [15:0] l0_a, l0_b;
    logic [31:0] l0_acc;
    logic [7:0]  lut_addr;
    logic [15:0] lut_data;

    rmsnorm_unit dut(
        .clk(clk),
        .rst(rst),
        .instr(instr),
        .letter(5'd0),
        .pos(4'd0),
        .start(start),
        .done(done),
        .ra_data(ra_data),
        .l0_acc(l0_acc),
        .lut_data(lut_data),
        .ra_addr(ra_addr),
        .w_en(w_en),
        .w_addr(w_addr),
        .w_data(w_data),
        .l0_req(l0_req),
        .l0_a(l0_a),
        .l0_b(l0_b),
        .l0_clr(l0_clr),
        .l0_en(l0_en),
        .lut_addr(lut_addr)
    );

    vreg_file vregs(
        .clk(clk),
        .rst(rst),
        .ra_addr(ra_addr),
        .rb_addr(10'd0),
        .w_en(w_en),
        .w_addr(w_addr),
        .w_data(w_data),
        .ra_data(ra_data),
        .rb_data(rb_data)
    );

    lut_rom #(.INIT_FILE("rsqrt_lut.mem")) rsqrt_rom(
        .clk(clk),
        .rst(rst),
        .addr(lut_addr),
        .data(lut_data)
    );

    // Lane 0 as matvec_engine borrows it (its own inputs idle)
    mac_lane lane0(
        .clk(clk),
        .rst(rst),
        .en(l0_req ? l0_en : 1'b0),
        .clr(l0_req ? l0_clr : 1'b0),
        .a(l0_req ? l0_a : 16'd0),
        .b(l0_req ? l0_b : 16'd0),
        .acc(l0_acc)
    );

    initial clk = 1'b0;
    always #10.417 clk = ~clk;

    logic [15:0] rs [0:255];
    logic [15:0] vec [0:8255];
    logic [15:0] exp_vr [0:1023];
    int          n_err  = 0;
    int          n_runs = 0;
    int          n_done = 0;
    int          n_wr   = 0;
    bit          active = 0;

    initial begin
        $readmemh("rsqrt_lut.mem", rs);
        $readmemh("../sim/vectors/unit/rmsnorm.mem", vec);
    end

    task automatic error(input string msg);
        n_err++;
        if (n_err <= 20) $display("ERROR at %0t: %s", $time, msg);
    endtask

    always @(negedge clk)
        if (!rst) begin
            if (done) n_done++;
            if (w_en) n_wr++;
            if (!w_en && (w_addr !== '0 || w_data !== '0))
                error("w_addr or w_data nonzero without w_en");
            if (!l0_req && (l0_a !== '0 || l0_b !== '0 || l0_en !== 1'b0 ||
                            l0_clr !== 1'b0))
                error("l0_* nonzero without l0_req");
            if (!active && (ra_addr !== '0 || w_en !== 1'b0 ||
                            l0_req !== 1'b0 || done !== 1'b0))
                error("outputs not 0 between instructions");
        end

    // ---------------------------------------------------------------------
    // Reference model (rmsnorm() in model/ref_int.py)
    // ---------------------------------------------------------------------

    function automatic int flog2(input longint v);
        int r = 0;
        while (v > 1) begin
            v = v >> 1;
            r++;
        end
        return r;
    endfunction

    function automatic logic [15:0] sat16(input longint v);
        if (v > 32767)  return 16'h7FFF;
        if (v < -32768) return 16'h8000;
        return 16'(v);
    endfunction

    task automatic model(input instr_t ins);
        longint x [64];
        longint sum, ms, t, r, xa;
        int     b, p, e, sh, a, o;
        a = ins.shift;
        o = ins.flags;
        for (int k = 0; k < 1024; k++) exp_vr[k] = vregs.mem[k];
        sum = 0;
        for (int k = 0; k < 64; k++) begin
            x[k] = longint'($signed(vregs.mem[8 * ins.src + k]));
            xa   = x[k] >>> a;
            sum += xa * xa;
        end
        ms = sum >> 6;
        if (ms < 1) ms = 1;
        b = flog2(ms);
        p = b & 1;
        e = (b - p) / 2;
        t = ((b >= 7) ? (ms >> (b - 7)) : (ms << (7 - b))) & 127;
        r = longint'(rs[128 * p + t]);
        sh = 3 + e + a + o;
        for (int k = 0; k < 64; k++)
            exp_vr[8 * ins.dst + k] =
                sat16((x[k] * r + (longint'(1) << (sh - 1))) >>> sh);
    endtask

    // ---------------------------------------------------------------------
    // Running one instruction
    // ---------------------------------------------------------------------

    task automatic run(input logic [3:0] op, input logic [6:0] src,
                       input logic [6:0] dst, input logic [3:0] a,
                       input logic [1:0] o, input bit use_model);
        instr_t ins;
        int     cyc;
        logic   mine;
        ins         = {$urandom, $urandom};
        ins[47:44]  = op;
        ins.src     = src;
        ins.dst     = dst;
        ins.cols_m1 = 5'd7;                   // C = 64
        ins.shift   = a;
        ins.flags   = o;
        mine = (op == OP_RMSNORM);

        @(negedge clk);
        if (use_model || !mine)
            for (int k = 0; k < 1024; k++) exp_vr[k] = vregs.mem[k];
        if (use_model && mine) model(ins);
        instr = ins;
        @(negedge clk);                       // sequencer: LOAD, then ISSUE
        n_done = 0;
        n_wr   = 0;
        active = 1;
        start  = 1'b1;
        @(negedge clk);
        start  = 1'b0;
        cyc    = 1;
        if (mine) begin
            while (n_done == 0 && cyc < 2000) begin
                @(negedge clk);
                cyc++;
            end
            if (n_done == 0) error("no done");
        end
        active = 0;
        repeat (20) @(negedge clk);
        n_runs++;

        if (n_done != (mine ? 1 : 0))
            error($sformatf("op %0d: %0d done pulses", op, n_done));
        if (n_wr != (mine ? 64 : 0))
            error($sformatf("op %0d: %0d writes", op, n_wr));
        for (int k = 0; k < 1024; k++)
            if (vregs.mem[k] !== exp_vr[k])
                error($sformatf("a=%0d o=%0d: vr[%0d] = %h, expected %h", a,
                                o, k, vregs.mem[k], exp_vr[k]));
        if (n_runs == 1)
            $display("RMSNORM, C = 64: done after %0d cycles", cyc);
    endtask

    function automatic logic [15:0] rand16();
        case ($urandom_range(7))
            0:       return 16'h8000;
            1:       return 16'h7FFF;
            2:       return 16'h0000;
            default: return 16'($urandom);
        endcase
    endfunction

    // ---------------------------------------------------------------------
    // Test sequence
    // ---------------------------------------------------------------------

    int base, sh, src, dst;

    function automatic logic [15:0] spike(input int s);
        case (s)
            0:       return 16'h7FFF;
            1:       return 16'h8000;
            2:       return 16'h0100;
            default: return 16'hFF00;
        endcase
    endfunction

    initial begin
        rst   = 1'b1;
        start = 1'b0;
        instr = '0;
        for (int k = 0; k < 1024; k++) vregs.mem[k] = 16'($urandom);
        repeat (3) @(negedge clk);
        rst = 1'b0;
        repeat (2) @(negedge clk);

        // Golden cases from model/ref_int.py
        for (int c = 0; c < 64; c++) begin
            base = 129 * c;
            src  = (c % 2) ? VR_X : VR_T;
            dst  = (c % 2) ? VR_X : VR_XN;
            for (int k = 0; k < 64; k++)
                vregs.mem[8 * src + k] = vec[base + 1 + k];
            for (int k = 0; k < 1024; k++) exp_vr[k] = vregs.mem[k];
            for (int k = 0; k < 64; k++)
                exp_vr[8 * dst + k] = vec[base + 65 + k];
            run(OP_RMSNORM, 7'(src), 7'(dst), vec[base][7:4],
                vec[base][1:0], 1'b0);
        end
        $display("golden cases: %0d errors", n_err);

        // Other opcodes must be ignored
        for (int op = 0; op < 16; op++)
            if (op != OP_RMSNORM)
                run(op[3:0], VR_X, VR_XN, 4'd3, 2'd0, 1'b1);

        // One spike, the rest 0: normalizes to +-8.0, which saturates
        // at o = 0 (32768) and is the largest output for every o
        for (int o = 0; o < 4; o++)
            for (int s = 0; s < 4; s++) begin
                for (int k = 0; k < 64; k++) vregs.mem[8 * VR_X + k] = '0;
                vregs.mem[8 * VR_X + 5 + 9 * o] = spike(s);
                run(OP_RMSNORM, VR_X, VR_XN, 4'd3, 2'(o), 1'b1);
            end

        // Random cases
        repeat (200) begin
            src = $urandom_range(120);
            // Program: dst equal to src, or not overlapping it
            dst = src;
            if ($urandom_range(3))
                while (dst < src + 8 && src < dst + 8)
                    dst = $urandom_range(120);
            sh  = $urandom_range(15);
            for (int k = 0; k < 64; k++)
                vregs.mem[8 * src + k] = 16'($signed(rand16()) >>> sh);
            run(OP_RMSNORM, 7'(src), 7'(dst),
                $urandom_range(1) ? 4'd3 : 4'($urandom_range(4, 15)),
                2'($urandom), 1'b1);
        end

        $display("rmsnorm_unit: %0d instructions, %0d errors", n_runs,
                 n_err);
        if (n_err == 0) $display("TEST PASSED");
        else            $display("TEST FAILED");
        $finish;
    end

endmodule
