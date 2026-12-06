`timescale 1ns/1ps
module hdl_tb;
    bit clk = 0, rst = 1, vin = 0;
    always #5 clk = ~clk;

    reg  signed [13:0] xr = 0, xi = 0;
    wire signed [20:0] yr, yi;
    wire               ce, v;

    hdlfft dut (clk, rst, 1'b1, xr, xi, vin, ce, yr, yi, v);

    integer f, g, lf, r, j, i, n = 0;
    integer cyc = 0, first_in_cyc = -1, first_out_cyc = -1;

    always @(posedge clk) cyc <= cyc + 1;

    initial begin
        f = $fopen("build/input.txt", "r");
        g = $fopen("build/hdl.txt", "w");
        if (!f || !g) $fatal;

        repeat (6) @(negedge clk);
        rst = 0;
        for (i = 0; i < 640; i++) begin
            if ($fscanf(f, "%d %d", r, j) != 2) $fatal;
            xr  = r;
            xi  = j;
            vin = 1;
            if (first_in_cyc < 0) first_in_cyc = cyc + 1;
            @(negedge clk);
        end
        vin = 0;
        xr  = 0;
        xi  = 0;
        repeat (1500) @(negedge clk);
        if (n != 640) $fatal;
        $fclose(g);
        lf = $fopen("build/hdl_lat.txt", "w");
        if (lf) begin
            $fdisplay(lf, "%0d", first_out_cyc - first_in_cyc);
            $fclose(lf);
        end
        $finish;
    end

    always @(posedge clk) if (!rst && ce && v) begin
        if (first_out_cyc < 0) first_out_cyc = cyc;
        if ((^yr === 1'bx) || (^yi === 1'bx)) $fatal;
        $fdisplay(g, "%0d %0d", yr, yi);
        n = n + 1;
    end
endmodule
