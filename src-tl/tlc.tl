// tlc in tl0: one executable for the tl-ledger compiler's subcommands,
// built by stage0 from the files src-tl/tlc.files lists, in order (this one
// last):
//
//   tlc check FILE         check; diagnostics as tempolang::diag's Display
//   tlc gen FILE OUT       check, then write gen.tl's x86-64 code and listing
//   tlc run FILE           the tl0 interpreter (drivers/interp.tl's commands
//                          on stdin, the program from FILE)
//   tlc dst FILE [seed [n_seeds [n_ops [mode]]]]
//                          the tl0 DST (dst/main.tl), gen.tl's code made in
//                          a forked child instead of read from stdin; mode 4
//                          is tests/cover.tl's check and exits 1 on other
//                          programs (dst/modes.tl)
//   tlc build0             tl0c (tl0c/compile.tl): a tl0 program on stdin,
//                          its static x86-64 ELF on stdout
//   tlc build0 syms        the same program's function addresses, one
//                          "<hex address> <name>" line each
//   tlc build0 sums        per function, its + sums the checker proved
//                          cannot carry (compiled without the jb trap)
//                          and the rest
//   tlc check0             the same program's safety report (tl0c/safety.tl:
//                          cost bounds, trap sites, allocation in run)
//   tlc meter0             one tl0 file's function lines checked, @trusted
//                          and @legacy (tl0c/checked.tl, scripts/meter.sh)
//   tlc infer0             the same program's functions: checked, @trusted,
//                          inferred checked or not (tl0c/infer.tl)
//   tlc bench              not yet (exit 2)
//
// check and gen print what src/main.rs prints, byte for byte. A parse
// error's message comes from the id, token and operand parse.tl's fail_m
// records (pe_full), formatted as src/parse.rs's Diag text (tlc_pm), which
// also has the tl-only bounds' and lang2/lang3 forms' messages (ids 27 on).
// Diagnostic messages come from
// the parts check.tl records with ck_rec set (ck_record).

const TS_OK = 0;
const TS_OPS = 7;
const TS_ALIAS = 14;
const TS_PATHS = 29;
const TS_OBL = 38;
const TS_ERR = 69;
const TS_ERR2 = 78;
const TS_K0 = 82;
const TS_K1 = 92;
const TS_K2 = 101;
const TS_K3 = 111;
const TS_K4 = 124;
const TS_K5 = 145;
const TS_K6 = 153;
const TS_PK0 = 159;
const TS_PK1 = 166;
const TS_PK2 = 171;
const TS_PK3 = 176;
const TS_OPQ = 182;
const TS_CP = 187;
const TS_UIN = 205;
const TS_USTMT = 231;
const TS_OIN = 313;
const TS_OSTMT = 343;
const TS_MAY = 368;
const TS_BRK = 392;
const TS_SUM = 413;
const TS_CHG = 421;
const TS_BUT = 435;
const TS_CHG2 = 441;
const TS_QCQ = 454;
const TS_RAE = 459;
const TS_INVQ = 566;
const TS_QP = 578;
const TS_GEN = 582;
const TS_QC = 628;
const TS_LIM = 632;
const TS_W0 = 665;
const TS_W1 = 679;
const TS_W2 = 709;
const TS_W3 = 739;
const TS_W4 = 765;
const TS_W5 = 798;
const TS_ALI = 810;
const TS_PATH = 826;
const TS_REJ = 838;
const TS_REJ2 = 851;
const TS_ARROW = 863;
const TS_THEN = 868;
const TS_ELSE = 873;
const TS_EQ = 878;
const TS_NE = 883;
const TS_PW = 888;
const TS_M256 = 900;
const TS_M128 = 909;
const TS_PLUS = 918;
const TS_MINUS = 922;
const TS_GBYTES = 926;
const TS_GB2 = 1008;
const TS_GCELLS = 1017;
const TS_COMMA = 1028;
const TS_GEND = 1031;
const TS_GERR = 1034;
const TS_COLON = 1043;
const TS_GLINE = 1046;
const TS_GFOLLOW = 1055;
const TS_GCELLS64 = 1079;
const TS_GFOR = 1496;
const TS_NOREAD = 1101;
const TS_NOWRITE = 1156;
const TS_USAGE = 1205;
const TS_BUILD0 = 1341;
const TS_BENCH = 1405;
const TS_PERR = 1450;
const TS_C_CHECK = 1465;
const TS_C_GEN = 1471;
const TS_C_RUN = 1475;
const TS_C_DST = 1479;
const TS_C_BENCH = 1483;
const TS_C_BUILD0 = 1489;
var tlc_strs: [u8; 1557] = ": ok: \0 ops, \0 alias cases, \0 paths, \0 proof obligations discharged\n\0: error[\0]: \0underflow\0overflow\0invariant\0conservation\0require_after_effect\0genesis\0limit\0syntax\0name\0type\0limit\0op `\0`: cannot prove `\0` does not underflow in `\0` does not underflow (no require implies the amount is at most the current value)\0` does not overflow u256 in `\0` does not overflow u256\0` may break invariant `\0` breaks invariant `\0): sum(\0) changes by \0 but \0 changes by \0`: `\0` follows a state write; every check must come before the first write so a revert leaves no partial writes\0invariant `\0` (\0) does not hold in the all-zero genesis state\0`: \0 exceeds the tl checker's bounds\0a coefficient\0the number of symbolic values\0the number of facts on a path\0the number of map entries\0the number of branches on a path\0a condition\0\n    aliasing: \0\n    path: \0: rejected (\0 error(s))\n\0 -> \0then\0else\0 == \0 != \0 (pairwise)\0max_u256\0max_u128\0 + \0 - \0 bytes of x86-64 (SysV: rdi = cell pointers, rsi = args, rax = 0 or error index)\n\0 bytes  \0  cells: [\0, \0]\n\0  error \0: \0`: line \0` follows a state write\0`: more than 64 cells\0: cannot read: No such file or directory (os error 2)\n\0: cannot write: Permission denied (os error 13)\n\0usage: tlc check <file.tl> | tlc gen <file.tl> <out.bin> | tlc run <file.tl> | tlc dst <file.tl> [seed [n_seeds [n_ops]]] | tlc build0\n\0build0: not yet (needs the tl0 compiler in tl0, lane fixpoint)\n\0bench: not yet (port of src/bin/tlbench.rs)\n\0: parse error\n\0check\0gen\0run\0dst\0bench\0build0\0`: the native backend does not compile for loops (gen0 does)\0";

