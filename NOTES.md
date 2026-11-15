# loader lane (Bet C) — HANDOFF (lane dropped; master runs the bet)
Branch: loader (tempoxyz/tempolang), worktree ~/pyramid-workspace/wt/loader. No PR opened.
What works:
- src-tl/drivers/node_load.tl blast mode: "B <chain> <maxfee> <gas> <seed> <first> <accounts> <nonces> <token> <what> [<gas0>]": keys keccak256(seed,idx), address via sign+ecrecover; what=1 prints "F <balance slot> <addr>", what=0 prints EIP-1559 TIP-20 transfers nonce-major (verified with cast: signer = derived address).
- scripts/mixnet/blast.sh: fund (genesis via fund.sh KEYS) | accounts | sign (CONNS shards x TPS ticks, JSON batches) | send (48 curl batch posts/tick over all RPCs, prints load.sh-format lines with ok=, summary with accepted/http_fail/lag_p99, top errors).
- scripts/mixnet/fund.sh: KEYS=<slot file>.
- scripts/mixnet/ramp.sh: LOADER=blast (signs+funds before up.sh, sends to every tempo RPC + tl http with TL_HTTP=1), BLAST_RPCS=first, ramp line gains accepted=.
- tests/node/blast/run.sh (added to scripts/test.sh list); passes on the Hand.
- GAS0 default 600k: nonce-0 tx needs it (tempo intrinsic gas for new nonce state; with 100k every nonce 0 was refused "intrinsic gas too low" and nothing landed).
Measured (box m4-metal-large FRA2, 48c EPYC 9254, tempo v1.18.3, 4 tempo validators, blast, ~37k gas/tx transfers):
- 30 s steps: 2k->1,968 landed; 20k offered, 20,000 accepted -> 18,632 landed, 1.93 blocks/s, 9.6k tx/blk, gas_p50 363M; 50k offered -> 43,167 accepted/s, 11,610 landed ("txpool is full").
- 60 s steps: 10k->9,970 landed (1.95 b/s); 20k->19,661 acc, 12,615 landed; 30k->28,055 acc, 6,260 landed; 50k offered 50,000.0 steady for 60 s (lag_p99 24 ms), 37,487 acc/s, 5,025 landed.
- Single tempo RPC ingress (BLAST_RPCS=first, 30 s): 10k->9,998 acc, 9,939 landed; 25k->23,418 acc, 3,526 landed; 50k->30,612 acc/s, 4,617 landed.
- So loader is not the limit (50k offered exact). Tempo ingress accepts ~30k/s one node, ~37-43k/s over 4; past ~20k offered the pool overflows, rejected nonces gap accounts, and landed collapses (12.6k@20k/60s -> 5k@50k). Sustained all-tempo best: ~18.6k/30 s, ~10-12.6k/60 s.
- Mixed 4+3 TL_HTTP=1 (tl ingress) NOT measured: box deleted before t5 finished.
Next:
1. tl RPC ingress: ramp VALS="tempo tempo tempo tempo tl tl tl" TL_HTTP=1 LOADER=blast "10000 20000" 60 (and BLAST_RPCS on a tl url).
2. Pool overflow collapse: raise tempo --txpool.* limits (up.sh has no passthrough) or cap offered near landed; consider NONCES higher.
3. docs/ARCHITECTURE.md section + Results row, PR, merge.
Box driver: ~/lanes/loader/box.sh (setup|tree|ramp NAME NV VALS RATES secs env...), run via boxctl run_job with files from ~/pyramid-workspace/loaderbox/ (attach_box failed for this subagent).
