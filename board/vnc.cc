/* vnc : see vnc.hh.  Written from RFC 6143 (The Remote Framebuffer Protocol). */
#include "vnc.hh"
#include "axfb.hh"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>

/* VNC_DEBUG=1 : log what the client asks for and what is sent back */
static const bool g_vnc_dbg = getenv("VNC_DEBUG") != nullptr;
static uint64_t g_vnc_nreq = 0, g_vnc_nkey = 0, g_vnc_nptr = 0, g_vnc_nframe = 0;

static uint16_t be16(const uint8_t *p) {
  return (p[0] << 8) | p[1];
}

static uint32_t be32(const uint8_t *p) {
  return (static_cast<uint32_t>(p[0]) << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}


/* ---- DES (FIPS 46-3), encryption only : VNC Authentication ---- */
static const uint8_t DES_IP[64] = {
  58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
  62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
  57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
  61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7};
static const uint8_t DES_FP[64] = {
  40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
  38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
  36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
  34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25};
static const uint8_t DES_E[48] = {
  32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
  16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1};
static const uint8_t DES_P[32] = {
  16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
  2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25};
static const uint8_t DES_PC1[56] = {
  57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
  10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
  63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
  14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4};
static const uint8_t DES_PC2[48] = {
  14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
  41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32};
static const uint8_t DES_SHIFT[16] = {1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1};
static const uint8_t DES_S[8][64] = {
  {14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
   4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13},
  {15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
   0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9},
  {10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
   13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12},
  {7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
   10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14},
  {2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
   4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3},
  {12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
   9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13},
  {4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
   1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12},
  {13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
   7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11}};

/* bit i of the output = bit tbl[i] of the input, numbered from 1 at the MSB */
static uint64_t des_perm(uint64_t in, const uint8_t *tbl, int n, int inbits) {
  uint64_t out = 0;
  for(int i = 0; i < n; i++) {
    out = (out << 1) | ((in >> (inbits - tbl[i])) & 1);
  }
  return out;
}

static uint64_t des_encrypt(uint64_t key, uint64_t block) {
  uint64_t cd = des_perm(key, DES_PC1, 56, 64);
  uint32_t c = cd >> 28, d = cd & 0xfffffff;
  uint64_t lr = des_perm(block, DES_IP, 64, 64);
  uint32_t l = lr >> 32, r = static_cast<uint32_t>(lr);
  for(int round = 0; round < 16; round++) {
    for(int k = 0; k < DES_SHIFT[round]; k++) {
      c = ((c << 1) | (c >> 27)) & 0xfffffff;
      d = ((d << 1) | (d >> 27)) & 0xfffffff;
    }
    uint64_t sub = des_perm((static_cast<uint64_t>(c) << 28) | d, DES_PC2, 48, 56);
    uint64_t x = des_perm(r, DES_E, 48, 32) ^ sub;
    uint32_t sout = 0;
    for(int j = 0; j < 8; j++) {
      uint32_t six = (x >> (42 - 6 * j)) & 0x3f;
      uint32_t row = ((six >> 4) & 2) | (six & 1);
      sout = (sout << 4) | DES_S[j][row * 16 + ((six >> 1) & 0xf)];
    }
    uint32_t f = static_cast<uint32_t>(des_perm(sout, DES_P, 32, 32));
    uint32_t t = l ^ f;
    l = r;
    r = t;
  }
  return des_perm((static_cast<uint64_t>(r) << 32) | l, DES_FP, 64, 64);
}

/* VNC Authentication (RFC 6143 7.2.2) : the response is the 16-byte challenge
 * DES-ECB encrypted with the password (8 bytes, zero padded) as the key, each
 * key byte bit-reversed (the original VNC's quirk) */
static void vnc_des(const std::string &pw, const uint8_t *chal, uint8_t *resp) {
  uint64_t key = 0;
  for(int i = 0; i < 8; i++) {
    uint8_t b = (i < static_cast<int>(pw.size())) ? static_cast<uint8_t>(pw[i]) : 0;
    uint8_t rb = 0;
    for(int k = 0; k < 8; k++) {
      rb |= ((b >> k) & 1) << (7 - k);
    }
    key = (key << 8) | rb;
  }
  for(int h = 0; h < 2; h++) {
    uint64_t blk = 0;
    for(int i = 0; i < 8; i++) {
      blk = (blk << 8) | chal[8 * h + i];
    }
    uint64_t e = des_encrypt(key, blk);
    for(int i = 0; i < 8; i++) {
      resp[8 * h + i] = e >> (56 - 8 * i);
    }
  }
}

/* the FIPS 46 worked example, checked once */
static bool vnc_des_selftest() {
  return des_encrypt(0x133457799bbcdff1ULL, 0x0123456789abcdefULL) == 0x85e813540f0ab405ULL;
}

void vnc_t::send_challenge() {
  FILE *f = fopen("/dev/urandom", "rb");
  if((f == nullptr) || (fread(challenge, 1, 16, f) != 16)) {
    for(int i = 0; i < 16; i++) {
      challenge[i] = static_cast<uint8_t>(rand());
    }
  }
  if(f != nullptr) {
    fclose(f);
  }
  out.insert(out.end(), challenge, challenge + 16);
}

bool vnc_t::auth_ok(const uint8_t *resp) const {
  uint8_t want[16];
  vnc_des(password, challenge, want);
  return memcmp(want, resp, 16) == 0;
}

bool vnc_t::listen_on(int port) {
  if(!vnc_des_selftest()) {
    fprintf(stderr, "vnc: DES self test failed\n");
    return false;
  }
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
  fprintf(stderr, "vnc: listening on TCP port %d (display :%d), %s\n", port, port - 5900,
	  password.empty() ? "no password" : "VNC password");
  return true;
}

void vnc_t::drop(const char *why) {
  if(fd >= 0) {
    close(fd);
    fprintf(stderr, "vnc: client gone (%s)\n", why);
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
      drop("send failed");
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
      fprintf(stderr, "vnc: client speaks %.11s\n", reinterpret_cast<const char *>(p));
      if(minor >= 7) {
	put8(1);    /* one security type : VNC Authentication, or None */
	put8(password.empty() ? 1 : 2);
	state = 1;
      }
      else if(password.empty()) {
	put32(1);   /* 3.3 : the server picks None */
	state = 2;
      }
      else {
	put32(2);   /* 3.3 : the server picks VNC Authentication */
	send_challenge();
	state = 4;
      }
      return 12;
    case 1:   /* the client's security type */
      if(n < 1) {
	return 0;
      }
      if(!password.empty()) {
	if(p[0] != 2) {
	  fprintf(stderr, "vnc: client chose security type %u, not 2\n", p[0]);
	  drop("wrong security type");
	  return 0;
	}
	send_challenge();
	state = 4;
	return 1;
      }
      if(minor >= 8) {
	put32(0);   /* SecurityResult OK */
      }
      state = 2;
      return 1;
    case 4:   /* the client's 16-byte response to the challenge */
      if(n < 16) {
	return 0;
      }
      if(!auth_ok(p)) {
	fprintf(stderr, "vnc: wrong password\n");
	put32(1);   /* SecurityResult failed */
	if(minor >= 8) {
	  static const char why[] = "authentication failed";
	  put32(sizeof(why) - 1);
	  out.insert(out.end(), why, why + sizeof(why) - 1);
	}
	flush();
	drop("wrong password");
	return 0;
      }
      put32(0);
      state = 2;
      return 16;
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
	drop("bad pixel format");
	return 0;
      }
      shadow_valid = false;
      if(g_vnc_dbg) {
	fprintf(stderr, "vnc: SetPixelFormat bpp %u depth %u be %u true %u max %u/%u/%u shift %u/%u/%u\n",
		p[4], p[5], p[6], p[7], rmax, gmax, bmax, rshift, gshift, bshift);
      }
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
      if(g_vnc_dbg) {
	fprintf(stderr, "vnc: SetEncodings %zu :", cnt);
	for(size_t i = 0; i < cnt; i++) {
	  fprintf(stderr, " %d", static_cast<int32_t>(be32(p + 4 + 4 * i)));
	}
	fprintf(stderr, "\n");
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
      if(g_vnc_dbg && ((++g_vnc_nreq <= 5) || ((g_vnc_nreq % 200) == 0))) {
	fprintf(stderr, "vnc: UpdateRequest #%lu inc %u %ux%u+%u+%u (keys %lu ptrs %lu frames %lu)\n",
		g_vnc_nreq, p[1], be16(p + 6), be16(p + 8), be16(p + 2), be16(p + 4),
		g_vnc_nkey, g_vnc_nptr, g_vnc_nframe);
      }
      return 10;
    case 4:   /* KeyEvent */
      if(n < 8) {
	return 0;
      }
      ev.push_back({true, p[1] != 0, be32(p + 4), 0, 0, 0});
      if(g_vnc_dbg && ((++g_vnc_nkey <= 20) || ((g_vnc_nkey % 100) == 0))) {
	fprintf(stderr, "vnc: Key %s %#x\n", p[1] ? "down" : "up", be32(p + 4));
      }
      return 8;
    case 5:   /* PointerEvent */
      if(n < 6) {
	return 0;
      }
      ev.push_back({false, false, 0, be16(p + 2), be16(p + 4), p[1]});
      if(g_vnc_dbg && ((++g_vnc_nptr <= 10) || ((g_vnc_nptr % 200) == 0))) {
	fprintf(stderr, "vnc: Pointer #%lu %u,%u mask %#x\n", g_vnc_nptr, be16(p + 2), be16(p + 4), p[1]);
      }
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
      drop("unknown message");
      return 0;
    }
}

void vnc_t::poll(const axfb_t &fb, std::vector<vnc_event_t> &ev) {
  /* a new connection replaces the current client (a viewer that hung or
   * was closed without a FIN would otherwise lock everyone out) */
  int c = accept(listen_fd, nullptr, nullptr);
  if((c >= 0) && (fd >= 0)) {
    fprintf(stderr, "vnc: a new client replaces the old one\n");
    drop("replaced by a new client");
  }
  if(c >= 0) {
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
  if(fd < 0) {
    return;
  }
  uint8_t buf[4096];
  for(;;) {
    ssize_t r = recv(fd, buf, sizeof(buf), MSG_DONTWAIT);
    if(r == 0) {
      drop("closed by the client");
      return;
    }
    if(r < 0) {
      if((errno != EAGAIN) && (errno != EWOULDBLOCK)) {
	drop("recv failed");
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
  if(g_vnc_dbg && ((++g_vnc_nframe <= 10) || ((g_vnc_nframe % 100) == 0))) {
    fprintf(stderr, "vnc: frame #%lu %zu rects%s, %zu bytes queued\n", g_vnc_nframe, rects.size(),
	    resized ? " + DesktopSize" : "", out.size() - out_off);
  }
  shadow.swap(cur);
  shadow_valid = true;
  update_req = false;
  flush();
}
