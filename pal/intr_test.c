/* FEN / interrupt test (PALCODE.md phase 2d) : runs under pal/toy_pal on
 * the RTL with the checker (axpcore --palcode).
 *
 *  - FEN : with PCTX[FPE] clear an FP instruction traps; toy_pal enables FP
 *    and re-runs it, so the result is still right and exactly one FEN is taken
 *  - software interrupt : IER enables the SIRs, SIRR raises SIR[1] from a
 *    CALL_PAL; the interrupt is taken at the instruction after it (ISUM and
 *    EXC_ADDR recorded by toy_pal, which clears SIRR)
 *  - AST : IER[13] with ASTER / ASTRR kernel set raises ISUM<3>; toy_pal
 *    clears ASTRR
 *  - RC / RS : intr_flag read then cleared / set, incl. on a wrong path
 * the checker compares every register, so the recorded EXC_ADDR / ISUM must
 * match the ISS's exactly.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/intr_test.c -o pal/intr_test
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

/* toy_pal records at phys 0x17f00 + off : 0x38 FEN, 0x40 interrupts,
 * 0x48 last ISUM, 0x50 last EXC_ADDR */
static uint64_t pal_rec(uint64_t off) {
  register uint64_t a0 asm("$16") = off;
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x97" : "=r"(v0) : "r"(a0) : "memory");
  return v0;
}

#define PAL1(fn, v) do {                                        \
    register uint64_t a0 asm("$16") = (v);                      \
    asm volatile("call_pal " #fn :: "r"(a0) : "memory");        \
  } while(0)

static volatile uint64_t fp_in[2] = {0x4004000000000000UL, 0x3ff8000000000000UL}; /* 2.5, 1.5 */
static volatile uint64_t fp_out;

int main(void) {
  /* FEN */
  PAL1(0x9b, 0);   /* FPE <- 0 */
  uint64_t f0 = pal_rec(0x38);
  /* FNOP (cpys f31,f31,f31) generates no exceptions (ARM A.4.4.1) : no FEN
   * with FPE clear.  Linux >= 6.x runs memmove's fnop padding so in early boot */
  asm volatile("fnop\n\t"
	       "fnop\n\t"
	       "unop\n\t"
	       "fnop" ::: "memory");
  print_hex("fnop_fen", pal_rec(0x38) - f0);
  asm volatile("ldt $f10, 0(%0)\n\t"
	       "ldt $f11, 8(%0)\n\t"
	       "addt $f10, $f11, $f12\n\t"
	       "stt $f12, 0(%1)"
	       :: "r"(fp_in), "r"(&fp_out) : "$f10", "$f11", "$f12", "memory");
  print_hex("fen_taken", pal_rec(0x38) - f0);
  print_hex("fp_sum", fp_out);

  /* software interrupt SIR[1] (SIRR / IER bit 15) */
  uint64_t i0 = pal_rec(0x40);
  PAL1(0x99, 0x1fffc000UL);   /* IER : every SIR */
  PAL1(0x9a, 1UL << 15);      /* SIRR : SIR[1] */
  uint64_t i1 = pal_rec(0x40);
  print_hex("sir_taken", i1 - i0);
  print_hex("sir_isum", pal_rec(0x48));
  print_hex("sir_exc_addr", pal_rec(0x50));

  /* AST : kernel ASTER / ASTRR with IER<13> */
  PAL1(0x99, 1UL << 13);
  PAL1(0x9c, (1UL << 5) | (1UL << 9));
  print_hex("ast_taken", pal_rec(0x40) - i1);
  print_hex("ast_isum", pal_rec(0x48));

  /* intr_flag (ARM 4.12) : rs / rc return it, then set / clear it.  0 at
   * reset : rs 0, rs 1, rc 1, rc 0 */
  uint64_t a, b, c, d;
  asm volatile("rs %0\n\trs %1\n\trc %2\n\trc %3" : "=r"(a), "=r"(b), "=r"(c), "=r"(d));
  print_hex("rcrs", a | (b << 4) | (c << 8) | (d << 12));
  /* a hard-to-predict choice between rs and rc : a wrong-path rs / rc must
   * not change the flag (the checker compares every result) */
  uint64_t x = 0x9e3779b97f4a7c15UL, acc = 0;
  for(int i = 0; i < 256; i++) {
    uint64_t r;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    if(x & 1) {
      asm volatile("rs %0" : "=r"(r));
    }
    else {
      asm volatile("rc %0" : "=r"(r));
    }
    acc = (acc << 1) ^ r ^ (acc >> 63);
  }
  print_hex("rcrs_acc", acc);

  htif_write("intr test done\n", 15);
  terminate(0);
  return 0;
}
