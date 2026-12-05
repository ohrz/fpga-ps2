// ----------------------------------------------------------------------------------
//  Title      : A53 side of the RP0 firmware: commands, latency of the A53 to R5F ping
//  File       : r0host.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-24
// ----------------------------------------------------------------------------------
//  Description: Step RP0 of PLAN_PERFORMANCE.md section 17. The program maps the shared
//               memory of r0.h with /dev/mem (no-map region, the kernel gives an
//               uncached mapping) and talks to the firmware on R5F core 0.
//               Use (root):
//                 r0host status
//                 r0host ping <n>                 round trips A53 -> R5F -> A53
//                 r0host chase <0|1> <bytes> <steps>  R5F load chain, 0 with cache, 1 without
//                 r0host pl <n>                   R5F reads of the GS ID register
//                 r0host copy <bytes> <0|1>       R5F copy DDR -> BTCM
//                 r0host clock <loops>            R5F clock against the A53 clock
//                 r0host sample <period_clocks> <seconds> <out file>
//                 r0host civac <bytes>            DC CVAC and DC CIVAC at EL0 on the A53
//                 r0host call <address> <arg>     R5F calls uint32_t f(uint32_t) (R0_CMD_CALL)
//                 r0host rp2 <program.bin> <log> [check] [noaot]  step RP2: replay of an IOP or SPU2 log on the R5F
//                   check: compare the RAM hash at each frame. noaot: only the IOP interpreter.
//                   The program goes to R0_RP2_CODE, the log to R0_RP2_LOG (memory of the GS: no game
//                   must run). r0host reads both back before and after the call.
//               Build (aarch64, sysroot of the board):
//                 clang-18 --target=aarch64-linux-gnu --sysroot=$RECOMP_SYSROOT -O2
//                   --ld-path=$RECOMP_LD -L$RECOMP_SYSROOT/ldscripts -o r0host r0host.c
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <fcntl.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include "r0.h"

static volatile uint32_t *sh;

static double now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec * 1e9 + (double)t.tv_nsec;
}

static int map_shared(void) {
    const int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        perror("open /dev/mem");
        return -1;
    }
    void *p = mmap(NULL, R0_SHARED_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, R0_SHARED_BASE);
    close(fd);
    if (p == MAP_FAILED) {
        perror("mmap");
        return -1;
    }
    sh = (volatile uint32_t *)p;
    return 0;
}

static int command(uint32_t cmd, const uint32_t *args, int nargs, double timeout_s) {
    for (int i = 0; i < nargs; ++i) sh[R0_ARG + i] = args[i];
    sh[R0_CMD] = cmd;
    __asm__ volatile("dsb sy" ::: "memory");
    const uint32_t seq = sh[R0_CMD_SEQ] + 1u;
    sh[R0_CMD_SEQ] = seq;
    const double t0 = now_ns();
    while (sh[R0_ACK_SEQ] != seq) {
        if (sh[R0_FAULT]) {
            fprintf(stderr, "R5F fault %u at 0x%08X status 0x%08X\n", sh[R0_FAULT], sh[R0_FAULT_ADDR], sh[R0_FAULT_STAT]);
            return -1;
        }
        if (now_ns() - t0 > timeout_s * 1e9) {
            fprintf(stderr, "timeout of command %u\n", cmd);
            return -1;
        }
    }
    return 0;
}

static int status(void) {
    const uint32_t h0 = sh[R0_HEART];
    usleep(100000);
    const uint32_t h1 = sh[R0_HEART];
    printf("magic 0x%08X version %u sctlr 0x%08X fault %u (0x%08X 0x%08X) heart %u -> %u (%.0f loops/s)\n", sh[R0_MAGIC],
           sh[R0_VERSION_W], sh[R0_SCTLR], sh[R0_FAULT], sh[R0_FAULT_ADDR], sh[R0_FAULT_STAT], h0, h1, (double)(h1 - h0) * 10.0);
    return sh[R0_MAGIC] == R0_MAGIC_VALUE ? 0 : 1;
}

