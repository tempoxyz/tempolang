// r3_nostore.tl: the r3 provider (store/r3.tl's seam) of an empty base
// state: every prefix of every trie is empty. For benchmarks that build
// their tries through the engine from nothing.

@deterministic;

@span(owner, 32, key, 32, out, 288) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    return 0;
}

@span(owner, 32, key, 32, buf, 917504) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    return 0;
}

// No v2 tries: no bucket records, unless a test sets r3ns_depth (then
// every storage trie has that bucket depth, every bucket empty at the base).
unit R3nsDepth;
var r3ns_depth: R3nsDepth;

@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    if st == 1 && r3ns_depth <= 6 {
        return r3ns_depth;
    }
    return 0;
}

@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    return 0;
}

// r3's eviction (store/r3.tl r3_evict): this provider keeps one view, so
// it refuses to move it and nothing is evicted.
// The NDB root engine's (store/ndb_r3.tl): this provider is empty anyway.
@total fn r3p_empty_on() -> u64 {
    return 0;
}

@total fn r3p_advance(view: u64) -> u64 {
    return 1;
}
unitless r3p_advance.view "the provider's own view token (disk3: a store generation; the test driver: a slot index), not a quantity";

// r3's provider mode (store/r3.tl r3_pmode): this provider answers one
// way, so a mode changes nothing.
@total fn r3p_mode(m: u64) -> u64 {
    return 0;
}

// r3's read-ahead (store/r3.tl r3_pf_scan): this provider reads no device,
// so hints do nothing.
@total fn r3p_pf_open() -> u64 {
    return 0;
}

@total @span(h, 81920) fn r3p_prefetch(h: u64, n: u64) -> u64 {
    return 0;
}
