// ----------------------------------------------------------------------------------
//  Title      : RP0 firmware for the Cortex-R5F core 0: measurements and counter sampler
//  File       : main.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-24
// ----------------------------------------------------------------------------------
//  Description: Step RP0 of PLAN_PERFORMANCE.md section 17. The firmware runs from the
//               TCM (code in ATCM, data and stack in BTCM) without a BSP.
//               MPU regions (a higher number has priority, background region on):
//                 0  0x00000000  2 GiB    DDR, normal, write-back, write-allocate
//                 1  0x3ED00000  256 KiB  shared memory, normal, no cache
//                 2  0x80000000  1 GiB    PL, device, no execution
//                 3  0xF8000000  128 MiB  registers and OCM, device, no execution
//               The caches are on. The cycle counter of the PMU counts R5F clocks.
//               The main loop increments the heart beat, copies PING to PONG, does the
//               commands of r0.h and writes the samples of the GS and VU1 counters.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <stdint.h>
#include "r0.h"

#define SH ((volatile uint32_t *)R0_SHARED_BASE)
#define GS ((volatile uint32_t *)R0_GS_BASE)

static uint8_t copy_buf[32768] __attribute__((aligned(64))); /* in BTCM (.bss) */

static inline uint32_t cycles(void) {
    uint32_t v;
    __asm__ volatile("mrc p15, 0, %0, c9, c13, 0" : "=r"(v));
    return v;
}

static void pmu_start(void) {
    uint32_t v;
    __asm__ volatile("mrc p15, 0, %0, c9, c12, 0" : "=r"(v));
    v |= 1u | 4u; /* E, reset of the cycle counter */
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 0" ::"r"(v));
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 1" ::"r"(0x80000000u)); /* PMCNTENSET: cycle counter */
}

static void mpu_region(uint32_t n, uint32_t base, uint32_t size_log2, uint32_t access) {
    __asm__ volatile("mcr p15, 0, %0, c6, c2, 0" ::"r"(n));
    __asm__ volatile("mcr p15, 0, %0, c6, c1, 0" ::"r"(base));
    __asm__ volatile("mcr p15, 0, %0, c6, c1, 4" ::"r"(access));
    __asm__ volatile("mcr p15, 0, %0, c6, c1, 2" ::"r"(((size_log2 - 1u) << 1) | 1u));
}

/* DRACR fields: AP full access 0b011 << 8, XN bit 12, TEX bits 5..3, S bit 2, C bit 1, B bit 0 */
#define AP_FULL   (3u << 8)
#define XN        (1u << 12)
#define NORMAL_WB ((1u << 3) | 2u | 1u) /* TEX 001, C 1, B 1 */
#define NORMAL_NC ((1u << 3) | 4u)      /* TEX 001, C 0, B 0, shared */
#define DEVICE_SH (1u)                  /* TEX 000, C 0, B 1 */

static void mpu_and_caches(void) {
    uint32_t sctlr;
    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    sctlr &= ~(1u | 4u | (1u << 12)); /* MPU, D cache and I cache off for the change */
    __asm__ volatile("dsb\n mcr p15, 0, %0, c1, c0, 0\n isb" ::"r"(sctlr));
    mpu_region(0, 0x00000000u, 31, AP_FULL | NORMAL_WB);
    mpu_region(1, R0_SHARED_BASE, 18, AP_FULL | XN | NORMAL_NC);
    mpu_region(2, 0x80000000u, 30, AP_FULL | XN | DEVICE_SH);
    mpu_region(3, 0xF8000000u, 27, AP_FULL | XN | DEVICE_SH);
    for (uint32_t n = 4; n < 16; ++n) {
        __asm__ volatile("mcr p15, 0, %0, c6, c2, 0" ::"r"(n));
        __asm__ volatile("mcr p15, 0, %0, c6, c1, 2" ::"r"(0u));
    }
    __asm__ volatile("mcr p15, 0, %0, c15, c5, 0" ::"r"(0u)); /* invalidate the D cache */
    __asm__ volatile("mcr p15, 0, %0, c7, c5, 0" ::"r"(0u));  /* invalidate the I cache */
    __asm__ volatile("dsb\n isb");
    sctlr |= 1u | 4u | (1u << 12) | (1u << 17); /* MPU, D cache, I cache, background region */
    __asm__ volatile("dsb\n mcr p15, 0, %0, c1, c0, 0\n isb" ::"r"(sctlr));
}

