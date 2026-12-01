# Byte-proportional merges for datadir v2: an evaluation (merge tiers)

Status: evaluation, nothing in the store changed. The driver (store/drivers/v2_tier_bench.tl) and
the model (docs/engine/merge_tiers_calc.py) are on this branch; the coalescing prototype measured
in section 3 is the diff in the appendix, not built into src-tl/store/v2.tl.

## 1. Answer

- **Do not build tiered runs (an LSM tier per churny owner) for the Nonce precompile.** In the regime
  the 75 GiB runs are in (merges back to back, ~1.1M transactions a merge) the owner is saturated: a
  merge touches 14-42 keys per page of it, so rewriting every page once is already about as many bytes
  as the keys themselves. Runs only pay at small merges (~190k tx: 480 against 1,694 B/tx written with
  the seen set in the store, 244 against 1,240 without it), and they need a new on-disk structure that
  every reader of the pages must merge (section 6).
- **Build coalesced rewrites instead (small, store-side, no format change), if the seen set stays in
  the merge path.** Today's rewrite only splits pages and never joins them, so under the seen set's
  inserts and deletes the owner's page count grows without bound (2M slots: 44,133 pages after the fill,
  83,384 after 40 merges and still growing) and every merge reads and writes the fragments. Encoding
  each run of adjacent touched pages as one record stream keeps it packed (26,028 pages, flat over 40
  merges). Hand, smoke: pages written a merge 55,282 -> 26,277 (-52%) after 40 merges of 100k tx, 1M-slot ring;
  model at production size, ~1.1M tx a merge: 947 -> 296 B/tx written, 931 -> 291 read, 455 -> 142 pages
  decoded+encoded per 1,000 tx (an upper bound for today: expect -50% to -69%).
- **With the seen set moved out**, the ring alone is overwritten in place (every page a patch, no
  fragmentation; coalescing changes nothing): ~60k pages a merge, 225 B/tx at 1.1M tx a merge, 1.24 KB/tx
  at 190k. The byte-proportional fix for it is storing the ring by index rather than by hashed key (a
  merge then writes the ~k/50 contiguous pages the pointer passed: ~83 B/tx at any merge size), which
  belongs with the lane moving the nonce tables out, not in v2's merge.
