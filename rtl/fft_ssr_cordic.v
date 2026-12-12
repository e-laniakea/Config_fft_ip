`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_cordic
// Purpose: Pipelined CORDIC rotator, ROM-free inter-stage twiddle (CF Fig.13).
//          Rotates (x + jy) by theta, theta in turns: 2*pi <-> 2^24
//          (unsigned; the FFT twiddle angles -2*pi*m/M are exact in it).
//
//   Stage 0  : exact quadrant pre-rotation by q*pi/2, q = theta[23:22]
//              (swap / negate, as CF), residual z0 = theta[21:0] in [0, pi/2)
//   Stage 1..ITER : micro-rotations, alpha_i = atan(2^-i) in 2^28/(2*pi) units
//   Stage ITER+1..ITER+2 : gain correction by 1/A (CSD, 2 CC) and
//              round-half-up to W bits
//   1/A = 0.607252935009 ~ 10188014/2^24                (rel. err 3.4e-8)
//       = (2^23 + 2^21 - 2^18 - 2^15 - 2^12 + 2^10 + 2^8 - 2^4 - 2^1)/2^24
//   The difference from the infinite-iteration gain decreases as O(4^-ITER).
//   Latency: ITER + 3 CC.
//
//   Exact bypass (ZBYP = 1): if the residual angle z0 is 0 (theta a multiple
//   of pi/2, including every theta = 0 twiddle) the quadrant-rotated input is
//   delivered unchanged instead of the CORDIC result, so trivial twiddles add
//   no error (as the trivial-twiddle handling of the Xilinx FFT core).
//
// Keep four extra fractional phase bits internally. All supported FFT angles
// are exact at the input, but rounding each atan to 24 bits accumulated phase
// error and even rounded atan(2^-23) to zero. The interface stays at 24 bits.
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
    parameter ZBYP = 1,    // 1: exact pass-through when the residual angle is 0
    parameter WIDE = 0     // 22..24 stages, fold 14 extra rotations into tail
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
    localparam EXTRA = WIDE ? 16 : 0;
    localparam WZ = 28 + EXTRA;      // internal phase word, 2*pi <-> 2^WZ
    localparam WD = W + 2 + G;       // internal x/y word
    localparam WK = WD + 25 + EXTRA; // gain-correction accumulator
    localparam GS = 24 + EXTRA;      // gain constant scale 2^GS
    localparam [WK-1:0] RND = {{(WK-1){1'b0}}, 1'b1} << (GS + G - 1);

    // atan(2^-i) * 2^44 / (2*pi), rounded. Rounding back to 28 bits
    // reproduces all 24 entries of the narrow phase table exactly.
    function [WZ-1:0] atan_tab;
        input integer i;
        reg [43:0] a44;
        begin
            case (i)
                0:  a44 = 44'd2199023255552;
                1:  a44 = 44'd1298159229407;
                2:  a44 = 44'd685911684590;
                3:  a44 = 44'd348179481054;
                4:  a44 = 44'd174765388006;
                5:  a44 = 44'd87467890064;
                6:  a44 = 44'd43744617923;
                7:  a44 = 44'd21873643805;
                8:  a44 = 44'd10936988781;
                9:  a44 = 44'd5468515251;
                10: a44 = 44'd2734260233;
                11: a44 = 44'd1367130443;
                12: a44 = 44'd683565262;
                13: a44 = 44'd341782636;
                14: a44 = 44'd170891319;
                15: a44 = 44'd85445659;
                16: a44 = 44'd42722830;
                17: a44 = 44'd21361415;
                18: a44 = 44'd10680707;
                19: a44 = 44'd5340354;
                20: a44 = 44'd2670177;
                21: a44 = 44'd1335088;
                22: a44 = 44'd667544;
                23: a44 = 44'd333772;
                24: a44 = 44'd166886;
                25: a44 = 44'd83443;
                26: a44 = 44'd41722;
                27: a44 = 44'd20861;
                28: a44 = 44'd10430;
                29: a44 = 44'd5215;
                30: a44 = 44'd2608;
                31: a44 = 44'd1304;
                32: a44 = 44'd652;
                33: a44 = 44'd326;
                34: a44 = 44'd163;
                35: a44 = 44'd81;
                36: a44 = 44'd41;
                37: a44 = 44'd20;
                default: a44 = 44'd0;
            endcase
            atan_tab = WIDE ? a44 : ((a44 + 44'd32768) >> 16);
        end
    endfunction

    // Width of the residual-angle register after micro-rotation i:
    // |z_(i+1)| <= alpha_i, so bitlength(alpha_i) + 2 bits (sign + margin)
    // suffice, including a margin for angle-table rounding.
    function integer zw_tab;
        input integer i;
        reg [WZ-1:0] a;
        integer b;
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
    wire [1:0]           quad = theta_in[23:22];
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
            z0  <= {2'b00, theta_in[21:0], {(WZ-24){1'b0}}};
            zb0 <= (theta_in[21:0] == 22'd0);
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
            // For wide inputs the final 14 register levels each perform two
            // shift/add steps. Neither the clock-enable nor the latency changes.
            localparam integer PAIR = WIDE && i >= ITER-14;
            localparam integer J = PAIR ? 2*i-(ITER-14) : i;
            wire signed [WZ-1:0] alpha = atan_tab(J);
            wire                 gam   = zc[WZ-1];          // residual < 0
            localparam           ZW    = zw_tab(J+PAIR);    // trimmed angle register
            wire signed [WZ-1:0] zn    = gam ? zc + alpha : zc - alpha;
            reg  signed [WD-1:0] xq, yq;
            reg  signed [ZW-1:0] zq;
            reg                  vq;

            // At the final small-angle step, round |residual| to the nearest
            // of 0, alpha and 2*alpha. This halves the worst angular error
            // without an extra pipeline stage. For i >= 15 the change in gain
            // is below 1.4e-9, well below the fixed CSD gain error.
            wire signed [WD-1:0] dx, dy;
            if (!WIDE && i == ITER-1 && i >= 15) begin : G_FINE
                localparam integer LO = (atan_tab(i) + 1) / 2;
                localparam integer HI = (3 * atan_tab(i)) / 2;
                wire skip = (zc > -LO) && (zc < LO);
                wire dbl  = (zc < -HI) || (zc > HI);
                assign dx = skip ? 1'sd0 : (dbl ? (yc >>> (i-1)) : (yc >>> i));
                assign dy = skip ? 1'sd0 : (dbl ? (xc >>> (i-1)) : (xc >>> i));
            end else begin : G_STEP
                assign dx = yc >>> J;
                assign dy = xc >>> J;
            end
            wire signed [WD-1:0] x1 = gam ? xc + dx : xc - dx;
            wire signed [WD-1:0] y1 = gam ? yc - dy : yc + dy;
            wire signed [WD-1:0] x2, y2;
            wire signed [WZ-1:0] z2;
            if (PAIR) begin : G_PAIR
                wire signed [WZ-1:0] beta = atan_tab(J+1);
                assign x2 = zn[WZ-1] ? x1 + (y1 >>> (J+1)) : x1 - (y1 >>> (J+1));
                assign y2 = zn[WZ-1] ? y1 - (x1 >>> (J+1)) : y1 + (x1 >>> (J+1));
                assign z2 = zn[WZ-1] ? zn + beta : zn - beta;
            end else begin : G_SINGLE
                assign x2 = x1;
                assign y2 = y1;
                assign z2 = zn;
            end
            always @(posedge clk) begin
                if (ce) begin
                    xq <= x2;
                    yq <= y2;
                    zq <= z2[ZW-1:0];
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
    wire signed [WK-1:0] xw = xf;
    wire signed [WK-1:0] yw = yf;
    wire signed [WK-1:0] xk = xw <<< EXTRA;
    wire signed [WK-1:0] yk = yw <<< EXTRA;
    // round(2^40 / A) = 10188014 * 65536 - 22461, still DSP-free.
    function signed [WK-1:0] gain_tail;
        input signed [WK-1:0] x;
        begin
            gain_tail = (x <<< 13) + (x <<< 11) - (x <<< 15)
                      + (x <<< 6) + (x <<< 2) - x;
        end
    endfunction
    reg signed [WK-1:0] xg_d, yg_d;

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
            xg_d <= WIDE ? gain_tail(xw) : 0;
            yg_d <= WIDE ? gain_tail(yw) : 0;
        end
    end

    always @(posedge clk) begin
        if (rst)     vg <= 1'b0;
        else if (ce) vg <= vs[ITER];
    end

    wire signed [WK-1:0] xg = xg_a + xg_b + xg_c + xg_d;
    wire signed [WK-1:0] yg = yg_a + yg_b + yg_c + yg_d;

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
