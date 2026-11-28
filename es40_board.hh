#ifndef __ES40_BOARD_HH__
#define __ES40_BOARD_HH__

#include <cstdint>
#include "alpha_interp.hh"

/* AlphaServer ES40 (Clipper) platform behind the 21264 : 21272 Tsunami
 * (Cchip / Dchip / Pchip CSRs, TIGbus), ported from ES40-Emu
 * (System_tsunami.cpp, System_es40.cpp) - the golden reference - and
 * checked against the Tsunami/Typhoon 21272 HRM.  devices are added as
 * the firmware reaches them; an unmodelled address stops the run so the
 * lockstep shows exactly what comes next.  single CPU (cpu 0). */
struct es40_board_t : public board_t {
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

  es40_board_t(alpha_state_t *s, uint32_t mem_bits);
  void dpr_init();
  void dpr_write(uint32_t a, uint8_t v);
  void cpu_irq(int line, bool level);
  void recompute_irqs();
  void pchip_error_irqs();
  void pchip_latch_error(int n, uint64_t v);
  void tig_update_halt_lines();
  uint64_t io_read(uint64_t pa, int bytes) override;
  void io_write(uint64_t pa, uint64_t v, int bytes) override;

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
  }
  uint8_t tig_read(uint32_t a);
  void tig_write(uint32_t a, uint8_t v);
};

#endif
