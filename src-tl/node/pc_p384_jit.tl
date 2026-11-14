// P-384 field arithmetic on generated x86-64 code: p384_jit_init() (called
// once by p384_init, node/pc_p384.tl) writes four straight-line kernels into
// one mmap'd page when the CPU has BMI2 and ADX (cpuid leaf 7 ebx bits 8 and
// 19) and sets the entries p384j_mul, p384j_nmul, p384j_add and p384j_sub;
// p384_fmul, p384_fsqr, p384_nmul, p384_fadd and p384_fsub then run them
// through call2 instead of their tl0 bodies (the *_tl functions, which stay
// the reference and the path without BMI2 / ADX or with p384_nojit set).
// drivers/node_pc_p384.tl's "diff" mode compares every kernel with its tl0
// body on random and edge operands and runs the differential test on both.
// Public data only (no constant-time claims).
//
// A kernel is called as call2(f, d, a | (b << 16)) with slot numbers of
// p384v, turned into addresses with p384v's address (fixed when the page is
// written): rbx = &d, rsi = &a, rcx = &b. It clobbers rax rcx rdx rsi rdi
// rbx r8..r15 (call2 saves the registers tl0 keeps locals in) and keeps
// rbp and rsp.
//   mul (mod p or mod n): d = a b / 2^384, CIOS: the running sum t0..t7 in
//     r8..r15, each row one mulx chain over a with b_i in rdx (lows on the
//     adox chain, highs on adcx), then m = t0 n0 and the same chain over the
//     modulus, the shift done by renaming registers. t < 2m between rows
//     (t7 is needed: P-384 fills all 384 bits), one conditional subtraction
//     (cmov) at the end. a, b < m.
//   add, sub (mod p): add / adc (sub / sbb) chains with the carry kept, then
//     a conditional subtraction (add back p masked by the borrow).
// Page layout: p, n, 0, p's n0, n's n0 (read RIP-relative), then code.

const P384J_PAGE = 16384;
const P384J_CP = 0;
const P384J_CN = 48;
const P384J_CZ = 96;
const P384J_CP0 = 104;
const P384J_CN0 = 112;
const P384J_CODE = 128;
const P384J_RAX = 0;
const P384J_RCX = 1;
const P384J_RDX = 2;
const P384J_RBX = 3;
const P384J_RSI = 6;
const P384J_RDI = 7;
const P384J_R14 = 14;
const P384J_R15 = 15;
const P384J_RIP = 16;
const P384J_ADD = 0x01;
const P384J_ADC = 0x11;
const P384J_SUB = 0x29;
const P384J_SBB = 0x19;
const P384J_XOR = 0x31;
const P384J_AND = 0x21;

var p384j_tried: u64;
var p384j_code: u64;
var p384j_pos: u64;
var p384j_base: u64;
var p384j_cpu: [u8; 16];
var p384j_t: [u64; 8];
var p384j_s: [u64; 6];

fn p384j_b(x: u64) -> u64 {
    store8(p384j_code + p384j_pos, x & 255);
    p384j_pos = p384j_pos + 1;
    return 0;
}

fn p384j_d32(x: u64) -> u64 {
    p384j_b(x);
    p384j_b(x >> 8);
    p384j_b(x >> 16);
    return p384j_b(x >> 24);
}

fn p384j_q64(x: u64) -> u64 {
    p384j_d32(x);
    return p384j_d32(x >> 32);
}

// REX.W with R = reg bit 3 and B = rm bit 3.
fn p384j_rexw(reg: u64, rm: u64) -> u64 {
    return p384j_b(0x48 | (((reg >> 3) & 1) << 2) | ((rm >> 3) & 1));
}

fn p384j_modrr(reg: u64, rm: u64) -> u64 {
    return p384j_b(0xc0 | ((reg & 7) << 3) | (rm & 7));
}

// ModRM for [base + disp32] (SIB for rsp / r12), or [rip + disp32] to the
// page offset disp when base is P384J_RIP (nothing may follow the disp32).
fn p384j_mem(reg: u64, base: u64, disp: u64) -> u64 {
    if base == P384J_RIP {
        p384j_b(0x05 | ((reg & 7) << 3));
        return p384j_d32(wsub(disp, p384j_pos + 4));
    }
    p384j_b(0x80 | ((reg & 7) << 3) | (base & 7));
    if (base & 7) == 4 {
        p384j_b(0x24);
    }
    return p384j_d32(disp);
}

// mov r, [base + disp]
fn p384j_ld(r: u64, base: u64, disp: u64) -> u64 {
    p384j_rexw(r, base);
    p384j_b(0x8b);
    return p384j_mem(r, base, disp);
}

// mov [base + disp], r
fn p384j_st(base: u64, disp: u64, r: u64) -> u64 {
    p384j_rexw(r, base);
    p384j_b(0x89);
    return p384j_mem(r, base, disp);
}

