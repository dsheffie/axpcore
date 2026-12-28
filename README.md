# rv64core

This is the RISCV that lives in my heart - a polished MIPS64. It may or may not be the RISCV that lives in RISCV documentation.

It does not support compressed ISA. I am a recovering x86 archtitect. I have had enough variable length ISA for one lifetime.

There is no FPU.  Getting FPUs correct is hard and I'm not going to punt and use someone else's design. 

That said, it boots Linux and runs "stuff".

Relatively simple uarch - two-wide renamed, OOO microarchitecture. 1 mem FU, 2 int FU.  Each int FU backed by matrix-style scheduler.

Caches - direct mapped. Keep things simple and actually implementable on FPGA. Make'em really big because you can do that these days. Never spent time on any elaborate forwarding schemes because it killed cycle time on my FPGA. 

Fetch - upto 4 instructions per cycle from the I$. Branch targets decoded directly from the I$ and correctly predicted direct branches have no penality.  64 entry BTB for indirect branches. 16 entry RSB for indirects.  Sizes configurable in the "machine.vh" configuration header. Instructions pushed into queue for decode.

Decode - straightforward implementation. uops placed in allocation queue.

Allocate - Check for sufficient resources (ROB entry, physical registers, space in the appropriate FU queue). "Freelist" implemented with a bitvector and banked to support two allocations per cycle (M1 explainer implies Apple does something similar - clearly I'm a microarchitectural genius). Some instructions  are folded and immediately mark complete after allocation (e.g., direct jumps or nops), they do not take execution slots. 

Schedule - Matrix-style schedulers pick oldest ready first. Single cycle schedule to execute loop. I haven't gotten around to figuring out replay schemes. Maybe someday.  

Execute - Nothing exciting.  Fully bypassed RF. 

Complete - Write back results to PRF.  Completion status to the ROB.

Graduate - Check for faults. If fault, rollback to state in retirement RAT.  Bitvectors make flash restart snappy.  

Known working with Verilator 4.210
## Layout

```
rtl/        the core RTL (core_l1d_l1i.sv top, *.vh configuration)
sim/        C++ simulators : the Verilator co-sim harness (top.cc -> ./axpcore) and the
            Alpha ISS (alpha_iss.cc, interpret / alpha_interp)
tests/      directed Alpha test programs (alpha_*_test.c, alpha_start.S) and RTL unit testbenches (tb_*)
pal/        PAL-mode tests
fpu_tb/     alpha_fp bit-exact testbench, mutation and synthesis scripts
formal/     decode formal check
csmith/, csmith_alpha_rtl/, shim/   random-program co-sim (scripts/csmith_*.sh)
scripts/    generators and helper scripts
docs/       OSBOOT.md, PALCODE.md, PORT.md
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
- **TinyEMU** (Fabrice Bellard), **xv6** (Frans Kaashoek, Robert Morris, Russ Cox and contributors)
  and **riscv-isa-sim** (UC Berkeley), for code used here.
- **Csmith** (Xuejun Yang, Yang Chen, Eric Eide, John Regehr) and **Verilator** (Wilson Snyder and
  contributors), which the testing depends on.
- **[uiCA](https://uica.uops.info)** (Andreas Abel), whose trace page earlier versions used, and
  Doug Carmean, whose Pentium 4 pipetrace viewer the current page's layout follows.
- **The document archives** : [bitsavers.org](http://bitsavers.org) (Al Kossow), the Internet
  Archive and the Open Watcom project, for keeping the DEC manuals available.
- **The engineers and writers at DEC and Compaq**, whose manuals made this possible.

## License

BSD-3-Clause (`LICENSE`), except the third-party code listed in `THIRD_PARTY.md`.  Both describe
the current tree : older commits also hold GPL, LGPL and AGPL files that have since been removed.
