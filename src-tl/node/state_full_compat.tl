// bk_state_destroy for a tl-store state.tl that predates it (state_full.tl's
// build links this file only when STORE_DIR's state.tl has no
// bk_state_destroy; sources.sh STATE_FILES=full). Same semantics as tl-store's
// later one: the account stops existing (nonce 0, balance 0, empty code)
// and every non-zero slot of it is zeroed, all journaled, so state_revert
// to an earlier checkpoint restores the account and its storage, and a
// later write recreates it with empty storage.

fn bk_state_destroy(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 {
        return IF_OK;
    }
    if load64(a + ST_A_EXISTS) == 0 {
        return IF_OK;
    }
    st_jacct(a);
    store64(a + ST_A_EXISTS, 0);
    store64(a + ST_A_NONCE, 0);
    st_zero32(a + ST_A_BAL);
    st_cp32(a + ST_A_CH, st_kempty);
    st_dirty_a(a);
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_is_zero32(s + ST_S_VAL) == 0 {
            st_jslot(s);
            st_zero32(s + ST_S_VAL);
            st_dirty_s(s);
        }
        s = load64(s + ST_S_NEXT);
    }
    return IF_OK;
}

@total fn state_delete_account(addr20: u64) -> u64 {
    return bk_state_destroy(addr20);
}
@legacy;