void r0_fault(uint32_t type, uint32_t addr, uint32_t status) {
    SH[R0_FAULT_ADDR] = addr;
    SH[R0_FAULT_STAT] = status;
    SH[R0_FAULT] = type;
    for (;;) {
    }
}

/* xorshift for the order of the chase */
static uint32_t rnd_state = 0x12345678u;
static uint32_t rnd(void) {
    rnd_state ^= rnd_state << 13;
    rnd_state ^= rnd_state >> 17;
    rnd_state ^= rnd_state << 5;
    return rnd_state;
}

static void cmd_chase(void) {
    const uint32_t mode = SH[R0_ARG + 0];
    uint32_t bytes = SH[R0_ARG + 1];
    const uint32_t steps = SH[R0_ARG + 2];
    const uint32_t base = mode ? R0_NC_BASE : R0_CHASE_BASE;
    const uint32_t limit = mode ? R0_NC_SIZE : R0_CHASE_SIZE;
    if (bytes > limit) bytes = limit;
    const uint32_t lines = bytes / 64u;
    if (lines < 2u) return;
    /* one cycle through all lines in a random order (Sattolo) */
    static uint32_t order[4096];
    for (uint32_t i = 0; i < lines; ++i) order[i] = i;
    for (uint32_t i = lines - 1u; i > 0; --i) {
        const uint32_t j = rnd() % i;
        const uint32_t t = order[i];
        order[i] = order[j];
        order[j] = t;
    }
    for (uint32_t i = 0; i < lines; ++i) {
        volatile uint32_t *p = (volatile uint32_t *)(base + order[i] * 64u);
        *p = base + order[(i + 1u) % lines] * 64u;
    }
    __asm__ volatile("dsb");
    uint32_t p = base;
    for (uint32_t i = 0; i < lines; ++i) p = *(volatile uint32_t *)p; /* warm the cache */
    const uint32_t c0 = cycles();
    for (uint32_t i = 0; i < steps; ++i) p = *(volatile uint32_t *)p;
    const uint32_t c1 = cycles();
    SH[R0_RES + 0] = c1 - c0;
    SH[R0_RES + 1] = steps;
    SH[R0_RES + 2] = p;
}

static void cmd_pl(void) {
    const uint32_t n = SH[R0_ARG + 0];
    uint32_t v = 0;
    const uint32_t c0 = cycles();
    for (uint32_t i = 0; i < n; ++i) v = GS[0];
    const uint32_t c1 = cycles();
    SH[R0_RES + 0] = c1 - c0;
    SH[R0_RES + 1] = v;
}

static void cmd_copy(void) {
    uint32_t bytes = SH[R0_ARG + 0];
    const uint32_t mode = SH[R0_ARG + 1];
    if (bytes > sizeof copy_buf) bytes = sizeof copy_buf;
    const volatile uint64_t *src = (const volatile uint64_t *)(mode ? R0_NC_BASE : R0_CHASE_BASE);
    uint64_t *dst = (uint64_t *)copy_buf;
    /* the first pass brings the lines into the cache when the mode has a cache. Measure a second region */
    if (!mode) src = (const volatile uint64_t *)(R0_CHASE_BASE + 0x20000u);
    const uint32_t c0 = cycles();
    for (uint32_t i = 0; i < bytes / 8u; i += 4) {
        const uint64_t a = src[i], b = src[i + 1], c = src[i + 2], d = src[i + 3];
        dst[i] = a;
        dst[i + 1] = b;
        dst[i + 2] = c;
        dst[i + 3] = d;
    }
    const uint32_t c1 = cycles();
    SH[R0_RES + 0] = c1 - c0;
    SH[R0_RES + 1] = bytes;
}

