# Streamed verify on the next leader (TL_SVER) and the same-leader shortcut (TL_SLEAD)

Status: built and tested, 2026-12-02; TL_SVER off by default, TL_SLEAD on by default since
2026-12-09 (TL_SLEAD=0 turns it off; +1.6% on the lone xe validator at 300k, tmpfs, N=3:
[REAL_STATE.md](../REAL_STATE.md)). Code: the leader's stream in
src-tl/xe/xe_bp_glue.tl (xbp_*, called from xe_pipe.tl xg_propose1 and xe_x3.tl x3_hot) and
node/pr_bp.tl (pb_sver_conf); the receiver in node/val_glue.tl (vg_sv_*: the stream's state
and its pump, under "streamed verify (TL_SVER)"), node/voter.tl (vt_sv_*: the open block on
the parent, the hook guard, the finish, the deferred finalization), node/import.tl (imp_sv_env,
imp_sv_open, imp_sv_end: imp_execute1's prologue and epilogue for a streamed block),
src-tl/xe/xe_x3v.tl (xe_sv_begin, xe_sv_chunk, xe_sv_end, xe_sv_abort: the kernel in chunks)
and xe_x3.tl (x3_ring_need_at, x3_keys_at, x3_put_nonce_at, x3_pf_at: x3's per-block steps
over a range of positions); node/val_fin.tl (node_finalized waits while a streamed block is
open); the shortcut in node/val_glue.tl (vg_sl_*). Tests: tests/xe/multi.sh SVER=1,
SVER_FAULT=1..5, NEG=1 with SVER=1, VAL_ENV with TL_SLEAD=1.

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
  header's (import.tl imp_sv_end), xe's cache following the block (xe_sv_close). With
  TL_SV_VTRE=1 (on in scripts/netbench/n4.sh) the transactions root's worker (TL_VTR) gets the
  block at the stream's final part, once its block is in a slot (the parts' skeleton), not at
  node_verify, and no hashes when the skeleton kept them: n4 at 300k, finish 11.6 -> 6.2 ms,
  231.4k -> 238.1k tx/s (6 pairs). With TL_SV_RDIRECT=1 (on in n4.sh) a chunk's receipts
  are encoded straight into xe_seal.tl's receipts region (xsl_ldput) rather than into the
  open receipts trie and copied there (xsl_lput); the trie stays empty and the helper's root
  is the only one: 242.6k -> 248.4k tx/s (6 pairs). Verified,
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

## The same-leader shortcut (TL_SLEAD, on by default)

A validator that just proposed view v's block n and is the leader of view v + 1 (its early
seed elected it; the shortcut waits in node_idle until that leader is known) builds n + 1 on
its own post-state of n at once, after n's proposal and notarize vote went out, and holds it;
node_propose(n, v + 1) answers with it. Such a height costs max(the build, n's notarization)
instead of their sum. The held block is a proposal like any other (xe's build, JOURNAL.cand
before any vote, its parts streamed as it builds), proposed only in its view on its parent:
any other proposal drops it (its parts aborted). Never near an epoch boundary or while a
streamed verify runs. The stats line adds " sl due/built/used/drop/fail".

TL_VLEAD=1 (off by default; on in scripts/netbench/n4.sh) takes the shortcut on a follower
too: when node_verify accepts a peer's block n and this validator leads v + 1, it builds and
holds n + 1 on n's post-state at once, under the same rules (proposed only in v + 1 on that
parent, else dropped). TL_VLEAD_MIN=<n> drops a verdict-time build of fewer than n
transactions unsent so the proposal builds normally. n4 at 300k, 6 pairs: +0.9% with
TL_VLEAD_MIN=16000 (230.9k -> 233.0k tx/s), a loss without it.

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
