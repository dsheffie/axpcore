/* ev5_tb unit test : random IPR ops + lookups, lockstep against a C++ model written from the
 * 21164 HRM (section 5.1.1-5.1.7, 5.2.1-5.2.13).  Built once per side :
 *   ITB : verilator -GISIDE=1 -GN=48      DTB : verilator -GISIDE=0 -GN=64
 * usage : tb_ev5_itb|tb_ev5_dtb [iters] [seed]
 * build (from a dir WITHOUT axpcore's LTO verilated.o on make's VPATH, i.e. copy rtl/ev5_tb.sv and this file out):
 *   verilator --cc --exe --build -Wall -Wno-DECLFILENAME -Wno-UNUSED -GISIDE=1 -GN=48 -CFLAGS -DTB_ISIDE \
 *     --Mdir obj_itb -o tb_ev5_itb ev5_tb.sv tb_ev5_tb.cc -CFLAGS -O2 -MAKEFLAGS "CXX=g++ LINK=g++"
 *   (DTB : -GISIDE=0 -GN=64, no -DTB_ISIDE)
 * mutation-checked 11-28 : IS ignoring ASN, GH PA bits, IA not resetting NLU, IAP no-op, ITB GHD bit all FAIL.
 */
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <random>
#include "Vev5_tb.h"
#include "verilated.h"

enum { OP_TAG = 0, OP_PTE, OP_IA, OP_IAP, OP_IS, OP_RD };

struct ent_t {
  bool valid = false;
  uint32_t tag = 0;    /* VA<42:13> */
  uint32_t asn = 0;
  bool asm_ = false;
  uint32_t gh = 0;
  uint32_t pfn = 0;    /* PA<39:13> */
  uint32_t re = 0, we = 0, fo = 0;
};

struct model_t {
  bool iside;
  int n;
  ent_t e[64];
  int nlu = 0;
  uint32_t tag_latch = 0;
  uint64_t pte_hold = 0, pte_temp = 0;

  static bool tag_eq(uint32_t a, uint32_t b, uint32_t gh) {
    uint32_t m = 0x3fffffffu & ~((1u << (3*gh)) - 1);
    return ((a ^ b) & m) == 0;
  }
  int lookup(uint64_t va, uint32_t asn) const {
    for(int i = 0; i < n; i++) {
      if(e[i].valid && (e[i].asm_ || e[i].asn == asn) && tag_eq(e[i].tag, (va >> 13) & 0x3fffffff, e[i].gh)) {
	return i;
      }
    }
    return -1;
  }
  uint64_t pa(int i, uint64_t va) const {
    uint32_t lo = (1u << (3*e[i].gh)) - 1;
    uint64_t pfn = (e[i].pfn & ~lo) | ((va >> 13) & lo);
    return (pfn << 13) | (va & 0x1fff);
  }
  void commit(uint32_t tag, uint64_t pte, uint32_t asn) {
    ent_t &x = e[nlu];
    x.valid = true;
    x.tag = tag;
    x.asn = asn;
    x.asm_ = (pte >> 4) & 1;
    x.gh = (pte >> 5) & 3;
    x.pfn = (pte >> 32) & 0x7ffffff;
    x.re = (pte >> 8) & 0xf;
    x.we = iside ? 0 : (pte >> 12) & 0xf;
    x.fo = iside ? 0 : (pte >> 1) & 3;
    nlu = (nlu + 1) % n;
  }
  void op(int o, uint64_t d, uint32_t asn) {
    switch(o)
      {
      case OP_TAG:
	tag_latch = (d >> 13) & 0x3fffffff;
	if(!iside) {
	  commit(tag_latch, pte_hold, asn);
	}
	break;
      case OP_PTE:
	pte_hold = d;
	if(iside) {
	  commit(tag_latch, d, asn);
	}
	break;
      case OP_IA:
	for(int i = 0; i < n; i++) {
	  e[i].valid = false;
	}
	nlu = 0;
	break;
      case OP_IAP:
	for(int i = 0; i < n; i++) {
	  if(!e[i].asm_) {
	    e[i].valid = false;
	  }
	}
	break;
      case OP_IS:
	for(int i = 0; i < n; i++) {
	  if(e[i].valid && (e[i].asm_ || e[i].asn == asn) && tag_eq(e[i].tag, (d >> 13) & 0x3fffffff, e[i].gh)) {
	    e[i].valid = false;
	  }
	}
	break;
      case OP_RD: {
	const ent_t &x = e[nlu];
	if(iside) {
	  uint64_t ghd = (x.gh == 3 ? 4 : 0) | (x.gh >= 2 ? 2 : 0) | (x.gh != 0 ? 1 : 0);
	  pte_temp = (uint64_t(x.pfn) << 32) | (ghd << 29) | (uint64_t(x.re) << 18) | (uint64_t(x.asm_) << 13);
	}
	else {
	  pte_temp = (uint64_t(x.pfn & 0x3ffffff) << 13) | (x.we << 6) | (x.re << 2) | x.fo;
	}
	nlu = (nlu + 1) % n;
	break;
      }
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
  Vev5_tb *t = new Vev5_tb;
  model_t m;
#ifdef TB_ISIDE
  m.iside = true;
  m.n = 48;
#else
  m.iside = false;
  m.n = 64;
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

  /* small VA / ASN pools so hits, GH overlaps and duplicate mappings happen often */
  auto rva = [&]() -> uint64_t {
    uint64_t v = (rng() % 16) << 13;
    v |= (rng() % 2) << 22;
    v |= (rng() & 1) ? (uint64_t(rng() % 8) << 40) : 0;
    v |= rng() & 0x3fffff & ((rng() & 1) ? 0x3fffff : 0x1fff);
    return v & ((1UL << 43) - 1);
  };
  long hits = 0, errs = 0, commits = 0;
  for(long i = 0; i < iters && errs < 10; i++) {
    uint32_t asn = rng() % 2;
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
      d = (uint64_t(rng() & 0x7ffffff) << 32) | (rng() & 0xff76);
      d &= (rng() % 4 == 0) ? ~0UL : ~0x60UL;   /* GH != 0 on a quarter of fills */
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
    else if(r < 48) {
      o = OP_RD;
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
      bad |= ((t->ure << 3) | (t->sre << 2) | (t->ere << 1) | t->kre) != x.re;
      bad |= ((t->uwe << 3) | (t->swe << 2) | (t->ewe << 1) | t->kwe) != x.we;
      bad |= ((t->fo_w << 1) | t->fo_r) != x.fo;
    }
    bad |= t->pte_temp != m.pte_temp;
    if(bad) {
      errs++;
      fprintf(stderr, "MISMATCH iter %ld va %lx asn %u : rtl hit %d pa %lx temp %lx ; model idx %d pa %lx temp %lx\n",
	      i, va, asn, t->hit, (uint64_t)t->pa, (uint64_t)t->pte_temp, mi, mi >= 0 ? m.pa(mi, va) : 0, m.pte_temp);
    }
    if(o >= 0) {
      commits += (m.iside ? o == OP_PTE : o == OP_TAG);
      m.op(o, d, asn);
    }
    tick();
  }
  printf("%s : %ld iters, %ld lookup hits, %ld fills, %ld mismatches -> %s\n",
	 m.iside ? "ITB" : "DTB", iters, hits, commits, errs, errs ? "FAIL" : "PASS");
  delete t;
  return errs ? 1 : 0;
}
