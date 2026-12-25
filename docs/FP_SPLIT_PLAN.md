# Splitting the FP registers out of the unified PRF

Today f0-f31 are arch 32-63 of one rename space.  The register file
(`rf6r3w`) has three write ports, FP operations issue from the integer
scheduler into pipe 0 and write back through the multiplier's port.  This
change moves the *plumbing* to the r9999 shape : a second rename table and
free list, an FP register file, a small FP scheduler (r9999's in-order queue,
or out of order : see Knobs) and an FP pipe that
completes on port 2.  `alpha_fp.sv` (alpha_fpu, alpha_fdiv), the results and
the IEEE behaviour do not change.

## Decisions

| topic | decision |
|---|---|
| uop | `fp_srcA_valid`, `fp_srcB_valid`, `fp_dst_valid` beside the int ones, and `is_fp_uq` (goes to the FP queue).  `is_fp` keeps its meaning ("a 21264 FP instruction" : FEN, the retired-FP counter).  A source or destination is int or FP, never both; the FEN fault clears all of them |
| FP rename | 32-entry `r_fp_alloc_rat` / `r_fp_retire_rat`, 128 names in two banks by writer : bank 0 FP pipe, bank 1 load / ITOF.  At most 32 arch + 32 ROB = 64 names are live, so a bank cannot run dry except transiently.  One FP destination is allocated, and one retired, per cycle |
| f31 | never a destination (decode folds it).  Reset maps f31 to phys 0, which reads as zero; f0 gets phys 31 |
| FP regfile | `fp_regfile.sv`, two single-writer arrays selected by the name's MSB.  Registered read ports : A, B for the FP pipe, one for store / FTOI data |
| FP scheduler | (`FP_OOO_SCHED`) 8 entries, out of order, oldest ready first : the int scheduler's age matrix and wakeup, filled straight from the core (up to two a cycle, no FIFO in front).  An entry waits for its sources to be written and for the writeback slot of its latency; a divide also for the divider.  mt/mf_fpcr wait until nothing older is left in the scheduler.  Without the knob, an 8-entry in-order queue in two LUTRAM banks, where only the head issues |
| FP pipe | arithmetic, compare, cpys*, cvtlq/ql, fcmov, FP branches, mt/mf_fpcr.  One writeback port, reserved by `r_fp_wb_bitvec` at issue.  Completes on `complete_bundle_2`, the port `SECOND_EXEC_PORT` uses; with that define, int pipe 2 is held off on an FP completion cycle |
| fcmov | stays cracked (CMOV_LO, CMOV_HI); both halves and the predicate bit live in the FP scheduler / pipe |
| FP branches | resolved in the FP pipe.  A branch restarts only when mispredicted, so its ROB entry gets that address (the way not predicted) at allocation, and the pipe returns only the direction |
| FP loads | the LSU as before; `fp_dst` travels with the request and the response, the response writes FP bank 1 |
| FP stores | address from the int PRF, data (`fp_srcB`) from the FP regfile; STS narrows at capture as today |
| ITOFT, ITOFS, FTOIT, FTOIS | r9999's `MEM_MOV` : through the LSU and the L1D response port, with no memory access, no dtlb check, no link break.  They may pass older stores (their own LSU class) and free their slot at issue.  This needs the age matrix (e8fc96a); a 1-bit epoch would let a reused slot look older than it is |
| mt/mf_fpcr | MTFPCR is serializing, so FPCR only changes with nothing else in flight, and it restarts at the pc+4 its ROB entry was allocated with.  MFFPCR is not serializing; it issues after every older FP op has |
| PALshadow | stay int.  Internally arch 32-39 (`N_ARCH_REGS` 40).  The retire port, the checker mirrors and the traces keep the old external numbers (0-31 int, 32-63 FP, 64-71 shadow), translated where they leave the ROB, so `top.cc` does not change |
| recovery | the same one-cycle copy as the int side : RAT <- retire RAT, free list <- retire free list, on `t_rat_copy`.  FP operations already issued run to completion and write a name that is free by then, as int multiplies do; DRAIN waits for them |
| int PRF | `LG_PRF_ENTRIES` 8 -> 7 |
| counters | "free list short" and "uq full" include the FP side; `report_exec` gets the FP scheduler in the FP queue arguments it already has |

