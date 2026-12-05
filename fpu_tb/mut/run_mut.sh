#!/bin/bash
# mutation smoke test : each mutant must produce mismatches
cd "$(dirname "$0")"
REPO=../..
SF=$REPO/softfloat/build/Linux-x86_64-GCC
i=0
while IFS='@' read -r name from to; do
  [ -z "$name" ] && continue
  i=$((i+1))
  d=m$i; rm -rf $d; mkdir -p $d
  cp $REPO/rtl/alpha_fp.vh $d/
  python3 -c "
import sys
s=open('$REPO/rtl/alpha_fp.sv').read()
f=sys.argv[1]; t=sys.argv[2]
assert s.count(f)>=1, 'pattern not found: '+f
open('$d/alpha_fp.sv','w').write(s.replace(f,t,1))" "$from" "$to" || continue
  verilator --cc --exe --build -O2 -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTH -I$(realpath $d) --top-module tb_fp \
    -CFLAGS "-O2 -I$(realpath $SF) -I$(realpath $REPO/softfloat/source/include)" -LDFLAGS "-flto $(realpath $SF/softfloat.a)" \
    --Mdir $d/obj $(realpath $d/alpha_fp.sv) $(realpath ../tb_fp.sv) $(realpath ../tb.cc) -j 8 >/dev/null 2>&1
  r=$($d/obj/Vtb_fp -n 20000 -d 2000 -f 100000 2>/dev/null | grep "TOTAL")
  echo "$name : $r"
done < mutants.txt
