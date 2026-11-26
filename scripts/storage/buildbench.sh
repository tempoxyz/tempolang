#!/bin/sh
# The disk2 builder's own cost, without txgen at load time, RPC or intake
# (docs/REAL_STATE.md, "Build bench"): a lone validator on a copy of an
# imported datadir, its mempool fed straight from the node input's
# "M <file>" (scripts/harness/tempo writes that line when the node runs
# without --http), filled at once with COUNT pre-signed TIP-20 transfers.
# The node then builds full blocks until the pool is empty. Its own
# per-block "P" lines (node/val_glue.tl node_propose) give each block's
# transactions, build (b), selection (s) and execution (x) ms, and its
# merge, root and seal us.
#   scripts/storage/buildbench.sh <impl> <dataset>
#   ROUNDS=3 CPUS=0-7 MEM_CAP=24G COLD=1 scripts/storage/buildbench.sh tempolang@disk2 bloat10gf
# The transfers are txgen's tip20 preset (tempo's contrib/bench/txgen
# presets: random senders and recipients among ACCOUNTS_TX of txgen's
# mnemonic, which generate-state-bloat funds, 4 tokens, fee token pathUSD),
# from txgen-tempo generate with a fixed SEED, so every round and every
# build gets the same transfers:
#   NONCE=expiring  txgen's load (TIP-1106 expiring nonces, as load.sh runs
#                   it). They are valid for at most 30 s, so each round signs
#                   them after the node answers (about 1.5 s for 120k) and
#                   feeds them at once: WARM + COUNT must be built within
#                   30 s, which a disk2 node at ~3k transfers a block does
#                   not (the rest expire), so its rounds measure fewer blocks.
#   NONCE=protocol  sequential nonces (the default): a fixed set, signed
#                   once per dataset and reused by every round.
# Per round, from the blocks of at least MIN_TXS transactions (the full
# ones): their count, the median transactions, b, s, x, merge, root and
# seal, execution and build us per transaction, and how many of COUNT were
# included (expired or refused ones are not). Each value is emitted as axis
# "build" (scripts/storage/lib.sh's JSON lines, to $SB_OUT when set) and a
# RESULT line. The datadir copy is deleted after the round.
# WARM more transfers go first in the same feed (the same signed sequence,
# so protocol nonces stay contiguous); the blocks holding them are not
# measured.
# Env: COUNT (80000), WARM (40000; WARM + COUNT at most 130,000: the
#   mempool holds 131,072), NONCE
#   (protocol), SEED (1),
#   ACCOUNTS_TX (1000), MIN_TXS (1000), ROUNDS (1), TIMEOUT (300 s a round),
#   EMPTY_BLOCKS (5), TL_SPEC (0: no speculative child builds), TXGEN_TEMPO_BIN, TXGEN_WORKERS (8), TXGEN_CPUS, and
#   the method's CPUS, MEM_CAP, COLD, SB_CG_ROOT; the reference's source at
#   $SD/src/tempo (its txgen presets and bench-e2e.nu).
set -eu
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/impl.sh"
impl=$1; ds=$2
case $impl in tempolang*) ;; *) sb_die "buildbench: tempolang only" ;; esac
label=; case $impl in *@*) label=${impl#*@} ;; esac
if [ -n "$label" ]; then L=$(echo "$label" | tr 'a-z-' 'A-Z_'); eval "TL_FRONT=\${TL_FRONT_$L:-\${TL_FRONT:-}}"; export TL_FRONT; fi
SB_LABEL=$impl; export SB_LABEL
bin=$(impl_bin tempolang); src=$(impl_datadir tempolang "$ds")
[ -n "$bin" ] && [ -d "$src" ] || sb_die "buildbench: no bundle (TL_FRONT_<LABEL>) or no datadir $src (import it first)"
COUNT=${COUNT:-80000}; WARM=${WARM:-40000}; NONCE=${NONCE:-protocol}; SEED=${SEED:-1}; ACC=${ACCOUNTS_TX:-1000}
MIN_TXS=${MIN_TXS:-1000}; ROUNDS=${ROUNDS:-1}; TIMEOUT=${TIMEOUT:-300}
case $NONCE in expiring|protocol) ;; *) sb_die "buildbench: NONCE is expiring or protocol" ;; esac
[ -x "${TXGEN_TEMPO_BIN:-}" ] || sb_die "buildbench: no TXGEN_TEMPO_BIN"
SB_IMPL_VERSION=$(sb_impl_version tempolang "$bin")
# No speculative builds (the front's TL_SPEC, the node input's "P 0"): with
# the whole pool present the validator builds most blocks in a forked child
# (P lines' pre=1), a path txgen's loads never take (pre=0 in every load
# block), whose copy-on-write faults make it ~3x slower per transaction.
export TL_SPEC=${TL_SPEC:-0}
mkdir -p "$SD/logs" "$SD/buildbench"
nd=$(impl_lone_devnet "$ds" "$SD/logs/buildbench-$ds")
chain=$(jq -r .config.chainId "$nd/genesis.json")
P=$SD/src/tempo/contrib/bench/txgen/presets/tip20
[ -d "$P" ] || sb_die "buildbench: no txgen presets at $P (scripts/storage/setup.sh bin)"
spec=$SD/buildbench/spec-$NONCE-$chain.yml
{
  echo "include:"
  for f in base recipient-users fee-token-pathusd auth-direct nonce-$NONCE; do echo "  - $P/$f.yml"; done
  echo "merge:"; echo "  chain_id: $chain"
  if [ "$NONCE" = expiring ]; then printf '  templates:\n    tip20_transfer:\n      valid_for_secs: 30\n'; fi
} > "$spec"
export TXGEN_ACCOUNTS=$ACC
TXGEN_TIP20_TOKENS='["0x20c0000000000000000000000000000000000000","0x20c0000000000000000000000000000000000001","0x20c0000000000000000000000000000000000002","0x20c0000000000000000000000000000000000003"]'
export TXGEN_TIP20_TOKENS
gen() { # gen OUT [N SEED]: N (COUNT) signed transfers, one 0x-hex line each
  _n=${2:-$COUNT}; _s=${3:-$SEED}
  ${TXGEN_CPUS:+taskset -c $TXGEN_CPUS} "$TXGEN_TEMPO_BIN" generate --spec "$spec" --count "$_n" --seed "$_s" \
    --signing-workers "${TXGEN_WORKERS:-8}" -o "$1.json" > "$1.gen" 2>&1 || { tail -3 "$1.gen" >&2; sb_die "buildbench: txgen generate failed"; }
  jq -r 'select(.phase == "workload") | .raw' "$1.json" > "$1"; rm -f "$1.json"
  [ "$(wc -l < "$1")" = "$_n" ] || sb_die "buildbench: txgen wrote $(wc -l < "$1") of $_n"
}
[ $((WARM + COUNT)) -le 130000 ] || sb_die "buildbench: WARM + COUNT over the mempool's 131,072"
fixed=$SD/buildbench/tx-protocol-$chain-$ACC-$SEED-$((WARM + COUNT))
if [ "$NONCE" = protocol ] && [ ! -s "$fixed" ]; then gen "$fixed" $((WARM + COUNT)); fi
# until EMPTY_BLOCKS blocks in a row carry nothing after the first full one
# past P line p0 of $log (or TIMEOUT)
drained() { # p0
  _end=$(( $(sb_now_ms) + TIMEOUT * 1000 ))
  while kill -0 "$SB_PID" 2> /dev/null && [ "$(sb_now_ms)" -lt $_end ]; do
    sb_sample > /dev/null
    grep '^P ' "$log" | tail -n +"$(($1 + 1))" | awk -v e="${EMPTY_BLOCKS:-5}" '
      { t = 0; for (i = 4; i <= NF; i++) if ($i ~ /^t=/) t = substr($i, 3) + 0 }
      t > 0 { seen = 1; z = 0; next } seen { z++ } END { exit !(seen && z >= e) }' && return 0
    sleep 0.5
  done
  return 1
}
# the node's argv: bench-e2e.nu's (txgen.nu node-args), without the RPC
tnu() { (cd "$SD/src/tempo" && nu -I "$SD/src/tempo" "$SB_ROOT/scripts/storage/txgen.nu" "$@"); }
r=0
while [ $r -lt "$ROUNDS" ]; do
  r=$((r + 1))
  log=$SD/logs/buildbench-$impl-$ds-$(date +%s).log; out=$log.d; mkdir -p "$out"
  dd=$SD/dd/buildbench-$impl-$ds
  rm -rf "$dd"; cp -a "$src" "$dd"
  "$bin" regenesis --chain "$nd/genesis.json" --datadir "$dd" --sync-validator-config-v2 > "$log.regenesis" 2>&1 ||
    sb_die "buildbench: regenesis failed ($log.regenesis)"
  tnu node-args --tempo-bin "$bin" --genesis "$nd/genesis.json" --datadir "$dd" --log-dir "$out/node" \
    --keys "$nd/127.0.0.1:8000" --http-port 18545 > "$out/argv.raw" 2> "$out/argv.removed"
  awk 'f; /^ARGV$/ { f = 1 }' "$out/argv.raw" | awk '
    /^--(http|ws)$/ { next }
    /^--(http|ws)\./ { skip = 1; next }
    skip { skip = 0; next }
    { print }' > "$out/argv"
  set --; while IFS= read -r a || [ -n "$a" ]; do set -- "$@" "$a"; done < "$out/argv"
  SB_DIR=$dd sb_start "$log" "$bin" "$@"
  stopped=0
  trap '[ $stopped = 1 ] || sb_stop; for _p in "$dd" "$nd/127.0.0.1:8000"; do pkill -9 -f -- "$_p" 2> /dev/null || :; done; rm -rf "$dd"' EXIT
  # ready: the node finalized its second block
  end=$(( $(sb_now_ms) + 600000 ))
  while ! grep -q '^F 2 ' "$log" 2> /dev/null; do
    kill -0 "$SB_PID" 2> /dev/null && [ "$(sb_now_ms)" -lt $end ] || { tail -5 "$log" >&2; sb_die "buildbench: the node did not start ($log)"; }
    sleep 0.2
  done
  mp=$(dirname "$(sed -n 's/.*node input \([^ ]*\) .*/\1/p' "$log" | head -n 1)")/mempool
  [ -f "$mp" ] || sb_die "buildbench: no mempool file $mp (the node must run without --http)"
  # WARM + COUNT transfers in one feed: the blocks that include the first
  # WARM are the warm-up (records loaded, and the builder's selection cap,
  # propose.tl pr_selcap, which starts low on an idle node and grows each
  # full block, reaching its steady size), the rest are measured
  tx=$out/tx
  if [ "$NONCE" = expiring ]; then gen "$tx" $((WARM + COUNT)); else cp "$fixed" "$tx"; fi
  p0=$(grep -c '^P ' "$log" || :)
  t0=$(sb_now_ms)
  cat "$tx" >> "$mp"
  drained "$p0" || echo "buildbench: the pool did not drain in $TIMEOUT s" >&2
  wall=$(( $(sb_now_ms) - t0 ))
  sb_stop; stopped=1
  for _p in "$dd" "$nd/127.0.0.1:8000"; do pkill -9 -f -- "$_p" 2> /dev/null || :; done
  rm -rf "$dd"; trap - EXIT
  grep '^P ' "$log" | tail -n +"$((p0 + 1))" > "$out/blocks"
  awk -v min="$MIN_TXS" -v count="$COUNT" -v warm="$WARM" -v wall="$wall" '
    function med(a, n,   i, j, t) { for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
      return n ? (n % 2 ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2) : "" }
    { delete v; for (i = 4; i <= NF; i++) { k = $i; sub(/=.*/, "", k); x = $i; sub(/^[^=]*=/, "", x); v[k] = x + 0 }
      inc += v["t"]
      if (inc - v["t"] < warm) { winc = inc; next }   # a warm-up block
      if (v["t"] < min) next
      n++; T[n] = v["t"]; B[n] = v["b"]; S[n] = v["s"]; X[n] = v["x"]
      M[n] = v["merge_us"] / 1000; R[n] = v["root_us"] / 1000; E[n] = v["seal_us"] / 1000
      XU[n] = v["x"] * 1000 / v["t"]; BU[n] = v["b"] * 1000 / v["t"]; C[n] = v["c"] }
    END {
      printf "full_blocks %d\nincluded %d\nfed %d\nwall_ms %d\n", n, inc - winc, count, wall
      if (!n) exit
      printf "txs_p50 %s\nbuild_ms_p50 %s\nselect_ms_p50 %s\nexec_ms_p50 %s\nmerge_ms_p50 %s\nroot_ms_p50 %s\nseal_ms_p50 %s\n", med(T, n), med(B, n), med(S, n), med(X, n), med(M, n), med(R, n), med(E, n)
      printf "exec_us_per_tx_p50 %.1f\nbuild_us_per_tx_p50 %.1f\nselcap_p50 %s\n", med(XU, n), med(BU, n), med(C, n) }' "$out/blocks" > "$out/sum"
  while read -r m v; do
    case $m in *_ms*|wall_ms) u=ms ;; *_us_*) u=us ;; *) u=1 ;; esac
    sb_emit build "$impl" "$ds" "$m" "$v" "$u"
  done < "$out/sum"
  sb_emit build "$impl" "$ds" nonce_expiring "$([ "$NONCE" = expiring ] && echo 1 || echo 0)" bool
  sb_emit build "$impl" "$ds" cpu_ms "$SB_CPU_MS" ms
  sb_emit build "$impl" "$ds" oom "$SB_OOM" bool
  echo "RESULT buildbench round=$r impl=$impl ds=$ds nonce=$NONCE $(tr '\n' ' ' < "$out/sum")log=$log"
done
