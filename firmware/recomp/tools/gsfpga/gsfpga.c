/*
 * Title   : User-space library for the FPGA GS (UIO or /dev/mem)
 * File    : gsfpga.c
 * Author  : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company : OHRZ
 * Created : 2026-11-08
 *
 * Description:
 * Implementation of gsfpga.h. The register sequences follow the AXI4-Lite driver
 * procedures of firmware/recomp/hdl/gs/tb/gs_top_tb.vhd.
 *
 * Design decisions:
 *   - Each register access goes through gsfpga_ops_t. The memory-mapped backend
 *     uses volatile 32-bit accesses and the barriers below. A test connects a model.
 *   - Time: the poll loops use ops->now_us for the deadline and ops->delay_us for the
 *     wait. A model can give a virtual time, so a test is fast and has no random result.
 *   - The ring writer writes each quadword with two aligned 64-bit stores. It never
 *     calls memcpy on the ring. An unaligned access to device memory can fault on aarch64.
 *     This applies to /dev/mem of a reserved region with no-map.
 *   - Barriers: dmb oshst before each register write, dmb oshld after each register
 *     read (like writel and readl of Linux). dsb st after the ring data and before the
 *     GIF_WR_PTR write. On other CPUs the library uses __sync_synchronize.
 *   - The ring rule of gs_gifdma: the ring is empty if GIF_WR_PTR = GIF_RD_PTR. Thus
 *     the writer keeps one quadword free: free = (rd + size - wr - 1) mod size.
 *     The writer keeps the last read index of GIF_RD_PTR. The hardware only moves it
 *     forward, so the old value is a safe (low) limit of the free space. The writer
 *     reads the register again only if the old value is not enough.
 */

#define _POSIX_C_SOURCE 200809L

#include "gsfpga.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define GSFPGA_MAGIC          0x47534650u /* "GSFP" */
#define GSFPGA_POLL_US_DEFAULT 20u
#define GSFPGA_ADDR32_LIMIT   0x100000000ull /* the PL has 32-bit address registers */
#define GSFPGA_USEC_PER_SEC   1000000u
#define GSFPGA_NSEC_PER_USEC  1000u
#define GSFPGA_USEC_PER_MSEC  1000u
#define GSFPGA_WORD_BYTES     4u /* all registers have 32 bits */
#define GSFPGA_WORD_BITS      32u
#define GSFPGA_RING_MIN_QW    2u /* the ring holds size - 1 quadwords, so 2 is the least */

/* IRQ_STATUS bits with write-1-to-clear and all IRQ_STATUS bits */
#define GSFPGA_IRQ_ST_W1C  (GS_REGS_IRQ_ST_FRAME_DONE | GS_REGS_IRQ_ST_FRAME_DROP)
#define GSFPGA_IRQ_ST_ALL  (GSFPGA_IRQ_ST_W1C | GS_REGS_IRQ_ST_GIF_IDLE | GS_REGS_IRQ_ST_GS_PENDING)
/* ARM architecture: CTR_EL0 DminLine (bits 19..16) is log2 of the data cache line in words of 4 bytes */
#define GSFPGA_CTR_DMINLINE_SHIFT 16u
#define GSFPGA_CTR_DMINLINE_MASK  0xFu
#define GSFPGA_CTR_WORD_BYTES     4u

/* ------------------------------------------------------------------------- */
/* Barriers                                                                  */
/* ------------------------------------------------------------------------- */

#if defined(__aarch64__)
#define GSFPGA_DMB_WRITE() __asm__ volatile("dmb oshst" ::: "memory")
#define GSFPGA_DMB_READ()  __asm__ volatile("dmb oshld" ::: "memory")
#define GSFPGA_DSB_WRITE() __asm__ volatile("dsb st" ::: "memory")
#else
#define GSFPGA_DMB_WRITE() __sync_synchronize()
#define GSFPGA_DMB_READ()  __sync_synchronize()
#define GSFPGA_DSB_WRITE() __sync_synchronize()
#endif

/* ------------------------------------------------------------------------- */
/* Small helpers                                                             */
/* ------------------------------------------------------------------------- */

const char *gsfpga_strerror(int code) {
  switch (code) {
  case GSFPGA_OK:           return "ok";
  case GSFPGA_E_INVAL:      return "bad parameter";
  case GSFPGA_E_OPEN:       return "open or mmap failed";
  case GSFPGA_E_ID:         return "wrong ID register";
  case GSFPGA_E_TIMEOUT:    return "timeout";
  case GSFPGA_E_RANGE:      return "address or size does not fit";
  case GSFPGA_E_GIF:        return "GIF error";
  case GSFPGA_E_MEM:        return "GS memory error";
  case GSFPGA_E_FRAME_DROP: return "frame dropped";
  case GSFPGA_E_STATE:      return "wrong state";
  case GSFPGA_E_HW:         return "register value not possible";
  case GSFPGA_E_IRQ:        return "interrupt backend failed";
  default:                  return "unknown error";
  }
}

static uint32_t rd(gsfpga_t *d, uint32_t off) { return d->ops.read32(d->ctx, off); }

static void wr(gsfpga_t *d, uint32_t off, uint32_t value) { d->ops.write32(d->ctx, off, value); }

static uint64_t now(gsfpga_t *d) { return d->ops.now_us(d->ctx); }

static void nap(gsfpga_t *d, uint32_t us) { d->ops.delay_us(d->ctx, us); }

static int is_open(const gsfpga_t *d) { return d != NULL && d->magic == GSFPGA_MAGIC; }

/* Wait one poll step, but not longer than the time that is left. */
static void nap_step(gsfpga_t *d, uint64_t left_us) {
  nap(d, left_us < d->poll_us ? (uint32_t)left_us : d->poll_us);
}

/*
 * Poll a register until (value & mask) == expect. *last (can be NULL) gets the last value.
 * Always one read, also with timeout 0.
 */
static int poll_reg(gsfpga_t *d, uint32_t off, uint32_t mask, uint32_t expect, uint32_t timeout_us, uint32_t *last) {
  uint64_t deadline = now(d) + timeout_us;
  for (;;) {
    uint32_t v = rd(d, off);
    uint64_t t;
    if (last != NULL) *last = v;
    if ((v & mask) == expect) return GSFPGA_OK;
    t = now(d);
    if (t >= deadline) return GSFPGA_E_TIMEOUT;
    nap_step(d, deadline - t);
  }
}

