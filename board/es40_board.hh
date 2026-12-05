#ifndef __ES40_BOARD_HH__
#define __ES40_BOARD_HH__

#include <cstdint>
#include <string>
#include <utility>
#include <vector>
#include "alpha_interp.hh"
#include "sym810.hh"
#include "s3vga.hh"
#include "axfb.hh"
#include "vnc.hh"
#include <deque>

/* AlphaServer ES40 (Clipper) platform behind the 21264 : 21272 Tsunami
 * (Cchip / Dchip / Pchip CSRs, TIGbus), ported from ES40-Emu
 * (System_tsunami.cpp, System_es40.cpp) - the golden reference - and
 * checked against the Tsunami/Typhoon 21272 HRM.  devices are added as
 * the firmware reaches them; an unmodelled address stops the run so the
 * lockstep shows exactly what comes next.  single CPU (cpu 0). */
struct es40_board_t : public board_t, public sym810_host_t {
  alpha_state_t *s;
  uint32_t mem_bits;

  struct {
    uint64_t csc;
    uint64_t misc;
    uint64_t dim[4];
    uint64_t drir;
  } cchip;
  struct {
    uint8_t dsc;
    uint8_t str;
    uint8_t drev;
    uint8_t dsc2;
  } dchip;
  struct {
    uint64_t wsba[4];
    uint64_t wsm[4];
    uint64_t tba[4];
    uint64_t pctl;
    uint64_t plat;
    uint64_t perr;
    uint64_t perrmask;
  } pchip[2];
  struct {
    uint8_t fw_write;
    uint8_t halt_a;
    uint8_t halt_b;
    uint8_t mod_info;
    uint8_t ipcr[5];
  } tig;

  /* lockstep : the CPU's irq_h lines come from the golden trace's EIR
   * events, so the board's own line drives are not applied */
  bool irq_slaved = false;

  /* dual-port RAM shared with the RMC (16KB, one byte per 64-byte
   * stride at 801.1000.0000) : SROM status, DIMM / FRU data, RMC
   * mailbox.  ES40-Emu CDPR, contents included (SRM reads them) */
  uint8_t dpr[16384];

  /* ALi M1543C built-in super I/O (datasheet 4.4.1) : config key
   * <0x51,0x23> to CONFIG PORT 0x370 enters configuration mode, 0xBB
   * leaves it; INDEX 0x370 / DATA 0x371 then reach the chip-level
   * registers and the selected logical device's bank */
  struct {
    int key_pos;          /* config key progress */
    bool config_mode;
    uint8_t index;
    uint8_t chip[0x30];   /* chip-level registers 0x00-0x2f */
    uint8_t ldn[8][256];  /* per logical device, 0x30-0xff */
  } sio;

  /* 16550-compatible UARTs at 0x3f8 (COM1, IRQ4) and 0x2f8 (COM2, IRQ3),
   * idealized like ES40-Emu's : transmit completes at once (THRE stays
   * set, a THRE interrupt re-arms per character), modem inputs CTS+DSR.
   * COM1 transmit goes to stdout. */
  struct uart_t {
    uint8_t rbr, dll, dlm, ier, iir, fcr, lcr, mcr, msr, scr;
    bool thre_pending;
    uint8_t rx[64];
    int rx_rd, rx_wr;
    int irq;
    bool irq_level;
  } uart[2];

  /* time-of-year clock : M1543C built-in MC146818-compatible RTC at
   * 0x70/0x71 (bank 0, 128 bytes) and 0x72/0x73 (bank 1).  standalone it
   * runs on retired instructions at 500 MHz from the fixed boot time
   * 2026-01-01 00:00:00 UTC; in lockstep data reads come from the trace */
  struct {
    uint8_t idx;        /* last port 0x70 write (bit 7 = NMI mask) */
    uint8_t idx2;       /* last port 0x72 write */
    uint8_t ram[256];   /* registers 0x00-0x0d, NVRAM, bank 1 at 0x80 */
    uint64_t pf_count;  /* periodic flags already raised */
    uint64_t sec_count; /* update cycles already done */
    uint64_t base_sec;  /* time of day at icnt 0 (unix seconds) */
  } rtc;

