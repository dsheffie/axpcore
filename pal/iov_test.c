/* integer /V overflow trap test (PALCODE.md phase 2d) : runs under
 * pal/toy_pal on the RTL with the checker (axpcore --palcode).
 *
 * addl/v addq/v subl/v subq/v mull/v mulq/v at an overflowing and a
 * non-overflowing operand pair (boundaries : 0x7fffffff + 1, INT64_MIN - 1,
 * -2^31 * -1, 2^32 * 2^31, ...).  an overflow writes Rc and takes ARITH
 * with EXC_SUM = IOV | INT | REG (toy_pal records it and returns past the
 * instruction).  the checker compares every Rc and the recorded EXC_SUMs
 * against alpha_interp.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/iov_test.c -o pal/iov_test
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

/* toy_pal records at phys 0x17f00 + off : 0x58 ARITH traps, 0x60 last EXC_SUM */
static uint64_t pal_rec(uint64_t off) {
  register uint64_t a0 asm("$16") = off;
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x97" : "=r"(v0) : "r"(a0) : "memory");
  return v0;
}

static uint64_t g_res;

/* "insn $1, $2, $3" : the trap count delta; the result in g_res */
#define V2(insn, a, b) ({						\
      uint64_t t0 = pal_rec(0x58);					\
      register uint64_t ra asm("$1") = (a);				\
      register uint64_t rb asm("$2") = (b);				\
      register uint64_t rc asm("$3");					\
      asm volatile(insn " $1, $2, $3" : "=r"(rc) : "r"(ra), "r"(rb) : "memory"); \
      g_res = rc;							\
      pal_rec(0x58) - t0;						\
    })

static void check(const char *tag, uint64_t taken) {
  print_hex(tag, taken);
  print_hex("  res", g_res);
  if(taken) {
    print_hex("  sum", pal_rec(0x60));
  }
}

int main(void) {
  check("addl_v_ovf", V2("addl/v", 0x7fffffffUL, 1));
  check("addl_v_ok", V2("addl/v", 0x7ffffffeUL, 1));
  check("addl_v_neg_ovf", V2("addl/v", 0xffffffff80000000UL, 0xffffffffffffffffUL));
  check("addl_v_hi_ignored", V2("addl/v", 0x1234567800000001UL, 2));
  check("subl_v_ovf", V2("subl/v", 0xffffffff80000000UL, 1));
  check("subl_v_ok", V2("subl/v", 0, 0x7fffffffUL));
  check("addq_v_ovf", V2("addq/v", 0x7fffffffffffffffUL, 1));
  check("addq_v_ok", V2("addq/v", 0x8000000000000000UL, 0x7fffffffffffffffUL));
  check("subq_v_ovf", V2("subq/v", 0x8000000000000000UL, 1));
  check("subq_v_ok", V2("subq/v", 0xffffffffffffffffUL, 0x7fffffffffffffffUL));
  check("mull_v_ovf", V2("mull/v", 0xffffffff80000000UL, 0xffffffffffffffffUL));
  check("mull_v_ok", V2("mull/v", 0xffffffffffff8000UL, 0x10000UL));
  check("mull_v_ovf2", V2("mull/v", 0x10000UL, 0x8000UL));
  check("mulq_v_ovf", V2("mulq/v", 1UL << 32, 1UL << 31));
  check("mulq_v_ok", V2("mulq/v", 0xffffffff80000000UL, 1UL << 32));
  check("mulq_v_min_ovf", V2("mulq/v", 0x8000000000000000UL, 0xffffffffffffffffUL));

  /* literal operand */
  {
    uint64_t t0 = pal_rec(0x58);
    register uint64_t ra asm("$1") = 0x7fffffffffffff00UL;
    register uint64_t rc asm("$3");
    asm volatile("addq/v $1, 255, $3" : "=r"(rc) : "r"(ra) : "memory");
    g_res = rc;
    check("addq_v_lit_ok", pal_rec(0x58) - t0);
    t0 = pal_rec(0x58);
    ra = 0x7fffffffffffff01UL;
    asm volatile("addq/v $1, 255, $3" : "=r"(rc) : "r"(ra) : "memory");
    g_res = rc;
    check("addq_v_lit_ovf", pal_rec(0x58) - t0);
  }

  htif_write("iov test done\n", 14);
  terminate(0);
  return 0;
}
