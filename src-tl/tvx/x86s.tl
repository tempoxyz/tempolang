// tvx/x86s.tl: the x86 half of tvx, the translation validator of tl0c's
// x86-64 output (drivers/tvx.tl). Two parts:
//
//   decoder   tvx86_dec(p) decodes the instruction at asm_code[p] into its
//             meaning: an operation (TVX86_O_*), an operand size, a
//             destination and a source operand (a register, the memory
//             operand, an immediate sign-extended the way x86 extends it),
//             the memory operand's base, index, scale and displacement, a
//             condition code and a branch target. It knows exactly the
//             forms tl0c's gen.tl emits (each instruction form of its
//             lowering, the prologue and epilogue, the vector and system
//             forms); any other byte sequence is not decoded (length 0,
//             tvx86_why = TVX86_W_FORM at tvx86_wp), never guessed.
//
//   executor  tvx86_run(fi) runs function fi's code symbolically on one
//             path of tvx/path.tl: registers and flags hold terms of
//             tvx/term.tl (flags lazily, as the operation that set them,
//             its operands and result, so a jcc or setcc reads the
//             canonical predicate: CF after add is CADD, after sub or cmp
//             ULT, after mul CMUL, ZF is EQ(result, 0)); the frame and the
//             pushes are a private stack map (not memory the source sees);
//             other memory, opaque calls, traps and returns go through
//             tvx/check.tl's effect API.
//
// Bytes are read from x86.tl's asm_code (the compiler runs in process).

// ---- operations ----
const TVX86_O_MOV = 1;
const TVX86_O_MOVZX = 2;      // source size tvx86_ssz (1 or 2)
const TVX86_O_ADD = 3;
const TVX86_O_OR = 4;
const TVX86_O_ADC = 5;
const TVX86_O_SBB = 6;
const TVX86_O_AND = 7;
const TVX86_O_SUB = 8;
const TVX86_O_XOR = 9;
const TVX86_O_CMP = 10;
const TVX86_O_TEST = 11;
const TVX86_O_MUL = 12;       // rdx:rax = rax * d
const TVX86_O_IMUL = 13;      // d = d * s (two operands) or d = s * imm (tvx86_n3)
const TVX86_O_DIV = 14;       // rax, rdx = rdx:rax / d, rdx:rax % d
const TVX86_O_NEG = 15;
const TVX86_O_NOT = 16;
const TVX86_O_SHL = 17;       // count: s (an immediate or cl)
const TVX86_O_SHR = 18;
const TVX86_O_SAR = 19;
const TVX86_O_ROL = 20;
const TVX86_O_ROR = 21;
const TVX86_O_BSWAP = 22;
const TVX86_O_BT = 23;        // CF = bit imm of d
const TVX86_O_SETCC = 24;     // d (a byte) = condition tvx86_cc
const TVX86_O_PUSH = 25;      // push s
const TVX86_O_POP = 26;       // pop into d
const TVX86_O_JCC = 27;       // to tvx86_tgt on tvx86_cc
const TVX86_O_JMP = 28;
const TVX86_O_CALL = 29;      // call rel32 to tvx86_tgt
const TVX86_O_RET = 30;
const TVX86_O_LEA = 31;
const TVX86_O_STC = 32;
const TVX86_O_CMC = 33;
const TVX86_O_UD2 = 34;
const TVX86_O_NOP = 35;       // nop forms, pause, prefetch
const TVX86_O_SYSCALL = 36;
const TVX86_O_CALLR = 37;     // call through a register (call2)
const TVX86_O_INC = 38;
const TVX86_O_DEC = 39;
const TVX86_O_SYS = 40;       // cpuid, xgetbv, rdtsc, lfence, mfence, sfence
const TVX86_O_VEC = 41;       // a VEX vector form (vcopy, vzero, viszero, veq)
const TVX86_O_MOVNT = 42;     // movnti: a store
const TVX86_O_N = 43;

