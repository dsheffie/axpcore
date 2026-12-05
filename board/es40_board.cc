/* ES40 platform model : see es40_board.hh.  register semantics follow
 * ES40-Emu (golden), with its Tsunami HRM citations kept. */
#include "es40_board.hh"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>

/* SYM810_TRACE=1 : host accesses to the 53C810's registers (sym810.cc traces
 * its SCRIPTS side under the same knob) */
static const bool g_sym_trace = getenv("SYM810_TRACE") != nullptr;

es40_board_t::es40_board_t(alpha_state_t *s_, uint32_t mem_bits_) : s(s_), mem_bits(mem_bits_) {
  sym.host = this;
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
  sio_reset();
  uart_reset(uart[0], 4);
  uart_reset(uart[1], 3);
  rtc_reset();
  flash.mode = FL_READ;
  memset(flash.mem, 0xff, sizeof(flash.mem));
  pci_reset();
  pic_reset();
  pit_reset();
  dma_reset();
  kbc_reset();
  memset(ide, 0, sizeof(ide));
  ide_reset_chan(0);
  ide_reset_chan(1);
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
  dpr_volatile();
}

/* the fields CDPR::init sets on every power-up (after restoring a saved
 * image) */
void es40_board_t::dpr_volatile() {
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

static bool read_file(const char *fn, uint8_t *buf, size_t n, size_t off) {
  FILE *f = fopen(fn, "rb");
  if(f == nullptr) {
    fprintf(stderr, "alpha_iss[es40]: cannot open %s\n", fn);
    return false;
  }
  bool ok = (fseek(f, off, SEEK_SET) == 0) && (fread(buf, 1, n, f) == n);
  fclose(f);
  if(!ok) {
    fprintf(stderr, "alpha_iss[es40]: %s is too short\n", fn);
  }
  return ok;
}

bool es40_board_t::load_flash(const char *fn) {
  return read_file(fn, flash.mem, sizeof(flash.mem), 0);
}

/* CMOS : register A keeps the 1024 Hz rate (battery backed); 0x17 is
 * ES40-Emu's vga_console flag, false here */
bool es40_board_t::load_toy(const char *fn) {
  if(!read_file(fn, rtc.ram, 256, 0)) {
    return false;
  }
  rtc.ram[0x0a] = 0x26;
  rtc.ram[0x17] = 0;
  return true;
}

bool es40_board_t::load_dpr(const char *fn) {
  if(!read_file(fn, dpr, sizeof(dpr), 12)) {   /* skip u32 magic + 8-byte length */
    return false;
  }
  dpr_volatile();
  return true;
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

/* ---- ALi M1543C super I/O (datasheet 4.4.1, Table 4-4-2) ---- */
void es40_board_t::sio_reset() {
  sio.key_pos = 0;
  sio.config_mode = false;
  sio.index = 0;
  fdc_dor = 0;      /* FDC H/W reset state (Table 4-4-6) */
  fdc_tdr = 0;
  fdc_dsr = 0x02;
  sio_cfg_reset();
}

/* the configuration registers' defaults ("Hard reset, Soft reset default
 * values", datasheet 4.4.1; the two columns agree).  index 02h bit 0 reloads
 * them without leaving configuration mode */
void es40_board_t::sio_cfg_reset() {
  memset(sio.chip, 0, sizeof(sio.chip));
  memset(sio.ldn, 0, sizeof(sio.ldn));
  sio.chip[0x20] = 0x43;  /* ALi device identification (RO) */
  sio.chip[0x21] = 0x15;
  sio.chip[0x2d] = 0x20;
  sio.chip[0x2e] = 0x20;
  /* hard-reset defaults per logical device */
  uint8_t *fdc = sio.ldn[0];
  fdc[0x60] = 0x03; fdc[0x61] = 0xf0; fdc[0x70] = 0x06; fdc[0x74] = 0x02;
  fdc[0xf0] = 0x08; fdc[0xf1] = 0x00; fdc[0xf2] = 0xff; fdc[0xf4] = 0x00;
  uint8_t *lpt = sio.ldn[3];
  lpt[0x60] = 0x03; lpt[0x61] = 0x78; lpt[0x70] = 0x05; lpt[0x74] = 0x04;
  lpt[0xf0] = 0x8c; lpt[0xf1] = 0x85;
  uint8_t *u1 = sio.ldn[4];
  u1[0x60] = 0x03; u1[0x61] = 0xf8; u1[0x70] = 0x04;
  u1[0xf0] = 0x00; u1[0xf1] = 0x00; u1[0xf2] = 0x0c;
  uint8_t *u2 = sio.ldn[5];
  u2[0x60] = 0x02; u2[0x61] = 0xf8; u2[0x70] = 0x03;
  u2[0xf0] = 0x00; u2[0xf1] = 0x00; u2[0xf2] = 0x0c;
  uint8_t *kbc = sio.ldn[7];
  kbc[0x70] = 0x01; kbc[0x72] = 0x00;
}

uint8_t es40_board_t::sio_read(uint32_t port) {
  if(!sio.config_mode || (port != 0x371)) {
    return 0xff;   /* INDEX is write-only; nothing answers outside config mode */
  }
  if(sio.index < 0x30) {
    return sio.chip[sio.index];
  }
  return sio.ldn[sio.chip[0x07] & 7][sio.index];
}

void es40_board_t::sio_write(uint32_t port, uint8_t v) {
  static const bool g_sio_dbg = getenv("SIO_DBG") != nullptr;
  if(g_sio_dbg) {
    fprintf(stderr, "SIO %x <- %02x (cfg %d ldn %d idx %02x) icnt %lu\n", port, v, sio.config_mode, sio.chip[0x07] & 7, sio.index, s->icnt);
  }
  if(port == 0x370) {
    if(!sio.config_mode) {
      /* <0x51, 0x23> */
      if((sio.key_pos == 0) && (v == 0x51)) {
	sio.key_pos = 1;
      }
      else if((sio.key_pos == 1) && (v == 0x23)) {
	sio.config_mode = true;
	sio.key_pos = 0;
      }
      else {
	sio.key_pos = (v == 0x51) ? 1 : 0;
      }
      return;
    }
    if(v == 0xbb) {
      sio.config_mode = false;
      return;
    }
    sio.index = v;
    return;
  }
  if(!sio.config_mode) {
    return;
  }
  if(sio.index < 0x30) {
    switch(sio.index)
      {
      case 0x02: /* soft reset of the configuration registers, self-clearing */
	if(v & 1) {
	  sio_cfg_reset();
	}
	return;
      case 0x07:
	sio.chip[0x07] = v & 0x0f;
	return;
      case 0x20:
      case 0x21: /* RO */
	return;
      default:
	sio.chip[sio.index] = v;
	return;
      }
  }
  sio.ldn[sio.chip[0x07] & 7][sio.index] = v;
}

/* ---- UARTs (PC16550D) ---- */
void es40_board_t::uart_reset(uart_t &u, int irq) {
  memset(&u, 0, sizeof(u));
  u.iir = 0x01;
  u.msr = 0x30;   /* CTS, DSR */
  u.irq = irq;
}

/* IIR priority (16550 table) : received data, then THRE */
bool es40_board_t::uart_irq_pending(uart_t &u) {
  if((u.ier & 1) && (u.rx_rd != u.rx_wr)) {
    u.iir = 0x04;
  }
  else if((u.ier & 2) && u.thre_pending) {
    u.iir = 0x02;
  }
  else {
    u.iir = 0x01;
  }
  bool lvl = u.iir != 0x01;
  if(lvl != u.irq_level) {
    u.irq_level = lvl;
    isa_irq(u.irq, lvl);
  }
  return lvl;
}

/* move queued console input into the COM1 RX ring as it has room (the
 * ring holds 63 : a full ring would read as empty) */
void es40_board_t::console_feed(uart_t &u) {
  while(console_fed < console_input.size()) {
    int nx = (u.rx_wr + 1) % 64;
    if(nx == u.rx_rd) {
      break;
    }
    u.rx[u.rx_wr] = console_input[console_fed++];
    u.rx_wr = nx;
  }
}

uint8_t es40_board_t::uart_read(int n, uint32_t off) {
  uart_t &u = uart[n];
  uint8_t v;
  if((n == 1) && (com2_listen_fd >= 0)) {
    com2_poll();
  }
  switch(off)
    {
    case 0:
      if(u.lcr & 0x80) {
	v = u.dll;
	break;
      }
      if(u.rx_rd != u.rx_wr) {
	u.rbr = u.rx[u.rx_rd];
	u.rx_rd = (u.rx_rd + 1) % 64;
      }
      if((n == 0) && console_input_sent) {
	console_feed(u);
      }
      v = u.rbr;
      break;
    case 1:
      v = (u.lcr & 0x80) ? u.dlm : u.ier;
      break;
    case 2:
      uart_irq_pending(u);
      v = u.iir;
      if(u.iir == 0x02) {
	u.thre_pending = false;   /* reading IIR = THRE clears it */
      }
      break;
    case 3: v = u.lcr; break;
    case 4: v = u.mcr; break;
    case 5: v = (u.rx_rd != u.rx_wr) ? 0x61 : 0x60; break;   /* THRE|TEMT [|DR] */
    case 6:
      /* a COM2 bridged to a debugger client also reports carrier (DCD) */
      v = u.msr | (((n == 1) && (com2_fd >= 0) && !(u.mcr & 0x10)) ? 0x80 : 0);
      break;
    default: v = u.scr; break;
    }
  uart_irq_pending(u);
  return v;
}

void es40_board_t::uart_write(int n, uint32_t off, uint8_t v) {
  uart_t &u = uart[n];
  switch(off)
    {
    case 0:
      if(u.lcr & 0x80) {
	u.dll = v;
	break;
      }
      u.thre_pending = true;
      if(u.mcr & 0x10) {   /* loopback : THR -> RBR */
	int nx = (u.rx_wr + 1) % 64;
	if(nx != u.rx_rd) {
	  u.rx[u.rx_wr] = v;
	  u.rx_wr = nx;
	}
      }
      else if((n == 1) && (com2_fd >= 0)) {
	if(send(com2_fd, &v, 1, MSG_NOSIGNAL) < 0) {
	  close(com2_fd);
	  com2_fd = -1;
	}
      }
      else if(n == 0) {
	fputc(v, stdout);
	fflush(stdout);
	if(console_input_sent && (console_fed == console_input.size()) &&
	   (console_then_next < console_then.size())) {
	  console_prompt = console_then[console_then_next].first;
	  console_input = console_then[console_then_next].second + "\r";
	  console_then_next++;
	  console_input_sent = false;
	  console_fed = 0;
	  tx_tail.clear();
	}
	if(!console_input_sent && !console_input.empty()) {
	  tx_tail += static_cast<char>(v);
	  if(tx_tail.size() > console_prompt.size()) {
	    tx_tail.erase(0, tx_tail.size() - console_prompt.size());
	  }
	  if(tx_tail == console_prompt) {
	    console_input_sent = true;
	    console_feed(u);
	  }
	}
      }
      break;
    case 1:
      if(u.lcr & 0x80) {
	u.dlm = v;
	break;
      }
      if((v & 2) && !(u.ier & 2)) {
	u.thre_pending = true;   /* enabling ETBEI with THR empty interrupts */
      }
      u.ier = v;
      break;
    case 2: u.fcr = v; break;
    case 3: u.lcr = v; break;
    case 4:
      u.mcr = v;
      /* loopback : RTS->CTS, DTR->DSR, OUT1->RI, OUT2->DCD; otherwise CTS+DSR */
      u.msr = (v & 0x10) ? (((v & 2) << 3) | ((v & 1) << 5) | ((v & 0x0c) << 4)) : 0x30;
      break;
    default: u.scr = v; break;
    }
  uart_irq_pending(u);
}

/* ---- 8259A pair + ELCR (8259A datasheet; M1543C 4d0h/4d1h) ---- */
void es40_board_t::pic_reset() {
  memset(pic, 0, sizeof(pic));
}

/* highest-priority request that may interrupt (fully nested mode, IR0
 * highest) : IRR & ~IMR above every in-service level; -1 if none */
int es40_board_t::pic_highest(int n) const {
  const pic_t &p = pic[n];
  uint8_t req = p.irr & ~p.imr;
  for(int i = 0; i < 8; i++) {
    if(p.isr & (1 << i)) {
      return -1;         /* a higher (or equal) level is in service */
    }
    if(req & (1 << i)) {
      return i;
    }
  }
  return -1;
}

/* recompute the cascade : slave INT drives master IR2, master INT
 * drives Tsunami DRIR<55> */
void es40_board_t::pic_update() {
  for(int n = 1; n >= 0; n--) {
    pic_t &p = pic[n];
    /* level-triggered requests follow the line; edge requests are
     * withdrawn if the line drops before acknowledge */
    p.irr = (p.irr & p.lines) | (p.lines & p.elcr);
    if(n == 1) {
      bool sint = pic_highest(1) >= 0;
      uint8_t old = pic[0].lines;
      pic[0].lines = sint ? (old | 4) : (old & ~4);
      if(sint && !(old & 4)) {
	pic[0].irr |= 4;
      }
    }
  }
  bool mint = pic_highest(0) >= 0;
  cchip.drir = mint ? (cchip.drir | (1UL << 55)) : (cchip.drir & ~(1UL << 55));
  recompute_irqs();
}

void es40_board_t::isa_irq(int irq, bool level) {
  pic_t &p = pic[irq >> 3];
  uint8_t b = 1 << (irq & 7);
  bool was = (p.lines & b) != 0;
  if(level) {
    p.lines |= b;
    if(!was) {
      p.irr |= b;     /* rising edge */
    }
  }
  else {
    p.lines &= ~b;
  }
  pic_update();
}

/* INTA : vector of the highest request, IRR -> ISR (unless AEOI).  an
 * interrupt that vanished before the acknowledge gives IR7 (spurious) */
uint8_t es40_board_t::pic_iack() {
  int m = pic_highest(0);
  if(m < 0) {
    return pic[0].icw2 | 7;
  }
  pic[0].irr &= ~(1 << m);
  if(!pic[0].aeoi) {
    pic[0].isr |= 1 << m;
  }
  uint8_t vec;
  if((m == 2) && !pic[0].single) {
    int sl = pic_highest(1);
    if(sl < 0) {
      sl = 7;
    }
    else {
      pic[1].irr &= ~(1 << sl);
      if(!pic[1].aeoi) {
	pic[1].isr |= 1 << sl;
      }
    }
    vec = pic[1].icw2 | sl;
  }
  else {
    vec = pic[0].icw2 | m;
  }
  pic_update();
  return vec;
}

uint8_t es40_board_t::pic_read(int n, uint32_t off) {
  pic_t &p = pic[n];
  if((off == 0) && s->from_trace) {
    /* the golden's IRR follows its wall-clock PIT : take what it read and
     * adopt it, so the ISS PIC state stays the golden's */
    uint8_t v = s->trace_result & 0xff;
    if(p.poll) {
      p.poll = false;
      if(v & 0x80) {
	p.irr &= ~(1 << (v & 7));
	p.isr |= 1 << (v & 7);
      }
    }
    else if(p.read_isr) {
      p.isr = v;
    }
    else {
      p.irr = v;
    }
    pic_update();
    return v;
  }
  if(off == 0) {
    if(p.poll) {
      /* poll : 0x80 | level, acknowledges like INTA */
      p.poll = false;
      int i = pic_highest(n);
      if(i < 0) {
	return 0;
      }
      p.irr &= ~(1 << i);
      p.isr |= 1 << i;
      pic_update();
      return 0x80 | i;
    }
    return p.read_isr ? p.isr : p.irr;
  }
  return p.imr;
}

void es40_board_t::pic_write(int n, uint32_t off, uint8_t v) {
  pic_t &p = pic[n];
  if(off == 0) {
    if(v & 0x10) {
      /* ICW1 : starts initialization */
      p.init_step = 2;
      p.icw4_needed = v & 1;
      p.single = (v >> 1) & 1;
      p.imr = 0;
      p.isr = 0;
      p.irr &= p.elcr;   /* edge sense resets */
      p.read_isr = false;
      p.poll = false;
      p.aeoi = false;
    }
    else if((v & 0x18) == 0x08) {
      /* OCW3 */
      p.ocw3 = v;
      if(v & 0x02) {
	p.read_isr = v & 1;
      }
      p.poll = (v & 0x04) != 0;
    }
    else {
      /* OCW2 : EOI flavours (rotation is not used by SRM/Linux here) */
      p.ocw2 = v;
      uint32_t r = (v >> 5) & 7;
      if((r == 1) || (r == 5)) {         /* non-specific EOI */
	for(int i = 0; i < 8; i++) {
	  if(p.isr & (1 << i)) {
	    p.isr &= ~(1 << i);
	    break;
	  }
	}
      }
      else if((r == 3) || (r == 7)) {    /* specific EOI */
	p.isr &= ~(1 << (v & 7));
      }
      else if(r != 0 && r != 2 && r != 4 && r != 6) {
	unmodelled("8259 OCW2", n ? 0x801fc0000a0UL : 0x801fc000020UL, 1, true, v);
      }
    }
    pic_update();
    return;
  }
  switch(p.init_step)
    {
    case 2: /* ICW2 */
      p.icw2 = v & 0xf8;
      p.icw2_raw = v;
      p.init_step = p.single ? (p.icw4_needed ? 4 : 0) : 3;
      return;
    case 3: /* ICW3 */
      p.icw3 = v;
      p.init_step = p.icw4_needed ? 4 : 0;
      return;
    case 4: /* ICW4 */
      p.icw4 = v;
      p.aeoi = (v >> 1) & 1;
      p.init_step = 0;
      return;
    default: /* OCW1 */
      p.imr = v;
      pic_update();
      return;
    }
}

/* ---- 8254 PIT ---- */
static const uint64_t PIT_HZ = 1193182;

void es40_board_t::pit_reset() {
  memset(pit, 0, sizeof(pit));
  port61 = 0;
  port80 = 0;
  pic_cfg_index = 0;
}

uint32_t es40_board_t::pit_count(int n) const {
  const pit_ctr_t &c = pit[n];
  uint32_t reload = c.reload ? c.reload : 0x10000;
  if(!c.counting) {
    return reload & 0xffff;
  }
  uint64_t ticks = (now_ns() - c.start_ns) * PIT_HZ / 1000000000UL;
  uint32_t mode = (c.mode >> 1) & 7;
  if(mode == 3 || mode == 7) {
    /* square wave counts down by two per clock */
    return (reload - ((2 * ticks) % reload)) & 0xffff;
  }
  if(mode == 2 || mode == 6) {
    return (reload - (ticks % reload)) & 0xffff;
  }
  return static_cast<uint32_t>((reload - ticks) & 0xffff);   /* modes 0/1/4/5 wrap */
}

bool es40_board_t::pit_out(int n) const {
  const pit_ctr_t &c = pit[n];
  uint32_t mode = (c.mode >> 1) & 7;
  if(!c.counting) {
    return mode != 0;
  }
  uint32_t reload = c.reload ? c.reload : 0x10000;
  uint64_t ticks = (now_ns() - c.start_ns) * PIT_HZ / 1000000000UL;
  switch(mode)
    {
    case 0: return ticks >= reload;                   /* terminal count, stays high */
    case 2: case 6: return (ticks % reload) != (reload - 1);   /* low for one clock */
    case 3: case 7: return (ticks % reload) < (reload + 1) / 2;
    default: return true;
    }
}

uint8_t es40_board_t::pit_read(int n) {
  pit_ctr_t &c = pit[n];
  uint8_t v;
  if(c.status_latched) {
    c.status_latched = false;
    v = c.status;
  }
  else {
    uint16_t cnt = c.latched ? c.latch : pit_count(n);
    uint32_t rw = (c.mode >> 4) & 3;
    bool msb = (rw == 2) || ((rw == 3) && c.read_msb_next);
    v = msb ? (cnt >> 8) : (cnt & 0xff);
    if(rw == 3) {
      c.read_msb_next = !c.read_msb_next;
    }
    if(c.latched && ((rw != 3) || !c.read_msb_next)) {
      c.latched = false;
    }
  }
  if(s->from_trace) {
    v = s->trace_result & 0xff;   /* the golden PIT is wall-clock */
  }
  return v;
}

void es40_board_t::pit_write(uint32_t port, uint8_t v) {
  if(port == 0x43) {
    uint32_t sc = v >> 6;
    if(sc == 3) {
      /* 8254 read-back : bit5 clear latches count, bit4 clear latches status */
      for(int n = 0; n < 3; n++) {
	if(v & (2 << n)) {
	  if(!(v & 0x20) && !pit[n].latched) {
	    pit[n].latched = true;
	    pit[n].latch = pit_count(n);
	  }
	  if(!(v & 0x10)) {
	    pit[n].status_latched = true;
	    pit[n].status = (pit_out(n) ? 0x80 : 0) | (pit[n].mode & 0x3f);
	  }
	}
      }
      return;
    }
    pit_ctr_t &c = pit[sc];
    if((v & 0x30) == 0) {
      /* counter latch command */
      if(!c.latched) {
	c.latched = true;
	c.latch = pit_count(sc);
      }
      return;
    }
    c.mode = v & 0x3f;
    c.counting = false;
    c.write_msb_next = false;
    c.read_msb_next = false;
    c.latched = false;
    return;
  }
  int n = port - 0x40;
  pit_ctr_t &c = pit[n];
  uint32_t rw = (c.mode >> 4) & 3;
  if((rw == 3) && !c.write_msb_next) {
    c.lsb_tmp = v;
    c.write_msb_next = true;
    return;
  }
  if(rw == 1) {
    c.reload = v;
  }
  else if(rw == 2) {
    c.reload = static_cast<uint32_t>(v) << 8;
  }
  else {
    c.reload = c.lsb_tmp | (static_cast<uint32_t>(v) << 8);
    c.write_msb_next = false;
  }
  /* counter 2 runs only while its gate (port 61<0>) is high */
  c.counting = (n != 2) || (port61 & 1);
  c.start_ns = now_ns();
}

/* ---- 8237A pair : register state only ---- */
void es40_board_t::dma_reset() {
  memset(&dma, 0, sizeof(dma));
  dma.mask[0] = 0x0f;
  dma.mask[1] = 0x0f;
}

uint8_t es40_board_t::dma_read(uint32_t port) {
  if((port >= 0x80) && (port <= 0x8f)) {
    return (port == 0x80) ? port80 : dma.page[port - 0x80];
  }
  int c = (port >= 0xc0) ? 1 : 0;
  uint32_t r = c ? ((port - 0xc0) >> 1) : port;
  if(r < 8) {
    /* address / count, low byte then high byte via the flip-flop */
    int ch = (c ? 4 : 0) + (r >> 1);
    uint16_t v = (r & 1) ? dma.count[ch] : dma.addr[ch];
    uint8_t b = dma.ff[c] ? (v >> 8) : (v & 0xff);
    dma.ff[c] = !dma.ff[c];
    return b;
  }
  switch(r)
    {
    case 8:  return 0;             /* status : no TC, no requests */
    case 15: return dma.mask[c];   /* mask register (82C37 extension) */
    default: return 0xff;
    }
}

void es40_board_t::dma_write(uint32_t port, uint8_t v) {
  if((port >= 0x80) && (port <= 0x8f)) {
    if(port == 0x80) {
      port80 = v;      /* POST / diagnostic port */
    }
    else {
      dma.page[port - 0x80] = v;
    }
    return;
  }
  int c = (port >= 0xc0) ? 1 : 0;
  uint32_t r = c ? ((port - 0xc0) >> 1) : port;
  if(r < 8) {
    int ch = (c ? 4 : 0) + (r >> 1);
    uint16_t &w = (r & 1) ? dma.count[ch] : dma.addr[ch];
    w = dma.ff[c] ? ((w & 0x00ff) | (v << 8)) : ((w & 0xff00) | v);
    dma.ff[c] = !dma.ff[c];
    return;
  }
  switch(r)
    {
    case 10: /* single mask bit */
      dma.mask[c] = (v & 4) ? (dma.mask[c] | (1 << (v & 3))) : (dma.mask[c] & ~(1 << (v & 3)));
      break;
    case 12: /* clear byte pointer flip-flop */
      dma.ff[c] = false;
      break;
    case 9:  /* request : bit 2 set/reset, bits 1:0 channel */
      dma.request[c] = (v & 4) ? (dma.request[c] | (1 << (v & 3))) : (dma.request[c] & ~(1 << (v & 3)));
      break;
    case 11: /* mode : bits 1:0 select the channel */
      dma.mode[(c ? 4 : 0) + (v & 3)] = v;
      break;
    case 13: /* master clear */
      dma.ff[c] = false;
      dma.mask[c] = 0x0f;
      dma.request[c] = 0;
      break;
    case 14: /* clear mask register */
      dma.mask[c] = 0;
      break;
    case 15: /* write all mask bits */
      dma.mask[c] = v & 0x0f;
      break;
    default: /* command, request, mode */
      dma.reg[c][r] = v;
      break;
    }
}

/* M1543C 6Eh/6Fh (ISPSS / ISPSD) : 6Eh<7:5> picks the device, <4:0> the
 * port, and 6Fh reads back state the ports themselves don't return.
 * "master 8237" is the 16-bit pair at C0h (channels 4-7) that the 8-bit
 * one cascades into.  the datasheet leaves the nibble order of the
 * combined request/mask byte open : request is the high nibble here, as
 * ES40-Emu has it */
uint8_t es40_board_t::ali_shadow_read(uint8_t sel) {
  uint32_t dev = sel >> 5;
  uint32_t r = sel & 0x1f;
  if((dev == 1) || (dev == 2) || (dev == 3)) {
    if(ali_shadow_zero) {
      return 0;
    }
    if(dev == 1) {   /* 8254 : programmed count, low then high byte */
      if(r > 5) {
	return 0;
      }
      uint32_t v = pit[r >> 1].reload;
      return (r & 1) ? ((v >> 8) & 0xff) : (v & 0xff);
    }
    /* 8259 : the fields of the "M8259's Supported Shadow I/O ports" table;
     * the ICW3 rows are fixed (master 04h, slave 02h) */
    const pic_t &p = pic[dev - 2];
    switch(r)
      {
      case 0: return 0x10 | (p.single ? 2 : 0) | (p.icw4_needed ? 1 : 0);
      case 1: return p.icw2_raw;
      case 2: return (dev == 2) ? 0x04 : 0x02;
      case 3: return (p.icw4 & 0x12) | 0x01;
      case 4: return p.imr;
      case 5: return p.ocw2 & 0xe0;
      case 6: return 0x4a | (p.ocw3 & 0x25);
      default: return 0;
      }
  }
  if((dev != 4) && (dev != 5)) {
    return 0;   /* reserved device */
  }
  int c = (dev == 4) ? 1 : 0;
  if(r < 4) {
    return dma.mode[4*c + r];
  }
  if(r == 4) {
    return static_cast<uint8_t>((dma.request[c] << 4) | (dma.mask[c] & 0x0f));
  }
  if(r > 0x14) {
    return 0;   /* reserved */
  }
  uint32_t off = r - 5;
  int ch = 4*c + off/4;
  uint16_t v = (off & 2) ? dma.count[ch] : dma.addr[ch];
  return (off & 1) ? (v >> 8) : (v & 0xff);
}

/* ---- 8042 keyboard controller ---- */
void es40_board_t::kbc_reset() {
  memset(&kbc, 0, sizeof(kbc));
  /* keyboard not inhibited; SYS (bit 2) is 0 at power-on until a passing
   * self test or a command byte with bit 2 sets it (PC/AT TR); C/D (bit 3)
   * has no defined power-on state : 1 here, as the reference has it */
  kbc.status = 0x18;
  /* the M1543C datasheet leaves the KBC firmware's power-on command byte
   * open (on the PC/AT the BIOS writes it) : translate, aux disabled, IRQ12
   * and IRQ1 enabled, as the reference has it.  reads return bit 2 as the
   * SYS flag and bit 3 as 0 */
  kbc.ccb = 0x63;
}

void es40_board_t::kbc_push(uint8_t v, bool aux) {
  int nx = (kbc.out_wr + 1) % 16;
  if(nx != kbc.out_rd) {
    kbc.outq[kbc.out_wr] = v;
    kbc.outq_aux[kbc.out_wr] = aux;
    kbc.out_wr = nx;
  }
  kbc.status |= 0x01;   /* OBF */
  if(kbc.outq_aux[kbc.out_rd]) {
    kbc.status |= 0x20;   /* the byte at the head is mouse data */
  }
  kbc_irq();
}

/* IRQ1 / IRQ12 follow OBF for a keyboard / mouse byte, when the command byte
 * enables them.  The 8259s are edge triggered : kbc_read drops the line, and
 * kbc_tick raises it again for the next byte, so each byte is an interrupt
 * (NT's i8042prt takes one byte per interrupt) */
void es40_board_t::kbc_irq() {
  bool full = kbc.out_rd != kbc.out_wr;
  bool aux = full && kbc.outq_aux[kbc.out_rd];
  bool i1 = full && !aux && (kbc.ccb & 0x01);
  bool i12 = full && aux && (kbc.ccb & 0x02);
  if(i1 != kbc.irq1) {
    kbc.irq1 = i1;
    isa_irq(1, i1);
  }
  if(i12 != kbc.irq12) {
    kbc.irq12 = i12;
    isa_irq(12, i12);
  }
}

/* from board_tick while kbc_work() : the next host byte goes in once the
 * output buffer is empty (and that device is enabled), then the IRQ lines */
void es40_board_t::kbc_tick() {
  if(kbc.out_rd == kbc.out_wr) {
    if(!(kbc.ccb & 0x10) && !kbd_in.empty()) {
      uint8_t v = kbd_in.front();
      kbd_in.pop_front();
      kbc_push(v);
    }
    else if(!(kbc.ccb & 0x20) && kbc.aux_report &&
	    ((mouse_dx != 0) || (mouse_dy != 0) || (mouse_btn != mouse_btn_sent))) {
      /* at most 6 counts a packet : NT accelerates a packet whose motion is
       * over MouseThreshold1 (6 by default), so small packets keep the guest
       * cursor 1:1 with the host's pointer */
      static const int32_t MOUSE_STEP = 6;
      int32_t dx = std::max(-MOUSE_STEP, std::min(MOUSE_STEP, mouse_dx));
      int32_t dy = std::max(-MOUSE_STEP, std::min(MOUSE_STEP, mouse_dy));
      mouse_dx -= dx;
      mouse_dy -= dy;
      mouse_btn_sent = mouse_btn;
      kbc_push(0x08 | mouse_btn | ((dx < 0) ? 0x10 : 0) | ((dy < 0) ? 0x20 : 0), true);
      kbc_push(dx & 0xff, true);
      kbc_push(dy & 0xff, true);
    }
  }
  kbc_irq();
}

/* X keysym (RFB KeyEvent) -> PC scan set 1 make code; 0x100 = E0 prefix, 0 = none */
static uint32_t keysym_set1(uint32_t k) {
  static const char *row1 = "1234567890-=";    /* 02-0d */
  static const char *row1s = "!@#$%^&*()_+";
  static const char *row2 = "qwertyuiop[]";    /* 10-1b */
  static const char *row2s = "QWERTYUIOP{}";
  static const char *row3 = "asdfghjkl;'`";    /* 1e-29 */
  static const char *row3s = "ASDFGHJKL:\"~";
  static const char *row4 = "zxcvbnm,./";      /* 2c-35 */
  static const char *row4s = "ZXCVBNM<>?";
  if((k >= 0x20) && (k < 0x7f)) {
    const char c = static_cast<char>(k);
    if(c == ' ') {
      return 0x39;
    }
    if((c == '\\') || (c == '|')) {
      return 0x2b;
    }
    const char *r[8] = {row1, row1s, row2, row2s, row3, row3s, row4, row4s};
    const uint32_t base[4] = {0x02, 0x10, 0x1e, 0x2c};
    for(int i = 0; i < 8; i++) {
      const char *f = strchr(r[i], c);
      if(f != nullptr) {
	return base[i / 2] + (f - r[i]);
      }
    }
    return 0;
  }
  if((k >= 0xffbe) && (k <= 0xffc7)) {
    return 0x3b + (k - 0xffbe);   /* F1-F10 */
  }
  switch(k)
    {
    case 0xffc8: return 0x57;    /* F11 */
    case 0xffc9: return 0x58;    /* F12 */
    case 0xff1b: return 0x01;    /* Escape */
    case 0xff08: return 0x0e;    /* BackSpace */
    case 0xff09: case 0xfe20: return 0x0f;   /* Tab, ISO_Left_Tab */
    case 0xff0d: return 0x1c;    /* Return */
    case 0xffe3: return 0x1d;    /* Control_L */
    case 0xffe1: return 0x2a;    /* Shift_L */
    case 0xffe2: return 0x36;    /* Shift_R */
    case 0xffe9: case 0xffe7: return 0x38;   /* Alt_L, Meta_L */
    case 0xffe5: return 0x3a;    /* Caps_Lock */
    case 0xff7f: return 0x45;    /* Num_Lock */
    case 0xff14: return 0x46;    /* Scroll_Lock */
    case 0xffaa: return 0x37;    /* KP_Multiply */
    case 0xffad: return 0x4a;    /* KP_Subtract */
    case 0xffab: return 0x4e;    /* KP_Add */
    case 0xff8d: return 0x11c;   /* KP_Enter */
    case 0xffaf: return 0x135;   /* KP_Divide */
    case 0xffe4: return 0x11d;   /* Control_R */
    case 0xffea: case 0xfe03: case 0xffe8: return 0x138;   /* Alt_R, ISO_Level3_Shift, Meta_R */
    case 0xff50: return 0x147;   /* Home */
    case 0xff52: return 0x148;   /* Up */
    case 0xff55: return 0x149;   /* Prior */
    case 0xff51: return 0x14b;   /* Left */
    case 0xff53: return 0x14d;   /* Right */
    case 0xff57: return 0x14f;   /* End */
    case 0xff54: return 0x150;   /* Down */
    case 0xff56: return 0x151;   /* Next */
    case 0xff63: return 0x152;   /* Insert */
    case 0xffff: return 0x153;   /* Delete */
    case 0xffeb: return 0x15b;   /* Super_L */
    case 0xffec: return 0x15c;   /* Super_R */
    case 0xff67: return 0x15d;   /* Menu */
    default: return 0;
    }
}

void es40_board_t::key_event(uint32_t keysym, bool down) {
  uint32_t c = keysym_set1(keysym);
  if(c == 0) {
    return;
  }
  if(c & 0x100) {
    kbd_in.push_back(0xe0);
  }
  kbd_in.push_back((c & 0x7f) | (down ? 0 : 0x80));
}

/* an absolute position (VNC) becomes PS/2 relative motion; NT accelerates
 * it, so the guest cursor tracks only with acceleration off (MouseSpeed 0) */
void es40_board_t::pointer_event(int32_t x, int32_t y, uint8_t rfb_buttons) {
  int32_t dx = 0, dy = 0;
  if(mouse_x >= 0) {
    dx = x - mouse_x;
    dy = y - mouse_y;
  }
  mouse_x = x;
  mouse_y = y;
  mouse_motion(dx, dy, (rfb_buttons & 1) | ((rfb_buttons & 4) ? 2 : 0) | ((rfb_buttons & 2) ? 4 : 0));
}

void es40_board_t::mouse_motion(int32_t dx, int32_t dy, uint8_t ps2_buttons) {
  mouse_dx += dx;
  mouse_dy -= dy;   /* PS/2 : +y is up */
  mouse_btn = ps2_buttons & 7;
}

void es40_board_t::vnc_poll(uint64_t ns) {
  std::vector<vnc_event_t> ev;
  vnc.poll(fb, ev);
  for(const vnc_event_t &e : ev) {
    if(e.key) {
      key_event(e.keysym, e.down);
    }
    else {
      pointer_event(e.x, e.y, e.buttons);
    }
  }
  if(ns >= next_vnc_frame_ns) {
    next_vnc_frame_ns = ns + 50000000UL;   /* 20 frames a second at most */
    vnc.frame(fb);
  }
}

/* a minimal PS/2 mouse on the aux port (2026-12-03, for NT's i8042prt
 * probe; motion from the host via pointer_event since 12-05).  reset ->
 * ACK, BAT ok, ID 0; identify -> ACK, ID 0 (plain 3-byte mouse); the
 * argument of set sample rate / resolution -> ACK; status request -> ACK +
 * 3 zero bytes; enable / disable reporting (F4 / F5, F6) -> ACK;
 * everything else -> ACK */
void es40_board_t::aux_write(uint8_t v) {
  if(kbc.aux_arg) {
    kbc.aux_arg = 0;
    kbc_push(0xfa, true);
    return;
  }
  switch(v)
    {
    case 0xf4: kbc.aux_report = true; kbc_push(0xfa, true); break;
    case 0xf5: case 0xf6: kbc.aux_report = false; kbc_push(0xfa, true); break;
    case 0xff: kbc.aux_report = false; kbc_push(0xfa, true); kbc_push(0xaa, true); kbc_push(0x00, true); break;
    case 0xf2: kbc_push(0xfa, true); kbc_push(0x00, true); break;
    case 0xe9: kbc_push(0xfa, true); kbc_push(0x00, true); kbc_push(0x00, true); kbc_push(0x00, true); break;
    case 0xf3: case 0xe8: kbc.aux_arg = v; kbc_push(0xfa, true); break;
    default: kbc_push(0xfa, true); break;
    }
}

uint8_t es40_board_t::kbc_read(uint32_t port) {
  if(port == 0x64) {
    return kbc.status;
  }
  uint8_t v = 0;
  if(kbc.out_rd != kbc.out_wr) {
    v = kbc.outq[kbc.out_rd];
    kbc.out_rd = (kbc.out_rd + 1) % 16;
  }
  if(kbc.out_rd == kbc.out_wr) {
    kbc.status &= ~0x21;
  }
  else {
    kbc.status = kbc.outq_aux[kbc.out_rd] ? (kbc.status | 0x20) : (kbc.status & ~0x20);
  }
  /* the edge for the next byte comes from kbc_tick */
  if(kbc.irq1) {
    kbc.irq1 = false;
    isa_irq(1, false);
  }
  if(kbc.irq12) {
    kbc.irq12 = false;
    isa_irq(12, false);
  }
  return v;
}

void es40_board_t::kbc_write(uint32_t port, uint8_t v) {
  if(port == 0x64) {
    kbc.status |= 0x08;   /* last write was a command */
    switch(v)
      {
      case 0x20: kbc_push((kbc.ccb & ~0x0c) | (kbc.status & 0x04)); break;  /* read command byte */
      case 0x60: kbc.pending_cmd = v; break;        /* write command byte */
      case 0xa7: kbc.ccb |= 0x20; break;            /* disable aux */
      case 0xa8: kbc.ccb &= ~0x20; break;           /* enable aux */
      case 0xa9: kbc_push(0x00); break;             /* aux interface test */
      case 0xaa: kbc_push(0x55); kbc.status |= 0x04; break;  /* self test passed : SYS */
      case 0xab: kbc_push(0x00); break;             /* keyboard interface test */
      case 0xad: kbc.ccb |= 0x10; break;            /* disable keyboard */
      case 0xae: kbc.ccb &= ~0x10; break;           /* enable keyboard */
      case 0xd4: kbc.pending_cmd = v; break;        /* write to aux device */
      default:
	unmodelled("8042 command", 0x801fc000064UL, 1, true, v);
      }
    return;
  }
  kbc.status &= ~0x08;
  if(kbc.pending_cmd == 0x60) {
    kbc.ccb = v;
    kbc.status = (kbc.status & ~0x04) | (v & 0x04);   /* SYS follows CCB<2> */
    kbc.pending_cmd = 0;
    return;
  }
  if(kbc.pending_cmd == 0xd4) {
    kbc.pending_cmd = 0;
    aux_write(v);
    return;
  }
  if(kbc.dev_cmd) {
    kbc.dev_cmd = 0;   /* argument byte (LEDs, rate, scan set) */
    kbc_push(0xfa);
    return;
  }
  if(kbc.key_list && (v < 0xed)) {
    kbc_push(0xfa);
    return;
  }
  kbc.key_list = false;
  switch(v)
    {
    case 0xff: kbc_push(0xfa); kbc_push(0xaa); break;               /* reset + BAT ok */
    case 0xf2: kbc_push(0xfa); kbc_push(0xab); kbc_push(0x83); break; /* identify MF2 */
    case 0xed: case 0xf3: case 0xf0: kbc.dev_cmd = v; kbc_push(0xfa); break;
    case 0xf4: case 0xf5: case 0xf6: kbc_push(0xfa); break;
    case 0xf7: case 0xf8: case 0xf9: case 0xfa: kbc_push(0xfa); break;   /* scan set 3 : all keys typematic / make-break / make / all */
    case 0xfb: case 0xfc: case 0xfd: kbc.key_list = true; kbc_push(0xfa); break;   /* scan set 3 : the same for the keys listed next */
    default:
      unmodelled("keyboard command", 0x801fc000060UL, 1, true, v);
    }
}

/* ---- PCI configuration space ---- */
static void put32(uint8_t *b, uint32_t off, uint32_t v) {
  for(int i = 0; i < 4; i++) {
    b[off + i] = v >> (8*i);
  }
}

/* reset values and writable bits as the reference board presents them
 * (M1543C datasheet section 3 register map; the routing defaults at
 * 44h / 74h are IDE IRQ14 / IRQ15, USB IRQ10, SMBus IRQ9) */
void es40_board_t::pci_reset() {
  memset(pci, 0, sizeof(pci));
  pci_fn_t &isa = pci[7];
  isa.present = true;
  put32(isa.cfg, 0x00, 0x153310b9);   /* ALi M1533/M1543C */
  put32(isa.cfg, 0x04, 0x0200000f);
  put32(isa.cfg, 0x08, 0x060100c3);   /* ISA bridge, rev c3 */
  put32(isa.cfg, 0x44, 0x0000000d);
  put32(isa.cfg, 0x54, 0x00000200);
  put32(isa.cfg, 0x74, 0x01000f03);
  static const uint32_t isa_mask[] = {
    0xffcfff7f, 0xff00cbdf, 0xffffffff, 0x000000ff,   /* 40-4c */
    0xcfff8fff, 0xe0ffff00, 0x020f0d7f, 0xffe0027f,   /* 50-5c */
    0x00000000, 0x00000000, 0x00000000, 0x00ffbf00,   /* 60-6c */
    0xffefefff, 0x1fcf1fdf,                           /* 70-74 */
  };
  for(uint32_t i = 0; i < sizeof(isa_mask) / 4; i++) {
    put32(isa.mask, 0x40 + 4*i, isa_mask[i]);
  }
  pci_fn_t &ide = pci[15];
  ide.present = true;
  put32(ide.cfg, 0x00, 0x522910b9);   /* ALi M5229 */
  put32(ide.cfg, 0x04, 0x02800000);
  put32(ide.cfg, 0x08, 0x0101fac1);   /* IDE, prog-if fa (both channels compatibility) */
  put32(ide.cfg, 0x10, 0x000001f1);
  put32(ide.cfg, 0x14, 0x000003f5);
  put32(ide.cfg, 0x18, 0x00000171);
  put32(ide.cfg, 0x1c, 0x00000375);
  put32(ide.cfg, 0x20, 0x0000f001);
  put32(ide.cfg, 0x3c, 0x040201ff);
  put32(ide.cfg, 0x48, 0x4a000000);
  put32(ide.cfg, 0x4c, 0x1aba0000);
  put32(ide.cfg, 0x54, 0x44445555);
  put32(ide.cfg, 0x78, 0x00000021);
  put32(ide.mask, 0x04, 0x00000105);
  put32(ide.mask, 0x0c, 0x0000ffff);
  put32(ide.mask, 0x10, 0xfffffff8);
  put32(ide.mask, 0x14, 0xfffffffc);
  put32(ide.mask, 0x18, 0xfffffff8);
  put32(ide.mask, 0x1c, 0xfffffffc);
  put32(ide.mask, 0x20, 0xfffffff0);
  put32(ide.mask, 0x3c, 0x000000ff);
  put32(ide.mask, 0x50, 0x08000000);
  if(sym_present) {
    sym_cfg_reset();
  }
  if(fb_present) {
    fb_cfg_reset();
  }
  if(vga_present) {
    vga_cfg_reset();
  }
}

/* 53C810 configuration header (Data Manual chapter 3, Table 3-2) : vendor
 * 1000h, device 0001h, revision 01h, class code 000000h (the manual's value :
 * a pre-class-code device), header type 0, BAR0 I/O and BAR1 memory each 256
 * bytes, interrupt pin 01h (INTA/), Min_Gnt / Max_Lat 0.  writable : command
 * bits 8,6,2,1,0 (3-4), latency timer, the BARs, interrupt line; status bits
 * 15,14,13,12,8 are write-one-to-clear and DEVSEL timing reads 01b */
void es40_board_t::sym_cfg_reset() {
  pci_fn_t &f = pci[SYM_SLOT];
  memset(&f, 0, sizeof(f));
  f.present = true;
  put32(f.cfg, 0x00, 0x00011000);
  put32(f.cfg, 0x04, 0x02000000);
  put32(f.cfg, 0x08, 0x00000001);
  put32(f.cfg, 0x10, 0x00000001);
  put32(f.cfg, 0x3c, 0x00000100);
  put32(f.mask, 0x04, 0x00000147);
  put32(f.mask, 0x0c, 0x0000ff00);
  put32(f.mask, 0x10, 0xffffff00);
  put32(f.mask, 0x14, 0xffffff00);
  put32(f.mask, 0x3c, 0x000000ff);
  sym.pci_cmd = 0;
}

uint32_t es40_board_t::cfg32(int dev, uint32_t off) const {
  const uint8_t *c = pci[dev].cfg + off;
  return static_cast<uint32_t>(c[0]) | (static_cast<uint32_t>(c[1]) << 8) |
    (static_cast<uint32_t>(c[2]) << 16) | (static_cast<uint32_t>(c[3]) << 24);
}

/* the operating registers answer in both halves of the 256-byte BAR (3-1) */
bool es40_board_t::sym_io_hit(uint32_t port) const {
  uint32_t base = cfg32(SYM_SLOT, 0x10) & 0xffffff00;
  return sym_present && (pci[SYM_SLOT].cfg[0x04] & 1) && (base != 0) && ((port & 0xffffff00) == base);
}

bool es40_board_t::sym_mem_hit(uint32_t addr) const {
  uint32_t base = cfg32(SYM_SLOT, 0x14) & 0xffffff00;
  return sym_present && (pci[SYM_SLOT].cfg[0x04] & 2) && (base != 0) && ((addr & 0xffffff00) == base);
}

/* byte lanes in ascending order : a wide read of DSTAT/SIST clears them, a
 * write ending in DSP<31:24> starts SCRIPTS with the whole new DSP */
uint64_t es40_board_t::sym_read(uint32_t off, int bytes) {
  uint64_t v = 0;
  for(int i = 0; i < bytes; i++) {
    v |= static_cast<uint64_t>(sym.read8(off + i)) << (8*i);
  }
  if(g_sym_trace) {
    fprintf(stderr, "sym810: rd %02x/%d = %llx icnt %llu\n", off & 0x7f, bytes,
	    static_cast<unsigned long long>(v), static_cast<unsigned long long>(s->icnt));
  }
  return v;
}

void es40_board_t::sym_write(uint32_t off, uint64_t v, int bytes) {
  if(g_sym_trace) {
    fprintf(stderr, "sym810: wr %02x/%d = %llx icnt %llu\n", off & 0x7f, bytes,
	    static_cast<unsigned long long>(v), static_cast<unsigned long long>(s->icnt));
  }
  for(int i = 0; i < bytes; i++) {
    sym.write8(off + i, v >> (8*i));
  }
}

bool es40_board_t::attach_scsi(int id, const char *fn) {
  scsi_disk_t *d = new scsi_disk_t;
  if(!d->attach(fn)) {
    delete d;
    return false;
  }
  sym.disk[id] = d;
  if(!sym_present) {
    sym_present = true;
    sym_cfg_reset();
  }
  return true;
}

/* S3 Trio64 configuration header (Trio64 data book chapter 19) : vendor
 * 5333h, device 8811h, revision 02h, class 030000h (VGA), DEVSEL medium;
 * writable : command I/O, memory, palette snoop; cache line / latency;
 * BAR0 <31:23> (8MB linear framebuffer); the expansion ROM BAR <31:16>
 * (64KB aperture, reset base C0000h) and its enable; interrupt line.
 * interrupt pin INTA/, Min_Gnt 14h, Max_Lat 28h */
void es40_board_t::vga_cfg_reset() {
  pci_fn_t &f = pci[VGA_SLOT];
  memset(&f, 0, sizeof(f));
  f.present = true;
  put32(f.cfg, 0x00, 0x88115333);
  put32(f.cfg, 0x04, 0x02000000);
  put32(f.cfg, 0x08, 0x03000002);
  put32(f.cfg, 0x30, 0x000c0000);
  put32(f.cfg, 0x3c, 0x281401ff);
  put32(f.mask, 0x04, 0x00000023);
  put32(f.mask, 0x0c, 0x0000ffff);
  put32(f.mask, 0x10, 0xff800000);
  put32(f.mask, 0x30, 0xffff0001);
  put32(f.mask, 0x3c, 0x000000ff);
}

bool es40_board_t::attach_vga(const char *rom) {
  if(!vga.load_rom(rom)) {
    return false;
  }
  vga_present = true;
  vga_cfg_reset();
  return true;
}

/* legacy VGA ports, while the command register enables I/O */
bool es40_board_t::vga_io_hit(uint32_t port) const {
  return vga_present && (pci[VGA_SLOT].cfg[0x04] & 1) && vga.claims_io(port);
}

/* A0000-BFFFF, the expansion ROM, the linear framebuffer : while the
 * command register enables memory */
bool es40_board_t::vga_mem_hit(uint32_t addr) const {
  if(!vga_present || !(pci[VGA_SLOT].cfg[0x04] & 2)) {
    return false;
  }
  if((addr >= 0xa0000) && (addr < 0xc0000)) {
    return true;
  }
  uint32_t rom = cfg32(VGA_SLOT, 0x30);
  if((rom & 1) && ((addr & 0xffff0000) == (rom & 0xffff0000))) {
    return true;
  }
  uint32_t lfb = cfg32(VGA_SLOT, 0x10) & 0xff800000;
  return vga.lfb_enabled() && (lfb != 0) && ((addr & 0xff800000) == lfb);
}

uint64_t es40_board_t::vga_io_read(uint32_t port, int bytes) {
  uint64_t v = 0;
  for(int i = 0; i < bytes; i++) {
    uint8_t b;
    if(!vga.io_read8(port + i, now_ns(), b)) {
      unmodelled("VGA port read", 0x801fc000000UL | (port + i), 1, false, 0);
    }
    v |= static_cast<uint64_t>(b) << (8*i);
  }
  return v;
}

void es40_board_t::vga_io_write(uint32_t port, uint64_t v, int bytes) {
  for(int i = 0; i < bytes; i++) {
    if(!vga.io_write8(port + i, v >> (8*i))) {
      unmodelled("VGA port write", 0x801fc000000UL | (port + i), 1, true, (v >> (8*i)) & 0xff);
    }
  }
}

uint64_t es40_board_t::vga_mem_read(uint32_t addr, int bytes) {
  uint32_t rom = cfg32(VGA_SLOT, 0x30);
  uint64_t v = 0;
  for(int i = 0; i < bytes; i++) {
    uint32_t a = addr + i;
    uint8_t b;
    if((vga.crtc[0x53] & 0x10) && (a >= 0xa0000) && (a < 0xb0000)) {
      /* CR53<4> memory-mapped engine : A8000-AFFFF the registers at
       * A0000 + port, A0000-A7FFF PIX_TRANS */
      b = 0xff;
      if((a >= 0xa8000) && !vga.io_read8(a & 0xffff, now_ns(), b)) {
	unmodelled("VGA MMIO read", 0x80000000000UL | a, 1, false, 0);
      }
    }
    else if((a >= 0xa0000) && (a < 0xc0000)) {
      b = vga.mem_read8(a);
    }
    else if((rom & 1) && ((a & 0xffff0000) == (rom & 0xffff0000))) {
      b = vga.rom[a & 0xffff];   /* zero past the image */
    }
    else {
      b = vga.vram[(a - (cfg32(VGA_SLOT, 0x10) & 0xff800000)) & (s3vga_t::VRAM_SIZE - 1)];
      vga.st_fb_rd++;
    }
    v |= static_cast<uint64_t>(b) << (8*i);
  }
  return v;
}

void es40_board_t::vga_mem_write(uint32_t addr, uint64_t v, int bytes) {
  uint32_t rom = cfg32(VGA_SLOT, 0x30);
  for(int i = 0; i < bytes; i++) {
    uint32_t a = addr + i;
    uint8_t b = v >> (8*i);
    if((vga.crtc[0x53] & 0x10) && (a >= 0xa0000) && (a < 0xb0000)) {
      if(a < 0xa8000) {
	vga.pix_trans8(b);
      }
      else if(!vga.io_write8(a & 0xffff, b)) {
	unmodelled("VGA MMIO write", 0x80000000000UL | a, 1, true, b);
      }
    }
    else if((a >= 0xa0000) && (a < 0xc0000)) {
      vga.mem_write8(a, b);
    }
    else if((rom & 1) && ((a & 0xffff0000) == (rom & 0xffff0000))) {
      /* the ROM ignores writes */
    }
    else {
      vga.vram[(a - (cfg32(VGA_SLOT, 0x10) & 0xff800000)) & (s3vga_t::VRAM_SIZE - 1)] = b;
      vga.dirty = true;
      vga.st_fb_wr++;
    }
  }
}

/* ---- axfb at pci0.4 (axfb.hh) ---- */
void es40_board_t::fb_cfg_reset() {
  pci_fn_t &f = pci[FB_SLOT];
  memset(&f, 0, sizeof(f));
  f.present = true;
  put32(f.cfg, 0x00, 0x46424158);   /* device 4642, vendor 4158 */
  put32(f.cfg, 0x04, 0x02000000);   /* status : medium DEVSEL */
  put32(f.cfg, 0x08, 0x03800001);   /* class 038000, rev 01 */
  put32(f.cfg, 0x10, 0x00000008);   /* BAR0 : 32-bit prefetchable memory */
  put32(f.cfg, 0x14, 0x00000000);   /* BAR1 : 32-bit memory */
  put32(f.cfg, 0x3c, 0x000000ff);   /* no interrupt pin */
  put32(f.mask, 0x04, 0x00000002);  /* memory enable */
  put32(f.mask, 0x0c, 0x0000ffff);
  put32(f.mask, 0x10, ~(axfb_t::VRAM_SIZE - 1));
  put32(f.mask, 0x14, ~(axfb_t::REG_SIZE - 1));
  put32(f.mask, 0x3c, 0x000000ff);
  if((fb_decode != nullptr) && (fb_decode_val != 0)) {
    fb_decode_val = 0;
    fb_decode(fb_decode_ctx, 0);
  }
}

void es40_board_t::attach_fb() {
  fb_present = true;
  fb.reset();
  fb_cfg_reset();
}

bool es40_board_t::fb_mem_hit(uint32_t addr) const {
  if(!fb_present || !(pci[FB_SLOT].cfg[0x04] & 2)) {
    return false;
  }
  uint32_t b0 = cfg32(FB_SLOT, 0x10) & ~(axfb_t::VRAM_SIZE - 1);
  uint32_t b1 = cfg32(FB_SLOT, 0x14) & ~(axfb_t::REG_SIZE - 1);
  return ((b0 != 0) && ((addr & ~(axfb_t::VRAM_SIZE - 1)) == b0)) ||
    ((b1 != 0) && ((addr & ~(axfb_t::REG_SIZE - 1)) == b1));
}

uint64_t es40_board_t::fb_mem_read(uint32_t addr, int bytes) {
  uint32_t b0 = cfg32(FB_SLOT, 0x10) & ~(axfb_t::VRAM_SIZE - 1);
  if((addr & ~(axfb_t::VRAM_SIZE - 1)) == b0) {
    uint64_t v = 0;
    uint32_t o = addr - b0;
    for(int i = 0; i < bytes; i++) {
      v |= static_cast<uint64_t>(fb.vram[(o + i) & (axfb_t::VRAM_SIZE - 1)]) << (8 * i);
    }
    return v;
  }
  /* registers : 32 bits each, narrower reads take their bytes of it */
  uint32_t o = addr & (axfb_t::REG_SIZE - 1);
  uint64_t v = fb.reg_read(o & ~3u);
  if(bytes == 8) {
    v |= static_cast<uint64_t>(fb.reg_read((o & ~3u) + 4)) << 32;
  }
  else {
    v = (v >> (8 * (o & 3))) & ((bytes == 4) ? 0xffffffffUL : ((1UL << (8 * bytes)) - 1));
  }
  return v;
}

void es40_board_t::fb_mem_write(uint32_t addr, uint64_t v, int bytes) {
  uint32_t b0 = cfg32(FB_SLOT, 0x10) & ~(axfb_t::VRAM_SIZE - 1);
  if((addr & ~(axfb_t::VRAM_SIZE - 1)) == b0) {
    uint32_t o = addr - b0;
    for(int i = 0; i < bytes; i++) {
      fb.vram[(o + i) & (axfb_t::VRAM_SIZE - 1)] = v >> (8 * i);
    }
    fb.dirty = true;
    return;
  }
  uint32_t o = addr & (axfb_t::REG_SIZE - 1);
  fb.reg_write(o & ~3u, static_cast<uint32_t>(v));
  if(bytes == 8) {
    fb.reg_write((o & ~3u) + 4, static_cast<uint32_t>(v >> 32));
  }
}

/* ---- PCI bus master cycles (the 53C810's DMA) ---- */

/* Pchip DMA windows (Tsunami HRM 10.1.4) : WSBAn<31:20> against the PCI
 * address above the WSMn mask; direct mapped (10.1.4.2) TBA<34:n> : ad<n-1:0>,
 * scatter-gather (10.1.4.3) through the 8-byte PTE at TBA<34:n-10> :
 * ad<n-1:13>, PTE<22:1> = PA<34:13>, PTE<0> valid.  lim : bytes left before
 * the translation changes (window end / 8KB page) */
bool es40_board_t::pci_window(int hose, uint32_t addr, uint64_t &pa, uint32_t &lim) {
  for(int w = 0; w < 4; w++) {
    uint64_t wsba = pchip[hose].wsba[w];
    if(!(wsba & 1)) {
      continue;
    }
    uint32_t m = static_cast<uint32_t>(pchip[hose].wsm[w] & 0xfff00000) | 0xfffff;
    if(((addr ^ static_cast<uint32_t>(wsba)) & ~m) != 0) {
      continue;
    }
    uint64_t tba = pchip[hose].tba[w];
    if(wsba & 2) {
      uint64_t pte_pa = (tba & ~static_cast<uint64_t>(m >> 10)) | (((addr & m) >> 13) << 3);
      uint64_t pte;
      if(guest_dma != nullptr) {
	if(!guest_dma(guest_dma_ctx, pte_pa, reinterpret_cast<uint8_t *>(&pte), 8, false)) {
	  return false;
	}
      }
      else if(pte_pa + 8 > s->ram_size) {
	return false;
      }
      else {
	memcpy(&pte, s->mem + pte_pa, 8);
      }
      if(!(pte & 1)) {
	return false;
      }
      pa = (((pte >> 1) & 0x3fffff) << 13) | (addr & 0x1fff);
      lim = 0x2000 - (addr & 0x1fff);
    }
    else {
      pa = (tba & ~static_cast<uint64_t>(m)) | (addr & m);
      lim = m - (addr & m) + 1;
    }
    return true;
  }
  return false;
}

/* hose 0 : the 53C810's own BARs first (a Memory Move to its own registers,
 * 6-21), then the Pchip windows into memory.  a write clears the CPU's
 * LDx_L lock when it touches the locked block.  a failed cycle is a master
 * abort : status<13> */
bool es40_board_t::pci_master(uint32_t addr, uint8_t *buf, uint32_t n, bool wr, bool io) {
  while(n != 0) {
    uint32_t c;
    if(io ? sym_io_hit(addr) : sym_mem_hit(addr)) {
      c = std::min<uint32_t>(n, 0x100 - (addr & 0xff));
      for(uint32_t i = 0; i < c; i++) {
	if(wr) {
	  sym.write8((addr + i) & 0xff, buf[i]);
	}
	else {
	  buf[i] = sym.read8((addr + i) & 0xff);
	}
      }
    }
    else {
      uint64_t pa;
      uint32_t lim;
      if(io || !pci_window(0, addr, pa, lim)) {
	pci[SYM_SLOT].cfg[0x07] |= 0x20;
	return false;
      }
      c = std::min(n, lim);
      if(guest_dma != nullptr) {
	if(!guest_dma(guest_dma_ctx, pa, buf, c, wr)) {
	  pci[SYM_SLOT].cfg[0x07] |= 0x20;
	  return false;
	}
      }
      else if(pa + c > s->ram_size) {
	pci[SYM_SLOT].cfg[0x07] |= 0x20;
	return false;
      }
      else if(wr) {
	memcpy(s->mem + pa, buf, c);
	if(s->lock_valid && ((s->lock_addr & ~63UL) < pa + c) && ((s->lock_addr | 63UL) >= pa)) {
	  s->lock_valid = false;
	}
      }
      else {
	memcpy(buf, s->mem + pa, c);
      }
    }
    addr += c;
    buf += c;
    n -= c;
  }
  return true;
}

bool es40_board_t::pci_master_read(uint32_t addr, uint8_t *buf, uint32_t n, bool io) {
  return pci_master(addr, buf, n, false, io);
}

bool es40_board_t::pci_master_write(uint32_t addr, const uint8_t *buf, uint32_t n, bool io) {
  return pci_master(addr, const_cast<uint8_t *>(buf), n, true, io);
}

void es40_board_t::pci_intr(bool level) {
  if(g_sym_trace) {
    fprintf(stderr, "sym810: INTA %d dim0 %016llx icnt %llu\n", level ? 1 : 0,
	    static_cast<unsigned long long>(cchip.dim[0]), static_cast<unsigned long long>(s->icnt));
  }
  if(level) {
    cchip.drir |= 1UL << SYM_DRIR_BIT;
  }
  else {
    cchip.drir &= ~(1UL << SYM_DRIR_BIT);
  }
  recompute_irqs();
}

uint64_t es40_board_t::guest_ns() const {
  return now_ns();
}

/* hose 1 (Pchip1) has no devices */
uint64_t es40_board_t::pci_cfg_read(int hose, uint32_t a, int bytes) {
  uint32_t bus = (a >> 16) & 0xff;
  uint32_t dev = (a >> 11) & 31;
  uint32_t fn = (a >> 8) & 7;
  uint32_t reg = a & 0xff;
  if((hose != 0) || (bus != 0) || (fn != 0) || !pci[dev].present) {
    return (bytes == 8) ? ~0UL : ((1UL << (8*bytes)) - 1);
  }
  const pci_fn_t &f = pci[dev];
  uint64_t v = 0;
  for(int i = 0; i < bytes; i++) {
    uint32_t r = reg + i;
    uint8_t b = f.cfg[r & 0xff];
    /* IDE 53h bit 3 hides the BARs of compatibility-mode channels */
    if((dev == 15) && (f.cfg[0x53] & 0x08) && (r >= 0x10) && (r < 0x20)) {
      int ch = (r - 0x10) / 8;
      bool native = (f.cfg[0x09] >> (2*ch)) & 1;
      if(!native) {
	b = 0;
      }
    }
    if((dev == 7) && (r == 0x6f)) {
      b = ali_shadow_read(f.cfg[0x6e]);
    }
    if((dev == SYM_SLOT) && (r >= 0x80)) {
      b = sym.read8(r - 0x80);   /* the operating registers (3-2) */
    }
    v |= static_cast<uint64_t>(b) << (8*i);
  }
  return v;
}

void es40_board_t::pci_cfg_write(int hose, uint32_t a, uint64_t v, int bytes) {
  uint32_t bus = (a >> 16) & 0xff;
  uint32_t dev = (a >> 11) & 31;
  uint32_t fn = (a >> 8) & 7;
  uint32_t reg = a & 0xff;
  if((hose != 0) || (bus != 0) || (fn != 0) || !pci[dev].present) {
    /* master abort : a configuration write logs PERROR<NDS> (Tsunami HRM
     * 8.8.2.1), CMD = B, ADDR<47:18> = PCI AD<31:2>.  type 0 drives the
     * IDSEL of Table 10-3 (device n -> AD<n+11>, n <= 20; the table
     * stops there : 21 is not logged, 22-31 assert no IDSEL) */
    uint32_t ad = a & 0xfffffc;
    if(bus == 0) {
      if(dev == 21) {
	return;
      }
      ad = a & 0x7fc;
      if(dev <= 20) {
	ad |= 1u << (dev + 11);
      }
    }
    pchip_latch_error(hose, (0xbUL << 52) | (static_cast<uint64_t>(ad) << 16) | 0x100);
    return;
  }
  pci_fn_t &f = pci[dev];
  for(int i = 0; i < bytes; i++) {
    uint32_t r = (reg + i) & 0xff;
    uint8_t b = v >> (8*i);
    if((dev == SYM_SLOT) && (r >= 0x80)) {
      sym.write8(r - 0x80, b);
      continue;
    }
    if((dev == SYM_SLOT) && ((r == 0x06) || (r == 0x07))) {
      f.cfg[r] &= ~(b & ((r == 0x06) ? 0x01 : 0xf1));   /* status : write one to clear */
      continue;
    }
    f.cfg[r] = (f.cfg[r] & ~f.mask[r]) | (b & f.mask[r]);
  }
  if(dev == SYM_SLOT) {
    sym.pci_cmd = f.cfg[0x04];
  }
  if((dev == FB_SLOT) && (fb_decode != nullptr)) {
    uint32_t b0 = cfg32(FB_SLOT, 0x10) & ~(axfb_t::VRAM_SIZE - 1);
    uint32_t d = b0 | (((b0 != 0) && (f.cfg[0x04] & 2)) ? 1 : 0);
    if(d != fb_decode_val) {
      fb_decode_val = d;
      fb_decode(fb_decode_ctx, d);
    }
  }
}

/* ---- boot flash (Am29F016) ---- */
uint8_t es40_board_t::flash_read(uint64_t off) {
  if(off & 4) {
    return 0;
  }
  uint32_t a = off >> 6;
  if(a >= sizeof(flash.mem)) {
    return 0xff;
  }
  switch(flash.mode)
    {
    case FL_AUTOSEL:
      switch(a & 0xff)
	{
	case 0: return 0x01;   /* AMD */
	case 1: return 0xad;   /* Am29F016 */
	default: return 0;     /* sector protect : unprotected */
	}
    case FL_CONFIRM1:
      flash.mode = FL_CONFIRM0;
      return 0x80;
    case FL_CONFIRM0:
      flash.mode = FL_READ;
      return 0x80;
    default:
      return flash.mem[a];
    }
}

void es40_board_t::flash_write(uint64_t off, uint8_t v) {
  if(off & 4) {
    return;
  }
  uint32_t a = off >> 6;
  if(a >= sizeof(flash.mem)) {
    flash.mode = FL_READ;
    return;
  }
  uint32_t ad = a & 0xffff;
  if((flash.mode != FL_PROGRAM) && ((v == 0xf0) || (v == 0xff))) {
    flash.mode = FL_READ;   /* reset / read array */
    return;
  }
  switch(flash.mode)
    {
    case FL_PROGRAM:
      flash.mem[a] &= v;    /* programming only clears bits */
      flash.mode = FL_READ;
      return;
    case FL_STEP1:
      flash.mode = ((ad == 0x2aaa) && (v == 0x55)) ? FL_STEP2 : FL_READ;
      return;
    case FL_STEP2:
      if(ad != 0x5555) {
	flash.mode = FL_READ;
      }
      else if(v == 0x90) {
	flash.mode = FL_AUTOSEL;
      }
      else if(v == 0xa0) {
	flash.mode = FL_PROGRAM;
      }
      else if(v == 0x80) {
	flash.mode = FL_ERASE3;
      }
      else {
	flash.mode = FL_READ;
      }
      return;
    case FL_ERASE3:
      flash.mode = ((ad == 0x5555) && (v == 0xaa)) ? FL_ERASE4 : FL_READ;
      return;
    case FL_ERASE4:
      flash.mode = ((ad == 0x2aaa) && (v == 0x55)) ? FL_ERASE5 : FL_READ;
      return;
    case FL_ERASE5:
      if((ad == 0x5555) && (v == 0x10)) {
	memset(flash.mem, 0xff, sizeof(flash.mem));
	flash.mode = FL_CONFIRM1;
      }
      else if(v == 0x30) {
	memset(&flash.mem[a & ~0xffffu], 0xff, 0x10000);
	flash.mode = FL_CONFIRM1;
      }
      else {
	flash.mode = FL_READ;
      }
      return;
    default: /* read, autoselect, confirm : only the unlock starts a command */
      flash.mode = ((ad == 0x5555) && (v == 0xaa)) ? FL_STEP1 : FL_READ;
      return;
    }
}

/* ---- RTC (MC146818A / DS1287A semantics) ---- */
static const uint64_t RTC_BOOT_UNIX = 1767225600UL;   /* 2026-01-01 00:00:00 UTC */

/* board time : retired instructions at 500 MHz (2 ns each) */
uint64_t es40_board_t::now_ns() const {
  return s->icnt * 2;
}

void es40_board_t::rtc_reset() {
  memset(&rtc, 0, sizeof(rtc));
  rtc.ram[0x0a] = 0x26;   /* 32.768 kHz time base, 1024 Hz periodic rate */
  rtc.ram[0x0d] = 0x80;   /* VRT : battery good */
  rtc.base_sec = RTC_BOOT_UNIX;
}

static uint8_t rtc_enc(uint8_t regb, int v) {
  return (regb & 4) ? v : to_bcd(v);
}

static int rtc_dec(uint8_t regb, uint8_t v) {
  return (regb & 4) ? v : ((v >> 4) * 10 + (v & 15));
}

/* periodic rate (register A RS3-0) for the 32.768 kHz time base */
static uint64_t rtc_periodic_hz(uint8_t rega) {
  uint32_t rs = rega & 15;
  if(rs == 0) {
    return 0;
  }
  if(rs <= 2) {
    return 256 >> (rs - 1);
  }
  return 32768 >> (rs - 1);
}

/* bring the clock up to now : periodic flag, once-a-second update
 * cycle (time registers, UF, alarm compare -> AF), IRQF and IRQ8 */
void es40_board_t::rtc_tick() {
  uint8_t *r = rtc.ram;
  uint64_t ns = now_ns();
  uint64_t hz = rtc_periodic_hz(r[0x0a]);
  if(hz) {
    uint64_t due = ns * hz / 1000000000UL;
    if(due != rtc.pf_count) {
      rtc.pf_count = due;
      r[0x0c] |= 0x40;
    }
  }
  uint64_t sec = ns / 1000000000UL;
  bool running = ((r[0x0b] & 0x80) == 0) && (((r[0x0a] >> 4) & 7) == 2);
  if(sec != rtc.sec_count) {
    rtc.sec_count = sec;
    if(running) {
      time_t t = static_cast<time_t>(rtc.base_sec + sec);
      struct tm tm;
      gmtime_r(&t, &tm);
      uint8_t b = r[0x0b];
      r[0] = rtc_enc(b, tm.tm_sec);
      r[2] = rtc_enc(b, tm.tm_min);
      if(b & 2) {
	r[4] = rtc_enc(b, tm.tm_hour);
      }
      else {
	int h = tm.tm_hour % 12;
	r[4] = rtc_enc(b, (h == 0) ? 12 : h) | ((tm.tm_hour >= 12) ? 0x80 : 0);
      }
      r[6] = tm.tm_wday + 1;
      r[7] = rtc_enc(b, tm.tm_mday);
      r[8] = rtc_enc(b, tm.tm_mon + 1);
      r[9] = rtc_enc(b, tm.tm_year % 100);
      r[0x0c] |= 0x10;   /* UF */
      /* alarm : 0xc0-0xff in an alarm byte is don't-care */
      bool am = true;
      for(int i = 0; i < 6; i += 2) {
	if(((r[i + 1] & 0xc0) != 0xc0) && (r[i + 1] != r[i])) {
	  am = false;
	}
      }
      if(am) {
	r[0x0c] |= 0x20;
      }
    }
  }
  uint8_t irqf = r[0x0c] & r[0x0b] & 0x70;
  r[0x0c] = (r[0x0c] & 0x70) | (irqf ? 0x80 : 0);
  isa_irq(8, irqf != 0);
}

uint8_t es40_board_t::rtc_read(uint32_t port) {
  switch(port)
    {
    case 0x70:
      return rtc.idx;
    case 0x72:
      return rtc.idx2;
    default:
      break;
    }
  rtc_tick();
  uint8_t a = (port == 0x71) ? (rtc.idx & 0x7f) : (0x80 | (rtc.idx2 & 0x7f));
  uint8_t v = rtc.ram[a];
  if(a == 0x0a) {
    /* UIP : the last 244 us before each update cycle */
    bool running = ((rtc.ram[0x0b] & 0x80) == 0);
    v = (v & 0x7f) | ((running && ((now_ns() % 1000000000UL) >= (1000000000UL - 244000UL))) ? 0x80 : 0);
  }
  if(a == 0x0c) {
    rtc.ram[0x0c] = 0;   /* cleared by the read */
    isa_irq(8, false);
  }
  if(s->from_trace) {
    v = s->trace_result & 0xff;   /* the golden RTC is wall-clock */
  }
  return v;
}

void es40_board_t::rtc_write(uint32_t port, uint8_t v) {
  switch(port)
    {
    case 0x70:
      rtc.idx = v;
      return;
    case 0x72:
      rtc.idx2 = v;
      return;
    default:
      break;
    }
  rtc_tick();
  uint8_t a = (port == 0x71) ? (rtc.idx & 0x7f) : (0x80 | (rtc.idx2 & 0x7f));
  uint8_t *r = rtc.ram;
  switch(a)
    {
    case 0x0a: /* UIP read-only */
      r[a] = (r[a] & 0x80) | (v & 0x7f);
      return;
    case 0x0b:
      if((r[0x0b] & 0x80) && !(v & 0x80)) {
	/* SET 1 -> 0 : the clock restarts from the time just written */
	struct tm tm = {};
	tm.tm_sec = rtc_dec(v, r[0]);
	tm.tm_min = rtc_dec(v, r[2]);
	int h = rtc_dec(v, r[4] & 0x7f);
	if(!(v & 2)) {
	  h = (h % 12) + ((r[4] & 0x80) ? 12 : 0);
	}
	tm.tm_hour = h;
	tm.tm_mday = rtc_dec(v, r[7]);
	tm.tm_mon = rtc_dec(v, r[8]) - 1;
	tm.tm_year = rtc_dec(v, r[9]);
	if(tm.tm_year < 70) {
	  tm.tm_year += 100;
	}
	rtc.base_sec = timegm(&tm) - rtc.sec_count;
      }
      r[a] = v;
      return;
    case 0x0c: /* C and D are read-only */
    case 0x0d:
      return;
    default:
      r[a] = v;
      return;
    }
}

/* ---- ISA I/O space, PCI hose 0 I/O at 801.fc00.0000 ---- */
/* ---- M5229 IDE : ATA disks (ATA/ATAPI-4, T13/1153D) ---- */
enum {
  ATA_BSY = 0x80, ATA_DRDY = 0x40, ATA_DF = 0x20, ATA_DSC = 0x10, ATA_DRQ = 0x08, ATA_ERR = 0x01,
  ATA_ABRT = 0x04,
};

bool es40_board_t::attach_disk(int ch, int unit, const char *fn) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "alpha_iss[es40]: cannot open disk image %s\n", fn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  void *p = mmap(nullptr, st.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_NORESERVE, fd, 0);
  close(fd);
  if(p == MAP_FAILED) {
    return false;
  }
  ide_drive_t &d = ide[ch].drv[unit];
  d.present = true;
  d.img = static_cast<uint8_t *>(p);
  const char *base = strrchr(fn, '/');
  snprintf(d.model, sizeof(d.model), "%s", base ? base + 1 : fn);
  d.sectors = st.st_size / 512;
  /* CHS : 16 heads x 32 sectors (what ES40-Emu's layout search picks for
   * power-of-two images, e.g. 16MB = 64/16/32) */
  d.heads = 16;
  d.spt = 32;
  d.cyl = d.sectors / (d.heads * d.spt);
  /* power-on multiple setting is vendor specific (ATA-4 8.38); the
   * reference powers up at 1 sector, which shows in IDENTIFY word 59 */
  d.multiple = 1;
  ide_reset_chan(ch);
  return true;
}

/* power-on / SRST : drive 0 selected, task file holds the device
 * signature (count 1, sector 1, cylinder 0 for a disk; all ones and head
 * 0xff for an empty slot) */
void es40_board_t::ide_reset_chan(int ch) {
  ide_chan_t &c = ide[ch];
  c.selected = 0;
  bool any = c.drv[0].present;
  c.head = any ? 0 : 0xff;
  c.lba = false;
  c.count = 1;
  c.sector = 1;
  c.cyl_lo = any ? 0 : 0xff;
  c.cyl_hi = any ? 0 : 0xff;
  c.error = 0x01;   /* diagnostic passed */
  c.status = ATA_DRDY | ATA_DSC;
  c.cmd = 0;
  c.remaining = 0;
  c.ptr = c.size = 0;
  ide_irq(ch, false);
}

/* INTRQ -> IRQ14 / IRQ15 (M1543C 44h / 75h defaults), masked by nIEN */
void es40_board_t::ide_irq(int ch, bool level) {
  bool was = ide[ch].intrq && !ide[ch].nien;
  ide[ch].intrq = level;
  bool now = level && !ide[ch].nien;
  if(now && !was && !bm_es40) {
    ide[ch].bm_status |= 0x04;   /* BM status <2> : rising edge of the IDE interrupt */
  }
  isa_irq(ch ? 15 : 14, now);
}

/* Bus Master IDE registers : 16 bytes at BAR4 (M5229 20h, I/O) while the
 * function's I/O decode (04h<0>) is on.  primary at +0, secondary at +8 :
 * +0 command, +2 status, +4..+7 descriptor table pointer, the odd bytes
 * device specific (read 0).  no transfer engine yet : a start with a DMA
 * command pending is reported */
bool es40_board_t::bm_claims(uint32_t port) const {
  const uint8_t *cfg = pci[15].cfg;
  uint32_t base = ((static_cast<uint32_t>(cfg[0x23]) << 24) | (static_cast<uint32_t>(cfg[0x22]) << 16) | (static_cast<uint32_t>(cfg[0x21]) << 8) | cfg[0x20]) & 0xfffffff0;
  return (cfg[0x04] & 1) && (cfg[0x20] & 1) && (base != 0) && (port >= base) && (port < base + 16);
}

uint8_t es40_board_t::bm_read8(uint32_t off) {
  ide_chan_t &c = ide[(off >> 3) & 1];
  uint32_t r = off & 7;
  switch(r)
    {
    case 0: return c.bm_cmd;
    case 2:
      if(bm_es40) {
	return (c.bm_status & 0x07) | (c.drv[0].present ? 0x20 : 0) | (c.drv[1].present ? 0x40 : 0);
      }
      return c.bm_status;
    case 4: case 5: case 6: case 7: return (c.bm_prd >> (8*(r - 4))) & 0xff;
    default: return 0;
    }
}

void es40_board_t::bm_write8(uint32_t off, uint8_t v) {
  int ch = (off >> 3) & 1;
  ide_chan_t &c = ide[ch];
  uint32_t r = off & 7;
  switch(r)
    {
    case 0:
      if((v & 1) && !(c.bm_cmd & 1)) {
	unmodelled("IDE bus master start", 0x801fc000000UL | off, 1, true, v);
      }
      if(!(v & 1)) {
	c.bm_status &= ~0x01;   /* stop clears active */
      }
      c.bm_cmd = v & 0x09;
      return;
    case 2:
      c.bm_status = (c.bm_status & 0x01) | (v & 0x60) | (c.bm_status & 0x06 & ~v);
      if(bm_es40 && (v & 1)) {
	c.bm_status &= ~0x01;   /* ES40-Emu : writing 1 to active clears it */
      }
      return;
    case 4: case 5: case 6: case 7: {
      uint32_t sh = 8*(r - 4);
      c.bm_prd = (c.bm_prd & ~(0xffU << sh)) | (static_cast<uint32_t>(v) << sh);
      c.bm_prd &= ~3U;
      return;
    }
    default:
      return;
    }
}

uint64_t es40_board_t::ide_lba(int ch) const {
  const ide_chan_t &c = ide[ch];
  const ide_drive_t &d = c.drv[c.selected];
  if(c.lba) {
    return (static_cast<uint64_t>(c.head & 0x0f) << 24) | (c.cyl_hi << 16) | (c.cyl_lo << 8) | c.sector;
  }
  uint32_t cyl = (c.cyl_hi << 8) | c.cyl_lo;
  return (static_cast<uint64_t>(cyl) * d.heads + (c.head & 0x0f)) * d.spt + c.sector - 1;
}

/* the IDENTIFY DEVICE block as the reference presents it */
void es40_board_t::ide_identify(int ch) {
  ide_chan_t &c = ide[ch];
  const ide_drive_t &d = c.drv[c.selected];
  uint16_t *w = c.buf;
  memset(w, 0, 512);
  auto str = [&](int word, int nwords, const char *txt) {
    char b[48];
    memset(b, ' ', sizeof(b));
    size_t n = strlen(txt);
    memcpy(b, txt, (n > static_cast<size_t>(2*nwords)) ? 2*nwords : n);
    for(int i = 0; i < nwords; i++) {
      w[word + i] = (static_cast<uint8_t>(b[2*i]) << 8) | static_cast<uint8_t>(b[2*i + 1]);
    }
  };
  uint32_t cyl = (d.cyl > 16383) ? 16383 : d.cyl;
  uint64_t chs = static_cast<uint64_t>(d.cyl) * d.heads * d.spt;
  w[0] = 0x0040;             /* fixed */
  w[1] = cyl;
  w[3] = d.heads;
  w[6] = d.spt;
  str(10, 10, "ES40EM00000");
  str(23, 4, "0.0");
  str(27, 20, d.model);
  w[47] = 0x8000 | 128;      /* READ/WRITE MULTIPLE up to 128 */
  /* no bus master engine (a DMA into DDR from the ARM would bypass the
   * core's caches), so the drive reports PIO only and the OS stays on
   * PIO.  the lockstep mode keeps the reference's DMA capable block */
  w[49] = bm_es40 ? 0x0300 : 0x0200;   /* LBA, DMA */
  w[50] = 0x4000;
  w[51] = 0x0300;            /* PIO timing mode */
  w[53] = 7;                 /* words 54-58, 64-70, 88 valid */
  w[54] = cyl;
  w[55] = d.heads;
  w[56] = d.spt;
  w[57] = chs & 0xffff;
  w[58] = chs >> 16;
  w[59] = d.multiple ? (0x0100 | d.multiple) : 0;
  w[60] = d.sectors & 0xffff;
  w[61] = d.sectors >> 16;
  w[63] = bm_es40 ? ((c.mdma << 8) | 1) : 0; /* MDMA 0 supported; the selected mode as the
			      * reference reports it (a mode number, not ATA's
			      * one-hot select bits) */
  w[64] = 0x0002;            /* PIO 4 */
  w[65] = 480;
  w[66] = 480;
  w[67] = 120;
  w[68] = 120;
  w[80] = 0x001e;            /* ATA-1..4 */
  w[81] = 0x0017;
  w[82] = 0x4000;
  w[83] = 0x4000;
  w[84] = 0x4000;
  w[85] = 0x4000;
  w[86] = 0x4000;
  w[87] = 0x4000;
  c.ptr = 0;
  c.size = 256;
}

/* next data-in block of a read : one sector, or the multiple block */
bool es40_board_t::ide_load_block(int ch) {
  ide_chan_t &c = ide[ch];
  const ide_drive_t &d = c.drv[c.selected];
  uint32_t n = (c.cmd == 0xc4) ? ((c.remaining < d.multiple) ? c.remaining : d.multiple) : 1;
  uint64_t lba = ide_lba(ch);
  if(lba + n > d.sectors) {
    c.status = ATA_DRDY | ATA_DSC | ATA_ERR;
    c.error = 0x10;   /* IDNF */
    c.cmd = 0;
    ide_irq(ch, true);
    return false;
  }
  memcpy(c.buf, d.img + lba * 512, n * 512);
  c.ptr = 0;
  c.size = n * 256;
  c.remaining -= n;
  ide_set_lba(ch, lba + n);
  c.count = c.remaining & 0xff;
  c.status = ATA_DRDY | ATA_DSC | ATA_DRQ;
  ide_irq(ch, true);
  return true;
}

/* advance the task file to the sector after a block */
void es40_board_t::ide_set_lba(int ch, uint64_t nx) {
  ide_chan_t &c = ide[ch];
  const ide_drive_t &d = c.drv[c.selected];
  if(c.lba) {
    c.sector = nx & 0xff;
    c.cyl_lo = (nx >> 8) & 0xff;
    c.cyl_hi = (nx >> 16) & 0xff;
    c.head = (c.head & 0xf0) | ((nx >> 24) & 0x0f);
  }
  else {
    uint32_t cyl = nx / (d.heads * d.spt);
    uint32_t rem = nx % (d.heads * d.spt);
    c.cyl_lo = cyl & 0xff;
    c.cyl_hi = cyl >> 8;
    c.head = (c.head & 0xf0) | (rem / d.spt);
    c.sector = (rem % d.spt) + 1;
  }
}

/* data-out (WRITE SECTORS / WRITE MULTIPLE) : open the next block for the
 * host to fill.  PIO out protocol (ATA-4 9.7) : the first block is asked
 * for with DRQ alone, every later one with an interrupt as well */
void es40_board_t::ide_begin_out(int ch, bool irq) {
  ide_chan_t &c = ide[ch];
  const ide_drive_t &d = c.drv[c.selected];
  uint32_t n = (c.cmd == 0xc5) ? ((c.remaining < d.multiple) ? c.remaining : d.multiple) : 1;
  c.ptr = 0;
  c.size = n * 256;
  c.status = ATA_DRDY | ATA_DSC | ATA_DRQ;
  if(irq) {
    ide_irq(ch, true);
  }
}

/* the host filled a data-out block : write it to the image, then ask for
 * the next one or complete with an interrupt */
void es40_board_t::ide_store_block(int ch) {
  ide_chan_t &c = ide[ch];
  ide_drive_t &d = c.drv[c.selected];
  uint32_t n = c.size / 256;
  uint64_t lba = ide_lba(ch);
  if(lba + n > d.sectors) {
    c.status = ATA_DRDY | ATA_DSC | ATA_ERR;
    c.error = 0x10;   /* IDNF */
    c.cmd = 0;
    ide_irq(ch, true);
    return;
  }
  memcpy(d.img + lba * 512, c.buf, n * 512);
  c.remaining -= n;
  ide_set_lba(ch, lba + n);
  c.count = c.remaining & 0xff;
  if(c.remaining > 0) {
    ide_begin_out(ch, true);
    return;
  }
  c.cmd = 0;
  c.ptr = c.size = 0;
  c.status = ATA_DRDY | ATA_DSC;
  ide_irq(ch, true);
}

void es40_board_t::ide_command(int ch, uint8_t cmd) {
  ide_chan_t &c = ide[ch];
  ide_drive_t &d = c.drv[c.selected];
  static const bool g_ide_dbg = getenv("IDE_DBG") != nullptr;
  if(g_ide_dbg) {
    fprintf(stderr, "IDE ch%d drv%d cmd %02x count %02x sec %02x cyl %02x%02x head %02x icnt %lu\n",
	    ch, c.selected, cmd, c.count, c.sector, c.cyl_hi, c.cyl_lo, c.head, s->icnt);
  }
  ide_irq(ch, false);
  if(!d.present) {
    return;   /* nothing answers a command to an absent device */
  }
  auto done = [&]() {
    c.status = ATA_DRDY | ATA_DSC;
    c.error = 0;
    ide_irq(ch, true);
  };
  auto abort_cmd = [&]() {
    c.status = ATA_DRDY | ATA_DSC | ATA_ERR;
    c.error = ATA_ABRT;
    ide_irq(ch, true);
  };
  c.cmd = 0;
  switch(cmd)
    {
    case 0xec: /* IDENTIFY DEVICE */
      ide_identify(ch);
      c.status = ATA_DRDY | ATA_DSC | ATA_DRQ;
      c.error = 0;
      ide_irq(ch, true);
      return;
    case 0x20: /* READ SECTORS (with / without retries) */
    case 0x21:
      c.cmd = 0x20;
      c.remaining = c.count ? c.count : 256;
      c.error = 0;
      ide_load_block(ch);
      return;
    case 0xc4: /* READ MULTIPLE */
      if(d.multiple == 0) {
	abort_cmd();
	return;
      }
      c.cmd = 0xc4;
      c.remaining = c.count ? c.count : 256;
      c.error = 0;
      ide_load_block(ch);
      return;
    case 0x30: /* WRITE SECTORS (with / without retries) */
    case 0x31:
      c.cmd = 0x30;
      c.remaining = c.count ? c.count : 256;
      c.error = 0;
      ide_begin_out(ch, false);
      return;
    case 0xc5: /* WRITE MULTIPLE */
      if(d.multiple == 0) {
	abort_cmd();
	return;
      }
      c.cmd = 0xc5;
      c.remaining = c.count ? c.count : 256;
      c.error = 0;
      ide_begin_out(ch, false);
      return;
    case 0xc6: /* SET MULTIPLE MODE : power of two up to 128, 0 disables */
      if((c.count > 128) || (c.count & (c.count - 1))) {
	abort_cmd();
	return;
      }
      d.multiple = c.count;
      done();
      return;
    case 0xef: /* SET FEATURES : only 03h set transfer mode, as the reference */
      if(c.feature != 0x03) {
	abort_cmd();
      }
      else if(c.count < 0x10) {
	done();      /* any PIO mode */
      }
      else if((c.count >= 0x20) && (c.count <= 0x22)) {
	if(!bm_es40) {
	  abort_cmd();   /* no DMA (IDENTIFY word 49) */
	  return;
	}
	c.mdma = c.count & 3;
	done();
      }
      else if((c.count >= 0x40) && (c.count <= 0x42)) {
	abort_cmd(); /* no Ultra DMA */
      }
      /* other mode values : the reference neither completes nor aborts */
      return;
    case 0x91: /* INITIALIZE DEVICE PARAMETERS */
    case 0x10: /* RECALIBRATE */
    case 0x70: /* SEEK */
    case 0x40: /* READ VERIFY */
    case 0x41:
    case 0xe0: case 0xe1: case 0xe2: case 0xe3: case 0xe6: case 0xe7:   /* power / flush */
      done();
      return;
    case 0x08: /* DEVICE RESET.  ATA-4 says a non-packet device aborts it; the
		* reference accepts it (for Tru64) with no interrupt, and we
		* follow the reference so lockstep holds : diagnostic code 01,
		* disk signature, DRDY */
      c.error = 0x01;
      c.count = 1;
      c.sector = 1;
      c.cyl_lo = 0;
      c.cyl_hi = 0;
      c.head = 0;
      c.status = ATA_DRDY | ATA_DSC;
      return;
    case 0xe5: /* CHECK POWER MODE : active */
      c.count = 0xff;
      done();
      return;
    default:
      unmodelled("ATA command", ch ? 0x801fc000177UL : 0x801fc0001f7UL, 1, true, cmd);
    }
}

uint64_t es40_board_t::ide_read(int ch, uint32_t off, int bytes, bool ctl) {
  ide_chan_t &c = ide[ch];
  bool any = c.drv[0].present || c.drv[1].present;
  bool sel = c.drv[c.selected].present;
  if(ctl) {
    if(off == 1) {
      uint8_t v = ((c.selected == 0) ? 1 : 2) | (c.head << 2);
      return static_cast<uint8_t>(~v);   /* drive address register */
    }
    uint8_t st = sel ? c.status : 0;     /* alternate status : no INTRQ side effect */
    if(s->from_trace) {
      st = s->trace_result & 0xff;       /* golden busy timing is a host thread */
    }
    return st;
  }
  if(!any) {
    return (bytes == 8) ? ~0UL : ((1UL << (8*bytes)) - 1);   /* empty channel floats high */
  }
  switch(off)
    {
    case 0: { /* data */
      uint64_t v = 0;
      for(int i = 0; i < bytes; i += 2) {
	uint16_t wd = 0;
	if((c.status & ATA_DRQ) && (c.ptr < c.size)) {
	  wd = c.buf[c.ptr++];
	}
	v |= static_cast<uint64_t>(wd) << (8*i);
	if((c.status & ATA_DRQ) && (c.ptr >= c.size)) {
	  if((c.cmd != 0) && (c.remaining > 0)) {
	    ide_load_block(ch);
	  }
	  else {
	    c.status = ATA_DRDY | ATA_DSC;
	    c.cmd = 0;
	  }
	}
      }
      return v;
    }
    case 1: return c.error;
    case 2: return c.count;
    case 3: return c.sector;
    case 4: return c.cyl_lo;
    case 5: return c.cyl_hi;
    case 6: return 0xa0 | (c.lba ? 0x40 : 0) | (c.selected << 4) | (c.head & 0x0f);
    default: { /* status : reading it acknowledges INTRQ */
      uint8_t st = sel ? c.status : 0;
      ide_irq(ch, false);
      if(s->from_trace) {
	st = s->trace_result & 0xff;
      }
      return st;
    }
    }
}

void es40_board_t::ide_write(int ch, uint32_t off, uint64_t v, int bytes, bool ctl) {
  ide_chan_t &c = ide[ch];
  if(ctl) {
    if(off == 0) {   /* device control : SRST <2>, nIEN <1> */
      bool was = c.srst;
      c.srst = (v >> 2) & 1;
      c.nien = (v >> 1) & 1;
      if(was && !c.srst) {
	ide_reset_chan(ch);
      }
      else if(c.srst) {
	c.status = ATA_BSY;
      }
      ide_irq(ch, c.intrq);
    }
    return;
  }
  switch(off)
    {
    case 0: /* data out */
      if(!(c.status & ATA_DRQ) || ((c.cmd != 0x30) && (c.cmd != 0xc5))) {
	return;
      }
      for(int i = 0; i < bytes; i += 2) {
	if(c.ptr < c.size) {
	  c.buf[c.ptr++] = (v >> (8*i)) & 0xffff;
	}
      }
      if(c.ptr >= c.size) {
	ide_store_block(ch);
      }
      return;
    case 1: c.feature = v; return;
    case 2: c.count = v; return;
    case 3: c.sector = v; return;
    case 4: c.cyl_lo = v; return;
    case 5: c.cyl_hi = v; return;
    case 6:
      c.selected = (v >> 4) & 1;
      c.head = v & 0x0f;
      c.lba = (v >> 6) & 1;
      return;
    default:
      ide_command(ch, v);
      return;
    }
}

/* an ISA port no device claims : the M1543C forwards it to an empty ISA
 * bus, reads float high, writes go nowhere.  the first access to each
 * port is logged so a missing device stays visible */
uint64_t es40_board_t::isa_empty(uint32_t port, int bytes, bool wr) {
  static bool seen[0x10000];
  if(!seen[port]) {
    seen[port] = true;
    fprintf(stderr, "alpha_iss[es40]: empty ISA port %s%d 0x%x at pc %lx, icnt %lu\n",
	    wr ? "write" : "read", bytes * 8, port, s->pc, s->icnt);
  }
  return (bytes == 8) ? ~0UL : ((1UL << (8*bytes)) - 1);
}

/* FDC : decoded at LDN 0's base while LDN 0 is active (index 30h, 0 at
 * reset).  base+6/+7 are the IDE channel's (DIR bit 7 is not modelled) */
bool es40_board_t::fdc_claims(uint32_t port) const {
  const uint8_t *f = sio.ldn[0];
  uint32_t base = (static_cast<uint32_t>(f[0x60]) << 8) | f[0x61];
  return (f[0x30] & 1) && (port >= base) && (port < base + 6);
}

uint8_t es40_board_t::fdc_read(uint32_t port) {
  const uint8_t *f = sio.ldn[0];
  uint32_t off = port - ((static_cast<uint32_t>(f[0x60]) << 8) | f[0x61]);
  switch(off)
    {
    case 0:
    case 1:
      /* SRA / SRB : PS/2 mode only; in AT mode (LDN 0 F0h<3>) SD[7:0] are
       * tri-state, so the read floats high like an empty port */
      if(f[0xf0] & 0x08) {
	return 0xff;
      }
      unmodelled("FDC PS/2 status register read", 0x801fc000000UL | port, 1, false, 0);
      return 0xff;
    case 2: return fdc_dor;
    case 3: return fdc_tdr & 3;   /* <7:2> undriven; the reference reads them 0 */
    case 4: return (fdc_dor & 4) ? 0x80 : 0x00;  /* MSR : RQM once out of reset (DOR nRESET) */
    default:
      unmodelled("FDC register read", 0x801fc000000UL | port, 1, false, 0);
    }
}

void es40_board_t::fdc_write(uint32_t port, uint8_t v) {
  const uint8_t *f = sio.ldn[0];
  uint32_t off = port - ((static_cast<uint32_t>(f[0x60]) << 8) | f[0x61]);
  switch(off)
    {
    case 0:
    case 1:
      return;   /* SRA / SRB are read only (Table 4-3) */
    case 2: fdc_dor = v; return;
    case 3: fdc_tdr = v & 3; return;
    case 4: fdc_dsr = v; return;
    default:
      unmodelled("FDC register write", 0x801fc000000UL | port, 1, true, v);
    }
}

static bool is_dma_port(uint32_t port) {
  return (port <= 0x0f) || ((port >= 0x80) && (port <= 0x8f)) || ((port >= 0xc0) && (port <= 0xdf));
}

uint64_t es40_board_t::isa_read(uint32_t port, int bytes) {
  if(is_dma_port(port)) {
    return dma_read(port);
  }
  if(bm_claims(port)) {
    const uint8_t *cfg = pci[15].cfg;
    uint32_t base = ((static_cast<uint32_t>(cfg[0x23]) << 24) | (static_cast<uint32_t>(cfg[0x22]) << 16) | (static_cast<uint32_t>(cfg[0x21]) << 8) | cfg[0x20]) & 0xfffffff0;
    uint64_t v = 0;
    for(int i = 0; i < bytes; i++) {
      v |= static_cast<uint64_t>(bm_read8((port - base + i) & 15)) << (8*i);
    }
    return v;
  }
  if((port >= 0x1f0) && (port <= 0x1f7)) {
    return ide_read(0, port - 0x1f0, bytes, false);
  }
  if((port >= 0x170) && (port <= 0x177)) {
    return ide_read(1, port - 0x170, bytes, false);
  }
  if((port == 0x3f6) || (port == 0x3f7)) {
    return ide_read(0, port - 0x3f6, bytes, true);
  }
  if(fdc_claims(port)) {
    return fdc_read(port);
  }
  if((port == 0x376) || (port == 0x377)) {
    return ide_read(1, port - 0x376, bytes, true);
  }
  switch(port)
    {
    case 0x370:
    case 0x371:
      return sio_read(port);
    case 0x70: case 0x71: case 0x72: case 0x73:
      return rtc_read(port);
    case 0x20: case 0x21:
      return pic_read(0, port & 1);
    case 0xa0: case 0xa1:
      return pic_read(1, port & 1);
    case 0x4d0: case 0x4d1:
      return pic[port & 1].elcr;
    case 0x22:
      return pic_cfg_index;
    case 0x23: /* PIC control : 3 / 4 = ELCR1 / ELCR2, 1 2 5 = CFG (unmodelled, read 0) */
      switch(pic_cfg_index)
	{
	case 0x03: return pic[0].elcr;
	case 0x04: return pic[1].elcr;
	case 0x01: case 0x02: case 0x05: return 0;
	default: return 0xff;
	}
    case 0x40: case 0x41: case 0x42:
      return pit_read(port - 0x40);
    case 0x61: {
      /* port B : refresh toggle <4> (15 us), OUT2 <5> */
      uint8_t v = (port61 & 0x0f) | (((now_ns() / 15000) & 1) ? 0x10 : 0) | (pit_out(2) ? 0x20 : 0);
      if(s->from_trace) {
	v = s->trace_result & 0xff;   /* wall-clock refresh bit in the golden */
      }
      return v;
    }
    case 0x60: case 0x64:
      return kbc_read(port);
    case 0x3f8: case 0x3f9: case 0x3fa: case 0x3fb: case 0x3fc: case 0x3fd: case 0x3fe: case 0x3ff:
      return uart_read(0, port - 0x3f8);
    case 0x2f8: case 0x2f9: case 0x2fa: case 0x2fb: case 0x2fc: case 0x2fd: case 0x2fe: case 0x2ff:
      return uart_read(1, port - 0x2f8);
    default:
      return isa_empty(port, bytes, false);
    }
}

void es40_board_t::isa_write(uint32_t port, uint64_t v, int bytes) {
  if(is_dma_port(port)) {
    dma_write(port, v);
    return;
  }
  if(bm_claims(port)) {
    const uint8_t *cfg = pci[15].cfg;
    uint32_t base = ((static_cast<uint32_t>(cfg[0x23]) << 24) | (static_cast<uint32_t>(cfg[0x22]) << 16) | (static_cast<uint32_t>(cfg[0x21]) << 8) | cfg[0x20]) & 0xfffffff0;
    for(int i = 0; i < bytes; i++) {
      bm_write8((port - base + i) & 15, (v >> (8*i)) & 0xff);
    }
    return;
  }
  if((port >= 0x1f0) && (port <= 0x1f7)) {
    ide_write(0, port - 0x1f0, v, bytes, false);
    return;
  }
  if((port >= 0x170) && (port <= 0x177)) {
    ide_write(1, port - 0x170, v, bytes, false);
    return;
  }
  if((port == 0x3f6) || (port == 0x3f7)) {
    ide_write(0, port - 0x3f6, v, bytes, true);
    return;
  }
  if(fdc_claims(port)) {
    fdc_write(port, v);
    return;
  }
  if((port == 0x376) || (port == 0x377)) {
    ide_write(1, port - 0x376, v, bytes, true);
    return;
  }
  switch(port)
    {
    case 0x370:
    case 0x371:
      sio_write(port, v);
      return;
    case 0x70: case 0x71: case 0x72: case 0x73:
      rtc_write(port, v);
      return;
    case 0x20: case 0x21:
      pic_write(0, port & 1, v);
      return;
    case 0xa0: case 0xa1:
      pic_write(1, port & 1, v);
      return;
    case 0x4d0: case 0x4d1:
      pic[port & 1].elcr = v & ((port & 1) ? 0xde : 0xf8);   /* IRQ0-2, 8, 13 are edge only */
      pic_update();
      return;
    case 0x40: case 0x41: case 0x42: case 0x43:
      pit_write(port, v);
      return;
    case 0x22:
      pic_cfg_index = v;
      return;
    case 0x23:
      if((pic_cfg_index == 0x03) || (pic_cfg_index == 0x04)) {
	pic[pic_cfg_index - 3].elcr = v;
	pic_update();
      }
      else if((pic_cfg_index != 0x01) && (pic_cfg_index != 0x02) && (pic_cfg_index != 0x05)) {
	unmodelled("PIC control index", 0x801fc000023UL, 1, true, v);
      }
      return;
    case 0x61: {
      bool rise = !(port61 & 1) && (v & 1);
      port61 = v & 0x0f;
      if(rise) {
	pit[2].counting = true;      /* gate 2 rising (re)starts counter 2 */
	pit[2].start_ns = now_ns();
      }
      return;
    }
    case 0x60: case 0x64:
      kbc_write(port, v);
      return;
    case 0x3f8: case 0x3f9: case 0x3fa: case 0x3fb: case 0x3fc: case 0x3fd: case 0x3fe: case 0x3ff:
      uart_write(0, port - 0x3f8, v);
      return;
    case 0x2f8: case 0x2f9: case 0x2fa: case 0x2fb: case 0x2fc: case 0x2fd: case 0x2fe: case 0x2ff:
      uart_write(1, port - 0x2f8, v);
      return;
    default:
      isa_empty(port, bytes, true);
      return;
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

static uint64_t rtc_periodic_hz(uint8_t rega);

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
      /* IPREQ <15:12> sets the target's IPINTR <11:8>; cpu 0 only */
      if(v & 0xe000UL) {
	unmodelled("cchip MISC IPI to cpu 1-3", 0x801a0000080UL, 8, true, v);
      }
      if(v & 0x1000UL) {
	cchip.misc |= 0x100;
      }
      cpu_irq(2, (cchip.misc & 0x10) != 0);    /* ITINTR <4> -> irq_h[2] */
      cpu_irq(3, (cchip.misc & 0x100) != 0);   /* IPINTR <8> -> irq_h[3] */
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

void es40_board_t::board_tick() {
  if(sym_present) {
    sym.tick();
  }
  if((com2_listen_fd >= 0) && ((++com2_tick & 4095) == 0)) {
    com2_poll();
  }
  if(kbc_work()) {
    kbc_tick();
  }
  uint64_t ns = now_ns();
  if(vnc.active() && (ns >= next_vnc_ns)) {
    next_vnc_ns = ns + 5000000UL;   /* input every 5 ms of guest time */
    vnc_poll(ns);
  }
  if(fb_present && !fb_snap.empty() && (ns >= next_fb_snap_ns)) {
    next_fb_snap_ns = ns + 100000000UL;
    /* with the PL decoding BAR0 its stores never reach the model : snapshot every time */
    if(fb.dirty || (fb_decode_val & 1)) {
      fb.snapshot(fb_snap);
    }
  }
  if(vga_present && !vga_snap.empty() && (ns >= next_vga_snap_ns)) {
    /* the screen, every 100ms of guest time it changed */
    next_vga_snap_ns = ns + 100000000UL;
    if(vga.dirty) {
      vga.snapshot(vga_snap);
    }
  }
  if(ns < next_tick_ns) {
    return;
  }
  uint64_t hz = rtc_periodic_hz(rtc.ram[0x0a]);
  next_tick_ns = ns + (hz ? (1000000000UL / hz) : 1000000000UL);
  interval_timer_tick();
}

/* keep in step with board_tick and sym810_t::tick / timers : every
 * condition they test against the clock, as a deadline */
uint64_t es40_board_t::next_event_ns() const {
  uint64_t ns = next_tick_ns;
  if(vga_present && !vga_snap.empty() && (next_vga_snap_ns < ns)) {
    ns = next_vga_snap_ns;
  }
  if(sym_present) {
    if(sym.running && !sym.step_is_noop()) {
      return now_ns();
    }
    if(sym.sel_pending && sym.sel_deadline && (sym.sel_deadline < ns)) {
      ns = sym.sel_deadline;
    }
    if(sym.gen_armed && (sym.gen_deadline < ns)) {
      ns = sym.gen_deadline;
    }
  }
  return ns;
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
    case 0x800: /* PCI reset (Tsunami HRM 8.7) : resets this hose's devices (the 53C810's chip state) */
      if((n == 0) && sym_present) {
	sym.reset();
      }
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
/* PIO (bit 43 set) : bits <42:35> are don't cares (Tsunami HRM 10.1).
 * Linux reaches the chipset through kseg, where SPE[1] sign-extends
 * VA<40> into PA<43:41> */
static uint64_t pio_addr(uint64_t pa) {
  return (pa & (1UL << 43)) ? (pa & 0x807ffffffffUL) : pa;
}

uint64_t es40_board_t::io_read_exec(uint64_t pa, int bytes) {
  pa = pio_addr(pa);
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
  if((pa >= 0x80100000000UL) && (pa < 0x80108000000UL)) {
    return flash_read(pa - 0x80100000000UL);
  }
  if((pa >= 0x80110000000UL) && (pa < 0x80110100000UL)) {
    return dpr[(pa - 0x80110000000UL) >> 6];
  }
  if((pa >= 0x80130000000UL) && (pa <= 0x8013fffffffUL)) {
    return tig_read(pa & 0x3fffffff);
  }
  /* hose 0 PCI I/O, 32MB at 801.fc00.0000 : below 64K the M1543C's ISA
   * ports; above it only a PCI BAR (SRM puts the M5229 bus master at
   * 0x10010 when booting Tru64) */
  if((pa >= 0x801fc000000UL) && (pa < 0x801fe000000UL)) {
    uint32_t port = pa & 0x1ffffff;
    if(sym_io_hit(port)) {
      return sym_read(port & 0xff, bytes);
    }
    if(vga_io_hit(port)) {
      return vga_io_read(port, bytes);
    }
    if((port < 0x10000) || bm_claims(port)) {
      return isa_read(port, bytes);
    }
  }
  if((pa >= 0x801fe000000UL) && (pa < 0x801ff000000UL)) {
    return pci_cfg_read(0, pa & 0xffffff, bytes);
  }
  if((pa >= 0x803fe000000UL) && (pa < 0x803ff000000UL)) {
    return pci_cfg_read(1, pa & 0xffffff, bytes);
  }
  if(pa == 0x801f8000000UL) {
    return pic_iack();   /* PCI interrupt acknowledge (Tsunami HRM 10.1.3) */
  }
  /* hose 0 PCI memory (dense, 800.0000.0000 + PCI address) : the 53C810 BAR1 */
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && sym_mem_hit(static_cast<uint32_t>(pa))) {
    return sym_read(pa & 0xff, bytes);
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && vga_mem_hit(static_cast<uint32_t>(pa))) {
    return vga_mem_read(static_cast<uint32_t>(pa), bytes);
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && fb_mem_hit(static_cast<uint32_t>(pa))) {
    return fb_mem_read(static_cast<uint32_t>(pa), bytes);
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80001000000UL)) {
    /* hose 0 memory below 16MB with no PCI target : the M1543C claims it
     * subtractively as ISA memory, an empty ISA bus floats high */
    return (bytes == 8) ? ~0UL : ((1UL << (8*bytes)) - 1);
  }
  unmodelled("physical", pa, bytes, false, 0);
}

void es40_board_t::io_write_exec(uint64_t pa, uint64_t v, int bytes) {
  pa = pio_addr(pa);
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
  if((pa >= 0x80100000000UL) && (pa < 0x80108000000UL)) {
    flash_write(pa - 0x80100000000UL, v);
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
  if((pa >= 0x801fc000000UL) && (pa < 0x801fe000000UL) && sym_io_hit(pa & 0x1ffffff)) {
    sym_write(pa & 0xff, v, bytes);
    return;
  }
  if((pa >= 0x801fc000000UL) && (pa < 0x801fe000000UL) && vga_io_hit(pa & 0x1ffffff)) {
    vga_io_write(pa & 0x1ffffff, v, bytes);
    return;
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && sym_mem_hit(static_cast<uint32_t>(pa))) {
    sym_write(pa & 0xff, v, bytes);
    return;
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && vga_mem_hit(static_cast<uint32_t>(pa))) {
    vga_mem_write(static_cast<uint32_t>(pa), v, bytes);
    return;
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80100000000UL) && fb_mem_hit(static_cast<uint32_t>(pa))) {
    fb_mem_write(static_cast<uint32_t>(pa), v, bytes);
    return;
  }
  if((pa >= 0x801fc000000UL) && (pa < 0x801fe000000UL) &&
     (((pa & 0x1ffffff) < 0x10000) || bm_claims(pa & 0x1ffffff))) {
    isa_write(pa & 0x1ffffff, v, bytes);
    return;
  }
  if((pa >= 0x801fe000000UL) && (pa < 0x801ff000000UL)) {
    pci_cfg_write(0, pa & 0xffffff, v, bytes);
    return;
  }
  if((pa >= 0x803fe000000UL) && (pa < 0x803ff000000UL)) {
    pci_cfg_write(1, pa & 0xffffff, v, bytes);
    return;
  }
  if((pa >= 0x80000000000UL) && (pa < 0x80001000000UL)) {
    return;   /* ISA memory, nothing there */
  }
  unmodelled("physical", pa, bytes, true, v);
}

/* ---- the SRM console image (alpha_iss and axpcore --srm) ---- */
static const uint64_t SRM_HDR_LEN = 0x240;      /* cl67srmrom.exe header */

bool es40_load_srm_rom(uint8_t *mem, const char *fn) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "cannot open srm rom %s\n", fn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  if(st.st_size <= static_cast<off_t>(SRM_HDR_LEN)) {
    fprintf(stderr, "%s is too short to be an SRM ROM image\n", fn);
    close(fd);
    return false;
  }
  ssize_t n = pread(fd, mem + ES40_SRM_LOAD_PA, st.st_size - SRM_HDR_LEN, SRM_HDR_LEN);
  close(fd);
  if(n != st.st_size - static_cast<off_t>(SRM_HDR_LEN)) {
    fprintf(stderr, "short read on %s\n", fn);
    return false;
  }
  return true;
}

/* the SRM partition (signature "CPQ\0" at +0x14) : its self-decompressing
 * payload follows the 0x40-byte header and loads at the same PA as the
 * cl67srmrom.exe payload */
static const uint32_t FLASH_SRM_OFF = 0x10000;
static const uint32_t FLASH_SRM_LEN = 0xe0000;
static const uint32_t FLASH_CPQ_HDR = 0x40;

bool es40_load_srm_flash(uint8_t *mem, const uint8_t *flash) {
  const uint8_t *sig = flash + FLASH_SRM_OFF + 0x14;
  if(!(sig[0] == 'C' && sig[1] == 'P' && sig[2] == 'Q' && sig[3] == 0)) {
    return false;
  }
  memcpy(mem + ES40_SRM_LOAD_PA, flash + FLASH_SRM_OFF + FLASH_CPQ_HDR, FLASH_SRM_LEN - FLASH_CPQ_HDR);
  return true;
}

/* debug : the I/O ring (ES40_IO_RING) */
struct io_ring_ent_t {
  uint64_t pa, v, ns;
  uint32_t bytes;
  char rw;
  uint32_t n;   /* identical consecutive records folded into this one */
};
static const uint32_t IO_RING_N = 1u << 20;
static io_ring_ent_t *io_ring() {
  static io_ring_ent_t *const r = getenv("ES40_IO_RING") ? new io_ring_ent_t[IO_RING_N] : nullptr;
  return r;
}
static uint64_t g_io_ring_n = 0;
static void io_ring_put(io_ring_ent_t *r, char rw, uint64_t pa, uint64_t v, uint64_t ns, int bytes) {
  if(g_io_ring_n != 0) {
    io_ring_ent_t &l = r[(g_io_ring_n - 1) % IO_RING_N];
    if((l.rw == rw) && (l.pa == pa) && (l.v == v) && (l.bytes == static_cast<uint32_t>(bytes))) {
      l.n++;
      return;
    }
  }
  r[g_io_ring_n++ % IO_RING_N] = {pa, v, ns, static_cast<uint32_t>(bytes), rw, 1};
}

uint64_t es40_board_t::io_read(uint64_t pa, int bytes) {
  uint64_t v = io_read_exec(pa, bytes);
  io_ring_ent_t *r = io_ring();
  if(r != nullptr) {
    io_ring_put(r, 'R', pa, v, now_ns(), bytes);
  }
  return v;
}

void es40_board_t::io_write(uint64_t pa, uint64_t v, int bytes) {
  io_ring_ent_t *r = io_ring();
  if(r != nullptr) {
    io_ring_put(r, 'W', pa, v, now_ns(), bytes);
  }
  io_write_exec(pa, v, bytes);
}

void es40_board_t::io_ring_dump(const char *fn) {
  io_ring_ent_t *r = io_ring();
  FILE *f = (r != nullptr) ? fopen(fn, "w") : nullptr;
  if(f == nullptr) {
    return;
  }
  uint64_t n = (g_io_ring_n < IO_RING_N) ? g_io_ring_n : IO_RING_N;
  for(uint64_t i = g_io_ring_n - n; i < g_io_ring_n; i++) {
    const io_ring_ent_t &e = r[i % IO_RING_N];
    fprintf(f, "%c %011llx %u %llx %llu x%u\n", e.rw, static_cast<unsigned long long>(e.pa), e.bytes,
	    static_cast<unsigned long long>(e.v), static_cast<unsigned long long>(e.ns), e.n);
  }
  fclose(f);
  fprintf(stderr, "es40_board: %llu I/O records, last %llu written to %s\n",
	  static_cast<unsigned long long>(g_io_ring_n), static_cast<unsigned long long>(n), fn);
}

/* ---- COM2 <-> TCP bridge (kernel debugger) ---- */
bool es40_board_t::com2_tcp(int port) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if(fd < 0) {
    perror("es40_board: com2 socket");
    return false;
  }
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  struct sockaddr_in a;
  memset(&a, 0, sizeof(a));
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_ANY);
  a.sin_port = htons(static_cast<uint16_t>(port));
  if((bind(fd, reinterpret_cast<struct sockaddr *>(&a), sizeof(a)) < 0) || (listen(fd, 1) < 0)) {
    perror("es40_board: com2 bind/listen");
    close(fd);
    return false;
  }
  fcntl(fd, F_SETFL, O_NONBLOCK);
  com2_listen_fd = fd;
  fprintf(stderr, "es40_board: COM2 on TCP port %d\n", port);
  return true;
}

void es40_board_t::com2_poll() {
  if(com2_fd < 0) {
    int c = accept(com2_listen_fd, nullptr, nullptr);
    if(c < 0) {
      return;
    }
    fcntl(c, F_SETFL, O_NONBLOCK);
    int one = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    com2_fd = c;
    fprintf(stderr, "es40_board: COM2 client connected\n");
  }
  uart_t &u = uart[1];
  bool got = false;
  for(;;) {
    int nx = (u.rx_wr + 1) % 64;
    if(nx == u.rx_rd) {
      break;
    }
    uint8_t b;
    ssize_t r = recv(com2_fd, &b, 1, 0);
    if(r == 0) {
      close(com2_fd);
      com2_fd = -1;
      fprintf(stderr, "es40_board: COM2 client gone\n");
      break;
    }
    if(r < 0) {
      break;
    }
    u.rx[u.rx_wr] = b;
    u.rx_wr = nx;
    got = true;
  }
  if(got) {
    uart_irq_pending(u);
  }
}
