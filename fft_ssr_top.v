`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_top
// Purpose: Configurable continuous-flow FFT/IFFT IP (generalisation of
//          fft2048_top rev. 2):
//            N = 2^N_LOG2 points,  N_LOG2 = 7..11  (128 .. 2048)
//            P = 2^P_LOG2 lanes,   P_LOG2 = 0..3   (1, 2, 4, 8 samples/clock)
//            W_IN-bit signed I/Q input, unscaled W_IN+1+N_LOG2-bit output
//            (output LSB = input LSB), natural order in and out.
//
// Interface / protocol (identical for every configuration):
//   - Lanes packed lane 0 in the LSBs, lane l at [W*l +: W]. Input beat c of
//     a frame carries samples n = P*c + l; output beat c carries bins
//     k = P*c + l. A frame is M = N/P beats.
//   - Idle: a SOP pulse starts a frame; data beat 0 is presented the NEXT
//     cycle, followed by beats 1..M-1 without gaps.
//   - Running: SOP is sampled only in the last cycle of each M-cycle window;
//     if high, the next window carries a new frame (holding SOP = 1 gives
//     back-to-back frames, one frame every M clocks). Gaps between frames are
//     whole windows.
//   - eop: 1-cycle pulse on the first output beat of a frame; last_out on the
//     last; valid_out high for the M output beats.
//   - fft_ifft constant while frames are in flight; IFFT = conj(FFT(conj(x))),
//     unscaled.
//   - LATENCY counts rising edges from sampling input beat 0 to a downstream
//     register sampling eop. The pin changes after edge LATENCY-1 (NBA);
//     2048 / 8 lanes: 910 capture-to-capture clocks with ITER = 22.
//
// P = 1: the 2-lane core runs on alternate clocks (clock enable): a 1->2
//   input gearbox pairs samples (2c, 2c+1) and a 2->1 output gearbox
//   serialises each output beat. Same protocol, 1 sample per clock.
//
// Arithmetic (rev. 2 of fft2048): W_FRAC fractional guard bits, 24-bit CSD
//   1/sqrt2, convergent output rounding, and inter-stage twiddles by
//     TW_ARCH = 0: ITER-step CORDIC, 24-bit gain constant, exact trivial-
//                  twiddle bypass (LUT only, no DSP / ROM)       [default]
//     TW_ARCH = 1: quarter-wave ROM (TW_W bits) + DSP48 complex multiplier
//
// Compatible: Verilog-2001, Vivado 2018.3+ / Icarus Verilog -g2005
// =============================================================================
module fft_ssr_top #(
    parameter N_LOG2 = 11,   // 7..11
    parameter P_LOG2 = 3,    // 0..3
    parameter W_IN   = 14,   // input I/Q width (8..24)
    parameter ITER   = 22,   // CORDIC micro-rotations (12..24)
    parameter W_FRAC = 5,    // fractional guard bits (0..8)
    parameter CORD_G = 4,    // CORDIC LSB guard bits
    parameter TW_ARCH = 0,   // twiddle: 0 = CORDIC (LUT only), 1 = ROM + DSP48
    parameter TW_W   = 25,   // TW_ARCH = 1: twiddle width (<= 25)
    parameter BAW    = 7     // memories with >= 2^BAW rows use block RAM
)(
    input  wire                                   clk,
    input  wire                                   rst,       // synchronous, active-high
    input  wire                                   sop,
    input  wire                                   fft_ifft,  // 0 = FFT, 1 = IFFT
    input  wire [W_IN*(1<<P_LOG2)-1:0]            x_re_flat,
    input  wire [W_IN*(1<<P_LOG2)-1:0]            x_im_flat,
    output wire                                   eop,
    output wire                                   last_out,
    output wire                                   valid_out,
    output wire [(W_IN+1+N_LOG2)*(1<<P_LOG2)-1:0] y_re_flat,
    output wire [(W_IN+1+N_LOG2)*(1<<P_LOG2)-1:0] y_im_flat
);
    `include "fft_ssr_plan.vh"

    localparam PC      = (P_LOG2 < 1) ? 1 : P_LOG2;     // core lanes (log2)
    localparam WO      = W_IN + 1 + N_LOG2;
    localparam LAT_CORE = fp_mc_eop(N_LOG2, PC, fp_twlat(TW_ARCH, ITER), BAW);
    localparam LATENCY = (P_LOG2 == 0) ? 2 * LAT_CORE + 1 : LAT_CORE;

    generate
        if (P_LOG2 >= 1) begin : G_DIRECT
            fft_ssr_core #(
                .NL(N_LOG2), .PL(P_LOG2), .W_IN(W_IN), .ITER(ITER),
                .W_FRAC(W_FRAC), .CORD_G(CORD_G), .TW_ARCH(TW_ARCH), .TW_W(TW_W),
                .BAW(BAW)
            ) u_core (
                .clk       (clk),
                .ce        (1'b1),
                .rst       (rst),
                .sop       (sop),
                .fft_ifft  (fft_ifft),
                .x_re_flat (x_re_flat),
                .x_im_flat (x_im_flat),
                .eop       (eop),
                .last_out  (last_out),
                .valid_out (valid_out),
                .busy      (),
                .y_re_flat (y_re_flat),
                .y_im_flat (y_im_flat)
            );
        end else begin : G_GEARBOX
            // -----------------------------------------------------------------
            // ce: 1 while the core is idle (so it sees SOP), otherwise every
            // second clock. The first enabled clock after SOP is the one that
            // presents sample 1, so the core beat 0 = {x[1], x[0]}.
            // -----------------------------------------------------------------
            wire busy;
            reg  tog;

            always @(posedge clk) begin
                if (rst || !busy) tog <= 1'b0;
                else              tog <= ~tog;
            end

            wire ce = busy ? tog : 1'b1;

            reg [W_IN-1:0] hold_re, hold_im;          // even sample of the pair
            always @(posedge clk) begin
                if (!ce) begin
                    hold_re <= x_re_flat;
                    hold_im <= x_im_flat;
                end
            end

            wire [2*W_IN-1:0] c_re = {x_re_flat, hold_re};
            wire [2*W_IN-1:0] c_im = {x_im_flat, hold_im};
            wire [2*WO-1:0]   o_re, o_im;
            wire              c_eop, c_last, c_valid;

            fft_ssr_core #(
                .NL(N_LOG2), .PL(1), .W_IN(W_IN), .ITER(ITER),
                .W_FRAC(W_FRAC), .CORD_G(CORD_G), .TW_ARCH(TW_ARCH), .TW_W(TW_W),
                .BAW(BAW)
            ) u_core (
                .clk       (clk),
                .ce        (ce),
                .rst       (rst),
                .sop       (sop),
                .fft_ifft  (fft_ifft),
                .x_re_flat (c_re),
                .x_im_flat (c_im),
                .eop       (c_eop),
                .last_out  (c_last),
                .valid_out (c_valid),
                .busy      (busy),
                .y_re_flat (o_re),
                .y_im_flat (o_im)
            );

            // Core outputs change after an enabled clock and hold for two
            // clocks: lane 0 (bin 2c) while tog = 0, lane 1 (bin 2c+1) next.
            reg            v_q, eop_q, last_q;
            reg [WO-1:0]   yr_q, yi_q;

            always @(posedge clk) begin
                yr_q <= tog ? o_re[2*WO-1:WO] : o_re[WO-1:0];
                yi_q <= tog ? o_im[2*WO-1:WO] : o_im[WO-1:0];
            end

            always @(posedge clk) begin
                if (rst) begin
                    v_q    <= 1'b0;
                    eop_q  <= 1'b0;
                    last_q <= 1'b0;
                end else begin
                    v_q    <= c_valid & busy;
                    eop_q  <= c_eop  & busy & ~tog;
                    last_q <= c_last & busy &  tog;
                end
            end

            assign y_re_flat = yr_q;
            assign y_im_flat = yi_q;
            assign valid_out = v_q;
            assign eop       = eop_q;
            assign last_out  = last_q;
        end
    endgenerate

endmodule
