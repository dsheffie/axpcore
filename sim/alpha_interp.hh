#ifndef __ALPHA_INTERP_HH__
#define __ALPHA_INTERP_HH__

#include <cstdint>
#include <cstring>
#include "ev6_tb.hh"
#include "ev6_icache.hh"

/* 21264 (EV6/EV67/EV68) PAL substrate - PALCODE.md, 21264/EV67 HRM.
 * IPR index = hw_mfpr/hw_mtpr bits [15:8] (HRM Table 5-1); the low
 * byte is the scoreboard mask, ignored (we serialize IPR moves). */
enum {
  EV6_ITB_TAG     = 0x00,
  EV6_ITB_PTE     = 0x01,
  EV6_ITB_IAP     = 0x02,
  EV6_ITB_IA      = 0x03,
  EV6_ITB_IS      = 0x04,
  EV6_PMPC        = 0x05,
  EV6_EXC_ADDR    = 0x06,
  EV6_IVA_FORM    = 0x07,
  EV6_IER_CM_NONE = 0x08, /* 0000 10xx : bit0 selects CM, bit1 IER */
  EV6_CM          = 0x09,
  EV6_IER         = 0x0a,
  EV6_IER_CM      = 0x0b,
  EV6_SIRR        = 0x0c,
  EV6_ISUM        = 0x0d,
  EV6_HW_INT_CLR  = 0x0e,
  EV6_EXC_SUM     = 0x0f,
  EV6_PAL_BASE    = 0x10,
  EV6_I_CTL       = 0x11,
  EV6_IC_FLUSH_ASM= 0x12,
  EV6_IC_FLUSH    = 0x13,
  EV6_PCTR_CTL    = 0x14,
  EV6_CLR_MAP     = 0x15,
  EV6_I_STAT      = 0x16,
  EV6_SLEEP       = 0x17,
  EV6_DTB_TAG0    = 0x20,
  EV6_DTB_PTE0    = 0x21,
  EV6_DTB_IS0     = 0x24,
  EV6_DTB_ASN0    = 0x25,
  EV6_DTB_ALTMODE = 0x26,
  EV6_MM_STAT     = 0x27,
  EV6_M_CTL       = 0x28,
  EV6_DC_CTL      = 0x29,
  EV6_DC_STAT     = 0x2a,
  EV6_C_DATA      = 0x2b,
  EV6_C_SHFT      = 0x2c,
  EV6_PCTX        = 0x40, /* 01xn nnnn : n = field select on write */
  EV6_DTB_TAG1    = 0xa0,
  EV6_DTB_PTE1    = 0xa1,
  EV6_DTB_IAP     = 0xa2,
  EV6_DTB_IA      = 0xa3,
  EV6_DTB_IS1     = 0xa4,
  EV6_DTB_ASN1    = 0xa5,
  EV6_CC          = 0xc0,
  EV6_CC_CTL      = 0xc1,
  EV6_VA          = 0xc2,
  EV6_VA_FORM     = 0xc3,
  EV6_VA_CTL      = 0xc4,
};

/* IPR fields the substrate itself uses */
#define EV6_I_CTL_SDE1     (1UL << 7)   /* PALshadow enable (SDE[1]) */
#define EV6_I_CTL_HWE      (1UL << 12)  /* hw_* legal in kernel mode */
#define EV6_CM_MASK        0x18UL       /* IER_CM[4:3] current mode */
#define EV6_IER_MASK       0x7fffffe000UL /* IER_CM[38:13] enables */
#define EV6_PAL_BASE_MASK  0x00000fffffff8000UL /* PAL_BASE[43:15] */

/* 21264 PAL entry offsets from PAL_BASE (HRM Table 6-8, 6.8.1) */
enum {
  PAL_DTBM_DOUBLE_3  = 0x0100,
  PAL_DTBM_DOUBLE_4  = 0x0180,
  PAL_FEN            = 0x0200,
  PAL_UNALIGN        = 0x0280,
  PAL_DTBM_SINGLE    = 0x0300,
  PAL_DFAULT         = 0x0380,
  PAL_OPCDEC         = 0x0400,
  PAL_IACV           = 0x0480,
  PAL_MCHK           = 0x0500,
  PAL_ITB_MISS       = 0x0580,
  PAL_ARITH          = 0x0600,
  PAL_INTERRUPT      = 0x0680,
  PAL_MT_FPCR        = 0x0700,
  PAL_RESET          = 0x0780,
  PAL_CALLPAL_PRIV   = 0x2000,
  PAL_CALLPAL_UNPRIV = 0x3000,
};

