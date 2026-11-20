#!/bin/sh
# Storage scorecard axis "commit": per-block commit and state root of
# tempolang's store engine at a given state size (docs/STORAGE.md section 1.2
# and 2: "Commit and root", "Startup from the datadir"; docs/ARCHITECTURE.md,
# "Storage scorecard").
#   scripts/storage/commit.sh <accounts> <blocks> <updates> [contract_every [slots_avg [pool [disk_mib [log_mib [lazy]]]]]]
#   scripts/storage/commit.sh 1000000 20 10000 10 100 40000 16384 64 0     STORAGE.md's 10M-slot row
# Runs tests/store/root_bench.sh (trie_db.tl over kv.tl over filedisk.tl in
# $SD/commit/) and reports its numbers under dataset rb<slots>: load
# entries/s, bytes_per_slot (disk bytes per stored entry), root_ms and
# commit_ms per block (avg, p50 of the root, max of the commit), block_ms,
# reopen_ms, peak RSS. Only tempolang has this engine: there is no reth or
# zempo row; their per-block cost is the replay axis.
# STORE_SRC (default this checkout) is the tempolang tree whose store is
# measured, so a before/after pair is two checkouts: IMPL=tempolang@before.
set -eu
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/impl.sh"
impl=${IMPL:-tempolang}; src=${STORE_SRC:-$SB_ROOT}
SB_IMPL_VERSION=tempolang-$(git -C "$src" rev-parse --short=10 HEAD)
mkdir -p "$SD/commit" "$SD/logs"; log=$SD/logs/commit-$(date +%s).log
export TMPDIR=$SD/commit
SB_DIR=$SD/commit sb_run "$log" sh -c 'cd "$0" && exec sh tests/store/root_bench.sh "$@"' "$src" "$@"
kv() { tr ' ' '\n' < "$log" | sed -n "s/^$1=//p" | tail -n 1; }
ds=rb$(kv slots)
ok=1; [ "$SB_STATUS" = 0 ] && grep -q '^root_bench: ok' "$log" || ok=0
[ $ok = 1 ] || { echo "storage: commit exit $SB_STATUS (log $log):" >&2; tail -3 "$log" >&2; }
sb_emit commit "$impl" "$ds" ok $ok bool
sb_emit commit "$impl" "$ds" load_entries_per_s "$(kv load_entries_per_s)" 1/s
sb_emit commit "$impl" "$ds" bytes_per_slot "$(kv bytes_per_entry)" B
sb_emit commit "$impl" "$ds" root_ms_avg "$(sb_div "$(kv blk_root_us_avg)" 1000 1)" ms
sb_emit commit "$impl" "$ds" root_ms_p50 "$(sb_div "$(kv blk_root_us_p50)" 1000 1)" ms
sb_emit commit "$impl" "$ds" commit_ms_avg "$(sb_div "$(kv blk_commit_us_avg)" 1000 1)" ms
sb_emit commit "$impl" "$ds" commit_ms_max "$(sb_div "$(kv blk_commit_us_max)" 1000 1)" ms
sb_emit commit "$impl" "$ds" block_ms_avg "$(kv blk_ms_avg)" ms
sb_emit commit "$impl" "$ds" updates "$(kv updates)" 1
sb_emit commit "$impl" "$ds" reopen_ms "$(kv reopen_ms)" ms
sb_emit commit "$impl" "$ds" peak_rss_bytes "$SB_PEAK_RSS" B
sb_emit writeamp "$impl" "$ds" commit_proc_write_bytes "$SB_WPROC" B
