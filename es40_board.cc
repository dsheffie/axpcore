/* ES40 platform model : see es40_board.hh.  register semantics follow
 * ES40-Emu (golden), with its Tsunami HRM citations kept. */
#include "es40_board.hh"
#include <cstdio>
#include <cstdlib>
#include <cstring>

es40_board_t::es40_board_t(alpha_state_t *s_, uint32_t mem_bits_) : s(s_), mem_bits(mem_bits_) {
  /* Tsunami::reset_chipset */
  cchip.csc = 0x3142444014157803UL;
  cchip.misc = 0x0000000800000000UL;
  for(int i = 0; i < 4; i++) {
    cchip.dim[i] = 0;
  }
  cchip.drir = 0;
  dchip.drev = 0x01;
  dchip.dsc = 0x43;
  dchip.dsc2 = 0x03;
  dchip.str = 0x25;
  for(int i = 0; i < 2; i++) {
    for(int j = 0; j < 4; j++) {
      pchip[i].wsba[j] = 0;
      pchip[i].wsm[j] = 0;
      pchip[i].tba[j] = 0;
    }
    pchip[i].wsba[3] = 2;   /* SG always enabled */
    pchip[i].plat = 0;
    pchip[i].perr = 0;
    pchip[i].perrmask = 0;
  }
  pchip[0].pctl = 0x0000104401440081UL;
  pchip[1].pctl = 0x0000504401440081UL;
  tig.fw_write = 0;
  tig.halt_a = 0;
  tig.halt_b = 0;
  tig.mod_info = 0;
  for(int i = 0; i < 5; i++) {
    tig.ipcr[i] = 0;
  }
  dpr_init();
}

/* SPD image for one registered-ECC PC100 SDRAM DIMM : the contents
 * ES40-Emu presents (system/i2c_spd.cpp build_sdram_spd) */
static void build_spd(uint8_t *b, uint32_t mb) {
  uint8_t rows = 13, cols = 10, ranks = 2;
  switch(mb)
    {
    case 8:    rows = 10; cols = 8;  ranks = 1; break;
    case 16:   rows = 11; cols = 8;  ranks = 1; break;
    case 32:   rows = 11; cols = 9;  ranks = 1; break;
    case 64:   rows = 12; cols = 9;  ranks = 1; break;
    case 128:  rows = 13; cols = 9;  ranks = 1; break;
    case 256:  rows = 13; cols = 10; ranks = 2; break;
    case 512:  rows = 14; cols = 10; ranks = 2; break;
    case 1024: rows = 14; cols = 10; ranks = 2; break;
    default: break;
    }
  memset(b, 0, 256);
  b[0] = 0x80;   /* bytes used */
  b[1] = 0x08;   /* SPD revision */
  b[2] = 0x04;   /* SDR SDRAM */
  b[3] = rows;
  b[4] = cols;
  b[5] = 0x22;   /* registered + ECC */
  b[6] = 0x04;   /* device banks */
  b[7] = 64;     /* data width */
  b[9] = 20;     /* tAA */
  b[10] = 2;
  b[11] = 8;     /* ECC width */
  b[17] = ranks;
  b[18] = 20;    /* tRCD */
  b[19] = 20;    /* tRP */
  b[20] = 10;    /* tCK */
  b[21] = 10;
  b[22] = 45;    /* tRAS */
  b[23] = 0x06;  /* CL 2, 3 */
  uint8_t sum = 0;
  for(int i = 0; i <= 62; i++) {
    sum += b[i];
  }
  b[63] = 0x100 - sum;
}

static uint8_t to_bcd(int v) {
  return ((v / 10) << 4) | (v % 10);
}

/* ES40-Emu CDPR::init for one CPU at 500 MHz, boot time fixed at
 * 2026-01-01 00:00:00 (the golden config's "time"), DIMMs as ES40-Emu
 * lays them out : total/4 per DIMM (<= 1GB), one array per 8 DIMMs */
