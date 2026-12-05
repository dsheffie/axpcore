/* store-to-load forwarding: back-to-back st/ld pairs of every size and
 * offset in a 16-byte line, two-store merges, partial overlaps (must
 * wait for the store) and a random st/ld mix; results checksummed.
 * co-sim harness as alpha_cosim_test.c : I/O and exit
 * go through the htif convention the RTL harness understands - magic
 * mem block + tohost + call_pal 0xb0 (decoded to MONITOR).  results
 * come back in memory, so the ISS checker stays in lockstep with no
 * register injection.
 *
 * build:
 *  alpha-linux-gnu-gcc-10 -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles \
 *    -static -Wl,-Ttext-segment=0x20000000 alpha_start.S \
 *    alpha_stfwd_test.c -o alpha_stfwd_test
 */
#include <stdint.h>

volatile uint64_t tohost __attribute__((aligned(64)));
volatile uint64_t fromhost __attribute__((aligned(64)));

uint64_t stack[1024] __attribute__((aligned(16)));
asm(".globl stack_end\nstack_end = stack+8192");

static volatile uint64_t htif_buf[8] __attribute__((aligned(64)));

static void htif_write(const char *buf, uint64_t len) {
  htif_buf[0] = 64; /* SYS_write */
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
  char buf[32];
  long n = 0;
  while(tag[n]) {
    buf[n] = tag[n];
    n++;
  }
  buf[n++] = '=';
  for(int i = 15; i >= 0; i--) {
    uint64_t nib = (v >> (4*i)) & 0xf;
    buf[n++] = (nib < 10) ? ('0' + nib) : ('a' + nib - 10);
  }
  buf[n++] = '\n';
  htif_write(buf, n);
}

static inline uint64_t xorshift64(uint64_t x) {
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  return x;
}


uint64_t buf[4] __attribute__((aligned(64)));

#define ST_LD(st, ld, soff, loff) \
  static inline uint64_t st##_##ld##_##soff##_##loff(volatile void *p, uint64_t v) { \
    uint64_t t; \
    asm volatile(#st " %1," #soff "(%2)\n\t" #ld " %0," #loff "(%2)" \
		 : "=&r"(t) : "r"(v), "r"(p) : "memory"); \
    return t; \
  }

/* full cover: same size, same address */
ST_LD(stb, ldbu, 3, 3)
ST_LD(stw, ldwu, 6, 6)
ST_LD(stl, ldl, 12, 12)
ST_LD(stq, ldq, 8, 8)
/* full cover: narrower load inside a wider store */
ST_LD(stq, ldbu, 8, 13)
ST_LD(stq, ldwu, 0, 2)
ST_LD(stq, ldl, 8, 12)
ST_LD(stl, ldwu, 4, 6)
ST_LD(stl, ldbu, 0, 3)
/* partial cover: wider load over a narrower store (waits) */
ST_LD(stb, ldq, 9, 8)
ST_LD(stw, ldl, 2, 0)
ST_LD(stl, ldq, 4, 0)
/* no overlap, same line */
ST_LD(stq, ldq, 0, 8)
ST_LD(stb, ldbu, 1, 2)

/* two stl then one ldq over both (merge) */
static inline uint64_t stl2_ldq(volatile void *p, uint64_t a, uint64_t b) {
  uint64_t t;
  asm volatile("stl %1,0(%3)\n\tstl %2,4(%3)\n\tldq %0,0(%3)"
	       : "=&r"(t) : "r"(a), "r"(b), "r"(p) : "memory");
  return t;
}
/* stq then an overlapping stb, then ldq (youngest byte wins) */
static inline uint64_t stq_stb_ldq(volatile void *p, uint64_t a, uint64_t b) {
  uint64_t t;
  asm volatile("stq %1,8(%3)\n\tstb %2,10(%3)\n\tldq %0,8(%3)"
	       : "=&r"(t) : "r"(a), "r"(b), "r"(p) : "memory");
  return t;
}
/* stb then a covering stq then ldbu (older byte overwritten) */
static inline uint64_t stb_stq_ldbu(volatile void *p, uint64_t a, uint64_t b) {
  uint64_t t;
  asm volatile("stb %1,3(%3)\n\tstq %2,0(%3)\n\tldbu %0,3(%3)"
	       : "=&r"(t) : "r"(a), "r"(b), "r"(p) : "memory");
  return t;
}
/* 8 stb then ldq */
static inline uint64_t stb8_ldq(volatile void *p, uint64_t a) {
  uint64_t t;
  asm volatile("stb %1,0(%2)\n\tsrl %1,8,%1\n\tstb %1,1(%2)\n\tsrl %1,8,%1\n\t"
	       "stb %1,2(%2)\n\tsrl %1,8,%1\n\tstb %1,3(%2)\n\tsrl %1,8,%1\n\t"
	       "stb %1,4(%2)\n\tsrl %1,8,%1\n\tstb %1,5(%2)\n\tsrl %1,8,%1\n\t"
	       "stb %1,6(%2)\n\tsrl %1,8,%1\n\tstb %1,7(%2)\n\tldq %0,0(%2)"
	       : "=&r"(t), "+r"(a) : "r"(p) : "memory");
  return t;
}

