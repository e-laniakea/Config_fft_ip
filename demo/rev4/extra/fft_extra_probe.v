`timescale 1ns/1ps
// A fresh AXIS transaction per command. The complete 128 complex bins are
// readable afterwards. No UART traffic is needed while the FFT is running.
module fft_extra_probe #(parameter integer PROFILE=1) (
    input wire clk, rst_n, req, wr,
    input wire [15:0] addr,
    input wire [31:0] wdata,
    output reg done,error,
    output reg [31:0] rdata
);
    localparam integer W=PROFILE==1 ? 24 : PROFILE==2 ? 24 : PROFILE==3 ? 15 : PROFILE==4 ? 15 : PROFILE==5 ? 24 : PROFILE==6 ? 8 : PROFILE==7 ? 14 : PROFILE==8 ? 14 : PROFILE==9 ? 14 : 0;
    localparam integer A=PROFILE==1 ? 1 : PROFILE==2 ? 0 : PROFILE==3 ? 1 : PROFILE==4 ? 0 : PROFILE==5 ? 0 : PROFILE==6 ? 0 : PROFILE==7 ? 0 : PROFILE==8 ? 1 : PROFILE==9 ? 0 : 0;
    localparam integer IT=PROFILE==1 ? 22 : PROFILE==2 ? 22 : PROFILE==3 ? 22 : PROFILE==4 ? 22 : PROFILE==5 ? 24 : PROFILE==6 ? 22 : PROFILE==7 ? 8 : PROFILE==8 ? 22 : PROFILE==9 ? 22 : 0;
    localparam integer TW=PROFILE==1 ? 25 : PROFILE==2 ? 25 : PROFILE==3 ? 25 : PROFILE==4 ? 25 : PROFILE==5 ? 25 : PROFILE==6 ? 25 : PROFILE==7 ? 25 : PROFILE==8 ? 8 : PROFILE==9 ? 25 : 0;
    localparam integer FRAC=PROFILE==1 ? 5 : PROFILE==2 ? 5 : PROFILE==3 ? 5 : PROFILE==4 ? 5 : PROFILE==5 ? 8 : PROFILE==6 ? 5 : PROFILE==7 ? 5 : PROFILE==8 ? 5 : PROFILE==9 ? 0 : 0;
    `include "tone_extra.vh"
    localparam integer O=W+8;
    reg [8:0] command;
    reg [6:0] phase;
    reg active,finished;
    reg [1:0] clear_count;
    reg [7:0] issued,received;
    reg [12:0] cycles,latency;
    reg [7:0] faults;
    reg [4:0] drain;
    wire reset_fft = !rst_n || clear_count != 0;
    wire valid = active && !reset_fft && issued < 128;
    wire ready,out_valid,out_last,out_user,frame_error;
    wire [2*O-1:0] out_data;
    wire [2*W-1:0] sample = unit_tone(phase);
    fft_ssr_axis_top #(.N_LOG2(7),.P_LOG2(0),.W_IN(W),.TW_ARCH(A),.ITER(IT),.TW_W(TW),.W_FRAC(FRAC)) dut (
        .clk(clk),.rst(reset_fft),.s_axis_tdata(sample),.s_axis_tuser(command[8]),
        .s_axis_tvalid(valid),.s_axis_tready(ready),.s_axis_tlast(issued==127),
        .m_axis_tdata(out_data),.m_axis_tuser(out_user),.m_axis_tvalid(out_valid),
        .m_axis_tready(1'b1),.m_axis_tlast(out_last),.frame_error(frame_error)
    );

    // Separate capture memories for each signed component.
    reg [O-1:0] result_re[0:127],result_im[0:127];
    wire signed [O-1:0] rd_re=result_re[addr[9:3]];
    wire signed [O-1:0] rd_im=result_im[addr[9:3]];
    wire [31:0] extended_re = {{(32-O){rd_re[O-1]}},rd_re};
    wire [31:0] extended_im = {{(32-O){rd_im[O-1]}},rd_im};
    always @(posedge clk) begin
        if(active && !reset_fft && out_valid && received<128) begin
            result_re[received[6:0]]<=out_data[O-1:0];
            result_im[received[6:0]]<=out_data[2*O-1:O];
        end
    end
    always @(posedge clk) begin
        if(!rst_n) begin
            active<=0;finished<=0;command<=0;phase<=0;issued<=0;received<=0;
            cycles<=0;latency<=0;faults<=0;clear_count<=3;drain<=0;
            done<=0;error<=0;rdata<=0;
        end else begin
            done<=req;error<=0;
            if(clear_count!=0) clear_count<=clear_count-1'b1;
            else if(active) begin
                cycles<=cycles+1'b1;
                if(valid && ready) begin
                    issued<=issued+1'b1;
                    phase<=phase+command[6:0];
                end
                if(frame_error) faults[0]<=1;
                if(out_valid) begin
                    if(received==0) latency<=cycles;
                    if(received<128) received<=received+1'b1;
                    else faults[1]<=1;
                    if(out_last != (received==127)) faults[2]<=1;
                    if(out_user != command[8]) faults[3]<=1;
                    if(issued!=128) faults[4]<=1;
                end else if(received>0 && received<128) faults[5]<=1;
                if(received==128) begin
                    drain<=drain+1'b1;
                    if(drain==15) begin finished<=1;active<=0;end
                end
                if(cycles==4095) begin active<=0;finished<=1;faults[6]<=1;end
            end
            if(req) begin
                rdata<=0;
                if(wr) begin
                    if(active || addr!=0 || |wdata[31:9] || wdata[7]) error<=1;
                    else begin
                        active<=1;finished<=0;command<=wdata[8:0];phase<=0;
                        issued<=0;received<=0;cycles<=0;latency<=0;
                        faults<=0;clear_count<=3;drain<=0;
                    end
                end else if(addr[15:10]==6'h04 && addr[1:0]==0) begin
                    if(!finished) error<=1;
                    else rdata<=addr[2] ? extended_im : extended_re;
                end else case(addr)
                    0: rdata<={16'd0,faults,6'd0,finished,active};
                    4: rdata<=W;
                    8: rdata<=issued;
                    12: rdata<=received;
                    16: rdata<=latency;
                    20: rdata<=cycles;
                    24: rdata<=command;
                    28: rdata<=PROFILE;
                    default: error<=1;
                endcase
            end
        end
    end
endmodule

module fft_extra_probe_top #(parameter integer PROFILE=1) (
    input wire sys_clk,sys_rst_n,uart_rxd,output wire uart_txd,output wire [3:0] led
);
    wire rst_n,req,wr,done,error;
    wire [31:0] wdata,rdata;
    wire [15:0] addr;
    demo_reset sync_rst(.clk(sys_clk),.good(sys_rst_n),.rst_n(rst_n));
    // The UART needs immediate reset. The measurement logic only drives
    // internal registers and RAM ports, so synchronize both reset edges
    // before this domain. No asynchronous reset may feed a BRAM address.
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] sample_reset_n = 0;
    always @(posedge sys_clk) sample_reset_n <= {sample_reset_n[0],rst_n};
    demo_bridge #(.ID(32'h46465439)) bridge(.clk(sys_clk),.rst_n(rst_n),.rx(uart_rxd),
        .tx(uart_txd),.req(req),.wr(wr),.addr(addr),.wdata(wdata),
        .done(done),.error(error),.rdata(rdata));
    fft_extra_probe #(.PROFILE(PROFILE)) probe(.clk(sys_clk),.rst_n(sample_reset_n[1]),.req(req),.wr(wr),
        .addr(addr),.wdata(wdata),.done(done),.error(error),.rdata(rdata));
    assign led={rst_n,PROFILE[0],error,uart_txd};
endmodule
