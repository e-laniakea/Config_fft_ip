`timescale 1ns/1ps
// Compare every accepted output sample against a complex impulse transform.
// All handshakes are sampled before the rising edge's nonblocking updates.
module axis_buffer_tb #(
    parameter NL = 7, PL = 2, ARCH = 0, REO = 1, FB = 0
);
    `include "fft_ssr_plan.vh"
    localparam N = 1 << NL, P = 1 << PL, M = N/P;
    localparam WO = 15 + NL, PC = PL == 0 ? 1 : PL;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg [28*P-1:0] din;
    reg valid = 0, last = 0, dir = 0, sink_ready = 0;
    wire ready, fault, out_valid, out_last, out_dir;
    wire [2*WO*P-1:0] dout;
    fft_ssr_axis_top #(
        .N_LOG2(NL), .P_LOG2(PL), .TW_ARCH(ARCH), .OUT_REORDER(REO),
        .FRAME_BUFFER_EN(FB)
    ) dut (
        .clk(clk), .rst(rst), .s_axis_tdata(din), .s_axis_tvalid(valid),
        .s_axis_tlast(last), .s_axis_tuser(dir), .s_axis_tready(ready),
        .m_axis_tdata(dout), .m_axis_tvalid(out_valid), .m_axis_tlast(out_last),
        .m_axis_tuser(out_dir), .m_axis_tready(sink_ready), .frame_error(fault)
    );

    function automatic integer bin_at(input integer index);
        integer i;
        begin
            if (REO) bin_at = index;
            else begin
                bin_at = (index & ((1<<PC)-1)) << (NL-PC);
                for (i=0; i<NL-PC; i=i+1)
                    if (index[PC+i]) bin_at = bin_at | (1 << fp_cyclab(NL,PC,i));
            end
        end
    endfunction
    function automatic integer impulse(input integer frame);
        impulse = (frame == 0) ? N-1 : (frame*17+3) % N;
    endfunction

    integer cycle, sent, received, stalls, blocked, errors_seen, latency;
    bit input_held, output_held;
    reg [2*WO*P+1:0] saved;
    task automatic reset_dut;
        rst = 1;
        valid = 1;
        last = 0;
        repeat (3) begin
            @(posedge clk);
            if (ready !== 0) $fatal(1, "input accepted in reset");
            @(negedge clk);
            if (out_valid !== 0 || fault !== 0) $fatal(1, "stale valid or error after reset");
        end
        rst = 0;
        cycle = 0; sent = 0; received = 0; stalls = 0; blocked = 0;
        errors_seen = 0; input_held = 0; output_held = 0;
    endtask

    task automatic check_output;
        integer lane, frame, beat, bin;
        real angle, re, im, diff_re, diff_im;
        frame = received/M;
        beat = received%M;
        if (sent < (frame+1)*M || out_last !== (beat == M-1) ||
            out_dir !== frame[0] || (^dout === 1'bx))
            $fatal(1, "output framing/X frame=%0d beat=%0d",frame,beat);
        for (lane=0; lane<P; lane=lane+1) begin
            bin = bin_at(beat*P+lane);
            angle = (frame[0] ? 2.0 : -2.0) * 3.141592653589793 * impulse(frame) * bin / N;
            re = 2300+frame;
            im = -1700+frame;
            diff_re = $signed(dout[2*WO*lane +: WO]) - (re*$cos(angle)-im*$sin(angle));
            diff_im = $signed(dout[2*WO*lane+WO +: WO]) - (re*$sin(angle)+im*$cos(angle));
            if (diff_re > 3 || diff_re < -3 || diff_im > 3 || diff_im < -3)
                $fatal(1, "frame=%0d bin=%0d err=(%f,%f)",frame,bin,diff_re,diff_im);
        end
    endtask

    task automatic step(input bit send, take, corrupt);
        integer frame, beat, lane;
        bit expected_fault;
        if (!input_held) begin
            frame = sent / M;
            beat = sent % M;
            valid = send;
            last = (beat == M-1) ^ corrupt;
            // Only the first accepted beat carries the direction.
            dir = frame[0] ^ (beat != 0);
            din = 0;
            for (lane=0; lane<P; lane=lane+1)
                if (beat*P + lane == impulse(frame)) begin
                    din[28*lane +: 14] = 2300+frame;
                    din[28*lane+14 +: 14] = -1700+frame;
                end
        end
        sink_ready = take;
        @(posedge clk);
        if (output_held && (!out_valid || {out_dir,out_last,dout} !== saved))
            $fatal(1, "output changed during backpressure");
        if (out_valid && sink_ready) begin
            check_output();
            if (received == 0) latency = cycle;
            received = received + 1;
        end
        output_held = out_valid && !sink_ready;
        saved = {out_dir,out_last,dout};
        input_held = valid && !ready;
        if (output_held) stalls = stalls + 1;
        if (input_held && output_held) blocked = blocked + 1;
        expected_fault = valid && ready && (last != (sent%M == M-1));
        if (expected_fault) errors_seen = errors_seen + 1;
        if (valid && ready) sent = sent + 1;
        cycle = cycle + 1;
        @(negedge clk);
        if (fault !== expected_fault) $fatal(1, "TLAST diagnostic at beat %0d",sent);
    endtask

    integer measured, i;
    initial begin
        @(negedge clk);
        reset_dut();
        // From empty, sustain multiple frames without a bubble at bank wrap.
        while (received < 6*M) begin
            step(sent < 6*M,1,0);
            if (input_held && (FB || cycle != 2)) $fatal(1, "unexpected input bubble");
            if (received && cycle != latency+received) $fatal(1, "output bubble");
        end
        measured = latency;
        if (latency != dut.LATENCY || latency != dut.u_fft.LATENCY + (FB ? M+2 : 3))
            $fatal(1, "first handshake latency=%0d declared=%0d native=%0d",
                   latency,dut.LATENCY,dut.u_fft.LATENCY);

        reset_dut();
        // Stop after the first word of B. In buffered mode all of A must
        // drain independently, while streaming mode deliberately freezes.
        while (sent < M+1) step(1,1,0);
        repeat (measured+M+10) step(0,1,1);
        if (received != (FB ? M : 0)) $fatal(1, "partial-frame isolation received=%0d",received);
        while (received < 2*M) step(sent < 2*M,1,0);

        reset_dut();
        // Reset a held output and a partially written next frame together.
        while (sent < M) step(1,0,0);
        while (!output_held) step(0,0,0);
        step(1,0,0);
        reset_dut();
        // Exceed two banks of backlog, then add deterministic bubbles.
        // The early and missing TLAST flags must not reframe the transform.
        while (received < 16*M) begin
            i = cycle;
            step(sent < 16*M && (i%7 != 4), i > measured+4*M && i%11 < 7,
                 sent == 3 || sent == 3*M-1);
        end
        repeat (M+8) step(0,1,0);
        if (errors_seen != 2 || !blocked || received != 16*M || sent != received)
            $fatal(1, "diagnostic, backpressure or count check failed");
        $display("PASS AXIS N=%0d P=%0d arch=%0d reorder=%0d buffer=%0d native=%0d latency=%0d stalls=%0d blocked=%0d",
                 N,P,ARCH,REO,FB,dut.u_fft.LATENCY,measured,stalls,blocked);
        $finish;
    end

    initial begin
        repeat (200*M+20000) @(posedge clk);
        $fatal(1, "AXIS watchdog sent=%0d received=%0d",sent,received);
    end
endmodule
