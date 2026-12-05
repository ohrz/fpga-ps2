/*
 * Title   : Replay of a GS dump on the FPGA GS (library part of gsfpga_play)
 * File    : gsfpga_play.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * Implementation of gsfpga_play.h. The file has four parts: the reader of the dump file, the
 * walker of the GIF tags (statistics and the check for open packets), the hardware actions
 * (all through gsfpga.h) and the command line.
 *
 * Design decisions:
 *   - One record loop serves the dry run and the replay. With no hardware (ctx->hw is 0)
 *     each action only counts. Thus a dry run and a replay give the same statistics.
 *   - GIF data goes from the file to the ring in chunks of 4096 quadwords. The memory use is
 *     fixed, also for a dump with a large IMAGE transfer. gsfpga_gif_write waits for space.
 *   - The GIF ring has no path field. The walker keeps one tag state for each path, as the
 *     CPU GS does. It only reports the case where the hardware (one tag state) gives a
 *     different result: a record starts while another path has an open packet.
 *   - A VSYNC record gives a frame only after the GIF data is done (GIF_STATUS idle). The
 *     picture then shows the GS memory of the moment of the vertical blank. The display start
 *     is a START write, not AUTO: the registers are complete when the frame starts.
 *   - Time: the engine uses the clock of the environment for its own waits (vsync, timer).
 *     The library gsfpga uses its own clock for its timeouts.
 *   - --times: each part has one start and one end in the engine (t_start, t_add). The parts do not
 *     overlap, thus the rest is the total minus the parts. Each ring write first reads the free
 *     space (gsfpga_gif_free) outside the measured time. A write with enough free space cannot
 *     wait, thus these writes give the store rate of the CPU without the waits for the GIF reader.
 */

#define _POSIX_C_SOURCE 200809L

#include "gsfpga_play.h"

#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* ------------------------------------------------------------------------- */
/* Constants                                                                 */
/* ------------------------------------------------------------------------- */

/* dump format version 1 (docs/gs-dump.md) */
#define DUMP_MAGIC           "FRGSDUMP"
#define DUMP_MAGIC_LEN       8u
#define DUMP_HEADER_BYTES    16u
#define DUMP_VERSION         1u
#define REC_HEADER_BYTES     8u
#define REC_GIF              1u
#define REC_READ             2u
#define REC_RESET            3u
#define REC_VSYNC            4u
#define REC_STATE_LOADED     5u
#define VSYNC_PAYLOAD_BYTES  64u
#define READ_PAYLOAD_BYTES   4u
#define RESET_GS             0u
#define RESET_SOFT           1u
#define RESET_GIF            2u
#define GIF_PATH_MAX         3u

/* GIF data */
#define QW_BYTES             16u
#define CHUNK_QW             4096u /* quadwords for each read of the file and each ring write */
#define GIF_NLOOP_MASK       0x7FFFu
#define GIF_EOP_BIT          15u
#define GIF_FLG_SHIFT        58u
#define GIF_NREG_SHIFT       60u
#define GIF_REG_BITS         4u
#define GIF_REG_MASK         0xFu
#define GIF_NREG_MAX         16u
#define GIF_NLOOP_MAX        0x7FFFu
#define GIF_FLG_PACKED       0u
#define GIF_FLG_REGLIST      1u
#define GIF_REG_AD           0xEu /* PACKED descriptor A+D */
#define GS_REG_TRXDIR        0x53u
#define GS_REG_BITBLTBUF     0x50u
#define GS_REG_TRXPOS        0x51u
#define GS_REG_TRXREG        0x52u

/* The GS memory clear: one IMAGE transfer of 1024 x 1024 pixels PSMCT32 (4 MiB, DBW 16, DBP 0). */
#define CLEAR_WIDTH          1024u
#define CLEAR_HEIGHT         1024u
#define CLEAR_DBW            16u
#define CLEAR_DBW_SHIFT      48u
#define CLEAR_RRH_SHIFT      32u
#define CLEAR_QW             ((uint64_t)CLEAR_WIDTH * CLEAR_HEIGHT * 4u / QW_BYTES)
#define GIF_PRIM_BIT_EOP     (1ull << GIF_EOP_BIT)
#define GIF_FLG_IMAGE        2ull

/* VSYNC record: SetGsCrt modes with the TV timing (gs_pcrtc i_tv) */
#define CRT_MODE_NONE        0u
#define CRT_MODE_NTSC        2u
#define CRT_MODE_PAL         3u

/* time */
#define USEC_PER_SEC         1000000u
#define NSEC_PER_USEC        1000u
#define NSEC_PER_SEC         1000000000ull
#define NSEC_PER_MSEC        1000000.0
#define BYTES_PER_MIB        1048576.0
#define USEC_PER_MSEC        1000u
#define FRAME_NS_NTSC        16683333ull /* 1001 / 60000 s */
#define FRAME_NS_PAL         20000000ull
#define VSYNC_POLL_US        50u
#define TIMEOUT_MS_MAX       4294967u    /* the largest millisecond value that fits in 32-bit microseconds */

/* GIF idle wait after an error: a short time, the hardware may be stuck */
#define STOP_TIMEOUT_US      200000u

#define U(x) ((unsigned long long)(x))

/* ------------------------------------------------------------------------- */
/* Stop request                                                              */
/* ------------------------------------------------------------------------- */

static volatile sig_atomic_t g_stop_request;

void gsplay_request_stop(void) { g_stop_request = 1; }

void gsplay_clear_stop(void) { g_stop_request = 0; }

/* ------------------------------------------------------------------------- */
/* Little endian values                                                      */
/* ------------------------------------------------------------------------- */

static uint32_t get_le32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t get_le64(const uint8_t *p) { return (uint64_t)get_le32(p) | ((uint64_t)get_le32(p + 4) << 32); }

static void put_le64(uint8_t *p, uint64_t v) {
  unsigned i;
  for (i = 0; i < 8u; i++) p[i] = (uint8_t)(v >> (8u * i));
}

/* ------------------------------------------------------------------------- */
/* Reader of the dump file                                                   */
/* ------------------------------------------------------------------------- */

typedef struct reader {
  FILE *fp;
  uint64_t size; /* size of the file */
  uint64_t pos;  /* position of the next byte that the reader gives */
  uint64_t left; /* bytes of the payload of the current record that are not read */
  int truncated;
} reader_t;

typedef struct rec {
  uint8_t type;
  uint8_t arg;
  uint32_t len;
} rec_t;

static void reader_close(reader_t *r) {
  if (r->fp != NULL) fclose(r->fp);
  r->fp = NULL;
}

/* Open the file and check the header. The text of an error goes to err. */
static int reader_open(reader_t *r, const char *path, gsplay_stats_t *st, char *err, size_t errlen) {
  uint8_t h[DUMP_HEADER_BYTES];
  long long end;
  memset(r, 0, sizeof *r);
  r->fp = fopen(path, "rb");
  if (r->fp == NULL) {
    snprintf(err, errlen, "cannot open %s: %s", path, strerror(errno));
    return -1;
  }
  if (fseeko(r->fp, 0, SEEK_END) != 0 || (end = (long long)ftello(r->fp)) < 0 || fseeko(r->fp, 0, SEEK_SET) != 0) {
    snprintf(err, errlen, "%s is not a regular file", path);
    reader_close(r);
    return -1;
  }
  r->size = (uint64_t)end;
  st->file_bytes = r->size;
  if (fread(h, 1, sizeof h, r->fp) != sizeof h || memcmp(h, DUMP_MAGIC, DUMP_MAGIC_LEN) != 0) {
    snprintf(err, errlen, "%s is not a GS dump", path);
    reader_close(r);
    return -1;
  }
  st->version = get_le32(h + DUMP_MAGIC_LEN);
  st->flags = get_le32(h + DUMP_MAGIC_LEN + 4u);
  if (st->version != DUMP_VERSION) {
    snprintf(err, errlen, "%s: version %u, this program reads version %u", path, (unsigned)st->version, DUMP_VERSION);
    reader_close(r);
    return -1;
  }
  r->pos = DUMP_HEADER_BYTES;
  return 0;
}

/* Skip the payload bytes that the caller did not read. */
static int reader_skip_rest(reader_t *r) {
  if (r->left == 0u) return 0;
  if (r->left > (uint64_t)LONG_MAX || fseeko(r->fp, (off_t)r->left, SEEK_CUR) != 0) return -1;
  r->pos += r->left;
  r->left = 0u;
  return 0;
}

/*
 * Give the next record. Return 1 for a record, 0 for the end (r->truncated tells if the file
 * ends inside a record), -1 for a bad record or a read error (err has the text).
 * The rules are the rules of the reader in the fork (runtime/src/gs/dump.cpp).
 */
