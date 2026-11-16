// Stub node hooks for the Simplex voter (tests and the observer): proposes a
// digest made of (view, parent bytes), accepts every proposal and
// certification unless told otherwise, and counts finalized digests.
var hk_fin_n: u64;
var hk_propose_ctr: u64;
var hk_verify_rc: u64;
var hk_certify_rc: u64;
var hk_block_n: u64;
// The voter's hook context at the last node_verify / node_certify /
// node_propose (sx_hook_*), and that call's leader key (sx_participant_pk).
var hk_view: u64;
var hk_parent_view: u64;
var hk_leader: u64;
var hk_leader_pk: u64;
var hk_leader_pk_ok: u64;

fn hk_note() -> u64 {
    hk_view = sx_hook_view;
    hk_parent_view = sx_hook_parent_view;
    hk_leader = sx_hook_leader;
    if hk_leader_pk == 0 {
        hk_leader_pk = arena_alloc(32);
    }
    hk_leader_pk_ok = sx_participant_pk(sx_hook_leader, hk_leader_pk);
    return 0;
}

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    hk_note();
    hk_propose_ctr = hk_propose_ctr + 1;
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, 0);
        i = i + 1;
    }
    mem_put_le64(out, view);
    mem_put_le64(out + 8, load64(parent) & 0xffffffff);
    store8(out + 31, 0x5a);
    return 1;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    hk_note();
    if hk_verify_rc == 0 {
        return 1;
    }
    return hk_verify_rc - 1;
}

fn node_certify(digest: u64) -> u64 {
    hk_note();
    if hk_certify_rc == 0 {
        return 1;
    }
    return hk_certify_rc - 1;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    hk_block_n = hk_block_n + 1;
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    hk_fin_n = hk_fin_n + 1;
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}
@legacy;
