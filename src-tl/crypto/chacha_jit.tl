// Generated ChaCha20 and Poly1305 for crypto/chacha20poly1305.tl's AEAD
// (build: ... crypto/chacha20poly1305.tl crypto/jit_map.tl crypto/x86_jit.tl
// crypto/chacha_jit.tl YOURS.tl). cp_use_jit() once at start-up builds both
// and points cp_seal / cp_open at them; cp_use_generic() goes back to the
// tl0 code. Outputs are the same either way (tests/crypto/chacha20poly1305
// runs every vector on both paths).
//   cj_cc_build() -> f, f(ctl, ng): ChaCha20 over ng >= 1 groups of four
//     blocks (256 bytes). ctl: the 16-word state (u32 LE, block counter of
//     the first block in word 12) at 0, src at 64, dst at 72, the lane
//     counter offsets 0 1 2 3 (dword 0 of each 128-bit lane) at 128 and the
//     step 4 at 192. Rows live in zmm0..3, one block per 128-bit lane
//     (columns, then diagonals by vpshufd), and a 4x4 transpose of 128-bit
//     lanes (vshufi64x2) turns rows into the four blocks' bytes.
//     AVX-512F only (xjk_have); without it the tl0 rounds stay.
//   cj_py_build() -> f, f(ctl, nb): Poly1305 over nb >= 1 full 16-byte
//     blocks (2^128 added to each, as the AEAD's padded blocks all are).
//     ctl: h0 h1 h2 at 0 8 16 (radix 2^64, h2 small), r0 r1 (clamped) at 24
//     32, s1 = r1 + r1 >> 2 at 40, the message address at 48 (advanced).
//     One mul per partial product: d0 = h0 r0 + h1 s1, d1 = h0 r1 + h1 r0 +
//     h2 s1, d2 = h2 r0, then the partial reduction by 2^130 = 5. Plain
//     x86-64 (mul, imul, adc), so every CPU the compiler targets runs it.
// Both run in constant time: no branches but the loop counters, which are
// public lengths.

var cj_cc: u64;
var cj_py: u64;
var cj_jm_names: [u8; 40] = "jit_chacha20_avx512 jit_poly1305";

const CJ_RAX = 0;
const CJ_RCX = 1;
const CJ_RDX = 2;
const CJ_RBX = 3;
const CJ_RBP = 5;
const CJ_RSI = 6;
const CJ_RDI = 7;
const CJ_R8 = 8;
const CJ_R9 = 9;
const CJ_R10 = 10;
const CJ_R11 = 11;
const CJ_R12 = 12;
const CJ_R13 = 13;
const CJ_R14 = 14;
const CJ_R15 = 15;

// vpaddd zmm d, zmm a, zmm b (EVEX.512.66.0F.W0 FE).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vpaddd(d: u64, a: u64, b: u64) -> u64 {
    xjk_w0 = 1;
    xjk_evex(d, a, b, 0, 1, 1, 0);
    xjk_w0 = 0;
    xj_b(0xfe);
    return xj_modrm_rr(d, b);
}

// vpaddd zmm d, zmm a, [base + disp32].
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vpaddd_m(d: u64, a: u64, base: u64, disp: u64) -> u64 {
    xjk_w0 = 1;
    xjk_evex(d, a, base, 1, 1, 1, 0);
    xjk_w0 = 0;
    xj_b(0xfe);
    return xj_modrm_m(d, base, disp);
}

// vprold zmm d, zmm s, n (EVEX.512.66.0F.W0 72 /1 ib).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vprold(d: u64, s: u64, n: u64) -> u64 {
    xjk_w0 = 1;
    xjk_evex(1, d, s, 0, 1, 1, 0);
    xjk_w0 = 0;
    xj_b(0x72);
    xj_modrm_rr(1, s);
    return xj_b(n);
}

// vpshufd zmm d, zmm s, ib (EVEX.512.66.0F.W0 70 /r ib).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vpshufd(d: u64, s: u64, ib: u64) -> u64 {
    xjk_w0 = 1;
    xjk_evex(d, 0, s, 0, 1, 1, 0);
    xjk_w0 = 0;
    xj_b(0x70);
    xj_modrm_rr(d, s);
    return xj_b(ib);
}

// vshufi64x2 zmm d, zmm a, zmm b, ib (EVEX.512.66.0F3A.W1 43 /r ib).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vshufi64x2(d: u64, a: u64, b: u64, ib: u64) -> u64 {
    xjk_evex(d, a, b, 0, 3, 1, 0);
    xj_b(0x43);
    xj_modrm_rr(d, b);
    return xj_b(ib);
}

// vbroadcasti32x4 zmm d, [base + disp32] (EVEX.512.66.0F38.W0 5A /r).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_vbcast4(d: u64, base: u64, disp: u64) -> u64 {
    xjk_w0 = 1;
    xjk_evex(d, 0, base, 1, 2, 1, 0);
    xjk_w0 = 0;
    xj_b(0x5a);
    return xj_modrm_m(d, base, disp);
}

