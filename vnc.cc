/* vnc : see vnc.hh.  Written from RFC 6143 (The Remote Framebuffer Protocol). */
#include "vnc.hh"
#include "axfb.hh"
#include <algorithm>
#include <cstdio>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>

static uint16_t be16(const uint8_t *p) {
  return (p[0] << 8) | p[1];
}

static uint32_t be32(const uint8_t *p) {
  return (static_cast<uint32_t>(p[0]) << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}

bool vnc_t::listen_on(int port) {
  int s = socket(AF_INET, SOCK_STREAM, 0);
  if(s < 0) {
    perror("vnc: socket");
    return false;
  }
  int one = 1;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  struct sockaddr_in a;
  memset(&a, 0, sizeof(a));
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_ANY);
  a.sin_port = htons(static_cast<uint16_t>(port));
  if((bind(s, reinterpret_cast<struct sockaddr *>(&a), sizeof(a)) < 0) || (listen(s, 1) < 0)) {
    perror("vnc: bind/listen");
    close(s);
    return false;
  }
  fcntl(s, F_SETFL, O_NONBLOCK);
  listen_fd = s;
  fprintf(stderr, "vnc: listening on TCP port %d (display :%d)\n", port, port - 5900);
  return true;
}

void vnc_t::drop() {
  if(fd >= 0) {
    close(fd);
    fprintf(stderr, "vnc: client gone\n");
  }
  fd = -1;
  in.clear();
  out.clear();
  out_off = 0;
  update_req = false;
  shadow_valid = false;
}

void vnc_t::flush() {
  while(out_off < out.size()) {
    ssize_t n = send(fd, out.data() + out_off, out.size() - out_off, MSG_DONTWAIT | MSG_NOSIGNAL);
    if(n <= 0) {
      if((n < 0) && ((errno == EAGAIN) || (errno == EWOULDBLOCK))) {
	return;
      }
      drop();
      return;
    }
    out_off += n;
  }
  out.clear();
  out_off = 0;
}

void vnc_t::server_init(const axfb_t &fb) {
  if(fb.scanning()) {
    w = fb.width;
    h = fb.height;
  }
  put16(w);
  put16(h);
  /* our pixel format : 32 bpp, depth 24, little endian, true colour 8:8:8 */
  put8(32); put8(24); put8(0); put8(1);
  put16(255); put16(255); put16(255);
  put8(16); put8(8); put8(0);
  put8(0); put8(0); put8(0);
  static const char name[] = "ES40";
  put32(sizeof(name) - 1);
  out.insert(out.end(), name, name + sizeof(name) - 1);
}

/* one client message (or handshake step) from in : the bytes it took, 0 if
 * more are needed */
size_t vnc_t::parse(const axfb_t &fb, std::vector<vnc_event_t> &ev) {
  const uint8_t *p = in.data();
  size_t n = in.size();
  switch(state)
    {
    case 0:   /* "RFB 003.00x\n" */
      if(n < 12) {
	return 0;
      }
      minor = (p[10] - '0');
      if(minor >= 7) {
	put8(1);    /* one security type : None */
	put8(1);
	state = 1;
      }
      else {
	put32(1);   /* 3.3 : the server picks None */
	state = 2;
      }
      return 12;
    case 1:   /* the client's security type */
      if(n < 1) {
	return 0;
      }
      if(minor >= 8) {
	put32(0);   /* SecurityResult OK */
      }
      state = 2;
      return 1;
    case 2:   /* ClientInit (shared flag) */
      if(n < 1) {
	return 0;
      }
      server_init(fb);
      state = 3;
      return 1;
    default:
      break;
    }
  if(n < 1) {
    return 0;
  }
  switch(p[0])
    {
    case 0:   /* SetPixelFormat */
      if(n < 20) {
	return 0;
      }
      bpp = p[4];
      big_endian = p[6] != 0;
      rmax = be16(p + 8);
      gmax = be16(p + 10);
      bmax = be16(p + 12);
      rshift = p[14];
      gshift = p[15];
      bshift = p[16];
      if((bpp != 8) && (bpp != 16) && (bpp != 32)) {
	fprintf(stderr, "vnc: client wants %u bpp, dropping it\n", bpp);
	drop();
	return 0;
      }
      shadow_valid = false;
      return 20;
    case 2: { /* SetEncodings */
      if(n < 4) {
	return 0;
      }
      size_t cnt = be16(p + 2);
      if(n < 4 + 4 * cnt) {
	return 0;
      }
      for(size_t i = 0; i < cnt; i++) {
	if(static_cast<int32_t>(be32(p + 4 + 4 * i)) == -223) {
	  desktop_size = true;
	}
      }
      return 4 + 4 * cnt;
    }
    case 3:   /* FramebufferUpdateRequest : we always answer with whatever changed */
      if(n < 10) {
	return 0;
      }
      if(p[1] == 0) {
	shadow_valid = false;   /* not incremental : all of it */
      }
      update_req = true;
      return 10;
    case 4:   /* KeyEvent */
      if(n < 8) {
	return 0;
      }
      ev.push_back({true, p[1] != 0, be32(p + 4), 0, 0, 0});
      return 8;
    case 5:   /* PointerEvent */
      if(n < 6) {
	return 0;
      }
      ev.push_back({false, false, 0, be16(p + 2), be16(p + 4), p[1]});
      return 6;
    case 6: { /* ClientCutText : ignored */
      if(n < 8) {
	return 0;
      }
      size_t len = be32(p + 4);
      if(n < 8 + len) {
	return 0;
      }
      return 8 + len;
    }
    default:
      fprintf(stderr, "vnc: unknown client message %u, dropping it\n", p[0]);
      drop();
      return 0;
    }
}

