`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_r22sdf_core.v
// Purpose: Dedicated single-stream (P=1) continuous-flow Radix-2^2 SDF FFT/IFFT.
//          Supports arbitrary inter-frame gaps, mid-frame bubbles, optional
//          1/N block scaling, 0-DSP W8 twiddles, 3-mult DSP48 twiddles, and
//          optional bit-reversal natural-order BRAM output buffer.
// Compatible: Verilog-2001
// =============================================================================

module fft_sdf_bf2 #(
    parameter integer WI           = 15,
    parameter integer WO           = 16,
    parameter integer D            = 64,
    parameter integer M            = 6,     // log2(D), 0 when D == 1
    parameter integer BAW          = 7,
    parameter integer IS_BF2II     = 0,
    parameter integer SCALING_MODE = 0
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 aresetn,
    input  wire                 in_valid,
    input  wire signed [WI-1:0] in_re,
    input  wire signed [WI-1:0] in_im,
    output reg                  out_valid,
    output reg  signed [WO-1:0] out_re,
    output reg  signed [WO-1:0] out_im
);
    localparam integer WG    = WI + 1;
    localparam integer R_LAT = (M >= BAW) ? 2 : 0;
    localparam integer CW    = (IS_BF2II != 0) ? (M + 2) : (M + 1);

    reg [CW-1:0] in_cnt;
    reg [M:0]    flush_rem;

    wire sel_in  = in_cnt[M];
    wire do_fl   = (flush_rem != 0);
    wire rd_step = in_valid || do_fl;

    // Input sign-extension & optional -j multiply for BF2II when cnt[m+1:m]==2'b11
    wire signed [WG-1:0] in_re_e = {in_re[WI-1], in_re};
    wire signed [WG-1:0] in_im_e = {in_im[WI-1], in_im};
    wire signed [WG-1:0] in_re_adj, in_im_adj;

    generate
        if (IS_BF2II != 0) begin : G_BF2II_J
            wire mult_mj = in_cnt[M+1] & in_cnt[M];
            assign in_re_adj = mult_mj ? in_im_e  : in_re_e;
            assign in_im_adj = mult_mj ? -in_re_e : in_im_e;
        end else begin : G_BF2I_J
            assign in_re_adj = in_re_e;
            assign in_im_adj = in_im_e;
        end
    endgenerate

    always @(posedge clk) begin
        if (!aresetn) begin
            in_cnt    <= {CW{1'b0}};
            flush_rem <= {(M+1){1'b0}};
        end else if (ce) begin
            if (in_valid)
                in_cnt <= in_cnt + 1'b1;

            if (in_valid && sel_in)
                flush_rem <= flush_rem + 1'b1;
            else if (do_fl)
                flush_rem <= flush_rem - 1'b1;
        end
    end

    wire                 bf_valid;
    wire signed [WG-1:0] bf_a_re, bf_a_im;
    wire signed [WG-1:0] bf_b_re, bf_b_im;

    generate
        if (D == 1) begin : G_D1
            reg signed [WG-1:0] d_re, d_im;
            always @(posedge clk) begin
                if (ce && in_valid) begin
                    d_re <= sel_in ? (d_re - in_re_adj) : in_re_adj;
                    d_im <= sel_in ? (d_im - in_im_adj) : in_im_adj;
                end
            end
            assign bf_valid = (in_valid && sel_in) || do_fl;
            assign bf_a_re  = d_re;
            assign bf_a_im  = d_im;
            assign bf_b_re  = (in_valid && sel_in) ? in_re_adj : {WG{1'b0}};
            assign bf_b_im  = (in_valid && sel_in) ? in_im_adj : {WG{1'b0}};
        end else if (R_LAT == 0) begin : G_LUTRAM
            reg  [M-1:0]         rd_ptr, ptr_d1;
            reg                  v_d1, sel_d1, fl_d1;
            reg  signed [WG-1:0] in_r_d1, in_i_d1, d_rd_re_q, d_rd_im_q;
            wire signed [WG-1:0] d_rd_re, d_rd_im;

            always @(posedge clk) begin
                if (!aresetn) begin
                    rd_ptr <= {M{1'b0}};
                    v_d1   <= 1'b0;
                    fl_d1  <= 1'b0;
                end else if (ce) begin
                    if (rd_step) rd_ptr <= rd_ptr + 1'b1;
                    v_d1  <= in_valid;
                    fl_d1 <= do_fl;
                end
            end

            always @(posedge clk) begin
                if (ce) begin
                    ptr_d1    <= rd_ptr;
                    sel_d1    <= sel_in;
                    in_r_d1   <= in_re_adj;
                    in_i_d1   <= in_im_adj;
                    d_rd_re_q <= d_rd_re;
                    d_rd_im_q <= d_rd_im;
                end
            end

            wire signed [WG-1:0] wr_re_m = sel_d1 ? (d_rd_re_q - in_r_d1) : in_r_d1;
            wire signed [WG-1:0] wr_im_m = sel_d1 ? (d_rd_im_q - in_i_d1) : in_i_d1;

            fft_sdp_mem #(.W(WG), .AW(M), .BAW(BAW)) u_mem (
                .clk     (clk),
                .ce      (ce),
                .wr_en   (v_d1),
                .wr_addr (ptr_d1),
                .wr_re   (wr_re_m),
                .wr_im   (wr_im_m),
                .rd_addr (rd_ptr),
                .rd_re   (d_rd_re),
                .rd_im   (d_rd_im)
            );

            assign bf_valid = (v_d1 && sel_d1) || fl_d1;
            assign bf_a_re  = d_rd_re_q;
            assign bf_a_im  = d_rd_im_q;
            assign bf_b_re  = (v_d1 && sel_d1) ? in_r_d1 : {WG{1'b0}};
            assign bf_b_im  = (v_d1 && sel_d1) ? in_i_d1 : {WG{1'b0}};
        end else begin : G_BRAM
            reg  [M-1:0]         rd_ptr, ptr_d1, ptr_d2;
            reg                  v_d1, v_d2, sel_d1, sel_d2, fl_d1, fl_d2;
            reg  signed [WG-1:0] in_r_d1, in_r_d2, in_i_d1, in_i_d2;
            wire signed [WG-1:0] d_rd_re, d_rd_im;

            always @(posedge clk) begin
                if (!aresetn) begin
                    rd_ptr <= {M{1'b0}};
                    v_d1   <= 1'b0;
                    v_d2   <= 1'b0;
                    fl_d1  <= 1'b0;
                    fl_d2  <= 1'b0;
                end else if (ce) begin
                    if (rd_step) rd_ptr <= rd_ptr + 1'b1;
                    v_d1  <= in_valid;
                    v_d2  <= v_d1;
                    fl_d1 <= do_fl;
                    fl_d2 <= fl_d1;
                end
            end

            always @(posedge clk) begin
                if (ce) begin
                    ptr_d1  <= rd_ptr;
                    ptr_d2  <= ptr_d1;
                    sel_d1  <= sel_in;
                    sel_d2  <= sel_d1;
                    in_r_d1 <= in_re_adj;
                    in_r_d2 <= in_r_d1;
                    in_i_d1 <= in_im_adj;
                    in_i_d2 <= in_i_d1;
                end
            end

            wire signed [WG-1:0] wr_re_m = sel_d2 ? (d_rd_re - in_r_d2) : in_r_d2;
            wire signed [WG-1:0] wr_im_m = sel_d2 ? (d_rd_im - in_i_d2) : in_i_d2;

            fft_sdp_mem #(.W(WG), .AW(M), .BAW(BAW)) u_mem (
                .clk     (clk),
                .ce      (ce),
                .wr_en   (v_d2),
                .wr_addr (ptr_d2),
                .wr_re   (wr_re_m),
                .wr_im   (wr_im_m),
                .rd_addr (rd_ptr),
                .rd_re   (d_rd_re),
                .rd_im   (d_rd_im)
            );

            assign bf_valid = (v_d2 && sel_d2) || fl_d2;
            assign bf_a_re  = d_rd_re;
            assign bf_a_im  = d_rd_im;
            assign bf_b_re  = (v_d2 && sel_d2) ? in_r_d2 : {WG{1'b0}};
            assign bf_b_im  = (v_d2 && sel_d2) ? in_i_d2 : {WG{1'b0}};
        end
    endgenerate

    // Output register with optional 1-adder convergent >> 1 scaling
    always @(posedge clk) begin
        if (!aresetn) out_valid <= 1'b0;
        else if (ce)  out_valid <= bf_valid;
    end

    generate
        if (SCALING_MODE != 0) begin : G_SCL
            wire s0_r  = bf_a_re[0] ^ bf_b_re[0];
            wire s1_r  = bf_a_re[1] ^ bf_b_re[1] ^ (bf_a_re[0] & bf_b_re[0]);
            wire cin_r = s0_r & s1_r;
            wire signed [WG-1:0] sum_r = bf_a_re + bf_b_re + {{(WG-1){1'b0}}, cin_r};

            wire s0_i  = bf_a_im[0] ^ bf_b_im[0];
            wire s1_i  = bf_a_im[1] ^ bf_b_im[1] ^ (bf_a_im[0] & bf_b_im[0]);
            wire cin_i = s0_i & s1_i;
            wire signed [WG-1:0] sum_i = bf_a_im + bf_b_im + {{(WG-1){1'b0}}, cin_i};

            always @(posedge clk) begin
                if (ce) begin
                    out_re <= sum_r[WG-1:1];
                    out_im <= sum_i[WG-1:1];
                end
            end
        end else begin : G_NOSCL
            always @(posedge clk) begin
                if (ce) begin
                    out_re <= bf_a_re + bf_b_re;
                    out_im <= bf_a_im + bf_b_im;
                end
            end
        end
    endgenerate

endmodule

module fft_sdf_twiddle #(
    parameter integer NL  = 7,
    parameter integer BS  = 7,     // sub-DFT size log2 (3..NL)
    parameter integer W   = 21,
    parameter integer TWW = 18,
    parameter integer BAW = 7
)(
    input  wire                clk,
    input  wire                ce,
    input  wire                aresetn,
    input  wire                valid_in,
    input  wire signed [W-1:0] x_re,
    input  wire signed [W-1:0] x_im,
    output wire                valid_out,
    output wire signed [W-1:0] y_re,
    output wire signed [W-1:0] y_im
);
    `include "fft_plan.vh"

    localparam integer TWLAT = (BS == 3) ? (1 + FFT_CSD_W8_LAT) : FFT_CMULT_LAT;

    reg [NL-1:0] t_cnt;
    always @(posedge clk) begin
        if (!aresetn) t_cnt <= {NL{1'b0}};
        else if (ce && valid_in) t_cnt <= t_cnt + 1'b1;
    end

    // k_pair = {t_cnt[BS-2], t_cnt[BS-1]}, n_rem = t_cnt[BS-3:0]
    wire [1:0]    k_pair = {t_cnt[BS-2], t_cnt[BS-1]};
    wire [BS-3:0] n_rem  = t_cnt[BS-3:0];
    wire [BS-1:0] prod_m = {{(BS-2){1'b0}}, k_pair} * {{2{1'b0}}, n_rem};
    wire [BS-1:0] ang    = {BS{1'b0}} - prod_m;

    reg [TWLAT-1:0] vd;
    always @(posedge clk) begin
        if (!aresetn) vd <= {TWLAT{1'b0}};
        else if (ce)  vd <= {vd[TWLAT-2:0], valid_in};
    end
    assign valid_out = vd[TWLAT-1];

    generate
        if (BS == 3) begin : G_W8
            wire signed [W:0] xe = {x_re[W-1], x_re};
            wire signed [W:0] ye = {x_im[W-1], x_im};
            reg  signed [W:0] x0, y0;
            reg               odd0;

            always @(posedge clk) begin
                if (ce) begin
                    case (ang[2:1])
                        2'b00:   begin x0 <=  xe; y0 <=  ye; end
                        2'b01:   begin x0 <= -ye; y0 <=  xe; end
                        2'b10:   begin x0 <= -xe; y0 <= -ye; end
                        default: begin x0 <=  ye; y0 <= -xe; end
                    endcase
                    odd0 <= ang[0];
                end
            end

            wire signed [W:0] csd_r, csd_i;
            fft_csd_w8 #(.W(W+1), .K(7)) u_csd (
                .clk (clk), .ce (ce), .x_re (x0), .x_im (y0), .y_re (csd_r), .y_im (csd_i)
            );

            reg [2*W:0] byp [0:FFT_CSD_W8_LAT-1];
            integer d;
            always @(posedge clk) begin
                if (ce) begin
                    byp[0] <= {odd0, x0[W-1:0], y0[W-1:0]};
                    for (d = 1; d < FFT_CSD_W8_LAT; d = d + 1)
                        byp[d] <= byp[d-1];
                end
            end

            assign y_re = byp[FFT_CSD_W8_LAT-1][2*W] ? csd_r[W-1:0] : byp[FFT_CSD_W8_LAT-1][2*W-1:W];
            assign y_im = byp[FFT_CSD_W8_LAT-1][2*W] ? csd_i[W-1:0] : byp[FFT_CSD_W8_LAT-1][W-1:0];
        end else begin : G_DSP
            wire [1:0]           quad = ang[BS-1:BS-2];
            wire [BS-3:0]        ri   = ang[BS-3:0];
            wire signed [TWW-1:0] c_rom, s_rom;

            fft_tw_rom_sp #(.NB(BS), .TWW(TWW), .BAW(BAW)) u_rom (
                .clk   (clk),
                .ce    (ce),
                .addr  (ri),
                .c_out (c_rom),
                .s_out (s_rom)
            );

            fft_cmult #(.W(W), .TWW(TWW)) u_cmul (
                .clk     (clk),
                .ce      (ce),
                .x_in    (x_re),
                .y_in    (x_im),
                .quad_in (quad),
                .c_in    (c_rom),
                .s_in    (s_rom),
                .x_out   (y_re),
                .y_out   (y_im)
            );
        end
    endgenerate

endmodule

module fft_r22sdf_core #(
    parameter integer NL           = 7,
    parameter integer W_IN         = 14,
    parameter integer W_FRAC       = 4,
    parameter integer TW_W         = 18,
    parameter integer BAW          = 7,
    parameter integer OUT_REORDER  = 1,
    parameter integer SCALING_MODE = 0
)(
    input  wire                                                clk,
    input  wire                                                ce,
    input  wire                                                aresetn,
    input  wire                                                in_valid,
    input  wire                                                in_dir,
    input  wire signed [W_IN-1:0]                              in_re,
    input  wire signed [W_IN-1:0]                              in_im,
    output reg                                                 out_valid,
    output reg                                                 out_first,
    output reg                                                 out_last,
    output reg                                                 out_dir,
    output reg  signed [((SCALING_MODE!=0)?(W_IN+1):(W_IN+1+NL))-1:0] out_re,
    output reg  signed [((SCALING_MODE!=0)?(W_IN+1):(W_IN+1+NL))-1:0] out_im
);
    localparam integer N_PAIRS = NL / 2;
    localparam integer HAS_ODD = NL % 2;
    localparam integer WF      = W_FRAC;
    localparam integer W1      = W_IN + 1;
    localparam integer WMAX    = (SCALING_MODE != 0) ? (W_IN + 1 + WF) : (W_IN + 1 + WF + NL);
    localparam integer WO      = (SCALING_MODE != 0) ? (W_IN + 1)      : (W_IN + 1 + NL);

    // Input frame beat counter & direction FIFO
    reg [NL-1:0] in_beat;
    reg          in_dir_q;
    reg [15:0]   dir_fifo;
    reg [3:0]    dir_wr_ptr, dir_rd_ptr;

    wire is_beat0    = (in_beat == {NL{1'b0}});
    wire active_dir  = is_beat0 ? in_dir : in_dir_q;

    always @(posedge clk) begin
        if (!aresetn) begin
            in_beat    <= {NL{1'b0}};
            in_dir_q   <= 1'b0;
            dir_wr_ptr <= 4'd0;
            dir_fifo   <= 16'd0;
        end else if (ce && in_valid) begin
            in_beat <= in_beat + 1'b1;
            if (is_beat0) begin
                in_dir_q             <= in_dir;
                dir_fifo[dir_wr_ptr] <= in_dir;
                dir_wr_ptr           <= dir_wr_ptr + 1'b1;
            end
        end
    end

    // Input sign-extension + conjugate
    wire signed [W1-1:0] xr_ext = {in_re[W_IN-1], in_re};
    wire signed [W1-1:0] xi_ext = {in_im[W_IN-1], in_im};
    reg                  s0_valid;
    reg  signed [W1-1:0] s0_re, s0_im;

    always @(posedge clk) begin
        if (!aresetn) s0_valid <= 1'b0;
        else if (ce)  s0_valid <= in_valid;
    end
    always @(posedge clk) begin
        if (ce) begin
            s0_re <= xr_ext;
            s0_im <= active_dir ? -xi_ext : xi_ext;
        end
    end

    // Inter-pair buses
    wire [WMAX-1:0] bus_re [0:N_PAIRS];
    wire [WMAX-1:0] bus_im [0:N_PAIRS];
    wire            bus_v  [0:N_PAIRS];

    assign bus_re[0][W1-1:0] = s0_re;
    assign bus_im[0][W1-1:0] = s0_im;
    assign bus_v[0]          = s0_valid;

    genvar p;
    generate
        if (WMAX > W1) begin : G_PAD0
            assign bus_re[0][WMAX-1:W1] = {(WMAX - W1){1'b0}};
            assign bus_im[0][WMAX-1:W1] = {(WMAX - W1){1'b0}};
        end

        for (p = 0; p < N_PAIRS; p = p + 1) begin : G_PAIR
            localparam integer BS      = NL - 2 * p;
            localparam integer D1      = 1 << (BS - 1);
            localparam integer D2      = 1 << (BS - 2);
            localparam integer W_IN_P  = (p == 0) ? W1 : ((SCALING_MODE != 0) ? (W_IN + 1 + WF) : (W_IN + 1 + WF + 2*p));
            localparam integer W_MID_P = (SCALING_MODE != 0) ? W_IN_P : (W_IN_P + 1);
            localparam integer W_BF2_P = (SCALING_MODE != 0) ? W_MID_P : (W_MID_P + 1);
            localparam integer FP_P    = (p == 0) ? WF : 0;
            localparam integer W_TW_P  = W_BF2_P + FP_P;

            wire                 v1, v2;
            wire signed [W_MID_P-1:0] r1, i1;
            wire signed [W_BF2_P-1:0] r2, i2;

            fft_sdf_bf2 #(
                .WI(W_IN_P), .WO(W_MID_P), .D(D1), .M(BS-1),
                .BAW(BAW), .IS_BF2II(0), .SCALING_MODE(SCALING_MODE)
            ) u_bf2i (
                .clk       (clk),
                .ce        (ce),
                .aresetn   (aresetn),
                .in_valid  (bus_v[p]),
                .in_re     (bus_re[p][W_IN_P-1:0]),
                .in_im     (bus_im[p][W_IN_P-1:0]),
                .out_valid (v1),
                .out_re    (r1),
                .out_im    (i1)
            );

            fft_sdf_bf2 #(
                .WI(W_MID_P), .WO(W_BF2_P), .D(D2), .M(BS-2),
                .BAW(BAW), .IS_BF2II(1), .SCALING_MODE(SCALING_MODE)
            ) u_bf2ii (
                .clk       (clk),
                .ce        (ce),
                .aresetn   (aresetn),
                .in_valid  (v1),
                .in_re     (r1),
                .in_im     (i1),
                .out_valid (v2),
                .out_re    (r2),
                .out_im    (i2)
            );

            wire signed [W_TW_P-1:0] r2_pad, i2_pad;
            if (FP_P > 0) begin : G_FPAD
                assign r2_pad = {r2, {FP_P{1'b0}}};
                assign i2_pad = {i2, {FP_P{1'b0}}};
            end else begin : G_NOFPAD
                assign r2_pad = r2;
                assign i2_pad = i2;
            end

            if (BS > 2) begin : G_TW
                wire                 vt;
                wire signed [W_TW_P-1:0] rt, it;

                fft_sdf_twiddle #(
                    .NL(NL), .BS(BS), .W(W_TW_P), .TWW(TW_W), .BAW(BAW)
                ) u_tw (
                    .clk       (clk),
                    .ce        (ce),
                    .aresetn   (aresetn),
                    .valid_in  (v2),
                    .x_re      (r2_pad),
                    .x_im      (i2_pad),
                    .valid_out (vt),
                    .y_re      (rt),
                    .y_im      (it)
                );
                assign bus_v[p+1]             = vt;
                assign bus_re[p+1][W_TW_P-1:0] = rt;
                assign bus_im[p+1][W_TW_P-1:0] = it;
            end else begin : G_NOTW
                assign bus_v[p+1]             = v2;
                assign bus_re[p+1][W_TW_P-1:0] = r2_pad;
                assign bus_im[p+1][W_TW_P-1:0] = i2_pad;
            end

            if (WMAX > W_TW_P) begin : G_PAD_NEXT
                assign bus_re[p+1][WMAX-1:W_TW_P] = {(WMAX - W_TW_P){1'b0}};
                assign bus_im[p+1][WMAX-1:W_TW_P] = {(WMAX - W_TW_P){1'b0}};
            end
        end
    endgenerate

    // Optional odd trailing BF2I stage (when NL is odd: 7, 9, 11)
    localparam integer W_PRE_ODD  = (SCALING_MODE != 0) ? (W_IN + 1 + WF) : (W_IN + 1 + WF + 2*N_PAIRS);
    localparam integer W_LAST_BF  = (HAS_ODD != 0) ? ((SCALING_MODE != 0) ? W_PRE_ODD : (W_PRE_ODD + 1)) : W_PRE_ODD;

    wire                      last_bf_v;
    wire signed [W_LAST_BF-1:0] last_bf_r, last_bf_i;

    generate
        if (HAS_ODD != 0) begin : G_ODD_TAIL
            fft_sdf_bf2 #(
                .WI(W_PRE_ODD), .WO(W_LAST_BF), .D(1), .M(0),
                .BAW(BAW), .IS_BF2II(0), .SCALING_MODE(SCALING_MODE)
            ) u_odd_bf (
                .clk       (clk),
                .ce        (ce),
                .aresetn   (aresetn),
                .in_valid  (bus_v[N_PAIRS]),
                .in_re     (bus_re[N_PAIRS][W_PRE_ODD-1:0]),
                .in_im     (bus_im[N_PAIRS][W_PRE_ODD-1:0]),
                .out_valid (last_bf_v),
                .out_re    (last_bf_r),
                .out_im    (last_bf_i)
            );
        end else begin : G_EVEN_TAIL
            assign last_bf_v = bus_v[N_PAIRS];
            assign last_bf_r = bus_re[N_PAIRS][W_PRE_ODD-1:0];
            assign last_bf_i = bus_im[N_PAIRS][W_PRE_ODD-1:0];
        end
    endgenerate

    // Final convergent rounding (strip W_FRAC fractional guard bits)
    wire [2*WO-1:0] rnd_flat;
    reg             rnd_v;

    fft_round_vec #(.N_CMP(2), .WI(W_LAST_BF), .F(WF)) u_rnd (
        .clk    (clk),
        .ce     (ce),
        .x_flat ({last_bf_i, last_bf_r}),
        .y_flat (rnd_flat)
    );
    always @(posedge clk) begin
        if (!aresetn) rnd_v <= 1'b0;
        else if (ce)  rnd_v <= last_bf_v;
    end

    wire signed [WO-1:0] rnd_r = rnd_flat[WO-1:0];
    wire signed [WO-1:0] rnd_i = rnd_flat[2*WO-1:WO];

    // Optional bit-reversal natural-order ping-pong buffer
    wire                 pre_out_v, pre_out_first, pre_out_last;
    wire signed [WO-1:0] pre_out_r, pre_out_i;

    generate
        if (OUT_REORDER != 0) begin : G_REORDER
            localparam integer AW_R   = NL + 1;
            localparam integer RD_LAT = (AW_R >= BAW) ? 2 : 0;

            reg [NL-1:0] wr_cnt, rd_cnt;
            reg          wr_bank, rd_bank, rd_active;
            reg [1:0]    full_cnt;

            wire [NL-1:0] wr_brev;
            genvar b;
            for (b = 0; b < NL; b = b + 1) begin : G_BREV
                assign wr_brev[b] = wr_cnt[NL - 1 - b];
            end

            wire wr_commit = rnd_v && (&wr_cnt);
            wire rd_issue  = rd_active || (full_cnt != 2'd0);
            wire rd_finish = rd_issue && (&rd_cnt);

            always @(posedge clk) begin
                if (!aresetn) begin
                    wr_cnt    <= {NL{1'b0}};
                    wr_bank   <= 1'b0;
                    rd_cnt    <= {NL{1'b0}};
                    rd_bank   <= 1'b0;
                    rd_active <= 1'b0;
                    full_cnt  <= 2'd0;
                end else if (ce) begin
                    if (rnd_v) begin
                        wr_cnt <= wr_cnt + 1'b1;
                        if (&wr_cnt) wr_bank <= ~wr_bank;
                    end

                    if (rd_issue) begin
                        rd_cnt <= rd_cnt + 1'b1;
                        if (&rd_cnt) begin
                            rd_bank   <= ~rd_bank;
                            rd_active <= (full_cnt > 2'd1) || wr_commit;
                        end else begin
                            rd_active <= 1'b1;
                        end
                    end

                    case ({wr_commit, rd_finish})
                        2'b10:   full_cnt <= full_cnt + 1'b1;
                        2'b01:   full_cnt <= full_cnt - 1'b1;
                        default: full_cnt <= full_cnt;
                    endcase
                end
            end

            wire signed [WO-1:0] mem_r, mem_i;
            fft_sdp_mem #(.W(WO), .AW(AW_R), .BAW(BAW)) u_out_mem (
                .clk     (clk),
                .ce      (ce),
                .wr_en   (rnd_v),
                .wr_addr ({wr_bank, wr_brev}),
                .wr_re   (rnd_r),
                .wr_im   (rnd_i),
                .rd_addr ({rd_bank, rd_cnt}),
                .rd_re   (mem_r),
                .rd_im   (mem_i)
            );

            wire rd_f0 = rd_issue && (rd_cnt == {NL{1'b0}});
            wire rd_fl = rd_finish;

            if (RD_LAT == 2) begin : G_RD2
                reg [1:0] v_d, f_d, l_d;
                always @(posedge clk) begin
                    if (!aresetn) begin
                        v_d <= 2'b00; f_d <= 2'b00; l_d <= 2'b00;
                    end else if (ce) begin
                        v_d <= {v_d[0], rd_issue};
                        f_d <= {f_d[0], rd_f0};
                        l_d <= {l_d[0], rd_fl};
                    end
                end
                assign pre_out_v     = v_d[1];
                assign pre_out_first = f_d[1];
                assign pre_out_last  = l_d[1];
            end else begin : G_RD0
                assign pre_out_v     = rd_issue;
                assign pre_out_first = rd_f0;
                assign pre_out_last  = rd_fl;
            end
            assign pre_out_r = mem_r;
            assign pre_out_i = mem_i;
        end else begin : G_BYPASS
            reg [NL-1:0] out_cnt;
            always @(posedge clk) begin
                if (!aresetn) out_cnt <= {NL{1'b0}};
                else if (ce && rnd_v) out_cnt <= out_cnt + 1'b1;
            end
            assign pre_out_v     = rnd_v;
            assign pre_out_first = rnd_v && (out_cnt == {NL{1'b0}});
            assign pre_out_last  = rnd_v && (&out_cnt);
            assign pre_out_r     = rnd_r;
            assign pre_out_i     = rnd_i;
        end
    endgenerate

    // Output conjugate + direction pop + output register
    wire cur_out_dir = dir_fifo[dir_rd_ptr];

    always @(posedge clk) begin
        if (!aresetn) begin
            dir_rd_ptr <= 4'd0;
            out_valid  <= 1'b0;
            out_first  <= 1'b0;
            out_last   <= 1'b0;
            out_dir    <= 1'b0;
        end else if (ce) begin
            out_valid <= pre_out_v;
            out_first <= pre_out_first;
            out_last  <= pre_out_last;
            out_dir   <= pre_out_v ? cur_out_dir : 1'b0;
            if (pre_out_v && pre_out_last)
                dir_rd_ptr <= dir_rd_ptr + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (ce) begin
            out_re <= pre_out_r;
            out_im <= cur_out_dir ? -pre_out_i : pre_out_i;
        end
    end

endmodule
`default_nettype wire
