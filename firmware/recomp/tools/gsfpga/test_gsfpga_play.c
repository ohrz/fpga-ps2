/*
 * Title   : Host test of gsfpga_play with a model of the register block
 * File    : test_gsfpga_play.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * The test runs the engine of gsfpga_play (gsfpga_play.c) and the library gsfpga against a C model of
 * the register block. The model is a smaller version of the model in test_gsfpga.c. It has the parts
 * that the replay depends on:
 *   - a GIF reader that takes the quadwords out of the ring memory by random amounts. It copies each
 *     quadword into a capture buffer. It checks the pointer protocol: GIF_WR_PTR is a multiple of 16
 *     and inside the ring, the ring never holds more than size - 1 quadwords, GIF_BASE and GIF_SIZE
 *     change only while the reader is stopped, the enable comes with GIF_WR_PTR 0.
 *   - GIF idle (ring empty and core latency over), GIF error, a core that never gets idle
 *   - the privileged registers, CSR with the RESET bit, DISP_CTRL with START, frames (done, drop,
 *     no picture, hang), a vsync counter with the NTSC or PAL period, the flush
 *   - an event log: each CSR RESET and each START with the number of quadwords that the GIF reader
 *     took before, and the display registers at the START
 * The model has a virtual time. Only the delay functions move it, so the test is fast and has the
 * same result in each run.
 *
 * A generator writes synthetic dumps and keeps the expected GIF stream, the expected events and the
 * expected statistics. The test compares the capture buffer with the expected stream bit for bit.
 * A second part runs the real dump firmware/build/zcu106/recomp/homebrew/x86/graph/gs.dump (or the
 * files on the command line) if it exists. An own scanner in this file gives the expected values.
 * A third part uses a plain file as register block and as ring (the real memory-mapped backend).
 * The times of --times are checked against fixed delays of the model (setup, core latency, one slow
 * frame, the timer). The parts must not overlap: the sum of the parts is not more than the total.
 * Output: "N checks, M errors". Exit code 1 if M is not 0.
 */

#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "gsfpga.h"
#include "gsfpga_play.h"

/* ------------------------------------------------------------------------- */
/* Check macro                                                               */
/* ------------------------------------------------------------------------- */

static unsigned n_checks;
static unsigned n_errors;
static const char *g_case = "";

#define CHECK(cond, ...)                                      \
  do {                                                        \
    n_checks++;                                               \
    if (!(cond)) {                                            \
      n_errors++;                                             \
      if (n_errors <= 60u) {                                  \
        printf("ERROR line %d (%s): ", __LINE__, g_case);     \
        printf(__VA_ARGS__);                                  \
        printf("\n");                                         \
      }                                                       \
    }                                                         \
  } while (0)

#define U(x) ((unsigned long long)(x))

static uint32_t rng_next(uint32_t *s) {
  uint32_t x = *s;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *s = x;
  return x;
}

static uint64_t rng64(uint32_t *s) {
  uint64_t hi = rng_next(s);
  return (hi << 32) | rng_next(s);
}

static void put64(uint8_t *p, uint64_t v) {
  unsigned i;
  for (i = 0; i < 8u; i++) p[i] = (uint8_t)(v >> (8u * i));
}

static void put32(uint8_t *p, uint32_t v) {
  unsigned i;
  for (i = 0; i < 4u; i++) p[i] = (uint8_t)(v >> (8u * i));
}

static uint64_t get64(const uint8_t *p) {
  uint64_t v = 0;
  unsigned i;
  for (i = 0; i < 8u; i++) v |= (uint64_t)p[i] << (8u * i);
  return v;
}

static uint32_t get32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }

/* ------------------------------------------------------------------------- */
/* Model of the register block                                               */
/* ------------------------------------------------------------------------- */

#define RING_PHYS      0x08000000ull
#define RING_MEM_BYTES (1u << 20)
#define FB_PHYS        0x0A000000ull
#define FB_W           16u
#define FB_H           8u
#define FB_STRIDE      64u
#define FB_BUF_BYTES   (FB_STRIDE * FB_H)
#define FB_MEM_BYTES   4096u
#define FB_FILL        0xA5u
#define WORDS          (GS_REGS_BLOCK_SIZE / 4u)
#define EV_MAX         2048u
#define IMR_SHIFT      8u
#define FRAME_TAIL_US  3u
#define PERIOD_NTSC_US 16683u
#define PERIOD_PAL_US  20000u
#define QW             16u

enum { EV_RESET = 1, EV_START = 2 };

typedef struct ev {
  int kind;
  uint64_t qw;      /* quadwords that the GIF reader took before the event */
  uint64_t reg[6];  /* START: PMODE, SMODE2, DISPFB1, DISPFB2, DISPLAY1, DISPLAY2 */
  uint32_t disp;    /* START: DISP_CTRL without START */
} ev_t;

typedef struct model {
  uint32_t id;
  uint64_t now;
  uint32_t rng;
  uint32_t w[WORDS];
  /* GIF */
  int gif_en;
  uint64_t gif_stop_done_at;
  uint64_t busy_until;
  uint32_t core_lat_us;
  int core_stuck;
  int gif_error;
  uint64_t error_after_qw; /* 0: never */
  uint32_t gif_base, gif_size, gif_wr, gif_rd, gif_unread;
  uint32_t rate_max;
  const uint8_t *ring_mem;
  uint8_t *cap;
  size_t cap_len, cap_cap;
  uint64_t consumed;
  unsigned wr_wraps;
  unsigned stops;
  uint32_t wr_at_stop;
  unsigned wraps_at_stop;
  unsigned overrun, protocol, ptr_writes;
  /* display */
  uint32_t fb_base[2];
  int front;
  uint32_t frames, drops;
  int frame_busy;
  uint64_t frame_end;
  uint64_t tail_end;
  uint32_t frame_us;
  unsigned frame_starts;  /* frames started (1 = the first) */
  unsigned slow_frame_no; /* this frame takes slow_frame_us in place of frame_us (0: none) */
  uint32_t slow_frame_us;
  uint32_t disp_bits;
  unsigned start_pulses, start_while_busy;
  uint32_t disp_log[8]; /* the first values written to DISP_CTRL */
  unsigned ndisp;
  int force_no_picture, hang_frame, drop_all, no_vsync, err_on_flush;
  uint32_t vsync_count;
  uint64_t next_vsync;
  int irq_done, irq_drop;
  uint32_t irq_en;
  unsigned bad_irq_status_writes;
  /* CSR */
  uint32_t csr_ev;
  unsigned gs_resets;
  unsigned bad_csr_writes;
  /* flush */
  int flush_done;
  int mem_error;
  unsigned flushes;
  unsigned mem_err_clears;
  unsigned bad_mem_status_writes;
  /* interrupt backend */
  int armed;
  unsigned close_calls;
  unsigned writes, reads;
  /* event log */
  ev_t ev[EV_MAX];
  unsigned nev;
  unsigned ev_overflow;
} model_t;

static int m_gif_idle(const model_t *m) {
  if (m->core_stuck && m->gif_en) return 0; /* a core that stops while the reader runs */
  if (m->gif_en) return m->gif_unread == 0u && m->now >= m->busy_until;
  return m->now >= m->gif_stop_done_at;
}

static int m_busy(const model_t *m) { return m->frame_busy || m->now < m->tail_end; }

static int m_irq_line(const model_t *m) {
  uint32_t masked = (m->w[GS_REGS_OFF_IMR / 4u] >> IMR_SHIFT) & GS_REGS_CSR_EVENT_MASK;
  int pending = (m->csr_ev & ~masked & GS_REGS_CSR_EVENT_MASK) != 0u;
  return pending || (m->irq_done && (m->irq_en & GS_REGS_IRQ_EN_FRAME_DONE) != 0u) ||
         (m_gif_idle(m) && (m->irq_en & GS_REGS_IRQ_EN_GIF_IDLE) != 0u) ||
         (m->irq_drop && (m->irq_en & GS_REGS_IRQ_EN_FRAME_DROP) != 0u);
}

static void cap_add(model_t *m, const uint8_t *q) {
  if (m->cap_len + QW > m->cap_cap) {
    size_t n = m->cap_cap == 0u ? 65536u : m->cap_cap * 2u;
    uint8_t *p = realloc(m->cap, n);
    if (p == NULL) {
      printf("out of memory\n");
      exit(2);
    }
    m->cap = p;
    m->cap_cap = n;
  }
  memcpy(m->cap + m->cap_len, q, QW);
  m->cap_len += QW;
}

/* The GIF reader takes a random number of announced quadwords. */
static void m_consume(model_t *m) {
  uint32_t k;
  if (!m->gif_en || m->gif_error || m->rate_max == 0u) return;
  k = rng_next(&m->rng) % (m->rate_max + 1u);
  while (k > 0u && m->gif_unread > 0u) {
    cap_add(m, m->ring_mem + (m->gif_base - RING_PHYS) + (size_t)m->gif_rd * QW);
    m->consumed++;
    m->gif_rd = (m->gif_rd + 1u) % (m->gif_size / QW);
    m->gif_unread--;
    m->busy_until = m->now + m->core_lat_us;
    k--;
    if (m->error_after_qw != 0u && m->consumed >= m->error_after_qw) {
      m->gif_error = 1;
      break;
    }
  }
}

static void m_log(model_t *m, int kind) {
  ev_t *e;
  if (m->nev >= EV_MAX) {
    m->ev_overflow++;
    return;
  }
  e = &m->ev[m->nev++];
  memset(e, 0, sizeof *e);
  e->kind = kind;
  e->qw = m->consumed;
  if (kind == EV_START) {
    static const uint32_t offs[6] = {GS_REGS_OFF_PMODE,    GS_REGS_OFF_SMODE2,   GS_REGS_OFF_DISPFB1,
                                     GS_REGS_OFF_DISPFB2,  GS_REGS_OFF_DISPLAY1, GS_REGS_OFF_DISPLAY2};
    unsigned i;
    for (i = 0; i < 6u; i++) e->reg[i] = (uint64_t)m->w[offs[i] / 4u] | ((uint64_t)m->w[offs[i] / 4u + 1u] << 32);
    e->disp = m->disp_bits;
  }
}

static void m_start_frame(model_t *m) {
  m->frame_starts++;
  m->frame_busy = 1;
  m->frame_end = m->hang_frame ? UINT64_MAX : m->now + (m->frame_starts == m->slow_frame_no ? m->slow_frame_us : m->frame_us);
}

static void m_tick(model_t *m) {
  m->now++;
  if (m->frame_busy && m->now >= m->frame_end) {
    m->frame_busy = 0;
    m->tail_end = m->now + FRAME_TAIL_US;
    if (m->drop_all) {
      m->drops++;
      m->irq_drop = 1;
    } else {
      m->frames++;
      m->front = !m->front;
      m->irq_done = 1;
    }
  }
  if (!m->no_vsync && m->now >= m->next_vsync) {
    m->vsync_count++;
    m->csr_ev |= GS_REGS_CSR_VSINT;
    /* gs_vtimer takes PAL at the vsync */
    m->next_vsync += (m->disp_bits & GS_REGS_DISP_CTRL_PAL) != 0u ? PERIOD_PAL_US : PERIOD_NTSC_US;
  }
}

static void m_advance(model_t *m, uint32_t us) {
  uint32_t i;
  for (i = 0; i < us; i++) m_tick(m);
}

static uint32_t m_read(model_t *m, uint32_t off) {
  uint32_t v = 0u;
  m->reads++;
  switch (off) {
  case GS_REGS_OFF_ID: v = m->id; break;
  case GS_REGS_OFF_GIF_CTRL: v = m->gif_en ? GS_REGS_GIF_CTRL_ENABLE : 0u; break;
  case GS_REGS_OFF_GIF_STATUS:
    v = (m_gif_idle(m) ? GS_REGS_GIF_STATUS_IDLE : 0u) | (m->gif_error ? GS_REGS_GIF_STATUS_ERROR : 0u);
    break;
  case GS_REGS_OFF_GIF_BASE: v = m->gif_base; break;
  case GS_REGS_OFF_GIF_SIZE: v = m->gif_size; break;
  case GS_REGS_OFF_GIF_WR_PTR: v = m->gif_wr * QW; break;
  case GS_REGS_OFF_GIF_RD_PTR:
    if ((rng_next(&m->rng) & 1u) != 0u) m_consume(m); /* the PL runs between two reads */
    v = m->gif_rd * QW;
    break;
  case GS_REGS_OFF_FB_BASE0: v = m->fb_base[0]; break;
  case GS_REGS_OFF_FB_BASE1: v = m->fb_base[1]; break;
  case GS_REGS_OFF_FB_STATUS: v = (m->frame_busy ? GS_REGS_FB_STATUS_BUSY : 0u) | (m->front ? GS_REGS_FB_STATUS_FRONT : 0u); break;
  case GS_REGS_OFF_FB_COUNT: v = (m->drops << GS_REGS_FB_COUNT_DROPS_SHIFT) | (m->frames & GS_REGS_FB_COUNT_FRAMES_MASK); break;
  case GS_REGS_OFF_MEM_STATUS:
    v = (m->mem_error ? GS_REGS_MEM_STATUS_ERROR : 0u) | (m->flush_done ? GS_REGS_MEM_STATUS_FLUSH_DONE : 0u);
    break;
  case GS_REGS_OFF_DISP_CTRL: v = m->disp_bits; break;
  case GS_REGS_OFF_DISP_STATUS: v = m_busy(m) ? GS_REGS_DISP_STATUS_BUSY : 0u; break;
  case GS_REGS_OFF_VSYNC_COUNT: v = m->vsync_count; break;
  case GS_REGS_OFF_IRQ_ENABLE: v = m->irq_en; break;
  case GS_REGS_OFF_IRQ_STATUS:
    v = (m->irq_done ? GS_REGS_IRQ_ST_FRAME_DONE : 0u) | (m_gif_idle(m) ? GS_REGS_IRQ_ST_GIF_IDLE : 0u) |
        (m->irq_drop ? GS_REGS_IRQ_ST_FRAME_DROP : 0u);
    break;
  case GS_REGS_OFF_CSR: v = GS_REGS_CSR_RESET_VALUE | m->csr_ev; break;
  default:
    /* performance counters: the number of reads, near the wrap (the difference must be more than 0) */
    if (off >= GS_REGS_OFF_PERF_CORE && off <= GS_REGS_OFF_MEM_FILL) v = 0xFFFFFF00u + (uint32_t)m->reads;
    if (off >= GS_REGS_OFF_PMODE && off < GS_REGS_OFF_SIGLBLID + 2u * sizeof(uint32_t) && off != GS_REGS_OFF_CSR + 4u) v = m->w[off / 4u];
    break;
  }
  return v;
}

