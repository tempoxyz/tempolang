// Opt-in generated x86-64 code for secp256k1.tl's public-data engine
// (ecrecover), as crypto/keccak_jit.tl is for keccak. Build: ...
// crypto/secp256k1.tl crypto/x86_jit.tl crypto/secp256k1_jit.tl YOURS.tl.
//   secp256k1_use_jit()      ecrecover's doublings, additions, square root,
//                            and its two inversions (1/Z mod p, 1/r mod n)
//                            run the code built here; returns 1 (0, staying
//                            on the tl0 code, if k6v cannot be located)
//   secp256k1_use_generic()  back to the tl0 code; returns 0
// Results are the same either way: src-tl/tests/crypto_secp256k1.tl runs
// every vector on both, and drivers/secp256k1_jit_check.tl compares the
// generated routines with the tl0 ones on edge and random operands, the
// doubling / infinity cases of the additions and crafted ecrecover inputs.
// Signing and every ct_ function stay on the tl0 code: this is public data
// only, and the inversion is variable time.
//
// Built with x86_jit.tl's encoder into one 64 KB page (then read+exec).
// Field elements stay in k6v slots (four 64-bit limbs, fully reduced below
// p): every operation loads its operands from memory and stores a fully
// reduced result, so the generator needs no register allocation.
//   KJ_SQR, KJ_MUL  internal subroutines [rdi] = [rsi]^2, [rsi] [rcx] mod p:
//                   the 512-bit product (mulx rows with adcx / adox carry
//                   chains when cpuid has BMI2 and ADX, else mul with
//                   product scanning) in r8..r15, 2^256 = 2^32 + 977 folded
//                   twice, one conditional subtraction of p; they keep rbx
//                   (k6v), rbp (2^32 + 977), rsi and rdi
// Entry points, called as call2(f, x, y) with absolute addresses (SysV:
// they save rbx, rbp and r12..r15):
//   dbl(&p, &q)     q = 2p for the Jacobian point at slots p..p+2 (3M + 4S)
//   madd(&x, &y)    K6_ACC += (x, y) affine (8M + 3S); returns 1 and leaves
//                   K6_ACC untouched when h = 0 (equal x: the tl0 code then
//                   doubles or goes to infinity), else 0
//   jadd(&x, &y)    K6_ACC += (x, y, z) Jacobian (12M + 4S), &z in the
//                   argument word; returns like madd
//   mul(&d, &a)     d = a b mod p, &b in the argument word
//   sqrn(&d, &a)    d = a^(2^k), k >= 1 in the count word
//   binv(&d, &a)    d = 1/a mod m (safegcd, variable time), &m in the
//                   argument word (slot KJ_PSL or KJ_NSL); 0 < a < m
//   rtab(&e, _)     the R-table entry e..e+4 = K6_ACC's X, beta X, Y, -Y, Z
// Scratch: k6v slots KJ_T..KJ_T + 15 (the tl0 point code uses K6_T only
// inside its own calls), p and n at slots KJ_PSL and KJ_NSL, the argument
// words at slot KJ_W.

const KJ_RAX = 0;
const KJ_RCX = 1;
const KJ_RDX = 2;
const KJ_RBX = 3;
const KJ_RBP = 5;
const KJ_RSI = 6;
const KJ_RDI = 7;
const KJ_R8 = 8;
const KJ_R12 = 12;
const KJ_R13 = 13;
const KJ_R14 = 14;
const KJ_R15 = 15;
const KJ_CC_C = 2;
const KJ_CC_NC = 3;
const KJ_CC_Z = 4;
const KJ_CC_NZ = 5;
// opcodes in the r/m,r (store) direction; + 2 is the r,r/m (load) direction
const KJ_OADD = 0x01;
const KJ_OADC = 0x11;
const KJ_OSUB = 0x29;
const KJ_OSBB = 0x19;
const KJ_OOR = 0x09;
const KJ_OAND = 0x21;
const KJ_OXOR = 0x31;
const KJ_OMOV = 0x89;
const KJ_OCMP = 0x39;
const KJ_OTEST = 0x85;

@slots(k6v, 16, K6_T) const KJ_T = 16;      // scratch slots 16..31
@slots(k6v, 1) const KJ_PSL = 37;    // p
@slots(k6v, 1) const KJ_NSL = 38;    // n
@slots(k6v, 1) const KJ_W = 39;      // k6v[KJ_W * 4] pointer argument, k6v[KJ_W * 4 + 1] count

var kj_epi: [u64; 8];   // forward jumps to the current entry's epilogue
var kj_nepi: u64;
var kj_page: u64;
var kj_off_sqr: u64;
var kj_off_mul: u64;
var kj_saved: [u8; 6] = "35cdef";
var kj_e_dbl: u64;
var kj_e_madd: u64;
var kj_e_jadd: u64;
var kj_e_mul: u64;
var kj_e_sqrn: u64;
var kj_e_binv: u64;
var kj_e_rtab: u64;
var kj_e_rtab2: u64;
var kj_e_shamir: u64;
var kj_adx_ok: u64;
var kj_adx_off: u64;   // 1: build the plain mul forms even when ADX is there

// ---- encoder forms (x86_jit.tl's buffer and REX / ModRM helpers) ----

// op reg, [base + disp] (load-direction op) or op [base + disp], reg.
fn kj_m(op: u64, reg: u64, base: u64, disp: u64) -> u64 {
    return xj_asm_m64(op, reg, base, disp);
}

// dst op= src (op in the r/m,r direction).
fn kj_rr(op: u64, dst: u64, src: u64) -> u64 {
    return xj_asm_rr64(op, dst, src);
}

// 83 /ext ib on a register (ext 2 adc, 3 sbb).
fn kj_i8(ext: u64, r: u64, imm: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0x83);
    xj_modrm_rr(ext, r);
    return xj_b(imm);
}

// mul qword [base + disp] / mul r: rdx:rax = rax * operand.
fn kj_mulm(base: u64, disp: u64) -> u64 {
    xj_rex(1, 0, base);
    xj_b(0xf7);
    return xj_modrm_m(4, base, disp);
}

fn kj_mulr(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xf7);
    return xj_modrm_rr(4, r);
}

// imul dst, src (low 64 bits).
fn kj_imul(dst: u64, src: u64) -> u64 {
    xj_rex(1, dst, src);
    xj_b(0x0f);
    xj_b(0xaf);
    return xj_modrm_rr(dst, src);
}

// mov r, imm64.
fn kj_movi(r: u64, imm: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xb8 | (r & 7));
    xj_d32(imm);
    return xj_d32(imm >> 32);
}

// xor r32, r32.
fn kj_zero(r: u64) -> u64 {
    return xj_asm_rr32(KJ_OXOR, r, r);
}

// cmovcc dst, src.
fn kj_cmov(cc: u64, dst: u64, src: u64) -> u64 {
    xj_rex(1, dst, src);
    xj_b(0x0f);
    xj_b(0x40 | cc);
    return xj_modrm_rr(dst, src);
}

// lea r, [base + disp].
fn kj_lea(r: u64, base: u64, disp: u64) -> u64 {
    xj_rex(1, r, base);
    xj_b(0x8d);
    return xj_modrm_m(r, base, disp);
}

// call / jcc rel32 to an emitted buffer offset.
fn kj_call(target: u64) -> u64 {
    xj_b(0xe8);
    return xj_d32(wsub(target, xj_pos + 4));
}

fn kj_jcc(cc: u64, target: u64) -> u64 {
    xj_b(0x0f);
    xj_b(0x80 | cc);
    return xj_d32(wsub(target, xj_pos + 4));
}

// Forward jcc / jmp rel32: returns the rel32's offset for kj_patch.
fn kj_jcc_fwd(cc: u64) -> u64 {
    xj_b(0x0f);
    xj_b(0x80 | cc);
    let at = xj_pos;
    xj_d32(0);
    return at;
}

fn kj_jmp_fwd() -> u64 {
    xj_b(0xe9);
    let at = xj_pos;
    xj_d32(0);
    return at;
}

// Points the rel32 at offset at to the current position.
fn kj_patch(at: u64) -> u64 {
    let rel = xj_pos - (at + 4);
    store8(xj_code + at, rel & 255);
    store8(xj_code + at + 1, (rel >> 8) & 255);
    store8(xj_code + at + 2, (rel >> 16) & 255);
    store8(xj_code + at + 3, (rel >> 24) & 255);
    return 0;
}

// ---- field operations on k6v slots (rbx = k6v) ----

@slots(k6v, s) fn kj_ds(s: u64) -> u64 {
    return 32 * s;
}

// r8..r11 = slot a.
@slots(k6v, a) fn kj_load4(a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV + 2, KJ_R8 + i, KJ_RBX, kj_ds(a) + 8 * i);
        i = i + 1;
    }
    return 0;
}

// slot d = r8..r11.
@slots(k6v, d) fn kj_store4(d: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV, KJ_R8 + i, KJ_RBX, kj_ds(d) + 8 * i);
        i = i + 1;
    }
    return 0;
}

// [dbase + ddisp] = [abase + adisp], 32 bytes through rax.
fn kj_copym(dbase: u64, ddisp: u64, abase: u64, adisp: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV + 2, KJ_RAX, abase, adisp + 8 * i);
        kj_m(KJ_OMOV, KJ_RAX, dbase, ddisp + 8 * i);
        i = i + 1;
    }
    return 0;
}

@slots(k6v, d, a) fn kj_copy(d: u64, a: u64) -> u64 {
    return kj_copym(KJ_RBX, kj_ds(d), KJ_RBX, kj_ds(a));
}

// Operands and results inside the generated entries are lazy: below 2^256
// and congruent mod p, not necessarily below p (the products skip their
// final subtraction of p). kj_canon reduces a slot fully; every entry
// reduces what it leaves for the tl0 code, and kj_bail tests h = 0 as h = 0
// or h = p.

