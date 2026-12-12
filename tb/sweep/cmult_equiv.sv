`timescale 1ns/1ps
// scripts/run_dsp_equiv.py supplies one input and one expected post-edge
// result per clock. A stalled valid output must also match the reference.
module cmult_equiv #(
    parameter integer W = 23,
    parameter integer NB = 11,
    parameter integer TWW = 25
);
    bit clk = 0;
    always #5 clk = ~clk;

    reg rst, ce, vin, expected_valid;
    reg signed [W-1:0] x, y, expected_x, expected_y;
    reg [23:0] theta;
    wire signed [W-1:0] x4, y4, x3, y3;
    wire valid4, valid3;

    fft_ssr_cmult #(.W(W), .NB(NB), .TWW(TWW), .THREE_MULT(0)) four (
        .clk(clk), .ce(ce), .rst(rst), .valid_in(vin),
        .x_in(x), .y_in(y), .theta_in(theta),
        .valid_out(valid4), .x_out(x4), .y_out(y4));
    fft_ssr_cmult #(.W(W), .NB(NB), .TWW(TWW), .THREE_MULT(1)) three (
        .clk(clk), .ce(ce), .rst(rst), .valid_in(vin),
        .x_in(x), .y_in(y), .theta_in(theta),
        .valid_out(valid3), .x_out(x3), .y_out(y3));

    integer fd, cycles, i, checked = 0;
    reg [4*W+28-1:0] row;
    initial begin
        if (!$value$plusargs("cycles=%d", cycles) || cycles < 8)
            $fatal(1, "Missing or invalid cycle count");
        fd = $fopen("vectors.hex", "r");
        if (!fd) $fatal(1, "Cannot read vectors.hex");
        for (i = 1; i <= cycles; i = i + 1) begin
            if ($fscanf(fd, "%h", row) != 1 || ^row === 1'bx)
                $fatal(1, "Invalid stimulus at cycle %0d", i);
            {rst, ce, vin, expected_valid, theta, x, y, expected_x, expected_y} = row;
            @(posedge clk);
            #1;
            if (valid3 !== expected_valid || valid4 !== expected_valid ||
                (expected_valid && ({x3,y3} !== {expected_x,expected_y} ||
                                    {x4,y4} !== {expected_x,expected_y})))
                $fatal(1, "MISMATCH cycle=%0d rst=%b ce=%b expected=(%b,%0d,%0d) four=(%b,%0d,%0d) three=(%b,%0d,%0d)",
                    i, rst, ce, expected_valid, expected_x, expected_y, valid4, x4, y4, valid3, x3, y3);
            if (expected_valid && ce) checked = checked + 1;
            @(negedge clk);
        end
        $fclose(fd);
        if (checked == 0) $fatal(1, "No valid results");
        $display("PASS cycles=%0d checked=%0d", cycles, checked);
        $finish;
    end
endmodule
