// ----------------------------------------------------------------------------------
//  Title      : Shared memory layout of the RP0 firmware (Cortex-R5F core 0 and A53)
//  File       : r0.h
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-24
// ----------------------------------------------------------------------------------
//  Description: Step RP0 of PLAN_PERFORMANCE.md section 17. The shared memory is the
//               region rproc_0_fw_image of the base DTB (0x3ED00000, 256 KiB, no-map).
//               The R5F maps it as normal memory without cache (MPU), the A53 maps it
//               with /dev/mem. All fields are 32-bit words.
//               Command protocol: the A53 writes CMD and ARG, then increments CMD_SEQ.
//               The R5F does the command, writes RES, then copies CMD_SEQ to ACK_SEQ.
//               Ping: the A53 writes a new value to PING. The R5F copies it to PONG.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#pragma once

#define R0_SHARED_BASE   0x3ED00000u
#define R0_SHARED_SIZE   0x00040000u
#define R0_CHASE_BASE    0x3EF00000u /* region rproc_1_fw_image: chase area with cache */
#define R0_CHASE_SIZE    0x00040000u
#define R0_NC_BASE       0x3ED20000u /* second half of the shared region: chase area without cache */
#define R0_NC_SIZE       0x00020000u
#define R0_GS_BASE       0xB0000000u /* GS registers (M_AXI_HPM1_FPD), see hdl/gs/gs_regs.h */

#define R0_MAGIC_VALUE   0x52354F4Bu /* "R5OK" */
#define R0_VERSION       2u

/* word index in the shared memory */
#define R0_MAGIC      0
#define R0_VERSION_W  1
#define R0_HEART      2  /* the main loop increments it */
#define R0_CMD        3
#define R0_CMD_SEQ    4
#define R0_ACK_SEQ    5
#define R0_PING       6
#define R0_PONG       7
#define R0_FAULT      8  /* 0, or 1 undef, 2 prefetch abort, 3 data abort */
#define R0_FAULT_ADDR 9
#define R0_FAULT_STAT 10
#define R0_SCTLR      11 /* SCTLR after the start */
#define R0_ARG        16 /* 8 words */
#define R0_RES        32 /* 16 words */
#define R0_RING_WR    64 /* sampler: number of written samples */
#define R0_RING_N     65 /* sampler: entries in the ring */
#define R0_RING       1024 /* sampler ring: R0_RING_WORDS words for each sample */
#define R0_RING_WORDS 8
#define R0_RING_ENTRIES ((0x20000u - R0_RING * 4u) / (R0_RING_WORDS * 4u))

/* commands */
#define R0_CMD_CHASE   2 /* ARG0 0 with cache, 1 without cache. ARG1 bytes, ARG2 steps. RES0 cycles, RES1 steps */
#define R0_CMD_PL      3 /* ARG0 reads of the GS ID register. RES0 cycles, RES1 value */
#define R0_CMD_SAMPLE  4 /* ARG0 period in R5F clocks. Starts the sampler */
#define R0_CMD_STOP    5 /* stops the sampler */
#define R0_CMD_COPY    6 /* ARG0 bytes (at most 32 KiB), ARG1 0 from DDR with cache, 1 without cache. RES0 cycles */
#define R0_CMD_CLOCK   7 /* RES0 cycle counter, read twice with ARG0 empty loops between. RES1 difference */
#define R0_CMD_CALL    8 /* ARG0 address of a function uint32_t f(uint32_t), ARG1 its argument. RES0 return value,
                            RES1 R5F clocks of the call. The caches are cleaned and invalidated before and after the call */

/* RP2: the replay program and its log in the memory of the GS (no game runs), the arguments and the result in the second
   half of the shared memory (also the chase area without cache of R0_CMD_CHASE mode 1) */
#define R0_RP2_CODE    0x70000000u
#define R0_RP2_LOG     0x70800000u
#define R0_RP2_LOG_MAX 0x01800000u
#define R0_RP2_ARGS    0x3ED30000u
#define R0_RP2_RESULT  0x3ED30100u

/* sampler entry: cycle counter, VSYNC_COUNT, VU1_PAIRS, VU1_ACT, VU1_RUN, VU1_STARVE, PERF_CORE[0], read cycles */
