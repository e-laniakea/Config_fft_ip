`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_csd_w8
// Purpose: Constant intra-twiddle W8^K (K = 1 or 3) by CSD shift-and-add,
//          ROM- and DSP-free (cf. CF csd_mult_w16, 1/8-symmetry mapping).
//
//   1/sqrt(2) ~ C/2^24, C = 11863283                        (rel. err 1.7e-8)
//     = 2^24 - 2^22 - 2^20 + 2^18 + 2^16 + 2^10 + 2^8 - 2^4 + 2^2 - 2^0
//   K = 1: W8^1 = (1-j)/sqrt2  : (a+jb)W -> re = (a+b)/sqrt2, im = (b-a)/sqrt2
//   K = 3: W8^3 = (-1-j)/sqrt2 : (a+jb)W -> re = (b-a)/sqrt2, im = (-a-b)/sqrt2
//   y = (u*C + 2^23) >>> 24   (round half up to the input LSB)
//
// Pipeline (3 CC): p0 sum / difference, p1 three partial CSD sums,
//                  p2 final sum, round, >>> 24
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_csd_w8 #(
    parameter W = 18,
    parameter K = 1
)(
    input  wire                clk,
    input  wire                ce,
    input  wire signed [W-1:0] x_re,
    input  wire signed [W-1:0] x_im,
    output reg  signed [W-1:0] y_re,
    output reg  signed [W-1:0] y_im
);
    localparam WP = W + 26;
    localparam [WP-1:0] RND = {{(WP-1){1'b0}}, 1'b1} << 23;

    reg signed [W:0] u, v;

    always @(posedge clk) begin
        if (ce) begin
            if (K == 1) begin
                u <= x_re + x_im;        // re:  a + b
                v <= x_im - x_re;        // im:  b - a
            end else begin
                u <= x_im - x_re;        // re:  b - a
                v <= -x_re - x_im;       // im: -a - b
            end
        end
    end

    wire signed [WP-1:0] ue = u;
    wire signed [WP-1:0] ve = v;
    reg  signed [WP-1:0] u_pa, u_pb, u_pc, v_pa, v_pb, v_pc;

    always @(posedge clk) begin
        if (ce) begin
            u_pa <= (ue <<< 24) - (ue <<< 22) - (ue <<< 20) + (ue <<< 18);
            u_pb <= (ue <<< 16) + (ue <<< 10) + (ue <<< 8);
            u_pc <= RND - (ue <<< 4) + (ue <<< 2) - ue;
            v_pa <= (ve <<< 24) - (ve <<< 22) - (ve <<< 20) + (ve <<< 18);
            v_pb <= (ve <<< 16) + (ve <<< 10) + (ve <<< 8);
            v_pc <= RND - (ve <<< 4) + (ve <<< 2) - ve;
        end
    end

    wire signed [WP-1:0] u_sum = u_pa + u_pb + u_pc;
    wire signed [WP-1:0] v_sum = v_pa + v_pb + v_pc;

    always @(posedge clk) begin
        if (ce) begin
            y_re <= u_sum[24 +: W];
            y_im <= v_sum[24 +: W];
        end
    end

endmodule
