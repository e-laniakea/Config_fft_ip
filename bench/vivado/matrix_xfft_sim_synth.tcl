# Single-session Vivado 2022.2 script: simulate AND OOC-synthesize all 5 P=1 XFFT v9.1 matrix cases.
set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir .. ..]]
set mat_dir    [file join $repo_root build matrix]
set tb_file    [file join $script_dir xfft_matrix_tb.sv]

# {case_id part n_pts win tww scl_str ord_str cfg_w cfg_val m_w}
set xfft_cases [list \
    [list c01_n128_p1_w14_u_r1  xc7a35tcpg236-1  128  14 24 unscaled natural_order      8  1     48] \
    [list c02_n128_p1_w14_s_r1  xc7a35tcpg236-1  128  14 24 scaled   natural_order      16 213   32] \
    [list c03_n128_p1_w14_u_r0  xc7a35tcpg236-1  128  14 24 unscaled bit_reversed_order 8  1     48] \
    [list c04_n1024_p1_w16_u_r1 xc7a35tcpg236-1  1024 16 24 unscaled natural_order      8  1     64] \
    [list c05_n2048_p1_w14_s_r1 xc7a35tcpg236-1  2048 14 24 scaled   natural_order      16 3413  32] \
]

foreach spec $xfft_cases {
    lassign $spec cid part n_pts win tww scl_str ord_str cfg_w cfg_val m_w
    puts "=== Vivado XFFT v9.1: $cid ($part, N=$n_pts, W=$win, TW=$tww, $scl_str, $ord_str) ==="
    set cdir [file join $mat_dir $cid]
    set pdir [file join $cdir xfft_prj]
    file delete -force $pdir

    create_project -force xfft_m $pdir -part $part
    create_ip -name xfft -vendor xilinx.com -library ip -version 9.1 -module_name xfft_dut
    set_property -dict [list \
        CONFIG.transform_length $n_pts \
        CONFIG.implementation_options pipelined_streaming_io \
        CONFIG.input_width $win \
        CONFIG.phase_factor_width $tww \
        CONFIG.scaling_options $scl_str \
        CONFIG.rounding_modes convergent_rounding \
        CONFIG.output_ordering $ord_str \
        CONFIG.throttle_scheme nonrealtime \
    ] [get_ips xfft_dut]

    # 1. Behavioral simulation via xsim
    generate_target simulation [get_ips xfft_dut]
    add_files -fileset sim_1 $tb_file
    set_property top xfft_matrix_tb [get_filesets sim_1]
    set_property generic [list N_PTS=$n_pts N_FRAMES=5 CFG_W=$cfg_w CFG_VAL=$cfg_val M_W=$m_w] [get_filesets sim_1]
    set_property xsim.simulate.runtime all [get_filesets sim_1]
    set in_f  [file join $cdir input.txt]
    set out_f [file join $cdir xfft.txt]
    set lat_f [file join $cdir xfft_lat.txt]
    set_property -name {xsim.simulate.xsim.more_options} \
        -value "-testplusarg IN_FILE=$in_f -testplusarg OUT_FILE=$out_f -testplusarg LAT_FILE=$lat_f" \
        -objects [get_filesets sim_1]
    launch_simulation
    close_sim

    # 2. Out-of-context synthesis @ 100 MHz (10.0 ns)
    generate_target synthesis [get_ips xfft_dut]
    synth_ip [get_ips xfft_dut]
    set dcp [lindex [glob -nocomplain "$pdir/xfft_m.gen/sources_1/ip/xfft_dut/*.dcp" "$pdir/xfft_m.srcs/sources_1/ip/xfft_dut/*.dcp"] 0]
    if {$dcp eq ""} {
        error "Could not find synthesized xfft_dut.dcp for $cid"
    }
    open_checkpoint $dcp
    create_clock -name aclk -period 10.0 [get_ports aclk]
    report_utilization -file [file join $cdir "xfft_util.rpt"]
    report_timing_summary -delay_type min_max -max_paths 3 -file [file join $cdir "xfft_timing.rpt"]
    close_design
    close_project
}

puts "ALL 5 XFFT MATRIX SIMULATIONS AND OOC SYNTHESES COMPLETE."
