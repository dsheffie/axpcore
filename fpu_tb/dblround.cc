/* software-only check of the "S op = double op, then f64->f32" claim
 * for valid-S operands (softfloat, all 4 rounding modes), plus the
 * cvtqs-through-double counterexample.  prints mismatch counts. */
#include <cstdio>
#include <cstdint>
extern "C" {
#include "softfloat.h"
}
static uint64_t g_rs = 0x2545F4914F6CDD1DULL;
static uint64_t rnd() { g_rs ^= g_rs << 13; g_rs ^= g_rs >> 7; g_rs ^= g_rs << 17; return g_rs; }
static float32_t gen32() {
  float32_t x;
  uint32_t s = rnd() & 1, e, f;
  switch(rnd() % 6)
    {
    case 0: e = 0; break;
    case 1: e = 1 + rnd() % 3; break;
    case 2: e = 252 + rnd() % 3; break;
    case 3: e = 127 - 30 + rnd() % 60; break;
    default: e = rnd() % 255; break;
    }
  int n = rnd() % 24;
  f = (rnd() % 3 == 0) ? (static_cast<uint32_t>(rnd()) & ((1u << n) - 1)) << (23 - n) : (rnd() & 0x7fffff);
  x.v = (s << 31) | (e << 23) | f;
  return x;
}
int main() {
  const uint_fast8_t rms[4] = { softfloat_round_minMag, softfloat_round_min, softfloat_round_near_even, softfloat_round_max };
  const char *nm[5] = { "add", "sub", "mul", "div", "sqrt" };
  const uint64_t N = 20000000;
  for(int r = 0; r < 4; r++) {
    softfloat_roundingMode = rms[r];
    uint64_t bad[6] = {};
    for(uint64_t i = 0; i < N; i++) {
      float32_t a = gen32(), b = gen32();
      /* exponent-correlated partner half the time */
      if(rnd() & 1) {
	b.v = (b.v & 0x807fffff) | (((((a.v >> 23) & 0xff) + (rnd() % 60) - 30) & 0xff) << 23);
      }
      float64_t da = f32_to_f64(a), db = f32_to_f64(b);
      float32_t s[5] = { f32_add(a, b), f32_sub(a, b), f32_mul(a, b), f32_div(a, b), f32_sqrt(b) };
      float32_t d[5] = { f64_to_f32(f64_add(da, db)), f64_to_f32(f64_sub(da, db)), f64_to_f32(f64_mul(da, db)),
			 f64_to_f32(f64_div(da, db)), f64_to_f32(f64_sqrt(db)) };
      for(int k = 0; k < 5; k++) {
	if(s[k].v != d[k].v) {
	  bad[k]++;
	}
      }
      int64_t q = static_cast<int64_t>(rnd() >> (rnd() % 64));
      if(rnd() & 1) {
	/* constructed : single tie bit + a sticky bit below double's lsb */
	int top = 54 + rnd() % 9;
	q = static_cast<int64_t>((1ULL << top) | (1ULL << (top - 24)) | (1ULL << (rnd() % (top - 53))));
      }
      if(i64_to_f32(q).v != f64_to_f32(i64_to_f64(q)).v) {
	bad[5]++;
      }
    }
    printf("rm %d :", r);
    for(int k = 0; k < 5; k++) {
      printf(" %s %lu", nm[k], bad[k]);
    }
    printf("  | cvtqs-via-double %lu  (of %lu)\n", bad[5], N);
  }
  return 0;
}
