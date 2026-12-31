source $::env(PD_ROOT)/scripts/sta_common.tcl
set stage $::env(STA_STAGE)
set out $REPORTS/sta_$stage

#1. Design Load
sta_load $stage

#2. Constraint Check
check_setup -verbose > $out.check_setup.rpt

#3. Timing Summary
proc viol_count {view kind group} {
    set count 0

    foreach path [find_timing_paths -path_delay $kind -scenes $view \
        -slack_max 0 -group_path_count 100000 -endpoint_path_count 1 \
        -path_group $group -from [get_clocks $group] -to [get_clocks $group]] {
            if {[get_property $path slack] < 0} {
                incr count
            }
        }
    return $count
}
set fh [open $out.summary.rpt w]

foreach {g g_T} $groups {
    puts $fh [format "%-8s %-8s %9s %9s %6s | %9s %9s %6s" \
                view group setupWNS setupTNS #viol holdWNS holdTNS #viol]
    puts $fh [string repeat - 70]
    set worst_setup {"" 1e9}
    set worst_hold {"" 1e9}
    foreach v $views {
        set ws [wns max $v $g]
        set wh [wns min $v $g]
        puts $fh [format "%-8s %-8s %9.3f %9.3f %6d | %9.3f %9.3f %6d" \
                    $v $g $ws [tns max $v $g] [viol_count $v max $g] $wh [tns min $v $g] [viol_count $v min $g]]
        if {$ws < [lindex $worst_setup 1]} { set worst_setup [list $v $ws] }
        if {$wh < [lindex $worst_hold 1]} { set worst_hold [list $v $wh]}
    }
    puts $fh [string repeat - 70]
    puts $fh "worst setup view for path group $g: [lindex $worst_setup 0]  ([format %.3f [lindex $worst_setup 1]] ns)"
    puts $fh "worst hold  view for path group $g: [lindex $worst_hold 0]  ([format %.3f [lindex $worst_hold 1]] ns)"
    set fmax [expr {1000.0 / ($g_T - [lindex $worst_setup 1])}]
    puts $fh [format "%s: clock period %.2f ns -> achievable fmax at worst view ~ %.1f MHz" \
        $g $g_T $fmax]
}

puts $fh "\nAdditional timing checks"
puts $fh [string repeat - 60]

puts $fh [format "%-3s %-12s %-3s %9s %10s %6s" \
    view check type WNS TNS viol]

foreach v $views {
    foreach kind {max min} {
        report_subset $fh $out $v reset $kind -path_group asynchronous
        report_subset $fh $out $v axi_in $kind -from [get_clocks vclk] -to [get_clocks aclk]
        report_subset $fh $out $v axi_out $kind -from [get_clocks aclk] -to [get_clocks vclk]
        report_subset $fh $out $v axi_r2r $kind -from [get_clocks aclk] -to [get_clocks aclk] -path_group aclk
        report_subset $fh $out $v npu_r2r $kind -from [get_clocks clk] -to [get_clocks clk] -path_group clk
    }
    report_subset $fh $out $v fifo_write max -from [get_clocks aclk] -to $wptr_stage1_D
    report_subset $fh $out $v fifo_read max -from [get_clocks clk] -to $rptr_stage1_D
}

#4. Electrical DRV
report_check_types -violators -max_capacitance -max_fanout -max_slew \
    -min_pulse_width -min_period > $out.drv.rpt

puts $fh [format "DRV violations: max-slew %d max-cap %d max-fanout %d" \
            [sta::max_slew_violation_count] [sta::max_capacitance_violation_count] \
            [sta::max_fanout_violation_count]]
close $fh

#5. Detailed path reports
set field {slew capacitance input_pin fanout net}

report_checks -from [get_clocks aclk] -to [get_clocks clk] -path_delay max \
    -group_path_count 20 -format full_clock_expanded -fields $field -digits 3 \
    > $out.cdc_axi_to_npu.rpt

report_checks -from [get_clocks clk] -to [get_clocks aclk] -path_delay max \
    -group_path_count 20 -format full_clock_expanded -fields $field -digits 3 \
    > $out.cdc_npu_to_axi.rpt

puts [exec cat $out.summary.rpt]