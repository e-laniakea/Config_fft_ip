# Single-session Vivado 2022.2 OOC synthesis @ 100 MHz for ALL Ours v2 & MATLAB HDL Coder matrix variants.
set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir .. ..]]
set mat_dir    [file join $repo_root build matrix]
set jobs_csv   [file join $mat_dir synth_jobs.csv]

set ours_rtl [list \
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

set fp [open $jobs_csv r]
set header [gets $fp]
while {[gets $fp line] >= 0} {
    set line [string trim $line]
    if {$line eq ""} { continue }
    set fields [split $line ","]
    lassign $fields kind cid tag part nl pl win wfrac tww reorder scaling src_dir
    set cdir [file join $mat_dir $cid]
    puts "=== OOC Synth ($kind): $cid/$tag ($part, N=2^$nl, P=2^$pl, W=$win, TW=$tww, Scl=$scaling, Reo=$reorder) ==="

    create_project -in_memory -part $part -force
    if {$kind eq "ours"} {
        read_verilog $ours_rtl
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
        create_clock -name aclk -period 10.0 [get_ports aclk]
    } else {
        set mfiles [lsort [glob [file join $src_dir *.v]]]
        read_verilog $mfiles
        synth_design -top hdlfft -part $part -mode out_of_context
        create_clock -name clk -period 10.0 [get_ports clk]
    }
    report_utilization -file [file join $cdir "${tag}_util.rpt"]
    report_timing_summary -delay_type min_max -max_paths 3 -file [file join $cdir "${tag}_timing.rpt"]
    close_design
}
close $fp

puts "ALL MATRIX OOC SYNTHESIS JOBS COMPLETE."
