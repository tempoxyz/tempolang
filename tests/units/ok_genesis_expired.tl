// Runs: exit 0. The fixed shape of src-tl/xe/xe_x3.tl's expired-genesis
// skip: x3_ring_need skips the seen reads only through a GenesisExpired,
// which only x3_gexp (the sealed genesis's seen values all at most a time
// at or below the block's: node/state_full.tl sf_gx_scan) mints, checked
// nonzero before it is passed on (x3_gx_hold), and only while the block's
// time is at or past that bound.
sealed GenesisExpired = x3_gexp;
var gx_ok: u64;
var gx_t: u64;
var now: u64;
var x3_gx: GenesisExpired;
var reads: u64;
fn x3_gexp() -> GenesisExpired {
    if gx_ok == 1 && gx_t <= now {
        return 1;
    }
    return 0;
}
fn x3_gx_hold(gx: GenesisExpired, nc: u64) -> u64 {
    return 1;
}
fn x3_gx_cov(nc: u64) -> u64 {
    let gx = x3_gx;
    if gx == 0 {
        return 0;
    }
    if x3_gx_hold(gx, nc) == 0 {
        return 0;
    }
    if gx_t > now {
        return 0;
    }
    return 1;
}
fn x3_ring_need(nc: u64) -> u64 {
    if x3_gx_cov(nc) == 1 {
        reads = reads + nc;
        return nc;
    }
    reads = reads + 3 * nc;
    return nc;
}
fn main() -> u64 {
    gx_ok = 1;
    gx_t = 1;
    now = 100;
    x3_gx = x3_gexp();
    x3_ring_need(4);
    return reads - 4;
}
@legacy;
