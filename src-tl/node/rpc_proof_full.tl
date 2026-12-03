// node/rpc_proof.tl's seam (pf_*) over the full state (node/state_full.tl
// on store/state.tl). A proof is the encoding of every node on the key's
// path, root first, read from one of two places:
//   - the mpt_mem tries (the account trie st_atrie, each account's storage
//     trie at its record's ST_A_SNODE), which state_root keeps at the root
//     when it roots through them (r3 off, or not started yet; an inline r3,
//     a test setting, catches them up with sr3_mm_cur as before);
//   - with r3's roots (TL_FULL_R3=1, store/state_r3.tl), r3's workers: the
//     tries stay at r3's base there, so the request goes to the workers,
//     which answer from their resident tries (sr3_pf_*; store/r3.tl
//     r3_pf_*, docs/engine/r3.md "Proofs") with nothing stopped. Each
//     answer's root node must hash to the root this request expects (the
//     state root, or the storage root in the account's leaf); one that does
//     not is counted (state_r3.tl sr3_stat 15) and the request falls back to
//     the tries caught up to the root (sr3_mm_cur, the old way).
// The batch of a request: the account and its storage keys, up to r3's
// batch size (store/r3.tl R3_PFQ), so one eth_getProof is one round trip
// to the workers (and one more per batch of keys past it). Every account
// and slot is known: nothing answers unavailable. An older block's proofs
// come from the state positioned at that block (state_full.tl's history:
// the records of every block since then written back to their values
// before, state_root, and forward again after), the same way: with r3 that
// state_root closes a root of the restored records, and the proof follows
// it. A process forked after r3 started (node/rpc_workers.tl's read
// workers) has neither tries at the root nor r3's handle: pf_ready answers
// unavailable with rpc_main_need set, and the worker hands the request to
// the process that roots (rwp_req).

@deterministic;

var pf_nib: [u8; 64];      // 64 nibbles of the hashed key
var pf_h: [u8; 32];        // scratch
var pf_head_root: [u8; 32]; // the head's root (pf_ready)
var pf_root: [u8; 32];     // the root of the state the proofs read (the head's, or pf_goto's block's)
// R3: this request's nodes come from r3's workers; Main: from this process.
machine PfR3 {
    Main, R3;
    Main -> R3;
    R3 -> R3;
    * -> Main;
}
var pf_r3: PfR3;
var pf_r3i: u64;           // the batch's first storage key (pf_keys)
var pf_r3n: u64;           // its storage keys
var pf_r3a: u64;           // 1: its request 0 is the account
var pf_r3sr: [u8; 32];     // the account's storage root (its leaf in r3's account trie)
var pf_r3oa: [u8; 65536];  // the account's nodes (sr3_pf_get's layout)
var pf_r3o: [u8; 65536];   // a slot's nodes

// A process that cannot take r3's roots (sr3_here 0: the split validator's
// mempool process, node/spv.tl, forked after r3 started with TL_FULL_R3=1)
// has no proofs and no older blocks: state_root there halts in r3_prod
// (exit 100), which took the mempool process, and with it the whole RPC,
// down on the first eth_getProof or call at an older block while the
// consensus process went on finalizing. Such a request answers unavailable
// (node/rpc.tl rh_goto: "historical state unavailable") instead.
fn pf_ready() -> u64 {
    pf_r3 = PfR3.Main;
    if sr3_pf_mode() == 2 {
        // a read worker forked off r3's producer: the producer answers
        rpc_main_need = RpcMainNeed.Yes;
        return 1;
    }
    // the head positioned first when it is due (state_full.tl ovl_settle:
    // the tries and tables are read here directly)
    ovl_settle();
    // a no-op after a block's own state_root; after an eth_call's abort it
    // roots the restored records (same values)
    if state_root(bufaddr(pf_h)) != IfRes.Ok {
        return 1;
    }
    if sr3_pf_mode() == 1 {
        pf_r3 = PfR3.R3;
    } else {
        // the tries: at the root already, but for an inline r3's
        // (store/state_r3.tl sr3_mm_cur catches them up)
        sr3_mm_cur();
    }
    st_cp32(bufaddr(pf_head_root), bufaddr(pf_h));
    st_cp32(bufaddr(pf_root), bufaddr(pf_h));
    return 0;
}

// Positions the state at block b, whose header names state root root32:
// 0 done (the state is b's), 1 unavailable (the history does not reach
// it, or the root differs; the state is back at the head).
@span(root32, 32) fn pf_goto(b: u64, root32: StateRoot) -> u64 {
    if sr3_here() == 0 || sfh_goto(b) != 0 {
        return 1;
    }
    if state_root(bufaddr(pf_h)) != IfRes.Ok || mem_eq(bufaddr(pf_h), root32, 32) == 0 {
        pf_home();
        return 1;
    }
    if pf_r3 == PfR3.Main {
        sr3_mm_cur();
    }
    st_cp32(bufaddr(pf_root), bufaddr(pf_h));
    return 0;
}