/* ------------------------------------------------------------------------- */
/* Default backends                                                          */
/* ------------------------------------------------------------------------- */

static void default_delay_us(void *ctx, uint32_t us) {
  struct timespec ts;
  (void)ctx;
  ts.tv_sec = (time_t)(us / GSFPGA_USEC_PER_SEC);
  ts.tv_nsec = (long)(us % GSFPGA_USEC_PER_SEC) * (long)GSFPGA_NSEC_PER_USEC;
  while (nanosleep(&ts, &ts) != 0 && errno == EINTR) {
  }
}

static uint64_t default_now_us(void *ctx) {
  struct timespec ts;
  (void)ctx;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return (uint64_t)ts.tv_sec * GSFPGA_USEC_PER_SEC + (uint64_t)ts.tv_nsec / GSFPGA_NSEC_PER_USEC;
}

/* memory-mapped register block */
static uint32_t mm_read32(void *ctx, uint32_t off) {
  const gsfpga_t *d = ctx;
  uint32_t v = *(volatile uint32_t *)(volatile void *)(d->mm_regs + off);
  GSFPGA_DMB_READ();
  return v;
}

static void mm_write32(void *ctx, uint32_t off, uint32_t value) {
  const gsfpga_t *d = ctx;
  GSFPGA_DMB_WRITE();
  *(volatile uint32_t *)(volatile void *)(d->mm_regs + off) = value;
}

/* UIO interrupt: poll the device, read the event count */
static int uio_irq_wait(void *ctx, uint32_t timeout_us) {
  const gsfpga_t *d = ctx;
  struct pollfd pfd;
  uint32_t count;
  int ms;
  int r;
  pfd.fd = d->mm_fd;
  pfd.events = POLLIN;
  pfd.revents = 0;
  ms = (int)(((uint64_t)timeout_us + (GSFPGA_USEC_PER_MSEC - 1u)) / GSFPGA_USEC_PER_MSEC);
  r = poll(&pfd, 1, ms);
  if (r < 0) return errno == EINTR ? GSFPGA_OK : GSFPGA_E_IRQ;
  if (r == 0) return GSFPGA_E_TIMEOUT;
  if (read(d->mm_fd, &count, sizeof count) != (ssize_t)sizeof count) return errno == EINTR ? GSFPGA_OK : GSFPGA_E_IRQ;
  return GSFPGA_OK;
}

/* UIO interrupt: a write of 1 enables the line again */
static int uio_irq_rearm(void *ctx) {
  const gsfpga_t *d = ctx;
  uint32_t one = 1u;
  return write(d->mm_fd, &one, sizeof one) == (ssize_t)sizeof one ? GSFPGA_OK : GSFPGA_E_IRQ;
}

/* ------------------------------------------------------------------------- */
/* Open and close                                                            */
/* ------------------------------------------------------------------------- */

static void mm_release(gsfpga_t *d) {
  if (d->mm_base != NULL) munmap(d->mm_base, d->mm_len);
  if (d->mm_fd >= 0) close(d->mm_fd);
  d->mm_base = NULL;
  d->mm_fd = -1;
}

/* Fill the defaults, check the ID. On an error the caller releases the backend. */
static int open_common(gsfpga_t *d) {
  if (d->ops.read32 == NULL || d->ops.write32 == NULL) return GSFPGA_E_INVAL;
  if (d->ops.delay_us == NULL) d->ops.delay_us = default_delay_us;
  if (d->ops.now_us == NULL) d->ops.now_us = default_now_us;
  if (d->ops.irq_wait != NULL && d->ops.irq_rearm == NULL) return GSFPGA_E_INVAL;
  d->poll_us = GSFPGA_POLL_US_DEFAULT;
  /* The state of the line is not known: an earlier process can stop after a wake without a rearm (K77).
     Thus the first wait enables the line. */
  d->irq_armed = 0;
  d->id = rd(d, GS_REGS_OFF_ID);
  if (d->id != GS_REGS_ID_VALUE) return GSFPGA_E_ID;
  d->magic = GSFPGA_MAGIC;
  return GSFPGA_OK;
}

int gsfpga_open_ops(gsfpga_t *dev, const gsfpga_ops_t *ops, void *ctx) {
  int r;
  if (dev == NULL || ops == NULL) return GSFPGA_E_INVAL;
  memset(dev, 0, sizeof *dev);
  dev->mm_fd = -1;
  dev->ops = *ops;
  dev->ctx = ctx;
  r = open_common(dev);
  if (r != GSFPGA_OK) memset(dev, 0, sizeof *dev);
  return r;
}

/* Map the register block at file offset file_off (a multiple of 4). */
static int mm_map(gsfpga_t *d, int fd, uint64_t file_off, size_t size) {
  long page = sysconf(_SC_PAGESIZE);
  uint64_t in_page;
  uint64_t map_off;
  void *base;
  int saved;
  if (page <= 0) return GSFPGA_E_OPEN;
  if (size == 0) size = GS_REGS_BLOCK_SIZE;
  if ((file_off % GSFPGA_WORD_BYTES) != 0u) return GSFPGA_E_INVAL;
  in_page = file_off % (uint64_t)page;
  map_off = file_off - in_page;
  if (size > SIZE_MAX - (size_t)in_page) return GSFPGA_E_RANGE;
  if ((uint64_t)(off_t)map_off != map_off || (off_t)map_off < 0) return GSFPGA_E_RANGE;
  base = mmap(NULL, size + (size_t)in_page, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)map_off);
  saved = errno;
  if (base == MAP_FAILED) {
    errno = saved;
    return GSFPGA_E_OPEN;
  }
  d->mm_base = base;
  d->mm_len = size + (size_t)in_page;
  d->mm_regs = (volatile uint8_t *)base + in_page;
  return GSFPGA_OK;
}