// d = a + b mod p (lazy): s = a + b, a carry out adds 2^32 + 977 (2^256 mod
// p); a second carry leaves s below 2^32 + 977, which takes it once more
// without a carry.
@slots(k6v, d, a, b) fn kj_add(d: u64, a: u64, b: u64) -> u64 {
    kj_load4(a);
    kj_m(KJ_OADD + 2, KJ_R8, KJ_RBX, kj_ds(b));
    kj_m(KJ_OADC + 2, KJ_R8 + 1, KJ_RBX, kj_ds(b) + 8);
    kj_m(KJ_OADC + 2, KJ_R8 + 2, KJ_RBX, kj_ds(b) + 16);
    kj_m(KJ_OADC + 2, KJ_R8 + 3, KJ_RBX, kj_ds(b) + 24);
    kj_rr(KJ_OSBB, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
    kj_i8(2, KJ_R8 + 1, 0);
    kj_i8(2, KJ_R8 + 2, 0);
    kj_i8(2, KJ_R8 + 3, 0);
    kj_rr(KJ_OSBB, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
    return kj_store4(d);
}

// d = a - b mod p (lazy): a borrow subtracts 2^32 + 977 (adds p mod 2^256);
// a second borrow leaves at least 2^256 - 2^32 - 977, which takes it once
// more without a borrow.
@slots(k6v, d, a, b) fn kj_sub(d: u64, a: u64, b: u64) -> u64 {
    kj_load4(a);
    kj_m(KJ_OSUB + 2, KJ_R8, KJ_RBX, kj_ds(b));
    kj_m(KJ_OSBB + 2, KJ_R8 + 1, KJ_RBX, kj_ds(b) + 8);
    kj_m(KJ_OSBB + 2, KJ_R8 + 2, KJ_RBX, kj_ds(b) + 16);
    kj_m(KJ_OSBB + 2, KJ_R8 + 3, KJ_RBX, kj_ds(b) + 24);
    kj_rr(KJ_OSBB, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_rr(KJ_OSUB, KJ_R8, KJ_RAX);
    kj_i8(3, KJ_R8 + 1, 0);
    kj_i8(3, KJ_R8 + 2, 0);
    kj_i8(3, KJ_R8 + 3, 0);
    kj_rr(KJ_OSBB, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_rr(KJ_OSUB, KJ_R8, KJ_RAX);
    return kj_store4(d);
}

@slots(k6v, d, a, b) fn kj_mul(d: u64, a: u64, b: u64) -> u64 {
    kj_lea(KJ_RSI, KJ_RBX, kj_ds(a));
    kj_lea(KJ_RCX, KJ_RBX, kj_ds(b));
    kj_lea(KJ_RDI, KJ_RBX, kj_ds(d));
    return kj_call(kj_off_mul);
}

@slots(k6v, d, a) fn kj_sqr(d: u64, a: u64) -> u64 {
    kj_lea(KJ_RSI, KJ_RBX, kj_ds(a));
    kj_lea(KJ_RDI, KJ_RBX, kj_ds(d));
    return kj_call(kj_off_sqr);
}

// rdx:rax added k times into column c's accumulator r(8+c), r(9+c),
// r(10+c) (two registers for the top column 6).
fn kj_acc(c: u64, k: u64) -> u64 {
    let i = 0;
    while i < k fuel 2 {
        kj_rr(KJ_OADD, KJ_R8 + c, KJ_RAX);
        kj_rr(KJ_OADC, KJ_R8 + c + 1, KJ_RDX);
        if c < 6 {
            kj_i8(2, KJ_R8 + c + 2, 0);
        }
        i = i + 1;
    }
    return 0;
}

// The 512-bit product in r8..r15 -> [rdi], below 2^256 (fully reduced when
// canon) (rcx scratch).
fn kj_reduce(canon: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_rr(KJ_OMOV, KJ_RAX, KJ_RBP);
        kj_mulr(KJ_R12 + i);
        if i > 0 {
            kj_rr(KJ_OADD, KJ_RAX, KJ_RCX);
            kj_i8(2, KJ_RDX, 0);
        }
        kj_rr(KJ_OADD, KJ_R8 + i, KJ_RAX);
        kj_i8(2, KJ_RDX, 0);
        kj_rr(KJ_OMOV, KJ_RCX, KJ_RDX);
        i = i + 1;
    }
    // the top word (< 2^34) times 2^32 + 977
    kj_rr(KJ_OMOV, KJ_RAX, KJ_RBP);
    kj_mulr(KJ_RCX);
    kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
    kj_rr(KJ_OADC, KJ_R8 + 1, KJ_RDX);
    kj_i8(2, KJ_R8 + 2, 0);
    kj_i8(2, KJ_R8 + 3, 0);
    return kj_reduce_tail(canon);
}

// After the second fold (carry out in CF): to a value below 2^256 at [rdi]
// (lazy, canon 0: congruent mod p, maybe in [p, 2^256)) or the fully
// reduced one (canon 1), then ret.
fn kj_reduce_tail(canon: u64) -> u64 {
    // a carry out leaves a small value: add 2^32 + 977 once more
    kj_rr(KJ_OSBB, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
    kj_i8(2, KJ_R8 + 1, 0);
    kj_i8(2, KJ_R8 + 2, 0);
    kj_i8(2, KJ_R8 + 3, 0);
    if canon == 1 {
        kj_canon_r();
    }
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV, KJ_R8 + i, KJ_RDI, 8 * i);
        i = i + 1;
    }
    return xj_asm_ret();
}

// r8..r11 (below 2^256) -> fully reduced: >= p takes value + 2^32 + 977
// mod 2^256 (r12..r15 scratch, rbp = 2^32 + 977).
fn kj_canon_r() -> u64 {
    kj_rr(KJ_OMOV, KJ_R12, KJ_R8);
    kj_rr(KJ_OADD, KJ_R12, KJ_RBP);
    kj_rr(KJ_OMOV, KJ_R13, KJ_R8 + 1);
    kj_i8(2, KJ_R13, 0);
    kj_rr(KJ_OMOV, KJ_R14, KJ_R8 + 2);
    kj_i8(2, KJ_R14, 0);
    kj_rr(KJ_OMOV, KJ_R15, KJ_R8 + 3);
    kj_i8(2, KJ_R15, 0);
    kj_cmov(KJ_CC_C, KJ_R8, KJ_R12);
    kj_cmov(KJ_CC_C, KJ_R8 + 1, KJ_R13);
    kj_cmov(KJ_CC_C, KJ_R8 + 2, KJ_R14);
    return kj_cmov(KJ_CC_C, KJ_R8 + 3, KJ_R15);
}

// The value at [base + disp] (below 2^256) fully reduced in place (r8..r15
// scratch, rbp = 2^32 + 977).
fn kj_canon_m(base: u64, disp: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV + 2, KJ_R8 + i, base, disp + 8 * i);
        i = i + 1;
    }
    kj_canon_r();
    i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV, KJ_R8 + i, base, disp + 8 * i);
        i = i + 1;
    }
    return 0;
}

@slots(k6v, a) fn kj_canon(a: u64) -> u64 {
    return kj_canon_m(KJ_RBX, kj_ds(a));
}

// Slots a..a+n-1 fully reduced.
@slots(k6v, a) fn kj_canon_n(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        kj_canon(a + i);
        i = i + 1;
    }
    return 0;
}

// KJ_MUL (sq 0) and KJ_SQR (sq 1, cross products added twice).
fn kj_gen_mul(sq: u64, canon: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        kj_zero(KJ_R8 + i);
        i = i + 1;
    }
    let c = 0;
    while c < 7 fuel 7 {
        i = 0;
        while i < 4 fuel 4 {
            if i <= c {
                let j = c - i;
                if j < 4 && (sq == 0 || j >= i) {
                    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RSI, 8 * i);
                    if sq == 0 {
                        kj_mulm(KJ_RCX, 8 * j);
                        kj_acc(c, 1);
                    } else {
                        kj_mulm(KJ_RSI, 8 * j);
                        if i == j {
                            kj_acc(c, 1);
                        } else {
                            kj_acc(c, 2);
                        }
                    }
                }
            }
            i = i + 1;
        }
        c = c + 1;
    }
    return kj_reduce(canon);
}

// ---- BMI2 / ADX forms (mulx, adcx, adox), used when cpuid has both ----

// VEX.LZ.F2.0F38.W1 F6 (mulx reg = hi, vvvv = lo, rm).
fn kj_vex_mulx(hi: u64, lo: u64, rm: u64) -> u64 {
    xj_b(0xc4);
    xj_b(((1 ^ ((hi >> 3) & 1)) << 7) | 0x40 | ((1 ^ ((rm >> 3) & 1)) << 5) | 0x02);
    xj_b(0x80 | ((15 ^ lo) << 3) | 0x03);
    return xj_b(0xf6);
}

// mulx hi, lo, [base + disp] / mulx hi, lo, r: hi:lo = rdx * operand.
fn kj_mulxm(hi: u64, lo: u64, base: u64, disp: u64) -> u64 {
    kj_vex_mulx(hi, lo, base);
    return xj_modrm_m(hi, base, disp);
}

fn kj_mulxr(hi: u64, lo: u64, r: u64) -> u64 {
    kj_vex_mulx(hi, lo, r);
    return xj_modrm_rr(hi, r);
}

// adcx (pre 0x66) / adox (pre 0xf3) dst, src.
fn kj_adx(pre: u64, dst: u64, src: u64) -> u64 {
    xj_b(pre);
    xj_rex(1, dst, src);
    xj_b(0x0f);
    xj_b(0x38);
    xj_b(0xf6);
    return xj_modrm_rr(dst, src);
}

fn kj_adcx(dst: u64, src: u64) -> u64 {
    return kj_adx(0x66, dst, src);
}