// ---- output helpers ----

// TLC_UWORDS: guard bounds as named consts (check0 reads a const, not an expression, in a condition).
const TLC_UWORDS = U_LIMBS / 4;

// String TS_x of tlc_strs (NUL-terminated).
@total fn tlc_s(o: u64) -> u64 {
    let i = o;
    let k = 0;
    while k < 4096 fuel 4096 {
        if i >= 1557 {
            fail(K_LIMIT, 0);
        }
        let c = tlc_strs[i];
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
        k = k + 1;
    }
    return 0;
}

// The NUL-terminated string at addr.
fn tlc_z(a: u64) -> u64 {
    let i = 0;
    if a > 140737488355328 {
        fail(K_LIMIT, 0);
    }
    while i < 4096 && load8(a + i) != 0 fuel 4096 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

// Whether the NUL-terminated string at a equals string TS_x.
fn tlc_is(a: u64, o: u64) -> u64 {
    let i = 0;
    if o >= 1557 {
        fail(K_LIMIT, 0);
    }
    while i < 4096 fuel 4096 {
        let q = o + i;
        if q >= 1557 {
            fail(K_LIMIT, 0);
        }
        if load8(a + i) != tlc_strs[q] {
            return 0;
        }
        if load8(a + i) == 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// rt.tl's out buffer to stderr instead of stdout.
@total fn tlc_eflush() -> u64 {
    sys_write_part(2, bufaddr(out), 0, n_out);
    n_out = 0;
    return 0;
}

@total fn tlc_param(op: u64, k: u64) -> u64 {
    if op >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    let b = op_p0[op];
    if b >= MAX_ALL_PARAMS || k >= MAX_ALL_PARAMS {
        fail(K_LIMIT, 0);
    }
    let q = b + k;
    if q >= MAX_ALL_PARAMS {
        fail(K_LIMIT, 0);
    }
    put_src(pa_s[q], pa_e[q]);
    return 0;
}

// ---- diagnostics as tempolang::diag's Display ----

var tlc_ri: u64;

// Field off of diagnostic record tlc_ri (check.tl's ck_rec_at).
fn tlc_f(off: u64) -> u64 {
    if off > CK_REC_WORDS * 8 - 8 {
        fail(K_LIMIT, 0);
    }
    return load64(ck_rec_at(tlc_ri) + off);
}

// The name of state st.
@total fn tlc_put_st(st: u64) -> u64 {
    if st >= MAX_STATES {
        fail(K_LIMIT, 0);
    }
    put_src(st_s[st], st_e[st]);
    return 0;
}

// Program::render of expression id in op.
@total fn tlc_render(op: u64, id: u64) -> u64 {
    return tlc_render_d(ASM_MAX_DEPTH, op, id);
}

// tlc_render with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) @total fn tlc_render_d(dep: u64, op: u64, id: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if id >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
    let k = ek[id];
    if k == 0 {
        if id >= TLC_UWORDS {
            fail(K_LIMIT, 0);
        }
        if limb[id * 4] == U64_ALL && limb[id * 4 + 1] == U64_ALL && limb[id * 4 + 2] == U64_ALL && limb[id * 4 + 3] == U64_ALL {
            return tlc_s(TS_M256);
        }
        if limb[id * 4] == U64_ALL && limb[id * 4 + 1] == U64_ALL && limb[id * 4 + 2] == 0 && limb[id * 4 + 3] == 0 {
            return tlc_s(TS_M128);
        }
        return u_put_dec(id);
    }
    if k == 1 {
        return tlc_param(op, e_a[id]);
    }
    if k == 2 {
        if id >= MAX_EXPRS || op >= MAX_OPS {
            fail(K_LIMIT, 0);
        }
        let lb = op_l0[op];
        let lk = e_a[id];
        if lb >= MAX_ALL_LOCALS || lk >= MAX_ALL_LOCALS {
            fail(K_LIMIT, 0);
        }
        let lq = lb + lk;
        if lq >= MAX_ALL_LOCALS {
            fail(K_LIMIT, 0);
        }
        put_src(la_s[lq], la_e[lq]);
        return 0;
    }
    if k == 3 {
        tlc_put_st(e_a[id]);
        return 0;
    }
    if k == 4 {
        tlc_put_st(e_a[id]);
        put('[');
        put_keyref(op, e_b[id]);
        put(']');
        if e_c[id] != NO_KEY {
            put('[');
            put_keyref(op, e_c[id]);
            put(']');
        }
        return 0;
    }
    if k == 7 || k == 8 {
        // sum(m) (Sum) or sum(m[k]) (KSum).
        put('s');
        put('u');
        put('m');
        put('(');
        tlc_put_st(e_a[id]);
        if k == 8 {
            put('[');
            put_keyref(op, e_b[id]);
            put(']');
        }
        put(')');
        return 0;
    }
    if k == 11 || k == 12 {
        // lang3 a * b, a / b: either side in parentheses when it is an
        // operation (the left only for + and -, as left-associative).
        let l = e_a[id];
        if l >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        if ek[l] == 5 || ek[l] == 6 {
            put('(');
            tlc_render_d(dep - 1, op, l);
            put(')');
        } else {
            tlc_render_d(dep - 1, op, l);
        }
        put(' ');
        if k == 11 {
            put('*');
        } else {
            put('/');
        }
        put(' ');
        let r = e_b[id];
        if r >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        if ek[r] == 5 || ek[r] == 6 || ek[r] >= 9 {
            put('(');
            tlc_render_d(dep - 1, op, r);
            put(')');
            return 0;
        }
        return tlc_render_d(dep - 1, op, r);
    }
    if k == 9 || k == 10 {
        // a * C, a / D: the left side in parentheses when it is a + or -.
        let l = e_a[id];
        if l >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        if ek[l] == 5 || ek[l] == 6 {
            put('(');
            tlc_render_d(dep - 1, op, l);
            put(')');
        } else {
            tlc_render_d(dep - 1, op, l);
        }
        put(' ');
        if k == 9 {
            put('*');
        } else {
            put('/');
        }
        put(' ');
        return tlc_render_d(dep - 1, op, e_b[id]);
    }
    tlc_render_d(dep - 1, op, e_a[id]);
    if k == 5 {
        tlc_s(TS_PLUS);
    } else {
        tlc_s(TS_MINUS);
    }
    let r = e_b[id];
    if r >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
    if ek[r] == 5 || ek[r] == 6 {
        put('(');
        tlc_render_d(dep - 1, op, r);
        put(')');
    } else {
        tlc_render_d(dep - 1, op, r);
    }
    return 0;
}

@total fn tlc_stmt_text(s: u64) -> u64 {
    if s >= MAX_STMTS {
        fail(K_LIMIT, 0);
    }
    put_src(s_ts[s], s_te[s]);
    return 0;
}

@total fn tlc_inv_text(i: u64) -> u64 {
    if i >= MAX_INVS {
        fail(K_LIMIT, 0);
    }
    put_src(inv_ts[i], inv_te[i]);
    return 0;
}

// Atom a of the record's Ctx, as Checker::atom_name.
fn tlc_atom(op: u64, a: u64) -> u64 {
    let k = tlc_f(CK_R_ATK + 8 * a);
    let x = tlc_f(CK_R_ATX + 8 * a);
    if k == 0 {
        return tlc_param(op, x);
    }
    if k == 4 || k == 5 || k == 6 {
        // A Div quotient, or (lang3) a MulV product or DivV quotient: x is
        // its expression.
        return tlc_render(op, x);
    }
    if k == 3 {
        put('s');
        put('u');
        put('m');
        put('(');
        if x >= MAX_STATES {
            fail(K_LIMIT, 0);
        }
        put_src(st_s[x], st_e[x]);
        put(')');
        return 0;
    }
    if x >= MAX_STATES {
        fail(K_LIMIT, 0);
    }
    put_src(st_s[x], st_e[x]);
    if k == 1 {
        return 0;
    }
    let e = 0;
    while e < tlc_f(216) && e < CK_MAX_ENTRIES fuel CK_MAX_ENTRIES {
        if tlc_f(CK_R_AT + 8 * e) == a {
            put('[');
            put_term(op, tlc_f(CK_R_K0 + 8 * e));
            put(']');
            if tlc_f(CK_R_K1 + 8 * e) != NO_KEY {
                put('[');
                put_term(op, tlc_f(CK_R_K1 + 8 * e));
                put(']');
            }
            return 0;
        }
        e = e + 1;
    }
    return 0;
}

// Value j of the record's Lin at byte offset lo into num.tl's slot I_T4.
fn tlc_lv(lo: u64, j: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        w[I_T4 * 8 + k] = tlc_f(lo + 64 * j + 8 * k);
        k = k + 1;
    }
    return 0;
}

// |I_T4| in decimal.
@total fn tlc_abs_dec() -> u64 {
    i_mag(I_T5, I_T4);
    i_put_dec(I_T5);
    return 0;
}

// Checker::render_lin.
fn tlc_lin(op: u64, lo: u64) -> u64 {
    let any = 0;
    let i = 0;
    let na = tlc_f(208);
    if na > CK_MAX_ATOMS {
        fail(K_LIMIT, 0);
    }
    while i < na fuel CK_MAX_ATOMS {
        tlc_lv(lo, i + 1);
        if !i_is_zero(I_T4) {
            let neg = i_is_neg(I_T4);
            if !any {
                if neg {
                    put('-');
                }
            } else if neg {
                tlc_s(TS_MINUS);
            } else {
                tlc_s(TS_PLUS);
            }
            any = 1;
            i_mag(I_T5, I_T4);
            if !(i_len(I_T5) <= 1 && w[I_T5 * 8] == 1) {
                i_put_dec(I_T5);
                put('*');
            }
            tlc_atom(op, i);
        }
        i = i + 1;
    }
    tlc_lv(lo, 0);
    if !any {
        i_put_dec(I_T4);
    } else if !i_is_zero(I_T4) {
        put(' ');
        if i_is_neg(I_T4) {
            put('-');
        } else {
            put('+');
        }
        put(' ');
        tlc_abs_dec();
    }
    return 0;
}

// The record's aliasing text (check.tl's put_alias over its key terms).
fn tlc_alias(op: u64, r: u64) -> u64 {
    ck_alias_load(r);
    put_alias();
    return 0;
}

// Pieces of the guard and cell-key limit messages, NUL-separated.
var tlc_gs: [u8; 192] = "guard\0` writes `\0` in `\0` on a path that does not establish guard `\0` (\0key `\0` is read after a write to `\0` on this path; tl reads cell keys at their pre-state value\0";

fn tlc_g(n: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < n fuel 8 {
        while i < 192 && tlc_gs[i] != 0 fuel 192 {
            i = i + 1;
        }
        if i >= 192 {
            fail(K_LIMIT, 0);
        }
        i = i + 1;
        k = k + 1;
    }
    while i < 192 && tlc_gs[i] != 0 fuel 192 {
        put(tlc_gs[i]);
        i = i + 1;
    }
    return 0;
}

@total fn tlc_opq(op: u64) -> u64 {
    tlc_s(TS_OPQ);
    if op >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    put_src(op_s[op], op_e[op]);
    return 0;
}

@total fn tlc_inv_named(inv: u64) -> u64 {
    if inv >= MAX_INVS {
        fail(K_LIMIT, 0);
    }
    put_src(inv_s[inv], inv_e[inv]);
    tlc_s(TS_QP);
    tlc_inv_text(inv);
    return 0;
}

// lang3 message pieces, NUL-separated: kind names (division_by_zero,
// cost), then the division and cost texts, the counterexample's, and tlc
// cost's.
var tlc_l3s: [u8; 448] = "division_by_zero\0cost\0` is nonzero in `\0`: the worst path does \0 storage operations (\0 reads, \0 writes) but the op declares cost \0\n    counterexample: \0 = \0, \0 storage operations on the worst path (\0 writes)\0; declared cost \0 (incomplete: the op is rejected)\0ensures\0modifies\0 may break `ensures \0 may change `\0`, which its modifies clause does not list\0completes\0 may revert here, against `\0 may complete, against `\0";

// tl's own capacity limits (check.tl's CK_LIM_STACK.. as ck_mwhat 6..11),
// then the texts of the dropped diagnostics' and a failed parse's limit
// lines, NUL-separated.
var tlc_caps: [u8; 320] = "the depth of its expressions\0a key reference\0the number of prover rows\0the nesting of branches\0an expression kind\0the prover's row count\0: error[limit]: \0 more diagnostics exceed the tl checker's bounds\n\0parse error (the parser stopped on signal \0parse error (the parser exited with status \0";

@total fn tlc_cap(n: u64) -> u64 {
    let i = 0;
    let k = 0;
    if n > 16 {
        fail(K_LIMIT, 0);
    }
    while k < n fuel 16 {
        while i < 320 && tlc_caps[i] != 0 fuel 320 {
            i = i + 1;
        }
        if i >= 320 {
            fail(K_LIMIT, 0);
        }
        i = i + 1;
        k = k + 1;
    }
    while i < 320 && tlc_caps[i] != 0 fuel 320 {
        put(tlc_caps[i]);
        i = i + 1;
    }
    return 0;
}

// The diagnostics ck_record could not keep (past 8192), as one limit line;
// their count.
fn tlc_lost(path: u64) -> u64 {
    if ck_nlost == 0 {
        return 0;
    }
    tlc_z(path);
    tlc_cap(6);
    put_num(ck_nlost);
    tlc_cap(7);
    tlc_eflush();
    return ck_nlost;
}

@total fn tlc_l3(n: u64) -> u64 {
    let i = 0;
    let k = 0;
    if n > 24 {
        fail(K_LIMIT, 0);
    }
    while k < n fuel 24 {
        while i < 448 && tlc_l3s[i] != 0 fuel 448 {
            i = i + 1;
        }
        if i >= 448 {
            fail(K_LIMIT, 0);
        }
        i = i + 1;
        k = k + 1;
    }
    while i < 448 && tlc_l3s[i] != 0 fuel 448 {
        put(tlc_l3s[i]);
        i = i + 1;
    }
    return 0;
}

// Record value at byte offset lo (8 words) in decimal, or max_u256 /
// max_u128 by name.
@total fn tlc_cxv(lo: u64) -> u64 {
    let k = 0;
    let m256 = 1;
    let m128 = 1;
    while k < 8 fuel 8 {
        let x = tlc_f(lo + 8 * k);
        w[I_T4 * 8 + k] = x;
        if (k < 4 && x != U64_ALL) || (k >= 4 && x != 0) {
            m256 = 0;
        }
        if (k < 2 && x != U64_ALL) || (k >= 2 && x != 0) {
            m128 = 0;
        }
        k = k + 1;
    }
    if m256 {
        return tlc_s(TS_M256);
    }
    if m128 {
        return tlc_s(TS_M128);
    }
    return i_put_dec(I_T4);
}

// The record's counterexample line, if any: each expression = its value.
@total fn tlc_cx(op: u64) -> u64 {
    let k = tlc_f(CK_R_CX);
    if k != 1 && k != 2 {
        return 0;
    }
    tlc_l3(7);
    put(96);
    tlc_render(op, tlc_f(CK_R_CX + 8));
    put(96);
    tlc_l3(8);
    tlc_cxv(CK_R_CX + 32);
    if k == 1 {
        tlc_l3(9);
        put(96);
        tlc_render(op, tlc_f(CK_R_CX + 16));
        put(96);
        tlc_l3(8);
        tlc_cxv(CK_R_CX + 96);
    }
    return 0;
}

// Diagnostic record i (check.tl's ck_record) as PATH:LINE: error[kind]: ...
fn tlc_diag(path: u64, i: u64) -> u64 {
    tlc_ri = i;
    let r = ck_rec_at(i);
    let kind = tlc_f(0);
    let op = tlc_f(16);
    let inv = tlc_f(24);
    let s = tlc_f(32);
    let f48 = tlc_f(48);
    let f200 = tlc_f(200);
    let ex = tlc_f(40);
    tlc_z(path);
    put(':');
    put_num(tlc_f(8));
    tlc_s(TS_ERR);
    // tlc_strs lists the kinds without guard (check.tl's DK_GUARD).
    let kk = kind;
    if kind > DK_GUARD {
        kk = kind - 1;
    }
    let names = TS_K0;
    let k = 0;
    if kk > 8 {
        kk = 0;
    }
    while k < kk fuel 8 {
        while names < 1557 && tlc_strs[names] != 0 fuel 1557 {
            names = names + 1;
        }
        if names < 1557 {
            names = names + 1;
        }
        k = k + 1;
    }
    if kind == DK_GUARD {
        tlc_g(0);
    } else if kind == DK_ENSURES {
        tlc_l3(14);
    } else if kind == DK_MODIFIES {
        tlc_l3(15);
    } else if kind == DK_COMPLETES {
        tlc_l3(19);
    } else if kind >= DK_DIVZERO {
        tlc_l3(kind - DK_DIVZERO);
    } else {
        tlc_s(names);
    }
    tlc_s(TS_ERR2);
    if kind == DK_GENESIS {
        tlc_s(TS_INVQ);
        tlc_inv_named(inv);
        tlc_s(TS_GEN);
        put('\n');
        return tlc_eflush();
    }
    tlc_opq(op);
    if kind == DK_OVERFLOW && f48 == 3000 {
        ck_put_u128(r);
    } else if kind == DK_OVERFLOW && f48 >= 2000 {
        ck_put_kfit(r);
    } else if kind == DK_UNDERFLOW || kind == DK_OVERFLOW {
        tlc_s(TS_CP);
        if ex != 0 {
            tlc_render(op, ex - 1);
            if kind == DK_UNDERFLOW {
                tlc_s(TS_UIN);
            } else {
                tlc_s(TS_OIN);
            }
            tlc_stmt_text(s);
            put(96);
        } else {
            tlc_stmt_text(s);
            if kind == DK_UNDERFLOW {
                tlc_s(TS_USTMT);
            } else {
                tlc_s(TS_OSTMT);
            }
        }
    } else if kind == DK_INVARIANT {
        tlc_s(TS_MAY);
        tlc_inv_named(inv);
        put(')');
    } else if kind == DK_CONSERVATION {
        tlc_s(TS_BRK);
        tlc_inv_named(inv);
        tlc_s(TS_SUM);
        if inv >= MAX_INVS {
            fail(K_LIMIT, 0);
        }
        tlc_put_st(inv_a[inv]);
        tlc_s(TS_CHG);
        tlc_lin(op, CK_R_ML1);
        tlc_s(TS_BUT);
        tlc_put_st(inv_b[inv]);
        tlc_s(TS_CHG2);
        tlc_lin(op, CK_R_ML2);
    } else if kind == DK_GUARD {
        tlc_g(1);
        if s >= MAX_STMTS {
            fail(K_LIMIT, 0);
        }
        tlc_put_st(s_b[s]);
        tlc_g(2);
        tlc_stmt_text(s);
        tlc_g(3);
        if inv >= MAX_GUARDS {
            fail(K_LIMIT, 0);
        }
        put_src(gd_s[inv], gd_e[inv]);
        tlc_g(4);
        put_src(gd_ts[inv], gd_te[inv]);
        put(')');
    } else if kind == DK_LIMIT && f48 >= 1000 {
        tlc_s(TS_QC);
        tlc_g(5);
        put_keyref(op, f48 - 1000);
        tlc_g(6);
        let ks = keyref_state(f48 - 1000);
        if ks != NIL {
            if ks >= MAX_STATES {
                fail(K_LIMIT, 0);
            }
            put_src(st_s[ks], st_e[ks]);
        }
        tlc_g(7);
    } else if kind == DK_RAE {
        tlc_s(TS_QCQ);
        tlc_stmt_text(s);
        tlc_s(TS_RAE);
    } else if kind == DK_DIVZERO {
        tlc_s(TS_CP);
        if ex == 0 {
            fail(K_LIMIT, 0);
        }
        tlc_render(op, ex - 1);
        tlc_l3(2);
        tlc_stmt_text(s);
        put(96);
    } else if kind == DK_COST {
        tlc_l3(3);
        let cx1 = tlc_f(CK_R_CX + 8);
        let cx2 = tlc_f(CK_R_CX + 16);
        if cx1 > U64_ALL - cx2 {
            fail(K_LIMIT, 0);
        }
        put_num(cx1 + cx2);
        tlc_l3(4);
        put_num(tlc_f(CK_R_CX + 8));
        tlc_l3(5);
        put_num(tlc_f(CK_R_CX + 16));
        tlc_l3(6);
        put_num(tlc_f(CK_R_CX + 24));
    } else if kind == DK_ENSURES {
        // op `o` may break `ensures C [when P]`
        put(96);
        tlc_l3(16);
        if inv >= MAX_ENS {
            fail(K_LIMIT, 0);
        }
        put_src(prp_ts[inv], prp_te[inv]);
        put(96);
    } else if kind == DK_MODIFIES {
        // op `o` may change `s`, which its modifies clause does not list
        put(96);
        tlc_l3(17);
        tlc_put_st(inv);
        tlc_l3(18);
    } else if kind == DK_COMPLETES {
        // op `o` may revert here, against `completes when P`, or may
        // complete, against `reverts when P`
        put(96);
        if inv >= MAX_ENS {
            fail(K_LIMIT, 0);
        }
        if prp_cmp[inv] == 2 {
            tlc_l3(21);
        } else {
            tlc_l3(20);
        }
        put_src(prp_ts[inv], prp_te[inv]);
        put(96);
    } else if kind == DK_LIMIT && f48 >= CK_LIM_STACK {
        tlc_s(TS_QC);
        tlc_cap(f48 - CK_LIM_STACK);
        tlc_s(TS_LIM);
    } else {
        tlc_s(TS_QC);
        let wo = TS_W0;
        k = 0;
        if f48 > 8 {
            fail(K_LIMIT, 0);
        }
        while k < f48 fuel 8 {
            while wo < 1557 && tlc_strs[wo] != 0 fuel 1557 {
                wo = wo + 1;
            }
            if wo < 1557 {
                wo = wo + 1;
            }
            k = k + 1;
        }
        tlc_s(wo);
        tlc_s(TS_LIM);
    }
    tlc_cx(op);
    if tlc_f(64) >= 2 {
        tlc_s(TS_ALI);
        tlc_alias(op, r);
    }
    if tlc_f(56) != NIL && f200 > 0 {
        tlc_s(TS_PATH);
        let i = 0;
        if f200 > 16 {
            fail(K_LIMIT, 0);
        }
        while i < f200 fuel 16 {
            if i > 0 {
                put(';');
                put(' ');
            }
            tlc_stmt_text(tlc_f(224 + 8 * i));
            tlc_s(TS_ARROW);
            if tlc_f(352 + 8 * i) {
                tlc_s(TS_THEN);
            } else {
                tlc_s(TS_ELSE);
            }
            i = i + 1;
        }
    }
    put('\n');
    return tlc_eflush();
}

// ---- tlc gen's report (as drivers/gen.tl) ----

@total fn tlc_hex(d: u64) -> u64 {
    if d < 10 {
        put('0' + d);
    } else {
        put('a' + d - 10);
    }
    return 0;
}

@total fn tlc_hex4(v: u64) -> u64 {
    put('0');
    put('x');
    let n = 4;
    while n < 16 && (v >> (4 * n)) != 0 fuel 16 {
        n = n + 1;
    }
    while n > 0 fuel 16 {
        n = n - 1;
        tlc_hex((v >> (4 * n)) & 15);
    }
    return 0;
}

@total fn tlc_num4(v: u64) -> u64 {
    let n = 1;
    let x = v;
    while n < 20 && x >= 10 fuel 20 {
        x = x / 10;
        n = n + 1;
    }
    while n < 4 fuel 4 {
        put(' ');
        n = n + 1;
    }
    put_num(v);
    return 0;
}

// The listing after "OUT: N bytes ...": op table and error table.
fn tlc_listing() -> u64 {
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        put(' ');
        put(' ');
        tlc_hex4(g_op_off[o]);
        put(' ');
        tlc_num4(g_op_len[o]);
        tlc_s(TS_GB2);
        put_src(op_s[o], op_e[o]);
        tlc_s(TS_GCELLS);
        let k = 0;
        let ns = g_op_ns[o];
        let s0 = g_op_s0[o];
        if ns > G_MAX_SLOTS || s0 > G_ALL_SLOTS {
            fail(K_LIMIT, 0);
        }
        while k < ns fuel G_MAX_SLOTS {
            if k != 0 {
                tlc_s(TS_COMMA);
            }
            let q = s0 + k;
            if q >= G_ALL_SLOTS {
                fail(K_LIMIT, 0);
            }
            g_put_slot(o, g_all_slot[q]);
            k = k + 1;
        }
        tlc_s(TS_GEND);
        o = o + 1;
    }
    let i = 0;
    let ne = g_n_errs;
    if ne > MAX_STMTS {
        fail(K_LIMIT, 0);
    }
    while i < ne fuel MAX_STMTS {
        tlc_s(TS_GERR);
        put_num(i + 1);
        tlc_s(TS_COLON);
        put_src(g_err_s[i], g_err_e[i]);
        put('\n');
        i = i + 1;
    }
    return 0;
}

