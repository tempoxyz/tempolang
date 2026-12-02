// state_disk3_xen_none.tl: what node/state_disk3_xe.tl's phase 2
// (TL_XE_D3P2) asks of xe's node-state accessors and write front
// (xe/xe_nst_d3.tl xn_p2_regions, xn_p2_set, xn_wfront_on, xn_wf_close, xn_wf_refused), in
// a disk3 build that links the seam without them (node/sources.sh:
// STATE_FILES=disk3 D3_XE=1, the seam's own tests): no xe regions, never a
// write front, so phase 2 never turns on.

@deterministic;

@total fn xn_p2_regions() -> u64 {
    return 0;
}

@total fn xn_p2_set(on: u64) -> u64 {
    return 0;
}

@total fn xn_wfront_on() -> u64 {
    return 0;
}

@total fn xn_wf_close() -> u64 {
    return 0;
}

@total fn xn_wf_refused() -> u64 {
    return 0;
}
