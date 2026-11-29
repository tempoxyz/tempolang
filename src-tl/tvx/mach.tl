// tvx/mach.tl: the x86-64 machine code tl0c emitted, run on terms: a
// decoder and the semantics of the instructions tl0c (and a superoptimiser
// candidate, tvx/super.tl) uses, over registers, flags, the stack frame
// and memory. Anything else (an instruction or form below not listed, a
// flag read the semantics does not define, an indirect jump) ends the path
// out of scope rather than guessing.
//
// Machine state: sixteen 64-bit registers; the flags, kept lazily as the
// last flag-setting operation and its operands (tvm_fk ...), from which a
// condition code is the term of its definition (CF of a + b is the carry
// (a + b) < a, of a - b the borrow a < b, ZF of a - b is a == b, ...);
// the stack, as slots at constant offsets from the entry stack pointer
// SP0 (an input), so the frame's spills, pushes and the arguments past
// the third are exact; and memory: every other address is the heap, where
// a load is the term LD(version, address) and a store is a store event
// (tvx/path.tl). The frame is not memory a tl0 program can reach (tl0
// locals have no address and a pointer argument never points into the
// callee's frame), which is one of the assumptions tvx states.
//
// The function's entry state is tl0c's calling convention: with 1 to 3
// parameters, parameter k is in register np - 1 - k (the last in rax, then
// rcx, rdx); with more, all are on the stack, parameter k at SP0 + 8 + 8 *
// (np - 1 - k); the return address at SP0; r10 the call depth, below
// 8192 (assumed: depth exhaustion, like a stack overflow, is outside the
// refinement); r11 the carry state (0 or 1 when the program uses carry
// intrinsics, tvx/path.tl tvp_cy0); every other register an unknown
// input. At its ret, the
// convention holds when the return address is the entry one, rsp is SP0 +
// 8, and rbx, rbp, r8 - r10 and r12 - r15 hold their entry values; r11
// must end as the source's carry state (its entry value when the program
// has no carry intrinsics). A
// call inside the function is followed into the callee's code.

const TVM_FLO = 1048576;
const TVM_FS = 139264;
const TVM_FLW = 65536;
const TVM_STEPS = 1000000;
const TVM_RTAG = 0x7e57000000000000;
const TVM_RMASK = 0xffff000000000000;
// input numbers: register r is input TVM_V_REG + r; the return address,
// SP0, unknown frame slots after them
const TVM_V_REG = 64;
const TVM_V_RET = 96;
const TVM_V_SP = 97;
const TVM_V_SLOT = 4096;

// flag kinds
const TVF_NONE = 0;
const TVF_ADD = 1;
const TVF_SUB = 2;
const TVF_LOGIC = 3;
const TVF_INC = 4;
const TVF_MUL = 5;
const TVF_NEG = 6;
const TVF_CF = 7;

var tvm_r: [u64; 16];
var tvm_r0: [u64; 16];
var tvm_fv: [u64; TVM_FS];
var tvm_fl: [u64; TVM_FLW];
var tvm_nfl: u64;
var tvm_pc: u64;
var tvm_trap: u64;
var tvm_depth: u64;
var tvm_sp0: u64;
var tvm_np: u64;
var tvm_fk: u64;
var tvm_fa: u64;
var tvm_fb: u64;
var tvm_fres: u64;
var tvm_fw: u64;
var tvm_fcf: u64;
// decode state of the current instruction
var tvm_rex: u64;
var tvm_mreg: u64;
var tvm_misreg: u64;
var tvm_mrm: u64;
var tvm_maddr: u64;
// a run ended: 1 returned, 2 trapped, 3 faulted, 4 out of scope, 5 exit
var tvm_end: u64;
// the code a candidate runs from (tvx/super.tl): positions at or past
// TVM_SCR0 read tvm_scr
const TVM_SCR0 = 0x40000000;
var tvm_scr: [u8; 256];
var tvm_nscr: u64;

@total fn tvm_byte(p: u64) -> u64 {
    if p < ASM_CAP {
        return asm_code[p];
    }
    if p >= TVM_SCR0 {
        let q = p - TVM_SCR0;
        if q < tvm_nscr && q < 256 {
            return tvm_scr[q];
        }
    }
    return 0x0b;
}
@total fn tvm_u32(p: u64) -> u64 {
    return tvm_byte(p) | (tvm_byte(wadd(p, 1)) << 8) | (tvm_byte(wadd(p, 2)) << 16) | (tvm_byte(wadd(p, 3)) << 24);
}
// The 32-bit value v sign-extended to 64 bits.
@total fn tvm_sx32(v: u64) -> u64 {
    let x = v & 0xffffffff;
    if x >= 0x80000000 {
        return x | 0xffffffff00000000;
    }
    return x;
}
@total fn tvm_sx8(v: u64) -> u64 {
    let x = v & 255;
    if x >= 128 {
        return x | 0xffffffffffffff00;
    }
    return x;
}

@total fn tvm_oos(why: u64) -> u64 {
    tvp_oos(200 + why, tvm_pc);
    if tvm_end == 0 {
        tvm_end = 4;
    }
    return 0;
}

