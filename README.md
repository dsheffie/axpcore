# axpcore

An out-of-order Alpha 21264 (EV67) core in SystemVerilog, sized for an FPGA.  It implements the
21264's PALmode, IPRs and software-filled TBs, so it runs the real SRM console and its PALcode; with
the ES40 platform in electric-vlasic it boots Linux and Windows NT 4.0 on an Ultra96.

Fetch - up to 4 instructions per cycle from a 2-way I$, with TAGE and ITTAGE predictors, a BTB and a
return stack.

Rename - two-wide.  Bitvector free lists, a retirement RAT for restarts, separate integer and FP
register files.

Execute - 2 integer pipes, 1 memory pipe and 1 FP pipe (IEEE formats; no VAX).  Matrix-style
schedulers pick the oldest ready op.

Memory - a store buffer, an L1D and an inclusive L2 that probes it, 48-entry ITB and DTB.

Sizes are in `rtl/machine.vh`.  Every retired instruction can be checked against the Alpha ISS while
the RTL simulates in Verilator.

## Layout

```
rtl/        the core RTL (core_l1d_l1i.sv top, *.vh configuration)
sim/        C++ simulators : the Verilator co-sim harness (top.cc -> ./axpcore) and the
            Alpha ISS (alpha_iss.cc, alpha_interp)
tests/      directed Alpha test programs (alpha_*_test.c, alpha_start.S) and RTL unit testbenches (tb_*)
pal/        PAL-mode tests
fpu_tb/     alpha_fp bit-exact testbench, mutation and synthesis scripts
formal/     decode formal check
csmith_alpha_rtl/, shim/   random-program co-sim (scripts/csmith_*.sh)
scripts/    generators and helper scripts
docs/       OSBOOT.md, PALCODE.md, FP_SPLIT_PLAN.md
softfloat/  Berkeley SoftFloat (the FPU reference)
```

Build from the root : `make` (co-sim, ./axpcore), `make alpha_iss` (ISS).

The ES40 platform (its board model, the SRM / OS boots, the FPGA SoC) is in
[electric-vlasic](https://github.com/dsheffie/electric-vlasic), which builds on this repo.

## Acknowledgments

- **[ES40-Emu](https://github.com/ES40-Emu/es40)** (Camiel Vanderhoeven, gdwnldsKSC and
  contributors) is the reference the ISS was checked against, instruction by instruction, on real
  firmware.  Its collection of manuals helped too.  The board model that builds on it is in
  electric-vlasic, with [fuller credits](https://github.com/dsheffie/electric-vlasic#acknowledgments).
- **[QEMU](https://www.qemu.org)**'s Alpha target (Jocelyn Mayer, Richard Henderson and
  contributors) is the reference for user-mode and csmith testing.
- **The Linux/Alpha developers**, whose kernel was the first OS to boot here.
- **Berkeley SoftFloat** (John R. Hauser), the FPU reference.
- **Csmith** (Xuejun Yang, Yang Chen, Eric Eide, John Regehr) and **Verilator** (Wilson Snyder and
  contributors), which the testing depends on.
- **[uiCA](https://uica.uops.info)** (Andreas Abel), whose trace page earlier versions used, and
  Doug Carmean, whose [Pentium 4 presentation](https://files.serialport.org/Intel/download.intel.com/education/highered/research/carmean_slides.pdf)
  includes screenshots of a pipetrace viewer that inspired the current page's layout scheme.
- **The document archives** : [bitsavers.org](http://bitsavers.org) (Al Kossow), the Internet
  Archive and the Open Watcom project, for keeping the DEC manuals available.
- **The engineers and writers at DEC and Compaq**, whose manuals made this possible.

## License

BSD-3-Clause (`LICENSE`), except the third-party code listed in `THIRD_PARTY.md`.  Both describe
the current tree : older commits also hold GPL, LGPL and AGPL files that have since been removed.