static int reader_next(reader_t *r, rec_t *rec, char *err, size_t errlen) {
  uint8_t h[REC_HEADER_BYTES];
  size_t got;
  uint32_t len;
  int size_ok;
  if (reader_skip_rest(r) != 0) {
    snprintf(err, errlen, "read error");
    return -1;
  }
  got = fread(h, 1, sizeof h, r->fp);
  if (got == 0u) {
    if (ferror(r->fp)) {
      snprintf(err, errlen, "read error");
      return -1;
    }
    return 0;
  }
  if (got != sizeof h) {
    r->truncated = 1;
    return 0;
  }
  r->pos += sizeof h;
  len = get_le32(h + 4);
  if ((uint64_t)len > r->size - (r->pos < r->size ? r->pos : r->size)) { /* a length past the end of the file */
    r->truncated = 1;
    r->pos -= sizeof h;
    return 0;
  }
  rec->type = h[0];
  rec->arg = h[1];
  rec->len = len;
  switch (rec->type) {
  case REC_GIF:          size_ok = (len % QW_BYTES) == 0u && rec->arg >= 1u && rec->arg <= GIF_PATH_MAX; break;
  case REC_READ:         size_ok = len == READ_PAYLOAD_BYTES; break;
  case REC_RESET:        size_ok = len == 0u && rec->arg <= RESET_GIF; break;
  case REC_VSYNC:        size_ok = len == VSYNC_PAYLOAD_BYTES; break;
  case REC_STATE_LOADED: size_ok = len == 0u; break;
  default:               size_ok = 1; break; /* a later record type: the reader steps over it */
  }
  if (!size_ok) {
    snprintf(err, errlen, "bad record (type %u, argument %u, %u bytes)", (unsigned)rec->type, (unsigned)rec->arg,
             (unsigned)len);
    return -1;
  }
  r->left = len;
  return 1;
}

/* Read n bytes of the payload of the current record. */
static int reader_read(reader_t *r, void *buf, size_t n) {
  if (n > r->left) return -1;
  if (n != 0u && fread(buf, 1, n, r->fp) != n) return -1;
  r->left -= n;
  r->pos += n;
  return 0;
}

/* ------------------------------------------------------------------------- */
/* Engine state                                                              */
/* ------------------------------------------------------------------------- */

/* The tag state of one GIF path (the same rules as gif.cpp of the fork) */
typedef struct gif_path {
  int active;
  uint32_t flg, nreg, nloop, loop, reg;
  uint64_t regs;
} gif_path_t;

typedef struct ctx {
  const gsplay_opts_t *o;
  const gsplay_env_t *env;
  FILE *out;
  FILE *err;
  gsplay_stats_t st;
  reader_t rd;
  int hw;     /* 1: a replay, 0: a dry run */
  uint64_t rec_no;
  gif_path_t path[GIF_PATH_MAX + 1u];
  /* hardware */
  gsfpga_t dev;
  int dev_open;
  int gif_up;
  int fb_up;
  gsfpga_region_t ring_own, fb_own;
  const gsfpga_region_t *ring;
  const gsfpga_region_t *fb;
  int ring_mapped, fb_mapped;
  uint32_t disp_flags;
  int disp_flags_valid;
  uint32_t gif_timeout_us, idle_timeout_us, frame_timeout_us, vsync_timeout_us;
  /* times (--times): the time of the last interval end and the parts at that time */
  uint64_t t_run0;
  uint64_t t_mark;
  uint64_t mark_ring, mark_idle, mark_frame, mark_pace;
  gsfpga_perf_t perf0;  /* performance counters after the setup (--times) */
  int perf0_ok;
  /* pace */
  uint32_t vs_base;
  int vs_base_valid;
  uint64_t timer_next_ns;
  int timer_valid;
  /* warnings that the engine prints one time */
  int warned_read, warned_gif_reset, warned_interleave, warned_drop, warned_unknown;
  uint8_t chunk[(size_t)CHUNK_QW * QW_BYTES];
} ctx_t;

static void say(ctx_t *c, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  fprintf(c->err, "gsfpga_play: ");
  vfprintf(c->err, fmt, ap);
  fprintf(c->err, "\n");
  va_end(ap);
}

static uint64_t clock_now_us(ctx_t *c) {
  struct timespec ts;
  if (c->env->now_us != NULL) return c->env->now_us(c->env->clock_ctx);
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0u;
  return (uint64_t)ts.tv_sec * USEC_PER_SEC + (uint64_t)ts.tv_nsec / NSEC_PER_USEC;
}

static void clock_sleep_us(ctx_t *c, uint32_t us) {
  struct timespec ts;
  if (c->env->sleep_us != NULL) {
    c->env->sleep_us(c->env->clock_ctx, us);
    return;
  }
  ts.tv_sec = (time_t)(us / USEC_PER_SEC);
  ts.tv_nsec = (long)(us % USEC_PER_SEC) * (long)NSEC_PER_USEC;
  while (nanosleep(&ts, &ts) != 0 && errno == EINTR) {
  }
}

/* ------------------------------------------------------------------------- */
/* Times (--times)                                                           */
/* ------------------------------------------------------------------------- */

/* The clock of the times in nanoseconds. A clock of the environment has microseconds. */
static uint64_t clock_now_ns(ctx_t *c) {
  struct timespec ts;
  if (c->env->now_us != NULL) return c->env->now_us(c->env->clock_ctx) * NSEC_PER_USEC;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0u;
  return (uint64_t)ts.tv_sec * NSEC_PER_SEC + (uint64_t)ts.tv_nsec;
}

/* The start of a part. Without --times no clock is read. */
static uint64_t t_start(ctx_t *c) { return c->o->times ? clock_now_ns(c) : 0u; }

/* The end of a part: add the time since t0 to *sum and give it. */
static uint64_t t_add(ctx_t *c, uint64_t t0, uint64_t *sum) {
  uint64_t t, d;
  if (!c->o->times) return 0u;
  t = clock_now_ns(c);
  d = t >= t0 ? t - t0 : 0u;
  *sum += d;
  return d;
}

/* The end of a VSYNC record: the end of an interval. Keep the slowest interval and its parts. */
static void t_vsync_mark(ctx_t *c) {
  gsplay_times_t *t = &c->st.times;
  uint64_t now, d;
  if (!c->o->times) return;
  now = clock_now_ns(c);
  d = now >= c->t_mark ? now - c->t_mark : 0u;
  t->vsyncs++;
  t->vsync_ns += d;
  if (t->vsyncs == 1u || d > t->slow_ns) {
    t->slow_ns = d;
    t->slow_vsync = c->st.vsync_records;
    t->slow_ring_ns = t->ring_ns - c->mark_ring;
    t->slow_idle_ns = t->idle_ns - c->mark_idle;
    t->slow_frame_ns = t->frame_ns - c->mark_frame;
    t->slow_pace_ns = t->pace_ns - c->mark_pace;
  }
  c->t_mark = now;
  c->mark_ring = t->ring_ns;
  c->mark_idle = t->idle_ns;
  c->mark_frame = t->frame_ns;
  c->mark_pace = t->pace_ns;
}

/* The start of the intervals (after the setup). */
static void t_vsync_begin(ctx_t *c) {
  gsplay_times_t *t = &c->st.times;
  if (!c->o->times) return;
  c->t_mark = clock_now_ns(c);
  c->mark_ring = t->ring_ns;
  c->mark_idle = t->idle_ns;
  c->mark_frame = t->frame_ns;
  c->mark_pace = t->pace_ns;
}

/* The end of the run: the total and the rest. */
static void t_finish(ctx_t *c) {
  gsplay_times_t *t = &c->st.times;
  uint64_t parts;
  if (!c->o->times) return;
  t->total_ns = 0u;
  t_add(c, c->t_run0, &t->total_ns);
  parts = t->setup_ns + t->ring_ns + t->idle_ns + t->frame_ns + t->pace_ns;
  t->rest_ns = t->total_ns >= parts ? t->total_ns - parts : 0u; /* the parts do not overlap: never below 0 */
  t->valid = 1;
}

/* Print an error of the library and give the exit code for a hardware error. */
static int hw_error(ctx_t *c, const char *what, int code) {
  if (code == GSFPGA_E_OPEN)
    say(c, "%s: %s (%s)", what, gsfpga_strerror(code), strerror(errno));
  else
    say(c, "%s: %s (%d)", what, gsfpga_strerror(code), code);
  return GSPLAY_EXIT_HW;
}

/*
 * An event that the hardware cannot do. Print a warning one time. With --strict the result is the
 * exit code that stops the replay, else 0. The caller counts the event.
 */
static int unsupported(ctx_t *c, int *warned, const char *text) {
  if (!*warned || c->o->strict) {
    *warned = 1;
    say(c, "%s: %s (record %llu)%s", c->o->strict ? "error" : "warning", text, U(c->rec_no),
        c->o->strict ? "" : ". The replay goes on, use --strict to stop");
  }
  return c->o->strict ? GSPLAY_EXIT_UNSUPPORTED : 0;
}

/* ------------------------------------------------------------------------- */
/* Walker of the GIF tags                                                    */
/* ------------------------------------------------------------------------- */

static int any_path_open(const ctx_t *c, unsigned except) {
  unsigned p;
  for (p = 1u; p <= GIF_PATH_MAX; p++)
    if (p != except && c->path[p].active) return 1;
  return 0;
}

