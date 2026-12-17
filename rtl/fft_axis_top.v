`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_axis_top.v
// Purpose: Lean, standard AMBA AXI4-Stream FFT/IFFT IP top-level (P = 1,2,4,8).
//          - Fixed 8-bit byte-aligned TDATA per AMBA IHI 0051A.
//          - Zero combinational path between m_axis_tready, core_ce_q, and
//            s_axis_tready (2-entry input skid buffer + 16-deep FWFT output
//            elastic FIFO with registered prog_full_q -> core_ce_q).
//          - P = 1 uses dedicated high-efficiency Radix-2^2 SDF core.
//          - P = 2, 4, 8 uses mixed-radix continuous-flow SSR MDC core.
//          - Supports Unscaled (SCALING_MODE=0) and 1/N Block-Scaled (1).
// Compatible: Verilog-2001
// =============================================================================

module fft_axis_top #(
    parameter integer N_LOG2       = 11, // 7..11 (N = 128..2048)
    parameter integer P_LOG2       = 3,  // 0..3  (P = 1, 2, 4, 8)
    parameter integer W_IN         = 14, // 8..24 signed input I/Q width
    parameter integer W_FRAC       = 4,  // 0..6  inter-stage fractional guard bits
    parameter integer TW_W         = 18, // 8..25 (18 = single DSP48 B-port, 25 = high precision)
    parameter integer BAW          = 7,  // memories >= 2^BAW rows infer Block RAM
    parameter integer OUT_REORDER  = 1,  // 1: natural-order output, 0: native order
    parameter integer SCALING_MODE = 0   // 0: unscaled, 1: 1/N block-scaled
)(
    input  wire aclk,
    input  wire aresetn, // synchronous active-low reset

    input  wire [(((2*W_IN*(1<<P_LOG2)+7)/8)*8)-1:0] s_axis_tdata,
    input  wire                                      s_axis_tuser,  // 0 = FFT, 1 = IFFT (beat 0)
    input  wire                                      s_axis_tvalid,
    output wire                                      s_axis_tready,
    input  wire                                      s_axis_tlast,

    output wire [(((2*((SCALING_MODE!=0)?(W_IN+1):(W_IN+1+N_LOG2))*(1<<P_LOG2)+7)/8)*8)-1:0] m_axis_tdata,
    output wire                                                                              m_axis_tuser,
    output wire                                                                              m_axis_tvalid,
    input  wire                                                                              m_axis_tready,
    output wire                                                                              m_axis_tlast,

    output reg                                                                               err_tlast
);
    localparam integer P         = 1 << P_LOG2;
    localparam integer WO        = (SCALING_MODE != 0) ? (W_IN + 1) : (W_IN + 1 + N_LOG2);
    localparam integer CW_TOP    = N_LOG2 - P_LOG2;
    localparam integer S_RAW_W   = 2 * W_IN * P;
    localparam integer M_RAW_W   = 2 * WO * P;
    localparam integer M_TDATA_W = ((M_RAW_W + 7) / 8) * 8;
    localparam integer FW        = M_RAW_W + 2; // {dir, last, raw_data}

    // -------------------------------------------------------------------------
    // Elaboration-time parameter validation (simulation-only)
    // -------------------------------------------------------------------------
    // synthesis translate_off
    initial begin
        if (N_LOG2 < 7 || N_LOG2 > 11 || P_LOG2 < 0 || P_LOG2 > 3) begin
            $display("FATAL fft_axis_top: N_LOG2=%0d (7..11), P_LOG2=%0d (0..3)", N_LOG2, P_LOG2);
            $finish;
        end
        if (W_IN < 8 || W_IN > 24 || W_FRAC < 0 || W_FRAC > 6 || TW_W < 8 || TW_W > 25 || BAW < 1) begin
            $display("FATAL fft_axis_top: W_IN=%0d W_FRAC=%0d TW_W=%0d BAW=%0d out of range",
                     W_IN, W_FRAC, TW_W, BAW);
            $finish;
        end
        if ((OUT_REORDER != 0 && OUT_REORDER != 1) || (SCALING_MODE != 0 && SCALING_MODE != 1)) begin
            $display("FATAL fft_axis_top: OUT_REORDER=%0d SCALING_MODE=%0d must be 0 or 1",
                     OUT_REORDER, SCALING_MODE);
            $finish;
        end
    end
    // synthesis translate_on

    // -------------------------------------------------------------------------
    // Output Elastic FWFT FIFO (16-deep, prog_full >= 10)
    // Isolates m_axis_tready from core_ce_q and s_axis_tready.
    // -------------------------------------------------------------------------
    wire               core_valid_out, core_last_out, core_dir_out;
    wire [M_RAW_W-1:0] core_m_data;
    (* max_fanout = 128 *) reg core_ce_q;
    reg                prog_full_q;

    wire          fifo_wr  = core_ce_q && core_valid_out;
    wire [FW-1:0] fifo_din = {core_dir_out, core_last_out, core_m_data};

    reg [FW-1:0]      fifo_mem [0:15];
    reg [3:0]         wr_ptr, rd_ptr;
    reg [4:0]         fifo_cnt;
    reg               m_valid_q, m_last_q, m_user_q;
    reg [M_RAW_W-1:0] m_data_q;

    wire       fifo_empty    = (fifo_cnt == 5'd0);
    wire       out_pop       = !m_valid_q || m_axis_tready;
    wire       mem_pop       = out_pop && !fifo_empty;
    wire       mem_push      = fifo_wr && !(out_pop && fifo_empty);
    wire [4:0] fifo_cnt_next = fifo_cnt + (mem_push ? 5'd1 : 5'd0) - (mem_pop ? 5'd1 : 5'd0);

    always @(posedge aclk) begin
        if (mem_push)
            fifo_mem[wr_ptr] <= fifo_din;
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            wr_ptr      <= 4'd0;
            rd_ptr      <= 4'd0;
            fifo_cnt    <= 5'd0;
            prog_full_q <= 1'b0;
            m_valid_q   <= 1'b0;
            m_last_q    <= 1'b0;
            m_user_q    <= 1'b0;
        end else begin
            if (mem_push) wr_ptr <= wr_ptr + 1'b1;
            if (mem_pop)  rd_ptr <= rd_ptr + 1'b1;
            fifo_cnt    <= fifo_cnt_next;
            prog_full_q <= (fifo_cnt_next >= 5'd10);

            if (out_pop) begin
                if (!fifo_empty) begin
                    m_valid_q <= 1'b1;
                    m_user_q  <= fifo_mem[rd_ptr][FW-1];
                    m_last_q  <= fifo_mem[rd_ptr][FW-2];
                end else if (fifo_wr) begin
                    m_valid_q <= 1'b1;
                    m_user_q  <= core_dir_out;
                    m_last_q  <= core_last_out;
                end else begin
                    m_valid_q <= 1'b0;
                end
            end
        end
    end

    always @(posedge aclk) begin
        if (out_pop) begin
            if (!fifo_empty)
                m_data_q <= fifo_mem[rd_ptr][M_RAW_W-1:0];
            else if (fifo_wr)
                m_data_q <= core_m_data;
        end
    end

    assign m_axis_tvalid = m_valid_q;
    assign m_axis_tlast  = m_last_q;
    assign m_axis_tuser  = m_user_q;
    generate
        if (M_TDATA_W > M_RAW_W) begin : G_OUT_PAD
            assign m_axis_tdata = {{(M_TDATA_W - M_RAW_W){1'b0}}, m_data_q};
        end else begin : G_OUT_EXACT
            assign m_axis_tdata = m_data_q;
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Input Accepted-Beat Counter & TLAST Error Diagnostic
    // -------------------------------------------------------------------------
    wire               s_fire         = s_axis_tvalid && s_axis_tready;
    wire [S_RAW_W-1:0] s_raw_data     = s_axis_tdata[S_RAW_W-1:0];
    reg  [CW_TOP-1:0]  accepted_index;

    always @(posedge aclk) begin
        if (!aresetn) begin
            accepted_index <= {CW_TOP{1'b0}};
            err_tlast      <= 1'b0;
        end else begin
            err_tlast <= s_fire && (s_axis_tlast != (&accepted_index));
            if (s_fire)
                accepted_index <= accepted_index + 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // 2-Entry Input Skid Buffer (registered s_axis_tready & core_ce_q)
    // -------------------------------------------------------------------------
    wire               core_sop, core_sop_ready, core_dir, core_in_valid;
    wire [S_RAW_W-1:0] core_data;
    wire               core_ce_next;

    reg                b0_v, b1_v;
    reg                b0_u, b1_u;
    reg  [S_RAW_W-1:0] b0_d, b1_d;
    reg                s_ready_q;
    wire               b0_take;
    wire               b1_next_v = b1_v ? !b0_take : (b0_v && !b0_take && s_fire);

    assign s_axis_tready = s_ready_q;
    assign core_data     = b0_d;
    assign core_in_valid = b0_v;

    always @(posedge aclk) begin
        if (!aresetn) begin
            core_ce_q <= 1'b0;
            s_ready_q <= 1'b0;
            b0_v      <= 1'b0;
            b1_v      <= 1'b0;
            b0_u      <= 1'b0;
            b1_u      <= 1'b0;
        end else begin
            core_ce_q <= core_ce_next;
            s_ready_q <= !b1_next_v;

            if (b0_take) begin
                if (b1_v) begin
                    b0_v <= 1'b1;
                    b0_u <= b1_u;
                    b1_v <= 1'b0;
                end else if (s_fire) begin
                    b0_v <= 1'b1;
                    b0_u <= s_axis_tuser;
                end else begin
                    b0_v <= 1'b0;
                end
            end else if (s_fire) begin
                if (!b0_v) begin
                    b0_v <= 1'b1;
                    b0_u <= s_axis_tuser;
                end else begin
                    b1_v <= 1'b1;
                    b1_u <= s_axis_tuser;
                end
            end
        end
    end

    always @(posedge aclk) begin
        if (b0_take) begin
            if (b1_v)        b0_d <= b1_d;
            else if (s_fire) b0_d <= s_raw_data;
        end else if (s_fire) begin
            if (!b0_v)       b0_d <= s_raw_data;
            else             b1_d <= s_raw_data;
        end
    end

    // -------------------------------------------------------------------------
    // Core Handshake & Instantiation: P=1 -> R2^2 SDF, P=2/4/8 -> Mixed-Radix SSR
    // -------------------------------------------------------------------------
    generate
        if (P_LOG2 == 0) begin : G_CORE_P1
            reg  [CW_TOP-1:0] beat;
            wire [CW_TOP-1:0] next_beat     = b0_take ? (beat + 1'b1) : beat;
            wire              next_in_frame = (next_beat != {CW_TOP{1'b0}});
            wire              next_b0_v     = b0_take ? (b1_v || s_fire) : (b0_v || s_fire);

            assign core_ce_next   = !prog_full_q && (!next_in_frame || next_b0_v);
            assign b0_take        = core_ce_q && b0_v;
            assign core_dir       = b0_u;
            assign core_sop       = 1'b0;
            assign core_sop_ready = 1'b1;

            always @(posedge aclk) begin
                if (!aresetn)     beat <= {CW_TOP{1'b0}};
                else if (b0_take) beat <= beat + 1'b1;
            end

            wire signed [W_IN-1:0] p1_x_re = core_data[W_IN-1:0];
            wire signed [W_IN-1:0] p1_x_im = core_data[2*W_IN-1:W_IN];
            wire signed [WO-1:0]   p1_y_re, p1_y_im;

            fft_r22sdf_core #(
                .NL           (N_LOG2),
                .W_IN         (W_IN),
                .W_FRAC       (W_FRAC),
                .TW_W         (TW_W),
                .BAW          (BAW),
                .OUT_REORDER  (OUT_REORDER),
                .SCALING_MODE (SCALING_MODE)
            ) u_sdf (
                .clk       (aclk),
                .ce        (core_ce_q),
                .aresetn   (aresetn),
                .in_valid  (core_in_valid),
                .in_dir    (core_dir),
                .in_re     (p1_x_re),
                .in_im     (p1_x_im),
                .out_valid (core_valid_out),
                .out_first (),
                .out_last  (core_last_out),
                .out_dir   (core_dir_out),
                .out_re    (p1_y_re),
                .out_im    (p1_y_im)
            );
            assign core_m_data = {p1_y_im, p1_y_re};
        end else begin : G_CORE_SSR
            reg              active;
            reg [CW_TOP-1:0] beat;
            wire             next_frame_avail = b1_v || s_fire;
            wire             last_beat_take   = active && b0_v && (&beat);
            wire             next_active      = core_ce_q
                                              ? (core_sop ? 1'b1 : (last_beat_take ? 1'b0 : active))
                                              : active;
            wire             next_b0_v        = b0_take ? (b1_v || s_fire) : (b0_v || s_fire);

            assign core_ce_next = !prog_full_q && (!next_active || next_b0_v);
            assign b0_take      = core_ce_q && active && b0_v;
            assign core_sop     = core_ce_q && core_sop_ready
                                && ((!active && b0_v) || (last_beat_take && next_frame_avail));
            assign core_dir     = active ? (b1_v ? b1_u : s_axis_tuser) : b0_u;

            always @(posedge aclk) begin
                if (!aresetn) begin
                    active <= 1'b0;
                    beat   <= {CW_TOP{1'b0}};
                end else if (core_ce_q) begin
                    if (b0_take) beat <= beat + 1'b1;
                    if (core_sop) active <= 1'b1;
                    else if (last_beat_take) active <= 1'b0;
                end
            end

            wire [W_IN*P-1:0] buf_re, buf_im;
            wire [WO*P-1:0]   core_y_re, core_y_im;

            genvar l;
            for (l = 0; l < P; l = l + 1) begin : G_LANES
                assign buf_re[W_IN*l +: W_IN]         = core_data[2*W_IN*l +: W_IN];
                assign buf_im[W_IN*l +: W_IN]         = core_data[2*W_IN*l + W_IN +: W_IN];
                assign core_m_data[2*WO*l +: WO]      = core_y_re[WO*l +: WO];
                assign core_m_data[2*WO*l + WO +: WO] = core_y_im[WO*l +: WO];
            end

            fft_ssr_core #(
                .NL           (N_LOG2),
                .PL           (P_LOG2),
                .W_IN         (W_IN),
                .W_FRAC       (W_FRAC),
                .TW_W         (TW_W),
                .BAW          (BAW),
                .OUT_REORDER  (OUT_REORDER),
                .SCALING_MODE (SCALING_MODE)
            ) u_ssr (
                .clk          (aclk),
                .ce           (core_ce_q),
                .aresetn      (aresetn),
                .sop          (core_sop),
                .fft_ifft     (core_dir),
                .x_re_flat    (buf_re),
                .x_im_flat    (buf_im),
                .first_out    (),
                .last_out     (core_last_out),
                .valid_out    (core_valid_out),
                .sop_ready    (core_sop_ready),
                .fft_ifft_out (core_dir_out),
                .y_re_flat    (core_y_re),
                .y_im_flat    (core_y_im)
            );
        end
    endgenerate

endmodule
`default_nettype wire