static int ping(int n) {
    double sum = 0, mn = 1e18, mx = 0;
    uint32_t v = sh[R0_PONG];
    for (int i = 0; i < n; ++i) {
        ++v;
        const double t0 = now_ns();
        sh[R0_PING] = v;
        while (sh[R0_PONG] != v) {
        }
        const double d = now_ns() - t0;
        sum += d;
        if (d < mn) mn = d;
        if (d > mx) mx = d;
    }
    // the time of one uncached A53 read, for the share of the poll in the round trip
    const double t0 = now_ns();
    uint32_t x = 0;
    for (int i = 0; i < 10000; ++i) x += sh[R0_HEART];
    const double rd = (now_ns() - t0) / 10000.0;
    printf("ping %d round trips: mean %.0f ns, min %.0f ns, max %.0f ns. One A53 read of the shared memory %.0f ns (%u)\n", n, sum / n, mn, mx, rd,
           x & 1u);
    return 0;
}

static int civac(size_t bytes) {
    uint8_t *buf = aligned_alloc(64, bytes);
    memset(buf, 1, bytes);
    double t0 = now_ns();
    for (size_t i = 0; i < bytes; i += 64) __asm__ volatile("dc cvac, %0" ::"r"(buf + i) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
    const double cvac = now_ns() - t0;
    memset(buf, 2, bytes);
    t0 = now_ns();
    for (size_t i = 0; i < bytes; i += 64) __asm__ volatile("dc civac, %0" ::"r"(buf + i) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
    const double civac_dirty = now_ns() - t0;
    t0 = now_ns();
    for (size_t i = 0; i < bytes; i += 64) __asm__ volatile("dc civac, %0" ::"r"(buf + i) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
    const double civac_clean = now_ns() - t0;
    const double lines = (double)bytes / 64.0;
    printf("EL0 cache operations on %zu bytes: DC CVAC (dirty) %.1f ns/line, DC CIVAC (dirty) %.1f ns/line, DC CIVAC (not in cache) %.1f ns/line\n",
           bytes, cvac / lines, civac_dirty / lines, civac_clean / lines);
    free(buf);
    return 0;
}

/* map a physical range (no-map memory) with /dev/mem */
static volatile uint64_t *map_phys(uint32_t addr, size_t bytes) {
    const int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        perror("open /dev/mem");
        return NULL;
    }
    void *p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, addr);
    close(fd);
    if (p == MAP_FAILED) {
        perror("mmap");
        return NULL;
    }
    return (volatile uint64_t *)p;
}

/* write a file to a physical address with 64-bit stores (no memcpy on memory without cache), then compare */
static long load_file(const char *path, uint32_t addr, size_t max, volatile uint64_t **mapped, uint8_t **copy) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        perror(path);
        return -1;
    }
    fseek(f, 0, SEEK_END);
    const long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (n <= 0 || (size_t)n > max) {
        fprintf(stderr, "%s: size %ld, maximum %zu\n", path, n, max);
        fclose(f);
        return -1;
    }
    const size_t padded = ((size_t)n + 4095u) & ~(size_t)4095u;
    uint8_t *buf = calloc(1, padded);
    if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fprintf(stderr, "%s: short read\n", path);
        fclose(f);
        return -1;
    }
    fclose(f);
    volatile uint64_t *m = map_phys(addr, padded);
    if (!m) return -1;
    const uint64_t *src = (const uint64_t *)buf;
    for (size_t i = 0; i < padded / 8; ++i) m[i] = src[i];
    __asm__ volatile("dsb sy" ::: "memory");
    for (size_t i = 0; i < padded / 8; ++i)
        if (m[i] != src[i]) {
            fprintf(stderr, "%s: read back differs at 0x%08zX\n", path, addr + i * 8);
            return -1;
        }
    *mapped = m;
    *copy = buf;
    return (long)padded;
}

static long file_bytes(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    const long n = ftell(f);
    fclose(f);
    return n & ~7L;
}

static int same(volatile uint64_t *m, const uint8_t *copy, long bytes) {
    const uint64_t *src = (const uint64_t *)copy;
    for (long i = 0; i < bytes / 8; ++i)
        if (m[i] != src[i]) return 0;
    return 1;
}

/* replay::Result of host/iop_replay/replay.hpp (fork), the same layout on the R5F and the A53 */
struct rp2_result {
    uint32_t status, frames, enters, events;
    uint64_t exec_ticks, event_ticks, iop_cycles;
    uint32_t error_pos, error_info, first_frame, blocks;
    uint32_t frame_ticks[128];
    uint32_t frame_cycles[128];
};

