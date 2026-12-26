`ifndef __machine_hdr__
`define __machine_hdr__

`ifdef VERILATOR
 `define ENABLE_CYCLE_ACCOUNTING 1
`endif

`define FPGA 1

/* HW_TOPDOWN: synthesizable top-down counters (core.sv), read one at a time through
 * core_l1d_l1i's pmu_sel / pmu_value.  Comment out to remove them. */
`define HW_TOPDOWN 1

//`define SECOND_EXEC_PORT 1
`define TWO_SRC_CHEAP 1

//`define FOUR_CYCLE_L1D 1

`define LG_M_WIDTH 6
`define N_PD_BITS 3

`define MAX_VA 39

`define NUM_DTLB_ENTRIES 32
`define NUM_ITLB_ENTRIES 16

`define LG_INT_SCHED0_ENTRIES 3
`define LG_INT_SCHED1_ENTRIES 2
`define LG_MEM_SCHED_ENTRIES 3
/* L1D request skid (ENABLE_L1D_SKID): exec's request FIFO is
 * bypassed when empty and the L1D can accept -- the AGU'd request goes to the
 * L1D the same cycle (-1 cycle load-to-use); it enqueues as before when the L1D
 * is busy.  Comment out for the plain enqueue-then-dequeue path. */
`define ENABLE_L1D_SKID 1


//direction predictor: gshare, or (ENABLE_TAGE) a mini-TAGE -- the PHT becomes a
//PC-indexed bimodal under two tagged tables (T1: 16b history, T2: 48b) of
//2^LG_TAGE_SZ entries; their folds in l1i_2way.sv are written for 10b index, 9b tag.
`define ENABLE_TAGE
`define LG_PHT_SZ 14
`define LG_BPU_TBL_SZ 7

/* mini-ITTAGE: one tagged indirect-target table over the BTB;
 * its folds use the newest 16 history bits */
`define ENABLE_ITTAGE
`define LG_ITT_SZ 8
`define ITT_TAG_W 9

`ifdef ENABLE_TAGE
 `define GBL_HIST_LEN 48
 `define LG_TAGE_SZ 10
 `define TAGE_TAG_W 9
`else
 `define GBL_HIST_LEN 16
`endif

/* page size : the 21264's 8KB base page (granularity hints only make bigger
 * pages).  the VIPT caches take their tag down to it and alias on the index
 * bits above it (l1d, l1i_2way, l2 probe colours) */
`define LG_PG_SZ 13

/* physical register names, int and FP files alike.
 * int (rf6r3w) : 40 arch registers (r0-r31 and 8 PALshadow) over 64 rename
 *   names, each with an ALU-bank and a MEM-bank copy (the name's MSB)
 * FP (fp_regfile) : f0-f31 over 64 FP-pipe + 64 mem-pipe names */
`define LG_PRF_ENTRIES 7

//queue between decode and alloc
`define LG_DQ_ENTRIES 2

//queue between fetch and decode
`define LG_FQ_ENTRIES 3

//rob size
`define LG_ROB_ENTRIES 5

`define LG_RET_STACK_ENTRIES 3

/* non-uop queue */
`define LG_UQ_ENTRIES 3
/* mem uop queue */
`define LG_MEM_UQ_ENTRIES 3

/* FP pipe (exec.sv).  both off for the Ultra96-v2, which is short of LUTs; on
 * for a big part (AWS), or VFLAGS="+define+FP_OOO_SCHED +define+FP_BYPASS".
 *   FP_OOO_SCHED : out-of-order FP scheduler; off = an in-order queue
 *   FP_BYPASS    : forward FP results and FP loads to FP operands; off = a
 *                  dependent op waits for the register file write */
//`define FP_OOO_SCHED 1
//`define FP_BYPASS 1

/* VIVT L1D (ev6_vivt_key.sv, l1d.sv; r9999's scheme): lines also carry a key {VA tag, DTB
 * index, epoch}.  Stage A = shadow only: the key state is kept and checked (sim) against the
 * DTB, which still decides every access.  Off by default. */
//`define VIVT_L1D 1
/* Stage B: the VIVT result decides port 2; the DTB moves a cycle later (r_req2) and a VIVT
 * miss parks and replays.  Physical and superpage accesses translate without the DTB.
 * Turns on VIVT_L1D. */
