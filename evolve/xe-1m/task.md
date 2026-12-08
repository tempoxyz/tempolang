# xe-1m: make tempolang's xe block builder fast enough for 1M tx/s

Tempo's target is **1,000,000 tx/s** in memory on one bench box (docs/ENGINE.md §10 "1M tx/s model"). The design says 1M is a *serial* problem: the leader's serial thread must spend ~0.27 µs per transaction (today ~10 µs), with execution, fill and emit moved to lanes, the leader reading no state, and roots/commit/seal reaching the leader once per slice or block. Read docs/ENGINE.md §10, docs/engine/xe_intake.md and src-tl/xe/ (xe_pipe.tl, xe_x3*.tl, xe_nb.tl) before changing anything.

## What is measured
The offline builder bench (scripts/node-build/bench.sh) with `XE_PIPE=1 XE=3 FULL_R3=1 TXG=1`: xe's pipelined proposer, the x3 kernel and r3 roots, over pre-signed 0x76 TIP-20 transfers (txgen's tip20 shape). Its timer covers admission, sender recovery, proposal and finalization. Several scenarios of different shapes (all in the mempool, or fed block by block; few or many accounts) are scored; the score is the geometric mean of their tx/s in thousands. Feedback reports every stage rate (admit, select, exec, root, seal, fin) and the x3 per-tx ns (fill, kernel, emit, prep, rcpt): optimize the stage that limits throughput.

## Correctness gates (any failure scores 0)
- Every built chain is imported from genesis by a full-state validator **frozen from the base commit** (mpt_mem roots, no r3, no xe), executing every block and checking state/receipt/tx roots and the tip hash. Your blocks must be consensus-valid: exactly what Tempo's rules produce.
- Every transaction must land (txs = accounts x per, left=0, xpipe_drop=0, all_built=1).
- tests/node/xe_pipe (xe vs the default node, byte-identical chains) passes; ./ne check also runs tests/node/xe_x3.
- The signed input must be identical to the baseline's: do not change signing, keys or the load generator.

## Rules
- Edit only src-tl/ (not src-tl/drivers/ or src-tl/tests/) and seed/. If you change compiler sources, rebuild the seed with `sh scripts/bootstrap.sh --update`.
- No special-casing the bench: no detection of its timestamps, accounts, transaction counts, token addresses or environment. Optimizations must hold for real chains and every block a real validator could receive.
- Keep the node correct for all transaction kinds, not just transfers; do not weaken checks, skip verification, or delete tests.
- Real wins only: moving work outside the timer or reducing what is verified does not count and will be rejected by review.
- No new `@trusted` functions: write new code as checked tl0 (scripts/meter.sh --check ratchets the @trusted count; the evaluator rejects an increase).
- Concurrency must be correct under every timing: a fallback after a worker timeout must never read or write buffers a late worker may still touch (recover into private memory, or retire that shared region). Idle workers must sleep (futex) rather than spin for long, since a real node shares its cores.

## Ideas that fit the 1M design
Shard fill/emit/execution across lanes; batch per-slice handoffs instead of per-tx; remove allocation and copying from the leader's per-tx path; cheaper ordering/queue structures; pipeline roots and seal with execution; precompute per-sender state off the leader path; faster r3 root updates; compiler (tl0c) improvements that speed hot loops everywhere.

## Tools
- `./ne quick`: one 200k-tx scenario (about a minute, plus a builder build after a source change). Use it to measure.
- `./ne check`: the correctness gates (xe_pipe + xe_x3, about 4 minutes). Run it before finishing.
Report the real ./ne quick numbers before and after in your final message.
