/* alpha_iss --fast : the board-mode (ES40) run loop built on Bedichek,
 * "Some Efficient Architecture Simulation Techniques" (USENIX 1990).
 * alpha_interp.cc (execAlpha / exec_body) stays the reference; this file
 * only runs the common integer / memory / branch instructions itself and
 * hands everything else - PAL hw_*, CALL_PAL, FP, ll/sc, rpcc, I/O,
 * anything that might trap - to execAlpha, one instruction at a time.
 * guest time is icnt, so the result must be IDENTICAL to runAlpha
 * (alpha_iss --state-hash-every checks that).
 *
 * 1. decode once, execute many (paper section 5).  the ISS models the
 *    21264 Icache (ev6_icache.hh) and it is NOT coherent with stores :
 *    a fetch that hits returns the line's copy, stale or not, and the
 *    ITB is only consulted on a miss.  so the decoded instructions are
 *    keyed by ICACHE LINE (set, way), not by physical page : each line
 *    has 16 decoded slots + a 17th "line end" pseudo-op (the paper's
 *    requalify slot), and the raw words they were decoded from.  slots
 *    start as the "decode" pseudo-op and decode lazily.  entering a line
 *    (sequential fall-off, a branch out of the line, after any slow
 *    instruction) probes the Icache exactly as ev6_fetch would (tag /
 *    ASN / PAL / KESU, LRU touch); a probe that misses or faults goes to
 *    execAlpha, which fills the line or traps.  if the line's data is
 *    not what the slots were decoded from (refilled, IC_FLUSH + refetch)
 *    the slots go back to "decode".  stores, DMA, IMB need no
 *    invalidation hook : they reach the decoded slots exactly when they
 *    reach the modelled Icache, i.e. on a refill.
 *
 * 2. software TLB (paper figure 5) : direct-mapped, VA page -> host
 *    pointer into s->mem, one table for loads and one for stores per
 *    mode (IER_CM<4:3>), so the read / write permission and fault-on
 *    bits are settled at refill (ev6_dxlate_probe, side-effect free).
 *    RAM pages only : I/O space and every fault go to execAlpha.  the
 *    DTB is architecturally visible (32 entries, round robin : a miss
 *    runs PAL), so a soft entry may live only while the DTB entry behind
 *    it does : hw_mtpr to a DTB array IPR (PTE, IS, IA, IAP), DTB_ASN0,
 *    M_CTL (superpages) or VA_CTL flushes all of it - O(1), an epoch in
 *    the tag; an IER_CM write just selects that mode's tables.  nothing
 *    else changes D-stream translation (PAL entry, hw_ret, CALL_PAL
 *    don't; hw_mtpr is always an execAlpha instruction here).
 *
 * 3. event horizon : runAlpha calls the board hook (board_tick : the
 *    interval timer, VGA snapshots, the 53C810's timers and SCRIPTS
 *    steps) and tests ISUM at EVERY boundary.  between board events
 *    board_tick is a no-op, and ISUM can only change through the board
 *    hook, an I/O access or an IPR / palmode write - all of which go
 *    through execAlpha here (or hw_ret, which flags it).  so the hook
 *    runs only when icnt reaches es40_board_t::next_event_ns (every
 *    boundary while SCRIPTS really step; a parked SCRIPTS processor is
 *    sym810_t::step_is_noop), and the horizon is recomputed + ISUM tested
 *    only after the hook, an execAlpha instruction, hw_ret or an
 *    interrupt.  the hook runs exactly as often per boundary as in
 *    runAlpha (a SCRIPTS step is not idempotent : after an interrupt or
 *    fetch fault, which do not retire, runAlpha hooks the boundary
 *    again, and so does this loop if an event is still due). */
#include "fast_iss.hh"
#include "alpha_interp.hh"
#include "es40_board.hh"
#include <cstdio>
#include <cstdlib>
#include <cstring>

static const bool g_fast_stats = getenv("FAST_STATS") != nullptr;
static const uint64_t PA_MASK = (1UL << 44) - 1;   /* EV6_PA_MASK */

/* ---- state hash (both run loops) ---- */
static inline uint64_t hmix(uint64_t h, uint64_t v) {
  h ^= v;
  h *= 0x100000001b3UL;
  return h ^ (h >> 29);
}

uint64_t alpha_state_hash(const alpha_state_t *s) {
  uint64_t h = 0xcbf29ce484222325UL;
  h = hmix(h, s->pc);
  h = hmix(h, s->palmode);
  for(int i = 0; i < 32; i++) {
    h = hmix(h, s->gpr[i]);
    h = hmix(h, s->fpr[i]);
  }
  for(int i = 0; i < 8; i++) {
    h = hmix(h, s->shadow[i]);
  }
  for(int i = 0; i < 256; i++) {
    h = hmix(h, s->ipr[i]);
  }
  h = hmix(h, s->fpcr);
  h = hmix(h, s->lock_valid);
  h = hmix(h, s->lock_addr);
  h = hmix(h, s->intr_flag);
  h = hmix(h, s->eir);
  return h;
}

void alpha_state_hash_print(const alpha_state_t *s) {
  fprintf(stderr, "statehash icnt %lu pc %lx hash %016lx\n", s->icnt, s->pc, alpha_state_hash(s));
}

uint64_t alpha_ram_hash(const alpha_state_t *s) {
  uint64_t h = 0xcbf29ce484222325UL;
  const uint64_t *p = reinterpret_cast<const uint64_t*>(s->mem);
  for(uint64_t i = 0; i < (s->ram_size >> 3); i++) {
    h = hmix(h, p[i]);
  }
  return h;
}