/* Cortex-R5 data cache: 32 KiB, 4 ways, lines of 32 bytes, thus 256 sets. Clean and invalidate by set and way */
static void dcache_clean_invalidate_all(void) {
    __asm__ volatile("dsb");
    for (uint32_t way = 0; way < 4u; ++way)
        for (uint32_t set = 0; set < 256u; ++set) __asm__ volatile("mcr p15, 0, %0, c7, c14, 2" ::"r"((way << 30) | (set << 5)));
    __asm__ volatile("dsb");
}

static void caches_for_new_code(void) {
    dcache_clean_invalidate_all();
    __asm__ volatile("mcr p15, 0, %0, c7, c5, 0" ::"r"(0u)); /* invalidate the I cache */
    __asm__ volatile("mcr p15, 0, %0, c7, c5, 6" ::"r"(0u)); /* invalidate the branch predictor */
    __asm__ volatile("dsb\n isb");
}

static void cmd_call(void) {
    typedef uint32_t (*fn_t)(uint32_t);
    const fn_t f = (fn_t)SH[R0_ARG + 0];
    const uint32_t arg = SH[R0_ARG + 1];
    caches_for_new_code();
    const uint32_t c0 = cycles();
    const uint32_t r = f(arg);
    const uint32_t c1 = cycles();
    dcache_clean_invalidate_all();
    SH[R0_RES + 0] = r;
    SH[R0_RES + 1] = c1 - c0;
}

static void cmd_clock(void) {
    const uint32_t n = SH[R0_ARG + 0];
    const uint32_t c0 = cycles();
    for (volatile uint32_t i = 0; i < n; ++i) {
    }
    const uint32_t c1 = cycles();
    SH[R0_RES + 0] = c0;
    SH[R0_RES + 1] = c1 - c0;
}

int main(void) {
    mpu_and_caches();
    pmu_start();
    uint32_t sctlr;
    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    SH[R0_SCTLR] = sctlr;
    SH[R0_FAULT] = 0;
    SH[R0_RING_WR] = 0;
    SH[R0_RING_N] = R0_RING_ENTRIES;
    SH[R0_ACK_SEQ] = SH[R0_CMD_SEQ];
    SH[R0_PONG] = SH[R0_PING];
    SH[R0_VERSION_W] = R0_VERSION;
    SH[R0_MAGIC] = R0_MAGIC_VALUE;

    uint32_t heart = 0, sample_period = 0, next_sample = 0, wr = 0;
    for (;;) {
        SH[R0_HEART] = ++heart;
        const uint32_t ping = SH[R0_PING];
        if (ping != SH[R0_PONG]) SH[R0_PONG] = ping;
        const uint32_t seq = SH[R0_CMD_SEQ];
        if (seq != SH[R0_ACK_SEQ]) {
            switch (SH[R0_CMD]) {
            case R0_CMD_CHASE: cmd_chase(); break;
            case R0_CMD_PL: cmd_pl(); break;
            case R0_CMD_SAMPLE:
                sample_period = SH[R0_ARG + 0];
                next_sample = cycles();
                wr = 0;
                SH[R0_RING_WR] = 0;
                break;
            case R0_CMD_STOP: sample_period = 0; break;
            case R0_CMD_COPY: cmd_copy(); break;
            case R0_CMD_CLOCK: cmd_clock(); break;
            case R0_CMD_CALL: cmd_call(); break;
            default: break;
            }
            SH[R0_ACK_SEQ] = seq;
        }
        if (sample_period && (int32_t)(cycles() - next_sample) >= 0) {
            next_sample += sample_period;
            volatile uint32_t *e = &SH[R0_RING + (wr % R0_RING_ENTRIES) * R0_RING_WORDS];
            const uint32_t c0 = cycles();
            const uint32_t v0 = GS[0x058u / 4u], v1 = GS[0x0D4u / 4u], v2 = GS[0x0DCu / 4u];
            const uint32_t v3 = GS[0x0E8u / 4u], v4 = GS[0x0ECu / 4u], v5 = GS[0x080u / 4u];
            e[0] = c0;
            e[1] = v0;
            e[2] = v1;
            e[3] = v2;
            e[4] = v3;
            e[5] = v4;
            e[6] = v5;
            e[7] = cycles() - c0;
            SH[R0_RING_WR] = ++wr;
        }
    }
}
