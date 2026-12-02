# rr-gen: the replay base's dump step, built in parallel

'rr-gen' replaces 'tempo init-from-binary-dump' (tempo v1.19.0, crates/state-bloat/src/import.rs)
in 'rust_replay.sh' make_base. It is an example of tempo/v1.19.0's own bin crate
('rr-gen-tempo-v1.19.0.patch'), so it links the tag's reth (31d05e14) and opens the datadir
exactly as the import does. 'tempo init --chain' still runs first.

    bash scripts/verify/rust_replay.sh build-rrgen            # -> $SD/bin/rr-gen-1.19.0
    RR_GEN=$SD/bin/rr-gen-1.19.0 bash scripts/verify/rust_replay.sh base
    rr-gen --chain GENESIS --datadir DIR [--threads N] [--tmp-dir DIR] STATE_BLOAT_BIN

It writes the same HashedStorages, StoragesTrie, AccountsTrie, block-0 StorageChangeSets
(static files) and StoragesHistory (RocksDB), and prints the import's
"Binary state dump loaded successfully total_blocks=.. total_entries=.. state_root=0x.." line
(check-base --root reads it from $b.dump.log).

## How

1. pass 1, N threads: each takes 1M-pair units of the dump, keccaks each slot, and appends
   (hashed slot, value) to a file per (address, hashed slot's first byte) and the raw slot
   (when genesis lacks it) to a file per (address, raw slot's first byte).
2. pass 2, hashed side (2/3 of the threads + one MDBX writer): each partition is sorted and
   merged with genesis's hashed storage; its subtrie (the node at [n, m]) is built by a
   HashBuilder retaining its branch nodes; the writer appends to HashedStorages in key order
   (a commit every 64M entries) and writes the nodes with reth's own storage-trie writer
   (packed keys). The 256 subtrie hashes are joined with HashBuilder::add_branch, as reth's
   walker joins stored branches. Accounts under 65,536 slots are built by one HashBuilder.
3. pass 2, raw side (the rest + one static-file writer): each partition's slots are sorted
   and deduplicated, merged with genesis's block-0 changesets and appended to
   StorageChangeSets in (address, slot) order; their history rows (last shard -> [0]) go
   to a sorted SST file per partition, ingested into StoragesHistory at the end.
4. the account trie: one HashBuilder over HashedAccounts and the storage roots.

## Dump/genesis collisions

The import merges genesis's hashed storage into its ETL collector after the dump and keeps
the last entry per key. The collector sorts each 200 MiB buffer with an unstable sort and
merges its files by (key, value), so for a key in different ETL files the greatest
compressed value wins (CompactU256: a length byte, then the big-endian bytes: the larger
number), not genesis's. rr-gen replays the collector's file boundaries and applies that
rule. At the bloat datasets the genesis values are the larger (every collision keeps
genesis's); a genesis with smaller values keeps the dump's, in both tools. Two different
values of one key in the same ETL file (a dump under ~200 MiB) depend on the unstable sort:
rr-gen exits 3 with the datadir as init left it, and make_base runs the stock import.

## Checked (hosted Hand, 4 shared vCPUs, 686 MiB dump: 4 tokens + nonce ring, 11.24M entries)

Every MDBX table, every static-file segment and every RocksDB table checksummed equal
('tempo db checksum') between the stock import and rr-gen, except VersionHistory (one row per
open, keyed by time):

| genesis | collisions | stock import | rr-gen (4 threads) | state root |
|---|---|---|---|---|
| localnet, 26 accounts | 20, genesis's kept | 560 s, 3.0 GiB | 87-129 s, 1.1-1.5 GiB | 0x0f75ac27... |
| localnet --accounts 3000 | 12,004, genesis's kept | 266 s, 3.0 GiB | 78 s, 1.1 GiB | 0x72321c64... |
| + 2,000 accounts, token 0 balances and supply shrunk | 16 genesis's, 4 dump's | 258 s, 3.0 GiB | 45 s, 1.0 GiB | 0x0b0d716e... |

The Hand was shared with other agents (load 5-20), so walls vary run to run.
'RR_INCR=1 rust_replay.sh check-base --root' passed on a base make_base built with RR_GEN
(and on the stock import's base).