// ---- operand kinds ----
const TVX86_K_NONE = 0;
const TVX86_K_REG = 1;
const TVX86_K_MEM = 2;
const TVX86_K_IMM = 3;

const TVX86_NONE = 255;       // no base or index register

// ---- why an instruction is not decoded ----
const TVX86_W_FORM = 1;       // a byte sequence outside tl0c's forms (at tvx86_wp)
const TVX86_W_END = 2;        // an instruction runs past the function's code

// The decoded instruction (tvx86_dec's outputs).
var tvx86_o: u64;             // TVX86_O_*
var tvx86_len: u64;
var tvx86_sz: u64;            // operand size in bytes: 1, 2, 4, 8
var tvx86_ssz: u64;           // movzx: the source's size
var tvx86_dk: u64;            // destination operand: TVX86_K_*
var tvx86_dr: u64;            // its register 0..15 (rax rcx rdx rbx rsp rbp rsi rdi r8..r15)
var tvx86_sk: u64;            // source operand
var tvx86_sr: u64;
var tvx86_imm: u64;           // the immediate (sign-extended to 64 bits where x86 does)
var tvx86_n3: u64;            // imul: 1 for the three-operand form (d = s * imm)
var tvx86_mb: u64;            // memory operand: base register or TVX86_NONE
var tvx86_mi: u64;            // index register or TVX86_NONE
var tvx86_ms: u64;            // scale 1, 2, 4, 8
var tvx86_md: u64;            // displacement, sign-extended
var tvx86_cc: u64;            // jcc / setcc condition (the low nibble of 0f 8x / 0f 9x)
var tvx86_tgt: u64;           // branch target (code offset)
var tvx86_lock: u64;          // a lock prefix
var tvx86_hi8: u64;           // a byte register operand named ah..bh (no REX)

// Decoder state.
var tvx86_lim: u64;           // the code ends here: reading at or past it is an error
var tvx86_bad: u64;
var tvx86_why: u64;           // TVX86_W_* of the last failure
var tvx86_wp: u64;            // its code offset
var tvx86_rg: u64;            // ModRM reg field with REX.R
var tvx86_ext: u64;           // ModRM reg field alone (an opcode extension)
var tvx86_rk: u64;            // ModRM r/m: TVX86_K_REG (tvx86_rr) or TVX86_K_MEM
var tvx86_rr: u64;

// Byte q of the code (0 and tvx86_bad past the limit).
@total fn tvx86_byte(q: u64) -> u64 {
    if q >= tvx86_lim || q >= ASM_CAP {
        tvx86_bad = 1;
        return 0;
    }
    return asm_code[q];
}

// The little-endian 32-bit value at q, sign-extended to 64 bits.
@total fn tvx86_s32(q: u64) -> u64 {
    if q >= ASM_CAP3 {
        tvx86_bad = 1;
        return 0;
    }
    let v = tvx86_byte(q) | (tvx86_byte(q + 1) << 8) | (tvx86_byte(q + 2) << 16) | (tvx86_byte(q + 3) << 24);
    if v >= 0x80000000 {
        v = v | 0xffffffff00000000;
    }
    return v;
}

// The 8-bit value at q, sign-extended.
@total fn tvx86_s8(q: u64) -> u64 {
    let v = tvx86_byte(q);
    if v >= 0x80 {
        v = v | 0xffffffffffffff00;
    }
    return v;
}

