# Sizing xe admission's account cap (xin_acap): one page

**Problem.** Under xe's intake (TL_XE_SRC=1), an account past admission's cap gets no account index. Every transaction touching it runs in the general segment (x3_why 67). The default cap is 131,072, and bloat1gf's holders number in the millions. On public-mix at 40k offered, 597k of 826k transactions ran general and xe over disk3 did 9.8k tx/s. With TL_XE_ACCTS=1048576 reason 67 nearly vanishes (1,000 and 2) and it does 15.9k / 15.7k, against 17.4k with SRC=0 on the same box (box xinacap-920d, Dec 2, N=2 interleaved).

**Memory per million accounts.** The regions the cap sizes, from docs/EXEC_ENGINE.md:
- account index XM_R_AIX: 2 cells × 32 B = 64 B per account, plus a 128 KiB stash
- admission's balance cells: 64 B per account
- x3's reverse map: 32 B per account
- total: about 160 MiB planned per 2^20 accounts

Measured peak RSS: 15.12 / 15.11 GB at 262,144 against 15.27 / 15.27 GB at 1,048,576, so +142-151 MB for +786k accounts. That's about 0.19 GB per million, within the planned cost plus the extra hot-path state.

**Step 1, now (PR wip/iface-xe-accts 4bf1a18ad):** the unset default goes to 1,048,576 (+~140 MiB against today's default). Rows that set TL_XE_ACCTS keep theirs: D1's row sets 262144 and is unchanged.

**Step 2: size from the dataset at start, no growth.** At xm_open, before any fork, the node knows the datadir's account count (v2's account index) and the memory budget (MEM_CAP). Proposed cap = next power of two of min(accounts + headroom, budget share / 160 B), with TL_XE_ACCTS still an override. Budget share: 2% of MEM_CAP is 0.5 GB at 24G, about 3.2M accounts. On bloat1gf (~4M holders) that's 2^22 cells (4M accounts, ~640 MiB): over 2%, so the budget picks 2^21 (2M, ~320 MiB). On bloat75gf the budget always decides. Cost: one count read at start, nothing on L.

**Step 3, only if step 2 is still short: grow without stopping L.**
- *Dense per-index columns* (balance cells, reverse map, SoA columns) are indexed by the sequential account index, which never changes. Reserve virtual space for the largest cap (XAI_CAPMAX/2 accounts) at xm_open and let pages fault in on first touch. Growing them costs nothing and needs no copy. Caveat: hugetlb-backed regions must be reserved up front, so these columns would move to THP or 4 KiB pages; measure the fault cost.
- *The address-to-index table* rehomes on growth, because homes are hash mod cap. Use a two-table step: when the index passes 50% load or xi_nfull starts rising, the single writer (admission) maps a new table of 2× cells (region reserved at xm_open) and inserts new addresses there. It migrates old cells in batches between its intake slices, then publishes a generation word. Readers (L and forked readers) look in the new table first, then the old one, until the generation says the old table is drained. Index values never change, so no reader sees an account move, and L never waits: the migration's cost lands on admission's process.
- Cost: one extra probe on the miss path during a migration. The old table is freed (MADV_DONTNEED) after all readers have taken the new generation.

**Recommendation.** Ship step 1 now. Do step 2 next (small, no new concurrency), then measure public-mix and realmix at 10 and 75 GiB. Do step 3 only if a dataset's holders exceed the budget share and the rows show reason 67 again. Expected effect on L: reason 67's general-segment work goes away. That's the 9.8k → 15.8k on public-mix; d3_slot's share on L drops with the general segment (19.7% at VSCAN=0, to be re-profiled at 1M).

**Open.** The remaining ~9% against SRC=0 (1.20M vs 1.50M hot; more reason 63 "not the hot shape" and 60 "raw length" in the SRC=0 arm) is separate. It's next.
