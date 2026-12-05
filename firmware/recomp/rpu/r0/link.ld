/* ----------------------------------------------------------------------------------
 *  Title      : Linker script of the RP0 firmware (Cortex-R5F core 0, split mode)
 *  File       : link.ld
 *  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
 *  Company    : OHRZ
 *  Created    : 2026-11-24
 * ----------------------------------------------------------------------------------
 *  Description: Code and constants in ATCM (device address 0x0, 64 KiB). Data, .bss
 *               and the stack in BTCM (device address 0x20000, 64 KiB). remoteproc
 *               loads the segments into the TCM of the core.
 * ----------------------------------------------------------------------------------
 *  Copyright (c) 2026 by OHRZ
 * ---------------------------------------------------------------------------------- */
ENTRY(_vectors)

MEMORY {
    ATCM (rx)  : ORIGIN = 0x00000000, LENGTH = 64K
    BTCM (rw)  : ORIGIN = 0x00020000, LENGTH = 64K
}

SECTIONS {
    /DISCARD/ : { *(.note.gnu.build-id) }
    .vectors 0x0 : { KEEP(*(.vectors)) } > ATCM
    .text : { *(.text*) *(.rodata*) } > ATCM
    .ARM.exidx : { *(.ARM.exidx*) } > ATCM
    .data : { *(.data*) } > BTCM
    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*) *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > BTCM
    __stack_top = ORIGIN(BTCM) + LENGTH(BTCM);
}
