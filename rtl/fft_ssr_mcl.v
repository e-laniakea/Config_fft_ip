`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_mcl  (continuous-flow master control logic)
// Purpose: Sequencing controller for the NS memory stages and the output
//          buffer. Generates per stage cycle_cnt, set_sel, wr_en, valid_in,
//          per-frame direction tags (fft_ifft_in / fft_ifft_out), and
//          first_out / last_out / sop_ready, supporting CONTINUOUS FLOW: a new
//          N-point frame may start every M = N/P beats, any number of frames
//          overlapped in the pipeline (including back-to-back mixed FFT/IFFT).
//
//   Frame-relative schedule (fft_ssr_plan.vh):
//     stage s writes  MC_WR(s) .. MC_WR(s)+M-1
//     stage s reads   MC_RD(s) = MC_WR(s) + 2^AW(s) ..
//     out buffer      writes MC_WR(NS), reads MC_WR(NS) + M (when OUT_REORDER=1)
//     outputs         MC_EOP .. MC_EOP + M - 1
//
// OCCUPANCY & DIRECTION - window history (rev. 2+):
//   Every stage phase is a fixed offset of the frame start and lasts exactly
//   M beats, and frames only start on M-beat window boundaries. occ(t - d)
//   and dir(t - d) are therefore read from short per-window histories and
//   the window phase ph = mc mod M.
//
// SOP PROTOCOL:
//   - Idle or pipe_empty: a SOP pulse starts a frame; beat 0 is presented on
//     the following (enabled) cycle.
//   - Running: SOP is sampled ONLY during the last beat of each input window
//     (ph == M-1, reflected by sop_ready); if high, the next window carries a
//     new frame with its captured fft_ifft direction.
//   - The controller returns to idle once no frame occupies any stage.
//
// Clock enable: all state advances only when ce = 1.
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_mcl #(
    parameter NL          = 11,   // log2 N
    parameter PL          = 3,    // log2 core lanes (>= 1)
    parameter NS          = 4,    // number of stages = fp_nstages(NL, PL)
    parameter TWLAT       = 25,   // twiddle latency (fp_twlat)
    parameter BAW         = 7,
    parameter OUT_REORDER = 1     // 1: natural-order output buffer, 0: bypass
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  rst,
    input  wire                  sop,
    input  wire                  fft_ifft,
    output reg                   first_out,
    output reg                   last_out,
    output reg                   busy,
    output wire                  sop_ready,
    output wire                  fft_ifft_in,
    output wire                  fft_ifft_out,
    output wire [(NL-PL)*NS-1:0] cnt_flat,
    output wire [NS-1:0]         set_sel,
    output wire [NS-1:0]         wr_en,
    output wire [NS-1:0]         valid_in,
    output wire [NL-PL-1:0]      cnt_o,
    output wire                  set_sel_o,
    output wire                  wr_en_o,
    output wire                  valid_in_o
);
    `include "fft_ssr_plan.vh"

    localparam CW     = NL - PL;
    localparam M      = 2 ** CW;
    localparam MC_OWR = fp_mc_wr(NL, PL, NS, TWLAT, BAW);
    localparam MC_ORD = MC_OWR + M;
    localparam MC_EOP = fp_mc_eop_cfg(NL, PL, TWLAT, BAW, OUT_REORDER);
    localparam H      = MC_EOP / M + 2;           // history depth (windows)

    reg [CW-1:0] ph;                              // window phase = mc mod M
    reg          occ_now;                         // current window carries a frame
    reg [H-1:0]  hist;                            // hist[j]: window (current - 1 - j)
    reg          dir_now;                         // current window fft_ifft
    reg [H-1:0]  dir_hist;                        // per-window direction history

    wire window_last = (ph == M - 1);
    wire pipe_empty  = !occ_now && (hist == {H{1'b0}});

    // occ(t - d) / dir(t - d) for a constant d
    function occ_at;
        input integer d;
        input [CW-1:0] phase;
        input          now;
        input [H-1:0]  hs;
        integer back;
        begin
            back = d / M + ((phase < (d % M)) ? 1 : 0);
            occ_at = (back == 0) ? now : hs[back - 1];
        end
    endfunction

    assign sop_ready    = !busy || pipe_empty || window_last;
    assign fft_ifft_in  = dir_now;
    assign fft_ifft_out = occ_at(MC_EOP - 1, ph, dir_now, dir_hist);

    always @(posedge clk) begin
        if (rst) begin
            busy      <= 1'b0;
            ph        <= {CW{1'b0}};
            occ_now   <= 1'b0;
            hist      <= {H{1'b0}};
            dir_now   <= 1'b0;
            dir_hist  <= {H{1'b0}};
            first_out <= 1'b0;
            last_out  <= 1'b0;
        end else if (ce) begin
            // Per-frame first_out / last_out, registered one cycle early
            first_out <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist)
                              && (ph == ((MC_EOP - 1) % M));
            last_out  <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist)
                              && (ph == ((MC_EOP + M - 2) % M));
            if (!busy) begin
                if (sop) begin
                    busy     <= 1'b1;
                    ph       <= {CW{1'b0}};
                    occ_now  <= 1'b1;              // first window carries the frame
                    hist     <= {H{1'b0}};
                    dir_now  <= fft_ifft;
                    dir_hist <= {H{1'b0}};
                end
            end else if (pipe_empty) begin
                if (sop) begin
                    ph       <= {CW{1'b0}};
                    occ_now  <= 1'b1;
                    hist     <= {H{1'b0}};
                    dir_now  <= fft_ifft;
                    dir_hist <= {H{1'b0}};
                end else begin
                    busy <= 1'b0;                 // auto-idle: nothing in flight
                end
            end else begin
                ph <= ph + 1'b1;
                if (window_last) begin
                    hist     <= {hist[H-2:0], occ_now};
                    occ_now  <= sop;              // new frame iff SOP in the last beat
                    dir_hist <= {dir_hist[H-2:0], dir_now};
                    dir_now  <= sop ? fft_ifft : 1'b0;
                end
            end
        end
    end

    // =========================================================================
    // Per-stage counters (registered, cnt = mc - MC_WR(s) mod 2^(CW+1))
    // =========================================================================
    genvar s;
    generate
        for (s = 0; s <= NS; s = s + 1) begin : STG
            localparam integer WR  = fp_mc_wr(NL, PL, s, TWLAT, BAW);
            localparam integer AWS = (s < NS) ? fp_aw(NL, PL, s) : CW;
            localparam integer RD  = WR + ((s < NS) ? (1 << AWS) : M);
            localparam [CW:0]  INIT_CNT = {(CW+1){1'b0}} - WR[CW:0];
            reg [CW:0] cnt;

            always @(posedge clk) begin
                if (rst)
                    cnt <= {(CW+1){1'b0}};
                else if (ce) begin
                    if (!busy || pipe_empty) begin
                        if (sop) cnt <= INIT_CNT;
                    end else
                        cnt <= cnt + 1'b1;
                end
            end

            wire we = busy && occ_at(WR, ph, occ_now, hist);
            wire rv = busy && occ_at(RD, ph, occ_now, hist);

            if (s < NS) begin : G_STAGE
                assign cnt_flat[CW*s +: CW] = cnt[CW-1:0];
                assign set_sel[s]           = cnt[AWS];
                assign wr_en[s]             = we;
                assign valid_in[s]          = rv;
            end else begin : G_OUT
                assign cnt_o      = cnt[CW-1:0];
                assign set_sel_o  = cnt[CW];
                assign wr_en_o    = we;
                assign valid_in_o = rv;
            end
        end
    endgenerate

endmodule
