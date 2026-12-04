/* NCR 53C810 behavioural model : see sym810.hh.  section numbers are those of
 * the NCR 53C810 Data Manual (May 1993). */
#include "sym810.hh"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>

/* SYM810_TRACE=1 : host register accesses (es40_board), SCRIPTS instructions
 * and target events on stderr */
static const bool g_sym_trace = getenv("SYM810_TRACE") != nullptr;

/* ISTAT */
static const uint8_t IS_ABRT = 0x80, IS_SRST = 0x40, IS_SIGP = 0x20, IS_SEM = 0x10, IS_CON = 0x08,
  IS_INTF = 0x04, IS_SIP = 0x02, IS_DIP = 0x01;
/* DSTAT / DIEN */
static const uint8_t DS_DFE = 0x80, DS_BF = 0x20, DS_ABRT = 0x10, DS_SSI = 0x08,
  DS_SIR = 0x04, DS_IID = 0x01;
/* SIST0 / SIEN0 */
static const uint8_t S0_MA = 0x80, S0_CMP = 0x40, S0_SEL = 0x20, S0_RSL = 0x10, S0_UDC = 0x04,
  S0_RST = 0x02;
/* SIST1 / SIEN1 */
static const uint8_t S1_STO = 0x04, S1_GEN = 0x02;

static uint32_t sext24(uint32_t v) {
  return (v & 0x800000) ? (v | 0xff000000) : (v & 0xffffff);
}

/* STIME0 SEL / HTH and STIME1 GEN : 0 disabled, else 100us << (code-1)
 * (STIME0 table, 5-37) */
static uint64_t timer_ns(uint8_t code) {
  return code ? (100000UL << (code - 1)) : 0;
}

/* CDB length from the group code (SCSI-2 7.2) */
static int cdb_len(uint8_t op) {
  switch(op >> 5)
    {
    case 1:
    case 2:
      return 10;
    case 4:
      return 16;
    case 5:
      return 12;
    default:
      return 6;
    }
}

sym810_t::sym810_t() {
  istat = 0;
  reset();
}

/* register defaults are the "Default>>>" rows of chapter 5; indeterminate
 * power-up values (DSA, TEMP, DSPS, SCRATCH, ...) are taken as zero.  the
 * SCNTL0 ARB1-0 default is illegible in the scan : full arbitration (11b) is
 * used.  GPCNTL<1:0> power up set (both GPIO pins inputs). */
void sym810_t::reset() {
  memset(reg, 0, sizeof(reg));
  reg[SCNTL0] = 0xc0;
  reg[GPCNTL] = 0x03;
  istat &= IS_SRST;
  dstat = sist0 = sist1 = 0;
  dstat_stk = sist0_stk = sist1_stk = 0;
  carry = false;
  adder = 0;
  sidl = 0;
  ddir = false;
  running = false;
  have_insn = false;
  bm_loaded = false;
  mm_dst = 0;
  connected = false;
  tid = 0;
  atn = false;
  ack_held = false;
  ldsc = false;
  won_arb = false;
  bus_rst = false;
  phase_latch = 0;
  sel_pending = false;
  sel_deadline = 0;
  gen_armed = false;
  gen_deadline = 0;
  tstate = T_FREE;
  t_resume = T_COMMAND;
  t_free_after = false;
  t_msgout_n = 0;
  t_msgin_n = t_msgin_pos = 0;
  t_cdb_need = t_cdb_n = 0;
  t_have_cmd = false;
  t_data_pos = 0;
  if(host) {
    update_irq();
  }
}

uint32_t sym810_t::r32(uint32_t off) const {
  return static_cast<uint32_t>(reg[off]) | (static_cast<uint32_t>(reg[off + 1]) << 8) |
    (static_cast<uint32_t>(reg[off + 2]) << 16) | (static_cast<uint32_t>(reg[off + 3]) << 24);
}

void sym810_t::w32(uint32_t off, uint32_t v) {
  for(int i = 0; i < 4; i++) {
    reg[off + i] = v >> (8*i);
  }
}

/* ---- interrupts (chapter 2 "Interrupt Handling") ---- */

/* IRQ/ follows the pending first-level conditions that are enabled; INTF
 * (INTFLY) is not maskable.  (the pin is latched on the chip; a mask cleared
 * after assertion keeps it asserted - here the level is recomputed, which
 * differs only for software that masks with an interrupt pending) */
void sym810_t::update_irq() {
  bool level = ((istat & IS_DIP) && (dstat & reg[DIEN])) ||
    ((istat & IS_SIP) && ((sist0 & reg[SIEN0]) || (sist1 & reg[SIEN1]))) ||
    (istat & IS_INTF);
  if(level != irq) {
    irq = level;
    host->pci_intr(level);
  }
}

/* initiator mode : CMP, SEL, RSL, GEN and HTH are non-fatal; in target mode
 * MIA (SATN/ active) is too.  everything else is fatal */
bool sym810_t::scsi_fatal(uint8_t s0, uint8_t s1) const {
  uint8_t nf0 = S0_CMP | S0_SEL | S0_RSL | ((reg[SCNTL0] & 1) ? S0_MA : 0);
  return (s0 & ~nf0) || (s1 & S1_STO);
}

/* every DMA interrupt is fatal and sets DIP even when masked; while SIP or
 * DIP is up the new bits stack behind the first level */