// compile()'s refusal, as tempolang::x86::compile's Err.
@total fn tlc_gen_refusal() -> u64 {
    tlc_opq(g_fail_op);
    if g_fail == 1 {
        tlc_s(TS_GLINE);
        let gs = g_fail_stmt;
        if gs >= MAX_STMTS {
            fail(K_LIMIT, 0);
        }
        put_num(s_line[gs]);
        put(':');
        put(' ');
        put(96);
        tlc_stmt_text(g_fail_stmt);
        tlc_s(TS_GFOLLOW);
    } else if g_fail == 3 {
        tlc_s(TS_GFOR);
    } else {
        tlc_s(TS_GCELLS64);
    }
    put('\n');
    return 0;
}

// ---- subcommands ----

// The usage line, with dst's [mode] (dst/main.tl reads it after n_ops).
var tlc_usage_s: [u8; 256] = "usage: tlc check <file.tl> | tlc gen <file.tl> <out.bin> | tlc run <file.tl> | tlc dst <file.tl> [seed [n_seeds [n_ops [mode]]]] | tlc build0\n";

@total fn tlc_usage() -> u64 {
    let i = 0;
    while i < 256 && tlc_usage_s[i] != 0 fuel 256 {
        put(tlc_usage_s[i]);
        i = i + 1;
    }
    tlc_eflush();
    rt_fatal(2);
    return 0;
}

