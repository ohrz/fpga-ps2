/*
 * Title   : Host test of the gsfpga library with a model of the register block
 * File    : test_gsfpga.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * The test plugs a C model of gs_regs and its units into gsfpga_ops_t. The model has the
 * behavior that the library depends on:
 *   - ID, reset values of CSR and IMR, W1C bits of IRQ_STATUS, MEM_STATUS and CSR
 *   - a GIF consumer that reads the ring memory and moves GIF_RD_PTR by random amounts.
 *     It checks the data of each quadword (a sequence number) and the ring rules
 *     (no overrun, one quadword free, base and size only while stopped).
 *   - flush: FLUSH_BUSY, FLUSH_DONE (sticky), ERROR (sticky in the units, W1C clears it, an error in the
 *     clock of the clear wins, a model of an old bitstream ignores the W1C)
 *   - frames: START, AUTO with an internal vsync timer or an external vsync, FRAME_DONE,
 *     FRAME_DROP, FB_COUNT, FB_STATUS FRONT, DISP_STATUS BUSY
 *   - an interrupt backend with the UIO rules (the line is off after an event until a rearm)
 * The model has a virtual time. Only delay_us moves it, so the test is fast and has the same
 * result in each run. The test also runs the real memory-mapped backend (open_devmem) and
 * region_map on a file, which stands in for /dev/mem.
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

/* ------------------------------------------------------------------------- */
/* Check macro                                                               */
/* ------------------------------------------------------------------------- */

static unsigned n_checks;
static unsigned n_errors;

#define CHECK(cond, ...)                                      \
  do {                                                        \
    n_checks++;                                               \
    if (!(cond)) {                                            \
      n_errors++;                                             \
      if (n_errors <= 40u) {                                  \
        printf("ERROR line %d: ", __LINE__);                  \
        printf(__VA_ARGS__);                                  \
        printf("\n");                                         \
      }                                                       \
    }                                                         \
  } while (0)

static uint32_t rng_next(uint32_t *s) {
  uint32_t x = *s;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *s = x;
  return x;
}

/* ------------------------------------------------------------------------- */
/* Model of the register block                                               */
/* ------------------------------------------------------------------------- */

#define REGION_PHYS    0x08000000ull /* physical address of the test memory */
#define REGION_SIZE    65536u
#define WORDS          (GS_REGS_BLOCK_SIZE / 4u)
#define TRACE_MAX      4096u
#define IMR_SHIFT      8u    /* IMR bit 8 masks CSR bit 0 (gs_regs.h: SIGMSK is 1 << 8) */
#define FRAME_TAIL_US  3u    /* DISP_STATUS stays busy a little after FRAME_DONE (gs_fbout) */
#define QW_HI_XOR      0x5A5A5A5A5A5A5A5Aull

typedef struct trace_entry {
  uint32_t off;
  uint32_t val;
  int is_write;
} trace_entry_t;

typedef struct model {
  uint32_t id;
  uint64_t now;      /* virtual time in microseconds */
  uint32_t rng;
  uint32_t w[WORDS]; /* generic words: privileged registers and the rest */
  /* GIF */
  int gif_en;
  uint64_t gif_stop_done_at;
  uint32_t idle_delay_us;
  int gif_error;
  uint32_t gif_base, gif_size, gif_wr, gif_rd;
  uint32_t gif_unread;
  uint32_t ptr_mask;        /* width of the pointer registers (a narrow build) */
  int rd_override_on;       /* the model gives a wrong GIF_RD_PTR */
  uint32_t rd_override;
  uint32_t rd_after_enable; /* GIF_RD_PTR after an enable (0 is right) */
  const uint8_t *ring_mem;  /* host memory that holds the physical range from REGION_PHYS */
  uint32_t rate_max;        /* the consumer takes 0 to rate_max quadwords in each step */
  uint64_t next_seq;
  uint64_t consumed;
  unsigned wr_wraps;
  unsigned data_errors, overrun_errors, protocol_errors;
  /* frame buffer and display */
  uint32_t fb_base[2];
  int front;
  uint32_t frames, drops;
  int frame_busy;
  uint64_t frame_end;
  uint64_t tail_end;
  uint32_t frame_us;
  int drop_next;
  uint32_t disp_bits;
  int no_ext_vsync_bit; /* a bitstream without the EXT_VSYNC bit */
  unsigned start_pulses, start_while_busy, start_without_fb;
  uint32_t vsync_count;
  uint64_t next_vsync;
  uint32_t vsync_period_us;
  /* interrupts and CSR */
  int irq_done, irq_drop;
  uint32_t irq_en;
  unsigned bad_irq_status_writes;
  uint32_t csr_ev;
  uint32_t csr_last_write;
  unsigned gs_resets;
  /* flush */
  int flush_never;
  uint32_t flush_us;
  int flush_pending;
  uint64_t flush_end;
  int flush_done;
  int mem_error;
  int err_no_w1c;      /* an old bitstream: a write of 1 to MEM_STATUS bit 1 does nothing */
  int err_new_at_clear; /* a new error in the clock of the clear: the flag stays 1 */
  unsigned mem_err_clears; /* writes of 1 to MEM_STATUS bit 1 */
  unsigned bad_mem_status_writes; /* MEM_STATUS writes with bits other than FLUSH_DONE, ERROR and CLEAR_DONE */
  unsigned flush_pulses, flush_completed;
  /* memory clear */
  int clear_never;   /* a bitstream without the clear: the pulse does nothing */
  uint32_t clear_us;
  int clear_busy;
  uint64_t clear_end;
  int clear_done;
  unsigned clear_pulses, clear_started, clear_completed;
  unsigned clear_while_gif_busy; /* clear pulses while the GIF is not idle */
  unsigned clear_done_clears;    /* writes of 1 to MEM_STATUS bit 4 */
  /* GIF unpack reset */
  unsigned unpack_pulses;
  unsigned unpack_while_gif_busy; /* unpack reset pulses while the GIF is not idle */
  unsigned gif_ctrl_writes;
  /* interrupt backend */
  int armed;
  unsigned irq_waits, irq_rearms, wait_while_off, spurious_left;
  unsigned close_calls;
  /* counters and trace */
  unsigned writes, reads;
  trace_entry_t trace[TRACE_MAX];
  unsigned ntrace;
} model_t;

static void trace_add(model_t *m, uint32_t off, uint32_t val, int is_write) {
  if (m->ntrace < TRACE_MAX) {
    m->trace[m->ntrace].off = off;
    m->trace[m->ntrace].val = val;
    m->trace[m->ntrace].is_write = is_write;
    m->ntrace++;
  }
}

static uint32_t ring_qw_count(const model_t *m) { return m->gif_size / GSFPGA_QW_BYTES; }

