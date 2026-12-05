/* ----------------------------------------------------------------------------------
 *  Title      : Linker script of the RP2 replay program (raw binary at 0x70000000)
 *  File       : link.ld
 *  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
 *  Company    : OHRZ
 *  Created    : 2026-11-24
 * ----------------------------------------------------------------------------------
 *  Description: rp2_entry is the first word. The A53 writes the binary (without .bss)
 *               to 0x70000000 with r0host. The log goes to 0x70800000 (R0_RP2_LOG of r0.h).
 * ----------------------------------------------------------------------------------
 *  Copyright (c) 2026 by OHRZ
 * ---------------------------------------------------------------------------------- */
ENTRY(rp2_entry)
MEMORY { DDR (rwx) : ORIGIN = 0x70000000, LENGTH = 8M }
SECTIONS
{
    /DISCARD/ : { *(.note.gnu.build-id) *(.ARM.exidx*) *(.ARM.extab*) *(.comment) }
    .text 0x70000000 : { KEEP(*(.text.entry)) *(.text .text.*) } > DDR
    .rodata : { *(.rodata .rodata.*) } > DDR
    .init_array : { __init_array_start = .; KEEP(*(.init_array*)) __init_array_end = .; } > DDR
    .data : { *(.data .data.*) } > DDR
    .bss (NOLOAD) : ALIGN(64) { __bss_start = .; *(.bss .bss.*) *(COMMON) . = ALIGN(64); __bss_end = .; } > DDR
}
