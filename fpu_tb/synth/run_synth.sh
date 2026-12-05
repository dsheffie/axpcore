#!/bin/bash
# sv2v the RTL then OOC-synthesize alpha_fpu and alpha_fdiv
cd "$(dirname "$0")"
sv2v -I../../rtl ../../rtl/alpha_fp.sv > alpha_fp.v || exit 1
VIV=/storage2/Xilinx/2025.1/Vivado/bin/vivado
for t in alpha_fpu alpha_fdiv; do
  $VIV -mode batch -nojournal -log $t.log -source synth.tcl -tclargs $t > /dev/null 2>&1 &
done
wait
for t in alpha_fpu alpha_fdiv; do
  echo "== $t"
  grep -E "^\| (CLB LUTs|CLB Registers|DSPs|Block RAM Tile|  LUT as Logic|CARRY8)" ${t}_util.rpt
  grep -A2 "WNS(ns)" ${t}_timing.rpt | tail -1
  grep -c "inferring latch" $t.log
done
