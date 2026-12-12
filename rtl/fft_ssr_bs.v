`timescale 1ns / 1ps
// =============================================================================
// Module : fft_ssr_bs
// Purpose: Stage processing element: P/2^R independent radix-2^R butterflies
//          over groups of 2^R consecutive lanes (lane = {group, digit}); the
//          butterfly of group h takes lanes h*2^R + d (d = 0..2^R-1) and
//          returns bin k on lane h*2^R + k (generalises bs8_unit / bs4x2).
//            R = 3 : fft_ssr_bs8 (5 CC)
//            R = 2 : fft_ssr_bf4 + output register (1 CC)
//            R = 1 : radix-2 add/sub + output register (1 CC)
//          Inputs sign-extended to WO = WI + R.
// Compatible: Verilog-2001
// =============================================================================
module fft_ssr_bs #(
    parameter PL = 3,     // log2 lanes
    parameter R  = 3,     // log2 radix (1..3, <= PL)
    parameter WI = 15,
    parameter WO = 18,
    parameter WIDE = 0
)(
    input  wire                 clk,
    input  wire                 ce,
    input  wire [WI*(1<<PL)-1:0] x_re_flat,
    input  wire [WI*(1<<PL)-1:0] x_im_flat,
    output wire [WO*(1<<PL)-1:0] y_re_flat,
    output wire [WO*(1<<PL)-1:0] y_im_flat
);
    localparam P  = 1 << PL;
    localparam NG = P >> R;          // number of butterflies
    localparam RX = 1 << R;

    genvar g, l;
    generate
        for (g = 0; g < NG; g = g + 1) begin : GRP
            if (R == 3) begin : G_BS8
                fft_ssr_bs8 #(.WI(WI), .WO(WO), .WIDE(WIDE)) u_bs8 (
                    .clk       (clk),
                    .ce        (ce),
                    .x_re_flat (x_re_flat[WI*8*g +: WI*8]),
                    .x_im_flat (x_im_flat[WI*8*g +: WI*8]),
                    .y_re_flat (y_re_flat[WO*8*g +: WO*8]),
                    .y_im_flat (y_im_flat[WO*8*g +: WO*8])
                );
            end else begin : G_SMALL
                wire signed [WO-1:0] xr [0:RX-1];
                wire signed [WO-1:0] xi [0:RX-1];
                wire signed [WO-1:0] br [0:RX-1];
                wire signed [WO-1:0] bi [0:RX-1];
                reg  [WO*RX-1:0]     yr_q, yi_q;

                for (l = 0; l < RX; l = l + 1) begin : UNPACK
                    assign xr[l] = {{(WO-WI){x_re_flat[WI*(RX*g+l)+WI-1]}}, x_re_flat[WI*(RX*g+l) +: WI]};
                    assign xi[l] = {{(WO-WI){x_im_flat[WI*(RX*g+l)+WI-1]}}, x_im_flat[WI*(RX*g+l) +: WI]};
                end

                if (R == 2) begin : G_BF4
                    fft_ssr_bf4 #(.W(WO)) u_bf (
                        .x0_re(xr[0]), .x0_im(xi[0]), .x1_re(xr[1]), .x1_im(xi[1]),
                        .x2_re(xr[2]), .x2_im(xi[2]), .x3_re(xr[3]), .x3_im(xi[3]),
                        .y0_re(br[0]), .y0_im(bi[0]), .y1_re(br[1]), .y1_im(bi[1]),
                        .y2_re(br[2]), .y2_im(bi[2]), .y3_re(br[3]), .y3_im(bi[3])
                    );
                end else begin : G_BF2
                    assign br[0] = xr[0] + xr[1];
                    assign bi[0] = xi[0] + xi[1];
                    assign br[1] = xr[0] - xr[1];
                    assign bi[1] = xi[0] - xi[1];
                end

                for (l = 0; l < RX; l = l + 1) begin : REG_OUT
                    always @(posedge clk) begin
                        if (ce) begin
                            yr_q[WO*l +: WO] <= br[l];
                            yi_q[WO*l +: WO] <= bi[l];
                        end
                    end
                end

                assign y_re_flat[WO*RX*g +: WO*RX] = yr_q;
                assign y_im_flat[WO*RX*g +: WO*RX] = yi_q;
            end
        end
    endgenerate

endmodule
