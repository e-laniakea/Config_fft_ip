// =============================================================================
// File   : fft_scoreboard.sv
// Purpose: Dual-track UVM scoreboard:
//            1) Bit-exact 0-LSB check against fixed-point reference model
//            2) Double-precision O(N log N) active SQNR / RMS / Peak gates
//            3) Optional output & latency file dump for benchmark pipeline
// =============================================================================

`uvm_analysis_imp_decl(_in)
`uvm_analysis_imp_decl(_out)
`uvm_analysis_imp_decl(_rst)

class fft_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(fft_scoreboard)
    uvm_analysis_imp_in  #(fft_frame_item, fft_scoreboard) imp_in;
    uvm_analysis_imp_out #(fft_frame_item, fft_scoreboard) imp_out;
    uvm_analysis_imp_rst #(bit,            fft_scoreboard) imp_rst;
    uvm_analysis_port    #(fft_frame_item)                 checked_ap;

    fft_cfg       cfg;
    fft_ref_model ref_m;

    fft_frame_item exp_q[$];
    int            checked_frames = 0;
    int            sqnr_checked   = 0;
    int            bitexact_fails = 0;
    longint        first_in_cyc   = -1;
    longint        first_out_cyc  = -1;
    real           worst_sqnr     = 999.0;
    real           worst_peak_err = 0.0;
    int            out_fd         = 0;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        imp_in     = new("imp_in", this);
        imp_out    = new("imp_out", this);
        imp_rst    = new("imp_rst", this);
        checked_ap = new("checked_ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
            `uvm_fatal("CFG", "fft_scoreboard: missing cfg")
        ref_m = new(cfg.N_LOG2, cfg.P_LOG2, cfg.W_IN, cfg.W_FRAC, cfg.TW_W,
                    cfg.OUT_REORDER, cfg.SCALING_MODE);
        if (cfg.out_file != "") begin
            out_fd = $fopen(cfg.out_file, "w");
            if (!out_fd) `uvm_fatal("IO", $sformatf("Cannot open %s", cfg.out_file))
        end
    endfunction

    function void write_rst(bit rst_seen);
        if (rst_seen) begin
            `uvm_info("SB", $sformatf("Reset observed: flushing %0d pending frames", exp_q.size()), UVM_MEDIUM)
            exp_q.delete();
        end
    endfunction

    function void write_in(fft_frame_item t);
        fft_frame_item cp = fft_frame_item::type_id::create("exp_cp");
        cp.do_copy(t);
        if (first_in_cyc < 0) first_in_cyc = t.start_cycle;
        exp_q.push_back(cp);
    endfunction

    function void write_out(fft_frame_item act);
        fft_frame_item exp;
        real    g_re[], g_im[];
        longint fx_re[], fx_im[];
        longint nat_re[], nat_im[];
        real    sig_pow = 0.0, err_pow = 0.0, peak_err = 0.0;
        real    rms_err, sig_rms, sqnr_db, sqnr_floor;
        int     frame_fx_mismatches = 0;

        if (first_out_cyc < 0) first_out_cyc = act.start_cycle;

        if (exp_q.size() == 0) begin
            `uvm_error("SB", "Unexpected output frame while expected queue is empty")
            return;
        end
        exp = exp_q.pop_front();

        if (act.N !== exp.N)
            `uvm_error("SB", $sformatf("Frame %0d size mismatch: act=%0d exp=%0d", checked_frames, act.N, exp.N))
        if (act.is_ifft !== exp.is_ifft)
            `uvm_error("SB", $sformatf("Frame %0d dir mismatch: act=%0b exp=%0b", checked_frames, act.is_ifft, exp.is_ifft))

        ref_m.compute_golden_fft(exp.re, exp.im, exp.is_ifft, g_re, g_im);
        if (cfg.check_bitexact)
            ref_m.compute_bitexact_fft(exp.re, exp.im, exp.is_ifft, fx_re, fx_im);

        nat_re = new[act.N];
        nat_im = new[act.N];

        for (int k = 0; k < act.N; k++) begin
            int bin_idx = ref_m.decode_bin(k);
            real dr = real'(act.re[k]) - g_re[bin_idx];
            real di = real'(act.im[k]) - g_im[bin_idx];
            real mag_sq = dr * dr + di * di;
            real mag    = $sqrt(mag_sq);

            nat_re[bin_idx] = act.re[k];
            nat_im[bin_idx] = act.im[k];

            sig_pow += g_re[bin_idx] * g_re[bin_idx] + g_im[bin_idx] * g_im[bin_idx];
            err_pow += mag_sq;
            if (mag > peak_err) peak_err = mag;

            if (cfg.check_bitexact && (act.re[k] !== fx_re[k] || act.im[k] !== fx_im[k])) begin
                if (frame_fx_mismatches < 4) begin
                    `uvm_error("BITEXACT", $sformatf(
                        "Frame %0d idx=%0d (bin=%0d): RTL=(%0d,%0d) != REF=(%0d,%0d)",
                        checked_frames, k, bin_idx, act.re[k], act.im[k], fx_re[k], fx_im[k]))
                end
                frame_fx_mismatches++;
                bitexact_fails++;
            end
        end

        if (out_fd) begin
            for (int b = 0; b < act.N; b++)
                $fdisplay(out_fd, "%0d %0d", nat_re[b], nat_im[b]);
        end

        rms_err = $sqrt(err_pow / real'(act.N));
        sig_rms = $sqrt(sig_pow / real'(act.N));
        sqnr_db = (err_pow > 0.0 && sig_pow > 0.0) ? (10.0 * $log10(sig_pow / err_pow)) : 999.0;

        if (err_pow > 0.0 && sig_pow > 0.0 && sqnr_db < worst_sqnr) worst_sqnr = sqnr_db;
        if (peak_err > worst_peak_err) worst_peak_err = peak_err;

        `uvm_info("SB", $sformatf(
            "Frame %0d (%s, stim=%0d, N=%0d, P=%0d, lat=%0d cyc, fx_err=%0d): SQNR=%s, RMS=%0.3f LSB, Peak=%0.3f LSB",
            checked_frames, exp.is_ifft ? "IFFT" : "FFT", exp.stim_kind, act.N, cfg.P,
            act.start_cycle - exp.start_cycle, frame_fx_mismatches,
            (err_pow > 0.0 && sig_pow > 0.0) ? $sformatf("%0.2f dB", sqnr_db) : "INF",
            rms_err, peak_err), UVM_LOW)

        if (peak_err > cfg.tol_lsb)
            `uvm_error("SB", $sformatf("Frame %0d peak error %0.3f exceeds tol %0.3f",
                                       checked_frames, peak_err, cfg.tol_lsb))
        if (rms_err > cfg.max_rms_lsb)
            `uvm_error("SB", $sformatf("Frame %0d RMS error %0.3f exceeds budget %0.3f",
                                       checked_frames, rms_err, cfg.max_rms_lsb))

        // Active SQNR check on all non-impulse frames (dynamic RMS floor for scaled 1/N)
        if (exp.stim_kind != STIM_IMPULSE && err_pow > 0.0 && sig_pow > 0.0) begin
            sqnr_checked++;
            if (cfg.SCALING_MODE != 0)
                sqnr_floor = (sig_rms > cfg.max_rms_lsb) ? (20.0 * $log10(sig_rms / cfg.max_rms_lsb)) : 0.0;
            else
                sqnr_floor = cfg.min_sqnr_db;
            if (sqnr_db < sqnr_floor)
                `uvm_error("SB", $sformatf("Frame %0d (stim=%0d) SQNR %0.2f dB below min %0.2f dB",
                                           checked_frames, exp.stim_kind, sqnr_db, sqnr_floor))
        end

        checked_frames++;
        exp.stall_cycles = act.stall_cycles;
        checked_ap.write(exp);
    endfunction

    task wait_all_done(int timeout_cycles = 100000);
        int t = 0;
        while (exp_q.size() > 0 && t < timeout_cycles) begin
            #10ns;
            t++;
        end
        if (exp_q.size() > 0)
            `uvm_error("SB", $sformatf("Timeout waiting for %0d pending frames", exp_q.size()))
    endtask

    function void report_phase(uvm_phase phase);
        super.report_phase(phase);
        if (out_fd) $fclose(out_fd);
        if (checked_frames == 0)
            `uvm_error("SB", "No frames were checked!")
        if (exp_q.size() != 0)
            `uvm_error("SB", $sformatf("%0d expected frames still pending at EOT", exp_q.size()))
        if (cfg.lat_file != "" && first_in_cyc >= 0 && first_out_cyc >= 0) begin
            int lfd = $fopen(cfg.lat_file, "w");
            if (lfd) begin
                $fdisplay(lfd, "%0d", first_out_cyc - first_in_cyc);
                $fclose(lfd);
            end else begin
                `uvm_error("IO", $sformatf("Cannot open latency file %s", cfg.lat_file))
            end
        end
        `uvm_info("SB_SUMMARY", $sformatf(
            "Checked %0d frames (sqnr_gated=%0d) | Bit-exact mismatches=%0d | Worst finite SQNR=%0.2f dB | Worst peak=%0.3f LSB",
            checked_frames, sqnr_checked, bitexact_fails, worst_sqnr, worst_peak_err), UVM_LOW)
    endfunction
endclass
