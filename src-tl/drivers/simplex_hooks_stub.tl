// Stub node hooks for the Simplex voter (tests and the observer): proposes a
// digest made of (view, parent bytes), accepts every proposal and
// certification unless told otherwise, and counts finalized digests.
var hk_fin_n: u64;
var hk_propose_ctr: u64;
var hk_verify_rc: u64;
var hk_certify_rc: u64;

fn node_propose(parent: u64, view: u64, out: u64) -> u64 {
    hk_propose_ctr = hk_propose_ctr + 1;
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, 0);
        i = i + 1;
    }
    sx_put64(out, view);
    sx_put64(out + 8, load64(parent) & 0xffffffff);
    store8(out + 31, 0x5a);
    return 1;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    if hk_verify_rc == 0 {
        return 1;
    }
    return hk_verify_rc - 1;
}

fn node_certify(digest: u64) -> u64 {
    if hk_certify_rc == 0 {
        return 1;
    }
    return hk_certify_rc - 1;
}

fn node_finalized(digest: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    hk_fin_n = hk_fin_n + 1;
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}
