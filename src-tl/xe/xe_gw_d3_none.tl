// xe_gw_d3_none.tl: xe_gw_d3.tl's entries with phase 2 off (TL_XE_D3P2=0 or
// not linked): the hot segment's xn_wr calls xg_tip_set beside its xw_put,
// which keeps nothing here. docs/engine/state_iface.md section 7.1.

@deterministic;

@total @span(v32, 32) fn xg_tip_set(kid: u64, kind: XsKind, v32: u64) -> u64 {
    return 0;
}

@total fn xg_refused() -> u64 {
    return 0;
}

@total fn xg_active() -> u64 {
    return 0;
}

// xe_gw_d3.tl's journal (x3's view of the general tier's writes): none.
@total fn xg_jlen() -> u64 {
    return 0;
}
@total fn xg_jkid(i: u64) -> u64 {
    return 0;
}

// The general tier's tip of (a20, slot32) into out32 (xe_gw_d3.tl): IfRes.Ok
// on an answer, as bk_state_sload. Off: no tip, out32 zeroed,
// IfRes.Unavailable (callers take it only when xg_active() == 1).
@total @span(a20, 20, slot32, 32, out32, 32) fn xg_sload(o: XsOwn, a20: u64, slot32: u64, out32: u64) -> u64 {
    std_bytes_zero32(out32);
    return IfRes.Unavailable;
}

session XwBlock {
    XwOpen: xg_emit;
}

@total fn xg_emit(o: XsOwn, b: XwOpen) -> u64 {
    return 0;
}

@total fn xg_drop(kid: u64) -> u64 {
    return 0;
}

@total @span(kids, kn) fn xg_fill_many(o: XsOwn, kids: u64, kn: u64) -> u64 {
    return 0;
}

@total fn xg_fill_print() -> u64 {
    return 0;
}
