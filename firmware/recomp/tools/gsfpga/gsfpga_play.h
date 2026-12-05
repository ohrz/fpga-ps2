/*
 * Title   : Replay of a GS dump on the FPGA GS (library part of gsfpga_play)
 * File    : gsfpga_play.h
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * gsfpga_play reads a GS dump (docs/gs-dump.md of the fork ps2-native-recomp, version 1)
 * and sends it to the FPGA GS through the library gsfpga. This header has the options,
 * the statistics and the three functions of the engine. gsfpga_play_main.c has main().
 * The host test uses the same functions with a model of the register block.
 *
 * What the tool does with each record:
 *   GIF     The quadwords go into the GIF ring in the order of the file. The ring has no
 *           path field, so all paths share one tag state (see "Limits").
 *   RESET   Kind 0 (GS) and kind 1 (soft): wait until the GIF data is done, then write the
 *           CSR RESET bit. With --clear-gs-mem, kind 0 first writes zero into the GS memory
 *           with a GIF IMAGE transfer. Kind 2 (GIF) needs no action if no packet is open.
 *   VSYNC   Wait for the next vsync of the FPGA (or use a timer), wait until the GIF data is
 *           done, write PMODE, SMODE2, DISPFB1, DISPFB2, DISPLAY1 and DISPLAY2, write the TV
 *           and PAL bits of DISP_CTRL, start one frame and wait for it.
 *   READ    Not supported. The FPGA has no read path from the GS memory to the host.
 *   STATE LOADED  The replay stops here (the dump has no saved state).
 *
 * Times (--times): the engine measures its parts with CLOCK_MONOTONIC and prints them after the
 * statistics (lines that start with "times:"). The parts do not overlap. See gsplay_times_t.
 * Without --times the engine reads no clock for this, and the output does not change.
 * With --times the engine also reads the performance counters of the FPGA GS after the setup and after
 * the flush at the end (gsfpga_perf_read). It prints the differences ("times: core counters" and
 * "times: gs_mem counters"). The 32-bit counters wrap: the values are correct only for less than
 * 2^32 clocks between the two reads (21 s at 200 MHz).
 *
 * Limits (each one is counted and reported):
 *   - READ records, GIF reset with an open packet, and records of two paths that interleave
 *     inside a packet cannot be done by the hardware. The default is a warning and the
 *     replay goes on. With --strict the replay stops at the first one (exit code 4).
 *   - The display registers are only in the VSYNC record. The dump has no other privileged
 *     register write (no IMR, no SMODE1, no SYNCH, no BGCOLOR).
 *
 * The functions never call exit(). They print messages to the streams of the environment.
 */
#ifndef GSFPGA_PLAY_H
#define GSFPGA_PLAY_H

#include <stdint.h>
#include <stdio.h>

#include "gsfpga.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Exit codes of gsplay_run and of the program. */
enum {
  GSPLAY_EXIT_OK          = 0,
  GSPLAY_EXIT_USAGE       = 1, /* bad option */
  GSPLAY_EXIT_DUMP        = 2, /* the dump file is missing, wrong or damaged */
  GSPLAY_EXIT_HW          = 3, /* a hardware or library error (timeout, GIF error, memory error) */
  GSPLAY_EXIT_UNSUPPORTED = 4, /* an event that the hardware cannot do (--strict), or STATE LOADED */
  GSPLAY_EXIT_INTR        = 5  /* gsplay_request_stop was called (SIGINT or SIGTERM) */
};

/* Results of gsplay_parse_args. */
enum { GSPLAY_PARSE_OK = 0, GSPLAY_PARSE_ERROR = 1, GSPLAY_PARSE_HELP = 2 };

/* How the replay waits at a VSYNC record. */
typedef enum gsplay_pace {
  GSPLAY_PACE_VSYNC, /* wait until VSYNC_COUNT changes (the vsync of the FPGA) */
  GSPLAY_PACE_TIMER, /* wait for the time of one frame (59.94 Hz NTSC, 50 Hz PAL) */
  GSPLAY_PACE_NONE   /* no wait */
} gsplay_pace_t;

/* Defaults. The frame buffer values are the defaults of the generics of gs_top. */
#define GSPLAY_DEFAULT_RING_SIZE      0x100000u
#define GSPLAY_DEFAULT_FB_WIDTH       1280u
#define GSPLAY_DEFAULT_FB_HEIGHT      720u
#define GSPLAY_DEFAULT_GIF_TIMEOUT_MS 10000u
#define GSPLAY_DEFAULT_IDLE_TIMEOUT_MS 10000u
#define GSPLAY_DEFAULT_FRAME_TIMEOUT_MS 200u
#define GSPLAY_DEFAULT_VSYNC_TIMEOUT_MS 500u

