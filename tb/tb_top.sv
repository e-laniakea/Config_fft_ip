`timescale 1ns/1ps
// =============================================================================
// Module : tb_top
// Purpose: Parameterized UVM 1.2 testbench top instantiating fft_axis_top.
// =============================================================================
module tb_top #(
    parameter int N_LOG2       = 7,
    parameter int P_LOG2       = 0,
    parameter int W_IN         = 14,
    parameter int W_FRAC       = 4,
    parameter int TW_W         = 18,
    parameter int BAW          = 7,
    parameter int OUT_REORDER  = 1,
    parameter int SCALING_MODE = 0
);
    import uvm_pkg::*;
    import fft_uvm_pkg::*;

    localparam int P         = 1 << P_LOG2;
    localparam int WO        = (SCALING_MODE != 0) ? (W_IN + 1) : (W_IN + 1 + N_LOG2);
    localparam int S_RAW_W   = 2 * W_IN * P;
    localparam int M_RAW_W   = 2 * WO * P;
    localparam int S_TDATA_W = ((S_RAW_W + 7) / 8) * 8;
    localparam int M_TDATA_W = ((M_RAW_W + 7) / 8) * 8;

    bit aclk = 1'b0;
    always #5 aclk = ~aclk;

    axis_if vif(aclk);

    wire [S_TDATA_W-1:0] dut_s_tdata = vif.s_axis_tdata[S_TDATA_W-1:0];
    wire [M_TDATA_W-1:0] dut_m_tdata;

    localparam int MAX_M_W = 576;
    generate
        if (MAX_M_W > M_TDATA_W) begin : G_M_EXT
            assign vif.m_axis_tdata = {{(MAX_M_W - M_TDATA_W){1'b0}}, dut_m_tdata};
        end else begin : G_M_EXACT
            assign vif.m_axis_tdata = dut_m_tdata;
        end
    endgenerate

    fft_axis_top #(
        .N_LOG2       (N_LOG2),
        .P_LOG2       (P_LOG2),
        .W_IN         (W_IN),
        .W_FRAC       (W_FRAC),
        .TW_W         (TW_W),
        .BAW          (BAW),
        .OUT_REORDER  (OUT_REORDER),
        .SCALING_MODE (SCALING_MODE)
    ) dut (
        .aclk          (aclk),
        .aresetn       (vif.aresetn),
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
        .err_tlast     (vif.err_tlast)
    );

    initial begin
        vif.m_raw_w       = M_RAW_W;
        vif.m_tdata_w     = M_TDATA_W;
        vif.aresetn       = 1'b0;
        vif.s_axis_tvalid = 1'b0;
        vif.s_axis_tdata  = '0;
        vif.s_axis_tuser  = 1'b0;
        vif.s_axis_tlast  = 1'b0;
        vif.m_axis_tready = 1'b1;
        repeat (6) @(posedge aclk);
        vif.aresetn <= 1'b1;
    end

    initial begin
        uvm_config_db#(virtual axis_if)::set(null, "*", "vif", vif);
        uvm_config_db#(int)::set(null, "*", "N_LOG2", N_LOG2);
        uvm_config_db#(int)::set(null, "*", "P_LOG2", P_LOG2);
        uvm_config_db#(int)::set(null, "*", "W_IN", W_IN);
        uvm_config_db#(int)::set(null, "*", "W_FRAC", W_FRAC);
        uvm_config_db#(int)::set(null, "*", "TW_W", TW_W);
        uvm_config_db#(int)::set(null, "*", "OUT_REORDER", OUT_REORDER);
        uvm_config_db#(int)::set(null, "*", "SCALING_MODE", SCALING_MODE);
        run_test();
    end
endmodule
