`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_aagu
// Purpose: Alternating Address Generating Unit (combinational) for one
//          "field swap" memory with P = 2^PL banks (generic fft2048_aagu).
//
//   A memory stage receives P samples per cycle in write order (cycle t,
//   lane l) and must deliver read groups in which the cycle field
//   F = t[SH_LSB +: SH_W] has become the low SH_W lane bits, all other cycle
//   bits unchanged. With
//       Bank = (write-lane + F) mod P
//   the P writes of one cycle and the P reads of one cycle each hit P
//   distinct banks.
//     write cycle t : rcs_shift = F(t)   -> bank b receives lane (b - F) mod P
//     read  cycle r : lcs_shift = F(r)   -> output lane p comes from bank
//                     (p + F(r)) mod P
//   Row addresses (AW = in-block cycle bits):
//     Addr_set1[b] = t[AW-1:0]                       (natural, all banks)
//     Addr_set2[b] = t[AW-1:0] with field F replaced by ((b - F) mod 2^SH_W)
//   Data written with set1 is read with set2 and vice versa; the read of
//   block B and the write of block B+1 share one address set in the same
//   cycle -> in-place alternation with period 2.
//
// Port convention: bank b at addr_flat[AW*b +: AW] (bank 0 in the LSBs).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_aagu #(
    parameter PL     = 3,   // log2 banks
    parameter CW     = 8,   // cycle counter width (log2 beats per frame)
    parameter AW     = 8,   // row address width (cycles per block = 2^AW)
    parameter SH_LSB = 5,   // LSB position of the swapped cycle field
    parameter SH_W   = 3    // width of the swapped cycle field (<= PL)
)(
    input  wire [CW-1:0]        cycle_cnt,
    input  wire                 set_sel,    // 0 = Addr_set1, 1 = Addr_set2
    output wire [PL-1:0]        rcs_shift,  // RCS shift (write) = LCS shift (read)
    output wire [AW*(1<<PL)-1:0] addr_flat
);
    localparam P = 1 << PL;
    localparam [AW-1:0] FMASK = ({{AW{1'b0}}, {SH_W{1'b1}}}) << SH_LSB;

    wire [SH_W-1:0] shift   = cycle_cnt[SH_LSB +: SH_W];
    wire [AW-1:0]   row_nat = cycle_cnt[AW-1:0];

    assign rcs_shift = {{(PL-SH_W){1'b0}}, shift};

    genvar b;
    generate
        for (b = 0; b < P; b = b + 1) begin : ADDR_GEN
            localparam [PL-1:0] BANK_ID = b[PL-1:0];
            wire [SH_W-1:0] lane_for_bank = BANK_ID[SH_W-1:0] - shift;
            wire [AW-1:0]   addr_set2_b   = (row_nat & ~FMASK)
                                          | ({{(AW-SH_W){1'b0}}, lane_for_bank} << SH_LSB);
            assign addr_flat[AW*b +: AW] = set_sel ? addr_set2_b : row_nat;
        end
    endgenerate

endmodule