void es40_board_t::dpr_init() {
  memset(dpr, 0, sizeof(dpr));
  uint32_t total_mb = 1u << (mem_bits - 20);
  uint32_t dimm_mb = (total_mb / 4 > 1024) ? 1024 : total_mb / 4;
  uint32_t n_dimms = total_mb / dimm_mb;
  int n_arrays = (n_dimms + 7) / 8;
  int dimms_per_array = n_dimms / n_arrays;
  const uint32_t mhz = 500;
  dpr[0x00] = 1;      /* EV6 BIST */
  dpr[0x01] = 0x80;   /* SROM status (cpu 0) */
  dpr[0x02] = 1;      /* STR */
  dpr[0x03] = 1;      /* CSC */
  dpr[0x04] = 1;      /* Pchip0 */
  dpr[0x05] = 1;      /* Pchip1 */
  dpr[0x06] = 1;      /* DIMx */
  dpr[0x07] = 1;      /* TIG bus */
  dpr[0x08] = 0xdd;   /* DPR test started */
  dpr[0x09] = 1;      /* DPR status */
  dpr[0x0a] = 0xff;   /* CPU speed status */
  dpr[0x0b] = mhz % 256;
  dpr[0x0c] = mhz / 256;
  dpr[0x10] = to_bcd(0);    /* hour */
  dpr[0x11] = to_bcd(0);    /* min */
  dpr[0x12] = to_bcd(0);    /* sec */
  dpr[0x13] = to_bcd(1);    /* mday */
  dpr[0x14] = to_bcd(1);    /* month */
  dpr[0x15] = to_bcd(26);   /* year - 2000 */
  dpr[0x16] = 0;
  dpr[0x1e] = 0x80;   /* CPU SROM sync */
  dpr[0x1f] = 8;      /* cache MB */
  uint8_t spd[256];
  build_spd(spd, dimm_mb);
  for(int a = 0; a < n_arrays; a++) {
    dpr[0x80 + 2*a] = ((dimms_per_array == 8) ? 0xf0 : 0x40) | a;
    uint8_t sz = dimm_mb / 64;
    dpr[0x81 + 2*a] = sz ? sz : 1;
    for(int d = 1; d <= dimms_per_array; d++) {
      memcpy(&dpr[0x100 * (a*8 + d)], spd, 256);
    }
  }
  dpr[0x90] = 0xff;   /* psu / vterm present */
  dpr[0x92] = 0x07;   /* ac inputs valid */
  for(int i = 0x93; i <= 0x99; i++) {
    dpr[i] = 0x25;    /* temperatures, C */
  }
  for(int i = 0x9a; i <= 0x9f; i++) {
    dpr[i] = 0x8b;    /* fan speeds */
  }
  uint8_t in_set = (dimms_per_array == 8) ? 0xff : 0x0f;
  for(int m = 0; m < 4; m++) {
    dpr[0xab + m] = (m < n_arrays) ? static_cast<uint8_t>(~in_set) : 0xff;
  }
  dpr[0xaf] = 0x0e;   /* MMB I2Cs read + CPU 0 (1 CPU) */
  dpr[0xba] = 0xba;   /* i2c finished */
  dpr[0xbd] = 0x07;
  dpr[0xda] = 0xaa;   /* TIG load success */
  static const uint8_t psu[3][8] = {
    {0xf4, 0x45, 0x51, 0x37, 0x8b, 0xd6, 0x49, 0x4b},
    {0xf5, 0x45, 0x51, 0x37, 0x8b, 0xd6, 0x49, 0x4b},
    {0xf6, 0x45, 0x51, 0x37, 0x8b, 0xd6, 0x49, 0x4b},
  };
  for(int p = 0; p < 3; p++) {
    memcpy(&dpr[0xdb + 9*p], psu[p], 8);
  }
  static const char ver[] = "V2.22G\0\0\0V10V10";
  memcpy(&dpr[0x3000], ver, 15);
  dpr[0x3400] = 8;
  dpr[0x3401] = 8;
  dpr[0x3418] = 0xff;   /* cpu 0 waiting-to-jump */
  for(int a = 0; a < 4; a++) {
    for(int j = 0; j < 8; j++) {
      uint8_t status = ((a < n_arrays) && (j < dimms_per_array)) ? 0 : 1;
      dpr[0x34a0 + a*8 + j] = (status << 5) | (a << 3) | j;
    }
  }
}

