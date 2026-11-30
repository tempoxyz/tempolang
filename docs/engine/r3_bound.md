# Bounding r3's memory under the stager (W2, 2026-11-29)

## Problem
Under the stager (TL_D3_STX=1) r3 never restarted (state_disk3_r3.tl d3s_post skipped the TL_D3_R3_EPOCH restart when d3x_on), and nothing evicts resident tries. On a cold load each worker's pool grew linearly (box: 1.2 -> 4.5 GB per worker in 100 s) until MEM_CAP killed the node.

## Choice: the stager forks r3's workers
- Eviction alone is unsound: workers read the pages through the reader epoch pinned at their fork (store/v3_r3p.tl), so a subtrie dropped to a stub would be revealed again at fork-time content.
- A restart at the validator's reader view needs prefix summaries and leaves at a view (r3p_sum, r3p_leaves, r3p_depth, r3p_cnt). state_disk2_rd.tl's sd2r_* reads keys only, and a reader's view must keep advancing so the node can free older views.
- The stager owns v2: its pages and summaries are the store's. Forking the workers from it at an entry P where its pages hold every entry before P gives what d3s_go/d3s_regp give without the stager: workers over the pages on reader epochs reserved before their fork.

## Restart sequence (as built)
1. Trigger (validator, d3s_post, d3x_on): some worker's pool footprint (r3_wstat(w, 23), store/r3.tl r3_foot: its bump high-water mark rounded up to the 32 MiB prefault step, free lists included) times 128 bytes past TL_D3_R3_MIB MiB (default d3s_mib_def: a quarter of the memory the process has, lib/layout.tl ly_mib, shared by the workers, at least 384, so 1536 at 24 GiB and 4 workers; 0 never; TL_D3_R3_XU sets the budget in units, for tests), and no published entry the stager has not taken is an xe block (d3s_xe_free). xe's seam (node/state_disk3_xe.tl, D3_XE=1) has its own trigger between blocks, d3_xe_idle's d3e_xrs: past the same budget, at least one close since the last restart, and r3 standing on the committed head or a pending block (d3e_r3pos) with no other range streamed (d3e_r3x: a block streamed but not yet registered or undone), no block streamed in part, and every close rooted; otherwise it waits for the next idle and counts it (d3s_n_xdefer, the restart line's last number and the stx line's xdefer=).
2. Validator (d3s_xrestart): deferred roots settled, r3_stop (STOP in every ring; another process's workers are waited for on their gone word, at most about 10 s, then killed), r3_rings_reset (shared words and rings zeroed, this process the producer again, r3 now remote), its own open-time reader slots handed to the stager in r3's control words (R3_C_SLOT), then d3x_r3_request: D3X_R3ARG = workers, D3X_R3FL = flush ops, D3X_R3REQ = n, and a wait for D3X_R3ACK = n.
3. Stager (d3x_r3_fork, a step of its loop between entries, at q = entries taken): the old workers reaped, every reader slot named in r3's control words or its own released, every layer merged into the pages (v2m_merge), one new slot per worker (v2e_reserve_gen), the workers forked (r3_fork_workers: each first makes the store's shared writable maps read-only in itself, d3x_ro_fill, except r3's region and v2's reader pins), then D3X_R3P = q and the ack.
   With TL_D3X_SETTLE=stream (default merge) no layer is merged: the workers fork over the pages at the stager's generation (D3X_R3G), and the stager takes no entry until the validator holds that store (D3X_R3HELD; docs/engine/disk3.md section 11).
