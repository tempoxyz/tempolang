// x86-64 encoder forms for generated crypto code, and two whole functions
// built on them: blake2b's 10-round loop (EIP-152 blake2f) and sha256's
// multi-block compression. Moved from exec/pc_jit.tl (pcj_* / pjs_*) into
// crypto so exec and the crypto suites share one checked encoder; every
// form is checked byte for byte against GNU as by tests/crypto/x86/run.sh
// (drivers/x86_crypto.tl) and both functions against the tl0 references by
// drivers/x86_jit_rt.tl. Needs only rt.tl (and the runtime builtins mmap,
// mprotect, store8); no names from x86.tl, so it links with or without it.
//
// Buffer: forms append bytes at xj_code + xj_pos (xj_code any writable
// address: an arena buffer, or an mmap'd page as the builders use).
// Registers: general register numbers 0..15 (rax rcx rdx rbx rsp rbp rsi rdi
// r8..r15). Memory operands are [base + disp32], always the disp32 form
// (ModRM mod 10; base rsp/r12 adds the SIB byte 24), disp the low 32 bits.
// Encodings are the ones GNU as picks: the r/m,r direction for reg-reg ALU
// ops (01 add, 09 or, 21 and, 31 xor, 89 mov), D1 for shifts by 1, 83 ib
// for immediates that fit a signed byte and 05 id for rax/eax.
//
// Forms (op: XJ_ADD XJ_OR XJ_AND XJ_XOR XJ_MOV for the r/m,r direction;
// op + 2 is the r,r/m direction, i.e. a load: 8b mov, 03 add, 33 xor ...):
//   xj_asm_rr64(op, dst, src) / xj_asm_rr32     dst op= src
//   xj_asm_m64(op, reg, base, disp) / xj_asm_m32 [base+disp] op= reg (op)
//                                                or reg op= [base+disp] (op+2)
//   xj_asm_sh64(ext, r, n) / xj_asm_sh32        C1 /ext ib (XJ_ROL 0,
//                                                XJ_ROR 1, XJ_SHL 4, XJ_SHR 5)
//   xj_asm_sh64_m(ext, base, disp, n) / xj_asm_sh32_m   same on memory
//   xj_asm_addi64(r, imm) / xj_asm_addi32       r += imm (imm64 must be a
//                                                sign-extended 32-bit value)
//   xj_asm_bswap64(r) / xj_asm_bswap32(r)
//   xj_asm_push(r) / xj_asm_pop(r)
//   xj_asm_dec64_m(base, disp) / xj_asm_dec32_m(base, disp)
//   xj_asm_jnz32(target)   jnz rel32 to buffer offset target (rel to the
//                          end of this 6-byte instruction)
//   xj_asm_ret()
//
// Whole functions (each built once into its own mmap'd page, then made
// read+exec; returns the code address, call it with call2):
//   xj_blake2b_build() -> f, f(st, nblocks): st = v[0..16] (u64 LE at st)
//     || m[0..16] (st + 128) || count (u64 at st + 256); runs nblocks >= 1
//     times the 10 rounds of sigma 0..9 on v in place (no feed-forward:
//     EIP-152's F does h ^= v_lo ^ v_hi itself). v0..v11, v14, v15 live in
//     registers, v12 and v13 in memory (memory-operand forms).
//   xj_sha256_build() -> f, f(st, src): st = H[0..8] (u32 LE at st) ||
//     W[0..64] (u32, st + 32) || block count (u32 at st + 288, >= 1); src =
//     the first of count consecutive 64-byte blocks. H += compress(block)
//     for each. State in r8d..r15d (names rotate at generation time),
//     temps eax ecx edx ebx.
// Both save rbx, rbp and r12..r15 as needed (SysV). Code size: blake2b
// about 8 KB, sha256 about 14 KB; each page is 64 KB.

const XJ_ADD = 0x01;
const XJ_OR = 0x09;
const XJ_AND = 0x21;
const XJ_XOR = 0x31;
const XJ_MOV = 0x89;
const XJ_ROL = 0;
const XJ_ROR = 1;
const XJ_SHL = 4;
const XJ_SHR = 5;
const XJ_PAGE = 65536;

var xj_code: u64;
var xj_pos: u64;
var xj_b2_fn: u64;
var xj_s2_fn: u64;

fn xj_b(x: u64) -> u64 {
    store8(xj_code + xj_pos, x & 255);
    xj_pos = xj_pos + 1;
    return 0;
}

