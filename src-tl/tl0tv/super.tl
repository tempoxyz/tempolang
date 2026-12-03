// tl0tv/super.tl: a souper-style search for what tl0c's code misses, over
// the functions tl0tv validated (docs/CERTIFIED.md, "Superoptimisation").
// For each window of one to three instructions inside a basic block of
// the function's code, it computes the window's effect with tl0tv/mach.tl
// (registers, flags, frame slots, stores, from fresh symbolic inputs) and
// what the rest of the block needs of it (the registers it reads before
// writing them, the condition codes it tests), then tries cheaper code:
// the window with one instruction dropped, and every single instruction
// of a small vocabulary (mov, add, sub, and, or, xor, cmp, test, lea,
// shifts, movzx, frame loads and stores, ALU ops on frame slots) over the
// window's registers, constants and frame slots. A candidate counts when
// every live register, the live condition codes, rsp, the frame slots and
// the stores (in order) are the same terms or a satisfiability query
// proves them equal, and it loads nothing the window does not. Its price
// is tl0c's own machine description (tl0c/target_zen4.tl tz_cost of each
// instruction's class, x86dec.tl), then bytes. It reports; it changes no
// code.
//
// Two assumptions beyond tl0tv's: rbp is the frame pointer (the window runs
// with rbp = SP0 - 8 and rsp below it), and a register or condition code
// the rest of the block neither reads nor writes is live past it, except
// after a ret (rcx, rdx, rsi, rdi and the flags are dead there) or a call
// (the flags are dead).

const TVO_INS = 16384;
const TVO_SCR = 64;
const TVO_CAND = 8;

var tvo_ip: [u64; TVO_INS];
var tvo_il: [u64; TVO_INS];
var tvo_ik: [u64; TVO_INS];
var tvo_ibr: [u64; TVO_INS];
var tvo_itg: [u8; TVO_INS];
var tvo_n: u64;
var tvo_xd: [u8; XD_SZ];

// A window's effect, kept to compare candidates with.
var tvo_er: [u64; 16];
var tvo_init: [u64; 16];
var tvo_efk: u64;
var tvo_efa: u64;
var tvo_efb: u64;
var tvo_efr: u64;
var tvo_efw: u64;
var tvo_efc: u64;
var tvo_eslot: [u64; 256];
var tvo_esval: [u64; 256];
var tvo_ens: u64;
var tvo_est: [u64; 96];
var tvo_ens2: u64;
var tvo_elda: [u64; TVM_LDS];
var tvo_enl: u64;
var tvo_ewr: u64;
var tvo_eccm: u64;

// What the block needs after the window.
var tvo_live: u64;
var tvo_flive: u64;
var tvo_fcc: u64;

// The best candidate found for the window.
var tvo_best: [u8; TVO_SCR];
var tvo_bestn: u64;
var tvo_bestc: u64;
var tvo_bestb: u64;
var tvo_bestk: u64;
var tvo_nfound: u64;
var tvo_saved_cost: u64;
var tvo_saved_ins: u64;
var tvo_saved_bytes: u64;
// findings that only shorten an encoding (a disp32 that fits in 8 bits)
var tvo_nenc: u64;
var tvo_encb: u64;

// Constants and frame displacements the window uses.
var tvo_imm: [u64; 8];
@capacity(8, drop) var tvo_nimm: u64;
var tvo_dsp: [u64; 8];
@capacity(8, drop) var tvo_ndsp: u64;

// ---- decoding the function ----

@total fn tvo_dec(p: u64) -> u64 {
    let s = bufaddr(tvo_xd);
    xd_set(s, XD_W_LIM, ASM_CAP);
    return xd_dec(s, p);
}
@total fn tvo_xget(w: u64) -> u64 {
    return xd_get(bufaddr(tvo_xd), w);
}

// The instructions of code [a, b): positions, lengths, classes, branch
// kinds; and which are branch targets.
@total fn tvo_decode(a: u64, b: u64) -> u64 {
    let p = a;
    let n = 0;
    while p < b && n < TVO_INS fuel TVO_INS {
        let l = tvo_dec(p);
        if l == 0 || l > 15 {
            break;
        }
        tvo_ip[n] = p;
        tvo_il[n] = l;
        tvo_ik[n] = tvo_xget(XD_W_K);
        tvo_ibr[n] = tvo_xget(XD_W_BR);
        tvo_itg[n] = 0;
        p = wadd(p, l);
        n = n + 1;
    }
    tvo_n = n;
    // targets: binary search on the positions
    let k = 0;
    while k < n && k < TVO_INS fuel TVO_INS {
        let br = tvo_ibr[k];
        if br == XD_BR_JCC || br == XD_BR_JMP {
            tvo_dec(tvo_ip[k]);
            let t = tvo_xget(XD_W_TGT);
            let lo = 0;
            let hi = n;
            let it = 0;
            while lo < hi && it < 64 fuel 64 {
                let mid = (lo + hi) / 2;
                if mid >= TVO_INS {
                    break;
                }
                if tvo_ip[mid] < t {
                    lo = mid + 1;
                } else {
                    hi = mid;
                }
                it = it + 1;
            }
            if lo < n && lo < TVO_INS && tvo_ip[lo] == t {
                tvo_itg[lo] = 1;
            }
        }
        k = k + 1;
    }
    return n;
}

