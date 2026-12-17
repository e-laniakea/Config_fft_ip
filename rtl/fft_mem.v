`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_mem.v
// Purpose: Clean BRAM / LUTRAM primitives with zero unused ports and 2-cycle
//          registered BRAM read (absorbs DO_REG to eliminate Synth 8-7052).
//            - fft_sp_mem  : single-port READ_FIRST (for in-place SSR stages)
//            - fft_sdp_mem : simple dual-port (for ping-pong reorder & SDF)
// Compatible: Verilog-2001
// =============================================================================

module fft_sp_mem #(
    parameter integer W   = 16,
    parameter integer AW  = 8,
    parameter integer BAW = 7
)(
    input  wire          clk,
    input  wire          ce,
    input  wire          wr_en,
    input  wire [AW-1:0] addr,
    input  wire [W-1:0]  wr_re,
    input  wire [W-1:0]  wr_im,
    output wire [W-1:0]  rd_re,
    output wire [W-1:0]  rd_im
);
    localparam integer DEPTH = 1 << AW;

    wire [2*W-1:0] rd_word;
    assign rd_re = rd_word[2*W-1:W];
    assign rd_im = rd_word[W-1:0];

    generate
        if (AW >= BAW) begin : G_BRAM
            (* ram_style = "block" *) reg [2*W-1:0] mem [0:DEPTH-1];
            reg [2*W-1:0] rd_q1, rd_q2;
            integer i;

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end

            always @(posedge clk) begin
                if (ce) begin
                    rd_q1 <= mem[addr];
                    if (wr_en)
                        mem[addr] <= {wr_re, wr_im};
                    rd_q2 <= rd_q1;
                end
            end
            assign rd_word = rd_q2;
        end else begin : G_LUTRAM
            (* ram_style = "distributed" *) reg [2*W-1:0] mem [0:DEPTH-1];
            integer i;

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end

            always @(posedge clk) begin
                if (ce && wr_en)
                    mem[addr] <= {wr_re, wr_im};
            end
            assign rd_word = mem[addr];
        end
    endgenerate

endmodule

module fft_sdp_mem #(
    parameter integer W   = 16,
    parameter integer AW  = 8,
    parameter integer BAW = 7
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
    localparam integer DEPTH = 1 << AW;

    wire [2*W-1:0] rd_word;
    assign rd_re = rd_word[2*W-1:W];
    assign rd_im = rd_word[W-1:0];

    generate
        if (AW >= BAW) begin : G_BRAM
            (* ram_style = "block" *) reg [2*W-1:0] mem [0:DEPTH-1];
            reg [2*W-1:0] rd_q1, rd_q2;
            integer i;

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end

            always @(posedge clk) begin
                if (ce) begin
                    if (wr_en)
                        mem[wr_addr] <= {wr_re, wr_im};
                    rd_q1 <= mem[rd_addr];
                    rd_q2 <= rd_q1;
                end
            end
            assign rd_word = rd_q2;
        end else begin : G_LUTRAM
            (* ram_style = "distributed" *) reg [2*W-1:0] mem [0:DEPTH-1];
            integer i;

            initial begin
                for (i = 0; i < DEPTH; i = i + 1) mem[i] = {(2*W){1'b0}};
            end

            always @(posedge clk) begin
                if (ce && wr_en)
                    mem[wr_addr] <= {wr_re, wr_im};
            end
            assign rd_word = mem[rd_addr];
        end
    endgenerate

endmodule
`default_nettype wire
