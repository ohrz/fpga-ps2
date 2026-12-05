/*
 * Title   : Register map of the FPGA GS (AXI4-Lite) for the Linux side
 * File    : gs_regs.h
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * Byte offsets and bit masks of gs_regs.vhd. All registers are 32 bits wide.
 * A 64-bit GS register has the low word at the offset and the high word at
 * offset + 4. Use only 32-bit accesses. The VHDL constants C_OFF_<name> have
 * the same value as GS_REGS_OFF_<name>. A check script compares them.
 * Do not change one side without the other side.
 */
#ifndef GS_REGS_H
#define GS_REGS_H

#include <stdint.h>

#define GS_REGS_ID_VALUE 0x47530001u
#define GS_REGS_BLOCK_SIZE 0x1000u /* size of the AXI4-Lite address window (4 KiB) */

/* Control registers */
#define GS_REGS_OFF_ID          0x000u /* RO */
#define GS_REGS_OFF_GIF_CTRL    0x010u /* RW, bit 1 is a pulse */
#define GS_REGS_OFF_GIF_STATUS  0x014u /* RO */
#define GS_REGS_OFF_GIF_BASE    0x018u /* RW */
#define GS_REGS_OFF_GIF_SIZE    0x01Cu /* RW */
#define GS_REGS_OFF_GIF_WR_PTR  0x020u /* RW */
#define GS_REGS_OFF_GIF_RD_PTR  0x024u /* RO */
#define GS_REGS_OFF_FB_BASE0    0x030u /* RW */
#define GS_REGS_OFF_FB_BASE1    0x034u /* RW */
#define GS_REGS_OFF_FB_STATUS   0x038u /* RO */
#define GS_REGS_OFF_FB_COUNT    0x03Cu /* RO */
#define GS_REGS_OFF_MEM_CTRL    0x040u /* RW, bits 0 and 1 are pulses */
#define GS_REGS_OFF_MEM_STATUS  0x044u /* RO, bits 1, 2 and 4 W1C */
#define GS_REGS_OFF_DISP_CTRL   0x050u /* RW, bit 0 is a pulse */
#define GS_REGS_OFF_DISP_STATUS 0x054u /* RO */
#define GS_REGS_OFF_VSYNC_COUNT 0x058u /* RO */
#define GS_REGS_OFF_IRQ_ENABLE  0x060u /* RW */
#define GS_REGS_OFF_IRQ_STATUS  0x064u /* RO, bits 0 and 2 W1C */
#define GS_REGS_OFF_CORE_STATUS 0x070u /* RO */
#define GS_REGS_OFF_PERF_CORE   0x080u /* RO, 16 words: counter n of gs_core at 0x080 + 4 * n (PLAN M9a) */
#define GS_REGS_OFF_MEM_ACCESS  0x0C0u /* RO, counters of gs_mem */
#define GS_REGS_OFF_MEM_MISS    0x0C4u /* RO */
#define GS_REGS_OFF_MEM_WB      0x0C8u /* RO */
#define GS_REGS_OFF_MEM_FILL    0x0CCu /* RO */
#define GS_REGS_OFF_VU1_RUNS    0x0D0u /* RO: programs that the VU1 unit started */
#define GS_REGS_OFF_VU1_PAIRS   0x0D4u /* RO: instruction pairs that VU1 executed */
#define GS_REGS_OFF_VU1_UNSUP   0x0D8u /* RO: bit 31 VU1 is in the design, bits 30..0 unknown commands */
#define GS_REGS_OFF_VU1_ACT     0x0DCu /* RO: GS clocks with VU1 in work */
#define GS_REGS_OFF_VU1_BOTH    0x0E0u /* RO: GS clocks with VU1 in work and gs_core not idle */
#define GS_REGS_OFF_VU1_XSTALL  0x0E4u /* RO: GS clocks with VU1 stopped by the full PATH1 FIFO */
#define GS_REGS_OFF_VU1_RUN     0x0E8u /* RO: GS clocks with a VU1 program in work */
#define GS_REGS_OFF_VU1_STARVE  0x0ECu /* RO: GS clocks with a VU1 command that waits for the ring */
#define GS_REGS_OFF_VU1_SPILL   0x0F0u /* RO: bit 31 AXI error of the PATH1 ring in DDR, bits 30..0 spill clocks */

/* Privileged GS registers (low word at the offset, high word at + 4) */
#define GS_REGS_OFF_PMODE       0x100u
#define GS_REGS_OFF_SMODE1      0x110u
#define GS_REGS_OFF_SMODE2      0x120u
#define GS_REGS_OFF_SRFSH       0x130u
#define GS_REGS_OFF_SYNCH1      0x140u
#define GS_REGS_OFF_SYNCH2      0x150u
#define GS_REGS_OFF_SYNCV       0x160u
#define GS_REGS_OFF_DISPFB1     0x170u
#define GS_REGS_OFF_DISPLAY1    0x180u
#define GS_REGS_OFF_DISPFB2     0x190u
#define GS_REGS_OFF_DISPLAY2    0x1A0u
#define GS_REGS_OFF_EXTBUF      0x1B0u
#define GS_REGS_OFF_EXTDATA     0x1C0u
#define GS_REGS_OFF_EXTWRITE    0x1D0u
#define GS_REGS_OFF_BGCOLOR     0x1E0u
#define GS_REGS_OFF_CSR         0x200u
#define GS_REGS_OFF_IMR         0x210u
#define GS_REGS_OFF_BUSDIR      0x240u
#define GS_REGS_OFF_SIGLBLID    0x280u

