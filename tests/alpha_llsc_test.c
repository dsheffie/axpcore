/* LL/SC: stx_c clears the lock flag (success or fail); a failed
 * stx_c must not forward its data to a later same-line load.
 * co-sim harness as alpha_cosim_test.c : I/O and exit
 * go through the htif convention the RTL harness understands - magic
 * mem block + tohost + call_pal 0xb0 (decoded to MONITOR).  results
 * come back in memory, so the ISS checker stays in lockstep with no
 * register injection.
 *
 * build:
 *  alpha-linux-gnu-gcc-10 -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles \
 *    -static -Wl,-Ttext-segment=0x20000000 alpha_start.S \
 *    alpha_llsc_test.c -o alpha_llsc_test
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

uint64_t cell[8] __attribute__((aligned(64)));

static inline uint64_t ldq_l(volatile uint64_t *p) {
  uint64_t v;
  asm volatile("ldq_l %0,0(%1)" : "=r"(v) : "r"(p) : "memory");
  return v;
}
/* returns the stq_c success flag */
static inline uint64_t stq_c(volatile uint64_t *p, uint64_t v) {
  asm volatile("stq_c %0,0(%1)" : "+r"(v) : "r"(p) : "memory");
  return v;
}
static inline uint64_t stq_c_ldq(volatile uint64_t *p, uint64_t v, uint64_t *ld) {
  uint64_t t;
  /* failed stq_c immediately followed by a load of the same quad */
  asm volatile("stq_c %0,0(%2)\n\tldq %1,0(%2)" : "+r"(v), "=&r"(t) : "r"(p) : "memory");
  *ld = t;
  return v;
}

int main(void) {
  volatile uint64_t *p = cell;
  uint64_t ld;
  cell[0] = 0x1111;
  /* 1: plain ll/sc succeeds */
  ldq_l(p);
  print_hex("sc1", stq_c(p, 0x2222));
  print_hex("v1", cell[0]);
  /* 2: second stq_c with no ldq_l must fail (lock cleared by the first) */
  print_hex("sc2", stq_c(p, 0x3333));
  print_hex("v2", cell[0]);
  /* 3: a failed stq_c must not forward 0x4444 to the following load */
  print_hex("sc3", stq_c_ldq(p, 0x4444, &ld));
  print_hex("ld3", ld);
  print_hex("v3", cell[0]);
  /* 4: an ll/sc loop increments */
  for(int i = 0; i < 16; i++) {
    uint64_t ok;
    do {
      uint64_t v = ldq_l(p);
      ok = stq_c(p, v + 1);
    } while(!ok);
  }
  print_hex("v4", cell[0]);
  terminate(0);
  return 0;
}