void sym810_t::post_dma(uint8_t bits) {
  if(g_sym_trace) {
    fprintf(stderr, "sym810: DSTAT %02x DSP %08x DSPS %08x\n", bits, r32(DSP), r32(DSPS));
  }
  if(istat & (IS_SIP | IS_DIP)) {
    dstat_stk |= bits;
  }
  else {
    dstat |= bits;
    istat |= IS_DIP;
  }
  halt();
  update_irq();
}

/* a masked non-fatal SCSI interrupt only sets its SIST bit : no SIP, no halt,
 * no stacking.  fatal ones and enabled non-fatal ones set SIP (or stack) and
 * stop SCRIPTS */
void sym810_t::post_scsi(uint8_t s0, uint8_t s1) {
  if(g_sym_trace) {
    fprintf(stderr, "sym810: SIST0 %02x SIST1 %02x DSP %08x\n", s0, s1, r32(DSP));
  }
  bool stops = scsi_fatal(s0, s1) || (s0 & reg[SIEN0]) || (s1 & reg[SIEN1]);
  if(!stops) {
    sist0 |= s0;
    sist1 |= s1;
    return;
  }
  if(istat & (IS_SIP | IS_DIP)) {
    sist0_stk |= s0;
    sist1_stk |= s1;
  }
  else {
    sist0 |= s0;
    sist1 |= s1;
    istat |= IS_SIP;
  }
  halt();
  update_irq();
}

/* once the first level is clear (SIP and DIP both down) the stacked
 * interrupts move into DSTAT / SIST0 / SIST1 */
void sym810_t::unstack() {
  if(istat & (IS_SIP | IS_DIP)) {
    return;
  }
  if(dstat_stk) {
    dstat |= dstat_stk;
    dstat_stk = 0;
    istat |= IS_DIP;
  }
  if(sist0_stk || sist1_stk) {
    sist0 |= sist0_stk;
    sist1 |= sist1_stk;
    sist0_stk = sist1_stk = 0;
    istat |= IS_SIP;
  }
}

/* ---- operating registers (chapter 5) ---- */
uint8_t sym810_t::read8(uint32_t off) {
  off &= 0x7f;
  if(off >= 0x60) {
    return 0;
  }
  switch(off)
    {
    case SCNTL1:
      return (reg[SCNTL1] & ~0x10) | (connected ? 0x10 : 0);
    case GPREG: { /* pins configured as inputs read their pull-ups */
      uint8_t in = reg[GPCNTL] & 3;
      return (reg[GPREG] & ~in & 3) | in;
    }
    case SOCL:
      return (reg[SOCL] & ~0x48) | (ack_held ? 0x40 : 0) | (atn ? 0x08 : 0);
    case SSID:
      return 0;   /* never selected or reselected : VAL clear */
    case SBCL: {
      uint8_t v = (atn ? 0x08 : 0) | (ack_held ? 0x40 : 0) | (sel_pending ? 0x10 : 0);
      if(connected) {
	v |= 0x20 | target_phase();
	if(!ack_held && (tstate != T_FREE)) {
	  v |= 0x80;
	}
      }
      return v;
    }
    case DSTAT: { /* read clears the bits and DIP; DFE is status only (the FIFO is always empty) */
      uint8_t v = dstat | DS_DFE;
      dstat = 0;
      istat &= ~IS_DIP;
      unstack();
      update_irq();
      return v;
    }
    case SSTAT0:
      return (won_arb ? 0x04 : 0) | (bus_rst ? 0x02 : 0);
    case SSTAT1:  /* FIFO flags 0 : no synchronous offset ever outstanding */
      return phase_latch;
    case SSTAT2:
      return ldsc ? 0x02 : 0;
    case ISTAT:
      return (istat & ~IS_CON) | (connected ? IS_CON : 0);
    case CTEST1:  /* DMA FIFO empty : all FMT set, no FFL */
      return 0xf0;
    case CTEST2: { /* reading clears ISTAT SIGP; DACK<0> = 1 is inactive */
      uint8_t v = (ddir ? 0x80 : 0) | ((istat & IS_SIGP) ? 0x40 : 0) | ((pci_cmd & 1) ? 0x20 : 0) |
	((pci_cmd & 2) ? 0x10 : 0) | 0x01;
      istat &= ~IS_SIGP;
      return v;
    }
    case CTEST3:  /* V3-V0 = 1, the revision this manual describes; CLF self-clears */
      return 0x10 | (reg[CTEST3] & 0x0a);
    case ADDER:
    case ADDER + 1:
    case ADDER + 2:
    case ADDER + 3:
      return adder >> (8 * (off - ADDER));
    case SIST0:
    case SIST1: {
      uint8_t v = (off == SIST0) ? sist0 : sist1;
      if(off == SIST0) {
	sist0 = 0;
      }
      else {
	sist1 = 0;
      }
      if((sist0 == 0) && (sist1 == 0)) {
	istat &= ~IS_SIP;
      }
      unstack();
      update_irq();
      return v;
    }
    case STEST0:  /* SOZ : the synchronous offset is always zero */
      return 0x02;
    case STEST1:
      return reg[STEST1] & 0x80;
    case SIDL:
      return sidl;
    case SBDL:
      return 0;
    default:
      return reg[off];
    }
}