@total fn tvm_reg(r: u64) -> u64 {
    if r >= 16 {
        return 0;
    }
    return tvm_r[r];
}
@total fn tvm_setreg(r: u64, v: u64) -> u64 {
    if r >= 16 {
        return 0;
    }
    tvm_r[r] = v;
    return 0;
}

@total fn tvm_mask(w: u64) -> u64 {
    if w == 8 {
        return 255;
    }
    if w == 32 {
        return TVT_M32;
    }
    return TVT_ALL;
}

// Register r read at width w (64, 32 or 8; 8 without REX: al..bl only).
@total fn tvm_rd(r: u64, w: u64) -> u64 {
    if w == 8 && tvm_rex == 0 && r >= 4 && r < 8 {
        tvm_oos(1);
        return tvt_k(0);
    }
    if w == 64 {
        return tvm_reg(r);
    }
    return tvt_and(tvm_reg(r), tvt_k(tvm_mask(w)));
}
// A write of v to register r at width w: 32 zero-extends, 8 keeps the rest.
@total fn tvm_wr(r: u64, w: u64, v: u64) -> u64 {
    if w == 8 {
        if tvm_rex == 0 && r >= 4 && r < 8 {
            tvm_oos(1);
            return 0;
        }
        tvm_setreg(r, tvt_or(tvt_and(tvm_reg(r), tvt_k(0xffffffffffffff00)), tvt_and(v, tvt_k(255))));
        return 0;
    }
    if w == 32 {
        tvm_setreg(r, tvt_and(v, tvt_k(TVT_M32)));
        return 0;
    }
    tvm_setreg(r, v);
    return 0;
}

// ---- the frame ----

var tvm_foff: u64;
// Whether address term a is SP0 + c (tvm_foff = c + TVM_FLO, in range).
@total fn tvm_isframe(a: u64) -> u64 {
    let c = 0;
    if a == tvm_sp0 {
        c = 0;
    } else if tvt_op(a) == TO_ADD && tvt_a(a) == tvm_sp0 && tvt_isk(tvt_b(a)) {
        c = tvt_v(tvt_b(a));
    } else {
        return 0;
    }
    let o = wadd(c, TVM_FLO);
    if o >= TVM_FS * 8 {
        tvm_oos(2);
        return 0;
    }
    tvm_foff = o;
    return 1;
}

@total fn tvm_slot(i: u64) -> u64 {
    if i >= TVM_FS {
        return tvt_k(0);
    }
    let v = tvm_fv[i];
    if v == 0 {
        // never written on this path: an input of its own
        v = tvt_var(TVM_V_SLOT + i);
        tvm_slot_set(i, v);
    }
    return v;
}
@total fn tvm_slot_set(i: u64, v: u64) -> u64 {
    if i >= TVM_FS {
        return 0;
    }
    if tvm_fv[i] == 0 {
        let n = tvm_nfl;
        if n >= TVM_FLW {
            tvm_oos(3);
            return 0;
        }
        tvm_fl[n] = i;
        tvm_nfl = n + 1;
    }
    tvm_fv[i] = v;
    return 0;
}

@total fn tvm_frame_clear() -> u64 {
    let k = 0;
    let n = tvm_nfl;
    while k < n && k < TVM_FLW fuel TVM_FLW {
        let i = tvm_fl[k];
        if i < TVM_FS {
            tvm_fv[i] = 0;
        }
        k = k + 1;
    }
    tvm_nfl = 0;
    return 0;
}

// Memory read of width w at address term a.
@total fn tvm_mrd(a: u64, w: u64) -> u64 {
    if tvm_isframe(a) {
        let o = tvm_foff;
        let s = tvm_slot(o >> 3);
        let b = o & 7;
        if w == 64 && b == 0 {
            return s;
        }
        if w == 32 && (b == 0 || b == 4) {
            return tvt_and(tvt_shr(s, tvt_k(8 * b)), tvt_k(TVT_M32));
        }
        if w == 8 {
            return tvt_and(tvt_shr(s, tvt_k(8 * b)), tvt_k(255));
        }
        tvm_oos(4);
        return tvt_k(0);
    }
    if tvm_end != 0 {
        return tvt_k(0);
    }
    let nl = tvm_nld;
    if nl < TVM_LDS {
        tvm_lda[nl] = a;
        tvm_nld = nl + 1;
    }
    if w == 64 {
        return tvp_ld(8, tvp_ver(), a);
    }
    if w == 8 {
        return tvp_ld(1, tvp_ver(), a);
    }
    tvm_oos(5);
    return tvt_k(0);
}

