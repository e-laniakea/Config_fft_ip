// =============================================================================
// Package : fft_uvm_pkg
// Purpose : Modular UVM 1.2 verification package for Config_fft_ip v2.
// =============================================================================
package fft_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    `include "model/fft_ref_model.sv"
    `include "agents/axis_master_agent.sv"
    `include "agents/axis_slave_agent.sv"
    `include "env/fft_scoreboard.sv"
    `include "env/fft_coverage.sv"
    `include "env/fft_env.sv"
    `include "seqs/fft_sequences.sv"
    `include "tests/fft_tests.sv"
endpackage
