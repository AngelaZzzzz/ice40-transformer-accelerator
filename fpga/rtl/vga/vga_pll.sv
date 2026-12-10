////////////////////////////////////////////////////////////////////////////////
// vga_pll
//   25.125 MHz pixel clock PLL from the 12 MHz oscillator (interface
//   spec section 8): one PLL_B in simple feedback, 12 MHz x 67 / 32,
//   within 0.2% of the 25.175 MHz VGA standard. gpt_top does not use
//   lock.
//   Simulation: compile with sim/models/PLL_B.sv.
////////////////////////////////////////////////////////////////////////////////

module vga_pll(input  logic ref_clk,
               input  logic rst_n,
               output logic pix_clk,
               output logic lock);

    logic fb;

    // FILTER_RANGE 1: Radiant's setting for a <= 16 MHz phase detector
    PLL_B #(
        .FEEDBACK_PATH("SIMPLE"),
        .PLLOUT_SELECT_PORTA("GENCLK"),
        .PLLOUT_SELECT_PORTB("GENCLK"),
        .DIVR("0"),
        .DIVF("66"),
        .DIVQ("5"),
        .FILTER_RANGE("1")
    ) pll(
        .REFERENCECLK(ref_clk),
        .FEEDBACK(fb),
        .DYNAMICDELAY7(1'b0),
        .DYNAMICDELAY6(1'b0),
        .DYNAMICDELAY5(1'b0),
        .DYNAMICDELAY4(1'b0),
        .DYNAMICDELAY3(1'b0),
        .DYNAMICDELAY2(1'b0),
        .DYNAMICDELAY1(1'b0),
        .DYNAMICDELAY0(1'b0),
        .BYPASS(1'b0),
        .RESET_N(rst_n),
        .SCLK(1'b0),
        .SDI(1'b0),
        .LATCH(1'b0),
        .INTFBOUT(fb),
        .OUTCORE(),
        .OUTGLOBAL(pix_clk),
        .OUTCOREB(),
        .OUTGLOBALB(),
        .SDO(),
        .LOCK(lock)
    );

endmodule
