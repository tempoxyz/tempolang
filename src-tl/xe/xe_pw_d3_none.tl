// xe_pw_d3_none.tl: xe_pw.tl's entries over disk3 (STATE_FILES=xe
// XE_COLD=disk3, node/sources.sh), which has none of store/state.tl's
// shared slot slab, journal or dirty list the helpers write through: TL_PW
// is off here, so every entry returns at once and x3_put_nonce_at writes
// its records itself (pw_post's XE_U64: not posted).

@deterministic;

var pw_nw: u64;
var pw_n_job: u64;
var pw_n_wus: u64;
var pw_n_us: u64;
var pw_n_fb: u64;
var pw_n_stg: u64;
var pw_why: u64;

@total fn pw_env() -> u64 {
    return 0;
}

@total fn pw_pre() -> u64 {
    return 0;
}

@total fn pw_live() -> u64 {
    return 0;
}

@total fn pw_start() -> u64 {
    return 0;
}

@total @span(nm, 20) fn pw_post(h0: u64, h: u64, nm: u64) -> u64 {
    return XE_U64;
}

@total fn pw_join() -> u64 {
    return XE_U64;
}