static int m_gif_idle(const model_t *m) {
  if (m->gif_en) return m->gif_unread == 0u;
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

/* The consumer: take a random number of announced quadwords. It checks each quadword. */
static void m_consume(model_t *m) {
  uint32_t k;
  if (!m->gif_en || m->gif_error || m->rate_max == 0u) return;
  k = rng_next(&m->rng) % (m->rate_max + 1u);
  while (k > 0u && m->gif_unread > 0u) {
    uint64_t lo;
    uint64_t hi;
    const uint8_t *q = m->ring_mem + (m->gif_base - REGION_PHYS) + (size_t)m->gif_rd * GSFPGA_QW_BYTES;
    memcpy(&lo, q, sizeof lo);
    memcpy(&hi, q + sizeof lo, sizeof hi);
    if (lo != m->next_seq || hi != (~m->next_seq ^ QW_HI_XOR)) m->data_errors++;
    m->next_seq++;
    m->consumed++;
    m->gif_rd = (m->gif_rd + 1u) % ring_qw_count(m);
    m->gif_unread--;
    k--;
  }
}

static void m_start_frame(model_t *m) {
  m->frame_busy = 1;
  m->frame_end = m->now + m->frame_us;
}

static void m_do_vsync(model_t *m) {
  m->vsync_count++;
  m->csr_ev |= GS_REGS_CSR_VSINT;
  if ((m->disp_bits & GS_REGS_DISP_CTRL_AUTO) != 0u && !m_busy(m)) m_start_frame(m);
}

/* One microsecond of virtual time */
static void m_tick(model_t *m) {
  m->now++;
  if (m->frame_busy && m->now >= m->frame_end) {
    m->frame_busy = 0;
    m->tail_end = m->now + FRAME_TAIL_US;
    if (m->drop_next) {
      m->drop_next = 0;
      m->drops++;
      m->irq_drop = 1;
    } else {
      m->frames++;
      m->front = !m->front;
      m->irq_done = 1;
    }
  }
  if (m->flush_pending && m->now >= m->flush_end) {
    m->flush_pending = 0;
    m->flush_done = 1;
    m->flush_completed++;
  }
  if (m->clear_busy && m->now >= m->clear_end) {
    m->clear_busy = 0;
    m->clear_done = 1;
    m->clear_completed++;
  }
  if ((m->disp_bits & GS_REGS_DISP_CTRL_EXT_VSYNC) == 0u && m->now >= m->next_vsync) {
    m_do_vsync(m);
    m->next_vsync += m->vsync_period_us;
  }
}

static void m_advance(model_t *m, uint32_t us) {
  uint32_t i;
  for (i = 0; i < us; i++) m_tick(m);
}

/* The external vsync pulse of the test */
static void m_ext_vsync(model_t *m) { m_do_vsync(m); }

static uint32_t m_read(model_t *m, uint32_t off) {
  uint32_t v = 0u;
  m->reads++;
  switch (off) {
  case GS_REGS_OFF_ID:         v = m->id; break;
  case GS_REGS_OFF_GIF_CTRL:   v = m->gif_en ? GS_REGS_GIF_CTRL_ENABLE : 0u; break;
  case GS_REGS_OFF_GIF_STATUS:
    v = (m_gif_idle(m) ? GS_REGS_GIF_STATUS_IDLE : 0u) | (m->gif_error ? GS_REGS_GIF_STATUS_ERROR : 0u);
    break;
  case GS_REGS_OFF_GIF_BASE:   v = m->gif_base; break;
  case GS_REGS_OFF_GIF_SIZE:   v = m->gif_size; break;
  case GS_REGS_OFF_GIF_WR_PTR: v = m->gif_wr * GSFPGA_QW_BYTES; break;
  case GS_REGS_OFF_GIF_RD_PTR:
    if ((rng_next(&m->rng) & 1u) != 0u) m_consume(m); /* the PL runs between two reads */
    v = m->rd_override_on ? m->rd_override : m->gif_rd * GSFPGA_QW_BYTES;
    break;
  case GS_REGS_OFF_FB_BASE0:   v = m->fb_base[0]; break;
  case GS_REGS_OFF_FB_BASE1:   v = m->fb_base[1]; break;
  case GS_REGS_OFF_FB_STATUS:
    v = (m->frame_busy ? GS_REGS_FB_STATUS_BUSY : 0u) | (m->front ? GS_REGS_FB_STATUS_FRONT : 0u);
    break;
  case GS_REGS_OFF_FB_COUNT:   v = (m->drops << GS_REGS_FB_COUNT_DROPS_SHIFT) | (m->frames & GS_REGS_FB_COUNT_FRAMES_MASK); break;
  case GS_REGS_OFF_MEM_CTRL:   v = 0u; break;
  case GS_REGS_OFF_MEM_STATUS:
    v = (m->flush_pending ? GS_REGS_MEM_STATUS_FLUSH_BUSY : 0u) | (m->mem_error ? GS_REGS_MEM_STATUS_ERROR : 0u) |
        (m->flush_done ? GS_REGS_MEM_STATUS_FLUSH_DONE : 0u) | (m->clear_busy ? GS_REGS_MEM_STATUS_CLEAR_BUSY : 0u) |
        (m->clear_done ? GS_REGS_MEM_STATUS_CLEAR_DONE : 0u);
    break;
  case GS_REGS_OFF_DISP_CTRL:  v = m->disp_bits; break; /* START reads 0 */
  case GS_REGS_OFF_DISP_STATUS: v = m_busy(m) ? GS_REGS_DISP_STATUS_BUSY : 0u; break;
  case GS_REGS_OFF_VSYNC_COUNT: v = m->vsync_count; break;
  case GS_REGS_OFF_IRQ_ENABLE: v = m->irq_en; break;
  case GS_REGS_OFF_IRQ_STATUS:
    v = (m->irq_done ? GS_REGS_IRQ_ST_FRAME_DONE : 0u) | (m_gif_idle(m) ? GS_REGS_IRQ_ST_GIF_IDLE : 0u) |
        (m->irq_drop ? GS_REGS_IRQ_ST_FRAME_DROP : 0u) |
        ((m->csr_ev & ~((m->w[GS_REGS_OFF_IMR / 4u] >> IMR_SHIFT) & GS_REGS_CSR_EVENT_MASK) & GS_REGS_CSR_EVENT_MASK) != 0u
             ? GS_REGS_IRQ_ST_GS_PENDING
             : 0u);
    break;
  case GS_REGS_OFF_CSR:        v = GS_REGS_CSR_RESET_VALUE | m->csr_ev; break;
  default:
    if (off >= GS_REGS_OFF_PMODE && off < GS_REGS_OFF_SIGLBLID + 2u * sizeof(uint32_t) && off != GS_REGS_OFF_CSR + 4u)
      v = m->w[off / 4u];
    break;
  }
  trace_add(m, off, v, 0);
  return v;
}

static void m_write(model_t *m, uint32_t off, uint32_t v) {
  m->writes++;
  trace_add(m, off, v, 1);
  switch (off) {
  case GS_REGS_OFF_GIF_CTRL: {
    int en = (v & GS_REGS_GIF_CTRL_ENABLE) != 0u;
    m->gif_ctrl_writes++;
    if ((v & GS_REGS_GIF_CTRL_UNPACK_RESET) != 0u) {
      m->unpack_pulses++;
      if (!m_gif_idle(m)) m->unpack_while_gif_busy++;
    }
    if (en && !m->gif_en) {
      if (!m_gif_idle(m)) m->protocol_errors++; /* enable only while idle */
      if (m->gif_wr != 0u) m->protocol_errors++; /* GIF_WR_PTR must be 0 before the enable */
      m->gif_rd = m->rd_after_enable / GSFPGA_QW_BYTES;
      m->gif_unread = 0u;
      m->gif_en = 1;
    } else if (!en && m->gif_en) {
      m->gif_en = 0;
      m->gif_stop_done_at = m->now + m->idle_delay_us;
      m->gif_rd = 0u; /* gs_gifdma sets the read pointer to 0 */
      m->gif_unread = 0u;
      m->gif_error = 0;
    }
    break;
  }
  case GS_REGS_OFF_GIF_BASE:
  case GS_REGS_OFF_GIF_SIZE:
    if (m->gif_en || m->now < m->gif_stop_done_at) m->protocol_errors++; /* change only while idle */
    if (off == GS_REGS_OFF_GIF_BASE)
      m->gif_base = v & m->ptr_mask;
    else
      m->gif_size = v & m->ptr_mask;
    break;
  case GS_REGS_OFF_GIF_WR_PTR: {
    uint32_t nq = ring_qw_count(m);
    uint32_t nw;
    if (!m->gif_en) {
      m->gif_wr = 0u;
      if (v != 0u) m->protocol_errors++;
      break;
    }
    if ((v % GSFPGA_QW_BYTES) != 0u || v >= m->gif_size) {
      m->protocol_errors++;
      break;
    }
    nw = v / GSFPGA_QW_BYTES;
    {
      uint32_t delta = (nw + nq - m->gif_wr) % nq;
      if (nw < m->gif_wr) m->wr_wraps++;
      if (m->gif_unread + delta > nq - 1u) m->overrun_errors++; /* the ring must keep one quadword free */
      m->gif_unread += delta;
    }
    m->gif_wr = nw;
    break;
  }
  case GS_REGS_OFF_FB_BASE0: m->fb_base[0] = v; break;
  case GS_REGS_OFF_FB_BASE1: m->fb_base[1] = v; break;
  case GS_REGS_OFF_MEM_CTRL:
    if ((v & GS_REGS_MEM_CTRL_FLUSH) != 0u) {
      m->flush_pulses++;
      if (!m->flush_never) {
        if (m->flush_us == 0u) {
          m->flush_done = 1;
          m->flush_completed++;
        } else {
          m->flush_pending = 1;
          m->flush_end = m->now + m->flush_us;
        }
      }
    }
    if ((v & GS_REGS_MEM_CTRL_CLEAR) != 0u) {
      m->clear_pulses++;
      if (!m_gif_idle(m)) m->clear_while_gif_busy++;
      if (!m->clear_never && !m->clear_busy) { /* gs_top ignores a start pulse while the clear is busy */
        m->clear_started++;
        if (m->clear_us == 0u) {
          m->clear_done = 1;
          m->clear_completed++;
        } else {
          m->clear_busy = 1;
          m->clear_end = m->now + m->clear_us;
        }
      }
    }
    break;
  case GS_REGS_OFF_MEM_STATUS:
    if ((v & ~(GS_REGS_MEM_STATUS_FLUSH_DONE | GS_REGS_MEM_STATUS_ERROR | GS_REGS_MEM_STATUS_CLEAR_DONE)) != 0u)
      m->bad_mem_status_writes++;
    if ((v & GS_REGS_MEM_STATUS_FLUSH_DONE) != 0u) m->flush_done = 0;
    if ((v & GS_REGS_MEM_STATUS_CLEAR_DONE) != 0u) {
      m->clear_done_clears++;
      m->clear_done = 0;
    }
    if ((v & GS_REGS_MEM_STATUS_ERROR) != 0u) {
      m->mem_err_clears++;
      if (!m->err_no_w1c) m->mem_error = 0;
      if (m->err_new_at_clear) m->mem_error = 1;
    }
    break;
  case GS_REGS_OFF_DISP_CTRL: {
    uint32_t bits = v & GSFPGA_DISP_FLAGS_MASK;
    if (m->no_ext_vsync_bit) bits &= ~GS_REGS_DISP_CTRL_EXT_VSYNC;
    if (((bits ^ m->disp_bits) & GS_REGS_DISP_CTRL_EXT_VSYNC) != 0u) m->next_vsync = m->now + m->vsync_period_us;
    m->disp_bits = bits;
    if ((v & GS_REGS_DISP_CTRL_START) != 0u) {
      m->start_pulses++;
      if (m->fb_base[0] == 0u || m->fb_base[1] == 0u) m->start_without_fb++;
      if (m_busy(m))
        m->start_while_busy++; /* the hardware drops this frame: the library must not do it */
      else
        m_start_frame(m);
    }
    break;
  }
  case GS_REGS_OFF_IRQ_ENABLE:
    m->irq_en = v & (GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_GIF_IDLE | GS_REGS_IRQ_EN_FRAME_DROP);
    break;
  case GS_REGS_OFF_IRQ_STATUS:
    if ((v & GS_REGS_IRQ_ST_FRAME_DONE) != 0u) m->irq_done = 0;
    if ((v & GS_REGS_IRQ_ST_FRAME_DROP) != 0u) m->irq_drop = 0;
    if ((v & ~(GS_REGS_IRQ_ST_FRAME_DONE | GS_REGS_IRQ_ST_FRAME_DROP)) != 0u) m->bad_irq_status_writes++;
    break;
  case GS_REGS_OFF_CSR:
    m->csr_last_write = v;
    m->csr_ev &= ~(v & GS_REGS_CSR_EVENT_MASK);
    if ((v & GS_REGS_CSR_RESET) != 0u) {
      m->gs_resets++;
      m->csr_ev = 0u;
    }
    break;
  default:
    if (off >= GS_REGS_OFF_PMODE && off < GS_REGS_OFF_SIGLBLID + 2u * sizeof(uint32_t) && off != GS_REGS_OFF_CSR + 4u)
      m->w[off / 4u] = v;
    break;
  }
}

/* Backend functions */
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
  m->irq_waits++;
  if (!m->armed) m->wait_while_off++; /* the library must rearm before it sleeps */
  if (m->spurious_left > 0u) {
    m->spurious_left--;
    m->armed = 0;
    return GSFPGA_OK;
  }
  for (t = 0; t < timeout_us; t++) {
    if (m->armed && m_irq_line(m)) {
      m->armed = 0; /* UIO: the line is off until the next write of 1 */
      return GSFPGA_OK;
    }
    m_tick(m);
    if ((t & 15u) == 0u) m_consume(m);
  }
  return GSFPGA_E_TIMEOUT;
}

static int op_irq_rearm(void *ctx) {
  model_t *m = ctx;
  m->armed = 1;
  m->irq_rearms++;
  return GSFPGA_OK;
}

static void op_close(void *ctx) { ((model_t *)ctx)->close_calls++; }

/* Test memory and ops table */
static _Alignas(4096) uint8_t region_mem[REGION_SIZE];
static uint8_t src_buf[(size_t)4096u * GSFPGA_QW_BYTES + 16u];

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

static void model_init(model_t *m, uint32_t seed, const uint8_t *ring_mem) {
  memset(m, 0, sizeof *m);
  m->id = GS_REGS_ID_VALUE;
  m->rng = seed != 0u ? seed : 1u;
  m->w[GS_REGS_OFF_IMR / 4u] = GS_REGS_IMR_RESET_VALUE;
  m->ptr_mask = 0xFFFFFFFFu;
  m->ring_mem = ring_mem;
  m->rate_max = 3u;
  m->front = 1; /* FB_STATUS FRONT is 1 after a reset */
  m->frame_us = 200u;
  m->vsync_period_us = 16667u;
  m->next_vsync = m->vsync_period_us;
  m->flush_us = 5u;
  m->clear_us = 40u;
  m->armed = 1;
}

/* A model and a handle in one object, so the tests are short */
typedef struct rig {
  model_t m;
  gsfpga_t dev;
  gsfpga_region_t reg;
} rig_t;

static rig_t *rig_new(uint32_t seed, int with_irq) {
  rig_t *r = calloc(1, sizeof *r);
  gsfpga_ops_t ops = model_ops(with_irq);
  int rc;
  if (r == NULL) {
    printf("out of memory\n");
    exit(2);
  }
  memset(region_mem, 0, sizeof region_mem);
  model_init(&r->m, seed, region_mem);
  gsfpga_region_init(&r->reg, region_mem, REGION_PHYS, REGION_SIZE, 0u);
  rc = gsfpga_open_ops(&r->dev, &ops, &r->m);
  CHECK(rc == GSFPGA_OK, "open_ops returned %d", rc);
  return r;
}

static void rig_free(rig_t *r) {
  gsfpga_close(&r->dev);
  CHECK(r->m.close_calls == 1u, "close callback calls %u", r->m.close_calls);
  free(r);
}

/* A quadword of the test data */
static void put_qw(uint8_t *dst, uint64_t seq) {
  uint64_t lo = seq;
  uint64_t hi = ~seq ^ QW_HI_XOR;
  memcpy(dst, &lo, sizeof lo);
  memcpy(dst + sizeof lo, &hi, sizeof hi);
}

/* ------------------------------------------------------------------------- */
/* Tests                                                                     */
/* ------------------------------------------------------------------------- */

static void test_strerror(void) {
  int c;
  for (c = GSFPGA_E_IRQ; c <= GSFPGA_OK; c++) {
    const char *s = gsfpga_strerror(c);
    CHECK(s != NULL && s[0] != '\0' && strcmp(s, "unknown error") != 0, "no text for code %d", c);
  }
  CHECK(strcmp(gsfpga_strerror(-99), "unknown error") == 0, "text for an unknown code");
}

