////////////////////////////////////////////////////////////////////////////////
// mac_lane
//   Signed 16 x 16 multiply-accumulate lane on one sysDSP block
//   (interface spec section 6). With a, b, en and clr sampled
//   together, en and clr give acc = a x b, en alone acc = acc + a x b,
//   and !en holds acc. Inputs reach acc 3 edges later (input
//   registers, product register, fabric accumulator), one pair per
//   cycle. rst clears the en/clr pipeline but not acc, since every
//   sum starts with clr.
//   Simulation: compile with sim/models/pmi_dsp.sv.
////////////////////////////////////////////////////////////////////////////////

module mac_lane(input  logic               clk,
                input  logic               rst,
                input  logic               en,
                input  logic               clr,
                input  logic signed [15:0] a,
                input  logic signed [15:0] b,
                output logic signed [31:0] acc);

    logic [31:0] prod;

    // syn_preserve: one copy per lane, not one flop driving all lanes
    (* syn_preserve = 1 *) logic en1;
    (* syn_preserve = 1 *) logic clr1;
    (* syn_preserve = 1 *) logic en2;
    (* syn_preserve = 1 *) logic clr2;

    // Stages 1 and 2: multiply; pmi_dsp keeps both registers in the DSP
    pmi_dsp #(
        .A_REG("0b1"),
        .B_REG("0b1"),
        .PIPELINE_16x16_MULT_REG2("0b1"),
        .TOPOUTPUT_SELECT("0b11"),
        .BOTOUTPUT_SELECT("0b11"),
        .A_SIGNED("0b1"),
        .B_SIGNED("0b1")
    ) mult(
        .CLK(clk),
        .CE(1'b1),
        .C(16'h0000),
        .A(a),
        .B(b),
        .D(16'h0000),
        .AHOLD(1'b0),
        .BHOLD(1'b0),
        .CHOLD(1'b0),
        .DHOLD(1'b0),
        .IRSTTOP(1'b0),
        .IRSTBOT(1'b0),
        .ORSTTOP(1'b0),
        .ORSTBOT(1'b0),
        .OLOADTOP(1'b0),
        .OLOADBOT(1'b0),
        .ADDSUBTOP(1'b0),
        .ADDSUBBOT(1'b0),
        .OHOLDTOP(1'b0),
        .OHOLDBOT(1'b0),
        .CI(1'b0),
        .ACCUMCI(1'b0),
        .SIGNEXTIN(1'b0),
        .O(prod),
        .CO(),
        .ACCUMCO(),
        .SIGNEXTOUT()
    );

    // Control pipeline, aligned with the data
    always_ff @(posedge clk)
        if (rst) {en1, clr1, en2, clr2} <= 4'b0000;
        else     {en1, clr1, en2, clr2} <= {en, clr, en1, clr1};

    // Stage 3: fabric accumulator, since the MAC16 accumulator cannot
    // restart from the product. syn_keep puts the clr2 select after
    // the carry chain.
    (* syn_keep = 1 *) logic [31:0] sum;

    assign sum = acc + prod;

    always_ff @(posedge clk)
        if (en2) acc <= clr2 ? $signed(prod) : $signed(sum);

endmodule
