#ifndef __EV6_TB_HH__
#define __EV6_TB_HH__

#include <cstdint>

/* 21264 ITB / DTB array, ISS side.  same contract as ev6_tlb.sv and the
 * lockstep model in tb_ev6_tlb.cc (21264/EV67 HRM 5.2.1-5.2.5,
 * 5.3.1-5.3.6) : N_HW entries, round-robin allocation, 8-bit ASN, ASM,
 * GH honoured (8K * 8^GH), tag VA[47:13], PFN PA[43:13].  the tag is
 * latched outside the array (ITB_TAG / DTB_TAGn) and the PTE write
 * commits the entry.  lowest matching index wins. */
struct ev6_tbe_t {
  bool valid;
  bool asm_;
  uint8_t asn;
  uint8_t gh;
  uint8_t re;  /* read enables  : bit0 K, 1 E, 2 S, 3 U */
  uint8_t we;  /* write enables : same order (DTB only) */
  uint8_t fo;  /* bit0 FOR, bit1 FOW (DTB only) */
  uint64_t tag; /* VA[47:13] */
  uint64_t pfn; /* PA[43:13] */
};

struct ev6_tb_t {
  static const int N_HW = 32;     /* machine.vh EV6_TB_ENTRIES (the 21264 has 128) */
  static const int N_MAX = 1024;  /* ES40-Emu's software TB (lockstep compat) */
  ev6_tbe_t e[N_MAX];
  int rr;
  int N = N_HW;   /* alpha_state_t is memset : boot_srm sets it again */
  /* lockstep compat with ES40-Emu : a fill that matches an existing entry
   * overwrites it instead of taking the round-robin slot */
  bool replace_match = false;

  static uint64_t vpn(uint64_t va) {
    return (va >> 13) & 0x7ffffffffUL;
  }
  static uint64_t gh_lo(uint32_t gh) {
    return (1UL << (3*gh)) - 1;
  }
  bool match(const ev6_tbe_t &x, uint64_t va, uint32_t asn) const {
    return x.valid && (x.asm_ || (x.asn == asn)) && (((x.tag ^ vpn(va)) & ~gh_lo(x.gh)) == 0);
  }
  mutable int last = 0;
  int lookup(uint64_t va, uint32_t asn) const {
    /* compat mode : ES40-Emu tries its last hit first; the 21264 mode keeps
     * the exact lowest-index-wins scan of ev6_tlb.sv */
    if(replace_match && match(e[last], va, asn)) {
      return last;
    }
    for(int i = 0; i < N; i++) {
      if(match(e[i], va, asn)) {
	last = i;
	return i;
      }
    }
    return -1;
  }
  uint64_t pa(int i, uint64_t va) const {
    uint64_t lo = gh_lo(e[i].gh);
    uint64_t pfn = (e[i].pfn & ~lo) | ((va >> 13) & lo);
    return (pfn << 13) | (va & 0x1fff);
  }
  /* PTE write : ITB_PTE carries PFN in [43:13], DTB_PTE in [62:32];
   * the protection / GH / ASM fields share one layout */
  void fill(uint64_t tag_va, uint64_t pte, uint32_t asn, bool iside) {
    int slot = replace_match ? lookup(tag_va, asn) : -1;
    if(slot < 0) {
      slot = rr;
      rr = (rr + 1) % N;
    }
    ev6_tbe_t &x = e[slot];
    x.valid = true;
    x.tag = vpn(tag_va);
    x.asn = asn;
    x.asm_ = (pte >> 4) & 1;
    x.gh = (pte >> 5) & 3;
    x.pfn = iside ? (pte >> 13) & 0x7fffffff : (pte >> 32) & 0x7fffffff;
    x.re = (pte >> 8) & 0xf;
    x.we = iside ? 0 : (pte >> 12) & 0xf;
    x.fo = iside ? 0 : (pte >> 1) & 3;
  }
  /* ITB_IA leaves the round-robin pointer alone; DTB_IA resets it */
  void ia(bool reset_ptr) {
    for(int i = 0; i < N; i++) {
      e[i].valid = false;
    }
    if(reset_ptr) {
      rr = 0;
    }
  }
  void iap() {
    for(int i = 0; i < N; i++) {
      if(!e[i].asm_) {
	e[i].valid = false;
      }
    }
  }
  void is(uint64_t va, uint32_t asn) {
    for(int i = 0; i < N; i++) {
      if(match(e[i], va, asn)) {
	e[i].valid = false;
      }
    }
  }
};

#endif
