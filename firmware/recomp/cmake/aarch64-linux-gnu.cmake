#-----------------------------------------------------------------------------
# File       : aarch64-linux-gnu.cmake
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# CMake toolchain file for the cross-build of ps2-native-recomp for the ZynqMP (Cortex-A53).
# The compiler is clang of the PC. The sysroot is the Ubuntu 24.04 root file system of the board.
# The linker is aarch64-linux-gnu-ld of the Vitis toolchain, because the PC has no ld.lld.
#
# Variables (cmake -D... or environment, -D has priority):
#   RECOMP_SYSROOT   sysroot that firmware/recomp/scripts/sysroot.sh made from the root file system
#   RECOMP_LD        aarch64 linker (aarch64-linux-gnu-ld)
#   RECOMP_CPU       -mcpu value (default cortex-a53)
#   RECOMP_PGO_GEN   clang resource directory with libclang_rt.profile-aarch64.a: an instrumented build for PGO
#                    (firmware/recomp/scripts/pgo-rt.sh makes the directory, KNOWLEDGE K186)
#   RECOMP_PGO_IR    1: RECOMP_PGO_GEN makes an IR level instrumented build (-fprofile-generate, KNOWLEDGE K273).
#                    Its profile gives correct block counts in the unit functions. Default 0: front end (-fprofile-instr-generate)
#   RECOMP_PGO_USE   .profdata file (llvm-profdata merge of the run of an instrumented build): an optimized build.
#                    clang finds the kind of the profile (front end or IR level) in the file
#   RECOMP_RAM_HOST  host address of the guest RAM (0: the guest address is the host address, KNOWLEDGE K238)
#   RECOMP_IMAGE_BASE  address of the program with RECOMP_RAM_HOST (default 0x80000000)
# The environment variable CMAKE_TOOLCHAIN_FILE (CMake 3.21 or newer) applies this file to a CMake
# call that a test script of ps2-native-recomp makes (tests/disc_boot.py).
#
# The build has no wgpu (PS2_WGPU_DIR points to nothing): wgpu needs Vulkan, Metal or D3D12,
# and the Mali-400 has none of these (PLAN D13). The runtime uses its CPU GS.
#
# -ffp-contract=off is necessary. AArch64 always has a fused multiply-add, and clang fuses
# a*b+c by default. A fused result is different from the result of the PS2 vector units.
#
# The programs are not PIE (-fno-pie, -no-pie): this removes one load from each access to a global variable.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

foreach(v RECOMP_SYSROOT RECOMP_LD RECOMP_CPU RECOMP_PGO_GEN RECOMP_PGO_IR RECOMP_PGO_USE)
    if(NOT ${v} AND DEFINED ENV{${v}})
        set(${v} "$ENV{${v}}")
    endif()
endforeach()
if(NOT RECOMP_SYSROOT OR NOT EXISTS "${RECOMP_SYSROOT}/usr/lib/aarch64-linux-gnu/crt1.o")
    message(FATAL_ERROR "RECOMP_SYSROOT=${RECOMP_SYSROOT} is not an aarch64 root file system with libc6-dev")
endif()
if(NOT RECOMP_LD)
    set(RECOMP_LD aarch64-linux-gnu-ld)
endif()
if(NOT RECOMP_CPU)
    set(RECOMP_CPU cortex-a53)
endif()
# RECOMP_RAM_HOST can be 0, thus the test is DEFINED
foreach(v RECOMP_RAM_HOST RECOMP_IMAGE_BASE)
    if(NOT DEFINED ${v} AND DEFINED ENV{${v}})
        set(${v} "$ENV{${v}}")
    endif()
endforeach()
# try_compile uses a new CMake run: give it the same variables
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES RECOMP_SYSROOT RECOMP_LD RECOMP_CPU RECOMP_PGO_GEN RECOMP_PGO_IR RECOMP_PGO_USE RECOMP_RAM_HOST RECOMP_IMAGE_BASE)
# PGO (K186): the instrumented build needs the profile runtime of clang for aarch64. The clang of the PC has only the
# runtime for x86, thus RECOMP_PGO_GEN gives a resource directory with the aarch64 runtime. The program writes the
# profile at its exit into LLVM_PROFILE_FILE. The optimized build reads the merged profile (RECOMP_PGO_USE).
set(RECOMP_PGO_FLAGS "")
set(RECOMP_PGO_LINK "")
if(RECOMP_PGO_GEN AND RECOMP_PGO_USE)
    message(FATAL_ERROR "RECOMP_PGO_GEN and RECOMP_PGO_USE together are not possible")
