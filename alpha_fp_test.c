/* alpha IEEE FP: every op of 0x14/0x16/0x17, fp loads/stores, fp
 * branches, fcmov and mt/mf_fpcr, with all rounding qualifiers, on
 * random bit patterns biased toward denormals, NaNs, infinities, zeros
 * and rounding ties.  the co-sim checker compares f0-f30 at every
 * retire, the checksum catches anything that only reaches memory.
 * co-sim harness as alpha_cosim_test.c : I/O and exit
 * go through the htif convention the RTL harness understands - magic
 * mem block + tohost + call_pal 0xb0 (decoded to MONITOR).  results
 * come back in memory, so the ISS checker stays in lockstep with no
 * register injection.
 *
 * build:
 *  alpha-linux-gnu-gcc-10 -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles \
 *    -static -Wl,-Ttext-segment=0x20000000 -Wa,-mev6 \
 *    alpha_start.S alpha_fp_test.c -o alpha_fp_test
 */
#include <stdint.h>

volatile uint64_t tohost __attribute__((aligned(64)));
volatile uint64_t fromhost __attribute__((aligned(64)));

uint64_t stack[1024] __attribute__((aligned(16)));
asm(".globl stack_end\nstack_end = stack+8192");

static volatile uint64_t htif_buf[8] __attribute__((aligned(64)));

static void htif_write(const char *buf, uint64_t len) {
  htif_buf[0] = 64; /* SYS_write */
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
  char buf[32];
  long n = 0;
  while(tag[n]) {
    buf[n] = tag[n];
    n++;
  }
  buf[n++] = '=';
  for(int i = 15; i >= 0; i--) {
    uint64_t nib = (v >> (4*i)) & 0xf;
    buf[n++] = (nib < 10) ? ('0' + nib) : ('a' + nib - 10);
  }
  buf[n++] = '\n';
  htif_write(buf, n);
}

static inline uint64_t xorshift64(uint64_t x) {
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  return x;
}


static uint64_t g_x = 0x9e3779b97f4a7c15UL;
static uint64_t rnd(void) {
  g_x = xorshift64(g_x);
  return g_x;
}

/* a random double, biased toward the interesting encodings */
static uint64_t rnd_t(void) {
  uint64_t r = rnd();
  uint64_t s = r & (1UL << 63);
  uint64_t f = rnd() & 0x000fffffffffffffUL;
  switch((r >> 1) & 15)
    {
    case 0: return s | f;                                   /* denormal */
    case 1: return s;                                       /* zero */
    case 2: return s | 0x7ff0000000000000UL;                /* inf */
    case 3: return s | 0x7ff0000000000000UL | f | 1;        /* nan (s or q) */
    case 4: return s | 0x0010000000000000UL | (f & 0xff);   /* tiny normal */
    case 5: return s | 0x7fe0000000000000UL | f;            /* huge */
    case 6: return s | ((0x3ffUL + ((r >> 8) & 63)) << 52) | (f & ~0xfffUL); /* short mantissa */
    case 7: return s | ((0x3ffUL + ((r >> 8) & 127) - 64) << 52) | (f | 0x800); /* ties-ish */
    case 8: return s | ((0x43eUL + ((r >> 8) & 3)) << 52) | f; /* near 2^63 for cvttq */
    case 9: return s | ((0x380UL - ((r >> 8) & 31)) << 52) | f; /* single-denormal range */
    default: return r;
    }
}
/* a random valid-S register value: a single, widened by lds */
static uint32_t rnd_s32(void) {
  uint64_t r = rnd();
  uint32_t s = (r & 1) << 31;
  uint32_t f = (r >> 9) & 0x7fffff;
  switch((r >> 1) & 7)
    {
    case 0: return s | f;
    case 1: return s;
    case 2: return s | 0x7f800000;
    case 3: return s | 0x7f800000 | f | 1;
    case 4: return s | 0x00800000 | (f & 0xf);
    case 5: return s | 0x7f000000 | f;
    default: return (uint32_t)(r >> 32);
    }
}

static uint64_t g_sum = 0;
static inline void acc(uint64_t v) {
  g_sum = (g_sum * 0x100000001b3UL) ^ v;
}

#define FOP3(insn, a, b) ({ uint64_t _r; \
  asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\t" insn " $f10,$f11,$f12\n\tftoit $f12,%0" \
	       : "=r"(_r) : "r"(a), "r"(b) : "$f10", "$f11", "$f12"); _r; })
#define FOP2(insn, b) ({ uint64_t _r; \
  asm volatile("itoft %1,$f11\n\t" insn " $f11,$f12\n\tftoit $f12,%0" \
	       : "=r"(_r) : "r"(b) : "$f11", "$f12"); _r; })
#define SOP3(insn, a, b) ({ uint64_t _r; \
  asm volatile("itofs %1,$f10\n\titofs %2,$f11\n\t" insn " $f10,$f11,$f12\n\tftoit $f12,%0" \
	       : "=r"(_r) : "r"(a), "r"(b) : "$f10", "$f11", "$f12"); _r; })
#define SOP2(insn, b) ({ uint64_t _r; \
  asm volatile("itofs %1,$f11\n\t" insn " $f11,$f12\n\tftoit $f12,%0" \
	       : "=r"(_r) : "r"(b) : "$f11", "$f12"); _r; })

