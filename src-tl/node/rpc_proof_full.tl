// node/rpc_proof.tl's seam (pf_*) over the full state (node/state_full.tl
// on store/state.tl): the account trie (st_atrie) and each account's storage
// trie (its record's ST_A_SNODE) are mpt_mem.tl tries that state_root keeps
// in step with the tables, so a proof is the encoding of every node on the
// key's path, read off the tries as they stand at the head. Every account
// and slot is known: nothing answers unavailable. An older block's proofs
// come from the same tries with the state positioned at that block
// (state_full.tl's history: the records of every block since then written
// back to their values before, state_root, and forward again after).

var pf_nib: u64;      // 64 nibbles of the hashed key
var pf_h: u64;        // 64 scratch
var pf_head_root: u64; // 32: the head's root (pf_ready)

fn pf_ready() -> u64 {
    if pf_nib == 0 {
        pf_nib = arena_alloc(64);
        pf_h = arena_alloc(64);
        pf_head_root = arena_alloc(32);
    }
    // a no-op after a block's own state_root; after an eth_call's abort it
    // replays the restored records (same values) into the tries
    if state_root(pf_h) != IF_OK {
        return 1;
    }
    st_cp32(pf_head_root, pf_h);
    return 0;
}

// Positions the state at block b, whose header names state root root32:
// 0 done (the tries are b's), 1 unavailable (the history does not reach
// it, or the root differs; the state is back at the head).
fn pf_goto(b: u64, root32: u64) -> u64 {
    if sfh_goto(b) != 0 {
        return 1;
    }
    if state_root(pf_h) != IF_OK || mem_eq(pf_h, root32, 32) == 0 {
        pf_home();
        return 1;
    }
    return 0;
}

// Back at the head after pf_goto (a no-op otherwise); the head's root must
// come back, or the state is no longer the chain's.
fn pf_home() -> u64 {
    if sfh_pos == 0 {
        return 0;
    }
    st_cp32(pf_h + 32, pf_head_root);
    sfh_home();
    if state_root(pf_h) != IF_OK || mem_eq(pf_h, pf_h + 32, 32) == 0 {
        exit(93);
    }
    return 0;
}

// The oldest block pf_goto can reach (the head when none older), or
// 2^64 - 1 before the first block.
fn pf_oldest() -> u64 {
    return sfh_oldest();
}

// The account record of addr20 when it exists, else 0.
fn pf_rec(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        return 0;
    }
    return a;
}

// 1 exists (fields into pf_nonce, pf_bal, pf_ch, pf_sroot), 0 absent (all
// zero, as reth answers an absent account).
fn pf_account(addr20: u64) -> u64 {
    let a = pf_rec(addr20);
    if a == 0 {
        pf_nonce = 0;
        st_zero32(bufaddr(pf_bal));
        st_zero32(bufaddr(pf_ch));
        st_zero32(bufaddr(pf_sroot));
        return 0;
    }
    pf_nonce = load64(a + ST_A_NONCE);
    st_cp32(bufaddr(pf_bal), a + ST_A_BAL);
    st_cp32(bufaddr(pf_ch), a + ST_A_CH);
    let save = mm_root_node;
    mm_root_node = load64(a + ST_A_SNODE);
    mm_root(bufaddr(pf_sroot));
    mm_root_node = save;
    return 1;
}

// Writes (rj_hex) every node on the path of keccak(k, kl) in the trie n.
fn pf_walk(n: u64, k: u64, kl: u64) -> u64 {
    keccak256(k, kl, pf_h);
    let i = 0;
    while i < 32 fuel 32 {
        store8(pf_nib + 2 * i, load8(pf_h + i) >> 4);
        store8(pf_nib + 2 * i + 1, load8(pf_h + i) & 15);
        i = i + 1;
    }
    let d = 0;
    while n != 0 fuel 130 {
        let save = mpt_sp;
        let eb = mm_bound(n);
        let e = mpt_alloc(eb);
        let el = mm_enc(n, e, eb);
        rj_hex(e, el);
        mpt_sp = save;
        let t = mm_w(n, 0);
        if t == MM_BRANCH {
            if d >= 64 {
                return 0;
            }
            n = mm_w(n, MM_CH + load8(pf_nib + d));
            d = d + 1;
        } else if t == MM_EXT {
            let pl = mm_w(n, MM_PL);
            if d + pl > 64 || mem_eq(mm_w(n, MM_PA), pf_nib + d, pl) == 0 {
                return 0;
            }
            d = d + pl;
            n = mm_w(n, MM_XC);
        } else {
            return 0;
        }
    }
    return 0;
}

fn pf_acct_nodes(addr20: u64) -> u64 {
    return pf_walk(st_atrie, addr20, 20);
}

fn pf_slot(addr20: u64, key32: u64, out32: u64) -> u64 {
    if state_sload(addr20, key32, out32) != IF_OK {
        return 1;
    }
    return 0;
}

fn pf_slot_nodes(addr20: u64, key32: u64) -> u64 {
    let a = pf_rec(addr20);
    if a == 0 {
        return 0;
    }
    return pf_walk(load64(a + ST_A_SNODE), key32, 32);
}
@legacy;
