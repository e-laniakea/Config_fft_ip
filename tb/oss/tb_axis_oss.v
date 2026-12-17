`timescale 1ns / 1ps
// =============================================================================
// File   : tb_axis_oss.v
// Purpose: Zero-license pure Verilog-2001 self-checking AXI4-Stream testbench
//          for Config_fft_ip v2 (compatible with Icarus Verilog, Verilator,
//          Vivado xsim, and ModelSim without any UVM license).
//
// Features verified:
//   - Multi-frame FFT / IFFT streaming (+DIR_MASK bitmask per frame)
//   - Optional AXI4-Stream backpressure, input bubbles, and inter-frame gaps
//     (+STRESS=1) with strict AXI TVALID/TDATA/TLAST/TUSER stability checks
//   - Byte-aligned upper pad-bit zero assertions on m_axis_tdata
//   - Exact empty-pipeline latency measurement (first input -> first output)
//   - Optional early/missing s_axis_tlast fault injection (+FAULT_TEST=1)
//     verifying exact err_tlast pulse count and mid-frame aresetn recovery
// =============================================================================

module tb_axis_oss;
    parameter integer N_LOG2       = 7;
    parameter integer P_LOG2       = 0;
    parameter integer W_IN         = 14;
    parameter integer W_FRAC       = 4;
    parameter integer TW_W         = 18;
    parameter integer BAW          = 7;
    parameter integer OUT_REORDER  = 1;
    parameter integer SCALING_MODE = 0;

    localparam integer N         = 1 << N_LOG2;
    localparam integer P         = 1 << P_LOG2;
    localparam integer BEATS     = N / P;
    localparam integer WO        = (SCALING_MODE != 0) ? (W_IN + 1) : (W_IN + 1 + N_LOG2);
    localparam integer S_RAW_W   = 2 * W_IN * P;
    localparam integer M_RAW_W   = 2 * WO * P;
    localparam integer S_TDATA_W = ((S_RAW_W + 7) / 8) * 8;
    localparam integer M_TDATA_W = ((M_RAW_W + 7) / 8) * 8;

    reg                  aclk;
    reg                  aresetn;
    reg  [S_TDATA_W-1:0] s_axis_tdata;
    reg                  s_axis_tuser;
    reg                  s_axis_tvalid;
    wire                 s_axis_tready;
    reg                  s_axis_tlast;

    wire [M_TDATA_W-1:0] m_axis_tdata;
    wire                 m_axis_tuser;
    wire                 m_axis_tvalid;
    reg                  m_axis_tready;
    wire                 m_axis_tlast;
    wire                 err_tlast;

    fft_axis_top #(
        .N_LOG2       (N_LOG2),
        .P_LOG2       (P_LOG2),
        .W_IN         (W_IN),
        .W_FRAC       (W_FRAC),
        .TW_W         (TW_W),
        .BAW          (BAW),
        .OUT_REORDER  (OUT_REORDER),
        .SCALING_MODE (SCALING_MODE)
    ) dut (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tuser  (s_axis_tuser),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tready (s_axis_tready),
        .s_axis_tlast  (s_axis_tlast),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tuser  (m_axis_tuser),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),
        .err_tlast     (err_tlast)
    );

    initial aclk = 1'b0;
    always #5 aclk = ~aclk;

    // -------------------------------------------------------------------------
    // Cycle counter & AXI4-Stream protocol / pad-bit assertions
    // -------------------------------------------------------------------------
    integer cyc;
    integer err_cnt;
    integer err_tlast_cnt;
    reg     in_rst_prev;
    reg                  prev_mv;
    reg [M_TDATA_W-1:0]  prev_md;
    reg                  prev_ml;
    reg                  prev_mu;
    reg                  prev_mr;
    reg                  expect_zero_err;

    initial begin
        cyc             = 0;
        err_cnt         = 0;
        err_tlast_cnt   = 0;
        in_rst_prev     = 1'b1;
        prev_mv         = 1'b0;
        prev_md         = {M_TDATA_W{1'b0}};
        prev_ml         = 1'b0;
        prev_mu         = 1'b0;
        prev_mr         = 1'b0;
        expect_zero_err = 1'b1;
    end

    always @(posedge aclk) begin
        cyc <= cyc + 1;
        if (!aresetn) begin
            in_rst_prev <= 1'b1;
            prev_mv     <= 1'b0;
        end else begin
            if (in_rst_prev) begin
                // On the first edge coming out of synchronous reset, outputs are cleared
                if (s_axis_tready !== 1'b0) begin
                    $display("ERROR [RST] cyc=%0d: s_axis_tready=%b after reset", cyc, s_axis_tready);
                    err_cnt = err_cnt + 1;
                end
                if (m_axis_tvalid !== 1'b0) begin
                    $display("ERROR [RST] cyc=%0d: m_axis_tvalid=%b after reset", cyc, m_axis_tvalid);
                    err_cnt = err_cnt + 1;
                end
            end
            in_rst_prev <= 1'b0;

            if (err_tlast) begin
                err_tlast_cnt = err_tlast_cnt + 1;
                if (expect_zero_err) begin
                    $display("ERROR [TLAST] cyc=%0d: unexpected err_tlast pulse", cyc);
                    err_cnt = err_cnt + 1;
                end
            end

            // AXI stability under backpressure
            if (prev_mv && !prev_mr) begin
                if (!m_axis_tvalid || (m_axis_tdata !== prev_md) ||
                    (m_axis_tlast !== prev_ml) || (m_axis_tuser !== prev_mu)) begin
                    $display("ERROR [AXIS_STAB] cyc=%0d: master signals changed while stalled", cyc);
                    err_cnt = err_cnt + 1;
                end
            end

            // Byte-alignment upper pad zero check & X-check when valid
            if (m_axis_tvalid) begin
                if ((^m_axis_tdata === 1'bx) || (^m_axis_tlast === 1'bx) || (^m_axis_tuser === 1'bx)) begin
                    $display("ERROR [X_OUT] cyc=%0d: X/Z on valid master output", cyc);
                    err_cnt = err_cnt + 1;
                end
                if (M_TDATA_W > M_RAW_W) begin
                    if (m_axis_tdata[M_TDATA_W-1:M_RAW_W] !== {(M_TDATA_W-M_RAW_W){1'b0}}) begin
                        $display("ERROR [PAD_ZERO] cyc=%0d: non-zero upper byte padding %h",
                                 cyc, m_axis_tdata[M_TDATA_W-1:M_RAW_W]);
                        err_cnt = err_cnt + 1;
                    end
                end
            end

            prev_mv <= m_axis_tvalid;
            prev_md <= m_axis_tdata;
            prev_ml <= m_axis_tlast;
            prev_mu <= m_axis_tuser;
            prev_mr <= m_axis_tready;
        end
    end

    // -------------------------------------------------------------------------
    // LFSR for deterministic stress (bubbles + backpressure)
    // -------------------------------------------------------------------------
    reg [31:0] lfsr;
    function [31:0] next_lfsr;
        input [31:0] s;
        begin
            next_lfsr = {s[30:0], s[31] ^ s[21] ^ s[1] ^ s[0]};
        end
    endfunction

    // -------------------------------------------------------------------------
    // Stimulus arrays & output capture
    // -------------------------------------------------------------------------
    localparam integer MAX_FRAMES = 8;
    reg signed [31:0] in_re_mem [0:MAX_FRAMES*N-1];
    reg signed [31:0] in_im_mem [0:MAX_FRAMES*N-1];

    integer n_frames;
    integer dir_mask;
    integer stress;
    integer fault_test;
    integer f_in, f_out, f_lat, rc;
    integer idx, fr, bt, ln, r_tmp, i_tmp;
    integer first_in_cyc, first_out_cyc;
    integer out_frames_done, out_beat_idx;
    integer exp_out_frames;
    reg     capture_en;
    reg [MAX_FRAMES-1:0] exp_dir_vec;

    reg [8*256-1:0] in_file_path;
    reg [8*256-1:0] out_file_path;
    reg [8*256-1:0] lat_file_path;

    // Backpressure driver
    always @(negedge aclk) begin
        if (!aresetn) begin
            m_axis_tready <= 1'b0;
        end else if (stress == 0) begin
            m_axis_tready <= 1'b1;
        end else begin
            lfsr = next_lfsr(lfsr);
            // ~70% ready, with bursts of stalls around frame boundaries
            m_axis_tready <= (lfsr[2:0] >= 3'd2);
        end
    end

    // Output capture & per-frame TLAST/TUSER check
    reg signed [WO-1:0] cap_re, cap_im;
    integer c_lane;
    always @(posedge aclk) begin
        if (aresetn && capture_en && m_axis_tvalid && m_axis_tready) begin
            if (first_out_cyc < 0) first_out_cyc = cyc;

            // Check TLAST exact beat
            if (m_axis_tlast !== (out_beat_idx == BEATS - 1)) begin
                $display("ERROR [M_TLAST] frame=%0d beat=%0d/%0d: m_axis_tlast=%b",
                         out_frames_done, out_beat_idx, BEATS, m_axis_tlast);
                err_cnt = err_cnt + 1;
            end

            // Check TUSER matches expected frame direction
            if (out_frames_done < MAX_FRAMES) begin
                if (m_axis_tuser !== exp_dir_vec[out_frames_done]) begin
                    $display("ERROR [M_TUSER] frame=%0d beat=%0d: got=%b exp=%b",
                             out_frames_done, out_beat_idx, m_axis_tuser, exp_dir_vec[out_frames_done]);
                    err_cnt = err_cnt + 1;
                end
            end

            if (f_out != 0) begin
                for (c_lane = 0; c_lane < P; c_lane = c_lane + 1) begin
                    cap_re = m_axis_tdata[2*WO*c_lane +: WO];
                    cap_im = m_axis_tdata[2*WO*c_lane + WO +: WO];
                    $fdisplay(f_out, "%0d %0d", $signed(cap_re), $signed(cap_im));
                end
            end

            if (out_beat_idx == BEATS - 1) begin
                out_beat_idx    = 0;
                out_frames_done = out_frames_done + 1;
            end else begin
                out_beat_idx = out_beat_idx + 1;
            end
        end
    end

    // Helper task: drive one frame from in_re_mem/in_im_mem starting at frame_idx
    task drive_frame;
        input integer frame_idx;
        input         dir_bit;
        input         inject_faults;
        integer b, l, samp, gap;
        reg [S_TDATA_W-1:0] word;
        reg                 tlast_v;
        reg                 accepted;
        begin
            for (b = 0; b < BEATS; b = b + 1) begin
                // Optional mid-frame input bubbles when stress=1
                if (stress != 0) begin
                    lfsr = next_lfsr(lfsr);
                    if (lfsr[3:0] < 4'd3) begin
                        s_axis_tvalid = 1'b0;
                        s_axis_tlast  = 1'b0;
                        @(negedge aclk);
                    end
                end

                word = {S_TDATA_W{1'b0}};
                for (l = 0; l < P; l = l + 1) begin
                    samp = frame_idx * N + b * P + l;
                    word[2*W_IN*l +: W_IN]        = in_re_mem[samp][W_IN-1:0];
                    word[2*W_IN*l + W_IN +: W_IN] = in_im_mem[samp][W_IN-1:0];
                end

                tlast_v = (b == BEATS - 1);
                if (inject_faults) begin
                    if (b == (BEATS / 2)) tlast_v = 1'b1; // early TLAST
                    if (b == (BEATS - 1)) tlast_v = 1'b0; // missing TLAST
                end

                s_axis_tdata  = word;
                s_axis_tuser  = dir_bit;
                s_axis_tlast  = tlast_v;
                s_axis_tvalid = 1'b1;

                accepted = 1'b0;
                while (!accepted) begin
                    @(posedge aclk);
                    if (s_axis_tvalid && s_axis_tready) begin
                        if (first_in_cyc < 0) first_in_cyc = cyc;
                        accepted = 1'b1;
                    end
                    @(negedge aclk);
                end
            end

            // Inter-frame gap under stress mode
            if (stress != 0) begin
                gap = (frame_idx % 3 == 0) ? 0 : ((frame_idx % 3 == 1) ? 1 : 5);
                if (gap > 0) begin
                    s_axis_tvalid = 1'b0;
                    s_axis_tlast  = 1'b0;
                    repeat (gap) @(negedge aclk);
                end
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Main simulation sequence
    // -------------------------------------------------------------------------
    integer wait_lim, fault_pre_err, post_rst_out_before;
    initial begin
        n_frames   = 6;
        dir_mask   = 32'h0000_0014; // frames 2 & 4 are IFFT, others FFT
        stress     = 0;
        fault_test = 0;
        lfsr       = 32'hACE1_2026;
        in_file_path  = "input.txt";
        out_file_path = "output.txt";
        lat_file_path = "";

        if ($value$plusargs("N_FRAMES=%d", n_frames)) begin end
        if ($value$plusargs("DIR_MASK=%h", dir_mask)) begin end
        if ($value$plusargs("STRESS=%d", stress)) begin end
        if ($value$plusargs("FAULT_TEST=%d", fault_test)) begin end
        if ($value$plusargs("IN_FILE=%s", in_file_path)) begin end
        if ($value$plusargs("OUT_FILE=%s", out_file_path)) begin end
        if ($value$plusargs("LAT_FILE=%s", lat_file_path)) begin end

        if (n_frames > MAX_FRAMES) begin
            $display("FATAL: N_FRAMES=%0d > MAX_FRAMES=%0d", n_frames, MAX_FRAMES);
            $finish;
        end

        f_in = $fopen(in_file_path, "r");
        if (f_in == 0) begin
            $display("FATAL: cannot open IN_FILE=%0s", in_file_path);
            $finish;
        end
        for (idx = 0; idx < n_frames * N; idx = idx + 1) begin
            rc = $fscanf(f_in, "%d %d", r_tmp, i_tmp);
            if (rc != 2) begin
                $display("FATAL: EOF reading sample %0d from %0s", idx, in_file_path);
                $finish;
            end
            in_re_mem[idx] = r_tmp;
            in_im_mem[idx] = i_tmp;
        end
        $fclose(f_in);

        f_out = $fopen(out_file_path, "w");
        if (f_out == 0) begin
            $display("FATAL: cannot open OUT_FILE=%0s", out_file_path);
            $finish;
        end

        exp_dir_vec = dir_mask[MAX_FRAMES-1:0];

        // Phase 0: Synchronous active-low reset
        aresetn         = 1'b0;
        s_axis_tdata    = {S_TDATA_W{1'b0}};
        s_axis_tuser    = 1'b0;
        s_axis_tvalid   = 1'b0;
        s_axis_tlast    = 1'b0;
        m_axis_tready   = 1'b0;
        capture_en      = 1'b1;
        first_in_cyc    = -1;
        first_out_cyc   = -1;
        out_frames_done = 0;
        out_beat_idx    = 0;
        exp_out_frames  = n_frames;

        repeat (5) @(negedge aclk);
        aresetn = 1'b1;
        @(negedge aclk);

        // Phase 1: Drive all N_FRAMES frames
        for (fr = 0; fr < n_frames; fr = fr + 1) begin
            drive_frame(fr, exp_dir_vec[fr], 1'b0);
        end
        s_axis_tvalid = 1'b0;
        s_axis_tlast  = 1'b0;

        wait_lim = cyc + (n_frames + 8) * (BEATS * 6 + 4096);
        while (out_frames_done < exp_out_frames) begin
            @(negedge aclk);
            if (cyc > wait_lim) begin
                $display("ERROR [TIMEOUT] got %0d/%0d frames", out_frames_done, exp_out_frames);
                err_cnt = err_cnt + 1;
                out_frames_done = exp_out_frames;
            end
        end
        $fclose(f_out);
        f_out = 0;

        if (lat_file_path != "") begin
            f_lat = $fopen(lat_file_path, "w");
            if (f_lat != 0) begin
                $fdisplay(f_lat, "%0d", first_out_cyc - first_in_cyc);
                $fclose(f_lat);
            end
        end

        // Phase 2 (optional): Early/missing TLAST fault injection + mid-frame reset recovery
        if (fault_test != 0) begin
            repeat (4) @(negedge aclk);
            expect_zero_err = 1'b0;
            fault_pre_err   = err_tlast_cnt;
            exp_dir_vec[0]  = 1'b0;
            out_frames_done = 0;
            out_beat_idx    = 0;

            // Inject 1 frame with early + missing TLAST -> expect exactly 2 err_tlast pulses
            drive_frame(0, 1'b0, 1'b1);
            s_axis_tvalid = 1'b0;
            s_axis_tlast  = 1'b0;

            wait_lim = cyc + BEATS * 8 + 4096;
            while (out_frames_done < 1) begin
                @(negedge aclk);
                if (cyc > wait_lim) begin
                    $display("ERROR [FAULT_TIMEOUT] faulty-TLAST frame did not emerge");
                    err_cnt = err_cnt + 1;
                    out_frames_done = 1;
                end
            end
            if ((err_tlast_cnt - fault_pre_err) != 2) begin
                $display("ERROR [FAULT_CNT] expected 2 err_tlast pulses, got %0d",
                         err_tlast_cnt - fault_pre_err);
                err_cnt = err_cnt + 1;
            end

            // Phase 2B: Mid-frame synchronous reset recovery
            expect_zero_err = 1'b1;
            capture_en      = 1'b0;
            for (bt = 0; bt < (BEATS / 2); bt = bt + 1) begin
                s_axis_tdata  = {S_TDATA_W{1'b0}};
                s_axis_tuser  = 1'b0;
                s_axis_tlast  = 1'b0;
                s_axis_tvalid = 1'b1;
                @(posedge aclk);
                while (!s_axis_tready) @(posedge aclk);
                @(negedge aclk);
            end
            // Assert synchronous active-low reset mid-frame
            aresetn       = 1'b0;
            s_axis_tvalid = 1'b0;
            repeat (4) @(negedge aclk);
            aresetn         = 1'b1;
            out_frames_done = 0;
            out_beat_idx    = 0;
            exp_dir_vec[0]  = 1'b1; // verify IFFT cleanly emerges after reset
            capture_en      = 1'b1;
            @(negedge aclk);

            drive_frame(1, 1'b1, 1'b0);
            s_axis_tvalid = 1'b0;
            s_axis_tlast  = 1'b0;
            post_rst_out_before = cyc;
            wait_lim = cyc + BEATS * 8 + 4096;
            while (out_frames_done < 1) begin
                @(negedge aclk);
                if (cyc > wait_lim) begin
                    $display("ERROR [RST_REC_TIMEOUT] post-reset frame did not emerge");
                    err_cnt = err_cnt + 1;
                    out_frames_done = 1;
                end
            end
        end

        if (err_cnt == 0) begin
            $display("OSS_TB_PASS N=%0d P=%0d W=%0d TW=%0d SCL=%0d REO=%0d STRESS=%0d FAULT=%0d LAT=%0d",
                     N, P, W_IN, TW_W, SCALING_MODE, OUT_REORDER, stress, fault_test,
                     first_out_cyc - first_in_cyc);
        end else begin
            $display("OSS_TB_FAIL errors=%0d", err_cnt);
        end
        $finish;
    end
endmodule
