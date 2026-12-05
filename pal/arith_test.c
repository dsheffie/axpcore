/* FP arithmetic trap test (PALCODE.md phase 2d) : runs under pal/toy_pal on
 * the RTL with the checker (axpcore --palcode).
 *
 * toy_pal's ARITH handler counts the trap, records EXC_SUM, sets the FPCR
 * status bits of the exceptions it reports (SET_x) and returns past the
 * instruction, whose result is already written.  so a repeated exception
 * traps again only if its trap is enabled :
 *  - inexact, no /I     : traps once (status fresh), then not
 *  - overflow           : OVF is always enabled - traps both times
 *  - divide by zero     : DZE enabled - traps
 *  - mult/su underflow with FPCR UNFD : /S + UNFD suppress the enabled UNF
 *    trap, so only the fresh status traps; the result is a signed zero
 *  - denormal input     : an unmaskable INV, both times - until FPCR DNZ,
 *    then it reads as zero and does not trap
 *  - cvttq/svc 1e30     : IOV (enabled by /V), wrapped result
 *  - cmptlt with a NaN  : INV
 * the checker compares every register and store, so the counts, EXC_SUMs
 * and results must match alpha_interp exactly.  $f30 belongs to toy_pal.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/arith_test.c -o pal/arith_test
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

static volatile uint64_t k[8] = {
  0x3ff0000000000000UL,   /* 0 : 1.0 */
  0x4008000000000000UL,   /* 1 : 3.0 */
  0x7e37e43c8800759cUL,   /* 2 : 1e300 */
  0x0000000000000000UL,   /* 3 : 0.0 */
  0x1f80000000000001UL,   /* 4 : 2^-519 (1 + 2^-52) : its square is an inexact denormal */
  0x0000000000000001UL,   /* 5 : smallest denormal */
  0x46293e5939a08ceaUL,   /* 6 : 1e30 */
  0x7ff8000000000000UL,   /* 7 : quiet NaN */
};
static volatile uint64_t out[16];

static uint64_t traps(void) {
  return pal_rec(0x58);
}

static void set_fpcr(uint64_t v) {
  static volatile uint64_t t;
  t = v;
  asm volatile("ldt $f10, 0(%0)\n\tmt_fpcr $f10" :: "r"(&t) : "$f10", "memory");
}

static uint64_t get_fpcr(void) {
  static volatile uint64_t t;
  asm volatile("mf_fpcr $f10\n\tstt $f10, 0(%0)" :: "r"(&t) : "$f10", "memory");
  return t;
}

/* run "op $f10, $f11, $f12" on k[ia], k[ib]; return the trap count delta,
 * the result in out[slot] */
#define OP2(insn, ia, ib, slot) ({					\
      uint64_t t0 = traps();						\
      asm volatile("ldt $f10, %1(%0)\n\t"				\
		   "ldt $f11, %2(%0)\n\t"				\
		   insn " $f10, $f11, $f12\n\t"				\
		   "stt $f12, %3(%4)"					\
		   :: "r"(k), "i"(8 * (ia)), "i"(8 * (ib)), "i"(8 * (slot)), "r"(out) \
		   : "$f10", "$f11", "$f12", "memory");			\
      traps() - t0;							\
    })
#define OP1(insn, ib, slot) ({						\
      uint64_t t0 = traps();						\
      asm volatile("ldt $f11, %1(%0)\n\t"				\
		   insn " $f11, $f12\n\t"				\
		   "stt $f12, %2(%3)"					\
		   :: "r"(k), "i"(8 * (ib)), "i"(8 * (slot)), "r"(out)	\
		   : "$f11", "$f12", "memory");				\
      traps() - t0;							\
    })

int main(void) {
  set_fpcr(0x0800000000000000UL);   /* normal rounding (DYN = 2), nothing else */

  print_hex("ine_1", OP2("divt", 0, 1, 0));
  print_hex("ine_1_sum", pal_rec(0x60));
  print_hex("ine_2", OP2("divt", 0, 1, 1));
  print_hex("one_third", out[1]);

  print_hex("ovf_1", OP2("mult", 2, 2, 2));
  print_hex("ovf_1_sum", pal_rec(0x60));
  print_hex("ovf_2", OP2("mult", 2, 2, 3));
  print_hex("ovf_res", out[3]);

  print_hex("dze", OP2("divt", 0, 3, 4));
  print_hex("dze_sum", pal_rec(0x60));
  print_hex("dze_res", out[4]);

  set_fpcr(get_fpcr() | (1UL << 61));   /* UNFD */
  print_hex("unf_1", OP2("mult/su", 4, 4, 5));
  print_hex("unf_1_sum", pal_rec(0x60));
  print_hex("unf_2", OP2("mult/su", 4, 4, 6));
  print_hex("unf_res", out[6]);

  print_hex("den_1", OP2("addt", 5, 0, 7));
  print_hex("den_1_sum", pal_rec(0x60));
  print_hex("den_2", OP2("addt", 5, 0, 8));
  set_fpcr(get_fpcr() | (1UL << 48));   /* DNZ */
  print_hex("den_dnz", OP2("addt", 5, 0, 9));
  print_hex("den_dnz_res", out[9]);

  print_hex("iov", OP1("cvttq/svc", 6, 10));
  print_hex("iov_sum", pal_rec(0x60));
  print_hex("iov_res", out[10]);

  print_hex("cmp_nan", OP2("cmptlt", 7, 0, 11));
  print_hex("cmp_nan_sum", pal_rec(0x60));

  print_hex("fpcr", get_fpcr());
  htif_write("arith test done\n", 16);
  terminate(0);
  return 0;
}
