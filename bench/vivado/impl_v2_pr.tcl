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

proc run_pr_case {tag part nl pl win wfrac tww reorder scaling clk_ns rtl_files inc_dir rpt_dir} {
    puts "=== Full P&R $tag ($part, clk=${clk_ns}ns, N=2^$nl, P=2^$pl, SCL=$scaling) ==="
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
    set in_ports  [get_ports -filter {DIRECTION == IN && NAME != "aclk"}]
    set out_ports [all_outputs]
    set_input_delay  -clock [get_clocks aclk] -max 1.2 $in_ports
    set_input_delay  -clock [get_clocks aclk] -min 0.8 $in_ports
    set_output_delay -clock [get_clocks aclk] -max 1.2 $out_ports
    set_output_delay -clock [get_clocks aclk] -min 0.8 $out_ports

    opt_design
    if {$pl >= 2} {
        place_design -directive AltSpreadLogic_high
    } else {
        place_design
    }
    phys_opt_design
    route_design
    phys_opt_design

    report_utilization -file [file join $rpt_dir "${tag}_util.rpt"]
    report_timing_summary -delay_type min_max -max_paths 5 -file [file join $rpt_dir "${tag}_timing.rpt"]
    report_methodology -file [file join $rpt_dir "${tag}_meth.rpt"]
    close_design
}

# P=1 N=128 Unscaled @ 200 MHz (5.0 ns) on xc7a35tcpg236-1
run_pr_case "v2_pr_p1_128"  "xc7a35tcpg236-1"  7  0 14 4 18 1 0 5.0   $rtl_files $inc_dir $rpt_dir

# P=8 N=2048 Scaled @ 150 MHz (6.667 ns) on xc7a200tsbg484-1
run_pr_case "v2_pr_p8_2048" "xc7a200tsbg484-1" 11 3 14 4 18 1 1 6.667 $rtl_files $inc_dir $rpt_dir

puts "ALL V2 FULL P&R RUNS COMPLETE."