  /* boot flash : AMD Am29F016 (2MB, 64KB sectors; mfr 0x01, device
   * 0xAD), one byte per 64-byte stride at 801.0000.0000; the upper
   * TIGbus lane (address bit 2) is not connected.  JEDEC command set :
   * AA/55 unlock, then 90 autoselect, A0 program, 80/AA/55/10 chip or
   * 30 sector erase, F0/FF reset.  operations complete at once; after an
   * erase the next two reads return status 0x80 (DQ7 = done) */
  enum { FL_READ, FL_STEP1, FL_STEP2, FL_AUTOSEL, FL_PROGRAM, FL_ERASE3, FL_ERASE4, FL_ERASE5,
	 FL_CONFIRM0, FL_CONFIRM1 };
  struct {
    int mode;
    uint8_t mem[2 << 20];
  } flash;

  /* PCI configuration space, hose 0 type 0 at 801.fe00.0000 + dev<<11 |
   * fn<<8 | reg (Tsunami HRM 10.1.3).  byte-granular write masks; BAR
   * sizing falls out of them.  populated : dev 7 ALi M1543C ISA bridge,
   * dev 15 ALi M5229 IDE, dev 3 NCR 53C810 (with a SCSI disk).  others
   * master-abort (all ones). */
  struct pci_fn_t {
    bool present;
    uint8_t cfg[256];
    uint8_t mask[256];
  } pci[32];

  /* 8259A pair (master 0x20/0x21, slave 0xa0/0xa1 on master IR2) +
   * M1543C ELCR (0x4d0/0x4d1).  the master's INT is Tsunami DRIR<55>;
   * the vector is fetched by the PCI interrupt-acknowledge read at
   * 801.f800.0000 */
  struct pic_t {
    uint8_t irr, isr, imr;
    uint8_t lines;      /* input levels */
    uint8_t elcr;       /* 1 = level triggered */
    uint8_t icw2;       /* vector base */
    uint8_t icw3, icw4;
    uint8_t icw2_raw;   /* as written, for the M1543C 6Fh shadow */
    uint8_t ocw2, ocw3; /* last written, same */
    int init_step;      /* 0 = operational, else next ICW expected */
    bool icw4_needed, single;
    bool read_isr;      /* OCW3 RR/RIS */
    bool poll;
    bool aeoi;
  } pic[2];

  /* 8254 PIT, 1.193182 MHz from board time; counter 0 -> IRQ0, counter
   * 2 gated by port 61<0>, OUT2 -> port 61<5> */
  struct pit_ctr_t {
    uint8_t mode;       /* control word bits */
    uint8_t rw;         /* 1 lsb, 2 msb, 3 lsb then msb */
    uint32_t reload;    /* programmed count (0 = 65536) */
    uint64_t start_ns;  /* when counting started */
    bool counting;
    bool write_msb_next, read_msb_next;
    bool latched;
    uint16_t latch;
    bool status_latched;
    uint8_t status;
    uint8_t lsb_tmp;
  } pit[3];
  uint8_t port61;
  /* 82077-style FDC in the Super-I/O (M1543C 4.4.2.2) : no drives; only
   * the registers with documented reset state */
  uint8_t fdc_dor, fdc_tdr, fdc_dsr;
  uint8_t port80;
  uint8_t pic_cfg_index;   /* M1543C PIC control index (port 0x22) */

  /* 8237A pair : register file only (no ISA DMA masters are modelled) */
  struct {
    uint8_t reg[2][16];
    bool ff[2];         /* byte pointer flip-flop */
    uint16_t addr[8], count[8];
    uint8_t page[16];   /* 0x80-0x8f */
    uint8_t mask[2];
    uint8_t mode[8];    /* per-channel mode register (written byte) */
    uint8_t request[2]; /* software request bits, one per channel */
  } dma;

