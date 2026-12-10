#!/usr/bin/env bash
# n4_replay.sh: replay a scripts/netbench/n4.sh run's validator 0 block store
# (W/keep.blocks) on a STATE_FILES=full validator (REF) from genesis, every
# block executed and its roots checked, then compare every height validator
# 0 finalized (its F lines) with REF's block hash over RPC. Prints "REPLAY OK"
# or "REPLAY MISMATCH". F lines without n= (pending, "F <n> <hash> pend ...")
# carry no finalized height and are skipped.
# usage: REF=<STATE_FILES=full validator ELF> bash scripts/netbench/n4_replay.sh <W>
set -uo pipefail
D=${1:?}; REF=${REF:?}; V=$D/vs; P=${PORT:-19490}
rm -rf "$V"; mkdir -p "$V"
cp "$D/keep.blocks" "$V/journal.blocks"
{ echo "H $P"; cat "$D/g.lines"; } > "$V/vin"
"$REF" 18900 1111111111111111111111111111111111111111111111111111111111111111 - "$D/genesis.json" 60 "$V/journal" < "$V/vin" > "$V/out" 2> "$V/err" & p=$!
end=$(( $(date +%s) + 1800 ))
while ! grep -q "^node: caught up to " "$V/out" && kill -0 $p 2> /dev/null && [ "$(date +%s)" -lt $end ]; do sleep 0.5; done
grep -aE "^node: (from the block store|caught up|block store replay stopped)" "$V/out" | head -5
grep -aE "^F [0-9]+ [0-9a-f]{64} " "$D/validator-0/tempo-node.log" | sed -nE "s/^F [0-9]+ ([0-9a-f]{64}) (.* )?n=([0-9]+)( .*)?$/\3 \1/p" | sort -n -u > "$V/fin"
ok=0; bad=0; first=""; last=""
while read -r n d; do
  h=$(printf '{"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":["0x%x",false]}' "$n" | curl -sf -m 10 -X POST -H "content-type: application/json" --data-binary @- "http://127.0.0.1:$P" | jq -r ".result.hash // empty")
  if [ "$h" = "0x$d" ]; then ok=$((ok + 1)); [ -n "$first" ] || first=$n; last=$n; else bad=$((bad + 1)); [ $bad -le 3 ] && echo "mismatch n=$n ref=$h val=0x$d"; fi
done < "$V/fin"
kill -9 $p 2> /dev/null; wait $p 2> /dev/null
# REF's forked workers carry the same command line
for _ in 1 2 3 4 5; do pkill -9 -f "$V/journal" 2> /dev/null || break; sleep 0.2; done
echo "finalized heights on validator 0: $(wc -l < "$V/fin"); REF hash matches: $ok ($first..$last); mismatches: $bad"
if [ $bad = 0 ] && [ $ok -gt 0 ]; then echo "REPLAY OK"; else echo "REPLAY MISMATCH"; exit 1; fi