// mul r (REX.W F7 /4): rdx:rax = rax * r.
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_mul(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xf7);
    return xj_modrm_rr(4, r);
}

// imul d, s (REX.W 0F AF): d = low 64 bits of d * s.
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_imul(d: u64, s: u64) -> u64 {
    xj_rex(1, d, s);
    xj_b(0x0f);
    xj_b(0xaf);
    return xj_modrm_rr(d, s);
}

// One ChaCha quarter round on the rows a b c d (zmm registers).
@trusted("JIT code emission: x86_jit.tl's encoders write instruction bytes into the mapped JIT page")
fn cj_qr(a: u64, b: u64, c: u64, d: u64) -> u64 {
    cj_vpaddd(a, a, b);
    xjk_vpxorq(d, d, a);
    cj_vprold(d, d, 16);
    cj_vpaddd(c, c, d);
    xjk_vpxorq(b, b, c);
    cj_vprold(b, b, 12);
    cj_vpaddd(a, a, b);
    xjk_vpxorq(d, d, a);
    cj_vprold(d, d, 8);
    cj_vpaddd(c, c, d);
    xjk_vpxorq(b, b, c);
    return cj_vprold(b, b, 7);
}

@trusted("JIT code emission: the ChaCha20 kernel, x86_jit.tl's encoders into a mapped page (xj_begin..xj_end), then jit_map's jm_fn")
fn cj_cc_build() -> u64 {
    if cj_cc != 0 {
        return cj_cc;
    }
    xj_begin();
    xjk_ll = 2;
    let i = 0;
    while i < 4 fuel 4 {
        cj_vbcast4(16 + i, CJ_RDI, 16 * i);
        i = i + 1;
    }
    cj_vpaddd_m(19, 19, CJ_RDI, 128);
    xjk_vmovdqu64_load(20, CJ_RDI, 192);
    xj_asm_m64(XJ_MOV + 2, CJ_RAX, CJ_RDI, 64);
    xj_asm_m64(XJ_MOV + 2, CJ_RDX, CJ_RDI, 72);
    xj_asm_rr64(XJ_MOV, CJ_RCX, CJ_RSI);
    let top = xj_pos;
    i = 0;
    while i < 4 fuel 4 {
        xjk_vmovdqa64(i, 16 + i);
        i = i + 1;
    }
    i = 0;
    while i < 10 fuel 10 {
        cj_qr(0, 1, 2, 3);
        cj_vpshufd(1, 1, 0x39);
        cj_vpshufd(2, 2, 0x4e);
        cj_vpshufd(3, 3, 0x93);
        cj_qr(0, 1, 2, 3);
        cj_vpshufd(1, 1, 0x93);
        cj_vpshufd(2, 2, 0x4e);
        cj_vpshufd(3, 3, 0x39);
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        cj_vpaddd(i, i, 16 + i);
        i = i + 1;
    }
    // rows a b c d (lane j = block j) to blocks: zmm8 + j = block j
    cj_vshufi64x2(4, 0, 1, 0x44);
    cj_vshufi64x2(5, 0, 1, 0xee);
    cj_vshufi64x2(6, 2, 3, 0x44);
    cj_vshufi64x2(7, 2, 3, 0xee);
    cj_vshufi64x2(8, 4, 6, 0x88);
    cj_vshufi64x2(9, 4, 6, 0xdd);
    cj_vshufi64x2(10, 5, 7, 0x88);
    cj_vshufi64x2(11, 5, 7, 0xdd);
    i = 0;
    while i < 4 fuel 4 {
        xjk_vpxorq_m(12 + i, 8 + i, CJ_RAX, 64 * i);
        xjk_vmovdqu64_store_k(CJ_RDX, 64 * i, 12 + i, 0);
        i = i + 1;
    }
    cj_vpaddd(19, 19, 20);
    xj_asm_addi64(CJ_RAX, 256);
    xj_asm_addi64(CJ_RDX, 256);
    xj_asm_subi64(CJ_RCX, 1);
    xj_asm_jnz32(top);
    xjk_vzeroupper();
    xj_asm_ret();
    xjk_ll = 0;
    if xj_pos > XJ_PAGE {
        exit(20);
    }
    cj_cc = xj_end();
    jm_fn(cj_cc, xj_len, bufaddr(cj_jm_names), 0);
    return cj_cc;
}