4. Validator: (stream: its view moved to the stager's store and held, the finalized layers above the pages streamed, v3p_catchup) the published entries [P, put) streamed as r3 records (d3s_xcatch: OPDEL r3_delacct, OPPUT r3_acct, OPSLOT r3_slot; an xe block's ring range from xe's ring, d3e_xcatch, its destroys not noted again), then xe's pending blocks from the head up to d3e_r3pos, oldest first (d3e_xpath), then its kept path from the start (d3s_np = 0) at the next sync, as after any restart. The line "state_disk3: r3 restart N close entries waited" says each.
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

## Paced restarts (2026-11-30)

### What a restart costs a chain
GCP multi-region bench (10 validators in 5 regions, public-mix, 100 GiB bloat, 50k offered, main 36163df4): every
validator restarted r3 once per 90 s phase, all 10 within about 20 s of each other (heights 273-307; the load runs
from about block 190 to 320), since they execute the same blocks and their pools grow alike (live max a worker 807
MiB at block 192, 1,244-1,362 at 256, about 10 MiB a block under load; the budget then 1536 MiB live). Each
restart held the validator's thread for 7.2-10.0 s inside the close that crossed the budget (root_us 9.8 s on a
proposer's P line; a verifier stops voting as long), and more than f = 3 validators were inside one at once, so
after block 284's finalization no block finalized for 28 s (views 285-290 nullified, or proposed on 284 again) in
baseline-1: the block-time p99 of 9-19 s. At least 94% of each came before its "r3 restart" line (the P line that
followed came 0.0-0.7 s after it): the workers' stop and the stager's answer (its settle: the merge in flight
waited for, then every layer merged, at 100 GiB), not the new workers' first root.

### The change
- **Settle per restart** (TL_D3X_SETTLE unset): stream when the stager holds at most TL_D3_R3_XLAY finalized
  layers (default 8), merge otherwise (node/state_disk3_r3.tl d3s_xmode; the validator writes D3X_R3MODE, the
  stager reads it in d3x_r3_fork). TL_D3X_SETTLE=stream or =merge forces one. A1's loss with stream came from
  catching up 14-49 layers into fresh pools; at a few layers the catch-up is a few blocks, and no merge runs while
  the validator waits.
- **The restart waits for a quiet store** (d3s_xready; TL_D3_R3_XWAIT=1, the default with a MiB budget): past the
  budget, a close restarts only when the stager has no merge in flight (D3X_MBUSY) and at most TL_D3_R3_XLAY
  layers (D3X_FLAY), or adopted a merge since the budget passed (D3X_NADOPT); at once past TL_D3_R3_XHARD percent
  of the budget (default 125) or after TL_D3_R3_XMAX closes (default 64). The stager publishes the three words at
  the top of its loop and after each entry (d3x_spub). With TL_D3_R3_XU (tests) it restarts at once unless
  TL_D3_R3_XWAIT=1.
- **Jitter** (TL_D3_R3_XJIT, percent, default 20): the MiB budget lowered by up to that share, drawn from the pid
  (d3s_jitter), so validators restart in different merge cycles rather than within the same few blocks.
- **Timings**: the restart line gains "mode M layers L waited W stop_ms A ack_ms B catch_ms C" (the settle, the
  stager's layers, the closes it waited, the workers' stop, the stager's answer, the catch-up), and the stx line
  xwaited= xwaitc= xstream= xms= xmaxms=.

Main's budget is already larger on such a box (e61e47118: a quarter of ly_mib a worker, 2924 MiB of footprint at
187 GiB and 16 workers), which moves the restart past a 90 s phase at 2.6k transactions a block but not at ten
times that (about 100 MiB a block a worker). Eviction (below) is still what removes restarts.

Tests: tests/node/state_disk3/run.sh xrest_runs: the merge runs set TL_D3X_SETTLE=merge; auto runs at 1 and 2
workers; paced runs (TL_D3_R3_XWAIT=1 TL_D3_R3_XLAY=0, a merge every 4 blocks): alike, some restarts waited. Not
measured on a box yet: the next multi-region run's restart lines give each part's ms.

## Eviction (design; not built)
Measured first (75 GiB, 150k offered, 24 GiB cap, server sv_XDO7NYJGD5Pgw): a worker's pool footprint (r3_foot) was 1,280 MiB at 1,218 MiB live and 1,324 MiB private dirty; the rest of its 2.2 GB RSS was pages shared with the stager. r3 stopped growing after the cold phase (4,849 MiB in all from then on) and no restart fired. Growth that needs bounding comes from cold-heavy loads, where restarts stall roots for 40-80 s each, and a restart every few blocks (a 768 MiB budget at 75 GiB) stopped the chain. Eviction would replace restarts there.

Why a stub is not enough today: a stub is revealed from the provider at the view the worker was forked over (store/v3_r3p.tl), so a subtree written since then would come back at its old content. The rule that makes eviction sound:
1. Workers move their reader view forward at closes, as forked readers do (node/state_disk2_rd.tl sd2r_advance over v2e_advance), to the stager's newest adopted merge (block F: every block at or below F is in its pages).
2. Unit of eviction: a storage trie (an owner's root block and everything under it). The root block already holds the close that last touched it (w5). An owner untouched for K closes whose last touch is at or below F is freed whole and dropped from the owner index; the account trie keeps its leaf, whose storage root is unchanged.
3. The next write to that owner loads it as a first touch does, from the view (at F or later), which holds its content as of its last write, since every write after F goes through r3 and would have loaded it again.
4. Freed nodes go back to the free lists, so the footprint stops growing rather than shrinking; the budget then bounds new growth only, and a restart stays the fallback.

Tests it needs: r3_dst with a provider that advances its view at closes and owners evicted at random K (every root against the model's), a canary that evicts an owner last touched above F (must fail), and the 10 GiB cold-heavy load with restarts counted against main's.
