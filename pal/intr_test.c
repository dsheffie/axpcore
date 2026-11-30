/* FEN / interrupt test (PALCODE.md phase 2d) : runs under pal/toy_pal on
 * the RTL with the checker (rv64_core --palcode).
 *
 *  - FEN : with PCTX[FPE] clear an FP instruction traps; toy_pal enables FP
 *    and re-runs it, so the result is still right and exactly one FEN is taken
 *  - software interrupt : IER enables the SIRs, SIRR raises SIR[1] from a
 *    CALL_PAL; the interrupt is taken at the instruction after it (ISUM and
 *    EXC_ADDR recorded by toy_pal, which clears SIRR)
 *  - AST : IER[13] with ASTER / ASTRR kernel set raises ISUM<3>; toy_pal
 *    clears ASTRR
 * the checker compares every register, so the recorded EXC_ADDR / ISUM must
 * match the ISS's exactly.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF alpha_start.S pal/intr_test.c -o pal/intr_test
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

  htif_write("intr test done\n", 15);
  terminate(0);
  return 0;
}
