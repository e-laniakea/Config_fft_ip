`timescale 1ns/1ps
module fft_demo(
    input wire sys_clk, sys_rst_n, uart_rxd,
    output wire uart_txd, output wire [3:0] led
);
    wire clk,rst_n,req,wr,done,error;
    wire [15:0] addr;
    wire [31:0] wdata,rdata;
    assign clk=sys_clk;
    demo_reset rw(clk,sys_rst_n,rst_n);
    demo_bridge #(.ID(32'h46465431)) bridge (
        .clk(clk),.rst_n(rst_n),.rx(uart_rxd),.tx(uart_txd),
        .req(req),.wr(wr),.addr(addr),.wdata(wdata),.done(done),.error(error),.rdata(rdata));

    fft_backend backend (
        .clk(clk),.rst_n(rst_n),.req(req),.wr(wr),.addr(addr),.wdata(wdata),
        .done(done),.rdata(rdata),.error(error),.led(led));
endmodule
