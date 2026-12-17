// =============================================================================
// File   : fft_coverage.sv
// Purpose: Multi-dimensional functional coverage subscriber covering direction,
//          stimulus spectrum, inter-frame gap, mid-frame bubbles, backpressure,
//          and their key cross terms.
// =============================================================================

class fft_coverage extends uvm_subscriber #(fft_frame_item);
    `uvm_component_utils(fft_coverage)
    bit        cov_ifft;
    fft_stim_e cov_stim;
    int        cov_gap;
    bit        cov_bubbles;
    bit        cov_stalled;

    covergroup cg_fft;
        cp_dir: coverpoint cov_ifft {
            bins fft  = {0};
            bins ifft = {1};
        }
        cp_stim: coverpoint cov_stim {
            bins impulse    = {STIM_IMPULSE};
            bins dc         = {STIM_DC};
            bins singletone = {STIM_SINGLETONE};
            bins multitone  = {STIM_MULTITONE};
            bins chirp      = {STIM_CHIRP};
            bins noise      = {STIM_NOISE};
            bins corner_neg = {STIM_CORNER_NEG};
            ignore_bins file_stim = {STIM_FILE};
        }
        cp_gap: coverpoint cov_gap {
            bins b2b       = {0};
            bins one_cyc   = {1};
            bins multi_cyc = {[2:$]};
        }
        cp_bubbles: coverpoint cov_bubbles {
            bins clean      = {0};
            bins has_bubble = {1};
        }
        cp_bp: coverpoint cov_stalled {
            bins no_stall = {0};
            bins stalled  = {1};
        }
        cp_dir_x_bp:      cross cp_dir, cp_bp;
        cp_dir_x_gap:     cross cp_dir, cp_gap;
        cp_dir_x_bubbles: cross cp_dir, cp_bubbles;
    endgroup

    function new(string name, uvm_component parent);
        super.new(name, parent);
        cg_fft = new();
    endfunction

    function void write(fft_frame_item t);
        cov_ifft    = t.is_ifft;
        cov_stim    = t.stim_kind;
        cov_gap     = t.inter_frame_gap;
        cov_bubbles = t.mid_frame_bubbles;
        cov_stalled = (t.stall_cycles > 0);
        cg_fft.sample();
    endfunction

    function void report_phase(uvm_phase phase);
        super.report_phase(phase);
        `uvm_info("COV", $sformatf("Functional coverage = %0.1f%%", cg_fft.get_inst_coverage()), UVM_LOW)
    endfunction
endclass
