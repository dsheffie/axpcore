# PALcode + OS support for axpcore : phased plan

## goal

Run real Alpha system software, unmodified, on axpcore (ISS and RTL):
1. **Linux** (source access, the debug vehicle) on the OSF/1 PALcode
2. **Linux under AlphaBIOS**, the stepping stone to NT
3. **Windows NT 4.0 + FX!32**, using the NT PALcode the firmware supplies
4. *bonus* : **OpenVMS**

## the key decision : axpcore is a 21264 (EV68) at the PAL boundary

*(2026-11-28, reverses the earlier 21164A choice.)*  Alpha PALcode is
chip-specific (hw_mfpr/hw_mtpr/hw_ld/hw_st encodings, IPR map, PAL
entry offsets, TB-fill interface), so axpcore must implement one real
chip's PAL substrate exactly and run real firmware/PAL unmodified.
**Target : 21264 / EV68**, because the only working platform reference
is **ES40-Emu** (`~/code/es40-ref`, ES40 = 21264 + 21272 Tsunami) and it
already boots everything we want : SRM (with its OSF and VMS PALs),
AlphaBIOS, Linux, and **NT 4.0 SP6a on NT's own `A221264.PAL`** (installed
and running, ~/alpha-fw/es40/run).  No emulator models a 21164 board
(AXPbox/es40 = ES40 only; SIMH alpha = CPU+TB+PAL, no board; qemu runs
its own PAL), so a 21164 target would have had no golden reference.

Copy exact (dsheffie) : where the Alpha ARM says hardware "may", do what
the 21264 does - software was only ever tested on real chips.

Sources : `~/code/es40-ref/HRM/21264ev67_hrm.pdf` and
`21264ev68cb_ev68dc_hrm.pdf` (substrate), `alpha_arch_ref.pdf` (ARM),
ES40-Emu source (both CPU and board behaviour, executable), and the
static maps of NT's `A221264.PAL` (~/alpha-fw/nt4/pal/SUBSTRATE_21264.md).

## ISA : what the EV68 adds and what axpcore has

| extension | status |
|---|---|
| BWX (ldbu/ldwu/stb/stw/sextb/sextw) | done (RTL + ISS) |
| CIX (ctpop/ctlz/cttz) | done |
| FIX IEEE (sqrts/sqrtt, itofs/itoft, ftois/ftoit) | done |
| MVI (min/max u/s b8/w4, perr, pklb/pkwb, unpkbl/unpkbw) | **todo** - 11 simple ALU ops |
| AMASK | **fix** : report BWX/FIX/CIX/MVI/precise-trap (bits 0,1,2,8,9) |
| IMPLVER | report 2 (EV6 family) |
| VAX float (opcode 0x15, sqrtf/sqrtg, itoff) | VMS-only, phase 6 |

## what the 21264 substrate needs (both ISS and RTL)

From the NT A221264 map + 21264 HRM (verify each against the HRM when
implementing) :
- PALmode : physical I-fetch, interrupts off, hw_mfpr / hw_mtpr (IPR
  index = field <15:8>, low byte = scoreboard mask - we serialize IPR
  moves, so the mask is ignored), hw_ld / hw_st (/p /a /v ... variants),
  **hw_ret** (jump-format; /stall) instead of EV5 hw_rei
- entry map : 0x000 (cold entry), DTBM_DOUBLE_3 0x100, DTBM_DOUBLE_4
  0x180, FEN 0x200, UNALIGN 0x280, DTBM_SINGLE 0x300, DFAULT 0x380,
  OPCDEC 0x400, IACV 0x480, MCHK 0x500, ITB_MISS 0x580, ARITH 0x600,
  INTERRUPT 0x680, MT_FPCR 0x700, RESET 0x780; CALL_PAL priv
  PAL_BASE+0x2000+fn*0x40, unpriv +0x3000+(fn-0x80)*0x40
- IPRs NT's PAL touches : ITB_TAG/PTE/IA/IAP/IS, DTB_TAG0/1, DTB_PTE0/1,
  DTB_ASN0/1, DTB_IA/IAP/IS0/IS1, DTB_ALTMODE, MM_STAT, VA, VA_FORM,
  VA_CTL, IVA_FORM, EXC_ADDR, EXC_SUM, PAL_BASE, I_CTL, I_STAT, CM, IER,
  IER_CM, SIRR, ISUM, HW_INT_CLR, PCTX (field-select writes), PCTR_CTL,
  IC_FLUSH, M_CTL, DC_CTL, DC_STAT, C_DATA, SLEEP, CC/CC_CTL
- **no PAL_TEMP IPRs** : PAL scratch is in memory (hw_ldq/stq/p) plus
  **8 PALshadow registers** (r4-r7, r20-r23; enabled by I_CTL SDE) - RTL :
  extra arch-register names in the RAT, selected by PALmode
- TBs : 128-entry ITB and DTB on the chip (axpcore : `EV6_TB_ENTRIES` = 32,
  machine.vh - the size is invisible to software), round-robin allocation, 8-bit
  ASN, ASM, GH honoured; **ITB_PTE / DTB_PTE are write-only (no readback)**;
  PAL writes ITB_TAG explicitly; the DTB is written as two copies
  (TAG0/PTE0, TAG1/PTE1, one per load pipe) - one array is fine if the
  commit rule matches (verify).  start from `ev5_tb.sv` (see the TLB
  section below).  **delete mmu.sv/mmu_cache.sv**
- **8 KB pages**, 43-bit VA (48-bit with VA_48), superpages via I_CTL /
  M_CTL SPE; VA_CTL VPTB for VA_FORM
- uncached I/O space (PA<43> on the 21264 *(verify)*); interrupts via
  IER/ISUM; traps : unaligned, /V overflow, arithmetic summary
- machine-check / cache-control IPRs : accepted, mostly stubbed

## the platform : ES40 (21264 + 21272 Tsunami), modelled from ES40-Emu

ES40-Emu is the golden reference : same firmware ROMs, same disk images,
same OS installs.  The board model (ISS first, then the RTL SoC as in
henry) is ported from its C++ - Tsunami Cchip/Dchip/Pchip CSRs and PCI,
the ALi M1543C southbridge (ISA, 8259, 8254, IDE, USB), DS1287 RTC,
flash, serial, keyboard, VGA - added only as each phase needs them.
qemu's clipper (Typhoon) is a second, PAL-less cross-check for Linux.
The electric-vlasic docs (written for the 164LX) must follow.

## the phases

Every phase keeps both `syscall_emu` modes and all existing user-mode
regressions + csmith green, and every RTL phase runs in lockstep
against the ISS (the ISS executes the same PAL and firmware, so the
checker covers PAL flows with no changes).  The ISS is in turn checked
against ES40-Emu running the same ROM/disk.

### phase 0 - groundwork
- ISA : MVI, AMASK, IMPLVER=2
- ISS : convert phase-1 PALmode from EV4 to the 21264 substrate
  (encodings, entry map, IPRs, PALshadow registers, hw_ret); 8 KB pages
- exit : toy PAL rewritten for EV6 runs; phase1_test byte-identical
  with and without PAL; user-mode regressions unchanged

**status 2026-11-28 :**
- AMASK clears 0x1207 (EV68 minus MVI), IMPLVER = 2, ISS + RTL decode;
  alpha_cosim_test checks both forms in lockstep.  MVI is NOT needed :
  es40 with MVI removed ran SRM -> AlphaBIOS -> NT 4.0 SP6a desktop with
  zero MVI traps (software honours AMASK); left unimplemented
