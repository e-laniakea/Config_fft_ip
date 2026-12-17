`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_twiddle.v
// Purpose: SSR inter-stage twiddle unit with 0-DSP trivial stages & shared ROMs:
//            - KS == 0 : SRL delay line
//            - NB <= 2 : W4 pure quadrant rotation (1 CC, 0 DSP)
//            - NB == 3 : W8 quadrant pre-rot + CSD W8 (5 CC, 0 DSP)
//            - NB >= 4 : shared dual-port quarter-wave ROM + 3-mult DSP (8 CC)
// Compatible: Verilog-2001
// =============================================================================

module fft_tw_rom_sp #(
    parameter integer NB  = 11,
    parameter integer TWW = 18,
    parameter integer BAW = 7
)(
    input  wire                   clk,
    input  wire                   ce,
    input  wire        [NB-3:0]   addr,
    output wire signed [TWW-1:0]  c_out,
    output wire signed [TWW-1:0]  s_out
);
    `include "fft_tw_rom.vh"

    localparam integer RB = NB - 2;
    localparam integer TN = 1 << RB;
    localparam integer SH = 9 - RB;

    reg [2*TWW-1:0] q1, q2;
    assign c_out = q2[2*TWW-1:TWW];
    assign s_out = q2[TWW-1:0];

    generate
        if (RB >= BAW) begin : G_BRAM
            (* rom_style = "block" *) reg [2*TWW-1:0] rom [0:TN-1];
            integer ti;
            reg [8:0]  midx;
            reg [39:0] cv, sv;
            initial begin
                for (ti = 0; ti < TN; ti = ti + 1) begin
                    midx    = ti << SH;
                    cv      = tw_scale_val(tw_cos_q512(midx), TWW);
                    sv      = tw_scale_val(tw_sin_q512(midx), TWW);
                    rom[ti] = {cv[TWW-1:0], sv[TWW-1:0]};
                end
            end
            always @(posedge clk) begin
                if (ce) begin
                    q1 <= rom[addr];
                    q2 <= q1;
                end
            end
        end else begin : G_DRAM
            (* rom_style = "distributed" *) reg [2*TWW-1:0] rom [0:TN-1];
            integer ti;
            reg [8:0]  midx;
            reg [39:0] cv, sv;
            initial begin
                for (ti = 0; ti < TN; ti = ti + 1) begin
                    midx    = ti << SH;
                    cv      = tw_scale_val(tw_cos_q512(midx), TWW);
                    sv      = tw_scale_val(tw_sin_q512(midx), TWW);
                    rom[ti] = {cv[TWW-1:0], sv[TWW-1:0]};
                end
            end
            always @(posedge clk) begin
                if (ce) begin
                    q1 <= rom[addr];
                    q2 <= q1;
                end
            end
        end
    endgenerate

endmodule