/* RMC mailbox (ES40-Emu CDPR::WriteMem) */
void es40_board_t::dpr_write(uint32_t a, uint8_t v) {
  dpr[a] = v;
  switch(a)
    {
    case 0xff: /* command : 0xfe code, 0xfb:fa qualifier/address, 0xf9 size */
      dpr[0xfd] = dpr[0xff];
      switch(dpr[0xfe])
	{
	case 1: { /* FRU write */
	  uint8_t q = dpr[0xfb];
	  bool ok = ((q >= 0x01) && (q <= 0x2a) && !((q >= 0x22) && (q <= 0x24))) ||
	    (q == 0x31) || (q == 0x32) || (q == 0x33) || ((q >= 0x3b) && (q <= 0x3f));
	  if(ok) {
	    for(int i = 0; i < dpr[0xf9] + 1; i++) {
	      dpr[q * 0x100 + dpr[0xfa] + i] = dpr[0x3500 + dpr[0xfa] + i];
	    }
	    dpr[0xfc] = 0;
	  }
	  else {
	    dpr[0xfc] = 0x80;
	  }
	  break;
	}
	case 2: /* baud rate */
	  dpr[0xfc] = 0;
	  break;
	case 3: { /* OCP message */
	  char buf[17];
	  memcpy(buf, &dpr[0x3500], 16);
	  buf[16] = 0;
	  fprintf(stderr, "%%DPR-I-OCP: OCP message: [%s]\n", buf);
	  dpr[0xfc] = 0;
	  break;
	}
	default: /* 0xf0 (RMC flash) included : ES40-Emu ends at 0x81 */
	  dpr[0xfc] = 0x81;
	  break;
	}
      break;
    case 0xfd: /* end of command */
      dpr[0xff] = dpr[0xfd];
      break;
    default:
      break;
    }
}

void es40_board_t::unmodelled(const char *what, uint64_t pa, int bytes, bool wr, uint64_t v) {
  if(wr) {
    fprintf(stderr, "alpha_iss[es40]: unmodelled %s write%d pa %lx <- %lx at pc %lx, icnt %lu\n",
	    what, bytes * 8, pa, v, s->pc, s->icnt);
  }
  else {
    fprintf(stderr, "alpha_iss[es40]: unmodelled %s read%d pa %lx at pc %lx, icnt %lu\n",
	    what, bytes * 8, pa, s->pc, s->icnt);
  }
  exit(3);
}

/* PERROR (Tsunami HRM Table 10-42) : flags CRE<11> UECC<10> NDS<8>..LOST<0>
 * are W1C, INFO <63:16> RO */
static const uint64_t PERR_FLAGS = 0xdffUL;
static const uint64_t PERR_INFO = 0xffffffffffff0000UL;

/* ---- Cchip (Tsunami HRM 10.2.2) ---- */
uint64_t es40_board_t::cchip_read(uint32_t a) {
  switch(a)
    {
    case 0x000: /* CSC */
      return cchip.csc;
    case 0x080: /* MISC : CPUID [1:0] */
      return cchip.misc | 0;
    case 0x100:
    case 0x140:
    case 0x180:
    case 0x1c0: { /* AAR0-3 : up to 4 arrays of at most 8GB, base in ADDR<34:24> */
      int arr = (a >> 6) & 3;
      uint32_t arr_bits = (mem_bits > 33) ? 33 : mem_bits;
      int n_arr = 1 << (mem_bits - arr_bits);
      if(arr >= n_arr) {
	return 0;
      }
      return (static_cast<uint64_t>(arr) << arr_bits) | (static_cast<uint64_t>(arr_bits - 23) << 12);
    }
    case 0x200:
    case 0x240:
    case 0x600:
    case 0x640: /* DIM0-3 */
      return cchip.dim[((a >> 9) & 2) | ((a >> 6) & 1)];
    case 0x280:
    case 0x2c0:
    case 0x680:
    case 0x6c0: /* DIR0-3 */
      return cchip.drir & cchip.dim[((a >> 9) & 2) | ((a >> 6) & 1)];
    case 0x300: /* DRIR */
      return cchip.drir;
    default:
      unmodelled("cchip", 0x801a0000000UL | a, 8, false, 0);
    }
}

