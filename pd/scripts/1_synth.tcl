proc checkpoint {name} {
    puts "\nPaused at: $name"
    puts -nonewline "Press Enter to resume..."
    flush stdout
    gets stdin _
}

source $::env(PD_ROOT)/config/common.tcl
source $PD_ROOT/config/synth.tcl

#0. Load the std-cell and SRAM liberty as blackbox
yosys read_liberty -lib -ignore_miss_dir -setattr blackbox $LIB(tt)
yosys read_liberty -lib $SRAM_LIB(tt)

#1. Read and elaborate
yosys read_slang --top $DESIGN {*}$RTL_FILES
yosys hierarchy -check -top $DESIGN

# checkpoint "after elaboration"

#2. Generic synthesis
yosys synth -top $DESIGN
yosys tee -o $REPORTS/1_synth_generic.stat stat

# checkpoint "after generic synthesis"

#3. Technology mapping
set dont_use_args {}
foreach c $DONT_USE { lappend dont_use_args -dont_use $c }

yosys dfflibmap -liberty $SYNTH_LIB {*}$dont_use_args
yosys opt -purge

set constr $RESULTS/abc.constr
set fh [open $constr w]
puts $fh "set_driving_cell $DRIVING_CELL"
puts $fh "set_load [expr {$OUTPUT_LOAD * 1000.0}]"
close $fh
set abc_args [list -D [expr {int($NPU_PERIOD * 1000.0)}] -liberty $SYNTH_LIB \
    -constr $constr {*}$dont_use_args]
if {$SYNTH_STRATEGY eq "delay"} {
    set abc_script $RESULTS/abc_delay.abc
    set fh [open $abc_script w]
    puts $fh "&get -n\n&st\n&dch\n&nf"
    for {set i 0} {$i < 5} {incr i} {
        puts $fh "&st\n&syn2\n&if -g -K 6\n&synch2\n&nf"
    }
    puts $fh "&put\nbuffer -c -N 10\ntopo\nstime -c\nupsize -c\ndnsize -c"
    close $fh
    lappend abc_args -script $abc_script
}
yosys abc {*}$abc_args

# checkpoint "after tech mapping"

#4. Clean-up
yosys setundef -zero
yosys splitnets
yosys opt_clean -purge

yosys hilomap -singleton -hicell $TIE_CELL HI -locell $TIE_CELL LO
yosys insbuf -buf {*}[list $MIN_BUF_CELL A X]
yosys opt_clean -purge

# checkpoint "after clean-up"

#5. Sanity
yosys check -assert -mapped
yosys tee -o $REPORTS/1_synth.stat stat -liberty $LIB(tt)

#6. Output
yosys write_verilog -noattr -noexpr -nohex -nodec $RESULTS/1_synth.v
puts "== wrote $RESULTS/1_synth.v"