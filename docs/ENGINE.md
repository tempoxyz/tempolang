# ENGINE: a tempolang node for 100k+ TPS on bloated state

Status: v1 (2026-11-26), design, cost model and M0 microbenchmarks (section 8, measured on m4-metal-large at 4f98d366, N=3; raw report docs/engine/microbench.md, scripts in scripts/engine/). Numbers marked *(est.)* are estimates that the M0 microbenchmarks replace; every other number cites where it was measured. Results only count from bench boxes (m4-metal-large, EPYC 9254, PM9A3 NVMe), never dev-georgios.

## 1. The target, in µs

The scoreboard workload is the txgen `tip20` preset at 50k offered tx/s (raise it for this engine), node on CPUS=0-7, MEM_CAP=24G, COLD=1, bloat10gf then bloat75gf.

- 100,000 tx/s on 8 cores is **80 µs of CPU per transaction in total**, every process included, and **10 µs of serial work** on whatever stage is serial.
- Rust tempo 1.19.0 (reth rev 31d05e14) is CPU-bound, not disk-bound: 1,437 core-s for 24,240 cold + 23,899 warm tx/s over 2×90 s, about **332 µs of CPU per transaction** on the bench box (REAL_STATE, derived). Its serial builder is ~11.6 µs/tx; intake (RPC + pool validation with an EVM pass per tx) is ~82 µs/tx (dev-georgios ratios, REAL_STATE.md:1086-1105). Beating it 4× means cutting total CPU per tx about 4×, not only the serial chain.
- disk2 at 0b4faae4: 7,236 cold / 7,194 warm vs Rust 24,147 / 23,814 (bench box, N=3, ba16da6e). Its validator main thread spends ~110-170 µs/tx: execution 68 (nonce ring/seen reads 21, root-ahead 18, block root 10, transfer ~19), selection 16.5, seal 7.7, finalization 6.5 (REAL_STATE.md:3490-3606, ratios). Even the in-memory node is 1.8× behind Rust (16,927 vs 30,678 on bloat1gf), so the shared path (select, execute, seal, finalize) must be rebuilt too, not only storage.

## 2. What one transaction touches

From source (pc_tip20.tl, handler.tl, pc_lg_nonce.tl, pc_lg_tip403_registry.tl):

- Reads: ~7-8 distinct keys: payer's pathUSD balance, sender and recipient token balances, recipient's TIP-403 receive policy, expiring-nonce seen[new], ring[ptr], seen[old], the sender account. Plus ~70 hot config reads that are constant across a block.
- Writes: ~5.75 slots per tx (2.75 balances, 3 nonce slots: insert, update, delete) plus ~3 shared writes per block (FeeManager balance, collected_fees, ring_ptr).
- The bench's working set is ~6k slots plus the 3M+3M nonce ring/seen maps. **The bloat (164M slots at 10 GiB, 1.68B at 100 GiB) makes the tries deeper and the store bigger; it adds almost no IO for this workload.** Rust reads 416 B/tx cold, 122 B/tx warm; disk2 ~2,300 reads/s cold. The device is not the cap at either size.
- Protocol ceiling: the expiring-nonce ring holds 3M entries, so sustained TPS ≤ 3M / validity window = 300k tx/s at txgen's 10 s.

Because the scoreboard workload is hot, the engine is also measured on a **cold-heavy workload** (senders and recipients drawn from the bloat holders) so the store design is tested where it matters: `WORKLOAD=cold` for scripts/storage/load.sh, stage100.sh and buildbench.sh, recipients uniform over the dump's unsignable holders and senders from its signable ones (docs/engine/coldload.md).

## 3. Design

```mermaid
flowchart LR
  RPC[front workers xF: HTTP/JSON/RLP decode, batched ecrecover] --> ADM[admission: nonce seen check, fee check, lane; issues io_uring prefetch of cold keys]
  ADM -- ready ring --> EX[sequencer + executor: select, execute on resident records, emit write set]
  EX -- write-set ring, streamed per tx --> RT[root workers xR: incremental subtrie hashes cached across blocks]
  EX -- block N closed --> NEXT[block N+1 executes at once on N's post-state]
  RT -- root N --> SEAL[sealer: receipts root, tx root, header, broadcast]
  SEAL --> PER[persister: WAL record + fdatasync on syncer; background merge to flat pages]
  ST[(flat radix-bucketed pages on NVMe + resident record table in shared memory)] <--> EX
  ST <--> RT
  PER --> ST
```