// src/parse.rs's parse error messages by parse.tl's pe_msg: '$' is the
// failing token's text, '@' the name of the expected tag (pe_x), '&' the
// expected word (pe_x, a parse.tl word id) and '^' the character at byte pe_t
// (the lexer's error).
var tlc_pm: [u8; 3376] = "parse error\0expected @, found '$'\0expected '&', found '$'\0'$' is reserved\0'$' is already declared\0expected 'state', 'invariant' or 'op', found '$'\0more than 64 state variables\0invariant '$': != is not a linear invariant\0unknown state '$'\0sum() needs a map, '$' is a scalar\0'$' is not a scalar\0expected 'address' or 'u256', found '$'\0op '$': more than 12 parameters\0more than 8 let bindings\0cannot assign to '$': only state is mutable\0expected =, += or -=, found '$'\0map key '$' must be an address parameter\0map key '$' must be an address\0addresses compare only with == or !=\0'$' is not an address parameter\0expected a comparison, found '$'\0bad u256 literal '$'\0address '$' used as a number\0map '$' in an invariant: use sum($)\0unknown name '$'\0expected an expression, found '$'\0unexpected character '^'\0more than 65536 expressions\0expression nested more than 256 deep\0more than 65536 conditions\0more than 65536 statements\0'$' values in this map need lang2\0expected 'address', 'bytes32' or 'u64', found '$'\0expected 'address', 'bytes32', 'u64' or 'u256', found '$'\0constant '$' does not fit in u64\0constant '$' does not fit in an address\0more than 16 constants\0guard '$': expected 'before' and the states it guards\0guard on extern '$': no op writes an extern\0more than 256 guards\0more than 65536 guard checks\0more than 4096 invariants\0sum() needs a numeric map, '$' is a bool map\0more than 4096 ops\0cost '$' must be less than 4294967295\0cannot assign to '$': an extern is read-only\0'$' is a bool: assign true or false with =\0'$' does not apply to an address or bytes32: use =\0expected a name of the target's type (address or bytes32), found '$'\0more than 16 map keys in one op\0map key '$' does not have the key's type\0map key '$': a state key is only allowed in an op\0map cell '$' cannot key this map\0map keys nested more than 3 deep\0more than 176 distinct map cell keys\0map '$' read in an invariant without a key variable\0'!' needs a bool state, found '$'\0addresses and bytes32 compare only with == or !=, found '$'\0'$' does not have the left side's type (or is not 0)\0* and / in an invariant need a numeric constant, found '$'\0'$' is not a numeric constant\0constant factor '$' is 0 or does not fit in u64\0sum(m[k]) is only allowed in an invariant\0sum(m[k]) needs a numeric map2, '$' is not one\0'$' is an address or bytes32 constant, not a number\0'$' is a bool, address or bytes32 state, not a number\0more than 32 zones\0zone '$': an op belongs to at most one zone\0more than 1048576 tokens\0for loops are only allowed at an op's top level, not nested\0a for loop that writes state must be the op's last statement and cannot require\0array '$': expected address, u256 or bytes32 elements and a length from 1 to 1048576\0op '$': a cost bound does not cover for loops\0'$': old() inside old()\0old() of a sum is not supported\0op '$': ensures and modifies do not cover for loops yet\0'$': more than 64 ensures clauses or modifies entries in the program\0'$': read() of an extern (an input, not storage)\0'$': read() is an ensures goal, not inside old() or a when condition\0invariant '$': two bound variables only in a step invariant (old() or when)\0invariant '$': with two bound variables every state it reads is a cell m[a][b] of them, in that order\0walk: expected 'walk V from CELL next MAP { .. }' (lang2), CELL a u128 state cell and MAP a map[u128] u128 or u128 scalar state, at '$'\0";
// src/parse.rs's Tag::name by lex.tl tag.
var tlc_tags: [u8; 121] = "identifier\0number\0'('\0')'\0'{'\0'}'\0'['\0']'\0':'\0';'\0','\0'='\0'+='\0'-='\0'+'\0'-'\0'=='\0'!='\0'<='\0'<'\0'>='\0'>'\0'&&'\0end of file\0";

