# alpha_fp bit-exact testbench (Verilator + the repo's vendored softfloat)
REPO = ..
SF_DIR = $(REPO)/softfloat/build/Linux-x86_64-GCC
SF_LIB = $(SF_DIR)/softfloat.a
SF_INC = -I$(abspath $(SF_DIR)) -I$(abspath $(REPO)/softfloat/source/include)
VFLAGS = --cc --exe --build -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED \
	-I$(REPO)/rtl --top-module tb_fp -CFLAGS "-O2 -std=c++14 $(SF_INC)" \
	-LDFLAGS "-flto $(abspath $(SF_LIB))"

all: obj_dir/Vtb_fp

obj_dir/Vtb_fp: $(REPO)/rtl/alpha_fp.sv $(REPO)/rtl/alpha_fp.vh tb_fp.sv tb.cc
	verilator $(VFLAGS) $(REPO)/rtl/alpha_fp.sv tb_fp.sv tb.cc -j 8

run: obj_dir/Vtb_fp
	./obj_dir/Vtb_fp

quick: obj_dir/Vtb_fp
	./obj_dir/Vtb_fp -n 20000 -d 2000 -f 200000

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -I$(REPO) $(REPO)/alpha_fp.sv --top-module alpha_fpu
	verilator --lint-only -Wall -Wno-DECLFILENAME -I$(REPO) $(REPO)/alpha_fp.sv --top-module alpha_fdiv

clean:
	rm -rf obj_dir

.PHONY: all run quick lint clean

# software-only double-rounding check (S ops via double, cvtqs counterexample)
dblround: dblround.cc
	$(CXX) -O2 $(SF_INC) dblround.cc $(abspath $(SF_LIB)) -o dblround && ./dblround

# mutation smoke test (each mutant must report mismatches)
mutants:
	./mut/run_mut.sh

# OOC Vivado synth of alpha_fpu + alpha_fdiv (xczu3eg, 10 ns)
synth:
	./synth/run_synth.sh

.PHONY: dblround mutants synth