Every stage is a forked process on its own core, connected by SPSC rings in shared memory mapped before fork, futex to sleep (tl0 has no threads, atomics or CAS; every shared word has one writer).

1. **Store: flat hashed state in radix-bucketed 4 KiB pages + a resident record table.** On disk, keep the datadir v2 shape (records sorted by keccak(owner), keccak(slot); one read per cold key through a RAM page directory; no trie nodes stored below the bucket depth) and its import (bloat10gf in 82-101 s vs Rust 485-674 s). In memory, replace page caching with an open-addressed table of individual records in shared memory (hot records, absent keys, dirty records), after Bf-Tree's mini-pages (Hao & Chandramouli, PVLDB 17(11), 2024): with hashed keys, a page cache spends ~100× the memory per hot record. The executor reads records by direct probe, never a page decode or index search. Rejected: LSM (20-30× write amplification, trie needs a second keyspace), MDBX-style B+tree (reth: 8.07× import write amplification, 27.7 GB datadir vs 6.91), per-key log-structured hash index (13.5-27 GB of index at 100 GiB breaks the cap). Analysis: the storage-structures note. Built as `STATE_FILES=disk3` (store/v3_rt.tl under node/state_disk3.tl, the backend at layer 2): docs/engine/disk3.md.
2. **Cold reads off the serial path.** Admission knows every key a tip20 transfer will touch (balance slots from calldata, nonce slots from the tx) and issues io_uring batched reads into the record table before the tx is selected (303k 4 KiB reads/s per ring at QD64 measured; PM9A3 1.1M IOPS at QD32×8 jobs, p99 840 µs, ba16da6e). A miss at execution time is a bug-level event counted in the block line.
3. **Roots off the critical path entirely.** Root workers consume each tx's write set as it is produced (as reth's sparse-trie task does), keep per-bucket leaf and subtrie hashes cached across blocks (the nonce trie is dirty almost everywhere every block, so its hashes must stay resident), and finish shortly after the block closes. **Block N+1 starts executing on N's post-state while N's root is computed**; the sealer seals N when its root arrives. This is the pipeline the disk2 sealer lacked (it waited ~99 ms/block on its root; REAL_STATE c2abe93e) and needs propose/consensus changes (start from wip/seal2-defer b980a989).
4. **A serial chain of ≤10 µs.** Admission does classification, nonce validity and fee checks against resident tables, so selection is a ring pop. Execution of the tip20 transfer, fee and expiring-nonce path runs on exec's tables fed straight from the resident record table (dropping the second copy in store/state.tl), with the hot path specialized at build time (consts folded, gen0-generated precompile code, fixed slot-key derivations). Then, if needed, parallel execution reusing the replay's TL_PARX worker/committer machinery (par_ahead.tl; 16k Mgas/s replay) with commutative balance credits.
5. **Persistence off the critical path.** One logical WAL record per block (~40 B per write, fdatasync on the syncer process), delta layers in shared memory, a forked merger rewriting dirty buckets copy-on-write and flipping the superblock (all landed in disk2 M2 and under v2_dst).

## 4. Cost model per transaction at 100k TPS

