/* CIX count ops (ctlz/cttz/ctpop) incl. a zero source, register and
 * literal forms; co-sim harness as alpha_cosim_test.c : I/O and exit
 * go through the htif convention the RTL harness understands - magic
 * mem block + tohost + call_pal 0xb0 (decoded to MONITOR).  results
 * come back in memory, so the ISS checker stays in lockstep with no
 * register injection.
 *
 * build:
 *  alpha-linux-gnu-gcc-10 -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles \
 *    -static -Wl,-Ttext-segment=0x20000000 alpha_start.S \
 *    alpha_cix_test.c -o alpha_cix_test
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

#define CIX_OP(op, x) ({ uint64_t _r; \
  asm volatile(".arch ev67\n\t" op " %1,%0\n\t.arch ev4" : "=r"(_r) : "r"(x)); _r; })

int main(void) {
  uint64_t r = 0x123456789abcdef1UL;
  uint64_t acc = 0;
  /* zero first: ctlz/cttz(0) = 64 architecturally */
  volatile uint64_t zero = 0;
  uint64_t z = zero;
  print_hex("ctlz0", CIX_OP("ctlz", z));
  print_hex("cttz0", CIX_OP("cttz", z));
  print_hex("ctpop0", CIX_OP("ctpop", z));
  uint64_t lz, tz;
  asm volatile(".arch ev67\n\tctlz $31,%0\n\tcttz $31,%1\n\t.arch ev4" : "=r"(lz), "=r"(tz));
  print_hex("ctlz_r31", lz);
  print_hex("cttz_r31", tz);
  for(int i = 0; i < 256; i++) {
    r = xorshift64(r);
    uint64_t v = (i & 3) == 0 ? 0 : (i & 3) == 1 ? (r & (r >> 17) & (r >> 33)) : r;
    acc = acc * 31 + CIX_OP("ctlz", v);
    acc = acc * 31 + CIX_OP("cttz", v);
    acc = acc * 31 + CIX_OP("ctpop", v);
  }
  print_hex("acc", acc);
  terminate(0);
  return 0;
}
