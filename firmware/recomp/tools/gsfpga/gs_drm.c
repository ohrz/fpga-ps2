/*
 * Title   : DRM output of the FPGA GS on the HDMI output (shared by gs_drmshow and gsfpga_play)
 * File    : gs_drm.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 * License : MIT
 *
 * Description:
 * See gs_drm.h. The physical address of a dumb buffer is the line "dma_addr=" of the frame buffer in
 * /sys/kernel/debug/dri/<minor>/framebuffer (GEM DMA helper of xlnx-drm). The CMA area of the board is
 * below 2 GB, thus the 32-bit AXI masters of the GS reach it (KNOWLEDGE K69).
 *
 * Copyright (c) 2026 by OHRZ
 */
#define _GNU_SOURCE
#include "gs_drm.h"

#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static int xioctl(int fd, unsigned long req, void *arg)
{
  int r;
  do {
    r = ioctl(fd, req, arg);
  } while (r == -1 && (errno == EINTR || errno == EAGAIN));
  return r;
}

int gs_drm_find(gs_drm_t *gs, const char *card, unsigned mode_w, unsigned mode_h, unsigned mode_r, FILE *err)
{
  struct drm_mode_card_res res;
  uint32_t conn_ids[16], crtc_ids[16], enc_ids[16], fb_ids[16], conn_encs[16];
  struct drm_mode_get_connector conn;
  struct drm_mode_modeinfo modes[64];
  int found = 0;

  memset(gs, 0, sizeof *gs);
  gs->fd = -1;
  for (int c = 0; c < 4 && !found; c++) {
    if (card)
      snprintf(gs->path, sizeof gs->path, "%s", card);
    else
      snprintf(gs->path, sizeof gs->path, "/dev/dri/card%d", c);
    gs->fd = open(gs->path, O_RDWR | O_CLOEXEC);
    if (gs->fd >= 0) {
      memset(&res, 0, sizeof res);
      if (xioctl(gs->fd, DRM_IOCTL_MODE_GETRESOURCES, &res) == 0 && res.count_connectors > 0 && res.count_crtcs > 0 &&
          res.count_connectors <= 16 && res.count_crtcs <= 16 && res.count_encoders <= 16 && res.count_fbs <= 16) {
        res.connector_id_ptr = (uintptr_t)conn_ids;
        res.crtc_id_ptr = (uintptr_t)crtc_ids;
        res.encoder_id_ptr = (uintptr_t)enc_ids;
        res.fb_id_ptr = (uintptr_t)fb_ids;
        if (xioctl(gs->fd, DRM_IOCTL_MODE_GETRESOURCES, &res) == 0) {
          for (unsigned k = 0; k < res.count_connectors && !found; k++) {
            memset(&conn, 0, sizeof conn);
            conn.connector_id = conn_ids[k];
            if (xioctl(gs->fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn) != 0)
              continue;
            if (conn.connection != 1 || conn.count_modes == 0 || conn.count_modes > 64 || conn.count_encoders > 16)
              continue;
            conn.modes_ptr = (uintptr_t)modes;
            conn.encoders_ptr = (uintptr_t)conn_encs;
            conn.count_props = 0;
            if (xioctl(gs->fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn) == 0)
              found = 1;
          }
        }
      }
      if (!found) {
        close(gs->fd);
        gs->fd = -1;
      }
    }
    if (card)
      break;
  }
  if (!found) {
    fprintf(err, "gs_drm: no DRM device with a connected connector\n");
    return -1;
  }
  sscanf(gs->path, "/dev/dri/card%u", &gs->minor);
  gs->conn_id = conn.connector_id;

  gs->mode = modes[0];
  for (unsigned k = 0; k < conn.count_modes; k++) {
    if (modes[k].hdisplay == mode_w && modes[k].vdisplay == mode_h && (mode_r == 0 || modes[k].vrefresh == mode_r) &&
        !(modes[k].flags & DRM_MODE_FLAG_INTERLACE)) {
      gs->mode = modes[k];
      break;
    }
  }

  struct drm_mode_get_encoder enc;
  memset(&enc, 0, sizeof enc);
  enc.encoder_id = conn.encoder_id ? conn.encoder_id : conn_encs[0];
  if (xioctl(gs->fd, DRM_IOCTL_MODE_GETENCODER, &enc) == 0) {
    gs->crtc_id = enc.crtc_id;
    for (unsigned k = 0; k < res.count_crtcs && gs->crtc_id == 0; k++)
      if (enc.possible_crtcs & (1u << k))
        gs->crtc_id = crtc_ids[k];
  }
  if (gs->crtc_id == 0) {
    fprintf(err, "gs_drm: no CRTC for connector %u\n", gs->conn_id);
    gs_drm_close(gs);
    return -1;
  }
  for (unsigned k = 0; k < res.count_crtcs; k++)
    if (crtc_ids[k] == gs->crtc_id)
      gs->pipe = k;
  if (xioctl(gs->fd, DRM_IOCTL_SET_MASTER, NULL) != 0)
    fprintf(err, "gs_drm: SET_MASTER: %s (continue)\n", strerror(errno));
  return 0;
}