- **TL_D3_MERGE_K alone is not the lever at 30k tx/s and up** (est.): a merge also starts past a quarter of
  the 512 MiB WAL ring (128 MiB, ~190k-270k tx at ~490-700 B of WAL a transaction) and none starts while one
  runs; at 75 GiB merges ran back to back (24.2 s each). A larger K needs a larger WAL ring and layer budget
  with it (neither has an environment knob; v2w_config's ring and budget are 0 in the node).
- **The page amplification that matters most at scale is not the nonce owner's** but uniformly random
  writes into a large store (two balance writes a transaction over millions of holders): ~4 KiB read and
  written per key per merge, ~8 KB/tx, 60k-200k pages a second at 30k-100k tx/s against the ~7.2k a second
  a 75 GiB merge managed. The bench workload does not show it (its few thousand senders are hot). Only a
  store-wide LSM fixes that (~2.3 KB/tx at f = 0.1); measure it with a uniform-holder workload first.

## 2. Where a merge's cost comes from (the code)

A merge (store/v2_merge.tl v2m_write, forked by the stager) stages every finalized layer as one batch
(a key written in many blocks once) and runs store/v2.tl v2_commit_data: per staged owner in haddr
order v2_rewrite groups the owner's staged slots by the FS page they route to (v2_route), reads each
such page (v2_pget: the 8,192-page direct-mapped cache, else one synchronous 4 KiB read), decodes it,
and either writes the new values over it (v2_patch: every item an existing key with a value of the
same length) or merges the records (v2_merge_recs) and encodes them again (v2_encode: greedy fill,
a new page only when the record does not fit, cut at an 8-byte fence), each page written by
v2_pnew. Then FA pages, TT pages of the dirty buckets, index chunks and the meta chain.

So a merge's I/O and CPU are proportional to **pages touched**, not bytes changed. For an owner of
P equally full pages and k distinct keys a merge writes, at random hashed slots,

    pages touched = P (1 - e^(-k/P))          (k << P: ~k; k >> P: ~P)

an upper bound when pages are unevenly full (Jensen: a nearly empty page is rarely touched).

**Split only, never joined.** DISK_NODE.md section 7 says "split at 100%, join below 50%"; the code
has no join. v2_encode fills a page full and starts a new one with what is left, so an insert into a
full page leaves a full page and a page of one record; deletes shrink pages and only a page emptied
whole disappears. Under insert-and-delete churn (seen[new] and delete seen[old]) the page count keeps
growing (section 3); inserts in place grow it too (the ring filled in place: 50.4 slots a page against
60 packed).

## 3. Measured (Hand, smoke: counts over simdisk, store/drivers/v2_tier_bench.tl)

Each merge's writes staged as one batch over the populated store and committed (v2_commit, the
merge's own v2_commit_data); counts read from the index (which page ids of the owner a merge replaced:
nT, and wrote: nW) and v2's counters (wr: every page written, FS, FA, TT, index, meta). The ring is
1M slots (1/3 of the precompile's), so a merge of N tx here has the key density (k/P) of 3N tx on
the 3M ring: per-transaction figures carry over. Columns: tx a merge, the owner's pages before the
merge (nP), replaced (nT), written for it (nW), all pages written (wr), patched / encoded again.
Rows are the 6th merge of each run.

Ring and seen set in the store (3 distinct keys a tx: ring[ptr], seen[new], delete seen[old]):

| tx a merge | today nP / nT / nW / wr | patched / encoded | coalesced nP / nT / nW / wr |
|---|---|---|---|
| 10,000 | 52,983 / 20,281 / 21,541 / 22,116 | 5,013 / 15,268 | not run |
| 40,000 | 58,447 / 38,609 / 40,248 / 40,914 | 4,754 / 33,855 | 26,439 / 25,921 / 25,969 / 26,281 |
| 160,000 | 61,545 / 50,678 / 52,721 / 53,434 | 2,867 / 47,811 | 26,026 / 26,026 / 26,026 / 26,278 |
| 640,000 | 61,089 / 60,049 / 61,554 / 62,262 | 2,449 / 57,600 | not run |

Fragmentation over time (100k tx a merge, 40 merges): today 44,133 pages after the fill, 60,676 at merge
6, 73,411 at 16, 79,068 at 27, 83,384 at 40 (still +0.35% a merge), pages replaced a merge 42,674 ->
54,093; coalesced 26,028 pages at every merge, 26,028 replaced. At 100k ring the same run reached 3.4x
its fill's page count after 30 merges (2,613 -> 8,949) and 2.7x the pages written of the coalesced run
(7,138 against 2,614).

Ring alone (seen set moved out; 1 key a tx, every page a patch, page count flat at 19,838 for 1M slots):

| tx a merge | 10,000 | 40,000 | 160,000 | 640,000 |
|---|---|---|---|---|
| pages replaced (model, P = 19,838) | 7,661 (7,856) | 16,246 (17,196) | 18,949 (19,838) | 19,681 (19,838) |
| all pages written | 7,848 | 16,433 | 19,136 | 19,868 |

Uniform writes (a token-like owner of 4M slots, 101,619 pages, 2 random writes a tx; ring of 1 slot):
100k tx a merge (195k keys): 69,757 pages replaced against the model's 86,700 (uneven pages after a
fill in batches); 400k tx (724k keys): 94,265 against 101,537.

Merge overhead beyond FS pages (TT pages, index chunks, FA, meta, superblock): 1-2% of the pages
written (wr against nW). The root's own page reads (v2_root_pending, not counted above) are not a
merge cost under given roots except every TL_V2_RECHECK-th merge (default 16), which re-reads every
dirty bucket's leaves: under saturation the whole owner, once more.

The coalescing prototype (appendix) passed tests/store/v2_dst.sh's main matrix (modes d c x D C X U V u
G H I w p P, seeds 1-3, buckets 512, 4 and 2, with and without preimages: 270 runs, fail=0); how many of
those runs coalesced pages was not counted.

## 4. The model at production size (docs/engine/merge_tiers_calc.py)

Inputs: the ring 3M slots and the seen set 3M (with it in the store); densities measured above
(ring 50.4 slots a page as it grows in place, ring + seen 24.0 after 40 merges of today's rewrite and
76.8 packed, token-like slots 39.4); 1.7% overhead; 2 reads + 2 writes a transaction. Transactions a
merge: ~192k (the WAL-quarter trigger at ~700 B of WAL a transaction, est.) and ~1.1M (back to back at 75
GiB, 24.2 s at ~46k tx/s, A0). Write and read are device bytes a transaction for the merge; CPU is pages
decoded + encoded per 1,000 transactions. Arms: today; coalesce (section 5f); K x3 (three times the
transactions a merge, section 5c); tiered (5b, f = 0.5); ringidx (5e). The formula is an upper bound for
today's fragmented pages (their small pages are touched less): on the Hand today's rewrite wrote 2.1x the
coalesced pages at the same key density, where the model says 3.2x.

