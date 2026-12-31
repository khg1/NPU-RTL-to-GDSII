PD_ROOT := $(abspath .)
REPO_ROOT := $(abspath $(PD_ROOT)/..)
TAG ?= default
RUN_DIR := $(PD_ROOT)/runs/$(TAG)
SYNTH_STRATEGY ?= area
.DELETE_ON_ERROR:

export PD_ROOT REPO_ROOT RUN_DIR SYNTH_STRATEGY

STA := sta -no_splash -exit

LOG := $(RUN_DIR)/logs
R := $(RUN_DIR)/results
REP := $(RUN_DIR)/reports
RTL := $(wildcard $(REPO_ROOT)/rtl/*.sv $(REPO_ROOT)/rtl/cdc/*.sv)
LUT := $(wildcard $(REPO_ROOT)/LUT/lut/*.svh)
D := npu_tile
COMMON_CFG := config/common.tcl
SYNTH_CFG := config/synth.tcl
STA_CFG := config/sta.tcl
PHYS_CFG := config/physical.tcl
SDC := constraints/$(D).sdc

define run
	@mkdir -p $(LOG)
	@echo ">>> $(1)"
	@$(2) > $(LOG)/$(1).log 2>&1 < /dev/null || { \
		rc=$$?; \
		echo "Process exited with code $$rc" >> $(LOG)/$(1).log; \
		tail -40 $(LOG)/$(1).log; \
		echo "!!! $(1) failed, log: $(LOG)/$(1).log"; \
		exit $$rc; \
	}
endef

.PHONY: synth sta

synth: $(R)/1_synth.v
$(R)/1_synth.v: $(RTL) $(LUT) \
				$(COMMON_CFG) $(SYNTH_CFG) \
				scripts/1_synth.tcl
	$(call run,1_synth,yosys -c scripts/1_synth.tcl)

sta: $(REP)/sta_synth.summary.rpt
$(REP)/sta_synth.summary.rpt: $(R)/1_synth.v \
							  $(STA_CFG) $(SDC) \
							  scripts/sta.tcl \
							  scripts/sta_common.tcl
	$(call run,1_sta_synth,STA_STAGE=synth $(STA) scripts/sta.tcl)
