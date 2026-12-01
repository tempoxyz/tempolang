#!/bin/sh
# biohist.sh OUT: while it runs (until SIGINT, which load.sh sends at a
# phase's end), what the block layer issued and how the page cache answered,
# for scripts/storage/biohist.py (load.sh LOAD_BIOHIST=1; root, bpftrace):
#   @rq[dev, rwbs, bytes]  every request issued to a device (block:block_rq_issue:
#                          after md's split and the scheduler's merges, so one
#                          per device IO; rwbs "RA" marks readahead)
#   @acc, @add, @dirty     folio_mark_accessed, filemap_add_folio and
#                          folio_account_dirtied calls (bcc cachestat's
#                          method on today's folio names): page-cache hits
#                          and misses, system-wide; when the kernel lacks one
#                          of them the hit rate is not reported
set -eu
[ $# = 1 ] || { echo 'usage: biohist.sh OUT' >&2; exit 2; }
o=$1; pc=
for f in folio_mark_accessed filemap_add_folio folio_account_dirtied; do
  grep -q " $f\$" /proc/kallsyms 2> /dev/null || { pc=no; break; }
done
p='tracepoint:block:block_rq_issue { @rq[args.dev, str(args.rwbs), args.bytes] = count(); }'
[ -n "$pc" ] || p="$p kprobe:folio_mark_accessed { @acc = count(); } kprobe:filemap_add_folio { @add = count(); } kprobe:folio_account_dirtied { @dirty = count(); }"
exec bpftrace -q -o "$o" -e "$p"
