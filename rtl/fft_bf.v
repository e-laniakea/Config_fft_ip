`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_bf.v
// Purpose: Processing elements & convergent rounding:
//            - fft_round_vec : N_CMP signed channels, convergent round >> F (1 CC)
//            - fft_csd_w8    : DSP-free W8^K (K=1,3,7) with convergent round (4 CC)
//            - fft_bs8       : 8-pt DIF butterfly, optional >> 3 scaling (8 CC)
//            - fft_bf        : P/2^R parallel R=1/2/3 butterflies (2, 3, or 8 CC)
// Compatible: Verilog-2001
// =============================================================================

module fft_round_vec #(
    parameter integer N_CMP = 2,
    parameter integer WI    = 24,
    parameter integer F     = 4
)(
    input  wire                     clk,
    input  wire                     ce,
    input  wire [N_CMP*WI-1:0]      x_flat,
    output wire [N_CMP*(WI-F)-1:0]  y_flat
);
    localparam integer WO = WI - F;

    genvar c;
    generate
        for (c = 0; c < N_CMP; c = c + 1) begin : G_CMP
            wire signed [WI-1:0] v = x_flat[WI*c +: WI];
            reg  signed [WO-1:0] q;

            if (F > 1) begin : G_RND
                wire half = v[F-1];
                wire rest = |v[F-2:0];
                wire up   = half & (rest | v[F]);
                always @(posedge clk) begin
                    if (ce) q <= v[WI-1:F] + {{(WO-1){1'b0}}, up};
                end
            end else if (F == 1) begin : G_RND1
                wire up = v[0] & v[1];
                always @(posedge clk) begin
                    if (ce) q <= v[WI-1:1] + {{(WO-1){1'b0}}, up};
                end
            end else begin : G_NORND
                always @(posedge clk) begin
                    if (ce) q <= v;
                end
            end

            assign y_flat[WO*c +: WO] = q;
        end
    endgenerate

endmodule

module fft_csd_w8 #(
    parameter integer W = 18,
    parameter integer K = 1     // 1: (1-j)/sqrt2, 3: (-1-j)/sqrt2, 7: (1+j)/sqrt2
)(
    input  wire                clk,
    input  wire                ce,
    input  wire signed [W-1:0] x_re,
    input  wire signed [W-1:0] x_im,
    output reg  signed [W-1:0] y_re,
    output reg  signed [W-1:0] y_im
);
    // Exact width W + 24: only bits [24+W-1 : 0] are consumed -> zero Synth 8-3936.
    // u, v are signed [W+1:0] so even (-2^(W-1), -2^(W-1)) never overflows.
    localparam integer WP = W + 24;

    reg signed [W+1:0] u, v;
    wire signed [W+1:0] xr_e = {{2{x_re[W-1]}}, x_re};
    wire signed [W+1:0] xi_e = {{2{x_im[W-1]}}, x_im};

    always @(posedge clk) begin
        if (ce) begin
            if (K == 1) begin
                u <= xr_e + xi_e;
                v <= xi_e - xr_e;
            end else if (K == 3) begin
                u <= xi_e - xr_e;
                v <= -xr_e - xi_e;
            end else begin
                u <= xr_e - xi_e;
                v <= xr_e + xi_e;
            end
        end
    end

    wire signed [WP-1:0] ux = {{(WP-W-2){u[W+1]}}, u};
    wire signed [WP-1:0] vx = {{(WP-W-2){v[W+1]}}, v};

    reg signed [WP-1:0] u_pa, u_pb, u_pc;
    reg signed [WP-1:0] v_pa, v_pb, v_pc;

    // 1/sqrt(2) ~ 11863283 / 2^24
    //   = (2^24 - 2^22 - 2^20) + (2^18 + 2^16 + 2^10) + (2^8 - 2^4 + 2^2 - 1)
    // Split into two 3-term ternary sums + one narrow balanced 4-term low sum.
    wire signed [W+10:0] u_lo = {{9{u[W+1]}}, u};
    wire signed [W+10:0] v_lo = {{9{v[W+1]}}, v};
    wire signed [W+10:0] u_pc_lo = ((u_lo <<< 8) - (u_lo <<< 4)) + ((u_lo <<< 2) - u_lo);
    wire signed [W+10:0] v_pc_lo = ((v_lo <<< 8) - (v_lo <<< 4)) + ((v_lo <<< 2) - v_lo);

    always @(posedge clk) begin
        if (ce) begin
            u_pa <= (ux <<< 24) - (ux <<< 22) - (ux <<< 20);
            u_pb <= (ux <<< 18) + (ux <<< 16) + (ux <<< 10);
            u_pc <= {{(WP-W-11){u_pc_lo[W+10]}}, u_pc_lo};
            v_pa <= (vx <<< 24) - (vx <<< 22) - (vx <<< 20);
            v_pb <= (vx <<< 18) + (vx <<< 16) + (vx <<< 10);
            v_pc <= {{(WP-W-11){v_pc_lo[W+10]}}, v_pc_lo};
        end
    end

    // Stage 3: sum the 3 partial products (1 adder level before convergent round)
    reg signed [WP-1:0] u_sum_q, v_sum_q;
    always @(posedge clk) begin
        if (ce) begin
            u_sum_q <= u_pa + u_pb + u_pc;
            v_sum_q <= v_pa + v_pb + v_pc;
        end
    end

    // Stage 4: convergent rounding
    wire u_up = u_sum_q[23] & ((|u_sum_q[22:0]) | u_sum_q[24]);
    wire v_up = v_sum_q[23] & ((|v_sum_q[22:0]) | v_sum_q[24]);

    always @(posedge clk) begin
        if (ce) begin
            y_re <= u_sum_q[24 +: W] + {{(W-1){1'b0}}, u_up};
            y_im <= v_sum_q[24 +: W] + {{(W-1){1'b0}}, v_up};
        end
    end

endmodule

module fft_bs8 #(
    parameter integer WI           = 15,
    parameter integer WO           = 18,
    parameter integer SCALING_MODE = 0
)(
    input  wire             clk,
    input  wire             ce,
    input  wire [WI*8-1:0]  x_re_flat,
    input  wire [WI*8-1:0]  x_im_flat,
    output reg  [WO*8-1:0]  y_re_flat,
    output reg  [WO*8-1:0]  y_im_flat
);
    localparam integer WG = WI + 3;

    wire signed [WG-1:0] xr [0:7];
    wire signed [WG-1:0] xi [0:7];

    genvar gu;
    generate
        for (gu = 0; gu < 8; gu = gu + 1) begin : G_UNPACK
            assign xr[gu] = {{3{x_re_flat[WI*gu+WI-1]}}, x_re_flat[WI*gu +: WI]};
            assign xi[gu] = {{3{x_im_flat[WI*gu+WI-1]}}, x_im_flat[WI*gu +: WI]};
        end
    endgenerate

    // Stage-I: 4 radix-2 butterflies
    reg signed [WG-1:0] u0r [0:3];
    reg signed [WG-1:0] u0i [0:3];
    reg signed [WG-1:0] u1r [0:3];
    reg signed [WG-1:0] u1i [0:3];
    integer s;

    always @(posedge clk) begin
        if (ce) begin
            for (s = 0; s < 4; s = s + 1) begin
                u0r[s] <= xr[s] + xr[s+4];
                u0i[s] <= xi[s] + xi[s+4];
                u1r[s] <= xr[s] - xr[s+4];
                u1i[s] <= xi[s] - xi[s+4];
            end
        end
    end

    // Intra-twiddle W8 (4 CC)
    wire signed [WG-1:0] mj_im = -u1r[2];
    wire [12*WG-1:0] pt_in = {
        mj_im,  u1i[2],
        u1i[0], u1r[0],
        u0i[3], u0r[3], u0i[2], u0r[2],
        u0i[1], u0r[1], u0i[0], u0r[0]
    };
    reg [12*WG-1:0] pt_d1, pt_d2, pt_d3, pt_d4;

    always @(posedge clk) begin
        if (ce) begin
            pt_d1 <= pt_in;
            pt_d2 <= pt_d1;
            pt_d3 <= pt_d2;
            pt_d4 <= pt_d3;
        end
    end

    wire signed [WG-1:0] w13r, w13i, w33r, w33i;
    fft_csd_w8 #(.W(WG), .K(1)) u_tw_s1 (
        .clk (clk), .ce (ce), .x_re (u1r[1]), .x_im (u1i[1]), .y_re (w13r), .y_im (w13i)
    );
    fft_csd_w8 #(.W(WG), .K(3)) u_tw_s3 (
        .clk (clk), .ce (ce), .x_re (u1r[3]), .x_im (u1i[3]), .y_re (w33r), .y_im (w33i)
    );

    // Stage-IIa (registered): 2 radix-4 intermediate sums
    wire signed [WG-1:0] a0r = pt_d4[WG*0  +: WG];
    wire signed [WG-1:0] a0i = pt_d4[WG*1  +: WG];
    wire signed [WG-1:0] a1r = pt_d4[WG*2  +: WG];
    wire signed [WG-1:0] a1i = pt_d4[WG*3  +: WG];
    wire signed [WG-1:0] a2r = pt_d4[WG*4  +: WG];
    wire signed [WG-1:0] a2i = pt_d4[WG*5  +: WG];
    wire signed [WG-1:0] a3r = pt_d4[WG*6  +: WG];
    wire signed [WG-1:0] a3i = pt_d4[WG*7  +: WG];
    wire signed [WG-1:0] c0r = pt_d4[WG*8  +: WG];
    wire signed [WG-1:0] c0i = pt_d4[WG*9  +: WG];
    wire signed [WG-1:0] c2r = pt_d4[WG*10 +: WG];
    wire signed [WG-1:0] c2i = pt_d4[WG*11 +: WG];

    reg signed [WG-1:0] ar0_q, ai0_q, br0_q, bi0_q, cr0_q, ci0_q, dr0_q, di0_q;
    reg signed [WG-1:0] ar1_q, ai1_q, br1_q, bi1_q, cr1_q, ci1_q, dr1_q, di1_q;

    always @(posedge clk) begin
        if (ce) begin
            ar0_q <= a0r + a2r;  ai0_q <= a0i + a2i;
            br0_q <= a0r - a2r;  bi0_q <= a0i - a2i;
            cr0_q <= a1r + a3r;  ci0_q <= a1i + a3i;
            dr0_q <= a1r - a3r;  di0_q <= a1i - a3i;
            ar1_q <= c0r + c2r;  ai1_q <= c0i + c2i;
            br1_q <= c0r - c2r;  bi1_q <= c0i - c2i;
            cr1_q <= w13r + w33r; ci1_q <= w13i + w33i;
            dr1_q <= w13r - w33r; di1_q <= w13i - w33i;
        end
    end

    // Stage-IIb (registered): radix-4 outputs (single adder depth)
    reg signed [WG-1:0] out_r_q [0:7];
    reg signed [WG-1:0] out_i_q [0:7];

    always @(posedge clk) begin
        if (ce) begin
            out_r_q[0] <= ar0_q + cr0_q; out_i_q[0] <= ai0_q + ci0_q;
            out_r_q[2] <= br0_q + di0_q; out_i_q[2] <= bi0_q - dr0_q;
            out_r_q[4] <= ar0_q - cr0_q; out_i_q[4] <= ai0_q - ci0_q;
            out_r_q[6] <= br0_q - di0_q; out_i_q[6] <= bi0_q + dr0_q;

            out_r_q[1] <= ar1_q + cr1_q; out_i_q[1] <= ai1_q + ci1_q;
            out_r_q[3] <= br1_q + di1_q; out_i_q[3] <= bi1_q - dr1_q;
            out_r_q[5] <= ar1_q - cr1_q; out_i_q[5] <= ai1_q - ci1_q;
            out_r_q[7] <= br1_q - di1_q; out_i_q[7] <= bi1_q + dr1_q;
        end
    end

    // Stage-IIc (registered): optional >> 3 convergent rounding
    genvar k;
    generate
        for (k = 0; k < 8; k = k + 1) begin : G_OUT
            if (SCALING_MODE != 0) begin : G_SCL
                wire up_r = out_r_q[k][2] & ((|out_r_q[k][1:0]) | out_r_q[k][3]);
                wire up_i = out_i_q[k][2] & ((|out_i_q[k][1:0]) | out_i_q[k][3]);
                always @(posedge clk) begin
                    if (ce) begin
                        y_re_flat[WO*k +: WO] <= out_r_q[k][WG-1:3] + {{(WO-1){1'b0}}, up_r};
                        y_im_flat[WO*k +: WO] <= out_i_q[k][WG-1:3] + {{(WO-1){1'b0}}, up_i};
                    end
                end
            end else begin : G_NOSCL
                always @(posedge clk) begin
                    if (ce) begin
                        y_re_flat[WO*k +: WO] <= out_r_q[k];
                        y_im_flat[WO*k +: WO] <= out_i_q[k];
                    end
                end
            end
        end
    endgenerate

endmodule

module fft_bf #(
    parameter integer PL           = 3,
    parameter integer R            = 3,
    parameter integer WI           = 15,
    parameter integer WO           = 18,
    parameter integer SCALING_MODE = 0
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire [WI*(1<<PL)-1:0] x_re_flat,
    input  wire [WI*(1<<PL)-1:0] x_im_flat,
    output wire [WO*(1<<PL)-1:0] y_re_flat,
    output wire [WO*(1<<PL)-1:0] y_im_flat
);
    localparam integer P  = 1 << PL;
    localparam integer NG = P >> R;
    localparam integer RX = 1 << R;
    localparam integer WG = WI + R;

    genvar g, l;
    generate
        for (g = 0; g < NG; g = g + 1) begin : G_GRP
            if (R == 3) begin : G_BS8
                fft_bs8 #(
                    .WI(WI), .WO(WO), .SCALING_MODE(SCALING_MODE)
                ) u_bs8 (
                    .clk       (clk),
                    .ce        (ce),
                    .x_re_flat (x_re_flat[WI*8*g +: WI*8]),
                    .x_im_flat (x_im_flat[WI*8*g +: WI*8]),
                    .y_re_flat (y_re_flat[WO*8*g +: WO*8]),
                    .y_im_flat (y_im_flat[WO*8*g +: WO*8])
                );
            end else begin : G_SMALL
                wire signed [WG-1:0] xr [0:RX-1];
                wire signed [WG-1:0] xi [0:RX-1];
                reg  signed [WG-1:0] br_q [0:RX-1];
                reg  signed [WG-1:0] bi_q [0:RX-1];
                reg  [WO*RX-1:0]     yr_q, yi_q;

                for (l = 0; l < RX; l = l + 1) begin : G_UNPACK
                    assign xr[l] = {{R{x_re_flat[WI*(RX*g+l)+WI-1]}}, x_re_flat[WI*(RX*g+l) +: WI]};
                    assign xi[l] = {{R{x_im_flat[WI*(RX*g+l)+WI-1]}}, x_im_flat[WI*(RX*g+l) +: WI]};
                end

                if (R == 2) begin : G_BF4
                    reg signed [WG-1:0] ar_q, ai_q, br0_q, bi0_q, cr_q, ci_q, dr_q, di_q;
                    always @(posedge clk) begin
                        if (ce) begin
                            ar_q  <= xr[0] + xr[2]; ai_q  <= xi[0] + xi[2];
                            br0_q <= xr[0] - xr[2]; bi0_q <= xi[0] - xi[2];
                            cr_q  <= xr[1] + xr[3]; ci_q  <= xi[1] + xi[3];
                            dr_q  <= xr[1] - xr[3]; di_q  <= xi[1] - xi[3];

                            br_q[0] <= ar_q  + cr_q;  bi_q[0] <= ai_q  + ci_q;
                            br_q[1] <= br0_q + di_q;  bi_q[1] <= bi0_q - dr_q;
                            br_q[2] <= ar_q  - cr_q;  bi_q[2] <= ai_q  - ci_q;
                            br_q[3] <= br0_q - di_q;  bi_q[3] <= bi0_q + dr_q;
                        end
                    end
                end else begin : G_BF2
                    always @(posedge clk) begin
                        if (ce) begin
                            br_q[0] <= xr[0] + xr[1]; bi_q[0] <= xi[0] + xi[1];
                            br_q[1] <= xr[0] - xr[1]; bi_q[1] <= xi[0] - xi[1];
                        end
                    end
                end

                for (l = 0; l < RX; l = l + 1) begin : G_REG
                    if (SCALING_MODE != 0) begin : G_SCL
                        if (R == 2) begin : G_S2
                            wire up_r = br_q[l][1] & (br_q[l][0] | br_q[l][2]);
                            wire up_i = bi_q[l][1] & (bi_q[l][0] | bi_q[l][2]);
                            always @(posedge clk) begin
                                if (ce) begin
                                    yr_q[WO*l +: WO] <= br_q[l][WG-1:2] + {{(WO-1){1'b0}}, up_r};
                                    yi_q[WO*l +: WO] <= bi_q[l][WG-1:2] + {{(WO-1){1'b0}}, up_i};
                                end
                            end
                        end else begin : G_S1
                            wire up_r = br_q[l][0] & br_q[l][1];
                            wire up_i = bi_q[l][0] & bi_q[l][1];
                            always @(posedge clk) begin
                                if (ce) begin
                                    yr_q[WO*l +: WO] <= br_q[l][WG-1:1] + {{(WO-1){1'b0}}, up_r};
                                    yi_q[WO*l +: WO] <= bi_q[l][WG-1:1] + {{(WO-1){1'b0}}, up_i};
                                end
                            end
                        end
                    end else begin : G_NOSCL
                        always @(posedge clk) begin
                            if (ce) begin
                                yr_q[WO*l +: WO] <= br_q[l];
                                yi_q[WO*l +: WO] <= bi_q[l];
                            end
                        end
                    end
                end

                assign y_re_flat[WO*RX*g +: WO*RX] = yr_q;
                assign y_im_flat[WO*RX*g +: WO*RX] = yi_q;
            end
        end
    endgenerate

endmodule
`default_nettype wire
