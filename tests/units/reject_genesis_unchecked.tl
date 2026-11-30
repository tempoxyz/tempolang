// tl0c: error 115 line 21. The skip of x3_ring_need's ring and seen reads
// on a flag nobody checked: a plain 1 passed where src-tl/xe/xe_x3.tl's
// x3_ring_skip takes a GenesisClean, which only x3_gclean (no NonceManager
// storage in the state the cache's first epoch starts on) mints. A genesis
// holding a live seen entry outside the ring would then let its replay run
// hot (tests/node/xe_x3 gsn, TL_XE3_CANARY=3).
sealed GenesisClean = x3_gclean;
var has_storage: u64;
var reads: u64;
fn x3_gclean() -> GenesisClean {
    if has_storage != 0 {
        return 0;
    }
    return 1;
}
fn x3_ring_skip(gc: GenesisClean, nc: u64) -> u64 {
    return nc;
}
fn x3_ring_need(nc: u64) -> u64 {
    let assumed = 1;
    return x3_ring_skip(assumed, nc);
}
fn main() -> u64 {
    has_storage = 1;
    return x3_ring_need(4) - 4;
}
@legacy;
