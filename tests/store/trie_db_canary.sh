#!/bin/sh
# trie_db.tl walker canaries: the persisted incremental root's prefix
# matching (the bugc trie-seek-prefix-match canary, pointed at trie_db.tl's
# walker). Each mutant below is applied to a temporary copy of the store
# file it names; trie_db_dst (dst + crash) and state_crash (dst, the
# persisted state path over trie_db) are rebuilt against it, and at least
# one must fail. The unmutated build must pass all three first.
# Usage: sh tests/store/trie_db_canary.sh [blocks]   (default 60)
#   TLC selects the compiler (default tests/store/tlc, the seed).
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
BLOCKS=${1:-60}
T=${TMPDIR:-/tmp}/tl-store-tdcanary.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
fail=0
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }

# build OUT DIR: trie_db_dst and state_crash from the store files in DIR.
build() {
    "$TLC" build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $2/mpt.tl $2/mpt_mem.tl $2/lines.tl $2/kv_rng.tl $2/simdisk.tl $2/kv.tl \
        $2/tdb_kv.tl $2/trie_db.tl $S/drivers/trie_db_dst.tl -o "$1.td" >/dev/null 2>&1 || return 1
    "$TLC" build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $2/mpt.tl $2/mpt_mem.tl $2/state_root.tl $2/lines.tl $2/kv_rng.tl \
        $2/simdisk.tl $2/kv.tl $2/tdb_kv.tl $2/trie_db.tl $2/state.tl $2/state_kv.tl $S/drivers/state_crash.tl \
        -o "$1.sc" >/dev/null 2>&1 || return 1
}

# check OUT: prints "failed:" and the runs that failed.
check() {
    bad=
    run "$1.td" dst $BLOCKS 30 1 0 > "$1.o1" 2>&1 || bad="$bad trie_db_dst"
    run "$1.td" crash $BLOCKS 30 1 > "$1.o2" 2>&1 || bad="$bad trie_db_crash"
    run "$1.sc" dst 12 1 0 0 > "$1.o3" 2>&1 || bad="$bad state_crash"
    [ -n "${QUIET:-}" ] || { tail -n 1 "$1.o1"; tail -n 1 "$1.o2"; tail -n 1 "$1.o3"; } | sed 's/^/trie_db_canary base /'
    echo "failed:$bad"
}

build "$T/base" $S || { echo "trie_db_canary build FAILED"; exit 1; }
res=$(check "$T/base")
echo "$res" | sed '$d'
bad=$(echo "$res" | tail -n 1 | sed 's/^failed://')
[ -z "$bad" ] || { echo "trie_db_canary base FAILED:$bad"; fail=1; }

# mutant NAME FILE PERL: FILE (under src-tl/store) edited by perl -0pe PERL.
mutant() {
    name=$1 file=$2 expr=$3
    d=$T/m_$name
    mkdir -p "$d"
    cp $S/*.tl "$d/"
    perl -0pe "$expr" "$S/$file" > "$d/$file"
    if cmp -s "$S/$file" "$d/$file"; then echo "trie_db_canary mutant $name: FAIL (edit did not apply)"; fail=1; return; fi
    build "$d/bin" "$d" || { echo "trie_db_canary mutant $name: FAIL (does not build)"; fail=1; return; }
    caught=$(QUIET=1 check "$d/bin" | tail -n 1 | sed 's/^failed://')
    if [ -n "$caught" ]; then echo "trie_db_canary mutant $name: caught by$caught"; else echo "trie_db_canary mutant $name: FAIL not caught"; fail=1; fi
}

# The walker's node seek takes the first stored node past the prefix
# without checking it lies under the prefix (a sibling subtree's node).
mutant seek_node_prefix_any trie_db.tl 's/(let i = 0;\n    while i < kl fuel 128 \{\n)        if load8\(td_dbk \+ i\) != load8\(td_kbuf \+ i\) \{\n            return 0;\n        \}\n/$1/'
# The node seek checks only the nibble path, not the storage trie's hashed
# address: a storage root with no stored branch takes another account's.
mutant seek_node_skip_account_prefix trie_db.tl 's/    let i = 0;\n(    while i < kl fuel 128 \{\n        if load8\(td_dbk)/    let i = kl - plen;\n$1/'
# The leaf cursor does not check the storage trie's hashed address: the
# walk runs on into the next account's slots.
mutant leaf_cursor_no_account_prefix trie_db.tl 's/while i < 32 fuel 32 \{\n            if load8\(td_dbk \+ i\) != load8\(td_pre \+ i\)/while i < 0 fuel 32 {\n            if load8(td_dbk + i) != load8(td_pre + i)/'
# (Not mutants here: a node seek one nibble short, or a leaf cursor
# matching 31 of the 32 address bytes, are equivalent on reachable stores:
# td_seek_node runs only where tree_mask promises a branch under the exact
# path, and two hashed addresses sharing 31 bytes would need a depth-62
# branch, which trie_db refuses (exit 91; 2^128 work to grind).)
# td_wipe does not stop at the end of the wiped account's prefix.
mutant wipe_prefix_unbounded trie_db.tl 's/            if td_cmp32\(td_dbk, hk32\) != 1 \{\n                break;\n            \}\n//'
# KV (bugc's kv_prefix_equal): a key that is a prefix of another compares
# equal to it, so seeks and inserts match on a prefix (nibble paths are
# zero padded; the walker's seeks and gets ride on this order).
mutant kv_prefix_equal kv.tl 's/    if la < lb \{\n        return 0;\n    \}\n    if la > lb \{\n        return 2;\n    \}\n    return 1;/    return 1;/'

[ $fail -eq 0 ] && echo "trie_db_canary: all ok" || echo "trie_db_canary: FAILED"
exit $fail
