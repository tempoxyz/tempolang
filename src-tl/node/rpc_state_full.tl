// node/rpc.tl over the full state (node/state_full.tl): every account and
// slot of the head is known.
@deterministic;

fn rpc_acct_known(a20: u64) -> u64 {
    return 1;
}

// node/spv.tl's mempool loop after each intake slice (disk3 reads the
// slice's transactions ahead; nothing here).
@run(report) @total fn rpc_admit_flush() -> u64 {
    return 0;
}

@total fn rpc_sim_missed() -> u64 {
    return 0;
}

fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    return 1;
}

// M lines (upstream proof nodes for the witness build) add nothing here.
fn witness_more(p: u64, n: u64) -> u64 {
    return 0;
}

// The block store past the ring (node/rpc_leaf.tl rs_slot, rs_by_hash and
// node/rpc_store.tl rs_tx_by_hash on a miss): an embedder that keeps every
// block (tempoflare's Chain DO) loads it back into the ring and answers
// its slot; this backend keeps none.
@total fn rs_fetch(n: u64) -> u64 {
    return 18446744073709551615;
}

@total @span(h32, 32) fn rs_fetch_hash(h32: u64) -> u64 {
    return 18446744073709551615;
}

@total @span(h32, 32) fn rs_fetch_tx(h32: u64) -> u64 {
    return 18446744073709551615;
}
