# Streamed verify on the next leader (TL_SVER) and the same-leader shortcut (TL_SLEAD)

Status: built and tested, 2026-12-02; both off by default. The first AWS A/B lost; the fixes it
led to are in "AWS A/B at 2125fbbbc, and the fixes after it" below. Code: the leader's stream in
src-tl/xe/xe_bp_glue.tl (xbp_*, called from xe_pipe.tl xg_propose1 and xe_x3.tl x3_hot) and
node/pr_bp.tl (pb_sver_conf); the receiver in node/val_glue.tl (vg_sv_*: the stream's state
and its pump, under "streamed verify (TL_SVER)"), node/voter.tl (vt_sv_*: the open block on
the parent, the hook guard, the finish, the deferred finalization), node/import.tl (imp_sv_env,
imp_sv_open: imp_execute1's prologue for a streamed block, and imp_sv_cont: its import going on at
the finish),
src-tl/xe/xe_x3v.tl (xe_sv_begin, xe_sv_chunk, xe_sv_end, xe_sv_abort: the kernel in chunks)
and xe_x3.tl (x3_ring_need_at, x3_keys_at, x3_put_nonce_at, x3_pf_at: x3's per-block steps
over a range of positions); node/val_fin.tl (node_finalized waits while a streamed block is
open); the shortcut in node/val_glue.tl (vg_sl_*). Tests: tests/xe/multi.sh SVER=1,
SVER_FAULT=1..5, NEG=1 with SVER=1, VAL_ENV with TL_SLEAD=1.


## AWS A/B at 2125fbbbc, and the fixes after it (2026-12-02)

**The first AWS A/B lost: 71,222 against 45,634 included tx/s (-35.9%, 0 of 3 pairs).** Same
inputs as before: 4 x c6id.8xlarge us-west-2, tip20 at 160k offered, xe-d3 bundle (TL_XE_SRC=1),
3 pairs. Per validator (feature-1), every stream that held transactions fell back. The streams
that verified were the empty blocks. 118 of the 123 falls ended at the kernel (x3s_why 10) after
~54 chunks: the whole hot segment ran (~190 ms, 6.9 us/tx on the consensus thread), then the
block's general tail (~39 transactions a block, xe verify's xv_gen) did not run hot, the stream
ended and the whole verify ran on top. scripts/netbench/stages.py's critical path (mean ms):

| arm | interval | build | propagate | queued | verify | rest |
|---|---|---|---|---|---|---|
| off (baseline-1) | 477.2 | 169.1 | 38.2 | 9.2 | 191.7 | 75.3 |
| on (feature-1) | 670.1 | 173.9 | 219.8 | 0.3 | 177.7 | 54.8 |

