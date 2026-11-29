// xe_nst_d3.tl: xe_nst.tl's node-state accessors over disk3 (node/state_disk3.tl,
// the record table store/v3_rt.tl), linked in its place by STATE_FILES=xe
// XE_COLD=disk3 (docs/engine/state_iface.md section 7, phase 1). The same
// names and contracts; two differences:
//
//   handles  disk3 keeps no record handles (state_hint_find answers 0 and
//            state_sstore leaves if_rec 0): a successful write returns
//            XN_NOREC, never the refusal 0, and XN_NOREC is never offered
//            back as a hint.
//   journal  xn_jn / xn_jmark / xn_jent read the record table's journal of
//            the open block (v3t_jpush: one record per write in write order,
//            truncated by a revert), not store/state.tl's: an account write
//            or destroy is kind 1, a slot write kind 2 (its owner's address
//            and the raw slot key from the entries). Repeats are listed (one
//            record per write: a key's first write pushes two, its
//            version made and changed); a destroy is its account's kind 1,
//            like a balance or nonce write, its slots not one by one, which
//            TL_XE=3's x3_inv takes as the account's facts read again
//            (xn_jacct; it caches no storage of a holder account, and no
//            chain destroys a TIP-20, the registry or the fee manager).
//            xn_jval and xn_jacct read the entry's key as it is now (no
//            record in place, unlike store/state.tl's).
//   marks    a revert truncates the journal: a mark taken before a
//            checkpoint the open block later reverts to can lie past
//            xn_jn(), and writes after that revert then sit below the mark.
//            So a consumer takes its mark after every checkpoint it can be
//            reverted past (x3 marks after the hot segment, inside the
//            block; the general segment's reverts go no lower) and reads
//            mark >= xn_jn() as nothing new, never indexing from the mark.
//   owner    L only: the journal is the record table's owner's; a forked
//            process holds a stale copy, so the three halt there (93).
//
// Checked.

// A successful write on a backend that keeps no record handles.
const XN_NOREC = 18446744073709551615;

// The value of slot k32 of a20 (32 big-endian bytes) into out32; h a
// handle, 0 or XN_NOREC. 1 when the state answered.
@span(a20, 20, k32, 32, out32, 32) fn xn_rd(a20: u64, k32: u64, h: u64, out32: u64) -> u64 {
    if h != 0 && h != XN_NOREC {
        state_hint_set(h);
    }
    if state_sload(a20, k32, out32) != IF_OK {
        return 0;
    }
    return 1;
}

// Slot k32 of a20 takes v32; h a handle or 0. The record written (a handle
// for the next time), or 0 when the state refused.
@span(a20, 20, k32, 32, v32, 32) fn xn_wr(a20: u64, k32: u64, h: u64, v32: u64) -> u64 {
    if h != 0 && h != XN_NOREC {
        state_hint_set(h);
    }
    if state_sstore(a20, k32, v32) != IF_OK {
        return 0;
    }
    if if_rec == 0 {
        return XN_NOREC;
    }
    return if_rec;
}

// The record of slot k32 of a20, 0 when there is none yet.
@span(a20, 20, k32, 32) fn xn_find(a20: u64, k32: u64) -> u64 {
    return state_hint_find(a20, k32);
}

// 1 when the account at a20 exists (a record that is not deleted).
@span(a20, 20) fn xn_exists(a20: u64) -> u64 {
    if state_exists(a20) != 0 {
        return 1;
    }
    return 0;
}

// The configuration commitment of the account at a20 (TIP-1111, T14+; zero
// for none) into out32. 1 when the state answered.
@span(a20, 20, out32, 32) fn xn_cc(a20: u64, out32: u64) -> u64 {
    if state_config_commitment(a20, out32) != IF_OK {
        return 0;
    }
    return 1;
}

// The trie key t32 = keccak256(k32) of slot key k32, for the next write
// that makes k32's record (it would hash it again otherwise).
@total @span(k32, 32, t32, 32) fn xn_offer(k32: u64, t32: u64) -> u64 {
    return state_hslot_offer(k32, t32);
}