| Stage | CPU µs/tx | Serial µs/tx | Bytes read | Bytes written | Syscalls/tx | Cores | Basis |
|---|---|---|---|---|---|---|---|
| RPC intake: HTTP, JSON, hex, RLP decode, tx hash, admission today | 8 *(target)*; ~60 today | 0 | ~300 B request | - | ~0.05 (batched reads/epoll) | in F | today ~60 µs node CPU/tx front+admission (REAL_STATE); 23 µs/admitted tx on a Hand (ARCHITECTURE.md). **The largest CPU item: needs a 7× cut** |
| Sender recovery, 8-way AVX-512 IFMA batch | 7.2 | 0 | - | - | 0 | in F | measured: 7.12-7.17 µs batched (batch 256), 28.3 µs one at a time; 1.09M/s on 8 cores |
| Admission: seen check, fee check, lane, prefetch | 1.5 *(est.)* + 3-5 per cold read | 0 | warm 0; cold ≤3×4 KiB | - | ≤0.05 (io_uring batch) | 1 | measured: a cold 4 KiB read costs 5.0 µs CPU on ext4/md, 3.3 raw+fixed buffers, 2.9 passthrough+fixed; a batched probe of a resident table ~8 ns (16 in flight), 0.12 µs one at a time |
| Selection | 0.5 *(est.)* | 0.5 | - | - | 0 | executor | |
| Execution (tip20 + fee + expiring nonce) | 5 *(target)* | 5 | resident | write set ~6×40 B | 0 | 1 (E later) | W5 fast lanes (node/handler_ft.tl, 8c9de921..9c378514): 12.17 -> 5.44 µs/tx serial for the 0x76 tip20 transfer in the in-memory builder, m4-metal-large N=5 (7.66 with roots; docs/PERF.md). Before: 18.2-18.3 µs/tx for 0x76 expiring-nonce transfers, 13.6 for EIP-1559; the ledger op itself is 3-5 ns, so >99.9% is the envelope (decode, nonce, fee, gas, receipts, overlay). **Needs 3.6× or parallel execution** |
| Write-set emit | 0.5 *(est.)* | 0.5 | - | ~240 B to ring | 0 | executor | |
| State root (streamed, deferred) | 3-6 | 0 | resident hashes | - | 0 | R=2-3 | measured keccak: 54 ns/permutation 8-way (532 B branch: 216 ns 8-way, 752 one at a time); est. 0.75 µs/dirty leaf 8-way with block sharing × ~6 leaves/tx. disk2 hashes ~59 times per slot (REAL_STATE 'M3 roots'): the engine must hash ~4 nodes per leaf |
| Receipts root, tx root, seal, broadcast | 2 *(est.)* | 0 | - | ~200 B | ~0 | sealer | |
| WAL + merge | 1 *(est.)* | 0 | - | ~240 B WAL (24 MB/s), merge amortized | ~0 (one fdatasync per block) | persister | measured: fdatasync 17 µs p50 overwriting a pre-written file (75 µs appending a growing one, so preallocate); sequential 1 MiB writes 5.5-8.2 GB/s |
| Consensus, finalization | 0.5 *(est.)* | 0 | - | - | ~0 | sealer | |
| **Total** | **~30 target; ~90 today** | **~6 target; ~20 today** | | | | **8** | |

So the design reaches 100k with ~40% of 8 cores and a serial chain of ~6 µs (cap ~160k), leaving headroom. Measured today the two items that break it are **intake (~60 µs/tx, must reach ~8)** and **serial execution (18.2 µs/tx in memory, must reach ~5 or run in parallel)**; storage IO, keccak and sender recovery fit with room (cold reads ~1-1.5 cores at 3 per tx, recovery 0.72 core, roots ~0.3-1 core).

The pipelined node's serial stages carry this split as budgets on their functions (// @budget lines on node/pipe.tl's session functions: target and ratchet in us/tx), checked against every box build bench by scripts/engine/budget.py: docs/engine/budgets.md.

## 5. Correctness by construction

- **Roots identical to Rust**: store/root DSTs against mpt_mem from scratch on every mode (as v2_dst), disk3-vs-full differential runs with identical root and commit lines (tests/node/state_disk3 after state_disk2), pinned-header and mainnet replays, alloy-trie recorded roots.
- **Typestate**: `session BlockPipe { Intake -> Selected -> Executed -> Rooted -> Sealed -> Committed }` per process; `session RdSlot` so a root before forked workers are joined is a compile error; `session Batch` for write batches; units for PageId, Epoch, LayerId, ByteOff; sealed PageOk for checksummed pages. Tokens don't cross forks: rings carry plain block ids, each process re-mints its own.
- **Properties and bugrev**: every bug found gets a bugrev case; crash/kill DST for WAL and merger; a property that a prefetch miss never changes results, only timing.

## 6. Top risks