static void test_open_and_id(void) {
  model_t m;
  gsfpga_t dev;
  gsfpga_ops_t ops = model_ops(0);
  gsfpga_ops_t bad = model_ops(0);
  gsfpga_ops_t bad_irq = model_ops(1);
  int rc;
  uint32_t v = 0;

  /* good ID */
  model_init(&m, 1, region_mem);
  rc = gsfpga_open_ops(&dev, &ops, &m);
  CHECK(rc == GSFPGA_OK, "open with good ID: %d", rc);
  CHECK(gsfpga_id(&dev) == GS_REGS_ID_VALUE, "ID value %08x", (unsigned)gsfpga_id(&dev));
  rc = gsfpga_reg_read(&dev, GS_REGS_OFF_ID, &v);
  CHECK(rc == GSFPGA_OK && v == GS_REGS_ID_VALUE, "reg_read ID");
  CHECK(gsfpga_reg_read(&dev, GS_REGS_BLOCK_SIZE, &v) == GSFPGA_E_INVAL, "reg_read beyond the block");
  CHECK(gsfpga_reg_read(&dev, 2u, &v) == GSFPGA_E_INVAL, "reg_read unaligned");
  CHECK(gsfpga_reg_write(&dev, GS_REGS_BLOCK_SIZE, 0) == GSFPGA_E_INVAL, "reg_write beyond the block");
  CHECK(gsfpga_set_poll_us(&dev, 7u) == GSFPGA_OK, "set_poll_us");
  gsfpga_close(&dev);
  CHECK(m.close_calls == 1u, "close callback");
  gsfpga_close(&dev); /* a closed handle is allowed */
  CHECK(m.close_calls == 1u, "second close calls the backend again");
  CHECK(gsfpga_gif_write(&dev, src_buf, 1u, 0u, NULL) == GSFPGA_E_STATE, "write on a closed handle");

  /* wrong ID values: 0, a near value, all ones */
  {
    static const uint32_t bad_ids[] = {0x00000000u, GS_REGS_ID_VALUE ^ 1u, 0xFFFFFFFFu, 0x47530002u};
    unsigned i;
    for (i = 0; i < sizeof bad_ids / sizeof bad_ids[0]; i++) {
      model_init(&m, 1, region_mem);
      m.id = bad_ids[i];
      rc = gsfpga_open_ops(&dev, &ops, &m);
      CHECK(rc == GSFPGA_E_ID, "open with ID %08x gave %d", (unsigned)bad_ids[i], rc);
      CHECK(m.close_calls == 0u, "close callback after a failed open");
      CHECK(m.writes == 0u, "the failed open wrote a register");
      CHECK(gsfpga_id(&dev) == 0u, "ID of a failed open");
      CHECK(gsfpga_mem_flush(&dev, 10u) == GSFPGA_E_STATE, "flush on a failed open");
      CHECK(gsfpga_mem_error_clear(&dev) == GSFPGA_E_STATE, "error clear on a failed open");
      gsfpga_close(&dev);
      CHECK(m.close_calls == 0u, "close of a failed open called the backend");
    }
  }

  /* bad ops */
  bad.read32 = NULL;
  model_init(&m, 1, region_mem);
  CHECK(gsfpga_open_ops(&dev, &bad, &m) == GSFPGA_E_INVAL, "open without read32");
  CHECK(gsfpga_open_ops(&dev, NULL, &m) == GSFPGA_E_INVAL, "open without ops");
  CHECK(gsfpga_open_ops(NULL, &ops, &m) == GSFPGA_E_INVAL, "open without handle");
  bad_irq.irq_rearm = NULL;
  CHECK(gsfpga_open_ops(&dev, &bad_irq, &m) == GSFPGA_E_INVAL, "open with irq_wait and no irq_rearm");
}

/* 1 if the path can be opened for read and write (then a failure of the library is a real error) */
static int path_usable(const char *path) {
  int fd = open(path, O_RDWR | O_SYNC);
  if (fd < 0) return 0;
  close(fd);
  return 1;
}

/* The real memory-mapped backend and region_map on a file that stands in for /dev/mem */
static void test_mmap_backends(void) {
  FILE *f = tmpfile();
  char path[64];
  int fd;
  gsfpga_t dev;
  gsfpga_region_t reg;
  const uint32_t id = GS_REGS_ID_VALUE;
  const uint32_t blk = 0x2100u; /* not page aligned: the library must handle the offset in the page */
  uint32_t v;
  uint32_t rb = 0;
  int rc;
  if (f == NULL) {
    printf("NOT RUN: tmpfile failed (%s)\n", strerror(errno));
    return;
  }
  fd = fileno(f);
  snprintf(path, sizeof path, "/proc/self/fd/%d", fd);
  if (ftruncate(fd, 0x8000) != 0) {
    printf("NOT RUN: ftruncate failed\n");
    fclose(f);
    return;
  }
  CHECK(pwrite(fd, &id, sizeof id, blk + GS_REGS_OFF_ID) == (ssize_t)sizeof id, "pwrite of the ID");
  v = 0x00000040u;
  CHECK(pwrite(fd, &v, sizeof v, blk + GS_REGS_OFF_GIF_RD_PTR) == (ssize_t)sizeof v, "pwrite of GIF_RD_PTR");
  if (!path_usable(path)) {
    printf("NOT RUN: %s cannot be opened (%s)\n", path, strerror(errno));
    fclose(f);
    return;
  }
  rc = gsfpga_open_devmem(&dev, path, blk, 0);
  CHECK(rc == GSFPGA_OK, "open_devmem on a file: %d", rc);
  if (rc == GSFPGA_OK) {
    CHECK(gsfpga_id(&dev) == GS_REGS_ID_VALUE, "ID through the map");
    CHECK(gsfpga_reg_read(&dev, GS_REGS_OFF_GIF_RD_PTR, &v) == GSFPGA_OK && v == 0x40u, "read through the map");
    CHECK(gsfpga_reg_write(&dev, GS_REGS_OFF_GIF_BASE, 0xCAFEBABEu) == GSFPGA_OK, "write through the map");
    CHECK(pread(fd, &rb, sizeof rb, blk + GS_REGS_OFF_GIF_BASE) == (ssize_t)sizeof rb && rb == 0xCAFEBABEu,
          "the file has %08x", (unsigned)rb);
    /* the real default time functions: a short poll that times out */
    rc = gsfpga_gif_wait_idle(&dev, 2000u);
    CHECK(rc == GSFPGA_E_TIMEOUT, "wait_idle on a register block that never gets idle: %d", rc);
    gsfpga_close(&dev);
  }
  /* wrong ID in the file */
  rc = gsfpga_open_devmem(&dev, path, 0x3000u, 0);
  CHECK(rc == GSFPGA_E_ID, "open_devmem with a wrong ID: %d", rc);
  /* an absent file */
  errno = 0;
  rc = gsfpga_open_devmem(&dev, "/nonexistent/gsfpga", 0u, 0);
  CHECK(rc == GSFPGA_E_OPEN && errno == ENOENT, "open_devmem on an absent file: %d errno %d", rc, errno);
  errno = 0;
  rc = gsfpga_open_uio(&dev, "/nonexistent/uio9", 0u, 0);
  CHECK(rc == GSFPGA_E_OPEN && errno == ENOENT, "open_uio on an absent file: %d errno %d", rc, errno);
  CHECK(gsfpga_open_devmem(&dev, path, 2u, 0) == GSFPGA_E_INVAL, "open_devmem with an unaligned address");
  CHECK(gsfpga_open_uio(&dev, NULL, 0u, 0) == GSFPGA_E_INVAL, "open_uio without a path");

  /* region_map with a path (a udmabuf device): offset 0 in the file */
  memset(&reg, 0, sizeof reg);
  rc = gsfpga_region_map(&reg, path, 0x20000000ull, 0x2000u, 0u);
  CHECK(rc == GSFPGA_OK, "region_map on a file: %d", rc);
  if (rc == GSFPGA_OK) {
    uint64_t pat = 0x1122334455667788ull;
    uint64_t back = 0;
    CHECK(reg.phys == 0x20000000ull && reg.size == 0x2000u && reg.virt != NULL, "region fields");
    memcpy(reg.virt, &pat, sizeof pat);
    CHECK(pread(fd, &back, sizeof back, 0) == (ssize_t)sizeof back && back == pat, "region data in the file");
    gsfpga_region_unmap(&reg);
    CHECK(reg.virt == NULL, "region_unmap clears the region");
  }
  rc = gsfpga_region_map(&reg, path, 0x20000000ull, 0x2000u, GSFPGA_MAP_CACHED);
  CHECK(rc == GSFPGA_OK, "region_map cached: %d", rc);
  if (rc == GSFPGA_OK) gsfpga_region_unmap(&reg);
  CHECK(gsfpga_region_map(&reg, path, 0u, 0u, 0u) == GSFPGA_E_INVAL, "region_map with size 0");
  CHECK(gsfpga_region_map(&reg, path, 0u, 4096u, 0x80u) == GSFPGA_E_INVAL, "region_map with an unknown flag");
  CHECK(gsfpga_region_map(&reg, "/nonexistent/gsfpga", 0u, 4096u, 0u) == GSFPGA_E_OPEN, "region_map on an absent file");
  gsfpga_region_unmap(&reg); /* a region that was not mapped is allowed */
  fclose(f);
}

/* Cache functions must not crash on any alignment (on aarch64 they use dc cvac) */
static void test_cache_ops(void) {
  static _Alignas(64) uint8_t buf[256];
  memset(buf, 0xA5, sizeof buf);
  gsfpga_cache_clean(buf + 3, 100u);
  gsfpga_cache_clean_inval(buf + 1, 200u);
  gsfpga_cache_clean(buf, 0u);
  CHECK(buf[0] == 0xA5 && buf[255] == 0xA5, "buffer after cache functions");
}

/*
 * A ring of rq quadwords at offset off of reg. The writer sends total quadwords in chunks
 * of 1 to max_chunk. The model consumer takes up to rate_max quadwords in each step.
 */
static void run_ring(rig_t *r, const gsfpga_region_t *reg, uint32_t rq, uint32_t off, uint32_t rate_max, uint32_t max_chunk,
                     uint32_t total_mult, uint32_t idle_delay) {
  model_t *m = &r->m;
  size_t total = (size_t)rq * total_mult + (rng_next(&m->rng) % 17u);
  size_t sent = 0;
  uint64_t seq = 0;
  unsigned alt = 0;
  int rc;
  uint32_t free_qw = 0;

  m->rate_max = rate_max;
  m->idle_delay_us = idle_delay;
  m->ring_mem = reg->virt;
  m->next_seq = 0;
  m->consumed = 0;
  m->wr_wraps = 0;
  m->data_errors = m->overrun_errors = m->protocol_errors = 0;
  rc = gsfpga_gif_setup(&r->dev, reg, off, rq * GSFPGA_QW_BYTES, 1000000u);
  CHECK(rc == GSFPGA_OK, "ring %u: setup returned %d", (unsigned)rq, rc);
  if (rc != GSFPGA_OK) return;
  CHECK(m->gif_en && m->gif_base == (uint32_t)(reg->phys + off) && m->gif_size == rq * GSFPGA_QW_BYTES,
        "ring %u: registers after setup", (unsigned)rq);
  rc = gsfpga_gif_free(&r->dev, &free_qw);
  CHECK(rc == GSFPGA_OK && free_qw == rq - 1u, "ring %u: free %u after setup (expected %u)", (unsigned)rq, (unsigned)free_qw,
        (unsigned)(rq - 1u));
  while (sent < total) {
    size_t n = 1u + (rng_next(&m->rng) % max_chunk);
    size_t written = 0;
    size_t i;
    uint8_t *p;
    if (n > total - sent) n = total - sent;
    alt ^= 1u;
    p = src_buf + alt; /* every second write has a source that is not aligned */
    for (i = 0; i < n; i++) put_qw(p + i * GSFPGA_QW_BYTES, seq + i);
    rc = gsfpga_gif_write(&r->dev, p, n, 60000000u, &written);
    if (rc != GSFPGA_OK || written != n) {
      CHECK(0, "ring %u: write of %u quadwords gave %d, written %u", (unsigned)rq, (unsigned)n, rc, (unsigned)written);
      return;
    }
    sent += n;
    seq += n;
  }
  rc = gsfpga_gif_wait_idle(&r->dev, 60000000u);
  CHECK(rc == GSFPGA_OK, "ring %u: wait_idle %d", (unsigned)rq, rc);
  CHECK(m->consumed == total, "ring %u: consumer took %llu of %llu quadwords", (unsigned)rq, (unsigned long long)m->consumed,
        (unsigned long long)total);
  CHECK(m->data_errors == 0u, "ring %u: %u wrong quadwords", (unsigned)rq, m->data_errors);
  CHECK(m->overrun_errors == 0u, "ring %u: %u overruns (the ring was not kept one quadword free)", (unsigned)rq,
        m->overrun_errors);
  CHECK(m->protocol_errors == 0u, "ring %u: %u protocol errors", (unsigned)rq, m->protocol_errors);
  CHECK(m->wr_wraps == (unsigned)(total / rq), "ring %u: %u wraps of the write pointer, expected %u", (unsigned)rq, m->wr_wraps,
        (unsigned)(total / rq));
  CHECK(m->gif_wr == m->gif_rd, "ring %u: pointers differ after the drain", (unsigned)rq);
  rc = gsfpga_gif_stop(&r->dev, 1000000u);
  CHECK(rc == GSFPGA_OK && !m->gif_en && m->gif_rd == 0u, "ring %u: stop", (unsigned)rq);
  CHECK(m->protocol_errors == 0u, "ring %u: protocol errors after stop", (unsigned)rq);
}

