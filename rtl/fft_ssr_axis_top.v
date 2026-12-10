`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_axis_top
// Purpose: Standard AXI4-Stream wrapper around fft_ssr_top.
//          Supports:
//            - Arbitrary upstream gaps and mid-frame tvalid bubbles (via core ce)
//            - Arbitrary downstream tready backpressure (1-beat output holding reg)
//            - Zero-bubble back-to-back mixed FFT/IFFT frames via s_axis_tuser
//              (0 = FFT, 1 = IFFT) tagged through to m_axis_tuser
//            - Optional natural-order output reorder (OUT_REORDER = 1/0)
//
// Port packing (identical for P = 1, 2, 4, 8):
//   s_axis_tdata[(2*W_IN*l) +: W_IN]        = x_re[lane l]
//   s_axis_tdata[(2*W_IN*l + W_IN) +: W_IN] = x_im[lane l]
//   m_axis_tdata[(2*WO*l) +: WO]            = y_re[lane l]
//   m_axis_tdata[(2*WO*l + WO) +: WO]       = y_im[lane l]
//
// Compatible: Verilog-2001, Vivado 2018.3+ / ModelSim / Icarus Verilog -g2005
// =============================================================================
module fft_ssr_axis_top #(
    parameter N_LOG2      = 11,   // 7..11
    parameter P_LOG2      = 3,    // 0..3
    parameter W_IN        = 14,   // input I/Q width (8..24)
    parameter ITER        = 22,   // CORDIC micro-rotations (8..24)
    parameter W_FRAC      = 5,    // fractional guard bits (0..8)
    parameter CORD_G      = 4,    // CORDIC LSB guard bits
    parameter TW_ARCH     = 0,    // twiddle: 0 = CORDIC (LUT only), 1 = ROM + DSP48
    parameter TW_W        = 25,   // TW_ARCH = 1: twiddle width (8..25)
    parameter BAW         = 7,    // memories with >= 2^BAW rows use block RAM
    parameter OUT_REORDER = 1     // 1: natural-order output, 0: native order
)(
    input  wire                                       clk,
    input  wire                                       rst,            // sync, active-high
    input  wire [2*W_IN*(1<<P_LOG2)-1:0]              s_axis_tdata,
    input  wire                                       s_axis_tuser,   // 0 = FFT, 1 = IFFT
    input  wire                                       s_axis_tvalid,
    output wire                                       s_axis_tready,
    input  wire                                       s_axis_tlast,
    output wire [2*(W_IN+1+N_LOG2)*(1<<P_LOG2)-1:0]   m_axis_tdata,
    output wire                                       m_axis_tuser,   // pipelined fft_ifft
    output wire                                       m_axis_tvalid,
    input  wire                                       m_axis_tready,
    output wire                                       m_axis_tlast,
    output reg                                        frame_error // registered TLAST mismatch; diagnostic only
);
    `include "fft_ssr_plan.vh"

    localparam integer P       = 1 << P_LOG2;
    localparam integer WO      = W_IN + 1 + N_LOG2;
    localparam integer CW_TOP  = N_LOG2 - P_LOG2;
    localparam integer M_TOP   = 1 << CW_TOP;
    localparam integer PC      = (P_LOG2 < 1) ? 1 : P_LOG2;
    localparam integer LAT_CORE = fp_mc_eop_cfg(N_LOG2, PC, fp_twlat(TW_ARCH, ITER), BAW, OUT_REORDER);
    localparam integer LATENCY  = ((P_LOG2 == 0) ? 2 * LAT_CORE + 1 : LAT_CORE) + 1;

    // -------------------------------------------------------------------------
    // 1-beat input staging buffer & frame tracker
    // -------------------------------------------------------------------------
    reg               buf_valid;
    reg [W_IN*P-1:0]  buf_re, buf_im;
    reg               buf_dir;
    reg               in_frame;
    reg [CW_TOP-1:0]  beat_cnt;

    // 1-beat output holding register
    reg               m_valid, m_last, m_user;
    reg [2*WO*P-1:0]  m_data;

    // Unpack AXI4-Stream input lanes
    wire [W_IN*P-1:0] in_re_w, in_im_w;
    genvar li;
    generate
        for (li = 0; li < P; li = li + 1) begin : UNPACK_IN
            assign in_re_w[W_IN*li +: W_IN] = s_axis_tdata[2*W_IN*li +: W_IN];
            assign in_im_w[W_IN*li +: W_IN] = s_axis_tdata[2*W_IN*li + W_IN +: W_IN];
        end
    endgenerate

    wire core_sop_ready, core_busy, core_first_out, core_last_out, core_valid_out, core_dir_out;
    wire [WO*P-1:0] core_y_re, core_y_im;

    wire out_stall = m_valid && !m_axis_tready;
    wire core_ce   = in_frame ? (!out_stall && buf_valid) : (!out_stall);
    wire last_beat = in_frame && (beat_cnt == M_TOP - 1);

    assign s_axis_tready = !rst && (in_frame ? (!buf_valid || !out_stall) : (!buf_valid));
    wire s_fire          = s_axis_tvalid && s_axis_tready;

    // Count accepted transfers, independently of core stalls and input staging.
    // Natural wrap at N/P; a malformed TLAST must never reframe the transform.
    reg [CW_TOP-1:0] accepted_index;
    always @(posedge clk) begin
        if (rst) begin
            accepted_index <= 0;
            frame_error <= 1'b0;
        end else begin
            frame_error <= s_fire && (s_axis_tlast != (&accepted_index));
            if (s_fire) accepted_index <= accepted_index + 1'b1;
        end
    end

    wire core_sop = (!in_frame && buf_valid && core_sop_ready && !out_stall)
                 || (last_beat && buf_valid && !out_stall && s_axis_tvalid);
    wire core_dir = (!in_frame) ? buf_dir : s_axis_tuser;

    fft_ssr_top #(
        .N_LOG2      (N_LOG2),
        .P_LOG2      (P_LOG2),
        .W_IN        (W_IN),
        .ITER        (ITER),
        .W_FRAC      (W_FRAC),
        .CORD_G      (CORD_G),
        .TW_ARCH     (TW_ARCH),
        .TW_W        (TW_W),
        .BAW         (BAW),
        .OUT_REORDER (OUT_REORDER)
    ) u_fft (
        .clk          (clk),
        .ce           (core_ce),
        .rst          (rst),
        .sop          (core_sop),
        .fft_ifft     (core_dir),
        .x_re_flat    (buf_re),
        .x_im_flat    (buf_im),
        .sop_ready    (core_sop_ready),
        .busy         (core_busy),
        .first_out    (core_first_out),
        .last_out     (core_last_out),
        .valid_out    (core_valid_out),
        .fft_ifft_out (core_dir_out),
        .y_re_flat    (core_y_re),
        .y_im_flat    (core_y_im)
    );

    // Pack AXI4-Stream output lanes
    wire [2*WO*P-1:0] core_m_data;
    genvar lo;
    generate
        for (lo = 0; lo < P; lo = lo + 1) begin : PACK_OUT
            assign core_m_data[2*WO*lo +: WO]      = core_y_re[WO*lo +: WO];
            assign core_m_data[2*WO*lo + WO +: WO] = core_y_im[WO*lo +: WO];
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            buf_valid <= 1'b0;
            buf_re    <= {(W_IN*P){1'b0}};
            buf_im    <= {(W_IN*P){1'b0}};
            buf_dir   <= 1'b0;
            in_frame  <= 1'b0;
            beat_cnt  <= {CW_TOP{1'b0}};
            m_valid   <= 1'b0;
            m_last    <= 1'b0;
            m_user    <= 1'b0;
            m_data    <= {(2*WO*P){1'b0}};
        end else begin
            // Input staging & frame tracking
            if (!in_frame) begin
                if (s_fire) begin
                    buf_re    <= in_re_w;
                    buf_im    <= in_im_w;
                    buf_dir   <= s_axis_tuser;
                    buf_valid <= 1'b1;
                end else if (buf_valid && core_sop_ready && !out_stall) begin
                    in_frame <= 1'b1;
                    beat_cnt <= {CW_TOP{1'b0}};
                end
            end else begin
                if (!buf_valid) begin
                    if (s_fire) begin
                        buf_re    <= in_re_w;
                        buf_im    <= in_im_w;
                        buf_dir   <= s_axis_tuser;
                        buf_valid <= 1'b1;
                    end
                end else if (!out_stall) begin
                    if (last_beat) begin
                        if (s_fire) begin
                            buf_re    <= in_re_w;
                            buf_im    <= in_im_w;
                            buf_dir   <= s_axis_tuser;
                            buf_valid <= 1'b1;
                            beat_cnt  <= {CW_TOP{1'b0}};
                            in_frame  <= 1'b1;
                        end else begin
                            buf_valid <= 1'b0;
                            beat_cnt  <= {CW_TOP{1'b0}};
                            in_frame  <= 1'b0;
                        end
                    end else begin
                        beat_cnt <= beat_cnt + 1'b1;
                        if (s_fire) begin
                            buf_re    <= in_re_w;
                            buf_im    <= in_im_w;
                            buf_dir   <= s_axis_tuser;
                            buf_valid <= 1'b1;
                        end else begin
                            buf_valid <= 1'b0;
                        end
                    end
                end
            end

            // Output holding register
            if (!out_stall) begin
                if (core_ce) begin
                    m_valid <= core_valid_out;
                    if (core_valid_out) begin
                        m_data <= core_m_data;
                        m_last <= core_last_out;
                        m_user <= core_dir_out;
                    end
                end else begin
                    m_valid <= 1'b0;
                end
            end
        end
    end

    assign m_axis_tvalid = m_valid;
    assign m_axis_tdata  = m_data;
    assign m_axis_tlast  = m_last;
    assign m_axis_tuser  = m_user;

endmodule
