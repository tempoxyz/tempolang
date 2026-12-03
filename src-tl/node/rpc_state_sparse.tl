// node/rpc.tl over the prestate table (node/state_store.tl): the head's
// state is known only for what the last block's prestate (A / S lines) and
// writes hold; anything else would read as empty, so the RPC answers
// "state unavailable" for it instead.
@deterministic;

@span(a20, 20) fn rpc_acct_known(a20: u64) -> u64 {
    sv_init();
    return sv_find(a20) != SV_NONE;
}

// 1 when the open simulated block read state the witness did not carry
// (it read as empty): node/rpc_call.tl answers "state unavailable".
@total fn rpc_sim_missed() -> u64 {
    return wt_missing > ws_beg_miss;
}

// An M line (drivers/node_follow.tl): one RLP trie node of the head
// block's post-state that upstream's eth_getProof returned
// (scripts/node-witness/fetch-proofs.sh) for a path the block's witness
// did not carry. It only joins the witness table (node/witness.tl), keyed
// by each node's keccak: a trie reaches a node only through the hash its
// parent holds, from the post-state root node/rpc_proof_sparse.tl checks
// against the block header, so a node that is not the block's state is
// never read.
var ws_more_n: u64;           // M lines read

fn witness_more(p: u64, n: u64) -> u64 {
    ws_init();
    wt_add(p, n);
    ws_more_n = wadd(ws_more_n, 1);
    return 0;
}

@span(a20, 20, k32, 32) fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    sv_init();
    let a = sv_find(a20);
    if a == SV_NONE || a >= SV_MAXA {
        return 0;
    }
    if ss_find(a, k32) != SV_NONE {
        return 1;
    }
    return sv_wiped[a];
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