/* the PALshadow registers overlay these GPRs (HRM 6.6) */
static const int k_ev6_shadow_gpr[8] = {4, 5, 6, 7, 20, 21, 22, 23};

/* thrown out of an instruction (board mode) when it takes a
 * synchronous trap : the IPRs (VA, MM_STAT, EXC_SUM) are already
 * written, execAlpha enters PAL at PAL_BASE + off.  the instruction
 * has no other architectural effect. */
struct ev6_trap_t {
  uint64_t off;
};

/* the platform (ES40 / Tsunami) behind the CPU : everything in the
 * physical address space that is not RAM.  bytes = 1/2/4/8. */
struct board_t {
  virtual uint64_t io_read(uint64_t pa, int bytes) = 0;
  virtual void io_write(uint64_t pa, uint64_t v, int bytes) = 0;
  virtual ~board_t() {}
};

struct alpha_state_t;
/* board-mode memory path (alpha_interp.cc) : translate + RAM / I/O */
uint64_t ev6_load(alpha_state_t *s, uint64_t va, int bytes);
extern uint64_t g_n_itb_miss, g_n_dtb_miss;
void ev6_store(alpha_state_t *s, uint64_t va, uint64_t v, int bytes);

/* user-mode alpha (EV4 integer subset + BWX) interpreter state.
 * mirrors the shape of the rv64 state_t so the co-sim harness port is
 * mechanical : pc + 32 gprs (r31 reads as zero) + flat memory image. */
struct alpha_state_t {
  uint64_t pc;
  uint64_t last_pc;
  int64_t gpr[32];
  uint64_t icnt;
  uint64_t maxicnt;
  uint64_t unique; /* rdunique/wrunique thread pointer */
  uint8_t *mem;
  int brk;
  int exit_code;
  bool lock_valid; /* ldx_l / stx_c lock flag */
  uint64_t lock_addr;
  uint64_t brk_addr; /* program break for the brk syscall */
  uint64_t mmap_addr; /* bump allocator for anonymous mmap */
  uint64_t tohost_addr; /* htif magic-mem (call_pal 0xb0 convention) */
  uint64_t fromhost_addr;
  bool cosim_driven; /* checker mode : skip host i/o, arch effects only */
  bool did_rpcc; /* last insn read the cycle counter - checker accepts the RTL value */
  /* last insn was hw_mfpr ISUM into isum_ra : under RTL co-sim the board's
   * irq_h lines are the RTL's, so the checker accepts the RTL's EI<38:33> */
  bool did_isum;
  /* intr_flag (ARM 4.12) : rc / rs read it, then clear / set it; nothing
   * else changes it (see exec.sv r_intr_flag) */
  bool intr_flag;
  uint32_t isum_ra;
  /* co-sim store log hook : null when standalone */
  void (*log_store)(uint64_t pc, uint64_t addr, uint64_t data);

  /* PALmode on the 21264 substrate.  pal_loaded gates real PAL
   * dispatch : when a PAL image has been loaded, CALL_PAL and fatal
   * events vector to PAL_BASE + offset instead of the inline
   * htif/host fast path, and the five reserved PAL opcodes
   * (0x19/0x1b/0x1d/0x1e/0x1f) are legal in palmode (or kernel mode
   * with I_CTL[HWE]).  when it is false the ISS behaves exactly as
   * the user-mode interpreter always has. */
  bool pal_loaded;
  bool palmode;
  uint64_t ipr[256]; /* indexed by the EV6_* IPR index */
  /* PALshadow : shadow_active = the 8 shadow values currently live in
   * gpr[] (palmode && I_CTL[SDE1]); the off-duty set sits in shadow[] */
  uint64_t shadow[8];
  bool shadow_active;

