#ifndef __SYM810_HH__
#define __SYM810_HH__

#include <cstdint>
#include "scsi_disk.hh"

/* NCR / Symbios 53C810 PCI-SCSI I/O processor, behavioural model written from
 * the NCR 53C810 Data Manual (May 1993) : the operating registers (chapter 5,
 * appendix A), interrupt status / masking / stacking (chapter 2), and the
 * SCRIPTS processor (chapter 6).  the reference the RTL (sym810.sv) is later
 * checked against, so it follows the split of electric-vlasic
 * docs/es40/scsi-53c810.md :
 *
 *   controller (this)   registers, SCRIPTS, interrupts, and a virtual SCSI bus
 *                       with one built-in target state machine per ID
 *   host (the board)    PCI master cycles (guest memory, peer BARs), INTA/
 *                       and guest time; nothing else of the controller
 *   disk (scsi_disk_t)  CDB -> data/status against an image
 *
 * the virtual target is the simplest legal SCSI-2 disk : it never disconnects,
 * is asynchronous and narrow only (SDTR/WDTR get MESSAGE REJECT), and walks
 * MESSAGE OUT (while ATN) -> COMMAND -> DATA -> STATUS -> MESSAGE IN (COMMAND
 * COMPLETE) -> BUS FREE.  an ID with no disk lets selection time out.  every
 * time-based behaviour is counted in guest time from the host's clock, never
 * wall time.  the 53C810 has no SCRIPTS prefetch : each instruction is fetched
 * from memory when it executes. */

struct sym810_host_t {
  /* PCI master read / write of n bytes at PCI address addr, in memory or (io)
   * I/O space; false = master abort or target abort (the cycle failed) */
  virtual bool pci_master_read(uint32_t addr, uint8_t *buf, uint32_t n, bool io) = 0;
  virtual bool pci_master_write(uint32_t addr, const uint8_t *buf, uint32_t n, bool io) = 0;
  virtual void pci_intr(bool level) = 0;
  virtual uint64_t guest_ns() const = 0;
  virtual ~sym810_host_t() {}
};

struct sym810_t {
  /* operating register offsets (Figure 5-1) */
  enum {
    SCNTL0 = 0x00, SCNTL1 = 0x01, SCNTL2 = 0x02, SCNTL3 = 0x03, SCID = 0x04, SXFER = 0x05,
    SDID = 0x06, GPREG = 0x07, SFBR = 0x08, SOCL = 0x09, SSID = 0x0a, SBCL = 0x0b,
    DSTAT = 0x0c, SSTAT0 = 0x0d, SSTAT1 = 0x0e, SSTAT2 = 0x0f, DSA = 0x10, ISTAT = 0x14,
    CTEST0 = 0x18, CTEST1 = 0x19, CTEST2 = 0x1a, CTEST3 = 0x1b, TEMP = 0x1c, DFIFO = 0x20,
    CTEST4 = 0x21, CTEST5 = 0x22, CTEST6 = 0x23, DBC = 0x24, DCMD = 0x27, DNAD = 0x28,
    DSP = 0x2c, DSPS = 0x30, SCRATCHA = 0x34, DMODE = 0x38, DIEN = 0x39, DWT = 0x3a,
    DCNTL = 0x3b, ADDER = 0x3c, SIEN0 = 0x40, SIEN1 = 0x41, SIST0 = 0x42, SIST1 = 0x43,
    SLPAR = 0x44, MACNTL = 0x46, GPCNTL = 0x47, STIME0 = 0x48, STIME1 = 0x49, RESPID = 0x4a,
    STEST0 = 0x4c, STEST1 = 0x4d, STEST2 = 0x4e, STEST3 = 0x4f, SIDL = 0x50, SODL = 0x54,
    SBDL = 0x58, SCRATCHB = 0x5c,
  };
  /* SCSI information transfer phases, MSG C/D I/O (Block Move bits 26-24) */
  enum {
    PH_DATA_OUT = 0, PH_DATA_IN = 1, PH_COMMAND = 2, PH_STATUS = 3,
    PH_MSG_OUT = 6, PH_MSG_IN = 7,
  };

  sym810_host_t *host = nullptr;
  scsi_disk_t *disk[8] = {nullptr};

