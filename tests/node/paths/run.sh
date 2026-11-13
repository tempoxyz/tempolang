#!/bin/sh
# Differential vectors for the node precompile paths TIP20Factory
# createToken, TIP-20 role writes, FeeAMM burn / rebalanceSwap and
# distributeFees (src-tl/node/pc_sys.tl, pc_tip20.tl, pc_fee.tl): single
# mainnet (presto.txt.gz) and moderato (moderato.txt.gz) blocks whose txs
# hit those paths, as fetch.sh PRE=1 lines (prestate) plus fetch_state.sh
# H/X/Y/Z lines (the prestateTracer post-state of each account and slot the
# block wrote). No eth_getProof witness: these blocks are past the RPC's
# proof window, so the post-state lines stand in for the state root.
# usage: tests/node/paths/run.sh <tlc>    (repo root; env as tests/node/run.sh)
# Each block runs alone through the import driver and must execute with
# gas, receipts root and bloom matching and no unavailable step; its write
# set (state_store.tl x/y lines) must equal the X/Y lines: every Y slot's
# value, no other changed slot (EIP-2935 history writes aside: traces do not
# show system calls), and each X account's nonce and balance (and code hash
# for empty and 0xef code). Prints one line per block and
# "paths blocks=<n> pass=<p> fail=<f>"; exits 1 on any failure.
set -eu
TLC=$1
S=src-tl
D=tests/node/paths
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
"$TLC" build0 $S/rt.tl $S/node/hex.tl $CRYPTO $S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
n=0; pass=0; fail=0
for gz in $D/presto.txt.gz $D/moderato.txt.gz; do
  gzip -dc "$gz" > "$OUT/all.txt"
  C=$(awk 'NR == 1 && $1 == "C"' "$OUT/all.txt")
  for b in $(awk '$1 == "B" { print $2 }' "$OUT/all.txt"); do
    { [ -n "$C" ] && echo "$C"; awk -v B=$b '$1 == "B" { p = ($2 == B) } p' "$OUT/all.txt"; } > "$OUT/blk.txt"
    "$OUT/import" < "$OUT/blk.txt" > "$OUT/log" || true
    res=$(awk -v B=$b '
      FNR == NR {
        if ($1 == "Y") { a = tolower($2); sub(/^0x/, "", a); y[a " " $3] = tolower($4); ny++ }
        if ($1 == "S") { a = tolower($2); sub(/^0x/, "", a); s[a " " $3] = tolower($4) }
        if ($1 == "X") { a = tolower($2); sub(/^0x/, "", a); xb[a] = tolower($3); xn[a] = $4; xc[a] = tolower($5); nx++ }
        next
      }
      function strip(h) { h = tolower(h); sub(/^0x/, "", h); sub(/^0+/, "", h); return h }
      $1 == "y" && $2 == B { o[$3 " " $4] = tolower($5) }
      $1 == "x" && $2 == B { on[$3] = $5; ob[$3] = $6; oc[$3] = $7 }
      /^blocks=/ { ok = ($0 ~ / executed=1 / && $0 ~ / gas_ok=1 / && $0 ~ / receipts_ok=1 /) }
      /^unavailable/ { un = ($0 !~ /sender=0 state=0 exec=0 trie=0/) }
      /^reject/ { rj++ }
      END {
        bad = 0
        for (k in y) if (!(k in o) ? strip(y[k]) != strip(s[k]) : strip(o[k]) != strip(y[k])) bad++
        for (k in o) if (!(k in y) && substr(k, 1, 40) != "0000f90827f1c53a10cb7a02335b175320002935" && strip(o[k]) != strip(s[k])) bad++
        for (a in xn) {
          if (!(a in on) || on[a] != xn[a] || strip(ob[a]) != strip(xb[a])) bad++
          else if (xc[a] == "0x" && oc[a] != "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470") bad++
          else if (xc[a] == "0xef" && oc[a] != "309b8896ee4c1ff7ec1966155373dee42663b6b40c3fedc70ba501684848d2a3") bad++
        }
        printf "%s %d %d %d %d %d", (ok && !un && rj == 0 && bad == 0) ? "ok" : "FAIL", ny + 0, nx + 0, bad, rj + 0, un + 0
      }' "$OUT/blk.txt" "$OUT/log")
    n=$((n + 1))
    case "$res" in ok*) pass=$((pass + 1));; *) fail=$((fail + 1));; esac
    set -- $res
    echo "$1 $(basename $gz .txt.gz) $b slots=$2 accounts=$3 bad=$4 rejects=$5 unavailable=$6"
  done
done
echo "paths blocks=$n pass=$pass fail=$fail"
[ $fail -eq 0 ]

