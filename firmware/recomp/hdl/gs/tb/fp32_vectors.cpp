// -----------------------------------------------------------------------------
// Title      : Vectors for the fp32 units from the x86 float unit (PLAN M5)
// File       : fp32_vectors.cpp
// Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
// Company    : OHRZ
// Created    : 2026-11-07
// -----------------------------------------------------------------------------
// Description:
// Writes the vector file of fp32_tb. The expected results come from the real x86
// instructions. Inline assembler fixes the instruction and the order of the
// operands. Thus the compiler cannot swap the operands of an addition (the x86 unit
// gives the first operand if both operands are NaN) and cannot fold a constant.
//   addss, subss, mulss, divss : dst = dst op src, dst is the first operand
//   cvtsi2ss                   : int32 to float, round to nearest even
//   cvttss2si                  : float to int32, truncation
//   floor: floorf (library, exact) and then cvttss2si
// Compile: clang++ -std=c++20 -O2 -ffp-contract=off -fno-fast-math fp32_vectors.cpp
// Usage:   fp32_vectors <output file> [vectors for each operation] [seed] [direct]
// direct adds 32 fixed boundary cases before each operation's generated cases.
// The default is 2000000 vectors for each of the 7 operations.
// Line format (hexadecimal, 8 digits, one line for each vector):
//   <op> <a> <b> <result>
//   op: A add, S sub, M mul, D div, I int to float (a is the int, b is 0),
//       T float to int truncation (b is 0), F float to int floor (b is 0).
// The lines of one operation are together, in the order of the letters above.
// The program counts the NaN, infinity, denormal and zero results of the float
// results for information (on stderr).
// -----------------------------------------------------------------------------
// Copyright (c) 2026 by OHRZ
// -----------------------------------------------------------------------------
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

static inline float u2f(uint32_t u) { float f; std::memcpy(&f, &u, 4); return f; }
static inline uint32_t f2u(float f) { uint32_t u; std::memcpy(&u, &f, 4); return u; }

static inline uint32_t x_add(uint32_t a, uint32_t b) {
  float fa = u2f(a), fb = u2f(b);
  asm("addss %1, %0" : "+x"(fa) : "x"(fb));
  return f2u(fa);
}
static inline uint32_t x_sub(uint32_t a, uint32_t b) {
  float fa = u2f(a), fb = u2f(b);
  asm("subss %1, %0" : "+x"(fa) : "x"(fb));
  return f2u(fa);
}
static inline uint32_t x_mul(uint32_t a, uint32_t b) {
  float fa = u2f(a), fb = u2f(b);
  asm("mulss %1, %0" : "+x"(fa) : "x"(fb));
  return f2u(fa);
}
static inline uint32_t x_div(uint32_t a, uint32_t b) {
  float fa = u2f(a), fb = u2f(b);
  asm("divss %1, %0" : "+x"(fa) : "x"(fb));
  return f2u(fa);
}
static inline uint32_t x_i2f(uint32_t a) {
  float f;
  int32_t i = (int32_t)a;
  asm("pxor %0, %0\n\tcvtsi2ss %1, %0" : "=&x"(f) : "r"(i));
  return f2u(f);
}
static inline uint32_t x_f2i(float f) {
  int32_t i;
  asm("cvttss2si %1, %0" : "=r"(i) : "x"(f));
  return (uint32_t)i;
}
static inline uint32_t x_trunc(uint32_t a) { return x_f2i(u2f(a)); }
static inline uint32_t x_floor(uint32_t a) {
  volatile float fl = floorf(u2f(a));  // floorf is exact. volatile keeps the C library call.
  return x_f2i(fl);
}

static std::mt19937_64 rng;
static uint32_t rnd() { return (uint32_t)rng(); }
static uint32_t below(uint32_t n) { return n ? (uint32_t)(rng() % n) : 0; }
static int range(int lo, int hi) { return lo + (int)below((uint32_t)(hi - lo + 1)); }

static uint32_t mk(uint32_t s, uint32_t e, uint32_t f) { return (s << 31) | ((e & 0xFF) << 23) | (f & 0x7FFFFF); }
static uint32_t rnd_frac() {
  // fractions with many zero or one bits at the ends give halfway and carry cases
  switch (below(6)) {
    case 0: return 0x7FFFFF - below(4);
    case 1: return below(4);
    case 2: return rnd() & 0x7FFFFF & (0xFFFFFFFFu << below(23));
    case 3: return (rnd() & 0x7FFFFF) | (0x7FFFFFu >> below(23));
    default: return rnd() & 0x7FFFFF;
  }
}
static uint32_t clamp_exp(int e) { return (uint32_t)(e < 0 ? 0 : (e > 254 ? 254 : e)); }

