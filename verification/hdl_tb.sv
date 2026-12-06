`timescale 1ns/1ps
module hdl_tb;
 bit clk=0,rst=1,vin=0; always #5 clk=~clk;
 reg signed [13:0] xr=0,xi=0; wire signed [20:0] yr,yi;wire ce,v;
 hdlfft dut(clk,rst,1'b1,xr,xi,vin,ce,yr,yi,v);
 integer f,g,r,j,i,n=0;
 initial begin f=$fopen("build/input.txt","r");g=$fopen("build/hdl.txt","w");if(!f || !g)$fatal;
 repeat(6) @(negedge clk);rst=0;
 for(i=0;i<384;i++) begin if($fscanf(f,"%d %d",r,j)!=2)$fatal;xr=r;xi=j;vin=1;@(negedge clk);end
 vin=0;xr=0;xi=0;
 repeat(1500) @(negedge clk);if(n!=384)$fatal; $fclose(g);$finish;end
 always @(posedge clk) if(!rst && ce && v) begin
 if((^yr===1'bx)||(^yi===1'bx))$fatal;
 $fdisplay(g,"%0d %0d",yr,yi);n=n+1;end
endmodule
