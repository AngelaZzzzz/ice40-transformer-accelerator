////////////////////////////////////////////////////////////////////////////////
// reset_gen
//   Active-high synchronous reset, held for 256 cycles after configuration
//   and after the active-low reset button is released. Relies on iCE40
//   flip-flops initializing to 0.
////////////////////////////////////////////////////////////////////////////////

module reset_gen(input  logic clk,
                 input  logic rst_n_async,
                 output logic rst);

    logic       button_pressed;
    logic [7:0] hold_count = 8'd0;
    logic       run_q      = 1'b0;

    synchronizer #(.WIDTH(1)) button_sync(
        .clk(clk),
        .rst(1'b0),
        .d(~rst_n_async),
        .q(button_pressed)
    );

    always_ff @(posedge clk) begin
        if (button_pressed) hold_count <= 8'd0;
        else if (hold_count != 8'hFF) hold_count <= hold_count + 8'd1;
    end

    always_ff @(posedge clk)
        run_q <= (hold_count == 8'hFF);

    assign rst = ~run_q;

endmodule
