// node/rpc_pool.tl's block builder hand-off where there is no builder (the
// follower): transactions stay in the RPC pool alone. A validator links
// node/val_rpc.tl instead.
fn pl_sink_add(p: u64, n: u64, h32: u64) -> u64 {
    return 0;
}

fn pl_sink_del(h32: u64) -> u64 {
    return 0;
}
@legacy;