int main(void) {
  volatile uint8_t *p = (volatile uint8_t *)buf;
  uint64_t x = 0x0123456789abcdefUL;
  uint64_t sum = 0;
  buf[0] = 0x1111111111111111UL;
  buf[1] = 0x2222222222222222UL;
  print_hex("a0", stb_ldbu_3_3(p, 0xa5));
  print_hex("a1", stw_ldwu_6_6(p, 0xbeef));
  print_hex("a2", stl_ldl_12_12(p, 0x80000001UL));
  print_hex("a3", stq_ldq_8_8(p, 0xfedcba9876543210UL));
  print_hex("b0", stq_ldbu_8_13(p, 0x0807060504030201UL));
  print_hex("b1", stq_ldwu_0_2(p, 0x1817161514131211UL));
  print_hex("b2", stq_ldl_8_12(p, 0xf8f7f6f5f4f3f2f1UL));
  print_hex("b3", stl_ldwu_4_6(p, 0x44332211UL));
  print_hex("b4", stl_ldbu_0_3(p, 0x99887766UL));
  print_hex("c0", stb_ldq_9_8(p, 0x5a));
  print_hex("c1", stw_ldl_2_0(p, 0x7777));
  print_hex("c2", stl_ldq_4_0(p, 0xcafef00dUL));
  print_hex("d0", stq_ldq_0_8(p, 0x3333333333333333UL));
  print_hex("d1", stb_ldbu_1_2(p, 0x44));
  print_hex("e0", stl2_ldq(p, 0x89abcdefUL, 0x01234567UL));
  print_hex("e1", stq_stb_ldq(p, 0x0f0e0d0c0b0a0908UL, 0xee));
  print_hex("e2", stb_stq_ldbu(p, 0x11, 0xa1a2a3a4a5a6a7a8UL));
  print_hex("e3", stb8_ldq(p, 0x8877665544332211UL));
  /* random st/ld mix over one line */
  for(int i = 0; i < 4000; i++) {
    x = xorshift64(x);
    uint64_t off = x & 15;
    uint64_t v = x >> 7;
    switch((x >> 4) & 7)
      {
      case 0: p[off] = v; break;
      case 1: *(volatile uint16_t *)(p + (off & ~1UL)) = v; break;
      case 2: *(volatile uint32_t *)(p + (off & ~3UL)) = v; break;
      case 3: *(volatile uint64_t *)(p + (off & ~7UL)) = v; break;
      case 4: sum = sum * 31 + p[off]; break;
      case 5: sum = sum * 31 + *(volatile uint16_t *)(p + (off & ~1UL)); break;
      case 6: sum = sum * 31 + (uint64_t)(int64_t)*(volatile int32_t *)(p + (off & ~3UL)); break;
      default: sum = sum * 31 + *(volatile uint64_t *)(p + (off & ~7UL)); break;
      }
  }
  print_hex("rnd", sum);
  print_hex("m0", buf[0]);
  print_hex("m1", buf[1]);
  /* a store/reload loop: timing shows forwarding */
  uint64_t acc = 0;
  volatile uint64_t *q = &buf[2];
  for(int i = 0; i < 2000; i++) {
    *q = acc + i;
    acc = *q * 3;
  }
  print_hex("loop", acc);
  terminate(0);
  return 0;
}