  /* 8042 keyboard controller (0x60 data, 0x64 status/command) */
  struct {
    uint8_t status;
    uint8_t ccb;        /* controller command byte */
    uint8_t outq[16];
    bool outq_aux[16];  /* byte came from the aux (mouse) port : status bit 5 */
    int out_rd, out_wr;
    uint8_t aux_arg;    /* mouse command waiting for its argument */
    uint8_t pending_cmd;   /* controller command waiting for a 0x60 data byte */
    uint8_t dev_cmd;       /* keyboard command waiting for its argument */
    bool key_list;         /* after FB/FC/FD : key codes follow, each ACKed, until a command byte */
    bool aux_report;       /* the mouse is reporting (F4; reset, F5, F6 stop it) */
    bool irq1, irq12;      /* the levels driven onto the 8259s */
  } kbc;
  /* host input waiting for the 8042 : keyboard bytes (scan set 1, as the
   * controller's translation delivers them) and mouse motion / buttons */
  std::deque<uint8_t> kbd_in;
  int32_t mouse_dx = 0, mouse_dy = 0;   /* PS/2 sense : +y is up */
  uint8_t mouse_btn = 0, mouse_btn_sent = 0;   /* PS/2 <0> left <1> right <2> middle */
  int32_t mouse_x = -1, mouse_y = -1;   /* the last absolute position (VNC) */
  bool kbc_work() const {
    return (kbc.out_rd != kbc.out_wr) || !kbd_in.empty() || (mouse_dx != 0) || (mouse_dy != 0) ||
      (mouse_btn != mouse_btn_sent);
  }
  void kbc_irq();
  void kbc_tick();
  void key_event(uint32_t keysym, bool down);
  void pointer_event(int32_t x, int32_t y, uint8_t rfb_buttons);
  /* relative motion (X : y down positive) and PS/2 buttons <0> left <1> right <2> middle */
  void mouse_motion(int32_t dx, int32_t dy, uint8_t ps2_buttons);
  /* --vnc PORT : the axfb screen, and the keyboard + mouse, over RFB */
  vnc_t vnc;
  uint64_t next_vnc_ns = 0, next_vnc_frame_ns = 0;
  void vnc_poll(uint64_t ns);

  /* M5229 IDE, compatibility ports (primary 1f0-1f7 / 3f6-3f7, secondary
   * 170-177 / 376-377).  no drives yet : the command block floats high;
   * alternate status and the 3x7 drive-address port read as the reference
   * presents an empty channel (0, and the inverted select/head bits with
   * head 0xff after reset) */
  struct ide_drive_t {
    bool present;
    uint8_t *img;          /* image (private mmap : writes stay in memory, the file is untouched) */
    char model[41];        /* IDENTIFY model : the image's file name, as the reference reports it */
    uint64_t sectors;      /* 512-byte blocks */
    uint32_t cyl, heads, spt;
    uint32_t multiple;     /* SET MULTIPLE block size (0 = off) */
  };
  struct ide_chan_t {
    ide_drive_t drv[2];
    uint8_t selected;
    uint8_t head;          /* device/head low nibble, 0xff after reset with no drive */
    bool lba;
    uint8_t feature, error, count, sector, cyl_lo, cyl_hi;
    uint8_t mdma;          /* multiword DMA mode chosen by SET FEATURES 03h */
    uint8_t status;
    bool srst;
    bool nien;
    bool intrq;
    uint8_t cmd;           /* data-in / data-out command in progress */
    uint32_t remaining;    /* sectors still to transfer */
    uint16_t buf[256 * 128];
    uint32_t ptr, size;    /* words */
    /* Bus Master IDE (M1543C datasheet M5229 BAR4 block, SFF-8038i) */
    uint8_t bm_cmd;        /* <3> direction, <0> start */
    uint8_t bm_status;     /* <6:5> DMA capable, <2> interrupt, <1> error, <0> active */
    uint32_t bm_prd;       /* descriptor table pointer <31:2> */
  } ide[2];

