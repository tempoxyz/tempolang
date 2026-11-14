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

fn exec_block_end(env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// No parallel execution without tl-exec: every tx runs on the committer.
fn exec_par_run(tx: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    return 0;
}

fn exec_par_commit(rec: u64, env: u64) -> u64 {
    return IF_INVALID;
}

fn exec_par_sync() -> u64 {
    return 0;
}

fn exec_par_canary(on: u64) -> u64 {
    return 0;
}

fn exec_par_stat(i: u64) -> u64 {
    return 0;
}

// The chain's genesis hardfork; nothing to tell a stub exec.
fn exec_genesis_fork(hf: u64) -> u64 {
    return 0;
}

fn exec_par_begin(on: u64) -> u64 {
    return 0;
}

fn exec_par_keep(on: u64) -> u64 {
    return 0;
}

fn exec_par_full(on: u64) -> u64 {
    return 0;
}
@legacy;
