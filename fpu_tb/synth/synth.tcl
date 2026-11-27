# out-of-context synth of one module : vivado -mode batch -source synth.tcl -tclargs <top>
set top [lindex $argv 0]
read_verilog alpha_fp.v
synth_design -top $top -part xczu3eg-sbva484-1-e -mode out_of_context -flatten_hierarchy rebuilt
create_clock -period 10.0 -name clk [get_ports clk]
# time the port -> first-register paths too (operands arrive from flops)
set_input_delay -clock clk 0.0 [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay -clock clk 0.0 [get_ports -filter {DIRECTION == OUT}]
report_utilization -file ${top}_util.rpt
report_timing_summary -max_paths 5 -file ${top}_timing.rpt
report_timing -max_paths 3 -nworst 1 -file ${top}_paths.rpt
report_timing -from [get_ports -filter {DIRECTION == IN && NAME != clk}] -max_paths 1 -file ${top}_in.rpt