fn kj_adox(dst: u64, src: u64) -> u64 {
    return kj_adx(0xf3, dst, src);
}

// The 512-bit product in r8..r15 -> [rdi] as kj_reduce, with mulx and
// two carry chains (rbp is reloaded with 2^32 + 977; rax, rcx, rdx and
// r12..r15 are scratch).
fn kj_reducex(canon: u64) -> u64 {
    kj_movi(KJ_RBP, K6_C);
    kj_rr(KJ_OMOV, KJ_RDX, KJ_RBP);
    kj_zero(KJ_RAX);
    let i = 0;
    while i < 3 fuel 3 {
        kj_mulxr(KJ_RCX, KJ_RAX, KJ_R12 + i);
        kj_adcx(KJ_R8 + i, KJ_RAX);
        kj_adox(KJ_R8 + i + 1, KJ_RCX);
        i = i + 1;
    }
    kj_mulxr(KJ_R12, KJ_RAX, KJ_R15);
    kj_adcx(KJ_R8 + 3, KJ_RAX);
    kj_movi(KJ_RAX, 0);
    kj_adox(KJ_R12, KJ_RAX);
    kj_i8(2, KJ_R12, 0);
    // the top word (< 2^34) times 2^32 + 977
    kj_mulxr(KJ_RCX, KJ_RAX, KJ_R12);
    kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
    kj_rr(KJ_OADC, KJ_R8 + 1, KJ_RCX);
    kj_i8(2, KJ_R8 + 2, 0);
    kj_i8(2, KJ_R8 + 3, 0);
    return kj_reduce_tail(canon);
}

// KJ_MUL (sq 0: four mulx rows, adcx / adox chains) and KJ_SQR (sq 1: the
// six cross products, doubled, plus the four squares) on BMI2 / ADX.
fn kj_gen_mulx(sq: u64, canon: u64) -> u64 {
    let i = 0;
    if sq == 0 {
        kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RCX, 0);
        kj_mulxm(KJ_R8 + 1, KJ_R8, KJ_RSI, 0);
        i = 1;
        while i < 4 fuel 3 {
            kj_mulxm(KJ_R8 + i + 1, KJ_RAX, KJ_RSI, 8 * i);
            if i == 1 {
                kj_rr(KJ_OADD, KJ_R8 + i, KJ_RAX);
            } else {
                kj_rr(KJ_OADC, KJ_R8 + i, KJ_RAX);
            }
            i = i + 1;
        }
        kj_i8(2, KJ_R12, 0);
        i = 1;
        while i < 4 fuel 3 {
            kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RCX, 8 * i);
            kj_zero(KJ_R12 + i);
            let j = 0;
            while j < 4 fuel 4 {
                kj_mulxm(KJ_RBP, KJ_RAX, KJ_RSI, 8 * j);
                kj_adcx(KJ_R8 + i + j, KJ_RAX);
                kj_adox(KJ_R8 + i + j + 1, KJ_RBP);
                j = j + 1;
            }
            kj_i8(2, KJ_R12 + i, 0);
            i = i + 1;
        }
        return kj_reducex(canon);
    }
    // a0 * (a1, a2, a3) at 1..4
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RSI, 0);
    kj_mulxm(KJ_R8 + 2, KJ_R8 + 1, KJ_RSI, 8);
    kj_mulxm(KJ_R8 + 3, KJ_RAX, KJ_RSI, 16);
    kj_rr(KJ_OADD, KJ_R8 + 2, KJ_RAX);
    kj_mulxm(KJ_R12, KJ_RAX, KJ_RSI, 24);
    kj_rr(KJ_OADC, KJ_R8 + 3, KJ_RAX);
    kj_i8(2, KJ_R12, 0);
    // a1 * (a2, a3) at 3..5
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RSI, 8);
    kj_zero(KJ_R13);
    kj_mulxm(KJ_RBP, KJ_RAX, KJ_RSI, 16);
    kj_adcx(KJ_R8 + 3, KJ_RAX);
    kj_adox(KJ_R12, KJ_RBP);
    kj_mulxm(KJ_RBP, KJ_RAX, KJ_RSI, 24);
    kj_adcx(KJ_R12, KJ_RAX);
    kj_adox(KJ_R13, KJ_RBP);
    kj_i8(2, KJ_R13, 0);
    // a2 * a3 at 5..6
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RSI, 16);
    kj_zero(KJ_R14);
    kj_mulxm(KJ_RBP, KJ_RAX, KJ_RSI, 24);
    kj_rr(KJ_OADD, KJ_R13, KJ_RAX);
    kj_rr(KJ_OADC, KJ_R14, KJ_RBP);
    // doubled, the carry in r15
    kj_zero(KJ_R15);
    kj_rr(KJ_OADD, KJ_R8 + 1, KJ_R8 + 1);
    i = 2;
    while i < 7 fuel 5 {
        kj_rr(KJ_OADC, KJ_R8 + i, KJ_R8 + i);
        i = i + 1;
    }
    kj_i8(2, KJ_R15, 0);
    // plus a_i^2 at 2i, 2i + 1
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RSI, 0);
    kj_mulxr(KJ_RBP, KJ_R8, KJ_RDX);
    kj_rr(KJ_OADD, KJ_R8 + 1, KJ_RBP);
    i = 1;
    while i < 4 fuel 3 {
        kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RSI, 8 * i);
        kj_mulxr(KJ_RBP, KJ_RAX, KJ_RDX);
        kj_rr(KJ_OADC, KJ_R8 + 2 * i, KJ_RAX);
        kj_rr(KJ_OADC, KJ_R8 + 2 * i + 1, KJ_RBP);
        i = i + 1;
    }
    return kj_reducex(canon);
}

// ---- entry points ----

fn kj_prologue(base: u64) -> u64 {
    let i = 0;
    while i < 6 fuel 6 {
        xj_asm_push(xj_hexv(kj_saved[i]));
        i = i + 1;
    }
    kj_movi(KJ_RBX, base);
    kj_movi(KJ_RBP, K6_C);
    kj_nepi = 0;
    return 0;
}

// Returns 1 from the entry when slot h is 0 mod p: a lazy difference of
// equal residues is 0 or p (kj_sub).
@slots(k6v, h) fn kj_bail(h: u64) -> u64 {
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(h));
    kj_m(KJ_OOR + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 8);
    kj_m(KJ_OOR + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 16);
    kj_m(KJ_OOR + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 24);
    let zero = kj_jcc_fwd(KJ_CC_Z);
    // h = p: limbs 1..3 all ones (their and, plus 1, is 0) and limb 0 p's
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 8);
    kj_m(KJ_OAND + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 16);
    kj_m(KJ_OAND + 2, KJ_RAX, KJ_RBX, kj_ds(h) + 24);
    xj_asm_addi64(KJ_RAX, 1);
    let skip = kj_jcc_fwd(KJ_CC_NZ);
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(h));
    kj_m(KJ_OCMP + 2, KJ_RAX, KJ_RBX, kj_ds(KJ_PSL));
    let skip2 = kj_jcc_fwd(KJ_CC_NZ);
    kj_patch(zero);
    kj_movi(KJ_RAX, 1);
    kj_epi[kj_nepi] = kj_jmp_fwd();
    kj_nepi = kj_nepi + 1;
    kj_patch(skip);
    return kj_patch(skip2);
}

// rax = 0, then the epilogue: restores the saved registers and returns
// (kj_bail's jumps land after the xor, with rax = 1).
fn kj_epilogue_bail() -> u64 {
    kj_zero(KJ_RAX);
    let i = 0;
    while i < kj_nepi fuel 8 {
        kj_patch(kj_epi[i]);
        i = i + 1;
    }
    kj_nepi = 0;
    return kj_epilogue_tail();
}

fn kj_epilogue_tail() -> u64 {
    let i = 0;
    while i < 6 fuel 6 {
        xj_asm_pop(xj_hexv(kj_saved[5 - i]));
        i = i + 1;
    }
    return xj_asm_ret();
}

// dbl(&p, &q): q = 2p (libsecp256k1's gej_double, 3M + 4S): L = 3 X^2 / 2
// (X^2 plus its half),
// S = Y^2, T = X S, X3 = L^2 - 2T, Y3 = L (T - X3) - S^2, Z3 = Y Z.
fn kj_gen_dbl(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    let px = KJ_T;
    let py = KJ_T + 1;
    let pz = KJ_T + 2;
    let s = KJ_T + 3;
    let l = KJ_T + 4;
    let t = KJ_T + 5;
    let x3 = KJ_T + 10;
    let y3 = KJ_T + 11;
    let z3 = KJ_T + 12;
    kj_copym(KJ_RBX, kj_ds(px), KJ_RDI, 0);
    kj_copym(KJ_RBX, kj_ds(py), KJ_RDI, 32);
    kj_copym(KJ_RBX, kj_ds(pz), KJ_RDI, 64);
    xj_asm_push(KJ_RSI);
    kj_mul(z3, py, pz);
    kj_sqr(s, py);
    kj_sqr(l, px);
    kj_halve(t, l, KJ_PSL);
    kj_movi(KJ_RBP, K6_C);
    kj_add(l, l, t);
    kj_mul(t, px, s);
    kj_sqr(x3, l);
    kj_sub(x3, x3, t);
    kj_sub(x3, x3, t);
    kj_sqr(s, s);
    kj_sub(t, t, x3);
    kj_mul(y3, l, t);
    kj_sub(y3, y3, s);
    kj_canon(x3);
    kj_canon(y3);
    kj_canon(z3);
    xj_asm_pop(KJ_RSI);
    kj_copym(KJ_RSI, 0, KJ_RBX, kj_ds(x3));
    kj_copym(KJ_RSI, 32, KJ_RBX, kj_ds(y3));
    kj_copym(KJ_RSI, 64, KJ_RBX, kj_ds(z3));
    kj_epilogue_bail();
    return at;
}

