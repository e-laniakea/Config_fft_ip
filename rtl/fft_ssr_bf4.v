`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_bf4
// Purpose: 4-point DFT butterfly (BS_4), W4 = exp(-j*pi/2) = -j
//
//   A = x0 + x2,  B = x0 - x2
//   C = x1 + x3,  D = x1 - x3
//   X[0] = A + C
//   X[1] = B - j*D  =>  re = B_re + D_im,  im = B_im - D_re
//   X[2] = A - C
//   X[3] = B + j*D  =>  re = B_re - D_im,  im = B_im + D_re
//
//   Unscaled: the caller sizes W with the stage growth.
// Latency: combinational
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_bf4 #(
    parameter W = 18
)(
    input  wire signed [W-1:0] x0_re, x0_im,
    input  wire signed [W-1:0] x1_re, x1_im,
    input  wire signed [W-1:0] x2_re, x2_im,
    input  wire signed [W-1:0] x3_re, x3_im,
    output wire signed [W-1:0] y0_re, y0_im,
    output wire signed [W-1:0] y1_re, y1_im,
    output wire signed [W-1:0] y2_re, y2_im,
    output wire signed [W-1:0] y3_re, y3_im
);
    wire signed [W-1:0] Ar = x0_re + x2_re;
    wire signed [W-1:0] Ai = x0_im + x2_im;
    wire signed [W-1:0] Br = x0_re - x2_re;
    wire signed [W-1:0] Bi = x0_im - x2_im;
    wire signed [W-1:0] Cr = x1_re + x3_re;
    wire signed [W-1:0] Ci = x1_im + x3_im;
    wire signed [W-1:0] Dr = x1_re - x3_re;
    wire signed [W-1:0] Di = x1_im - x3_im;

    assign y0_re = Ar + Cr;
    assign y0_im = Ai + Ci;
    assign y1_re = Br + Di;
    assign y1_im = Bi - Dr;
    assign y2_re = Ar - Cr;
    assign y2_im = Ai - Ci;
    assign y3_re = Br - Di;
    assign y3_im = Bi + Dr;

endmodule
