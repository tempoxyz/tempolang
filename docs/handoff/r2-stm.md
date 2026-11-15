# lane r2_stm (replay bet R2: Block-STM across blocks) — DROPPED by lead (master thread runs it as its own lane)
branch: wip/r2-stm (local worktree ~/pyramid-workspace/wt/r2_stm) = origin/main eb3857d, NO commits (nothing to push)
state: design only, no code, no box jobs, no background processes, no slot held.
findings:
- post-T8 100k range = 44,436 txs over 100,000 blocks (<0.5 tx/block): in-block parallelism (TL_PAR #286) is useless there; only cross-block helps.
- existing cross-block options on main: chunked replay from prep-pass deltas (bench-par.sh, X lines) and O-mode pipelined verification (#265: executor with deferred roots + forked verifiers checking every root).
- 5,000 Mgas/s on the 9254 = 1.67 s for the range = 7.5x one core; committer serial part must be <13% (roots are R3/agent 120's).
design (for whoever continues):
- persistent workers forked once at the first Y block (after U load); block file mmapped before fork; worker w takes blocks i%W (later: sender affinity via a stateless recovery stage).
- worker: catch up a shared committed-write log (px write-op format: PX_W_ACCT/SLOT/CODE/DESTROY/CC, applied with exec_par_commit's write loop), decode block, imp_block_env, recover senders, exec_par_run per user tx, apply own record writes tentatively (same-sender chains), publish per-tx header (as imp_px headers).
- committer: imp_px_exec-style consume (exec_par_commit validates reads vs committer state = correctness, existing canaries apply); system txs/reruns run locally; stop XB on any non-ok block.
- log completeness: writes also come from import.tl imp_cc (committee), exec/forks.tl, exec/node_adapter.tl:210 (parent hash), not only tempo.tl px_set_*; hook the bottom (store/state.tl st_dirty_a/st_dirty_s, or state_* writes) to be complete.
- then move stateless per-block work (seal keccak, tx root, P-384 attestation) into workers.
next: implement above in import.tl imp_xb_* + node_follow.tl Y path; tests/node/xb with canary (TL_PAR_CANARY=1 must break); box job modeled on ~/lanes/boxq/si-1.md at TL_XB=1/8/24/47.
- complete per-block write set already exists: store/state.tl dirty lists st_da[0..st_dan) (account records) and st_ds[0..st_dsn) (slot records), filled by st_dirty_a/st_dirty_s on every write path; serialize them into the shared log right before state_root clears them (no new hook in state.tl needed beyond reading these).