static std::vector<uint32_t> edges;
static void init_edges() {
  const uint32_t base[] = {
    0x00000000, 0x80000000, 0x00000001, 0x80000001, 0x00000002, 0x007FFFFF, 0x807FFFFF, 0x00400000,
    0x00800000, 0x80800000, 0x00800001, 0x00FFFFFF, 0x3F7FFFFF, 0x3F800000, 0xBF800000, 0x3F800001,
    0x3F000000, 0x3E800000, 0x40000000, 0xC0000000, 0x40400000, 0x40490FDB, 0x3DCCCCCD, 0x41200000,
    0x437F0000, 0x3B800000, 0x4B800000, 0x4B000000, 0x4B7FFFFF, 0x4B000001, 0x4CFFFFFF, 0x4F000000,
    0xCF000000, 0x4EFFFFFF, 0xCEFFFFFF, 0x4F000001, 0x7F7FFFFF, 0xFF7FFFFF, 0x7F000000, 0x7E800000,
    0x7F800000, 0xFF800000, 0x7FC00000, 0xFFC00000, 0x7F800001, 0xFF800001, 0x7FBFFFFF, 0x7FC00001,
    0xFFC12345, 0x7FFFFFFF, 0x00000003, 0x34000000, 0x33800000, 0x33000000, 0x32FFFFFF, 0x1A000000,
    0x65000000, 0x0F800000, 0x4B7FFFFE, 0xCB7FFFFF, 0x3FC00000,
  };
  for (uint32_t v : base) edges.push_back(v);
}

// A float from a small integer n (a few bits) and a power of two: n * 2^e
static uint32_t small_float(int bits, int e, bool sign) {
  uint32_t n = (rnd() & ((1u << bits) - 1)) | (1u << (bits - 1));
  float f = ldexpf((float)n, e);
  uint32_t u = f2u(f);
  return sign ? (u ^ 0x80000000u) : u;
}

static uint32_t gs_value() {
  switch (below(7)) {
    case 0: return f2u((float)range(-65536, 65536) / 16.0f);      // 1/16 multiples
    case 1: return f2u((float)range(0, 255));                       // colour
    case 2: return f2u((float)range(0, 256) / 256.0f);              // weight
    case 3: return f2u(ldexpf((float)(rnd() & 0xFFFFFF), -24));     // [0,1)
    case 4: return f2u(2048.0f + (float)range(0, 32768) / 16.0f);   // coordinate
    case 5: return f2u((float)range(-1024, 1024) / 4096.0f);
    default: return f2u(((float)range(-2000, 2000)) * 0.0625f + (float)(range(0, 15)) / 256.0f);
  }
}

static uint32_t denorm_mix() {
  switch (below(6)) {
    case 0: return mk(rnd() & 1, 0, rnd_frac());
    case 1: return mk(rnd() & 1, 1, rnd_frac());
    case 2: return mk(rnd() & 1, 2 + below(3), rnd_frac());
    case 3: return mk(rnd() & 1, 0, 1u << below(23));
    case 4: return mk(rnd() & 1, 100 + below(40), rnd_frac());
    default: return mk(rnd() & 1, below(30), rnd());
  }
}