| seen set | arm | 192k tx a merge | 1.1M tx a merge | pages a merge |
|---|---|---|---|---|
| in the store | today | 4,882 / 4,801 / 2,344 | 947 / 931 / 455 | 225k / 250k |
| in the store | coalesce | 1,694 / 1,666 / 813 | 296 / 291 / 142 | 78k / 78k |
| in the store | K x3 | 1,806 / 1,776 / 867 | 316 / 310 / 152 | 250k / 250k |
| in the store | tiered | 480 / 480 / 234 | 296 / 291 / 142 | 22k / 78k |
| in the store | ringidx | 930 / 915 / 447 | 231 / 227 / 111 | 43k / 61k |
| moved out | today | 1,240 / 1,219 / 595 | 225 / 222 / 108 | 57k / 60k |
| moved out | K x3 | 430 / 423 / 207 | 75 / 74 / 36 | 60k / 60k |
| moved out | tiered | 244 / 244 / 119 | 225 / 222 / 108 | 11k / 60k |
| moved out | ringidx | 83 / 81 / 40 | 83 / 81 / 40 | 4k / 22k |

2 uniform writes a transaction over the whole dataset (the worst case; the bench's hot senders write ~0
pages): write / read B a transaction (pages a merge).

| dataset | arm | 192k tx a merge | 1.1M tx a merge |
|---|---|---|---|
| 75 GiB | today | 8,250 / 8,113 (380k) | 7,882 / 7,750 (2,081k) |
| 75 GiB | store-wide LSM, f = 0.1 | 2,287 / 2,287 | 2,287 / 2,287 |
| 100 GiB | today | 8,271 / 8,132 (381k) | 7,991 / 7,858 (2,110k) |
| 100 GiB | store-wide LSM, f = 0.1 | 2,287 / 2,287 | 2,287 / 2,287 |

Pages a second a merge must rewrite to keep up at ~192k tx a merge, against ~7.2k a second measured at
75 GiB (175k pages in 24.2 s, read-ahead off; with TL_D3X_WARM's read-ahead merges took 3.1 s median in
the warm phase, pages not counted):

| tx/s | nonce, seen in, today | coalesced | seen out (ring) | 2 uniform writes, 75 GiB |
|---|---|---|---|---|
| 30k | 35,162 | 12,199 | 8,931 | 59,418 |
| 50k | 58,603 | 20,332 | 14,885 | 99,030 |
| 100k | 117,206 | 40,665 | 29,770 | 198,060 |