typedef struct gsplay_opts {
  const char *dump;      /* the dump file */
  int dry_run;           /* parse only, no hardware */
  int verbose;           /* one line for each VSYNC record */
  int strict;            /* stop at an event that the hardware cannot do */
  int cached;            /* map the ring and the frame buffers as cached memory */
  int clear_gs_mem;      /* RESET kind 0 writes zero into the GS memory (GIF IMAGE transfer) */
  int ext_vsync;         /* set DISP_CTRL EXT_VSYNC (vsync input of gs_vtimer) */
  int fb_clear;          /* write zero into the frame buffers at the start (default 1) */
  int times;             /* measure the parts of the run time and print them (--times) */
  /* register block: a UIO device or a physical address */
  const char *uio;
  unsigned uio_map;
  int have_regs;
  uint64_t regs_phys;
  const char *mem_dev;   /* file for --regs, NULL means /dev/mem */
  /* GIF ring */
  int have_ring;
  uint64_t ring_phys;
  uint32_t ring_size;    /* bytes */
  const char *ring_dev;  /* NULL means /dev/mem */
  /* frame buffers (the display path). Without --fb no frame starts. */
  int have_fb;
  uint64_t fb_phys;
  const char *fb_dev;
  uint32_t fb_width, fb_height, fb_stride; /* fb_stride 0 means width * 4 */
  /* run */
  uint64_t frames;       /* stop after this number of VSYNC records, 0 means all */
  gsplay_pace_t pace;
  uint32_t gif_timeout_ms;   /* wait for space in the ring */
  uint32_t idle_timeout_ms;  /* wait until the GIF data is done */
  uint32_t frame_timeout_ms; /* wait for the end of a frame */
  uint32_t vsync_timeout_ms; /* wait for a vsync */
} gsplay_opts_t;

/*
 * Times of a run (--times). All values are nanoseconds of CLOCK_MONOTONIC (or of env->now_us).
 * The parts do not overlap: setup + ring + idle + frame + pace + rest = total.
 *   total     gsplay_run, from the open of the dump to the end of the replay (before the statistics).
 *             The start of the process and its exit are not in it.
 *   setup     hw_open: open of the register block, reset, ring and frame buffer setup, frame buffer clear
 *   ring      the calls of gsfpga_gif_write (ring stores and waits for free space)
 *             ring_free: the calls with enough free space before the call (gsfpga_gif_free). These
 *             calls do not wait, thus ring_free_bytes / ring_free_ns is the store rate of the CPU.
 *             ring_wait: the other calls. They wait for free space when the GIF reader is slower.
 *   idle      the calls of gsfpga_gif_wait_idle (before a reset, before a frame, at the end)
 *   frame     the calls of gsfpga_frame_run (START to frame done)
 *   pace      the vsync wait, the timer wait or the display wait of the environment
 *   rest      total minus the parts: file read, tag walk, register writes, the frame done callback
 *             of the environment, the flush at the end, and the extra GIF_RD_PTR read of each ring
 *             write (only with --times)
 * Interval N is the time from the end of VSYNC record N - 1 (for N = 1: the end of the setup) to the
 * end of VSYNC record N. vsync_ns is the sum of all intervals.
 */
typedef struct gsplay_times {
  int valid;                            /* 1: --times was given and the run started */
  uint64_t total_ns, setup_ns, fb_clear_ns; /* fb_clear_ns is a part of setup_ns */
  uint64_t ring_ns, ring_calls, ring_bytes;
  uint64_t ring_free_ns, ring_free_calls, ring_free_bytes;
  uint64_t ring_wait_ns, ring_wait_calls, ring_wait_bytes;
  uint64_t idle_ns, idle_waits;
  uint64_t frame_ns, frame_runs;
  uint64_t pace_ns, pace_waits;
  uint64_t rest_ns;
  uint64_t vsyncs, vsync_ns;            /* intervals and their sum */
  uint64_t slow_ns, slow_vsync;         /* the slowest interval and its VSYNC record (1 = the first) */
  uint64_t slow_ring_ns, slow_idle_ns, slow_frame_ns, slow_pace_ns; /* the parts of the slowest interval */
  int perf_valid;                       /* 1: perf has the counter differences of the replay */
  gsfpga_perf_t perf;                   /* counters at the end minus the counters after the setup */
} gsplay_times_t;

/*
 * Statistics. The first group comes from the dump. A dry run and a replay give the same values
 * (a replay that stops early has less). The second group is only for a replay.
 */