// Memory write of v at width w to address term a.
@total fn tvm_mwr(a: u64, w: u64, v: u64) -> u64 {
    if tvm_isframe(a) {
        let o = tvm_foff;
        let i = o >> 3;
        let b = o & 7;
        if w == 64 && b == 0 {
            tvm_slot_set(i, v);
            return 0;
        }
        if w == 8 {
            let s = tvm_slot(i);
            let m = 255 << (8 * b);
            tvm_slot_set(i, tvt_or(tvt_and(s, tvt_k(m ^ TVT_ALL)), tvt_shl(tvt_and(v, tvt_k(255)), tvt_k(8 * b))));
            return 0;
        }
        tvm_oos(4);
        return 0;
    }
    if tvm_end != 0 {
        return 0;
    }
    if w == 64 {
        tvp_store(a, v, 8);
        return 0;
    }
    if w == 8 {
        tvp_store(a, tvt_and(v, tvt_k(255)), 1);
        return 0;
    }
    tvm_oos(5);
    return 0;
}

@total fn tvm_push(v: u64) -> u64 {
    let sp = tvt_add(tvm_reg(4), tvt_k(wsub(0, 8)));
    tvm_setreg(4, sp);
    if !tvm_isframe(sp) {
        tvm_oos(6);
        return 0;
    }
    tvm_mwr(sp, 64, v);
    return 0;
}
@total fn tvm_pop() -> u64 {
    let sp = tvm_reg(4);
    if !tvm_isframe(sp) {
        tvm_oos(6);
        return tvt_k(0);
    }
    let v = tvm_mrd(sp, 64);
    tvm_setreg(4, tvt_add(sp, tvt_k(8)));
    return v;
}

// ---- ModRM ----

// Decode the ModRM (and SIB, displacement) at p: the reg field
// (tvm_mreg), and a register operand (tvm_misreg, tvm_mrm) or a memory
// operand's address term (tvm_maddr). The position after it.
@total fn tvm_modrm(p: u64) -> u64 {
    let m = tvm_byte(p);
    let q = wadd(p, 1);
    let md = m >> 6;
    let rx = (tvm_rex >> 2) & 1;
    let xx = (tvm_rex >> 1) & 1;
    let bx = tvm_rex & 1;
    tvm_mreg = ((m >> 3) & 7) | (rx << 3);
    let rm = m & 7;
    if md == 3 {
        tvm_misreg = 1;
        tvm_mrm = rm | (bx << 3);
        return q;
    }
    tvm_misreg = 0;
    let base = tvt_k(0);
    let idx = tvt_k(0);
    let nobase = 0;
    if rm == 4 {
        let sib = tvm_byte(q);
        q = wadd(q, 1);
        let sc = sib >> 6;
        let ix = ((sib >> 3) & 7) | (xx << 3);
        let bs = (sib & 7) | (bx << 3);
        if ix != 4 {
            idx = tvt_shl(tvm_reg(ix), tvt_k(sc));
        }
        if (sib & 7) == 5 && md == 0 {
            nobase = 1;
        } else {
            base = tvm_reg(bs);
        }
    } else if rm == 5 && md == 0 {
        // rip-relative
        tvm_oos(7);
        tvm_maddr = tvt_k(0);
        return wadd(q, 4);
    } else {
        base = tvm_reg(rm | (bx << 3));
    }
    let disp = 0;
    if md == 1 {
        disp = tvm_sx8(tvm_byte(q));
        q = wadd(q, 1);
    } else if md == 2 || nobase {
        disp = tvm_sx32(tvm_u32(q));
        q = wadd(q, 4);
    }
    tvm_maddr = tvt_add(tvt_add(base, idx), tvt_k(disp));
    return q;
}

@total fn tvm_rmrd(w: u64) -> u64 {
    if tvm_misreg {
        return tvm_rd(tvm_mrm, w);
    }
    return tvm_mrd(tvm_maddr, w);
}
@total fn tvm_rmwr(w: u64, v: u64) -> u64 {
    if tvm_misreg {
        return tvm_wr(tvm_mrm, w, v);
    }
    return tvm_mwr(tvm_maddr, w, v);
}

// ---- flags ----

@total fn tvm_setf(k: u64, a: u64, b: u64, res: u64, w: u64) -> u64 {
    tvm_fwrite = 1;
    tvm_fk = k;
    tvm_fa = a;
    tvm_fb = b;
    tvm_fres = res;
    tvm_fw = w;
    return 0;
}

// The sign bit of value x at width w.
@total fn tvm_sign(x: u64, w: u64) -> u64 {
    if w == 8 {
        return tvt_and(tvt_shr(x, tvt_k(7)), tvt_k(1));
    }
    if w == 32 {
        return tvt_and(tvt_shr(x, tvt_k(31)), tvt_k(1));
    }
    return tvt_shr(x, tvt_k(63));
}

// What the instructions run since tvx/super.tl last cleared them read of
// the flags (tvm_fread, tvm_ccmask: a bit per condition code) and whether
// they wrote them (tvm_fwrite), and the heap loads they made.
var tvm_fread: u64;
var tvm_ccmask: u64;
var tvm_fwrite: u64;
const TVM_LDS = 64;
var tvm_lda: [u64; TVM_LDS];
@capacity(TVM_LDS, drop) var tvm_nld: u64;