static void test_ring_wrap(const gsfpga_region_t *reg_in, const char *what) {
  static const uint32_t sizes[] = {2u, 3u, 4u, 5u, 7u, 8u, 16u, 17u, 64u, 255u, 256u, 1000u};
  static const uint32_t rates[] = {1u, 3u, 40u};
  unsigned si;
  unsigned ri;
  unsigned run = 0;
  for (si = 0; si < sizeof sizes / sizeof sizes[0]; si++) {
    for (ri = 0; ri < sizeof rates / sizeof rates[0]; ri++) {
      rig_t *r = rig_new(0x1234u + si * 31u + ri, 0);
      uint32_t rq = sizes[si];
      uint32_t ring_bytes = rq * GSFPGA_QW_BYTES;
      /* offsets: the region start, an odd quadword offset, the end of the region */
      uint32_t offs[3];
      uint32_t off;
      gsfpga_region_t reg = *reg_in;
      offs[0] = 0u;
      offs[1] = 5u * GSFPGA_QW_BYTES;
      offs[2] = (uint32_t)(reg.size - ring_bytes);
      off = offs[run % 3u];
      /* the model reads the ring through the same memory as the library writes it */
      run++;
      run_ring(r, &reg, rq, off, rates[ri], (run % 2u) ? 3u * rq : (rq > 1u ? rq - 1u : 1u), 5u, (run % 4u) * 3u);
      rig_free(r);
    }
  }
  printf("ring wrap test (%s): %u runs\n", what, run);
}

