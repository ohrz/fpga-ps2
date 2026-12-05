#-----------------------------------------------------------------------------
# File       : Makefile
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# Dispatcher of fpga-ps2: PLATFORM=<platform> FLOW=<flow> [TOPLEVEL=<design>] make <action>
# sends <action> to Makefiles/<flow>/Makefile. The flows vivado, kernel, boot and rootfs are the
# flows of the base system. If firmware/recomp/mk/<flow>.mk exists, make reads it after the flow
# Makefile (extensions of fpga-ps2). Without FLOW: help, checkouts, test, lab.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

.DEFAULT_GOAL := help
FLOWS			:= $(patsubst Makefiles/%/Makefile,%,$(wildcard Makefiles/*/Makefile))
FLOW_ACTIONS	:= create build xsa-export launch setup checkout patch collect	\
				   copy clean system-dts package write uenv install tftpboot tftp-copy	\
				   tools check autotests homebrew gsreplay sim gs-stats synth-ooc synth-perf mutate board-stage board-collect gsplay gs-board-stage relink

# the lab addresses (make lab, lab.local.mk overrides them)
-include firmware/common/lab.mk

.PHONY: help checkouts test lab sim-perf $(FLOW_ACTIONS)

# Standalone NVC checks do not need the external runtime.
PERF_OUT ?= firmware/build/gs-perf-$(shell date +%Y%m%d-%H%M%S)
PERF_ARGS ?=

sim-perf:
	@test "$(FLOW)" = recomp -a "$(PLATFORM)" = zcu106 || { echo 'Use PLATFORM=zcu106 FLOW=recomp make sim-perf'; exit 1; }
	python3 firmware/recomp/scripts/gs-perf-sim.py --out "$(PERF_OUT)" $(PERF_ARGS)

help:
ifneq ($(FLOW),)
	@$(MAKE) -s -f Makefiles/$(FLOW)/Makefile help
else
	@echo 'Usage: PLATFORM=<platform> FLOW=<flow> [TOPLEVEL=<design>] make <action>'
	@echo '       FLOW=<flow> make help     actions and variables of one flow'
	@echo ''
	@echo '  vivado     create build xsa-export launch clean            (base system)'
	@echo '  kernel     build checkout patch collect clean              (base system)'
	@echo '  boot       copy clean                                      (base system)'
	@echo '  rootfs     build package clean                             (base system)'
	@echo '  netboot    uenv install tftpboot tftp-copy clean           (fpga-ps2)'
	@echo '  recomp     tools build check autotests homebrew gsreplay sim gs-stats synth-ooc synth-perf mutate board-stage board-collect gsplay gs-board-stage relink clean (fpga-ps2)'
	@echo ''
	@echo '  Without FLOW: checkouts (all clones of firmware/recomp/checkouts.txt),'
	@echo '                test (self-check without hardware), lab (addresses of the lab)'
	@echo '  Vivado version from XILINX_VIVADO (source <Xilinx>/<version>/Vivado/settings64.sh).'
endif

checkouts:
	firmware/recomp/scripts/checkout.sh --all

test:
	firmware/recomp/scripts/selfcheck.sh

lab:
	@$(foreach v,$(sort $(filter LAB_%,$(.VARIABLES))),printf '%-26s %s\n' '$(v)' '$($(v))';)

$(FLOW_ACTIONS):
	@test -n "$(FLOW)" -a -f Makefiles/$(FLOW)/Makefile || { echo "FLOW must be one of: $(FLOWS)"; exit 1; }
	$(MAKE) -f Makefiles/$(FLOW)/Makefile $(addprefix -f ,$(wildcard firmware/recomp/mk/$(FLOW).mk)) $@

# Makefile ends here
