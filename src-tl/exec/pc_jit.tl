// blake2f's round loop as generated x86-64 code (stage0's stack-machine
// code runs about 4x slower, too slow for EIP-152's 2^32 - 1 rounds).
// pcj_build() emits, once, a function f(st, nblocks) over st = v[0..16] ||
// m[0..16] || count (u64 words at an arena address): nblocks times the 10
// rounds of sigma 0..9, then returns. The 16 v words share the 14 registers
// other than rsp and rdi (rdi = st): before each G the generator loads any
// of its 4 words that is in memory, evicting the register word used
// furthest ahead (Belady over G's period-8 word pattern), so every G step
// is register-to-register and the spills sit off the dependency chain. The
// loop body ends by restoring the entry assignment (v12, v13 in memory).
// rbx, rbp and r12-r15 are saved. Called through call2.
// pc_b2_rounds_fast(rounds) runs whole 10-round blocks here and the rest
// with pc_b2_rounds (pc_fast.tl).

var pcj_code: u64;
var pcj_pos: u64;
var pcj_st: u64;
var pcj_sigma: [u8; 160] = "0123456789abcdefea489fd61c02b753b8c052fdae3671947931dcbe265a40f8905724afe1bc683d2c6a0b834d75fe19c51fed4a0763928bdb7ec13950f4862a6fe9b308c2d714a5a2847615fb9e3cd0";   // sigma, one hex digit each
// entry assignment: x86 register of v[i] (hex digit; 'm' = in memory at
// st + 8 i); pcj_loc / pcj_own track the assignment while generating.
var pcj_vreg: [u8; 16] = "01235689abcdmmef";
var pcj_loc: [u64; 16];    // v -> register, or PCJ_MEM
var pcj_own: [u64; 16];    // register -> v, or PCJ_MEM (rsp, rdi never)
// G's words by position in the half-round (period 8): a, b, c, d
var pcj_gw: [u8; 32] = "012301234567567489abab89cdeffcde";

const PCJ_MEM = 99;
const PCJ_CNT = 256;       // st + 256: remaining block count

