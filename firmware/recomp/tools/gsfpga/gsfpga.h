/*
 * Title   : User-space library for the FPGA GS (UIO or /dev/mem)
 * File    : gsfpga.h
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * A Linux program on the ZCU106 uses this library to drive the FPGA GS (gs_top).
 * The library does what the AXI4-Lite driver of gs_top_tb.vhd does:
 *   - check the ID, reset the register block
 *   - configure the GIF ring and write GIF packets into it
 *   - configure the two frame buffers, start a frame, wait for it
 *   - read and write the privileged GS registers (64-bit pairs)
 *   - flush the GS memory cache to DDR, fill the GS memory with zero
 * Offsets and bits come from gs_regs.h only. The library has no board address.
 * The caller gives each address as a parameter.
 *
 * Register access: the library reads and writes the registers through a small
 * table of functions (gsfpga_ops_t). gsfpga_open_uio and gsfpga_open_devmem fill
 * the table with a memory-mapped backend. gsfpga_open_ops takes the table from the
 * caller. The host test uses it to connect a model of the register block.
 *
 * Memory: the GIF ring and the frame buffers are in reserved DDR memory. The
 * caller gives each region as a physical address (the address that the PL sees),
 * a size and a map in this process. gsfpga_region_map makes the map with /dev/mem or
 * with a device path (for example a udmabuf device).
 *
 * Rules for the caller:
 *   - Call the functions of one handle from one thread only.
 *   - Do not copy a handle after gsfpga_open_*. The handle holds pointers to itself.
 *   - A function that has a timeout parameter waits at most that time in
 *     microseconds. The value 0 means one try without a wait.
 *   - The library never calls exit(). Each function returns GSFPGA_OK or an error
 *     code (a negative value). A system call that fails gives GSFPGA_E_OPEN
 *     and keeps errno.
 */
#ifndef GSFPGA_H
#define GSFPGA_H

#include <stddef.h>
#include <stdint.h>

#include "gs_regs.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Size of the register block (4 KiB, K58). gs_regs.h has no define for it. */
#ifndef GS_REGS_BLOCK_SIZE
#define GS_REGS_BLOCK_SIZE 0x1000u
#endif

/* A GIF quadword has 16 bytes. The ring base, the ring size and the pointers are multiples of it (gs_gifdma). */
#define GSFPGA_QW_BYTES      16u
/* The frame buffer bases and the stride are multiples of 16 bytes (gs_fbout). */
#define GSFPGA_FB_ALIGN      16u
/* One pixel has 4 bytes (XRGB8888). */
#define GSFPGA_PIXEL_BYTES   4u
/* Number of frame buffers (double buffer of gs_fbout). */
#define GSFPGA_FB_COUNT      2u
/* The width of a frame buffer row is a multiple of 4 pixels (gs_fbout). */
#define GSFPGA_FB_WIDTH_STEP 4u

/* Error codes. All codes are negative. */
enum {
  GSFPGA_OK           = 0,
  GSFPGA_E_INVAL      = -1,  /* bad parameter */
  GSFPGA_E_OPEN       = -2,  /* open or mmap failed (errno has the reason) */
  GSFPGA_E_ID         = -3,  /* the ID register has a wrong value */
  GSFPGA_E_TIMEOUT    = -4,  /* the time is over */
  GSFPGA_E_RANGE      = -5,  /* an address or a size does not fit */
  GSFPGA_E_GIF        = -6,  /* GIF_STATUS has the ERROR bit */
  GSFPGA_E_MEM        = -7,  /* MEM_STATUS has the ERROR bit (clear it with gsfpga_mem_error_clear) */
  GSFPGA_E_FRAME_DROP = -8,  /* the hardware dropped the frame */
  GSFPGA_E_STATE      = -9,  /* the function is not allowed in this state */
  GSFPGA_E_HW         = -10, /* a register has a value that the hardware cannot give */
  GSFPGA_E_IRQ        = -11  /* the interrupt backend failed */
};

