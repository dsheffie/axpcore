/* uncached I/O space test (PALCODE.md phase 2e S5) : runs under pal/toy_pal
 * on the RTL with the checker (axpcore --palcode).
 *
 * the harness puts a test device at PA 1 << 43 (uc_dev_t in top.cc) : 256
 * bytes of scratch, then a read counter at +0x100 that returns its count and
 * bumps it on every read.  toy_pal maps VA 0x7xxxxxxx onto it through the
 * DTB, so these are ordinary loads and stores whose translated PA<43> makes
 * them uncached.  the RTL and the checker each own a device; at the end the
 * harness compares their access logs beat for beat, so a duplicated, missing
 * or speculative device access fails even where no register shows it.
 *
 *  - quad / long / word / byte stores and loads, read back; a word written
 *    with ldq_u / stq_u (read-modify-write of the quadword)
 *  - a store, then a load of the same address, back to back
 *  - a byte store merged into a quadword read
 *  - the counter read three times : 0, 1, 2 (exactly once each)
 *  - counter loads under unpredictable branches : only the taken ones count
 *  - hw_stq_p / hw_ldq_p at the physical address (call_pal 0x92)
 *  - a DRAM line with the device's low 32 bits : kept, and not forwarded
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/uc_test.c -o pal/uc_test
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

/* call_pal 0x92 : phys[a0] <- a1, v0 <- phys[a0] */
static uint64_t pal_memtest(uint64_t pa, uint64_t v) {
  register uint64_t a0 asm("$16") = pa;
  register uint64_t a1 asm("$17") = v;
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x92" : "=r"(v0) : "r"(a0), "r"(a1) : "memory");
  return v0;
}

#define DEV ((volatile uint8_t *)0x70000000UL)
#define Q(off) (*(volatile uint64_t *)(DEV + (off)))
#define L(off) (*(volatile uint32_t *)(DEV + (off)))
#define W(off) (*(volatile uint16_t *)(DEV + (off)))
#define COUNTER Q(0x100)

static volatile uint64_t lcg_state = 12345;

int main(void) {
  Q(0x00) = 0x0123456789abcdefUL;
  print_hex("q", Q(0x00));
  L(0x08) = 0xdeadbeef;
  print_hex("l", L(0x08));
  /* BWX in asm : gcc -mcpu=ev4 -mbwx still emits ldq_u/stq_u sequences
   * for volatile narrow accesses (which the stq_u case below keeps) */
  {
    uint64_t r;
    asm volatile(".arch ev56\n\tstw %1, 0x0e(%2)\n\tldwu %0, 0x0e(%2)"
		 : "=&r"(r) : "r"(0xcafeUL), "r"(DEV) : "memory");
    print_hex("w", r);
    asm volatile(".arch ev56\n\tstb %1, 0x13(%2)\n\tldbu %0, 0x13(%2)"
		 : "=&r"(r) : "r"(0x5aUL), "r"(DEV) : "memory");
    print_hex("b", r);
  }
  print_hex("q8", Q(0x08));
  W(0x16) = 0xbeef;   /* ldq_u / insw / stq_u read-modify-write */
  print_hex("w_rmw", Q(0x10));

  /* store then load, back to back, in one asm so nothing sits between */
  {
    uint64_t r;
    asm volatile("stq %1, 0x20(%2)\n\tldq %0, 0x20(%2)"
		 : "=&r"(r) : "r"(0x1122334455667788UL), "r"(DEV) : "memory");
    print_hex("st_ld", r);
  }
  /* byte merged into the quadword */
  asm volatile(".arch ev56\n\tstb %0, 0x22(%1)" :: "r"(0xeeUL), "r"(DEV) : "memory");
  print_hex("merge", Q(0x20));

  print_hex("cnt0", COUNTER);
  print_hex("cnt1", COUNTER);
  print_hex("cnt2", COUNTER);

  /* counter reads behind unpredictable branches (LCG high bit) */
  {
    uint64_t taken = 0, sum = 0;
    for(int i = 0; i < 64; i++) {
      uint64_t x = lcg_state * 6364136223846793005UL + 1442695040888963407UL;
      lcg_state = x;
      /* hang x on eight dependent mulqs (value unchanged) so the branch
       * resolves late and a wrong-path counter load has time to issue */
      {
	uint64_t t;
	asm volatile("mulq %0, %0, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\t"
		     "mulq %1, %1, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\t"
		     "and %1, 0, %1\n\taddq %0, %1, %0"
		     : "+r"(x), "=&r"(t));
      }
      if(x >> 63) {
	sum += COUNTER;
	taken++;
      }
    }
    print_hex("taken", taken);
    print_hex("sum", sum);
    print_hex("cnt_after", COUNTER);
  }

  /* physical : PA<43> straight from PAL */
  print_hex("phys", pal_memtest((1UL << 43) + 0x30, 0x0badf00d0badf00dUL));
  print_hex("phys_virt", Q(0x30));

  /* aliasing : DRAM PA 0x40 has the device's +0x40 low 32 bits (the caches
   * tag only PA<31:0>).  a cached line there must survive the I/O accesses,
   * and an I/O store must not forward to the DRAM load behind it */
  {
    volatile uint64_t *dram = (volatile uint64_t *)0x40UL;   /* identity map */
    uint64_t r;
    *dram = 0x1111111111111111UL;
    asm volatile("stq %1, 0x40(%2)\n\tldq %0, 0(%3)"
		 : "=&r"(r) : "r"(0x2222222222222222UL), "r"(DEV), "r"(dram) : "memory");
    print_hex("alias_ld", r);
    print_hex("alias_dev", Q(0x40));
    print_hex("alias_dram", *dram);
  }

  htif_write("uc test done\n", 13);
  terminate(0);
  return 0;
}
