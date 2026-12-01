#!/bin/sh
# Builds sr-h2h (scripts/engine/reth_h2h/sr-h2h), the reth side of h2h.sh, against reth at RETH_REV:
# the harness as a workspace example, and alloy-primitives patched with per-thread keccak counters
# (keccak_count.rs) so hashes per transaction split by thread. Prints the binary's path.
#
#   sh scripts/engine/reth_h2h/build.sh        W (work tree, default $TMPDIR/reth-h2h), RETH_REV
set -eu
here=$(cd "$(dirname "$0")" && pwd)
W=${W:-${TMPDIR:-/tmp}/reth-h2h}
REV=${RETH_REV:-b7cc5f53f592b9dada31b52f44242095cdcfbd22}
[ -d "$W/.git" ] || git clone -q --filter=blob:none https://github.com/paradigmxyz/reth "$W"
cd "$W"
git checkout -q -- Cargo.toml crates/trie/sparse/src/state.rs 2>/dev/null || true
git checkout -q "$REV"
rm -rf examples/sr-h2h h2h-patches
cargo fetch -q
ver=$(awk '/^name = "alloy-primitives"$/ { getline; gsub(/"/, "", $3); print $3; exit }' Cargo.lock)
src=$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/alloy-primitives-"$ver" | head -1)
mkdir -p h2h-patches
cp -r "$src" h2h-patches/alloy-primitives
cp "$here/keccak_count.rs" h2h-patches/alloy-primitives/src/keccak_count.rs
(cd h2h-patches/alloy-primitives && python3 "$here/patch_alloy.py")
python3 "$here/patch_reth.py"
cp -r "$here/sr-h2h" examples/sr-h2h
sed -i 's|^\[patch.crates-io\]$|[patch.crates-io]\nalloy-primitives = { path = "h2h-patches/alloy-primitives" }|' Cargo.toml
sed -i 's|^members = \[$|members = [\n    "examples/sr-h2h/",|' Cargo.toml
RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build -q --release -p sr-h2h
echo "$W/target/release/sr-h2h"