static void test_ring_full(void) {
  rig_t *r = rig_new(77u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  size_t written = 99;
  uint32_t free_qw = 99;
  uint64_t t0;
  int rc;
  const uint32_t rq = 8u;
  size_t i;

  m->rate_max = 0u; /* the consumer is stopped */
  m->ring_mem = region_mem;
  rc = gsfpga_gif_setup(d, &r->reg, 0u, rq * GSFPGA_QW_BYTES, 1000u);
  CHECK(rc == GSFPGA_OK, "setup: %d", rc);
  for (i = 0; i < rq - 1u; i++) put_qw(src_buf + i * GSFPGA_QW_BYTES, i);
  /* exactly the capacity: ok, then the ring is full */
  rc = gsfpga_gif_write(d, src_buf, rq - 1u, 0u, &written);
  CHECK(rc == GSFPGA_OK && written == rq - 1u, "write of the capacity: %d, written %u", rc, (unsigned)written);
  CHECK(m->gif_wr == rq - 1u && m->gif_rd == 0u, "pointers: wr %u rd %u", (unsigned)m->gif_wr, (unsigned)m->gif_rd);
  CHECK(m->gif_wr != m->gif_rd, "a full ring looks empty (write pointer = read pointer)");
  CHECK(m->overrun_errors == 0u, "overrun");
  rc = gsfpga_gif_free(d, &free_qw);
  CHECK(rc == GSFPGA_OK && free_qw == 0u, "free of a full ring: %d, %u", rc, (unsigned)free_qw);
  /* one more quadword: no write, timeout 0 gives one try */
  put_qw(src_buf, rq - 1u);
  t0 = m->now;
  rc = gsfpga_gif_write(d, src_buf, 1u, 0u, &written);
  CHECK(rc == GSFPGA_E_TIMEOUT && written == 0u, "full ring, timeout 0: %d, written %u", rc, (unsigned)written);
  CHECK(m->now == t0, "timeout 0 waited");
  CHECK(m->gif_wr == rq - 1u, "the write pointer moved at a full ring");
  /* timeout 500: the writer waits at least 500 microseconds and not much longer */
  t0 = m->now;
  rc = gsfpga_gif_write(d, src_buf, 1u, 500u, &written);
  CHECK(rc == GSFPGA_E_TIMEOUT && written == 0u, "full ring, timeout 500: %d", rc);
  CHECK(m->now - t0 >= 500u && m->now - t0 <= 500u + 40u, "waited %llu microseconds", (unsigned long long)(m->now - t0));
  CHECK(m->gif_wr == rq - 1u && m->overrun_errors == 0u, "full ring: the pointer changed");
  /* a GIF error ends the wait with its own code */
  m->gif_error = 1;
  rc = gsfpga_gif_write(d, src_buf, 1u, 500u, &written);
  CHECK(rc == GSFPGA_E_GIF && written == 0u, "full ring with GIF error: %d", rc);
  CHECK(gsfpga_gif_wait_idle(d, 0u) == GSFPGA_E_GIF, "wait_idle with GIF error");
  m->gif_error = 0;
  /* a bad GIF_RD_PTR: not a multiple of 16, then outside of the ring */
  m->rd_override_on = 1;
  m->rd_override = 7u;
  rc = gsfpga_gif_write(d, src_buf, 1u, 0u, &written);
  CHECK(rc == GSFPGA_E_HW, "unaligned GIF_RD_PTR: %d", rc);
  m->rd_override = rq * GSFPGA_QW_BYTES;
  rc = gsfpga_gif_write(d, src_buf, 1u, 0u, &written);
  CHECK(rc == GSFPGA_E_HW, "GIF_RD_PTR at the ring size: %d", rc);
  CHECK(gsfpga_gif_free(d, &free_qw) == GSFPGA_E_HW, "free with a bad GIF_RD_PTR");
  m->rd_override_on = 0;
  /* the consumer runs again: a write of more than the capacity goes through in parts */
  m->rate_max = 2u;
  for (i = 0; i < 20u; i++) put_qw(src_buf + 16u + i * GSFPGA_QW_BYTES, rq - 1u + i);
  rc = gsfpga_gif_write(d, src_buf + 16u, 20u, 1000000u, &written);
  CHECK(rc == GSFPGA_OK && written == 20u, "write of 20 quadwords into a ring of 8: %d, written %u", rc, (unsigned)written);
  rc = gsfpga_gif_wait_idle(d, 1000000u);
  CHECK(rc == GSFPGA_OK && m->consumed == (rq - 1u) + 20u && m->data_errors == 0u, "data after the full ring: consumed %llu, errors %u",
        (unsigned long long)m->consumed, m->data_errors);
  /* partial write: the consumer is stopped, the writer takes the capacity and times out */
  m->rate_max = 0u;
  for (i = 0; i < 10u; i++) put_qw(src_buf + i * GSFPGA_QW_BYTES, m->next_seq + i);
  rc = gsfpga_gif_write(d, src_buf, 10u, 200u, &written);
  CHECK(rc == GSFPGA_E_TIMEOUT && written == rq - 1u, "partial write: %d, written %u (expected %u)", rc, (unsigned)written,
        (unsigned)(rq - 1u));
  CHECK(m->overrun_errors == 0u && m->protocol_errors == 0u, "errors in the partial write");
  /* the capacity of the smallest ring is one quadword */
  rc = gsfpga_gif_stop(d, 1000u);
  CHECK(rc == GSFPGA_OK, "stop");
  rc = gsfpga_gif_setup(d, &r->reg, 0u, 2u * GSFPGA_QW_BYTES, 1000u);
  CHECK(rc == GSFPGA_OK, "setup of a ring with 2 quadwords");
  m->next_seq = 0;
  put_qw(src_buf, 0u);
  put_qw(src_buf + GSFPGA_QW_BYTES, 1u);
  rc = gsfpga_gif_write(d, src_buf, 2u, 100u, &written);
  CHECK(rc == GSFPGA_E_TIMEOUT && written == 1u, "ring with 2 quadwords holds 1: %d, written %u", rc, (unsigned)written);
  CHECK(m->overrun_errors == 0u && m->protocol_errors == 0u, "errors in the small ring");
  /* no ring */
  rc = gsfpga_gif_stop(d, 1000u);
  CHECK(rc == GSFPGA_OK, "stop");
  rc = gsfpga_gif_write(d, src_buf, 1u, 0u, &written);
  CHECK(rc == GSFPGA_E_STATE && written == 0u, "write after stop: %d", rc);
  CHECK(gsfpga_gif_free(d, &free_qw) == GSFPGA_E_STATE, "free after stop");
  rig_free(r);
}

static void test_ring_setup_errors(void) {
  rig_t *r = rig_new(5u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  gsfpga_region_t reg = r->reg;
  gsfpga_region_t high;
  gsfpga_region_t novirt;
  unsigned w0;
  int rc;

  /* bad parameters: no register write */
  w0 = m->writes;
  CHECK(gsfpga_gif_setup(d, NULL, 0u, 64u, 100u) == GSFPGA_E_INVAL, "setup without region");
  CHECK(gsfpga_gif_setup(d, &reg, 8u, 64u, 100u) == GSFPGA_E_INVAL, "setup with an offset that is not a multiple of 16");
  CHECK(gsfpga_gif_setup(d, &reg, 0u, 40u, 100u) == GSFPGA_E_INVAL, "setup with a size that is not a multiple of 16");
  CHECK(gsfpga_gif_setup(d, &reg, 0u, 16u, 100u) == GSFPGA_E_INVAL, "setup with 1 quadword");
  CHECK(gsfpga_gif_setup(d, &reg, 0u, 0u, 100u) == GSFPGA_E_INVAL, "setup with size 0");
  CHECK(gsfpga_gif_setup(d, &reg, REGION_SIZE - 16u, 64u, 100u) == GSFPGA_E_RANGE, "setup behind the region end");
  CHECK(gsfpga_gif_setup(d, &reg, REGION_SIZE, 32u, 100u) == GSFPGA_E_RANGE, "setup at the region end");
  novirt = reg;
  novirt.virt = NULL;
  CHECK(gsfpga_gif_setup(d, &novirt, 0u, 64u, 100u) == GSFPGA_E_INVAL, "setup with a region without a map");
  high = reg;
  high.phys = 0xFFFFFF00ull;
  CHECK(gsfpga_gif_setup(d, &high, 0u, 512u, 100u) == GSFPGA_E_RANGE, "setup of a ring above 4 GiB");
  high.phys = 0x100000000ull;
  CHECK(gsfpga_gif_setup(d, &high, 0u, 64u, 100u) == GSFPGA_E_RANGE, "setup of a ring at 4 GiB");
  high.phys = REGION_PHYS + 8u;
  CHECK(gsfpga_gif_setup(d, &high, 0u, 64u, 100u) == GSFPGA_E_INVAL, "setup with an unaligned physical address");
  CHECK(m->writes == w0, "a rejected setup wrote %u registers", m->writes - w0);
  /* the last quadword below 4 GiB is allowed */
  high.phys = 0xFFFFFFC0ull;
  rc = gsfpga_gif_setup(d, &high, 0u, 64u, 100u);
  CHECK(rc == GSFPGA_OK, "setup of a ring that ends at 4 GiB: %d", rc);
  rc = gsfpga_gif_stop(d, 100u);
  CHECK(rc == GSFPGA_OK, "stop");

  /* a narrow pointer register: the readback finds it */
  m->ptr_mask = 0x00FFFFFFu;
  rc = gsfpga_gif_setup(d, &reg, 0u, 64u, 100u);
  CHECK(rc == GSFPGA_E_HW, "setup with narrow pointer registers: %d", rc);
  CHECK(!m->gif_en, "the transfer is enabled after a failed setup");
  CHECK(gsfpga_gif_write(d, src_buf, 1u, 0u, NULL) == GSFPGA_E_STATE, "write after a failed setup");
  m->ptr_mask = 0xFFFFFFFFu;
  /* GIF_RD_PTR is not 0 after the enable */
  m->rd_after_enable = 16u;
  rc = gsfpga_gif_setup(d, &reg, 0u, 64u, 100u);
  CHECK(rc == GSFPGA_E_HW && !m->gif_en, "setup with GIF_RD_PTR not 0 after the enable: %d", rc);
  m->rd_after_enable = 0u;
  rc = gsfpga_gif_stop(d, 100u);
  CHECK(rc == GSFPGA_OK, "stop");
  rc = gsfpga_gif_setup(d, &reg, 0u, 64u, 100u);
  CHECK(rc == GSFPGA_OK, "setup after the errors: %d", rc);
  CHECK(m->protocol_errors == 0u, "protocol errors in the setup tests: %u", m->protocol_errors);
  rig_free(r);

  /* idle time of the stop: timeout shorter and longer than the time */
  r = rig_new(6u, 0);
  m = &r->m;
  d = &r->dev;
  m->ring_mem = region_mem;
  rc = gsfpga_gif_setup(d, &r->reg, 0u, 64u, 100u);
  CHECK(rc == GSFPGA_OK, "setup");
  m->idle_delay_us = 100u;
  rc = gsfpga_gif_stop(d, 50u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "stop with a timeout that is too short: %d", rc);
  w0 = m->writes;
  rc = gsfpga_gif_setup(d, &r->reg, 0u, 64u, 20u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "setup with a timeout that is too short: %d", rc);
  CHECK(m->writes == w0 + 1u, "a setup that cannot stop wrote %u registers (expected only GIF_CTRL)", m->writes - w0);
  rc = gsfpga_gif_setup(d, &r->reg, 0u, 64u, 1000u);
  CHECK(rc == GSFPGA_OK, "setup with a long timeout: %d", rc);
  CHECK(m->protocol_errors == 0u, "protocol errors after the idle test: %u", m->protocol_errors);
  rig_free(r);
}

static void test_priv_regs(void) {
  rig_t *r = rig_new(9u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  unsigned i;
  uint64_t v = 0;
  int rc;
  unsigned w0;
  static const uint32_t offs[GSFPGA_PRIV_COUNT] = {
      GS_REGS_OFF_PMODE,    GS_REGS_OFF_SMODE1,  GS_REGS_OFF_SMODE2,   GS_REGS_OFF_SRFSH,   GS_REGS_OFF_SYNCH1,
      GS_REGS_OFF_SYNCH2,   GS_REGS_OFF_SYNCV,   GS_REGS_OFF_DISPFB1,  GS_REGS_OFF_DISPLAY1, GS_REGS_OFF_DISPFB2,
      GS_REGS_OFF_DISPLAY2, GS_REGS_OFF_EXTBUF,  GS_REGS_OFF_EXTDATA,  GS_REGS_OFF_EXTWRITE, GS_REGS_OFF_BGCOLOR,
      GS_REGS_OFF_CSR,      GS_REGS_OFF_IMR,     GS_REGS_OFF_BUSDIR,   GS_REGS_OFF_SIGLBLID};

  /* order of the two words */
  m->ntrace = 0;
  rc = gsfpga_priv_write(d, GSFPGA_PRIV_PMODE, 0x0123456789ABCDEFull);
  CHECK(rc == GSFPGA_OK, "priv_write PMODE: %d", rc);
  CHECK(m->ntrace == 2u && m->trace[0].is_write && m->trace[0].off == GS_REGS_OFF_PMODE && m->trace[0].val == 0x89ABCDEFu &&
            m->trace[1].is_write && m->trace[1].off == GS_REGS_OFF_PMODE + 4u && m->trace[1].val == 0x01234567u,
        "the write order or the words of PMODE are wrong");
  m->ntrace = 0;
  rc = gsfpga_priv_read(d, GSFPGA_PRIV_PMODE, &v);
  CHECK(rc == GSFPGA_OK && v == 0x0123456789ABCDEFull, "priv_read PMODE: %d %016llx", rc, (unsigned long long)v);
  CHECK(m->ntrace == 2u && !m->trace[0].is_write && m->trace[0].off == GS_REGS_OFF_PMODE && m->trace[1].off == GS_REGS_OFF_PMODE + 4u,
        "the read order of PMODE is wrong");
  /* each register has its own offset and holds its own value */
  for (i = 0; i < GSFPGA_PRIV_COUNT; i++) {
    uint64_t pat = 0xA5A5000000000000ull + ((uint64_t)(i + 1u) << 32) + 0x1111u * (i + 1u);
    if (i == GSFPGA_PRIV_CSR) continue;
    m->ntrace = 0;
    rc = gsfpga_priv_write(d, (gsfpga_priv_reg_t)i, pat);
    CHECK(rc == GSFPGA_OK && m->ntrace == 2u && m->trace[0].off == offs[i], "register %u: write %d, offset %03x", i, rc,
          (unsigned)m->trace[0].off);
  }
  for (i = 0; i < GSFPGA_PRIV_COUNT; i++) {
    uint64_t pat = 0xA5A5000000000000ull + ((uint64_t)(i + 1u) << 32) + 0x1111u * (i + 1u);
    if (i == GSFPGA_PRIV_CSR) continue;
    rc = gsfpga_priv_read(d, (gsfpga_priv_reg_t)i, &v);
    CHECK(rc == GSFPGA_OK && v == pat, "register %u: read back %016llx expected %016llx", i, (unsigned long long)v,
          (unsigned long long)pat);
  }
  /* CSR: no raw write, W1C only through csr_clear */
  w0 = m->writes;
  CHECK(gsfpga_priv_write(d, GSFPGA_PRIV_CSR, 0x200u) == GSFPGA_E_INVAL, "priv_write CSR");
  CHECK(gsfpga_priv_write(d, GSFPGA_PRIV_COUNT, 0u) == GSFPGA_E_INVAL, "priv_write with a bad register");
  CHECK(gsfpga_priv_write(d, (gsfpga_priv_reg_t)-1, 0u) == GSFPGA_E_INVAL, "priv_write with a negative register");
  CHECK(gsfpga_priv_read(d, GSFPGA_PRIV_COUNT, &v) == GSFPGA_E_INVAL, "priv_read with a bad register");
  CHECK(gsfpga_priv_read(d, GSFPGA_PRIV_PMODE, NULL) == GSFPGA_E_INVAL, "priv_read without a pointer");
  CHECK(m->writes == w0 && m->gs_resets == 0u, "a rejected CSR write reached the model");
  rc = gsfpga_priv_read(d, GSFPGA_PRIV_CSR, &v);
  CHECK(rc == GSFPGA_OK && v == GS_REGS_CSR_RESET_VALUE, "CSR read %016llx", (unsigned long long)v);
  {
    uint32_t csr = 0;
    m->csr_ev = GS_REGS_CSR_VSINT | GS_REGS_CSR_HSINT | GS_REGS_CSR_FINISH;
    rc = gsfpga_csr_read(d, &csr);
    CHECK(rc == GSFPGA_OK && csr == (GS_REGS_CSR_RESET_VALUE | m->csr_ev), "csr_read %08x", (unsigned)csr);
    rc = gsfpga_csr_clear(d, GS_REGS_CSR_VSINT);
    CHECK(rc == GSFPGA_OK && m->csr_last_write == GS_REGS_CSR_VSINT && m->gs_resets == 0u, "csr_clear VSINT: written %08x",
          (unsigned)m->csr_last_write);
    CHECK(m->csr_ev == (GS_REGS_CSR_HSINT | GS_REGS_CSR_FINISH), "CSR events after the clear: %02x", (unsigned)m->csr_ev);
    w0 = m->writes;
    CHECK(gsfpga_csr_clear(d, GS_REGS_CSR_RESET) == GSFPGA_E_INVAL, "csr_clear with the RESET bit");
    CHECK(gsfpga_csr_clear(d, GS_REGS_CSR_FLUSH) == GSFPGA_E_INVAL, "csr_clear with the FLUSH bit");
    CHECK(gsfpga_csr_clear(d, 0xFFFFFFFFu) == GSFPGA_E_INVAL, "csr_clear with all bits");
    CHECK(m->writes == w0 && m->gs_resets == 0u, "a rejected csr_clear wrote a register");
    rc = gsfpga_csr_clear(d, GS_REGS_CSR_EVENT_MASK);
    CHECK(rc == GSFPGA_OK && m->csr_ev == 0u, "csr_clear of all events");
    rc = gsfpga_gs_reset(d);
    CHECK(rc == GSFPGA_OK && m->gs_resets == 1u && (m->csr_last_write & GS_REGS_CSR_RESET) != 0u, "gs_reset");
  }
  rig_free(r);
}

static void test_flush(void) {
  rig_t *r = rig_new(21u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  uint64_t t0;
  int rc;

  /* normal flush that takes 50 microseconds */
  m->flush_us = 50u;
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_OK, "flush: %d", rc);
  CHECK(m->flush_pulses == 1u && m->flush_completed == 1u, "flush pulses %u completed %u", m->flush_pulses, m->flush_completed);
  CHECK(!m->flush_done && !m->flush_pending, "FLUSH_DONE is not cleared after the flush");
  /* a flush that is done at once */
  m->flush_us = 0u;
  rc = gsfpga_mem_flush(d, 0u);
  CHECK(rc == GSFPGA_OK && m->flush_completed == 2u && !m->flush_done, "flush that is done at once: %d", rc);
  /* a stale FLUSH_DONE must not end the poll early */
  m->flush_us = 100u;
  m->flush_done = 1;
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_OK, "flush with a stale FLUSH_DONE: %d", rc);
  CHECK(m->flush_completed == 3u, "the library returned before the flush was done (completed %u)", m->flush_completed);
  CHECK(!m->flush_done, "FLUSH_DONE is not cleared");
  /* the flush does not end in time: timeout, and no wrong success */
  m->flush_never = 1;
  t0 = m->now;
  rc = gsfpga_mem_flush(d, 500u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "flush that never ends: %d", rc);
  CHECK(m->now - t0 >= 500u && m->now - t0 <= 540u, "flush timeout after %llu microseconds", (unsigned long long)(m->now - t0));
  CHECK(m->flush_pulses == 4u, "flush pulses %u", m->flush_pulses);
  m->flush_never = 0;
  /* a flush with timeout 0 is one try: the flush is not done yet */
  m->flush_us = 30u;
  rc = gsfpga_mem_flush(d, 0u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "flush with timeout 0 and a flush that needs time: %d", rc);
  /* the next flush must wait for the busy flush first, so the old FLUSH_DONE is not taken for the new flush */
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_OK, "flush after a timeout: %d", rc);
  CHECK(m->flush_pulses == 6u && m->flush_completed == m->flush_pulses - 1u,
        "flush pulses %u completed %u (the flush that timed out in the first run never ended)", m->flush_pulses, m->flush_completed);
  CHECK(!m->flush_done && !m->flush_pending, "state after the flush");
  /* the flush stays busy: timeout before the pulse, no new pulse */
  m->flush_us = 100000u;
  rc = gsfpga_mem_flush(d, 10u); /* starts a long flush */
  CHECK(rc == GSFPGA_E_TIMEOUT, "long flush: %d", rc);
  {
    unsigned p0 = m->flush_pulses;
    rc = gsfpga_mem_flush(d, 100u);
    CHECK(rc == GSFPGA_E_TIMEOUT && m->flush_pulses == p0, "flush while the old flush is busy: %d, pulses %u", rc, m->flush_pulses - p0);
  }
  m->flush_pending = 0;
  m->flush_done = 0;
  /* the ERROR bit */
  m->flush_us = 5u;
  m->mem_error = 1;
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_E_MEM, "flush with the ERROR bit: %d", rc);
  CHECK(!m->flush_done, "FLUSH_DONE is not cleared after an error");
  CHECK(m->mem_error && m->mem_err_clears == 0u, "the flush cleared the ERROR bit (an error would be lost)");
  /* the bit is sticky: each next flush gives the error until the library clears it */
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_E_MEM && m->mem_error, "second flush with the sticky ERROR bit: %d", rc);
  /* clear the bit: only bit 1 is written, FLUSH_DONE is not touched */
  m->flush_done = 1;
  m->flush_pending = 0;
  rc = gsfpga_mem_error_clear(d);
  CHECK(rc == GSFPGA_OK && !m->mem_error, "error clear: %d, ERROR %d", rc, m->mem_error);
  CHECK(m->flush_done, "the error clear cleared FLUSH_DONE");
  CHECK(m->mem_err_clears == 1u && m->bad_mem_status_writes == 0u, "error clear: %u writes of bit 1, %u bad writes",
        m->mem_err_clears, m->bad_mem_status_writes);
  m->flush_done = 0;
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_OK, "flush after the error clear: %d", rc);
  /* a clear with the bit at 0 is OK */
  rc = gsfpga_mem_error_clear(d);
  CHECK(rc == GSFPGA_OK && !m->mem_error, "error clear with the bit at 0: %d", rc);
  /* a new error after the clear gives E_MEM again, and a second clear works (3 rounds) */
  {
    int k;
    for (k = 0; k < 3; k++) {
      m->mem_error = 1;
      rc = gsfpga_mem_flush(d, 1000u);
      CHECK(rc == GSFPGA_E_MEM, "round %d: flush with a new error: %d", k, rc);
      rc = gsfpga_mem_error_clear(d);
      CHECK(rc == GSFPGA_OK, "round %d: error clear: %d", k, rc);
      rc = gsfpga_mem_flush(d, 1000u);
      CHECK(rc == GSFPGA_OK, "round %d: flush after the clear: %d", k, rc);
    }
  }
  /* a new error in the clock of the clear: the bit stays 1, the library reports E_MEM */
  m->mem_error = 1;
  m->err_new_at_clear = 1;
  rc = gsfpga_mem_error_clear(d);
  CHECK(rc == GSFPGA_E_MEM && m->mem_error, "error clear with a new error in the same clock: %d", rc);
  m->err_new_at_clear = 0;
  rc = gsfpga_mem_error_clear(d);
  CHECK(rc == GSFPGA_OK && !m->mem_error, "error clear after that: %d", rc);
  /* an old bitstream without the W1C: the bit stays 1, the library reports E_MEM and does not loop */
  m->mem_error = 1;
  m->err_no_w1c = 1;
  rc = gsfpga_mem_error_clear(d);
  CHECK(rc == GSFPGA_E_MEM && m->mem_error, "error clear on an old bitstream: %d", rc);
  rc = gsfpga_mem_flush(d, 1000u);
  CHECK(rc == GSFPGA_E_MEM, "flush on an old bitstream: %d", rc);
  m->err_no_w1c = 0;
  m->mem_error = 0;
  CHECK(m->bad_mem_status_writes == 0u, "MEM_STATUS writes with other bits: %u", m->bad_mem_status_writes);
  rig_free(r);
}