/* ---- software TLB ---- */
struct stlb_e {
  uint64_t tag;     /* VA[63:13] | epoch << 51 */
  uint8_t *host;    /* the 8KB page in s->mem */
};
static const uint32_t STLB_SZ = 512;
/* [mode][0 loads, 1 stores] : the paper's per-mode sections, so the PAL's
 * IER_CM writes on every kernel / user crossing only retarget g_stlb_cm */
static stlb_e g_stlb[4][2][STLB_SZ];
static stlb_e (*g_stlb_cm)[STLB_SZ] = g_stlb[0];
static uint64_t g_stlb_epoch = 1;   /* 13 bits; tag 0 (epoch 0) never matches */
static uint64_t g_n_stlb_refill = 0, g_n_stlb_flush = 0;

static inline uint64_t stlb_tag(uint64_t va) {
  return (va >> 13) | (g_stlb_epoch << 51);
}

static void stlb_flush() {
  ++g_n_stlb_flush;
  if(++g_stlb_epoch == (1UL << 13)) {
    memset(g_stlb, 0, sizeof(g_stlb));
    g_stlb_epoch = 1;
  }
}

/* outlined : the probe walks the DTB (paper : "calls a function to try
 * the operation") */
static __attribute__((noinline)) uint8_t *stlb_refill(alpha_state_t *s, uint64_t va, int w) {
  uint64_t pa;
  if(!ev6_dxlate_probe(s, va, w != 0, &pa)) {
    return nullptr;
  }
  uint64_t pg = pa & PA_MASK & ~8191UL;
  if(pg + 8192 > s->ram_size) {
    return nullptr;
  }
  ++g_n_stlb_refill;
  stlb_e &e = g_stlb_cm[w][(va >> 13) & (STLB_SZ - 1)];
  e.tag = stlb_tag(va);
  e.host = s->mem + pg;
  return e.host + (va & 8191);
}

/* host address of an aligned access, or null : run it through execAlpha */
static inline uint8_t *stlb_host(alpha_state_t *s, uint64_t va, int w) {
  const stlb_e &e = g_stlb_cm[w][(va >> 13) & (STLB_SZ - 1)];
  if(__builtin_expect(e.tag == stlb_tag(va), 1)) {
    return e.host + (va & 8191);
  }
  return stlb_refill(s, va, w);
}

/* ---- decoded instructions ---- */
enum : uint8_t {
  F_DECODE = 0, F_LINE_END, F_SLOW, F_NOP,
  F_LDA, F_LDAH,
  F_LDBU, F_LDWU, F_LDL, F_LDQ, F_LDQ_U,
  F_STB, F_STW, F_STL, F_STQ, F_STQ_U,
  /* INTA */
  F_ADDL, F_S4ADDL, F_S8ADDL, F_SUBL, F_S4SUBL, F_S8SUBL,
  F_ADDQ, F_S4ADDQ, F_S8ADDQ, F_SUBQ, F_S4SUBQ, F_S8SUBQ,
  F_CMPEQ, F_CMPLT, F_CMPLE, F_CMPULT, F_CMPULE, F_CMPBGE,
  /* INTL */
  F_AND, F_BIC, F_BIS, F_ORNOT, F_XOR, F_EQV,
  F_CMOVLBS, F_CMOVLBC, F_CMOVEQ, F_CMOVNE, F_CMOVLT, F_CMOVGE, F_CMOVLE, F_CMOVGT,
  /* INTS : m = the byte-select of the B/W/L/Q form */
  F_MSKL, F_EXTL, F_INSL, F_MSKH, F_EXTH, F_INSH, F_ZAP, F_ZAPNOT, F_SRL, F_SLL, F_SRA,
  /* INTM, 0x1c */
  F_MULL, F_MULQ, F_UMULH, F_SEXTB, F_SEXTW, F_CTPOP, F_CTLZ, F_CTTZ,
  /* MISC, load-locked / store-conditional */
  F_RPCC, F_RC, F_RS, F_LDL_L, F_LDQ_L, F_STL_C, F_STQ_C,
  /* PAL : CALL_PAL, hw_ret, physical hw_ld / hw_st to RAM */
  F_CALL_PAL, F_HW_RET, F_HW_LD, F_HW_ST,
  /* control */
  F_BR, F_JMP, F_BEQ, F_BNE, F_BLT, F_BLE, F_BGT, F_BGE, F_BLBC, F_BLBS,
  F_NUM_OPS
};

struct dinsn_t {
  int64_t imm;   /* literal / displacement / branch byte offset */
  uint8_t op;
  uint8_t ra, rb, rc;
  uint8_t idx;   /* slot in the line : pc = line va + idx * 4 */
  uint8_t lit;   /* operand B is imm */
  uint8_t m;     /* INTS byte-select; hw_ld / hw_st : bit0 locked, bit3 quad */
};
static_assert(sizeof(dinsn_t) == 16, "dinsn_t is 16 bytes");

struct dline_t {
  uint32_t src[16];    /* the Icache words the slots were decoded from */
  dinsn_t slot[17];    /* [16] = F_LINE_END */
};
static dline_t g_dl[ev6_icache_t::SETS][2];
static uint64_t g_bm[256];   /* byte_mask(), tabled */

static void fast_init() {
  for(int st = 0; st < ev6_icache_t::SETS; st++) {
    for(int w = 0; w < 2; w++) {
      dline_t &L = g_dl[st][w];
      for(int i = 0; i < 17; i++) {
	L.slot[i].op = (i == 16) ? F_LINE_END : F_DECODE;
	L.slot[i].idx = i;
      }
    }
  }
  for(int i = 0; i < 256; i++) {
    g_bm[i] = byte_mask(i);
  }
}

