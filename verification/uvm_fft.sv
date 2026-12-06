`timescale 1ns/1ps
interface fft_if(input bit clk);
 logic rst=1,sop=0; logic signed [13:0] xr=0,xi=0;
 wire v,first,last; wire signed [21:0] yr,yi;
endinterface
package bench_pkg;
 import uvm_pkg::*;
 `include "uvm_macros.svh"
 class stream_test extends uvm_test;
  `uvm_component_utils(stream_test)
  virtual fft_if b;
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  task drive();
   int f=$fopen("build/input.txt","r"),r,j;
   if(!f) `uvm_fatal("IO","no input")
   repeat(5) @(negedge b.clk); b.rst=0;b.sop=1;
   for(int i=0;i<384;i++) begin @(negedge b.clk);
    if($fscanf(f,"%d %d",r,j)!=2) `uvm_fatal("IO","short input")
    b.xr=r;b.xi=j;b.sop=(i==127 || i==255);
   end
   @(negedge b.clk); b.sop=0;b.xr=0;b.xi=0;$fclose(f);
  endtask
  task check_stream();
   int g=$fopen("build/gold.txt","r"),o=$fopen("build/custom.txt","w"),n=0,prev=-1;real r,j;
   if(!g || !o) `uvm_fatal("IO","scoreboard file open failed")
   for(int c=0;c<2200;c++) begin @(posedge b.clk); #1;
    if(b.rst) continue;
    if($isunknown({b.v,b.first,b.last}) || (!b.v && (b.first || b.last))) `uvm_fatal("CTRL","invalid control")
    if(b.v) begin
     if(n==384 || b.first !== (n%128==0) || b.last !== (n%128==127) || (prev>=0 && prev!=c-1)) `uvm_fatal("FRAME","wrong output framing")
     if($isunknown({b.yr,b.yi}) || $fscanf(g,"%f %f",r,j)!=2) `uvm_fatal("DATA","X or missing reference")
     if(b.yr-r>4 || b.yr-r< -4 || b.yi-j>4 || b.yi-j< -4) `uvm_fatal("DATA",$sformatf("bin %0d got %d,%d expected %f,%f",n,b.yr,b.yi,r,j))
     if(n==0) `uvm_info("TIMING",$sformatf("first output at cycle %0d (first input cycle 6)",c),UVM_LOW)
     $fdisplay(o,"%0d %0d",b.yr,b.yi);n++;prev=c;
    end
   end
   $fclose(g);$fclose(o); if(n!=384) `uvm_fatal("TIMEOUT","missing samples")
   `uvm_info("PASS","checked 384 complex bins and frame boundaries",UVM_LOW)
  endtask
  task run_phase(uvm_phase phase);
   phase.raise_objection(this);
   if(!uvm_config_db#(virtual fft_if)::get(this,"","bus",b)) `uvm_fatal("CFG","no interface")
   fork drive(); check_stream(); join
   phase.drop_objection(this);
  endtask
 endclass
endpackage
module uvm_top_fft;
 import uvm_pkg::*;import bench_pkg::*;
 bit clk=0;always #5 clk=~clk;fft_if b(clk);
 fft_ssr_top #(.N_LOG2(7),.P_LOG2(0)) dut(clk,b.rst,b.sop,1'b0,b.xr,b.xi,b.first,b.last,b.v,b.yr,b.yi);
 initial begin uvm_config_db#(virtual fft_if)::set(null,"*","bus",b);run_test("stream_test");end
endmodule
