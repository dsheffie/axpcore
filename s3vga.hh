#ifndef __S3VGA_HH__
#define __S3VGA_HH__

#include <cstdint>
#include <string>

/* S3 Trio64 (86C764) as a VGA, written from the IBM VGA Technical Reference
 * (the register set, memory map, read / write modes and latches) and the S3
 * Trio64 data book for what makes it a Trio64 : the PCI identity, the chip
 * ID registers (CR2D/CR2E/CR2F, CR30), the bootstrap CR36 (4MB EDO) and
 * CR40 reset value, and the linear framebuffer behind BAR0.  enough for the
 * card's own BIOS (86c764x1.bin, run by the ES40 firmware's x86 emulator)
 * to set a text mode, and for NT's VGA.SYS (16-colour planar 640x480).
 * the graphics engine (8514 registers 82E8-BEE8, PIX_TRANS E2E8, or the
 * memory-mapped registers at A8000-AFFFF with PIX_TRANS at A0000-A7FFF
 * while CR53<4>) draws in 8 bits per pixel : lines (Bresenham and
 * radial), rectangle fill, BitBLT,
 * 8x8 pattern fill, CPU data through PIX_TRANS (pixels, or a 1-bit mask
 * picking the foreground / background mix), the 16 mixes, the write mask,
 * the scissors.  it finishes each command at once, so GP_STAT reads idle.
 * the commands are the ones NT 4.0's s3.dll issues (its disassembly :
 * 40B3, 51B1/51B3/53B1/53B3, C011/C031/C091/C0B1/C0B3, E0B1/F0B1,
 * 2017-20FF).  short stroke vectors, colour compare, fixed-pattern mix select
 * and depths other than 8 bits are logged to stderr and not drawn.
 * NOT modelled yet : the register
 * locks (CR38/CR39/SR08 : every extended register is always readable and
 * writable), CR59/CR5A -> BAR0, the vertical
 * retrace interrupt.  an access to anything not modelled returns false so
 * the board stops the run on it.
 *
 * CPU banking : chain-4 / enhanced accesses through the A0000 window are
 * offset by 64KB x the bank (CR6A, else CR35 + CR51<3:2>) while CR31<0>.
 *
 * video memory : 4MB.  planar byte address p of plane n lives at
 * vram[4p + n], so chain-4 (and the linear framebuffer) address vram
 * directly. */
struct s3vga_t {
  static const uint32_t VRAM_SIZE = 4u << 20;
  uint8_t *vram;
  uint8_t rom[0x10000];
  uint32_t rom_len;

  uint8_t misc;          /* 3C2 write, 3CC read */
  uint8_t feature;       /* 3BA/3DA write, 3CA read */
  uint8_t vse;           /* 3C3 video subsystem enable */
  uint8_t seq_idx, seq[256];
  uint8_t crtc_idx, crtc[256];
  uint8_t gc_idx, gc[256];
  uint8_t attr_idx;      /* <5> PAS, <4:0> index */
  uint8_t attr[32];
  bool attr_ff;          /* false = next 3C0 write is the index */
  uint8_t dac_mask, dac_wr, dac_rd, dac_sub, dac_state;
  uint8_t dac[256][3];
  uint8_t latch[4];
  uint16_t subsys_ctl;   /* 42E8 write (subsystem control) */
  uint16_t adv_fn;       /* 4AE8 advanced function control */
  uint16_t eng[32];      /* graphics engine registers 82E8-BEE8, by (port >> 10) & 31 */
  uint16_t eng_hi[32];   /* their upper halves at xxEA (32-bit colours / masks : unused at 8bpp) */
  uint16_t eng_multi[16];/* BEE8 multifunction registers, by <15:12> */
  uint8_t eng_rd_sel;    /* BEE8 index F : which register a BEE8 read returns, advances per read */
  uint16_t eng_rd_val;   /* the word being read through BEE8 / BEE9 */
  /* a command waiting for CPU data (CMD<8>) : the rectangle walk and the
   * bus-width unit being assembled from PIX_TRANS bytes */
  struct {
    bool busy;
    int x0, x, y;        /* start column, position */
    int w, h;            /* pixels per row, rows left */
    int col;             /* pixels done in this row */
    int unit;            /* bus width in bytes */
    uint8_t buf[4];
    int nbuf;
  } xfer;
  uint64_t eng_cmds;     /* commands executed, for the mode log */
  /* who touches video memory, while in S3 enhanced mode (CR31<3>) :
   * pixels the engine wrote, CPU bytes through PIX_TRANS, CPU bytes read /
   * written directly (the A0000 window or the linear framebuffer) */
  uint64_t st_eng_pix, st_pix_trans, st_fb_rd, st_fb_wr;
  bool dirty;            /* video memory or a register written since the last snapshot */

  s3vga_t();
  ~s3vga_t();
  bool load_rom(const char *fn);
  void reset();

  /* legacy VGA I/O (3B0-3DF) and the S3 enhanced ports it answers so far
   * (42E8, 4AE8, the engine 82E8-BEE8); ns = guest time, for the retrace bits */
  bool claims_io(uint32_t port) const;
  bool io_read8(uint32_t port, uint64_t ns, uint8_t &v);
  bool io_write8(uint32_t port, uint8_t v);

  /* legacy memory A0000-BFFFF : addr is the PCI address */
  uint8_t mem_read8(uint32_t addr);
  void mem_write8(uint32_t addr, uint8_t v);

  /* linear framebuffer (BAR0) enabled : CR58<4> */
  bool lfb_enabled() const {
    return (crtc[0x58] & 0x10) != 0;
  }

  /* the screen as text (<base>.txt, alphanumeric modes) or an image
   * (<base>.ppm, 16- and 256-colour graphics modes) */
  void snapshot(const std::string &base);

  /* PIX_TRANS : one byte of CPU data for the command in progress */
  void pix_trans8(uint8_t v);

private:
  bool window(uint32_t addr, uint32_t &off) const;
  int eng_pitch() const;
  uint32_t bank() const;
  void eng_command();
  void eng_put(int x, int y, bool fg, uint8_t cpu, uint8_t src);
  void xfer_unit();
  uint8_t crtc_read(uint8_t idx) const;
  void crtc_write(uint8_t idx, uint8_t v);
};

#endif