// ---- symbolic runs ----

// Fresh inputs: every register an input, rbp the frame pointer, rsp below.
@total fn tvo_fresh() -> u64 {
    tvm_frame_clear();
    tvm_vclear();
    tvp_run_begin();
    tvm_sp0 = tvt_var(TVM_V_SP);
    let r = 0;
    while r < 16 fuel 16 {
        tvm_r[r] = tvt_var(TVM_V_REG + r);
        r = r + 1;
    }
    tvm_r[4] = tvt_add(tvm_sp0, tvt_k(wsub(0, 4096)));
    tvm_r[5] = tvt_add(tvm_sp0, tvt_k(wsub(0, 8)));
    r = 0;
    while r < 16 fuel 16 {
        tvo_init[r] = tvm_r[r];
        r = r + 1;
    }
    tvm_fk = TVF_NONE;
    tvm_fcf = 0;
    tvm_depth = 0;
    tvm_end = 0;
    tvm_fread = 0;
    tvm_ccmask = 0;
    tvm_fwrite = 0;
    tvm_nld = 0;
    return 0;
}

// Run the n instructions from position p in a straight line: 1 when each
// fell through to the next and none went out of scope.
@total fn tvo_exec(p: u64, len: u64) -> u64 {
    tvm_pc = p;
    let e = wadd(p, len);
    let n = 0;
    while tvm_pc < e && n < 16 fuel 16 {
        tvm_step();
        if tvm_end != 0 || tvp_why != 0 || tvp_ndec != 0 {
            return 0;
        }
        n = n + 1;
    }
    return tvm_pc == e;
}

// Whether term t is one of the initial registers' terms (its number + 1).
@total fn tvo_isinit(t: u64) -> u64 {
    let r = 0;
    while r < 16 fuel 16 {
        if tvo_init[r] == t {
            return r + 1;
        }
        r = r + 1;
    }
    return 0;
}

// The registers the instructions just run read: an initial register's term
// used as an operand of a term made since n0, kept in a register, stored,
// in a frame slot, a flag operand or a load address.
@total fn tvo_reads(n0: u64) -> u64 {
    let m = 0;
    let t = n0;
    while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        let x = tvo_isinit(tvt_a(t));
        if x != 0 {
            m = m | (1 << (x - 1));
        }
        x = tvo_isinit(tvt_b(t));
        if x != 0 {
            m = m | (1 << (x - 1));
        }
        x = tvo_isinit(tvt_c(t));
        if x != 0 {
            m = m | (1 << (x - 1));
        }
        t = t + 1;
    }
    let r = 0;
    while r < 16 fuel 16 {
        let x = tvo_isinit(tvm_r[r]);
        if x != 0 && x != r + 1 {
            m = m | (1 << (x - 1));
        }
        r = r + 1;
    }
    let k = 0;
    while k < tvp_nst && k < TVP_STRUN fuel TVP_STRUN {
        let a = tvo_isinit(tvp_sta[k]);
        let v = tvo_isinit(tvp_stv[k]);
        if a != 0 {
            m = m | (1 << (a - 1));
        }
        if v != 0 {
            m = m | (1 << (v - 1));
        }
        k = k + 1;
    }
    k = 0;
    while k < tvm_nfl && k < TVM_FLW fuel TVM_FLW {
        let i = tvm_fl[k];
        if i < TVM_FS {
            let v = tvo_isinit(tvm_fv[i]);
            if v != 0 {
                m = m | (1 << (v - 1));
            }
        }
        k = k + 1;
    }
    let f = tvo_isinit(tvm_fa) | (tvo_isinit(tvm_fb) << 8) | (tvo_isinit(tvm_fres) << 16);
    k = 0;
    while k < 3 fuel 3 {
        let x = (f >> (8 * k)) & 255;
        if x != 0 && x <= 16 {
            m = m | (1 << (x - 1));
        }
        k = k + 1;
    }
    k = 0;
    while k < tvm_nld && k < TVM_LDS fuel TVM_LDS {
        let x = tvo_isinit(tvm_lda[k]);
        if x != 0 {
            m = m | (1 << (x - 1));
        }
        k = k + 1;
    }
    return m;
}

// The registers changed since the fresh state.
@total fn tvo_writes() -> u64 {
    let m = 0;
    let r = 0;
    while r < 16 fuel 16 {
        if tvm_r[r] != tvo_init[r] {
            m = m | (1 << r);
        }
        r = r + 1;
    }
    return m;
}