static void m_write(model_t *m, uint32_t off, uint32_t v) {
  m->writes++;
  switch (off) {
  case GS_REGS_OFF_GIF_CTRL: {
    int en = (v & GS_REGS_GIF_CTRL_ENABLE) != 0u;
    if (en && !m->gif_en) {
      if (!m_gif_idle(m)) m->protocol++;
      if (m->gif_wr != 0u) m->protocol++;
      m->gif_rd = 0u;
      m->gif_unread = 0u;
      m->gif_en = 1;
    } else if (!en && m->gif_en) {
      m->stops++;
      m->wr_at_stop = m->gif_wr;
      m->wraps_at_stop = m->wr_wraps;
      m->gif_en = 0;
      m->gif_stop_done_at = m->now + 2u;
      m->gif_rd = 0u;
      m->gif_unread = 0u;
      m->gif_error = 0;
    }
    break;
  }
  case GS_REGS_OFF_GIF_BASE:
  case GS_REGS_OFF_GIF_SIZE:
    if (m->gif_en || m->now < m->gif_stop_done_at) m->protocol++;
    if (off == GS_REGS_OFF_GIF_BASE)
      m->gif_base = v;
    else
      m->gif_size = v;
    break;
  case GS_REGS_OFF_GIF_WR_PTR: {
    uint32_t nq = m->gif_size / QW;
    uint32_t nw;
    if (!m->gif_en) {
      m->gif_wr = 0u;
      if (v != 0u) m->protocol++;
      break;
    }
    m->ptr_writes++;
    if ((v % QW) != 0u || v >= m->gif_size) {
      m->protocol++;
      break;
    }
    nw = v / QW;
    {
      uint32_t delta = (nw + nq - m->gif_wr) % nq;
      if (nw < m->gif_wr) m->wr_wraps++;
      if (m->gif_unread + delta > nq - 1u) m->overrun++;
      m->gif_unread += delta;
    }
    m->gif_wr = nw;
    break;
  }
  case GS_REGS_OFF_FB_BASE0: m->fb_base[0] = v; break;
  case GS_REGS_OFF_FB_BASE1: m->fb_base[1] = v; break;
  case GS_REGS_OFF_MEM_CTRL:
    if ((v & GS_REGS_MEM_CTRL_FLUSH) != 0u) {
      m->flushes++;
      m->flush_done = 1;
      if (m->err_on_flush) m->mem_error = 1; /* an AXI error of the flush */
    }
    break;
  case GS_REGS_OFF_MEM_STATUS:
    /* CLEAR_DONE (bit 4) is W1C: gsfpga_reset clears it */
    if ((v & ~(GS_REGS_MEM_STATUS_FLUSH_DONE | GS_REGS_MEM_STATUS_ERROR | GS_REGS_MEM_STATUS_CLEAR_DONE)) != 0u)
      m->bad_mem_status_writes++;
    if ((v & GS_REGS_MEM_STATUS_FLUSH_DONE) != 0u) m->flush_done = 0;
    if ((v & GS_REGS_MEM_STATUS_ERROR) != 0u) {
      m->mem_err_clears++;
      m->mem_error = 0;
    }
    break;
  case GS_REGS_OFF_DISP_CTRL:
    if (m->ndisp < 8u) m->disp_log[m->ndisp] = v;
    m->ndisp++;
    m->disp_bits = v & GSFPGA_DISP_FLAGS_MASK;
    if ((v & GS_REGS_DISP_CTRL_START) != 0u) {
      m->start_pulses++;
      if (m_busy(m)) {
        m->start_while_busy++;
      } else {
        m_log(m, EV_START);
        if ((m->w[GS_REGS_OFF_PMODE / 4u] & 3u) != 0u && !m->force_no_picture) m_start_frame(m);
      }
    }
    break;
  case GS_REGS_OFF_IRQ_ENABLE: m->irq_en = v & (GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_GIF_IDLE | GS_REGS_IRQ_EN_FRAME_DROP); break;
  case GS_REGS_OFF_IRQ_STATUS:
    if ((v & GS_REGS_IRQ_ST_FRAME_DONE) != 0u) m->irq_done = 0;
    if ((v & GS_REGS_IRQ_ST_FRAME_DROP) != 0u) m->irq_drop = 0;
    if ((v & ~(GS_REGS_IRQ_ST_FRAME_DONE | GS_REGS_IRQ_ST_FRAME_DROP)) != 0u) m->bad_irq_status_writes++;
    break;
  case GS_REGS_OFF_CSR:
    if ((v & ~(GS_REGS_CSR_EVENT_MASK | GS_REGS_CSR_RESET)) != 0u) m->bad_csr_writes++;
    m->csr_ev &= ~(v & GS_REGS_CSR_EVENT_MASK);
    if ((v & GS_REGS_CSR_RESET) != 0u) {
      m->gs_resets++;
      m->csr_ev = 0u;
      m_log(m, EV_RESET);
    }
    break;
  default:
    if (off >= GS_REGS_OFF_PMODE && off < GS_REGS_OFF_SIGLBLID + 2u * sizeof(uint32_t) && off != GS_REGS_OFF_CSR + 4u) m->w[off / 4u] = v;
    break;
  }
}

static uint32_t op_read32(void *ctx, uint32_t off) { return m_read(ctx, off); }
static void op_write32(void *ctx, uint32_t off, uint32_t v) { m_write(ctx, off, v); }

static void op_delay_us(void *ctx, uint32_t us) {
  model_t *m = ctx;
  m_advance(m, us);
  m_consume(m);
}

static uint64_t op_now_us(void *ctx) { return ((model_t *)ctx)->now; }

static int op_irq_wait(void *ctx, uint32_t timeout_us) {
  model_t *m = ctx;
  uint32_t t;
  for (t = 0; t < timeout_us; t++) {
    if (m->armed && m_irq_line(m)) {
      m->armed = 0;
      return GSFPGA_OK;
    }
    m_tick(m);
    if ((t & 15u) == 0u) m_consume(m);
  }
  return GSFPGA_E_TIMEOUT;
}

static int op_irq_rearm(void *ctx) {
  ((model_t *)ctx)->armed = 1;
  return GSFPGA_OK;
}

static void op_close(void *ctx) { ((model_t *)ctx)->close_calls++; }

/* The clock of the engine is the clock of the model. */
static uint64_t clk_now(void *ctx) { return ((model_t *)ctx)->now; }

static void clk_sleep(void *ctx, uint32_t us) {
  model_t *m = ctx;
  m_advance(m, us);
  m_consume(m);
}

static _Alignas(4096) uint8_t ring_mem[RING_MEM_BYTES];
static _Alignas(4096) uint8_t fb_mem[FB_MEM_BYTES];

static gsfpga_ops_t model_ops(int with_irq) {
  gsfpga_ops_t ops;
  memset(&ops, 0, sizeof ops);
  ops.read32 = op_read32;
  ops.write32 = op_write32;
  ops.delay_us = op_delay_us;
  ops.now_us = op_now_us;
  ops.close = op_close;
  if (with_irq) {
    ops.irq_wait = op_irq_wait;
    ops.irq_rearm = op_irq_rearm;
  }
  return ops;
}

/* ------------------------------------------------------------------------- */
/* Rig: model, regions, options and environment                              */
/* ------------------------------------------------------------------------- */

typedef struct rig {
  model_t m;
  gsfpga_ops_t ops;
  gsfpga_region_t ring, fb;
  gsplay_env_t env;
  gsplay_opts_t o;
  gsplay_stats_t st;
  int rc;
  char dump_path[64]; /* o.dump points here */
  char out[8192];
  char err[8192];
} rig_t;

static rig_t *rig_new(uint32_t seed, int irq, uint32_t ring_bytes, uint32_t rate_max) {
  rig_t *r = calloc(1, sizeof *r);
  if (r == NULL) {
    printf("out of memory\n");
    exit(2);
  }
  memset(ring_mem, 0xEE, sizeof ring_mem);
  memset(fb_mem, FB_FILL, sizeof fb_mem);
  r->m.id = GS_REGS_ID_VALUE;
  r->m.rng = seed != 0u ? seed : 1u;
  r->m.w[GS_REGS_OFF_IMR / 4u] = GS_REGS_IMR_RESET_VALUE;
  r->m.ring_mem = ring_mem;
  r->m.rate_max = rate_max;
  r->m.core_lat_us = 2u;
  r->m.front = 1;
  r->m.frame_us = 200u;
  r->m.next_vsync = PERIOD_NTSC_US;
  r->m.armed = 1;
  r->ops = model_ops(irq);
  gsfpga_region_init(&r->ring, ring_mem, RING_PHYS, RING_MEM_BYTES, 0u);
  gsfpga_region_init(&r->fb, fb_mem, FB_PHYS, FB_MEM_BYTES, 0u);
  r->env.ops = &r->ops;
  r->env.ops_ctx = &r->m;
  r->env.ring_region = &r->ring;
  r->env.fb_region = &r->fb;
  r->env.now_us = clk_now;
  r->env.sleep_us = clk_sleep;
  r->env.clock_ctx = &r->m;
  gsplay_opts_default(&r->o);
  r->o.ring_size = ring_bytes;
  r->o.pace = GSPLAY_PACE_NONE;
  return r;
}

static void rig_free(rig_t *r) {
  free(r->m.cap);
  free(r);
}

static void slurp(FILE *f, char *buf, size_t n) {
  size_t got;
  fflush(f);
  rewind(f);
  got = fread(buf, 1, n - 1u, f);
  buf[got] = '\0';
}

/* The path of an open temporary file (see test_gsfpga.c) */
static void fd_path(FILE *f, char *path, size_t n) { snprintf(path, n, "/proc/self/fd/%d", fileno(f)); }

static int rig_run(rig_t *r, FILE *dump) {
  FILE *out = tmpfile();
  FILE *err = tmpfile();
  if (out == NULL || err == NULL) {
    printf("NOT RUN: tmpfile failed (%s)\n", strerror(errno));
    exit(2);
  }
  fflush(dump);
  fd_path(dump, r->dump_path, sizeof r->dump_path);
  r->o.dump = r->dump_path;
  r->env.out = out;
  r->env.err = err;
  memset(&r->st, 0, sizeof r->st);
  r->rc = gsplay_run(&r->o, &r->env, &r->st);
  slurp(out, r->out, sizeof r->out);
  slurp(err, r->err, sizeof r->err);
  fclose(out);
  fclose(err);
  return r->rc;
}

/* ------------------------------------------------------------------------- */
/* Expected values and dump generator                                        */
/* ------------------------------------------------------------------------- */

typedef struct gen {
  FILE *f;
  uint8_t *exp; /* the expected GIF stream */
  size_t exp_len, exp_cap;
  ev_t ev[EV_MAX]; /* the expected events */
  unsigned nev;
  gsplay_stats_t st; /* the expected statistics of the dump */
  int fb_on;         /* a VSYNC record with a circuit gives a START */
  int ext;           /* the expected EXT_VSYNC bit */
  int clear;         /* a RESET of kind 0 first sends the clear sequence */
  uint64_t qw;       /* quadwords in the expected stream */
  uint64_t period_us; /* the sum of the frame times of the VSYNC records (for the timer) */
  uint64_t vs_qw[16]; /* quadwords in the expected stream at each of the first VSYNC records */
  uint32_t rng;
} gen_t;

static void exp_add(gen_t *g, const uint8_t *p, size_t n) {
  if (g->exp_len + n > g->exp_cap) {
    size_t cap = g->exp_cap == 0u ? 65536u : g->exp_cap;
    uint8_t *q;
    while (g->exp_len + n > cap) cap *= 2u;
    q = realloc(g->exp, cap);
    if (q == NULL) {
      printf("out of memory\n");
      exit(2);
    }
    g->exp = q;
    g->exp_cap = cap;
  }
  memcpy(g->exp + g->exp_len, p, n);
  g->exp_len += n;
  g->qw = g->exp_len / QW;
}

static void gen_header(gen_t *g, uint32_t flags) {
  uint8_t h[16];
  memcpy(h, "FRGSDUMP", 8);
  put32(h + 8, 1u);
  put32(h + 12, flags);
  fwrite(h, 1, sizeof h, g->f);
}

/* The tool resets the FPGA GS at the start: the first event is a CSR RESET with no GIF data done. */
static void gen_start_event(gen_t *g) {
  ev_t *e = &g->ev[g->nev++];
  memset(e, 0, sizeof *e);
  e->kind = EV_RESET;
}

static void gen_init(gen_t *g, uint32_t seed) {
  memset(g, 0, sizeof *g);
  g->f = tmpfile();
  if (g->f == NULL) {
    printf("NOT RUN: tmpfile failed (%s)\n", strerror(errno));
    exit(2);
  }
  g->rng = seed != 0u ? seed : 1u;
  gen_header(g, 0u);
  gen_start_event(g);
}

static void gen_free(gen_t *g) {
  if (g->f != NULL) fclose(g->f);
  free(g->exp);
}

static void gen_rec(gen_t *g, uint8_t type, uint8_t arg, const void *payload, uint32_t len) {
  uint8_t h[8];
  h[0] = type;
  h[1] = arg;
  h[2] = 0;
  h[3] = 0;
  put32(h + 4, len);
  fwrite(h, 1, sizeof h, g->f);
  if (len != 0u) fwrite(payload, 1, len, g->f);
  g->st.records++;
}

/* GIF record: the expected stream gets the data. Tag counters are the job of the packet builders. */
static void gen_gif(gen_t *g, unsigned path, const uint8_t *p, size_t nqw) {
  gen_rec(g, 1, (uint8_t)path, p, (uint32_t)(nqw * QW));
  exp_add(g, p, nqw * QW);
  g->st.gif_records[path]++;
  g->st.gif_qw[path] += nqw;
}

static void gen_read(gen_t *g, uint32_t qwords) {
  uint8_t b[4];
  put32(b, qwords);
  gen_rec(g, 2, 0, b, 4u);
  g->st.read_records++;
  g->st.read_qw += qwords;
}

/* The clear sequence of --clear-gs-mem, written from the rules of the GS (not from the code of the tool) */
static void exp_clear(gen_t *g) {
  uint8_t b[QW];
  uint64_t left = 262144u;
  unsigned i;
  const uint64_t head[10] = {
      0x1000000000008004ull, 0xEull,  /* tag: NLOOP 4, EOP, FLG 0, NREG 1, REGS A+D */
      0x0010000000000000ull, 0x50ull, /* BITBLTBUF: DBW 16 */
      0ull,                  0x51ull, /* TRXPOS */
      0x0000040000000400ull, 0x52ull, /* TRXREG: RRW 1024, RRH 1024 */
      0ull,                  0x53ull  /* TRXDIR: 0 */
  };
  for (i = 0; i < 5u; i++) {
    put64(b, head[2u * i]);
    put64(b + 8, head[2u * i + 1u]);
    exp_add(g, b, QW);
  }
  while (left != 0u) {
    uint64_t n = left < 32767u ? left : 32767u;
    uint8_t zero[QW];
    uint64_t k;
    memset(zero, 0, sizeof zero);
    put64(b, n | 0x8000ull | (2ull << 58)); /* IMAGE tag, EOP */
    put64(b + 8, 0u);
    exp_add(g, b, QW);
    for (k = 0; k < n; k++) exp_add(g, zero, QW);
    left -= n;
  }
}

static void gen_reset(gen_t *g, unsigned kind) {
  gen_rec(g, 3, (uint8_t)kind, NULL, 0u);
  g->st.resets[kind]++;
  if (kind == 2u) {
    g->st.gif_reset_noop++; /* no packet is open: a test with an open packet changes this */
    return;
  }
  if (kind == 0u && g->clear) exp_clear(g);
  if (g->nev < EV_MAX) {
    ev_t *e = &g->ev[g->nev++];
    memset(e, 0, sizeof *e);
    e->kind = EV_RESET;
    e->qw = g->qw;
  }
}

static void gen_vsync(gen_t *g, uint64_t frame, uint64_t pmode, uint64_t smode2, uint64_t fb1, uint64_t fb2, uint64_t d1, uint64_t d2,
                      uint32_t crt, uint32_t pal) {
  uint8_t b[64];
  int tv = crt == 0u || crt == 2u || crt == 3u;
  put64(b, frame);
  put64(b + 8, pmode);
  put64(b + 16, smode2);
  put64(b + 24, fb1);
  put64(b + 32, fb2);
  put64(b + 40, d1);
  put64(b + 48, d2);
  put32(b + 56, crt);
  put32(b + 60, pal);
  gen_rec(g, 4, 0, b, 64u);
  if (g->st.vsync_records == 0u) g->st.first_frame = frame;
  g->st.last_frame = frame;
  if (g->st.vsync_records < 16u) g->vs_qw[g->st.vsync_records] = g->qw;
  g->st.vsync_records++;
  if (tv) g->st.vsync_tv++;
  if (pal != 0u) g->st.vsync_pal++;
  if ((pmode & 3u) == 0u) g->st.vsync_no_circuit++;
  g->period_us += pal != 0u ? PERIOD_PAL_US : PERIOD_NTSC_US;
  if (g->fb_on && (pmode & 3u) != 0u && g->nev < EV_MAX) {
    ev_t *e = &g->ev[g->nev++];
    memset(e, 0, sizeof *e);
    e->kind = EV_START;
    e->qw = g->qw;
    e->reg[0] = pmode;
    e->reg[1] = smode2;
    e->reg[2] = fb1;
    e->reg[3] = fb2;
    e->reg[4] = d1;
    e->reg[5] = d2;
    e->disp = (tv ? GS_REGS_DISP_CTRL_TV : 0u) | (pal != 0u ? GS_REGS_DISP_CTRL_PAL : 0u) | (g->ext ? GS_REGS_DISP_CTRL_EXT_VSYNC : 0u);
  }
}