int gsfpga_open_uio(gsfpga_t *dev, const char *uio_path, unsigned map_index, size_t map_size) {
  long page;
  int fd;
  int r;
  if (dev == NULL || uio_path == NULL) return GSFPGA_E_INVAL;
  memset(dev, 0, sizeof *dev);
  dev->mm_fd = -1;
  page = sysconf(_SC_PAGESIZE);
  if (page <= 0) return GSFPGA_E_OPEN;
  fd = open(uio_path, O_RDWR | O_SYNC);
  if (fd < 0) return GSFPGA_E_OPEN;
  dev->mm_fd = fd;
  r = mm_map(dev, fd, (uint64_t)map_index * (uint64_t)page, map_size);
  if (r == GSFPGA_OK) {
    dev->ops.read32 = mm_read32;
    dev->ops.write32 = mm_write32;
    dev->ops.irq_wait = uio_irq_wait;
    dev->ops.irq_rearm = uio_irq_rearm;
    dev->ctx = dev;
    r = open_common(dev);
  }
  if (r != GSFPGA_OK) {
    int saved = errno;
    mm_release(dev);
    memset(dev, 0, sizeof *dev);
    errno = saved;
  }
  return r;
}

int gsfpga_open_devmem(gsfpga_t *dev, const char *mem_path, uint64_t phys, size_t size) {
  int fd;
  int r;
  if (dev == NULL) return GSFPGA_E_INVAL;
  memset(dev, 0, sizeof *dev);
  dev->mm_fd = -1;
  fd = open(mem_path != NULL ? mem_path : "/dev/mem", O_RDWR | O_SYNC);
  if (fd < 0) return GSFPGA_E_OPEN;
  r = mm_map(dev, fd, phys, size);
  {
    int saved = errno;
    close(fd); /* the map keeps the file open. This backend has no interrupt */
    errno = saved;
  }
  if (r == GSFPGA_OK) {
    dev->ops.read32 = mm_read32;
    dev->ops.write32 = mm_write32;
    dev->ctx = dev;
    r = open_common(dev);
  }
  if (r != GSFPGA_OK) {
    int saved = errno;
    mm_release(dev);
    memset(dev, 0, sizeof *dev);
    errno = saved;
  }
  return r;
}

void gsfpga_close(gsfpga_t *dev) {
  if (dev == NULL) return;
  if (is_open(dev)) { /* a zeroed handle has no resources (its mm_fd is 0, not -1) */
    if (dev->ops.close != NULL) dev->ops.close(dev->ctx);
    mm_release(dev);
  }
  memset(dev, 0, sizeof *dev);
}

uint32_t gsfpga_id(const gsfpga_t *dev) { return is_open(dev) ? dev->id : 0u; }

int gsfpga_set_poll_us(gsfpga_t *dev, uint32_t poll_us) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  dev->poll_us = poll_us != 0u ? poll_us : GSFPGA_POLL_US_DEFAULT;
  return GSFPGA_OK;
}

/* ------------------------------------------------------------------------- */
/* Memory regions and cache                                                  */
/* ------------------------------------------------------------------------- */

static void cache_op(const void *addr, size_t len, int invalidate) {
#if defined(__aarch64__)
  uint64_t ctr;
  size_t line;
  uintptr_t a;
  uintptr_t end;
  __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
  line = (size_t)GSFPGA_CTR_WORD_BYTES << ((ctr >> GSFPGA_CTR_DMINLINE_SHIFT) & GSFPGA_CTR_DMINLINE_MASK);
  a = (uintptr_t)addr & ~((uintptr_t)line - 1u);
  end = (uintptr_t)addr + len;
  for (; a < end; a += line) {
    if (invalidate)
      __asm__ volatile("dc civac, %0" ::"r"(a) : "memory");
    else
      __asm__ volatile("dc cvac, %0" ::"r"(a) : "memory");
  }
  __asm__ volatile("dsb ish" ::: "memory");
#else
  (void)addr;
  (void)len;
  (void)invalidate;
  __sync_synchronize();
#endif
}

void gsfpga_cache_clean(const void *addr, size_t len) { cache_op(addr, len, 0); }

void gsfpga_cache_clean_inval(const void *addr, size_t len) { cache_op(addr, len, 1); }

void gsfpga_region_init(gsfpga_region_t *region, void *virt, uint64_t phys, size_t size, unsigned flags) {
  if (region == NULL) return;
  memset(region, 0, sizeof *region);
  region->phys = phys;
  region->size = size;
  region->virt = virt;
  region->flags = flags;
}

int gsfpga_region_map(gsfpga_region_t *region, const char *path, uint64_t phys, size_t size, unsigned flags) {
  long page;
  uint64_t file_off;
  uint64_t in_page;
  uint64_t map_off;
  void *base;
  int fd;
  int saved;
  if (region == NULL) return GSFPGA_E_INVAL;
  memset(region, 0, sizeof *region);
  if (size == 0 || (flags & ~GSFPGA_MAP_CACHED) != 0u) return GSFPGA_E_INVAL;
  page = sysconf(_SC_PAGESIZE);
  if (page <= 0) return GSFPGA_E_OPEN;
  file_off = path != NULL ? 0u : phys;
  in_page = file_off % (uint64_t)page;
  map_off = file_off - in_page;
  if (size > SIZE_MAX - (size_t)in_page) return GSFPGA_E_RANGE;
  if ((uint64_t)(off_t)map_off != map_off || (off_t)map_off < 0) return GSFPGA_E_RANGE;
  fd = open(path != NULL ? path : "/dev/mem", O_RDWR | ((flags & GSFPGA_MAP_CACHED) != 0u ? 0 : O_SYNC));
  if (fd < 0) return GSFPGA_E_OPEN;
  base = mmap(NULL, size + (size_t)in_page, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)map_off);
  saved = errno;
  close(fd);
  if (base == MAP_FAILED) {
    errno = saved;
    return GSFPGA_E_OPEN;
  }
  region->phys = phys;
  region->size = size;
  region->virt = (uint8_t *)base + in_page;
  region->flags = flags;
  region->map_base = base;
  region->map_len = size + (size_t)in_page;
  return GSFPGA_OK;
}

void gsfpga_region_unmap(gsfpga_region_t *region) {
  if (region == NULL) return;
  if (region->map_base != NULL) munmap(region->map_base, region->map_len);
  memset(region, 0, sizeof *region);
}