// The ModRM byte at q (with its SIB and displacement); rx, xx, bx the REX
// R, X and B bits. Sets tvx86_rg, tvx86_ext and the r/m operand. Returns
// the bytes it used, or 0 for a form tl0c does not emit (rip-relative).
@total fn tvx86_modrm(q: u64, rx: u64, xx: u64, bx: u64) -> u64 {
    if q >= ASM_CAP3 {
        tvx86_bad = 1;
        return 0;
    }
    let m = tvx86_byte(q);
    let md = m >> 6;
    let rm = m & 7;
    tvx86_ext = (m >> 3) & 7;
    tvx86_rg = tvx86_ext | ((rx & 1) << 3);
    if md == 3 {
        tvx86_rk = TVX86_K_REG;
        tvx86_rr = rm | ((bx & 1) << 3);
        return 1;
    }
    tvx86_rk = TVX86_K_MEM;
    tvx86_mb = TVX86_NONE;
    tvx86_mi = TVX86_NONE;
    tvx86_ms = 1;
    tvx86_md = 0;
    let n = 1;
    let d32 = 0;
    if rm == 4 {
        let s = tvx86_byte(q + 1);
        n = 2;
        let ix = (s >> 3) & 7;
        if ix != 4 || (xx & 1) != 0 {
            tvx86_mi = ix | ((xx & 1) << 3);
            tvx86_ms = 1 << ((s >> 6) & 3);
        }
        let bs = s & 7;
        if bs == 5 && md == 0 {
            d32 = 1;
        } else {
            tvx86_mb = bs | ((bx & 1) << 3);
        }
    } else if rm == 5 && md == 0 {
        return 0;
    } else {
        tvx86_mb = rm | ((bx & 1) << 3);
    }
    if md == 1 {
        tvx86_md = tvx86_s8(q + n);
        n = n + 1;
    } else if md == 2 || d32 == 1 {
        tvx86_md = tvx86_s32(q + n);
        n = n + 4;
    }
    return n;
}

// Put the ModRM r/m operand in the destination (w 0) or the source (w 1).
@total fn tvx86_rm_to(w: u64) -> u64 {
    if w == 0 {
        tvx86_dk = tvx86_rk;
        tvx86_dr = tvx86_rr;
    } else {
        tvx86_sk = tvx86_rk;
        tvx86_sr = tvx86_rr;
    }
    return 0;
}

// The decode failed at p: record why; 0 (the length of no instruction).
@total fn tvx86_unknown(p: u64) -> u64 {
    tvx86_why = TVX86_W_FORM;
    tvx86_wp = p;
    tvx86_len = 0;
    return 0;
}

// ALU operation of the classic opcode group n (00-3f >> 3, 80-83 /n).
@total fn tvx86_alu(n: u64) -> u64 {
    if n == 0 {
        return TVX86_O_ADD;
    }
    if n == 1 {
        return TVX86_O_OR;
    }
    if n == 2 {
        return TVX86_O_ADC;
    }
    if n == 3 {
        return TVX86_O_SBB;
    }
    if n == 4 {
        return TVX86_O_AND;
    }
    if n == 5 {
        return TVX86_O_SUB;
    }
    if n == 6 {
        return TVX86_O_XOR;
    }
    return TVX86_O_CMP;
}

// Shift group /n of c1, d1, d3: 0 for a form tl0c does not emit.
@total fn tvx86_shop(n: u64) -> u64 {
    if n == 0 {
        return TVX86_O_ROL;
    }
    if n == 1 {
        return TVX86_O_ROR;
    }
    if n == 4 {
        return TVX86_O_SHL;
    }
    if n == 5 {
        return TVX86_O_SHR;
    }
    if n == 7 {
        return TVX86_O_SAR;
    }
    return 0;
}

// A VEX instruction at p (c4 or c5 at p): vmovdqu load/store, vpor, vpxor
// (map 0f) and vptest (map 0f38), each with a ModRM.
@total fn tvx86_vex(p: u64) -> u64 {
    if p >= ASM_CAP - 32 {
        return tvx86_unknown(p);
    }
    let v0 = tvx86_byte(p);
    let q = p + 2;
    let map = 1;
    let rx = 0;
    let xx = 0;
    let bx = 0;
    if v0 == 0xc5 {
        rx = ((tvx86_byte(p + 1) >> 7) & 1) ^ 1;
    } else {
        let b1 = tvx86_byte(p + 1);
        rx = ((b1 >> 7) & 1) ^ 1;
        xx = ((b1 >> 6) & 1) ^ 1;
        bx = ((b1 >> 5) & 1) ^ 1;
        map = b1 & 31;
        q = p + 3;
    }
    let op = tvx86_byte(q);
    let ok = 0;
    if map == 1 && (op == 0x6f || op == 0x7f || op == 0xeb || op == 0xef) {
        ok = 1;
    }
    if map == 2 && op == 0x17 {
        ok = 1;
    }
    if ok == 0 {
        return tvx86_unknown(p);
    }
    let n = tvx86_modrm(q + 1, rx, xx, bx);
    if n == 0 {
        return tvx86_unknown(p);
    }
    tvx86_o = TVX86_O_VEC;
    if tvx86_rk == TVX86_K_MEM {
        tvx86_dk = TVX86_K_MEM;
    }
    return q + 1 + n;
}