static void gen_vsync_rand(gen_t *g, uint64_t frame, uint64_t pmode, uint32_t crt, uint32_t pal) {
  gen_vsync(g, frame, pmode, rng64(&g->rng), rng64(&g->rng), rng64(&g->rng), rng64(&g->rng), rng64(&g->rng), crt, pal);
}

static void gen_unknown(gen_t *g, uint8_t type, uint32_t len) {
  uint8_t b[64];
  uint32_t i;
  for (i = 0; i < sizeof b; i++) b[i] = (uint8_t)(0x40u + i);
  gen_rec(g, type, 7, b, len);
  g->st.unknown_records++;
}

static void gen_end(gen_t *g) {
  fflush(g->f);
  g->st.file_bytes = (uint64_t)ftell(g->f);
  g->st.version = 1u;
}

/* GIF packet builders. Each one returns the number of quadwords and counts the tags. */
static size_t pk_tag(uint8_t *p, uint32_t nloop, uint32_t flg, uint32_t nreg, uint64_t regs) {
  put64(p, (uint64_t)nloop | 0x8000ull | ((uint64_t)flg << 58) | ((uint64_t)(nreg & 15u) << 60));
  put64(p + 8, regs);
  return 1u;
}

/* PACKED with A+D: n quadwords. with_read = 1 puts a TRXDIR 1 write at the end. */
static size_t pk_ad(gen_t *g, uint8_t *p, uint32_t n, int with_read) {
  uint32_t i;
  pk_tag(p, n, 0u, 1u, 0xEull);
  g->st.tags_packed++;
  for (i = 0; i < n; i++) {
    uint8_t *q = p + (size_t)(i + 1u) * QW;
    uint64_t addr = rng_next(&g->rng) % 0x4Fu; /* no address from 0x50: stays away from TRXDIR */
    uint64_t data = rng64(&g->rng);
    if (with_read && i + 1u == n) {
      addr = 0x53u;
      data = 1u | (rng64(&g->rng) & ~3ull); /* XDIR 1 */
    }
    put64(q, data);
    put64(q + 8, addr);
  }
  if (with_read) g->st.trxdir_read++;
  return (size_t)n + 1u;
}

/* PACKED with 3 registers (RGBAQ, XYZF2, XYZ2): nloop * 3 quadwords */
static size_t pk_packed3(gen_t *g, uint8_t *p, uint32_t nloop) {
  uint32_t i;
  pk_tag(p, nloop, 0u, 3u, 0x541ull);
  g->st.tags_packed++;
  for (i = 0; i < nloop * 3u; i++) {
    put64(p + (size_t)(i + 1u) * QW, rng64(&g->rng));
    put64(p + (size_t)(i + 1u) * QW + 8, rng64(&g->rng) & 0xFFu); /* TRXDIR is in A+D only: the high word is no address here */
  }
  return (size_t)nloop * 3u + 1u;
}

/* PACKED with NREG 0, which means 16 registers: nloop * 16 quadwords */
static size_t pk_packed16(gen_t *g, uint8_t *p, uint32_t nloop) {
  uint32_t i;
  pk_tag(p, nloop, 0u, 16u, 0x0123456789ABCD01ull); /* no A+D (0xE) in the list */
  g->st.tags_packed++;
  for (i = 0; i < nloop * 16u; i++) {
    put64(p + (size_t)(i + 1u) * QW, rng64(&g->rng));
    put64(p + (size_t)(i + 1u) * QW + 8, rng64(&g->rng));
  }
  return (size_t)nloop * 16u + 1u;
}

/* REGLIST: nloop * nreg values, two in each quadword */
static size_t pk_reglist(gen_t *g, uint8_t *p, uint32_t nloop, uint32_t nreg) {
  uint32_t n = (nloop * nreg + 1u) / 2u;
  uint32_t i;
  pk_tag(p, nloop, 1u, nreg, 0x0000000000000000ull | 0x5Aull);
  g->st.tags_reglist++;
  for (i = 0; i < n; i++) {
    put64(p + (size_t)(i + 1u) * QW, rng64(&g->rng));
    put64(p + (size_t)(i + 1u) * QW + 8, rng64(&g->rng));
  }
  return (size_t)n + 1u;
}

/* IMAGE (FLG 2): nqw data quadwords. A split packet is written by the caller. */
static size_t pk_image(gen_t *g, uint8_t *p, uint32_t nqw, uint32_t flg) {
  uint32_t i;
  pk_tag(p, nqw, flg, 0u, 0u);
  g->st.tags_image++;
  g->st.image_qw += nqw;
  for (i = 0; i < nqw; i++) {
    put64(p + (size_t)(i + 1u) * QW, rng64(&g->rng));
    put64(p + (size_t)(i + 1u) * QW + 8, rng64(&g->rng));
  }
  return (size_t)nqw + 1u;
}

static uint8_t pk_buf[(size_t)6000 * QW];

/* ------------------------------------------------------------------------- */
/* Checks of a run                                                           */
/* ------------------------------------------------------------------------- */

static void check_dump_stats(const gsplay_stats_t *got, const gsplay_stats_t *exp) {
  unsigned i;
#define EQ(f) CHECK(got->f == exp->f, "stats " #f ": got %llu, expected %llu", U(got->f), U(exp->f))
  EQ(file_bytes);
  EQ(version);
  EQ(flags);
  EQ(records);
  for (i = 1; i <= 3u; i++) {
    CHECK(got->gif_records[i] == exp->gif_records[i], "stats gif_records[%u]: got %llu, expected %llu", i, U(got->gif_records[i]),
          U(exp->gif_records[i]));
    CHECK(got->gif_qw[i] == exp->gif_qw[i], "stats gif_qw[%u]: got %llu, expected %llu", i, U(got->gif_qw[i]), U(exp->gif_qw[i]));
  }
  EQ(tags_packed);
  EQ(tags_reglist);
  EQ(tags_image);
  EQ(image_qw);
  EQ(trxdir_read);
  EQ(read_records);
  EQ(read_qw);
  for (i = 0; i < 3u; i++) CHECK(got->resets[i] == exp->resets[i], "stats resets[%u]: got %llu, expected %llu", i, U(got->resets[i]), U(exp->resets[i]));
  EQ(vsync_records);
  EQ(vsync_tv);
  EQ(vsync_pal);
  EQ(vsync_no_circuit);
  EQ(state_loaded_records);
  EQ(unknown_records);
  EQ(interleaved_records);
  EQ(gif_reset_open);
  EQ(gif_reset_noop);
  EQ(open_packets_end);
  EQ(first_frame);
  EQ(last_frame);
#undef EQ
}

static void check_stream(const model_t *m, const gen_t *g, size_t exp_len_limit) {
  size_t n = g->exp_len < exp_len_limit ? g->exp_len : exp_len_limit;
  size_t i;
  CHECK(m->cap_len == n, "GIF stream length: got %zu bytes, expected %zu", m->cap_len, n);
  if (m->cap_len == n && n != 0u && memcmp(m->cap, g->exp, n) != 0) {
    for (i = 0; i < n && m->cap[i] == g->exp[i]; i++) {
    }
    CHECK(0, "GIF stream differs at byte %zu (quadword %zu)", i, i / QW);
  } else {
    CHECK(1, "stream");
  }
}

/* The events: each CSR RESET and each START, in order, with the GIF progress and the display registers. */
static void check_events(const model_t *m, const gen_t *g, unsigned expect_events) {
  unsigned i;
  unsigned n = expect_events;
  CHECK(m->ev_overflow == 0u, "event log overflow");
  CHECK(m->nev == n, "events: got %u, expected %u", m->nev, n);
  for (i = 0; i < m->nev && i < n; i++) {
    const ev_t *a = &m->ev[i];
    const ev_t *e = &g->ev[i];
    unsigned k;
    CHECK(a->kind == e->kind, "event %u: kind %d, expected %d", i, a->kind, e->kind);
    CHECK(a->qw == e->qw, "event %u: GIF quadwords done %llu, expected %llu", i, U(a->qw), U(e->qw));
    if (e->kind != EV_START) continue;
    for (k = 0; k < 6u; k++) CHECK(a->reg[k] == e->reg[k], "event %u: register %u is %016llx, expected %016llx", i, k, U(a->reg[k]), U(e->reg[k]));
    CHECK(a->disp == e->disp, "event %u: DISP_CTRL %02x, expected %02x", i, (unsigned)a->disp, (unsigned)e->disp);
  }
}

static unsigned count_starts(const gen_t *g) {
  unsigned i, n = 0;
  for (i = 0; i < g->nev; i++)
    if (g->ev[i].kind == EV_START) n++;
  return n;
}

/* The checks that hold for each good replay. */
static void check_replay(const rig_t *r, const gen_t *g, uint32_t ring_bytes) {
  const model_t *m = &r->m;
  uint64_t total = g->qw;
  uint32_t rq = ring_bytes / QW;
  unsigned starts = count_starts(g);
  check_stream(m, g, SIZE_MAX);
  check_events(m, g, g->nev);
  CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d, expected 0. Messages: %s", r->rc, r->err);
  CHECK(m->protocol == 0u, "pointer protocol errors: %u", m->protocol);
  CHECK(m->overrun == 0u, "ring overrun: %u", m->overrun);
  CHECK(m->stops >= 1u, "the GIF reader was not stopped at the end");
  CHECK(!m->gif_en, "the GIF reader still runs");
  if (m->stops >= 1u) {
    /* the write pointer protocol: the last pointer is total mod ring size, the wraps are total / ring size */
    CHECK(m->wr_at_stop == (uint32_t)(total % rq), "final write index %u, expected %llu", (unsigned)m->wr_at_stop, U(total % rq));
    CHECK(m->wraps_at_stop == (unsigned)(total / rq), "ring wraps %u, expected %llu", m->wraps_at_stop, U(total / rq));
  }
  CHECK(m->start_while_busy == 0u, "START while busy: %u", m->start_while_busy);
  CHECK(m->start_pulses == starts, "START writes: %u, expected %u", m->start_pulses, starts);
  CHECK(m->bad_irq_status_writes == 0u && m->bad_mem_status_writes == 0u && m->bad_csr_writes == 0u, "bad register writes: irq %u mem %u csr %u",
        m->bad_irq_status_writes, m->bad_mem_status_writes, m->bad_csr_writes);
  CHECK(m->flushes >= 1u, "no flush at the end");
  CHECK(m->mem_error == 0, "MEM_STATUS ERROR left");
  CHECK(m->close_calls == 1u, "close callback calls %u", m->close_calls);
  CHECK(r->st.ring_qw == total, "stats ring_qw %llu, expected %llu", U(r->st.ring_qw), U(total));
  CHECK(r->st.gs_resets == g->st.resets[0] + g->st.resets[1], "stats gs_resets %llu", U(r->st.gs_resets));
  CHECK(m->gs_resets == g->st.resets[0] + g->st.resets[1] + 1u, "CSR RESET writes %u (one more for the reset at the start)", m->gs_resets);
}

/*
 * The rules of --times that hold for each run. The parts do not overlap, thus their sum is not more
 * than the total, and the rest is the difference. The two groups of ring writes make the ring writes.
 */
static void check_times_sums(const rig_t *r) {
  const gsplay_times_t *t = &r->st.times;
  uint64_t parts = t->setup_ns + t->ring_ns + t->idle_ns + t->frame_ns + t->pace_ns;
  uint64_t slow_parts = t->slow_ring_ns + t->slow_idle_ns + t->slow_frame_ns + t->slow_pace_ns;
  CHECK(t->valid == 1, "times not valid");
  CHECK(parts <= t->total_ns, "times: sum of the parts %llu ns is more than the total %llu ns", U(parts), U(t->total_ns));
  CHECK(parts + t->rest_ns == t->total_ns, "times: parts %llu + rest %llu != total %llu", U(parts), U(t->rest_ns), U(t->total_ns));
  CHECK(t->fb_clear_ns <= t->setup_ns, "times: frame buffer clear %llu ns is more than the setup %llu ns", U(t->fb_clear_ns), U(t->setup_ns));
  CHECK(t->ring_free_ns + t->ring_wait_ns == t->ring_ns, "times: ring free %llu + wait %llu != ring %llu", U(t->ring_free_ns), U(t->ring_wait_ns),
        U(t->ring_ns));
  CHECK(t->ring_free_calls + t->ring_wait_calls == t->ring_calls, "times: ring calls %llu + %llu != %llu", U(t->ring_free_calls), U(t->ring_wait_calls),
        U(t->ring_calls));
  CHECK(t->ring_free_bytes + t->ring_wait_bytes == t->ring_bytes, "times: ring bytes %llu + %llu != %llu", U(t->ring_free_bytes), U(t->ring_wait_bytes),
        U(t->ring_bytes));
  CHECK(t->ring_bytes == r->st.ring_qw * QW, "times: ring bytes %llu, ring quadwords %llu", U(t->ring_bytes), U(r->st.ring_qw));
  CHECK(r->st.ring_qw == 0u || t->ring_calls != 0u, "times: ring quadwords without a ring call");
  CHECK(t->ring_calls <= t->ring_bytes / QW, "times: %llu ring calls for %llu quadwords", U(t->ring_calls), U(t->ring_bytes / QW));
  /* the model stores into the ring in zero time: a write with free space cannot take time */
  CHECK(t->ring_free_ns == 0u, "times: ring writes with free space took %llu ns (a wait in a no-wait call)", U(t->ring_free_ns));
  CHECK(t->frame_runs == r->st.frames_started, "times: frame runs %llu, frames started %llu", U(t->frame_runs), U(r->st.frames_started));
  CHECK(t->vsyncs == r->st.vsync_records, "times: intervals %llu, VSYNC records %llu", U(t->vsyncs), U(r->st.vsync_records));
  CHECK(t->vsync_ns <= t->total_ns - t->setup_ns, "times: intervals %llu ns, total without setup %llu ns", U(t->vsync_ns), U(t->total_ns - t->setup_ns));
  if (t->vsyncs != 0u) {
    CHECK(t->slow_vsync >= 1u && t->slow_vsync <= t->vsyncs, "times: slowest interval at vsync %llu of %llu", U(t->slow_vsync), U(t->vsyncs));
    CHECK(t->slow_ns <= t->vsync_ns && t->slow_ns * t->vsyncs >= t->vsync_ns, "times: slowest %llu ns, sum %llu ns, %llu intervals", U(t->slow_ns),
          U(t->vsync_ns), U(t->vsyncs));
    CHECK(slow_parts <= t->slow_ns, "times: parts of the slowest interval %llu ns, interval %llu ns", U(slow_parts), U(t->slow_ns));
    CHECK(t->slow_ring_ns <= t->ring_ns && t->slow_idle_ns <= t->idle_ns && t->slow_frame_ns <= t->frame_ns && t->slow_pace_ns <= t->pace_ns,
          "times: a part of the slowest interval is more than its total");
  }
  CHECK(strstr(r->out, "times: total ") != NULL && strstr(r->out, "times: raw total_ns=") != NULL, "times lines: %s", r->out);
  /* counters (replay only): the model counts the reads, thus each difference is more than 0 (also over the wrap) */
  if (r->o.dry_run) {
    CHECK(t->perf_valid == 0 && strstr(r->out, "times: core counters") == NULL, "times: counters in a dry run");
  } else {
    CHECK(t->perf_valid == 1, "times: no counters");
    for (unsigned k = 0u; k < GSFPGA_PERF_CORE_COUNT; k++)
      CHECK(t->perf.core[k] != 0u && t->perf.core[k] < 0x10000u, "times: core counter %u is %u", k, (unsigned)t->perf.core[k]);
    CHECK(t->perf.mem_access != 0u && t->perf.mem_fill != 0u, "times: gs_mem counters 0");
    CHECK(strstr(r->out, "times: core counters: clocks ") != NULL && strstr(r->out, "times: gs_mem counters: ") != NULL,
          "counter lines: %s", r->out);
  }
}