// What the block needs after instruction w + l - 1: live registers and
// condition codes (tvo_live, tvo_flive, tvo_fcc). 0 when the scan cannot
// tell (an instruction out of scope): the window is skipped.
@total fn tvo_liveness(w: u64, l: u64) -> u64 {
    if w >= TVO_INS {
        return 0;
    }
    if l > 3 {
        return 0;
    }
    let live = 0;
    let dead = 0;
    let fdone = 0;
    tvo_flive = 1;
    tvo_fcc = 0xffff;
    let k = w + l;
    let end_all = 1;
    let fend = 1;
    while k < tvo_n && k < TVO_INS fuel TVO_INS {
        if k > w + l && tvo_itg[k] != 0 {
            break;
        }
        let br = tvo_ibr[k];
        if br == XD_BR_RET {
            // the return: rax and the callee-saved registers (rbx, rsp,
            // rbp, r8 - r15) are live; rcx, rdx, rsi, rdi are not
            end_all = 0;
            live = live | (0xff39 & (dead ^ 0xffff));
            dead = dead | (0x00c6 & (live ^ 0xffff));
            fend = 0;
            break;
        }
        if br == XD_BR_CALL || br == XD_BR_JMP || br == XD_BR_ICALL || br == XD_BR_IJMP {
            if br == XD_BR_CALL {
                fend = 0;
            }
            break;
        }
        tvo_fresh();
        let n0 = tvt_n;
        tvm_pc = tvo_ip[k];
        tvm_step();
        if tvp_why != 0 {
            return 0;
        }
        let rd = tvo_reads(n0);
        let wr = tvo_writes();
        live = live | (rd & (dead ^ 0xffff));
        dead = dead | (wr & (live ^ 0xffff));
        if fdone == 0 {
            if tvm_fread {
                tvo_flive = 1;
                tvo_fcc = tvm_ccmask;
                fdone = 1;
            } else if tvm_fwrite {
                tvo_flive = 0;
                fdone = 1;
            }
        }
        if br == XD_BR_JCC {
            break;
        }
        k = k + 1;
    }
    if end_all {
        live = live | (dead ^ 0xffff);
    }
    if fdone == 0 && fend == 0 {
        tvo_flive = 0;
    }
    // rsp is always kept
    tvo_live = live | 16;
    return 1;
}

// Record the effect of the run just made as the window's.
@total fn tvo_keep() -> u64 {
    let r = 0;
    while r < 16 fuel 16 {
        tvo_er[r] = tvm_r[r];
        r = r + 1;
    }
    tvo_efk = tvm_fk;
    tvo_efa = tvm_fa;
    tvo_efb = tvm_fb;
    tvo_efr = tvm_fres;
    tvo_efw = tvm_fw;
    tvo_efc = tvm_fcf;
    let k = 0;
    let n = 0;
    while k < tvm_nfl && k < TVM_FLW && n < 256 fuel TVM_FLW {
        let i = tvm_fl[k];
        if i < TVM_FS {
            tvo_eslot[n] = i;
            tvo_esval[n] = tvm_fv[i];
            n = n + 1;
        }
        k = k + 1;
    }
    tvo_ens = n;
    k = 0;
    n = 0;
    while k < tvp_nst && k < TVP_STRUN && n < 32 fuel TVP_STRUN {
        tvo_est[3 * n] = tvp_sta[k];
        tvo_est[3 * n + 1] = tvp_stv[k];
        tvo_est[3 * n + 2] = tvp_sts[k];
        n = n + 1;
        k = k + 1;
    }
    tvo_ens2 = n;
    k = 0;
    while k < tvm_nld && k < TVM_LDS fuel TVM_LDS {
        tvo_elda[k] = tvm_lda[k];
        k = k + 1;
    }
    tvo_enl = tvm_nld;
    return 0;
}

// The condition codes of the flags (k, a, b, res, w, cf) as needed by
// tvo_fcc, combined with the other flags' by equality: a boolean term
// that the two agree, or 0 when either is undefined.
@total fn tvo_flags_eq() -> u64 {
    let c = tvt_k(1);
    let cc = 0;
    while cc < 16 fuel 16 {
        if ((tvo_fcc >> cc) & 1) != 0 && cc != 10 && cc != 11 {
            let fk = tvm_fk;
            let fa = tvm_fa;
            let fb = tvm_fb;
            let fr = tvm_fres;
            let fw = tvm_fw;
            let fc = tvm_fcf;
            let mine = tvm_cond(cc);
            tvm_fk = tvo_efk;
            tvm_fa = tvo_efa;
            tvm_fb = tvo_efb;
            tvm_fres = tvo_efr;
            tvm_fw = tvo_efw;
            tvm_fcf = tvo_efc;
            let theirs = tvm_cond(cc);
            tvm_fk = fk;
            tvm_fa = fa;
            tvm_fb = fb;
            tvm_fres = fr;
            tvm_fw = fw;
            tvm_fcf = fc;
            if mine == 0 || theirs == 0 {
                return 0;
            }
            c = tvt_band(c, tvt_eq(mine, theirs));
        }
        cc = cc + 1;
    }
    return c;
}

