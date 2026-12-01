# rr_patch: tempo/v1.19.0's reth, incremental from block 1

`reth-31d05e14-incremental.patch` changes five stage conditions in the reth that
tempo v1.19.0 pins (paradigmxyz/reth 31d05e14329ec25e0d559f901502c959aa04ddd8).
Each is gated on `TEMPO_RR_INCREMENTAL`, so without that variable the binary
is stock:

- `stages/merkle.rs`: `from_block == 1` forces a whole-trie rebuild;
- `stages/hashing_account.rs`, `stages/hashing_storage.rs`: the same for
  hashing;
- `stages/index_account_history.rs`, `stages/index_storage_history.rs`:
  `first_sync` clears the table and indexes from block 0, genesis included.

## Why

A tempolang chain starts at block 1 on a dataset's state, so every
`scripts/verify/rust_replay.sh` replay hit all five rebuilds on its first
block, over the whole state. At 25 GiB block 1 alone took more than 13
minutes, and at 100 GiB the replays did not fit a bench box.

## What it changes, and what it doesn't

With the patch the stages start from the base's own tables. The dump import
writes the trie, and the hashed state is already there. Execution, the EVM,
the trie's hashing and the check of every block's state root against its
header are reth's own and unchanged.

The incremental root trusts the base's trie tables. So `rust_replay.sh
check-base` validates each base once per genesis: block 1 is replayed by
stock 1.19.0 (the full rebuild) and by the patched binary, both all_ok, and
only then is the base marked.

## Measured

At bloat10gf, on m4-metal-large in FRA, for a 181-block, 1.46M-tx chain:

| replay | wall time | result |
|---|---|---|
| stock | 1,375 s (base import included) | all_ok |
| patched | 300 s | all_ok |
| block 60's state root planted bad | | FIRST BAD block 60 (state_root), stock and patched |
| block 1's state root planted bad | | FIRST BAD block 1 (state_root), patched |
| one bit of one bloat slot (pair 100,000 of the dump's first account) changed in the base's dump | | FIRST BAD block 1 (state_root), patched |

The AWS netbench run 46533732581 (10,000 MiB bloat, `scripts/netbench/aws_replay.sh`) was also replayed.
Stock 1.19.0 replayed both phases all_ok, as before: baseline-1 (394 of 394, 2,459 s) and feature-1
(378 of 378, 2,462 s). With the patch, after `check-base` on its rebuilt base, baseline-1 was all_ok,
394 of 394, in 442 s.

## Labels

Rows verified with it say `Rust 1.19.0 ... + rr_patch <sha256 16>` in
`result.json`'s rust_version, with `rr_patch` and `base_trie_ok`. Stock
1.19.0 (`RR_INCR` unset) stays the default wherever a replay fits, which
includes 10 GiB and under. Build the binary with `rust_replay.sh build-rrp`.

## check-base --root (for bases where the stock block-1 run doesn't fit)

`rust_replay.sh check-base --root` runs `rr_trie_check` (`rr_trie_check.rs`, built by `build-rrp` as an
example of tempo's state-bloat crate) read-only over the base. It checks two things:

1. The state root from the stored trie, with every stored node's hash taken as stored and nothing rebuilt,
   against the root the dump import computed in full.
2. 256 random storage leaves of the accounts that have stored trie nodes, each recomputed from hashed state
   through a multiproof along its path, against the stored nodes.

A pass marks the base `base_trie_ok "root"`; a full check-base marks it 1.

Validated at bloat25gfz (m4-metal-large FRA, the 1cd1dc372c0e31db base: 26 accounts, 9 with storage, 5 with
stored storage-trie nodes, 425M slots):

| check | result | wall time |
|---|---|---|
| full check-base: stock block 1, then incremental | base_trie_ok=1 | 1,144 s for the stock run |
| check-base --root on the same base | base_trie_ok=root (root equal, 256 of 256 leaves) | under 1 s |
| one account's nonce changed in hashed state | caught by the root (root_ok=0) | |
| expected root off by a nibble | caught by the root | |
| one leaf's value changed under stored nodes, sampled (seed 7) | root passed (stored hashes); caught by the sample: recomputed storage root differs | |
| the same leaf, other seeds (9, 11) | passed: the sample is probabilistic | |
| a leaf changed in an account with no stored nodes | caught by the root (that trie is hashed in full) | |

A replay on a base marked only by `--root` (245 blocks, 251,918 txs) was all_ok in 128 s, with
`base_trie_ok "root"` in its result.json.