/* After a good replay: the idle waits and the pace waits have known numbers. */
static void check_times_counts(const rig_t *r, int pace) {
  const gsplay_times_t *t = &r->st.times;
  /* one wait before each reset of kind 0 and 1, after each memory clear, before each VSYNC record, at the end */
  uint64_t idle = r->st.resets[0] + r->st.resets[1] + r->st.gs_mem_clears + r->st.vsync_records + 1u;
  CHECK(t->idle_waits == idle, "times: idle waits %llu, expected %llu", U(t->idle_waits), U(idle));
  CHECK(t->pace_waits == (pace != GSPLAY_PACE_NONE ? r->st.vsync_records : 0u), "times: pace waits %llu with pace %d", U(t->pace_waits), pace);
  CHECK(pace != GSPLAY_PACE_NONE || t->pace_ns == 0u, "times: pace time %llu ns without a pace", U(t->pace_ns));
}

/* ------------------------------------------------------------------------- */
/* Synthetic dump                                                            */
/* ------------------------------------------------------------------------- */

/*
 * The standard dump: resets, packets of the three paths, big IMAGE packets (more than the ring), a READ
 * record (not supported), an unknown record, and VSYNC records with and without a circuit.
 */
static void build_standard(gen_t *g, unsigned big_qw) {
  size_t n;
  gen_reset(g, 0);
  gen_reset(g, 2);
  gen_reset(g, 1);
  n = pk_ad(g, pk_buf, 6u, 1);
  gen_gif(g, 3, pk_buf, n);
  n = pk_image(g, pk_buf, 700u, 2u);
  gen_gif(g, 3, pk_buf, n);
  n = pk_reglist(g, pk_buf, 5u, 2u);
  gen_gif(g, 2, pk_buf, n);
  n = pk_reglist(g, pk_buf, 3u, 1u); /* an odd number of values: the last half quadword is unused */
  gen_gif(g, 2, pk_buf, n);
  n = pk_packed3(g, pk_buf, 4u);
  gen_gif(g, 1, pk_buf, n);
  n = pk_packed16(g, pk_buf, 2u);
  gen_gif(g, 3, pk_buf, n);
  pk_tag(pk_buf, 0u, 0u, 1u, 0xEull); /* NLOOP 0: a tag without data */
  g->st.tags_packed++;
  gen_gif(g, 1, pk_buf, 1u);
  gen_vsync_rand(g, 1u, 0u, 3u, 1u); /* no circuit */
  n = pk_image(g, pk_buf, 100u, 2u);
  gen_gif(g, 3, pk_buf, n);
  gen_vsync_rand(g, 2u, 1u, 2u, 0u); /* EN1, NTSC */
  n = pk_ad(g, pk_buf, 12u, 0);
  gen_gif(g, 1, pk_buf, n);
  gen_read(g, 4u);
  gen_reset(g, 1);
  gen_unknown(g, 9u, 24u);
  gen_vsync_rand(g, 3u, 2u, 0x50u, 0u); /* EN2, 480p: no TV mode */
  n = pk_image(g, pk_buf, big_qw, 3u); /* FLG 3 is an IMAGE too */
  gen_gif(g, 3, pk_buf, n);
  gen_vsync_rand(g, 4u, 3u, 3u, 1u); /* both circuits, PAL */
  gen_gif(g, 3, pk_buf, 0u);         /* an empty GIF record */
  gen_vsync_rand(g, 5u, 0u, 2u, 0u);
  gen_vsync_rand(g, 6u, 1u, 3u, 1u);
  gen_end(g);
}

/* ------------------------------------------------------------------------- */
/* Tests                                                                     */
/* ------------------------------------------------------------------------- */

