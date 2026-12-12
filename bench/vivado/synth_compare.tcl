# Run from repository root with: vivado -mode batch -source bench/vivado/synth_compare.tcl
set root [file normalize [file join [file dirname [info script]] ../..]]
set rpt_dir "$root/build/synth_reports"
file mkdir $rpt_dir
set part "xc7a35tcpg236-1"

proc synth_rtl_ooc {name top_mod clk_port rtl_files inc_dirs generics rpt_dir part} {
    create_project -in_memory -part $part
    read_verilog $rtl_files
    set cmd [list synth_design -top $top_mod -part $part -mode out_of_context]
    if {[llength $inc_dirs] > 0} {
        lappend cmd -include_dirs $inc_dirs
    }
    foreach g $generics {
        lappend cmd -generic $g
    }
    eval $cmd
    create_clock -period 10.0 [get_ports $clk_port]
    report_utilization -file "$rpt_dir/${name}_util.rpt"
    report_timing_summary -delay_type min_max -max_paths 3 -file "$rpt_dir/${name}_timing.rpt"
    close_project
}

set ssr_files [lsort [glob "$root/rtl/*.v"]]
set inc_dirs  [list "$root/rtl/include"]

# With no arguments run all configurations. Subsets allow a quick recheck.
if {!$argc} {set argv {ssr_cordic ssr_dsp ssr_dsp3 ssr_buffered reference}}
foreach {name arch buffered} {ssr_cordic 0 0 ssr_dsp 1 0 ssr_dsp3 2 0 ssr_buffered 2 1} {
    if {$name ni $argv} {continue}
    synth_rtl_ooc $name fft_ssr_axis_top clk $ssr_files $inc_dirs \
        [list N_LOG2=7 P_LOG2=0 W_IN=14 ITER=22 W_FRAC=5 TW_ARCH=$arch TW_W=25 OUT_REORDER=1 FRAME_BUFFER_EN=$buffered] $rpt_dir $part
}
if {"reference" ni $argv} {puts "SYNTH_COMPARE_DONE"; return}
# 3. MATLAB R2025a HDL Coder FFT (hdlfft)
set hdl_files [lsort [glob "$root/build/hdlcoder/fftbench/*.v"]]
synth_rtl_ooc "hdl_coder" "hdlfft" "clk" $hdl_files {} {} $rpt_dir $part

# 4. Xilinx Vivado XFFT v9.1 (N=128, pipelined_streaming_io, 14-bit in, 24-bit phase, unscaled)
create_project -force xfft_ooc "$root/build/vivado_ooc" -part $part
create_ip -name xfft -vendor xilinx.com -library ip -version 9.1 -module_name xfft_ref
set_property -dict [list \
    CONFIG.transform_length 128 \
    CONFIG.implementation_options pipelined_streaming_io \
    CONFIG.input_width 14 \
    CONFIG.phase_factor_width 24 \
    CONFIG.scaling_options unscaled \
    CONFIG.rounding_modes convergent_rounding \
    CONFIG.output_ordering natural_order \
    CONFIG.throttle_scheme nonrealtime \
] [get_ips xfft_ref]
generate_target synthesis [get_ips xfft_ref]
synth_ip [get_ips xfft_ref]
set dcp [lindex [glob -nocomplain "$root/build/vivado_ooc/xfft_ooc.gen/sources_1/ip/xfft_ref/*.dcp" "$root/build/vivado_ooc/xfft_ooc.srcs/sources_1/ip/xfft_ref/*.dcp"] 0]
if {$dcp eq ""} {
    error "Could not locate synthesized xfft_ref.dcp"
}
open_checkpoint $dcp
create_clock -period 10.0 [get_ports aclk]
report_utilization -file "$rpt_dir/xilinx_xfft_util.rpt"
report_timing_summary -delay_type min_max -max_paths 3 -file "$rpt_dir/xilinx_xfft_timing.rpt"
close_design
close_project
puts "SYNTH_COMPARE_DONE"