// The offset of the k-th NUL-terminated string of the n-byte table at a.
@span(a, n) @total fn tlc_nth(a: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let c = 0;
    if k > 4096 || n > 4096 {
        fail(K_LIMIT, 0);
    }
    while c < k && i < n fuel 4096 {
        if load8(a + i) == 0 {
            c = c + 1;
        }
        i = i + 1;
    }
    if c < k {
        fail(K_LIMIT, 0);
    }
    return i;
}

// String o of tlc_tags (an offset from tlc_nth).
@total fn tlc_tag(o: u64) -> u64 {
    let i = o;
    while i < 121 && tlc_tags[i] != 0 fuel 121 {
        put(tlc_tags[i]);
        i = i + 1;
    }
    return 0;
}

// The decimal at buf[tlc_ni..n] (after one leading space), leaving tlc_ni
// after it.
var tlc_ni: u64;
fn tlc_num(buf: u64, n: u64) -> u64 {
    let p = tlc_ni;
    if buf > 140737488355328 || n > 1099511627776 {
        fail(K_LIMIT, 0);
    }
    if p < n && load8(buf + p) == ' ' {
        p = p + 1;
    }
    let v = 0;
    let it = 0;
    while p < n && it < 32 fuel 32 {
        let c = load8(buf + p);
        if c < '0' || c > '9' {
            break;
        }
        it = it + 1;
        if v > 1844674407370955160 {
            fail(K_LIMIT, 0);
        }
        v = v * 10 + (c - '0');
        p = p + 1;
    }
    tlc_ni = p;
    return v;
}