// The two-byte (0f) opcode at q (p the instruction's start); w, rx, xx, bx
// the REX bits, sz the operand size.
@total fn tvx86_dec0f(p: u64, q: u64, w: u64, rx: u64, xx: u64, bx: u64, sz: u64) -> u64 {
    if q >= ASM_CAP - 32 || p > q {
        return tvx86_unknown(p);
    }
    let op = tvx86_byte(q);
    let r = q + 1;
    if op == 0x05 {
        tvx86_o = TVX86_O_SYSCALL;
        return r;
    }
    if op == 0x0b {
        tvx86_o = TVX86_O_UD2;
        return r;
    }
    if op == 0x31 || op == 0xa2 {
        tvx86_o = TVX86_O_SYS;
        return r;
    }
    if op == 0x01 && tvx86_byte(r) == 0xd0 {
        tvx86_o = TVX86_O_SYS;
        return r + 1;
    }
    if op == 0xae {
        let m = tvx86_byte(r);
        if m == 0xe8 || m == 0xf0 || m == 0xf8 {
            tvx86_o = TVX86_O_SYS;
            return r + 1;
        }
        return tvx86_unknown(p);
    }
    if op >= 0x80 && op <= 0x8f {
        tvx86_o = TVX86_O_JCC;
        tvx86_cc = op & 15;
        tvx86_tgt = wadd(r + 4, tvx86_s32(r));
        return r + 4;
    }
    if op >= 0xc8 && op <= 0xcf {
        tvx86_o = TVX86_O_BSWAP;
        tvx86_sz = sz;
        tvx86_dk = TVX86_K_REG;
        tvx86_dr = (op & 7) | ((bx & 1) << 3);
        return r;
    }
    // the ModRM forms
    let n = tvx86_modrm(r, rx, xx, bx);
    if n == 0 {
        return tvx86_unknown(p);
    }
    let e = r + n;
    if op == 0x18 || op == 0x1f {
        // prefetcht0 (0f 18 /1), nop r/m (0f 1f /0)
        if (op == 0x18 && tvx86_ext != 1) || (op == 0x1f && tvx86_ext != 0) {
            return tvx86_unknown(p);
        }
        tvx86_o = TVX86_O_NOP;
        return e;
    }
    if op >= 0x90 && op <= 0x9f {
        tvx86_o = TVX86_O_SETCC;
        tvx86_cc = op & 15;
        tvx86_sz = 1;
        tvx86_rm_to(0);
        return e;
    }
    if op == 0xaf {
        tvx86_o = TVX86_O_IMUL;
        tvx86_sz = sz;
        tvx86_dk = TVX86_K_REG;
        tvx86_dr = tvx86_rg;
        tvx86_rm_to(1);
        return e;
    }
    if op == 0xb6 || op == 0xb7 {
        tvx86_o = TVX86_O_MOVZX;
        tvx86_sz = sz;
        tvx86_ssz = 1;
        if op == 0xb7 {
            tvx86_ssz = 2;
        }
        tvx86_dk = TVX86_K_REG;
        tvx86_dr = tvx86_rg;
        tvx86_rm_to(1);
        return e;
    }
    if op == 0xba && tvx86_ext == 4 {
        tvx86_o = TVX86_O_BT;
        tvx86_sz = sz;
        tvx86_rm_to(0);
        tvx86_sk = TVX86_K_IMM;
        tvx86_imm = tvx86_byte(e);
        return e + 1;
    }
    if op == 0xc3 && tvx86_rk == TVX86_K_MEM {
        tvx86_o = TVX86_O_MOVNT;
        tvx86_sz = sz;
        tvx86_dk = TVX86_K_MEM;
        tvx86_sk = TVX86_K_REG;
        tvx86_sr = tvx86_rg;
        return e;
    }
    return tvx86_unknown(p);
}

