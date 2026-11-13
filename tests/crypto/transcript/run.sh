#!/bin/sh
# Transcript vectors for src-tl/crypto/transcript.tl: the scenarios of
# transcript.rs's tests, the transcript part of commonware's conformance logs
# (seeds 0..31) and the SAKE / CUPS key schedules (fixed.txt), and frozen
# random scripts of new / append / commit / fork / resume / summarize / noise
# (frozen/random.txt.gz), all from a Python port of commonware's Transcript
# that matched commonware's conformance hashes (TranscriptV0Ops / V1Ops).
# usage: tests/crypto/transcript/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/blake3.tl crypto/transcript.tl crypto/drivers/transcript.tl -o "$out/tr" >/dev/null
fail=0
for f in "$here/fixed.txt" "$here/frozen/random.txt.gz"; do
  r=$(vec "$f" | "$out/tr") || { printf '%s\n' "$r" | head -5; echo "transcript: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1
