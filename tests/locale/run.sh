#!/bin/sh
# Builds must not depend on the locale: bash sorts a glob's results by the
# locale's collation, and a source list read from a glob in another order
# can fail to compile (tl0c error 46 when a constant comes before the one it
# names) or compile to another binary. This builds the node's validator
# (scripts/node-devnet/build-validator.sh, run by bash rather than sh) and
# the fee-mode statedump (tests/evm/diff_fee_build.sh) under LC_ALL=C and
# again under en_US.UTF-8 and tr_TR.UTF-8, and requires the same source list
# from src-tl/node/sources.sh and byte-identical binaries. A locale the box
# does not have is a SKIP with its reason, never a PASS.
#   tests/locale/run.sh TLC        (from the repository root)
set -u
TLC=$1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
have() { locale -a 2> /dev/null | tr 'A-Z' 'a-z' | sed 's/utf-8$/utf8/' | grep -qx "$(echo "$1" | tr 'A-Z' 'a-z' | sed 's/utf-8$/utf8/')"; }
build() {
  L=$1
  LC_ALL=$L bash -c 'S=src-tl; . src-tl/node/sources.sh > /dev/null; echo "$PC"; echo "$HOOKS"; echo "$TRIE"; echo "$CRYPTO"' > "$T/list.$L" 2> "$T/err.$L" || return 1
  LC_ALL=$L bash scripts/node-devnet/build-validator.sh "$TLC" "$T/val.$L" > "$T/log.$L" 2>&1 || return 1
  LC_ALL=$L bash tests/evm/diff_fee_build.sh "$TLC" "$T/fee.$L" >> "$T/log.$L" 2>&1 || return 1
}
build C || { echo "FAIL locale/C: $(tail -n 1 "$T/log.C" "$T/err.C" | tr '\n' ' ' | cut -c1-200)"; exit 1; }
for L in en_US.UTF-8 tr_TR.UTF-8; do
  if ! have "$L"; then echo "SKIP locale/$L: not installed (locale -a)"; continue; fi
  if ! build "$L"; then echo "FAIL locale/$L: build failed: $(grep -m 1 'error' "$T/log.$L" "$T/err.$L" | cut -c1-200)"; fails=$((fails + 1)); continue; fi
  bad=
  cmp -s "$T/list.C" "$T/list.$L" || bad="$bad source-list"
  cmp -s "$T/val.C" "$T/val.$L" || bad="$bad validator"
  cmp -s "$T/fee.C" "$T/fee.$L" || bad="$bad statedump"
  if [ -n "$bad" ]; then echo "FAIL locale/$L: differs from C:$bad"; fails=$((fails + 1)); else echo "PASS locale/$L (source list, validator and statedump identical to C)"; fi
done
[ "$fails" = 0 ]
