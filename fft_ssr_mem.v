`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_mem
// Purpose: Simple dual-port bank, 2^AW x (2*W) bits (re, im).
//          Write port: synchronous on posedge clk when ce & wr_en
//          Read port : AW >= BAW -> block RAM, registered read (1 CC, READ_FIRST)
//                      AW <  BAW -> LUT RAM, asynchronous read (0 CC); the
//                      caller registers it after the LCS. (A LUT-RAM output
//                      register is packed into the same slice with zero route
//                      delay and fails hold under 0.2 ns clock uncertainty.)
//          Read-before-write: a read of the address being written in the same
//          cycle returns the OLD word, which the in-place alternation relies
//          on (both variants).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_mem #(
    parameter W   = 16,  // word length per component
    parameter AW  = 8,   // address width, DEPTH = 2^AW
    parameter BAW = 7    // block RAM from 2^BAW rows up
)(
    input  wire          clk,
    input  wire          ce,
    input  wire          wr_en,
    input  wire [AW-1:0] wr_addr,
    input  wire [W-1:0]  wr_re,
    input  wire [W-1:0]  wr_im,
    input  wire [AW-1:0] rd_addr,
    output wire [W-1:0]  rd_re,
    output wire [W-1:0]  rd_im
);
    localparam DEPTH = 2 ** AW;

    wire [2*W-1:0] rd_word;
    assign rd_re = rd_word[2*W-1:W];
    assign rd_im = rd_word[W-1:0];

    integer i;

    generate
        if (AW >= BAW) begin : G_BRAM
            (* ram_style = "block" *) reg [2*W-1:0] mem [0:DEPTH-1];
            reg [2*W-1:0] rd_q;

            always @(posedge clk) begin
                if (ce && wr_en)
                    mem[wr_addr] <= {wr_re, wr_im};
            end

            always @(posedge clk) begin
                if (ce)
                    rd_q <= mem[rd_addr];
            end
            assign rd_word = rd_q;

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end
        end else begin : G_LUTRAM
            (* ram_style = "distributed" *) reg [2*W-1:0] mem [0:DEPTH-1];

            always @(posedge clk) begin
                if (ce && wr_en)
                    mem[wr_addr] <= {wr_re, wr_im};
            end

            assign rd_word = mem[rd_addr];

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end
        end
    endgenerate

endmodule
