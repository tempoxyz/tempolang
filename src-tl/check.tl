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

const CK_MAX_FACTS = 128;
const CK_MAX_ENTRIES = 32;
const CK_MAX_PATH = 16;
const CK_MAX_CMPS = 8;
const CK_MAX_ATOMS = 48;
// Slots of a Lin: its constant, then CK_MAX_ATOMS coefficients.
const CK_LS = 49;
const CK_DEPTHS = 18;
const CK_LW = 392;
// Lins of one depth: 128 facts, 32 scalars, 32 entry values, 8 locals, 8
// comparison pairs.
const CK_PER = 216;
const CK_SC = 128;
const CK_EN = 160;
const CK_LO = 192;
const CK_CM = 200;
// Temporaries after the depths, used as a stack by eval; the last is
// max_u256.
const CK_T0 = 3888;
const CK_NT = 1023;
const CK_MAXL = 4911;
const CK_NLINS = 4912;
const CK_WORDS = 1925504;
// Key terms of one operation (check.rs N_TERMS): its parameters 0..6, then
// its constant and cell keys 8..16 (op_t0/op_nt into tm_k).
const CK_NTERMS = 16;
const CK_KST = 4096;

// Diagnostic kinds (diag::Kind).
const DK_UNDERFLOW = 0;
const DK_OVERFLOW = 1;
const DK_INVARIANT = 2;
const DK_GUARD = 3;
const DK_CONSERVATION = 4;
const DK_RAE = 5;
const DK_GENESIS = 6;
const DK_LIMIT = 7;

var ck_names: [u8; 128] = "underflowoverflowinvariantguardconservationrequire_after_effectgenesislimitthenelsestats diag ";
var ck_no: [u64; 13];
var ck_nl: [u64; 13];

var ck_lw: [u64; CK_WORDS];
var ck_tsp: u64;

// Per depth.
var c_natoms: [u64; CK_DEPTHS];
var c_atk: [u64; 864];
var c_atx: [u64; 864];
var c_nfacts: [u64; CK_DEPTHS];
var c_patom: [u64; 144];
var c_satom: [u64; 576];
// The atom of sum(m)'s pre-state value for each map m an invariant sums,
// else NIL (Ctx::sum_atom).
var c_sumat: [u64; 576];
// Bit s: state s was written on this path.
var c_wr: [u64; CK_DEPTHS];
var c_nent: [u64; CK_DEPTHS];
var c_est: [u64; 576];
var c_ek0: [u64; 576];
var c_ek1: [u64; 576];
var c_eat: [u64; 576];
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
// Each key term's class representative, and the constant (an index into
// cn_*) of each representative's class, or NIL.
var ck_rep: [u64; CK_NTERMS];
var ck_cval: [u64; CK_NTERMS];
// The alias case's key terms: id (a parameter index, or 6 plus an index
// into the op's terms), type (pa_ty codes), constant or NIL, and class.
var ck_nt: u64;
var ck_tid: [u64; CK_NTERMS];
var ck_tty: [u64; CK_NTERMS];
var ck_tcv: [u64; CK_NTERMS];
var ck_cls: [u64; CK_NTERMS];
var ck_out: u64;