static void test_parse_args(void) {
  gsplay_opts_t o;
  char *a1[] = {"gsfpga_play", "--dry-run", "d.gsd"};
  char *a2[] = {"gsfpga_play", "--uio", "/dev/uio0", "--uio-map=2", "--ring", "0x7000_0000", "d.gsd"};
  char *a3[] = {"gsfpga_play", "--regs", "0xA0000000", "--ring", "0x70000000", "--ring-size", "2M", "--fb", "0x71000000", "--fb-width", "640",
                "--fb-height", "480", "--fb-stride", "3072", "--frames", "10", "--pace", "timer", "--strict", "--cached", "--clear-gs-mem",
                "--ext-vsync", "--no-fb-clear", "-v", "--mem-dev", "/tmp/x", "--ring-dev", "/dev/udmabuf0", "--fb-dev", "/dev/udmabuf1",
                "--gif-timeout-ms", "5", "--idle-timeout-ms", "6", "--frame-timeout-ms", "7", "--vsync-timeout-ms", "8", "--", "-weird"};
  char *b1[] = {"gsfpga_play"};
  char *b2[] = {"gsfpga_play", "--dry-run", "a", "b"};
  char *b3[] = {"gsfpga_play", "--dry-run", "--frames", "x", "a"};
  char *b4[] = {"gsfpga_play", "--dry-run", "--bogus", "a"};
  char *b5[] = {"gsfpga_play", "--dry-run", "--pace", "fast", "a"};
  char *b6[] = {"gsfpga_play", "--uio", "u", "--regs", "0", "--ring", "0", "a"};
  char *b7[] = {"gsfpga_play", "--ring", "0", "a"};
  char *b8[] = {"gsfpga_play", "--uio", "u", "a"};
  char *b9[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1001", "a"};
  char *b10[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--ring-size", "16", "a"};
  char *b11[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb", "0x2000", "--fb-width", "6", "a"};
  char *b12[] = {"gsfpga_play", "--dry-run", "--strict=1", "a"};
  char *b13[] = {"gsfpga_play", "--dry-run", "--frames"};
  char *b14[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--mem-dev", "x", "a"};
  char *b15[] = {"gsfpga_play", "--dry-run", "--gif-timeout-ms", "0", "a"};
  char *b16[] = {"gsfpga_play", "--dry-run", "--ring-size", "-5", "a"};
  char *b17[] = {"gsfpga_play", "--dry-run", "--ring-size", "5X", "a"};
  char *b18[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb-dev", "x", "a"};
  char *b19[] = {"gsfpga_play", "--regs", "0", "--ring", "0xFFFFF000", "--ring-size", "1M", "a"};
  char *b20[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--ring-size", "40", "a"};
  char *b21[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb", "0x2000", "--fb-width", "6", "--fb-stride", "32", "a"};
  char *b22[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb", "0x2008", "a"};
  char *b23[] = {"gsfpga_play", "--dry-run", "--frames", "-1", "a"};
  char *b24[] = {"gsfpga_play", "--uio", "u", "--uio-map", "256", "--ring", "0x1000", "a"};
  char *b25[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb", "0x2000", "a"};
  char *b26[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--fb", "0x2000", "--fb-stride", "4000", "a"};
  char *b27[] = {"gsfpga_play", "--uio", "u", "--ring", "0x1000", "--ring-size", "32", "--fb", "0x2000", "--fb-width", "4", "--fb-height", "1", "a"};
  char *h1[] = {"gsfpga_play", "--help"};
  char *t1[] = {"gsfpga_play", "--dry-run", "--times", "d.gsd"};
  char *t2[] = {"gsfpga_play", "--dry-run", "--times=1", "d.gsd"};
  FILE *sink = tmpfile();
  int r;
  g_case = "parse_args";
  if (sink == NULL) {
    printf("NOT RUN: tmpfile failed\n");
    return;
  }
#define ARGC(a) (int)(sizeof a / sizeof a[0])
  r = gsplay_parse_args(ARGC(a1), a1, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK && o.dry_run && strcmp(o.dump, "d.gsd") == 0, "dry run: %d", r);
  CHECK(o.pace == GSPLAY_PACE_VSYNC && o.ring_size == GSPLAY_DEFAULT_RING_SIZE && o.fb_clear == 1 && o.frames == 0u, "defaults");
  CHECK(o.times == 0, "--times is off by default");
  r = gsplay_parse_args(ARGC(t1), t1, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK && o.times == 1 && o.dry_run, "--times: %d", r);
  CHECK(gsplay_parse_args(ARGC(t2), t2, &o, sink, sink) == GSPLAY_PARSE_ERROR, "--times has no value");
  r = gsplay_parse_args(ARGC(a2), a2, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_ERROR, "a ring address with an underscore is not a number: %d", r);
  a2[5] = "0x70000000";
  r = gsplay_parse_args(ARGC(a2), a2, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK && strcmp(o.uio, "/dev/uio0") == 0 && o.uio_map == 2u && o.have_ring && o.ring_phys == 0x70000000ull && !o.have_regs,
        "uio: %d", r);
  r = gsplay_parse_args(ARGC(a3), a3, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK, "all options: %d", r);
  CHECK(o.have_regs && o.regs_phys == 0xA0000000ull && o.ring_phys == 0x70000000ull && o.ring_size == 2u * 1024u * 1024u, "regs, ring");
  CHECK(o.have_fb && o.fb_phys == 0x71000000ull && o.fb_width == 640u && o.fb_height == 480u && o.fb_stride == 3072u, "frame buffer");
  CHECK(o.frames == 10u && o.pace == GSPLAY_PACE_TIMER && o.strict && o.cached && o.clear_gs_mem && o.ext_vsync && !o.fb_clear && o.verbose,
        "run options");
  CHECK(strcmp(o.mem_dev, "/tmp/x") == 0 && strcmp(o.ring_dev, "/dev/udmabuf0") == 0 && strcmp(o.fb_dev, "/dev/udmabuf1") == 0, "devices");
  CHECK(o.gif_timeout_ms == 5u && o.idle_timeout_ms == 6u && o.frame_timeout_ms == 7u && o.vsync_timeout_ms == 8u, "timeouts");
  CHECK(strcmp(o.dump, "-weird") == 0, "a file name after -- is a file");
  CHECK(gsplay_parse_args(ARGC(b1), b1, &o, sink, sink) == GSPLAY_PARSE_ERROR, "no dump file");
  CHECK(gsplay_parse_args(ARGC(b2), b2, &o, sink, sink) == GSPLAY_PARSE_ERROR, "two dump files");
  CHECK(gsplay_parse_args(ARGC(b3), b3, &o, sink, sink) == GSPLAY_PARSE_ERROR, "bad number");
  CHECK(gsplay_parse_args(ARGC(b4), b4, &o, sink, sink) == GSPLAY_PARSE_ERROR, "unknown option");
  CHECK(gsplay_parse_args(ARGC(b5), b5, &o, sink, sink) == GSPLAY_PARSE_ERROR, "bad pace");
  CHECK(gsplay_parse_args(ARGC(b6), b6, &o, sink, sink) == GSPLAY_PARSE_ERROR, "uio and regs together");
  CHECK(gsplay_parse_args(ARGC(b7), b7, &o, sink, sink) == GSPLAY_PARSE_ERROR, "no register block");
  CHECK(gsplay_parse_args(ARGC(b8), b8, &o, sink, sink) == GSPLAY_PARSE_ERROR, "no ring");
  CHECK(gsplay_parse_args(ARGC(b9), b9, &o, sink, sink) == GSPLAY_PARSE_ERROR, "ring address not a multiple of 16");
  CHECK(gsplay_parse_args(ARGC(b10), b10, &o, sink, sink) == GSPLAY_PARSE_ERROR, "ring size 16");
  CHECK(gsplay_parse_args(ARGC(b11), b11, &o, sink, sink) == GSPLAY_PARSE_ERROR, "frame buffer width 6");
  CHECK(gsplay_parse_args(ARGC(b12), b12, &o, sink, sink) == GSPLAY_PARSE_ERROR, "flag with a value");
  CHECK(gsplay_parse_args(ARGC(b13), b13, &o, sink, sink) == GSPLAY_PARSE_ERROR, "value missing");
  CHECK(gsplay_parse_args(ARGC(b14), b14, &o, sink, sink) == GSPLAY_PARSE_ERROR, "mem-dev without regs");
  CHECK(gsplay_parse_args(ARGC(b15), b15, &o, sink, sink) == GSPLAY_PARSE_ERROR, "timeout 0");
  CHECK(gsplay_parse_args(ARGC(b16), b16, &o, sink, sink) == GSPLAY_PARSE_ERROR, "negative number");
  CHECK(gsplay_parse_args(ARGC(b17), b17, &o, sink, sink) == GSPLAY_PARSE_ERROR, "bad suffix");
  CHECK(gsplay_parse_args(ARGC(b18), b18, &o, sink, sink) == GSPLAY_PARSE_ERROR, "fb-dev without fb");
  CHECK(gsplay_parse_args(ARGC(b20), b20, &o, sink, sink) == GSPLAY_PARSE_ERROR, "ring size 40");
  CHECK(gsplay_parse_args(ARGC(b21), b21, &o, sink, sink) == GSPLAY_PARSE_ERROR, "frame buffer width 6 with a good stride");
  CHECK(gsplay_parse_args(ARGC(b22), b22, &o, sink, sink) == GSPLAY_PARSE_ERROR, "frame buffer address not a multiple of 16");
  CHECK(gsplay_parse_args(ARGC(b23), b23, &o, sink, sink) == GSPLAY_PARSE_ERROR, "--frames -1");
  CHECK(gsplay_parse_args(ARGC(b24), b24, &o, sink, sink) == GSPLAY_PARSE_ERROR, "--uio-map 256");
  r = gsplay_parse_args(ARGC(b25), b25, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK && o.fb_width == 1280u && o.fb_height == 720u && o.fb_stride == 0u, "frame buffer with the default size: %d", r);
  CHECK(gsplay_parse_args(ARGC(b26), b26, &o, sink, sink) == GSPLAY_PARSE_ERROR, "stride 4000 is less than the row");
  r = gsplay_parse_args(ARGC(b27), b27, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK, "the smallest ring and the smallest frame buffer: %d", r);
  r = gsplay_parse_args(ARGC(b19), b19, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_OK, "ring at the end of the 32-bit space parses (the library checks the range later): %d", r);
  r = gsplay_parse_args(ARGC(h1), h1, &o, sink, sink);
  CHECK(r == GSPLAY_PARSE_HELP, "help: %d", r);
  {
    char text[8192];
    slurp(sink, text, sizeof text);
    CHECK(strstr(text, "Usage: gsfpga_play") != NULL, "help text");
    CHECK(strstr(text, "  --times ") != NULL, "help text has --times");
    CHECK(strstr(text, "unknown option --bogus") != NULL, "message for an unknown option");
    CHECK(strstr(text, "no dump file") != NULL, "message for a missing dump file");
  }
#undef ARGC
  fclose(sink);
}

/* A dry run: statistics only, no access to the model. */
static void test_dry_run(void) {
  gen_t g;
  rig_t *r = rig_new(1u, 0, 4096u, 3u);
  g_case = "dry_run";
  gen_init(&g, 11u);
  build_standard(&g, 3000u);
  r->o.dry_run = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_OK, "dry run exit code %d (%s)", r->rc, r->err);
  check_dump_stats(&r->st, &g.st);
  CHECK(r->m.reads == 0u && r->m.writes == 0u, "the dry run touched the register block: %u reads, %u writes", r->m.reads, r->m.writes);
  CHECK(r->m.cap_len == 0u && r->st.ring_qw == 0u, "the dry run wrote into the ring");
  CHECK(strstr(r->out, "vsync records: 6 ") != NULL, "statistics text: %s", r->out);
  CHECK(strstr(r->out, "read records: 1 (4 quadwords)") != NULL, "READ line");
  CHECK(strstr(r->out, "ring:") == NULL, "no replay group in the dry run");
  CHECK(strstr(r->err, "READ record") != NULL, "warning for the READ record: %s", r->err);
  CHECK(strstr(r->err, "unknown type 9") != NULL, "warning for the unknown record: %s", r->err);
  /* --verbose: one line for each VSYNC record, also in a dry run */
  r->o.verbose = 1;
  rig_run(r, g.f);
  CHECK(strstr(r->out, "vsync 1: frame 1 pmode 0000000000000000 ") != NULL && strstr(r->out, "tv 1 pal 1 frame result dry run") != NULL,
        "verbose line: %s", r->out);
  CHECK(strstr(r->out, "vsync 3: frame 3 pmode 0000000000000002 ") != NULL && strstr(r->out, "tv 0 pal 0 frame result dry run") != NULL, "verbose line 3");
  r->o.verbose = 0;
  /* --strict stops at the READ record */
  r->o.strict = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "strict dry run exit code %d", r->rc);
  CHECK(r->st.read_records == 1u && r->st.vsync_records == 2u, "strict: stopped at the READ record (vsync records %llu)", U(r->st.vsync_records));
  rig_free(r);
  gen_free(&g);
}

typedef struct cfg {
  const char *name;
  uint32_t seed, ring_bytes, rate_max, big_qw;
  int irq, fb, pace, ext;
  int times; /* --times: the same checks and the checks of the times */
} cfg_t;

/* One replay of the standard dump against the model with the checks of each good replay. */
static void run_standard(const cfg_t *c) {
  gen_t g;
  rig_t *r = rig_new(c->seed, c->irq, c->ring_bytes, c->rate_max);
  unsigned starts;
  g_case = c->name;
  gen_init(&g, c->seed * 7u + 3u);
  g.fb_on = c->fb;
  g.ext = c->ext;
  build_standard(&g, c->big_qw);
  r->o.have_fb = c->fb;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  r->o.pace = (gsplay_pace_t)c->pace;
  r->o.ext_vsync = c->ext;
  r->o.times = c->times;
  rig_run(r, g.f);
  check_replay(r, &g, c->ring_bytes);
  if (c->times) {
    check_times_sums(r);
    check_times_counts(r, c->pace);
  } else {
    CHECK(!r->st.times.valid && r->st.times.ring_calls == 0u && r->st.times.idle_waits == 0u, "times without --times");
    CHECK(strstr(r->out, "times:") == NULL, "times lines without --times: %s", r->out);
  }
  check_dump_stats(&r->st, &g.st);
  starts = count_starts(&g);
  if (c->fb) {
    unsigned i;
    int clear_ok = 1;
    CHECK(r->st.frames_started == starts && r->st.frames_done == starts, "frames started %llu, done %llu, expected %u", U(r->st.frames_started),
          U(r->st.frames_done), starts);
    CHECK(r->st.frames_skipped == g.st.vsync_no_circuit, "frames skipped %llu, expected %llu", U(r->st.frames_skipped), U(g.st.vsync_no_circuit));
    CHECK(r->st.hw_frames == starts && r->st.hw_drops == 0u, "hardware counters %u frames, %u drops", (unsigned)r->st.hw_frames, (unsigned)r->st.hw_drops);
    CHECK(r->m.fb_base[0] == (uint32_t)FB_PHYS && r->m.fb_base[1] == (uint32_t)FB_PHYS + FB_BUF_BYTES, "FB_BASE %08x %08x", (unsigned)r->m.fb_base[0],
          (unsigned)r->m.fb_base[1]);
    for (i = 0; i < 2u * FB_BUF_BYTES; i++)
      if (fb_mem[i] != 0u) clear_ok = 0;
    CHECK(clear_ok, "the frame buffers are not cleared");
    CHECK(fb_mem[2u * FB_BUF_BYTES] == FB_FILL, "the clear went past the two buffers");
  } else {
    CHECK(r->st.frames_started == 0u && r->m.start_pulses == 0u, "frames without a frame buffer");
    CHECK(fb_mem[0] == FB_FILL, "frame buffer touched without --fb");
  }
  if (c->pace == GSPLAY_PACE_VSYNC) {
    CHECK(r->st.vsync_waits == g.st.vsync_records, "vsync waits %llu, expected %llu", U(r->st.vsync_waits), U(g.st.vsync_records));
    CHECK(r->m.vsync_count >= g.st.vsync_records, "vsync count %u", (unsigned)r->m.vsync_count);
  } else {
    CHECK(r->st.vsync_waits == 0u, "vsync waits %llu with another pace", U(r->st.vsync_waits));
  }
  if (c->pace == GSPLAY_PACE_TIMER) {
    CHECK(r->m.now + g.st.vsync_records >= g.period_us, "timer: %llu us for %llu frames, at least %llu expected", U(r->m.now), U(g.st.vsync_records),
          U(g.period_us));
  }
  CHECK((r->m.disp_bits & GS_REGS_DISP_CTRL_AUTO) == 0u, "AUTO set");
  /* write 0 is the reset of the library, write 1 is the first configuration (before the first VSYNC record) */
  CHECK(r->m.ndisp >= 2u && r->m.disp_log[0] == 0u && r->m.disp_log[1] == (c->ext ? GS_REGS_DISP_CTRL_EXT_VSYNC : 0u), "first DISP_CTRL writes %02x %02x",
        (unsigned)r->m.disp_log[0], (unsigned)r->m.disp_log[1]);
  CHECK(((r->m.disp_bits & GS_REGS_DISP_CTRL_EXT_VSYNC) != 0u) == (c->ext != 0), "EXT_VSYNC bit");
  CHECK(strstr(r->err, "READ record") != NULL, "warning for the READ record: %s", r->err);
  CHECK(r->st.read_records == 1u && r->m.cap_len == g.exp_len, "the READ record does not stop the replay");
  rig_free(r);
  gen_free(&g);
}

static void test_replay_matrix(void) {
  static const cfg_t cfgs[] = {
      /* name, seed, ring bytes, rate, big qw, irq, fb, pace, ext, times */
      {"ring 64 qw, slow reader", 1u, 1024u, 1u, 2500u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"ring 32 qw, rate 3", 2u, 512u, 3u, 2500u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"ring 2 qw (the least)", 3u, 32u, 2u, 300u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"ring 4 KiB, rate 16", 4u, 4096u, 16u, 5000u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"ring 64 KiB, no wrap", 5u, 65536u, 7u, 3000u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"irq backend", 6u, 1024u, 3u, 2500u, 1, 1, GSPLAY_PACE_NONE, 0, 0},
      {"no frame buffer", 7u, 2048u, 5u, 2500u, 0, 0, GSPLAY_PACE_NONE, 0, 0},
      {"pace vsync", 8u, 2048u, 5u, 2500u, 0, 1, GSPLAY_PACE_VSYNC, 0, 0},
      {"pace vsync, irq", 9u, 2048u, 5u, 2500u, 1, 1, GSPLAY_PACE_VSYNC, 0, 0},
      {"pace timer", 10u, 2048u, 5u, 2500u, 0, 1, GSPLAY_PACE_TIMER, 0, 0},
      {"pace timer, no frame buffer", 11u, 2048u, 5u, 2500u, 0, 0, GSPLAY_PACE_TIMER, 0, 0},
      {"external vsync", 12u, 2048u, 5u, 2500u, 0, 1, GSPLAY_PACE_VSYNC, 1, 0},
      {"seed 13", 13u, 768u, 4u, 4001u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
      {"seed 14", 14u, 1536u, 9u, 4999u, 1, 1, GSPLAY_PACE_NONE, 0, 0},
      {"seed 15, 4097 qw", 15u, 1040u, 2u, 4097u, 0, 1, GSPLAY_PACE_NONE, 0, 0},
  };
  unsigned i;
  for (i = 0; i < sizeof cfgs / sizeof cfgs[0]; i++) run_standard(&cfgs[i]);
  for (i = 0; i < sizeof cfgs / sizeof cfgs[0]; i++) { /* the same matrix with --times */
    cfg_t c = cfgs[i];
    c.times = 1;
    run_standard(&c);
  }
}

/* --frames N: the replay stops after the Nth VSYNC record. */
static void test_frames_limit(void) {
  gen_t g;
  rig_t *r = rig_new(21u, 0, 2048u, 6u);
  g_case = "frames limit";
  gen_init(&g, 22u);
  g.fb_on = 1;
  build_standard(&g, 1500u);
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  r->o.frames = 3u;
  r->o.verbose = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d", r->rc);
  CHECK(r->st.vsync_records == 3u, "VSYNC records %llu", U(r->st.vsync_records));
  CHECK(strstr(r->out, "vsync 1: frame 1 ") != NULL && strstr(r->out, "frame result skipped") != NULL && strstr(r->out, "frame result done") != NULL &&
            strstr(r->out, "vsync 4:") == NULL,
        "verbose lines: %s", r->out);
  /* the data of the third VSYNC record is the last data that the replay sends */
  check_stream(&r->m, &g, (size_t)g.vs_qw[2] * QW);
  /* VSYNC 1 has no circuit: the events are the start reset, 2 resets of the file, and 2 STARTs (VSYNC 2 and 3) */
  CHECK(r->st.frames_done == 2u && r->st.frames_skipped == 1u, "frames done %llu, skipped %llu", U(r->st.frames_done), U(r->st.frames_skipped));
  CHECK(r->m.nev >= 5u && r->m.ev[r->m.nev - 1u].kind == EV_START, "events %u", r->m.nev);
  CHECK(r->m.ev[r->m.nev - 1u].qw == g.vs_qw[2], "the last START comes after %llu quadwords, expected %llu", U(r->m.ev[r->m.nev - 1u].qw), U(g.vs_qw[2]));
  CHECK(!r->m.gif_en, "the GIF reader is stopped");
  rig_free(r);
  gen_free(&g);
}

/* --clear-gs-mem: RESET kind 0 sends the zero fill of the GS memory first. */
static void test_clear_gs_mem(void) {
  gen_t g;
  rig_t *r = rig_new(31u, 0, 4096u, 48u);
  g_case = "clear gs memory";
  gen_init(&g, 32u);
  g.clear = 1;
  g.fb_on = 1;
  build_standard(&g, 300u);
  r->o.clear_gs_mem = 1;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  rig_run(r, g.f);
  check_replay(r, &g, 4096u);
  CHECK(r->st.gs_mem_clears == 1u, "clears %llu", U(r->st.gs_mem_clears));
  CHECK(g.exp_len > 4u * 1024u * 1024u, "the expected stream has the clear sequence (%zu bytes)", g.exp_len);
  /* The reset event of kind 0 comes after the 262144 + 14 quadwords of the clear sequence. */
  CHECK(r->m.nev >= 2u && r->m.ev[1].qw == 262144u + 14u, "reset after %llu quadwords", U(r->m.nev >= 2u ? r->m.ev[1].qw : 0u));
  rig_free(r);
  gen_free(&g);
}

/* The paths: interleaved records, a GIF reset with an open packet */
static void test_paths(void) {
  gen_t g;
  rig_t *r;
  size_t n;
  g_case = "interleave";
  gen_init(&g, 41u);
  /* path 3 IMAGE packet with 8 data quadwords, cut after 3. A path 1 packet starts inside it. */
  pk_image(&g, pk_buf, 8u, 2u);
  gen_gif(&g, 3, pk_buf, 4u); /* the tag and 3 data quadwords */
  {
    uint8_t save[QW * 5u];
    memcpy(save, pk_buf + 4u * QW, sizeof save); /* the other 5 quadwords of path 3 */
    n = pk_ad(&g, pk_buf, 4u, 0);
    gen_gif(&g, 1, pk_buf, n); /* starts while path 3 is open: counted */
    g.st.interleaved_records++;
    memcpy(pk_buf, save, sizeof save);
    gen_gif(&g, 3, pk_buf, 5u); /* path 1 is closed: not counted */
  }
  n = pk_ad(&g, pk_buf, 2u, 0);
  gen_gif(&g, 2, pk_buf, n);
  gen_end(&g);
  r = rig_new(41u, 0, 1024u, 4u);
  rig_run(r, g.f);
  check_replay(r, &g, 1024u);
  check_dump_stats(&r->st, &g.st);
  CHECK(r->st.interleaved_records == 1u, "interleaved records %llu", U(r->st.interleaved_records));
  CHECK(strstr(r->err, "another path has an open packet") != NULL, "warning: %s", r->err);
  rig_free(r);
  /* strict: stop before the data of the interleaved record */
  r = rig_new(42u, 0, 1024u, 4u);
  r->o.strict = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "strict exit code %d", r->rc);
  check_stream(&r->m, &g, 4u * QW);
  CHECK(!r->m.gif_en && r->m.stops >= 1u, "the GIF reader is stopped after an error");
  rig_free(r);
  gen_free(&g);

  g_case = "gif reset";
  gen_init(&g, 43u);
  pk_image(&g, pk_buf, 6u, 2u);
  gen_gif(&g, 3, pk_buf, 3u); /* the tag and 2 of 6 data quadwords: an open packet */
  g.st.image_qw -= 4u;        /* the tool counts only the data that it got */
  gen_reset(&g, 2u);
  g.st.gif_reset_open++;
  g.st.gif_reset_noop--;
  n = pk_ad(&g, pk_buf, 2u, 0);
  gen_gif(&g, 3, pk_buf, n); /* a new tag after the reset: no interleave, nothing open */
  gen_reset(&g, 2u);
  gen_end(&g);
  r = rig_new(43u, 0, 1024u, 4u);
  rig_run(r, g.f);
  check_dump_stats(&r->st, &g.st);
  CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d", r->rc);
  CHECK(strstr(r->err, "no GIF reset") != NULL, "warning for the GIF reset: %s", r->err);
  CHECK(r->st.interleaved_records == 0u, "interleaved records after a GIF reset: %llu", U(r->st.interleaved_records));
  check_stream(&r->m, &g, SIZE_MAX);
  rig_free(r);
  r = rig_new(44u, 0, 1024u, 4u);
  r->o.strict = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "strict exit code %d", r->rc);
  CHECK(!r->m.gif_en, "the GIF reader is stopped");
  rig_free(r);
  gen_free(&g);

  g_case = "open packet at the end";
  gen_init(&g, 45u);
  pk_image(&g, pk_buf, 6u, 2u);
  gen_gif(&g, 3, pk_buf, 3u);
  g.st.image_qw -= 4u;
  g.st.open_packets_end = 1u;
  gen_end(&g);
  r = rig_new(45u, 0, 1024u, 4u);
  r->o.dry_run = 1;
  rig_run(r, g.f);
  check_dump_stats(&r->st, &g.st);
  rig_free(r);
  gen_free(&g);
}

/* Records that the reader refuses or handles specially */
static FILE *raw_dump(const uint8_t *head16, const uint8_t *rec, size_t rec_len) {
  FILE *f = tmpfile();
  if (f == NULL) {
    printf("NOT RUN: tmpfile failed\n");
    exit(2);
  }
  if (head16 != NULL) fwrite(head16, 1, 16, f);
  if (rec_len != 0u) fwrite(rec, 1, rec_len, f);
  return f;
}

static int dry(FILE *f, gsplay_stats_t *st, char *err, size_t errn) {
  rig_t *r = rig_new(1u, 0, 1024u, 1u);
  int rc;
  r->o.dry_run = 1;
  rig_run(r, f);
  rc = r->rc;
  if (st != NULL) *st = r->st;
  if (err != NULL) snprintf(err, errn, "%s", r->err);
  rig_free(r);
  return rc;
}

static void test_bad_dumps(void) {
  uint8_t head[16];
  uint8_t rec[8 + 64 + 64];
  gsplay_stats_t st;
  char err[8192];
  FILE *f;
  gen_t g;
  int rc;
  unsigned i;
  struct {
    const char *name;
    uint8_t type, arg;
    uint32_t len;
    int ok;
  } cases[] = {
      {"GIF with a length that is not a multiple of 16", 1, 3, 24, 0}, {"GIF path 0", 1, 0, 16, 0},  {"GIF path 4", 1, 4, 16, 0},
      {"READ with 8 bytes", 2, 0, 8, 0},                               {"READ with 0 bytes", 2, 0, 0, 0}, {"RESET kind 3", 3, 3, 0, 0},
      {"RESET with a payload", 3, 0, 16, 0},                           {"VSYNC with 63 bytes", 4, 0, 63, 0}, {"VSYNC with 65 bytes", 4, 0, 65, 0},
      {"STATE LOADED with a payload", 5, 0, 8, 0},                     {"unknown type 77 (skipped)", 77, 0, 64, 1},
      {"unknown type 6 (skipped)", 6, 9, 0, 1},
  };
  g_case = "bad dumps";
  memcpy(head, "FRGSDUMP", 8);
  put32(head + 8, 1u);
  put32(head + 12, 0u);
  for (i = 0; i < sizeof cases / sizeof cases[0]; i++) {
    memset(rec, 0x11, sizeof rec);
    rec[0] = cases[i].type;
    rec[1] = cases[i].arg;
    rec[2] = rec[3] = 0;
    put32(rec + 4, cases[i].len);
    f = raw_dump(head, rec, 8u + cases[i].len);
    rc = dry(f, &st, err, sizeof err);
    CHECK(rc == (cases[i].ok ? GSPLAY_EXIT_OK : GSPLAY_EXIT_DUMP), "%s: exit code %d", cases[i].name, rc);
    fclose(f);
  }
  /* header errors */
  f = raw_dump(NULL, NULL, 0u);
  rc = dry(f, NULL, err, sizeof err);
  CHECK(rc == GSPLAY_EXIT_DUMP && strstr(err, "not a GS dump") != NULL, "empty file: %d %s", rc, err);
  fclose(f);
  memcpy(rec, "FRGSDUMQ", 8);
  put32(rec + 8, 1u);
  put32(rec + 12, 0u);
  f = raw_dump(rec, NULL, 0u);
  rc = dry(f, NULL, err, sizeof err);
  CHECK(rc == GSPLAY_EXIT_DUMP && strstr(err, "not a GS dump") != NULL, "bad magic: %d %s", rc, err);
  fclose(f);
  put32(head + 8, 2u);
  f = raw_dump(head, NULL, 0u);
  rc = dry(f, NULL, err, sizeof err);
  CHECK(rc == GSPLAY_EXIT_DUMP && strstr(err, "version 2") != NULL, "bad version: %d %s", rc, err);
  fclose(f);
  put32(head + 8, 1u);
  put32(head + 12, 5u); /* flags: a warning, not an error */
  f = raw_dump(head, NULL, 0u);
  rc = dry(f, &st, err, sizeof err);
  CHECK(rc == GSPLAY_EXIT_OK && st.flags == 5u && strstr(err, "flags 5") != NULL, "flags: %d %s", rc, err);
  fclose(f);
  put32(head + 12, 0u);
  f = raw_dump(head, NULL, 0u);
  rc = dry(f, &st, err, sizeof err);
  CHECK(rc == GSPLAY_EXIT_OK && st.records == 0u, "a dump without records: %d", rc);
  fclose(f);
  {
    gsplay_opts_t o;
    rig_t *r = rig_new(1u, 0, 1024u, 1u);
    gsplay_opts_default(&o);
    o.dump = "/nonexistent/dir/x.gsd";
    o.dry_run = 1;
    r->env.err = tmpfile();
    r->env.out = tmpfile();
    rc = gsplay_run(&o, &r->env, NULL);
    CHECK(rc == GSPLAY_EXIT_DUMP, "missing file: %d", rc);
    slurp(r->env.err, err, sizeof err);
    CHECK(strstr(err, "cannot open") != NULL, "missing file message: %s", err);
    fclose(r->env.err);
    fclose(r->env.out);
    rig_free(r);
  }

  /* a file that ends inside a record: the records before it are used */
  g_case = "truncated dump";
  {
    /* header 16, VSYNC record 8 + 64, GIF record 8 + 7 * 16 */
    static const struct {
      size_t keep;
      uint64_t records;
    } cuts[] = {{16u + 72u + 3u, 1u}, {16u + 72u + 8u + 40u, 1u}, {16u + 5u, 0u}, {16u + 8u + 30u, 0u}, {16u + 72u + 8u + 112u - 1u, 1u}};
    uint8_t *all;
    size_t n;
    gen_init(&g, 51u);
    gen_vsync_rand(&g, 1u, 1u, 3u, 1u);
    {
      size_t m = pk_ad(&g, pk_buf, 6u, 0);
      gen_gif(&g, 3, pk_buf, m);
    }
    gen_end(&g);
    n = (size_t)g.st.file_bytes;
    CHECK(n == 16u + 72u + 8u + 112u, "test dump size %zu", n);
    all = malloc(n);
    rewind(g.f);
    if (all == NULL || fread(all, 1, n, g.f) != n) {
      printf("read failed\n");
      exit(2);
    }
    for (i = 0; i < sizeof cuts / sizeof cuts[0]; i++) {
      FILE *t = raw_dump(NULL, all, cuts[i].keep);
      rc = dry(t, &st, err, sizeof err);
      CHECK(rc == GSPLAY_EXIT_OK && st.truncated, "cut %u: exit code %d, truncated %d", i, rc, st.truncated);
      CHECK(st.records == cuts[i].records && st.vsync_records == cuts[i].records, "cut %u: records %llu, VSYNC %llu", i, U(st.records), U(st.vsync_records));
      CHECK(strstr(err, "ends inside a record") != NULL, "cut %u: %s", i, err);
      fclose(t);
    }
    /* the complete file is not truncated */
    {
      FILE *t = raw_dump(NULL, all, n);
      rc = dry(t, &st, err, sizeof err);
      CHECK(rc == GSPLAY_EXIT_OK && !st.truncated && st.records == 2u, "complete file: exit code %d, records %llu", rc, U(st.records));
      fclose(t);
    }
    free(all);
    gen_free(&g);
  }

  /* STATE LOADED stops the replay. */
  g_case = "state loaded";
  {
    rig_t *r = rig_new(52u, 0, 1024u, 4u);
    size_t m;
    gen_init(&g, 52u);
    m = pk_ad(&g, pk_buf, 3u, 0);
    gen_gif(&g, 3, pk_buf, m);
    gen_rec(&g, 5, 0, NULL, 0u);
    m = pk_ad(&g, pk_buf, 3u, 0);
    gen_gif(&g, 3, pk_buf, m); /* not replayed */
    gen_end(&g);
    g.exp_len = 4u * QW;
    rig_run(r, g.f);
    CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "exit code %d", r->rc);
    CHECK(r->st.stopped_state_loaded && r->st.state_loaded_records == 1u, "state loaded flags");
    check_stream(&r->m, &g, SIZE_MAX);
    CHECK(strstr(r->err, "saved state") != NULL, "message: %s", r->err);
    CHECK(!r->m.gif_en, "the GIF reader is stopped");
    rig_free(r);
    gen_free(&g);
  }
}

/* READ records in a replay: strict mode stops, the default goes on (the matrix tests the default). */
static void test_read_strict(void) {
  gen_t g;
  rig_t *r = rig_new(61u, 0, 1024u, 4u);
  size_t m;
  g_case = "read strict";
  gen_init(&g, 61u);
  m = pk_ad(&g, pk_buf, 3u, 1);
  gen_gif(&g, 3, pk_buf, m);
  gen_read(&g, 100u);
  m = pk_ad(&g, pk_buf, 3u, 0);
  gen_gif(&g, 3, pk_buf, m);
  gen_end(&g);
  r->o.strict = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "strict exit code %d", r->rc);
  check_stream(&r->m, &g, 4u * QW);
  CHECK(r->st.read_records == 1u && r->st.read_qw == 100u && r->st.trxdir_read == 1u, "READ statistics");
  CHECK(!r->m.gif_en, "the GIF reader is stopped");
  rig_free(r);
  gen_free(&g);
}

/* Faults of the hardware */
static void make_small(gen_t *g, unsigned img, int with_vsync) {
  size_t n;
  gen_init(g, 71u);
  g->fb_on = 1;
  n = pk_ad(g, pk_buf, 4u, 0);
  gen_gif(g, 3, pk_buf, n);
  n = pk_image(g, pk_buf, img, 2u);
  gen_gif(g, 3, pk_buf, n);
  if (with_vsync) {
    gen_vsync_rand(g, 1u, 1u, 3u, 1u);
    gen_vsync_rand(g, 2u, 1u, 3u, 1u);
  }
  gen_end(g);
}

/* The vsync wait: a frame that takes more than a frame time makes the tool miss vsyncs. */
static void test_vsync_missed(void) {
  unsigned pass;
  for (pass = 0; pass < 2u; pass++) {
    gen_t g;
    rig_t *r = rig_new(91u, 0, 4096u, 8u);
    unsigned i;
    g_case = pass == 0u ? "vsync missed, fast frames" : "vsync missed, slow frames";
    gen_init(&g, 91u);
    g.fb_on = 1;
    for (i = 1; i <= 4u; i++) gen_vsync_rand(&g, i, 1u, 2u, 0u);
    gen_end(&g);
    r->m.frame_us = pass == 0u ? 200u : 40000u; /* 2.4 frame times in the slow case */
    r->o.pace = GSPLAY_PACE_VSYNC;
    r->o.have_fb = 1;
    r->o.fb_width = FB_W;
    r->o.fb_height = FB_H;
    r->o.frame_timeout_ms = 500u;
    rig_run(r, g.f);
    CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d, %s", r->rc, r->err);
    CHECK(r->st.vsync_waits == 4u && r->st.frames_done == 4u, "waits %llu, frames %llu", U(r->st.vsync_waits), U(r->st.frames_done));
    if (pass == 0u)
      CHECK(r->st.vsync_missed == 0u, "missed vsyncs with fast frames: %llu", U(r->st.vsync_missed));
    else
      CHECK(r->st.vsync_missed >= 3u, "missed vsyncs with slow frames: %llu (3 or more expected)", U(r->st.vsync_missed));
    rig_free(r);
    gen_free(&g);
  }
}

static void test_faults(void) {
  gen_t g;
  rig_t *r;

  g_case = "wrong ID";
  make_small(&g, 20u, 1);
  r = rig_new(1u, 0, 1024u, 4u);
  r->m.id = 0x12345678u;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "wrong ID") != NULL, "exit code %d, %s", r->rc, r->err);
  CHECK(r->m.cap_len == 0u && r->m.close_calls == 0u, "no data without a valid ID");
  CHECK(r->out[0] == '\0', "statistics without a replay: %s", r->out);
  rig_free(r);

  g_case = "ring stuck";
  r = rig_new(2u, 0, 256u, 0u); /* the reader takes nothing */
  r->o.gif_timeout_ms = 3u;
  gen_free(&g);
  make_small(&g, 400u, 1);
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "GIF ring has no space") != NULL, "exit code %d, %s", r->rc, r->err);
  CHECK(r->m.overrun == 0u && r->m.protocol == 0u, "protocol errors while the ring is full");
  CHECK(!r->m.gif_en, "the GIF reader is stopped after the error");
  rig_free(r);

  g_case = "GIF error";
  r = rig_new(3u, 0, 256u, 4u);
  r->m.error_after_qw = 10u;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "GIF error") != NULL, "exit code %d, %s", r->rc, r->err);
  rig_free(r);

  g_case = "core not idle";
  gen_free(&g);
  make_small(&g, 20u, 1);
  r = rig_new(4u, 0, 4096u, 8u);
  r->m.core_stuck = 1;
  r->o.idle_timeout_ms = 3u;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW, "exit code %d, %s", r->rc, r->err);
  CHECK(strstr(r->err, "not done") != NULL || strstr(r->err, "timeout") != NULL, "message: %s", r->err);
  rig_free(r);

  g_case = "no vsync";
  r = rig_new(5u, 0, 4096u, 8u);
  r->m.no_vsync = 1;
  r->o.pace = GSPLAY_PACE_VSYNC;
  r->o.vsync_timeout_ms = 30u;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "no vsync") != NULL, "exit code %d, %s", r->rc, r->err);
  CHECK(r->m.start_pulses == 0u, "a frame started without a vsync");
  rig_free(r);

  g_case = "frame hang";
  r = rig_new(6u, 0, 4096u, 8u);
  r->m.hang_frame = 1;
  r->o.frame_timeout_ms = 5u;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "does not finish a frame") != NULL, "exit code %d, %s", r->rc, r->err);
  CHECK(r->st.frames_started == 1u, "frames started %llu", U(r->st.frames_started));
  rig_free(r);

  g_case = "no picture";
  r = rig_new(7u, 0, 4096u, 8u);
  r->m.force_no_picture = 1;
  r->o.frame_timeout_ms = 5u;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d, %s", r->rc, r->err);
  CHECK(r->st.frames_no_picture == 2u && r->st.frames_done == 0u && r->st.frames_started == 2u, "no picture: %llu started, %llu without picture",
        U(r->st.frames_started), U(r->st.frames_no_picture));
  rig_free(r);

  g_case = "frame drop";
  r = rig_new(8u, 1, 4096u, 8u);
  r->m.drop_all = 1;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_OK, "exit code %d, %s", r->rc, r->err);
  CHECK(r->st.frames_dropped == 2u && r->st.frames_done == 0u && r->st.hw_drops == 2u, "dropped %llu, done %llu, hardware drops %u",
        U(r->st.frames_dropped), U(r->st.frames_done), (unsigned)r->st.hw_drops);
  CHECK(strstr(r->err, "dropped a frame") != NULL, "warning: %s", r->err);
  rig_free(r);

  g_case = "memory error";
  r = rig_new(9u, 0, 4096u, 8u);
  r->m.err_on_flush = 1;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "GS memory error") != NULL, "exit code %d, %s", r->rc, r->err);
  CHECK(r->m.mem_error == 0 && r->m.mem_err_clears >= 2u, "the error flag is cleared (%u clears)", r->m.mem_err_clears);
  rig_free(r);

  gen_free(&g);
  g_case = "stop request";
  gen_init(&g, 72u);
  gen_reset(&g, 1u);
  {
    size_t m = pk_ad(&g, pk_buf, 4u, 0);
    gen_gif(&g, 3, pk_buf, m);
  }
  gen_end(&g);
  r = rig_new(10u, 0, 4096u, 8u);
  gsplay_request_stop();
  rig_run(r, g.f);
  gsplay_clear_stop();
  CHECK(r->rc == GSPLAY_EXIT_INTR, "exit code %d, %s", r->rc, r->err);
  CHECK(!r->m.gif_en && r->m.stops >= 1u, "the GIF reader is stopped after a stop request");
  CHECK(r->m.cap_len == 0u && r->st.records == 0u, "a record after a stop request (%llu)", U(r->st.records));
  CHECK(r->m.nev == 1u, "events after a stop request: %u", r->m.nev);
  rig_free(r);
  gen_free(&g);

  g_case = "invalid frame buffer";
  make_small(&g, 20u, 1);
  r = rig_new(11u, 0, 4096u, 8u);
  r->o.have_fb = 1;
  r->o.fb_width = 4096u; /* does not fit in the test region */
  r->o.fb_height = 8u;
  rig_run(r, g.f);
  CHECK(r->rc == GSPLAY_EXIT_HW && strstr(r->err, "frame buffers") != NULL, "exit code %d, %s", r->rc, r->err);
  rig_free(r);
  gen_free(&g);
}