/* A short text for an error code. The pointer is always valid. */
const char *gsfpga_strerror(int code);

/* Bit flags of gsfpga_region_map. */
#define GSFPGA_MAP_CACHED 1u /* the map is cached. The library cleans the cache lines (aarch64 only) */

/*
 * Register access backend. read32 and write32 are required. All offsets are byte
 * offsets in the register block. Each other member can be NULL.
 *   delay_us   wait for some microseconds (default: nanosleep)
 *   now_us     a monotonic time in microseconds (default: CLOCK_MONOTONIC)
 *   irq_wait   wait for an interrupt at most timeout_us. Return 0 for an
 *              interrupt, GSFPGA_E_TIMEOUT for a timeout, or another error code.
 *              The function can return 0 without a cause (a spurious wake).
 *              NULL means: the library polls IRQ_STATUS.
 *   irq_rearm  enable the interrupt line again (UIO: write 1 to the device)
 *   close      release the backend (called by gsfpga_close)
 */
typedef struct gsfpga_ops {
  uint32_t (*read32)(void *ctx, uint32_t off);
  void (*write32)(void *ctx, uint32_t off, uint32_t value);
  void (*delay_us)(void *ctx, uint32_t us);
  uint64_t (*now_us)(void *ctx);
  int (*irq_wait)(void *ctx, uint32_t timeout_us);
  int (*irq_rearm)(void *ctx);
  void (*close)(void *ctx);
} gsfpga_ops_t;

/* A region of reserved memory. */
typedef struct gsfpga_region {
  uint64_t phys;  /* physical address as the PL sees it */
  size_t size;    /* size in bytes */
  void *virt;     /* address in this process (the map of phys) */
  unsigned flags; /* GSFPGA_MAP_* */
  /* private */
  void *map_base;
  size_t map_len;
} gsfpga_region_t;

/* Description of the two frame buffers. The buffers are in one region. */
typedef struct gsfpga_fb_cfg {
  const gsfpga_region_t *region;
  uint32_t offset[GSFPGA_FB_COUNT]; /* byte offset of each buffer in the region */
  uint32_t width;                   /* pixels in a row (FB_W of gs_fbout) */
  uint32_t height;                  /* rows (FB_H of gs_fbout) */
  uint32_t stride_bytes;            /* bytes from row to row (STRIDE_BYTES of gs_fbout) */
} gsfpga_fb_cfg_t;

/* Privileged GS registers (64-bit pairs). Offsets come from gs_regs.h. */
typedef enum gsfpga_priv_reg {
  GSFPGA_PRIV_PMODE,
  GSFPGA_PRIV_SMODE1,
  GSFPGA_PRIV_SMODE2,
  GSFPGA_PRIV_SRFSH,
  GSFPGA_PRIV_SYNCH1,
  GSFPGA_PRIV_SYNCH2,
  GSFPGA_PRIV_SYNCV,
  GSFPGA_PRIV_DISPFB1,
  GSFPGA_PRIV_DISPLAY1,
  GSFPGA_PRIV_DISPFB2,
  GSFPGA_PRIV_DISPLAY2,
  GSFPGA_PRIV_EXTBUF,
  GSFPGA_PRIV_EXTDATA,
  GSFPGA_PRIV_EXTWRITE,
  GSFPGA_PRIV_BGCOLOR,
  GSFPGA_PRIV_CSR, /* read only here: use gsfpga_csr_clear and gsfpga_gs_reset to write */
  GSFPGA_PRIV_IMR,
  GSFPGA_PRIV_BUSDIR,
  GSFPGA_PRIV_SIGLBLID,
  GSFPGA_PRIV_COUNT
} gsfpga_priv_reg_t;

