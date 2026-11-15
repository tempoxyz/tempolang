// Stub execution hooks (node/iface.tl documents them). Replaced by tl-exec's
// src-tl/exec/node_adapter.tl when that is in the tree (check.sh picks it).

fn exec_start() -> u64 {
    return IF_UNAVAILABLE;
}

fn exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn exec_block_begin(env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

@total fn exec_block_end(env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// The chain's genesis hardfork; nothing to tell a stub exec.
fn exec_genesis_fork(hf: u64) -> u64 {
    return 0;
}
@legacy;
