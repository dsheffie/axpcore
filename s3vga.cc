#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <algorithm>
#include "s3vga.hh"

/* see s3vga.hh for what this is written from and what it leaves out */

s3vga_t::s3vga_t() {
  vram = new uint8_t[VRAM_SIZE];
  memset(rom, 0, sizeof(rom));
  rom_len = 0;
  reset();
}

s3vga_t::~s3vga_t() {
  delete [] vram;
}

bool s3vga_t::load_rom(const char *fn) {
  FILE *fp = fopen(fn, "rb");
  if(fp == nullptr) {
    fprintf(stderr, "s3vga: can't open %s\n", fn);
    return false;
  }
  rom_len = fread(rom, 1, sizeof(rom), fp);
  fclose(fp);
  if((rom_len < 3) || (rom[0] != 0x55) || (rom[1] != 0xaa)) {
    fprintf(stderr, "s3vga: %s is not a PCI option ROM (no 55 AA)\n", fn);
    return false;
  }
  return true;
}

void s3vga_t::reset() {
  memset(vram, 0, VRAM_SIZE);
  misc = 0;
  feature = 0;
  vse = 0;
  seq_idx = 0;
  memset(seq, 0, sizeof(seq));
  crtc_idx = 0;
  memset(crtc, 0, sizeof(crtc));
  gc_idx = 0;
  memset(gc, 0, sizeof(gc));
  attr_idx = 0;
  memset(attr, 0, sizeof(attr));
  attr_ff = false;
  dac_mask = 0xff;
  dac_wr = 0;
  dac_rd = 0;
  dac_sub = 0;
  dac_state = 0;
  memset(dac, 0, sizeof(dac));
  memset(latch, 0, sizeof(latch));
  subsys_ctl = 0;
  adv_fn = 0;
  memset(eng, 0, sizeof(eng));
  memset(eng_multi, 0, sizeof(eng_multi));
  memset(eng_hi, 0, sizeof(eng_hi));
  eng_rd_sel = 0;
  eng_rd_val = 0;
  memset(&xfer, 0, sizeof(xfer));
  eng_cmds = 0;
  st_eng_pix = 0;
  st_pix_trans = 0;
  st_fb_rd = 0;
  st_fb_wr = 0;
  eng_multi[3] = 0xfff;   /* scissors bottom / right : the whole engine space */
  eng_multi[4] = 0xfff;
  /* Trio64 : device ID high / low, revision, chip ID; bootstrap
   * configuration 4MB EDO; system configuration reset value */
  crtc[0x2d] = 0x88;
  crtc[0x2e] = 0x11;
  crtc[0x2f] = 0x00;
  crtc[0x30] = 0xe1;
  crtc[0x36] = 0x1e;
  crtc[0x40] = 0x30;
  dirty = true;
}

bool s3vga_t::claims_io(uint32_t port) const {
  /* 3BC-3BF is the parallel port (LPT at the MDA address), not VGA */
  if((port >= 0x3b0) && (port <= 0x3df) && !((port >= 0x3bc) && (port <= 0x3bf))) {
    return true;
  }
  if(((port & ~1u) == 0x42e8) || ((port & ~1u) == 0x4ae8)) {
    return true;
  }
  if((port >= 0xe2e8) && (port <= 0xe2eb)) {
    return true;   /* PIX_TRANS (E2EA/E2EB : its upper half on a 32-bit bus) */
  }
  return ((port & 0x3fc) == 0x2e8) && (port >= 0x82e8) && (port <= 0xbeeb);
}

uint8_t s3vga_t::crtc_read(uint8_t idx) const {
  return crtc[idx];
}

/* CR11<7> write-protects CR00-CR07, except the line compare bit CR07<4> */
void s3vga_t::crtc_write(uint8_t idx, uint8_t v) {
  if((crtc[0x11] & 0x80) && (idx <= 7)) {
    if(idx == 7) {
      crtc[7] = (crtc[7] & ~0x10) | (v & 0x10);
    }
    return;
  }
  if((idx == 0x2d) || (idx == 0x2e) || (idx == 0x2f) || (idx == 0x30)) {
    return;   /* read-only identification */
  }
  crtc[idx] = v;
}

