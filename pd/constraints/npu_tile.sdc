set AXI_T $::AXI_PERIOD
set NPU_T $::NPU_PERIOD

#1. clocks
create_clock -name aclk -period $AXI_T [get_ports aclk] 
create_clock -name clk -period $NPU_T [get_ports clk]
# virtual clock for I/O budgeting
create_clock -name vclk -period $AXI_T

set_clock_groups -asynchronous -group [get_clocks aclk] -group [get_clocks clk] -allow_paths

# AXI clock
set_clock_uncertainty -setup 0.50 [get_clocks aclk]
set_clock_uncertainty -hold 0.10 [get_clocks aclk]

# NPU clock
set_clock_uncertainty -setup 0.25 [get_clocks clk]
set_clock_uncertainty -hold 0.10 [get_clocks clk]

# Virutal I/O clock
set_clock_uncertainty -setup 0.50 [get_clocks vclk]
set_clock_uncertainty -hold 0.10 [get_clocks vclk]

set_clock_transition 0.15 [get_clocks {aclk clk}]

#2. I/O budget
set IN_MAX [expr {0.20*$AXI_T}]
set IN_MIN 0.0

set OUT_MAX [expr {0.20*$AXI_T}]
set OUT_MIN -0.2

set data_inputs {}
set exclusion_ports {aclk clk rst_n}
foreach p [all_inputs] {
    if {[get_name $p] in $exclusion_ports} {continue}
    lappend data_inputs $p
}

set_input_delay -max $IN_MAX -clock vclk $data_inputs
set_input_delay -min $IN_MIN -clock vclk $data_inputs

set_output_delay -max $OUT_MAX -clock vclk [all_outputs]
set_output_delay -min $OUT_MIN -clock vclk [all_outputs]

#3. Environment
set_driving_cell -lib_cell $::DRIVING_CELL -pin Y $data_inputs
set_driving_cell -lib_cell $::DRIVING_CELL -pin Y [get_ports rst_n]

set_load -pin_load $::OUTPUT_LOAD [all_outputs]

#4. DRV
set_max_fanout  10 [current_design]
set_max_transition 0.75 [current_design]

#5. OCV
set_timing_derate -early 0.95
set_timing_derate -late 1.05

proc get_sync_d_pins {pattern} {
    set nets [get_nets -hierarchical $pattern]
    set drivers [get_pins -of_objects $nets -filter "direction == output"]
    set flops [get_cells -of_objects $drivers]
    return [get_pins -of_objects $flops -filter "name == D"]
}

#6. CDC
set wptr_stage1_D [get_sync_d_pins {*cmd_fifo_inst*q_wptr_gray*}]
set rptr_stage1_D [get_sync_d_pins {*cmd_fifo_inst*q_rptr_gray*}]

set_false_path -hold -from [get_clocks aclk] -to [get_clocks clk]
set_false_path -hold -from [get_clocks clk] -to [get_clocks aclk]

set_max_delay $AXI_T -ignore_clock_latency -from [get_clocks aclk] -to $wptr_stage1_D
set_max_delay $NPU_T -ignore_clock_latency -from [get_clocks clk] -to $rptr_stage1_D

#7. Reset Handling
set_false_path -from [get_ports rst_n]