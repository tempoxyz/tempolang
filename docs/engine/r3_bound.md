# Bounding r3's memory under the stager (W2, 2026-11-29)

## Problem
Under the stager (TL_D3_STX=1) r3 never restarted (state_disk3_r3.tl d3s_post skipped the TL_D3_R3_EPOCH restart when d3x_on), and nothing evicts resident tries. On a cold load each worker's pool grew linearly (box: 1.2 -> 4.5 GB per worker in 100 s) until MEM_CAP killed the node.

## Choice: the stager forks r3's workers
- Eviction alone is unsound: workers read the pages through the reader epoch pinned at their fork (store/v3_r3p.tl), so a subtrie dropped to a stub would be revealed again at fork-time content.
- A restart at the validator's reader view needs prefix summaries and leaves at a view (r3p_sum, r3p_leaves, r3p_depth, r3p_cnt). state_disk2_rd.tl's sd2r_* reads keys only, and a reader's view must keep advancing so the node can free older views.
- The stager owns v2: its pages and summaries are the store's. Forking the workers from it at an entry P where its pages hold every entry before P gives what d3s_go/d3s_regp give without the stager: workers over the pages on reader epochs reserved before their fork.

## Restart sequence
The validator asks for new workers and keeps rooting with the old ones until the stager has them ready (two steps, d3s_xstep in d3s_post):
1. Post (d3s_xpost): some worker's live pool units (r3_wstat(w, 7)) times 128 bytes past TL_D3_R3_MIB MiB (default 1536; 0 never; TL_D3_R3_XU sets the budget in units, for tests), and no published entry the stager has not taken is an xe block (d3s_xe_free). The validator names its own open-time reader slots for the stager to release later (D3X_VSLOT) and posts D3X_R3ARG, D3X_R3FL, D3X_R3REQ = n (d3x_r3_post); it does not wait.
2. Stager (d3x_r3_fork, a step of its loop between entries, at q = entries taken): the current workers' pids and slots set aside (d3x_opid, d3x_oslot), every layer merged into the pages (d3x_r3_settle: a merge in flight adopted, then one more), one new reader slot per worker (v2e_reserve_gen), the ring held on [q, put) (D3X_R3HOLD = q + 1: d3x_low, the ring's low bound, is the smaller of it and the entries taken), the tries' depth count (D3X_R3LD), the workers forked (r3_fork_workers: each makes the store's shared writable maps read-only in itself, d3x_ro_fill, then waits at the gate D3X_R3GO before it touches r3's rings), their pids and slots (D3X_NPID, D3X_NSLOT), D3X_R3P = q, then the ack. The old workers go on rooting all the while.
3. Switch (d3s_xswitch, the first close that finds the ack and no xe entry in [P, put)): deferred roots settled, r3_stop (the old workers leave; another process's are waited for on their gone word, at most about 10 s, then killed), r3_rings_reset, the new pids and slots adopted (r3_remote_set), the gate opened and the hold dropped (d3x_r3_go: bucket records on again from the fork's depth count), the published entries [P, put) streamed as r3 records (d3s_xcatch), then the kept path from the start (d3s_np = 0) at the next sync, as after any restart.
4. The stager, once it sees the gate open (d3x_r3_old): the old workers reaped (10 s at most, the rest counted as unreaped=) and their slots and the validator's named ones released. Until then it reaps old workers that exit, so a dead one vanishes for the validator's r3_wdead.
5. The next close roots as usual; finalization still checks r3's root against each sealed root (exit 73).

TL_D3_R3_XSYNC=1 waits for the ack in the close that posted (the first form: the root stalls for the stager's merge).

Each switch prints "state_disk3: r3 restart N block= closes= entries= records= wait_us= stop_us= settle_us= fork_us= catchup_us= warm_us=" (closes: between the post and the switch; settle and fork: the stager's, while the old workers rooted), then the stx line, and the first root after it "state_disk3: r3 restart N first_root_us=".

## Failure handling
- The forker marks nothing in r3's words (the validator may be zeroing them); it counts the workers it reaped with a nonzero status and keeps the last one's pid and status (D3X_WDN, D3X_WDPID, D3X_WDST). The validator finds a dead worker itself (r3_wdead: its gone word, or kill(pid, 0)), and its error line shows the stager's state, those counts and each worker's words: "r3 failed, error 8 stager running err 0 dead 1 pid P signal 11 w0 pid P gone 0 alive 0 ...". A switch that fails on its own says so: error 120 (a catch-up op of no op's size), 121 (r3_rings_reset refused), 122 (no ack, TL_D3_R3_XSYNC=1).
- Workers die with the stager (PR_SET_PDEATHSIG), the stager with the validator.
- TL_D3X_RO=0 leaves the store's maps writable in the workers.

## Box runs (cold, MEM_CAP=24G)
- b569b60e and 88f6cb8a: one restart (its root 5.7-5.8 s), then error 8 about 34 blocks later: the stager's in-line merge ran beside a merge it had forked after a finalization, both taking the same free pages, so the new workers read pages that were not the store's (fixed by d3x_r3_settle).
- a61c00de, 600 s: survived, 23 restarts, worker RSS 0.79-2.43 GB, where main is OOM-killed at about 110 s; hot load unchanged. Each restart stalled the root 5.4-26.6 s (growing over the run), about 35% of wall time: the reason for the two-step switch.

## Tests
- state_disk3 "stager restart" (xrest_runs): TL_D3_R3_XU=64 and TL_D3X_SLOW=2 at 1 and 2 workers, with merges forked after every block (TL_D3_MERGE_K=1), with TL_D3_R3_XSYNC=1, and pipelined: every G, E, R and C line equal to full mode, at least one restart and one record caught up, unreaped=0. Canaries TL_D3S_XCAN=1 (the catch-up streams nothing) and 2 (it starts one entry late) caught in two of three seeds or more; 3 (r3's own region read-only in the workers) names their signal. Long-lived workers: 4x the steps at a restart every ~40 closes.
- r3_dst (store/drivers/r3_fork.tl modes 8, 9): after a stop and r3_rings_reset a second process forks the workers and they root both blocks again to the first run's root; canary 9 makes r3's own map read-only in them, so they die, and the parent must fail without hanging.
- bugrev d3x_r3_merge_inflight, d3x_r3_zombie.
