/* DMA coherence through the L2 snoop port (INCLUSIVE_L2_PROTOCOL.md D1-D5) :
 * runs under pal/toy_pal on the RTL with the checker (axpcore --palcode).
 *
 * the harness is the DMA device (dma_eng_t in top.cc) : per line it sends a
 * WBINV snoop (PRE), reads or writes DRAM directly, and after a write sends
 * a second WBINV (POST), as henry's dma_snoop_shim does.  this program
 * programs it through the test device at VA 0x70000000 + 0x200 (ADDR,
 * NLINES, SEED, DOIT) and polls STATUS.  the checker has no device : its
 * status reads replay the RTL's, and a finished write lands in its memory at
 * the read that sees it done - so every load after that must match it.
 *
 *  - rd_l1d   : stores dirty in the L1D, DMA read : DRAM must hold them
 *  - rd_l2    : stores evicted from the L1D (dirty in the L2 only), DMA read
 *  - rd_alias : stores through the 0x8xxxxxxx alias (toy_pal : one 8 KB page
 *               off, so the L1D holds them at a colour (pidx) other than the
 *               PA's), DMA read - the snoop must probe the L1D at pidx
 *  - wr_clean : lines cached clean (both colours), DMA write, CPU reads new data
 *  - wr_dirty : lines dirty (both colours), DMA write, CPU reads new data
 *  - d3_wr/rd : the line is dirty, the DMA starts with the harness keeping the
 *               L2 busy (flag 0x10) and the CPU then evicts the line : its
 *               writeback is latched, not yet taken, when the PRE probes (D3)
 *  - d2       : the harness holds each line between PRE and the write until
 *               the L2 refills it (flag 0x20); the refill comes from wrong-path
 *               loads (spec_poll : a ret the RAS mispredicts behind the status
 *               load).  the POST must remove that stale copy (D2)
 *  - icode    : the CPU runs code from a buffer, the DMA overwrites it with new
 *               instructions, and after IMB (call_pal 0x86, the L1I is not
 *               snooped) the CPU must run the new code
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/dma_snoop_test.c -o pal/dma_snoop_test
 */
#include <stdint.h>

volatile uint64_t tohost __attribute__((aligned(64)));
volatile uint64_t fromhost __attribute__((aligned(64)));
uint64_t stack[1024] __attribute__((aligned(16)));
asm(".globl stack_end\nstack_end = stack+8192");
static volatile uint64_t htif_buf[8] __attribute__((aligned(64)));

static void htif_write(const char *buf, uint64_t len) {
  htif_buf[0] = 64;
  htif_buf[1] = 1;
  htif_buf[2] = (uint64_t)buf;
  htif_buf[3] = len;
  tohost = (uint64_t)htif_buf;
  asm volatile("call_pal 0xb0" ::: "memory");
}

static void terminate(uint64_t code) {
  tohost = (code << 1) | 1;
  asm volatile("call_pal 0xb0" ::: "memory");
  for(;;);
}

static void print_hex(const char *tag, uint64_t v) {
  char buf[48];
  int n = 0;
  while(tag[n]) {
    buf[n] = tag[n];
    n++;
  }
  buf[n++] = '=';
  for(int i = 15; i >= 0; i--) {
    uint64_t d = (v >> (4 * i)) & 15;
    buf[n++] = d < 10 ? '0' + d : 'a' + d - 10;
  }
  buf[n++] = '\n';
  htif_write(buf, n);
}

#define DEV ((volatile uint8_t *)0x70000000UL)
#define Q(off) (*(volatile uint64_t *)(DEV + (off)))
#define STATUS_VA ((volatile uint64_t *)(DEV + 0x220))

#define OP_READ 1
#define OP_WRITE 2
#define OP_CODE 3
#define F_D3 0x10
#define F_D2 0x20

/* toy_pal's 0x8xxxxxxx alias : va = pa + 0x5fffe000 */
#define ALIAS_OFF 0x5fffe000UL
#define L1D_SIZE 0x10000UL

/* 128 KB : line offsets below 64 KB are tested, +64 KB is the L1D conflict */
static uint8_t buf[0x20000] __attribute__((aligned(0x10000)));
static uint32_t codebuf[16] __attribute__((aligned(64)));

