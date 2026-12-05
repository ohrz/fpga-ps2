// ----------------------------------------------------------------------------------
//  Title      : PMU counters of each thread of a process that runs on the board
//  File       : perfcnt.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-18
// ----------------------------------------------------------------------------------
//  Description: The program attaches to all threads of a running process with perf_event_open.
//               For each thread it counts a group of events for the given time: CPU cycles,
//               instructions, L1D refills, L2D refills, branch misses, front-end stalls and
//               back-end stalls (Cortex-A53 events 0x11, 0x08, 0x03, 0x17, 0x10, 0x23, 0x24).
//               The A53 has 6 counters and the cycle counter, thus one group holds all events.
//               The program does not stop or change the process.
//               Output: one line for each thread "<tid> <name> <cycles> <instructions> <l1d>
//               <l2d> <brmiss> <stall_fe> <stall_be> <enabled_ns> <running_ns>".
//               Build (aarch64, sysroot of the board):
//                 clang-18 --target=aarch64-linux-gnu --sysroot=$RECOMP_SYSROOT -O2
//                   --ld-path=$RECOMP_LD -L$RECOMP_SYSROOT/ldscripts -o perfcnt perfcnt.c
//               Use (root): perfcnt <pid> <out file> <seconds> [events]
//               events: a list of 1 to 5 raw event numbers (hexadecimal, with commas). They
//               replace the events after the instructions, for example 01,02,03,05,17
//               (L1I refills, L1I TLB refills, L1D refills, L1D TLB refills, L2D refills).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#define _GNU_SOURCE
#include <dirent.h>
#include <linux/perf_event.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <unistd.h>

#define MAX_THREADS 64
#define N_EV        7

static uint64_t kRaw[N_EV] = {0x11, 0x08, 0x03, 0x17, 0x10, 0x23, 0x24};

struct Thread {
    int tid;
    char name[32];
    int fd[N_EV];
};

static int open_event(int tid, uint64_t raw, int group) {
    struct perf_event_attr a;
    memset(&a, 0, sizeof a);
    a.size = sizeof a;
    a.type = PERF_TYPE_RAW;
    a.config = raw;
    a.disabled = group < 0;
    a.exclude_hv = 1;
    a.read_format = PERF_FORMAT_GROUP | PERF_FORMAT_TOTAL_TIME_ENABLED | PERF_FORMAT_TOTAL_TIME_RUNNING;
    return (int)syscall(SYS_perf_event_open, &a, tid, -1, group, 0);
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: perfcnt <pid> <out file> <seconds>\n");
        return 2;
    }
    const int pid = atoi(argv[1]);
    const unsigned secs = (unsigned)atoi(argv[3]);
    if (argc > 4) {
        char *list = argv[4];
        for (int i = 2; i < N_EV && *list; ++i) {
            kRaw[i] = strtoull(list, &list, 16);
            if (*list == ',') ++list;
        }
    }
    char path[128];
    snprintf(path, sizeof path, "/proc/%d/task", pid);
    DIR *d = opendir(path);
    if (!d) {
        perror("opendir");
        return 1;
    }
    static struct Thread t[MAX_THREADS];
    int n = 0;
    for (struct dirent *e; (e = readdir(d)) && n < MAX_THREADS;) {
        if (e->d_name[0] == '.') continue;
        struct Thread *p = &t[n];
        p->tid = atoi(e->d_name);
        snprintf(path, sizeof path, "/proc/%d/task/%d/comm", pid, p->tid);
        FILE *f = fopen(path, "r");
        if (f) {
            if (fgets(p->name, sizeof p->name, f)) p->name[strcspn(p->name, "\n ")] = 0;
            fclose(f);
        }
        int ok = 1;
        for (int i = 0; i < N_EV; ++i) {
            p->fd[i] = open_event(p->tid, kRaw[i], i ? p->fd[0] : -1);
            if (p->fd[i] < 0) ok = 0;
        }
        if (!ok) {
            fprintf(stderr, "perf_event_open failed for tid %d\n", p->tid);
            for (int i = 0; i < N_EV; ++i)
                if (p->fd[i] >= 0) close(p->fd[i]);
            continue;
        }
        ++n;
    }
    closedir(d);
    for (int i = 0; i < n; ++i) {
        ioctl(t[i].fd[0], PERF_EVENT_IOC_RESET, PERF_IOC_FLAG_GROUP);
        ioctl(t[i].fd[0], PERF_EVENT_IOC_ENABLE, PERF_IOC_FLAG_GROUP);
    }
    sleep(secs);
    FILE *out = fopen(argv[2], "w");
    if (!out) {
        perror("fopen");
        return 1;
    }
    for (int i = 0; i < n; ++i) {
        ioctl(t[i].fd[0], PERF_EVENT_IOC_DISABLE, PERF_IOC_FLAG_GROUP);
        uint64_t v[3 + N_EV];
        memset(v, 0, sizeof v);
        if (read(t[i].fd[0], v, sizeof v) < (ssize_t)sizeof v) continue;  // nr, enabled, running, values
        fprintf(out, "%d %s", t[i].tid, t[i].name[0] ? t[i].name : "?");
        for (int k = 0; k < N_EV; ++k) fprintf(out, " %llu", (unsigned long long)v[3 + k]);
        fprintf(out, " %llu %llu\n", (unsigned long long)v[1], (unsigned long long)v[2]);
    }
    fclose(out);
    return 0;
}
