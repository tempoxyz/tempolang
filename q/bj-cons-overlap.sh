#!/usr/bin/env bash
# bj-cons-overlap (agent 166, from bj-ceiling): does overlapping a height's
# consensus with the next height's build raise blocks/s? 4 tl validators,
# the RPC hold on (main's default), the lane/loadgen generator pinned,
# SECS 195 (a 180 s window), arms interleaved N=3 at 60k and 90k requested:
#   main  origin/main
#   co    lane/cons-overlap (CO_REF) with CO_ENV (default TL_OVERLAP=1: the
#         speculative child streams its selection while it executes, the
#         peers rebuild alongside it and fork their next block on the
#         rebuilt one: val_glue.tl vg_co)
#   base  lane/cons-overlap without the flag (ARMS="base:60000 ..."): its
#         other changes alone (speculative builds across epochs)
# Both arms run with TL_TRACE=8; besides bj-ceiling's RESULT lines (props,
# stages, table, agree, catch-up with KILL_AT/RESTART_AT) each run prints
#   overlap: per height, the next leader's verify/rebuild, notarization,
#     build start and proposal against the proposal of the height before
#     (function overlap below)
# and keeps the validators' TB and P lines in W/tb-<arm>-<rate>-<unix>.gz.
# The bench genesis keeps its 500M block gas limit (15,991 transfers a
# block); GAS_LIMIT=<gas> with a new W measures another, to be reported
# apart. MAIN_BIN / CO_BIN use prebuilt validators instead of building.
# TL_REPO (default the GitHub repository) is cloned into W/tl.
# 24-core slot (CPU_OFF..CPU_OFF+CPUS-1 when CPU_OFF is set), BUDGET seconds
# (default 9000). Copy the log to box-res-<box>/bj-cons-overlap.log.
set -u
W=${W:-$HOME/tlco}; T0=$(date +%s); BUDGET=${BUDGET:-9000}; STEP_S=${STEP_S:-600}; BASE=${BASE:-20000}; mkdir -p "$W"; cd "$W"
: > "$W/all.log"; exec > >(tee -a "$W/all.log") 2>&1
[ -z "${CPU_OFF:-}" ] || taskset -pc "$CPU_OFF-$((CPU_OFF + ${CPUS:-24} - 1))" $$ > /dev/null
ACCOUNTS=${ACCOUNTS:-12000}; SECS=${SECS:-195}; SETTLE=${SETTLE:-15}; NC=$(nproc); PAR=$((NC / 8))
[ -d tl ] || git clone -q "${TL_REPO:-https://github.com/tempoxyz/tempolang}" tl
cd tl
git fetch -q origin main 2> /dev/null || :
CM=${C:-$(git rev-parse origin/main)}
R=$PWD
TV=1.18.3; TD=$HOME/.cache/tempo-v$TV
if [ ! -x "$TD/tempo" ]; then
  mkdir -p "$TD"; T=$(mktemp -d)
  curl -sSfL -o "$T/t.tgz" "https://github.com/tempoxyz/tempo/releases/download/tempo%2Fv$TV/tempo-v$TV-x86_64-unknown-linux-gnu.tar.gz"
  tar -xzf "$T/t.tgz" -C "$T"; mv "$T/tempo-v$TV-x86_64-unknown-linux-gnu" "$TD/tempo"
fi
if ! command -v cast > /dev/null; then
  mkdir -p "$W/foundry"
  curl -sSfL https://github.com/foundry-rs/foundry/releases/download/v1.8.7/foundry_v1.8.7_linux_amd64.tar.gz | tar -xz -C "$W/foundry"
  export PATH=$W/foundry:$PATH
fi
# 4 age-keyed slots on 127.0.0.1:$BASE + 100 i (clear of other devnets)
if [ ! -f "$W/ln0/genesis.json" ]; then
  NV=4 BASE=$BASE sh scripts/mixnet/genesis.sh box > "$W/gen.log" 2>&1 || { tail -20 "$W/gen.log"; exit 1; }
  sh scripts/mixnet/genesis.sh decode "$W/gen.log" "$W/ln0"
  sh scripts/mixnet/fund.sh "$W/ln0" 0 $((ACCOUNTS + 20)) | tail -1
fi
FIX_REF=${CO_REF:-refs/heads/lane/cons-overlap}
git fetch -q origin "+$FIX_REF:refs/remotes/origin/bjce-fix" 2> /dev/null || { echo "RESULT error: cannot fetch $FIX_REF"; exit 1; }
CF=$(git rev-parse origin/bjce-fix); echo "RESULT co=$CF env=[${CO_ENV:-TL_OVERLAP=1}]"
for v in main fix; do
  c=$CM; [ $v = fix ] && c=$CF; pre=${MAIN_BIN:-}; [ $v = fix ] && pre=${CO_BIN:-}
  if [ -n "$pre" ]; then ln -sf "$pre" "$W/sxv-$v"; continue; fi
  [ -x "$W/sxv-${c:0:12}" ] || { git checkout -q "$c" && nice sh scripts/node-devnet/build-validator.sh seed/tlc "$W/sxv-${c:0:12}" > "$W/build-$v.log" 2>&1; } || { echo "RESULT error: build $v: $(tail -3 "$W/build-$v.log" | tr '\n' ' ')"; exit 1; }
  ln -sf "$W/sxv-${c:0:12}" "$W/sxv-$v"
