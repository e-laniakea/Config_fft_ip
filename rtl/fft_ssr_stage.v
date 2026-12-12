`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_stage
// Purpose: One memory + processing-element stage (generic
//          fft2048_stage_datapath):
//            fft_ssr_aagu   : bank row addresses + RCS/LCS shift
//            fft_ssr_cshift : RCS, routes the P incoming lanes into bank order
//            P x fft_ssr_mem: the stage memory (2^AW rows per bank)
//            fft_ssr_cshift : LCS, restores butterfly lane order
//            fft_ssr_bs     : P/2^R radix-2^R butterflies
//
//          The swapped digit is cycle_cnt[SH_LSB +: R]; it is also the RCS
//          shift at write and the LCS shift at read. Write and read use the
//          same AAGU output in the same cycle (in-place alternation).
//
//          FPAD fractional guard bits (zeros) are appended at the PE input, so
//          the memory may hold narrower (integer) words than the datapath.
//
// Latency: read request (valid_in) -> butterfly output
//          = RD_LAT + 1 + (R == 3 ? 5 : 1) CC.
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_stage #(
    parameter PL     = 3,    // log2 lanes / banks
    parameter CW     = 8,    // log2 beats per frame
    parameter WI     = 15,   // stored word length
    parameter FPAD   = 0,    // zero LSBs appended at the PE input
    parameter WO     = 18,   // butterfly output word length (WI + FPAD + R)
    parameter R      = 3,    // radix bits of the butterfly (<= PL)
    parameter AW     = 8,    // rows per bank = 2^AW
    parameter SH_LSB = 5,    // cycle_cnt LSB of the swapped digit
    parameter BAW    = 7,    // block RAM from 2^BAW rows up
    parameter WIDE   = 0
)(
    input  wire                  clk,
    input  wire                  ce,
    input  wire                  rst,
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
    localparam P      = 1 << PL;
    localparam RD_LAT = (AW >= BAW) ? 1 : 0;
    localparam LAT_BS = (R == 3) ? 5 : 1;
    localparam WB     = WI + FPAD;

    // Address generation (shared by the write and the read port)
    wire [PL-1:0]   shift;
    wire [P*AW-1:0] addr_flat;

    fft_ssr_aagu #(.PL(PL), .CW(CW), .AW(AW), .SH_LSB(SH_LSB), .SH_W(R)) u_aagu (
        .cycle_cnt (cycle_cnt),
        .set_sel   (set_sel),
        .rcs_shift (shift),
        .addr_flat (addr_flat)
    );

    // Write-side RCS
    wire [WI*P-1:0] routed_re, routed_im;

    fft_ssr_cshift #(.W(WI), .PL(PL), .DIR(0)) u_rcs (
        .x_re_flat (x_re_flat),
        .x_im_flat (x_im_flat),
        .shift     (shift),
        .y_re_flat (routed_re),
        .y_im_flat (routed_im)
    );

    // P banks
    wire [WI*P-1:0] mem_re, mem_im;

    genvar bk;
    generate
        for (bk = 0; bk < P; bk = bk + 1) begin : BANKS
            fft_ssr_mem #(.W(WI), .AW(AW), .BAW(BAW)) u_mem (
                .clk     (clk),
                .ce      (ce),
                .wr_en   (wr_en),
                .wr_addr (addr_flat[AW*bk +: AW]),
                .wr_re   (routed_re[WI*bk +: WI]),
                .wr_im   (routed_im[WI*bk +: WI]),
                .rd_addr (addr_flat[AW*bk +: AW]),
                .rd_re   (mem_re[WI*bk +: WI]),
                .rd_im   (mem_im[WI*bk +: WI])
            );
        end
    endgenerate

    // Read-side LCS (shift / valid delayed with a registered block-RAM read)
    reg [PL-1:0] shift_d1;
    reg          valid_d1;

    always @(posedge clk) begin
        if (ce) shift_d1 <= shift;
    end

    always @(posedge clk) begin
        if (rst)     valid_d1 <= 1'b0;
        else if (ce) valid_d1 <= valid_in;
    end

    wire [PL-1:0] lcs_shift = (RD_LAT == 1) ? shift_d1 : shift;
    wire          lcs_valid = (RD_LAT == 1) ? valid_d1 : valid_in;

    wire [WI*P-1:0] lcs_re, lcs_im;

    fft_ssr_cshift #(.W(WI), .PL(PL), .DIR(1)) u_lcs (
        .x_re_flat (mem_re),
        .x_im_flat (mem_im),
        .shift     (lcs_shift),
        .y_re_flat (lcs_re),
        .y_im_flat (lcs_im)
    );

    reg [WI*P-1:0] pe_re, pe_im;
    reg            pe_valid;

    always @(posedge clk) begin
        if (ce) begin
            pe_re <= lcs_re;
            pe_im <= lcs_im;
        end
    end

    always @(posedge clk) begin
        if (rst)     pe_valid <= 1'b0;
        else if (ce) pe_valid <= lcs_valid;
    end

    // Processing element input: append FPAD fractional zeros
    wire [WB*P-1:0] bs_re, bs_im;

    genvar pl;
    generate
        for (pl = 0; pl < P; pl = pl + 1) begin : PAD
            if (FPAD > 0) begin : G_PAD
                assign bs_re[WB*pl +: WB] = {pe_re[WI*pl +: WI], {FPAD{1'b0}}};
                assign bs_im[WB*pl +: WB] = {pe_im[WI*pl +: WI], {FPAD{1'b0}}};
            end else begin : G_NOPAD
                assign bs_re[WB*pl +: WB] = pe_re[WI*pl +: WI];
                assign bs_im[WB*pl +: WB] = pe_im[WI*pl +: WI];
            end
        end
    endgenerate

    fft_ssr_bs #(.PL(PL), .R(R), .WI(WB), .WO(WO), .WIDE(WIDE)) u_bs (
        .clk       (clk),
        .ce        (ce),
        .x_re_flat (bs_re),
        .x_im_flat (bs_im),
        .y_re_flat (y_re_flat),
        .y_im_flat (y_im_flat)
    );

    reg [LAT_BS-1:0] vbs;

    generate
        if (LAT_BS == 1) begin : G_VBS1
            always @(posedge clk) begin
                if (rst)     vbs <= 1'b0;
                else if (ce) vbs <= pe_valid;
            end
        end else begin : G_VBSN
            always @(posedge clk) begin
                if (rst)     vbs <= {LAT_BS{1'b0}};
                else if (ce) vbs <= {vbs[LAT_BS-2:0], pe_valid};
            end
        end
    endgenerate

    assign valid_out = vbs[LAT_BS-1];

endmodule
