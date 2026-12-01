// tl0tv/mach.tl: the x86-64 machine code tl0c emitted, run on terms: a
// decoder and the semantics of the instructions tl0c (and a superoptimiser
// candidate, tl0tv/super.tl) uses, over registers, flags, the stack frame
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
// (tl0tv/path.tl). The frame is not memory a tl0 program can reach (tl0
// locals have no address and a pointer argument never points into the
// callee's frame), which is one of the assumptions tl0tv states.
//
// The function's entry state is tl0c's calling convention: with 1 to 3
// parameters, parameter k is in register np - 1 - k (the last in rax, then
// rcx, rdx); with more, all are on the stack, parameter k at SP0 + 8 + 8 *
// (np - 1 - k); the return address at SP0; r10 the call depth, below
// 8192 (assumed: depth exhaustion, like a stack overflow, is outside the
// refinement); r11 the carry state (0 or 1 when the program uses carry
// intrinsics, tl0tv/path.tl tvp_cy0); every other register an unknown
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
// vptest: ZF when src1 & src2 is 0 (tvm_fres the OR of its bytes), CF
// when ~src1 & src2 is 0 (tvm_fcf), SF and OF 0
const TVF_PTEST = 8;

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
// a run ended: 1 returned, 2 trapped, 3 faulted, 4 out of scope, 5 exit,
// 6 reached a loop's cut point (tl0tv/cut.tl)
var tvm_end: u64;
// the return address of each call being followed (a cut point's context)
var tvm_rets: [u64; 32];

