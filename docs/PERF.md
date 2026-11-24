# Node performance

The tempolang node's two headline numbers, how to measure them, every
measured result, and the ranked backlog of ideas. Only box-measured wins
land: a change ships when scripts/bench-box/ab.sh shows its 95% interval
above zero on a box, with every run valid (finalized digests agree, replay
roots match).

## Scorecard

| Metric | Best | Measured | Target |
|---|---|---|---|
| Landed tx/s, 4 tl validators, 1.5G gas, ab.sh (~36k offered) | 31,642 ±711 (N=6) | main 10598699, f4-metal-small (EPYC 4484PX, 24 CPUs: validators 0-19, load 20-23), Nov 19 | 50,000 |
| Landed tx/s, 4 tl validators, 1.5G gas, 60k offered (old driver) | 30,108 ±1,457 (N=3) | main 88a7e53e, box fd6d (m4-metal-large), Nov 16; old q/ driver | 50,000 |
| Replay Mgas/s, 16 cores, Moderato 350001-355000 | 6,152 ±346 (N=3); TL_PX_AHEAD 6,396 ±158 | box fd6d, Nov 16 | 16,000 |
| Replay Mgas/s, 16 cores, synth 200x16000 | 9,524 ±64 (N=3); main 709e99f9 6,259 ±5 on m4-metal-large 2f06 (8,206 ±8 on f4-metal-small 293f, Nov 23) | m4-metal-large 4515 (EPYC 9254, 11 workers), Nov 24 | 16,000 |

The Nov 16 numbers came from drivers that lived on the old lead's Hand
(q/bj-*.sh) and are gone; the Moderato snapshot is not in the repository.
New numbers come from scripts/bench-box/ab.sh, whose replay is the
reproducible synth chain (scripts/node-replay/synth.sh), so its Mgas/s is
a new series, not comparable to 6,152.

## Measuring

    sh scripts/bench-box/setup.sh            # once per box: tools, localnet, funded senders
    N=3 bash scripts/bench-box/ab.sh origin/main pr/<n>
    N=3 ENV_B="TL_PX_AHEAD=1" bash scripts/bench-box/ab.sh origin/main origin/main

ab.sh builds both refs (validator and full-state follower, seed/tlc), then
runs N rounds, arms alternating (a b, b a, ...):

- landed: a fresh 4-validator devnet from the same funded genesis (1.5G
  gas, 10,000 senders), validators pinned to all but the last nproc/6 CPUs,
  the open-loop blast (scripts/mixnet/blast.sh, RATE=60000, SECS=60) on
  the rest: half EIP-1559 TIP-20 transfers, half 0x76 transfers on
  expiring nonces (MIX="1 0 0 0 1", VALID=240), as the real-state load
  (docs/REAL_STATE.md) is all expiring nonces. Expiring nonces are signed
  again each run (~4.5 min on a 12-CPU box), on the clock signing ends at.
  Runs before Nov 24 used MIX="1" (EIP-1559 only): a separate series, not
  comparable with later ones; MIX=1 still selects it.
- lone (MODES=lone): the same for one validator fed only by its RPC, as
  docs/REAL_STATE.md's load runs it (setup.sh's one-validator localnet,
  no mempool file and so no speculative child, CPUs 0-7, 50,000 tx/s from
  48 senders). It measures the build path; landed measures the network
  path. In both, Value: finalized transactions in blocks built from
  the blast's first second + WARM (15 s) to its last, per second
  (scripts/mixnet/landed.sh over the validators' logs). Valid when every
  validator's F line for a view names the same digest, no import failed and
  blocks landed. Each line also reports blast's offered= (what the clients
  actually wrote), acc=, wait_ms=, short= and the built blocks' p50 txs,
  build and execution ms: an under-offered run is visible, not hidden.
- replay: the synth chain (BLOCKS=200 TXS=16000, 3.2M transactions, built
  once by arm a) into each arm's follower from the genesis snapshot on 16
  cores, TL_PARX=15. Valid when every block's state root, receipts root,
  bloom and gas match.

It prints each run and stats.awk's summary: each arm's mean ±sd and N, and
b - a paired by round with its 95% interval (Student t) and a verdict (win
only when the interval is above zero). Runs, logs and the summary stay
under ~/bench-box/runs/<id>/.

