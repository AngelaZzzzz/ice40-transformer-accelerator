////////////////////////////////////////////////////////////////////////////////
// cmd_decoder
//   SPI command decoder (docs/interface_spec.md section 7). spi_slave sends
//   tx_byte during the byte after the one being received, so tx_byte always
//   holds the next byte to send. SPRAM and score reads have 1-cycle latency
//   and are captured into registers. CS rising aborts any command.
//   sb_raddr is cleared between commands and advanced one cycle after the
//   byte that requests the next score, so the score buffer read address
//   does not depend on rx_byte.
//   READ_STATUS captures status into tx_byte on the opcode byte and pulses
//   status_rd in the same cycle, so the source can clear what was read.
////////////////////////////////////////////////////////////////////////////////

module cmd_decoder(input  logic        clk,
                   input  logic        rst,
                   input  logic        cs_active,
                   input  logic        cs_start,
                   input  logic [7:0]  rx_byte,
                   input  logic        rx_valid,
                   input  logic        busy,
                   input  logic [63:0] spi_rdata,
                   input  logic [15:0] sb_rdata,
                   input  logic [7:0]  status,
                   output logic [7:0]  tx_byte,
                   output logic        spi_we,
                   output logic        spi_re,
                   output logic [13:0] spi_addr,
                   output logic [63:0] spi_wdata,
                   output logic        pm_we,
                   output logic [7:0]  pm_waddr,
                   output logic [47:0] pm_wdata,
                   output logic        run,
                   output logic [4:0]  run_letter,
                   output logic [3:0]  run_pos,
                   output logic [4:0]  sb_raddr,
                   output logic        tb_we,
                   output logic [9:0]  tb_addr,
                   output logic [7:0]  tb_data,
                   output logic        scroll_we,
                   output logic [3:0]  scroll_data,
                   output logic        status_rd);

    localparam logic [7:0] WRITE_SPRAM = 8'h01;
    localparam logic [7:0] READ_SPRAM = 8'h02;
    localparam logic [7:0] WRITE_PROG = 8'h03;
    localparam logic [7:0] RUN = 8'h04;
    localparam logic [7:0] READ_SCORES = 8'h05;
    localparam logic [7:0] WRITE_CHAR = 8'h06;
    localparam logic [7:0] SCROLL = 8'h07;
    localparam logic [7:0] READ_STATUS = 8'h08;

    typedef enum logic [2:0] {OPCODE, ADDR_HI, ADDR_LO, ARG, DATA,
                              IGNORE} statetype;
    statetype state;

    // One-hot opcode flags, registered in OPCODE, so the data-phase logic
    // does not decode 8 bits each cycle
    logic        op_wspram, op_rspram, op_wprog, op_rscores, op_wchar;
    logic        op_scroll;
    logic [13:0] addr;
    logic [2:0]  byte_count, next_lane;
    // spi_wdata and pm_wdata are these assembly registers themselves;
    // the next byte arrives long after the one-cycle write strobe.
    logic [63:0] write_word;
    logic [47:0] prog_word;
    logic [63:0] read_word;
    logic [15:0] score_word;
    logic        read_pending, score_req, score_pending, first_read;
    logic        score_inc;
    // addr + 1, registered. Data bytes arrive at least 8 SCK periods
    // apart, so addr_p1 has settled before any byte uses it. READ_SPRAM's
    // first increment also goes through it: ADDR_LO loads addr without the
    // + 1, and addr takes addr_p1 two cycles later (addr_bump, addr_bump_q),
    // long before the first data byte, so no adder follows rx_byte.
    logic [13:0] addr_p1;
    logic        addr_bump;    // READ_SPRAM: advance addr past the first word
    logic        addr_bump_q;  // addr_p1 holds the loaded address + 1
    logic        clear_q;

    assign spi_wdata = write_word;
    assign pm_wdata  = prog_word;

    assign next_lane = byte_count + 3'd1;

    assign status_rd = rx_valid && !clear_q && state == OPCODE &&
                       rx_byte == READ_STATUS;

    always_ff @(posedge clk) begin
        spi_we <= 1'b0;
        spi_re <= 1'b0;
        pm_we <= 1'b0;
        run <= 1'b0;
        tb_we <= 1'b0;
        scroll_we <= 1'b0;
        score_req <= 1'b0;
        score_inc <= 1'b0;
        read_pending <= spi_re;
        score_pending <= score_req;
        clear_q <= rst || !cs_active || cs_start;
        addr_p1 <= addr + 14'd1;
        addr_bump <= 1'b0;
        addr_bump_q <= addr_bump;
        if (addr_bump_q) addr <= addr_p1;

        if (clear_q) begin
            state <= OPCODE;
            tx_byte <= 8'h00;
            byte_count <= 3'd0;
            first_read <= 1'b0;
            sb_raddr <= 5'd0;
        end else begin
            if (score_inc) begin
                sb_raddr <= sb_raddr + 5'd1;
                score_req <= 1'b1;
            end

            if (read_pending) begin
                read_word <= spi_rdata;
                if (first_read) begin
                    tx_byte <= spi_rdata[7:0];
                    first_read <= 1'b0;
                end
            end

            if (score_pending) begin
                score_word <= sb_rdata;
                if (first_read) begin
                    tx_byte <= sb_rdata[15:8];
                    first_read <= 1'b0;
                end
            end

            if (rx_valid) begin
                case (state)
                    OPCODE: begin
                        op_wspram  <= (rx_byte == WRITE_SPRAM);
                        op_rspram  <= (rx_byte == READ_SPRAM);
                        op_wprog   <= (rx_byte == WRITE_PROG);
                        op_rscores <= (rx_byte == READ_SCORES);
                        op_wchar   <= (rx_byte == WRITE_CHAR);
                        op_scroll  <= (rx_byte == SCROLL);
                        byte_count <= 3'd0;
                        case (rx_byte)
                            WRITE_SPRAM, READ_SPRAM, WRITE_CHAR: begin
                                state <= ADDR_HI;
                            end
                            WRITE_PROG: state <= ADDR_LO;
                            RUN, SCROLL: state <= ARG;
                            READ_SCORES: begin
                                score_req <= 1'b1;
                                first_read <= 1'b1;
                                state <= DATA;
                            end
                            READ_STATUS: begin
                                tx_byte <= status;
                                state <= IGNORE;
                            end
                            default: state <= IGNORE;
                        endcase
                    end

                    ADDR_HI: begin
                        addr[13:8] <= rx_byte[5:0];
                        state <= ADDR_LO;
                    end

                    ADDR_LO: begin
                        state <= DATA;
                        if (op_rspram) begin
                            spi_addr <= {addr[13:8], rx_byte};
                            spi_re <= 1'b1;
                            addr <= {addr[13:8], rx_byte};
                            addr_bump <= 1'b1;
                            first_read <= 1'b1;
                        end else begin
                            addr[7:0] <= rx_byte;
                        end
                    end

                    ARG: begin
                        if (op_scroll) begin
                            scroll_data <= rx_byte[3:0];
                            scroll_we <= 1'b1;
                            state <= IGNORE;
                        end else if (byte_count == 3'd0) begin
                            run_letter <= rx_byte[4:0];
                            byte_count <= 3'd1;
                        end else begin
                            run_pos <= rx_byte[3:0];
                            run <= 1'b1;
                            state <= IGNORE;
                        end
                    end

                    DATA: begin
                        // Exactly one flag is set in DATA (one-hot case)
                        case (1'b1)
                            op_wspram: begin
                                write_word[8 * byte_count +: 8] <= rx_byte;
                                if (byte_count == 3'd7) begin
                                    spi_addr <= addr;
                                    spi_we <= ~busy;
                                    addr <= addr_p1;
                                end
                                byte_count <= next_lane;
                            end
                            op_rspram: begin
                                tx_byte <= read_word[8 * next_lane +: 8];
                                byte_count <= next_lane;
                                if (next_lane == 3'd7) begin
                                    spi_addr <= addr;
                                    spi_re <= 1'b1;
                                    addr <= addr_p1;
                                end
                            end
                            op_wprog: begin
                                prog_word <= {prog_word[39:0], rx_byte};
                                if (byte_count == 3'd5) begin
                                    pm_waddr <= addr[7:0];
                                    pm_we <= 1'b1;
                                    addr <= addr_p1;
                                    byte_count <= 3'd0;
                                end else begin
                                    byte_count <= byte_count + 3'd1;
                                end
                            end
                            op_rscores: begin
                                if (byte_count[0] == 1'b0) begin
                                    tx_byte <= score_word[7:0];
                                    score_inc <= 1'b1;
                                end else begin
                                    tx_byte <= score_word[15:8];
                                end
                                byte_count[0] <= ~byte_count[0];
                            end
                            op_wchar: begin
                                tb_we <= 1'b1;
                                tb_addr <= addr[9:0];
                                tb_data <= rx_byte;
                                addr <= addr_p1;
                            end
                            default: state <= IGNORE;
                        endcase
                    end

                    default: state <= IGNORE;
                endcase
            end
        end
    end

endmodule