/* operate format : the INTA / INTL / INTS / INTM / 0x1c functions this
 * engine runs.  0 = leave it to execAlpha (/V forms trap; amask, implver,
 * the FIX / MVI functions are rare) */
static uint8_t op_func(uint32_t opcode, uint32_t func, uint8_t *m) {
  switch(opcode)
    {
    case 0x10:
      switch(func)
	{
	case 0x00: return F_ADDL;
	case 0x02: return F_S4ADDL;
	case 0x09: return F_SUBL;
	case 0x0b: return F_S4SUBL;
	case 0x0f: return F_CMPBGE;
	case 0x12: return F_S8ADDL;
	case 0x1b: return F_S8SUBL;
	case 0x1d: return F_CMPULT;
	case 0x20: return F_ADDQ;
	case 0x22: return F_S4ADDQ;
	case 0x29: return F_SUBQ;
	case 0x2b: return F_S4SUBQ;
	case 0x2d: return F_CMPEQ;
	case 0x32: return F_S8ADDQ;
	case 0x3b: return F_S8SUBQ;
	case 0x3d: return F_CMPULE;
	case 0x4d: return F_CMPLT;
	case 0x6d: return F_CMPLE;
	default: return 0;
	}
    case 0x11:
      switch(func)
	{
	case 0x00: return F_AND;
	case 0x08: return F_BIC;
	case 0x14: return F_CMOVLBS;
	case 0x16: return F_CMOVLBC;
	case 0x20: return F_BIS;
	case 0x24: return F_CMOVEQ;
	case 0x26: return F_CMOVNE;
	case 0x28: return F_ORNOT;
	case 0x40: return F_XOR;
	case 0x44: return F_CMOVLT;
	case 0x46: return F_CMOVGE;
	case 0x48: return F_EQV;
	case 0x64: return F_CMOVLE;
	case 0x66: return F_CMOVGT;
	default: return 0;
	}
    case 0x12: {
      /* the byte-manipulation group : func<5:4> is the width (B W L Q)
       * for the msk / ext / ins forms */
      static const uint8_t k_w[4] = {0x01, 0x03, 0x0f, 0xff};
      *m = k_w[(func >> 4) & 3];
      switch(func)
	{
	case 0x02: case 0x12: case 0x22: case 0x32: return F_MSKL;
	case 0x06: case 0x16: case 0x26: case 0x36: return F_EXTL;
	case 0x0b: case 0x1b: case 0x2b: case 0x3b: return F_INSL;
	case 0x52: case 0x62: case 0x72: return F_MSKH;
	case 0x57: case 0x67: case 0x77: return F_INSH;
	case 0x5a: case 0x6a: case 0x7a: return F_EXTH;
	case 0x30: return F_ZAP;
	case 0x31: return F_ZAPNOT;
	case 0x34: return F_SRL;
	case 0x39: return F_SLL;
	case 0x3c: return F_SRA;
	default: return 0;
	}
    }
    case 0x13:
      switch(func)
	{
	case 0x00: return F_MULL;
	case 0x20: return F_MULQ;
	case 0x30: return F_UMULH;
	default: return 0;
	}
    case 0x1c:
      switch(func)
	{
	case 0x00: return F_SEXTB;
	case 0x01: return F_SEXTW;
	case 0x30: return F_CTPOP;
	case 0x32: return F_CTLZ;
	case 0x33: return F_CTTZ;
	default: return 0;
	}
    default:
      return 0;
    }
}

