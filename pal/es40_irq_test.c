/* ES40 interrupts behind the RTL (PALCODE.md phase 2f, part 2) : runs under
 * pal/toy_pal on the RTL with the checker (axpcore --palcode --es40).
 *
 * es40_board_t is clocked by RTL cycles; its irq_h<5:0> drive the RTL's ISUM
 * EI<38:33>.  the interval timer (Cchip MISC ITINTR -> irq_h<2>, ISUM<35>)
 * is the source : IER enables EI<2>, toy_pal records the interrupt and masks
 * the line in IER, the test clears ITINTR (MISC is W1C) and re-enables it.
 * the first tick is due at cycle 0, so the first interrupt is taken as soon
 * as IER allows; the second comes one RTC period (1024 Hz) later.  the
 * checker takes each interrupt where the RTL does and accepts the RTL's EI
 * bits on hw_mfpr ISUM; everything else must match.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/es40_irq_test.c -o pal/es40_irq_test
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

#define IO(pa) (0xfffffc0000000000UL | (1UL << 40) | ((pa) & 0xffffffffffUL))
#define CCHIP_MISC 0x801a0000080UL
#define EI_ITINTR (1UL << 35)   /* irq_h<2> */

/* toy_pal records at phys 0x17f00 + off : 0x40 interrupts, 0x48 last ISUM */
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

static void stq_io(uint64_t pa, uint64_t v) {
  asm volatile("stq %0, 0(%1)\n\tmb" : : "r"(v), "r"(IO(pa)) : "memory");
}

static uint64_t ldq_io(uint64_t pa) {
  uint64_t v;
  asm volatile("ldq %0, 0(%1)" : "=r"(v) : "r"(IO(pa)) : "memory");
  return v;
}

/* enable irq_h<2>, wait for the interrupt, then clear the source */
static void take_tick(const char *tag) {
  uint64_t n = pal_rec(0x40);
  PAL1(0x99, EI_ITINTR);   /* IER : EI<2> */
  while(pal_rec(0x40) == n) {
  }
  print_hex(tag, pal_rec(0x48));
  print_hex("misc", ldq_io(CCHIP_MISC) & 0xf0);
  stq_io(CCHIP_MISC, 0xf0);   /* ITINTR <7:4>, W1C */
  print_hex("misc_clr", ldq_io(CCHIP_MISC) & 0xf0);
}

int main(void) {
  PAL1(0x9d, 2 << 1);   /* M_CTL SPE<1> : the 41-bit kernel superpage */
  take_tick("tick0_isum");
  take_tick("tick1_isum");
  print_hex("taken", pal_rec(0x40));
  htif_write("es40 irq test done\n", 19);
  terminate(0);
  return 0;
}
