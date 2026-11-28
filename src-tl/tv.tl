// Translation validation for the tl-ledger x86-64 backend, in tl0. After
// compile() (gen.tl), tv_op(o) checks the bytes emitted for op o in
// asm_code against the op's source semantics, the semantics of
// src-tl/interp.tl (the executable spec), with no trust in gen.tl's
// internals: it decodes the machine code itself and reads only the code,
// the op table (offset, length) and the slot table (which cell each pointer
// in rdi[] holds), which is the ABI the harnesses resolve cells by.
//
// Method: for every alias case of the op's address parameters (every set
// partition; keys in one class share a cell, so their slots share a
// pointer) and every machine path, the code is executed symbolically over
// 64-bit limbs. Values are hash-consed nodes: U256 terms (an argument, a
// cell's initial value, a constant, a + b, a - b) and limbs of them. An
// add/adc (sub/sbb) chain over the four limbs of two terms lifts to the
// term a + b (a - b), and its final carry to the predicate "a + b
// overflows" (borrow: a < b); an xor/or chain over four limb pairs lifts to
// a == b. Each conditional jump on a lifted predicate forks the path (or
// follows the alias case for address equality, or an earlier decision of
// the same predicate). Then the source op is run symbolically under the
// same predicate values: every comparison and overflow check it makes must
// be one the machine path decided (a short-circuit or an overflow check the
// code skipped fails validation). The two must agree on the outcome (ok,
// the 1-based error index of a revert, or a fault: interp's overflow, the
// code's ud2) and, when they return, on every limb of every cell (the
// interpreter rolls back a revert, so then every cell must be unchanged).
// Anything the lifter does not recognize (an unknown instruction, a limb of
// the wrong term or position, an uninitialized frame slot, a store outside
// the frame and the cells, a write to a callee-saved register, an unbalanced
// stack) fails validation. Paths are over-approximated (predicates are
// treated as independent), which is sound.
//
// Build after parse.tl, x86.tl and gen.tl.

const TV_NODES = 65536;
const TV_HT = 131072;
const TV_HMASK = 131071;
const TV_CH = 4096;
const TV_LITS = 4096;
const TV_DV = 4096;
const TV_FRAME = 4096;
const TV_OBJS = 64;
const TV_OB4 = 256;
const TV_MAX_PATHS = 1048576;
// Bounds the halting guards below check (consts: check0 reads one token in a
// condition): TV_CH8 limbs of chains, TV_BIG past any count a run reaches.
const TV_CH8 = 32768;
const TV_CH8_3 = 32765;
const TV_BIG = 4611686018427387904;
const TV_KEYMAX = 1125899906842624;
const TV_STMAX = 1099511627776;

// Node kinds; node 0 is unknown.
const N_ARG = 1;
const N_INIT = 2;
const N_PC = 3;
const N_ADD = 4;
const N_SUB = 5;
const N_EQ = 6;
const N_LIMB = 7;
const N_C64 = 8;
const N_RL = 9;
const N_CF = 10;
const N_XL = 11;
const N_ZA = 12;
const N_ZF = 13;
const N_PTR = 14;
const N_CELLS = 15;
const N_ARGS = 16;
const N_SP0 = 17;
const N_SPM8 = 18;
const N_SPF = 19;
const N_RBP0 = 20;

var nk: [u64; TV_NODES];
var na: [u64; TV_NODES];
var nb: [u64; TV_NODES];
var nc: [u64; TV_NODES];
@capacity(TV_NODES, drop) var nn: u64;
var ht: [u64; TV_HT];
var ht_gen: [u64; TV_HT];
var tv_gen: u64;

// Lifted chains: add/adc or sub/sbb (ch_*) and xor/or equality (zc_*).
var ch_op: [u64; TV_CH];
var ch_v: [u64; TV_CH * 8];
var ch_n: [u64; TV_CH];
var ch_t: [u64; TV_CH];
@capacity(TV_CH, drop) var n_ch: u64;
var zc_v: [u64; TV_CH * 8];
var zc_n: [u64; TV_CH];
var zc_t: [u64; TV_CH];
@capacity(TV_CH, drop) var n_zc: u64;

// The path's predicate decisions: predicate node, 1 false or 2 true.
var lit_k: [u64; TV_LITS];
var lit_v: [u64; TV_LITS];
@capacity(TV_LITS, drop) var n_lit: u64;
// Fork decisions, for depth-first path enumeration.
var dv: [u64; TV_DV];
@capacity(TV_DV, drop) var n_dv: u64;
var fi: u64;

// Alias case: a class per key element of the op. Elements 0..np are its
// parameters; then the constants and the cell keys (state[param], parse.tl's
// KEY_CELL) its slots use as map keys. Elements of one class have equal
// values; parameters that are no keys (u256) keep classes of their own.
const TV_ELS = 32;
@range(255) var cls: [u64; TV_ELS];
var el_kind: [u64; TV_ELS];
var el_v: [u64; TV_ELS];
var el_ty: [u64; TV_ELS];
var el_part: [u64; TV_ELS];
@capacity(TV_ELS, fatal) var n_el: u64;
var tv_np: u64;
var tv_p0: u64;
// Cells of the case: object key per object, object per slot.
var ob_key: [u64; TV_OBJS];
@capacity(TV_OBJS, fatal) var n_ob: u64;
var slot_ob: [u64; G_MAX_SLOTS];
var tv_ns: u64;

// Machine state.
var reg: [u64; 16];
var cf: u64;
var zf: u64;
var fr: [u64; TV_FRAME];
var frame: u64;
var om: [u64; TV_OBJS * 4];
var m_rax: u64;

// Source state.
var s_cur: [u64; TV_OBJS];
var s_loc: [u64; MAX_LOCALS];
var s_stop: u64;
var s_err: u64;

// Error names in order of first appearance, independent of gen.tl's table.
var tv_err_s: [u64; MAX_STMTS];
var tv_err_e: [u64; MAX_STMTS];
@capacity(MAX_STMTS, fatal) var tv_n_errs: u64;

// Why validation failed: a code (TV_W_*), the code position and op.
var tv_why: u64;
var tv_at: u64;
var tv_paths: u64;
var tv_cases: u64;
var tv_tot_paths: u64;
var tv_tot_cases: u64;

const TV_W_DECODE = 1;
const TV_W_REG = 2;
const TV_W_MEM = 3;
const TV_W_CHAIN = 4;
const TV_W_FLAG = 5;
const TV_W_STACK = 6;
const TV_W_STEPS = 7;
const TV_W_JUMP = 8;
const TV_W_SRCPRED = 9;
const TV_W_SRCCELL = 10;
const TV_W_OUTCOME = 11;
const TV_W_STATE = 12;
const TV_W_PATHS = 13;
const TV_W_INT3 = 14;
const TV_W_NODES = 15;
const TV_W_KEYCELL = 16;

