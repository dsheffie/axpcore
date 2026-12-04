#ifndef __ALPHA_FPU_HH__
#define __ALPHA_FPU_HH__

/* alpha FP via Berkeley SoftFloat : deterministic, host-independent,
 * explicit per-op rounding.  the FP register file holds values in
 * "register format" :
 *   T (double)  : register bits == IEEE double, used directly
 *   S (single)  : the single's VALUE held as a double (LDS expands
 *                 mem-single -> register-double; STS narrows back).
 *                 f32_to_f64 / f64_to_f32 are exactly that expand /
 *                 narrow, so S ops read the operand with f64_to_f32
 *                 and write the result with f32_to_f64.
 *   Q (integer) : two's-complement in the low 64 bits (our convention,
 *                 CVTTQ/CVTQx agree; longword uses the scrambled
 *                 <63:62>,<58:29> layout handled inline for CVTLQ/QL).
 *
 * rounding qualifier is instruction bits <12:11> (func<7:6>) :
 *   0 /C chopped  1 /M minus-inf  2 normal(nearest-even)  3 /D dynamic
 * dynamic reads FPCR<59:58>.  VAX rounding (ties-away) lands in the
 * VAX path when 0x15 is filled. */

extern "C" {
#include "softfloat.h"
}

static inline float64_t sf_f64(uint64_t b) {
  float64_t x;
  x.v = b;
  return x;
}
static inline uint64_t sf_bits64(float64_t x) {
  return x.v;
}
static inline float32_t sf_f32(uint32_t b) {
  float32_t x;
  x.v = b;
  return x;
}

/* decode the Alpha rounding qualifier (func<7:6>) into a softfloat
 * rounding mode, resolving dynamic (/D) via FPCR<59:58>. */
static inline uint_fast8_t alpha_sf_round(uint32_t func, uint64_t fpcr) {
  uint32_t rq = (func >> 6) & 3;
  if(rq == 3) {
    rq = (fpcr >> 58) & 3;
    /* dynamic : 0=chop 1=minus 2=normal 3=plus */
    switch(rq)
      {
      case 0: return softfloat_round_minMag;
      case 1: return softfloat_round_min;
      case 2: return softfloat_round_near_even;
      default: return softfloat_round_max;
      }
  }
  /* static : 0=chop 1=minus 2=normal (3 handled above) */
  switch(rq)
    {
    case 0: return softfloat_round_minMag;
    case 1: return softfloat_round_min;
    default: return softfloat_round_near_even;
    }
}

/* write an S result back to register format (expand single->double) */
static inline uint64_t sf_s_to_reg(float32_t x) {
  return sf_bits64(f32_to_f64(x));
}

/* LDS / STS move bits, they never convert (Alpha ARM 4.8.4 / 4.8.6) :
 * LDS  Fa <- m<31> || MAP_S(m<30:23>) || m<22:0> || 0<28:0>, where MAP_S
 *      widens the exponent (11111111 -> 111 1111 1111, 0 -> 0, else m<30>
 *      then three copies of NOT m<30>, then m<29:23>)
 * STS  m<31:30> <- Fa<63:62>, m<29:0> <- Fa<58:29>
 * so cvtql + sts stores the longword, and NaN payloads / S denormals
 * survive the round trip untouched */
static inline uint64_t lds_map(uint32_t m) {
  uint64_t e = (m >> 23) & 0xff;
  uint64_t x;
  if(e == 0xff) {
    x = 0x7ff;
  }
  else if(e == 0) {
    x = 0;
  }
  else {
    x = ((e >> 7) << 10) | (((e >> 7) ? 0UL : 7UL) << 7) | (e & 0x7f);
  }
  return (static_cast<uint64_t>(m >> 31) << 63) | (x << 52) | (static_cast<uint64_t>(m & 0x7fffff) << 29);
}
static inline uint32_t sts_map(uint64_t r) {
  return static_cast<uint32_t>(((r >> 62) << 30) | ((r >> 29) & 0x3fffffff));
}
/* VAX F/G helpers for alpha_interp.cc's FLTV DEBUG STAND-IN (2026-12-03):
 * NOT VALIDATED against hardware, ES40-Emu or the handbook pseudocode.
 * memory : 16-bit words in PDP-11 order (word 0, with sign and exponent,
 * at the lowest address).  F register format = G register format, the
 * 8-bit exponent rebiased by 1024 - 128 (no inf/NaN special case).
 * value : G register bits read as an IEEE double are 4x the VAX value. */
static inline uint64_t vax_wswap64(uint64_t x) {
  return (x << 48) | ((x << 16) & 0x0000ffff00000000UL) | ((x >> 16) & 0x00000000ffff0000UL) | (x >> 48);
}
static inline uint64_t vax_ldf_map(uint32_t m) {
  uint32_t f = (m << 16) | (m >> 16);
  uint64_t e = (f >> 23) & 0xff;
  uint64_t x = (e == 0) ? 0 : (e + 896);
  return (static_cast<uint64_t>(f >> 31) << 63) | (x << 52) | (static_cast<uint64_t>(f & 0x7fffff) << 29);
}
static inline uint32_t vax_stf_map(uint64_t r) {
  uint32_t f = static_cast<uint32_t>(((r >> 62) << 30) | ((r >> 29) & 0x3fffffff));
  return (f << 16) | (f >> 16);
}
/* G register bits -> the IEEE double of the same value (exponent - 2);
 * VAX exponents 0-2 (zero, reserved operand, the 2 lowest binades) -> 0 */
static inline uint64_t vax_g_to_true(uint64_t g) {
  return (((g >> 52) & 0x7ff) <= 2) ? 0 : (g - (2UL << 52));
}
/* IEEE double -> G register bits (exponent + 2); zero and denormals -> the
 * VAX true zero (never -0 : that is a reserved operand), overflow saturates */
static inline uint64_t vax_true_to_g(uint64_t t) {
  uint64_t e = (t >> 52) & 0x7ff;
  if(e == 0) {
    return 0;
  }
  if(e >= 0x7fe) {
    return (t & (1UL << 63)) | 0x7fffffffffffffffUL;
  }
  return t + (2UL << 52);
}

/* an S operand is the single its register bits STS-map to : what the
 * OS completion code (STS, then unpack the longword) works on.  the same
 * as narrowing the double for every normal S value; a register with
 * exponent 0 is the S denormal, not a T denormal (alpha_fp.sv mirrors
 * this with the S emin, 897, for exponent-0 S operands) */
static inline float32_t sf_reg_to_s(uint64_t regbits) {
  return sf_f32(sts_map(regbits));
}

#endif
