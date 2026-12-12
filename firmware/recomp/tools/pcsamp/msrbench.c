// ----------------------------------------------------------------------------------
//  Title      : Time of an FPCR mode switch on the board
//  File       : msrbench.c
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-12-06
// ----------------------------------------------------------------------------------
//  Description: Three loops of a vector add: without a switch, with MRS, MSR and MSR (the form of
//               vu::add4 in vu.hpp), and with two MSR. Output: ns for each iteration (KNOWLEDGE K309).
//               Build: as perfsamp.c. Use: taskset -c 3 msrbench
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <stdio.h>
#include <stdint.h>
#include <time.h>
#include <arm_neon.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
int main(void) {
    const long n = 50000000;
    float32x4_t a = vdupq_n_f32(1.5f), b = vdupq_n_f32(0.25f);
    for (int mode = 0; mode < 3; ++mode) {
        double t0 = now();
        for (long i = 0; i < n; ++i) {
            uint64_t old, m;
            if (mode == 1) {
                asm volatile("mrs %0, fpcr" : "=r"(old));
                m = old | (1u << 24) | (3u << 22);
                asm volatile("msr fpcr, %2" : "+w"(a), "+w"(b) : "r"(m));
            }
            a = vaddq_f32(a, b);
            asm volatile("" : "+w"(a));
            if (mode == 1) asm volatile("msr fpcr, %1" : "+w"(a) : "r"(old));
            if (mode == 2) { asm volatile("msr fpcr, %0" :: "r"((uint64_t)(3u << 22)) : "memory"); asm volatile("msr fpcr, %0" :: "r"((uint64_t)0) : "memory"); }
        }
        double t = now() - t0;
        printf("mode %d (%s): %.2f ns per iteration\n", mode, mode == 0 ? "add only" : mode == 1 ? "mrs, msr, add, msr" : "add, msr, msr", t / n * 1e9);
    }
    printf("%f\n", vgetq_lane_f32(a, 0));
    return 0;
}
