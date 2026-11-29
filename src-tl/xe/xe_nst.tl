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
