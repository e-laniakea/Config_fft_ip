// =============================================================================
// File   : axis_slave_agent.sv
// Purpose: AXI4-Stream slave backpressure driver, output monitor, and agent.
// =============================================================================

class axis_slave_driver extends uvm_component;
    `uvm_component_utils(axis_slave_driver)
    virtual axis_if vif;
    fft_cfg cfg;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual axis_if)::get(this, "", "vif", vif))
            `uvm_fatal("VIF", "axis_slave_driver: missing vif")
        if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
            `uvm_fatal("CFG", "axis_slave_driver: missing cfg")
    endfunction

    task run_phase(uvm_phase phase);
        int stall_rem = 0;
        int burst_rem = 0;
        vif.m_axis_tready <= 1'b1;

        forever begin
            @(posedge vif.aclk);
            if (vif.aresetn !== 1'b1) begin
                vif.m_axis_tready <= 1'b1;
                stall_rem = 0;
                burst_rem = 0;
                continue;
            end

            case (cfg.bp_mode)
                BP_NONE: begin
                    vif.m_axis_tready <= 1'b1;
                end
                BP_RANDOM: begin
                    vif.m_axis_tready <= ($urandom_range(0, 99) < 60);
                end
                BP_HEAVY_STALL: begin
                    if (stall_rem > 0) begin
                        vif.m_axis_tready <= 1'b0;
                        stall_rem--;
                    end else if (burst_rem > 0) begin
                        vif.m_axis_tready <= 1'b1;
                        burst_rem--;
                    end else begin
                        stall_rem = $urandom_range(25, 110);
                        burst_rem = $urandom_range(4, 24);
                        vif.m_axis_tready <= 1'b0;
                    end
                end
                BP_TAIL_STALL: begin
                    if (stall_rem > 0) begin
                        vif.m_axis_tready <= 1'b0;
                        stall_rem--;
                    end else if (vif.m_axis_tvalid && vif.m_axis_tlast && !vif.m_axis_tready) begin
                        vif.m_axis_tready <= 1'b1;
                    end else if (vif.m_axis_tvalid && vif.m_axis_tlast) begin
                        stall_rem = 8;
                        vif.m_axis_tready <= 1'b0;
                    end else begin
                        vif.m_axis_tready <= ($urandom_range(0, 99) < 80);
                    end
                end
                default: vif.m_axis_tready <= 1'b1;
            endcase
        end
    endtask
endclass

class axis_slave_monitor extends uvm_monitor;
    `uvm_component_utils(axis_slave_monitor)
    virtual axis_if vif;
    fft_cfg cfg;
    uvm_analysis_port #(fft_frame_item) item_ap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        item_ap = new("item_ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual axis_if)::get(this, "", "vif", vif))
            `uvm_fatal("VIF", "axis_slave_monitor: missing vif")
        if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
            `uvm_fatal("CFG", "axis_slave_monitor: missing cfg")
    endfunction

    task run_phase(uvm_phase phase);
        fft_frame_item cur;
        int beat_idx = 0;
        int stalls   = 0;
        longint cyc  = 0;

        forever begin
            @(posedge vif.aclk);
            cyc++;
            if (vif.aresetn !== 1'b1) begin
                cur      = null;
                beat_idx = 0;
                stalls   = 0;
                continue;
            end

            if (vif.m_axis_tvalid && !vif.m_axis_tready)
                stalls++;

            if (vif.m_axis_tvalid && vif.m_axis_tready) begin
                if (beat_idx == 0) begin
                    cur = fft_frame_item::type_id::create("mon_out");
                    cur.alloc(cfg.N, cfg.WO);
                    cur.is_ifft     = vif.m_axis_tuser;
                    cur.start_cycle = cyc;
                end else if (vif.m_axis_tuser !== cur.is_ifft) begin
                    `uvm_error("MON_OUT", $sformatf("m_axis_tuser changed mid-frame at beat %0d", beat_idx))
                end

                if (vif.m_axis_tlast !== (beat_idx == cfg.M - 1)) begin
                    `uvm_error("MON_OUT", $sformatf("m_axis_tlast=%0b mismatch at beat %0d/%0d",
                                                    vif.m_axis_tlast, beat_idx, cfg.M))
                end

                for (int l = 0; l < cfg.P; l++) begin
                    int idx = beat_idx * cfg.P + l;
                    longint r_val = 0;
                    longint i_val = 0;
                    for (int k = 0; k < cfg.WO; k++) begin
                        if (vif.m_axis_tdata[2*cfg.WO*l + k])
                            r_val |= (64'sd1 << k);
                        if (vif.m_axis_tdata[2*cfg.WO*l + cfg.WO + k])
                            i_val |= (64'sd1 << k);
                    end
                    if (r_val & (64'sd1 << (cfg.WO - 1)))
                        r_val |= (~64'sd0) << cfg.WO;
                    if (i_val & (64'sd1 << (cfg.WO - 1)))
                        i_val |= (~64'sd0) << cfg.WO;
                    cur.re[idx] = r_val;
                    cur.im[idx] = i_val;
                end

                if (beat_idx == cfg.M - 1) begin
                    cur.stall_cycles = stalls;
                    item_ap.write(cur);
                    cur      = null;
                    beat_idx = 0;
                    stalls   = 0;
                end else begin
                    beat_idx++;
                end
            end
        end
    endtask
endclass

class axis_slave_agent extends uvm_agent;
    `uvm_component_utils(axis_slave_agent)
    axis_slave_driver  drv;
    axis_slave_monitor mon;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        drv = axis_slave_driver::type_id::create("drv", this);
        mon = axis_slave_monitor::type_id::create("mon", this);
    endfunction
endclass