// madd(&x, &y): K6_ACC += (x, y), add-1998-cmo-2 with Z2 = 1.
fn kj_gen_madd(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    let x = KJ_T;
    let y = KJ_T + 1;
    kj_copym(KJ_RBX, kj_ds(x), KJ_RDI, 0);
    kj_copym(KJ_RBX, kj_ds(y), KJ_RSI, 0);
    kj_madd_zp(K6_ACC + 2);
    kj_canon_n(K6_ACC, 3);
    kj_epilogue_bail();
    return at;
}

// K6_ACC += (x, y) at KJ_T, KJ_T + 1; kj_bail when h = 0. With a zs
// the point is (x, y, 1 / k6v[zs]) instead (libsecp256k1's add_zinv: the
// powers of Z1 zs replace those of Z1, Z3 stays Z1 h), for an accumulator
// on the curve isomorphic under the R table's Z: kj_madd_zp with zp the
// accumulator's Z1 (K6_ACC + 2), or kj_madd_zs.
@slots(k6v, zs) fn kj_madd_zs(zs: u64) -> u64 {
    kj_mul(KJ_T + 11, K6_ACC + 2, zs);
    return kj_madd_zp(KJ_T + 11);
}

// zp: Z1, or Z1 zs at KJ_T + 11.
@slots(k6v, zp) fn kj_madd_zp(zp: u64) -> u64 {
    let x = KJ_T;
    let y = KJ_T + 1;
    let z1z1 = KJ_T + 2;
    let u2 = KJ_T + 3;
    let s2 = KJ_T + 4;
    let h = KJ_T + 5;
    let r = KJ_T + 6;
    let h2 = KJ_T + 7;
    let h3 = KJ_T + 8;
    let v = KJ_T + 9;
    let x3 = KJ_T + 10;
    let x1 = K6_ACC;
    let y1 = K6_ACC + 1;
    let z1 = K6_ACC + 2;
    kj_sqr(z1z1, zp);
    kj_mul(u2, x, z1z1);
    kj_mul(s2, y, zp);
    kj_mul(s2, s2, z1z1);
    kj_sub(h, u2, x1);
    kj_sub(r, s2, y1);
    kj_bail(h);
    kj_sqr(h2, h);
    kj_mul(h3, h, h2);
    kj_mul(v, x1, h2);
    kj_sqr(x3, r);
    kj_sub(x3, x3, h3);
    kj_sub(x3, x3, v);
    kj_sub(x3, x3, v);
    kj_mul(z1, z1, h);
    kj_sub(v, v, x3);
    kj_mul(v, v, r);
    kj_mul(h3, y1, h3);
    kj_sub(y1, v, h3);
    return kj_copy(x1, x3);
}

// jadd(&x, &y), &z in k6v[KJ_W * 4]: K6_ACC += (x, y, z), add-1998-cmo-2.
fn kj_gen_jadd(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    let x = KJ_T;
    let y = KJ_T + 1;
    let z = KJ_T + 2;
    kj_copym(KJ_RBX, kj_ds(x), KJ_RDI, 0);
    kj_copym(KJ_RBX, kj_ds(y), KJ_RSI, 0);
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RBX, kj_ds(KJ_W));
    kj_copym(KJ_RBX, kj_ds(z), KJ_RDX, 0);
    kj_jadd_body();
    kj_canon_n(K6_ACC, 3);
    kj_epilogue_bail();
    return at;
}

// K6_ACC += (x, y, z) at KJ_T..KJ_T + 2; kj_bail when h = 0.
fn kj_jadd_body() -> u64 {
    let x = KJ_T;
    let y = KJ_T + 1;
    let z = KJ_T + 2;
    let z1z1 = KJ_T + 3;
    let z2z2 = KJ_T + 4;
    let u1 = KJ_T + 5;
    let u2 = KJ_T + 6;
    let s1 = KJ_T + 7;
    let s2 = KJ_T + 8;
    let h = KJ_T + 9;
    let r = KJ_T + 10;
    let h2 = KJ_T + 11;
    let h3 = KJ_T + 12;
    let v = KJ_T + 13;
    let x3 = KJ_T + 14;
    let x1 = K6_ACC;
    let y1 = K6_ACC + 1;
    let z1 = K6_ACC + 2;
    kj_sqr(z1z1, z1);
    kj_sqr(z2z2, z);
    kj_mul(u1, x1, z2z2);
    kj_mul(u2, x, z1z1);
    kj_mul(s1, y1, z);
    kj_mul(s1, s1, z2z2);
    kj_mul(s2, y, z1);
    kj_mul(s2, s2, z1z1);
    kj_sub(h, u2, u1);
    kj_sub(r, s2, s1);
    kj_bail(h);
    kj_sqr(h2, h);
    kj_mul(h3, h, h2);
    kj_mul(v, u1, h2);
    kj_sqr(x3, r);
    kj_sub(x3, x3, h3);
    kj_sub(x3, x3, v);
    kj_sub(x3, x3, v);
    kj_mul(z1, z1, z);
    kj_mul(z1, z1, h);
    kj_sub(v, v, x3);
    kj_mul(v, v, r);
    kj_mul(h3, s1, h3);
    kj_sub(y1, v, h3);
    return kj_copy(x1, x3);
}

// ---- binary inversion (public data, variable time) ----

// test r, imm32 / shrd dst, src, 1 / rcr r, 1 / neg r / jmp rel32 back.
fn kj_test(r: u64, imm: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xf7);
    xj_modrm_rr(0, r);
    return xj_d32(imm);
}

fn kj_shrd1(dst: u64, src: u64) -> u64 {
    xj_rex(1, src, dst);
    xj_b(0x0f);
    xj_b(0xac);
    xj_modrm_rr(src, dst);
    return xj_b(1);
}

fn kj_rcr1(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xd1);
    return xj_modrm_rr(3, r);
}

fn kj_neg(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xf7);
    return xj_modrm_rr(3, r);
}

fn kj_jmp(target: u64) -> u64 {
    xj_b(0xe9);
    return xj_d32(wsub(target, xj_pos + 4));
}

// rax, rcx, rdx, rsi = slot m's limbs and rbp (rbp = 0 or all ones).
@slots(k6v, m) fn kj_masked(m: u64) -> u64 {
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(m));
    kj_rr(KJ_OAND, KJ_RAX, KJ_RBP);
    kj_m(KJ_OMOV + 2, KJ_RCX, KJ_RBX, kj_ds(m) + 8);
    kj_rr(KJ_OAND, KJ_RCX, KJ_RBP);
    kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RBX, kj_ds(m) + 16);
    kj_rr(KJ_OAND, KJ_RDX, KJ_RBP);
    kj_m(KJ_OMOV + 2, KJ_RSI, KJ_RBX, kj_ds(m) + 24);
    return kj_rr(KJ_OAND, KJ_RSI, KJ_RBP);
}

// slot d = x / 2 mod m (x < 2^256, m odd at slot m): (x + (m if x odd))
// >> 1, the carry out of the sum shifted back in as bit 255.
@slots(k6v, d, x, m) fn kj_halve(d: u64, x: u64, m: u64) -> u64 {
    kj_m(KJ_OMOV + 2, KJ_RBP, KJ_RBX, kj_ds(x));
    kj_i8(4, KJ_RBP, 1);
    kj_neg(KJ_RBP);
    kj_masked(m);
    kj_m(KJ_OADD + 2, KJ_RAX, KJ_RBX, kj_ds(x));
    kj_m(KJ_OADC + 2, KJ_RCX, KJ_RBX, kj_ds(x) + 8);
    kj_m(KJ_OADC + 2, KJ_RDX, KJ_RBX, kj_ds(x) + 16);
    kj_m(KJ_OADC + 2, KJ_RSI, KJ_RBX, kj_ds(x) + 24);
    kj_rcr1(KJ_RSI);
    kj_rcr1(KJ_RDX);
    kj_rcr1(KJ_RCX);
    kj_rcr1(KJ_RAX);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RBX, kj_ds(d));
    kj_m(KJ_OMOV, KJ_RCX, KJ_RBX, kj_ds(d) + 8);
    kj_m(KJ_OMOV, KJ_RDX, KJ_RBX, kj_ds(d) + 16);
    return kj_m(KJ_OMOV, KJ_RSI, KJ_RBX, kj_ds(d) + 24);
}

// ---- inversion by safegcd, variable time (public data only) ----
// binv(&d, &a), &m in the argument word (slot KJ_PSL: p, else KJ_NSL: n):
// d = 1/a mod m for 0 < a < m. Bernstein-Yang divsteps in batches of 62
// with the variable-time step of libsecp256k1's modinv64_var (eta, the
// trailing zeros of g skipped at once, up to 6 low bits of g cleared per
// step through a table-free inverse of f mod 2^k), then the 2x2 matrix
// applied to f, g and to d, e (5 signed 62-bit limbs each) with one-operand
// imul (signed 64 x 64 -> 128), d and e kept divisible out of 2^62 by
// adding md, me times m (md = -(cd / m) mod 2^62). It stops when g = 0;
// then f = +-1 and d = +-1/a, normalized into [0, m). The frame (rsp) holds
// f, g, d, e at KJ_IF.., eta and the destination pointer.
const KJ_IF = 0;
const KJ_IG = 40;
const KJ_ID = 80;
const KJ_IE = 120;
const KJ_IETA = 160;
const KJ_IDST = 168;
const KJ_IFRAME = 176;
const KJ_RSP = 4;
const KJ_M62 = 4611686018427387903;
const KJ_CC_A = 7;
const KJ_CC_NS = 9;

// imul (ext 5) / mul (4) one-operand on a register: rdx:rax = rax r.
fn kj_imul1(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xf7);
    return xj_modrm_rr(5, r);
}

fn kj_imul1m(base: u64, disp: u64) -> u64 {
    xj_rex(1, 0, base);
    xj_b(0xf7);
    return xj_modrm_m(5, base, disp);
}

