#!/bin/bash
# The RPC store's filer process (src-tl/xe/xe_fin.tl, TL_XE_FIN_W=1): a
# lone STATE_FILES=xe validator whose committed blocks go to the JSON-RPC's
# store through the filer (the leader only copies each block and its kept
# receipts to it, and files the records it returns), on
# tests/node/pipe_devnet's one-validator genesis with nothing fed from the
# node input (NOFEED=1). Two arms:
#  - in: tests/xe/in.sh's calls (tests/xe/in_send.sh, LONE_HOOK) with xe's
#    intake (TL_XE_SRC=1): every admitted transaction landed with its
#    receipt, its poller found every block eth_blockNumber reported
#    readable at once with a receipt for each of its transactions, every
#    block from 1 to the head served and the first block's receipts, REF
#    (STATE_FILES=full) imported the chain read over the RPC with every root
#    checked (pipe_devnet step 2), and the filer ran (its startup line)
#    as the log dictionary's one writer: the ring file-backed, and no
#    receipt-log encoder process beside it (TL_XE_FIN_W=1 supersedes
#    TL_RPC_LZW: the startup line's "lzw 0"), its ring sized from
#    TL_RPC_KEEP_S=40 at TL_RPC_TPS=100000 (node/rpc.tl rs_cap_for: 512 x
#    100,000 x 40 = 2,048,000,000 bytes, at most 1/16 of a memory.max
#    below the RAM, its startup line);
#  - big: tests/xe/big.sh's arm in the scoreboard mode (TL_XE=3,
#    TL_FULL_R3=1): a block of MIN_BIG (30,000) or more transactions read
#    whole over the RPC (tests/xe/big_send.sh) and REF's
#    eth_getBlockByNumber and eth_getBlockReceipts for it the same JSON as
#    the xe validator's (tests/xe/big_ref.sh), REF replaying the chain with
#    every root checked; with neither set, its ring is rs_cap_for's
#    default, 180 s at 64,000 tx/s, x 8/7 for the stage (6,740,858,880 bytes).
#  - evict: the finalize stage (xe_fin.tl xfs_*: the filer the store's only
#    writer, the leader replaying its notices on its own view) on a store
#    far smaller than the run (EV_RING ring bytes on the H line, VAL_RING;
#    TL_XE_FIN_LCAP=EV_LCAP for the summary ring), so records and summaries
#    are evicted all along while tests/xe/evict_send.sh's reader
#    (tests/xe/evict_read.py) walks the oldest blocks still held: no
#    answer torn (each block, its receipts and transaction count in one
#    batch, the block by hash, its transactions and receipts by hash whole
#    or null), every block eth_blockNumber reported readable with its
#    receipts, the last round landed, block 1's record evicted, floors
#    published (the xfw line's floors=), the validator alive.
# The receipts read in the first two arms carry log values the filer added to the
# shared dictionary after the fork (each transfer's recipient), decoded by
# the leader's RPC against the shared count (node/rpc_logz.tl lz_cnt): a
# stale count would halt the node at the first such read.
# usage: bash tests/xe/fin.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), N (40), NG (30),
#        N_BIG (34000), MIN_BIG (30000), EV_RING (131072), EV_LCAP (65536),
#        ARMS (in big evict), W (work dir, kept with KEEP=1 or on failure)
set -euo pipefail
# (a check reads a log with grep -qs FILES, not cat | grep -q: under
# pipefail, grep -q's early exit makes cat's write fail once a log is long)
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_fin.XXXXXX")}
mkdir -p "$W"
N=${N:-40}; NG=${NG:-30}; N_BIG=${N_BIG:-34000}; MIN_BIG=${MIN_BIG:-30000}
EV_RING=${EV_RING:-131072}; EV_LCAP=${EV_LCAP:-65536}; ARMS=${ARMS:-in big evict}
arm() { case " $ARMS " in *" $1 "*) return 0 ;; esac; return 1; }
export N NG N_BIG MIN_BIG
t0=$(date +%s)
fail=0
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_fin: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
# six consecutive free ports (tests/xe/in.sh's)
freebase() {
  local b n=0
  b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % 3000) * 10 ))
  while [ $n -lt 300 ]; do
    if ! ss -Htln 2> /dev/null | awk '{ print $4 }' | sed 's/.*://' | grep -qx "$b\|$((b + 1))\|$((b + 2))\|$((b + 3))\|$((b + 4))\|$((b + 5))"; then echo "$b"; return; fi
    b=$((b + 10)); [ $b -lt 50000 ] || b=20000; n=$((n + 1))
  done
  echo "$b"
}
PD=
killtree() { local c; for c in $(pgrep -P "$1" 2> /dev/null); do killtree "$c"; done; kill -TERM "$1" 2> /dev/null; }
trap '[ -z "$PD" ] || { killtree "$PD"; wait "$PD" 2> /dev/null; }' EXIT
trap 'exit 1' INT TERM HUP

