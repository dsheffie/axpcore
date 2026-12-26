/* the first multiply out of reset, on the ES40 (scripts/es40_bare.sh).
 * "before mulq" with nothing after it = the multiply never completed */
#include <stdint.h>

int printf(const char *fmt, ...);

int main() {
  uint64_t a = 7, b = 6, c, sum = 0;
  asm volatile("" : "+r"(a), "+r"(b));
  for(int i = 0; i < 4; i++) {
    printf("before mulq\n");
    asm volatile("mulq %1,%2,%0\n\taddq %0,%0,%0" : "=&r"(c) : "r"(a), "r"(b));
    printf("after mulq %lu\n", c);
    a += 1000;
    sum += c;
  }
  printf("checksum = %X\n", (unsigned)sum);
  return 0;
}
