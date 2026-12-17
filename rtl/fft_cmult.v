`timescale 1ns / 1ps
`default_nettype none
// =============================================================================
// File   : fft_cmult.v
// Purpose: 3-multiplier DSP48 complex rotator with convergent rounding.
//          Rotates (x_in + j*y_in) by exp(j*theta) where theta is split into:
//            - quad_in (at c0): quadrant q * pi/2 (exact swap/negate)
//            - c_in, s_in (at c2, aligned with ROM DO_REG): quarter-wave
//              cos/sin scaled by 2^(TWW-2).
//          Uses:
//            P1 = (x - y) * C,  P2 = y * (C - S),  P3 = x * (C + S)
//            Re = P1 + P2 = xC - yS,   Im = P3 - P1 = xS + yC
//          Total latency: 8 cycles (c0 -> c8).
// Compatible: Verilog-2001
// =============================================================================

module fft_cmult #(
    parameter integer W   = 18,
    parameter integer TWW = 18
)(
    input  wire                   clk,
    input  wire                   ce,
    input  wire signed [W-1:0]    x_in,
    input  wire signed [W-1:0]    y_in,
    input  wire        [1:0]      quad_in,
    input  wire signed [TWW-1:0]  c_in,
    input  wire signed [TWW-1:0]  s_in,
    output reg  signed [W-1:0]    x_out,
    output reg  signed [W-1:0]    y_out
);
    localparam integer TS   = TWW - 2;
    localparam integer WX   = W + 1;
    localparam integer WP   = WX + TWW;
    localparam integer WSUM = W + TS;

    // c0 -> c1: exact quadrant pre-rotation
    wire signed [WX-1:0] xe = {x_in[W-1], x_in};
    wire signed [WX-1:0] ye = {y_in[W-1], y_in};
    reg  signed [WX-1:0] x1, y1;

    always @(posedge clk) begin
        if (ce) begin
            case (quad_in)
                2'b00:   begin x1 <=  xe; y1 <=  ye; end
                2'b01:   begin x1 <= -ye; y1 <=  xe; end
                2'b10:   begin x1 <= -xe; y1 <= -ye; end
                default: begin x1 <=  ye; y1 <= -xe; end
            endcase
        end
    end

    // c1 -> c2: align with 2-cycle registered ROM output (DO_REG)
    reg signed [WX-1:0] x2, y2;
    always @(posedge clk) begin
        if (ce) begin
            x2 <= x1;
            y2 <= y1;
        end
    end

    // c2 -> c3: pre-adders & multiplier input registers
    reg signed [WX:0]    diff3;
    reg signed [WX-1:0]  x3, y3;
    reg signed [TWW-1:0] c3, cp3, cm3;

    always @(posedge clk) begin
        if (ce) begin
            diff3 <= {x2[WX-1], x2} - {y2[WX-1], y2};
            x3    <= x2;
            y3    <= y2;
            c3    <= c_in;
            cp3   <= c_in + s_in;
            cm3   <= c_in - s_in;
        end
    end

    // c3 -> c4: second input pipeline register for DSP48 A1/A2 and B1/B2 packing
    reg signed [WX:0]    diff4;
    reg signed [WX-1:0]  x4, y4;
    reg signed [TWW-1:0] c4, cp4, cm4;

    always @(posedge clk) begin
        if (ce) begin
            diff4 <= diff3;
            x4    <= x3;
            y4    <= y3;
            c4    <= c3;
            cp4   <= cp3;
            cm4   <= cm3;
        end
    end

    // c4 -> c6: 3 real products with 2 output register stages (MREG / PREG)
    // Truncated cleanly to [WSUM-1:0] (exact mod 2^WSUM -> zero Synth 8-3936).
    wire signed [WP:0]   m1 = diff4 * c4;
    wire signed [WP-1:0] m2 = y4 * cm4;
    wire signed [WP-1:0] m3 = x4 * cp4;

    (* use_dsp = "yes" *) reg signed [WSUM-1:0] p1_5, p1_6;
    (* use_dsp = "yes" *) reg signed [WSUM-1:0] p2_5, p2_6;
    (* use_dsp = "yes" *) reg signed [WSUM-1:0] p3_5, p3_6;

    always @(posedge clk) begin
        if (ce) begin
            p1_5 <= m1[WSUM-1:0];
            p2_5 <= m2[WSUM-1:0];
            p3_5 <= m3[WSUM-1:0];
            p1_6 <= p1_5;
            p2_6 <= p2_5;
            p3_6 <= p3_5;
        end
    end

    // c6 -> c7: recombine in fabric (prevent Vivado from burning 2 extra DSPs)
    (* use_dsp = "no" *) reg signed [WSUM-1:0] re7, im7;

    always @(posedge clk) begin
        if (ce) begin
            re7 <= p1_6 + p2_6;
            im7 <= p3_6 - p1_6;
        end
    end

    // c7 -> c8: convergent rounding (round half to even)
    wire re_up = re7[TS-1] & ((|re7[TS-2:0]) | re7[TS]);
    wire im_up = im7[TS-1] & ((|im7[TS-2:0]) | im7[TS]);

    always @(posedge clk) begin
        if (ce) begin
            x_out <= re7[TS +: W] + {{(W-1){1'b0}}, re_up};
            y_out <= im7[TS +: W] + {{(W-1){1'b0}}, im_up};
        end
    end

endmodule
`default_nettype wire
