`timescale 1ns/1ps
module sweep_tb #(
    parameter int NL   = 7,
    parameter int PL   = 0,
    parameter int ARCH = 0,
    parameter int REO  = 1
);
    `include "fft_ssr_plan.vh"

    localparam int N   = 1 << NL;
    localparam int P   = 1 << PL;
    localparam int W   = 15 + NL;
    localparam int M   = N / P;
    localparam int PC  = (PL < 1) ? 1 : PL;
    localparam int CWC = NL - PC;

    bit clk = 0, rst = 1, sop = 0, fft_ifft = 0;
    always #5 clk = ~clk;

    logic [14*P-1:0] xr = 0, xi = 0;
    wire  [W*P-1:0]  yr, yi;
    wire             sop_ready, busy, first_out, last_out, valid_out, fft_ifft_out;

    fft_ssr_top #(
        .N_LOG2      (NL),
        .P_LOG2      (PL),
        .TW_ARCH     (ARCH),
        .OUT_REORDER (REO)
    ) dut (
        .clk          (clk),
        .ce           (1'b1),
        .rst          (rst),
        .sop          (sop),
        .fft_ifft     (fft_ifft),
        .x_re_flat    (xr),
        .x_im_flat    (xi),
        .sop_ready    (sop_ready),
        .busy         (busy),
        .first_out    (first_out),
        .last_out     (last_out),
        .valid_out    (valid_out),
        .fft_ifft_out (fft_ifft_out),
        .y_re_flat    (yr),
        .y_im_flat    (yi)
    );

    function integer decode_bin;
        input integer out_idx;
        integer cc, lc, q, kbit, res;
        begin
            if (REO != 0) begin
                decode_bin = out_idx;
            end else begin
                cc = (PL == 0) ? (out_idx >> 1) : (out_idx >> PL);
                lc = (PL == 0) ? (out_idx & 1)  : (out_idx & (P - 1));
                res = lc << CWC;
                for (q = 0; q < CWC; q = q + 1) begin
                    kbit = fp_cyclab(NL, PC, q);
                    if ((cc >> q) & 1)
                        res = res | (1 << kbit);
                end
                decode_bin = res;
            end
        end
    endfunction

    integer c, l, k, n = 0, t = 0, start_t, lat = -1;
    real phase, er, ei, exp_r, exp_i;
    integer fr, idx, k_bin;
    bit done_rx = 0;

    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        sop = 1;
        fft_ifft = 0;
        @(negedge clk);
        sop = 0;
        start_t = t + 1;

        // Frame 0: FFT (fft_ifft=0), impulse at n=13: 2047 - j*8192
        for (c = 0; c < M; c = c + 1) begin
            for (l = 0; l < P; l = l + 1) begin
                idx = c * P + l;
                xr[14*l +: 14] = (idx == 13) ? 14'sd2047  : 14'sd0;
                xi[14*l +: 14] = (idx == 13) ? -14'sd8192 : 14'sd0;
            end
            if (c == M - 1) begin
                if (!sop_ready) $fatal(1, "sop_ready=0 at end of frame 0");
                sop      = 1;
                fft_ifft = 1;
            end else begin
                sop      = 0;
            end
            @(negedge clk);
        end

        // Frame 1: IFFT (fft_ifft=1), back-to-back, impulse at n=19: -4096 + j*3000
        sop = 0;
        for (c = 0; c < M; c = c + 1) begin
            for (l = 0; l < P; l = l + 1) begin
                idx = c * P + l;
                xr[14*l +: 14] = (idx == 19) ? -14'sd4096 : 14'sd0;
                xi[14*l +: 14] = (idx == 19) ? 14'sd3000  : 14'sd0;
            end
            @(negedge clk);
        end

        xr = 0;
        xi = 0;
        fft_ifft = 0;

        // Wait until all 2*N outputs have arrived or timeout
        for (c = 0; c < dut.LATENCY + 2 * M + 20; c = c + 1) begin
            @(negedge clk);
            if (done_rx) break;
        end
        repeat (10) @(negedge clk);

        if (n != 2 * N || lat + 1 != dut.LATENCY)
            $fatal(1, "Incomplete output: n=%0d expected=%0d lat=%0d declared=%0d", n, 2*N, lat+1, dut.LATENCY);

        $display("PASS N=%0d P=%0d arch=%0d reo=%0d mixed_fft_ifft=1 measured=%0d declared=%0d",
                 N, P, ARCH, REO, lat, dut.LATENCY);
        $finish;
    end

    always @(posedge clk) begin
        t = t + 1;
        #1;
        if (!rst && valid_out) begin
            if (n == 0) lat = t - start_t;
            fr = n / N;
            idx = n % N;
            if (t - start_t != lat + n / P || first_out !== (idx == 0) || last_out !== (idx == N - P))
                $fatal(1, "Framing error at n=%0d t=%0d", n, t);
            if (fft_ifft_out !== (fr == 1))
                $fatal(1, "fft_ifft_out mismatch at n=%0d: got %b expected %b", n, fft_ifft_out, (fr == 1));

            for (k = 0; k < P; k = k + 1) begin
                k_bin = decode_bin(idx + k);
                if (fr == 0) begin
                    phase = -2.0 * 3.141592653589793 * 13 * k_bin / N;
                    exp_r = 2047.0 * $cos(phase) + 8192.0 * $sin(phase);
                    exp_i = 2047.0 * $sin(phase) - 8192.0 * $cos(phase);
                end else begin
                    phase =  2.0 * 3.141592653589793 * 19 * k_bin / N;
                    exp_r = -4096.0 * $cos(phase) - 3000.0 * $sin(phase);
                    exp_i = -4096.0 * $sin(phase) + 3000.0 * $cos(phase);
                end
                er = $signed(yr[k*W +: W]) - exp_r;
                ei = $signed(yi[k*W +: W]) - exp_i;
                if ((^yr === 1'bx) || (^yi === 1'bx) || er > 3.0 || er < -3.0 || ei > 3.0 || ei < -3.0)
                    $fatal(1, "fr=%0d bin=%0d (raw=%0d) err=(%f,%f)", fr, k_bin, idx+k, er, ei);
            end
            n = n + P;
            if (n == 2 * N) done_rx = 1;
        end
    end
endmodule
