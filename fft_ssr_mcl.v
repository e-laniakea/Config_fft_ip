`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_mcl  (continuous-flow master control logic)
// Purpose: Sequencing controller for the NS memory stages and the output
//          buffer (generic fft2048_master_control_logic). Generates per stage
//          cycle_cnt, set_sel, wr_en, valid_in, and per frame eop / last,
//          supporting CONTINUOUS FLOW: a new N-point frame may start every
//          M = N/P beats, any number of frames overlapped in the pipeline.
//
//   Frame-relative schedule (fft_ssr_plan.vh):
//     stage s writes  MC_WR(s) .. MC_WR(s)+M-1
//     stage s reads   MC_RD(s) = MC_WR(s) + 2^AW(s) ..
//     out buffer      writes MC_WR(NS), reads MC_WR(NS) + M
//     outputs         MC_EOP .. MC_EOP + M - 1
//
// OCCUPANCY - window history (rev. 2):
//   Every stage phase is a fixed offset of the frame start and lasts exactly
//   M beats, and frames only start on M-beat window boundaries. occ(t - d),
//   "did the window containing t - d carry a frame", is therefore read from a
//   short per-window history (one bit per window) and the window phase
//   ph = mc mod M:
//       back = d / M + (ph < d mod M),  occ(t-d) = back ? hist[back-1] : occ_now
//   This replaces the MC_EOP-deep occupancy shift register of fft2048 (~900
//   flip-flops there, ~5000 for 2048 points on one lane).
//
// SET ALTERNATION: set_sel = block parity of the stage counter (blocks of
//   2^AW(s) beats), free-running with mc; read of block B and write of block
//   B+1 use the same address set in the same cycle (in-place alternation).
//
// SOP PROTOCOL (as CF / fft2048):
//   - Idle: a SOP pulse starts the machine; frame data beat 0 must be
//     presented the following (enabled) cycle.
//   - Running: SOP is sampled ONLY during the last beat of each input window
//     (ph == M-1); if high, the next window carries a new frame.
//   - The controller returns to idle once no frame occupies any stage.
//
// Clock enable: all state advances only when ce = 1 (P = 1 mode).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_mcl #(
    parameter NL   = 11,   // log2 N
    parameter PL   = 3,    // log2 core lanes (>= 1)
    parameter NS   = 4,    // number of stages = fp_nstages(NL, PL)
    parameter TWLAT = 25,  // twiddle latency (fp_twlat)
    parameter BAW  = 7
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 rst,
    input  wire                 sop,
    output reg                  eop,
    output reg                  last,
    output reg                  busy,
    output wire [(NL-PL)*NS-1:0] cnt_flat,
    output wire [NS-1:0]        set_sel,
    output wire [NS-1:0]        wr_en,
    output wire [NS-1:0]        valid_in,
    output wire [NL-PL-1:0]     cnt_o,
    output wire                 set_sel_o,
    output wire                 wr_en_o,
    output wire                 valid_in_o
);
    `include "fft_ssr_plan.vh"

    localparam CW     = NL - PL;
    localparam M      = 2 ** CW;
    localparam MC_OWR = fp_mc_wr(NL, PL, NS, TWLAT, BAW);
    localparam MC_ORD = MC_OWR + M;
    localparam MC_EOP = fp_mc_eop(NL, PL, TWLAT, BAW);
    localparam H      = MC_EOP / M + 2;           // history depth (windows)

    reg [CW-1:0] ph;                              // window phase = mc mod M
    reg          occ_now;                         // current window carries a frame
    reg [H-1:0]  hist;                            // hist[j]: window (current - 1 - j)

    wire window_last = (ph == M - 1);
    wire pipe_empty  = !occ_now && (hist == {H{1'b0}});

    // occ(t - d) for a constant d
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

    always @(posedge clk) begin
        if (rst) begin
            busy    <= 1'b0;
            ph      <= {CW{1'b0}};
            occ_now <= 1'b0;
            hist    <= {H{1'b0}};
            eop     <= 1'b0;
            last    <= 1'b0;
        end else if (ce) begin
            // Per-frame eop / last, registered one cycle early
            eop  <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist)
                         && (ph == ((MC_EOP - 1) % M));
            last <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist)
                         && (ph == ((MC_EOP + M - 2) % M));
            if (!busy) begin
                if (sop) begin
                    busy    <= 1'b1;
                    ph      <= {CW{1'b0}};
                    occ_now <= 1'b1;              // first window carries the frame
                    hist    <= {H{1'b0}};
                end
            end else begin
                ph <= ph + 1'b1;
                if (window_last) begin
                    hist    <= {hist[H-2:0], occ_now};
                    occ_now <= sop;               // new frame iff SOP in the last beat
                end
                if (pipe_empty && !sop)
                    busy <= 1'b0;                 // auto-idle: nothing in flight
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
            reg [CW:0] cnt;

            always @(posedge clk) begin
                if (rst)
                    cnt <= {(CW+1){1'b0}};
                else if (ce) begin
                    if (!busy) begin
                        if (sop) cnt <= {(CW+1){1'b0}} - WR;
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
