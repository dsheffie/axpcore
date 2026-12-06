/* ev6_tlb unit test : random IPR ops + lookups, lockstep against a C++ model written from the
 * 21264/EV67 HRM (section 5.2.1-5.2.5, 5.3.1-5.3.6).  Built once per side :
 *   ITB : verilator -GISIDE=1 -CFLAGS -DTB_ISIDE      DTB : verilator -GISIDE=0
 * usage : tb_ev6_itb|tb_ev6_dtb [iters] [seed]
 * build (from a dir WITHOUT axpcore's LTO verilated.o on make's VPATH, i.e. copy both files out):
 *   verilator --cc --exe --build -Wall -Wno-DECLFILENAME -Wno-UNUSED -GISIDE=1 -CFLAGS -DTB_ISIDE \
 *     --Mdir obj_itb -o tb_ev6_itb ev6_tlb.sv tb_ev6_tlb.cc -CFLAGS -O2 -MAKEFLAGS "CXX=g++ LINK=g++"
 * mutation-checked 11-28 : IS ignoring ASN, GH2 PA bits, GH3 mask, ITB_IA resetting the pointer,
 * IAP no-op, ITB PFN field position all FAIL (the ITB-only ones pass on the DTB build, as they should).
 */
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <random>
#include "Vev6_tlb.h"
#include "verilated.h"

enum { OP_TAG = 0, OP_PTE, OP_IA, OP_IAP, OP_IS };
static const int N = 48;   /* machine.vh EV6_TB_ENTRIES */

struct ent_t {
  bool valid = false;
  uint64_t tag = 0;    /* VA[47:13] */
  uint32_t asn = 0;
  bool asm_ = false;
  uint32_t gh = 0;
  uint64_t pfn = 0;    /* PA[43:13] */
  uint32_t re = 0, we = 0, fo = 0;
};

struct model_t {
  bool iside;
  ent_t e[N];
  int rr = 0;
  uint64_t tag_latch = 0;

  static bool tag_eq(uint64_t a, uint64_t b, uint32_t gh) {
    uint64_t m = 0x7ffffffffUL & ~((1UL << (3*gh)) - 1);
    return ((a ^ b) & m) == 0;
  }
  static uint64_t vpn(uint64_t v) {
    return (v >> 13) & 0x7ffffffffUL;
  }
  int lookup(uint64_t va, uint32_t asn) const {
    for(int i = 0; i < N; i++) {
      if(e[i].valid && (e[i].asm_ || e[i].asn == asn) && tag_eq(e[i].tag, vpn(va), e[i].gh)) {
	return i;
      }
    }
    return -1;
  }
  uint64_t pa(int i, uint64_t va) const {
    uint64_t lo = (1UL << (3*e[i].gh)) - 1;
    uint64_t pfn = (e[i].pfn & ~lo) | ((va >> 13) & lo);
    return (pfn << 13) | (va & 0x1fff);
  }
  void op(int o, uint64_t d, uint32_t asn) {
    switch(o)
      {
      case OP_TAG:
	tag_latch = vpn(d);
	break;
      case OP_PTE: {
	ent_t &x = e[rr];
	x.valid = true;
	x.tag = tag_latch;
	x.asn = asn;
	x.asm_ = (d >> 4) & 1;
	x.gh = (d >> 5) & 3;
	x.pfn = iside ? (d >> 13) & 0x7fffffff : (d >> 32) & 0x7fffffff;
	x.re = (d >> 8) & 0xf;
	x.we = iside ? 0 : (d >> 12) & 0xf;
	x.fo = iside ? 0 : (d >> 1) & 3;
	rr = (rr + 1) % N;
	break;
      }
      case OP_IA:
	for(int i = 0; i < N; i++) {
	  e[i].valid = false;
	}
	if(!iside) {
	  rr = 0;
	}
	break;
      case OP_IAP:
	for(int i = 0; i < N; i++) {
	  if(!e[i].asm_) {
	    e[i].valid = false;
	  }
	}
	break;
      case OP_IS:
	for(int i = 0; i < N; i++) {
	  if(e[i].valid && (e[i].asm_ || e[i].asn == asn) && tag_eq(e[i].tag, vpn(d), e[i].gh)) {
	    e[i].valid = false;
	  }
	}
	break;
      default:
	break;
      }
  }
};

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  long iters = argc > 1 ? atol(argv[1]) : 2000000;
  uint32_t seed = argc > 2 ? atoi(argv[2]) : 1;
  std::mt19937_64 rng(seed);
  Vev6_tlb *t = new Vev6_tlb;
  model_t m;