/* The real memory-mapped backends with plain files: the file returns what the library wrote. */
static int path_usable(const char *path) {
  int fd = open(path, O_RDWR);
  if (fd < 0) return 0;
  close(fd);
  return 1;
}

/* Truncate the stream of messages and rewind it. */
static void reset_stream(FILE *f) {
  fflush(f);
  rewind(f);
  if (ftruncate(fileno(f), 0) != 0) printf("ftruncate failed\n");
}

static void test_mapped_files(void) {
  FILE *regs = tmpfile();
  FILE *ring = tmpfile();
  FILE *fbf = tmpfile();
  FILE *out = tmpfile();
  FILE *err = tmpfile();
  char rp[64], gp[64], fp[64], dp[64];
  uint8_t fill[2u * FB_BUF_BYTES];
  uint8_t word[8];
  gen_t g;
  gsplay_opts_t o;
  gsplay_env_t env;
  gsplay_stats_t stats;
  char errtxt[2048];
  int rc;
  g_case = "mapped files";
  if (regs == NULL || ring == NULL || fbf == NULL || out == NULL || err == NULL) {
    printf("NOT RUN: mapped file test (no temporary file)\n");
    return;
  }
  fd_path(regs, rp, sizeof rp);
  fd_path(ring, gp, sizeof gp);
  fd_path(fbf, fp, sizeof fp);
  if (!path_usable(rp)) {
    printf("NOT RUN: mapped file test (%s cannot be opened)\n", rp);
    return;
  }
  if (ftruncate(fileno(regs), 4096) != 0 || ftruncate(fileno(ring), 65536) != 0 || ftruncate(fileno(fbf), (off_t)sizeof fill) != 0) {
    printf("NOT RUN: mapped file test (ftruncate failed)\n");
    return;
  }
  memset(&env, 0, sizeof env);
  env.out = out;
  env.err = err;

  /* the dump of the first two runs (the data is not used: the open fails before) */
  make_small(&g, 20u, 1);
  fd_path(g.f, dp, sizeof dp);
  gsplay_opts_default(&o);
  o.dump = dp;
  o.have_regs = 1;
  o.regs_phys = 0u;
  o.mem_dev = rp;
  o.have_ring = 1;
  o.ring_phys = RING_PHYS;
  o.ring_size = 4096u;
  o.ring_dev = gp;
  o.pace = GSPLAY_PACE_NONE;
  o.idle_timeout_ms = 20u;

  /* a file with ID 0: the open fails with a message */
  rc = gsplay_run(&o, &env, NULL);
  slurp(err, errtxt, sizeof errtxt);
  CHECK(rc == GSPLAY_EXIT_HW && strstr(errtxt, "wrong ID") != NULL, "ID 0: exit code %d, %s", rc, errtxt);

  /* ID right, GIF_STATUS never idle: the reset times out */
  put32(word, GS_REGS_ID_VALUE);
  CHECK(pwrite(fileno(regs), word, 4, GS_REGS_OFF_ID) == 4, "pwrite ID");
  reset_stream(err);
  rc = gsplay_run(&o, &env, NULL);
  slurp(err, errtxt, sizeof errtxt);
  CHECK(rc == GSPLAY_EXIT_HW && strstr(errtxt, "timeout") != NULL, "no idle bit: exit code %d, %s", rc, errtxt);

  /* The idle bit is set: the whole replay runs on the files. Nothing consumes the ring. */
  gen_free(&g);
  gen_init(&g, 81u);
  {
    size_t m = pk_ad(&g, pk_buf, 8u, 0);
    gen_gif(&g, 3, pk_buf, m);
    m = pk_image(&g, pk_buf, 100u, 2u);
    gen_gif(&g, 3, pk_buf, m);
    gen_vsync(&g, 1u, 0x1ull, 0x1122334455667788ull, 0x99AABBCCDDEEFF00ull, 0x0102030405060708ull, 0x1112131415161718ull, 0x2122232425262728ull, 3u, 1u);
    gen_vsync(&g, 2u, 0x2ull, 0xA1A2A3A4A5A6A7A8ull, 0xB1B2B3B4B5B6B7B8ull, 0xC1C2C3C4C5C6C7C8ull, 0xD1D2D3D4D5D6D7D8ull, 0xE1E2E3E4E5E6E7E8ull, 0u, 0u);
    gen_end(&g);
  }
  fd_path(g.f, dp, sizeof dp);
  put32(word, GS_REGS_GIF_STATUS_IDLE);
  CHECK(pwrite(fileno(regs), word, 4, GS_REGS_OFF_GIF_STATUS) == 4, "pwrite GIF_STATUS");
  memset(fill, FB_FILL, sizeof fill);
  CHECK(pwrite(fileno(fbf), fill, sizeof fill, 0) == (ssize_t)sizeof fill, "pwrite frame buffer");
  o.have_fb = 1;
  o.fb_phys = FB_PHYS;
  o.fb_dev = fp;
  o.fb_width = FB_W;
  o.fb_height = FB_H;
  o.cached = 1;
  reset_stream(err);
  memset(&stats, 0, sizeof stats);
  rc = gsplay_run(&o, &env, &stats);
  slurp(err, errtxt, sizeof errtxt);
  CHECK(rc == GSPLAY_EXIT_OK, "mapped files: exit code %d, %s", rc, errtxt);
  CHECK(stats.ring_qw == g.qw && stats.vsync_records == 2u, "ring qw %llu, expected %llu", U(stats.ring_qw), U(g.qw));
  /* the ring file has the stream from offset 0 (the replay is shorter than the ring) */
  {
    uint8_t *buf = malloc(g.exp_len);
    if (buf == NULL || pread(fileno(ring), buf, g.exp_len, 0) != (ssize_t)g.exp_len)
      CHECK(0, "pread of the ring file");
    else
      CHECK(memcmp(buf, g.exp, g.exp_len) == 0, "the ring file has the GIF stream");
    free(buf);
  }
  /* the register file has the last values that the replay wrote */
  {
    static const struct {
      uint32_t off;
      uint64_t val;
    } regs_exp[6] = {{GS_REGS_OFF_PMODE, 0x2ull},
                     {GS_REGS_OFF_SMODE2, 0xA1A2A3A4A5A6A7A8ull},
                     {GS_REGS_OFF_DISPFB1, 0xB1B2B3B4B5B6B7B8ull},
                     {GS_REGS_OFF_DISPFB2, 0xC1C2C3C4C5C6C7C8ull},
                     {GS_REGS_OFF_DISPLAY1, 0xD1D2D3D4D5D6D7D8ull},
                     {GS_REGS_OFF_DISPLAY2, 0xE1E2E3E4E5E6E7E8ull}};
    static const struct {
      uint32_t off;
      uint32_t val;
      const char *name;
    } w_exp[] = {
        {GS_REGS_OFF_GIF_BASE, (uint32_t)RING_PHYS, "GIF_BASE"},
        {GS_REGS_OFF_GIF_SIZE, 4096u, "GIF_SIZE"},
        {GS_REGS_OFF_FB_BASE0, (uint32_t)FB_PHYS, "FB_BASE0"},
        {GS_REGS_OFF_FB_BASE1, (uint32_t)FB_PHYS + FB_BUF_BYTES, "FB_BASE1"},
        /* the last DISP_CTRL write is the START of the second record: TV (crt 0), no PAL */
        {GS_REGS_OFF_DISP_CTRL, GS_REGS_DISP_CTRL_TV | GS_REGS_DISP_CTRL_START, "DISP_CTRL"},
    };
    unsigned i;
    for (i = 0; i < 6u; i++) {
      if (pread(fileno(regs), word, 8, regs_exp[i].off) != 8) {
        CHECK(0, "pread register %u", i);
        continue;
      }
      CHECK(get64(word) == regs_exp[i].val, "register %03x is %016llx, expected %016llx", (unsigned)regs_exp[i].off, U(get64(word)), U(regs_exp[i].val));
    }
    for (i = 0; i < sizeof w_exp / sizeof w_exp[0]; i++) {
      if (pread(fileno(regs), word, 4, w_exp[i].off) != 4) {
        CHECK(0, "pread %s", w_exp[i].name);
        continue;
      }
      CHECK(get32(word) == w_exp[i].val, "%s in the file is %08x, expected %08x", w_exp[i].name, (unsigned)get32(word), (unsigned)w_exp[i].val);
    }
    /* GIF_WR_PTR: the stream modulo the ring of 256 quadwords */
    if (pread(fileno(regs), word, 4, GS_REGS_OFF_GIF_WR_PTR) == 4)
      CHECK(get32(word) == (uint32_t)((g.qw % 256u) * QW), "GIF_WR_PTR in the file %u, expected %llu", (unsigned)get32(word), U((g.qw % 256u) * QW));
  }
  /* The file returns what the library wrote: IRQ_STATUS then has FRAME_DONE and FRAME_DROP together, so each frame is a drop. */
  CHECK(stats.frames_started == 2u && stats.frames_dropped == 2u, "frames started %llu, dropped %llu", U(stats.frames_started), U(stats.frames_dropped));
  {
    uint8_t buf[2u * FB_BUF_BYTES];
    unsigned i;
    int ok = pread(fileno(fbf), buf, sizeof buf, 0) == (ssize_t)sizeof buf;
    for (i = 0; ok && i < sizeof buf; i++)
      if (buf[i] != 0u) ok = 0;
    CHECK(ok, "the frame buffer file is cleared (cached map)");
  }
  /* a device that does not exist */
  {
    gsplay_opts_t o2;
    gsplay_opts_default(&o2);
    o2.dump = dp;
    o2.uio = "/nonexistent/uio99";
    o2.have_ring = 1;
    o2.ring_phys = RING_PHYS;
    reset_stream(err);
    rc = gsplay_run(&o2, &env, NULL);
    slurp(err, errtxt, sizeof errtxt);
    CHECK(rc == GSPLAY_EXIT_HW && strstr(errtxt, "open the register block") != NULL && strstr(errtxt, "No such file") != NULL, "missing UIO device: %d, %s", rc,
          errtxt);
  }
  gen_free(&g);
  fclose(out);
  fclose(err);
  fclose(regs);
  fclose(ring);
  fclose(fbf);
}