// The candidate just run against the window: a boolean term that holds
// where they differ (constant 0: equal), or 0 when it cannot count.
@total fn tvo_diff() -> u64 {
    let m = tvt_k(0);
    let r = 0;
    while r < 16 fuel 16 {
        if ((tvo_live >> r) & 1) != 0 {
            m = tvt_bor(m, tvt_ne(tvm_r[r], tvo_er[r]));
        }
        r = r + 1;
    }
    if tvo_flive {
        let f = tvo_flags_eq();
        if f == 0 {
            return 0;
        }
        m = tvt_bor(m, tvt_bnot(f));
    }
    // the same stores, in order
    if tvp_nst != tvo_ens2 {
        return 0;
    }
    let k = 0;
    while k < tvo_ens2 && k < 32 && k < TVP_STRUN fuel 32 {
        if tvp_sts[k] != tvo_est[3 * k + 2] {
            return 0;
        }
        m = tvt_bor(m, tvt_bor(tvt_ne(tvp_sta[k], tvo_est[3 * k]), tvt_ne(tvp_stv[k], tvo_est[3 * k + 1])));
        k = k + 1;
    }
    // every frame slot either wrote
    k = 0;
    while k < tvo_ens && k < 256 fuel 256 {
        let i = tvo_eslot[k];
        m = tvt_bor(m, tvt_ne(tvm_slot(i), tvo_esval[k]));
        k = k + 1;
    }
    k = 0;
    while k < tvm_nfl && k < TVM_FLW fuel TVM_FLW {
        let i = tvm_fl[k];
        let j = 0;
        let found = 0;
        while j < tvo_ens && j < 256 fuel 256 {
            if tvo_eslot[j] == i {
                found = 1;
            }
            j = j + 1;
        }
        if found == 0 && i < TVM_FS {
            m = tvt_bor(m, tvt_ne(tvm_fv[i], tvt_var(TVM_V_SLOT + i)));
        }
        k = k + 1;
    }
    // no load the window does not make
    k = 0;
    while k < tvm_nld && k < TVM_LDS fuel TVM_LDS {
        let j = 0;
        let found = 0;
        while j < tvo_enl && j < TVM_LDS fuel TVM_LDS {
            if tvo_elda[j] == tvm_lda[k] {
                found = 1;
            }
            j = j + 1;
        }
        if found == 0 {
            return 0;
        }
        k = k + 1;
    }
    return m;
}

// Random values for every input and load term; 1 when m evaluates to
// nonzero on one of three draws (the candidate differs: no query needed).
@total fn tvo_refute(m: u64) -> u64 {
    let d = 0;
    while d < 3 fuel 3 {
        let t = 1;
        while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
            let op = tvt_op(t);
            if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
                let h = wmul(t ^ wmul(d + 1, 0x9e3779b97f4a7c15), 0xbf58476d1ce4e5b9);
                h = h ^ (h >> 29);
                if d == 2 {
                    h = h & 255;
                }
                if op == TO_LD8 {
                    h = h & 255;
                }
                tvt_set(t, h);
            }
            t = t + 1;
        }
        tvt_eval_all();
        if tvt_get(m) != 0 {
            return 1;
        }
        d = d + 1;
    }
    return 0;
}

// ---- the candidates ----

var tvo_cb: [u8; TVO_SCR];
@capacity(TVO_SCR, drop) var tvo_cn: u64;

@total fn tvo_b(x: u64) -> u64 {
    let n = tvo_cn;
    if n < TVO_SCR {
        tvo_cb[n] = x & 255;
        tvo_cn = n + 1;
    }
    return 0;
}
@total fn tvo_u32(x: u64) -> u64 {
    tvo_b(x);
    tvo_b(x >> 8);
    tvo_b(x >> 16);
    tvo_b(x >> 24);
    return 0;
}
// REX.W with reg r's and rm b's extension bits, op, ModRM mod 3.
@total fn tvo_rr(op: u64, r: u64, b: u64) -> u64 {
    tvo_b(0x48 | ((r >> 3) << 2) | (b >> 3));
    tvo_b(op);
    tvo_b(0xc0 | ((r & 7) << 3) | (b & 7));
    return 0;
}
// op reg, [rbp + d] (d a signed 32-bit displacement).
@total fn tvo_rm(op: u64, r: u64, d: u64) -> u64 {
    tvo_b(0x48 | ((r >> 3) << 2));
    tvo_b(op);
    let sd = xd_sext(d, 4);
    if sd == xd_sext(d, 1) {
        tvo_b(0x45 | ((r & 7) << 3));
        tvo_b(d);
    } else {
        tvo_b(0x85 | ((r & 7) << 3));
        tvo_u32(d);
    }
    return 0;
}

