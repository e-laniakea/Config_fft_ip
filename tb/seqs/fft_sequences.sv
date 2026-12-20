// =============================================================================
// File   : fft_sequences.sv
// Purpose: Stimulus sequences: smoke, full regression (covering all 7 spectra,
//          b2b / 1-cycle / multi-cycle inter-frame gaps on both FFT & IFFT,
//          mid-frame bubbles, corner-neg), fault recovery (TLAST + mid-frame
//          reset), and file-based benchmark sequence.
// =============================================================================

class fft_smoke_seq extends uvm_sequence #(fft_frame_item);
    `uvm_object_utils(fft_smoke_seq)
    fft_cfg cfg;

    function new(string name = "fft_smoke_seq");
        super.new(name);
    endfunction

    task body();
        fft_stim_e kinds[4] = '{STIM_IMPULSE, STIM_SINGLETONE, STIM_NOISE, STIM_MULTITONE};
        for (int i = 0; i < 4; i++) begin
            fft_frame_item it = fft_frame_item::type_id::create($sformatf("smoke_%0d", i));
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft         = i[0];
            it.inter_frame_gap = (i == 2) ? 1 : 0;
            it.fill_stimulus(kinds[i], (i * 7 + 5) % cfg.N, 100 + i);
            start_item(it);
            finish_item(it);
        end
    endtask
endclass

class fft_regression_seq extends uvm_sequence #(fft_frame_item);
    `uvm_object_utils(fft_regression_seq)
    fft_cfg cfg;

    function new(string name = "fft_regression_seq");
        super.new(name);
    endfunction

    task body();
        fft_stim_e stims[7] = '{
            STIM_IMPULSE, STIM_DC, STIM_SINGLETONE, STIM_MULTITONE,
            STIM_CHIRP, STIM_NOISE, STIM_CORNER_NEG
        };
        // 3-cycle pattern (coprime with 2) ensures both FFT and IFFT hit 0, 1, and >=2 gaps.
        int gaps[3] = '{0, 1, 5};

        for (int i = 0; i < 14; i++) begin
            fft_frame_item it = fft_frame_item::type_id::create($sformatf("reg_%0d", i));
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft           = (i % 2 == 1);
            it.inter_frame_gap   = (i == 0) ? 0 : gaps[i % 3];
            it.mid_frame_bubbles = (i >= 8 && i <= 11);
            it.fill_stimulus(stims[i % 7], (i * 13 + 3) % cfg.N, 500 + i);
            start_item(it);
            finish_item(it);
        end
    endtask
endclass

class fft_tlast_fault_seq extends uvm_sequence #(fft_frame_item);
    `uvm_object_utils(fft_tlast_fault_seq)
    fft_cfg cfg;

    function new(string name = "fft_tlast_fault_seq");
        super.new(name);
    endfunction

    task body();
        // 1. Clean FFT frame
        begin
            fft_frame_item it = fft_frame_item::type_id::create("clean_pre");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft = 1'b0;
            it.fill_stimulus(STIM_SINGLETONE, 11, 1);
            start_item(it); finish_item(it);
        end

        // 2. Early TLAST fault injection (must assert err_tlast once without reframing)
        begin
            fft_frame_item it = fft_frame_item::type_id::create("early_tlast");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft            = 1'b1;
            it.inject_early_tlast = 1'b1;
            it.early_tlast_beat   = 3;
            it.fill_stimulus(STIM_NOISE, 5, 22);
            start_item(it); finish_item(it);
        end

        // 3. Missing TLAST fault injection (must assert err_tlast once without reframing)
        begin
            fft_frame_item it = fft_frame_item::type_id::create("miss_tlast");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft              = 1'b0;
            it.inject_missing_tlast = 1'b1;
            it.fill_stimulus(STIM_MULTITONE, 9, 33);
            start_item(it); finish_item(it);
        end

        // 4. Clean frame verifying fixed-length framing stays intact after TLAST faults
        begin
            fft_frame_item it = fft_frame_item::type_id::create("clean_post_tlast");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft = 1'b1;
            it.fill_stimulus(STIM_CHIRP, 7, 44);
            start_item(it); finish_item(it);
        end
    endtask
endclass

class fft_rst_recovery_seq extends uvm_sequence #(fft_frame_item);
    `uvm_object_utils(fft_rst_recovery_seq)
    fft_cfg cfg;

    function new(string name = "fft_rst_recovery_seq");
        super.new(name);
    endfunction

    task body();
        // 1. Live frame pushed into the pipeline so mid-frame reset flushes in-flight state
        begin
            fft_frame_item it = fft_frame_item::type_id::create("in_flight_pre_rst");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft = 1'b0;
            it.fill_stimulus(STIM_SINGLETONE, 17, 50);
            start_item(it); finish_item(it);
        end

        // 2. Mid-frame synchronous reset pulse while previous frame is in flight
        begin
            fft_frame_item it = fft_frame_item::type_id::create("mid_rst");
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft           = 1'b0;
            it.partial_abort_rst = 1'b1;
            it.abort_beats       = (cfg.M > 8) ? 7 : 2;
            it.fill_stimulus(STIM_NOISE, 3, 55);
            start_item(it); finish_item(it);
        end

        // 3. Clean back-to-back FFT + IFFT immediately after reset
        for (int k = 0; k < 2; k++) begin
            fft_frame_item it = fft_frame_item::type_id::create($sformatf("post_rst_%0d", k));
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft = k[0];
            it.fill_stimulus(k == 0 ? STIM_SINGLETONE : STIM_NOISE, 13, 66 + k);
            start_item(it); finish_item(it);
        end
    endtask
endclass

class fft_file_bench_seq extends uvm_sequence #(fft_frame_item);
    `uvm_object_utils(fft_file_bench_seq)
    fft_cfg cfg;
    int     n_frames = 5;

    function new(string name = "fft_file_bench_seq");
        super.new(name);
    endfunction

    task body();
        int fd = $fopen(cfg.in_file, "r");
        if (!fd) `uvm_fatal("IO", $sformatf("Cannot open +IN_FILE=%s", cfg.in_file))
        for (int f = 0; f < n_frames; f++) begin
            fft_frame_item it = fft_frame_item::type_id::create($sformatf("bench_%0d", f));
            it.alloc(cfg.N, cfg.W_IN);
            it.is_ifft   = 1'b0;
            it.stim_kind = STIM_FILE;
            for (int n = 0; n < cfg.N; n++) begin
                int rv, iv;
                if ($fscanf(fd, "%d %d", rv, iv) != 2)
                    `uvm_fatal("IO", $sformatf("Unexpected EOF reading %s frame=%0d idx=%0d", cfg.in_file, f, n))
                it.re[n] = rv;
                it.im[n] = iv;
            end
            start_item(it);
            finish_item(it);
        end
        $fclose(fd);
    endtask
endclass
