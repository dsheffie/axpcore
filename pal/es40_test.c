/* ES40 platform behind the RTL (PALCODE.md phase 2f, step 1) : runs under
 * pal/toy_pal on the RTL with the checker (axpcore --palcode --es40).
 *
 * the core is RTL, the platform is es40_board_t (C++).  kernel-mode code
 * reaches Tsunami I/O through the SP1 superpage, as Linux does : M_CTL[SPE]
 * = 2 (toy PAL call_pal 0x9d), VA 0xfffffc0000000000 | (1 << 40) | pa<39:0>
 * -> PA<43:40> = 1111 (the board ignores PA<42:35> for I/O).  the test
 * prints on COM1 by polling LSR (BWX byte accesses to PCI0 I/O space),
 * reads the Cchip CSC, RTC status A and the master 8259's mask; the
 * checker replays the RTL's device reads and compares the device writes.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/es40_test.c -o pal/es40_test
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
#define CCHIP_CSC 0x801a0000000UL
#define PCI0_IO 0x801fc000000UL

static void set_mctl(uint64_t v) {
  register uint64_t a0 asm("$16") = v;
  asm volatile("call_pal 0x9d" : : "r"(a0) : "memory");
}

static void outb(uint32_t port, uint8_t v) {
  asm volatile(".arch ev56\n\tstb %0, 0(%1)" : : "r"(v), "r"(IO(PCI0_IO + port)) : "memory");
}

static uint8_t inb(uint32_t port) {
  uint64_t v;
  asm volatile(".arch ev56\n\tldbu %0, 0(%1)" : "=r"(v) : "r"(IO(PCI0_IO + port)) : "memory");
  return v;
}

static uint64_t ldq_io(uint64_t pa) {
  uint64_t v;
  asm volatile("ldq %0, 0(%1)" : "=r"(v) : "r"(IO(pa)) : "memory");
  return v;
}

static void uart_puts(const char *p) {
  while(*p) {
    while((inb(0x3fd) & 0x20) == 0) {
    }
    outb(0x3f8, *p++);
  }
}

int main(void) {
  set_mctl(2 << 1);   /* SPE<1> : the 41-bit kernel superpage */
  uart_puts("es40 uart ok\r\n");
  print_hex("csc", ldq_io(CCHIP_CSC));
  outb(0x70, 0x0a);
  print_hex("rtc_a", inb(0x71));
  print_hex("pic1_imr", inb(0x21));

  htif_write("es40 test done\n", 15);
  terminate(0);
  return 0;
}