  /* the register file; DSTAT/SIST0/SIST1/ISTAT and the bus status registers
   * are kept separately below and composed on read */
  uint8_t reg[0x60];
  uint8_t istat;
  /* interrupt status, first level (visible) and second level (stacked
   * behind it, chapter 2 "Stacked Interrupts") */
  uint8_t dstat, sist0, sist1;
  uint8_t dstat_stk, sist0_stk, sist1_stk;
  bool irq = false;      /* IRQ/ as last driven to the host */
  bool carry;            /* the ALU carry (SET/CLEAR CARRY, ADD, shifts) */
  bool ddir;             /* CTEST2 DDIR : the last data direction (1 = SCSI -> host) */
  uint8_t pci_cmd = 0;   /* PCI command register, for CTEST2 CIO / CM (the board keeps it current) */
  uint32_t adder;        /* ADDER : the last sum the internal adder formed */
  uint8_t sidl;          /* last byte received from the bus */

  /* SCRIPTS processor */
  bool running;          /* fetching and executing (possibly blocked) */
  bool have_insn;        /* an instruction is fetched and not yet complete */
  bool bm_loaded;        /* this Block Move's count/address are in DBC/DNAD */
  uint64_t insns = 0;    /* SCRIPTS events: instructions finished, and halts of running
                          * SCRIPTS (an interrupt, a faulting fetch, single step after
                          * the instruction); es40_tb syncs its shadow of sym810.sv on it */
  uint32_t mm_dst;       /* memory move destination (the TEMP shadow) */
  uint32_t insn_dsp = 0; /* where the last instruction fetched was */

  /* the virtual bus, initiator side */
  bool connected;
  int tid;               /* the connected target */
  bool atn;              /* SATN/ driven */
  bool ack_held;         /* SACK/ left asserted after the last MESSAGE byte */
  bool ldsc;             /* SSTAT2 LDSC */
  bool won_arb;          /* SSTAT0 WOA */
  bool bus_rst;          /* SRST/ driven (SCNTL1 RST) */
  uint8_t phase_latch;   /* SSTAT1 MSG C/D I/O, latched on REQ */
  bool sel_pending;      /* selecting an ID nobody answers */
  uint64_t sel_deadline; /* guest ns; 0 = the timer is disabled */
  bool gen_armed;
  uint64_t gen_deadline;

  /* the target state machine (one connection at a time : the target never
   * disconnects, so no other ID can hold the bus meanwhile) */
  enum { T_FREE, T_MSG_OUT, T_COMMAND, T_DATA_IN, T_DATA_OUT, T_STATUS, T_MSG_IN };
  int tstate;
  int t_resume;          /* where to go once MESSAGE OUT / a rejection is done */
  bool t_free_after;     /* MESSAGE IN ends the connection (COMMAND COMPLETE / abort) */
  uint8_t t_msgout[32];
  int t_msgout_n;
  uint8_t t_msgin[4];
  int t_msgin_n, t_msgin_pos;
  int t_cdb_need, t_cdb_n;
  bool t_have_cmd;
  scsi_cmd_t t_cmd;
  uint32_t t_data_pos;

  sym810_t();
  void reset();                       /* power-on / RST/ / ISTAT SRST */
  uint8_t read8(uint32_t off);        /* host or SCRIPTS access, with side effects */
  void write8(uint32_t off, uint8_t v);
  void tick();                        /* one SCRIPTS step + timers, between guest instructions */
  bool step_is_noop() const;          /* step() would change nothing (fast_iss event horizon) */
  void timers();                      /* the selection and general purpose timers alone */

  /* interrupts */
  void post_dma(uint8_t bits);
  void post_scsi(uint8_t s0, uint8_t s1);
  void unstack();
  void update_irq();
  bool scsi_fatal(uint8_t s0, uint8_t s1) const;

  /* SCRIPTS */
  void start();
  void halt();
  void step();
  enum { X_DONE, X_BLOCK, X_HALT };
  int exec_block_move();
  int exec_io();
  int exec_rw();
  int exec_transfer();
  int exec_memory_move();
  bool fetch32(uint32_t addr, uint32_t &v);
  int bus_wait();                     /* X_DONE once the target asserts REQ */
  void illegal();
  uint32_t r32(uint32_t off) const;
  void w32(uint32_t off, uint32_t v);

  /* the virtual bus / target */
  int target_phase() const;
  bool target_req();
  void select_done(int id);
  void disconnect();
  void bus_reset();
  void target_release_ack();
  void target_set_phase(int st);
  void target_after_msgout();
  void target_command();
  void target_status();
  uint32_t target_in_avail() const;
  uint32_t target_out_room() const;
  void target_get(uint8_t *buf, uint32_t n, bool last);
  void target_put(const uint8_t *buf, uint32_t n);
};

#endif
