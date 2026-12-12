# Check the larger default geometry on an Artix-7 with more logic.
set root [file normalize [file join [file dirname [info script]] ../..]]
set dir [file join $root build default_fft]
file mkdir $dir
create_project -in_memory -part xc7a200tsbg484-1
read_verilog [lsort [glob $root/rtl/*.v]]
synth_design -top fft_ssr_axis_top -mode out_of_context -include_dirs [list $root/rtl/include]
create_clock -name clk -period 10.000 [get_ports clk]
report_utilization -file $dir/util.rpt
report_timing_summary -delay_type min_max -max_paths 3 -file $dir/timing.rpt
check_timing -file $dir/check.rpt
close_project
puts "DEFAULT_FFT_OOC_DONE"
