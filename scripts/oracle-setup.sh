#!/bin/sh
# The oracle (oracle/, the one Rust crate left: Tempo's reference behind
# tl-ref) still links tlc's old Rust crate for its tl side. That crate is
# no longer in the tree; this extracts it from git history, at the last main
# commit that had it, into target/tempolang-rs, where oracle/Cargo.toml's
# path dependency points. Run it once before building the oracle:
#
#   sh scripts/oracle-setup.sh && (cd oracle && cargo build --release)
set -eu
cd "$(dirname "$0")/.."
rev=bbe6218239992c82f75726d47369e84bb426cf7c
out=target/tempolang-rs
git cat-file -e "$rev^{commit}" 2>/dev/null || git fetch origin "$rev"
rm -rf "$out"; mkdir -p "$out"
git archive "$rev" Cargo.toml src | tar -xf - -C "$out"
# Only the library and its own tests' inputs; the tlc binaries stay out.
sed -i '/^\[\[bin\]\]/,$d' "$out/Cargo.toml"
rm -rf "$out/src/bin" "$out/src/main.rs"
find "$out/src" -type f ! -name "*.rs" -delete
echo "oracle-setup: tlc's Rust crate at $rev in $out"
