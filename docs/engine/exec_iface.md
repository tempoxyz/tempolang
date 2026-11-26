# Execution and the store: the interface W5 proposes (draft)

Status: draft for the lead and W1 (disk3), 2026-11-26. Workstream W5 (execution, ENGINE.md section 3 item 4).

## What exec does today (every STATE_FILES mode)

- exec/state.tl keeps per-block tables (sx_*): a dense account index, an open-addressing slot table of 192-byte entries (account, key, current, original, warm flag, ...) and a journal. sx_reset empties them before every block.
- A first touch of a slot in a block misses: sx_sfind_s -> tempo.tl tp_miss_slot -> tp_if_sload -> state_sload -> the backend (store/state.tl st_sget / st_probe for full; disk2 v2_slot behind it). A slot touched in every block (the fee manager's balance, ring_ptr, a hot sender) is looked up twice per block, in two tables.
- Writes go to the sx entry (journaled per tx); at the batch's end (tp_bat_flush, once a block in build mode) every dirty entry is written again into store/state.tl (px_sstore -> bk_state_sstore -> st_smk: a second lookup, a new store entry for a new slot, keccak of the slot for its trie key), which the root then reads a third time.
- Measured on main (in-memory builder bench, txgen tip20 shape, Hand perf, ratios): the write-back flush is 14.6% of execution, the miss loads ~20% of the nonce and transfer lanes' lookups (st_probe, DRAM misses), page faults of new store entries 4% of all samples.

## What exec needs from the resident record table

One table, shared, not two copies:

1. rt_find(owner20, key32) -> record id (u32), or RT_ABSENT with the slot's home already reserved, no device read on the serial path (admission prefetched it; a miss there is the bug-level event ENGINE.md 3.2 counts). The record holds the committed value (the parent block's post-state: EIP-2200's original value) and a per-block current value.
2. Exec's sx entries keep the record id. sx_reset stays per block (warm marks, journal), but a miss becomes one probe of the record table instead of state.tl + backend, and the entry's original value comes from the record.
3. The trie key keccak(slot) and keccak(owner) are computed once per record (at load or admission) and kept in it, so neither exec's write-back nor the root hashes a key again.
4. At each transaction's end (or the block's), exec emits its write set as (record id, new value) pairs into the write-set ring (ENGINE.md section 3), not as state.tl writes: the root workers and the persister consume the ring; nothing re-looks-up a key.
5. Block N+1 executes on N's post-state while N roots: the record's current value is N's; N+1's writes go to its own block-level delta (by record id) until N seals.

Contract for W1, in calls exec makes per transaction (tip20 transfer, fee, expiring nonce: ~8 distinct records, ~6 written):

| call | when | cost target |
|---|---|---|
| rt_find(owner, key) | first touch in a block (sx miss) | one cache-resident probe, ~50 ns |
| rt_committed(id) -> word | with rt_find | in the record |
| rt_ws_put(id, word) | write set emission | append to a ring, ~10 ns |
| rt_prefetch(owner, key) | admission / one tx ahead | issues the probe's line loads |

## What W5 does on its side

- The fast lanes (node/handler_ft.tl) already resolve each slot once per transaction; with record ids they resolve once per block.
- tp_bat_flush's per-entry write-back becomes the write-set emission above, behind the backend seam (STATE_FILES=disk3 only); full and replay keep today's path byte-identical.
