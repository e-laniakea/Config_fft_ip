`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_twiddle
// Purpose: Inter-stage twiddle of stage s for all P = 2^PL lanes
//          (generalises the S1/S2/S3_CORDIC blocks of fft2048_top).
//
//   After the radix-2^R butterfly of stage s the data carry
//     k_s = lane[R-1:0]                          (bin of this stage)
//     nu  = n mod 2^POS = {t[POS-PL-1:0], t[CW-1:CW-PL]}
//   where t is the stage-output beat (0..2^CW-1): the digits d_(s+1)..d_(S-2)
//   still sit at their input cycle positions t[POS-PL-1:0], and the last
//   digit d_(S-1) was moved to t[CW-1:CW-PL] by the first stage.
//   Twiddle W_(2^NB)^(k_s * nu), NB = POS + R:
//     theta = -(k_s * nu mod 2^NB) * 2^(24-NB)    (2*pi <-> 2^24)
//   Lanes with k_s = 0 have theta = 0 and use a delay line (fft_ssr_delay).
//   Rotator: TW_ARCH = 0 fft_ssr_cordic (LUT only, latency ITER + 3)
//            TW_ARCH = 1/2 fft_ssr_cmult  (ROM + DSP48, latency 8)
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_twiddle #(
    parameter PL   = 3,     // log2 lanes
    parameter CW   = 8,     // log2 beats per frame
    parameter R    = 3,     // radix bits of the stage
    parameter POS  = 8,     // pos_s (bits of nu), >= PL
    parameter W    = 18,    // data width
    parameter ITER = 22,
    parameter G    = 4,
    parameter TW_ARCH = 0,  // 0 = CORDIC, 1/2 = four/three real products
    parameter TW_W    = 25, // TW_ARCH = 1/2: twiddle width
    parameter WIDE    = 0
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  rst,
    input  wire                  valid_in,
    input  wire [W*(1<<PL)-1:0]  x_re_flat,
    input  wire [W*(1<<PL)-1:0]  x_im_flat,
    output wire                  valid_out,
    output wire [W*(1<<PL)-1:0]  y_re_flat,
    output wire [W*(1<<PL)-1:0]  y_im_flat
);
    localparam P  = 1 << PL;
    localparam NB = POS + R;          // log2 of the twiddle period N_s
    localparam WZ = 24;
    localparam TWLAT = (TW_ARCH == 0) ? ITER + 3 : 8;
    // 38 fractional bits leave four bits above the largest coherent
    // 24-bit 2048-point tone (2^34). Explicit small widths remain exact.
    localparam COEF_BITS = (WIDE && TW_W == 25) ? 40 : TW_W;

    // Stage-output beat position (idle between frames)
    reg [CW-1:0] t;

    always @(posedge clk) begin
        if (rst)            t <= {CW{1'b0}};
        else if (ce) begin
            if (!valid_in)  t <= {CW{1'b0}};
            else            t <= t + 1'b1;
        end
    end

    wire [POS-1:0] nu;
    generate
        if (POS > PL) begin : G_NU
            assign nu = {t[POS-PL-1:0], t[CW-1:CW-PL]};
        end else begin : G_NU_TOP
            assign nu = t[CW-1:CW-PL];
        end
    endgenerate

    wire [P-1:0] v;

    genvar l;
    generate
        for (l = 0; l < P; l = l + 1) begin : LANE
            localparam integer KS = l % (1 << R);
            wire [NB-1:0]  k_c   = KS;
            wire [NB-1:0]  m     = {{R{1'b0}}, nu} * k_c;           // mod 2^NB
            wire [NB-1:0]  m_neg = {NB{1'b0}} - m;
            wire [WZ-1:0]  theta = {m_neg, {(WZ-NB){1'b0}}};

            if (KS == 0) begin : G_TRIV
                fft_ssr_delay #(.W(W), .LAT(TWLAT)) u_dly (
                    .clk       (clk),
                    .ce        (ce),
                    .rst       (rst),
                    .valid_in  (valid_in),
                    .x_in      (x_re_flat[W*l +: W]),
                    .y_in      (x_im_flat[W*l +: W]),
                    .valid_out (v[l]),
                    .x_out     (y_re_flat[W*l +: W]),
                    .y_out     (y_im_flat[W*l +: W])
                );
            end else if (TW_ARCH == 1 || TW_ARCH == 2) begin : G_DSP
                fft_ssr_cmult #(.W(W), .NB(NB), .TWW(COEF_BITS), .THREE_MULT(TW_ARCH == 2)) u_cmul (
                    .clk       (clk),
                    .ce        (ce),
                    .rst       (rst),
                    .valid_in  (valid_in),
                    .x_in      (x_re_flat[W*l +: W]),
                    .y_in      (x_im_flat[W*l +: W]),
                    .theta_in  (theta),
                    .valid_out (v[l]),
                    .x_out     (y_re_flat[W*l +: W]),
                    .y_out     (y_im_flat[W*l +: W])
                );
            end else begin : G_ROT
                fft_ssr_cordic #(.W(W), .ITER(ITER), .G(G), .WIDE(WIDE && ITER >= 22)) u_cord (
                    .clk       (clk),
                    .ce        (ce),
                    .rst       (rst),
                    .valid_in  (valid_in),
                    .x_in      (x_re_flat[W*l +: W]),
                    .y_in      (x_im_flat[W*l +: W]),
                    .theta_in  (theta),
                    .valid_out (v[l]),
                    .x_out     (y_re_flat[W*l +: W]),
                    .y_out     (y_im_flat[W*l +: W])
                );
            end
        end
    endgenerate

    assign valid_out = v[0];

endmodule