endif()
if(RECOMP_PGO_GEN)
    if(NOT EXISTS "${RECOMP_PGO_GEN}/lib/linux/libclang_rt.profile-aarch64.a")
        message(FATAL_ERROR "RECOMP_PGO_GEN=${RECOMP_PGO_GEN} has no lib/linux/libclang_rt.profile-aarch64.a")
    endif()
    if(RECOMP_PGO_IR)
        # The IR level profile has a hash of the IR of each function. The instrumented build must have the same
        # PS2_VU_MACRO_INLINE value as the optimized build, else the hash of each unit function is different.
        set(RECOMP_PGO_LINK " -fprofile-generate -resource-dir=${RECOMP_PGO_GEN}")
        set(RECOMP_PGO_FLAGS "${RECOMP_PGO_LINK} -DPS2_VU_MACRO_INLINE=1")
    else()
        set(RECOMP_PGO_FLAGS " -fprofile-instr-generate -resource-dir=${RECOMP_PGO_GEN}")
        set(RECOMP_PGO_LINK "${RECOMP_PGO_FLAGS}")
    endif()
elseif(RECOMP_PGO_USE)
    if(NOT EXISTS "${RECOMP_PGO_USE}")
        message(FATAL_ERROR "RECOMP_PGO_USE=${RECOMP_PGO_USE} does not exist")
    endif()
    # PS2_VU_MACRO_INLINE: the VU0 macro instructions of the fork can be inlined at the hot calls of the profile (K195)
    set(RECOMP_PGO_FLAGS " -fprofile-instr-use=${RECOMP_PGO_USE} -Wno-profile-instr-unprofiled -Wno-profile-instr-out-of-date -DPS2_VU_MACRO_INLINE=1")
endif()

set(PS2_WGPU_DIR "${RECOMP_SYSROOT}/no-wgpu" CACHE PATH "wgpu-native release folder (none for the ZynqMP)")

set(CMAKE_SYSROOT "${RECOMP_SYSROOT}")
set(CMAKE_C_COMPILER_TARGET aarch64-linux-gnu)
set(CMAKE_CXX_COMPILER_TARGET aarch64-linux-gnu)
# -fno-pie and -no-pie: a position-dependent program loads a global variable with adrp and ldr. A PIE program loads
# the address from the GOT first. Fight of KNOWLEDGE K179: emulation thread 47.37 ms to 46.13 ms. A shared library
# target still gets -fPIC from CMake.
# KNOWLEDGE K237, for the generated units (functions with about 100000 instructions):
#   -DPS2_NO_WATCH=1: no watch of PS2_WATCH in the stores of the compiled code (a load and a branch for each store).
#   -mllvm -cgp-max-address-users-to-scan: clang folds the address of a guest register into each load and store. With
#   the default limit of 100 users it keeps about 40 addresses in registers and on the stack.
# KNOWLEDGE K247:
#   -mllvm -capture-tracking-max-uses-to-explore: the Cpu reference of a unit function has thousands of users. With the
#   default limit of 100 users clang does not find that the reference does not escape (PS2_NE of the fork). Then it
#   loads the guest registers again after each guest store.
set(RECOMP_UNIT_FLAGS " -DPS2_NO_WATCH=1 -mllvm -cgp-max-address-users-to-scan=1000000 -mllvm -capture-tracking-max-uses-to-explore=1000000")
# RECOMP_RAM_HOST=<address> (cmake -D, KNOWLEDGE K238): the runtime maps the guest RAM at this host address and the
# scratchpad at this address + 0x70000000. The compiled code then needs no address of the RAM array (2 instructions for
# each access). With the address 0 the guest address is the host address. RECOMP_IMAGE_BASE moves the program away
# from these addresses (default 0x80000000). A map below vm.mmap_min_addr needs root (CAP_SYS_RAWIO).
set(RECOMP_RAM_LINK "")
if(DEFINED RECOMP_RAM_HOST AND NOT "${RECOMP_RAM_HOST}" STREQUAL "")
    if(NOT RECOMP_IMAGE_BASE)
        set(RECOMP_IMAGE_BASE 0x80000000)
    endif()
    # -fno-delete-null-pointer-checks: with the address 0 a host address can be 0
    string(APPEND RECOMP_UNIT_FLAGS " -DPS2_RAM_HOST=${RECOMP_RAM_HOST}ull -fno-delete-null-pointer-checks")
    set(RECOMP_RAM_LINK " -Wl,-Ttext-segment=${RECOMP_IMAGE_BASE}")
endif()
set(CMAKE_CXX_FLAGS_INIT "-mcpu=${RECOMP_CPU} -ffp-contract=off -fno-pie${RECOMP_PGO_FLAGS}${RECOMP_UNIT_FLAGS}")
set(CMAKE_C_FLAGS_INIT "-mcpu=${RECOMP_CPU} -ffp-contract=off -fno-pie${RECOMP_PGO_FLAGS}")
# ldscripts: the linker scripts of glibc with sysroot paths (firmware/recomp/scripts/sysroot.sh)
set(CMAKE_EXE_LINKER_FLAGS_INIT "--ld-path=${RECOMP_LD} -L${RECOMP_SYSROOT}/ldscripts -no-pie${RECOMP_PGO_LINK}${RECOMP_RAM_LINK}")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "--ld-path=${RECOMP_LD} -L${RECOMP_SYSROOT}/ldscripts")

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)

# Run the test programs of the build with qemu (try_run and ctest)
set(CMAKE_CROSSCOMPILING_EMULATOR qemu-aarch64-static -L "${RECOMP_SYSROOT}")

# aarch64-linux-gnu.cmake ends here
