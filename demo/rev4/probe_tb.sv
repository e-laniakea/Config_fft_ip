`timescale 1ns/1ps
module probe_tb;
    parameter integer W=24;
    reg clk=0,rst_n=0,req=0,wr=0;
    reg [15:0] addr;
    reg [31:0] wdata;
    wire done,error;
    wire [31:0] rdata;
    fft_probe #(.W(W)) probe(.*);
    always #10 clk=!clk;
    integer fd,i,k;
    integer tones[0:5];
    task automatic access(input bit write,input int a,input int value);
        req=1;wr=write;addr=a;wdata=value;
        @(negedge clk);
        req=0;
        if(done!==1 || error!==0 || $isunknown(rdata)) $fatal(1,"device protocol at %h",a);
        $fdisplay(fd,"%0d %0d %0d %0d",write,a,value,rdata);
        @(negedge clk);
    endtask
    initial begin
        fd=$fopen("probe.txt","w");
        tones[0]=7;tones[1]=13;tones[2]=127;tones[3]=85;tones[4]=1;tones[5]=39;
        repeat(5) @(negedge clk);
        rst_n=1;
        repeat(8) @(negedge clk);
        access(0,4,0);
        for(i=0;i<12;i=i+1) begin
            access(1,0,tones[i%6]+(i>=6 ? 256 : 0));
            repeat(900) @(negedge clk);
            access(0,0,0);
            for(k=8;k<=24;k=k+4) access(0,k,0);
            for(k=4096;k<5120;k=k+4) access(0,k,0);
        end
        $fclose(fd);
        $display("PROBE_DONE");
        $finish;
    end
endmodule
