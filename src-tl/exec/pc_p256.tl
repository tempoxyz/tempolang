// Precompile 0x100 P256VERIFY (EIP-7951, Osaka): crypto/p256.tl's
// p256_verify_precompile does every EIP-7951 check (input of exactly 160
// bytes hash || r || s || qx || qy, r and s in [1, n), key on the curve, no
// low-s rule); output is the 32-byte word 1 on success, else empty. Gas is
// charged either way (pc_call).

fn pc_p256(buf: u64, off: u64, len: u64) -> u64 {
    pc_out_len = p256_verify_precompile(buf + off, len, pc_out);
    return 0;
}
@legacy;