- ISS substrate (alpha_interp.{hh,cc}) : ipr[256] by EV6 index;
  hw_mfpr/hw_mtpr index [15:8], **hw_mtpr source = Rb**; PCTX field
  select (index [4:0]), IER_CM bit select (index [1:0]); EXC_ADDR
  hardware-written only; PALshadow r4-r7/r20-r23 swapped in/out on
  palmode && I_CTL[SDE1]; CALL_PAL per HRM 6.8.1 (OPCDEC for
  0x40-0x7f, >0xbf, priv outside kernel; link -> shadow r23; no
  EXC_ADDR); exceptions -> EXC_ADDR = pc|palmode at the EV6 offsets;
  hw_ret (pc <- Rb&~3, palmode <- Rb[0]); hw_ld/hw_st EV6 type/len
  (physical, phys lock / store-cond, virtual via xlate);
  I_CTL[HWE] admits hw_* in kernel mode.  PAL_BASE must be 32 KB
  aligned; the PAL loader sets I_CTL[SDE1] (stands in for reset PAL).
  PAL-in-C (system_mode scoping) state moved to pic_ps / pic_vptptr /
  pic_kgp
- toy PAL + phase1_test rewritten for EV6 (objdump -m alpha:ev6
  decodes every macro) and extended : PALshadow survival, PCTX field
  select, illegal CALL_PAL 0x50 -> OPCDEC.  byte-identical vs the
  native control; mutation-checked (SDE off, mtpr reading Ra, PCTX
  without field select, 0x50 accepted, no shadow swap : all caught)
- 8 KB pages : the user ABI already reports AT_PAGESZ 8192; the ISS
  has no TB yet, so page size becomes real with the PAL TB fill in
  phase 1 (ev6_tlb.sv is the RTL side)

### phase 1 - Linux on SRM's OSF PAL, in the ISS
- boot the ES40 SRM ROM (cl67srmrom) in the ISS board model, as
  ES40-Emu does; SRM swaps to its OSF PAL and boots Linux
- board model grows with the firmware + kernel (Tsunami, M1543C, ...)
- milestones (OSBOOT.md ladder) : M2 console -> M3 MM init with PAL TB
  fill -> M4 timer interrupts -> M5 initramfs shell -> M6 user tests +
  csmith under the real kernel
- exit : Linux boots to a shell in the ISS on real PAL, matching
  ES40-Emu

### phase 2 - the RTL substrate
- decode/exec/core : PALmode, hw_* opcodes, IPR file (the old
  serializing CSR path), PALshadow registers, PAL entry from the
  existing arch-fault drain-and-redirect, hw_ret (the old MRET restart)
- memory system : back-port r9999's (MIPS / henry, silicon-proven
  under IRIX) redesigned l1d.sv + inclusive colour-tracking L2 (v2:
  per-line L1 presence + colour, back-invalidate probes, VA-indexed
  L1D) + the LSU store queue it is coupled to, replacing
  nu_l1d/l2_2way.  do NOT add a probe path to nu_l1d (henry tried;
  back-invalidate deadlocks).  this brings L2 alias tracking (page
  size no longer constrains the L1s), uncached accesses, and the LSU
  store queue with forwarding (supersedes the nu_l1d forwarding).
  strip the MIPS-only parts or map them to Alpha equivalents (uncached
  = one fixed high PA bit, never a range compare)
- TBs filled by PAL (ev6_tlb); delete mmu.sv
- traps : unaligned, /V overflow, interrupts
- exit : directed PAL tests then the phase-1 Linux boot in lockstep
  RTL vs ISS; area re-measured (target : fits the ZU3EG at 100 MHz)

**status 2026-11-29 : step 2a (PAL mode skeleton) + physical hw_ld/hw_st done.**
- exec.sv holds the IPR file (raw 256 x 64 by EV6 index, as alpha_iss
  ipr[], plus PCTX field select, IER_CM bit select, I_CTL readback,
  read-only EXC_ADDR/EXC_SUM/MM_STAT, SIRR mask, W1C I_STAT/DC_STAT)
  and palmode.  mode changes happen only in serializing ops (hw_mtpr,
  hw_ret, CALL_PAL) or exception entry, so decode reads them directly.
- decode_alpha : hw_mfpr / hw_mtpr / hw_ret / hw_ld / hw_st (hw_ok =
  palmode or kernel+HWE), CALL_PAL dispatch with the HRM 6.8.1 OPCDEC
  rules (0xb0 stays the co-sim transport), PALshadow as a decode-time
  rename : with palmode && SDE1, r4-r7 / r20-r23 are arch 32-39 (RAT
  40 entries; 64-71 on the retire port), CALL_PAL links into arch 39
  (shadow r23).
- exception entry reuses ARCH_FAULT -> WRITE_CSRS : exec forms
  PAL_BASE + vector, writes EXC_ADDR = pc | palmode.  only OPCDEC is
  routed to PAL so far; other faults still halt the co-sim.
- hw_ld/hw_st have no TB yet : every type is a plain access with the
  address forced aligned (no alignment traps); type 001 = LL/SC.
- harness : axpcore --palcode <elf> loads the PAL image (checker
  too) and plays reset PAL (PAL_BASE, I_CTL[SDE1]) through DPI; the
  checker compares both register sets of the PALshadow pair and steps
  over the faulting instruction on PAL exception entry.
- gate : pal/phase1_pal under pal/toy_pal runs on the RTL with the
  checker, output identical to alpha_iss; mutation-checked (shadow
  remap off, PCTX without field select : both caught).
- open : TB / IC_FLUSH / CC IPR side effects (2c), lock force-fail on
  trap delivery (HRM D.23), CALL_PAL is serializing here (the 21264
  is not - performance only), the remaining traps and interrupts (2d).

**status 2026-11-29 : step 2c, I-side (ITB) done.**  order (dsheffie
11-29) : ITB now, then 2e (r9999 l1d / L2 / store queue), then the DTB
on r9999's software-refilled TLB path, so the D side is built once.
- ev6_ixlate.sv (new) replaces l1i_2way's tlb.sv instance : palmode (or
  no PAL image) is physical, non-canonical pc = IACV, I_CTL[SPE]
  superpages (kernel only), else ev6_tlb (ISIDE=1).  an ITB miss is no
  page walk : the fetch is flagged page_fault (-> FETCH_PF -> ITB_MISS
  0x580); a hit without read enable for IER_CM is IACV (0x480, EXC_SUM
  cleared).  same registered timing as tlb.sv.
- exec drives ev6_itb_ctl_t (ev6.vh) : mode bits + the ITB_TAG / PTE /
  IAP / IA / IS writes as ev6_tlb ops, registered.
- checker (--palcode) now runs alpha_interp in board_mode (the real
  21264 path) over the 4 GB image with a stub board; dtb_identity keeps
  data untranslated until the RTL has a DTB.  the RTL looks the ITB up
  on every fetch (physically tagged L1I, speculative fetch) where the
  21264 / ISS Icache is VIVT and skips it on a hit, so the RTL can take
  extra ITB misses - TB misses are implementation dependent : on an RTL
  ITB_MISS entry (took_exc_cause) the checker takes the same trap
  (alpha_force_trap), so both run the same refill and the ITBs stay equal.
- gate : pal/itb_test (ITB fills from the first fetch, a call through a
  translated alias, ITB_IA refetch, IACV) and pal/phase1_pal pass on the
  RTL with the checker; mutation-checked (pa = va, no IACV : both caught).
- IC_FLUSH / IC_FLUSH_ASM (hw_mtpr 0x13 / 0x12) take the FENCEI flush
  path (L1D write-back, L1I flush, then the op); the L1I has no ASM bit,
  so IC_FLUSH_ASM flushes everything.  toy PAL imb (call_pal 0x86) uses
  it; itb_test runs rewritten code after imb (mutation : no flush -> the
  RTL runs stale bytes, caught).
- open : mmu.sv / tlb.sv remain for nu_l1d until the D side.  the
  Icache's non-coherence is only approximated : the RTL L1I is not
  snooped either, but its contents follow speculative fetch, so code
  modified without an imb can run old or new bytes where the ISS's
  architectural Icache is exact (the SRM decompressor relies on running
  its old copy loop) - revisit for 2f.

