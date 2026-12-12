`timescale 1ns/1ps
// =============================================================================
// Package : fft_uvm_pkg
// Purpose : Layered UVM 1.2 verification environment for fft_ssr_axis_top:
//             - Sequence item & stimulus generators (impulse, single-tone,
//               multi-tone, chirp, white noise, DC, file-based benchmark)
//             - AXI4-Stream active driver (gaps, bubbles) & output responder
//               (configurable downstream backpressure)
//             - Input & output monitors with cycle-accurate timing stamps
//             - Double-precision DFT/IDFT golden scoreboard (SQNR / RMS / Peak)
//             - Functional coverage subscriber (direction x stimulus x stress)
//             - Regression test (incl. mid-flight reset recovery) & benchmark test
// =============================================================================
package fft_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    `uvm_analysis_imp_decl(_in)
    `uvm_analysis_imp_decl(_out)

    typedef enum int {
        STIM_IMPULSE     = 0,
        STIM_SINGLE_TONE = 1,
        STIM_MULTI_TONE  = 2,
        STIM_CHIRP       = 3,
        STIM_NOISE       = 4,
        STIM_DC          = 5,
        STIM_FILE        = 6
    } fft_stim_e;

    // Largest legal WO = 24 + 1 + log2(2048). Keep X/Z until checked.
    typedef logic signed [35:0] fft_sample_t;

    function automatic string stim_name(fft_stim_e s);
        case (s)
            STIM_IMPULSE     : return "impulse";
            STIM_SINGLE_TONE : return "single_tone";
            STIM_MULTI_TONE  : return "multi_tone";
            STIM_CHIRP       : return "chirp";
            STIM_NOISE       : return "noise";
            STIM_DC          : return "dc";
            STIM_FILE        : return "file";
            default          : return "unknown";
        endcase
    endfunction

    // -------------------------------------------------------------------------
    // Shared configuration object
    // -------------------------------------------------------------------------
    class fft_cfg extends uvm_object;
        `uvm_object_utils(fft_cfg)
        int N            = 128;
        int P            = 1;
        int W_IN         = 14;
        int WO           = 22;
        int OUT_REORDER  = 1;
        int bp_pct       = 0;
        fft_stim_e active_stim = STIM_FILE;
        real tol_lsb     = 4.0;
        real min_sqnr_db = 95.0;
        string dump_file = "";
        string lat_file  = "";

        function new(string name = "fft_cfg");
            super.new(name);
        endfunction

        // Native AXIS stream index -> DFT bin. The serial wrapper emits both
        // lanes of an internal two-lane core. Track which k bits each lane
        // carries through the mixed-radix swaps independently of the RTL.
        function int decode_bin(int out_idx);
            int pc = (P == 1) ? 1 : $clog2(P);
            int cw = $clog2(N) - pc;
            int middle = cw - pc;
            int cycle = out_idx >> pc;
            int result = (out_idx & ((1 << pc) - 1)) << cw;
            int lane_bit[3];
            int remaining = middle;
            if (OUT_REORDER) return out_idx;
            for (int b = 0; b < pc; b++) lane_bit[b] = b;
            while (remaining > 0) begin
                int radix_bits = ((remaining - 1) % pc) + 1;
                for (int b = 0; b < radix_bits; b++) begin
                    result[lane_bit[b]] = cycle[remaining - radix_bits + b];
                    lane_bit[b] = cw - remaining + b;
                end
                remaining -= radix_bits;
            end
            for (int b = 0; b < pc; b++)
                result[lane_bit[b]] = cycle[middle + b];
            return result;
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Transaction item
    // -------------------------------------------------------------------------
    class fft_frame_item extends uvm_sequence_item;
        int        frame_id;
        int        N;
        bit        is_ifft;
        fft_stim_e stim_type;
        int        pre_gap;
        int        bubble_pct;
        int        bp_pct;
        int        abort_after_beats; // > 0 stops driving mid-frame for reset test
        fft_sample_t re[];
        fft_sample_t im[];
        int        bubble_cycles;
        int        stall_cycles;
        longint    start_cycle;
        longint    end_cycle;

        `uvm_object_utils_begin(fft_frame_item)
            `uvm_field_int(frame_id, UVM_ALL_ON)
            `uvm_field_int(N, UVM_ALL_ON)
            `uvm_field_int(is_ifft, UVM_ALL_ON)
            `uvm_field_enum(fft_stim_e, stim_type, UVM_ALL_ON)
            `uvm_field_int(pre_gap, UVM_ALL_ON)
            `uvm_field_int(bubble_pct, UVM_ALL_ON)
            `uvm_field_int(bp_pct, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "fft_frame_item");
            super.new(name);
            abort_after_beats = 0;
        endfunction

        function void do_copy(uvm_object rhs);
            fft_frame_item rhs_t;
            super.do_copy(rhs);
            if (!$cast(rhs_t, rhs)) `uvm_fatal("COPY", "fft_frame_item: cast failed")
            frame_id          = rhs_t.frame_id;
            N                 = rhs_t.N;
            is_ifft           = rhs_t.is_ifft;
            stim_type         = rhs_t.stim_type;
            pre_gap           = rhs_t.pre_gap;
            bubble_pct        = rhs_t.bubble_pct;
            bp_pct            = rhs_t.bp_pct;
            bubble_cycles     = rhs_t.bubble_cycles;
            stall_cycles      = rhs_t.stall_cycles;
            abort_after_beats = rhs_t.abort_after_beats;
            start_cycle       = rhs_t.start_cycle;
            end_cycle         = rhs_t.end_cycle;
            re                = new[rhs_t.re.size()];
            im                = new[rhs_t.im.size()];
            foreach (rhs_t.re[i]) re[i] = rhs_t.re[i];
            foreach (rhs_t.im[i]) im[i] = rhs_t.im[i];
        endfunction

        function void fill_stimulus(int n_pts, fft_stim_e st, int seed_val);
            real pi = 3.14159265358979323846;
            int s = seed_val;
            N = n_pts;
            stim_type = st;
            re = new[N];
            im = new[N];
            for (int n = 0; n < N; n++) begin
                case (st)
                    STIM_IMPULSE: begin
                        re[n] = (n == 0) ? 8191 : 0;
                        im[n] = (n == 0) ? -8192 : 0;
                    end
                    STIM_SINGLE_TONE: begin
                        real a = 2.0 * pi * 11.0 * n / N;
                        re[n] = $rtoi($floor(6000.0 * $cos(a) + 0.5));
                        im[n] = $rtoi($floor(6000.0 * $sin(a) + 0.5));
                    end
                    STIM_MULTI_TONE: begin
                        real v_re = 1600.0 * ($cos(2.0*pi*7.0*n/N) + $cos(2.0*pi*23.0*n/N + 0.5)
                                            + $cos(2.0*pi*51.0*n/N + 1.1) + $cos(2.0*pi*97.0*n/N + 2.0));
                        real v_im = 1600.0 * ($sin(2.0*pi*7.0*n/N) + $sin(2.0*pi*23.0*n/N + 0.5)
                                            + $sin(2.0*pi*51.0*n/N + 1.1) + $sin(2.0*pi*97.0*n/N + 2.0));
                        re[n] = $rtoi($floor(v_re + 0.5));
                        im[n] = $rtoi($floor(v_im + 0.5));
                    end
                    STIM_CHIRP: begin
                        real f0 = 0.05;
                        real f1 = 0.45;
                        real ph = 2.0 * pi * (f0 * n + 0.5 * (f1 - f0) * n * n / N);
                        re[n] = $rtoi($floor(5500.0 * $cos(ph) + 0.5));
                        im[n] = $rtoi($floor(5500.0 * $sin(ph) + 0.5));
                    end
                    STIM_NOISE: begin
                        int r1, r2;
                        r1 = $urandom(s); s = r1;
                        r2 = $urandom(s); s = r2;
                        re[n] = (r1 & 16'h3FFF) - 8192;
                        im[n] = (r2 & 16'h3FFF) - 8192;
                    end
                    STIM_DC: begin
                        re[n] = 8191;
                        im[n] = -8192;
                    end
                    default: begin
                        re[n] = 0;
                        im[n] = 0;
                    end
                endcase
            end
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Driver
    // -------------------------------------------------------------------------
    class fft_driver extends uvm_driver #(fft_frame_item);
        `uvm_component_utils(fft_driver)
        virtual fft_axis_if b;
        fft_cfg cfg;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fft_axis_if)::get(this, "", "vif", b))
                `uvm_fatal("CFG", "fft_driver: missing vif")
            if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("CFG", "fft_driver: missing cfg")
        endfunction

        function void reset_bus();
            b.s_axis_tvalid <= 1'b0;
            b.s_axis_tdata  <= '0;
            b.s_axis_tuser  <= 1'b0;
            b.s_axis_tlast  <= 1'b0;
        endfunction

        task run_phase(uvm_phase phase);
            fft_frame_item req;
            bit has_prefetched = 1'b0;
            int M, beats_to_send;
            logic [2*24*8-1:0] packed_beat;
            reset_bus();
            @(posedge b.clk);
            wait (b.rst === 1'b0);

            forever begin
                if (!has_prefetched)
                    seq_item_port.get_next_item(req);
                has_prefetched = 1'b0;
                cfg.bp_pct = req.bp_pct;
                cfg.active_stim = req.stim_type;
                M = req.N / cfg.P;
                beats_to_send = (req.abort_after_beats > 0 && req.abort_after_beats < M)
                              ? req.abort_after_beats : M;

                if (req.pre_gap > 0) begin
                    @(negedge b.clk);
                    b.s_axis_tvalid <= 1'b0;
                    b.s_axis_tlast  <= 1'b0;
                    repeat (req.pre_gap) @(negedge b.clk);
                end

                for (int beat = 0; beat < beats_to_send; beat++) begin
                    // Optional mid-frame upstream bubble
                    if (req.bubble_pct > 0 && ($urandom_range(0, 99) < req.bubble_pct)) begin
                        int idle_len = $urandom_range(1, 3);
                        @(negedge b.clk);
                        b.s_axis_tvalid <= 1'b0;
                        b.s_axis_tlast  <= 1'b0;
                        repeat (idle_len - 1) @(negedge b.clk);
                    end

                    packed_beat = '0;
                    for (int l = 0; l < cfg.P; l++) begin
                        int idx = beat * cfg.P + l;
                        logic [23:0] re_s = req.re[idx];
                        logic [23:0] im_s = req.im[idx];
                        for (int bi = 0; bi < cfg.W_IN; bi++) begin
                            packed_beat[2*cfg.W_IN*l + bi]            = re_s[bi];
                            packed_beat[2*cfg.W_IN*l + cfg.W_IN + bi] = im_s[bi];
                        end
                    end

                    @(negedge b.clk);
                    b.s_axis_tdata  <= packed_beat;
                    b.s_axis_tuser  <= req.is_ifft;
                    b.s_axis_tlast  <= (beat == M - 1);
                    b.s_axis_tvalid <= 1'b1;

                    do begin
                        @(posedge b.clk);
                    end while (!(b.s_axis_tvalid && b.s_axis_tready) && !b.rst);

                    if (b.rst) break;
                end

                seq_item_port.item_done();
                if (req.abort_after_beats > 0 || b.rst) begin
                    @(negedge b.clk);
                    b.s_axis_tvalid <= 1'b0;
                    b.s_axis_tlast  <= 1'b0;
                end else begin
                    #0;
                    seq_item_port.try_next_item(req);
                    if (req != null) begin
                        has_prefetched = 1'b1;
                    end else begin
                        @(negedge b.clk);
                        b.s_axis_tvalid <= 1'b0;
                        b.s_axis_tlast  <= 1'b0;
                    end
                end
            end
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Output Responder (AXI4-Stream slave backpressure generator)
    // -------------------------------------------------------------------------
    class fft_out_responder extends uvm_component;
        `uvm_component_utils(fft_out_responder)
        virtual fft_axis_if b;
        fft_cfg cfg;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fft_axis_if)::get(this, "", "vif", b))
                `uvm_fatal("CFG", "fft_out_responder: missing vif")
            if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("CFG", "fft_out_responder: missing cfg")
        endfunction

        task run_phase(uvm_phase phase);
            b.m_axis_tready <= 1'b1;
            forever begin
                @(negedge b.clk);
                if (b.rst || cfg.bp_pct <= 0)
                    b.m_axis_tready <= 1'b1;
                else
                    b.m_axis_tready <= ($urandom_range(0, 99) >= cfg.bp_pct);
            end
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Input Monitor
    // -------------------------------------------------------------------------
    class fft_in_monitor extends uvm_monitor;
        `uvm_component_utils(fft_in_monitor)
        virtual fft_axis_if b;
        fft_cfg cfg;
        uvm_analysis_port #(fft_frame_item) ap;

        int cur_beat = 0;
        int gap_cycles = -1;  // no preceding frame after reset
        fft_frame_item cur_item;
        longint cyc = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fft_axis_if)::get(this, "", "vif", b))
                `uvm_fatal("CFG", "fft_in_monitor: missing vif")
            if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("CFG", "fft_in_monitor: missing cfg")
        endfunction

        function void clear_partial();
            cur_beat = 0;
            gap_cycles = -1;
            cur_item = null;
        endfunction

        task run_phase(uvm_phase phase);
            int M;
            forever begin
                @(posedge b.clk);
                cyc++;
                if (b.rst) begin
                    clear_partial();
                    continue;
                end
                M = cfg.N / cfg.P;
                if (!b.s_axis_tvalid) begin
                    if (cur_beat != 0) cur_item.bubble_cycles++;
                    else if (gap_cycles >= 0) gap_cycles++;
                end
                if (b.s_axis_tvalid && b.s_axis_tready) begin
                    // The wrapper samples the direction only on the first beat.
                    if ($isunknown({b.s_axis_tdata, b.s_axis_tlast}) ||
                        (cur_beat == 0 && $isunknown(b.s_axis_tuser)))
                        `uvm_fatal("IN_MON", "Accepted input contains X/Z")
                    if (cur_beat == 0) begin
                        cur_item = fft_frame_item::type_id::create("mon_in_item");
                        cur_item.N           = cfg.N;
                        cur_item.is_ifft     = b.s_axis_tuser;
                        cur_item.stim_type   = cfg.active_stim;
                        cur_item.pre_gap     = gap_cycles;
                        cur_item.start_cycle = cyc;
                        cur_item.re          = new[cfg.N];
                        cur_item.im          = new[cfg.N];
                    end
                    for (int l = 0; l < cfg.P; l++) begin
                        int idx = cur_beat * cfg.P + l;
                        int base_bit = 2 * cfg.W_IN * l;
                        fft_sample_t r_ext = {36{b.s_axis_tdata[base_bit + cfg.W_IN - 1]}};
                        fft_sample_t i_ext = {36{b.s_axis_tdata[base_bit + 2*cfg.W_IN - 1]}};
                        for (int k = 0; k < cfg.W_IN; k++) begin
                            r_ext[k] = b.s_axis_tdata[base_bit + k];
                            i_ext[k] = b.s_axis_tdata[base_bit + cfg.W_IN + k];
                        end
                        cur_item.re[idx] = r_ext;
                        cur_item.im[idx] = i_ext;
                    end
                    if (b.s_axis_tlast !== (cur_beat == M - 1))
                        `uvm_error("IN_MON", $sformatf("s_axis_tlast mismatch at beat %0d/%0d", cur_beat, M))
                    cur_beat++;
                    if (cur_beat == M) begin
                        cur_item.end_cycle = cyc;
                        ap.write(cur_item);
                        cur_beat = 0;
                        gap_cycles = 0;
                    end
                end
            end
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Output Monitor
    // -------------------------------------------------------------------------
    class fft_out_monitor extends uvm_monitor;
        `uvm_component_utils(fft_out_monitor)
        virtual fft_axis_if b;
        fft_cfg cfg;
        uvm_analysis_port #(fft_frame_item) ap;

        int cur_beat = 0;
        int total_frames = 0;
        int stall_cycles = 0;
        fft_frame_item cur_item;
        longint cyc = 0;
        longint first_out_cyc = -1;
        int dump_fd = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fft_axis_if)::get(this, "", "vif", b))
                `uvm_fatal("CFG", "fft_out_monitor: missing vif")
            if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("CFG", "fft_out_monitor: missing cfg")
            if (cfg.dump_file != "") begin
                dump_fd = $fopen(cfg.dump_file, "w");
                if (!dump_fd) `uvm_fatal("IO", $sformatf("Cannot open dump file %s", cfg.dump_file))
            end
        endfunction

        function void clear_partial();
            cur_beat = 0;
            stall_cycles = 0;
            cur_item = null;
        endfunction

        function void final_phase(uvm_phase phase);
            super.final_phase(phase);
            if (dump_fd) $fclose(dump_fd);
        endfunction

        task run_phase(uvm_phase phase);
            int M;
            forever begin
                @(posedge b.clk);
                cyc++;
                if (b.rst) begin
                    clear_partial();
                    continue;
                end
                M = cfg.N / cfg.P;
                if (b.m_axis_tvalid && !b.m_axis_tready) stall_cycles++;
                if (b.m_axis_tvalid && b.m_axis_tready) begin
                    if ($isunknown({b.m_axis_tdata, b.m_axis_tuser, b.m_axis_tlast}))
                        `uvm_fatal("OUT_MON", "Accepted output contains X/Z")
                    if (first_out_cyc < 0) first_out_cyc = cyc;
                    if (cur_beat == 0) begin
                        cur_item = fft_frame_item::type_id::create("mon_out_item");
                        cur_item.N           = cfg.N;
                        cur_item.is_ifft     = b.m_axis_tuser;
                        cur_item.start_cycle = cyc;
                        cur_item.re          = new[cfg.N];
                        cur_item.im          = new[cfg.N];
                    end else if (b.m_axis_tuser !== cur_item.is_ifft) begin
                        `uvm_error("OUT_MON", "m_axis_tuser changed mid-frame")
                    end

                    for (int l = 0; l < cfg.P; l++) begin
                        int idx = cur_beat * cfg.P + l;
                        int base_bit = 2 * cfg.WO * l;
                        fft_sample_t r_ext = {36{b.m_axis_tdata[base_bit + cfg.WO - 1]}};
                        fft_sample_t i_ext = {36{b.m_axis_tdata[base_bit + 2*cfg.WO - 1]}};
                        for (int k = 0; k < cfg.WO; k++) begin
                            r_ext[k] = b.m_axis_tdata[base_bit + k];
                            i_ext[k] = b.m_axis_tdata[base_bit + cfg.WO + k];
                        end
                        cur_item.re[idx] = r_ext;
                        cur_item.im[idx] = i_ext;
                        // Preserve wire order and all signed bits in the benchmark dump.
                        if (dump_fd) $fdisplay(dump_fd, "%0d %0d", r_ext, i_ext);
                    end

                    if (b.m_axis_tlast !== (cur_beat == M - 1))
                        `uvm_error("OUT_MON", $sformatf("m_axis_tlast mismatch at beat %0d/%0d", cur_beat, M))

                    cur_beat++;
                    if (cur_beat == M) begin
                        cur_item.end_cycle = cyc;
                        cur_item.frame_id  = total_frames++;
                        cur_item.stall_cycles = stall_cycles;
                        ap.write(cur_item);
                        cur_beat = 0;
                        stall_cycles = 0;
                    end
                end
            end
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Agent
    // -------------------------------------------------------------------------
    class fft_agent extends uvm_agent;
        `uvm_component_utils(fft_agent)
        uvm_sequencer #(fft_frame_item) sqr;
        fft_driver                      drv;
        fft_out_responder               resp;
        fft_in_monitor                  in_mon;
        fft_out_monitor                 out_mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr     = uvm_sequencer#(fft_frame_item)::type_id::create("sqr", this);
            drv     = fft_driver::type_id::create("drv", this);
            resp    = fft_out_responder::type_id::create("resp", this);
            in_mon  = fft_in_monitor::type_id::create("in_mon", this);
            out_mon = fft_out_monitor::type_id::create("out_mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Scoreboard
    // -------------------------------------------------------------------------
    class fft_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(fft_scoreboard)
        uvm_analysis_imp_in  #(fft_frame_item, fft_scoreboard) imp_in;
        uvm_analysis_imp_out #(fft_frame_item, fft_scoreboard) imp_out;
        uvm_analysis_port    #(fft_frame_item) checked_ap;
        fft_cfg cfg;

        fft_frame_item exp_q[$];
        int            checked_frames = 0;
        longint        first_in_cyc   = -1;
        longint        first_out_cyc  = -1;
        real           worst_sqnr     = 999.0;
        real           worst_peak_err = 0.0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            imp_in  = new("imp_in", this);
            imp_out = new("imp_out", this);
            checked_ap = new("checked_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("CFG", "fft_scoreboard: missing cfg")
        endfunction

        function void clear_pending();
            exp_q.delete();
        endfunction

        function void write_in(fft_frame_item t);
            fft_frame_item cp;
            $cast(cp, t.clone());
            if (first_in_cyc < 0) first_in_cyc = t.start_cycle;
            exp_q.push_back(cp);
        endfunction

        function void compute_golden_dft(fft_frame_item exp, output real g_re[], output real g_im[]);
            real pi = 3.14159265358979323846;
            real dir = exp.is_ifft ? 1.0 : -1.0;
            int N = exp.N;
            g_re = new[N];
            g_im = new[N];
            for (int k = 0; k < N; k++) begin
                real sr = 0.0;
                real si = 0.0;
                for (int n = 0; n < N; n++) begin
                    real ang = dir * 2.0 * pi * k * n / N;
                    real c = $cos(ang);
                    real s = $sin(ang);
                    real xr = real'($signed(exp.re[n]));
                    real xi = real'($signed(exp.im[n]));
                    sr += xr * c - xi * s;
                    si += xr * s + xi * c;
                end
                g_re[k] = sr;
                g_im[k] = si;
            end
        endfunction

        function void write_out(fft_frame_item act);
            fft_frame_item exp;
            real g_re[], g_im[];
            real sig_pow = 0.0;
            real err_pow = 0.0;
            real peak_err = 0.0;
            real rms_err, sqnr_db;

            if (first_out_cyc < 0) first_out_cyc = act.start_cycle;

            if (exp_q.size() == 0) begin
                `uvm_error("SB", "Unexpected output frame with empty expected queue")
                return;
            end
            exp = exp_q.pop_front();

            if (act.N !== exp.N)
                `uvm_error("SB", $sformatf("Frame size mismatch: act=%0d exp=%0d", act.N, exp.N))
            if (act.is_ifft !== exp.is_ifft)
                `uvm_error("SB", $sformatf("Frame %0d direction mismatch: act=%0b exp=%0b", checked_frames, act.is_ifft, exp.is_ifft))

            compute_golden_dft(exp, g_re, g_im);

            for (int k = 0; k < act.N; k++) begin
                int bin_idx = cfg.decode_bin(k);
                real dr = real'($signed(act.re[k])) - g_re[bin_idx];
                real di = real'($signed(act.im[k])) - g_im[bin_idx];
                real mag_sq = dr*dr + di*di;
                real mag = $sqrt(mag_sq);
                sig_pow += g_re[bin_idx]*g_re[bin_idx] + g_im[bin_idx]*g_im[bin_idx];
                err_pow += mag_sq;
                if (mag > peak_err) peak_err = mag;
            end

            rms_err = $sqrt(err_pow / act.N);
            sqnr_db = (err_pow > 0.0 && sig_pow > 0.0) ? (10.0 * $log10(sig_pow / err_pow)) : 999.0;

            if (err_pow > 0.0 && sig_pow > 0.0 && sqnr_db < worst_sqnr) worst_sqnr = sqnr_db;
            if (peak_err > worst_peak_err) worst_peak_err = peak_err;

            `uvm_info("SB", $sformatf(
                "Frame %0d (%s, N=%0d, lat=%0d cyc): SQNR=%s, RMS=%0.3f LSB, Peak=%0.3f LSB",
                checked_frames, exp.is_ifft ? "IFFT" : "FFT", act.N,
                act.start_cycle - exp.start_cycle,
                (err_pow > 0.0 && sig_pow > 0.0) ? $sformatf("%0.2f dB", sqnr_db) : "INF",
                rms_err, peak_err), UVM_LOW)

            if (peak_err > cfg.tol_lsb)
                `uvm_error("SB", $sformatf("Frame %0d peak error %0.3f exceeds tol %0.3f", checked_frames, peak_err, cfg.tol_lsb))
            if (err_pow > 0.0 && sig_pow > 0.0 && sqnr_db < cfg.min_sqnr_db)
                `uvm_error("SB", $sformatf("Frame %0d SQNR %0.2f dB below min %0.2f dB", checked_frames, sqnr_db, cfg.min_sqnr_db))

            checked_frames++;
            exp.stall_cycles = act.stall_cycles;
            checked_ap.write(exp);
        endfunction

        task wait_all_done(int timeout_cycles = 50000);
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
            if (checked_frames == 0)
                `uvm_error("SB", "No frames were checked!")
            if (exp_q.size() != 0)
                `uvm_error("SB", $sformatf("%0d expected frames still pending at end of test", exp_q.size()))
            if (cfg.lat_file != "" && first_in_cyc >= 0 && first_out_cyc >= 0) begin
                int lfd = $fopen(cfg.lat_file, "w");
                if (lfd) begin
                    $fdisplay(lfd, "%0d", first_out_cyc - first_in_cyc);
                    $fclose(lfd);
                end else `uvm_error("IO", $sformatf("Cannot open latency file %s", cfg.lat_file))
            end
            `uvm_info("SB_SUMMARY", $sformatf(
                "Checked %0d frames | Worst finite SQNR=%0.2f dB | Worst peak error=%0.3f LSB",
                checked_frames, worst_sqnr, worst_peak_err), UVM_LOW)
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Functional Coverage Subscriber
    // -------------------------------------------------------------------------
    class fft_coverage extends uvm_subscriber #(fft_frame_item);
        `uvm_component_utils(fft_coverage)
        bit        cov_ifft;
        fft_stim_e cov_stim;
        bit        cov_gap;
        bit        has_previous;
        bit        cov_bubbles;
        bit        cov_bp;
        int        frames, gapped_frames, bubbly_frames, stalled_frames;

        covergroup cg_frame;
            cp_dir: coverpoint cov_ifft {
                bins fft  = {1'b0};
                bins ifft = {1'b1};
            }
            cp_stim: coverpoint cov_stim {
                bins impulse     = {STIM_IMPULSE};
                bins single_tone = {STIM_SINGLE_TONE};
                bins multi_tone  = {STIM_MULTI_TONE};
                bins chirp       = {STIM_CHIRP};
                bins noise       = {STIM_NOISE};
                bins dc          = {STIM_DC};
            }
            cp_gap: coverpoint cov_gap iff (has_previous) {
                bins back_to_back = {1'b0};
                bins gapped       = {1'b1};
            }
            cp_bubbles: coverpoint cov_bubbles {
                bins smooth = {1'b0};
                bins bubbly = {1'b1};
            }
            cp_bp: coverpoint cov_bp {
                bins ready       = {1'b0};
                bins backpress   = {1'b1};
            }
            cx_dir_stim: cross cp_dir, cp_stim;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg_frame = new();
        endfunction

        function void write(fft_frame_item t);
            if (t.stim_type == STIM_FILE) return;
            cov_ifft    = t.is_ifft;
            cov_stim    = t.stim_type;
            has_previous = (t.pre_gap >= 0);
            cov_gap     = (t.pre_gap > 0);
            cov_bubbles = (t.bubble_cycles > 0);
            cov_bp      = (t.stall_cycles > 0);
            frames++;
            if (cov_gap) gapped_frames++;
            if (cov_bubbles) bubbly_frames++;
            if (cov_bp) stalled_frames++;
            cg_frame.sample();
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            if (frames > 0)
                `uvm_info("COV", $sformatf("Functional coverage = %0.2f%% | Observed %0d frames: gaps=%0d bubbles=%0d stalls=%0d",
                    cg_frame.get_inst_coverage(), frames, gapped_frames, bubbly_frames, stalled_frames), UVM_LOW)
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Environment
    // -------------------------------------------------------------------------
    class fft_env extends uvm_env;
        `uvm_component_utils(fft_env)
        fft_agent      agt;
        fft_scoreboard sb;
        fft_coverage   cov;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agt = fft_agent::type_id::create("agt", this);
            sb  = fft_scoreboard::type_id::create("sb", this);
            cov = fft_coverage::type_id::create("cov", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agt.in_mon.ap.connect(sb.imp_in);
            agt.out_mon.ap.connect(sb.imp_out);
            sb.checked_ap.connect(cov.analysis_export);
        endfunction

        function void reset_state();
            sb.clear_pending();
            agt.in_mon.clear_partial();
            agt.out_mon.clear_partial();
            agt.drv.reset_bus();
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Sequences
    // -------------------------------------------------------------------------
    class fft_regression_seq extends uvm_sequence #(fft_frame_item);
        `uvm_object_utils(fft_regression_seq)
        fft_cfg cfg;

        function new(string name = "fft_regression_seq");
            super.new(name);
        endfunction

        task send_frame(bit is_ifft, fft_stim_e st, int gap, int bub, int bp, int seed_val, int abort_beats = 0);
            fft_frame_item req = fft_frame_item::type_id::create("req");
            start_item(req);
            req.fill_stimulus(cfg.N, st, seed_val);
            req.is_ifft           = is_ifft;
            req.pre_gap           = gap;
            req.bubble_pct        = bub;
            req.bp_pct            = bp;
            req.abort_after_beats = abort_beats;
            finish_item(req);
        endtask

        task body();
            // Cover all 6 stimulus types in both FFT & IFFT, back-to-back, gaps, bubbles, and backpressure
            send_frame(0, STIM_IMPULSE,     0,  0,  0, 101);
            send_frame(1, STIM_IMPULSE,     0,  0,  0, 102); // mixed back-to-back FFT->IFFT
            send_frame(0, STIM_SINGLE_TONE, 0,  0,  0, 103); // mixed back-to-back IFFT->FFT
            send_frame(1, STIM_SINGLE_TONE, 5,  0,  0, 104); // non-window-aligned gap
            send_frame(0, STIM_MULTI_TONE,  0, 25,  0, 105); // upstream bubble stress
            send_frame(1, STIM_MULTI_TONE,  0,  0, 35, 106); // downstream backpressure stress
            send_frame(0, STIM_CHIRP,      17, 20, 25, 107); // gap + simultaneous bubbles & BP
            send_frame(1, STIM_CHIRP,       0,  0,  0, 108);
            send_frame(0, STIM_NOISE,       0,  0,  0, 2025);
            send_frame(1, STIM_NOISE,       0, 15, 20, 2026);
            send_frame(0, STIM_DC,          0,  0,  0, 109);
            send_frame(1, STIM_DC,          0,  0,  0, 110);
        endtask
    endclass

    class fft_partial_seq extends uvm_sequence #(fft_frame_item);
        `uvm_object_utils(fft_partial_seq)
        fft_cfg cfg;

        function new(string name = "fft_partial_seq");
            super.new(name);
        endfunction

        task body();
            fft_frame_item req = fft_frame_item::type_id::create("partial_req");
            int ab = (cfg.N / cfg.P > 20) ? 20 : (cfg.N / cfg.P / 2);
            start_item(req);
            req.fill_stimulus(cfg.N, STIM_NOISE, 777);
            req.is_ifft           = 1'b0;
            req.pre_gap           = 0;
            req.bubble_pct        = 0;
            req.bp_pct            = 0;
            req.abort_after_beats = ab;
            finish_item(req);
        endtask
    endclass

    class fft_post_reset_seq extends uvm_sequence #(fft_frame_item);
        `uvm_object_utils(fft_post_reset_seq)
        fft_cfg cfg;

        function new(string name = "fft_post_reset_seq");
            super.new(name);
        endfunction

        task body();
            for (int d = 0; d < 2; d++) begin
                fft_frame_item req = fft_frame_item::type_id::create("post_req");
                start_item(req);
                req.fill_stimulus(cfg.N, d ? STIM_SINGLE_TONE : STIM_NOISE, 900 + d);
                req.is_ifft    = d[0];
                req.pre_gap    = 0;
                req.bubble_pct = 0;
                // Keep the responder active until the final output drains.
                req.bp_pct     = d ? 25 : 0;
                finish_item(req);
            end
        endtask
    endclass

    class fft_file_bench_seq extends uvm_sequence #(fft_frame_item);
        `uvm_object_utils(fft_file_bench_seq)
        fft_cfg cfg;
        string  in_file = "build/input.txt";
        int     n_frames = 5;

        function new(string name = "fft_file_bench_seq");
            super.new(name);
        endfunction

        task body();
            int fd = $fopen(in_file, "r");
            int inverse_at = n_frames;
            if (!fd) `uvm_fatal("IO", $sformatf("Cannot open %s", in_file))
            void'($value$plusargs("IFFT_AT=%d", inverse_at));
            if (inverse_at < 0 || inverse_at > n_frames)
                `uvm_fatal("CFG", "IFFT_AT must name a frame boundary")
            for (int fr = 0; fr < n_frames; fr++) begin
                fft_frame_item req = fft_frame_item::type_id::create($sformatf("bench_%0d", fr));
                start_item(req);
                req.N          = cfg.N;
                req.is_ifft    = (fr >= inverse_at);
                req.stim_type  = STIM_FILE;
                req.pre_gap    = 0;
                req.bubble_pct = 0;
                req.bp_pct     = 0;
                req.re         = new[cfg.N];
                req.im         = new[cfg.N];
                for (int n = 0; n < cfg.N; n++) begin
                    fft_sample_t r, j;
                    int limit = 1 << (cfg.W_IN - 1);
                    if ($fscanf(fd, "%d %d", r, j) != 2)
                        `uvm_fatal("IO", $sformatf("Short read in %s at frame %0d sample %0d", in_file, fr, n))
                    if ($isunknown({r,j}) || r < -limit || r >= limit || j < -limit || j >= limit)
                        `uvm_fatal("IO", $sformatf("Invalid %0d-bit sample in %s at frame %0d sample %0d", cfg.W_IN, in_file, fr, n))
                    req.re[n] = r;
                    req.im[n] = j;
                end
                finish_item(req);
            end
            $fclose(fd);
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Base Test
    // -------------------------------------------------------------------------
    class fft_base_test extends uvm_test;
        `uvm_component_utils(fft_base_test)
        fft_env env;
        fft_cfg cfg;
        virtual fft_axis_if b;
        int expected_frames;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            string df = "";
            string lf = "";
            super.build_phase(phase);
            cfg = fft_cfg::type_id::create("cfg");
            if (!uvm_config_db#(virtual fft_axis_if)::get(this, "", "vif", b))
                `uvm_fatal("CFG", "fft_base_test: missing vif")
            void'(uvm_config_db#(int)::get(this, "", "N", cfg.N));
            void'(uvm_config_db#(int)::get(this, "", "P", cfg.P));
            void'(uvm_config_db#(int)::get(this, "", "W_IN", cfg.W_IN));
            void'(uvm_config_db#(int)::get(this, "", "WO", cfg.WO));
            void'(uvm_config_db#(int)::get(this, "", "OUT_REORDER", cfg.OUT_REORDER));
            if ($value$plusargs("OUT_FILE=%s", df)) cfg.dump_file = df;
            if ($value$plusargs("LAT_FILE=%s", lf)) cfg.lat_file  = lf;

            uvm_config_db#(fft_cfg)::set(this, "*", "cfg", cfg);
            env = fft_env::type_id::create("env", this);
        endfunction

        // Report runs bottom-up, after the scoreboard has checked its queue.
        function void report_phase(uvm_phase phase);
            uvm_report_server server = uvm_report_server::get_server();
            super.report_phase(phase);
            if (env.sb.checked_frames != expected_frames)
                `uvm_error("TEST", $sformatf("Expected %0d frames, checked %0d", expected_frames, env.sb.checked_frames))
            if (env.agt.in_mon.cur_beat || env.agt.out_mon.cur_beat)
                `uvm_error("TEST", "Partial input or output frame remains at end of test")
            if (server.get_severity_count(UVM_ERROR) == 0 && server.get_severity_count(UVM_FATAL) == 0)
                `uvm_info("PASS", $sformatf("UVM %s PASSED (%0d frames verified)", get_type_name(), env.sb.checked_frames), UVM_LOW)
        endfunction
    endclass

    // -------------------------------------------------------------------------
    // Full Regression Test (all stimuli, stress, mid-flight reset recovery)
    // -------------------------------------------------------------------------
    class fft_full_regression_test extends fft_base_test;
        `uvm_component_utils(fft_full_regression_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            fft_regression_seq seq;
            fft_partial_seq    pseq;
            fft_post_reset_seq rseq;
            phase.raise_objection(this);
            expected_frames = 14;

            wait (b.rst === 1'b0);
            repeat (2) @(posedge b.clk);

            // Phase 1: 12-frame mixed FFT/IFFT, gap, bubble, and backpressure regression
            seq     = fft_regression_seq::type_id::create("seq");
            seq.cfg = cfg;
            seq.start(env.agt.sqr);
            env.sb.wait_all_done(200000);

            // Phase 2: Mid-flight synchronous reset recovery
            `uvm_info("TEST", "Starting mid-flight synchronous reset recovery test...", UVM_LOW)
            pseq     = fft_partial_seq::type_id::create("pseq");
            pseq.cfg = cfg;
            pseq.start(env.agt.sqr);
            repeat (5) @(negedge b.clk);
            b.rst = 1'b1;
            repeat (6) @(posedge b.clk);
            @(negedge b.clk);
            env.reset_state();
            b.rst = 1'b0;
            repeat (4) @(posedge b.clk);

            // Phase 3: Post-reset clean FFT + IFFT verification
            rseq     = fft_post_reset_seq::type_id::create("rseq");
            rseq.cfg = cfg;
            rseq.start(env.agt.sqr);
            env.sb.wait_all_done(50000);

            phase.drop_objection(this);
        endtask
    endclass

    // -------------------------------------------------------------------------
    // Standardized 5-Frame Benchmark Test
    // -------------------------------------------------------------------------
    class fft_benchmark_test extends fft_base_test;
        `uvm_component_utils(fft_benchmark_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            fft_file_bench_seq seq;
            string in_f = "build/input.txt";
            int    nf   = 5;
            phase.raise_objection(this);
            void'($value$plusargs("IN_FILE=%s", in_f));
            void'($value$plusargs("N_FRAMES=%d", nf));
            if (nf <= 0) `uvm_fatal("CFG", "N_FRAMES must be positive")
            expected_frames = nf;

            wait (b.rst === 1'b0);
            repeat (2) @(posedge b.clk);

            seq          = fft_file_bench_seq::type_id::create("seq");
            seq.cfg      = cfg;
            seq.in_file  = in_f;
            seq.n_frames = nf;
            seq.start(env.agt.sqr);

            env.sb.wait_all_done(100000);
            phase.drop_objection(this);
        endtask
    endclass

    // Only the four explicitly reduced-precision experiments use this test.
    // The standard benchmark and full regression keep the 4 LSB / 95 dB gates.
    // The external runner additionally requires exact integer model agreement.
    class fft_resolution_test extends fft_benchmark_test;
        `uvm_component_utils(fft_resolution_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            int a, it, tw, f;
            real amplitude, rms_budget, coeff_error;
            super.build_phase(phase);
            if (!uvm_config_db#(int)::get(this,"","TW_ARCH",a) ||
                !uvm_config_db#(int)::get(this,"","ITER",it) ||
                !uvm_config_db#(int)::get(this,"","TW_W",tw) ||
                !uvm_config_db#(int)::get(this,"","W_FRAC",f))
                `uvm_fatal("CFG", "Missing precision settings")
            if (cfg.N != 128 || cfg.P != 1 || !cfg.OUT_REORDER)
                `uvm_fatal("CFG", "Resolution tests require natural 128x1")
            amplitude = (1 << (cfg.W_IN - 1)) - 1;
            if (cfg.W_IN == 8 && a == 0 && it == 22 && tw == 25 && f == 5) begin
                // One output LSB rms at the full-scale tone, 4 LSB peak unchanged.
                rms_budget = 1.0;
            end else if (cfg.W_IN == 14 && a == 0 && it == 22 && tw == 25 && f == 0) begin
                // Unit-LSB stage errors propagated by the remaining butterflies.
                rms_budget = $sqrt(126.0);
                cfg.tol_lsb = 126.0;
            end else if (cfg.W_IN == 14 && f == 5 &&
                         ((a == 0 && it == 8 && tw == 25) ||
                          (a == 1 && it == 22 && tw == 8))) begin
                // Five nontrivial radix-2 stages. Include finite CORDIC gain.
                coeff_error = (a == 0) ? 1.0/128.0 + 0.000011 : $sqrt(0.5)/64.0;
                cfg.tol_lsb = (amplitude+1.0)*128.0*($pow(1.0+coeff_error,5.0)-1.0)+5.0;
                rms_budget = cfg.tol_lsb / $sqrt(128.0);
            end else begin
                `uvm_fatal("CFG", "Use the standard test for this configuration")
            end
            cfg.min_sqnr_db = 20.0*$log10(amplitude*$sqrt(128.0)/rms_budget);
            `uvm_info("RESOLUTION", $sformatf("Characterization only. Peak <= %0.3f, SQNR >= %0.3f dB",cfg.tol_lsb,cfg.min_sqnr_db), UVM_LOW)
        endfunction
    endclass
endpackage