/* ------------------------------------------------------------------------- */
/* Raw registers, reset                                                      */
/* ------------------------------------------------------------------------- */

int gsfpga_reg_read(gsfpga_t *dev, uint32_t off, uint32_t *value) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (value == NULL || off > GS_REGS_BLOCK_SIZE - GSFPGA_WORD_BYTES || (off % GSFPGA_WORD_BYTES) != 0u) return GSFPGA_E_INVAL;
  *value = rd(dev, off);
  return GSFPGA_OK;
}

int gsfpga_reg_write(gsfpga_t *dev, uint32_t off, uint32_t value) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (off > GS_REGS_BLOCK_SIZE - GSFPGA_WORD_BYTES || (off % GSFPGA_WORD_BYTES) != 0u) return GSFPGA_E_INVAL;
  wr(dev, off, value);
  return GSFPGA_OK;
}

int gsfpga_gs_reset(gsfpga_t *dev) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  wr(dev, GS_REGS_OFF_CSR, GS_REGS_CSR_RESET);
  return GSFPGA_OK;
}

int gsfpga_reset(gsfpga_t *dev, uint32_t timeout_us) {
  int first;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  first = gsfpga_gif_stop(dev, timeout_us);
  wr(dev, GS_REGS_OFF_IRQ_ENABLE, 0u);
  dev->irq_enable = 0u;
  wr(dev, GS_REGS_OFF_IRQ_STATUS, GSFPGA_IRQ_ST_W1C);
  wr(dev, GS_REGS_OFF_MEM_STATUS,
     GS_REGS_MEM_STATUS_FLUSH_DONE | GS_REGS_MEM_STATUS_ERROR | GS_REGS_MEM_STATUS_CLEAR_DONE);
  wr(dev, GS_REGS_OFF_DISP_CTRL, 0u);
  dev->disp_ctrl = 0u;
  wr(dev, GS_REGS_OFF_CSR, GS_REGS_CSR_RESET);
  gsfpga_priv_write(dev, GSFPGA_PRIV_IMR, GS_REGS_IMR_RESET_VALUE);
  dev->fb_ok = 0;
  dev->gif_on = 0;
  return first;
}

/* ------------------------------------------------------------------------- */
/* GIF ring                                                                  */
/* ------------------------------------------------------------------------- */

int gsfpga_gif_stop(gsfpga_t *dev, uint32_t timeout_us) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  wr(dev, GS_REGS_OFF_GIF_CTRL, 0u);
  dev->gif_on = 0;
  return poll_reg(dev, GS_REGS_OFF_GIF_STATUS, GS_REGS_GIF_STATUS_IDLE, GS_REGS_GIF_STATUS_IDLE, timeout_us, NULL);
}

int gsfpga_gif_setup(gsfpga_t *dev, const gsfpga_region_t *region, uint32_t offset, uint32_t size_bytes,
                     uint32_t timeout_us) {
  uint64_t phys;
  uint32_t rp;
  int r;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (region == NULL || region->virt == NULL) return GSFPGA_E_INVAL;
  if ((offset % GSFPGA_QW_BYTES) != 0u || (size_bytes % GSFPGA_QW_BYTES) != 0u || size_bytes < GSFPGA_RING_MIN_QW * GSFPGA_QW_BYTES)
    return GSFPGA_E_INVAL;
  if ((uint64_t)offset + size_bytes > region->size) return GSFPGA_E_RANGE;
  phys = region->phys + offset;
  if ((phys % GSFPGA_QW_BYTES) != 0u || ((uintptr_t)region->virt % GSFPGA_QW_BYTES) != 0u) return GSFPGA_E_INVAL;
  if (phys + size_bytes > GSFPGA_ADDR32_LIMIT) return GSFPGA_E_RANGE;

  r = gsfpga_gif_stop(dev, timeout_us);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_GIF_BASE, (uint32_t)phys);
  wr(dev, GS_REGS_OFF_GIF_SIZE, size_bytes);
  wr(dev, GS_REGS_OFF_GIF_WR_PTR, 0u);
  if (rd(dev, GS_REGS_OFF_GIF_BASE) != (uint32_t)phys || rd(dev, GS_REGS_OFF_GIF_SIZE) != size_bytes) return GSFPGA_E_HW;
  wr(dev, GS_REGS_OFF_GIF_CTRL, GS_REGS_GIF_CTRL_ENABLE);
  rp = rd(dev, GS_REGS_OFF_GIF_RD_PTR);
  if (rp != 0u) {
    wr(dev, GS_REGS_OFF_GIF_CTRL, 0u);
    return GSFPGA_E_HW;
  }
  dev->gif_virt = (uint8_t *)region->virt + offset;
  dev->gif_flags = region->flags;
  dev->gif_rq = size_bytes / GSFPGA_QW_BYTES;
  dev->gif_wr = 0u;
  dev->gif_rd = 0u;
  dev->gif_on = 1;
  return GSFPGA_OK;
}

/* Read GIF_RD_PTR into the index. The hardware gives a multiple of 16 below the ring size. */
static int gif_refresh(gsfpga_t *d) {
  uint32_t rp = rd(d, GS_REGS_OFF_GIF_RD_PTR);
  if ((rp % GSFPGA_QW_BYTES) != 0u || rp / GSFPGA_QW_BYTES >= d->gif_rq) return GSFPGA_E_HW;
  d->gif_rd = rp / GSFPGA_QW_BYTES;
  return GSFPGA_OK;
}

/* The ring holds rq - 1 quadwords. The free space uses the last read index (a low limit). */
static uint32_t gif_free_cached(const gsfpga_t *d) { return (d->gif_rd + d->gif_rq - d->gif_wr - 1u) % d->gif_rq; }

int gsfpga_gif_free(gsfpga_t *dev, uint32_t *free_qw) {
  int r;
  if (!is_open(dev) || !dev->gif_on) return GSFPGA_E_STATE;
  if (free_qw == NULL) return GSFPGA_E_INVAL;
  r = gif_refresh(dev);
  if (r != GSFPGA_OK) return r;
  *free_qw = gif_free_cached(dev);
  return GSFPGA_OK;
}