bool s3vga_t::io_read8(uint32_t port, uint64_t ns, uint8_t &v) {
  bool mono = !(misc & 1);
  switch(port)
    {
    case 0x3b4: case 0x3b5: case 0x3ba:
    case 0x3d4: case 0x3d5: case 0x3da:
      if(mono != (port < 0x3c0)) {
	v = 0xff;   /* the other CRTC address : nobody answers */
	return true;
      }
      if((port & 0xf) == 0x4) {
	v = crtc_idx;
      }
      else if((port & 0xf) == 0x5) {
	v = crtc_read(crtc_idx);
      }
      else {
	/* input status 1 : <3> vertical retrace, <0> display disabled.
	 * 60 Hz frame of 525 lines of 31.78 us, retrace the first 2 lines;
	 * reading it resets the attribute flip-flop */
	uint64_t f = ns % 16683000UL;
	bool vr = f < 63556UL;
	bool dd = vr || ((f % 31778UL) >= 25422UL);
	v = (vr ? 0x08 : 0) | (dd ? 0x01 : 0);
	attr_ff = false;
      }
      return true;
    case 0x3b8: case 0x3d8: case 0x3d9:
      v = 0xff;   /* MDA / CGA mode and colour select : not a VGA register */
      return true;
    case 0x42e8: v = 0x00; return true;   /* subsystem status : no interrupts pending */
    case 0x42e9: v = 0x00; return true;
    case 0x4ae8: v = adv_fn; return true;
    case 0x4ae9: v = adv_fn >> 8; return true;
    case 0x9ae8: case 0x9ae9:
      v = 0x00;   /* graphics processor status : not busy, FIFO empty */
      return true;
    case 0xbee8: {
      /* read register select order : MIN_AXIS_PCNT, SCISSORS_T/L/B/R,
       * PIX_CNTL (index A), MULT_MISC (index E), the command (bits 15-13
       * read 0), subsystem status, video subsystem enable, index D; a read
       * (the low byte, which a word read starts with) takes the register
       * and advances the select */
      static const int8_t idx[11] = {0, 1, 2, 3, 4, 0xa, 0xe, -1, -2, -3, 0xd};
      int8_t i = (eng_rd_sel < 11) ? idx[eng_rd_sel] : -4;
      eng_rd_val = (i >= 0) ? eng_multi[i] : (i == -1) ? (eng[6] & 0x1fff) : (i == -4) ? 0xff : 0;
      eng_rd_sel = (eng_rd_sel + 1) % 11;
      v = eng_rd_val;
      return true;
    }
    case 0xbee9: v = eng_rd_val >> 8; return true;
    case 0x82e8: case 0x82e9: case 0x86e8: case 0x86e9:
      v = eng[(port >> 10) & 31] >> (8 * (port & 1));
      return true;
    case 0x3c0: v = attr_idx; return true;
    case 0x3c1: v = attr[attr_idx & 0x1f]; return true;
    case 0x3c2: v = 0x00; return true;   /* input status 0 */
    case 0x3c3: v = vse; return true;
    case 0x3c4: v = seq_idx; return true;
    case 0x3c5: v = seq[seq_idx]; return true;
    case 0x3c6: v = dac_mask; return true;
    case 0x3c7: v = dac_state; return true;
    case 0x3c8: v = dac_wr; return true;
    case 0x3c9:
      v = dac[dac_rd][dac_sub];
      if(++dac_sub == 3) {
	dac_sub = 0;
	dac_rd++;
      }
      return true;
    case 0x3ca: v = feature; return true;
    case 0x3cc: v = misc; return true;
    case 0x3ce: v = gc_idx; return true;
    case 0x3cf: v = gc[gc_idx]; return true;
    default:
      return false;
    }
}

