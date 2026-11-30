// The pipeline's store interface (node/pipe.tl's pp_st_defer, pp_st_ready,
// pp_st_attach, pp_st_drop) on the in-memory state with r3's roots
// (store/state_r3.tl's deferred root: sr3_post streams the open block's
// dirty records and closes its root with no wait, a ticket; sr3_take waits
// for it). Linked into STATE_FILES=xe builds over the in-memory state
// (node/sources.sh), where xe's deferred root uses it (src-tl/xe/xe_dfr.tl,
// TL_XE_DEFER=1); node/pipe_st_sf.tl renames the overlays. Where r3 does
// not run (TL_FULL_R3 unset, not started yet, a build without r3:
// store/state_r3_none.tl) sr3_post roots at once and the take returns it.
//   pp_st_defer(num) -> 0 posted, 1 refused (the caller roots at once).
//   pp_st_ready(num) -> 1 while block num's root is posted and not taken.
//   pp_st_attach(num, out32) -> 0 with its root at out32 (the wait for it
//     left), 1 when none is posted.
//   pp_st_drop(num) -> 0: a posted root forgotten (its ticket left: the
//     next root reads it first; a rewind only marks records dirty).
// One root is posted at a time (sr3_post reads the one before first; its
// ticket is then stale), so the caller attaches or drops block N before it
// posts N + 1. TL_PIPE_REFUSE=<k> refuses every k-th post (tests).
// Canary 1 (xdf_canary, the test seam's canary 1; must be caught): the
// third take returns the root taken before it, as a take that read r3's
// root before block N's close would.

@deterministic;

var pps3_num: u64;                 // number + 1 of the posted root, 0 none
var pps3_tk: u64;                  // its ticket
var pps3_n: u64;                   // posts asked
var pps3_k: u64;                   // TL_PIPE_REFUSE (read at the first post; 0 never)
var pps3_kd: u64;
var pps3_kn: [u8; 16] = "TL_PIPE_REFUSE=";
var pps3_can: u64;                 // TL_XE_DEFER_CANARY (read at the first post)
var pps3_nt: u64;                  // takes
var pps3_last: [u8; 32];           // the root taken last

@unrefined("the in-memory store with r3 roots: no refinement checker yet; tests/node/xe_dfr (chains byte for byte against the sequential pipeline, canaries) and tests/node/state_full defer mode check it") fn pp_st_defer(num: u64) -> u64 {
    if pps3_kd == 0 {
        pps3_kd = 1;
        pps3_k = imp_env(bufaddr(pps3_kn), 15, 0);
        pps3_can = xdf_canary();
    }
    pps3_n = wadd(pps3_n, 1);
    if pps3_k > 0 && pps3_n % pps3_k == 0 {
        return 1;
    }
    let t = sr3_post();
    if t == 0 {
        return 1;
    }
    pps3_num = wadd(num, 1);
    pps3_tk = t;
    return 0;
}

@unrefined("the in-memory store with r3 roots: no refinement checker yet; tests/node/xe_dfr (chains byte for byte against the sequential pipeline, canaries) and tests/node/state_full defer mode check it") fn pp_st_ready(num: u64) -> u64 {
    if pps3_num != wadd(num, 1) {
        return 0;
    }
    return 1;
}

@unrefined("the in-memory store with r3 roots: no refinement checker yet; tests/node/xe_dfr (chains byte for byte against the sequential pipeline, canaries) and tests/node/state_full defer mode check it") @span(out32, 32) fn pp_st_attach(num: u64, out32: u64) -> u64 {
    if pps3_num != wadd(num, 1) {
        return 1;
    }
    pps3_num = 0;
    let e = sr3_take(pps3_tk, out32);
    pps3_nt = wadd(pps3_nt, 1);
    if pps3_can == 1 && pps3_nt == 3 {
        mem_copy(out32, bufaddr(pps3_last), 32);
    }
    mem_copy(bufaddr(pps3_last), out32, 32);
    return e;
}

@unrefined("the in-memory store with r3 roots: no refinement checker yet; tests/node/xe_dfr (chains byte for byte against the sequential pipeline, canaries) and tests/node/state_full defer mode check it") fn pp_st_drop(num: u64) -> u64 {
    if pps3_num == wadd(num, 1) {
        pps3_num = 0;
    }
    return 0;
}
