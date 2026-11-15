// Opt-in generated Keccak-f[1600] for crypto/keccak.tl (build: ...
// crypto/keccak.tl crypto/keccak_f.tl crypto/x86_jit.tl crypto/keccak_jit.tl
// YOURS.tl), as crypto/sha256_shani.tl is for sha256.
//   keccak_use_jit()      keccak_permute (so every sponge, and store/mpt.tl's
//                         node hashing) and keccak256 run x86_jit.tl's
//                         generated code: the AVX-512 lanes-in-registers
//                         code (xjk_build; keccak256 and the sponges keep
//                         the state in registers throughout) when
//                         xjk_have() says the CPU and OS support it, else
//                         the plain x86-64 xj_keccak_build(); returns 2
//                         (AVX-512) or 1 (plain). On AVX-512 it also
//                         builds xjk8_build()'s 8-way code, which
//                         keccak256_many then uses
//   keccak_use_generic()  back to ct_keccak_f; returns 0
// Set xjk_ok = 2 before keccak_use_jit() to force the plain code. All paths
// are constant time and give the same digests (tests/crypto/keccak/run.sh
// and src-tl/tests/crypto_keccak.tl run every vector on each).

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
    k_jit_avx = 0;
    k_jit8 = 0;
    if xjk_have() != 1 {
        return 1;
    }
    if k_jit_ctl == 0 {
        k_jit_ctl = arena_alloc(XJK_CTL);
        let i = 0;
        while i < XJK_CTL / 8 fuel 109 {
            store64(k_jit_ctl + 8 * i, 0);
            i = i + 1;
        }
        i = 0;
        while i < 24 fuel 24 {
            store64(k_jit_ctl + 16 + 8 * i, krc[i]);
            i = i + 1;
        }
        store8(k_jit_ctl + 608, 0x01);
        store8(k_jit_ctl + 815, 0x80);
    }
    k_jit_avx = xjk_build();
    if k8_ctl == 0 {
        k8_ctl = arena_alloc(K8_SIZE);
        let i = 0;
        while i < K8_SIZE / 8 fuel 855 {
            store64(k8_ctl + 8 * i, 0);
            i = i + 1;
        }
        i = 0;
        while i < 24 fuel 24 {
            store64(k8_ctl + 16 + 8 * i, krc[i]);
            i = i + 1;
        }
        store8(k8_ctl + 2480, 0x01);
        store8(k8_ctl + 2687, 0x80);
    }
    k_jit8 = xjk8_build();
    return 2;
}

@total fn keccak_use_generic() -> u64 {
    k_jit_fn = 0;
    k_jit_avx = 0;
    k_jit8 = 0;
    return 0;
}
@legacy;