/* Display flags for gsfpga_disp_config. The START bit is not a flag: use gsfpga_disp_start. */
#define GSFPGA_DISP_FLAGS_MASK                                                                    \
  (GS_REGS_DISP_CTRL_TV | GS_REGS_DISP_CTRL_PAL | GS_REGS_DISP_CTRL_AUTO | GS_REGS_DISP_CTRL_EXT_VSYNC)

/* The state of one FPGA GS. Fields have no public use. */
typedef struct gsfpga {
  unsigned magic;
  gsfpga_ops_t ops;
  void *ctx;
  /* memory-mapped backend (gsfpga_open_uio and gsfpga_open_devmem) */
  int mm_fd;
  void *mm_base;
  size_t mm_len;
  volatile uint8_t *mm_regs;
  /* common state */
  uint32_t id;
  uint32_t poll_us;
  int irq_armed;
  uint32_t irq_enable; /* copy of IRQ_ENABLE */
  uint32_t disp_ctrl;  /* copy of DISP_CTRL without START */
  /* GIF ring */
  int gif_on;
  uint8_t *gif_virt;
  unsigned gif_flags;
  uint32_t gif_rq;   /* ring size in quadwords */
  uint32_t gif_wr;   /* write index in quadwords */
  uint32_t gif_rd;   /* read index at the last read of GIF_RD_PTR */
  /* frame buffers */
  int fb_ok;
  uint8_t *fb_virt[GSFPGA_FB_COUNT];
  uint64_t fb_phys[GSFPGA_FB_COUNT];
  uint32_t fb_width, fb_height, fb_stride;
} gsfpga_t;

/* ------------------------------------------------------------------------- */
/* Open and close                                                            */
/* ------------------------------------------------------------------------- */

/*
 * Open the register block through a UIO device (for example /dev/uio0). map_index
 * is the number of the UIO map (offset map_index * page size in mmap). map_size 0
 * means GS_REGS_BLOCK_SIZE. The block must be page aligned (Xilinx UIO: yes).
 * The device also gives the interrupt (poll and read, then write 1 to enable).
 * The function checks the ID register. On an error the function releases all
 * resources and the handle has no use.
 */
int gsfpga_open_uio(gsfpga_t *dev, const char *uio_path, unsigned map_index, size_t map_size);

/*
 * Open the register block with a physical address. mem_path NULL means /dev/mem.
 * Another path (a file, a device) is mapped with the offset phys. phys must be a multiple of 4.
 * size 0 means GS_REGS_BLOCK_SIZE. This backend has no interrupt: the library polls IRQ_STATUS.
 */
int gsfpga_open_devmem(gsfpga_t *dev, const char *mem_path, uint64_t phys, size_t size);

/*
 * Use a backend of the caller (a model in a test). The function copies the table.
 * It checks the ID register. On an error (GSFPGA_E_ID) the caller keeps the
 * backend. The library does not call ops->close then.
 */
int gsfpga_open_ops(gsfpga_t *dev, const gsfpga_ops_t *ops, void *ctx);

/* Release the handle and call ops->close. A zeroed handle and a handle of a failed open are allowed. */
void gsfpga_close(gsfpga_t *dev);

/* The ID value that the open function read. */
uint32_t gsfpga_id(const gsfpga_t *dev);

/* Set the step of the poll loops in microseconds (default 20). The value 0 gives the default. */
int gsfpga_set_poll_us(gsfpga_t *dev, uint32_t poll_us);

/* ------------------------------------------------------------------------- */
/* Memory regions                                                            */
/* ------------------------------------------------------------------------- */

/*
 * Map a region of reserved memory. path NULL: /dev/mem, the offset in the file is phys.
 * path not NULL (a udmabuf device): the offset in the file is 0 and phys is the
 * address that the PL uses (the caller reads it from sysfs). Without
 * GSFPGA_MAP_CACHED the file is opened with O_SYNC (uncached or write-combine).
 */
int gsfpga_region_map(gsfpga_region_t *region, const char *path, uint64_t phys, size_t size, unsigned flags);

