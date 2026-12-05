#ifndef __VNC_HH__
#define __VNC_HH__

#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>

struct axfb_t;

/* vnc : a minimal RFB 3.3/3.7/3.8 server (RFC 6143) for the board's screen and
 * input -- one client (a new connection replaces it), no authentication or
 * VNC Authentication (type 2, DES challenge-response; macOS Screen Sharing
 * insists on a password) when a password is set, raw encoding (plus the DesktopSize
 * pseudo-encoding when the client offers it).  Everything is non-blocking and
 * driven from poll(), called from the board's tick: it never waits on the
 * network, since on the FPGA any time the ARM spends here is guest-visible. */
struct vnc_event_t {
  bool key;            /* true : a key event, false : a pointer event */
  bool down;
  uint32_t keysym;
  uint16_t x, y;
  uint8_t buttons;     /* RFB mask : <0> left, <1> middle, <2> right */
};

struct vnc_t {
  int listen_fd = -1;
  int fd = -1;
  int state = 0;       /* 0 version, 1 security, 2 client init, 3 normal, 4 auth response */
  std::string password;   /* empty : no authentication.  VNC uses the first 8 characters */
  uint8_t challenge[16];
  int minor = 8;       /* RFB 3.minor, as the client asked */
  std::vector<uint8_t> in, out;
  size_t out_off = 0;
  bool update_req = false;
  bool desktop_size = false;   /* the client takes DesktopSize (-223) */
  /* the client's pixel format */
  uint8_t bpp = 32;
  bool big_endian = false;
  uint16_t rmax = 255, gmax = 255, bmax = 255;
  uint8_t rshift = 16, gshift = 8, bshift = 0;
  /* what the client has : its size, and the picture last sent (0x00RRGGBB) */
  uint32_t w = 640, h = 480;
  std::vector<uint32_t> shadow;
  bool shadow_valid = false;

  bool listen_on(int port);
  bool active() const { return listen_fd >= 0; }
  /* accept, read, write : the input that arrived goes to ev */
  void poll(const axfb_t &fb, std::vector<vnc_event_t> &ev);
  /* answer a pending update request from fb (nothing if the client is still
   * draining the last one) */
  void frame(const axfb_t &fb);

private:
  void drop(const char *why);
  void flush();
  void put8(uint8_t v) { out.push_back(v); }
  void put16(uint16_t v) { out.push_back(v >> 8); out.push_back(v); }
  void put32(uint32_t v) { put16(v >> 16); put16(v); }
  void put_pixel(uint32_t rgb);
  void server_init(const axfb_t &fb);
  void send_challenge();
  bool auth_ok(const uint8_t *resp) const;
  size_t parse(const axfb_t &fb, std::vector<vnc_event_t> &ev);
};

#endif
