/* user-mode alpha interpreter : EV4 integer subset + BWX (+ CIX
 * bit-counts, they're free).  no floating point, no PALmode - CALL_PAL
 * 0x83 (callsys) proxies linux/alpha syscalls so the same binary runs
 * under qemu-alpha for diff-testing. */
#include "alpha_interp.hh"
#include "alpha_fpu.hh"
#include <cstdio>
#include <cstdlib>
#include <unistd.h>

static const bool g_trace = getenv("AXP_TRACE") != nullptr;

/* linux/alpha inherits OSF/1 syscall numbering.  return convention :
 * v0 = result (or positive errno), a3 = error flag.  enough of the set
 * to run static glibc binaries - the list came from
 * `qemu-alpha -strace` on a static hello world. */
static void handle_callsys(alpha_state_t *s) {
  int64_t num = s->gpr[0];
  int64_t a0 = s->gpr[16], a1 = s->gpr[17], a2 = s->gpr[18], a3 = s->gpr[19];
  s->gpr[19] = 0;
  switch(num)
    {
    case 1: /* exit */
    case 405: /* exit_group */
      s->brk = 1;
      s->exit_code = static_cast<int>(a0);
      break;
    case 3: /* read */
      s->gpr[0] = read(a0, s->mem + a1, a2);
      break;
    case 4: /* write */
      s->gpr[0] = write(a0, s->mem + a1, a2);
      break;
    case 17: /* brk : linux returns the new break */
      if(a0 != 0) {
	s->brk_addr = a0;
      }
      s->gpr[0] = s->brk_addr;
      break;
    case 54: /* ioctl : nothing is a tty */
      s->gpr[0] = 25; /* ENOTTY */
      s->gpr[19] = 1;
      break;
    case 71: /* mmap : anonymous only, bump allocator */
      if((a0 == 0) && ((s->gpr[20] & 0x10 /* MAP_ANONYMOUS on alpha */) != 0)) {
	uint64_t len = (a1 + 8191UL) & ~8191UL;
	s->gpr[0] = s->mmap_addr;
	s->mmap_addr += len;
      }
      else {
	fprintf(stderr, "alpha_interp: unhandled mmap(%lx, %lx, flags %lx) at pc %lx\n",
		a0, a1, s->gpr[20], s->pc);
	exit(-1);
      }
      break;
    case 73: /* munmap */
    case 74: /* mprotect */
    case 352: /* rt_sigaction */
    case 353: /* rt_sigprocmask */
      s->gpr[0] = 0;
      break;
    case 121: { /* writev : glibc stdio flush path */
      int64_t r = 0;
      for(int64_t i = 0; i < a2; i++) {
	uint64_t base = s->load64(a1 + 16*i);
	uint64_t len = s->load64(a1 + 16*i + 8);
	r += write(a0, s->mem + base, len);
      }
      s->gpr[0] = r;
      break;
    }
    case 256: /* osf_getsysinfo : fp control, none here */
      s->gpr[0] = 22; /* EINVAL */
      s->gpr[19] = 1;
      break;
    case 339: { /* uname : 6 fields x 65 bytes */
      static const char *f[6] = {"Linux", "axpcore", "5.4.0", "#1", "alpha", ""};
      for(int i = 0; i < 6; i++) {
	uint64_t p = a0 + 65*i;
	size_t n = strlen(f[i]);
	memcpy(s->mem + p, f[i], n + 1);
      }
      s->gpr[0] = 0;
      break;
    }
    case 378: /* gettid */
    case 411: /* set_tid_address */
      s->gpr[0] = 42;
      break;
    case 427: /* fstat64 : deterministic character device for stdio */
      memset(s->mem + a1, 0, 136);
      s->store32(a1 + 40, 0020000 | 0620); /* st_mode */
      s->store32(a1 + 52, 8192); /* st_blksize */
      s->gpr[0] = 0;
      break;
    case 460: { /* readlinkat : only /proc/self/exe shows up */
      static const char path[] = "/alpha_bin";
      size_t n = sizeof(path) - 1;
      memcpy(s->mem + a2, path, n);
      s->gpr[0] = n;
      break;
    }
    case 466: /* set_robust_list : qemu returns ENOSYS too */
      s->gpr[0] = 78; /* ENOSYS */
      s->gpr[19] = 1;
      break;
    case 496: /* prlimit64(0, resource, NULL, old) */
      if(a3 != 0) {
	s->store64(a3, 8UL << 20); /* rlim_cur : 8MB stack */
	s->store64(a3 + 8, ~0UL);
      }
      s->gpr[0] = 0;
      break;
    case 511: /* getrandom : deterministic - only feeds the stack canary */
      for(int64_t i = 0; i < a1; i++) {
	s->store8(a0 + i, 0xa5 ^ i);
      }
      s->gpr[0] = a1;
      break;
    default:
      fprintf(stderr, "alpha_interp: unimplemented callsys %ld at pc %lx\n",
	      num, s->pc);
      exit(-1);
    }
}

/* the FP zero-value bit test used by FCMOVxx and the FP branches :
 * +0.0 and -0.0 both count as zero (only sign differs). */
static inline bool fp_is_zero(uint64_t b) {
  return (b & ~(1UL << 63)) == 0;
}

/* call_pal 0xb0 : the htif escape used by RTL co-sim binaries.
 * magic-mem convention matching the rv64 harness (syscall.cc) : odd
 * tohost = exit, else tohost points at buf[8] with buf[0] = syscall
 * number.  arch effects (result in buf[0], tohost cleared, fromhost
 * set) are computed deterministically so the checker stays in sync;
 * host i/o is skipped when cosim_driven (the harness does it). */
static void handle_htif_monitor(alpha_state_t *s) {
  if(s->tohost_addr == 0) {
    fprintf(stderr, "alpha_interp: call_pal 0xb0 with no tohost symbol\n");
    exit(-1);
  }
  uint64_t th = s->load64(s->tohost_addr);
  if(th == 0) {
    return;
  }
  if(th & 1) {
    s->brk = 1;
    s->exit_code = static_cast<int>(th >> 1);
    return;
  }
  uint64_t buf = th & ((1UL << 32) - 1);
  int64_t n = s->load64(buf);
  switch(n)
    {
    case 64: { /* SYS_write */
      uint64_t fd = s->load64(buf + 8);
      uint64_t ptr = s->load64(buf + 16);
      uint64_t len = s->load64(buf + 24);
      if(!s->cosim_driven) {
	ssize_t rc = write(fd, s->mem + ptr, len);
	(void)rc;
      }
      s->store64(buf, len);
      break;
    }
    default:
      fprintf(stderr, "alpha_interp: unimplemented htif syscall %ld at pc %lx\n",
	      n, s->pc);
      exit(-1);
    }
  s->store64(s->tohost_addr, 0);
  s->store64(s->fromhost_addr, 1);
}

/* PAL-in-C : service the CALL_PAL functions a kernel uses directly in
 * the interpreter (the scoping path - no PAL asm).  OSF/1 function
 * numbers.  most just compute and return to npc; halt/rti change
 * control.  unimplemented ones die with a clear message so the boot
 * enumerates what the kernel needs. */
static uint64_t g_pal_ent[8]; /* wrent : exception entry addresses */

static void handle_pal_call(alpha_state_t *s, uint32_t func) {
  switch(func)
    {
    case 0x00: /* halt */
      s->brk = 1;
      break;
    case 0x02: /* draina */
    case 0x86: /* imb */
    case 0x2b: /* wrfen (fp enable) */
    case 0x39: /* wrperfmon */
      break;
    case 0x10: /* rdmces */
      s->gpr[0] = 0;
      break;
    case 0x11: /* wrmces */
      break;
    case 0x2d: /* wrvptptr */
      s->pic_vptptr = s->gpr[16];
      break;
    case 0x34: /* wrent : a1 = which vector, a0 = address */
      if(s->gpr[17] < 8) {
	g_pal_ent[s->gpr[17]] = s->gpr[16];
      }
      break;
    case 0x35: /* swpipl : a0 = new IPL, v0 = old */
      s->gpr[0] = s->pic_ps & 7;
      s->pic_ps = (s->pic_ps & ~7UL) | (s->gpr[16] & 7);
      break;
    case 0x36: /* rdps */
      s->gpr[0] = s->pic_ps;
      break;
    case 0x37: /* wrkgp : kernel gp (a0) - stash in an IPR slot */
      s->pic_kgp = s->gpr[16];
      break;
    case 0x38: /* wrusp */
      s->usp = s->gpr[16];
      break;
    case 0x3a: /* rdusp */
      s->gpr[0] = s->usp;
      break;
    case 0x3c: /* whami */
      s->gpr[0] = 0;
      break;
    case 0x9e: /* rdunique */
      s->gpr[0] = s->unique;
      break;
    case 0x9f: /* wrunique */
      s->unique = s->gpr[16];
      break;
    default:
      fprintf(stderr, "alpha_iss[system]: unimplemented CALL_PAL 0x%x at pc %lx, icnt %lu\n",
	      func, s->pc, s->icnt);
      exit(2);
    }
}

/* PALshadow (HRM 6.6) : R4-R7, R20-R23 are replaced by 8 shadow
 * registers while palmode && I_CTL[SDE1].  keep gpr[] holding whatever
 * is architecturally visible : swap the two sets whenever that
 * condition changes (PAL entry, hw_ret, an I_CTL write). */
static void sync_shadow(alpha_state_t *s) {
  bool want = s->palmode && ((s->ipr[EV6_I_CTL] & EV6_I_CTL_SDE1) != 0);
  if(want == s->shadow_active) {
    return;
  }
  for(int i = 0; i < 8; i++) {
    int r = k_ev6_shadow_gpr[i];
    uint64_t t = s->gpr[r];
    s->gpr[r] = s->shadow[i];
    s->shadow[i] = t;
  }
  s->shadow_active = want;
}

/* current mode, IER_CM[4:3] : 0 = kernel */
static uint64_t ev6_cm(const alpha_state_t *s) {
  return (s->ipr[EV6_IER_CM] & EV6_CM_MASK) >> 3;
}

/* the PALRES opcodes (hw_*) : legal in palmode, or kernel mode when
 * I_CTL[HWE] is set (HRM 6.4) */
static bool hw_ok(const alpha_state_t *s) {
  return s->palmode || (((s->ipr[EV6_I_CTL] & EV6_I_CTL_HWE) != 0) && (ev6_cm(s) == 0));
}

static uint64_t ev6_va_form(uint64_t vptb, bool va48, bool form32, uint64_t va);
static const uint32_t EV6_CHIP_ID = 0x21;   /* I_CTL[29:24] : EV68CB, as ES40-Emu reports */

/* cycle counter (HRM 5.2.x CC / CC_CTL) : CC[31:0] counts while
 * CC_CTL[32] is set, CC[63:32] is the offset PAL writes.  standalone
 * the count is retired instructions (deterministic); lockstep takes the
 * golden trace's value. */
static uint64_t ev6_cc(const alpha_state_t *s) {
  if(s->from_trace) {
    return s->trace_result;
  }
  uint64_t cnt = s->cc_ena ? (s->cc_base + (s->icnt - s->cc_icnt0)) : s->cc_base;
  return (s->ipr[EV6_CC] & 0xffffffff00000000UL) | (cnt & 0xffffffffUL);
}

