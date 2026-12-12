`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_axis_top
// Purpose: Standard AXI4-Stream wrapper around fft_ssr_top.
//          Supports:
//            - Upstream gaps via core ce or optional complete-frame buffering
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
    parameter TW_ARCH     = 0,    // twiddle: 0 = CORDIC (LUT only), 1/2 = DSP48 with four/three multipliers
    parameter TW_W        = 25,   // TW_ARCH = 1/2: twiddle width (8..25)
    parameter BAW         = 7,    // memories with >= 2^BAW rows use block RAM
    parameter OUT_REORDER = 1,    // 1: natural-order output, 0: native order
    parameter FRAME_BUFFER_EN = 0 // 1: queue two frames, 0: one-beat staging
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
    localparam integer LAT_NATIVE = (P_LOG2 == 0) ? 2 * LAT_CORE + 1 : LAT_CORE;
    // Rising edge of first accepted AXIS input to first output handshake,
    // starting empty without stalls. SOP precedes consumption by one clock.
    localparam integer LATENCY = LAT_NATIVE + (FRAME_BUFFER_EN ? M_TOP + 2 : 3);

    // synthesis translate_off
    initial begin
        if (FRAME_BUFFER_EN != 0 && FRAME_BUFFER_EN != 1)
            $fatal(1, "fft_ssr_axis_top: FRAME_BUFFER_EN must be 0 or 1");
    end
    // synthesis translate_on

    reg               m_valid, m_last, m_user;
    reg [2*WO*P-1:0]  m_data;
    wire [2*W_IN*P-1:0] core_data;
    wire [W_IN*P-1:0] buf_re, buf_im;
    wire core_sop_ready, core_valid_out, core_last_out, core_dir_out;
    wire core_ce, core_sop, core_dir;
    wire [WO*P-1:0] core_y_re, core_y_im;
    wire out_stall = m_valid && !m_axis_tready;
    wire s_fire = s_axis_tvalid && s_axis_tready;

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

    genvar li;
    generate
        for (li = 0; li < P; li = li + 1) begin : UNPACK_IN
            assign buf_re[W_IN*li +: W_IN] = core_data[2*W_IN*li +: W_IN];
            assign buf_im[W_IN*li +: W_IN] = core_data[2*W_IN*li + W_IN +: W_IN];
        end

        if (FRAME_BUFFER_EN == 0) begin : G_STREAM
            // SOP announces the staged first word. During a frame each
            // enabled edge consumes a word and can replace it immediately.
            reg active, valid, direction;
            reg [CW_TOP-1:0] beat;
            reg [2*W_IN*P-1:0] data;
            wire consume = active && !out_stall && valid;
            wire last = consume && (&beat);

            assign s_axis_tready = !rst && (!valid || consume);
            assign core_ce  = !out_stall && (!active || valid);
            assign core_sop = (!active && valid && core_sop_ready && !out_stall)
                           || (last && s_fire);
            assign core_dir = active ? s_axis_tuser : direction;
            assign core_data = data;

            always @(posedge clk) begin
                if (rst) begin
                    active    <= 1'b0;
                    valid     <= 1'b0;
                    direction <= 1'b0;
                    data      <= 0;
                    beat      <= 0;
                end else begin
                    if (s_fire) begin
                        data      <= s_axis_tdata;
                        direction <= s_axis_tuser;
                        valid     <= 1'b1;
                    end else if (consume) begin
                        valid <= 1'b0;
                    end
                    if (consume) beat <= beat + 1'b1;
                    if (core_sop) active <= 1'b1;
                    else if (last) active <= 1'b0;
                end
            end
        end else begin : G_BUFFER
            // Two logical banks in one simple dual-port RAM. Write only on
            // input transfers. A partial frame never gates a previous output.
            reg [2*W_IN*P-1:0] mem [0:2*M_TOP-1];
            reg [2*W_IN*P-1:0] data_q;
            reg [1:0] directions;
            reg wr_bank, rd_bank;
            reg [1:0] complete;
            reg [CW_TOP-1:0] rd_index;
            wire commit = s_fire && (&accepted_index);
            wire prefetch = core_ce && ((rd_index != 0) || core_sop);
            wire retire = prefetch && (&rd_index);

            assign s_axis_tready = !rst && (complete != 2);
            assign core_ce = !out_stall;
            assign core_sop = core_ce && core_sop_ready && (rd_index == 0) && (complete != 0);
            assign core_dir = directions[rd_bank];
            assign core_data = data_q;

            // The synchronous read at SOP supplies beat 0 on the next edge.
            // Release the bank once its final beat is safe in data_q. During
            // that beat the next SOP can prefetch from the opposite bank.
            always @(posedge clk) begin
                if (s_fire) mem[{wr_bank, accepted_index}] <= s_axis_tdata;
                if (prefetch) data_q <= mem[{rd_bank, rd_index}];
            end

            always @(posedge clk) begin
                if (rst) begin
                    wr_bank    <= 1'b0;
                    rd_bank    <= 1'b0;
                    directions <= 2'b00;
                    complete   <= 0;
                    rd_index   <= 0;
                end else begin
                    if (s_fire && accepted_index == 0) directions[wr_bank] <= s_axis_tuser;
                    if (commit) wr_bank <= !wr_bank;
                    if (prefetch) rd_index <= rd_index + 1'b1;
                    if (retire) rd_bank <= !rd_bank;
                    case ({commit, retire})
                        2'b10: complete <= complete + 1'b1;
                        2'b01: complete <= complete - 1'b1;
                        default: complete <= complete;
                    endcase
                end
            end
        end
    endgenerate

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
        .busy         (),
        .first_out    (),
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

    // Hold the entire output word and both tags under backpressure.
    always @(posedge clk) begin
        if (rst) begin
            m_valid <= 1'b0;
            m_last  <= 1'b0;
            m_user  <= 1'b0;
            m_data  <= 0;
        end else if (!out_stall) begin
            m_valid <= core_ce && core_valid_out;
            if (core_ce && core_valid_out) begin
                m_data <= core_m_data;
                m_last <= core_last_out;
                m_user <= core_dir_out;
            end
        end
    end

    assign m_axis_tvalid = m_valid;
    assign m_axis_tdata  = m_data;
    assign m_axis_tlast  = m_last;
    assign m_axis_tuser  = m_user;

endmodule
