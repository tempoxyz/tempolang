// state_disk3_xen_none.tl: what node/state_disk3_xe.tl asks of xe's
// node-state accessors (xe/xe_nst_d3.tl) for phase 2 (TL_XE_D3P2), in a
// disk3 build that links the seam without them (node/sources.sh:
// STATE_FILES=disk3 D3_XE=1, the seam's own tests): no xe regions to map.

@deterministic;

@total fn xn_p2_regions() -> u64 {
    return 0;
}