void sym810_t::write8(uint32_t off, uint8_t v) {
  off &= 0x7f;
  if(off >= 0x60) {
    return;
  }
  switch(off)
    {
    case SCNTL0:
      if(v & 0x20) {
	fprintf(stderr, "sym810: SCNTL0 START (low-level arbitration) is not modelled\n");
      }
      reg[SCNTL0] = v & ~0x20;
      return;
    case SCNTL1: /* RST drives SRST/ until cleared; CON is status here; SST self-clears */
      if((v & 0x08) && !bus_rst) {
	bus_rst = true;
	bus_reset();
      }
      else if(!(v & 0x08)) {
	bus_rst = false;
      }
      reg[SCNTL1] = v & ~0x11;
      return;
    case SCNTL2:
      reg[SCNTL2] = v & 0x80;
      return;
    case SCNTL3:
      reg[SCNTL3] = v & 0x77;
      return;
    case SCID:
      reg[SCID] = v & 0x67;
      return;
    case SDID:
      reg[SDID] = v & 0x07;
      return;
    case GPREG:
      reg[GPREG] = v & 0x03;
      return;
    case SOCL:
      reg[SOCL] = v;
      atn = (v & 0x08) != 0;
      if(!(v & 0x40) && ack_held) {
	target_release_ack();
      }
      return;
    case SFBR:   /* not writable by the CPU or a Memory Move (5-12) */
    case SSID:
    case SBCL:
    case DSTAT:
    case SSTAT0:
    case SSTAT1:
    case SSTAT2:
    case CTEST1:
    case CTEST2:
    case CTEST6:  /* DMA FIFO test port : the FIFO is not modelled */
    case ADDER:
    case ADDER + 1:
    case ADDER + 2:
    case ADDER + 3:
    case SIST0:
    case SIST1:
    case STEST0:
    case SIDL:
    case SBDL:
      return;
    case ISTAT:
      if(v & IS_SRST) {
	istat |= IS_SRST;
	reset();
	return;
      }
      istat &= ~IS_SRST;
      if((v & IS_ABRT) && !(istat & IS_ABRT)) {
	istat |= IS_ABRT;
	sel_pending = false;
	post_dma(DS_ABRT);
      }
      istat = (istat & ~(IS_ABRT | IS_SIGP | IS_SEM)) | (v & (IS_ABRT | IS_SIGP | IS_SEM));
      if(v & IS_INTF) {
	istat &= ~IS_INTF;
      }
      update_irq();
      return;
    case CTEST3:  /* FLF, FM; CLF self-clears (the FIFO is always empty) */
      reg[CTEST3] = v & 0x0a;
      return;
    case DFIFO:
      reg[DFIFO] = v & 0x7f;
      return;
    case CTEST5:  /* ADCK / BBCK self-clear */
      reg[CTEST5] = v & 0x18;
      return;
    case DSP + 3:  /* writing the upper byte starts SCRIPTS unless manual start mode (5-27) */
      reg[off] = v;
      if(!(reg[DMODE] & 0x01)) {
	start();
      }
      return;
    case DMODE:
      reg[DMODE] = v & 0xf9;
      return;
    case DIEN:
      reg[DIEN] = v & 0x7d;
      update_irq();
      return;
    case DCNTL:  /* STD starts (manual start / single step) */
      reg[DCNTL] = v & 0x19;
      if(v & 0x04) {
	start();
      }
      return;
    case SIEN0:
      reg[SIEN0] = v;
      update_irq();
      return;
    case SIEN1:
      reg[SIEN1] = v & 0x07;
      update_irq();
      return;
    case SLPAR:  /* any write clears it */
      reg[SLPAR] = 0;
      return;
    case MACNTL:
      reg[MACNTL] = v & 0x0f;
      return;
    case GPCNTL:
      reg[GPCNTL] = v & 0xc3;
      return;
    case STIME1: { /* the general purpose timer runs from the write of a non-zero period */
      reg[STIME1] = v & 0x0f;
      uint64_t t = timer_ns(v & 0x0f);
      gen_armed = t != 0;
      gen_deadline = gen_armed ? (host->guest_ns() + t) : 0;
      return;
    }
    case STEST1:
      reg[STEST1] = v & 0x80;
      return;
    case STEST2:  /* ROF self-clears */
      reg[STEST2] = v & 0x9b;
      return;
    case STEST3:  /* CSF self-clears */
      reg[STEST3] = v & 0xf5;
      return;
    case 0x15: case 0x16: case 0x17: case 0x45: case 0x4b: case 0x51: case 0x52: case 0x53:
    case 0x55: case 0x56: case 0x57: case 0x59: case 0x5a: case 0x5b:
      return;   /* reserved */
    default:
      reg[off] = v;
      return;
    }
}

/* ---- the SCRIPTS processor (chapter 6) ---- */
void sym810_t::start() {
  if((istat & IS_SRST) || (reg[STEST2] & 0x01)) {
    return;   /* in reset, or low-level mode : no SCRIPTS execute */
  }
  running = true;
  have_insn = false;
  bm_loaded = false;
}

void sym810_t::halt() {
  if(running) {
    insns++;
  }
  running = false;
  have_insn = false;
  bm_loaded = false;
}

void sym810_t::illegal() {
  post_dma(DS_IID);
}

/* a SCRIPTS-side memory read (instruction fetch, indirect / table indirect
 * operand) : a failed PCI cycle is a bus fault */
bool sym810_t::fetch32(uint32_t addr, uint32_t &v) {
  uint8_t b[4];
  if(!host->pci_master_read(addr, b, 4, false)) {
    post_dma(DS_BF);
    return false;
  }
  v = static_cast<uint32_t>(b[0]) | (static_cast<uint32_t>(b[1]) << 8) |
    (static_cast<uint32_t>(b[2]) << 16) | (static_cast<uint32_t>(b[3]) << 24);
  return true;
}

/* between guest instructions : the selection and general purpose timers,
 * then one SCRIPTS step */