static void test_mem_clear(void) {
  rig_t *r = rig_new(23u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  uint64_t t0;
  unsigned p0;
  int rc;

  /* normal clear that takes 200 microseconds */
  m->clear_us = 200u;
  rc = gsfpga_mem_clear(d, 1000u);
  CHECK(rc == GSFPGA_OK, "clear: %d", rc);
  CHECK(m->clear_pulses == 1u && m->clear_completed == 1u, "clear pulses %u completed %u", m->clear_pulses, m->clear_completed);
  CHECK(!m->clear_done && !m->clear_busy, "CLEAR_DONE is not cleared after the clear");
  CHECK(m->flush_pulses == 0u, "the clear started a flush");
  /* a clear that is done at once, timeout 0 */
  m->clear_us = 0u;
  rc = gsfpga_mem_clear(d, 0u);
  CHECK(rc == GSFPGA_OK && m->clear_completed == 2u && !m->clear_done, "clear that is done at once: %d", rc);
  /* a stale CLEAR_DONE must not end the poll early */
  m->clear_us = 300u;
  m->clear_done = 1;
  rc = gsfpga_mem_clear(d, 1000u);
  CHECK(rc == GSFPGA_OK, "clear with a stale CLEAR_DONE: %d", rc);
  CHECK(m->clear_completed == 3u, "the library returned before the clear was done (completed %u)", m->clear_completed);
  CHECK(!m->clear_done, "CLEAR_DONE is not cleared");
  /* a stale FLUSH_DONE does not end the poll of the clear, and the clear does not clear FLUSH_DONE */
  m->flush_done = 1;
  rc = gsfpga_mem_clear(d, 1000u);
  CHECK(rc == GSFPGA_OK && m->clear_completed == 4u, "clear with a stale FLUSH_DONE: %d, completed %u", rc, m->clear_completed);
  CHECK(m->flush_done, "the clear cleared FLUSH_DONE");
  m->flush_done = 0;
  /* a bitstream without the clear: timeout, no wrong success */
  m->clear_never = 1;
  t0 = m->now;
  rc = gsfpga_mem_clear(d, 500u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "clear that never ends: %d", rc);
  CHECK(m->now - t0 >= 500u && m->now - t0 <= 540u, "clear timeout after %llu microseconds", (unsigned long long)(m->now - t0));
  m->clear_never = 0;
  /* timeout 0 and a clear that needs time: one try, timeout */
  m->clear_us = 50u;
  rc = gsfpga_mem_clear(d, 0u);
  CHECK(rc == GSFPGA_E_TIMEOUT && m->clear_busy, "clear with timeout 0: %d", rc);
  /* the next clear waits for the busy clear first: no pulse while CLEAR_BUSY is 1 */
  p0 = m->clear_pulses;
  rc = gsfpga_mem_clear(d, 1000u);
  CHECK(rc == GSFPGA_OK, "clear after a timeout: %d", rc);
  CHECK(m->clear_pulses == p0 + 1u && m->clear_started == m->clear_completed && !m->clear_busy,
        "clear after a timeout: %u pulses, %u started, %u completed", m->clear_pulses - p0, m->clear_started,
        m->clear_completed);
  /* the clear stays busy: timeout before the pulse, no new pulse */
  m->clear_us = 100000u;
  rc = gsfpga_mem_clear(d, 10u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "long clear: %d", rc);
  p0 = m->clear_pulses;
  rc = gsfpga_mem_clear(d, 100u);
  CHECK(rc == GSFPGA_E_TIMEOUT && m->clear_pulses == p0, "clear while the old clear is busy: %d, pulses %u", rc,
        m->clear_pulses - p0);
  m->clear_busy = 0;
  m->clear_done = 0;
  m->clear_us = 20u;
  /* the ERROR bit: E_MEM, the bit stays (only gsfpga_mem_error_clear clears it) */
  m->mem_error = 1;
  rc = gsfpga_mem_clear(d, 1000u);
  CHECK(rc == GSFPGA_E_MEM && m->mem_error && m->mem_err_clears == 0u, "clear with the ERROR bit: %d", rc);
  CHECK(!m->clear_done, "CLEAR_DONE is not cleared after an error");
  m->mem_error = 0;
  CHECK(m->clear_while_gif_busy == 0u, "clear pulses while the GIF is busy: %u", m->clear_while_gif_busy);
  CHECK(m->bad_mem_status_writes == 0u, "MEM_STATUS writes with other bits: %u", m->bad_mem_status_writes);
  rig_free(r);

  /* the clear waits until the GIF is idle, and it gives a timeout without a pulse if the GIF stays busy */
  r = rig_new(24u, 0);
  m = &r->m;
  d = &r->dev;
  m->ring_mem = region_mem;
  CHECK(gsfpga_gif_setup(d, &r->reg, 0u, 256u, 1000u) == GSFPGA_OK, "setup");
  put_qw(src_buf, 0u);
  put_qw(src_buf + GSFPGA_QW_BYTES, 1u);
  m->rate_max = 0u; /* the consumer stops: the GIF stays busy */
  CHECK(gsfpga_gif_write(d, src_buf, 2u, 0u, NULL) == GSFPGA_OK, "write");
  rc = gsfpga_mem_clear(d, 200u);
  CHECK(rc == GSFPGA_E_TIMEOUT && m->clear_pulses == 0u, "clear while the GIF is busy: %d, pulses %u", rc, m->clear_pulses);
  m->rate_max = 3u; /* the consumer runs again: the clear starts after the ring is empty */
  rc = gsfpga_mem_clear(d, 100000u);
  CHECK(rc == GSFPGA_OK && m->clear_completed == 1u, "clear after the GIF became idle: %d", rc);
  CHECK(m->clear_while_gif_busy == 0u, "clear pulses while the GIF is busy: %u", m->clear_while_gif_busy);
  CHECK(m->consumed == 2u && m->data_errors == 0u, "ring: consumed %llu, data errors %u", (unsigned long long)m->consumed,
        m->data_errors);
  CHECK(m->gif_en, "the clear changed GIF_CTRL ENABLE");
  CHECK(m->protocol_errors == 0u, "protocol errors %u", m->protocol_errors);
  rig_free(r);

  /* closed handle */
  {
    gsfpga_t z;
    memset(&z, 0, sizeof z);
    CHECK(gsfpga_mem_clear(&z, 0u) == GSFPGA_E_STATE, "clear on a closed handle");
  }
}

static void test_gif_unpack_reset(void) {
  rig_t *r = rig_new(25u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  unsigned w0;
  int rc;

  /* GIF off: one write, ENABLE stays 0 */
  rc = gsfpga_gif_unpack_reset(d, 1000u);
  CHECK(rc == GSFPGA_OK, "unpack reset with the GIF off: %d", rc);
  CHECK(m->unpack_pulses == 1u && !m->gif_en, "GIF off: pulses %u, enable %d", m->unpack_pulses, m->gif_en);
  /* GIF on: ENABLE stays 1, the ring keeps its state */
  m->ring_mem = region_mem;
  CHECK(gsfpga_gif_setup(d, &r->reg, 0u, 256u, 1000u) == GSFPGA_OK, "setup");
  put_qw(src_buf, 0u);
  put_qw(src_buf + GSFPGA_QW_BYTES, 1u);
  put_qw(src_buf + 2u * GSFPGA_QW_BYTES, 2u);
  CHECK(gsfpga_gif_write(d, src_buf, 2u, 1000u, NULL) == GSFPGA_OK, "write");
  w0 = m->gif_ctrl_writes;
  rc = gsfpga_gif_unpack_reset(d, 100000u);
  CHECK(rc == GSFPGA_OK, "unpack reset with the GIF on: %d", rc);
  CHECK(m->unpack_pulses == 2u && m->gif_en, "GIF on: pulses %u, enable %d", m->unpack_pulses, m->gif_en);
  CHECK(m->gif_ctrl_writes == w0 + 1u, "GIF_CTRL writes %u (one is correct)", m->gif_ctrl_writes - w0);
  CHECK(m->consumed == 2u, "the reset came before the ring was empty (consumed %llu)", (unsigned long long)m->consumed);
  /* the ring writer continues after the reset */
  CHECK(gsfpga_gif_write(d, src_buf + 2u * GSFPGA_QW_BYTES, 1u, 1000u, NULL) == GSFPGA_OK, "write after the reset");
  CHECK(gsfpga_gif_wait_idle(d, 100000u) == GSFPGA_OK, "idle after the reset");
  CHECK(m->consumed == 3u && m->data_errors == 0u, "ring after the reset: consumed %llu, data errors %u",
        (unsigned long long)m->consumed, m->data_errors);
  /* the GIF stays busy: timeout, no pulse */
  m->rate_max = 0u;
  put_qw(src_buf, 3u);
  CHECK(gsfpga_gif_write(d, src_buf, 1u, 0u, NULL) == GSFPGA_OK, "write");
  rc = gsfpga_gif_unpack_reset(d, 300u);
  CHECK(rc == GSFPGA_E_TIMEOUT && m->unpack_pulses == 2u, "unpack reset while the GIF is busy: %d, pulses %u", rc,
        m->unpack_pulses);
  /* the GIF ERROR bit does not stop the reset */
  m->rate_max = 3u;
  CHECK(gsfpga_gif_wait_idle(d, 100000u) == GSFPGA_OK, "idle");
  m->gif_error = 1;
  rc = gsfpga_gif_unpack_reset(d, 1000u);
  CHECK(rc == GSFPGA_OK && m->unpack_pulses == 3u && m->gif_en, "unpack reset with the GIF ERROR bit: %d", rc);
  m->gif_error = 0;
  CHECK(m->unpack_while_gif_busy == 0u, "unpack reset pulses while the GIF is busy: %u", m->unpack_while_gif_busy);
  CHECK(m->protocol_errors == 0u && m->overrun_errors == 0u, "protocol errors %u, overruns %u", m->protocol_errors,
        m->overrun_errors);
  CHECK(m->gs_resets == 0u && m->flush_pulses == 0u && m->clear_pulses == 0u, "the unpack reset did other actions");
  rig_free(r);
  {
    gsfpga_t z;
    memset(&z, 0, sizeof z);
    CHECK(gsfpga_gif_unpack_reset(&z, 0u) == GSFPGA_E_STATE, "unpack reset on a closed handle");
  }
}

static void fb_cfg(gsfpga_fb_cfg_t *c, const gsfpga_region_t *reg) {
  memset(c, 0, sizeof *c);
  c->region = reg;
  c->width = 64u;
  c->height = 32u;
  c->stride_bytes = 256u;
  c->offset[0] = 0u;
  c->offset[1] = 8192u;
}

static void test_fb_setup(void) {
  rig_t *r = rig_new(31u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  gsfpga_fb_cfg_t c;
  gsfpga_region_t high = r->reg;
  unsigned w0 = m->writes;
  uint64_t phys = 0;
  unsigned idx = 7;
  int rc;
  uint32_t fr = 99;
  uint32_t dr = 99;

  /* before the setup */
  CHECK(gsfpga_fb_ptr(d, 0u) == NULL, "fb_ptr before the setup");
  CHECK(gsfpga_fb_stride(d) == 0u, "fb_stride before the setup");
  CHECK(gsfpga_fb_phys(d, 0u, &phys) == GSFPGA_E_STATE, "fb_phys before the setup");
  CHECK(gsfpga_disp_start(d, 100u) == GSFPGA_E_STATE && m->start_pulses == 0u, "disp_start before the setup");
  CHECK(gsfpga_frame_run(d, 100u, &idx) == GSFPGA_E_STATE && m->start_pulses == 0u, "frame_run before the setup");

  /* wrong configurations: no register write */
  fb_cfg(&c, &r->reg);
  c.width = 62u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "width that is not a multiple of 4");
  fb_cfg(&c, &r->reg);
  c.width = 0u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "width 0");
  fb_cfg(&c, &r->reg);
  c.height = 0u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "height 0");
  fb_cfg(&c, &r->reg);
  c.stride_bytes = 252u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "stride that is smaller than a row");
  fb_cfg(&c, &r->reg);
  c.stride_bytes = 264u;
  c.width = 64u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "stride that is not a multiple of 16");
  fb_cfg(&c, &r->reg);
  c.offset[1] = 8200u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "offset that is not a multiple of 16");
  fb_cfg(&c, &r->reg);
  c.offset[1] = 4096u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "buffers that overlap");
  fb_cfg(&c, &r->reg);
  c.offset[1] = 0u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "the same offset for both buffers");
  fb_cfg(&c, &r->reg);
  c.offset[1] = REGION_SIZE - 8192u + 16u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_RANGE, "buffer behind the region end");
  fb_cfg(&c, &r->reg);
  high.phys = 0xFFFFF000ull;
  c.region = &high;
  c.offset[0] = 0x0u;
  c.offset[1] = 0x2000u;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_RANGE, "buffer above 4 GiB");
  CHECK(gsfpga_fb_setup(d, NULL) == GSFPGA_E_INVAL, "setup without a configuration");
  c.region = NULL;
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_E_INVAL, "setup without a region");
  CHECK(m->writes == w0, "a rejected frame buffer setup wrote %u registers", m->writes - w0);
  CHECK(gsfpga_disp_start(d, 100u) == GSFPGA_E_STATE, "disp_start after a rejected setup");

  /* a good setup: the buffers can be in either order */
  fb_cfg(&c, &r->reg);
  c.offset[0] = 8192u;
  c.offset[1] = 0u;
  rc = gsfpga_fb_setup(d, &c);
  CHECK(rc == GSFPGA_OK, "setup with reversed buffers: %d", rc);
  CHECK(m->fb_base[0] == (uint32_t)REGION_PHYS + 8192u && m->fb_base[1] == (uint32_t)REGION_PHYS, "FB_BASE after the setup");
  fb_cfg(&c, &r->reg);
  rc = gsfpga_fb_setup(d, &c);
  CHECK(rc == GSFPGA_OK, "setup: %d", rc);
  CHECK(m->fb_base[0] == (uint32_t)REGION_PHYS && m->fb_base[1] == (uint32_t)REGION_PHYS + 8192u, "FB_BASE0 and FB_BASE1");
  CHECK(gsfpga_fb_ptr(d, 0u) == region_mem && gsfpga_fb_ptr(d, 1u) == region_mem + 8192u, "fb_ptr");
  CHECK(gsfpga_fb_ptr(d, 2u) == NULL, "fb_ptr of buffer 2");
  CHECK(gsfpga_fb_stride(d) == 256u, "fb_stride");
  rc = gsfpga_fb_phys(d, 1u, &phys);
  CHECK(rc == GSFPGA_OK && phys == REGION_PHYS + 8192u, "fb_phys");
  CHECK(gsfpga_fb_phys(d, 2u, &phys) == GSFPGA_E_INVAL, "fb_phys of buffer 2");
  rc = gsfpga_fb_front(d, &idx);
  CHECK(rc == GSFPGA_OK && idx == 1u, "front after a reset is buffer 1: %d, %u", rc, idx);
  rc = gsfpga_fb_counts(d, &fr, &dr);
  CHECK(rc == GSFPGA_OK && fr == 0u && dr == 0u, "counts");
  /* a region without a CPU map is allowed (the buffers belong to the DRM driver) */
  {
    gsfpga_region_t nm = r->reg;
    nm.virt = NULL;
    fb_cfg(&c, &nm);
    rc = gsfpga_fb_setup(d, &c);
    CHECK(rc == GSFPGA_OK && gsfpga_fb_ptr(d, 0u) == NULL, "setup without a CPU map: %d", rc);
  }
  rig_free(r);
}

