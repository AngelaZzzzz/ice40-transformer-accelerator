////////////////////////////////////////////////////////////////////////////////
// vreg_file
//   1,024 x 16-bit vector register file, 8 EBRs (interface spec
//   section 5): one write port and two 1-cycle read ports, built as
//   two copies written together. INIT_FILE, if given, sets the
//   contents.
////////////////////////////////////////////////////////////////////////////////

module vreg_file #(
    parameter INIT_FILE = ""
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [9:0]  ra_addr,
    input  logic [9:0]  rb_addr,
    input  logic        w_en,
    input  logic [9:0]  w_addr,
    input  logic [15:0] w_data,

    output logic [15:0] ra_data,
    output logic [15:0] rb_data
);

    logic [15:0] mem [0:1023];

    initial if (INIT_FILE != "") $readmemh(INIT_FILE, mem);

    always_ff @(posedge clk) begin
        if (w_en) mem[w_addr] <= w_data;
        ra_data <= mem[ra_addr];
        rb_data <= mem[rb_addr];
    end

endmodule
