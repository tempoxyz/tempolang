#!/bin/sh
# tl-store's checks, tl0 binaries only: builds the converters and drivers,
# then runs every TrieTests file and every genesis state root of
# tests/store/vectors/state_roots.txt through the MPT driver, the RLPTests
# through the RLP driver, keccak vectors (unrolled vs loop permutation), the
# alloy-trie oracle (random tries/states and genesis via tests/store/oracle),
# the trie DST (incremental trie vs batch builder)
# the node state seam DST and the KV crash DST when present. Prints one 'store ...' line per check
# and a final summary; exits non-zero on any failure.
# Usage: sh tests/store/run.sh   (from anywhere; TLC overrides the compiler,
# TRIE_DST="seeds ops" scales the trie DST, TRIE_ORACLE="tests seed" the
# oracle run).
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-target/release/tlc}
T=${TMPDIR:-/tmp}/tl-store-run.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
V=tests/store/vectors
fail=0
build() { out=$1; shift; "$TLC" build0 "$@" -o "$T/$out" >/dev/null || { echo "store build $out FAILED"; exit 1; }; }
build trie_vec src-tl/rt.tl src-tl/lib/json.tl $S/drivers/trie_vec.tl
build genesis_vec src-tl/rt.tl src-tl/lib/json.tl $S/drivers/genesis_vec.tl
build rlp_vec src-tl/rt.tl src-tl/lib/json.tl $S/drivers/rlp_vec.tl
build trie src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/state_root.tl $S/lines.tl $S/drivers/trie.tl
build rlp src-tl/rlp.tl $S/lines.tl $S/drivers/rlp.tl
build trie_dst src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl $S/lines.tl $S/drivers/trie_dst.tl
build trie_gen $S/lines.tl $S/drivers/trie_gen.tl
build keccak_test src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/drivers/keccak_test.tl
# run BIN [args] < input, retrying a freshly written binary that is busy
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
tp=0; tn=0
for f in trietest trieanyorder trietest_secureTrie trieanyorder_secureTrie hex_encoded_securetrie_test; do
    mode=plain; case $f in *ecure*) mode=secure;; esac
    run "$T/trie_vec" $mode < $V/$f.json > "$T/$f.lines" || { echo "store convert $f FAILED"; fail=1; continue; }
    out=$(run "$T/trie" < "$T/$f.lines"); rc=$?
    echo "$out" | grep -v '^trie passed' | sed "s/^/store $f: /"
    p=$(echo "$out" | sed -n 's/^trie passed=\([0-9]*\) of=.*/\1/p'); n=$(echo "$out" | sed -n 's/^trie passed=[0-9]* of=\([0-9]*\)/\1/p')
    tp=$((tp + ${p:-0})); tn=$((tn + ${n:-0})); [ $rc -eq 0 ] || fail=1
done
while read -r name root; do
    [ "$root" = unknown ] && { echo "store genesis $name: skipped (no expected root)"; continue; }
    run "$T/genesis_vec" "$root" < $V/$name.json > "$T/$name.lines" || { echo "store genesis $name: convert FAILED"; fail=1; continue; }
    out=$(run "$T/trie" < "$T/$name.lines"); rc=$?
    tn=$((tn + 1))
    if [ $rc -eq 0 ]; then tp=$((tp + 1)); echo "store genesis $name: ok"; else fail=1; echo "store genesis $name: FAIL $out"; fi
done < $V/state_roots.txt
echo "store trie tests passing: $tp of $tn"
rp=0; rn=0
for f in rlptest invalidRLPTest rlp_random_example; do
    out=$(run "$T/rlp_vec" < $V/$f.json | run "$T/rlp"); rc=$?
    echo "$out" | grep -v '^rlp passed' | sed "s/^/store $f: /"
    p=$(echo "$out" | sed -n 's/^rlp passed=\([0-9]*\) of=.*/\1/p'); n=$(echo "$out" | sed -n 's/^rlp passed=[0-9]* of=\([0-9]*\)/\1/p')
    rp=$((rp + ${p:-0})); rn=$((rn + ${n:-0})); [ $rc -eq 0 ] || fail=1
