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

## License

BSD-3-Clause (`LICENSE`), except the third-party code listed in `THIRD_PARTY.md`.  Both describe
the current tree : older commits also hold GPL, LGPL and AGPL files that have since been removed.