int gs_drm_set(gs_drm_t *gs, uint32_t fb_id, unsigned x, unsigned y, FILE *err)
{
  struct drm_mode_crtc sc;
  memset(&sc, 0, sizeof sc);
  sc.crtc_id = gs->crtc_id;
  sc.fb_id = fb_id;
  sc.x = x;
  sc.y = y;
  sc.set_connectors_ptr = (uintptr_t)&gs->conn_id;
  sc.count_connectors = 1;
  sc.mode = gs->mode;
  sc.mode_valid = 1;
  if (xioctl(gs->fd, DRM_IOCTL_MODE_SETCRTC, &sc) != 0) {
    fprintf(err, "gs_drm: SETCRTC: %s\n", strerror(errno));
    return -1;
  }
  return 0;
}

/* physical address of the first object of a frame buffer (debugfs, line "dma_addr=") */
static uint64_t fb_dma_addr(unsigned minor, uint32_t fb_id)
{
  char name[96], line[256], head[48];
  snprintf(name, sizeof name, "/sys/kernel/debug/dri/%u/framebuffer", minor);
  snprintf(head, sizeof head, "framebuffer[%u]:", fb_id);
  FILE *f = fopen(name, "r");
  if (!f)
    return 0;
  int in_fb = 0;
  uint64_t addr = 0;
  while (fgets(line, sizeof line, f)) {
    if (!strncmp(line, "framebuffer[", 12))
      in_fb = !strncmp(line, head, strlen(head));
    char *p = strstr(line, "dma_addr=");
    if (in_fb && p) {
      addr = strtoull(p + 9, NULL, 16);
      break;
    }
  }
  fclose(f);
  return addr;
}

int gs_drm_live(gs_drm_t *gs, unsigned width, unsigned height, FILE *err)
{
  if (gs->mode.hdisplay > width || gs->mode.vdisplay > height) {
    fprintf(err, "gs_drm: the live buffers need a mode of %ux%u or less (mode %ux%u)\n", width, height,
            gs->mode.hdisplay, gs->mode.vdisplay);
    return -1;
  }
  struct drm_mode_create_dumb cd = { .height = 2u * height, .width = width, .bpp = 32 };
  if (xioctl(gs->fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) != 0) {
    fprintf(err, "gs_drm: CREATE_DUMB: %s\n", strerror(errno));
    return -1;
  }
  if (cd.pitch != width * 4u) {
    fprintf(err, "gs_drm: pitch %u of the dumb buffer, the GS needs %u\n", cd.pitch, width * 4u);
    return -1;
  }
  for (int b = 0; b < 2; b++) {
    struct drm_mode_fb_cmd2 f2;
    memset(&f2, 0, sizeof f2);
    f2.width = width;
    f2.height = height;
    f2.pixel_format = DRM_FORMAT_XRGB8888;
    f2.handles[0] = cd.handle;
    f2.pitches[0] = cd.pitch;
    f2.offsets[0] = (uint32_t)b * cd.pitch * height;
    if (xioctl(gs->fd, DRM_IOCTL_MODE_ADDFB2, &f2) != 0) {
      fprintf(err, "gs_drm: ADDFB2: %s\n", strerror(errno));
      return -1;
    }
    gs->fb[b] = f2.fb_id;
  }
  struct drm_mode_map_dumb md = { .handle = cd.handle };
  if (xioctl(gs->fd, DRM_IOCTL_MODE_MAP_DUMB, &md) != 0) {
    fprintf(err, "gs_drm: MAP_DUMB: %s\n", strerror(errno));
    return -1;
  }
  uint8_t *p = mmap(NULL, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, gs->fd, (off_t)md.offset);
  if (p == MAP_FAILED) {
    fprintf(err, "gs_drm: mmap of the dumb buffer: %s\n", strerror(errno));
    return -1;
  }
  memset(p, 0, cd.size);
  gs->map = p;
  gs->map_size = cd.size;
  gs->width = width;
  gs->height = height;
  gs->pitch = cd.pitch;
  gs->addr = fb_dma_addr(gs->minor, gs->fb[0]);
  if (gs->addr == 0 || gs->addr % 4096u != 0 || gs->addr + cd.size > 0x80000000ull) {
    fprintf(err, "gs_drm: no usable dma_addr of frame buffer %u (0x%llx, debugfs mounted?)\n", gs->fb[0],
            (unsigned long long)gs->addr);
    return -1;
  }
  if (gs_drm_set(gs, gs->fb[0], (width - gs->mode.hdisplay) / 2u, (height - gs->mode.vdisplay) / 2u, err) != 0)
    return -1;
  gs->shown = 0;
  gs->pending = 0;
  return 0;
}