/* Describe memory that the caller mapped already. The library does not unmap it. */
void gsfpga_region_init(gsfpga_region_t *region, void *virt, uint64_t phys, size_t size, unsigned flags);

/* Unmap a region that gsfpga_region_map made. Other regions are not changed. */
void gsfpga_region_unmap(gsfpga_region_t *region);

/*
 * Cache maintenance for a cached map (aarch64: dc cvac or dc civac, other CPU: a barrier).
 * The first function writes the data back. The second function writes the data back and drops
 * the lines. EL0 may not use dc ivac, thus the second function cleans first.
 */
void gsfpga_cache_clean(const void *addr, size_t len);
void gsfpga_cache_clean_inval(const void *addr, size_t len);

/* ------------------------------------------------------------------------- */
/* Raw registers                                                             */
/* ------------------------------------------------------------------------- */

int gsfpga_reg_read(gsfpga_t *dev, uint32_t off, uint32_t *value);
int gsfpga_reg_write(gsfpga_t *dev, uint32_t off, uint32_t value);

/*
 * Reset. The steps are:
 *   1. Stop the GIF ring (GIF_CTRL 0, wait for idle).
 *   2. Clear IRQ_ENABLE, the W1C bits of IRQ_STATUS, and FLUSH_DONE, ERROR and CLEAR_DONE of MEM_STATUS.
 *   3. Clear DISP_CTRL.
 *   4. Write the CSR RESET bit (GS reset pulse). It clears the CSR events.
 *   5. Write the reset value of IMR.
 * The library forgets the ring and the frame buffers. The FB_BASE registers keep their
 * values, but gsfpga_fb_setup is necessary again. The function does all steps and
 * returns the first error. The other privileged registers keep their values.
 */
int gsfpga_reset(gsfpga_t *dev, uint32_t timeout_us);

/* Write the CSR RESET bit only (GS reset pulse). */
int gsfpga_gs_reset(gsfpga_t *dev);

/* ------------------------------------------------------------------------- */
/* GIF ring                                                                  */
/* ------------------------------------------------------------------------- */

/*
 * Configure the GIF ring in a region and start the transfer. The ring is the byte range
 * [offset, offset + size_bytes) of the region. offset and size_bytes are multiples of 16.
 * size_bytes is at least 32. The ring holds size_bytes / 16 - 1 quadwords.
 * The physical address of the ring must be below 4 GiB. The sequence is the sequence of
 * gs_top_tb: stop (GIF_CTRL 0, wait for idle), GIF_BASE, GIF_SIZE, GIF_WR_PTR 0, GIF_CTRL enable.
 * The function reads GIF_BASE and GIF_SIZE back. It returns GSFPGA_E_HW if the pointer
 * registers are too narrow. It returns GSFPGA_E_HW if GIF_RD_PTR is not 0 after the enable.
 */
int gsfpga_gif_setup(gsfpga_t *dev, const gsfpga_region_t *region, uint32_t offset, uint32_t size_bytes,
                     uint32_t timeout_us);

/* Stop the transfer: GIF_CTRL 0 and wait for idle. The ring is forgotten. GIF_RD_PTR reads 0 after it. */
int gsfpga_gif_stop(gsfpga_t *dev, uint32_t timeout_us);

/* Read GIF_RD_PTR and give the number of quadwords that the writer can write now. */
int gsfpga_gif_free(gsfpga_t *dev, uint32_t *free_qw);

/*
 * Copy nqw quadwords (16 bytes each, any alignment of the source) into the ring and move
 * GIF_WR_PTR. The writer keeps one quadword free. The writer splits a write at the ring end.
 * If the ring is full the writer waits for GIF_RD_PTR at most timeout_us. *written
 * (can be NULL) gets the number of quadwords that are in the ring and announced, also after an error.
 * Return values: GSFPGA_OK (all written), GSFPGA_E_TIMEOUT (ring full), GSFPGA_E_GIF (GIF_STATUS error),
 * GSFPGA_E_STATE (no ring), GSFPGA_E_HW (bad GIF_RD_PTR).
 */
