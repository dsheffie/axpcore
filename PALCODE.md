# PALcode + OS support for axpcore : phased plan

## goal

Run real Alpha system software, unmodified, on axpcore (ISS and RTL):
1. **Linux** (source access, the debug vehicle) on the OSF/1 PALcode
2. **Linux under AlphaBIOS**, the stepping stone to NT
3. **Windows NT 4.0 + FX!32**, using the NT PALcode the firmware supplies
4. *bonus* : **OpenVMS**

## the key decision : axpcore is a 21164A at the PAL boundary

Alpha PALcode is chip-specific : it is written against one chip's
hw_mfpr/hw_mtpr/hw_ld/hw_st encodings, IPR map, PAL entry offsets and
TB-fill interface.  NT on Alpha does not ship PALcode - the platform
firmware (AlphaBIOS / ARC) supplies it, built for that board's CPU.
So to run firmware-supplied PAL unmodified, axpcore must implement a
real chip's PAL substrate exactly.  **Target : 21164A (EV56)** - the
21164 substrate (EV5) with BWX, which the core and toolchain already
assume (implver already reports the EV5 family).

This **replaces** the phase-1 design decisions (EV4 entry map, EV4
hw_* encodings, a chip-private flat IPR numbering).  One substrate
serves every OS : Linux runs Digital's EB164 OSF PALcode, AlphaBIOS/NT
run their own 21164 PAL, VMS runs the SRM console's PAL.  We do not
write our own PAL.

Source of truth : the **Alpha 21164 / 21164A Hardware Reference
Manual** (acquire - not yet in repo) for the substrate; the Alpha ARM
for PALcode-visible architecture; the in-repo PALcode System Design
Guide (EV4-era, see appendix) for the general model.  Items below
marked *(verify)* are from memory and must be checked against the
21164 HRM before implementation.

## what the 21164 substrate needs (both ISS and RTL)

- PALmode : physical I-fetch, interrupts off, the five hw_* opcodes
  enabled (OPCDEC outside PALmode).  EV5 encodings of hw_mfpr/hw_mtpr
  (IPR number field) and hw_ld/hw_st (physical / alternate-mode /
  virtual-PTE / lock / check variants) *(verify field layouts)*
- EV5 PAL entry-offset map and CALL_PAL dispatch *(verify)*
- the EV5 IPR set : ITB_TAG/ITB_PTE/ITB_ASN/ITB_IA/ITB_IS, DTB_TAG/
  DTB_PTE/DTB_ASN/DTB_IA/DTB_IS, MM_STAT, VA, VA_FORM / IVA_FORM,
  MVPTBR / IVPTBR, EXC_ADDR, EXC_SUM, EXC_MASK, PAL_BASE, ICM/DTB_CM
  (current mode), ALT_MODE, ICSR, IPLR, INTID, ASTRR/ASTER, SIRR,
  HWINT_CLR, ISR, PAL_TEMP[0..23], cycle counter, performance
  counters, cache-control / machine-check IPRs *(verify list)*
- **PAL shadow registers** : 8 GPRs swapped in while in PALmode when
  ICSR enables them *(verify which)* - RTL : extra arch-register names
  in the RAT, selected by PALmode
- TBs filled by PAL software (48-entry ITB, 64-entry DTB on the real
  chip; victim choice is hardware's, so smaller TBs are invisible to
  PAL), granularity hints, ASNs.  **delete mmu.sv/mmu_cache.sv** (the
  RISC-V sv39 hardware walker - also recovers area)
- **8 KB pages** : mostly a TB / xlate change (tlb.sv page sizes, the
  ISS xlate) *once the L2 tracks L1 colours* - with the inclusive L2
  of r9999/henry a VA/PA colour mismatch is just a probe, so page
  size stops mattering to the 64 KB VIPT L1s.  with today's nu_l1d a
  mismatch takes the slow replay path, and a real OS (shared
  mappings, kseg vs user VA) hits it.  see phase 2
- **uncached accesses** for the board's devices : nu_l1d has no
  uncached path; the redesigned L1D does them cleanly
- interrupts : IPL model, hardware/software/AST interrupt requests,
  the interrupt entry
- traps the RTL does not take yet : unaligned access (Linux and NT
  both fix up), integer /V overflow (decoded as plain add today),
  arithmetic-trap summary.  FP needs no traps : the FPU is full IEEE
  in hardware, so OS software completion never runs.
- machine-check and cache-control IPRs : accepted, mostly stubbed
- IPR moves serialize through the existing serialize machinery, so
  the 21164's uninterlocked IPR hazard rules do not apply to us (PAL
  written for them still runs - just slower).

## the platform : one real 21164 board, modelled faithfully

**Decided : AlphaPC 164LX** (21164A + 21174 Pyxis) - not the 164SX, which
carries a 21164PC (PCA56: no on-chip S-cache, different IPR details).
The board lives in its own repo, **electric-vlasic** (henry-style: axpcore
as a submodule, docs-first spec, ISS board model as the golden
reference); this section is the CPU-side summary, the board spec and
board-side phases are there.

AlphaBIOS and the NT HAL are board-specific, so pick **one** real board
and model it in the ISS first, then in the RTL SoC (the henry/indysim
approach).  Use the same board from phase 1, so Linux bring-up builds
the platform NT needs.  qemu models only 21264 systems - no qemu
cross-check; the ISS platform model is the reference.

