`timescale 1ns/1ps

////////////////////////////////////////////////////////////////////////////////
// gpt_top_tb
//   Default (demo build, power-up screen preloaded): loads spram.mem and
//   prog.mem by back door and, for every prefix in sim/vectors, runs BOS
//   and each letter over SPI from a zeroed KV region, comparing the 27
//   scores and the KV region with the Python integer model after each
//   position; then repeats one prefix without zeroing. On a mismatch it
//   reports the first instruction whose vector registers differ from
//   pos<p>_vreg.mem.
//   With +define+BRINGUP (bring-up build, VREG_INIT and TEXT_INIT set):
//   PLL lock, output-layer weights written and read back over SPI, the
//   two-instruction program run twice with DONE timing, scores against
//   prefix_empty/pos0_scores.mem.
//   Both: READ_STATUS flags after power-up, a forced PLL lock dip and a
//   reset-button press, WRITE_CHAR into the text buffer and the hsync
//   period. +define+CLK_24MHZ selects the 24 MHz core clock and 2.5 MHz
//   SCK. Run vvp from fpga/mem.
////////////////////////////////////////////////////////////////////////////////

module gpt_top_tb();
    logic        rst_n;
    logic        clk_12m;
    logic        sck;
    logic        mosi;
    logic        cs_n;
    logic        miso;
    logic        done;
    logic        vga_hs;
    logic        vga_vs;
    logic        vga_r;
    logic        vga_g;
    logic        vga_b;
    logic [63:0] spram_words [0:13439];
    logic [47:0] prog_words [0:1];
    logic [15:0] exp_scores [0:26];
    realtime     t_run;
    realtime     t_done;
    realtime     t_fall;
    int          errors;

    localparam int OUT_BASE = 'h3180;
    localparam int OUT_WORDS = 256;

    localparam int SPRAM_WORDS = 13440;
    localparam int KV_BASE = 'h3280;
    localparam int KV_WORDS = 512;
    localparam int VREG_WORDS = 1024;
    localparam int N_INSTR = 54;
    localparam int N_TRACE = N_INSTR - 1;
    localparam int N_PREFIXES = 7;
    localparam int BOS = 26;
    localparam int SEQ_ISSUE = 3;
`ifdef CLK_24MHZ
    localparam CLKHF_DIV = "0b01";
    localparam real CLK_MHZ = 24.0;
    localparam real SPI_HALF_NS = 200.0;
`else
    localparam CLKHF_DIV = "0b00";
    localparam real CLK_MHZ = 48.0;
    localparam real SPI_HALF_NS = 100.0;
`endif
    localparam real CLK_NS = 1000.0 / CLK_MHZ;
    localparam real DONE_LIMIT_NS = 5000000.0;

    logic [47:0] program_words [0:N_INSTR-1];
    logic [63:0] exp_kv [0:KV_WORDS-1];
    logic [15:0] exp_trace [0:N_TRACE*VREG_WORDS-1];
    logic [15:0] trace [0:N_TRACE*VREG_WORDS-1];
    logic [15:0] got_scores [0:26];
    longint      clk_count;
    longint      c_run;
    longint      c_done;

`ifdef BRINGUP
    localparam VREG_INIT = "bringup_vreg.mem";
    localparam TEXT_INIT = "bringup_text.mem";
`else
    localparam VREG_INIT = "";
    localparam TEXT_INIT = "bringup_text.mem";
