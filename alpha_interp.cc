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

/* hw_mfpr (HRM Table 5-1) */
static uint64_t ipr_read(const alpha_state_t *s, uint32_t idx) {
  if((idx & 0xc0) == 0x40) {
    return s->ipr[EV6_PCTX];
  }
  if((idx & 0xfc) == 0x08) {
    return s->ipr[EV6_IER_CM];
  }
  return s->ipr[idx];
}

/* hw_mtpr.  field-select registers follow the HRM; everything else
 * just latches for now (TB / interrupt / cache side effects arrive
 * with the phases that need them). */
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
  switch(idx)
    {
    case EV6_EXC_ADDR: /* read-only : written by hardware on exceptions */
      return;
    case EV6_I_CTL:
      s->ipr[idx] = v;
      sync_shadow(s);
      return;
    default:
      s->ipr[idx] = v;
      return;
    }
}

/* exception entry (HRM 6.8.2) : EXC_ADDR <- faulting pc | old palmode,
 * enter palmode at PAL_BASE + off.  returns the new pc. */
static uint64_t enter_pal(alpha_state_t *s, uint64_t pc, uint64_t off) {
  s->ipr[EV6_EXC_ADDR] = (pc & ~3UL) | (s->palmode ? 1 : 0);
  s->palmode = true;
  sync_shadow(s);
  return (s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) + off;
}

