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

fn exec_par_commit(rec: u64, env: u64) -> u64 {
    return IF_INVALID;
}

fn exec_par_sync() -> u64 {
    return 0;
}

fn exec_par_sh(k: u64, m: u64, fresh: u64) -> u64 {
    return 0;
}

fn exec_par_own(a20: u64, s32: u64, n: u64) -> u64 {
    return 0;
}

fn exec_par_scheck(rec: u64, k: u64, n: u64) -> u64 {
    return 0;
}

var px_pseg: u64;
var px_pgk: u64;
var px_plgn: u64;
var px_plgr: u64;

fn exec_par_pv(vd: u64) -> u64 {
    return 0;
}

fn exec_par_pos(gk: u64, gen: u64) -> u64 {
    return 0;
}

fn exec_par_local(gk: u64) -> u64 {
    return 0;
}

fn exec_par_pcheck(rec: u64, k: u64, n: u64) -> u64 {
    return 2;
}

fn exec_par_papply(rec: u64, k: u64, n: u64) -> u64 {
    return IF_UNAVAILABLE;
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
@legacy;
