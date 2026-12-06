`timescale 1ns/1ps
module xfft_tb;
 bit clk=0,cv=0,dv=0,last=0; always #5 clk=~clk;
 wire cr,dr,ov,ol; logic [31:0] din; wire [47:0] dout;
 xfft_ref dut(.aclk(clk),.s_axis_config_tdata(8'h01),.s_axis_config_tvalid(cv),.s_axis_config_tready(cr),.s_axis_data_tdata(din),.s_axis_data_tvalid(dv),.s_axis_data_tready(dr),.s_axis_data_tlast(last),.m_axis_data_tdata(dout),.m_axis_data_tvalid(ov),.m_axis_data_tready(1'b1),.m_axis_data_tlast(ol));
 string root; integer f,g,i,r,j,n=0;
 initial begin
 if (!$value$plusargs("ROOT=%s",root)) $fatal;
 f=$fopen({root,"/build/input.txt"},"r"); g=$fopen({root,"/build/xfft.txt"},"w"); if (!f || !g) $fatal;
 repeat(8) @(negedge clk); cv=1; do @(posedge clk); while(!cr); @(negedge clk); cv=0;
 for(i=0;i<384;i++) begin
 if($fscanf(f,"%d %d",r,j)!=2) $fatal; din={j[15:0],r[15:0]}; last=(i%128==127); dv=1;
 do @(posedge clk); while(!dr); @(negedge clk);
 end dv=0;last=0;
 end
 always @(posedge clk) if(ov) begin
 if(ol !== (n%128==127)) $fatal;
 $fdisplay(g,"%0d %0d",$signed(dout[23:0]),$signed(dout[47:24])); n=n+1;
 if(n==384) begin $fclose(g); $finish; end end
 initial #100000 $fatal;
endmodule