  /* board mode : the full 21264 on a platform (ES40 SRM boot).  RAM
   * is mem[0, ram_size); every other physical address goes to board.
   * istream / dstream go through the ITB / DTB (or a superpage)
   * outside palmode; palmode fetch is physical. */
  bool board_mode;
  /* RTL co-sim interim (PALCODE.md 2c) : the RTL has an ITB but no DTB
   * yet, so data addresses stay untranslated (VA = PA) */
  bool dtb_identity;
  /* board mode : the physical address the last store wrote (ev6_store), so
   * the co-sim store log carries the PA the RTL's store buffer holds */
  uint64_t last_store_pa;
  uint64_t ram_size;
  board_t *board;
  ev6_tb_t itb;
  ev6_tb_t dtb[2];        /* one copy per load pipe; lookups use copy 0 */
  bool dtb_unified;       /* lockstep compat : DTB_PTE1 also fills copy 0 (ES40-Emu has one DTB) */
  bool prefetch_nop;      /* lockstep compat : loads to R31/F31 neither translate nor fault (ES40-Emu) */
  bool fpcr_hw_sticky;    /* lockstep compat : FP exceptions set the FPCR status bits in hardware (ES40-Emu) */
  ev6_icache_t icache;    /* not coherent with stores : IC_FLUSH / IMB */
  uint64_t itb_tag;       /* ITB_TAG latch */
  uint64_t dtb_tag[2];    /* DTB_TAG0/1 latches */
  uint32_t cur_ins;       /* the executing instruction, for fault reporting */
  uint64_t va_form_va;    /* VA_FORM source : VA, or the VPTE miss address */
  uint64_t eir;           /* external interrupt lines irq_h[5:0] (ISUM EI[38:33]) */
  bool cc_ena;            /* CC_CTL[32] */
  uint64_t cc_base;       /* CC[31:0] at the last CC_CTL write */
  uint64_t cc_icnt0;      /* icnt at the last CC_CTL write */
  /* lockstep against the ES40-Emu golden trace.  its cycle counter and
   * clock-driven devices (RTC, port 61) are wall-clock, so those reads
   * take the golden value : trace_result = the golden Ra this
   * instruction leaves (valid while from_trace) */
  void (*pre_hook)(alpha_state_t *s);                  /* each boundary, before the interrupt check */
  void (*fetch_hook)(alpha_state_t *s, uint32_t ins);  /* after each good fetch */
  /* alpha_iss --retiretrace / --memout (alpha-analyzer inputs).  exec_hook
   * runs just before an instruction executes (registers and palmode still
   * as the instruction sees them); retire_hook after it, only if it did
   * not trap (a faulting load re-executes after PAL's hw_ret and would be
   * counted twice).  null = off, the only per-instruction cost a test. */
  void (*exec_hook)(alpha_state_t *s, uint64_t pc, uint32_t ins);
  void (*retire_hook)(alpha_state_t *s);
  bool from_trace;
  uint64_t trace_result;

  /* PAL-in-C state (system_mode scoping path only, retired as the
   * real OSF PAL takes over in phase 1) */
  uint64_t pic_ps;
  uint64_t pic_vptptr;
  uint64_t pic_kgp;

  /* system mode : booting a real kernel.  CALL_PAL is serviced in C
   * (PAL-in-C, the scoping path), and load/store/fetch go through
   * xlate() : OSF kseg (va >= 0xfffffc0000000000 -> pa = va - kseg)
   * direct-mapped, low addresses identity (early boot / HWRPB), the
   * general page-table walk via ptbr is a TODO. */
  bool system_mode;
  uint64_t ptbr;   /* page table base (physical), from swpctx */
  uint64_t ksp, usp; /* kernel/user stack pointers (swpctx) */

  uint64_t xlate(uint64_t va) const {
    if(!system_mode) {
      return va;
    }
    if(va >= 0xfffffc0000000000UL) {
      return va - 0xfffffc0000000000UL;   /* kseg direct map */
    }
    return va;   /* identity : early boot + HWRPB ; page walk TODO */
  }

  /* minimal fp state : alpha has no integer divide - libgcc's __divqu
   * and friends do int division THROUGH the fpu, so running any
   * compiled code with division needs this subset even on a "no fp"
   * machine.  f31 reads zero. */
  uint64_t fpr[32];
  uint64_t fpcr;

  /* raw physical accessors (hw_ld/hw_st, HWRPB build, page walk) */
  uint64_t phys_load64(uint64_t pa) const { return *reinterpret_cast<uint64_t*>(mem + pa); }
  uint32_t phys_load32(uint64_t pa) const { return *reinterpret_cast<uint32_t*>(mem + pa); }
  void phys_store64(uint64_t pa, uint64_t x) { *reinterpret_cast<uint64_t*>(mem + pa) = x; }
  void phys_store32(uint64_t pa, uint32_t x) { *reinterpret_cast<uint32_t*>(mem + pa) = x; }