/* step() is a pure no-op while the fetched instruction blocks before doing
 * anything : a WAIT RESELECT without SIGP (exec_io op 2 : nothing ever
 * reselects us; drivers park SCRIPTS there), or a waiting transfer-control /
 * a loaded block move held at bus_wait by a selection of an absent ID
 * (until the STO deadline timers() fires - next_event_ns has it).  only a
 * host register write (SIGP, abort, reset) moves these on otherwise, and
 * that is guest I/O, after which the caller asks again.  keep in step with
 * exec_io / exec_transfer / exec_block_move / bus_wait */
bool sym810_t::step_is_noop() const {
  if(!have_insn) {
    return false;
  }
  uint8_t dcmd = reg[DCMD];
  switch(dcmd >> 6)
    {
    case 0: /* block move */
      return sel_pending && bm_loaded && ((reg[SCNTL0] & 1) == 0);
    case 1: /* I/O : WAIT RESELECT */
      return (((dcmd >> 3) & 7) == 2) && ((dcmd & 1) == 0) && ((istat & IS_SIGP) == 0);
    case 2: { /* transfer control with wait */
      uint32_t dbc = r32(DBC) & 0xffffff;
      bool carry_test = (dbc >> 21) & 1;
      bool wait = (dbc >> 16) & 1;
      return sel_pending && (((dcmd >> 3) & 7) <= 3) && wait && !carry_test;
    }
    default:
      return false;
    }
}

void sym810_t::tick() {
  timers();
  if(running) {
    step();
  }
}

void sym810_t::timers() {
  if(sel_pending && sel_deadline && (host->guest_ns() >= sel_deadline)) {
    /* STO; SIST0 UDC "will also be set if a selection time-out occurs" (5-34) */
    sel_pending = false;
    atn = false;
    if(g_sym_trace) {
      fprintf(stderr, "sym810: selection of id %d timed out\n", reg[SDID]);
    }
    post_scsi(S0_UDC, S1_STO);
  }
  if(gen_armed && (host->guest_ns() >= gen_deadline)) {
    gen_armed = false;
    post_scsi(0, S1_GEN);
  }
}

/* fetch (two longwords, three for a Memory Move) into DCMD/DBC, DSPS and the
 * TEMP shadow; DSP points past the instruction before it executes.  an
 * instruction that has to wait for the bus stays fetched and re-executes on
 * the next step */
void sym810_t::step() {
  if(!have_insn) {
    uint32_t dsp = r32(DSP);
    uint32_t w0, w1;
    if(!fetch32(dsp, w0) || !fetch32(dsp + 4, w1)) {
      return;
    }
    dsp += 8;
    if((w0 >> 29) == 6) {
      if(!fetch32(dsp, mm_dst)) {
	return;
      }
      dsp += 4;
    }
    w32(DBC, w0);   /* DBC<23:0> and DCMD */
    w32(DSPS, w1);
    insn_dsp = r32(DSP);
    w32(DSP, dsp);
    have_insn = true;
    bm_loaded = false;
    if(g_sym_trace) {
      fprintf(stderr, "sym810: %08x : %08x %08x", dsp - (((w0 >> 29) == 6) ? 12 : 8), w0, w1);
      if((w0 >> 29) == 6) {
	fprintf(stderr, " %08x", mm_dst);
      }
      fprintf(stderr, "\n");
    }
  }
  int r;
  switch(reg[DCMD] >> 6)
    {
    case 0:
      r = exec_block_move();
      break;
    case 1:
      r = (((reg[DCMD] >> 3) & 7) >= 5) ? exec_rw() : exec_io();
      break;
    case 2:
      r = exec_transfer();
      break;
    default:
      r = exec_memory_move();
      break;
    }
  if(r == X_BLOCK) {
    return;
  }
  if(r == X_DONE) {
    insns++;
  }
  have_insn = false;
  if((r == X_DONE) && running && (reg[DCNTL] & 0x10)) {
    post_dma(DS_SSI);   /* single step : stop after each instruction */
  }
}

/* an instruction that needs the target waits for SREQ/.  while a selection
 * of an absent ID is pending it waits for the time-out (tick); with no
 * connection at all nothing will ever assert REQ, and it waits as the chip
 * would, until ABRT */
int sym810_t::bus_wait() {
  if(sel_pending || !target_req()) {
    return X_BLOCK;
  }
  return X_DONE;
}

/* Block Move (6-4) : direct, indirect (pointer at the address) or table
 * indirect (count and address at DSA + signed 24-bit offset).  in initiator
 * mode opcode bit 27 = 1 is MOVE and 0 is CHMOV.  The 810A manual calls OPC 0
 * "Reserved", but its IID list names "Chained Move" and Linux sym53c8xx and
 * AlphaBIOS run CHMOV data moves on the 810: chaining only changes the odd
 * byte of a wide transfer, so on this narrow chip CHMOV is MOVE.  the move waits for REQ,
 * compares the phase (mismatch -> MA with DBC/DNAD at the residual) and
 * transfers until DBC is zero.  the last byte of a MESSAGE IN move leaves ACK
 * asserted for SET ATN / CLEAR ACK (6-11); the last byte of a MESSAGE OUT
 * move goes with ATN deasserted, as SCSI-2 requires of the initiator */
