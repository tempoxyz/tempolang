# lane ceiling (bet B, agent 107)
goal: higher gas limit / faster blocks; all-tl, mixed vs all-tempo at 15k/20k/30k offered
worktree ~/pyramid-workspace/wt/ceiling, branch ceiling, stacked on PR #285 (origin/perf/pipelined-build c2a8e42: has TEMPO_BLOCK_MS, BUILD_MS 'K' line)
tempo v1.18.3 facts (src ~/lanes/ceiling/tsrc):
 - genesis gas: xtask --gas-limit (default 500M), --general-gas-limit (else 30M from T1); T4+: shared=0; builder keeps parent gas limit (chain 1337, no --builder.gaslimit)
 - block time: --consensus.target-block-time (default 550ms), network budget 50..300ms
 - consensus max msg = MAX_RLP_BLOCK_SIZE 8 MiB (--consensus.max-message-size-bytes); osaka at 0
 - txpool = reth defaults: pending 10k, 16 slots/sender
changes: genesis.sh GAS_LIMIT/GENERAL_GAS; up.sh TEMPO_ARGS; ramp.sh BLOCK_MS (-> TEMPO_BLOCK_MS + BUILD_MS*300/550), POOL; tl caps MP_N 256k, PR_MAXTX 64k, PR_CAP 8MiB, VG_ST_CAP 4MiB
state: building validator locally
next: box job ~/lanes/boxq/ceiling-1.md
state (01:05Z): branch ceiling = fc5ffdb+84f4a78 on #285 (local, not pushed); box tree wip/ceiling-box 86f93ca (tp_pipe2 + ceiling) pushed; validator builds OK.
box driver ~/lanes/ceiling/ship/run.sh (+tree.txz), job doc ~/lanes/boxq/ceiling-1.md. holder for slot1 running (pid file none; bash loop), org quota full (tlslot1/blast/nanoeval boxes); polling to create box m4-metal-large.
merge of tp-parbuild-box2 into ceiling-box exceeds seed MAX_SRC -> dropped sharded commit from box tree.
## HANDOFF (lane dropped; master runs bet B as lane/<name>)
branches: wip/ceiling = 84f4a789d424f7a50501b1c6182031b70af806fd (stacked on PR #285 perf/pipelined-build c2a8e42; 2 commits: knobs+caps, Z0 build fix); wip/ceiling-box = 86f93ca8fdcd6c167f154afece0a78d2f0aeb3eb (wip/tp_pipe2 + wip/ceiling, box tree; builds).
works: genesis.sh GAS_LIMIT/GENERAL_GAS -> xtask --gas-limit/--general-gas-limit; up.sh TEMPO_ARGS; ramp.sh BLOCK_MS (TEMPO_BLOCK_MS + BUILD_MS=BLOCK_MS*300/550 via #285 K line), POOL (tempo --txpool.* caps), header prints gas_limit/block_ms; tl caps MP_N 256k, PR_MAXTX 64k, PR_CAP 8 MiB, VG_ST_CAP 4 MiB; fix: streamed 'Z 0' now uses the K deadline (was hard 300 ms). Validator builds (local + box tree). Merging tp-parbuild-box2 too exceeds seed MAX_SRC.
measured: nothing (box quota full until ~01:15Z; box ceiling-9365 created then deleted unused). mempool/val_full tests not completed locally.
tempo v1.18.3 facts: gas limit only via genesis (chain 1337: builder keeps parent gas limit, no --builder.gaslimit needed); general gas 30M from T1 unless genesis generalGasLimit; --consensus.target-block-time (default 550ms; proposal paced to it minus 50-300ms learned network reserve); consensus max message 8 MiB (MAX_RLP_BLOCK_SIZE, Osaka at 0) caps block bytes (~40k transfers); reth txpool defaults pending 10k / 16 slots per sender refuse >~10k tx/s backlog.
next: run ~/lanes/boxq/ceiling-1.md (driver ~/lanes/ceiling/ship/run.sh, tree.txz = git archive of wip/ceiling-box): base/mix/tl6 at BLOCK_MS 500 and 250, gas 2G, POOL=200000, TL_PAR=8, LOADERS=32 x 2400 senders, 15k/20k/30k. Then rebase wip/ceiling onto main after #285 lands, PR, Results row.
