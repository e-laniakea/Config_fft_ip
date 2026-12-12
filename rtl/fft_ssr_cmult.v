`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_cmult
// Purpose: DSP-based inter-stage twiddle (TW_ARCH = 1/2 alternative to the
//          LUT-only fft_ssr_cordic, same ports and rotation convention).
//          Rotates (x + jy) by theta (2*pi <-> 2^24), theta a multiple of
//          2*pi / 2^NB.
//
//   c0 : exact quadrant pre-rotation by q*pi/2, q = theta[23:22]; residual
//        table index ri = theta[21 : 24-NB] (NB-2 bits)
//   c1 : quarter-wave ROM, 2^(NB-2) entries:
//          C[i] = round(cos(2*pi*i/2^NB) * 2^TS), S[i] = round(sin(..) * 2^TS)
//        TS = TWW - 2 (1.0 representable), filled at elaboration ($cos/$sin)
//   c2 : multiplier input registers (DSP48 A/B registers)
//   c3..c5 : four real products x*C, y*S, x*S, y*C (M / P / cascade regs;
//        the TWW <= 25-bit twiddle goes to the 25-bit A port, the data is
//        split over multiple DSP48E1. A 40-bit coefficient uses multiple
//        slices on both axes; resource counts depend on the input widths.)
//   c6 : re = xC - yS, im = xS + yC
//   c7 : convergent rounding (round half to even) >>> TS, output register
//   Latency 8 CC. theta = 0 gives C = 2^TS, S = 0: exact, no bypass needed.
//
// Compatible: Verilog-2005 ($cos, $sin, $floor in constant functions)
// =============================================================================
module fft_ssr_cmult #(
    parameter W   = 18,   // data word length (in = out)
    parameter NB  = 11,   // log2 twiddle period
    parameter TWW = 25,   // signed coefficient, <=25 for one DSP A port, 40 for wide data
    parameter THREE_MULT = 0 // 1 uses a shared product and two coefficient sums
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire                 rst,
    input  wire                 valid_in,
    input  wire signed [W-1:0]  x_in,
    input  wire signed [W-1:0]  y_in,
    input  wire [23:0]          theta_in,
    output wire                 valid_out,
    output reg  signed [W-1:0]  x_out,
    output reg  signed [W-1:0]  y_out
);
    localparam WZ  = 24;
    localparam TS  = TWW - 2;
    localparam RB  = (NB > 2) ? NB - 2 : 1;        // table index width
    localparam TN  = (NB > 2) ? 2 ** RB : 1;
    localparam WX  = W + 1;                        // after quadrant rotation
    localparam WP  = WX + TWW;                     // product width
    localparam LAT = 8;

    // ---------------------------------------------------------------------
    // Quarter-wave table (elaboration-time)
    // ---------------------------------------------------------------------
    function [TWW-1:0] tw_val;
        input integer i;
        input integer sel;                         // 0 = cos, 1 = sin
        real a, v, scaled;
        integer high_part, low_part;
        begin
            a = 6.283185307179586 * i / (2.0 ** NB);
            v = (sel == 0) ? $cos(a) : $sin(a);
            // $rtoi returns a signed 32-bit integer. Split the already
            // rounded, nonnegative value before converting to avoid overflow.
            scaled = $floor(v * (2.0 ** TS) + 0.5);
            high_part = $rtoi(scaled / 65536.0);
            low_part = $rtoi(scaled - high_part * 65536.0);
            tw_val = {high_part,low_part[15:0]};
        end
    endfunction

    reg [2*TWW-1:0] rom [0:TN-1];
    reg [TWW-1:0]   tc, tsn;
    integer ti;
    initial begin
        for (ti = 0; ti < TN; ti = ti + 1) begin
            tc      = tw_val(ti, 0);
            tsn     = tw_val(ti, 1);
            rom[ti] = {tc, tsn};
        end
    end

    // ---------------------------------------------------------------------
    // c0: quadrant pre-rotation
    // ---------------------------------------------------------------------
    wire [1:0]           quad = theta_in[WZ-1:WZ-2];
    wire signed [WX-1:0] xe   = x_in;
    wire signed [WX-1:0] ye   = y_in;
    reg  signed [WX-1:0] x0, y0;
    reg  [RB-1:0]        ri;

    always @(posedge clk) begin
        if (ce) begin
            case (quad)
                2'b00:   begin x0 <=  xe; y0 <=  ye; end
                2'b01:   begin x0 <= -ye; y0 <=  xe; end
                2'b10:   begin x0 <= -xe; y0 <= -ye; end
                default: begin x0 <=  ye; y0 <= -xe; end
            endcase
            ri <= (NB > 2) ? theta_in[WZ-3 -: RB] : {RB{1'b0}};
        end
    end

    // ---------------------------------------------------------------------
    // c1: table read; c2: multiplier input registers
    // ---------------------------------------------------------------------
    reg  [2*TWW-1:0]      cs1;
    reg  signed [WX-1:0]  x1, y1;
    reg  signed [TWW-1:0] c2, s2;
    reg  signed [WX-1:0]  x2, y2;

    always @(posedge clk) begin
        if (ce) begin
            cs1 <= rom[ri];
            x1  <= x0;
            y1  <= y0;
            c2  <= cs1[2*TWW-1:TWW];
            s2  <= cs1[TWW-1:0];
            x2  <= x1;
            y2  <= y1;
        end
    end

    // ---------------------------------------------------------------------
    // c3..c5: products (3 register levels for DSP48 M/P/cascade absorption)
    // ---------------------------------------------------------------------
    reg signed [WP-1:0] re6, im6;
    generate
        if (THREE_MULT != 0) begin : G_THREE
            // c2 pre-adders. C and S are quarter-wave, scaled by 2^(TWW-2).
            // |C +/- S| <= sqrt(2) + one coefficient LSB, so TWW still fits.
            // X+Y needs a sign bit beyond the original quadrant output.
            wire signed [TWW-1:0] c1 = cs1[2*TWW-1:TWW];
            wire signed [TWW-1:0] s1 = cs1[TWW-1:0];
            reg signed [TWW-1:0] plus2, minus2;
            reg signed [WX:0] sum2;
            reg signed [WP:0] common3, common4, common5;
            reg signed [WP-1:0] a3, a4, a5, b3, b4, b5;
            always @(posedge clk) begin
                if (ce) begin
                    sum2 <= x1 + y1;
                    plus2 <= c1 + s1;
                    minus2 <= c1 - s1;
                    common3 <= sum2 * c2;
                    a3 <= y2 * plus2;
                    b3 <= x2 * minus2;
                    common4 <= common3; a4 <= a3; b4 <= b3;
                    common5 <= common4; a5 <= a4; b5 <= b4;
                    re6 <= common5 - a5;
                    im6 <= common5 - b5;
                end
            end
        end else begin : G_FOUR
            reg signed [WP-1:0] xc3, ys3, xs3, yc3, xc4, ys4, xs4, yc4, xc5, ys5, xs5, yc5;
            always @(posedge clk) begin
                if (ce) begin
                    xc3 <= x2 * c2;  ys3 <= y2 * s2;  xs3 <= x2 * s2;  yc3 <= y2 * c2;
                    xc4 <= xc3;      ys4 <= ys3;      xs4 <= xs3;      yc4 <= yc3;
                    xc5 <= xc4;      ys5 <= ys4;      xs5 <= xs4;      yc5 <= yc4;
                    re6 <= xc5 - ys5;
                    im6 <= xs5 + yc5;
                end
            end
        end
    endgenerate

    // c7: convergent rounding (half to even), shared by both datapaths.
    wire re_up = re6[TS-1] & ((|re6[TS-2:0]) | re6[TS]);
    wire im_up = im6[TS-1] & ((|im6[TS-2:0]) | im6[TS]);

    always @(posedge clk) begin
        if (ce) begin
            x_out <= re6[TS +: W] + {{(W-1){1'b0}}, re_up};
            y_out <= im6[TS +: W] + {{(W-1){1'b0}}, im_up};
        end
    end

    reg [LAT-1:0] vd;
    always @(posedge clk) begin
        if (rst)     vd <= {LAT{1'b0}};
        else if (ce) vd <= {vd[LAT-2:0], valid_in};
    end
    assign valid_out = vd[LAT-1];

endmodule