// The carry flag as a term, or 0 when the semantics does not define it.
@total fn tvm_cf() -> u64 {
    tvm_fread = 1;
    tvm_ccmask = tvm_ccmask | 4;
    let k = tvm_fk;
    let m = tvt_k(tvm_mask(tvm_fw));
    if k == TVF_SUB {
        return tvt_ult(tvt_and(tvm_fa, m), tvt_and(tvm_fb, m));
    }
    if k == TVF_ADD {
        return tvt_ult(tvt_and(tvm_fres, m), tvt_and(tvm_fa, m));
    }
    if k == TVF_LOGIC {
        return tvt_k(0);
    }
    if k == TVF_MUL {
        return tvt_ne(tvm_fres, tvt_k(0));
    }
    if k == TVF_NEG {
        return tvt_ne(tvt_and(tvm_fa, m), tvt_k(0));
    }
    if k == TVF_CF || k == TVF_INC {
        return tvm_fcf;
    }
    return 0;
}

// The zero flag, or 0.
@total fn tvm_zf() -> u64 {
    let k = tvm_fk;
    let m = tvt_k(tvm_mask(tvm_fw));
    if k == TVF_SUB {
        return tvt_eq(tvt_and(tvm_fa, m), tvt_and(tvm_fb, m));
    }
    if k == TVF_ADD || k == TVF_LOGIC || k == TVF_INC || k == TVF_NEG {
        return tvt_eq(tvt_and(tvm_fres, m), tvt_k(0));
    }
    return 0;
}

// The sign flag, or 0.
@total fn tvm_sf() -> u64 {
    let k = tvm_fk;
    if k == TVF_SUB || k == TVF_ADD || k == TVF_LOGIC || k == TVF_INC || k == TVF_NEG {
        return tvm_sign(tvm_fres, tvm_fw);
    }
    return 0;
}

// Condition code cc (0 o, 1 no, 2 b, 3 ae, 4 e, 5 ne, 6 be, 7 a, 8 s,
// 9 ns, 10 p, 11 np, 12 l, 13 ge, 14 le, 15 g) as a boolean term, or 0.
@total fn tvm_cond(cc: u64) -> u64 {
    tvm_fread = 1;
    tvm_ccmask = tvm_ccmask | (1 << (cc & 15));
    let base = cc & 14;
    let c = 0;
    if base == 2 {
        c = tvm_cf();
    } else if base == 4 {
        c = tvm_zf();
    } else if base == 6 {
        if tvm_fk == TVF_SUB {
            let m = tvt_k(tvm_mask(tvm_fw));
            c = tvt_ule(tvt_and(tvm_fa, m), tvt_and(tvm_fb, m));
        } else {
            let cf = tvm_cf();
            let zf = tvm_zf();
            if cf != 0 && zf != 0 {
                c = tvt_bor(cf, zf);
            }
        }
    } else if base == 8 {
        c = tvm_sf();
    } else if base == 0 {
        if tvm_fk == TVF_MUL {
            c = tvt_ne(tvm_fres, tvt_k(0));
        } else if tvm_fk == TVF_LOGIC {
            c = tvt_k(0);
        }
    } else if base == 12 || base == 14 {
        // signed: l is sf != of; le is zf or sf != of
        let lt = 0;
        if tvm_fk == TVF_SUB && tvm_fw == 64 {
            lt = tvt_slt(tvm_fa, tvm_fb);
        } else if tvm_fk == TVF_LOGIC {
            lt = tvm_sf();
        }
        if lt != 0 {
            if base == 12 {
                c = lt;
            } else {
                let zf = tvm_zf();
                if zf != 0 {
                    c = tvt_bor(lt, zf);
                }
            }
        }
    }
    if c == 0 {
        tvm_oos(8);
        return 0;
    }
    if (cc & 1) == 1 {
        return tvt_bnot(c);
    }
    return c;
}

// ---- ALU ----

// op (0 add, 1 or, 2 adc, 3 sbb, 4 and, 5 sub, 6 xor, 7 cmp) of a and b
// at width w: the result (written unless cmp), flags set.
@total fn tvm_alu(op: u64, a: u64, b: u64, w: u64) -> u64 {
    if op == 0 {
        let r = tvt_add(a, b);
        tvm_setf(TVF_ADD, a, b, r, w);
        return r;
    }
    if op == 5 || op == 7 {
        let r = tvt_sub(a, b);
        tvm_setf(TVF_SUB, a, b, r, w);
        return r;
    }
    if op == 4 || op == 1 || op == 6 {
        let r = tvt_and(a, b);
        if op == 1 {
            r = tvt_or(a, b);
        } else if op == 6 {
            r = tvt_xor(a, b);
        }
        tvm_setf(TVF_LOGIC, a, b, r, w);
        return r;
    }
    // adc, sbb: 64-bit only; the carry out is explicit
    let cf = tvm_cf();
    if cf == 0 || w != 64 {
        tvm_oos(9);
        return tvt_k(0);
    }
    if op == 2 {
        let s = tvt_add(a, b);
        let r = tvt_add(s, cf);
        tvm_setf(TVF_CF, a, b, r, w);
        tvm_fcf = tvt_bor(tvt_ult(s, a), tvt_ult(r, s));
        return r;
    }
    let d = tvt_sub(a, b);
    let r = tvt_sub(d, cf);
    tvm_setf(TVF_CF, a, b, r, w);
    tvm_fcf = tvt_bor(tvt_ult(a, b), tvt_ult(d, cf));
    return r;
}

