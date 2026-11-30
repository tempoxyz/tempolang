// Stand-ins for P256 and WebAuthn verification until the crypto lane's
// land: answer 1, unavailable.

@deterministic;

// P256 ECDSA verification over a 32-byte digest (low-s is required by Tempo).
@total fn p256_verify(hash32: u64, r32: u64, s32: u64, x32: u64, y32: u64) -> u64 {
    return 1;
}

// verify_webauthn_data_internal plus P256 verification of the resulting digest.
@total fn webauthn_verify(wa: u64, wa_len: u64, hash32: u64, r32: u64, s32: u64, x32: u64, y32: u64) -> u64 {
    return 1;
}
