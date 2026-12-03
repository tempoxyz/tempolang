// rpc_state_disk3.tl: node/rpc.tl's state seam over STATE_FILES=disk3
// (node/rpc_files.sh links it in place of node/rpc_state_full.tl): every
// account and slot of the head is known, as over the full state. One call
// more: node/rpc_pool.tl's pl_admit asks rpc_acct_known of the sender it
// just recovered (pl_from20) for the transaction it decoded (pl_t), right
// before it validates it, and that is where disk3 reads the transaction's
// cold keys ahead into the validator's side table (node/state_disk3_pfb.tl
// d3pf_admit: only in the split mempool process with TL_V3_PF on, else
// nothing). node/rpc.tl's own calls name rpc_a20 and read nothing ahead.

@deterministic;

fn rpc_acct_known(a20: u64) -> u64 {
    if a20 == bufaddr(pl_from20) {
        d3pf_admit(pl_t, mpt_sl(bufaddr(pl_from20), 32, 0, 20));
    }
    return 1;
}

// node/spv.tl's mempool loop after each intake slice: the slice's
// admitted transactions read ahead (node/state_disk3_pfb.tl d3pf_aflush).
fn rpc_admit_flush() -> u64 {
    return d3pf_aflush();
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