void vnc_t::poll(const axfb_t &fb, std::vector<vnc_event_t> &ev) {
  if(fd < 0) {
    int c = accept(listen_fd, nullptr, nullptr);
    if(c < 0) {
      return;
    }
    fcntl(c, F_SETFL, O_NONBLOCK);
    int one = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    fd = c;
    state = 0;
    desktop_size = false;
    bpp = 32;
    big_endian = false;
    rmax = gmax = bmax = 255;
    rshift = 16;
    gshift = 8;
    bshift = 0;
    static const char ver[] = "RFB 003.008\n";
    out.insert(out.end(), ver, ver + 12);
    fprintf(stderr, "vnc: client connected\n");
  }
  uint8_t buf[4096];
  for(;;) {
    ssize_t r = recv(fd, buf, sizeof(buf), MSG_DONTWAIT);
    if(r == 0) {
      drop();
      return;
    }
    if(r < 0) {
      if((errno != EAGAIN) && (errno != EWOULDBLOCK)) {
	drop();
	return;
      }
      break;
    }
    in.insert(in.end(), buf, buf + r);
  }
  for(;;) {
    size_t c = parse(fb, ev);
    if((c == 0) || (fd < 0)) {
      break;
    }
    in.erase(in.begin(), in.begin() + c);
  }
  if(fd >= 0) {
    flush();
  }
}

void vnc_t::put_pixel(uint32_t rgb) {
  uint32_t r = (rgb >> 16) & 0xff, g = (rgb >> 8) & 0xff, b = rgb & 0xff;
  uint32_t v = (((r * rmax + 127) / 255) << rshift) | (((g * gmax + 127) / 255) << gshift) |
    (((b * bmax + 127) / 255) << bshift);
  int nb = bpp / 8;
  for(int i = 0; i < nb; i++) {
    int sh = big_endian ? (8 * (nb - 1 - i)) : (8 * i);
    out.push_back(v >> sh);
  }
}

void vnc_t::frame(const axfb_t &fb) {
  if((fd < 0) || (state != 3) || !update_req || (out_off < out.size())) {
    return;
  }
  bool resized = false;
  if(fb.scanning() && ((fb.width != w) || (fb.height != h)) && desktop_size) {
    w = fb.width;
    h = fb.height;
    resized = true;
    shadow_valid = false;
  }
  /* the picture at the client's size (cropped or padded black if it can't resize) */
  std::vector<uint32_t> cur(static_cast<size_t>(w) * h, 0);
  if(fb.scanning()) {
    std::vector<uint32_t> line(fb.width);
    uint32_t cw = std::min(w, fb.width), ch = std::min(h, fb.height);
    for(uint32_t y = 0; y < ch; y++) {
      fb.rgb_line(y, line.data());
      memcpy(&cur[static_cast<size_t>(y) * w], line.data(), cw * sizeof(uint32_t));
    }
  }
  /* the changed 64x16 tiles, runs on a tile row merged into one rectangle */
  static const uint32_t TW = 64, TH = 16;
  struct rect_t { uint16_t x, y, w, h; };
  std::vector<rect_t> rects;
  bool full = !shadow_valid || (shadow.size() != cur.size());
  for(uint32_t ty = 0; ty < h; ty += TH) {
    uint32_t th = std::min(TH, h - ty);
    int run = -1;
    uint32_t ntiles = (w + TW - 1) / TW;
    for(uint32_t i = 0; i <= ntiles; i++) {
      uint32_t tx = std::min(i * TW, w);   /* i == ntiles : past the end, closes a run */
      bool d = false;
      if(tx < w) {
	uint32_t tw = std::min(TW, w - tx);
	d = full;
	for(uint32_t y = ty; !d && (y < ty + th); y++) {
	  size_t o = static_cast<size_t>(y) * w + tx;
	  d = memcmp(&cur[o], &shadow[o], tw * sizeof(uint32_t)) != 0;
	}
      }
      if(d && (run < 0)) {
	run = tx;
      }
      else if(!d && (run >= 0)) {
	rects.push_back({static_cast<uint16_t>(run), static_cast<uint16_t>(ty),
			 static_cast<uint16_t>(tx - run), static_cast<uint16_t>(th)});
	run = -1;
      }
    }
  }
  if(rects.empty() && !resized) {
    return;   /* nothing new : the request stays pending */
  }
  put8(0);
  put8(0);
  put16(rects.size() + (resized ? 1 : 0));
  if(resized) {
    put16(0); put16(0); put16(w); put16(h);
    put32(static_cast<uint32_t>(-223));
  }
  for(const rect_t &r : rects) {
    put16(r.x); put16(r.y); put16(r.w); put16(r.h);
    put32(0);   /* raw */
    for(uint32_t y = r.y; y < static_cast<uint32_t>(r.y + r.h); y++) {
      const uint32_t *p = &cur[static_cast<size_t>(y) * w + r.x];
      for(uint32_t x = 0; x < r.w; x++) {
	put_pixel(p[x]);
      }
    }
  }
  shadow.swap(cur);
  shadow_valid = true;
  update_req = false;
  flush();
}
