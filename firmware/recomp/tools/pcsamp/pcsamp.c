// ----------------------------------------------------------------------------------
//  Title      : PC sampler for a program on the board (preload library)
//  File       : pcsamp.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-12
// ----------------------------------------------------------------------------------
//  Description: A thread of the library sends SIGPROF to each thread of the process each 1 ms of
//               wall time. The handler of each thread writes one line into the file PCSAMP_OUT:
//               "S <tid> <pc> <lr> <ms>" (hexadecimal numbers, ms is CLOCK_MONOTONIC). The file
//               starts with /proc/self/maps. A thread that waits gives a PC in libc. Thus the
//               samples show the wait time and the work time of each thread.
//               Build (aarch64, sysroot of the board):
//                 clang-18 --target=aarch64-linux-gnu --sysroot=$RECOMP_SYSROOT -O2 -fPIC -shared
//                   --ld-path=$RECOMP_LD -L$RECOMP_SYSROOT/ldscripts -o pcsamp.so pcsamp.c -lpthread
//               Use: LD_PRELOAD=/path/pcsamp.so PCSAMP_OUT=/path/samp.txt <program>
//               Evaluation: pcsamp-sym.py (the same directory).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
static int fd = -1;
static char *hex(char *p, unsigned long v) {
    char t[16]; int k = 0;
    do { t[k++] = "0123456789abcdef"[v & 15]; v >>= 4; } while (v);
    while (k) *p++ = t[--k];
    return p;
}
static void on_prof(int sig, siginfo_t *si, void *uc) {
    (void)sig; (void)si;
    ucontext_t *u = (ucontext_t *)uc;
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    char line[96], *p = line;
    *p++ = 'S'; *p++ = ' ';
    p = hex(p, (unsigned long)syscall(SYS_gettid)); *p++ = ' ';
    p = hex(p, u->uc_mcontext.pc); *p++ = ' ';
    p = hex(p, u->uc_mcontext.regs[30]); *p++ = ' ';
    p = hex(p, (unsigned long)ts.tv_sec * 1000ul + (unsigned long)ts.tv_nsec / 1000000ul); *p++ = '\n';
    if (write(fd, line, p - line) < 0) {}
}
static void *sampler(void *a) {
    (void)a;
    const int me = (int)syscall(SYS_gettid), pid = getpid();
    int tids[64], n = 0, round = 0;
    for (;;) {
        if (round++ % 200 == 0) {
            n = 0;
            DIR *d = opendir("/proc/self/task");
            struct dirent *e;
            while (d && (e = readdir(d)) && n < 64) { int t = atoi(e->d_name); if (t > 0 && t != me) tids[n++] = t; }
            if (d) closedir(d);
        }
        for (int i = 0; i < n; ++i) syscall(SYS_tgkill, pid, tids[i], SIGPROF);
        struct timespec ts = {0, 1000000}; nanosleep(&ts, 0);
    }
    return 0;
}
__attribute__((constructor)) static void init(void) {
    const char *o = getenv("PCSAMP_OUT");
    if (!o) return;
    fd = open(o, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    int m = open("/proc/self/maps", O_RDONLY);
    char b[4096]; long r;
    while ((r = read(m, b, sizeof b)) > 0) { if (write(fd, b, r) < 0) break; }
    close(m);
    struct sigaction sa; memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_prof; sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGPROF, &sa, 0);
    sigset_t s, old; sigemptyset(&s); sigaddset(&s, SIGPROF);
    pthread_sigmask(SIG_BLOCK, &s, &old);
    pthread_t t; pthread_create(&t, 0, sampler, 0);
    pthread_sigmask(SIG_SETMASK, &old, 0);
}
