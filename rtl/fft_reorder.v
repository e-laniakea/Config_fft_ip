`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_reorder.v
// Purpose: Natural-order ping-pong output buffer for SSR core (PL >= 1).
//          Uses fft_sdp_mem with RD_LAT=2 (DO_REG) for BRAM or 0 for LUTRAM.
// Compatible: Verilog-2001
// =============================================================================

module fft_reorder #(
    parameter integer NL  = 11,
    parameter integer PL  = 3,
    parameter integer W   = 26,
    parameter integer BAW = 7
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 aresetn,
    input  wire [NL-PL-1:0]     cycle_cnt,
    input  wire                 set_sel,
    input  wire                 wr_en,
    input  wire                 valid_in,
    input  wire [W*(1<<PL)-1:0] x_re_flat,
    input  wire [W*(1<<PL)-1:0] x_im_flat,
    output reg  [W*(1<<PL)-1:0] y_re_flat,
    output reg  [W*(1<<PL)-1:0] y_im_flat,
    output reg                  valid_out
);
    `include "fft_plan.vh"

    localparam integer P      = 1 << PL;
    localparam integer CW     = NL - PL;
    localparam integer AW     = CW + 1;
    localparam integer RD_LAT = (AW >= BAW) ? 2 : 0;

    wire [PL-1:0] k0_w;
    wire [CW-1:0] cp_w;

    genvar j;
    generate
        for (j = 0; j < PL; j = j + 1) begin : G_K0
            localparam integer Q = fp_kloc(NL, PL, j);
            assign k0_w[j] = cycle_cnt[Q];
        end
        for (j = PL; j < CW; j = j + 1) begin : G_KMID
            localparam integer Q = fp_kloc(NL, PL, j);
            assign cp_w[j-PL] = cycle_cnt[Q];
        end
        for (j = CW - PL; j < CW; j = j + 1) begin : G_KTOP
            assign cp_w[j] = 1'b0;
        end
    endgenerate

    // Write-side RCS by k0_w
    wire [W*P-1:0] routed_re, routed_im;
    genvar rp;
    generate
        for (rp = 0; rp < P; rp = rp + 1) begin : G_RCS
            wire [PL-1:0] rp_idx = rp;
            wire [PL-1:0] src    = rp_idx - k0_w;
            assign routed_re[W*rp +: W] = x_re_flat[W*src +: W];
            assign routed_im[W*rp +: W] = x_im_flat[W*src +: W];
        end
    endgenerate

    wire [W*P-1:0] mem_re, mem_im;
    wire [AW-1:0]  rd_addr = {~set_sel, cycle_cnt};

    genvar bk;
    generate
        for (bk = 0; bk < P; bk = bk + 1) begin : G_BANKS
            localparam [PL-1:0] BANK_ID = bk;
            wire [PL-1:0] ks_b    = BANK_ID - k0_w;
            wire [CW-1:0] cp_b    = cp_w | ({{(CW-PL){1'b0}}, ks_b} << (CW - PL));
            wire [AW-1:0] wr_addr = {set_sel, cp_b};

            fft_sdp_mem #(.W(W), .AW(AW), .BAW(BAW)) u_mem (
                .clk     (clk),
                .ce      (ce),
                .wr_en   (wr_en),
                .wr_addr (wr_addr),
                .wr_re   (routed_re[W*bk +: W]),
                .wr_im   (routed_im[W*bk +: W]),
                .rd_addr (rd_addr),
                .rd_re   (mem_re[W*bk +: W]),
                .rd_im   (mem_im[W*bk +: W])
            );
        end
    endgenerate

    // Read-side LCS alignment (RD_LAT = 2 for BRAM DO_REG, 0 for LUTRAM)
    wire [PL-1:0] lcs_shift;
    wire          lcs_valid;

    generate
        if (RD_LAT == 2) begin : G_RD2
            reg [PL-1:0] shift_d1, shift_d2;
            reg          valid_d1, valid_d2;
            always @(posedge clk) begin
                if (ce) begin
                    shift_d1 <= cycle_cnt[CW-1:CW-PL];
                    shift_d2 <= shift_d1;
                end
            end
            always @(posedge clk) begin
                if (!aresetn) begin
                    valid_d1 <= 1'b0;
                    valid_d2 <= 1'b0;
                end else if (ce) begin
                    valid_d1 <= valid_in;
                    valid_d2 <= valid_d1;
                end
            end
            assign lcs_shift = shift_d2;
            assign lcs_valid = valid_d2;
        end else begin : G_RD0
            assign lcs_shift = cycle_cnt[CW-1:CW-PL];
            assign lcs_valid = valid_in;
        end
    endgenerate

    wire [W*P-1:0] lcs_re, lcs_im;
    genvar lp;
    generate
        for (lp = 0; lp < P; lp = lp + 1) begin : G_LCS
            wire [PL-1:0] lp_idx = lp;
            wire [PL-1:0] src    = lp_idx + lcs_shift;
            assign lcs_re[W*lp +: W] = mem_re[W*src +: W];
            assign lcs_im[W*lp +: W] = mem_im[W*src +: W];
        end
    endgenerate

    always @(posedge clk) begin
        if (ce) begin
            y_re_flat <= lcs_re;
            y_im_flat <= lcs_im;
        end
    end

    always @(posedge clk) begin
        if (!aresetn) valid_out <= 1'b0;
        else if (ce)  valid_out <= lcs_valid;
    end

endmodule
`default_nettype wire