// Candidate number c of the vocabulary for registers a, b, constant v and
// displacement d into tvo_cb (0 when that number is no candidate).
@total fn tvo_gen(c: u64, a: u64, b: u64, v: u64, d: u64) -> u64 {
    let base = tvo_cn;
    if base > TVO_SCR - 16 {
        return 0;
    }
    let r = tvo_gen1(c, a, b, v, d);
    if r == 0 {
        tvo_cn = base;
    }
    return r;
}

@total fn tvo_gen1(c: u64, a: u64, b: u64, v: u64, d: u64) -> u64 {
    let fits8 = xd_sext(v, 1) == v;
    let fits32 = xd_sext(v, 4) == v;
    if c < 7 {
        // op a, b: mov, add, or, and, sub, xor, cmp
        let ops = 0x39312921090189;
        tvo_rr((ops >> (8 * c)) & 255, b, a);
    } else if c == 7 {
        tvo_rr(0x85, b, a);
    } else if c < 14 {
        // op a, v: add, or, and, sub, xor, cmp
        if !fits32 {
            return 0;
        }
        let ext = (0x070605040100 >> (8 * (c - 8))) & 255;
        if fits8 {
            tvo_rr(0x83, ext, a);
            tvo_b(v);
        } else {
            tvo_rr(0x81, ext, a);
            tvo_u32(v);
        }
    } else if c == 14 {
        // mov a, v
        if v < 0x100000000 {
            if a >= 8 {
                tvo_b(0x41);
            }
            tvo_b(0xb8 + (a & 7));
            tvo_u32(v);
        } else if fits32 {
            tvo_rr(0xc7, 0, a);
            tvo_u32(v);
        } else {
            return 0;
        }
    } else if c == 15 {
        // xor a32, a32
        if a >= 8 {
            tvo_b(0x45);
        }
        tvo_b(0x31);
        tvo_b(0xc0 | ((a & 7) << 3) | (a & 7));
    } else if c == 16 || c == 17 || c == 18 {
        // shl, shr, sar a, v
        if v == 0 || v > 63 {
            return 0;
        }
        let ext = 4;
        if c == 17 {
            ext = 5;
        } else if c == 18 {
            ext = 7;
        }
        tvo_rr(0xc1, ext, a);
        tvo_b(v);
    } else if c == 19 {
        // lea a, [b + v]
        if !fits32 || (b & 7) == 4 {
            return 0;
        }
        tvo_b(0x48 | ((a >> 3) << 2) | (b >> 3));
        tvo_b(0x8d);
        if fits8 {
            tvo_b(0x40 | ((a & 7) << 3) | (b & 7));
            tvo_b(v);
        } else {
            tvo_b(0x80 | ((a & 7) << 3) | (b & 7));
            tvo_u32(v);
        }
    } else if c == 20 {
        // lea a, [b + v * 1] with v a register: b + (register v)
        let x = v & 15;
        if x == 4 || (b & 7) == 5 || v > 15 {
            return 0;
        }
        tvo_b(0x48 | ((a >> 3) << 2) | ((x >> 3) << 1) | (b >> 3));
        tvo_b(0x8d);
        tvo_b(0x04 | ((a & 7) << 3));
        tvo_b(((x & 7) << 3) | (b & 7));
    } else if c == 21 {
        // movzx a32, b8 (al, cl, dl, bl)
        if b >= 4 {
            return 0;
        }
        if a >= 8 {
            tvo_b(0x44);
        }
        tvo_b(0x0f);
        tvo_b(0xb6);
        tvo_b(0xc0 | ((a & 7) << 3) | b);
    } else if c < 29 {
        // mov a, [rbp + d]; op a, [rbp + d] (add, or, and, sub, xor, cmp);
        let ops = 0x3b332b230b038b;
        tvo_rm((ops >> (8 * (c - 22))) & 255, a, d);
    } else if c == 29 {
        // mov [rbp + d], a
        tvo_rm(0x89, a, d);
    } else if c == 30 {
        // mov a32, [rbp + d] (the low half, zero-extended)
        let sd = xd_sext(d, 4);
        if a >= 8 {
            tvo_b(0x44);
        }
        tvo_b(0x8b);
        if sd == xd_sext(d, 1) {
            tvo_b(0x45 | ((a & 7) << 3));
            tvo_b(d);
        } else {
            tvo_b(0x85 | ((a & 7) << 3));
            tvo_u32(d);
        }
    } else {
        return 0;
    }
    return 1;
}
const TVO_VOCAB = 31;

// Try the candidate in tvo_cb: 1 when it is equivalent to the window.
@total fn tvo_try() -> u64 {
    let n = tvo_cn;
    let at = asm_len + 64;
    if n == 0 || at >= ASM_CAP - TVO_SCR - 16 {
        return 0;
    }
    let i = 0;
    while i < n && i < TVO_SCR fuel TVO_SCR {
        asm_code[at + i] = tvo_cb[i];
        i = i + 1;
    }
    // no stray bytes after it
    asm_code[at + n] = 0x0b;
    tvo_fresh();
    if !tvo_exec(at, n) {
        return 0;
    }
    let m = tvo_diff();
    if m == 0 {
        return 0;
    }
    if tvt_isk(m) {
        return tvt_v(m) == 0;
    }
    if tvo_refute(m) {
        return 0;
    }
    return tvb_sat(m, 20000) == 0;
}

