// ----------------------------------------------------------------------------------
//  Title      : R5F program of step RP2: replay of an IOP log from DDR
//  File       : main_r5f.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-24
// ----------------------------------------------------------------------------------
//  Description: Step RP2 of PLAN_PERFORMANCE.md section 17. The program is a raw binary
//               at 0x70000000 (memory of the GS, not in use without a game). The RP0
//               firmware calls rp2_entry with the command CALL (r0.h). rp2_entry clears
//               .bss and runs the replay of the fork (host/iop_replay/replay_core.cpp)
//               with the compiled IOP blocks of the game, or the SPU2 replay
//               (spu2_replay_core.cpp) for an SPU2 log. The ticks are the PMU cycle
//               counter (R5F clocks). The result goes to the shared memory without cache.
//               The program has no runtime: no heap, no static constructors.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <cstddef>
#include <cstdint>

#include "replay.hpp"

struct Rp2Args {
    std::uint32_t log;     // address of the log
    std::uint32_t words;   // length of the log in words
    std::uint32_t result;  // address of a replay::Result (shared memory without cache)
    std::uint32_t check;   // bit 0: compare the RAM hash at each frame record. Bit 1: only the interpreter (no IOP blocks)
    std::uint32_t pmu[3];  // out: PMU events of the replay: instruction cache misses, data cache misses, instructions
};

extern "C" {
extern std::uint8_t __bss_start[], __bss_end[];
extern void (*__init_array_start[])(), (*__init_array_end[])();

// The compiler can make calls to these functions. The attribute stops it from making a call in the function itself.
#define NO_LOOP_CALLS __attribute__((optimize("no-tree-loop-distribute-patterns")))

NO_LOOP_CALLS void *memcpy(void *d, const void *s, std::size_t n) {
    auto *dp = static_cast<std::uint8_t *>(d);
    const auto *sp = static_cast<const std::uint8_t *>(s);
    if (!((reinterpret_cast<std::uintptr_t>(dp) | reinterpret_cast<std::uintptr_t>(sp) | n) & 3u)) {
        auto *dw = reinterpret_cast<std::uint32_t *>(dp);
        const auto *sw = reinterpret_cast<const std::uint32_t *>(sp);
        for (std::size_t i = 0; i < n / 4; ++i) dw[i] = sw[i];
        return d;
    }
    for (std::size_t i = 0; i < n; ++i) dp[i] = sp[i];
    return d;
}

NO_LOOP_CALLS void *memmove(void *d, const void *s, std::size_t n) {
    auto *dp = static_cast<std::uint8_t *>(d);
    const auto *sp = static_cast<const std::uint8_t *>(s);
    if (dp <= sp || dp >= sp + n) return memcpy(d, s, n);
    for (std::size_t i = n; i > 0; --i) dp[i - 1] = sp[i - 1];
    return d;
}

NO_LOOP_CALLS void *memset(void *d, int v, std::size_t n) {
    auto *dp = static_cast<std::uint8_t *>(d);
    for (std::size_t i = 0; i < n; ++i) dp[i] = static_cast<std::uint8_t>(v);
    return d;
}

NO_LOOP_CALLS int memcmp(const void *a, const void *b, std::size_t n) {
    const auto *ap = static_cast<const std::uint8_t *>(a);
    const auto *bp = static_cast<const std::uint8_t *>(b);
    for (std::size_t i = 0; i < n; ++i)
        if (ap[i] != bp[i]) return ap[i] < bp[i] ? -1 : 1;
    return 0;
}

/* Cortex-R5 PMU: event counters 0 to 2 count events 0x01 (instruction cache miss), 0x03 (data cache miss) and 0x08
   (instruction executed). The cycle counter stays as the RP0 firmware set it. */
static void pmu_events_start() {
    const std::uint32_t ev[3] = {0x01u, 0x03u, 0x08u};
    for (std::uint32_t i = 0; i < 3; ++i) {
        __asm__ volatile("mcr p15, 0, %0, c9, c12, 5" ::"r"(i));     /* PMSELR */
        __asm__ volatile("mcr p15, 0, %0, c9, c13, 1" ::"r"(ev[i])); /* PMXEVTYPER */
        __asm__ volatile("mcr p15, 0, %0, c9, c13, 2" ::"r"(0u));    /* PMXEVCNTR */
    }
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 1" ::"r"(7u)); /* PMCNTENSET: counters 0 to 2 */
}

static std::uint32_t pmu_event(std::uint32_t i) {
    std::uint32_t v;
    __asm__ volatile("mcr p15, 0, %0, c9, c12, 5" ::"r"(i));
    __asm__ volatile("mrc p15, 0, %0, c9, c13, 2" : "=r"(v));
    return v;
}

static std::uint32_t pmu_ticks() {
    std::uint32_t v;
    __asm__ volatile("mrc p15, 0, %0, c9, c13, 0" : "=r"(v));
    return v;
}

__attribute__((section(".text.entry"), used)) std::uint32_t rp2_entry(const Rp2Args *a) {
    for (std::uint8_t *p = __bss_start; p < __bss_end; ++p) *reinterpret_cast<volatile std::uint8_t *>(p) = 0;
    if (reinterpret_cast<std::uintptr_t>(__init_array_end) != reinterpret_cast<std::uintptr_t>(__init_array_start)) return 0xBAD0u;  // the program must have no static constructors
    // the replay writes its result in cached memory, then the result goes to the shared memory
    static ps2::iop::replay::Result res;
    const auto *log = reinterpret_cast<const std::uint32_t *>(a->log);
    ps2::iop::replay::use_blocks((a->check & 2u) == 0);
    pmu_events_start();
    if (a->words && log[0] == 0x52555053u)  // "SPUR": SPU2 log
        ps2::iop::replay::run_spu2(log, a->words, pmu_ticks, (a->check & 1u) != 0, &res);
    else
        ps2::iop::replay::run(log, a->words, pmu_ticks, (a->check & 1u) != 0, &res);
    auto *out = const_cast<Rp2Args *>(a);
    for (std::uint32_t i = 0; i < 3; ++i) out->pmu[i] = pmu_event(i);
    memcpy(reinterpret_cast<void *>(a->result), &res, sizeof res);
    return res.status;
}
}
