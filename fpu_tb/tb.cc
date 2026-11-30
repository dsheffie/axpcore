/* bit-exact check of alpha_fpu / alpha_fdiv / alpha_fp.vh helpers
 * against the ISS formulas (alpha_interp.cc) on the repo's vendored
 * softfloat (8086-SSE).  usage : tb [-n pipelined_per_op_rm]
 * [-d div_per_op_rm] [-f fn_vectors] [-s seed] */
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <deque>
#include <string>
#include "Vtb_fp.h"
#include "verilated.h"

extern "C" {
#include "softfloat.h"
}

static uint64_t g_rs = 0x9e3779b97f4a7c15ULL;
static inline uint64_t rnd() {
  g_rs ^= g_rs << 13;
  g_rs ^= g_rs >> 7;
  g_rs ^= g_rs << 17;
  return g_rs;
}
static inline uint64_t rndn(uint64_t n) {
  return rnd() % n;
}

static inline float64_t F64(uint64_t b) { float64_t x; x.v = b; return x; }
static inline float32_t F32(uint32_t b) { float32_t x; x.v = b; return x; }

/* rm encoding of the RTL : 0 chop 1 minus 2 near 3 plus */
static uint_fast8_t sf_rm[4] = {
  softfloat_round_minMag, softfloat_round_min, softfloat_round_near_even, softfloat_round_max
};

enum {
  FOP_ADDT = 0, FOP_SUBT = 1, FOP_MULT = 2, FOP_ADDS = 4, FOP_SUBS = 5, FOP_MULS = 6,
  FOP_CVTTS = 8, FOP_CVTTQ = 9, FOP_CVTQT = 10, FOP_CVTQS = 11
};
static const int fpu_ops[10] = {
  FOP_ADDT, FOP_SUBT, FOP_MULT, FOP_ADDS, FOP_SUBS, FOP_MULS,
  FOP_CVTTS, FOP_CVTTQ, FOP_CVTQT, FOP_CVTQS
};
static const char *fpu_names[10] = {
  "addt", "subt", "mult", "adds", "subs", "muls", "cvtts", "cvttq", "cvtqt", "cvtqs"
};
static const char *div_names[4] = { "divt", "divs", "sqrtt", "sqrts" };
static const char *rm_names[4] = { "chop", "minus", "near", "plus" };

/* ---------------- golden model (ISS formulas) ---------------- */
/* LDS / STS are bit maps (alpha_fpu.hh lds_map / sts_map); an S operand
 * is the single its register STS-maps to, an S result is widened */
static uint64_t lds_map(uint32_t m) {
  uint64_t e = (m >> 23) & 0xff;
  uint64_t x;
  if(e == 0xff) {
    x = 0x7ff;
  }
  else if(e == 0) {
    x = 0;
  }
  else {
    x = ((e >> 7) << 10) | (((e >> 7) ? 0ULL : 7ULL) << 7) | (e & 0x7f);
  }
  return (static_cast<uint64_t>(m >> 31) << 63) | (x << 52) | (static_cast<uint64_t>(m & 0x7fffff) << 29);
}
static uint32_t sts_map(uint64_t r) {
  return static_cast<uint32_t>(((r >> 62) << 30) | ((r >> 29) & 0x3fffffff));
}
static uint64_t s2r(float32_t x) { return f32_to_f64(x).v; }
static float32_t r2s(uint64_t r) { return F32(sts_map(r)); }

static uint64_t ref_fpu(int op, int rm, uint64_t a, uint64_t b) {
  softfloat_roundingMode = sf_rm[rm];
  switch(op)
    {
    case FOP_ADDT: return f64_add(F64(a), F64(b)).v;
    case FOP_SUBT: return f64_sub(F64(a), F64(b)).v;
    case FOP_MULT: return f64_mul(F64(a), F64(b)).v;
    case FOP_ADDS: return s2r(f32_add(r2s(a), r2s(b)));
    case FOP_SUBS: return s2r(f32_sub(r2s(a), r2s(b)));
    case FOP_MULS: return s2r(f32_mul(r2s(a), r2s(b)));
    case FOP_CVTTS: return s2r(f64_to_f32(F64(b)));
    case FOP_CVTTQ: return static_cast<uint64_t>(f64_to_i64(F64(b), softfloat_roundingMode, true));
    case FOP_CVTQT: return i64_to_f64(static_cast<int64_t>(b)).v;
    case FOP_CVTQS: return s2r(i64_to_f32(static_cast<int64_t>(b)));
    default: abort();
    }
}

static uint64_t ref_div(int op, int rm, uint64_t a, uint64_t b) {
  softfloat_roundingMode = sf_rm[rm];
  switch(op)
    {
    case 0: return f64_div(F64(a), F64(b)).v;
    case 1: return s2r(f32_div(r2s(a), r2s(b)));
    case 2: return f64_sqrt(F64(b)).v;
    case 3: return s2r(f32_sqrt(r2s(b)));
    default: abort();
    }
}

/* ---------------- 21264 (board mode) golden : alpha_interp.cc ----------------
 * ev6_fp_input / ev6_fp_tiny_t / ev6_fp_tiny_s / cvttq_wrap / sf_to_fx and
 * the FLTI / FLTI-sqrt cases, transcribed.  exc is FX_* (bits 1..6), the
 * RTL fx is exc >> 1 */
