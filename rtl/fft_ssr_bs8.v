`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_bs8
// Purpose: 8-point butterfly BS8 (radix-2 x radix-4, cf. CF bs16_unit)
//
//   n = s1 + 4*n' (s1 = 0..3, n' = 0..1),  k = l2 + 2*l1 (l2 = 0..1, l1 = 0..3)
//   X[l2 + 2*l1] = sum_s1 W4^(s1*l1) * W8^(s1*l2) * sum_n' x[s1+4n'] W2^(n'*l2)
//
//   Stage-I : 4 x radix-2                                          -> REG1
//   Twiddle : W8^(s1*l2), only l2 = 1 is non-trivial:
//               s1 = 0 : 1        s1 = 2 : -j (swap/negate, exact)
//               s1 = 1 : W8^1 (fft_ssr_csd_w8, K = 1)
//               s1 = 3 : W8^3 (fft_ssr_csd_w8, K = 3)
//             3 CC; trivial lanes are delayed to match
//   Stage-II: 2 x radix-4, output bin k = l2 + 2*l1 on lane k      -> REG3
//   Latency : 1 + 3 + 1 = 5 CC.
//
// Word length: inputs sign-extended to WO = WI + 3, every node kept at WO.
// Port convention: lane l at [W*l +: W] (lane 0 in the LSBs).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_bs8 #(
    parameter WI = 15,
    parameter WO = 18,
    parameter WIDE = 0
)(
    input  wire             clk,
    input  wire             ce,
    input  wire [WI*8-1:0]  x_re_flat,
    input  wire [WI*8-1:0]  x_im_flat,
    output reg  [WO*8-1:0]  y_re_flat,
    output reg  [WO*8-1:0]  y_im_flat
);

    wire signed [WO-1:0] xr [0:7];
    wire signed [WO-1:0] xi [0:7];

    genvar gu;
    generate
        for (gu = 0; gu < 8; gu = gu + 1) begin : UNPACK
            assign xr[gu] = {{(WO-WI){x_re_flat[WI*gu+WI-1]}}, x_re_flat[WI*gu +: WI]};
            assign xi[gu] = {{(WO-WI){x_im_flat[WI*gu+WI-1]}}, x_im_flat[WI*gu +: WI]};
        end
    endgenerate

    // Stage-I: 4 radix-2 butterflies + Pipeline Register 1
    reg signed [WO-1:0] u0r [0:3];
    reg signed [WO-1:0] u0i [0:3];
    reg signed [WO-1:0] u1r [0:3];
    reg signed [WO-1:0] u1i [0:3];
    integer s;

    always @(posedge clk) begin : REG1
        if (ce) begin
            for (s = 0; s < 4; s = s + 1) begin
                u0r[s] <= xr[s] + xr[s+4];
                u0i[s] <= xi[s] + xi[s+4];
                u1r[s] <= xr[s] - xr[s+4];
                u1i[s] <= xi[s] - xi[s+4];
            end
        end
    end

    // Intra-twiddles W8^(s1*l2) (3 CC)
    wire signed [WO-1:0] mj_im = -u1r[2];

    wire [12*WO-1:0] pt_in = {mj_im,  u1i[2],          // [11] [10]  W8^2 lane
                              u1i[0], u1r[0],          // [9]  [8]   W8^0 lane
                              u0i[3], u0r[3], u0i[2], u0r[2],
                              u0i[1], u0r[1], u0i[0], u0r[0]};
    reg  [12*WO-1:0] pt_d1, pt_d2, pt_d3;

    always @(posedge clk) begin
        if (ce) begin
            pt_d1 <= pt_in;
            pt_d2 <= pt_d1;
            pt_d3 <= pt_d2;
        end
    end

    wire signed [WO-1:0] w13r, w13i, w33r, w33i;

    fft_ssr_csd_w8 #(.W(WO), .K(1), .WIDE(WIDE)) u_tw_s1_l1 (
        .clk (clk), .ce (ce), .x_re (u1r[1]), .x_im (u1i[1]), .y_re (w13r), .y_im (w13i)
    );
    fft_ssr_csd_w8 #(.W(WO), .K(3), .WIDE(WIDE)) u_tw_s3_l1 (
        .clk (clk), .ce (ce), .x_re (u1r[3]), .x_im (u1i[3]), .y_re (w33r), .y_im (w33i)
    );

    wire signed [WO-1:0] t0r0 = pt_d3[WO*0  +: WO];
    wire signed [WO-1:0] t0i0 = pt_d3[WO*1  +: WO];
    wire signed [WO-1:0] t0r1 = pt_d3[WO*2  +: WO];
    wire signed [WO-1:0] t0i1 = pt_d3[WO*3  +: WO];
    wire signed [WO-1:0] t0r2 = pt_d3[WO*4  +: WO];
    wire signed [WO-1:0] t0i2 = pt_d3[WO*5  +: WO];
    wire signed [WO-1:0] t0r3 = pt_d3[WO*6  +: WO];
    wire signed [WO-1:0] t0i3 = pt_d3[WO*7  +: WO];
    wire signed [WO-1:0] t1r0 = pt_d3[WO*8  +: WO];
    wire signed [WO-1:0] t1i0 = pt_d3[WO*9  +: WO];
    wire signed [WO-1:0] t1r2 = pt_d3[WO*10 +: WO];
    wire signed [WO-1:0] t1i2 = pt_d3[WO*11 +: WO];

    // Stage-II: 2 radix-4 butterflies (l2 = 0, 1) over s1, output l1
    wire signed [WO-1:0] b0r [0:3];
    wire signed [WO-1:0] b0i [0:3];
    wire signed [WO-1:0] b1r [0:3];
    wire signed [WO-1:0] b1i [0:3];

    fft_ssr_bf4 #(.W(WO)) u_bf2_l0 (
        .x0_re(t0r0), .x0_im(t0i0), .x1_re(t0r1), .x1_im(t0i1),
        .x2_re(t0r2), .x2_im(t0i2), .x3_re(t0r3), .x3_im(t0i3),
        .y0_re(b0r[0]), .y0_im(b0i[0]), .y1_re(b0r[1]), .y1_im(b0i[1]),
        .y2_re(b0r[2]), .y2_im(b0i[2]), .y3_re(b0r[3]), .y3_im(b0i[3])
    );

    fft_ssr_bf4 #(.W(WO)) u_bf2_l1 (
        .x0_re(t1r0), .x0_im(t1i0), .x1_re(w13r), .x1_im(w13i),
        .x2_re(t1r2), .x2_im(t1i2), .x3_re(w33r), .x3_im(w33i),
        .y0_re(b1r[0]), .y0_im(b1i[0]), .y1_re(b1r[1]), .y1_im(b1i[1]),
        .y2_re(b1r[2]), .y2_im(b1i[2]), .y3_re(b1r[3]), .y3_im(b1i[3])
    );

    // Pipeline Register 3 - bin k = l2 + 2*l1 on lane k
    integer l1;

    always @(posedge clk) begin : REG3
        if (ce) begin
            for (l1 = 0; l1 < 4; l1 = l1 + 1) begin
                y_re_flat[WO*(2*l1)   +: WO] <= b0r[l1];
                y_im_flat[WO*(2*l1)   +: WO] <= b0i[l1];
                y_re_flat[WO*(2*l1+1) +: WO] <= b1r[l1];
                y_im_flat[WO*(2*l1+1) +: WO] <= b1i[l1];
            end
        end
    end

endmodule