int gsfpga_gif_write(gsfpga_t *dev, const void *qw, size_t nqw, uint32_t timeout_us, size_t *written);

/* Wait until GIF_STATUS shows idle (ring empty and core idle). GSFPGA_E_GIF if the ERROR bit is 1. */
int gsfpga_gif_wait_idle(gsfpga_t *dev, uint32_t timeout_us);

/*
 * Reset the GIF unpack state of the core (GIF_CTRL bit 1, a pulse). Use it to discard a GIF packet
 * that is not complete, for example after a program stopped in a packet. The drawing registers,
 * the GIF ring and the ENABLE bit do not change. Steps: wait at most timeout_us until GIF_STATUS
 * shows idle, then write GIF_CTRL with the ENABLE bit that GIF_CTRL has now and the UNPACK_RESET bit.
 * GSFPGA_E_TIMEOUT if the GIF does not become idle (no write). The ERROR bit of GIF_STATUS does not
 * stop the function. A bitstream without the bit ignores the write.
 */
int gsfpga_gif_unpack_reset(gsfpga_t *dev, uint32_t timeout_us);

/* ------------------------------------------------------------------------- */
/* Frame buffers and display                                                 */
/* ------------------------------------------------------------------------- */

/*
 * Write FB_BASE0 and FB_BASE1 and keep the geometry. The geometry (width, height, stride) is
 * a synthesis generic of gs_fbout and not a register. The values here must match the
 * hardware. The function checks these points:
 *   - the alignment of the offsets, the stride and the width
 *   - both buffers fit in the region and do not overlap
 *   - the physical addresses are below 4 GiB
 * The function reads FB_BASE0 and FB_BASE1 back. It does not clear the buffers: the caller
 * does it, because gs_fbout does not write the border.
 */
int gsfpga_fb_setup(gsfpga_t *dev, const gsfpga_fb_cfg_t *cfg);

/* The index (0 or 1) of the buffer with the last complete frame (FB_STATUS FRONT). */
int gsfpga_fb_front(gsfpga_t *dev, unsigned *index);

/* The number of complete frames and of dropped frames (FB_COUNT). Each can be NULL. */
int gsfpga_fb_counts(gsfpga_t *dev, uint32_t *frames, uint32_t *drops);

/* The address of buffer index in this process, or NULL (no map or no setup). */
const void *gsfpga_fb_ptr(const gsfpga_t *dev, unsigned index);

/* The physical address of buffer index. Returns GSFPGA_E_STATE before gsfpga_fb_setup. */
int gsfpga_fb_phys(const gsfpga_t *dev, unsigned index, uint64_t *phys);

/* The stride in bytes of the frame buffers, 0 before gsfpga_fb_setup. */
uint32_t gsfpga_fb_stride(const gsfpga_t *dev);

/*
 * Write DISP_CTRL without START. flags is a mix of GS_REGS_DISP_CTRL_TV, _PAL, _AUTO and
 * _EXT_VSYNC. One write sets all four bits together. EXT_VSYNC 0 selects the internal
 * vsync timer, 1 the external vsync. A change of EXT_VSYNC restarts the timer (K61).
 */
int gsfpga_disp_config(gsfpga_t *dev, uint32_t flags);

/* The flags of the last gsfpga_disp_config. */
uint32_t gsfpga_disp_flags(const gsfpga_t *dev);

/* Read DISP_STATUS BUSY. */
int gsfpga_disp_busy(gsfpga_t *dev, int *busy);

/*
 * Wait until DISP_STATUS BUSY is 0 and write DISP_CTRL with START. A start while the display
 * chain is busy gives a dropped frame. Returns GSFPGA_E_STATE before gsfpga_fb_setup.
 */