// shrd dst, src, n
fn kj_shrdn(dst: u64, src: u64, n: u64) -> u64 {
    xj_rex(1, src, dst);
    xj_b(0x0f);
    xj_b(0xac);
    xj_modrm_rr(src, dst);
    return xj_b(n);
}

// shl (4), shr (5) or sar (7) r, n (n >= 2) / by cl.
fn kj_sh(ext: u64, r: u64, n: u64) -> u64 {
    return xj_asm_sh64(ext, r, n);
}

fn kj_shcl(ext: u64, r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0xd3);
    return xj_modrm_rr(ext, r);
}

// bsf dst, src
fn kj_bsf(dst: u64, src: u64) -> u64 {
    xj_rex(1, dst, src);
    xj_b(0x0f);
    xj_b(0xbc);
    return xj_modrm_rr(dst, src);
}

// m's signed 62-bit limbs (0: p, 1: n) and m^-1 mod 2^62.
@total fn kj_ml(which: u64, i: u64) -> u64 {
    if which == 0 {
        if i == 0 {
            return wsub(0, 4294968273);
        }
        if i == 4 {
            return 256;
        }
        return 0;
    }
    if i == 0 {
        return 4598842128380346689;
    }
    if i == 1 {
        return 3079181878673178862;
    }
    if i == 2 {
        return wsub(0, 21);
    }
    if i == 4 {
        return 256;
    }
    return 0;
}

@total fn kj_minv(which: u64) -> u64 {
    if which == 0 {
        return 2866531139136965327;
    }
    return 3815112494326173377;
}

// acc (lo, hi) (+)= x [rsp + disp] (first: mov instead).
fn kj_imac(lo: u64, hi: u64, x: u64, disp: u64, first: u64) -> u64 {
    kj_rr(KJ_OMOV, KJ_RAX, x);
    kj_imul1m(KJ_RSP, disp);
    if first == 1 {
        kj_rr(KJ_OMOV, lo, KJ_RAX);
        return kj_rr(KJ_OMOV, hi, KJ_RDX);
    }
    kj_rr(KJ_OADD, lo, KJ_RAX);
    return kj_rr(KJ_OADC, hi, KJ_RDX);
}

// (lo, hi) >>= 62, arithmetic.
fn kj_ishr(lo: u64, hi: u64) -> u64 {
    kj_shrdn(lo, hi, 62);
    return kj_sh(7, hi, 62);
}

// [rsp + off] = lo & M62 (rsi), through rcx.
fn kj_istm(off: u64, lo: u64) -> u64 {
    kj_rr(KJ_OMOV, KJ_RCX, lo);
    kj_rr(KJ_OAND, KJ_RCX, KJ_RSI);
    return kj_m(KJ_OMOV, KJ_RCX, KJ_RSP, off);
}

// One batch: 62 divsteps on the low limbs (f r8, g r9, u v q r r10..r13,
// eta r14, steps left r15), then f, g and d, e times the matrix.
fn kj_ibatch(which: u64) -> u64 {
    kj_m(KJ_OMOV + 2, KJ_R8, KJ_RSP, KJ_IF);
    kj_m(KJ_OMOV + 2, KJ_R8 + 1, KJ_RSP, KJ_IG);
    kj_m(KJ_OMOV + 2, KJ_R14, KJ_RSP, KJ_IETA);
    kj_movi(KJ_R8 + 2, 1);
    kj_zero(KJ_R8 + 3);
    kj_zero(KJ_R12);
    kj_movi(KJ_R13, 1);
    kj_movi(KJ_R15, 62);
    let top = xj_pos;
    // zeros = ctz(g | -1 << i): g >>= zeros, u, v <<= zeros, eta, i -= zeros
    kj_movi(KJ_RAX, SK_ONES);
    kj_rr(KJ_OMOV, KJ_RCX, KJ_R15);
    kj_shcl(4, KJ_RAX);
    kj_rr(KJ_OOR, KJ_RAX, KJ_R8 + 1);
    kj_bsf(KJ_RCX, KJ_RAX);
    kj_shcl(5, KJ_R8 + 1);
    kj_shcl(4, KJ_R8 + 2);
    kj_shcl(4, KJ_R8 + 3);
    kj_rr(KJ_OSUB, KJ_R14, KJ_RCX);
    kj_rr(KJ_OSUB, KJ_R15, KJ_RCX);
    let done = kj_jcc_fwd(KJ_CC_Z);
    // limit = min(eta + 1, i) after the swap below; rdx = mask of the low
    // min(limit, 6 or 4) bits
    kj_rr(KJ_OTEST, KJ_R14, KJ_R14);
    let pos = kj_jcc_fwd(KJ_CC_NS);
    // eta < 0: eta = -eta, (f, g) = (g, -f), (u, q) = (q, -u), (v, r) = (r, -v)
    kj_neg(KJ_R14);
    let j = 0;
    while j < 3 fuel 3 {
        let a = KJ_R8 + 2 * j;
        let b = KJ_R8 + 1 + 2 * j;
        if j > 0 {
            a = KJ_R8 + 1 + j;
            b = KJ_R12 + j - 1;
        }
        kj_rr(KJ_OMOV, KJ_RAX, a);
        kj_rr(KJ_OMOV, a, b);
        kj_neg(KJ_RAX);
        kj_rr(KJ_OMOV, b, KJ_RAX);
        j = j + 1;
    }
    kj_lea(KJ_RCX, KJ_R14, 1);
    kj_rr(KJ_OCMP, KJ_RCX, KJ_R15);
    kj_cmov(KJ_CC_A, KJ_RCX, KJ_R15);
    kj_neg(KJ_RCX);
    xj_asm_addi64(KJ_RCX, 64);
    kj_movi(KJ_RDX, SK_ONES);
    kj_shcl(5, KJ_RDX);
    kj_i8(4, KJ_RDX, 63);
    // w = f g (f^2 - 2) mod 2^6
    kj_rr(KJ_OMOV, KJ_RAX, KJ_R8);
    kj_imul(KJ_RAX, KJ_R8);
    kj_i8(5, KJ_RAX, 2);
    kj_imul(KJ_RAX, KJ_R8 + 1);
    kj_imul(KJ_RAX, KJ_R8);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RDX);
    let upd = kj_jmp_fwd();
    kj_patch(pos);
    kj_lea(KJ_RCX, KJ_R14, 1);
    kj_rr(KJ_OCMP, KJ_RCX, KJ_R15);
    kj_cmov(KJ_CC_A, KJ_RCX, KJ_R15);
    kj_neg(KJ_RCX);
    xj_asm_addi64(KJ_RCX, 64);
    kj_movi(KJ_RDX, SK_ONES);
    kj_shcl(5, KJ_RDX);
    kj_i8(4, KJ_RDX, 15);
    // w = -(f + ((f + 1) & 4) 2) g mod 2^4
    kj_lea(KJ_RAX, KJ_R8, 1);
    kj_i8(4, KJ_RAX, 4);
    kj_rr(KJ_OADD, KJ_RAX, KJ_RAX);
    kj_rr(KJ_OADD, KJ_RAX, KJ_R8);
    kj_neg(KJ_RAX);
    kj_imul(KJ_RAX, KJ_R8 + 1);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RDX);
    kj_patch(upd);
    // g += f w, q += u w, r += v w
    kj_rr(KJ_OMOV, KJ_RDX, KJ_R8);
    kj_imul(KJ_RDX, KJ_RAX);
    kj_rr(KJ_OADD, KJ_R8 + 1, KJ_RDX);
    kj_rr(KJ_OMOV, KJ_RDX, KJ_R8 + 2);
    kj_imul(KJ_RDX, KJ_RAX);
    kj_rr(KJ_OADD, KJ_R12, KJ_RDX);
    kj_rr(KJ_OMOV, KJ_RDX, KJ_R8 + 3);
    kj_imul(KJ_RDX, KJ_RAX);
    kj_rr(KJ_OADD, KJ_R13, KJ_RDX);
    kj_jmp(top);
    kj_patch(done);
    kj_m(KJ_OMOV, KJ_R14, KJ_RSP, KJ_IETA);
    kj_movi(KJ_RSI, KJ_M62);
    // (f, g): cf r8:r9, cg r14:r15 (u v q r in r10..r13)
    let i = 0;
    while i < 5 fuel 5 {
        let fi = KJ_IF + 8 * i;
        let gi = KJ_IG + 8 * i;
        kj_imac(KJ_R8, KJ_R8 + 1, KJ_R8 + 2, fi, i == 0);
        kj_imac(KJ_R8, KJ_R8 + 1, KJ_R8 + 3, gi, 0);
        kj_imac(KJ_R14, KJ_R15, KJ_R12, fi, i == 0);
        kj_imac(KJ_R14, KJ_R15, KJ_R13, gi, 0);
        if i > 0 {
            kj_istm(fi - 8, KJ_R8);
            kj_istm(gi - 8, KJ_R14);
        }
        kj_ishr(KJ_R8, KJ_R8 + 1);
        kj_ishr(KJ_R14, KJ_R15);
        i = i + 1;
    }
    kj_m(KJ_OMOV, KJ_R8, KJ_RSP, KJ_IF + 32);
    kj_m(KJ_OMOV, KJ_R14, KJ_RSP, KJ_IG + 32);
    // (d, e): md rbp, me rdi from the signs of d and e
    kj_m(KJ_OMOV + 2, KJ_RBP, KJ_RSP, KJ_ID + 32);
    kj_sh(7, KJ_RBP, 63);
    kj_m(KJ_OMOV + 2, KJ_RDI, KJ_RSP, KJ_IE + 32);
    kj_sh(7, KJ_RDI, 63);
    kj_rr(KJ_OMOV, KJ_RBX, KJ_R8 + 2);
    kj_rr(KJ_OAND, KJ_RBX, KJ_RBP);
    kj_rr(KJ_OMOV, KJ_RCX, KJ_R8 + 3);
    kj_rr(KJ_OAND, KJ_RCX, KJ_RDI);
    kj_rr(KJ_OADD, KJ_RBX, KJ_RCX);
    kj_rr(KJ_OAND, KJ_RBP, KJ_R12);
    kj_rr(KJ_OAND, KJ_RDI, KJ_R13);
    kj_rr(KJ_OADD, KJ_RDI, KJ_RBP);
    kj_rr(KJ_OMOV, KJ_RBP, KJ_RBX);
    i = 0;
    while i < 5 fuel 5 {
        let di = KJ_ID + 8 * i;
        let ei = KJ_IE + 8 * i;
        kj_imac(KJ_R8, KJ_R8 + 1, KJ_R8 + 2, di, i == 0);
        kj_imac(KJ_R8, KJ_R8 + 1, KJ_R8 + 3, ei, 0);
        kj_imac(KJ_R14, KJ_R15, KJ_R12, di, i == 0);
        kj_imac(KJ_R14, KJ_R15, KJ_R13, ei, 0);
        if i == 0 {
            // md -= (minv cd + md) & M62, me likewise
            kj_movi(KJ_RBX, kj_minv(which));
            kj_imul(KJ_RBX, KJ_R8);
            kj_rr(KJ_OADD, KJ_RBX, KJ_RBP);
            kj_rr(KJ_OAND, KJ_RBX, KJ_RSI);
            kj_rr(KJ_OSUB, KJ_RBP, KJ_RBX);
            kj_movi(KJ_RBX, kj_minv(which));
            kj_imul(KJ_RBX, KJ_R14);
            kj_rr(KJ_OADD, KJ_RBX, KJ_RDI);
            kj_rr(KJ_OAND, KJ_RBX, KJ_RSI);
            kj_rr(KJ_OSUB, KJ_RDI, KJ_RBX);
        }
        let ml = kj_ml(which, i);
        if ml != 0 {
            kj_movi(KJ_RBX, ml);
            kj_rr(KJ_OMOV, KJ_RAX, KJ_RBX);
            kj_imul1(KJ_RBP);
            kj_rr(KJ_OADD, KJ_R8, KJ_RAX);
            kj_rr(KJ_OADC, KJ_R8 + 1, KJ_RDX);
            kj_rr(KJ_OMOV, KJ_RAX, KJ_RBX);
            kj_imul1(KJ_RDI);
            kj_rr(KJ_OADD, KJ_R14, KJ_RAX);
            kj_rr(KJ_OADC, KJ_R15, KJ_RDX);
        }
        if i > 0 {
            kj_istm(di - 8, KJ_R8);
            kj_istm(ei - 8, KJ_R14);
        }
        kj_ishr(KJ_R8, KJ_R8 + 1);
        kj_ishr(KJ_R14, KJ_R15);
        i = i + 1;
    }
    kj_m(KJ_OMOV, KJ_R8, KJ_RSP, KJ_ID + 32);
    return kj_m(KJ_OMOV, KJ_R14, KJ_RSP, KJ_IE + 32);
}