//`define VIVT_L1D_FAST 1
/* VIVT L1I (l1i_2way.sv): the 21264's own Icache -- lines tagged {VA, ASN, ASM, PAL, KESU},
 * the ITB consulted only on a miss (off the fetch recurrence), kept coherent by software
 * (IC_FLUSH / IC_FLUSH_ASM), as the ISS models it (sim/ev6_icache.hh).  No epochs. */
//`define VIVT_L1I 1
`ifdef VIVT_L1D_FAST
`ifndef VIVT_L1D
`define VIVT_L1D 1
`endif
`endif

/* fp scheduler / queue */
`define LG_FP_SCHED_ENTRIES 3

/* mem data queue */

/* mem uop queue */
`define LG_MQ_ENTRIES 2


`define LG_EB_ENTRIES 1

/* mem retry queue */
`define LG_MRQ_ENTRIES 3

`define MUL_LAT 3

`define MAX_LAT (`MUL_LAT)

/* FP pipe (exec.sv), cycles from the operands to the result : alpha_fpu, and
 * alpha_fdiv (iterative divide / sqrt).  the FP writeback-slot vector reaches
 * that far */
`define FPU_LAT 4
`define FDIV_LAT 60


// l1 cacheline length (in bytes)
`define LG_L1D_CL_LEN 4

// l2 cacheline length (in bytes)
`define LG_L2_CL_LEN 4

//number of sets in direct mapped cache
`define LG_L1D_NUM_SETS 12
`define LG_L1I_NUM_SETS 11

//size 13 -> 2-way assoc * 16 byte lines * 2^13 -> 2^5 * 2^13 -> 2^18 (256k cache)
//size 14 -> 2-way assoc * 16 byte lines * 2^14 -> 2^5 * 2^14 -> 2^19 (512k cache)
`define LG_L2_NUM_SETS 14

/* L2 : 2-way 512 KB, registered way select (PHT 2^14 to fit the BRAM) */
`define L2_WAYS 2
`define L2_SEL_STAGE 1

`define LG_L2_REQ_TAGS 2

`define M_WIDTH (1 << `LG_M_WIDTH)

/* cached physical address width : what the L1I / L1D / L2 tags cover (DRAM;
 * ES40-Emu runs 256 MB, the harness 4 GB).  a cached PA above it aliases into
 * DRAM (real Tsunami : NXM, not modelled) */
`define PA_WIDTH 32
/* the 21264's full PA (HRM : 44 bits).  carried only where an uncached (I/O
 * space, PA<43>) access needs it - DTB output, L1D request / store buffer, L2
 * I/O high bits, the memory port - never in a tag */
`define IO_PA_WIDTH 44

/* ITB and DTB entries (ev6_tlb).  the 21264 has 128; software never sees
 * the size (no IPR reports it, nothing is wired, the HWRPB does not carry
 * it), so fewer entries only add TB misses - and 128-entry CAMs do not fit
 * the FPGA.  NT4 (ES40-Emu TB_ENTRIES=32) and Linux (alpha_iss
 * --tb-entries 8..128) boot unchanged.  the ISS's ev6_tb_t::N_HW and
 * tb_ev6_tlb.cc's N must match for lockstep */
`define EV6_TB_ENTRIES 48

/* micro-ITB (ev6_ixlate) : a small fully-associative cache of ITB entries
 * in front of the 48-way, so the 48-way CAM is off the fetch recurrence.
 * a miss costs fetch a one-cycle retry */
`define EV6_UITB_ENTRIES 2

