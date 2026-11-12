// The tl-ledger checker (src/check.rs) in tl0, over parse.tl's flat AST
// and prover.tl's Fourier-Motzkin prover. Build after rt.tl u256.tl lex.tl
// parse.tl num.tl prover.tl; a driver (drivers/check.tl) parses stdin and
// calls check(). It prints one line per diagnostic,
//   diag <kind> <line> <op>|<invariant>|<aliasing>|<path>
// then "stats <ops> <alias_cases> <paths> <obligations>", the same text
// tests/selfhost_check.rs renders from tempolang::check::check.
//
// Linear forms (prover::Lin, c then 24 coefficients, each an I512 of 8
// limbs: 200 words) live in ck_lw. Rust clones the checker's Ctx at each
// branch; here a Ctx is a depth d in 0..CK_DEPTHS (the number of branches
// on the path), each depth with its own facts, scalars, entries, locals and
// condition comparisons, and a fork copies depth d to d + 1. A rejection
// (Rust's Err(Rejected)) is a return value of 1, propagated up to check_op.

const CK_MAX_FACTS = 64;
const CK_MAX_ENTRIES = 16;
const CK_MAX_PATH = 16;
const CK_MAX_CMPS = 8;
const CK_MAX_ATOMS = 24;
const CK_DEPTHS = 18;
const CK_LW = 200;
// Lins of one depth: 64 facts, 16 scalars, 16 entry values, 8 locals, 8
// comparison pairs.
const CK_PER = 120;
const CK_SC = 64;
const CK_EN = 80;
const CK_LO = 96;
const CK_CM = 104;
// Temporaries after the depths, used as a stack by eval; the last is
// max_u256.
const CK_T0 = 2160;
const CK_NT = 1023;
const CK_MAXL = 3183;
const CK_NLINS = 3184;
const CK_WORDS = 636800;
const CK_KST = 4096;

// Diagnostic kinds (diag::Kind).
const DK_UNDERFLOW = 0;
const DK_OVERFLOW = 1;
const DK_INVARIANT = 2;
const DK_CONSERVATION = 3;
const DK_RAE = 4;
const DK_GENESIS = 5;
const DK_LIMIT = 6;

var ck_names: [u8; 128] = "underflowoverflowinvariantconservationrequire_after_effectgenesislimitthenelsestats diag ";
var ck_no: [u64; 12];
var ck_nl: [u64; 12];

var ck_lw: [u64; CK_WORDS];
var ck_tsp: u64;

// Per depth.
var c_natoms: [u64; CK_DEPTHS];
var c_atk: [u64; 432];
var c_atx: [u64; 432];
var c_nfacts: [u64; CK_DEPTHS];
var c_patom: [u64; 108];
var c_satom: [u64; 288];
var c_nent: [u64; CK_DEPTHS];
var c_est: [u64; 288];
var c_ek0: [u64; 288];
var c_ek1: [u64; 288];
var c_eat: [u64; 288];
var c_eff: [u64; CK_DEPTHS];
var c_npath: [u64; CK_DEPTHS];
var c_pst: [u64; 288];
var c_ptk: [u64; 288];
var c_ncmp: [u64; CK_DEPTHS];
var c_cop: [u64; 144];
var c_sfalse: [u64; CK_DEPTHS];

var ck_kst: [u64; CK_KST];
var ck_ktop: u64;
var ck_scs: [u64; 8];
var ck_sce: [u64; 8];

// The operation being checked and its alias case.
var ck_op: u64;
var ck_line: u64;
var ck_rep: [u64; 8];
var ck_addr: [u64; 8];
var ck_naddr: u64;
var ck_cls: [u64; 8];
var ck_out: u64;

// Message parts for tlc check's rendered diagnostics (src-tl/tlc.tl): with
// ck_rec set, ck_fail and check_genesis append a record (tlc_rec_* layout)
// instead of printing, and check() prints no stats line. ck_mstmt is the
// statement being executed, ck_mexpr the failing expression plus one (0 for
// a statement), ck_mwhat the limit's subject (0 a coefficient), ck_ml1 and
// ck_ml2 a conservation diagnostic's sum and scalar deltas.
const CK_REC_WORDS = 640;
var ck_rec: u64;
var ck_recs: [u64; 8192];
var ck_nrec: u64;
var ck_mstmt: u64;
var ck_mexpr: u64;
var ck_mwhat: u64;
var ck_ml1: u64;
var ck_ml2: u64;

var st_ops: u64;
var st_cases: u64;
var st_paths: u64;
var st_obl: u64;

fn ck_init() -> u64 {
    // underflow overflow invariant conservation require_after_effect genesis limit then else "stats " "diag "
    ck_nl[0] = 9;
    ck_nl[1] = 8;
    ck_nl[2] = 9;
    ck_nl[3] = 12;
    ck_nl[4] = 20;
    ck_nl[5] = 7;
    ck_nl[6] = 5;
    ck_nl[7] = 4;
    ck_nl[8] = 4;
    ck_nl[9] = 6;
    ck_nl[10] = 5;
    let i = 0;
    let o = 0;
    while i < 11 fuel 11 {
        ck_no[i] = o;
        o = o + ck_nl[i];
        i = i + 1;
    }
    // max_u256 as a constant Lin.
    l_zero(CK_MAXL);
    let k = 0;
    while k < 4 fuel 4 {
        ck_lw[CK_MAXL * CK_LW + k] = U64_MAX;
        k = k + 1;
    }
    ck_tsp = CK_T0;
    return 0;
}

