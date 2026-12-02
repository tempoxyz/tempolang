#!/bin/bash
# W3 pwe: Rust tempo's replay (xe_box.sh verify, VERIFY_TL=0) of each TAG, RR_CHUNK blocks a file, in parallel
. ~/.cargo/env
cd /home/ubuntu/tempolang
export SD=/data/storage DS=bloat10gf PATH=/data/storage/bin:$PATH
echo "leftovers:"; pgrep -af 'rust_replay|tempo-reth' | cut -c1-200
pkill -f rust_replay.sh; pkill -f tempo-reth; sleep 3; pkill -9 -f tempo-reth; pkill -9 -f rust_replay.sh; sleep 1
pgrep -af 'rust_replay|tempo-reth' | cut -c1-200
for t in "$@"; do echo "## partial $t"; tail -3 $SD/results/$t.rust.log 2>/dev/null; ls $SD/results/$t.rust/chain/blocks 2>/dev/null | wc -l; tail -2 $SD/results/$t.rust/import.log 2>/dev/null | cut -c1-200; done
pids=""
for t in "$@"; do (RR_CHUNK=${RR_CHUNK:-25} VERIFY_TL=0 bash scripts/engine/xe_box.sh verify $t > /data/runs/$t.verify.out 2>&1; echo "VERIFY $t rc=$?" >> /data/runs/$t.verify.out) & pids="$pids $!"; done
wait $pids
for t in "$@"; do echo "=== $t"; grep -a 'xe_box\|VERIFY' /data/runs/$t.verify.out | tail -8; grep -h 'rust_\|import_chain\|verify_n' $SD/results/$t.jsonl | tr '\n' ' '; echo; cat $SD/results/$t.rust/summary 2>/dev/null | head -5; done
echo VERIFY_DONE $(date -u)