// ---- one instruction ----

// Run the instruction at tvm_pc; tvm_end is set when the path ended.
@total fn tvm_step() -> u64 {
    let p = tvm_pc;
    let b = tvm_byte(p);
    tvm_rex = 0;
    if b == 0x66 || b == 0x67 || b == 0xf0 || b == 0xf2 || b == 0xf3 || b == 0x2e || b == 0x3e || b == 0x26 || b == 0x36 || b == 0x64 || b == 0x65 {
        tvm_oos(10);
        return 0;
    }
    if (b & 0xf0) == 0x40 {
        tvm_rex = b;
        p = wadd(p, 1);
        b = tvm_byte(p);
    }
    p = wadd(p, 1);
    let wq = (tvm_rex >> 3) & 1;
    let w = 32;
    if wq {
        w = 64;
    }
    let bx = tvm_rex & 1;
    if b == 0x0f {
        return tvm_step0f(p, w);
    }
    // ALU r/m, r and r, r/m and the accumulator forms
    if b < 0x40 && (b & 7) < 6 {
        let op = (b >> 3) & 7;
        let f = b & 7;
        if f == 4 || f == 5 {
            let ww = w;
            let imm = 0;
            if f == 4 {
                ww = 8;
                imm = tvm_sx8(tvm_byte(p));
                p = wadd(p, 1);
            } else {
                imm = tvm_sx32(tvm_u32(p));
                p = wadd(p, 4);
            }
            let r = tvm_alu(op, tvm_rd(0, ww), tvt_k(imm & tvm_mask(ww)), ww);
            if op != 7 {
                tvm_wr(0, ww, r);
            }
            tvm_pc = p;
            return 0;
        }
        p = tvm_modrm(p);
        let ww = w;
        if f == 0 || f == 2 {
            ww = 8;
        }
        if f < 2 {
            let r = tvm_alu(op, tvm_rmrd(ww), tvm_rd(tvm_mreg, ww), ww);
            if op != 7 {
                tvm_rmwr(ww, r);
            }
        } else {
            let r = tvm_alu(op, tvm_rd(tvm_mreg, ww), tvm_rmrd(ww), ww);
            if op != 7 {
                tvm_wr(tvm_mreg, ww, r);
            }
        }
        tvm_pc = p;
        return 0;
    }
    if b == 0x80 || b == 0x81 || b == 0x83 {
        p = tvm_modrm(p);
        let ww = w;
        let imm = 0;
        if b == 0x80 {
            ww = 8;
            imm = tvm_byte(p);
            p = wadd(p, 1);
        } else if b == 0x83 {
            imm = tvm_sx8(tvm_byte(p));
            p = wadd(p, 1);
        } else {
            imm = tvm_sx32(tvm_u32(p));
            p = wadd(p, 4);
        }
        let op = tvm_mreg & 7;
        let r = tvm_alu(op, tvm_rmrd(ww), tvt_k(imm & tvm_mask(ww)), ww);
        if op != 7 {
            tvm_rmwr(ww, r);
        }
        tvm_pc = p;
        return 0;
    }
    if b == 0x84 || b == 0x85 {
        p = tvm_modrm(p);
        let ww = w;
        if b == 0x84 {
            ww = 8;
        }
        tvm_alu(4, tvm_rmrd(ww), tvm_rd(tvm_mreg, ww), ww);
        tvm_pc = p;
        return 0;
    }
    if b == 0xa8 || b == 0xa9 {
        let ww = w;
        let imm = 0;
        if b == 0xa8 {
            ww = 8;
            imm = tvm_byte(p);
            p = wadd(p, 1);
        } else {
            imm = tvm_sx32(tvm_u32(p));
            p = wadd(p, 4);
        }
        tvm_alu(4, tvm_rd(0, ww), tvt_k(imm & tvm_mask(ww)), ww);
        tvm_pc = p;
        return 0;
    }
    if b == 0x88 || b == 0x89 {
        p = tvm_modrm(p);
        let ww = w;
        if b == 0x88 {
            ww = 8;
        }
        tvm_rmwr(ww, tvm_rd(tvm_mreg, ww));
        tvm_pc = p;
        return 0;
    }
    if b == 0x8a || b == 0x8b {
        p = tvm_modrm(p);
        let ww = w;
        if b == 0x8a {
            ww = 8;
        }
        tvm_wr(tvm_mreg, ww, tvm_rmrd(ww));
        tvm_pc = p;
        return 0;
    }
    if b == 0x8d {
        p = tvm_modrm(p);
        if tvm_misreg {
            tvm_oos(11);
            return 0;
        }
        tvm_wr(tvm_mreg, w, tvm_maddr);
        tvm_pc = p;
        return 0;
    }
    if b == 0xc6 || b == 0xc7 {
        p = tvm_modrm(p);
        if (tvm_mreg & 7) != 0 {
            tvm_oos(12);
            return 0;
        }
        if b == 0xc6 {
            let imm = tvm_byte(p);
            p = wadd(p, 1);
            tvm_rmwr(8, tvt_k(imm));
        } else {
            let imm = tvm_sx32(tvm_u32(p));
            p = wadd(p, 4);
            tvm_rmwr(w, tvt_k(imm & tvm_mask(w)));
        }
        tvm_pc = p;
        return 0;
    }
    if b >= 0xb8 && b <= 0xbf {
        let r = (b & 7) | (bx << 3);
        if wq {
            let lo = tvm_u32(p);
            let hi = tvm_u32(wadd(p, 4));
            tvm_wr(r, 64, tvt_k(lo | (hi << 32)));
            p = wadd(p, 8);
        } else {
            tvm_wr(r, 32, tvt_k(tvm_u32(p)));
            p = wadd(p, 4);
        }
        tvm_pc = p;
        return 0;
    }
    if b >= 0x50 && b <= 0x57 {
        tvm_push(tvm_reg((b & 7) | (bx << 3)));
        tvm_pc = p;
        return 0;
    }
    if b >= 0x58 && b <= 0x5f {
        let v = tvm_pop();
        tvm_setreg((b & 7) | (bx << 3), v);
        tvm_pc = p;
        return 0;
    }
    if b == 0x68 {
        tvm_push(tvt_k(tvm_sx32(tvm_u32(p))));
        tvm_pc = wadd(p, 4);
        return 0;
    }
    if b == 0x6a {
        tvm_push(tvt_k(tvm_sx8(tvm_byte(p))));
        tvm_pc = wadd(p, 1);
        return 0;
    }
    if b == 0x69 || b == 0x6b {
        p = tvm_modrm(p);
        let imm = 0;
        if b == 0x6b {
            imm = tvm_sx8(tvm_byte(p));
            p = wadd(p, 1);
        } else {
            imm = tvm_sx32(tvm_u32(p));
            p = wadd(p, 4);
        }
        if w != 64 {
            tvm_oos(13);
            return 0;
        }
        tvm_wr(tvm_mreg, 64, tvt_mul(tvm_rmrd(64), tvt_k(imm)));
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
        tvm_pc = p;
        return 0;
    }
    if b == 0xf7 {
        return tvm_stepf7(p, w);
    }
    if b == 0xff {
        p = tvm_modrm(p);
        let op = tvm_mreg & 7;
        if op == 0 || op == 1 {
            // inc and dec keep CF: carried over, not read
            let fr = tvm_fread;
            let cm = tvm_ccmask;
            let cf = tvm_cf();
            tvm_fread = fr;
            tvm_ccmask = cm;
            let x = tvm_rmrd(w);
            let r = tvt_add(x, tvt_k(1));
            if op == 1 {
                r = tvt_sub(x, tvt_k(1));
            }
            tvm_rmwr(w, r);
            tvm_setf(TVF_INC, x, 0, r, w);
            tvm_fcf = cf;
            tvm_pc = p;
            return 0;
        }
        if op == 6 {
            tvm_push(tvm_rmrd(64));
            tvm_pc = p;
            return 0;
        }
        tvm_oos(14);
        return 0;
    }
    if b == 0xc1 || b == 0xd1 || b == 0xd3 {
        p = tvm_modrm(p);
        let n = tvt_k(1);
        if b == 0xc1 {
            n = tvt_k(tvm_byte(p) & 63);
            p = wadd(p, 1);
        } else if b == 0xd3 {
            n = tvm_rd(1, 64);
        }
        let op = tvm_mreg & 7;
        if w != 64 {
            // shr / shl of a 32-bit register: the carry is the last bit out
            if (op == 5 || op == 4) && tvt_isk(n) && tvt_v(n) >= 1 && tvt_v(n) <= 31 {
                let k = tvt_v(n);
                let x32 = tvm_rmrd(32);
                let r32 = tvt_shr(x32, n);
                let cf = tvt_and(tvt_shr(x32, tvt_k(wsub(k, 1))), tvt_k(1));
                if op == 4 {
                    r32 = tvt_shl(x32, n);
                    cf = tvt_and(tvt_shr(x32, tvt_k(wsub(32, k))), tvt_k(1));
                }
                tvm_rmwr(32, r32);
                tvm_setf(TVF_CF, 0, 0, 0, 32);
                tvm_fcf = cf;
                tvm_pc = p;
                return 0;
            }
            tvm_oos(15);
            return 0;
        }
        let x = tvm_rmrd(64);
        let r = 0;
        if op == 0 {
            r = tvt_rotl(x, n);
        } else if op == 1 {
            r = tvt_rotr(x, n);
        } else if op == 4 || op == 6 {
            r = tvt_shl(x, n);
        } else if op == 5 {
            r = tvt_shr(x, n);
        } else if op == 7 {
            r = tvt_sar(x, n);
        } else {
            tvm_oos(15);
            return 0;
        }
        tvm_rmwr(64, r);
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
        if (op == 5 || op == 4) && tvt_isk(n) && tvt_v(n) >= 1 && tvt_v(n) <= 63 {
            let k = tvt_v(n);
            let cf = tvt_and(tvt_shr(x, tvt_k(wsub(k, 1))), tvt_k(1));
            if op == 4 {
                cf = tvt_and(tvt_shr(x, tvt_k(wsub(64, k))), tvt_k(1));
            }
            tvm_setf(TVF_CF, 0, 0, 0, 64);
            tvm_fcf = cf;
        }
        tvm_pc = p;
        return 0;
    }
    if b == 0xe8 {
        let t = wadd(wadd(p, 4), tvm_sx32(tvm_u32(p)));
        if tvm_depth >= 32 {
            tvm_oos(16);
            return 0;
        }
        tvm_depth = tvm_depth + 1;
        tvm_push(tvt_k(TVM_RTAG | wadd(p, 4)));
        tvm_pc = t;
        return 0;
    }
    if b == 0xe9 {
        tvm_pc = wadd(wadd(p, 4), tvm_sx32(tvm_u32(p)));
        return 0;
    }
    if b == 0xeb {
        tvm_pc = wadd(wadd(p, 1), tvm_sx8(tvm_byte(p)));
        return 0;
    }
    if b >= 0x70 && b <= 0x7f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        let nx = wadd(p, 1);
        if tvp_fork(c) {
            tvm_pc = wadd(nx, tvm_sx8(tvm_byte(p)));
        } else {
            tvm_pc = nx;
        }
        return 0;
    }
    if b == 0xc3 {
        let v = tvm_pop();
        if tvt_isk(v) && (tvt_v(v) & TVM_RMASK) == TVM_RTAG && tvm_depth > 0 {
            tvm_depth = tvm_depth - 1;
            tvm_pc = tvt_v(v) & 0xffffffffffff;
            return 0;
        }
        if tvm_depth == 0 && v == tvt_var(TVM_V_RET) {
            tvm_end = 1;
            return 0;
        }
        tvm_oos(17);
        return 0;
    }
    if b == 0x90 {
        tvm_pc = p;
        return 0;
    }
    if b == 0xf5 {
        // cmc
        let cf = tvm_cf();
        if cf == 0 {
            tvm_oos(9);
            return 0;
        }
        tvm_setf(TVF_CF, 0, 0, 0, 64);
        tvm_fcf = tvt_bnot(cf);
        tvm_pc = p;
        return 0;
    }
    if b == 0xf8 || b == 0xf9 {
        tvm_setf(TVF_CF, 0, 0, 0, 64);
        tvm_fcf = tvt_k(b & 1);
        tvm_pc = p;
        return 0;
    }
    tvm_oos(18);
    return 0;
}