// Message msg (tlc_pm) with token t and operand x, over the tokens lex() made.
@total fn tlc_pmsg(msg: u64, t: u64, x: u64) -> u64 {
    let o = tlc_nth(tlc_pm, 3376, msg);
    let i = 0;
    if o > 3376 {
        fail(K_LIMIT, 0);
    }
    while i < 4096 fuel 4096 {
        let q = o + i;
        if q >= 3376 {
            fail(K_LIMIT, 0);
        }
        let c = tlc_pm[q];
        if c == 0 {
            break;
        }
        if c == '$' {
            if t >= MAX_TOKS {
                fail(K_LIMIT, 0);
            }
            let j = tk_s[t];
            while j < tk_e[t] && j < MAX_SRC fuel MAX_SRC {
                put(src[j]);
                j = j + 1;
            }
        } else if c == '@' {
            tlc_tag(tlc_nth(tlc_tags, 121, x));
        } else if c == '&' {
            put_word(x);
        } else if c == '^' {
            // One UTF-8 character.
            if t >= MAX_SRC {
                fail(K_LIMIT, 0);
            }
            let b = src[t];
            let k = 1;
            if b >= 0xf0 {
                k = 4;
            } else if b >= 0xe0 {
                k = 3;
            } else if b >= 0xc0 {
                k = 2;
            }
            let j = 0;
            while j < k && t + j < len fuel 4 {
                let p = t + j;
                if p >= MAX_SRC {
                    fail(K_LIMIT, 0);
                }
                put(src[p]);
                j = j + 1;
            }
        } else {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

// 1 when the forked parser's n bytes at buf hold its "error <kind> <line>"
// report: "error " and a nonempty kind.
fn tlc_perr(buf: u64, n: u64) -> u64 {
    if n < 8 {
        return 0;
    }
    let i = 0;
    while i < 6 fuel 6 {
        if load8(buf + i) != tlc_errw[i] {
            return 0;
        }
        i = i + 1;
    }
    return load8(buf + 6) != ' ' && load8(buf + 6) != '\n';
}

var tlc_errw: [u8; 8] = "error ";

// Load and parse the file at path; a parse error is reported from a
// forked child (parse.tl exits from fail), so it costs one fork.
fn tlc_load(path: u64) -> u64 {
    if sys_load_src(path) != 0 {
        tlc_z(path);
        tlc_s(TS_NOREAD);
        tlc_eflush();
        rt_fatal(1);
    }
    let buf = rt_alloc(256);
    let pid = sys_fork_capture();
    if pid == 0 {
        pe_full = 1;
        if lex() != 0 {
            if lex_full {
                fail_m(K_LIMIT, lex_line, 68, 0, 0);
            }
            fail_m(K_SYNTAX, lex_line, 26, lex_pos, 0);
        }
        program();
        flush();
        rt_fatal(0);
    }
    let n = sys_collect(buf, 255);
    if n > 255 {
        rt_fatal(1);
    }
    let st = sys_wait(pid);
    if st != 0 && !tlc_perr(buf, n) {
        // The child died (a trap or a signal: a parser bound tl does not
        // check, such as the stack) or exited without its "error" line: a
        // limit, with no line to report.
        tlc_z(path);
        if st > 128 {
            tlc_cap(6);
            tlc_cap(8);
            put_num(st - 128);
        } else {
            tlc_cap(6);
            tlc_cap(9);
            put_num(st);
        }
        put(')');
        put('\n');
        tlc_eflush();
        rt_fatal(1);
    }
    if st != 0 {
        // "error <kind> <line>": the kind and line, with no message text.
        let i = 6;
        while i < n && i < 256 && load8(buf + i) != ' ' fuel 256 {
            i = i + 1;
        }
        tlc_z(path);
        put(':');
        let j = i + 1;
        while j < n && j < 256 && load8(buf + j) != '\n' && load8(buf + j) != ' ' fuel 256 {
            put(load8(buf + j));
            j = j + 1;
        }
        tlc_ni = j;
        tlc_s(TS_ERR);
        j = 6;
        while j < i && j < 256 fuel 256 {
            put(load8(buf + j));
            j = j + 1;
        }
        tlc_s(TS_ERR2);
        // "error <kind> <line> <msg> <token> <operand>" (pe_full): the
        // message from the parent's own tokens.
        let msg = tlc_num(buf, n);
        let t = tlc_num(buf, n);
        let x = tlc_num(buf, n);
        lex();
        tlc_pmsg(msg, t, x);
        put('\n');
        tlc_eflush();
        rt_fatal(1);
    }
    if lex() != 0 {
        rt_fatal(1);
    }
    program();
    return 0;
}

// Each recorded diagnostic of check(), in order.
fn tlc_diags(path: u64) -> u64 {
    let i = 0;
    while i < ck_nrec fuel 8192 {
        tlc_diag(path, i);
        i = i + 1;
    }
    return 0;
}

fn tlc_check(is_gen: u64) -> u64 {
    let path = sys_argv(2);
    tlc_load(path);
    ck_rec = 1;
    check();
    tlc_diags(path);
    let lost = tlc_lost(path);
    // flow.tl's information-flow pass (nothing, 0, without labels).
    let nf = flow_check(path);
    // aara.tl: every stated cost vector clause (nothing without one).
    let na = aara_check(path);
    let nr = ck_nrec;
    if nr >= SF_INF || lost >= SF_INF || nf >= SF_INF || na >= SF_INF {
        fail(K_LIMIT, 0);
    }
    let nerr = nr + lost + nf + na;
    if nerr > 0 {
        tlc_z(path);
        tlc_s(TS_REJ);
        put_num(nerr);
        tlc_s(TS_REJ2);
        tlc_eflush();
        rt_fatal(1);
    }
    if !is_gen {
        tlc_z(path);
        tlc_s(TS_OK);
        put_num(st_ops);
        tlc_s(TS_OPS);
        put_num(st_cases);
        tlc_s(TS_ALIAS);
        put_num(st_paths);
        tlc_s(TS_PATHS);
        put_num(st_obl);
        tlc_s(TS_OBL);
        flush();
        return 0;
    }
    if compile() != 0 {
        tlc_z(path);
        put(':');
        put(' ');
        tlc_gen_refusal();
        tlc_eflush();
        rt_fatal(1);
    }
    let outp = sys_argv(3);
    if sys_write_file(outp, bufaddr(asm_code), asm_len) != 0 {
        tlc_z(outp);
        tlc_s(TS_NOWRITE);
        tlc_eflush();
        rt_fatal(1);
    }
    tlc_z(outp);
    put(':');
    put(' ');
    put_num(asm_len);
    tlc_s(TS_GBYTES);
    tlc_listing();
    flush();
    return 0;
}

// tlc cost FILE (lang3): check FILE, print its diagnostics, then each op's
// storage operations on its worst path (reads, writes) and its declared
// cost; exit 1 when any diagnostic.
fn tlc_cost() -> u64 {
    let path = sys_argv(2);
    tlc_load(path);
    ck_rec = 1;
    check();
    tlc_diags(path);
    tlc_lost(path);
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        tlc_z(path);
        put(':');
        put(' ');
        tlc_opq(o);
        put(96);
        put(':');
        put(' ');
        let wr = ck_wrd[o];
        let ww = ck_wwr[o];
        if wr >= SF_INF || ww >= SF_INF {
            fail(K_LIMIT, 0);
        }
        put_num(wr + ww);
        tlc_l3(10);
        put_num(ck_wrd[o]);
        tlc_l3(5);
        put_num(ck_wwr[o]);
        tlc_l3(11);
        if op_cost[o] != NIL {
            tlc_l3(12);
            put_num(op_cost[o]);
        }
        if ck_oprej[o] || !ck_wset[o] {
            tlc_l3(13);
        }
        put('\n');
        // aara.tl: the op's cost vector over its sizes, and its stated clause
        aara_op_line(path, o, ck_wrd[o], ck_wwr[o], ck_wset[o] && !ck_oprej[o]);
        o = o + 1;
    }
    flush();
    if ck_nrec != 0 || ck_nlost != 0 || aa_nerr != 0 {
        rt_fatal(1);
    }
    return 0;
}

// tlc run FILE: drivers/interp.tl's commands on stdin, the program from FILE.
fn tlc_run() -> u64 {
    if sys_load_src(sys_argv(2)) != 0 {
        tlc_z(sys_argv(2));
        tlc_s(TS_NOREAD);
        tlc_eflush();
        rt_fatal(1);
    }
    let l = len;
    if l >= MAX_SRC {
        fail(K_LIMIT, 0);
    }
    src[l] = 0;
    len = l + 1;
    read_all();
    return ir_go();
}

// tlc dst FILE [seed [n_seeds [n_ops [mode]]]]: dst/main.tl, which compiles
// the program with gen.tl in the same process.
fn tlc_dst() -> u64 {
    if sys_load_src(sys_argv(2)) != 0 {
        tlc_z(sys_argv(2));
        tlc_s(TS_NOREAD);
        tlc_eflush();
        rt_fatal(1);
    }
    let n = len;
    if n >= MAX_SRC {
        fail(K_LIMIT, 0);
    }
    src[n] = 0;
    return dst_main(n, n, n, 2);
}

// 1 if argument string a is "syms" (tlc build0 syms: tl0c/compile.tl's
// tl0c_syms, the function addresses instead of the ELF).
fn tlc_syms_arg(a: u64) -> u64 {
    return load8(a) == 's' && load8(a + 1) == 'y' && load8(a + 2) == 'm' && load8(a + 3) == 's' && load8(a + 4) == 0;
}

// 1 if argument string a is "sums" (tlc build0 sums: tl0c_sums).
fn tlc_sums_arg(a: u64) -> u64 {
    return load8(a) == 's' && load8(a + 1) == 'u' && load8(a + 2) == 'm' && load8(a + 3) == 's' && load8(a + 4) == 0;
}

// 1 if argument string a is "insns" (tlc build0 insns: tl0c/cost.tl's
// tl0c_insns, every function's instruction bound instead of the ELF).
fn tlc_insns_arg(a: u64) -> u64 {
    return load8(a) == 'i' && load8(a + 1) == 'n' && load8(a + 2) == 's' && load8(a + 3) == 'n' && load8(a + 4) == 's' && load8(a + 5) == 0;
}

// 1 if argument string a is "cost".
fn tlc_cost_cmd(a: u64) -> u64 {
    return load8(a) == 'c' && load8(a + 1) == 'o' && load8(a + 2) == 's' && load8(a + 3) == 't' && load8(a + 4) == 0;
}

fn main() -> u64 {
    init_words();
    if argc() < 2 {
        return tlc_usage();
    }
    let cmd = sys_argv(1);
    if tlc_is(cmd, TS_C_BUILD0) && argc() == 2 {
        return tl0c_main();
    }
    if tlc_is(cmd, TS_C_BUILD0) && argc() == 3 && tlc_syms_arg(sys_argv(2)) {
        return tl0c_syms();
    }
    if tlc_is(cmd, TS_C_BUILD0) && argc() == 3 && tlc_sums_arg(sys_argv(2)) {
        return tl0c_sums();
    }
    if tlc_is(cmd, TS_C_BUILD0) && argc() == 3 && tlc_insns_arg(sys_argv(2)) {
        return tl0c_insns();
    }
    if sf_is_check0(cmd) && argc() == 2 {
        return tl0c_check0();
    }
    if mt_is_meter0(cmd) && argc() == 2 {
        return tl0c_meter0();
    }
    if in_is_infer0(cmd) && argc() == 2 {
        return tl0c_infer0();
    }
    if tlc_is(cmd, TS_C_BENCH) {
        tlc_s(TS_BENCH);
        tlc_eflush();
        rt_fatal(2);
    }
    if argc() < 3 {
        return tlc_usage();
    }
    if tlc_is(cmd, TS_C_CHECK) && argc() == 3 {
        return tlc_check(0);
    }
    if tlc_is(cmd, TS_C_GEN) && argc() == 4 {
        return tlc_check(1);
    }
    if tlc_is(cmd, TS_C_RUN) && argc() == 3 {
        return tlc_run();
    }
    if tlc_cost_cmd(cmd) && argc() == 3 {
        return tlc_cost();
    }
    if tlc_is(cmd, TS_C_DST) && argc() <= 7 {
        return tlc_dst();
    }
    return tlc_usage();
}

