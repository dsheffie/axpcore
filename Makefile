UNAME_S = $(shell uname -s)

OBJ = top.o verilated.o verilated_fst_c.o loadelf.o interpret.o alpha_interp.o es40_board.o sym810.o s3vga.o axfb.o vnc.o scsi_disk.o disassemble.o helper.o saveState.o syscall.o temu_code.o

# rtl/ : the core RTL ; sim/ : the C++ simulators (Verilator harness, ISS) ;
# board/ : the ES40 platform model (shared with electric-vlasic's es40_arm)
VPATH = sim board

SV_SRC = $(addprefix rtl/,tlb.sv core_l1d_l1i.sv core.sv exec.sv decode_alpha.sv alpha_zapper.sv shiftregbit.sv shift_right.sv mul.sv find_first_set.sv l1d.sv machine.vh predecode.sv rob.vh uop.vh ram1r1w.sv ram2r1w.sv popcount.sv count_leading_zeros.sv fair_sched.sv csa.sv rf6r3w.sv reg_ram1rw.sv perfect_l1i.sv l2.sv mwidth_add.sv addsub.sv l1i_2way.sv compute_pht_idx.sv clz64.sv ctz64.sv alpha_fp.sv alpha_fp.vh ev6.vh ev6_ixlate.sv ev6_dxlate.sv ev6_tlb.sv)

ifeq ($(UNAME_S),Linux)
	CXX = clang++-14 -flto
	MAKE = make
	VERILATOR_SRC = /home/dsheffie/local/share/verilator/include/verilated.cpp
	VERILATOR_FST = /home/dsheffie/local/share/verilator/include/verilated_fst_c.cpp
	VERILATOR_INC = /home/dsheffie/local/share/verilator/include
	VERILATOR_DPI_INC = /home/dsheffie/local/share/verilator/include/vltstd/
	VERILATOR = /home/dsheffie/local/bin/verilator
	EXTRA_LD = -lboost_program_options  -lboost_serialization -lunwind
endif

ifeq ($(UNAME_S),FreeBSD)
	CXX = CC -march=native
	VERILATOR_SRC = /opt/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /opt/local/share/verilator/include
	VERILATOR_FST = /opt/local/share/verilator/include/verilated_fst_c.cpp
        EXTRA_LD = -L/usr/local/lib -lboost_program_options  -lboost_serialization
	MAKE = gmake
endif

ifeq ($(UNAME_S),Darwin)
	CXX = clang++ -I/opt/local/include -flto
	VERILATOR_SRC = /Users/dsheffie/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /Users/dsheffie/local/share/verilator/include
	VERILATOR_FST = /Users/dsheffie/local/share/verilator/include/verilated_fst_c.cpp
	VERILATOR_DPI_INC = /Users/dsheffie/local/share/verilator/include/vltstd/
	VERILATOR = /Users/dsheffie/local/bin/verilator
	EXTRA_LD = -L/opt/local/lib -lboost_program_options-mt -lboost_serialization-mt
endif

OPT = -O3 -g -std=c++14 -fomit-frame-pointer
SF_DIR = softfloat/build/Linux-x86_64-GCC
SF_LIB = $(SF_DIR)/softfloat.a
CXXFLAGS = -std=c++11 -g  $(OPT) -Isim -Iboard -I$(VERILATOR_INC) -I$(VERILATOR_DPI_INC) -I$(SF_DIR) -Isoftfloat/source/include #-DLINUX_SYSCALL_EMULATION=1
LIBS =  $(EXTRA_LD) -lpthread

DEP = $(OBJ:.o=.d)

EXE = axpcore
# extra Verilator flags (e.g. VFLAGS=+define+LSU_TRACE); delete obj_dir
# whenever they change
VFLAGS ?=

.PHONY : all clean

all: $(EXE)

$(SF_LIB):
	$(MAKE) -C $(SF_DIR)

$(EXE) : $(OBJ) obj_dir/Vcore_l1d_l1i__ALL.a $(SF_LIB)
	$(CXX) $(CXXFLAGS) $(OBJ) obj_dir/*.o $(SF_LIB) $(LIBS) -o $(EXE)

# standalone alpha ISS engine (no RTL) - the OS-boot scoping vehicle
ISS_SRC = sim/alpha_iss.cc sim/alpha_interp.cc sim/fast_iss.cc board/es40_board.cc board/sym810.cc board/s3vga.cc \
	board/axfb.cc board/vnc.cc board/scsi_disk.cc
alpha_iss : $(ISS_SRC) $(wildcard sim/*.hh board/*.hh) $(SF_LIB)
	$(CXX) -O2 -std=c++17 -Isim -Iboard -I$(SF_DIR) -Isoftfloat/source/include -o alpha_iss $(ISS_SRC) $(SF_LIB) -lboost_program_options -lboost_serialization

top.o: sim/top.cc obj_dir/Vcore_l1d_l1i__ALL.a
	$(CXX) -MMD $(CXXFLAGS) -Iobj_dir -c $< 

verilated.o: $(VERILATOR_SRC)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

verilated_fst_c.o: $(VERILATOR_FST)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

%.o: %.cc
	$(CXX) -MMD $(CXXFLAGS) -c $< 

obj_dir/Vcore_l1d_l1i__ALL.a : $(SV_SRC)
	$(VERILATOR) --x-assign unique --unroll-count 512 $(VFLAGS) -Irtl -cc rtl/core_l1d_l1i.sv rtl/alpha_fp.sv +define+PIPETRACE --top-module core_l1d_l1i
	$(MAKE) OPT_FAST="-O3 -flto" -C obj_dir -f Vcore_l1d_l1i.mk

gen_html : sim/gen_html.cc sim/pipeline_record.hh
	$(CXX) -MMD $(CXXFLAGS) sim/gen_html.cc $(LIBS) -o gen_html

-include $(DEP)



clean:
	rm -rf $(EXE) $(OBJ) $(DEP) obj_dir
