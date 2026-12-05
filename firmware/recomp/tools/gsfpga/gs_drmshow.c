/*
 * Title   : Show the front frame buffer of the FPGA GS on the HDMI output (DRM)
 * File    : gs_drmshow.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 * License : MIT
 *
 * Description:
 * gs_drmshow [--card PATH] [--regs ADDR] [--width W] [--height H] [--seconds N] [--bars] [--mode WxH[@R]]
 * Run it as root on the board while or after gsfpga_play runs. The fbdev of the HDMI output (xlnxdrmfb)
 * accepts no write and no mmap (KNOWLEDGE K67). Thus this program is a DRM client (gs_drm.c): it makes a
 * dumb buffer of the mode size, sets the mode with it and copies the front buffer of the GS (FB_STATUS
 * FRONT, FB_BASE0 or FB_BASE1 of gs_regs.h) into it up to 10 times in each second, for N seconds
 * (default 30, 0 = until a signal). The copy is slow (about 5 copies in each second, 32-bit loads from
 * device memory) and has no sync with the display. For a live picture at the full frame rate use
 * gsfpga_play --drm-live (no copy, page flip, sync with the vblank, K69).
 * --mode selects the display mode, with R the refresh rate in Hz. The default is the PS2 mode (PLAN D7):
 * 640x480@60 (NTSC 640 x 448 with a border) if DISP_CTRL has the TV bit and not the PAL bit, else
 * 720x576@50 (PAL). The HDMI design of the base system gives a picture at 640x480, 720x576 and 1920x1080, but not
 * at 720x480 and 1280x720 (4 pixels per clock, K67). The center of the GS buffer goes to the center of the
 * mode. --bars shows 8 color bars and does not copy the GS buffer (test of the HDMI path).
 * At the exit the program closes the device. The CRTC can then stay off, and the console stays black.
 *
 * Copyright (c) 2026 by OHRZ
 */
#define _GNU_SOURCE
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include "gs_drm.h"
#include "gs_regs.h"

static volatile sig_atomic_t g_stop;

static void on_signal(int sig)
{
  (void)sig;
  g_stop = 1;
}

static void *map_phys(int fd, uint64_t phys, size_t size)
{
  long page = sysconf(_SC_PAGESIZE);
  uint64_t base = phys & ~(uint64_t)(page - 1);
  size_t off = (size_t)(phys - base);
  uint8_t *p = mmap(NULL, size + off, PROT_READ, MAP_SHARED, fd, (off_t)base);
  if (p == MAP_FAILED)
    return NULL;
  return p + off;
}

