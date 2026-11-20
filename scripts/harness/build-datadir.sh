#!/bin/sh
# Builds the tempolang datadir tool (src-tl/store/drivers/datadir_tool.tl)
# with the seed compiler (tlc build0), the engine linked in:
#   ENG=stub (default until src-tl/store/eng.tl lands): the TEST-ONLY
#     in-memory stand-in src-tl/store/drivers/eng_mem_stub.tl
#   ENG=eng: src-tl/store/eng.tl and its deps (ENG_DEPS, space separated)
# Usage: sh scripts/harness/build-datadir.sh [out]   (default target/datadir_tool)
set -eu
cd "$(dirname "$0")/../.."
OUT=${1:-target/datadir_tool}
mkdir -p "$(dirname "$OUT")"
TLC=${TLC:-tests/store/tlc}
S=src-tl
case ${ENG:-stub} in
  stub) E="$S/store/drivers/eng_mem_stub.tl" ;;
  eng) E="${ENG_DEPS:-} $S/store/eng.tl" ;;
  *) echo "build-datadir: ENG=stub|eng" >&2; exit 2 ;;
esac
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/crypto/keccak.tl $S/crypto/keccak_f.tl $S/rlp.tl \
  $S/store/mpt.tl $S/store/state_root.tl $E $S/store/datadir.tl \
  $S/store/drivers/datadir_tool.tl -o "$OUT"
