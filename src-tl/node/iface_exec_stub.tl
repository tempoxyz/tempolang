// Stub execution hooks (node/iface.tl documents them). Replaced by tl-exec's
// src-tl/exec/node_adapter.tl when that is in the tree (check.sh picks it).

fn exec_start() -> u64 {
    return IF_UNAVAILABLE;
}

fn exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

@total fn exec_block_begin(env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

@total fn exec_block_end(env: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// No parallel execution without tl-exec: every tx runs on the committer.
fn exec_par_run(tx: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    return 0;
}

// No exec hash indexes to refresh in a worker.
fn exec_fork_wipe(on: u64) -> u64 {
    return 0;
}

fn exec_fork_fresh() -> u64 {
    return 0;
}

fn exec_nocow_fresh() -> u64 {
    return 0;
}

@total fn exec_par_hints(on: u64) -> u64 {
    return 0;
}

fn exec_par_pf(rec: u64) -> u64 {
    return 0;
}

fn exec_par_commit(rec: u64, env: u64) -> u64 {
    return IF_INVALID;
}

@total fn exec_par_omode(m: u64) -> u64 {
    return 0;
}

@total fn exec_par_smode(m: u64, wk: u64) -> u64 {
    return 0;
}

@total fn exec_par_ostat(i: u64) -> u64 {
    return 0;
}

@total fn exec_par_rok() -> u64 {
    return 0;
}

fn exec_par_oclear(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_ooff() -> u64 {
    return 0;
}

fn exec_par_onote(a20: u64, k32: u64, what: u64) -> u64 {
    return 0;
}

@total fn exec_par_own(w1: u64) -> u64 {
    return 0;
}

fn exec_par_ofore(rec: u64) -> u64 {
    return 0;
}

fn exec_par_sync() -> u64 {
    return 0;
}

@total fn exec_par_canary(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_stat(i: u64) -> u64 {
    return 0;
}

// The chain's genesis hardfork; nothing to tell a stub exec.
@total fn exec_genesis_fork(hf: u64) -> u64 {
    return 0;
}

fn exec_par_begin(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_keep(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_full(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_time(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_fast(on: u64) -> u64 {
    return 0;
}

@total fn exec_par_fidx(x: u64) -> u64 {
    return 0;
}

fn exec_par_index(rec: u64, out: u64, room: u64) -> u64 {
    return 0;
}

fn exec_par_wkeys(rec: u64, out: u64, cap: u64) -> u64 {
    return cap + 1;
}

fn exec_par_kinit(tab: u64, cap: u64) -> u64 {
    return 0;
}

fn exec_par_kput(tab: u64, x: u64, w: u64) -> u64 {
    return 0;
}

fn exec_par_cls(rec: u64, tabs: u64, stride: u64, n: u64, w: u64) -> u64 {
    return 2;
}

fn exec_par_pforeign(rec: u64, tab: u64, buf: u64, cap: u64) -> u64 {
    return cap + 1;
}

@total fn exec_par_trusted(on: u64) -> u64 {
    return 0;
}
fn exec_pc_tput(rec: u64, tab: u64, de: u64, dcap: u64) -> u64 {
    return 2;
}

fn exec_pc_cls(rec: u64, tabs: u64, stride: u64, n: u64, dstride: u64, set: u64, can: u64) -> u64 {
    return 2;
}

fn exec_pc_overlay(on: u64) -> u64 {
    return 0;
}

fn exec_pc_lfill(lst: u64, cap: u64) -> u64 {
    return cap + 1;
}

fn exec_pc_apply(lst: u64, n: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn exec_pc_take(rec: u64, env: u64) -> u64 {
    return IF_INVALID;
}
@legacy;