# ---- in: xe's intake, the visibility poller, REF's import of the RPC chain
if arm in; then
b=$(freebase)
VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=${IN_TIMEOUT:-600} \
KEEP=1 W=$W/in VAL=$VAL REF=$REF VAL_STATE=full STEPS="1 2" VAL_ENV="TL_XE_SRC=1 TL_XE_FIN_W=1 TL_RPC_KEEP_S=40 TL_RPC_TPS=100000" ACCOUNTS=20 PER=1 EXP=0 NOFEED=1 \
  LONE_HOOK=tests/xe/in_send.sh bash tests/node/pipe_devnet/run.sh > "$W/in.log" 2>&1 &
PD=$!
wait "$PD" || :
PD=
o=$W/in/lone
if grep -q '^pipe_devnet: ok' "$W/in.log"; then echo "xe_fin: in: lone run: ok"; else echo "xe_fin: FAIL in: lone run: $(grep '^FAIL' "$W/in.log" | head -3 | tr '\n' ' ')"; fail=1; fi
[ ! -s "$o.hookerr" ] || { echo "xe_fin: FAIL in: in_send.sh: $(head -n 3 "$o.hookerr" | tr '\n' ' ')"; fail=1; }
grep -q 'REF imported its rpc chain.*all_ok' "$W/in.log" && echo "xe_fin: in: $(grep -o 'REF imported its rpc chain[^(]*' "$W/in.log" | head -1): ok" || { echo "xe_fin: FAIL in: REF did not import the chain read over the RPC"; fail=1; }
if grep -qs '^node: xfw filer process [0-9]' "$o.out" "$o.err"; then echo "xe_fin: in: the filer process ran: ok"
else echo "xe_fin: FAIL in: no filer process (node: xfw filer process)"; fail=1; fi
# one writer of the log dictionary: with the filer on and the RPC ring
# file-backed (where the receipt-log encoder process would fork,
# node/rpc_logz.tl lzw_want), no encoder process starts (lzw 0)
if grep -qs '^node: rpc_ring [0-9]* file ' "$o.out" "$o.err"; then
  if grep -qs '^node: xfw filer process [0-9]* lzw 0$' "$o.out" "$o.err"; then echo "xe_fin: in: one dictionary writer, no encoder process beside the filer: ok"
  else echo "xe_fin: FAIL in: an encoder process beside the filer ($(grep -hs -m1 '^node: xfw filer process' "$o.out" "$o.err" || :))"; fail=1; fi