Rules (from the last two swarms' mistakes):

- A Hand is not a box. Workers-ahead was slower on a Hand and +4% on a box;
  overlap was neutral on a Hand and -24% on a box; #573's 2.3x on a Hand
  was 1.3x against newer main and unconfirmed on a box.
- Offered is not achieved: report offered= and short=, and claim capacity
  only from runs whose clients wrote the load. Count landed from the logs,
  never the RPC (evicted blocks answer null; #644 fixed shed calls reported
  as accepted).
- Same box, interleaved arms, fresh chain each run, N>=3, 95% intervals;
  never pool harness versions or boxes. A gain inside the interval is not a
  gain.
- Model and microbenchmark wins (MP2 2.5x, sub-blocks 1.96x) became <=1x end
  to end: measure end to end before building further.
- Build every binary before measuring; install tools once (age is required:
  the validators decrypt their keys with it).

## Measured results

| Idea | PR / branch | Result (mean ±sd, N) | Box | Verdict |
|---|---|---|---|---|
| Warm parallel builds (TL_WARM_BUILD, persistent TL_PAR workers) | #560 | 31,144 ±702 vs 25,818 ±206 tx/s (+20.6%, N=3); build p50 310 -> 188 ms | 20e5 | landed, default on |
| Root process pinning (TL_RC) | #562 | 5,977 ±125 vs 5,417 ±94 Mgas/s (+10.1%, N=3) | 20e5 | landed, default on |
| Pipelined split roots | #547, #554 | +30% at 16 cores (6,375 vs 4,912) on a Hand; 5,672 vs 5,636 on a box | ba0e | #554 landed, no box gain |
| Workers ahead (TL_PX_AHEAD) | #566 | 6,396 ±158 vs 6,152 ±346 Mgas/s (+4%, N=3); reruns halved, committer 89% -> 79% busy | fd6d | merged off: inside noise |
| Overlapped build (TL_OVERLAP) | #567 | 22,979 ±3,513 (N=2) vs 30,108 ±1,457 tx/s (-23.7%); 1.83 -> 1.47 blocks/s | fd6d | merged off: loss |
| Overlap, traced (TL_OVERLAP=1, TL_TRACE=1) | flag on main c1a18e09, N=1, RATE=60000 | 25,207 vs 30,320 tx/s (-17%); peers' verify 181 -> 7 ms (the rebuilt block hits) but proposal -> verify start 47 -> 254 ms; overlap chain p50: child fork -> stream sent 49, stream sent -> a peer's rebuild start 131, rebuild 356 (vs a verify's 181 and the leader's execution ~120), stream -> proposal 175, rebuild end -> verify start 25; interval 542 -> 566-634 | perf2's f4-metal-small 5d9a, Nov 20 | loss: the peers' rebuild runs serially on their main loop and is 2x a verify, so it ends after the proposal arrives |
| Overlap with the warm workers woken before the rebuild (vpx_wm_tick in vg_st_try) | branch perf/st-wm 1cde4136 vs main 49b8fae2, both TL_OVERLAP=1, traced, N=1 | 25,530 vs 24,933 tx/s (+2.4%); rebuild 313 vs 316 ms | 5d9a, Nov 20 | noise, dropped: the workers aren't what's slow; suspect in-block sender recovery of transactions the RPC hold dropped from peers' pools (recovery is 11.6% of validator CPU at 60k, 77% inside block execution workers) |
| Overlap rebuild profile (perf record, a peer's vg_st_try) | main 262923e8, TL_OVERLAP=1, RATE=60000 | vg_st_try 13.4% of validator CPU, all on the main thread: pr_spec_classify 53% (sender recovery 31% in a synchronous srq_flush, decode 16%), pr_build 32% (execution already on the workers), pr_seal 8% | e2f2, Nov 20 | the streamed transactions were classified on the main thread |
| Stream's transactions added and posted to the recovery workers on arrival (vg_st_pre) | branch perf/st-early 331ddb1f vs main 6a7c410e, both TL_OVERLAP=1, traced, N=1 | 27,674 vs 25,271 tx/s (+9.5%); rebuild 366 -> 263 ms, proposal -> verify start 250 -> 139, interval 641 -> 551 | e2f2, Nov 20 | helps overlap, but overlap still under main without it (~31k): the rebuild must end ~120 ms after its start; kept on the branch until overlap wins |
| 6 recovery workers (RECW=6 vs VG_RECW=2), default path | flag on main b0190eeb, N=2, RATE=60000 | 31,749 ±969 vs 30,278 ±428 (b-a -4.63%, CI [-6,332, 3,389]) | perf2's f4-metal-small c28c, Nov 20 | noise: keep 2 |
| 6 recovery workers with overlap + early recovery | perf/st-early, both TL_OVERLAP=1, traced, N=1 | 28,429 vs 29,126 (+2.5%); rebuild 267 -> 221 ms, proposal -> verify start 164 -> 80 | c28c, Nov 20 | overlap still under main without it (~31-32k) |
| Default-path validator profile (perf record, 20 s at 60k, 196k samples) | main b0190eeb | by role: execution workers 54.8%, the speculative build child's own thread 6.3%, admission child (spv) 13.5%, recovery workers 2.1%, main thread 23.7% (~15% of one core per validator). Main thread: verify 35.7% (execution's committer 24.5%), block decode 11.5%, mempool hints 9.5% + mp_seen 6.1% (both re-encode and keccak every transaction, one at a time), roots 8.5%, keccak 6.6%, classification 1.3%. Sender recovery: 8.9% of all validator CPU in the execution workers during verify, 2.6% in admission, ~0 on the main thread | c28c, Nov 20 | the critical path is execution on the workers (build and peers' verify), not the main thread or crypto speed |
| Transport split (TL_TRACE, stamps on branch perf/tr-recv) | main c1a18e09-era, RATE=60000, N=1 x 2 arms | leader send ~19 ms (3.5-3.7 MB block sealed per peer, serially), wire ~2.5 ms, peer before verify ~42 ms = decode and store ~10 + handing the workers the block (vpx_hand) ~30 | c28c, Nov 20 | the 'transport' is peer-side work |
| One decode in vpx_hand (it decoded the block twice) | e6507ba5 vs main 55c9f13f, traced, N=3 | proposal -> verify start 48-49 -> 42-43 ms in all 3 pairs; landed 30,249 ±635 vs 30,738 ±617 (+1.62%, CI [-2,593, 3,572]) | c28c, Nov 20 | landed on main as a stage win that only removes work; landed tx/s noise |
| Leader-shipped block access list for verify (EIP-7928 style sidecar) | measured on replay, TL_PAR=15, synth 200x16000 | reruns + late records ~1.9-2.8% of transactions; verify is first execution + the committer's record replay | perf2, c28c, Nov 20 | rejected: bounded at ~2% |
| Always gossip (TL_GOSSIP_DEEP=0 vs 16,384) | flag on main 49b8fae2, N=2, RATE=60000 | 31,275 ±20 vs 30,524 ±327 (-2.40%, CI [-3,864, 2,362]); gossip in 330k -> 1.69M, new 76k -> 245k, hold drops 251k -> 1.38M | 5d9a, Nov 20 | noise: the hold drops the extra copies |
| Deeper gossip threshold (TL_GOSSIP_DEEP=65536) | same | 30,839 ±221 vs 30,022 ±663 (-2.65%, CI [-4,788, 3,153]); hold drops 272k -> 1.29M | 5d9a, Nov 20 | noise. Peers' pools hold 25-32% of the chain's transactions at 45-60k (58-61% at 20k), so most senders are recovered inside verify, but that is ~25-40 ms of a 198 ms verify (est.): not the lever |
| Sub-blocks (TL_SUBBLK) | #559, #563, #568 | Hand, 15k offered: 10,040 vs 11,738 tx/s; build-bench serial round 1.18x | Hand | merged off: loss |
| Multi-proposer MP2/MP3 | #565 | Hand: 0.8-0.94x main landed (modeled 2.5x) | Hand | closed |
| Nonce strike / cold selection cap | #573 | Hand 6,263 vs 4,772 (~1.3x); 7-validator box-class A/B Nov 18: -1,410 tx/s (CI -1,589..-1,231) at 90k requested, under-offered (~28k written) | Hand, 9a71d422 | merged Nov 16; needs a clean box A/B |
| get_hex bound | #574 | not measured (safety fix) | - | merged Nov 16 |
| Parallel commit v1 (TL_PCOMMIT) | lane/par-commit | seal 234 / 268 / 396 ms at 1 / 2 / 4 committers | Hand | dropped |
| Parallel commit v2 | lane/par-commit2 | 32,768-transfer commit 100-125 vs 145-165 ms (~1.4x vs a 1.5x bar); replay not run | Hand | rejected: build-side union commit only, under the bar, and +1,130 hand-written lines (handler_par_tail.tl +588, import.tl +541) against the scorecard's goal; the committer-side lever is #6 |
| State accessors | #643 | -1.05% (CI 0.07..2.03%); rewrite 5,710 vs 5,772 Mgas/s (N=3) | 9a71d422 | closed |
| 6 vs 22 replay workers | 9a71d422 | +5.39% (CI +0.91..+9.86%, N=3) | 9a71d422 box | opt-in |
| No write-back of accounts the node holds | #706 | Hand (4 CPUs, synth 40x16000, TL_PARX=4): checked record reads 4.08M / 4.14M -> 2.19M / 2.21M (the committer's no-op writes of four system accounts after each record replay noted them as its own). Box, 16 cores, synth 200x16000, N=3: 6,709 ±24 -> 6,936 ±12 Mgas/s (+3.4%, CI [199, 255]); 200/200 roots | 1d7b | merged Nov 19 |
| Smaller owner table (PX_ON 2M -> 512K entries, 16 -> 4 MB) | this change | windows fill 105k entries (max 128k) of 2M. Box: 6,902 ±45 -> 6,985 ±56 Mgas/s (+1.2%, CI [24, 143]); with TL_PARX_WAIT=1 7,246 ±38 -> 7,378 ±14 (+1.8%, CI [15, 249]); N=3, 200/200 roots | 1d7b | landed |
| TL_PARX_WAIT variants | - | WAIT0 2,911.6 beats WAIT1 2,654, yield64 -7.8% (4 CPUs) | Hand | rejected |
| TL_PARX_WAIT=1 by default with 8+ CPUs and every worker placed | this change | box, 16 cores, synth 200x16000: env TL_PARX_WAIT=1 6,887 ±29 -> 7,342 ±14 Mgas/s (+6.6%, CI [416, 494]); the default itself 6,822 ±13 -> 7,321 ±36 (+7.3%, CI [427, 572]); N=3, 200/200 roots. Stays off under 8 CPUs, where the row above lost | 1d7b, fc36 | landed |
| TL_PX_PERSIST=1 (persistent workers) at 16 cores | - | box, synth 200x16000, N=3: 6,899 ±29 -> 6,709 ±67 Mgas/s (-2.7%, CI [-284, -94]); with TL_PARX_WAIT=1 7,258 ±14, under WAIT alone (7,342 ±14) | 1d7b | rejected |
| TL_PX_AHEAD=1 at 16 cores, synth | #566 | box, synth 200x16000, N=3: 6,867 ±33 -> 6,805 ±10 (-0.9%, CI [-140, 16]); TL_PX_AHEAD=2 on top of PERSIST+WAIT 7,282 ±43 -> 6,988 ±144 (-4.0%) | 1d7b | stays off |
| Prefetch the owner-table line in the record look-ahead (exec_par_pf) | perf2/otpf | Hand: px_oother 2.0% -> 0.5%, px_oput 2.7% -> 1.5% of committer samples. Box, 16 cores, synth 200x16000, N=3: 7,315 ±34 -> 7,197 ±38 Mgas/s (-1.6%, CI [-218, -17]); 200/200 roots. The look-ahead's extra key hashing costs more than the misses it hides once the table is 4 MB (#737) | 5d9a | rejected |
| Guess the expiring ring pointer in TL_PARX workers (as TL_PAR_XPTR does for TL_PAR) | this change | 74% of refused records on synth read the Nonce precompile's ring pointer (slot 3) without the other workers' increments; invalidated records 31.0k -> 7.5k (Hand, synth 40x16000, TL_PARX=4). Box, 16 cores, synth 200x16000, N=3: 7,365 ±52 -> 8,005 ±36 Mgas/s (+8.7%, CI [576, 704]); 200/200 roots every run | e2f2 | landed |
| Filter delta-window lookups with a 64-bit key mask (px_fd_find) | this change | 65% of px_fd_find calls miss after scanning ~10 entries; a bit per deferred key lets a clear bit return at once. Box, 16 cores, synth 200x16000, N=3: 7,886 ±32 -> 7,970 ±19 Mgas/s (+1.07%, CI [6, 162]); 200/200 roots | c28c | landed |
| Memo of the last storage owner entry in exec_par_onote | - | consecutive records alternate workers, so the owner changes and the memo rarely hits: committer px_oput 3.7% -> 3.7% (Hand) | Hand | rejected |
| Replay flags at 12 CPUs (m4-metal-small, EPYC 4245P 6-core, TL_PARX=11, 4 workers placed) | - | synth 200x16000, N=3, 200/200 roots each: TL_PARX_SMT=1 -0.15% (noise), TL_PARX_D=2 -0.03% (noise), TL_PARX_D=0 -12.9% (loss, CI [-918, -875]), TL_PARX_OWN=0 +0.13% (noise) | 1406 | stay as they are |
| Bigger TL_PARX windows (TL_PARX_TXS, default 16,384 per worker) | - | 4 workers (box 1406, N=3, roots 200/200): 131,072 +1.22% (CI [53, 117]); 262,144 +2.89% and +2.70% (CI [172, 229], [142, 232]); 524,288 +0.42% (noise). 2 workers (Hand, synth 40x16000, 2 runs): 32,768 (the default) 12.3-12.9 s, 65,536 12.6-13.0 s, 131,072 12.8-13.2 s (parx_inv 3.9k -> 10.6k). The best window grows faster than the worker count since the ring pointer guess cut refusals | 1406, Hand | rejected: the default is best at 7 workers (next row) |
| TL_PARX window at 7 workers (16 cores, default 114,688) | - | box 293f (EPYC 4484PX), synth 200x16000, N=3, 200/200 roots: 57,344 -2.44% (loss); 81,920 +1.29% (noise); 229,376 -7.79%; 458,752 -15.8%; 786,432 -19.5% (all losses). 16,384 per worker stays; the 4-worker optimum (262,144) does not carry to 7 | 293f | default kept |
| Drop the record look-ahead prefetch (imp_px_pf / exec_par_pf / state_hint_pf) | this change | box 293f, 16 cores, synth 200x16000, N=3, 200/200 roots: call disabled 8,040 ±48 -> 8,206 ±8 Mgas/s (+2.07%, CI [68, 265], win); the deletion itself 8,044 ±43 -> 8,124 ±29 (+0.99%, CI [-49, 208], noise); TL_PX_HINT=0 (no hints at all) -4.85%. Hints stay; the prefetch went: exec_par_pf was the committer's top self function (4.9%) and its misses are now rare. -79 lines, hand_written_lines 56696 -> 56643 (rebased) | 293f | landed |
| Sender-account reads join their sender (node/import.tl imp_px_sched: no ring key once the workers guess its pointer; a 2D-nonce transaction keys its sender's nonce as a read) | this change | every refused record (190,486, 5.9%) was a sender-account read of a 2D-nonce (52%) or expiring-nonce (43%) transaction placed away from its sender; their reruns were 22% of the committer's CPU (perf: hd_aa under exec_tx). Refused 190,486 -> 2,992, committer-run 211,642 -> 3,977. Box, 16 cores, synth 200x16000, N=3 interleaved: 6,259 ±5 -> 7,739 ±14 Mgas/s (+23.6%, CI [1,440, 1,519]); median 6,260 [6,253-6,264] -> 7,746 [7,723-7,747]; 200/200 roots every run. One run each: ring ungrouped alone 6,797 (108k refused), 2D nonces as exact sender keys alone 6,991 (82k), both exact 7,824 (0; not taken: a faucet's 2D mints would join one capped group); -28 hand-written lines | m4-metal-large 2f06 (EPYC 9254, 24 cores), Nov 24 | landed |
| One walk of a record's reads and one of its writes (node/handler_par_tail.tl exec_par_commit1: the read loop stops at the first write, whose offset the write loop starts from; exec/tempo.tl px_klen tests the common kinds first) | this change | each record was walked whole twice, its writes by the read loop and its reads by the write loop (px_rnext, px_oplen, px_klen 5.4% of the committer); a record's reads all come before its writes (a read after a write makes it unreplayable: exec/tempo.tl px_rhead, px_r_slot). Box, 16 cores, synth 200x16000, N=3 interleaved (4 arms): 7,571 ±25 -> 8,010 ±23 Mgas/s (+5.80%, CI [321, 558]); median 7,572 [7,545-7,594] -> 8,012 [7,985-8,031]; 200/200 roots every run | m4-metal-large 4515 (EPYC 9254), Nov 24 | landed |
| Remove TL_PX_AHEAD (exec/par_ahead.tl pax_ahf, pax_ah*; node/import.tl imp_ah_*, the committer's TL_PX_AHEAD=2 nap) | this change | off by default and noise or a loss in every box row above (#566; synth -0.9%, -4.0% with PERSIST+WAIT); after the sender-account grouping one run each on box 2f06: TL_PX_AHEAD=1 7,640 against 7,597 (refused records 2,992 -> 872, nothing left to win). -217 lines (import.tl 112, par_ahead.tl 89, its par/run.sh cases) and 3 @trusted forwarders. Box, 16 cores, synth 200x16000, N=3 interleaved (4 arms): 8,016 ±30 -> 8,047 ±16 Mgas/s (+0.38%, CI [-5, 67], noise); 200/200 roots | m4-metal-large 4515, Nov 24 | landed (no regression) |
| No proof history in a replay (node/state_full.tl bk_state_commit skips sfh_file_journal while drivers/node_follow.tl's Q line runs with no H or J line: node/iface.tl if_nohist) | this change | each commit filed its block's journal into the history ring that only node/rpc_proof_full.tl reads (eth_getProof at older blocks): sfh_file_journal 5.8% of the committer. An H or J line, or L (live), files again; a proof at a block filed before is unavailable, as one past the ring is. Box, 16 cores, synth 200x16000, N=3 interleaved (4 arms): 7,583 ±14 -> 8,124 ±15 Mgas/s (+7.14%, CI [525, 557]); median 7,591 [7,567-7,591] -> 8,126 [8,109-8,138]; with the record-walk change too 8,509 ±17 (+12.2%); on top of the record walk and TL_PX_AHEAD's removal 8,047 ±16 -> 8,481 ±57 (+5.4%, CI [310, 560]); 200/200 roots every run | m4-metal-large 4515 (EPYC 9254), Nov 24 | landed |
| Transactions roots from idle workers (exec/par_ahead.tl pax_tri in pax_follow's naps; node/import.tl imp_pa_txok in imp_body) | this change | imp_list_root was 14% of the committer (re-encoding every transaction and its trie); without it at all (unsafe, ceiling) 8,821 against 7,774. Computed in phase 1 on the workers it lost (6,362 against 7,657: the slice barrier waited on it); in the workers' idle log wait 61 of 200 blocks get a worker's root. Box 4515, 16 cores, synth 200x16000, N=3 interleaved (4 arms): on 368f764d 7,571 ±25 -> 7,772 ±14 Mgas/s (+2.66%, CI [108, 295]); on top of the record walk, TL_PX_AHEAD's removal and no replay history 8,481 ±57 -> 8,595 ±9 (+1.3%, CI [-7, 234], noise); 200/200 roots every run | m4-metal-large 4515 (EPYC 9254), Nov 24 | landed |
| A transactions-roots helper on the roots verifier's CPUs (exec/par_ahead.tl pax_helper: forked beside the workers when the verifier is placed, checks every window block's transactions root ahead of the committer's) | this change | after the idle workers' roots imp_list_root was still 14% of the committer (they reach ~30% of the blocks); the verifier's 4 CPUs are idle ~78% of a replay. Box 4515, 16 cores, synth 200x16000, N=3 interleaved (3 arms): 8,533 ±55 -> 9,524 ±64 Mgas/s (+11.6%, CI [714, 1,269]); median 8,551 [8,471-8,576] -> 9,554 [9,451-9,568]; main d14bb574 7,940 ±48 in the same rounds (+20.0% for the four commits); 200/200 roots every run | m4-metal-large 4515 (EPYC 9254), Nov 24 | landed |
| Offline builder: pipelined selector + sealer (PIPE=1 SEAL=1) vs serial | main 10598699, scripts/node-build/bench.sh ACCOUNTS=20000 PER=4 FEED=20000 BLOCKS=6 RCW=2 | 14,465 ±657 vs 29,107 ±2,513 tx/s (0.50x, N=3, interleaved); executor's exec 15.5-16.6k vs 42.8-50.2k tx/s; same with RCW=1, 8 blocks, SEAL=0 or 1 (N=2) | Hand (5 CPUs), Nov 19 | regressed since #432's +16%: find why before porting |
| Offline builder: PAR=2 build execution vs serial | same bench | 27,101 ±2,650 vs 29,107 ±2,513 tx/s (N=3) | Hand (5 CPUs), Nov 19 | noise |
| Pipelined builder sender fix (pr_hints needs MP_OK; broken since #560) | #725 | PIPE=1 SEAL=1 14,465 ±657 -> 33,008 ±5,463 tx/s; SEAL=0 34,531 ±649; serial 28,687 ±1,312 (N=3, roots checked) | Hand (5 CPUs), Nov 19 | landed |
| Main vs main, landed (noise floor) | ab.sh, main 10598699 | 31,445 ±1,020 vs 31,838 ±331 (N=3 each; all 6: 31,642 ±711); b-a +1.25%, CI [-1,554, 2,339] | perf2's f4-metal-small, Nov 19 | baseline |
| #573 nonce strike + cold cap, RATE=60000 (offered ~36k) | perf/573-off vs main | 31,554 ±750 without vs 31,332 ±256 with (N=3); b-a -0.70%, CI [-2,531, 2,087] | f4-metal-small, Nov 19 | noise |
| #573, RATE=90000 (offered 36.6-38.8k) | same | 31,174 ±181 without vs 31,753 ±198 with (N=3); b-a +1.86%, CI [382, 777] | f4-metal-small, Nov 19 | small win: keep #573 |
| Streamed selections on (TL_STREAM=0: default 300 ms budget) | flag on main | 30,644 ±727 off vs 31,218 ±440 on (N=3); b-a +1.87%, CI [-2,243, 3,391] | f4-metal-small, Nov 19 | invalid: never streamed. With the speculative next-block child on (the default), node_propose takes the child's block (pr_fx_take) and skips vg_st_send; Hand run with STREAM=0: stream counters 0, spec built/used 62/61 |
| Load split 16 validator / 8 load CPUs, RATE=60000 | main 21da3878 vs itself | 30,886 ±476 tx/s (N=4); offered 34.6-37.5k, same as with 4 load CPUs; wait_ms ~4,000, short 1.3-1.5M | perf2's f4-metal-small fc36, Nov 19 | load CPUs don't cap the offer |
| Rate ladder (landed vs offered), default split | main 21da3878 vs itself, N=1 per arm | 20k: landed 20,060 / 19,885 at offered 19,962 (wait_ms 288-302, short 0, p50 9-12k txs, build 124-137 ms); 30k: 29,702 / 29,900 at 30,000 (wait_ms 830-1,452, short 0, p50 16-17k txs, build 188-194 ms); 45k: 32,842 / 31,932 at 36.1-36.4k (wait_ms ~2,525, short ~0.5M, err 11-12k, p50 20-21k txs, build 220-222 ms) | fc36, Nov 19 | blocks are the limit: see below |
| RPC hold vs blocks (node: lines, arm a run 0) | same runs | 20k: 4-7 holds totalling 2.5-6.5 s per validator, 1.94 blocks/s (271 views in 139 s); 45k: 20-28 holds totalling 46-57 s, 250-305k peers' txs dropped while held, 1.84 blocks/s (366 in 198 s), ~17k txs per block | fc36, Nov 19 | landed = blocks/s x txs per block; RPC hold is backpressure |
| Build budget BUILD_MS=400 vs 300 | flag on main 746c939c, N=2 | 31,349 ±427 vs 30,781 ±1,077 (b-a -1.81%, CI [-6,407, 5,270]); p50 txs 19-20k -> 22-24k, build 220 -> 250-270 ms, but 1.853 -> 1.729 blocks/s | fc36, Nov 19 | noise: keep 300 |
| Build budget BUILD_MS=450 vs 300 | same | 30,867 ±347 vs 30,138 ±176 (b-a -2.36%, CI [-5,430, 3,972]); p50 txs +17-25%, 1.871 -> 1.690 blocks/s | fc36, Nov 19 | noise: the interval stretches with the block, so per-transaction critical-path cost, not the budget, sets landed tx/s |
| f23dbfe7 in memory (pr_retry_fits; TL_RPCW stays 2 without a disk store) | f23dbfe7 vs parent 3567aa37, ab.sh MODES=landed N=4 interleaved | median 26,651 [25,061-26,983] -> 26,591 [26,419-26,772]; mean 26,336 ±879 -> 26,593 ±169, b-a +0.97%, CI [-1,057, 1,571]; offered 31.3-32.8k, 8/8 valid (conflicts 0, fail 0). Replay not run: the full-state follower links neither propose.tl nor val_rpc.tl (scripts/node-follow/build.sh), and trie_db.tl / eng.tl link only with STATE_FILES=disk | m4-metal-small (EPYC 4245P, 12 CPUs: validators 0-7, load 8-11), Nov 22 | no regression (lower than the 31.6k scorecard: 12-CPU box, not f4-metal-small) |
| Unlink dead lane entries while placing arrivals (propose.tl pr_link_to; the expiring-nonce loose lane, docs/BUGS.md) | this change | box landed (blast's EIP-1559 transfers: nothing reaches the loose lane), N=3: 20,362 ±2,044 -> 21,309 ±455 tx/s (b-a +4.65%, CI [-4,839, 6,733]; arm a's first run, the box's first, was 18,004 with 17 empty blocks). Offline builder on the same box (scripts/node-build/bench.sh MIX="0 0 0 0 1" VALID=25 ACCOUNTS=20000 PER=4 FEED=20000 RCW=2 TASKSET=0-7: 80,000 expiring-nonce transfers), N=3 interleaved: 17,886 ±19 -> 27,335 ±76 tx/s (+52.8%), selection 37.7k -> 141.3k tx/s, entries met placing arrivals 544,719,998 -> 79,997 | m4-metal-small 6d02 (EPYC 4244P, 12 CPUs: validators 0-7, load 8-11), Nov 23 | landed: neutral on the box's load; on txgen's tip20 load every transfer is an expiring nonce, and the walk capped the real-state node's blocks (REAL_STATE.md "Build path") |
| Build at once when the pool holds a block (val_glue: no cadence wait while the pool holds what a build fits) | branch wip/build-path a475fff2 | box landed, N=3: 21,544 ±126 -> 21,305 ±148 tx/s (b-a -1.11%, CI [-890, 412]); p50 txs 13.8k -> 13.0k, 90-92 -> 93-96 blocks a run. bloat1gf, lone validator: blocks alternate ~2.5k (built at once) and ~10k (after a wait); one run each, not a claim: 23,576 tx/s with it, 22,422 without (REAL_STATE.md "Build path") | 6d02 / dev-georgios, Nov 23 | not landed: once a build fills its deadline (after the lane fix) the cadence, 550 ms less the last build's time capped at half, rarely waits, so there is little left to remove |
| Fork the processes that read no state without it (val_glue vg_fork_idle, store/mpt_mem.tl mm_fork_idle: MADV_DONTFORK of state.tl's fixed range, its pool, tables and slabs, around the forks of the sender recovery workers, the RPC front workers and the metrics process) | this change | box landed (measured on top of the cadence change above, which did not land), N=3: 26,283 ±124 -> 25,912 ±359 tx/s (b-a -1.41%, CI [-1,432, 688]); the devnet's state is small, so there is nothing to save there. The full-state follower gains only mm_fork_idle, which it never calls (every other function the same size) | m4-metal-small 3200 (EPYC 4245P, 12 CPUs), Nov 23 | landed: neutral on the box; on bloat1gf it keeps the in-memory node under MEM_CAP=24G (REAL_STATE.md "Build path") |
| Speculative builds for a validator fed only by its RPC (vg_spec_want without a mempool file: the forked child builds on the warm TL_PAR workers) | branch wip/build-path-spec d70d021a | bloat1gf, lone validator, one run: 7,723 tx/s against 22,422 without; every transaction replayed from a worker record (par rep 718,815, run 0) but 63 us of execution a transaction against 21 sequentially, so the fitted cap fell to ~4,600 a block | dev-georgios, Nov 23 | rejected as built: the child is forked per block from a 13 GB process and copies what it writes |
| A/B blast with expiring nonces (ab.sh MIX="1 0 0 0 1" VALID=240: half 0x76 transfers on expiring nonces; blast.sh signs them on the clock signing ends at, estimated from one group signed alone) | this change | the first try signed on the clock signing started at: signing all 3.6M took 250 s of the 240 s validity, so the expiring half was refused (err=1,339,405 of 2,674,500 sent). Fixed: err 5,000-8,000 a run. Landed falls to ~13.7k tx/s (from ~21.5k with MIX=1 on the same box class): p50 7.7-8.2k txs a block in ~235 ms of build (~29 us a transfer against ~18) | m4-metal-small 29ea (EPYC 4244P, 12 CPUs), Nov 24 | landed: a new series (earlier rows are MIX=1) |
| Lane fix (ad351868) on the expiring-nonce blast | 3dda87e6 vs ad351868, N=3 | 13,704 ±165 -> 13,840 ±115 tx/s (b-a +0.99%, CI [-221, 492]); offered 19.2-19.7k, wait_ms ~8,300 (the RPCs hold), p50 txs 7.7-8.2k in both arms | 29ea, Nov 24 | noise: on the devnet the mempool process (TL_SPLITVAL) and the speculative child place arrivals off the critical path, so the walk that capped the lone RPC-fed validator does not show; the devnet's limit is the expiring transfer's cost |
| Warm workers for inline builds (vpx_wm_tick before a validator fed only by its RPC builds on its own thread) | branch wip/build-path-wm 41c9f0b3 | bloat1gf, lone validator, one run: every block built on the 2 TL_PAR workers (par blocks/rep/run 103/863,097/0), execution 167 ms for 8,337 transfers (20 us each, against ~22 sequential); OOM-killed at MEM_CAP=24G (the workers copy the state pages they write) | dev-georgios, Nov 24 | rejected: replaying a record costs the committer about what executing the transfer does |
| Lone-validator mode for the box A/B (ab.sh MODES=lone: one RPC-fed validator from setup.sh's one-validator localnet, TL_MEMPOOL=0 so no mempool file and no speculative child, CPUs 0-7, 50,000 tx/s offered from 48 senders, the expiring-nonce blast): the build path as docs/REAL_STATE.md's load runs it; MODES=landed stays the network path's no-regression check | this change | see the next row: the lane fix, noise on landed, is a win here | m4-metal-small 67b4 (EPYC 4245P, 12 CPUs), Nov 24 | landed |
| Lane fix (ad351868) in lone mode | 3dda87e6 vs ad351868, MODES=lone N=3 | 21,324 ±152 -> 31,251 ±898 tx/s (b-a +46.6%, CI [7,577, 12,277]); p50 txs a block 8.1k -> 11.8k, classification 44 -> 22 ms a block, cadence wait 166 -> 122 ms; offered 25.3-26.4k -> 32.8-34.7k, err 0 | 67b4, Nov 24 | win (already on main) |
| Build at once when the pool holds a block (val_glue vg_backlog), lone mode | 0f49ceba vs 3a94b34a (a475fff2 on main), MODES=lone N=3 | 31,061 ±310 -> 31,735 ±275 tx/s (b-a +2.17%, CI [-671, 2,019]); p50 txs 11.6k -> 7.9-10.1k, build 219 -> 168-178 ms, cadence wait 118-120 -> 102 ms: the pool rarely holds a full build when the cadence comes due (arrivals wait in the RPC hold, wait_ms ~4,200), so few blocks start early | 67b4, Nov 24 | not landed: noise |
| 400 ms cadence (TL_BLOCK_MS=400; default VG_BLOCK_MS 550), lone mode | ENV_B on main 0f49ceba, MODES=lone N=3 | 32,148 ±719 -> 35,738 ±235 tx/s (b-a +11.2%, CI [2,366, 4,814]); 131-135 -> 163-170 blocks a run, p50 txs 11.7-12.1k -> 8.4-8.8k, build 209-227 -> 157-162 ms, cadence wait 111-116 -> 59-61 ms; offered 33.7-34.3k -> 38.0-38.4k, err 0 | 67b4, Nov 24 | win in lone mode; making it the default also needs MODES=landed (4 validators: peers' verify and transport) to show no regression |
| 400 ms cadence as the default (VG_BLOCK_MS 550 -> 400), both modes | main 3e6b155d vs f1ae1282, MODES="landed lone" N=3 | lone: 32,637 ±620 -> 36,417 ±81 tx/s (b-a +11.6%, CI [2,269, 5,291]); p50 txs 12.0-12.4k -> 8.4-9.3k, build 213-215 -> 158-165 ms, 131-133 -> 163-169 blocks a run. landed (4 validators): 17,708 ±161 -> 17,379 ±53 (b-a -1.86%, CI [-777, 119]); 95-99 -> 100-105 blocks, p50 txs 10.4-10.6k -> 9.8-10.4k | m4-metal-small c768, Nov 24 | landed: a win in lone mode, no regression on the network path |
| 300 ms cadence (TL_BLOCK_MS=300; default 400), both modes | ENV_B on main 3c591329, MODES="lone landed" N=3 | lone: 31,407 ±253 -> 34,649 ±372 tx/s (b-a +10.3%, CI [1,969, 4,515]); 167-168 -> 245-273 blocks a run, p50 txs 7.5-8.2k -> 5.3-5.4k, build 175-189 -> 113-120 ms. landed: 13,972 ±60 -> 13,516 ±107 (b-a -3.27%, CI [-865, -47]) | m4-metal-small dacd, Nov 24 | not landed: a loss on the network path (each block's peers' verify and votes are paid more often) |
| Speculative builds for a validator fed only by its RPC (val_glue vg_mp_src), both modes | main 3c591329 vs bac76cfb, MODES="lone landed" N=3 | lone: 31,434 ±412 -> 16,561 ±197 tx/s (b-a -47.3%, CI [-16,385, -13,362]): p50 txs 8.0k -> 5.5-5.9k, offered 33.8k -> 19.9k (the RPC holds longer, wait_ms 4.2 -> 7.7 s). landed: 13,861 ±102 -> 14,075 ±76 (+1.54%, CI [92, 336]) | m4-metal-small f299, Nov 24 | rejected: halves the lone validator, as on bloat1gf (7,723 against 22,422) |
| Mempool process at nice 10 (TL_SPV_NICE=10: setpriority in spv_child, inherited by its RPC front and recovery workers) | scratch branch e2a/nice 379622b3 (same binary both arms, ENV_B) | N=4: 16,967 ±274 -> 17,352 ±269 tx/s (b-a +2.27%, CI [-263, 1,033]); pairs +163, +982, +303, +92 | m4-metal-small b717 (EPYC 4245P, 12 CPUs), Nov 24 | not landed: noise. The box profile below shows the validators' 8 CPUs ~40% idle, so priority has little to act on; landing it also needs setpriority (141) in tl0c's typed syscall table |
| Whole-box profile at 60k offered (perf -e cpu-clock -a, 20 s, 499 Hz, 119,657 samples) | main 709e99f9, landed mode | 49% of all samples idle; each validator's main thread ~45% of a core, its two TL_PAR workers ~33% each, its mempool process ~10-20%. A peer's main thread: verify (vt_node_verify -> vt_at) 35%, finalization 33% of which 20.7% executing the finalized block again for its receipts (vt_fin_ovl -> vt_apply), the speculative fork 6%, node_block's hand to the workers 3.6%, preclassification 3.3%. The re-execution is the leader's own blocks: pr_fx_take loads the child's write set, so no receipts were kept (vt_rx) and vt_fin_ovl executes the block once more on the committed state, sequentially, on the consensus thread | b717, Nov 24 | the critical path is serial latency, not CPU: the views wait on one thread per validator |
| The speculative child ships its block's receipts (pr_fx_child writes vt_rx_load's receipts after the write set, voter.tl vt_rx_put; pr_fx_take keeps them, vt_rx_take -> vt_rx_save), so finalization commits the leader's own block from its overlay without executing it again | this change | N=4 on current main: 17,259 ±297 -> 18,394 ±303 tx/s (b-a +6.57%, CI [347, 1,923], win); medians 17,347 [16,831-17,510] -> 18,452 [18,025-18,645]; p50 txs a block 9.7-9.9k -> 10.4-10.7k, offered 22.7-23.3k -> 23.9-24.1k; 8/8 valid (conflicts 0, fail 0). An earlier pair on main 0bb9f5dd (box 3bb1, EPYC 4244P), split by a harness restart: b above a in every round (b 14,134-14,399, a 12,933-13,957) | m4-metal-small 603f (EPYC 4245P, 12 CPUs: validators 0-7, load 8-11), Nov 24 | landed. Lone mode is unaffected (TL_MEMPOOL=0: no speculative child) |

Where the time goes (Nov 15-16 profiles; builder stages and the landed interval Nov 19):

- Landed, per view at 60k offered (TL_TRACE=1, scripts in the Nov 19 rows
  above, f4-metal-small, main c1a18e09, 2 runs): interval ~550 ms =
  leader's build ~258 (b -> p) + transport ~50 (p -> a peer's verify
  start) + peers' verify ~198 (re-executing ~20k transactions: slower than
  the leader's ~136 ms execution) + vote 1 + notarization ~20 + the next
  leader's start 0. Above 30k the leader never waits on the 550 ms cadence
  (pace_ms 0), and a bigger build budget stretches build and verify alike,
  so landed tx/s is ~1 / (build + verify cost per transaction): the two run
  one after the other on the critical path.

- Build, per transaction (offline builder bench, serial, Hand, main
  10598699): ~34-38 us, of which execution 20-23 us (~60%), selection
  3.1-3.7, root 2.5-3.1, finalization 2.3, seal 1.8-2.1, other ~2,
  admission 1.1. Selection ahead (mojempo) can hide at most ~10% of a
  build; execution is the lever.

- Landed: execution limits, not the mempool or consensus. Per ~546 ms
  interval: build p50 ~190-217 ms, the next leader's re-execution of the
  parent ~55%, voting ~7%. The interval is serial (deliver, re-execute,
  build). VG_BUILD_MS=300 caps a block at ~14-16k transfers (~13-17 us/tx).
  RPC admission was 25-30% of the validator thread at 45-60k.
- Replay at 16 cores: the single committer is the wall (83-89% busy;
  reruns 34-42% of its CPU, read checks 15-25%, per-window forks 7-13%).
  Root work: page faults 30%, keccak 28%, node encoding 21%. Scaling is flat
  past 4 cores (Moderato: 1,033 / 1,618 / 1,819 / 1,900 / 1,912 Mgas/s at
  1 / 2 / 4 / 8 / 16 cores, 1,260 at 48).

## Backlog

Ranked by expected gain x confidence / cost. L = landed tx/s, R = replay.

| # | Idea | Targets | Gain | Conf. | Cost | Status |
|---|---|---|---|---|---|---|
| 1 | Done (Nov 19): landed tracks offered to 30k; from ~32k the validators' pending pools reach TL_RPC_HOLD (32,768) and their RPCs hold requests (wait_ms 0.3 s at 20k -> 2.5 s at 45k -> 4 s at 60k, -32003 after 8 s), so the offer stops at ~36k whatever the load CPUs. The cap is how many transactions blocks take per second (~20k per block, build p50 ~220 ms of VG_BUILD_MS=300), not the RPC or the load | L | - | - | - | done |
| 1b | Take verify off the critical path: peers execute the leader's block while it builds (streamed selections, TL_STREAM, gave noise on the box: find its hit rate and why) or verify with parallel workers; up to ~198 of ~550 ms per view | L | up to 1.5x | med | med-high | next: rebuild the streamed selection in a forked child on the warm workers (as the leader's speculative child builds), off the main loop, and start it on receipt; bound ~max(build, rebuild) + ~80 ms per view (perf lead); perf2: verify cost |
| 1c | Block transport: ~50 ms from proposal sent to a peer's verify start for a ~2-3 MB block on one box (encode, encrypt, send, decode, queue) | L | up to +9% | med | med | todo |
| 2 | Pipelined selection and deferred sealing in the validator: the offline builder's PIPE=1 selector (next block selected up to two ahead, arrivals fed in as it goes) and SEAL=1 sealer (roots, seal, finalization of n beside n + 1's execution) run only in drivers/node_build.tl; the validator builds serially. Port them behind flags (borrowed: mojempo's selection ahead and self-feeding build) | L | offline +16% (PIPE) and +36% (SEAL) when they landed, but PIPE=1 is now 0.5x serial on the Hand (its executor ran transactions 3x slower; fixed by #725, now 1.15-1.2x serial on the Hand); mojempo selection 30 -> 10 ms/block, +13% | low-med | high | investigating |
| 3 | Late records: the summary's parx_late (a worker still behind the committer, so it reruns) dominated parx_inv 9,576 to 1,082 on a 4-core Hand synth run; measure both on the box at 16 cores and, if late dominates, give workers a lead (phase-1 slices further ahead, fewer per-window forks) | R | +10-30% if late dominates | med | med | perf2 |
| 4 | Pipeline the next leader's parent re-execution with its build: verify-execute once, reuse the executed parent's state as the build base (not TL_OVERLAP's double build) | L | up to 1.5x blocks/s | low-med | high | todo |
| 5 | Pool work per block (rpool_on_block): a 131,072-slot scan whenever an expiring-nonce entry is pooled, and every pending entry re-offered to the builder whenever it dropped one (pl_sink_lost); time it per block, then make both O(changed) (borrowed: mojempo's "no redundant cleanup", 19 ms on 60-75% of finalizations) | L | 0-10% (unmeasured) | med | low | todo |
| 6 | Persistent sharded committer by key prefix (par-commit v3: warm processes, no per-window fork, cross-group write table built once); TL_PX_SCHED's conflict groups already make most groups disjoint | R | 1.3-2x | med | high | perf2 |
| 7 | Version-stamped read checks in the committer (O(1) per slot) | R | +10-15% | med | low-med | perf2 |
| 8 | MVCC speculation: workers read the latest predicted write before their tx, and the committer reuses validated results (reth #27894 / #28427) | R | +10-25% | med | med | perf2 |
| 9 | Parallel builder over TL_PX_SCHED conflict groups (the replay's delta windows and groups applied to the build): bigger blocks within VG_BUILD_MS | L | +50-80% tx/block | med | med-high | todo |
| 10 | Root work: prefault / hugepage the trie arena and keep it resident across blocks, compact node encoding | R, L | +5-15% | med | med | perf2 |
| 11 | Validator thread placement: the validator, its recovery workers and TL_PAR workers each on their own cores (TL_RC pins only the replay's root process; up.sh pins the whole devnet to one CPU list) (borrowed: mojempo's core layout, AWS 10,575 -> 11,220 TPS) | L | +0-6% | med | low | todo |
| 12 | Replay worker policy above 16 cores (contention at 48 cores) | R | +5%, unlocks bigger boxes | high | low | perf2 |
| 13 | Sender-sharded pool with per-sender queues (Hydro partitioning): selection O(selected) | L | +10-20% | med | med | todo |
| 14 | Sub-blocks with sender-hash routing and h+1 sub-blocks built while h's union seals | L | 2-4x build capacity (theory) | low | high | parked |
| 15 | Bytecode analysis cache per code hash | R | <5% (TIP-20 is a precompile) | med | low | parked |

Already done, so not in the backlog: hot-slot conflicts. Fee-token
debits and credits, the fee manager's collected fees, TIP-20 balances, the
fee AMM pool and total supply are delta windows (ARCHITECTURE "In-block
parallel execution"); the expiring-nonce ring pointer is guessed per
worker (#546); TL_PX_SCHED groups transactions by predicted keys (refused
records 13% -> 2.5-5% on h200). Owners by recipient gave +37% to +47%
replay on the 48-thread box.

Hydro's rule (Optimizing Distributed Protocols with Query Rewrites,
SIGMOD'24: decoupling and partitioning, 2-5x on Paxos and 2PC) frames
#2-#4, #6, #9, #11 and #13: find the bottleneck stage; partition it by key when it
has no cross-key order, else decouple it onto its own cores. The serial
committer (replay) and the serial deliver / re-execute / build interval
(landed) are the bottlenecks.

## Borrowed ideas

From mojempo (tempoxyz/mojempo, a zero-dependency Tempo node in Mojo; best
~11.2k TPS on AWS, 9 validators in 3 regions; numbers from its thread
/threads/97b2e7e6-08a9-4e78-9e99-1b4ff79217dd and its docs/sel.md,
gap.md, warm.md, perf-log.md). Status: adopted (tempolang already has it
or landed it), rejected (with why), not yet tested (backlog row).

| Technique (mojempo) | mojempo's measurement | tempolang | Status |
|---|---|---|---|
| Next selection ahead on a worker: when the chunk that ends a selection executes, a worker selects the next one assuming the chunk all goes in, kept only if it did (exp-sel, 6c73918) | tile selection 8.5-16 -> 3-4 ms/block; TPS inside noise (ABBA 5,175 -> 6,328 on a generator-capped box) | the offline builder's PIPE=1 selector runs up to two blocks ahead (+16% offline, #432); not in the validator | not yet tested, re-ranked down: the Nov 20 trace puts the validator's selection at ~26 ms of a ~550 ms view (sel in the build split), so selecting ahead saves at most ~5%; the view is build + transport + peers' verify in series |
| Self-feeding execution: the exec thread pulls arrivals into the open block at each build step and keeps stepping through dry steps (exp-gap, d97c7e2) | gap between steps 173 -> 140 ms (budget blocks), 68 -> 45 ms (deadline blocks); AWS 10,184 -> 9,962 TPS, not a win | PIPE=1 feeds the next block's arrivals after each selection; the validator selects once per block | not yet tested: part of #2 |
| Selection window and early build (--sel-window 2048, --build-early, --step-burst-ms, 70d1dfa) | selection 30 -> 10 ms/block, block p90 590-809 -> 500 ms; AWS +13% | tempolang selects per block under VG_BUILD_MS; #573 caps cold selection and strikes failing nonces | not yet tested: #1 measures #573, #2 the pipeline |
| No redundant mempool cleanup: drop a second removal of confirmed txs (A10148d, ~10 ms/block); compact only at 16,384 marks (was 19 ms on 60-75% of finalizations) | ~10 ms + ~19 ms per block | rpool_on_block drops included txs by hash (O(block)) but scans all 131,072 slots with an expiring entry pooled and re-offers every pending entry when the builder dropped one | not yet tested: backlog #5 |
| Parallel transaction verification on workers (speculative execution, 8 workers) | 2.3k-tx block verified in 87-103 ms, ~half one thread; 16 workers slower | TL_PAR / TL_PARX workers with a committer, conflict groups, delta windows; senders from recovery workers | adopted |
| Batched Keccak (keccak256_x8, AVX-512, 8 keys per call; key hashing split over idle root workers) | hash_keys 160 -> 113 ns/key (AVX2), 72 -> 38 ns/key (AVX-512) | keccak_jit.tl's 8-way AVX-512 code (xjk8_build) behind keccak256_many, used by store/mpt.tl for a level's children and by snapshot load | adopted for tries; parked for the mempool hints: vt_mempool_hints and mp_seen still re-encode and hash each transaction one at a time (~8 ms and ~5 ms of a validator's main thread per block, keccak about half). Batching saves ~3 ms of a peer's pre-verify (~0.5%), and checked voter.tl would need new @trusted accessors for the batch buffers: not worth it now |
| Batched secp256k1 recovery (one shared inversion per batch, affine R tables) | 46.9 us single, 43.2 us/sig batch-64 | ec_recover_batch on the 8-lane AVX-512 IFMA engine: 5.4-5.5 us/recovery at batch 256 (21.5 us scalar); in recovery workers, import and replay | adopted (8x faster than mojempo's); the recovery workers batch too (rcw_worker doubles its batch up to imp_sigbatch). Remaining cost is volume, not speed: at 60k ecrecover is 11.6% of validator CPU, 77% inside verify for the 70-75% of a block's senders peers never pooled, and each validator runs only 2 recovery workers (VG_RECW), which fall behind at ~36k arrivals/s (box A/B of RECW=6 queued). Also on the main thread: Tempo (0x76) transactions are decoded and re-encoded for classification even when a worker recovered the sender (rcw_cls classifies other types only): 15-16% of an overlap rebuild; not ported: on the default path classification is 1.3% of the main thread (profile above), so it would only help the overlap rebuild. Hashing a block's transactions once with keccak256_many for both vt_mempool_hints and mp_seen is ~12 ms of a ~550 ms view (~2%, below the box's ~3% noise): not queued |
| Vote re-send as keepalive: resend the latest vote over links idle 80 ms | simulated cross-region block time ~1,000 -> 380 ms; not confirmed on AWS | simplex.tl re-sends a view's votes and the SX_RETX = 4 before it only after a timeout (sx_rebroadcast) | not yet tested: matters cross-region; our landed bench is one box (~0 RTT), so it needs a netem/cross-region harness first |
| Faster block transport (6f035c9) | large-block send 15-24 -> 6 ms | blocks go over commonware stream (CUPS, ChaCha20-Poly1305) per peer | not yet tested, nothing to gain on one box: the Nov 20 trace puts the wire at ~2.5 ms for a 3.5-3.7 MB block (leader's proposal sent -> a peer has it decrypted and parsed); a peer's ~42 ms before verify was its own decode and hand-off, cut ~5 ms by e6507ba5 (one decode in vpx_hand) and ~10 ms more on branch perf/dec-once (box A/B queued). Matters cross-region only |
| Per-peer block encryption in parallel (seal one message for N peers on a pool, f3250be) | 2.3 MB to 9 peers 15 -> 3 ms locally; AWS 33-35 ms serial -> 2.7 ms, block ~9 ms sooner | ns_cp_seal per peer, serially, on the validator thread | parked: the leader's send is 18-20 ms for 3 peers (send_us on its P line), ChaCha20-Poly1305 already on the AVX-512 JIT (cp_use_jit, ~600 MB/s per seal). Sealing the 3 peers in parallel saves ~12 ms of a ~550 ms view (~2%, under the box's ~3% noise) and needs a sealing worker pool (processes); revisit with 9+ validators or after bigger wins |
| Thread placement: mempool off the exec core, selection and value readers pinned (b72f074) | AWS 10,575 -> 11,220 TPS (+6%), selection worker 49 -> 14 ms | TL_RC pins the replay's root process (+10%, #562); the validator's processes share up.sh's CPU list | not yet tested: backlog #11 |
| Fused opcode pairs in dispatch (ISZERO PUSH2 JUMPI, DUPn ADD, SWAPn POP, PUSH1 MLOAD; cold CALL/CREATE/SSTORE out of the loop, 9a0905d) | -5.6% instructions, -2% cycles on an EarnVault tx; a flat 256-case dispatch was -6.5% instructions but +37% cycles (branch misses) | ev_loop runs a PUSH/DUP/SWAP/JUMPDEST chain (up to 16) and JUMP/JUMPI per step | not yet tested: the replay and landed loads are TIP-20 transfers (a native precompile), so the EVM interpreter is under 5% of the committer (backlog #15); worth it only on EVM-heavy chains |
| One static gas and stack check per basic block (evm/analysis.mojo) | part of a 16-24% EVM-time change; no number for it alone | one ev_tab load per op packs gas, input count and height limit (one compare each) | not yet tested: same gate as the row above |
| PUSH immediates decoded at analysis (61254b0) | a few % instructions in tx_bench | PUSH reads its immediate with load64 from the padded analysed code | not yet tested: same gate |
| Memoized Keccak of slot keys and STATICCALL results (f8ecc9f) | 42 of a vault tx's 46 Keccaks are 64-byte slot keys; STATICCALL memo -4 to -5.6% lane CPU (-26% instructions only for repeated identical txs) | committer and workers share one hashed-key table (ARCHITECTURE "In-block parallel execution"); EVM KECCAK256 results are not memoized | adopted for state keys; the opcode memo is not yet tested (same gate) |
| Cheaper fee math (50cef6c) | ~40 us/tx on a 2,275-tx block verify; no visible change in AWS run 7 | fee debits, credits and the fee AMM are delta windows applied once per block | rejected: no end-to-end gain there, and ours is off the per-tx path already |
| Warm trie paths: planned paths, level-batched reads, fadvise WILLNEED (warm.md) | proposer root median 439 -> 59 ms with the page cache dropped every second (5 GiB state); verifier root flat (151 -> 153 ms) | prefetch walk two levels deep (#415, state_root -10%); the replay and devnet run in-memory state (STATE_FILES=full), so no cold reads | adopted in memory; the cold-read half is the disk engine's (docs/STORAGE.md), not yet tested |
| Worker-parallel state roots | 5 vs 3 root workers: proposer root 122.8 -> 78.6 ms; TPS +2% (noise) | split roots (#547, #554) and the pinned root process (TL_RC, +10.1%) | adopted; more root workers rank low: the committer, not the root, is the replay's wall |
| Root overlapped with execution (partial roots while the block fills; verify computes the root in parts, 6aa5265) | 0 partial roots taken on GCP, no gain; verify -8% | the replay checks block k's root beside block k + 1's execution; the build computes it after execution | adopted for the replay; for building it is backlog #2's SEAL=1 |
| Batched cold reads (level by level, WILLNEED) | -77% store reads | no cold reads in full-state builds | not yet tested: disk engine only |
| LRU eviction of storage tries under a resident cap (e771acc) | final root 103-263 ms -> under 1 ms once the cap was below one block's tries | tries stay resident | not yet tested: disk engine only |
| Disk-first store that rebuilds low trie nodes on demand | +21% TPS (4.4-4.5k -> 5.3k), root 189-236 -> 70-73 ms on a 100 GiB bench; 20 GiB state restarts in ~1 s | docs/STORAGE.md's engine (STATE_FILES=disk) | not yet tested: input for the storage design, not a replay change |
| Parallel transaction execution on workers (Block-STM over MVMemory; txs whose last call hits the same contract run in order on one worker whose overlay carries over) | 4 workers: execution -43 to -46% vs one thread; 2 and 8 slower, 16 no faster than 8; chain-mode Jacobi passes dropped (never converge on vault derivations) | TL_PARX workers and one committer, delta windows, TL_PX_SCHED conflict groups, workers ahead (TL_PX_AHEAD); scaling flat past 4 cores too | adopted (same design); carried overlays are backlog #8 (MVCC speculation), not yet tested |

perf2 (/threads/6eedc5fb-3e60-4e2d-8f55-1f0ddb8c8fbc) owns the execution
and state/roots ideas (rows marked perf2 above). Every port follows the
rules above: a box A/B against main with ab.sh, N >= 3, digests and roots
identical, and no new @legacy or growth of @trusted on the hot path
without the typestate / props threads agreeing.