/* ISUM (HRM 5.2.11) : requests AND enables.  EI[38:33] from the irq_h
 * lines, SI[28:14] from SIRR, AST[10:9],[4:3] from PCTX ASTRR & ASTER
 * for modes at or below CM when IER[ASTE] (bit 13) is set.  the serial
 * line, corrected-read and perf-counter sources are not modelled. */
static uint64_t ev6_isum(const alpha_state_t *s) {
  uint64_t ier = s->ipr[EV6_IER_CM];
  uint64_t v = ((s->eir & 0x3f) << 33) & ier & (0x3fUL << 33);
  v |= s->ipr[EV6_SIRR] & ier & 0x1fffc000UL;
  if(ier & (1UL << 13)) {
    uint64_t pctx = s->ipr[EV6_PCTX];
    uint64_t ast = ((1UL << (ev6_cm(s) + 1)) - 1) & ((pctx >> 5) & 0xf) & ((pctx >> 9) & 0xf);
    v |= ((ast & 3) << 3) | ((ast & 0xc) << 7);
  }
  return v;
}

/* DTB event ring for lockstep triage (TBDBG=1) : fills (and the entry each
 * one evicts), IS, IA, IAP */
struct tb_ev_t {
  uint64_t icnt, vpn, old_vpn;
  int op, slot, asn, old_asn, old_valid;
};
static const int TB_RING = 1 << 16;
static tb_ev_t g_tb_ring[TB_RING];
static uint64_t g_tb_ring_n = 0;
static const bool g_tbdbg = getenv("TBDBG") != nullptr;
static void tb_note(const alpha_state_t *s, int op, uint64_t va, int asn, const ev6_tb_t *t) {
  tb_ev_t &e = g_tb_ring[g_tb_ring_n++ % TB_RING];
  e.icnt = s->icnt;
  e.op = op;
  e.vpn = ev6_tb_t::vpn(va);
  e.asn = asn;
  e.slot = -1;
  e.old_valid = 0;
  if(t != nullptr) {
    int slot = t->replace_match ? t->lookup(va, asn) : -1;
    if(slot < 0) {
      slot = t->rr;
    }
    e.slot = slot;
    e.old_valid = t->e[slot].valid;
    e.old_vpn = t->e[slot].tag;
    e.old_asn = t->e[slot].asn;
  }
}
void tb_dump(uint64_t va) {
  uint64_t vpn = ev6_tb_t::vpn(va);
  uint64_t n = (g_tb_ring_n < TB_RING) ? g_tb_ring_n : TB_RING;
  static const char *nm[] = {"fill0", "fill1", "is0", "is1", "ia", "iap"};
  for(uint64_t k = g_tb_ring_n - n; k < g_tb_ring_n; k++) {
    const tb_ev_t &e = g_tb_ring[k % TB_RING];
    bool hit = (e.vpn == vpn) || (e.old_valid && (e.old_vpn == vpn)) || (e.op >= 4);
    if(hit) {
      fprintf(stderr, "  tb icnt %lu %s vpn %lx asn %d slot %d (evicts valid %d vpn %lx asn %d)\n",
	      e.icnt, nm[e.op], e.vpn, e.asn, e.slot, e.old_valid, e.old_vpn, e.old_asn);
    }
  }
}

/* hw_mfpr (HRM Table 5-1) */
static uint64_t ipr_read(const alpha_state_t *s, uint32_t idx) {
  if((idx & 0xc0) == 0x40) {
    return s->ipr[EV6_PCTX];
  }
  if((idx & 0xfc) == 0x08) {
    return s->ipr[EV6_IER_CM];
  }
  switch(idx)
    {
    case EV6_IVA_FORM: { /* from EXC_ADDR and I_CTL VPTB / VA_48 / VA_FORM_32 */
      uint64_t ic = s->ipr[EV6_I_CTL];
      return ev6_va_form(ic & 0xffffffffc0000000UL, (ic >> 15) & 1, (ic >> 16) & 1,
			 s->ipr[EV6_EXC_ADDR]);
    }
    case EV6_VA_FORM: { /* from VA and VA_CTL VPTB / VA_48 / VA_FORM_32 */
      uint64_t vc = s->ipr[EV6_VA_CTL];
      return ev6_va_form(vc & 0xffffffffc0000000UL, (vc >> 1) & 1, (vc >> 2) & 1, s->va_form_va);
    }
    case EV6_ISUM:
      return ev6_isum(s);
    case EV6_I_CTL: { /* CHIP_ID [29:24] RO; BIST_FAIL, SL_RCV RO 0; VPTB sign-extended.
		       * SL_XMIT [13] is WO : the readback is undefined, ES40-Emu
		       * returns the written value, so we do too */
      uint64_t v = s->ipr[EV6_I_CTL] & 0x0000ffffc07fbfffUL;
      v |= static_cast<uint64_t>(EV6_CHIP_ID) << 24;
      if(v & (1UL << 47)) {
	v |= 0xffff000000000000UL;
      }
      return v;
    }
    case EV6_CC:
      return ev6_cc(s);
    default:
      return s->ipr[idx];
    }
}

/* hw_mtpr.  TB, interrupt, counter side effects per HRM ch5; cache
 * control IPRs latch (no cache model). */
