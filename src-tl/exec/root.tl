// tl-exec root.tl: the post-state root for the state tests, over
// tl-store's state_root.tl (sr_*; built with store/rlp.tl and store/mpt.tl,
// see build.d/30-store.list). Prefix er_.
//   er_root(out32)   the secure state trie root over every live account
// Storage is walked straight over state.tl's slot table (sx_ent, as
// sto_slot does, but in one pass per account instead of one per slot).

var er_buf: u64;

// store/mpt.tl and store/state_root.tl hash with st_keccak256; exec builds
// without store/keccak.tl and routes it to crypto/keccak.tl.
fn st_keccak256(src: u64, n: u64, dst: u64) -> u64 {
    return keccak256(src, n, dst);
}

// Init phase: er_buf, and tl-store's one-time allocations (mpt_init and
// sr_begin's sr_buf; sr_begin is idempotent apart from them).
fn er_init() -> u64 {
    if er_buf == 0 {
        er_buf = arena_alloc(256);
        sr_begin();
    }
    return 0;
}

fn er_root(out32: u64) -> u64 {
    sr_begin();
    let c = acct_count();
    let i = 0;
    while i < c fuel SX_MAXA {
        if acct_live(i) {
            w_to_be(er_buf, 0, acct_addr(i));
            w_to_be(er_buf, 32, acct_balance(i));
            keccak256(acct_code(i), acct_code_len(i), er_buf + 64);
            sr_account(er_buf + 12, acct_nonce(i), er_buf + 32, er_buf + 64);
            let e = 0;
            while e < sx_sn fuel SX_MAXS {
                let a = sx_ent(e);
                if load64(a) == i && sx_wiszero(a + 40) == 0 {
                    w_to_be(er_buf, 96, a + 8);
                    w_to_be(er_buf, 128, a + 40);
                    sr_slot(er_buf + 96, er_buf + 128);
                }
                e = e + 1;
            }
        }
        i = i + 1;
    }
    sr_root(out32);
    return 0;
}
