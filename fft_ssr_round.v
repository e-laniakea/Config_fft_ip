`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_round
// Purpose: Remove the F fractional guard bits after the last butterfly:
//          convergent rounding (round half to even, no DC bias) of P lanes of
//          complex WI-bit words to WI - F bits, 1 CC (registered).
//          Cannot overflow: |X| < N*sqrt(2)*2^(W_IN-1) < 2^(WO-1.5).
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_round #(
    parameter PL = 3,
    parameter WI = 31,
    parameter F  = 5
)(
    input  wire                     clk,
    input  wire                     ce,
    input  wire                     rst,
    input  wire                     valid_in,
    input  wire [WI*(1<<PL)-1:0]    x_re_flat,
    input  wire [WI*(1<<PL)-1:0]    x_im_flat,
    output reg                      valid_out,
    output wire [(WI-F)*(1<<PL)-1:0] y_re_flat,
    output wire [(WI-F)*(1<<PL)-1:0] y_im_flat
);
    localparam P  = 1 << PL;
    localparam WO = WI - F;

    genvar c;
    generate
        for (c = 0; c < 2*P; c = c + 1) begin : CMP
            wire signed [WI-1:0] v = (c < P) ? x_re_flat[WI*(c%P) +: WI]
                                             : x_im_flat[WI*(c%P) +: WI];
            reg  signed [WO-1:0] q;
            if (F > 1) begin : G_RND
                wire half = v[F-1];
                wire rest = |v[F-2:0];
                wire up   = half & (rest | v[F]);     // > 1/2, or = 1/2 and odd
                always @(posedge clk) if (ce) q <= v[WI-1:F] + up;
            end else if (F == 1) begin : G_RND1
                wire up   = v[0] & v[1];
                always @(posedge clk) if (ce) q <= v[WI-1:1] + up;
            end else begin : G_NORND
                always @(posedge clk) if (ce) q <= v;
            end
            if (c < P) begin : G_RE
                assign y_re_flat[WO*c +: WO] = q;
            end else begin : G_IM
                assign y_im_flat[WO*(c-P) +: WO] = q;
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst)     valid_out <= 1'b0;
        else if (ce) valid_out <= valid_in;
    end

endmodule
