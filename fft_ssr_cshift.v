`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_cshift
// Purpose: Circular shift of P = 2^PL parallel complex words (CF Fig.5).
//          DIR = 0 : RCS, output port p gets input port (p - shift) mod P
//          DIR = 1 : LCS, output port p gets input port (p + shift) mod P
//          (LCS is the inverse of RCS). Combinational, lane 0 in the LSBs.
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_cshift #(
    parameter W   = 16,
    parameter PL  = 3,
    parameter DIR = 0
)(
    input  wire [W*(1<<PL)-1:0] x_re_flat,
    input  wire [W*(1<<PL)-1:0] x_im_flat,
    input  wire [PL-1:0]        shift,
    output reg  [W*(1<<PL)-1:0] y_re_flat,
    output reg  [W*(1<<PL)-1:0] y_im_flat
);
    localparam P = 1 << PL;

    integer p;
    reg [PL-1:0] src;

    always @(*) begin
        y_re_flat = {(W*P){1'b0}};
        y_im_flat = {(W*P){1'b0}};
        for (p = 0; p < P; p = p + 1) begin
            src = (DIR == 0) ? (p - shift) : (p + shift);
            y_re_flat[W*p +: W] = x_re_flat[W*src +: W];
            y_im_flat[W*p +: W] = x_im_flat[W*src +: W];
        end
    end

endmodule
