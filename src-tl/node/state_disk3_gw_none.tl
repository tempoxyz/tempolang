// state_disk3_gw_none.tl: node/state_disk3_gw.tl's calls in disk3 builds
// without xe's general tier (node/sources.sh: every disk3 build but
// STATE_FILES=xe XE_COLD=disk3). Phase 2 never turns on there
// (d3_xe_p2_on is 0), so none is reached.

@deterministic;

@total @span(addr20, 20, bal32, 32, codehash32, 32) fn d3g_account(addr20: u64, bal32: u64, codehash32: CodeHash) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20, slot32, 32, out32, 32) fn d3g_sload(addr20: u64, slot32: u64, out32: u64) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20, out32, 32) fn d3g_cc(addr20: u64, out32: u64) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20) fn d3g_exists(addr20: u64) -> u64 { return 0; }
@total @span(addr20, 20) fn d3g_has_storage(addr20: u64) -> u64 { return 0; }
@total @span(addr20, 20, bal32, 32, codehash32, 32) fn d3g_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: CodeHash) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20, slot32, 32, val32, 32) fn d3g_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20, ch32, 32) fn d3g_set_ch(addr20: u64, ch32: u64) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20, h32, 32) fn d3g_set_cc(addr20: u64, h32: u64) -> u64 { return IfRes.Unavailable; }
@total @span(addr20, 20) fn d3g_destroy(addr20: u64) -> u64 { return IfRes.Unavailable; }
@total fn d3g_checkpoint() -> u64 { return 0; }
@total fn d3g_revert(cp: u64) -> u64 { return IfRes.Unavailable; }
@total fn d3g_begin(number: BlockNum) -> u64 { return 0; }
@total fn d3g_reject(off: Off, n: Len) -> u64 { return 0; }

@total fn d3g_drop(kid: u64) -> u64 {
    return 0;
}