At 100k tx/s with 2 reads + 2 writes a transaction (hot writes, as the bench's) a merge cannot keep up
with today's rewrite at that rate: back to back at ~138 us a page, the seen-set owner's ~165k-250k pages
take ~23-35 s, ~2.3-3.5M transactions, whose layers (est. ~0.86 KB a transaction, ~2-3 GB) pass the 2 GiB layer
budget, so finalization waits on merges (v2m_after's stall). Coalesced (~78k pages: ~11 s, ~1.1M
transactions, ~0.9 GB of layers) or with the seen set out (~60k pages: ~8 s, ~0.8M, ~0.5 GB) it fits;
then 296 or 225 B/tx written and as much read (the 1.1M column). Read-ahead (TL_D3X_WARM) lowers the
138 us; its pages a second were not counted.

A merge that cannot keep up runs back to back and takes more transactions each time; for a saturated
owner its pages stay the same, so the bytes a transaction fall to the 1.1M column while the merge holds
a core and the device continuously (and finalization stalls past 4K layers). Making the pages fewer
(coalescing, moving the seen set out) shortens merges rather than lowering bytes a transaction in that
regime; it lowers them once merges fit inside the trigger interval.

## 5. The alternatives

**(a) Merge a churny owner only every M-th merge.** Not with today's structures. A merge stages every
finalized layer and the superblock it flips names the WAL position after the last merged block
(v2_wal.tl low water): recovery replays only from there, so an owner's entries left out of the pages
must be durable somewhere else. Layers cannot be kept for one owner: store/v2_delta.tl's arena is a ring
reclaimed below the oldest retained layer id, layers are dropped whole and in id order (v2l drop / the
adoption), and only the process that mapped the shared regions writes them (v2l_mine), so the forked
merger cannot append a carry-forward layer. Keeping the WAL's low water behind instead holds M merges of
WAL (M x ~130-770 MB) in a 512 MiB ring whose quarter already starts merges, and replays it at every open.
Also the given-root check (V2_HALT + 23) roots the pages plus the collapsed layers: the left-out owner's
entries have to be in that view. So (a) needs a durable residual run, which is (b).

**(b) Tiered runs per owner.** Each merge writes an owner's collapsed entries as a sorted run of packed
pages (k x ~53-81 B, byte-proportional) named by the superblock's meta chain beside the base pages;
runs are compacted into the base when their bytes pass f of the base's (rewrite = base + runs, once per
m = f P 4096 / (k e) merges). Per merge: write k e + P 4096 / m, read P 4096 (1 + f) / m. It gains only
while k e (1 + 1/f) < P 4096: at f = 0.5 below ~670k tx a merge with the seen set in the store, below
~1.0M for the ring alone. At 1.1M tx a merge it gains nothing (both owners saturated). Costs: a new
on-disk structure (run directory in the meta chain, recovery, the DST's crash classes), every reader of
the owner's pages merging runs (section 6), the warmer (d3xw_*) and v2q's builder scan
(node/state_disk3_hot.tl) reading runs, the shared index banks (v2sx_*) carrying run directories, and
the every-16th-merge recheck rooting over base plus runs.

**(c) A larger merge interval.** For a saturated owner the pages a merge are flat in K, so bytes a
transaction fall as 1/K (K x3 above: 1,721 against 4,706 B/tx at 192k). But K is not what starts merges
at these rates (section 1): the WAL quarter (128 MiB) and the running merge are; a K arm on the box
needs the WAL ring and the layer budget raised with it, and costs layer memory (est. ~0.6-0.9 KB a
transaction: 128 B a slot entry, 224 an account) and replay time at an open.

**(d) Placing slots by hash in fewer pages.** No: the keys are keccak hashes; any page layout keyed by
them spreads a merge's keys over every page.

**(e) The ring by index.** The ring's raw slots are consecutive indices; stored in index order (not
hashed order) a merge touches only the pages the pointer passed (k / 50 + 1). That is the one change
that makes the ring byte-proportional at any merge size (~83 B/tx), and it is the same mechanism as
taking the nonce tables out of the hashed store (the other lane): not a v2 merge change.

**(f) Coalesced rewrites (page-proportional, but packed).** In v2_rewrite, a page whose index position
follows the previous touched page's joins its run: records merged into one stream (v2_merge_recs with a
start offset), every page of the run replaced by one Replace op each, and the stream encoded once into
full pages at the end of the run. A page that starts a run may still be patched. No format change, no
reader change, one function. Measured above: page count flat at the packed size, -52% pages written a
merge after 40 merges of today's rewrite (and growing).

## 6. State reads with tiers