else echo "xe_fin: FAIL in: the RPC ring is not file-backed, so the one-writer check proves nothing"; fail=1; fi
# the ring's retention: TL_RPC_KEEP_S x TL_RPC_TPS x 512 bytes (TL_RPC_TPS
# x 8/7 here: the finalize stage keeps 7/8 of the ring, node/rpc.tl), at most
# 1/16 of the cgroup's memory.max when that is below the RAM, at least 1.5 GiB
ring_want() {
  local c=$1 p m b ram
  ram=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
  p=$(sed -n 's/^0:://p' /proc/self/cgroup); m=
  while :; do
    b=$(cat "/sys/fs/cgroup$p/memory.max" 2> /dev/null || :)
    case $b in ''|max) ;; *) b=$((b / 1048576)); [ -n "$m" ] && [ "$m" -le "$b" ] || m=$b ;; esac
    [ -n "$p" ] && [ "$p" != / ] || break; p=${p%/*}
  done
  [ -z "$m" ] || [ "$m" -ge "$ram" ] || [ "$c" -le $((m * 1048576 / 16)) ] || c=$((m * 1048576 / 16))
  [ "$c" -ge 1610612736 ] || c=1610612736
  echo "$c"
}
rl=$(grep -hs '^node: rpc_ring ' "$o.out" "$o.err" | awk 'NR == 1 { print $3 }')
rw=$(ring_want $((40 * 512 * ((100000 * 8 + 6) / 7))))
[ "$rl" = "$rw" ] && echo "xe_fin: in: the ring keeps 40 s at 100,000 tx/s with the stage's eighth ($rl bytes): ok" || { echo "xe_fin: FAIL in: ring ${rl:-none} bytes, not $rw (40 s x 100,000 tx/s x 512, the cgroup's cap)"; fail=1; }
# the admitted, less in_send.sh's U underpriced ones (their lines in
# $o.under): answered with their hash, refused by admission for their fee,
# never landed (tests/xe/in.sh's count)
A=$(awk -v l="$(tr '\n' ' ' < "$o.under" 2> /dev/null)" 'BEGIN { n = split(l, x, " "); for (j = 1; j <= n; j++) u[x[j]] = 1 } !(FNR in u)' "$o.ans" 2> /dev/null | grep -c '"result":"0x' || :)
l=$(cat "$o.landed" 2> /dev/null || echo 0)
[ "${A:-0}" -gt "$N" ] && [ "$l" = "$A" ] && echo "xe_fin: in: all $A admitted landed: ok" || { echo "xe_fin: FAIL in: $l of ${A:-0} admitted landed"; fail=1; }
read -r rc rb < "$o.rpc" 2> /dev/null || { rc=0; rb=1; }
[ "${rc:-0}" -gt 0 ] && [ "${rb:-1}" = 0 ] && echo "xe_fin: in: every reported block readable with its receipts: ok ($rc checks)" || { echo "xe_fin: FAIL in: RPC reads: $rc checks, $rb failed: $(head -n 3 "$o.rpcbad" 2> /dev/null | tr '\n' ' ')"; fail=1; }
read -r kb km kr kmr < "$o.keep" 2> /dev/null || { kb=0; km=1; kr=0; kmr=1; }
[ "$km" = 0 ] && [ "$kmr" = 0 ] && [ "$kr" -gt 0 ] && echo "xe_fin: in: blocks 1..$kb all served, the first block's $kr receipts: ok" || { echo "xe_fin: FAIL in: of blocks 1..$kb $km missing, of the first block's $kr receipts $kmr missing: $(head -n 3 "$o.keepbad" 2> /dev/null | tr '\n' ' ')"; fail=1; }
fi

# ---- big: a block of 30,000+ transactions, its JSON against REF's
if arm big; then
KEEP=1 W=$W/big VAL=$VAL REF=$REF VAL_STATE=full VAL_ENV="TL_XE_SRC=1 TL_XE=3 TL_FULL_R3=1 TL_XE_FIN_W=1" STEPS="1 2" NOFEED=1 \
  VAL_T=${VAL_T:-6000} VAL_K=${VAL_K:-3000} GAS_LIMIT=${GAS_LIMIT:-4000000000} \
  LONE_HOOK=tests/xe/big_send.sh STORE_HOOK=tests/xe/big_ref.sh bash tests/node/pipe_devnet/run.sh > "$W/big.log" 2>&1 &
PD=$!
wait "$PD" || :
PD=
grep -E '^(big_send: |big_ref: )' "$W/big.log" | sed 's/^/xe_fin: big: /'
grep -q '^pipe_devnet: ok' "$W/big.log" || { echo "xe_fin: FAIL big: $(grep '^FAIL' "$W/big.log" | head -3 | tr '\n' ' ')"; fail=1; }
grep -q '^big_send: ok   the validator alive' "$W/big.log" || { echo "xe_fin: FAIL big: big_send.sh did not finish"; fail=1; }
[ "$(grep -c '^big_ref: ok' "$W/big.log" || :)" = 2 ] || { echo "xe_fin: FAIL big: big_ref.sh: REF's answers not compared"; fail=1; }
grep -q 'REF imported its rpc chain.*all_ok\|REF replayed its block store.*every root checked' "$W/big.log" || { echo "xe_fin: FAIL big: REF did not check its chain's roots"; fail=1; }
grep -qs '^node: xfw filer process [0-9]' "$W/big/lone.out" "$W/big/lone.err" || { echo "xe_fin: FAIL big: no filer process"; fail=1; }
rl=$(grep -hs '^node: rpc_ring ' "$W/big/lone.out" "$W/big/lone.err" | awk 'NR == 1 { print $3 }')
rw=$(ring_want $((180 * 512 * ((64000 * 8 + 6) / 7))))
[ "$rl" = "$rw" ] && echo "xe_fin: big: the default ring keeps 180 s at 64,000 tx/s with the stage's eighth ($rl bytes): ok" || { echo "xe_fin: FAIL big: default ring ${rl:-none} bytes, not $rw"; fail=1; }
n=$(sed -n 's/^big_send: ok   the biggest block, [0-9]*, holds \([0-9]*\) .*/\1/p' "$W/big.log" | head -1)
fi

# ---- evict: the finalize stage on a small store, its oldest blocks read as they go
if arm evict; then
b=$(freebase)
VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=${IN_TIMEOUT:-600} \
KEEP=1 W=$W/evict VAL=$VAL REF=$REF VAL_STATE=full STEPS=1 VAL_ENV="TL_XE_SRC=1 TL_XE_FIN_W=1 TL_XE_FIN_LCAP=$EV_LCAP" VAL_RING=$EV_RING NOFEED=1 \
  LONE_HOOK=tests/xe/evict_send.sh bash tests/node/pipe_devnet/run.sh > "$W/evict.log" 2>&1 &
PD=$!
wait "$PD" || :
PD=
o=$W/evict/lone
grep -h '^evict_send: ' "$W/evict.log" | sed 's/^/xe_fin: evict: /'
[ ! -s "$o.hookerr" ] || { echo "xe_fin: FAIL evict: evict_send.sh: $(head -n 3 "$o.hookerr" | tr '\n' ' ')"; fail=1; }
read -r ec et ez ehc ehb eg ep < "$o.ev" 2> /dev/null || { ec=0; et=1; ez=0; ehc=0; ehb=1; eg=0; ep=1; }
[ "$ec" -gt 1000 ] && [ "$et" = 0 ] && echo "xe_fin: evict: $ec answers of the oldest blocks as they were evicted, none torn ($ez null): ok" || { echo "xe_fin: FAIL evict: $et torn of $ec: $(grep -v '^head' "$o.evbad" 2> /dev/null | head -n 3 | tr '\n' ' ')"; fail=1; }
[ "$ehc" -gt 0 ] && [ "$ehb" = 0 ] && echo "xe_fin: evict: every reported block readable with its receipts: ok ($ehc checks)" || { echo "xe_fin: FAIL evict: head reads: $ehb of $ehc failed: $(grep '^head' "$o.evbad" 2> /dev/null | head -n 3 | tr '\n' ' ')"; fail=1; }
[ "$eg" = "$ep" ] && echo "xe_fin: evict: the last round's $ep landed: ok" || { echo "xe_fin: FAIL evict: the last round: $eg of $ep landed"; fail=1; }
read -r _ el egone < "$o.evend" 2> /dev/null || { el=0; egone=0; }
[ "$egone" = 1 ] && echo "xe_fin: evict: block 1's record evicted (its summary held: $el): ok" || { echo "xe_fin: FAIL evict: block 1's record still held: the ring never wrapped"; fail=1; }
xl=$(grep -h '^node: xfw posted' "$o.out" "$o.err" 2> /dev/null | tail -n 1)
fl=$(echo "$xl" | sed -n 's/.* floors=\([0-9]*\).*/\1/p')
[ -n "$fl" ] && [ "$fl" -gt 0 ] && echo "xe_fin: evict: the filer filed the store, $fl floors published: ok ($xl)" || { echo "xe_fin: FAIL evict: no floor published (the stage off?): $xl"; fail=1; }
fi
echo "xe_fin: $(( $(date +%s) - t0 )) s"
if [ $fail = 0 ]; then echo "xe_fin: ok (the filer's records served and compared, a block of ${n:-?} transactions)"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_fin: FAIL (work dir $W)"; fi
exit $fail
