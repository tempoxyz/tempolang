#!/bin/sh
# Offline serial CI/native gate. Run locally only with the root's heavy-lane GO.
# usage: sh tests/node/fetch_live/run.sh [stdin-build0 compiler]
# No wrapper variables are cleared, rewritten or printed.
set -eu
R=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
C=$(command -v "${1:-${TL0C:-$R/seed/tlc}}")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
python3 -B "$R/tests/node/fetch_live/bootstrap_test.py"
python3 -B "$R/tests/node/fetch_live/build_contract_test.py"
python3 -B "$R/tests/node/fetch_live/model_test.py"
/bin/sh "$R/build-fetch-live.sh" "$C" "$T/fetch-live"
python3 -B "$R/tests/node/fetch_live/differential.py" "$T/fetch-live"
python3 -B "$R/tests/node/fetch_live/real_witness.py" "$T/fetch-live" "$C"
echo 'fetch_live: bootstrap, 17-case differential, real witness build/exec passed'
