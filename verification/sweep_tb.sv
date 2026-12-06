`timescale 1ns/1ps
module sweep_tb #(parameter NL=7,PL=0,ARCH=0,INV=0);
 localparam N=1<<NL,P=1<<PL,W=15+NL,M=N/P;
 bit clk=0,rst=1,sop=0;always #5 clk=~clk;
 logic [14*P-1:0] xr=0,xi=0;wire [W*P-1:0] yr,yi;wire first,last,v;
 fft_ssr_top #(.N_LOG2(NL),.P_LOG2(PL),.TW_ARCH(ARCH)) dut(clk,rst,sop,INV!=0,xr,xi,first,last,v,yr,yi);
 integer c,l,k,n=0,t=0,start_t,lat=-1;real phase,er,ei;
 initial begin repeat(4)@(negedge clk);rst=0;sop=1;@(negedge clk);sop=0;start_t=t+1;
 for(c=0;c<M;c++)begin for(l=0;l<P;l++) begin xr[14*l+:14]=(c*P+l==13)?2047:0;xi[14*l+:14]=(c*P+l==13)?-8192:0;end @(negedge clk);end
 xr=0;xi=0;repeat(dut.LATENCY+2*M)@(negedge clk);if(n!=N || lat+1!=dut.LATENCY)$fatal;
 $display("PASS N=%0d P=%0d arch=%0d inv=%0d measured=%0d declared=%0d",N,P,ARCH,INV,lat,dut.LATENCY);$finish;end
 always @(posedge clk)begin t=t+1; #1;if(!rst && v)begin
 if(!n)lat=t-start_t;
 if(t-start_t!=lat+n/P || first!==(n==0) || last!==(n==N-P))$fatal;
 for(k=0;k<P;k++)begin
 phase=(INV?1:-1)*2.0*3.141592653589793*13*n/N;
 er=$signed(yr[k*W+:W])-(2047*$cos(phase)+8192*$sin(phase));ei=$signed(yi[k*W+:W])-(2047*$sin(phase)-8192*$cos(phase));
 if((^yr===1'bx)||(^yi===1'bx)||er>3||er< -3||ei>3||ei< -3)$fatal(1,"bin %d err %f %f",n,er,ei);n=n+1;end end end
endmodule
