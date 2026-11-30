#!/bin/sh
# Check the axioms of every theorem lean/Axioms.lean names: each may use
# only propext, Quot.sound and Classical.choice (no sorryAx, no
# Lean.ofReduceBool, which native_decide and bv_decide add), and no source
# under lean/Tl0 may say sorry, native_decide or bv_decide.
#
#   scripts/lean-axioms.sh
#
# Needs a Lean toolchain (elan) on PATH or in ~/.elan/bin. Exit 0 when clean.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
PATH=$PATH:$HOME/.elan/bin
command -v lake > /dev/null || { echo "lean-axioms: no lake (install elan)" >&2; exit 2; }
cd "$root/lean"
if grep -nE '\b(sorry|native_decide|bv_decide)\b' Tl0/*.lean Tl0.lean Main.lean; then
  echo "lean-axioms: sorry, native_decide or bv_decide in the sources" >&2
  exit 1
fi
lake build Tl0 > /dev/null
out=$(lake env lean Axioms.lean 2>&1)
n=$(grep -c '^#print axioms' Axioms.lean)
seen=$(printf '%s\n' "$out" | grep -cE "^'[^']+' (depends on axioms|does not depend on any axioms)" || :)
bad=$(printf '%s\n' "$out" | grep -E "depends on axioms" | sed 's/.*depends on axioms: \[//; s/\]$//' | tr ',' '\n' |
  sed 's/^ *//' | grep -vxE 'propext|Quot.sound|Classical.choice' | sort -u || :)
if [ "$seen" -ne "$n" ] || [ -n "$bad" ] || printf '%s\n' "$out" | grep -q 'error'; then
  printf '%s\n' "$out" >&2
  echo "lean-axioms: $seen of $n theorems checked; other axioms: ${bad:-none}" >&2
  exit 1
fi
echo "lean-axioms: $n theorems, axioms only propext, Quot.sound, Classical.choice"