// Back at the head after pf_goto (a no-op otherwise); the head's root must
// come back, or the state is no longer the chain's.
fn pf_home() -> u64 {
    if sfh_pos == SfhPos.Home {
        return 0;
    }
    sfh_home();
    if state_root(bufaddr(pf_h)) != IfRes.Ok || mem_eq(bufaddr(pf_h), bufaddr(pf_head_root), 32) == 0 {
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
@span(addr20, 20) fn pf_rec(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 || load64(mem_sl(st_ar(a), ST_A_SIZE, ST_A_EXISTS, 8)) == 0 {
        return 0;
    }
    return a;
}

// r3's answers stand no more: the rest of the request reads the tries,
// caught up to the root (state_r3.tl sr3_mm_cur). An answer that is not
// the trie's is an engine bug: said once (the tests look for the line).
var pf_m_off: [u8; 64] = "\nrpc_proof: an r3 answer was not the trie's\n";
var pf_n_off: u64;
unitless pf_n_off "a count of the requests that turned r3's answers off, not an offset";
unitless pf_r3_off "0 always: it turns r3's answers off, not an offset";
fn pf_r3_off() -> u64 {
    pf_r3 = PfR3.Main;
    if pf_n_off == 0 && sr3_stat(15) != 0 {
        flush();
        let i = 0;
        while i < 64 && pf_m_off[i] != 0 fuel 64 {
            put(pf_m_off[i]);
            i = i + 1;
        }
        flush();
    }
    pf_n_off = wadd(pf_n_off, 1);
    sr3_mm_cur();
    return 0;
}

// A batch from storage key k0 on (pf_keys), with the account first when
// acct is 1 (its keys only when it exists): 0 answered, 1 not.
@span(addr20, 20) fn pf_r3_batch(addr20: u64, k0: u64, acct: u64) -> u64 {
    sr3_pf_begin();
    pf_r3i = k0;
    pf_r3a = acct;
    pf_r3n = 0;
    if acct == 1 {
        sr3_pf_add(0, addr20, bufaddr(pf_root));
    }
    if pf_rec(addr20) != 0 {
        let k = k0;
        while k < pf_nk && k < PF_MAXK fuel PF_MAXK {
            if sr3_pf_add(1, addr20, pf_keyp(k)) != 0 {
                break;
            }
            k = k + 1;
        }
        pf_r3n = wsub(k, k0);
    }
    return sr3_pf_run();
}

// The account's proof from r3 into pf_r3oa and its storage root into
// pf_r3sr (with the request's first keys batched behind it): 0, or 1 when
// r3's answer is not the state's (the caller reads the tries instead).
@span(addr20, 20) fn pf_r3_acct(addr20: u64, ex: u64) -> u64 {
    if pf_r3_batch(addr20, 0, 1) != 0 {
        return 1;
    }
    if sr3_pf_get(0, bufaddr(pf_root), bufaddr(pf_r3oa), 65536) != 0 {
        return 1;
    }
    if sr3_pf_sroot(bufaddr(pf_r3sr)) != ex {
        return 1;
    }
    return 0;
}

// The nodes of an sr3_pf_get answer as hex strings (rj_hex).
@span(o, 65536) fn pf_r3_emit(o: u64) -> u64 {
    let n = load64(mem_sl(o, 65536, 0, 8));
    let p = 8;
    let k = 0;
    while k < n && k < 130 fuel 130 {
        if p > 65536 - 8 {
            return 1;
        }
        let l = load64(mem_sl(o, 65536, p, 8));
        if l == 0 || l > 640 || p > 65536 - 8 - l {
            return 1;
        }
        rj_hex(mem_sl(o, 65536, p + 8, l), l);
        p = wadd(wadd(p, 8), (l + 7) & 18446744073709551608);
        k = k + 1;
    }
    return 0;
}

// 1 exists (fields into pf_nonce, pf_bal, pf_ch, pf_sroot), 0 absent (all
// zero, as reth answers an absent account).
@unspecced("pf_nonce is the nonce word of an account record: no term names a stored record") @span(addr20, 20) fn pf_account(addr20: u64) -> u64 {
    let a = pf_rec(addr20);
    let ex = 0;
    if a != 0 {
        ex = 1;
    }
    if pf_r3 == PfR3.R3 && pf_r3_acct(addr20, ex) != 0 {
        pf_r3_off();
    }
    if a == 0 {
        pf_nonce = 0;
        st_zero32(bufaddr(pf_bal));
        st_zero32(bufaddr(pf_ch));
        st_zero32(bufaddr(pf_sroot));
        return 0;
    }
    let r = st_ar(a);
    pf_nonce = load64(mem_sl(r, ST_A_SIZE, ST_A_NONCE, 8));
    st_cp32(bufaddr(pf_bal), mem_sl(r, ST_A_SIZE, ST_A_BAL, 32));
    st_cp32(bufaddr(pf_ch), mem_sl(r, ST_A_SIZE, ST_A_CH, 32));
    if pf_r3 == PfR3.R3 {
        st_cp32(bufaddr(pf_sroot), bufaddr(pf_r3sr));
        return 1;
    }
    let save = mm_root_node;
    mm_root_node = load64(mem_sl(r, ST_A_SIZE, ST_A_SNODE, 8));
    mm_root(bufaddr(pf_sroot));
    mm_root_node = save;
    return 1;
}

// Writes (rj_hex) every node on the path of keccak(k, kl) in the trie n.
@span(k, kl) fn pf_walk(n: u64, k: u64, kl: u64) -> u64 {
    keccak256(k, kl, bufaddr(pf_h));
    let i = 0;
    while i < 32 fuel 32 {
        pf_nib[2 * i] = pf_h[i] >> 4;
        pf_nib[2 * i + 1] = pf_h[i] & 15;
        i = i + 1;
    }
    let d = 0;
    let it = 0;
    while n != 0 && it < 130 fuel 130 {
        it = it + 1;
        let save = mpt_sp;
        let eb = mm_bound(n);
        let e = mpt_alloc(eb);
        let el = mm_enc(n, e, eb);
        if el > eb || el > 268435456 {
            exit(81);
        }
        rj_hex(e, el);
        mpt_sp = save;
        let t = MmKind(mm_w(n, 0));
        if t == MmKind.Branch {
            if d >= 64 {
                return 0;
            }
            n = mm_w(n, MM_CH + pf_nib[d]);
            d = d + 1;
        } else if t == MmKind.Ext {
            let pl = mm_w(n, MM_PL);
            if d > 64 || pl > 64 - d || mem_eq(mm_at(mm_w(n, MM_PA), pl), mem_sl(bufaddr(pf_nib), 64, d, pl), pl) == 0 {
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

@span(addr20, 20) fn pf_acct_nodes(addr20: u64) -> u64 {
    if pf_r3 == PfR3.R3 {
        return pf_r3_emit(bufaddr(pf_r3oa));
    }
    return pf_walk(st_atrie, addr20, 20);
}

@span(addr20, 20, key32, 32, out32, 32) fn pf_slot(addr20: u64, key32: u64, out32: u64) -> u64 {
    if state_sload(addr20, key32, out32) != IfRes.Ok {
        return 1;
    }
    return 0;
}

// Storage key key32's nodes from r3 into pf_r3o: 0, or 1 when r3's answer
// is not the trie's. pf_answer asks for its keys in order (pf_keyp), so
// each batch serves the keys after the last.
@span(addr20, 20, key32, 32) fn pf_r3_slot(addr20: u64, key32: u64) -> u64 {
    let base = bufaddr(pf_keys);
    let j = PF_MAXK;
    let off = wsub(key32, base);
    if key32 >= base && off < 32768 && off % 32 == 0 {
        j = off / 32;
    }
    if j >= PF_MAXK || pf_keyp(j) != key32 {
        return 1;
    }
    if j < pf_r3i || wsub(j, pf_r3i) >= pf_r3n {
        if pf_r3_batch(addr20, j, 0) != 0 {
            return 1;
        }
    }
    let rc = sr3_pf_get(wadd(pf_r3a, wsub(j, pf_r3i)), bufaddr(pf_sroot), bufaddr(pf_r3o), 65536);
    if rc == 2 {
        // no room in that batch: a new one from this key
        if pf_r3_batch(addr20, j, 0) != 0 {
            return 1;
        }
        rc = sr3_pf_get(0, bufaddr(pf_sroot), bufaddr(pf_r3o), 65536);
    }
    return rc;
}

@span(addr20, 20, key32, 32) fn pf_slot_nodes(addr20: u64, key32: u64) -> u64 {
    let a = pf_rec(addr20);
    if a == 0 {
        return 0;
    }
    if pf_r3 == PfR3.R3 {
        if pf_r3_slot(addr20, key32) == 0 {
            return pf_r3_emit(bufaddr(pf_r3o));
        }
        pf_r3_off();
    }
    return pf_walk(load64(mem_sl(st_ar(a), ST_A_SIZE, ST_A_SNODE, 8)), key32, 32);
}

// How far below the head node/rpc.tl rh_goto may position the state
// (PF_WINDOW here; an embedder with its own history answers its own).
@total fn pf_window() -> u64 {
    return PF_WINDOW;
}
