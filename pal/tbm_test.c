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


static uint64_t pal_rec(uint64_t off) {
  register uint64_t a0 asm("$16") = off;
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x97" : "=r"(v0) : "r"(a0) : "memory");
  return v0;
}

static inline uint64_t rpcc(void) {
  uint64_t c;
  asm volatile("rpcc %0" : "=r"(c));
  return c & 0xffffffffUL;
}

/* DTB-miss cost : dependent chase over n 8 KB pages, one line per page at
 * offset i*16 (distinct L1D sets).  n=16 fits the 48-entry DTB, n=96 misses
 * on every access (round robin, cyclic). */
static char pages[96 * 8192] __attribute__((aligned(8192)));

static uint64_t run(int n, long acc) {
  for(int i = 0; i < n; i++) {
    int j = (i + 1 == n) ? 0 : i + 1;
    *(void **)(pages + i * 8192 + i * 16) = pages + j * 8192 + j * 16;
  }
  void **q = (void **)pages;
  for(long i = 0; i < 2 * n; i++) {
    q = (void **)*q;
  }
  uint64_t m0 = pal_rec(0x10);
  uint64_t c0 = rpcc();
  for(long i = 0; i < acc; i += 8) {
    q = (void **)*q; q = (void **)*q; q = (void **)*q; q = (void **)*q;
    q = (void **)*q; q = (void **)*q; q = (void **)*q; q = (void **)*q;
  }
  uint64_t c1 = rpcc();
  uint64_t m1 = pal_rec(0x10);
  print_hex("pages", n);
  print_hex("cycles_x100_per_acc", ((c1 - c0) & 0xffffffffUL) * 100 / acc);
  print_hex("misses", m1 - m0);
  return (uint64_t)q;
}

int main(void) {
  uint64_t x = run(16, 4096);
  x += run(96, 4096);
  print_hex("x", x != 0);
  htif_write("tbm done\n", 9);
  terminate(0);
  return 0;
}