static void test_display_and_frames(int with_irq) {
  rig_t *r = rig_new(41u + (uint32_t)with_irq, with_irq);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  gsfpga_fb_cfg_t c;
  unsigned front = 9;
  uint32_t fr, dr;
  uint32_t flags;
  uint64_t t0;
  int rc;
  int busy = 0;
  uint32_t vs = 0;

  fb_cfg(&c, &r->reg);
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_OK, "fb_setup");

  /* DISP_CTRL: one write for the four bits, no START */
  flags = GS_REGS_DISP_CTRL_TV | GS_REGS_DISP_CTRL_PAL | GS_REGS_DISP_CTRL_AUTO | GS_REGS_DISP_CTRL_EXT_VSYNC;
  rc = gsfpga_disp_config(d, flags);
  CHECK(rc == GSFPGA_OK && m->disp_bits == flags && gsfpga_disp_flags(d) == flags, "disp_config: %d, bits %02x", rc,
        (unsigned)m->disp_bits);
  CHECK(m->start_pulses == 0u, "disp_config gave a START pulse");
  CHECK(gsfpga_disp_config(d, GS_REGS_DISP_CTRL_START) == GSFPGA_E_INVAL, "disp_config with START");
  CHECK(gsfpga_disp_config(d, 0x20u) == GSFPGA_E_INVAL, "disp_config with an unknown bit");
  CHECK(m->disp_bits == flags && m->start_pulses == 0u, "a rejected disp_config changed the model");
  rc = gsfpga_disp_config(d, 0u);
  CHECK(rc == GSFPGA_OK && m->disp_bits == 0u && gsfpga_disp_flags(d) == 0u, "disp_config 0");
  /* a bitstream without the EXT_VSYNC bit shows at the readback */
  m->no_ext_vsync_bit = 1;
  rc = gsfpga_disp_config(d, GS_REGS_DISP_CTRL_EXT_VSYNC);
  CHECK(rc == GSFPGA_E_HW, "disp_config with a bitstream that has no EXT_VSYNC: %d", rc);
  m->no_ext_vsync_bit = 0;
  CHECK(gsfpga_disp_config(d, GS_REGS_DISP_CTRL_TV) == GSFPGA_OK, "disp_config TV");

  /* a frame with START: front 1 -> 0 -> 1 */
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_OK && front == 0u, "frame 1: %d, front %u", rc, front);
  CHECK(m->start_pulses == 1u && m->start_while_busy == 0u && m->start_without_fb == 0u, "START pulses %u, while busy %u",
        m->start_pulses, m->start_while_busy);
  CHECK(!m->irq_done && !m->irq_drop && m->bad_irq_status_writes == 0u, "FRAME_DONE is not cleared or a wrong IRQ_STATUS write");
  CHECK((m->disp_bits & GS_REGS_DISP_CTRL_TV) != 0u, "START write lost the TV bit");
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_OK && front == 1u, "frame 2: %d, front %u", rc, front);
  CHECK(m->start_while_busy == 0u, "START while the display chain was busy (the tail after FRAME_DONE)");
  rc = gsfpga_fb_counts(d, &fr, &dr);
  CHECK(rc == GSFPGA_OK && fr == 2u && dr == 0u, "counts after 2 frames: %u, %u", (unsigned)fr, (unsigned)dr);
  if (with_irq) {
    CHECK(m->irq_waits >= 1u, "the interrupt backend was not used");
    CHECK((m->irq_en & (GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_FRAME_DROP)) ==
              (GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_FRAME_DROP),
          "IRQ_ENABLE is %x", (unsigned)m->irq_en);
    CHECK(m->wait_while_off == 0u, "the library slept while the interrupt line was off");
    CHECK(m->irq_rearms >= 1u, "no rearm");
  } else {
    CHECK(m->irq_en == 0u && m->irq_waits == 0u, "the poll path changed IRQ_ENABLE");
  }

  /* a dropped frame: its own return code, the front buffer does not change */
  m->drop_next = 1;
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_E_FRAME_DROP && front == 1u, "dropped frame: %d, front %u", rc, front);
  rc = gsfpga_fb_counts(d, &fr, &dr);
  CHECK(rc == GSFPGA_OK && fr == 2u && dr == 1u, "counts after a drop: %u, %u", (unsigned)fr, (unsigned)dr);
  CHECK(!m->irq_done && !m->irq_drop, "FRAME_DROP is not cleared");
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_OK && front == 0u, "frame after a drop: %d, front %u", rc, front);

  /* a frame that takes too long: timeout, then the next start waits for the end of the old frame */
  m->frame_us = 300000u;
  {
    unsigned p0 = m->start_pulses;
    t0 = m->now;
    rc = gsfpga_frame_run(d, 1000u, &front);
    CHECK(rc == GSFPGA_E_TIMEOUT, "slow frame: %d", rc);
    CHECK(m->now - t0 >= 1000u && m->now - t0 <= 1100u, "slow frame timeout after %llu microseconds", (unsigned long long)(m->now - t0));
    CHECK(m->start_pulses == p0 + 1u, "START pulses %u", m->start_pulses - p0);
    rc = gsfpga_disp_busy(d, &busy);
    CHECK(rc == GSFPGA_OK && busy == 1, "DISP_STATUS BUSY of the slow frame");
    rc = gsfpga_frame_run(d, 1000u, &front);
    CHECK(rc == GSFPGA_E_TIMEOUT && m->start_pulses == p0 + 1u, "start while the old frame runs: %d, pulses %u", rc,
          m->start_pulses - p0);
    CHECK(gsfpga_disp_start(d, 100u) == GSFPGA_E_TIMEOUT && m->start_pulses == p0 + 1u, "disp_start while the old frame runs");
    rc = gsfpga_frame_wait(d, 1000000u); /* the old frame ends */
    CHECK(rc == GSFPGA_OK, "frame_wait for the old frame: %d", rc);
  }
  m->frame_us = 200u;
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_OK, "frame after the slow frame: %d", rc);
  /* an old result in IRQ_STATUS must not end the new wait or give the result of the old frame */
  {
    uint32_t f0 = m->frames;
    m->irq_done = 1;
    m->irq_drop = 1;
    m->frame_us = 400u;
    rc = gsfpga_frame_run(d, 100000u, &front);
    CHECK(rc == GSFPGA_OK && m->frames == f0 + 1u, "frame_run with old results: %d, new frames %u", rc, (unsigned)(m->frames - f0));
    m->frame_us = 200u;
  }
  CHECK(gsfpga_frame_wait(d, 300u) == GSFPGA_E_TIMEOUT, "frame_wait without a frame");
  CHECK(m->start_while_busy == 0u, "START while busy in the frame tests: %u", m->start_while_busy);

  /* AUTO with the internal timer: the vsync starts the frame, no START */
  {
    unsigned p0 = m->start_pulses;
    uint32_t f0 = m->frames;
    rc = gsfpga_disp_config(d, GS_REGS_DISP_CTRL_AUTO);
    CHECK(rc == GSFPGA_OK, "disp_config AUTO");
    rc = gsfpga_frame_wait(d, 40000u);
    CHECK(rc == GSFPGA_OK, "AUTO frame: %d", rc);
    CHECK(m->start_pulses == p0 && m->frames == f0 + 1u, "AUTO: START pulses %u, frames %u", m->start_pulses - p0,
          (unsigned)(m->frames - f0));
    rc = gsfpga_vsync_count(d, &vs);
    CHECK(rc == GSFPGA_OK && vs == m->vsync_count && vs >= 1u, "vsync count %u", (unsigned)vs);
    /* AUTO with the external vsync: no frame without a pulse */
    rc = gsfpga_disp_config(d, GS_REGS_DISP_CTRL_AUTO | GS_REGS_DISP_CTRL_EXT_VSYNC);
    CHECK(rc == GSFPGA_OK, "disp_config AUTO and EXT_VSYNC");
    f0 = m->frames;
    rc = gsfpga_frame_wait(d, 40000u);
    CHECK(rc == GSFPGA_E_TIMEOUT && m->frames == f0, "AUTO with EXT_VSYNC and no external vsync: %d", rc);
    m_ext_vsync(m);
    rc = gsfpga_frame_wait(d, 40000u);
    CHECK(rc == GSFPGA_OK && m->frames == f0 + 1u, "AUTO with an external vsync: %d", rc);
    rc = gsfpga_disp_config(d, 0u);
    CHECK(rc == GSFPGA_OK, "AUTO off");
  }

  /* IRQ checks */
  CHECK(gsfpga_irq_enable(d, 0x8u) == GSFPGA_E_INVAL, "irq_enable with an unknown bit");
  CHECK(gsfpga_irq_clear(d, GS_REGS_IRQ_ST_GIF_IDLE) == GSFPGA_E_INVAL, "irq_clear of a level bit");
  CHECK(gsfpga_irq_wait(d, 0u, 10u, NULL) == GSFPGA_E_INVAL, "irq_wait without a bit");
  CHECK(gsfpga_irq_wait(d, 0x10u, 10u, NULL) == GSFPGA_E_INVAL, "irq_wait with an unknown bit");
  CHECK(m->bad_irq_status_writes == 0u, "wrong writes to IRQ_STATUS");
  m->irq_done = 1;
  rc = gsfpga_irq_clear(d, GS_REGS_IRQ_ST_FRAME_DONE);
  CHECK(rc == GSFPGA_OK && !m->irq_done, "irq_clear");
  rig_free(r);
}