bool s3vga_t::io_write8(uint32_t port, uint8_t v) {
  bool mono = !(misc & 1);
  dirty = true;
  switch(port)
    {
    case 0x3b4: case 0x3b5: case 0x3ba:
    case 0x3d4: case 0x3d5: case 0x3da:
      if(mono != (port < 0x3c0)) {
	return true;
      }
      if((port & 0xf) == 0x4) {
	crtc_idx = v;
      }
      else if((port & 0xf) == 0x5) {
	crtc_write(crtc_idx, v);
      }
      else {
	feature = v;
      }
      return true;
    case 0x3b8: case 0x3d8: case 0x3d9:
      return true;   /* MDA / CGA mode and colour select : ignored */
    case 0x42e8: subsys_ctl = (subsys_ctl & 0xff00) | v; return true;
    case 0x42e9: subsys_ctl = (subsys_ctl & 0x00ff) | (v << 8); return true;
    case 0x4ae8: adv_fn = (adv_fn & 0xff00) | v; return true;
    case 0x4ae9: adv_fn = (adv_fn & 0x00ff) | (v << 8); return true;
    case 0x9ae8:
      eng[6] = (eng[6] & 0xff00) | v;
      return true;
    case 0x9ae9:
      eng[6] = (eng[6] & 0x00ff) | (v << 8);
      eng_command();
      return true;
    case 0xe2e8: case 0xe2e9: case 0xe2ea: case 0xe2eb:
      pix_trans8(v);
      return true;
    case 0x3c0:
      if(!attr_ff) {
	attr_idx = v & 0x3f;
      }
      else {
	attr[attr_idx & 0x1f] = v;
      }
      attr_ff = !attr_ff;
      return true;
    case 0x3c2: misc = v; return true;
    case 0x3c3: vse = v; return true;
    case 0x3c4: seq_idx = v; return true;
    case 0x3c5: seq[seq_idx] = v; return true;
    case 0x3c6: dac_mask = v; return true;
    case 0x3c7:
      dac_rd = v;
      dac_sub = 0;
      dac_state = 0x03;
      return true;
    case 0x3c8:
      dac_wr = v;
      dac_sub = 0;
      dac_state = 0x00;
      return true;
    case 0x3c9:
      dac[dac_wr][dac_sub] = v;
      if(++dac_sub == 3) {
	dac_sub = 0;
	dac_wr++;
      }
      return true;
    case 0x3ce: gc_idx = v; return true;
    case 0x3cf: gc[gc_idx] = v; return true;
    default:
      if(claims_io(port) && (port >= 0x82e8) && (port & 2)) {
	uint16_t &r = eng_hi[(port >> 10) & 31];
	r = (port & 1) ? ((r & 0x00ff) | (v << 8)) : ((r & 0xff00) | v);
	return true;
      }
      if(claims_io(port) && (port >= 0x82e8)) {
	uint16_t &r = eng[(port >> 10) & 31];
	r = (port & 1) ? ((r & 0x00ff) | (v << 8)) : ((r & 0xff00) | v);
	if(((port & ~1u) == 0xbee8) && (port & 1)) {
	  eng_multi[r >> 12] = r & 0x0fff;
	  if((r >> 12) == 0xf) {
	    eng_rd_sel = r & 0xf;
	  }
	}
	return true;
      }
      return false;
    }
}

/* CPU bank (64KB units) for the chain-4 / enhanced window while CR31<0> :
 * CR6A<6:0> when non-zero, else CR35<3:0> with CR51<3:2> above it */
uint32_t s3vga_t::bank() const {
  if(!(crtc[0x31] & 0x01)) {
    return 0;
  }
  if(crtc[0x6a] & 0x7f) {
    return crtc[0x6a] & 0x7f;
  }
  return (crtc[0x35] & 0x0f) | ((crtc[0x51] & 0x0c) << 2);
}

/* GR6<3:2> memory map : 0 A0000-BFFFF, 1 A0000-AFFFF, 2 B0000-B7FFF,
 * 3 B8000-BFFFF */
bool s3vga_t::window(uint32_t addr, uint32_t &off) const {
  static const uint32_t base[4] = {0xa0000, 0xa0000, 0xb0000, 0xb8000};
  static const uint32_t len[4] = {0x20000, 0x10000, 0x8000, 0x8000};
  uint32_t m = (gc[6] >> 2) & 3;
  if((addr < base[m]) || (addr >= base[m] + len[m])) {
    return false;
  }
  off = addr - base[m];
  return true;
}

uint8_t s3vga_t::mem_read8(uint32_t addr) {
  uint32_t o;
  if(!window(addr, o)) {
    return 0xff;
  }
  if(crtc[0x31] & 0x08) {
    st_fb_rd++;
  }
  if(seq[4] & 0x08) {
    /* chain 4 : A<1:0> pick the plane */
    o = (o + (bank() << 16)) & (VRAM_SIZE - 1);
    for(int n = 0; n < 4; n++) {
      latch[n] = vram[(o & ~3u) + n];
    }
    return vram[o];
  }
  uint32_t p = (gc[5] & 0x10) ? (o & ~1u) : o;
  for(int n = 0; n < 4; n++) {
    latch[n] = vram[4*p + n];
  }
  if(gc[5] & 0x08) {
    /* read mode 1 : colour compare, GR7 colour don't care */
    uint8_t r = 0xff;
    for(int n = 0; n < 4; n++) {
      if((gc[7] >> n) & 1) {
	r &= ~(latch[n] ^ (((gc[2] >> n) & 1) ? 0xff : 0x00));
      }
    }
    return r;
  }
  uint32_t plane = gc[4] & 3;
  if(gc[5] & 0x10) {
    plane = (plane & 2) | (o & 1);   /* odd/even */
  }
  return latch[plane];
}