fn xj_d32(x: u64) -> u64 {
    xj_b(x);
    xj_b(x >> 8);
    xj_b(x >> 16);
    return xj_b(x >> 24);
}

// REX with W, R = reg bit 3, B = rm bit 3; omitted when it would be 0x40.
fn xj_rex(w: u64, reg: u64, rm: u64) -> u64 {
    let x = 0x40 | (w << 3) | (((reg >> 3) & 1) << 2) | ((rm >> 3) & 1);
    if x != 0x40 {
        xj_b(x);
    }
    return 0;
}

// ModRM mod 11.
fn xj_modrm_rr(reg: u64, rm: u64) -> u64 {
    return xj_b(0xc0 | ((reg & 7) << 3) | (rm & 7));
}

// ModRM mod 10 [base + disp32] (+ SIB 24 for rsp/r12).
fn xj_modrm_m(reg: u64, base: u64, disp: u64) -> u64 {
    xj_b(0x80 | ((reg & 7) << 3) | (base & 7));
    if (base & 7) == 4 {
        xj_b(0x24);
    }
    return xj_d32(disp);
}

fn xj_asm_rr64(op: u64, dst: u64, src: u64) -> u64 {
    xj_rex(1, src, dst);
    xj_b(op);
    return xj_modrm_rr(src, dst);
}

fn xj_asm_rr32(op: u64, dst: u64, src: u64) -> u64 {
    xj_rex(0, src, dst);
    xj_b(op);
    return xj_modrm_rr(src, dst);
}

fn xj_asm_m64(op: u64, reg: u64, base: u64, disp: u64) -> u64 {
    xj_rex(1, reg, base);
    xj_b(op);
    return xj_modrm_m(reg, base, disp);
}

fn xj_asm_m32(op: u64, reg: u64, base: u64, disp: u64) -> u64 {
    xj_rex(0, reg, base);
    xj_b(op);
    return xj_modrm_m(reg, base, disp);
}

fn xj_shop(n: u64) -> u64 {
    if n == 1 {
        return xj_b(0xd1);
    }
    return xj_b(0xc1);
}

fn xj_shimm(n: u64) -> u64 {
    if n != 1 {
        xj_b(n);
    }
    return 0;
}

fn xj_asm_sh64(ext: u64, r: u64, n: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_shop(n);
    xj_modrm_rr(ext, r);
    return xj_shimm(n);
}

fn xj_asm_sh32(ext: u64, r: u64, n: u64) -> u64 {
    xj_rex(0, 0, r);
    xj_shop(n);
    xj_modrm_rr(ext, r);
    return xj_shimm(n);
}

fn xj_asm_sh64_m(ext: u64, base: u64, disp: u64, n: u64) -> u64 {
    xj_rex(1, 0, base);
    xj_shop(n);
    xj_modrm_m(ext, base, disp);
    return xj_shimm(n);
}

fn xj_asm_sh32_m(ext: u64, base: u64, disp: u64, n: u64) -> u64 {
    xj_rex(0, 0, base);
    xj_shop(n);
    xj_modrm_m(ext, base, disp);
    return xj_shimm(n);
}

// add r, imm with imm the low 32 bits (u32 two's complement): 83 /0 ib
// when it is a sign-extended byte, 05 id for eax, else 81 /0 id.
fn xj_addi(w: u64, r: u64, imm: u64) -> u64 {
    let v = imm & 4294967295;
    xj_rex(w, 0, r);
    if v < 128 || v >= 4294967168 {
        xj_b(0x83);
        xj_modrm_rr(0, r);
        return xj_b(v);
    }
    if r == 0 {
        xj_b(0x05);
    } else {
        xj_b(0x81);
        xj_modrm_rr(0, r);
    }
    return xj_d32(v);
}

// imm: a u64 that sign-extends from 32 bits (exit 20 otherwise).
fn xj_asm_addi64(r: u64, imm: u64) -> u64 {
    if imm >= 2147483648 && imm < 18446744071562067968 {
        exit(20);
    }
    return xj_addi(1, r, imm);
}

fn xj_asm_addi32(r: u64, imm: u64) -> u64 {
    return xj_addi(0, r, imm);
}

fn xj_asm_bswap64(r: u64) -> u64 {
    xj_rex(1, 0, r);
    xj_b(0x0f);
    return xj_b(0xc8 | (r & 7));
}

fn xj_asm_bswap32(r: u64) -> u64 {
    xj_rex(0, 0, r);
    xj_b(0x0f);
    return xj_b(0xc8 | (r & 7));
}