/* Two aligned 64-bit stores for each quadword. The bytes of the source keep their order. */
static void ring_store(const gsfpga_t *d, uint8_t *dst, const uint8_t *src, uint32_t nqw) {
  uint32_t i;
  for (i = 0; i < nqw; i++) {
    uint64_t lo;
    uint64_t hi;
    volatile uint64_t *p = (volatile uint64_t *)(void *)(dst + (size_t)i * GSFPGA_QW_BYTES);
    memcpy(&lo, src + (size_t)i * GSFPGA_QW_BYTES, sizeof lo);
    memcpy(&hi, src + (size_t)i * GSFPGA_QW_BYTES + sizeof lo, sizeof hi);
    p[0] = lo;
    p[1] = hi;
  }
  if ((d->gif_flags & GSFPGA_MAP_CACHED) != 0u) gsfpga_cache_clean(dst, (size_t)nqw * GSFPGA_QW_BYTES);
}

/* Copy nqw quadwords to the write index. The copy splits at the ring end. */
static void gif_copy(const gsfpga_t *d, const uint8_t *src, uint32_t nqw) {
  uint32_t first = d->gif_rq - d->gif_wr;
  if (first > nqw) first = nqw;
  ring_store(d, d->gif_virt + (size_t)d->gif_wr * GSFPGA_QW_BYTES, src, first);
  if (first < nqw) ring_store(d, d->gif_virt, src + (size_t)first * GSFPGA_QW_BYTES, nqw - first);
}

int gsfpga_gif_write(gsfpga_t *dev, const void *qw, size_t nqw, uint32_t timeout_us, size_t *written) {
  const uint8_t *src = qw;
  size_t done = 0;
  int ret = GSFPGA_OK;
  uint64_t deadline;
  if (written != NULL) *written = 0;
  if (!is_open(dev) || !dev->gif_on) return GSFPGA_E_STATE;
  if (qw == NULL && nqw != 0u) return GSFPGA_E_INVAL;
  deadline = now(dev) + timeout_us;
  while (done < nqw) {
    size_t remain = nqw - done;
    uint32_t space = gif_free_cached(dev);
    uint32_t chunk;
    uint32_t new_wr;
    if (space < remain) { /* the old read index is not enough: read the register */
      ret = gif_refresh(dev);
      if (ret != GSFPGA_OK) break;
      space = gif_free_cached(dev);
    }
    if (space == 0u) { /* ring full */
      uint64_t t;
      if ((rd(dev, GS_REGS_OFF_GIF_STATUS) & GS_REGS_GIF_STATUS_ERROR) != 0u) {
        ret = GSFPGA_E_GIF;
        break;
      }
      t = now(dev);
      if (t >= deadline) {
        ret = GSFPGA_E_TIMEOUT;
        break;
      }
      nap_step(dev, deadline - t);
      continue;
    }
    chunk = remain < space ? (uint32_t)remain : space;
    gif_copy(dev, src + done * GSFPGA_QW_BYTES, chunk);
    new_wr = (dev->gif_wr + chunk) % dev->gif_rq;
    GSFPGA_DSB_WRITE(); /* the ring data is visible before the pointer */
    wr(dev, GS_REGS_OFF_GIF_WR_PTR, new_wr * GSFPGA_QW_BYTES);
    dev->gif_wr = new_wr;
    done += chunk;
  }
  if (written != NULL) *written = done;
  return ret;
}

int gsfpga_gif_wait_idle(gsfpga_t *dev, uint32_t timeout_us) {
  uint64_t deadline;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  deadline = now(dev) + timeout_us;
  for (;;) {
    uint32_t st = rd(dev, GS_REGS_OFF_GIF_STATUS);
    uint64_t t;
    if ((st & GS_REGS_GIF_STATUS_ERROR) != 0u) return GSFPGA_E_GIF;
    if ((st & GS_REGS_GIF_STATUS_IDLE) != 0u) return GSFPGA_OK;
    t = now(dev);
    if (t >= deadline) return GSFPGA_E_TIMEOUT;
    nap_step(dev, deadline - t);
  }
}

int gsfpga_gif_unpack_reset(gsfpga_t *dev, uint32_t timeout_us) {
  uint32_t en;
  int r;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  /* A reset while the core reads a quadword of the ring cuts the packet stream at a random point. */
  r = poll_reg(dev, GS_REGS_OFF_GIF_STATUS, GS_REGS_GIF_STATUS_IDLE, GS_REGS_GIF_STATUS_IDLE, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  /* Keep ENABLE: a write of 0 stops the ring and sets GIF_RD_PTR to 0. */
  en = rd(dev, GS_REGS_OFF_GIF_CTRL) & GS_REGS_GIF_CTRL_ENABLE;
  wr(dev, GS_REGS_OFF_GIF_CTRL, en | GS_REGS_GIF_CTRL_UNPACK_RESET);
  return GSFPGA_OK;
}

/* ------------------------------------------------------------------------- */
/* Frame buffers and display                                                 */
/* ------------------------------------------------------------------------- */

int gsfpga_fb_setup(gsfpga_t *dev, const gsfpga_fb_cfg_t *cfg) {
  uint64_t buf_bytes;
  uint64_t phys[GSFPGA_FB_COUNT];
  unsigned i;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (cfg == NULL || cfg->region == NULL) return GSFPGA_E_INVAL;
  if (cfg->width == 0u || (cfg->width % GSFPGA_FB_WIDTH_STEP) != 0u || cfg->height == 0u) return GSFPGA_E_INVAL;
  if ((cfg->stride_bytes % GSFPGA_FB_ALIGN) != 0u || (uint64_t)cfg->stride_bytes < (uint64_t)cfg->width * GSFPGA_PIXEL_BYTES)
    return GSFPGA_E_INVAL;
  buf_bytes = (uint64_t)cfg->stride_bytes * cfg->height;
  for (i = 0; i < GSFPGA_FB_COUNT; i++) {
    if ((cfg->offset[i] % GSFPGA_FB_ALIGN) != 0u) return GSFPGA_E_INVAL;
    if ((uint64_t)cfg->offset[i] + buf_bytes > cfg->region->size) return GSFPGA_E_RANGE;
    phys[i] = cfg->region->phys + cfg->offset[i];
    if ((phys[i] % GSFPGA_FB_ALIGN) != 0u) return GSFPGA_E_INVAL;
    if (phys[i] + buf_bytes > GSFPGA_ADDR32_LIMIT) return GSFPGA_E_RANGE;
  }
  if (!((uint64_t)cfg->offset[0] + buf_bytes <= cfg->offset[1] || (uint64_t)cfg->offset[1] + buf_bytes <= cfg->offset[0]))
    return GSFPGA_E_INVAL; /* the buffers overlap */
  wr(dev, GS_REGS_OFF_FB_BASE0, (uint32_t)phys[0]);
  wr(dev, GS_REGS_OFF_FB_BASE1, (uint32_t)phys[1]);
  if (rd(dev, GS_REGS_OFF_FB_BASE0) != (uint32_t)phys[0] || rd(dev, GS_REGS_OFF_FB_BASE1) != (uint32_t)phys[1]) {
    dev->fb_ok = 0;
    return GSFPGA_E_HW;
  }
  for (i = 0; i < GSFPGA_FB_COUNT; i++) {
    dev->fb_phys[i] = phys[i];
    dev->fb_virt[i] = cfg->region->virt != NULL ? (uint8_t *)cfg->region->virt + cfg->offset[i] : NULL;
  }
  dev->fb_width = cfg->width;
  dev->fb_height = cfg->height;
  dev->fb_stride = cfg->stride_bytes;
  dev->fb_ok = 1;
  return GSFPGA_OK;
}

int gsfpga_fb_front(gsfpga_t *dev, unsigned *index) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (index == NULL) return GSFPGA_E_INVAL;
  *index = (rd(dev, GS_REGS_OFF_FB_STATUS) & GS_REGS_FB_STATUS_FRONT) != 0u ? 1u : 0u;
  return GSFPGA_OK;
}

