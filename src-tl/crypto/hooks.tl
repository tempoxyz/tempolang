// Node hooks: the recovery entry points the node lane calls (agent 65's
// src-tl/node/sighash.tl stubs), with their exact signatures. All arguments
// are arena addresses of big-endian bytes; results are 0 ok, 1 unavailable,
// 2 invalid.
//
// Build: crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl
// crypto/secp256k1.tl crypto/ecrecover.tl crypto/p256.tl crypto/webauthn.tl
// crypto/hooks.tl. p256_verify lives in p256.tl and webauthn_verify in
// webauthn.tl (same signatures and result codes); config_verify stays a
// stub until configurable accounts are ported.

// Tempo's secp256k1 sender recovery: alloy_consensus::crypto::secp256k1::
// recover_signer (tt_signature.rs), which recovers keccak256(pub)[12..32]
// and rejects s > n/2 (EIP-2). recid is the y parity, 0 or 1.
fn secp256k1_recover(hash32: u64, recid: u64, r32: u64, s32: u64, out20: u64) -> u64 {
    if recid > 1 {
        return 2;
    }
    let i = 0;
    while i < 32 fuel 32 {
        ec_in[i] = load8(hash32 + i);
        ec_in[32 + i] = load8(r32 + i);
        ec_in[64 + i] = load8(s32 + i);
        i = i + 1;
    }
    if ecrecover_address(recid) == 0 {
        return 2;
    }
    if ec_low_s != 1 {
        return 2;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(out20 + i, ec_addr[i]);
        i = i + 1;
    }
    return 0;
}

// sha256 of n bytes at src into the 32 bytes at out32.
fn sha256(src: u64, n: u64, out32: u64) -> u64 {
    return sha256_to(src, n, out32);
}

// Configurable-account owner quorum: not ported yet.
fn config_verify(ca_slot: u64, hash32: u64) -> u64 {
    return 1;
}
@legacy;
