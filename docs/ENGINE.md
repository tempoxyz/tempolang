# ENGINE: a tempolang node for 100k+ TPS on bloated state

Status: v0 (2026-11-26), design and cost model. Numbers marked *(est.)* are estimates that the M0 microbenchmarks replace; every other number cites where it was measured. Lead thread: the clean-slate engine swarm. Results only count from bench boxes (m4-metal-large, EPYC 9254, PM9A3 NVMe), never dev-georgios.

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

Because the scoreboard workload is hot, the engine is also measured on a **cold-heavy workload** (senders and recipients drawn from the bloat holders) so the store design is tested where it matters.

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

1. **Store: flat hashed state in radix-bucketed 4 KiB pages + a resident record table.** On disk, keep the datadir v2 shape (records sorted by keccak(owner), keccak(slot); one read per cold key through a RAM page directory; no trie nodes stored below the bucket depth) and its import (bloat10gf in 82-101 s vs Rust 485-674 s). In memory, replace page caching with an open-addressed table of individual records in shared memory (hot records, absent keys, dirty records), after Bf-Tree's mini-pages (Hao & Chandramouli, PVLDB 17(11), 2024): with hashed keys, a page cache spends ~100× the memory per hot record. The executor reads records by direct probe, never a page decode or index search. Rejected: LSM (20-30× write amplification, trie needs a second keyspace), MDBX-style B+tree (reth: 8.07× import write amplification, 27.7 GB datadir vs 6.91), per-key log-structured hash index (13.5-27 GB of index at 100 GiB breaks the cap). Analysis: the storage-structures note.
2. **Cold reads off the serial path.** Admission knows every key a tip20 transfer will touch (balance slots from calldata, nonce slots from the tx) and issues io_uring batched reads into the record table before the tx is selected (303k 4 KiB reads/s per ring at QD64 measured; PM9A3 1.1M IOPS at QD32×8 jobs, p99 840 µs, ba16da6e). A miss at execution time is a bug-level event counted in the block line.
3. **Roots off the critical path entirely.** Root workers consume each tx's write set as it is produced (as reth's sparse-trie task does), keep per-bucket leaf and subtrie hashes cached across blocks (the nonce trie is dirty almost everywhere every block, so its hashes must stay resident), and finish shortly after the block closes. **Block N+1 starts executing on N's post-state while N's root is computed**; the sealer seals N when its root arrives. This is the pipeline the disk2 sealer lacked (it waited ~99 ms/block on its root; REAL_STATE c2abe93e) and needs propose/consensus changes (start from wip/seal2-defer b980a989).
4. **A serial chain of ≤10 µs.** Admission does classification, nonce validity and fee checks against resident tables, so selection is a ring pop. Execution of the tip20 transfer, fee and expiring-nonce path runs on exec's tables fed straight from the resident record table (dropping the second copy in store/state.tl), with the hot path specialized at build time (consts folded, gen0-generated precompile code, fixed slot-key derivations). Then, if needed, parallel execution reusing the replay's TL_PARX worker/committer machinery (par_ahead.tl; 16k Mgas/s replay) with commutative balance credits.
5. **Persistence off the critical path.** One logical WAL record per block (~40 B per write, fdatasync on the syncer process), delta layers in shared memory, a forked merger rewriting dirty buckets copy-on-write and flipping the superblock (all landed in disk2 M2 and under v2_dst).

## 4. Cost model per transaction at 100k TPS

| Stage | CPU µs/tx | Serial µs/tx | Bytes read | Bytes written | Syscalls/tx | Cores | Basis |
|---|---|---|---|---|---|---|---|
| RPC intake: HTTP, JSON, hex, RLP decode, tx hash | 4 *(est.)* | 0 | ~300 B request | - | ~0.05 (batched reads/epoll) | in F | M0: decode microbench |
| Sender recovery, 8-way AVX-512 IFMA batch | 10-15 *(est.)* | 0 | - | - | 0 | in F | M0: ecrecover per core |
| Admission: seen check, fee check, lane, prefetch | 1.5 *(est.)* | 0 | warm 0; cold ≤3×4 KiB | - | ≤0.05 (io_uring batch) | 1 | M0: record-table probe |
| Selection | 0.5 *(est.)* | 0.5 | - | - | 0 | executor | |
| Execution (tip20 + fee + expiring nonce) | 5 *(target)* | 5 | resident | write set ~6×40 B | 0 | 1 (E later) | today 12-13 µs with protocol nonces (REAL_STATE.md:3384-3413) |
| Write-set emit | 0.5 *(est.)* | 0.5 | - | ~240 B to ring | 0 | executor | |
| State root (streamed, deferred) | 6 *(est.)* | 0 | resident hashes | - | 0 | R=2-3 | M0: keccak/core + MPT update cost; nonce trie churn ~120k leaves/block at 40k tx/block |
| Receipts root, tx root, seal, broadcast | 2 *(est.)* | 0 | - | ~200 B | ~0 | sealer | |
| WAL + merge | 1 *(est.)* | 0 | - | ~240 B WAL (24 MB/s), merge amortized | ~0 (one fdatasync per block) | persister | M0: fdatasync latency, seq write bw |
| Consensus, finalization | 0.5 *(est.)* | 0 | - | - | ~0 | sealer | |
| **Total** | **~31-36** | **~6** | | | | **8** | |

So the design reaches 100k with ~45% of 8 cores and a serial chain of ~6 µs (cap ~160k), leaving headroom. What breaks it: sender recovery above ~30 µs/tx, execution above ~8 µs serial, or root CPU above ~15 µs/tx.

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

## 8. Microbenchmarks

Scripts live in scripts/engine/; results below are filled in by M0 on m4-metal-large.

| Assumption | Measured | Where |
|---|---|---|
| NVMe 4 KiB random read, io_uring O_DIRECT | QD1 15k IOPS, p50 60 µs; 1 thread ~226k IOPS from QD32; 8 jobs ~1.1M IOPS at QD32, p50 177 µs, p99 840 µs | REAL_STATE ba16da6e (Samsung PM9A3) |
| tempolang io_uring batch reads | 303k 4 KiB reads/s at QD64 vs 16k pread | REAL_STATE.md:1166-1225 |
| fdatasync latency, sequential write bw | pending | M0 |
| keccak-256 per core (32-532 B) | pending | M0 |
| MPT leaf update cost | pending | M0 |
| ecrecover per core, batched | pending | M0 |
| RPC decode per tx | pending | M0 |
| tip20 execution per tx in memory | pending | M0 |
| DRAM random access latency | pending | M0 |