void s3vga_t::mem_write8(uint32_t addr, uint8_t v) {
  uint32_t o;
  if(!window(addr, o)) {
    return;
  }
  dirty = true;
  if(crtc[0x31] & 0x08) {
    st_fb_wr++;
  }
  uint8_t pmask = seq[2] & 0xf;
  if(seq[4] & 0x08) {
    o = (o + (bank() << 16)) & (VRAM_SIZE - 1);
    if((pmask >> (o & 3)) & 1) {
      vram[o] = v;
    }
    return;
  }
  uint32_t p = o;
  if(!(seq[4] & 0x04)) {
    /* odd/even : A0 picks planes 0/2 or 1/3 */
    pmask &= (o & 1) ? 0xa : 0x5;
    p = o & ~1u;
  }
  uint8_t rot = gc[3] & 7;
  uint8_t d = static_cast<uint8_t>((v >> rot) | (v << ((8 - rot) & 7)));
  uint8_t fn = (gc[3] >> 3) & 3;
  uint8_t bm = gc[8];
  uint8_t mode = gc[5] & 3;
  if(mode == 3) {
    bm &= d;
  }
  for(int n = 0; n < 4; n++) {
    if(!((pmask >> n) & 1)) {
      continue;
    }
    uint8_t x;
    if(mode == 1) {
      vram[4*p + n] = latch[n];
      continue;
    }
    else if(mode == 0) {
      x = ((gc[1] >> n) & 1) ? (((gc[0] >> n) & 1) ? 0xff : 0x00) : d;
    }
    else if(mode == 2) {
      x = ((v >> n) & 1) ? 0xff : 0x00;
    }
    else {
      x = ((gc[0] >> n) & 1) ? 0xff : 0x00;
    }
    switch(fn)
      {
      case 1: x &= latch[n]; break;
      case 2: x |= latch[n]; break;
      case 3: x ^= latch[n]; break;
      default: break;
      }
    vram[4*p + n] = (x & bm) | (latch[n] & ~bm);
  }
}

/* ---- graphics engine ---- */

/* the engine's line pitch : the display's (CR13 with CR51<5:4>, 8 bytes per
 * unit), one byte per pixel */
int s3vga_t::eng_pitch() const {
  return (crtc[0x13] | ((crtc[0x51] & 0x30) << 4)) * 8;
}

/* 12-bit coordinate registers, two's complement */
static int s12(uint16_t v) {
  v &= 0xfff;
  return (v & 0x800) ? (static_cast<int>(v) - 0x1000) : static_cast<int>(v);
}

/* the 16 mixes (FRGD_MIX / BKGD_MIX <3:0>) of source s and destination d */
static uint8_t eng_mix(int fn, uint8_t s, uint8_t d) {
  switch(fn)
    {
    case 0x0: return ~d;
    case 0x1: return 0x00;
    case 0x2: return 0xff;
    case 0x3: return d;
    case 0x4: return ~s;
    case 0x5: return s ^ d;
    case 0x6: return ~(s ^ d);
    case 0x7: return s;
    case 0x8: return ~s | ~d;
    case 0x9: return ~s | d;
    case 0xa: return s | ~d;
    case 0xb: return s | d;
    case 0xc: return s & d;
    case 0xd: return ~s & d;
    case 0xe: return s & ~d;
    default:  return ~s & ~d;
    }
}

/* one destination pixel : fg picks FRGD_MIX or BKGD_MIX, whose <6:5> pick
 * the source (background colour, foreground colour, CPU data cpu, display
 * memory src); the write mask keeps the masked-off bits; outside the
 * scissors nothing is written */
