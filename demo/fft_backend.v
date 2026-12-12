`timescale 1ns/1ps
// Single-frame capture for fft_ssr_axis_top. Host addresses are byte offsets.
// 0000 W control START[0] IFFT[1] STALLS[2] or RESET[7]. R status and counts.
// 0004 R {total cycles, first input to first output handshake interval}
// 0008 R {cycles of output backpressure, cycles of intentional input gaps}
// 1000+4*n W {4'b0, im14, re14} in order, 2000+8*n R re22, +4 R im22.
module fft_backend(
    input wire clk, rst_n, req, wr,
    input wire [15:0] addr,
    input wire [31:0] wdata,
    output reg done,
    output reg [31:0] rdata,
    output reg error,
    output wire [3:0] led
);
    reg busy, complete, fault, timeout, inverse, stress, gap;
    reg [7:0] loaded, sent, received;
    reg [15:0] cycles, latency, gaps, blocked;
    (* ram_style="distributed" *) reg [27:0] samples [0:127];
    (* ram_style="distributed" *) reg [43:0] results [0:127];

    wire aligned = (addr[1:0] == 2'b00);
    wire load_cmd = req && wr && aligned && (addr[15:9] == 7'h08)
                  && !busy && (loaded == {1'b0,addr[8:2]});
    wire reset_cmd = req && wr && (addr == 0) && (wdata == 32'h80);
    wire start_cmd = req && wr && (addr == 0) && (wdata[31:3] == 0)
                  && wdata[0] && !busy && loaded == 128;
    wire [27:0] s_data = samples[sent[6:0]];
    wire s_ready, m_valid, m_last, m_user, frame_error;
    wire [43:0] m_data;
    wire s_valid = busy && !sent[7] && !gap;
    wire m_ready = busy && (!stress || cycles[1:0] != 2'b11);
    wire s_fire = s_valid && s_ready;
    wire m_fire = m_valid && m_ready;
    wire [43:0] result = results[addr[9:3]];
    assign led = {fault | timeout, inverse, complete, busy};

    fft_ssr_axis_top #(
        .N_LOG2(7), .P_LOG2(0), .W_IN(14), .TW_ARCH(0),
        .OUT_REORDER(1), .FRAME_BUFFER_EN(0)
    ) dut (
        .clk(clk), .rst(!rst_n || !busy),
        .s_axis_tdata(s_data), .s_axis_tuser(inverse),
        .s_axis_tvalid(s_valid), .s_axis_tready(s_ready), .s_axis_tlast(sent == 127),
        .m_axis_tdata(m_data), .m_axis_tuser(m_user), .m_axis_tvalid(m_valid),
        .m_axis_tready(m_ready), .m_axis_tlast(m_last), .frame_error(frame_error)
    );

    always @(posedge clk) begin
        if (load_cmd) samples[addr[8:2]] <= wdata[27:0];
        if (m_fire) results[received[6:0]] <= m_data;
    end

    always @(posedge clk) begin
        done <= req;
        rdata <= 0;
        error <= 0;
        if (!rst_n || reset_cmd) begin
            done <= rst_n && reset_cmd;
            busy <= 0;
            complete <= 0;
            fault <= 0;
            timeout <= 0;
            inverse <= 0;
            stress <= 0;
            gap <= 0;
            loaded <= 0;
            sent <= 0;
            received <= 0;
            cycles <= 0;
            latency <= 0;
            gaps <= 0;
            blocked <= 0;
        end else begin
            if (busy) begin
                cycles <= cycles + 1'b1;
                // Insert a gap only after an accepted beat so TVALID is held
                // when the core is not ready. Issue 31 single-cycle gaps.
                gap <= stress && s_fire && (&sent[1:0]) && sent != 127;
                if (s_fire) sent <= sent + 1'b1;
                if (gap) gaps <= gaps + 1'b1;
                if (m_valid && !m_ready) blocked <= blocked + 1'b1;
                if (frame_error) fault <= 1'b1;
                if (m_fire) begin
                    if (received == 0) latency <= cycles;
                    if ((m_last != (received == 127)) || (m_user != inverse) ||
                        (sent != 128)) fault <= 1'b1;
                    received <= received + 1'b1;
                    if (received == 127) begin
                        busy <= 0;
                        complete <= 1;
                    end
                end
                if (cycles == 16'd8190) begin
                    busy <= 0;
                    complete <= 0;
                    timeout <= 1;
                end
            end
            if (req) begin
                if (load_cmd) begin
                    loaded <= loaded + 1'b1;
                    complete <= 0;
                end else if (start_cmd) begin
                    busy <= 1;
                    complete <= 0;
                    fault <= 0;
                    timeout <= 0;
                    inverse <= wdata[1];
                    stress <= wdata[2];
                    gap <= 0;
                    loaded <= 0;
                    sent <= 0;
                    received <= 0;
                    cycles <= 0;
                    latency <= 0;
                    gaps <= 0;
                    blocked <= 0;
                end else if (wr || !aligned) begin
                    error <= 1;
                end else if (addr == 0) begin
                    rdata <= {received, sent, loaded, 2'b00, stress, inverse,
                              timeout, fault, complete, busy};
                end else if (addr == 4) begin
                    rdata <= {cycles, latency};
                end else if (addr == 8) begin
                    rdata <= {blocked, gaps};
                end else if (addr[15:10] == 6'h08 && complete) begin
                    rdata <= addr[2] ? {{10{result[43]}},result[43:22]}
                                     : {{10{result[21]}},result[21:0]};
                end else begin
                    error <= 1;
                end
            end
        end
    end
endmodule
