#!/bin/bash
# A block filled to the selection's byte budget. The selection counts each
# transaction as the bytes the block holds it in, its raw bytes and their RLP
# string header, against PR_CAP (8,388,608: Rust tempo's MAX_RLP_BLOCK_SIZE)
# less PR_HDR_RES (1,024: the header and list headers, at most 761) and the
# extra data (node/propose.tl; src-tl/xe/xe_pipe.tl xe_sel_take,
# node/propose.tl pr_sel_add); src-tl/xe/xe_pipe.tl xpp_block halts on a
# block past PR_CAP. Checks:
#  1. the offline builder (scripts/node-build/bench.sh) on 33,000 of txgen's
#     tip20 transfers (TXG=1, TS0: a real chain's 5-byte valid_before), all
#     in the mempool before block 1 (FEED=0), through xe's pipeline
#     (XE_PIPE=1) and as the default node: block 1 holds exactly the
#     transactions whose items fit the budget in arrival order, computed
#     here from the signed input, under 8,388,608 bytes by less than
#     PR_HDR_RES and one transaction; both chains the same byte for byte and
#     each imported by the full validator (CHECK=1, all_ok). The old
#     accounting's counts for the same input (xe: raw + 4 against 8,323,072;
#     the default node: raw + 8) are printed beside it, and for 257-byte
#     transfers the rule gives 32,259 (xe's old 31,889, the default node's
#     31,407);
#  2. a lone STATE_FILES=xe validator over HTTP takes a burst of N_BIG
#     (34,000) transfers (tests/node/pipe_devnet with tests/xe/big_send.sh,
#     tests/xe/big.sh's run arm) on a dump with no slot written twice
#     (DUMP_DUP=0: Rust's dump import reads those to another state root): its
#     biggest block is at most 8,388,608 bytes and within PR_HDR_RES and one
#     transaction of it, and Rust tempo (scripts/verify/rust_replay.sh,
#     RETH: tempo-reth, 1.19.0 the reference) re-executes the block store
#     block by block from that genesis and dump: all_ok, every block.
# usage: bash tests/xe/cap.sh
#   env: VAL (an xe validator ELF), REF (a STATE_FILES=full one; both built
#        when unset), RETH (default the first of $SD/bin/tempo-reth,
#        ~/sd/bin/tempo-reth, ~/devnet/bin/tempo-1.19.0; none: step 2's
#        replay FAILs unless RUST=0), N_BIG (34000), VAL_T (6000 ms), VAL_K
#        (6000 ms), W (work dir, kept with KEEP=1 or on failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_cap.XXXXXX")}
mkdir -p "$W"
N_BIG=${N_BIG:-34000}; VAL_T=${VAL_T:-6000}; VAL_K=${VAL_K:-6000}; RUST=${RUST:-1}
CAP=8388608; RES=1024
fail=0
ok() { echo "xe_cap: ok   $*"; }
bad() { echo "xe_cap: FAIL $*"; fail=1; }
t0=$(date +%s)
# count <budget> <extra> <file of raw lengths>: the transactions a selection
# takes in that order, each counted as its length and extra (-1: its RLP
# string header), up to the first that does not fit
count() {
  awk -v b="$1" -v e="$2" '{ x = e; if (e < 0) x = ($1 < 56) ? 1 : ($1 < 256) ? 2 : ($1 < 65536) ? 3 : 4
    if (s + $1 + x > b) exit; s += $1 + x; n++ } END { print n + 0 }' "$3"
}
# block <split dir> <n>: "txs bytes" of block n (scripts/verify/rr_blocks.py's index)
block() { awk -v n="$2" '$1 == n { print $10, $11 }' "$1/index.tsv"; }
# within <bytes>: at most CAP, and under it by less than RES and a transaction
within() { [ "$1" -le $CAP ] && [ "$1" -gt $((CAP - RES - 300)) ]; }

# 1. the offline builder
B1=$W/nb; mkdir -p "$B1"
for m in xe seq; do
  xp=; [ $m = seq ] || xp=XE_PIPE=1
  # shellcheck disable=SC2086
  env $xp TL0C="${TL0C:-seed/tlc}" TS0=1796000000 VALID=25 TXG=1 ACCOUNTS=11000 PER=3 FEED=0 RCW=0 BMS=500 BLOCKS=2 \
    SIGNERS="${SIGNERS:-4}" W="$B1" CHECK=1 sh scripts/node-build/bench.sh > "$W/nb.$m.log" 2>&1 || { tail -n 3 "$W/nb.$m.log"; bad "offline build ($m)"; continue; }
  grep -q '^RESULT check all_ok=1 ' "$W/nb.$m.log" && ok "offline ($m): the full validator imported its chain (all_ok)" || bad "offline ($m): the full validator did not import its chain"
  grep '^[BR] ' "$B1/chain.raw" > "$W/nb.$m.br"
  python3 -I scripts/verify/rr_blocks.py split --br "$W/nb.$m.br" "$W/nb.$m.split" > /dev/null 2>&1 || bad "offline ($m): rr_blocks.py split"
