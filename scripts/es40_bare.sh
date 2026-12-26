#!/bin/bash
# bare-metal ES40 images : a multiply test and csmith programs that run from
# reset under toy_pal (ES40_BARE) and print on COM1, no firmware or OS.  each
# is checked here against the host and in the simulator; the ones that pass go
# in es40_bare/ with es40_bare_board.sh, to run on the FPGA
# usage: SRM=cl67srmrom.exe scripts/es40_bare.sh [count] [first_seed]
cd "$(dirname "$0")/.."   # paths below are relative to the repo root
export DIR=es40_bare
export SRM
if [ ! -f "$SRM" ]; then
    echo "set SRM to the SRM firmware image" >&2
    exit 1
fi
rm -rf $DIR
mkdir -p $DIR/build
alpha-linux-gnu-gcc-10 -c -x assembler-with-cpp -DES40_BARE -Ipal pal/toy_pal.S -o $DIR/build/pal.o || exit 1

# one NAME SRC CHECKSUM
one() {
    b=$DIR/build/$1
    alpha-linux-gnu-gcc-10 -DES40_BARE -mcpu=ev4 -mbwx -O2 -nostdlib -nostartfiles -static \
	-fno-builtin -I shim -I /usr/include/csmith -w -Wl,-e,_pal_entry \
	-Wl,-Ttext-segment=0x2100000 -Wl,--section-start=.startvec=0x2000000 \
	-Wl,--section-start=.paltext=0x10000 $DIR/build/pal.o shim/alpha_start_htif.S \
	shim/shim.c shim/alpha_div.S $2 -o $b.axp 2> $b.err || { echo "$1 build failed"; return; }
    timeout 100 ./axpcore --es40 true --srm $SRM -f $b.axp --palcode $b.axp --maxicnt 3000000 > $b.sim 2>&1
    muls=$(alpha-linux-gnu-objdump -d $b.axp | grep -cE "\bmul[lq]")
    if grep -aqx "checksum = $3" $b.sim && grep -aqx "EXIT 0" $b.sim; then
	cp $b.axp $DIR/
	echo "$1 $muls $3"
    else
	echo "$1 sim failed, see $b.sim"
    fi
}

seed() {
    b=$DIR/build/$1
    csmith --seed $1 -o $b.c 2>/dev/null
    gcc -O2 -I/usr/include/csmith -w $b.c -o $b.host 2>/dev/null &&
	h=$(timeout 5 $b.host) && [ -n "$h" ] && one $1 $b.c "${h#checksum = }"
}
export -f one seed

{ one mul tests/es40_mul_test.c 11A90
  seq ${2:-1000} $((${2:-1000}+${1:-30}-1)) | xargs -P 8 -I{} bash -c 'seed {}' | sort -n
} | tee $DIR/build/log
grep -v failed $DIR/build/log > $DIR/list   # name, static multiplies, checksum
cp scripts/es40_bare_board.sh $DIR/
echo "$(wc -l < $DIR/list) images in $DIR, $(grep -c failed $DIR/build/log) failed"