// op: 0 add, 1 sub, 2 mul, 3 div
static void gen_binary(int op, uint64_t i, uint32_t &a, uint32_t &b) {
  const uint64_t ne = edges.size();
  switch (i % 12) {
    case 0: case 1: a = rnd(); b = rnd(); break;
    case 2: case 3: {  // exponents close
      int ea = range(1, 254);
      a = mk(rnd() & 1, ea, rnd_frac());
      b = mk(rnd() & 1, clamp_exp(ea + range(-3, 3)), rnd_frac());
      break;
    }
    case 4: {  // cancellation: b is about -a (add) or about a (sub)
      a = rnd();
      uint32_t mag = (a & 0x7FFFFFFF) + (uint32_t)range(-8, 8);
      b = (mag & 0x7FFFFFFF) | ((a ^ ((op == 1) ? 0 : 0x80000000u)) & 0x80000000u);
      if (rnd() & 1) { uint32_t t = a; a = b; b = t; }
      break;
    }
    case 5: case 6: {  // few bits: halfway cases
      int e1 = range(-20, 20), e2 = range(-20, 20);
      if (op == 0 || op == 1) e2 = e1 + range(-30, 30);
      int bits1 = range(1, 24), bits2 = range(1, 24);
      if (op == 2) { int tot = range(23, 27); bits1 = range(1, 24); bits2 = tot - bits1; if (bits2 < 1) bits2 = 1; if (bits2 > 24) bits2 = 24; }
      a = small_float(bits1, e1, rnd() & 1);
      b = small_float(bits2, e2, rnd() & 1);
      if (op == 3 && (rnd() & 1)) {  // exact quotient of integers
        uint32_t q = 1 + below(5000), d = 1 + below(5000);
        a = f2u((float)(q * d)); b = f2u((float)d);
        if (rnd() & 1) a ^= 0x80000000u;
      }
      break;
    }
    case 7: a = denorm_mix(); b = (rnd() & 1) ? denorm_mix() : rnd(); if (rnd() & 1) { uint32_t t = a; a = b; b = t; } break;
    case 8: a = gs_value(); b = gs_value(); break;
    case 9: {  // near overflow and near underflow
      int ea = range(1, 254), eb;
      if (op == 2) eb = 127 - ea + range(-30, 30);
      else if (op == 3) eb = ea + 127 + range(-30, 30);
      else eb = ea + range(-26, 26);
      if (below(4) == 0) { ea = range(240, 254); eb = (op == 3) ? range(1, 15) : range(240, 254); }
      a = mk(rnd() & 1, clamp_exp(ea), rnd_frac());
      b = mk(rnd() & 1, clamp_exp(eb), rnd_frac());
      break;
    }
    case 10: {  // an edge value with a random value
      uint32_t e = edges[below(ne)], r = (rnd() & 1) ? rnd() : denorm_mix();
      if (rnd() & 1) { a = e; b = r; } else { a = r; b = e; }
      break;
    }
    default: {  // all pairs of the edge values
      uint64_t k = (i / 12) % (ne * ne);
      a = edges[k / ne]; b = edges[k % ne];
      break;
    }
  }
}

static uint32_t int_value(uint64_t i) {
  static const int32_t ie[] = {0, 1, -1, 2, 3, 0x7FFFFFFF, (int32_t)0x80000000, (int32_t)0x80000001, 0x01000001, 0x01000003,
                               0x01000002, 0x00FFFFFF, 0x7FFFFFC0, 0x7FFFFFBF, 0x7FFFFF80, 0x7FFFFF7F, -16777217, 255, 256, 65535};
  const uint64_t n = sizeof(ie) / sizeof(ie[0]);
  switch (i % 8) {
    case 0: return rnd();
    case 1: return (uint32_t)((int32_t)rnd() >> below(32));           // random width, signed
    case 2: { int s = range(1, 7); return (uint32_t)(((rnd() & 0xFFFFFF) << s) | (1u << (s - 1)) | (rnd() & ((1u << (s - 1)) - 1) & (below(2) ? 0 : 0xFFFFFFFFu))); }
    case 3: { uint32_t v = 1u << below(32); return v + (uint32_t)range(-2, 2); }
    case 4: return ie[below(n)];
    case 5: return ie[(i / 8) % n];
    case 6: return (uint32_t)(int32_t)range(-300000, 300000);
    default: { int s = range(1, 8); uint32_t m = (rnd() >> 8) | 0x800000u; return (uint32_t)(((int32_t)((m << s) | (1u << (s - 1)))) * (below(2) ? 1 : -1)); }
  }
}

static uint32_t float_to_int_value(uint64_t i) {
  const uint64_t ne = edges.size();
  switch (i % 10) {
    case 0: return rnd();
    case 1: case 2: return mk(rnd() & 1, 100 + below(65), rnd_frac());       // exponent 100 to 164
    case 3: return gs_value() ^ ((rnd() & 1) ? 0x80000000u : 0);
    case 4: return edges[below(ne)];
    case 5: return edges[(i / 10) % ne];
    case 6: {  // n + 0.5, n - 1 ulp, n + 1 ulp
      float n = (float)range(-100000, 100000);
      uint32_t u = f2u(n + 0.5f);
      return u + (uint32_t)range(-1, 1);
    }
    case 7: return mk(rnd() & 1, 125 + below(5), rnd_frac());                // around 0.25 to 4
    case 8: return mk(rnd() & 1, 150 + below(11), rnd_frac());               // 2^23 to 2^33
    default: return denorm_mix();
  }
}

struct Stats { uint64_t n = 0, nan = 0, den = 0, zero = 0, inf = 0; };
static void note(Stats &s, uint32_t r) {
  s.n++;
  uint32_t e = (r >> 23) & 0xFF, f = r & 0x7FFFFF;
  if (e == 0xFF && f) s.nan++;
  else if (e == 0xFF) s.inf++;
  else if (e == 0 && f) s.den++;
  else if (e == 0) s.zero++;
}