int sym810_t::exec_block_move() {
  uint8_t dcmd = reg[DCMD];
  if(reg[SCNTL0] & 1) {
    illegal();   /* target mode : never connected as a target */
    return X_HALT;
  }
  int ph = dcmd & 7;
  if(!bm_loaded) {
    uint32_t count = r32(DBC) & 0xffffff;
    uint32_t addr = r32(DSPS);
    if(dcmd & 0x10) {
      uint32_t ta = r32(DSA) + sext24(addr);
      adder = ta;
      if(!fetch32(ta, count) || !fetch32(ta + 4, addr)) {
	return X_HALT;
      }
      count &= 0xffffff;
    }
    else if(dcmd & 0x20) {
      if(!fetch32(addr, addr)) {
	return X_HALT;
      }
    }
    w32(DBC, (count & 0xffffff) | (static_cast<uint32_t>(dcmd) << 24));
    w32(DNAD, addr);
    reg[DFIFO] = count & 0x7f;
    bm_loaded = true;
    if(count == 0) {
      illegal();
      return X_HALT;
    }
  }
  int w = bus_wait();
  if(w != X_DONE) {
    return w;
  }
  phase_latch = target_phase();
  if(target_phase() != ph) {
    post_scsi(S0_MA, 0);
    return X_HALT;
  }
  bool in = (ph & 1) != 0;
  bool io = (reg[DMODE] & (in ? 0x10 : 0x20)) != 0;
  ddir = in;
  uint32_t dbc = r32(DBC) & 0xffffff;
  uint32_t dnad = r32(DNAD);
  bool first = true;
  uint8_t buf[4096];
  while((dbc != 0) && target_req() && (target_phase() == ph)) {
    uint32_t n = std::min<uint32_t>(dbc, sizeof(buf));
    if(in) {
      n = std::min(n, target_in_avail());
      target_get(buf, n, n == dbc);
      if(!host->pci_master_write(dnad, buf, n, io)) {
	post_dma(DS_BF);
	return X_HALT;
      }
      if(first) {
	reg[SFBR] = buf[0];
      }
      sidl = buf[n - 1];
    }
    else {
      n = std::min(n, target_out_room());
      if(!host->pci_master_read(dnad, buf, n, io)) {
	post_dma(DS_BF);
	return X_HALT;
      }
      if((ph == PH_MSG_OUT) && (n == dbc)) {
	atn = false;
      }
      target_put(buf, n);
    }
    for(uint32_t i = 0; i < n; i++) {
      reg[SLPAR] ^= buf[i];
    }
    first = false;
    dbc -= n;
    dnad += n;
    w32(DBC, dbc | (static_cast<uint32_t>(dcmd) << 24));
    w32(DNAD, dnad);
    reg[DFIFO] = dbc & 0x7f;
  }
  if(dbc != 0) {
    if(!running) {
      return X_HALT;   /* the target left the bus with SDU set : UDC posted */
    }
    if(!connected) {
      return X_BLOCK;
    }
    phase_latch = target_phase();
    post_scsi(S0_MA, 0);
    return X_HALT;
  }
  return X_DONE;
}

/* I/O instructions (6-8) : opcodes 000-100.  initiator : SELECT, WAIT
 * DISCONNECT, WAIT RESELECT, SET, CLEAR; target : RESELECT, DISCONNECT, WAIT
 * SELECT, SET, CLEAR.  the alternate address is DSPS, or DSP + DSPS<23:0>
 * with relative addressing (bit 26); table indirect (bit 25) takes SCNTL3,
 * the ID and SXFER from DSA + DBC<23:0> */
int sym810_t::exec_io() {
  uint8_t dcmd = reg[DCMD];
  int op = (dcmd >> 3) & 7;
  uint32_t dbc = r32(DBC) & 0xffffff;
  bool tgt = (reg[SCNTL0] & 1) != 0;
  if((dcmd & 0x01) && (tgt || (op != 0))) {
    illegal();   /* select with ATN on anything but SELECT (6-11) */
    return X_HALT;
  }
  uint32_t alt = (dcmd & 0x04) ? (r32(DSP) + sext24(r32(DSPS))) : r32(DSPS);
  switch(op)
    {
    case 0: { /* SELECT / RESELECT : arbitration waits for bus free */
      if(connected || sel_pending) {
	return X_BLOCK;
      }
      int id;
      if(dcmd & 0x02) {
	uint32_t ta = r32(DSA) + sext24(dbc);
	uint32_t t;
	adder = ta;
	if(!fetch32(ta, t)) {
	  return X_HALT;
	}
	reg[SCNTL3] = (t >> 24) & 0x77;
	reg[SXFER] = t >> 8;
	id = (t >> 16) & 7;
      }
      else {
	id = (dbc >> 16) & 7;
      }
      reg[SDID] = id;
      atn = !tgt && (dcmd & 0x01);
      won_arb = true;
      if(!tgt && (id != (reg[SCID] & 7)) && disk[id]) {
	select_done(id);
      }
      else {
	/* nobody answers : SEL stays asserted until the time-out (plus the
	 * 200us selection abort time), counted in guest time */
	uint64_t t = timer_ns(reg[STIME0] & 0x0f);
	sel_pending = true;
	sel_deadline = t ? (host->guest_ns() + t + 200000) : 0;
	if(g_sym_trace) {
	  fprintf(stderr, "sym810: select id %d : no target\n", id);
	}
      }
      return X_DONE;
    }
    case 1:
      if(tgt) {   /* DISCONNECT */
	connected = false;
	tstate = T_FREE;
	return X_DONE;
      }
      /* WAIT DISCONNECT : REQ without a disconnect is an illegal instruction (5-15) */
      if(!connected) {
	return X_DONE;
      }
      if(!ack_held && (tstate != T_FREE)) {
	illegal();
	return X_HALT;
      }
      return X_BLOCK;
    case 2: /* WAIT RESELECT / WAIT SELECT : nothing ever (re)selects us; SIGP takes the alternate */
      if(istat & IS_SIGP) {
	w32(DSP, alt);
	return X_DONE;
      }
      return X_BLOCK;
    case 3: /* SET : ACK<6>, ATN<3>, target mode<9>, carry<10> */
      if((dbc & 0x40) && connected) {
	ack_held = true;
      }
      if((dbc & 0x08) && !tgt) {
	atn = true;
      }
      if(dbc & 0x200) {
	reg[SCNTL0] |= 0x01;
      }
      if(dbc & 0x400) {
	carry = true;
      }
      return X_DONE;
    case 4: /* CLEAR */
      if(dbc & 0x08) {
	atn = false;
      }
      if(dbc & 0x200) {
	reg[SCNTL0] &= ~0x01;
      }
      if(dbc & 0x400) {
	carry = false;
      }
      if(dbc & 0x40) {
	target_release_ack();
      }
      return running ? X_DONE : X_HALT;
    default:
      illegal();
      return X_HALT;
    }
}