static void set_fpcr(uint64_t v) {
  asm volatile("itoft %0,$f10\n\tmt_fpcr $f10" :: "r"(v) : "$f10");
}
static uint64_t get_fpcr(void) {
  uint64_t r;
  asm volatile("mf_fpcr $f10\n\tftoit $f10,%0" : "=r"(r) :: "$f10");
  return r;
}

#define T_ALL(q) \
  acc(FOP3("addt" q, a, b)); acc(FOP3("subt" q, a, b)); \
  acc(FOP3("mult" q, a, b)); acc(FOP3("divt" q, a, b)); \
  acc(FOP2("sqrtt" q, a)); acc(FOP2("cvttq" q, a)); \
  acc(FOP2("cvtqt" q, a)); acc(FOP2("cvtqs" q, a)); acc(FOP2("cvtts" q, a));
#define S_ALL(q) \
  acc(SOP3("adds" q, sa, sb)); acc(SOP3("subs" q, sa, sb)); \
  acc(SOP3("muls" q, sa, sb)); acc(SOP3("divs" q, sa, sb)); \
  acc(SOP2("sqrts" q, sa)); acc(SOP2("cvtts" q, sa));

int main(void) {
  static const uint64_t fpcrs[4] = { 0x0000000000000000UL, 0x0400000000000000UL,
				     0x0800000000000000UL, 0x0c00000000000000UL };
  for(int i = 0; i < 300; i++) {
    uint64_t a = rnd_t(), b = rnd_t();
    uint64_t sa = rnd_s32(), sb = rnd_s32();
    T_ALL("/c") T_ALL("/m") T_ALL("") T_ALL("/d")
    S_ALL("/c") S_ALL("/m") S_ALL("") S_ALL("/d")
    acc(FOP3("cmptun", a, b)); acc(FOP3("cmpteq", a, b));
    acc(FOP3("cmptlt", a, b)); acc(FOP3("cmptle", a, b));
    acc(FOP3("cpys", a, b)); acc(FOP3("cpysn", a, b)); acc(FOP3("cpyse", a, b));
    acc(FOP2("cvtlq", a)); acc(FOP2("cvtql", a));
    if((i & 31) == 0) {
      set_fpcr(fpcrs[(i >> 5) & 3]);
      acc(get_fpcr());
    }
  }
  print_hex("arith", g_sum);
  /* fcmov / fp branches / fp memory */
  static double dmem[16];
  static float smem[16];
  for(int i = 0; i < 400; i++) {
    uint64_t a = rnd_t(), b = rnd_t(), c = rnd_t();
    uint64_t r;
#define FCM(insn) asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\titoft %3,$f12\n\t" insn " $f10,$f11,$f12\n\tftoit $f12,%0" \
			       : "=r"(r) : "r"(a), "r"(b), "r"(c) : "$f10", "$f11", "$f12"); acc(r);
    FCM("fcmoveq") FCM("fcmovne") FCM("fcmovlt") FCM("fcmovge") FCM("fcmovle") FCM("fcmovgt")
#define FBR(insn) asm volatile("itoft %1,$f10\n\tmov 0,%0\n\t" insn " $f10,1f\n\tmov 1,%0\n1:" \
			       : "=&r"(r) : "r"(a) : "$f10"); acc(r);
    FBR("fbeq") FBR("fbne") FBR("fblt") FBR("fbge") FBR("fble") FBR("fbgt")
    if(i & 1) {
      a &= (1UL << 63);   /* exercise the zero tests with +-0 */
    }
    FBR("fbeq") FBR("fblt") FBR("fbgt")
    /* lds / sts / ldt / stt round trips */
    uint32_t s32 = rnd_s32();
    ((uint32_t *)smem)[i & 15] = s32;
    asm volatile("lds $f10,%1\n\tftoit $f10,%0" : "=r"(r) : "m"(smem[i & 15]) : "$f10"); acc(r);
    asm volatile("lds $f10,%1\n\tsts $f10,%0" : "=m"(smem[(i + 1) & 15]) : "m"(smem[i & 15]) : "$f10");
    acc(((uint32_t *)smem)[(i + 1) & 15]);
    ((uint64_t *)dmem)[i & 15] = a;
    asm volatile("ldt $f10,%1\n\tstt $f10,%0" : "=m"(dmem[(i + 3) & 15]) : "m"(dmem[i & 15]) : "$f10");
    acc(((uint64_t *)dmem)[(i + 3) & 15]);
    asm volatile("lds $f11,%1\n\tftois $f11,%0" : "=r"(r) : "m"(smem[i & 15]) : "$f11"); acc(r);
  }
  print_hex("misc", g_sum);
  /* compiled C: a dependent fp loop, int <-> fp conversions, compares */
  double x = 1.0, y = 0.5;
  float fx = 3.0f;
  for(int i = 1; i < 500; i++) {
    x = x * 1.0001 + y / (double)i;
    y = (x > 2.0) ? y - 0.001 : y + 0.002;
    fx = fx * 0.999f + (float)i * 0.5f;
    acc((uint64_t)(int64_t)(x * 1000.0));
  }
  union { double d; uint64_t u; } ux = { x };
  union { float f; uint32_t u; } uf = { fx };
  acc(ux.u); acc(uf.u);
  print_hex("loop", g_sum);
  terminate(0);
  return 0;
}
