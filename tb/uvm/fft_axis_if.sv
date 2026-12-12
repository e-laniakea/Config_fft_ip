`timescale 1ns/1ps
// =============================================================================
// Interface : fft_axis_if
// Purpose   : AXI4-Stream verification interface with built-in synchronous
//             protocol & stability assertions for Config_fft_ip.
// =============================================================================
interface fft_axis_if (input bit clk);
    localparam int MAX_W_IN = 24;
    localparam int MAX_WO   = 36;
    localparam int MAX_P    = 8;

    logic                        rst;
    logic [2*MAX_W_IN*MAX_P-1:0] s_axis_tdata;
    logic                        s_axis_tuser;
    logic                        s_axis_tvalid;
    logic                        s_axis_tready;
    logic                        s_axis_tlast;

    logic [2*MAX_WO*MAX_P-1:0]   m_axis_tdata;
    logic                        m_axis_tuser;
    logic                        m_axis_tvalid;
    logic                        m_axis_tready;
    logic                        m_axis_tlast;

    // Protocol assertion state
    bit                        prev_m_valid = 1'b0;
    bit                        prev_m_ready = 1'b0;
    bit [2*MAX_WO*MAX_P-1:0]   prev_m_data  = '0;
    bit                        prev_m_last  = 1'b0;
    bit                        prev_m_user  = 1'b0;
    bit                        assertions_en = 1'b1;

    always @(posedge clk) begin
        if (rst) begin
            prev_m_valid <= 1'b0;
            prev_m_ready <= 1'b0;
            prev_m_data  <= '0;
            prev_m_last  <= 1'b0;
            prev_m_user  <= 1'b0;
        end else if (assertions_en) begin
            if ($isunknown(s_axis_tready))
                uvm_pkg::uvm_report_error("AXIS_ASSERT", "s_axis_tready is X/Z");
            if ($isunknown(m_axis_tvalid))
                uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tvalid is X/Z");

            if (m_axis_tvalid === 1'b1) begin
                if ($isunknown(m_axis_tdata))
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tdata has X/Z while tvalid=1");
                if ($isunknown(m_axis_tlast))
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tlast is X/Z while tvalid=1");
                if ($isunknown(m_axis_tuser))
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tuser is X/Z while tvalid=1");
            end

            // AXI4-Stream Master payload stability while stalled (tvalid && !tready)
            if (prev_m_valid && !prev_m_ready) begin
                if (m_axis_tvalid !== 1'b1)
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tvalid dropped before tready");
                if (m_axis_tdata !== prev_m_data)
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tdata changed while stalled");
                if (m_axis_tlast !== prev_m_last)
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tlast changed while stalled");
                if (m_axis_tuser !== prev_m_user)
                    uvm_pkg::uvm_report_error("AXIS_ASSERT", "m_axis_tuser changed while stalled");
            end

            prev_m_valid <= (m_axis_tvalid === 1'b1);
            prev_m_ready <= (m_axis_tready === 1'b1);
            prev_m_data  <= m_axis_tdata;
            prev_m_last  <= (m_axis_tlast === 1'b1);
            prev_m_user  <= (m_axis_tuser === 1'b1);
        end
    end
endinterface
