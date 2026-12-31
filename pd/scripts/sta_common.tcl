source $::env(PD_ROOT)/config/common.tcl
source $PD_ROOT/config/sta.tcl

proc sta_load {stage} {
    global RESULTS DESIGN SDC_FILE CORNERS RC_CORNERS LIB SRAM_LIB
    global views view_pvt view_rc groups
    global AXI_PERIOD NPU_PERIOD
    set_cmd_units -time ns -capacitance pF -resistance kOhm -power mW

    set views {}
    set groups [list aclk $AXI_PERIOD clk $NPU_PERIOD]
    if {$stage eq "synth"} {
        set netlist $RESULTS/1_synth.v
        foreach p $CORNERS {
            lappend views $p
            set view_pvt($p) $p
        }
    }
    foreach v $views {
        read_liberty $LIB($v)
        read_liberty $SRAM_LIB($v)
    }
    read_verilog $netlist
    link_design $DESIGN

    foreach v $views {
        define_scene $v -liberty [list $LIB($v) $SRAM_LIB($v)]
    }

    read_sdc $SDC_FILE

    set ::sta_recovery_removal_checks_enabled 1
}

proc report_subset {fh out view name kind args} {
    set opts [list -scenes $view -path_delay $kind \
        -endpoint_path_count 1 {*}$args]

    set paths [find_timing_paths {*}$opts -group_path_count 100000 \
        -sort_by_slack]

    if {![llength $paths]} {
        puts $fh "$view $name $kind NO PATHS"
        return
    }

    set worst [get_property [lindex $paths 0] slack]
    set total 0.0
    set count 0

    foreach path $paths {
        set slack [get_property $path slack]

        if {$slack < 0} {
            incr count
            set total [expr {$total + $slack}]
        }
    }

    puts $fh [format "%-3s %-12s %-3s %9.3f %10.3f %6d" \
        $view $name $kind $worst $total $count]
    
    report_checks {*}$opts -group_path_count 10 -format full_clock_expanded \
        -fields {slew capacitance input_pin fanout net} -digits 3 \
        > $out.$name.$view.$kind.rpt
}

proc wns {kind {view ""} {group ""}} {
    set args [list -path_delay $kind -group_path_count 1 -endpoint_path_count 1 \
        -sort_by_slack -slack_max 1e30]
    if {$view ne ""} {
        lappend args -scenes $view
    }
    if {$group ne ""} {
        lappend args -path_group $group \
            -from [get_clocks $group] \
            -to [get_clocks $group]
    }
    set pe [lindex [find_timing_paths {*}$args] 0]
    if {$pe eq ""} { return 1e30 }
    return [get_property $pe slack]
}

proc tns {kind {view ""} {group ""}} {
    set args [list -path_delay $kind -group_path_count 100000 -endpoint_path_count 1 \
        -slack_max 0]
    if {$view ne ""} {
        lappend args -scenes $view
    }
    if {$group ne ""} {
        lappend args -path_group $group \
            -from [get_clocks $group] \
            -to [get_clocks $group]
    }
    set t 0.0
    foreach pe [find_timing_paths {*}$args] {
        set t [expr {$t + [get_property $pe slack]}]
    }
    return $t
}
proc drv_violations {} {
    return [expr {[sta::max_slew_violation_count] \
                    + [sta::max_capacitance_violation_count] \
                    + [sta::max_fanout_violation_count]}]
}