/* Read/Write instructions (6-13, Table 6-1) : opcode 101 SFBR op data8 ->
 * register, 110 register op data8 -> SFBR, 111 register op data8 ->
 * register.  operator 000 : the table gives "move data8" for all three; the
 * SCRIPTS idioms MOVE SFBR TO reg (101/000) and MOVE reg TO SFBR (110/000)
 * that drivers use need the source to pass through, so 000 is data8 only for
 * opcode 111 and the source register otherwise.  shifts go through the
 * carry; ADD sets the carry from bit 8 */
int sym810_t::exec_rw() {
  uint8_t dcmd = reg[DCMD];
  int opc = (dcmd >> 3) & 7;
  int oper = dcmd & 7;
  uint32_t dbc = r32(DBC);
  uint32_t a = (dbc >> 16) & 0x7f;
  uint8_t d8 = dbc >> 8;
  uint8_t src = (opc == 5) ? reg[SFBR] : read8(a);
  uint8_t res;
  switch(oper)
    {
    case 0:
      res = (opc == 7) ? d8 : src;
      if((opc != 7) && (d8 != 0)) {
	fprintf(stderr, "sym810: R/W opcode %d operator 000 with data %02x at %08x\n", opc, d8, r32(DSP) - 8);
      }
      break;
    case 1:
      res = (src << 1) | (carry ? 1 : 0);
      carry = (src & 0x80) != 0;
      break;
    case 2:
      res = src | d8;
      break;
    case 3:
      res = src ^ d8;
      break;
    case 4:
      res = src & d8;
      break;
    case 5:
      res = (src >> 1) | (carry ? 0x80 : 0);
      carry = (src & 1) != 0;
      break;
    case 6: {
      uint32_t sum = static_cast<uint32_t>(src) + d8;
      res = sum;
      carry = (sum >> 8) != 0;
      break;
    }
    default: {
      uint32_t sum = static_cast<uint32_t>(src) + d8 + (carry ? 1 : 0);
      res = sum;
      carry = (sum >> 8) != 0;
      break;
    }
    }
  if((opc == 6) || (a == SFBR)) {
    reg[SFBR] = res;
  }
  else {
    write8(a, res);
  }
  return running ? X_DONE : X_HALT;
}

/* Transfer Control (6-15) : JUMP, CALL, RETURN, INT.  carry test, or phase
 * compare (SREQ/-latched phase; ATN in target mode) and/or data compare
 * (SFBR against data, mask bits ignored), optionally after waiting for a
 * valid phase.  with both compares the manual's rule : both true to branch on
 * true, both false to branch on false.  relative addressing (bit 23) is DSP
 * (already past this instruction) + DSPS<23:0>, not for RETURN / INT */
int sym810_t::exec_transfer() {
  uint8_t dcmd = reg[DCMD];
  int op = (dcmd >> 3) & 7;
  uint32_t dbc = r32(DBC) & 0xffffff;
  bool carry_test = (dbc >> 21) & 1;
  bool intfly = (dbc >> 20) & 1;
  bool if_true = (dbc >> 19) & 1;
  bool cmp_data = (dbc >> 18) & 1;
  bool cmp_phase = (dbc >> 17) & 1;
  bool wait = (dbc >> 16) & 1;
  uint8_t mask = dbc >> 8;
  uint8_t data = dbc;
  if((op > 3) || (carry_test && (cmp_data || cmp_phase))) {
    illegal();
    return X_HALT;
  }
  if(wait && !carry_test) {
    int w = bus_wait();
    if(w != X_DONE) {
      return w;
    }
    phase_latch = target_phase();
  }
  bool pm = (reg[SCNTL0] & 1) ? atn : (phase_latch == (dcmd & 7));
  bool dm = ((reg[SFBR] ^ data) & ~mask) == 0;
  bool taken;
  if(carry_test) {
    taken = carry == if_true;
  }
  else if(cmp_phase && cmp_data) {
    taken = if_true ? (pm && dm) : (!pm && !dm);
  }
  else if(cmp_phase) {
    taken = pm == if_true;
  }
  else if(cmp_data) {
    taken = dm == if_true;
  }
  else {
    taken = if_true;
  }
  uint32_t dsp = r32(DSP);
  uint32_t target = r32(DSPS);
  if(dbc & 0x800000) {
    target = dsp + sext24(target);
    adder = target;
  }
  if(!taken) {
    return X_DONE;
  }
  switch(op)
    {
    case 0: /* JUMP */
      w32(DSP, target);
      return X_DONE;
    case 1: /* CALL : the return address goes to TEMP (one level, not a stack) */
      w32(TEMP, dsp);
      w32(DSP, target);
      return X_DONE;
    case 2: /* RETURN */
      w32(DSP, r32(TEMP));
      return X_DONE;
    default: /* INT : DSPS holds the vector; INTFLY sets ISTAT INTF and runs on */
      if(intfly) {
	istat |= IS_INTF;
	update_irq();
	return X_DONE;
      }
      post_dma(DS_SIR);
      return X_HALT;
    }
}