// dst op= src (op P384J_ADD ..., or 0x89 mov)
fn p384j_alu(op: u64, dst: u64, src: u64) -> u64 {
    p384j_rexw(src, dst);
    p384j_b(op);
    return p384j_modrr(src, dst);
}

fn p384j_mov(dst: u64, src: u64) -> u64 {
    return p384j_alu(0x89, dst, src);
}

// dst op= [base + disp]
fn p384j_alum(op: u64, dst: u64, base: u64, disp: u64) -> u64 {
    p384j_rexw(dst, base);
    p384j_b(op + 2);
    return p384j_mem(dst, base, disp);
}

// mulx hi, lo, [base + disp]: hi:lo = rdx [base + disp], flags kept.
fn p384j_mulx(hi: u64, lo: u64, base: u64, disp: u64) -> u64 {
    p384j_b(0xc4);
    p384j_b(((((hi >> 3) & 1) ^ 1) << 7) | 0x40 | ((((base >> 3) & 1) ^ 1) << 5) | 0x02);
    p384j_b(0x80 | (((lo & 15) ^ 15) << 3) | 0x03);
    p384j_b(0xf6);
    return p384j_mem(hi, base, disp);
}

// adcx (pfx 0x66) / adox (pfx 0xf3) dst, src
fn p384j_adx(pfx: u64, dst: u64, src: u64) -> u64 {
    p384j_b(pfx);
    p384j_rexw(dst, src);
    p384j_b(0x0f);
    p384j_b(0x38);
    p384j_b(0xf6);
    return p384j_modrr(dst, src);
}

// adcx / adox dst, [base + disp]
fn p384j_adxm(pfx: u64, dst: u64, base: u64, disp: u64) -> u64 {
    p384j_b(pfx);
    p384j_rexw(dst, base);
    p384j_b(0x0f);
    p384j_b(0x38);
    p384j_b(0xf6);
    return p384j_mem(dst, base, disp);
}

// cmovcc dst, src (cc 2: carry, 3: no carry)
fn p384j_cmov(cc: u64, dst: u64, src: u64) -> u64 {
    p384j_rexw(dst, src);
    p384j_b(0x0f);
    p384j_b(0x40 | cc);
    return p384j_modrr(dst, src);
}

// imul dst, [base + disp]
fn p384j_imulm(dst: u64, base: u64, disp: u64) -> u64 {
    p384j_rexw(dst, base);
    p384j_b(0x0f);
    p384j_b(0xaf);
    return p384j_mem(dst, base, disp);
}

// imul dst, src, imm32
fn p384j_imuli(dst: u64, src: u64, imm: u64) -> u64 {
    p384j_rexw(dst, src);
    p384j_b(0x69);
    p384j_modrr(dst, src);
    return p384j_d32(imm);
}

// shr r, n
fn p384j_shri(r: u64, n: u64) -> u64 {
    p384j_rexw(0, r);
    p384j_b(0xc1);
    p384j_modrr(5, r);
    return p384j_b(n);
}

// and r, imm32 (sign-extended)
fn p384j_andi(r: u64, imm: u64) -> u64 {
    p384j_rexw(0, r);
    p384j_b(0x81);
    p384j_modrr(4, r);
    return p384j_d32(imm);
}

// mov r, imm64
fn p384j_movi(r: u64, imm: u64) -> u64 {
    p384j_rexw(0, r);
    p384j_b(0xb8 | (r & 7));
    return p384j_q64(imm);
}

// Kernel entry: rbx = &d, rsi = &a, rcx = &b from rdi = d, rsi = a | b << 16.
// Returns the entry's address.
fn p384j_entry() -> u64 {
    let f = p384j_code + p384j_pos;
    p384j_movi(P384J_RAX, p384j_base);
    p384j_imuli(P384J_RBX, P384J_RDI, 48);
    p384j_alu(P384J_ADD, P384J_RBX, P384J_RAX);
    p384j_mov(P384J_RCX, P384J_RSI);
    p384j_shri(P384J_RCX, 16);
    p384j_andi(P384J_RCX, 0xffff);
    p384j_imuli(P384J_RCX, P384J_RCX, 48);
    p384j_alu(P384J_ADD, P384J_RCX, P384J_RAX);
    p384j_andi(P384J_RSI, 0xffff);
    p384j_imuli(P384J_RSI, P384J_RSI, 48);
    p384j_alu(P384J_ADD, P384J_RSI, P384J_RAX);
    return f;
}

