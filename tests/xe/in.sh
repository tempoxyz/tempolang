#!/bin/bash
# xe intake on the node (src-tl/xe/xe_in.tl, docs/engine/xe_intake.md
# section 7): a lone STATE_FILES=xe validator (tests/node/pipe_devnet step 1
# on its one-validator genesis, nothing fed from the node input: NOFEED=1)
# taking eth_sendRawTransaction over HTTP (tests/xe/in_send.sh, the
# pipe_devnet LONE_HOOK): its front workers stage the hot transactions
# through xe_fe, its consensus process admits them with xe_adm and xe's
# pipeline proposes them from admission's pool (src-tl/xe/xe_src_adm.tl).
# Admission runs in the mempool process, the leader in the consensus process.
# The same calls to the STATE_FILES=full validator (today's path: pl_admit,
# the mempool, node/propose.tl) give the reference. Checks:
#  - both runs' answers are the same bytes, each transaction hash in place
#    of the other run's (the transactions are signed at each run's time):
#    the admitted ones' results, "already known" for the repeats, and the
#    balance and valid_before refusals (xe sends those on today's path, so
#    their messages are pl_admit's);
#  - every admitted transaction landed in a block in both runs (receipts);
#  - the xe run took them through xe: its XP lines' transactions (xe's
#    pipeline, fed only by admission) cover them;
#  - the general records' footprints admission kept are interned on the
#    leader (xfp_n on the XP lines equals admission's fp count, > 0).
# usage: bash tests/xe/in.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), N (40), W (work dir)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_in.XXXXXX")}
mkdir -p "$W"
N=${N:-40}; NG=${NG:-30}; export N NG
fail=0
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_in: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
run() { # run <tag> <validator> <steps> [env]: pipe_devnet's step 1 (and 2: REF imports its chain, every root checked)
  N=$N KEEP=1 W=$W/$1 VAL=$2 REF=$REF VAL_STATE=full STEPS=$3 VAL_ENV="${4:-}" ACCOUNTS=20 PER=1 EXP=0 NOFEED=1 \
    LONE_HOOK=tests/xe/in_send.sh bash tests/node/pipe_devnet/run.sh > "$W/$1.log" 2>&1 || :
  grep -q '^pipe_devnet: ok' "$W/$1.log" && echo "xe_in: $1 lone run: ok" || { echo "xe_in: FAIL $1 lone run: $(grep '^FAIL' "$W/$1.log" | head -3 | tr '\n' ' ')"; fail=1; }
}
run xe "$VAL" "1 2" TL_XE_SRC=1
run full "$REF" 1
grep -q 'REF imported its rpc chain' "$W/xe.log" && echo "xe_in: xe: $(grep -o 'REF imported its rpc chain[^(]*' "$W/xe.log" | head -1): ok" || { echo "xe_in: FAIL xe: REF did not import its chain"; fail=1; }
a1=$W/xe/lone.ans; a0=$W/full/lone.ans
n1=$(wc -l < "$a1" 2> /dev/null || echo 0); n0=$(wc -l < "$a0" 2> /dev/null || echo 0)
[ "$n1" = $((N + NG + 30)) ] && [ "$n0" = "$n1" ] || { echo "xe_in: FAIL answers: $n1 and $n0 of $((N + NG + 30))"; fail=1; }
# the admitted: N hot and the general ones pl_admit takes in the full run
# (some of the mix's 2D nonces are refused there, the same in both runs)
A=$(grep -c '"result":"0x' "$a0" || :)
[ "$A" -gt "$N" ] && echo "xe_in: the full run admitted $A ($N hot, $((A - N)) of $NG general): ok" || { echo "xe_in: FAIL the full run admitted $A, no general one"; fail=1; }
# each run's transaction hashes in its answers replaced by their line, and
# its times (valid_before, the head's) by T
norm() { awk '{ if (match($0, /"result":"0x[0-9a-f]+"/)) { $0 = substr($0, 1, RSTART - 1) "\"result\":\"H" NR "\"" substr($0, RSTART + RLENGTH) } print }' "$1" | sed -E 's/[0-9]{9,}/T/g'; }
# a repeat while its original is pending is "already known", one after a
# block took it "expiring nonce transaction already included": each run's
# repeats must be one or the other, and where the runs' timing differs the
# line is left out of the comparison
: > "$W/amb"
for id in $(cat "$W/xe/lone.dups" 2> /dev/null); do
  l1=$(sed -n "$id"p "$a1"); l0=$(sed -n "$id"p "$a0")
  for l in "$l1" "$l0"; do
    case $l in *'"already known"'*|*'"expiring nonce transaction already included"'*) ;; *) echo "xe_in: FAIL repeat $id answered: $l"; fail=1 ;; esac
  done
  [ "$l1" = "$l0" ] || echo "$id" >> "$W/amb"
