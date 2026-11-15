// Stand-ins for the crypto lane's src-tl/crypto/hooks.tl while it is not
// in the tree (src-tl/node/check.sh picks one or the other): every
// primitive answers 1, unavailable. The keccak stand-in is node/keccak.tl.

// ecrecover: address of the key that signed hash32 with (r, s, recid).
@total fn secp256k1_recover(hash32: u64, recid: u64, r32: u64, s32: u64, out20: u64) -> u64 {
    return 1;
}

// crypto/hooks.tl's batched recovery queue: never queues here.
var srq_n: u64;
var srq_rc: [u64; 256];

@total fn srq_arm(dst: u64) -> u64 {
    return srq_n;
}

@total fn srq_disarm() -> u64 {
    return 0;
}

@total fn srq_full() -> u64 {
    return 0;
}

@total fn srq_flush() -> u64 {
    return 0;
}

// sha256 (P256 pre_hash, WebAuthn).
@total fn sha256(src: u64, n: u64, out32: u64) -> u64 {
    return 1;
}

// Configurable account owner quorum over hash32 (configurable_account digest).
@total fn config_verify(ca_slot: u64, hash32: u64) -> u64 {
    return 1;
}
@legacy;
