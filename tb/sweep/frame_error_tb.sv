`timescale 1ns/1ps
module frame_error_tb;
    reg clk=0, rst=1, valid=0, last=0;
    wire ready, fault;
    always #5 clk=~clk;
    fft_ssr_axis_top #(.N_LOG2(7), .P_LOG2(1)) dut (
        .clk(clk), .rst(rst), .s_axis_tdata(56'b0), .s_axis_tuser(1'b0),
        .s_axis_tvalid(valid), .s_axis_tready(ready), .s_axis_tlast(last),
        .m_axis_tready(1'b1), .m_axis_tvalid(), .m_axis_tlast(),
        .m_axis_tuser(), .m_axis_tdata(), .frame_error(fault));
    integer n=0, cycle=0;
    reg fire, expected;
    initial begin
        repeat (3) @(negedge clk);
        rst=0;
        while (n<192) begin
            valid = cycle%7 != 2;
            last = !valid || n==10 || n==127 || n==191;
            @(posedge clk);
            fire=valid && ready;
            expected=fire && (last != (n%64==63));
            @(negedge clk);
            if (fault !== expected) $fatal(1,"TLAST diagnostic beat=%0d",n);
            if (fire) n++;
            if (++cycle>1000) $fatal(1,"input timeout");
        end
        $display("PASS TLAST accepted-beat diagnostic");
        $finish;
    end
endmodule