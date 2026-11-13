// Opt-in generated Keccak-f[1600] for crypto/keccak.tl (build: ...
// crypto/keccak.tl crypto/keccak_f.tl crypto/x86_jit.tl crypto/keccak_jit.tl
// YOURS.tl), as crypto/sha256_shani.tl is for sha256.
//   keccak_use_jit()      keccak_permute (so every sponge, and store/mpt.tl's
//                         node hashing) and keccak256 run x86_jit.tl's
//                         xj_keccak_build() code; returns 1
//   keccak_use_generic()  back to ct_keccak_f; returns 0
// Both are constant time and give the same digests (tests/crypto/keccak/
// run.sh and src-tl/tests/crypto_keccak.tl run every vector both ways).

fn keccak_use_jit() -> u64 {
    if k_ready == 0 {
        keccak_init();
    }
    if k_jit_st == 0 {
        k_jit_st = arena_alloc(880);
        let i = 0;
        while i < 24 fuel 24 {
            store64(k_jit_st + 400 + 8 * i, krc[i]);
            i = i + 1;
        }
    }
    k_jit_fn = xj_keccak_build();
    return 1;
}

fn keccak_use_generic() -> u64 {
    k_jit_fn = 0;
    return 0;
}