// The account at a20: its nonce (if_nonce) and whether it has code, as
// 2 * nonce + (code != empty); the balance and code hash into the 64 bytes
// at b. U64 max when the state did not answer.
@span(a20, 20, b, 64) fn xn_acct(a20: u64, b: u64) -> u64 {
    if state_account(a20, b, b + 32) != IF_OK {
        return 18446744073709551615;
    }
    let n = if_nonce;
    if n > 4611686018427387903 {
        n = 4611686018427387903;
    }
    let c = 0;
    // keccak256 of empty code: c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
    if load64(b + 32) != 0x3c23f7860146d2c5 || load64(b + 40) != 0xc003c7dcb27d7e92 || load64(b + 48) != 0x3b2782ca53b600e5 || load64(b + 56) != 0x70a4855d04d8fa7b {
        c = 1;
    }
    return 2 * n + c;
}

// The open block's journal (store/v3_rt.tl: one record per write, in
// write order, truncated by a revert): its length.
fn xn_jn() -> u64 {
    xn_d3_own();
    return v3t_jn;
}

// The journal is the owner's (L's): a forked process halts (93).
fn xn_d3_own() -> u64 {
    if v3t_isown() != 1 {
        exit(93);
    }
    return 0;
}

// A mark: every write after it is listed from the returned length on
// (disk3 journals every write, so no new epoch is needed).
fn xn_jmark() -> u64 {
    xn_d3_own();
    return v3t_checkpoint();
}

// Journal entry i: 1 for an account written or destroyed (its address into
// a20), 2 for a slot written (its owner's address into a20, the raw slot key
// into k32), 0 past the journal.
@span(a20, 20, k32, 32) fn xn_jent(i: u64, a20: u64, k32: u64) -> u64 {
    xn_d3_own();
    if i >= v3t_jn {
        return 0;
    }
    let j = v3t_j(i);
    let kind = v3t_r(j, V3T_JE, 0);
    let v = v3t_r(j, V3T_JE, 8);
    if kind == 1 || kind == 3 {
        let e = v3t_r(v3t_av(v), V3T_AV, 8);
        hd_copy(a20, mpt_sl(v3t_a(e), V3T_AE, 24, 20), 20);
        return 1;
    }
    if kind == 2 || kind == 4 {
        let s = v3t_r(v3t_sv(v), V3T_SV, 8);
        hd_copy(k32, v3t_sslot32(s), 32);
        hd_copy(a20, mpt_sl(v3t_a(v3t_sacct(s)), V3T_AE, 24, 20), 20);
        return 2;
    }
    return 0;
}

// Journal entry i's slot: its value now into out32 (1), else 0. disk3
// keeps no record to read in place: a read of the owner's slot.
var xn_d3_a: [u8; 32];
var xn_d3_k: [u8; 32];
var xn_d3_b: [u8; 64];
@span(out32, 32) fn xn_jval(i: u64, out32: u64) -> u64 {
    if xn_jent(i, bufaddr(xn_d3_a), bufaddr(xn_d3_k)) != 2 {
        return 0;
    }
    return xn_rd(bufaddr(xn_d3_a), bufaddr(xn_d3_k), 0, out32);
}

// Journal entry i's account as it is now (xe_nst.tl's xn_jacct): bit 0 it
// exists, 1 it has code, 2 its nonce is 0, 3 a configuration commitment; a
// destroyed or missing account reads as nonce 0 and no code. XE_U64 for
// another entry or when the state did not answer.
fn xn_jacct(i: u64) -> u64 {
    let a = bufaddr(xn_d3_a);
    if xn_jent(i, a, bufaddr(xn_d3_k)) != 1 {
        return 18446744073709551615;
    }
    if xn_exists(a) == 0 {
        return 4;
    }
    let cd = xn_acct(a, bufaddr(xn_d3_b));
    if cd == 18446744073709551615 {
        return cd;
    }
    let v = 1;
    if (cd & 1) != 0 {
        v = v | 2;
    }
    if (cd >> 1) == 0 {
        v = v | 4;
    }
    if xn_cc(a, bufaddr(xn_d3_k)) == 0 {
        return 18446744073709551615;
    }
    let k = bufaddr(xn_d3_k);
    if (load64(k) | load64(k + 8) | load64(k + 16) | load64(k + 24)) != 0 {
        v = v | 8;
    }
    return v;
}
