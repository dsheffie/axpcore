#ifndef __AXFB_HH__
#define __AXFB_HH__

#include <cstdint>
#include <string>

/* axfb : a deliberately trivial PCI framebuffer, our own device (no BIOS,
 * no VGA, no engine) for an NT miniport + framebuf.dll.
 *
 *   PCI 4158:4642 ("AX" "FB"), class 038000 (display, other), rev 01
 *   BAR0  8 MB prefetchable memory : the framebuffer, linear, stride bytes/line
 *   BAR1  4 KB memory : registers, 32 bits each
 *     0x00 ID        RO  'AXFB' (0x41584642)
 *     0x04 VRAMSIZE  RO  bytes of BAR0
 *     0x08 WIDTH     RW  pixels
 *     0x0c HEIGHT    RW  lines
 *     0x10 BPP       RW  8, 16 (5:6:5) or 32 (x:8:8:8)
 *     0x14 STRIDE    RW  bytes per line
 *     0x18 ENABLE    RW  <0> scan out
 *     0x1c PALIDX    RW  palette index (8 bpp)
 *     0x20 PALDATA   W   0x00RRGGBB at PALIDX, PALIDX++ ; R : the entry at PALIDX
 * the board model writes the scanned-out picture to <base>.ppm as it changes */
struct axfb_t {
  static const uint32_t VRAM_SIZE = 8u << 20;
  static const uint32_t REG_SIZE = 4096;
  static const uint32_t ID = 0x41584642;

  uint8_t *vram;
  bool own_vram = true;
  uint32_t width, height, bpp, stride, enable, pal_idx;
  uint32_t pal[256];
  bool dirty;

  axfb_t();
  ~axfb_t();
  void reset();
  void use_vram(uint8_t *p);   /* VRAM_SIZE bytes owned elsewhere (es40_arm : the PL's DDR copy) */
  uint32_t reg_read(uint32_t off);
  void reg_write(uint32_t off, uint32_t v);
  bool scanning() const;                    /* enabled, with a mode it can show */
  /* line y as 0x00RRGGBB, width pixels, from src (default vram : another
   * mapping of the same VRAM, e.g. a cacheable one on the ARM) */
  void rgb_line(uint32_t y, uint32_t *out, const uint8_t *src = nullptr) const;
  void snapshot(const std::string &base);
};

#endif