// The price of the code [p, p + n): (cost * 256 + bytes) with its count of
// instructions in tvo_pn.
var tvo_pn: u64;
@total fn tvo_price(p: u64, n: u64) -> u64 {
    let c = 0;
    let q = p;
    let k = 0;
    let e = wadd(p, n);
    while q < e && k < 16 fuel 16 {
        let l = tvo_dec(q);
        if l == 0 {
            return TVT_ALL;
        }
        c = wadd(c, tz_cost(tvo_xget(XD_W_K)));
        q = wadd(q, l);
        k = k + 1;
    }
    tvo_pn = k;
    return wadd(wmul(c, 256), n);
}

// A sequence's rank: instructions, then cost, then bytes (price is cost *
// 256 + bytes).
@total fn tvo_rank(price: u64, ni: u64) -> u64 {
    if ni > 255 || price >= 0x100000000000 {
        return TVT_ALL;
    }
    return (ni << 48) | price;
}

// Consider the candidate in tvo_cb against the best so far.
@total fn tvo_offer(wprice: u64) -> u64 {
    let n = tvo_cn;
    let at = asm_len + 64;
    if n == 0 || at >= ASM_CAP - TVO_SCR - 16 {
        return 0;
    }
    let i = 0;
    while i < n && i < TVO_SCR fuel TVO_SCR {
        asm_code[at + i] = tvo_cb[i];
        i = i + 1;
    }
    let pr = tvo_rank(tvo_price(at, n), tvo_pn);
    if pr >= wprice || pr >= tvo_bestc {
        return 0;
    }
    if tvo_try() {
        tvo_bestc = pr;
        tvo_bestn = n;
        tvo_bestk = pr >> 48;
        i = 0;
        while i < n && i < TVO_SCR fuel TVO_SCR {
            tvo_best[i] = tvo_cb[i];
            i = i + 1;
        }
    }
    return 0;
}

@total fn tvo_addimm(v: u64) -> u64 {
    let k = 0;
    while k < tvo_nimm && k < 8 fuel 8 {
        if tvo_imm[k] == v {
            return 0;
        }
        k = k + 1;
    }
    let n = tvo_nimm;
    if n < 8 {
        tvo_imm[n] = v;
        tvo_nimm = n + 1;
    }
    return 0;
}
@total fn tvo_adddsp(v: u64) -> u64 {
    let k = 0;
    while k < tvo_ndsp && k < 8 fuel 8 {
        if tvo_dsp[k] == v {
            return 0;
        }
        k = k + 1;
    }
    let n = tvo_ndsp;
    if n < 8 {
        tvo_dsp[n] = v;
        tvo_ndsp = n + 1;
    }
    return 0;
}

@total fn tvo_hex(b: u64) -> u64 {
    let h = (b >> 4) & 15;
    let l = b & 15;
    if h < 10 {
        put('0' + h);
    } else {
        put('a' + h - 10);
    }
    if l < 10 {
        put('0' + l);
    } else {
        put('a' + l - 10);
    }
    return 0;
}

