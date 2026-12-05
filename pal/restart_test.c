/* color-based restart test (PALCODE.md phase 2e S4) : runs under pal/toy_pal
 * on the RTL with the checker (axpcore --palcode).
 *
 * a restart no longer waits for the memory system to go quiet : dead loads
 * of the flushed color stay in flight and their answers are dropped as
 * stale.  here both sides of an unpredictable, late-resolving branch load a
 * random line of a 2 MB table (an L1D and L2 miss), so the wrong path's
 * miss is still outstanding when the restart completes and its answer
 * arrives in the new color, after its ROB slot and physical register may
 * have been reused.  the checker compares every register and the stored
 * sums; the run prints [STALE] (answers dropped) so coverage is visible.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/restart_test.c -o pal/restart_test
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

#define LINES (1 << 15)                 /* 32K lines of 64 bytes : 2 MB */
static uint64_t table[LINES * 8] __attribute__((aligned(64)));
static volatile uint64_t out[64];

int main(void) {
  for(uint64_t i = 0; i < LINES; i++) {
    table[i * 8] = i * 0x9e3779b97f4a7c15UL;
  }

  uint64_t x = 12345, s = 0, taken = 0;
  for(int it = 0; it < 2000; it++) {
    x = x * 6364136223846793005UL + 1442695040888963407UL;
    /* hang x on dependent mulqs (value unchanged) : the branch resolves late */
    {
      uint64_t t;
      asm volatile("mulq %0, %0, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\tmulq %1, %1, %1\n\t"
		   "and %1, 0, %1\n\taddq %0, %1, %0"
		   : "+r"(x), "=&r"(t));
    }
    if(x >> 63) {
      s += table[((x >> 24) & (LINES - 1)) * 8];
      taken++;
    }
    else {
      s ^= table[((x >> 33) & (LINES - 1)) * 8] * 3;
    }
    out[it & 63] = s;
  }
  print_hex("taken", taken);
  print_hex("sum", s);

  htif_write("restart test done\n", 18);
  terminate(0);
  return 0;
}