fn xj_asm_push(r: u64) -> u64 {
    xj_rex(0, 0, r);
    return xj_b(0x50 | (r & 7));
}

fn xj_asm_pop(r: u64) -> u64 {
    xj_rex(0, 0, r);
    return xj_b(0x58 | (r & 7));
}

// dec qword / dword [base + disp32]: FF /1.
fn xj_asm_dec64_m(base: u64, disp: u64) -> u64 {
    xj_rex(1, 0, base);
    xj_b(0xff);
    return xj_modrm_m(1, base, disp);
}

fn xj_asm_dec32_m(base: u64, disp: u64) -> u64 {
    xj_rex(0, 0, base);
    xj_b(0xff);
    return xj_modrm_m(1, base, disp);
}

// jnz rel32 (0F 85) to buffer offset target (u64 wraps, so a target
// below 0 works as a negative offset).
fn xj_asm_jnz32(target: u64) -> u64 {
    xj_b(0x0f);
    xj_b(0x85);
    return xj_d32(wsub(target, xj_pos + 4));
}

fn xj_asm_ret() -> u64 {
    return xj_b(0xc3);
}

// ---- builders

// Starts a function in a fresh page; returns the caller's buffer position
// packed so xj_end can restore it (xj_code/xj_pos are saved in globals).
var xj_saved_code: u64;
var xj_saved_pos: u64;

fn xj_begin() -> u64 {
    xj_saved_code = xj_code;
    xj_saved_pos = xj_pos;
    xj_code = mmap(XJ_PAGE);
    xj_pos = 0;
    return xj_code;
}

fn xj_end() -> u64 {
    let f = xj_code;
    mprotect(f, XJ_PAGE, 5);
    xj_code = xj_saved_code;
    xj_pos = xj_saved_pos;
    return f;
}