/* GIF_CTRL */
#define GS_REGS_GIF_CTRL_ENABLE      (1u << 0)
#define GS_REGS_GIF_CTRL_UNPACK_RESET (1u << 1) /* pulse: reset of the GIF unpack state (open GIF tag), reads 0 */
/* GIF_STATUS */
#define GS_REGS_GIF_STATUS_IDLE      (1u << 0)
#define GS_REGS_GIF_STATUS_ERROR     (1u << 1)
/* FB_STATUS */
#define GS_REGS_FB_STATUS_BUSY       (1u << 0)
#define GS_REGS_FB_STATUS_FRONT      (1u << 1)
/* FB_COUNT */
#define GS_REGS_FB_COUNT_FRAMES_MASK 0x0000FFFFu
#define GS_REGS_FB_COUNT_DROPS_SHIFT 16u
/* MEM_CTRL and MEM_STATUS */
#define GS_REGS_MEM_CTRL_FLUSH       (1u << 0)
#define GS_REGS_MEM_CTRL_CLEAR       (1u << 1) /* pulse: write zero to all words of the GS memory */
#define GS_REGS_MEM_STATUS_FLUSH_BUSY (1u << 0)
#define GS_REGS_MEM_STATUS_ERROR     (1u << 1) /* W1C: sticky flag of gs_memarb or gs_mem, a new error sets it again */
#define GS_REGS_MEM_STATUS_FLUSH_DONE (1u << 2) /* W1C */
#define GS_REGS_MEM_STATUS_CLEAR_BUSY (1u << 3) /* the memory clear is in progress */
#define GS_REGS_MEM_STATUS_CLEAR_DONE (1u << 4) /* W1C: the memory clear has ended */
/* DISP_CTRL and DISP_STATUS */
#define GS_REGS_DISP_CTRL_START      (1u << 0)
#define GS_REGS_DISP_CTRL_TV         (1u << 1)
#define GS_REGS_DISP_CTRL_PAL        (1u << 2)
#define GS_REGS_DISP_CTRL_AUTO       (1u << 3)
#define GS_REGS_DISP_CTRL_EXT_VSYNC  (1u << 4) /* 0: internal vsync timer, 1: external vsync */
#define GS_REGS_DISP_STATUS_BUSY     (1u << 0)
/* CORE_STATUS: gs_top with CORE_EN = true (the three fields read 0 without the core) */
#define GS_REGS_CORE_STATUS_FLAGS_MASK 0x0000FFFFu /* sticky flags of gs_core, a 1 means: feature not supported (gs_core.vhd) */
#define GS_REGS_CORE_STATUS_IDLE     (1u << 16)    /* gs_core has nothing in progress */
#define GS_REGS_CORE_STATUS_PRESENT  (1u << 31)    /* gs_core is in the design */
/* IRQ_ENABLE */
#define GS_REGS_IRQ_EN_FRAME_DONE    (1u << 0)
#define GS_REGS_IRQ_EN_GIF_IDLE      (1u << 1)
#define GS_REGS_IRQ_EN_FRAME_DROP    (1u << 2)
/* IRQ_STATUS */
#define GS_REGS_IRQ_ST_FRAME_DONE    (1u << 0) /* W1C */
#define GS_REGS_IRQ_ST_GIF_IDLE      (1u << 1) /* level */
#define GS_REGS_IRQ_ST_FRAME_DROP    (1u << 2) /* W1C */
#define GS_REGS_IRQ_ST_GS_PENDING    (1u << 3) /* level */

/* CSR (low word) */
#define GS_REGS_CSR_SIGNAL           (1u << 0) /* W1C */
#define GS_REGS_CSR_FINISH           (1u << 1) /* W1C */
#define GS_REGS_CSR_HSINT            (1u << 2) /* W1C */
#define GS_REGS_CSR_VSINT            (1u << 3) /* W1C */
#define GS_REGS_CSR_EDWINT           (1u << 4) /* W1C */
#define GS_REGS_CSR_EVENT_MASK       0x1Fu
#define GS_REGS_CSR_FLUSH            (1u << 8) /* no function */
#define GS_REGS_CSR_RESET            (1u << 9) /* write 1: GS reset pulse */
#define GS_REGS_CSR_FIELD            (1u << 13)
#define GS_REGS_CSR_RESET_VALUE      0x551B4000u
/* IMR (low word): a 1 masks the event */
#define GS_REGS_IMR_SIGMSK           (1u << 8)
#define GS_REGS_IMR_FINMSK           (1u << 9)
#define GS_REGS_IMR_HSMSK            (1u << 10)
#define GS_REGS_IMR_VSMSK            (1u << 11)
#define GS_REGS_IMR_EDWMSK           (1u << 12)
#define GS_REGS_IMR_RESET_VALUE      0x00007F00u

#endif /* GS_REGS_H */
