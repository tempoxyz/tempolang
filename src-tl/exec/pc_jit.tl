// Generated x86-64 code for the hash precompiles. blake2f (0x09) runs on
// crypto/x86_jit.tl's xj_blake2b_build() through crypto/blake2f.tl's
// b2f_jit; sha256 (0x02) runs whole blocks on the SHA extensions when cpuid
// has them (pjn_*, below; to move into crypto/x86_jit.tl once crypto takes
// SHA-NI forms), else on crypto/x86_jit.tl's xj_sha256_build(). The
// emitters write through crypto/x86_jit.tl's xj_b / xj_begin / xj_end.

// 0 auto (SHA extensions if present, else the scalar generated code), 1
// scalar generated code only, 2 no generated code (crypto's tl0 sha256 and
// blake2f rounds). Set before pc_jit_init (pctest's argument).
var pc_jit_mode: u64;
var pcx_st: u64;          // xj_sha256 state: H || W || count (512 bytes)

// One-time setup (exec_init): builds the generated code and probes cpuid.
fn pc_jit_init() -> u64 {
    if pcx_st != 0 {
        return 0;
    }
    pcx_st = arena_alloc(512);
    b2f_init();
    bnp_setup();     // crypto/bn254_precompile.tl's scratch (0x06-0x08)
    if pc_jit_mode == 2 {
        b2f_jit = 0;
        return 0;
    }
    b2f_jit = xj_blake2b_build();
    xj_sha256_build();
    pjn_have();
    return 0;
}

// pc_h (u32 words) += the n 64-byte blocks at src (pc_jit_mode 0 or 1).
fn pc_sha_blocks(src: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let st = pcx_st;
    let code = xj_s2_fn;
    if pc_jit_mode == 0 && pjn_ok == 1 {
        st = pjn_st;
        code = pjn_code;
    }
    let k = 0;
    while k < 8 fuel 8 {
        store8(st + 4 * k, pc_h[k] & 255);
        store8(st + 4 * k + 1, (pc_h[k] >> 8) & 255);
        store8(st + 4 * k + 2, (pc_h[k] >> 16) & 255);
        store8(st + 4 * k + 3, pc_h[k] >> 24);
        k = k + 1;
    }
    store64(st + 288, n);
    call2(code, st, src);
    k = 0;
    while k < 8 fuel 8 {
        pc_h[k] = load8(st + 4 * k) | (load8(st + 4 * k + 1) << 8) | (load8(st + 4 * k + 2) << 16) | (load8(st + 4 * k + 3) << 24);
        k = k + 1;
    }
    return 0;
}


// ---- sha256 compression with the SHA extensions (sha256rnds2 / msg1 /
// msg2, SSSE3 pshufb, SSE4.1 pblendw), the schedule of Linux's
// arch/x86/crypto/sha256_ni_asm.S. f(st, src): st = H[0..8] (u32 LE) ||
// K[0..64] (u32 LE, st + 32) || block count (u32 at st + 288) || the
// big-endian byte shuffle (st + 304). xmm0 = MSG (sha256rnds2's implicit
// operand), xmm1/xmm2 = ABEF/CDGH, xmm3-6 = the schedule, xmm7 = temp,
// xmm8 = shuffle, xmm9/xmm10 = saved state. Used when cpuid says the CPU
// has them (pjn_have) and pc_jit_mode is 0.

var pjn_code: u64;
var pjn_st: u64;
var pjn_len: u64;          // code bytes (pcjitdump)
var pjc_code: u64;         // cpuid probe: f(leaf, subleaf) = eax | ebx << 32
var pjc_len: u64;
var pjn_ok: u64;           // 0 unknown, 1 yes, 2 no


fn pjn_rex(reg: u64, rm: u64) -> u64 {
    let x = 0x40 | ((reg >> 3) << 2) | (rm >> 3);
    if x != 0x40 {
        xj_b(x);
    }
    return 0;
}

