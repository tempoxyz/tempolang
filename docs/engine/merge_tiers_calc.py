#!/usr/bin/env python3
"""Model for docs/engine/merge_tiers.md: device write bytes, merge read bytes and
merge CPU (pages decoded + encoded) per transaction for datadir v2's page-rewriting
merge and its byte-proportional alternatives. Every input is a named constant below;
the Hand-measured ones come from store/drivers/v2_tier_bench.tl (counts over
simdisk, "Hand, smoke"; the note's section 3). Run:
    python3 docs/engine/merge_tiers_calc.py
"""
import math

PAGE = 4096
GIB = 1 << 30

# Hand-measured page densities (slots per FS page; v2_tier_bench)
SLOTS_RING = 50.4        # the ring alone (32-byte hash values) as it grows in place: 1M -> 19,838 pages
SLOTS_MIXED_CHURN = 24.0 # ring + seen after 40 merges of today's split-only rewrite: 2M -> 83,384 pages
                         # (44,133 after the fill; still growing ~0.35% a merge)
SLOTS_MIXED_PACKED = 76.8  # ring + seen with coalesced rewrites: 2M -> 26,028 pages, flat over 40 merges
SLOTS_GEN = 39.4         # token-like slots (8-byte values): 4M -> 101,619 pages
OVERHEAD = 0.017         # TT pages, index chunks, FA pages, meta per FS page written (wr / nW - 1)

RING = 3_000_000
GEN_WRITES = 2
REC_B = {"ring": PAGE / SLOTS_RING, "mixed": PAGE / SLOTS_MIXED_PACKED, "gen": PAGE / SLOTS_GEN}

# Transactions per merge. v2m_after starts a merge at K=32 finalized layers, past half
# the 2 GiB layer budget or past a quarter of the 512 MiB WAL ring, and never while one
# runs. Est. WAL bytes per tx: 104 B a slot entry, 176 B an account: ~700 with the seen
# set, ~490 without, so the WAL quarter (128 MiB) starts a merge every ~190k-270k tx
# whatever K is (est.; the box's "X merge ... k=" lines would confirm it). At 75 GiB
# merges ran back to back (24.2 s at ~46k tx/s: ~1.1M tx a merge). Both ends shown.
TXM = (192_000, 1_100_000)
MERGE_US_PER_PAGE = 24.2e6 / 175_000   # A0, bloat75gf, read-ahead off: ~138 us a page

def touched(P, k):
    """Pages touched by k distinct random keys over P equally full pages (an upper
    bound: unevenly filled pages are touched less, by Jensen)."""
    return P * (1.0 - math.exp(-k / P)) if P > 0 else 0.0

def rewrite(P, k):
    t = touched(P, k)
    return dict(w=t * PAGE * (1 + OVERHEAD), r=t * PAGE, cpu=2 * t, pages=t)

def tiered(P, k, e, f=0.5):
    """(b) a sorted run per merge (packed pages, k entries of e bytes), compacted into
    the base pages once the runs pass f of the base: the base rewrite amortized over m
    merges. An owner with m <= 1 gains nothing (it stays rewritten)."""
    run, base = k * e, P * PAGE
    m = f * base / run if run else float("inf")
    pr = rewrite(P, k)
    if m <= 1:
        return dict(pr, m=m)
    w = run + base / m
    r = base * (1 + f) / m
    cpu = run / PAGE + (P * (1 + f) + P) / m
    if w >= pr["w"]:
        return dict(pr, m=m)
    return dict(w=w, r=r, cpu=cpu, pages=w / PAGE, m=m)

def ring_ordered(k):
    """(e) the ring stored by index, not by hashed key: k consecutive slots, contiguous."""
    t = math.ceil(k / SLOTS_RING) + 1
    return dict(w=t * PAGE * (1 + OVERHEAD), r=t * PAGE, cpu=2 * t, pages=t)

def add(a, b):
    return {x: a[x] + b[x] for x in ("w", "r", "cpu", "pages")}

def nonce(arm, seen, txm):
    if seen:
        k = 3 * txm
        if arm == "today":
            return rewrite(2 * RING / SLOTS_MIXED_CHURN, k)
        P = 2 * RING / SLOTS_MIXED_PACKED
        if arm == "tiered":
            return tiered(P, k, REC_B["mixed"])
        if arm == "ringidx":
            return add(rewrite(RING / SLOTS_MIXED_PACKED, 2 * txm), ring_ordered(txm))
        if arm == "K x3":
            return rewrite(2 * RING / SLOTS_MIXED_CHURN, 3 * k)
        return rewrite(P, k)                           # coalesce
    P = RING / SLOTS_RING
    if arm == "tiered":
        return tiered(P, txm, REC_B["ring"])
    if arm == "ringidx":
        return ring_ordered(txm)
    if arm == "K x3":
        return rewrite(P, 3 * txm)
    return rewrite(P, txm)                             # today = coalesce: ring writes are patches

def generic(arm, gib, txm):
    P = gib * GIB / PAGE
    if arm == "lsm":
        return tiered(P, GEN_WRITES * txm, REC_B["gen"], f=0.1)
    return rewrite(P, GEN_WRITES * txm)

ARMS = ("today", "coalesce", "K x3", "tiered", "ringidx")

if __name__ == "__main__":
    print("## nonce owner, per transaction: write B / read B / pages decoded+encoded per 1000 tx\n")
    print("| seen set | arm | " + " | ".join("%dk tx/merge" % (t // 1000) for t in TXM) + " | pages a merge |")
    print("|---|---|" + "---|" * len(TXM) + "---|")
    for seen in (True, False):
        for arm in ARMS:
            if arm == "coalesce" and not seen:
                continue
            cells, pg = [], []
            for t in TXM:
                c = nonce(arm, seen, t)
                n = t * (3 if arm == "K x3" else 1)
                cells.append("%.0f / %.0f / %.0f" % (c["w"] / n, c["r"] / n, c["cpu"] / n * 1000))
                pg.append("%.0fk" % (c["pages"] / 1000))
            print("| %s | %s | %s | %s |" % ("in the store" if seen else "moved out", arm, " | ".join(cells), " / ".join(pg)))
    print("\n## 2 uniform writes per tx over the dataset: write B / read B per tx (pages a merge)\n")
    print("| dataset | arm | " + " | ".join("%dk tx/merge" % (t // 1000) for t in TXM) + " |")
    print("|---|---|" + "---|" * len(TXM))
    for gib in (75, 100):
        for arm in ("today", "lsm"):
            cells = []
            for t in TXM:
                c = generic(arm, gib, t)
                cells.append("%.0f / %.0f (%.0fk)" % (c["w"] / t, c["r"] / t, c["pages"] / 1000))
            print("| %d GiB | %s | %s |" % (gib, arm, " | ".join(cells)))
    print("\n## pages a second the merge must rewrite at 192k tx a merge (A0 measured ~%.0f/s)\n" % (1e6 / MERGE_US_PER_PAGE))
    print("| tx/s | nonce, seen in, today | coalesced | seen out (ring) | 2 uniform writes, 75 GiB |")
    print("|---|---|---|---|---|")
    for rate in (30_000, 50_000, 100_000):
        t = TXM[0]
        a = nonce("today", True, t)["pages"] / t * rate
        b = nonce("coalesce", True, t)["pages"] / t * rate
        c = nonce("today", False, t)["pages"] / t * rate
        d = generic("today", 75, t)["pages"] / t * rate
        print("| %dk | %.0f | %.0f | %.0f | %.0f |" % (rate // 1000, a, b, c, d))
