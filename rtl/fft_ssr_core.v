`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_ssr_core.v
// Purpose: Mixed-radix continuous-flow SSR FFT/IFFT core (P = 2, 4, 8).
//          Supports Unscaled (SCALING_MODE=0) and Block-Scaled (SCALING_MODE=1)
//          with 3-mult DSP48 / 0-DSP trivial twiddles and optional natural-order
//          reorder.
// Compatible: Verilog-2001
// =============================================================================

module fft_ssr_core #(
    parameter integer NL           = 11,
    parameter integer PL           = 3,
    parameter integer W_IN         = 14,
    parameter integer W_FRAC       = 4,
    parameter integer TW_W         = 18,
    parameter integer BAW          = 7,
    parameter integer OUT_REORDER  = 1,
    parameter integer SCALING_MODE = 0
)(
    input  wire                                        clk,
    input  wire                                        ce,
    input  wire                                        aresetn,
    input  wire                                        sop,
    input  wire                                        fft_ifft,
    input  wire [W_IN*(1<<PL)-1:0]                     x_re_flat,
    input  wire [W_IN*(1<<PL)-1:0]                     x_im_flat,
    output wire                                        first_out,
    output wire                                        last_out,
    output wire                                        valid_out,
    output wire                                        sop_ready,
    output wire                                        fft_ifft_out,
    output wire [((SCALING_MODE!=0)?(W_IN+1):(W_IN+1+NL))*(1<<PL)-1:0] y_re_flat,
    output wire [((SCALING_MODE!=0)?(W_IN+1):(W_IN+1+NL))*(1<<PL)-1:0] y_im_flat
);
    `include "fft_plan.vh"

    localparam integer P    = 1 << PL;
    localparam integer CW   = NL - PL;
    localparam integer NS   = fp_nstages(NL, PL);
    localparam integer WF   = W_FRAC;
    localparam integer W1   = W_IN + 1;
    localparam integer WMAX = (SCALING_MODE != 0) ? (W_IN + 1 + WF) : (W_IN + 1 + WF + NL);
    localparam integer WR   = fp_wo(NL, W_IN, SCALING_MODE);
    localparam integer SLOT = WMAX * P;

    // Master control
    wire [CW*NS-1:0] cnt_flat;
    wire [NS-1:0]    set_sel, wr_en, valid_in;
    wire [CW-1:0]    cnt_o;
    wire             set_sel_o, wr_en_o, valid_in_o;
    wire             mcl_fft_ifft_in, mcl_fft_ifft_out;

    fft_ctrl #(
        .NL(NL), .PL(PL), .NS(NS), .BAW(BAW), .OUT_REORDER(OUT_REORDER)
    ) u_ctrl (
        .clk          (clk),
        .ce           (ce),
        .aresetn      (aresetn),
        .sop          (sop),
        .fft_ifft     (fft_ifft),
        .first_out    (first_out),
        .last_out     (last_out),
        .busy         (),
        .sop_ready    (sop_ready),
        .fft_ifft_in  (mcl_fft_ifft_in),
        .fft_ifft_out (mcl_fft_ifft_out),
        .cnt_flat     (cnt_flat),
        .set_sel      (set_sel),
        .wr_en        (wr_en),
        .valid_in     (valid_in),
        .cnt_o        (cnt_o),
        .set_sel_o    (set_sel_o),
        .wr_en_o      (wr_en_o),
        .valid_in_o   (valid_in_o)
    );

    wire [SLOT*(NS+1)-1:0] bus_re, bus_im;
    wire                   last_rnd_v;

    // Input sign-extension & conjugate MUX
    genvar ci;
    generate
        for (ci = 0; ci < P; ci = ci + 1) begin : G_CONJ_IN
            wire signed [W1-1:0] xr_e = {x_re_flat[W_IN*ci+W_IN-1], x_re_flat[W_IN*ci +: W_IN]};
            wire signed [W1-1:0] xi_e = {x_im_flat[W_IN*ci+W_IN-1], x_im_flat[W_IN*ci +: W_IN]};
            reg  signed [W1-1:0] xr_q, xi_q;
            always @(posedge clk) begin
                if (ce) begin
                    xr_q <= xr_e;
                    xi_q <= mcl_fft_ifft_in ? -xi_e : xi_e;
                end
            end
            assign bus_re[W1*ci +: W1] = xr_q;
            assign bus_im[W1*ci +: W1] = xi_q;
        end
        if (SLOT > W1 * P) begin : G_PAD_IN
            assign bus_re[SLOT-1 : W1*P] = {(SLOT - W1*P){1'b0}};
            assign bus_im[SLOT-1 : W1*P] = {(SLOT - W1*P){1'b0}};
        end
    endgenerate

    // Mixed-radix DIF stages
    genvar s;
    generate
        for (s = 0; s < NS; s = s + 1) begin : G_STAGE
            localparam integer R    = fp_r(NL, PL, s);
            localparam integer POS  = fp_pos(NL, PL, s);
            localparam integer AW   = fp_aw(NL, PL, s);
            localparam integer SHL  = fp_shlsb(NL, PL, s);
            localparam integer WIN  = fp_stage_win(NL, PL, s, W_IN, WF, SCALING_MODE);
            localparam integer FPD  = (s == 0) ? WF : 0;
            localparam integer WOUT = fp_stage_wout(NL, PL, s, W_IN, WF, SCALING_MODE);

            wire [WOUT*P-1:0] bs_re, bs_im;
            wire              bs_v;

            fft_stage #(
                .PL(PL), .CW(CW), .WI(WIN), .FPAD(FPD), .WO(WOUT),
                .R(R), .AW(AW), .SH_LSB(SHL), .BAW(BAW), .SCALING_MODE(SCALING_MODE)
            ) u_stage (
                .clk       (clk),
                .ce        (ce),
                .aresetn   (aresetn),
                .cycle_cnt (cnt_flat[CW*s +: CW]),
                .set_sel   (set_sel[s]),
                .wr_en     (wr_en[s]),
                .valid_in  (valid_in[s]),
                .x_re_flat (bus_re[SLOT*s +: WIN*P]),
                .x_im_flat (bus_im[SLOT*s +: WIN*P]),
                .y_re_flat (bs_re),
                .y_im_flat (bs_im),
                .valid_out (bs_v)
            );

            if (s < NS - 1) begin : G_TW
                wire [WOUT*P-1:0] tw_re, tw_im;

                fft_twiddle #(
                    .PL(PL), .CW(CW), .R(R), .POS(POS), .W(WOUT),
                    .TWW(TW_W), .BAW(BAW)
                ) u_tw (
                    .clk       (clk),
                    .ce        (ce),
                    .aresetn   (aresetn),
                    .valid_in  (bs_v),
                    .x_re_flat (bs_re),
                    .x_im_flat (bs_im),
                    .valid_out (),
                    .y_re_flat (tw_re),
                    .y_im_flat (tw_im)
                );

                if (SLOT > WOUT * P) begin : G_PAD_TW
                    assign bus_re[SLOT*(s+1) +: SLOT] = {{(SLOT - WOUT*P){1'b0}}, tw_re};
                    assign bus_im[SLOT*(s+1) +: SLOT] = {{(SLOT - WOUT*P){1'b0}}, tw_im};
                end else begin : G_EXACT_TW
                    assign bus_re[SLOT*(s+1) +: SLOT] = tw_re;
                    assign bus_im[SLOT*(s+1) +: SLOT] = tw_im;
                end
            end else begin : G_RND
                wire [2*WR*P-1:0] rd_flat;

                fft_round_vec #(.N_CMP(2*P), .WI(WOUT), .F(WF)) u_rnd (
                    .clk    (clk),
                    .ce     (ce),
                    .x_flat ({bs_im, bs_re}),
                    .y_flat (rd_flat)
                );

                if (OUT_REORDER == 0) begin : G_RDV
                    reg rd_v_q;
                    always @(posedge clk) begin
                        if (!aresetn) rd_v_q <= 1'b0;
                        else if (ce)  rd_v_q <= bs_v;
                    end
                    assign last_rnd_v = rd_v_q;
                end else begin : G_NORDV
                    assign last_rnd_v = 1'b0;
                end

                if (SLOT > WR * P) begin : G_PAD_RD
                    assign bus_re[SLOT*(s+1) +: SLOT] = {{(SLOT - WR*P){1'b0}}, rd_flat[WR*P-1:0]};
                    assign bus_im[SLOT*(s+1) +: SLOT] = {{(SLOT - WR*P){1'b0}}, rd_flat[2*WR*P-1:WR*P]};
                end else begin : G_EXACT_RD
                    assign bus_re[SLOT*(s+1) +: SLOT] = rd_flat[WR*P-1:0];
                    assign bus_im[SLOT*(s+1) +: SLOT] = rd_flat[2*WR*P-1:WR*P];
                end
            end
        end
    endgenerate

    // Optional natural-order output reorder
    wire [WR*P-1:0] o_re, o_im;
    wire            o_valid;

    generate
        if (OUT_REORDER != 0) begin : G_REORDER
            fft_reorder #(.NL(NL), .PL(PL), .W(WR), .BAW(BAW)) u_out (
                .clk       (clk),
                .ce        (ce),
                .aresetn   (aresetn),
                .cycle_cnt (cnt_o),
                .set_sel   (set_sel_o),
                .wr_en     (wr_en_o),
                .valid_in  (valid_in_o),
                .x_re_flat (bus_re[SLOT*NS +: WR*P]),
                .x_im_flat (bus_im[SLOT*NS +: WR*P]),
                .y_re_flat (o_re),
                .y_im_flat (o_im),
                .valid_out (o_valid)
            );
        end else begin : G_BYPASS
            assign o_re    = bus_re[SLOT*NS +: WR*P];
            assign o_im    = bus_im[SLOT*NS +: WR*P];
            assign o_valid = last_rnd_v;
        end
    endgenerate

    // Output conjugate MUX + output register
    genvar co;
    generate
        for (co = 0; co < P; co = co + 1) begin : G_CONJ_OUT
            wire signed [WR-1:0] yr_e = o_re[WR*co +: WR];
            wire signed [WR-1:0] yi_e = o_im[WR*co +: WR];
            reg  signed [WR-1:0] yr_q, yi_q;
            always @(posedge clk) begin
                if (ce) begin
                    yr_q <= yr_e;
                    yi_q <= mcl_fft_ifft_out ? -yi_e : yi_e;
                end
            end
            assign y_re_flat[WR*co +: WR] = yr_q;
            assign y_im_flat[WR*co +: WR] = yi_q;
        end
    endgenerate

    reg out_valid_q, out_dir_q;
    always @(posedge clk) begin
        if (!aresetn) begin
            out_valid_q <= 1'b0;
            out_dir_q   <= 1'b0;
        end else if (ce) begin
            out_valid_q <= o_valid;
            out_dir_q   <= mcl_fft_ifft_out;
        end
    end
    assign valid_out    = out_valid_q;
    assign fft_ifft_out = out_dir_q;

endmodule
`default_nettype wire
