// Bound inside the unmodified AXIS wrapper control logic by run_formal.py.
reg f_history = 0;
always @(posedge clk) begin
    f_history <= 1;
    if (!f_history) assume (rst);
    assert (!rst || !s_axis_tready);
    if (f_history && $past(rst)) begin
        assert (!m_axis_tvalid);
        assert (!frame_error);
        assert (accepted_index == 0);
    end
    if (f_history && !$past(rst)) begin
        assert (frame_error == $past(s_fire && (s_axis_tlast != (&accepted_index))));
        assert (accepted_index == ($past(accepted_index) + $past(s_fire)));
        if ($past(m_axis_tvalid && !m_axis_tready)) begin
            assert (m_axis_tvalid);
            assert (m_axis_tdata == $past(m_axis_tdata));
            assert (m_axis_tuser == $past(m_axis_tuser));
            assert (m_axis_tlast == $past(m_axis_tlast));
        end else begin
            assert (m_axis_tvalid == $past(core_ce && core_valid_out));
        end
    end
end
