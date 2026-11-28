# EXEC_ENGINE: the xe in-memory execution engine

Status: in progress (2026-11-28). The xe engine (src-tl/xe/, STATE_FILES=xe) targets 100,000+ landed tx/s in memory on one node (bench box m4-metal-large, EPYC 9254, node on CPUS=0-7), state roots identical to the reference. At 100k tx/s on 8 cores the budget is ~80 us of CPU per transaction in total and at most 10 us per transaction on any serial stage. Each lane writes its own section; numbers come only from bench boxes, N >= 3, with the commit they ran on.

## Allocation and layout

Code: [src-tl/xe/xe_mem.tl](../src-tl/xe/xe_mem.tl) (the startup allocator and the fault meter), [src-tl/xe/xe_sys.tl](../src-tl/xe/xe_sys.tl) (the mmap, hugetlb, populate, mlock, mbind and fault-counter leaves). Test: src-tl/tests/xe_mem.tl (GROUP=xe). Benchmarks: scripts/engine/xe_mem.sh (fault test, seen-table layout, the kernel's lines per transaction under perf), scripts/engine/xe_mem_seen.c, and scripts/engine/xe_sys.sh's probe, bal and fault benches.

### One startup allocator

Every hot table and ring is a region of one shared mapping, planned from the node's config at startup and mapped once before any fork. Nothing on a hot path allocates, frees or grows anything.

1. **Plan.** `xm_plan(id, bytes, align)` gives region id its bytes at an offset aligned to 64 B (its own cache lines) or 2 MiB (its own huge pages). Region ids and their layout owners: XM_R_KERN (xe_kern.tl's state, SCHED), XM_R_RECS (the XR record slab, ADMIT), XM_R_WS (the kernel's write-set buffers, SCHED), XM_R_AIX (the account index, ALLOC), XM_R_KT / KIX / WR / CTL (xe_st.tl's key table, key index, write-set ring and slices, IFACE), XM_R_RING 16-31 (stage rings, TPC).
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

**The kernel's state traffic per transaction** (xe_mem.sh lines: xe_kernbench parts=7 less parts=0 at 3,000,000 transactions, so the record stream and the generator cancel; pf 8, one core):

| accounts | pages | DRAM lines/tx | L1 dTLB misses/tx | L2 dTLB misses/tx | instructions/tx | kernel ns/tx (xe_kern.sh) |
|---|---|---|---|---|---|---|
| 20,000 | 2 MiB hugetlb | 1.45 | 0.19 | 0.002 | 1,009 | 103.0 |
| 20,000 | 4 KiB | 1.29 | 4.97 | 0.95 | 1,011 | 113.8 |
| 1,000,000 | 2 MiB hugetlb | 1.85 | 0.37 | 0.003 | 1,009 | 125.2 |
| 1,000,000 | 4 KiB | 1.77 | 5.41 | 1.15 | 1,009 | 123.0 |

On the hot shape the kernel's state misses 1.45-1.85 lines per transaction, inside the 3-line target. The rest is the record stream (a 256 B XR is 4 lines, read sequentially and prefetched by the hardware). At 100k tx/s that is ~35 MB/s of DRAM (5.5 lines x 64 B x 100k), under 0.1% of the box's 47 GB/s: the cost of a miss is its latency on the serial path, not bandwidth, which is why every table is probed in prefetched batches. 4 KiB pages cost one page walk per transaction and +10% kernel time at 20,000 accounts. The kernel's region must be on hugetlb.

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

### What this means for the budget

- At 100k tx/s the kernel's state is 1.5-1.9 DRAM lines per transaction on one core. Any stage that touches a cell a second time on another core adds a line transfer per touch, so cells are touched once per block by their owner shard and handed on by kid in the write set (xe_state_iface.md).
- Page faults: 0 per steady-state block, enforced by tests/xe_mem. A new region, or a worker that forks without attaching, fails the test.
- Next (ALLOC): xe_st.tl's regions moved into the plan (agreed with IFACE); the node's block line printing `xm_fault_bad`; the zero_alloc mode as the compile-time proof that hot functions don't allocate, adopted once it lands on main.