// [pfx] [rex] 0f [esc] op modrm(reg, rm): xmm register forms.
fn pjn_rr(pfx: u64, esc: u64, op: u64, reg: u64, rm: u64) -> u64 {
    if pfx != 0 {
        xj_b(pfx);
    }
    pjn_rex(reg, rm);
    xj_b(0x0f);
    if esc != 0 {
        xj_b(esc);
    }
    xj_b(op);
    xj_b(0xc0 | ((reg & 7) << 3) | (rm & 7));
    return 0;
}

// movdqu xmm, [base + disp32] (op 0x6f) or movdqu [base + disp32], xmm (0x7f).
fn pjn_mem(op: u64, x: u64, base: u64, disp: u64) -> u64 {
    xj_b(0xf3);
    pjn_rex(x, base);
    xj_b(0x0f);
    xj_b(op);
    xj_b(0x80 | ((x & 7) << 3) | (base & 7));
    xj_d32(disp);
    return 0;
}

const PJN_MSG = 0;
const PJN_S0 = 1;
const PJN_S1 = 2;
const PJN_TMP = 7;
const PJN_SHUF = 8;

fn pjn_movdqa(d: u64, s: u64) -> u64 {
    return pjn_rr(0x66, 0, 0x6f, d, s);
}

fn pjn_paddd(d: u64, s: u64) -> u64 {
    return pjn_rr(0x66, 0, 0xfe, d, s);
}

fn pjn_pshufd(d: u64, s: u64, ib: u64) -> u64 {
    pjn_rr(0x66, 0, 0x70, d, s);
    return xj_b(ib);
}

fn pjn_palignr(d: u64, s: u64, ib: u64) -> u64 {
    pjn_rr(0x66, 0x3a, 0x0f, d, s);
    return xj_b(ib);
}

fn pjn_pblendw(d: u64, s: u64, ib: u64) -> u64 {
    pjn_rr(0x66, 0x3a, 0x0e, d, s);
    return xj_b(ib);
}

// Four rounds from i (Linux's do_4rounds) with schedule registers m0..m3.
fn pjn_4(i: u64, m0: u64, m1: u64, m2: u64, m3: u64) -> u64 {
    if i < 16 {
        pjn_mem(0x6f, m0, XJ_RSI, 4 * i);
        pjn_rr(0x66, 0x38, 0x00, m0, PJN_SHUF);       // pshufb
    }
    pjn_mem(0x6f, PJN_MSG, XJ_RDI, 32 + 4 * i);       // K[i..i+4]
    pjn_paddd(PJN_MSG, m0);
    pjn_rr(0, 0x38, 0xcb, PJN_S1, PJN_S0);             // sha256rnds2
    if i >= 12 && i < 60 {
        pjn_movdqa(PJN_TMP, m0);
        pjn_palignr(PJN_TMP, m3, 4);
        pjn_paddd(m1, PJN_TMP);
        pjn_rr(0, 0x38, 0xcd, m1, m0);                 // sha256msg2
    }
    pjn_rr(0x66, 0, 0x6d, PJN_MSG, PJN_MSG);          // punpckhqdq
    pjn_rr(0, 0x38, 0xcb, PJN_S0, PJN_S1);             // sha256rnds2
    if i >= 4 && i < 52 {
        pjn_rr(0, 0x38, 0xcc, m3, m0);                 // sha256msg1
    }
    return 0;
}