// r8..r12 += m & rax (limbwise), through rdx.
fn kj_iaddm(which: u64) -> u64 {
    let i = 0;
    while i < 5 fuel 5 {
        let ml = kj_ml(which, i);
        if ml != 0 {
            kj_movi(KJ_RDX, ml);
            kj_rr(KJ_OAND, KJ_RDX, KJ_RAX);
            kj_rr(KJ_OADD, KJ_R8 + i, KJ_RDX);
        }
        i = i + 1;
    }
    return 0;
}

// r9..r12 += carries of r8..r11 (>> 62, arithmetic), the low limbs masked
// by rsi, through rdx.
fn kj_icarry() -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        kj_rr(KJ_OMOV, KJ_RDX, KJ_R8 + i);
        kj_sh(7, KJ_RDX, 62);
        kj_rr(KJ_OADD, KJ_R8 + i + 1, KJ_RDX);
        kj_rr(KJ_OAND, KJ_R8 + i, KJ_RSI);
        i = i + 1;
    }
    return 0;
}

// The inversion for modulus which (0 p, 1 n): a at [rsi], d to [rdi].
fn kj_gen_ibody(which: u64) -> u64 {
    kj_m(KJ_OMOV, KJ_RDI, KJ_RSP, KJ_IDST);
    let i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV + 2, KJ_R8 + i, KJ_RSI, 8 * i);
        i = i + 1;
    }
    kj_movi(KJ_RSI, KJ_M62);
    // g = a in 62-bit limbs
    kj_rr(KJ_OMOV, KJ_RAX, KJ_R8);
    kj_rr(KJ_OAND, KJ_RAX, KJ_RSI);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RSP, KJ_IG);
    i = 1;
    while i < 4 fuel 3 {
        kj_rr(KJ_OMOV, KJ_RAX, KJ_R8 + i - 1);
        kj_shrdn(KJ_RAX, KJ_R8 + i, 64 - 2 * i);
        kj_rr(KJ_OAND, KJ_RAX, KJ_RSI);
        kj_m(KJ_OMOV, KJ_RAX, KJ_RSP, KJ_IG + 8 * i);
        i = i + 1;
    }
    kj_sh(5, KJ_R8 + 3, 56);
    kj_m(KJ_OMOV, KJ_R8 + 3, KJ_RSP, KJ_IG + 32);
    // f = m, d = 0, e = 1, eta = -1
    kj_zero(KJ_RDX);
    i = 0;
    while i < 5 fuel 5 {
        kj_movi(KJ_RAX, kj_ml(which, i));
        kj_m(KJ_OMOV, KJ_RAX, KJ_RSP, KJ_IF + 8 * i);
        kj_m(KJ_OMOV, KJ_RDX, KJ_RSP, KJ_ID + 8 * i);
        kj_m(KJ_OMOV, KJ_RDX, KJ_RSP, KJ_IE + 8 * i);
        i = i + 1;
    }
    kj_movi(KJ_RAX, 1);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RSP, KJ_IE);
    kj_movi(KJ_RAX, SK_ONES);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RSP, KJ_IETA);
    // batches until g = 0
    let top = xj_pos;
    kj_ibatch(which);
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RSP, KJ_IG);
    i = 1;
    while i < 5 fuel 4 {
        kj_m(KJ_OOR + 2, KJ_RAX, KJ_RSP, KJ_IG + 8 * i);
        i = i + 1;
    }
    kj_jcc(KJ_CC_NZ, top);
    // d (in (-2m, m)) times the sign of f, into [0, m)
    i = 0;
    while i < 5 fuel 5 {
        kj_m(KJ_OMOV + 2, KJ_R8 + i, KJ_RSP, KJ_ID + 8 * i);
        i = i + 1;
    }
    kj_rr(KJ_OMOV, KJ_RAX, KJ_R12);
    kj_sh(7, KJ_RAX, 63);
    kj_iaddm(which);
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RSP, KJ_IF + 32);
    kj_sh(7, KJ_RAX, 63);
    i = 0;
    while i < 5 fuel 5 {
        kj_rr(KJ_OXOR, KJ_R8 + i, KJ_RAX);
        kj_rr(KJ_OSUB, KJ_R8 + i, KJ_RAX);
        i = i + 1;
    }
    kj_icarry();
    kj_rr(KJ_OMOV, KJ_RAX, KJ_R12);
    kj_sh(7, KJ_RAX, 63);
    kj_iaddm(which);
    kj_icarry();
    // back to four 64-bit words
    kj_rr(KJ_OMOV, KJ_RAX, KJ_R8 + 1);
    kj_sh(4, KJ_RAX, 62);
    kj_rr(KJ_OOR, KJ_R8, KJ_RAX);
    i = 1;
    while i < 4 fuel 3 {
        kj_rr(KJ_OMOV, KJ_RAX, KJ_R8 + i + 1);
        kj_sh(4, KJ_RAX, 62 - 2 * i);
        kj_sh(5, KJ_R8 + i, 2 * i);
        kj_rr(KJ_OOR, KJ_R8 + i, KJ_RAX);
        i = i + 1;
    }
    kj_m(KJ_OMOV + 2, KJ_RDI, KJ_RSP, KJ_IDST);
    i = 0;
    while i < 4 fuel 4 {
        kj_m(KJ_OMOV, KJ_R8 + i, KJ_RDI, 8 * i);
        i = i + 1;
    }
    return 0;
}

fn kj_gen_binv(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    xj_asm_subi64(KJ_RSP, KJ_IFRAME);
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(KJ_W));
    kj_lea(KJ_RCX, KJ_RBX, kj_ds(KJ_PSL));
    kj_rr(KJ_OCMP, KJ_RAX, KJ_RCX);
    let isn = kj_jcc_fwd(KJ_CC_NZ);
    kj_gen_ibody(0);
    let end = kj_jmp_fwd();
    kj_patch(isn);
    kj_gen_ibody(1);
    kj_patch(end);
    xj_asm_addi64(KJ_RSP, KJ_IFRAME);
    kj_epilogue_bail();
    return at;
}

// rtab(&e, _): the R-table entry at slots e..e+4 from K6_ACC: X, beta X, Y,
// -Y, Z.
fn kj_gen_rtab(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    xj_asm_push(KJ_RDI);
    kj_mul(KJ_T, K6_ACC, K6_BETA);
    kj_canon(KJ_T);
    kj_sub(KJ_T + 1, K6_ZERO, K6_ACC + 1);
    xj_asm_pop(KJ_RDI);
    kj_copym(KJ_RDI, 0, KJ_RBX, kj_ds(K6_ACC));
    kj_copym(KJ_RDI, 32, KJ_RBX, kj_ds(KJ_T));
    kj_copym(KJ_RDI, 64, KJ_RBX, kj_ds(K6_ACC + 1));
    kj_copym(KJ_RDI, 96, KJ_RBX, kj_ds(KJ_T + 1));
    kj_copym(KJ_RDI, 128, KJ_RBX, kj_ds(K6_ACC + 2));
    kj_epilogue_bail();
    return at;
}

