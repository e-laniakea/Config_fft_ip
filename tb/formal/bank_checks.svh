// Each bank is either incomplete or waiting for its last prefetch.
always @(posedge clk) begin
    if (f_history) begin
        assert (complete <= 2);
        assert ((rd_bank == wr_bank) == (complete != 1));
        assert ((rd_index == 0) || complete != 0);
        assert (!prefetch || complete != 0);
        assert (!(s_fire && prefetch && wr_bank == rd_bank));
        assert (!core_sop || complete != 0);
        assert (core_ce == !out_stall);
        assert (!(complete == 2 && s_fire));
        if (!$past(rst)) begin
            assert (complete == ($past(complete) + $past(commit) - $past(retire)));
            assert (wr_bank == ($past(wr_bank) ^ $past(commit)));
            assert (rd_bank == ($past(rd_bank) ^ $past(retire)));
        end
    end
end