int main(int argc, char **argv)
{
  const char *card = NULL;
  uint64_t regs_phys = 0xB0000000u;
  unsigned width = 1280, height = 720, seconds = 30;
  unsigned mode_w = 0, mode_h = 0, mode_r = 0;
  int bars = 0;

  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--card") && i + 1 < argc) {
      card = argv[++i];
    } else if (!strcmp(argv[i], "--regs") && i + 1 < argc) {
      regs_phys = strtoull(argv[++i], NULL, 0);
    } else if (!strcmp(argv[i], "--width") && i + 1 < argc) {
      width = (unsigned)strtoul(argv[++i], NULL, 0);
    } else if (!strcmp(argv[i], "--height") && i + 1 < argc) {
      height = (unsigned)strtoul(argv[++i], NULL, 0);
    } else if (!strcmp(argv[i], "--mode") && i + 1 < argc) {
      if (sscanf(argv[++i], "%ux%u@%u", &mode_w, &mode_h, &mode_r) < 2) {
        fprintf(stderr, "gs_drmshow: --mode needs WxH or WxH@R\n");
        return 1;
      }
    } else if (!strcmp(argv[i], "--bars")) {
      bars = 1;
    } else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) {
      seconds = (unsigned)strtoul(argv[++i], NULL, 0);
    } else {
      fprintf(stderr, "usage: gs_drmshow [--card PATH] [--regs ADDR] [--width W] [--height H] [--seconds N] [--bars] "
                      "[--mode WxH[@R]]\n");
      return 1;
    }
  }

  /* registers */
  int mfd = open("/dev/mem", O_RDONLY | O_SYNC | O_CLOEXEC);
  if (mfd < 0) {
    perror("gs_drmshow: /dev/mem");
    return 3;
  }
  volatile uint32_t *regs = map_phys(mfd, regs_phys, 0x1000);
  if (!regs) {
    perror("gs_drmshow: map of the registers");
    return 3;
  }
  if (regs[0] != GS_REGS_ID_VALUE) {
    fprintf(stderr, "gs_drmshow: ID register 0x%08x, expected 0x%08x\n", regs[0], GS_REGS_ID_VALUE);
    return 3;
  }

  /* the mode: --mode, else the PS2 mode of DISP_CTRL */
  if (mode_w == 0) {
    uint32_t dc = regs[GS_REGS_OFF_DISP_CTRL / 4];
    int pal = !(dc & GS_REGS_DISP_CTRL_TV) || (dc & GS_REGS_DISP_CTRL_PAL);
    mode_w = pal ? 720 : 640;
    mode_h = pal ? 576 : 480;
    mode_r = pal ? 50 : 60;
  }
  gs_drm_t gs;
  if (gs_drm_find(&gs, card, mode_w, mode_h, mode_r, stderr) != 0)
    return 2;
  const struct drm_mode_modeinfo *mode = &gs.mode;

  /* dumb buffer of the mode size, frame buffer object, map */
  struct drm_mode_create_dumb cd = { .height = mode->vdisplay, .width = mode->hdisplay, .bpp = 32 };
  if (ioctl(gs.fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) != 0) {
    perror("gs_drmshow: CREATE_DUMB");
    return 3;
  }
  struct drm_mode_fb_cmd fbc = { .width = mode->hdisplay, .height = mode->vdisplay, .pitch = cd.pitch,
                                 .bpp = 32, .depth = 24, .handle = cd.handle };
  if (ioctl(gs.fd, DRM_IOCTL_MODE_ADDFB, &fbc) != 0) {
    perror("gs_drmshow: ADDFB");
    return 3;
  }
  struct drm_mode_map_dumb md = { .handle = cd.handle };
  if (ioctl(gs.fd, DRM_IOCTL_MODE_MAP_DUMB, &md) != 0) {
    perror("gs_drmshow: MAP_DUMB");
    return 3;
  }
  uint8_t *dst = mmap(NULL, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, gs.fd, (off_t)md.offset);
  if (dst == MAP_FAILED) {
    perror("gs_drmshow: mmap of the dumb buffer");
    return 3;
  }
  memset(dst, 0, cd.size);
  if (bars) {
    static const uint32_t col[8] = { 0xFFFFFF, 0xFFFF00, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, 0x0000FF, 0x000000 };
    for (unsigned y = 0; y < mode->vdisplay; y++)
      for (unsigned x = 0; x < mode->hdisplay; x++)
        ((uint32_t *)(dst + (size_t)y * cd.pitch))[x] = col[x * 8u / mode->hdisplay];
  }

  size_t gs_size = (size_t)width * height * 4u;
  uint32_t base[2] = { regs[GS_REGS_OFF_FB_BASE0 / 4], regs[GS_REGS_OFF_FB_BASE1 / 4] };
  volatile uint32_t *src[2];
  for (int b = 0; b < 2; b++) {
    src[b] = map_phys(mfd, base[b], gs_size);
    if (!src[b]) {
      perror("gs_drmshow: map of a GS frame buffer");
      return 3;
    }
  }
  if (gs_drm_set(&gs, fbc.fb_id, 0, 0, stderr) != 0)
    return 3;
  printf("gs_drmshow: %s connector %u crtc %u mode %ux%u@%u, GS buffers 0x%08x 0x%08x (%ux%u)\n", gs.path, gs.conn_id,
         gs.crtc_id, mode->hdisplay, mode->vdisplay, mode->vrefresh, base[0], base[1], width, height);
  fflush(stdout);

  signal(SIGINT, on_signal);
  signal(SIGTERM, on_signal);
  /* center of the GS buffer at the center of the mode */
  unsigned rows = height < mode->vdisplay ? height : mode->vdisplay;
  unsigned cols = width < mode->hdisplay ? width : mode->hdisplay;
  unsigned sx = (width - cols) / 2, sy = (height - rows) / 2;
  unsigned dx = (mode->hdisplay - cols) / 2, dy = (mode->vdisplay - rows) / 2;
  struct timespec t0, t;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  unsigned copies = 0;
  while (!g_stop) {
    if (!bars) {
      int front = (regs[GS_REGS_OFF_FB_STATUS / 4] & GS_REGS_FB_STATUS_FRONT) ? 1 : 0;
      volatile uint32_t *s = src[front];
      for (unsigned y = 0; y < rows; y++) {
        uint32_t *d = (uint32_t *)(dst + (size_t)(y + dy) * cd.pitch) + dx;
        volatile uint32_t *r = s + (size_t)(y + sy) * width + sx;
        for (unsigned x = 0; x < cols; x++)
          d[x] = r[x];
      }
      copies++;
    }
    clock_gettime(CLOCK_MONOTONIC, &t);
    if (seconds && (unsigned)(t.tv_sec - t0.tv_sec) >= seconds)
      break;
    usleep(100000);
  }
  printf("gs_drmshow: %u copies, end\n", copies);
  gs_drm_close(&gs);
  return 0;
}