void es40_board_t::cchip_write(uint32_t a, uint64_t v) {
  switch(a)
    {
    case 0x000: /* CSC : RW fields per HRM Table 10-10 */
      cchip.csc &= ~0x077777ffff3f0000UL;
      cchip.csc |= v & 0x077777ffff3f0000UL;
      return;
    case 0x080: /* MISC */
      cchip.misc |= v & 0x00000f0000f00000UL;    /* W1S */
      cchip.misc &= ~(v & 0x0000000010000ff0UL); /* W1C */
      if(v & 0x0000000001000000UL) {
	cchip.misc &= ~0x0000000000ff0000UL;     /* arbitration clear */
      }
      if((v & 0x00000000000f0000UL) && !(cchip.misc & 0x00000000000f0000UL)) {
	cchip.misc |= v & 0x00000000000f0000UL;  /* arbitration won */
      }
      if(v & 0xff00UL) {
	unmodelled("cchip MISC IPI", 0x801a0000080UL, 8, true, v);
      }
      return;
    case 0x200:
    case 0x240:
    case 0x600:
    case 0x640: /* DIM0-3 */
      cchip.dim[((a >> 9) & 2) | ((a >> 6) & 1)] = v;
      recompute_irqs();
      return;
    default:
      unmodelled("cchip", 0x801a0000000UL | a, 8, true, v);
    }
}

/* ---- Dchip (Tsunami HRM 10.2.3) : byte registers replicated across the quad ---- */
uint8_t es40_board_t::dchip_read(uint32_t a) {
  switch(a)
    {
    case 0x800: return dchip.dsc;
    case 0x840: return dchip.str;
    case 0x880: return dchip.drev;
    case 0x8c0: return dchip.dsc2;
    default:
      unmodelled("dchip", 0x801b0000000UL | a, 8, false, 0);
    }
}

/* ---- Pchip (Tsunami HRM 10.2.5) ---- */
uint64_t es40_board_t::pchip_read(int n, uint32_t a) {
  switch(a)
    {
    case 0x000: case 0x040: case 0x080: case 0x0c0:
      return pchip[n].wsba[(a >> 6) & 3];
    case 0x100: case 0x140: case 0x180: case 0x1c0:
      return pchip[n].wsm[(a >> 6) & 3];
    case 0x200: case 0x240: case 0x280: case 0x2c0:
      return pchip[n].tba[(a >> 6) & 3];
    case 0x300:
      return pchip[n].pctl;
    case 0x340:
      return pchip[n].plat;
    case 0x3c0: /* PERROR */
      return pchip[n].perr & (PERR_INFO | PERR_FLAGS);
    case 0x400: /* PERRMASK : bits 63:12 RAZ (Table 10-43) */
      return pchip[n].perrmask & 0xfff;
    case 0x440: /* PERRSET : WO, reads 0 */
    case 0x480: /* TLBIV */
    case 0x4c0: /* TLBIA */
    case 0x500: /* PMONCTL (not modelled, power-on 0) */
    case 0x540: /* PMONCNT */
    case 0x800: /* PCI reset */
      return 0;
    default:
      unmodelled("pchip", (n ? 0x80380000000UL : 0x80180000000UL) | a, 8, false, 0);
    }
}

