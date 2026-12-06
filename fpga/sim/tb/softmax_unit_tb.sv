`timescale 1ns/1ps

////////////////////////////////////////////////////////////////////////////////
// softmax_unit_tb
//   Testbench for softmax_unit
////////////////////////////////////////////////////////////////////////////////

// Self-checking, with the real vreg_file, lut_rom (exp_lut.mem and
// recip_lut.mem) and lane 0 (mac_lane, muxed the way matvec_engine
// borrows it). Run vvp from fpga/mem; needs
// ../sim/vectors/unit/softmax.mem from python model/export.py.
//
// Two sources of expected values:
//   - the 64 golden cases in softmax.mem, computed by softmax() in
//     model/ref_int.py (bit-exact reference);
//   - 300 random cases against a model of the same formula written here
//     from ref_int.py: every pos and k, scores biased to edge values,
//     scaled by random shifts, and some with all scores equal or with a
//     tie for the maximum.
// SOFTMAX works in place on C = 16 scores (src = dst, as in the program).
// After every instruction the whole 1,024-word register file must match
// (only the 16 scores change), done must pulse once, after exactly 16
// writes. Every cycle the OR-bus rule (spec section 1) is checked: w_addr
// and w_data are 0 without w_en, the l0_* outputs are 0 without l0_req,
// and every shared output is 0 between instructions. Other opcodes must
// be ignored.
//
// Prints "TEST PASSED" or "TEST FAILED" on the last line.

module softmax_unit_tb();

    import gpt_pkg::*;

    logic        clk, rst;
    instr_t      instr;
    logic [3:0]  pos;
    logic        start, done;
    logic [15:0] ra_data, rb_data;
    logic [9:0]  ra_addr;
    logic        w_en;
    logic [9:0]  w_addr;
    logic [15:0] w_data;
    logic        l0_req, l0_clr, l0_en;
    logic [15:0] l0_a, l0_b;
    logic [31:0] l0_acc;
    logic [7:0]  exp_addr, rcp_addr;
    logic [15:0] exp_data, rcp_data;

    softmax_unit dut(
        .clk(clk),
        .rst(rst),
        .instr(instr),
        .letter(5'd0),
        .pos(pos),
        .start(start),
        .done(done),
        .ra_data(ra_data),
        .l0_acc(l0_acc),
        .exp_data(exp_data),
        .rcp_data(rcp_data),
        .ra_addr(ra_addr),
        .w_en(w_en),
        .w_addr(w_addr),
        .w_data(w_data),
        .l0_req(l0_req),
        .l0_a(l0_a),
        .l0_b(l0_b),
        .l0_clr(l0_clr),
        .l0_en(l0_en),
        .exp_addr(exp_addr),
        .rcp_addr(rcp_addr)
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

    lut_rom #(.INIT_FILE("exp_lut.mem")) exp_rom(
        .clk(clk),
        .rst(rst),
        .addr(exp_addr),
        .data(exp_data)
    );

    lut_rom #(.INIT_FILE("recip_lut.mem")) rcp_rom(
        .clk(clk),
        .rst(rst),
        .addr(rcp_addr),
        .data(rcp_data)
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

    logic [15:0] et [0:255];
    logic [15:0] rt [0:255];
    logic [15:0] vec [0:2111];
    logic [15:0] exp_vr [0:1023];
    int          n_err  = 0;
    int          n_runs = 0;
    int          n_done = 0;
    int          n_wr   = 0;
    bit          active = 0;

    initial begin
        $readmemh("exp_lut.mem", et);
        $readmemh("recip_lut.mem", rt);
        $readmemh("../sim/vectors/unit/softmax.mem", vec);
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
    // Reference model (softmax() in model/ref_int.py)
    // ---------------------------------------------------------------------

    function automatic int flog2(input longint v);
        int r = 0;
        while (v > 1) begin
            v = v >> 1;
            r++;
        end
        return r;
    endfunction

    task automatic model(input instr_t ins, input int p);
        longint s [16];
        longint e [16];
        longint m, d, idx, total, r, q;
        int     b, k, base;
        k    = ins.shift;
        base = 8 * ins.dst;
        for (int a = 0; a < 1024; a++) exp_vr[a] = vregs.mem[a];
        m = -(longint'(1) << 20);
        for (int j = 0; j < 16; j++) begin
            s[j] = longint'($signed(vregs.mem[base + j]));
            if (j <= p && s[j] > m) m = s[j];
        end
        total = 0;
        for (int j = 0; j < 16; j++) begin
            d   = m - s[j];
            idx = (k == 0) ? d : (d + (longint'(1) << (k - 1))) >>> k;
            if (idx < 0)   idx = 0;
            if (idx > 255) idx = 255;
            e[j] = (j <= p) ? longint'(et[idx]) : 0;
            total += e[j];
        end
        b = flog2(total);
        r = longint'(rt[(total >> (b - 8)) & 255]);
        for (int j = 0; j < 16; j++) begin
            q = (e[j] * r + (longint'(1) << (b - 1))) >> b;
            if (q > 32767) q = 32767;
            exp_vr[base + j] = (j <= p) ? 16'(q) : 16'd0;
        end
    endtask

    // ---------------------------------------------------------------------
    // Running one instruction
    // ---------------------------------------------------------------------

    task automatic run(input logic [3:0] op, input logic [6:0] dst,
                       input logic [3:0] k, input int p,
                       input bit use_model);
        instr_t ins;
        int     cyc;
        logic   mine;
        ins         = {$urandom, $urandom};
        ins[47:44]  = op;
        ins.src     = dst;
        ins.dst     = dst;
        ins.cols_m1 = 5'd1;                   // C = 16
        ins.shift   = k;
        mine = (op == OP_SOFTMAX);

        @(negedge clk);
        if (use_model || !mine)
            for (int a = 0; a < 1024; a++) exp_vr[a] = vregs.mem[a];
        if (use_model && mine) model(ins, p);
        instr = ins;
        pos   = 4'(p);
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
        if (n_wr != (mine ? 16 : 0))
            error($sformatf("op %0d: %0d writes", op, n_wr));
        for (int a = 0; a < 1024; a++)
            if (vregs.mem[a] !== exp_vr[a])
                error($sformatf("pos=%0d k=%0d: vr[%0d] = %h, expected %h",
                                p, k, a, vregs.mem[a], exp_vr[a]));
        if (n_runs == 1)
            $display("SOFTMAX, C = 16: done after %0d cycles", cyc);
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

    int base, sh, dst;

    initial begin
        rst   = 1'b1;
        start = 1'b0;
        instr = '0;
        pos   = '0;
        for (int a = 0; a < 1024; a++) vregs.mem[a] = 16'($urandom);
        repeat (3) @(negedge clk);
        rst = 1'b0;
        repeat (2) @(negedge clk);

        // Golden cases from model/ref_int.py, at the program's score
        // registers (head h at s + 2h)
        for (int c = 0; c < 64; c++) begin
            base = 33 * c;
            dst  = VR_S + 2 * (c % 4);
            for (int j = 0; j < 16; j++)
                vregs.mem[8 * dst + j] = vec[base + 1 + j];
            for (int a = 0; a < 1024; a++) exp_vr[a] = vregs.mem[a];
            for (int j = 0; j < 16; j++)
                exp_vr[8 * dst + j] = vec[base + 17 + j];
            run(OP_SOFTMAX, 7'(dst), vec[base][3:0], vec[base][11:8], 1'b0);
        end
        $display("golden cases: %0d errors", n_err);

        // Other opcodes must be ignored
        for (int op = 0; op < 16; op++)
            if (op != OP_SOFTMAX)
                run(op[3:0], VR_S, 4'd4, 15, 1'b1);

        // Random cases
        for (int c = 0; c < 300; c++) begin
            dst = $urandom_range(126);
            sh  = $urandom_range(15);
            for (int j = 0; j < 16; j++)
                case (c % 10)
                    0:       vregs.mem[8 * dst + j] = 16'h1234;   // all equal
                    1:       vregs.mem[8 * dst + j] = (j % 3 == 0)
                                 ? 16'h7FFF : 16'h8000;            // ties
                    default: vregs.mem[8 * dst + j] =
                                 16'($signed(rand16()) >>> sh);
                endcase
            run(OP_SOFTMAX, 7'(dst), 4'(c % 16), $urandom_range(15), 1'b1);
        end

        $display("softmax_unit: %0d instructions, %0d errors", n_runs,
                 n_err);
        if (n_err == 0) $display("TEST PASSED");
        else            $display("TEST FAILED");
        $finish;
    end

endmodule
