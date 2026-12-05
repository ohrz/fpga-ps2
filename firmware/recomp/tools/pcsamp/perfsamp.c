// ----------------------------------------------------------------------------------
//  Title      : PMU sampler for a process that runs on the board
//  File       : perfsamp.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-12
// ----------------------------------------------------------------------------------
//  Description: The program attaches to all threads of a running process with perf_event_open.
//               The event counts the CPU cycles of each thread. Each HZ times in a second of work
//               of a thread, the kernel records the PC and the link register (x30) of that thread.
//               Thus the samples show the work time of each thread, not the wait time.
//               The program does not stop or change the process (no signal, no preload library).
//               Output: the file starts with /proc/<pid>/maps, then one line for each sample
//               "S <tid> <pc> <lr> <ms>" (hexadecimal numbers), the format of pcsamp.c.
//               Evaluation: pcsamp-sym.py (the same directory).
//               Build (aarch64, sysroot of the board):
//                 clang-18 --target=aarch64-linux-gnu --sysroot=$RECOMP_SYSROOT -O2
//                   --ld-path=$RECOMP_LD -L$RECOMP_SYSROOT/ldscripts -o perfsamp perfsamp.c
//               Use (root): perfsamp <pid> <out file> <seconds> [hz] [event]   (default hz 2000)
//               With <event> (a raw PMU event, hexadecimal), the event replaces the CPU cycles and <hz> is the
//               number of events between two samples. Example: "500 17" gives one sample for each 500 L2
//               refills. The samples then show the code that causes the event.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <linux/perf_event.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define MAX_THREADS 64
#define RING_PAGES  64

struct ring {
    int fd, tid;
    struct perf_event_mmap_page *meta;
    uint8_t *data;
    uint64_t size;
};

static long perf_open(struct perf_event_attr *a, int tid) {
    return syscall(SYS_perf_event_open, a, tid, -1, -1, 0);
}

// Reads all records of one ring. A sample record has: pid, tid (PERF_SAMPLE_TID), time (PERF_SAMPLE_TIME),
// abi and one register (PERF_SAMPLE_REGS_USER with the mask of x30). The IP comes first (PERF_SAMPLE_IP).
static unsigned long drain(struct ring *r, FILE *out) {
    unsigned long n = 0;
    uint64_t head = __atomic_load_n(&r->meta->data_head, __ATOMIC_ACQUIRE);
    uint64_t tail = r->meta->data_tail;
    while (tail < head) {
        struct perf_event_header h;
        uint8_t rec[256];
        for (unsigned i = 0; i < sizeof h; ++i) ((uint8_t *)&h)[i] = r->data[(tail + i) % r->size];
        if (h.size > sizeof rec || h.size < sizeof h) break;
        for (unsigned i = 0; i < h.size; ++i) rec[i] = r->data[(tail + i) % r->size];
        if (h.type == PERF_RECORD_SAMPLE) {
            const uint8_t *p = rec + sizeof h;
            uint64_t ip, time, abi, lr = 0;
            uint32_t pid, tid;
            memcpy(&ip, p, 8); p += 8;
            memcpy(&pid, p, 4); memcpy(&tid, p + 4, 4); p += 8;
            memcpy(&time, p, 8); p += 8;
            memcpy(&abi, p, 8); p += 8;
            if (abi) memcpy(&lr, p, 8);
            fprintf(out, "S %x %llx %llx %llx\n", tid, (unsigned long long)ip, (unsigned long long)lr,
                    (unsigned long long)(time / 1000000ull));
            ++n;
        }
        tail += h.size;
    }
    __atomic_store_n(&r->meta->data_tail, tail, __ATOMIC_RELEASE);
    return n;
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: perfsamp <pid> <out file> <seconds> [hz] [raw event]\n");
        return 2;
    }
    const int pid = atoi(argv[1]);
    const int seconds = atoi(argv[3]);
    const int hz = argc > 4 ? atoi(argv[4]) : 2000;
    const long event = argc > 5 ? strtol(argv[5], NULL, 16) : -1;
    FILE *out = fopen(argv[2], "w");
    if (!out) { perror("perfsamp: output"); return 1; }
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/maps", pid);
    FILE *maps = fopen(path, "r");
    if (!maps) { perror("perfsamp: maps"); return 1; }
    char line[1024];
    while (fgets(line, sizeof line, maps)) fputs(line, out);
    fclose(maps);

    struct ring rings[MAX_THREADS];
    int n = 0;
    snprintf(path, sizeof path, "/proc/%d/task", pid);
    DIR *d = opendir(path);
    if (!d) { perror("perfsamp: task"); return 1; }
    const long page = sysconf(_SC_PAGESIZE);
    for (struct dirent *e; (e = readdir(d)) && n < MAX_THREADS;) {
        const int tid = atoi(e->d_name);
        if (tid <= 0) continue;
        struct perf_event_attr a;
        memset(&a, 0, sizeof a);
        a.size = sizeof a;
        a.type = PERF_TYPE_HARDWARE;
        a.config = PERF_COUNT_HW_CPU_CYCLES;
        a.freq = 1;
        a.sample_freq = (uint64_t)hz;
        if (event >= 0) {
            a.type = PERF_TYPE_RAW;
            a.config = (uint64_t)event;
            a.freq = 0;
            a.sample_period = (uint64_t)hz;
        }
        a.sample_type = PERF_SAMPLE_IP | PERF_SAMPLE_TID | PERF_SAMPLE_TIME | PERF_SAMPLE_REGS_USER;
        a.sample_regs_user = 1ull << 30;  // x30, the link register (arch/arm64 perf_regs.h)
        a.exclude_kernel = 1;
        a.exclude_hv = 1;
        a.wakeup_events = 64;
        const long fd = perf_open(&a, tid);
        if (fd < 0) { fprintf(stderr, "perfsamp: thread %d: ", tid); perror("perf_event_open"); continue; }
        void *m = mmap(NULL, (size_t)page * (RING_PAGES + 1), PROT_READ | PROT_WRITE, MAP_SHARED, (int)fd, 0);
        if (m == MAP_FAILED) { perror("perfsamp: mmap"); close((int)fd); continue; }
        rings[n].fd = (int)fd;
        rings[n].tid = tid;
        rings[n].meta = m;
        rings[n].data = (uint8_t *)m + page;
        rings[n].size = (uint64_t)page * RING_PAGES;
        ++n;
    }
    closedir(d);
    fprintf(stderr, "perfsamp: %d threads of process %d, %d Hz, %d s\n", n, pid, hz, seconds);
    if (!n) return 1;

    struct pollfd pf[MAX_THREADS];
    for (int i = 0; i < n; ++i) { pf[i].fd = rings[i].fd; pf[i].events = POLLIN; }
    struct timespec t0, t;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    unsigned long total = 0;
    for (;;) {
        poll(pf, (nfds_t)n, 100);
        for (int i = 0; i < n; ++i) total += drain(&rings[i], out);
        clock_gettime(CLOCK_MONOTONIC, &t);
        if (t.tv_sec - t0.tv_sec >= seconds) break;
        if (kill(pid, 0) != 0) break;
    }
    for (int i = 0; i < n; ++i) total += drain(&rings[i], out);
    fclose(out);
    fprintf(stderr, "perfsamp: %lu samples\n", total);
    return 0;
}
