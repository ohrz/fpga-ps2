#-----------------------------------------------------------------------------
# File       : kernel.mk
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# Extension of the kernel flow of the base system. The dispatcher (Makefile) reads this file after
# Makefiles/kernel/Makefile: make -f Makefiles/kernel/Makefile -f firmware/recomp/mk/kernel.mk.
# It adds the kernel fragments of the board profile (RECOMP_KERNEL_FRAGMENTS) to the fragments
# of the base system. The kernel flow uses KERNEL_FRAGMENTS only in recipes, thus the addition has
# an effect. A direct call of make -f Makefiles/kernel/Makefile does not read this file.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

KERNEL_FRAGMENTS	+= $(RECOMP_KERNEL_FRAGMENTS)

# kernel.mk ends here