/* Step the tag state of one path over nqw quadwords. */
static void walk_feed(ctx_t *c, unsigned path, const uint8_t *data, size_t nqw) {
  gif_path_t *p = &c->path[path];
  gsplay_stats_t *st = &c->st;
  size_t i = 0;
  while (i < nqw) {
    const uint8_t *q = data + i * QW_BYTES;
    if (!p->active) { /* a GIF tag */
      uint64_t lo = get_le64(q);
      p->nloop = (uint32_t)(lo & GIF_NLOOP_MASK);
      p->flg = (uint32_t)((lo >> GIF_FLG_SHIFT) & 3u);
      p->nreg = (uint32_t)((lo >> GIF_NREG_SHIFT) & GIF_REG_MASK);
      if (p->nreg == 0u) p->nreg = GIF_NREG_MAX;
      p->regs = get_le64(q + 8);
      p->loop = 0u;
      p->reg = 0u;
      if (p->flg == GIF_FLG_PACKED)
        st->tags_packed++;
      else if (p->flg == GIF_FLG_REGLIST)
        st->tags_reglist++;
      else
        st->tags_image++;
      p->active = p->nloop != 0u;
      i++;
      continue;
    }
    if (p->flg == GIF_FLG_PACKED) {
      uint32_t desc = (uint32_t)(p->regs >> (p->reg * GIF_REG_BITS)) & GIF_REG_MASK;
      if (desc == GIF_REG_AD && (get_le64(q + 8) & 0xFFu) == GS_REG_TRXDIR && (get_le64(q) & 3u) == 1u) st->trxdir_read++;
      if (++p->reg >= p->nreg) {
        p->reg = 0u;
        if (++p->loop >= p->nloop) p->active = 0;
      }
      i++;
    } else if (p->flg == GIF_FLG_REGLIST) { /* two register values in each quadword */
      unsigned half;
      for (half = 0u; half < 2u && p->active; half++) {
        if (++p->reg >= p->nreg) {
          p->reg = 0u;
          if (++p->loop >= p->nloop) p->active = 0;
        }
      }
      i++;
    } else { /* IMAGE: the rest of the packet or the rest of the chunk */
      size_t run = nqw - i;
      if (run > (size_t)(p->nloop - p->loop)) run = (size_t)(p->nloop - p->loop);
      st->image_qw += run;
      p->loop += (uint32_t)run;
      if (p->loop >= p->nloop) p->active = 0;
      i += run;
    }
  }
}

/* ------------------------------------------------------------------------- */
/* Hardware actions                                                          */
/* ------------------------------------------------------------------------- */

/* Wait until the GIF data is done. */
static int hw_drain(ctx_t *c) {
  uint64_t t0 = t_start(c);
  int r = gsfpga_gif_wait_idle(&c->dev, c->idle_timeout_us);
  t_add(c, t0, &c->st.times.idle_ns);
  c->st.times.idle_waits += c->o->times ? 1u : 0u;
  if (r == GSFPGA_OK) return GSPLAY_EXIT_OK;
  if (r == GSFPGA_E_TIMEOUT)
    say(c, "the GIF data is not done after %u ms (is the drawing core connected?)",
        (unsigned)(c->idle_timeout_us / USEC_PER_MSEC));
  return hw_error(c, "wait for GIF idle", r);
}

/* Write quadwords into the ring. */
static int hw_send(ctx_t *c, const void *qw, size_t nqw) {
  gsplay_times_t *t = &c->st.times;
  size_t written = 0u;
  uint32_t free_qw = 0u;
  int no_wait = 0;
  uint64_t t0, d;
  int r;
  if (c->o->times) /* outside the measured time: the read goes to the rest */
    no_wait = gsfpga_gif_free(&c->dev, &free_qw) == GSFPGA_OK && (size_t)free_qw >= nqw;
  t0 = t_start(c);
  r = gsfpga_gif_write(&c->dev, qw, nqw, c->gif_timeout_us, &written);
  d = t_add(c, t0, &t->ring_ns);
  if (c->o->times) {
    t->ring_calls++;
    t->ring_bytes += (uint64_t)written * QW_BYTES;
    if (no_wait) {
      t->ring_free_ns += d;
      t->ring_free_calls++;
      t->ring_free_bytes += (uint64_t)written * QW_BYTES;
    } else {
      t->ring_wait_ns += d;
      t->ring_wait_calls++;
      t->ring_wait_bytes += (uint64_t)written * QW_BYTES;
    }
  }
  c->st.ring_qw += written;
  if (r == GSFPGA_OK) return GSPLAY_EXIT_OK;
  if (r == GSFPGA_E_TIMEOUT)
    say(c, "the GIF ring has no space for %u ms (%zu of %zu quadwords written). The GIF reader or the core is stuck",
        (unsigned)(c->gif_timeout_us / USEC_PER_MSEC), written, nqw);
  return hw_error(c, "write into the GIF ring", r);
}

/*
 * Write zero into the GS memory with a GIF IMAGE transfer: BITBLTBUF (DBP 0, DBW 16, PSMCT32),
 * TRXPOS 0, TRXREG 1024 x 1024, TRXDIR 0, then 262144 quadwords of zero in IMAGE packets.
 * A packet has at most 32767 quadwords. The IMAGE data continues over the packets.
 */
static int hw_clear_gs_mem(ctx_t *c) {
  uint8_t head[5u * QW_BYTES];
  uint8_t tag[QW_BYTES];
  uint64_t left = CLEAR_QW;
  int rc;
  /* PACKED tag: NLOOP 4, EOP, NREG 1, REGS = A+D */
  put_le64(head, 4u | GIF_PRIM_BIT_EOP | (1ull << GIF_NREG_SHIFT));
  put_le64(head + 8, GIF_REG_AD);
  put_le64(head + 16, (uint64_t)CLEAR_DBW << CLEAR_DBW_SHIFT);
  put_le64(head + 24, GS_REG_BITBLTBUF);
  put_le64(head + 32, 0u);
  put_le64(head + 40, GS_REG_TRXPOS);
  put_le64(head + 48, CLEAR_WIDTH | ((uint64_t)CLEAR_HEIGHT << CLEAR_RRH_SHIFT));
  put_le64(head + 56, GS_REG_TRXREG);
  put_le64(head + 64, 0u); /* TRXDIR: XDIR 0, host to local */
  put_le64(head + 72, GS_REG_TRXDIR);
  rc = hw_send(c, head, sizeof head / QW_BYTES);
  if (rc != GSPLAY_EXIT_OK) return rc;
  memset(c->chunk, 0, sizeof c->chunk);
  while (left != 0u) {
    uint64_t n = left < GIF_NLOOP_MAX ? left : GIF_NLOOP_MAX;
    uint64_t sent = 0u;
    put_le64(tag, n | GIF_PRIM_BIT_EOP | (GIF_FLG_IMAGE << GIF_FLG_SHIFT));
    put_le64(tag + 8, 0u);
    rc = hw_send(c, tag, 1u);
    if (rc != GSPLAY_EXIT_OK) return rc;
    while (sent < n) {
      uint64_t k = n - sent < CHUNK_QW ? n - sent : CHUNK_QW;
      rc = hw_send(c, c->chunk, (size_t)k);
      if (rc != GSPLAY_EXIT_OK) return rc;
      sent += k;
      if (g_stop_request) return GSPLAY_EXIT_INTR;
    }
    left -= n;
  }
  c->st.gs_mem_clears++;
  return hw_drain(c);
}

/* Wait for the next change of VSYNC_COUNT. */
static int hw_wait_vsync(ctx_t *c) {
  uint32_t cnt = 0u;
  uint64_t deadline;
  int r;
  if (!c->vs_base_valid) {
    r = gsfpga_vsync_count(&c->dev, &cnt);
    if (r != GSFPGA_OK) return hw_error(c, "read VSYNC_COUNT", r);
    c->vs_base = cnt;
    c->vs_base_valid = 1;
  }
  deadline = clock_now_us(c) + c->vsync_timeout_us;
  for (;;) {
    r = gsfpga_vsync_count(&c->dev, &cnt);
    if (r != GSFPGA_OK) return hw_error(c, "read VSYNC_COUNT", r);
    if (cnt != c->vs_base) {
      uint32_t d = cnt - c->vs_base;
      if (d > 1u) c->st.vsync_missed += d - 1u;
      c->vs_base = cnt;
      c->st.vsync_waits++;
      return GSPLAY_EXIT_OK;
    }
    if (clock_now_us(c) >= deadline) {
      say(c, "no vsync for %u ms: VSYNC_COUNT does not change. The bitstream needs gs_vtimer (VT_ENABLE) or a vsync input."
             " Use --pace timer or --pace none",
          (unsigned)(c->vsync_timeout_us / USEC_PER_MSEC));
      return GSPLAY_EXIT_HW;
    }
    if (g_stop_request) return GSPLAY_EXIT_INTR;
    clock_sleep_us(c, VSYNC_POLL_US);
  }
}

