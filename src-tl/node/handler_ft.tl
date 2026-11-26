// node handler_ft.tl: the transaction handler's fast lanes (docs/ENGINE.md
// section 3 item 4, workstream W5), checked. Each lane does one step of
// node/handler.tl's hd_aa for the shape txgen's tip20 preset sends (a 0x76
// transfer of a TIP-20 token on an expiring nonce, its fee in the
// validator's token) with the same reads, writes, warm marks, gas and logs
// as the generic code it stands in for, but each slot looked up once and
// its key derived directly, not through the generic layers (the gen0
// program's cell reads, the dispatcher, the mapping memo). Globals and
// helpers stay in handler.tl, which is built first.
//
// HD_FT = 0 builds the generic path only: node/sources.sh writes that copy
// of this file when HD_FT=0 is set, which tests/node/ft/run.sh uses to
// check blocks the lanes built against an importer without them.
const HD_FT = 1;

// 256 bytes of scratch: a mapping preimage (0..64), its digest (64..96), a
// value's 32 bytes (96..128) and two words (128..160, 160..192).
const HD_FT_BYTES = 256;
var hd_ft_b: u64;

@span(return, HD_FT_BYTES) fn hd_ftb() -> u64 {
    if hd_ft_b == 0 {
        hd_ft_b = nd_alloc(HD_FT_BYTES);
    }
    if hd_ft_b == 0 { exit(99); }
    return hd_ft_b;
}

// ---- the expiring nonce ---------------------------------------------------

// The NonceManager slot k32's state.tl entry, read as hd_sload reads it
// (looked up, made and loaded when new, then the slot and the account
// warmed): the entry, below SX_MAXS.
@grant(rawstate) @effect(txstate) @span(k32, 32) fn hd_ftn_ent(k32: u64) -> u64 {
    if hd_a_nonce == 0 { exit(99); }   // hd_aa_init allocated it
    let e = hd_ent(hd_a_nonce, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    hd_warm(hd_a_nonce, e);
    return e;
}

// Entry e takes word w, as hd_sstore writes it (journaled, only when it
// changes the value).
@grant(rawstate) @effect(txstate) fn hd_ftn_set(e: u64, w: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    if w_eq(w, sx_ent(e) + 40) == 0 {
        sx_sto_write(e, w);
    }
    return 0;
}

// The slot of expiring_nonce_seen[k32] (32 bytes) into out32:
// keccak256(k32 || pad32(HD_SEEN)), as hd_map derives it, without its memo
// (a replay hash is new every time).
@span(out32, 32, k32, 32, b, 64) fn hd_ftn_seen_slot(out32: u64, k32: u64, b: u64) -> u64 {
    hd_copy(b, k32, 32);
    hd_u64_32(b + 32, HD_SEEN);
    keccak256(b, 64, out32);
    return 0;
}

// check_and_mark_expiring_nonce(hash hh, valid_before vb) at block time
// now, as node/pc_lg_nonce.tl's generated tlg_nonce_do_check_and_mark_
// expiring_nonce runs it unmetered (examples/precompiles/nonce.tl, the
// reference's mod.rs): the same checks, the same slots read and written in
// the same order, each slot looked up once. 0 when marked; otherwise
// nonzero (the window, a replay, a full ring or a stored word that does
// not fit its cell), with nothing written, as the generated op's errors.
@grant(rawstate) @effect(txstate) @span(hh, 32) fn hd_ftn_mark(hh: u64, vb: u64, now: u64) -> u64 {
    let b = hd_ftb();
    let k = b + 64;
    let w = b + 128;
    // the pointer: expiring_nonce_ring_ptr, slot 3 (a u32 in its word)
    hd_u64_32(k, HD_RING_PTR);
    let ep = hd_ftn_ent(k);
    let pw = sx_ent(ep) + 40;
    if w_fits64(pw) == 0 || w_low64(pw) >= 4294967296 {
        return 7;
    }
    let ptr = w_low64(pw);
    // the window: valid_before in (now, now + MAX_EXPIRY_SECS]
    if vb <= now {
        return 3;
    }
    if gas_tempo < Fork.T11 && vb - now > 30 {
        return 3;
    }
    if vb - now > 300 {
        return 3;
    }
    // not live: expiring_nonce_seen[hash] <= now (a u64 in its word)
    hd_ftn_seen_slot(k, hh, b);
    let es = hd_ftn_ent(k);
    let sw = sx_ent(es) + 40;
    if w_fits64(sw) == 0 {
        return 7;
    }
    if w_low64(sw) > now {
        return 4;
    }
    // the ring slot at the pointer: expiring_nonce_ring[ptr]
    hd_u64_32(b, ptr);
    hd_u64_32(b + 32, HD_RING);
    keccak256(b, 64, k);
    let er = hd_ftn_ent(k);
    let old = b + 96;
    w_to_be(old, 0, sx_ent(er) + 40);
    if hd_iszero(old, 32) == 0 {
        // evict the hash it holds, which must have expired
        hd_ftn_seen_slot(k, old, b);
        let eo = hd_ftn_ent(k);
        let ow = sx_ent(eo) + 40;
        if w_fits64(ow) == 0 {
            return 7;
        }
        if w_low64(ow) > now {
            return 6;
        }
        w_zero(w);
        hd_ftn_set(eo, w);
    }
    w_from_be(w, hh, 0, 32);
    hd_ftn_set(er, w);
    w_set64(w, vb);
    hd_ftn_set(es, w);
    let cap = 3000000;
    if gas_tempo < Fork.T11 {
        cap = 300000;
    }
    let np = wadd(ptr, 1);
    if np >= cap {
        np = 0;
    }
    w_set64(w, np);
    hd_ftn_set(ep, w);
    return 0;
}
