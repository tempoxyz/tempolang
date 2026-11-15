// Precompile 0x100 P256VERIFY (EIP-7951, Osaka): crypto/p256.tl's
// p256_verify_precompile does every EIP-7951 check (input of exactly 160
// bytes hash || r || s || qx || qy, r and s in [1, n), key on the curve, no
// low-s rule); output is the 32-byte word 1 on success, else empty. Gas is
// charged either way (pc_call).

@span(buf, len) fn pc_p256(buf: u64, off: u64, len: u64) -> u64 {
    pc_out_len = pc_p256_verify(pc_inp(buf, off, len), len);
    return 0;
}

@trusted("crypto/p256.tl's p256_verify_precompile, not checked yet: the len input bytes at p, at most 32 bytes into pc_out") fn pc_p256_verify(p: u64, len: u64) -> u64 {
    return p256_verify_precompile(p, len, pc_out);
}
