set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir .. ..]]
set rpt_dir    [file join $repo_root build synth_reports]
file mkdir $rpt_dir

set rtl_files [list \
    [file join $repo_root rtl fft_mem.v] \
    [file join $repo_root rtl fft_bf.v] \
    [file join $repo_root rtl fft_cmult.v] \
    [file join $repo_root rtl fft_twiddle.v] \
    [file join $repo_root rtl fft_stage.v] \
    [file join $repo_root rtl fft_reorder.v] \
    [file join $repo_root rtl fft_ctrl.v] \
    [file join $repo_root rtl fft_ssr_core.v] \
    [file join $repo_root rtl fft_r22sdf_core.v] \
    [file join $repo_root rtl fft_axis_top.v] \
]
set inc_dir [file join $repo_root rtl include]

proc run_ooc_case {tag part nl pl win wfrac tww reorder scaling clk_ns rtl_files inc_dir rpt_dir} {
    puts "=== Synthesizing $tag ($part, N=2^$nl, P=2^$pl, W_IN=$win, TW_W=$tww, SCL=$scaling, REO=$reorder) ==="
    create_project -in_memory -part $part -force
    read_verilog $rtl_files
    set generics [list \
        N_LOG2=$nl \
        P_LOG2=$pl \
        W_IN=$win \
        W_FRAC=$wfrac \
        TW_W=$tww \
        OUT_REORDER=$reorder \
        SCALING_MODE=$scaling \
    ]
    synth_design -top fft_axis_top -part $part -mode out_of_context \
        -include_dirs [list $inc_dir] \
        -generic $generics
    create_clock -name aclk -period $clk_ns [get_ports aclk]
    report_utilization -file [file join $rpt_dir "${tag}_util.rpt"]
    report_timing_summary -delay_type min_max -max_paths 5 -file [file join $rpt_dir "${tag}_timing.rpt"]
    report_design_analysis -timing -logic_level_distribution -file [file join $rpt_dir "${tag}_da.rpt"]
    close_design
}

# 128-pt 14-bit P=1 R2^2 SDF variants on Artix-7 xc7a35tcpg236-1 @ 100 MHz (10.0 ns)
run_ooc_case "v2_unscaled_tw18" "xc7a35tcpg236-1" 7 0 14 4 18 1 0 10.0 $rtl_files $inc_dir $rpt_dir
run_ooc_case "v2_unscaled_tw25" "xc7a35tcpg236-1" 7 0 14 4 25 1 0 10.0 $rtl_files $inc_dir $rpt_dir
run_ooc_case "v2_scaled_tw18"   "xc7a35tcpg236-1" 7 0 14 4 18 1 1 10.0 $rtl_files $inc_dir $rpt_dir

# 2048-pt 14-bit P=8 SSR variants on Artix-7 xc7a200tsbg484-1 @ 100 MHz (10.0 ns)
run_ooc_case "v2_p8_2048_unscaled" "xc7a200tsbg484-1" 11 3 14 4 18 1 0 10.0 $rtl_files $inc_dir $rpt_dir
run_ooc_case "v2_p8_2048_scaled"   "xc7a200tsbg484-1" 11 3 14 4 18 1 1 10.0 $rtl_files $inc_dir $rpt_dir

puts "ALL V2 OOC SYNTHESIS RUNS COMPLETE."