enum {
  FX_INV = 0x02, FX_DZE = 0x04, FX_OVF = 0x08, FX_UNF = 0x10, FX_INE = 0x20, FX_IOV = 0x40,
};
struct gold_t {
  uint64_t y;
  uint32_t exc;
  bool unm;
};
static uint32_t sf_to_fx(uint_fast8_t f) {
  uint32_t x = 0;
  if(f & softfloat_flag_invalid) { x |= FX_INV; }
  if(f & softfloat_flag_infinite) { x |= FX_DZE; }
  if(f & softfloat_flag_overflow) { x |= FX_OVF; }
  if(f & softfloat_flag_underflow) { x |= FX_UNF; }
  if(f & softfloat_flag_inexact) { x |= FX_INE; }
  return x;
}
static bool fp_is_denorm(uint64_t b) {
  return (((b >> 52) & 0x7ff) == 0) && ((b & 0x000fffffffffffffULL) != 0);
}
static uint64_t ev6_in(uint64_t b, bool dnz, bool *unm) {
  if(fp_is_denorm(b)) {
    if(dnz) {
      return b & (1ULL << 63);
    }
    *unm = true;
  }
  return b;
}
static uint64_t tiny_t(uint64_t r, uint32_t *exc) {
  if(fp_is_denorm(r) || (*exc & FX_UNF)) {
    *exc |= FX_UNF;
    return r & (1ULL << 63);
  }
  return r;
}
static float32_t tiny_s(float32_t r, uint32_t *exc) {
  if((((r.v >> 23) & 0xff) == 0) && ((r.v & 0x7fffff) != 0)) {
    *exc |= FX_UNF;
  }
  if(*exc & FX_UNF) {
    r.v &= 0x80000000U;
  }
  return r;
}
static uint64_t cvttq_wrap(uint64_t b) {
  int32_t e = static_cast<int32_t>((b >> 52) & 0x7ff) - 1075;
  uint64_t mant = (b & 0x000fffffffffffffULL) | (1ULL << 52);
  uint64_t v = (e >= 64) ? 0 : (mant << e);
  return (b >> 63) ? (0 - v) : v;
}

static gold_t ref_fpu_ev6(int op, int rm, uint64_t a, uint64_t b, bool dnz) {
  gold_t g = {0, 0, false};
  softfloat_roundingMode = sf_rm[rm];
  if((op != FOP_CVTQT) && (op != FOP_CVTQS)) {
    if((op != FOP_CVTTS) && (op != FOP_CVTTQ)) {
      a = ev6_in(a, dnz, &g.unm);
    }
    b = ev6_in(b, dnz, &g.unm);
  }
  softfloat_exceptionFlags = 0;
  switch(op)
    {
    case FOP_ADDT: case FOP_SUBT: case FOP_MULT:
      g.y = ((op == FOP_ADDT) ? f64_add(F64(a), F64(b)) : (op == FOP_SUBT) ? f64_sub(F64(a), F64(b)) :
	     f64_mul(F64(a), F64(b))).v;
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      g.y = tiny_t(g.y, &g.exc);
      break;
    case FOP_ADDS: case FOP_SUBS: case FOP_MULS: {
      float32_t r = (op == FOP_ADDS) ? f32_add(r2s(a), r2s(b)) : (op == FOP_SUBS) ? f32_sub(r2s(a), r2s(b)) :
	f32_mul(r2s(a), r2s(b));
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      r = tiny_s(r, &g.exc);
      g.y = s2r(r);
      break;
    }
    case FOP_CVTTS: {
      float32_t r = f64_to_f32(F64(b));
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      r = tiny_s(r, &g.exc);
      g.y = s2r(r);
      break;
    }
    case FOP_CVTTQ: {
      g.y = static_cast<uint64_t>(f64_to_i64(F64(b), softfloat_roundingMode, true));
      uint64_t ex = (b >> 52) & 0x7ff;
      if(ex == 0x7ff) {
	g.y = 0;
	g.exc = FX_INV;
      }
      else if(softfloat_exceptionFlags & softfloat_flag_invalid) {
	g.y = cvttq_wrap(b);
	g.exc = FX_IOV | FX_INE;
      }
      else {
	g.exc = sf_to_fx(softfloat_exceptionFlags);
      }
      break;
    }
    case FOP_CVTQT:
      g.y = i64_to_f64(static_cast<int64_t>(b)).v;
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      break;
    case FOP_CVTQS:
      g.y = s2r(i64_to_f32(static_cast<int64_t>(b)));
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      break;
    default: abort();
    }
  return g;
}

static gold_t ref_div_ev6(int op, int rm, uint64_t a, uint64_t b, bool dnz) {
  gold_t g = {0, 0, false};
  softfloat_roundingMode = sf_rm[rm];
  if(op < 2) {
    a = ev6_in(a, dnz, &g.unm);
  }
  b = ev6_in(b, dnz, &g.unm);
  softfloat_exceptionFlags = 0;
  switch(op)
    {
    case 0:
      g.y = f64_div(F64(a), F64(b)).v;
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      g.y = tiny_t(g.y, &g.exc);
      break;
    case 1: {
      float32_t r = f32_div(r2s(a), r2s(b));
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      r = tiny_s(r, &g.exc);
      g.y = s2r(r);
      break;
    }
    case 2:
      g.y = f64_sqrt(F64(b)).v;
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      break;
    case 3: {
      float32_t r = f32_sqrt(r2s(b));
      g.exc = sf_to_fx(softfloat_exceptionFlags);
      r = tiny_s(r, &g.exc);
      g.y = s2r(r);
      break;
    }
    default: abort();
    }
  return g;
}

/* ---------------- operand generators ---------------- */
/* significand fraction of `fb` bits : random / short (few significant
 * bits -> exact ties + exact results) / boundary patterns */