#ifdef TB_ISIDE
  m.iside = true;
#else
  m.iside = false;
#endif
  auto tick = [&]() {
    t->clk = 0;
    t->eval();
    t->clk = 1;
    t->eval();
  };
  t->reset = 1;
  t->op_valid = 0;
  tick();
  t->reset = 0;

  /* small VA / ASN pools so hits, GH overlaps and duplicate mappings happen often; the top
   * VA bits [47:40] are exercised too (VA_48) */
  auto rva = [&]() -> uint64_t {
    uint64_t v = (rng() % 16) << 13;
    v |= (rng() % 2) << 22;
    v |= (rng() & 1) ? (uint64_t(rng() % 256) << 40) : 0;
    v |= rng() & 0x3fffff & ((rng() & 1) ? 0x3fffff : 0x1fff);
    return v & ((1UL << 48) - 1);
  };
  auto rpte = [&]() -> uint64_t {
    uint64_t pfn = rng() & 0x7fffffff;
    uint64_t d = (m.iside ? (pfn << 13) : (pfn << 32)) | (rng() & 0xff76);
    if(rng() % 4 != 0) {
      d &= ~0x60UL;   /* GH != 0 on a quarter of fills */
    }
    return d;
  };
  long hits = 0, errs = 0, commits = 0;
  for(long i = 0; i < iters && errs < 10; i++) {
    uint32_t asn = (rng() % 2) ? 0 : (rng() & 0xff);
    if(rng() % 2) {
      asn = 1;
    }
    uint64_t va = rva();
    t->asn = asn;
    t->va = va;
    int r = rng() % 100;
    int o = -1;
    uint64_t d = 0;
    if(r < 18) {
      o = OP_TAG;
      d = rva();
    }
    else if(r < 36) {
      o = OP_PTE;
      d = rpte();
    }
    else if(r < 37) {
      o = OP_IA;
    }
    else if(r < 39) {
      o = OP_IAP;
    }
    else if(r < 45) {
      o = OP_IS;
      d = rva();
    }
    t->op_valid = (o >= 0);
    t->op = o < 0 ? 0 : o;
    t->op_data = d;
    t->eval();

    int mi = m.lookup(va, asn);
    bool bad = (t->hit != (mi >= 0));
    if(mi >= 0) {
      const ent_t &x = m.e[mi];
      hits++;
      bad |= t->pa != m.pa(mi, va);
      bad |= t->hit_asm != x.asm_;
      bad |= uint32_t((t->ure << 3) | (t->sre << 2) | (t->ere << 1) | t->kre) != x.re;
      bad |= uint32_t((t->uwe << 3) | (t->swe << 2) | (t->ewe << 1) | t->kwe) != x.we;
      bad |= uint32_t((t->fo_w << 1) | t->fo_r) != x.fo;
    }
    if(bad) {
      errs++;
      fprintf(stderr, "MISMATCH iter %ld va %lx asn %u : rtl hit %d pa %lx ; model idx %d pa %lx\n",
	      i, va, asn, t->hit, (uint64_t)t->pa, mi, mi >= 0 ? m.pa(mi, va) : 0);
    }
    if(o >= 0) {
      commits += (o == OP_PTE);
      m.op(o, d, asn);
    }
    tick();
  }
  printf("%s : %ld iters, %ld lookup hits, %ld fills, %ld mismatches -> %s\n",
	 m.iside ? "ITB" : "DTB", iters, hits, commits, errs, errs ? "FAIL" : "PASS");
  delete t;
  return errs ? 1 : 0;
}