`MEM_*` names of the two domains overlap numerically, so every int wakeup,
bypass and scoreboard compare on the load response is qualified by `!fp_dst`.

## Stages (each builds, and passes directed tests + csmith in co-sim)

1. **Moves through the LSU**, on the unified PRF : `MEM_MOV` in the L1D, the
   `mv` class in the LSU.
2. **The split** : decode, FP rename, regfile, queue, pipe, branches, fcmov,
   fpcr, loads and stores.
3. **Shrink** : int PRF to 7, PALshadow to arch 32-39, `mul.sv` integer only.
4. **Tests and checks** : `tests/alpha_fpx_test.c` (crossings), counters,
   latch and always_ff/always_comb checks, out-of-context synthesis.

## Results (2026-12-19, co-sim against alpha_interp)

Cycles.  "in-order" is the first version, r9999's 8-entry FIFO; "OOO" is the
tree now.

| test | unified PRF | in-order | OOO, 8 entries | OOO, 4 entries |
|---|---|---|---|---|
| csmith, 175 programs (int) | 35840642 | 35857641 | 35857641 | 35857641 |
| alpha_perf (int) | 3831318 | 3831323 | 3831323 | 3831323 |
| alpha_fp_test | 959931 | 970157 | 964667 | 969262 |
| daxpy | 10239 | 11003 (+7%) | 9469 (-8%) | 9469 (-8%) |
| matmul | 211101 | 323615 (+53%) | 215924 (+2%) | 231654 (+10%) |
| dot | 12529 | 20187 (+61%) | 14081 (+12%) | 14074 (+12%) |
| mandel (FP branches) | 605435 | 1100849 (+82%) | 692784 (+14%) | 701070 (+16%) |
| divs | 25637 | 26690 (+4%) | 26399 (+3%) | 26399 (+3%) |
| horner | 15548 | 18606 (+20%) | 18605 (+20%) | 18605 (+20%) |
| maxv (fcmov) | 9393 | 14022 (+49%) | 14022 (+49%) | 14022 (+49%) |

The scheduler recovers the loops with independent work.  What is left is
dependent-op latency : a result is usable 6 cycles after issue for alpha_fpu
ops and 3 for the single-cycle class.  horner is a mult + add chain (12 cycles
an iteration), maxv is cmptlt + the two fcmov halves (9), and dot carries its
sum through an addt and a cpys (9).

Two csmith programs (seeds 1073, 1198) stopped retiring, on the unified core
too : unaligned accesses in `#pragma pack` code, not a core bug.  csmith now
runs under toy_pal and reports them.

Exec alone through yosys (relative only, no timing) : LUTs 26754 unified,
27491 in-order, 27874 OOO; flops 10451, 11644, 11701; RAM64M8 80 -> 160,
RAM32M16 53 -> 73, RAMB36 4 -> 0.

Vivado 2025.1, core_l1d_l1i out of context on the xczu3eg, synthesis only
(no placement, so timing is an estimate), 10 ns clock :

| | unified | in-order | OOO |
|---|---|---|---|
| CLB LUTs (of 70560) | 60704 (86%) | 69789 (99%) | 67946 (96%) |
| of which LUTRAM | 2954 | 3756 | 3756 |
| flops | 29511 | 30802 | 30833 |
| block RAM tiles | 204.5 | 200.5 | 200.5 |
| WNS | 1.309 | 1.890 | 1.890 |

The first version cost 7200 LUTs.  These steps took most of it back, each one
synthesized the same way on top of the last :

| | CLB LUTs | over unified |
|---|---|---|
| OOO split, as first committed | 67946 | +7242 |
| 1. FP completions write no data or target pc to the ROB | 64777 | +4073 |
| 2. one set port and bank-owned clears for r_fp_prf_inflight; ftoix and FP store data wait on a ready bit per LSU entry | 65150 | +4446 |
| 3. one FP destination retired per cycle | 64298 | +3594 |
| 4. int store data uses the same ready bit | 61962 | +1258 |

