# Admission sharded by sender (W2, design, 2026-11-27)

Status: v1 built behind TL_ADM_SHARDS (default 1), measured, not landed: it does not win (below). Code on
branch wip/w2-shards. Owner: W2 (node/spv.tl, val_rpc.tl except vr_hold_tick, rpc_pool.tl,
adm_fast.tl, rpc_state_disk3.tl, state_disk3_pfb.tl's d3pf_admit*). W4 owns the front workers
(rpc_fw.tl, rfr_*) and selection. W1 owns store/v3_rt.tl and state_disk3*.tl.

## Why

Measured on m4-metal-large FRA, EPYC 9254 at 4.15 GHz, shipped bundle (non-pipelined, TL_D3_STX=1),
bloat10gf, 4 txgen pipes (docs/engine/disk3_profile.md method):

| Load | Offered cold | Included cold / warm | Mempool process busy |
|---|---|---|---|
| 150k, --max-pending 0 | 25,439 | 24,249 / 24,685 | 72-92% |
| 150k, TL_RPC_HOLD=0 | 31,212 | 28,486 / 28,533 | 100-112% |

The RPC hold caps today's rate: it is held 28% of the time. W4 is fixing vr_hold_tick. With the hold
off, the next cap is the single mempool process at about 29k.

The mempool process's CPU at saturation (perf, 30 s):

| Work | Share |
|---|---|
| state reads through the v2 view (d3r_cslot -> sd2r_slot: record-table misses) | 22.7% |
| admission prefetch (d3pf_aflush: key derivation, side table) | 23.2% |
| keccak | 12.4% |
| v2 view advance after stager adoptions (union rebuild, index reload) | 10.8% |
| pool maintenance per committed block (spv_take_block -> rpc_after_block) | 10.0% |
| decode | ~5% |

## Design

- **Dispatch.** The mempool process becomes the dispatcher.
  - For each front-worker ring entry, in ring order, it reads the recovered sender (flag bit 1, the
    sender at +48) and queues the entry's index to shard hash(sender) % K.
  - Shards answer in place (+72...), since the ring is shared and mapped before the forks.
  - The dispatcher advances the worker's done word (+64) over contiguously answered entries only, so
    the worker side and per-connection answer order are unchanged.
  - An entry with no recovered sender goes to shard 0. It recovers the sender and forwards the entry
    to the owning shard if that is another one (a queue per producer).
  - Gossip and devp2p transactions take the same path.
- **Shards.** There are K processes forked from the mempool process after its front workers. Each
  keeps its own pool (rpc_pool.tl) for its senders, so a sender's nonce order stays in one process.
  Each posts to its own ready ring; spv_pump in the consensus process drains the K rings round-robin
  (the one merge point).
- **Caps.** The pool caps (50k) and the hold count are split over the shards and summed in shared
  words.
- **Committed state.** Every shard reads the record table through v3_rt's forked-reader protocol, as
  the mempool process does now, with its own private overlay for pending blocks.
- **Per-block maintenance.** The consensus process already knows each included transaction's hash and
  sender. It posts (hash, sender) per committed block, and the dispatcher splits that list per shard.
  No shard decodes or hashes the block again; today rpc_after_block does both.
- **Record-table misses (the 22.7% + 10.8%).** This is the lead's point: K shards must not each keep a
  v2 view and pay its advance. Options:
  1. One miss server, the dispatcher: it holds the only v2 view and answers shards' misses through a
     shared request ring, batched per shard admission slice. Shards hold no v2 view.
  2. Misses resolved ahead into the record table or its side table (W1's v3p side table, which
     admission's prefetch already fills): a shard's miss becomes a side-table hit.
  - Option 2 removes the v2 view from admission altogether but needs W1. Option 1 is local to W2.
    The plan is to start with 1, measure the miss rate per shard, and take 2 with W1 if it is high.
- **Other RPC reads** (nonce "pending", getTransactionByHash on pooled transactions, txpool_*) go to
  the sender's shard, or to every shard for a hash, through the dispatcher.

## A/B

K = 1 (today) against K = 2 and 4, load.sh at 50k and 150k offered, TL_RPC_HOLD=0 on both arms until
W4's hold fix lands, N=3 interleaved.

## Built (v1, TL_ADM_SHARDS)

What landed differs from the design above where the lead, W1 and W4 agreed it should (node/spv.tl's
header has the protocol):

- **Switch.** TL_ADM_SHARDS=K (default 1: exactly the old mempool process). Only disk3 honours it:
  its store open reserves one more v2 reader slot per shard (store/state.tl st_rsx; node/state_disk3.tl
  is W1's, changed only there and in d3_rd's slot pick), and node/spv.tl starts as many shards as
  slots were reserved (at most 15).
- **Dispatcher.** The mempool process takes the front workers' calls off their rings in ring order
  (a private cursor per worker, in vr_fr_drain's place), reads each one's cold keys ahead
  (node/val_rpc.tl vr_fr_pf: the decode and d3pf_admit that rpc_acct_known did; rpc_admit_flush still
  runs in its loop, so it stays the only writer of v3p's side table) and queues (worker, position) to
  shard hash(sender) % K, the sender being the one the worker recovered (entry flag 1, +48), else
  shard 0. Shards post (worker, position) back once answered; the dispatcher marks them and moves each
  worker's done word (+64) only over calls answered in order, then wakes the worker. rpc_fw.tl is
  unchanged.
- **Shards.** Forked by the mempool process after its front and recovery workers, each a forked
  reader of the record table over its own slot (st_shard picks it; a shard re-claims the reader even
  though it forked from a reading process). A shard admits with vr_fr_one into its own pool, never
  reads ahead (rpc_acct_known skips d3pf_admit with st_shard set), and hands what turns pending to the
  consensus process on its own part of the ready ring (spv_rdy split in 2^spv_rsh parts: the
  dispatcher's 0, shard i's i + 1). spv_pump drains the parts in turn, up to 32 records each.
- **Committed blocks.** The dispatcher still applies op 6 (spv_take_block); it also copies the record
  to every shard's block ring, and each shard applies it to its own pool. Each shard therefore pays
  the whole per-block maintenance (rpc_after_block decodes and hashes the block) and keeps its own
  copy of the RPC's block store.
- **Hold.** Each shard publishes its pool's pending count (spv_ctl + SPV_C_SHW + 64 i); the dispatcher
  sums them into spv_shp, which vr_hold_tick adds to its own pool's count (a one-line change in W5's
  vr_hold_tick, through a variable, so the RPC-only builds that link no spv.tl still build).
- **Rings.** Calls, answers and blocks per shard in one shared mapping (spv_shm: 4 + 4 + 64 MiB per
  shard), their cursors in spv_ctl beyond 1024 (64 bytes per shard). spv_cp, spv_rput and spv_rget
  are checked now (in val_rpc.tl, @total), which paid for the two new forwarders.

Known v1 limits (why the default stays 1):

- Gossip and devp2p transactions are admitted by the dispatcher's own pool, not the sender's shard.
- RPC reads of the pool (nonce "pending", a pooled transaction by hash, txpool_*) see only the
  dispatcher's pool.
- A call whose sender the worker did not recover goes to shard 0, so that sender's later calls with
  a recovered sender may land in another shard (nonce order across the two is not kept).
- The pool caps (TL_POOL_PENDING and the rest) are per shard, not split; the hold counts the sum.
- Each shard repeats per-block maintenance and the block store (memory: one RPC block store per
  shard).

Test: STEPS=5 EXP=0 VAL_STATE=disk3 bash tests/node/pipe_devnet/run.sh (a lone disk3 validator with
K = 1, 2 and 4, 3,000 transfers over eth_sendRawTransaction from four connections and 60 corrupted
copies: every answer alike, every transfer included, the chain verified by the full node).

## Measured (v1, wip/w2-shards c1f21f5d on 17a764c7)

Two m4-metal-large FRA boxes (EPYC 9254, 4.15 GHz loaded, governor performance), one per offered
rate, the same disk3 bundle (pack.sh of that commit), bloat10gf, CPUS=0-7, MEM_CAP=24G, COLD=1,
DURATION=60, TXGEN_PIPES=4, the harness's defaults (TL_RPC_HOLD=110000, TL_POOL_PENDING=120000,
TL_V3_PF=1), K = 1, 2, 4 interleaved, N=3. Included tx/s (storage load_cold.tps / load_warm.tps);
OOM = the node SIGKILLed (exit 137) by the cgroup in the warm phase.

| Offered | K | cold tx/s (r1, r2, r3) | median | warm tx/s (r1, r2, r3) | median | offered cold (median) | node exit |
|---|---|---|---|---|---|---|---|
| 50k | 1 | 28,282, 27,935, 27,926 | 27,935 | 27,957, 27,914, 28,199 | 27,957 | 29,191 | -/-/- |
| 50k | 2 | 27,556, 27,952, 27,694 | 27,694 | 26,779, OOM, 26,803 | 26,791 | 28,883 | -/137/- |
| 50k | 4 | 26,314, 26,262, 26,303 | 26,303 | OOM, OOM, OOM | - | 27,517 | 137/137/137 |
| 150k, --max-pending 0 | 1 | 28,974, 28,888, 28,795 | 28,888 | 29,019, 28,896, 28,681 | 28,896 | 30,933 | -/-/- |
| 150k, --max-pending 0 | 2 | 32,064, 22,208, 31,822 | 31,822 | 3,487, 3,363, 3,280 | 3,363 | 33,906 | -/-/- |
| 150k, --max-pending 0 | 4 | 6,175, 5,656, 10,325 | 6,175 | 3,467, 3,472, 3,206 | 3,467 | 15,756 | -/-/- |

K>1 does not win: at 50k it is 1-6% slower cold and OOMs warm; at 150k K=2 is +10% cold in two of
three runs (the consensus process is the next cap there: 92% busy at 32k) but warm collapses to
~3,400 tx/s, and K=4 collapses from the start.

CPU (psamp.py, busiest 30 s, % of one core): K=1 mempool 81-82%, consensus 80-83%. K=2 dispatcher
68-70%, its two shards 76-79% together, consensus 80-92%. The dispatcher keeps most of the work by
design: perf of the K=1 mempool process while sending (150k) has pl_admit at 66% (35% of it the
v2-view slot reads), the read-ahead flush (d3pf_aflush) 23%, rpc_acct_known's d3pf_admit 20% and
rpc_after_block 10%; with K>1 the flush, the admit-side read-ahead, the decode and the whole block
maintenance stay in the dispatcher (~55-60% of the old per-tx cost), and each shard adds its own
view advance and block maintenance.

Why warm collapses (K=2 at 150k): admission now outruns the builder, so the shards' pools fill to
the hold (spv_shp at 110k held 60 of the warm phase's ~63 s); the builder's mempool refuses as full
(160k), 235k expiring-nonce transactions expire while held, and every refusal changes SPV_C_LOST, so
each shard re-offers its whole pending subpool after every block (take 4.69M vs add 2.72M records in
the consensus process). And memory: each shard has its own v2 view and union (read_b_per_tx goes
from ~160 to 2,600-8,600 warm), RPC block store and pool, so K=2 and K=4 reach MEM_CAP=24G (the
cgroup peak sits at the cap in every arm; K=4 OOMs in every warm phase).

Side arms (same boxes, not interleaved with the table): TL_RPC_HOLD=40000 at 150k, K=1 27,053 /
27,836, K=2 25,956 / 25,084 (warm no longer collapses, but K=2 still loses); prefetch off
(TL_V3_PF=0 TL_V3_PF_BLK=1) at 150k, K=1 29,934 / 31,455 cold/warm with 67k offered (the mempool
process no longer caps), K=2 5,389 / 5,820.

Next (the lead, Nov 28): shards must not each keep a v2 view: read committed state through v3_rt's
forked readers, keep only the pending overlay, and send misses to the dispatcher's one v2 view (a
batched request ring) or through the side table it fills; and the per-shard pool caps and re-offers
need splitting so the pools cannot outgrow the builder. Not built.
