// =============================================================================
// File   : fft_tests.sv
// Purpose: UVM test cases covering smoke, full regression, heavy backpressure
//          stress, fault/reset recovery (with exact err_tlast count check), and
//          external stimulus benchmarking.
// =============================================================================

class fft_base_test extends uvm_test;
    `uvm_component_utils(fft_base_test)
    fft_cfg cfg;
    fft_env env;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        cfg = fft_cfg::type_id::create("cfg");
        void'(uvm_config_db#(int)::get(this, "", "N_LOG2", cfg.N_LOG2));
        void'(uvm_config_db#(int)::get(this, "", "P_LOG2", cfg.P_LOG2));
        void'(uvm_config_db#(int)::get(this, "", "W_IN", cfg.W_IN));
        void'(uvm_config_db#(int)::get(this, "", "W_FRAC", cfg.W_FRAC));
        void'(uvm_config_db#(int)::get(this, "", "TW_W", cfg.TW_W));
        void'(uvm_config_db#(int)::get(this, "", "OUT_REORDER", cfg.OUT_REORDER));
        void'(uvm_config_db#(int)::get(this, "", "SCALING_MODE", cfg.SCALING_MODE));
        void'($value$plusargs("IN_FILE=%s", cfg.in_file));
        void'($value$plusargs("OUT_FILE=%s", cfg.out_file));
        void'($value$plusargs("LAT_FILE=%s", cfg.lat_file));
        cfg.derive();

        uvm_config_db#(fft_cfg)::set(this, "*", "cfg", cfg);
        env = fft_env::type_id::create("env", this);
    endfunction
endclass

class fft_smoke_test extends fft_base_test;
    `uvm_component_utils(fft_smoke_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
        fft_smoke_seq seq = fft_smoke_seq::type_id::create("seq");
        seq.cfg = cfg;
        cfg.bp_mode = BP_RANDOM;
        phase.raise_objection(this);
        seq.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        cfg.bp_mode = BP_NONE;
        #200ns;
        phase.drop_objection(this);
        `uvm_info("PASS", "[PASS] UVM fft_smoke_test PASSED", UVM_NONE)
    endtask
endclass

class fft_full_regression_test extends fft_base_test;
    `uvm_component_utils(fft_full_regression_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
        fft_regression_seq seq1 = fft_regression_seq::type_id::create("seq1");
        fft_regression_seq seq2 = fft_regression_seq::type_id::create("seq2");
        seq1.cfg = cfg;
        seq2.cfg = cfg;
        phase.raise_objection(this);
        cfg.bp_mode = BP_NONE;
        seq1.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        cfg.bp_mode = BP_RANDOM;
        seq2.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        cfg.bp_mode = BP_NONE;
        #200ns;
        phase.drop_objection(this);
        `uvm_info("PASS", "[PASS] UVM fft_full_regression_test PASSED", UVM_NONE)
    endtask
endclass

class fft_backpressure_stress_test extends fft_base_test;
    `uvm_component_utils(fft_backpressure_stress_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
        fft_regression_seq seq = fft_regression_seq::type_id::create("seq");
        seq.cfg = cfg;
        cfg.bp_mode = BP_HEAVY_STALL;
        phase.raise_objection(this);
        seq.start(env.mst_agt.sqr);
        cfg.bp_mode = BP_TAIL_STALL;
        env.sb.wait_all_done(300000);
        cfg.bp_mode = BP_NONE;
        #200ns;
        phase.drop_objection(this);
        `uvm_info("PASS", "[PASS] UVM fft_backpressure_stress_test PASSED", UVM_NONE)
    endtask
endclass

class fft_fault_recovery_test extends fft_base_test;
    `uvm_component_utils(fft_fault_recovery_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
        fft_tlast_fault_seq  tlast_seq = fft_tlast_fault_seq::type_id::create("tlast_seq");
        fft_rst_recovery_seq rst_seq   = fft_rst_recovery_seq::type_id::create("rst_seq");
        tlast_seq.cfg = cfg;
        rst_seq.cfg   = cfg;
        cfg.bp_mode   = BP_RANDOM;
        phase.raise_objection(this);

        // Phase 1: Drain and bit-exact/SQNR check all 4 TLAST-fault-phase frames
        // (clean_pre, early_tlast, miss_tlast, clean_post_tlast) BEFORE resetting.
        tlast_seq.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        if (env.sb.checked_frames != 4)
            `uvm_error("FAULT", $sformatf("Phase 1 expected 4 checked frames before reset, saw %0d",
                                          env.sb.checked_frames))
        if (env.mst_agt.drv.vif.total_err_tlast != 2)
            `uvm_error("FAULT", $sformatf("Phase 1 expected 2 err_tlast pulses (early + missing), saw %0d",
                                          env.mst_agt.drv.vif.total_err_tlast))

        // Phase 2: Mid-frame synchronous reset abort with in-flight frame + 2 post-reset frames.
        rst_seq.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        cfg.bp_mode = BP_NONE;
        #200ns;
        if (env.sb.checked_frames != 6)
            `uvm_error("FAULT", $sformatf("Expected 6 total checked frames (4 TLAST-phase + 2 post-reset), saw %0d",
                                          env.sb.checked_frames))
        if (env.mst_agt.drv.vif.total_err_tlast != 2)
            `uvm_error("FAULT", $sformatf("Expected 2 total err_tlast pulses after reset recovery, saw %0d",
                                          env.mst_agt.drv.vif.total_err_tlast))
        phase.drop_objection(this);
        `uvm_info("PASS", "[PASS] UVM fft_fault_recovery_test PASSED", UVM_NONE)
    endtask
endclass

class fft_benchmark_test extends fft_base_test;
    `uvm_component_utils(fft_benchmark_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
        fft_file_bench_seq seq = fft_file_bench_seq::type_id::create("seq");
        int nf = 5;
        void'($value$plusargs("N_FRAMES=%d", nf));
        seq.cfg      = cfg;
        seq.n_frames = nf;
        cfg.bp_mode  = BP_NONE;
        phase.raise_objection(this);
        seq.start(env.mst_agt.sqr);
        env.sb.wait_all_done();
        #200ns;
        phase.drop_objection(this);
        `uvm_info("PASS", "[PASS] UVM fft_benchmark_test PASSED", UVM_NONE)
    endtask
endclass