int main(int argc, char **argv) {
  if (argc < 2) { std::fprintf(stderr, "usage: fp32_vectors <output file> [count] [seed]\n"); return 2; }
  const uint64_t count = argc > 2 ? std::strtoull(argv[2], nullptr, 0) : 2000000;
  const bool direct = argc > 4 && std::strcmp(argv[4], "direct") == 0;
  const uint32_t pairs[][2] = {
    {0x3f800000,0x40000000}, {0x3f800000,0x33800000}, {0x3f800001,0x33800000},
    {0x00800000,0x007fffff}, {0x3f800000,0xbf800000}, {0x80000000,0x00000000},
    {0x80000000,0x80000000}, {0x00000001,0x00000001}, {0x007fffff,0x00000001},
    {0x7f7fffff,0x7f7fffff}, {0x7f800000,0xff800000}, {0x7f800000,0x00000000},
    {0x00000000,0x00000000}, {0x3f800000,0x00000000}, {0xbf800000,0x80000000},
    {0x7fc12345,0xffc23456}, {0x7f812345,0x3f800000}, {0x3f800000,0xff812345},
    {0x00000001,0x3f000000}, {0x00000003,0x3f000000}, {0x00800000,0x3f7fffff},
    {0x3fc00000,0x40000000}, {0x40c00000,0x40000000}, {0x3f800000,0x40400000},
    {0x3f800000,0x3f800001}, {0x3fffffff,0x3fffffff}, {0x4b800001,0x3f7fffff},
    {0x00800001,0x00800001}, {0x7f7fffff,0x3f000000}, {0x3f800000,0x33000001},
    {0xbf800000,0x3f800001}, {0x80000001,0x00000001}
  };
  const uint32_t ints[] = {0,1,0xffffffff,0x80000000,0x7fffffff,0x01000001,0xfeffffff,0x01000003};
  const uint32_t floats[] = {0,0x80000000,0x3fc00000,0xbfc00000,0x4f000000,0xcf000000,
    0x4effffff,0xcf000001,0x00000001,0x80000001,0x7f800000,0xff800000,
    0x7fc12345,0x7f812345,0x3f7fffff,0xbf7fffff};
  rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 0) : 20261107);
  init_edges();
  FILE *f = std::fopen(argv[1], "w");
  if (!f) { std::perror(argv[1]); return 1; }
  const char ops[] = "ASMDITF";
  for (int k = 0; k < 7; k++) {
    Stats st;
    for (uint64_t i = 0; i < count + (direct ? 32 : 0); i++) {
      uint32_t a = 0, b = 0, r = 0;
      if (direct && i < 32) {
        a = pairs[i][0]; b = pairs[i][1];
        switch (ops[k]) {
          case 'A': r = x_add(a,b); break;
          case 'S': r = x_sub(a,b); break;
          case 'M': r = x_mul(a,b); break;
          case 'D': r = x_div(a,b); break;
          case 'I': a = ints[i % 8]; b = 0; r = x_i2f(a); break;
          case 'T': a = floats[i % 16]; b = 0; r = x_trunc(a); break;
          default: a = floats[i % 16]; b = 0; r = x_floor(a); break;
        }
      } else {
      const uint64_t j = i - (direct ? 32 : 0);
      switch (ops[k]) {
        case 'A': gen_binary(0, j, a, b); r = x_add(a, b); break;
        case 'S': gen_binary(1, j, a, b); r = x_sub(a, b); break;
        case 'M': gen_binary(2, j, a, b); r = x_mul(a, b); break;
        case 'D': gen_binary(3, j, a, b); r = x_div(a, b); break;
        case 'I': a = int_value(j); r = x_i2f(a); break;
        case 'T': a = float_to_int_value(j); r = x_trunc(a); break;
        default:  a = float_to_int_value(j); r = x_floor(a); break;
      }
      }
      std::fprintf(f, "%c %08x %08x %08x\n", ops[k], a, b, r);
      note(st, r);
    }
    if (ops[k] == 'T' || ops[k] == 'F') {
      std::fprintf(stderr, "%c: %llu vectors\n", ops[k], (unsigned long long)st.n);
      continue;
    }
    std::fprintf(stderr, "%c: %llu vectors, results: %llu NaN, %llu inf, %llu denormal, %llu zero\n", ops[k],
                 (unsigned long long)st.n, (unsigned long long)st.nan, (unsigned long long)st.inf,
                 (unsigned long long)st.den, (unsigned long long)st.zero);
  }
  std::fclose(f);
  return 0;
}