// The 0x0f opcodes (p after the 0x0f).
@total fn tvm_step0f(p0: u64, w: u64) -> u64 {
    let b = tvm_byte(p0);
    let p = wadd(p0, 1);
    if b >= 0x80 && b <= 0x8f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        let nx = wadd(p, 4);
        if tvp_fork(c) {
            tvm_pc = wadd(nx, tvm_sx32(tvm_u32(p)));
        } else {
            tvm_pc = nx;
        }
        return 0;
    }
    if b >= 0x90 && b <= 0x9f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        p = tvm_modrm(p);
        tvm_rmwr(8, c);
        tvm_pc = p;
        return 0;
    }
    if b >= 0x40 && b <= 0x4f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        p = tvm_modrm(p);
        let x = tvm_rmrd(w);
        let y = tvm_rd(tvm_mreg, w);
        tvm_wr(tvm_mreg, w, tvt_ite(c, x, y));
        tvm_pc = p;
        return 0;
    }
    if b == 0xb6 {
        p = tvm_modrm(p);
        tvm_wr(tvm_mreg, w, tvm_rmrd(8));
        tvm_pc = p;
        return 0;
    }
    if b == 0xaf {
        p = tvm_modrm(p);
        if w != 64 {
            tvm_oos(13);
            return 0;
        }
        tvm_wr(tvm_mreg, 64, tvt_mul(tvm_rd(tvm_mreg, 64), tvm_rmrd(64)));
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
        tvm_pc = p;
        return 0;
    }
    if b >= 0xc8 && b <= 0xcf {
        if w != 64 {
            tvm_oos(19);
            return 0;
        }
        let r = (b & 7) | ((tvm_rex & 1) << 3);
        tvm_setreg(r, tvt_bswap(tvm_reg(r)));
        tvm_pc = p;
        return 0;
    }
    if b == 0x18 || b == 0x1f {
        // prefetch, nop
        tvm_pc = tvm_modrm(p);
        return 0;
    }
    if b == 0x0b {
        tvm_end = 2;
        return 0;
    }
    if b == 0x05 {
        // syscall: exit (60) ends the run with rdi; any other is out of scope
        let n = tvm_reg(0);
        if tvt_isk(n) && tvt_v(n) == 60 {
            tvm_end = 5;
            return 0;
        }
        tvm_oos(25);
        return 0;
    }
    tvm_oos(20);
    return 0;
}

