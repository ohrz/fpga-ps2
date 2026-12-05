#-----------------------------------------------------------------------------
# File       : Makefile
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2023-12-20
#-----------------------------------------------------------------------------
# Description:
# FLOW=vivado: Vivado project from firmware/targets/<platform>/scripts/<version>/<design>.tcl,
# bitstream (+ .bit.bin on SoC boards), XSA export, overlay from dts/overlay/<design>.dtsi.
#-----------------------------------------------------------------------------
# Copyright (c) 2021-2026 by OHRZ
#-----------------------------------------------------------------------------

#-----------------------------------------------------------------------------
# Board profile, supported platforms, Vivado version (Makefiles/common.mk)
#-----------------------------------------------------------------------------
include $(dir $(lastword $(MAKEFILE_LIST)))../common.mk

# parallel synthesis/implementation runs of build
VIVADO_JOBS			?= 16

# common Tcl scripts and BIFs (firmware/common/scripts, seen from the hw directory)
COMMON_SCRIPTS		:= ../../../../common/scripts
include firmware/common/checkouts.mk
# board profile (platform.mk): PLATFORM_ARCH zynq|zynqmp (bootgen, .bit.bin) or pcie (.bit only),
# VIVADO_XSA_EXPORT_ARGS (--fixed: XSA without bitstream), VIVADO_IP_DIRS (copied next to the
# project), VIVADO_SETUP_VIVADO_LIBRARY (make setup clones the Digilent vivado-library)
BOOTGEN_ARCH		:= $(PLATFORM_ARCH)
XSA_EXPORT_ARGS		:= $(VIVADO_XSA_EXPORT_ARGS)

# project targets need TOPLEVEL (create and clean remove hw/$(TOPLEVEL))
ifneq ($(filter create build xsa-export overlay clean,$(MAKECMDGOALS)),)
ifeq ($(strip $(TOPLEVEL)),)
$(error	"TOPLEVEL is not set, e.g. TOPLEVEL=$(PLATFORM)_vitis_platform_dma")
endif
endif

#-----------------------------------------------------------------------------
# Help
#-----------------------------------------------------------------------------
.PHONY: help clean

help::
	@echo 'FLOW=vivado: Vivado projects from firmware/targets/<platform>/scripts/<version>/<design>.tcl'
	@echo ''
	@echo '  PLATFORM=<platform> TOPLEVEL=<design> FLOW=vivado make <action>'
	@echo '    create      project in firmware/build/<platform>/<version>/hw/<design> (removes it first)'
	@echo '    build       synthesis + implementation, hw/bins/<design>.bit (+ .bit.bin on SoC boards)'
	@echo '    xsa-export  hw/<design>.xsa'
	@echo '    overlay     hw/overlay/<design>.dtbo from dts/overlay/<design>.dtsi (C preprocessor + dtc -@)'
	@echo '    launch      Vivado GUI in the hw directory'
	@echo '    setup       Digilent vivado-library in _Checkouts (boards with VIVADO_SETUP_VIVADO_LIBRARY)'
	@echo '    clean       remove the project hw/<design> (bins/, overlay/ and the XSA stay)'
	@echo ''
	@echo '  VIVADO_JOBS=<n>   parallel runs of build (default $(VIVADO_JOBS))'
	@echo '  platforms: $(SUPPORTED_PLATFORMS)'

#-----------------------------------------------------------------------------
# Remove the Vivado project of TOPLEVEL (the bitstreams in hw/bins, the overlays and the XSA stay)
#-----------------------------------------------------------------------------
clean:
	rm -rf firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/$(TOPLEVEL)

#-----------------------------------------------------------------------------
# Launch vivado
#-----------------------------------------------------------------------------
launch:
	@$(ECHO) "Launch VIVADO "$(VIVADO_VER)
	mkdir -p firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw
	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw; vivado -verbose &