typedef struct gsplay_stats {
  /* dump */
  uint64_t file_bytes;
  uint32_t version, flags;
  int truncated;                  /* the file ends inside a record */
  int stopped_state_loaded;       /* the replay stopped at a STATE LOADED record */
  uint64_t records;               /* records that the engine took */
  uint64_t gif_records[4];        /* index 1 to 3: path */
  uint64_t gif_qw[4];             /* quadwords of each path */
  uint64_t tags_packed, tags_reglist, tags_image;
  uint64_t image_qw;              /* data quadwords of IMAGE packets */
  uint64_t trxdir_read;           /* A+D writes of TRXDIR with XDIR 1 in PACKED packets */
  uint64_t read_records, read_qw;
  uint64_t resets[3];             /* kind 0, 1 and 2 */
  uint64_t vsync_records;
  uint64_t vsync_tv, vsync_pal;   /* records with TV mode (crt_mode 0, 2, 3) and with PAL */
  uint64_t vsync_no_circuit;      /* records with PMODE EN1 = EN2 = 0 (no picture) */
  uint64_t state_loaded_records;
  uint64_t unknown_records;       /* records of an unknown type, skipped */
  uint64_t interleaved_records;   /* GIF records that start while another path has an open packet */
  uint64_t gif_reset_open;        /* GIF resets while a packet is open */
  uint64_t gif_reset_noop;        /* GIF resets without an open packet */
  uint64_t open_packets_end;      /* paths with an open packet at the end */
  uint64_t first_frame, last_frame; /* frame numbers of the first and last VSYNC record */
  /* replay */
  uint64_t ring_qw;               /* quadwords written into the ring */
  uint64_t gs_resets;             /* CSR RESET writes */
  uint64_t gs_mem_clears;         /* GS memory clears (--clear-gs-mem) */
  uint64_t frames_started, frames_done, frames_dropped;
  uint64_t frames_skipped;        /* no start because of PMODE EN1 = EN2 = 0 */
  uint64_t frames_no_picture;     /* started, no frame result, display chain idle */
  uint64_t vsync_waits, vsync_missed, timer_late;
  uint32_t hw_frames, hw_drops;   /* FB_COUNT at the end */
  uint32_t hw_vsync_count;        /* VSYNC_COUNT at the end */
  gsplay_times_t times;           /* --times */
} gsplay_stats_t;

/*
 * The environment connects the engine to a test. A zeroed structure is the normal case.
 *   out, err      streams for the statistics and the messages (default stdout and stderr)
 *   ops, ops_ctx  a register backend (a model). NULL: open --uio or --regs.
 *   ring_region   a ring region that the caller made. NULL: map it from the options.
 *   fb_region     the same for the frame buffers
 *   now_us        time in microseconds (default CLOCK_MONOTONIC)
 *   sleep_us      wait (default nanosleep)
 *   vsync_wait    a display wait in place of --pace at each VSYNC record (gsfpga_play --drm-live: the
 *                 page flip of the last frame or one vblank of the HDMI output). Returns 0 or an error.
 *   frame_done    called after each done frame with the front buffer (0 or 1) of FB_STATUS
 *   display_ctx   the argument of vsync_wait and frame_done
 */
typedef struct gsplay_env {
  FILE *out;
  FILE *err;
  const gsfpga_ops_t *ops;
  void *ops_ctx;
  gsfpga_region_t *ring_region;
  gsfpga_region_t *fb_region;
  uint64_t (*now_us)(void *ctx);
  void (*sleep_us)(void *ctx, uint32_t us);
  void *clock_ctx;
  int (*vsync_wait)(void *ctx);
  void (*frame_done)(void *ctx, unsigned front);
  void *display_ctx;
} gsplay_env_t;

/* Set the default options. */
void gsplay_opts_default(gsplay_opts_t *opts);

/*
 * Read the command line (argv[0] is the program name). Messages go to err.
 * Returns GSPLAY_PARSE_OK, GSPLAY_PARSE_ERROR (usage error, the message is printed) or
 * GSPLAY_PARSE_HELP (the help text is printed to out). The strings in opts point into argv.
 */
int gsplay_parse_args(int argc, char **argv, gsplay_opts_t *opts, FILE *out, FILE *err);

/* Print the help text. */
void gsplay_usage(FILE *f);

/*
 * Replay the dump. Returns a GSPLAY_EXIT_* code. stats (can be NULL) gets the statistics. The
 * function prints the statistics to env->out at the end, and with opts->times also the times.
 * With opts->dry_run it opens no hardware.
 */
int gsplay_run(const gsplay_opts_t *opts, const gsplay_env_t *env, gsplay_stats_t *stats);

/* Ask the engine to stop (async-signal-safe). The engine stops at the next record or chunk. */
void gsplay_request_stop(void);
/* Clear the request. gsplay_run does not clear it. */
void gsplay_clear_stop(void);

/* Print the statistics. replay is 0 for a dry run (the replay group is not printed). */
void gsplay_print_stats(FILE *f, const gsplay_stats_t *s, int replay);

/* Print the times (lines that start with "times:"). Prints nothing if s->times.valid is 0. */
void gsplay_print_times(FILE *f, const gsplay_stats_t *s);

#ifdef __cplusplus
}
#endif

#endif /* GSFPGA_PLAY_H */
