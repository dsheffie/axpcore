/* return-stack stress: deep recursion with data-dependent call/no-call
 * and an indirect call table, so mispredicted rets and calls retire.
 * co-sim harness as alpha_cosim_test.c : I/O and exit
 * go through the htif convention the RTL harness understands - magic
 * mem block + tohost + call_pal 0xb0 (decoded to MONITOR).  results
 * come back in memory, so the ISS checker stays in lockstep with no
 * register injection.
 *
 * build:
 *  alpha-linux-gnu-gcc-10 -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles \
 *    -static -Wl,-Ttext-segment=0x20000000 alpha_start.S \
 *    alpha_ret_test.c -o alpha_ret_test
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

static uint64_t seed = 0x9e3779b97f4a7c15UL;
__attribute__((noinline)) static uint64_t leaf(uint64_t x) { return x * 3 + 1; }
__attribute__((noinline)) static uint64_t walk(uint64_t d);
__attribute__((noinline)) static uint64_t f1(uint64_t d) { return walk(d) + 1; }
__attribute__((noinline)) static uint64_t f2(uint64_t d) { return leaf(d) ^ walk(d); }
static uint64_t (*volatile tbl[2])(uint64_t) = { f1, f2 };
__attribute__((noinline)) static uint64_t walk(uint64_t d) {
  if(d == 0) return leaf(seed);
  seed = xorshift64(seed);
  if(seed & 1) return tbl[(seed >> 1) & 1](d - 1);
  return leaf(d) + walk(d - 1);
}

int main(void) {
  uint64_t acc = 0;
  for(int i = 0; i < 3000; i++) {
    acc += walk(3 + (i & 3));
  }
  print_hex("acc", acc);
  terminate(0);
  return 0;
}
