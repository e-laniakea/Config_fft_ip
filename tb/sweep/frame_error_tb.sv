`timescale 1ns/1ps
module frame_error_tb #(parameter PL=1);
    localparam M=128>>PL;
    reg clk=0, rst=1, valid=0, last=0;
    wire ready, fault, out_valid;
    reg out_ready=1, held=0;
    integer stalls=0;
    always #5 clk=~clk;
    fft_ssr_axis_top #(.N_LOG2(7), .P_LOG2(PL)) dut (
        .clk(clk), .rst(rst), .s_axis_tdata({(28<<PL){1'b0}}), .s_axis_tuser(1'b0),
        .s_axis_tvalid(valid), .s_axis_tready(ready), .s_axis_tlast(last),
        .m_axis_tready(out_ready), .m_axis_tvalid(out_valid), .m_axis_tlast(),
        .m_axis_tuser(), .m_axis_tdata(), .frame_error(fault));
    integer n=0, cycle=0, b=0;
    reg fire, expected;
    initial begin
        valid = 1'b1;
        last  = 1'b0;
        repeat (3) begin
            @(posedge clk);
            if (ready !== 1'b0) $fatal(1, "s_axis_tready high during initial rst");
            @(negedge clk);
            if (fault !== 1'b0) $fatal(1, "frame_error high during initial rst");
        end
        rst=0;
        // Keep valid=1 held across rst deassertion to verify Beat 0 is not lost
        @(posedge clk);
        if (!ready) $fatal(1, "s_axis_tready stayed low after rst release");
        @(negedge clk);
        if (fault !== 1'b0) $fatal(1, "Unexpected frame_error on Beat 0");
        n = 1;
        while (n<16*M) begin
            valid = held || cycle%7 != 2;
            last = !valid || ((n%M==M-1) != (n%(3*M)==M-1)) || n%(3*M)==10;
            out_ready = cycle%11<4;
            @(posedge clk);
            fire=valid && ready;
            expected=fire && (last != (n%M==M-1));
            held=valid && !ready;
            if (out_valid && !out_ready && held) stalls++;
            @(negedge clk);
            if (fault !== expected) $fatal(1,"TLAST diagnostic beat=%0d",n);
            if (fire) n++;
            if (++cycle>20000) $fatal(1,"input timeout");
        end
        if (!stalls) $fatal(1,"output stall never reached input");

        // Mid-stream synchronous reset pulse while valid=1, then clean frame check
        @(negedge clk);
        rst = 1'b1; valid = 1'b1; last = 1'b0; out_ready = 1'b1;
        repeat (2) begin
            @(posedge clk);
            if (ready !== 1'b0) $fatal(1, "s_axis_tready high during mid-stream rst");
            @(negedge clk);
        end
        rst = 1'b0;
        for (b = 0; b < M; b++) begin
            last = (b == M-1);
            do @(posedge clk); while (!ready);
            @(negedge clk);
            if (fault !== 1'b0) $fatal(1, "Unexpected frame_error after mid-stream rst beat=%0d", b);
        end

        $display("PASS TLAST accepted-beat diagnostic PL=%0d stalls=%0d",PL,stalls);
        $finish;
    end
endmodule