/* ------------------------------------------------------------------------- */
/* Real dumps                                                                */
/* ------------------------------------------------------------------------- */

#define REAL_DUMP_DEFAULT "firmware/build/zcu106/recomp/homebrew/x86/graph/gs.dump"
#define REAL_REPLAY_MAX   (128u * 1024u * 1024u)

/* An own scanner of the file: it builds the expected values with the rules of docs/gs-dump.md. */
static int scan_real(const char *path, gen_t *g, int fb_on, uint64_t *size_out) {
  FILE *f = fopen(path, "rb");
  uint8_t h[16];
  uint8_t rh[8];
  uint8_t *pl;
  uint64_t size;
  if (f == NULL) return -1;
  fseek(f, 0, SEEK_END);
  size = (uint64_t)ftell(f);
  rewind(f);
  *size_out = size;
  memset(g, 0, sizeof *g);
  g->fb_on = fb_on;
  gen_start_event(g);
  if (fread(h, 1, 16, f) != 16 || memcmp(h, "FRGSDUMP", 8) != 0) {
    fclose(f);
    return -2;
  }
  pl = malloc(1u << 20);
  if (pl == NULL) {
    fclose(f);
    return -3;
  }
  while (fread(rh, 1, 8, f) == 8) {
    uint32_t len = get32(rh + 4);
    uint8_t type = rh[0], arg = rh[1];
    if (type == 1u) {
      uint32_t done = 0;
      g->st.gif_records[arg]++;
      g->st.gif_qw[arg] += len / QW;
      while (done < len) {
        uint32_t k = len - done < (1u << 20) ? len - done : (1u << 20);
        if (fread(pl, 1, k, f) != k) break;
        if (size <= REAL_REPLAY_MAX) exp_add(g, pl, k);
        done += k;
      }
      if (done < len) break;
    } else if (type == 4u) {
      uint8_t b[64];
      uint64_t pmode;
      uint32_t crt, pal;
      if (len != 64u || fread(b, 1, 64, f) != 64u) break;
      pmode = get64(b + 8);
      crt = get32(b + 56);
      pal = get32(b + 60);
      if (g->st.vsync_records == 0u) g->st.first_frame = get64(b);
      g->st.last_frame = get64(b);
      g->st.vsync_records++;
      if (crt == 0u || crt == 2u || crt == 3u) g->st.vsync_tv++;
      if (pal != 0u) g->st.vsync_pal++;
      if ((pmode & 3u) == 0u) g->st.vsync_no_circuit++;
      if (fb_on && (pmode & 3u) != 0u && g->nev < EV_MAX) {
        ev_t *e = &g->ev[g->nev++];
        memset(e, 0, sizeof *e);
        e->kind = EV_START;
        e->qw = g->qw;
        e->reg[0] = pmode;
        e->reg[1] = get64(b + 16);
        e->reg[2] = get64(b + 24);
        e->reg[3] = get64(b + 32);
        e->reg[4] = get64(b + 40);
        e->reg[5] = get64(b + 48);
        e->disp = ((crt == 0u || crt == 2u || crt == 3u) ? GS_REGS_DISP_CTRL_TV : 0u) | (pal != 0u ? GS_REGS_DISP_CTRL_PAL : 0u);
      }
      g->period_us += pal != 0u ? PERIOD_PAL_US : PERIOD_NTSC_US;
    } else if (type == 3u) {
      g->st.resets[arg]++;
      if ((arg == 0u || arg == 1u) && g->nev < EV_MAX) {
        ev_t *e = &g->ev[g->nev++];
        memset(e, 0, sizeof *e);
        e->kind = EV_RESET;
        e->qw = g->qw;
      }
    } else if (type == 2u) {
      uint8_t b[4];
      if (len != 4u || fread(b, 1, 4, f) != 4u) break;
      g->st.read_records++;
      g->st.read_qw += get32(b);
    } else if (fseek(f, (long)len, SEEK_CUR) != 0) {
      break;
    }
    g->st.records++;
  }
  free(pl);
  fclose(f);
  return 0;
}