void execAlpha(alpha_state_t *s) {
  alpha_t m;
  uint64_t pc = s->pc;
  uint64_t npc = pc + 4;
  m.raw = s->load32(pc);
  s->last_pc = pc;
  s->did_rpcc = false;
  uint32_t opcode = m.raw >> 26;

  if(g_trace) {
    fprintf(stderr, "%lx : %08x\n", pc, m.raw);
  }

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
      uint64_t pa = (type <= 1) ? ea : s->xlate(ea);
      bool do_st = true;
      if(type == 1) {
	do_st = s->lock_valid && (s->lock_addr == pa);
	s->lock_valid = false;
      }
      if(do_st) {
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
      s->gpr[m.m.ra] = s->load8(s->gpr[m.m.rb] + sext16(m.m.disp));
      break;
    case 0x0b: /* ldq_u */
      s->gpr[m.m.ra] = s->load64((s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL);
      break;
    case 0x0c: /* ldwu (BWX) */
      s->gpr[m.m.ra] = s->load16(s->gpr[m.m.rb] + sext16(m.m.disp));
      break;
    case 0x0d: /* stw (BWX) */
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      }
      s->store16(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      break;
    case 0x0e: /* stb (BWX) */
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      }
      s->store8(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      break;
    case 0x0f: /* stq_u */
      if(s->log_store) {
	s->log_store(pc, (s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL, s->gpr[m.m.ra]);
      }
      s->store64((s->gpr[m.m.rb] + sext16(m.m.disp)) & ~7UL, s->gpr[m.m.ra]);
      break;

    case 0x22: /* lds : S memory single -> register format (expand) */
      s->fpr[m.m.ra] = sf_s_to_reg(sf_f32(s->load32(s->gpr[m.m.rb] + sext16(m.m.disp))));
      s->fpr[31] = 0;
      break;
    case 0x23: /* ldt */
      s->fpr[m.m.ra] = s->load64(s->gpr[m.m.rb] + sext16(m.m.disp));
      s->fpr[31] = 0;
      break;
    case 0x26: /* sts : register format -> S memory single (narrow) */
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), sf_reg_to_s(s->fpr[m.m.ra]).v);
      }
      s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), sf_reg_to_s(s->fpr[m.m.ra]).v);
      break;
    case 0x27: /* stt */
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), s->fpr[m.m.ra]);
      }
      s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), s->fpr[m.m.ra]);
      break;

    case 0x10: { /* INTA */
      int64_t rav = s->gpr[m.o.ra];
      int64_t rbv = m.o.is_lit ? static_cast<int64_t>(m.ol.lit) : s->gpr[m.o.rb];
      int64_t rc = 0;
      switch(m.o.func)
	{
	case 0x00: /* addl */
	case 0x40: /* addl/v : overflow traps not modeled */
	  rc = sext32(rav + rbv);
	  break;
	case 0x02: /* s4addl */
	  rc = sext32((rav << 2) + rbv);
	  break;
	case 0x09: /* subl */
	case 0x49: /* subl/v */
	  rc = sext32(rav - rbv);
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
	case 0x60: /* addq/v */
	  rc = rav + rbv;
	  break;
	case 0x22: /* s4addq */
	  rc = (rav << 2) + rbv;
	  break;
	case 0x29: /* subq */
	case 0x69: /* subq/v */
	  rc = rav - rbv;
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
	case 0x40: /* mull/v */
	  s->gpr[m.o.rc] = sext32(rav * rbv);
	  break;
	case 0x20: /* mulq */
	case 0x60: /* mulq/v */
	  s->gpr[m.o.rc] = rav * rbv;
	  break;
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
      switch(fn)
	{
	case 0x04: /* itofs : int reg<31:0> as S memory single -> fp reg */
	  rc = sf_s_to_reg(sf_f32(static_cast<uint32_t>(s->gpr[m.f.ra])));
	  break;
	case 0x24: /* itoft : int reg -> fp reg (raw copy) */
	  rc = s->gpr[m.f.ra];
	  break;
	case 0x0b: /* sqrts */
	  rc = sf_s_to_reg(f32_sqrt(sf_reg_to_s(s->fpr[m.f.rb])));
	  break;
	case 0x2b: /* sqrtt */
	  rc = sf_bits64(f64_sqrt(sf_f64(s->fpr[m.f.rb])));
	  break;
	default:
	  ok = false;
	  break;
	}
      if(!ok) {
	goto report_unimplemented;
      }
      s->fpr[m.f.rc] = rc;
      s->fpr[31] = 0;
      break;
    }

    case 0x15: /* FLTV : VAX F/G/D floating - not yet implemented.
		* softfloat has no VAX formats; the path is convert
		* VAX<->IEEE (rebias, PDP-11 word swap, ties-away
		* rounding, reserved-operand traps) around softfloat.
		* deferred - Linux userland is IEEE (0x16). */
      goto report_unimplemented;

    case 0x16: { /* FLTI : IEEE S/T arithmetic, compares, converts */
      softfloat_exceptionFlags = 0;
      softfloat_roundingMode = alpha_sf_round(m.f.func, s->fpcr);
      float64_t fa = sf_f64(s->fpr[m.f.ra]);
      float64_t fb = sf_f64(s->fpr[m.f.rb]);
      float32_t sa = sf_reg_to_s(s->fpr[m.f.ra]);
      float32_t sb = sf_reg_to_s(s->fpr[m.f.rb]);
      int64_t vb = static_cast<int64_t>(s->fpr[m.f.rb]);
      uint32_t fn = m.f.func & 0x3f;
      uint64_t rc = 0;
      bool ok = true;
      switch(fn)
	{
	case 0x00: /* adds */
	  rc = sf_s_to_reg(f32_add(sa, sb));
	  break;
	case 0x01: /* subs */
	  rc = sf_s_to_reg(f32_sub(sa, sb));
	  break;
	case 0x02: /* muls */
	  rc = sf_s_to_reg(f32_mul(sa, sb));
	  break;
	case 0x03: /* divs */
	  rc = sf_s_to_reg(f32_div(sa, sb));
	  break;
	case 0x20: /* addt */
	  rc = sf_bits64(f64_add(fa, fb));
	  break;
	case 0x21: /* subt */
	  rc = sf_bits64(f64_sub(fa, fb));
	  break;
	case 0x22: /* mult */
	  rc = sf_bits64(f64_mul(fa, fb));
	  break;
	case 0x23: /* divt */
	  rc = sf_bits64(f64_div(fa, fb));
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
	case 0x2c: /* cvtts : T -> S */
	  rc = sf_s_to_reg(f64_to_f32(fb));
	  break;
	case 0x2f: /* cvttq : T -> quadword integer */
	  rc = static_cast<uint64_t>(f64_to_i64(fb, softfloat_roundingMode, true));
	  break;
	case 0x3c: /* cvtqs : quadword integer -> S */
	  rc = sf_s_to_reg(i64_to_f32(vb));
	  break;
	case 0x3e: /* cvtqt : quadword integer -> T */
	  rc = sf_bits64(i64_to_f64(vb));
	  break;
	default:
	  ok = false;
	  break;
	}
      if(!ok) {
	goto report_unimplemented;
      }
      s->fpr[m.f.rc] = rc;
      s->fpr[31] = 0;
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
	  s->fpcr = va;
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
	  break;
	case 0xc000: /* rpcc */
	  s->gpr[m.m.ra] = s->icnt;
	  s->did_rpcc = true;
	  break;
	case 0xe000: /* rc */
	case 0xf000: /* rs */
	  s->gpr[m.m.ra] = 0;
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
	  s->gpr[m.o.rc] = sext32(sf_reg_to_s(s->fpr[m.o.ra]).v);
	  break;
	default:
	  goto report_unimplemented;
	}
      break;
    }

    case 0x28: /* ldl */
      s->gpr[m.m.ra] = sext32(s->load32(s->gpr[m.m.rb] + sext16(m.m.disp)));
      break;
    case 0x29: /* ldq */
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
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      }
      s->store32(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      break;
    case 0x2d: /* stq */
      if(s->log_store) {
	s->log_store(pc, s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
      }
      s->store64(s->gpr[m.m.rb] + sext16(m.m.disp), s->gpr[m.m.ra]);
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
      if(s->pal_loaded) {
	npc = enter_pal(s, pc, PAL_OPCDEC);
	break;
      }
      fprintf(stderr, "alpha_interp: unimplemented insn %08x (opcode %02x, func %02x) at pc %lx, icnt %lu\n",
	      m.raw, opcode, m.o.func, pc, s->icnt);
      exit(-1);
    }

  s->gpr[31] = 0;
  s->icnt++;
  s->pc = npc;
}

void runAlpha(alpha_state_t *s) {
  while(s->brk == 0 && s->icnt < s->maxicnt) {
    execAlpha(s);
  }
}
