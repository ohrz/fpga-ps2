@ ----------------------------------------------------------------------------------
@  Title      : Start code of the RP0 firmware for the Cortex-R5F
@  File       : start.S
@  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
@  Company    : OHRZ
@  Created    : 2026-11-24
@ ----------------------------------------------------------------------------------
@  Description: Vector table at the device address 0x0 (ATCM, LOVEC). remoteproc
@               starts the core at the ELF entry 0x0. The reset code sets the
@               stack (BTCM), gives access to the VFP, clears .bss and calls main.
@               An abort or an undefined instruction writes its type, the address
@               and the status into the shared memory (see r0.h), then stops.
@ ----------------------------------------------------------------------------------
@  Copyright (c) 2026 by OHRZ
@ ----------------------------------------------------------------------------------
        .syntax unified
        .arm
        .section .vectors, "ax"
        .global _vectors
_vectors:
        b       reset
        b       undef_entry
        b       .               @ SVC
        b       pabort_entry
        b       dabort_entry
        b       .
        b       .               @ IRQ
        b       .               @ FIQ

reset:
        ldr     sp, =__stack_top
        @ CPACR: full access to cp10 and cp11, then FPEXC.EN
        mrc     p15, 0, r0, c1, c0, 2
        orr     r0, r0, #(0xF << 20)
        mcr     p15, 0, r0, c1, c0, 2
        isb
        mov     r0, #0x40000000
        vmsr    fpexc, r0
        @ clear .bss
        ldr     r0, =__bss_start
        ldr     r1, =__bss_end
        mov     r2, #0
1:      cmp     r0, r1
        strlo   r2, [r0], #4
        blo     1b
        bl      main
        b       .

undef_entry:
        mov     r0, #1
        sub     r1, lr, #4
        mov     r2, #0
        b       fault
pabort_entry:
        mov     r0, #2
        sub     r1, lr, #4
        mrc     p15, 0, r2, c5, c0, 1   @ IFSR
        b       fault
dabort_entry:
        mov     r0, #3
        mrc     p15, 0, r1, c6, c0, 0   @ DFAR
        mrc     p15, 0, r2, c5, c0, 0   @ DFSR
        b       fault
fault:
        ldr     sp, =__stack_top
        bl      r0_fault
        b       .