// Search the window of l instructions at instruction w; print what it found.
@total fn tvo_window(sym: u64, start: u64, w: u64, l: u64) -> u64 {
    if w >= TVO_INS {
        return 0;
    }
    if l > 3 {
        return 0;
    }
    let we = w + l;
    if we > tvo_n || we > TVO_INS {
        return 0;
    }
    // straight-line code inside one block
    let bytes = 0;
    let cost = 0;
    let jj = 0;
    while jj < l && jj < 3 fuel 3 {
        let k = w + jj;
        if k >= TVO_INS {
            return 0;
        }
        if tvo_ibr[k] != 0 || (k > w && tvo_itg[k] != 0) || tvo_ik[k] == TZ_K_UNK || tvo_ik[k] == TZ_K_SYS || tvo_ik[k] == TZ_K_VEC {
            return 0;
        }
        bytes = wadd(bytes, tvo_il[k]);
        cost = wadd(cost, tz_cost(tvo_ik[k]));
        jj = jj + 1;
    }
    tvb_reset();
    tvt_reset();
    if tvs_n_nodes > 2097152 {
        tvs_reset();
    }
    if !tvo_liveness(w, l) {
        return 0;
    }
    tvb_nq = 0;
    tvb_over = 0;
    tvo_fresh();
    let n0 = tvt_n;
    let p0 = tvo_ip[w];
    if !tvo_exec(p0, bytes) || tvm_fread {
        return 0;
    }
    tvo_keep();
    let rd = tvo_reads(n0);
    let wr = tvo_writes();
    let wprice = tvo_rank(wadd(wmul(cost, 256), bytes), l);
    tvo_wrank = wprice;
    tvo_wbytes = bytes;
    tvo_bestc = wprice;
    tvo_bestn = 0;
    tvo_bestk = 0;
    // the window's constants and frame displacements
    tvo_nimm = 0;
    tvo_ndsp = 0;
    tvo_addimm(0);
    tvo_addimm(1);
    let t = n0;
    while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        if tvt_isk(t) {
            tvo_addimm(tvt_v(t));
        }
        t = t + 1;
    }
    let j = 0;
    while j < tvm_nfl && j < TVM_FLW fuel TVM_FLW {
        let i = tvm_fl[j];
        // slot i holds SP0 + 8 i - TVM_FLO; rbp is SP0 - 8
        tvo_adddsp(wadd(wsub(8 * i, TVM_FLO), 8));
        j = j + 1;
    }
    // drop one instruction
    let skip = 0;
    while skip < l && l > 1 fuel 3 {
        tvo_cn = 0;
        let jk = 0;
        while jk < l && jk < 3 fuel 3 {
            let k = w + jk;
            if k < TVO_INS && jk != skip {
                let q = 0;
                while q < tvo_il[k] && q < 16 fuel 16 {
                    let j = wadd(tvo_ip[k], q);
                    if j < ASM_CAP {
                        tvo_b(asm_code[j]);
                    }
                    q = q + 1;
                }
            }
            jk = jk + 1;
        }
        tvo_offer(wprice);
        skip = skip + 1;
    }
    // the empty sequence (the window does nothing the block needs)
    tvo_cn = 0;
    if tvo_bestn == 0 && (wr & tvo_live) == 0 && !(tvo_flive && tvm_fwrite) && tvo_ens2 == 0 {
        tvo_fresh();
        let m = tvo_diff();
        if m != 0 && tvt_isk(m) && tvt_v(m) == 0 {
            tvo_bestc = 0;
            tvo_bestn = 0;
            tvo_bestk = 0;
            return 0;
        }
    }
    // one instruction of the window replaced by one of the vocabulary, or
    // the whole window by one
    let regs = (rd | wr) & 0xffef;
    let rj = 0;
    while rj <= l && rj < 4 fuel 4 {
        tvo_vocab(w, l, rj, regs, wprice);
        rj = rj + 1;
    }
    return 0;
}

// The window's instruction w + j copied into the candidate.
@total fn tvo_copy(w: u64, j: u64) -> u64 {
    if w >= TVO_INS || j > 3 {
        return 0;
    }
    let k = w + j;
    if k >= TVO_INS {
        return 0;
    }
    let q = 0;
    while q < tvo_il[k] && q < 16 fuel 16 {
        let x = wadd(tvo_ip[k], q);
        if x < ASM_CAP {
            tvo_b(asm_code[x]);
        }
        q = q + 1;
    }
    return 0;
}

// Candidates: the window with instruction rj replaced (rj < l), or the
// whole window (rj == l), by each vocabulary instruction.
@total fn tvo_vocab(w: u64, l: u64, rj: u64, regs: u64, wprice: u64) -> u64 {
    let a = 0;
    while a < 16 fuel 16 {
        if ((regs >> a) & 1) != 0 {
            let b = 0;
            while b < 16 fuel 16 {
                if ((regs >> b) & 1) != 0 || b == a {
                    let c = 0;
                    while c < TVO_VOCAB fuel TVO_VOCAB {
                        let nv = 1;
                        let nd = 1;
                        if (c >= 8 && c <= 14) || (c >= 16 && c <= 19) {
                            nv = tvo_nimm;
                        }
                        if c == 20 {
                            nv = 16;
                        }
                        if c >= 22 {
                            nd = tvo_ndsp;
                        }
                        let vi = 0;
                        while vi < nv && vi < 16 fuel 16 {
                            let v = vi;
                            if nv == tvo_nimm && vi < 8 {
                                v = tvo_imm[vi];
                            }
                            let di = 0;
                            while di < nd && di < 8 fuel 8 {
                                tvo_cn = 0;
                                let jj = 0;
                                if rj < l {
                                    while jj < rj && jj < 3 fuel 3 {
                                        tvo_copy(w, jj);
                                        jj = jj + 1;
                                    }
                                }
                                if tvo_gen(c, a, b, v, tvo_dsp[di]) != 0 {
                                    jj = rj + 1;
                                    while jj < l && jj < 3 fuel 3 {
                                        tvo_copy(w, jj);
                                        jj = jj + 1;
                                    }
                                    tvo_offer(wprice);
                                }
                                di = di + 1;
                            }
                            vi = vi + 1;
                        }
                        c = c + 1;
                    }
                }
                b = b + 1;
            }
        }
        a = a + 1;
    }
    return 0;
}