/* raw -> decoded slot (idx is kept).  anything not listed is F_SLOW */
static void decode(dinsn_t *d, uint32_t raw) {
  alpha_t m;
  m.raw = raw;
  uint32_t opcode = raw >> 26;
  d->op = F_SLOW;
  d->ra = m.o.ra;
  d->rb = m.o.rb;
  d->rc = m.o.rc;
  d->lit = 0;
  d->m = 0;
  d->imm = sext16(m.m.disp);
  switch(opcode)
    {
    case 0x08: /* lda */
      d->op = (d->ra == 31) ? F_NOP : F_LDA;
      break;
    case 0x09: /* ldah */
      d->imm = sext16(m.m.disp) << 16;
      d->op = (d->ra == 31) ? F_NOP : F_LDAH;
      break;
    /* loads to R31 are prefetches (translate, may fault) : execAlpha,
     * except ldq_u R31 = UNOP, no access */
    case 0x0a:
      d->op = (d->ra == 31) ? F_SLOW : F_LDBU;
      break;
    case 0x0b:
      d->op = (d->ra == 31) ? F_NOP : F_LDQ_U;
      break;
    case 0x0c:
      d->op = (d->ra == 31) ? F_SLOW : F_LDWU;
      break;
    case 0x28:
      d->op = (d->ra == 31) ? F_SLOW : F_LDL;
      break;
    case 0x29:
      d->op = (d->ra == 31) ? F_SLOW : F_LDQ;
      break;
    case 0x0d: d->op = F_STW; break;
    case 0x0e: d->op = F_STB; break;
    case 0x0f: d->op = F_STQ_U; break;
    case 0x2c: d->op = F_STL; break;
    case 0x2d: d->op = F_STQ; break;
    /* ldx_l to R31 is not a prefetch, but rare : execAlpha */
    case 0x2a: d->op = (d->ra == 31) ? F_SLOW : F_LDL_L; break;
    case 0x2b: d->op = (d->ra == 31) ? F_SLOW : F_LDQ_L; break;
    case 0x2e: d->op = F_STL_C; break;
    case 0x2f: d->op = F_STQ_C; break;
    case 0x10:
    case 0x11:
    case 0x12:
    case 0x13:
    case 0x1c: {
      uint8_t bsel = 0;
      uint8_t f = op_func(opcode, m.o.func, &bsel);
      if(f == 0) {
	break;
      }
      d->m = bsel;
      d->lit = m.o.is_lit;
      d->imm = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : 0;
      /* none of these trap : a result to R31 is a no-op */
      d->op = (d->rc == 31) ? F_NOP : f;
      break;
    }
    case 0x18: /* MISC : the barriers and hints are no-ops */
      switch(m.m.disp)
	{
	case 0x0000: case 0x0400: case 0x4000: case 0x4400:
	case 0x8000: case 0xa000: case 0xe800: case 0xf800:
	  d->op = F_NOP;
	  break;
	case 0xc000: /* rpcc : firmware delay loops spin on it */
	  d->op = F_RPCC;
	  break;
	case 0xe000:
	  d->op = F_RC;
	  break;
	case 0xf000:
	  d->op = F_RS;
	  break;
	default:
	  break;
	}
      break;
    case 0x1a:
      d->op = F_JMP;
      break;
    case 0x00: /* CALL_PAL : 0xb0 is the substrate's own escape */
      d->imm = m.p.func;
      d->op = (m.p.func == 0xb0) ? F_SLOW : F_CALL_PAL;
      break;
    case 0x1e:
      d->op = F_HW_RET;
      break;
    case 0x1b:   /* hw_ld types 000 phys, 001 phys locked */
    case 0x1f: { /* hw_st type 000 phys */
      uint32_t type = (raw >> 13) & 7;
      d->imm = (static_cast<int64_t>(raw & 0xfff) << 52) >> 52;
      d->m = (type & 1) | (((raw >> 12) & 1) << 3);
      if((type == 0) || ((type == 1) && (opcode == 0x1b))) {
	d->op = (opcode == 0x1b) ? F_HW_LD : F_HW_ST;
      }
      break;
    }
    case 0x30: /* br */
    case 0x34: /* bsr */
      d->imm = sext21(m.b.disp) << 2;
      d->op = F_BR;
      break;
    case 0x38: case 0x39: case 0x3a: case 0x3b:
    case 0x3c: case 0x3d: case 0x3e: case 0x3f: {
      static const uint8_t k_b[8] = {F_BLBC, F_BEQ, F_BLT, F_BLE, F_BLBS, F_BNE, F_BGE, F_BGT};
      d->imm = sext21(m.b.disp) << 2;
      d->op = k_b[opcode - 0x38];
      break;
    }
    default:
      break;
    }
}

/* enter the line holding pc, as ev6_fetch's hit path does (probe, KESU
 * check, LRU touch); null when ev6_fetch would miss or fault - execAlpha
 * then fills the line / traps */
static uint64_t g_n_requal = 0, g_n_redecode = 0;
static dinsn_t *requalify(alpha_state_t *s, uint64_t pc, dline_t **Lp) {
  ++g_n_requal;
  ev6_icache_t &ic = s->icache;
  bool pal = s->palmode;
  int w = ic.probe(pc, pal, (s->ipr[EV6_PCTX] >> 39) & 0xff);
  if(w < 0) {
    return nullptr;
  }
  int st = ev6_icache_t::set_of(pc);
  const ev6_icache_t::line_t &x = ic.l[st][w];
  if(!pal && (((x.kesu >> ((s->ipr[EV6_IER_CM] & EV6_CM_MASK) >> 3)) & 1) == 0)) {
    return nullptr;
  }
  ic.touch(st, w);
  dline_t *L = &g_dl[st][w];
  if(memcmp(L->src, x.data, sizeof(L->src)) != 0) {
    ++g_n_redecode;
    memcpy(L->src, x.data, sizeof(L->src));
    for(int i = 0; i < 16; i++) {
      L->slot[i].op = F_DECODE;
    }
  }
  *Lp = L;
  return &L->slot[(pc >> 2) & 15];
}

/* hw_mtpr of an IPR that ev6_dxlate_probe reads (see ipr_write), other
 * than IER_CM (the mode : a table per mode) : DTB_ASN0, M_CTL
 * (superpages), VA_CTL (VA_48), and the DTB copy lookups use - PTE0 /
 * IS0, PTE1 / IS1 when --es40-tb unifies the copies, IA, IAP */
static bool mtpr_moves_dxlate(uint32_t idx) {
  if(((idx & 0xc0) == 0x40) || ((idx & 0xfc) == 0x08)) {
    return false;   /* PCTX, IER_CM */
  }
  switch(idx)
    {
    case EV6_DTB_PTE0: case EV6_DTB_IS0: case EV6_DTB_ASN0: case EV6_M_CTL:
    case EV6_DTB_PTE1: case EV6_DTB_IAP: case EV6_DTB_IA: case EV6_DTB_IS1: case EV6_VA_CTL:
      return true;
    default:
      return false;
    }
}

/* one instruction through the reference interpreter.  s->pre_hook is
 * null here : the caller has run the board hook for this boundary */
static uint64_t g_n_slow = 0;
static uint64_t g_slow_op[2][64];   /* [Icache miss / fetch fault][opcode] */
static void slow_step(alpha_state_t *s, int why) {
  uint64_t ic0 = s->icnt;
  execAlpha(s);
  if(s->icnt != ic0) {
    ++g_n_slow;
    uint32_t op = s->cur_ins >> 26;
    if(g_fast_stats) {
      g_slow_op[why][op]++;
    }
    if((op == 0x1d) && mtpr_moves_dxlate((s->cur_ins >> 8) & 0xff)) {
      stlb_flush();
    }
    g_stlb_cm = g_stlb[(s->ipr[EV6_IER_CM] & EV6_CM_MASK) >> 3];
  }
}

/* the first boundary >= lo at which the board hook must run (now_ns =
 * 2 * icnt), capped by the run length and the next state-hash print */
