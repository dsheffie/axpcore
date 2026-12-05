/* load->load ordering against DMA (the polling-driver case), after
 * superdupersparc's sparc_tests/ldld_dma.S :
 *     ldq a, SEQ      uncached : the "device" says DMA number a has landed
 *     [mb]
 *     ldq b, seql     cached   : the DMA'd data
 * the harness (axpcore --dma-seq <seql>:PERIOD, dma_eng_t in top.cc) writes
 * the next number into seql by a DMA write through the L2 snoop port (PRE
 * WBINV, DRAM write, POST WBINV) and only then into SEQ (+0x228).  an uncached
 * load waits for the ROB head, and an older chain of mulqs keeps it from
 * there, so the younger cached load can perform first : a DMA landing between
 * the two leaves b < a.
 *  - phase 1, no barrier : Alpha does not order the two loads, so violations
 *    are legal; they show the window is real (the test can see the hazard)
 *  - phase 2, mb between them : must never see one (mb is serializing and
 *    waits for mem_quiet, so b cannot issue before a has completed)
 * runs under pal/toy_pal with the checker off (the harness's DMA writes only
 * the RTL's memory) :
 *   ./axpcore -c 0 -f pal/ldld_dma_test --palcode pal/toy_pal \
 *       --dma-seq $(nm pal/ldld_dma_test | awk '/ seql$/{print $1}'):40
 * build : alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/ldld_dma_test.c -o pal/ldld_dma_test */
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

#define DEV ((volatile uint8_t *)0x70000000UL)
#define ROUNDS 20000

volatile uint64_t seql[8] __attribute__((aligned(64)));

#define MULQ16 \
  "mulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\t" \
  "mulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\t" \
  "mulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\t" \
  "mulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\tmulq %2, %3, %2\n\t"

/* returns the number of rounds with b < a; *seen = the last a */
static uint64_t run(int use_mb, uint64_t *seen) {
  uint64_t viol = 0, a = 0, b = 0, t = 3;
  for(int i = 0; i < ROUNDS; i++) {
    if(use_mb) {
      asm volatile(MULQ16
		   "ldq %0, 0x228(%4)\n\t"
		   "mb\n\t"
		   "ldq %1, 0(%5)\n\t"
		   : "=&r"(a), "=&r"(b), "+r"(t)
		   : "r"(5UL), "r"(DEV), "r"(seql)
		   : "memory");
    }
    else {
      asm volatile(MULQ16
		   "ldq %0, 0x228(%4)\n\t"
		   "ldq %1, 0(%5)\n\t"
		   : "=&r"(a), "=&r"(b), "+r"(t)
		   : "r"(5UL), "r"(DEV), "r"(seql)
		   : "memory");
    }
    if(b < a) {
      viol++;
    }
  }
  *seen = a;
  return viol;
}

int main(void) {
  uint64_t seen0, seen1;
  uint64_t v0 = run(0, &seen0);
  print_hex("nomb_violations", v0);
  print_hex("nomb_last_seq", seen0);
  uint64_t v1 = run(1, &seen1);
  print_hex("mb_violations", v1);
  print_hex("mb_last_seq", seen1);
  if(v1 == 0) {
    htif_write("ldld dma test PASS\n", 19);
  }
  else {
    htif_write("ldld dma test FAIL\n", 19);
  }
  terminate(v1 != 0);
  return 0;
}