module fft_tw_rom_dp #(
    parameter integer NB  = 11,
    parameter integer TWW = 18,
    parameter integer BAW = 7
)(
    input  wire                   clk,
    input  wire                   ce,
    input  wire        [NB-3:0]   addr_a,
    input  wire        [NB-3:0]   addr_b,
    output wire signed [TWW-1:0]  c_a,
    output wire signed [TWW-1:0]  s_a,
    output wire signed [TWW-1:0]  c_b,
    output wire signed [TWW-1:0]  s_b
);
    `include "fft_tw_rom.vh"

    localparam integer RB = NB - 2;
    localparam integer TN = 1 << RB;
    localparam integer SH = 9 - RB;

    reg [2*TWW-1:0] qa1, qa2, qb1, qb2;
    assign c_a = qa2[2*TWW-1:TWW];
    assign s_a = qa2[TWW-1:0];
    assign c_b = qb2[2*TWW-1:TWW];
    assign s_b = qb2[TWW-1:0];

    generate
        if (RB >= BAW) begin : G_BRAM
            (* rom_style = "block" *) reg [2*TWW-1:0] rom [0:TN-1];
            integer ti;
            reg [8:0]  midx;
            reg [39:0] cv, sv;
            initial begin
                for (ti = 0; ti < TN; ti = ti + 1) begin
                    midx    = ti << SH;
                    cv      = tw_scale_val(tw_cos_q512(midx), TWW);
                    sv      = tw_scale_val(tw_sin_q512(midx), TWW);
                    rom[ti] = {cv[TWW-1:0], sv[TWW-1:0]};
                end
            end
            always @(posedge clk) begin
                if (ce) begin
                    qa1 <= rom[addr_a];
                    qb1 <= rom[addr_b];
                    qa2 <= qa1;
                    qb2 <= qb1;
                end
            end
        end else begin : G_DRAM
            (* rom_style = "distributed" *) reg [2*TWW-1:0] rom [0:TN-1];
            integer ti;
            reg [8:0]  midx;
            reg [39:0] cv, sv;
            initial begin
                for (ti = 0; ti < TN; ti = ti + 1) begin
                    midx    = ti << SH;
                    cv      = tw_scale_val(tw_cos_q512(midx), TWW);
                    sv      = tw_scale_val(tw_sin_q512(midx), TWW);
                    rom[ti] = {cv[TWW-1:0], sv[TWW-1:0]};
                end
            end
            always @(posedge clk) begin
                if (ce) begin
                    qa1 <= rom[addr_a];
                    qb1 <= rom[addr_b];
                    qa2 <= qa1;
                    qb2 <= qb1;
                end
            end
        end
    endgenerate

endmodule

module fft_twiddle #(
    parameter integer PL   = 3,
    parameter integer CW   = 8,
    parameter integer R    = 3,
    parameter integer POS  = 8,
    parameter integer W    = 18,
    parameter integer TWW  = 18,
    parameter integer BAW  = 7
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  aresetn,
    input  wire                  valid_in,
    input  wire [W*(1<<PL)-1:0]  x_re_flat,
    input  wire [W*(1<<PL)-1:0]  x_im_flat,
    output wire                  valid_out,
    output wire [W*(1<<PL)-1:0]  y_re_flat,
    output wire [W*(1<<PL)-1:0]  y_im_flat
);
    `include "fft_plan.vh"

    localparam integer P      = 1 << PL;
    localparam integer NB     = POS + R;
    localparam integer TWLAT  = fp_twlat(NB);
    localparam integer N_UNIQ = (1 << R) - 1;

    // Beat counter within stage output frame
    reg [CW-1:0] t;
    always @(posedge clk) begin
        if (!aresetn) begin
            t <= {CW{1'b0}};
        end else if (ce) begin
            if (!valid_in) t <= {CW{1'b0}};
            else           t <= t + 1'b1;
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

    // Single shared valid delay line
    reg [TWLAT-1:0] vd;
    generate
        if (TWLAT == 1) begin : G_V1
            always @(posedge clk) begin
                if (!aresetn) vd <= 1'b0;
                else if (ce)  vd <= valid_in;
            end
        end else begin : G_VN
            always @(posedge clk) begin
                if (!aresetn) vd <= {TWLAT{1'b0}};
                else if (ce)  vd <= {vd[TWLAT-2:0], valid_in};
            end
        end
    endgenerate
    assign valid_out = vd[TWLAT-1];

    // Pre-compute unique angles & shared dual-port ROMs for NB >= 4
    wire [1:0]                 u_quad [1:N_UNIQ];
    wire signed [TWW-1:0]      u_c    [1:N_UNIQ];
    wire signed [TWW-1:0]      u_s    [1:N_UNIQ];

    genvar k;
    generate
        if (NB >= 4) begin : G_ROM_POOL
            localparam integer RB = NB - 2;
            wire [RB-1:0] u_ri [1:N_UNIQ];

            for (k = 1; k <= N_UNIQ; k = k + 1) begin : G_ANG
                localparam [NB-1:0] KC = k;
                wire [NB-1:0] m     = {{R{1'b0}}, nu} * KC;
                wire [NB-1:0] m_neg = {NB{1'b0}} - m;
                assign u_quad[k] = m_neg[NB-1:NB-2];
                assign u_ri[k]   = m_neg[NB-3:0];
            end

            for (k = 1; k < N_UNIQ; k = k + 2) begin : G_DP
                fft_tw_rom_dp #(.NB(NB), .TWW(TWW), .BAW(BAW)) u_rom_dp (
                    .clk    (clk),
                    .ce     (ce),
                    .addr_a (u_ri[k]),
                    .addr_b (u_ri[k+1]),
                    .c_a    (u_c[k]),
                    .s_a    (u_s[k]),
                    .c_b    (u_c[k+1]),
                    .s_b    (u_s[k+1])
                );
            end

            // N_UNIQ = 2^R - 1 is always odd, so index N_UNIQ gets 1 SP ROM
            fft_tw_rom_sp #(.NB(NB), .TWW(TWW), .BAW(BAW)) u_rom_sp (
                .clk   (clk),
                .ce    (ce),
                .addr  (u_ri[N_UNIQ]),
                .c_out (u_c[N_UNIQ]),
                .s_out (u_s[N_UNIQ])
            );
        end
    endgenerate

    // Per-lane datapaths
    genvar l;
    generate
        for (l = 0; l < P; l = l + 1) begin : G_LANE
            localparam integer KS = l % (1 << R);
            wire signed [W-1:0] xin_r = x_re_flat[W*l +: W];
            wire signed [W-1:0] xin_i = x_im_flat[W*l +: W];

            if (KS == 0) begin : G_TRIV
                reg [2*W-1:0] dly [0:TWLAT-1];
                integer d;
                always @(posedge clk) begin
                    if (ce) begin
                        dly[0] <= {xin_r, xin_i};
                        for (d = 1; d < TWLAT; d = d + 1)
                            dly[d] <= dly[d-1];
                    end
                end
                assign y_re_flat[W*l +: W] = dly[TWLAT-1][2*W-1:W];
                assign y_im_flat[W*l +: W] = dly[TWLAT-1][W-1:0];
            end else if (NB <= 2) begin : G_W4
                // NB == 2: exact 1-CC quadrant swap/negate, 0 DSP
                localparam [NB-1:0] KC = KS;
                wire [NB-1:0] m     = {{R{1'b0}}, nu} * KC;
                wire [NB-1:0] m_neg = {NB{1'b0}} - m;
                reg signed [W-1:0] yr_q, yi_q;

                always @(posedge clk) begin
                    if (ce) begin
                        case (m_neg[1:0])
                            2'b00:   begin yr_q <=  xin_r; yi_q <=  xin_i; end
                            2'b01:   begin yr_q <= -xin_i; yi_q <=  xin_r; end
                            2'b10:   begin yr_q <= -xin_r; yi_q <= -xin_i; end
                            default: begin yr_q <=  xin_i; yi_q <= -xin_r; end
                        endcase
                    end
                end
                assign y_re_flat[W*l +: W] = yr_q;
                assign y_im_flat[W*l +: W] = yi_q;
            end else if (NB == 3) begin : G_W8
                // NB == 3: 1-CC quadrant pre-rot + 3-CC CSD W8 (0 DSP)
                localparam [2:0] KC = KS;
                wire [2:0] m     = {{R{1'b0}}, nu} * KC;
                wire [2:0] m_neg = 3'd0 - m;
                wire signed [W:0] xe = {xin_r[W-1], xin_r};
                wire signed [W:0] ye = {xin_i[W-1], xin_i};
                reg signed [W:0] x0, y0;
                reg odd0;

                always @(posedge clk) begin
                    if (ce) begin
                        case (m_neg[2:1])
                            2'b00:   begin x0 <=  xe; y0 <=  ye; end
                            2'b01:   begin x0 <= -ye; y0 <=  xe; end
                            2'b10:   begin x0 <= -xe; y0 <= -ye; end
                            default: begin x0 <=  ye; y0 <= -xe; end
                        endcase
                        odd0 <= m_neg[0];
                    end
                end

                // Note: exp(+j*m_neg*2*pi/8): residual bit odd0==1 is +pi/4 -> K=7
                wire signed [W:0] csd_r, csd_i;
                fft_csd_w8 #(.W(W+1), .K(7)) u_csd (
                    .clk (clk), .ce (ce), .x_re (x0), .x_im (y0), .y_re (csd_r), .y_im (csd_i)
                );

                reg [2*W:0] byp [0:FFT_CSD_W8_LAT-1];
                integer d;
                always @(posedge clk) begin
                    if (ce) begin
                        byp[0] <= {odd0, x0[W-1:0], y0[W-1:0]};
                        for (d = 1; d < FFT_CSD_W8_LAT; d = d + 1)
                            byp[d] <= byp[d-1];
                    end
                end

                wire               odd_f = byp[FFT_CSD_W8_LAT-1][2*W];
                wire signed [W-1:0] bx   = byp[FFT_CSD_W8_LAT-1][2*W-1:W];
                wire signed [W-1:0] by   = byp[FFT_CSD_W8_LAT-1][W-1:0];
                assign y_re_flat[W*l +: W] = odd_f ? csd_r[W-1:0] : bx;
                assign y_im_flat[W*l +: W] = odd_f ? csd_i[W-1:0] : by;
            end else begin : G_DSP
                fft_cmult #(.W(W), .TWW(TWW)) u_cmul (
                    .clk     (clk),
                    .ce      (ce),
                    .x_in    (xin_r),
                    .y_in    (xin_i),
                    .quad_in (u_quad[KS]),
                    .c_in    (u_c[KS]),
                    .s_in    (u_s[KS]),
                    .x_out   (y_re_flat[W*l +: W]),
                    .y_out   (y_im_flat[W*l +: W])
                );
            end
        end
    endgenerate

endmodule
`default_nettype wire