// 0xf7: test, not, neg, mul, imul, div, idiv of r/m (p after the opcode).
@total fn tvm_stepf7(p0: u64, w: u64) -> u64 {
    let p = tvm_modrm(p0);
    let op = tvm_mreg & 7;
    if op == 0 {
        let imm = tvm_sx32(tvm_u32(p));
        p = wadd(p, 4);
        tvm_alu(4, tvm_rmrd(w), tvt_k(imm & tvm_mask(w)), w);
        tvm_pc = p;
        return 0;
    }
    if w != 64 {
        tvm_oos(21);
        return 0;
    }
    let x = tvm_rmrd(64);
    if op == 2 {
        tvm_rmwr(64, tvt_not(x));
    } else if op == 3 {
        let r = tvt_sub(tvt_k(0), x);
        tvm_rmwr(64, r);
        tvm_setf(TVF_NEG, x, 0, r, 64);
    } else if op == 4 {
        let a = tvm_reg(0);
        let hi = tvt_mulh(a, x);
        tvm_setreg(0, tvt_mul(a, x));
        tvm_setreg(2, hi);
        tvm_setf(TVF_MUL, a, x, hi, 64);
    } else if op == 6 {
        let hi = tvm_reg(2);
        if !(tvt_isk(hi) && tvt_v(hi) == 0) {
            tvm_oos(22);
            return 0;
        }
        if tvp_fork(tvt_eq(x, tvt_k(0))) {
            tvm_end = 3;
            return 0;
        }
        let a = tvm_reg(0);
        tvm_setreg(0, tvt_udiv(a, x));
        tvm_setreg(2, tvt_urem(a, x));
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
    } else {
        tvm_oos(23);
        return 0;
    }
    tvm_pc = p;
    return 0;
}

