// node/rpc.tl over the full state (node/state_full.tl): every account and
// slot of the head is known.
@total fn rpc_acct_known(a20: u64) -> u64 {
    return 1;
}

@total fn rpc_sim_missed() -> u64 {
    return 0;
}

@total fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    return 1;
}

// M lines (upstream proof nodes for the witness build) add nothing here.
@total fn witness_more(p: u64, n: u64) -> u64 {
    return 0;
}
@legacy;
