#!/bin/sh
# Memory bounds against configurations (tl0c/mem.tl, scripts/mem-config.sh):
# xe in memory (STATE_FILES=xe) sizes its state tables from the state dump
# (node/state_full.tl prestate_bloat_presize: slots = 2^24 + B/64 + B/640
# for a dump of B bytes; accounts, codes and code bytes at st_init's
# defaults). bloat10gf (B = 10 GiB, 201,326,592 slots) was OOM-killed at
# start-up under MEM_CAP=24G (docs/REAL_STATE.md): its slot slab alone is
# past the cap, and the bound's input terms say so (over). bloat1gf (B = 1
# GiB) ran: its input terms fit (unproven: the rest of the bound has no
# finite value yet).
# usage: tests/mem/run.sh   ($TL0C: the compiler, default seed/tlc)
set -u
TL0C=${TL0C:-$PWD/seed/tlc}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export C0_TLC=$TL0C C0_OUT=$T/xe
STATE_FILES=xe sh scripts/node-devnet/build-validator.sh "$PWD/tests/node/check0/run.sh" "$T/b" > /dev/null 2>&1
"$TL0C" mem0 < "$T/xe.tl" > "$T/xe.mem" 2>&1 || :
cap=25769803776
f=0
d=$((16777216 + 10737418240 / 64 + 10737418240 / 640))
sh scripts/mem-config.sh "$T/xe.mem" $cap accounts=4194304 slots=$d codes=262144 code_bytes=1073741824 > "$T/10" 2>&1
c=$?
if [ $c = 1 ] && grep -q '^over: .*largest: maps slots' "$T/10"; then echo "PASS mem/bloat10gf ($(grep '^over' "$T/10"))"; else echo "FAIL mem/bloat10gf: exit $c: $(tail -n 1 "$T/10")"; f=1; fi
d=$((16777216 + 1073741824 / 64 + 1073741824 / 640))
sh scripts/mem-config.sh "$T/xe.mem" $cap accounts=4194304 slots=$d codes=262144 code_bytes=1073741824 > "$T/1" 2>&1
c=$?
if [ $c = 3 ] || [ $c = 0 ]; then echo "PASS mem/bloat1gf ($(tail -n 1 "$T/1"))"; else echo "FAIL mem/bloat1gf: exit $c: $(tail -n 1 "$T/1")"; f=1; fi
exit $f
