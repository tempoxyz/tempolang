// tl0c: error 116 line 22. The token passed on before its 0 case was
// ruled out: x3_gclean returns 0 for a state holding NonceManager storage,
// and src-tl/xe/xe_x3.tl's x3_ring_need takes x3_ring_skip only under
// `if gc != 0`.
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
    reads = reads + 1;
    reads = reads - 1;
    return x3_ring_skip(gc, nc);
}
fn main() -> u64 {
    has_storage = 1;
    x3_gc = x3_gclean();
    return x3_ring_need(4) - 4;
}
@legacy;