static uint64_t fails = 0;

static uint64_t pattern(uint64_t seed, uint64_t pa8) {
  return seed ^ (pa8 * 0x9e3779b97f4a7c15UL);
}

static uint64_t pa_of(uint64_t off) {
  return (uint64_t)buf + off;
}

static volatile uint64_t *va_id(uint64_t off) {
  return (volatile uint64_t *)pa_of(off);
}

static volatile uint64_t *va_alias(uint64_t off) {
  return (volatile uint64_t *)(pa_of(off) + ALIAS_OFF);
}

/* a0 = line va, a1 = STATUS va, a2 = another line va : returns STATUS.
 * bsr pushes 1: on the RAS; the ret goes to 3: instead, and its target hangs
 * on the (slow, uncached) status load, so the front end runs the loads at 1:
 * on the wrong path meanwhile - L1D refills the program never retires */
uint64_t spec_poll(volatile uint64_t *line, volatile uint64_t *status, volatile uint64_t *line2);
asm(".text\n"
    ".align 4\n"
    ".globl spec_poll\n"
    ".ent spec_poll\n"
    "spec_poll:\n"
    "\tmov $26, $3\n"
    "\tbsr $26, 2f\n"
    "1:\tldq $1, 0($16)\n"
    "\tldq $1, 0($18)\n"
    "\tbr $31, 1b\n"
    "3:\tmov $3, $26\n"
    "\tret $31, ($26), 1\n"
    "2:\tldq $0, 0($17)\n"
    "\tand $0, 0, $2\n"
    "\taddq $26, $2, $26\n"
    "\tlda $26, 12($26)\n"
    "\tret $31, ($26), 1\n"
    ".end spec_poll\n");

static void dma_doit(uint64_t op, uint64_t pa, uint64_t nlines, uint64_t seed) {
  Q(0x200) = pa;
  Q(0x208) = nlines;
  Q(0x210) = seed;
  /* the device write is ordered after the CPU's stores (D4) */
  asm volatile("mb" ::: "memory");
  Q(0x218) = op;
  asm volatile("mb" ::: "memory");
}

static uint64_t dma_wait(void) {
  uint64_t st;
  do {
    st = *STATUS_VA;
  } while(st == 0);
  return st;
}

/* 0, data-dependent on v.  hanging the buffer address on the status value
 * orders the cached loads after the (uncached) status load without an mb,
 * so these cases test the snoops alone; mb_order below tests the mb */
static uint64_t dep0(uint64_t v) {
  uint64_t z;
  asm volatile("and %1, 0, %0" : "=r"(z) : "r"(v));
  return z;
}

static void check_status(const char *tag, uint64_t st) {
  if(st != 1) {
    fails++;
    print_hex(tag, st);
  }
}

/* nlines lines from off must hold pattern(seed) through va (identity or alias) */
static uint64_t check_lines(volatile uint64_t *(*va)(uint64_t), uint64_t off, uint64_t nlines, uint64_t seed) {
  uint64_t bad = 0;
  for(uint64_t i = 0; i < 2 * nlines; i++) {
    uint64_t pa8 = pa_of(off) + 8 * i;
    if(va(off)[i] != pattern(seed, pa8)) {
      bad++;
    }
  }
  return bad;
}

static void fill_lines(volatile uint64_t *(*va)(uint64_t), uint64_t off, uint64_t nlines, uint64_t v) {
  for(uint64_t i = 0; i < 2 * nlines; i++) {
    va(off)[i] = v + i;
  }
}

static uint64_t touch_lines(volatile uint64_t *(*va)(uint64_t), uint64_t off, uint64_t nlines) {
  uint64_t sum = 0;
  for(uint64_t i = 0; i < 2 * nlines; i++) {
    sum += va(off)[i];
  }
  return sum;
}

/* every page of the first 64 KB : every L1D colour */
static uint64_t page_off(int p, int k) {
  return 0x2000UL * p + 0x100UL * k;
}