// rtab2(): the whole R table from K6_RP (affine R) with one Z for every
// entry (libsecp256k1's odd-multiples table with a global z). With 2R =
// (X, Y, C) in K6_RD, 2R is affine on the curve isomorphic under C, where
// R is P_0 = (x C^2, y C^3, 1); P_{i+1} = P_i + 2R by madd, Z_{i+1} = Z_i h_i
// (h_i kept in entry i's Z slot), and entry i (2i + 1) R is X_i (Z_7/Z_i)^2,
// Y_i (Z_7/Z_i)^3 with Z = C Z_7 for all i. Returns 0, or 1 when an
// addition had h = 0 (never: n is prime; the caller then builds the table
// one entry at a time).
fn kj_gen_rtab2(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    let ax = K6_ACC;
    let ay = K6_ACC + 1;
    let az = K6_ACC + 2;
    kj_copy(ax, K6_RP);
    kj_copy(ay, K6_RP + 1);
    kj_copy(az, K6_ONE);
    kj_dbl_acc();
    kj_copy(K6_RD, ax);
    kj_copy(K6_RD + 1, ay);
    kj_copy(K6_RD + 2, az);
    let zs = KJ_T + 11;
    let zs2 = KJ_T + 12;
    let zs3 = KJ_T + 13;
    let zg = KJ_T + 14;
    kj_sqr(zs2, K6_RD + 2);
    kj_mul(zs3, zs2, K6_RD + 2);
    kj_mul(ax, K6_RP, zs2);
    kj_mul(ay, K6_RP + 1, zs3);
    kj_copy(az, K6_ONE);
    let i = 0;
    while i < 8 fuel 8 {
        let e = K6_RTAB + 5 * i;
        kj_copy(e, ax);
        kj_copy(e + 2, ay);
        if i < 7 {
            kj_copy(KJ_T, K6_RD);
            kj_copy(KJ_T + 1, K6_RD + 1);
            kj_madd_zp(K6_ACC + 2);
            kj_copy(e + 4, KJ_T + 5);
        }
        i = i + 1;
    }
    kj_mul(zg, K6_RD + 2, az);
    kj_canon(zg);
    i = 0;
    while i < 7 fuel 7 {
        let e = K6_RTAB + 5 * (6 - i);
        if i == 0 {
            kj_copy(zs, e + 4);
        } else {
            kj_mul(zs, zs, e + 4);
        }
        kj_sqr(zs2, zs);
        kj_mul(zs3, zs2, zs);
        kj_mul(e, e, zs2);
        kj_mul(e + 2, e + 2, zs3);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        let e = K6_RTAB + 5 * i;
        kj_canon(e);
        kj_canon(e + 2);
        kj_mul(e + 1, e, K6_BETA);
        kj_canon(e + 1);
        kj_sub(e + 3, K6_ZERO, e + 2);
        kj_copy(e + 4, zg);
        i = i + 1;
    }
    kj_canon_n(K6_RD, 3);
    kj_canon_n(K6_ACC, 3);
    kj_epilogue_bail();
    return at;
}

// K6_ACC = 2 K6_ACC in place (kj_gen_dbl's formulas; each result slot is
// written after its last read).
fn kj_dbl_acc() -> u64 {
    let px = K6_ACC;
    let py = K6_ACC + 1;
    let pz = K6_ACC + 2;
    let s = KJ_T + 3;
    let l = KJ_T + 4;
    let t = KJ_T + 5;
    kj_mul(pz, py, pz);
    kj_sqr(s, py);
    kj_sqr(l, px);
    kj_halve(t, l, KJ_PSL);
    kj_movi(KJ_RBP, K6_C);
    kj_add(l, l, t);
    kj_mul(t, px, s);
    kj_sqr(px, l);
    kj_sub(px, px, t);
    kj_sub(px, px, t);
    kj_sqr(s, s);
    kj_sub(t, t, px);
    kj_mul(py, l, t);
    return kj_sub(py, py, s);
}

// shamir(&naf, top): k6_shamir's loop below digit position top, reading
// its wNAF digits from ec_naf (at &naf; stream j at 264 j) and the sign
// flips of the lambda halves (0 or 1, streams 0..3) from slot K6_SH + 1:
// for k = top - 1 down to 0, K6_ACC = 2 K6_ACC, then each nonzero digit's
// table point added (streams 0, 1 the affine G table, 2, 3 the R table,
// which kj_gen_rtab2 built with one Z, zg). The loop runs on the curve
// isomorphic under zg, where the R entries are affine and the G entries have
// Z = 1 / zg (madd with zs): K6_ACC (X, Y, Z) is (X zg^2, Y zg^3, Z) there,
// and back as (X, Y, Z zg) on exit and on a bail. K6_ACC is past infinity on
// entry. Then writes K6_ACC's affine x,
// y to slots K6_AX, K6_AY (K6_ACC stays Jacobian), unless slot K6_JF is
// nonzero (ec_recover_batch, which inverts every Z at once). Returns 0, or 1 +
// (4 k + j) for the first addition with h = 0 (a doubling or infinity:
// K6_ACC is as before it, and the tl0 code goes on from it). Slot K6_SH
// holds the position, the digit pointer and the stream, since the field
// calls take every register.
fn kj_gen_shamir(base: u64, o_binv: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    let sk = kj_ds(K6_SH);
    let sp = kj_ds(K6_SH) + 8;
    let sj = kj_ds(K6_SH) + 16;
    let sb = kj_ds(K6_SH) + 24;
    let fl = kj_ds(K6_SH + 1);
    kj_m(KJ_OMOV, KJ_RSI, KJ_RBX, sk);
    kj_m(KJ_OMOV, KJ_RDI, KJ_RBX, sb);
    let zgs = K6_RTAB + 4;
    kj_sqr(KJ_T + 12, zgs);
    kj_mul(K6_ACC, K6_ACC, KJ_T + 12);
    kj_mul(KJ_T + 12, KJ_T + 12, zgs);
    kj_mul(K6_ACC + 1, K6_ACC + 1, KJ_T + 12);
    let top = xj_pos;
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, sk);
    kj_rr(KJ_OTEST, KJ_RAX, KJ_RAX);
    let done = kj_jcc_fwd(KJ_CC_Z);
    xj_asm_subi64(KJ_RAX, 1);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RBX, sk);
    xj_asm_sh64(XJ_SHL, KJ_RAX, 3);
    kj_m(KJ_OADD + 2, KJ_RAX, KJ_RBX, sb);
    kj_m(KJ_OMOV, KJ_RAX, KJ_RBX, sp);
    kj_dbl_acc();
    let j = 0;
    while j < 4 fuel 4 {
        kj_m(KJ_OMOV + 2, KJ_RDX, KJ_RBX, sp);
        kj_m(KJ_OMOV + 2, KJ_RCX, KJ_RDX, 8 * 264 * j);
        kj_rr(KJ_OTEST, KJ_RCX, KJ_RCX);
        let skip = kj_jcc_fwd(KJ_CC_Z);
        kj_movi(KJ_RAX, j);
        kj_m(KJ_OMOV, KJ_RAX, KJ_RBX, sj);
        kj_rr(KJ_OMOV, KJ_RAX, KJ_RCX);
        kj_i8(4, KJ_RCX, 1);
        kj_m(KJ_OXOR + 2, KJ_RCX, KJ_RBX, fl + 8 * j);
        xj_asm_sh64(XJ_SHL, KJ_RCX, 5);
        xj_asm_sh64(XJ_SHR, KJ_RAX, 2);
        if j < 2 {
            // x (beta x for stream 1) at GTAB + 4 i, y or -y at + 2, + 3
            xj_asm_sh64(XJ_SHL, KJ_RAX, 7);
            kj_rr(KJ_OMOV, KJ_RSI, KJ_RAX);
            kj_rr(KJ_OADD, KJ_RSI, KJ_RBX);
            kj_rr(KJ_OADD, KJ_RCX, KJ_RSI);
            kj_copym(KJ_RBX, kj_ds(KJ_T), KJ_RSI, kj_ds(K6_GTAB + j));
            kj_copym(KJ_RBX, kj_ds(KJ_T + 1), KJ_RCX, kj_ds(K6_GTAB + 2));
            kj_madd_zs(zgs);
        } else {
            // X (beta X), Y or -Y at RTAB + 5 i, + 2 or + 3 (Z = zg)
            kj_movi(KJ_RDX, 160);
            kj_imul(KJ_RAX, KJ_RDX);
            kj_rr(KJ_OMOV, KJ_RSI, KJ_RAX);
            kj_rr(KJ_OADD, KJ_RSI, KJ_RBX);
            kj_rr(KJ_OADD, KJ_RCX, KJ_RSI);
            kj_copym(KJ_RBX, kj_ds(KJ_T), KJ_RSI, kj_ds(K6_RTAB + j - 2));
            kj_copym(KJ_RBX, kj_ds(KJ_T + 1), KJ_RCX, kj_ds(K6_RTAB + 2));
            kj_madd_zp(K6_ACC + 2);
        }
        kj_patch(skip);
        j = j + 1;
    }
    kj_jmp(top);
    // affine: zi = 1/Z (the binv entry), x = X zi^2, y = Y zi^3
    kj_patch(done);
    kj_mul(K6_ACC + 2, K6_ACC + 2, zgs);
    kj_canon_n(K6_ACC, 3);
    // K6_JF set: K6_ACC stays Jacobian, no inversion here
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, kj_ds(K6_JF));
    kj_rr(KJ_OTEST, KJ_RAX, KJ_RAX);
    let jac = kj_jcc_fwd(KJ_CC_NZ);
    let zi = KJ_T;
    let zi2 = KJ_T + 1;
    kj_lea(KJ_RAX, KJ_RBX, kj_ds(KJ_PSL));
    kj_m(KJ_OMOV, KJ_RAX, KJ_RBX, kj_ds(KJ_W));
    kj_lea(KJ_RDI, KJ_RBX, kj_ds(zi));
    kj_lea(KJ_RSI, KJ_RBX, kj_ds(K6_ACC + 2));
    kj_call(o_binv);
    kj_sqr(zi2, zi);
    kj_mul(K6_AX, K6_ACC, zi2);
    kj_mul(zi2, zi2, zi);
    kj_mul(K6_AY, K6_ACC + 1, zi2);
    kj_canon(K6_AX);
    kj_canon(K6_AY);
    kj_zero(KJ_RAX);
    let out = kj_jmp_fwd();
    kj_patch(jac);
    kj_zero(KJ_RAX);
    let out2 = kj_jmp_fwd();
    let i = 0;
    while i < kj_nepi fuel 8 {
        kj_patch(kj_epi[i]);
        i = i + 1;
    }
    kj_nepi = 0;
    kj_mul(K6_ACC + 2, K6_ACC + 2, zgs);
    kj_canon_n(K6_ACC, 3);
    kj_m(KJ_OMOV + 2, KJ_RAX, KJ_RBX, sk);
    xj_asm_sh64(XJ_SHL, KJ_RAX, 2);
    kj_m(KJ_OOR + 2, KJ_RAX, KJ_RBX, sj);
    xj_asm_addi64(KJ_RAX, 1);
    kj_patch(out);
    kj_patch(out2);
    kj_epilogue_tail();
    return at;
}