static uint64_t gen_frac(int fb) {
  uint64_t m = (fb == 64) ? ~0ULL : ((1ULL << fb) - 1);
  switch(rndn(10))
    {
    case 0: return 0;
    case 1: return m;
    case 2: return rndn(4);
    case 3: return m - rndn(4);
    case 4: return (1ULL << (fb - 1)) ^ rndn(4);
    case 5: case 6: {
      /* short significand : n leading fraction bits, rest zero */
      int n = rndn(fb + 1);
      if(n == 0) {
	return 0;
      }
      return (rnd() & ((1ULL << n) - 1)) << (fb - n);
    }
    case 7: {
      /* runs of ones / zeros */
      int lo = rndn(fb), hi = rndn(fb);
      if(lo > hi) {
	int t = lo; lo = hi; hi = t;
      }
      uint64_t r = (((2ULL << hi) - 1) & ~((1ULL << lo) - 1)) & m;
      return (rnd() & 1) ? r : (~r & m);
    }
    default: return rnd() & m;
    }
}

/* generic float of exp width ew, frac width fb, exponent hint */
struct fmt_t {
  int ew, fb, bias, emax;
};
static const fmt_t FD = { 11, 52, 1023, 2047 };
static const fmt_t FS = { 8, 23, 127, 255 };

static uint64_t pack(const fmt_t &f, uint64_t s, int64_t e, uint64_t fr) {
  return (s << (f.ew + f.fb)) | (static_cast<uint64_t>(e) << f.fb) | fr;
}

static uint64_t gen_nan(const fmt_t &f) {
  uint64_t fr;
  uint64_t qb = 1ULL << (f.fb - 1);
  switch(rndn(4))
    {
    case 0: fr = qb; break;			/* default-like */
    case 1: fr = qb | gen_frac(f.fb); break;	/* quiet, payload */
    case 2: fr = (gen_frac(f.fb - 1)) | 1; break;	/* signaling-ish */
    default: fr = gen_frac(f.fb - 1); if(fr == 0) { fr = 1ULL << rndn(f.fb - 1); } break;
    }
  return pack(f, rnd() & 1, f.emax, fr);
}

/* exponent field (biased) clipped into [0, emax] */
static int64_t clip_e(const fmt_t &f, int64_t e) {
  if(e < 0) {
    return 0;
  }
  if(e > f.emax) {
    return f.emax;
  }
  return e;
}

static uint64_t gen_val(const fmt_t &f, int64_t ehint, bool use_hint) {
  uint64_t s = rnd() & 1;
  int c = rndn(100);
  if(c < 4) {
    return pack(f, s, 0, 0);				/* +-0 */
  }
  if(c < 7) {
    return pack(f, s, f.emax, 0);			/* +-inf */
  }
  if(c < 10) {
    return gen_nan(f);
  }
  if(c < 12) {
    /* fully random bits */
    uint64_t w = f.ew + f.fb + 1;
    return rnd() & ((w == 64) ? ~0ULL : ((1ULL << w) - 1));
  }
  int64_t e;
  if(use_hint && c < 70) {
    e = ehint;
  }
  else {
    switch(rndn(6))
      {
      case 0: e = 0; break;					/* denormal */
      case 1: e = 1 + rndn(3); break;				/* smallest normals */
      case 2: e = f.emax - 1 - rndn(3); break;			/* largest normals */
      case 3: e = f.bias - 64 + rndn(128); break;
      default: e = rndn(f.emax); break;
      }
  }
  e = clip_e(f, e);
  uint64_t fr = gen_frac(f.fb);
  if(e == f.emax) {
    /* keep hinted exponents finite most of the time */
    e = f.emax - 1;
  }
  return pack(f, s, e, fr);
}

static int64_t efield(const fmt_t &f, uint64_t v) {
  return (v >> f.fb) & f.emax;
}

/* exponent hint for operand b given a, per op class */
static int64_t hint_b(const fmt_t &f, int cls, uint64_t a) {
  int64_t ea = efield(f, a);
  int64_t pm = f.fb + 8;
  switch(cls)
    {
    case 0: /* add : near-equal exponents (cancellation, ties, alignment) */
      return ea + static_cast<int64_t>(rndn(2 * pm + 1)) - pm;
    case 1: { /* mul : product exponent near underflow / overflow / denormal */
      int64_t tgt;
      switch(rndn(5))
	{
	case 0: tgt = 0 - static_cast<int64_t>(rndn(f.fb + 4)); break;	/* deep underflow */
	case 1: tgt = static_cast<int64_t>(rndn(5)) - 2; break;		/* at emin */
	case 2: tgt = f.emax - 3 + static_cast<int64_t>(rndn(6)); break;	/* overflow edge */
	case 3: tgt = f.bias + static_cast<int64_t>(rndn(9)) - 4; break;
	default: tgt = rndn(f.emax); break;
	}
      return tgt - ea + f.bias;
    }
    case 2: { /* div : quotient exponent near the edges */
      int64_t tgt;
      switch(rndn(5))
	{
	case 0: tgt = 0 - static_cast<int64_t>(rndn(f.fb + 4)); break;
	case 1: tgt = static_cast<int64_t>(rndn(5)) - 2; break;
	case 2: tgt = f.emax - 3 + static_cast<int64_t>(rndn(6)); break;
	case 3: tgt = f.bias + static_cast<int64_t>(rndn(9)) - 4; break;
	default: tgt = rndn(f.emax); break;
	}
      return ea - tgt + f.bias;
    }
    default:
      return rndn(f.emax);
    }
}

/* near-equal magnitude partner for cancellation */
static uint64_t near_partner(const fmt_t &f, uint64_t a) {
  uint64_t w = f.ew + f.fb;
  uint64_t mag = a & ((1ULL << w) - 1);
  int64_t d = static_cast<int64_t>(rndn(9)) - 4;
  if(rnd() & 1) {
    d = d << rndn(f.fb);
  }
  uint64_t m2 = mag + d;
  if(m2 >= (static_cast<uint64_t>(f.emax) << f.fb)) {
    m2 = mag;
  }
  uint64_t s = (rnd() & 1) ? (a >> w) : ((a >> w) ^ 1);
  return (s << w) | m2;
}