// t0..t7 += rdx [base + disp .. + 40] (t < 2^512 after): mulx into rdi
// (hi) : rax (lo), lows on adox, highs on adcx (xor clears both flags),
// both carries then folded into t6 / t7.
fn p384j_chain(base: u64, disp: u64) -> u64 {
    p384j_alu(P384J_XOR, P384J_RAX, P384J_RAX);
    let j = 0;
    while j < 6 fuel 6 {
        p384j_mulx(P384J_RDI, P384J_RAX, base, disp + 8 * j);
        p384j_adx(0xf3, p384j_t[j], P384J_RAX);
        p384j_adx(0x66, p384j_t[j + 1], P384J_RDI);
        j = j + 1;
    }
    p384j_adxm(0xf3, p384j_t[6], P384J_RIP, P384J_CZ);
    p384j_adxm(0x66, p384j_t[7], P384J_RIP, P384J_CZ);
    return p384j_adxm(0xf3, p384j_t[7], P384J_RIP, P384J_CZ);
}

// t0..t5 (t6 the top word) = t - m when that does not borrow, through
// rax rdi rdx rsi rcx and sp (registers free by then); stores t0..t5 at
// [rbx] and returns.
fn p384j_condsub_store(m: u64, sp: u64) -> u64 {
    p384j_s[0] = P384J_RAX;
    p384j_s[1] = P384J_RDI;
    p384j_s[2] = P384J_RDX;
    p384j_s[3] = P384J_RSI;
    p384j_s[4] = P384J_RCX;
    p384j_s[5] = sp;
    let i = 0;
    while i < 6 fuel 6 {
        p384j_mov(p384j_s[i], p384j_t[i]);
        i = i + 1;
    }
    p384j_alum(P384J_SUB, p384j_s[0], P384J_RIP, m);
    i = 1;
    while i < 6 fuel 5 {
        p384j_alum(P384J_SBB, p384j_s[i], P384J_RIP, m + 8 * i);
        i = i + 1;
    }
    p384j_alum(P384J_SBB, p384j_t[6], P384J_RIP, P384J_CZ);
    i = 0;
    while i < 6 fuel 6 {
        p384j_cmov(3, p384j_t[i], p384j_s[i]);
        p384j_st(P384J_RBX, 8 * i, p384j_t[i]);
        i = i + 1;
    }
    return p384j_b(0xc3);
}

// d = a b / 2^384 mod m (m at page offset m, its n0 at n0).
fn p384j_gen_mul(m: u64, n0: u64) -> u64 {
    let f = p384j_entry();
    let i = 0;
    while i < 8 fuel 8 {
        p384j_t[i] = 8 + i;
        p384j_alu(P384J_XOR, 8 + i, 8 + i);
        i = i + 1;
    }
    i = 0;
    while i < 6 fuel 6 {
        p384j_ld(P384J_RDX, P384J_RCX, 8 * i);
        p384j_chain(P384J_RSI, 0);
        p384j_mov(P384J_RDX, p384j_t[0]);
        p384j_imulm(P384J_RDX, P384J_RIP, n0);
        p384j_chain(P384J_RIP, m);
        // t0 is 0 now: t0..t7 <- t1..t7, t0
        let z = p384j_t[0];
        let k = 0;
        while k < 7 fuel 7 {
            p384j_t[k] = p384j_t[k + 1];
            k = k + 1;
        }
        p384j_t[7] = z;
        i = i + 1;
    }
    p384j_condsub_store(m, p384j_t[7]);
    return f;
}

// d = a + b mod p (sub = 0) or a - b mod p (sub = 1).
fn p384j_gen_addsub(sub: u64) -> u64 {
    let f = p384j_entry();
    let i = 0;
    while i < 8 fuel 8 {
        p384j_t[i] = 8 + i;
        i = i + 1;
    }
    p384j_alu(P384J_XOR, P384J_R14, P384J_R14);
    i = 0;
    while i < 6 fuel 6 {
        p384j_ld(p384j_t[i], P384J_RSI, 8 * i);
        i = i + 1;
    }
    let op = P384J_ADD;
    let opc = P384J_ADC;
    if sub == 1 {
        op = P384J_SUB;
        opc = P384J_SBB;
    }
    p384j_alum(op, p384j_t[0], P384J_RCX, 0);
    i = 1;
    while i < 6 fuel 5 {
        p384j_alum(opc, p384j_t[i], P384J_RCX, 8 * i);
        i = i + 1;
    }
    if sub == 0 {
        // t6 = r14 = the carry; then subtract p unless that borrows
        p384j_adxm(0x66, P384J_R14, P384J_RIP, P384J_CZ);
        p384j_condsub_store(P384J_CP, P384J_R15);
        return f;
    }
    // rax = 0 - borrow; t += p & rax
    p384j_alu(P384J_SBB, P384J_RAX, P384J_RAX);
    p384j_s[0] = P384J_RDI;
    p384j_s[1] = P384J_RDX;
    p384j_s[2] = P384J_R14;
    p384j_s[3] = P384J_R15;
    p384j_s[4] = P384J_RSI;
    p384j_s[5] = P384J_RCX;
    i = 0;
    while i < 6 fuel 6 {
        p384j_ld(p384j_s[i], P384J_RIP, P384J_CP + 8 * i);
        p384j_alu(P384J_AND, p384j_s[i], P384J_RAX);
        i = i + 1;
    }
    p384j_alu(P384J_ADD, p384j_t[0], p384j_s[0]);
    i = 1;
    while i < 6 fuel 5 {
        p384j_alu(P384J_ADC, p384j_t[i], p384j_s[i]);
        i = i + 1;
    }
    i = 0;
    while i < 6 fuel 6 {
        p384j_st(P384J_RBX, 8 * i, p384j_t[i]);
        i = i + 1;
    }
    p384j_b(0xc3);
    return f;
}

