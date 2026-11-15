// node/rpc_pool.tl's block builder hand-off where there is no builder (the
// follower): transactions stay in the RPC pool alone. A validator links
// node/val_rpc.tl instead.
fn pl_sink_add(p: u64, n: u64, h32: u64) -> u64 {
    return 0;
}

fn pl_sink_del(h32: u64) -> u64 {
    return 0;
}

@total fn pl_sink_lost() -> u64 {
    return 0;
}

// No sender recovery workers: node/rpc_pool.tl recovers every sender itself.
@total fn pl_rec_on() -> u64 {
    return 0;
}

@total fn pl_rec_batch() -> u64 {
    return 0;
}

@total fn pl_rec_post(p: u64, n: u64, h32: u64) -> u64 {
    return 0;
}

@total fn pl_rec_take(h32: u64, out20: u64) -> u64 {
    return 99;
}

// No front workers' hashes (node/val_rpc.tl pl_hash_take).
@total fn pl_hash_take(n: u64, out32: u64) -> u64 {
    return 0;
}

// No peers' senders (node/val_rpc.tl pl_claim_take).
@total fn pl_claim_take(h32: u64, out20: u64) -> u64 {
    return 99;
}

// No builder sender cache (node/mempool.tl sc_*).
@total fn pl_sc_take(h32: u64, out20: u64) -> u64 {
    return 99;
}

@total fn pl_sc_note(t: u64, h32: u64, from20: u64) -> u64 {
    return 0;
}
@legacy;