static void gen_pair(const fmt_t &f, int cls, uint64_t &a, uint64_t &b) {
  a = gen_val(f, 0, false);
  if(cls == 0 && rndn(4) == 0) {
    b = near_partner(f, a);
  }
  else {
    b = gen_val(f, hint_b(f, cls, a), true);
  }
  if(rnd() & 1) {
    uint64_t t = a; a = b; b = t;
  }
}

/* widen an f32 bit pattern to register format */
static uint64_t w32(uint64_t s) {
  return f32_to_f64(F32(static_cast<uint32_t>(s))).v;
}

/* an S operand register is the LDS map of a single (S denormals stay
 * exponent-0 registers) */
static uint64_t s_operand(uint64_t s32) {
  return lds_map(static_cast<uint32_t>(s32));
}

static uint64_t gen_int64() {
  switch(rndn(12))
    {
    case 0: return 0;
    case 1: return 0x8000000000000000ULL;
    case 2: return 0x7fffffffffffffffULL;
    case 3: return static_cast<uint64_t>(static_cast<int64_t>(rndn(5)) - 2);
    case 4: case 5: {
      /* exact ties / near-ties for 24- and 53-bit rounding */
      int p = (rnd() & 1) ? 24 : 53;
      int n = p + 1 + rndn(63 - p);			/* total bits */
      int lowbits = n - p;
      uint64_t hi = (1ULL << (p - 1)) | (rnd() & ((1ULL << (p - 1)) - 1));
      uint64_t lo;
      switch(rndn(4))
	{
	case 0: lo = 1ULL << (lowbits - 1); break;		/* exact tie */
	case 1: lo = (1ULL << (lowbits - 1)) + 1; break;
	case 2: lo = (1ULL << (lowbits - 1)) - 1; break;
	default: lo = rnd() & ((1ULL << lowbits) - 1); break;
	}
      uint64_t v = (hi << lowbits) | lo;
      return (rnd() & 1) ? (0 - v) : v;
    }
    default: {
      int n = rndn(65);
      uint64_t v = (n == 64) ? rnd() : (rnd() & ((1ULL << n) - 1));
      return (rnd() & 1) ? (0 - v) : v;
    }
    }
}

static uint64_t gen_cvttq() {
  uint64_t s = rnd() & 1;
  switch(rndn(10))
    {
    case 0: case 1: {
      /* exact k + 0.5 (and k + 0.5 +- ulp) */
      int n = rndn(52);
      uint64_t k = rnd() & ((1ULL << n) - 1);
      uint64_t v = i64_to_f64(static_cast<int64_t>(2 * k + 1)).v - (1ULL << 52);
      int d = rndn(3);
      if(d == 1 && k != 0) { v += 1; }
      if(d == 2 && k != 0) { v -= 1; }
      return v | (s << 63);
    }
    case 2: /* int64 range edges : 2^63 boundary */
      return pack(FD, s, 1085 + rndn(3), gen_frac(52));
    case 3:
      return (s << 63) | 0x43e0000000000000ULL;	/* +-2^63 */
    case 4:
      return pack(FD, s, 1023 + rndn(64), gen_frac(52));
    case 5:
      return pack(FD, s, 1023 - 3 + rndn(5), gen_frac(52));
    case 6:
      return pack(FD, s, 1075 + rndn(12), gen_frac(52));
    default:
      return gen_val(FD, 0, false);
    }
}

/* ---------------- harness ---------------- */
static Vtb_fp *top;
static uint64_t g_cycle = 0;

static void set_w(uint32_t *w, int lane, uint64_t v) {
  w[2 * lane] = static_cast<uint32_t>(v);
  w[2 * lane + 1] = static_cast<uint32_t>(v >> 32);
}
static uint64_t get_w(const uint32_t *w, int lane) {
  return static_cast<uint64_t>(w[2 * lane]) | (static_cast<uint64_t>(w[2 * lane + 1]) << 32);
}

struct pend_t {
  bool valid;
  int op, rm;
  uint64_t a, b, exp;
  bool ev6, dnz;
  uint32_t exc;
  bool unm;
};

struct div_slot_t {
  bool active;
  uint64_t start_cycle;
  int op, rm;
  uint64_t a, b, exp;
  bool ev6, dnz;
  uint32_t exc;
  bool unm;
};

/* operands whose exact result sits a few ulps either side of the
 * smallest normal : the tininess-after-rounding edge (a result that
 * rounds up to the smallest normal may or may not be tiny).  cls 0 add,
 * 1 sub, 2 mul, 3 div; is_s works on singles (LDS-mapped registers) */
static void gen_near_min(int cls, bool is_s, uint64_t &a, uint64_t &b) {
  softfloat_roundingMode = sf_rm[rndn(4)];
  uint64_t sa = rnd() & 1;
  int d = static_cast<int>(rndn(9)) - 4;
  if(is_s) {
    float32_t mn = F32(0x00800000u | (static_cast<uint32_t>(rnd() & 1) << 31));
    float32_t x = F32(static_cast<uint32_t>(pack(FS, sa, (cls == 0 || cls == 1) ? 1 + rndn(3) : 127 - 12 + rndn(25), gen_frac(23))));
    float32_t y;
    if(cls == 0) {
      y = f32_sub(mn, x);
    }
    else if(cls == 1) {
      y = f32_sub(x, mn);
    }
    else if(cls == 2) {
      y = f32_div(mn, x);
    }
    else {
      y = f32_mul(mn, x);
    }
    y.v = static_cast<uint32_t>(static_cast<int64_t>(y.v) + d);
    if(cls == 3) {
      a = lds_map(y.v);
      b = lds_map(x.v);
    }
    else {
      a = lds_map(x.v);
      b = lds_map(y.v);
    }
  }
  else {
    float64_t mn = F64(0x0010000000000000ULL | ((rnd() & 1) << 63));
    float64_t x = F64(pack(FD, sa, (cls == 0 || cls == 1) ? 1 + rndn(3) : 1023 - 40 + rndn(81), gen_frac(52)));
    float64_t y;
    if(cls == 0) {
      y = f64_sub(mn, x);
    }
    else if(cls == 1) {
      y = f64_sub(x, mn);
    }
    else if(cls == 2) {
      y = f64_div(mn, x);
    }
    else {
      y = f64_mul(mn, x);
    }
    y.v = static_cast<uint64_t>(static_cast<int64_t>(y.v) + d);
    if(cls == 3) {
      a = y.v;
      b = x.v;
    }
    else {
      a = x.v;
      b = y.v;
    }
  }
}