static uint64_t event_horizon(const alpha_state_t *s, const es40_board_t *b, uint64_t next_hash, uint64_t lo) {
  uint64_t h = (b->next_event_ns() + 1) / 2;
  if(h < lo) {
    h = lo;
  }
  if(s->maxicnt < h) {
    h = s->maxicnt;
  }
  return (next_hash < h) ? next_hash : h;
}

void fast_run(alpha_state_t *s, es40_board_t *b, uint64_t every) {
  fast_init();
  g_stlb_cm = g_stlb[(s->ipr[EV6_IER_CM] & EV6_CM_MASK) >> 3];
  void (*hook)(alpha_state_t *) = s->pre_hook;
  s->pre_hook = nullptr;
  int64_t *const R = s->gpr;
  uint64_t next_hash = every ? ((s->icnt / every) + 1) * every : ~0UL;
  uint64_t horizon = 0;
  uint64_t n_hook = 0;
  bool check = true;       /* the next boundary recomputes the horizon + tests ISUM */
  dinsn_t *d = nullptr;    /* the next instruction's slot, null = requalify */
  dline_t *L = nullptr;
  uint64_t line_va = 0;

  for(;;) {
    if(s->icnt >= next_hash) {
      alpha_state_hash_print(s);
      next_hash += every;
    }
    if((s->brk != 0) || (s->icnt >= s->maxicnt)) {
      break;
    }
    /* the boundary.  check : something outside the fast path ran - an I/O
     * access may have moved the board's next event, an IPR / palmode
     * change or the board may now let an interrupt in */
    bool irq = false;
    if(check) {
      check = false;
      irq = true;
      horizon = event_horizon(s, b, next_hash, s->icnt);
    }
    if(s->icnt >= horizon) {
      ++n_hook;
      if(hook) {
	hook(s);
      }
      irq = true;
      /* this boundary's hook has run : the next is due at the next
       * boundary at the earliest (every one while SCRIPTS run) */
      horizon = event_horizon(s, b, next_hash, s->icnt + 1);
    }
    if(irq && !s->palmode && (alpha_isum(s) != 0)) {
      /* no retire : runAlpha's next execAlpha hooks this boundary again */
      alpha_force_trap(s, PAL_INTERRUPT);
      check = true;
      d = nullptr;
      continue;
    }
    if(d == nullptr) {
      d = requalify(s, s->pc, &L);
      if(d == nullptr) {
	slow_step(s, 0);
	check = true;
	continue;
      }
      line_va = s->pc & ~63UL;
    }

    uint64_t icnt = s->icnt;
    uint64_t npc;
    {
      /* threaded code (the paper, section 5) : every handler ends in its
       * own horizon test + indirect jump to the next slot's handler */
#define DISPATCH { \
	if(icnt >= horizon) { \
	  goto at_horizon; \
	} \
	c = d; \
	rbv = c->lit ? c->imm : R[c->rb]; \
	goto *k_lbl[c->op]; \
      }
#define NEXT { \
	++d; \
	++icnt; \
	DISPATCH \
      }
      static void *const k_lbl[F_NUM_OPS] = {
	&&l_F_DECODE, &&l_F_LINE_END, &&l_F_SLOW, &&l_F_NOP, &&l_F_LDA, &&l_F_LDAH, &&l_F_LDBU,
	&&l_F_LDWU, &&l_F_LDL, &&l_F_LDQ, &&l_F_LDQ_U, &&l_F_STB, &&l_F_STW, &&l_F_STL,
	&&l_F_STQ, &&l_F_STQ_U, &&l_F_ADDL, &&l_F_S4ADDL, &&l_F_S8ADDL, &&l_F_SUBL,
	&&l_F_S4SUBL, &&l_F_S8SUBL, &&l_F_ADDQ, &&l_F_S4ADDQ, &&l_F_S8ADDQ, &&l_F_SUBQ,
	&&l_F_S4SUBQ, &&l_F_S8SUBQ, &&l_F_CMPEQ, &&l_F_CMPLT, &&l_F_CMPLE, &&l_F_CMPULT,
	&&l_F_CMPULE, &&l_F_CMPBGE, &&l_F_AND, &&l_F_BIC, &&l_F_BIS, &&l_F_ORNOT, &&l_F_XOR,
	&&l_F_EQV, &&l_F_CMOVLBS, &&l_F_CMOVLBC, &&l_F_CMOVEQ, &&l_F_CMOVNE, &&l_F_CMOVLT,
	&&l_F_CMOVGE, &&l_F_CMOVLE, &&l_F_CMOVGT, &&l_F_MSKL, &&l_F_EXTL, &&l_F_INSL,
	&&l_F_MSKH, &&l_F_EXTH, &&l_F_INSH, &&l_F_ZAP, &&l_F_ZAPNOT, &&l_F_SRL, &&l_F_SLL,
	&&l_F_SRA, &&l_F_MULL, &&l_F_MULQ, &&l_F_UMULH, &&l_F_SEXTB, &&l_F_SEXTW, &&l_F_CTPOP,
	&&l_F_CTLZ, &&l_F_CTTZ, &&l_F_RPCC, &&l_F_RC, &&l_F_RS, &&l_F_LDL_L, &&l_F_LDQ_L,
	&&l_F_STL_C, &&l_F_STQ_C, &&l_F_CALL_PAL, &&l_F_HW_RET, &&l_F_HW_LD, &&l_F_HW_ST,
	&&l_F_BR, &&l_F_JMP, &&l_F_BEQ, &&l_F_BNE, &&l_F_BLT, &&l_F_BLE, &&l_F_BGT, &&l_F_BGE,
	&&l_F_BLBC, &&l_F_BLBS
      };
      const dinsn_t *c;
      int64_t rbv;
      DISPATCH
	l_F_DECODE:
	  decode(d, L->src[d->idx]);
	  DISPATCH
	l_F_LINE_END:
	  s->pc = line_va + 64;
	  d = nullptr;
	  goto out;
	l_F_SLOW:
	  goto slow;
	l_F_NOP:
	  NEXT

	l_F_LDA:
	  R[c->ra] = R[c->rb] + c->imm;
	  NEXT
	l_F_LDAH:
	  R[c->ra] = R[c->rb] + c->imm;
	  NEXT

	  /* loads / stores : misaligned, a soft-TLB miss the probe can't
	   * fill (fault, I/O) - all execAlpha, nothing done here yet */
	l_F_LDBU: {
	  uint8_t *h = stlb_host(s, R[c->rb] + c->imm, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = *h;
	  NEXT
	}
	l_F_LDWU: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 1) ? nullptr : stlb_host(s, va, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = *reinterpret_cast<uint16_t*>(h);
	  NEXT
	}
	l_F_LDL: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 3) ? nullptr : stlb_host(s, va, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = sext32(*reinterpret_cast<uint32_t*>(h));
	  NEXT
	}
	l_F_LDQ: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 7) ? nullptr : stlb_host(s, va, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = *reinterpret_cast<int64_t*>(h);
	  NEXT
	}
	l_F_LDQ_U: {
	  uint8_t *h = stlb_host(s, (R[c->rb] + c->imm) & ~7UL, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = *reinterpret_cast<int64_t*>(h);
	  NEXT
	}
	l_F_STB: {
	  uint8_t *h = stlb_host(s, R[c->rb] + c->imm, 1);
	  if(h == nullptr) {
	    goto slow;
	  }
	  *h = R[c->ra];
	  NEXT
	}
	l_F_STW: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 1) ? nullptr : stlb_host(s, va, 1);
	  if(h == nullptr) {
	    goto slow;
	  }
	  *reinterpret_cast<uint16_t*>(h) = R[c->ra];
	  NEXT
	}
	l_F_STL: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 3) ? nullptr : stlb_host(s, va, 1);
	  if(h == nullptr) {
	    goto slow;
	  }
	  *reinterpret_cast<uint32_t*>(h) = R[c->ra];
	  NEXT
	}
	l_F_STQ: {
	  uint64_t va = R[c->rb] + c->imm;
	  uint8_t *h = (va & 7) ? nullptr : stlb_host(s, va, 1);
	  if(h == nullptr) {
	    goto slow;
	  }
	  *reinterpret_cast<int64_t*>(h) = R[c->ra];
	  NEXT
	}
	l_F_STQ_U: {
	  uint8_t *h = stlb_host(s, (R[c->rb] + c->imm) & ~7UL, 1);
	  if(h == nullptr) {
	    goto slow;
	  }
	  *reinterpret_cast<int64_t*>(h) = R[c->ra];
	  NEXT
	}

	  /* INTA : wrapping arithmetic in uint64_t (exec_body's int64_t
	   * forms wrap the same way on the host) */
