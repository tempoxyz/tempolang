# EXEC_ENGINE: the xe in-memory execution engine

Status: in progress (2026-11-28). The xe engine (src-tl/xe/, STATE_FILES=xe) targets 100,000+ landed tx/s in memory on one node (bench box m4-metal-large, EPYC 9254, node on CPUS=0-7), state roots identical to the reference. At 100k tx/s on 8 cores the budget is ~80 us of CPU per transaction in total and at most 10 us per transaction on any serial stage. Each lane writes its own section; numbers come only from bench boxes, N >= 3, with the commit they ran on.

## The workload xe is measured on (IFACE)

Two loads, both through scripts/storage/load.sh against the same bloat datasets as the reference (bloat10gf, then bloat75gf):

- **tip20** (txgen's tip20 preset, both phases): the hot shape alone, a 0x76 transfer of pathUSD or AlphaUSD on an expiring nonce. This is the throughput axis the kernel targets.
- **public-mix** (txgen's realistic preset, `PRESET=public-mix PHASES=cold`, one pipeline): the realistic mix. Its gas shares come from mixw.py's count weights, since tempolang's RPC has no eth_simulateV1. Its setup deploys vault and zone-portal fixtures, so it runs once per node.

Measured composition of public-mix (bench box, bloat10gf, 50k offered, a3b1e341, both arms; docs/REAL_STATE.md 27d669bc):

| Template | % of txs | % of gas | xe tier |
|---|---|---|---|
| transfer (TIP-20 transfer) | 35.5 | 26 | hot shape |
| transfer_memo (transferWithMemo) | 55.5 | 43 | hot shape once the memo form lands (SCHED, ADMIT) |
| mint | 1.3 | 1 | general, footprint depth 0 |
| mpp_open_only (MPP channel open) | 3.7 | 14.3 | general, footprint scheduling |
| zone_deposit | 2.3 | 7 | general, footprint scheduling |
| zone_withdraw | 0.4 | 1.9 | general, footprint scheduling |
| vault_deposit | 0.7 | 4.5 | general, footprint scheduling |
| vault_withdraw | 0.5 | 2.6 | general, footprint scheduling |
| **total** | 100 | 100 (82.5k gas/tx) | ~91% of txs hot |

Included tx/s on that run: Rust 1.19.0 4,875 / 4,600, disk3 5,218 / 5,209. Both arms are capped by txgen's default --max-pending, so the next row runs --max-pending 0.

About 2.3% of transfers reverted in both arms. That was a harness artifact, not a property of the mix. load.sh gave txgen the dump's file size as --bloat-mib, and txgen sizes its existing-recipients pool from that. The file also holds the filled 3M-entry nonce ring (366 MiB) and chunk headers, so ~3.5% of recipients lay past the dump's holders at zero balances. Their 0 -> x TIP-1060 credit (245,000 gas) pushed plain transfers to the 300,000 gas limit and memo transfers past it: 3.5% of recipients x 61% memo share = ~2.1% of transfers, plus the extra gas in the 82.5k/tx. load.sh now derives --bloat-mib from the dump's holder count. Runs before that fix overstate gas per tx and include those reverts; reruns after it should show ~0 transfer reverts.

## 1. Where 100k is won: the per-transaction cost model (SCHED)

Status: v0, 2026-11-28. Every measured row cites the benchmark and the commit it ran on; rows marked *(target)* are budgets, not measurements. Box: m4-metal-large (EPYC 9254, CPUs 0-5 share one L3/CCD, 6-11 the next), governor performance, 4.04 GHz all-core on CPUs 0-7 under load (scripts/engine/hwinfo.sh plus memlat's clock check), 1,536 reserved 2 MiB hugepages, shmem THP off, main e65bdd2, N=3 interleaved, medians.

**Main finding.** The whole hot-shape kernel (TIP-20 transfer + fee + expiring nonce, every check and write, on struct-of-arrays state) costs **103 ns per transaction on one core** at 20,000 accounts and 127 ns at 1,000,000 (xe_kern.sh, prefetch 8, hugetlb; 1,009 instructions/tx by ALLOC's perf count). That is 1.3% of one core at 100k tx/s and ~50x under the 5 us execution budget of docs/ENGINE.md section 4. So the serial execution kernel is not where 100k is won: the time is in what surrounds it (intake and admission, today ~58 us/tx; the state root, ~5 us/tx of worker CPU; getting values into and out of the kernel's columns; receipts and seal), and the design job is to keep those off the serial chain and cut their CPU, not to parallelize execution.

| Stage | Where | CPU us/tx | Serial us/tx | Basis |
|---|---|---|---|---|
| HTTP, JSON, hex, RLP decode, hashes (front workers) | xe_fw_* (ADMIT) | today 40 (13 of it system time); **10 (target)** | 0 | docs/engine/xe_intake.md 1a, in-memory node at 150k offered, main 8e72567f |
| Sender recovery, 8-lane IFMA batch | front workers | 7.1 | 0 | measured, batch 256 (docs/ENGINE.md 8); one per tx, never again downstream |
| Admission: dedup, seen, fee and conservative balance check, index lookups | xe_adm_* (ADMIT) | today 9.5 (mempool process); **1.5 (target)** | 0 | xe_intake.md 1a; account index lookup 19 ns pf16 at 1M accounts (32 B cells, ALLOC); seen op 45-64 ns; balance column RMW 14-17 ns (table 2) |
| Leader: pop refs, intern kids | xe_sel_*, xk_intern | **0.06 + 0.3 (target)** | same | lead's budgets; key-table probe ~20-30 ns prefetched (table 2) |
| **Execution kernel** | xe_kern.tl xe_tx | **0.103 (20k accounts) / 0.127 (1M)** | same (or sharded, section 3) | **xe_kern.sh, e65bdd2, table 3** |
| Keccak still needed per tx | intake (replay hash), L (seen slot key) | 0.063 for the seen slot key | 0.063 | xe_kern.sh keccak set=seen way=8; the other slot keys are per account (cached) or per ring position (hashed ahead) |
| Write-set emit (one 40 B entry per final key) | shards, L | ~0.05 | ~0.05 | ~6 keys/tx at the 40-instruction budget; SPSC record handoff 8.5 ns within a CCD (table 4) |
| State root (r3, streamed, deferred) | r3 workers | 4.7-5.6 | 0 | docs/engine/r3.md: R=8, 40k tx per 400 ms block, worker CPU without bloat / 10 GiB / 100 GiB shapes |
| Receipts, bloom, receipts root, tx root, seal | sealer (xe_seal_*) | today ~0.9 on the box; **0.8 (target)** | 0 | docs/engine/exec_iface.md "Receipts, bloom and roots" (~2.6-2.9 on a Hand, ~0.9 on the box) |
| Finalize, consensus, broadcast | L, consensus | **~1.5 (target)** | ~1.5 | docs/engine/budgets.md targets (finalize 1, broadcast 0.2, consensus ~0.3-0.8) |
| Handoffs between pinned processes | rings, barriers (TPC) | ~0.1 | ~0 | 64 B records: 8.5 ns within a CCD, 35 ns across (B >= 64); an 8-process barrier 0.57 us per block (table 4) |
| **Total** | | **~28 (target)**; ~87 today | **~2 (target)** | |

At ~28 us/tx the node needs 2.8 of its 8 cores at 100k tx/s; the serial chain of ~2 us/tx caps the leader near 500k tx/s. Measured today, the two items that break 100k are both outside execution: **intake + admission (~58 us/tx, must reach ~12)** and the per-block serial path of the current node (select, execute through the generic store, root, seal, finalize: ~28 us/tx on the validator thread, xe_intake.md 1a), which xe replaces by gather -> kernel -> write set with roots on r3's workers.

**X-M1 (measured, main 6bab3e5, bench box, N=3):** the kernel inside the offline builder (gather the run's values from the node state into the kernel's columns, run xe_tx, write each final value back once) takes the builder's exec window from 5.34 to **1.64 us/tx** on txgen's tip20 shape (3.26x; gather 0.68, kernel 0.17, write-back 0.20, the rest the import's loop and receipts), with chains byte-identical to the serial builder (docs/REAL_STATE.md "xe X-M1", docs/engine/xe_m1.md). In the node, gather moves to admission and the cold tier, write-back to the write set (xe_st.tl) streamed to r3 and the store, so L keeps the kernel's ~0.1-0.2 us/tx.

**End to end (measured, bench box, MEM_CAP=32G diagnostic):** with the kernel in the node, txgen tip20 at 150k offered lands 39.9-40.2k tx/s with TL_XE=1 and 43.8-44.7k with TL_XE=3 (main c1eaf09, r3 off, N=3, load.sh), and ~52.7k / ~55.9k with r3 roots (354a3559, N=2, node P lines), against the in-memory full node's 31.8-32.2k (40.1-40.7k with r3). 99.9% of transactions run on the kernel under TL_XE=3; L's exec window is then 7.5 us/tx including the root wait, of which the kernel is ~0.2: the rest (the per-block seam into imp_execute, receipts, the r3 wait, select, seal, finalize) is the next target (docs/REAL_STATE.md "xe e2e").

**L's split under TL_XE=3 + r3 (measured, bench box, N=3 interleaved, 2026-11-29):** per landed tx at ~59k tx/s (~18k txs a block), L's exec window is 5.33 us: records 0.79, fill 0.04, kernel and keys 0.38, emit 1.54 (state-table inserts; receipts 0.26), the seam's per-block rest 0.02 (~0.4 ms a block: skipping imp_execute for an empty general segment would save at most that), roots 2.56 (receipts root ~0.7, r3's stream and wait ~1.8); around it feed 0.25, seal 1.19, finalize 1.20, broadcast 0.12, and consensus, poll and intake on the same thread (~1.9 of its 8.7 us/tx of CPU). L is ~50% busy at this load: intake, not L, bounds landed tx/s. Streaming the hot segment's records to r3 as they are written (ba4fcf3) takes the exec window to **4.49** (roots 1.50, r3 wait 0.78) and the build window from 6.85 to 6.02 us/tx, CPU unchanged. Toward ~5 us/tx in all: emit's inserts, keccak (17% of L's CPU), the r3 wait, seal and finalize's second decode (docs/REAL_STATE.md "xe leader (L) split"). Prefetching the slot-table cells of the nonce slots L reads and writes (the ring fill and emit: st_ps was ~15% of L's CPU, nearly all of it the first cell's load), and hashing each ring slot key once, took emit from 1.68 to 1.40 us/tx, the ring and seen fill from 0.99 to 0.81 and the exec window from 5.38 to **4.82** (bench box, N=3 against N=5 base runs on 4f41a7f): L's CPU 9.02 -> 8.58 us/tx (docs/REAL_STATE.md "xe leader (L): emit and the ring fill prefetch").

**Admission's account indexes as the kernel's (measured, bench box, N=3 interleaved, main fe2081d, 2026-11-29):** with xe's intake (TL_XE_SRC=1) the kernel's per-account columns, x3's account cache and xi's per-account records are indexed by admission's account index (xe_aix.tl) and its token ids are admission's columns (xe_adm_tcol), so x3_prep keeps an admitted record's indexes and columns instead of mapping them through xi's own index (two xi_get probes and two xi_tokid scans a transaction; xe_idx.tl xi_ax). At MEM_CAP=24G: records prep 0.134 -> **0.061 us/tx**, 271 -> 109 instructions a transaction in x3_prep, x3's fill 0.756 -> 0.634, L's CPU 7.45 -> **7.31 us/tx**, landed tx/s unchanged (49.6-49.8k, P lines). xi's own index stays for the v0 feed and the offline builder (docs/REAL_STATE.md "Admission's account indexes as the kernel's"). Under TL_XE_SRC=1 TL_XE=3, main's first hot block fails REF (E_GAS_SUM: the head's facts are published before the gas table is set) and the RPC gives the hot segment's senders as zero; both are open (same section).

**The block store off L (measured, bench box, N=3 interleaved, main 88e77ad, 2026-11-29):** TL_BS_W=1 forks a block store writer (net/bstore.tl bs_wstart): L only copies each finalized block once into a shared ring (8 bytes at a time) and indexes it; the writer sums and writes it. rv_store's copy is word-sized too. L's CPU 9.03-9.20 -> **8.16-8.20 us/tx** (-0.94), bs_* + rv_store 9.6-9.9% -> 0.4-0.6% of L's samples, the writer 0.36-0.38 us/tx in its own process; landed tx/s unchanged (58.4-59.1k). Default off until disk3's state commit waits on the writer (docs/REAL_STATE.md).

**The ring slots' record handles (measured, bench box, N=3 interleaved, main 87be2ba, 2026-11-29):** with the ring full of earlier hashes each hot transaction reads three nonce values through the node state (its slot, the evicted hash's seen entry, its own seen entry) and writes three. Each ring slot now keeps its record and its hash's seen record as handles (x3_hdl), so emit's slot and evicted-entry writes find their records without a probe; the evicted entries' reads are prefetched, the slots' hashes' kernel cells prefetched as the slots are read, the big table alone prefetched for keys expected there, and the evicted hash's seen key hashed once. Per landed tx: ring and seen fill 0.80 -> 0.65, kernel and keys 0.31 -> 0.26, emit 1.39 -> 1.19 (receipts 0.30), L's exec window 4.73 -> **4.29**, build window 5.64 -> 5.22, L's CPU 6.99 -> **6.58 us/tx** (psamp, perf attached in both arms). L's split now: feed 0.15, records 0.60, ring+seen fill 0.65, cold fills 0.05, kernel+keys 0.26, emit 1.19, roots 1.43-1.53 (r3 wait ~0.8), seal 0.75. Records admitted by xe's intake (TL_XE_SRC=1) skip x3_prep's walk, recovery and hashes (their front worker's): at the scoreboard's MEM_CAP=24G with TL_XE_SRC=1 (630a535 vs 219a75d, N=3) records prep 0.58 -> 0.13, emit 0.80 -> 0.69 (no copy-on-write faults without the mempool process), exec window 5.46 -> 4.78, L's CPU 8.16 -> **7.46 us/tx**, landed tx/s 47,954 -> 49,424 (P lines); there the roots (3.1, r3's wait 2.4-2.5) are L's largest exec item. Left in fill and emit: the lines each transaction touches (the prefetches now wait on misses in flight) and copy-on-write faults once the TL_NOCOW overlay's 2M entries are used (~35 s into a run), which go with the mempool process (docs/REAL_STATE.md "the ring slots' record handles").

## 2. The execution kernel (SCHED)

Code: [src-tl/xe/xe_kern.tl](../src-tl/xe/xe_kern.tl) (checked: every function @total, no @trusted), its shape and semantics in [docs/engine/xe_kernel_shape.md](engine/xe_kernel_shape.md), bench and check in src-tl/xe/drivers/xe_kernbench.tl and scripts/engine/xe_kern.sh, CI check tests/xe_kern (13 groups, ~40 assertions, four mutants caught: a gas constant, the backward-shift delete, the pointer wrap, the fee debit before the transfer check).

One admitted transaction runs every check first, reading only, and writes only once its outcome is known, so a rejected or general-path transaction leaves the state untouched. No allocation, no hashing: every slot is a cell found by an account index, a token column or the replay hash. Writes: 8 distinct slots per transaction when the transfer token is the fee token, 9 otherwise; the fee manager's balance, collected_fees and ring_ptr coalesce to one write per block (xe_close).

**Table 3: the kernel on one core** (xe_kern.sh, CPU 2, 1,000,000 transactions, ring full so every tx evicts, hugetlb state, e65bdd2, N=3, ns/tx median (range)):

| accounts | pf 0 | pf 4 | pf 8 | pf 16 | pf 32 |
|---|---|---|---|---|---|
| 20,000 | 211.8 (211.1-212.2) | 102.8 (102.6-103.1) | **102.8 (102.7-102.8)** | 104.1 | 104.4 |
| 1,000,000 | 257.7 (256.7-262.7) | 125.0 (124.9-126.0) | **126.7 (126.6-127.9)** | 126.7 | 127.8 |

Parts at pf 8 (differences of medians, switching parts off): 20,000 accounts: record stream and loop 28.3, fee 6.4, transfer 9.5, **expiring nonce 56.7**; 1,000,000: 49.5, 0.1, 10.8, 52.7. The nonce is the largest part: two random seen-table cells per transaction (the new hash, the evicted one). ALLOC measured 8-byte seen cells with the expiry moved to a ring-parallel column at 45.5 ns per nonce operation against 64.0 today (section "Allocation and layout"); that change is in xe_kern.tl since 38f6267: **94.5 ns/tx at 20,000 accounts (was 102.5) and 115.2 at 1,000,000 (was 125.4)**, pf 8, -8% (bench box, the two trees interleaved N=3 on CPU 2, ranges 94.35-94.49 / 115.09-116.12 against 102.37-102.95 / 123.76-125.56; the expected -18 ns/tx was ALLOC's single-op microbenchmark).

Keccak of slot keys per transaction (xe_kern.sh, one core, one at a time / keccak256_many 8-way): the five 64-byte storage keys a transaction touches 990 / 316 ns; the one that cannot be cached or hashed ahead (the new seen slot) 198 / **63** ns; the six secure-trie paths of the written slots 1,189 / 378 ns (r3's workers, not the leader).

Budgets: xe_tx 1,100 instructions/tx (measured 1,009), ~110 ns/tx at pf 8; xe_close per block O(tokens). The lead's starting budget of 2,000 instructions/tx is loose by 2x. Proven (@insns, no @cost, src-tl/xe/xe_kern.tl): the seen probes xe_tx runs read at most XE_SK = 32 cells (@insns xe_seen_kfind 2,300, xe_seen_kput 2,400, xe_seen_kdel 1,600: the node build's bounds at 644dd582, 2,271, 2,380 and 1,570, rounded up; 3,298, 4,038 and 2,276 before 13034ada's codegen), and a probe that reaches 32 cells (about one transaction in 3.6 million at the table's load of 0.36) is finished exactly off the budgeted path by xe_tx1 (counted in the misc word XM_SRUN), so xe_tx's static bound covers every transaction it runs: @insns(9600) on xe_tx (static bound 6,617 in the kernel bench, 9,567 in the node build at 644dd582; 13,307 / 14,675 before 13034ada; measured 1,005 instructions/tx, xe_cg parts=7 less parts=0).

**Codegen A/B** (bench box, CPU 2, the two trees interleaved round by round, N=3 rounds, pf 8, hugetlb): compiler lane 2's general codegen (098cae75) against 1399054: kernel 101.4-101.5 vs 103.8 ns/tx at 20,000 accounts (-2.2%), 122.2-123.1 vs 124.3-124.5 at 1,000,000 (-1.5%); account-index probe and balance-column benchmarks unchanged within 1%. Lane 3's instruction selection (13034ada) reports a further -15.6% / -18.8% (its own box run, N=8); re-baseline on 13034ada or later.

## 3. Parallel scheduling (SCHED)

Design: the leader orders a block as [parallel segment][serial segment]. Each shard (a pinned process forked once at startup) owns a contiguous range of account indices. Phase A: every shard runs its own senders' hot transactions in block order against the committed balance less its own earlier debits, ignoring same-block credits (fee payer == sender == transfer source, so every debit of an account is its own transaction's). Phase B: credits are commutative deltas merged by the recipient's owner shard; the expiring-nonce ring slot of position j is ring_ptr + j (known ahead), seen evictions are applied before inserts by the hash's owner; fees are a sum, cumulative gas a prefix sum, the bloom an OR. The conservative check and why the result equals sequential execution byte for byte are in [docs/engine/xe_parallel.md](engine/xe_parallel.md) (IFACE), with the property test (src-tl/xe/xe_ref.tl, src-tl/tests/xe_prop: 2,000 adversarial blocks x K in {1,2,3,8}, 500k in the heavy run). It found that the debit rule alone is not enough: the zero-balance rule (TIP-1060 credits change gas when a balance reaches or leaves 0), three in-segment nonce exclusions and the evictions-before-inserts order are all needed, each shown by a mutant.

Entry points (src-tl/xe/xe_par.tl, X-M2, in progress): xe_ser_block(slab, ns, refs, n, res, ws, out_digest) and xe_par_block(slab, ns, refs, n, res, ws, out_digest) -> 0, or 1 + the index of the first flagged transaction (the builder defers it; a verifier runs the block serially). A block is n u32 refs into admission's pool slab of decoded records (XR, src-tl/xe/xe_rec.tl), read in place; each position's status | gas << 8 goes to its 8-byte result cell in res.

**Why shard at all, given table 3.** At 103-127 ns/tx the serial kernel alone runs ~8M tx/s: for the hot shape, sharding execution buys nothing at 100k and costs handoffs (table 4). xe_par_block is kept for (1) transactions heavier than the hot shape (general TIP-20 and contract calls with exact footprints from the compiler's per-op read/write sets, where execution is microseconds, not nanoseconds), and (2) keeping each shard's columns in its own CCD's cache when the account set outgrows one L3. X-M2 reports P=8 against serial on the same blocks; if parallel loses on the hot shape, the leader runs the hot segment serially and shards only heavy segments.

**Table 4: handoffs between pinned processes** (xe_sys.sh, tl0 / C floor, 64-byte records, ns; e65bdd2, N=3; TPC owns this layer and its write-up, docs/engine/xe_topo.md):

| | same CCD (CPUs 0, 1) | across CCDs (0, 6) |
|---|---|---|
| SPSC stream, per record, batch 1 / 16 / 64 / 256 | 20.0 / 9.6 / 8.65 / 8.48 (C 17.2 / 7.1 / 6.7 / 6.8) | 106.8 / 37.2 / 34.8 / 34.6 (C 91 / 29 / 27 / 27) |
| ping-pong round trip, batch 1 / 256 | 113 ns / 3.76 us | 455 ns / 11.05 us |
| barrier over P processes, spin, P = 2 / 4 / 8 (0-7) | 46.5 / 138 / 569 ns (C 48.8 / 138 / 579) | |
| the same, futex after a 20,000-tick spin | 58 / 173 / 816 ns, 0.01 sleeps per 1,000 | |

Cross-CCD records cost ~4x same-CCD ones, so credit traffic between shards stays within a CCD where it can and is batched per block; two barriers per 20,000-transaction block cost ~0.06 ns/tx.

**Codegen gap (for the compiler swarm).** tl0 against the C floor on the same algorithms (xe_sys.sh): memory-bound loops are within 1.1-1.7x (probe dependent 81 vs 76 ns, prefetched 19.3 vs 11.1 at 1M accounts; balance RMW uniform over 16M pf 8 63 vs 27), compute-bound ones ~3x (balance RMW over 20,000 hot accounts, pf 8: 14.3 vs 4.4 ns; the checked accessors' bounds tests on every load and store). Page faults: 2.19 us per 4 KiB first touch of shared memory, 9 ns after MADV_POPULATE_WRITE, 135 ns per 4 KiB equivalent on hugetlb.

## Allocation and layout

Code: [src-tl/xe/xe_mem.tl](../src-tl/xe/xe_mem.tl) (the startup allocator and the fault meter), [src-tl/xe/xe_sys.tl](../src-tl/xe/xe_sys.tl) (the mmap, hugetlb, populate, mlock, mbind and fault-counter leaves). Test: src-tl/tests/xe_mem.tl (GROUP=xe). Benchmarks: scripts/engine/xe_mem.sh (fault test, seen-table layout, the kernel's lines per transaction under perf), scripts/engine/xe_mem_seen.c, and scripts/engine/xe_sys.sh's probe, bal and fault benches.

### One startup allocator

Every hot table and ring is a region of one shared mapping, planned from the node's config at startup and mapped once before any fork. Nothing on a hot path allocates, frees or grows anything.

1. **Plan.** `xm_plan(id, bytes, align)` gives region id its bytes at an offset aligned to 64 B (its own cache lines) or 2 MiB (its own huge pages). Region ids and their layout owners: XM_R_KERN (xe_kern.tl's state, SCHED), XM_R_RECS (the XR record slab, ADMIT), XM_R_WS (the kernel's write-set buffers, SCHED), XM_R_AIX (the account index, ALLOC), XM_R_KT / KIX / WR / WO / CTL (xe_st.tl's key table, key index, write-set ring, its old values and the control page, IFACE; shards publish their entries on xq rings), XM_R_RING 16-31 (stage rings, TPC).
2. **Open.** `xm_open(opt)` makes one MAP_SHARED mmap of the whole plan: 1 GiB hugetlb pages (XO_HUGE1G), then 2 MiB hugetlb, then plain pages with MADV_HUGEPAGE. It pads the mapping and rounds the base up to the largest alignment, because plain mmap is only 4 KiB-aligned and THP backs only 2 MiB-aligned ranges. Regions with a NUMA node are mbind'ed before the prefault. Everything is then prefaulted with MADV_POPULATE_WRITE and mlocked when RLIMIT_MEMLOCK allows. `xm_report` prints what it got.
3. **Attach in every forked process.** Linux does not copy a MAP_SHARED mapping's page tables at fork. A child's first touch of each page is a minor fault, whether or not the parent prefaulted it: 4 KiB per fault on shmem, 2 MiB on hugetlb. Each worker calls `xm_attach(mask)` (or `xm_attach_all`) after the fork and before its hot loop. Attaching only fills the child's page tables: the pages already exist.
4. **Meter.** `xm_fault_begin` / `xm_fault_end` around each block read getrusage's minflt + majflt. After `xm_fault_warm(w)`'s warm-up blocks, every block must take 0 faults, and `xm_fault_bad` counts the ones that don't. The node prints it in its block line.

The test (tests/xe_mem) runs the real kernel (xe_batch over the steady state: 3,000,000-slot ring full, 20,000 accounts) with the record slab written as a ring, as admission writes it. It fails unless every steady-state block takes 0 faults, both in the process that mapped the plan and in an attached child. It also checks that a child that skipped the attach does fault, and it catches a planted bug: opening without the prefault fails (6 of 8 blocks faulted).

| bench box, e65bdd2e + this change, 16 blocks x 8,192 txs | faults per steady-state block |
|---|---|
| opener, hugetlb (got=1) | 0 (all 14 steady-state blocks) |
| attached child, hugetlb | 0 |
| child without attach, hugetlb | 72 in its first block (one per 2 MiB page touched) |
| opener / attached child, plain shmem (shmem THP off) | 0 / 0 |
| child without attach, plain shmem | >= 254 in its first block (the count saturates) |

### Layout rules

- Struct-of-arrays. Each column is 64-byte aligned and a whole number of lines, so a line holds cells of one column only.
- A shard's slice of a column starts on a line boundary (`xm_split(n, parts, k, g)`, with g cells per line: 4 for 16 B balance cells), so no line is written by two cores.
- CCD locality means which cores touch a line. On the bench box CPUs 0-5 share CCD0's L3 and CPUs 6-7 CCD2's, and all memory is one NUMA node, so placing pages does nothing there. A table one CCD's cores use is partitioned so that only they touch it. `xm_node` matters only on a machine with a NUMA node per CCD.
- 2 MiB hugetlb for every random-access region. Shmem THP is off on the bench box (shmem_enabled=never), so a box run reserves vm.nr_hugepages first. 1 GiB pages are supported but not needed: the plan is under 2 GB and 2 MiB pages already give 0.002 L2-TLB misses per transaction (below).

### Measured (bench box m4-metal-large, governor performance, 4.06 GHz on CPUs 0-7, tempolang e65bdd2e, N=3 medians)

**The kernel's state traffic per transaction** (xe_mem.sh lines: xe_kernbench parts=7 less parts=0 at 3,000,000 transactions, so the record stream and the generator cancel; pf 8, one core, four counters so perf does not multiplex them). 16 B seen cells at 280779d0, 8 B seen cells (594ac0e4) at 881ed5bb, the two trees interleaved, N=3, medians (range):

| accounts | seen cell | pages | DRAM lines/tx | L1 dTLB misses/tx | L2 dTLB misses/tx | instructions/tx | kernel ns/tx (section 2, 4830330d) |
|---|---|---|---|---|---|---|---|
| 20,000 | 16 B | 2 MiB hugetlb | 1.03 (0.84-1.09) | 0.152 | 0.0007 | 1,009 | 102.5 |
| 20,000 | **8 B** | 2 MiB hugetlb | **0.40** (0.19-0.47) | **0.007** | 0.0010 | 997 | **94.5** |
| 1,000,000 | 16 B | 2 MiB hugetlb | 1.42 (1.23-1.48) | 0.340 | 0.0011 | 1,009 | 125.4 |
| 1,000,000 | **8 B** | 2 MiB hugetlb | **0.77** (0.75-0.92) | **0.035** | 0.0014 | 997 | **115.2** |
| 20,000 | 8 B | 4 KiB | - | 5.03 | 0.85 | 999 | |
| 1,000,000 | 8 B | 4 KiB | - | 5.40 | 1.08 | 998 | |

The 8 B cells take 0.6 DRAM lines per transaction off the kernel's state (-61% at 20,000 accounts, -46% at 1,000,000): 0.4-0.8 lines per transaction on the hot shape, well inside the 3-line target. They also take almost every L1 dTLB miss away (0.152 to 0.007 per transaction at 20,000 accounts): the table now spans 32 huge pages instead of 64. On 4 KiB pages the difference of DRAM fills between parts=7 and parts=0 falls inside the noise (page-walk and prefetch fills move between the two runs; some differences come out negative), so only the TLB columns are given there: about one page walk per transaction, against 0.001 on hugetlb. The kernel's region must be on hugetlb. An earlier run of this table (1.45 / 1.85 lines at e65bdd2e) counted five or six events at once, multiplexed and scaled; these replace it.

The rest of a transaction's lines is the record stream (a 256 B XR is 4 lines, read sequentially and prefetched by the hardware). At 100k tx/s that is ~30 MB/s of DRAM (under 5 lines x 64 B x 100k), under 0.1% of the box's 47 GB/s: the cost of a miss is its latency on the serial path, not bandwidth, which is why every table is probed in prefetched batches.

The fault test on the same box (xe_mem.sh faults, 16 blocks x 8,192 transactions): 0 faults in every steady-state block in the opener and an attached child, on hugetlb and on plain shmem; a child without the attach takes 42 faults in its first block on hugetlb and at least 254 on plain pages.

**The expiring-nonce seen table** (xe_mem_seen.c: the steady state with 3,000,000 live hashes, one operation = delete the evicted hash + look up and insert the new one, 2^23 cells, linear probing with backward-shift deletion, 3.42 cells read per operation):

| cell | what it holds | 1 core, pf 16, hugetlb (ns/op) | 8 cores (2 CCDs) partitioned by hash, pf 16, hugetlb: ns/op per core, Mops/s total | same, 4 KiB |
|---|---|---|---|---|
| 16 B (today) | tag 42 \| pos 22, expiry u64 | 64.0 | 66.1, 89.4 | 69.0, 86.3 |
| 8 B | tag 42 \| pos+1 22; expiry in a ring-parallel u64 column | **45.5** | **47.2, 108.1** | 48.9, 105.5 |
| 4 B | fingerprint 10 \| pos+1 22; expiry in the ring column | 77.5 | 81.6, 74.4 | 85.8, 70.7 |

Moving the expiry out of the cell halves the table (128 to 64 MiB) and cuts the nonce operation by 29% on one core. That is the kernel's largest part: nonce 56 of 103 ns at 20,000 accounts. 4 B cells lose, because the backward-shift delete must read the ring to find each moved cell's home (a 2^24-cell table, 64 MiB, recovers them to 54.2 ns). Proposed to SCHED for xe_kern.tl: 8 B seen cells and a 3,000,000 x 8 B expiry column beside the ring. The expiry is read only for a replay check or at eviction (sequential), never on a probe.

**The account index (address -> u32 idx)** (xe_sys.sh probe, tl, load 0.5, ns per lookup):

| accounts | cell | dep (latency) | pf 16 hugetlb | pf 16 4 KiB |
|---|---|---|---|---|
| 1M | 32 B: the whole address and idx, one line | 81.3 | **19.0** | 20.7 |
| 1M | 16 B: fingerprint + idx, then the address column (two lines) | 96.0 | 56.0 | 60.2 |
| 16M | 32 B | 117.8 | **26.4** | 29.5 |
| 16M | 16 B | 140.2 (4 KiB) | - | 74.8 |

32-byte cells with the full address win 2.9x prefetched: one line per lookup instead of two dependent ones. The production index is [src-tl/xe/xe_aix.tl](../src-tl/xe/xe_aix.tl): 32 B cells (address, idx + 1) in XM_R_AIX, a keyed hash of the whole address as the home (so ground addresses that share bytes don't share homes), load at most 0.5, admission its one writer (xai_insert / xai_insert_many) and every forked process a reader (xai_find / xai_find_many, the home lines prefetched 8 ahead). tests/xe_aix checks it against a model, with ground addresses (0.44 extra cells per lookup at load 0.43) and a forked reader that takes no steady-state fault.

**Balance columns** (xe_sys.sh bal, tl, u128 cells of 16 B, three cells read-modify-write per transfer): with hot senders (20,000 accounts of 16M), pf 8: 16.8 ns hugetlb vs 23.0 ns 4 KiB. Uniform over 16M accounts, pf 8: 62.6 vs 65.9.

**Static instruction budgets** (@insns, tl0c/cost.tl; each the largest static bound over the builds that link the function, the xe test builds and the STATE_FILES=xe node; no `@cost`): a hot probe reads at most 32 cells, so `xai_find` is 1,356 and `xai_insert` 1,399 instructions at worst on the 2bb4cb10 seed (guard folding; 1,364 / 1,407 on 49cb677b) (registers by live range; 779 and 806 on the 644dd582 seed below), and the batches are linear in their size n: `xai_find_many` 69 + 930 n, `xai_insert_many` 62 + 850 n, `xai_homes` 23 + 56 n (each home hashed and its run located once per batch). These are bounds on the 644dd582 seed, where halt paths count nothing; they were 1,349 / 1,407 / 349,886 per 256 before the 13034ada and 644dd582 seeds. The table has 32 tail cells after its cap, so a probe never wraps: the 32 cells from a home are one contiguous 1 KiB span. The loop then reads cells with checked loads against the address's words held in registers, at 38 instructions per cell (22 on the 644dd582 seed), against 78 with a trusted accessor and a compare call per cell. A probe run longer than 32 cells goes to an overflow stash off the hot path: the hot lookup answers XAI_SLOW and the caller asks the stash (`xai_find_slow`, unbudgeted). Each such event is counted (`xai_slow_count`, `xai_over_count`). At load 0.43 none happens in tests/xe_aix, a cap of 4 forces 474 of 28,000 addresses into the stash with every lookup still exact, and at 1M accounts (load 0.48) a few addresses do land there. The fault meter is `xm_fault_begin` 47 + `xm_fault_end` 68 + `xo_faults` 45 per block. Targets: a probe at 80-100 (cost model), so `xai_find` ~120 and a batch ~150 per address.

**Account index lookups on the bench box** (xe_mem.sh aix, src-tl/xe/drivers/xe_aixbench.tl; xe-alloc box, CPU 2, hugetlb, N=3 medians; ns per lookup batched, xai_find_many, 256 a batch; instructions per address by perf stat instructions:u over 4M extra lookups, less the bench's own 72):

| version | hot 20,000 of 1M | uniform 1M | uniform 8M | instructions per address |
|---|---|---|---|---|
| 7e82fccf: home hashed twice (prefetch, lookup), wrapping probe | 14.15 | 25.3 | 34.4 | 287-308 |
| 2e3aa81d: home hashed once a batch, 32-cell cap | 10.07 | 22.3 | 30.3 | 210-231 |
| 272876bd: contiguous run, 38 instructions a cell | 9.62 | 21.7 | 29.2 | 195-205 |
| this change: cheaper keyed hash (42 vs 68), each run's address once a batch | **7.4** | **19.0** | **26.1** | **160-170** |

One at a time (xai_find), hot: 12.9 -> 9.0 ns. At 100k tx/s, with two lookups per transaction (sender and recipient), the index takes 0.2% of one core on the hot shape (2 x 9.7 ns x 100k) and 0.6% uniform over 8M accounts. Batched and prefetched, it is nowhere near a budget's limit.

**Resident memory of the xe node** (the 24 GB cap; Hand, node mode: bench.sh XE_PIPE=1, 80,000 transactions in 20 blocks of 4,000, 20,000 accounts, TL_XE=3; mincore over each region at the end of the run; MiB resident of mapped). None of these regions goes through xe_mem's plan yet (nothing in the node build calls xm_open), so none is prefaulted: residency follows what the run touches.

| region (owner) | before | after | note |
|---|---|---|---|
| xe_src raw cells, XSV_RAWB (ADMIT) | 312.5 of 512 | 39 of 64 | 4 KiB cell per queued tx -> 512 B (ebb00b6c); 64 MiB at a full 131,072-ref pool, was 512 |
| kernel state xe_m, XE_BYTES (SCHED) | 91 of 312 | | seen 64 and exp 24 fully resident (random probes; for TL_XE=3 the real 3M-entry seen set), ring 2.4, balances 0.5 |
| x3 reverse map, X3_RMB (SCHED) | 32 of 32 | 4 at TL_XE_ACCTS=131072 | u32 cells masked to 8 x xi_cap() (e036d3fb): 32 KiB at cap 1,024, 32 MiB at XI_MAX |
| xe_src record slab, XSV_SLAB (ADMIT) | 19.5 of 32 | | 256 B per queued tx |
| xe_idx table, XI_TB (ALLOC) | 15.9 of 16 | 0.5 at TL_XE_ACCTS=32768 | homes are random, so the used part is fully resident: 2 x cap x 8 B; TL_XE=3 honours the cap since e036d3fb |
| xe_idx records, XI_RB | 4.9 of 256 | | 256 B per account seen |
| x3 account cache, X3_ARB | 2.4 of 128 | | |

The xe run of this input sits ~468 MiB above the full node's in tree RSS. The raw-cell cut takes 273 MiB of it at this load and 448 MiB at a full pool, about twice the 0.2 GiB the bench box run missed the cap by.

**The intake's memory** (TL_XE_SRC=1, src-tl/xe/xe_in.tl: no mempool process, so no mirrored state). Everything is mapped and prefaulted in the consensus process, before the workers fork or at its first drain; k front workers (VR_FR_K, default 2-4, at most 16):

| region | where | bytes | prefaulted |
|---|---|---|---|
| account index XM_R_AIX | xe_mem plan, shared | 32 B x (2 x cap + 32) + 128 KiB stash: 8.1 MiB at the default cap 131,072 (TL_XE_ACCTS sets the cap) | at xm_open |
| admission pool XM_R_RECS | xe_mem plan, shared | 2^17 slots x (256 B record + 512 B raw) = 96 MiB | at xm_open |
| footprints XM_R_FP | xe_mem plan, shared | 128 KiB counts + 2^14 x 1 KiB = 16.1 MiB | at xm_open |
| front-worker staging XM_R_FE | xe_mem plan, shared | k x 656 KiB | at xm_open; each worker attaches it (xm_attach) |
| worker rings and arenas | xq (xe_ring.tl), shared | k x (1 MiB ring + 16 MiB arena) | at xq_new; workers attach (xq_attach) |
| ready and fin rings | xq, shared | 2 x 512 KiB | at xq_new |
| admission's and the leader's tables | private globals (xe_adm.tl, xe_src_adm.tl) | pending 8 MiB + debits 16 MiB + seven 1 MiB arrays + leader 2.3 MiB = 33.4 MiB | at the first drain |
| worker buffers | private, per worker | 516 KiB + 256 KiB + 4 KiB | at the worker's start |

That is ~225 MiB at k = 4: under 1% of the 24 GB cap. Measured in tests/xe/in.sh, the xe validator's consensus process is 563 MB RSS and its four workers 50-59 MB each. The full node holds the state twice (validator 363 MB and mempool process 356 MB), and that duplication is what pushed it over the cap.

The admission tables are prefaulted at the first drain, not at xin_role_a. The validator forks its sender-recovery and block-sender workers after spv_start, and every fork leaves this process's private pages copy-on-write. So pages written before those forks faulted again at their first write: about 2 per admitted transaction in the pending and debit tables, measured.

**Page faults under TL_XE_SRC=1** (admission's stats line, "flt proc/xe/fw/fwxe": this process's faults in the last second / of those, inside xe's calls / the workers' since their start / of those, inside their xe flushes). After the first second, xe's own calls take 0 faults in admission, the leader and the workers' flushes (58 at the workers' first batches, then none). The faults left inside admission are its reads of the node's state for seen[replay hash] and balances (xe_seam_node.tl: about 0.5 a transaction, the in-memory store's own pages, outside xe's regions). The rest of the consensus process (consensus, the node's state) takes 20-70 a second idle.

### What this means for the budget

- At 100k tx/s the kernel's state is 0.4-0.8 DRAM lines per transaction on one core (8 B seen cells). Any stage that touches a cell a second time on another core adds a line transfer per touch, so cells are touched once per block by their owner shard and handed on by kid in the write set (xe_state_iface.md).
- Page faults: 0 per steady-state block, enforced by tests/xe_mem. A new region, or a worker that forks without attaching, fails the test.
- Next (ALLOC): xe_st.tl's regions moved into the plan (agreed with IFACE); the node's block line printing `xm_fault_bad`; the zero_alloc mode as the compile-time proof that hot functions don't allocate, adopted once it lands on main.

## Topology and handoffs (TPC)

See docs/engine/xe_topo.md (TPC, in progress); the M0 handoff numbers are in table 4 above.

## State roots, receipts root, transactions root (ROOTS)

Every root is computed off the serial chain and is identical to the reference (r3's DST against store/mpt_mem.tl from scratch every block; tests/xe_seal against the node's own encoders and trie).

```mermaid
flowchart LR
  S[shards] -- slices --> L[L: xw_take]
  L -- "WSR {off, n} per worker per slice" --> R[r3 workers x R]
  R -. "kid -> keccak'd keys, key table" .-> KT[(key table)]
  R -. reveal .-> P[(provider: xe_r3p_mem over the cold tier's tries)]
  L -- "r3_close N; sealer record {N, ws range, XR refs, results}" --> SE[sealer: xe_seal tx root, receipts root, bloom]
  R -- root N --> SE
  L -- block N+1 at once --> L
```

- **Feed** (src-tl/xe/xe_r3.tl, store/r3.tl R3_R_WSR): r3's workers read xe's write-set ring in place. A kid's low nibble is its r3 trie key's first nibble (xe_st.tl kid classes), so a worker keeps only its own entries by kid alone and reads the key table's hashed keys for those: nobody hashes a key twice and L posts one record per worker per taken slice instead of 5.75 128-byte records per transaction. Account groups and removals go out as r3_acct/r3_delacct ahead of the range. A range is reused only after xr3_done(end) (every worker past it) and the block's commit.
- **Provider** (src-tl/xe/xe_r3p_mem.tl): r3 reveals untouched subtries from the cold tier's own mpt_mem tries as its forked workers inherit them at r3_start, so xe keeps no second trie.
- **Pipeline**: L closes block N in r3 and hands the sealer one record; block N+1 executes at once; the sealer builds the transactions root, receipts root and bloom from the XR refs and kernel results (src-tl/xe/xe_seal.tl: ordered tries built bottom-up with 8-way keccak, hot receipts for transfer and transferWithMemo straight-line), then waits r3_root(N) and seals. Nothing on L.
- **The in-memory node today** (store/state_r3.tl): the STATE_FILES=full validator builds with FULL_R3=1 and runs its state root through r3 by default (TL_FULL_R3=1, 2 workers; TL_FULL_R3=0 is the off switch). On the bench box (load.sh bloat1gf 150k offered, MEM_CAP=24G, N=3) 2 workers gave 37,490 tx/s median against 31,799 (+17.9%) and a serial root of 1.5-3.0 us/tx against 6.9-10.5; 4 workers reached 40,009 once but were OOM-killed in 3 of 4 runs (docs/REAL_STATE.md, "In-memory node: state roots through r3").

Measured on the bench box (m4-metal-large FRA2, EPYC 9254, governor performance, clock capped at 2.9 GHz by the platform; earlier boxes boosted to 4.15 GHz, so compare within a table), N=3 interleaved medians (range):

| what | base | change | commits |
|---|---|---|---|
| r3 worker CPU, r3_slot path, no bloat (r3_bench R=8, 40k tx per 400 ms block, flush 16,384) | 5.98 (5.98-6.03) us/tx | 6.09 (6.07-6.22) | main vs 83d3c6ab (landed as cab70c33..24ac032e) |
| same, 10 GiB shape | 7.10 (7.07-7.11) | 7.04 (7.03-7.12) | same |
| r3 worker CPU fed by WSR (no bloat / 10 GiB) | | 6.62 (6.61-6.63) / 7.52 (7.52-7.61); apply +0.6 / +0.5 us/tx (key-table rows) | same |
| close-to-root (no bloat / 10 GiB), r3_slot / WSR | 16.3 / 19.3 ms | 16.1 / 19.4 and 16.5 / 19.5 ms | same |
| r3 worker CPU with wip/roots-cpu (512-message hash chunks, span reads, word-wise values, generated branch encoder), no bloat / 10 GiB | 6.01 / 7.04 us/tx | 5.56 / 6.53 (-7.5% / -7.4%) | main vs wip/roots-cpu (landed as 12adf299..fb767eb3) |
| r3 worker CPU on a 4,060 MHz box after the leaf, batch and memory changes and the compiler's codegen work, no bloat / 10 GiB; then compiler guard folding (cdb82b8e vs 2bb4cb10, r3 sources identical) | 3.43 / 3.98 us/tx | 3.39 / 3.95 (-1.2% / -0.8%); close-to-root 10.1-10.9 / 11.8-12.3 ms | cdb82b8e vs 2bb4cb10, N=3 interleaved, roots identical |
| close-to-root with wip/roots-cpu, no bloat / 10 GiB | 16.2 / 19.3 ms | 14.1 / 16.7 ms | same |
| in-memory node's state root on its validator thread (scripts/node-build/bench.sh TXG=1, 40,000 accounts, ~32k tx blocks, TASKSET=0-7, blocks 3-10) | 5.15 us/tx (TL_FULL_R3=0) | 2.17 (r3, 4 workers), 1.96 (8 workers) | roots/fullr3 cc4c35a9 |

What the root costs at 100k tx/s: ~6-7 us/tx of worker CPU at 2.9 GHz (about 0.6-0.7 of a core at 100k tx/s, none serial). The work per transaction is already near its minimum (5.75 ring entries, 7-8 hashes, ~7.5 node visits: a leaf, its bottom branch and a share of the levels above); what is left is instructions per node in tl0c's output (~27k non-keccak instructions per transaction on a 4-vCPU dev VM by callgrind: branch encode 3.6k before the generated encoder, walks 4.1k, collect 2.4k), routed to the compiler lanes (addressing modes, constant-length copies, inlining, register-held span bases). Close-to-root is 14-17 ms at 40k-transaction blocks; at 100k tx/s with 300-400 ms blocks the close's work is the last flush interval's dirty paths plus the dense top levels of the nonce trie, so the knobs are the flush interval (8,192: ~7-9 ms for ~4% more CPU, docs/engine/r3.md) and hashing at write time (a prototype took 20% off the close on a dev VM for 6% more CPU).

The sealer's roots (xe_seal) have no box number yet: on a 4-vCPU dev VM they ran 1.1-1.4 us/tx at the public mix's 55% transferWithMemo (2.6-3.7 for the node's path on the same inputs), about twice their keccak floor; the next cut is the two tries on two cores.

## Intake, admission and the node (ADMIT)

Scoreboard (docs/REAL_STATE.md, "xe milestone: the in-memory xe node under load.sh at the scoreboard's 24G"): xe
45,322 tx/s median (N=3, 8ca14e00) against the in-memory node's 34,771 (36c6148c; at 8ca14e00 the full node is OOM-killed
at 24G), load.sh tip20 at 150k offered, bloat1gf, CPUS=0-7, MEM_CAP=24G.

| Stage, per tx (bench box) | Today's node | xe | Where |
|---|---|---|---|
| front end: HTTP, JSON, hex, RLP, answer | ~4.4 us | 1.16 us | xe_fe.tl (decode once into XR) |
| the four keccaks (tx hash, signing hash, replay, seen) | ~1.69 us | 0.44 us (8-way) | xe_fe.tl |
| sender recovery (8-lane IFMA, batch 256) | 7.3 us | 7.3 us | crypto |
| admission | 1.79 us (+ the mempool process's decode, pool, mirror) | 0.20 us (batch), fin 0.04 | xe_adm.tl |
| selection on the leader | 1.6-1.9 us | ~0.01 us | xe_pipe.tl (a ring pop) |
| processes holding the state | 2 (validator + mempool mirror) | 1 | xe_in.tl (no mempool process) |

Open: admission in a process of its own reading only xe's arenas (today it runs between the leader's steps, so a
single sender pipe's answers wait up to a build: W8 measured ~34.2k vs ~41.2k offered on one pipe at 50k);
front-worker syscalls (~10 us/tx of kernel for the loopback answer).