@total fn tvm_byte(p: u64) -> u64 {
    if p < ASM_CAP {
        return asm_code[p];
    }
    return 0;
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

// ---- decoding: x86dec.tl ----
// The instruction at a position is decoded by the shared decoder
// (x86dec.tl xd_dec, the one tl0c's @insns budgets and jit_bound use): its
// length, class, opcode and map, ModRM operands (the reg field with REX.R,
// a register operand, or a memory operand's base, index, scale and
// displacement) and a branch's target. tl0tv reads only what the decoder's
// block does not keep: the REX byte's W and B bits (the byte at the
// instruction's start; x86dec's xd_prefix classes the legacy prefixes,
// which are out of scope) and an immediate, the instruction's last bytes.
var tvm_xd: [u8; XD_SZ];
// the end of the instruction being run
var tvm_epc: u64;

// Decode the instruction at p0: 0 when it is out of scope (a legacy
// prefix, EVEX, a byte x86dec does not know, a rip-relative operand).
@total fn tvm_decode(p0: u64) -> u64 {
    let s = bufaddr(tvm_xd);
    xd_set(s, XD_W_LIM, ASM_CAP);
    let n = xd_dec(s, p0);
    tvm_rex = 0;
    let b = tvm_byte(p0);
    if xd_prefix(b) {
        tvm_oos(10);
        return 0;
    }
    if xd_get(s, XD_W_K) == TZ_K_UNK || xd_get(s, XD_W_VEX) > 1 || n == 0 || n > 15 {
        tvm_oos(18);
        return 0;
    }
    if (b & 0xf0) == 0x40 {
        tvm_rex = b;
    }
    tvm_epc = wadd(p0, n);
    tvm_pc = tvm_epc;
    tvm_mreg = xd_get(s, XD_W_REGX) & 15;
    tvm_misreg = xd_get(s, XD_W_MEM) == 0;
    tvm_mrm = xd_get(s, XD_W_RM3) & 15;
    tvm_maddr = tvt_k(0);
    if xd_get(s, XD_W_MEM) {
        let bs = xd_get(s, XD_W_BASE);
        let ix = xd_get(s, XD_W_IDX);
        if bs == XD_RIP {
            tvm_oos(7);
            return 0;
        }
        let base = tvt_k(0);
        if bs < 16 {
            base = tvm_reg(bs);
        }
        let idx = tvt_k(0);
        if ix < 16 {
            idx = tvt_mul(tvm_reg(ix), tvt_k(xd_get(s, XD_W_SCALE)));
        }
        tvm_maddr = tvt_add(tvt_add(base, idx), tvt_k(xd_get(s, XD_W_DISP)));
    }
    return 1;
}

// The immediate: the instruction's last n bytes, little-endian.
@total fn tvm_imm(n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n && i < 8 fuel 8 {
        let q = wsub(tvm_epc, n - i);
        v = v | (tvm_byte(q) << (8 * i));
        i = i + 1;
    }
    return v;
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

// What the instructions run since tl0tv/super.tl last cleared them read of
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
    if k == TVF_CF || k == TVF_INC || k == TVF_PTEST {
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
    if k == TVF_ADD || k == TVF_LOGIC || k == TVF_INC || k == TVF_NEG || k == TVF_PTEST {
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
    if k == TVF_PTEST {
        return tvt_k(0);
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
        } else if tvm_fk == TVF_LOGIC || tvm_fk == TVF_PTEST {
            c = tvt_k(0);
        }
    } else if base == 12 || base == 14 {
        // signed: l is sf != of; le is zf or sf != of
        let lt = 0;
        if tvm_fk == TVF_SUB && tvm_fw == 64 {
            lt = tvt_slt(tvm_fa, tvm_fb);
        } else if tvm_fk == TVF_LOGIC || tvm_fk == TVF_PTEST {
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
    let p0 = tvm_pc;
    if !tvm_decode(p0) {
        return 0;
    }
    let b = xd_get(bufaddr(tvm_xd), XD_W_OP);
    let wq = (tvm_rex >> 3) & 1;
    let w = 32;
    if wq {
        w = 64;
    }
    let bx = tvm_rex & 1;
    if xd_get(bufaddr(tvm_xd), XD_W_VEX) == 1 {
        return tvm_stepv(p0);
    }
    if xd_get(bufaddr(tvm_xd), XD_W_MAP) == 1 {
        return tvm_step0f(b, w);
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
                imm = tvm_sx8(tvm_imm(1));
            } else {
                imm = tvm_sx32(tvm_imm(4));
            }
            let r = tvm_alu(op, tvm_rd(0, ww), tvt_k(imm & tvm_mask(ww)), ww);
            if op != 7 {
                tvm_wr(0, ww, r);
            }
                return 0;
        }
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
        return 0;
    }
    if b == 0x80 || b == 0x81 || b == 0x83 {
        let ww = w;
        let imm = 0;
        if b == 0x80 {
            ww = 8;
            imm = tvm_imm(1);
        } else if b == 0x83 {
            imm = tvm_sx8(tvm_imm(1));
        } else {
            imm = tvm_sx32(tvm_imm(4));
        }
        let op = tvm_mreg & 7;
        let r = tvm_alu(op, tvm_rmrd(ww), tvt_k(imm & tvm_mask(ww)), ww);
        if op != 7 {
            tvm_rmwr(ww, r);
        }
        return 0;
    }
    if b == 0x84 || b == 0x85 {
        let ww = w;
        if b == 0x84 {
            ww = 8;
        }
        tvm_alu(4, tvm_rmrd(ww), tvm_rd(tvm_mreg, ww), ww);
        return 0;
    }
    if b == 0xa8 || b == 0xa9 {
        let ww = w;
        let imm = 0;
        if b == 0xa8 {
            ww = 8;
            imm = tvm_imm(1);
        } else {
            imm = tvm_sx32(tvm_imm(4));
        }
        tvm_alu(4, tvm_rd(0, ww), tvt_k(imm & tvm_mask(ww)), ww);
        return 0;
    }
    if b == 0x88 || b == 0x89 {
        let ww = w;
        if b == 0x88 {
            ww = 8;
        }
        tvm_rmwr(ww, tvm_rd(tvm_mreg, ww));
        return 0;
    }
    if b == 0x8a || b == 0x8b {
        let ww = w;
        if b == 0x8a {
            ww = 8;
        }
        tvm_wr(tvm_mreg, ww, tvm_rmrd(ww));
        return 0;
    }
    if b == 0x8d {
        if tvm_misreg {
            tvm_oos(11);
            return 0;
        }
        tvm_wr(tvm_mreg, w, tvm_maddr);
        return 0;
    }
    if b == 0xc6 || b == 0xc7 {
        if (tvm_mreg & 7) != 0 {
            tvm_oos(12);
            return 0;
        }
        if b == 0xc6 {
            let imm = tvm_imm(1);
            tvm_rmwr(8, tvt_k(imm));
        } else {
            let imm = tvm_sx32(tvm_imm(4));
            tvm_rmwr(w, tvt_k(imm & tvm_mask(w)));
        }
        return 0;
    }
    if b >= 0xb8 && b <= 0xbf {
        let r = (b & 7) | (bx << 3);
        if wq {
            tvm_wr(r, 64, tvt_k(tvm_imm(8)));
        } else {
            tvm_wr(r, 32, tvt_k(tvm_imm(4)));
        }
        return 0;
    }
    if b >= 0x50 && b <= 0x57 {
        tvm_push(tvm_reg((b & 7) | (bx << 3)));
        return 0;
    }
    if b >= 0x58 && b <= 0x5f {
        let v = tvm_pop();
        tvm_setreg((b & 7) | (bx << 3), v);
        return 0;
    }
    if b == 0x68 {
        tvm_push(tvt_k(tvm_sx32(tvm_imm(4))));
        return 0;
    }
    if b == 0x6a {
        tvm_push(tvt_k(tvm_sx8(tvm_imm(1))));
        return 0;
    }
    if b == 0x69 || b == 0x6b {
        let imm = 0;
        if b == 0x6b {
            imm = tvm_sx8(tvm_imm(1));
        } else {
            imm = tvm_sx32(tvm_imm(4));
        }
        if w != 64 {
            tvm_oos(13);
            return 0;
        }
        tvm_wr(tvm_mreg, 64, tvt_mul(tvm_rmrd(64), tvt_k(imm)));
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
        return 0;
    }
    if b == 0xf7 {
        return tvm_stepf7(w);
    }
    if b == 0xff {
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
                return 0;
        }
        if op == 6 {
            tvm_push(tvm_rmrd(64));
                return 0;
        }
        tvm_oos(14);
        return 0;
    }
    if b == 0xc1 || b == 0xd1 || b == 0xd3 {
        let n = tvt_k(1);
        if b == 0xc1 {
            n = tvt_k(tvm_imm(1) & 63);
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
        return 0;
    }
    if b == 0xe8 {
        let t = xd_get(bufaddr(tvm_xd), XD_W_TGT);
        if tvm_depth >= 32 {
            tvm_oos(16);
            return 0;
        }
        tvm_rets[tvm_depth] = tvm_epc;
        tvm_depth = tvm_depth + 1;
        tvm_push(tvt_k(TVM_RTAG | tvm_epc));
        tvm_pc = t;
        return 0;
    }
    if b == 0xe9 || b == 0xeb {
        tvm_pc = xd_get(bufaddr(tvm_xd), XD_W_TGT);
        return 0;
    }
    if b >= 0x70 && b <= 0x7f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        if tvp_fork(c) {
            tvm_pc = xd_get(bufaddr(tvm_xd), XD_W_TGT);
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
        return 0;
    }
    if b == 0xf8 || b == 0xf9 {
        tvm_setf(TVF_CF, 0, 0, 0, 64);
        tvm_fcf = tvt_k(b & 1);
        return 0;
    }
    tvm_oos(18);
    return 0;
}

// ---- the vector registers and tl0c's VEX forms ----
//
// tl0c's wide memory forms (tl0c/gen.tl t0_vop) are VEX loads and stores
// (vmovdqu), vpor, vpxor and vptest on xmm / ymm registers, and
// vzeroupper when the machine description asks for it. A vector register
// is its 32 bytes, byte j of register r the term tvm_y[32 r + j] (0: not
// written on this path, then its entry value, an input byte of its own);
// memory is read and written a byte at a time (tvm_mrd and tvm_mwr at
// width 8, in address order), which is what the 16 or 32 bytes of one
// access are. A VEX.128 form (L 0) writes its destination's low 16 bytes
// and zeroes the upper 16. Any other VEX form is out of scope.
const TVM_V_YMM = 1048576;
var tvm_y: [u64; 512];
var tvm_vt: [u64; 32];

@total fn tvm_vclear() -> u64 {
    let i = 0;
    while i < 512 fuel 512 {
        tvm_y[i] = 0;
        i = i + 1;
    }
    return 0;
}

// Byte j of vector register r.
@total fn tvm_yb(r: u64, j: u64) -> u64 {
    let i = 32 * (r & 15) + (j & 31);
    let v = tvm_y[i];
    if v == 0 {
        v = tvt_and(tvt_var(TVM_V_YMM + i), tvt_k(255));
        tvm_y[i] = v;
    }
    return v;
}

// Byte j of the r/m operand: a register's, or memory's at its address + j.
@total fn tvm_vrm(j: u64) -> u64 {
    if tvm_misreg {
        return tvm_yb(tvm_mrm, j);
    }
    return tvm_mrd(tvt_add(tvm_maddr, tvt_k(j)), 8);
}

// Write tvm_vt's first nb bytes (16 or 32) to register r, zeroing the
// rest when nb is 16.
@total fn tvm_vput(r: u64, nb: u64) -> u64 {
    let j = 0;
    while j < 32 fuel 32 {
        let v = tvt_k(0);
        if j < nb {
            v = tvm_vt[j];
        }
        tvm_y[32 * (r & 15) + j] = v;
        j = j + 1;
    }
    return 0;
}

// A VEX instruction at p0 (decoded): its L bit is in the prefix, the
// second byte of c5's or the third of c4's.
@total fn tvm_stepv(p0: u64) -> u64 {
    let s = bufaddr(tvm_xd);
    let pb = tvm_byte(p0);
    let l = 0;
    if pb == 0xc5 {
        l = (tvm_byte(wadd(p0, 1)) >> 2) & 1;
    } else if pb == 0xc4 {
        l = (tvm_byte(wadd(p0, 2)) >> 2) & 1;
    } else {
        tvm_oos(26);
        return 0;
    }
    let m = xd_get(s, XD_W_MAP);
    let op = xd_get(s, XD_W_OP);
    let pp = xd_get(s, XD_W_PP);
    let vv = xd_get(s, XD_W_VV) & 15;
    let r = tvm_mreg;
    let nb = 16 + 16 * l;
    let j = 0;
    if m == 1 && op == 0x77 && pp == 0 && l == 0 {
        // vzeroupper: every register's upper 16 bytes 0
        let i = 0;
        while i < 512 fuel 512 {
            if (i & 31) >= 16 {
                tvm_y[i] = tvt_k(0);
            }
            i = i + 1;
        }
        return 0;
    }
    if m == 1 && pp == 2 && op == 0x6f && vv == 0 {
        // vmovdqu v, r/m
        while j < nb && j < 32 fuel 32 {
            tvm_vt[j] = tvm_vrm(j);
            j = j + 1;
        }
        return tvm_vput(r, nb);
    }
    if m == 1 && pp == 2 && op == 0x7f && vv == 0 && tvm_misreg == 0 {
        // vmovdqu m, v: the bytes in address order
        while j < nb && j < 32 fuel 32 {
            tvm_mwr(tvt_add(tvm_maddr, tvt_k(j)), 8, tvm_yb(r, j));
            j = j + 1;
        }
        return 0;
    }
    if m == 1 && pp == 1 && (op == 0xeb || op == 0xef) {
        // vpor / vpxor v, vvvv, r/m
        while j < nb && j < 32 fuel 32 {
            let a = tvm_yb(vv, j);
            let b = tvm_vrm(j);
            if op == 0xeb {
                tvm_vt[j] = tvt_or(a, b);
            } else {
                tvm_vt[j] = tvt_xor(a, b);
            }
            j = j + 1;
        }
        return tvm_vput(r, nb);
    }
    if m == 2 && pp == 1 && op == 0x17 && vv == 0 {
        // vptest v, r/m: ZF from v & r/m, CF from ~v & r/m
        let z = tvt_k(0);
        let c = tvt_k(0);
        while j < nb && j < 32 fuel 32 {
            let a = tvm_yb(r, j);
            let b = tvm_vrm(j);
            z = tvt_or(z, tvt_and(a, b));
            c = tvt_or(c, tvt_and(tvt_xor(a, tvt_k(255)), b));
            j = j + 1;
        }
        tvm_setf(TVF_PTEST, 0, 0, z, 64);
        tvm_fcf = tvt_eq(c, tvt_k(0));
        return 0;
    }
    tvm_oos(26);
    return 0;
}

// The 0x0f opcodes (b the second byte).
@total fn tvm_step0f(b: u64, w: u64) -> u64 {
    if b >= 0x80 && b <= 0x8f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        if tvp_fork(c) {
            tvm_pc = xd_get(bufaddr(tvm_xd), XD_W_TGT);
        }
        return 0;
    }
    if b >= 0x90 && b <= 0x9f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        tvm_rmwr(8, c);
        return 0;
    }
    if b >= 0x40 && b <= 0x4f {
        let c = tvm_cond(b & 15);
        if c == 0 {
            return 0;
        }
        let x = tvm_rmrd(w);
        let y = tvm_rd(tvm_mreg, w);
        tvm_wr(tvm_mreg, w, tvt_ite(c, x, y));
        return 0;
    }
    if b == 0xb6 {
        tvm_wr(tvm_mreg, w, tvm_rmrd(8));
        return 0;
    }
    if b == 0xaf {
        if w != 64 {
            tvm_oos(13);
            return 0;
        }
        tvm_wr(tvm_mreg, 64, tvt_mul(tvm_rd(tvm_mreg, 64), tvm_rmrd(64)));
        tvm_setf(TVF_NONE, 0, 0, 0, 64);
        return 0;
    }
    if b >= 0xc8 && b <= 0xcf {
        if w != 64 {
            tvm_oos(19);
            return 0;
        }
        let r = (b & 7) | ((tvm_rex & 1) << 3);
        tvm_setreg(r, tvt_bswap(tvm_reg(r)));
        return 0;
    }
    if b == 0x18 || b == 0x1f {
        // prefetch, nop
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

// 0xf7: test, not, neg, mul, imul, div, idiv of r/m.
@total fn tvm_stepf7(w: u64) -> u64 {
    let op = tvm_mreg & 7;
    if op == 0 {
        let imm = tvm_sx32(tvm_imm(4));
        tvm_alu(4, tvm_rmrd(w), tvt_k(imm & tvm_mask(w)), w);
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
    return 0;
}

// ---- a run of the function at code position start with np parameters ----

@total fn tvm_init(np: u64) -> u64 {
    tvm_frame_clear();
    tvm_vclear();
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
    // cut mode: a run may start at a loop's cut point, and ends at one
    if tvc_on != 0 {
        tvc_mach_begin();
    }
    let n = 0;
    while n < TVM_STEPS && tvm_end == 0 fuel TVM_STEPS {
        if tvm_pc == tvm_trap {
            tvm_end = 2;
            break;
        }
        if n > 0 && tvc_on != 0 && tvc_mach_at() {
            tvm_end = 6;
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
    } else if tvm_end == 6 {
        kind = TVP_CUT;
        ret = tvt_k(1);
    }
    tvp_end(1, kind, ret, conv);
    return 0;
}