done
echo "RESULT host $(hostname) cores $(nproc) cpu $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) main=$CM co=$CF base=$BASE secs=$SECS $("$TD/tempo" --version | head -1)"
# the scripts: the co tree (up.sh passes TL_OVERLAP on; main never sets it)
git checkout -q "$CF"
q1() { curl -sf -m 5 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":[${3:-}]}" "$1" | jq -r .result; }
# the finalized height of each validator: tempo's RPC, tl's F lines
fins() { local d o=""; for d in "$1"/run/v*/; do
    if [ "$(cat "$d/kind")" = tempo ]; then h=$(q1 "$(cat "$d/rpc")" eth_getBlockByNumber '"finalized",false' | jq -r '.number // "0x0"' 2> /dev/null); h=$((${h:-0}))
    else h=$(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) m = substr($i, 3) } END { print m + 0 }' "$d/out"); fi
    o="$o${o:+,}$(basename "$d")=$h"; done; echo "$o"; }
# agree <mixnet>: tempo validators pairwise (hash, state root) and every tl
# finalized digest against tempo's block hash and the other tl validators'
agree() {
  local M=$1 u k=0 low= h; local RP=()
  for d in "$M"/run/v*/; do [ "$(cat "$d/kind")" = tempo ] && RP+=("$(cat "$d/rpc")"); done
  cat "$M"/run/v*/out | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { for (n in d) print n, d[n]; print "x", bad + 0 }' > "$M/ag.all"
  local tlbad; tlbad=$(awk '$1 == "x" { print $2 }' "$M/ag.all"); grep -v '^x ' "$M/ag.all" | sort -k1,1 > "$M/ag.tl"
  local out="tl_heights=$(wc -l < "$M/ag.tl") tl_vs_tl=$tlbad"
  if [ ${#RP[@]} -gt 0 ]; then
    for u in "${RP[@]}"; do h=$(q1 "$u" eth_getBlockByNumber '"finalized",false' | jq -r .number); h=$((h)); [ -n "$low" ] && [ "$h" -ge "$low" ] || low=$h; done
    for u in "${RP[@]}"; do
      seq 1 "$low" | awk 'BEGIN { printf "[" } { printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (NR > 1 ? "," : ""), $1, $1 } END { printf "]" }' > "$M/ag.q"
      curl -s -m 120 -X POST -H 'content-type: application/json' --data @"$M/ag.q" "$u" | jq -r '.[] | "\(.id) \(.result.hash) \(.result.stateRoot)"' | sort -k1,1 > "$M/ag.t$k"; k=$((k + 1))
    done
    local mm=0 i; for i in $(seq 1 $((k - 1))); do mm=$((mm + $(join "$M/ag.t0" "$M/ag.t$i" | awk '$2 != $4 || $3 != $5' | wc -l))); done
    out="$out tempo=${#RP[@]} tempo_heights=$low tempo_vs_tempo=$mm tl_vs_tempo_checked=$(join "$M/ag.t0" "$M/ag.tl" | wc -l) tl_vs_tempo=$(join "$M/ag.t0" "$M/ag.tl" | awk 'substr($2, 3) != $4' | wc -l)"
  fi
  echo "$out"
}
# consensus <config> <rate> <mixnet>: view timeouts and finalize latency over
# the landed window (ts.txt's 300 s), then each tl validator's intake line
consensus() {
  local n=$1 r=$2 M=$3 d first=""
  awk 'function hx(x,  i, v) { x = tolower(x); sub(/^0x/, "", x); v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }
    { t = hx($2) * 1000; if ($3 != "" && $3 != "null") t = hx($3); print $1, t, $4 }' "$M/ts.txt" > "$M/hts.txt"
  local a; a=$(awk '$3 > 0 { print $2 + 15000; exit }' "$M/hts.txt"); a=${a:-0}
  local e=$((a + SECS * 1000 - 15000))
  for d in "$M"/run/v*/; do [ "$(cat "$d/kind")" = tempo ] || { first=$d; break; }; done
  [ -n "$first" ] || return
  cat "$M"/run/v*/out | awk '$1 == "F" { h = ""; w = ""; for (i = 4; i <= NF; i++) { if ($i ~ /^n=/) h = substr($i, 3); if ($i ~ /^w=/) w = substr($i, 3) } if (h != "" && w != "") print h, w }' > "$M/fw.txt"
  local lat; lat=$(awk -v a="$a" -v e="$e" 'NR == FNR { ts[$1] = $2; next } ($1 in ts) && ts[$1] > a && ts[$1] <= e { print $2 - ts[$1] }' "$M/hts.txt" "$M/fw.txt" | sort -n | awk '{ v[NR] = $1 } END { if (NR) printf "fin_lat_n=%d fin_lat_p50_ms=%d fin_lat_p99_ms=%d fin_lat_max_ms=%d", NR, v[int(NR * 0.5) + 1], v[int(NR * 0.99) + 1], v[NR]; else printf "fin_lat_n=0" }')
  awk -v a="$a" -v e="$e" -v n="$n" -v r="$r" -v lat="$lat" '$1 == "F" { w = ""; for (i = 4; i <= NF; i++) if ($i ~ /^w=/) w = substr($i, 3); if (w == "" || w > e) next; v = $2 + 0; if (w >= a) { if (pv != "" && v > pv) { sk += v - pv - 1; if (v - pv - 1 > mg) mg = v - pv - 1 } if (pw != "" && w - pw > gm) gm = w - pw; nf++ } pv = v; pw = w }
    END { printf "RESULT %s rate=%d consensus finalized=%d views_skipped=%d max_skip=%d max_fin_gap_ms=%d %s\n", n, r, nf, sk, mg, gm, lat }' "$first/out"
  for d in "$M"/run/v*/; do
    [ "$(cat "$d/kind")" = tempo ] && continue
    echo "RESULT $n rate=$r intake $(basename "$d")$(nl_adm "$d/out" | tail -1 | sed -n 's/.*\( intake [a-z_/]* [0-9/]*\).*/\1/p')$(grep -a '^sx_validator:' "$d/out" | awk '{ for (i = 1; i < NF; i++) if ($i == "busy_max_ms" && $(i + 1) > m) m = $(i + 1) } END { printf " busy_max_ms=%d", m }')"
  done
}
# nl_adm <out>: the node: lines of whichever process admits (the mempool
# process's "node: mpool" lines when split, else the validator's)
nl_adm() { if grep -qa '^node: mpool' "$1"; then grep -a '^node: mpool' "$1"; else grep -a '^node: tip' "$1"; fi; }
# props <config> <rate> <mixnet> <from_ms> <to_ms>: the tl proposals built in the window
props() {
  cat "$3"/run/v*/out | awk -v a="$4" -v e="$5" -v n="$1" -v r="$2" '
    function med(arr, k,   i, j, t) { for (i = 2; i <= k; i++) { t = arr[i]; for (j = i - 1; j >= 1 && arr[j] > t; j--) arr[j + 1] = arr[j]; arr[j + 1] = t } return k ? arr[int(k / 2) + 1] : 0 }
    $1 == "P" && $3 ~ /^[0-9]+$/ && $5 != "r" { delete kv; kv["t"] = 0
      for (i = 5; i <= NF; i++) if (split($i, p, "=") == 2) kv[p[1]] = p[2]
      if (kv["w"] < a || kv["w"] > e) next
      k++; tx[k] = kv["t"]; b[k] = kv["b"]; x[k] = kv["x"]; dl[k] = kv["dl_ms"]; wt[k] = kv["wait_us"]; st += kv["t"]; sb += kv["b"]; cut += kv["cut"]; capd += kv["capd"]
      if (kv["t"] == 0) z++; if (kv["t"] > mx) mx = kv["t"]; if (kv["pre"] == 1) f1++; if (kv["dl_ms"] > dmx) dmx = kv["dl_ms"] }
    END { printf "RESULT %s rate=%d props n=%d empty=%d tx_mean=%.0f tx_p50=%d tx_max=%d b_mean=%.0f b_p50=%d x_p50=%d dl_p50=%d dl_max=%d cut=%d capd=%d forked=%d wait_us_p50=%d\n", n, r, k, z, (k ? st / k : 0), med(tx, k), mx, (k ? sb / k : 0), med(b, k), med(x, k), med(dl, k), dmx, cut, capd, f1, med(wt, k) }'
}
# supply <config> <rate> <mixnet> <from_ms> <to_ms>: the proposer's RPC pool
# pending (rpp) and queued (rpq), its builder mempool left after the build
# (mpl) and the block's transactions (t) over the tl proposals in the
# window (lane/ceiling's P line fields)
supply() {
  cat "$3"/run/v*/out | awk -v a="$4" -v e="$5" -v n="$1" -v r="$2" '
    function med(arr, k,   i, j, t) { for (i = 2; i <= k; i++) { t = arr[i]; for (j = i - 1; j >= 1 && arr[j] > t; j--) arr[j + 1] = arr[j]; arr[j + 1] = t } return k ? arr[int(k / 2) + 1] : 0 }
    $1 == "P" && $3 ~ /^[0-9]+$/ && $5 != "r" { delete kv
      for (i = 5; i <= NF; i++) if (split($i, p, "=") == 2) kv[p[1]] = p[2]
      if (kv["w"] < a || kv["w"] > e || !("mpl" in kv)) next
      k++; rp[k] = kv["rpp"]; rq[k] = kv["rpq"]; ml[k] = kv["mpl"]; tt[k] = kv["t"]; sm += kv["mpl"]; sr += kv["rpp"] }
    END { if (k) printf "RESULT %s rate=%d supply n=%d rpp_p50=%d rpp_mean=%.0f rpq_p50=%d mpl_p50=%d mpl_mean=%.0f t_p50=%d\n", n, r, k, med(rp, k), sr / k, med(rq, k), med(ml, k), sm / k, med(tt, k) }'
}
# leads <config> <rate> <pf file> <from_ms> <to_ms>: the window's non-empty
# proposals in wall-clock order; consec= the ones whose leader also led the
# view before (its pool's best taken by a block still in flight: TL_HOLD_SEL),
# their mean size against the rest's, and drained= the proposals that left
# under 500 entries in the proposer's mempool (mpl - t: supply-bound)
leads() {
  awk '$2 == "P" && $4 ~ /^[0-9]+$/ { delete kv; for (i = 6; i <= NF; i++) if (split($i, p, "=") == 2) kv[p[1]] = p[2]
      if (kv["t"] + 0 > 0 && kv["w"] >= a && kv["w"] <= e) print kv["w"], $3, $1, kv["t"], kv["mpl"] + 0, kv["infl"] + 0 }' a="$4" e="$5" "$3" | sort -n |
    awk -v n="$1" -v r="$2" '{ c = ($3 == pv && $2 == pw + 1) ? 1 : 0; k[c]++; t[c] += $4; if ($5 != 0 && $5 - $4 - $6 < 500) dr[c]++; pv = $3; pw = $2 }
      END { printf "RESULT %s rate=%d leads n=%d consec=%d consec_tx_mean=%.0f other_tx_mean=%.0f drained=%d drained_consec=%d\n", n, r, k[0] + k[1], k[1], (k[1] ? t[1] / k[1] : 0), (k[0] ? t[0] / k[0] : 0), dr[0] + dr[1], dr[1] }'
}
# stages <config> <rate> <mixnet> <from_ms> <to_ms>: the per-view stage waterfall
# (scripts/mixnet/trace.sh) of the blocks with a timestamp in the window; the
# block file joins ts.txt to the views of the validators' F lines
stages() {
  local M=$3
  [ -f scripts/mixnet/trace.sh ] || return
  cat "$M"/run/v*/out | awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) print substr($i, 3), $2 }' | sort -u -k1,1 > "$M/fv.txt"
  awk 'function hx(x,  i, v) { x = tolower(x); sub(/^0x/, "", x); v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }
    FNR == NR { vw[$1] = $2; next }
    ($1 in vw) { t = hx($2) * 1000; if ($3 != "" && $3 != "null") t = hx($3); print $1, t, $4, hx($5), vw[$1] }' "$M/fv.txt" "$M/ts.txt" > "$M/blk.d"
  sh scripts/mixnet/trace.sh "$M/blk.d" "$4" "$5" "$M"/run/v*/out 2> /dev/null | sed "s/^/RESULT $1 rate=$2 /"
}
# run <config> <rate> <bin> [env...]
# LOADGEN (default new): the blast generator from lane/loadgen (its
# scripts/mixnet/blast.sh: 12 senders an RPC, 2 connections, depth 2,
# batch 500), the same tree for every arm; its senders pinned to the slot's
# last LG_CORES (default 2) CPUs and the validators to the rest (each
# up.sh subshell pins itself: lg_pin). It writes BLAST_DIR/acc (each
# second's sent/ok/err), so the run prints RESULT <cfg> rate=<r> offered
# req=<requested> acc_ts=<accepted tx/s over the landed window>.
# LOADGEN=old: each arm's own scripts/mixnet/blast.sh, nothing pinned.
LOADGEN=${LOADGEN:-new}; LGB=scripts/mixnet/blast.sh; VCPUS=""; LCPUS=""
if [ "$LOADGEN" != old ]; then
  git fetch -q origin "+${LG_REF:-refs/heads/lane/loadgen}:refs/remotes/origin/bj-loadgen" 2> /dev/null && rm -rf "$W/lg" && mkdir -p "$W/lg" &&
    git archive origin/bj-loadgen scripts src-tl seed | tar -x -C "$W/lg" || { echo "RESULT error: cannot fetch lane/loadgen (LOADGEN=old runs the old generator)"; exit 1; }
  LGB=$W/lg/scripts/mixnet/blast.sh
  LGL=$(awk '/^Cpus_allowed_list/ { print $2 }' /proc/self/status | tr ',' '\n' | awk -F- '{ e = ($2 == "" ? $1 : $2); for (i = $1; i <= e; i++) print i }')
  LGN=$(echo "$LGL" | wc -l); LGC=${LG_CORES:-2}
  if [ "$LGC" -gt 0 ] && [ "$LGN" -gt $((LGC + 2)) ]; then
    VCPUS=$(echo "$LGL" | head -n $((LGN - LGC)) | paste -sd,); LCPUS=$(echo "$LGL" | tail -n "$LGC" | paste -sd,)
  fi
  echo "RESULT loadgen new ref=$(git rev-parse --short origin/bj-loadgen) validator_cpus=${VCPUS:-all} blast_cpus=${LCPUS:-any}"