int gsfpga_fb_counts(gsfpga_t *dev, uint32_t *frames, uint32_t *drops) {
  uint32_t v;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  v = rd(dev, GS_REGS_OFF_FB_COUNT);
  if (frames != NULL) *frames = v & GS_REGS_FB_COUNT_FRAMES_MASK;
  if (drops != NULL) *drops = v >> GS_REGS_FB_COUNT_DROPS_SHIFT;
  return GSFPGA_OK;
}

const void *gsfpga_fb_ptr(const gsfpga_t *dev, unsigned index) {
  if (!is_open(dev) || !dev->fb_ok || index >= GSFPGA_FB_COUNT) return NULL;
  return dev->fb_virt[index];
}

int gsfpga_fb_phys(const gsfpga_t *dev, unsigned index, uint64_t *phys) {
  if (!is_open(dev) || !dev->fb_ok) return GSFPGA_E_STATE;
  if (index >= GSFPGA_FB_COUNT || phys == NULL) return GSFPGA_E_INVAL;
  *phys = dev->fb_phys[index];
  return GSFPGA_OK;
}

uint32_t gsfpga_fb_stride(const gsfpga_t *dev) { return is_open(dev) && dev->fb_ok ? dev->fb_stride : 0u; }

int gsfpga_disp_config(gsfpga_t *dev, uint32_t flags) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((flags & ~GSFPGA_DISP_FLAGS_MASK) != 0u) return GSFPGA_E_INVAL;
  wr(dev, GS_REGS_OFF_DISP_CTRL, flags);
  dev->disp_ctrl = flags;
  /* START reads 0. A bitstream without EXT_VSYNC reads bit 4 as 0 and shows here. */
  if ((rd(dev, GS_REGS_OFF_DISP_CTRL) & GSFPGA_DISP_FLAGS_MASK) != flags) return GSFPGA_E_HW;
  return GSFPGA_OK;
}

uint32_t gsfpga_disp_flags(const gsfpga_t *dev) { return is_open(dev) ? dev->disp_ctrl : 0u; }

int gsfpga_disp_busy(gsfpga_t *dev, int *busy) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (busy == NULL) return GSFPGA_E_INVAL;
  *busy = (rd(dev, GS_REGS_OFF_DISP_STATUS) & GS_REGS_DISP_STATUS_BUSY) != 0u;
  return GSFPGA_OK;
}

int gsfpga_disp_start(gsfpga_t *dev, uint32_t timeout_us) {
  int r;
  if (!is_open(dev) || !dev->fb_ok) return GSFPGA_E_STATE;
  r = poll_reg(dev, GS_REGS_OFF_DISP_STATUS, GS_REGS_DISP_STATUS_BUSY, 0u, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_DISP_CTRL, dev->disp_ctrl | GS_REGS_DISP_CTRL_START);
  return GSFPGA_OK;
}

int gsfpga_vsync_count(gsfpga_t *dev, uint32_t *count) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (count == NULL) return GSFPGA_E_INVAL;
  *count = rd(dev, GS_REGS_OFF_VSYNC_COUNT);
  return GSFPGA_OK;
}

int gsfpga_perf_read(gsfpga_t *dev, gsfpga_perf_t *perf) {
  unsigned k;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (perf == NULL) return GSFPGA_E_INVAL;
  for (k = 0u; k < GSFPGA_PERF_CORE_COUNT; k++) perf->core[k] = rd(dev, GS_REGS_OFF_PERF_CORE + 4u * k);
  perf->mem_access = rd(dev, GS_REGS_OFF_MEM_ACCESS);
  perf->mem_miss = rd(dev, GS_REGS_OFF_MEM_MISS);
  perf->mem_wb = rd(dev, GS_REGS_OFF_MEM_WB);
  perf->mem_fill = rd(dev, GS_REGS_OFF_MEM_FILL);
  return GSFPGA_OK;
}

void gsfpga_perf_diff(const gsfpga_perf_t *a, const gsfpga_perf_t *b, gsfpga_perf_t *d) {
  unsigned k;
  for (k = 0u; k < GSFPGA_PERF_CORE_COUNT; k++) d->core[k] = b->core[k] - a->core[k];
  d->mem_access = b->mem_access - a->mem_access;
  d->mem_miss = b->mem_miss - a->mem_miss;
  d->mem_wb = b->mem_wb - a->mem_wb;
  d->mem_fill = b->mem_fill - a->mem_fill;
}

