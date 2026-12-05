/* axfb : see axfb.hh */
#include "axfb.hh"
#include <cstdio>
#include <cstring>

axfb_t::axfb_t() {
  vram = new uint8_t[VRAM_SIZE];
  reset();
}

axfb_t::~axfb_t() {
  if(own_vram) {
    delete [] vram;
  }
}

void axfb_t::use_vram(uint8_t *p) {
  if(own_vram) {
    delete [] vram;
  }
  own_vram = false;
  vram = p;
  memset(vram, 0, VRAM_SIZE);
}

void axfb_t::reset() {
  memset(vram, 0, VRAM_SIZE);
  width = 640;
  height = 480;
  bpp = 8;
  stride = 640;
  enable = 0;
  pal_idx = 0;
  for(int i = 0; i < 256; i++) {
    pal[i] = (i << 16) | (i << 8) | i;
  }
  dirty = true;
}

uint32_t axfb_t::reg_read(uint32_t off) {
  switch(off)
    {
    case 0x00: return ID;
    case 0x04: return VRAM_SIZE;
    case 0x08: return width;
    case 0x0c: return height;
    case 0x10: return bpp;
    case 0x14: return stride;
    case 0x18: return enable;
    case 0x1c: return pal_idx;
    case 0x20: return pal[pal_idx & 0xff];
    default:   return 0;
    }
}

void axfb_t::reg_write(uint32_t off, uint32_t v) {
  switch(off)
    {
    case 0x08: width = v; break;
    case 0x0c: height = v; break;
    case 0x10: bpp = v; break;
    case 0x14: stride = v; break;
    case 0x18: enable = v & 1; break;
    case 0x1c: pal_idx = v & 0xff; break;
    case 0x20:
      pal[pal_idx & 0xff] = v & 0xffffff;
      pal_idx = (pal_idx + 1) & 0xff;
      break;
    default:
      return;
    }
  dirty = true;
}

bool axfb_t::scanning() const {
  return enable && (width != 0) && (height != 0) && (width <= 2048) && (height <= 2048) &&
    ((bpp == 8) || (bpp == 16) || (bpp == 32)) &&
    (static_cast<uint64_t>(stride) * height <= VRAM_SIZE);
}

void axfb_t::rgb_line(uint32_t y, uint32_t *out, const uint8_t *src) const {
  const uint8_t *p = ((src != nullptr) ? src : vram) + static_cast<uint64_t>(y) * stride;
  for(uint32_t x = 0; x < width; x++) {
    if(bpp == 8) {
      out[x] = pal[p[x]];
    }
    else if(bpp == 16) {
      uint32_t v = p[2 * x] | (p[2 * x + 1] << 8);
      out[x] = (((v >> 11) & 0x1f) * 255 / 31) << 16 | (((v >> 5) & 0x3f) * 255 / 63) << 8 | ((v & 0x1f) * 255 / 31);
    }
    else {
      out[x] = (p[4 * x] | (p[4 * x + 1] << 8) | (p[4 * x + 2] << 16));
    }
  }
}

/* <base>.ppm : the scanned-out picture (nothing while disabled) */
void axfb_t::snapshot(const std::string &base) {
  dirty = false;
  if(!scanning()) {
    return;
  }
  std::string tmp = base + ".ppm.tmp";
  FILE *f = fopen(tmp.c_str(), "wb");
  if(f == nullptr) {
    return;
  }
  fprintf(f, "P6\n%u %u\n255\n", width, height);
  uint32_t *rgb = new uint32_t[width];
  uint8_t *line = new uint8_t[width * 3];
  for(uint32_t y = 0; y < height; y++) {
    rgb_line(y, rgb);
    for(uint32_t x = 0; x < width; x++) {
      line[3 * x] = rgb[x] >> 16;
      line[3 * x + 1] = rgb[x] >> 8;
      line[3 * x + 2] = rgb[x];
    }
    fwrite(line, 1, width * 3, f);
  }
  delete [] line;
  delete [] rgb;
  fclose(f);
  rename(tmp.c_str(), (base + ".ppm").c_str());
}
