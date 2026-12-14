// state_r3_none.tl: the r3 seam of store/state.tl and node/state_full.tl
// (store/state_r3.tl, prefix sr3_) in builds without the r3 engine (every
// build but node/sources.sh's STATE_FILES=full with FULL_R3=1): st_r3 stays
// 0, so state_root roots through the mpt_mem tries, sr3_root is never
// reached, and this process always roots.

@deterministic;

fn sr3_root() -> ! {
    exit(88);
    return 0;
}

fn sr3_rebase() -> u64 {
    return 0;
}

// The deferred root's halves (state_r3.tl's API): the root at once, kept
// for the latest ticket.
var sr3_prt: [u8; 32];
var sr3_seq: u64;

fn sr3_post() -> u64 {
    if state_root(bufaddr(sr3_prt)) != IfRes.Ok {
        return 0;
    }
    sr3_seq = wadd(sr3_seq, 1);
    return sr3_seq;
}

@span(out32, 32) fn sr3_take(t: u64, out32: u64) -> u64 {
    if t == 0 || t != sr3_seq {
        exit(74);
    }
    st_cp32(out32, bufaddr(sr3_prt));
    return 0;
}

// Nothing is ever posted.
@total fn sr3_wait() -> u64 {
    return 0;
}

@total fn sr3_here() -> u64 {
    return 1;
}

// TL_FULL_R3 is not read here: off.
@total fn sr3_cfg() -> u64 {
    return 0;
}

// Nothing of r3's to make at startup (node/state_full.tl st_warm).
@total fn sr3_prep() -> u64 {
    return 0;
}

// No pool shared with r3's workers (store/state.tl's loads).
@total fn sr3_reshare() -> u64 {
    return 0;
}

// The tries are the root's already.
@total fn sr3_mm_cur() -> u64 {
    return 0;
}

// st_img_ready (node/snap.tl's image check).
@total fn sr3_img_ready() -> u64 {
    return st_img_ready();
}

// Counters for the node's lines (state_r3.tl's): none without the engine.
@total fn sr3_stat(k: u64) -> u64 {
    return 0;
}

// No engine: nothing streams mid-block.
@total fn sr3_early() -> u64 {
    return 0;
}

// No engine: the parties' records are marked dirty (xe/xe_x4.tl x4p_*).
@total fn sr3_pa_ok(n: u64) -> u64 {
    return 0;
}
@total @span(owner, 32, hslot, 32, val, 32) fn sr3_pa_slot(owner: u64, hslot: u64, val: u64, s: u64, pend: u64) -> u64 {
    return 0;
}
@total fn sr3_pa_end() -> u64 {
    return 0;
}
@total fn sr3_pa_pend(n: u64) -> u64 {
    return 0;
}

// No engine: no workers read the tries (state_r3.tl's pool generation).
@total fn sr3_pool_w() -> u64 {
    return 0;
}

// Proofs: the tries answer (state_r3.tl's sr3_pf_*; mode 0, so the rest is
// never called).
@total fn sr3_pf_mode() -> u64 {
    return 0;
}

fn sr3_pf_begin() -> u64 {
    return 0;
}

@span(addr20, 20, key32, 32) fn sr3_pf_add(st: u64, addr20: u64, key32: u64) -> u64 {
    return 1;
}

fn sr3_pf_run() -> u64 {
    return 1;
}

@span(want32, 32, out, cap) fn sr3_pf_get(i: u64, want32: u64, out: u64, cap: u64) -> u64 {
    return 1;
}

@span(out32, 32) fn sr3_pf_sroot(out32: u64) -> u64 {
    return 0;
}

// TL_XE_FYIELD's sleep (store/state_r3.tl): no r3, no close to sleep through.
fn sr3_fy_wait(max_ns: u64) -> u64 {
    return 0;
}

// r3 worker w's pid (store/state_r3.tl): no r3, no workers.
@total fn sr3_wpid(w: u64) -> u64 {
    return 0;
}

// No engine: nothing to start.
@total fn sr3_start_idle() -> u64 {
    return 0;
}

// No engine: nothing to detach or repin (xe/xe_x4.tl x4s_*).
@total fn sr3_detach() -> u64 {
    return 0;
}
@total fn sr3_repin() -> u64 {
    return 0;
}

// No engine, no state process (store/state_r3.tl sr3_xrd): the tables answer.
@total @span(addr20, 20, slot32, 32, out32, 32) fn sr3_xrd(addr20: u64, slot32: u64, out32: u64) -> u64 {
    return 0;
}
