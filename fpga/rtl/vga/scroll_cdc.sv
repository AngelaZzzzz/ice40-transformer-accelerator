////////////////////////////////////////////////////////////////////////////////
// scroll_cdc
//   Scroll offset crossing from clk to pix_clk (interface spec section
//   8). The held value passes a 2-flop synchronizer and loads only in
//   vblank after two equal samples, so a settling value is never used
//   and the screen never scrolls mid-frame. Both resets clear it.
////////////////////////////////////////////////////////////////////////////////

module scroll_cdc(input  logic       clk,
                  input  logic       rst,
                  input  logic       we,
                  input  logic [3:0] d,
                  input  logic       pix_clk,
                  input  logic       pix_rst,
                  input  logic       vblank,
                  output logic [3:0] q);

    logic [3:0] held;
    logic [3:0] sync;
    logic [3:0] prev;

    // Core clock: hold the last SCROLL value
    always_ff @(posedge clk) begin
        if (rst)     held <= '0;
        else if (we) held <= d;
    end

    // Pixel clock: synchronize, then load in vblank once stable
    synchronizer #(.WIDTH(4)) held_sync(
        .clk(pix_clk),
        .rst(pix_rst),
        .d(held),
        .q(sync)
    );

    always_ff @(posedge pix_clk) begin
        if (pix_rst) begin
            prev <= '0;
            q    <= '0;
        end else begin
            prev <= sync;
            if (vblank && sync == prev) q <= sync;
        end
    end

endmodule
