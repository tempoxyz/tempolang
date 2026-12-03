// state_disk3_gw.tl: disk3's calls into xe's general tier under phase 2
// (xe/xe_gw_d3.tl, docs/engine/state_iface.md section 7.1), prefix d3g_. Linked
// into STATE_FILES=xe XE_COLD=disk3 builds (node/sources.sh, D3_XE_IN_XE=1);
// every other disk3 build links node/state_disk3_gw_none.tl, whose calls are
// never reached (phase 2 never turns on there). L only: node/state_disk3.tl's
// bk_state_* call these while d3_xe_p2_on() is 1, in place of the record
// table and its versions.

@deterministic;

const D3G_SITE = 37;              // xs_own's site
// L's owner token, taken at each block's open (d3g_begin): the calls below
// run under the EVM's call cycle, where an xs_own call would cost every
// owner check a depth counter (docs/ARCHITECTURE.md, r10)
var d3g_own: XsOwn;

@span(addr20, 20, bal32, 32, codehash32, 32) fn d3g_account(addr20: u64, bal32: u64, codehash32: CodeHash) -> u64 {
    return xg_account(d3g_own, addr20, bal32, codehash32, bufaddr(d3_kempty));
}

@span(addr20, 20, slot32, 32, out32, 32) fn d3g_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    return xg_sload(d3g_own, addr20, slot32, out32);
}

@span(addr20, 20, out32, 32) fn d3g_cc(addr20: u64, out32: u64) -> u64 {
    return xg_cc(d3g_own, addr20, out32);
}

@span(addr20, 20) fn d3g_exists(addr20: u64) -> u64 {
    return xg_exists(d3g_own, addr20);
}

@span(addr20, 20) fn d3g_has_storage(addr20: u64) -> u64 {
    return xg_has_storage(d3g_own, addr20);
}

@span(addr20, 20, bal32, 32, codehash32, 32) fn d3g_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: CodeHash) -> u64 {
    if std_bytes_is_zero32(codehash32) == 1 {
        d3_xe_nm_wguard(addr20, 4);
    }
    return xg_set_account(d3g_own, addr20, nonce, bal32, codehash32);
}

@span(addr20, 20, slot32, 32, val32, 32) fn d3g_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    d3_xe_nm_wguard(addr20, 2);
    return xg_sstore(d3g_own, addr20, slot32, val32);
}

@span(addr20, 20, ch32, 32) fn d3g_set_ch(addr20: u64, ch32: u64) -> u64 {
    return xg_set_ch(d3g_own, addr20, ch32);
}

@span(addr20, 20, h32, 32) fn d3g_set_cc(addr20: u64, h32: u64) -> u64 {
    return xg_set_cc(d3g_own, addr20, h32);
}

@span(addr20, 20) fn d3g_destroy(addr20: u64) -> u64 {
    d3_xe_nm_wguard(addr20, 3);
    return xg_destroy(d3g_own, addr20);
}

fn d3g_checkpoint() -> u64 {
    return xg_checkpoint();
}

fn d3g_revert(cp: u64) -> u64 {
    return xg_revert(cp);
}

fn d3g_begin(number: BlockNum) -> u64 {
    d3g_own = xs_own(D3G_SITE);
    return xg_begin_block(number);
}

fn d3g_reject(off: Off, n: Len) -> u64 {
    return xg_reject(off, n);
}

// xe_gw_d3.tl's hand-over of an account whose stored storage the fill did not
// know: the store's answer at the committed head (phase 2 keeps no disk3
// overlay, so that is the account's before xe's writes).
@span(addr20, 20) fn d3g_cold_hasst(addr20: u64) -> u64 {
    return d3_hasst1(addr20);
}

// A reclaimed kid's tip cell dropped (node/state_disk3_xe.tl d3e_p2_release).
fn d3g_drop(kid: u64) -> u64 {
    return xg_drop(kid);
}