static int rp2(const char *prog, const char *logf, int check) {
    volatile uint64_t *pm, *lm;
    uint8_t *pc, *lc;
    const long pn = load_file(prog, R0_RP2_CODE, R0_RP2_LOG - R0_RP2_CODE, &pm, &pc);
    if (pn < 0) return 1;
    const long ln = load_file(logf, R0_RP2_LOG, R0_RP2_LOG_MAX, &lm, &lc);
    if (ln < 0) return 1;
    FILE *f = fopen(logf, "rb");
    fseek(f, 0, SEEK_END);
    const long log_bytes = ftell(f);
    fclose(f);
    volatile uint32_t *args = (volatile uint32_t *)((volatile uint8_t *)sh + (R0_RP2_ARGS - R0_SHARED_BASE));
    args[0] = R0_RP2_LOG;
    args[1] = (uint32_t)(log_bytes / 4);
    args[2] = R0_RP2_RESULT;
    args[3] = (uint32_t)check;
    volatile uint32_t *res = (volatile uint32_t *)((volatile uint8_t *)sh + (R0_RP2_RESULT - R0_SHARED_BASE));
    res[0] = 0xFFFFFFFFu;
    const uint32_t a[2] = {R0_RP2_CODE, R0_RP2_ARGS};
    const double t0 = now_ns();
    if (command(R0_CMD_CALL, a, 2, 900.0)) return 1;
    const double wall = (now_ns() - t0) / 1e9;
    /* copy the words, then memcpy: no access of the struct through a pointer of another type */
    uint32_t words[sizeof(struct rp2_result) / 4];
    for (size_t i = 0; i < sizeof words / 4; ++i) words[i] = res[i];
    struct rp2_result r;
    memcpy(&r, words, sizeof r);
    /* compare only the bytes of the files: the .bss of the program follows its binary */
    const int code_same = same(pm, pc, file_bytes(prog)), log_same = same(lm, lc, ln);
    const double hz = 500e6, fr = r.frames ? r.frames : 1;
    printf("rp2: return %u, status %u (pos %u info 0x%X), blocks %u, frames %u from %u, enters %u, events %u, R5F clocks of the call %u, wall %.3f s\n",
           sh[R0_RES + 0], r.status, r.error_pos, r.error_info, r.blocks, r.frames, r.first_frame, r.enters, r.events, sh[R0_RES + 1], wall);
    printf("rp2: program and log unchanged after the call: %s %s\n", code_same ? "yes" : "NO", log_same ? "yes" : "NO");
    printf("rp2: PMU events of the replay: %u instruction cache misses, %u data cache misses, %u instructions\n", args[4], args[5], args[6]);
    printf("for each frame: IOP instructions %.3f ms (%.0f IOP cycles, %.1f ns each), log records %.3f ms (at 500 MHz)\n",
           (double)r.exec_ticks / hz * 1e3 / fr, (double)r.iop_cycles / fr, (double)r.exec_ticks / hz * 1e9 / (double)(r.iop_cycles ? r.iop_cycles : 1),
           (double)r.event_ticks / hz * 1e3 / fr);
    for (uint32_t i = 0; i < r.frames && i < 128; ++i)
        printf("frame %u: %.3f ms, %u IOP cycles\n", r.first_frame + i, r.frame_ticks[i] / hz * 1e3, r.frame_cycles[i]);
    return r.status || !code_same || !log_same;
}