int gsfpga_frame_wait(gsfpga_t *dev, uint32_t timeout_us) {
  uint32_t got = 0u;
  int r = gsfpga_irq_wait(dev, GSFPGA_IRQ_ST_W1C, timeout_us, &got);
  if (r != GSFPGA_OK) return r;
  return (got & GS_REGS_IRQ_ST_FRAME_DROP) != 0u ? GSFPGA_E_FRAME_DROP : GSFPGA_OK;
}

int gsfpga_frame_run(gsfpga_t *dev, uint32_t timeout_us, unsigned *front) {
  int r;
  if (!is_open(dev) || !dev->fb_ok) return GSFPGA_E_STATE;
  /* First wait until the old frame ends. Then clear its result, so it cannot end the new wait. */
  r = poll_reg(dev, GS_REGS_OFF_DISP_STATUS, GS_REGS_DISP_STATUS_BUSY, 0u, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_IRQ_STATUS, GSFPGA_IRQ_ST_W1C);
  wr(dev, GS_REGS_OFF_DISP_CTRL, dev->disp_ctrl | GS_REGS_DISP_CTRL_START);
  r = gsfpga_frame_wait(dev, timeout_us);
  if ((r == GSFPGA_OK || r == GSFPGA_E_FRAME_DROP) && front != NULL) {
    unsigned f = 0u;
    if (gsfpga_fb_front(dev, &f) == GSFPGA_OK) *front = f;
  }
  return r;
}

/* ------------------------------------------------------------------------- */
/* Interrupt                                                                 */
/* ------------------------------------------------------------------------- */

/* The IRQ_ENABLE bits for the sticky bits of IRQ_STATUS */
static uint32_t irq_enable_bits(uint32_t status_bits) {
  uint32_t en = 0u;
  if ((status_bits & GS_REGS_IRQ_ST_FRAME_DONE) != 0u) en |= GS_REGS_IRQ_EN_FRAME_DONE;
  if ((status_bits & GS_REGS_IRQ_ST_FRAME_DROP) != 0u) en |= GS_REGS_IRQ_EN_FRAME_DROP;
  return en;
}

int gsfpga_irq_enable(gsfpga_t *dev, uint32_t mask) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((mask & ~(GS_REGS_IRQ_EN_FRAME_DONE | GS_REGS_IRQ_EN_GIF_IDLE | GS_REGS_IRQ_EN_FRAME_DROP)) != 0u) return GSFPGA_E_INVAL;
  wr(dev, GS_REGS_OFF_IRQ_ENABLE, mask);
  dev->irq_enable = mask;
  return GSFPGA_OK;
}

int gsfpga_irq_clear(gsfpga_t *dev, uint32_t mask) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((mask & ~GSFPGA_IRQ_ST_W1C) != 0u) return GSFPGA_E_INVAL;
  wr(dev, GS_REGS_OFF_IRQ_STATUS, mask);
  return GSFPGA_OK;
}

int gsfpga_irq_wait(gsfpga_t *dev, uint32_t want, uint32_t timeout_us, uint32_t *got) {
  uint64_t deadline;
  int use_irq;
  int woke = 0;
  int r;
  if (got != NULL) *got = 0u;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (want == 0u || (want & ~GSFPGA_IRQ_ST_ALL) != 0u) return GSFPGA_E_INVAL;
  use_irq = dev->ops.irq_wait != NULL;
  if (use_irq) {
    uint32_t need = irq_enable_bits(want);
    if ((dev->irq_enable & need) != need) {
      dev->irq_enable |= need;
      wr(dev, GS_REGS_OFF_IRQ_ENABLE, dev->irq_enable);
    }
  }
  deadline = now(dev) + timeout_us;
  for (;;) {
    uint32_t hit = rd(dev, GS_REGS_OFF_IRQ_STATUS) & want;
    uint64_t t;
    if (hit == 0u && woke) { /* a wake without a wanted bit (old event, other cause): keep the line off one step */
      nap(dev, dev->poll_us);
      woke = 0;
      continue;
    }
    if (hit != 0u) {
      if ((hit & GSFPGA_IRQ_ST_W1C) != 0u) wr(dev, GS_REGS_OFF_IRQ_STATUS, hit & GSFPGA_IRQ_ST_W1C);
      if (use_irq && !dev->irq_armed) { /* the cause is clear now: enable the line again */
        r = dev->ops.irq_rearm(dev->ctx);
        if (r != GSFPGA_OK) return r;
        dev->irq_armed = 1;
      }
      if (got != NULL) *got = hit;
      return GSFPGA_OK;
    }
    t = now(dev);
    if (t >= deadline) return GSFPGA_E_TIMEOUT;
    if (!use_irq) {
      nap_step(dev, deadline - t);
      continue;
    }
    if (!dev->irq_armed) {
      r = dev->ops.irq_rearm(dev->ctx);
      if (r != GSFPGA_OK) return r;
      dev->irq_armed = 1;
    }
    r = dev->ops.irq_wait(dev->ctx, (uint32_t)(deadline - t > UINT32_MAX ? UINT32_MAX : deadline - t));
    if (r == GSFPGA_OK) {
      dev->irq_armed = 0; /* the interrupt line is off until the next rearm */
      woke = 1;
    } else if (r == GSFPGA_E_TIMEOUT) {
      dev->irq_armed = 0; /* no wake: the line can be off, thus enable it again before the next wait */
    } else {
      return r;
    }
  }
}

/* ------------------------------------------------------------------------- */
/* Privileged GS registers                                                   */
/* ------------------------------------------------------------------------- */

