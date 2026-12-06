`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_delay
// Purpose: Latency-matched pass-through for a twiddle lane whose angle is
//          always 0 (k = 0 lane of a stage): replaces a CORDIC rotator by a
//          plain LAT-cycle delay (data without reset -> SRL, valid with reset).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_delay #(
    parameter W   = 18,
    parameter LAT = 19     // >= 2
)(
    input  wire          clk,
    input  wire          ce,
    input  wire          rst,
    input  wire          valid_in,
    input  wire [W-1:0]  x_in,
    input  wire [W-1:0]  y_in,
    output wire          valid_out,
    output wire [W-1:0]  x_out,
    output wire [W-1:0]  y_out
);
    reg [2*W-1:0] d  [0:LAT-1];
    reg [LAT-1:0] vd;
    integer i;

    always @(posedge clk) begin
        if (ce) begin
            d[0] <= {x_in, y_in};
            for (i = 1; i < LAT; i = i + 1)
                d[i] <= d[i-1];
        end
    end

    always @(posedge clk) begin
        if (rst)     vd <= {LAT{1'b0}};
        else if (ce) vd <= {vd[LAT-2:0], valid_in};
    end

    assign x_out     = d[LAT-1][2*W-1:W];
    assign y_out     = d[LAT-1][W-1:0];
    assign valid_out = vd[LAT-1];

endmodule
