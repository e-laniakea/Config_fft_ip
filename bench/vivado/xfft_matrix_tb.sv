`timescale 1ns/1ps
// Generic parameterized testbench for Vivado XFFT v9.1 (P=1) matrix simulation.
module xfft_matrix_tb #(
    parameter integer N_PTS   = 128,
    parameter integer N_FRAMES = 5,
    parameter integer CFG_W   = 8,
    parameter integer CFG_VAL = 1,
    parameter integer M_W     = 48
);
    localparam integer HALF_M  = M_W / 2;
    localparam integer TOTAL   = N_PTS * N_FRAMES;

    bit clk = 0, cv = 0, dv = 0, last = 0;
    always #5 clk = ~clk;

    wire cr, dr, ov, ol;
    logic [31:0]      din = 32'd0;
    wire  [M_W-1:0]   dout;
    wire  [CFG_W-1:0] cfg_word = CFG_VAL[CFG_W-1:0];

    xfft_dut dut (
        .aclk                 (clk),
        .s_axis_config_tdata  (cfg_word),
        .s_axis_config_tvalid (cv),
        .s_axis_config_tready (cr),
        .s_axis_data_tdata    (din),
        .s_axis_data_tvalid   (dv),
        .s_axis_data_tready   (dr),
        .s_axis_data_tlast    (last),
        .m_axis_data_tdata    (dout),
        .m_axis_data_tvalid   (ov),
        .m_axis_data_tready   (1'b1),
        .m_axis_data_tlast    (ol)
    );

    string in_path, out_path, lat_path;
    integer f, g, lf, i, r, j, n = 0;
    integer cyc = 0, first_in_cyc = -1, first_out_cyc = -1;

    always @(posedge clk) cyc <= cyc + 1;

    initial begin
        if (!$value$plusargs("IN_FILE=%s", in_path))   $fatal(1, "Missing +IN_FILE");
        if (!$value$plusargs("OUT_FILE=%s", out_path)) $fatal(1, "Missing +OUT_FILE");
        if (!$value$plusargs("LAT_FILE=%s", lat_path)) $fatal(1, "Missing +LAT_FILE");

        f = $fopen(in_path, "r");
        g = $fopen(out_path, "w");
        if (!f || !g) $fatal(1, "Cannot open input/output files");

        repeat (8) @(negedge clk);
        cv = 1;
        do @(posedge clk); while (!cr);
        @(negedge clk);
        cv = 0;

        for (i = 0; i < TOTAL; i++) begin
            if ($fscanf(f, "%d %d", r, j) != 2) $fatal(1, "Unexpected EOF at sample %0d", i);
            din  = {j[15:0], r[15:0]};
            last = ((i % N_PTS) == (N_PTS - 1));
            dv   = 1;
            do @(posedge clk); while (!dr);
            if (first_in_cyc < 0) first_in_cyc = cyc;
            @(negedge clk);
        end
        dv   = 0;
        last = 0;
        $fclose(f);
    end

    always @(posedge clk) if (ov) begin
        if (first_out_cyc < 0) first_out_cyc = cyc;
        if (ol !== ((n % N_PTS) == (N_PTS - 1)))
            $fatal(1, "XFFT m_axis_data_tlast mismatch at sample %0d", n);
        $fdisplay(g, "%0d %0d", $signed(dout[HALF_M-1:0]), $signed(dout[M_W-1:HALF_M]));
        n = n + 1;
        if (n == TOTAL) begin
            $fclose(g);
            lf = $fopen(lat_path, "w");
            if (lf) begin
                $fdisplay(lf, "%0d", first_out_cyc - first_in_cyc);
                $fclose(lf);
            end
            $display("XFFT_SIM_PASS N=%0d samples=%0d lat=%0d", N_PTS, TOTAL, first_out_cyc - first_in_cyc);
            $finish;
        end
    end

    initial begin
        repeat (TOTAL * 4 + 50000) @(posedge clk);
        $fatal(1, "XFFT watchdog timeout: got %0d/%0d", n, TOTAL);
    end
endmodule
