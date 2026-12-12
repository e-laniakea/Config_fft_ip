# Same part, top and clock as bench/vivado/synth_default.tcl, isolated reports.
if {[version -short] ne "2022.2"} {error "Vivado 2022.2 required"}
set_param general.maxThreads 2
set here [file normalize [file dirname [info script]]]
set ip [file dirname [file dirname $here]]
set width [lindex $argv 0]
if {$width ni {14 24}} {error "expected 14 or 24"}
foreach f [lsort [glob $ip/rtl/*.v]] {read_verilog $f}
synth_design -part xc7a200tsbg484-1 -top fft_ssr_axis_top -mode out_of_context -include_dirs [list $ip/rtl/include] -generic W_IN=$width
create_clock -name clk -period 10.000 [get_ports clk]
report_utilization -file util.rpt
report_timing_summary -delay_type min_max -max_paths 3 -file timing.rpt
check_timing -file check.rpt
close_project
puts "FFT_OOC_OK width=$width"
exit 0