fn xj_hexv(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

var xj_sigma: [u8; 160] = "0123456789abcdefea489fd61c02b753b8c052fdae3671947931dcbe265a40f8905724afe1bc683d2c6a0b834d75fe19c51fed4a0763928bdb7ec13950f4862a6fe9b308c2d714a5a2847615fb9e3cd0";
// register of v[i] (hex digit; 'm' = in memory at st + 8 i)
var xj_vreg: [u8; 16] = "01235689abcdmmef";
var xj_b2saved: [u8; 6] = "35cdef";

const XJ_MEM = 99;
const XJ_RDI = 7;
const XJ_RSI = 6;

fn xj_vr(v: u64) -> u64 {
    if xj_vreg[v] == 'm' {
        return XJ_MEM;
    }
    return xj_hexv(xj_vreg[v]);
}

// v[dst] op= v[src]; at most one of them is in memory.
fn xj_b2vv(op: u64, dst: u64, src: u64) -> u64 {
    let rd = xj_vr(dst);
    let rs = xj_vr(src);
    if rd == XJ_MEM {
        return xj_asm_m64(op, rs, XJ_RDI, 8 * dst);
    }
    if rs == XJ_MEM {
        return xj_asm_m64(op + 2, rd, XJ_RDI, 8 * src);
    }
    return xj_asm_rr64(op, rd, rs);
}

fn xj_b2ror(v: u64, n: u64) -> u64 {
    let r = xj_vr(v);
    if r == XJ_MEM {
        return xj_asm_sh64_m(XJ_ROR, XJ_RDI, 8 * v, n);
    }
    return xj_asm_sh64(XJ_ROR, r, n);
}

fn xj_b2g(a: u64, b: u64, c: u64, d: u64, x: u64, y: u64) -> u64 {
    xj_b2vv(XJ_ADD, a, b);
    xj_asm_m64(XJ_ADD + 2, xj_vr(a), XJ_RDI, 128 + 8 * x);
    xj_b2vv(XJ_XOR, d, a);
    xj_b2ror(d, 32);
    xj_b2vv(XJ_ADD, c, d);
    xj_b2vv(XJ_XOR, b, c);
    xj_b2ror(b, 24);
    xj_b2vv(XJ_ADD, a, b);
    xj_asm_m64(XJ_ADD + 2, xj_vr(a), XJ_RDI, 128 + 8 * y);
    xj_b2vv(XJ_XOR, d, a);
    xj_b2ror(d, 16);
    xj_b2vv(XJ_ADD, c, d);
    xj_b2vv(XJ_XOR, b, c);
    return xj_b2ror(b, 63);
}

fn xj_blake2b_build() -> u64 {
    if xj_b2_fn != 0 {
        return xj_b2_fn;
    }
    xj_begin();
    let i = 0;
    while i < 6 fuel 6 {
        xj_asm_push(xj_hexv(xj_b2saved[i]));
        i = i + 1;
    }
    xj_asm_m64(XJ_MOV, XJ_RSI, XJ_RDI, 256);      // count = nblocks
    i = 0;
    while i < 16 fuel 16 {
        if xj_vr(i) != XJ_MEM {
            xj_asm_m64(XJ_MOV + 2, xj_vr(i), XJ_RDI, 8 * i);
        }
        i = i + 1;
    }
    let top = xj_pos;
    let r = 0;
    while r < 10 fuel 10 {
        let s = 16 * r;
        let g = 0;
        while g < 8 fuel 8 {
            let x = xj_hexv(xj_sigma[s + 2 * g]);
            let y = xj_hexv(xj_sigma[s + 2 * g + 1]);
            if g < 4 {
                xj_b2g(g, 4 + g, 8 + g, 12 + g, x, y);
            } else {
                let q = g - 4;
                xj_b2g(q, 4 + (q + 1) % 4, 8 + (q + 2) % 4, 12 + (q + 3) % 4, x, y);
            }
            g = g + 1;
        }
        r = r + 1;
    }
    xj_asm_dec64_m(XJ_RDI, 256);
    xj_asm_jnz32(top);
    i = 0;
    while i < 16 fuel 16 {
        if xj_vr(i) != XJ_MEM {
            xj_asm_m64(XJ_MOV, xj_vr(i), XJ_RDI, 8 * i);
        }
        i = i + 1;
    }
    i = 6;
    while i > 0 fuel 6 {
        i = i - 1;
        xj_asm_pop(xj_hexv(xj_b2saved[i]));
    }
    xj_asm_ret();
    xj_b2_fn = xj_end();
    return xj_b2_fn;
}

var xj_k: [u8; 512] = "428a2f9871374491b5c0fbcfe9b5dba53956c25b59f111f1923f82a4ab1c5ed5d807aa9812835b01243185be550c7dc372be5d7480deb1fe9bdc06a7c19bf174e49b69c1efbe47860fc19dc6240ca1cc2de92c6f4a7484aa5cb0a9dc76f988da983e5152a831c66db00327c8bf597fc7c6e00bf3d5a7914706ca63511429296727b70a852e1b21384d2c6dfc53380d13650a7354766a0abb81c2c92e92722c85a2bfe8a1a81a664bc24b8b70c76c51a3d192e819d6990624f40e3585106aa07019a4c1161e376c082748774c34b0bcb5391c0cb34ed8aa4a5b9cca4f682e6ff3748f82ee78a5636f84c878148cc7020890befffaa4506cebbef9a3f7c67178f2";

fn xj_kv(i: u64) -> u64 {
    let v = 0;
    let j = 0;
    while j < 8 fuel 8 {
        v = v * 16 + xj_hexv(xj_k[8 * i + j]);
        j = j + 1;
    }
    return v;
}

const XJ_EAX = 0;
const XJ_ECX = 1;
const XJ_EDX = 2;
const XJ_EBX = 3;

// dst = ror(v, r1) ^ ror(v, r2) ^ (shr or ror)(v, r3); tmp clobbered.
fn xj_s2sig(dst: u64, tmp: u64, v: u64, r1: u64, r2: u64, r3: u64, last: u64) -> u64 {
    xj_asm_rr32(XJ_MOV, dst, v);
    xj_asm_sh32(XJ_ROR, dst, r1);
    xj_asm_rr32(XJ_MOV, tmp, v);
    xj_asm_sh32(XJ_ROR, tmp, r2);
    xj_asm_rr32(XJ_XOR, dst, tmp);
    xj_asm_rr32(XJ_MOV, tmp, v);
    xj_asm_sh32(last, tmp, r3);
    return xj_asm_rr32(XJ_XOR, dst, tmp);
}

fn xj_sha256_build() -> u64 {
    if xj_s2_fn != 0 {
        return xj_s2_fn;
    }
    xj_begin();
    xj_asm_push(XJ_EBX);
    let k = 12;
    while k < 16 fuel 4 {
        xj_asm_push(k);
        k = k + 1;
    }
    let top = xj_pos;
    k = 0;
    while k < 8 fuel 8 {
        xj_asm_m32(XJ_MOV + 2, 8 + k, XJ_RDI, 4 * k);
        k = k + 1;
    }
    let i = 0;
    while i < 64 fuel 64 {
        // register of name j (0 = a .. 7 = h) in round i
        let ra = 8 + ((64 - i) % 8);
        let rb = 8 + ((65 - i) % 8);
        let rc = 8 + ((66 - i) % 8);
        let rd = 8 + ((67 - i) % 8);
        let re = 8 + ((68 - i) % 8);
        let rf = 8 + ((69 - i) % 8);
        let rg = 8 + ((70 - i) % 8);
        let rh = 8 + ((71 - i) % 8);
        if i < 16 {
            xj_asm_m32(XJ_MOV + 2, XJ_EAX, XJ_RSI, 4 * i);
            xj_asm_bswap32(XJ_EAX);
        } else {
            // eax = sigma1(W[i-2]) + W[i-7] + sigma0(W[i-15]) + W[i-16]
            xj_asm_m32(XJ_MOV + 2, XJ_EBX, XJ_RDI, 32 + 4 * (i - 2));
            xj_s2sig(XJ_EAX, XJ_EDX, XJ_EBX, 17, 19, 10, XJ_SHR);
            xj_asm_m32(XJ_ADD + 2, XJ_EAX, XJ_RDI, 32 + 4 * (i - 7));
            xj_asm_m32(XJ_ADD + 2, XJ_EAX, XJ_RDI, 32 + 4 * (i - 16));
            xj_asm_m32(XJ_MOV + 2, XJ_EBX, XJ_RDI, 32 + 4 * (i - 15));
            xj_s2sig(XJ_ECX, XJ_EDX, XJ_EBX, 7, 18, 3, XJ_SHR);
            xj_asm_rr32(XJ_ADD, XJ_EAX, XJ_ECX);
        }
        xj_asm_m32(XJ_MOV, XJ_EAX, XJ_RDI, 32 + 4 * i);
        // t1 = W + h + K + Sigma1(e) + Ch(e, f, g)
        xj_asm_rr32(XJ_ADD, XJ_EAX, rh);
        xj_asm_addi32(XJ_EAX, xj_kv(i));
        xj_s2sig(XJ_ECX, XJ_EDX, re, 6, 11, 25, XJ_ROR);
        xj_asm_rr32(XJ_ADD, XJ_EAX, XJ_ECX);
        xj_asm_rr32(XJ_MOV, XJ_ECX, rf);
        xj_asm_rr32(XJ_XOR, XJ_ECX, rg);
        xj_asm_rr32(XJ_AND, XJ_ECX, re);
        xj_asm_rr32(XJ_XOR, XJ_ECX, rg);
        xj_asm_rr32(XJ_ADD, XJ_EAX, XJ_ECX);
        // d += t1 (d's register is the next e)
        xj_asm_rr32(XJ_ADD, rd, XJ_EAX);
        // h = t1 + Sigma0(a) + Maj(a, b, c) (h's register is the next a)
        xj_s2sig(XJ_ECX, XJ_EDX, ra, 2, 13, 22, XJ_ROR);
        xj_asm_rr32(XJ_ADD, XJ_EAX, XJ_ECX);
        xj_asm_rr32(XJ_MOV, XJ_ECX, ra);
        xj_asm_rr32(XJ_OR, XJ_ECX, rb);
        xj_asm_rr32(XJ_AND, XJ_ECX, rc);
        xj_asm_rr32(XJ_MOV, XJ_EDX, ra);
        xj_asm_rr32(XJ_AND, XJ_EDX, rb);
        xj_asm_rr32(XJ_OR, XJ_ECX, XJ_EDX);
        xj_asm_rr32(XJ_ADD, XJ_EAX, XJ_ECX);
        xj_asm_rr32(XJ_MOV, rh, XJ_EAX);
        i = i + 1;
    }
    // H[k] += state (after 64 rounds the names are back on r8..r15)
    k = 0;
    while k < 8 fuel 8 {
        xj_asm_m32(XJ_ADD, 8 + k, XJ_RDI, 4 * k);
        k = k + 1;
    }
    xj_asm_addi64(XJ_RSI, 64);
    xj_asm_dec32_m(XJ_RDI, 288);
    xj_asm_jnz32(top);
    k = 16;
    while k > 12 fuel 4 {
        k = k - 1;
        xj_asm_pop(k);
    }
    xj_asm_pop(XJ_EBX);
    xj_asm_ret();
    xj_s2_fn = xj_end();
    return xj_s2_fn;
}