// The window searched last: its rank and bytes (tvo_window sets them).
var tvo_wrank: u64;
var tvo_wbytes: u64;
// The best window at the current start: its length, ranks, bytes and the
// candidate's bytes.
var tvo_kl: u64;
var tvo_kw: u64;
var tvo_kc: u64;
var tvo_kn: u64;
var tvo_kb: u64;
var tvo_kbest: [u8; TVO_SCR];

// What the window's best candidate saves, as instructions << 40 | cost
// (0 when it saves neither; bytes alone are an encoding).
@total fn tvo_gain(wr: u64, br: u64) -> u64 {
    let wi = wr >> 48;
    let bi = br >> 48;
    let wc = (wr >> 8) & 0xffffffffff;
    let bc = (br >> 8) & 0xffffffffff;
    if bi > wi || bc > wc || bi > 255 || bc >= 0x10000000000 {
        return 0;
    }
    return ((wi - bi) << 40) | (wc - bc);
}

// Print a finding: function, offset, the window's bytes, the candidate's
// bytes (- for none), and instructions / bytes / cost before and after.
@total fn tvo_print(sym: u64, start: u64, w: u64) -> u64 {
    if w >= TVO_INS {
        return 0;
    }
    tvo_nfound = wadd(tvo_nfound, 1);
    let p0 = tvo_ip[w];
    tl0tv_p(0);
    tl0tv_put_sym(sym);
    put(' ');
    put('s');
    put('u');
    put('p');
    put('e');
    put('r');
    put(' ');
    put('+');
    put_num(wsub(p0, start));
    put(' ');
    let i = 0;
    while i < tvo_kb && i < 64 fuel 64 {
        let j = wadd(p0, i);
        if j < ASM_CAP {
            tvo_hex(asm_code[j]);
        }
        i = i + 1;
    }
    put(' ');
    put('-');
    put('>');
    put(' ');
    if tvo_kn == 0 {
        put('-');
    }
    i = 0;
    while i < tvo_kn && i < TVO_SCR fuel TVO_SCR {
        tvo_hex(tvo_kbest[i]);
        i = i + 1;
    }
    let ci = tvo_kw >> 48;
    let cb = tvo_kw & 255;
    let cc = (tvo_kw >> 8) & 0xffffffffff;
    let ni = tvo_kc >> 48;
    let nb = tvo_kc & 255;
    let nc = (tvo_kc >> 8) & 0xffffffffff;
    put(' ');
    put_num(ci);
    put('/');
    put_num(cb);
    put('/');
    put_num(cc);
    put(' ');
    put('-');
    put('>');
    put(' ');
    put_num(ni);
    put('/');
    put_num(nb);
    put('/');
    put_num(nc);
    put('\n');
    flush();
    if ci >= ni {
        tvo_saved_ins = wadd(tvo_saved_ins, ci - ni);
    }
    if cb >= nb {
        tvo_saved_bytes = wadd(tvo_saved_bytes, cb - nb);
    }
    if cc >= nc {
        tvo_saved_cost = wadd(tvo_saved_cost, cc - nc);
    }
    return 0;
}

// The search over function i's code [start, end): at each instruction the
// best of the windows of one to three instructions starting there, printed
// when it saves an instruction or cost, then the search goes on past it;
// a single instruction with a shorter encoding is counted.
@total fn tvo_fn(sym: u64, start: u64, end: u64) -> u64 {
    tvp_prune = 0;
    tvp_asm = 0;
    tvo_decode(start, end);
    let w = 0;
    let it = 0;
    while w < tvo_n && w < TVO_INS && it < TVO_INS fuel TVO_INS {
        it = it + 1;
        let best = 0;
        tvo_kl = 0;
        let l = 1;
        while l <= 3 fuel 3 {
            tvo_bestn = 0;
            tvo_bestc = TVT_ALL;
            tvo_wrank = 0;
            tvo_window(sym, start, w, l);
            if tvo_wrank != 0 && tvo_bestc < tvo_wrank {
                let g = tvo_gain(tvo_wrank, tvo_bestc);
                if g > best {
                    best = g;
                    tvo_kl = l;
                    tvo_kw = tvo_wrank;
                    tvo_kc = tvo_bestc;
                    tvo_kn = tvo_bestn;
                    tvo_kb = tvo_wbytes;
                    let i = 0;
                    while i < tvo_bestn && i < TVO_SCR fuel TVO_SCR {
                        tvo_kbest[i] = tvo_best[i];
                        i = i + 1;
                    }
                } else if l == 1 && g == 0 {
                    // the same instruction, shorter
                    tvo_nenc = wadd(tvo_nenc, 1);
                    let wb = tvo_wrank & 255;
                    let bb = tvo_bestc & 255;
                    if wb > bb {
                        tvo_encb = wadd(tvo_encb, wb - bb);
                    }
                }
            }
            l = l + 1;
        }
        let kl = tvo_kl;
        if best != 0 && kl != 0 && kl <= 3 {
            tvo_print(sym, start, w);
            w = w + kl;
        } else {
            w = w + 1;
        }
    }
    return 0;
}