// Decode the instruction at p (the code ends at tvx86_lim): its length,
// or 0 when it is not one of tl0c's forms (tvx86_why, tvx86_wp say why).
@total fn tvx86_dec(p: u64) -> u64 {
    tvx86_o = 0;
    tvx86_len = 0;
    tvx86_sz = 8;
    tvx86_ssz = 0;
    tvx86_dk = TVX86_K_NONE;
    tvx86_dr = 0;
    tvx86_sk = TVX86_K_NONE;
    tvx86_sr = 0;
    tvx86_imm = 0;
    tvx86_n3 = 0;
    tvx86_mb = TVX86_NONE;
    tvx86_mi = TVX86_NONE;
    tvx86_ms = 1;
    tvx86_md = 0;
    tvx86_cc = 0;
    tvx86_tgt = 0;
    tvx86_lock = 0;
    tvx86_hi8 = 0;
    tvx86_bad = 0;
    if p >= ASM_CAP - 32 {
        return tvx86_unknown(p);
    }
    let l = tvx86_dec1(p);
    if tvx86_bad != 0 {
        tvx86_why = TVX86_W_END;
        tvx86_wp = p;
        tvx86_len = 0;
        return 0;
    }
    if l <= p || l - p > 15 || tvx86_hi8 != 0 {
        return tvx86_unknown(p);
    }
    tvx86_len = l - p;
    return l - p;
}

// A byte register operand r named without a REX prefix: 4..7 are ah..bh.
@total fn tvx86_chk8(r: u64, rex: u64) -> u64 {
    if rex == 0 && r >= 4 && r < 8 {
        tvx86_hi8 = 1;
    }
    return 0;
}