`endif

    gpt_top #(
        .VREG_INIT(VREG_INIT),
        .TEXT_INIT(TEXT_INIT),
        .CLKHF_DIV(CLKHF_DIV)
    ) dut(
        .rst_n(rst_n),
        .clk_12m(clk_12m),
        .sck(sck),
        .mosi(mosi),
        .cs_n(cs_n),
        .miso(miso),
        .done(done),
        .vga_hs(vga_hs),
        .vga_vs(vga_vs),
        .vga_r(vga_r),
        .vga_g(vga_g),
        .vga_b(vga_b)
    );

    spi_master_bfm #(.HALF_NS(SPI_HALF_NS)) bfm(
        .miso(miso),
        .sck(sck),
        .mosi(mosi),
        .cs_n(cs_n)
    );

    initial begin
        clk_12m = 1'b0;
        forever #41.6665 clk_12m = ~clk_12m;
    end

    // iCE40 flip-flops power up at 0. The pixel-reset synchronizer only
    // sees pix_clk edges after lock, and the SPRAM controls are sampled at
    // the first clk edge, before reset has cleared them, so these start at
    // 0 here too
    initial begin
        dut.pix_rst_sync.meta = 1'b0;
        dut.pix_rst_sync.q = 1'b0;
        dut.seq.busy = 1'b0;
        dut.decoder.spi_we = 1'b0;
        dut.decoder.spi_re = 1'b0;
        dut.matvec.issuing = 1'b0;
    end

    // Times of the run pulse and of DONE rising
    always @(posedge dut.clk) begin
        if (dut.run) t_run = $realtime;
    end

    always @(posedge done) t_done = $realtime;

    always @(negedge done) t_fall = $realtime;

    // Core clock cycles of the run pulse and of DONE rising
    initial clk_count = 0;

    always @(posedge dut.clk) begin
        clk_count++;
        if (dut.run) c_run = clk_count;
    end

    always @(posedge done) c_done = clk_count;

    // Vector register file after each instruction: when the sequencer
    // issues instruction pc, instruction pc - 1 has made all its writes
    always @(posedge dut.clk) begin
        if (dut.seq.state == SEQ_ISSUE && dut.seq.pc != 0 &&
            dut.seq.pc <= N_TRACE) begin
            for (int r = 0; r < VREG_WORDS; r++) begin
                trace[(dut.seq.pc - 1) * VREG_WORDS + r] = dut.vregs.mem[r];
            end
        end
    end

    task automatic check_lock;
        int waited;
        waited = 0;
        while ((dut.rst || dut.pll_lock !== 1'b1) && waited < 50000) begin
            #10;
            waited++;
        end
        assert (dut.rst === 1'b0 && dut.pll_lock === 1'b1) else begin
            errors++;
            $error("expected reset released and PLL lock, got rst=%b lock=%b",
                   dut.rst, dut.pll_lock);
        end
    endtask

    task automatic check_spram;
        int mismatches;
        logic [63:0] word;
        bfm.tx_buf[0] = 8'h01;
        bfm.tx_buf[1] = 8'(OUT_BASE >> 8);
        bfm.tx_buf[2] = 8'(OUT_BASE);
        for (int w = 0; w < OUT_WORDS; w++) begin
            word = spram_words[OUT_BASE + w];
            for (int k = 0; k < 8; k++) begin
                bfm.tx_buf[3 + 8 * w + k] = word[8 * k +: 8];
            end
        end
        bfm.transfer(3 + 8 * OUT_WORDS);

        bfm.tx_buf[0] = 8'h02;
        for (int i = 3; i < 4 + 8 * OUT_WORDS; i++) begin
            bfm.tx_buf[i] = 8'h00;
        end
        bfm.transfer(4 + 8 * OUT_WORDS);

        mismatches = 0;
        for (int w = 0; w < OUT_WORDS; w++) begin
            word = spram_words[OUT_BASE + w];
            for (int k = 0; k < 8; k++) begin
                if (bfm.rx_buf[4 + 8 * w + k] !== word[8 * k +: 8]) begin
                    mismatches++;
                end
            end
        end
        assert (mismatches == 0) else begin
            errors++;
            $error("SPRAM readback: expected 0 mismatched bytes, got %0d",
                   mismatches);
        end
    endtask

    task automatic write_prog;
        bfm.tx_buf[0] = 8'h03;
        bfm.tx_buf[1] = 8'h00;
        for (int i = 0; i < 2; i++) begin
            for (int k = 0; k < 6; k++) begin
                bfm.tx_buf[2 + 6 * i + k] = prog_words[i][8 * (5 - k) +: 8];
            end
        end
        bfm.transfer(14);
    endtask

    task automatic check_run;
        logic was_done;
        was_done = done;
        t_run = 0;
        t_done = 0;
        t_fall = 0;
        bfm.tx_buf[0] = 8'h04;
        bfm.tx_buf[1] = 8'd26;
        bfm.tx_buf[2] = 8'd0;
        bfm.transfer(3);
        if (was_done) begin
            assert (t_run > 0 && t_fall == t_run) else begin
                errors++;
                $error("expected DONE to fall at the RUN pulse (%0t), got %0t",
                       t_run, t_fall);
            end
        end
        #20000;
        assert (done === 1'b1 && t_done > t_run &&
                t_done - t_run <= 20000) else begin
            errors++;
            $error("expected DONE within 20 us of RUN, got done=%b after %0t",
                   done, t_done - t_run);
        end
        $display("DONE %0.0f ns after the RUN pulse", t_done - t_run);
    endtask

    task automatic check_scores;
        logic [15:0] score;
        bfm.tx_buf[0] = 8'h05;
        for (int i = 1; i < 56; i++) begin
            bfm.tx_buf[i] = 8'h00;
        end
        bfm.transfer(56);
        for (int i = 0; i < 27; i++) begin
            score = {bfm.rx_buf[2 + 2 * i], bfm.rx_buf[3 + 2 * i]};
            assert (score === exp_scores[i]) else begin
                errors++;
                $error("score %0d: expected %h, got %h", i, exp_scores[i],
                       score);
            end
        end
    endtask

    task automatic check_write_char;
        bfm.tx_buf[0] = 8'h06;
        bfm.tx_buf[1] = 8'h00;
        bfm.tx_buf[2] = 8'd41;
        bfm.tx_buf[3] = 8'h4F;
        bfm.tx_buf[4] = 8'hCB;
        bfm.transfer(5);
        assert (dut.tbuf.mem[41] === 8'h4F && dut.tbuf.mem[42] === 8'hCB)
        else begin
            errors++;
            $error("text cells 41, 42: expected 4f cb, got %h %h",
                   dut.tbuf.mem[41], dut.tbuf.mem[42]);
        end
    endtask

    task automatic check_hsync;
        realtime t0, period;
        @(negedge vga_hs);
        t0 = $realtime;
        @(negedge vga_hs);
        period = $realtime - t0;
        assert (period > 31808.0 && period < 31872.0) else begin
            errors++;
            $error("expected hsync period 31840 ns, got %0.1f ns", period);
        end
    endtask

    function automatic string prefix_text(input int n);
        case (n)
            0:       return "";
            1:       return "a";
            2:       return "em";
            3:       return "ja";
            4:       return "kri";
            5:       return "mar";
            default: return "zoe";
        endcase
    endfunction

    function automatic string prefix_dir(input string prefix);
        if (prefix == "") return "../sim/vectors/prefix_empty";
        else              return {"../sim/vectors/prefix_", prefix};
    endfunction

    function automatic logic [63:0] kv_word(input int addr);
        return {dut.spram.g_blk[3].spram.mem[addr],
                dut.spram.g_blk[2].spram.mem[addr],
                dut.spram.g_blk[1].spram.mem[addr],
                dut.spram.g_blk[0].spram.mem[addr]};
    endfunction

    task automatic load_images;
        $readmemh("prog.mem", program_words);
        for (int w = 0; w < SPRAM_WORDS; w++) begin
            dut.spram.g_blk[0].spram.mem[w] = spram_words[w][15:0];
            dut.spram.g_blk[1].spram.mem[w] = spram_words[w][31:16];
            dut.spram.g_blk[2].spram.mem[w] = spram_words[w][47:32];
            dut.spram.g_blk[3].spram.mem[w] = spram_words[w][63:48];
        end
        for (int i = 0; i < N_INSTR; i++) begin
            dut.pmem.mem[i] = program_words[i];
        end
    endtask

    task automatic clear_state;
        for (int w = KV_BASE; w < KV_BASE + KV_WORDS; w++) begin
            dut.spram.g_blk[0].spram.mem[w] = 16'h0000;
            dut.spram.g_blk[1].spram.mem[w] = 16'h0000;
            dut.spram.g_blk[2].spram.mem[w] = 16'h0000;
            dut.spram.g_blk[3].spram.mem[w] = 16'h0000;
        end
        for (int r = 0; r < VREG_WORDS; r++) begin
            dut.vregs.mem[r] = 16'h0000;
        end
    endtask

    task automatic run_token(input int token, input int pos,
                             output longint cycles);
        real waited;
        c_done = 0;
        bfm.tx_buf[0] = 8'h04;
        bfm.tx_buf[1] = 8'(token);
        bfm.tx_buf[2] = 8'(pos);
        bfm.transfer(3);
        waited = 0.0;
        while (done !== 1'b1 && waited < DONE_LIMIT_NS) begin
            #100;
            waited += 100.0;
        end
        cycles = c_done - c_run;
    endtask

    task automatic read_scores;
        bfm.tx_buf[0] = 8'h05;
        for (int i = 1; i < 56; i++) begin
            bfm.tx_buf[i] = 8'h00;
        end
        bfm.transfer(56);
        for (int i = 0; i < 27; i++) begin
            got_scores[i] = {bfm.rx_buf[2 + 2 * i], bfm.rx_buf[3 + 2 * i]};
        end
    endtask

    task automatic find_divergence(input string prefix, input int pos);
        int  i;
        int  r;
        bit  found;
        $readmemh($sformatf("%s/pos%0d_vreg.mem", prefix_dir(prefix), pos),
                  exp_trace);
        found = 1'b0;
        i = 0;
        while (!found && i < N_TRACE) begin
            r = 0;
            while (!found && r < VREG_WORDS) begin
                if (trace[i * VREG_WORDS + r] !==
                    exp_trace[i * VREG_WORDS + r]) begin
                    found = 1'b1;
                end else begin
                    r++;
                end
            end
            if (!found) i++;
        end
        if (found) begin
            $display("prefix \"%s\" pos %0d: vector registers first ",
                     prefix, pos,
                     "differ after instruction %0d (opcode %0d), ",
                     i, program_words[i][47:44],
                     "register %0d: expected %h, got %h", r,
                     exp_trace[i * VREG_WORDS + r],
                     trace[i * VREG_WORDS + r]);
        end else begin
            $display("prefix \"%s\" pos %0d: vector registers match ",
                     prefix, pos, "the reference after every instruction");
        end
    endtask

    task automatic check_position(input string prefix, input int pos,
                                  input int token, input bit fresh);
        longint cycles;
        int     mismatches;
        run_token(token, pos, cycles);
        assert (done === 1'b1) else begin
            errors++;
            $error("prefix \"%s\" pos %0d: ", prefix, pos,
                   "expected DONE within %0.0f ns, got none", DONE_LIMIT_NS);
        end
        if (done === 1'b1) begin
            $display("prefix \"%s\" pos %0d: ", prefix, pos,
                     "%0d cycles from RUN to DONE (%0.2f us)", cycles,
                     cycles * CLK_NS / 1000.0);
        end

        mismatches = 0;
        read_scores();
        $readmemh($sformatf("%s/pos%0d_scores.mem", prefix_dir(prefix), pos),
                  exp_scores);
        for (int i = 0; i < 27; i++) begin
            assert (got_scores[i] === exp_scores[i]) else begin
                errors++;
                mismatches++;
                $error("prefix \"%s\" pos %0d score %0d: expected %h, got %h",
                       prefix, pos, i, exp_scores[i], got_scores[i]);
            end
        end

        if (fresh) begin
            $readmemh($sformatf("%s/pos%0d_kv.mem", prefix_dir(prefix), pos),
                      exp_kv);
            for (int w = 0; w < KV_WORDS; w++) begin
                assert (kv_word(KV_BASE + w) === exp_kv[w]) else begin
                    errors++;
                    mismatches++;
                    $error("prefix \"%s\" pos %0d KV word %h: ",
                           prefix, pos, KV_BASE + w,
                           "expected %h, got %h", exp_kv[w],
                           kv_word(KV_BASE + w));
                end
            end
        end

        if (mismatches > 0) find_divergence(prefix, pos);
    endtask

    task automatic check_status_read(input logic [7:0] expected,
                                     input string when);
        bfm.tx_buf[0] = 8'h08;
        bfm.tx_buf[1] = 8'h00;
        bfm.tx_buf[2] = 8'h00;
        bfm.transfer(3);
        assert (bfm.rx_buf[2] === expected) else begin
            errors++;
            $error("status %s: expected %h, got %h", when, expected,
                   bfm.rx_buf[2]);
        end
    endtask

    task automatic check_status;
        check_status_read(8'h02, "after power-up");
        check_status_read(8'h00, "after a read");

        // A lock dip sets the lock-lost flag but leaves the pixel-clock
        // logic out of reset (the display keeps running)
        force dut.pll.pll.LOCK = 1'b0;
        #1000;
        assert (dut.pix_rst === 1'b0) else begin
            errors++;
            $error("pix_rst = %b during a lock dip, expected 0",
                   dut.pix_rst);
        end
        release dut.pll.pll.LOCK;
        #1000;
        assert (dut.pix_rst === 1'b0) else begin
            errors++;
            $error("pix_rst = %b after a lock dip, expected 0", dut.pix_rst);
        end
        check_status_read(8'h01, "after a lock dip");
        check_status_read(8'h00, "after a read");

        rst_n = 1'b0;
        #2000;
        rst_n = 1'b1;
        check_lock();
        check_status_read(8'h02, "after a reset");
        check_status_read(8'h00, "after a read");
    endtask

    task automatic check_prefix(input string prefix, input bit fresh);
        if (fresh) clear_state();
        check_position(prefix, 0, BOS, fresh);
        for (int i = 0; i < prefix.len(); i++) begin
            check_position(prefix, i + 1, prefix[i] - 8'h61, fresh);
        end
    endtask

    initial begin
        errors = 0;
        rst_n = 1'b1;
        $readmemh("spram.mem", spram_words);
`ifdef BRINGUP
        $readmemh("bringup_prog.mem", prog_words);
        $readmemh("../sim/vectors/prefix_empty/pos0_scores.mem", exp_scores);
`endif

        // Verify reset release and PLL lock
        check_lock();

        // Verify the status flags: reset at power-up, a lock dip without
        // reset, a reset without a lock-lost flag, each cleared by a read
        check_status();

`ifdef BRINGUP
        // Verify output-layer weights write and read back
        check_spram();

        // Verify the program runs, DONE timing and the scores against the
        // Python integer model; the second run starts with DONE high
        write_prog();
        check_run();
        check_scores();
        check_run();
        check_scores();
`else
        // Verify the whole program on every prefix against the Python
        // integer model, then one prefix again over the KV cache and
        // registers left by the previous word, as generate() runs it
        load_images();
        for (int n = 0; n < N_PREFIXES; n++) begin
            check_prefix(prefix_text(n), 1'b1);
        end
        check_prefix(prefix_text(2), 1'b0);
`endif

        // Verify WRITE_CHAR reaches the text buffer
        check_write_char();

        // Verify the hsync period
        check_hsync();

        if (errors == 0) $display("PASSED");
        else             $display("FAILED: %0d errors", errors);
        $stop();
    end

endmodule