/* Wait for the time of one frame. The deadlines are exact multiples of the frame time. */
static void hw_wait_timer(ctx_t *c, int pal) {
  uint64_t period = pal ? FRAME_NS_PAL : FRAME_NS_NTSC;
  uint64_t now_ns = clock_now_us(c) * NSEC_PER_USEC;
  if (!c->timer_valid) {
    c->timer_next_ns = now_ns;
    c->timer_valid = 1;
  }
  c->timer_next_ns += period;
  if (now_ns < c->timer_next_ns) {
    clock_sleep_us(c, (uint32_t)((c->timer_next_ns - now_ns + NSEC_PER_USEC - 1u) / NSEC_PER_USEC));
  } else if (now_ns - c->timer_next_ns > period) { /* more than one frame late: start the timer again */
    c->st.timer_late++;
    c->timer_next_ns = now_ns;
  }
}

/* Start one frame and wait for it. */
static int hw_run_frame(ctx_t *c) {
  unsigned front = 0u;
  int busy = 1;
  int r;
  uint64_t t0;
  c->st.frames_started++;
  t0 = t_start(c);
  r = gsfpga_frame_run(&c->dev, c->frame_timeout_us, &front);
  t_add(c, t0, &c->st.times.frame_ns);
  c->st.times.frame_runs += c->o->times ? 1u : 0u;
  if (r == GSFPGA_OK) {
    c->st.frames_done++;
    if (c->env->frame_done != NULL) c->env->frame_done(c->env->display_ctx, front);
    return GSPLAY_EXIT_OK;
  }
  if (r == GSFPGA_E_FRAME_DROP) {
    c->st.frames_dropped++;
    if (!c->warned_drop) {
      c->warned_drop = 1;
      say(c, "warning: the display chain dropped a frame (record %llu)", U(c->rec_no));
    }
    return GSPLAY_EXIT_OK;
  }
  if (r == GSFPGA_E_TIMEOUT) {
    /* No result and no busy: gs_pcrtc found no picture (for example a width of 0). Busy still 1: the chain hangs. */
    if (gsfpga_disp_busy(&c->dev, &busy) == GSFPGA_OK && !busy) {
      c->st.frames_no_picture++;
      return GSPLAY_EXIT_OK;
    }
    say(c, "the display chain does not finish a frame in %u ms", (unsigned)(c->frame_timeout_us / USEC_PER_MSEC));
  }
  return hw_error(c, "run a frame", r);
}

/* Write a 64-bit privileged register and give the exit code. */
static int hw_priv(ctx_t *c, gsfpga_priv_reg_t reg, uint64_t value, const char *name) {
  int r = gsfpga_priv_write(&c->dev, reg, value);
  return r == GSFPGA_OK ? GSPLAY_EXIT_OK : hw_error(c, name, r);
}

/* ------------------------------------------------------------------------- */
/* Records                                                                   */
/* ------------------------------------------------------------------------- */

static int rec_gif(ctx_t *c, unsigned path, uint32_t len) {
  uint64_t left = len / QW_BYTES;
  gsplay_stats_t *st = &c->st;
  st->gif_records[path]++;
  st->gif_qw[path] += left;
  if (left != 0u && any_path_open(c, path)) {
    int rc = unsupported(c, &c->warned_interleave,
                         "a GIF record starts while another path has an open packet (the ring has no path field)");
    st->interleaved_records++;
    if (rc != GSPLAY_EXIT_OK) return rc;
  }
  while (left != 0u) {
    size_t n = left < CHUNK_QW ? (size_t)left : (size_t)CHUNK_QW;
    int rc;
    if (g_stop_request) return GSPLAY_EXIT_INTR;
    if (reader_read(&c->rd, c->chunk, n * QW_BYTES) != 0) {
      say(c, "read error in the GIF data of record %llu", U(c->rec_no));
      return GSPLAY_EXIT_DUMP;
    }
    walk_feed(c, path, c->chunk, n);
    if (c->hw) {
      rc = hw_send(c, c->chunk, n);
      if (rc != GSPLAY_EXIT_OK) return rc;
    }
    left -= n;
  }
  return GSPLAY_EXIT_OK;
}

static int rec_read(ctx_t *c) {
  uint8_t b[READ_PAYLOAD_BYTES];
  gsplay_stats_t *st = &c->st;
  if (reader_read(&c->rd, b, sizeof b) != 0) return GSPLAY_EXIT_DUMP;
  st->read_records++;
  st->read_qw += get_le32(b);
  return unsupported(c, &c->warned_read,
                     "READ record (TRXDIR 1): the FPGA has no read path from the GS memory to the host");
}

static int rec_reset(ctx_t *c, unsigned kind) {
  gsplay_stats_t *st = &c->st;
  int rc = GSPLAY_EXIT_OK;
  st->resets[kind]++;
  if (kind == RESET_GIF) { /* the paths forget the packet in progress */
    if (any_path_open(c, 0u)) {
      st->gif_reset_open++;
      rc = unsupported(c, &c->warned_gif_reset, "GIF reset while a packet is open: the FPGA has no GIF reset");
    } else {
      st->gif_reset_noop++;
    }
    memset(c->path, 0, sizeof c->path);
    return rc;
  }
  if (!c->hw) return GSPLAY_EXIT_OK;
  /* The reset must act after all earlier GIF data. */
  rc = hw_drain(c);
  if (rc != GSPLAY_EXIT_OK) return rc;
  if (kind == RESET_GS && c->o->clear_gs_mem) {
    rc = hw_clear_gs_mem(c);
    if (rc != GSPLAY_EXIT_OK) return rc;
  }
  rc = gsfpga_gs_reset(&c->dev);
  if (rc != GSFPGA_OK) return hw_error(c, "write CSR RESET", rc);
  st->gs_resets++;
  return GSPLAY_EXIT_OK;
}

/* One line for a VSYNC record (--verbose) */
static void vsync_line(const ctx_t *c, uint64_t frame, uint64_t pmode, uint64_t smode2, int tv, uint32_t pal, const char *result) {
  fprintf(c->out, "vsync %llu: frame %llu pmode %016llx smode2 %016llx tv %d pal %u frame result %s\n", U(c->st.vsync_records), U(frame),
          U(pmode), U(smode2), tv, (unsigned)(pal != 0u), result);
}

static int rec_vsync(ctx_t *c) {
  uint8_t b[VSYNC_PAYLOAD_BYTES];
  gsplay_stats_t *st = &c->st;
  uint64_t frame, pmode, smode2, dispfb1, dispfb2, display1, display2;
  uint32_t crt, pal;
  uint32_t flags;
  int tv;
  int no_circuit;
  const char *result = "none";
  int rc;
  if (reader_read(&c->rd, b, sizeof b) != 0) return GSPLAY_EXIT_DUMP;
  frame = get_le64(b);
  pmode = get_le64(b + 8);
  smode2 = get_le64(b + 16);
  dispfb1 = get_le64(b + 24);
  dispfb2 = get_le64(b + 32);
  display1 = get_le64(b + 40);
  display2 = get_le64(b + 48);
  crt = get_le32(b + 56);
  pal = get_le32(b + 60);
  tv = crt == CRT_MODE_NONE || crt == CRT_MODE_NTSC || crt == CRT_MODE_PAL;
  no_circuit = (pmode & 3u) == 0u; /* PMODE EN1 and EN2: gs_pcrtc gives no picture */
  if (st->vsync_records == 0u) st->first_frame = frame;
  st->last_frame = frame;
  st->vsync_records++;
  if (tv) st->vsync_tv++;
  if (pal != 0u) st->vsync_pal++;
  if (no_circuit) st->vsync_no_circuit++;
  if (!c->hw) {
    if (c->o->verbose) vsync_line(c, frame, pmode, smode2, tv, pal, "dry run");
    return GSPLAY_EXIT_OK;
  }

  if (c->env->vsync_wait != NULL || c->o->pace != GSPLAY_PACE_NONE) {
    uint64_t t0 = t_start(c);
    rc = GSPLAY_EXIT_OK;
    if (c->env->vsync_wait != NULL) {
      if (c->env->vsync_wait(c->env->display_ctx) != 0) {
        say(c, "the display wait failed (record %llu)", U(c->rec_no));
        rc = GSPLAY_EXIT_HW;
      } else {
        c->st.vsync_waits++;
      }
    } else if (c->o->pace == GSPLAY_PACE_VSYNC) {
      rc = hw_wait_vsync(c);
    } else {
      hw_wait_timer(c, pal != 0u);
    }
    t_add(c, t0, &c->st.times.pace_ns);
    c->st.times.pace_waits += c->o->times ? 1u : 0u;
    if (rc != GSPLAY_EXIT_OK) return rc;
  }
  rc = hw_drain(c); /* the picture shows the GS memory after all earlier GIF data */
  if (rc != GSPLAY_EXIT_OK) return rc;
  rc = hw_priv(c, GSFPGA_PRIV_PMODE, pmode, "write PMODE");
  if (rc == GSPLAY_EXIT_OK) rc = hw_priv(c, GSFPGA_PRIV_SMODE2, smode2, "write SMODE2");
  if (rc == GSPLAY_EXIT_OK) rc = hw_priv(c, GSFPGA_PRIV_DISPFB1, dispfb1, "write DISPFB1");
  if (rc == GSPLAY_EXIT_OK) rc = hw_priv(c, GSFPGA_PRIV_DISPFB2, dispfb2, "write DISPFB2");
  if (rc == GSPLAY_EXIT_OK) rc = hw_priv(c, GSFPGA_PRIV_DISPLAY1, display1, "write DISPLAY1");
  if (rc == GSPLAY_EXIT_OK) rc = hw_priv(c, GSFPGA_PRIV_DISPLAY2, display2, "write DISPLAY2");
  if (rc != GSPLAY_EXIT_OK) return rc;
  flags = (tv ? GS_REGS_DISP_CTRL_TV : 0u) | (pal != 0u ? GS_REGS_DISP_CTRL_PAL : 0u) |
          (c->o->ext_vsync ? GS_REGS_DISP_CTRL_EXT_VSYNC : 0u);
  if (!c->disp_flags_valid || flags != c->disp_flags) {
    int r = gsfpga_disp_config(&c->dev, flags);
    if (r != GSFPGA_OK) return hw_error(c, "write DISP_CTRL", r);
    c->disp_flags = flags;
    c->disp_flags_valid = 1;
  }
  if (c->fb_up) {
    if (no_circuit) {
      st->frames_skipped++;
      result = "skipped";
    } else {
      uint64_t done = st->frames_done, drop = st->frames_dropped, nop = st->frames_no_picture;
      rc = hw_run_frame(c);
      if (rc != GSPLAY_EXIT_OK) return rc;
      result = st->frames_done != done ? "done" : st->frames_dropped != drop ? "drop" : st->frames_no_picture != nop ? "no picture" : "?";
    }
  }
  if (c->o->verbose) vsync_line(c, frame, pmode, smode2, tv, pal, result);
  return GSPLAY_EXIT_OK;
}