// The instruction at p: the offset where it ends, or 0 (not decoded).
// tvx86_dec0f and tvx86_vex return the same.
@total fn tvx86_dec1(p: u64) -> u64 {
    if p >= ASM_CAP - 32 {
        return tvx86_unknown(p);
    }
    let q = p;
    let lock = 0;
    let b = tvx86_byte(q);
    // the prefixes tl0c emits: 66 (nops), f3 (pause), f0 (lock or [rsp], 0)
    if b == 0x66 {
        let k = 0;
        while (b == 0x66 || b == 0x2e) && k < 8 fuel 8 {
            q = q + 1;
            b = tvx86_byte(q);
            k = k + 1;
        }
        if b == 0x90 && k == 1 {
            tvx86_o = TVX86_O_NOP;
            return q + 1;
        }
        if b == 0x0f && tvx86_byte(q + 1) == 0x1f {
            let n = tvx86_modrm(q + 2, 0, 0, 0);
            if n == 0 || tvx86_ext != 0 {
                return tvx86_unknown(p);
            }
            tvx86_o = TVX86_O_NOP;
            return q + 2 + n;
        }
        return tvx86_unknown(p);
    }
    if b == 0xf3 {
        if tvx86_byte(q + 1) == 0x90 {
            tvx86_o = TVX86_O_NOP;
            return q + 2;
        }
        return tvx86_unknown(p);
    }
    if b == 0xf0 {
        lock = 1;
        q = q + 1;
        b = tvx86_byte(q);
    }
    if b == 0xc4 || b == 0xc5 {
        if lock != 0 {
            return tvx86_unknown(p);
        }
        return tvx86_vex(p);
    }
    let rex = 0;
    let w = 0;
    let rx = 0;
    let xx = 0;
    let bx = 0;
    if b >= 0x40 && b <= 0x4f {
        rex = 1;
        w = (b >> 3) & 1;
        rx = (b >> 2) & 1;
        xx = (b >> 1) & 1;
        bx = b & 1;
        q = q + 1;
        b = tvx86_byte(q);
    }
    tvx86_lock = lock;
    let sz = 4;
    if w == 1 {
        sz = 8;
    }
    let r = q + 1;
    if lock != 0 && !(b == 0x83 && w == 1) {
        return tvx86_unknown(p);
    }
    if b == 0x0f {
        return tvx86_dec0f(p, r, w, rx, xx, bx, sz);
    }
    // the ALU block 00-3f: op r/m,r (0, 1), op r,r/m (2, 3), al/eax,imm (4, 5)
    if b < 0x40 && (b & 7) < 6 {
        let lo = b & 7;
        tvx86_o = tvx86_alu(b >> 3);
        tvx86_sz = sz;
        if lo == 0 || lo == 2 || lo == 4 {
            tvx86_sz = 1;
        }
        if lo == 4 {
            tvx86_dk = TVX86_K_REG;
            tvx86_dr = 0;
            tvx86_sk = TVX86_K_IMM;
            tvx86_imm = tvx86_byte(r);
            return r + 1;
        }
        if lo == 5 {
            tvx86_dk = TVX86_K_REG;
            tvx86_dr = 0;
            tvx86_sk = TVX86_K_IMM;
            tvx86_imm = tvx86_s32(r);
            if sz == 4 {
                tvx86_imm = tvx86_imm & 0xffffffff;
            }
            return r + 4;
        }
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        if lo == 0 || lo == 1 {
            tvx86_rm_to(0);
            tvx86_sk = TVX86_K_REG;
            tvx86_sr = tvx86_rg;
        } else {
            tvx86_dk = TVX86_K_REG;
            tvx86_dr = tvx86_rg;
            tvx86_rm_to(1);
        }
        if tvx86_sz == 1 {
            tvx86_chk8(tvx86_rg, rex);
            if tvx86_rk == TVX86_K_REG {
                tvx86_chk8(tvx86_rr, rex);
            }
        }
        return r + n;
    }
    if b >= 0x50 && b <= 0x5f {
        let rg = (b & 7) | (bx << 3);
        if b < 0x58 {
            tvx86_o = TVX86_O_PUSH;
            tvx86_sk = TVX86_K_REG;
            tvx86_sr = rg;
        } else {
            tvx86_o = TVX86_O_POP;
            tvx86_dk = TVX86_K_REG;
            tvx86_dr = rg;
        }
        return r;
    }
    if b == 0x68 {
        tvx86_o = TVX86_O_PUSH;
        tvx86_sk = TVX86_K_IMM;
        tvx86_imm = tvx86_s32(r);
        return r + 4;
    }
    if b == 0x69 || b == 0x6b {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        tvx86_o = TVX86_O_IMUL;
        tvx86_n3 = 1;
        tvx86_sz = sz;
        tvx86_dk = TVX86_K_REG;
        tvx86_dr = tvx86_rg;
        tvx86_rm_to(1);
        if b == 0x69 {
            tvx86_imm = tvx86_s32(r + n);
            return r + n + 4;
        }
        tvx86_imm = tvx86_s8(r + n);
        return r + n + 1;
    }
    if b >= 0x80 && b <= 0x83 && b != 0x82 {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        tvx86_o = tvx86_alu(tvx86_ext);
        tvx86_sz = sz;
        tvx86_rm_to(0);
        tvx86_sk = TVX86_K_IMM;
        let e = r + n;
        if b == 0x80 {
            tvx86_sz = 1;
            if tvx86_rk == TVX86_K_REG {
                tvx86_chk8(tvx86_rr, rex);
            }
            tvx86_imm = tvx86_byte(e);
            return e + 1;
        }
        if b == 0x81 {
            tvx86_imm = tvx86_s32(e);
            if sz == 4 {
                tvx86_imm = tvx86_imm & 0xffffffff;
            }
            return e + 4;
        }
        tvx86_imm = tvx86_s8(e);
        if sz == 4 {
            tvx86_imm = tvx86_imm & 0xffffffff;
        }
        return e + 1;
    }
    if b == 0x84 || b == 0x85 || (b >= 0x88 && b <= 0x8b) || b == 0x8d {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        tvx86_sz = sz;
        if b == 0x84 || b == 0x88 || b == 0x8a {
            tvx86_sz = 1;
            tvx86_chk8(tvx86_rg, rex);
            if tvx86_rk == TVX86_K_REG {
                tvx86_chk8(tvx86_rr, rex);
            }
        }
        if b == 0x84 || b == 0x85 {
            tvx86_o = TVX86_O_TEST;
        } else if b == 0x8d {
            if tvx86_rk != TVX86_K_MEM {
                return tvx86_unknown(p);
            }
            tvx86_o = TVX86_O_LEA;
        } else {
            tvx86_o = TVX86_O_MOV;
        }
        if b == 0x84 || b == 0x85 || b == 0x88 || b == 0x89 {
            tvx86_rm_to(0);
            tvx86_sk = TVX86_K_REG;
            tvx86_sr = tvx86_rg;
        } else {
            tvx86_dk = TVX86_K_REG;
            tvx86_dr = tvx86_rg;
            tvx86_rm_to(1);
        }
        return r + n;
    }
    if b == 0x90 && rex == 0 {
        tvx86_o = TVX86_O_NOP;
        return r;
    }
    if b >= 0xb8 && b <= 0xbf {
        tvx86_o = TVX86_O_MOV;
        tvx86_dk = TVX86_K_REG;
        tvx86_dr = (b & 7) | (bx << 3);
        tvx86_sk = TVX86_K_IMM;
        if w == 1 {
            tvx86_imm = (tvx86_s32(r) & 0xffffffff) | (tvx86_s32(r + 4) << 32);
            tvx86_sz = 8;
            return r + 8;
        }
        tvx86_imm = tvx86_s32(r) & 0xffffffff;
        tvx86_sz = 4;
        return r + 4;
    }
    if b == 0xc1 || b == 0xd1 || b == 0xd3 {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        tvx86_o = tvx86_shop(tvx86_ext);
        if tvx86_o == 0 {
            return tvx86_unknown(p);
        }
        tvx86_sz = sz;
        tvx86_rm_to(0);
        let e = r + n;
        if b == 0xc1 {
            tvx86_sk = TVX86_K_IMM;
            tvx86_imm = tvx86_byte(e);
            return e + 1;
        }
        if b == 0xd1 {
            tvx86_sk = TVX86_K_IMM;
            tvx86_imm = 1;
            return e;
        }
        tvx86_sk = TVX86_K_REG;
        tvx86_sr = 1;
        return e;
    }
    if b == 0xc3 && rex == 0 {
        tvx86_o = TVX86_O_RET;
        return r;
    }
    if b == 0xc6 || b == 0xc7 {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 || tvx86_ext != 0 {
            return tvx86_unknown(p);
        }
        tvx86_o = TVX86_O_MOV;
        tvx86_rm_to(0);
        tvx86_sk = TVX86_K_IMM;
        let e = r + n;
        if b == 0xc6 {
            tvx86_sz = 1;
            if tvx86_rk == TVX86_K_REG {
                tvx86_chk8(tvx86_rr, rex);
            }
            tvx86_imm = tvx86_byte(e);
            return e + 1;
        }
        tvx86_sz = sz;
        tvx86_imm = tvx86_s32(e);
        if sz == 4 {
            tvx86_imm = tvx86_imm & 0xffffffff;
        }
        return e + 4;
    }
    if (b == 0xe8 || b == 0xe9) && rex == 0 {
        tvx86_o = TVX86_O_CALL;
        if b == 0xe9 {
            tvx86_o = TVX86_O_JMP;
        }
        tvx86_tgt = wadd(r + 4, tvx86_s32(r));
        return r + 4;
    }
    if b == 0xf6 || b == 0xf7 {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        tvx86_sz = sz;
        if b == 0xf6 {
            tvx86_sz = 1;
            if tvx86_rk == TVX86_K_REG {
                tvx86_chk8(tvx86_rr, rex);
            }
        }
        tvx86_rm_to(0);
        let e = r + n;
        let x = tvx86_ext;
        if x == 0 {
            tvx86_o = TVX86_O_TEST;
            tvx86_sk = TVX86_K_IMM;
            if b == 0xf6 {
                tvx86_imm = tvx86_byte(e);
                return e + 1;
            }
            tvx86_imm = tvx86_s32(e);
            if sz == 4 {
                tvx86_imm = tvx86_imm & 0xffffffff;
            }
            return e + 4;
        }
        if b == 0xf6 {
            return tvx86_unknown(p);
        }
        if x == 2 {
            tvx86_o = TVX86_O_NOT;
        } else if x == 3 {
            tvx86_o = TVX86_O_NEG;
        } else if x == 4 {
            tvx86_o = TVX86_O_MUL;
        } else if x == 6 {
            tvx86_o = TVX86_O_DIV;
        } else {
            return tvx86_unknown(p);
        }
        return e;
    }
    if b == 0xf9 && rex == 0 {
        tvx86_o = TVX86_O_STC;
        return r;
    }
    if b == 0xf5 && rex == 0 {
        tvx86_o = TVX86_O_CMC;
        return r;
    }
    if b == 0xfe || b == 0xff {
        let n = tvx86_modrm(r, rx, xx, bx);
        if n == 0 {
            return tvx86_unknown(p);
        }
        let x = tvx86_ext;
        tvx86_sz = sz;
        if b == 0xfe {
            tvx86_sz = 1;
            if x > 1 {
                return tvx86_unknown(p);
            }
        }
        tvx86_rm_to(0);
        if x == 0 {
            tvx86_o = TVX86_O_INC;
            return r + n;
        }
        if x == 1 {
            tvx86_o = TVX86_O_DEC;
            return r + n;
        }
        if x == 2 && tvx86_rk == TVX86_K_REG && w == 0 {
            tvx86_o = TVX86_O_CALLR;
            return r + n;
        }
        if x == 6 && w == 0 {
            tvx86_o = TVX86_O_PUSH;
            tvx86_dk = TVX86_K_NONE;
            tvx86_rm_to(1);
            return r + n;
        }
        return tvx86_unknown(p);
    }
    return tvx86_unknown(p);
}

