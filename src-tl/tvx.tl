// tvx: translation validation of tl0c's x86-64 code, function by function.
// For a program P (the source tl0c read), its ELF and its symbol file (tlc
// build0 syms), tvx checks for each function f that the machine code at
// f's address computes what f's tl0 body computes, with no trust in gen.tl:
// it decodes the ELF's bytes itself (x86dec.tl plus the prefixes and
// immediates it reads), and reads only tl0c's front end (tokens, consts,
// structs, global addresses: tl0c/lex.tl, parse.tl) and the checker's
// proven sites (sf_pvs, tl0c/safety.tl), which is what the code may assume.
//
// Method (the retired src-tl/tv.tl's, for tl0): both sides run
// symbolically over hash-consed 64-bit terms: the arguments, the initial
// registers and memory, each call's or syscall's result and the memory
// after it are leaves. Sums are kept as linear forms (sorted atoms with
// coefficients mod 2^64, so lea, shl by a constant, sub and the source's
// a + b * 8 meet), division by a constant is recognized in its multiply
// form (Granlund and Montgomery's condition, checked), and every comparison
// is one atom (x == c, x < y unsigned, signed <, a + b carries, a * b
// carries), normalized so that the machine's cmp/jcc, setcc, add/jc,
// mul/jc, shr/jnz and shift-count checks and the source's checks meet in
// one atom. The machine runs first: each jcc on an atom not yet decided on
// the path forks (paths are enumerated depth first); then the source runs
// on the same path, and every predicate it needs must be decided by the
// path (a literal, or bounds the path's literals give: an elided bounds
// or overflow check), else, for a check the checker proved (sf_pvs), it is
// assumed and counted; else the function is unvalidated. Both must agree
// on the outcome: the return value and the memory (its store chain) at the
// return, the ordered calls (callee, arguments, memory) and syscalls, a
// trap (the code's ud2; only the calls before it are compared), an exit.
// A call the machine code does not make is the callee's body inlined on the
// source side. The recursion-depth guard (r10) is accepted where the path
// says the depth is at least 1000 deep and the calls before it agree. On a
// return the machine must have restored rsp, rbp, r10 and the registers
// tl0c's callers keep values in (rbx, r12-r15, r8, r9, r11).
//
// Anything the tool does not model (a loop, an instruction or intrinsic it
// does not know, a path or term budget) makes the function unvalidated, with
// a reason; a disagreement is a failure. Built after tl0c's files (it
// links tl0c's front end and checker) and sys.tl.

const VX_N = 1048576;
const VX_N1 = 1048575;
const VX_HT = 2097152;
const VX_HMASK = 2097151;
const VX_MAX = 18446744073709551615;
const VX_TOP = 9223372036854775808;

// Node kinds. Node 0 is no term (a budget ran out); node 1 the true atom.
const VK_CONST = 1;
const VK_ARG = 2;
const VK_REG0 = 3;
const VK_SP0 = 4;
const VK_D0 = 5;
const VK_MEM0 = 6;
const VK_MEMC = 7;
const VK_RES = 8;
const VK_LOAD = 9;
const VK_STORE = 10;
const VK_ADD = 11;
const VK_MUL = 13;
const VK_MULHI = 14;
const VK_UDIV = 15;
const VK_UREM = 16;
const VK_AND = 17;
const VK_OR = 18;
const VK_XOR = 19;
const VK_SHL = 20;
const VK_SHR = 21;
const VK_SAR = 22;
const VK_ROTL = 24;
const VK_BSWAP = 26;
const VK_VB = 27;
const VK_LO8 = 28;
const VK_UNK = 29;
const VK_TRUE = 30;
const VK_EQ = 31;
const VK_ULT = 32;
const VK_SLT = 33;
const VK_OVA = 34;
const VK_OVM = 35;

var vx_nk: [u64; VX_N];
var vx_na: [u64; VX_N];
var vx_nb: [u64; VX_N];
var vx_nc: [u64; VX_N];
var vx_nd: [u64; VX_N];
var vx_ht: [u64; VX_HT];
var vx_htg: [u64; VX_HT];
// Per node: 1 it mentions the entry stack pointer, 2 the entry depth (r10),
// 4 a machine-only leaf (an entry register, a clobbered one).
var vx_nf: [u64; VX_N];
var vx_gen: u64;
@capacity(VX_N1, drop) var vx_nn: u64;
// A term budget ran out (the function is unvalidated).
var vx_ovf: u64;

@total fn vx_k(t: u64) -> u64 {
    if t < VX_N {
        return vx_nk[t];
    }
    return 0;
}

@total fn vx_a(t: u64) -> u64 {
    if t < VX_N {
        return vx_na[t];
    }
    return 0;
}

@total fn vx_b(t: u64) -> u64 {
    if t < VX_N {
        return vx_nb[t];
    }
    return 0;
}

@total fn vx_cc(t: u64) -> u64 {
    if t < VX_N {
        return vx_nc[t];
    }
    return 0;
}

@total fn vx_dd(t: u64) -> u64 {
    if t < VX_N {
        return vx_nd[t];
    }
    return 0;
}

@total fn vx_f(t: u64) -> u64 {
    if t < VX_N {
        return vx_nf[t];
    }
    return 0;
}

// The flags of a node from its operands (the fields that are nodes).
@total fn vx_flags(k: u64, a: u64, b: u64, c: u64) -> u64 {
    if k == VK_SP0 {
        return 1;
    }
    if k == VK_D0 {
        return 2;
    }
    if k == VK_REG0 || k == VK_UNK {
        return 4;
    }
    if k == VK_CONST || k == VK_ARG || k == VK_MEM0 || k == VK_MEMC || k == VK_RES || k == VK_TRUE {
        return 0;
    }
    if k == VK_VB {
        return vx_f(a >> 1);
    }
    if k == VK_STORE {
        return vx_f(a) | vx_f(b) | vx_f(c);
    }
    if k == VK_LOAD {
        return vx_f(a) | vx_f(b);
    }
    return vx_f(a) | vx_f(b);
}

@total fn vx_hash(k: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let h = wmul(wadd(k, 0x9e3779b97f4a7c15), 0xff51afd7ed558ccd);
    h = wmul(wadd(h, a), 0xc4ceb9fe1a85ec53);
    h = wmul(wadd(h, b), 0x9e3779b97f4a7c15);
    h = wmul(wadd(h, c), 0xff51afd7ed558ccd);
    h = wmul(wadd(h, d), 0xc4ceb9fe1a85ec53);
    return (h >> 40) & VX_HMASK;
}

// The node (k, a, b, c, d), made once per function (0 when the table is
// full: vx_ovf).
@total fn vx_node(k: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let i = vx_hash(k, a, b, c, d);
    let q = 0;
    while q < VX_HT fuel VX_HT {
        if vx_htg[i] != vx_gen {
            let n = vx_nn;
            if n >= VX_N1 {
                vx_ovf = 1;
                return 0;
            }
            vx_nk[n] = k;
            vx_na[n] = a;
            vx_nb[n] = b;
            vx_nc[n] = c;
            vx_nd[n] = d;
            vx_nf[n] = vx_flags(k, a, b, c);
            vx_htg[i] = vx_gen;
            vx_ht[i] = n;
            vx_nn = n + 1;
            return n;
        }
        let n = vx_ht[i];
        if n < VX_N && vx_nk[n] == k && vx_na[n] == a && vx_nb[n] == b && vx_nc[n] == c && vx_nd[n] == d {
            return n;
        }
        i = (i + 1) & VX_HMASK;
        q = q + 1;
    }
    vx_ovf = 1;
    return 0;
}

// A fresh table for the next function: node 1 is the true atom.
@total fn vx_reset_nodes() -> u64 {
    vx_gen = wadd(vx_gen, 1);
    vx_nn = 1;
    vx_ovf = 0;
    vx_node(VK_TRUE, 0, 0, 0, 0);
    return 0;
}

@total fn vx_c(v: u64) -> u64 {
    return vx_node(VK_CONST, v, 0, 0, 0);
}

@total fn vx_isc(t: u64) -> u64 {
    return vx_k(t) == VK_CONST;
}

// ---- linear forms: sum of coefficient * atom plus a constant ----
const VX_LN = 48;
var vx_lt: [u64; VX_LN];
var vx_lc: [u64; VX_LN];
@capacity(VX_LN, drop) var vx_ln: u64;
var vx_lk: u64;

@total fn vx_lin_put(t: u64, coef: u64) -> u64 {
    if coef == 0 {
        return 0;
    }
    let i = 0;
    while i < vx_ln && i < VX_LN fuel VX_LN {
        if vx_lt[i] == t {
            vx_lc[i] = wadd(vx_lc[i], coef);
            return 0;
        }
        i = i + 1;
    }
    let n = vx_ln;
    if n >= VX_LN {
        vx_ovf = 1;
        return 0;
    }
    vx_lt[n] = t;
    vx_lc[n] = coef;
    vx_ln = n + 1;
    return 0;
}

// Adds coef * t to the form: a sum's summands, a constant, an atom times a
// constant; anything else is an atom.
@rec(64) fn vx_lin_add(dep: u64, t: u64, coef: u64) -> u64 {
    let k = vx_k(t);
    if k == VK_CONST {
        vx_lk = wadd(vx_lk, wmul(coef, vx_a(t)));
        return 0;
    }
    if dep == 0 {
        vx_ovf = 1;
        return 0;
    }
    if k == VK_ADD {
        vx_lin_add(dep - 1, vx_a(t), coef);
        vx_lin_add(dep - 1, vx_b(t), coef);
        return 0;
    }
    if k == VK_MUL && vx_isc(vx_b(t)) {
        vx_lin_add(dep - 1, vx_a(t), wmul(coef, vx_a(vx_b(t))));
        return 0;
    }
    vx_lin_put(t, coef);
    return 0;
}

// The canonical term of the form: summands by atom, merged, zero ones
// dropped; x - (x / d) * d is x % d.
@total fn vx_lin_build() -> u64 {
    let n = vx_ln;
    if n > VX_LN {
        n = VX_LN;
    }
    // x % d: x (an atom, or every summand of a sum x and its constant) with
    // 1 and UDIV(x, d) with -d
    let i = 0;
    while i < n && i < VX_LN fuel VX_LN {
        let q = vx_lt[i];
        if vx_k(q) == VK_UDIV && vx_isc(vx_b(q)) {
            let d = vx_a(vx_b(q));
            if vx_lc[i] == wsub(0, d) {
                let x = vx_a(q);
                if vx_k(x) == VK_ADD || (vx_k(x) == VK_MUL && vx_isc(vx_b(x))) {
                    if vx_lin_take(x, n) {
                        vx_lc[i] = 1;
                        vx_lt[i] = vx_node(VK_UREM, x, vx_b(q), 0, 0);
                    }
                } else {
                    let j = 0;
                    while j < n && j < VX_LN fuel VX_LN {
                        if vx_lt[j] == x && vx_lc[j] == 1 {
                            vx_lc[j] = 0;
                            vx_lc[i] = 1;
                            vx_lt[i] = vx_node(VK_UREM, x, vx_b(q), 0, 0);
                            break;
                        }
                        j = j + 1;
                    }
                }
            }
        }
        i = i + 1;
    }
    // sort by atom (insertion)
    i = 1;
    while i < n && i < VX_LN fuel VX_LN {
        let j = i;
        while j > 0 && j < VX_LN fuel VX_LN {
            let x = vx_lt[j - 1];
            let y = vx_lt[j];
            if x <= y {
                break;
            }
            vx_lt[j - 1] = y;
            vx_lt[j] = x;
            let c = vx_lc[j - 1];
            vx_lc[j - 1] = vx_lc[j];
            vx_lc[j] = c;
            j = j - 1;
        }
        i = i + 1;
    }
    // merge equal atoms
    i = 1;
    while i < n && i < VX_LN fuel VX_LN {
        if vx_lt[i] == vx_lt[i - 1] {
            vx_lc[i] = wadd(vx_lc[i], vx_lc[i - 1]);
            vx_lc[i - 1] = 0;
        }
        i = i + 1;
    }
    let r = 0;
    if vx_lk != 0 {
        r = vx_c(vx_lk);
    }
    i = n;
    while i > 0 && i <= VX_LN fuel VX_LN {
        i = i - 1;
        let c = vx_lc[i];
        if c != 0 {
            let s = vx_lt[i];
            if c != 1 {
                s = vx_node(VK_MUL, s, vx_c(c), 0, 0);
            }
            if r == 0 {
                r = s;
            } else {
                r = vx_node(VK_ADD, s, r, 0, 0);
            }
        }
    }
    if r == 0 {
        return vx_c(0);
    }
    return r;
}

// When the form (its first n summands and vx_lk) holds the sum x whole,
// every summand of x with its coefficient and x's constant: takes x out
// (1), else changes nothing (0). x's summands are atoms or atom * c.
@total fn vx_lin_take(x: u64, n: u64) -> u64 {
    if vx_lin_take1(x, n, 0) == 0 {
        return 0;
    }
    vx_lin_take1(x, n, 1);
    return 1;
}

// One pass of vx_lin_take: 0 checks, 1 takes.
@total fn vx_lin_take1(x: u64, n: u64, pass: u64) -> u64 {
    let s = x;
    let q = 0;
    while s != 0 && q < VX_LN fuel VX_LN {
        q = q + 1;
        let y = s;
        s = 0;
        if vx_k(y) == VK_ADD {
            s = vx_b(y);
            y = vx_a(y);
        }
        if vx_isc(y) {
            if pass == 1 {
                vx_lk = wsub(vx_lk, vx_a(y));
            }
        } else {
            let c = 1;
            let a = y;
            if vx_k(y) == VK_MUL && vx_isc(vx_b(y)) {
                c = vx_a(vx_b(y));
                a = vx_a(y);
            }
            let j = 0;
            let found = 0;
            while j < n && j < VX_LN fuel VX_LN {
                if vx_lt[j] == a && vx_lc[j] == c {
                    found = 1;
                    if pass == 1 {
                        vx_lc[j] = 0;
                    }
                    break;
                }
                j = j + 1;
            }
            if found == 0 {
                return 0;
            }
        }
    }
    return 1;
}

@total fn vx_lin_start() -> u64 {
    vx_ln = 0;
    vx_lk = 0;
    return 0;
}

fn vx_add(a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(a) && vx_isc(b) {
        return vx_c(wadd(vx_a(a), vx_a(b)));
    }
    vx_lin_start();
    vx_lin_add(64, a, 1);
    vx_lin_add(64, b, 1);
    return vx_lin_build();
}

fn vx_scale(a: u64, c: u64) -> u64 {
    if a == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(a) {
        return vx_c(wmul(vx_a(a), c));
    }
    vx_lin_start();
    vx_lin_add(64, a, c);
    return vx_lin_build();
}

fn vx_sub(a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(a) && vx_isc(b) {
        return vx_c(wsub(vx_a(a), vx_a(b)));
    }
    vx_lin_start();
    vx_lin_add(64, a, 1);
    vx_lin_add(64, b, VX_MAX);
    return vx_lin_build();
}

// A commutative node with its operands ordered.
@total fn vx_comm(k: u64, a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    if a > b {
        return vx_node(k, b, a, 0, 0);
    }
    return vx_node(k, a, b, 0, 0);
}

fn vx_mul(a: u64, b: u64) -> u64 {
    if vx_isc(b) {
        return vx_scale(a, vx_a(b));
    }
    if vx_isc(a) {
        return vx_scale(b, vx_a(a));
    }
    return vx_comm(VK_MUL, a, b);
}

// floor(2^64 (2^l - d) / d) + 1 for 2^(l - 1) < d < 2^l (tl0c's figure-4.1
// magic, as Granlund and Montgomery give it).
@total fn vx_m41(d: u64, l: u64) -> u64 {
    if l < 1 || l > 63 || d >= (1 << l) || d == 0 {
        return 0;
    }
    let r = wsub(1 << l, d);
    let q = 0;
    let i = 0;
    while i < 64 && r < d fuel 64 {
        r = r + r;
        q = wadd(q, q);
        if r >= d {
            r = r - d;
            q = q | 1;
        }
        i = i + 1;
    }
    return wadd(q, 1);
}

// The divisor d (2 < d < 2^63) for which floor(mulhi(x, m) / 2^s) =
// floor(x / d) for every x < 2^64, by Granlund and Montgomery's theorem 4.2
// (2^p <= m * d <= 2^p + 2^(p - 64), p = 64 + s); 0 when there is none.
@total fn vx_magic(m: u64, s: u64) -> u64 {
    if m < 2 || s > 62 {
        return 0;
    }
    let p = 64 + s;
    // q = floor(2^p / m), r the remainder, by long division over p + 1 bits
    let q = 0;
    let r = 0;
    let i = 0;
    while i <= p && i < 130 fuel 130 {
        let bit = 0;
        if i == 0 {
            bit = 1;
        }
        let top = r >> 63;
        r = wadd(wadd(r, r), bit);
        let qb = 0;
        if top != 0 || r >= m {
            r = wsub(r, m);
            qb = 1;
        }
        if q >= VX_TOP {
            return 0;
        }
        q = wadd(wadd(q, q), qb);
        i = i + 1;
    }
    let d = q;
    if r != 0 {
        d = wadd(q, 1);
    }
    if d < 3 || d >= VX_TOP {
        return 0;
    }
    // m * d - 2^p in [0, 2^s]
    let lo = wmul(m, d);
    let hi = mulhi(m, d);
    let ph = 1 << s;
    if hi != ph || lo > ph {
        return 0;
    }
    return d;
}