void es40_board_t::pchip_write(int n, uint32_t a, uint64_t v) {
  switch(a)
    {
    case 0x000: case 0x040: case 0x080:
      pchip[n].wsba[(a >> 6) & 3] = v & 0x00000000fff00003UL;
      return;
    case 0x0c0: /* WSBA3 : SG <1> RO = 1 (Table 10-36) */
      pchip[n].wsba[3] = (v & 0x00000080fff00001UL) | 2;
      return;
    case 0x100: case 0x140: case 0x180: case 0x1c0:
      pchip[n].wsm[(a >> 6) & 3] = v & 0x00000000fff00000UL;
      return;
    case 0x200: case 0x240: case 0x280: case 0x2c0:
      pchip[n].tba[(a >> 6) & 3] = v & 0x00000007fffffc00UL;
      return;
    case 0x300: /* PCTL : preserve RO fields (Table 10-40) */
      pchip[n].pctl &= 0xffffe300ff000000UL;
      pchip[n].pctl |= v & 0x00001cff00fcffffUL;
      return;
    case 0x340:
      pchip[n].plat = v;
      return;
    case 0x3c0: /* PERROR : W1C flags */
      pchip[n].perr &= ~(v & PERR_FLAGS);
      pchip_error_irqs();
      return;
    case 0x400:
      pchip[n].perrmask = v & 0xfff;
      return;
    case 0x440: /* PERRSET : sets flags, INFO copied (Table 10-44) */
      pchip_latch_error(n, v);
      return;
    case 0x480: /* TLBIV / TLBIA : no scatter-gather TLB modelled */
    case 0x4c0:
      return;
    case 0x800: /* PCI reset (Tsunami HRM 8.7) : resets this hose's devices - none yet */
      return;
    default:
      unmodelled("pchip", (n ? 0x80380000000UL : 0x80180000000UL) | a, 8, true, v);
    }
}

void es40_board_t::cpu_irq(int line, bool level) {
  if(irq_slaved) {
    return;
  }
  if(level) {
    s->eir |= 1UL << line;
  }
  else {
    s->eir &= ~(1UL << line);
  }
}

/* Tsunami HRM 6.3 : DRIR & DIMn -> DIRn; DIR<55:0> drives b_irq<1>,
 * DIR<63:58> drives b_irq<0> (errors).  cpu 0 only. */
void es40_board_t::recompute_irqs() {
  uint64_t dir = cchip.drir & cchip.dim[0];
  cpu_irq(1, (dir & 0x00ffffffffffffffUL) != 0);
  cpu_irq(0, (dir & 0xfc00000000000000UL) != 0);
}

/* Pchip0 errors -> DRIR<62>, Pchip1 -> DRIR<61> */

void es40_board_t::pchip_error_irqs() {
  cchip.drir &= ~0x6000000000000000UL;
  for(int n = 0; n < 2; n++) {
    if(pchip[n].perr & PERR_FLAGS) {
      cchip.drir |= 1UL << (62 - n);
    }
  }
  recompute_irqs();
}

/* a new error : enabled flags latch with their INFO; a second error
 * while one is logged only sets LOST (HRM 10.2.5.6-8) */
void es40_board_t::pchip_latch_error(int n, uint64_t v) {
  uint64_t flags = v & pchip[n].perrmask & PERR_FLAGS;
  if(flags == 0) {
    return;
  }
  if(pchip[n].perr & PERR_FLAGS) {
    pchip[n].perr |= pchip[n].perrmask & 1;
  }
  else {
    pchip[n].perr = (v & PERR_INFO) | flags;
  }
  pchip_error_irqs();
}

/* ---- TIGbus (ES40 module registers; System_es40.cpp) ---- */

/* the per-CPU halt-interrupt lines (irq_h[4]) are level : bit n of
 * ttcr | ev6_halt is CPU n's line */
void es40_board_t::tig_update_halt_lines() {
  cpu_irq(4, ((tig.halt_a | tig.halt_b) & 1) != 0);
}

