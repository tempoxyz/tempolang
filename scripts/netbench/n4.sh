#!/usr/bin/env bash
# n4.sh: a 4-validator xe network on loopback, one box, each validator on its
# own 24 cores (cores 0-95), fed hot 0x76 expiring-nonce TIP-20 transfers
# (drivers/node_load.tl kind 8) through every validator's mempool file at
# RATE tx/s for SECS s, signed on cores 96+ before the feed starts.
# Inputs (PREP, made here when missing): tests/xe/multi.sh's genesis, keys
# and shares, with the gas limit at GAS (0xee6b2800, 4G). Per-validator logs
# in $W/validator-<i>/tempo-node.log (scripts/netbench/stages.py, heights.py),
# validator 0's block store kept as $W/keep.blocks (n4_replay.sh).
#
# The expiring-nonce ring holds 3M entries (adm_fast.tl AF_RING_CAP, the
# precompile's capacity) and a slot frees only once its valid_before has
# passed. Signing every transfer with valid_before 90 s after signing caps a
# run at 3M included transfers, whatever its rate. VW=<s> instead signs each
# transfer as if at the moment it is fed (the feed starts at a fixed time,
# LEAD s after signing starts) and valid for VW s, so slots free as the run
# goes and the ring never fills below ~3M / VW tx/s. VW defaults to 10, cut
# so that RATE * VW stays under 80% of the ring (2.4M: 8 s at 300k), and a
# VW with RATE * VW over 90% of it is refused (VW_OVER=1 runs it anyway):
# at 20 s the ring capped n4 at 150k tx/s, under the nodes' own ~170k. A
# shorter VW expires a transfer that waits longer than VW in a backlog, so
# RATE above what the nodes include loses transfers (lost= below), and full
# blocks with lost=0 need RATE at about the nodes' rate.
# VW=0: the old way (valid for VALID s, default 90, from signing).
#
# Host (the single-node recipe, scripts/bench/ab.sh host): sudo bash
# scripts/netbench/n4.sh host sets the performance governor, every idle state
# on, THP madvise, NUMA balancing off and every device interrupt on CPUs
# 96-191 (the validators run on 0-95); W must be on tmpfs (TMPFS=0 skips the
# check). The feed (the slices' appends to the four mempool files, every
# validator's, and the head polls) runs on FEED_CPUS (188-191), the signers
# on 96-191 before it.
#
# At the end it prints scripts/netbench/n4_steady.py's line: steady.py's
# window over validator 0's finalized blocks (tps, fill, full=<blocks at
# 32392>/<window blocks>) and lost=<fed - included>, then full_refused=<each
# validator's admission refusals for a full pool, XadRej.Full>: at RATE
# 300000 the pool ran at ~506k of its 524,288 slots and refused 177 to
# 7,783 a validator a run, and a mempool-file line refused so was dropped,
# so one all four refused was lost (TL_XE_S=1: lost=1 in 3 of 5 runs, Dec
# 15 2026). Such a line goes to today's path now (src-tl/xe/xe_in.tl
# xin_mf_redo), and TL_XE_MF_GAP=1 or TL_XE_S=1 stops the file's workers
# (workers + 3) rings short of full (xin_init): 0 to 3 refused a run. CHECK=1
# exits 1 unless lost=0 and full_refused is 0 on every validator.
#
# usage: W=<dir> VAL=<xe validator ELF> bash scripts/netbench/n4.sh
# VAL built as the bench builds xe (r3's roots linked):
#   STATE_FILES=xe FULL_R3=1 sh scripts/node-devnet/build-validator.sh seed/tlc VAL
# build-validator.sh links r3 by default only for STATE_FILES=full; an xe
# ELF without it ignores TL_FULL_R3=1 and roots inline on its consensus
# thread (n4, 23k-transaction blocks: the leader's root wait ~85 ms against
# ~8 ms with r3, 73.0k tx/s against 119.9k), so a VAL_ENV with TL_FULL_R3=1
# refuses such an ELF unless ROOT_INLINE=1.
# env: RATE (190000: above the nodes' ~154k on c7i.metal-48xl, so the pools
#      never run dry, and its backlog stays under VW, so none expire), SECS (30), TAIL (15), FEED_CPUS (188-191), VAL_ENV (TL_XE=3 TL_XE_MULTI=1
#      TL_SVER=1 TL_RX3=1 TL_FULL_R3=1 TL_STAGES=1), VAL_K (a build deadline,
#      the node input's "K <ms>"), VW (10, cut to the ring), LEAD (75), VALID (90), PREP
#      (/data/storage/n4prep), GAS (0xee6b2800)
set -uo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
if [ "${1:-}" = host ]; then
  [ "$(id -u)" = 0 ] || { echo "n4 host: run as root" >&2; exit 2; }
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done 2> /dev/null
  [ ! -w /sys/devices/system/cpu/intel_pstate/no_turbo ] || echo 0 > /sys/devices/system/cpu/intel_pstate/no_turbo
  for s in /sys/devices/system/cpu/cpu*/cpuidle/state*/disable; do echo 0 > "$s"; done 2> /dev/null
  echo madvise > /sys/kernel/mm/transparent_hugepage/enabled
  echo 0 > /proc/sys/kernel/numa_balancing
  systemctl stop irqbalance 2> /dev/null || :
  keep=$(python3 -c '
m = 0
for c in range(96, 192): m |= 1 << c
s = "%x" % m; s = s.zfill((len(s) + 7) // 8 * 8)
print(",".join(s[i:i + 8] for i in range(0, len(s), 8)))')
  for f in /proc/irq/*/smp_affinity; do echo "$keep" > "$f" 2> /dev/null || :; done
  echo "n4 host: governor $(sort -u /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2> /dev/null | tr '\n' ' ')irqs $keep numa_balancing $(cat /proc/sys/kernel/numa_balancing)"
  exit 0
fi
PREP=${PREP:-/data/storage/n4prep}; VAL=${VAL:?}; W=${W:?}
RATE=${RATE:-190000}; SECS=${SECS:-30}; B=19480
RING=3000000
if [ -z "${VW:-}" ]; then VW=$(( RING * 8 / 10 / RATE )); [ "$VW" -le 10 ] || VW=10; [ "$VW" -ge 1 ] || VW=1; fi
if [ "$VW" != 0 ] && [ $(( RATE * VW )) -gt $(( RING * 9 / 10 )) ] && [ "${VW_OVER:-0}" != 1 ]; then
  echo "n4: refused: RATE $RATE x VW $VW s = $(( RATE * VW )) is over 90% of the expiring-nonce ring ($RING): the ring, not the nodes, would cap the run (VW_OVER=1 runs it)" >&2; exit 2
fi
# TL_XE=4, the single-node default too: a follower verifies a peer block
# on xe's kernel (streamed and whole, xe/xe_x3v.tl) under TL_XE=4 as under
# TL_XE=3, its receipts on L (the sealer builds only the leader's). 6
# interleaved pairs on c7i.metal-48xl (Dec 11 2026), RATE 190000: TL_XE=3
# 153.0k tx/s, TL_XE=4 155.1k (+1.4%, 95% +-2.2%), lost 0 both, follower
# verify 19.0 and 18.8 ms a height; the TL_XE=4 chain replayed OK. Before,
# with the follower's verify off under TL_XE=4: 53.0k, 115 of 163 blocks
# empty, verify 183 ms a height. TL_XE=3 in VAL_ENV runs the old mode.
# TL_XE_SRC=1: the mempool files go through xe's intake (the front workers,
# src-tl/xe/xe_in.tl xin_mf_step), off the consensus thread; every
# validator takes every line, a peer's unfinalized block's transactions
# held back (node/pr_held.tl mh_x*). 6 interleaved pairs (Dec 12 2026,
# c7i.metal-48xl, RATE 190000): 159.1k -> 173.2k tx/s (+8.9%), lost 0
# both, build 77.2 -> 53.6 ms a height; the chain replayed OK. Since
# then the default on every validator (no TL_XE_MF): the lines that are not
# of the hot shape go to the consensus thread's mempool through a pipe. 6
# interleaved pairs against TL_XE_MF=1: 170.2k -> 170.8k (noise), lost 0.
# TL_X3_KW=2: the leader's hot-segment keys split with 2 key workers
# (xe/xe_x4.tl x4k_*, docs/engine/xe_par_exec.md section 5). 6 interleaved
# pairs on c7i.metal-48xl (Dec 13 2026, f126997c0, RATE 300000): 223.8k ->
# 227.7k tx/s (+1.7%, kw2 ahead in all 6 pairs), lost 1.13M -> 0.94M of 9M,
# block_mean 144.2 -> 141.2 ms, empty 0 -> 5 in one run; the TL_X3_KW=2
# chain replayed OK.
# TL_VLEAD=1 TL_VLEAD_MIN=16000: the next leader builds and holds n + 1 at its
# verdict on a peer's block n (node/val_glue.tl vg_vl, the TL_SLEAD machinery),
# proposed only if v + 1 opens on that parent; a held build of fewer than
# 16000 txs is dropped and the proposal builds as before. 6 interleaved pairs
# on c7i.metal-48xl (Dec 13 2026, RATE 300000): a4601a46a 230.9k -> 233.0k
# tx/s (+0.9%, 6/6), 97a01595e 228.2k -> 231.5k (+1.45%, 6/6); lost
# 0.85M -> 0.68M of 9M, block_mean 140.2 -> 139.0 ms, empty 0; replay OK.
# TL_VLEAD=1 alone (no MIN) built small blocks and lost (226.8k).
# TL_SV_VTRE=1: a stream's transactions root goes to TL_VTR's worker at its
# final part rather than at node_verify (node/val_glue.tl vg_sv_vtre), so
# the worker's ~35 ms runs beside the stream's last chunks: the streamed
# finish 11.6 -> 6.2 ms. 6 interleaved pairs on c7i.metal-48xl (Dec 13
# 2026, cf69a2896, RATE 300000): 231.4k -> 238.1k tx/s (+2.9%, 6/6), lost
# 0.75M -> 0.31M of 9M, block_mean 140.0 -> 136.0 ms, empty 0; replay OK.
# TL_SV_RDIRECT=1: a stream's receipts encoded straight into xe_seal.tl's
# region (xsl_ldput) instead of into the receipts trie and then copied
# there (xsl_lput): the consensus thread's receipts work per chunk halves.
# 6 interleaved pairs (Dec 13 2026, 67e4eb330, RATE 300000): 242.6k ->
# 248.4k tx/s (+2.4%, 6/6), lost 0.15M -> ~0 of 9M, block_mean 133.5 ->
# 130.4 ms, empty 0; replay OK.
# TL_R3_BATCH=1: the root stream's SLOT records to r3 (store/state_r3.tl
# sr3_stream1) publish each worker's ring head once per 32 records
# (store/r3.tl r3_slot_wq) instead of once a record. 6 interleaved pairs
# (Dec 13 2026, bc9b5c500, RATE 300000): 248.5k -> 250.3k tx/s (+0.7%,
# 6/6), block_mean 130.3 -> 129.4 ms, lost ~0; replay OK.
# TL_SVER_K=2048: a follower verifies up to 2048 transactions a
# node_idle pass (node/val_glue.tl VG_SV_K, 512) before polling the
# network again. 7 interleaved pairs (Dec 13 2026, d62920e26, RATE
# 300000): 245.1k -> 246.5k tx/s (+0.6%, 7/7), lost ~0; replay OK.
VAL_ENV=${VAL_ENV:-TL_XE=4 TL_XE_MULTI=1 TL_SVER=1 TL_RX3=1 TL_FULL_R3=1 TL_STAGES=1 TL_XE_SRC=1 TL_X3_KW=2 TL_VLEAD=1 TL_VLEAD_MIN=16000 TL_SV_VTRE=1 TL_SV_RDIRECT=1 TL_R3_BATCH=1 TL_SVER_K=2048}
# r3 linked: store/state_r3.tl's knob names are in the ELF (state_r3_none.tl has none)
case " $VAL_ENV " in *" TL_FULL_R3=1 "*)
  [ "${ROOT_INLINE:-0}" = 1 ] || grep -aq 'TL_FULL_R3_W=' "$VAL" || { echo "n4: refused: $VAL has no r3 (built without FULL_R3=1), so TL_FULL_R3=1 would root inline; rebuild with STATE_FILES=xe FULL_R3=1, or ROOT_INLINE=1 to measure inline roots on purpose" >&2; exit 2; } ;;
esac
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
if [ ! -s "$PREP/keys.all" ]; then
  mkdir -p "$PREP"
  one() { local o=$1; shift; for x in "$@"; do cat "$R/src-tl/$x"; printf '\n\034'; done | "$R/seed/tlc" build0 > "$o" && chmod +x "$o"; }
  one "$PREP/keys" rt.tl lib/os.tl sys.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl crypto/ecrecover.tl drivers/node_keys.tl
  one "$PREP/load" rt.tl lib/os.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl drivers/node_load.tl
  X=$(awk '$1 == "X" { print $2 }' "$R/tests/xe/multi4.txt")
  gzip -dc "$R/tests/node/pipe_devnet/genesis.json.gz" | jq --arg x "$X" --arg g "${GAS:-0xee6b2800}" '.extraData = $x | .gasLimit = $g' > "$PREP/genesis.json"
  sh "$R/src-tl/node/genesis.sh" "$PREP/genesis.json" - > "$PREP/g.lines"
  while read -r t i k s; do [ "$t" = S ] || continue; echo "$k" > "$PREP/key$i"; echo "$s" > "$PREP/share$i"; done < "$R/tests/xe/multi4.txt"
  "$PREP/keys" 0 1000 | awk '{ $4 = 1; print }' > "$PREP/keys.all"
fi
rm -rf "$W"; mkdir -p "$W/sig"
[ "${TMPFS:-1}" = 0 ] || [ "$(stat -f -c %T "$W")" = tmpfs ] || { echo "n4: refused: $W is not on tmpfs (sudo mount -t tmpfs; TMPFS=0 skips this)" >&2; exit 2; }
for f in genesis.json g.lines keys.all load; do cp "$PREP/$f" "$W/"; done
for i in 2 3 4 5; do cp "$PREP/key$i" "$PREP/share$i" "$W/"; done
cd "$W" || exit 1
q=0
for i in 2 3 4 5; do
  : > m$i
  { echo "M $W/m$i"; echo "H $((B + i))"; echo "G *"; [ -z "${VAL_K:-}" ] || echo "K $VAL_K"; echo "U 1"; cat g.lines; } > in$i
  c0=$((q * 24)); c1=$((c0 + 23))
  # shellcheck disable=SC2086
  setsid -f taskset -c $c0-$c1 env $VAL_ENV "$VAL" "8${i}00" "$(cat key$i)" share$i genesis.json 100000 j$i 2000 0 < in$i > o$i 2> e$i
  q=$((q + 1))
done
rpc() { curl -sf -m 10 -X POST -H 'content-type: application/json' --data-binary @- "http://127.0.0.1:$1"; }
head_of() { local h; h=$(printf '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | rpc $((B + $1)) | jq -r '.result // empty' 2> /dev/null); [ -n "$h" ] && echo $((h)) || echo 0; }
for _ in $(seq 1 240); do [ "$(head_of 2)" -ge 2 ] && [ "$(head_of 5)" -ge 2 ] && break; sleep 0.5; done
echo "n4: started, heads $(head_of 2) $(head_of 5)"
N=$((RATE * SECS)); J=96; per=$(( (N + J - 1) / J ))
t0=$(date +%s); TF=$(( t0 + ${LEAD:-75} ))
for j in $(seq 0 $((J - 1))); do
  # the feed takes sig/s0 first: s<j> goes out about j * SECS / J s in
  if [ "$VW" != 0 ]; then now=$(( TF + j * SECS / J )); vs=$VW; else now=$(date +%s); vs=${VALID:-90}; fi
  { echo "C 1337 40000000000 300000 $now $per $(( 1000000 * (j + 1) )) $vs 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat keys.all; } |
    taskset -c $((96 + j)) ./load | awk '$1 == "X" { print "T", $4 }' > sig/s$j &
done
wait
NS=$(cat sig/s* | wc -l)
echo "n4: signed $NS in $(( $(date +%s) - t0 )) s"
# in signing order: s0 s1 ... s95 (a glob gives s0 s1 s10 ... s19 s2 ..., so
# s5..s9 went out ~14-28 s in, past their valid_before at VW 10: ~300k of a
# 4.8M run expired at admission, and their gaps emptied blocks)
for j in $(seq 0 $((J - 1))); do cat sig/s$j; done | split -l $((RATE / 10)) -d -a 4 - sig/f
if [ "$VW" != 0 ]; then
  [ "$(date +%s)" -le "$TF" ] || echo "n4: signing ran past LEAD ($(( $(date +%s) - TF )) s late): raise LEAD"
  while [ "$(date +%s)" -lt "$TF" ]; do sleep 0.2; done
fi
taskset -pc "${FEED_CPUS:-188-191}" $$ > /dev/null
# STALL="<i>:<at>:<dur> ..." (a test of view changes and forks): validator
# <i> (2..5) stopped (SIGSTOP of its main process) <at> s into the feed for
# <dur> s, then continued: its peers time its views out meanwhile, and it
# comes back behind them, perhaps holding a block they went past
for st in ${STALL:-}; do
  IFS=: read -r si sa sd <<< "$st"
  ( sleep "$sa"; p=$(pgrep -o -f "^$VAL 8${si}00 "); [ -n "$p" ] || exit 0
    kill -STOP "$p"; echo "n4: stalled validator $si (pid $p) for $sd s"; sleep "$sd"; kill -CONT "$p" ) &
done
h0=$(head_of 2); ts=$(date +%s%3N)
k=0
for f in sig/f*; do
  for i in 2 3 4 5; do cat "$f" >> m$i; done
  k=$((k + 1)); nx=$((ts + k * 100)); now=$(date +%s%3N)
  [ $nx -le "$now" ] || sleep "$(awk -v d=$((nx - now)) 'BEGIN { printf "%.3f", d / 1000 }')"
done
echo "n4: fed $k slices in $(( $(date +%s%3N) - ts )) ms from height $h0"
sleep "${TAIL:-15}"
echo "n4: heads $(head_of 2) $(head_of 3) $(head_of 4) $(head_of 5)"
for p in $(pgrep -x "$(basename "$VAL")"); do kill -9 "$p" 2> /dev/null; done
for i in 2 3 4 5; do v=$((i - 2)); mkdir -p validator-$v; { echo 'Started tempo-node.service'; cat o$i e$i; } > validator-$v/tempo-node.log; done
# the journals (j<i>.blocks, ~2 GB a validator a run) go, keep.blocks stays
cp j2.blocks keep.blocks 2> /dev/null; rm -rf sig j? j?.* m?
ST=$(python3 "$R/scripts/netbench/n4_steady.py" "$W" "$NS")
# admission's full-pool refusals (XadRej.Full, reason 10 of the "node: xin"
# stats line's refused list) per validator: a mempool-file line refused so
# takes today's path (xin_mf_redo), work the workers' threshold should spare
FR=$(for i in 0 1 2 3; do grep -a 'node: xin in/adm' "validator-$i/tempo-node.log" | tail -n 1 | awk '{ n = 0; for (i = 1; i < NF; i++) if ($i == "refused") for (j = i + 1; j <= NF && $j ~ /^[0-9]+:[0-9]+$/; j++) { split($j, a, ":"); if (a[1] == 10) n = a[2] }; print n + 0 }'; done | paste -sd/)
echo "n4: RATE $RATE VW $VW: $ST full_refused=${FR:-?}"
# CHECK=1: exit 1 unless every fed transfer was included and no validator
# refused one for a full pool (TL_XE_MF_GAP=1 or TL_XE_S=1 keeps the file's
# workers (workers + 3) rings short of full, src-tl/xe/xe_in.tl xin_init)
if [ "${CHECK:-0}" = 1 ]; then
  echo "$ST" | grep -q ' lost=0$' && [ "$(echo "$FR" | tr '/' '\n' | awk '{ s += $1 } END { print s + 0 }')" = 0 ] || { echo "n4: CHECK failed: lost or full-pool refusals (full_refused=$FR)" >&2; exit 1; }
fi
