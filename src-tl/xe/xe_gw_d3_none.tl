// xe_gw_d3_none.tl: xe_gw_d3.tl's entries with phase 2 off (TL_XE_D3P2=0 or
// not linked): the hot segment's xn_wr calls xg_tip_set beside its xw_put,
// which keeps nothing here. docs/engine/state_iface.md section 7.1.

@deterministic;

@total @span(v32, 32) fn xg_tip_set(kid: u64, kind: XsKind, v32: u64) -> u64 {
    return 0;
}

@total fn xg_active() -> u64 {
    return 0;
}