/* Interrupt backend rules: spurious wakes, a cause that is not wanted, GS_PENDING with CSR and IMR */
static void test_irq_backend(void) {
  rig_t *r = rig_new(51u, 1);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  gsfpga_fb_cfg_t c;
  unsigned front = 9;
  uint32_t got = 0;
  uint64_t t0;
  unsigned i;
  int rc;

  fb_cfg(&c, &r->reg);
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_OK, "fb_setup");
  /* spurious wakes: the library must check IRQ_STATUS and sleep again */
  m->spurious_left = 3u;
  rc = gsfpga_frame_run(d, 100000u, &front);
  CHECK(rc == GSFPGA_OK && front == 0u, "frame with spurious wakes: %d", rc);
  CHECK(m->spurious_left == 0u, "the spurious wakes were not used");
  CHECK(m->wait_while_off == 0u, "the library slept while the interrupt line was off");
  CHECK(m->irq_waits >= 4u, "irq_wait calls %u", m->irq_waits);
  CHECK(m->armed, "the line is off after the call");
  /* a cause that is not wanted holds the line high (GS_PENDING). The wait must end and use little CPU. */
  rc = gsfpga_priv_write(d, GSFPGA_PRIV_IMR, GS_REGS_IMR_RESET_VALUE & ~GS_REGS_IMR_VSMSK);
  CHECK(rc == GSFPGA_OK, "IMR write");
  m->csr_ev = GS_REGS_CSR_VSINT;
  {
    unsigned w0 = m->irq_waits;
    t0 = m->now;
    rc = gsfpga_frame_run(d, 100000u, &front);
    CHECK(rc == GSFPGA_OK && front == 1u, "frame with GS_PENDING high: %d, front %u", rc, front);
    CHECK(m->irq_waits - w0 < 40u, "%u irq_wait calls in %llu microseconds: the library spins", m->irq_waits - w0,
          (unsigned long long)(m->now - t0));
    CHECK(m->wait_while_off == 0u, "the library slept while the interrupt line was off");
  }
  /* wait for GS_PENDING itself: the library must not write the level bit. The caller clears the cause. */
  m->csr_ev = 0u;
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_GS_PENDING, 0u, &got);
  CHECK(rc == GSFPGA_E_TIMEOUT && got == 0u, "GS_PENDING without a cause: %d", rc);
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_GS_PENDING, 100000u, &got); /* the internal timer gives VSINT */
  CHECK(rc == GSFPGA_OK && got == GS_REGS_IRQ_ST_GS_PENDING, "GS_PENDING wait: %d, got %x", rc, (unsigned)got);
  CHECK(m->bad_irq_status_writes == 0u, "the library wrote a level bit of IRQ_STATUS");
  rc = gsfpga_csr_clear(d, GS_REGS_CSR_VSINT);
  CHECK(rc == GSFPGA_OK && (m->csr_ev & GS_REGS_CSR_VSINT) == 0u, "csr_clear VSINT");
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_GS_PENDING, 0u, &got);
  CHECK(rc == GSFPGA_E_TIMEOUT, "GS_PENDING after the clear: %d", rc);
  /* a wait for a W1C bit and a level bit together: the library clears only the W1C bit */
  m->csr_ev = GS_REGS_CSR_VSINT;
  m->irq_done = 1;
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_FRAME_DONE | GS_REGS_IRQ_ST_GS_PENDING, 0u, &got);
  CHECK(rc == GSFPGA_OK && got == (GS_REGS_IRQ_ST_FRAME_DONE | GS_REGS_IRQ_ST_GS_PENDING), "FRAME_DONE and GS_PENDING: %d, got %x",
        rc, (unsigned)got);
  CHECK(!m->irq_done, "FRAME_DONE is not cleared");
  CHECK(m->bad_irq_status_writes == 0u, "the library wrote a level bit together with a W1C bit");
  CHECK(m->csr_ev == GS_REGS_CSR_VSINT, "the library cleared a CSR event");
  rc = gsfpga_csr_clear(d, GS_REGS_CSR_VSINT);
  CHECK(rc == GSFPGA_OK, "csr_clear");
  /* GIF idle is a level: the caller enables it and the library does not write it */
  rc = gsfpga_irq_enable(d, GS_REGS_IRQ_EN_GIF_IDLE);
  CHECK(rc == GSFPGA_OK && m->irq_en == GS_REGS_IRQ_EN_GIF_IDLE, "irq_enable GIF_IDLE");
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_GIF_IDLE, 100u, &got);
  CHECK(rc == GSFPGA_OK && got == GS_REGS_IRQ_ST_GIF_IDLE, "GIF_IDLE wait: %d", rc);
  CHECK(m->bad_irq_status_writes == 0u, "the library wrote GIF_IDLE");
  rc = gsfpga_irq_enable(d, 0u);
  CHECK(rc == GSFPGA_OK, "irq_enable 0");
  /* many frames: the rearm count follows the event count */
  for (i = 0; i < 10u; i++) {
    rc = gsfpga_frame_run(d, 100000u, &front);
    CHECK(rc == GSFPGA_OK, "frame %u: %d", i, rc);
  }
  CHECK(m->wait_while_off == 0u, "the library slept while the interrupt line was off");
  CHECK(m->start_while_busy == 0u, "START while busy");
  rig_free(r);

  /* the same checks with the poll path for GS_PENDING */
  r = rig_new(52u, 0);
  m = &r->m;
  d = &r->dev;
  rc = gsfpga_priv_write(d, GSFPGA_PRIV_IMR, GS_REGS_IMR_RESET_VALUE & ~GS_REGS_IMR_VSMSK);
  CHECK(rc == GSFPGA_OK, "IMR write");
  rc = gsfpga_irq_wait(d, GS_REGS_IRQ_ST_GS_PENDING, 100000u, &got);
  CHECK(rc == GSFPGA_OK && got == GS_REGS_IRQ_ST_GS_PENDING, "poll: GS_PENDING wait: %d", rc);
  rig_free(r);
}

static void test_reset(void) {
  rig_t *r = rig_new(61u, 0);
  model_t *m = &r->m;
  gsfpga_t *d = &r->dev;
  gsfpga_fb_cfg_t c;
  size_t written = 0;
  int rc;
  uint64_t v = 0;

  m->ring_mem = region_mem;
  CHECK(gsfpga_gif_setup(d, &r->reg, 0u, 256u, 1000u) == GSFPGA_OK, "setup");
  put_qw(src_buf, 0u);
  put_qw(src_buf + GSFPGA_QW_BYTES, 1u);
  m->rate_max = 0u;
  CHECK(gsfpga_gif_write(d, src_buf, 2u, 0u, &written) == GSFPGA_OK && written == 2u, "write");
  fb_cfg(&c, &r->reg);
  CHECK(gsfpga_fb_setup(d, &c) == GSFPGA_OK, "fb_setup");
  CHECK(gsfpga_irq_enable(d, GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_GIF_IDLE | GS_REGS_IRQ_EN_FRAME_DROP) == GSFPGA_OK,
        "irq_enable");
  CHECK(gsfpga_disp_config(d, GS_REGS_DISP_CTRL_AUTO | GS_REGS_DISP_CTRL_PAL) == GSFPGA_OK, "disp_config");
  CHECK(gsfpga_priv_write(d, GSFPGA_PRIV_IMR, 0u) == GSFPGA_OK, "IMR");
  CHECK(gsfpga_priv_write(d, GSFPGA_PRIV_BGCOLOR, 0xFFu) == GSFPGA_OK, "BGCOLOR");
  m->irq_done = 1;
  m->irq_drop = 1;
  m->csr_ev = GS_REGS_CSR_EVENT_MASK;
  m->flush_done = 1;
  m->mem_error = 1;
  m->clear_done = 1;

  rc = gsfpga_reset(d, 1000u);
  CHECK(rc == GSFPGA_OK, "reset: %d", rc);
  CHECK(!m->gif_en, "reset: GIF is enabled");
  CHECK(m->irq_en == 0u, "reset: IRQ_ENABLE %x", (unsigned)m->irq_en);
  CHECK(m->disp_bits == 0u, "reset: DISP_CTRL %x", (unsigned)m->disp_bits);
  CHECK(!m->irq_done && !m->irq_drop, "reset: IRQ_STATUS bits are not cleared");
  CHECK(!m->flush_done, "reset: FLUSH_DONE is not cleared");
  CHECK(!m->clear_done && m->clear_done_clears == 1u, "reset: CLEAR_DONE is not cleared");
  CHECK(m->clear_pulses == 0u && m->unpack_pulses == 0u, "reset: clear or unpack reset pulse");
  CHECK(!m->mem_error && m->mem_err_clears == 1u && m->bad_mem_status_writes == 0u,
        "reset: MEM_STATUS ERROR %d, %u clears, %u bad writes", m->mem_error, m->mem_err_clears, m->bad_mem_status_writes);
  CHECK(m->csr_ev == 0u && m->gs_resets == 1u, "reset: CSR events %x, GS resets %u", (unsigned)m->csr_ev, m->gs_resets);
  CHECK(m->w[GS_REGS_OFF_IMR / 4u] == GS_REGS_IMR_RESET_VALUE && m->w[GS_REGS_OFF_IMR / 4u + 1u] == 0u, "reset: IMR is %08x",
        (unsigned)m->w[GS_REGS_OFF_IMR / 4u]);
  CHECK(m->protocol_errors == 0u, "reset: protocol errors");
  CHECK(gsfpga_gif_write(d, src_buf, 1u, 0u, NULL) == GSFPGA_E_STATE, "reset: the writer still has a ring");
  CHECK(gsfpga_disp_start(d, 10u) == GSFPGA_E_STATE && m->start_pulses == 0u, "reset: the display can start without a setup");
  CHECK(gsfpga_fb_ptr(d, 0u) == NULL && gsfpga_disp_flags(d) == 0u, "reset: fb_ptr or flags");
  /* BGCOLOR keeps its value: reset does not clear the other registers */
  rc = gsfpga_priv_read(d, GSFPGA_PRIV_BGCOLOR, &v);
  CHECK(rc == GSFPGA_OK && v == 0xFFu, "reset: BGCOLOR %llx", (unsigned long long)v);
  /* a new setup works after the reset */
  m->rate_max = 3u;
  rc = gsfpga_gif_setup(d, &r->reg, 0u, 256u, 1000u);
  CHECK(rc == GSFPGA_OK, "setup after the reset: %d", rc);
  CHECK(m->protocol_errors == 0u, "protocol errors after the reset");
  rig_free(r);

  /* the reset reports a GIF that does not stop, but it does all other steps */
  r = rig_new(62u, 0);
  m = &r->m;
  d = &r->dev;
  m->ring_mem = region_mem;
  CHECK(gsfpga_gif_setup(d, &r->reg, 0u, 256u, 1000u) == GSFPGA_OK, "setup");
  m->idle_delay_us = 5000u;
  m->csr_ev = GS_REGS_CSR_VSINT;
  rc = gsfpga_reset(d, 100u);
  CHECK(rc == GSFPGA_E_TIMEOUT, "reset with a GIF that does not stop: %d", rc);
  CHECK(m->csr_ev == 0u && m->gs_resets == 1u, "reset with a GIF that does not stop: the other steps did not run");
  rig_free(r);
}

int main(void) {
  test_strerror();
  test_open_and_id();
  test_mmap_backends();
  test_cache_ops();
  {
    FILE *f = tmpfile();
    gsfpga_region_t reg_file;
    gsfpga_region_t reg_mem;
    char path[64];
    gsfpga_region_init(&reg_mem, region_mem, REGION_PHYS, REGION_SIZE, 0u);
    test_ring_wrap(&reg_mem, "memory without maintenance");
    /* the same ring tests on a mapped file with GSFPGA_MAP_CACHED (the writer cleans cache lines) */
    if (f != NULL && ftruncate(fileno(f), REGION_SIZE) == 0) {
      snprintf(path, sizeof path, "/proc/self/fd/%d", fileno(f));
      if (path_usable(path)) {
        int rc = gsfpga_region_map(&reg_file, path, REGION_PHYS, REGION_SIZE, GSFPGA_MAP_CACHED);
        CHECK(rc == GSFPGA_OK, "region_map of the ring file: %d", rc);
        if (rc == GSFPGA_OK) {
          test_ring_wrap(&reg_file, "mapped file, cached");
          gsfpga_region_unmap(&reg_file);
        }
      } else {
        printf("NOT RUN: ring wrap test on a mapped file (%s cannot be opened)\n", path);
      }
    } else {
      printf("NOT RUN: ring wrap test on a mapped file (no temporary file)\n");
    }
    if (f != NULL) fclose(f);
  }
  test_ring_full();
  test_ring_setup_errors();
  test_priv_regs();
  test_flush();
  test_mem_clear();
  test_gif_unpack_reset();
  test_fb_setup();
  test_display_and_frames(0);
  test_display_and_frames(1);
  test_irq_backend();
  test_reset();
  printf("%u checks, %u errors\n", n_checks, n_errors);
  return n_errors != 0u ? 1 : 0;
}
