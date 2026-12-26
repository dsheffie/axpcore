#!/bin/sh
# run the es40_bare.sh images on the board, next to their list
# usage: ES40_ARM=.../es40_arm SRM=.../cl67srmrom.exe sh es40_bare_board.sh
# set the PL clock and load the bit first; --ns-per-cycle 10 is 100 MHz
cd "$(dirname "$0")" || exit 1
if pgrep -x es40_arm > /dev/null; then
    echo "es40_arm is already running, stop it first" >&2
    exit 1
fi
rd() {
    devmem $(printf "0x%x" $((0xA0050000 + $1 * 4))) 32
}
rm -f in; mkfifo in
pass=0; fail=0
while read name muls want; do
    "$ES40_ARM" --srm "$SRM" --stub $name.axp --ns-per-cycle 10 <> in > $name.out 2> $name.err &
    pid=$!
    n=0
    while [ $n -lt 25 ] && ! grep -aq "^EXIT" $name.out; do
	n=$((n+1)); sleep 0.2
    done
    regs="last pc $(rd 0x07) insns $(rd 0x28)"
    kill $pid; wait $pid 2>/dev/null
    if tr -d '\r' < $name.out | grep -aqx "checksum = $want" && grep -aq "^EXIT 0" $name.out; then
	pass=$((pass+1)); echo "PASS $name muls=$muls"
    else
	fail=$((fail+1)); echo "FAIL $name muls=$muls : $regs"
    fi
done < list
rm -f in
echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
