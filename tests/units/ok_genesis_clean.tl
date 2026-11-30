// Runs: exit 0. The fixed shape of src-tl/xe/xe_x3.tl's clean-genesis
// skip: x3_ring_need skips the ring and seen reads only through a
// GenesisClean, which only x3_gclean (the check of the state the cache's
// first epoch starts on: no NonceManager storage) mints, checked nonzero
// before it is passed on.
sealed GenesisClean = x3_gclean;
var has_storage: u64;
var x3_gc: GenesisClean;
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
    let gc = x3_gc;
    if gc != 0 {
        return x3_ring_skip(gc, nc);
    }
    reads = reads + nc;
    return nc;
}
fn main() -> u64 {
    has_storage = 0;
    x3_gc = x3_gclean();
    x3_ring_need(4);
    return reads;
}
@legacy;
