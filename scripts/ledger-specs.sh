#!/bin/sh
# The parser bridge's ASTs of the tl-ledger specs, as Lean definitions the
# proofs (lean/Invariants/) are about: lean/Ledger/Specs/NAME.lean holds
# Ledger.Specs.NAME, built by ledgerlean from examples/.../NAME.tl, with the
# source's path and sha256 beside it, and lean/Ledger/Clauses/NAME.lean its
# ops' ensures and modifies clauses as the bridge reads them (Ledger.Clause). A spec in the Rust-style sugar is read
# through tlc desugar (the plain program every tlc command reads); the sha256
# is the source file's own.
#
#   scripts/ledger-specs.sh            regenerate every listed spec
#   scripts/ledger-specs.sh --check    fail unless each file is what the
#                                      bridge builds from its source now
#
# Needs elan. Exit 0 when all are current (or regenerated).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
check=0
[ "${1:-}" = --check ] && check=1
tlc=${TLC:-$root/seed/tlc}
PATH=$PATH:$HOME/.elan/bin
T=$(mktemp -d "${TMPDIR:-/tmp}/ledgerspecs.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
(cd "$root/lean" && lake build ledgerlean > "$T/build.log" 2>&1) || { tail -n 20 "$T/build.log" >&2; exit 1; }
B=$root/lean/.lake/build/bin/ledgerlean
mkdir -p "$root/lean/Ledger/Specs" "$root/lean/Ledger/Clauses"
bad=0
for f in $(cat "$root/lean/Ledger/Specs.list"); do
  name=$(basename "$f" .tl)
  src=$root/$f
  sha=$(sha256sum "$src" | cut -c1-64)
  in=$f
  if grep -q 'require!\|^ *fn \|Map<\|#\[' "$src"; then
    "$tlc" desugar "$src" > "$T/$name.plain.tl"
    in=$T/$name.plain.tl
  fi
  (cd "$root" && "$B" lean "$in" "$name" "$sha") | sed "s|$T/$name.plain.tl|$f (desugared)|" > "$T/$name.lean"
  out=$root/lean/Ledger/Specs/$name.lean
  (cd "$root" && "$B" clauses "$in" "$name" "$sha") | sed "s|$T/$name.plain.tl|$f (desugared)|" > "$T/$name.clauses.lean"
  outc=$root/lean/Ledger/Clauses/$name.lean
  if [ $check = 1 ]; then
    cmp -s "$T/$name.lean" "$out" || { echo "ledger-specs: $out is not the bridge's AST of $f (sha256 $sha)"; bad=$((bad + 1)); }
    cmp -s "$T/$name.clauses.lean" "$outc" || { echo "ledger-specs: $outc is not the bridge's clauses of $f (sha256 $sha)"; bad=$((bad + 1)); }
  else
    cp "$T/$name.lean" "$out"
    cp "$T/$name.clauses.lean" "$outc"
  fi
done
[ $bad = 0 ] || exit 1
[ $check = 1 ] && echo "ledger-specs: every spec AST is current" || :