fi
lg_pin() { [ -z "$VCPUS" ] || taskset -pc "$VCPUS" "$BASHPID" > /dev/null; }
# lg_acc <config> <rate> <mixnet>: the accepted rate over the landed window
# (the first block with transactions + 15 s, SECS - 15 s long, as landed_tps_ts)
lg_acc() {
  # the old generator keeps no acc file: built from its senders' B lines
  [ -s "$3/blast/acc" ] || cat "$3"/blast/out[0-9]* 2> /dev/null | awk '$1 == "B" { for (i = 3; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
    s[$2] += v["sent"]; o[$2] += v["ok"]; e[$2] += v["err"] } END { for (t in s) print t, s[t], o[t], e[t] }' | sort -n > "$3/blast/acc"
  [ -s "$3/blast/acc" ] && [ -s "$3/ts.txt" ] || return 0
  awk -v n="$1" -v r="$2" -v secs="$SECS" 'function hx(x,  i, v) { x = tolower(x); sub(/^0x/, "", x); v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }
    NR == FNR { if (a == "" && $4 > 0) { t = hx($2) * 1000; if ($3 != "" && $3 != "null") t = hx($3); a = t + 15000 } next }
    a != "" && $1 * 1000 >= a && $1 * 1000 < a + secs * 1000 - 15000 { k++; s += $2; o += $3; e += $4 }
    END { printf "RESULT %s rate=%d offered req=%d sent_ts=%.0f acc_ts=%.0f err_ts=%.0f acc_secs=%d\n", n, r, r, (k ? s / k : 0), (k ? o / k : 0), (k ? e / k : 0), k }' "$3/ts.txt" "$3/blast/acc"
}
# overlap <config> <rate> <tb file> <from_ms> <to_ms>: per height, from the
# validators' TB lines (TL_TRACE), when the next leader (the validator that
# proposed view v + 1) had height v ready (verify end w, or its rebuild of
# the streamed selection z, whichever came first), held its notarization
# (k), started building v + 1 (q: the speculative fork, else b:
# node_propose), streamed its selection (s) and proposed (p); all against
# p of view v, the p50 over the window's consecutive tl views (views
# restart each epoch: an epoch is counted where they drop):
#   int (p to the next p: the block interval), rdy, ntz, fork, bld (build
#   start to proposal), pre_ntz (how much of v + 1's build ran before v was
#   notarized), stream (q to s), rebuild (y to z at the other validators),
#   verify (v to w)
overlap() {
  gzip -dc "$3" | awk '$2 == "TB"' | sort -k5,5n | awk -v a="$4" -v e="$5" -v n="$1" -v r="$2" '
    function med(arr, k,   i, j, t) { for (i = 2; i <= k; i++) { t = arr[i]; for (j = i - 1; j >= 1 && arr[j] > t; j--) arr[j + 1] = arr[j]; arr[j + 1] = t } return k ? arr[int(k / 2) + 1] : 0 }
    { vw = $4; if (vw + 20 < mx) { E++; mx = vw } else if (vw > mx + 60 && E > 0) ep = E - 1; else ep = E
      if (vw > mx && vw <= mx + 60) mx = vw
      v = ep * 100000 + vw; t = $5 / 1000; f = $1; k = v SUBSEP f
      if ($3 == "p") { P[v] = t; L[v] = f }
      else if ($3 == "w" && $6 == 1) { if (!(k in W)) W[k] = t; if (k in V) { nv++; vv[nv] = t - V[k] } }
      else if ($3 == "v") { if (!(k in V)) V[k] = t }
      else if ($3 == "z" && $6 == 1) { if (!(k in Z)) Z[k] = t; if (k in Y) { ny++; yy[ny] = t - Y[k] } }
      else if ($3 == "y") { if (!(k in Y)) Y[k] = t }
      else if ($3 == "k") { if (!(k in K)) K[k] = t }
      else if ($3 == "q") { if (!(k in Q)) Q[k] = t }
      else if ($3 == "s") { if (!(k in S)) S[k] = t }
      else if ($3 == "b") { if (!(k in B)) B[k] = t } }
    END { for (v in P) { w = v + 1; if (!(w in P) || P[v] < a || P[v] > e) continue; f = L[w]; k = v SUBSEP f; kw = w SUBSEP f
        c++; it[c] = P[w] - P[v]
        rd = ""; if (k in W) rd = W[k]; if ((k in Z) && (rd == "" || Z[k] < rd)) rd = Z[k]; if (rd != "") { nr++; rdy[nr] = rd - P[v] }
        if (k in K) { nk++; ntz[nk] = K[k] - P[v] }
        st = ""; if (kw in Q) st = Q[kw]; else if (kw in B) st = B[kw]
        if (st != "") { nf++; frk[nf] = st - P[v]; bl[nf] = P[w] - st; if (k in K) { np++; pn[np] = (K[k] > st ? K[k] - st : 0) } }
        if (kw in Q) fq++
        if ((kw in S) && (kw in Q)) { ns++; ss[ns] = S[kw] - Q[kw] } }
      printf "RESULT %s rate=%d overlap n=%d int_p50=%.0f rdy_p50=%.0f ntz_p50=%.0f fork_p50=%.0f bld_p50=%.0f pre_ntz_p50=%.0f forked=%d stream_p50=%.0f streamed=%d rebuild_p50=%.0f rebuilds=%d verify_p50=%.0f\n", n, r, c, med(it, c), med(rdy, nr), med(ntz, nk), med(frk, nf), med(bl, nf), med(pn, np), fq, med(ss, ns), ns, med(yy, ny), ny, med(vv, nv) }'
}
run() {
  local n=$1 r=$2 bin=$3 v="${VSET:-tl tl tl tl}" M=$W/net-$1-$2 L=$W/ln-$1-$2; shift 3
  if [ $(( $(date +%s) - T0 + STEP_S )) -gt "$BUDGET" ]; then echo "RESULT $n rate=$r skipped: past the ${BUDGET}s budget"; return; fi
  rm -rf "$L" "$M"; cp -r "$W/ln0" "$L"
  TEMPO_REAL="$TD/tempo" sh scripts/mixnet/profile.sh "$L" base > /dev/null
  ( . "$L/profile.env"; lg_pin
    for kv in "$@"; do export "$kv"; done
    VALS="$v" FOLS="" TL_HTTP=1 MIXNET="$M" TL_VAL_BIN="$bin" sh scripts/mixnet/up.sh "$L" > "$W/$n-$r-up.log" 2>&1 ) || { echo "RESULT $n rate=$r error: up.sh failed: $(tail -2 "$W/$n-$r-up.log" | tr '\n' ' ')"; return; }
  local rpcs="" d t=0
  for d in "$M"/run/v*/; do
    if [ -f "$d/rpc" ] && [ "$(cat "$d/kind")" = tempo ]; then rpcs="$rpcs${rpcs:+,}$(cat "$d/rpc")"; elif [ -f "$d/http" ]; then rpcs="$rpcs${rpcs:+,}$(cat "$d/http")"; fi
  done
  # the chain going: 20 blocks on the first RPC within 300 s
  while [ "$(( $(q1 "${rpcs%%,*}" eth_blockNumber 2> /dev/null || echo 0) ))" -lt 20 ]; do
    t=$((t + 5)); [ $t -le 300 ] || { echo "RESULT $n rate=$r error: no blocks in 300 s fin=$(fins "$M")"; RESET=1 MIXNET="$M" sh scripts/mixnet/down.sh > /dev/null 2>&1; pkill -9 -f "^$W/sxv-" 2> /dev/null; return; }; sleep 5
  done
  # every RPC (tl's too) answers a block with its number, timestamp and transactions
  local u
  for u in ${rpcs//,/ }; do
    echo "RESULT rpccheck $n $u $(curl -sf -m 5 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["0x5",false]}' "$u" | jq -r 'if (.result.number and .result.timestamp and (.result.transactions | type) == "array") then "ok" else "bad" end' 2> /dev/null || echo bad)"
  done
  local h0; h0=$(( $(q1 "${rpcs%%,*}" eth_blockNumber) ))
  # the blocks, read while they land (scripts/mixnet/blocks.sh: a null is
  # retried, then counted, never dropped); a commit without it: after the run
  local BP=""
  if [ -f scripts/mixnet/blocks.sh ]; then
    rm -f "$M/stop"; bash scripts/mixnet/blocks.sh "${rpcs%%,*}" $((h0 + 1)) "$M/ts.txt" "$M/stop" > "$M/blocks.log" 2>&1 & BP=$!
  fi
  local c0; c0=$(head -1 /proc/stat)
  local KP=""
  if [ -n "${KILL_AT:-}" ]; then
    ( sleep "$KILL_AT"; kv=$(ls -d "$M"/run/v1*/ | head -1); kn=$(basename "$kv")
      MIXNET="$M" sh scripts/mixnet/node.sh stop "$kn" > /dev/null 2>&1; echo "RESULT $n rate=$r killed $kn at +$KILL_AT s fin=$(fins "$M")"
      sleep $((RESTART_AT - KILL_AT)); ( lg_pin; for kv in "$@"; do export "$kv"; done; MIXNET="$M" sh scripts/mixnet/node.sh start "$kn" > /dev/null 2>&1 ); echo "RESULT $n rate=$r restarted $kn at +$RESTART_AT s fin=$(fins "$M")" ) & KP=$!
  fi
  # the derived keys, kept in W across runs (cast derives them slowly)
  mkdir -p "$M/blast"; [ -s "$W/keys-10-$ACCOUNTS" ] && cp "$W/keys-10-$ACCOUNTS" "$M/blast/"
  RATE=$r ACCOUNTS=$ACCOUNTS SETTLE=$SETTLE MIXNET="$M" SIGN_DIR="$W/sig-${SIGT:-}$r" BLAST_DIR="$M/blast" BLAST_CPUS="$LCPUS" bash "$LGB" "$rpcs" "$SECS" > "$W/$n-$r.log" 2>&1
  [ -s "$W/keys-10-$ACCOUNTS" ] || cp "$M/blast/keys-10-$ACCOUNTS" "$W/" 2> /dev/null || :
  [ -z "$KP" ] || wait "$KP"
  if [ -n "${KILL_AT:-}" ]; then
    # catch-up: every validator's finalized height within 3 of the others' within 60 s
    local ct=0 f; while [ $ct -lt 60 ]; do f=$(fins "$M"); echo "$f" | tr ',' '\n' | awk -F= 'NR == 1 { mn = $2; mx = $2 } { if ($2 < mn) mn = $2; if ($2 > mx) mx = $2 } END { exit !(mx - mn <= 3) }' && break; sleep 5; ct=$((ct + 5)); done
    echo "RESULT $n rate=$r catchup after_s=$ct fin=$(fins "$M") $( [ $ct -lt 60 ] && echo ok || echo LAGGING)"
  fi
  echo "RESULT $n rate=$r cpu $(printf '%s\n%s\n' "$c0" "$(head -1 /proc/stat)" | awk '{ t = 0; for (i = 2; i <= NF; i++) t += $i; id = $5 + $6; if (NR == 1) { t0 = t; i0 = id } else printf "busy_pct=%.1f", 100 * (1 - (id - i0) / (t - t0)) }')"
  local h1; h1=$(( $(q1 "${rpcs%%,*}" eth_blockNumber) ))
  local s e nulls
  if [ -n "$BP" ]; then
    touch "$M/stop"; wait "$BP"
    echo "RESULT $n rate=$r $(tail -1 "$M/blocks.log")"
    nulls=$(wc -l < "$M/ts.txt.null")
  else
    # every block h0+1..h1, 50 to a batch: number, timestamp (s), timestampMillis, txs, gas used, beneficiary
    : > "$M/ts.txt"
    for s in $(seq $((h0 + 1)) 50 "$h1"); do
      e=$((s + 49)); [ "$e" -le "$h1" ] || e=$h1
      seq "$s" "$e" | awk 'BEGIN { printf "[" } { printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (NR > 1 ? "," : ""), $1, $1 } END { printf "]" }' > "$M/ts.q"
      curl -s -m 60 -X POST -H 'content-type: application/json' --data @"$M/ts.q" "${rpcs%%,*}" | jq -r '.[] | select(.result != null) | "\(.id) \(.result.timestamp) \(.result.timestampMillis // "") \(.result.transactions | length) \(.result.gasUsed) \(.result.miner)"' >> "$M/ts.txt"
    done
    # the blocks that answered null (evicted from the RPC's ring) or not at all
    nulls=$((h1 - h0 - $(wc -l < "$M/ts.txt")))
  fi
  [ "$nulls" = 0 ] || echo "RESULT $n rate=$r WARNING: $nulls blocks answered null: the landed_ts numbers below are too low"
  sort -n -o "$M/ts.txt" "$M/ts.txt"
  awk -v n="$n" -v r="$r" -v nulls="$nulls" -v wms=$((SECS * 1000 - 15000)) 'function hx(x,  i, v) { x = tolower(x); sub(/^0x/, "", x); v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }
    { t = hx($2) * 1000; if ($3 != "" && $3 != "null") t = hx($3); ts[NR] = t; tx[NR] = $4; g[NR] = hx($5); tl[NR] = ($6 ~ /^0x0+$/) }
    END { for (i = 1; i <= NR; i++) if (tx[i] > 0) { s = ts[i]; break }
      a = s + 15000; e = a + wms; c = 0; nb = 0; gg = 0; mx = 0
      for (i = 1; i <= NR; i++) if (ts[i] > a && ts[i] <= e) { c += tx[i]; nb++; gg += g[i]; if (tx[i] > mx) mx = tx[i]
        if (tl[i]) { tb++; tt += tx[i]; if (tx[i] == 0) te++ } else { rb++; rt += tx[i] } }
      printf "RESULT %s rate=%d ts_window_s=%d landed_ts=%d landed_tps_ts=%.0f blocks=%d blocks_per_s=%.2f tx_per_block_mean=%.0f tx_per_block_max=%d gas_per_block_mean=%.0f tl_blocks=%d tl_empty=%d tl_tx_per_block=%.0f tempo_blocks=%d tempo_tx_per_block=%.0f nulls=%d\n", n, r, wms / 1000, c, c * 1000 / wms, nb, nb * 1000 / wms, (nb ? c / nb : 0), mx, (nb ? gg / nb : 0), tb, te, (tb ? tt / tb : 0), rb, (rb ? rt / rb : 0), nulls }' "$M/ts.txt"
  # the same window from the tl validators' own logs (scripts/mixnet/landed.sh:
  # finalized heights joined to their P lines' t=, by build time; tempo-built
  # blocks are not in it), then every height of the run (unmatched: tempo-built)
  if [ -f scripts/mixnet/landed.sh ]; then
    local wa; wa=$(awk 'function hx(x,  i, v) { x = tolower(x); sub(/^0x/, "", x); v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v } $4 > 0 { t = hx($2) * 1000; if ($3 != "" && $3 != "null") t = hx($3); print t + 15000; exit }' "$M/ts.txt"); wa=${wa:-0}
    echo "RESULT $n rate=$r window $(sh scripts/mixnet/landed.sh "$M" 0 0 "$wa" $((wa + SECS * 1000 - 15000)))"
    props "$n" "$r" "$M" "$wa" $((wa + SECS * 1000 - 15000))
    supply "$n" "$r" "$M" "$wa" $((wa + SECS * 1000 - 15000))
    local pf="$W/pf-$n-$r-$(date +%s).txt"
    for d in "$M"/run/v*/; do grep -h '^[PF] ' "$d/out" | sed "s|^|$(basename "$d") |"; done > "$pf" 2> /dev/null || :
    leads "$n" "$r" "$pf" "$wa" $((wa + SECS * 1000 - 15000))
    stages "$n" "$r" "$M" "$wa" $((wa + SECS * 1000 - 15000))
    local tb="$W/tb-$n-$r-$(date +%s).gz"
    for d in "$M"/run/v*/; do grep -a '^TB \|^P ' "$d/out" | sed "s|^|$(basename "$d") |"; done | gzip > "$tb" 2> /dev/null || :
    overlap "$n" "$r" "$tb" "$wa" $((wa + SECS * 1000 - 15000))
    echo "RESULT $n rate=$r run $(sh scripts/mixnet/landed.sh "$M" $((h0 + 1)) "$h1")"
  fi
  consensus "$n" "$r" "$M"
  for d in "$M"/run/v*/; do
    [ "$(cat "$d/kind")" = tempo ] && continue
    nl=$(grep -a '^node: tip' "$d/out" | tail -1)
    echo "RESULT $n rate=$r par $(basename "$d")$(echo "$nl" | sed -n 's/.*\( par [a-z_/]* [0-9/]*\).*/\1/p')$(echo "$nl" | sed -n 's/.*\( vpx [a-z_/]* [0-9/]*\).*/\1/p')$(echo "$nl" | sed -n 's/.*\( verify [a-z_/]* [0-9/]*\).*/\1/p')"
  done
  for d in "$M"/run/v*/; do
    [ "$(cat "$d/kind")" = tempo ] && continue
    echo "RESULT $n rate=$r nodeline $(basename "$d") $(grep -a '^node: tip' "$d/out" | tail -1 | sed -n 's/.*\( rpcw .*\) devp2p .*\( mempool .*\)$/\1\2/p')"
  done
  for d in "$M"/run/v*/; do
    [ "$(cat "$d/kind")" = tempo ] && continue
    echo "RESULT $n rate=$r pool $(basename "$d") $(nl_adm "$d/out" | sed -n 's/.* rpool [a-z/]* \([0-9/]*\).*/\1/p' | awk 'NR % 3 == 1 { printf "%s ", $0 }')"
  done
  for d in "$M"/run/v*/; do
    [ "$(cat "$d/kind")" = tempo ] && continue
    echo "RESULT $n rate=$r spv $(basename "$d") $(grep -a '^node: tip' "$d/out" | tail -1 | grep -o ' spv .*' | cut -c1-160) | $(grep -a '^node: mpool' "$d/out" | tail -1 | cut -c1-500)"
  done
  lg_acc "$n" "$r" "$M"
  local b; b=$(grep '^blast offered=' "$W/$n-$r.log" | tail -1)
  if [ -z "$b" ]; then echo "RESULT $n rate=$r error: blast: $(tail -3 "$W/$n-$r.log" | tr '\n' ' ')"
  else
    echo "$b" | awk -v n="$n" -v r="$r" -v st="$SETTLE" -v f="$(fins "$M")" '{ for (i = 2; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
      printf "RESULT %s rate=%d wall=%d landed=%d landed_tps=%.0f blocks=%d sent=%d ok=%d err=%d signed=%s fin=%s nulls=%s landed_log=%s\n", n, r, v["wall"], v["landed"], v["landed"] * 1000 / (v["send_ms"] + st * 1000), v["blocks"], v["sent"], v["ok"], v["err"], v["signed"], f, v["nulls"], v["landed_log"] }'
  fi
  echo "RESULT $n rate=$r agree $(agree "$M")"
  RESET=1 MIXNET="$M" sh scripts/mixnet/down.sh > /dev/null 2>&1
  pkill -9 -f "^$W/sxv-" 2> /dev/null; sleep 2
}
pkill -9 -f "^$W/sxv-" 2> /dev/null
for ar in ${ARMS:-main:60000 co:60000 main:90000 co:90000 co:60000 main:60000 co:90000 main:90000 main:60000 co:60000 main:90000 co:90000}; do
  arm=${ar%%:*}; r=${ar#*:}
  case $arm in
    main) run main "$r" "$W/sxv-main" TL_TRACE=8 ${MAIN_ENV:-} ;;
    co) run co "$r" "$W/sxv-fix" TL_TRACE=8 ${CO_ENV:-TL_OVERLAP=1} ;;
    base) run base "$r" "$W/sxv-fix" TL_TRACE=8 ;;
    *) echo "RESULT error: unknown arm $arm" ;;
  esac