fn pcj_sg(i: u64) -> u64 {
    let c = pcj_sigma[i];
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

fn pcj_r(v: u64) -> u64 {
    return pcj_loc[v];
}

fn pcj_entry_r(v: u64) -> u64 {
    let c = pcj_vreg[v];
    if c == 'm' {
        return PCJ_MEM;
    }
    return hexval(c);
}

// word j (0 a, 1 b, 2 c, 3 d) of the G at half-round position g.
fn pcj_w(g: u64, j: u64) -> u64 {
    return hexval(pcj_gw[8 * j + (g & 7)]);
}

fn pcj_uses(g: u64, v: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        if pcj_w(g, j) == v {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// Bring the 4 words of the G at position g into registers.
fn pcj_need(g: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        let w = pcj_w(g, j);
        if pcj_loc[w] == PCJ_MEM {
            // victim: the resident word not used by this G whose next use is furthest
            let best = PCJ_MEM;
            let bestd = 0;
            let u = 0;
            while u < 16 fuel 16 {
                if pcj_loc[u] != PCJ_MEM && pcj_uses(g, u) == 0 {
                    let d = 1;
                    while pcj_uses(g + d, u) == 0 && d < 8 fuel 8 {
                        d = d + 1;
                    }
                    if d > bestd {
                        bestd = d;
                        best = u;
                    }
                }
                u = u + 1;
            }
            let r = pcj_loc[best];
            pcj_mem(0x89, r, 8 * best);
            pcj_mem(0x8b, r, 8 * w);
            pcj_loc[best] = PCJ_MEM;
            pcj_loc[w] = r;
            pcj_own[r] = w;
        }
        j = j + 1;
    }
    return 0;
}

fn pcj_b(x: u64) -> u64 {
    store8(pcj_code + pcj_pos, x);
    pcj_pos = pcj_pos + 1;
    return 0;
}

fn pcj_d32(x: u64) -> u64 {
    pcj_b(x & 255);
    pcj_b((x >> 8) & 255);
    pcj_b((x >> 16) & 255);
    pcj_b((x >> 24) & 255);
    return 0;
}

// REX.W with R = reg bit 3, B = rm bit 3.
fn pcj_rex(reg: u64, rm: u64) -> u64 {
    return pcj_b(0x48 | ((reg >> 3) << 2) | (rm >> 3));
}

// op r64, [rdi + disp32] (op 0x8b mov, 0x03 add, 0x33 xor) or
// op [rdi + disp32], r64 (0x89 mov, 0x01 add, 0x31 xor).
fn pcj_mem(op: u64, reg: u64, disp: u64) -> u64 {
    pcj_rex(reg, 0);
    pcj_b(op);
    pcj_b(0x87 | ((reg & 7) << 3));
    pcj_d32(disp);
    return 0;
}

// v[dst] op= v[src] (add or xor; op is the r/m, r form 0x01 / 0x31). At
// most one of them is in memory.
fn pcj_vv(op: u64, dst: u64, src: u64) -> u64 {
    let rd = pcj_r(dst);
    let rs = pcj_r(src);
    if rd == PCJ_MEM {
        return pcj_mem(op, rs, 8 * dst);
    }
    if rs == PCJ_MEM {
        return pcj_mem(op + 2, rd, 8 * src);
    }
    pcj_rex(rs, rd);
    pcj_b(op);
    pcj_b(0xc0 | ((rs & 7) << 3) | (rd & 7));
    return 0;
}

// v[v] = ror(v[v], n).
fn pcj_ror(v: u64, n: u64) -> u64 {
    let r = pcj_r(v);
    if r == PCJ_MEM {
        pcj_b(0x48);
        pcj_b(0xc1);
        pcj_b(0x8f);
        pcj_d32(8 * v);
    } else {
        pcj_rex(0, r);
        pcj_b(0xc1);
        pcj_b(0xc8 | (r & 7));
    }
    pcj_b(n);
    return 0;
}

const PCJ_ADD = 0x01;
const PCJ_XOR = 0x31;

fn pcj_g(g: u64, x: u64, y: u64) -> u64 {
    pcj_need(g);
    let a = pcj_w(g, 0);
    let b = pcj_w(g, 1);
    let c = pcj_w(g, 2);
    let d = pcj_w(g, 3);
    pcj_vv(PCJ_ADD, a, b);
    pcj_mem(0x03, pcj_r(a), 128 + 8 * x);
    pcj_vv(PCJ_XOR, d, a);
    pcj_ror(d, 32);
    pcj_vv(PCJ_ADD, c, d);
    pcj_vv(PCJ_XOR, b, c);
    pcj_ror(b, 24);
    pcj_vv(PCJ_ADD, a, b);
    pcj_mem(0x03, pcj_r(a), 128 + 8 * y);
    pcj_vv(PCJ_XOR, d, a);
    pcj_ror(d, 16);
    pcj_vv(PCJ_ADD, c, d);
    pcj_vv(PCJ_XOR, b, c);
    pcj_ror(b, 63);
    return 0;
}

// push / pop r64 (callee-saved rbx rbp r12-r15).
fn pcj_pp(base: u64, r: u64) -> u64 {
    if r >= 8 {
        pcj_b(0x41);
    }
    return pcj_b(base + (r & 7));
}

var pcj_saved: [u8; 6] = "35cdef";

fn pcj_build() -> u64 {
    if pcj_code != 0 {
        return 0;
    }
    pcj_code = mmap(65536);
    pcj_st = arena_alloc(512);
    pcj_pos = 0;
    let i = 0;
    while i < 16 fuel 16 {
        pcj_own[i] = PCJ_MEM;
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        pcj_loc[i] = pcj_entry_r(i);
        if pcj_loc[i] != PCJ_MEM {
            pcj_own[pcj_loc[i]] = i;
        }
        i = i + 1;
    }
    i = 0;
    while i < 6 fuel 6 {
        pcj_pp(0x50, hexval(pcj_saved[i]));
        i = i + 1;
    }
    pcj_mem(0x89, 6, PCJ_CNT);    // mov [rdi + 256], rsi
    i = 0;
    while i < 16 fuel 16 {
        if pcj_r(i) != PCJ_MEM {
            pcj_mem(0x8b, pcj_r(i), 8 * i);
        }
        i = i + 1;
    }
    let top = pcj_pos;
    let r = 0;
    while r < 10 fuel 10 {
        let s = 16 * r;
        let g = 0;
        while g < 8 fuel 8 {
            pcj_g(g, pcj_sg(s + 2 * g), pcj_sg(s + 2 * g + 1));
            g = g + 1;
        }
        r = r + 1;
    }
    // back to the entry assignment: store the misplaced, then load
    i = 0;
    while i < 16 fuel 16 {
        if pcj_loc[i] != PCJ_MEM && pcj_loc[i] != pcj_entry_r(i) {
            pcj_mem(0x89, pcj_loc[i], 8 * i);
        }
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        if pcj_entry_r(i) != PCJ_MEM && pcj_loc[i] != pcj_entry_r(i) {
            pcj_mem(0x8b, pcj_entry_r(i), 8 * i);
        }
        pcj_loc[i] = pcj_entry_r(i);
        i = i + 1;
    }
    // dec qword [rdi + 256]; jnz top
    pcj_b(0x48);
    pcj_b(0xff);
    pcj_b(0x8f);
    pcj_d32(PCJ_CNT);
    pcj_b(0x0f);
    pcj_b(0x85);
    pcj_d32(wsub(top, pcj_pos + 4));
    i = 0;
    while i < 16 fuel 16 {
        if pcj_r(i) != PCJ_MEM {
            pcj_mem(0x89, pcj_r(i), 8 * i);
        }
        i = i + 1;
    }
    i = 6;
    while i > 0 fuel 6 {
        i = i - 1;
        pcj_pp(0x58, hexval(pcj_saved[i]));
    }
    pcj_b(0xc3);
    mprotect(pcj_code, 65536, 5);
    return 0;
}


fn pc_b2_rounds_fast(rounds: u64) -> u64 {
    let nb = rounds / 10;
    if pc_jit_mode == 2 {
        nb = 0;
    }
    if nb > 0 {
        let i = 0;
        while i < 16 fuel 16 {
            store64(pcj_st + 8 * i, pc_v[i]);
            store64(pcj_st + 128 + 8 * i, pc_m[i]);
            i = i + 1;
        }
        call2(pcj_code, pcj_st, nb);
        i = 0;
        while i < 16 fuel 16 {
            pc_v[i] = load64(pcj_st + 8 * i);
            i = i + 1;
        }
    }
    pc_b2_rounds(rounds - 10 * nb);
    return 0;
}


// ---- sha256 compression as generated x86-64 (32-bit ops). f(st, src):
// st = H[0..8] (u32 LE at st) || W[0..64] (st + 32) || block count (u32 at
// st + 288); src = the first 64-byte block. State a..h lives in r8d..r15d
// (names rotate at generation time), temps eax ecx edx; rbx and r12-r15 are
// saved. Each block: rounds 0..63 with the schedule computed in place, then
// H += state; src += 64; until the count reaches 0.

var pjs_code: u64;
var pjs_st: u64;
var pjs_len: u64;           // code bytes (pcjitdump)
var pjs_k: [u8; 512] = "428a2f9871374491b5c0fbcfe9b5dba53956c25b59f111f1923f82a4ab1c5ed5d807aa9812835b01243185be550c7dc372be5d7480deb1fe9bdc06a7c19bf174e49b69c1efbe47860fc19dc6240ca1cc2de92c6f4a7484aa5cb0a9dc76f988da983e5152a831c66db00327c8bf597fc7c6e00bf3d5a7914706ca63511429296727b70a852e1b21384d2c6dfc53380d13650a7354766a0abb81c2c92e92722c85a2bfe8a1a81a664bc24b8b70c76c51a3d192e819d6990624f40e3585106aa07019a4c1161e376c082748774c34b0bcb5391c0cb34ed8aa4a5b9cca4f682e6ff3748f82ee78a5636f84c878148cc7020890befffaa4506cebbef9a3f7c67178f2";

fn pjs_khex(i: u64) -> u64 {
    let v = 0;
    let j = 0;
    while j < 8 fuel 8 {
        let c = pjs_k[8 * i + j];
        let d = c - '0';
        if c >= 'a' {
            d = c - 'a' + 10;
        }
        v = v * 16 + d;
        j = j + 1;
    }
    return v;
}

fn pjs_rex(reg: u64, rm: u64) -> u64 {
    let x = 0x40 | (((reg >> 3) & 1) << 2) | ((rm >> 3) & 1);
    if x != 0x40 {
        pcj_b(x);
    }
    return 0;
}

// op r/m32 (dst), r32 (src) register form: 01 add, 09 or, 21 and, 31 xor, 89 mov.
fn pjs_rr(op: u64, dst: u64, src: u64) -> u64 {
    pjs_rex(src, dst);
    pcj_b(op);
    pcj_b(0xc0 | ((src & 7) << 3) | (dst & 7));
    return 0;
}

// Memory form with [base + disp32] (base 6 = rsi or 7 = rdi): op 8b/03/33
// load into reg, 89/01 store or add reg into memory.
fn pjs_m(op: u64, reg: u64, base: u64, disp: u64) -> u64 {
    pjs_rex(reg, base);
    pcj_b(op);
    pcj_b(0x80 | ((reg & 7) << 3) | (base & 7));
    pcj_b(disp & 255);
    pcj_b((disp >> 8) & 255);
    pcj_b(0);
    pcj_b(0);
    return 0;
}

// C1 /ext ib: ext 1 = ror, 5 = shr.
fn pjs_sh(ext: u64, r: u64, n: u64) -> u64 {
    pjs_rex(0, r);
    pcj_b(0xc1);
    pcj_b(0xc0 | (ext << 3) | (r & 7));
    pcj_b(n);
    return 0;
}

fn pjs_addi(r: u64, v: u64) -> u64 {
    pjs_rex(0, r);
    pcj_b(0x81);
    pcj_b(0xc0 | (r & 7));
    pcj_b(v & 255);
    pcj_b((v >> 8) & 255);
    pcj_b((v >> 16) & 255);
    pcj_b((v >> 24) & 255);
    return 0;
}

const PJ_EAX = 0;
const PJ_ECX = 1;
const PJ_EDX = 2;
const PJ_RSI = 6;
const PJ_RDI = 7;

// x = ror(v, r1) ^ ror(v, r2) ^ (ror|shr)(v, r3) of register v into dst
// (dst, tmp temps; v untouched).
fn pjs_sig(dst: u64, tmp: u64, v: u64, r1: u64, r2: u64, r3: u64, last_shr: u64) -> u64 {
    pjs_rr(0x89, dst, v);
    pjs_sh(1, dst, r1);
    pjs_rr(0x89, tmp, v);
    pjs_sh(1, tmp, r2);
    pjs_rr(0x31, dst, tmp);
    pjs_rr(0x89, tmp, v);
    if last_shr == 1 {
        pjs_sh(5, tmp, r3);
    } else {
        pjs_sh(1, tmp, r3);
    }
    pjs_rr(0x31, dst, tmp);
    return 0;
}

fn pjs_build() -> u64 {
    if pjs_code != 0 {
        return 0;
    }
    pjs_code = mmap(65536);
    pjs_st = arena_alloc(512);
    let saved_code = pcj_code;
    let saved_pos = pcj_pos;
    pcj_code = pjs_code;
    pcj_pos = 0;
    // push rbx, r12..r15
    pcj_b(0x53);
    pcj_b(0x41);
    pcj_b(0x54);
    pcj_b(0x41);
    pcj_b(0x55);
    pcj_b(0x41);
    pcj_b(0x56);
    pcj_b(0x41);
    pcj_b(0x57);
    let top = pcj_pos;
    let k = 0;
    while k < 8 fuel 8 {
        pjs_m(0x8b, 8 + k, PJ_RDI, 4 * k);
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
        let wi = 32 + 4 * i;
        if i < 16 {
            pjs_m(0x8b, PJ_EAX, PJ_RSI, 4 * i);
            pcj_b(0x0f);
            pcj_b(0xc8);                         // bswap eax
        } else {
            // eax = sigma1(W[i-2]) + W[i-7] + sigma0(W[i-15]) + W[i-16]
            pjs_m(0x8b, 3, PJ_RDI, 32 + 4 * (i - 2));          // ebx = W[i-2]
            pjs_sig(PJ_EAX, PJ_EDX, 3, 17, 19, 10, 1);
            pjs_m(0x03, PJ_EAX, PJ_RDI, 32 + 4 * (i - 7));
            pjs_m(0x03, PJ_EAX, PJ_RDI, 32 + 4 * (i - 16));
            pjs_m(0x8b, 3, PJ_RDI, 32 + 4 * (i - 15));         // ebx = W[i-15]
            pjs_sig(PJ_ECX, PJ_EDX, 3, 7, 18, 3, 1);
            pjs_rr(0x01, PJ_EAX, PJ_ECX);
        }
        pjs_m(0x89, PJ_EAX, PJ_RDI, wi);
        // t1 = W + h + K + Sigma1(e) + Ch(e, f, g)
        pjs_rr(0x01, PJ_EAX, rh);
        pjs_addi(PJ_EAX, pjs_khex(i));
        pjs_sig(PJ_ECX, PJ_EDX, re, 6, 11, 25, 0);
        pjs_rr(0x01, PJ_EAX, PJ_ECX);
        pjs_rr(0x89, PJ_ECX, rf);
        pjs_rr(0x31, PJ_ECX, rg);
        pjs_rr(0x21, PJ_ECX, re);
        pjs_rr(0x31, PJ_ECX, rg);
        pjs_rr(0x01, PJ_EAX, PJ_ECX);
        // d += t1 (d's register is the next e)
        pjs_rr(0x01, rd, PJ_EAX);
        // t1 + Sigma0(a) + Maj(a, b, c) into h's register (the next a)
        pjs_sig(PJ_ECX, PJ_EDX, ra, 2, 13, 22, 0);
        pjs_rr(0x01, PJ_EAX, PJ_ECX);
        pjs_rr(0x89, PJ_ECX, ra);
        pjs_rr(0x09, PJ_ECX, rb);
        pjs_rr(0x21, PJ_ECX, rc);
        pjs_rr(0x89, PJ_EDX, ra);
        pjs_rr(0x21, PJ_EDX, rb);
        pjs_rr(0x09, PJ_ECX, PJ_EDX);
        pjs_rr(0x01, PJ_EAX, PJ_ECX);
        pjs_rr(0x89, rh, PJ_EAX);
        i = i + 1;
    }
    // H[k] += state (after 64 rounds the names are back on r8..r15)
    k = 0;
    while k < 8 fuel 8 {
        pjs_m(0x01, 8 + k, PJ_RDI, 4 * k);
        k = k + 1;
    }
    // add rsi, 64; dec dword [rdi + 288]; jnz top
    pcj_b(0x48);
    pcj_b(0x83);
    pcj_b(0xc6);
    pcj_b(0x40);
    pcj_b(0xff);
    pcj_b(0x8f);
    pcj_b(288 & 255);
    pcj_b(288 >> 8);
    pcj_b(0);
    pcj_b(0);
    pcj_b(0x0f);
    pcj_b(0x85);
    let rel = wsub(top, pcj_pos + 4);
    pcj_b(rel & 255);
    pcj_b((rel >> 8) & 255);
    pcj_b((rel >> 16) & 255);
    pcj_b((rel >> 24) & 255);
    // pop r15..r12, rbx; ret
    pcj_b(0x41);
    pcj_b(0x5f);
    pcj_b(0x41);
    pcj_b(0x5e);
    pcj_b(0x41);
    pcj_b(0x5d);
    pcj_b(0x41);
    pcj_b(0x5c);
    pcj_b(0x5b);
    pcj_b(0xc3);
    pjs_len = pcj_pos;
    mprotect(pjs_code, 65536, 5);
    pcj_code = saved_code;
    pcj_pos = saved_pos;
    return 0;
}

// pc_h (u32 words) += the n 64-byte blocks at src.
fn pc_sha_blocks(src: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    if pc_jit_mode == 2 {
        let b = 0;
        while b < n fuel 1099511627776 {
            pc_sha_fast(src + 64 * b);
            b = b + 1;
        }
        return 0;
    }
    let st = 0;
    let code = 0;
    if pc_jit_mode == 0 && pjn_have() == 1 {
        st = pjn_st;
        code = pjn_code;
    } else {
        st = pjs_st;
        code = pjs_code;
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

// 0 auto (SHA extensions if present, else the scalar generated code), 1
// scalar generated code only, 2 no generated code (pc_fast.tl's tl0).
var pc_jit_mode: u64;

fn pjn_rex(reg: u64, rm: u64) -> u64 {
    let x = 0x40 | ((reg >> 3) << 2) | (rm >> 3);
    if x != 0x40 {
        pcj_b(x);
    }
    return 0;
}

// [pfx] [rex] 0f [esc] op modrm(reg, rm): xmm register forms.
fn pjn_rr(pfx: u64, esc: u64, op: u64, reg: u64, rm: u64) -> u64 {
    if pfx != 0 {
        pcj_b(pfx);
    }
    pjn_rex(reg, rm);
    pcj_b(0x0f);
    if esc != 0 {
        pcj_b(esc);
    }
    pcj_b(op);
    pcj_b(0xc0 | ((reg & 7) << 3) | (rm & 7));
    return 0;
}

// movdqu xmm, [base + disp32] (op 0x6f) or movdqu [base + disp32], xmm (0x7f).
fn pjn_mem(op: u64, x: u64, base: u64, disp: u64) -> u64 {
    pcj_b(0xf3);
    pjn_rex(x, base);
    pcj_b(0x0f);
    pcj_b(op);
    pcj_b(0x80 | ((x & 7) << 3) | (base & 7));
    pcj_d32(disp);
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
    return pcj_b(ib);
}

fn pjn_palignr(d: u64, s: u64, ib: u64) -> u64 {
    pjn_rr(0x66, 0x3a, 0x0f, d, s);
    return pcj_b(ib);
}

fn pjn_pblendw(d: u64, s: u64, ib: u64) -> u64 {
    pjn_rr(0x66, 0x3a, 0x0e, d, s);
    return pcj_b(ib);
}

// Four rounds from i (Linux's do_4rounds) with schedule registers m0..m3.
fn pjn_4(i: u64, m0: u64, m1: u64, m2: u64, m3: u64) -> u64 {
    if i < 16 {
        pjn_mem(0x6f, m0, PJ_RSI, 4 * i);
        pjn_rr(0x66, 0x38, 0x00, m0, PJN_SHUF);       // pshufb
    }
    pjn_mem(0x6f, PJN_MSG, PJ_RDI, 32 + 4 * i);       // K[i..i+4]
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
    pjn_code = mmap(65536);
    pjn_st = arena_alloc(512);
    let i = 0;
    while i < 64 fuel 64 {
        let k = pjs_khex(i);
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
    let saved_code = pcj_code;
    let saved_pos = pcj_pos;
    pcj_code = pjn_code;
    pcj_pos = 0;
    pjn_mem(0x6f, PJN_S0, PJ_RDI, 0);
    pjn_mem(0x6f, PJN_S1, PJ_RDI, 16);
    pjn_pshufd(PJN_S0, PJN_S0, 0xb1);                  // CDAB
    pjn_pshufd(PJN_S1, PJN_S1, 0x1b);                  // EFGH
    pjn_movdqa(PJN_TMP, PJN_S0);
    pjn_palignr(PJN_S0, PJN_S1, 8);                    // ABEF
    pjn_pblendw(PJN_S1, PJN_TMP, 0xf0);                // CDGH
    pjn_mem(0x6f, PJN_SHUF, PJ_RDI, 304);
    let top = pcj_pos;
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
    pcj_b(0x48);
    pcj_b(0x83);
    pcj_b(0xc6);
    pcj_b(0x40);
    pcj_b(0xff);
    pcj_b(0x8f);
    pcj_d32(288);
    pcj_b(0x0f);
    pcj_b(0x85);
    pcj_d32(wsub(top, pcj_pos + 4));
    pjn_pshufd(PJN_S0, PJN_S0, 0x1b);                  // FEBA
    pjn_pshufd(PJN_S1, PJN_S1, 0xb1);                  // DCHG
    pjn_movdqa(PJN_TMP, PJN_S0);
    pjn_pblendw(PJN_S0, PJN_S1, 0xf0);                 // DCBA
    pjn_palignr(PJN_S1, PJN_TMP, 8);                   // HGFE
    pjn_mem(0x7f, PJN_S0, PJ_RDI, 0);
    pjn_mem(0x7f, PJN_S1, PJ_RDI, 16);
    pcj_b(0xc3);
    pjn_len = pcj_pos;
    // cpuid probe: push rbx; mov eax, edi; mov ecx, esi; cpuid; shl rbx, 32;
    // mov eax, eax; or rax, rbx; pop rbx; ret
    pjc_code = pjn_code + 32768;
    pcj_code = pjc_code;
    pcj_pos = 0;
    pcj_b(0x53);
    pcj_b(0x89);
    pcj_b(0xf8);
    pcj_b(0x89);
    pcj_b(0xf1);
    pcj_b(0x0f);
    pcj_b(0xa2);
    pcj_b(0x48);
    pcj_b(0xc1);
    pcj_b(0xe3);
    pcj_b(0x20);
    pcj_b(0x89);
    pcj_b(0xc0);
    pcj_b(0x48);
    pcj_b(0x09);
    pcj_b(0xd8);
    pcj_b(0x5b);
    pcj_b(0xc3);
    pjc_len = pcj_pos;
    mprotect(pjn_code, 65536, 5);
    pcj_code = saved_code;
    pcj_pos = saved_pos;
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

