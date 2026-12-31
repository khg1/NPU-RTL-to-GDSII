# Verilator flow. Run from this directory: the RTL and testbenches load
# ../LUT/lut/* relative to it.
#
#   make tb_systolic | tb_vector | tb_npu | tb_tile | tb_all
#   make lint               # static lint of the npu_tile PD top
#
# Testbench parameters can be overridden, e.g. the original 8x8 config:
#   make tb_npu TB_PARAMS="-GGRID_DIM=8 -GDATA_WIDTH=32"

SHELL		:= /bin/bash
.SHELLFLAGS	:= -o pipefail -c

VERILATOR	= verilator
# --timing: testbench delays / event controls; --assert: run SVA
VFLAGS		= --binary --timing --assert -j 0 \
		  --timescale 1ns/1ps -Wno-fatal \
		  -I../rtl -I../LUT/lut
TB_PARAMS	?=

# Race-free copy of the PDK's OpenRAM model (see the header of the file)
SRAM_MODEL	= models/sram_1rw1r_32_256_8_sky130.v

#=========== module-level testbenches (plain SV, no UVM) ===========
SYSTOLIC_RTL = ../rtl/shift_register.sv \
               ../rtl/processing_element.sv \
               ../rtl/systolic_array.sv
VECTOR_RTL   = ../rtl/vector_unit.sv \
               ../sva/vector_unit_sva.sv
NPU_RTL      = $(SYSTOLIC_RTL) $(VECTOR_RTL) \
               ../rtl/activation_unit.sv \
               ../rtl/npu_core.sv
TILE_RTL     = ../rtl/dma_pkg.sv \
               $(wildcard ../rtl/cdc/*.sv) \
               ../rtl/clock_gate.sv \
               $(NPU_RTL) \
               ../rtl/dma_axi_slave.sv \
               ../rtl/dma_engine.sv \
               ../rtl/dma_controller.sv \
               ../rtl/npu_tile.sv \
               $(SRAM_MODEL)
REF_PKG      = ../tb/npu_ref_pkg.sv

.PHONY: all clean lint tb_systolic tb_vector tb_npu tb_tile tb_all

all: tb_all

# $(call run_tb,<top>,<short name>,<sources>)
define run_tb
	@echo "COMPILING $(1)"
	$(VERILATOR) $(VFLAGS) $(TB_PARAMS) --top-module $(1) -Mdir obj_$(2) -o sim_$(2) \
		$(3) ../tb/$(1).sv 2>&1 | tee compile_$(2).log
	@echo "RUNNING $(1)"
	./obj_$(2)/sim_$(2) 2>&1 | tee sim_$(2).log
endef

tb_systolic:
	$(call run_tb,tb_systolic,systolic,$(SYSTOLIC_RTL))

tb_vector:
	$(call run_tb,tb_vector_unit,vector,$(VECTOR_RTL))

tb_npu:
	$(call run_tb,tb_npu_core,npu,$(NPU_RTL) $(REF_PKG))

tb_tile:
	$(call run_tb,tb_npu_tile,tile,$(TILE_RTL) $(REF_PKG))

tb_all: tb_systolic tb_vector tb_npu tb_tile

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --timescale 1ns/1ps \
		-I../rtl -I../LUT/lut --top-module npu_tile $(TILE_RTL) 2>&1 | tee lint.log

clean:
	rm -rf obj_* *.log