static int sample(uint32_t period, double seconds, const char *out) {
    FILE *f = fopen(out, "w");
    if (!f) {
        perror(out);
        return 1;
    }
    const uint32_t args[1] = {period};
    if (command(R0_CMD_SAMPLE, args, 1, 1.0)) return 1;
    const uint32_t n = sh[R0_RING_N];
    uint32_t rd = 0, lost = 0;
    const double t0 = now_ns();
    while (now_ns() - t0 < seconds * 1e9) {
        const uint32_t wr = sh[R0_RING_WR];
        if (wr - rd > n) {
            lost += wr - rd - n;
            rd = wr - n;
        }
        while (rd != wr) {
            const volatile uint32_t *e = &sh[R0_RING + (rd % n) * R0_RING_WORDS];
            fprintf(f, "%u %u %u %u %u %u %u %u\n", e[0], e[1], e[2], e[3], e[4], e[5], e[6], e[7]);
            ++rd;
        }
        usleep(20000);
    }
    command(R0_CMD_STOP, NULL, 0, 1.0);
    fclose(f);
    printf("sample: %u entries, %u lost\n", rd, lost);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: r0host status|ping|chase|pl|copy|clock|sample|civac ...\n");
        return 2;
    }
    const char *c = argv[1];
    if (!strcmp(c, "civac")) return civac(argc > 2 ? strtoul(argv[2], NULL, 0) : (1u << 20));
    if (map_shared()) return 1;
    if (!strcmp(c, "status")) return status();
    if (!strcmp(c, "ping")) return ping(argc > 2 ? atoi(argv[2]) : 100000);
    if (!strcmp(c, "chase") && argc > 4) {
        const uint32_t a[3] = {strtoul(argv[2], NULL, 0), strtoul(argv[3], NULL, 0), strtoul(argv[4], NULL, 0)};
        if (command(R0_CMD_CHASE, a, 3, 30.0)) return 1;
        const double cyc = (double)sh[R0_RES + 0] / (double)sh[R0_RES + 1];
        printf("chase mode %u bytes %u: %.1f R5F clocks per load (%.1f ns at 500 MHz)\n", a[0], a[1], cyc, cyc * 2.0);
        return 0;
    }
    if (!strcmp(c, "pl")) {
        const uint32_t a[1] = {argc > 2 ? strtoul(argv[2], NULL, 0) : 10000u};
        if (command(R0_CMD_PL, a, 1, 30.0)) return 1;
        const double cyc = (double)sh[R0_RES + 0] / (double)a[0];
        printf("pl: GS ID 0x%08X, %.1f R5F clocks per read (%.1f ns at 500 MHz)\n", sh[R0_RES + 1], cyc, cyc * 2.0);
        return 0;
    }
    if (!strcmp(c, "copy") && argc > 3) {
        const uint32_t a[2] = {strtoul(argv[2], NULL, 0), strtoul(argv[3], NULL, 0)};
        if (command(R0_CMD_COPY, a, 2, 30.0)) return 1;
        const double cyc = (double)sh[R0_RES + 0];
        printf("copy mode %u: %u bytes in %.0f R5F clocks (%.1f MB/s at 500 MHz)\n", a[1], sh[R0_RES + 1], cyc,
               (double)sh[R0_RES + 1] / (cyc * 2e-9) / 1e6);
        return 0;
    }
    if (!strcmp(c, "clock")) {
        const uint32_t a[1] = {argc > 2 ? strtoul(argv[2], NULL, 0) : 50000000u};
        const double t0 = now_ns();
        if (command(R0_CMD_CLOCK, a, 1, 60.0)) return 1;
        const double t = now_ns() - t0;
        printf("clock: %u R5F clocks in %.0f us of A53 time: %.1f MHz (with the command overhead)\n", sh[R0_RES + 1], t / 1000.0,
               (double)sh[R0_RES + 1] / (t / 1000.0));
        return 0;
    }
    if (!strcmp(c, "sample") && argc > 4) return sample(strtoul(argv[2], NULL, 0), atof(argv[3]), argv[4]);
    if (!strcmp(c, "call") && argc > 3) {
        const uint32_t a[2] = {strtoul(argv[2], NULL, 0), strtoul(argv[3], NULL, 0)};
        if (command(R0_CMD_CALL, a, 2, 600.0)) return 1;
        printf("call: return 0x%08X, %u R5F clocks\n", sh[R0_RES + 0], sh[R0_RES + 1]);
        return 0;
    }
    if (!strcmp(c, "rp2") && argc > 3) {
        int flags = 0;
        for (int i = 4; i < argc; ++i) {
            if (!strcmp(argv[i], "check")) flags |= 1;
            if (!strcmp(argv[i], "noaot")) flags |= 2;
        }
        return rp2(argv[2], argv[3], flags);
    }
    fprintf(stderr, "unknown command or missing values\n");
    return 2;
}
