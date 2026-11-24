// v2_root_rd.tl: store/v2_root.tl's root workers as forked readers of the
// node's view (store/v2_merge.tl's reader API, docs/DISK_NODE.md 9.6), so a
// worker computes an ahead bucket's base (the delta layers' leaves of its
// range and the pages under them) itself. Linked where store/v2_merge.tl
// is; store/v2_root_rd_stub.tl elsewhere (no reader slots: the node plans
// every base).

// A reader slot for a worker about to be forked: its id + 1, or 0.
fn v2r_rd_reserve() -> u64 {
    return v2e_reserve();
}

// In the worker: 1 when it now holds slot (its reads are soft).
fn v2r_rd_hold(slot: u64) -> u64 {
    v2_rd_on();
    return v2e_hold(slot);
}

// In the worker: its view moved to the node's published one: 0, or 1.
fn v2r_rd_advance(slot: u64) -> u64 {
    return v2e_advance(slot);
}

// In the node, once the worker is reaped.
fn v2r_rd_release(slot: u64) -> u64 {
    return v2e_release(slot);
}
