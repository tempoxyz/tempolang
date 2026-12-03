// state_disk3_xestub.tl: what node/state_disk3_stx.tl's stager calls of
// node/state_disk3_xe.tl (the seam for the execution engine xe), in a
// disk3 build without xe (node/sources.sh without D3_XE=1): no xe block
// is ever handed to the stager, so staging one is a failure (95).

@deterministic;
fn d3e_stx_stage(off: Off, n: Len, num: BlockNum) -> u64 {
    return 95;
}

// Not xe's cold tier (node/state_disk3_hot.tl d3h_open asks).
@total fn d3_xe_on() -> u64 {
    return 0;
}

// A restart's catch-up of an xe block entry, and the pending blocks after
// it: none without xe.
fn d3e_xcatch(p: R3Prod, off: Off, n: Len) -> u64 {
    return 0;
}

fn d3e_xpath(p: R3Prod) -> u64 {
    return 0;
}

// The EIP-2935 history slot read ahead (node/state_disk3_xe.tl d3_xe_open,
// d3_xe_hist): none without the seam.
fn d3_xe_open() -> u64 {
    return 0;
}

fn d3_xe_hist(num: BlockNum) -> u64 {
    return 0;
}

// TL_XE_D3P2's regions (node/state_disk3_xe.tl d3_xe_p2_regions): none
// without the seam.
fn d3_xe_p2_regions() -> u64 {
    return 0;
}

// Phase 2 (node/state_disk3_xe.tl d3_xe_p2_*): never on without the seam.
@total fn d3_xe_p2_on() -> u64 {
    return 0;
}
@span(d32, 32) fn d3_xe_p2_has(d32: u64) -> u64 {
    return 0;
}
fn d3_xe_p2_start() -> u64 {
    return 0;
}
@span(d32, 32) fn d3_xe_p2_ready(d32: u64, num: BlockNum) -> u64 {
    return 0;
}
@span(d32, 32) fn d3_xe_p2_parent(d32: u64) -> u64 {
    return 0;
}
fn d3_xe_p2_parent_head() -> u64 {
    return 0;
}
fn d3_xe_p2_open(num: BlockNum) -> u64 {
    return IfRes.Invalid;
}
@span(out32, 32) fn d3_xe_p2_root(out32: u64) -> u64 {
    return IfRes.Invalid;
}
@span(d32, 32) fn d3_xe_p2_seal(d32: u64) -> u64 {
    return IfRes.Invalid;
}
fn d3_xe_p2_reject() -> u64 {
    return 0;
}
fn d3_xe_p2_tprint() -> u64 {
    return 0;
}
fn d3_xe_p2_stream(o: XsOwn) -> u64 {
    return 0;
}
// Phase 2's Nonce precompile channel (TL_XE_D3P2_NM): never on without it.
@total fn d3_xe_nm_on() -> u64 {
    return 0;
}
@span(a20, 20) fn d3_xe_nm_own(a20: u64) -> u64 {
    return 0;
}
@span(a20, 20) fn d3_xe_nm_wguard(a20: u64, site: u64) -> u64 {
    return 0;
}
fn d3_xe_nm_cp(id: u64) -> u64 {
    return id;
}
fn d3_xe_nm_rv(id: u64) -> u64 {
    return IfRes.Ok;
}
@span(d32, 32) fn d3_xe_p2_commit(d32: u64) -> u64 {
    return IfRes.Invalid;
}
@span(d32, 32) fn d3_xe_drop(d32: u64) -> u64 {
    return 0;
}

// An XRANGE (r3_xrange): only disk3's seam publishes one, so here it is a
// wiring error, r3's R3Err.Ext rather than a root without its writes.
@total fn r3x_range(off: u64, n: u64) -> u64 {
    return r3_xfail(10);
}
unitless r3x_range.off "a ring index of the seam's write ring as r3 carries it (an XRANGE record's word), not an offset r3 adds to";
