`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_cordic
// Purpose: Pipelined CORDIC rotator, ROM-free inter-stage twiddle (CF Fig.13).
//          Rotates (x + jy) by theta, theta in turns: 2*pi <-> 2^24
//          (unsigned; the FFT twiddle angles -2*pi*m/M are exact in it).
//
//   Stage 0  : exact quadrant pre-rotation by q*pi/2, q = theta[23:22]
//              (swap / negate, as CF), residual z0 = theta[21:0] in [0, pi/2)
//   Stage 1..ITER : micro-rotations, alpha_i = atan(2^-i) in 2^24/(2*pi) units
//   Stage ITER+1..ITER+2 : gain correction by 1/A (CSD, 2 CC) and
//              round-half-up to W bits
//   1/A = 0.607252935009 ~ 10188014/2^24                (rel. err 3.4e-8)
//       = (2^23 + 2^21 - 2^18 - 2^15 - 2^12 + 2^10 + 2^8 - 2^4 - 2^1)/2^24
//   1/A depends on ITER by < 2e-10 for ITER >= 12, so one constant serves.
//   Latency: ITER + 3 CC.
//
//   Exact bypass (ZBYP = 1): if the residual angle z0 is 0 (theta a multiple
//   of pi/2, including every theta = 0 twiddle) the quadrant-rotated input is
//   delivered unchanged instead of the CORDIC result, so trivial twiddles add
//   no error (as the trivial-twiddle handling of the Xilinx FFT core).
//
// Accuracy (rev. 2): the micro-rotation residual is <= atan(2^-(ITER-1))
// (ITER = 22: 4.8e-7 rad) and the gain error 3.4e-8; the previous 17-bit gain
// constant (1.8e-6) added up coherently over the three twiddle stages and
// limited the FFT to ~105 dB SNR whatever ITER was.
//
// Internal word: W + 2 MSB guard bits (CORDIC gain 1.647) + G LSB guard bits.
// The residual-angle register shrinks with i (bitlength(alpha_i) + 2 bits).
// Clock enable: every register advances only when ce = 1 (P = 1 mode).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_cordic #(
    parameter W    = 18,   // data word length (in = out)
    parameter ITER = 22,   // micro-rotations, 8..24
    parameter G    = 4,    // LSB guard bits of the micro-rotation datapath
    parameter ZBYP = 1     // 1: exact pass-through when the residual angle is 0
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 rst,
    input  wire                 valid_in,
    input  wire signed [W-1:0]  x_in,
    input  wire signed [W-1:0]  y_in,
    input  wire [23:0]          theta_in,
    output reg                  valid_out,
    output reg  signed [W-1:0]  x_out,
    output reg  signed [W-1:0]  y_out
);
    localparam WZ = 24;              // phase word, 2*pi <-> 2^24
    localparam WD = W + 2 + G;       // internal x/y word
    localparam WK = WD + 25;         // gain-correction accumulator
    localparam GS = 24;              // gain constant scale 2^24
    localparam [WK-1:0] RND = {{(WK-1){1'b0}}, 1'b1} << (GS + G - 1);

    // atan(2^-i) * 2^24 / (2*pi), rounded
    function [WZ-1:0] atan_tab;
        input integer i;
        begin
            case (i)
                0:  atan_tab = 24'd2097152;
                1:  atan_tab = 24'd1238021;
                2:  atan_tab = 24'd654136;
                3:  atan_tab = 24'd332050;
                4:  atan_tab = 24'd166669;
                5:  atan_tab = 24'd83416;
                6:  atan_tab = 24'd41718;
                7:  atan_tab = 24'd20860;
                8:  atan_tab = 24'd10430;
                9:  atan_tab = 24'd5215;
                10: atan_tab = 24'd2608;
                11: atan_tab = 24'd1304;
                12: atan_tab = 24'd652;
                13: atan_tab = 24'd326;
                14: atan_tab = 24'd163;
                15: atan_tab = 24'd81;
                16: atan_tab = 24'd41;
                17: atan_tab = 24'd20;
                18: atan_tab = 24'd10;
                19: atan_tab = 24'd5;
                20: atan_tab = 24'd3;
                21: atan_tab = 24'd1;
                22: atan_tab = 24'd1;
                default: atan_tab = 24'd0;
            endcase
        end
    endfunction

    // Width of the residual-angle register after micro-rotation i:
    // |z_(i+1)| <= alpha_i, so bitlength(alpha_i) + 2 bits (sign + margin)
    // suffice; checked exhaustively over all 2^22 residuals (py/fftmodel.py).
    function integer zw_tab;
        input integer i;
        integer a, b;
        begin
            a = atan_tab(i);
            b = 0;
            while (a > 0) begin
                b = b + 1;
                a = a >> 1;
            end
            zw_tab = (b + 2 > WZ) ? WZ : b + 2;
        end
    endfunction

    // =========================================================================
    // Stage 0: quadrant pre-rotation (exact)
    // =========================================================================
    wire [1:0]           quad = theta_in[WZ-1:WZ-2];
    wire signed [WD-1:0] xe   = {{2{x_in[W-1]}}, x_in, {G{1'b0}}};
    wire signed [WD-1:0] ye   = {{2{y_in[W-1]}}, y_in, {G{1'b0}}};

    reg  signed [WD-1:0] x0, y0;
    reg  signed [WZ-1:0] z0;
    reg                  zb0;
    reg                  v0;

    always @(posedge clk) begin
        if (ce) begin
            case (quad)
                2'b00:   begin x0 <=  xe; y0 <=  ye; end
                2'b01:   begin x0 <= -ye; y0 <=  xe; end
                2'b10:   begin x0 <= -xe; y0 <= -ye; end
                default: begin x0 <=  ye; y0 <= -xe; end
            endcase
            z0  <= {2'b00, theta_in[WZ-3:0]};
            zb0 <= (theta_in[WZ-3:0] == {(WZ-2){1'b0}});
        end
    end

    always @(posedge clk) begin
        if (rst)     v0 <= 1'b0;
        else if (ce) v0 <= valid_in;
    end

    // =========================================================================
    // Micro-rotation chain
    // =========================================================================
    wire [WD*(ITER+1)-1:0] xs;
    wire [WD*(ITER+1)-1:0] ys;
    wire [WZ*(ITER+1)-1:0] zs;
    wire [ITER:0]          vs;

    assign xs[WD-1:0] = x0;
    assign ys[WD-1:0] = y0;
    assign zs[WZ-1:0] = z0;
    assign vs[0]      = v0;

    genvar i;
    generate
        for (i = 0; i < ITER; i = i + 1) begin : CORDIC_ITER
            wire signed [WD-1:0] xc    = xs[WD*i +: WD];
            wire signed [WD-1:0] yc    = ys[WD*i +: WD];
            wire signed [WZ-1:0] zc    = zs[WZ*i +: WZ];
            wire signed [WZ-1:0] alpha = atan_tab(i);
            wire                 gam   = zc[WZ-1];          // residual < 0
            localparam           ZW    = zw_tab(i);         // trimmed angle register
            wire signed [WZ-1:0] zn    = gam ? zc + alpha : zc - alpha;
            reg  signed [WD-1:0] xq, yq;
            reg  signed [ZW-1:0] zq;
            reg                  vq;

            always @(posedge clk) begin
                if (ce) begin
                    xq <= gam ? xc + (yc >>> i) : xc - (yc >>> i);
                    yq <= gam ? yc - (xc >>> i) : yc + (xc >>> i);
                    zq <= zn[ZW-1:0];
                end
            end

            always @(posedge clk) begin
                if (rst)     vq <= 1'b0;
                else if (ce) vq <= vs[i];
            end

            assign xs[WD*(i+1) +: WD] = xq;
            assign ys[WD*(i+1) +: WD] = yq;
            if (ZW < WZ) begin : G_ZEXT
                assign zs[WZ*(i+1) +: WZ] = {{(WZ-ZW){zq[ZW-1]}}, zq};
            end else begin : G_ZFULL
                assign zs[WZ*(i+1) +: WZ] = zq;
            end
            assign vs[i+1]            = vq;
        end
    endgenerate

    // =========================================================================
    // Gain correction by 1/A (CSD, 3 partial sums of <= 3 terms, 2 CC) and
    // output rounding (round half up)
    // =========================================================================
    wire signed [WD-1:0] xf = xs[WD*ITER +: WD];
    wire signed [WD-1:0] yf = ys[WD*ITER +: WD];
    wire signed [WK-1:0] xk = xf;
    wire signed [WK-1:0] yk = yf;

    reg  signed [WK-1:0] xg_a, xg_b, xg_c, yg_a, yg_b, yg_c;
    reg                  vg;

    always @(posedge clk) begin
        if (ce) begin
            xg_a <= (xk <<< 23) + (xk <<< 21) - (xk <<< 18);
            xg_b <= RND - (xk <<< 15) - (xk <<< 12) + (xk <<< 10);
            xg_c <= (xk <<< 8)  - (xk <<< 4)  - (xk <<< 1);
            yg_a <= (yk <<< 23) + (yk <<< 21) - (yk <<< 18);
            yg_b <= RND - (yk <<< 15) - (yk <<< 12) + (yk <<< 10);
            yg_c <= (yk <<< 8)  - (yk <<< 4)  - (yk <<< 1);
        end
    end

    always @(posedge clk) begin
        if (rst)     vg <= 1'b0;
        else if (ce) vg <= vs[ITER];
    end

    wire signed [WK-1:0] xg = xg_a + xg_b + xg_c;
    wire signed [WK-1:0] yg = yg_a + yg_b + yg_c;

    // =========================================================================
    // Exact bypass: quadrant-rotated input delayed to the output stage
    // (ITER + 1 CC: through the micro-rotations and the partial-sum register)
    // =========================================================================
    wire signed [W-1:0] xb, yb;
    wire                zb;

    generate
        if (ZBYP) begin : G_BYP
            reg [2*W:0] byp [0:ITER];               // no reset -> SRL
            integer d;
            always @(posedge clk) begin
                if (ce) begin
                    byp[0] <= {zb0, x0[G +: W], y0[G +: W]};
                    for (d = 1; d <= ITER; d = d + 1)
                        byp[d] <= byp[d-1];
                end
            end
            assign zb = byp[ITER][2*W];
            assign xb = byp[ITER][2*W-1:W];
            assign yb = byp[ITER][W-1:0];
        end else begin : G_NOBYP
            assign zb = 1'b0;
            assign xb = {W{1'b0}};
            assign yb = {W{1'b0}};
        end
    endgenerate

    always @(posedge clk) begin
        if (ce) begin
            x_out <= zb ? xb : xg[GS + G +: W];
            y_out <= zb ? yb : yg[GS + G +: W];
        end
    end

    always @(posedge clk) begin
        if (rst)     valid_out <= 1'b0;
        else if (ce) valid_out <= vg;
    end

endmodule
