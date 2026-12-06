# Run from repository root with: vivado -mode batch -source bench/vivado/xfft_sim.tcl
create_project -force bench build/vivado -part xc7a35tcpg236-1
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
generate_target simulation [get_ips xfft_ref]
add_files -fileset sim_1 bench/vivado/xfft_tb.sv
set_property top xfft_tb [get_filesets sim_1]
set_property xsim.simulate.runtime all [get_filesets sim_1]
set_property -name {xsim.simulate.xsim.more_options} -value "-testplusarg ROOT=[file normalize .]" -objects [get_filesets sim_1]
launch_simulation
close_sim