void s3vga_t::eng_put(int x, int y, bool fg, uint8_t cpu, uint8_t src) {
  /* the scissors are unsigned 12-bit limits (reset bottom / right FFF) */
  if((x < static_cast<int>(eng_multi[2] & 0xfff)) || (x > static_cast<int>(eng_multi[4] & 0xfff)) ||
     (y < static_cast<int>(eng_multi[1] & 0xfff)) || (y > static_cast<int>(eng_multi[3] & 0xfff))) {
    return;
  }
  if((eng[6] & 0x11) != 0x11) {
    return;   /* CMD<4> draw, CMD<0> write */
  }
  uint16_t mixr = fg ? eng[14] : eng[13];
  uint8_t s;
  switch((mixr >> 5) & 3)
    {
    case 0: s = eng[8]; break;
    case 1: s = eng[9]; break;
    case 2: s = cpu; break;
    default: s = src; break;
    }
  uint32_t a = static_cast<uint32_t>(y * eng_pitch() + x) & (VRAM_SIZE - 1);
  uint8_t d = vram[a];
  uint8_t wm = eng[10];
  vram[a] = (eng_mix(mixr & 0xf, s, d) & wm) | (d & ~wm);
  st_eng_pix++;
}

void s3vga_t::eng_command() {
  uint16_t cmd = eng[6];
  int type = cmd >> 13;
  uint16_t sel = eng_multi[0xa] & 0xc0;
  int dx = (cmd & 0x20) ? 1 : -1;
  int dy = (cmd & 0x80) ? 1 : -1;
  int w = (eng[5] & 0xfff) + 1;
  int h = (eng_multi[0] & 0xfff) + 1;
  int pitch = eng_pitch();
  dirty = true;
  eng_cmds++;
  xfer.busy = false;
  /* debug ablation : S3VGA_NO_ENGINE drops every command (and its CPU
   * data), so a snapshot shows only what the CPU wrote directly */
  static const bool g_no_engine = getenv("S3VGA_NO_ENGINE") != nullptr;
  if(g_no_engine) {
    return;
  }
  {
    static bool warned = false;
    if((crtc[0x67] & 0xf0) && !warned) {
      warned = true;
      fprintf(stderr, "s3vga: engine at CR67 %02x : only 8 bits per pixel is drawn\n", crtc[0x67]);
    }
  }
  if((type == 1) && !(cmd & 0x100) && (sel != 0x40)) {
    /* line of MAJ_AXIS_PCNT + 1 pixels from CUR_X/CUR_Y.  CMD<3> radial :
     * CMD<7:5> the direction in 45 degree steps counter-clockwise from +X
     * (screen y grows down).  else Bresenham : CMD<6> Y major, CMD<5> / <7>
     * +X / +Y, error term ERR_TERM, added to it DESTY_AXSTP (axial step)
     * while it is negative, DESTX_DIASTP (diagonal step) and a minor-axis
     * move once it is not; all 14-bit signed.  CMD<2> leaves the last
     * pixel off.  CUR_X/CUR_Y end one step past the line */
    int x = s12(eng[1]), y = s12(eng[0]);
    int n = (eng[5] & 0xfff) + 1;
    int sx, sy;
    bool radial = (cmd & 0x08) != 0;
    if(radial) {
      static const int rdx[8] = {1, 1, 0, -1, -1, -1, 0, 1};
      static const int rdy[8] = {0, -1, -1, -1, 0, 1, 1, 1};
      sx = rdx[(cmd >> 5) & 7];
      sy = rdy[(cmd >> 5) & 7];
    }
    else {
      sx = dx;
      sy = dy;
    }
    auto s14 = [](uint16_t v) {
      v &= 0x3fff;
      return (v & 0x2000) ? (static_cast<int>(v) - 0x4000) : static_cast<int>(v);
    };
    int err = s14(eng[4]);
    int axial = s14(eng[2]);
    int diag = s14(eng[3]);
    bool ymaj = (cmd & 0x40) != 0;
    for(int i = 0; i < n; i++) {
      if(!((cmd & 0x04) && (i == n - 1))) {
	uint8_t d = vram[static_cast<uint32_t>(y * pitch + x) & (VRAM_SIZE - 1)];
	eng_put(x, y, (sel == 0xc0) ? ((d & eng[11]) != 0) : true, 0, d);
      }
      if(radial) {
	x += sx;
	y += sy;
      }
      else if(err >= 0) {
	x += sx;
	y += sy;
	err += diag;
      }
      else {
	if(ymaj) {
	  y += sy;
	}
	else {
	  x += sx;
	}
	err += axial;
      }
    }
    eng[1] = x & 0xfff;
    eng[0] = y & 0xfff;
    eng[4] = err & 0x3fff;
    return;
  }
  if((type == 0) || (type == 1) || (sel == 0x40) || ((type != 2) && (cmd & 0x100))) {
    static uint32_t seen[8];
    if(!(seen[type] & (1u << (sel >> 6)))) {
      seen[type] |= 1u << (sel >> 6);
      fprintf(stderr, "s3vga: engine command %04x pixcntl %04x fmix %04x bmix %04x not drawn (first of its kind)\n",
	      cmd, eng_multi[0xa], eng[14], eng[13]);
    }
    return;
  }
  int x0 = s12(eng[1]);
  int y0 = s12(eng[0]);
  if(type == 2) {
    if(cmd & 0x100) {
      /* rectangle from CPU data, drawn as PIX_TRANS fills it */
      xfer.busy = true;
      xfer.x0 = x0;
      xfer.x = x0;
      xfer.y = y0;
      xfer.w = w;
      xfer.h = h;
      xfer.col = 0;
      xfer.unit = 1 << std::min((cmd >> 9) & 3, 2);
      xfer.nbuf = 0;
      return;
    }
    /* solid fill (a colour register overpainted, the whole write mask) :
     * every pixel inside the scissors gets the same byte, so a row is a
     * memset.  same result as the per-pixel loop below, but NT's S3
     * miniport clears all of video memory with a 4096 x 4096 fill, and on
     * the FPGA the ARM runs this model while the guest's clock keeps going :
     * per pixel it took 0.9 s, the miniport timed out waiting for the
     * engine and reset the display through the BIOS (2026-12-04) */
    uint16_t fmix = eng[14];
    if((sel != 0xc0) && ((fmix & 0xf) == 0x7) && (((fmix >> 5) & 3) <= 1) &&
       ((eng[10] & 0xff) == 0xff) && ((cmd & 0x11) == 0x11)) {
      uint8_t c = ((fmix >> 5) & 3) ? static_cast<uint8_t>(eng[9]) : static_cast<uint8_t>(eng[8]);
      int left = eng_multi[2] & 0xfff, right = eng_multi[4] & 0xfff;
      int top = eng_multi[1] & 0xfff, bottom = eng_multi[3] & 0xfff;
      int xa = std::max(std::min(x0, x0 + (w - 1) * dx), left);
      int xb = std::min(std::max(x0, x0 + (w - 1) * dx), right);
      for(int j = 0, y = y0; j < h; j++, y += dy) {
	if((y < top) || (y > bottom) || (xa > xb)) {
	  continue;
	}
	uint32_t a = static_cast<uint32_t>(y * pitch + xa) & (VRAM_SIZE - 1);
	uint32_t n = static_cast<uint32_t>(xb - xa + 1);
	while(n != 0) {
	  uint32_t k = std::min(n, VRAM_SIZE - a);
	  memset(vram + a, c, k);
	  a = 0;
	  n -= k;
	}
	st_eng_pix += static_cast<uint64_t>(xb - xa + 1);
      }
      eng[0] = (y0 + h * dy) & 0xfff;
      return;
    }
    for(int j = 0, y = y0; j < h; j++, y += dy) {
      for(int i = 0, x = x0; i < w; i++, x += dx) {
	uint8_t d = vram[static_cast<uint32_t>(y * pitch + x) & (VRAM_SIZE - 1)];
	eng_put(x, y, (sel == 0xc0) ? ((d & eng[11]) != 0) : true, 0, d);
      }
    }
    eng[0] = (y0 + h * dy) & 0xfff;
    return;
  }
  if((type == 6) || (type == 7)) {
    /* BitBLT from CUR_X/CUR_Y, or an 8x8 pattern there, to DESTX/DESTY */
    int tx = s12(eng[3]);
    int ty = s12(eng[2]);
    for(int j = 0; j < h; j++) {
      int sy = (type == 7) ? (y0 + (j & 7)) : (y0 + j * dy);
      int y = ty + j * dy;
      for(int i = 0; i < w; i++) {
	int sx = (type == 7) ? (x0 + (i & 7)) : (x0 + i * dx);
	uint8_t src = vram[static_cast<uint32_t>(sy * pitch + sx) & (VRAM_SIZE - 1)];
	eng_put(tx + i * dx, y, (sel == 0xc0) ? ((src & eng[11]) != 0) : true, 0, src);
      }
    }
    eng[0] = (y0 + h * dy) & 0xfff;
    eng[2] = (ty + h * dy) & 0xfff;
    return;
  }
  static bool warned[8];
  if(!warned[type]) {
    warned[type] = true;
    fprintf(stderr, "s3vga: engine command type %d (%04x) not drawn\n", type, cmd);
  }
}

