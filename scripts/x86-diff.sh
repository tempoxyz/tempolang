#!/bin/sh
# The x86-64 model (lean/Tl0/X86.lean) against the processor: N random
# instances of the instruction forms its decoder accepts (all but control
# flow and rsp; the SIB, bswap and shift forms weighted), each run on this
# machine inside a static ELF that dumps the registers, the flags and the
# memory its operand addressed, and by the model's decodeSeg and exec from
# the same state (lean/X86Diff.lean). A difference in a register, CF, ZF,
# SF, OF (where the SDM defines it) or a byte is printed and fails the run,
# as does a form among SIB, bswap and the three shift encodings with fewer
# than N / 100 instances; first, N / 10 instances with an inc rax added on
# the processor's side only must all differ. docs/ARCHITECTURE.md's claims_x86_model_lines
# ratchet asks for this run whenever the model grows.
#
#   scripts/x86-diff.sh [N] [SEED] [OUT]     (defaults 3000, 1, a temp dir)
#
# Needs elan (lean/lean-toolchain pins the version) and an x86-64 Linux.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
n=${1:-3000}
seed=${2:-1}
out=${3:-$(mktemp -d "${TMPDIR:-/tmp}/x86diff.XXXXXX")}
PATH=$PATH:$HOME/.elan/bin
command -v lake > /dev/null || { echo "x86-diff: no lake (install elan; lean/lean-toolchain pins the version)" >&2; exit 2; }
[ "$(uname -m)" = x86_64 ] || { echo "x86-diff: needs an x86-64 machine" >&2; exit 2; }
mkdir -p "$out"
cd "$root/lean"
lake build Tl0.X86 > "$out/build.log" 2>&1 || { tail -n 20 "$out/build.log" >&2; exit 1; }
# the comparison must see a change: an inc rax run on the processor only
lake env lean --run X86Diff.lean "$out" "$((n / 10 + 1))" "$seed" plant || { echo "x86-diff: FAIL the planted inc rax was not seen" >&2; exit 1; }
exec lake env lean --run X86Diff.lean "$out" "$n" "$seed"
