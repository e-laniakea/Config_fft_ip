// =============================================================================
// File   : fft_env.sv
// Purpose: Top-level UVM environment tying master/slave agents, scoreboard,
//          and coverage together.
// =============================================================================

class fft_env extends uvm_env;
    `uvm_component_utils(fft_env)
    axis_master_agent mst_agt;
    axis_slave_agent  slv_agt;
    fft_scoreboard    sb;
    fft_coverage      cov;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        mst_agt = axis_master_agent::type_id::create("mst_agt", this);
        slv_agt = axis_slave_agent::type_id::create("slv_agt", this);
        sb      = fft_scoreboard::type_id::create("sb", this);
        cov     = fft_coverage::type_id::create("cov", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        mst_agt.mon.item_ap.connect(sb.imp_in);
        mst_agt.mon.reset_ap.connect(sb.imp_rst);
        slv_agt.mon.item_ap.connect(sb.imp_out);
        sb.checked_ap.connect(cov.analysis_export);
    endfunction
endclass