// mul(&d, &a), &b in the argument word: the subroutine at sub.
fn kj_gen_mulentry(base: u64, sub: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    kj_m(KJ_OMOV + 2, KJ_RCX, KJ_RBX, kj_ds(KJ_W));
    kj_call(sub);
    kj_epilogue_bail();
    return at;
}

// sqrn(&d, &a): d = a^2, then k - 1 squarings in place (k in the count
// word, consumed).
fn kj_gen_sqrn(base: u64) -> u64 {
    let at = xj_pos;
    kj_prologue(base);
    kj_call(kj_off_sqr);
    xj_asm_dec64_m(KJ_RBX, kj_ds(KJ_W) + 8);
    let done = kj_jcc_fwd(KJ_CC_Z);
    kj_rr(KJ_OMOV, KJ_RSI, KJ_RDI);
    let top = xj_pos;
    kj_call(kj_off_sqr);
    xj_asm_dec64_m(KJ_RBX, kj_ds(KJ_W) + 8);
    kj_jcc(KJ_CC_NZ, top);
    kj_patch(done);
    kj_canon_m(KJ_RDI, 0);
    kj_epilogue_bail();
    return at;
}

// The address of ec_naf (the 8 bytes after ec_naf_at), checked as kj_find
// checks k6v's; else 0.
fn kj_find_naf() -> u64 {
    let a = bufaddr(ec_naf_at) + 8;
    let s0 = ec_naf[0];
    let s1 = ec_naf[1055];
    ec_naf[0] = 0x5ec9256b1a7e0011;
    ec_naf[1055] = 0x0123456789abcd11;
    let ok = 0;
    if load64(a) == 0x5ec9256b1a7e0011 && load64(a + 8 * 1055) == 0x0123456789abcd11 {
        ok = 1;
    }
    ec_naf[0] = s0;
    ec_naf[1055] = s1;
    if ok == 1 {
        return a;
    }
    return 0;
}

// The address of k6v (k6n for which 1): the 8 bytes after its anchor
// buffer, when a pattern written through the array reads back there at
// both ends; else 0.
fn kj_find(which: u64) -> u64 {
    let a = bufaddr(k6v_at) + 8;
    let n = K6_WORDS;
    if which == 1 {
        a = bufaddr(k6n_at) + 8;
        n = K6N_WORDS;
    }
    let s0 = k6v[0];
    let s1 = k6v[n - 1];
    if which == 1 {
        s0 = k6n[0];
        s1 = k6n[n - 1];
    }
    let ok = 1;
    let k = 0;
    while k < 2 fuel 2 {
        let p0 = 0x5ec9256b1a7e0000 + k;
        let p1 = 0x0123456789abcdef ^ k;
        if which == 1 {
            k6n[0] = p0;
            k6n[n - 1] = p1;
        } else {
            k6v[0] = p0;
            k6v[n - 1] = p1;
        }
        if load64(a) != p0 || load64(a + 8 * (n - 1)) != p1 {
            ok = 0;
        }
        k = k + 1;
    }
    if which == 1 {
        k6n[0] = s0;
        k6n[n - 1] = s1;
    } else {
        k6v[0] = s0;
        k6v[n - 1] = s1;
    }
    if ok == 0 {
        return 0;
    }
    return a;
}

// 1 when cpuid leaf 7 has BMI2 (ebx bit 8) and ADX (ebx bit 19), unless
// kj_adx_off asks for the plain mul forms (the tests run both).
fn kj_have_adx() -> u64 {
    if kj_adx_off == 1 {
        return 0;
    }
    let f = xjn_probe_build();
    let buf = arena_alloc(16);
    call2(f, 0, buf);
    if xjn_get32(buf) < 7 {
        return 0;
    }
    call2(f, 7, buf);
    let b = xjn_get32(buf + 4);
    if ((b >> 8) & 1) == 1 && ((b >> 19) & 1) == 1 {
        return 1;
    }
    return 0;
}

// The page's routines in the perf map (jit_map.tl), in jm_mark order.
var kj_jm_names: [u8; 128] = "secp_sqr secp_mul secp_dbl secp_madd secp_jadd secp_mulentry secp_sqrn secp_binv secp_rtab secp_rtab2 secp_shamir";

fn secp256k1_use_jit() -> u64 {
    sk_init();
    k6_init();
    let base = kj_find(0);
    let nbase = kj_find(1);
    if base == 0 || nbase == 0 {
        return secp256k1_use_generic();
    }
    k6v[KJ_NSL * 4] = K6N_0;
    k6v[KJ_NSL * 4 + 1] = K6N_1;
    k6v[KJ_NSL * 4 + 2] = K6N_2;
    k6v[KJ_NSL * 4 + 3] = K6N_3;
    k6v[KJ_PSL * 4] = 18446744069414583343;
    k6v[KJ_PSL * 4 + 1] = SK_ONES;
    k6v[KJ_PSL * 4 + 2] = SK_ONES;
    k6v[KJ_PSL * 4 + 3] = SK_ONES;
    if kj_page == 0 {
        kj_adx_ok = kj_have_adx();
        xj_begin();
        kj_off_sqr = xj_pos;
        if kj_adx_ok == 1 {
            kj_gen_mulx(1, 0);
        } else {
            kj_gen_mul(1, 0);
        }
        kj_off_mul = xj_pos;
        if kj_adx_ok == 1 {
            kj_gen_mulx(0, 0);
        } else {
            kj_gen_mul(0, 0);
        }
        let o_mulc = xj_pos;
        if kj_adx_ok == 1 {
            kj_gen_mulx(0, 1);
        } else {
            kj_gen_mul(0, 1);
        }
        let o_dbl = kj_gen_dbl(base);
        let o_madd = kj_gen_madd(base);
        let o_jadd = kj_gen_jadd(base);
        let o_mul = kj_gen_mulentry(base, o_mulc);
        let o_sqrn = kj_gen_sqrn(base);
        let o_binv = kj_gen_binv(base);
        let o_rtab = kj_gen_rtab(base);
        let o_rtab2 = kj_gen_rtab2(base);
        let o_shamir = kj_gen_shamir(base, o_binv);
        kj_page = xj_end();
        if jm_on() == 1 {
            jm_mark(kj_off_sqr);
            jm_mark(kj_off_mul);
            jm_mark(o_dbl);
            jm_mark(o_madd);
            jm_mark(o_jadd);
            jm_mark(o_mul);
            jm_mark(o_sqrn);
            jm_mark(o_binv);
            jm_mark(o_rtab);
            jm_mark(o_rtab2);
            jm_mark(o_shamir);
            jm_page(kj_page, xj_len, bufaddr(kj_jm_names));
        }
        kj_e_rtab = kj_page + o_rtab;
        kj_e_rtab2 = kj_page + o_rtab2;
        kj_e_shamir = kj_page + o_shamir;
        kj_e_binv = kj_page + o_binv;
        kj_e_dbl = kj_page + o_dbl;
        kj_e_madd = kj_page + o_madd;
        kj_e_jadd = kj_page + o_jadd;
        kj_e_mul = kj_page + o_mul;
        kj_e_sqrn = kj_page + o_sqrn;
    }
    k6j_vbase = base;
    k6j_nbase = nbase;
    k6j_dbl = kj_e_dbl;
    k6j_madd = kj_e_madd;
    k6j_jadd = kj_e_jadd;
    k6j_mul = kj_e_mul;
    k6j_sqrn = kj_e_sqrn;
    k6j_binv = kj_e_binv;
    k6j_rtab = kj_e_rtab;
    k6j_rtab2 = kj_e_rtab2;
    k6j_naf = kj_find_naf();
    k6j_shamir = 0;
    if k6j_naf != 0 {
        k6j_shamir = kj_e_shamir;
    }
    k6_gbig();
    return 1;
}

@total fn secp256k1_use_generic() -> u64 {
    k6j_dbl = 0;
    k6j_madd = 0;
    k6j_jadd = 0;
    k6j_mul = 0;
    k6j_sqrn = 0;
    k6j_binv = 0;
    k6j_rtab = 0;
    k6j_rtab2 = 0;
    k6j_shamir = 0;
    return 0;
}
@legacy;