#define UA static_cast<uint64_t>(R[c->ra])
#define UB static_cast<uint64_t>(rbv)
	l_F_ADDL:   R[c->rc] = sext32(UA + UB); NEXT
	l_F_S4ADDL: R[c->rc] = sext32((UA << 2) + UB); NEXT
	l_F_S8ADDL: R[c->rc] = sext32((UA << 3) + UB); NEXT
	l_F_SUBL:   R[c->rc] = sext32(UA - UB); NEXT
	l_F_S4SUBL: R[c->rc] = sext32((UA << 2) - UB); NEXT
	l_F_S8SUBL: R[c->rc] = sext32((UA << 3) - UB); NEXT
	l_F_ADDQ:   R[c->rc] = UA + UB; NEXT
	l_F_S4ADDQ: R[c->rc] = (UA << 2) + UB; NEXT
	l_F_S8ADDQ: R[c->rc] = (UA << 3) + UB; NEXT
	l_F_SUBQ:   R[c->rc] = UA - UB; NEXT
	l_F_S4SUBQ: R[c->rc] = (UA << 2) - UB; NEXT
	l_F_S8SUBQ: R[c->rc] = (UA << 3) - UB; NEXT
	l_F_CMPEQ:  R[c->rc] = (R[c->ra] == rbv) ? 1 : 0; NEXT
	l_F_CMPLT:  R[c->rc] = (R[c->ra] < rbv) ? 1 : 0; NEXT
	l_F_CMPLE:  R[c->rc] = (R[c->ra] <= rbv) ? 1 : 0; NEXT
	l_F_CMPULT: R[c->rc] = (UA < UB) ? 1 : 0; NEXT
	l_F_CMPULE: R[c->rc] = (UA <= UB) ? 1 : 0; NEXT
	l_F_CMPBGE: {
	  int64_t r = 0;
	  for(int i = 0; i < 8; i++) {
	    if(static_cast<uint8_t>(UA >> (8*i)) >= static_cast<uint8_t>(UB >> (8*i))) {
	      r |= (1L << i);
	    }
	  }
	  R[c->rc] = r;
	  NEXT
	}

	  /* INTL */
	l_F_AND:   R[c->rc] = R[c->ra] & rbv; NEXT
	l_F_BIC:   R[c->rc] = R[c->ra] & ~rbv; NEXT
	l_F_BIS:   R[c->rc] = R[c->ra] | rbv; NEXT
	l_F_ORNOT: R[c->rc] = R[c->ra] | ~rbv; NEXT
	l_F_XOR:   R[c->rc] = R[c->ra] ^ rbv; NEXT
	l_F_EQV:   R[c->rc] = R[c->ra] ^ ~rbv; NEXT
	l_F_CMOVLBS:
	  if(R[c->ra] & 1) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVLBC:
	  if((R[c->ra] & 1) == 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVEQ:
	  if(R[c->ra] == 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVNE:
	  if(R[c->ra] != 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVLT:
	  if(R[c->ra] < 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVGE:
	  if(R[c->ra] >= 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVLE:
	  if(R[c->ra] <= 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT
	l_F_CMOVGT:
	  if(R[c->ra] > 0) {
	    R[c->rc] = rbv;
	  }
	  NEXT

	  /* INTS : the exec_body formulas, m = 0x01 / 0x03 / 0x0f / 0xff */
	l_F_MSKL:
	  R[c->rc] = UA & ~g_bm[(c->m << (UB & 7)) & 0xff];
	  NEXT
	l_F_EXTL:
	  R[c->rc] = (UA >> (8*(UB & 7))) & g_bm[c->m];
	  NEXT
	l_F_INSL:
	  R[c->rc] = (UA << (8*(UB & 7))) & g_bm[(c->m << (UB & 7)) & 0xff];
	  NEXT
	l_F_MSKH:
	  R[c->rc] = UA & ~g_bm[(c->m << (UB & 7)) >> 8];
	  NEXT
	l_F_INSH:
	  R[c->rc] = (UA >> ((64 - 8*(UB & 7)) & 63)) & g_bm[(c->m << (UB & 7)) >> 8];
	  NEXT
	l_F_EXTH:
	  R[c->rc] = (UA << ((64 - 8*(UB & 7)) & 63)) & g_bm[c->m];
	  NEXT
	l_F_ZAP:    R[c->rc] = UA & ~g_bm[UB & 0xff]; NEXT
	l_F_ZAPNOT: R[c->rc] = UA & g_bm[UB & 0xff]; NEXT
	l_F_SRL:    R[c->rc] = UA >> (UB & 63); NEXT
	l_F_SLL:    R[c->rc] = UA << (UB & 63); NEXT
	l_F_SRA:    R[c->rc] = R[c->ra] >> (UB & 63); NEXT

	  /* INTM, 0x1c */
	l_F_MULL:  R[c->rc] = sext32(UA * UB); NEXT
	l_F_MULQ:  R[c->rc] = UA * UB; NEXT
	l_F_UMULH:
	  R[c->rc] = static_cast<uint64_t>((static_cast<unsigned __int128>(UA) *
					    static_cast<unsigned __int128>(UB)) >> 64);
	  NEXT
	l_F_SEXTB: R[c->rc] = sext8(rbv); NEXT
	l_F_SEXTW: R[c->rc] = sext16(rbv); NEXT
	l_F_CTPOP: R[c->rc] = __builtin_popcountll(rbv); NEXT
	l_F_CTLZ:  R[c->rc] = (rbv == 0) ? 64 : __builtin_clzll(rbv); NEXT
	l_F_CTTZ:  R[c->rc] = (rbv == 0) ? 64 : __builtin_ctzll(rbv); NEXT

	  /* MISC : rpcc as ev6_cc (standalone : CC counts retired insns,
	   * this one's icnt), rc / rs (ARM 4.12) */
	l_F_RPCC: {
	  uint64_t cnt = s->cc_ena ? (s->cc_base + (icnt - s->cc_icnt0)) : s->cc_base;
	  R[c->ra] = (s->ipr[EV6_CC] & 0xffffffff00000000UL) | (cnt & 0xffffffffUL);
	  R[31] = 0;
	  NEXT
	}
	l_F_RC:
	l_F_RS:
	  R[c->ra] = s->intr_flag ? 1 : 0;
	  R[31] = 0;
	  s->intr_flag = (c->op == F_RS);
	  NEXT

	  /* PAL entry / exit as exec_body.  palmode changes : requalify;
	   * leaving palmode may let a pending interrupt in : check */
	l_F_CALL_PAL: {
	  uint32_t func = c->imm;
	  if(!s->pal_loaded || s->system_mode || ((func >= 0x40) && (func <= 0x7f)) || (func > 0xbf) ||
	     ((func < 0x40) && ((s->ipr[EV6_IER_CM] & EV6_CM_MASK) != 0))) {
	    goto slow;   /* OPCDEC */
	  }
	  uint64_t link = (line_va + (static_cast<uint64_t>(c->idx) << 2) + 4) | (s->palmode ? 1 : 0);
	  s->palmode = true;
	  alpha_sync_shadow(s);
	  if(s->shadow_active) {
	    R[23] = link;
	  }
	  else {
	    s->shadow[7] = link;
	  }
	  s->pc = (s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) | 0x2000 |
	    ((func & 0x80) ? 0x1000 : 0) | ((func & 0x3f) << 6);
	  ++icnt;
	  d = nullptr;
	  goto out;
	}
	l_F_HW_RET: {
	  if(!s->palmode && !(((s->ipr[EV6_I_CTL] & EV6_I_CTL_HWE) != 0) &&
			   ((s->ipr[EV6_IER_CM] & EV6_CM_MASK) == 0))) {
	    goto slow;
	  }
	  uint64_t t = R[c->rb];
	  s->palmode = (t & 1) != 0;
	  alpha_sync_shadow(s);
	  s->pc = t & ~3UL;
	  ++icnt;
	  d = nullptr;
	  check = true;
	  goto out;
	}
	  /* physical hw_ld / hw_st (no alignment trap, no translation) to
	   * RAM; I/O space goes to execAlpha */
	l_F_HW_LD:
	l_F_HW_ST: {
	  if(!s->palmode && !(((s->ipr[EV6_I_CTL] & EV6_I_CTL_HWE) != 0) &&
			   ((s->ipr[EV6_IER_CM] & EV6_CM_MASK) == 0))) {
	    goto slow;
	  }
	  bool q = (c->m & 8) != 0;
	  uint64_t ea = (R[c->rb] + c->imm) & ~(q ? 7UL : 3UL);
	  uint64_t pa = ea & PA_MASK;
	  if((pa + (q ? 8 : 4) > s->ram_size) || ((c->op == F_HW_ST) && (s->log_store != nullptr))) {
	    goto slow;
	  }
	  uint8_t *h = s->mem + pa;
	  if(c->op == F_HW_ST) {
	    if(q) {
	      *reinterpret_cast<int64_t*>(h) = R[c->ra];
	    }
	    else {
	      *reinterpret_cast<uint32_t*>(h) = R[c->ra];
	    }
	    NEXT
	  }
	  if(c->m & 1) {
	    s->lock_valid = true;
	    s->lock_addr = ea & ~63UL;
	  }
	  R[c->ra] = q ? *reinterpret_cast<int64_t*>(h) : sext32(*reinterpret_cast<uint32_t*>(h));
	  R[31] = 0;
	  NEXT
	}

	  /* ldx_l / stx_c as exec_body : the lock is the flag alone (one
	   * cpu); a stx_c that would fault goes to execAlpha untouched */
	l_F_LDL_L:
	l_F_LDQ_L: {
	  uint64_t va = R[c->rb] + c->imm;
	  bool q = (c->op == F_LDQ_L);
	  uint8_t *h = (va & (q ? 7 : 3)) ? nullptr : stlb_host(s, va, 0);
	  if(h == nullptr) {
	    goto slow;
	  }
	  R[c->ra] = q ? *reinterpret_cast<int64_t*>(h) : sext32(*reinterpret_cast<uint32_t*>(h));
	  s->lock_valid = true;
	  s->lock_addr = va & ~63UL;
	  NEXT
	}
	l_F_STL_C:
	l_F_STQ_C: {
	  if(s->lock_valid) {
	    uint64_t va = R[c->rb] + c->imm;
	    bool q = (c->op == F_STQ_C);
	    uint8_t *h = (va & (q ? 7 : 3)) ? nullptr : stlb_host(s, va, 1);
	    if(h == nullptr) {
	      goto slow;
	    }
	    if(q) {
	      *reinterpret_cast<int64_t*>(h) = R[c->ra];
	    }
	    else {
	      *reinterpret_cast<uint32_t*>(h) = R[c->ra];
	    }
	    R[c->ra] = 1;
	  }
	  else {
	    R[c->ra] = 0;
	  }
	  R[31] = 0;
	  s->lock_valid = false;
	  NEXT
	}
#undef UA
#undef UB

	  /* control : the link (and the jump target, read first) as
	   * exec_body; R31 as a link target is re-zeroed */
	l_F_BR: {
	  uint64_t pc = line_va + (static_cast<uint64_t>(c->idx) << 2);
	  R[c->ra] = pc + 4;
	  R[31] = 0;
	  npc = pc + 4 + c->imm;
	  goto taken;
	}
	l_F_JMP: {
	  uint64_t pc = line_va + (static_cast<uint64_t>(c->idx) << 2);
	  npc = R[c->rb] & ~3UL;
	  R[c->ra] = pc + 4;
	  R[31] = 0;
	  goto taken;
	}
#define BCOND(cond) \
	  if(cond) { \
	    npc = (line_va + (static_cast<uint64_t>(c->idx) << 2)) + 4 + c->imm; \
	    goto taken; \
	  } \
	  NEXT
	l_F_BEQ:  BCOND(R[c->ra] == 0)
	l_F_BNE:  BCOND(R[c->ra] != 0)
	l_F_BLT:  BCOND(R[c->ra] < 0)
	l_F_BLE:  BCOND(R[c->ra] <= 0)
	l_F_BGT:  BCOND(R[c->ra] > 0)
	l_F_BGE:  BCOND(R[c->ra] >= 0)
	l_F_BLBC: BCOND((R[c->ra] & 1) == 0)
	l_F_BLBS: BCOND((R[c->ra] & 1) != 0)
#undef BCOND
    taken:
      ++icnt;
      if(((npc ^ line_va) >> 6) == 0) {
	d = &L->slot[(npc >> 2) & 15];   /* same line : no probe (the LRU touch is idempotent) */
	DISPATCH
      }
      s->pc = npc;
      d = nullptr;
      goto out;
    at_horizon:
      s->pc = line_va + (static_cast<uint64_t>(d->idx) << 2);
      goto out;
#undef NEXT
#undef DISPATCH
    }
  slow:
    s->icnt = icnt;
    s->pc = line_va + (static_cast<uint64_t>(d->idx) << 2);
    slow_step(s, 1);
    check = true;
    d = nullptr;
    continue;
  out:
    s->icnt = icnt;
  }
  s->pre_hook = hook;
  if(g_fast_stats) {
    fprintf(stderr, "fast_iss: %lu hook boundaries, %lu slow insns, %lu requalify, %lu redecode, "
	    "%lu soft-TLB refills, %lu flushes\n",
	    n_hook, g_n_slow, g_n_requal, g_n_redecode, g_n_stlb_refill, g_n_stlb_flush);
    for(int i = 0; i < 64; i++) {
      if(g_slow_op[0][i] || g_slow_op[1][i]) {
	fprintf(stderr, "fast_iss:   slow opcode %02x : %lu after an Icache miss, %lu decoded slow\n",
		i, g_slow_op[0][i], g_slow_op[1][i]);
      }
    }
  }
}
