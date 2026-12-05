/* DTB / D-stream trap test (PALCODE.md phase 2c, D side) : runs under
 * pal/toy_pal on the RTL with the checker (axpcore --palcode), where both
 * translate data through the 21264 DTB that toy_pal refills.
 *
 *  - every data page is reached through DTB misses (identity map)
 *  - translation : a value written through the 0x5xxxxxxx alias (toy_pal :
 *    pa - 0x30000000) reads back through the normal address
 *  - DFAULT : a load and a store through the 0x6xxxxxxx alias (no read or
 *    write enables) each take an access violation; MM_STAT and VA are exact
 *  - UNALIGN : a misaligned ldl traps; MM_STAT / VA exact
 *  - DTB_IA : the next access misses again
 * toy_pal's DFAULT / UNALIGN handlers count, record MM_STAT / VA and skip
 * the instruction.  the faulting accesses are inline asm so the compiler
 * cannot fold or move them.
 *
 * build (see PALCODE.md) :
 *  alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/dtb_test.c -o pal/dtb_test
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

/* toy_pal records at phys 0x17f00 + off : 0x10 DTB misses, 0x18 DFAULT,
 * 0x20 UNALIGN, 0x28 last MM_STAT, 0x30 last VA */
static uint64_t pal_rec(uint64_t off) {
  register uint64_t a0 asm("$16") = off;
  register uint64_t v0 asm("$0");
  asm volatile("call_pal 0x97" : "=r"(v0) : "r"(a0) : "memory");
  return v0;
}

static void dtb_ia(void) {
  asm volatile("call_pal 0x98" ::: "memory");
}

static volatile uint64_t page[1024] __attribute__((aligned(8192)));

int main(void) {
  print_hex("dtb_misses_nonzero", pal_rec(0x10) != 0);

  /* translation through the read / write alias */
  page[3] = 0x1111222233334444UL;
  volatile uint64_t *alias = (volatile uint64_t *)((uint64_t)page + 0x30000000UL);
  alias[5] = 0x5555666677778888UL;
  print_hex("alias_read", alias[3]);
  print_hex("alias_write", page[5]);

  /* DFAULT on a load : ACV, not a write.  MM_STAT = ldq (0x29) << 4 | ACV */
  uint64_t *noacc = (uint64_t *)((uint64_t)page + 0x40000000UL);
  uint64_t d0 = pal_rec(0x18);
  uint64_t v = 0xabcdUL;
  asm volatile("ldq %0, 16(%1)" : "+r"(v) : "r"(noacc) : "memory");
  print_hex("dfault_ld_taken", pal_rec(0x18) - d0);
  print_hex("dfault_ld_mmstat", pal_rec(0x28));
  print_hex("dfault_ld_va_ok", pal_rec(0x30) == (uint64_t)noacc + 16);
  print_hex("dfault_ld_skipped", v);

  /* DFAULT on a store : ACV | WR.  MM_STAT = stq (0x2d) << 4 | ACV | WR */
  d0 = pal_rec(0x18);
  asm volatile("stq %0, 24(%1)" :: "r"(v), "r"(noacc) : "memory");
  print_hex("dfault_st_taken", pal_rec(0x18) - d0);
  print_hex("dfault_st_mmstat", pal_rec(0x28));
  print_hex("dfault_st_va_ok", pal_rec(0x30) == (uint64_t)noacc + 24);

  /* UNALIGN : ldl from an odd address.  MM_STAT = ldl (0x28) << 4 */
  uint64_t u0 = pal_rec(0x20);
  uint64_t w = 0x77UL;
  asm volatile("ldl %0, 1(%1)" : "+r"(w) : "r"(page) : "memory");
  print_hex("unalign_taken", pal_rec(0x20) - u0);
  print_hex("unalign_mmstat", pal_rec(0x28));
  print_hex("unalign_va_ok", pal_rec(0x30) == (uint64_t)page + 1);

  /* DTB_IA : the next data access misses again */
  dtb_ia();
  uint64_t m0 = pal_rec(0x10);
  page[7] = 9;
  print_hex("missed_after_ia", pal_rec(0x10) > m0);
  print_hex("page7", page[7]);

  htif_write("dtb test done\n", 14);
  terminate(0);
  return 0;
}
