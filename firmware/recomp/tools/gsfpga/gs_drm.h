/*
 * Title   : DRM output of the FPGA GS on the HDMI output (shared by gs_drmshow and gsfpga_play)
 * File    : gs_drm.h
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 * License : MIT
 *
 * Description:
 * The module uses only the ioctls of the kernel headers (no libdrm).
 *   gs_drm_find   opens the DRM device with a connected connector and selects the mode and the CRTC.
 *   gs_drm_live   makes one dumb buffer of W x 2H for the two GS buffers, two frame buffers in it, and
 *                 sets the mode. The physical address (gs->addr) comes from debugfs. The GS writes into
 *                 the buffers (FB_BASE0 = addr, FB_BASE1 = addr + W * 4 * H).
 *   gs_drm_flip   asks for a page flip to buffer 0 or 1 (no wait). The flip occurs at the next vblank.
 *   gs_drm_wait   waits for the open flip. Without an open flip it waits for one vblank.
 *   gs_drm_clear_border  writes black into the border of a picture of w x h in both buffers. gs_fbout
 *                 does not write the border (old pixels of a larger picture stay). Use it at each change of
 *                 the picture size.
 * Sync rule (KNOWLEDGE K69): start the next GS frame only after gs_drm_wait. Then the display does not
 * show the buffer that the GS writes.
 *
 * Copyright (c) 2026 by OHRZ
 */
#ifndef GS_DRM_H
#define GS_DRM_H

#include <drm/drm_mode.h>
#include <stdint.h>
#include <stdio.h>

typedef struct gs_drm {
  int fd;
  char path[64];
  unsigned minor;
  uint32_t conn_id, crtc_id;
  unsigned pipe;                 /* index of the CRTC (for the vblank wait) */
  struct drm_mode_modeinfo mode;
  /* live buffers */
  uint32_t fb[2];
  uint32_t width, height, pitch; /* size of one GS buffer */
  uint64_t addr;                 /* physical address of buffer 0 */
  uint8_t *map;                  /* map of the dumb buffer (both buffers), NULL without live buffers */
  size_t map_size;
  int pending;                   /* a flip is open */
  int shown;                     /* buffer on the display */
  unsigned flips, waits, vblank_waits, errors;
} gs_drm_t;

/* Open card (NULL: the first of card0 to card3 with a connected connector) and select the mode
 * mode_w x mode_h at mode_r Hz (mode_r 0: any rate). Without the mode: the first (preferred) mode.
 * Returns 0 or -1 (a message on err). */
int gs_drm_find(gs_drm_t *gs, const char *card, unsigned mode_w, unsigned mode_h, unsigned mode_r, FILE *err);

/* Set the mode with a frame buffer (SETCRTC) at the offset x, y of the frame buffer. Returns 0 or -1. */
int gs_drm_set(gs_drm_t *gs, uint32_t fb_id, unsigned x, unsigned y, FILE *err);

/* Make the live buffers for a GS buffer of width x height and show buffer 0 (center of the buffer at the
 * center of the mode). Returns 0 or -1. */
int gs_drm_live(gs_drm_t *gs, unsigned width, unsigned height, FILE *err);

/* Ask for a flip to buffer front (0 or 1). Does nothing if the buffer is on the display. Returns 0 or -1. */
int gs_drm_flip(gs_drm_t *gs, unsigned front);

/* Wait for the open flip, or for one vblank. timeout_ms 0: no limit. Returns 0 or -1. */
int gs_drm_wait(gs_drm_t *gs, unsigned timeout_ms);

/* Black border for a picture of pic_w x pic_h in both live buffers. The placement is the placement of gs_fbout
 * with H_REP = V_REP = 1: centre of the buffer, the x offset a multiple of 4 pixels. The pixels of the picture
 * do not change. Thus the call can come while gs_fbout writes a picture of this size. */
void gs_drm_clear_border(gs_drm_t *gs, unsigned pic_w, unsigned pic_h);

void gs_drm_close(gs_drm_t *gs);

#endif /* GS_DRM_H */
