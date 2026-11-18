#!/bin/sh
# Default node CI entry: raw stdin-build0 compiler, finite offline acceptance.
# No GO variable bypass: this calls the shared test body, not the local guard.
set -eu
[ "$#" = 1 ] || { echo "usage: $0 <stdin-build0 compiler>" >&2; exit 2; }
R=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
C=$(command -v "$1")
case "$C" in /*) ;; *) C=$PWD/$C;; esac
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
timeout --signal=TERM --kill-after=5s 180s \
  /bin/sh "$R/tests/mixnet/follow/run.sh" "$C" "$OUT"