/* The record loop. Returns an exit code. */
static int play(ctx_t *c) {
  char err[160];
  rec_t rec;
  for (;;) {
    int r;
    int rc = GSPLAY_EXIT_OK;
    if (g_stop_request) return GSPLAY_EXIT_INTR;
    if (c->o->frames != 0u && c->st.vsync_records >= c->o->frames) return GSPLAY_EXIT_OK;
    r = reader_next(&c->rd, &rec, err, sizeof err);
    if (r < 0) {
      say(c, "%s (record %llu)", err, U(c->rec_no + 1u));
      return GSPLAY_EXIT_DUMP;
    }
    if (r == 0) {
      if (c->rd.truncated) {
        c->st.truncated = 1;
        say(c, "warning: the file ends inside a record. The records before it are used");
      }
      return GSPLAY_EXIT_OK;
    }
    c->rec_no++;
    c->st.records++;
    switch (rec.type) {
    case REC_GIF:          rc = rec_gif(c, rec.arg, rec.len); break;
    case REC_READ:         rc = rec_read(c); break;
    case REC_RESET:        rc = rec_reset(c, rec.arg); break;
    case REC_VSYNC:
      rc = rec_vsync(c);
      if (rc == GSPLAY_EXIT_OK) t_vsync_mark(c);
      break;
    case REC_STATE_LOADED:
      c->st.state_loaded_records++;
      c->st.stopped_state_loaded = 1;
      say(c, "the run loaded a saved state at record %llu. The dump has no saved state, the replay stops", U(c->rec_no));
      return GSPLAY_EXIT_UNSUPPORTED;
    default:
      c->st.unknown_records++;
      if (!c->warned_unknown) {
        c->warned_unknown = 1;
        say(c, "warning: record %llu has the unknown type %u and is skipped", U(c->rec_no), (unsigned)rec.type);
      }
      break;
    }
    if (rc != GSPLAY_EXIT_OK) return rc;
  }
}

/* ------------------------------------------------------------------------- */
/* Open and close of the hardware                                            */
/* ------------------------------------------------------------------------- */

static void zero_words(void *p, size_t bytes) {
  volatile uint64_t *q = p; /* aligned 64-bit stores: an unaligned or block store to device memory can fault */
  size_t i;
  for (i = 0u; i < bytes / sizeof *q; i++) q[i] = 0u;
}

static int hw_setup_fb(ctx_t *c) {
  const gsplay_opts_t *o = c->o;
  gsfpga_fb_cfg_t cfg;
  uint32_t stride = o->fb_stride != 0u ? o->fb_stride : o->fb_width * GSFPGA_PIXEL_BYTES;
  uint64_t buf_bytes = (uint64_t)stride * o->fb_height;
  unsigned i;
  int r;
  if (c->env->fb_region != NULL) {
    c->fb = c->env->fb_region;
  } else {
    r = gsfpga_region_map(&c->fb_own, o->fb_dev, o->fb_phys, (size_t)(2u * buf_bytes), o->cached ? GSFPGA_MAP_CACHED : 0u);
    if (r != GSFPGA_OK) return hw_error(c, "map the frame buffers", r);
    c->fb = &c->fb_own;
    c->fb_mapped = 1;
  }
  memset(&cfg, 0, sizeof cfg);
  cfg.region = c->fb;
  cfg.offset[0] = 0u;
  cfg.offset[1] = (uint32_t)buf_bytes;
  cfg.width = o->fb_width;
  cfg.height = o->fb_height;
  cfg.stride_bytes = stride;
  r = gsfpga_fb_setup(&c->dev, &cfg);
  if (r != GSFPGA_OK) return hw_error(c, "set up the frame buffers", r);
  if (o->fb_clear) { /* gs_fbout does not write the border: start with black */
    uint64_t t0 = t_start(c);
    for (i = 0u; i < GSFPGA_FB_COUNT; i++) {
      void *p = (void *)(uintptr_t)gsfpga_fb_ptr(&c->dev, i);
      zero_words(p, (size_t)buf_bytes);
      if (o->cached) gsfpga_cache_clean_inval(p, (size_t)buf_bytes);
    }
    t_add(c, t0, &c->st.times.fb_clear_ns);
  }
  c->fb_up = 1;
  return GSPLAY_EXIT_OK;
}

static int hw_open(ctx_t *c) {
  const gsplay_opts_t *o = c->o;
  uint32_t flags0 = o->ext_vsync ? GS_REGS_DISP_CTRL_EXT_VSYNC : 0u;
  int r;
  if (c->env->ops != NULL)
    r = gsfpga_open_ops(&c->dev, c->env->ops, c->env->ops_ctx);
  else if (o->uio != NULL)
    r = gsfpga_open_uio(&c->dev, o->uio, o->uio_map, 0u);
  else
    r = gsfpga_open_devmem(&c->dev, o->mem_dev, o->regs_phys, 0u);
  if (r != GSFPGA_OK) return hw_error(c, "open the register block", r);
  c->dev_open = 1;
  r = gsfpga_reset(&c->dev, c->idle_timeout_us);
  if (r != GSFPGA_OK) return hw_error(c, "reset the FPGA GS", r);
  if (c->env->ring_region != NULL) {
    c->ring = c->env->ring_region;
  } else {
    r = gsfpga_region_map(&c->ring_own, o->ring_dev, o->ring_phys, o->ring_size, o->cached ? GSFPGA_MAP_CACHED : 0u);
    if (r != GSFPGA_OK) return hw_error(c, "map the GIF ring", r);
    c->ring = &c->ring_own;
    c->ring_mapped = 1;
  }
  r = gsfpga_gif_setup(&c->dev, c->ring, 0u, o->ring_size, c->idle_timeout_us);
  if (r != GSFPGA_OK) return hw_error(c, "set up the GIF ring", r);
  c->gif_up = 1;
  if (o->have_fb) {
    int rc = hw_setup_fb(c);
    if (rc != GSPLAY_EXIT_OK) return rc;
  }
  r = gsfpga_disp_config(&c->dev, flags0);
  if (r != GSFPGA_OK) return hw_error(c, "write DISP_CTRL", r);
  c->disp_flags = flags0;
  c->disp_flags_valid = 1;
  if (o->times) c->perf0_ok = gsfpga_perf_read(&c->dev, &c->perf0) == GSFPGA_OK;
  return GSPLAY_EXIT_OK;
}

