proc _env {name default} {
    if {[info exists ::env($name)]} {
        return $::env($name)
    } else {return $default}
}

proc _read_cell_list {f} {
    set fh [open $f];
    set l [split [string trim [read $fh]] "\n"];
    close $fh;
    return [lsort -unique [lsearch -all -inline -not -regexp $l {^\s*(#|$)}]]
}

#1. Project
set REPO_ROOT [_env REPO_ROOT ~/Projects/TPU_ASIC]
set PD_ROOT [_env PD_ROOT $REPO_ROOT/pd]
set RUN_DIR [_env RUN_DIR $PD_ROOT/runs/default]
set RESULTS $RUN_DIR/results
set REPORTS $RUN_DIR/reports
file mkdir $RESULTS $REPORTS
set DESIGN npu_tile

#2. PDK
set PDK_ROOT [_env PDK_ROOT ~/.ciel]
set PDK      [_env PDK sky130A]
set SCL sky130_fd_sc_hd
set SCL_DIR  [_env LIB_DIR $PDK_ROOT/$PDK/libs.ref/$SCL]
set TECH_DIR [_env TECH_DIR $PDK_ROOT/$PDK/libs.tech]

set CORNERS {tt ss ff}

set SRAM_MACRO sram_1rw1r_32_256_8_sky130
array set SRAM_LIB {
    tt sram_1rw1r_32_256_8_sky130_TT_1p8V_25C.lib
    ff sram_1rw1r_32_256_8_sky130_FF_1p8V_25C.lib
    ss sram_1rw1r_32_256_8_sky130_FF_1p8V_25C.lib
}
foreach c $CORNERS {
    set SRAM_LIB($c) "$PDK_ROOT/$PDK/libs.ref/sky130_sram_macros/lib/${SRAM_MACRO}_[string toupper $c]_1p8V_25C.lib"
}

array set LIB {
    tt sky130_fd_sc_hd__tt_025C_1v80.lib
    ss sky130_fd_sc_hd__ss_100C_1v60.lib
    ff sky130_fd_sc_hd__ff_n40C_1v95.lib
}
foreach c $CORNERS {
    set LIB($c) $SCL_DIR/lib/$LIB($c)
}

set DRIVING_CELL   "${SCL}__inv_2"
set OUTPUT_LOAD 0.033442          


set PNR_DONT_USE [_read_cell_list $TECH_DIR/openlane/$SCL/drc_exclude.cells]

#3. Design
set NPU_PERIOD 10