int gsfpga_disp_start(gsfpga_t *dev, uint32_t timeout_us);

/* Read VSYNC_COUNT. */
int gsfpga_vsync_count(gsfpga_t *dev, uint32_t *count);

/*
 * Performance counters (PERF_CORE and MEM_* of gs_regs, PLAN M9a). All counters are 32 bits and wrap.
 * Use the difference of two reads (gsfpga_perf_diff). Each counter is one register read, so the
 * values do not come from the same clock. Read them when the GIF data is done.
 * Index of core[]: 0 clocks, 1 busy clocks (core not idle), 2 clocks with a textured primitive that
 * waits for the overlap rule, 3 texel items with the rule, 4 textured primitives with the rule,
 * 5 textured primitives, 6 clocks with a write stall, 7 clocks with a read stall, 8 reads, 9 writes,
 * 10 pixels into the pixel path, 11 texel items, 12 clocks with a texel read that waits for an earlier write to
 * the same word (word scoreboard, PLAN M9d), 13 clocks with a texel item that waits for a free scoreboard entry.
 * 14 line fills of the texture cache, 15 clocks with a quad that waits in stage S1 of the texture cache (PLAN M9c).
 * A bitstream without the counters reads 0.
 */
#define GSFPGA_PERF_CORE_COUNT 16u
typedef struct gsfpga_perf {
  uint32_t core[GSFPGA_PERF_CORE_COUNT];
  uint32_t mem_access, mem_miss, mem_wb, mem_fill;
} gsfpga_perf_t;

/* Read all counters. */
int gsfpga_perf_read(gsfpga_t *dev, gsfpga_perf_t *perf);

/* d = b - a for each counter (modulo 2^32). */
void gsfpga_perf_diff(const gsfpga_perf_t *a, const gsfpga_perf_t *b, gsfpga_perf_t *d);

/*
 * Wait for FRAME_DONE or FRAME_DROP, clear the bit with W1C. GSFPGA_OK for a complete
 * frame, GSFPGA_E_FRAME_DROP for a dropped frame. Use it after gsfpga_disp_start or in AUTO mode.
 */
int gsfpga_frame_wait(gsfpga_t *dev, uint32_t timeout_us);

/*
 * One frame: clear old FRAME_DONE and FRAME_DROP, gsfpga_disp_start, gsfpga_frame_wait.
 * Each of the two waits takes at most timeout_us. *front (can be NULL) gets FB_STATUS FRONT
 * after the wait (also for a dropped frame, then it did not change).
 */
int gsfpga_frame_run(gsfpga_t *dev, uint32_t timeout_us, unsigned *front);

/* ------------------------------------------------------------------------- */
/* Interrupt                                                                 */
/* ------------------------------------------------------------------------- */

/* Write IRQ_ENABLE. mask is a mix of GS_REGS_IRQ_EN_*. GIF_IDLE is a level: enable it only while you wait for it. */
int gsfpga_irq_enable(gsfpga_t *dev, uint32_t mask);

/*
 * Wait until one bit of want (a mix of GS_REGS_IRQ_ST_*) is 1 in IRQ_STATUS. With an interrupt
 * backend the function sleeps in irq_wait, else it polls. *got (can be NULL) gets the bits of want
 * that were 1. The function clears the W1C bits (FRAME_DONE and FRAME_DROP) of *got, then it
 * enables the interrupt again. It does not clear a level bit (GIF_IDLE, GS_PENDING): clear its cause first,
 * for example with gsfpga_csr_clear. With an interrupt backend the function also sets the
 * IRQ_ENABLE bits of FRAME_DONE and FRAME_DROP if they are in want.
 */
int gsfpga_irq_wait(gsfpga_t *dev, uint32_t want, uint32_t timeout_us, uint32_t *got);