**plan 2026-11-29 : step 2e (r9999 memory system back-port).**  donor =
r9999 main (git show main:l1d.sv / l2.sv / core_l1d_l1i.sv / exec.sv).
r9999's l1d expects the store queue in exec with retire-time release, so
the swap is one coupled step : nu_l1d + l2_2way + mmu -> r9999 l1d + l2 +
the core_l1d_l1i arbiter, and exec's mem scheduler + store-data queue ->
r9999's age-matrix LSU.  l1i_2way stays (r9999 keeps the L1I out of
inclusion).  all behind an R9999_MEM knob until it passes.
- S0 prep on the old path : delete mmu.sv, store byte mask on the memory
  port, LG_MEM_SCHED_ENTRIES 2 -> 3, the knob
- S1 port l1d.sv / l2.sv, MIPS parts stripped (LWL/LWR merges, CACHE
  ops, XPG, big-endian lanes, R4000 TLB); compile only
- S2 integrate behind the knob (riskiest) : arbiter, LSU swap, core
  retire/restart hooks, PRESCHK inclusion checker
- S3 flip the default, delete the old path
- S4 colour-based restart, L1I-only IMB
- S5 uncached at PA<43> (IO_PA_WIDTH 44 on the uncached path, tags stay PA_WIDTH 32; harness device stub) - done
- then the DTB on r9999's dtlb attach point (l1d.sv ~2598)
decisions (dsheffie 11-29) : LL/SC = 21264 exact (64-byte lock block,
cleared on trap delivery except DTBM / ITB_MISS); the L2's I-fill probe
of dirty L1D lines (w_ifill_pd) is OFF behind a knob - the 21264 Icache
is not coherent with stores and the SRM decompressor relies on it.

**status 2026-11-29 : step 2e S2 (integration behind R9999_MEM) done.**
build the knob-on variant with `rm -rf obj_dir && make VFLAGS=+define+R9999_MEM axpcore`
(machine.vh keeps it off; delete obj_dir whenever the knob changes).
- core_l1d_l1i : r9999's sticky flush sequencer, L1D/L1I -> L2 round-robin
  arbiter (L1D pass-through in the grant cycle), r9999 l2 + l1d instances,
  l1i_2way unchanged.  the L2's single held memory request is pushed once into
  the existing tagged harness FIFO (with a one-cycle cool-down after the
  answer); new top-level mem_req_mask (16 byte enables, all ones knob-off),
  honoured by top.cc.  one change from r9999's sequencer : a combined L1I+L1D
  flush whose L1D finishes first still chains the L2 flush (the core waits for
  l2_flush_complete; the end-of-run memory compare needs dirty L2 lines out).
- exec : r9999's age-matrix LSU replaces the mem scheduler, the data queue and
  the mdq.  classes : simple loads (LW/LD/LDS/LBU/LHU/LDQU/PREFETCH), plain
  stores (SB/SH/SW/SD/STS/STQU and stx_c, which also issues only when oldest),
  strict (ldx_l).  store data is read on PRF port 3 when its source is not
  inflight, narrowed to S format for STS, written into the l1d store buffer via
  lsu_sb, and is the ROB's store-data-complete.  a request FIFO (LG_MQ_ENTRIES)
  feeds the l1d; the LSU issues only while it has room for two.  source-A
  readiness keeps axpcore's per-entry ready bit and AGU forwarding.  misaligned
  accesses set bad_addr (the l1d answers them as faults); hw_ld / hw_st arrive
  aligned.  restart color flips at restart_complete.  LSU_TRACE prints
  issue / blk / wake / commit / st_done / AGU.
- core : new ports to the l1d and exec; ROB fault = bad_addr ->
  MISALIGNED_LOAD (dtb_miss / acv / fo_* / mchk hooks constant 0 until the
  DTB); fault VA from the response data; clr_link_reg on exception entry
  except an ITB miss; drain = r9999 RESTART_MEM_QUIET (non-memory ROB entries
  done, l1d mem_quiet, no request of either color still in exec);
  ALLOC_FOR_SERIALIZE no longer waits on memq_empty (the r9999 l1d's
  memq_empty is a drain signal); a stale-color answer never writes the PRF.
- bring-up bugs, all found by the co-sim checker : (1) a retired store's
  commit issued in the first flush cycle was dropped by the old
  `r_mem_ready <= t_mem_issue & !ds_done` (r9999 does not gate it); (2)
  memq_empty in ALLOC_FOR_SERIALIZE deadlocked every serializing op; (3) the
  ported l1d logged size-masked store data where the checker (alpha_interp
  log_store, old nu_l1d) logs the source register.
- PRESCHK (r9999's inclusion / pd-pidx tracking / duplicate shadow check,
  trimmed of its history dumps) runs every 16K cycles under VERILATOR.
- results knob-on : the six alpha_*_test directed tests, pal/phase1_pal and
  pal/itb_test pass with the checker; PRESCHK 0 / 0 / 0 everywhere; the
  directed tests also pass under random memory latency (MEM_SEED 1-3,
  1-40 cycles); csmith_rtl seeds 1-100 give pass 90 / fail 1 / iss_fail 2 /
  skip 7, identical to knob-off (seed 49 is a misaligned pointer that both
  paths halt on; 56 / 67 are ISS-vs-host); seeds 101-300 knob-on : pass 171 /
  fail 1 / iss_fail 1 / skip 27, the fail (245) a `#pragma pack(1)` stl to a
  misaligned address that knob-off performs.  behaviour change : a misaligned
  access is now a fault (21264 UNALIGN, 2d) instead of nu_l1d's hardware
  unaligned access within 16 bytes, so packed-struct csmith seeds need the
  UNALIGN path (2d) before they pass again.
- performance (information only, knob-on vs off) : alpha_cosim_test IPC 0.106
  vs 0.108, alpha_fp_test 0.504 vs 0.513, alpha_stfwd_test 0.115 vs 0.118,
  alpha_ret_test 0.697 vs 0.873 - the mispredict-heavy test pays for the
  conservative mem-quiet restart (S4's color restart is the fix - it was
  not : see S4).

**status 2026-11-29 : step 2e S3 done - r9999's memory system is the only one.**
the R9999_MEM conditionals are resolved to the new design (exec, core,
core_l1d_l1i, rob.vh, machine.vh) and the old path is deleted : nu_l1d.sv,
l2_2way.sv, perfect_l1d.sv (the PERFECT_L1_CACHES L1D, old interface), the old
mem scheduler / data queue / mdq, the store-data channel ports, the old flush
sequencer, l1d_req_t / dq_t / mem_data_t and LG_MEM_DQ / LG_MDQ.  build : plain
`make axpcore` (VFLAGS still takes extra defines, e.g. +define+LSU_TRACE).
tlb.sv stayed (perfect_l1i still instantiated it) until 2026-12-25, when both
and mmu_cache.sv were deleted; l1i_2way keeps its unused
page-walk ports, tied off.  regression unchanged from S2 knob-on (directed,
PAL, PRESCHK clean, csmith 1-100 90 / 1 / 2 / 7).

**status 2026-11-29 : step 2c D side (DTB) + the D-stream traps done.**
- ev6_dxlate.sv replaces the l1d's identity placeholder (same registered
  timing) : physical hw_ld/st types and no-PAL runs bypass; mode = VPTE ?
  kernel : /a ? DTB_ALTMODE : IER_CM; non-canonical VA or a superpage outside
  kernel mode = ACV; M_CTL[SPE] superpages; DTB array 0 (DTB_TAG0 / PTE0 /
  IS0 / ASN0, DTB_IA / IAP - array 1 is never looked up, as in alpha_interp);
  miss, else ACV (read / write / write-check enables), else FOR / FOW.
