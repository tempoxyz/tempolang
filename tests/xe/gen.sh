#!/bin/bash
# xe intake's general records past the leader's general slots
# (src-tl/xe/xe_in.tl, docs/engine/xe_intake.md section 8): with admission
# in its own process the consensus process pools the general tier (what
# reaches its mempool: here EIP-1559 transfers, today's RPC path) into the
# top slots of admission's pool, xin_gen of them, and frees each one itself
# once the block that includes it finalized (xe_src_adm.tl xsa_flush ->
# xin_lfree). TL_XE_GEN=G (default 32) leaves it G such slots, and NGEN (96)
# general transactions from as many funded senders go to a lone
# STATE_FILES=xe validator (tests/node/pipe_devnet step 1, nothing fed from
# the node input; tests/xe/gen_send.sh the hook), so they land only if the
# slots are freed and used again over several blocks. Checks:
#  - every one was admitted and landed (a receipt each);
#  - the leader freed every one: the stats line's fin is at least NGEN and
#    its pool is 0 once the last block finalized;
#  - no pool slot given back twice (dgive 0).
# usage: bash tests/xe/gen.sh   env: VAL (an xe validator ELF; built when
#        unset), NGEN (96), G (32), W (work dir, kept with KEEP=1 or on
#        failure), GEN_ENV (more environment for the validator)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_gen.XXXXXX")}
mkdir -p "$W"
NGEN=${NGEN:-96}; G=${G:-32}; export NGEN
fail=0
if [ -z "${VAL:-}" ]; then
  VAL=$W/val_xe
  STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc "$VAL" > "$VAL.log" 2>&1 || { tail -n 5 "$VAL.log"; echo "xe_gen: FAIL build xe"; exit 1; }
fi
# a free port base: six consecutive ports no TCP socket holds (tests/xe/in.sh's)
freebase() {
  local b n=0 lim
  lim=$(cut -f1 /proc/sys/net/ipv4/ip_local_port_range 2> /dev/null || :)
  lim=$(( ${lim:-32768} - 10 )); [ "$lim" -ge 20100 ] || lim=50000
  b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % ((lim - 20000) / 10)) * 10 ))
  while [ $n -lt 300 ]; do
    if ! awk 'NR > 1 && $2 ~ /:/ { split($2, a, ":"); v = 0; for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789ABCDEF", substr(a[2], i, 1)) - 1; print v }' /proc/net/tcp /proc/net/tcp6 2> /dev/null | grep -qx "$b\|$((b + 1))\|$((b + 2))\|$((b + 3))\|$((b + 4))\|$((b + 5))"; then echo "$b"; return; fi
    b=$((b + 10)); [ $b -lt "$lim" ] || b=20000; n=$((n + 1))
  done
  echo "$b"
}
PD=
killtree() { local c; for c in $(pgrep -P "$1" 2> /dev/null); do killtree "$c"; done; kill -TERM "$1" 2> /dev/null; }
trap '[ -z "$PD" ] || { killtree "$PD"; wait "$PD" 2> /dev/null; }' EXIT
trap 'exit 1' INT TERM HUP
b=$(freebase)
VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=${GEN_TIMEOUT:-600} \
KEEP=1 W=$W/gen VAL=$VAL VAL_STATE=full STEPS=1 VAL_ENV="TL_XE_SRC=1 TL_XE_GEN=$G${GEN_ENV:+ $GEN_ENV}" ACCOUNTS=20 PER=1 EXP=0 NOFEED=1 \
  LONE_HOOK=tests/xe/gen_send.sh bash tests/node/pipe_devnet/run.sh > "$W/gen.log" 2>&1 &
PD=$!
wait "$PD" || :
PD=
P=$W/gen/lone
grep -q '^pipe_devnet: ok' "$W/gen.log" && echo "xe_gen: lone run (ports $b..$((b + 5))): ok" || { echo "xe_gen: FAIL lone run: $(grep '^FAIL' "$W/gen.log" | head -3 | tr '\n' ' ')"; fail=1; }
[ ! -s "$P.hookerr" ] || { echo "xe_gen: FAIL gen_send.sh: $(head -n 3 "$P.hookerr" | tr '\n' ' ')"; fail=1; }
ok=$(grep -c '"result":"0x' "$P.ans" 2> /dev/null || :)
l=$(cat "$P.landed" 2> /dev/null || echo 0)
[ "${ok:-0}" = "$NGEN" ] && [ "$l" = "$NGEN" ] && echo "xe_gen: $NGEN general transactions past $G general slots: all admitted and landed: ok" || { echo "xe_gen: FAIL $NGEN general transactions past $G general slots: ${ok:-0} admitted, $l landed"; fail=1; }
# the stats line: node: xin in/adm/rdy/fin/pool <drained>/<admitted>/<to the leader>/<freed>/<pooled> ... mp/big/fp <general pooled>/.. ... dgive <n>
st=$(cat "$P.out" "$P.err" 2> /dev/null | grep 'node: xin in/adm' | tail -n 1 || :)
echo "xe_gen: the last stats line: ${st:-none}"
fin=$(echo "$st" | sed -n 's|.*fin/pool [0-9]*/[0-9]*/[0-9]*/\([0-9]*\)/\([0-9]*\) .*|\1|p')
pool=$(echo "$st" | sed -n 's|.*fin/pool [0-9]*/[0-9]*/[0-9]*/\([0-9]*\)/\([0-9]*\) .*|\2|p')
mp=$(echo "$st" | sed -n 's|.* mp/big/fp \([0-9]*\)/.*|\1|p')
dg=$(echo "$st" | sed -n 's|.* dgive \([0-9][0-9]*\)$|\1|p')
[ "${fin:-0}" -ge "$NGEN" ] && [ "${pool:-x}" = 0 ] && echo "xe_gen: the leader freed them all: fin $fin (general pooled ${mp:-?}), pool 0: ok" || { echo "xe_gen: FAIL the leader's general records not freed: fin ${fin:-?} of $NGEN, pool ${pool:-?} (want 0), general pooled ${mp:-?}"; fail=1; }
[ "${dg:-x}" = 0 ] && echo "xe_gen: no pool slot given back twice (dgive 0): ok" || { echo "xe_gen: FAIL dgive ${dg:-missing}"; fail=1; }
[ $fail = 0 ] && { echo "xe_gen: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"; }
exit $fail