1. A ≤6 µs serial execution is unproven: today's best is 12-13 µs/tx with protocol nonces. Fallback: parallel execution over TL_PARX.
2. The deferred-root pipeline touches consensus and follower verification; a follower must pipeline its verification the same way or it falls behind.
3. No threads or atomics: every handoff is a cross-process cache-line transfer; stages must batch (per 64-256 txs), not per tx.
4. Sender recovery may dominate total CPU (it was 11.6% of validator CPU at 60k in the in-memory node, PERF.md:90).
5. The scoreboard workload is hot; a cold-heavy workload must be benchmarked too, or the store is untested.
6. Nonce-trie churn makes root CPU scale with TPS; the 3M ring caps sustained TPS at 300k with 10 s windows.

## 7. Milestones (each ends with a bench-box N=3 scoreboard vs Rust, recorded in REAL_STATE.md)

- **M0**: this document's microbenchmarks on the bench box (NVMe, DRAM, keccak, MPT update, ecrecover, decode, execution per tx).
- **M1 store + roots**: STATE_FILES=disk3 benchable; resident record table, flat store, admission prefetch, streaming root engine; differential tests and DSTs pass; roots identical.
- **M2 pipeline**: deferred roots (N+1 executes while N roots), intake and classification off the serial chain. Target ≥40k.
- **M3 execution**: specialized hot path, parallel execution if needed. Target ≥100k at 10 GiB.
- **M4**: bloat75gf/100 GiB and the cold-heavy workload. **M5**: networked on AWS (scripts/netbench/aws.sh).

## 8. Microbenchmarks (M0)

Measured on one m4-metal-large (EPYC 9254 Zen 4, 24 cores, 4.03 GHz with 8 busy, L3 4×32 MiB, 6×64 GB DDR5-4800 on 6 of 12 channels, 2× Samsung PM9A3 in md RAID0 + ext4 as the scoreboard sets up), tempolang 4f98d366, N=3, medians. Raw report: docs/engine/microbench.md; scripts: scripts/engine/. CPUS=0-7 are 8 physical cores over 2 CCDs.

| Assumption | Measured |
|---|---|
| NVMe 4 KiB random read, io_uring O_DIRECT | QD1 60 µs p50 / 71 p99; one job CPU-bound at ~200k IOPS (5.0 µs CPU/read, 92% sys); 8 jobs 1.50M IOPS using all 8 cores; device ceiling 2.20M with 16-24 jobs (bench thread, ba16da6e: 8 jobs ~1.1M at QD32, p99 840 µs) |
| CPU per cold read by path (QD64, 1 job) | ext4 on md 4.99 µs; md raw 4.47; one raw NVMe 3.74; raw + fixed buffers + registered files 3.30; NVMe passthrough 3.30; passthrough + fixed buffers 2.93 |
| tempolang io_uring (store/uring.tl, buffered, cold, 1 core) | 176k reads/s at QD64, 188k at QD256, vs 14.8k pread |
| 16 KiB random reads | 172k IOPS on 1 core (86% of the 4 KiB rate); 8 jobs 7.9 GB/s, p99 2.4 ms |
| Sequential 1 MiB writes | 5.5 GB/s QD1, 8.2 GB/s QD32 |
| WAL: 4 KiB write + fdatasync | 75 µs p50 / 91 p99 appending (file grows); 17 µs p50 overwriting a pre-written file; O_DIRECT+O_DSYNC 14.5 / 64 |
| Page-cache hit, 4 KiB pread | 0.98 µs; 1.02M/s per core, 7.56M/s on 8 |
| DRAM dependent miss over 4 GiB | 113-116 ns with THP, 139-141 with 4 KiB pages; 14.8 ns within one CCD's L3; 16 in flight per core at no latency cost (128M loads/s); 8 cores × 16 chains ~0.9B loads/s; memcpy 20.9 GB/s 1 thread, 47 on 8 |
| keccak-256 (tempolang JIT, 1 core), single vs 8-way keccak256_many | 32 B 204 vs 68 ns; 136 B 383 vs 118; 532 B 752 vs 216; linear to 8 cores (~36M 532-byte hashes/s) |
| MPT update per dirty leaf *(est. from keccak)* | isolated 5.3 µs single-lane / 1.5 8-way; with block sharing ~2.5 / 0.75 |
| Sender recovery (secp256k1) | 28.3 µs one at a time; 7.12-7.17 µs batched 8-lane IFMA (batch 256); 1.09M/s on 8 cores; avx512ifma present |
| RPC decode per tx | not isolated in-tree; cited ~60 µs node CPU/tx front+admission (REAL_STATE), ~23 µs per admitted tx (ARCHITECTURE.md). W4 measures it |
| Execution per tx in memory (scripts/node-build/bench.sh, 1 core, 80k txs) | 0x76 expiring-nonce tip20 18.2-18.3 µs; EIP-1559 13.6; 20.4/14.2 with 8 CPUs; in-memory roots 1.7-2.9 µs/tx; seal + finalize 1.5-2.2; ledger op itself 3.1-4.9 ns |