done
rm -rf "$W"/sig-*
# the table: requested vs offered (accepted) vs landed, tx/block, blocks/s
sleep 1
awk '$1 == "RESULT" && $4 == "offered" { k = $2 " " $3; for (i = 5; i <= NF; i++) { split($i, kv, "="); o[k, kv[1]] = kv[2] } ord[++n] = k }
  $1 == "RESULT" && $4 ~ /^ts_window_s=/ { k = $2 " " $3; for (i = 4; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "landed_tps_ts") l[k] = kv[2]; if (kv[1] == "tx_per_block_mean") tb[k] = kv[2]; if (kv[1] == "blocks_per_s") bs[k] = kv[2] } }
  $1 == "RESULT" && $4 == "nodeline" && $5 == "v0-tl" { k = $2 " " $3; for (i = 6; i <= NF; i++) if ($i ~ /^pend\/queued\/gossip/) pq[k] = $(i + 1) }
  END { for (j = 1; j <= n; j++) { k = ord[j]; split(k, p, " "); off = o[k, "acc_ts"]
      printf "RESULT table %s req=%s offered=%d sent=%d landed=%d landed_pct=%.0f tx_blk=%d blk_s=%s err_ps=%d v0_pool=%s\n", p[1], substr(p[2], 6), off, o[k, "sent_ts"], l[k], (off > 0 ? 100 * l[k] / off : 0), tb[k], bs[k], o[k, "err_ts"], pq[k] } }' "$W/all.log"
echo "RESULT done"
