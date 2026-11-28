#ifndef __EV6_ICACHE_HH__
#define __EV6_ICACHE_HH__

#include <cstdint>

/* 21264 Icache, ISS side (21264/EV67 HRM 2.1.5.1, 5.2.17-5.2.18).
 * 64KB, 2-way, 64-byte blocks, virtually indexed and tagged : tag
 * VA[47:15], 8-bit ASN, ASM, a PAL bit (physical, palmode fetch) and
 * the four KESU access-check bits, so the ITB is consulted only on a
 * miss.  NOT coherent with D-stream writes (HRM 4.x : software keeps it
 * coherent with CALL_PAL IMB, i.e. PAL's IC_FLUSH) - firmware depends on
 * that (the SRM decompressor overwrites its own copy loop).
 * replacement : the HRM only says "set-predict"; LRU is our choice. */
struct ev6_icache_t {
  static const int SETS = 512;
  struct line_t {
    bool valid;
    bool pal;
    bool asm_;
    uint8_t asn;
    uint8_t kesu;   /* bit0 K, 1 E, 2 S, 3 U */
    uint64_t tag;   /* VA[47:15] */
    uint32_t data[16];
  };
  line_t l[SETS][2];
  uint8_t lru[SETS];   /* way to replace next */

  static int set_of(uint64_t va) {
    return (va >> 6) & (SETS - 1);
  }
  static uint64_t tag_of(uint64_t va) {
    return (va >> 15) & 0x1ffffffffUL;
  }
  /* way index on a tag hit, else -1.  the ASN / ASM / PAL qualifiers
   * are part of the match; the access check is the caller's */
  int probe(uint64_t va, bool pal, uint32_t asn) const {
    int st = set_of(va);
    for(int w = 0; w < 2; w++) {
      const line_t &x = l[st][w];
      if(x.valid && (x.pal == pal) && (x.tag == tag_of(va)) && (pal || x.asm_ || (x.asn == asn))) {
	return w;
      }
    }
    return -1;
  }
  void touch(int st, int w) {
    lru[st] = w ^ 1;
  }
  line_t &victim(uint64_t va) {
    int st = set_of(va);
    int w = lru[st];
    touch(st, w);
    return l[st][w];
  }
  void flush() {
    for(int st = 0; st < SETS; st++) {
      l[st][0].valid = false;
      l[st][1].valid = false;
    }
  }
  /* IC_FLUSH_ASM : blocks with ASM clear */
  void flush_asm0() {
    for(int st = 0; st < SETS; st++) {
      for(int w = 0; w < 2; w++) {
	if(!l[st][w].asm_) {
	  l[st][w].valid = false;
	}
      }
    }
  }
};

#endif