done
namb=$(wc -l < "$W/amb")
amb() { awk -v l="$(tr '\n' ' ' < "$W/amb")" 'BEGIN { n = split(l, x, " "); for (i = 1; i <= n; i++) a[x[i]] = 1 } (FNR in a) { print "AMBIG"; next } { print }'; }
norm "$a1" | amb > "$W/xe.norm" 2> /dev/null || :; norm "$a0" | amb > "$W/full.norm" 2> /dev/null || :
if [ "$n1" -gt 0 ] && cmp -s "$W/xe.norm" "$W/full.norm"; then echo "xe_in: answers: ok ($n1, byte for byte but the hashes)"
else echo "xe_in: FAIL answers differ: $(diff "$W/xe.norm" "$W/full.norm" | head -4 | tr '\n' ' ')"; fail=1; fi
ok1=$(grep -c '"result":"0x' "$a1" || :); kn=$(grep -c 'already known' "$a1" || :)
[ "$ok1" = "$A" ] && [ "$kn" -ge 0 ] && echo "xe_in: $ok1 admitted, $kn already known ($namb repeats timing-dependent): ok" || { echo "xe_in: FAIL admitted $ok1 known $kn ($namb timing-dependent)"; fail=1; }
# the classes of refusal, each the same in both runs (compared above): the
# repeats after their originals landed ("already included"), the expired and
# the not yet valid ones
for t in xe full; do
  a=$W/$t/lone.ans
  inc=$(tail -n 5 "$a" | grep -c 'expiring nonce transaction already included' || :)
  [ "$inc" = 5 ] && echo "xe_in: $t: 5 repeats after inclusion, already included: ok" || { echo "xe_in: FAIL $t: $inc of 5 repeats after inclusion answered already included: $(tail -n 1 "$a")"; fail=1; }
done
for t in xe full; do
  l=$(cat "$W/$t/lone.landed" 2> /dev/null || echo 0)
  [ "$l" = "$A" ] && echo "xe_in: $t: all $A admitted landed: ok" || { echo "xe_in: FAIL $t: $l of $A admitted landed"; fail=1; }
done
# admission's stats line: node: xin in/adm/rdy/fin/pool <drained>/<admitted>/<to the leader>/<freed>/<pooled> refused <code>:<n> ...
xst=$(cat "$W/xe/lone.out" "$W/xe/lone.err" 2> /dev/null | grep 'node: xin in/adm' | tail -n 1 || :)
echo "xe_in: xe: admission's last stats line: ${xst:-none}"
adm=$(echo "$xst" | sed -n 's|.*fin/pool \([0-9]*\)/\([0-9]*\)/.*|\2|p')
xp=$(awk '$1 == "XP" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) s += substr($i, 3) } END { print s + 0 }' "$W/xe/lone.out" 2> /dev/null || echo 0)
[ "$xp" -ge "$A" ] && echo "xe_in: xe's pipeline proposed $xp (admitted ${adm:-?} hot by the stats line, $((A - N)) general): ok" || { echo "xe_in: FAIL xe's pipeline proposed $xp, admitted ${adm:-?} (want $A)"; fail=1; }
gen=$(echo "$xst" | sed -n 's|.* mp/big/fp \([0-9]*\)/.*|\1|p')
[ "${gen:-0}" -ge $((A - N)) ] && echo "xe_in: xe: $gen general records from the mempool: ok" || { echo "xe_in: FAIL xe: ${gen:-0} general records from the mempool (want $((A - N)))"; fail=1; }
# the RPC never reports a block it cannot serve (in_send.sh's poller)
for t in xe full; do
  read -r rc rb < "$W/$t/lone.rpc" 2> /dev/null || { rc=0; rb=0; }
  if [ "$t" = xe ]; then
    [ "${rc:-0}" -gt 0 ] && [ "${rb:-1}" = 0 ] && echo "xe_in: xe: every reported block readable with its receipts: ok ($rc checks)" || { echo "xe_in: FAIL xe: RPC reads: $rc checks, $rb failed: $(head -n 3 "$W/xe/lone.rpcbad" 2> /dev/null | tr '\n' ' ')"; fail=1; }
  else echo "xe_in: full (informational): RPC reads: $rc checks, $rb failed"; fi