uint8_t es40_board_t::tig_read(uint32_t a) {
  switch(a)
    {
    case 0x30000000: return 0;             /* trr */
    case 0x30000040: return tig.fw_write;  /* smir */
    case 0x30000100: return tig.mod_info;  /* mod_info */
    case 0x300003c0: return tig.halt_a;    /* ttcr */
    case 0x30000440:                       /* clr_irq4 */
    case 0x30000480:                       /* clr_pwr_flt_det */
      return 0;
    case 0x300005c0: return tig.halt_b;    /* ev6_halt */
    case 0x30000a00: case 0x30000a40: case 0x30000a80: case 0x30000ac0: case 0x30000b00:
      return tig.ipcr[(a - 0x30000a00) >> 6];
    case 0x38000180: return 0xfe;          /* arbiter revision */
    default:
      unmodelled("tig", 0x80100000000UL | a, 1, false, 0);
    }
}

void es40_board_t::tig_write(uint32_t a, uint8_t v) {
  switch(a)
    {
    case 0x30000000:                       /* trr */
    case 0x30000440:                       /* clr_irq4 */
    case 0x30000480:                       /* clr_pwr_flt_det */
      return;
    case 0x30000040: tig.fw_write = v; return;
    case 0x300003c0: /* ttcr */
      tig.halt_a = v;
      tig_update_halt_lines();
      return;
    case 0x300005c0: /* ev6_halt */
      tig.halt_b = v;
      tig_update_halt_lines();
      return;
    case 0x30000100: tig.mod_info = v; return;
    case 0x30000a00: case 0x30000a40: case 0x30000a80: case 0x30000ac0: case 0x30000b00:
      tig.ipcr[(a - 0x30000a00) >> 6] = v;
      return;
    default:
      unmodelled("tig", 0x80100000000UL | a, 1, true, v);
    }
}

/* ---- physical address decode (Tsunami::read_unmapped order) ---- */
uint64_t es40_board_t::io_read(uint64_t pa, int bytes) {
  if((pa >= 0x801a0000000UL) && (pa <= 0x801afffffffUL)) {
    return cchip_read(pa & 0xfffffff);
  }
  if((pa >= 0x80180000000UL) && (pa <= 0x8018fffffffUL)) {
    return pchip_read(0, pa & 0xfffffff);
  }
  if((pa >= 0x80380000000UL) && (pa <= 0x8038fffffffUL)) {
    return pchip_read(1, pa & 0xfffffff);
  }
  if((pa >= 0x801b0000000UL) && (pa <= 0x801bfffffffUL)) {
    return dchip_read(pa & 0xfffffff) * 0x0101010101010101UL;
  }
  if((pa >= 0x80110000000UL) && (pa < 0x80110100000UL)) {
    return dpr[(pa - 0x80110000000UL) >> 6];
  }
  if((pa >= 0x80130000000UL) && (pa <= 0x8013fffffffUL)) {
    return tig_read(pa & 0x3fffffff);
  }
  unmodelled("physical", pa, bytes, false, 0);
}

void es40_board_t::io_write(uint64_t pa, uint64_t v, int bytes) {
  if((pa >= 0x801a0000000UL) && (pa <= 0x801afffffffUL)) {
    cchip_write(pa & 0xfffffff, v);
    return;
  }
  if((pa >= 0x80180000000UL) && (pa <= 0x8018fffffffUL)) {
    pchip_write(0, pa & 0xfffffff, v);
    return;
  }
  if((pa >= 0x80380000000UL) && (pa <= 0x8038fffffffUL)) {
    pchip_write(1, pa & 0xfffffff, v);
    return;
  }
  if((pa >= 0x80110000000UL) && (pa < 0x80110100000UL)) {
    dpr_write((pa - 0x80110000000UL) >> 6, v);
    return;
  }
  if((pa >= 0x80130000000UL) && (pa <= 0x8013fffffffUL)) {
    tig_write(pa & 0x3fffffff, v);
    return;
  }
  unmodelled("physical", pa, bytes, true, v);
}
