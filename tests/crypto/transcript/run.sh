#!/bin/sh
# Transcript vectors for src-tl/crypto/transcript.tl: the scenarios of
# transcript.rs's tests and the SAKE / CUPS key schedules (fixed.txt), and
# random scripts of new / append / commit / fork / resume / summarize /
# noise, all from vectors.py's Python port of commonware's Transcript over
# the 'blake3' package (which first asserts the Rust tests' properties).
# conformance.py first checks the port against the conformance hashes
# committed in commonware (TranscriptV0Ops / V1Ops). usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-200}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/blake3.tl crypto/transcript.tl crypto/drivers/transcript.tl -o "$out/tr" >/dev/null
python3 "$here/conformance.py"
python3 "$here/vectors.py" random "$out/random" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
fail=0
for f in "$here/fixed.txt" "$out"/random.*; do
  r=$("$out/tr" < "$f") || { printf '%s\n' "$r" | head -5; echo "transcript: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1
