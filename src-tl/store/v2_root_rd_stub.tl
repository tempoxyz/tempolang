// v2_root_rd_stub.tl: store/v2_root_rd.tl for builds without
// store/v2_merge.tl (the datadir tool, the engine bench): no reader slots,
// so the node plans every root-ahead base itself.

@total fn v2r_rd_reserve() -> u64 {
    return 0;
}

@total fn v2r_rd_hold(slot: u64) -> u64 {
    return 0;
}

@total fn v2r_rd_advance(slot: u64) -> u64 {
    return 1;
}

@total fn v2r_rd_release(slot: u64) -> u64 {
    return 0;
}