// ---- a run of the function at code position start with np parameters ----

@total fn tvm_init(np: u64) -> u64 {
    tvm_frame_clear();
    let r = 0;
    while r < 16 fuel 16 {
        tvm_r[r] = tvt_var(TVM_V_REG + r);
        r = r + 1;
    }
    // the call depth, below 8192; the carry state
    tvm_r[10] = tvt_and(tvt_var(TVM_V_REG + 10), tvt_k(8191));
    tvm_r[11] = tvp_cy0();
    tvm_sp0 = tvt_var(TVM_V_SP);
    tvm_r[4] = tvm_sp0;
    let k = 0;
    while k < np && k < 64 fuel 64 {
        let v = tvt_var(k);
        let j = wsub(wsub(np, 1), k);
        if np <= 3 && j < 16 {
            tvm_r[j] = v;
        } else if j < 64 {
            tvm_mwr(tvt_add(tvm_sp0, tvt_k(8 + 8 * j)), 64, v);
        }
        k = k + 1;
    }
    tvm_mwr(tvm_sp0, 64, tvt_var(TVM_V_RET));
    r = 0;
    while r < 16 fuel 16 {
        tvm_r0[r] = tvm_r[r];
        r = r + 1;
    }
    tvm_fk = TVF_NONE;
    tvm_fcf = 0;
    tvm_depth = 0;
    tvm_end = 0;
    return 0;
}

// The calling convention at the final ret, as a boolean term.
@total fn tvm_conv() -> u64 {
    let c = tvt_eq(tvm_r[4], tvt_add(tvm_sp0, tvt_k(8)));
    let r = 3;
    while r < 16 fuel 16 {
        if r != 4 && r != 6 && r != 7 && r != 11 {
            c = tvt_band(c, tvt_eq(tvm_r[r], tvm_r0[r]));
        }
        r = r + 1;
    }
    return c;
}

// One run (one path) on side 1 of the function at code position start.
@total fn tvm_run(start: u64, np: u64) -> u64 {
    tvp_run_begin();
    tvm_init(np);
    tvm_pc = start;
    let n = 0;
    while n < TVM_STEPS && tvm_end == 0 fuel TVM_STEPS {
        if tvm_pc == tvm_trap {
            tvm_end = 2;
            break;
        }
        tvm_step();
        if tvp_why != 0 && tvm_end == 0 {
            tvm_end = 4;
        }
        n = n + 1;
    }
    if tvm_end == 0 {
        tvm_oos(24);
    }
    tvp_cy = tvm_r[11];
    let kind = TVP_OOS;
    let ret = tvt_k(0);
    let conv = tvt_k(1);
    if tvm_end == 1 {
        kind = TVP_RET;
        ret = tvm_r[0];
        conv = tvm_conv();
    } else if tvm_end == 2 {
        kind = TVP_TRAP;
    } else if tvm_end == 3 {
        kind = TVP_FAULT;
    } else if tvm_end == 5 {
        kind = TVP_EXIT;
        ret = tvm_r[7];
    }
    tvp_end(1, kind, ret, conv);
    return 0;
}