// Message parts for tlc check's rendered diagnostics (src-tl/tlc.tl): with
// ck_rec set, ck_fail and check_genesis append a record (tlc_rec_* layout)
// instead of printing, and check() prints no stats line. ck_mstmt is the
// statement being executed, ck_mexpr the failing expression plus one (0 for
// a statement), ck_mwhat the limit's subject (0 a coefficient), ck_ml1 and
// ck_ml2 a conservation diagnostic's sum and scalar deltas.
// Byte offsets in a record: header words 0..9, path 224.. and 352..,
// entries' keys and atoms, atoms' kinds and payloads, the two conservation
// Lins, then the alias case.
const CK_R_K0 = 480;
const CK_R_K1 = 736;
const CK_R_AT = 992;
const CK_R_ATK = 1248;
const CK_R_ATX = 1632;
const CK_R_ML1 = 2016;
const CK_R_ML2 = 5152;
const CK_R_NT = 8288;
const CK_R_CLS = 8296;
const CK_R_TID = 8424;
const CK_R_TTY = 8552;
const CK_REC_WORDS = 1088;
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
    // underflow overflow invariant guard conservation require_after_effect genesis limit then else "stats " "diag "
    ck_nl[0] = 9;
    ck_nl[1] = 8;
    ck_nl[2] = 9;
    ck_nl[3] = 5;
    ck_nl[4] = 12;
    ck_nl[5] = 20;
    ck_nl[6] = 7;
    ck_nl[7] = 5;
    ck_nl[8] = 4;
    ck_nl[9] = 4;
    ck_nl[10] = 6;
    ck_nl[11] = 5;
    let i = 0;
    let o = 0;
    while i < 12 fuel 12 {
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

// ---- Lins: Lin L's value j (0 the constant, 1 + i coefficient i) is slot L * CK_LS + j ----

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
    ck_lw[(d * CK_LS + 1 + v) * 8] = 1;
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
    while j < CK_LS fuel CK_LS {
        if v_add(d * CK_LS + j, a * CK_LS + j, b * CK_LS + j) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

fn l_sub(d: u64, a: u64, b: u64) -> u64 {
    let j = 0;
    while j < CK_LS fuel CK_LS {
        if v_sub(d * CK_LS + j, a * CK_LS + j, b * CK_LS + j) {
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
    let r = v_sub(d * CK_LS, d * CK_LS, t * CK_LS);
    ck_pop();
    return r;
}

fn l_is_constant(a: u64) -> u64 {
    let j = 1;
    while j < CK_LS fuel CK_LS {
        if !v_is_zero(a * CK_LS + j) {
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

// Key term id of operation op by name (Checker::term_name): a parameter,
// a constant, or a cell state[param].
fn put_term(op: u64, id: u64) -> u64 {
    if id < MAX_PARAMS {
        return ck_put_key(op, id);
    }
    return ck_put_key(op, tm_k[op_t0[op] + id - MAX_PARAMS]);
}

var ck_aty: [u64; 3];
var ck_seen: [u64; CK_NTERMS];

// Checker::alias_text: per key type (address, bytes32, u64) with at least
// two terms, its classes in order of first appearance joined by " != ",
// each class's names by " == ", " (pairwise)" past two classes; groups
// joined by "; ".
fn put_alias() -> u64 {
    ck_aty[0] = 0;
    ck_aty[1] = 3;
    ck_aty[2] = 2;
    let ng = 0;
    let t = 0;
    while t < 3 fuel 3 {
        let ty = ck_aty[t];
        let nm = 0;
        let nseen = 0;
        let j = 0;
        while j < ck_nt fuel CK_NTERMS {
            if ck_tty[j] == ty {
                nm = nm + 1;
                let f = 0;
                let q = 0;
                while q < nseen fuel CK_NTERMS {
                    if ck_seen[q] == ck_cls[j] {
                        f = 1;
                    }
                    q = q + 1;
                }
                if !f {
                    ck_seen[nseen] = ck_cls[j];
                    nseen = nseen + 1;
                }
            }
            j = j + 1;
        }
        if nm >= 2 {
            if ng > 0 {
                put(';');
                put(' ');
            }
            ng = ng + 1;
            let q = 0;
            while q < nseen fuel CK_NTERMS {
                if q > 0 {
                    put(' ');
                    put('!');
                    put('=');
                    put(' ');
                }
                let first = 1;
                j = 0;
                while j < ck_nt fuel CK_NTERMS {
                    if ck_tty[j] == ty && ck_cls[j] == ck_seen[q] {
                        if !first {
                            put(' ');
                            put('=');
                            put('=');
                            put(' ');
                        }
                        first = 0;
                        put_term(ck_op, ck_tid[j]);
                    }
                    j = j + 1;
                }
                q = q + 1;
            }
            if nseen > 2 {
                put(' ');
                put('(');
                put_src_word();
                put(')');
            }
        }
        t = t + 1;
    }
    return 0;
}

// 1 if the alias case has an aliasing text (a key type with two terms).
fn ck_alias_any() -> u64 {
    let t = 0;
    while t < 4 fuel 4 {
        let n = 0;
        let j = 0;
        while j < ck_nt fuel CK_NTERMS {
            if ck_tty[j] == t {
                n = n + 1;
            }
            j = j + 1;
        }
        if t != 1 && n >= 2 {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// KeyRef k of operation op in tl syntax (Program::key_text).
fn ck_put_key(op: u64, k: u64) -> u64 {
    if k < KEY_CONST {
        let p = op_p0[op] + k;
        put_name(pa_s[p], pa_e[p]);
        return 0;
    }
    if k < KEY_CELL {
        put_name(cn_s[k - KEY_CONST], cn_e[k - KEY_CONST]);
        return 0;
    }
    let st = (k - KEY_CELL) >> 3;
    let p = op_p0[op] + ((k - KEY_CELL) & 7);
    put_name(st_s[st], st_e[st]);
    put('[');
    put_name(pa_s[p], pa_e[p]);
    put(']');
    return 0;
}

// Restore a record's alias case (ck_record's words 560..) for put_alias.
fn ck_alias_load(r: u64) -> u64 {
    ck_op = load64(r + 16);
    ck_nt = load64(r + CK_R_NT);
    let i = 0;
    while i < CK_NTERMS fuel CK_NTERMS {
        ck_cls[i] = load64(r + CK_R_CLS + 8 * i);
        ck_tid[i] = load64(r + CK_R_TID + 8 * i);
        ck_tty[i] = load64(r + CK_R_TTY + 8 * i);
        i = i + 1;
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
    // Word 8 holds 2 when the case has an aliasing text (tlc.tl prints it).
    store64(r + 64, 2 * ck_alias_any());
    store64(r + CK_R_NT, ck_nt);
    let i = 0;
    while i < CK_NTERMS fuel CK_NTERMS {
        store64(r + CK_R_CLS + 8 * i, ck_cls[i]);
        store64(r + CK_R_TID + 8 * i, ck_tid[i]);
        store64(r + CK_R_TTY + 8 * i, ck_tty[i]);
        i = i + 1;
    }
    if d == NIL {
        return 1;
    }
    store64(r + 200, c_npath[d]);
    store64(r + 208, c_natoms[d]);
    store64(r + 216, c_nent[d]);
    i = 0;
    while i < CK_MAX_PATH fuel CK_MAX_PATH {
        store64(r + 224 + 8 * i, c_pst[d * 16 + i]);
        store64(r + 352 + 8 * i, c_ptk[d * 16 + i]);
        i = i + 1;
    }
    i = 0;
    while i < CK_MAX_ENTRIES fuel CK_MAX_ENTRIES {
        store64(r + CK_R_K0 + 8 * i, c_ek0[d * CK_MAX_ENTRIES + i]);
        store64(r + CK_R_K1 + 8 * i, c_ek1[d * CK_MAX_ENTRIES + i]);
        store64(r + CK_R_AT + 8 * i, c_eat[d * CK_MAX_ENTRIES + i]);
        i = i + 1;
    }
    i = 0;
    while i < CK_MAX_ATOMS fuel CK_MAX_ATOMS {
        store64(r + CK_R_ATK + 8 * i, c_atk[d * CK_MAX_ATOMS + i]);
        store64(r + CK_R_ATX + 8 * i, c_atx[d * CK_MAX_ATOMS + i]);
        i = i + 1;
    }
    if kind == DK_CONSERVATION {
        i = 0;
        while i < CK_LW fuel CK_LW {
            store64(r + CK_R_ML1 + 8 * i, ck_lw[ck_ml1 * CK_LW + i]);
            store64(r + CK_R_ML2 + 8 * i, ck_lw[ck_ml2 * CK_LW + i]);
            i = i + 1;
        }
    }
    return 1;
}

fn ck_fail(kind: u64, inv: u64, d: u64) -> u64 {
    if ck_rec {
        return ck_record(kind, ck_line, ck_op, inv, d);
    }
    ck_word(11);
    ck_word(kind);
    put(' ');
    put_num(ck_line);
    put(' ');
    put_name(op_s[ck_op], op_e[ck_op]);
    put('|');
    if kind == DK_GUARD {
        put_name(gd_s[inv], gd_e[inv]);
    } else if inv != NIL {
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
            ck_word(9 - c_ptk[d * 16 + i]);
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
    if k == 3 || k == 7 {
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
            r = v_add(d * CK_LS, t * CK_LS, u * CK_LS);
        } else {
            r = v_sub(d * CK_LS, t * CK_LS, u * CK_LS);
        }
    }
    ck_pop();
    ck_pop();
    return r;
}

// CmpOp::holds on the constants of Lins l and r (0 Le 1 Lt 2 Ge 3 Gt 4 Eq 5 Ne).
fn cmp_holds(op: u64, l: u64, r: u64) -> u64 {
    let c = v_cmp(l * CK_LS, r * CK_LS);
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
                        ck_word(11);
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
    c_atk[d * CK_MAX_ATOMS + a] = k;
    c_atx[d * CK_MAX_ATOMS + a] = x;
    c_natoms[d] = a + 1;
    let t = ck_push();
    l_var(t, a);
    if add_fact(d, t) {
        ck_pop();
        return 1;
    }
    // Every value is a u256; a bool cell is 0 or 1, a u64 parameter at
    // most 2^64 - 1.
    let u = ck_push();
    let tp = ck_push();
    let top = CK_MAXL;
    if k != 0 && st_bool[x] {
        l_zero(tp);
        ck_lw[tp * CK_LW] = 1;
        top = tp;
    } else if k == 0 && pa_ty[op_p0[ck_op] + x] == 2 {
        l_zero(tp);
        ck_lw[tp * CK_LW] = U64_MAX;
        top = tp;
    }
    let r = 0;
    if l_sub(u, top, t) {
        r = ck_limit(d);
    } else {
        r = add_fact(d, u);
    }
    ck_pop();
    ck_pop();
    ck_pop();
    ck_out = a;
    return r;
}

// The representative term of KeyRef k (Checker::key_rep), or NO_KEY.
fn key_rep(k: u64) -> u64 {
    if k == NO_KEY {
        return NO_KEY;
    }
    if k < KEY_CONST {
        return ck_rep[k];
    }
    let i = 0;
    while i < op_nt[ck_op] fuel 8 {
        if tm_k[op_t0[ck_op] + i] == k {
            return ck_rep[MAX_PARAMS + i];
        }
        i = i + 1;
    }
    exit(7);
    return NO_KEY;
}

// 1 if KeyRef k is a cell key whose state Ctx d has written.
fn cell_written(d: u64, k: u64) -> u64 {
    if k == NO_KEY || k < KEY_CELL {
        return 0;
    }
    return (c_wr[d] >> ((k - KEY_CELL) >> 3)) & 1;
}

// The entry for map state st at KeyRefs k0, k1 into ck_out. A cell key read
// after a write to its state on this path is a limit (ck_mwhat 1000 + the
// key).
fn entry(d: u64, st: u64, k0: u64, k1: u64) -> u64 {
    if cell_written(d, k0) {
        ck_mwhat = 1000 + k0;
        return ck_limit(d);
    }
    if cell_written(d, k1) {
        ck_mwhat = 1000 + k1;
        return ck_limit(d);
    }
    let r0 = key_rep(k0);
    let r1 = key_rep(k1);
    let i = 0;
    while i < c_nent[d] fuel CK_MAX_ENTRIES {
        let b = d * CK_MAX_ENTRIES + i;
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
    let b = d * CK_MAX_ENTRIES + n;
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
        return !v_neg_sign(goal * CK_LS);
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
            l_var(t, c_satom[d * 32 + inv_b[i]]);
            let ok = 1;
            let e = 0;
            while e < c_nent[d] fuel CK_MAX_ENTRIES {
                let b = d * CK_MAX_ENTRIES + e;
                if c_est[b] == inv_a[i] {
                    let s = t * CK_LS + 1 + c_eat[b];
                    if v_sub(s, s, one * CK_LS) {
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
    // Likewise for every map an invariant sums: distinct entries add up to
    // at most sum(m)'s pre-state value.
    i = 0;
    while i < 32 fuel 32 {
        if c_sumat[d * 32 + i] != NIL {
            l_var(t, c_sumat[d * 32 + i]);
            let ok = 1;
            let e = 0;
            while e < c_nent[d] fuel CK_MAX_ENTRIES {
                let b = d * CK_MAX_ENTRIES + e;
                if c_est[b] == i {
                    let s = t * CK_LS + 1 + c_eat[b];
                    if v_sub(s, s, one * CK_LS) {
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
        // A key-typed parameter is a key term: equal ones share one value,
        // and one equal to a constant is that constant.
        let p = e_a[id];
        if pa_ty[op_p0[ck_op] + p] != 1 {
            p = ck_rep[p];
            if ck_cval[p] != NIL {
                l_lit(dst, CN_SLOT + ck_cval[p]);
                return 0;
            }
        }
        let pi = d * MAX_PARAMS + p;
        if c_patom[pi] == NIL {
            if new_atom(d, 0, p) {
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

// sum(m) now on Ctx d into dst: its pre-state atom plus the change of every
// entry of m the path touched (other entries are unchanged).
fn sum_now(d: u64, m: u64, dst: u64) -> u64 {
    l_var(dst, c_sumat[d * 32 + m]);
    let t = ck_push();
    let dd = ck_push();
    let res = 0;
    let e = 0;
    while e < c_nent[d] fuel CK_MAX_ENTRIES {
        let b = d * CK_MAX_ENTRIES + e;
        if c_est[b] == m && !res {
            l_var(t, c_eat[b]);
            if l_sub(dd, d * CK_PER + CK_EN + e, t) {
                res = ck_limit(d);
            } else if l_add(dst, dst, dd) {
                res = ck_limit(d);
            }
        }
        e = e + 1;
    }
    ck_pop();
    ck_pop();
    return res;
}

// The maps a linear invariant's expression id sums, each once, in order:
// an atom for each into c_sumat of Ctx 0 (Checker::run_case).
fn sum_atoms(id: u64) -> u64 {
    let k = ek[id];
    if k == 7 {
        let m = e_a[id];
        if c_sumat[m] != NIL {
            return 0;
        }
        if c_natoms[0] >= CK_MAX_ATOMS {
            ck_mwhat = 1;
            return ck_limit(0);
        }
        let a = c_natoms[0];
        c_atk[a] = 3;
        c_atx[a] = m;
        c_natoms[0] = a + 1;
        let t = ck_push();
        l_var(t, a);
        let r = add_fact(0, t);
        ck_pop();
        c_sumat[m] = a;
        return r;
    }
    if k == 5 || k == 6 {
        if sum_atoms(e_a[id]) {
            return 1;
        }
        return sum_atoms(e_b[id]);
    }
    return 0;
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
    if k == 7 {
        return sum_now(d, e_a[id], dst);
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
        c_atk[e * CK_MAX_ATOMS + i] = c_atk[d * CK_MAX_ATOMS + i];
        c_atx[e * CK_MAX_ATOMS + i] = c_atx[d * CK_MAX_ATOMS + i];
        i = i + 1;
    }
    c_nfacts[e] = c_nfacts[d];
    i = 0;
    while i < c_nfacts[d] fuel CK_MAX_FACTS {
        l_copy(fact(e, i), fact(d, i));
        i = i + 1;
    }
    i = 0;
    while i < MAX_PARAMS fuel MAX_PARAMS {
        c_patom[e * MAX_PARAMS + i] = c_patom[d * MAX_PARAMS + i];
        i = i + 1;
    }
    i = 0;
    while i < n_states fuel 32 {
        c_satom[e * 32 + i] = c_satom[d * 32 + i];
        c_sumat[e * 32 + i] = c_sumat[d * 32 + i];
        l_copy(e * CK_PER + CK_SC + i, d * CK_PER + CK_SC + i);
        i = i + 1;
    }
    c_nent[e] = c_nent[d];
    i = 0;
    while i < c_nent[d] fuel CK_MAX_ENTRIES {
        c_est[e * CK_MAX_ENTRIES + i] = c_est[d * CK_MAX_ENTRIES + i];
        c_ek0[e * CK_MAX_ENTRIES + i] = c_ek0[d * CK_MAX_ENTRIES + i];
        c_ek1[e * CK_MAX_ENTRIES + i] = c_ek1[d * CK_MAX_ENTRIES + i];
        c_eat[e * CK_MAX_ENTRIES + i] = c_eat[d * CK_MAX_ENTRIES + i];
        l_copy(e * CK_PER + CK_EN + i, d * CK_PER + CK_EN + i);
        i = i + 1;
    }
    i = 0;
    while i < MAX_LOCALS fuel MAX_LOCALS {
        l_copy(e * CK_PER + CK_LO + i, d * CK_PER + CK_LO + i);
        i = i + 1;
    }
    c_eff[e] = c_eff[d];
    c_wr[e] = c_wr[d];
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

// Before a write to state st: every guard instance of the op on st must be
// implied by the path's facts (Checker::check_guards).
fn check_guards(d: u64, st: u64) -> u64 {
    let i = op_g0[ck_op];
    while i < op_g0[ck_op] + op_ng[ck_op] fuel MAX_GUARDS {
        let g = og_g[i];
        if (gd_mask[g] >> st) & 1 {
            if eval_cond(d, og_a0[i], og_n[i]) {
                return 1;
            }
            let holds = !c_sfalse[d];
            let c = 0;
            while c < c_ncmp[d] && holds fuel CK_MAX_CMPS {
                let l = d * CK_PER + CK_CM + 2 * c;
                let h = implied(d, c_cop[d * 8 + c], l, l + 1);
                if h == 2 {
                    return 1;
                }
                holds = h;
                c = c + 1;
            }
            if !holds {
                return ck_fail(DK_GUARD, g, d);
            }
        }
        i = i + 1;
    }
    return 0;
}

// Whether Ctx d's facts imply l op r: 1 yes, 0 no, 2 rejected (a limit).
fn implied(d: u64, op: u64, l: u64, r: u64) -> u64 {
    let rl = ck_push();
    let lr = ck_push();
    let res = 0;
    if op == 5 {
        // l != r holds when l > r or l < r is implied.
        if l_sub(lr, l, r) {
            res = 2;
        } else if l_dec(lr, lr) {
            res = 2;
        } else if prove(d, lr) {
            res = 1;
        } else if l_sub(rl, r, l) {
            res = 2;
        } else if l_dec(rl, rl) {
            res = 2;
        } else {
            res = prove(d, rl);
        }
    } else if l_sub(rl, r, l) {
        res = 3;
    } else if l_sub(lr, l, r) {
        res = 3;
    } else {
        // The goals assume_cmp adds to an empty Ctx, in order.
        let g1 = NIL;
        let g2 = NIL;
        if op == 0 {
            g1 = rl;
        } else if op == 1 {
            if l_dec(rl, rl) {
                res = 3;
            }
            g1 = rl;
        } else if op == 2 {
            g1 = lr;
        } else if op == 3 {
            if l_dec(lr, lr) {
                res = 3;
            }
            g1 = lr;
        } else {
            g1 = rl;
            g2 = lr;
        }
        if res == 0 {
            res = 1;
            if !prove(d, g1) {
                res = 0;
            } else if g2 != NIL && !prove(d, g2) {
                res = 0;
            }
        }
    }
    ck_pop();
    ck_pop();
    // Rust reports a limit in the goals' empty Ctx (no path).
    if res == 2 {
        ck_limit(d);
    } else if res == 3 {
        ck_limit(NIL);
        res = 2;
    }
    return res;
}

fn exec_assign(d: u64, s: u64) -> u64 {
    let st = s_b[s];
    if check_guards(d, st) {
        return 1;
    }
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
        c_wr[d] = c_wr[d] | (1 << st);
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
        let b = d * CK_MAX_ENTRIES + e;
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
        l_var(t, c_satom[d * 32 + s]);
        if l_sub(dsc, d * CK_PER + CK_SC + s, t) {
            res = ck_limit(d);
        } else if l_sub(dd, dmap, dsc) {
            res = ck_limit(d);
        } else {
            let zero = 0;
            if l_is_constant(dd) {
                zero = v_is_zero(dd * CK_LS);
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
    c_wr[0] = 0;
    c_npath[0] = 0;
    let i = 0;
    while i < MAX_PARAMS fuel MAX_PARAMS {
        c_patom[i] = NIL;
        i = i + 1;
    }
    i = 0;
    while i < 32 fuel 32 {
        c_satom[i] = 0;
        c_sumat[i] = NIL;
        l_zero(CK_SC + i);
        i = i + 1;
    }
    i = 0;
    while i < MAX_LOCALS fuel MAX_LOCALS {
        l_zero(CK_LO + i);
        i = i + 1;
    }
    i = 0;
    while i < n_states fuel 32 {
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
                    if sum_atoms(a_y[k]) {
                        return 1;
                    }
                    if sum_atoms(a_z[k]) {
                        return 1;
                    }
                }
                k = k + 1;
            }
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

// 1 if constants a and b have equal values.
fn ck_cn_eq(a: u64, b: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        if limb[(CN_SLOT + a) * 4 + k] != limb[(CN_SLOT + b) * 4 + k] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Set partitions of the key terms as restricted growth strings, newest
// class first so the all-distinct case comes first, joining only terms of
// one type and never two different constants; equal constants must share a
// class.
fn partitions(i: u64, used: u64) -> u64 {
    if i == ck_nt {
        let a = 0;
        while a < ck_nt fuel CK_NTERMS {
            let b = a + 1;
            while b < ck_nt fuel CK_NTERMS {
                if ck_tcv[a] != NIL && ck_tcv[b] != NIL && ck_cls[a] != ck_cls[b] {
                    if ck_cn_eq(ck_tcv[a], ck_tcv[b]) {
                        return 0;
                    }
                }
                b = b + 1;
            }
            a = a + 1;
        }
        let j = 0;
        while j < ck_nt fuel CK_NTERMS {
            let first = j;
            let m = 0;
            while m < j fuel CK_NTERMS {
                if ck_cls[m] == ck_cls[j] && first == j {
                    first = m;
                }
                m = m + 1;
            }
            ck_rep[ck_tid[j]] = ck_tid[first];
            j = j + 1;
        }
        j = 0;
        while j < ck_nt fuel CK_NTERMS {
            if ck_tcv[j] != NIL {
                ck_cval[ck_rep[ck_tid[j]]] = ck_tcv[j];
            }
            j = j + 1;
        }
        st_cases = st_cases + 1;
        let r = run_case();
        j = 0;
        while j < ck_nt fuel CK_NTERMS {
            ck_cval[ck_tid[j]] = NIL;
            j = j + 1;
        }
        return r;
    }
    let g = used + 1;
    while g > 0 fuel 15 {
        g = g - 1;
        let skip = 0;
        if g < used {
            let first = NIL;
            let k = 0;
            while k < i fuel CK_NTERMS {
                if ck_cls[k] == g {
                    if first == NIL {
                        first = k;
                    }
                    if ck_tcv[i] != NIL && ck_tcv[k] != NIL {
                        if !ck_cn_eq(ck_tcv[i], ck_tcv[k]) {
                            skip = 1;
                        }
                    }
                }
                k = k + 1;
            }
            if ck_tty[first] != ck_tty[i] {
                skip = 1;
            }
        }
        if !skip {
            ck_cls[i] = g;
            let nu = used;
            if g == used {
                nu = used + 1;
            }
            if partitions(i + 1, nu) {
                return 1;
            }
        }
    }
    return 0;
}

// Key terms: key-typed parameters first (so a class's representative is a
// parameter whenever it holds one), then the op's constant and cell keys.
fn check_op(o: u64) -> u64 {
    ck_op = o;
    ck_line = op_line[o];
    ck_nt = 0;
    let i = 0;
    while i < CK_NTERMS fuel CK_NTERMS {
        ck_rep[i] = i;
        ck_cval[i] = NIL;
        i = i + 1;
    }
    i = 0;
    while i < op_np[o] fuel MAX_PARAMS {
        let ty = pa_ty[op_p0[o] + i];
        if ty != 1 {
            ck_tid[ck_nt] = i;
            ck_tty[ck_nt] = ty;
            ck_tcv[ck_nt] = NIL;
            ck_nt = ck_nt + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < op_nt[o] fuel 8 {
        let k = tm_k[op_t0[o] + i];
        ck_tid[ck_nt] = MAX_PARAMS + i;
        if k < KEY_CELL {
            ck_tty[ck_nt] = cn_ty[k - KEY_CONST];
            ck_tcv[ck_nt] = k - KEY_CONST;
        } else {
            // A cell of a map[..] address keys an address, else a bytes32.
            ck_tty[ck_nt] = 3;
            if st_addr[(k - KEY_CELL) >> 3] {
                ck_tty[ck_nt] = 0;
            }
            ck_tcv[ck_nt] = NIL;
        }
        ck_nt = ck_nt + 1;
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
    ck_word(10);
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
