#!/bin/sh
# The RPC store's tx hash table for one block whose transactions' hashes
# collide within the probe run (driver.tl): every transaction is found by
# hash after the block is filed. The follower's sources (STATE_FILES=full)
# with driver.tl in place of its driver.
# usage: sh tests/node/rpc_txtab/run.sh <stdin-build0 compiler, e.g. seed/tlc>
set -eu
[ "$#" = 1 ] || { echo "usage: $0 <tl0c>" >&2; exit 2; }
TLC=$1
root=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$root"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
trap 'exit 1' HUP INT TERM
export TMPDIR="$OUT"
unset CRYPTO_DIR STORE_DIR EXEC_DIR PC_FILES HANDLER_FILES TL_SYMS
if ! DRIVER="$root/tests/node/rpc_txtab/driver.tl" STATE_FILES=full TL0C="${TL0C:-$TLC}" \
    sh scripts/node-follow/build.sh tests/crypto/tlc.sh "$OUT/txtab" > "$OUT/build.out" 2> "$OUT/build.err"; then
    echo "rpc_txtab: FAIL build" >&2
    tail -n 5 "$OUT/build.out" "$OUT/build.err" >&2
    exit 1
fi
if ! "$OUT/txtab" < /dev/null > "$OUT/run.out" 2> "$OUT/run.err"; then
    echo "rpc_txtab: FAIL" >&2
    cat "$OUT/run.out" "$OUT/run.err" >&2
    exit 1
fi
printf '42 0\n' > "$OUT/want"
cmp -s "$OUT/want" "$OUT/run.out" || { echo "rpc_txtab: FAIL want 42 checks, 0 failed" >&2; cat "$OUT/run.out" >&2; exit 1; }
echo "rpc_txtab: ok ($(cat "$OUT/run.out"))"