void s3vga_t::pix_trans8(uint8_t v) {
  st_pix_trans++;
  if(!xfer.busy) {
    return;
  }
  xfer.buf[xfer.nbuf++] = v;
  if(xfer.nbuf == xfer.unit) {
    xfer_unit();
    xfer.nbuf = 0;
  }
}

/* one bus-width unit of CPU data.  CMD<12> (byte swap) set takes the bytes
 * in address order, clear the most significant first; across-plane
 * (CMD<1>) data is a 1-bit mask, MSB first (LSB first with CMD<3>),
 * through-plane one byte per pixel.  a row ends the unit : the rest of it
 * is padding */
void s3vga_t::xfer_unit() {
  uint16_t cmd = eng[6];
  uint8_t b[4];
  for(int i = 0; i < xfer.unit; i++) {
    b[i] = (cmd & 0x1000) ? xfer.buf[i] : xfer.buf[xfer.unit - 1 - i];
  }
  bool mono = (cmd & 0x02) != 0;
  int n = mono ? (8 * xfer.unit) : xfer.unit;
  int dx = (cmd & 0x20) ? 1 : -1;
  int dy = (cmd & 0x80) ? 1 : -1;
  bool masked = (eng_multi[0xa] & 0xc0) == 0x80;
  for(int k = 0; k < n; k++) {
    bool fg = true;
    uint8_t cpu = 0;
    if(mono) {
      int bit = (cmd & 0x08) ? (k & 7) : (7 - (k & 7));
      fg = masked ? (((b[k >> 3] >> bit) & 1) != 0) : true;
    }
    else {
      cpu = b[k];
    }
    uint8_t d = vram[static_cast<uint32_t>(xfer.y * eng_pitch() + xfer.x) & (VRAM_SIZE - 1)];
    eng_put(xfer.x, xfer.y, fg, cpu, d);
    xfer.x += dx;
    if(++xfer.col == xfer.w) {
      xfer.col = 0;
      xfer.x = xfer.x0;
      xfer.y += dy;
      if(--xfer.h == 0) {
	xfer.busy = false;
	eng[0] = xfer.y & 0xfff;
      }
      return;
    }
  }
}