- mem_req_t carries dx_phys / dx_vpte / dx_alt / dx_wrchk from the hw_ld/st
  type (decode imm[13:11]); every memory uop carries {opcode, Ra} in
  imm[10:0], kept per ROB entry with the l1d's {fo_w, fo_r, acv}.
- new causes ALPHA_UNALIGN / ALPHA_DTBM / ALPHA_DFAULT -> PAL UNALIGN 0x280,
  DTBM_SINGLE 0x300 (a VPTE miss : DTBM_DOUBLE_3 / _4 by I_CTL[VA_48]), DFAULT
  0x380.  entry writes VA, MM_STAT {opcode (hw_ld 3 / hw_st 7), FOW, FOR, ACV,
  WR}, EXC_SUM REG = Ra (a double miss leaves VA / MM_STAT alone); VA_FORM
  and IVA_FORM read back as alpha_interp computes them.  outside PAL these
  faults still halt the co-sim.
- checker : real DTB (dtb_identity off); loads to R31 are no-op prefetches in
  both (the l1d answers them before any fault check; the 21264 "may" fault
  them - a gap to revisit).  alpha_interp now logs a store after it succeeds
  (a store that traps was logged twice) and, in board mode, with its PA.
- toy PAL : DTB miss (identity + a read/write alias at 0x5xxxxxxx and a
  no-access alias at 0x6xxxxxxx), DFAULT and UNALIGN (count, record, skip)
  handlers in the 0x800 area; call_pal 0x97 (records) / 0x98 (DTB_IA).
- gate : pal/dtb_test (alias read / write, DFAULT load and store with exact
  MM_STAT 0x292 / 0x2d3 and VA, UNALIGN MM_STAT 0x280, DTB_IA refill) plus
  phase1_pal / itb_test, all with real data translation; mutation-checked
  (pa = va, no ACV : both caught).
- open (found 11-29, pre-existing) : the ES40 Linux lockstep (run_auto,
  tests.img) now diverges at ~3.26G records, at the PAL INTERRUPT vector,
  right after the golden takes a TB-miss excursion the ISS does not; the
  e464717 ISS (which passed 43/43 earlier the same day) fails identically,
  so it is golden wall-clock timing, not an ISS change.  excursions perturb
  the PALshadow registers - the skip needs to be made exact or avoided.

**status 2026-11-29 : step 2d, part 1 (FEN, interrupts) done.**
- FEN : decode marks the 21264 FP instructions (alpha_interp ev6_is_fp :
  0x14-0x17, 0x20-0x27, 0x31-0x37 but bsr, ftoit / ftois); with a PAL image
  and PCTX[FPE] clear the instruction becomes a folded FEN fault -> PAL 0x200.
  an FP instruction retiring clears EXC_SUM (alpha_interp clears it as each
  enabled FP instruction starts).
- interrupts : exec computes ISUM as alpha_interp ev6_isum (SIRR & IER
  <28:14>, ASTs for modes up to IER_CM gated by IER<13>, external EI<38:33>
  = 0 until there is a board); outside palmode a non-zero ISUM makes decode
  turn the next instruction into the IRQ uop -> PAL INTERRUPT 0x680 with
  EXC_ADDR at it.  ISUM reads back.  every way ISUM can rise today (SIRR /
  IER / PCTX / CM writes, hw_ret out of PAL) is a serializing hw_mtpr or
  hw_ret, so the RTL takes the interrupt at the same instruction as the ISS;
  board interrupts will need the checker to follow the RTL (as for ITB misses).
- toy PAL : FEN (count, set FPE, re-run) and INTERRUPT (count, record ISUM /
  EXC_ADDR, clear SIRR and ASTRR) handlers; call_pal 0x99 IER, 0x9a SIRR,
  0x9b FPE, 0x9c ASTER / ASTRR.
- gate : pal/intr_test (FEN taken once, FP result right; SIR[1] taken once
  at the instruction after the CALL_PAL, ISUM 0x8000; kernel AST, ISUM 0x8);
  mutation-checked (no interrupt, no FEN : both caught).
- MCHK : none - no RAS machine checks, by design.  one an OS uses for
  probing would be needed, but none does on this path : ES40-Emu never
  raises one, and Linux on Tsunami reads all-ones from an empty PCI slot
  (its mcheck probe is under the never-defined NXM_MACHINE_CHECKS_ON_TSUNAMI);
  re-check for VMS.  not yet : HW_INT_CLR sources.

**status 2026-11-29 : step 2d, part 2 (FP arithmetic traps) done.**
- alpha_fp.sv : alpha_fpu / alpha_fdiv report the exceptions (fx = {IOV,
  INE, UNF, OVF, DZE, INV}, as softfloat raises them : underflow = tiny after
  rounding, from a full-precision unbounded-exponent check in
  alpha_fp_round) and take ev6 / dnz inputs for the 21264 rules of
  alpha_interp's board mode : a denormal operand reads as zero under
  FPCR[DNZ] or traps INV unmaskably (fx_unm), an underflowing or denormal
  result is a signed zero, cvttq gives 0 for NaN / inf and wraps out of
  range (IOV, INE).  ev6 = 0 leaves every result as before.
- fpu_tb checks result + fx + fx_unm against the alpha_interp formulas
  (transcribed) with ev6 / dnz random, plus a near-smallest-normal operand
  generator for the tininess edge; the S golden now follows the STS bit map
  (c4d2db1).  default sweep : 0 mismatches, 41.6M flag checks, every flag
  seen; mutation-checked (tininess before rounding T and S, unbounded round
  bit, DZE, the cvttq -2^63 exemption, DNZ).
