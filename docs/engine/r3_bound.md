# Bounding r3's memory under the stager (W2, 2026-11-29)

## Problem
Under the stager (TL_D3_STX=1) r3 never restarted (state_disk3_r3.tl d3s_post skipped the TL_D3_R3_EPOCH restart when d3x_on), and nothing evicts resident tries. On a cold load each worker's pool grew linearly (box: 1.2 -> 4.5 GB per worker in 100 s) until MEM_CAP killed the node.

## Choice: the stager forks r3's workers
- Eviction alone is unsound: workers read the pages through the reader epoch pinned at their fork (store/v3_r3p.tl), so a subtrie dropped to a stub would be revealed again at fork-time content.
- A restart at the validator's reader view needs prefix summaries and leaves at a view (r3p_sum, r3p_leaves, r3p_depth, r3p_cnt). state_disk2_rd.tl's sd2r_* reads keys only, and a reader's view must keep advancing so the node can free older views.
- The stager owns v2: its pages and summaries are the store's. Forking the workers from it at an entry P where its pages hold every entry before P gives what d3s_go/d3s_regp give without the stager: workers over the pages on reader epochs reserved before their fork.

## Restart sequence (as built)
1. Trigger (validator, d3s_post, d3x_on): some worker's live pool units (r3_wstat(w, 7)) times 128 bytes past TL_D3_R3_MIB MiB (default 1536; 0 never; TL_D3_R3_XU sets the budget in units, for tests), and no published entry the stager has not taken is an xe block (d3s_xe_free). xe's seam (node/state_disk3_xe.tl, D3_XE=1) has its own trigger between blocks, d3_xe_idle's d3e_xrs: past the same budget, at least one close since the last restart, and r3 standing on the committed head or a pending block (d3e_r3pos) with no other range streamed (d3e_r3x: a block streamed but not yet registered or undone), no block streamed in part, and every close rooted; otherwise it waits for the next idle and counts it (d3s_n_xdefer, the restart line's last number and the stx line's xdefer=).
2. Validator (d3s_xrestart): deferred roots settled, r3_stop (STOP in every ring; another process's workers are waited for on their gone word, at most about 10 s, then killed), r3_rings_reset (shared words and rings zeroed, this process the producer again, r3 now remote), its own open-time reader slots handed to the stager in r3's control words (R3_C_SLOT), then d3x_r3_request: D3X_R3ARG = workers, D3X_R3FL = flush ops, D3X_R3REQ = n, and a wait for D3X_R3ACK = n.
3. Stager (d3x_r3_fork, a step of its loop between entries, at q = entries taken): the old workers reaped, every reader slot named in r3's control words or its own released, every layer merged into the pages (v2m_merge), one new slot per worker (v2e_reserve_gen), the workers forked (r3_fork_workers: each first makes the store's shared writable maps read-only in itself, d3x_ro_fill, except r3's region and v2's reader pins), then D3X_R3P = q and the ack.
4. Validator: the published entries [P, put) streamed as r3 records (d3s_xcatch: OPDEL r3_delacct, OPPUT r3_acct, OPSLOT r3_slot; an xe block's ring range from xe's ring, d3e_xcatch, its destroys not noted again), then xe's pending blocks from the head up to d3e_r3pos, oldest first (d3e_xpath), then its kept path from the start (d3s_np = 0) at the next sync, as after any restart. The line "state_disk3: r3 restart N close entries waited" says each.
5. The next close roots as usual; finalization still checks r3's root against each sealed root (exit 73).

The ring keeps [P, put): P is the stager's taken count, and the ring never overwrites an entry not taken.

## Failure handling
- A worker is the stager's child: the stager reaps it each turn (r3_reap_forked); one that died without leaving on a STOP while its pid is still in its control words gets R3_E_DEAD in its error word, which the validator reads (exit 74). Workers of an earlier fork are only reaped (r3_rings_reset zeroed their words after they left).
- The validator also checks a remote worker's liveness itself (r3_wdead: its gone word, or kill(pid, 0)).
- Workers die with the stager (PR_SET_PDEATHSIG), the stager with the validator.
- The forker marks nothing in r3's words (the validator may be zeroing them for its next run); it counts the workers it reaped with a nonzero status and keeps the last one's pid and status in the stager's control page (D3X_WDN, D3X_WDPID, D3X_WDST). The validator's error line shows them with the stager's state and each worker's words: "r3 failed, error 8 stager running err 0 dead 1 pid P signal 11 w0 pid P gone 0 alive 0 ...". A restart that fails on its own says so: error 120 (a catch-up op of no op's size), 121 (r3_rings_reset refused), 122 (no ack from the stager), 123 (xe's pending blocks below r3's position not on a path to the head); 120 also covers an xe block's range wider than xe's ring.
- TL_D3X_RO=0 leaves the store's maps writable in the workers (the read-only table is on by default).

## Box run 1 (b569b60e, cold, MEM_CAP=24G)
One restart at block 72 (its root 5.84 s: the catch-up and cold workers; steady 95-115 ms), the new workers starting at 1.0-1.2 GB RSS (the stager's pages, shared) and growing at the old rate; at block ~106 error 8 (a worker gone), exit 74 at ~52 s, cgroup peak 19.5 GB. Main OOM-killed at ~104 s. Hot load unchanged (cold/warm 36,094 / 37,507 vs 35,938 / 37,693). Whether the worker faulted or exited was not recorded then; the error line now says.

## Tests
- state_disk3 "stager restart": TL_D3_R3_XU=64 (a restart about every block) and TL_D3X_SLOW=2 (the stager waits 2 ms before each entry, so entries wait at a restart) at 1 and 2 workers, seeds 1 and 2: every G, E, R and C line equal to full mode, at least one restart and one record caught up. Canaries TL_D3S_XCAN=1 (the catch-up streams nothing) and 2 (it starts one entry late) must be caught in one of three seeds. Much of a catch-up is also in the kept path, which streams anyway, so a canary that drops only slots is not caught.
- state_disk3 xe.sh "r3 restarts": xe's seam at TL_D3_R3_XU=64 and TL_D3X_SLOW=2, the stager's store checked every 8th commit (the driver's sixth argument) so xe blocks wait in its ring at some restarts, at 1 and 4 workers over 4 seeds: every line equal to full mode (fork switches, rejected blocks and drops included), restarts with entries caught up among them. Canaries TL_D3S_XCAN=1 (no catch-up) and TL_D3E_CAN=7 (the pending blocks not streamed) caught.
- r3_dst (store/drivers/r3_fork.tl modes 8, 9): after a stop and r3_rings_reset a second process forks the workers and they root both blocks again to the first run's root, at 1, 4 and 16 workers; canary 9 makes r3's own map read-only in them, so they die, and the parent must fail without hanging.
- Box: the cold-heavy load under MEM_CAP=24G for 10+ minutes, RSS per worker bounded, and tx/s against main.
