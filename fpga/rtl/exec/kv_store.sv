////////////////////////////////////////////////////////////////////////////////
// kv_store
//   KVSTORE unit writing keys and values into the SPRAM cache
//   (interface spec section 4); always 64 channels, one register read
//   per cycle. K layout (ALT = 0): each byte is written with only lane
//   pos & 7 enabled. V layout (ALT = 1): 8 channels are gathered and
//   written as one word. About 66 cycles. Shared outputs are 0 when
//   unused (OR-bus, spec section 1).
////////////////////////////////////////////////////////////////////////////////

module kv_store
    import gpt_pkg::*;
    (input  logic        clk,
     input  logic        rst,
     input  instr_t      instr,
     input  logic [4:0]  letter,
     input  logic [3:0]  pos,
     input  logic        start,
     output logic        done,
     input  logic [15:0] ra_data,
     output logic [9:0]  ra_addr,
     output logic        sp_we,
     output logic [13:0] sp_addr,
     output logic [63:0] sp_wdata,
     output logic [7:0]  sp_bytemask);

    logic        is_kv, go, alt;
    logic        reading;
    logic [5:0]  c;           // channel being read
    logic [9:0]  ra_ptr;      // 8 src + c, counted so no adder drives ra_addr
    logic        v1;          // ra_data holds channel c1
    logic [5:0]  c1;
    logic [55:0] gath;        // V layout: lanes 0 to 6 of the word
    logic [7:0]  byte1;

    logic        we_q, last_q;
    logic [13:0] addr_q;
    logic [63:0] wdata_q;
    logic [7:0]  mask_q;

    always_ff @(posedge clk)
        is_kv <= (instr.op == OP_KVSTORE);

    assign go    = start && is_kv;
    assign alt   = instr.flags[F_ALT];
    assign byte1 = ra_data[7:0];

    // Read: one channel per cycle; data registers c1, ra_ptr not reset
    always_ff @(posedge clk)
        if (rst) begin
            reading <= 1'b0;
            c       <= '0;
            v1      <= 1'b0;
        end else begin
            v1 <= reading;
            if (go) begin
                reading <= 1'b1;
                c       <= '0;
            end else if (reading) begin
                c <= c + 6'd1;
                if (c == 6'd63) reading <= 1'b0;
            end
        end

    always_ff @(posedge clk) begin
        c1 <= c;
        if (go)           ra_ptr <= {instr.src, 3'b000};
        else if (reading) ra_ptr <= ra_ptr + 10'd1;
    end

    assign ra_addr = reading ? ra_ptr : '0;

    // Write: registered SPRAM port; K writes every channel, V every 8th
    always_ff @(posedge clk)
        if (rst) begin
            we_q   <= 1'b0;
            last_q <= 1'b0;
        end else begin
            we_q   <= 1'b0;
            last_q <= 1'b0;
            if (v1 && (!alt || c1[2:0] == 3'd7)) begin
                we_q   <= 1'b1;
                last_q <= (c1 == 6'd63);
            end
        end

    always_ff @(posedge clk)
        if (v1) begin
            if (!alt) begin
                addr_q  <= instr.base + {7'b0, c1[5:4], 5'b00000}
                           + {9'b0, pos[3], 4'b0000}
                           + {10'b0, c1[3:0]};
                wdata_q <= {8{byte1}};
                mask_q  <= 8'b1 << pos[2:0];
            end else if (c1[2:0] == 3'd7) begin
                addr_q  <= instr.base + {7'b0, c1[5:4], 5'b00000}
                           + {9'b0, c1[3], 4'b0000}
                           + {10'b0, pos};
                wdata_q <= {byte1, gath};
                mask_q  <= 8'hFF;
            end else begin
                gath[8 * c1[2:0] +: 8] <= byte1;
            end
        end

    assign sp_we       = we_q;
    assign sp_addr     = we_q ? addr_q : '0;
    assign sp_wdata    = we_q ? wdata_q : '0;
    assign sp_bytemask = we_q ? mask_q : '0;

    always_ff @(posedge clk)
        if (rst) done <= 1'b0;
        else     done <= we_q && last_q;

endmodule
