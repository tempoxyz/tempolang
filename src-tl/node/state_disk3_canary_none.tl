// state_disk3_canary_none.tl: the test-only seam of node/state_disk3_pfb.tl,
// state_disk3_r3.tl and state_disk3_stx.tl in node builds (node/sources.sh
// STATE_FILES=disk3). Each call is a no-op: node builds read no canary knob
// and link no canary code. The test builds (tests/node/state_disk/build.sh)
// link src-tl/tests/d3_canary.tl in its place, which reads TL_D3_R3_CANARY,
// TL_D3_R3_PCAN and TL_V3_PF=9 (and the small sizes TL_D3H_CAP0, TL_D3_EVK
// and TL_D3S_BKR) and puts the bugs tests/node/state_disk3
// must catch into those paths. Linked ahead of the callers, so each call
// inlines to nothing (docs/ARCHITECTURE.md, "Test-only code").

@deterministic;

// r3's start (d3s_start): the knobs, from the environment d3_env_read left
fn d3t_env(n: u64) -> u64 {
    return 0;
}

// the prefetch's side table opened in a new epoch (d3pf_open)
fn d3t_pf_side(on: u64) -> u64 {
    return 0;
}

// the n-th finalization from staging, its root at fr (d3s_fin)
fn d3t_fin(n: u64, fr: u64) -> u64 {
    return 0;
}

// 1: r3's restart streams no layer (d3s_regp)
fn d3t_nocatch() -> u64 {
    return 0;
}

// r3's records of a close copied to the arena at off, n of them (d3s_bk_copy)
fn d3t_bk(off: Off, n: Len) -> u64 {
    return 0;
}

// the state sizes the tests make small (node/state_disk3.tl sb_store_load):
// a node keeps D3H_CAP0, D3S_BKA and an eviction at every idle over budget
fn d3t_sizes() -> u64 {
    return 0;
}

// the stager's copy of them at at, got of them (node/state_disk3_stx.tl)
fn d3t_stx_bk(at: u64, got: u64) -> u64 {
    return 0;
}
