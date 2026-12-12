# Invoke in an isolated output directory, without opening a hardware manager.
if {[version -short] ne "2022.2"} {error "Vivado 2022.2 required"}
set_param general.maxThreads 2
set here [file normalize [file dirname [info script]]]
set demo [file dirname $here]
set ip [file dirname $demo]
set width [lindex $argv 0]
if {$width ni {14 24}} {error "Only 14 and 24-bit ROMs are defined"}
foreach f [concat [glob $ip/rtl/*.v] $demo/common/demo_bridge.v $here/fft_probe.v] {
    read_verilog $f
}
read_xdc $demo/common/board.xdc
synth_design -top fft_probe_top -part xc7a35tfgg484-2 -generic W=$width -include_dirs [list $ip/rtl/include $here] -max_dsp 84
report_utilization -file synth.rpt
opt_design
place_design
if {[get_property SLACK [get_timing_paths -max_paths 1]] < 0.5} {phys_opt_design}
route_design
report_utilization -file utilization.rpt
report_timing_summary -report_unconstrained -file timing.rpt
report_route_status -file routing.rpt
report_drc -file drc.rpt
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "FFT_TIMING width=$width WNS=$wns WHS=$whs"
if {$wns eq "" || $whs eq "" || $wns<0 || $whs<0} {error "timing failed"}
write_bitstream -force fft_w$width.bit
puts "FFT_OK width=$width"
exit 0
