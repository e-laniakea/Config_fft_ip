// =============================================================================
// File   : axis_master_agent.sv
// Purpose: Configuration, frame sequence item, AXI4-Stream master driver,
//          master monitor (with real inter-frame gap, mid-frame bubble, and
//          stimulus metadata tracking), and master agent.
// =============================================================================

typedef enum int {
    STIM_IMPULSE    = 0,
    STIM_DC         = 1,
    STIM_SINGLETONE = 2,
    STIM_MULTITONE  = 3,
    STIM_CHIRP      = 4,
    STIM_NOISE      = 5,
    STIM_CORNER_NEG = 6,
    STIM_FILE       = 7
} fft_stim_e;

typedef enum int {
    BP_NONE        = 0,
    BP_RANDOM      = 1,
    BP_HEAVY_STALL = 2,
    BP_TAIL_STALL  = 3
} fft_bp_e;

class fft_cfg extends uvm_object;
    `uvm_object_utils(fft_cfg)

    int N_LOG2       = 7;
    int P_LOG2       = 0;
    int W_IN         = 14;
    int W_FRAC       = 4;
    int TW_W         = 18;
    int OUT_REORDER  = 1;
    int SCALING_MODE = 0;

    int N;
    int P;
    int M;
    int WO;

    real tol_lsb        = 4.0;
    real max_rms_lsb    = 1.5;
    real min_sqnr_db    = 85.0;
    bit  check_bitexact = 1'b1;

    string in_file  = "";
    string out_file = "";
    string lat_file = "";

    fft_bp_e   bp_mode = BP_NONE;
    fft_stim_e stim_meta_q[$];

    function new(string name = "fft_cfg");
        super.new(name);
    endfunction

    function void derive();
        real tw_bound;
        N  = 1 << N_LOG2;
        P  = 1 << P_LOG2;
        M  = N / P;
        WO = (SCALING_MODE != 0) ? (W_IN + 1) : (W_IN + 1 + N_LOG2);
        // Physics-based error budgets for peak LSB, RMS LSB, and active SQNR checks.
        if (SCALING_MODE != 0) begin
            tol_lsb     = 4.0;
            max_rms_lsb = 1.5;
            min_sqnr_db = 0.0; // dynamic floor from signal RMS / max_rms_lsb
        end else if (TW_W >= 24) begin
            tw_bound    = (real'(N) * real'(1 << (W_IN - 1))) / real'(1 << (TW_W - 2));
            tol_lsb     = 4.0 + tw_bound * 0.75;
            max_rms_lsb = 1.5 + tw_bound * 0.25;
            min_sqnr_db = (W_IN <= 8) ? 54.0 : ((W_IN <= 12) ? 78.0 : 95.0);
        end else begin
            // 18-bit twiddle (16 fractional bits): coherent amplitude N * 2^(W_IN-1)
            // scales coefficient truncation error proportionally.
            tw_bound    = (real'(N) * real'(1 << (W_IN - 1))) / real'(1 << (TW_W - 2));
            tol_lsb     = 6.0 + tw_bound * 0.75;
            max_rms_lsb = 2.0 + tw_bound * 0.25;
            min_sqnr_db = (W_IN <= 8) ? 54.0 : ((W_IN <= 12) ? 78.0 : 90.0);
        end
    endfunction
endclass

class fft_frame_item extends uvm_sequence_item;
    int        N;
    int        W_IN;
    bit        is_ifft;
    fft_stim_e stim_kind;
    longint    re[];
    longint    im[];

    int        inter_frame_gap      = 0;
    bit        mid_frame_bubbles    = 1'b0;
    bit        inject_early_tlast   = 1'b0;
    int        early_tlast_beat     = 3;
    bit        inject_missing_tlast = 1'b0;
    bit        partial_abort_rst    = 1'b0;
    int        abort_beats          = 4;

    longint    start_cycle;
    int        stall_cycles;

    `uvm_object_utils_begin(fft_frame_item)
        `uvm_field_int(N, UVM_ALL_ON)
        `uvm_field_int(W_IN, UVM_ALL_ON)
        `uvm_field_int(is_ifft, UVM_ALL_ON)
        `uvm_field_int(inter_frame_gap, UVM_ALL_ON)
    `uvm_object_utils_end

    function new(string name = "fft_frame_item");
        super.new(name);
    endfunction

    function void alloc(int n_pts, int w_bits);
        N    = n_pts;
        W_IN = w_bits;
        re   = new[N];
        im   = new[N];
    endfunction

    function void do_copy(uvm_object rhs);
        fft_frame_item r;
        super.do_copy(rhs);
        if (!$cast(r, rhs)) return;
        N                    = r.N;
        W_IN                 = r.W_IN;
        is_ifft              = r.is_ifft;
        stim_kind            = r.stim_kind;
        inter_frame_gap      = r.inter_frame_gap;
        mid_frame_bubbles    = r.mid_frame_bubbles;
        inject_early_tlast   = r.inject_early_tlast;
        early_tlast_beat     = r.early_tlast_beat;
        inject_missing_tlast = r.inject_missing_tlast;
        partial_abort_rst    = r.partial_abort_rst;
        abort_beats          = r.abort_beats;
        start_cycle          = r.start_cycle;
        stall_cycles         = r.stall_cycles;
        re = new[r.re.size()];
        im = new[r.im.size()];
        for (int i = 0; i < r.re.size(); i++) begin
            re[i] = r.re[i];
            im[i] = r.im[i];
        end
    endfunction

    function void fill_stimulus(fft_stim_e kind, int tone_bin = 7, int seed = 1);
        real pi = 3.14159265358979323846;
        longint max_pos = (64'sd1 << (W_IN - 1)) - 1;
        longint min_neg = -(64'sd1 << (W_IN - 1));
        int amp;
        stim_kind = kind;
        for (int n = 0; n < N; n++) begin
            re[n] = 0;
            im[n] = 0;
        end
        case (kind)
            STIM_IMPULSE: begin
                re[tone_bin % N] = max_pos / 2;
                im[tone_bin % N] = -max_pos / 3;
            end
            STIM_DC: begin
                for (int n = 0; n < N; n++) begin
                    re[n] = max_pos / 2;
                    im[n] = min_neg / 2;
                end
            end
            STIM_SINGLETONE: begin
                amp = int'(real'(max_pos) * 0.72);
                for (int n = 0; n < N; n++) begin
                    real a = 2.0 * pi * real'(tone_bin) * real'(n) / real'(N);
                    re[n] = longint'($floor(real'(amp) * $cos(a) + 0.5));
                    im[n] = longint'($floor(real'(amp) * $sin(a) + 0.5));
                end
            end
            STIM_MULTITONE: begin
                amp = int'(real'(max_pos) * 0.20);
                for (int n = 0; n < N; n++) begin
                    real r = $cos(2.0 * pi * 3.0 * n / N)
                           + $cos(2.0 * pi * 19.0 * n / N + 0.5)
                           + $cos(2.0 * pi * 43.0 * n / N + 1.1)
                           + $cos(2.0 * pi * ((N/2)+7) * n / N + 2.0);
                    real m = $sin(2.0 * pi * 3.0 * n / N)
                           + $sin(2.0 * pi * 19.0 * n / N + 0.5)
                           + $sin(2.0 * pi * 43.0 * n / N + 1.1)
                           + $sin(2.0 * pi * ((N/2)+7) * n / N + 2.0);
                    re[n] = longint'($floor(real'(amp) * r + 0.5));
                    im[n] = longint'($floor(real'(amp) * m + 0.5));
                end
            end
            STIM_CHIRP: begin
                amp = int'(real'(max_pos) * 0.65);
                for (int n = 0; n < N; n++) begin
                    real ph = 2.0 * pi * (0.05 * n + 0.5 * 0.40 * n * n / N);
                    re[n] = longint'($floor(real'(amp) * $cos(ph) + 0.5));
                    im[n] = longint'($floor(real'(amp) * $sin(ph) + 0.5));
                end
            end
            STIM_NOISE: begin
                int s = seed * 1103515245 + 12345;
                for (int n = 0; n < N; n++) begin
                    int vr, vi;
                    s = s * 1103515245 + 12345;
                    vr = (s >>> 8) & ((1 << W_IN) - 1);
                    if (vr >= (1 << (W_IN - 1))) vr -= (1 << W_IN);
                    s = s * 1103515245 + 12345;
                    vi = (s >>> 8) & ((1 << W_IN) - 1);
                    if (vi >= (1 << (W_IN - 1))) vi -= (1 << W_IN);
                    re[n] = vr;
                    im[n] = vi;
                end
            end
            STIM_CORNER_NEG: begin
                // Stress sign extension & conjugation on most negative 2's complement
                for (int n = 0; n < N; n++) begin
                    re[n] = (n[0] == 0) ? min_neg : max_pos;
                    im[n] = min_neg;
                end
            end
            default: ;
        endcase
    endfunction
endclass

class axis_master_driver extends uvm_driver #(fft_frame_item);
    `uvm_component_utils(axis_master_driver)
    virtual axis_if vif;
    fft_cfg cfg;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual axis_if)::get(this, "", "vif", vif))
            `uvm_fatal("VIF", "axis_master_driver: missing vif")
        if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
            `uvm_fatal("CFG", "axis_master_driver: missing cfg")
    endfunction

    task run_phase(uvm_phase phase);
        fft_frame_item item;
        vif.s_axis_tvalid <= 1'b0;
        vif.s_axis_tdata  <= '0;
        vif.s_axis_tuser  <= 1'b0;
        vif.s_axis_tlast  <= 1'b0;

        while (vif.aresetn !== 1'b1) @(posedge vif.aclk);

        forever begin
            seq_item_port.get_next_item(item);
            drive_frame(item);
            seq_item_port.item_done();
        end
    endtask

    task automatic drive_frame(fft_frame_item item);
        int M = cfg.M;
        int P = cfg.P;
        int W = cfg.W_IN;
        logic [383:0] word;

        // Optional inter-frame idle gap
        if (item.inter_frame_gap > 0) begin
            vif.s_axis_tvalid <= 1'b0;
            vif.s_axis_tlast  <= 1'b0;
            repeat (item.inter_frame_gap) @(posedge vif.aclk);
        end

        cfg.stim_meta_q.push_back(item.stim_kind);

        if (item.inject_early_tlast || item.inject_missing_tlast)
            vif.allow_err_tlast = 1'b1;

        for (int b = 0; b < M; b++) begin
            if (item.partial_abort_rst && b == item.abort_beats) begin
                // Mid-frame synchronous reset pulse
                vif.s_axis_tvalid <= 1'b0;
                vif.s_axis_tlast  <= 1'b0;
                vif.aresetn       <= 1'b0;
                repeat (4) @(posedge vif.aclk);
                vif.aresetn       <= 1'b1;
                @(posedge vif.aclk);
                return;
            end

            if (item.mid_frame_bubbles && (b == 1 || (($urandom_range(0, 4)) == 0))) begin
                int idle_cyc = $urandom_range(1, 3);
                vif.s_axis_tvalid <= 1'b0;
                vif.s_axis_tlast  <= 1'b0;
                repeat (idle_cyc) @(posedge vif.aclk);
            end

            word = '0;
            for (int l = 0; l < P; l++) begin
                int idx = b * P + l;
                logic [23:0] r_bits = item.re[idx][23:0];
                logic [23:0] i_bits = item.im[idx][23:0];
                for (int k = 0; k < W; k++) begin
                    word[2*W*l + k]     = r_bits[k];
                    word[2*W*l + W + k] = i_bits[k];
                end
            end

            vif.s_axis_tdata  <= word;
            vif.s_axis_tuser  <= item.is_ifft;
            vif.s_axis_tvalid <= 1'b1;
            if (item.inject_early_tlast && b == item.early_tlast_beat)
                vif.s_axis_tlast <= 1'b1;
            else if (item.inject_missing_tlast && b == M - 1)
                vif.s_axis_tlast <= 1'b0;
            else
                vif.s_axis_tlast <= (b == M - 1);

            do @(posedge vif.aclk); while (!(vif.s_axis_tvalid && vif.s_axis_tready));
        end

        vif.s_axis_tvalid <= 1'b0;
        vif.s_axis_tlast  <= 1'b0;
        if (item.inject_early_tlast || item.inject_missing_tlast) begin
            @(posedge vif.aclk);
            vif.allow_err_tlast = 1'b0;
        end
    endtask
endclass

class axis_master_monitor extends uvm_monitor;
    `uvm_component_utils(axis_master_monitor)
    virtual axis_if vif;
    fft_cfg cfg;
    uvm_analysis_port #(fft_frame_item) item_ap;
    uvm_analysis_port #(bit)            reset_ap;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        item_ap  = new("item_ap", this);
        reset_ap = new("reset_ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual axis_if)::get(this, "", "vif", vif))
            `uvm_fatal("VIF", "axis_master_monitor: missing vif")
        if (!uvm_config_db#(fft_cfg)::get(this, "", "cfg", cfg))
            `uvm_fatal("CFG", "axis_master_monitor: missing cfg")
    endfunction

    task run_phase(uvm_phase phase);
        fft_frame_item cur;
        int     beat_idx     = 0;
        longint cyc          = 0;
        longint last_end_cyc = -1;
        bit     in_rst       = 1'b1;

        forever begin
            @(posedge vif.aclk);
            cyc++;
            if (vif.aresetn !== 1'b1) begin
                if (!in_rst) begin
                    cfg.stim_meta_q.delete();
                    reset_ap.write(1'b1);
                    in_rst = 1'b1;
                end
                cur          = null;
                beat_idx     = 0;
                last_end_cyc = -1;
                continue;
            end
            in_rst = 1'b0;

            if (beat_idx > 0 && cur != null && !vif.s_axis_tvalid)
                cur.mid_frame_bubbles = 1'b1;

            if (vif.s_axis_tvalid && vif.s_axis_tready) begin
                if (beat_idx == 0) begin
                    cur = fft_frame_item::type_id::create("mon_in");
                    cur.alloc(cfg.N, cfg.W_IN);
                    cur.is_ifft           = vif.s_axis_tuser;
                    cur.start_cycle       = cyc;
                    cur.mid_frame_bubbles = 1'b0;
                    cur.inter_frame_gap   = (last_end_cyc < 0) ? 0 : int'(cyc - last_end_cyc - 1);
                    if (cfg.stim_meta_q.size() > 0)
                        cur.stim_kind = cfg.stim_meta_q.pop_front();
                    else
                        cur.stim_kind = STIM_NOISE;
                end
                for (int l = 0; l < cfg.P; l++) begin
                    int idx = beat_idx * cfg.P + l;
                    longint r_val = 0;
                    longint i_val = 0;
                    for (int k = 0; k < cfg.W_IN; k++) begin
                        if (vif.s_axis_tdata[2*cfg.W_IN*l + k])
                            r_val |= (64'sd1 << k);
                        if (vif.s_axis_tdata[2*cfg.W_IN*l + cfg.W_IN + k])
                            i_val |= (64'sd1 << k);
                    end
                    if (r_val & (64'sd1 << (cfg.W_IN - 1)))
                        r_val |= (~64'sd0) << cfg.W_IN;
                    if (i_val & (64'sd1 << (cfg.W_IN - 1)))
                        i_val |= (~64'sd0) << cfg.W_IN;
                    cur.re[idx] = r_val;
                    cur.im[idx] = i_val;
                end

                if (beat_idx == cfg.M - 1) begin
                    last_end_cyc = cyc;
                    item_ap.write(cur);
                    cur      = null;
                    beat_idx = 0;
                end else begin
                    beat_idx++;
                end
            end
        end
    endtask
endclass

class axis_master_agent extends uvm_agent;
    `uvm_component_utils(axis_master_agent)
    uvm_sequencer #(fft_frame_item) sqr;
    axis_master_driver              drv;
    axis_master_monitor             mon;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        sqr = uvm_sequencer#(fft_frame_item)::type_id::create("sqr", this);
        drv = axis_master_driver::type_id::create("drv", this);
        mon = axis_master_monitor::type_id::create("mon", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        drv.seq_item_port.connect(sqr.seq_item_export);
    endfunction
endclass
