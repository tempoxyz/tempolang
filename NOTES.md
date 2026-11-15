# lane r3_root (replay bet R3: async state-root pipeline) — DROPPED by lead, handoff
branch: wip/r3-root (= origin/main eb3857d + this NOTES.md only; no code written yet)
state: design done from reading the code, nothing implemented or measured. No box used, no PRs.

## What the code does today (main eb3857d)
- Follower (drivers/node_follow.tl, STATE_FILES=full) roots via store/state.tl state_root -> st_sync (dirty slot/account
  lists st_ds/st_da -> mm_put into mpt_mem tries, mm_flush_* hashes dirty nodes level by level, 8-way keccak) -> mm_root.
- Only root code touches tries (mm_*, ST_A_SNODE, st_atrie); executor-side state uses the flat tables only.
- import.tl:2156 already defers roots (imp_root_every, Q's 3rd arg): state=na, parent check skipped (proot=0);
  node_follow root_settle() checks at snapshot/EOF. all_ok does NOT require state_v (deferred counts ok).
- #265 'O' line: chunk-level pipelined verification in forked verifiers (exists; not this bet).
- Pool compaction (st_compact) at 3/4 of MM_POOL=8GB rebuilds tries from tables.
- Old profile: root ~35% of block time before level-by-level hashing; so in-process overlap ceiling ~1.3-1.5x alone.

## Design (for whoever picks it up)
1. store/state.tl new rp_* section: forked root worker process (fork = syscall 57, like st_par_hash) owns the tries
   (COW copy). Shared memfd ring: header (head/tail seq, bad count, first bad number, last root, root ns sum,
   sleeping flags, stop) + K block descriptors + payload byte ring.
2. Executor at each committed block (node_follow after imp_advance(0), when imp_root_deferred==1): rp_submit(num,
   imp_p_state_root): mark each dirty slot's account dirty (as st_sync), serialize [addr][record bytes] of dirty
   slot (ST_S_SIZE=144) and account (ST_A_SIZE=296) records, clear dirty flags, st_dsn=st_dan=0, bump head;
   block if head-tail>=K.
3. Worker: copy records into its private copy at the same addresses (preserve its own ST_A_SNODE), st_dirty_s/a,
   then the unchanged state_root path; compare to expected; record ok/bad/first_bad, ns per block.
4. Compaction: worker never compacts; it raises need_compact; executor drains, stops worker, forks a fresh worker
   that runs st_compact from the (authoritative) tables, then continues. First fork = same path minus compact
   (inherits tries + dirty lists, so consistent).
5. state_root() in pipeline mode = submit (no expectation) + drain + return worker's root (keeps root_settle,
   snapshots, state_full's stacked-block parent check correct).
6. Enable via env TL_ROOTPIPE=K (parse like import.tl imp_px_getenv), set imp_root_every=1<<62 so every block defers.
   Stubs rp_* needed in node/state_store.tl (witness follower build) and any other follower state backend.
7. Summary: rp_ok, rp_bad, rp_first_bad, root_us_x100 (worker), rp_stall_ms (executor); exit nonzero if bad>0.
   Canary: TL_ROOTPIPE_CANARY flips one expected root byte at a block -> must report bad; st_canary=3 in worker too.
8. Sync: futex (202) waits with ~200us timeout + sleeping flags (lost wakeups bounded); wait4 WNOHANG to detect worker death.
9. Honest limit: with every block's root checked, cross-block dirty-node dedupe of hashing is impossible (each block's
   dirty paths must be hashed at that version); K is the in-flight depth. Subtrie parallelism inside the worker should
   reuse agent 110's (tp_parbuild3) sharded root hashing — coordination message sent (ids 681/682), no reply yet.
10. Receipts root still on the executor (trie_iface memo); could ship receipts to the worker as step 2.

## Measured: nothing. Box job not written.

