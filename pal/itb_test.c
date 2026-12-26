/* ITB substrate test (PALCODE.md phase 2c, I-side) : runs under
 * pal/toy_pal on the RTL with the checker (axpcore --palcode), where
 * the checker takes the real 21264 path (ITB, superpages, traps).
 *
 *  - every page is reached through ITB misses that toy_pal fills with
 *    an identity map, from the first instruction on
 *  - translation : a function called through its 0x3xxxxxxx alias
 *    (toy_pal maps it to pa - 0x10000000) returns the same value
 *  - ITB_IA : after an invalidate (and an imb), fetch misses again
 *  - IACV : the 0x4xxxxxxx alias maps without read enables; calling
 *    through it takes exactly one IACV, which returns to the caller
 *  - IMB (IC_FLUSH) : rewritten code runs after an imb
 *
 * the RTL may take extra ITB misses (speculative fetch, no Icache in
 * front of the ITB) and the checker takes them with it, so only
 * relations between the counts are printed.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/itb_test.c -o pal/itb_test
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

/* the function fetched through the aliases : no data references and
 * only constants lda/ldah can build (a 64-bit constant would come from
 * the literal pool through gp, which the callee rebuilds from the
 * alias pc), so it runs unchanged from any mapping.  it sits on its
 * own 8 KB page, so calling it after ITB_IA takes a fresh miss */
typedef uint64_t (*fn_t)(uint64_t);
__attribute__((noinline, noclone, aligned(8192))) uint64_t mix(uint64_t x) {
  for(int i = 0; i < 8; i++) {
    x = (x << 7 | x >> 57) ^ (x * 0x2c1b3c6dUL);
  }
  return x;
}
static volatile uint64_t g_sink;
static volatile uint32_t smc_code[2048] __attribute__((aligned(8192)));

int main(void) {
  uint64_t m0 = itb_misses();
  print_hex("misses_at_start_nonzero", m0 != 0);

  uint64_t direct = mix(0x1234);
  fn_t alias = (fn_t)((uint64_t)&mix + 0x10000000UL);
  uint64_t via = alias(0x1234);
  print_hex("alias_matches", via == direct);
  print_hex("mix", via);

  itb_ia();
  /* imb : the 21264 Icache outlives its ITB entries, so the lines fetched
   * (speculatively or not) before the invalidate would still hit */
  asm volatile("call_pal 0x86" ::: "memory");
  uint64_t m1 = itb_misses();
  g_sink = mix(1);   /* a pure call with its result unused is deleted */
  uint64_t m2 = itb_misses();
  print_hex("missed_after_ia", m2 > m1);

  uint64_t a0 = iacv_faults();
  fn_t noread = (fn_t)((uint64_t)&mix + 0x20000000UL);
  (void)noread(5);
  uint64_t a1 = iacv_faults();
  print_hex("iacv_taken", a1 - a0);

  /* self-modifying code : the Icache is not coherent with stores, IMB
   * (toy_pal : IC_FLUSH) makes new code visible.  the buffer is on its
   * own page in .data, reached through the identity ITB map */
  smc_code[0] = 0x201f002a;   /* lda v0, 42(zero) */
  smc_code[1] = 0x6bfa8001;   /* ret (ra) */
  asm volatile("call_pal 0x86" ::: "memory");
  fn_t smc = (fn_t)(uint64_t)smc_code;
  uint64_t s0 = smc(0);
  smc_code[0] = 0x201f002b;   /* lda v0, 43(zero) */
  asm volatile("call_pal 0x86" ::: "memory");
  uint64_t s1 = smc(0);
  print_hex("smc", (s0 << 8) | s1);

  htif_write("itb test done\n", 14);
  terminate(0);
  return 0;
}