done
inp=$(sed -n 's/^bench: input //p' "$W/nb.xe.log" | tail -n 1)
if [ -s "$inp" ]; then
  awk '$1 == "X" { print (length($NF) - 2) / 2 }' "$inp" > "$W/nb.lens"
  want=$(count $((CAP - RES)) -1 "$W/nb.lens"); old_xe=$(count $((CAP - 65536)) 4 "$W/nb.lens"); old_pr=$(count $((CAP - 65536)) 8 "$W/nb.lens")
  sizes=$(sort -n "$W/nb.lens" | uniq -c | awk '{ printf "%s%s B x %s", (NR > 1 ? ", " : ""), $2, $1 }')
  for m in xe seq; do
    read -r n by < <(block "$W/nb.$m.split" 1) || { n=0; by=0; }
    if [ "$n" = "$want" ]; then ok "offline ($m): block 1 holds $n transactions, those whose items fit $((CAP - RES)) bytes in arrival order (old accounting: xe $old_xe, the default node $old_pr; input $sizes)"
    else bad "offline ($m): block 1 holds $n transactions, the budget takes $want"; fi
    if within "$by"; then ok "offline ($m): block 1 is $by bytes, $((CAP - by)) under $CAP"
    else bad "offline ($m): block 1 is $by bytes (at most $CAP, more than $((CAP - RES - 300)))"; fi
  done
  cmp -s "$W/nb.xe.br" "$W/nb.seq.br" && ok "offline: xe's chain and the default node's are the same byte for byte" || bad "offline: xe's chain and the default node's differ"
else bad "offline: no signed input"; fi
# the rule for 257-byte transfers, a real chain's tip20 shape
awk 'BEGIN { for (i = 0; i < 40000; i++) print 257 }' > "$W/l257"
echo "xe_cap: 257-byte transfers: $(count $((CAP - RES)) -1 "$W/l257") a block (xe's old accounting $(count $((CAP - 65536)) 4 "$W/l257"), the default node's $(count $((CAP - 65536)) 8 "$W/l257"))"

# 2. a byte-capped block over HTTP, replayed by Rust
build() { # build <state> <out>
  STATE_FILES=$1 FULL_R3=1 sh scripts/node-devnet/build-validator.sh "${TL0C:-seed/tlc}" "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; bad "build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
P=$W/run
KEEP=1 W=$P VAL=$VAL REF=$REF VAL_STATE=full VAL_ENV="TL_XE_SRC=1" STEPS="1 2" NOFEED=1 VAL_T=$VAL_T VAL_K=$VAL_K GAS_LIMIT=4000000000 \
  DUMP_DUP=0 N_BIG=$N_BIG MIN_BIG=30000 LONE_HOOK=tests/xe/big_send.sh bash tests/node/pipe_devnet/run.sh > "$W/run.log" 2>&1 || :
grep -q '^pipe_devnet: ok' "$W/run.log" && ok "pipe_devnet: the lone xe validator's chain checked by REF (steps 1 and 2)" || bad "pipe_devnet ($(grep FAIL "$W/run.log" | head -n 2 | tr '\n' ' ' | cut -c1-200))"
grep -q '^big_send: ok   the validator alive' "$W/run.log" || bad "big_send.sh did not finish"
st=$P/lone.store.chain.br
if [ -s "$st" ] && python3 -I scripts/verify/rr_blocks.py split --br "$st" "$W/run.split" > /dev/null 2>&1; then
  read -r bn bt bb < <(awk 'NR > 1 && $10 > t { t = $10; n = $1; b = $11 } END { print n + 0, t + 0, b + 0 }' "$W/run.split/index.tsv")
  if within "$bb"; then ok "the biggest block, $bn, holds $bt transactions in $bb bytes, $((CAP - bb)) under $CAP"
  else bad "the biggest block, $bn, holds $bt transactions in $bb bytes (at most $CAP, more than $((CAP - RES - 300)))"; fi
else bad "no block store chain ($st)"; fi
if [ -z "${RETH:-}" ]; then
  for r in "${SD:-/data/storage}/bin/tempo-reth" "$HOME/sd/bin/tempo-reth" "$HOME/devnet/bin/tempo-1.19.0"; do [ -x "$r" ] && { RETH=$r; break; }; done
fi
if [ -n "${RETH:-}" ] && [ -s "$st" ]; then
  # rust_replay.sh's dump base: the run's genesis and dump as its dataset
  RS=$W/rr; mkdir -p "$RS/sd/pd"; cp "$P/genesis.json" "$RS/sd/pd/genesis.json"; cp "$P/dump.bin" "$RS/sd/pd/state_bloat.bin"
  RETH=$RETH SD=$RS/sd DS=pd bash scripts/verify/rust_replay.sh run "$st" "$P/genesis.json" "$RS/out" > "$W/rr.log" 2>&1 || :
  j=$RS/out/result.json
  if [ "$(jq -r .all_ok "$j" 2> /dev/null)" = true ] && [ "$(jq -r .accepted "$j")" = "$(jq -r .blocks "$j")" ]; then
    ok "Rust ($(jq -r .rust_version "$j")) replayed blocks 1..$(jq -r .blocks "$j") ($(jq -r .txs "$j") txs) block by block, every root checked: all_ok"
  else bad "Rust's replay: $(tail -n 1 "$RS/out/summary" 2> /dev/null || tail -n 1 "$W/rr.log")"; fi
elif [ "$RUST" = 0 ]; then echo "xe_cap: Rust's replay skipped (RUST=0)"
else bad "no tempo-reth for Rust's replay (RETH; RUST=0 skips it)"; fi
echo "xe_cap: $(( $(date +%s) - t0 )) s"
if [ $fail = 0 ]; then echo "xe_cap: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_cap: FAIL (work dir $W)"; fi
exit $fail