static void test_real_dump(const char *path) {
  gen_t g;
  uint64_t size = 0;
  rig_t *r;
  FILE *f;
  int rc;
  static char label[256];
  memset(&g, 0, sizeof g);
  snprintf(label, sizeof label, "real dump %s", path);
  g_case = label;
  f = fopen(path, "rb");
  if (f == NULL) {
    printf("NOT RUN: %s does not exist\n", path);
    return;
  }
  fclose(f);
  rc = scan_real(path, &g, 1, &size);
  CHECK(rc == 0, "scan of %s: %d", path, rc);
  if (rc != 0) {
    free(g.exp);
    return;
  }
  /* dry run */
  r = rig_new(1u, 0, 4096u, 8u);
  r->o.dry_run = 1;
  r->o.dump = path;
  {
    FILE *out = tmpfile(), *err = tmpfile();
    r->env.out = out;
    r->env.err = err;
    r->rc = gsplay_run(&r->o, &r->env, &r->st);
    slurp(out, r->out, sizeof r->out);
    slurp(err, r->err, sizeof r->err);
    fclose(out);
    fclose(err);
  }
  CHECK(r->rc == GSPLAY_EXIT_OK, "dry run exit code %d (%s)", r->rc, r->err);
  CHECK(r->st.file_bytes == size, "file bytes %llu, expected %llu", U(r->st.file_bytes), U(size));
  CHECK(r->st.records == g.st.records, "records %llu, expected %llu", U(r->st.records), U(g.st.records));
  CHECK(r->st.vsync_records == g.st.vsync_records && r->st.vsync_tv == g.st.vsync_tv && r->st.vsync_pal == g.st.vsync_pal &&
            r->st.vsync_no_circuit == g.st.vsync_no_circuit,
        "VSYNC statistics");
  CHECK(r->st.first_frame == g.st.first_frame && r->st.last_frame == g.st.last_frame, "frame numbers");
  CHECK(r->st.resets[0] == g.st.resets[0] && r->st.resets[1] == g.st.resets[1] && r->st.resets[2] == g.st.resets[2], "reset records");
  CHECK(r->st.read_records == g.st.read_records && r->st.read_qw == g.st.read_qw, "READ records");
  {
    unsigned p;
    for (p = 1; p <= 3u; p++)
      CHECK(r->st.gif_records[p] == g.st.gif_records[p] && r->st.gif_qw[p] == g.st.gif_qw[p], "GIF records of path %u", p);
  }
  CHECK(r->m.reads == 0u && r->m.writes == 0u, "the dry run touched the register block");
  printf("   %s: dry run, %llu records, %llu VSYNC, %llu GIF quadwords\n", path, U(r->st.records), U(r->st.vsync_records),
         U(r->st.gif_qw[1] + r->st.gif_qw[2] + r->st.gif_qw[3]));
  rig_free(r);
  if (size > REAL_REPLAY_MAX) {
    printf("   %s: replay on the model NOT RUN (larger than %u MiB)\n", path, REAL_REPLAY_MAX >> 20);
    free(g.exp);
    return;
  }
  /* replay against the model: several ring sizes, pace modes and reader rates */
  {
    static const struct {
      uint32_t ring;
      uint32_t rate;
      int pace;
      int irq;
    } v[] = {{4096u, 6u, GSPLAY_PACE_NONE, 0},
             {1024u, 3u, GSPLAY_PACE_VSYNC, 0},
             {65536u, 40u, GSPLAY_PACE_TIMER, 1},
             {48u, 1u, GSPLAY_PACE_NONE, 0}};
    unsigned i;
    for (i = 0; i < sizeof v / sizeof v[0]; i++) {
      rig_t *q = rig_new(100u + i, v[i].irq, v[i].ring, v[i].rate);
      FILE *out = tmpfile(), *err = tmpfile();
      q->o.dump = path;
      q->o.have_fb = 1;
      q->o.fb_width = FB_W;
      q->o.fb_height = FB_H;
      q->o.pace = (gsplay_pace_t)v[i].pace;
      q->env.out = out;
      q->env.err = err;
      q->rc = gsplay_run(&q->o, &q->env, &q->st);
      slurp(err, q->err, sizeof q->err);
      fclose(out);
      fclose(err);
      snprintf(label, sizeof label, "real dump %s, ring %u, rate %u", path, (unsigned)v[i].ring, (unsigned)v[i].rate);
      check_replay(q, &g, v[i].ring);
      CHECK(q->st.frames_started == count_starts(&g) && q->st.frames_done == count_starts(&g), "frames started %llu, done %llu, expected %u",
            U(q->st.frames_started), U(q->st.frames_done), count_starts(&g));
      CHECK(q->st.frames_skipped == g.st.vsync_no_circuit, "frames skipped %llu", U(q->st.frames_skipped));
      if (v[i].pace == GSPLAY_PACE_VSYNC) CHECK(q->st.vsync_waits == g.st.vsync_records, "vsync waits %llu", U(q->st.vsync_waits));
      if (v[i].pace == GSPLAY_PACE_TIMER)
        CHECK(q->m.now + g.st.vsync_records >= g.period_us, "timer: %llu us, at least %llu expected", U(q->m.now), U(g.period_us));
      printf("   %s: replay on the model, ring %u bytes: %llu quadwords, %u events, %llu frames, virtual time %llu ms\n", path, (unsigned)v[i].ring,
             U(q->st.ring_qw), q->m.nev, U(q->st.frames_done), U(q->m.now / 1000u));
      rig_free(q);
    }
  }
  free(g.exp);
}

/* ------------------------------------------------------------------------- */
/* --times with fixed delays of the model                                    */
/* ------------------------------------------------------------------------- */

#define T_SETUP_US     500u   /* the GIF reader becomes idle 500 us after the start: the setup waits */
#define T_CORE_LAT_US  300u   /* the core is busy for 300 us after each quadword */
#define T_FRAME_US     200u
#define T_SLOW_US      100000u /* frame 4 (VSYNC record 5) takes 100 ms */
#define T_FRAME_SLACK  20u    /* the poll steps of the library after the end of a frame (upper limit) */
#define NS(us)         ((uint64_t)(us) * 1000u)

/*
 * The dump of the times test: 4 ring calls (10, 4096 + 905 and 4096 quadwords), 5 VSYNC records (record 4 has
 * no circuit), one GS reset. VSYNC records 1 to 3 come after GIF data, thus each GIF idle wait there takes at
 * least the core latency.
 */
static void make_times_dump(gen_t *g) {
  size_t n;
  gen_init(g, 101u);
  g->fb_on = 1;
  n = pk_ad(g, pk_buf, 9u, 0); /* 10 quadwords: 1 call */
  gen_gif(g, 3, pk_buf, n);
  gen_vsync_rand(g, 1u, 1u, 2u, 0u);
  n = pk_image(g, pk_buf, 5000u, 2u); /* 5001 quadwords: 2 calls */
  gen_gif(g, 3, pk_buf, n);
  gen_vsync_rand(g, 2u, 1u, 2u, 0u);
  n = pk_image(g, pk_buf, 4095u, 2u); /* 4096 quadwords: 1 call */
  gen_gif(g, 3, pk_buf, n);
  gen_vsync_rand(g, 3u, 1u, 2u, 0u);
  gen_reset(g, 0);
  gen_gif(g, 3, pk_buf, 0u); /* empty: no call */
  gen_vsync_rand(g, 4u, 0u, 2u, 0u); /* no circuit: no frame */
  gen_vsync_rand(g, 5u, 1u, 2u, 0u);
  gen_end(g);
}

static rig_t *times_rig(int irq, int pace) {
  rig_t *r = rig_new(103u, irq, 4096u, 64u);
  r->m.gif_stop_done_at = T_SETUP_US;
  r->m.core_lat_us = T_CORE_LAT_US;
  r->m.frame_us = T_FRAME_US;
  r->o.have_fb = 1;
  r->o.fb_width = FB_W;
  r->o.fb_height = FB_H;
  r->o.pace = (gsplay_pace_t)pace;
  r->o.frame_timeout_ms = 1000u;
  r->o.times = 1;
  return r;
}

/* Remove the lines that start with "times:" */
static void strip_times(const char *in, char *out, size_t n) {
  size_t k = 0;
  while (*in != '\0') {
    const char *nl = strchr(in, '\n');
    size_t len = nl != NULL ? (size_t)(nl - in) + 1u : strlen(in);
    if (strncmp(in, "times:", 6) != 0 && k + len < n) {
      memcpy(out + k, in, len);
      k += len;
    }
    in += len;
  }
  out[k] = '\0';
}

static void test_times(void) {
  static char a[8192], b[8192];
  unsigned irq;
  gen_t g;
  make_times_dump(&g);
  for (irq = 0; irq < 2u; irq++) {
    rig_t *r = times_rig((int)irq, GSPLAY_PACE_NONE);
    const gsplay_times_t *t = &r->st.times;
    uint64_t frames_min = NS(3u * T_FRAME_US + T_SLOW_US);
    g_case = irq ? "times, fixed delays, irq" : "times, fixed delays, poll";
    r->m.slow_frame_no = 4u;
    r->m.slow_frame_us = T_SLOW_US;
    rig_run(r, g.f);
    check_replay(r, &g, 4096u);
    check_times_sums(r);
    check_times_counts(r, GSPLAY_PACE_NONE);
    CHECK(t->ring_calls == 4u, "ring calls %llu, expected 4", U(t->ring_calls));
    CHECK(t->ring_bytes == g.qw * QW, "ring bytes %llu, expected %llu", U(t->ring_bytes), U(g.qw * QW));
    CHECK(t->ring_wait_calls >= 1u && t->ring_wait_ns > 0u, "the writes of 5001 quadwords into 255 must wait: %llu calls, %llu ns", U(t->ring_wait_calls),
          U(t->ring_wait_ns));
    CHECK(t->idle_waits == 7u, "idle waits %llu, expected 7 (5 VSYNC records, 1 reset, 1 at the end)", U(t->idle_waits));
    CHECK(t->idle_ns >= NS(3u * T_CORE_LAT_US), "idle %llu ns, at least 3 x %u us expected", U(t->idle_ns), T_CORE_LAT_US);
    CHECK(t->frame_runs == 4u, "frame runs %llu, expected 4", U(t->frame_runs));
    CHECK(t->frame_ns >= frames_min && t->frame_ns <= frames_min + NS(4u * T_FRAME_SLACK), "frames %llu ns, expected %llu to %llu", U(t->frame_ns),
          U(frames_min), U(frames_min + NS(4u * T_FRAME_SLACK)));
    CHECK(t->setup_ns >= NS(T_SETUP_US) && t->setup_ns <= NS(T_SETUP_US + 100u), "setup %llu ns, expected about %u us", U(t->setup_ns), T_SETUP_US);
    CHECK(t->fb_clear_ns == 0u, "frame buffer clear %llu ns (the model clock does not move)", U(t->fb_clear_ns));
    CHECK(t->pace_ns == 0u && t->pace_waits == 0u, "pace %llu ns, %llu waits", U(t->pace_ns), U(t->pace_waits));
    CHECK(t->total_ns == NS(r->m.now), "total %llu ns, model time %llu us", U(t->total_ns), U(r->m.now));
    CHECK(t->slow_vsync == 5u, "slowest interval at vsync %llu, expected 5 (the slow frame)", U(t->slow_vsync));
    CHECK(t->slow_frame_ns >= NS(T_SLOW_US) && t->slow_frame_ns <= NS(T_SLOW_US + T_FRAME_SLACK), "slowest interval: frame part %llu ns",
          U(t->slow_frame_ns));
    CHECK(t->slow_ring_ns == 0u, "slowest interval: ring part %llu ns (the record has no GIF data)", U(t->slow_ring_ns));
    CHECK(strstr(r->out, "at vsync 5 (") != NULL, "slowest line: %s", r->out);
    CHECK(strstr(r->out, "times: ring writes 4 calls") == NULL && strstr(r->out, ", 4 calls, ") != NULL, "ring line: %s", r->out);
    CHECK(strstr(r->out, ", 7 waits\n") != NULL && strstr(r->out, ", 4 frames (START to frame done)") != NULL, "idle and frame lines: %s", r->out);
    if (irq == 0u) printf("   times (model, poll): %s", strstr(r->out, "times: raw") != NULL ? strstr(r->out, "times: raw") : "no raw line\n");
    rig_free(r);
  }
  /* --pace timer and vsync: one pace wait for each VSYNC record. The timer needs at least 5 frame times. */
  {
    rig_t *r = times_rig(0, GSPLAY_PACE_TIMER);
    const gsplay_times_t *t = &r->st.times;
    g_case = "times, pace timer";
    rig_run(r, g.f);
    check_replay(r, &g, 4096u);
    check_times_sums(r);
    check_times_counts(r, GSPLAY_PACE_TIMER);
    CHECK(r->st.timer_late == 0u, "timer late %llu", U(r->st.timer_late));
    CHECK(t->total_ns >= NS(5u * PERIOD_NTSC_US), "total %llu ns, at least 5 frame times expected", U(t->total_ns));
    CHECK(t->pace_ns > 0u && t->pace_ns <= NS(5u * (PERIOD_NTSC_US + 1u)), "pace %llu ns, at most 5 frame times", U(t->pace_ns));
    CHECK(t->pace_ns + t->ring_ns + t->idle_ns + t->frame_ns + NS(PERIOD_NTSC_US) >= t->vsync_ns, "timer: the waits fill the intervals");
    rig_free(r);
  }
  {
    rig_t *r = times_rig(1, GSPLAY_PACE_VSYNC);
    const gsplay_times_t *t = &r->st.times;
    g_case = "times, pace vsync";
    rig_run(r, g.f);
    check_replay(r, &g, 4096u);
    check_times_sums(r);
    check_times_counts(r, GSPLAY_PACE_VSYNC);
    /* the first vsync of the model comes after one period, each wait ends at a new vsync */
    CHECK(r->st.vsync_waits == 5u && t->pace_ns > 0u, "vsync waits %llu, pace %llu ns", U(r->st.vsync_waits), U(t->pace_ns));
    CHECK(t->setup_ns + t->vsync_ns >= NS(5u * PERIOD_NTSC_US), "the fifth wait ends at the fifth vsync: setup %llu ns, intervals %llu ns",
          U(t->setup_ns), U(t->vsync_ns));
    rig_free(r);
  }
  /* the default output does not change: a dry run with and without --times */
  {
    rig_t *r = times_rig(0, GSPLAY_PACE_NONE);
    g_case = "times, default output";
    r->o.dry_run = 1;
    r->o.verbose = 1;
    r->o.times = 0;
    rig_run(r, g.f);
    strip_times(r->out, a, sizeof a);
    CHECK(strcmp(a, r->out) == 0 && strstr(r->out, "times") == NULL, "times text without --times: %s", r->out);
    CHECK(!r->st.times.valid, "times valid without --times");
    r->o.times = 1;
    rig_run(r, g.f);
    strip_times(r->out, b, sizeof b);
    CHECK(strcmp(a, b) == 0, "dry run output with --times (without the times lines) differs:\n%s\n---\n%s", a, b);
    CHECK(r->st.times.valid && r->st.times.setup_ns == 0u && r->st.times.ring_calls == 0u && r->st.times.idle_waits == 0u &&
              r->st.times.frame_runs == 0u && r->st.times.vsyncs == 5u,
          "dry run times: no hardware part, 5 intervals");
    CHECK(r->m.reads == 0u && r->m.writes == 0u, "dry run with --times touched the register block");
    check_times_sums(r);
    rig_free(r);
  }
  /* a replay with and without --times: the same lines except the times and the vsync count of the hardware */
  {
    rig_t *r = times_rig(0, GSPLAY_PACE_NONE);
    char *p;
    g_case = "times, replay output";
    r->o.verbose = 1;
    r->o.times = 0;
    rig_run(r, g.f);
    strip_times(r->out, a, sizeof a);
    CHECK(strcmp(a, r->out) == 0, "times text without --times");
    rig_free(r);
    r = times_rig(0, GSPLAY_PACE_NONE);
    r->o.verbose = 1;
    rig_run(r, g.f);
    strip_times(r->out, b, sizeof b);
    if ((p = strstr(a, "hardware: ")) != NULL) *p = '\0'; /* VSYNC_COUNT depends on the model time */
    if ((p = strstr(b, "hardware: ")) != NULL) *p = '\0';
    CHECK(strlen(a) > 100u && strcmp(a, b) == 0, "replay output with --times (without the times lines) differs:\n%s\n---\n%s", a, b);
    rig_free(r);
  }
  /* an early stop (--strict, READ record) prints the times too */
  {
    gen_t h;
    rig_t *r = times_rig(0, GSPLAY_PACE_NONE);
    g_case = "times, early stop";
    make_small(&h, 20u, 1);
    gen_read(&h, 4u);
    gen_vsync_rand(&h, 3u, 1u, 3u, 1u);
    gen_end(&h);
    r->o.strict = 1;
    rig_run(r, h.f);
    CHECK(r->rc == GSPLAY_EXIT_UNSUPPORTED, "exit code %d", r->rc);
    CHECK(r->st.vsync_records == 2u && r->st.times.vsyncs == 2u, "intervals %llu", U(r->st.times.vsyncs));
    check_times_sums(r);
    rig_free(r);
    gen_free(&h);
  }
  gen_free(&g);
}

/* ------------------------------------------------------------------------- */
/* Main                                                                      */
/* ------------------------------------------------------------------------- */

int main(int argc, char **argv) {
  int i;
  {
    /* The tests give the dump files to the engine as /proc/self/fd/N (an open temporary file). */
    FILE *probe = tmpfile();
    char path[64];
    int usable = 0;
    if (probe != NULL) {
      fd_path(probe, path, sizeof path);
      usable = path_usable(path);
      fclose(probe);
    }
    if (!usable) {
      printf("NOT RUN: no temporary file, or /proc/self/fd cannot be opened\n");
      return 0;
    }
  }
  test_parse_args();
  test_dry_run();
  test_replay_matrix();
  test_frames_limit();
  test_clear_gs_mem();
  test_paths();
  test_bad_dumps();
  test_read_strict();
  test_vsync_missed();
  test_times();
  test_faults();
  test_mapped_files();
  if (argc > 1) {
    for (i = 1; i < argc; i++) test_real_dump(argv[i]);
  } else {
    test_real_dump(REAL_DUMP_DEFAULT);
  }
  printf("%u checks, %u errors\n", n_checks, n_errors);
  return n_errors != 0u ? 1 : 0;
}