/* The end of a replay: finish the GIF data, flush the GS memory, read the counters, stop the GIF reader. */
static int hw_finish(ctx_t *c, int rc) {
  int ok_to_wait = rc == GSPLAY_EXIT_OK || rc == GSPLAY_EXIT_INTR || rc == GSPLAY_EXIT_UNSUPPORTED || rc == GSPLAY_EXIT_DUMP;
  int r;
  if (!c->dev_open) return rc;
  if (c->gif_up && ok_to_wait) {
    int d = hw_drain(c);
    if (d != GSPLAY_EXIT_OK && rc == GSPLAY_EXIT_OK) rc = d;
    r = gsfpga_mem_flush(&c->dev, c->idle_timeout_us);
    if (r != GSFPGA_OK) {
      int e = hw_error(c, "flush the GS memory", r);
      if (r == GSFPGA_E_MEM) gsfpga_mem_error_clear(&c->dev);
      if (rc == GSPLAY_EXIT_OK) rc = e;
    }
  }
  if (c->fb_up) gsfpga_fb_counts(&c->dev, &c->st.hw_frames, &c->st.hw_drops);
  gsfpga_vsync_count(&c->dev, &c->st.hw_vsync_count);
  if (c->o->times && c->perf0_ok) {
    gsfpga_perf_t p1;
    if (gsfpga_perf_read(&c->dev, &p1) == GSFPGA_OK) {
      gsfpga_perf_diff(&c->perf0, &p1, &c->st.times.perf);
      c->st.times.perf_valid = 1;
    }
  }
  if (c->gif_up) gsfpga_gif_stop(&c->dev, STOP_TIMEOUT_US);
  c->gif_up = 0;
  return rc;
}

static void hw_close(ctx_t *c) {
  if (c->ring_mapped) gsfpga_region_unmap(&c->ring_own);
  if (c->fb_mapped) gsfpga_region_unmap(&c->fb_own);
  c->ring_mapped = 0;
  c->fb_mapped = 0;
  if (c->dev_open) gsfpga_close(&c->dev);
  c->dev_open = 0;
}

/* ------------------------------------------------------------------------- */
/* Statistics                                                                */
/* ------------------------------------------------------------------------- */

void gsplay_print_stats(FILE *f, const gsplay_stats_t *s, int replay) {
  fprintf(f, "dump: version %u, flags %u, %llu bytes, %llu records%s\n", (unsigned)s->version, (unsigned)s->flags,
          U(s->file_bytes), U(s->records), s->truncated ? ", file cut inside a record" : "");
  fprintf(f, "gif records: path 1 %llu, path 2 %llu, path 3 %llu\n", U(s->gif_records[1]), U(s->gif_records[2]),
          U(s->gif_records[3]));
  fprintf(f, "gif quadwords: path 1 %llu, path 2 %llu, path 3 %llu\n", U(s->gif_qw[1]), U(s->gif_qw[2]), U(s->gif_qw[3]));
  fprintf(f, "gif packets: packed %llu, reglist %llu, image %llu (image data %llu quadwords)\n", U(s->tags_packed),
          U(s->tags_reglist), U(s->tags_image), U(s->image_qw));
  fprintf(f, "gif: TRXDIR 1 writes %llu, interleaved records %llu, open packets at the end %llu\n", U(s->trxdir_read),
          U(s->interleaved_records), U(s->open_packets_end));
  fprintf(f, "read records: %llu (%llu quadwords)\n", U(s->read_records), U(s->read_qw));
  fprintf(f, "reset records: gs %llu, soft %llu, gif %llu (gif with open packet %llu, without %llu)\n", U(s->resets[0]),
          U(s->resets[1]), U(s->resets[2]), U(s->gif_reset_open), U(s->gif_reset_noop));
  fprintf(f, "vsync records: %llu (TV mode %llu, PAL %llu, no circuit %llu), frames %llu to %llu\n", U(s->vsync_records),
          U(s->vsync_tv), U(s->vsync_pal), U(s->vsync_no_circuit), U(s->first_frame), U(s->last_frame));
  fprintf(f, "other records: state loaded %llu, unknown %llu\n", U(s->state_loaded_records), U(s->unknown_records));
  fprintf(f, "not supported by the hardware: read records %llu, gif resets with open packet %llu, interleaved records %llu\n",
          U(s->read_records), U(s->gif_reset_open), U(s->interleaved_records));
  if (!replay) return;
  fprintf(f, "ring: %llu quadwords written\n", U(s->ring_qw));
  fprintf(f, "gs reset writes: %llu, gs memory clears: %llu\n", U(s->gs_resets), U(s->gs_mem_clears));
  fprintf(f, "frames: started %llu, done %llu, dropped %llu, skipped %llu, no picture %llu\n", U(s->frames_started),
          U(s->frames_done), U(s->frames_dropped), U(s->frames_skipped), U(s->frames_no_picture));
  fprintf(f, "pace: vsync waits %llu, vsync missed %llu, timer late %llu\n", U(s->vsync_waits), U(s->vsync_missed),
          U(s->timer_late));
  fprintf(f, "hardware: frames %u, drops %u, vsync count %u\n", (unsigned)s->hw_frames, (unsigned)s->hw_drops,
          (unsigned)s->hw_vsync_count);
}

static double ms(uint64_t ns) { return (double)ns / NSEC_PER_MSEC; }

/* MiB/s of bytes in ns. 0 if no time. */
static double mib_s(uint64_t bytes, uint64_t ns) {
  return ns != 0u ? (double)bytes / BYTES_PER_MIB / ((double)ns / (double)NSEC_PER_SEC) : 0.0;
}

/* One part: the total and the mean for each VSYNC record. */
static void print_part(FILE *f, const char *name, uint64_t ns, uint64_t vsyncs) {
  if (vsyncs != 0u)
    fprintf(f, "times: %s %.3f ms, %.3f ms per vsync", name, ms(ns), ms(ns) / (double)vsyncs);
  else
    fprintf(f, "times: %s %.3f ms, no vsync", name, ms(ns));
}

void gsplay_print_times(FILE *f, const gsplay_stats_t *s) {
  const gsplay_times_t *t = &s->times;
  uint64_t v = s->vsync_records;
  uint64_t slow_parts;
  if (!t->valid) return;
  print_part(f, "total", t->total_ns, v);
  fprintf(f, ", %llu vsyncs (CLOCK_MONOTONIC, without the start and the exit of the process)\n", U(v));
  fprintf(f, "times: setup %.3f ms (frame buffer clear %.3f ms)\n", ms(t->setup_ns), ms(t->fb_clear_ns));
  print_part(f, "ring writes", t->ring_ns, v);
  fprintf(f, ", %llu calls, %llu bytes, %.2f MiB/s\n", U(t->ring_calls), U(t->ring_bytes), mib_s(t->ring_bytes, t->ring_ns));
  fprintf(f, "times: ring writes with free space %.3f ms, %llu calls, %llu bytes, %.2f MiB/s (no wait: the store rate)\n",
          ms(t->ring_free_ns), U(t->ring_free_calls), U(t->ring_free_bytes), mib_s(t->ring_free_bytes, t->ring_free_ns));
  fprintf(f, "times: ring writes that can wait for space %.3f ms, %llu calls, %llu bytes, %.2f MiB/s\n", ms(t->ring_wait_ns),
          U(t->ring_wait_calls), U(t->ring_wait_bytes), mib_s(t->ring_wait_bytes, t->ring_wait_ns));
  print_part(f, "gif idle waits", t->idle_ns, v);
  fprintf(f, ", %llu waits\n", U(t->idle_waits));
  print_part(f, "frames", t->frame_ns, v);
  fprintf(f, ", %llu frames (START to frame done)\n", U(t->frame_runs));
  print_part(f, "pace waits", t->pace_ns, v);
  fprintf(f, ", %llu waits\n", U(t->pace_waits));
  print_part(f, "rest", t->rest_ns, v);
  fprintf(f, " (file read, tag walk, register writes, end of the replay)\n");
  if (t->vsyncs != 0u) {
    slow_parts = t->slow_ring_ns + t->slow_idle_ns + t->slow_frame_ns + t->slow_pace_ns;
    fprintf(f, "times: slowest vsync interval %.3f ms at vsync %llu (ring %.3f, idle %.3f, frames %.3f, pace %.3f, rest %.3f ms)\n",
            ms(t->slow_ns), U(t->slow_vsync), ms(t->slow_ring_ns), ms(t->slow_idle_ns), ms(t->slow_frame_ns), ms(t->slow_pace_ns),
            ms(t->slow_ns >= slow_parts ? t->slow_ns - slow_parts : 0u));
  } else {
    fprintf(f, "times: slowest vsync interval: no vsync\n");
  }
  if (t->perf_valid) {
    const uint32_t *k = t->perf.core;
    fprintf(f,
            "times: core counters: clocks %u, busy %u, overlap wait clocks %u, overlap texels %u, primitives with the "
            "overlap rule %u of %u textured, write stall clocks %u, read stall clocks %u, reads %u, writes %u, pixels %u, "
            "texels %u, scoreboard wait clocks %u, scoreboard full clocks %u, texture cache fills %u, texture cache wait clocks %u\n",
            (unsigned)k[0], (unsigned)k[1], (unsigned)k[2], (unsigned)k[3], (unsigned)k[4], (unsigned)k[5], (unsigned)k[6],
            (unsigned)k[7], (unsigned)k[8], (unsigned)k[9], (unsigned)k[10], (unsigned)k[11], (unsigned)k[12], (unsigned)k[13], (unsigned)k[14], (unsigned)k[15]);
    fprintf(f, "times: gs_mem counters: accesses %u, misses %u, write-backs %u, fills %u\n", (unsigned)t->perf.mem_access,
            (unsigned)t->perf.mem_miss, (unsigned)t->perf.mem_wb, (unsigned)t->perf.mem_fill);
  }
  fprintf(f,
          "times: raw total_ns=%llu setup_ns=%llu fb_clear_ns=%llu ring_ns=%llu ring_calls=%llu ring_bytes=%llu ring_free_ns=%llu"
          " ring_free_calls=%llu ring_free_bytes=%llu ring_wait_ns=%llu ring_wait_calls=%llu ring_wait_bytes=%llu idle_ns=%llu"
          " idle_waits=%llu frame_ns=%llu frame_runs=%llu pace_ns=%llu pace_waits=%llu rest_ns=%llu vsyncs=%llu vsync_ns=%llu"
          " slow_ns=%llu slow_vsync=%llu slow_ring_ns=%llu slow_idle_ns=%llu slow_frame_ns=%llu slow_pace_ns=%llu\n",
          U(t->total_ns), U(t->setup_ns), U(t->fb_clear_ns), U(t->ring_ns), U(t->ring_calls), U(t->ring_bytes), U(t->ring_free_ns),
          U(t->ring_free_calls), U(t->ring_free_bytes), U(t->ring_wait_ns), U(t->ring_wait_calls), U(t->ring_wait_bytes), U(t->idle_ns),
          U(t->idle_waits), U(t->frame_ns), U(t->frame_runs), U(t->pace_ns), U(t->pace_waits), U(t->rest_ns), U(t->vsyncs),
          U(t->vsync_ns), U(t->slow_ns), U(t->slow_vsync), U(t->slow_ring_ns), U(t->slow_idle_ns), U(t->slow_frame_ns),
          U(t->slow_pace_ns));
}