Candidate : **AlphaPC 164LX / 164SX** (21174 "Pyxis" single-chip PCI
controller; Linux `sys_sx164`/`sys_lx164` + `core_cia`, NT 4.0 HAL,
AlphaBIOS) - likely the smallest chipset.  Alternatives : Digital PWS
"Miata" (also Pyxis), EB164 (21171 CIA, the EB164 PAL's native board).
*(decide; confirm AlphaBIOS + NT HAL availability for the board)*

Devices, added only as each phase needs them : Pyxis CSRs + PCI config
space, ISA bridge, 8259 PIC, 8254 timer, MC146818 RTC/NVRAM, 16550
UART, flash ROM, disk controller, keyboard controller, VGA.

## the phases

Every phase keeps both `syscall_emu` modes and all existing user-mode
regressions + csmith green, and every RTL phase runs in lockstep
against the ISS (the ISS executes the same PAL and firmware, so the
checker covers PAL flows with no changes).

### phase 0 - groundwork
- acquire : 21164A HRM; EB164 OSF PALcode source (EBSDK / MILO tree -
  confirm license); a Linux 5.x Alpha kernel config for the board
- ISS : convert phase-1 PALmode from EV4 to the 21164 substrate
  (encodings, entry map, IPRs, shadow registers); 8 KB pages
- exit : toy PAL rewritten for EV5 runs; phase1_test byte-identical
  with and without PAL; user-mode regressions unchanged

### phase 1 - Linux on the OSF PAL, in the ISS (MILO-style boot)
- the ISS loader plays MILO : places the EB164 OSF PAL + kernel, builds
  the HWRPB (non-SRM console path), releases the cpu at PAL reset.
  retire PAL-in-C (handle_pal_call) as each PALcall goes real
- board model grows with the kernel : Pyxis CSRs, PCI config, ISA
  bridge, 8259, 8254, RTC, 16550
- milestones (OSBOOT.md ladder) : M2 live console on ttyS0 -> M3 MM
  init with PAL TB fill -> M4 timer interrupts -> M5 initramfs
  userspace shell -> M6 user tests + csmith under the real kernel
- exit : Linux boots to a shell in the ISS on real PAL

### phase 2 - the RTL substrate
- decode/exec/core : PALmode, hw_* opcodes, IPR file (the old
  serializing CSR path), shadow registers, PAL entry from the existing
  arch-fault drain-and-redirect, hw_rei (the old MRET restart)
- memory system : back-port r9999's (MIPS / henry, silicon-proven
  under IRIX) redesigned l1d.sv + inclusive colour-tracking L2 (v2:
  per-line L1 presence + colour, back-invalidate probes, VA-indexed
  L1D) + the LSU store queue it is coupled to, replacing
  nu_l1d/l2_2way.  do NOT add a probe path to nu_l1d (henry tried;
  back-invalidate deadlocks).  this brings L2 alias tracking (page
  size no longer constrains the L1s), uncached accesses, and the LSU
  store queue with forwarding (supersedes the nu_l1d forwarding).
  strip the MIPS-only parts (CACHE ops, kseg1/CCA uncached selection,
  coherent-DMA/XFLUSH hooks) or map them to Alpha equivalents
  (uncached = PA<39> set, the 21164's I/O-space bit *(verify)* - one
  fixed high PA bit, never a range compare)
- TBs filled by PAL; 8 KB pages through tlb.sv; delete mmu.sv
- traps : unaligned, /V overflow, interrupts and IPL
- exit : directed PAL tests then the phase-1 Linux boot in lockstep
  RTL vs ISS; area re-measured (target : fits the ZU3EG at 100 MHz)

### phase 3 - FPGA platform + Linux on silicon
- SoC shell for the board's devices (as henry : PL device models
  where timing needs them, ARM-side otherwise), console over the
  ARM, disk image for the root filesystem
- exit : Linux boots to a shell on the Ultra96

### phase 4 - AlphaBIOS, then Linux under AlphaBIOS
- the board model grows what AlphaBIOS probes : flash, NVRAM,
  keyboard controller, VGA (AlphaBIOS setup is graphical), the PCI
  devices it scans.  booting AlphaBIOS at all exercises the firmware's
  own 21164 PAL - the first non-OSF PAL on the substrate
- then Linux launched from AlphaBIOS (the period path : AlphaBIOS ->
  ARC loader -> MILO/linload -> kernel *(verify)*)
- exit : AlphaBIOS setup screen, then Linux booted from it, ISS then RTL

### phase 5 - Windows NT 4.0, then FX!32
- disk controller and display NT 4.0 has drivers for on that board
  *(decide : which SCSI/IDE + video)*; NT 4.0 Alpha (SP6) install ->
  desktop; then FX!32 running x86 Win32 binaries (exercises IMB +
  self-modifying code through the translator)
- exit : FX!32 runs an x86 app, ISS then silicon

### phase 6 (bonus) - OpenVMS
- needs the board's **SRM** console (its PAL is the VMS personality :
  4 modes, CHMx, the VMS IPL model, queue-op PALcalls) and VAX FP
  (opcode 0x15 F/G/D - the FPU is IEEE-only today)
- exit : VMS boots to a login

## validation strategy throughout
- ISS-first for every phase; RTL in lockstep against it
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

build the toy PAL + test:
```
alpha-linux-gnu-gcc-10 -c -x assembler-with-cpp pal/toy_pal.S -o pal/toy_pal.o
alpha-linux-gnu-ld -Ttext=0x10000 pal/toy_pal.o -o pal/toy_pal
AF="-mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles -static -Wl,-Ttext-segment=0x20000000"
alpha-linux-gnu-gcc-10 $AF -DPAL_MODE=1 alpha_start.S pal/phase1_test.c -o pal/phase1_pal
./alpha_iss -f pal/phase1_pal -p pal/toy_pal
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
