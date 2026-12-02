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
