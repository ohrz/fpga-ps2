/*
 * Title   : gsfpga_play: send a GS dump to the FPGA GS (main)
 * File    : gsfpga_play_main.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * The command line program. It reads the options, sets the handler for SIGINT and SIGTERM
 * and calls gsplay_run. The handler only sets a flag. The engine then stops at the next
 * record, finishes the GIF data and stops the GIF reader. Build:
 *   clang -std=c11 -O2 -Ifirmware/recomp/hdl/gs gsfpga_play_main.c gsfpga_play.c gsfpga.c gs_drm.c -o gsfpga_play
 *
 * Options of this file (taken out before the engine reads the command line):
 *   --drm-live          show each frame on the HDMI output without a copy (KNOWLEDGE K69). The GS writes into
 *                       two DRM buffers (this option sets --fb). At each VSYNC record the program waits for the
 *                       page flip of the last frame (or for one vblank). Then the next frame starts. Thus the GS
 *                       never writes the buffer on the display (no tearing). The replay then runs at the rate of
 *                       the HDMI output, not at the rate of gs_vtimer.
 *   --drm-mode WxH[@R]  display mode (default 720x576@50, PLAN D7)
 *   --drm-card PATH     DRM device (default: the first with a connected connector)
 */

#define _POSIX_C_SOURCE 200809L

#include <signal.h>
#include <stdio.h>
#include <string.h>

#include "gs_drm.h"
#include "gsfpga_play.h"

static void on_signal(int sig) {
  (void)sig;
  gsplay_request_stop();
}

static int drm_vsync_wait(void *ctx) { return gs_drm_wait((gs_drm_t *)ctx, 1000u); }

static void drm_frame_done(void *ctx, unsigned front) {
  gs_drm_t *gs = (gs_drm_t *)ctx;
  if (gs_drm_flip(gs, front) != 0 && gs->errors <= 3u) perror("gsfpga_play: page flip");
}

int main(int argc, char **argv) {
  gsplay_opts_t opts;
  gsplay_env_t env;
  struct sigaction sa;
  gs_drm_t drm;
  int r, live = 0;
  unsigned mw = 720u, mh = 576u, mr = 50u;
  const char *card = NULL;
  int n = 1;
  memset(&env, 0, sizeof env);
  /* take out the options of this file */
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--drm-live") == 0) {
      live = 1;
    } else if (strcmp(argv[i], "--drm-mode") == 0 && i + 1 < argc) {
      mr = 0u;
      if (sscanf(argv[++i], "%ux%u@%u", &mw, &mh, &mr) < 2) {
        fprintf(stderr, "gsfpga_play: --drm-mode needs WxH or WxH@R\n");
        return GSPLAY_EXIT_USAGE;
      }
    } else if (strcmp(argv[i], "--drm-card") == 0 && i + 1 < argc) {
      card = argv[++i];
    } else {
      argv[n++] = argv[i];
    }
  }
  argc = n;
  argv[argc] = NULL;
  r = gsplay_parse_args(argc, argv, &opts, stdout, stderr);
  if (r == GSPLAY_PARSE_HELP) return GSPLAY_EXIT_OK;
  if (r != GSPLAY_PARSE_OK) {
    fprintf(stderr, "Try 'gsfpga_play --help'.\n");
    return GSPLAY_EXIT_USAGE;
  }
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_signal;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGINT, &sa, NULL);
  sigaction(SIGTERM, &sa, NULL);
  if (live && !opts.dry_run) {
    if (opts.have_fb) {
      fprintf(stderr, "gsfpga_play: --drm-live sets the frame buffers, do not give --fb\n");
      return GSPLAY_EXIT_USAGE;
    }
    if (gs_drm_find(&drm, card, mw, mh, mr, stderr) != 0 || gs_drm_live(&drm, opts.fb_width, opts.fb_height, stderr) != 0)
      return GSPLAY_EXIT_HW;
    opts.have_fb = 1;
    opts.fb_phys = drm.addr;
    opts.fb_stride = drm.pitch;
    env.vsync_wait = drm_vsync_wait;
    env.frame_done = drm_frame_done;
    env.display_ctx = &drm;
    printf("drm: %s crtc %u mode %ux%u@%u, buffers at 0x%08llx\n", drm.path, drm.crtc_id, drm.mode.hdisplay,
           drm.mode.vdisplay, drm.mode.vrefresh, (unsigned long long)drm.addr);
    fflush(stdout);
  }
  r = gsplay_run(&opts, &env, NULL);
  if (live && !opts.dry_run) {
    if (drm.pending) gs_drm_wait(&drm, 1000u);
    printf("drm: flips %u, flip waits %u, vblank waits %u, errors %u\n", drm.flips, drm.waits, drm.vblank_waits,
           drm.errors);
    gs_drm_close(&drm);
  }
  return r;
}
