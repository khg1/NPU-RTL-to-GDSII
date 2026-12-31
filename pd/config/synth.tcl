#synthesis strategy
set SYNTH_STRATEGY [_env SYNTH_STRATEGY area]    ;# use area for default abc script

#technology mapping
set SYNTH_LIB $LIB(ss)

set TIE_CELL       "${SCL}__conb_1"
set MIN_BUF_CELL   "${SCL}__buf_2"

set DONT_USE [lsort -unique [concat $PNR_DONT_USE [_read_cell_list $TECH_DIR/openlane/$SCL/no_synth.cells]]]

set RTL_FILES [list \
    $REPO_ROOT/rtl/activation_unit.sv \
    $REPO_ROOT/rtl/clock_gate.sv \
    $REPO_ROOT/rtl/dma_axi_slave.sv \
    $REPO_ROOT/rtl/dma_controller.sv \
    $REPO_ROOT/rtl/dma_engine.sv \
    $REPO_ROOT/rtl/dma_pkg.sv \
    $REPO_ROOT/rtl/npu_core.sv \
    $REPO_ROOT/rtl/npu_tile.sv \
    $REPO_ROOT/rtl/processing_element.sv \
    $REPO_ROOT/rtl/shift_register.sv \
    $REPO_ROOT/rtl/systolic_array.sv \
    $REPO_ROOT/rtl/vector_unit.sv \
    $REPO_ROOT/rtl/cdc/async_fifo.sv \
    $REPO_ROOT/rtl/cdc/dual_RAM.sv \
    $REPO_ROOT/rtl/cdc/read_handler.sv \
    $REPO_ROOT/rtl/cdc/reset_sync.sv \
    $REPO_ROOT/rtl/cdc/write_handler.sv]