/* ------------------------------------------------------------------------- */
/* Run                                                                       */
/* ------------------------------------------------------------------------- */

int gsplay_run(const gsplay_opts_t *opts, const gsplay_env_t *env, gsplay_stats_t *stats) {
  static const gsplay_env_t no_env;
  ctx_t *c;
  char err[160];
  int rc;
  int p;
  int played = 0;
  if (opts == NULL || opts->dump == NULL) return GSPLAY_EXIT_USAGE;
  if (env == NULL) env = &no_env;
  c = calloc(1, sizeof *c);
  if (c == NULL) return GSPLAY_EXIT_HW;
  c->o = opts;
  c->env = env;
  c->out = env->out != NULL ? env->out : stdout;
  c->err = env->err != NULL ? env->err : stderr;
  c->hw = !opts->dry_run;
  c->gif_timeout_us = opts->gif_timeout_ms * USEC_PER_MSEC;
  c->idle_timeout_us = opts->idle_timeout_ms * USEC_PER_MSEC;
  c->frame_timeout_us = opts->frame_timeout_ms * USEC_PER_MSEC;
  c->vsync_timeout_us = opts->vsync_timeout_ms * USEC_PER_MSEC;
  c->t_run0 = t_start(c);
  if (reader_open(&c->rd, opts->dump, &c->st, err, sizeof err) != 0) {
    say(c, "%s", err);
    rc = GSPLAY_EXIT_DUMP;
    goto done;
  }
  if (c->st.flags != 0u) say(c, "warning: the dump has flags %u (version 1 has none)", (unsigned)c->st.flags);
  if (c->hw) {
    uint64_t t0 = t_start(c);
    rc = hw_open(c);
    t_add(c, t0, &c->st.times.setup_ns);
  } else {
    rc = GSPLAY_EXIT_OK;
  }
  if (rc == GSPLAY_EXIT_OK) {
    played = 1;
    t_vsync_begin(c);
    rc = play(c);
  }
  for (p = 1; p <= (int)GIF_PATH_MAX; p++)
    if (c->path[p].active) c->st.open_packets_end++;
  if (c->hw) rc = hw_finish(c, rc);
  if (played) t_finish(c);
  if (played) gsplay_print_stats(c->out, &c->st, c->hw); /* no statistics if the hardware did not open: all values are 0 */
  if (played) gsplay_print_times(c->out, &c->st);
done:
  reader_close(&c->rd);
  hw_close(c);
  if (stats != NULL) *stats = c->st;
  free(c);
  return rc;
}

/* ------------------------------------------------------------------------- */
/* Command line                                                              */
/* ------------------------------------------------------------------------- */

void gsplay_opts_default(gsplay_opts_t *o) {
  memset(o, 0, sizeof *o);
  o->fb_clear = 1;
  o->ring_size = GSPLAY_DEFAULT_RING_SIZE;
  o->fb_width = GSPLAY_DEFAULT_FB_WIDTH;
  o->fb_height = GSPLAY_DEFAULT_FB_HEIGHT;
  o->pace = GSPLAY_PACE_VSYNC;
  o->gif_timeout_ms = GSPLAY_DEFAULT_GIF_TIMEOUT_MS;
  o->idle_timeout_ms = GSPLAY_DEFAULT_IDLE_TIMEOUT_MS;
  o->frame_timeout_ms = GSPLAY_DEFAULT_FRAME_TIMEOUT_MS;
  o->vsync_timeout_ms = GSPLAY_DEFAULT_VSYNC_TIMEOUT_MS;
}

void gsplay_usage(FILE *f) {
  fputs(
      "Usage: gsfpga_play [options] DUMP\n"
      "Send a GS dump (docs/gs-dump.md, version 1) to the FPGA GS.\n"
      "\n"
      "Register block (give one, not for --dry-run):\n"
      "  --uio PATH          UIO device, for example /dev/uio0\n"
      "  --uio-map N         number of the UIO map (default 0)\n"
      "  --regs ADDR         physical address of the register block (/dev/mem)\n"
      "  --mem-dev PATH      use this file instead of /dev/mem for --regs\n"
      "GIF ring (not for --dry-run):\n"
      "  --ring ADDR         physical address of the ring (multiple of 16, below 4 GiB)\n"
      "  --ring-size BYTES   size of the ring (default 1M, multiple of 16, at least 32)\n"
      "  --ring-dev PATH     device for the ring (udmabuf), default /dev/mem\n"
      "Frame buffers (give --fb to start frames, two buffers in one region):\n"
      "  --fb ADDR           physical address of the first buffer\n"
      "  --fb-dev PATH       device for the buffers, default /dev/mem\n"
      "  --fb-width W        width in pixels (default 1280, multiple of 4)\n"
      "  --fb-height H       height in rows (default 720)\n"
      "  --fb-stride BYTES   bytes from row to row (default W * 4, multiple of 16)\n"
      "  --no-fb-clear       do not write zero into the buffers at the start\n"
      "Run:\n"
      "  --frames N          stop after N VSYNC records (default 0: all)\n"
      "  --pace MODE         vsync (default), timer or none\n"
      "  --ext-vsync         select the external vsync input (DISP_CTRL EXT_VSYNC)\n"
      "  --drm-live          show each frame on HDMI without a copy, sync with the vblank (sets --fb)\n"
      "  --drm-mode WxH[@R]  display mode of --drm-live (default 720x576@50)\n"
      "  --drm-card PATH     DRM device of --drm-live\n"
      "  --clear-gs-mem      RESET kind 0 also writes zero into the GS memory (GIF IMAGE transfer)\n"
      "  --cached            map the ring and the buffers as cached memory\n"
      "  --strict            stop at an event that the hardware cannot do (exit code 4)\n"
      "  --gif-timeout-ms N    time for one ring write of at most 64 KiB (default 10000)\n"
      "  --idle-timeout-ms N   time until the GIF data is done (default 10000)\n"
      "  --frame-timeout-ms N  time for one frame (default 200)\n"
      "  --vsync-timeout-ms N  time for one vsync (default 500)\n"
      "  --dry-run, -n       read the dump, print the statistics, use no hardware\n"
      "  --verbose, -v       one line for each VSYNC record\n"
      "  --times             measure the parts of the run time (ring writes, GIF idle, frames, pace) and print\n"
      "                      them after the statistics (lines 'times:')\n"
      "  --help, -h          this text\n"
      "ADDR and BYTES accept 0x for hex and the suffixes K, M and G (powers of 1024).\n"
      "Exit codes: 0 ok, 1 usage, 2 dump file, 3 hardware error, 4 not supported, 5 stopped by a signal.\n",
      f);
}

/* A number with the optional suffix K, M or G. No sign, no other text. */
static int parse_u64(const char *s, uint64_t *v) {
  char *end = NULL;
  unsigned long long x;
  unsigned shift = 0u;
  if (s == NULL || s[0] == '\0' || s[0] == '-' || s[0] == '+') return -1;
  errno = 0;
  x = strtoull(s, &end, 0);
  if (errno != 0 || end == s) return -1;
  if (*end == 'K' || *end == 'k')
    shift = 10u;
  else if (*end == 'M' || *end == 'm')
    shift = 20u;
  else if (*end == 'G' || *end == 'g')
    shift = 30u;
  if (shift != 0u) {
    end++;
    if (x > (UINT64_MAX >> shift)) return -1;
    x <<= shift;
  }
  if (*end != '\0') return -1;
  *v = (uint64_t)x;
  return 0;
}