Design consequences: own the device for cold reads (raw NVMe or passthrough with fixed buffers, batched), and keep them out of the executor (60 µs per dependent hop); put big tables on huge pages and probe them in batches; preallocate and pre-write the WAL; root hashing must be ~4 nodes per dirty leaf with 8-way keccak, not disk2's ~59; and the budget is won or lost in intake and the transaction envelope, not in the store.

## 9. Root engine contract (r3, W2)

One contract for the store (W1), the pipeline (W3) and the root engine; details and measurements in [engine/r3.md](engine/r3.md), code in `src-tl/store/r3.tl` (its header repeats this). All keys are keccak-hashed 32-byte keys; values are 32-byte big-endian.

- **Executor → engine** (ring writes, no hashing on the executor): `r3_start(R, inline, flush_ops)` once, before other shared state is mapped (workers fork there). Per write `r3_slot(owner, slot, value)` (zero deletes); `r3_acct(addr, nonce, balance, codehash, cc)` for every account whose fields changed and every new account (the engine owns storageRoot; cc zero = no TIP-1108 ext); `r3_delacct(addr)` drops the account and its storage (wipe + re-create = `r3_delacct` then `r3_acct`). A storage write to an account with no leaf and no `r3_acct` is an error. A producer that keeps its writes in xe's write set attaches it before the start (`r3_ws_attach`) and posts `r3_wsr(p, off, n)` per range instead of `r3_slot` per write: each worker applies its own nibbles' slot entries in place from the ring and key table (a kid's low nibble is its hashed slot's first nibble), ordered in its ring like any record, and the producer reuses a range only once `r3_ws_done(off + n)`. `r3_close(N)` ends block N (in order); block N+1's writes may follow at once. `r3_root(N, out32)` waits for root N: 0, or a worker's error. Every publish (`r3_slot`, `r3_acct`, `r3_delacct`, `r3_close`, `r3_stop`, `r3_kill_all`) takes an `R3Prod` first, which only `r3_prod(site)` makes in the process that started r3 (a MADV_WIPEONFORK word: a forked child of the producer halts there, exit 100; [engine/r3.md](engine/r3.md) "One producer").
- **Engine → store** (the provider, linked in, called inside the root workers): `r3p_sum(st, owner, key, d, out)` says what lies under the first d nibbles of key in the account trie (st 0) or owner's storage trie (st 1): EMPTY, one LEAF (key, value bytes), a NODE (branch depth b ≥ d, a sample key, the branch's 33-byte reference) or LEAVES, then `r3p_leaves(...)` lists them (≤ 4,096). It may answer from **any state at or after the engine's base** (the state at `r3_start`): the engine asks only about prefixes it never wrote. Workers are forked, so the store's mappings and fds must exist before `r3_start`.
- **Timing**: every `flush_ops` writes a worker hashes its dirty nodes below depth 4 (hot leaves wait for the close); the close does the rest once. Bench box (m4-metal-large, governor performance, N=3, R=8, 40k tx per 400 ms block, flush 16,384): worker CPU 4.72 / 5.43 / 5.63 µs/tx without bloat, at the 10 GiB and the 100 GiB shape (budget 6), close-to-root 12 / 14 / 14.5 ms; flush 8,192 trades ~8% more CPU for 7-10 ms ([engine/r3.md](engine/r3.md)).

