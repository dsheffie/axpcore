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
  char buf[40];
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

static uint64_t itb_misses(void) {
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x94" : "=r"(v0) :: "memory");
  return v0;
}

static uint64_t iacv_faults(void) {
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x96" : "=r"(v0) :: "memory");
  return v0;
}

static void itb_ia(void) {
  asm volatile("call_pal 0x95" ::: "memory");
}


/* five functions, each on its own 8 KB page, called round robin : more
 * pages than micro-ITB entries, so every call can miss the micro-ITB and
 * refill from the 48-way; an ITB_IA midway forces real ITB misses too */
#define F(n, k) __attribute__((noinline, noclone, aligned(8192))) uint64_t f##n(uint64_t x) { \
    return (x << k | x >> (64 - k)) ^ (x * 0x9e3779b1UL); }
F(0, 3) F(1, 7) F(2, 11) F(3, 13) F(4, 17)
typedef uint64_t (*fn_t)(uint64_t);
static fn_t const fns[5] = {f0, f1, f2, f3, f4};
static volatile uint64_t g_sink;

int main(void) {
  uint64_t x = 0x1234;
  for(int i = 0; i < 400; i++) {
    x = fns[i % 5](x);
    if(i == 200) {
      itb_ia();
      /* imb : the Icache outlives its ITB entries, and the RTL and the ISS
       * need not hold the same lines (see itb_test) */
      asm volatile("call_pal 0x86" ::: "memory");
    }
    /* alias pages too : 0x3xxxxxxx maps to pa - 0x10000000 */
    if((i & 31) == 7) {
      fn_t alias = (fn_t)((uint64_t)fns[(i >> 5) % 5] + 0x10000000UL);
      x ^= alias(x);
    }
  }
  g_sink = x;
  print_hex("uitb_x", x);
  print_hex("misses_nonzero", itb_misses() != 0);
  htif_write("uitb test done\n", 15);
  terminate(0);
  return 0;
}