static void ipr_write(alpha_state_t *s, uint32_t idx, uint64_t v) {
  if((idx & 0xc0) == 0x40) {
    /* PCTX (5.2.21) : index bits [4:0] select ASN, ASTER, ASTRR, PPCE, FPE */
    uint64_t m = 0;
    m |= (idx & 0x01) ? (0xffUL << 39) : 0;  /* ASN[46:39] */
    m |= (idx & 0x02) ? (0xfUL << 5) : 0;    /* ASTER[8:5] */
    m |= (idx & 0x04) ? (0xfUL << 9) : 0;    /* ASTRR[12:9] */
    m |= (idx & 0x08) ? (1UL << 1) : 0;      /* PPCE */
    m |= (idx & 0x10) ? (1UL << 2) : 0;      /* FPE */
    s->ipr[EV6_PCTX] = (s->ipr[EV6_PCTX] & ~m) | (v & m);
    return;
  }
  if((idx & 0xfc) == 0x08) {
    /* IER_CM (5.2.7-5.2.9) : index bit0 writes CM[4:3], bit1 IER[38:13] */
    uint64_t m = ((idx & 1) ? EV6_CM_MASK : 0) | ((idx & 2) ? EV6_IER_MASK : 0);
    s->ipr[EV6_IER_CM] = (s->ipr[EV6_IER_CM] & ~m) | (v & m);
    return;
  }
  uint32_t asn_i = (s->ipr[EV6_PCTX] >> 39) & 0xff;
  switch(idx)
    {
    case EV6_EXC_ADDR: /* read-only : written by hardware on exceptions */
    case EV6_EXC_SUM:
    case EV6_MM_STAT:
      return;
    case EV6_I_CTL:
      s->ipr[idx] = v;
      sync_shadow(s);
      return;
    case EV6_ITB_TAG:
      s->itb_tag = v;
      return;
    case EV6_ITB_PTE:
      s->itb.fill(s->itb_tag, v, asn_i, true);
      return;
    case EV6_ITB_IAP:
      s->itb.iap();
      return;
    case EV6_ITB_IA:
      s->itb.ia(false);
      return;
    case EV6_ITB_IS:
      s->itb.is(v, asn_i);
      return;
    case EV6_DTB_TAG0:
      s->dtb_tag[0] = v;
      return;
    case EV6_DTB_TAG1:
      s->dtb_tag[1] = v;
      return;
    case EV6_DTB_PTE0:
      if(g_tbdbg) {
	tb_note(s, 0, s->dtb_tag[0], (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff, &s->dtb[0]);
      }
      s->dtb[0].fill(s->dtb_tag[0], v, (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff, false);
      return;
    case EV6_DTB_PTE1:
      if(g_tbdbg) {
	tb_note(s, 1, s->dtb_tag[1], (s->ipr[EV6_DTB_ASN1] >> 56) & 0xff, &s->dtb[s->dtb_unified ? 0 : 1]);
      }
      s->dtb[s->dtb_unified ? 0 : 1].fill(s->dtb_tag[1], v, (s->ipr[EV6_DTB_ASN1] >> 56) & 0xff, false);
      return;
    case EV6_DTB_IS0:
      if(g_tbdbg) {
	tb_note(s, 2, v, (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff, nullptr);
      }
      s->dtb[0].is(v, (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff);
      return;
    case EV6_DTB_IS1:
      if(g_tbdbg) {
	tb_note(s, 3, v, (s->ipr[EV6_DTB_ASN1] >> 56) & 0xff, nullptr);
      }
      /* --es40-tb keeps one DTB : IS1 then acts on that copy */
      s->dtb[s->dtb_unified ? 0 : 1].is(v, (s->ipr[EV6_DTB_ASN1] >> 56) & 0xff);
      return;
    case EV6_DTB_IAP:
      if(g_tbdbg) {
	tb_note(s, 5, 0, 0, nullptr);
      }
      s->dtb[0].iap();
      s->dtb[1].iap();
      return;
    case EV6_DTB_IA:
      if(g_tbdbg) {
	tb_note(s, 4, 0, 0, nullptr);
      }
      s->dtb[0].ia(true);
      s->dtb[1].ia(true);
      return;
    case EV6_HW_INT_CLR: /* W1C : PC[30:29], CR[31], SL[32] - those sources are not modelled */
      return;
    case EV6_SIRR:     /* SIR[28:14] */
      s->ipr[idx] = v & 0x1fffc000UL;
      return;
    case EV6_IC_FLUSH:
      s->icache.flush();
      return;
    case EV6_IC_FLUSH_ASM:
      s->icache.flush_asm0();
      return;
    case EV6_I_STAT:   /* W1C */
    case EV6_DC_STAT:
      s->ipr[idx] &= ~v;
      return;
    case EV6_CC:       /* writes the offset half only */
      s->ipr[EV6_CC] = v & 0xffffffff00000000UL;
      return;
    case EV6_CC_CTL:   /* CC[31:4] <- value, [32] enable */
      s->cc_base = v & 0xfffffff0UL;
      s->cc_icnt0 = s->icnt;
      s->cc_ena = (v >> 32) & 1;
      s->ipr[idx] = v;
      return;
    default:
      s->ipr[idx] = v;
      return;
    }
}

/* exception entry (HRM 6.8.2) : EXC_ADDR <- faulting pc | old palmode,
 * enter palmode at PAL_BASE + off.  returns the new pc. */
/* TB-miss PAL entries, for sizing the TBs (alpha_iss --tb-entries) */
uint64_t g_n_itb_miss = 0, g_n_dtb_miss = 0;

static uint64_t enter_pal(alpha_state_t *s, uint64_t pc, uint64_t off) {
  if(off == PAL_ITB_MISS) {
    ++g_n_itb_miss;
  }
  else if((off == PAL_DTBM_SINGLE) || (off == PAL_DTBM_DOUBLE_3) || (off == PAL_DTBM_DOUBLE_4)) {
    ++g_n_dtb_miss;
  }
  /* a delivered trap or interrupt force-fails a pending STx_C (the
   * force-fail lock state of HRM D.23, Restriction 27); the transparent
   * TB-miss flows leave the lock alone, as the reference does */
  if((off != PAL_DTBM_SINGLE) && (off != PAL_DTBM_DOUBLE_3) &&
     (off != PAL_DTBM_DOUBLE_4) && (off != PAL_ITB_MISS)) {
    s->lock_valid = false;
  }
  s->ipr[EV6_EXC_ADDR] = (pc & ~3UL) | (s->palmode ? 1 : 0);
  s->palmode = true;
  sync_shadow(s);
  return (s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) + off;
}

/* RTL co-sim : the RTL took a trap the ISS would not have (an ITB miss
 * after a speculative fetch evicted the line the ISS's Icache still
 * holds - TB misses are implementation dependent).  enter PAL at the
 * same vector so both run the same handler and fill the same entries */
void alpha_force_trap(alpha_state_t *s, uint64_t off) {
  s->pc = enter_pal(s, s->pc, off);
}

/* ---------------------------------------------------------------
 * board mode : the 21264 memory system (21264/EV67 HRM ch5).
 * ------------------------------------------------------------- */

static const uint64_t EV6_PA_MASK = (1UL << 44) - 1;

/* hw_ld / data-stream access flavours */
enum {
  DX_WRITE = 1,
  DX_ALT   = 2,   /* hw_ld/st /a : DTB_ALTMODE supplies the mode */
  DX_VPTE  = 4,   /* hw_ld type 010 : kernel mode, double-miss on a miss */
  DX_WRCHK = 8,   /* hw_ld /w : also check write permission */
  DX_PREFETCH = 16, /* load to R31/F31 : translate (may fault), no access */
};

/* VA_FORM / IVA_FORM (HRM 5.1.5) from a VPTB and the VA_48 / VA_FORM_32
 * mode bits */
static uint64_t ev6_va_form(uint64_t vptb, bool va48, bool form32, uint64_t va) {
  if(form32) {
    return (vptb & 0xffffffffc0000000UL) | ((va >> 10) & 0x00000000003ffff8UL);
  }
  if(va48) {
    return (vptb & 0xfffff80000000000UL) | ((va >> 10) & 0x0000003ffffffff8UL) |
      (((va >> 10) & 0x0000002000000000UL) * 0x3eUL);
  }
  return (vptb & 0xfffffffe00000000UL) | ((va >> 10) & 0x00000001fffffff8UL);
}

static bool ev6_canonical(uint64_t va, bool va48) {
  int b = va48 ? 47 : 42;
  int64_t x = static_cast<int64_t>(va << (63 - b)) >> (63 - b);
  return static_cast<uint64_t>(x) == va;
}

/* superpage match (HRM 5.3.9), shared by I_CTL[SPE] and M_CTL[SPE] */
static bool ev6_superpage(uint32_t spe, uint64_t va, uint64_t *pa) {
  if((spe & 4) && ((va & 0x0000c00000000000UL) == 0x0000800000000000UL)) {
    *pa = va & 0x00000fffffffffffUL;          /* VA[43:0] */
    return true;
  }
  if((spe & 2) && ((va & 0x0000fe0000000000UL) == 0x0000fc0000000000UL)) {
    *pa = (va & 0x000001ffffffffffUL) |        /* VA[40:0], bit 40 sign-extended */
      ((va & 0x0000010000000000UL) ? 0x00000e0000000000UL : 0);
    return true;
  }
  if((spe & 1) && ((va & 0x0000ffffc0000000UL) == 0x0000ffff80000000UL)) {
    *pa = va & 0x000000003fffffffUL;          /* VA[29:0] */
    return true;
  }
  return false;
}

/* D-stream fault : latch VA / MM_STAT / EXC_SUM and throw to PAL */
[[noreturn]] static void ev6_dfault(alpha_state_t *s, uint64_t va, int flags,
				    uint64_t mm_bits, uint64_t off) {
  uint32_t op = s->cur_ins >> 26;
  if((op == 0x1b) || (op == 0x1f)) {
    op -= 0x18;   /* MM_STAT shows hw_ld as 3, hw_st as 7 */
  }
  s->ipr[EV6_VA] = va;
  s->va_form_va = va;
  s->ipr[EV6_MM_STAT] = (static_cast<uint64_t>(op & 0x3f) << 4) | mm_bits |
    ((flags & DX_WRITE) ? 1 : 0);
  s->ipr[EV6_EXC_SUM] = static_cast<uint64_t>((s->cur_ins >> 21) & 31) << 8;
  throw ev6_trap_t{off};
}

/* D-stream virtual -> physical (HRM 5.3) */
static uint64_t ev6_dxlate(alpha_state_t *s, uint64_t va, int flags) {
  if(s->dtb_identity) {
    return va;
  }
  uint32_t mode = (flags & DX_VPTE) ? 0 :
    (flags & DX_ALT) ? (s->ipr[EV6_DTB_ALTMODE] & 3) : ev6_cm(s);
  bool va48 = (s->ipr[EV6_VA_CTL] >> 1) & 1;
  if(!ev6_canonical(va, va48)) {
    ev6_dfault(s, va, flags, 2, PAL_DFAULT);   /* sign-extension check : ACV */
  }
  uint64_t pa;
  if(ev6_superpage((s->ipr[EV6_M_CTL] >> 1) & 7, va, &pa)) {
    if(mode != 0) {
      ev6_dfault(s, va, flags, 2, PAL_DFAULT);  /* superpages are kernel-only */
    }
    return pa;
  }
  uint32_t asn = (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff;
  int i = s->dtb[0].lookup(va, asn);
  if(i < 0) {
    if(flags & DX_VPTE) {
      /* LD_VPTE miss : VA and MM_STAT are not updated (HRM 5.3.8),
       * I_CTL[VA_48] picks the double-miss entry */
      s->va_form_va = va;
      s->ipr[EV6_EXC_SUM] = static_cast<uint64_t>((s->cur_ins >> 21) & 31) << 8;
      throw ev6_trap_t{((s->ipr[EV6_I_CTL] >> 15) & 1) ? static_cast<uint64_t>(PAL_DTBM_DOUBLE_4)
		       : static_cast<uint64_t>(PAL_DTBM_DOUBLE_3)};
    }
    ev6_dfault(s, va, flags, 0, PAL_DTBM_SINGLE);
  }
  const ev6_tbe_t &x = s->dtb[0].e[i];
  bool rd_ok = (x.re >> mode) & 1;
  bool wr_ok = (x.we >> mode) & 1;
  bool wr = (flags & (DX_WRITE | DX_WRCHK)) != 0;
  if(((flags & DX_WRITE) == 0) && !rd_ok) {
    ev6_dfault(s, va, flags, 2, PAL_DFAULT);
  }
  if(wr && !wr_ok) {
    ev6_dfault(s, va, flags, 2, PAL_DFAULT);
  }
  uint64_t fo_bits = 0;
  if(((flags & DX_WRITE) == 0) && (x.fo & 1)) {
    fo_bits |= 4;   /* FOR */
  }
  if(wr && (x.fo & 2)) {
    fo_bits |= 8;   /* FOW */
  }
  if(fo_bits) {
    ev6_dfault(s, va, flags, fo_bits, PAL_DFAULT);
  }
  return s->dtb[0].pa(i, va);
}

/* fast_iss.cc soft-TLB refill : the PA a normal load (write = false) or
 * store to va would use, WITHOUT side effects - false if ev6_dxlate would
 * trap.  mirrors ev6_dxlate for flags 0 / DX_WRITE; keep the two in step.
 * the caller then runs the instruction through execAlpha, which raises
 * the fault with the IPR updates. */
bool ev6_dxlate_probe(alpha_state_t *s, uint64_t va, bool write, uint64_t *pa) {
  if(s->dtb_identity) {
    *pa = va;
    return true;
  }
  uint32_t mode = ev6_cm(s);
  bool va48 = (s->ipr[EV6_VA_CTL] >> 1) & 1;
  if(!ev6_canonical(va, va48)) {
    return false;
  }
  if(ev6_superpage((s->ipr[EV6_M_CTL] >> 1) & 7, va, pa)) {
    return mode == 0;
  }
  uint32_t asn = (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff;
  int i = s->dtb[0].lookup(va, asn);
  if(i < 0) {
    return false;
  }
  const ev6_tbe_t &x = s->dtb[0].e[i];
  if(write) {
    if((((x.we >> mode) & 1) == 0) || (x.fo & 2)) {
      return false;
    }
  }
  else if((((x.re >> mode) & 1) == 0) || (x.fo & 1)) {
    return false;
  }
  *pa = s->dtb[0].pa(i, va);
  return true;
}

/* fast_iss.cc : the interrupt request execAlpha tests at each boundary */
uint64_t alpha_isum(const alpha_state_t *s) {
  return ev6_isum(s);
}

/* fast_iss.cc : CALL_PAL / hw_ret change palmode */
void alpha_sync_shadow(alpha_state_t *s) {
  sync_shadow(s);
}

/* I-stream virtual -> physical, outside palmode (HRM 5.2).  *kesu and
 * *asm_ get the access-check bits and ASM the Icache keeps for the block */
static uint64_t ev6_ixlate(alpha_state_t *s, uint64_t pc, uint8_t *kesu, bool *asm_) {
  bool va48 = (s->ipr[EV6_I_CTL] >> 15) & 1;
  uint32_t mode = ev6_cm(s);
  if(!ev6_canonical(pc, va48)) {
    s->ipr[EV6_EXC_SUM] = 0;
    throw ev6_trap_t{PAL_IACV};
  }
  uint64_t pa;
  if(ev6_superpage((s->ipr[EV6_I_CTL] >> 3) & 7, pc, &pa)) {
    if(mode != 0) {
      s->ipr[EV6_EXC_SUM] = 0;
      throw ev6_trap_t{PAL_IACV};
    }
    *kesu = 1;     /* superpages are kernel-only ... */
    *asm_ = true;  /* ... and not per-address-space */
    return pa;
  }
  uint32_t asn = (s->ipr[EV6_PCTX] >> 39) & 0xff;
  int i = s->itb.lookup(pc, asn);
  if(i < 0) {
    throw ev6_trap_t{PAL_ITB_MISS};
  }
  if(((s->itb.e[i].re >> mode) & 1) == 0) {
    s->ipr[EV6_EXC_SUM] = 0;
    throw ev6_trap_t{PAL_IACV};
  }
  *kesu = s->itb.e[i].re;
  *asm_ = s->itb.e[i].asm_;
  return s->itb.pa(i, pc);
}

static uint64_t ev6_phys_read(alpha_state_t *s, uint64_t pa, int bytes);

/* instruction fetch through the Icache (ev6_icache.hh).  a hit needs no
 * translation; a miss translates (palmode : physical) and fills the
 * 64-byte block from RAM.  Istream from I/O space is UNDEFINED (HRM
 * 2.1.x) - read it uncached, as ES40-Emu does. */
static uint32_t ev6_fetch(alpha_state_t *s, uint64_t pc) {
  bool pal = s->palmode;
  uint32_t asn = (s->ipr[EV6_PCTX] >> 39) & 0xff;
  ev6_icache_t &ic = s->icache;
  int st = ev6_icache_t::set_of(pc);
  int w = ic.probe(pc, pal, asn);
  if(w >= 0) {
    const ev6_icache_t::line_t &x = ic.l[st][w];
    if(!pal && (((x.kesu >> ev6_cm(s)) & 1) == 0)) {
      s->ipr[EV6_EXC_SUM] = 0;
      throw ev6_trap_t{PAL_IACV};
    }
    ic.touch(st, w);
    return x.data[(pc >> 2) & 15];
  }
  uint8_t kesu = 0xf;
  bool asm_ = true;   /* PAL blocks : physical, global */
  uint64_t pa = pal ? pc : ev6_ixlate(s, pc, &kesu, &asm_);
  uint64_t line_pa = (pa & EV6_PA_MASK) & ~63UL;
  if(line_pa + 64 > s->ram_size) {
    return ev6_phys_read(s, pa, 4);
  }
  ev6_icache_t::line_t &x = ic.victim(pc);
  x.valid = true;
  x.pal = pal;
  x.asm_ = asm_;
  x.asn = asn;
  x.kesu = kesu;
  x.tag = ev6_icache_t::tag_of(pc);
  memcpy(x.data, s->mem + line_pa, 64);
  return x.data[(pc >> 2) & 15];
}

/* alpha_iss --retiretrace : the physical address of the instruction at pc.
 * palmode fetch is physical; otherwise the I-stream superpage, else the ITB
 * entry (lookup is const).  the Icache is virtually tagged and outlives its
 * ITB entry, so a hit can find no translation : fall back to the virtual pc
 * then (the analyzer keys blocks by this address, and a VA never collides
 * with RAM PAs below ram_size in practice).  user / system mode : flat or
 * xlate(). */
uint64_t alpha_trace_ipa(const alpha_state_t *s, uint64_t pc) {
  if(!s->board_mode) {
    return s->xlate(pc);
  }
  if(s->palmode) {
    return pc & EV6_PA_MASK;
  }
  uint64_t pa;
  if(ev6_superpage((s->ipr[EV6_I_CTL] >> 3) & 7, pc, &pa)) {
    return pa;
  }
  int i = s->itb.lookup(pc, (s->ipr[EV6_PCTX] >> 39) & 0xff);
  return (i < 0) ? pc : s->itb.pa(i, pc);
}

/* physical access : RAM below ram_size, everything else is the board */
static uint64_t ev6_phys_read(alpha_state_t *s, uint64_t pa, int bytes) {
  pa &= EV6_PA_MASK;
  if(pa + bytes <= s->ram_size) {
    switch(bytes)
      {
      case 1: return s->mem[pa];
      case 2: return *reinterpret_cast<uint16_t*>(s->mem + pa);
      case 4: return *reinterpret_cast<uint32_t*>(s->mem + pa);
      default: return *reinterpret_cast<uint64_t*>(s->mem + pa);
      }
  }
  return s->board->io_read(pa, bytes);
}

static void ev6_phys_write(alpha_state_t *s, uint64_t pa, uint64_t v, int bytes) {
  pa &= EV6_PA_MASK;
  if(pa + bytes <= s->ram_size) {
    switch(bytes)
      {
      case 1: s->mem[pa] = v; break;
      case 2: *reinterpret_cast<uint16_t*>(s->mem + pa) = v; break;
      case 4: *reinterpret_cast<uint32_t*>(s->mem + pa) = v; break;
      default: *reinterpret_cast<uint64_t*>(s->mem + pa) = v; break;
      }
    return;
  }
  s->board->io_write(pa, v, bytes);
}

/* normal loads / stores in board mode : alignment (HRM 4.x : UNALIGN
 * entry, VA / MM_STAT / EXC_SUM like a DTB miss), translation, access */
uint64_t ev6_load(alpha_state_t *s, uint64_t va, int bytes) {
  if(va & (bytes - 1)) {
    ev6_dfault(s, va, 0, 0, PAL_UNALIGN);
  }
  return ev6_phys_read(s, ev6_dxlate(s, va, 0), bytes);
}

void ev6_store(alpha_state_t *s, uint64_t va, uint64_t v, int bytes) {
  if(va & (bytes - 1)) {
    ev6_dfault(s, va, DX_WRITE, 0, PAL_UNALIGN);
  }
  s->last_store_pa = ev6_dxlate(s, va, DX_WRITE) & EV6_PA_MASK;
  ev6_phys_write(s, s->last_store_pa, v, bytes);
}

/* load to R31 / F31 : a prefetch.  translates and may fault (HRM 2.6 :
 * PAL dismisses those), never touches I/O (the prefetch is converted to
 * memory space) and has no result */
static void ev6_prefetch(alpha_state_t *s, uint64_t va, int bytes) {
  if(s->prefetch_nop) {
    return;
  }
  if(va & (bytes - 1)) {
    ev6_dfault(s, va, 0, 0, PAL_UNALIGN);
  }
  (void)ev6_dxlate(s, va, DX_PREFETCH);
}

/* board mode : an opcode the ISS does not implement is fatal (an ISS
 * gap must not masquerade as a guest OPCDEC); only the architecturally
 * reserved opcodes vector to OPCDEC.  MVI is deliberately absent
 * (AMASK bit 8 clear) so its functions OPCDEC too. */
static bool is_reserved_opcode(uint32_t raw, bool hw_legal) {
  uint32_t op = raw >> 26;
  if((op >= 0x01) && (op <= 0x07)) {
    return true;
  }
  if(((op == 0x19) || (op == 0x1b) || (op == 0x1d) || (op == 0x1e) || (op == 0x1f)) && !hw_legal) {
    return true;
  }
  if(op == 0x1c) {
    uint32_t f = (raw >> 5) & 0x7f;
    return (f >= 0x31) && (f <= 0x3f) && (f != 0x32) && (f != 0x33);  /* MVI */
  }
  return false;
}

/* FP-register instructions : FEN-trapped when PCTX[FPE] is clear.
 * FNOP (CPYS F31,F31,F31) is not : ARM A.4.4.1 "These generate no
 * exceptions", and Linux >= 6.x runs memmove's fnop padding with FEN
 * clear in early boot (head.S swpctx to the init PCB, flags 0) */
static bool ev6_is_fp(uint32_t raw) {
  uint32_t op = raw >> 26;
  if(raw == 0x5fff041fu) {
    return false;
  }
  if(((op >= 0x14) && (op <= 0x17)) || ((op >= 0x20) && (op <= 0x27))) {
    return true;
  }
  if((op >= 0x31) && (op <= 0x37) && (op != 0x34)) {
    return true;
  }
  return (op == 0x1c) && ((((raw >> 5) & 0x7f) == 0x70) || (((raw >> 5) & 0x7f) == 0x78));
}

/* ---------------------------------------------------------------
 * board mode : IEEE exceptions as the 21264 reports them (HRM 6.7.1,
 * 5.2.13, A.11).  the FPCR status bits are set with PALcode assistance :
 * an exception whose FPCR status bit is clear, or whose trap the
 * instruction enables (and /S + FPCR disable do not suppress), takes the
 * precise ARITH trap with the result written and EXC_ADDR at the
 * instruction.  EXC_SUM gets SET_x <47:42> for the newly seen exceptions,
 * the trap bits <6:1>, SWC <0> for /S and the destination in REG.
 * ------------------------------------------------------------- */
enum {
  FX_INV = 0x02, FX_DZE = 0x04, FX_OVF = 0x08, FX_UNF = 0x10, FX_INE = 0x20, FX_IOV = 0x40,
};
static const uint64_t FPCR_DNZ  = 1UL << 48;
static const uint64_t FPCR_INVD = 1UL << 49;
static const uint64_t FPCR_DZED = 1UL << 50;
static const uint64_t FPCR_OVFD = 1UL << 51;
static const uint64_t FPCR_UNFD = 1UL << 61;
static const uint64_t FPCR_INED = 1UL << 62;

/* FPCR as the 21264 holds it (HRM Table 2-14) : <47:0> reserved, SUM <63>
 * is the OR of the exception bits <57:52> and not directly writable */
static uint64_t ev6_fpcr(const alpha_state_t *s, uint64_t v) {
  /* --es40-fpcr : the reference also keeps <47> (DNOD, not on the 21264) */
  v &= s->fpcr_hw_sticky ? 0x7fff800000000000UL : 0x7fff000000000000UL;
  if(v & 0x03f0000000000000UL) {
    v |= 1UL << 63;
  }
  return v;
}

static uint32_t sf_to_fx(uint_fast8_t f) {
  uint32_t x = 0;
  if(f & softfloat_flag_invalid) {
    x |= FX_INV;
  }
  if(f & softfloat_flag_infinite) {
    x |= FX_DZE;
  }
  if(f & softfloat_flag_overflow) {
    x |= FX_OVF;
  }
  if(f & softfloat_flag_underflow) {
    x |= FX_UNF;
  }
  if(f & softfloat_flag_inexact) {
    x |= FX_INE;
  }
  return x;
}

static bool fp_is_denorm(uint64_t b) {
  return (((b >> 52) & 0x7ff) == 0) && ((b & 0x000fffffffffffffUL) != 0);
}

/* operand check (A.11) : a denormal input traps INV, unmaskably, unless
 * FPCR[DNZ] reads it as a signed zero */
static uint64_t ev6_fp_input(const alpha_state_t *s, uint64_t b, uint32_t *unmasked) {
  if(fp_is_denorm(b)) {
    if(s->fpcr & FPCR_DNZ) {
      return b & (1UL << 63);
    }
    *unmasked |= FX_INV;
  }
  return b;
}

/* a T result the 21264 does not produce : no denormals, underflow gives
 * a signed zero (A.11; UNDZ does not change it) */
static uint64_t ev6_fp_tiny_t(uint64_t r, uint32_t *exc) {
  if(fp_is_denorm(r) || (*exc & FX_UNF)) {
    *exc |= FX_UNF;
    return r & (1UL << 63);
  }
  return r;
}
static float32_t ev6_fp_tiny_s(float32_t r, uint32_t *exc) {
  if((((r.v >> 23) & 0xff) == 0) && ((r.v & 0x7fffff) != 0)) {
    *exc |= FX_UNF;
  }
  if(*exc & FX_UNF) {
    r.v &= 0x80000000U;
  }
  return r;
}

/* the trap decision, after the result is written */
static void ev6_fp_check(alpha_state_t *s, uint32_t func, uint32_t rc, uint32_t exc, uint32_t unmasked) {
  exc |= unmasked;
  if(exc == 0) {
    return;
  }
  bool sw = (func & 0x400) != 0;
  uint32_t en = FX_INV | FX_DZE | FX_OVF;
  if(func & 0x100) {
    en |= FX_UNF | FX_IOV;   /* /U, or /V on a convert to integer */
  }
  if(func & 0x200) {
    en |= FX_INE;            /* /SUI */
  }
  uint32_t trap = exc & en;
  if(sw) {
    uint64_t f = s->fpcr;
    uint32_t dis = ((f & FPCR_INVD) ? FX_INV : 0) | ((f & FPCR_DZED) ? FX_DZE : 0) |
      ((f & FPCR_OVFD) ? FX_OVF : 0) | ((f & FPCR_UNFD) ? FX_UNF : 0) | ((f & FPCR_INED) ? FX_INE : 0);
    trap &= ~dis;
  }
  trap |= unmasked;
  uint32_t fresh = exc & ~static_cast<uint32_t>((s->fpcr >> 51) & 0x7e);
  if(s->fpcr_hw_sticky) {
    s->fpcr = ev6_fpcr(s, s->fpcr | (static_cast<uint64_t>(exc) << 51));   /* HRM 6.7.1 : on the 21264 PAL sets these */
  }
  uint64_t sum = (static_cast<uint64_t>(fresh) << 41) | trap;
  if(sum == 0) {
    return;
  }
  if(sum & (1UL << 47)) {
    sum |= 0xffff000000000000UL;   /* <63:48> sign-extend SET_IOV */
  }
  s->ipr[EV6_EXC_SUM] = sum | (sw ? 1 : 0) | (static_cast<uint64_t>(rc & 31) << 8);
  throw ev6_trap_t{PAL_ARITH};
}

/* board mode : integer overflow (addl/v, addq/v, subl/v, subq/v, mull/v,
 * mulq/v) takes the ARITH trap after Rc is written (ARM 4.4), as ES40-Emu
 * reports it on the 21264 : EXC_SUM = IOV <6> | integer destination <7> |
 * REG <12:8>, the rest cleared */
static void ev6_int_overflow(alpha_state_t *s, uint32_t rc) {
  if(s->board_mode) {
    s->ipr[EV6_EXC_SUM] = 0x40 | 0x80 | (static_cast<uint64_t>(rc & 31) << 8);
    throw ev6_trap_t{PAL_ARITH};
  }
}

/* CVTTQ out of range : the low 64 bits of the integer (ARM 4.10) */
static uint64_t cvttq_wrap(uint64_t b) {
  int32_t e = static_cast<int32_t>((b >> 52) & 0x7ff) - 1075;   /* value = mant * 2^e */
  uint64_t mant = (b & 0x000fffffffffffffUL) | (1UL << 52);
  uint64_t v = (e >= 64) ? 0 : (mant << e);
  return (b >> 63) ? (0 - v) : v;
}

static void exec_body(alpha_state_t *s, alpha_t m, uint64_t pc, uint64_t &npc);

void execAlpha(alpha_state_t *s) {
  alpha_t m;
  uint64_t pc = s->pc;
  uint64_t npc = pc + 4;
  bool retired = true;
  s->last_pc = pc;
  s->did_rpcc = false;
  s->did_isum = false;
  if(s->board_mode) {
    if(s->pre_hook) {
      s->pre_hook(s);
    }
    /* interrupts are taken between instructions outside palmode
     * (ES40-Emu Ev68Interrupt::service) : EXC_ADDR = this pc, which
     * then executes after the handler's hw_ret */
    if(!s->palmode && (ev6_isum(s) != 0)) {
      s->pc = enter_pal(s, pc, PAL_INTERRUPT);
      return;
    }
    /* palmode fetch is physical; otherwise ITB / superpage, and a
     * fetch fault enters PAL with EXC_ADDR = this pc */
    try {
      m.raw = ev6_fetch(s, pc);
    }
    catch(ev6_trap_t &t) {
      s->pc = enter_pal(s, pc, t.off);
      return;
    }
    if(s->fetch_hook) {
      s->fetch_hook(s, m.raw);
    }
  }
  else {
    m.raw = s->load32(pc);
  }
  s->cur_ins = m.raw;
  if(s->exec_hook) {
    s->exec_hook(s, pc, m.raw);
  }

  if(g_trace) {
    fprintf(stderr, "%lx : %08x\n", pc, m.raw);
  }

  if(s->board_mode) {
    try {
      if(ev6_is_fp(m.raw)) {
	if((s->ipr[EV6_PCTX] & 4) == 0) {
	  throw ev6_trap_t{PAL_FEN};
	}
	/* EXC_SUM is defined only in the handler's first fetch block (HRM
	 * 5.2.13); elsewhere we follow the reference, which zeroes it as
	 * each enabled FP instruction starts.  the 21264 OSF PAL reads it
	 * outside a handler. */
	s->ipr[EV6_EXC_SUM] = 0;
      }
      exec_body(s, m, pc, npc);
    }
    catch(ev6_trap_t &t) {
      npc = enter_pal(s, pc, t.off);
      retired = false;
    }
  }
  else {
    exec_body(s, m, pc, npc);
  }
  s->gpr[31] = 0;
  if(retired && s->retire_hook) {
    s->retire_hook(s);
  }
  s->icnt++;
  s->pc = npc;
}

static void exec_body(alpha_state_t *s, alpha_t m, uint64_t pc, uint64_t &npc) {
  uint32_t opcode = m.raw >> 26;
  switch(opcode)
    {
    case 0x00: /* CALL_PAL */
      /* system mode : service in C (PAL-in-C) */
      if(s->system_mode) {
	handle_pal_call(s, m.p.func);
	break;
      }
      /* 0xb0 is the substrate's own console / co-sim transport (the
       * manual's putc console-service role), not a guest-visible PAL
       * call - it stays inline even under real PAL dispatch. */
      if(s->pal_loaded && (m.p.func != 0xb0)) {
	/* real dispatch (HRM 6.8.1).  OPCDEC for func 0x40-0x7f, > 0xbf,
	 * or privileged (< 0x40) outside kernel mode.  otherwise the
	 * linkage register - PALshadow R23 - gets the next pc with bit0
	 * = old palmode, and fetch goes to PAL_BASE[43:15] | 0x2000 |
	 * func<7> << 12 | func<5:0> << 6.  CALL_PAL does not touch
	 * EXC_ADDR. */
	uint32_t func = m.p.func;
	if(((func >= 0x40) && (func <= 0x7f)) || (func > 0xbf) || ((func < 0x40) && (ev6_cm(s) != 0))) {
	  npc = enter_pal(s, pc, PAL_OPCDEC);
	  break;
	}
	uint64_t link = npc | (s->palmode ? 1 : 0);
	s->palmode = true;
	sync_shadow(s);
	if(s->shadow_active) {
	  s->gpr[23] = link;
	}
	else {
	  s->shadow[7] = link;
	}
	npc = (s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) | 0x2000 |
	  ((func & 0x80) ? 0x1000 : 0) | ((func & 0x3f) << 6);
	break;
      }
      switch(m.p.func)
	{
	case 0x00: /* halt */
	  s->brk = 1;
	  break;
	case 0x83: /* callsys */
	  handle_callsys(s);
	  break;
	case 0x86: /* imb */
	  break;
	case 0x9e: /* rdunique */
	  s->gpr[0] = s->unique;
	  break;
	case 0x9f: /* wrunique */
	  s->unique = s->gpr[16];
	  break;
	case 0xb0: /* htif escape (co-sim convention) */
	  handle_htif_monitor(s);
	  break;
	default:
	  fprintf(stderr, "alpha_interp: unimplemented call_pal %x at pc %lx\n",
		  m.p.func, pc);
	  exit(-1);
	}
      break;

    case 0x19: /* hw_mfpr (HRM 6.4.4) : Ra <- IPR[index], index = [15:8] */
      if(!hw_ok(s)) {
	goto opcdec;
      }
      s->gpr[m.m.ra] = ipr_read(s, (m.raw >> 8) & 0xff);
      if(((m.raw >> 8) & 0xff) == EV6_ISUM) {
	s->did_isum = true;
	s->isum_ra = m.m.ra;
      }
      break;
    case 0x1d: /* hw_mtpr (HRM 6.4.4) : IPR[index] <- Rb (NOT Ra on EV6) */
      if(!hw_ok(s)) {
	goto opcdec;
      }
      ipr_write(s, (m.raw >> 8) & 0xff, s->gpr[m.m.rb]);
      break;
    case 0x1b: { /* hw_ld (HRM 6.4.1) : type [15:13], len [12] (1 = quad),
		  * 12-bit signed byte disp.  no alignment traps.  physical
		  * types bypass translation; virtual types go through the
		  * normal xlate (no TB yet - access checks arrive with the
		  * TB in phase 1).  type 001 = physical load-locked. */
      if(!hw_ok(s)) {
	goto opcdec;
      }
      uint32_t type = (m.raw >> 13) & 7;
      bool qw = (m.raw >> 12) & 1;
      int64_t disp = (static_cast<int64_t>(m.raw & 0xfff) << 52) >> 52;
      uint64_t ea = (s->gpr[m.m.rb] + disp) & ~(qw ? 7UL : 3UL);
      if(s->board_mode) {
	/* 000 phys, 001 phys/lock, 010 vpte, 100 virt, 101 virt/wrchk,
	 * 110 virt/alt, 111 virt/wrchk/alt; 011 is reserved */
	static const int k_ld_flags[8] = {0, 0, DX_VPTE, -1, 0, DX_WRCHK, DX_ALT, DX_WRCHK | DX_ALT};
	if(k_ld_flags[type] < 0) {
	  goto report_unimplemented;
	}
	uint64_t pa = (type <= 1) ? ea : ev6_dxlate(s, ea, k_ld_flags[type]);
	if(type == 1) {
	  s->lock_valid = true;
	  s->lock_addr = pa & ~63UL;
	}
	uint64_t v = ev6_phys_read(s, pa, qw ? 8 : 4);
	s->gpr[m.m.ra] = qw ? v : sext32(v);
	break;
      }
      uint64_t pa = (type <= 1) ? ea : s->xlate(ea);
      if(type == 1) {
	s->lock_valid = true;
	s->lock_addr = pa;
      }
      s->gpr[m.m.ra] = qw ? s->phys_load64(pa) : sext32(s->phys_load32(pa));
      break;
    }
    case 0x1f: { /* hw_st (HRM 6.4.2) : same layout; type 001 =
		  * physical store-conditional, lock flag returned in Ra */
      if(!hw_ok(s)) {
	goto opcdec;
      }
      uint32_t type = (m.raw >> 13) & 7;
      bool qw = (m.raw >> 12) & 1;
      int64_t disp = (static_cast<int64_t>(m.raw & 0xfff) << 52) >> 52;
      uint64_t ea = (s->gpr[m.m.rb] + disp) & ~(qw ? 7UL : 3UL);
      if(s->board_mode) {
	/* 000 phys, 001 phys/cond, 010 virt, 110 virt/alt; others reserved */
	if((type != 0) && (type != 1) && (type != 2) && (type != 6)) {
	  goto report_unimplemented;
	}
	uint64_t pa = (type <= 1) ? ea : ev6_dxlate(s, ea, DX_WRITE | ((type == 6) ? DX_ALT : 0));
	bool st_ok = true;
	if(type == 1) {
	  st_ok = s->lock_valid && (s->lock_addr == (pa & ~63UL));
	  s->lock_valid = false;
	}
	if(st_ok) {
	  if(s->log_store) {
	    s->log_store(pc, pa, s->gpr[m.m.ra]);   /* as stl / stq log it */
	  }
	  ev6_phys_write(s, pa, s->gpr[m.m.ra], qw ? 8 : 4);
	}
	if(type == 1) {
	  s->gpr[m.m.ra] = st_ok ? 1 : 0;
	}
	break;
      }
      uint64_t pa = (type <= 1) ? ea : s->xlate(ea);
      bool do_st = true;
      if(type == 1) {
	do_st = s->lock_valid && (s->lock_addr == pa);
	s->lock_valid = false;
      }
      if(do_st) {
	if(s->log_store) {
	  s->log_store(pc, pa, s->gpr[m.m.ra]);   /* as stl / stq log it */
	}
	if(qw) {
	  s->phys_store64(pa, s->gpr[m.m.ra]);
	}
	else {
	  s->phys_store32(pa, s->gpr[m.m.ra]);
	}
      }
      if(type == 1) {
	s->gpr[m.m.ra] = do_st ? 1 : 0;
      }
      break;
    }
    case 0x1e: /* hw_ret (HRM 6.4.3) : pc <- Rb & ~3, palmode <- Rb[0].
		* hint / stall bits are prediction hints only */
      if(!hw_ok(s)) {
	goto opcdec;
      }
      {
	uint64_t t = s->gpr[m.m.rb];
	npc = t & ~3UL;
	s->palmode = (t & 1) != 0;
	sync_shadow(s);
      }
      break;

    case 0x08: /* lda */
      s->gpr[m.m.ra] = s->gpr[m.m.rb] + sext16(m.m.disp);
      break;
    case 0x09: /* ldah */
      s->gpr[m.m.ra] = s->gpr[m.m.rb] + (sext16(m.m.disp) << 16);
      break;
    case 0x0a: /* ldbu (BWX) */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 1);
	break;
      }
      s->gpr[m.m.ra] = s->load8(s->gpr[m.m.rb] + sext16(m.m.disp));
      break;
    case 0x0b: /* ldq_u */
      if(s->board_mode && (m.m.ra == 31)) {
	break;   /* UNOP : retired without execution, no access (HRM Table 2-6) */
      }
      s->gpr[m.m.ra] = s->load64((s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL);
      break;
    case 0x0c: /* ldwu (BWX) */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 2);
	break;
      }
      s->gpr[m.m.ra] = s->load16(s->gpr[m.m.rb] + sext16(m.m.disp));
      break;
    /* stores log for the co-sim checker AFTER the access : in board mode an
     * access that traps (DTB miss, ...) throws out of store*() and must not be
     * logged - it is logged when it re-executes after the PAL handler */
    case 0x0d: /* stw (BWX) */
      s->store16(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), s->gpr[m.m.ra]);
      }
      break;
    case 0x0e: /* stb (BWX) */
      s->store8(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), s->gpr[m.m.ra]);
      }
      break;
    case 0x0f: /* stq_u */
      s->store64((s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL, s->gpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : ((s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL), s->gpr[m.m.ra]);
      }
      break;

    /* VAX F/G loads and stores : the PDP-11 word order (see the FLTV
     * debug stand-in below, NOT VALIDATED) */
    case 0x20: /* ldf */
      s->fpr[m.m.ra] = vax_ldf_map(s->load32(s->gpr[m.m.rb] + sext16(m.m.disp)));
      s->fpr[31] = 0;
      break;
    case 0x21: /* ldg */
      s->fpr[m.m.ra] = vax_wswap64(s->load64(s->gpr[m.m.rb] + sext16(m.m.disp)));
      s->fpr[31] = 0;
      break;
    case 0x24: /* stf */
      s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), vax_stf_map(s->fpr[m.m.ra]));
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), vax_stf_map(s->fpr[m.m.ra]));
      }
      break;
    case 0x25: /* stg */
      s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), vax_wswap64(s->fpr[m.m.ra]));
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), vax_wswap64(s->fpr[m.m.ra]));
      }
      break;

    case 0x22: /* lds : S memory single -> register format (expand) */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 4);
	break;
      }
      s->fpr[m.m.ra] = lds_map(s->load32(s->gpr[m.m.rb] + sext16(m.m.disp)));
      s->fpr[31] = 0;
      break;
    case 0x23: /* ldt */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 8);
	break;
      }
      s->fpr[m.m.ra] = s->load64(s->gpr[m.m.rb] + sext16(m.m.disp));
      s->fpr[31] = 0;
      break;
    case 0x26: /* sts : register format -> S memory single (narrow) */
      s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), sts_map(s->fpr[m.m.ra]));
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), sts_map(s->fpr[m.m.ra]));
      }
      break;
    case 0x27: /* stt */
      s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), s->fpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), s->fpr[m.m.ra]);
      }
      break;

    case 0x10: { /* INTA */
      int64_t rav = s->gpr[m.o.ra];
      int64_t rbv = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : s->gpr[m.o.rb];
      int64_t rc = 0;
      bool ovf = false;
      switch(m.o.func)
	{
	case 0x00: /* addl */
	  rc = sext32(rav + rbv);
	  break;
	case 0x40: /* addl/v : overflow of the longword sum */
	  rc = sext32(rav + rbv);
	  ovf = ((~(rav ^ rbv) & (rav ^ rc)) >> 31) & 1;
	  break;
	case 0x02: /* s4addl */
	  rc = sext32((rav << 2) + rbv);
	  break;
	case 0x09: /* subl */
	  rc = sext32(rav - rbv);
	  break;
	case 0x49: /* subl/v */
	  rc = sext32(rav - rbv);
	  ovf = (((rav ^ rbv) & (rav ^ rc)) >> 31) & 1;
	  break;
	case 0x0b: /* s4subl */
	  rc = sext32((rav << 2) - rbv);
	  break;
	case 0x0f: { /* cmpbge */
	  for(int i = 0; i < 8; i++) {
	    uint8_t ba = rav >> (8*i), bb = rbv >> (8*i);
	    if(ba >= bb) {
	      rc |= (1L << i);
	    }
	  }
	  break;
	}
	case 0x12: /* s8addl */
	  rc = sext32((rav << 3) + rbv);
	  break;
	case 0x1b: /* s8subl */
	  rc = sext32((rav << 3) - rbv);
	  break;
	case 0x1d: /* cmpult */
	  rc = (static_cast<uint64_t>(rav) < static_cast<uint64_t>(rbv)) ? 1 : 0;
	  break;
	case 0x20: /* addq */
	  rc = rav + rbv;
	  break;
	case 0x60: /* addq/v */
	  rc = static_cast<int64_t>(static_cast<uint64_t>(rav) + static_cast<uint64_t>(rbv));
	  ovf = ((~(rav ^ rbv) & (rav ^ rc)) >> 63) & 1;
	  break;
	case 0x22: /* s4addq */
	  rc = (rav << 2) + rbv;
	  break;
	case 0x29: /* subq */
	  rc = rav - rbv;
	  break;
	case 0x69: /* subq/v */
	  rc = static_cast<int64_t>(static_cast<uint64_t>(rav) - static_cast<uint64_t>(rbv));
	  ovf = (((rav ^ rbv) & (rav ^ rc)) >> 63) & 1;
	  break;
	case 0x2b: /* s4subq */
	  rc = (rav << 2) - rbv;
	  break;
	case 0x2d: /* cmpeq */
	  rc = (rav == rbv) ? 1 : 0;
	  break;
	case 0x32: /* s8addq */
	  rc = (rav << 3) + rbv;
	  break;
	case 0x3b: /* s8subq */
	  rc = (rav << 3) - rbv;
	  break;
	case 0x3d: /* cmpule */
	  rc = (static_cast<uint64_t>(rav) <= static_cast<uint64_t>(rbv)) ? 1 : 0;
	  break;
	case 0x4d: /* cmplt */
	  rc = (rav < rbv) ? 1 : 0;
	  break;
	case 0x6d: /* cmple */
	  rc = (rav <= rbv) ? 1 : 0;
	  break;
	default:
	  goto report_unimplemented;
	}
      s->gpr[m.o.rc] = rc;
      if(ovf) {
	ev6_int_overflow(s, m.o.rc);
      }
      break;
    }

    case 0x11: { /* INTL : logic + cmov */
      int64_t rav = s->gpr[m.o.ra];
      int64_t rbv = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : s->gpr[m.o.rb];
      switch(m.o.func)
	{
	case 0x00: /* and */
	  s->gpr[m.o.rc] = rav & rbv;
	  break;
	case 0x08: /* bic */
	  s->gpr[m.o.rc] = rav & ~rbv;
	  break;
	case 0x14: /* cmovlbs */
	  if(rav & 1) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x16: /* cmovlbc */
	  if((rav & 1) == 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x20: /* bis */
	  s->gpr[m.o.rc] = rav | rbv;
	  break;
	case 0x24: /* cmoveq */
	  if(rav == 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x26: /* cmovne */
	  if(rav != 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x28: /* ornot */
	  s->gpr[m.o.rc] = rav | ~rbv;
	  break;
	case 0x40: /* xor */
	  s->gpr[m.o.rc] = rav ^ rbv;
	  break;
	case 0x44: /* cmovlt */
	  if(rav < 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x46: /* cmovge */
	  if(rav >= 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x48: /* eqv */
	  s->gpr[m.o.rc] = rav ^ ~rbv;
	  break;
	case 0x61: /* amask : EV68 set minus MVI (PALCODE.md) - BWX(0) FIX(1) CIX(2)
		    * precise traps(9) prefetch-modify(12).  MVI(8) is reported
		    * absent : SRM->AlphaBIOS->NT ran with zero MVI under es40 */
	  s->gpr[m.o.rc] = rbv & ~0x1207L;
	  break;
	case 0x64: /* cmovle */
	  if(rav <= 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x66: /* cmovgt */
	  if(rav > 0) {
	    s->gpr[m.o.rc] = rbv;
	  }
	  break;
	case 0x6c: /* implver : 2 = EV6 family (21264 substrate) */
	  s->gpr[m.o.rc] = 2;
	  break;
	default:
	  goto report_unimplemented;
	}
      break;
    }

    case 0x12: { /* INTS : shifts + byte zapper */
      uint64_t rav = s->gpr[m.o.ra];
      uint64_t rbv = m.o.is_lit ? static_cast<uint64_t>(m.ol.lit) : static_cast<uint64_t>(s->gpr[m.o.rb]);
      uint32_t bn = rbv & 7;
      uint64_t rc = 0;
      switch(m.o.func)
	{
	case 0x02: /* mskbl */
	  rc = rav & ~byte_mask((0x01 << bn) & 0xff);
	  break;
	case 0x06: /* extbl */
	  rc = (rav >> (8*bn)) & byte_mask(0x01);
	  break;
	case 0x0b: /* insbl */
	  rc = (rav << (8*bn)) & byte_mask((0x01 << bn) & 0xff);
	  break;
	case 0x12: /* mskwl */
	  rc = rav & ~byte_mask((0x03 << bn) & 0xff);
	  break;
	case 0x16: /* extwl */
	  rc = (rav >> (8*bn)) & byte_mask(0x03);
	  break;
	case 0x1b: /* inswl */
	  rc = (rav << (8*bn)) & byte_mask((0x03 << bn) & 0xff);
	  break;
	case 0x22: /* mskll */
	  rc = rav & ~byte_mask((0x0f << bn) & 0xff);
	  break;
	case 0x26: /* extll */
	  rc = (rav >> (8*bn)) & byte_mask(0x0f);
	  break;
	case 0x2b: /* insll */
	  rc = (rav << (8*bn)) & byte_mask((0x0f << bn) & 0xff);
	  break;
	case 0x30: /* zap */
	  rc = rav & ~byte_mask(rbv & 0xff);
	  break;
	case 0x31: /* zapnot */
	  rc = rav & byte_mask(rbv & 0xff);
	  break;
	case 0x32: /* mskql */
	  rc = rav & ~byte_mask((0xff << bn) & 0xff);
	  break;
	case 0x34: /* srl */
	  rc = rav >> (rbv & 63);
	  break;
	case 0x36: /* extql */
	  rc = rav >> (8*bn);
	  break;
	case 0x39: /* sll */
	  rc = rav << (rbv & 63);
	  break;
	case 0x3b: /* insql */
	  rc = (rav << (8*bn)) & byte_mask((0xff << bn) & 0xff);
	  break;
	case 0x3c: /* sra */
	  rc = static_cast<int64_t>(rav) >> (rbv & 63);
	  break;
	case 0x52: /* mskwh */
	  rc = rav & ~byte_mask((0x03 << bn) >> 8);
	  break;
	case 0x57: /* inswh */
	  rc = (rav >> ((64 - 8*bn) & 63)) & byte_mask((0x03 << bn) >> 8);
	  break;
	case 0x5a: /* extwh */
	  rc = (rav << ((64 - 8*bn) & 63)) & byte_mask(0x03);
	  break;
	case 0x62: /* msklh */
	  rc = rav & ~byte_mask((0x0f << bn) >> 8);
	  break;
	case 0x67: /* inslh */
	  rc = (rav >> ((64 - 8*bn) & 63)) & byte_mask((0x0f << bn) >> 8);
	  break;
	case 0x6a: /* extlh */
	  rc = (rav << ((64 - 8*bn) & 63)) & byte_mask(0x0f);
	  break;
	case 0x72: /* mskqh */
	  rc = rav & ~byte_mask((0xff << bn) >> 8);
	  break;
	case 0x77: /* insqh */
	  rc = (rav >> ((64 - 8*bn) & 63)) & byte_mask((0xff << bn) >> 8);
	  break;
	case 0x7a: /* extqh */
	  rc = (rav << ((64 - 8*bn) & 63)) & byte_mask(0xff);
	  break;
	default:
	  goto report_unimplemented;
	}
      s->gpr[m.o.rc] = rc;
      break;
    }

    case 0x13: { /* INTM */
      int64_t rav = s->gpr[m.o.ra];
      int64_t rbv = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : s->gpr[m.o.rb];
      switch(m.o.func)
	{
	case 0x00: /* mull */
	  s->gpr[m.o.rc] = sext32(rav * rbv);
	  break;
	case 0x40: { /* mull/v : the longword product does not fit 32 bits */
	  int64_t p = static_cast<int64_t>(sext32(rav)) * static_cast<int64_t>(sext32(rbv));
	  s->gpr[m.o.rc] = sext32(p);
	  if(p != sext32(p)) {
	    ev6_int_overflow(s, m.o.rc);
	  }
	  break;
	}
	case 0x20: /* mulq */
	  s->gpr[m.o.rc] = rav * rbv;
	  break;
	case 0x60: { /* mulq/v : the 128-bit signed product does not fit 64 bits */
	  __int128 p = static_cast<__int128>(rav) * static_cast<__int128>(rbv);
	  s->gpr[m.o.rc] = static_cast<int64_t>(p);
	  if(p != static_cast<__int128>(static_cast<int64_t>(p))) {
	    ev6_int_overflow(s, m.o.rc);
	  }
	  break;
	}
	case 0x30: /* umulh */
	  s->gpr[m.o.rc] = static_cast<uint64_t>((static_cast<unsigned __int128>(static_cast<uint64_t>(rav)) *
						  static_cast<unsigned __int128>(static_cast<uint64_t>(rbv))) >> 64);
	  break;
	default:
	  goto report_unimplemented;
	}
      break;
    }

    case 0x14: { /* ITFP : integer->fp moves (FIX) + sqrt */
      softfloat_exceptionFlags = 0;
      softfloat_roundingMode = alpha_sf_round(m.f.func, s->fpcr);
      uint32_t fn = m.f.func & 0x3f;
      uint64_t rc = 0;
      bool ok = true;
      uint32_t exc = 0;
      uint32_t unmasked = 0;
      switch(fn)
	{
	case 0x04: /* itofs : int reg<31:0> as S memory single -> fp reg */
	  rc = lds_map(static_cast<uint32_t>(s->gpr[m.f.ra]));  /* the LDS map */
	  break;
	case 0x24: /* itoft : int reg -> fp reg (raw copy) */
	  rc = s->gpr[m.f.ra];
	  break;
	case 0x0b: /* sqrts */
	case 0x2b: { /* sqrtt */
	  uint64_t b = s->fpr[m.f.rb];
	  if(s->board_mode) {
	    b = ev6_fp_input(s, b, &unmasked);
	  }
	  softfloat_exceptionFlags = 0;
	  if(fn == 0x0b) {
	    float32_t r = f32_sqrt(sf_reg_to_s(b));
	    if(s->board_mode) {
	      exc = sf_to_fx(softfloat_exceptionFlags);
	      r = ev6_fp_tiny_s(r, &exc);
	    }
	    rc = sf_s_to_reg(r);
	  }
	  else {
	    rc = sf_bits64(f64_sqrt(sf_f64(b)));
	    if(s->board_mode) {
	      exc = sf_to_fx(softfloat_exceptionFlags);
	    }
	  }
	  break;
	}
	default:
	  ok = false;
	  break;
	}
      if(!ok) {
	goto report_unimplemented;
      }
      s->fpr[m.f.rc] = rc;
      s->fpr[31] = 0;
      if(s->board_mode) {
	ev6_fp_check(s, m.f.func, m.f.rc, exc, unmasked);
      }
      break;
    }

    case 0x15: { /* FLTV : VAX F/G floating.
		  * DEBUG STAND-IN, NOT VALIDATED AGAINST ANYTHING (2026-12-03).
		  * G register bits read as IEEE T are 4x the VAX value (bias 1024
		  * vs 1023 and the 0.1f hidden bit), so each op rescales by the
		  * exponent (+-2), runs the IEEE op in softfloat and rescales back.
		  * Missing on purpose: reserved-operand / overflow / underflow
		  * traps (no FP exceptions at all), dirty zero vs denormal edges
		  * (VAX exponents 1-2 flush to 0, overflow saturates), D<->G
		  * conversion and SQRTF/G (still unimplemented).  Ties round away
		  * from zero (VAX normal) or chop (/C).  Exists only to see how far
		  * VMS gets; a real VAX FP model needs its own reference. */
      static bool vax_warned = false;
      if(!vax_warned) {
	vax_warned = true;
	fprintf(stderr, "alpha_iss: WARNING first VAX FP op (func 0x%03x at pc %lx): "
		"UNVALIDATED debug mapping onto IEEE, no FP traps\n",
		static_cast<uint32_t>(m.f.func), static_cast<uint64_t>(pc));
      }
      softfloat_roundingMode = (((m.f.func >> 6) & 3) == 0) ? softfloat_round_minMag : softfloat_round_near_maxMag;
      uint32_t fn = m.f.func & 0x3f;
      float64_t ta = sf_f64(vax_g_to_true(s->fpr[m.f.ra]));
      float64_t tb = sf_f64(vax_g_to_true(s->fpr[m.f.rb]));
      int64_t vb = static_cast<int64_t>(s->fpr[m.f.rb]);
      uint64_t rc = 0;
      switch(fn)
	{
	case 0x00: /* addf */
	case 0x01: /* subf */
	case 0x02: /* mulf */
	case 0x03: { /* divf */
	  float32_t a = f64_to_f32(ta);
	  float32_t b = f64_to_f32(tb);
	  float32_t r = (fn == 0x00) ? f32_add(a, b) : (fn == 0x01) ? f32_sub(a, b) :
	    (fn == 0x02) ? f32_mul(a, b) : f32_div(a, b);
	  rc = vax_true_to_g(sf_bits64(f32_to_f64(r)));
	  break;
	}
	case 0x20: /* addg */
	case 0x21: /* subg */
	case 0x22: /* mulg */
	case 0x23: /* divg */
	  rc = vax_true_to_g(sf_bits64((fn == 0x20) ? f64_add(ta, tb) : (fn == 0x21) ? f64_sub(ta, tb) :
				       (fn == 0x22) ? f64_mul(ta, tb) : f64_div(ta, tb)));
	  break;
	case 0x25: /* cmpgeq : true = G 0.5 */
	  rc = f64_eq(ta, tb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x26: /* cmpglt */
	  rc = f64_lt(ta, tb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x27: /* cmpgle */
	  rc = f64_le(ta, tb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x2c: /* cvtgf */
	  rc = vax_true_to_g(sf_bits64(f32_to_f64(f64_to_f32(tb))));
	  break;
	case 0x2f: /* cvtgq */
	  rc = static_cast<uint64_t>(f64_to_i64(tb, softfloat_roundingMode, false));
	  break;
	case 0x3c: /* cvtqf */
	  rc = vax_true_to_g(sf_bits64(f32_to_f64(i64_to_f32(vb))));
	  break;
	case 0x3e: /* cvtqg */
	  rc = vax_true_to_g(sf_bits64(i64_to_f64(vb)));
	  break;
	default: /* cvtdg, cvtgd, ... */
	  goto report_unimplemented;
	}
      s->fpr[m.f.rc] = rc;
      s->fpr[31] = 0;
      break;
    }

    case 0x16: { /* FLTI : IEEE S/T arithmetic, compares, converts */
      softfloat_roundingMode = alpha_sf_round(m.f.func, s->fpcr);
      uint32_t fn = m.f.func & 0x3f;
      uint32_t unmasked = 0;
      uint64_t ra_bits = s->fpr[m.f.ra];
      uint64_t rb_bits = s->fpr[m.f.rb];
      if(s->board_mode && (fn != 0x3c) && (fn != 0x3e)) {   /* cvtq* take an integer */
	bool unary = (fn == 0x2c) || (fn == 0x2f);
	if(!unary) {
	  ra_bits = ev6_fp_input(s, ra_bits, &unmasked);
	}
	rb_bits = ev6_fp_input(s, rb_bits, &unmasked);
      }
      float64_t fa = sf_f64(ra_bits);
      float64_t fb = sf_f64(rb_bits);
      /* narrowing an S operand only raises a flag for a signalling NaN
       * (it quiets it); keep those for the S ops alone */
      softfloat_exceptionFlags = 0;
      float32_t sa = sf_reg_to_s(ra_bits);
      float32_t sb = sf_reg_to_s(rb_bits);
      uint_fast8_t s_in_flags = softfloat_exceptionFlags & softfloat_flag_invalid;
      softfloat_exceptionFlags = (fn <= 0x03) ? s_in_flags : 0;
      int64_t vb = static_cast<int64_t>(s->fpr[m.f.rb]);
      uint32_t exc = 0;
      uint64_t rc = 0;
      bool ok = true;
      switch(fn)
	{
	case 0x00: /* adds */
	case 0x01: /* subs */
	case 0x02: /* muls */
	case 0x03: { /* divs */
	  float32_t r = (fn == 0x00) ? f32_add(sa, sb) : (fn == 0x01) ? f32_sub(sa, sb) :
	    (fn == 0x02) ? f32_mul(sa, sb) : f32_div(sa, sb);
	  if(s->board_mode) {
	    exc = sf_to_fx(softfloat_exceptionFlags);
	    r = ev6_fp_tiny_s(r, &exc);
	  }
	  rc = sf_s_to_reg(r);
	  break;
	}
	case 0x20: /* addt */
	case 0x21: /* subt */
	case 0x22: /* mult */
	case 0x23: /* divt */
	  rc = sf_bits64((fn == 0x20) ? f64_add(fa, fb) : (fn == 0x21) ? f64_sub(fa, fb) :
			 (fn == 0x22) ? f64_mul(fa, fb) : f64_div(fa, fb));
	  if(s->board_mode) {
	    exc = sf_to_fx(softfloat_exceptionFlags);
	    rc = ev6_fp_tiny_t(rc, &exc);
	  }
	  break;
	case 0x24: /* cmptun : true if either is NaN */
	  rc = (f64_eq(fa, fa) && f64_eq(fb, fb)) ? 0 : 0x4000000000000000UL;
	  break;
	case 0x25: /* cmpteq */
	  rc = f64_eq(fa, fb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x26: /* cmptlt */
	  rc = f64_lt(fa, fb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x27: /* cmptle */
	  rc = f64_le(fa, fb) ? 0x4000000000000000UL : 0;
	  break;
	case 0x2c: { /* cvtts : T -> S */
	  float32_t r = f64_to_f32(fb);
	  if(s->board_mode) {
	    exc = sf_to_fx(softfloat_exceptionFlags);
	    r = ev6_fp_tiny_s(r, &exc);
	  }
	  rc = sf_s_to_reg(r);
	  break;
	}
	case 0x2f: /* cvttq : T -> quadword integer */
	  rc = static_cast<uint64_t>(f64_to_i64(fb, softfloat_roundingMode, true));
	  if(s->board_mode) {
	    uint64_t ex = (rb_bits >> 52) & 0x7ff;
	    if(ex == 0x7ff) {
	      rc = 0;                  /* NaN / infinity : INV, result 0 */
	      exc = FX_INV;
	    }
	    else if(softfloat_exceptionFlags & softfloat_flag_invalid) {
	      rc = cvttq_wrap(rb_bits); /* out of range : IOV and INE, wrapped */
	      exc = FX_IOV | FX_INE;
	    }
	    else {
	      exc = sf_to_fx(softfloat_exceptionFlags);
	    }
	  }
	  break;
	case 0x3c: /* cvtqs : quadword integer -> S */
	  rc = sf_s_to_reg(i64_to_f32(vb));
	  if(s->board_mode) {
	    exc = sf_to_fx(softfloat_exceptionFlags);
	  }
	  break;
	case 0x3e: /* cvtqt : quadword integer -> T */
	  rc = sf_bits64(i64_to_f64(vb));
	  if(s->board_mode) {
	    exc = sf_to_fx(softfloat_exceptionFlags);
	  }
	  break;
	default:
	  ok = false;
	  break;
	}
      if(!ok) {
	goto report_unimplemented;
      }
      if(s->board_mode && ((fn >= 0x24) && (fn <= 0x27))) {
	exc = sf_to_fx(softfloat_exceptionFlags) & FX_INV;   /* compares : INV only */
      }
      s->fpr[m.f.rc] = rc;
      s->fpr[31] = 0;
      if(s->board_mode) {
	ev6_fp_check(s, m.f.func, m.f.rc, exc, unmasked);
      }
      break;
    }

    case 0x17: { /* FLTL : copies, fp cmov, fpcr, longword converts.
		  * cmov tests interpret Fa as a T-value; softfloat
		  * compares against zero handle NaN correctly. */
      uint64_t va = s->fpr[m.f.ra];
      uint64_t vb = s->fpr[m.f.rb];
      float64_t fa = sf_f64(va);
      float64_t zero = sf_f64(0);
      bool a_eq0 = fp_is_zero(va);
      bool a_lt0 = f64_lt(fa, zero);
      bool a_le0 = f64_le(fa, zero);
      switch(m.f.func)
	{
	case 0x010: /* cvtlq */
	  s->fpr[m.f.rc] = static_cast<uint64_t>(sext32(((vb >> 32) & 0xc0000000UL) |
							((vb >> 29) & 0x3fffffffUL)));
	  break;
	case 0x020: /* cpys */
	  s->fpr[m.f.rc] = (va & (1UL << 63)) | (vb & ~(1UL << 63));
	  break;
	case 0x021: /* cpysn */
	  s->fpr[m.f.rc] = ((va & (1UL << 63)) ^ (1UL << 63)) | (vb & ~(1UL << 63));
	  break;
	case 0x022: /* cpyse */
	  s->fpr[m.f.rc] = (va & 0xfff0000000000000UL) | (vb & 0x000fffffffffffffUL);
	  break;
	case 0x024: /* mt_fpcr */
	  s->fpcr = s->board_mode ? ev6_fpcr(s, va) : va;
	  break;
	case 0x025: /* mf_fpcr */
	  s->fpr[m.f.ra] = s->fpcr;
	  break;
	case 0x02a: /* fcmoveq */
	  if(a_eq0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x02b: /* fcmovne */
	  if(!a_eq0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x02c: /* fcmovlt */
	  if(a_lt0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x02d: /* fcmovge */
	  if(!a_lt0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x02e: /* fcmovle */
	  if(a_le0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x02f: /* fcmovgt */
	  if(!a_le0) {
	    s->fpr[m.f.rc] = vb;
	  }
	  break;
	case 0x030: case 0x130: case 0x530: /* cvtql (+ /v /sv) */
	  s->fpr[m.f.rc] = ((vb & 0xc0000000UL) << 32) | ((vb & 0x3fffffffUL) << 29);
	  break;
	default:
	  goto report_unimplemented;
	}
      s->fpr[31] = 0;
      break;
    }

    case 0x18: /* MISC */
      switch(m.m.disp)
	{
	case 0x0000: /* trapb */
	case 0x0400: /* excb */
	case 0x4000: /* mb */
	case 0x4400: /* wmb */
	case 0x8000: /* fetch */
	case 0xa000: /* fetch_m */
	case 0xe800: /* ecb : evict hint */
	case 0xf800: /* wh64 : write hint.  the block's contents become
		      * UNPREDICTABLE and software writes all of it (Tru64's
		      * bzero/bcopy), so doing nothing is a legal implementation */
	  break;
	case 0xc000: /* rpcc */
	  s->gpr[m.m.ra] = s->board_mode ? ev6_cc(s) : s->icnt;
	  s->did_rpcc = true;
	  break;
	case 0xe000: /* rc : Ra <- intr_flag, intr_flag <- 0 (ARM 4.12) */
	case 0xf000: /* rs : Ra <- intr_flag, intr_flag <- 1 */
	  s->gpr[m.m.ra] = s->intr_flag ? 1 : 0;
	  s->intr_flag = (m.m.disp == 0xf000);
	  break;
	default:
	  goto report_unimplemented;
	}
      break;

    case 0x1a: { /* jmp/jsr/ret/jsr_coroutine - hint bits don't change semantics */
      uint64_t target = s->gpr[m.m.rb] & ~3UL;
      s->gpr[m.m.ra] = npc;
      npc = target;
      break;
    }

    case 0x1c: { /* SEXTB/SEXTW (BWX) + CIX bit counts */
      int64_t rbv = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : s->gpr[m.o.rb];
      switch(m.o.func)
	{
	case 0x00: /* sextb */
	  s->gpr[m.o.rc] = sext8(rbv);
	  break;
	case 0x01: /* sextw */
	  s->gpr[m.o.rc] = sext16(rbv);
	  break;
	case 0x30: /* ctpop */
	  s->gpr[m.o.rc] = __builtin_popcountll(rbv);
	  break;
	case 0x32: /* ctlz */
	  s->gpr[m.o.rc] = (rbv == 0) ? 64 : __builtin_clzll(rbv);
	  break;
	case 0x33: /* cttz */
	  s->gpr[m.o.rc] = (rbv == 0) ? 64 : __builtin_ctzll(rbv);
	  break;
	case 0x70: /* ftoit (FIX) : fp reg Fa -> int reg (raw copy) */
	  s->gpr[m.o.rc] = s->fpr[m.o.ra];
	  break;
	case 0x78: /* ftois (FIX) : fp reg Fa -> int reg in S memory format */
	  s->gpr[m.o.rc] = sext32(sts_map(s->fpr[m.o.ra]));  /* the STS map */
	  break;
	default:
	  goto report_unimplemented;
	}
      break;
    }

    case 0x28: /* ldl */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 4);
	break;
      }
      s->gpr[m.m.ra] = sext32(s->load32(s->gpr[m.m.rb] + sext16(m.m.disp)));
      break;
    case 0x29: /* ldq */
      if(s->board_mode && (m.m.ra == 31)) {
	ev6_prefetch(s, s->gpr[m.m.rb] + sext16(m.m.disp), 8);
	break;
      }
      s->gpr[m.m.ra] = s->load64(s->gpr[m.m.rb] + sext16(m.m.disp));
      break;
    case 0x2a: { /* ldl_l */
      uint64_t ea = s->gpr[m.m.rb] + sext16(m.m.disp);
      s->gpr[m.m.ra] = sext32(s->load32(ea));
      s->lock_valid = true;
      s->lock_addr = ea & ~63UL;
      break;
    }
    case 0x2b: { /* ldq_l */
      uint64_t ea = s->gpr[m.m.rb] + sext16(m.m.disp);
      s->gpr[m.m.ra] = s->load64(ea);
      s->lock_valid = true;
      s->lock_addr = ea & ~63UL;
      break;
    }
    case 0x2c: /* stl */
      s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), s->gpr[m.m.ra]);
      }
      break;
    case 0x2d: /* stq */
      s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      if(s->log_store) {
	s->log_store(pc, s->board_mode ? s->last_store_pa : (s->gpr[m.m.rb] + sext16(m.m.disp)), s->gpr[m.m.ra]);
      }
      break;
    case 0x2e: /* stl_c : single-threaded, succeeds iff lock still held */
      if(s->lock_valid) {
	s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
	s->gpr[m.m.ra] = 1;
      }
      else {
	s->gpr[m.m.ra] = 0;
      }
      s->lock_valid = false;
      break;
    case 0x2f: /* stq_c */
      if(s->lock_valid) {
	s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
	s->gpr[m.m.ra] = 1;
      }
      else {
	s->gpr[m.m.ra] = 0;
      }
      s->lock_valid = false;
      break;

    case 0x30: /* br */
      s->gpr[m.b.ra] = npc;
      npc = npc + (sext21(m.b.disp) << 2);
      break;
    case 0x31: /* fbeq : sign/zero bit-test of the fp register */
      if(fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x32: /* fblt : negative and nonzero */
      if(((s->fpr[m.b.ra] >> 63) & 1) && !fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x33: /* fble : negative or zero */
      if(((s->fpr[m.b.ra] >> 63) & 1) || fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x34: /* bsr */
      s->gpr[m.b.ra] = npc;
      npc = npc + (sext21(m.b.disp) << 2);
      break;
    case 0x35: /* fbne : nonzero */
      if(!fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x36: /* fbge : positive or zero */
      if((((s->fpr[m.b.ra] >> 63) & 1) == 0) || fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x37: /* fbgt : positive and nonzero */
      if((((s->fpr[m.b.ra] >> 63) & 1) == 0) && !fp_is_zero(s->fpr[m.b.ra])) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x38: /* blbc */
      if((s->gpr[m.b.ra] & 1) == 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x39: /* beq */
      if(s->gpr[m.b.ra] == 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3a: /* blt */
      if(s->gpr[m.b.ra] < 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3b: /* ble */
      if(s->gpr[m.b.ra] <= 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3c: /* blbs */
      if(s->gpr[m.b.ra] & 1) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3d: /* bne */
      if(s->gpr[m.b.ra] != 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3e: /* bge */
      if(s->gpr[m.b.ra] >= 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;
    case 0x3f: /* bgt */
      if(s->gpr[m.b.ra] > 0) {
	npc = npc + (sext21(m.b.disp) << 2);
      }
      break;

    default:
    opcdec:
    report_unimplemented:
      /* reserved/illegal opcode.  with a PAL image loaded this is the
       * architected OPCDEC fault - vector to PAL; otherwise it is the
       * old fatal path. */
      if(s->pal_loaded && !s->board_mode) {
	npc = enter_pal(s, pc, PAL_OPCDEC);
	break;
      }
      if(s->board_mode && is_reserved_opcode(m.raw, hw_ok(s))) {
	npc = enter_pal(s, pc, PAL_OPCDEC);
	break;
      }
      fprintf(stderr, "alpha_interp: unimplemented insn %08x (opcode %02x, func %02x) at pc %lx, icnt %lu\n",
	      m.raw, opcode, m.o.func, pc, s->icnt);
      exit(-1);
    }
}

void runAlpha(alpha_state_t *s) {
  while(s->brk == 0 && s->icnt < s->maxicnt) {
    execAlpha(s);
  }
}
