#!/bin/bash
# W3 pwe: Rust tempo's replay of each TAG's block store (xe_box.sh verify, VERIFY_TL=0), in parallel
exec > >(tee -a /home/ubuntu/verify.log) 2>&1
. ~/.cargo/env
cd /home/ubuntu/tempolang
export SD=/data/storage DS=bloat10gf PATH=/data/storage/bin:$PATH
pids=""
for t in "$@"; do (VERIFY_TL=0 bash scripts/engine/xe_box.sh verify $t > /data/runs/$t.verify.out 2>&1; echo "VERIFY $t rc=$?" >> /data/runs/$t.verify.out) & pids="$pids $!"; done
wait $pids
for t in "$@"; do echo "=== $t"; grep -a 'xe_box\|VERIFY' /data/runs/$t.verify.out | tail -8; grep -h 'rust_\|import_chain\|verify_n' $SD/results/$t.jsonl | tr '\n' ' '; echo; done
echo VERIFY_DONE $(date -u)
