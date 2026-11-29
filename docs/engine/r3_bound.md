# Bounding r3's memory under the stager (design, W2, 2026-11-29)

## Problem
Under the stager (TL_D3_STX=1) r3 never restarts (state_disk3_r3.tl d3s_post skips the TL_D3_R3_EPOCH restart when d3x_on), and nothing evicts resident tries. On a cold load each worker's pool grows linearly (box: 1.2 -> 4.5 GB per worker in 100 s) until MEM_CAP kills the node.

## Choice: the stager forks r3's workers (B)
- Eviction alone is unsound: workers read the pages through the reader epoch pinned at their fork (store/v3_r3p.tl), so a subtrie dropped to a stub would be revealed again at fork-time content.
- A restart at the validator's reader view (A) needs prefix summaries and leaves at a view (r3p_sum, r3p_leaves, r3p_depth, r3p_cnt). state_disk2_rd.tl's sd2r_* reads keys only, and a reader's view must keep advancing so the node can free older views. A long pin there is against its model.
- The stager owns v2: its pages and summaries are the store's. Forking the workers from it at a point P where its pages hold every entry up to P gives exactly what d3s_go/d3s_regp give without the stager: workers over the pages on a reader epoch reserved before their fork. That is the open-time mechanism, reused.

## Restart sequence
1. Trigger (validator, d3s_post, d3x_on): max over workers of r3_wstat(w, live units) * 128 > TL_D3_R3_MIB MiB (default 1536; 0 = never). Optional: also every TL_D3_R3_EPOCH finalizations, as without the stager.
2. Validator: settle deferred roots (d3p_settle), r3_stop (STOP in every ring; the workers exit), reset the rings' heads and tails (r3_rings_reset, producer only), then post a restart request in the stager's control page: D3X_R3REQ = n, D3X_R3ARG = R | inline << 8 | flush << 16.
3. Stager, between entries: reap the old workers, release their reader slots, reserve R new slots in its own v2 (d3s_pins on its side), fork R workers with r3_fork_workers(r, inline, flush) (new in r3.tl: forks over the existing shared mapping; callable by a non-producer, so the stager never holds the producer token), then publish D3X_R3P = the last entry index whose writes are in its pages (P) and D3X_R3ACK = n.
4. Validator waits for the ack, then streams the catch-up as the only producer: every ring entry after P, in order, up to its committed head (OPDEL -> r3_delacct, OPPUT -> r3_acct, OPSLOT -> r3_slot with its hk and hs; an xe entry's ws range -> r3_wsr or slot records). Then the kept chain and the unfinalized path stream through d3s_sync as after any restart.
5. The next close roots as usual. Finalization still checks r3's root against each slot's sealed root (exit 73), so a wrong catch-up stops the node.

## Ring retention (stager side)
The entries after P must still be in the byte ring at step 4. P can lag "taken" by the delta layers not yet merged. The stager publishes D3X_MLO = the oldest entry not merged into its pages, and d3x_room treats min(taken, MLO) as the ring's low bound. If an entry was overwritten anyway, the stager first merges every layer before forking (P = taken; slower, but correct).

## Failure handling
- Worker death: the workers are the stager's children, so the stager reaps them and sets r3's err word. The validator sees R3_E_DEAD through r3_root as today. r3_kill_all keeps killing by pid from the validator.
- Stager death during a restart: exit 76 as today.
- The restart is skipped, and the trigger re-armed after N blocks, if the stager has an entry it cannot finalize yet.

## Tests
- state_disk3: a stager case with TL_D3_R3_MIB=1 (a restart every few blocks): roots equal full mode.
- bugrev canaries: the catch-up drops one entry; P off by one. Each must fail.
- r3_dst: a mode that stops and re-forks workers from a second process (r3_fork_workers) over the same mapping, roots equal the model.
- Box (W1): the cold-heavy load under MEM_CAP=24G for 10+ minutes, RSS per worker bounded, and tx/s against main.

## Interface for state_disk3_stx.tl (W1's file)
Control words D3X_R3REQ, D3X_R3ARG, D3X_R3P, D3X_R3ACK, D3X_MLO. A step in the stager's loop between entries: if D3X_R3REQ > D3X_R3ACK, run step 3. d3x_room's low bound becomes min(taken, MLO). An accessor for entry i's ops for the validator's catch-up (d3x_get_at already reads them).
My files: r3.tl (r3_fork_workers, r3_rings_reset), state_disk3_r3.tl (trigger, validator side, catch-up), v3_r3p.tl (stager-side pins).