/* One option with a number: check the range (min and max are inclusive). */
static int num_opt(FILE *err, const char *name, const char *val, uint64_t min, uint64_t max, uint64_t *out) {
  uint64_t v;
  if (parse_u64(val, &v) != 0 || v < min || v > max) {
    fprintf(err, "gsfpga_play: bad value '%s' for %s\n", val != NULL ? val : "", name);
    return -1;
  }
  *out = v;
  return 0;
}

static int is_flag(const char *name) {
  static const char *const flags[] = {"--dry-run", "-n", "--verbose", "-v", "--strict", "--cached", "--clear-gs-mem",
                                      "--ext-vsync", "--no-fb-clear", "--times", "--help", "-h"};
  size_t i;
  for (i = 0u; i < sizeof flags / sizeof flags[0]; i++)
    if (strcmp(name, flags[i]) == 0) return 1;
  return 0;
}

static int check_opts(const gsplay_opts_t *o, FILE *err) {
  if (o->dump == NULL) {
    fprintf(err, "gsfpga_play: no dump file\n");
    return -1;
  }
  if (o->dry_run) return 0;
  if ((o->uio != NULL) == (o->have_regs != 0)) {
    fprintf(err, "gsfpga_play: give exactly one of --uio and --regs\n");
    return -1;
  }
  if (o->mem_dev != NULL && !o->have_regs) {
    fprintf(err, "gsfpga_play: --mem-dev needs --regs\n");
    return -1;
  }
  if (!o->have_ring) {
    fprintf(err, "gsfpga_play: --ring is missing\n");
    return -1;
  }
  if (o->ring_phys % QW_BYTES != 0u || o->ring_size % QW_BYTES != 0u || o->ring_size < 2u * QW_BYTES) {
    fprintf(err, "gsfpga_play: the ring address and size must be multiples of 16, and the size at least 32\n");
    return -1;
  }
  if (!o->have_fb && (o->fb_dev != NULL || o->fb_stride != 0u)) {
    fprintf(err, "gsfpga_play: --fb-dev and --fb-stride need --fb\n");
    return -1;
  }
  if (o->have_fb) {
    uint64_t stride = o->fb_stride != 0u ? o->fb_stride : (uint64_t)o->fb_width * GSFPGA_PIXEL_BYTES;
    if (o->fb_width == 0u || o->fb_width % GSFPGA_FB_WIDTH_STEP != 0u || o->fb_height == 0u || stride % GSFPGA_FB_ALIGN != 0u ||
        stride < (uint64_t)o->fb_width * GSFPGA_PIXEL_BYTES || o->fb_phys % GSFPGA_FB_ALIGN != 0u ||
        stride * o->fb_height > UINT32_MAX / 2u) {
      fprintf(err, "gsfpga_play: bad frame buffer values (width a multiple of 4, stride and address a multiple of 16)\n");
      return -1;
    }
  }
  return 0;
}

int gsplay_parse_args(int argc, char **argv, gsplay_opts_t *o, FILE *out, FILE *err) {
  int i;
  int only_files = 0;
  gsplay_opts_default(o);
  for (i = 1; i < argc; i++) {
    const char *a = argv[i];
    char name[40];
    const char *val = NULL;
    const char *eq;
    uint64_t v = 0u;
    size_t nlen;
    if (only_files || a[0] != '-' || a[1] == '\0') {
      if (o->dump != NULL) {
        fprintf(err, "gsfpga_play: more than one dump file\n");
        return GSPLAY_PARSE_ERROR;
      }
      o->dump = a;
      continue;
    }
    if (strcmp(a, "--") == 0) {
      only_files = 1;
      continue;
    }
    eq = a[1] == '-' ? strchr(a, '=') : NULL;
    nlen = eq != NULL ? (size_t)(eq - a) : strlen(a);
    if (nlen >= sizeof name) {
      fprintf(err, "gsfpga_play: unknown option %s\n", a);
      return GSPLAY_PARSE_ERROR;
    }
    memcpy(name, a, nlen);
    name[nlen] = '\0';
    if (is_flag(name)) {
      if (eq != NULL) {
        fprintf(err, "gsfpga_play: %s has no value\n", name);
        return GSPLAY_PARSE_ERROR;
      }
      if (strcmp(name, "--help") == 0 || strcmp(name, "-h") == 0) {
        gsplay_usage(out);
        return GSPLAY_PARSE_HELP;
      }
      if (strcmp(name, "--dry-run") == 0 || strcmp(name, "-n") == 0)
        o->dry_run = 1;
      else if (strcmp(name, "--verbose") == 0 || strcmp(name, "-v") == 0)
        o->verbose = 1;
      else if (strcmp(name, "--strict") == 0)
        o->strict = 1;
      else if (strcmp(name, "--cached") == 0)
        o->cached = 1;
      else if (strcmp(name, "--clear-gs-mem") == 0)
        o->clear_gs_mem = 1;
      else if (strcmp(name, "--ext-vsync") == 0)
        o->ext_vsync = 1;
      else if (strcmp(name, "--times") == 0)
        o->times = 1;
      else
        o->fb_clear = 0; /* --no-fb-clear */
      continue;
    }
    if (eq != NULL) {
      val = eq + 1;
    } else if (i + 1 < argc) {
      val = argv[++i];
    } else {
      fprintf(err, "gsfpga_play: %s needs a value\n", name);
      return GSPLAY_PARSE_ERROR;
    }
    if (strcmp(name, "--uio") == 0) {
      o->uio = val;
    } else if (strcmp(name, "--mem-dev") == 0) {
      o->mem_dev = val;
    } else if (strcmp(name, "--ring-dev") == 0) {
      o->ring_dev = val;
    } else if (strcmp(name, "--fb-dev") == 0) {
      o->fb_dev = val;
    } else if (strcmp(name, "--pace") == 0) {
      if (strcmp(val, "vsync") == 0)
        o->pace = GSPLAY_PACE_VSYNC;
      else if (strcmp(val, "timer") == 0)
        o->pace = GSPLAY_PACE_TIMER;
      else if (strcmp(val, "none") == 0)
        o->pace = GSPLAY_PACE_NONE;
      else {
        fprintf(err, "gsfpga_play: bad value '%s' for --pace (vsync, timer or none)\n", val);
        return GSPLAY_PARSE_ERROR;
      }
    } else if (strcmp(name, "--uio-map") == 0) {
      if (num_opt(err, name, val, 0u, 255u, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->uio_map = (unsigned)v;
    } else if (strcmp(name, "--regs") == 0) {
      if (num_opt(err, name, val, 0u, UINT64_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->have_regs = 1;
      o->regs_phys = v;
    } else if (strcmp(name, "--ring") == 0) {
      if (num_opt(err, name, val, 0u, UINT64_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->have_ring = 1;
      o->ring_phys = v;
    } else if (strcmp(name, "--ring-size") == 0) {
      if (num_opt(err, name, val, 0u, UINT32_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->ring_size = (uint32_t)v;
    } else if (strcmp(name, "--fb") == 0) {
      if (num_opt(err, name, val, 0u, UINT64_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->have_fb = 1;
      o->fb_phys = v;
    } else if (strcmp(name, "--fb-width") == 0) {
      if (num_opt(err, name, val, 0u, 16384u, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->fb_width = (uint32_t)v;
    } else if (strcmp(name, "--fb-height") == 0) {
      if (num_opt(err, name, val, 0u, 16384u, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->fb_height = (uint32_t)v;
    } else if (strcmp(name, "--fb-stride") == 0) {
      if (num_opt(err, name, val, 0u, UINT32_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->fb_stride = (uint32_t)v;
    } else if (strcmp(name, "--frames") == 0) {
      if (num_opt(err, name, val, 0u, UINT64_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->frames = v;
    } else if (strcmp(name, "--gif-timeout-ms") == 0) {
      if (num_opt(err, name, val, 1u, TIMEOUT_MS_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->gif_timeout_ms = (uint32_t)v;
    } else if (strcmp(name, "--idle-timeout-ms") == 0) {
      if (num_opt(err, name, val, 1u, TIMEOUT_MS_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->idle_timeout_ms = (uint32_t)v;
    } else if (strcmp(name, "--frame-timeout-ms") == 0) {
      if (num_opt(err, name, val, 1u, TIMEOUT_MS_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->frame_timeout_ms = (uint32_t)v;
    } else if (strcmp(name, "--vsync-timeout-ms") == 0) {
      if (num_opt(err, name, val, 1u, TIMEOUT_MS_MAX, &v) != 0) return GSPLAY_PARSE_ERROR;
      o->vsync_timeout_ms = (uint32_t)v;
    } else {
      fprintf(err, "gsfpga_play: unknown option %s\n", name);
      return GSPLAY_PARSE_ERROR;
    }
  }
  return check_opts(o, err) == 0 ? GSPLAY_PARSE_OK : GSPLAY_PARSE_ERROR;
}