fn pjn_build() -> u64 {
    if pjn_code != 0 {
        return 0;
    }
    pjn_st = arena_alloc(512);
    let i = 0;
    while i < 64 fuel 64 {
        let k = xj_kv(i);
        store8(pjn_st + 32 + 4 * i, k & 255);
        store8(pjn_st + 32 + 4 * i + 1, (k >> 8) & 255);
        store8(pjn_st + 32 + 4 * i + 2, (k >> 16) & 255);
        store8(pjn_st + 32 + 4 * i + 3, k >> 24);
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        store8(pjn_st + 304 + i, (i & 12) + 3 - (i & 3));  // 3 2 1 0 7 6 5 4 ...
        i = i + 1;
    }
    pjn_code = xj_begin();
    pjn_mem(0x6f, PJN_S0, XJ_RDI, 0);
    pjn_mem(0x6f, PJN_S1, XJ_RDI, 16);
    pjn_pshufd(PJN_S0, PJN_S0, 0xb1);                  // CDAB
    pjn_pshufd(PJN_S1, PJN_S1, 0x1b);                  // EFGH
    pjn_movdqa(PJN_TMP, PJN_S0);
    pjn_palignr(PJN_S0, PJN_S1, 8);                    // ABEF
    pjn_pblendw(PJN_S1, PJN_TMP, 0xf0);                // CDGH
    pjn_mem(0x6f, PJN_SHUF, XJ_RDI, 304);
    let top = xj_pos;
    pjn_movdqa(9, PJN_S0);
    pjn_movdqa(10, PJN_S1);
    i = 0;
    while i < 64 fuel 4 {
        pjn_4(i, 3, 4, 5, 6);
        pjn_4(i + 4, 4, 5, 6, 3);
        pjn_4(i + 8, 5, 6, 3, 4);
        pjn_4(i + 12, 6, 3, 4, 5);
        i = i + 16;
    }
    pjn_paddd(PJN_S0, 9);
    pjn_paddd(PJN_S1, 10);
    // add rsi, 64; dec dword [rdi + 288]; jnz top
    xj_b(0x48);
    xj_b(0x83);
    xj_b(0xc6);
    xj_b(0x40);
    xj_b(0xff);
    xj_b(0x8f);
    xj_d32(288);
    xj_b(0x0f);
    xj_b(0x85);
    xj_d32(wsub(top, xj_pos + 4));
    pjn_pshufd(PJN_S0, PJN_S0, 0x1b);                  // FEBA
    pjn_pshufd(PJN_S1, PJN_S1, 0xb1);                  // DCHG
    pjn_movdqa(PJN_TMP, PJN_S0);
    pjn_pblendw(PJN_S0, PJN_S1, 0xf0);                 // DCBA
    pjn_palignr(PJN_S1, PJN_TMP, 8);                   // HGFE
    pjn_mem(0x7f, PJN_S0, XJ_RDI, 0);
    pjn_mem(0x7f, PJN_S1, XJ_RDI, 16);
    xj_b(0xc3);
    pjn_len = xj_pos;
    // cpuid probe: push rbx; mov eax, edi; mov ecx, esi; cpuid; shl rbx, 32;
    // mov eax, eax; or rax, rbx; pop rbx; ret
    pjc_code = pjn_code + 32768;
    xj_pos = 32768;
    xj_b(0x53);
    xj_b(0x89);
    xj_b(0xf8);
    xj_b(0x89);
    xj_b(0xf1);
    xj_b(0x0f);
    xj_b(0xa2);
    xj_b(0x48);
    xj_b(0xc1);
    xj_b(0xe3);
    xj_b(0x20);
    xj_b(0x89);
    xj_b(0xc0);
    xj_b(0x48);
    xj_b(0x09);
    xj_b(0xd8);
    xj_b(0x5b);
    xj_b(0xc3);
    pjc_len = xj_pos - 32768;
    xj_end();
    return 0;
}

// 1 if this CPU has the SHA extensions (cpuid leaf 7 ebx bit 29).
fn pjn_have() -> u64 {
    if pjn_ok == 0 {
        pjn_build();
        pjn_ok = 2;
        if (call2(pjc_code, 0, 0) & 0xffffffff) >= 7 && ((call2(pjc_code, 7, 0) >> 61) & 1) == 1 {
            pjn_ok = 1;
        }
    }
    return pjn_ok;
}