On the block path the Nonce owner's ring and seen slots are answered by v2q's resident tables and the
feeder (docs/engine/disk3.md section 9), not the pages: a tiered nonce owner costs block-path reads
nothing. Its other readers: v2q's builder (two passes over the owner's pages at open) would merge the runs
(+ f of the owner's bytes read once), the merge read-ahead (d3xw) would read runs too, and the recheck
root every 16th merge reads base plus runs.

For a store-wide LSM (the uniform-write case), a point read that misses the record table reads the
index (RAM), then each run that may hold the key: with a per-run fence index in RAM and a 10-bit-per-key
Bloom filter (1% false positives), a read costs 1 page + 0.01 per run probed, so up to ~10 runs adds ~10%
to a miss; at f = 0.1 over 75 GiB the runs hold ~77M keys, ~97 MB of filters. Without filters a miss
reads a page per run (m ~ 200 at f = 0.1), so runs would have to be size-tiered into a few. Measured box
misses are 0.02-0.06 store reads a transaction (docs/engine/disk3_profile.md, ~80-250 B/tx at 4 KiB), so
+10% is ~10-25 B/tx.

## 7. Recommended bench-box A/B arms

All at bloat75gf, disk3, 150k offered, cold and warm phases, N=3 interleaved, TL_D3X_LOG=1 (the stager's
"X merge n= k= dur_ms= wb= cpu_ms=" lines give layers, duration, bytes and CPU a merge), with the
merge read-ahead at its default:

1. Confirm what starts merges: TL_D3_MERGE_K=32 against TL_D3_MERGE_K=96 on main (existing knob). Expected
   no difference in merges a minute, k or wb if the WAL quarter or the running merge binds (section 1).
2. After the coalescing prototype lands behind a switch (proposed TL_V2_COALESCE, default 0): off against
   on, with the seen set in the store. Expected: wb a merge -50% or more, dur_ms down with it, device read
   B/tx down in the warm phase; tx/s within noise or up where merges stalled finalization.
3. The same pair on the branch that moves the seen set out: expected no difference (ring pages are patched
   in place), which confirms (f) only matters while the seen set is in the store.

Not worth a box arm now: tiered runs (no gain at the measured merge sizes) and a store-wide LSM (needs a
uniform-holder workload to show anything; the bench's senders are hot).

## 8. The driver

    v2_tier_bench R MERGES TXM [SEEN [G H [SIMMB [BUCKET]]]]

R ring slots (with SEEN 1 the seen set too), MERGES merges of TXM transactions, G uniform writes a
transaction into a second owner of H slots, SIMMB the simulated device's MiB, BUCKET leaves per bucket.
One line a merge, then the sum over merges 2..MERGES; see the file's header for the fields. Build list:
src-tl/tests/store_v2_tier_bench.files (GROUP=drivers ONLY=store_v2_tier_bench runs a small case). The
runs above: R=1000000, MERGES=6, TXM 10000/40000/160000/640000, SEEN 1 and 0; R=1000000 MERGES=40
TXM=100000 SEEN=1; R=1 SEEN=0 G=2 H=4000000 at TXM 100000 and 400000; each with and without the
appendix's diff applied. About 20-60 s each on the Hand.

## Appendix: the coalescing prototype (measured, not built in)

Against src-tl/store/v2.tl at a5853e7e; v2_nocoal 1 restores today's rewrite. A landing would read an
environment switch (TL_V2_COALESCE, default off) the way the store's other knobs are read, count runs on
the merge's stat line, and add a v2_dst canary (a run that drops a page's records).

```diff
@@ v2_merge_recs @@
 fn v2_merge_recs(x: V2Idx, d: u64, s: u64, e: u64) -> u64 {
+    return v2_merge_recs_at(x, d, s, e, 0);
+}
+
+fn v2_merge_recs_at(x: V2Idx, d: u64, s: u64, e: u64, k0: u64) -> u64 {
     let i = 0;
     let j = s;
-    let k = 0;
+    let k = k0;
@@ v2_rewrite @@
+var v2_nocoal: u64;
+var v2_coal_runs: u64;
+
 @span(owner, 32) fn v2_rewrite(x: V2Idx, owner: u64, wiped: u64, i: u64, j: u64) -> u64 {
@@
     let s = i;
     let it3 = 0;
+    let acc = 0;
+    let acc_n = 0;
+    let acc_last = V2X_NONE;
     while s < j && it3 < V2_SSCAP fuel V2_SSCAP {
@@
-        if x == V2Idx.Fs && d > 0 && v2_patch(pg, d, s, e2) == 1 {
+        if acc_n > 0 && (pos2 != v2x_next(x, acc_last) || acc > 1048576) {
+            v2_encode(x, owner, acc);
+            v2_coal_runs = wadd(v2_coal_runs, 1);
+            acc = 0;
+            acc_n = 0;
+        }
+        // a page that continues a run joins it (v2_patch's test check uses
+        // v2_mr); else a patch as before
+        if x == V2Idx.Fs && d > 0 && (acc_n == 0 || v2_nocoal == 1) && v2_patch(pg, d, s, e2) == 1 {
             ...
+        } else if v2_nocoal == 0 {
+            // adjacent touched pages: one run of records, encoded once
+            acc = v2_merge_recs_at(x, d, s, e2, acc);
+            v2x_op_begin(pos2, V2xOp.Replace);
+            v2_pfree_later(v2x_pid(ent));
+            acc_n = wadd(acc_n, 1);
+            acc_last = pos2;
         } else {
             ...
         }
         s = e2;
     }
+    if acc_n > 0 {
+        v2_encode(x, owner, acc);
+        v2_coal_runs = wadd(v2_coal_runs, 1);
+    }
     return 0;
```
