`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_ctrl.v
// Purpose: Fully-registered lookahead master control logic (MCL) for SSR core.
//          Eliminates v1's critical path (hist -> pipe_empty -> sop_ready ->
//          AXIS -> core_sop -> counter reset) by registering win_last_q and
//          pipe_empty_q and pre-loading idle counters to INIT_CNT.
// Compatible: Verilog-2001
// =============================================================================

module fft_ctrl #(
    parameter integer NL          = 11,
    parameter integer PL          = 3,
    parameter integer NS          = 4,
    parameter integer BAW         = 7,
    parameter integer OUT_REORDER = 1
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  aresetn,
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
    `include "fft_plan.vh"

    localparam integer CW     = NL - PL;
    localparam integer M      = 1 << CW;
    localparam integer MC_EOP = fp_mc_eop_cfg(NL, PL, BAW, OUT_REORDER);
    localparam integer H      = (MC_EOP - 1) / M + 2;
    localparam [CW-1:0] FIRST_PH = (MC_EOP - 1) % M;
    localparam [CW-1:0] LAST_PH  = (MC_EOP + M - 2) % M;
    localparam [CW-1:0] WIN_M2   = M - 2;

    reg [CW-1:0] ph;
    reg          win_last_q;
    reg          occ_now;
    reg [H-1:0]  hist;
    reg          pipe_empty_q;
    reg          dir_now;
    reg [H-1:0]  dir_hist;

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

    assign sop_ready    = !busy || pipe_empty_q || win_last_q;
    assign fft_ifft_in  = dir_now;
    assign fft_ifft_out = occ_at(MC_EOP - 1, ph, dir_now, dir_hist);

    always @(posedge clk) begin
        if (!aresetn) begin
            busy         <= 1'b0;
            ph           <= {CW{1'b0}};
            win_last_q   <= 1'b0;
            occ_now      <= 1'b0;
            hist         <= {H{1'b0}};
            pipe_empty_q <= 1'b1;
            dir_now      <= 1'b0;
            dir_hist     <= {H{1'b0}};
            first_out    <= 1'b0;
            last_out     <= 1'b0;
        end else if (ce) begin
            first_out <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist) && (ph == FIRST_PH);
            last_out  <= busy && occ_at(MC_EOP - 1, ph, occ_now, hist) && (ph == LAST_PH);

            if (!busy || pipe_empty_q) begin
                if (sop) begin
                    busy         <= 1'b1;
                    ph           <= {CW{1'b0}};
                    win_last_q   <= 1'b0;
                    occ_now      <= 1'b1;
                    hist         <= {H{1'b0}};
                    pipe_empty_q <= 1'b0;
                    dir_now      <= fft_ifft;
                    dir_hist     <= {H{1'b0}};
                end else begin
                    busy         <= 1'b0;
                    pipe_empty_q <= 1'b1;
                end
            end else begin
                ph         <= ph + 1'b1;
                win_last_q <= (ph == WIN_M2);
                if (win_last_q) begin
                    hist         <= {hist[H-2:0], occ_now};
                    occ_now      <= sop;
                    pipe_empty_q <= !(sop || occ_now || (|hist[H-2:0]));
                    dir_hist     <= {dir_hist[H-2:0], dir_now};
                    dir_now      <= sop ? fft_ifft : 1'b0;
                end
            end
        end
    end

    // Per-stage counters: pre-loaded to INIT_CNT while idle/empty so sop never
    // drives counter reset/set pins.
    genvar s;
    generate
        for (s = 0; s < NS; s = s + 1) begin : G_STG
            localparam integer WR       = fp_mc_wr(NL, PL, s, BAW);
            localparam integer AWS      = fp_aw(NL, PL, s);
            localparam integer RD       = WR + (1 << AWS);
            localparam [CW:0]  INIT_CNT = {(CW+1){1'b0}} - WR[CW:0];
            reg [CW:0] cnt;

            always @(posedge clk) begin
                if (!aresetn) begin
                    cnt <= INIT_CNT;
                end else if (ce) begin
                    if (!busy || pipe_empty_q)
                        cnt <= INIT_CNT;
                    else
                        cnt <= cnt + 1'b1;
                end
            end

            assign cnt_flat[CW*s +: CW] = cnt[CW-1:0];
            assign set_sel[s]           = cnt[AWS];
            assign wr_en[s]             = busy && occ_at(WR, ph, occ_now, hist);
            assign valid_in[s]          = busy && occ_at(RD, ph, occ_now, hist);
        end

        if (OUT_REORDER != 0) begin : G_OUT
            localparam integer WR_O       = fp_mc_wr(NL, PL, NS, BAW);
            localparam integer RD_O       = WR_O + M;
            localparam [CW:0]  INIT_CNT_O = {(CW+1){1'b0}} - WR_O[CW:0];
            reg [CW:0] cnt_out_r;

            always @(posedge clk) begin
                if (!aresetn) begin
                    cnt_out_r <= INIT_CNT_O;
                end else if (ce) begin
                    if (!busy || pipe_empty_q)
                        cnt_out_r <= INIT_CNT_O;
                    else
                        cnt_out_r <= cnt_out_r + 1'b1;
                end
            end

            assign cnt_o      = cnt_out_r[CW-1:0];
            assign set_sel_o  = cnt_out_r[CW];
            assign wr_en_o    = busy && occ_at(WR_O, ph, occ_now, hist);
            assign valid_in_o = busy && occ_at(RD_O, ph, occ_now, hist);
        end else begin : G_NO_OUT
            assign cnt_o      = {CW{1'b0}};
            assign set_sel_o  = 1'b0;
            assign wr_en_o    = 1'b0;
            assign valid_in_o = 1'b0;
        end
    endgenerate

endmodule
`default_nettype wire
