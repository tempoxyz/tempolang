// node/rpc.tl over the full state (node/state_full.tl): every account and
// slot of the head is known.
fn rpc_acct_known(a20: u64) -> u64 {
    return 1;
}

// node/spv.tl's mempool loop after each intake slice (disk3 reads the
// slice's transactions ahead; nothing here).
@total fn rpc_admit_flush() -> u64 {
    return 0;
}

@total fn rpc_sim_missed() -> u64 {
    return 0;
}

fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    return 1;
}

// M lines (upstream proof nodes for the witness build) add nothing here.
fn witness_more(p: u64, n: u64) -> u64 {
    return 0;
}

// Admission sharded by sender (TL_SPV_SHARDS, node/spv.tl): over the full
// state each shard replays the stream into its own copy, so it needs no
// reader slot (1: go on).
@total fn rpc_shard_slot() -> u64 {
    return 1;
}

@total fn rpc_shard_child(slot: u64) -> u64 {
    return 0;
}