static void gen_fpu_operands(int op, uint64_t &a, uint64_t &b) {
  if(rndn(6) == 0) {
    switch(op)
      {
      case FOP_ADDT: gen_near_min(0, false, a, b); return;
      case FOP_SUBT: gen_near_min(1, false, a, b); return;
      case FOP_MULT: gen_near_min(2, false, a, b); return;
      case FOP_ADDS: gen_near_min(0, true, a, b); return;
      case FOP_SUBS: gen_near_min(1, true, a, b); return;
      case FOP_MULS: gen_near_min(2, true, a, b); return;
      case FOP_CVTTS:
	/* a double a few single ulps around 2^-126, random low bits */
	a = rnd();
	b = (0x3810000000000000ULL + ((static_cast<int64_t>(rndn(9)) - 4) << 29) + (rnd() & ((1ULL << 29) - 1))) |
	  ((rnd() & 1) << 63);
	return;
      default:
	break;
      }
  }
  switch(op)
    {
    case FOP_ADDT: case FOP_SUBT:
      gen_pair(FD, 0, a, b);
      break;
    case FOP_MULT:
      gen_pair(FD, 1, a, b);
      break;
    case FOP_ADDS: case FOP_SUBS: {
      uint64_t x, y;
      gen_pair(FS, 0, x, y);
      a = s_operand(x);
      b = s_operand(y);
      break;
    }
    case FOP_MULS: {
      uint64_t x, y;
      gen_pair(FS, 1, x, y);
      a = s_operand(x);
      b = s_operand(y);
      break;
    }
    case FOP_CVTTS: {
      a = rnd();
      int c = rndn(4);
      if(c == 0) {
	/* exactly-S values, plus doubles right at single boundaries */
	b = w32(gen_val(FS, 0, false));
      }
      else if(c == 1) {
	b = pack(FD, rnd() & 1, 1023 - 160 + rndn(40), gen_frac(52));	/* single denormal range */
      }
      else if(c == 2) {
	b = pack(FD, rnd() & 1, 1023 + 124 + rndn(8), gen_frac(52));	/* single overflow edge */
      }
      else {
	b = gen_val(FD, 0, false);
      }
      break;
    }
    case FOP_CVTTQ:
      a = rnd();
      b = gen_cvttq();
      break;
    default: /* cvtqt / cvtqs */
      a = rnd();
      b = gen_int64();
      break;
    }
}

static void gen_div_operands(int op, uint64_t &a, uint64_t &b) {
  if((op < 2) && (rndn(6) == 0)) {
    gen_near_min(3, op & 1, a, b);
    return;
  }
  const fmt_t &f = (op & 1) ? FS : FD;
  uint64_t x, y;
  if(op < 2) {
    if(rndn(4) == 0) {
      /* exact quotient : a = b * c with short significands */
      softfloat_roundingMode = softfloat_round_near_even;
      y = gen_val(f, 0, false);
      uint64_t c = gen_val(f, 0, false);
      if(op & 1) {
	x = f32_mul(F32(y), F32(c)).v;
      }
      else {
	x = f64_mul(F64(y), F64(c)).v;
      }
    }
    else {
      gen_pair(f, 2, x, y);
    }
  }
  else {
    x = rnd();
    if(rndn(4) == 0) {
      /* exact squares */
      softfloat_roundingMode = softfloat_round_near_even;
      uint64_t c = gen_val(f, 0, false);
      if(op & 1) {
	y = f32_mul(F32(c), F32(c)).v;
      }
      else {
	y = f64_mul(F64(c), F64(c)).v;
      }
    }
    else {
      y = gen_val(f, 0, false);
    }
    /* mostly non-negative radicands (negative ones are just default NaN) */
    if(rndn(4) != 0) {
      y &= ~(1ULL << (f.ew + f.fb));
    }
  }
  if(op & 1) {
    a = s_operand(x);
    b = s_operand(y);
  }
  else {
    a = x;
    b = y;
  }
}

/* coverage : result class + exact-tie detection (near_even and
 * near_maxMag only disagree on an exact halfway case) */
enum { CV_TIE, CV_INEXACT, CV_ZERO, CV_DENORM, CV_INF, CV_NAN, CV_MAXFIN, CV_N };
static const char *cv_names[CV_N] = { "tie", "inexact", "zero", "denorm", "inf", "nan", "maxfin" };
static void classify(uint64_t *cv, bool is_s, bool is_int, uint64_t y, uint64_t (*f)(int, int, uint64_t, uint64_t),
		     int op, int rm, uint64_t a, uint64_t b) {
  softfloat_exceptionFlags = 0;
  uint64_t yn = f(op, 2, a, b);
  if(softfloat_exceptionFlags & softfloat_flag_inexact) {
    cv[CV_INEXACT]++;
  }
  uint_fast8_t save = sf_rm[2];
  (void)save;
  softfloat_roundingMode = softfloat_round_near_maxMag;
  /* re-run with ties-away by temporarily patching the table */
  static uint_fast8_t *tbl = const_cast<uint_fast8_t *>(sf_rm);
  tbl[2] = softfloat_round_near_maxMag;
  uint64_t ym = f(op, 2, a, b);
  tbl[2] = softfloat_round_near_even;
  if(ym != yn) {
    cv[CV_TIE]++;
  }
  if(is_int) {
    return;
  }
  uint64_t e = (y >> 52) & 0x7ff, fr = y & 0x000fffffffffffffULL;
  if((y & ~(1ULL << 63)) == 0) {
    cv[CV_ZERO]++;
  }
  else if(e == 0x7ff) {
    cv[fr ? CV_NAN : CV_INF]++;
  }
  else if(is_s ? (e < 897) : (e == 0)) {
    cv[CV_DENORM]++;
  }
  else if((y & ~(1ULL << 63)) == (is_s ? 0x47efffffe0000000ULL : 0x7fefffffffffffffULL)) {
    cv[CV_MAXFIN]++;
  }
  (void)rm;
}

