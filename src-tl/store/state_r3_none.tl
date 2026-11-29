// state_r3_none.tl: the r3 seam of store/state.tl and node/state_full.tl
// (store/state_r3.tl, prefix sr3_) in builds without the r3 engine (every
// build but node/sources.sh's STATE_FILES=full with FULL_R3=1): st_r3 stays
// 0, so state_root roots through the mpt_mem tries, sr3_root is never
// reached, and this process always roots.

fn sr3_root() -> u64 {
    exit(88);
    return 0;
}

fn sr3_rebase() -> u64 {
    return 0;
}

@total fn sr3_here() -> u64 {
    return 1;
}

// TL_FULL_R3 is not read here: off.
@total fn sr3_cfg() -> u64 {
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
