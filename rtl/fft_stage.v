`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_stage.v
// Purpose: Single SSR stage (inlined AAGU + RCS/LCS circular shift + P banks
//          of single-port READ_FIRST RAM + radix-2^R butterfly).
//          Zero-replication safe; RD_LAT=2 delays generated only for BRAM.
// Compatible: Verilog-2001
// =============================================================================

module fft_stage #(
    parameter integer PL           = 3,
    parameter integer CW           = 8,
    parameter integer WI           = 15,
    parameter integer FPAD         = 0,
    parameter integer WO           = 18,
    parameter integer R            = 3,
    parameter integer AW           = 8,
    parameter integer SH_LSB       = 5,
    parameter integer BAW          = 7,
    parameter integer SCALING_MODE = 0
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  aresetn,
    input  wire [CW-1:0]         cycle_cnt,
    input  wire                  set_sel,
    input  wire                  wr_en,
    input  wire                  valid_in,
    input  wire [WI*(1<<PL)-1:0] x_re_flat,
    input  wire [WI*(1<<PL)-1:0] x_im_flat,
    output wire [WO*(1<<PL)-1:0] y_re_flat,
    output wire [WO*(1<<PL)-1:0] y_im_flat,
    output wire                  valid_out
);
    `include "fft_plan.vh"
    localparam integer P      = 1 << PL;
    localparam integer RD_LAT = (AW >= BAW) ? 2 : 0;
    localparam integer LAT_BS = fp_bflat(R);
    localparam integer WB     = WI + FPAD;
    localparam [AW-1:0] FMASK = ({{AW{1'b0}}, {R{1'b1}}}) << SH_LSB;

    // -------------------------------------------------------------------------
    // Alternating Address Generation (AAGU)
    // -------------------------------------------------------------------------
    wire [R-1:0]  raw_shift = cycle_cnt[SH_LSB +: R];
    wire [AW-1:0] row_nat   = cycle_cnt[AW-1:0];
    wire [PL-1:0] shift;

    generate
        if (PL > R) begin : G_SH_PAD
            assign shift = {{(PL-R){1'b0}}, raw_shift};
        end else begin : G_SH_EXACT
            assign shift = raw_shift;
        end
    endgenerate

    // Write-side circular shift (RCS: out[p] = in[(p - shift) mod P])
    wire [WI*P-1:0] routed_re, routed_im;
    genvar rp;
    generate
        for (rp = 0; rp < P; rp = rp + 1) begin : G_RCS
            wire [PL-1:0] rp_idx = rp;
            wire [PL-1:0] src    = rp_idx - shift;
            assign routed_re[WI*rp +: WI] = x_re_flat[WI*src +: WI];
            assign routed_im[WI*rp +: WI] = x_im_flat[WI*src +: WI];
        end
    endgenerate

    // P single-port READ_FIRST banks
    wire [WI*P-1:0] mem_re, mem_im;
    genvar bk;
    generate
        for (bk = 0; bk < P; bk = bk + 1) begin : G_BANKS
            localparam [R-1:0] BANK_R = bk;
            wire [R-1:0]  lane_for_bank = BANK_R - raw_shift;
            wire [AW-1:0] addr_set2_b;
            wire [AW-1:0] bank_addr;

            if (AW > R) begin : G_AW_PAD
                assign addr_set2_b = (row_nat & ~FMASK)
                                   | ({{(AW-R){1'b0}}, lane_for_bank} << SH_LSB);
            end else begin : G_AW_EXACT
                assign addr_set2_b = lane_for_bank;
            end

            assign bank_addr = set_sel ? addr_set2_b : row_nat;

            fft_sp_mem #(.W(WI), .AW(AW), .BAW(BAW)) u_mem (
                .clk   (clk),
                .ce    (ce),
                .wr_en (wr_en),
                .addr  (bank_addr),
                .wr_re (routed_re[WI*bk +: WI]),
                .wr_im (routed_im[WI*bk +: WI]),
                .rd_re (mem_re[WI*bk +: WI]),
                .rd_im (mem_im[WI*bk +: WI])
            );
        end
    endgenerate

    // Align shift & valid with BRAM DO_REG (RD_LAT = 2) or LUTRAM (RD_LAT = 0)
    wire [PL-1:0] lcs_shift;
    wire          lcs_valid;

    generate
        if (RD_LAT == 2) begin : G_RD2
            reg [PL-1:0] shift_d1, shift_d2;
            reg          valid_d1, valid_d2;
            always @(posedge clk) begin
                if (ce) begin
                    shift_d1 <= shift;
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
            assign lcs_shift = shift;
            assign lcs_valid = valid_in;
        end
    endgenerate

    // Read-side circular shift (LCS: out[p] = in[(p + lcs_shift) mod P])
    wire [WI*P-1:0] lcs_re, lcs_im;
    genvar lp;
    generate
        for (lp = 0; lp < P; lp = lp + 1) begin : G_LCS
            wire [PL-1:0] lp_idx = lp;
            wire [PL-1:0] src    = lp_idx + lcs_shift;
            assign lcs_re[WI*lp +: WI] = mem_re[WI*src +: WI];
            assign lcs_im[WI*lp +: WI] = mem_im[WI*src +: WI];
        end
    endgenerate

    reg [WI*P-1:0] pe_re, pe_im;
    reg            pe_valid;

    always @(posedge clk) begin
        if (ce) begin
            pe_re <= lcs_re;
            pe_im <= lcs_im;
        end
    end

    always @(posedge clk) begin
        if (!aresetn) pe_valid <= 1'b0;
        else if (ce)  pe_valid <= lcs_valid;
    end

    // Append FPAD fractional zeros at stage 0 PE input
    wire [WB*P-1:0] bs_re, bs_im;
    genvar pl;
    generate
        for (pl = 0; pl < P; pl = pl + 1) begin : G_PAD
            if (FPAD > 0) begin : G_YES
                assign bs_re[WB*pl +: WB] = {pe_re[WI*pl +: WI], {FPAD{1'b0}}};
                assign bs_im[WB*pl +: WB] = {pe_im[WI*pl +: WI], {FPAD{1'b0}}};
            end else begin : G_NO
                assign bs_re[WB*pl +: WB] = pe_re[WI*pl +: WI];
                assign bs_im[WB*pl +: WB] = pe_im[WI*pl +: WI];
            end
        end
    endgenerate

    fft_bf #(
        .PL(PL), .R(R), .WI(WB), .WO(WO), .SCALING_MODE(SCALING_MODE)
    ) u_bf (
        .clk       (clk),
        .ce        (ce),
        .x_re_flat (bs_re),
        .x_im_flat (bs_im),
        .y_re_flat (y_re_flat),
        .y_im_flat (y_im_flat)
    );

    reg [LAT_BS-1:0] vbs;
    generate
        if (LAT_BS == 1) begin : G_V1
            always @(posedge clk) begin
                if (!aresetn) vbs <= 1'b0;
                else if (ce)  vbs <= pe_valid;
            end
        end else begin : G_VN
            always @(posedge clk) begin
                if (!aresetn) vbs <= {LAT_BS{1'b0}};
                else if (ce)  vbs <= {vbs[LAT_BS-2:0], pe_valid};
            end
        end
    endgenerate
    assign valid_out = vbs[LAT_BS-1];

endmodule
`default_nettype wire