static const uint16_t priv_off[GSFPGA_PRIV_COUNT] = {
    [GSFPGA_PRIV_PMODE]    = GS_REGS_OFF_PMODE,
    [GSFPGA_PRIV_SMODE1]   = GS_REGS_OFF_SMODE1,
    [GSFPGA_PRIV_SMODE2]   = GS_REGS_OFF_SMODE2,
    [GSFPGA_PRIV_SRFSH]    = GS_REGS_OFF_SRFSH,
    [GSFPGA_PRIV_SYNCH1]   = GS_REGS_OFF_SYNCH1,
    [GSFPGA_PRIV_SYNCH2]   = GS_REGS_OFF_SYNCH2,
    [GSFPGA_PRIV_SYNCV]    = GS_REGS_OFF_SYNCV,
    [GSFPGA_PRIV_DISPFB1]  = GS_REGS_OFF_DISPFB1,
    [GSFPGA_PRIV_DISPLAY1] = GS_REGS_OFF_DISPLAY1,
    [GSFPGA_PRIV_DISPFB2]  = GS_REGS_OFF_DISPFB2,
    [GSFPGA_PRIV_DISPLAY2] = GS_REGS_OFF_DISPLAY2,
    [GSFPGA_PRIV_EXTBUF]   = GS_REGS_OFF_EXTBUF,
    [GSFPGA_PRIV_EXTDATA]  = GS_REGS_OFF_EXTDATA,
    [GSFPGA_PRIV_EXTWRITE] = GS_REGS_OFF_EXTWRITE,
    [GSFPGA_PRIV_BGCOLOR]  = GS_REGS_OFF_BGCOLOR,
    [GSFPGA_PRIV_CSR]      = GS_REGS_OFF_CSR,
    [GSFPGA_PRIV_IMR]      = GS_REGS_OFF_IMR,
    [GSFPGA_PRIV_BUSDIR]   = GS_REGS_OFF_BUSDIR,
    [GSFPGA_PRIV_SIGLBLID] = GS_REGS_OFF_SIGLBLID,
};

int gsfpga_priv_write(gsfpga_t *dev, gsfpga_priv_reg_t reg, uint64_t value) {
  uint32_t off;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((int)reg < 0 || reg >= GSFPGA_PRIV_COUNT || reg == GSFPGA_PRIV_CSR) return GSFPGA_E_INVAL;
  off = priv_off[reg];
  wr(dev, off, (uint32_t)value);
  wr(dev, off + GSFPGA_WORD_BYTES, (uint32_t)(value >> GSFPGA_WORD_BITS));
  return GSFPGA_OK;
}

int gsfpga_priv_read(gsfpga_t *dev, gsfpga_priv_reg_t reg, uint64_t *value) {
  uint32_t off;
  uint32_t lo;
  uint32_t hi;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((int)reg < 0 || reg >= GSFPGA_PRIV_COUNT || value == NULL) return GSFPGA_E_INVAL;
  off = priv_off[reg];
  lo = rd(dev, off);
  hi = rd(dev, off + GSFPGA_WORD_BYTES);
  *value = ((uint64_t)hi << GSFPGA_WORD_BITS) | lo;
  return GSFPGA_OK;
}

int gsfpga_csr_read(gsfpga_t *dev, uint32_t *csr) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if (csr == NULL) return GSFPGA_E_INVAL;
  *csr = rd(dev, GS_REGS_OFF_CSR);
  return GSFPGA_OK;
}

int gsfpga_csr_clear(gsfpga_t *dev, uint32_t events) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  if ((events & ~GS_REGS_CSR_EVENT_MASK) != 0u) return GSFPGA_E_INVAL;
  wr(dev, GS_REGS_OFF_CSR, events);
  return GSFPGA_OK;
}

/* ------------------------------------------------------------------------- */
/* GS memory                                                                 */
/* ------------------------------------------------------------------------- */

int gsfpga_mem_flush(gsfpga_t *dev, uint32_t timeout_us) {
  uint32_t st = 0u;
  int r;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  /* An old flush that is still busy ends with its own FLUSH_DONE. Wait for it, so it cannot end the new flush. */
  r = poll_reg(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_FLUSH_BUSY, 0u, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_FLUSH_DONE); /* an old FLUSH_DONE must not end the poll */
  wr(dev, GS_REGS_OFF_MEM_CTRL, GS_REGS_MEM_CTRL_FLUSH);
  r = poll_reg(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_FLUSH_DONE, GS_REGS_MEM_STATUS_FLUSH_DONE, timeout_us, &st);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_FLUSH_DONE);
  return (st & GS_REGS_MEM_STATUS_ERROR) != 0u ? GSFPGA_E_MEM : GSFPGA_OK;
}

int gsfpga_mem_clear(gsfpga_t *dev, uint32_t timeout_us) {
  uint32_t st = 0u;
  int r;
  if (!is_open(dev)) return GSFPGA_E_STATE;
  /* The core must not draw while the clear runs, else the memory has a mix of both. */
  r = poll_reg(dev, GS_REGS_OFF_GIF_STATUS, GS_REGS_GIF_STATUS_IDLE, GS_REGS_GIF_STATUS_IDLE, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  /* A start pulse while CLEAR_BUSY is 1 does nothing, and the old clear ends with its own CLEAR_DONE. */
  r = poll_reg(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_CLEAR_BUSY, 0u, timeout_us, NULL);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_CLEAR_DONE); /* an old CLEAR_DONE must not end the poll */
  wr(dev, GS_REGS_OFF_MEM_CTRL, GS_REGS_MEM_CTRL_CLEAR);
  r = poll_reg(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_CLEAR_DONE, GS_REGS_MEM_STATUS_CLEAR_DONE, timeout_us, &st);
  if (r != GSFPGA_OK) return r;
  wr(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_CLEAR_DONE);
  return (st & GS_REGS_MEM_STATUS_ERROR) != 0u ? GSFPGA_E_MEM : GSFPGA_OK;
}

int gsfpga_mem_error_clear(gsfpga_t *dev) {
  if (!is_open(dev)) return GSFPGA_E_STATE;
  /* Only bit 1: a write of FLUSH_DONE here would hide a flush that is not read yet. */
  wr(dev, GS_REGS_OFF_MEM_STATUS, GS_REGS_MEM_STATUS_ERROR);
  /* The units clear their flag one clock after the write response. This read comes after it. */
  return (rd(dev, GS_REGS_OFF_MEM_STATUS) & GS_REGS_MEM_STATUS_ERROR) != 0u ? GSFPGA_E_MEM : GSFPGA_OK;
}