  /* NCR 53C810 SCSI (pka) at hose 0 slot 3, where the reference has it
   * (pci0.3 = sym53c810); present once a SCSI disk is attached.  INTA/ is
   * Cchip DRIR<16> : the ES40 wires slot n INTA-D to DRIR<4(n+1)+pin-1> on
   * hose 0 (Linux sys_dp264.c clipper_map_irq, IdSel 3 -> 16+16 = irq 32 =
   * DRIR bit 16; ES40-Emu's (slot+1)*4 + pin-1 agrees) */
  sym810_t sym;
  bool sym_present = false;
  static const int SYM_SLOT = 3;
  static const int SYM_DRIR_BIT = 16;
  bool attach_scsi(int id, const char *fn);
  void sym_cfg_reset();
  uint32_t cfg32(int dev, uint32_t off) const;
  bool sym_io_hit(uint32_t port) const;
  bool sym_mem_hit(uint32_t addr) const;
  uint64_t sym_read(uint32_t off, int bytes);
  void sym_write(uint32_t off, uint64_t v, int bytes);
  /* S3 Trio64 VGA at hose 0 slot 2, where the reference has it (pci0.2 =
   * s3); present with --vga ROM.  legacy VGA I/O and A0000-BFFFF follow the
   * command register's I/O / memory enables, the BIOS ROM is behind the
   * expansion ROM BAR (64KB aperture), BAR0 is the 8MB linear framebuffer.
   * no interrupt (the retrace interrupt is not modelled) */
  s3vga_t vga;
  bool vga_present = false;
  static const int VGA_SLOT = 2;
  std::string vga_snap;          /* --vga-snap : screen snapshot file base */
  uint64_t next_vga_snap_ns = 0;
  bool attach_vga(const char *rom);
  void vga_cfg_reset();
  bool vga_io_hit(uint32_t port) const;
  bool vga_mem_hit(uint32_t addr) const;
  uint64_t vga_io_read(uint32_t port, int bytes);
  void vga_io_write(uint32_t port, uint64_t v, int bytes);
  uint64_t vga_mem_read(uint32_t addr, int bytes);
  void vga_mem_write(uint32_t addr, uint64_t v, int bytes);
  /* axfb (axfb.hh) at hose 0 slot 4 : our own dumb framebuffer, for an NT
   * miniport + framebuf.dll; present with --fb.  BAR0 framebuffer, BAR1
   * registers, while the command register enables memory; no interrupt */
  axfb_t fb;
  bool fb_present = false;
  static const int FB_SLOT = 4;
  std::string fb_snap;           /* --fb-snap : picture file base */
  uint64_t next_fb_snap_ns = 0;
  void attach_fb();
  void fb_cfg_reset();
  bool fb_mem_hit(uint32_t addr) const;
  uint64_t fb_mem_read(uint32_t addr, int bytes);
  void fb_mem_write(uint32_t addr, uint64_t v, int bytes);
  /* when set : called with {BAR0[31:23], 22'd0, enable} whenever the guest
   * moves BAR0 or flips memory enable -- es40_arm hands BAR0 to the PL, which
   * then sends the framebuffer's accesses straight to DDR (fb.vram) instead of
   * through the window */
  void (*fb_decode)(void *ctx, uint32_t v) = nullptr;
  void *fb_decode_ctx = nullptr;
  uint32_t fb_decode_val = 0;
  /* guest-RAM side of a PCI master cycle, when set : the board program on the
   * FPGA's ARM moves the bytes through the PL's coherent DMA mover (the core's
   * caches are write-back, so the ARM must not touch guest DRAM directly);
   * unset, the bytes are memcpy'd to / from s->mem.  false = the cycle failed */
  bool (*guest_dma)(void *ctx, uint64_t pa, uint8_t *buf, uint32_t n, bool wr) = nullptr;
  void *guest_dma_ctx = nullptr;
  bool pci_window(int hose, uint32_t addr, uint64_t &pa, uint32_t &lim);
  bool pci_master(uint32_t addr, uint8_t *buf, uint32_t n, bool wr, bool io);
  bool pci_master_read(uint32_t addr, uint8_t *buf, uint32_t n, bool io) override;
  bool pci_master_write(uint32_t addr, const uint8_t *buf, uint32_t n, bool io) override;
  void pci_intr(bool level) override;
  uint64_t guest_ns() const override;

