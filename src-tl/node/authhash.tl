// Authorization hashes and signers (tempoxyz/tempo crates/primitives/src/
// transaction: tt_authorization.rs, key_authorization.rs,
// configurable_account/mod.rs; alloy-eips eip7702), over decoded pool slots.
// Build after node/sig.tl and node/sighash.tl (uses approval_recover,
// secp256k1_recover, sha256, p256_verify, webauthn_verify, p256_address).
// Answers 0 ok, 1 unavailable (a crypto hook is a stub), 2 invalid.

const AUTH_MAGIC = 0x05;
var ah_buf: u64;      // 128 scratch
var ah_h: u64;        // 32
var ah_d: u64;        // 32: keychain V2 hash
var ah_o: u64;        // 32: recovered owner
var ah_prev: u64;     // 32: previous owner
// secp256k1n / 2 (EIP-2 / EIP-7702 low-s bound)
var ah_half: [u8; 64] = "7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0";

@once fn ah_init() -> u64 {
    if ah_buf == 0 {
        ah_buf = arena_alloc(256);
        ah_h = arena_alloc(32);
        ah_d = arena_alloc(32);
        ah_o = arena_alloc(32);
        ah_prev = arena_alloc(32);
    }
    sh_init();
    return 0;
}

// Authorization::signature_hash: keccak(0x05 || rlp([chain_id, address,
// nonce])) for an EIP-7702 authorization slot (S_AUTH7702) or a Tempo one
// (S_TAUTH): both start with chain_id, address, nonce.
fn auth_sighash(a: u64, out32: u64) -> u64 {
    enc_init();
    enc_byte(AUTH_MAGIC);
    let l = enc_list_begin();
    enc_range(a, 0, 3);
    enc_list_end(l);
    keccak256(wb, wp, out32);
    return 0;
}

// 1 when the 32-byte s at p is above secp256k1n / 2.
@total @span(p, 32) fn ah_high_s(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let h = hex_val(ah_half[2 * i]) * 16 + hex_val(ah_half[2 * i + 1]);
        let b = load8(p + i);
        if b > h {
            return 1;
        }
        if b < h {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

// Authority of an EIP-7702 authorization (S_AUTH7702: chain_id, address,
// nonce, y_parity, r, s): SignedAuthorization::recover_authority rejects a
// y parity above 1 and a high s.
fn auth7702_authority(a: u64, out20: u64) -> u64 {
    ah_init();
    let yp = fld(a, 3);
    let par = 0;
    if pl[yp] == 1 {
        par = load8(po[yp]);
    }
    if par > 1 {
        return 2;
    }
    pad32(fld(a, 4), sh_r);
    pad32(fld(a, 5), sh_s);
    if ah_high_s(sh_s) == 1 {
        return 2;
    }
    auth_sighash(a, ah_h);
    return secp256k1_recover(ah_h, par, sh_r, sh_s, out20);
}

// Authority of a Tempo authorization (S_TAUTH: chain_id, address, nonce,
// TempoSignature): TempoSignedAuthorization::recover_authority refuses a
// configurable account signature (bare or inside a keychain) and recovers
// the rest like the tx signature (a keychain names its user, after the access
// key's approval of the hash, wrapped for V2).
fn tauth_authority(a: u64, out20: u64) -> u64 {
    ah_init();
    auth_sighash(a, ah_h);
    let f = fld(a, 3);
    if sig_parse(DEC_DEP, po[f], pl[f], SIGM_TEMPO) != 0 {
        return 2;
    }
    if sg_prim == SG_CONFIG {
        return 2;
    }
    if sg_user == 0 {
        return approval_recover(DEC_DEP, po[f], pl[f], ah_h, out20);
    }
    let h = ah_h;
    if sg_type == SG_KEYCHAIN2 {
        store8(ah_buf, SG_KEYCHAIN2);
        mem_copy(ah_buf + 1, ah_h, 32);
        mem_copy(ah_buf + 33, sg_user, 20);
        keccak256(ah_buf, 53, ah_d);
        h = ah_d;
    }
    let user = sg_user;
    let e = approval_recover(DEC_DEP, po[f], pl[f], h, ah_o);
    mem_copy(out20, user, 20);
    return e;
}

// KeyAuthorization::signature_hash: keccak(rlp(authorization)) for a
// SignedKeyAuthorization slot (S_SKA: authorization, signature).
fn keyauth_sighash(ska: u64, out32: u64) -> u64 {
    enc_init();
    enc_field(DEC_DEP, fld(ska, 0));
    keccak256(wb, wp, out32);
    return 0;
}

// The account that signed a key authorization (an AccountSignature:
// primitive or configurable account) into out20.
fn keyauth_signer(ska: u64, out20: u64) -> u64 {
    ah_init();
    keyauth_sighash(ska, ah_h);
    let f = fld(ska, 1);
    if sig_parse(DEC_DEP, po[f], pl[f], SIGM_ACCOUNT) != 0 {
        return 2;
    }
    return approval_recover(DEC_DEP, po[f], pl[f], ah_h, out20);
}

// configurable_account_digest and the owner quorum (ca_digest, ca_verify)
// are in node/sighash.tl, which sender recovery links everywhere.
@legacy;
