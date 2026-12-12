`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_top
// Purpose: Configurable continuous-flow FFT/IFFT IP:
//            N = 2^N_LOG2 points,  N_LOG2 = 7..11  (128 .. 2048)
//            P = 2^P_LOG2 lanes,   P_LOG2 = 0..3   (1, 2, 4, 8 samples/clock)
//            W_IN-bit signed I/Q input, unscaled W_IN+1+N_LOG2-bit output
//            (output LSB = input LSB), natural order in, optional natural-
//            order output reorder (OUT_REORDER = 1 default, 0 to bypass).
//
// Interface / protocol (identical for every configuration):
//   - Lanes packed lane 0 in the LSBs, lane l at [W*l +: W]. Input beat c of
//     a frame carries samples n = P*c + l; output beat c carries bins
//     k = P*c + l (natural order when OUT_REORDER = 1). A frame is M = N/P beats.
//   - ce: external synchronous clock enable (tie 1'b1 when free-running).
//   - sop / sop_ready: when sop_ready = 1 (idle, empty, or last beat of an
//     active input window), pulsing sop = 1 accepts a new frame and captures
//     fft_ifft; beat 0 is presented on the NEXT enabled cycle, followed by
//     beats 1..M-1 without gaps.
//   - first_out: 1-cycle pulse on the first output beat of a frame; last_out
//     on the last; valid_out high for the M output beats; fft_ifft_out gives
//     the pipelined direction tag of the frame currently exiting.
//   - LATENCY counts enabled rising edges from sampling input beat 0 to a
//     downstream register sampling first_out.
//
// P = 1: the 2-lane core runs on alternate enabled clocks (clock enable): a
//   1->2 input gearbox pairs samples (2c, 2c+1) and a 2->1 output gearbox
//   serialises each output beat. Same protocol, 1 sample per clock.
//
// Compatible: Verilog-2001, Vivado 2018.3+ / Icarus Verilog -g2005
// =============================================================================
module fft_ssr_top #(
    parameter N_LOG2      = 11,   // 7..11
    parameter P_LOG2      = 3,    // 0..3
    parameter W_IN        = 14,   // input I/Q width (8..24)
    parameter ITER        = 22,   // CORDIC micro-rotations (8..24)
    parameter W_FRAC      = 5,    // fractional guard bits (0..8)
    parameter CORD_G      = 4,    // CORDIC LSB guard bits
    parameter TW_ARCH     = 0,    // twiddle: 0 = CORDIC (LUT only), 1/2 = DSP48 with four/three multipliers
    parameter TW_W        = 25,   // TW_ARCH = 1/2: twiddle width (8..25)
    parameter BAW         = 7,    // memories with >= 2^BAW rows use block RAM
    parameter OUT_REORDER = 1     // 1: natural-order output, 0: native order
)(
    input  wire                                   clk,
    input  wire                                   ce,
    input  wire                                   rst,       // synchronous, active-high
    input  wire                                   sop,
    input  wire                                   fft_ifft,  // 0 = FFT, 1 = IFFT
    input  wire [W_IN*(1<<P_LOG2)-1:0]            x_re_flat,
    input  wire [W_IN*(1<<P_LOG2)-1:0]            x_im_flat,
    output wire                                   sop_ready,
    output wire                                   busy,
    output wire                                   first_out,
    output wire                                   last_out,
    output wire                                   valid_out,
    output wire                                   fft_ifft_out,
    output wire [(W_IN+1+N_LOG2)*(1<<P_LOG2)-1:0] y_re_flat,
    output wire [(W_IN+1+N_LOG2)*(1<<P_LOG2)-1:0] y_im_flat
);
    `include "fft_ssr_plan.vh"

    localparam PC       = (P_LOG2 < 1) ? 1 : P_LOG2;     // core lanes (log2)
    localparam WO       = W_IN + 1 + N_LOG2;
    localparam LAT_CORE = fp_mc_eop_cfg(N_LOG2, PC, fp_twlat(TW_ARCH, ITER), BAW, OUT_REORDER);
    localparam LATENCY  = (P_LOG2 == 0) ? 2 * LAT_CORE + 1 : LAT_CORE;

    // synthesis translate_off
    initial begin
        if (P_LOG2 < 0 || P_LOG2 > 3)
            $fatal(1, "fft_ssr_top: P_LOG2=%0d out of supported range 0..3", P_LOG2);
    end
    // synthesis translate_on

    generate
        if (P_LOG2 >= 1) begin : G_DIRECT
            fft_ssr_core #(
                .NL(N_LOG2), .PL(P_LOG2), .W_IN(W_IN), .ITER(ITER),
                .W_FRAC(W_FRAC), .CORD_G(CORD_G), .TW_ARCH(TW_ARCH), .TW_W(TW_W),
                .BAW(BAW), .OUT_REORDER(OUT_REORDER)
            ) u_core (
                .clk          (clk),
                .ce           (ce),
                .rst          (rst),
                .sop          (sop),
                .fft_ifft     (fft_ifft),
                .x_re_flat    (x_re_flat),
                .x_im_flat    (x_im_flat),
                .first_out    (first_out),
                .last_out     (last_out),
                .valid_out    (valid_out),
                .busy         (busy),
                .sop_ready    (sop_ready),
                .fft_ifft_out (fft_ifft_out),
                .y_re_flat    (y_re_flat),
                .y_im_flat    (y_im_flat)
            );
        end else begin : G_GEARBOX
            // -----------------------------------------------------------------
            // core_ce: enabled while the core is idle (so it sees SOP),
            // otherwise every second enabled clock. The first enabled core
            // clock after SOP presents sample 1, so core beat 0 = {x[1], x[0]}.
            // -----------------------------------------------------------------
            wire core_busy, core_sop_ready;
            reg  tog;

            always @(posedge clk) begin
                if (rst)     tog <= 1'b0;
                else if (ce) tog <= core_busy ? ~tog : 1'b0;
            end

            wire core_ce = ce & (core_busy ? tog : 1'b1);

            reg [W_IN-1:0] hold_re, hold_im;          // even sample of the pair
            always @(posedge clk) begin
                if (ce && core_busy && !tog) begin
                    hold_re <= x_re_flat;
                    hold_im <= x_im_flat;
                end
            end

            wire [2*W_IN-1:0] c_re = {x_re_flat, hold_re};
            wire [2*W_IN-1:0] c_im = {x_im_flat, hold_im};
            wire [2*WO-1:0]   o_re, o_im;
            wire              c_first, c_last, c_valid, c_dir_out;

            fft_ssr_core #(
                .NL(N_LOG2), .PL(1), .W_IN(W_IN), .ITER(ITER),
                .W_FRAC(W_FRAC), .CORD_G(CORD_G), .TW_ARCH(TW_ARCH), .TW_W(TW_W),
                .BAW(BAW), .OUT_REORDER(OUT_REORDER)
            ) u_core (
                .clk          (clk),
                .ce           (core_ce),
                .rst          (rst),
                .sop          (sop),
                .fft_ifft     (fft_ifft),
                .x_re_flat    (c_re),
                .x_im_flat    (c_im),
                .first_out    (c_first),
                .last_out     (c_last),
                .valid_out    (c_valid),
                .busy         (core_busy),
                .sop_ready    (core_sop_ready),
                .fft_ifft_out (c_dir_out),
                .y_re_flat    (o_re),
                .y_im_flat    (o_im)
            );

            // Core outputs change after an enabled core clock and hold for two
            // clocks: lane 0 (bin 2c) while tog = 0, lane 1 (bin 2c+1) next.
            reg            v_q, first_q, last_q, dir_q;
            reg [WO-1:0]   yr_q, yi_q;

            always @(posedge clk) begin
                if (ce) begin
                    yr_q <= tog ? o_re[2*WO-1:WO] : o_re[WO-1:0];
                    yi_q <= tog ? o_im[2*WO-1:WO] : o_im[WO-1:0];
                end
            end

            always @(posedge clk) begin
                if (rst) begin
                    v_q     <= 1'b0;
                    first_q <= 1'b0;
                    last_q  <= 1'b0;
                    dir_q   <= 1'b0;
                end else if (ce) begin
                    v_q     <= c_valid & core_busy;
                    first_q <= c_first & core_busy & ~tog;
                    last_q  <= c_last  & core_busy &  tog;
                    dir_q   <= c_dir_out;
                end
            end

            assign sop_ready    = !core_busy || (tog && core_sop_ready);
            assign busy         = core_busy;
            assign y_re_flat    = yr_q;
            assign y_im_flat    = yi_q;
            assign valid_out    = v_q;
            assign first_out    = first_q;
            assign last_out     = last_q;
            assign fft_ifft_out = dir_q;
        end
    endgenerate

endmodule
