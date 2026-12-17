`timescale 1ns/1ps
// =============================================================================
// Interface : axis_if
// Purpose   : Bidirectional AXI4-Stream verification interface with synchronous
//             protocol assertions for s_axis, m_axis, byte-alignment zero-pad,
//             reset gating, and err_tlast diagnostics.
// =============================================================================
interface axis_if (input bit aclk);
    localparam int MAX_S_W = 384; // 2 * 24 * 8
    localparam int MAX_M_W = 576; // 2 * 36 * 8

    logic               aresetn;
    logic [MAX_S_W-1:0] s_axis_tdata;
    logic               s_axis_tuser;
    logic               s_axis_tvalid;
    logic               s_axis_tready;
    logic               s_axis_tlast;

    logic [MAX_M_W-1:0] m_axis_tdata;
    logic               m_axis_tuser;
    logic               m_axis_tvalid;
    logic               m_axis_tready;
    logic               m_axis_tlast;

    logic               err_tlast;

    int                 m_raw_w         = 0;
    int                 m_tdata_w       = 0;
    bit                 assertions_en   = 1'b1;
    bit                 allow_err_tlast = 1'b0;
    int                 total_err_tlast = 0;

    bit                 prev_aresetn = 1'b1;
    bit                 prev_m_valid = 1'b0;
    bit                 prev_m_ready = 1'b0;
    logic [MAX_M_W-1:0] prev_m_data  = '0;
    bit                 prev_m_last  = 1'b0;
    bit                 prev_m_user  = 1'b0;

    bit                 prev_s_valid = 1'b0;
    bit                 prev_s_ready = 1'b0;
    logic [MAX_S_W-1:0] prev_s_data  = '0;
    bit                 prev_s_last  = 1'b0;
    bit                 prev_s_user  = 1'b0;

    always @(posedge aclk) begin
        if (!aresetn) begin
            if (prev_aresetn === 1'b0 && assertions_en) begin
                if (s_axis_tready !== 1'b0)
                    uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tready high during reset");
                if (m_axis_tvalid !== 1'b0)
                    uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tvalid high during reset");
                if (err_tlast !== 1'b0)
                    uvm_pkg::uvm_report_error("AXIS_SVA", "err_tlast high during reset");
            end
            prev_aresetn <= 1'b0;
            prev_m_valid <= 1'b0;
            prev_m_ready <= 1'b0;
            prev_s_valid <= 1'b0;
            prev_s_ready <= 1'b0;
        end else begin
            prev_aresetn <= 1'b1;
            if (err_tlast === 1'b1)
                total_err_tlast++;

            if (assertions_en) begin
                if ($isunknown(s_axis_tready))
                    uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tready is X/Z");
                if ($isunknown(m_axis_tvalid))
                    uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tvalid is X/Z");
                if ($isunknown(err_tlast))
                    uvm_pkg::uvm_report_error("AXIS_SVA", "err_tlast is X/Z");
                if (!allow_err_tlast && err_tlast === 1'b1)
                    uvm_pkg::uvm_report_error("AXIS_SVA", "Unexpected err_tlast asserted");

                if (m_axis_tvalid === 1'b1) begin
                    if ($isunknown(m_axis_tdata))
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tdata has X/Z while tvalid=1");
                    if ($isunknown(m_axis_tlast))
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tlast has X/Z while tvalid=1");
                    if ($isunknown(m_axis_tuser))
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tuser has X/Z while tvalid=1");
                    for (int b = m_raw_w; b < m_tdata_w; b++) begin
                        if (m_axis_tdata[b] !== 1'b0)
                            uvm_pkg::uvm_report_error("AXIS_SVA",
                                $sformatf("m_axis_tdata byte-pad bit [%0d] is not 0", b));
                    end
                end

                if (prev_m_valid && !prev_m_ready) begin
                    if (m_axis_tvalid !== 1'b1)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tvalid dropped before tready");
                    if (m_axis_tdata !== prev_m_data)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tdata changed while stalled");
                    if (m_axis_tlast !== prev_m_last)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tlast changed while stalled");
                    if (m_axis_tuser !== prev_m_user)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "m_axis_tuser changed while stalled");
                end

                if (prev_s_valid && !prev_s_ready) begin
                    if (s_axis_tvalid !== 1'b1)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tvalid dropped before tready");
                    if (s_axis_tdata !== prev_s_data)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tdata changed while stalled");
                    if (s_axis_tlast !== prev_s_last)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tlast changed while stalled");
                    if (s_axis_tuser !== prev_s_user)
                        uvm_pkg::uvm_report_error("AXIS_SVA", "s_axis_tuser changed while stalled");
                end

                prev_m_valid <= (m_axis_tvalid === 1'b1);
                prev_m_ready <= (m_axis_tready === 1'b1);
                prev_m_data  <= m_axis_tdata;
                prev_m_last  <= (m_axis_tlast === 1'b1);
                prev_m_user  <= (m_axis_tuser === 1'b1);

                prev_s_valid <= (s_axis_tvalid === 1'b1);
                prev_s_ready <= (s_axis_tready === 1'b1);
                prev_s_data  <= s_axis_tdata;
                prev_s_last  <= (s_axis_tlast === 1'b1);
                prev_s_user  <= (s_axis_tuser === 1'b1);
            end
        end
    end

endinterface