done
# the RPC keeps every block back to 1, and the first block's receipts
for t in xe full; do
  read -r kb km kr kmr < "$W/$t/lone.keep" 2> /dev/null || { kb=0; km=1; kr=0; kmr=1; }
  [ "$km" = 0 ] && [ "$kmr" = 0 ] && [ "$kr" -gt 0 ] && echo "xe_in: $t: blocks 1..$kb all served, the first block's $kr receipts: ok" || { echo "xe_in: FAIL $t: of blocks 1..$kb $km missing, of the first block's $kr receipts $kmr missing: $(head -n 3 "$W/$t/lone.keepbad" 2> /dev/null | tr '\n' ' ')"; fail=1; }
done
# no mempool process: nothing mirrors the state in the xe validator (its
# stats line, node/spv.tl spv_child_line, never printed), and its processes'
# memory as measured (the consensus process holds the state once)
if cat "$W/xe/lone.out" "$W/xe/lone.err" 2> /dev/null | grep -q '^node: mpool '; then echo "xe_in: FAIL xe: a mempool process ran"; fail=1
else echo "xe_in: xe: no mempool process: ok"; fi
for t in xe full; do
  [ -s "$W/$t/lone.ps" ] && echo "xe_in: $t processes (pid ppid rss_kB name pss_kB): $(awk '{ printf "%s%s", s, $0; s = "; " }' "$W/$t/lone.ps")"
done
if [ -s "$W/xe/lone.ps" ]; then
  # the largest PSS but the validator's own under a quarter of it
  awk -v v="$(head -n 1 "$W/xe/lone.ps" | cut -d' ' -f1)" '$1 == v { m = $5 } $1 != v && $5 > o { o = $5 } END { exit !(m > 0 && o * 4 < m) }' "$W/xe/lone.ps" \
    && echo "xe_in: xe: one process holds the state: ok" || { echo "xe_in: FAIL xe: another process's PSS is a quarter of the validator's or more"; fail=1; }
fi
# the footprints (src-tl/xe/xe_fp.tl, docs/engine/xe_state_iface.md
# "Footprints"): the leader owns xe's key table here, so every general
# record admission kept a footprint for (mp/big/fp's fp) is interned
# (xfp_n, summed over the XP lines: equal), none is skipped, the table never
# fills, and each block's kids are freed at its seal (xfp_freed > 0)
fpk=$(echo "$xst" | sed -n 's|.*mp/big/fp [0-9]*/[0-9]*/\([0-9]*\).*|\1|p')
fps=$(cat "$W/xe/lone.out" "$W/xe/lone.err" 2> /dev/null | grep '^XP ' | grep -o 'xfp_[a-z]*=[0-9]*' | awk -F= '{ s[$1] += $2 } END { printf "%d %d %d %d %d", s["xfp_n"], s["xfp_keys"], s["xfp_skip"], s["xfp_full"], s["xfp_freed"] }')
set -- $fps
if [ "${1:-0}" -gt 0 ] && [ "$1" = "${fpk:-x}" ] && [ "${3:-1}" = 0 ] && [ "${4:-1}" = 0 ] && [ "${5:-0}" -gt 0 ]; then
  echo "xe_in: xe: footprints: $1 general records interned ($2 keys), as admission kept them, none skipped, freed at seal: ok"
else
  echo "xe_in: FAIL xe: footprints: kept ${fpk:-?}, interned ${1:-?} (keys ${2:-?} skip ${3:-?} full ${4:-?} freed ${5:-?})"; fail=1
fi
[ $fail = 0 ] && { echo "xe_in: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"; }
exit $fail