  /* program accessors : translate in system mode, identity otherwise.
   * board mode takes the full 21264 path (TB, traps, I/O) */
  uint64_t load64(uint64_t a) {
    if(board_mode) {
      return ev6_load(this, a, 8);
    }
    return *reinterpret_cast<uint64_t*>(mem + xlate(a));
  }
  uint32_t load32(uint64_t a) {
    if(board_mode) {
      return ev6_load(this, a, 4);
    }
    return *reinterpret_cast<uint32_t*>(mem + xlate(a));
  }
  uint16_t load16(uint64_t a) {
    if(board_mode) {
      return ev6_load(this, a, 2);
    }
    return *reinterpret_cast<uint16_t*>(mem + xlate(a));
  }
  uint8_t load8(uint64_t a) {
    if(board_mode) {
      return ev6_load(this, a, 1);
    }
    return mem[xlate(a)];
  }
  void store64(uint64_t a, uint64_t x) {
    if(board_mode) {
      ev6_store(this, a, x, 8);
      return;
    }
    *reinterpret_cast<uint64_t*>(mem + xlate(a)) = x;
  }
  void store32(uint64_t a, uint32_t x) {
    if(board_mode) {
      ev6_store(this, a, x, 4);
      return;
    }
    *reinterpret_cast<uint32_t*>(mem + xlate(a)) = x;
  }
  void store16(uint64_t a, uint16_t x) {
    if(board_mode) {
      ev6_store(this, a, x, 2);
      return;
    }
    *reinterpret_cast<uint16_t*>(mem + xlate(a)) = x;
  }
  void store8(uint64_t a, uint8_t x) {
    if(board_mode) {
      ev6_store(this, a, x, 1);
      return;
    }
    mem[xlate(a)] = x;
  }
};

/* alpha instruction formats */
union alpha_t {
  struct mem_t { /* memory format : lda/ldah/loads/stores */
    uint32_t disp : 16;
    uint32_t rb : 5;
    uint32_t ra : 5;
    uint32_t opcode : 6;
  } m;
  struct br_t { /* branch format */
    uint32_t disp : 21;
    uint32_t ra : 5;
    uint32_t opcode : 6;
  } b;
  struct op_t { /* operate format, register rb */
    uint32_t rc : 5;
    uint32_t func : 7;
    uint32_t is_lit : 1;
    uint32_t sbz : 3;
    uint32_t rb : 5;
    uint32_t ra : 5;
    uint32_t opcode : 6;
  } o;
  struct opl_t { /* operate format, 8-bit literal */
    uint32_t rc : 5;
    uint32_t func : 7;
    uint32_t is_lit : 1;
    uint32_t lit : 8;
    uint32_t ra : 5;
    uint32_t opcode : 6;
  } ol;
  struct fp_t { /* fp operate format : 11-bit function */
    uint32_t rc : 5;
    uint32_t func : 11;
    uint32_t rb : 5;
    uint32_t ra : 5;
    uint32_t opcode : 6;
  } f;
  struct pal_t {
    uint32_t func : 26;
    uint32_t opcode : 6;
  } p;
  uint32_t raw;
};
static_assert(sizeof(alpha_t) == 4, "alpha_t must be 4 bytes");

static inline int64_t sext32(uint64_t x) {
  return static_cast<int64_t>(static_cast<int32_t>(x));
}

static inline int64_t sext16(uint64_t x) {
  return static_cast<int64_t>(static_cast<int16_t>(x));
}

static inline int64_t sext8(uint64_t x) {
  return static_cast<int64_t>(static_cast<int8_t>(x));
}

static inline int64_t sext21(uint32_t x) {
  return (static_cast<int64_t>(x) << 43) >> 43;
}

/* 8-bit byte-select -> 64-bit byte mask, the BYTE_ZAP primitive */
static inline uint64_t byte_mask(uint32_t m) {
  uint64_t r = 0;
  for(int i = 0; i < 8; i++) {
    if((m >> i) & 1) {
      r |= 0xffUL << (8*i);
    }
  }
  return r;
}

void execAlpha(alpha_state_t *s);
void alpha_force_trap(alpha_state_t *s, uint64_t off);
/* fast_iss.cc hooks into the reference interpreter (no side effects) */
bool ev6_dxlate_probe(alpha_state_t *s, uint64_t va, bool write, uint64_t *pa);
uint64_t alpha_isum(const alpha_state_t *s);
/* alpha_iss --retiretrace : the physical address of the instruction at pc,
 * without side effects (no fault, no TB update) -- see the definition */
uint64_t alpha_trace_ipa(const alpha_state_t *s, uint64_t pc);
void alpha_sync_shadow(alpha_state_t *s);
void runAlpha(alpha_state_t *s);

#endif