Propagate is the next leader's handling of the channel 3 block. It grew because node_idle,
which the loop runs before handling each polled message, ran a 512-transaction chunk each
time: every message waited behind a chunk. The vote and certificate rounds (rest) did not grow.
The pool sender hint never hit because the bundle's transactions go through xe's intake, never
the mempool (the node's "xin ... pool 0"), and the hint asked the mempool only when it had an
"M" file. The workers recovered 99% of the senders instead.

What changed:

1. **A non-hot transaction ends the hot run, not the stream** (src-tl/xe/xe_x3v.tl xe_sv_chunk:
   the first position that does not run on the kernel ends the run there, as xe's verify ends a
   block's leading run, with its reason counted in x3s_tw). The glue then only collects the
   remaining parts. At the finish the import goes on in the open block (node/import.tl
   imp_sv_cont): imp_execute1 skips what imp_sv_open did (the state's and exec's block begin,
   the pre-execution checks, the receipts trie, bloom and lanes). xe_hot_put hands it the hot
   run (X3sOn.Cont: position h, the segment's gas, the journal's mark). Its loop runs positions
   h .. n generically, with the senders the stream's parts made (vg_sv_tail), and its epilogue
   compares gas, receipts root, bloom and state root as for any block. A stream now falls back
   only on a part or block that differs, or a finish that does not match.
2. **Chunks run in the intake slot** (node/val_glue.tl vg_sv_slice from node_intake), which the
   loop runs only when no consensus message waits, or after VD_BURST (8) in a row. A vote,
   certificate or block waits behind at most one slice of TL_SVER_K (now 256) transactions,
   ~1.8 ms, as behind the intake's own. node_idle only opens streams and commits a finalization
   that waited. Execution in another process is not the answer here: forked readers and
   verifiers measured 22-27 us/tx on AWS against ~7 in process, plus the write set's adoption
   (pipe_verify.md items 2 and 3; disk3.md sections 12, 14, 15).
3. **An arrival that finds its stream whole does no sender work** (vg_sv_keep). The block's
   transaction hashes, computed as the parts came, go into the mempool's hash bank
   (node/mempool.tl mp_hx_put), so neither the arrival nor the finalization hashes the block
   again. Its senders are not posted to the workers again (voter.tl vt_vs_nop). Before, every
   streamed block's arrival hashed and posted its ~30k transactions on the consensus thread.
4. **The pool hint asks the mempool whenever it is live** (vg_sv_pool), not only with an "M"
   file. Under xe's intake (the AWS bundle) the mempool still holds none of the transactions, so
   there the senders keep coming from the workers.
5. A stream that ends takes its kernel run back out of xe's cache (x3s_undo), with no cache drop.

Local checks (tests/xe/multi.sh on the hosted Hand): the mixed load (PER=2, general
transactions in most blocks) verified 423 of 423 streams from the stream: 24,808 transactions,
18,913 on the kernel and the rest at the finish. Falls were 0-1% of opens on every validator
(multi.sh now requires under 5%), with no chunk run from node_idle. The faults still fall back
for their reasons, and NEG=1's wrong root is still refused by the whole verify.

Bench box (one m4-metal-large, AMS, ab.sh landed, N=3 interleaved, both arms at 6ddfbfe9b, this
change before its rebase: 4 STATE_FILES=xe XE_COLD=disk3 validators on CPUs 0-31, blast on 32-47
at 120,000 offered, MIX "0 0 0 0 1" with FEE_TOKEN 0x20c0..00, genesis gas limit 1.7e9, ENV
TL_XE=3 TL_XE_SRC=0 TL_PIPE=0 TL_D3_XE=1 VXLOG=1 TL_RX3=1, arm b adding TL_SVER=1). All six runs
conflicts=0 fail=0, and every run landed all 3,000,000 transactions the blast signed (half of
each run's blocks empty): landed tx/s follows the load, 36,804 off against 35,603 on (-3.3%,
noise). The per-height split is the result:

| run | txs a block | interval | build | propagate | queued | verify | rest |
|---|---|---|---|---|---|---|---|
| a0 / a1 / a2 (off) | 27,331 / 27,190 / 27,713 | 356.9 / 358.6 / 355.3 | 156.7 / 155.1 / 154.8 | 38.7 / 35.8 / 39.9 | 9.6 / 14.2 / 8.8 | 122.3 / 120.4 / 118.4 | 38.6 / 38.0 / 40.6 |
| b0 / b1 / b2 (on) | 24,606 / 23,265 / 24,246 | 303.4 / 290.6 / 297.7 | 191.0 / 166.8 / 180.7 | 18.0 / 22.2 / 19.1 | 26.5 / 24.1 / 26.4 | 20.7 / 18.2 / 19.7 | 50.0 / 50.6 / 47.3 |

7,597 of 7,597 streams verified from their stream, with no fall. The next leader's verify on
the path fell ~6x (to the 7 ms finish and a 3 ms tail), and the interval 17%. The receivers ran
3.9 us/tx in node_intake slices (~6,000 a run each, none from node_idle). The pool gave 321k-438k
senders per validator and the workers the rest. The leader's build is slower with the switch on:
xe execution 3.2-3.4 to 5.7-5.8 us/tx, every stage alike (kernel +72%, receipts +89%, roots
+89%). On this box the four validators, their sender workers and r3 workers share the same 32
CPUs, and with the switch on the receivers execute while the leader builds. On AWS each validator
has its own machine, so the AWS A/B is the test of that term.

## The question

A height on the next leader is serial: n's delivery, its verify of n after the whole block
arrived, the votes, then its build of n + 1 (docs/engine/leader_builds_next.md, section 5,
"Speculative (streamed) verify"). The leader knows each transaction's place in n long before
n is sealed (xe's x3_hot fixes the hot segment's order before the segment's writes, the
general segment, the roots and the seal), so it can send them then, and the next leader can
execute them as they arrive, on n's parent's post-state, and be done shortly after n's block
arrives. Estimate there: an interval of ~280-300 ms on AWS (~105-112k tx/s) against ~500.

## The leader: parts in block order as it builds (TL_SVER=1)

xe's proposal streams its block as version 1 block parts (net/bparts.tl, unchanged) to its
tempolang gossip peers, through the glue's existing sender (vg_bp_open, vg_bp_put,
vgb_bp_flush, vg_bp_close): part 0 the env (parent view, number, timestamp, gas limit, base
fee, parent digest, leader key, fee recipient, extra data) and the hot segment as soon as
x3_order fixed it, the general segment after the execution rounds, the final part (the header
digest and the count) right after the seal, before JOURNAL.cand's fdatasync and the channel 3
broadcast. An execution or seal that fails, or a block the glue declines, sends the stream's
abort part. TL_SVER=1 turns TL_BP=1's mode on when no "I" line set one, so the receivers also
compare every ended stream with its channel 3 block ("bp match/mismatch" on the stats line).
Only tempolang validators take channel 6: Rust peers see the channel 3 block and the votes as
before. With TL_SVER unset nothing is sent and no code path changes.

## The receiver: execute as the parts arrive

- **Open.** A stream opens (vg_sv_open) at its part 0, or in node_idle later, once its parent
  is verified: the tip, or a Valid block whose chain to the tip is kept as overlays (no block
  is executed again: voter.tl vt_sv_at seals a pending verified block first, then positions
  the state at the parent's post-state and loads its parent record). The block's env is made
  from part 0's facts and what a tl leader's header writes (import.tl imp_sv_env: shared and
  general gas from the gas limit and fork, a zero mix hash and beacon root), xe's kernel is set
  on them (xe_sv_begin: the cache must reflect the parent, else it is dropped first), and
  imp_execute1's prologue runs on it (imp_sv_open: the state's block, T14's beneficiary check
  with part 0's leader key, T15's DKG check with its extra data, exec's block begin, the
  receipts trie, the lanes). One stream runs at a time, the lower view first; a stream of a
  past view or of a block already verified is not run.
- **Run.** node_idle runs at most TL_SVER_K (512) of its transactions a pass (vg_sv_idle), so
  votes, timeouts and intake run between chunks. A chunk (xe_x3v.tl xe_sv_chunk) is what
  xe's verify does for a block's leading run, over positions k0 .. k1: the records (raw bytes,
  the senders the mempool or its sender cache already knew as hints: vg_sv_hints), x3_prep,
  the tokens, the fills, the ring and seen entries (x3_ring_need_at: the kernel's pointer is
  the one position k0 writes at, as every earlier position ran), the kernel in block order,
  then at once the chunk's writes into the open block (x3_put_bal, x3_put_nonce_at: r3 roots
  them while the next parts arrive) and its receipts. Every transaction must run hot: one that
  does not (another shape, a fill or read that failed, a replay, a gas limit past the block's
  gas left, a refusal, a revert) ends the stream.