LUTRAM is 3556, flops 30617 and WNS 1.890 after step 4.  Step 4 replaces
r_prf_inflight lookups the unified core has too, so it is not a saving in the
split itself.

A single step is not a precise number : a rewrite of one l1d branch that
changes no logic moved the total by -1870 in this flow and by +840 with the
clock known to synthesis (it was dropped).  Two checks on the total :

| | unified | first version | after step 4 |
|---|---|---|---|
| synthesis above, then placed | 60262, WNS 0.905 | - | 61432, WNS 0.655 |
| clock known to synthesis, then placed | did not finish | 65536, WNS 1.045 | 58439, WNS 1.397 |

Steps 1, 2 and 4 change no cycle count.  Step 3 moves some programs by 0.1% or
less; of the loops above only matmul (215708) and mandel (692804) move.

Step 1 : the ROB's data field feeds only the retire trace (retire_reg_data).
The checker compares it, so simulation still writes it; in synthesis an FP
pipe result retires with data 0.  FP loads and moves still carry theirs.

## Knobs (2026-12-25)

Two defines in machine.vh, both off : the Ultra96-v2 is short of LUTs.  A big
part (AWS) can turn both on.

* `FP_OOO_SCHED` : the out-of-order scheduler; off = r9999's in-order queue
* `FP_BYPASS` : an op picked in the cycle its source is written takes the FP
  result or FP load data from a register instead of the register file, one cycle
  sooner.  FP store data and ftoix still read the register file

Cycles, 20 passes of each loop, setup included (not the loops of the table
above) :

| loop | in-order | in-order + bypass | OOO | OOO + bypass | unified |
|---|---|---|---|---|---|
| daxpy | 61543 | 61459 | 61505 | 61459 | 66597 |
| dot | 61594 | 56425 | 56493 | 56408 | 63180 |
| horner | 85108 | 74639 | 84958 | 74642 | 74699 |
| matmul | 613878 | 544772 | 545753 | 544772 | 652248 |
| maxv | 71425 | 56140 | 71421 | 56140 | 56133 |

csmith seeds 1000-1199 (int) take the same cycles in all four.

Vivado, core_l1d_l1i out of context, clock known to synthesis :

| | in-order | in-order + bypass | OOO | OOO + bypass |
|---|---|---|---|---|
| exec LUTs, synthesis | 32527 | 32810 | 33086 | 34224 |
| core LUTs, placed | 61079 | 60453 | 59803 | 60839 |
| WNS, placed | 1.739 | 0.841 | 1.517 | 0.977 |

exec is the only module that changes; the core totals are within the noise noted
above.  The worst path starts in the FP scheduler for OOO and is the dstream
address translation for the other three.  One run each.

Checked by breaking one path at a time, 11 in all : each bypass operand with
both schedulers, and the queue's source wait, full test and bank select.  All
are caught.

## Bypass test : tests/gen_bypass.py

rv64core's generator for alpha : every producer x consumer operand x distance
x fetch alignment x late producer, 13968 int and 13440 fp cases, a few seconds
a half.  Setup uses no bypass, so the first mismatch names its case.

The head this branch starts from fails it at mull / mulq -> ldq base (and, for
late fp loads, mulq -> ldt / lds base) : the LSU woke a memory op in the cycle
the multiply completed, with no bypass for the value.  Fixed as in rv64core, by
waking it a cycle later (r_mul_complete), when it reads the PRF.

Checked by breaking one bypass or wakeup at a time, 54 in all, with and
without SECOND_EXEC_PORT.  49 are caught, each in a generated case.  The other
five cannot change anything :

* r_fwd_int_mem_srcB, r_fwd_int2_mem_srcB, r_fwd_mem_mem_srcB : store data is
  read only after its r_prf_inflight bit clears, so from the PRF
* r_int_pred (the cmov predicate bypass) : r_cmov_pred is already written when
  the high half executes
* the srcB term of the fp scheduler's same-cycle pair check : the second uop of
  a pair has no fp destination when the first has one, and the only such fp op,
  a branch, reads srcA

The area steps above were checked the same way : 15 more single faults in the
branch target, the retire pairing, the in-flight set port and the source B
ready bits, all caught by a generated case.