int main(void) {
  uint64_t bad, st;

  /* rd_l1d : dirty in the L1D, DMA read */
  for(int p = 0; p < 8; p++) {
    fill_lines(va_id, page_off(p, 0), 4, 0x1000UL * p + 0x11);
    dma_doit(OP_READ, pa_of(page_off(p, 0)), 4, 0);
    check_status("rd_l1d", dma_wait());
  }
  htif_write("rd_l1d done\n", 12);

  /* rd_l2 : dirty in the L2 only (the L1D conflict line evicted it) */
  for(int p = 0; p < 8; p++) {
    fill_lines(va_id, page_off(p, 1), 4, 0x2000UL * p + 0x22);
    touch_lines(va_id, page_off(p, 1) + L1D_SIZE, 4);
    dma_doit(OP_READ, pa_of(page_off(p, 1)), 4, 0);
    check_status("rd_l2", dma_wait());
  }
  htif_write("rd_l2 done\n", 11);

  /* rd_alias : dirty in the L1D at the alias colour */
  for(int p = 0; p < 8; p++) {
    fill_lines(va_alias, page_off(p, 2), 4, 0x3000UL * p + 0x33);
    dma_doit(OP_READ, pa_of(page_off(p, 2)), 4, 0);
    check_status("rd_alias", dma_wait());
  }
  htif_write("rd_alias done\n", 14);

  /* wr_clean : cached clean, through both colours, then DMA write */
  for(int p = 0; p < 8; p++) {
    uint64_t seed = 0xc1ea0000UL + p;
    touch_lines(va_id, page_off(p, 3), 2);
    touch_lines(va_alias, page_off(p, 3) + 0x20, 2);
    dma_doit(OP_WRITE, pa_of(page_off(p, 3)), 4, seed);
    st = dma_wait();
    check_status("wr_clean", st);
    bad = check_lines(va_id, page_off(p, 3) + dep0(st), 4, seed) + check_lines(va_alias, page_off(p, 3) + dep0(st), 4, seed);
    if(bad) {
      fails++;
      print_hex("wr_clean_bad", ((uint64_t)p << 32) | bad);
    }
  }
  htif_write("wr_clean done\n", 14);

  /* wr_dirty : dirty, through both colours, then DMA write */
  for(int p = 0; p < 8; p++) {
    uint64_t seed = 0xd1d10000UL + p;
    fill_lines(va_id, page_off(p, 4), 2, 0x4444);
    fill_lines(va_alias, page_off(p, 4) + 0x20, 2, 0x5555);
    dma_doit(OP_WRITE, pa_of(page_off(p, 4)), 4, seed);
    st = dma_wait();
    check_status("wr_dirty", st);
    bad = check_lines(va_alias, page_off(p, 4) + dep0(st), 4, seed) + check_lines(va_id, page_off(p, 4) + dep0(st), 4, seed);
    if(bad) {
      fails++;
      print_hex("wr_dirty_bad", ((uint64_t)p << 32) | bad);
    }
  }
  htif_write("wr_dirty done\n", 14);

  /* d3 : the CPU evicts its dirty line while the harness holds the L2, so the
   * writeback is latched when the PRE probes; write and read ops, both colours */
  for(int k = 0; k < 32; k++) {
    int p = k & 7;
    int alias = (k >> 3) & 1;
    int wr = (k >> 4) & 1;
    uint64_t off = page_off(p, 5 + alias) + 0x10 * (k & 3);
    volatile uint64_t *(*va)(uint64_t) = alias ? va_alias : va_id;
    uint64_t seed = 0xd3000000UL + k;
    fill_lines(va, off, 1, 0x6000UL + k);
    /* the conflict line's page into the DTB now (another L1D set) : a DTB miss
     * on the evicting load would run PAL, whose loads wait out the busy L2 */
    (void)va(off + L1D_SIZE + 0x800)[0];
    dma_doit((wr ? OP_WRITE : OP_READ) | F_D3, pa_of(off), 1, seed);
    /* evict the dirty line (a writeback) only after DOIT : rc is serializing
     * (it waits for the ROB to drain, DOIT included),
     * and the evicting load's address hangs on its result */
    {
      uint64_t f;
      asm volatile("rc %0" : "=r"(f) :: "memory");
      (void)va(off + L1D_SIZE + dep0(f))[0];
    }
    st = dma_wait();
    check_status(wr ? "d3_wr" : "d3_rd", st);
    if(wr) {
      bad = check_lines(va, off + dep0(st), 1, seed);
      if(bad) {
	fails++;
	print_hex("d3_wr_bad", ((uint64_t)k << 32) | bad);
      }
    }
  }
  htif_write("d3 done\n", 8);

  /* d2 : clean cached lines, DMA write that waits for a refill of each line
   * between PRE and the write (wrong-path loads from spec_poll) */
  for(int r = 0; r < 4; r++) {
    uint64_t off = page_off(2 * r, 7);
    uint64_t seed = 0xd2000000UL + r;
    int alias = r & 1;
    volatile uint64_t *(*va)(uint64_t) = alias ? va_alias : va_id;
    uint64_t i = 0;
    touch_lines(va, off, 4);
    dma_doit(OP_WRITE | F_D2, pa_of(off), 4, seed);
    do {
      st = spec_poll(va(off + 0x10 * (i & 3)), STATUS_VA, va(off + 0x10 * ((i + 1) & 3)));
      i++;
    } while(st == 0);
    check_status("d2", st);
    bad = check_lines(va, off + dep0(st), 4, seed);
    if(bad) {
      fails++;
      print_hex("d2_bad", ((uint64_t)r << 32) | bad);
    }
  }
  htif_write("d2 done\n", 8);

  /* mb_order : a driver's poll, ordered by mb alone (no dep0).  a clean
   * cached line, a one-line DMA write, a register-only delay, ONE uncached
   * status read, mb, then the cached load.  sweeping the delay walks the
   * write across the status load's flight time; whenever the status says
   * done the load must see the new data.  without mb (-DNO_MB, the negative
   * control) the cached load can hit the stale line before the status load
   * returns. */
  {
    uint64_t stale = 0, seen_done = 0;
    for(uint64_t d = 0; d < 400; d++) {
      uint64_t seed = 0xbb000000UL + d;
      uint64_t off = page_off((int)(d & 7), 7);
      uint64_t v, x = d;
      touch_lines(va_id, off, 1);
      /* dma_doit without its trailing mb : that mb drains until DOIT is done,
       * which lets the whole DMA finish before the status read issues */
      Q(0x200) = pa_of(off);
      Q(0x208) = 1;
      Q(0x210) = seed;
      asm volatile("mb" ::: "memory");
      Q(0x218) = OP_WRITE;
      for(uint64_t k = 0; k < d; k++) {
	asm volatile("addq %0, 1, %0" : "+r"(x));
      }
      st = *STATUS_VA;
#ifndef NO_MB
      asm volatile("mb" ::: "memory");
#endif
      v = va_id(off)[0];
      if(st == 1) {
	seen_done++;
	if(v != pattern(seed, pa_of(off))) {
	  stale++;
	}
      }
      else {
	check_status("mb_order", dma_wait());
      }
    }
    if(stale) {
      fails++;
      print_hex("mb_order_stale", stale);
    }
    print_hex("mb_order_done", seen_done);
  }
  htif_write("mb_order done\n", 14);

  /* icode : run code from codebuf, DMA new code over it, IMB, run again */
  {
    uint64_t (*fn)(void) = (uint64_t (*)(void))codebuf;
    uint64_t v;
    codebuf[0] = 0x201f0000U | 0x111;   /* lda v0, 0x111(zero) */
    codebuf[1] = 0x6bfa8001U;           /* ret zero, (ra), 1 */
    asm volatile("mb" ::: "memory");
    asm volatile("call_pal 0x86" ::: "memory");   /* imb */
    v = fn();
    if(v != 0x111) {
      fails++;
      print_hex("icode_old", v);
    }
    for(int r = 0; r < 3; r++) {
      uint64_t seed = 0x222 + 0x100 * r;
      dma_doit(OP_CODE, (uint64_t)codebuf, 1, seed);
      check_status("icode", dma_wait());
      asm volatile("call_pal 0x86" ::: "memory");   /* imb */
      v = fn();
      if(v != seed) {
	fails++;
	print_hex("icode_new", v);
      }
    }
  }
  htif_write("icode done\n", 11);

  print_hex("fails", fails);
  if(fails == 0) {
    htif_write("dma snoop test PASS\n", 20);
  }
  else {
    htif_write("dma snoop test FAIL\n", 20);
  }
  terminate(fails);
  return 0;
}