// cpuid leaf 7's ebx (0 when the CPU has no leaf 7), through a probe
// written at the page start: f(leaf, out) stores eax ebx ecx edx at out.
fn p384j_cpuid7_ebx() -> u64 {
    let p = bufaddr(p384j_cpu);
    p384j_pos = 0;
    // push rbx; mov eax, edi; xor ecx, ecx; cpuid; mov [rsi], eax;
    // mov [rsi + 4], ebx; mov [rsi + 8], ecx; mov [rsi + 12], edx;
    // pop rbx; ret
    p384j_b(0x53);
    p384j_b(0x89);
    p384j_b(0xf8);
    p384j_b(0x31);
    p384j_b(0xc9);
    p384j_b(0x0f);
    p384j_b(0xa2);
    p384j_b(0x89);
    p384j_b(0x06);
    p384j_b(0x89);
    p384j_b(0x5e);
    p384j_b(0x04);
    p384j_b(0x89);
    p384j_b(0x4e);
    p384j_b(0x08);
    p384j_b(0x89);
    p384j_b(0x56);
    p384j_b(0x0c);
    p384j_b(0x5b);
    p384j_b(0xc3);
    mprotect(p384j_code, P384J_PAGE, 5);
    call2(p384j_code, 0, p);
    let r = 0;
    if load8(p) >= 7 || load8(p + 1) != 0 {
        call2(p384j_code, 7, p);
        r = load8(p + 4) | (load8(p + 5) << 8) | (load8(p + 6) << 16) | (load8(p + 7) << 24);
    }
    mprotect(p384j_code, P384J_PAGE, 3);
    return r;
}

// Writes the page once (see the header); returns 1 when the kernels are on.
fn p384_jit_init() -> u64 {
    if p384j_tried != 0 {
        return p384j_mul != 0;
    }
    p384j_tried = 1;
    if p384_nojit != 0 {
        return 0;
    }
    // p384v's address: p384v_at + 8 when the compiler laid them out in
    // declaration order; check both ends of p384v through it, else stay off.
    p384j_base = bufaddr(p384v_at) + 8;
    let k0 = p384v[0];
    let k1 = p384v[2399];
    p384v[0] = 0x5a5a1234;
    p384v[2399] = 0xa5a54321;
    let ok = load64(p384j_base) == 0x5a5a1234 && load64(p384j_base + 2399 * 8) == 0xa5a54321;
    p384v[0] = k0;
    p384v[2399] = k1;
    if ok == 0 {
        return 0;
    }
    p384j_code = mmap(P384J_PAGE);
    let b7 = p384j_cpuid7_ebx();
    if ((b7 >> 8) & 1) == 0 || ((b7 >> 19) & 1) == 0 {
        return 0;
    }
    p384j_pos = 0;
    p384j_q64(P384_P0);
    p384j_q64(P384_P1);
    p384j_q64(P384_P2);
    p384j_q64(P384_P3);
    p384j_q64(P384_P4);
    p384j_q64(P384_P5);
    p384j_q64(P384_N0);
    p384j_q64(P384_N1);
    p384j_q64(P384_N2);
    p384j_q64(P384_N3);
    p384j_q64(P384_N4);
    p384j_q64(P384_N5);
    p384j_q64(0);
    p384j_q64(P384_P_N0);
    p384j_q64(P384_N_N0);
    p384j_pos = P384J_CODE;
    let fm = p384j_gen_mul(P384J_CP, P384J_CP0);
    let fnm = p384j_gen_mul(P384J_CN, P384J_CN0);
    let fa = p384j_gen_addsub(0);
    let fs = p384j_gen_addsub(1);
    if p384j_pos > P384J_PAGE {
        exit(91);
    }
    mprotect(p384j_code, P384J_PAGE, 5);
    p384j_mul = fm;
    p384j_nmul = fnm;
    p384j_add = fa;
    p384j_sub = fs;
    return 1;
}
