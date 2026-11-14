// node/rpc.tl over the prestate table (node/state_store.tl): the head's
// state is known only for what the last block's prestate (A / S lines) and
// writes hold; anything else would read as empty, so the RPC answers
// "state unavailable" for it instead.
fn rpc_acct_known(a20: u64) -> u64 {
    sv_init();
    return sv_find(a20) != SV_NONE;
}

// 1 when the open simulated block read state the witness did not carry
// (it read as empty): node/rpc_call.tl answers "state unavailable".
fn rpc_sim_missed() -> u64 {
    return wt_missing > ws_beg_miss;
}

fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    sv_init();
    let a = sv_find(a20);
    if a == SV_NONE {
        return 0;
    }
    if ss_find(a, k32) != SV_NONE {
        return 1;
    }
    return sv_wiped[a];
}