// The element of KeyRef k (a parameter, KEY_CONST + c, KEY_CELL + s * 8 + p).
fn kref_el(k: u64) -> u64 {
    if k < KEY_CONST {
        return k;
    }
    let kind = 1;
    let v = k - KEY_CONST;
    if k >= KEY_CELL {
        kind = 2;
        v = k - KEY_CELL;
    }
    let i = 0;
    while i < n_el fuel TV_ELS {
        if el_kind[i] == kind && el_v[i] == v && i >= tv_np {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

// The class of KeyRef k, NO_KEY for none, NIL when unknown.
fn kref_cls(k: u64) -> u64 {
    if k == NO_KEY {
        return NO_KEY;
    }
    let e = kref_el(k);
    if e == NIL {
        return NIL;
    }
    return cls_of(e);
}

// The class of element e (below n_el).
fn cls_of(e: u64) -> u64 {
    if e >= TV_ELS {
        fail(K_LIMIT, 0);
    }
    return cls[e];
}

fn tv_fail(w: u64, at: u64) -> u64 {
    if tv_why == 0 {
        tv_why = w;
        tv_at = at;
    }
    return 0;
}

// --- hash-consed nodes ---

// A node's fields; an id past the table is a limit failure (ids are below nn).
fn nd_k(t: u64) -> u64 {
    if t >= TV_NODES {
        fail(K_LIMIT, 0);
    }
    return nk[t];
}

fn nd_a(t: u64) -> u64 {
    if t >= TV_NODES {
        fail(K_LIMIT, 0);
    }
    return na[t];
}

fn nd_b(t: u64) -> u64 {
    if t >= TV_NODES {
        fail(K_LIMIT, 0);
    }
    return nb[t];
}

fn nd_c(t: u64) -> u64 {
    if t >= TV_NODES {
        fail(K_LIMIT, 0);
    }
    return nc[t];
}

fn node(k: u64, a: u64, b: u64, c: u64) -> u64 {
    let h = wmul(wadd(wmul(wadd(wmul(wadd(k, 0x9e3779b97f4a7c15), 0xff51afd7ed558ccd), a), 0xc4ceb9fe1a85ec53), b), 0x9e3779b97f4a7c15);
    h = wadd(h, wmul(c, 0x2545f4914f6cdd1d));
    let i = (h >> 40) & TV_HMASK;
    let q = 0;
    while q < TV_HT fuel TV_HT {
        if ht_gen[i] != tv_gen {
            if nn == TV_NODES {
                tv_fail(TV_W_NODES, 0);
                return 0;
            }
            nk[nn] = k;
            na[nn] = a;
            nb[nn] = b;
            nc[nn] = c;
            ht_gen[i] = tv_gen;
            ht[i] = nn;
            nn = nn + 1;
            return nn - 1;
        }
        let n = ht[i];
        if nd_k(n) == k && nd_a(n) == a && nd_b(n) == b && nd_c(n) == c {
            return n;
        }
        i = (i + 1) & TV_HMASK;
        q = q + 1;
    }
    fail(K_LIMIT, 0);
    return 0;
}

// A commutative node (a + b, a == b): operands ordered by node id, so
// a + b and b + a are one hash-consed term. Node ids are stable keys within
// a validation run; a - b keeps its order.
fn cnode(k: u64, a: u64, b: u64) -> u64 {
    if a > b {
        return node(k, b, a, 0);
    }
    return node(k, a, b, 0);
}

fn tv_reset_nodes() -> u64 {
    let g = tv_gen;
    if g >= TV_BIG {
        fail(K_LIMIT, 0);
    }
    tv_gen = g + 1;
    nn = 1;
    nk[0] = 0;
    n_ch = 0;
    n_zc = 0;
    return 0;
}

fn konst(c0: u64, c1: u64, c2: u64, c3: u64) -> u64 {
    let p = node(N_PC, 0, c0, 1);
    p = node(N_PC, p, c1, 2);
    p = node(N_PC, p, c2, 3);
    return node(N_PC, p, c3, 4);
}

// The canonical value of limb i of term t: the constant for a constant,
// else LIMB(t, i).
fn limbof(t: u64, i: u64) -> u64 {
    if t == 0 {
        return 0;
    }
    if i >= TV_BIG {
        fail(K_LIMIT, 0);
    }
    if nd_k(t) == N_PC {
        let p = t;
        let q = 0;
        while q < 4 && nd_c(p) > i + 1 fuel 4 {
            p = nd_a(p);
            q = q + 1;
        }
        if q == 4 && nd_c(p) > i + 1 {
            fail(K_LIMIT, 0);
        }
        return node(N_C64, nd_b(p), 0, 0);
    }
    return node(N_LIMB, t, i, 0);
}

// A register value in canonical form: a finished chain's result limb
// becomes a limb of its term; an unfinished one is unknown.
fn canon(v: u64) -> u64 {
    if nd_k(v) == N_RL {
        let c = nd_a(v);
        if c >= TV_CH {
            fail(K_LIMIT, 0);
        }
        if ch_t[c] == 0 {
            return 0;
        }
        return limbof(ch_t[c], nd_b(v));
    }
    return v;
}

// The term whose four limbs are v[o..o+4] (canonical), or 0.
fn vec2term_ch(o: u64) -> u64 {
    if o >= TV_CH8_3 {
        fail(K_LIMIT, 0);
    }
    return vec_term(ch_v[o], ch_v[o + 1], ch_v[o + 2], ch_v[o + 3]);
}

fn vec2term_zc(o: u64) -> u64 {
    if o >= TV_CH8_3 {
        fail(K_LIMIT, 0);
    }
    return vec_term(zc_v[o], zc_v[o + 1], zc_v[o + 2], zc_v[o + 3]);
}

fn vec_term(v0: u64, v1: u64, v2: u64, v3: u64) -> u64 {
    if nd_k(v0) == N_C64 && nd_k(v1) == N_C64 && nd_k(v2) == N_C64 && nd_k(v3) == N_C64 {
        return konst(nd_a(v0), nd_a(v1), nd_a(v2), nd_a(v3));
    }
    if nd_k(v0) != N_LIMB || nd_b(v0) != 0 {
        return 0;
    }
    let t = nd_a(v0);
    if v1 != node(N_LIMB, t, 1, 0) || v2 != node(N_LIMB, t, 2, 0) || v3 != node(N_LIMB, t, 3, 0) {
        return 0;
    }
    return t;
}

// --- literals ---

fn lit_get(p: u64) -> u64 {
    let i = 0;
    while i < n_lit fuel TV_LITS {
        if lit_k[i] == p {
            return lit_v[i];
        }
        i = i + 1;
    }
    return 0;
}

fn lit_set(p: u64, v: u64) -> u64 {
    if n_lit == TV_LITS {
        tv_fail(TV_W_PATHS, 0);
        return 0;
    }
    lit_k[n_lit] = p;
    lit_v[n_lit] = v;
    n_lit = n_lit + 1;
    return 0;
}

fn is_addr_arg(t: u64) -> u64 {
    if nd_k(t) != N_ARG {
        return 0;
    }
    return tv_pty(nd_a(t)) == 0;
}

// The type of the op's parameter i (pa_ty[tv_p0 + i]).
fn tv_pty(i: u64) -> u64 {
    let p0 = tv_p0;
    if p0 >= MAX_ALL_PARAMS || i >= MAX_ALL_PARAMS {
        fail(K_LIMIT, 0);
    }
    let x = p0 + i;
    if x >= MAX_ALL_PARAMS {
        fail(K_LIMIT, 0);
    }
    return pa_ty[x];
}

// The truth (0/1) of predicate p on this path: decided earlier, by the
// alias case, or by forking.
fn decide(p: u64) -> u64 {
    let v = lit_get(p);
    if v != 0 {
        return v - 1;
    }
    if nd_k(p) == N_EQ && is_addr_arg(nd_a(p)) && is_addr_arg(nd_b(p)) {
        let e = cls_of(nd_a(nd_a(p))) == cls_of(nd_a(nd_b(p)));
        lit_set(p, e + 1);
        return e;
    }
    let d = 0;
    if fi < n_dv {
        d = dv[fi];
    } else {
        if n_dv == TV_DV {
            tv_fail(TV_W_PATHS, 0);
            return 0;
        }
        dv[n_dv] = 0;
        n_dv = n_dv + 1;
    }
    let f = fi;
    if f >= TV_BIG {
        fail(K_LIMIT, 0);
    }
    fi = f + 1;
    lit_set(p, d + 1);
    return d;
}

// --- the machine ---

fn cb(p: u64) -> u64 {
    if p >= ASM_CAP {
        fail(K_LIMIT, 0);
    }
    return asm_code[p];
}

fn rd32(p: u64) -> u64 {
    if p >= ASM_CAP3 {
        fail(K_LIMIT, 0);
    }
    return cb(p) | (cb(p + 1) << 8) | (cb(p + 2) << 16) | (cb(p + 3) << 24);
}

fn rd64(p: u64) -> u64 {
    if p >= TV_BIG {
        fail(K_LIMIT, 0);
    }
    return rd32(p) | (rd32(p + 4) << 32);
}

// Registers code may write: rax rcx rdx rsi rdi r8..r11.
fn writable(r: u64) -> u64 {
    return r == 0 || r == 1 || r == 2 || r == 6 || r == 7 || (r >= 8 && r <= 11);
}

fn set_reg(r: u64, v: u64, at: u64) -> u64 {
    if !writable(r) {
        tv_fail(TV_W_REG, at);
        return 0;
    }
    reg[r] = v;
    return 0;
}

// Decoded memory operand: base register and displacement (sign, size).
var md_base: u64;
var md_neg: u64;
var md_d: u64;
var md_len: u64;

// Decode ModRM (mod != 3) at p: sets md_*; 0 on failure.
fn modrm_mem(p: u64, rexb: u64, at: u64) -> u64 {
    let m = cb(p);
    let mo = m >> 6;
    let rm = m & 7;
    if rm == 4 || (mo == 0 && rm == 5) {
        tv_fail(TV_W_DECODE, at);
        return 0;
    }
    md_base = rm | (rexb << 3);
    md_neg = 0;
    md_d = 0;
    md_len = 1;
    if mo == 1 {
        let d = cb(p + 1);
        if d >= 128 {
            md_neg = 1;
            md_d = 256 - d;
        } else {
            md_d = d;
        }
        md_len = 2;
    } else if mo == 2 {
        let d = rd32(p + 1);
        if d >= 2147483648 {
            md_neg = 1;
            md_d = 4294967296 - d;
        } else {
            md_d = d;
        }
        md_len = 5;
    }
    return 1;
}

// The memory cell an operand names: kind 1 frame (index), 2 object limb
// (index into om), 3 argument limb (value node), 4 slot pointer (value).
var mc_kind: u64;
var mc_i: u64;

fn resolve(at: u64) -> u64 {
    let b = reg[md_base];
    let k = nd_k(b);
    mc_kind = 0;
    if k == N_SPM8 && md_base == RBP {
        if md_neg && md_d % 8 == 0 && md_d >= 8 && md_d <= frame && md_d / 8 < TV_FRAME {
            mc_kind = 1;
            mc_i = md_d / 8;
            return 1;
        }
    } else if k == N_PTR {
        if !md_neg && md_d % 8 == 0 && md_d < 32 {
            let ob = nd_a(b);
            if ob >= TV_OBJS {
                fail(K_LIMIT, 0);
            }
            mc_kind = 2;
            mc_i = ob * 4 + md_d / 8;
            return 1;
        }
    } else if k == N_ARGS {
        if !md_neg && md_d % 8 == 0 && md_d / 32 < tv_np {
            mc_kind = 3;
            mc_i = limbof(node(N_ARG, md_d / 32, 0, 0), (md_d / 8) % 4);
            return 1;
        }
    } else if k == N_CELLS {
        if !md_neg && md_d % 8 == 0 && md_d / 8 < tv_ns {
            let si = md_d / 8;
            if si >= G_MAX_SLOTS {
                fail(K_LIMIT, 0);
            }
            mc_kind = 4;
            mc_i = node(N_PTR, slot_ob[si], 0, 0);
            return 1;
        }
    }
    tv_fail(TV_W_MEM, at);
    return 0;
}

fn mem_load(at: u64) -> u64 {
    if resolve(at) == 0 {
        return 0;
    }
    let i = mc_i;
    if mc_kind == 1 {
        if i >= TV_FRAME {
            fail(K_LIMIT, 0);
        }
        return fr[i];
    }
    if mc_kind == 2 {
        if i >= TV_OB4 {
            fail(K_LIMIT, 0);
        }
        return om[i];
    }
    return i;
}

fn mem_store(v: u64, at: u64) -> u64 {
    if resolve(at) == 0 {
        return 0;
    }
    let i = mc_i;
    if mc_kind == 1 {
        if i >= TV_FRAME {
            fail(K_LIMIT, 0);
        }
        fr[i] = v;
    } else if mc_kind == 2 {
        if i >= TV_OB4 {
            fail(K_LIMIT, 0);
        }
        om[i] = v;
    } else {
        tv_fail(TV_W_MEM, at);
    }
    return 0;
}

// ALU op on dst value x and source value y (both raw): returns the new
// dst value and sets the flags. op: 0 add, 1 adc, 2 sub, 3 sbb, 4 xor, 5 or.
fn alu(op: u64, x: u64, y: u64, same: u64, at: u64) -> u64 {
    if op == 4 && same {
        cf = 0;
        zf = 0;
        return node(N_C64, 0, 0, 0);
    }
    if op == 0 || op == 2 {
        if n_ch == TV_CH {
            tv_fail(TV_W_NODES, at);
            return 0;
        }
        let c = n_ch;
        n_ch = n_ch + 1;
        ch_op[c] = op;
        ch_v[c * 8] = canon(x);
        ch_v[c * 8 + 4] = canon(y);
        ch_n[c] = 1;
        ch_t[c] = 0;
        cf = node(N_CF, c, 0, 0);
        zf = 0;
        return node(N_RL, c, 0, 0);
    }
    if op == 1 || op == 3 {
        if nd_k(cf) != N_CF {
            tv_fail(TV_W_FLAG, at);
            return 0;
        }
        let c = nd_a(cf);
        let i0 = nd_b(cf);
        if c >= TV_CH {
            fail(K_LIMIT, 0);
        }
        if i0 >= 3 {
            tv_fail(TV_W_CHAIN, at);
            return 0;
        }
        let i = i0 + 1;
        if ch_op[c] != op - 1 || ch_n[c] != i {
            tv_fail(TV_W_CHAIN, at);
            return 0;
        }
        ch_v[c * 8 + i] = canon(x);
        ch_v[c * 8 + 4 + i] = canon(y);
        ch_n[c] = i + 1;
        if i == 3 {
            let a = vec2term_ch(c * 8);
            let b = vec2term_ch(c * 8 + 4);
            if a == 0 || b == 0 {
                tv_fail(TV_W_CHAIN, at);
                return 0;
            }
            if op == 1 {
                ch_t[c] = cnode(N_ADD, a, b);
            } else {
                ch_t[c] = node(N_SUB, a, b, 0);
            }
        }
        cf = node(N_CF, c, i, 0);
        zf = 0;
        return node(N_RL, c, i, 0);
    }
    if op == 4 {
        cf = 0;
        zf = 0;
        return node(N_XL, canon(x), canon(y), 0);
    }
    // or
    cf = 0;
    if nd_k(y) != N_XL {
        tv_fail(TV_W_CHAIN, at);
        return 0;
    }
    let z = 0;
    let i = 0;
    if nd_k(x) == N_XL {
        if n_zc == TV_CH {
            tv_fail(TV_W_NODES, at);
            return 0;
        }
        z = n_zc;
        n_zc = n_zc + 1;
        zc_v[z * 8] = nd_a(x);
        zc_v[z * 8 + 4] = nd_b(x);
        zc_n[z] = 1;
        zc_t[z] = 0;
        i = 1;
    } else if nd_k(x) == N_ZA {
        z = nd_a(x);
        let i0 = nd_b(x);
        if z >= TV_CH {
            fail(K_LIMIT, 0);
        }
        if i0 >= 3 {
            tv_fail(TV_W_CHAIN, at);
            return 0;
        }
        i = i0 + 1;
        if zc_n[z] != i {
            tv_fail(TV_W_CHAIN, at);
            return 0;
        }
    } else {
        tv_fail(TV_W_CHAIN, at);
        return 0;
    }
    zc_v[z * 8 + i] = nd_a(y);
    zc_v[z * 8 + 4 + i] = nd_b(y);
    zc_n[z] = i + 1;
    if i == 3 {
        let a = vec2term_zc(z * 8);
        let b = vec2term_zc(z * 8 + 4);
        if a == 0 || b == 0 {
            tv_fail(TV_W_CHAIN, at);
            return 0;
        }
        zc_t[z] = cnode(N_EQ, a, b);
    }
    zf = node(N_ZF, z, i, 0);
    return node(N_ZA, z, i, 0);
}

fn alu_code(b: u64) -> u64 {
    if b == 0x01 || b == 0x03 {
        return 0;
    }
    if b == 0x11 || b == 0x13 {
        return 1;
    }
    if b == 0x29 || b == 0x2b {
        return 2;
    }
    if b == 0x19 || b == 0x1b {
        return 3;
    }
    if b == 0x31 || b == 0x33 {
        return 4;
    }
    if b == 0x09 || b == 0x0b {
        return 5;
    }
    return 9;
}

// Run one path of op code [off, end) under dv: 0 returned (m_rax), 1 trap,
// 2 failed (tv_why).
fn m_run(off: u64, end: u64) -> u64 {
    let r = 0;
    while r < 16 fuel 16 {
        reg[r] = 0;
        r = r + 1;
    }
    reg[RDI] = node(N_CELLS, 0, 0, 0);
    reg[RSI] = node(N_ARGS, 0, 0, 0);
    reg[RSP] = node(N_SP0, 0, 0, 0);
    reg[RBP] = node(N_RBP0, 0, 0, 0);
    cf = 0;
    zf = 0;
    frame = 0;
    let i = 0;
    while i < TV_FRAME fuel TV_FRAME {
        fr[i] = 0;
        i = i + 1;
    }
    i = 0;
    let n4 = n_ob * 4;
    while i < n4 fuel TV_OB4 {
        om[i] = limbof(node(N_INIT, i / 4, 0, 0), i % 4);
        i = i + 1;
    }
    let pc = off;
    let steps = 0;
    while steps < 4194304 fuel 4194304 {
        if tv_why != 0 {
            return 2;
        }
        steps = steps + 1;
        if end < off {
            fail(K_LIMIT, 0);
        }
        let span = end - off;
        if span >= TV_BIG {
            fail(K_LIMIT, 0);
        }
        if steps > 4 * span + 64 {
            tv_fail(TV_W_STEPS, pc);
            return 2;
        }
        if pc >= end {
            tv_fail(TV_W_JUMP, pc);
            return 2;
        }
        let at = pc;
        let b = cb(pc);
        let rex = 0;
        if b >= 0x40 && b <= 0x4f {
            rex = b;
            pc = pc + 1;
            b = cb(pc);
        }
        let w = (rex >> 3) & 1;
        let rr = (rex >> 2) & 1;
        let rb = rex & 1;
        if (rex >> 1) & 1 {
            tv_fail(TV_W_DECODE, at);
            return 2;
        }
        if b == 0x55 && rex == 0 {
            if nd_k(reg[RSP]) != N_SP0 {
                tv_fail(TV_W_STACK, at);
                return 2;
            }
            reg[RSP] = node(N_SPM8, 0, 0, 0);
            pc = pc + 1;
        } else if b == 0xc9 && rex == 0 {
            if nd_k(reg[RBP]) != N_SPM8 {
                tv_fail(TV_W_STACK, at);
                return 2;
            }
            reg[RSP] = node(N_SP0, 0, 0, 0);
            reg[RBP] = node(N_RBP0, 0, 0, 0);
            pc = pc + 1;
        } else if b == 0xc3 && rex == 0 {
            if nd_k(reg[RSP]) != N_SP0 || nd_k(reg[RBP]) != N_RBP0 {
                tv_fail(TV_W_STACK, at);
                return 2;
            }
            m_rax = canon(reg[RAX]);
            return 0;
        } else if b == 0xcc {
            tv_fail(TV_W_INT3, at);
            return 2;
        } else if b == 0x0f && rex == 0 {
            let b2 = cb(pc + 1);
            if b2 == 0x0b {
                return 1;
            }
            if b2 < 0x82 || b2 > 0x85 {
                tv_fail(TV_W_DECODE, at);
                return 2;
            }
            let rel = rd32(pc + 2);
            let next = pc + 6;
            let tgt = 0;
            if rel < 2147483648 {
                tgt = next + rel;
            } else {
                let back = 4294967296 - rel;
                if back > next {
                    tv_fail(TV_W_JUMP, at);
                    return 2;
                }
                tgt = next - back;
            }
            if tgt < off || tgt >= end {
                tv_fail(TV_W_JUMP, at);
                return 2;
            }
            let cc = b2 & 15;
            let p = 0;
            if cc == 2 || cc == 3 {
                if nd_k(cf) != N_CF || nd_b(cf) != 3 || ch_term(nd_a(cf)) == 0 {
                    tv_fail(TV_W_FLAG, at);
                    return 2;
                }
                p = ch_term(nd_a(cf));
            } else {
                if nd_k(zf) != N_ZF || nd_b(zf) != 3 || zc_term(nd_a(zf)) == 0 {
                    tv_fail(TV_W_FLAG, at);
                    return 2;
                }
                p = zc_term(nd_a(zf));
            }
            let v = decide(p);
            let taken = v;
            if cc == 3 || cc == 5 {
                taken = !v;
            }
            if taken {
                pc = tgt;
            } else {
                pc = next;
            }
        } else if b == 0xe9 && rex == 0 {
            let rel = rd32(pc + 1);
            let next = pc + 5;
            let tgt = 0;
            if rel < 2147483648 {
                tgt = next + rel;
            } else {
                let back = 4294967296 - rel;
                if back > next {
                    tv_fail(TV_W_JUMP, at);
                    return 2;
                }
                tgt = next - back;
            }
            if tgt < off || tgt >= end {
                tv_fail(TV_W_JUMP, at);
                return 2;
            }
            pc = tgt;
        } else if b >= 0xb8 && b <= 0xbf {
            let d = (b - 0xb8) | (rb << 3);
            if w {
                set_reg(d, node(N_C64, rd64(pc + 1), 0, 0), at);
                pc = pc + 9;
            } else {
                set_reg(d, node(N_C64, rd32(pc + 1), 0, 0), at);
                pc = pc + 5;
            }
        } else if b == 0x81 && w && cb(pc + 1) == 0xec {
            if nd_k(reg[RSP]) != N_SPM8 || nd_k(reg[RBP]) != N_SPM8 || frame != 0 {
                tv_fail(TV_W_STACK, at);
                return 2;
            }
            frame = rd32(pc + 2);
            if frame >= 8 * TV_FRAME {
                tv_fail(TV_W_STACK, at);
                return 2;
            }
            reg[RSP] = node(N_SPF, 0, 0, 0);
            pc = pc + 6;
        } else if b == 0x89 || b == 0x8b || alu_code(b) != 9 {
            let m = cb(pc + 1);
            let rg = ((m >> 3) & 7) | (rr << 3);
            let rmr = (m & 7) | (rb << 3);
            let op = alu_code(b);
            let regdst = (b & 2) != 0;
            if !w {
                // Only xor r32, r32 of one register (zeroes it).
                if b == 0x31 && (m >> 6) == 3 && rg == rmr {
                    set_reg(rmr, alu(4, 0, 0, 1, at), at);
                    pc = pc + 2;
                } else {
                    tv_fail(TV_W_DECODE, at);
                    return 2;
                }
            } else if (m >> 6) == 3 {
                if b == 0x8b {
                    tv_fail(TV_W_DECODE, at);
                    return 2;
                }
                let d = rmr;
                let s = rg;
                if regdst {
                    d = rg;
                    s = rmr;
                }
                if b == 0x89 {
                    if d == RBP && s == RSP {
                        if nd_k(reg[RSP]) != N_SPM8 || nd_k(reg[RBP]) != N_RBP0 {
                            tv_fail(TV_W_STACK, at);
                            return 2;
                        }
                        reg[RBP] = reg[RSP];
                    } else {
                        set_reg(d, reg[s], at);
                    }
                } else {
                    set_reg(d, alu(op, reg[d], reg[s], d == s, at), at);
                }
                pc = pc + 2;
            } else {
                if modrm_mem(pc + 1, rb, at) == 0 {
                    return 2;
                }
                if b == 0x8b {
                    set_reg(rg, mem_load(at), at);
                } else if b == 0x89 {
                    mem_store(reg[rg], at);
                } else if regdst {
                    set_reg(rg, alu(op, reg[rg], mem_load(at), 0, at), at);
                } else {
                    tv_fail(TV_W_DECODE, at);
                    return 2;
                }
                pc = pc + 1 + md_len;
            }
        } else {
            tv_fail(TV_W_DECODE, at);
            return 2;
        }
    }
    fail(K_LIMIT, 0);
    return 2;
}

// The term of chain c (add/sub, ch_t) or of equality chain c (zc_t).
fn ch_term(c: u64) -> u64 {
    if c >= TV_CH {
        fail(K_LIMIT, 0);
    }
    return ch_t[c];
}

fn zc_term(c: u64) -> u64 {
    if c >= TV_CH {
        fail(K_LIMIT, 0);
    }
    return zc_t[c];
}

// --- the source, symbolically (src-tl/interp.tl's semantics) ---

fn s_keycell(k: u64) -> u64 {
    if k == NO_KEY || k < KEY_CELL {
        return 0;
    }
    // A cell key reads its cell's pre-state value (interp.tl key_val, the
    // native harness resolves it before the call): the cell must not have
    // been written yet on this path.
    let c = k - KEY_CELL;
    if c >= TV_KEYMAX {
        fail(K_LIMIT, 0);
    }
    let key = (c >> 3) * 65536 + cls[c & 7] * 256 + NO_KEY;
    let i = 0;
    while i < n_ob fuel TV_OBJS {
        if ob_key[i] == key && s_cur[i] != node(N_INIT, i, 0, 0) {
            s_stop = 3;
            tv_fail(TV_W_KEYCELL, 0);
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn s_obj(st: u64, k0: u64, k1: u64) -> u64 {
    if s_keycell(k0) || s_keycell(k1) {
        return 0;
    }
    let c0 = kref_cls(k0);
    let c1 = kref_cls(k1);
    if c0 == NIL || c1 == NIL {
        s_stop = 3;
        tv_fail(TV_W_SRCCELL, 0);
        return 0;
    }
    if st >= TV_STMAX {
        fail(K_LIMIT, 0);
    }
    if c0 > NIL {
        fail(K_LIMIT, 0);
    }
    if c1 > NIL {
        fail(K_LIMIT, 0);
    }
    let key = st * 65536 + c0 * 256 + c1;
    let i = 0;
    while i < n_ob fuel TV_OBJS {
        if ob_key[i] == key {
            return i;
        }
        i = i + 1;
    }
    s_stop = 3;
    tv_fail(TV_W_SRCCELL, 0);
    return 0;
}

// Fault check of term t (an add's overflow or a sub's borrow): 1 if it
// faults, with s_stop set.
fn s_pred(p: u64) -> u64 {
    let v = lit_get(p);
    if v == 0 {
        if nd_k(p) == N_EQ && is_addr_arg(nd_a(p)) && is_addr_arg(nd_b(p)) {
            return cls_of(nd_a(nd_a(p))) == cls_of(nd_a(nd_b(p)));
        }
        s_stop = 3;
        tv_fail(TV_W_SRCPRED, 0);
        return 0;
    }
    return v - 1;
}

fn s_eval(id: u64) -> u64 {
    return s_eval_d(ASM_MAX_DEPTH, id);
}

// s_eval with a depth budget dep, which the call-depth trap bounds anyway.
@rec(ASM_MAX_DEPTH) fn s_eval_d(dep: u64, id: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if id >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
    let k = ek[id];
    if k == 0 {
        return konst(limb[id * 4], limb[id * 4 + 1], limb[id * 4 + 2], limb[id * 4 + 3]);
    }
    if k == 1 {
        return node(N_ARG, e_a[id], 0, 0);
    }
    if k == 2 {
        let l = e_a[id];
        if l >= MAX_LOCALS {
            fail(K_LIMIT, 0);
        }
        return s_loc[l];
    }
    if k == 3 {
        return s_cur[s_obj(e_a[id], NO_KEY, NO_KEY)];
    }
    if k == 4 {
        return s_cur[s_obj(e_a[id], e_b[id], e_c[id])];
    }
    let a = s_eval_d(dep - 1, e_a[id]);
    if s_stop != 0 {
        return 0;
    }
    let b = s_eval_d(dep - 1, e_b[id]);
    if s_stop != 0 {
        return 0;
    }
    let t = 0;
    if k == 5 {
        t = cnode(N_ADD, a, b);
    } else {
        t = node(N_SUB, a, b, 0);
    }
    let f = s_pred(t);
    if s_stop != 0 {
        return 0;
    }
    if f {
        s_stop = 2;
        return 0;
    }
    return t;
}

fn s_cond(a0: u64, n: u64) -> u64 {
    if a0 >= MAX_ATOMS {
        fail(K_LIMIT, 0);
    }
    let j = 0;
    while j < n && j < MAX_ATOMS fuel MAX_ATOMS {
        let k = a0 + j;
        if k >= MAX_ATOMS {
            fail(K_LIMIT, 0);
        }
        let h = 0;
        if ak[k] == 1 {
            h = (cls_of(a_y[k]) == cls_of(a_z[k])) == a_x[k];
        } else {
            let l = s_eval(a_y[k]);
            if s_stop != 0 {
                return 0;
            }
            let r = s_eval(a_z[k]);
            if s_stop != 0 {
                return 0;
            }
            let c = a_x[k];
            if c == 0 {
                h = !s_pred(node(N_SUB, r, l, 0));
            } else if c == 1 {
                h = s_pred(node(N_SUB, l, r, 0));
            } else if c == 2 {
                h = !s_pred(node(N_SUB, l, r, 0));
            } else if c == 3 {
                h = s_pred(node(N_SUB, r, l, 0));
            } else if c == 4 {
                h = s_pred(cnode(N_EQ, l, r));
            } else {
                h = !s_pred(cnode(N_EQ, l, r));
            }
            if s_stop != 0 {
                return 0;
            }
        }
        if !h {
            return 0;
        }
        j = j + 1;
    }
    if j < n {
        fail(K_LIMIT, 0);
    }
    return 1;
}

fn tv_err_index(s: u64, e: u64) -> u64 {
    let k = 0;
    while k < tv_n_errs fuel MAX_STMTS {
        if src_eq(tv_err_s[k], tv_err_e[k], s, e) {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

fn s_block(st: u64) -> u64 {
    return s_block_d(ASM_MAX_DEPTH, st);
}

// s_block with a depth budget dep, which the call-depth trap bounds anyway.
@rec(ASM_MAX_DEPTH) fn s_block_d(dep: u64, st: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk = 0;
    while fk < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        let k = sk[st];
        if k == 0 {
            let c = s_cond(s_a[st], s_b[st]);
            if s_stop != 0 {
                return 0;
            }
            if !c {
                s_stop = 1;
                s_err = tv_err_index(s_c[st], s_d[st]);
                return 0;
            }
        } else if k == 1 {
            let v = s_eval(s_b[st]);
            if s_stop != 0 {
                return 0;
            }
            let l = s_a[st];
            if l >= MAX_LOCALS {
                fail(K_LIMIT, 0);
            }
            s_loc[l] = v;
        } else if k == 2 {
            let v = s_eval(s_f[st]);
            if s_stop != 0 {
                return 0;
            }
            let o = 0;
            if s_a[st] == 0 {
                o = s_obj(s_b[st], NO_KEY, NO_KEY);
            } else {
                o = s_obj(s_b[st], s_c[st], s_d[st]);
            }
            if s_stop != 0 {
                return 0;
            }
            let aop = s_e[st];
            if aop == 0 {
                s_cur[o] = v;
            } else {
                let t = 0;
                if aop == 1 {
                    t = cnode(N_ADD, s_cur[o], v);
                } else {
                    t = node(N_SUB, s_cur[o], v, 0);
                }
                let f = s_pred(t);
                if s_stop != 0 {
                    return 0;
                }
                if f {
                    s_stop = 2;
                    return 0;
                }
                s_cur[o] = t;
            }
        } else {
            let c = s_cond(s_a[st], s_b[st]);
            if s_stop != 0 {
                return 0;
            }
            if c {
                s_block_d(dep - 1, s_c[st]);
            } else {
                s_block_d(dep - 1, s_d[st]);
            }
            if s_stop != 0 {
                return 0;
            }
        }
        st = s_next[st];
        fk = fk + 1;
    }
    if st != NIL {
        fail(K_LIMIT, 0);
    }
    return 0;
}

// Source outcome of op o on this path: s_stop 0 ok, 1 revert (s_err),
// 2 fault, 3 validation failure; s_cur the final cells.
fn s_run(o: u64) -> u64 {
    let i = 0;
    while i < n_ob fuel TV_OBJS {
        s_cur[i] = node(N_INIT, i, 0, 0);
        i = i + 1;
    }
    let z = konst(0, 0, 0, 0);
    i = 0;
    while i < MAX_LOCALS fuel MAX_LOCALS {
        s_loc[i] = z;
        i = i + 1;
    }
    s_stop = 0;
    s_err = 0;
    if o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    s_block(op_body[o]);
    return s_stop;
}

// --- driver ---

fn tv_errors(st: u64) -> u64 {
    return tv_errors_d(ASM_MAX_DEPTH, st);
}

// tv_errors with a depth budget dep, which the call-depth trap bounds anyway.
@rec(ASM_MAX_DEPTH) fn tv_errors_d(dep: u64, st: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk = 0;
    while fk < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        if sk[st] == 0 {
            if tv_err_index(s_c[st], s_d[st]) == 0 {
                if tv_n_errs == MAX_STMTS {
                    fail(K_LIMIT, 0);
                }
                tv_err_s[tv_n_errs] = s_c[st];
                tv_err_e[tv_n_errs] = s_d[st];
                tv_n_errs = tv_n_errs + 1;
            }
        } else if sk[st] == 3 {
            tv_errors_d(dep - 1, s_c[st]);
            tv_errors_d(dep - 1, s_d[st]);
        }
        st = s_next[st];
        fk = fk + 1;
    }
    if st != NIL {
        fail(K_LIMIT, 0);
    }
    return 0;
}

fn tv_init() -> u64 {
    tv_n_errs = 0;
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        tv_errors(op_body[o]);
        o = o + 1;
    }
    tv_tot_paths = 0;
    tv_tot_cases = 0;
    return 0;
}

// The case's objects from the slot table; 0 when a slot is malformed.
fn tv_objects(o: u64) -> u64 {
    n_ob = 0;
    if o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    let ns = g_op_ns[o];
    tv_ns = ns;
    if ns > G_MAX_SLOTS {
        return 0;
    }
    let s = 0;
    while s < ns fuel G_MAX_SLOTS {
        let sl = tv_slot(o, s);
        let key = 0;
        if sl < G_MAP {
            if sl >= n_states {
                return 0;
            }
            key = sl * 65536 + NO_KEY * 256 + NO_KEY;
        } else {
            let v = sl - G_MAP;
            let st = v >> 20;
            let k0 = (v >> 10) & 1023;
            let k1 = v & 1023;
            if st >= n_states || k0 == NO_KEY || (k0 < NO_KEY && k0 >= tv_np) || (k1 < NO_KEY && k1 >= tv_np) {
                return 0;
            }
            let c0 = kref_cls(k0);
            let c1 = kref_cls(k1);
            if c0 == NIL || c1 == NIL {
                return 0;
            }
            key = st * 65536 + c0 * 256 + c1;
        }
        let i = 0;
        while i < n_ob && ob_key[i] != key fuel TV_OBJS {
            i = i + 1;
        }
        if i == n_ob {
            if n_ob == TV_OBJS || i >= TV_OBJS {
                fail(K_LIMIT, 0);
            }
            ob_key[i] = key;
            n_ob = n_ob + 1;
        }
        slot_ob[s] = i;
        s = s + 1;
    }
    return 1;
}

// One alias case: every path. 0 when validated.
fn tv_case(o: u64) -> u64 {
    if tv_objects(o) == 0 {
        tv_fail(TV_W_MEM, 0);
        return 1;
    }
    n_dv = 0;
    if o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    let off = g_op_off[o];
    let len = g_op_len[o];
    if off >= TV_BIG || len >= TV_BIG {
        fail(K_LIMIT, 0);
    }
    let end = off + len;
    let np = 0;
    while np < TV_MAX_PATHS fuel TV_MAX_PATHS {
        tv_reset_nodes();
        n_lit = 0;
        fi = 0;
        let mo = m_run(off, end);
        if mo == 2 || tv_why != 0 {
            return 1;
        }
        let so = s_run(o);
        if so == 3 || tv_why != 0 {
            return 1;
        }
        let tp = tv_paths;
        if tp >= TV_BIG {
            fail(K_LIMIT, 0);
        }
        tv_paths = tp + 1;
        if mo == 1 {
            if so != 2 {
                tv_fail(TV_W_OUTCOME, 0);
                return 1;
            }
        } else {
            if so == 2 || nd_k(m_rax) != N_C64 {
                tv_fail(TV_W_OUTCOME, 0);
                return 1;
            }
            let want = 0;
            if so == 1 {
                want = s_err;
                let i = 0;
                while i < n_ob fuel TV_OBJS {
                    s_cur[i] = node(N_INIT, i, 0, 0);
                    i = i + 1;
                }
            }
            if nd_a(m_rax) != want || want > tv_n_errs {
                tv_fail(TV_W_OUTCOME, 0);
                return 1;
            }
            let j = 0;
            let n4 = n_ob * 4;
            while j < n4 fuel TV_OB4 {
                if canon(om[j]) != limbof(s_cur[j / 4], j % 4) {
                    tv_fail(TV_W_STATE, 0);
                    return 1;
                }
                j = j + 1;
            }
        }
        // Next path: flip the last 0 decision.
        let q = 0;
        while q < TV_DV && n_dv > 0 && dv[n_dv - 1] == 1 fuel TV_DV {
            n_dv = n_dv - 1;
            q = q + 1;
        }
        if n_dv == 0 {
            return 0;
        }
        dv[n_dv - 1] = 1;
        np = np + 1;
    }
    fail(K_LIMIT, 0);
    tv_fail(TV_W_PATHS, 0);
    return 1;
}

// Slot s of op o's slot table (g_all_slot[g_op_s0[o] + s]).
fn tv_slot(o: u64, s: u64) -> u64 {
    if o >= MAX_OPS || s >= G_MAX_SLOTS {
        fail(K_LIMIT, 0);
    }
    let s0 = g_op_s0[o];
    if s0 >= G_ALL_SLOTS {
        fail(K_LIMIT, 0);
    }
    let x = s0 + s;
    if x >= G_ALL_SLOTS {
        fail(K_LIMIT, 0);
    }
    return g_all_slot[x];
}

fn tv_add_el(kind: u64, v: u64, ty: u64) -> u64 {
    let i = tv_np;
    while i < n_el fuel TV_ELS {
        if el_kind[i] == kind && el_v[i] == v {
            return 0;
        }
        i = i + 1;
    }
    if n_el == TV_ELS {
        exit(40);
    }
    el_kind[n_el] = kind;
    el_v[n_el] = v;
    el_ty[n_el] = ty;
    el_part[n_el] = 1;
    n_el = n_el + 1;
    return 0;
}

fn tv_key_el(k: u64) -> u64 {
    if k >= KEY_CELL && k < KEY_CELL + 1024 {
        tv_add_el(2, k - KEY_CELL, 3);
    } else if k >= KEY_CONST && k < KEY_CELL {
        tv_add_el(1, k - KEY_CONST, cn_ty[k - KEY_CONST]);
    }
    return 0;
}

// The op's key elements, from its parameters and its slots' keys.
fn tv_elements(o: u64) -> u64 {
    let np = tv_np;
    if np <= TV_ELS {
        n_el = np;
    } else {
        exit(40);
    }
    if np > MAX_PARAMS || o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    let i = 0;
    while i < np fuel MAX_PARAMS {
        el_kind[i] = 0;
        el_v[i] = i;
        el_ty[i] = tv_pty(i);
        el_part[i] = tv_pty(i) != 1;
        i = i + 1;
    }
    let s = 0;
    while s < g_op_ns[o] && s < G_MAX_SLOTS fuel G_MAX_SLOTS {
        let sl = tv_slot(o, s);
        if sl >= G_MAP {
            tv_key_el(((sl - G_MAP) >> 10) & 1023);
            tv_key_el((sl - G_MAP) & 1023);
        }
        s = s + 1;
    }
    return 0;
}

fn tv_cn_eq(a: u64, b: u64) -> u64 {
    if a >= MAX_CONSTS || b >= MAX_CONSTS {
        fail(K_LIMIT, 0);
    }
    let i = 0;
    while i < 4 fuel 4 {
        if limb[(CN_SLOT + a) * 4 + i] != limb[(CN_SLOT + b) * 4 + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Whether the alias case can happen: one type per class, constants equal
// exactly when their values are, cell keys of one cell equal.
fn tv_feasible() -> u64 {
    let i = 0;
    while i < n_el fuel TV_ELS {
        let j = i + 1;
        while j < n_el fuel TV_ELS {
            if el_part[i] && el_part[j] {
                let same = cls[i] == cls[j];
                if same && el_ty[i] != el_ty[j] {
                    return 0;
                }
                if el_kind[i] == 1 && el_kind[j] == 1 && same != tv_cn_eq(el_v[i], el_v[j]) {
                    return 0;
                }
                if el_kind[i] == 2 && el_kind[j] == 2 && (el_v[i] >> 3) == (el_v[j] >> 3) && cls[el_v[i] & 7] == cls[el_v[j] & 7] && !same {
                    return 0;
                }
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return 1;
}

// Validate op o for every alias case: 0 when validated, else 1 with tv_why.
fn tv_op(o: u64) -> u64 {
    tv_why = 0;
    tv_at = 0;
    tv_paths = 0;
    tv_cases = 0;
    if o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    tv_np = op_np[o];
    tv_p0 = op_p0[o];
    tv_elements(o);
    // Restricted growth strings over the partitioned elements; the others
    // get classes of their own.
    let i = 0;
    while i < n_el fuel TV_ELS {
        if el_part[i] {
            cls[i] = 0;
        } else {
            cls[i] = 200 + i;
        }
        i = i + 1;
    }
    let nc = 0;
    while nc < 100000000 fuel 100000000 {
        if tv_feasible() {
            let tc = tv_cases;
            if tc >= TV_BIG {
                fail(K_LIMIT, 0);
            }
            tv_cases = tc + 1;
            if tv_case(o) != 0 {
                return 1;
            }
        }
        // Next partition: the rightmost element that can grow.
        let j = n_el;
        let found = 0;
        let sj = 0;
        while sj < TV_ELS && j > 0 && !found fuel TV_ELS {
            j = j - 1;
            if el_part[j] {
                let mx = 0;
                let any = 0;
                let q = 0;
                while q < j fuel TV_ELS {
                    if el_part[q] {
                        any = 1;
                        if cls[q] + 1 > mx {
                            mx = cls[q] + 1;
                        }
                    }
                    q = q + 1;
                }
                let cj = cls[j];
                if any && cj < mx {
                    if cj >= 254 {
                        fail(K_LIMIT, 0);
                    }
                    cls[j] = cj + 1;
                    q = j + 1;
                    while q < n_el fuel TV_ELS {
                        if el_part[q] {
                            cls[q] = 0;
                        }
                        q = q + 1;
                    }
                    found = 1;
                }
            }
            sj = sj + 1;
        }
        if !found {
            let pa = tv_tot_paths;
            let pb = tv_paths;
            let ca = tv_tot_cases;
            let cb2 = tv_cases;
            if pa >= TV_BIG || pb >= TV_BIG || ca >= TV_BIG || cb2 >= TV_BIG {
                fail(K_LIMIT, 0);
            }
            tv_tot_paths = pa + pb;
            tv_tot_cases = ca + cb2;
            return 0;
        }
        nc = nc + 1;
    }
    fail(K_LIMIT, 0);
    return 1;
}
