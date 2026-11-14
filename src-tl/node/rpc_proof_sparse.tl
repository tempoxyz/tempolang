// node/rpc_proof.tl's seam (pf_*) for the witness build (node/witness.tl,
// node/state_store.tl): proofs are read off the head block's post-state
// trie, which state_store keeps after the block's state_root (ws_post, the
// changed storage tries in ws_post_st) until the next block or eth_call
// opens a block. Its nodes are the parent state's W lines (eth_getProof at
// N - 1 of every account and slot the block touched) with the block's
// writes applied, so every account and slot in the head block's prestate
// (A / S lines) proves exactly, and so does an absent key whose path leaves
// the trie inside revealed nodes; a path that reaches a node the witness
// did not carry is unavailable (the request answers "state unavailable"),
// as is everything after an eth_call or a block whose root could not be
// computed (no W lines: the prestate-only follower).

var pf_nib: u64;      // 64 nibbles of the hashed key
var pf_h: u64;        // 64 scratch
var pf_wv: u64;      // value bytes of the last pf_get
var pf_wvl: u64;

fn pf_ready() -> u64 {
    if pf_nib == 0 {
        pf_nib = arena_alloc(64);
        pf_h = arena_alloc(64);
    }
    if ws_post_ok == 0 || ws_post_gen != ws_gen {
        return 1;
    }
    return 0;
}

// Older blocks: the witness build keeps only the head block's post-state
// trie.
fn pf_goto(b: u64, root32: u64) -> u64 {
    return 1;
}

fn pf_home() -> u64 {
    return 0;
}

fn pf_oldest() -> u64 {
    return 18446744073709551615;
}

fn pf_key_nibs(k: u64, kl: u64) -> u64 {
    keccak256(k, kl, pf_h);
    let i = 0;
    while i < 32 fuel 32 {
        store8(pf_nib + 2 * i, load8(pf_h + i) >> 4);
        store8(pf_nib + 2 * i + 1, load8(pf_h + i) & 15);
        i = i + 1;
    }
    return 0;
}

// Walks trie id along pf_nib, writing every node (emit 1); 1 found (pf_wv,
// pf_wvl), 0 absent, 2 a node is not in the witness.
fn pf_walk(id: u64, emit: u64) -> u64 {
    let d = 0;
    let n = id;
    while 1 fuel 130 {
        n = wt_resolve(n);
        let k = wn_kind[n];
        if k == WK_EMPTY {
            return 0;
        }
        if k == WK_HASH {
            return 2;
        }
        if emit == 1 {
            let save = wt_sp;
            let e = wt_salloc(1300);
            let el = wt_enc(n, e);
            rj_hex(e, el);
            wt_sp = save;
        }
        if k == WK_LEAF {
            if wn_b[n] == 64 - d && mem_eq(wn_a[n], pf_nib + d, 64 - d) == 1 {
                pf_wv = wn_c[n];
                pf_wvl = wn_d[n];
                return 1;
            }
            return 0;
        }
        if k == WK_EXT {
            let pl = wn_b[n];
            if pl > 64 - d || mem_eq(wn_a[n], pf_nib + d, pl) == 0 {
                return 0;
            }
            d = d + pl;
            n = wn_c[n];
        } else {
            if d >= 64 {
                return 0;
            }
            n = load64(wn_a[n] + 8 * load8(pf_nib + d));
            d = d + 1;
        }
    }
    return 2;
}

// 1 exists (pf_nonce, pf_bal, pf_ch, pf_sroot), 0 absent, 2 unavailable.
fn pf_account(addr20: u64) -> u64 {
    pf_key_nibs(addr20, 20);
    let r = pf_walk(ws_post, 0);
    if r != 1 {
        pf_nonce = 0;
        sv_zero(bufaddr(pf_bal), 32);
        sv_zero(bufaddr(pf_ch), 32);
        sv_zero(bufaddr(pf_sroot), 32);
        return r;
    }
    let e = pf_wv + pf_wvl;
    wt_item(pf_wv, e);
    let q = wt_ip;
    let qe = wt_ip + wt_il;
    q = wt_item(q, qe);
    pf_nonce = wt_be(wt_ip, wt_il);
    q = wt_item(q, qe);
    ws_align(bufaddr(pf_bal), wt_ip, wt_il);
    q = wt_item(q, qe);
    mem_copy(bufaddr(pf_sroot), wt_ip, 32);
    q = wt_item(q, qe);
    mem_copy(bufaddr(pf_ch), wt_ip, 32);
    return 1;
}

fn pf_acct_nodes(addr20: u64) -> u64 {
    pf_key_nibs(addr20, 20);
    if pf_walk(ws_post, 1) == 2 {
        return 1;
    }
    return 0;
}

// The account's post-state storage trie: its changed trie, else its storage
// root resolved from the witness.
fn pf_strie(addr20: u64) -> u64 {
    let i = sv_find(addr20);
    if i != SV_NONE {
        let st = load64(ws_post_st + 8 * i);
        if st != 0 {
            return st - 1;
        }
    }
    pf_account(addr20);
    return wt_trie(bufaddr(pf_sroot));
}

fn pf_slot(addr20: u64, key32: u64, out32: u64) -> u64 {
    let t = pf_strie(addr20);
    pf_key_nibs(key32, 32);
    let r = pf_walk(t, 0);
    sv_zero(out32, 32);
    if r == 2 {
        return 1;
    }
    if r == 1 {
        wt_item(pf_wv, pf_wv + pf_wvl);
        if wt_il <= 32 {
            ws_align(out32, wt_ip, wt_il);
        }
    }
    return 0;
}

fn pf_slot_nodes(addr20: u64, key32: u64) -> u64 {
    let t = pf_strie(addr20);
    pf_key_nibs(key32, 32);
    if pf_walk(t, 1) == 2 {
        return 1;
    }
    return 0;
}