- **Finish.** node_verify for the stream's final digest (vg_sv_take) runs what is left, then
  requires the channel 3 block to have come equal to the stream (vg_bp_blk: env, extra data,
  every transaction, digest) and finishes (voter.tl vt_sv_finish): vt_apply's checks on the
  block's bytes (decode, hash, imp_header_alone, imp_header_parent, imp_body's transactions
  root), the env the stream ran on equal to the header's (imp_block_env), the lanes, exec's
  block end, then gas used, receipts root, logs bloom and state root compared with the
  header's (the import going on in the open block: import.tl imp_sv_cont, positions past the
  hot run through its own loop), xe's cache following the block (xe_sv_close). Verified,
  the slot is Valid and the block is left open for its seal after the vote, as vt_at leaves
  one; node_verify answers from it (vt_sv_verdict: the parent and the consensus context, as
  vt_node_verify's shortcut).
- **Fall back.** Anything else ends the stream, drops its block (the state rewound to the tip,
  xe's cache unkept) and node_verify verifies the block whole as before: a stream net/bparts.tl
  aborted (a missing, reordered or duplicate part, a timeout, the leader's abort part), a
  block that differs from it or never came on channel 3, a transaction the kernel did not run
  hot, a finish that did not match (the whole-block verify then gives the verdict, with its XV
  and X lines: the streamed verify never refuses a block itself), node_verify before the final
  part. The stats line's " sv open/ok/fall/gone/late" and " sv_why" count them.
- **Hooks while a block is open.** The hooks that only take bytes, transactions or reads
  (node_tx_in, gossip, intake, node_idle, node_block, node_boundary, node_sync, the validator
  config's reads) and the verdicts leave the open block; any other reader of the state (an
  execution, a proposal, a sync commit, the stop) ends the stream first (voter.tl
  vt_sv_guard). A finalization that comes while it is open waits and commits once it ends
  (val_fin.tl node_finalized, node_fin_late), in order.

Safety: no notarize vote and no proposal before a complete, matching verify. The vote follows
node_verify's 1 as for any block; a streamed block's 1 needs every transaction run, the
channel 3 block byte-equal to the stream, the env equal to the header's and every root
matching, so it is the verdict the whole-block verify gives.

## The same-leader shortcut (TL_SLEAD=1)

A validator that just proposed view v's block n and is the leader of view v + 1 (its early
seed elected it; the shortcut waits in node_idle until that leader is known) builds n + 1 on
its own post-state of n at once, after n's proposal and notarize vote went out, and holds it;
node_propose(n, v + 1) answers with it. Such a height costs max(the build, n's notarization)
instead of their sum. The held block is a proposal like any other (xe's build, JOURNAL.cand
before any vote, its parts streamed as it builds), proposed only in its view on its parent:
any other proposal drops it (its parts aborted). Never near an epoch boundary or while a
streamed verify runs. The stats line adds " sl due/built/used/drop/fail".

## Tests (tests/xe/multi.sh, the Hand)

All on the hosted Hand (5 shared vCPUs: direction only), tests/xe/multi.sh's four STATE_FILES=xe
validators (in-memory state), every run's chain checks holding: the same digest at every height,
the same chain over the four RPCs, every transfer included, REF (a full validator) importing the
chain from genesis with every root checked.

| Run | What it shows |
|---|---|
| SVER=1 PER=0 (hot transfers only) | every validator verified the others' blocks from their streams: 83-106 streams each, all ok, no fall but 0-1 reused slots; the senders from the pool (1,085) or the workers' jobs (3,264 posted, 3,264 taken) |
| SVER=1 VAL_ENV=TL_SVER_PTX=16 | the same with blocks of 8.3 parts on average |
| SVER=1 (PER=2: protocol-nonce transfers mixed in) | a block with a general-segment transaction falls back (sv_why 3: not hot) and verifies whole; the stream's kernel run is taken back (svr_undo = svr_ab, 61-67 each), no cache drop |
| SVER=1 NEG=1 | the canary's wrong state root: each stream's finish does not match (sv_why 9), its block falls back and the whole verify refuses it (one XV code 27 and one X line per validator) |
| SVER_FAULT=1, 2, 3 (part 1 dropped, reordered, duplicated) | net/bparts.tl aborts the stream (sv_why 4) on every validator, the block verifies whole; 38-50 streams undone each, no cache drop |
| SVER_FAULT=4 (a byte of part 1's first transaction changed) | the kernel refuses it or the block differs (sv_why 3 or 8): whole verify |
| SVER_FAULT=5 (a wrong final digest) | the block differs from the stream (sv_why 8) on every stream: whole verify |
| SVER=1 with TL_SLEAD=1 | the shortcut built 3-10 blocks a validator on its own parent and every one was proposed (sl due/built/used equal, no drop or fail) |
| VERIFY=0 SVER=1 | no stream runs without xe's verify (TL_XE_VERIFY=0); the leaders still stream and every stream matched its block |
| switch off (plain, NEG=1) | unchanged |

Switch off, byte-identical: the offline builder's chain through xe's pipeline
(scripts/node-build/bench.sh XE_PIPE=1 XE=3 TXG=1 TS0=1796000000 ACCOUNTS=8000 PER=4 FEED=16000,
32,000 transactions in 3 blocks) is the same bytes (chain.hashes and chain.raw, cmp) built from the
base commit and from this branch, and each tree's xe validator imports it all_ok.

## Measured

One m4-metal-large (EPYC 9254, AMS), scripts/bench-box/ab.sh landed, N=3 interleaved, both arms
the same commit (bced237ef: this branch's receiver with the cache's undo; the commits after it end
the stream in place of two unreachable halts and add this note), 4 STATE_FILES=xe XE_COLD=disk3
validators on CPUs 0-31, blast on 32-47 at 60,000 offered, MIX "0 0 0 0 1" with FEE_TOKEN
0x20c0..00, genesis gas limit 1.7e9, ENV TL_XE=3 TL_XE_SRC=0 TL_PIPE=0 TL_D3_XE=1 VXLOG=1 TL_RX3=1,
arm b adding TL_SVER=1. All six runs conflicts=0 fail=0.

**Landed tx/s: 42,886 against 41,398 (-3.5%, 95% interval [-5,762, 2,787]: noise).** The box is
intake-bound (each validator's mempool process ~0.8-1.0 cores, the blast short of its rate), so
landed tx/s follows intake and the interval settles where a block holds what arrived meanwhile; the
per-height split is what the switch moves.

| run | landed tx/s | txs a block | interval | build | propagate | queued | verify | rest |
|---|---|---|---|---|---|---|---|---|
| a0 (off) | 42,500 | 6,796 | 159.4 | 62.6 | 19.2 | 11.4 | 37.5 | 23.0 |
| a1 (off) | 42,612 | 6,507 | 154.2 | 58.1 | 28.9 | 9.2 | 35.3 | 28.3 |
| a2 (off) | 43,545 | 5,309 | 121.8 | 47.4 | 11.4 | 8.2 | 33.8 | 24.6 |
| b0 (on) | 42,493 | 6,936 | 163.8 | 75.0 | 30.8 | 4.1 | 9.7 | 39.1 |
| b1 (on) | 41,532 | 5,416 | 130.3 | 62.3 | 16.0 | 5.6 | 8.5 | 40.4 |
| b2 (on) | 40,170 | 4,000 | 99.6 | 48.5 | 13.9 | 4.3 | 7.0 | 29.5 |

(ms, means over the window's heights, scripts/netbench/stages.py's critical path.)

- **The next leader's verify on the path falls ~5x**: 33.8-37.5 ms a block (5.7-5.9 us per verified
  transaction) to 7.0-9.7 ms (1.5-1.7 us/tx), its queued wait from 8-11 to 4-6 ms. That is the
  finish alone: 2,556-3,049 streams a run (four validators), 99.6-99.8% verified from their streams,
  every chunk run before node_verify (left 0), the finish 6.0-7.2 ms a block, the chunks 5.4 us/tx
  on the consensus thread between messages, every sender a hint (the pool's, or the workers' jobs
  posted as the parts came), no cache drop (every stream that ended had its kernel run taken back:
  svr_undo = svr_ab).
- **The leader's build gets slower**: xe's execution 4.7-5.1 us/tx off against 7.8-8.5 on (blocks
  of more than 1,000), every stage of it alike (prep, fills, kernel, writes, receipts, roots), while
  the parts themselves cost it 0.19-0.20 us/tx (sv_us). And rest (the vote and certificate rounds)
  grows 12-16 ms. Both look like the box's CPUs: with the switch on every validator also runs each
  peer block's execution and its sender jobs (four validators, their workers, mempool processes and
  r3 workers on 32 CPUs), which the whole-block verify left idle between blocks. Not measured
  further here.
- An earlier N=1 at 120,000 offered, before the undo (one stream that ended dropped the cache, and a
  dropped cache's ring and seen reads cost every later block ~2-5 us/tx on that validator) and
  before the senders came from the workers (x3_prep recovered ~70% on the thread, 11.6 us/tx a
  chunk), is why both exist.

**The shortcut (TL_SLEAD=1)**, one more pair on the same box, N=1, arm a TL_SVER=1, arm b
TL_SVER=1 TL_SLEAD=1: 39,778 against 40,899 landed tx/s (+2.8%, one pair: no verdict). Every block
the shortcut built was proposed in its view on its parent (sl due/built/used 53/53/53, 53/53/53,
68/68/68, 63/63/63, no drop or fail); interval 134.9 against 142.1 ms at 5,311 and 5,833
transactions a block (build 67.4 / 62.7, propagate 15.7 / 20.9, verify 8.4 / 9.2, rest 38.8 / 36.5).

On AWS (4 x c6id.8xlarge, ~31k-transaction blocks, not intake-bound) the A/B is
--tl.env TL_SVER=0 against --tl.env TL_SVER=1, and TL_SVER=1,TL_SLEAD=1 for the shortcut, with
--tl.rpc-ring 4294967296 on both arms.
