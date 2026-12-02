#!/bin/sh
# Speculative build child startup worker-region lifecycle test:
# exercises kill mid-worker-execution, subreaper reaping of child and workers,
# MADV_REMOVE zeroing on reuse, exhaustion fallback (imp_px_w = 0), and real
# pr_fx_spawn / pr_fx_reap(0) / pr_fx_reap(2) / pr_fx_zpoll cycles.
# usage: tests/node/fx_regions/run.sh <tlc>   (from repository root)
set -eu
TLC=${1:-seed/tlc}
OUT=$(mktemp -d "${TMPDIR:-/tmp}/fx_regions.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
S=src-tl
export STATE_FILES=full
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
CERT=${CERT_FILES:-$S/node/vt_cert_none.tl}
BIN=$OUT/fx_regions
TL0C="$TLC" sh tests/crypto/tlc.sh build0 \
  $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl \
  $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/node/mempool.tl \
  $S/node/voter.tl $S/node/propose.tl $S/node/admok.tl $S/node/pr_lane.tl \
  $S/node/enc_bnd.tl $S/node/pr_hx.tl $S/node/pr_held.tl $CERT \
  $S/node/val_rpc_none.tl $S/net/args.tl tests/node/fx_regions/driver.tl -o "$BIN"
res=$(TL_PAR=2 TL_PAR_BUILD=1 TL_PAR_MIN=1 TL_WARM_BUILD=0 TL_PX_KRING=0 "$BIN")
echo "$res"
echo "$res" | grep -q '^fx_regions ok checks=[0-9]'
# Verify zero lingering child or worker processes
left=""
for q in /proc/[0-9]*; do
  [ "$(readlink "$q/exe" 2> /dev/null || true)" = "$BIN" ] && left="$left ${q#/proc/}"
done
if [ -n "$left" ]; then
  echo "fx_regions: FAIL lingering processes:$left" >&2
  kill -9 $left 2> /dev/null || true
  exit 1
fi