fn ck_word(n: u64) -> u64 {
    let i = 0;
    while i < ck_nl[n] fuel 32 {
        put(ck_names[ck_no[n] + i]);
        i = i + 1;
    }
    return 0;
}

// ---- I512 values in ck_lw: slot s holds limbs ck_lw[s * 8 .. s * 8 + 8] ----

fn v_neg_sign(s: u64) -> u64 {
    return ck_lw[s * 8 + 7] >> 63;
}

fn v_is_zero(s: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        if ck_lw[s * 8 + k] != 0 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// d = a + b; 1 on I512 overflow (I512::checked_add is None).
fn v_add(d: u64, a: u64, b: u64) -> u64 {
    let sa = v_neg_sign(a);
    let sb = v_neg_sign(b);
    let c = 0;
    let k = 0;
    while k < 8 fuel 8 {
        ck_lw[d * 8 + k] = add64(ck_lw[a * 8 + k], ck_lw[b * 8 + k], c);
        c = u_carry;
        k = k + 1;
    }
    if sa == sb && v_neg_sign(d) != sa {
        return 1;
    }
    return 0;
}

// d = a - b; 1 on overflow.
fn v_sub(d: u64, a: u64, b: u64) -> u64 {
    let sa = v_neg_sign(a);
    let sb = v_neg_sign(b);
    let c = 0;
    let k = 0;
    while k < 8 fuel 8 {
        ck_lw[d * 8 + k] = sub64(ck_lw[a * 8 + k], ck_lw[b * 8 + k], c);
        c = u_carry;
        k = k + 1;
    }
    if sa != sb && v_neg_sign(d) != sa {
        return 1;
    }
    return 0;
}

// 0 if a < b, 1 if equal, 2 if a > b, as signed values.
fn v_cmp(a: u64, b: u64) -> u64 {
    let sa = v_neg_sign(a);
    let sb = v_neg_sign(b);
    if sa != sb {
        if sa == 1 {
            return 0;
        }
        return 2;
    }
    let k = 8;
    while k > 0 fuel 8 {
        k = k - 1;
        let x = ck_lw[a * 8 + k];
        let y = ck_lw[b * 8 + k];
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
    }
    return 1;
}

// ---- Lins: Lin L's value j (0 the constant, 1 + i coefficient i) is slot L * 25 + j ----

fn l_zero(d: u64) -> u64 {
    let i = 0;
    while i < CK_LW fuel CK_LW {
        ck_lw[d * CK_LW + i] = 0;
        i = i + 1;
    }
    return 0;
}

fn l_copy(d: u64, a: u64) -> u64 {
    if d == a {
        return 0;
    }
    let i = 0;
    while i < CK_LW fuel CK_LW {
        ck_lw[d * CK_LW + i] = ck_lw[a * CK_LW + i];
        i = i + 1;
    }
    return 0;
}

fn l_var(d: u64, v: u64) -> u64 {
    l_zero(d);
    ck_lw[(d * 25 + 1 + v) * 8] = 1;
    return 0;
}

// Lin::constant of the literal of expression e (limb-pool slot e).
fn l_lit(d: u64, e: u64) -> u64 {
    l_zero(d);
    let k = 0;
    while k < 4 fuel 4 {
        ck_lw[d * CK_LW + k] = limb[e * 4 + k];
        k = k + 1;
    }
    return 0;
}

fn l_add(d: u64, a: u64, b: u64) -> u64 {
    let j = 0;
    while j < 25 fuel 25 {
        if v_add(d * 25 + j, a * 25 + j, b * 25 + j) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

fn l_sub(d: u64, a: u64, b: u64) -> u64 {
    let j = 0;
    while j < 25 fuel 25 {
        if v_sub(d * 25 + j, a * 25 + j, b * 25 + j) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// d = a * -1 (Lin::scale by -1: checked_mul overflows only for MIN, as
// does 0 - v).
fn l_negate(d: u64, a: u64) -> u64 {
    let t = ck_push();
    l_zero(t);
    let r = l_sub(d, t, a);
    ck_pop();
    return r;
}

// d = a - 1 (Lin::add_const(-1)).
fn l_dec(d: u64, a: u64) -> u64 {
    l_copy(d, a);
    let t = ck_push();
    l_zero(t);
    ck_lw[t * CK_LW] = 1;
    let r = v_sub(d * 25, d * 25, t * 25);
    ck_pop();
    return r;
}

fn l_is_constant(a: u64) -> u64 {
    let j = 1;
    while j < 25 fuel 25 {
        if !v_is_zero(a * 25 + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn ck_push() -> u64 {
    if ck_tsp >= CK_T0 + CK_NT {
        exit(7);
    }
    ck_tsp = ck_tsp + 1;
    return ck_tsp - 1;
}

fn ck_pop() -> u64 {
    ck_tsp = ck_tsp - 1;
    return 0;
}

fn fact(d: u64, i: u64) -> u64 {
    return d * CK_PER + i;
}

// ---- diagnostics ----

fn put_name(s: u64, e: u64) -> u64 {
    put_src(s, e);
    return 0;
}

fn put_alias() -> u64 {
    if ck_naddr < 2 {
        return 0;
    }
    let ncls = 0;
    let j = 0;
    while j < ck_naddr fuel 8 {
        if ck_cls[j] + 1 > ncls {
            ncls = ck_cls[j] + 1;
        }
        j = j + 1;
    }
    let g = 0;
    while g < ncls fuel 8 {
        if g > 0 {
            put(' ');
            put('!');
            put('=');
            put(' ');
        }
        let first = 1;
        j = 0;
        while j < ck_naddr fuel 8 {
            if ck_cls[j] == g {
                if !first {
                    put(' ');
                    put('=');
                    put('=');
                    put(' ');
                }
                first = 0;
                let p = op_p0[ck_op] + ck_addr[j];
                put_name(pa_s[p], pa_e[p]);
            }
            j = j + 1;
        }
        g = g + 1;
    }
    if ncls > 2 {
        put(' ');
        put('(');
        put_src_word();
        put(')');
    }
    return 0;
}

var ck_pw: [u8; 8] = "pairwise";

fn put_src_word() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        put(ck_pw[i]);
        i = i + 1;
    }
    return 0;
}

// Record a diagnostic for the current operation and case; d is the Ctx
// whose path it reports, or NIL for none. Returns 1 (rejected).
fn ck_record(kind: u64, line: u64, op: u64, inv: u64, d: u64) -> u64 {
    if ck_nrec == 8192 {
        exit(7);
    }
    let r = arena_alloc(CK_REC_WORDS * 8);
    ck_recs[ck_nrec] = r;
    ck_nrec = ck_nrec + 1;
    store64(r, kind);
    store64(r + 8, line);
    store64(r + 16, op);
    store64(r + 24, inv);
    store64(r + 32, ck_mstmt);
    store64(r + 40, ck_mexpr);
    store64(r + 48, ck_mwhat);
    store64(r + 56, d);
    ck_mexpr = 0;
    ck_mwhat = 0;
    if op == NIL {
        return 1;
    }
    store64(r + 64, ck_naddr);
    let i = 0;
    while i < 8 fuel 8 {
        store64(r + 72 + 8 * i, ck_cls[i]);
        store64(r + 136 + 8 * i, ck_addr[i]);
        i = i + 1;
    }
    if d == NIL {
        return 1;
    }
    store64(r + 200, c_npath[d]);
    store64(r + 208, c_natoms[d]);
    store64(r + 216, c_nent[d]);
    i = 0;
    while i < 16 fuel 16 {
        store64(r + 224 + 8 * i, c_pst[d * 16 + i]);
        store64(r + 352 + 8 * i, c_ptk[d * 16 + i]);
        store64(r + 480 + 8 * i, c_ek0[d * 16 + i]);
        store64(r + 608 + 8 * i, c_ek1[d * 16 + i]);
        store64(r + 736 + 8 * i, c_eat[d * 16 + i]);
        i = i + 1;
    }
    i = 0;
    while i < 24 fuel 24 {
        store64(r + 864 + 8 * i, c_atk[d * 24 + i]);
        store64(r + 1056 + 8 * i, c_atx[d * 24 + i]);
        i = i + 1;
    }
    if kind == DK_CONSERVATION {
        i = 0;
        while i < CK_LW fuel CK_LW {
            store64(r + 1248 + 8 * i, ck_lw[ck_ml1 * CK_LW + i]);
            store64(r + 2848 + 8 * i, ck_lw[ck_ml2 * CK_LW + i]);
            i = i + 1;
        }
    }
    return 1;
}

fn ck_fail(kind: u64, inv: u64, d: u64) -> u64 {
    if ck_rec {
        return ck_record(kind, ck_line, ck_op, inv, d);
    }
    ck_word(10);
    ck_word(kind);
    put(' ');
    put_num(ck_line);
    put(' ');
    put_name(op_s[ck_op], op_e[ck_op]);
    put('|');
    if inv != NIL {
        put_name(inv_s[inv], inv_e[inv]);
    }
    put('|');
    put_alias();
    put('|');
    if d != NIL {
        let i = 0;
        while i < c_npath[d] fuel CK_MAX_PATH {
            if i > 0 {
                put(';');
                put(' ');
            }
            let s = c_pst[d * 16 + i];
            put_src(s_ts[s], s_te[s]);
            put(' ');
            put('-');
            put('>');
            put(' ');
            ck_word(8 - c_ptk[d * 16 + i]);
            i = i + 1;
        }
    }
    put('\n');
    return 1;
}

fn ck_limit(d: u64) -> u64 {
    return ck_fail(DK_LIMIT, NIL, d);
}

// ---- genesis ----

// An invariant expression in the all-zero state into Lin d's constant: 1
// when Rust's eval_const is None.
fn eval_const(id: u64, d: u64) -> u64 {
    let k = ek[id];
    if k == 0 {
        l_lit(d, id);
        return 0;
    }
    if k == 3 {
        l_zero(d);
        return 0;
    }
    let t = ck_push();
    let u = ck_push();
    let r = 0;
    if eval_const(e_a[id], t) {
        r = 1;
    } else if eval_const(e_b[id], u) {
        r = 1;
    } else {
        l_zero(d);
        if k == 5 {
            r = v_add(d * 25, t * 25, u * 25);
        } else {
            r = v_sub(d * 25, t * 25, u * 25);
        }
    }
    ck_pop();
    ck_pop();
    return r;
}

// CmpOp::holds on the constants of Lins l and r (0 Le 1 Lt 2 Ge 3 Gt 4 Eq 5 Ne).
fn cmp_holds(op: u64, l: u64, r: u64) -> u64 {
    let c = v_cmp(l * 25, r * 25);
    if op == 0 {
        return c != 2;
    }
    if op == 1 {
        return c == 0;
    }
    if op == 2 {
        return c != 0;
    }
    if op == 3 {
        return c == 2;
    }
    if op == 4 {
        return c == 1;
    }
    return c != 1;
}

fn check_genesis() -> u64 {
    let i = 0;
    while i < n_invs fuel MAX_INVS {
        if inv_kind[i] == 0 {
            let k = inv_a[i];
            while k < inv_a[i] + inv_b[i] fuel MAX_ATOMS {
                if ak[k] == 0 {
                    let l = ck_push();
                    let r = ck_push();
                    let holds = 0;
                    if !eval_const(a_y[k], l) {
                        if !eval_const(a_z[k], r) {
                            holds = cmp_holds(a_x[k], l, r);
                        }
                    }
                    ck_pop();
                    ck_pop();
                    if !holds && ck_rec {
                        ck_record(DK_GENESIS, inv_line[i], NIL, i, NIL);
                    } else if !holds {
                        ck_word(10);
                        ck_word(DK_GENESIS);
                        put(' ');
                        put_num(inv_line[i]);
                        put(' ');
                        put('|');
                        put_name(inv_s[i], inv_e[i]);
                        put('|');
                        put('|');
                        put('\n');
                    }
                }
                k = k + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- facts, atoms, entries ----

fn add_fact(d: u64, f: u64) -> u64 {
    if c_nfacts[d] >= CK_MAX_FACTS {
        ck_mwhat = 2;
        return ck_limit(d);
    }
    l_copy(fact(d, c_nfacts[d]), f);
    c_nfacts[d] = c_nfacts[d] + 1;
    return 0;
}

// A new symbolic value of kind k (0 param, 1 scalar, 2 map entry) into
// ck_out; facts 0 <= a <= max_u256.
fn new_atom(d: u64, k: u64, x: u64) -> u64 {
    if c_natoms[d] >= CK_MAX_ATOMS {
        ck_mwhat = 1;
        return ck_limit(d);
    }
    let a = c_natoms[d];
    c_atk[d * 24 + a] = k;
    c_atx[d * 24 + a] = x;
    c_natoms[d] = a + 1;
    let t = ck_push();
    l_var(t, a);
    if add_fact(d, t) {
        ck_pop();
        return 1;
    }
    let u = ck_push();
    let r = 0;
    if l_sub(u, CK_MAXL, t) {
        r = ck_limit(d);
    } else {
        r = add_fact(d, u);
    }
    ck_pop();
    ck_pop();
    ck_out = a;
    return r;
}

// The entry for map state st at keys k0, k1 (parameter indices) into ck_out.
fn entry(d: u64, st: u64, k0: u64, k1: u64) -> u64 {
    let r0 = ck_rep[k0];
    let r1 = NO_KEY;
    if k1 != NO_KEY {
        r1 = ck_rep[k1];
    }
    let i = 0;
    while i < c_nent[d] fuel CK_MAX_ENTRIES {
        let b = d * 16 + i;
        if c_est[b] == st && c_ek0[b] == r0 && c_ek1[b] == r1 {
            ck_out = i;
            return 0;
        }
        i = i + 1;
    }
    if c_nent[d] >= CK_MAX_ENTRIES {
        ck_mwhat = 3;
        return ck_limit(d);
    }
    if new_atom(d, 2, st) {
        return 1;
    }
    let a = ck_out;
    let n = c_nent[d];
    let b = d * 16 + n;
    c_est[b] = st;
    c_ek0[b] = r0;
    c_ek1[b] = r1;
    c_eat[b] = a;
    l_var(d * CK_PER + CK_EN + n, a);
    c_nent[d] = n + 1;
    ck_out = n;
    return 0;
}

fn assume_cmp(d: u64, op: u64, l: u64, r: u64) -> u64 {
    let rl = ck_push();
    let lr = ck_push();
    let t = ck_push();
    let res = 0;
    if l_sub(rl, r, l) {
        res = ck_limit(d);
    } else if l_sub(lr, l, r) {
        res = ck_limit(d);
    } else if op == 0 {
        res = add_fact(d, rl);
    } else if op == 1 {
        if l_dec(t, rl) {
            res = ck_limit(d);
        } else {
            res = add_fact(d, t);
        }
    } else if op == 2 {
        res = add_fact(d, lr);
    } else if op == 3 {
        if l_dec(t, lr) {
            res = ck_limit(d);
        } else {
            res = add_fact(d, t);
        }
    } else if op == 4 {
        res = add_fact(d, rl);
        if !res {
            res = add_fact(d, lr);
        }
    }
    ck_pop();
    ck_pop();
    ck_pop();
    return res;
}

fn copy_to_row(r: u64, l: u64) -> u64 {
    let b = p_row(0, r) * 8;
    let i = 0;
    while i < CK_LW fuel CK_LW {
        w[b + i] = ck_lw[l * CK_LW + i];
        i = i + 1;
    }
    return 0;
}

// Prove goal >= 0 on the path of Ctx d: 1 if proved.
fn prove(d: u64, goal: u64) -> u64 {
    st_obl = st_obl + 1;
    if l_is_constant(goal) {
        return !v_neg_sign(goal * 25);
    }
    let n = 0;
    let i = 0;
    while i < c_nfacts[d] fuel CK_MAX_FACTS {
        copy_to_row(n, fact(d, i));
        n = n + 1;
        i = i + 1;
    }
    let t = ck_push();
    let one = ck_push();
    l_zero(one);
    ck_lw[one * CK_LW] = 1;
    i = 0;
    while i < n_invs fuel MAX_INVS {
        if inv_kind[i] == 1 {
            l_var(t, c_satom[d * 16 + inv_b[i]]);
            let ok = 1;
            let e = 0;
            while e < c_nent[d] fuel CK_MAX_ENTRIES {
                let b = d * 16 + e;
                if c_est[b] == inv_a[i] {
                    let s = t * 25 + 1 + c_eat[b];
                    if v_sub(s, s, one * 25) {
                        ok = 0;
                    }
                }
                e = e + 1;
            }
            if ok {
                if n + 1 >= MAX_ROWS {
                    exit(8);
                }
                copy_to_row(n, t);
                n = n + 1;
            }
        }
        i = i + 1;
    }
    ck_pop();
    ck_pop();
    copy_to_row(n, goal);
    return prove_nonneg(n);
}

// ---- evaluation ----

// A u256 expression into Lin dst, discharging an obligation per + and -.
fn eval(d: u64, id: u64, dst: u64) -> u64 {
    let k = ek[id];
    if k == 0 {
        l_lit(dst, id);
        return 0;
    }
    if k == 1 {
        let pi = d * 6 + e_a[id];
        if c_patom[pi] == NIL {
            if new_atom(d, 0, e_a[id]) {
                return 1;
            }
            c_patom[pi] = ck_out;
        }
        l_var(dst, c_patom[pi]);
        return 0;
    }
    if k == 2 {
        l_copy(dst, d * CK_PER + CK_LO + e_a[id]);
        return 0;
    }
    if k == 3 {
        l_copy(dst, d * CK_PER + CK_SC + e_a[id]);
        return 0;
    }
    if k == 4 {
        if entry(d, e_a[id], e_b[id], e_c[id]) {
            return 1;
        }
        l_copy(dst, d * CK_PER + CK_EN + ck_out);
        return 0;
    }
    let l = ck_push();
    let r = ck_push();
    let v = ck_push();
    let res = 0;
    if eval(d, e_a[id], l) {
        res = 1;
    } else if eval(d, e_b[id], r) {
        res = 1;
    } else if k == 5 {
        if l_add(v, l, r) {
            res = ck_limit(d);
        } else if l_sub(l, CK_MAXL, v) {
            res = ck_limit(d);
        } else if !prove(d, l) {
            ck_mexpr = id + 1;
            res = ck_fail(DK_OVERFLOW, NIL, d);
        }
    } else {
        if l_sub(v, l, r) {
            res = ck_limit(d);
        } else if !prove(d, v) {
            ck_mexpr = id + 1;
            res = ck_fail(DK_UNDERFLOW, NIL, d);
        }
    }
    if !res {
        l_copy(dst, v);
    }
    ck_pop();
    ck_pop();
    ck_pop();
    return res;
}

// An invariant expression (scalars and literals) of Ctx d into dst.
fn eval_pure(d: u64, id: u64, dst: u64) -> u64 {
    let k = ek[id];
    if k == 0 {
        l_lit(dst, id);
        return 0;
    }
    if k == 3 {
        l_copy(dst, d * CK_PER + CK_SC + e_a[id]);
        return 0;
    }
    let l = ck_push();
    let r = ck_push();
    let res = 0;
    if eval_pure(d, e_a[id], l) {
        res = 1;
    } else if eval_pure(d, e_b[id], r) {
        res = 1;
    } else if k == 5 {
        if l_add(dst, l, r) {
            res = ck_limit(d);
        }
    } else if l_sub(dst, l, r) {
        res = ck_limit(d);
    }
    ck_pop();
    ck_pop();
    return res;
}

// Remove facts s..e of Ctx d.
fn drop_facts(d: u64, s: u64, e: u64) -> u64 {
    let n = c_nfacts[d];
    let i = e;
    while i < n fuel CK_MAX_FACTS {
        l_copy(fact(d, s + i - e), fact(d, i));
        i = i + 1;
    }
    c_nfacts[d] = n - (e - s);
    return 0;
}

// A condition's atoms a0..a0+n on Ctx d into c_sfalse[d] and the
// comparisons c_cop / Lins at CK_CM. Each comparison assumes the ones
// before it (conjunctions short-circuit); those assumptions are removed
// before returning.
fn eval_cond(d: u64, a0: u64, n: u64) -> u64 {
    c_sfalse[d] = 0;
    c_ncmp[d] = 0;
    let nsc = 0;
    let res = 0;
    let k = a0;
    while k < a0 + n fuel MAX_ATOMS {
        if ak[k] == 1 {
            let same = ck_rep[a_y[k]] == ck_rep[a_z[k]];
            if same != a_x[k] {
                c_sfalse[d] = 1;
                break;
            }
        } else {
            let c = c_ncmp[d];
            if c >= CK_MAX_CMPS {
                ck_mwhat = 5;
                res = ck_limit(d);
                break;
            }
            let l = d * CK_PER + CK_CM + 2 * c;
            if eval(d, a_y[k], l) {
                res = 1;
                break;
            }
            if eval(d, a_z[k], l + 1) {
                res = 1;
                break;
            }
            c_cop[d * 8 + c] = a_x[k];
            c_ncmp[d] = c + 1;
            let start = c_nfacts[d];
            if assume_cmp(d, a_x[k], l, l + 1) {
                res = 1;
                break;
            }
            ck_scs[nsc] = start;
            ck_sce[nsc] = c_nfacts[d];
            nsc = nsc + 1;
        }
        k = k + 1;
    }
    while nsc > 0 fuel 8 {
        nsc = nsc - 1;
        drop_facts(d, ck_scs[nsc], ck_sce[nsc]);
    }
    return res;
}

fn negate(op: u64) -> u64 {
    if op == 0 {
        return 3;
    }
    if op == 1 {
        return 2;
    }
    if op == 2 {
        return 1;
    }
    if op == 3 {
        return 0;
    }
    if op == 4 {
        return 5;
    }
    return 4;
}

// Copy Ctx d to d + 1 and record the branch.
fn fork(d: u64, s: u64, taken: u64) -> u64 {
    if c_npath[d] >= CK_MAX_PATH {
        ck_mwhat = 4;
        return ck_limit(d);
    }
    let e = d + 1;
    c_natoms[e] = c_natoms[d];
    let i = 0;
    while i < c_natoms[d] fuel CK_MAX_ATOMS {
        c_atk[e * 24 + i] = c_atk[d * 24 + i];
        c_atx[e * 24 + i] = c_atx[d * 24 + i];
        i = i + 1;
    }
    c_nfacts[e] = c_nfacts[d];
    i = 0;
    while i < c_nfacts[d] fuel CK_MAX_FACTS {
        l_copy(fact(e, i), fact(d, i));
        i = i + 1;
    }
    i = 0;
    while i < 6 fuel 6 {
        c_patom[e * 6 + i] = c_patom[d * 6 + i];
        i = i + 1;
    }
    i = 0;
    while i < n_states fuel 16 {
        c_satom[e * 16 + i] = c_satom[d * 16 + i];
        l_copy(e * CK_PER + CK_SC + i, d * CK_PER + CK_SC + i);
        i = i + 1;
    }
    c_nent[e] = c_nent[d];
    i = 0;
    while i < c_nent[d] fuel CK_MAX_ENTRIES {
        c_est[e * 16 + i] = c_est[d * 16 + i];
        c_ek0[e * 16 + i] = c_ek0[d * 16 + i];
        c_ek1[e * 16 + i] = c_ek1[d * 16 + i];
        c_eat[e * 16 + i] = c_eat[d * 16 + i];
        l_copy(e * CK_PER + CK_EN + i, d * CK_PER + CK_EN + i);
        i = i + 1;
    }
    i = 0;
    while i < MAX_LOCALS fuel MAX_LOCALS {
        l_copy(e * CK_PER + CK_LO + i, d * CK_PER + CK_LO + i);
        i = i + 1;
    }
    c_eff[e] = c_eff[d];
    i = 0;
    while i < c_npath[d] fuel CK_MAX_PATH {
        c_pst[e * 16 + i] = c_pst[d * 16 + i];
        c_ptk[e * 16 + i] = c_ptk[d * 16 + i];
        i = i + 1;
    }
    c_pst[e * 16 + i] = s;
    c_ptk[e * 16 + i] = taken;
    c_npath[e] = i + 1;
    return 0;
}

fn exec_assign(d: u64, s: u64) -> u64 {
    let rhs = ck_push();
    let cur = ck_push();
    let v = ck_push();
    let res = 0;
    if eval(d, s_f[s], rhs) {
        res = 1;
    } else {
        if s_a[s] == 0 {
            l_copy(cur, d * CK_PER + CK_SC + s_b[s]);
        } else if entry(d, s_b[s], s_c[s], s_d[s]) {
            res = 1;
        } else {
            l_copy(cur, d * CK_PER + CK_EN + ck_out);
        }
    }
    if !res {
        let aop = s_e[s];
        if aop == 0 {
            l_copy(v, rhs);
        } else if aop == 1 {
            if l_add(v, cur, rhs) {
                res = ck_limit(d);
            } else if l_sub(cur, CK_MAXL, v) {
                res = ck_limit(d);
            } else if !prove(d, cur) {
                res = ck_fail(DK_OVERFLOW, NIL, d);
            }
        } else {
            if l_sub(v, cur, rhs) {
                res = ck_limit(d);
            } else if !prove(d, v) {
                res = ck_fail(DK_UNDERFLOW, NIL, d);
            }
        }
    }
    if !res {
        if s_a[s] == 0 {
            l_copy(d * CK_PER + CK_SC + s_b[s], v);
        } else if entry(d, s_b[s], s_c[s], s_d[s]) {
            res = 1;
        } else {
            l_copy(d * CK_PER + CK_EN + ck_out, v);
        }
    }
    if !res {
        c_eff[d] = 1;
    }
    ck_pop();
    ck_pop();
    ck_pop();
    return res;
}

// Push continuation [a, b, ck_kst[kb + from .. kb + kn]]: its base; its
// length is 2 + kn - from.
fn ck_join(a: u64, b: u64, kb: u64, from: u64, kn: u64) -> u64 {
    let nb = ck_ktop;
    if nb + 2 + kn - from > CK_KST {
        exit(9);
    }
    ck_kst[nb] = a;
    ck_kst[nb + 1] = b;
    let i = from;
    while i < kn fuel CK_KST {
        ck_kst[nb + 2 + i - from] = ck_kst[kb + i];
        i = i + 1;
    }
    ck_ktop = nb + 2 + kn - from;
    return nb;
}

// Run the statement lists ck_kst[kb .. kb + kn] in order on Ctx d.
fn exec_seq(d: u64, kb: u64, kn: u64) -> u64 {
    let k = 0;
    while k < kn fuel CK_KST {
        let s = ck_kst[kb + k];
        while s != NIL fuel MAX_STMTS {
            ck_line = s_line[s];
            ck_mstmt = s;
            let t = sk[s];
            if t == 0 {
                if c_eff[d] {
                    return ck_fail(DK_RAE, NIL, d);
                }
                if eval_cond(d, s_a[s], s_b[s]) {
                    return 1;
                }
                if c_sfalse[d] {
                    return 0;
                }
                let i = 0;
                while i < c_ncmp[d] fuel CK_MAX_CMPS {
                    let l = d * CK_PER + CK_CM + 2 * i;
                    if assume_cmp(d, c_cop[d * 8 + i], l, l + 1) {
                        return 1;
                    }
                    i = i + 1;
                }
            } else if t == 1 {
                if eval(d, s_b[s], d * CK_PER + CK_LO + s_a[s]) {
                    return 1;
                }
            } else if t == 2 {
                if exec_assign(d, s) {
                    return 1;
                }
            } else {
                if eval_cond(d, s_a[s], s_b[s]) {
                    return 1;
                }
                let rest = s_next[s];
                let sf = c_sfalse[d];
                let nc = c_ncmp[d];
                if !sf {
                    if fork(d, s, 1) {
                        return 1;
                    }
                    let i = 0;
                    while i < nc fuel CK_MAX_CMPS {
                        let l = d * CK_PER + CK_CM + 2 * i;
                        if assume_cmp(d + 1, c_cop[d * 8 + i], l, l + 1) {
                            return 1;
                        }
                        i = i + 1;
                    }
                    let top = ck_ktop;
                    let nb = ck_join(s_c[s], rest, kb, k + 1, kn);
                    let r = exec_seq(d + 1, nb, 2 + kn - k - 1);
                    ck_ktop = top;
                    if r {
                        return 1;
                    }
                }
                if sf || nc != 0 {
                    if fork(d, s, 0) {
                        return 1;
                    }
                    if !sf && nc == 1 {
                        let l = d * CK_PER + CK_CM;
                        if assume_cmp(d + 1, negate(c_cop[d * 8]), l, l + 1) {
                            return 1;
                        }
                    }
                    let top = ck_ktop;
                    let nb = ck_join(s_d[s], rest, kb, k + 1, kn);
                    let r = exec_seq(d + 1, nb, 2 + kn - k - 1);
                    ck_ktop = top;
                    if r {
                        return 1;
                    }
                }
                return 0;
            }
            s = s_next[s];
        }
        k = k + 1;
    }
    st_paths = st_paths + 1;
    return ck_invariants(d);
}

fn ck_invariants(d: u64) -> u64 {
    ck_line = op_line[ck_op];
    let i = 0;
    while i < n_invs fuel MAX_INVS {
        if inv_kind[i] == 0 {
            let k = inv_a[i];
            while k < inv_a[i] + inv_b[i] fuel MAX_ATOMS {
                if ak[k] == 0 {
                    if check_scalar_atom(d, i, k) {
                        return 1;
                    }
                }
                k = k + 1;
            }
        } else if check_conserve(d, i) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// One comparison of a scalar invariant on the post-state of Ctx d.
fn check_scalar_atom(d: u64, inv: u64, k: u64) -> u64 {
    let l = ck_push();
    let r = ck_push();
    let rl = ck_push();
    let lr = ck_push();
    let res = 0;
    if eval_pure(d, a_y[k], l) {
        res = 1;
    } else if eval_pure(d, a_z[k], r) {
        res = 1;
    } else if l_sub(rl, r, l) {
        res = ck_limit(NIL);
    } else if l_sub(lr, l, r) {
        res = ck_limit(NIL);
    } else {
        // The goals assume_cmp would add to an empty Ctx, in order.
        let op = a_x[k];
        let g1 = NIL;
        let g2 = NIL;
        if op == 0 {
            g1 = rl;
        } else if op == 1 {
            if l_dec(rl, rl) {
                res = ck_limit(NIL);
            }
            g1 = rl;
        } else if op == 2 {
            g1 = lr;
        } else if op == 3 {
            if l_dec(lr, lr) {
                res = ck_limit(NIL);
            }
            g1 = lr;
        } else if op == 4 {
            g1 = rl;
            g2 = lr;
        }
        if !res && g1 != NIL {
            if !prove(d, g1) {
                res = ck_fail(DK_INVARIANT, inv, d);
            } else if g2 != NIL {
                if !prove(d, g2) {
                    res = ck_fail(DK_INVARIANT, inv, d);
                }
            }
        }
    }
    ck_pop();
    ck_pop();
    ck_pop();
    ck_pop();
    return res;
}

fn check_conserve(d: u64, inv: u64) -> u64 {
    let dmap = ck_push();
    let dd = ck_push();
    let t = ck_push();
    let dsc = ck_push();
    let res = 0;
    l_zero(dmap);
    let e = 0;
    while e < c_nent[d] fuel CK_MAX_ENTRIES {
        let b = d * 16 + e;
        if c_est[b] == inv_a[inv] && !res {
            l_var(t, c_eat[b]);
            if l_sub(dd, d * CK_PER + CK_EN + e, t) {
                res = ck_limit(d);
            } else if l_add(dmap, dmap, dd) {
                res = ck_limit(d);
            }
        }
        e = e + 1;
    }
    if !res {
        let s = inv_b[inv];
        l_var(t, c_satom[d * 16 + s]);
        if l_sub(dsc, d * CK_PER + CK_SC + s, t) {
            res = ck_limit(d);
        } else if l_sub(dd, dmap, dsc) {
            res = ck_limit(d);
        } else {
            let zero = 0;
            if l_is_constant(dd) {
                zero = v_is_zero(dd * 25);
            }
            if !zero {
                let up = prove(d, dd);
                if l_negate(t, dd) {
                    res = ck_limit(d);
                } else {
                    let down = prove(d, t);
                    if !(up && down) {
                        ck_ml1 = dmap;
                        ck_ml2 = dsc;
                        res = ck_fail(DK_CONSERVATION, inv, d);
                    }
                }
            }
        }
    }
    ck_pop();
    ck_pop();
    ck_pop();
    ck_pop();
    return res;
}

// ---- operations and alias cases ----

fn run_case() -> u64 {
    c_natoms[0] = 0;
    c_nfacts[0] = 0;
    c_nent[0] = 0;
    c_eff[0] = 0;
    c_npath[0] = 0;
    let i = 0;
    while i < 6 fuel 6 {
        c_patom[i] = NIL;
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        c_satom[i] = 0;
        l_zero(CK_SC + i);
        i = i + 1;
    }
    i = 0;
    while i < MAX_LOCALS fuel MAX_LOCALS {
        l_zero(CK_LO + i);
        i = i + 1;
    }
    i = 0;
    while i < n_states fuel 16 {
        if st_kind[i] == 0 {
            if new_atom(0, 1, i) {
                return 1;
            }
            c_satom[i] = ck_out;
            l_var(CK_SC + i, ck_out);
        }
        i = i + 1;
    }
    i = 0;
    while i < n_invs fuel MAX_INVS {
        if inv_kind[i] == 0 {
            let k = inv_a[i];
            while k < inv_a[i] + inv_b[i] fuel MAX_ATOMS {
                if ak[k] == 0 {
                    let l = ck_push();
                    let r = ck_push();
                    let res = 0;
                    if eval_pure(0, a_y[k], l) {
                        res = 1;
                    } else if eval_pure(0, a_z[k], r) {
                        res = 1;
                    } else {
                        res = assume_cmp(0, a_x[k], l, r);
                    }
                    ck_pop();
                    ck_pop();
                    if res {
                        return 1;
                    }
                }
                k = k + 1;
            }
        }
        i = i + 1;
    }
    ck_ktop = 1;
    ck_kst[0] = op_body[ck_op];
    return exec_seq(0, 0, 1);
}

// Set partitions of the address parameters as restricted growth strings,
// newest class first so the all-distinct case comes first.
fn partitions(i: u64, used: u64) -> u64 {
    if i == ck_naddr {
        let j = 0;
        while j < ck_naddr fuel 8 {
            let first = j;
            let m = 0;
            while m < j fuel 8 {
                if ck_cls[m] == ck_cls[j] && first == j {
                    first = m;
                }
                m = m + 1;
            }
            ck_rep[ck_addr[j]] = ck_addr[first];
            j = j + 1;
        }
        st_cases = st_cases + 1;
        return run_case();
    }
    let g = used + 1;
    while g > 0 fuel 9 {
        g = g - 1;
        ck_cls[i] = g;
        let nu = used;
        if g == used {
            nu = used + 1;
        }
        if partitions(i + 1, nu) {
            return 1;
        }
    }
    return 0;
}

fn check_op(o: u64) -> u64 {
    ck_op = o;
    ck_line = op_line[o];
    ck_naddr = 0;
    let i = 0;
    while i < op_np[o] fuel MAX_PARAMS {
        ck_rep[i] = i;
        if pa_ty[op_p0[o] + i] == 0 {
            ck_addr[ck_naddr] = i;
            ck_naddr = ck_naddr + 1;
        }
        i = i + 1;
    }
    return partitions(0, 0);
}

fn check() -> u64 {
    ck_init();
    check_genesis();
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        st_ops = st_ops + 1;
        check_op(o);
        o = o + 1;
    }
    if ck_rec {
        return 0;
    }
    ck_word(9);
    put_num(st_ops);
    put(' ');
    put_num(st_cases);
    put(' ');
    put_num(st_paths);
    put(' ');
    put_num(st_obl);
    put('\n');
    return 0;
}