`define LG_BTB_SZ 7

`define UC_START (64'h40500000)
`define UC_END   (64'h40510000)

`define MTIMECMP_ADDR (64'h40004000)

/* the memory system (PALCODE.md 2e) : l1d.sv (store buffer at the
 * exec LSU's slots, LSU block / wake / st_done) and l2.sv (inclusive,
 * colour-tracking, L1D back-invalidate probes) */

/* the L1D -> core response is registered (the response feeds the PRF write port and the load-data forward, which must
 * agree; a combinational path here is a timing hazard) */
`define REG_L1D_RSP 1

/* L1D_STATE_PROFILE (l1d.sv, sim instrumentation, off): per-state cycle
 * occupancy of the L1D FSM, dumped every L1D_PROFILE_PERIOD cycles */
//`define L1D_STATE_PROFILE 1
`ifndef L1D_PROFILE_PERIOD
 `define L1D_PROFILE_PERIOD 100000000
`endif

/* L1D set colour bits: the index bits above the page offset; the inclusive L2
 * records the colour each line lives at (pidx).  1 when the L1D fits in a page. */
`define L1D_N_COLOUR (((`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) > `LG_PG_SZ) ? (`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS - `LG_PG_SZ) : 1)

/* L2 associativity for l2.sv (one-hot way select, NRU replacement);
 * LG_L2_NUM_SETS is the sets per way */
`ifndef L2_WAYS
 `define L2_WAYS 1
`endif

/* L2_IFILL_PROBE: on an L1I fill of a line the L1D may hold, probe it out of the
 * L1D first so the L1I sees dirty data.  ON: the 21264 Icache is not coherent
 * with stores, but IMB only flushes the Icache (the EV6 PAL IMB is an
 * hw_mtpr IC_FLUSH, no Dcache flush), so an Icache fill must see a dirty
 * Dcache line.  IMB / IC_FLUSH flush only the L1I (core.sv). */
`define L2_IFILL_PROBE 1

/* 6-bit memory op.  The numeric codes the L2 compares on MUST NOT move: MEM_LW (4) = line fill / uncached load, MEM_SW (7) = writeback /
 * uncached store, MEM_INVL (24), MEM_WB (26), MEM_SNOOP_INVL (30), MEM_PGDROP (31).
 * The gaps are unused.  Byte/word loads only zero-extend, and LDQ_U/STQ_U are
 * aligned LD/SD. */
typedef enum logic [5:0] {
   MEM_LBU  = 6'd1,    /* ldbu */
   MEM_LDS  = 6'd2,    /* lds: 32-bit load, S memory format expanded to register format (fp_lds_map) */
   MEM_LHU  = 6'd3,    /* ldwu */
   MEM_LW   = 6'd4,    /* ldl (sign-extended); L2: line fill / uncached load */
   MEM_SB   = 6'd5,    /* stb */
   MEM_SH   = 6'd6,    /* stw */
   MEM_SW   = 6'd7,    /* stl, sts (exec narrows to S format); L2: writeback / uncached store */
   MEM_SC   = 6'd12,   /* stl_c */
   MEM_LD   = 6'd14,   /* ldq, ldq_u (exec clears addr[2:0]), ldt */
   MEM_SD   = 6'd15,   /* stq, stq_u, stt */
   MEM_PREFETCH = 6'd16, /* load to r31/f31: answered with no register write, never faults */
   MEM_LL   = 6'd21,   /* ldl_l */
   MEM_LLD  = 6'd22,   /* ldq_l */
   MEM_SCD  = 6'd23,   /* stq_c */
   MEM_INVL = 6'd24,   /* L2 line invalidate (flush_cl inval); a dirty L2 line (or a dirty
                        * other-colour L1D copy found by the alias probe) is written back first */
   MEM_MOV  = 6'd25,   /* int <-> fp register move (ITOFx / FTOIx): no memory access, addr echoed as data */
   MEM_WB   = 6'd26,   /* writeback-through (flush_cl of a dirty line): L2 hit -> line to DRAM +
                        * invalidate; L2 miss -> the carried data straight to DRAM */
   MEM_SNOOP_INVL = 6'd30, /* DMA-coherence snoop (L2 internal: never from an L1) */
   MEM_PGDROP = 6'd31  /* L2: drop the line WITHOUT writeback and ack.  The L1D does not
                        * issue it; the L2 keeps the handler */
} mem_op_t;

/* Alpha cacheability is one fixed PA bit: PA<43> set = I/O space = uncached.
 * Never a range compare. */
function automatic logic alpha_pa_cached(input logic [`IO_PA_WIDTH-1:0] pa);
   logic [63:0] t_pa;
   t_pa = 64'(pa);
   return !t_pa[43];
endfunction

`endif