/* Clear FRAME_DONE and FRAME_DROP bits of IRQ_STATUS (W1C). Other bits give GSFPGA_E_INVAL. */
int gsfpga_irq_clear(gsfpga_t *dev, uint32_t mask);

/* ------------------------------------------------------------------------- */
/* Privileged GS registers                                                   */
/* ------------------------------------------------------------------------- */

/* Write a 64-bit register: the low word first, then the high word (as gs_top_tb). CSR gives GSFPGA_E_INVAL. */
int gsfpga_priv_write(gsfpga_t *dev, gsfpga_priv_reg_t reg, uint64_t value);

/* Read a 64-bit register: the low word first, then the high word. */
int gsfpga_priv_read(gsfpga_t *dev, gsfpga_priv_reg_t reg, uint64_t *value);

/* Read the low word of CSR. */
int gsfpga_csr_read(gsfpga_t *dev, uint32_t *csr);

/* Clear CSR events (W1C). events is a mix of GS_REGS_CSR_SIGNAL .. GS_REGS_CSR_EDWINT. Other bits give GSFPGA_E_INVAL. */
int gsfpga_csr_clear(gsfpga_t *dev, uint32_t events);

/* ------------------------------------------------------------------------- */
/* GS memory                                                                 */
/* ------------------------------------------------------------------------- */

/*
 * Write the GS memory cache back to DDR. Steps: wait until FLUSH_BUSY is 0, clear FLUSH_DONE, write
 * MEM_CTRL FLUSH, poll MEM_STATUS until FLUSH_DONE is 1, clear FLUSH_DONE (W1C). Each of the two
 * waits takes at most timeout_us. GSFPGA_E_TIMEOUT if FLUSH_BUSY stays 1 (no flush is started) or
 * FLUSH_DONE stays 0. GSFPGA_E_MEM if the ERROR bit is 1 after the flush. The bit is sticky in the
 * hardware: it stays 1 until gsfpga_mem_error_clear or gsfpga_reset clears it. The flush does not clear
 * it, so an error of an earlier access is not lost.
 */
int gsfpga_mem_flush(gsfpga_t *dev, uint32_t timeout_us);

/*
 * Clear the ERROR bit of MEM_STATUS (W1C, bit 1). The hardware clears the error flags of gs_memarb and
 * gs_mem. The function writes only bit 1, so FLUSH_DONE stays as it is. Then it reads MEM_STATUS.
 * GSFPGA_OK if the bit is 0. GSFPGA_E_MEM if the bit is still 1: a new error came in the same clock,
 * or the bitstream is old and has no W1C for the bit (only a reset of the hardware clears it then).
 * An error after the clear sets the bit again. Call the function after gsfpga_mem_flush gave
 * GSFPGA_E_MEM and the error is handled. gsfpga_reset also clears the bit.
 */
int gsfpga_mem_error_clear(gsfpga_t *dev);

/*
 * Fill all 4 MiB of the GS memory with zero (MEM_CTRL bit 1, a pulse). The hardware writes each
 * 32-bit word through the GS memory cache. Steps: wait until GIF_STATUS shows idle, wait until
 * CLEAR_BUSY is 0, clear CLEAR_DONE (W1C), write MEM_CTRL CLEAR, poll MEM_STATUS until CLEAR_DONE
 * is 1, clear CLEAR_DONE. Each of the three waits takes at most timeout_us. GSFPGA_E_TIMEOUT if a
 * wait is not complete (a bitstream without the clear gives this). GSFPGA_E_MEM if the ERROR bit is 1
 * after the clear. The zero words are in the cache and in DDR in different parts. Call
 * gsfpga_mem_flush before the CPU reads the GS memory in DDR. Do not write GIF data while the clear
 * runs: the core and the clear share the memory.
 */
int gsfpga_mem_clear(gsfpga_t *dev, uint32_t timeout_us);

#ifdef __cplusplus
}
#endif

#endif /* GSFPGA_H */