done
echo "store rlp tests passing: $rp of $rn"
out=$(run "$T/keccak_test"); rc=$?
echo "store $out"; [ $rc -eq 0 ] || fail=1
# alloy-trie oracle: random tries and states from trie_gen, and every genesis,
# rooted by tests/store/oracle (alloy-trie HashBuilder) and checked by trie.tl.
# Built only when cargo can do it offline (crates already in the cargo cache);
# otherwise one 'store oracle: skipped (...)' line says why and the rest runs.
ORACLE=${ORACLE:-target/oracle/release/store-oracle}
oskip=""
if [ ! -x "$ORACLE" ]; then
    if ! command -v cargo >/dev/null 2>&1; then
        oskip="no cargo"
    elif ! CARGO_TARGET_DIR=$PWD/target/oracle cargo build -q --release --offline \
        --manifest-path tests/store/oracle/Cargo.toml >"$T/oracle.build" 2>&1; then
        oskip="cargo can't build tests/store/oracle offline: $(grep -m1 -i 'error' "$T/oracle.build" | cut -c1-120)"
    elif [ ! -x "$ORACLE" ]; then
        oskip="no $ORACLE after cargo build"
    fi
fi
if [ -z "$oskip" ]; then
    oc=0; ofail=0
    run "$T/trie_gen" ${TRIE_ORACLE:-400 1} > "$T/gen.lines"
    "$ORACLE" < "$T/gen.lines" > "$T/gen.o" 2> "$T/gen.err" || ofail=1
    out=$(run "$T/trie" < "$T/gen.o"); [ $? -eq 0 ] || ofail=1
    echo "$out" | grep -v '^trie passed' | sed "s/^/store oracle: /"
    oc=$((oc + $(echo "$out" | sed -n 's/^trie passed=\([0-9]*\) of=.*/\1/p')))
    grep -v '^oracle roots=' "$T/gen.err" | sed "s/^/store oracle: /"
    while read -r name root; do
        [ "$root" = unknown ] && root=-
        run "$T/genesis_vec" "$root" < $V/$name.json > "$T/$name.olines" || { ofail=1; continue; }
        "$ORACLE" < "$T/$name.olines" > "$T/$name.o" 2> "$T/$name.err" || ofail=1
        grep -q 'input_mismatch=0' "$T/$name.err" || { ofail=1; echo "store oracle $name: $(cat "$T/$name.err")"; }
        out=$(run "$T/trie" < "$T/$name.o") && oc=$((oc + 1)) || { ofail=1; echo "store oracle $name: $out"; }
    done < $V/state_roots.txt
    echo "store oracle: alloy-trie roots matching mpt.tl: $oc"
    [ $ofail -eq 0 ] || fail=1
else
    echo "store oracle: skipped ($oskip)"
fi
out=$(run "$T/trie_dst" ${TRIE_DST:-100 100}); rc=$?
echo "store $out"; [ $rc -eq 0 ] || fail=1
if [ -f tests/store/state_dst.sh ]; then
    sh tests/store/state_dst.sh || fail=1
fi
if [ -f tests/store/trie_db_dst.sh ]; then
    sh tests/store/trie_db_dst.sh ${TRIE_DB_DST:-60 30 1 1} || fail=1
fi
if [ -f tests/store/kv_file.sh ]; then
    sh tests/store/kv_file.sh ${KV_FILE:-5 5000} || fail=1
fi
[ -f tests/store/trie_db_canary.sh ] && { sh tests/store/trie_db_canary.sh || fail=1; }
for t in kv_keys kv_scen; do
    [ -f tests/store/$t.sh ] && { sh tests/store/$t.sh || fail=1; }
done
[ -f tests/store/state_crash.sh ] && { sh tests/store/state_crash.sh || fail=1; }
if [ -f $S/drivers/kv_dst.tl ] && [ -f tests/store/kv_dst.sh ]; then
    sh tests/store/kv_dst.sh || fail=1
fi
[ $fail -eq 0 ] && echo "store: all ok" || echo "store: FAILED"
exit $fail