- FP compares (exec, FCMP) : DNZ and INV (signalling NaN; any NaN for lt /
  le; cmptun's Fa-first short-circuit) in board mode.  mt_fpcr keeps <63:48>
  with SUM = OR of <57:52>.
- trap decision at retire (core, alpha_interp ev6_fp_check) : the flags
  ride the completion into the ROB with the qualifiers {/S, /I, /U-/V} and
  Fc from decode; trap = enabled exceptions (/S : less FPCR's disables), an
  unmasked INV, or any exception whose FPCR status bit is clear.  the
  instruction RETIRES (Fc written) and the core then takes the exception
  path to PAL ARITH 0x600 with EXC_ADDR at it and EXC_SUM {SET_x <47:42>
  sign-extended, trap bits <6:1>, REG, SWC}.  the checker does not step on
  that entry (the ISS trapped inside the retired step).
- toy PAL : ARITH handler (count, record EXC_SUM, set the FPCR status bits
  it reports, return past the instruction; uses $f30).
- gate : pal/arith_test (inexact once then not, overflow twice, DZE,
  mult/su underflow suppressed by UNFD to a status-only trap and flushed,
  denormal input INV until DNZ, cvttq/svc IOV, cmptlt NaN INV) with exact
  EXC_SUMs under the checker; mutation-checked (no trap, no status trap,
  FPU not in 21264 mode, /S ignoring the disables).

**status 2026-11-29 : step 2d, part 3 (integer /V overflow traps) done.**
- alpha_interp (board mode) : addl/v addq/v subl/v subq/v mull/v mulq/v
  write Rc, then on signed overflow take ARITH with EXC_SUM = IOV <6> |
  integer destination <7> | REG = Rc and nothing else - the 21264 behaviour
  as ES40-Emu reports it.  outside board mode they stay plain ops.
- RTL : decode marks the /V forms (ovf_trap, never the cheap second pipe);
  the port-1 ALU flags longword (bit 31) / quadword (bit 63) add / sub
  overflow from the adder; the multiplier sign-extends mull operands from
  bit 31 (the kept low 32 bits do not change) so its product is exact, and
  flags mull/v (product <63:31> not uniform) and mulq/v (high half not the
  sign of the low).  the flag rides the completion into the ROB and the
  retire-time ARITH path of part 2 takes it with that EXC_SUM.
- toy PAL : the ARITH handler only touches FPCR when the trap reports
  SET_x bits; a FEN taken from inside the handler (FP still disabled after
  an integer trap) clobbered its shadow registers and hung the run - ISS
  and RTL alike, so no checker mismatch, just no end.
- gate : pal/iov_test (each /V op at an overflowing and a non-overflowing
  boundary pair, a literal operand) with exact Rc and EXC_SUM under the
  checker; mutation-checked (no ALU flag, no multiplier flag, longword
  checked at bit 63, mull/v checked as a quad).

**status 2026-11-29 : step 2e S5 (uncached I/O space) done.**
- no new mechanism : the uncached path is r9999's, ported in S1 (an
  uncached load waits for the ROB head - BLK_UNCACHEABLE at port 2 or
  held at the MQ head; a store is its post-retire commit; the L2's
  UNCACHE_LOAD / UNCACHE_STORE evict an aliasing line first).  the L1D
  already took cacheability from alpha_pa_cached (PA<43>); with PA_WIDTH
  32 that bit did not exist.
- two widths (dsheffie 11-29 : DRAM is ~256 MB, so 44-bit tags buy
  nothing) : PA_WIDTH 32 is the cached PA the L1I / L1D / L2 tags cover;
  IO_PA_WIDTH 44 is carried only where an uncached op needs it (the DTB
  output, the L1D request register and store-buffer PA, an I/O high-bits
  register in the L2 driven on the port only by its uncached op, the
  memory FIFO and port).  a cached PA above 4 GB aliases into DRAM (real
  Tsunami : NXM, not modelled).
- with tags only 32 bits wide an I/O address can match a DRAM line's tag.
  two fixes : an uncached op never counts as an L1D hit (t_hit_cache &
  r_req.cached - otherwise an I/O store wrote the DRAM line; new with
  the narrow tags : with full-PA tags, as in r9999, a tag match is a
  true alias and the alias-evict arm handles it), and the store-buffer match compares the full PA.  the L1D / L2
  "uncached hits a resident line" alias-evict arms (r9999 : the same PA
  cached and uncached) can never fire for a true alias on Alpha, and now
  fire only on such low-bit matches : a correct writeback + invalidate.
- core_l1d_l1i exports mem_req_uncached (through the memory FIFO), as
  r9999 hands it to the SoC; the harness aborts unless it equals PA<43>
  (fills and writebacks never go to I/O space).
- harness (--palcode) : a test device at PA 1 << 43 (top.cc uc_dev_t) :
  256 bytes of scratch and a read counter at +0x100.  the RTL (memory
  port beats) and the checker (board_t) each own one, and their access
  logs (beat, load / store, byte enables, data) must agree at the end.
  I/O stores never write the L1D array, so (as in r9999) they are not in
  the per-store wr_log queue; the logs check them.
- no machine check (bus errors are not modelled); the r9999 mem_rsp_bad
  plumbing stays, tied off, as the attach point if an OS ever needs one.
- toy PAL maps VA 0x7xxxxxxx to the device through the DTB.
- gate : pal/uc_test (quad / long / BWX word and byte, ldq_u / stq_u
  read-modify-write, store then load back to back, byte merge, counter
  read exactly once, counter loads under late-resolving unpredictable
  branches, hw_ldq_p / hw_stq_p at the PA, a DRAM line sharing the
  device's PA<31:0> kept and not forwarded to); mutation-checked (I/O
  space cached; uncached loads not held for the ROB head; full-beat byte
  enables on an uncached store; the t_hit_cache cacheability gate
  removed : all caught).

**status 2026-11-29 : step 2e S4, part 1 (color-based restart) done.**
- DRAIN now waits only for the color the restart flips to
  (mem_color_busy[!restart_color] | exec mem_color_pending[!restart_color]),
  as r9999 main; RESTART_MEM_QUIET keeps the old wait as a debug knob.
  dead memory ops of the current color stay in flight : their answers are
  dropped as stale (l1d w_rsp_stale) and a queued one is dropped at the
  MQ head.  the plumbing all came with the S1 port.
- bug (axpcore only) : r_rob_inflight was cleared on reset alone, so a dead
  load answered after the flip (stale, dropped) left its bit set while the
  restart's ROB clear zeroed r_rob_is_mem - the next DRAIN waited on a
  phantom non-memory op forever.  cleared on t_clr_rob now, as r9999.
- debug : [DRAINWAIT] (r9999) names what a 100K-cycle DRAIN waits on;
  [STALE] counts answers dropped as stale at the end of a run.
- gate : pal/restart_test (both sides of a late-resolving unpredictable
  branch load a random line of a 2 MB table, so wrong-path misses outlive
  the restart; ~440 stale answers per run) and every existing test; the
  directed tests also under random memory latency (MEM_SEED 1-3, 1-40).
  mutation : the l1d stale filter removed -> restart_test hangs (a stale
  answer clears a reused ROB slot); the default 4-cycle memory latency
  hid it everywhere else.  removing the MQ-head stale drop survives : a
  stale cached load executing is harmless (its answer is still dropped),
  and dead uncached loads are held in the LSU, never queued.
- performance : restart cost was not the gap to the old memory system.
  alpha_ret_test 0.697 -> 0.708 IPC (old path 0.873); average fault to
  restart 7.6 -> 6.6 cycles, median 4 either way.  the remaining gap is
  elsewhere in the r9999 LSU / l1d path (to be found).
- IMB (decision dsheffie 11-29) : stays the FENCEI path (L1D write-back,
  then the L1I flush) with L2_IFILL_PROBE off.  an L1I-only IMB needs L1I
  fills to see dirty L1D lines (the probe); revisit when the SRM
  decompressor runs on the RTL (2f).

**status 2026-11-30 : step 2f, part 1 (ES40 platform behind the RTL) done.**
the core is RTL, the platform is C++ : es40_board_t (the board alpha_iss
boots SRM + Linux on) is linked into the simulator, now named axpcore (was
rv64_core).
- `--es40 true` (with --palcode) puts the board on the uncached port in
  place of the uc_dev_t test device.  one board, owned by the RTL : each
  uncached beat becomes one device access, offset and size from its byte
  enables (loads carry them too, so side-effecting reads - UART RBR, 8259 -
  see their real width; anything not one aligned 1/2/4/8-byte access aborts).
- the checker models no devices (replay_board_t) : its device reads return
  the RTL's read values in order (uncached loads wait for the ROB head, so
  the RTL's reads are in program order and land before the checker retires
  them) and must name the same PA and size; device writes are matched in
  order (the RTL's land after retirement).  end of run : nothing unmatched.
- the board's CPU view (g_plat_s) : time = RTL cycle (now_ns = 2 x cycle),
  the interrupt lines (driven into the core in part 2), pc for diagnostics.
  no DMA : the board has no bus-master engine (a start is unmodelled).
- toy PAL call_pal 0x9d : M_CTL <- a0 (D-stream superpages).
- gate : pal/es40_test (kernel SP1 superpage as Linux uses it; COM1 output
  by LSR polling with BWX byte accesses, Cchip CSC, RTC status A, 8259 mask
  - 17 device reads, 15 writes matched); mutation-checked (replayed read
  value and RTL write value corrupted : both caught).

**status 2026-11-30 : step 2f, part 2 (board interrupts into the RTL) done.**
- the board runs on RTL cycles : top.cc sets g_plat_s.icnt and calls
  board_tick every cycle (interval timer at the RTC's periodic rate).
- its irq_h<5:0> (g_plat_s.eir, from cpu_irq) drive a new RTL input,
  alpha_eir (core_l1d_l1i -> core -> exec), into ISUM EI<38:33> under IER;
  alpha_irq follows, so decode inserts the IRQ uop as for SIRR / AST.
- the checker's own eir stays 0 : when the RTL takes ALPHA_INTERRUPT it takes
  the same trap (alpha_force_trap PAL_INTERRUPT, as for ITB misses), and on
  hw_mfpr ISUM it accepts the RTL's EI<38:33> (did_isum / isum_ra); every
  other ISUM bit must still match.  HW_INT_CLR has nothing to clear for EI
  (levels; the sources clear at the Cchip / devices).
- toy PAL interrupt handler masks the EI lines it took in IER (levels it
  cannot clear); the test clears the source and re-enables.
- gate : pal/es40_irq_test (interval timer -> MISC ITINTR -> irq_h<2> ->
  ISUM<35>; two interrupts, the second one RTC period after the first,
  ITINTR cleared by a W1C MISC store through SP1).
- next : the ES40 reset path (SRM ROM, flash / toy / dpr, dqa0, console
  input) on the RTL.

**status 2026-11-30 : step 3 (SRM from reset on the RTL) in progress.**
- pal/srom_stub.S stands in for the SROM : the RTL resets in PALmode at it
  (load_reset_palmode; I_CTL 0x502086 by load_i_ctl) and the checker runs
  the same instructions, so both enter the console with alpha_iss boot_srm's
  state : PAL_BASE 0x900000, M_CTL SMC, PCTX FPE, DTB0/1 VA 0 -> PA 0 GH 3
  (PTE 0xff61), pc 0x900000 in PALmode.  only PALshadow r7 (the jump
  target) is left non-zero.
- axpcore --srm (with --es40 true, -f / --palcode pal/srom_stub) loads the
  console into both memories (es40_load_srm_rom / _flash, shared with
  alpha_iss) and takes --flash --toy --dpr --dqa0 --console-input
  --console-prompt for the board; the checker's RAM is the board's 256MB.
- ISS reference points (standalone, icnt) : first COM1 output ~1.05G,
  "testing memory" ~1.5G, P00>>> < 10G.  the RTL runs ~240K insn/s with the
  checker (426K insn/s once past the decompressor) : P00>>> from reset is
  ~6-8h, run directly; the ISS -> RTL checkpoint comes before Linux.
- 1.2G from reset clean (after RC / RS) : PALcode banner, console start,
  PCI probe (Pchip 0 no devsel, as the ISS), 2636 device reads / 1270
  writes matched.  a --maxicnt stop leaves in-flight stores, so its
  end-of-run memdiffs are expected (a passing test stopped early shows the
  same); every RTL store is still checked against the checker as it lands.
- first divergence (90.66M) : SRM PAL runs rc r31 after its I_CTL writes;
  the RTL had no RC / RS.  dsheffie 11-30 : model intr_flag precisely.
  ARM 4.12 : Ra <- intr_flag, then 0 (rc) / 1 (rs); REI clearing it is PAL's
  job on the 21264; LDx_L / STx_C leave it alone (the ARM leaves that
  UNPREDICTABLE); 0 at reset (the HRM init code clears it with rc).  RTL :
  RCRS uop, serializing (a read-modify-write), exec r_intr_flag; ISS :
  alpha_state_t intr_flag.  intr_test covers it, incl. wrong-path rs / rc
  (a non-serializing mutant is caught).

### phase 3 - FPGA platform + Linux on silicon
- SoC shell for the ES40 devices (as henry : PL device models where
  timing needs them, ARM-side otherwise), console over the ARM, disk
  image for the root filesystem
- exit : Linux boots to a shell on the Ultra96

### phase 4 - AlphaBIOS, then Linux under AlphaBIOS
- SRM `arc` -> AlphaBIOS (the path ES40-Emu already takes); booting it
  exercises the firmware's own NT-style PAL; the board model grows what
  AlphaBIOS probes (flash, NVRAM, keyboard, VGA, PCI scan)
- exit : AlphaBIOS setup screen, then Linux booted from it, ISS then RTL

### phase 5 - Windows NT 4.0, then FX!32
- the ES40-Emu NT 4.0 SP6a install (~/alpha-fw/es40/run/img/nt4.img) is
  the test image; OSLOADER loads A221264.PAL and swppal's to it
- then FX!32 running x86 Win32 binaries (exercises IMB + self-modifying
  code through the translator)
- exit : FX!32 runs an x86 app, ISS then silicon

### phase 6 (bonus) - OpenVMS
- SRM's VMS PAL (4 modes, CHMx, VMS IPL model, queue-op PALcalls) and
  VAX FP (opcode 0x15 F/G/D - the FPU is IEEE-only today)
- exit : VMS boots to a login

## validation strategy throughout
- ISS-first for every phase; RTL in lockstep against it; the ISS
  against ES40-Emu on the same ROM / disk
- the ISS's printk-buffer dump (OSBOOT.md) stays the earliest signal
- formal : extend the decode proof - hw_* opcodes decode to OPCDEC
  when PALmode=0, as the zero-register invariant was proved

---

## appendix A : phase-1 record (EV4-flavored, to be converted in phase 0)

**ISS PALmode, EV4 encodings - DONE (Aug 2026)**
- alpha_state_t grew: pal_loaded, palmode, ipr[64] (IPR_* enum in
  alpha_interp.hh); enter_pal() helper does the save-EXC_ADDR /
  set-palmode / redirect dance
- the five reserved PAL opcodes execute (OPCDEC if not palmode):
  0x19 hw_mfpr, 0x1d hw_mtpr, 0x1b hw_ldq, 0x1f hw_stq, 0x1e hw_rei.
  hw_rei restores pc from EXC_ADDR, palmode from EXC_ADDR<0>
- CALL_PAL vectors when pal_loaded (func<7> -> region, func<5:0> ->
  64B slot); OPCDEC/unimplemented ops vector to PAL_OPCDEC.  without a
  PAL image every path is byte-for-byte the old behavior
- alpha_iss: `-p/--palcode <elf>` loads the image; PAL_BASE = e_entry
  (the PT_LOAD vaddr is 0 since it covers the ELF headers - use the
  entry, not the segment base)
- pal/: pal_macros.h (hw_* as .long, IPR/offset .equ constants),
  toy_pal.S (reset/OPCDEC/pal_add-0x91/pal_memtest-0x92), phase1_test.c
- exit criteria MET: phase1_test built -DPAL_MODE=1 (results via PAL)
  vs =0 (native) produce byte-identical output; all existing tests +
  RTL cosim + csmith unchanged (pal_loaded defaults false)

**phase-1 gotchas (paid for, recorded):**
- this binutils gates the named hw_* mnemonics off entirely - emit the
  reserved PAL opcodes as .long; objdump still prints pal19/1b/1d/1e/1f
- gas-alpha reserves `.set` for mode directives (noat/reorder) - use
  `.equ NAME, val` for symbol constants
- **0xb0 (htif) stays inline even under PAL dispatch** - it's the
  substrate's own console/co-sim transport (the manual's putc console
  service), not a guest-visible PAL call
- **PAL must save/restore every guest register it touches** through
  PAL_TEMP - the first toy OPCDEC handler clobbered r1 and corrupted
  the guest's .text via a mis-based store; the ISS modeled the clobber
  faithfully and the corruption pointed straight at the bug

build the toy PAL + test (EV6 encodings since phase 0; the pal_native
control is the same file with -DPAL_MODE=0 and must match byte for byte):
```
alpha-linux-gnu-gcc-10 -c -x assembler-with-cpp -Ipal pal/toy_pal.S -o pal/toy_pal.o
alpha-linux-gnu-ld -Ttext=0x10000 pal/toy_pal.o -o pal/toy_pal
AF="-mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles -static -Wl,-Ttext-segment=0x20000000"
alpha-linux-gnu-gcc-10 $AF -DPAL_MODE=1 tests/alpha_start.S pal/phase1_test.c -o pal/phase1_pal
./alpha_iss -f pal/phase1_pal -p pal/toy_pal
# RTL with the checker (phase 2) :
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/itb_test.c -o pal/itb_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/dtb_test.c -o pal/dtb_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/intr_test.c -o pal/intr_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/arith_test.c -o pal/arith_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/iov_test.c -o pal/iov_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/uc_test.c -o pal/uc_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/restart_test.c -o pal/restart_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/es40_test.c -o pal/es40_test
alpha-linux-gnu-gcc-10 $AF tests/alpha_start.S pal/es40_irq_test.c -o pal/es40_irq_test
./axpcore -f pal/phase1_pal --palcode pal/toy_pal
./axpcore -f pal/itb_test --palcode pal/toy_pal
./axpcore -f pal/dtb_test --palcode pal/toy_pal
./axpcore -f pal/intr_test --palcode pal/toy_pal
./axpcore -f pal/arith_test --palcode pal/toy_pal
./axpcore -f pal/iov_test --palcode pal/toy_pal
./axpcore -f pal/uc_test --palcode pal/toy_pal
./axpcore -f pal/restart_test --palcode pal/toy_pal
./axpcore -f pal/es40_test --palcode pal/toy_pal --es40 true
./axpcore -f pal/es40_irq_test --palcode pal/toy_pal --es40 true
```


## appendix B : EV4 (21064) manual distillation

Kept for the general PALcode model; the 21164 HRM supersedes the
chip-specific parts (entry map, encodings, IPRs).

### what the EV4 manual pins down

**PALmode environment** (manual 1.2, table 1-1) - three properties:
1. I-stream memory mapping disabled (PAL fetches physically)
2. interrupts disabled
3. five reserved opcodes enabled (physical ld/st, IPR moves, return
   to native mode).  executing them outside PALmode = OPCDEC fault.

**Invocation** (2.1) : on any invoking event the chip (1) drains the
pipeline, (2) saves current PC in EXC_ADDR, (3) dispatches to
PAL_BASE + fixed offset, entering PALmode.  events: reset, machine
check, arithmetic trap, interrupts, TB miss / MM faults, unaligned,
OPCDEC, FEN, CALL_PAL.

**EV4-family entry-point map** (2.2.1, figure 2-1 - we adopt this
verbatim as axpcore's map):

| offset | entry                              |
|--------|------------------------------------|
| 0x0000 | reset                              |
| 0x0020 | machine check                      |
| 0x0060 | arithmetic exception               |
| 0x00E0 | interrupts                         |
| 0x01E0 | D-stream errors (MM faults)        |
| 0x03E0 | ITB miss                           |
| 0x07E0 | I-stream access violation          |
| 0x08E0 | DTB miss (native mode)             |
| 0x09E0 | DTB miss (PALmode)                 |
| 0x11E0 | unaligned                          |
| 0x13E0 | reserved/privileged opcode (OPCDEC)|
| 0x17E0 | floating-point (FEN)               |
| 0x2000 | privileged CALL_PAL region         |
| 0x3000 | unprivileged CALL_PAL region       |

**CALL_PAL vectoring** (2.3/2.4) : opcode 0 + 26-bit function; bit 7
of the function = unprivileged.  64 privileged + 64 unprivileged
functions, 64-byte slots :
`entry = PAL_BASE + (func<7> ? 0x3000 : 0x2000) + (func<5:0> << 6)`.
privileged CALL_PAL from user mode -> OPCDEC entry.  >128 functions
overflow into the OPCDEC handler by convention.

**The five reserved PAL opcodes - CONFIRMED against the real 21064
HRM** (Digital Semiconductor 21064/21064A HRM, section 2.11.1 table
2-5 + section 4.8; text extracted from the bitsavers/open-watcom
scan).  axpcore's opcode assignments are the real chip's, verbatim:

| opcode | mnemonic | 21064 operation |
|--------|----------|-----------------|
| 0x19 (PAL19) | HW_MFPR | Ra <- IPR[index] ; **Ra and Rb must be identical** |
| 0x1B (PAL1B) | HW_LD | Ra <- mem[Rb + sext(disp)] |
| 0x1D (PAL1D) | HW_MTPR | IPR[index] <- Ra (=Rb) |
| 0x1E (PAL1E) | HW_REI | VPC <- EXC_ADDR & ~3 ; PALmode <- EXC_ADDR<0> |
| 0x1F (PAL1F) | HW_ST | mem[Rb + sext(disp)] <- Ra |

these produce OPCDEC outside PALmode - matches our gate exactly.
field layouts we now follow (section 4.8, tables 4-6/4-8/4-9):
- **HW_MFPR/HW_MTPR** : Ra[25:21], Rb[20:16] (must equal Ra), then
  box-routing (PAL/ABX/IBX) + INDEX low bits.  axpcore keeps a FLAT
  chip-private IPR index (the real chip's box-routing is per-chip
  anyway - decision 4) and sets Rb=Ra for encode-correctness.
- **HW_LD/HW_ST** : Ra[25:21] data, Rb[20:16] base, control H/L/W
  [15:13], **Q bit [12]** (1=quadword/0=longword), **12-bit signed
  disp [11:0]**; ea = (Rb + sext(disp)) & ~(Q?7:3) (natural align).
  axpcore now implements exactly this (was a 16-bit-disp shortcut).
- **HW_REI** : bits[15:14] = branch-prediction hint; bit[15] set pops
  the JSR return stack.  VPC/PALmode from EXC_ADDR as above.

bonus: the same opcode grid (table 2-4) confirms the VAX FP groups
FLTV=0x15 / FLTI=0x16 / FLTL=0x17 for the eventual FPU port.

sources : Digital Semiconductor Alpha 21064/21064A HRM
(open-watcom.github.io/.../21064_64a_hrm.pdf) ; PALcode System Design
Guide (archive.org dec-palcode_dsgn_gde, our in-repo pdf).

**The real 21064 IPR set** (HRM chapter 5 + access table 4-7).  MFPR/
MTPR select an IPR by a box bit (PAL / ABX=Abox / IBX=Ibox) plus an
INDEX; axpcore keeps a flat chip-private index instead.  the full
list, and what we actually need :

Ibox (IBX) : EXC_ADDR(4), PS(9), PAL_BASE(11) - we already have these;
EXC_SUM(10) arith-trap summary, SIRR(13)/HIRR(12)/ASTRR(14) interrupt
requests + HIER(16)/SIER(17)/ASTER(18) enables (phase 5); TB_TAG(0)/
ITB_PTE(1)/ITB_PTE_TEMP(3) ITB fill + ITBZAP(6)/ITBASM(7)/ITBIS(8)
invalidates (phase 4); ICCSR(2) icache+perf, SL_RCV(5)/SL_CLR(19)/
SL_XMIT(22) console UART (our htif subs).

Abox (ABX) : DTB_PTE(2)/DTB_PTE_TEMP(3) DTB fill, MM_CSR(4) fault
status (opcode/RW/type), VA(5) fault address, TB_CTL(0) page-size,
DTBZAP(6)/DTBASM(7)/DTBIS(8) invalidates (all phase 4); CC(16)/
CC_CTL(17) cycle counter (RPCC backing - maps to our icnt);
ALT_MODE(15) HW_LD/ST access mode; ABOX_CTL(14)/BIU_CTL(18) +
BIU_ADDR/BIU_STAT/DC_STAT/FILL_ADDR/FILL_SYNDROME/BC_TAG (chip glue /
machine-check only); FLUSH_IC(21)/FLUSH_IC_ASM(23) icache flush (our
FENCEI subs).

PAL : PAL_TEMP[31:0] (INDEX 31-0) - 32 scratch registers, the handler
working set.  Lock registers (5.5) back LDx_L/STx_C - already modeled
(lock_valid/lock_addr in ISS, r_link_reg in RTL).

**IPR-design correction found here** : the 21064 has NO PTBR, NO
VPTPTR, NO WHAMI IPR.  page-table base + virtual-page-table pointer
are SOFTWARE conventions kept in PAL_TEMP by the OSF PALcode (TB fill
is pure PAL software: physical HW_LD the PTE, then write TB_TAG +
xTB_PTE); WHAMI is a system/chip-specific value, not a 21064 IPR.
axpcore's phase-1 enum invented PTBR/VPTPTR/WHAMI - **drop them in
phase 4** and let PAL park those values in PAL_TEMP, matching real
OSF PAL.

**IPRs** (2.7) : reached only from PALmode via the reserved opcodes,
plus PAL_TEMP scratch registers.  the manual's issue-rule chapter
(2.5/2.6, the pvc tool) exists because real chips had *uninterlocked*
n-cycle IPR hazards - **axpcore explicitly opts out: our hw_mtpr/
hw_mfpr will be serializing/interlocked ops through the existing
serialize machinery, so EBSDK-style wait-cycle rules and pvc do not
apply to us.**  (slow is fine; PAL paths are rare.)

**Boot pearl** (4.8.2) : the EBSDK "physical mode" trick - identity
mapping without page tables by fabricating a PTE on every TB miss:
PFN = VA >> 13, KRE/KWE/URE/UWE set, **GH=3 (512-page granularity
hint)**, ASM set, valid.  our tlb.sv already supports 4 page sizes,
which maps directly onto GH - so pre-VM bring-up needs no walker and
no page tables at all.

**Console services** (4.9/4.10) : EBSDK PAL carries jtopal / ldqp /
stqp / putc / rd_impure / wr_int.  our htif monitor path substitutes
for the serial port initially.

## TLB substrate: 21164 ITB/DTB, starting from r9999 `tlb.sv` (2026-11-28)

*Written for the 21164 target (superseded the same day by the 21264 decision above). The design and `ev5_tb.sv` carry
over; 21264 deltas : 128 entries, round-robin, 8-bit ASN, EV6 PTE formats, write-only PTEs (no readback), explicit
ITB_TAG write, dual DTB copies.*

Sources: Alpha 21164 HRM EC-QAEQD-TE (Jul 1996; local ~/alpha-fw/docs/21164_hrm.pdf) section 2.1.1.4, 2.1.4.1, 5.1.1-5.1.7,
5.2.1-5.2.13; Alpha Architecture Ref Manual section 11 (PTE GH); PAL maps of NT A221164/A221264 and 164LX SRM OSF+VMS
PALs (~/alpha-fw/nt4/pal/SUBSTRATE_*.md, ~/alpha-fw/164lx/unpack/README.md).

**Size is not architectural.** No PAL we run indexes an entry. The 21164 itself: ITB 48-entry, DTB 64-entry (dual read
ported), both fully associative, not-last-used (NLU) replacement. Keep `N_TLB_ENTRIES` a knob; start at 48 (r9999's
characterised CAM) with the micro-TLB plan in front.

**Keep from r9999 `tlb.sv`:** fully-assoc CAM + `r_tlb_written` valid bits; `find_lowest_set_bit` hit select (also makes
the HRM-sanctioned VMS case "same VA in two DTB entries with identical data" harmless); registered outputs; `active=0`
bypass path (becomes superpage); ASID|G match -> ASN|ASM; fixed-slice PageMask mux -> GH; separate I and D instances
(henry's duplicate JTLB becomes the architecture, no shared table to keep coherent).

**Delete:** even/odd page pair (pfn1/v1/d1/c1 + odd select: half the PTE storage, one mux off the crit path); TLBR/TLBP
readback/probe; MIPS Random/Wired index. 8 KB base page (offset va[12:0]).

**Entry contents (HRM write formats):**
- ITB (Fig 5-2): VA<42:13> tag, ASN<6:0>, ASM, GH<1:0>, KRE ERE SRE URE, PFN<39:13>. No FOE, no write enables: FOE and
  execute-protection beyond the 4 read enables are PALcode's job (it simply doesn't fill / takes IACCVIO).
- DTB (Fig 5-30): VA<42:13> tag, ASN<6:0>, ASM, GH<1:0>, FOR FOW, KRE ERE SRE URE, KWE EWE SWE UWE, PFN<39:13>.
  PTE valid bit is NOT stored.
- ASN is 7 bits (MAX_ASN=127) on both, from ITB_ASN<10:4> / DTB_ASN<63:57>.

**Fill protocol (NLU pointer, hardware-chosen slot):**
- ITB: hardware latches ITB_TAG = faulting VA<42:13> on ITBMISS/IACCVIO (ITB_TAG is write-only, PAL never writes it on
  21164). `HW_MTPR ITB_PTE` writes tag+PTE atomically into the NLU slot and bumps the pointer.
- DTB: `HW_MTPR DTB_PTE` goes to a holding register; `HW_MTPR DTB_TAG` writes tag+held PTE into the NLU slot and bumps.
- Copy exact: one pointer per TB, incremented by every `ITB_PTE` / `DTB_TAG` write (and by `*_PTE` reads), reset to entry 0
  by `*_IA` and chip reset (which also clears valid bits). HRM calls it not-last-used; its observable behaviour is the
  pointer described here, so that is what we build.

**Invalidates (all match-based, no index):**
- `*_IA`: clear every valid bit (+ reset pointer).
- `*_IAP`: clear valid where ASM==0.
- `*_IS`: invalidate the entry whose VA matches IS<42:13> AND (ASN == current ITB_ASN/DTB_ASN OR ASM). That is exactly a
  normal lookup with the IS value as VA -> reuse the CAM search port, write 0 into the hit's valid bit.
  HRM note: DTB_IS takes effect before the Ibox trap point; aborted only on ITB miss, PC mispredict, or user mode.

**Readback: COPY EXACT, slow path OK (dsheffie 11-28: "copy back can be very slow if need be").** Read `*_PTE`
-> copy the entry at the pointer into `*_PTE_TEMP`, return 0, bump the pointer; read `*_PTE_TEMP` -> the data, in the
HRM read format (ITB Fig 5-3 with GHD<2:0> thermometer at <31:29>; DTB Fig 5-31). Only NT EV5 CALL_PAL 0x31 uses it,
so it can be multi-cycle: the HW_MFPR holds (IPR reads already serialize in PALmode) while a registered, pipelined
N:1 mux (or a 1-entry-per-cycle walk) produces the entry. Keep it off the lookup path entirely.

**GH (large pages): COPY EXACT (dsheffie 11-28: "may" behaviour is often assumed by software).** ARM says hardware MAY
map a whole GH block with one entry; the 21164/21264 do, so we do too: every entry honours GH<1:0> (8K/64K/512K/4M =
mask 3-bit VA groups <15:13>,<18:16>,<21:19> in tag compare and pass them from VA into PA), via the r9999 pagemask
fixed-slice mux (4 sizes instead of 7). Consequence kept exact: `*_IS` of any VA in a GH block drops the whole block.

**Superpages (bypass, kernel mode only):**
- ICSR SPE<1> / MCSR SP<1>: VA<42:41>=2 -> PA<39:13>=VA<39:13> (VA<40> ignored). OSF/VMS.
- ICSR SPE<0> / MCSR SP<0> ("NT mode"): VA<42:30>=0x1FFE -> PA<39:30>=0, PA<29:13>=VA<29:13>. NT; the HRM says 21164-Pn
  must always have SP<0> set.

**Faults:** 43-bit VA; a non-sign-extended VA sets MM_STAT BAD_VA (+ACV). MM_STAT{WR,ACV,FOR,FOW,DTB_MISS,BAD_VA,RA,
OPCODE}, VA and VA_FORM lock on a fault and unlock when the VA register is read (the `hw_mfpr zero,VA` in every NT
refill path). Mode for the protection check = DTB_CM, or ALT_MODE for `/a` HW_LD/ST.
