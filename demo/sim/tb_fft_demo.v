`timescale 1ns/1ps
// The direct AXIS path always runs without bubbles. The board backend must
// reproduce those exact bits over its register interface, with and without CE stalls.
module tb_fft_demo #(
    parameter integer FRAMES = 4,
    parameter [31:0] STRESS_MASK = 32'hc
);
    reg clk = 0, rst_n = 0, req = 0, wr = 0;
    reg [15:0] addr = 0;
    reg [31:0] wdata = 0;
    wire done, error;
    wire [31:0] rdata;
    wire [3:0] led;
    always #10 clk = ~clk;
    fft_backend board_dut(clk, rst_n, req, wr, addr, wdata, done, rdata, error, led);

    reg [27:0] samples [0:FRAMES*128-1];
    reg [43:0] golden [0:127];
    reg ref_rst = 1, ref_inv = 0, ref_valid = 0, ref_last = 0;
    reg [27:0] ref_data = 0;
    wire ref_ready, ref_out, ref_user, ref_end, ref_error;
    wire [43:0] ref_valid_data;
    fft_ssr_axis_top #(.N_LOG2(7), .P_LOG2(0), .W_IN(14), .TW_ARCH(0),
                       .OUT_REORDER(1), .FRAME_BUFFER_EN(0)) direct (
        .clk(clk), .rst(ref_rst), .s_axis_tdata(ref_data), .s_axis_tuser(ref_inv),
        .s_axis_tvalid(ref_valid), .s_axis_tready(ref_ready), .s_axis_tlast(ref_last),
        .m_axis_tdata(ref_valid_data), .m_axis_tuser(ref_user), .m_axis_tvalid(ref_out),
        .m_axis_tready(1'b1), .m_axis_tlast(ref_end), .frame_error(ref_error)
    );

    task bus;
        input w;
        input [15:0] a;
        input [31:0] d;
        input reject;
        begin
            @(negedge clk);
            req = 1; addr = a; wdata = d; wr = w;
            @(negedge clk);
            req = 0;
            if (done !== 1 || error !== reject || (^rdata === 1'bx))
                $fatal(1, "Bad register response at %h, data=%h error=%b", a, rdata, error);
        end
    endtask
    integer i, c, j;
    reg [31:0] re, status, timing, stalls;
    initial begin
        #2000000;
        $fatal(1, "Test timed out");
    end
    initial begin
        $readmemh("samples.hex", samples);
        repeat(5) @(negedge clk);
        rst_n = 1;
        bus(1,0,128,0);
        bus(1,0,1,1);
        bus(1,16'h1004,0,1);
        bus(0,16'h2000,0,1);
        for (c = 0; c < FRAMES; c = c+1) begin
            @(negedge clk);
            ref_rst = 0;
            ref_inv = c[0];
            ref_valid = 1;
            for (i = 0; i < 128; i = i+1) begin
                ref_data = samples[c*128 + i];
                ref_last = (i == 127);
                @(posedge clk);
                while (!ref_ready) @(posedge clk);
                @(negedge clk);
            end
            ref_valid = 0;
            ref_last = 0;
            for (j = 0; j < 128; j = j+1) begin
                @(posedge clk);
                while (!ref_out) @(posedge clk);
                if (ref_user !== ref_inv || ref_end !== (j == 127)
                    || ref_error !== 0 || (^ref_valid_data === 1'bx))
                    $fatal(1, "Bad direct output at %d", j);
                golden[j] = ref_valid_data;
            end
            @(negedge clk);
            ref_rst = 1;
            for (i = 0; i < 128; i = i+1)
                bus(1,16'h1000+4*i,samples[c*128+i],0);
            bus(1,0,1+2*c[0]+4*STRESS_MASK[c],0);
            bus(0,16'h2000,0,1);
            bus(1,16'h1000,0,1);
            bus(0,0,0,0);
            while (rdata[0]) bus(0,0,0,0);
            status = rdata;
            if (status !== (32'h80800002 | (c[0] << 4) | (STRESS_MASK[c] << 5)))
                $fatal(1, "status %h", status);
            bus(0,4,0,0);
            timing = rdata;
            bus(0,8,0,0);
            stalls = rdata;
            $display("FRAME %d %d %d %d %d", c, timing[15:0], timing[31:16],
                         stalls[15:0], stalls[31:16]);
            for (j = 0; j < 128; j = j+1) begin
                bus(0,16'h2000+8*j,0,0);
                re = rdata;
                bus(0,16'h2004+8*j,0,0);
                if (re !== {{10{golden[j][21]}},golden[j][21:0]} ||
                    rdata !== {{10{golden[j][43]}},golden[j][43:22]})
                    $fatal(1, "Simulated board mismatch at %d", j);
                $display("BIN %d %d %d", j, $signed(re), $signed(rdata));
            end
        end
        $display("PASS FFT demo and direct AXIS");
        $finish;
    end
endmodule
