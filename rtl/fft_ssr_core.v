`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_core
// Purpose: N = 2^NL point, P = 2^PL lane (PL >= 1) continuous-flow FFT/IFFT,
//          generic form of fft2048_top (rev. 2+ arithmetic). All registers
//          advance only when ce = 1 (tie ce = 1 except in the P = 1 wrapper
//          or when stalling externally).
//
//   Mixed-radix DIF over the plan of fft_ssr_plan.vh (radix 2^r_s, s = 0..NS-1)
//     stage s : field-swap memory (fft_ssr_stage) -> P/2^r_s butterflies
//               -> twiddle W_(N_s)^(k_s*nu_s) (fft_ssr_twiddle: CORDIC or
//               ROM + DSP48 complex multiplier, TW_ARCH), except
//               after the last stage: convergent rounding (fft_ssr_round)
//     optional natural-order ping-pong output buffer (fft_ssr_out_reorder)
//
//   Supports per-frame pipelined fft_ifft direction tags (fft_ifft captured
//   at SOP and propagated via MCL to CONJ_IN and CONJ_OUT).
//
// Latency (first input beat -> first_out) = fp_mc_eop_cfg(NL, PL, TWLAT, BAW, OUT_REORDER) beats.
// Compatible: Verilog-2001, Vivado 2018.3+ / Icarus Verilog -g2005
// =============================================================================
module fft_ssr_core #(
    parameter NL          = 11,   // log2 N
    parameter PL          = 3,    // log2 lanes (1..3)
    parameter W_IN        = 14,   // input I/Q width
    parameter ITER        = 22,   // CORDIC micro-rotations
    parameter W_FRAC      = 5,    // fractional guard bits
    parameter CORD_G      = 4,    // CORDIC LSB guard bits
    parameter TW_ARCH     = 0,    // twiddle: 0 = CORDIC (LUT), 1/2 = DSP48 with four/three multipliers
    parameter TW_W        = 25,   // TW_ARCH = 1/2: twiddle width
    parameter BAW         = 7,    // memories with >= 2^BAW rows use block RAM
    parameter OUT_REORDER = 1     // 1: natural-order output, 0: bypass reorder
)(
    input  wire                           clk,
    input  wire                           ce,
    input  wire                           rst,
    input  wire                           sop,
    input  wire                           fft_ifft,
    input  wire [W_IN*(1<<PL)-1:0]        x_re_flat,
    input  wire [W_IN*(1<<PL)-1:0]        x_im_flat,
    output wire                           first_out,
    output wire                           last_out,
    output wire                           valid_out,
    output wire                           busy,
    output wire                           sop_ready,
    output wire                           fft_ifft_out,
    output wire [(W_IN+1+NL)*(1<<PL)-1:0] y_re_flat,
    output wire [(W_IN+1+NL)*(1<<PL)-1:0] y_im_flat
);
    `include "fft_ssr_plan.vh"

    localparam P     = 1 << PL;
    localparam CW    = NL - PL;
    localparam NS    = fp_nstages(NL, PL);
    localparam WF    = W_FRAC;
    localparam W1    = W_IN + 1;              // stage-0 memory
    localparam WMAX  = W_IN + 1 + WF + NL;    // widest stage word
    localparam WR    = W_IN + 1 + NL;         // output
    localparam SLOT  = WMAX * P;
    localparam TWLAT = fp_twlat(TW_ARCH, ITER);
    // Keep the 8..14-bit arithmetic bit-identical. For wider words protect
    // coefficient precision at the full-quality TW_W / ITER settings.
    localparam WIDE = (W_IN > 14);

    // =========================================================================
    // Master Control Logic
    // =========================================================================
    wire [CW*NS-1:0] cnt_flat;
    wire [NS-1:0]    set_sel, wr_en, valid_in;
    wire [CW-1:0]    cnt_o;
    wire             set_sel_o, wr_en_o, valid_in_o;
    wire             mcl_fft_ifft_in, mcl_fft_ifft_out;

    fft_ssr_mcl #(
        .NL(NL), .PL(PL), .NS(NS), .TWLAT(TWLAT), .BAW(BAW),
        .OUT_REORDER(OUT_REORDER)
    ) u_mcl (
        .clk          (clk),
        .ce           (ce),
        .rst          (rst),
        .sop          (sop),
        .fft_ifft     (fft_ifft),
        .first_out    (first_out),
        .last_out     (last_out),
        .busy         (busy),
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

    // =========================================================================
    // Inter-stage buses: slot s = input of stage s (lane l at [Ws*l +: Ws]),
    // slot NS = rounded output of the last stage.
    // =========================================================================
    wire [SLOT*(NS+1)-1:0] bus_re, bus_im;
    wire [NS:0]            bus_v;

    // Input register, guard-bit extension and conjugate MUX (IFFT)
    genvar ci;
    generate
        for (ci = 0; ci < P; ci = ci + 1) begin : CONJ_IN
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
    endgenerate
    assign bus_re[SLOT-1:W1*P] = {(SLOT-W1*P){1'b0}};
    assign bus_im[SLOT-1:W1*P] = {(SLOT-W1*P){1'b0}};
    assign bus_v[0] = 1'b0;                   // stage 0 is fed by wr_en[0]

    // =========================================================================
    // Stages
    // =========================================================================
    genvar s;
    generate
        for (s = 0; s < NS; s = s + 1) begin : STAGE
            localparam integer R    = fp_r(NL, PL, s);
            localparam integer POS  = fp_pos(NL, PL, s);
            localparam integer AW   = fp_aw(NL, PL, s);
            localparam integer SHL  = fp_shlsb(NL, PL, s);
            localparam integer WIN  = (s == 0) ? W1 : W_IN + 1 + WF + (NL - POS - R);
            localparam integer FPD  = (s == 0) ? WF : 0;
            localparam integer WOUT = W_IN + 1 + WF + (NL - POS);

            wire [WOUT*P-1:0] bs_re, bs_im;
            wire              bs_v;

            fft_ssr_stage #(
                .PL(PL), .CW(CW), .WI(WIN), .FPAD(FPD), .WO(WOUT),
                .R(R), .AW(AW), .SH_LSB(SHL), .BAW(BAW), .WIDE(WIDE)
            ) u_stage (
                .clk       (clk),
                .ce        (ce),
                .rst       (rst),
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

                fft_ssr_twiddle #(
                    .PL(PL), .CW(CW), .R(R), .POS(POS), .W(WOUT),
                    .ITER(ITER), .G(CORD_G), .TW_ARCH(TW_ARCH), .TW_W(TW_W), .WIDE(WIDE)
                ) u_tw (
                    .clk       (clk),
                    .ce        (ce),
                    .rst       (rst),
                    .valid_in  (bs_v),
                    .x_re_flat (bs_re),
                    .x_im_flat (bs_im),
                    .valid_out (bus_v[s+1]),
                    .y_re_flat (tw_re),
                    .y_im_flat (tw_im)
                );
                assign bus_re[SLOT*(s+1) +: SLOT] = {{(SLOT-WOUT*P){1'b0}}, tw_re};
                assign bus_im[SLOT*(s+1) +: SLOT] = {{(SLOT-WOUT*P){1'b0}}, tw_im};
            end else begin : G_RND
                wire [WR*P-1:0] rd_re, rd_im;

                fft_ssr_round #(.PL(PL), .WI(WOUT), .F(WF)) u_rnd (
                    .clk       (clk),
                    .ce        (ce),
                    .rst       (rst),
                    .valid_in  (bs_v),
                    .x_re_flat (bs_re),
                    .x_im_flat (bs_im),
                    .valid_out (bus_v[s+1]),
                    .y_re_flat (rd_re),
                    .y_im_flat (rd_im)
                );
                assign bus_re[SLOT*(s+1) +: SLOT] = {{(SLOT-WR*P){1'b0}}, rd_re};
                assign bus_im[SLOT*(s+1) +: SLOT] = {{(SLOT-WR*P){1'b0}}, rd_im};
            end
        end
    endgenerate

    // =========================================================================
    // Natural-order output buffer (optional)
    // =========================================================================
    wire [WR*P-1:0] o_re, o_im;
    wire            o_valid;

    generate
        if (OUT_REORDER != 0) begin : G_REORDER
            fft_ssr_out_reorder #(.NL(NL), .PL(PL), .W(WR), .BAW(BAW)) u_out (
                .clk       (clk),
                .ce        (ce),
                .rst       (rst),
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
            assign o_valid = bus_v[NS];
        end
    endgenerate

    // =========================================================================
    // Output conjugate MUX + output register
    // =========================================================================
    genvar co;
    generate
        for (co = 0; co < P; co = co + 1) begin : CONJ_OUT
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

    reg out_valid_q;
    reg out_dir_q;
    always @(posedge clk) begin
        if (rst) begin
            out_valid_q <= 1'b0;
            out_dir_q   <= 1'b0;
        end else if (ce) begin
            out_valid_q <= o_valid;
            out_dir_q   <= mcl_fft_ifft_out;
        end
    end
    assign valid_out    = out_valid_q;
    assign fft_ifft_out = out_dir_q;

    // =========================================================================
    // Simulation-only parameter validation and schedule checks
    // =========================================================================
    // synthesis translate_off
    initial begin
        if (NL < 7 || NL > 11 || PL < 1 || PL > 3 || NL < 2*PL)
            $fatal(1, "fft_ssr_core: invalid geometry NL=%0d PL=%0d", NL, PL);
        if (TW_ARCH < 0 || TW_ARCH > 2 || OUT_REORDER < 0 || OUT_REORDER > 1)
            $fatal(1, "fft_ssr_core: invalid TW_ARCH=%0d OUT_REORDER=%0d",TW_ARCH,OUT_REORDER);
        if (W_IN < 8 || W_IN > 24 || ITER < 8 || ITER > 24 || W_FRAC < 0 || W_FRAC > 8 || TW_W < 8 || TW_W > 25)
            $fatal(1, "fft_ssr_core: invalid precision W_IN=%0d ITER=%0d W_FRAC=%0d TW_W=%0d", W_IN, ITER, W_FRAC, TW_W);
    end

    integer sc;
    always @(posedge clk) begin
        if (!rst && ce) begin
            for (sc = 1; sc < NS; sc = sc + 1)
                if (wr_en[sc] !== bus_v[sc])
                    $error("%t fft_ssr_core: stage %0d write window misaligned", $time, sc);
            if (wr_en_o !== bus_v[NS])
                $error("%t fft_ssr_core: output buffer write window misaligned", $time);
            if ((first_out || last_out) && !valid_out)
                $error("%t fft_ssr_core: first_out/last_out outside valid_out", $time);
        end
    end
    // synthesis translate_on

endmodule