/* Memory Move (6-21) : DBC<23:0> bytes from DSPS to the third longword,
 * source / destination in I/O space per DMODE SIOM / DIOM.  bits 29-24 must
 * be zero (Load/Store are 53C810A and later); source and destination must
 * share A<1:0>.  an address in the chip's own BARs reaches its registers
 * (the host routes it back) */
int sym810_t::exec_memory_move() {
  uint8_t dcmd = reg[DCMD];
  uint32_t n = r32(DBC) & 0xffffff;
  uint32_t src = r32(DSPS);
  uint32_t dst = mm_dst;
  if((dcmd & 0x3f) || ((src ^ dst) & 3)) {
    illegal();
    return X_HALT;
  }
  bool sio = (reg[DMODE] & 0x20) != 0;
  bool dio = (reg[DMODE] & 0x10) != 0;
  uint8_t buf[4096];
  while(n != 0) {
    uint32_t c = std::min<uint32_t>(n, sizeof(buf));
    if(!host->pci_master_read(src, buf, c, sio) || !host->pci_master_write(dst, buf, c, dio)) {
      post_dma(DS_BF);
      return X_HALT;
    }
    src += c;
    dst += c;
    n -= c;
  }
  w32(DNAD, dst);
  return running ? X_DONE : X_HALT;
}

/* ---- the virtual bus and its target ---- */

/* MSG C/D I/O the target drives */
int sym810_t::target_phase() const {
  switch(tstate)
    {
    case T_MSG_OUT: return PH_MSG_OUT;
    case T_COMMAND: return PH_COMMAND;
    case T_DATA_IN: return PH_DATA_IN;
    case T_DATA_OUT: return PH_DATA_OUT;
    case T_STATUS: return PH_STATUS;
    case T_MSG_IN: return PH_MSG_IN;
    default: return 0;
    }
}

void sym810_t::target_set_phase(int st) {
  tstate = st;
  if(st == T_FREE) {
    disconnect();
    return;
  }
  phase_latch = target_phase();
}

/* the target asserts REQ in its current phase unless it waits for ACK to be
 * released; ATN asserted at that point sends it to MESSAGE OUT first */
bool sym810_t::target_req() {
  if(!connected || ack_held || (tstate == T_FREE)) {
    return false;
  }
  if(atn && (tstate != T_MSG_OUT)) {
    t_resume = tstate;
    target_set_phase(T_MSG_OUT);
  }
  return true;
}

void sym810_t::select_done(int id) {
  connected = true;
  tid = id;
  ldsc = false;
  reg[SCNTL2] |= 0x80;   /* SDU : set by a successful selection (5-8) */
  t_have_cmd = false;
  t_cdb_n = 0;
  t_msgout_n = 0;
  t_msgin_n = t_msgin_pos = 0;
  t_free_after = false;
  t_cmd.lun = 0;
  t_resume = T_COMMAND;
  if(g_sym_trace) {
    fprintf(stderr, "sym810: select id %d%s\n", id, atn ? " with ATN" : "");
  }
  target_set_phase(atn ? T_MSG_OUT : T_COMMAND);
  post_scsi(S0_CMP, 0);   /* full arbitration and selection complete */
}

/* the target releases BSY.  with SCNTL2 SDU still set the core did not
 * expect it : UDC (fatal) */
void sym810_t::disconnect() {
  bool was = connected;
  connected = false;
  tstate = T_FREE;
  ack_held = false;
  atn = false;
  ldsc = true;
  if(g_sym_trace) {
    fprintf(stderr, "sym810: id %d bus free\n", tid);
  }
  if(was && (reg[SCNTL2] & 0x80)) {
    post_scsi(S0_UDC, 0);
  }
}

/* SRST/ asserted by SCNTL1 RST : every target drops off the bus; RST is
 * edge-triggered (5-32) */
void sym810_t::bus_reset() {
  connected = false;
  tstate = T_FREE;
  ack_held = false;
  atn = false;
  sel_pending = false;
  post_scsi(S0_RST, 0);
}

/* CLEAR ACK after a MESSAGE IN byte : the target moves on.  with ATN up the
 * initiator wants to answer the message, so MESSAGE OUT comes first */
void sym810_t::target_release_ack() {
  if(!ack_held) {
    return;
  }
  ack_held = false;
  if(!connected || (tstate != T_MSG_IN) || (t_msgin_pos < t_msgin_n)) {
    return;
  }
  int next = t_free_after ? T_FREE : t_resume;
  t_msgin_n = t_msgin_pos = 0;
  t_free_after = false;
  if(atn) {
    t_resume = next;
    target_set_phase(T_MSG_OUT);
    return;
  }
  target_set_phase(next);
}

/* the initiator dropped ATN with the last MESSAGE OUT byte : IDENTIFY sets
 * the LUN, ABORT / BUS DEVICE RESET end the connection, NOP and MESSAGE
 * REJECT are taken, everything else (SDTR / WDTR and other extended
 * messages, queue tags) is answered with MESSAGE REJECT */
