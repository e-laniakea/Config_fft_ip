`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_out_reorder
// Purpose: Natural-order output buffer (generic fft2048_out_reorder).
//          Ping-pong: frame F is written into half set_sel while frame F-1 is
//          read from half ~set_sel, both with the shared cycle_cnt.
//
//   Write (last-stage order): lane = k_(S-1) = k[NL-1:NL-PL]; the cycle bits
//     hold the other k bits in the permutation fp_kloc() (fft_ssr_plan.vh),
//     in particular k_0 = k[PL-1:0].
//     bank = (k_(S-1) + k_0) mod P   -> RCS shift = k_0
//     bank b row = {set_sel, c'},  c' = k >> PL = natural output beat, with
//     c'[CW-1:CW-PL] = k_(S-1) = (b - k_0) mod P.
//   Read (natural order): beat c', lane = k_0
//     bank = (c'[CW-1:CW-PL] + lane) mod P -> LCS shift = c'[CW-1:CW-PL],
//     row = {~set_sel, c'}.
//
//   Latency: read request -> output = RD_LAT + 1 CC.
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_out_reorder #(
    parameter NL  = 11,   // log2 N
    parameter PL  = 3,    // log2 lanes
    parameter W   = 26,
    parameter BAW = 7
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 rst,
    input  wire [NL-PL-1:0]     cycle_cnt,
    input  wire                 set_sel,     // half being WRITTEN (read: ~set_sel)
    input  wire                 wr_en,
    input  wire                 valid_in,
    input  wire [W*(1<<PL)-1:0] x_re_flat,   // last-stage output, lane = k_(S-1)
    input  wire [W*(1<<PL)-1:0] x_im_flat,
    output reg  [W*(1<<PL)-1:0] y_re_flat,   // natural order, lane = k[PL-1:0]
    output reg  [W*(1<<PL)-1:0] y_im_flat,
    output reg                  valid_out
);
    `include "fft_ssr_plan.vh"

    localparam P      = 1 << PL;
    localparam CW     = NL - PL;
    localparam AW     = CW + 1;
    localparam RD_LAT = (AW >= BAW) ? 1 : 0;

    // k bits carried by the write cycle counter
    wire [PL-1:0] k0_w;
    wire [CW-1:0] cp_w;            // c' with the top PL bits still zero

    genvar j;
    generate
        for (j = 0; j < PL; j = j + 1) begin : K0
            localparam integer Q = fp_kloc(NL, PL, j);
            assign k0_w[j] = cycle_cnt[Q];
        end
        for (j = PL; j < CW; j = j + 1) begin : KMID
            localparam integer Q = fp_kloc(NL, PL, j);
            assign cp_w[j-PL] = cycle_cnt[Q];
        end
        for (j = CW - PL; j < CW; j = j + 1) begin : KTOP
            assign cp_w[j] = 1'b0;
        end
    endgenerate

    // Write side: RCS by k_0
    wire [W*P-1:0] routed_re, routed_im;

    fft_ssr_cshift #(.W(W), .PL(PL), .DIR(0)) u_rcs (
        .x_re_flat (x_re_flat),
        .x_im_flat (x_im_flat),
        .shift     (k0_w),
        .y_re_flat (routed_re),
        .y_im_flat (routed_im)
    );

    wire [W*P-1:0] mem_re, mem_im;
    wire [AW-1:0]  rd_addr = {~set_sel, cycle_cnt};

    genvar bk;
    generate
        for (bk = 0; bk < P; bk = bk + 1) begin : BANKS
            localparam [PL-1:0] BANK_ID = bk[PL-1:0];
            wire [PL-1:0] ks_b    = BANK_ID - k0_w;
            wire [CW-1:0] cp_b    = cp_w | ({{(CW-PL){1'b0}}, ks_b} << (CW - PL));
            wire [AW-1:0] wr_addr = {set_sel, cp_b};

            fft_ssr_mem #(.W(W), .AW(AW), .BAW(BAW)) u_mem (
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

    // Read side: LCS by c'[CW-1:CW-PL]
    reg [PL-1:0] shift_d1;
    reg          valid_d1;

    always @(posedge clk) begin
        if (ce) shift_d1 <= cycle_cnt[CW-1:CW-PL];
    end

    always @(posedge clk) begin
        if (rst) begin
            valid_d1  <= 1'b0;
            valid_out <= 1'b0;
        end else if (ce) begin
            valid_d1  <= valid_in;
            valid_out <= (RD_LAT == 1) ? valid_d1 : valid_in;
        end
    end

    wire [PL-1:0]  lcs_shift = (RD_LAT == 1) ? shift_d1 : cycle_cnt[CW-1:CW-PL];
    wire [W*P-1:0] lcs_re, lcs_im;

    fft_ssr_cshift #(.W(W), .PL(PL), .DIR(1)) u_lcs (
        .x_re_flat (mem_re),
        .x_im_flat (mem_im),
        .shift     (lcs_shift),
        .y_re_flat (lcs_re),
        .y_im_flat (lcs_im)
    );

    always @(posedge clk) begin
        if (ce) begin
            y_re_flat <= lcs_re;
            y_im_flat <= lcs_im;
        end
    end

endmodule