void s3vga_t::snapshot(const std::string &base) {
  dirty = false;
  {
    /* the mode-defining registers, logged when they change */
    static uint64_t last = ~0UL;
    uint64_t m = static_cast<uint64_t>(crtc[0x31]) | (static_cast<uint64_t>(crtc[0x51]) << 8) |
      (static_cast<uint64_t>(crtc[0x53]) << 16) | (static_cast<uint64_t>(crtc[0x58]) << 24) |
      (static_cast<uint64_t>(crtc[0x67]) << 32) | (static_cast<uint64_t>(gc[6]) << 40) |
      (static_cast<uint64_t>(seq[4]) << 48) | (static_cast<uint64_t>(adv_fn & 0xff) << 56);
    static uint32_t nsnap = 0;
    if((crtc[0x31] & 0x08) && ((++nsnap % 50) == 0)) {
      fprintf(stderr, "s3vga: stats engine pixels %lu, PIX_TRANS bytes %lu, direct fb bytes read %lu written %lu\n",
	      static_cast<unsigned long>(st_eng_pix), static_cast<unsigned long>(st_pix_trans),
	      static_cast<unsigned long>(st_fb_rd), static_cast<unsigned long>(st_fb_wr));
    }
    if(m != last) {
      last = m;
      fprintf(stderr, "s3vga: mode CR31 %02x CR51 %02x CR53 %02x CR58 %02x CR67 %02x GR6 %02x SR4 %02x 4AE8 %04x CR01 %02x CR12 %02x CR13 %02x (%lu engine commands so far)\n",
	      crtc[0x31], crtc[0x51], crtc[0x53], crtc[0x58], crtc[0x67], gc[6], seq[4], adv_fn, crtc[1], crtc[0x12], crtc[0x13],
	      static_cast<unsigned long>(eng_cmds));
    }
  }
  uint32_t vde = crtc[0x12] | ((crtc[7] & 0x02) << 7) | ((crtc[7] & 0x40) << 3);
  vde += 1;
  uint32_t cols = crtc[1] + 1;
  uint32_t start = (crtc[0x0c] << 8) | crtc[0x0d];
  if(!(gc[6] & 1)) {
    /* alphanumeric : word mode, character c at plane address 2c (plane 0
     * the code, plane 1 the attribute) */
    uint32_t ch = (crtc[9] & 0x1f) + 1;
    uint32_t rows = vde / ch;
    uint32_t stride = crtc[0x13] * 2;
    if((rows > 100) || (cols > 200)) {
      return;
    }
    std::string fn = base + ".txt";
    FILE *fp = fopen(fn.c_str(), "w");
    if(fp == nullptr) {
      return;
    }
    for(uint32_t r = 0; r < rows; r++) {
      for(uint32_t c = 0; c < cols; c++) {
	uint32_t p = (2 * (start + r * stride + c)) & (VRAM_SIZE / 4 - 1);
	uint8_t code = vram[4*p];
	fputc(((code >= 0x20) && (code < 0x7f)) ? code : ' ', fp);
      }
      fputc('\n', fp);
    }
    fclose(fp);
    return;
  }
  if(crtc[0x31] & 0x08) {
    /* S3 enhanced mapping (CR31<3>), 8 bits per pixel : the display start
     * extends with CR31<5:4> and CR51<1:0>, the line offset (units of 8
     * bytes) with CR51<5:4> */
    uint32_t st = (start | ((crtc[0x31] & 0x30) << 12) | ((crtc[0x51] & 0x03) << 18)) * 4;
    uint32_t pitch = (crtc[0x13] | ((crtc[0x51] & 0x30) << 4)) * 8;
    uint32_t w = cols * 8;
    uint32_t h = vde;
    if((w > 2048) || (h > 2048) || (pitch == 0)) {
      return;
    }
    std::string fn = base + ".ppm";
    FILE *fp = fopen(fn.c_str(), "wb");
    if(fp == nullptr) {
      return;
    }
    fprintf(fp, "P6\n%u %u\n255\n", w, h);
    for(uint32_t y = 0; y < h; y++) {
      for(uint32_t x = 0; x < w; x++) {
	uint8_t idx = vram[(st + y * pitch + x) & (VRAM_SIZE - 1)] & dac_mask;
	for(int k = 0; k < 3; k++) {
	  fputc(static_cast<uint8_t>(dac[idx][k] << 2), fp);
	}
      }
    }
    fclose(fp);
    return;
  }
  bool c256 = (gc[5] & 0x40) != 0;
  uint32_t w = cols * (c256 ? 4 : 8);
  uint32_t h = vde;
  if(crtc[9] & 0x80) {
    h /= 2;   /* double scan */
  }
  if(c256 && ((crtc[9] & 0x1f) == 1)) {
    h /= 2;   /* mode 13h : each line scanned twice */
  }
  if((w > 2048) || (h > 2048)) {
    return;
  }
  std::string fn = base + ".ppm";
  FILE *fp = fopen(fn.c_str(), "wb");
  if(fp == nullptr) {
    return;
  }
  fprintf(fp, "P6\n%u %u\n255\n", w, h);
  for(uint32_t y = 0; y < h; y++) {
    for(uint32_t x = 0; x < w; x++) {
      uint8_t idx;
      if(c256) {
	idx = vram[(start * 4 + y * crtc[0x13] * 8 + x) & (VRAM_SIZE - 1)];
      }
      else {
	uint32_t p = (start + y * crtc[0x13] * 2 + x / 8) & (VRAM_SIZE / 4 - 1);
	uint8_t c = 0;
	for(int n = 0; n < 4; n++) {
	  c |= ((vram[4*p + n] >> (7 - (x & 7))) & 1) << n;
	}
	idx = attr[c & 0xf];
      }
      idx &= dac_mask;
      for(int k = 0; k < 3; k++) {
	fputc(static_cast<uint8_t>(dac[idx][k] << 2), fp);
      }
    }
  }
  fclose(fp);
}
