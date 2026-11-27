// Stub execution hooks (node/iface.tl documents them). Replaced by tl-exec's
// src-tl/exec/node_adapter.tl when that is in the tree (check.sh picks it).

// No fast lanes without tl-exec (node/handler_ft.tl's counts).
@total fn hd_ft_take(k: u64) -> u64 {
    return 0;
}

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

fn exec_par_commit(rec: u64, n: u64, env: u64) -> u64 {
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

@total fn exec_par_dspan(b: u64, e: u64) -> u64 {
    return 0;
}

@total fn exec_par_ooff() -> u64 {
    return 0;
}

fn px_onote_a(a20: u64, what: u64) -> u64 {
    return 0;
}

fn exec_par_onote(a20: u64, k32: u64, what: u64) -> u64 {
    return 0;
}

@total fn exec_par_own(w1: u64) -> u64 {
    return 0;
}

fn exec_par_ofore(rec: u64, n: u64) -> u64 {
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

@total fn exec_par_fidx(x: u64, xn: u64) -> u64 {
    return 0;
}

fn exec_par_index(rec: u64, n: u64, out: u64, room: u64) -> u64 {
    return 0;
}

fn exec_par_wkeys(rec: u64, n: u64, out: u64, ob: u64) -> u64 {
    return ob / 8 + 1;
}

fn exec_par_kinit(tab: u64, cap: u64) -> u64 {
    return 0;
}

fn exec_par_kput(tab: u64, x: u64, w: u64) -> u64 {
    return 0;
}

fn exec_par_cls(rec: u64, n: u64, tabs: u64, tn: u64, nw: u64, w: u64) -> u64 {
    return 2;
}
// No merge commit without tl-exec (node/handler_pm.tl).
fn pm_init(on: u64) -> u64 {
    return 0;
}
var pm_rv: u64;
fn pm_wbuild(mem: u64, memn: u64, w: u64, n: u64, sys: u64, sysn: u64, tg: u64, tgn: u64, x0: u64, gen: u64) -> u64 {
    return 0;
}
fn pm_wfinish(mem: u64, memn: u64, w: u64, nw: u64, n: u64, gen: u64, ro: u64, room: u64, ok: u64) -> u64 {
    return 0;
}
fn pm_word(w: u64, k: u64) -> u64 {
    return 0;
}
fn pm_wfirst(nw: u64, k: u64, g: u64) -> u64 {
    return 0;
}
fn pm_plan(mem: u64, memn: u64, nw: u64, n: u64, sys: u64, sysn: u64, skip: u64, skipn: u64, ok: u64, rq: u64) -> u64 {
    return 0;
}
fn pm_wroot(mem: u64, memn: u64, w: u64, nw: u64, n: u64, gen: u64) -> u64 {
    return 0;
}
fn pm_ty(k: u64, ty: u64, g: u64) -> u64 {
    return 0;
}
fn pm_rskip() -> u64 {
    return 0;
}
fn pm_rtake(out32: u64) -> u64 {
    return 0;
}
fn pm_ready(nw: u64, gen: u64) -> u64 {
    return 2;
}
fn pm_tx(mem: u64, memn: u64, k: u64, env: u64, need: u64, snd: u64) -> u64 {
    return IF_UNAVAILABLE;
}
fn pm_end(mem: u64, memn: u64, cut: u64, n: u64, env: u64, bl: u64) -> u64 {
    return IF_UNAVAILABLE;
}
fn pm_summary() -> u64 {
    return 0;
}
@legacy;