/* ISS predicate formulas (alpha_interp.cc 0x17 and 0x31..0x37) */
static bool iss_is_zero(uint64_t b) { return (b & ~(1ULL << 63)) == 0; }

int main(int argc, char **argv) {
  uint64_t n_fpu = 2000000, n_div = 200000, n_fn = 20000000;
  for(int i = 1; i < argc; i++) {
    if(!strcmp(argv[i], "-n") && i + 1 < argc) {
      n_fpu = strtoull(argv[++i], nullptr, 0);
    }
    else if(!strcmp(argv[i], "-d") && i + 1 < argc) {
      n_div = strtoull(argv[++i], nullptr, 0);
    }
    else if(!strcmp(argv[i], "-f") && i + 1 < argc) {
      n_fn = strtoull(argv[++i], nullptr, 0);
    }
    else if(!strcmp(argv[i], "-s") && i + 1 < argc) {
      g_rs = strtoull(argv[++i], nullptr, 0) | 1;
    }
  }
  Verilated::commandArgs(argc, argv);
  top = new Vtb_fp;

  uint64_t fpu_cnt[10][4] = {}, fpu_bad[10][4] = {};
  uint64_t fx_cnt = 0, fx_bad = 0, fx_seen[7] = {};
  uint64_t div_cnt[4][4] = {}, div_bad[4][4] = {}, div_lat_bad = 0;
  uint64_t fn_cnt = 0, fn_bad[8] = {};
  uint64_t fpu_cv[10][CV_N] = {}, div_cv[4][CV_N] = {};
  int printed = 0;
  const int NDIV = 4;
  const int FP_LAT = 4, FDIV_LAT = 60;
  pend_t pipe[FP_LAT] = {};
  div_slot_t ds[NDIV] = {};

  /* reset */
  top->reset = 1;
  for(int i = 0; i < 4; i++) {
    top->clk = 0; top->eval(); top->clk = 1; top->eval();
  }
  top->reset = 0;

  bool fpu_left = true, div_left = true, fn_left = true;
  bool div_busy_any = false, pipe_busy = false;
  while(fpu_left || div_left || fn_left || div_busy_any || pipe_busy) {
    /* ---- drive this cycle's inputs ---- */
    pend_t cur = {};
    if(fpu_left) {
      int oi = rndn(10);
      cur.op = fpu_ops[oi];
      cur.rm = rndn(4);
      gen_fpu_operands(cur.op, cur.a, cur.b);
      /* ~3% bubbles (go low) : those slots are not checked */
      cur.valid = (rndn(32) != 0);
      cur.ev6 = rnd() & 1;
      cur.dnz = (rndn(4) == 0);
      if(cur.valid) {
	if(cur.ev6) {
	  gold_t g = ref_fpu_ev6(cur.op, cur.rm, cur.a, cur.b, cur.dnz);
	  cur.exp = g.y;
	  cur.exc = g.exc;
	  cur.unm = g.unm;
	}
	else {
	  cur.exp = ref_fpu(cur.op, cur.rm, cur.a, cur.b);
	}
      }
    }
    /* one ev6 / dnz pair per cycle, shared by the fpu and the dividers
     * started this cycle */
    top->ev6 = cur.ev6;
    top->dnz = cur.dnz;
    top->fpu_go = cur.valid;
    top->fpu_op = cur.op;
    top->fpu_rm = cur.rm;
    top->fpu_a = cur.a;
    top->fpu_b = cur.b;

    uint32_t dstart = 0, dop = 0, drm = 0;
    top->clk = 0;
    top->eval();
    /* outputs of this cycle (registers updated by previous edges) */
    for(int i = 0; i < NDIV; i++) {
      bool dn = (top->div_done >> i) & 1;
      bool by = (top->div_busy >> i) & 1;
      if(ds[i].active) {
	uint64_t lat = g_cycle - ds[i].start_cycle;
	if(dn != (lat == FDIV_LAT) || by != (lat < FDIV_LAT)) {
	  if(div_lat_bad++ < 10) {
	    fprintf(stderr, "div[%d] lat %lu done %d busy %d\n", i, lat, dn, by);
	  }
	}
	if(dn) {
	  uint64_t y = get_w(top->div_y, i);
	  div_cnt[ds[i].op][ds[i].rm]++;
	  classify(div_cv[ds[i].op], ds[i].op & 1, false, ds[i].exp, ref_div, ds[i].op, ds[i].rm, ds[i].a, ds[i].b);
	  if(y != ds[i].exp) {
	    div_bad[ds[i].op][ds[i].rm]++;
	    if(printed++ < 40) {
	      fprintf(stderr, "MISMATCH %s/%s%s a=%016lx b=%016lx rtl=%016lx iss=%016lx\n",
		      div_names[ds[i].op], rm_names[ds[i].rm], ds[i].ev6 ? (ds[i].dnz ? "/ev6dnz" : "/ev6") : "",
		      ds[i].a, ds[i].b, y, ds[i].exp);
	    }
	  }
	  if(ds[i].ev6) {
	    uint32_t fx = (top->div_fx >> (6 * i)) & 0x3f;
	    bool unm = (top->div_unm >> i) & 1;
	    fx_cnt++;
	    for(int k = 0; k < 6; k++) {
	      fx_seen[k] += (ds[i].exc >> (k + 1)) & 1;
	    }
	    fx_seen[6] += ds[i].unm;
	    if((fx != (ds[i].exc >> 1)) || (unm != ds[i].unm)) {
	      fx_bad++;
	      if(printed++ < 40) {
		fprintf(stderr, "FX MISMATCH %s/%s%s a=%016lx b=%016lx rtl fx=%02x unm=%d iss fx=%02x unm=%d\n",
			div_names[ds[i].op], rm_names[ds[i].rm], ds[i].dnz ? "/dnz" : "", ds[i].a, ds[i].b,
			fx, unm, ds[i].exc >> 1, ds[i].unm);
	      }
	    }
	  }
	  ds[i].active = false;
	}
      }
      else if(dn || by) {
	if(div_lat_bad++ < 10) {
	  fprintf(stderr, "div[%d] spurious done/busy\n", i);
	}
      }
    }
    if(pipe[FP_LAT - 1].valid) {
      const pend_t &p = pipe[FP_LAT - 1];
      int oi = 0;
      while(fpu_ops[oi] != p.op) {
	oi++;
      }
      fpu_cnt[oi][p.rm]++;
      classify(fpu_cv[oi], (p.op & 4) || p.op == FOP_CVTTS || p.op == FOP_CVTQS, p.op == FOP_CVTTQ,
	       p.exp, ref_fpu, p.op, p.rm, p.a, p.b);
      if(top->fpu_y != p.exp) {
	fpu_bad[oi][p.rm]++;
	if(printed++ < 40) {
	  fprintf(stderr, "MISMATCH %s/%s%s a=%016lx b=%016lx rtl=%016lx iss=%016lx\n",
		  fpu_names[oi], rm_names[p.rm], p.ev6 ? (p.dnz ? "/ev6dnz" : "/ev6") : "",
		  p.a, p.b, static_cast<uint64_t>(top->fpu_y), p.exp);
	}
      }
      if(p.ev6) {
	uint32_t fx = top->fpu_fx;
	bool unm = top->fpu_unm;
	fx_cnt++;
	for(int k = 0; k < 6; k++) {
	  fx_seen[k] += (p.exc >> (k + 1)) & 1;
	}
	fx_seen[6] += p.unm;
	if((fx != (p.exc >> 1)) || (unm != p.unm)) {
	  fx_bad++;
	  if(printed++ < 40) {
	    fprintf(stderr, "FX MISMATCH %s/%s%s a=%016lx b=%016lx rtl fx=%02x unm=%d iss fx=%02x unm=%d\n",
		    fpu_names[oi], rm_names[p.rm], p.dnz ? "/dnz" : "", p.a, p.b, fx, unm, p.exc >> 1, p.unm);
	  }
	}
      }
    }
    /* ---- start new divides (allowed when idle or in the done cycle) ---- */
    if(div_left) {
      for(int i = 0; i < NDIV; i++) {
	if(!ds[i].active) {
	  div_slot_t &d = ds[i];
	  d.active = true;
	  d.start_cycle = g_cycle;
	  d.op = rndn(4);
	  d.rm = rndn(4);
	  gen_div_operands(d.op, d.a, d.b);
	  d.ev6 = cur.ev6;
	  d.dnz = cur.dnz;
	  if(d.ev6) {
	    gold_t g = ref_div_ev6(d.op, d.rm, d.a, d.b, d.dnz);
	    d.exp = g.y;
	    d.exc = g.exc;
	    d.unm = g.unm;
	  }
	  else {
	    d.exp = ref_div(d.op, d.rm, d.a, d.b);
	  }
	  dstart |= 1u << i;
	  dop |= d.op << (2 * i);
	  drm |= d.rm << (2 * i);
	  set_w(top->div_a, i, d.a);
	  set_w(top->div_b, i, d.b);
	}
      }
    }
    top->div_start = dstart;
    top->div_op = dop;
    top->div_rm = drm;

    /* helper functions : new random inputs, evaluated combinationally */
    if(fn_left) {
      uint64_t fa, fb;
      uint32_t fm;
      int c = rndn(4);
      if(c == 0) {
	fa = gen_val(FD, 0, false);
	fb = (rnd() & 1) ? fa : ((rnd() & 1) ? (fa ^ (1ULL << 63)) : gen_val(FD, efield(FD, fa), true));
      }
      else if(c == 1) {
	gen_pair(FD, 0, fa, fb);
      }
      else {
	fa = w32(gen_val(FS, 0, false));
	fb = gen_val(FD, 0, false);
      }
      fm = (rnd() & 1) ? static_cast<uint32_t>(gen_val(FS, 0, false)) : static_cast<uint32_t>(rnd());
      top->fn_a = fa;
      top->fn_b = fb;
      top->fn_m = fm;
      top->clk = 0;
      top->eval();
      softfloat_roundingMode = sf_rm[rndn(4)];
      uint32_t ecmp = (f64_eq(F64(fa), F64(fb)) ? 1 : 0) |
	(f64_lt(F64(fa), F64(fb)) ? 2 : 0) |
	(f64_le(F64(fa), F64(fb)) ? 4 : 0) |
	((f64_eq(F64(fa), F64(fa)) && f64_eq(F64(fb), F64(fb))) ? 0 : 8) |
	(iss_is_zero(fa) ? 16 : 0);
      uint64_t elds = f32_to_f64(F32(fm)).v;
      bool a_eq0 = iss_is_zero(fa);
      bool a_lt0 = f64_lt(F64(fa), F64(0));
      bool a_le0 = f64_le(F64(fa), F64(0));
      bool sgn = (fa >> 63) & 1;
      uint32_t epred =
	(a_eq0 ? 1 : 0) |				/* fbeq */
	(!a_eq0 ? 2 : 0) |				/* fbne */
	((sgn && !a_eq0) ? 4 : 0) |			/* fblt */
	((sgn || a_eq0) ? 8 : 0) |			/* fble */
	((!sgn || a_eq0) ? 16 : 0) |			/* fbge */
	((!sgn && !a_eq0) ? 32 : 0) |			/* fbgt */
	(a_eq0 ? 64 : 0) | (!a_eq0 ? 128 : 0) |		/* fcmoveq/ne */
	(a_lt0 ? 256 : 0) | (!a_lt0 ? 512 : 0) |	/* fcmovlt/ge */
	(a_le0 ? 1024 : 0) | (!a_le0 ? 2048 : 0);	/* fcmovle/gt */
      fn_cnt++;
      if(top->fn_cmp != ecmp) {
	fn_bad[0]++;
	if(printed++ < 40) {
	  fprintf(stderr, "MISMATCH cmp a=%016lx b=%016lx rtl=%x iss=%x\n", fa, fb, top->fn_cmp, ecmp);
	}
      }
      if(top->fn_lds != elds) {
	fn_bad[1]++;
	if(printed++ < 40) {
	  fprintf(stderr, "MISMATCH lds m=%08x rtl=%016lx iss=%016lx\n", fm, static_cast<uint64_t>(top->fn_lds), elds);
	}
      }
      {
	uint32_t ests = sts_map(fa);
	if(top->fn_sts != ests) {
	  fn_bad[2]++;
	  if(printed++ < 40) {
	    fprintf(stderr, "MISMATCH sts r=%016lx rtl=%08x iss=%08x\n", fa, top->fn_sts, ests);
	  }
	}
      }
      if(top->fn_pred != epred) {
	fn_bad[3]++;
	if(printed++ < 40) {
	  fprintf(stderr, "MISMATCH pred a=%016lx rtl=%03x iss=%03x\n", fa, top->fn_pred, epred);
	}
      }
      if(fn_cnt >= n_fn) {
	fn_left = false;
      }
    }

    /* ---- clock edge ---- */
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    g_cycle++;
    for(int i = FP_LAT - 1; i > 0; i--) {
      pipe[i] = pipe[i - 1];
    }
    pipe[0] = cur;

    /* stop conditions */
    uint64_t mn = ~0ULL;
    for(int o = 0; o < 10; o++) {
      for(int r = 0; r < 4; r++) {
	mn = (fpu_cnt[o][r] < mn) ? fpu_cnt[o][r] : mn;
      }
    }
    fpu_left = (mn < n_fpu);
    uint64_t dmn = ~0ULL;
    for(int o = 0; o < 4; o++) {
      for(int r = 0; r < 4; r++) {
	dmn = (div_cnt[o][r] < dmn) ? div_cnt[o][r] : dmn;
      }
    }
    div_left = (dmn < n_div);
    div_busy_any = false;
    for(int i = 0; i < NDIV; i++) {
      div_busy_any |= ds[i].active;
    }
    pipe_busy = false;
    for(int i = 0; i < FP_LAT; i++) {
      pipe_busy |= pipe[i].valid;
    }
  }

  uint64_t tot_bad = 0;
  printf("cycles %lu\n", g_cycle);
  printf("%-6s", "op");
  for(int r = 0; r < 4; r++) {
    printf("  %22s", rm_names[r]);
  }
  printf("\n");
  for(int o = 0; o < 10; o++) {
    printf("%-6s", fpu_names[o]);
    for(int r = 0; r < 4; r++) {
      printf("  %12lu / %7lu", fpu_cnt[o][r], fpu_bad[o][r]);
      tot_bad += fpu_bad[o][r];
    }
    printf("\n");
  }
  for(int o = 0; o < 4; o++) {
    printf("%-6s", div_names[o]);
    for(int r = 0; r < 4; r++) {
      printf("  %12lu / %7lu", div_cnt[o][r], div_bad[o][r]);
      tot_bad += div_bad[o][r];
    }
    printf("\n");
  }
  printf("coverage (all rm) :");
  for(int c = 0; c < CV_N; c++) {
    printf(" %9s", cv_names[c]);
  }
  printf("\n");
  for(int o = 0; o < 14; o++) {
    uint64_t *cv = (o < 10) ? fpu_cv[o] : div_cv[o - 10];
    printf("  %-6s            ", (o < 10) ? fpu_names[o] : div_names[o - 10]);
    for(int c = 0; c < CV_N; c++) {
      printf(" %9lu", cv[c]);
    }
    printf("\n");
  }
  printf("div latency/handshake errors %lu\n", div_lat_bad);
  printf("fn vectors %lu : cmp bad %lu lds bad %lu sts bad %lu pred bad %lu\n",
	 fn_cnt, fn_bad[0], fn_bad[1], fn_bad[2], fn_bad[3]);
  printf("ev6 flag checks %lu : bad %lu ; seen INV %lu DZE %lu OVF %lu UNF %lu INE %lu IOV %lu unmasked %lu\n",
	 fx_cnt, fx_bad, fx_seen[0], fx_seen[1], fx_seen[2], fx_seen[3], fx_seen[4], fx_seen[5], fx_seen[6]);
  tot_bad += div_lat_bad + fn_bad[0] + fn_bad[1] + fn_bad[2] + fn_bad[3] + fx_bad;
  printf("TOTAL MISMATCHES %lu\n", tot_bad);
  delete top;
  return tot_bad ? 1 : 0;
}