@trusted("JIT code emission: the Poly1305 kernel, x86_jit.tl's encoders into a mapped page (xj_begin..xj_end), then jit_map's jm_fn")
fn cj_py_build() -> u64 {
    if cj_py != 0 {
        return cj_py;
    }
    xj_begin();
    xj_asm_push(CJ_RBX);
    xj_asm_push(CJ_RBP);
    xj_asm_push(CJ_R12);
    xj_asm_push(CJ_R13);
    xj_asm_push(CJ_R14);
    xj_asm_push(CJ_R15);
    xj_asm_rr64(XJ_MOV, CJ_RCX, CJ_RSI);
    xj_asm_m64(XJ_MOV + 2, CJ_R8, CJ_RDI, 0);
    xj_asm_m64(XJ_MOV + 2, CJ_R9, CJ_RDI, 8);
    xj_asm_m64(XJ_MOV + 2, CJ_R10, CJ_RDI, 16);
    xj_asm_m64(XJ_MOV + 2, CJ_R11, CJ_RDI, 24);
    xj_asm_m64(XJ_MOV + 2, CJ_R12, CJ_RDI, 32);
    xj_asm_m64(XJ_MOV + 2, CJ_R13, CJ_RDI, 40);
    xj_asm_m64(XJ_MOV + 2, CJ_R14, CJ_RDI, 48);
    let top = xj_pos;
    // h += block + 2^128
    xj_asm_m64(0x03, CJ_R8, CJ_R14, 0);
    xj_asm_m64(0x13, CJ_R9, CJ_R14, 8);
    xj_alui64(2, CJ_R10, 1);
    // d0 = h0 r0 + h1 s1 in rbp:rbx
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R8);
    cj_mul(CJ_R11);
    xj_asm_rr64(XJ_MOV, CJ_RBX, CJ_RAX);
    xj_asm_rr64(XJ_MOV, CJ_RBP, CJ_RDX);
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R9);
    cj_mul(CJ_R13);
    xj_asm_rr64(XJ_ADD, CJ_RBX, CJ_RAX);
    xj_asm_rr64(0x11, CJ_RBP, CJ_RDX);
    // d1 = h0 r1 + h1 r0 + h2 s1 in r15:r8
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R8);
    cj_mul(CJ_R12);
    xj_asm_rr64(XJ_MOV, CJ_R8, CJ_RAX);
    xj_asm_rr64(XJ_MOV, CJ_R15, CJ_RDX);
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R9);
    cj_mul(CJ_R11);
    xj_asm_rr64(XJ_ADD, CJ_R8, CJ_RAX);
    xj_asm_rr64(0x11, CJ_R15, CJ_RDX);
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R10);
    cj_imul(CJ_RAX, CJ_R13);
    xj_asm_rr64(XJ_ADD, CJ_R8, CJ_RAX);
    xj_alui64(2, CJ_R15, 0);
    // d2 = h2 r0; h1 = d1 + d0 hi, h2 = d2 + its carry, h0 = d0 lo
    cj_imul(CJ_R10, CJ_R11);
    xj_asm_rr64(XJ_ADD, CJ_R8, CJ_RBP);
    xj_alui64(2, CJ_R15, 0);
    xj_asm_rr64(XJ_ADD, CJ_R10, CJ_R15);
    xj_asm_rr64(XJ_MOV, CJ_R9, CJ_R8);
    xj_asm_rr64(XJ_MOV, CJ_R8, CJ_RBX);
    // c = (h2 >> 2) * 5 = (h2 & ~3) + (h2 >> 2); h2 &= 3; h += c
    xj_asm_rr64(XJ_MOV, CJ_RAX, CJ_R10);
    xj_asm_sh64(XJ_SHR, CJ_RAX, 2);
    xj_asm_rr64(XJ_MOV, CJ_RBX, CJ_R10);
    xj_alui64(4, CJ_RBX, 4294967292);
    xj_asm_rr64(XJ_ADD, CJ_RAX, CJ_RBX);
    xj_alui64(4, CJ_R10, 3);
    xj_asm_rr64(XJ_ADD, CJ_R8, CJ_RAX);
    xj_alui64(2, CJ_R9, 0);
    xj_alui64(2, CJ_R10, 0);
    xj_asm_addi64(CJ_R14, 16);
    xj_asm_subi64(CJ_RCX, 1);
    xj_asm_jnz32(top);
    xj_asm_m64(XJ_MOV, CJ_R8, CJ_RDI, 0);
    xj_asm_m64(XJ_MOV, CJ_R9, CJ_RDI, 8);
    xj_asm_m64(XJ_MOV, CJ_R10, CJ_RDI, 16);
    xj_asm_m64(XJ_MOV, CJ_R14, CJ_RDI, 48);
    xj_asm_pop(CJ_R15);
    xj_asm_pop(CJ_R14);
    xj_asm_pop(CJ_R13);
    xj_asm_pop(CJ_R12);
    xj_asm_pop(CJ_RBP);
    xj_asm_pop(CJ_RBX);
    xj_asm_ret();
    cj_py = xj_end();
    jm_fn(cj_py, xj_len, bufaddr(cj_jm_names), 1);
    return cj_py;
}

// 2: both generated; 1: Poly1305 only (no AVX-512).
@trusted("start-up selection: x86_jit.tl's CPUID probe xjk_have, chacha20poly1305.tl's cp_jinit and the two JIT builds")
fn cp_use_jit() -> u64 {
    cp_jit_py = cj_py_build();
    cp_jit_cc = 0;
    if xjk_have() != 1 {
        return 1;
    }
    cp_jinit();
    cp_jit_cc = cj_cc_build();
    return 2;
}

@total fn cp_use_generic() -> u64 {
    cp_jit_cc = 0;
    cp_jit_py = 0;
    return 0;
}