int gs_drm_flip(gs_drm_t *gs, unsigned front)
{
  front &= 1u;
  if (gs->pending || (int)front == gs->shown)
    return 0;
  struct drm_mode_crtc_page_flip pf = { .crtc_id = gs->crtc_id, .fb_id = gs->fb[front],
                                        .flags = DRM_MODE_PAGE_FLIP_EVENT, .user_data = front };
  if (xioctl(gs->fd, DRM_IOCTL_MODE_PAGE_FLIP, &pf) != 0) {
    gs->errors++;
    return -1;
  }
  gs->pending = 1;
  gs->flips++;
  return 0;
}

int gs_drm_wait(gs_drm_t *gs, unsigned timeout_ms)
{
  if (!gs->pending) {
    union drm_wait_vblank vb;
    memset(&vb, 0, sizeof vb);
    vb.request.type = (enum drm_vblank_seq_type)(_DRM_VBLANK_RELATIVE |
                                                 ((gs->pipe << _DRM_VBLANK_HIGH_CRTC_SHIFT) & _DRM_VBLANK_HIGH_CRTC_MASK));
    vb.request.sequence = 1;
    gs->vblank_waits++;
    if (xioctl(gs->fd, DRM_IOCTL_WAIT_VBLANK, &vb) != 0) {
      gs->errors++;
      return -1;
    }
    return 0;
  }
  /* A signal (for example SIGPROF of a sampler) stops poll() with EINTR. Then wait again for the remaining time. */
  struct timespec t0;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  int r;
  for (;;) {
    int left = -1;
    if (timeout_ms) {
      struct timespec t1;
      clock_gettime(CLOCK_MONOTONIC, &t1);
      long spent = (long)(t1.tv_sec - t0.tv_sec) * 1000L + (t1.tv_nsec - t0.tv_nsec) / 1000000L;
      left = spent >= (long)timeout_ms ? 0 : (int)((long)timeout_ms - spent);
    }
    struct pollfd pfd = { .fd = gs->fd, .events = POLLIN };
    r = poll(&pfd, 1, left);
    if (r >= 0 || errno != EINTR)
      break;
  }
  if (r <= 0) {
    gs->errors++;
    return -1;
  }
  char buf[1024];
  ssize_t n = read(gs->fd, buf, sizeof buf);
  for (ssize_t o = 0; o + (ssize_t)sizeof(struct drm_event) <= n;) {
    struct drm_event *e = (struct drm_event *)(buf + o);
    if (e->type == DRM_EVENT_FLIP_COMPLETE && o + (ssize_t)sizeof(struct drm_event_vblank) <= n) {
      struct drm_event_vblank *v = (struct drm_event_vblank *)e;
      gs->shown = (int)(v->user_data & 1u);
      gs->pending = 0;
    }
    if (e->length == 0)
      break;
    o += e->length;
  }
  gs->waits++;
  return gs->pending ? -1 : 0;
}

void gs_drm_clear_border(gs_drm_t *gs, unsigned pic_w, unsigned pic_h)
{
  if (gs->map == NULL)
    return;
  const unsigned W = gs->width, H = gs->height;
  const unsigned w = pic_w < W ? pic_w : W, h = pic_h < H ? pic_h : H;
  const unsigned x0 = pic_w >= W ? 0u : (W - pic_w) / 2u / 4u * 4u, y0 = pic_h >= H ? 0u : (H - pic_h) / 2u;
  for (unsigned b = 0; b < 2; b++) {
    uint8_t *buf = gs->map + (size_t)b * gs->pitch * H;
    for (unsigned y = 0; y < H; y++) {
      uint8_t *row = buf + (size_t)y * gs->pitch;
      if (y < y0 || y >= y0 + h) {
        memset(row, 0, (size_t)W * 4u);
        continue;
      }
      memset(row, 0, (size_t)x0 * 4u);
      memset(row + (size_t)(x0 + w) * 4u, 0, (size_t)(W - x0 - w) * 4u);
    }
  }
}

void gs_drm_close(gs_drm_t *gs)
{
  if (gs->map != NULL)
    munmap(gs->map, gs->map_size);
  gs->map = NULL;
  if (gs->fd >= 0)
    close(gs->fd);
  gs->fd = -1;
}