  /* standalone console input : typed into COM1 once SRM first prints
   * its P00>>> prompt, or console_prompt (a lockstep run gets its input
   * from the trace) */
  std::string console_input;
  std::string console_prompt = "P00>>>";
  std::string tx_tail;
  bool console_input_sent = false;
  size_t console_fed = 0;
  /* later {prompt, input} steps (--console-then), each armed once the
   * previous input has been fed */
  std::vector<std::pair<std::string, std::string>> console_then;
  size_t console_then_next = 0;

  es40_board_t(alpha_state_t *s, uint32_t mem_bits);
  /* nonvolatile images, in ES40-Emu's formats (rom/flash.rom raw 2MB,
   * rom/toy.rom raw 256-byte CMOS, rom/dpr.rom = magic, length, 16KB,
   * magic) : so both sides can start from the same saved SRM environment */
  bool load_flash(const char *fn);
  bool load_toy(const char *fn);
  bool load_dpr(const char *fn);
  uint64_t ide_read(int ch, uint32_t off, int bytes, bool ctl);
  void ide_write(int ch, uint32_t off, uint64_t v, int bytes, bool ctl);
  bool attach_disk(int ch, int unit, const char *fn);
  void ide_reset_chan(int ch);
  void ide_irq(int ch, bool level);
  bool bm_claims(uint32_t port) const;
  uint8_t bm_read8(uint32_t off);
  void bm_write8(uint32_t off, uint8_t v);
  void ide_command(int ch, uint8_t cmd);
  void ide_identify(int ch);
  bool ide_load_block(int ch);
  void ide_set_lba(int ch, uint64_t nx);
  void ide_begin_out(int ch, bool irq);
  void ide_store_block(int ch);
  uint64_t ide_lba(int ch) const;
  void pic_reset();
  void pic_update();
  int pic_highest(int n) const;
  uint8_t pic_iack();
  uint8_t pic_read(int n, uint32_t off);
  void pic_write(int n, uint32_t off, uint8_t v);
  void pit_reset();
  uint32_t pit_count(int n) const;
  bool pit_out(int n) const;
  uint8_t pit_read(int n);
  void pit_write(uint32_t port, uint8_t v);
  void dma_reset();
  uint8_t dma_read(uint32_t port);
  void dma_write(uint32_t port, uint8_t v);
  uint8_t ali_shadow_read(uint8_t sel);
  bool ali_shadow_zero = false;
  /* lockstep : ES40-Emu's BM IDE status reports DMA capable for every
   * attached disk instead of holding what software wrote, and sets the
   * interrupt bit only on DMA completion, not on any IDE interrupt edge */
  bool bm_es40 = false;  /* lockstep : ES40-Emu reads the 8254/8259 shadows as 0 */
  void kbc_reset();
  void kbc_push(uint8_t v, bool aux = false);
  void aux_write(uint8_t v);
  uint8_t kbc_read(uint32_t port);
  void kbc_write(uint32_t port, uint8_t v);
  void pci_reset();
  uint64_t pci_cfg_read(int hose, uint32_t a, int bytes);
  void pci_cfg_write(int hose, uint32_t a, uint64_t v, int bytes);
  uint8_t flash_read(uint64_t off);
  void flash_write(uint64_t off, uint8_t v);
  uint64_t now_ns() const;
  void rtc_reset();
  void rtc_tick();
  uint8_t rtc_read(uint32_t port);
  void rtc_write(uint32_t port, uint8_t v);
  void uart_reset(uart_t &u, int irq);
  bool uart_irq_pending(uart_t &u);
  /* COM2 <-> TCP (the NT kernel debugger's port) : com2_tcp(port) listens on
   * localhost-or-any:port; one client at a time; its bytes feed the COM2 RX
   * ring, COM2 transmit goes to it.  polled from COM2 register reads and
   * every 4096 board ticks */
  bool com2_tcp(int port);
  void com2_poll();
  int com2_listen_fd = -1;
  int com2_fd = -1;
  uint32_t com2_tick = 0;
  uint8_t uart_read(int n, uint32_t off);
  void console_feed(uart_t &u);
  void uart_write(int n, uint32_t off, uint8_t v);
  void isa_irq(int irq, bool level);
  void sio_reset();
  void sio_cfg_reset();
  uint8_t sio_read(uint32_t port);
  void sio_write(uint32_t port, uint8_t v);
  uint64_t isa_read(uint32_t port, int bytes);
  uint64_t isa_empty(uint32_t port, int bytes, bool wr);
  void isa_write(uint32_t port, uint64_t v, int bytes);
  void dpr_init();
  void dpr_volatile();
  void dpr_write(uint32_t a, uint8_t v);
  void cpu_irq(int line, bool level);
  void recompute_irqs();
  void pchip_error_irqs();
  void pchip_latch_error(int n, uint64_t v);
  void tig_update_halt_lines();
  uint64_t io_read(uint64_t pa, int bytes) override;
  void io_write(uint64_t pa, uint64_t v, int bytes) override;
  /* debug : ES40_IO_RING set keeps the last 1M io_read / io_write calls;
   * io_ring_dump writes them, oldest first, one per line :
   *   R|W pa bytes value ns xN (N identical consecutive records) */
  void io_ring_dump(const char *fn);
  uint64_t io_read_exec(uint64_t pa, int bytes);
  void io_write_exec(uint64_t pa, uint64_t v, int bytes);

