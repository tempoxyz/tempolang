#!/bin/sh
# Check the axioms of every theorem lean/LedgerAxioms.lean names (the ledger
# semantics' lemmas, the invariant theorems of lean/Invariants/ and their
# controls): each may use only propext, Quot.sound and Classical.choice (no
# sorryAx; no Lean.ofReduceBool, which native_decide and bv_decide add; the
# decided checks use decide +kernel, which the kernel itself evaluates), no
# source under lean/Ledger or lean/Invariants may say sorry, native_decide or
# bv_decide, and every spec AST must be the parser bridge's output for the
# source at its recorded sha256 (scripts/ledger-specs.sh --check). gen0's
# refinement proofs (lean/Gen0/) must still be about gen0's output: each
# committed extract (lean/examples/gen0_*.tl) is what lean/Gen0/extract.sh
# takes from src-tl/node now, and the Gen0 modules that read sources through
# include_str are rechecked on every run, since Lake does not rebuild them
# when only those sources change. The glue proofs (lean/Glue/) are held to
# the same rules: their extract (lean/examples/glue_consume.tl) is what
# lean/Glue/extract.sh takes from src-tl now, and Glue.Src rechecks it.
#
#   scripts/ledger-axioms.sh
#
# Needs elan. Exit 0 when clean.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
PATH=$PATH:$HOME/.elan/bin
command -v lake > /dev/null || { echo "ledger-axioms: no lake (install elan)" >&2; exit 2; }
sh "$root/scripts/ledger-specs.sh" --check
# MANIFEST.tsv: each theorem's spec still has the sha256 it was proved at,
# the one its AST records.
tail -n +2 "$root/lean/Invariants/MANIFEST.tsv" | while IFS="$(printf '\t')" read -r thm spec want rest; do
  got=$(sha256sum "$root/$spec" | cut -c1-64)
  name=$(basename "$spec" .tl)
  rec=$(sed -n "s/^def $name.sha256 : String := \"\(.*\)\"$/\1/p" "$root/lean/Ledger/Specs/$name.lean")
  [ "$got" = "$want" ] && [ "$rec" = "$want" ] || { echo "ledger-axioms: $thm: $spec sha256 $got, manifest $want, AST $rec" >&2; exit 1; }
done
for ex in "$root"/lean/examples/gen0_*.tl; do
  m=$(basename "$ex" .tl); m=${m#gen0_}
  sh "$root/lean/Gen0/extract.sh" "$m" | cmp -s - "$ex" || {
    echo "ledger-axioms: lean/examples/gen0_$m.tl is not what lean/Gen0/extract.sh $m takes from src-tl/node: gen0's output changed; regenerate the extract and its Ast and follow in the proofs" >&2
    exit 1
  }
done
sh "$root/lean/Glue/extract-validate.sh" | cmp -s - "$root/lean/examples/glue_validate.tl" || {
  echo "ledger-axioms: lean/examples/glue_validate.tl is not what lean/Glue/extract-validate.sh takes from src-tl/node: regenerate the extract and its Ast and follow in the proofs" >&2
  exit 1
}
sh "$root/lean/Glue/extract.sh" | cmp -s - "$root/lean/examples/glue_consume.tl" || {
  echo "ledger-axioms: lean/examples/glue_consume.tl is not what lean/Glue/extract.sh takes from src-tl: regenerate it and its Ast and follow in the proofs" >&2
  exit 1
}
cd "$root/lean"
if grep -rnE --include='*.lean' '\b(sorry|native_decide|bv_decide)\b' Ledger Invariants Gen0 Glue Ledger.lean Invariants.lean Gen0.lean Glue.lean LedgerMain.lean LedgerAxioms.lean; then
  echo "ledger-axioms: sorry, native_decide or bv_decide in the sources" >&2
  exit 1
fi
lake build Invariants Gen0 Glue > /dev/null
for f in $(grep -rl --include='*.lean' 'include_str' Gen0 Glue); do
  out=$(lake env lean "$f" 2>&1) || { printf '%s\n' "$out" >&2; echo "ledger-axioms: lean/$f fails against the sources it reads" >&2; exit 1; }
done
# LedgerAxioms.lean names the hand-written theorems; Invariants/Clauses/Axioms.lean
# (scripts/ledger-clauses.sh) the generated clause theorems.
total=0
for af in LedgerAxioms.lean Invariants/Clauses/Axioms.lean; do
  [ -f "$af" ] || continue
  out=$(lake env lean "$af" 2>&1)
  n=$(grep -c '^#print axioms' "$af")
  seen=$(printf '%s\n' "$out" | grep -cE "^'[^']+' (depends on axioms|does not depend on any axioms)" || :)
  bad=$(printf '%s\n' "$out" | grep -E "depends on axioms" | sed 's/.*depends on axioms: \[//; s/\]$//' | tr ',' '\n' |
    sed 's/^ *//' | grep -vxE 'propext|Quot.sound|Classical.choice' | sort -u || :)
  if [ "$seen" -ne "$n" ] || [ -n "$bad" ] || printf '%s\n' "$out" | grep -q 'error'; then
    printf '%s\n' "$out" >&2
    echo "ledger-axioms: $af: $seen of $n theorems checked; other axioms: ${bad:-none}" >&2
    exit 1
  fi
  total=$((total + n))
done
echo "ledger-axioms: $total theorems, axioms only propext, Quot.sound, Classical.choice"
