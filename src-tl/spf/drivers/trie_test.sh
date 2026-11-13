#!/usr/bin/env bash
# Trie/header/input lane checks (agent 2). Run from the repo root.
#   src-tl/spf/drivers/trie_test.sh
# 1. trie_mpt: src-tl/spf/drivers/trie_vec.txt.gz, vectors from trie_vecgen (a Rust generator over
#    reth-trie-sparse 42fa3c5 via zones' StatelessSparseTrie (mpt.rs copied verbatim) and
#    tempo-primitives 446e948e): StatelessSparseTrie::new / account / storage / calculate_state_root
#    on random, sparse and adversarial witnesses, and TempoHeader decode / encode / hash_slow.
#    Regenerate: copy zones' Cargo.lock next to trie_vecgen/Cargo.toml, cargo build --release -j2,
#    then (spfvec trie N SEED; spfvec adv N SEED; spfvec header N SEED) | gzip > trie_vec.txt.gz.
# 2. trie_input: every tests/spf/fixtures/*.spfw except malformed_* parses, its parent header
#    re-encodes to its bytes, every strict prefix and the file plus one byte are MalformedInput.
set -uo pipefail
if [ -z "${TLC:-}" ]; then TLC=target/release/tlc; fi
[ -x "$TLC" ] || cargo build --release --bin tlc -j2 >&2
T=$(mktemp -d /tmp/trie-test.XXXXXX)
S=src-tl
common="$S/rt.tl $S/crypto/keccak.tl $S/crypto/keccak_f.tl $S/crypto/sha512.tl $S/crypto/ed25519.tl $S/rlp.tl $S/spf/rlp.tl $S/spf/header.tl $S/spf/input.tl"
fail=0
"$TLC" build0 $common $S/spf/mpt.tl $S/spf/zone_db.tl $S/spf/tempo_db.tl $S/spf/drivers/trie_mpt.tl -o $T/trie_mpt > $T/b1.log 2>&1 || { cat $T/b1.log; exit 1; }
"$TLC" build0 $common $S/spf/drivers/trie_input.tl -o $T/trie_input > $T/b2.log 2>&1 || { cat $T/b2.log; exit 1; }
r=$(zcat $S/spf/drivers/trie_vec.txt.gz | $T/trie_mpt)
echo "trie vectors: $(echo "$r" | tail -1)"
echo "$r" | tail -1 | grep -q ' fail 0$' || { echo "$r" | head -20; fail=1; }
n=0; bad=0
for f in tests/spf/fixtures/*.spfw; do
    [ -e "$f" ] || continue
    name=$(basename "$f" .spfw)
    out=$($T/trie_input < "$f")
    n=$((n + 1))
    case "$name" in
        malformed_*) ;;  # config TLV / ABI lists are checked after spi_parse (spf.tl scfg_*, sp_check_abi_lists)
        *) echo "$out" | grep -q '^p 0 .* h1 x0$' || { echo "input: $name: $out"; bad=$((bad + 1)); } ;;
    esac
done
echo "input fixtures: $((n - bad))/$n"
[ $bad = 0 ] || fail=1
rm -rf "$T"
exit $fail
