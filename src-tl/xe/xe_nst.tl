// xe_nst.tl: the only xe file that touches the node state (store/state.tl
// through node/state_api.tl and its record hints): reads and writes of
// one slot each, with the record handle xe_idx keeps for it, the trie-key
// offer for a slot whose key xe already hashed, and the account read. A
// later state backend replaces this file.
//
// A handle is what state_hint_find returned or the record a write left in
// if_rec; state_hint_set offers it to the next read or write, which checks
// that the record is this address's slot and looks the slot up when it is
// not (store/state.tl st_hint_slot), so a stale handle is only slower.

// The value of slot k32 of a20 (32 big-endian bytes) into out32; h a
// handle or 0. 1 when the state answered.
@span(a20, 20, k32, 32, out32, 32) fn xn_rd(a20: u64, k32: u64, h: u64, out32: u64) -> u64 {
    if h != 0 {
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
    if h != 0 {
        state_hint_set(h);
    }
    if state_sstore(a20, k32, v32) != IF_OK {
        return 0;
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

// The open block's journal (store/state.tl's undo journal: an entry per
// record written, once per checkpoint): its length.
fn xn_jn() -> u64 {
    return st_jn;
}

// A new journal epoch (state_checkpoint), so every later write of a record
// is journaled again, those written before included: the journal's length.
fn xn_jmark() -> u64 {
    return state_checkpoint();
}

// Journal entry i: 1 for an account record (its address into a20), 2 for
// a slot record (its account's address into a20, the slot key into k32),
// 0 past the journal.
@span(a20, 20, k32, 32) fn xn_jent(i: u64, a20: u64, k32: u64) -> u64 {
    if i >= st_jn {
        return 0;
    }
    let r = st_jent(i);
    let kind = load64(r);
    if kind == 1 {
        let a = st_ar(load64(r + 8));
        hd_copy(a20, a + ST_A_ADDR, 20);
        return 1;
    }
    if kind == 2 {
        let s = st_sr(load64(r + 8));
        let a2 = st_ar(load64(s + ST_S_ACCT));
        hd_copy(a20, a2 + ST_A_ADDR, 20);
        hd_copy(k32, s + ST_S_RAW, 32);
        return 2;
    }
    return 0;
}

// Journal entry i's slot record: its value now into out32 (1), else 0.
@span(out32, 32) fn xn_jval(i: u64, out32: u64) -> u64 {
    if i >= st_jn {
        return 0;
    }
    let r = st_jent(i);
    if load64(r) != 2 {
        return 0;
    }
    let s = st_sr(load64(r + 8));
    hd_copy(out32, s + ST_S_VAL, 32);
    return 1;
}

// Journal entry i's account record as it is now: bit 0 it exists, 1 it has
// code (a code hash other than keccak256 of nothing), 2 its nonce is 0, 3 a
// configuration commitment (TIP-1111); a record that does not exist reads
// as nonce 0 and no code (bk_state_account's). XE_U64 for another entry.
fn xn_jacct(i: u64) -> u64 {
    if i >= st_jn {
        return 18446744073709551615;
    }
    let r = st_jent(i);
    if load64(r) != 1 {
        return 18446744073709551615;
    }
    let a = st_ar(load64(r + 8));
    if load64(a + ST_A_EXISTS) == 0 {
        return 4;
    }
    let v = 1;
    if st_eq(a + ST_A_CH, bufaddr(st_keb), 32) == 0 {
        v = v | 2;
    }
    if load64(a + ST_A_NONCE) == 0 {
        v = v | 4;
    }
    if st_is_zero32(a + ST_A_CC) == 0 {
        v = v | 8;
    }
    return v;
}