  bool fdc_claims(uint32_t port) const;
  uint8_t fdc_read(uint32_t port);
  void fdc_write(uint32_t port, uint8_t v);
  [[noreturn]] void unmodelled(const char *what, uint64_t pa, int bytes, bool wr, uint64_t v);
  uint64_t cchip_read(uint32_t a);
  void cchip_write(uint32_t a, uint64_t v);
  uint8_t dchip_read(uint32_t a);
  uint64_t pchip_read(int n, uint32_t a);
  void pchip_write(int n, uint32_t a, uint64_t v);
  /* interval timer tick (Tsunami::interrupt(-1)) : MISC ITINTR for all
   * four CPU slots; the CPU's irq_h[2] follows */
  void interval_timer_tick() {
    cchip.misc |= 0xf0;
    cpu_irq(2, true);
  }
  /* standalone interval timer : the RTC's periodic rate drives the
   * Cchip's i_intim_l (ES40-Emu ticks once a second while it is unset) */
  uint64_t next_tick_ns = 0;
  void board_tick();
  /* fast_iss.cc event horizon : the first guest ns at which board_tick does
   * anything (now while SCRIPTS run, they step every boundary, unless parked
   * on a WAIT RESELECT : sym810_t::step_is_noop).  until then
   * board_tick is a no-op, so the fast path may skip it */
  uint64_t next_event_ns() const;
  uint8_t tig_read(uint32_t a);
  void tig_write(uint32_t a, uint8_t v);
};

/* the SRM console image, loaded where the SROM leaves it (ES40-Emu LoadROM :
 * the payload's PA, also the reset PC and PAL_BASE) - shared by alpha_iss and
 * the RTL harness (axpcore --srm) */
static const uint64_t ES40_SRM_LOAD_PA = 0x900000;
/* cl67srmrom.exe : the payload after its 0x240-byte header */
bool es40_load_srm_rom(uint8_t *mem, const char *fn);
/* a flash with the partitioned ES40 layout (CPQ header at the SRM partition)
 * holds the console the SROM really boots; false if it has none */
bool es40_load_srm_flash(uint8_t *mem, const uint8_t *flash);

#endif