// (t + ((x - t) >> 1)) >> (l - 1), t = mulhi(x, m): x / d by Granlund and
// Montgomery's figure 4.1, for the d in (2^(l - 1), 2^l) whose magic is m
// (vx_m41, decreasing in d: found by bisection); 0 when y is not that.
fn vx_magic2(y: u64, s: u64) -> u64 {
    if vx_k(y) != VK_ADD || s > 62 {
        return 0;
    }
    let a = vx_a(y);
    let b = vx_b(y);
    let t = a;
    let h = b;
    if vx_k(a) != VK_MULHI {
        t = b;
        h = a;
    }
    if vx_k(t) != VK_MULHI || vx_k(h) != VK_SHR || vx_b(h) != vx_c(1) {
        return 0;
    }
    let x = vx_a(t);
    let mt = vx_b(t);
    if !vx_isc(mt) {
        x = vx_b(t);
        mt = vx_a(t);
    }
    if !vx_isc(mt) || vx_a(h) != vx_sub(x, t) {
        return 0;
    }
    let m = vx_a(mt);
    let l = s + 1;
    if l < 2 || l > 63 {
        return 0;
    }
    let lo = wadd(1 << (l - 1), 1);
    let hi = wsub(1 << l, 1);
    let i = 0;
    while lo < hi && i < 64 fuel 64 {
        let mid = wadd(lo, wsub(hi, lo) / 2);
        if vx_m41(mid, l) > m {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
        i = i + 1;
    }
    if lo < 3 || vx_m41(lo, l) != m {
        return 0;
    }
    return vx_node(VK_UDIV, x, vx_c(lo), 0, 0);
}

fn vx_udiv(x: u64, d: u64) -> u64 {
    if x == 0 || d == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(d) {
        let v = vx_a(d);
        if v == 1 {
            return x;
        }
        if v != 0 && (v & wsub(v, 1)) == 0 {
            let k = 0;
            while k < 63 && (v >> k) != 1 fuel 64 {
                k = k + 1;
            }
            return vx_shr(x, vx_c(k));
        }
        if v != 0 && vx_isc(x) {
            return vx_c(vx_a(x) / v);
        }
    }
    return vx_node(VK_UDIV, x, d, 0, 0);
}

fn vx_urem(x: u64, d: u64) -> u64 {
    if x == 0 || d == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(d) {
        let v = vx_a(d);
        if v == 1 {
            return vx_c(0);
        }
        if v != 0 && (v & wsub(v, 1)) == 0 {
            return vx_and(x, vx_c(wsub(v, 1)));
        }
        if v != 0 && vx_isc(x) {
            return vx_c(vx_a(x) % v);
        }
    }
    return vx_node(VK_UREM, x, d, 0, 0);
}

// The structural upper bound of t (no path facts).
@rec(8) fn vx_hi(dep: u64, t: u64) -> u64 {
    let k = vx_k(t);
    if k == VK_CONST {
        return vx_a(t);
    }
    if k == VK_LOAD && vx_cc(t) == 1 {
        return 255;
    }
    if k == VK_VB {
        return 1;
    }
    if dep == 0 {
        return VX_MAX;
    }
    if k == VK_AND {
        let x = vx_hi(dep - 1, vx_a(t));
        let y = vx_hi(dep - 1, vx_b(t));
        if x < y {
            return x;
        }
        return y;
    }
    if k == VK_UREM && vx_isc(vx_b(t)) {
        let c = vx_a(vx_b(t));
        let x = vx_hi(dep - 1, vx_a(t));
        if c != 0 && c - 1 < x {
            return c - 1;
        }
        return x;
    }
    if k == VK_UDIV && vx_isc(vx_b(t)) {
        let c = vx_a(vx_b(t));
        if c != 0 {
            return vx_hi(dep - 1, vx_a(t)) / c;
        }
    }
    if k == VK_SHR && vx_isc(vx_b(t)) {
        let c = vx_a(vx_b(t));
        if c < 64 {
            return vx_hi(dep - 1, vx_a(t)) >> c;
        }
    }
    if k == VK_OR || k == VK_XOR {
        let x = vx_hi(dep - 1, vx_a(t)) | vx_hi(dep - 1, vx_b(t));
        x = x | (x >> 1);
        x = x | (x >> 2);
        x = x | (x >> 4);
        x = x | (x >> 8);
        x = x | (x >> 16);
        x = x | (x >> 32);
        return x;
    }
    return VX_MAX;
}

fn vx_and(a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    let x = a;
    let y = b;
    if vx_isc(x) && !vx_isc(y) {
        x = b;
        y = a;
    }
    if vx_isc(y) {
        let m = vx_a(y);
        if vx_isc(x) {
            return vx_c(vx_a(x) & m);
        }
        if m == 0 {
            return vx_c(0);
        }
        if m == VX_MAX {
            return x;
        }
        // x & (2^n - 1) with x below 2^n
        if (m & wadd(m, 1)) == 0 && vx_hi(8, x) <= m {
            return x;
        }
        if vx_k(x) == VK_AND && vx_isc(vx_b(x)) {
            let m2 = vx_a(vx_b(x)) & m;
            let z = vx_a(x);
            if (m2 & wadd(m2, 1)) == 0 && vx_hi(8, z) <= m2 {
                return z;
            }
            return vx_node(VK_AND, z, vx_c(m2), 0, 0);
        }
        if vx_k(x) == VK_LO8 && m <= 255 {
            let v = vx_b(x);
            if vx_hi(8, v) <= m && (m & wadd(m, 1)) == 0 {
                return v;
            }
            return vx_node(VK_AND, v, y, 0, 0);
        }
        return vx_node(VK_AND, x, y, 0, 0);
    }
    if x == y {
        return x;
    }
    return vx_comm(VK_AND, x, y);
}

// (x << k) | (x >> (64 - k)), or with ^ or +: rotl(x, k) (0 when not).
fn vx_rotl_of(a: u64, b: u64) -> u64 {
    let m = a;
    let r = b;
    if vx_k(m) != VK_MUL {
        m = b;
        r = a;
    }
    if vx_k(m) != VK_MUL || vx_k(r) != VK_SHR || !vx_isc(vx_b(m)) || !vx_isc(vx_b(r)) {
        return 0;
    }
    let x = vx_a(m);
    if vx_a(r) != x {
        return 0;
    }
    let p = vx_a(vx_b(m));
    let c = vx_a(vx_b(r));
    if c == 0 || c >= 64 {
        return 0;
    }
    let k = 64 - c;
    if p != (1 << k) {
        return 0;
    }
    return vx_node(VK_ROTL, x, vx_c(k), 0, 0);
}

fn vx_or(a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    let rot = vx_rotl_of(a, b);
    if rot != 0 {
        return rot;
    }
    let x = a;
    let y = b;
    if vx_isc(x) && !vx_isc(y) {
        x = b;
        y = a;
    }
    if vx_isc(y) {
        if vx_isc(x) {
            return vx_c(vx_a(x) | vx_a(y));
        }
        if vx_a(y) == 0 {
            return x;
        }
        return vx_node(VK_OR, x, y, 0, 0);
    }
    if x == y {
        return x;
    }
    return vx_comm(VK_OR, x, y);
}

fn vx_xor(a: u64, b: u64) -> u64 {
    if a == 0 || b == 0 {
        vx_ovf = 1;
        return 0;
    }
    let rot = vx_rotl_of(a, b);
    if rot != 0 {
        return rot;
    }
    let x = a;
    let y = b;
    if vx_isc(x) && !vx_isc(y) {
        x = b;
        y = a;
    }
    if vx_isc(y) {
        let m = vx_a(y);
        if vx_isc(x) {
            return vx_c(vx_a(x) ^ m);
        }
        if m == 0 {
            return x;
        }
        if m == 1 && vx_k(x) == VK_VB {
            return vx_node(VK_VB, vx_a(x) ^ 1, 0, 0, 0);
        }
        if vx_k(x) == VK_XOR && vx_isc(vx_b(x)) {
            let m2 = vx_a(vx_b(x)) ^ m;
            if m2 == 0 {
                return vx_a(x);
            }
            return vx_node(VK_XOR, vx_a(x), vx_c(m2), 0, 0);
        }
        return vx_node(VK_XOR, x, y, 0, 0);
    }
    if x == y {
        return vx_c(0);
    }
    return vx_comm(VK_XOR, x, y);
}

// Shifts by a count k take k mod 64 (x86's); the source shifts only after
// its check that k < 64, where that is k itself.
fn vx_shl(x: u64, k: u64) -> u64 {
    if x == 0 || k == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(k) {
        return vx_scale(x, 1 << (vx_a(k) & 63));
    }
    return vx_node(VK_SHL, x, vx_and(k, vx_c(63)), 0, 0);
}

fn vx_sar(x: u64, k: u64) -> u64 {
    if x == 0 || k == 0 {
        vx_ovf = 1;
        return 0;
    }
    if vx_isc(k) {
        let c = vx_a(k) & 63;
        if c == 0 {
            return x;
        }
        if vx_isc(x) {
            return vx_c(sar(vx_a(x), c));
        }
        return vx_node(VK_SAR, x, vx_c(c), 0, 0);
    }
    return vx_node(VK_SAR, x, vx_and(k, vx_c(63)), 0, 0);
}

fn vx_shr(x: u64, k: u64) -> u64 {
    if x == 0 || k == 0 {
        vx_ovf = 1;
        return 0;
    }
    if !vx_isc(k) {
        return vx_node(VK_SHR, x, vx_and(k, vx_c(63)), 0, 0);
    }
    let c = vx_a(k) & 63;
    if c == 0 {
        return x;
    }
    if vx_isc(x) {
        return vx_c(vx_a(x) >> c);
    }
    let xk = vx_k(x);
    if xk == VK_SHR && vx_isc(vx_b(x)) {
        let c0 = vx_a(vx_b(x));
        if c0 < 64 {
            if c0 + c >= 64 {
                return vx_c(0);
            }
            return vx_node(VK_SHR, vx_a(x), vx_c(c0 + c), 0, 0);
        }
    }
    // (z << c) >> c: z's low 64 - c bits
    if xk == VK_MUL && vx_isc(vx_b(x)) && vx_a(vx_b(x)) == (1 << c) {
        return vx_and(vx_a(x), vx_c(wsub(1 << (64 - c), 1)));
    }
    if vx_hi(8, x) >> c == 0 {
        return vx_c(0);
    }
    // mulhi(z, m) >> s: z / d for the d of magic m
    if xk == VK_MULHI {
        let z = vx_a(x);
        let mt = vx_b(x);
        if vx_isc(z) {
            z = vx_b(x);
            mt = vx_a(x);
        }
        if vx_isc(mt) {
            let d = vx_magic(vx_a(mt), c);
            if d != 0 {
                return vx_node(VK_UDIV, z, vx_c(d), 0, 0);
            }
        }
    }
    let q = vx_magic2(x, c);
    if q != 0 {
        return q;
    }
    return vx_node(VK_SHR, x, k, 0, 0);
}

fn vx_mulhi(a: u64, b: u64) -> u64 {
    if vx_isc(a) && vx_isc(b) {
        return vx_c(mulhi(vx_a(a), vx_a(b)));
    }
    return vx_comm(VK_MULHI, a, b);
}

// ---- atoms and literals: lit = atom * 2 + 1 when negated ----
const VX_LT = 2;
const VX_LF = 3;

@total fn vx_lit(atom: u64) -> u64 {
    if atom == 0 || atom >= VX_N {
        vx_ovf = 1;
        return VX_LT;
    }
    return atom * 2;
}

// A comparison's 0/1 value.
fn vx_vb(l: u64) -> u64 {
    if l == VX_LT {
        return vx_c(1);
    }
    if l == VX_LF {
        return vx_c(0);
    }
    return vx_node(VK_VB, l, 0, 0, 0);
}

// The constant at the end of a linear form (0 when none).
@total fn vx_lin_const(t: u64) -> u64 {
    let x = t;
    let q = 0;
    while vx_k(x) == VK_ADD && q < VX_LN fuel VX_LN {
        x = vx_b(x);
        q = q + 1;
    }
    if vx_isc(x) {
        return vx_a(x);
    }
    return 0;
}

// One predicate, normalized: kind k (VK_EQ, VK_ULT, VK_SLT, VK_OVA x + y
// carries, VK_OVM x * y carries) on x and y, as a literal. Rewrites run in
// a loop: x == y as p == c (p the linear form x - y without its constant,
// its leading coefficient below 2^63), (z >> s) == 0 as z < 2^s,
// (u ^ v) == 0 as u == v, x < 1 as x == 0, c < y as !(y < c + 1), z < 0
// signed as !(z < 2^63), x + c carries as !(x < 2^64 - c), x + x as
// !(x < 2^63), x * c as !(x < floor((2^64 - 1) / c) + 1).
fn vx_pred(k0: u64, x0: u64, y0: u64) -> u64 {
    let k = k0;
    let x = x0;
    let y = y0;
    let neg = 0;
    let steps = 0;
    while steps < 16 fuel 16 {
        steps = steps + 1;
        if x == 0 || y == 0 {
            vx_ovf = 1;
            return VX_LT;
        }
        let xc = vx_isc(x);
        let yc = vx_isc(y);
        let xv = vx_a(x);
        let yv = vx_a(y);
        if k == VK_EQ {
            if x == y {
                return VX_LT ^ neg;
            }
            if xc && yc {
                if xv == yv {
                    return VX_LT ^ neg;
                }
                return VX_LF ^ neg;
            }
            if yc && yv == 0 && vx_k(x) == VK_XOR {
                y = vx_b(x);
                x = vx_a(x);
                continue;
            }
            let d = vx_sub(x, y);
            if vx_isc(d) {
                if vx_a(d) == 0 {
                    return VX_LT ^ neg;
                }
                return VX_LF ^ neg;
            }
            let k1 = vx_lin_const(d);
            let c = wsub(0, k1);
            let p = d;
            if k1 != 0 {
                p = vx_sub(d, vx_c(k1));
            }
            let lead = p;
            if vx_k(p) == VK_ADD {
                lead = vx_a(p);
            }
            if vx_k(lead) == VK_MUL && vx_isc(vx_b(lead)) && vx_a(vx_b(lead)) >= VX_TOP {
                p = vx_scale(p, VX_MAX);
                c = wsub(0, c);
            }
            if vx_k(p) == VK_VB {
                if c == 0 {
                    return vx_a(p) ^ 1 ^ neg;
                }
                if c == 1 {
                    return vx_a(p) ^ neg;
                }
                return VX_LF ^ neg;
            }
            if c > vx_hi(8, p) {
                return VX_LF ^ neg;
            }
            if c == 0 && vx_k(p) == VK_SHR && vx_isc(vx_b(p)) {
                let s = vx_a(vx_b(p));
                if s > 0 && s < 64 {
                    k = VK_ULT;
                    x = vx_a(p);
                    y = vx_c(1 << s);
                    continue;
                }
            }
            if c == 0 && vx_k(p) == VK_XOR {
                x = vx_a(p);
                y = vx_b(p);
                continue;
            }
            return vx_lit(vx_node(VK_EQ, p, vx_c(c), 0, 0)) ^ neg;
        }
        if k == VK_ULT {
            if x == y {
                return VX_LF ^ neg;
            }
            if xc && yc {
                if xv < yv {
                    return VX_LT ^ neg;
                }
                return VX_LF ^ neg;
            }
            if yc {
                if yv == 0 {
                    return VX_LF ^ neg;
                }
                if yv == 1 {
                    k = VK_EQ;
                    y = vx_c(0);
                    continue;
                }
                if vx_hi(8, x) < yv {
                    return VX_LT ^ neg;
                }
                return vx_lit(vx_node(VK_ULT, x, y, 0, 0)) ^ neg;
            }
            if xc {
                if xv == VX_MAX {
                    return VX_LF ^ neg;
                }
                neg = neg ^ 1;
                x = y;
                y = vx_c(xv + 1);
                continue;
            }
            return vx_lit(vx_node(VK_ULT, x, y, 0, 0)) ^ neg;
        }
        if k == VK_SLT {
            if x == y {
                return VX_LF ^ neg;
            }
            if xc && yc {
                if (xv ^ VX_TOP) < (yv ^ VX_TOP) {
                    return VX_LT ^ neg;
                }
                return VX_LF ^ neg;
            }
            if yc && yv == 0 {
                k = VK_ULT;
                y = vx_c(VX_TOP);
                neg = neg ^ 1;
                continue;
            }
            return vx_lit(vx_node(VK_SLT, x, y, 0, 0)) ^ neg;
        }
        if k == VK_OVA || k == VK_OVM {
            if xc && !yc {
                let t = x;
                x = y;
                y = t;
                continue;
            }
            if xc && yc {
                if k == VK_OVA {
                    if xv > VX_MAX - yv {
                        return VX_LT ^ neg;
                    }
                    return VX_LF ^ neg;
                }
                if mulhi(xv, yv) != 0 {
                    return VX_LT ^ neg;
                }
                return VX_LF ^ neg;
            }
            if yc {
                if k == VK_OVA {
                    if yv == 0 {
                        return VX_LF ^ neg;
                    }
                    k = VK_ULT;
                    y = vx_c(wsub(0, yv));
                    neg = neg ^ 1;
                    continue;
                }
                if yv <= 1 {
                    return VX_LF ^ neg;
                }
                k = VK_ULT;
                y = vx_c((VX_MAX / yv) + 1);
                neg = neg ^ 1;
                continue;
            }
            if k == VK_OVA && x == y {
                k = VK_ULT;
                y = vx_c(VX_TOP);
                neg = neg ^ 1;
                continue;
            }
            if x > y {
                return vx_lit(vx_node(k, y, x, 0, 0)) ^ neg;
            }
            return vx_lit(vx_node(k, x, y, 0, 0)) ^ neg;
        }
        vx_ovf = 1;
        return VX_LT;
    }
    vx_ovf = 1;
    return VX_LT;
}

fn vx_peq(x: u64, y: u64) -> u64 {
    return vx_pred(VK_EQ, x, y);
}

fn vx_pult(x: u64, y: u64) -> u64 {
    return vx_pred(VK_ULT, x, y);
}

// x <= y is !(y < x).
fn vx_pule(x: u64, y: u64) -> u64 {
    return vx_pred(VK_ULT, y, x) ^ 1;
}

fn vx_pslt(x: u64, y: u64) -> u64 {
    return vx_pred(VK_SLT, x, y);
}

fn vx_pova(x: u64, y: u64) -> u64 {
    return vx_pred(VK_OVA, x, y);
}

fn vx_povm(x: u64, y: u64) -> u64 {
    return vx_pred(VK_OVM, x, y);
}

// ---- the path: literals decided so far ----
const VX_LITS = 16384;
var vx_lst: [u64; VX_N];
var vx_lval: [u64; VX_N];
var vx_stamp: u64;
var vx_ll: [u64; VX_LITS];
@capacity(VX_LITS, drop) var vx_nll: u64;

@total fn vx_path_reset() -> u64 {
    vx_stamp = wadd(vx_stamp, 1);
    vx_nll = 0;
    return 0;
}

// Record literal l as true.
@total fn vx_assert(l: u64) -> u64 {
    let a = l >> 1;
    if a <= 1 || a >= VX_N {
        return 0;
    }
    vx_lst[a] = vx_stamp;
    vx_lval[a] = (l & 1) ^ 1;
    let n = vx_nll;
    if n >= VX_LITS {
        vx_ovf = 1;
        return 0;
    }
    vx_ll[n] = a;
    vx_nll = n + 1;
    return 0;
}

// Undo the literals recorded after the first n.
@total fn vx_unassert(n: u64) -> u64 {
    let i = vx_nll;
    if i > VX_LITS {
        i = VX_LITS;
    }
    while i > n && i > 0 fuel VX_LITS {
        i = i - 1;
        let a = vx_ll[i];
        if a < VX_N {
            vx_lst[a] = 0;
        }
    }
    if n < vx_nll {
        vx_nll = n;
    }
    return 0;
}

// Atom a's value on the path: 0 false, 1 true, 2 not decided.
@total fn vx_aval(a: u64) -> u64 {
    if a == 1 {
        return 1;
    }
    if a < VX_N && vx_lst[a] == vx_stamp {
        return vx_lval[a];
    }
    return 2;
}

// Bounds of a term from its shape and the path's literals: [vx_blo, vx_bhi].
var vx_blo: u64;
var vx_bhi: u64;

// A cache of vx_bnd per term: valid for the path's literals so far (the key
// is the path's stamp and literal count) at a depth at least the asked one.
var vx_bck: [u64; VX_N];
var vx_bcd: [u64; VX_N];
var vx_bcl: [u64; VX_N];
var vx_bch: [u64; VX_N];

@rec(12) fn vx_bnd(dep: u64, t: u64) -> u64 {
    let k = vx_k(t);
    if k == VK_CONST {
        vx_blo = vx_a(t);
        vx_bhi = vx_a(t);
        return 0;
    }
    if dep == 0 {
        vx_blo = 0;
        vx_bhi = vx_hi(8, t);
        return 0;
    }
    let key = wadd(wmul(vx_stamp, VX_LITS + 1), vx_nll);
    if t < VX_N && vx_bck[t] == key && vx_bcd[t] >= dep {
        vx_blo = vx_bcl[t];
        vx_bhi = vx_bch[t];
        return 0;
    }
    vx_bnd1(dep - 1, t);
    if t < VX_N {
        vx_bck[t] = key;
        vx_bcd[t] = dep;
        vx_bcl[t] = vx_blo;
        vx_bch[t] = vx_bhi;
    }
    return 0;
}

@rec(12) fn vx_bnd1(dep: u64, t: u64) -> u64 {
    let k = vx_k(t);
    let lo = 0;
    let hi = vx_hi(8, t);
    if dep == 0 {
        vx_blo = 0;
        vx_bhi = hi;
        return 0;
    }
    let bk = vx_b(t);
    let bc = vx_a(bk);
    if k == VK_AND && vx_isc(bk) {
        vx_bnd(dep - 1, vx_a(t));
        if vx_bhi < hi {
            hi = vx_bhi;
        }
    } else if k == VK_UDIV && vx_isc(bk) && bc != 0 {
        vx_bnd(dep - 1, vx_a(t));
        lo = vx_blo / bc;
        hi = vx_bhi / bc;
    } else if k == VK_SHR && vx_isc(bk) && bc < 64 {
        vx_bnd(dep - 1, vx_a(t));
        lo = vx_blo >> bc;
        hi = vx_bhi >> bc;
    } else if k == VK_UREM && vx_isc(bk) && bc != 0 {
        vx_bnd(dep - 1, vx_a(t));
        if vx_bhi < bc {
            lo = vx_blo;
            hi = vx_bhi;
        } else {
            hi = bc - 1;
        }
    } else if k == VK_ADD || (k == VK_MUL && vx_isc(bk)) {
        // sum of multiples of atoms plus a constant: the positive part in
        // [plo, phi], the negative part's magnitude in [nlo, nhi], with no
        // wrap anywhere
        let s = t;
        let plo = 0;
        let phi = 0;
        let nlo = 0;
        let nhi = 0;
        let ok = 1;
        let q = 0;
        while s != 0 && q < VX_LN fuel VX_LN {
            q = q + 1;
            let x = s;
            s = 0;
            if vx_k(x) == VK_ADD {
                s = vx_b(x);
                x = vx_a(x);
            }
            let m = 1;
            let y = x;
            let neg = 0;
            let a0 = 0;
            let a1 = 0;
            if vx_isc(x) {
                m = vx_a(x);
                a0 = 1;
                a1 = 1;
            } else {
                if vx_k(x) == VK_MUL && vx_isc(vx_b(x)) {
                    m = vx_a(vx_b(x));
                    y = vx_a(x);
                }
                vx_bnd(dep - 1, y);
                a0 = vx_blo;
                a1 = vx_bhi;
            }
            if m >= VX_TOP {
                m = wsub(0, m);
                neg = 1;
            }
            if mulhi(a1, m) != 0 {
                ok = 0;
                break;
            }
            let p0 = wmul(a0, m);
            let p1 = wmul(a1, m);
            if neg {
                if nlo > VX_MAX - p0 || nhi > VX_MAX - p1 {
                    ok = 0;
                    break;
                }
                nlo = nlo + p0;
                nhi = nhi + p1;
            } else {
                if plo > VX_MAX - p0 || phi > VX_MAX - p1 {
                    ok = 0;
                    break;
                }
                plo = plo + p0;
                phi = phi + p1;
            }
        }
        // the value is p - n for p in [plo, phi], n in [nlo, nhi]: no wrap
        // when plo >= nhi
        if ok && plo >= nhi && phi >= nlo {
            lo = plo - nhi;
            hi = phi - nlo;
        }
    }
    // the path's literals on t
    let i = 0;
    let n = vx_nll;
    while i < n && i < VX_LITS fuel VX_LITS {
        let a = vx_ll[i];
        i = i + 1;
        let ak = vx_k(a);
        if ak != VK_ULT && ak != VK_EQ {
            continue;
        }
        let x = vx_a(a);
        let y = vx_b(a);
        if x != t && y != t {
            continue;
        }
        let v = vx_aval(a);
        if v > 1 {
            continue;
        }
        if ak == VK_EQ {
            if x == t && vx_isc(y) {
                let c = vx_a(y);
                if v == 1 {
                    if c > lo {
                        lo = c;
                    }
                    if c < hi {
                        hi = c;
                    }
                } else if c == lo && lo < hi {
                    lo = lo + 1;
                } else if c == hi && hi > lo {
                    hi = hi - 1;
                }
            }
            continue;
        }
        if x == t {
            // t < y (v 1) or t >= y (v 0)
            vx_bnd(dep - 1, y);
            if v == 1 {
                if vx_bhi != 0 && vx_bhi - 1 < hi {
                    hi = vx_bhi - 1;
                }
            } else if vx_blo > lo {
                lo = vx_blo;
            }
        } else {
            // x < t (v 1) or x >= t (v 0)
            vx_bnd(dep - 1, x);
            if v == 1 {
                if vx_blo < VX_MAX && vx_blo + 1 > lo {
                    lo = vx_blo + 1;
                }
            } else if vx_bhi < hi {
                hi = vx_bhi;
            }
        }
    }
    vx_blo = lo;
    vx_bhi = hi;
    return 0;
}

// Literal l on the path: 0 false, 1 true, 2 not decided (from the literals
// recorded, then from bounds).
fn vx_decide(l: u64) -> u64 {
    let a = l >> 1;
    let neg = l & 1;
    let v = vx_aval(a);
    if v <= 1 {
        return v ^ neg;
    }
    let k = vx_k(a);
    let x = vx_a(a);
    let y = vx_b(a);
    vx_bnd(12, x);
    let xl = vx_blo;
    let xh = vx_bhi;
    vx_bnd(12, y);
    let yl = vx_blo;
    let yh = vx_bhi;
    v = 2;
    if k == VK_ULT {
        if xh < yl {
            v = 1;
        } else if xl >= yh {
            v = 0;
        }
    } else if k == VK_EQ {
        if xl == xh && yl == yh && xl == yl {
            v = 1;
        } else if xh < yl || yh < xl {
            v = 0;
        }
    } else if k == VK_OVA {
        if xh <= VX_MAX - yh {
            v = 0;
        } else if xl > VX_MAX - yl {
            v = 1;
        }
    } else if k == VK_OVM {
        if mulhi(xh, yh) == 0 {
            v = 0;
        } else if mulhi(xl, yl) != 0 {
            v = 1;
        }
    } else if k == VK_SLT {
        if xh < VX_TOP && yh < VX_TOP {
            if xh < yl {
                v = 1;
            } else if xl >= yh {
                v = 0;
            }
        }
    }
    if v > 1 {
        return 2;
    }
    return v ^ neg;
}


// ---- the program: the ELF's code, its functions ----
// The ELF is read into tl0c's own code buffer (asm_code, which x86dec.tl's
// xd_byte reads in a program that links tl0c/cost.tl): position q is the
// byte at virtual address ELF_TEXT_BASE + q.
var vx_code_end: u64;
var vx_xd: [u8; XD_SZ];
// Per function (tl0c's source order, fl_*): its code [vx_fs, vx_fe), 0
// when the symbol file has none.
var vx_fs: [u64; MAX_FN];
var vx_fe: [u64; MAX_FN];
// Functions by code position, for a call's target.
var vx_ord: [u64; MAX_FN];
@capacity(MAX_FN, fatal) var vx_nord: u64;
// Per symbol: a function that never returns (its body's first statements
// run exit or such a function unconditionally), + 1 once computed.
var vx_noret: [u8; SYM_CAP];

const VX_SYMS = 4194304;
var vx_sy: [u8; VX_SYMS];

@total fn vx_u64le(q: u64) -> u64 {
    if q >= ASM_CAP - 8 {
        return 0;
    }
    let v = 0;
    let i = 8;
    while i > 0 fuel 8 {
        i = i - 1;
        v = (v << 8) | asm_code[q + i];
    }
    return v;
}

// Loads the ELF at path: 1 when it is not tl0c's two-segment layout.
fn vx_load_elf(path: u64) -> u64 {
    let n = sys_read_file(path, bufaddr(asm_code), ASM_CAP);
    if n == U64_ALL || n >= ASM_CAP || n < 256 {
        return 1;
    }
    if asm_code[0] != 0x7f || asm_code[1] != 'E' || asm_code[2] != 'L' || asm_code[3] != 'F' {
        return 1;
    }
    // the first program header: file offset 0, vaddr ELF_TEXT_BASE, its size
    let ph = vx_u64le(32);
    if ph != 64 || vx_u64le(ph + 8) != 0 || vx_u64le(ph + 16) != ELF_TEXT_BASE {
        return 1;
    }
    let fsz = vx_u64le(ph + 32);
    if fsz > n {
        return 1;
    }
    vx_code_end = fsz;
    xd_set(bufaddr(vx_xd), XD_W_LIM, fsz);
    return 0;
}

@total fn vx_hexd(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return 99;
}

// Whether symbol s is spelled as the bytes vx_sy[a..b).
@total fn vx_sym_is(s: u64, a: u64, b: u64) -> u64 {
    if s >= SYM_CAP || b < a || b > VX_SYMS {
        return 0;
    }
    let n = sym_len[s];
    let st = sym_start[s];
    if n != b - a || st > POOL_CAP || n > POOL_CAP - st {
        return 0;
    }
    let i = 0;
    while i < n && i < POOL_CAP fuel POOL_CAP {
        let q = st + i;
        let r = a + i;
        if q >= POOL_CAP || r >= VX_SYMS {
            return 0;
        }
        if sym_pool[q] != vx_sy[r] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Reads the symbol file (tlc build0 syms of the same source): line k + 1
// is function k of tl0c's order, named as its symbol. 1 when it does not
// match the program.
fn vx_load_syms(path: u64) -> u64 {
    let n = sys_read_file(path, bufaddr(vx_sy), VX_SYMS);
    if n == U64_ALL || n >= VX_SYMS {
        return 1;
    }
    let i = 0;
    let line = 0;
    let steps = 0;
    while steps < VX_SYMS && i < n && i < VX_SYMS fuel VX_SYMS {
        steps = steps + 1;
        // "<16 hex digits> <name>\n"
        let a = 0;
        let j = i;
        let q = 0;
        while j < n && j < VX_SYMS && vx_sy[j] != ' ' && q < 17 fuel 17 {
            let d = vx_hexd(vx_sy[j]);
            if d > 15 {
                break;
            }
            a = (a << 4) | d;
            j = j + 1;
            q = q + 1;
        }
        if q != 16 || j >= n || j >= VX_SYMS || vx_sy[j] != ' ' {
            // a budget line ends the functions
            break;
        }
        let s0 = j + 1;
        let e = s0;
        while e < n && e < VX_SYMS && vx_sy[e] != 10 fuel VX_SYMS {
            e = e + 1;
        }
        if line >= 1 {
            let k = line - 1;
            if k >= n_fl || k >= MAX_FN {
                return 1;
            }
            let s = fl_sym[k];
            if !vx_sym_is(s, s0, e) || a < ELF_TEXT_BASE {
                return 1;
            }
            vx_fs[k] = a - ELF_TEXT_BASE;
        }
        line = wadd(line, 1);
        i = wadd(e, 1);
    }
    if line != n_fl + 1 {
        return 1;
    }
    // ends: the next start in code order; functions sorted by start
    let k = 0;
    vx_nord = 0;
    while k < n_fl && k < MAX_FN fuel MAX_FN {
        let m = vx_nord;
        if m >= MAX_FN {
            return 1;
        }
        // insertion from the end (tl0c emits in source order: usually last)
        let p = m;
        while p > 0 && p < MAX_FN fuel MAX_FN {
            let o = vx_ord[p - 1];
            if o >= MAX_FN || vx_fs[o] <= vx_fs[k] {
                break;
            }
            vx_ord[p] = o;
            p = p - 1;
        }
        if p < MAX_FN {
            vx_ord[p] = k;
        }
        vx_nord = m + 1;
        k = k + 1;
    }
    vx_first_fn = vx_code_end;
    if vx_nord > 0 && vx_ord[0] < MAX_FN {
        vx_first_fn = vx_fs[vx_ord[0]];
    }
    k = 0;
    while k < vx_nord && k < MAX_FN fuel MAX_FN {
        let o = vx_ord[k];
        let e = vx_code_end;
        if k + 1 < vx_nord && k + 1 < MAX_FN {
            let o2 = vx_ord[k + 1];
            if o2 < MAX_FN {
                e = vx_fs[o2];
            }
        }
        if o < MAX_FN {
            vx_fe[o] = e;
        }
        k = k + 1;
    }
    return 0;
}

// The function (tl0c's index) starting at position q, else MAX_FN.
@total fn vx_fn_at(q: u64) -> u64 {
    let lo = 0;
    let hi = vx_nord;
    if hi > MAX_FN {
        hi = MAX_FN;
    }
    let i = 0;
    while lo < hi && i < 64 fuel 64 {
        let mid = wadd(lo, wsub(hi, lo) / 2);
        if mid >= MAX_FN {
            return MAX_FN;
        }
        let o = vx_ord[mid];
        if o >= MAX_FN {
            return MAX_FN;
        }
        if vx_fs[o] < q {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
        i = i + 1;
    }
    if lo < vx_nord && lo < MAX_FN {
        let o = vx_ord[lo];
        if o < MAX_FN && vx_fs[o] == q {
            return o;
        }
    }
    return MAX_FN;
}

@total fn vx_byte(q: u64) -> u64 {
    if q < vx_code_end && q < ASM_CAP {
        return asm_code[q];
    }
    return 0;
}

// ---- why a function is unvalidated or fails ----
const VW_INSN = 1;
const VW_LOOP = 2;
const VW_FRAME = 3;
const VW_CALL = 4;
const VW_JUMP = 5;
const VW_BUDGET = 6;
const VW_PATHS = 7;
const VW_SRC = 8;
const VW_INTR = 9;
const VW_ELIDED = 10;
const VW_UNDECIDED = 11;
const VW_ABI = 12;
const VW_DEPTH = 13;
const VW_ATTR = 14;
const VW_NOCODE = 15;
const VW_EVENTS = 16;
const VW_ESCAPE = 17;
const VW_INLINE = 18;
const VW_NEQ = 19;
const VW_N = 20;
var vx_why: u64;
var vx_at: u64;
// vx_at is a token (a source stop), not a code position.
var vx_at_tok: u64;
// The opcode of an unknown instruction (wadd(wmul(map, 256), op)), for the report.
var vx_why_op: u64;

// Fails the path (the first reason sticks): 0 for the caller to return.
@total fn vx_stop(w: u64, at: u64) -> u64 {
    if vx_why == 0 {
        vx_why = w;
        vx_at = at;
    }
    return 0;
}

// ---- events: calls and syscalls, per side ----
const VX_EV = 2048;
const VE_CALL = 1;
const VE_SYS = 2;
// A call of a runtime routine before the first function (its position).
const VE_RT = 3;
// The routine each of mmap (0) and arena_alloc (1) calls, + 1: bound the
// first time a source intrinsic meets a machine call of a routine (one
// routine per intrinsic, two intrinsics never one routine).
var vx_rt_bind: [u64; 2];
// The first function's position: the runtime lies before it.
var vx_first_fn: u64;
const VX_EA = 16;
var vx_ek: [u64; VX_EV];
var vx_ef: [u64; VX_EV];
var vx_en: [u64; VX_EV];
var vx_em: [u64; VX_EV];
var vx_eat: [u64; VX_EV];
var vx_eg: [u64; VX_EV * VX_EA];
@capacity(VX_EV, drop) var vx_nev: u64;

// ---- the machine ----
const VX_FRB = 262144;
const VX_FRS = 32792;
var vx_r: [u64; 16];
var vx_fsl: [u64; VX_FRS];
var vx_fst: [u64; VX_FRS];
var vx_mem: u64;
// The flags: kind, operands, result.
const VF_NONE = 0;
const VF_SUB = 1;
const VF_ADD = 2;
const VF_LOGIC = 3;
const VF_ZR = 4;
const VF_MUL = 5;
var vx_fk: u64;
var vx_fa: u64;
var vx_fb: u64;
var vx_fr: u64;
// The function being validated: its index, symbol, parameters, code.
var vx_fi: u64;
var vx_fsym: u64;
var vx_np: u64;
var vx_c0: u64;
var vx_c1: u64;
// The path's visits per code byte (a loop revisits).
const VX_VIS = 1048576;
var vx_vis: [u64; VX_VIS];
var vx_visn: [u64; VX_VIS];
const VX_UNROLL = 260;
// Machine forks: the decisions of the path being run (depth first).
const VX_DV = 4096;
var vx_dv: [u64; VX_DV];
@capacity(VX_DV, drop) var vx_ndv: u64;
var vx_dvi: u64;
// Outcomes.
const VO_RET = 1;
const VO_TRAP = 2;
const VO_EXIT = 3;
const VO_ABORT = 4;
var vx_mret: u64;
var vx_mmem: u64;
var vx_steps: u64;

@total fn vx_reg(r: u64) -> u64 {
    if r < 16 {
        return vx_r[r];
    }
    return 0;
}

@total fn vx_setr(r: u64, v: u64) -> u64 {
    if r < 16 {
        vx_r[r] = v;
    }
    return 0;
}

// The path's branch on literal l: 1 taken, 0 not (a fork when undecided).
// A fork at an instruction the path ran more than VX_FORKV times (a loop
// whose iterations the path does not decide) stops the path: unrolling it
// is not a proof of every trip count.
const VX_FORKV = 2;
var vx_mvisit: u64;
// The instruction being run.
var vx_mpc: u64;
fn vx_mbranch(l: u64) -> u64 {
    let v = vx_decide(l);
    if v <= 1 {
        return v;
    }
    if vx_mvisit > VX_FORKV {
        vx_stop(VW_LOOP, vx_mpc);
        return 0;
    }
    let i = vx_dvi;
    let d = 0;
    if i < vx_ndv && i < VX_DV {
        d = vx_dv[i];
    } else {
        let n = vx_ndv;
        if n >= VX_DV {
            vx_ovf = 1;
            return 0;
        }
        vx_dv[n] = 0;
        vx_ndv = n + 1;
    }
    vx_dvi = wadd(i, 1);
    if d != 0 {
        vx_assert(l);
        return 1;
    }
    vx_assert(l ^ 1);
    return 0;
}

// The next decision vector: 0 when every path was run.
@total fn vx_next_path() -> u64 {
    let n = vx_ndv;
    if n > VX_DV {
        n = VX_DV;
    }
    while n > 0 && n <= VX_DV fuel VX_DV {
        if vx_dv[n - 1] == 0 {
            vx_dv[n - 1] = 1;
            vx_ndv = n;
            return 1;
        }
        n = n - 1;
    }
    vx_ndv = 0;
    return 0;
}

// Frame slot of the address a (SP0 + c, c a multiple of 8 in range), +1;
// 0 when a is no frame address.
@total fn vx_frame_slot(a: u64) -> u64 {
    let c = 0;
    if vx_k(a) == VK_SP0 {
        c = 0;
    } else if vx_k(a) == VK_ADD && vx_k(vx_a(a)) == VK_SP0 && vx_isc(vx_b(a)) {
        c = vx_a(vx_b(a));
    } else {
        return 0;
    }
    let o = wadd(c, VX_FRB);
    if (o & 7) != 0 || o >= VX_FRB + 8 * (VX_EA + 2) {
        return 0;
    }
    return o / 8 + 1;
}

// The load of size sz (1, 2, 8) at a through the store chain m: a store to
// the same address and size gives its value; one that cannot overlap (the
// same nonconstant part, the constant parts sz apart) is skipped.
fn vx_load(m: u64, a: u64, sz: u64) -> u64 {
    let k0 = vx_lin_const(a);
    let p0 = a;
    if k0 != 0 {
        p0 = vx_sub(a, vx_c(k0));
    }
    if vx_isc(a) {
        p0 = 0;
    }
    let x = m;
    let q = 0;
    while vx_k(x) == VK_STORE && q < 256 fuel 256 {
        q = q + 1;
        let b = vx_b(x);
        let bs = vx_dd(x);
        if b == a && bs == sz {
            let v = vx_cc(x);
            return v;
        }
        let k1 = vx_lin_const(b);
        let p1 = b;
        if k1 != 0 {
            p1 = vx_sub(b, vx_c(k1));
        }
        if vx_isc(b) {
            p1 = 0;
        }
        if p1 != p0 {
            break;
        }
        // [k0, k0 + sz) and [k1, k1 + bs) apart (no wrap near 2^64)
        if k0 >= VX_MAX - 64 || k1 >= VX_MAX - 64 {
            break;
        }
        if !(wadd(k0, sz) <= k1 || wadd(k1, bs) <= k0) {
            break;
        }
        x = vx_a(x);
    }
    return vx_node(VK_LOAD, x, a, sz, 0);
}

fn vx_store(m: u64, a: u64, v: u64, sz: u64) -> u64 {
    let w = v;
    if sz == 1 {
        w = vx_and(v, vx_c(255));
    } else if sz == 2 {
        w = vx_and(v, vx_c(65535));
    } else if sz == 4 {
        w = vx_and(v, vx_c(0xffffffff));
    }
    return vx_node(VK_STORE, m, a, w, sz);
}

// The machine's memory operand address of the decoded instruction at p of
// length l.
fn vx_ea(p: u64, l: u64) -> u64 {
    let xs = bufaddr(vx_xd);
    let base = xd_get(xs, XD_W_BASE);
    let idx = xd_get(xs, XD_W_IDX);
    let sc = xd_get(xs, XD_W_SCALE);
    let disp = xd_get(xs, XD_W_DISP);
    if base == XD_RIP {
        return vx_c(wadd(wadd(ELF_TEXT_BASE, wadd(p, l)), disp));
    }
    let a = vx_c(disp);
    if base < 16 {
        a = vx_add(vx_reg(base), a);
    }
    if idx < 16 {
        a = vx_add(a, vx_scale(vx_reg(idx), sc));
    }
    return a;
}

// A memory read of sz bytes at a: the frame's slot or the memory.
fn vx_mread(a: u64, sz: u64, at: u64) -> u64 {
    if (vx_f(a) & 1) == 0 {
        return vx_load(vx_mem, a, sz);
    }
    let s = vx_frame_slot(a);
    if s == 0 || (sz != 8 && sz != 4) {
        vx_stop(VW_FRAME, at);
        return 0;
    }
    let i = s - 1;
    if i >= VX_FRS {
        vx_stop(VW_FRAME, at);
        return 0;
    }
    if vx_fst[i] == vx_stamp {
        if sz == 4 {
            return vx_and(vx_fsl[i], vx_c(0xffffffff));
        }
        return vx_fsl[i];
    }
    // above the return address: a stack argument (more than three)
    if i >= VX_FRB / 8 + 1 {
        let j = i - VX_FRB / 8 - 1;
        if vx_np > 3 && j < vx_np {
            let v = vx_node(VK_ARG, wsub(wsub(vx_np, 1), j), 0, 0, 0);
            if sz == 4 {
                return vx_and(v, vx_c(0xffffffff));
            }
            return v;
        }
    }
    vx_stop(VW_FRAME, at);
    return 0;
}

fn vx_mwrite(a: u64, v: u64, sz: u64, at: u64) -> u64 {
    if (vx_f(a) & 1) == 0 {
        if (vx_f(v) & 3) != 0 {
            return vx_stop(VW_ESCAPE, at);
        }
        vx_mem = vx_store(vx_mem, a, v, sz);
        return 0;
    }
    let s = vx_frame_slot(a);
    if s == 0 || sz != 8 {
        return vx_stop(VW_FRAME, at);
    }
    // below the return address, or the function's own stack arguments
    // (a parameter tl0c keeps where the caller pushed it)
    if s - 1 >= VX_FRB / 8 {
        let j = wsub(s - 1, VX_FRB / 8 + 1);
        if s - 1 == VX_FRB / 8 || vx_np <= 3 || j >= vx_np {
            return vx_stop(VW_FRAME, at);
        }
    }
    let i = s - 1;
    if i >= VX_FRS {
        return vx_stop(VW_FRAME, at);
    }
    vx_fsl[i] = v;
    vx_fst[i] = vx_stamp;
    return 0;
}

@total fn vx_setfl(k: u64, a: u64, b: u64, r: u64) -> u64 {
    vx_fk = k;
    vx_fa = a;
    vx_fb = b;
    vx_fr = r;
    return 0;
}

// The literal condition code cc says of the flags; 0 when not modeled.
fn vx_cond(cc: u64) -> u64 {
    let k = vx_fk;
    let a = vx_fa;
    let b = vx_fb;
    let r = vx_fr;
    let base = cc & 14;
    let neg = cc & 1;
    let l = 0;
    if k == VF_SUB {
        if base == 2 {
            l = vx_pult(a, b);
        } else if base == 4 {
            l = vx_peq(a, b);
        } else if base == 6 {
            l = vx_pult(b, a) ^ 1;
        } else if base == 8 {
            l = vx_pslt(r, vx_c(0));
        } else if base == 12 {
            l = vx_pslt(a, b);
        } else if base == 14 {
            l = vx_pslt(b, a) ^ 1;
        } else {
            return 0;
        }
    } else if k == VF_ADD {
        if base == 2 {
            l = vx_pova(a, b);
        } else if base == 4 {
            l = vx_peq(r, vx_c(0));
        } else if base == 8 {
            l = vx_pslt(r, vx_c(0));
        } else {
            return 0;
        }
    } else if k == VF_LOGIC {
        if base == 0 || base == 2 {
            l = VX_LF;
        } else if base == 4 {
            l = vx_peq(r, vx_c(0));
        } else if base == 6 {
            l = vx_peq(r, vx_c(0));
        } else if base == 8 || base == 12 {
            l = vx_pslt(r, vx_c(0));
        } else {
            return 0;
        }
    } else if k == VF_ZR {
        if base == 4 {
            l = vx_peq(r, vx_c(0));
        } else {
            return 0;
        }
    } else if k == VF_MUL {
        if base == 0 || base == 2 {
            l = vx_povm(a, b);
        } else {
            return 0;
        }
    } else {
        return 0;
    }
    return l ^ neg;
}

// Whether the instruction at q is ud2 (tl0c's trap).
@total fn vx_is_ud2(q: u64) -> u64 {
    return vx_byte(q) == 0x0f && vx_byte(wadd(q, 1)) == 0x0b;
}

// Record an event on the machine side: kind, callee or 0, argument count;
// its arguments are set by the caller with vx_earg. The index, or VX_EV.
@total fn vx_event(k: u64, f: u64, n: u64, at: u64) -> u64 {
    let e = vx_nev;
    if e >= VX_EV || n > VX_EA {
        vx_ovf = 1;
        return VX_EV;
    }
    vx_ek[e] = k;
    vx_ef[e] = f;
    vx_en[e] = n;
    vx_em[e] = vx_mem;
    vx_eat[e] = at;
    vx_nev = e + 1;
    return e;
}

@total fn vx_earg(e: u64, j: u64, v: u64) -> u64 {
    if e < VX_EV && j < VX_EA {
        vx_eg[e * VX_EA + j] = v;
    }
    return 0;
}

@total fn vx_eget(e: u64, j: u64) -> u64 {
    if e < VX_EV && j < VX_EA {
        return vx_eg[e * VX_EA + j];
    }
    return 0;
}

// The ALU operation o (x86's 0 add, 1 or, 4 and, 5 sub, 6 xor, 7 cmp) of
// width 64 (w 1) or 32 on x and y: the result (cmp's is the difference,
// not written), with the flags.
fn vx_alu(o: u64, x: u64, y: u64, w: u64) -> u64 {
    let r = 0;
    if o == 0 {
        r = vx_add(x, y);
        vx_setfl(VF_ADD, x, y, r);
    } else if o == 1 {
        r = vx_or(x, y);
        vx_setfl(VF_LOGIC, 0, 0, r);
    } else if o == 4 {
        r = vx_and(x, y);
        vx_setfl(VF_LOGIC, 0, 0, r);
    } else if o == 5 || o == 7 {
        r = vx_sub(x, y);
        vx_setfl(VF_SUB, x, y, r);
    } else if o == 6 {
        r = vx_xor(x, y);
        vx_setfl(VF_LOGIC, 0, 0, r);
    } else {
        return 0;
    }
    if w == 0 {
        r = vx_and(r, vx_c(0xffffffff));
        if vx_fk == VF_LOGIC {
            vx_fr = r;
        } else {
            vx_setfl(VF_NONE, 0, 0, 0);
        }
    }
    return r;
}

// A value of width w (1: 64 bits, 0: 32) written to a register.
fn vx_wide(v: u64, w: u64) -> u64 {
    if w == 0 {
        return vx_and(v, vx_c(0xffffffff));
    }
    return v;
}

// An 8-bit register operand r (with a REX prefix, any; without, al..bl).
@total fn vx_r8ok(r: u64, rex: u64) -> u64 {
    return r < 4 || (rex != 0 && r < 16);
}

// Runs the machine code of the function from its start to an outcome along
// the decision vector, recording events.
fn vx_mrun() -> u64 {
    let xs = bufaddr(vx_xd);
    let pc = vx_c0;
    let steps = 0;
    while steps < 200000 fuel 200000 {
        steps = steps + 1;
        vx_steps = wadd(vx_steps, 1);
        if vx_ovf != 0 {
            vx_stop(VW_BUDGET, pc);
            return VO_ABORT;
        }
        if vx_why != 0 {
            return VO_ABORT;
        }
        if pc < vx_c0 || pc >= vx_c1 {
            vx_stop(VW_JUMP, pc);
            return VO_ABORT;
        }
        let vo = pc - vx_c0;
        if vo >= VX_VIS {
            vx_stop(VW_BUDGET, pc);
            return VO_ABORT;
        }
        // a loop runs unrolled, each instruction at most VX_UNROLL times a
        // path (every path is still run: a loop whose trip count the path
        // does not decide forks until it passes the bound, unvalidated)
        if vx_vis[vo] == vx_stamp {
            let c = vx_visn[vo];
            if c >= VX_UNROLL {
                vx_stop(VW_LOOP, pc);
                return VO_ABORT;
            }
            vx_visn[vo] = c + 1;
            vx_mvisit = c + 1;
        } else {
            vx_vis[vo] = vx_stamp;
            vx_visn[vo] = 1;
            vx_mvisit = 1;
        }
        vx_mpc = pc;
        let l = xd_dec(xs, pc);
        if l == 0 || l > 15 {
            vx_stop(VW_INSN, pc);
            return VO_ABORT;
        }
        let nx = wadd(pc, l);
        // prefixes: 66, f2, f3 and a REX
        let q = pc;
        let o16 = 0;
        let rep = 0;
        let pf = 0;
        while pf < 4 fuel 4 {
            let b = vx_byte(q);
            if b == 0x66 {
                o16 = 1;
            } else if b == 0xf2 || b == 0xf3 {
                rep = 1;
            } else {
                break;
            }
            q = wadd(q, 1);
            pf = pf + 1;
        }
        let rex = 0;
        let b0 = vx_byte(q);
        // another legacy prefix (address size, segment, lock) is not
        // modeled: the operand would not be what is read here
        if b0 == 0x67 || b0 == 0xf0 || b0 == 0x2e || b0 == 0x36 || b0 == 0x3e || b0 == 0x26 || b0 == 0x64 || b0 == 0x65 {
            vx_why_op = b0;
            vx_stop(VW_INSN, pc);
            return VO_ABORT;
        }
        if b0 >= 0x40 && b0 <= 0x4f {
            rex = b0;
        }
        let w = (rex >> 3) & 1;
        let map = xd_get(xs, XD_W_MAP);
        let op = xd_get(xs, XD_W_OP);
        let mem = xd_get(xs, XD_W_MEM);
        let reg = xd_get(xs, XD_W_REGX);
        let rm = xd_get(xs, XD_W_RM3);
        let ext = xd_get(xs, XD_W_REG);
        let vex = xd_get(xs, XD_W_VEX);
        if vex != 0 || (o16 != 0 && !(map == 1 && (op == 0x1f || op == 0xb7))) || (rep != 0 && !(map == 0 && op == 0x90)) {
            vx_why_op = wadd(wmul(map, 256), op);
            vx_stop(VW_INSN, pc);
            return VO_ABORT;
        }
        // the r/m operand: a register's value or memory's
        let ea = 0;
        if mem != 0 {
            ea = vx_ea(pc, l);
        }
        let done = 0;
        if map == 0 {
            if op < 0x40 && (op & 7) <= 5 && (op & 7) != 0 && (op & 7) != 2 && (op & 7) != 4 && ((op >> 3) != 2) && ((op >> 3) != 3) {
                // ALU r/m, r (1); r, r/m (3); rax, imm32 (5)
                let o = op >> 3;
                let f = op & 7;
                let x = 0;
                let y = 0;
                if f == 1 {
                    if mem != 0 {
                        x = vx_mread(ea, 8, pc);
                    } else {
                        x = vx_reg(rm);
                    }
                    y = vx_reg(reg);
                } else if f == 3 {
                    x = vx_reg(reg);
                    if mem != 0 {
                        y = vx_mread(ea, 8, pc);
                    } else {
                        y = vx_reg(rm);
                    }
                } else {
                    x = vx_reg(0);
                    let iv = vx_u32s(wsub(nx, 4));
                    if w == 0 {
                        iv = iv & 0xffffffff;
                    }
                    y = vx_c(iv);
                }
                if w == 0 && mem != 0 {
                    vx_why_op = op;
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                if w == 0 {
                    x = vx_and(x, vx_c(0xffffffff));
                    y = vx_and(y, vx_c(0xffffffff));
                }
                let r = 0;
                if o == 6 && f != 5 && x == y && (mem == 0) && rm == reg {
                    // xor r, r
                    r = vx_c(0);
                    vx_setfl(VF_LOGIC, 0, 0, r);
                } else {
                    r = vx_alu(o, x, y, w);
                }
                if o != 7 {
                    if f == 1 && mem != 0 {
                        vx_mwrite(ea, r, 8, pc);
                    } else if f == 1 {
                        vx_setr(rm, r);
                    } else if f == 3 {
                        vx_setr(reg, r);
                    } else {
                        vx_setr(0, r);
                    }
                }
                done = 1;
            } else if op >= 0x50 && op <= 0x57 {
                let r = (op & 7) | ((rex & 1) << 3);
                let sp = vx_add(vx_reg(4), vx_c(wsub(0, 8)));
                vx_mwrite(sp, vx_reg(r), 8, pc);
                vx_setr(4, sp);
                done = 1;
            } else if op == 0x68 || op == 0x6a || (op == 0xff && ext == 6 && w == 0) {
                // push imm32 / imm8 (sign-extended), push r/m64
                let v = 0;
                if op == 0x68 {
                    v = vx_c(vx_u32s(wsub(nx, 4)));
                } else if op == 0x6a {
                    v = vx_c(xd_sext(vx_byte(wsub(nx, 1)), 8));
                } else if mem != 0 {
                    v = vx_mread(ea, 8, pc);
                } else {
                    v = vx_reg(rm);
                }
                let sp = vx_add(vx_reg(4), vx_c(wsub(0, 8)));
                vx_mwrite(sp, v, 8, pc);
                vx_setr(4, sp);
                done = 1;
            } else if op >= 0x58 && op <= 0x5f {
                let r = (op & 7) | ((rex & 1) << 3);
                let sp = vx_reg(4);
                let v = vx_mread(sp, 8, pc);
                vx_setr(4, vx_add(sp, vx_c(8)));
                vx_setr(r, v);
                done = 1;
            } else if (op == 0x69 || op == 0x6b) && w != 0 {
                let x = 0;
                if mem != 0 {
                    x = vx_mread(ea, 8, pc);
                } else {
                    x = vx_reg(rm);
                }
                let iv = 0;
                if op == 0x69 {
                    iv = vx_u32s(wsub(nx, 4));
                } else {
                    iv = xd_sext(vx_byte(wsub(nx, 1)), 8);
                }
                vx_setr(reg, vx_mul(x, vx_c(iv)));
                vx_setfl(VF_NONE, 0, 0, 0);
                done = 1;
            } else if op >= 0x70 && op <= 0x7f {
                let lit = vx_cond(op & 15);
                if lit == 0 {
                    vx_why_op = op;
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                if vx_mbranch(lit) {
                    nx = xd_get(xs, XD_W_TGT);
                }
                done = 1;
            } else if (op == 0x81 || op == 0x83) && (ext != 2 && ext != 3) {
                let x = 0;
                if mem != 0 {
                    if w == 0 {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                    x = vx_mread(ea, 8, pc);
                } else {
                    x = vx_reg(rm);
                }
                let iv = 0;
                if op == 0x81 {
                    iv = vx_u32s(wsub(nx, 4));
                } else {
                    iv = xd_sext(vx_byte(wsub(nx, 1)), 8);
                }
                if w == 0 {
                    x = vx_and(x, vx_c(0xffffffff));
                    iv = iv & 0xffffffff;
                }
                let r = vx_alu(ext, x, vx_c(iv), w);
                if ext != 7 {
                    if mem != 0 {
                        vx_mwrite(ea, r, 8, pc);
                    } else {
                        vx_setr(rm, r);
                    }
                }
                done = 1;
            } else if op == 0x85 || (op == 0xa9) || (op == 0x84 && mem == 0) {
                let x = 0;
                let y = 0;
                if op == 0xa9 {
                    x = vx_reg(0);
                    y = vx_c(vx_u32s(wsub(nx, 4)));
                } else {
                    if mem != 0 {
                        x = vx_mread(ea, 8, pc);
                    } else {
                        x = vx_reg(rm);
                    }
                    y = vx_reg(reg);
                }
                let r = vx_and(x, y);
                if op == 0x84 {
                    if !vx_r8ok(rm, rex) || !vx_r8ok(reg, rex) {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                    r = vx_and(r, vx_c(255));
                } else if w == 0 {
                    r = vx_and(r, vx_c(0xffffffff));
                }
                vx_setfl(VF_LOGIC, 0, 0, r);
                done = 1;
            } else if op == 0x88 {
                if !vx_r8ok(reg, rex) {
                    vx_why_op = op;
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                let v = vx_and(vx_reg(reg), vx_c(255));
                if mem != 0 {
                    vx_mwrite(ea, v, 1, pc);
                } else if vx_r8ok(rm, rex) {
                    vx_setr(rm, vx_node(VK_LO8, vx_reg(rm), v, 0, 0));
                } else {
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                done = 1;
            } else if op == 0x89 {
                let v = vx_wide(vx_reg(reg), w);
                if mem != 0 {
                    if w == 0 {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                    vx_mwrite(ea, v, 8, pc);
                } else {
                    vx_setr(rm, v);
                }
                done = 1;
            } else if op == 0x8b {
                let v = 0;
                if mem != 0 {
                    if w == 0 {
                        // mov r32, m32: the low half, zero-extended
                        v = vx_mread(ea, 4, pc);
                    } else {
                        v = vx_mread(ea, 8, pc);
                    }
                } else {
                    v = vx_wide(vx_reg(rm), w);
                }
                vx_setr(reg, v);
                done = 1;
            } else if op == 0x8d && mem != 0 {
                vx_setr(reg, vx_wide(ea, w));
                done = 1;
            } else if op == 0x90 {
                done = 1;
            } else if op >= 0xb8 && op <= 0xbf {
                let r = (op & 7) | ((rex & 1) << 3);
                if w != 0 {
                    vx_setr(r, vx_c(vx_u64le(wsub(nx, 8))));
                } else {
                    vx_setr(r, vx_c(vx_u32s(wsub(nx, 4)) & 0xffffffff));
                }
                done = 1;
            } else if (op == 0xc1 || op == 0xd1 || op == 0xd3) && mem == 0 && w != 0 {
                let x = vx_reg(rm);
                let cnt = 0;
                if op == 0xc1 {
                    cnt = vx_c(vx_byte(wsub(nx, 1)) & 63);
                } else if op == 0xd1 {
                    cnt = vx_c(1);
                } else {
                    cnt = vx_and(vx_reg(1), vx_c(63));
                }
                let r = 0;
                if ext == 4 {
                    r = vx_shl(x, cnt);
                } else if ext == 5 {
                    r = vx_shr(x, cnt);
                } else if ext == 7 {
                    r = vx_sar(x, cnt);
                } else if ext == 0 || ext == 1 {
                    // rol, ror: ror k is rol 64 - k
                    if vx_isc(cnt) {
                        let k = vx_a(cnt);
                        if ext == 1 {
                            k = wsub(64, k) & 63;
                        }
                        if k == 0 {
                            r = x;
                        } else if vx_isc(x) {
                            r = vx_c(rotl(vx_a(x), k & 63));
                        } else {
                            r = vx_node(VK_ROTL, x, vx_c(k), 0, 0);
                        }
                    } else {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                } else {
                    vx_why_op = op;
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                vx_setr(rm, r);
                if vx_isc(cnt) && vx_a(cnt) != 0 {
                    vx_setfl(VF_ZR, 0, 0, r);
                } else {
                    vx_setfl(VF_NONE, 0, 0, 0);
                }
                done = 1;
            } else if op == 0xc3 {
                return vx_mret_check(pc);
            } else if op == 0xc7 && ext == 0 {
                let iv = vx_u32s(wsub(nx, 4));
                if mem != 0 {
                    if w == 0 {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                    vx_mwrite(ea, vx_c(iv), 8, pc);
                } else if w != 0 {
                    vx_setr(rm, vx_c(iv));
                } else {
                    vx_setr(rm, vx_c(iv & 0xffffffff));
                }
                done = 1;
            } else if op == 0xc6 && ext == 0 && mem != 0 {
                vx_mwrite(ea, vx_c(vx_byte(wsub(nx, 1))), 1, pc);
                done = 1;
            } else if op == 0xe8 {
                let t = xd_get(xs, XD_W_TGT);
                let o = vx_mcall(t, pc);
                if o != 0 {
                    return o;
                }
                done = 1;
            } else if op == 0xe9 || op == 0xeb {
                nx = xd_get(xs, XD_W_TGT);
                done = 1;
            } else if op == 0xf7 && w != 0 {
                let x = 0;
                if mem != 0 {
                    x = vx_mread(ea, 8, pc);
                } else {
                    x = vx_reg(rm);
                }
                if ext == 0 {
                    vx_setfl(VF_LOGIC, 0, 0, vx_and(x, vx_c(vx_u32s(wsub(nx, 4)))));
                    done = 1;
                } else if ext == 2 && mem == 0 {
                    vx_setr(rm, vx_xor(x, vx_c(VX_MAX)));
                    done = 1;
                } else if ext == 3 && mem == 0 {
                    vx_setr(rm, vx_scale(x, VX_MAX));
                    vx_setfl(VF_NONE, 0, 0, 0);
                    done = 1;
                } else if ext == 4 {
                    // rdx:rax = rax * x
                    let a = vx_reg(0);
                    vx_setr(0, vx_mul(a, x));
                    vx_setr(2, vx_mulhi(a, x));
                    vx_setfl(VF_MUL, a, x, 0);
                    done = 1;
                } else if ext == 6 {
                    // rdx:rax / x: with rdx 0, a 64-bit division (#DE on 0)
                    if vx_reg(2) != vx_c(0) {
                        vx_why_op = op;
                        vx_stop(VW_INSN, pc);
                        return VO_ABORT;
                    }
                    let lz = vx_peq(x, vx_c(0));
                    if vx_mbranch(lz) {
                        return VO_TRAP;
                    }
                    let a = vx_reg(0);
                    vx_setr(0, vx_udiv(a, x));
                    vx_setr(2, vx_urem(a, x));
                    vx_setfl(VF_NONE, 0, 0, 0);
                    done = 1;
                }
            } else if op == 0xff && (ext == 0 || ext == 1) && mem == 0 {
                let x = vx_reg(rm);
                let r = 0;
                if ext == 0 {
                    r = vx_add(x, vx_c(1));
                } else {
                    r = vx_add(x, vx_c(VX_MAX));
                }
                r = vx_wide(r, w);
                vx_setr(rm, r);
                vx_setfl(VF_ZR, 0, 0, r);
                done = 1;
            }
        } else if map == 1 {
            if op == 0x05 {
                let o = vx_msys(pc);
                if o != 0 {
                    return o;
                }
                done = 1;
            } else if op == 0x0b {
                return VO_TRAP;
            } else if op == 0x1f || op == 0x18 {
                done = 1;
            } else if op >= 0x80 && op <= 0x8f {
                let lit = vx_cond(op & 15);
                if lit == 0 {
                    vx_why_op = wadd(256, op);
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                if vx_mbranch(lit) {
                    nx = xd_get(xs, XD_W_TGT);
                }
                done = 1;
            } else if op >= 0x90 && op <= 0x9f && mem == 0 && vx_r8ok(rm, rex) {
                let lit = vx_cond(op & 15);
                if lit == 0 {
                    vx_why_op = wadd(256, op);
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                vx_setr(rm, vx_node(VK_LO8, vx_reg(rm), vx_vb(lit), 0, 0));
                done = 1;
            } else if op >= 0x40 && op <= 0x4f && w != 0 {
                let lit = vx_cond(op & 15);
                if lit == 0 {
                    vx_why_op = wadd(256, op);
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                let x = 0;
                if mem != 0 {
                    x = vx_mread(ea, 8, pc);
                } else {
                    x = vx_reg(rm);
                }
                if vx_mbranch(lit) {
                    vx_setr(reg, x);
                }
                done = 1;
            } else if op == 0xaf && w != 0 {
                let x = 0;
                if mem != 0 {
                    x = vx_mread(ea, 8, pc);
                } else {
                    x = vx_reg(rm);
                }
                vx_setr(reg, vx_mul(vx_reg(reg), x));
                vx_setfl(VF_NONE, 0, 0, 0);
                done = 1;
            } else if op == 0xb6 || op == 0xb7 {
                let sz = 1;
                let m = 255;
                if op == 0xb7 {
                    sz = 2;
                    m = 65535;
                }
                let v = 0;
                if mem != 0 {
                    v = vx_mread(ea, sz, pc);
                } else if op == 0xb6 && vx_r8ok(rm, rex) {
                    v = vx_and(vx_reg(rm), vx_c(m));
                } else {
                    vx_why_op = wadd(256, op);
                    vx_stop(VW_INSN, pc);
                    return VO_ABORT;
                }
                vx_setr(reg, v);
                done = 1;
            } else if op >= 0xc8 && op <= 0xcf && w != 0 {
                let r = (op & 7) | ((rex & 1) << 3);
                let x = vx_reg(r);
                if vx_isc(x) {
                    vx_setr(r, vx_c(bswap(vx_a(x))));
                } else {
                    vx_setr(r, vx_node(VK_BSWAP, x, 0, 0, 0));
                }
                done = 1;
            }
        }
        if done == 0 {
            vx_why_op = wadd(wmul(map, 256), op);
            vx_stop(VW_INSN, pc);
            return VO_ABORT;
        }
        if vx_why != 0 {
            return VO_ABORT;
        }
        if vx_is_ud2(nx) {
            return VO_TRAP;
        }
        pc = nx;
    }
    vx_stop(VW_BUDGET, pc);
    return VO_ABORT;
}

// The sign-extended 32-bit immediate at q.
@total fn vx_u32s(q: u64) -> u64 {
    let v = vx_byte(q) | (vx_byte(wadd(q, 1)) << 8) | (vx_byte(wadd(q, 2)) << 16) | (vx_byte(wadd(q, 3)) << 24);
    return xd_sext(v, 32);
}

// A ret: the registers tl0c's callers keep must be as on entry.
fn vx_mret_check(pc: u64) -> u64 {
    if vx_reg(4) != vx_node(VK_SP0, 0, 0, 0, 0) || vx_reg(10) != vx_node(VK_D0, 0, 0, 0, 0) {
        vx_stop(VW_ABI, pc);
        return VO_ABORT;
    }
    let i = 0;
    while i < 16 fuel 16 {
        if i == 3 || i == 5 || i == 8 || i == 9 || i == 11 || i >= 12 {
            if vx_reg(i) != vx_node(VK_REG0, i, 0, 0, 0) {
                vx_stop(VW_ABI, pc);
                return VO_ABORT;
            }
        }
        i = i + 1;
    }
    vx_mret = vx_reg(0);
    vx_mmem = vx_mem;
    if (vx_f(vx_mret) & 3) != 0 {
        vx_stop(VW_ESCAPE, pc);
        return VO_ABORT;
    }
    return VO_RET;
}

// A call to position t: an event, then the caller's view of its effects.
// 0 to go on, else the outcome.
fn vx_mcall(t: u64, pc: u64) -> u64 {
    let j = vx_fn_at(t);
    if (j >= MAX_FN || j >= n_fl) && t < vx_first_fn {
        // a runtime routine (mmap, arena_alloc): rax in, rax out; it
        // clobbers rcx, rdx, rsi, rdi and r8-r11 (the caller saved them)
        let e = vx_event(VE_RT, t, 1, pc);
        let v = vx_reg(0);
        if (vx_f(v) & 3) != 0 {
            vx_stop(VW_ESCAPE, pc);
            return VO_ABORT;
        }
        vx_earg(e, 0, v);
        vx_setr(0, vx_node(VK_RES, e, 0, 0, 0));
        let r = 1;
        while r < 12 fuel 12 {
            if r == 1 || r == 2 || r == 6 || r == 7 || r >= 8 {
                vx_setr(r, vx_node(VK_UNK, e, r, 0, 0));
            }
            r = r + 1;
        }
        vx_mem = vx_node(VK_MEMC, e, 0, 0, 0);
        vx_setfl(VF_NONE, 0, 0, 0);
        return 0;
    }
    if j >= MAX_FN || j >= n_fl {
        vx_stop(VW_CALL, pc);
        return VO_ABORT;
    }
    let s = fl_sym[j];
    if s >= SYM_CAP {
        vx_stop(VW_CALL, pc);
        return VO_ABORT;
    }
    let np = fn_np[s];
    if np > VX_EA {
        vx_stop(VW_CALL, pc);
        return VO_ABORT;
    }
    let e = vx_event(VE_CALL, s, np, pc);
    let k = 0;
    while k < np && k < VX_EA fuel VX_EA {
        let v = 0;
        if np <= 3 {
            v = vx_reg(wsub(wsub(np, 1), k));
        } else {
            v = vx_mread(vx_add(vx_reg(4), vx_c(wmul(8, wsub(wsub(np, 1), k)))), 8, pc);
        }
        if (vx_f(v) & 3) != 0 {
            vx_stop(VW_ESCAPE, pc);
            return VO_ABORT;
        }
        vx_earg(e, k, v);
        k = k + 1;
    }
    if vx_why != 0 {
        return VO_ABORT;
    }
    if vx_noret_fn(s) {
        return VO_EXIT;
    }
    // a callee may write its stack arguments (a parameter kept where it
    // was pushed): the caller must not read them back
    if np > 3 {
        let sl = vx_frame_slot(vx_reg(4));
        let k2 = 0;
        while sl != 0 && k2 < np && k2 < VX_EA fuel VX_EA {
            let q = wadd(sl - 1, k2);
            if q < VX_FRS {
                vx_fst[q] = 0;
            }
            k2 = k2 + 1;
        }
    }
    vx_setr(0, vx_node(VK_RES, e, 0, 0, 0));
    vx_setr(1, vx_node(VK_UNK, e, 1, 0, 0));
    vx_setr(2, vx_node(VK_UNK, e, 2, 0, 0));
    vx_setr(6, vx_node(VK_UNK, e, 6, 0, 0));
    vx_setr(7, vx_node(VK_UNK, e, 7, 0, 0));
    vx_mem = vx_node(VK_MEMC, e, 0, 0, 0);
    vx_setfl(VF_NONE, 0, 0, 0);
    return 0;
}

// A syscall: an event with rax, rdi, rsi, rdx, r10, r8, r9; exit and
// exit_group end the path.
fn vx_msys(pc: u64) -> u64 {
    let e = vx_event(VE_SYS, 0, 7, pc);
    vx_earg(e, 0, vx_reg(0));
    vx_earg(e, 1, vx_reg(7));
    vx_earg(e, 2, vx_reg(6));
    vx_earg(e, 3, vx_reg(2));
    vx_earg(e, 4, vx_reg(10));
    vx_earg(e, 5, vx_reg(8));
    vx_earg(e, 6, vx_reg(9));
    let nr = vx_reg(0);
    if vx_isc(nr) && (vx_a(nr) == 60 || vx_a(nr) == 231) {
        return VO_EXIT;
    }
    vx_setr(0, vx_node(VK_RES, e, 0, 0, 0));
    vx_setr(1, vx_node(VK_UNK, e, 1, 0, 0));
    vx_setr(11, vx_node(VK_UNK, e, 11, 0, 0));
    vx_mem = vx_node(VK_MEMC, e, 0, 0, 0);
    vx_setfl(VF_NONE, 0, 0, 0);
    return 0;
}

// The machine's entry state for the current path.
fn vx_mstart() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        vx_setr(i, vx_node(VK_REG0, i, 0, 0, 0));
        i = i + 1;
    }
    let np = vx_np;
    if np >= 1 && np <= 3 {
        let k = 0;
        while k < np && k < 3 fuel 3 {
            vx_setr(wsub(wsub(np, 1), k), vx_node(VK_ARG, k, 0, 0, 0));
            k = k + 1;
        }
    }
    vx_setr(4, vx_node(VK_SP0, 0, 0, 0, 0));
    vx_setr(10, vx_node(VK_D0, 0, 0, 0, 0));
    vx_mem = vx_node(VK_MEM0, 0, 0, 0, 0);
    vx_setfl(VF_NONE, 0, 0, 0);
    vx_nev = 0;
    vx_dvi = 0;
    return 0;
}


// ---- the source: tl0c's tokens, run symbolically ----
// Status of a statement or expression.
const SS_OK = 0;
const SS_RET = 1;
const SS_BRK = 2;
const SS_CONT = 3;
const SS_TRAP = 4;
const SS_EXIT = 5;
const SS_STOP = 6;
const SS_FAIL = 7;
// The source's own end in depth-trap mode: the machine trapped on the
// depth guard after the events matched so far.
const SS_DEPTH = 8;
// The path breaks a fact the checker proved (sf_pvs): vacuous.
const SS_VAC = 9;
const VX_DEP = 200;
const VX_LOC = 4096;
var vx_ls: [u64; VX_LOC];
var vx_lv: [u64; VX_LOC];
@capacity(VX_LOC, drop) var vx_nls: u64;
// The locals of the innermost function frame start here.
var vx_lbase: u64;
var vx_ev: u64;
var vx_srv: u64;
var vx_smem: u64;
// Machine events the source has matched so far.
var vx_sev: u64;
// Inlined calls open.
var vx_ilv: u64;
// The machine path's outcome and how the source may decide: 1 when the
// machine trapped (an undecided check may fork: every branch must trap),
// 2 when it trapped on the depth guard.
var vx_mo: u64;
var vx_smode: u64;
// Source forks (on a trap path).
var vx_sdv: [u64; VX_DV];
@capacity(VX_DV, drop) var vx_nsdv: u64;
var vx_sdvi: u64;
// Places: an address and a type.
var vx_pa: u64;
var vx_pt: u64;
var vx_isplace: u64;
// Per symbol: its function's index + 1.
var vx_s2f: [u64; SYM_CAP];
// Assumptions made by the function's paths (checks the checker proved
// that the code skipped, parameters' declared ranges).
var vx_assumed: u64;
// The token a mismatch was found at.
var vx_stok: u64;
// What differs (for the report): 1 return value, 2 memory at return, 3
// outcome, 4 event kind or callee, 5 event argument, 6 memory at event, 7
// an event the other side does not make.
var vx_diff: u64;
var vx_dterm0: u64;
var vx_dterm1: u64;

@total fn vx_tk(t: u64) -> u64 {
    if t < MAX_TOK {
        return tok_kind[t];
    }
    return TK_EOF;
}

@total fn vx_tv(t: u64) -> u64 {
    if t < MAX_TOK {
        return tok_val[t];
    }
    return 0;
}

@total fn vx_isp(t: u64, p: u64) -> u64 {
    return vx_tk(t) == TK_P && vx_tv(t) == p;
}

@total fn vx_iskw(t: u64, s: u64) -> u64 {
    return vx_tk(t) == TK_IDENT && vx_tv(t) == s;
}

// The token after the bracket matching the one at t.
@total fn vx_past(t: u64) -> u64 {
    if t >= MAX_TOK || t >= t0_n_tok {
        return MAX_TOK;
    }
    let m = sf_match(t);
    if m >= MAX_TOK - 1 {
        return MAX_TOK;
    }
    return m + 1;
}

// A failure (mismatch) at token t.
@total fn vx_fail(d: u64, t0: u64, t1: u64, t: u64) -> u64 {
    if vx_diff == 0 {
        vx_diff = d;
        vx_dterm0 = t0;
        vx_dterm1 = t1;
        vx_stok = t;
    }
    return SS_FAIL;
}

@total fn vx_sstop(w: u64, t: u64) -> u64 {
    if vx_why == 0 {
        vx_at_tok = 1;
    }
    vx_stop(w, t);
    if vx_stok == 0 {
        vx_stok = t;
    }
    return SS_STOP;
}

// The source's decision of literal l at token t: 0 or 1, or 2 when the
// path cannot decide it (the caller stops). chk: l says the check at t
// traps; a check the checker proved (sf_pvs) is assumed not to.
fn vx_sdecide(l: u64, t: u64, chk: u64) -> u64 {
    let v = vx_decide(l);
    let pv = chk != 0 && t < MAX_TOK && sf_pvs[t] == 4;
    if v == 1 && pv {
        // the path breaks what the checker proved: no input reaches it
        vx_vacuous = 1;
        return 3;
    }
    if v <= 1 {
        return v;
    }
    if pv {
        vx_assert(l ^ 1);
        vx_assumed = wadd(vx_assumed, 1);
        return 0;
    }
    if vx_smode == 1 || vx_cfork != 0 {
        // the machine trapped: fork, and every branch must trap; or a
        // contract's entry check the code does not make (tl0c compiles
        // every one it owes: the branch that fails it must trap there too)
        let i = vx_sdvi;
        let d = 0;
        if i < vx_nsdv && i < VX_DV {
            d = vx_sdv[i];
        } else {
            let n = vx_nsdv;
            if n >= VX_DV {
                vx_ovf = 1;
                return 2;
            }
            vx_sdv[n] = 0;
            vx_nsdv = n + 1;
        }
        vx_sdvi = wadd(i, 1);
        if d != 0 {
            vx_assert(l);
            return 1;
        }
        vx_assert(l ^ 1);
        return 0;
    }
    return 2;
}

// A check at token t: literal l traps.
var vx_trap_tok: u64;
// A path the checker's facts rule out (it is not compared).
var vx_vacuous: u64;
// Inside a contract's entry checks (vx_contract): an undecided one forks.
var vx_cfork: u64;
fn vx_scheck(l: u64, t: u64) -> u64 {
    let v = vx_sdecide(l, t, 1);
    if v == 3 {
        return SS_VAC;
    }
    if v == 2 {
        return vx_sstop(VW_ELIDED, t);
    }
    if v == 1 {
        vx_trap_tok = t;
        return SS_TRAP;
    }
    return SS_OK;
}

// Parameter k's symbol of function fi (SYM_CAP when none).
fn vx_param_sym(fi: u64, k: u64) -> u64 {
    if fi >= MAX_FN {
        return SYM_CAP;
    }
    let t = wadd(fl_tok[fi], 1);
    let j = 0;
    let steps = 0;
    while steps < 64 fuel 64 {
        steps = steps + 1;
        if vx_isp(t, P_RP) || vx_tk(t) != TK_IDENT {
            return SYM_CAP;
        }
        if j == k {
            return vx_tv(t);
        }
        let u = wadd(t, 2);
        let q = 0;
        while q < 64 && u < MAX_TOK fuel 64 {
            q = q + 1;
            if vx_isp(u, P_LS) {
                u = vx_past(u);
                continue;
            }
            if vx_isp(u, P_COMMA) || vx_isp(u, P_RP) {
                break;
            }
            u = wadd(u, 1);
        }
        if !vx_isp(u, P_COMMA) {
            return SYM_CAP;
        }
        t = wadd(u, 1);
        j = wadd(j, 1);
    }
    return SYM_CAP;
}

// The checks tl0c compiles at function fi's entry (gen.tl t0_pre_entry),
// with its parameters bound as locals, called at token cs (MAX_TOK: the
// function's own entry): each @span(p, n * K) length n checked n <= 2^47 /
// K when some call did not prove the span, then its @pre when a caller
// did not prove it. Leaves tp where it was.
@rec(VX_DEP) fn vx_contract(dep: u64, fi: u64, cs: u64) -> u64 {
    if dep == 0 || fi >= MAX_FN || fi >= SF_FN {
        return vx_sstop(VW_SRC, cs);
    }
    let y = fl_sym[fi];
    if y >= SYM_CAP {
        return vx_sstop(VW_SRC, cs);
    }
    let save_tp = tp;
    if sf_pv_sck(fi) && sf_pv_cs(cs) == 0 {
        let np = fn_np[y];
        let t = rg_spn[y];
        if t != 0 {
            let e = sf_match(wsub(t, 1));
            let g = 0;
            while g < 64 && t < MAX_TOK && wadd(t, 2) < e fuel 64 {
                g = g + 1;
                let pk = SF_NONE;
                if !vx_iskw(t, S_RETURN) {
                    pk = rg_pof(fi, vx_tv(t));
                }
                let lk = rg_slen(fi, wadd(t, 2));
                let nk = rg_sc;
                let ss = rg_ss;
                let sw = rg_sw;
                if pk != SF_NONE && lk == 2 && nk < np && ss >= 1 && ss <= RG_SMAX {
                    let ps = vx_param_sym(fi, nk);
                    let li = wsub(vx_local(ps), 1);
                    if li >= VX_LOC {
                        tp = save_tp;
                        return vx_sstop(VW_SRC, cs);
                    }
                    let v = vx_lv[li];
                    vx_cfork = 1;
                    let st = vx_scheck(vx_pult(v, vx_c(SF_ADDR_TOP / ss + 1)) ^ 1, MAX_TOK - 1);
                    vx_cfork = 0;
                    if st == SS_TRAP {
                        vx_trap_tok = t;
                    }
                    if st != SS_OK {
                        tp = save_tp;
                        return st;
                    }
                }
                let stp = 4;
                if sw == 3 {
                    stp = 6;
                }
                t = wadd(t, stp);
            }
        }
    }
    if sf_pv_ck(fi) {
        let ps = sf_pret[y];
        if ps == 0 || ps >= MAX_TOK {
            tp = save_tp;
            return vx_sstop(VW_SRC, cs);
        }
        tp = ps;
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            tp = save_tp;
            return s;
        }
        vx_sfinish();
        vx_cfork = 1;
        let st = vx_scheck(vx_peq(vx_ev, vx_c(0)), MAX_TOK - 1);
        vx_cfork = 0;
        if st == SS_TRAP {
            vx_trap_tok = ps;
        }
        if st != SS_OK {
            tp = save_tp;
            return st;
        }
    }
    tp = save_tp;
    return SS_OK;
}

@total fn vx_local(s: u64) -> u64 {
    let i = vx_nls;
    if i > VX_LOC {
        i = VX_LOC;
    }
    while i > vx_lbase && i > 0 fuel VX_LOC {
        i = i - 1;
        if vx_ls[i] == s {
            return i + 1;
        }
    }
    return 0;
}

@total fn vx_push_local(s: u64, v: u64) -> u64 {
    let n = vx_nls;
    if n >= VX_LOC {
        vx_ovf = 1;
        return 0;
    }
    vx_ls[n] = s;
    vx_lv[n] = v;
    vx_nls = n + 1;
    return 0;
}

@total fn vx_ty_kind(t: u64) -> u64 {
    if t < MAX_TY {
        return ty_kind[t];
    }
    return 0;
}

// An array type's length (0 when unknown).
@total fn vx_ty_len(t: u64) -> u64 {
    if t >= MAX_TY {
        return 0;
    }
    if ty_kind[t] == TYK_ARR {
        return ty_b[t];
    }
    if ty_kind[t] == TYK_ARRN {
        let c = ty_b[t];
        if c < SYM_CAP && cn_def[c] != 0 {
            return cn_val[c];
        }
    }
    return 0;
}

// The machine event the source's next event must be (VX_EV when none).
@total fn vx_mev() -> u64 {
    if vx_sev < vx_nev {
        return vx_sev;
    }
    return VX_EV;
}

// The source makes an event: kind k, callee f, n arguments in vx_sa. In
// depth mode, an event past the machine's ends the run (the guard trapped
// before it). Compares with the machine's and sets the result term.
var vx_sa: [u64; VX_EA];
fn vx_sevent(k: u64, f: u64, n: u64, t: u64) -> u64 {
    let e = vx_mev();
    if e >= VX_EV {
        if vx_smode == 2 {
            return SS_DEPTH;
        }
        return vx_fail(7, 0, 0, t);
    }
    if vx_ek[e] != k || vx_ef[e] != f {
        if vx_smode == 2 {
            return SS_DEPTH;
        }
        return vx_fail(4, 0, 0, t);
    }
    let j = 0;
    while j < n && j < VX_EA fuel VX_EA {
        let a = vx_sa[j];
        let b = vx_eget(e, j);
        if a != b {
            return vx_fail(5, b, a, t);
        }
        j = j + 1;
    }
    if vx_em[e] != vx_smem {
        return vx_fail(6, vx_em[e], vx_smem, t);
    }
    vx_sev = e + 1;
    vx_ev = vx_node(VK_RES, e, 0, 0, 0);
    vx_smem = vx_node(VK_MEMC, e, 0, 0, 0);
    return SS_OK;
}

// Finish a place to its value: a load of a u64 or u8, an aggregate's
// address.
fn vx_sfinish() -> u64 {
    if vx_isplace == 0 {
        return SS_OK;
    }
    vx_isplace = 0;
    let k = vx_ty_kind(vx_pt);
    if k == TYK_U64 {
        vx_ev = vx_load(vx_smem, vx_pa, 8);
    } else if k == TYK_U8 {
        vx_ev = vx_load(vx_smem, vx_pa, 1);
    } else {
        vx_ev = vx_pa;
    }
    return SS_OK;
}

// A struct type's field f: its offset in vx_foff and type in vx_fty; 0
// when it has none.
var vx_foff: u64;
var vx_fty: u64;
@total fn vx_field(t: u64, f: u64) -> u64 {
    if t >= MAX_TY || ty_kind[t] != TYK_STRUCT {
        return 0;
    }
    let a = ty_a[t];
    if a >= SYM_CAP || st_of[a] == 0 {
        return 0;
    }
    let r = wsub(st_of[a], 1);
    if r >= MAX_ST {
        return 0;
    }
    let i = 0;
    let n = st_nf[r];
    let b = st_first[r];
    while i < n && i < MAX_FD fuel MAX_FD {
        let j = b + i;
        if j >= MAX_FD {
            return 0;
        }
        if fd_sym[j] == f {
            vx_foff = fd_off[j];
            vx_fty = fd_ty[j];
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The source's expression at tp of precedence at least min: its value in
// vx_ev (or a place).
@rec(VX_DEP) fn vx_sexpr(dep: u64, min: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let st = vx_sunary(dep - 1);
    if st != SS_OK {
        return st;
    }
    let steps = 0;
    while steps < MAX_TOK fuel MAX_TOK {
        steps = steps + 1;
        let ot = tp;
        let lv = 0;
        if vx_tk(ot) == TK_P {
            let p = vx_tv(ot);
            if p == P_OROR {
                lv = 1;
            } else if p == P_ANDAND {
                lv = 2;
            } else if p == P_EQEQ || p == P_NE || p == P_LT || p == P_LE || p == P_GT || p == P_GE {
                lv = 3;
            } else if p == P_PIPE {
                lv = 4;
            } else if p == P_CARET {
                lv = 5;
            } else if p == P_AMP {
                lv = 6;
            } else if p == P_SHL || p == P_SHR {
                lv = 7;
            } else if p == P_PLUS || p == P_MINUS {
                lv = 8;
            } else if p == P_STAR || p == P_SLASH || p == P_PCT {
                lv = 9;
            }
        }
        if lv == 0 || lv < min {
            break;
        }
        vx_sfinish();
        let x = vx_ev;
        let op = vx_tv(ot);
        tp = wadd(ot, 1);
        if op == P_ANDAND || op == P_OROR {
            // short circuit: the right operand runs when x decides nothing
            let l = vx_peq(x, vx_c(0)) ^ 1;
            let d = vx_sdecide(l, ot, 0);
            if d == 2 {
                return vx_sstop(VW_UNDECIDED, ot);
            }
            if (op == P_ANDAND && d == 0) || (op == P_OROR && d == 1) {
                tp = vx_skip_operand(tp, op == P_ANDAND);
                vx_ev = vx_c(d);
                continue;
            }
            let s2 = vx_sexpr(dep - 1, lv + 1);
            if s2 != SS_OK {
                return s2;
            }
            vx_sfinish();
            vx_ev = vx_vb(vx_peq(vx_ev, vx_c(0)) ^ 1);
            continue;
        }
        let s3 = vx_sexpr(dep - 1, lv + 1);
        if s3 != SS_OK {
            return s3;
        }
        vx_sfinish();
        let y = vx_ev;
        let s4 = vx_sbinop(op, x, y, ot);
        if s4 != SS_OK {
            return s4;
        }
    }
    return SS_OK;
}

// The token after the right operand of && (and1) or || at t: up to the
// next || (or &&) or a closing bracket, comma, semicolon or brace at its
// level.
@total fn vx_skip_operand(t0: u64, and1: u64) -> u64 {
    let t = t0;
    let steps = 0;
    while t < MAX_TOK && steps < MAX_TOK fuel MAX_TOK {
        steps = steps + 1;
        if vx_tk(t) == TK_P {
            let p = vx_tv(t);
            if p == P_LP || p == P_LS {
                t = vx_past(t);
                continue;
            }
            if p == P_RP || p == P_RS || p == P_COMMA || p == P_SEMI || p == P_LB || p == P_RB || p == P_OROR {
                return t;
            }
            if p == P_ANDAND && and1 {
                return t;
            }
        }
        if vx_tk(t) == TK_EOF {
            return t;
        }
        t = wadd(t, 1);
    }
    return t;
}

// x op y with the source's checks (+ - * carry and borrow, / % by 0,
// shifts past 63 trap).
fn vx_sbinop(op: u64, x: u64, y: u64, t: u64) -> u64 {
    if op == P_PLUS {
        let s = vx_scheck(vx_pova(x, y), t);
        if s != SS_OK {
            return s;
        }
        vx_ev = vx_add(x, y);
    } else if op == P_MINUS {
        let s = vx_scheck(vx_pult(x, y), t);
        if s != SS_OK {
            return s;
        }
        vx_ev = vx_sub(x, y);
    } else if op == P_STAR {
        let s = vx_scheck(vx_povm(x, y), t);
        if s != SS_OK {
            return s;
        }
        vx_ev = vx_mul(x, y);
    } else if op == P_SLASH || op == P_PCT {
        let s = vx_scheck(vx_peq(y, vx_c(0)), t);
        if s != SS_OK {
            return s;
        }
        if op == P_SLASH {
            vx_ev = vx_udiv(x, y);
        } else {
            vx_ev = vx_urem(x, y);
        }
    } else if op == P_SHL || op == P_SHR {
        let s = vx_scheck(vx_pult(y, vx_c(64)) ^ 1, t);
        if s != SS_OK {
            return s;
        }
        if op == P_SHL {
            vx_ev = vx_shl(x, y);
        } else {
            vx_ev = vx_shr(x, y);
        }
    } else if op == P_AMP {
        vx_ev = vx_and(x, y);
    } else if op == P_PIPE {
        vx_ev = vx_or(x, y);
    } else if op == P_CARET {
        vx_ev = vx_xor(x, y);
    } else if op == P_EQEQ {
        vx_ev = vx_vb(vx_peq(x, y));
    } else if op == P_NE {
        vx_ev = vx_vb(vx_peq(x, y) ^ 1);
    } else if op == P_LT {
        vx_ev = vx_vb(vx_pult(x, y));
    } else if op == P_LE {
        vx_ev = vx_vb(vx_pule(x, y));
    } else if op == P_GT {
        vx_ev = vx_vb(vx_pult(y, x));
    } else if op == P_GE {
        vx_ev = vx_vb(vx_pule(y, x));
    } else {
        return vx_sstop(VW_SRC, t);
    }
    return SS_OK;
}

@rec(VX_DEP) fn vx_sunary(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    vx_isplace = 0;
    let t = tp;
    if vx_isp(t, P_BANG) {
        tp = wadd(t, 1);
        let s = vx_sunary(dep - 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        vx_ev = vx_vb(vx_peq(vx_ev, vx_c(0)));
        return SS_OK;
    }
    if vx_tk(t) == TK_NUM {
        vx_ev = vx_c(vx_tv(t));
        tp = wadd(t, 1);
        return SS_OK;
    }
    if vx_isp(t, P_LP) {
        tp = wadd(t, 1);
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        if !vx_isp(tp, P_RP) {
            return vx_sstop(VW_SRC, tp);
        }
        tp = wadd(tp, 1);
        return SS_OK;
    }
    if vx_tk(t) != TK_IDENT {
        return vx_sstop(VW_SRC, t);
    }
    let n = vx_tv(t);
    if n >= SYM_CAP {
        return vx_sstop(VW_SRC, t);
    }
    if vx_isp(wadd(t, 1), P_LP) {
        tp = wadd(t, 2);
        return vx_scall(dep - 1, n, t);
    }
    tp = wadd(t, 1);
    let li = vx_local(n);
    if li != 0 {
        let q = wsub(li, 1);
        if q < VX_LOC {
            vx_ev = vx_lv[q];
        }
        return SS_OK;
    }
    if cn_def[n] != 0 {
        vx_ev = vx_c(cn_val[n]);
        return SS_OK;
    }
    if gv_def[n] == 0 {
        return vx_sstop(VW_SRC, t);
    }
    vx_isplace = 1;
    vx_pa = vx_c(gv_addr[n]);
    vx_pt = gv_ty[n];
    return vx_spostfix(dep - 1);
}

// [index] and .field after a place.
@rec(VX_DEP) fn vx_spostfix(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let steps = 0;
    while steps < 64 fuel 64 {
        steps = steps + 1;
        let t = tp;
        if vx_isp(t, P_LS) {
            let k = vx_ty_kind(vx_pt);
            if k != TYK_ARR && k != TYK_ARRN {
                return vx_sstop(VW_SRC, t);
            }
            let n = vx_ty_len(vx_pt);
            let et = 0;
            if vx_pt < MAX_TY {
                et = ty_a[vx_pt];
            }
            let base = vx_pa;
            tp = wadd(t, 1);
            let s = vx_sexpr(dep - 1, 1);
            if s != SS_OK {
                return s;
            }
            vx_sfinish();
            if !vx_isp(tp, P_RS) {
                return vx_sstop(VW_SRC, tp);
            }
            tp = wadd(tp, 1);
            let ix = vx_ev;
            let s2 = vx_scheck(vx_pult(ix, vx_c(n)) ^ 1, t);
            if s2 != SS_OK {
                return s2;
            }
            let es = ty_size(et);
            vx_isplace = 1;
            vx_pa = vx_add(base, vx_scale(ix, es));
            vx_pt = et;
            continue;
        }
        if vx_isp(t, P_DOT) && vx_tk(wadd(t, 1)) == TK_IDENT {
            if vx_field(vx_pt, vx_tv(wadd(t, 1))) == 0 {
                return vx_sstop(VW_SRC, t);
            }
            vx_pa = vx_add(vx_pa, vx_c(vx_foff));
            vx_pt = vx_fty;
            vx_isplace = 1;
            tp = wadd(t, 2);
            continue;
        }
        break;
    }
    return SS_OK;
}

// The arguments of a call after its "(": n of them into vx_ca (n is
// checked by the caller).
const VX_CA = 1024;
var vx_ca: [u64; VX_CA];
var vx_nca: u64;
var vx_casp: u64;
@rec(VX_DEP) fn vx_sargs(dep: u64, base: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let n = 0;
    if vx_isp(tp, P_RP) {
        tp = wadd(tp, 1);
        vx_nca = 0;
        return SS_OK;
    }
    let steps = 0;
    while steps < VX_EA fuel VX_EA {
        steps = steps + 1;
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        let j = wadd(base, n);
        if j >= VX_CA {
            return vx_sstop(VW_SRC, tp);
        }
        vx_ca[j] = vx_ev;
        n = n + 1;
        if vx_isp(tp, P_COMMA) {
            tp = wadd(tp, 1);
            continue;
        }
        if vx_isp(tp, P_RP) {
            tp = wadd(tp, 1);
            vx_nca = n;
            return SS_OK;
        }
        return vx_sstop(VW_SRC, tp);
    }
    return vx_sstop(VW_SRC, tp);
}

@total fn vx_carg(base: u64, j: u64) -> u64 {
    let q = wadd(base, j);
    if q < VX_CA {
        return vx_ca[q];
    }
    return 0;
}

// A call of n after its "(" (t its name's token): an intrinsic, a call
// the machine makes (the next event), or the callee's body inlined.
@rec(VX_DEP) fn vx_scall(dep: u64, n: u64, t: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, t);
    }
    if n >= SYM_CAP {
        return vx_sstop(VW_SRC, t);
    }
    // the arguments go above those of the calls being evaluated
    let base = vx_casp;
    if base > VX_CA - VX_EA {
        return vx_sstop(VW_INLINE, t);
    }
    vx_casp = base + VX_EA;
    let s = vx_scall2(dep - 1, n, t, base);
    vx_casp = base;
    return s;
}

@rec(VX_DEP) fn vx_scall2(dep: u64, n: u64, t: u64, base: u64) -> u64 {
    if dep == 0 || n >= SYM_CAP {
        return vx_sstop(VW_SRC, t);
    }
    let s = vx_sargs(dep - 1, base);
    if s != SS_OK {
        return s;
    }
    let na = vx_nca;
    if fn_def[n] == 0 {
        return vx_sintr(n, na, base, t);
    }
    if na != fn_np[n] || na > VX_EA {
        return vx_sstop(VW_SRC, t);
    }
    // the machine's next event: this call?
    // (a call of n with other arguments or memory is another call: this
    // one was inlined, as tl0c inlines a call whose constant arguments
    // fold its body)
    let e = vx_mev();
    let same = e < VX_EV && vx_ek[e] == VE_CALL && vx_ef[e] == n && vx_em[e] == vx_smem;
    let j = 0;
    while j < na && j < VX_EA fuel VX_EA {
        vx_sa[j] = vx_carg(base, j);
        if vx_sa[j] != vx_eget(e, j) {
            same = 0;
        }
        j = j + 1;
    }
    if same {
        let s2 = vx_sevent(VE_CALL, n, na, t);
        if s2 != SS_OK {
            return s2;
        }
        if vx_noret_fn(n) {
            return SS_EXIT;
        }
        return SS_OK;
    }
    return vx_sinline(dep - 1, n, na, base, t);
}

// The callee n's body run in place of the call, its parameters bound to
// the arguments vx_ca[base..base + na).
@rec(VX_DEP) fn vx_sinline(dep: u64, n: u64, na: u64, base: u64, t: u64) -> u64 {
    if dep == 0 || vx_ilv >= 7 {
        return vx_sstop(VW_INLINE, t);
    }
    if n >= SYM_CAP || vx_s2f[n] == 0 {
        return vx_sstop(VW_INLINE, t);
    }
    let fi = wsub(vx_s2f[n], 1);
    if fi >= MAX_FN {
        return vx_sstop(VW_INLINE, t);
    }
    let save_tp = tp;
    let save_base = vx_lbase;
    let save_n = vx_nls;
    vx_lbase = vx_nls;
    let lb = vx_bind_params(fi, base, na);
    if lb == 0 {
        vx_lbase = save_base;
        vx_nls = save_n;
        tp = save_tp;
        return vx_sstop(VW_INLINE, t);
    }
    let sc = vx_contract(dep - 1, fi, wadd(t, 2));
    if sc != SS_OK {
        vx_lbase = save_base;
        vx_nls = save_n;
        tp = save_tp;
        return sc;
    }
    vx_ilv = wadd(vx_ilv, 1);
    tp = lb;
    let s = vx_sblock(dep - 1);
    vx_ilv = wsub(vx_ilv, 1);
    vx_lbase = save_base;
    vx_nls = save_n;
    tp = save_tp;
    if s == SS_OK {
        vx_ev = vx_c(0);
        return SS_OK;
    }
    if s == SS_RET {
        vx_ev = vx_srv;
        return SS_OK;
    }
    if s == SS_BRK || s == SS_CONT {
        return vx_sstop(VW_SRC, t);
    }
    return s;
}

// Binds function fi's parameters to vx_ca[base..base + na) (as locals of a
// new frame): its body's "{", or 0.
fn vx_bind_params(fi: u64, base: u64, na: u64) -> u64 {
    if fi >= MAX_FN {
        return 0;
    }
    let t = fl_tok[fi];
    if !vx_isp(t, P_LP) {
        return 0;
    }
    t = wadd(t, 1);
    let k = 0;
    let steps = 0;
    while steps < 64 fuel 64 {
        steps = steps + 1;
        if vx_isp(t, P_RP) {
            break;
        }
        if vx_tk(t) != TK_IDENT || !vx_isp(wadd(t, 1), P_COLON) {
            return 0;
        }
        let p = vx_tv(t);
        // the type: to the "," or ")" at its level
        let u = wadd(t, 2);
        let q = 0;
        while q < 64 && u < MAX_TOK fuel 64 {
            q = q + 1;
            if vx_isp(u, P_LS) {
                u = vx_past(u);
                continue;
            }
            if vx_isp(u, P_COMMA) || vx_isp(u, P_RP) {
                break;
            }
            u = wadd(u, 1);
        }
        if k >= na {
            return 0;
        }
        vx_push_local(p, vx_carg(base, k));
        k = k + 1;
        t = u;
        if vx_isp(t, P_COMMA) {
            t = wadd(t, 1);
        }
    }
    if k != na {
        return 0;
    }
    let lb = sf_find_p(t, P_LB);
    if lb >= MAX_TOK || !vx_isp(lb, P_LB) {
        return 0;
    }
    return lb;
}

// The length of the global [u8; N] whose address is the constant a (0
// when a is no such global's).
fn vx_gbuf_len(a: u64) -> u64 {
    if !vx_isc(a) {
        return 0;
    }
    let v = vx_a(a);
    let i = 0;
    while i < n_vr && i < MAX_VR fuel MAX_VR {
        let g = vr_sym[i];
        if g < SYM_CAP && gv_def[g] != 0 && gv_addr[g] == v {
            let ty = gv_ty[g];
            if ty < MAX_TY && (ty_kind[ty] == TYK_ARR || ty_kind[ty] == TYK_ARRN) && ty_a[ty] == TY_U8 {
                return vx_ty_len(ty);
            }
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

// Intrinsic n with na arguments at vx_ca[base..].
fn vx_sintr(n: u64, na: u64, base: u64, t: u64) -> u64 {
    let a = vx_carg(base, 0);
    let b = vx_carg(base, 1);
    if n == S_WADD && na == 2 {
        vx_ev = vx_add(a, b);
    } else if n == S_WSUB && na == 2 {
        vx_ev = vx_sub(a, b);
    } else if n == S_WMUL && na == 2 {
        vx_ev = vx_mul(a, b);
    } else if n == S_MULHI && na == 2 {
        vx_ev = vx_mulhi(a, b);
    } else if n == S_NEG && na == 1 {
        vx_ev = vx_scale(a, VX_MAX);
    } else if n == S_NOT && na == 1 {
        vx_ev = vx_xor(a, vx_c(VX_MAX));
    } else if n == S_SLT && na == 2 {
        vx_ev = vx_vb(vx_pslt(a, b));
    } else if n == S_BSWAP && na == 1 {
        if vx_isc(a) {
            vx_ev = vx_c(bswap(vx_a(a)));
        } else {
            vx_ev = vx_node(VK_BSWAP, a, 0, 0, 0);
        }
    } else if n == S_PREFETCH && na == 1 {
        vx_ev = vx_c(0);
    } else if (n == S_SAR || n == S_ROTL || n == S_ROTR) && na == 2 {
        let s = vx_scheck(vx_pult(b, vx_c(64)) ^ 1, wadd(t, 1));
        if s != SS_OK {
            return s;
        }
        if n == S_SAR {
            vx_ev = vx_sar(a, b);
        } else if vx_isc(b) {
            let k = vx_a(b) & 63;
            if n == S_ROTR {
                k = (64 - k) & 63;
            }
            if k == 0 {
                vx_ev = a;
            } else if vx_isc(a) {
                vx_ev = vx_c(rotl(vx_a(a), k));
            } else {
                vx_ev = vx_node(VK_ROTL, a, vx_c(k), 0, 0);
            }
        } else {
            return vx_sstop(VW_INTR, t);
        }
    } else if n == S_LOAD64 && na == 1 {
        vx_ev = vx_load(vx_smem, a, 8);
    } else if n == S_LOAD8 && na == 1 {
        vx_ev = vx_load(vx_smem, a, 1);
    } else if n == S_STORE64 && na == 2 {
        // its value is the value stored (rax holds it)
        vx_smem = vx_store(vx_smem, a, b, 8);
        vx_ev = b;
    } else if n == S_STORE8 && na == 2 {
        let s = vx_scheck(vx_pult(b, vx_c(256)) ^ 1, wadd(t, 1));
        if s != SS_OK {
            return s;
        }
        vx_smem = vx_store(vx_smem, a, b, 1);
        vx_ev = b;
    } else if n == S_EXIT && na == 1 {
        vx_sa[0] = vx_c(60);
        vx_sa[1] = a;
        let s = vx_sevent(VE_SYS, 0, 2, t);
        if s != SS_OK {
            return s;
        }
        return SS_EXIT;
    } else if n == S_SYSCALL6 && na == 7 {
        let j = 0;
        while j < 7 fuel 7 {
            vx_sa[j] = vx_carg(base, j);
            j = j + 1;
        }
        let s = vx_sevent(VE_SYS, 0, 7, t);
        if s != SS_OK {
            return s;
        }
        if vx_isc(a) && (vx_a(a) == 60 || vx_a(a) == 231) {
            return SS_EXIT;
        }
    } else if n == S_BUFADDR && na == 1 {
        vx_ev = a;
    } else if (n == S_READ || n == S_WRITE) && na == 4 {
        // read/write(fd, buf, off, len): buf a global [u8; N]; off + len
        // must not carry and must be at most N, then the syscall on
        // buf + off (tl0c's asm_sys_rw)
        let c = vx_carg(base, 2);
        let d = vx_carg(base, 3);
        let bl = vx_gbuf_len(b);
        if bl == 0 {
            return vx_sstop(VW_INTR, t);
        }
        let s1 = vx_scheck(vx_pova(c, d), wadd(t, 1));
        if s1 != SS_OK {
            return s1;
        }
        let s2 = vx_scheck(vx_pult(vx_c(bl), vx_add(c, d)), wadd(t, 1));
        if s2 != SS_OK {
            return s2;
        }
        if n == S_READ {
            vx_sa[0] = vx_c(0);
        } else {
            vx_sa[0] = vx_c(1);
        }
        vx_sa[1] = a;
        vx_sa[2] = vx_add(b, c);
        vx_sa[3] = d;
        let s3 = vx_sevent(VE_SYS, 0, 4, t);
        if s3 != SS_OK {
            return s3;
        }
    } else if (n == S_MMAP || n == S_ARENA) && na == 1 {
        let k = 0;
        if n == S_ARENA {
            k = 1;
        }
        let e = vx_mev();
        if e < VX_EV && vx_ek[e] == VE_RT && vx_rt_bind[k] == 0 && vx_rt_bind[1 - k] != wadd(vx_ef[e], 1) {
            vx_rt_bind[k] = wadd(vx_ef[e], 1);
        }
        if vx_rt_bind[k] == 0 {
            return vx_sstop(VW_INTR, t);
        }
        vx_sa[0] = a;
        let s = vx_sevent(VE_RT, wsub(vx_rt_bind[k], 1), 1, t);
        if s != SS_OK {
            return s;
        }
    } else {
        return vx_sstop(VW_INTR, t);
    }
    return SS_OK;
}

// A block at tp ("{"): its statements, then tp past its "}".
@rec(VX_DEP) fn vx_sblock(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let lb = tp;
    if !vx_isp(lb, P_LB) {
        return vx_sstop(VW_SRC, lb);
    }
    let end = vx_past(lb);
    tp = wadd(lb, 1);
    let save_n = vx_nls;
    let steps = 0;
    while steps < MAX_TOK fuel MAX_TOK {
        steps = steps + 1;
        if vx_isp(tp, P_RB) {
            break;
        }
        if tp >= end {
            vx_nls = save_n;
            return vx_sstop(VW_SRC, tp);
        }
        let s = vx_sstmt(dep - 1);
        if s != SS_OK {
            vx_nls = save_n;
            return s;
        }
    }
    vx_nls = save_n;
    tp = end;
    return SS_OK;
}

@rec(VX_DEP) fn vx_sstmt(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let t = tp;
    if vx_ovf != 0 {
        return vx_sstop(VW_BUDGET, t);
    }
    if vx_isp(t, P_LB) {
        return vx_sblock(dep - 1);
    }
    if vx_isp(t, P_SEMI) {
        tp = wadd(t, 1);
        return SS_OK;
    }
    if vx_tk(t) != TK_IDENT {
        return vx_sstop(VW_SRC, t);
    }
    let w = vx_tv(t);
    if w == S_LET {
        if vx_tk(wadd(t, 1)) != TK_IDENT {
            return vx_sstop(VW_SRC, t);
        }
        let name = vx_tv(wadd(t, 1));
        let u = wadd(t, 2);
        if vx_isp(u, P_COLON) {
            // a type: one name
            u = wadd(u, 2);
        }
        if !vx_isp(u, P_EQ) {
            return vx_sstop(VW_SRC, t);
        }
        tp = wadd(u, 1);
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        if !vx_isp(tp, P_SEMI) {
            return vx_sstop(VW_SRC, tp);
        }
        tp = wadd(tp, 1);
        vx_push_local(name, vx_ev);
        return SS_OK;
    }
    if w == S_IF {
        return vx_sif(dep - 1);
    }
    if w == S_WHILE {
        return vx_swhile(dep - 1);
    }
    if w == S_RETURN {
        tp = wadd(t, 1);
        if vx_isp(tp, P_SEMI) {
            tp = wadd(tp, 1);
            vx_srv = vx_c(0);
            return SS_RET;
        }
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        if !vx_isp(tp, P_SEMI) {
            return vx_sstop(VW_SRC, tp);
        }
        tp = wadd(tp, 1);
        vx_srv = vx_ev;
        return SS_RET;
    }
    if w == S_BREAK || w == S_CONTINUE {
        if !vx_isp(wadd(t, 1), P_SEMI) {
            return vx_sstop(VW_SRC, t);
        }
        tp = wadd(t, 2);
        if w == S_BREAK {
            return SS_BRK;
        }
        return SS_CONT;
    }
    if w <= S_CONTINUE {
        return vx_sstop(VW_SRC, t);
    }
    // an assignment to a local or a place, or an expression
    if vx_isp(wadd(t, 1), P_EQ) && vx_local(w) != 0 {
        tp = wadd(t, 2);
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        if !vx_isp(tp, P_SEMI) {
            return vx_sstop(VW_SRC, tp);
        }
        tp = wadd(tp, 1);
        let li = wsub(vx_local(w), 1);
        if li < VX_LOC {
            vx_lv[li] = vx_ev;
        }
        return SS_OK;
    }
    let s = vx_sexpr(dep - 1, 1);
    if s != SS_OK {
        return s;
    }
    if vx_isp(tp, P_EQ) {
        if vx_isplace == 0 {
            return vx_sstop(VW_SRC, tp);
        }
        let a = vx_pa;
        let ty = vx_pt;
        let et = tp;
        tp = wadd(tp, 1);
        let s2 = vx_sexpr(dep - 1, 1);
        if s2 != SS_OK {
            return s2;
        }
        vx_sfinish();
        if !vx_isp(tp, P_SEMI) {
            return vx_sstop(VW_SRC, tp);
        }
        tp = wadd(tp, 1);
        let k = vx_ty_kind(ty);
        if k == TYK_U64 {
            vx_smem = vx_store(vx_smem, a, vx_ev, 8);
        } else if k == TYK_U8 {
            let s3 = vx_scheck(vx_pult(vx_ev, vx_c(256)) ^ 1, et);
            if s3 != SS_OK {
                return s3;
            }
            vx_smem = vx_store(vx_smem, a, vx_ev, 1);
        } else {
            return vx_sstop(VW_SRC, et);
        }
        return SS_OK;
    }
    if !vx_isp(tp, P_SEMI) {
        return vx_sstop(VW_SRC, tp);
    }
    tp = wadd(tp, 1);
    return SS_OK;
}

// while c fuel F { body }, unrolled: each time c holds the fuel takes one
// (the F + 1-th traps: tl0c's counter counts down from F and a borrow
// traps; a counted loop or one the checker proved has none, and never gets
// there), at most VX_UNROLL times.
@rec(VX_DEP) fn vx_swhile(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let wt = tp;
    let j = wadd(wt, 1);
    let q = 0;
    while q < 4096 && !vx_iskw(j, S_FUEL) fuel 4096 {
        if vx_isp(j, P_LP) || vx_isp(j, P_LS) {
            j = vx_past(j);
        } else {
            j = wadd(j, 1);
        }
        q = q + 1;
    }
    if !vx_iskw(j, S_FUEL) {
        return vx_sstop(VW_SRC, wt);
    }
    let ft = wadd(j, 1);
    let fv = 0;
    let fs = vx_tv(ft);
    if vx_tk(ft) == TK_NUM {
        fv = fs;
    } else if vx_tk(ft) == TK_IDENT && fs < SYM_CAP && cn_def[fs] != 0 {
        fv = cn_val[fs];
    } else {
        return vx_sstop(VW_SRC, ft);
    }
    let lb = wadd(j, 2);
    if !vx_isp(lb, P_LB) {
        return vx_sstop(VW_SRC, lb);
    }
    let end = vx_past(lb);
    let k = 0;
    while k <= VX_UNROLL fuel 300 {
        tp = wadd(wt, 1);
        let s = vx_sexpr(dep - 1, 1);
        if s != SS_OK {
            return s;
        }
        vx_sfinish();
        if tp != j {
            return vx_sstop(VW_SRC, tp);
        }
        let l = vx_peq(vx_ev, vx_c(0)) ^ 1;
        let d = vx_sdecide(l, wt, 0);
        if d == 2 {
            return vx_sstop(VW_UNDECIDED, wt);
        }
        if d == 0 {
            break;
        }
        if k >= fv {
            // out of fuel: the trap, unless the checker proved it lasts
            if j < MAX_TOK && sf_pvs[j] == 4 {
                return SS_VAC;
            }
            vx_trap_tok = j;
            return SS_TRAP;
        }
        k = k + 1;
        tp = lb;
        let s2 = vx_sblock(dep - 1);
        if s2 == SS_BRK {
            break;
        }
        if s2 != SS_OK && s2 != SS_CONT {
            return s2;
        }
    }
    if k > VX_UNROLL {
        return vx_sstop(VW_LOOP, wt);
    }
    tp = end;
    return SS_OK;
}

// if c { } (else if ... | else { })?
@rec(VX_DEP) fn vx_sif(dep: u64) -> u64 {
    if dep == 0 {
        return vx_sstop(VW_SRC, tp);
    }
    let it = tp;
    tp = wadd(it, 1);
    let s = vx_sexpr(dep - 1, 1);
    if s != SS_OK {
        return s;
    }
    vx_sfinish();
    if !vx_isp(tp, P_LB) {
        return vx_sstop(VW_SRC, tp);
    }
    let l = vx_peq(vx_ev, vx_c(0)) ^ 1;
    let d = vx_sdecide(l, it, 0);
    if d == 2 {
        return vx_sstop(VW_UNDECIDED, it);
    }
    let lb = tp;
    let after = vx_past(lb);
    if d == 1 {
        let s2 = vx_sblock(dep - 1);
        if s2 != SS_OK {
            return s2;
        }
        // skip the else chain
        let steps = 0;
        while vx_iskw(tp, S_ELSE) && steps < 4096 fuel 4096 {
            steps = steps + 1;
            let u = wadd(tp, 1);
            if vx_iskw(u, S_IF) {
                let b = sf_find_p(u, P_LB);
                tp = vx_past(b);
            } else {
                tp = vx_past(u);
            }
        }
        return SS_OK;
    }
    tp = after;
    if vx_iskw(tp, S_ELSE) {
        let u = wadd(tp, 1);
        if vx_iskw(u, S_IF) {
            tp = u;
            return vx_sif(dep - 1);
        }
        tp = u;
        return vx_sblock(dep - 1);
    }
    return SS_OK;
}

// Whether function symbol s never returns: its body's first statements
// (lets, assignments, calls) reach exit(...) or a call of such a function
// before any if, loop or return. Memoized (2 + answer; 1 while computing:
// a cycle answers no).
@rec(16) fn vx_noret_d(dep: u64, s: u64) -> u64 {
    if s >= SYM_CAP || vx_s2f[s] == 0 {
        return 0;
    }
    let m = vx_noret[s];
    if m >= 2 {
        return m - 2;
    }
    if m == 1 || dep == 0 {
        return 0;
    }
    vx_noret[s] = 1;
    let fi = wsub(vx_s2f[s], 1);
    let r = 0;
    if fi < MAX_FN {
        let lb = sf_find_p(fl_tok[fi], P_LB);
        let end = vx_past(lb);
        let t = wadd(lb, 1);
        let steps = 0;
        while t < end && steps < 256 fuel 256 {
            steps = steps + 1;
            if vx_tk(t) != TK_IDENT {
                break;
            }
            let w = vx_tv(t);
            if w == S_IF || w == S_WHILE || w == S_RETURN || w == S_BREAK || w == S_CONTINUE || w == S_ELSE {
                break;
            }
            if vx_isp(wadd(t, 1), P_LP) && (w == S_EXIT || (w < SYM_CAP && fn_def[w] != 0 && vx_noret_d(dep - 1, w))) {
                // the call is the whole statement: its ")" then ";"
                let c = vx_past(wadd(t, 1));
                if vx_isp(c, P_SEMI) {
                    r = 1;
                }
                break;
            }
            // to the statement's ";" at its level
            let u = t;
            let q = 0;
            while u < end && q < 4096 fuel 4096 {
                q = q + 1;
                if vx_isp(u, P_LP) || vx_isp(u, P_LS) || vx_isp(u, P_LB) {
                    u = vx_past(u);
                    continue;
                }
                if vx_isp(u, P_SEMI) {
                    break;
                }
                u = wadd(u, 1);
            }
            t = wadd(u, 1);
        }
    }
    if s < SYM_CAP {
        vx_noret[s] = 2 + r;
    }
    return r;
}

fn vx_noret_fn(s: u64) -> u64 {
    if s == S_EXIT {
        return 1;
    }
    return vx_noret_d(16, s);
}


// ---- per function ----
const VX_PATHS = 4096;
// Results: 1 validated, 0 unvalidated (vx_why), 2 failed.
var vx_paths: u64;
var vx_npaths_tot: u64;
var vx_fail_mo: u64;
var vx_fail_ss: u64;

// Whether the path says the call depth is at least 1000 deep: a literal
// "x >= K" on a term of the entry depth with K >= 1000.
@total fn vx_depth_large() -> u64 {
    let i = 0;
    let n = vx_nll;
    while i < n && i < VX_LITS fuel VX_LITS {
        let a = vx_ll[i];
        i = i + 1;
        if vx_k(a) == VK_ULT && (vx_f(vx_a(a)) & 2) != 0 && vx_isc(vx_b(a)) && vx_a(vx_b(a)) >= 1000 && vx_aval(a) == 0 {
            return 1;
        }
    }
    return 0;
}

@total fn vx_next_spath() -> u64 {
    let n = vx_nsdv;
    if n > VX_DV {
        n = VX_DV;
    }
    while n > 0 && n <= VX_DV fuel VX_DV {
        if vx_sdv[n - 1] == 0 {
            vx_sdv[n - 1] = 1;
            vx_nsdv = n;
            return 1;
        }
        n = n - 1;
    }
    vx_nsdv = 0;
    return 0;
}

// The source of function fi on the current path: its status.
fn vx_srun(fi: u64) -> u64 {
    vx_cfork = 0;
    vx_nls = 0;
    vx_lbase = 0;
    vx_ilv = 0;
    vx_casp = 0;
    vx_sev = 0;
    vx_isplace = 0;
    vx_smem = vx_node(VK_MEM0, 0, 0, 0, 0);
    let np = vx_np;
    if np > VX_EA {
        return vx_sstop(VW_SRC, 0);
    }
    let k = 0;
    while k < np && k < VX_EA fuel VX_EA {
        vx_ca[k] = vx_node(VK_ARG, k, 0, 0, 0);
        k = k + 1;
    }
    let lb = vx_bind_params(fi, 0, np);
    if lb == 0 {
        return vx_sstop(VW_SRC, 0);
    }
    vx_casp = VX_EA;
    let sc = vx_contract(VX_DEP, fi, MAX_TOK);
    if sc != SS_OK {
        return sc;
    }
    tp = lb;
    let s = vx_sblock(VX_DEP);
    if s == SS_OK {
        vx_srv = vx_c(0);
        return SS_RET;
    }
    if s == SS_BRK || s == SS_CONT {
        return vx_sstop(VW_SRC, tp);
    }
    return s;
}

// Compare the source run's status s with the machine's outcome mo: 1
// agree, 0 unvalidated, 2 disagree.
fn vx_agree(mo: u64, s: u64) -> u64 {
    if s == SS_FAIL {
        return 2;
    }
    if s == SS_VAC {
        return 1;
    }
    if vx_smode == 2 {
        // the depth guard: the source made the machine's events first
        if s == SS_STOP && vx_sev < vx_nev {
            return 0;
        }
        if vx_sev == vx_nev || s == SS_DEPTH {
            return 1;
        }
        return vx_fail(7, 0, 0, tp) - SS_FAIL + 2;
    }
    if s == SS_STOP {
        return 0;
    }
    if s == SS_DEPTH {
        return 0;
    }
    if mo == VO_RET {
        if s != SS_RET {
            return vx_fail(3, mo, s, tp) - SS_FAIL + 2;
        }
        if vx_sev != vx_nev {
            return vx_fail(7, 0, 0, tp) - SS_FAIL + 2;
        }
        if vx_srv != vx_mret {
            return vx_fail(1, vx_mret, vx_srv, tp) - SS_FAIL + 2;
        }
        if vx_smem != vx_mmem {
            return vx_fail(2, vx_mmem, vx_smem, tp) - SS_FAIL + 2;
        }
        return 1;
    }
    if mo == VO_TRAP {
        if s != SS_TRAP {
            return vx_fail(3, mo, s, tp) - SS_FAIL + 2;
        }
        if vx_sev != vx_nev {
            return vx_fail(7, 0, 0, tp) - SS_FAIL + 2;
        }
        return 1;
    }
    if mo == VO_EXIT {
        if s != SS_EXIT {
            return vx_fail(3, mo, s, tp) - SS_FAIL + 2;
        }
        if vx_sev != vx_nev {
            return vx_fail(7, 0, 0, tp) - SS_FAIL + 2;
        }
        return 1;
    }
    return 0;
}

// Whether tl0c compiles function fi with code its body does not say:
// kept loads through unique spans (tl0c/modes.tl), a generation's
// memoised function or ender (tl0c/gens.tl).
fn vx_hidden(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 1;
    }
    if md_funiq[s] != 0 {
        return 1;
    }
    let g = 0;
    while g < gn_n && g < GN_MAX fuel GN_MAX {
        if gn_ender[g] == s {
            return 1;
        }
        g = g + 1;
    }
    let k = 0;
    while k < gn_nmemo && k < GN_MEMO_MAX fuel GN_MEMO_MAX {
        if gn_mlist[k] == s {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// Whether function fi's body has a while loop.
fn vx_has_loop(fi: u64) -> u64 {
    if fi >= MAX_FN {
        return 0;
    }
    let lb = sf_find_p(fl_tok[fi], P_LB);
    let end = vx_past(lb);
    let t = lb;
    while t < end && t < MAX_TOK fuel MAX_TOK {
        if vx_iskw(t, S_WHILE) {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

fn vx_fn(fi: u64) -> u64 {
    vx_why = 0;
    vx_at = 0;
    vx_at_tok = 0;
    vx_why_op = 0;
    vx_diff = 0;
    vx_stok = 0;
    vx_assumed = 0;
    vx_paths = 0;
    if fi >= MAX_FN || fi >= n_fl {
        vx_stop(VW_NOCODE, 0);
        return 0;
    }
    let s = fl_sym[fi];
    if s >= SYM_CAP {
        vx_stop(VW_NOCODE, 0);
        return 0;
    }
    vx_fi = fi;
    vx_fsym = s;
    vx_c0 = vx_fs[fi];
    vx_c1 = vx_fe[fi];
    if vx_c1 <= vx_c0 || vx_c1 > vx_code_end {
        vx_stop(VW_NOCODE, 0);
        return 0;
    }
    if vx_hidden(s) {
        vx_stop(VW_ATTR, vx_c0);
        return 0;
    }
    vx_np = fn_np[s];
    if vx_np > VX_EA {
        vx_stop(VW_CALL, vx_c0);
        return 0;
    }
    vx_reset_nodes();
    vx_ndv = 0;
    let steps = 0;
    while steps < VX_PATHS fuel VX_PATHS {
        steps = steps + 1;
        vx_paths = vx_paths + 1;
        vx_path_reset();
        // parameters of a refined type: every caller proved the bound
        let k = 0;
        while k < vx_np && k < VX_EA fuel VX_EA {
            let h = md_ty_hi1(s, k);
            if h != 0 {
                vx_assert(vx_pult(vx_node(VK_ARG, k, 0, 0, 0), vx_c(h)));
            }
            k = k + 1;
        }
        vx_mstart();
        let mo = vx_mrun();
        if mo == VO_ABORT || vx_why != 0 {
            if vx_why == 0 {
                vx_stop(VW_BUDGET, vx_c0);
            }
            return 0;
        }
        vx_smode = 0;
        if mo == VO_TRAP {
            vx_smode = 1;
            if vx_depth_large() {
                vx_smode = 2;
            }
        }
        let nl = vx_nll;
        vx_nsdv = 0;
        let ss = 0;
        while ss < VX_PATHS fuel VX_PATHS {
            ss = ss + 1;
            vx_unassert(nl);
            vx_sdvi = 0;
            let r = vx_srun(fi);
            if vx_ovf != 0 && r != SS_FAIL {
                vx_stop(VW_BUDGET, vx_c0);
                return 0;
            }
            let a = vx_agree(mo, r);
            if a == 0 {
                if vx_why == 0 {
                    vx_stop(VW_SRC, vx_c0);
                }
                return 0;
            }
            if a == 2 {
                if vx_diff == 3 && r == SS_TRAP && vx_trap_tok < MAX_TOK {
                    vx_stok = vx_trap_tok;
                }
                vx_fail_mo = mo;
                vx_fail_ss = r;
                return 2;
            }
            if vx_next_spath() == 0 {
                break;
            }
        }
        if vx_next_path() == 0 {
            vx_npaths_tot = wadd(vx_npaths_tot, vx_paths);
            return 1;
        }
    }
    vx_stop(VW_PATHS, vx_c0);
    return 0;
}

// ---- the report ----
var vx_wtx: [u8; 512] = "insn|loop|frame|call|jump|budget|paths|source|intrinsic|elided-check|undecided-branch|abi|depth|hidden-code|no-code|events|escape|inline|differs|";
var vx_dtx: [u8; 512] = "return value|memory at return|outcome|call or syscall|call argument|memory at a call|a call the other side does not make|";

@total fn vx_pword(buf: u64, k: u64) -> u64 {
    // the k-th word (1-based) of a "|"-separated table: vx_wtx (buf 0) or vx_dtx
    let i = 0;
    let n = 1;
    while i < 512 && n < k fuel 512 {
        let c = 0;
        if buf == 0 {
            c = vx_wtx[i];
        } else {
            c = vx_dtx[i];
        }
        if c == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 512 fuel 512 {
        let c = 0;
        if buf == 0 {
            c = vx_wtx[i];
        } else {
            c = vx_dtx[i];
        }
        if c == '|' || c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

@total fn vx_pstr(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let n = sym_len[s];
    let b = sym_start[s];
    if b > POOL_CAP || n > POOL_CAP - b {
        return 0;
    }
    let i = 0;
    while i < n && i < POOL_CAP fuel POOL_CAP {
        let q = b + i;
        if q < POOL_CAP {
            put(sym_pool[q]);
        }
        i = i + 1;
    }
    return 0;
}

@total fn vx_phex(v: u64) -> u64 {
    put('0');
    put('x');
    let started = 0;
    let sh = 64;
    let i = 0;
    while i < 16 && sh >= 4 fuel 16 {
        i = i + 1;
        sh = sh - 4;
        let d = (v >> sh) & 15;
        if d != 0 || started != 0 || sh == 0 {
            started = 1;
            if d < 10 {
                put('0' + d);
            } else {
                put('a' + d - 10);
            }
        }
    }
    return 0;
}

// A term, printed shallowly (depth d).
@rec(6) fn vx_pterm(d: u64, t: u64) -> u64 {
    let k = vx_k(t);
    if k == VK_CONST {
        return vx_phex(vx_a(t));
    }
    if k == VK_ARG {
        put('a');
        put('r');
        put('g');
        return put_num(vx_a(t));
    }
    if k == VK_RES {
        put('r');
        put('e');
        put('s');
        return put_num(vx_a(t));
    }
    if k == VK_MEM0 {
        put('M');
        return put('0');
    }
    if k == VK_MEMC {
        put('M');
        return put_num(wadd(vx_a(t), 1));
    }
    if k == VK_REG0 {
        put('r');
        put('e');
        put('g');
        return put_num(vx_a(t));
    }
    if d == 0 {
        put('.');
        put('.');
        return 0;
    }
    put_num(k);
    put('(');
    if k == VK_VB {
        vx_pterm(d - 1, vx_a(t) >> 1);
        if (vx_a(t) & 1) != 0 {
            put('!');
        }
    } else if k == VK_LOAD {
        vx_pterm(d - 1, vx_a(t));
        put(',');
        vx_pterm(d - 1, vx_b(t));
        put(',');
        put_num(vx_cc(t));
    } else if k == VK_STORE {
        vx_pterm(d - 1, vx_a(t));
        put(',');
        vx_pterm(d - 1, vx_b(t));
        put(',');
        vx_pterm(d - 1, vx_cc(t));
        put(',');
        put_num(vx_dd(t));
    } else {
        vx_pterm(d - 1, vx_a(t));
        put(',');
        vx_pterm(d - 1, vx_b(t));
    }
    put(')');
    return 0;
}

var vx_nwhy: [u64; VX_N_W];
const VX_N_W = 32;


// A hash of function fi's code that does not change when code before it
// moves: each instruction's bytes, a relative branch's or call's target as
// the callee's index or the offset in fi (not its displacement).
fn vx_fhash(fi: u64) -> u64 {
    if fi >= MAX_FN {
        return 0;
    }
    let a = vx_fs[fi];
    let e = vx_fe[fi];
    let xs = bufaddr(vx_xd);
    let h = 0x9e3779b97f4a7c15;
    let p = a;
    let steps = 0;
    while p < e && steps < VX_VIS fuel VX_VIS {
        steps = steps + 1;
        let l = xd_dec(xs, p);
        if l == 0 || l > 15 {
            return wadd(h, 1);
        }
        let br = xd_get(xs, XD_W_BR);
        let n = l;
        if br == XD_BR_JCC || br == XD_BR_JMP || br == XD_BR_CALL {
            // the displacement is the instruction's last 1 or 4 bytes
            let b0 = vx_byte(p);
            if (b0 >= 0x70 && b0 <= 0x7f) || b0 == 0xeb {
                n = l - 1;
            } else if l >= 4 {
                n = l - 4;
            }
            let t = xd_get(xs, XD_W_TGT);
            let tv = 0;
            if t >= a && t < e {
                tv = t - a;
            } else {
                let j = vx_fn_at(t);
                if j < MAX_FN {
                    tv = wadd(j, 0x100000000);
                } else {
                    tv = wadd(t, 0x200000000);
                }
            }
            h = wmul(wadd(h, tv), 0xff51afd7ed558ccd);
        }
        let i = 0;
        while i < n && i < 15 fuel 15 {
            h = wmul(wadd(h, vx_byte(wadd(p, i))), 0xc4ceb9fe1a85ec53);
            i = i + 1;
        }
        h = wmul(wadd(h, l), 0x9e3779b97f4a7c15);
        p = wadd(p, l);
    }
    return h;
}
