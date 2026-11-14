// node/rpc_proof.tl's seam (pf_*) for the prestate / witness build
// (node/witness.tl, node/state_store.tl): it keeps no trie of the head's
// state to walk, so eth_getProof answers "state unavailable".
fn pf_ready() -> u64 {
    return 1;
}

fn pf_account(addr20: u64) -> u64 {
    return 2;
}

fn pf_acct_nodes(addr20: u64) -> u64 {
    return 1;
}

fn pf_slot(addr20: u64, key32: u64, out32: u64) -> u64 {
    return 1;
}

fn pf_slot_nodes(addr20: u64, key32: u64) -> u64 {
    return 1;
}
