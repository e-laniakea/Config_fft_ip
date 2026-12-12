`timescale 1ns/1ps
// =============================================================================
// Module : uvm_tb_top
// Purpose: Parameterized top-level testbench instantiating fft_ssr_axis_top
//          and connecting it to the UVM 1.2 environment.
// =============================================================================
module uvm_tb_top #(
    parameter int N_LOG2      = 7,
    parameter int P_LOG2      = 0,
    parameter int W_IN        = 14,
    parameter int TW_ARCH     = 0,
    parameter int OUT_REORDER = 1,
    parameter int FRAME_BUFFER_EN = 0,
    parameter int ITER = 22,
    parameter int TW_W = 25,
    parameter int W_FRAC = 5
);
    import uvm_pkg::*;
    import fft_uvm_pkg::*;

    localparam int N  = 1 << N_LOG2;
    localparam int P  = 1 << P_LOG2;
    localparam int WO = W_IN + 1 + N_LOG2;

    bit clk = 1'b0;
    always #5 clk = ~clk;

    fft_axis_if vif(clk);

    wire [2*W_IN*P-1:0] dut_s_tdata = vif.s_axis_tdata[2*W_IN*P-1:0];
    wire [2*WO*P-1:0]   dut_m_tdata;
    wire                frame_error;
    always @(posedge clk)
        if (!vif.rst && frame_error) $fatal(1, "AXIS_ASSERT: unexpected input TLAST");

    localparam int MAX_M_BITS = 2 * 36 * 8;
    generate
        if (MAX_M_BITS > 2*WO*P) begin : G_EXT
            assign vif.m_axis_tdata = {{(MAX_M_BITS - 2*WO*P){1'b0}}, dut_m_tdata};
        end else begin : G_EXACT
            assign vif.m_axis_tdata = dut_m_tdata;
        end
    endgenerate

    fft_ssr_axis_top #(
        .N_LOG2      (N_LOG2),
        .P_LOG2      (P_LOG2),
        .W_IN        (W_IN),
        .TW_ARCH     (TW_ARCH),
        .ITER        (ITER),
        .TW_W        (TW_W),
        .W_FRAC      (W_FRAC),
        .OUT_REORDER (OUT_REORDER),
        .FRAME_BUFFER_EN (FRAME_BUFFER_EN)
    ) dut (
        .clk           (clk),
        .rst           (vif.rst),
        .s_axis_tdata  (dut_s_tdata),
        .s_axis_tuser  (vif.s_axis_tuser),
        .s_axis_tvalid (vif.s_axis_tvalid),
        .s_axis_tready (vif.s_axis_tready),
        .s_axis_tlast  (vif.s_axis_tlast),
        .m_axis_tdata  (dut_m_tdata),
        .m_axis_tuser  (vif.m_axis_tuser),
        .m_axis_tvalid (vif.m_axis_tvalid),
        .m_axis_tready (vif.m_axis_tready),
        .m_axis_tlast  (vif.m_axis_tlast),
        .frame_error   (frame_error)
    );

    initial begin
        vif.rst           = 1'b1;
        vif.s_axis_tvalid = 1'b0;
        vif.s_axis_tdata  = '0;
        vif.s_axis_tuser  = 1'b0;
        vif.s_axis_tlast  = 1'b0;
        vif.m_axis_tready = 1'b1;
        repeat (6) @(negedge clk);
        vif.rst = 1'b0;
    end

    initial begin
        uvm_config_db#(virtual fft_axis_if)::set(null, "*", "vif", vif);
        uvm_config_db#(int)::set(null, "*", "N", N);
        uvm_config_db#(int)::set(null, "*", "P", P);
        uvm_config_db#(int)::set(null, "*", "W_IN", W_IN);
        uvm_config_db#(int)::set(null, "*", "WO", WO);
        uvm_config_db#(int)::set(null, "*", "OUT_REORDER", OUT_REORDER);
        uvm_config_db#(int)::set(null, "*", "TW_ARCH", TW_ARCH);
        uvm_config_db#(int)::set(null, "*", "ITER", ITER);
        uvm_config_db#(int)::set(null, "*", "TW_W", TW_W);
        uvm_config_db#(int)::set(null, "*", "W_FRAC", W_FRAC);
        run_test();
    end
endmodule