// ---- printing ----

// The name of symbol s.
fn tvx86_put_sym(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    if a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let j = a + i;
        if j >= POOL_CAP {
            return 0;
        }
        put(sym_pool[j]);
        i = i + 1;
    }
    return 0;
}

// v in hex, at least d digits (d <= 16).
fn tvx86_put_hex(v: u64, d: u64) -> u64 {
    let n = 16;
    while n > 1 && n > d && ((v >> ((n - 1) * 4)) & 15) == 0 fuel 16 {
        n = n - 1;
    }
    while n > 0 fuel 16 {
        n = n - 1;
        let x = (v >> ((n * 4) & 63)) & 15;
        if x < 10 {
            put('0' + x);
        } else {
            put('a' + x - 10);
        }
    }
    return 0;
}

// The bytes of code p.. up to n of them (to lim), as hex pairs.
fn tvx86_put_bytes(p: u64, n: u64, lim: u64) -> u64 {
    if p >= ASM_CAP {
        return 0;
    }
    let i = 0;
    while i < n && i < 16 fuel 16 {
        let q = p + i;
        if q >= lim || q >= ASM_CAP {
            return 0;
        }
        if i > 0 {
            put(' ');
        }
        tvx86_put_hex(asm_code[q], 2);
        i = i + 1;
    }
    return 0;
}