#-----------------------------------------------------------------------------
# Create Vivado project
#-----------------------------------------------------------------------------
create:
	@$(ECHO) "Create Vivado "$(VIVADO_VER)" Project "
	@$(ECHO) "Platform "$(PLATFORM)
        # clean before build
	rm -rf firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/$(TOPLEVEL)

        # create directory for Vivado PRJ
	mkdir -p firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw

#	the project scripts reference $origin_dir/../../constraints and the board files from here
	cp -r firmware/targets/$(PLATFORM)/board_files firmware/build/$(PLATFORM)/
	cp -r firmware/targets/$(PLATFORM)/constraints firmware/build/$(PLATFORM)/

ifneq ($(VIVADO_IP_DIRS),)
	cp -r $(addprefix firmware/targets/$(PLATFORM)/,$(VIVADO_IP_DIRS))  firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/
endif

	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw; vivado -mode batch -notrace -source ../../../../targets/$(PLATFORM)/scripts/$(VIVADO_VER)/$(TOPLEVEL).tcl -tclargs $(PLATFORM)

#-----------------------------------------------------------------------------
# Build Vivado project
#-----------------------------------------------------------------------------
build:
	@$(ECHO) "Build Vivado "$(VIVADO_VER)" project "

	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw; vivado -mode batch -notrace -source $(COMMON_SCRIPTS)/build-vivado-project.tcl -tclargs --project_name $(TOPLEVEL) --jobs $(VIVADO_JOBS)

	mkdir -p firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins

	# the full bitstream of impl_1 (exactly one; partial bitstreams of DFX designs are left out)
	@set -e; bits=$$(ls firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/$(TOPLEVEL)/$(TOPLEVEL).runs/impl_1/*.bit | grep -v '_partial\.bit$$');	\
	[ "$$(echo $$bits | wc -w)" = 1 ] || { echo "ERROR: expected one full bitstream in impl_1, found: $$bits"; exit 1; };	\
	echo "cp $$bits -> hw/bins/design_1_wrapper.bit";										\
	cp $$bits firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/design_1_wrapper.bit
	
ifeq ($(PLATFORM_ARCH),pcie)
#	PCIe cards: no .bit.bin, bootgen and fpgautil are for the SoC boards
	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/; mv design_1_wrapper.bit     $(TOPLEVEL).bit
else
	# copy scripts
	cp firmware/common/scripts/convert_bit2bin_$(BOOTGEN_ARCH).bif firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/convert_bit2bin.bif

	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/; bootgen -w -arch $(BOOTGEN_ARCH) -image convert_bit2bin.bif -process_bitstream bin

# 	rename .bit and bit files
	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/; mv design_1_wrapper.bit.bin $(TOPLEVEL).bit.bin
	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/bins/; mv design_1_wrapper.bit     $(TOPLEVEL).bit
endif

#-----------------------------------------------------------------------------
# Export XSA
#-----------------------------------------------------------------------------
xsa-export:
	@$(ECHO) "Exporting XSA file from vivado project"
	cd firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw; vivado -mode batch -notrace -source $(COMMON_SCRIPTS)/export-xsa-from-vivado.tcl -tclargs --project_name $(TOPLEVEL) $(XSA_EXPORT_ARGS)
	@$(ECHO) "XSA: firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/$(TOPLEVEL).xsa"

#-----------------------------------------------------------------------------
# Build overlay DTS
#-----------------------------------------------------------------------------
overlay:
	@$(ECHO) "Creating overlay for "$(TOPLEVEL)

	mkdir -p firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/overlay

	# create overlay
	firmware/common/scripts/dtc-overlay.sh -@ firmware/targets/$(PLATFORM)/dts/overlay/$(TOPLEVEL).dtsi firmware/build/$(PLATFORM)/$(VIVADO_VER)/hw/overlay/$(TOPLEVEL).dtbo

setup:
	@$(ECHO) "Some setup for "$(TOPLEVEL)
ifneq ($(VIVADO_SETUP_VIVADO_LIBRARY),)
#	Digilent vivado-library (firmware/common/checkouts.txt), needed by some projects
	$(CHECKOUT_SH) vivado-library
endif

# Makefile ends here