void sym810_t::target_after_msgout() {
  bool reject = false;
  bool drop = false;
  int i = 0;
  while(i < t_msgout_n) {
    uint8_t m = t_msgout[i];
    if(m & 0x80) {
      t_cmd.lun = m & 7;
      i++;
    }
    else if(m == 0x01) {
      reject = true;
      i += 2 + ((i + 1 < t_msgout_n) ? t_msgout[i + 1] : 0);
    }
    else if((m == 0x06) || (m == 0x0c)) {
      drop = true;
      i++;
    }
    else if((m == 0x07) || (m == 0x08)) {
      i++;
    }
    else if((m >= 0x20) && (m <= 0x2f)) {
      reject = true;
      i += 2;
    }
    else {
      reject = true;
      i++;
    }
  }
  if(g_sym_trace) {
    fprintf(stderr, "sym810: msg out");
    for(int j = 0; j < t_msgout_n; j++) {
      fprintf(stderr, " %02x", t_msgout[j]);
    }
    fprintf(stderr, "%s\n", reject ? " -> MESSAGE REJECT" : "");
  }
  t_msgout_n = 0;
  if(drop) {
    t_have_cmd = false;
    reg[SCNTL2] &= ~0x80;   /* an expected disconnect */
    target_set_phase(T_FREE);
    return;
  }
  if(reject) {
    t_msgin[0] = 0x07;
    t_msgin_n = 1;
    t_msgin_pos = 0;
    t_free_after = false;
    target_set_phase(T_MSG_IN);
    return;
  }
  target_set_phase(t_resume);
}

/* the CDB is complete : the disk decodes it */
void sym810_t::target_command() {
  t_cmd.cdb_len = t_cdb_need;
  t_have_cmd = true;
  t_data_pos = 0;
  disk[tid]->command(t_cmd);
  if(g_sym_trace) {
    fprintf(stderr, "sym810: id %d lun %d cdb", tid, t_cmd.lun);
    for(int i = 0; i < t_cdb_need; i++) {
      fprintf(stderr, " %02x", t_cmd.cdb[i]);
    }
    fprintf(stderr, " -> %s %zu bytes, status %02x\n", t_cmd.data_out ? "out" : "in", t_cmd.data.size(), t_cmd.status);
  }
  t_resume = T_STATUS;
  if(t_cmd.data.empty()) {
    target_status();
  }
  else {
    target_set_phase(t_cmd.data_out ? T_DATA_OUT : T_DATA_IN);
  }
}

void sym810_t::target_status() {
  t_resume = T_STATUS;
  target_set_phase(T_STATUS);
}

uint32_t sym810_t::target_in_avail() const {
  switch(tstate)
    {
    case T_DATA_IN: return static_cast<uint32_t>(t_cmd.data.size()) - t_data_pos;
    case T_STATUS: return 1;
    case T_MSG_IN: return t_msgin_n - t_msgin_pos;
    default: return 0;
    }
}

uint32_t sym810_t::target_out_room() const {
  switch(tstate)
    {
    case T_MSG_OUT: return sizeof(t_msgout);
    case T_COMMAND: return t_cdb_n ? static_cast<uint32_t>(t_cdb_need - t_cdb_n) : 1;
    case T_DATA_OUT: return static_cast<uint32_t>(t_cmd.data.size()) - t_data_pos;
    default: return 0;
    }
}

/* target -> initiator.  last : the final byte of the initiator's Block Move,
 * whose ACK stays asserted in MESSAGE IN */
void sym810_t::target_get(uint8_t *buf, uint32_t n, bool last) {
  switch(tstate)
    {
    case T_DATA_IN:
      memcpy(buf, t_cmd.data.data() + t_data_pos, n);
      t_data_pos += n;
      if(t_data_pos == t_cmd.data.size()) {
	target_status();
      }
      return;
    case T_STATUS:
      buf[0] = t_cmd.status;
      t_msgin[0] = 0x00;   /* COMMAND COMPLETE */
      t_msgin_n = 1;
      t_msgin_pos = 0;
      t_free_after = true;
      t_have_cmd = false;
      target_set_phase(T_MSG_IN);
      return;
    case T_MSG_IN:
      memcpy(buf, t_msgin + t_msgin_pos, n);
      t_msgin_pos += n;
      ack_held = true;
      if(!last) {
	target_release_ack();
      }
      return;
    default:
      return;
    }
}

/* initiator -> target */
void sym810_t::target_put(const uint8_t *buf, uint32_t n) {
  switch(tstate)
    {
    case T_MSG_OUT:
      for(uint32_t i = 0; i < n; i++) {
	if(t_msgout_n < static_cast<int>(sizeof(t_msgout))) {
	  t_msgout[t_msgout_n++] = buf[i];
	}
      }
      if(!atn) {
	target_after_msgout();
      }
      return;
    case T_COMMAND:
      if(t_cdb_n == 0) {
	t_cdb_need = cdb_len(buf[0]);
      }
      memcpy(t_cmd.cdb + t_cdb_n, buf, n);
      t_cdb_n += n;
      if(t_cdb_n == t_cdb_need) {
	t_cdb_n = 0;
	target_command();
      }
      return;
    case T_DATA_OUT:
      memcpy(t_cmd.data.data() + t_data_pos, buf, n);
      t_data_pos += n;
      if(t_data_pos == t_cmd.data.size()) {
	disk[tid]->write_done(t_cmd);
	target_status();
      }
      return;
    default:
      return;
    }
}
