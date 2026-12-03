// tl0tv: translation validation of tl0c's machine code against tl0's
// semantics (docs/CERTIFIED.md, "Translation validation"), a tool of its
// own (tlc does not link it; scripts/tl0tv.sh builds and runs it). It runs
// tl0c's passes in process (as tl0c_main does, crypto/ctx86.tl's way) on
// the program on stdin, then for each function whose name starts with
// PREFIX (exactly NAME with NAME=):
//
//   1. enumerates the paths of the function's tl0 source (tl0tv/src.tl)
//      and of the x86-64 code tl0c emitted for it (tl0tv/mach.tl, decoded
//      by x86dec.tl), each path a path condition and an outcome over terms
//      (tl0tv/term.tl);
//   2. for each source path asks whether, under the function's contract
//      (@pre, @span, the entry facts tl0c's inference took from its
//      callers, the checker's bounds on global scalars) and the path's
//      condition, some machine path can hold and end differently: one
//      traps and the other does not, the exit codes differ, or the return
//      value, the stores (address, value and size, in order), the carry or
//      the calling convention differ. A query the rewrites do not settle is
//      bit-blasted (tl0tv/blast.tl) and decided by tl0tv/sat.tl, whose
//      "unsatisfiable" a reverse unit propagation checker confirms.
//
//   tl0tv PREFIX[=] [super|mutate|trace|lean] < program   (as tlc build0 reads it)
//
// Prints, as tv0's driver does, one line per function: "tl0tv: NAME ok (S
// tl0 paths, M x86 paths, Q queries, C conflicts)", "tl0tv: NAME FAIL
// counterexample v0=... : tl0 OUTCOME, x86 OUTCOME [confirmed]" (the
// parameters, both outcomes, whether a concrete re-run on the model's
// memory agrees), "tl0tv: NAME unknown (...)" (a solver budget) or
// "tl0tv: NAME out of scope (...)" (what tl0tv does not model, and where);
// then "tl0tv: V/N functions validated (...)". super adds the search of
// tl0tv/super.tl on each validated function ("tl0tv: NAME super +OFF ...");
// mutate plants bugs in each validated function ("tl0tv: NAME mutant +OFF
// refuted" or "SURVIVES"); trace prints where a check spends its time: a
// "p SIDE PATHS PRUNE-QUERIES CONFLICTS PC TERMS" line every 64 paths of a
// side and a "q PATH ANSWER CONFLICTS PC MACHINE-PATHS" line per query; lean
// prints, after each validated function, "tl0tv-lean: NAME POS END TRAP" and
// its code bytes [POS, END) in decimal, 32 to a "tl0tv-lean: bytes" line,
// with the trap's code position: the machine side of the Lean statement
// scripts/tl0tv.sh --lean writes (lean/Tl0/X86.lean's Refines). Exits 1 when a function has a counterexample or a
// planted bug survives, 2 on a usage error.

const TL0TV_QBUDGET = 200000;
// pairs whose conditions do not clash outright, per function
const TL0TV_PAIRMAX = 20000;
var tl0tv_npair: u64;

var tl0tv_pre: [u8; 64];
// tl0tv PREFIX super: the search of tl0tv/super.tl on each validated function
var tl0tv_super: u64;
var tl0tv_exact: u64;
// tl0tv PREFIX mutate: planted bugs in each validated function's code
var tl0tv_mutate: u64;
// 1: no cut points (tl0tv/cut.tl), every path as before
var tl0tv_nocut: u64;
// After cut mode and the random tests gave up on a function with loops:
// each side stops after TL0TV_BOUND paths, and a pair of the paths taken
// that disagree is still a counterexample (no proof otherwise).
const TL0TV_BOUND = 384;
var tl0tv_bounded: u64;
// 1 + the only offset to plant bugs at (0: every one)
var tl0tv_monly: u64;
// 1: print each function's code (hex) and its loop bodies instead
var tl0tv_dump: u64;
// tl0tv PREFIX lean: each validated function's code bytes for the Lean statement
var tl0tv_lean: u64;
// the last check's result: 0 validated, 1 counterexample, 2 unknown, 3 out of scope
var tl0tv_last: u64;
var tl0tv_nkill: u64;
var tl0tv_nsurv: u64;
var tl0tv_nmut: u64;
var tl0tv_npre: u64;
var tl0tv_mark: [u8; TVT_CAP];
var tl0tv_nval: u64;
var tl0tv_ncex: u64;
var tl0tv_noos: u64;
var tl0tv_nunk: u64;
var tl0tv_nq: u64;
// totals over the functions checked: paths of both sides, solver queries
var tl0tv_tpaths: u64;
var tl0tv_tq: u64;
var tl0tv_nfn: u64;

// Output, dropped while tl0tv_quiet is set (a planted bug's check prints
// only its verdict).
var tl0tv_quiet: u64;
@total fn tl0tv_put(c: u64) -> u64 {
    if tl0tv_quiet == 0 {
        put(c);
    }
    return 0;
}
@total fn tl0tv_putn(v: u64) -> u64 {
    if tl0tv_quiet == 0 {
        put_num(v);
    }
    return 0;
}
@total fn tl0tv_puth(v: u64) -> u64 {
    if tl0tv_quiet == 0 {
        tvh_put_hex(v);
    }
    return 0;
}

// The output's words, as tv0's driver keeps them: string k of the table.
var tl0tv_tx: [u8; 512] = "tl0tv: | ok (| FAIL counterexample| unknown (| out of scope (| tl0 paths, | x86 paths, | queries, | conflicts| , entry facts| functions validated (| paths, | queries; | FAIL, | unknown, | out of scope)| mutant | refuted| SURVIVES|tl0tv: mutants refuted | [confirmed]| [not confirmed]| [unchecked]|tl0 |x86 | line | at +| conv| st)|usage: tl0tv PREFIX[=] [super or mutate] < program|tl0tv super: | findings, | instructions, | bytes, | cost; | shorter encodings, | bytes|";
@total fn tl0tv_p(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 512 && n < k fuel 512 {
        if tl0tv_tx[i] == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 512 && tl0tv_tx[i] != '|' && tl0tv_tx[i] != 0 fuel 512 {
        tl0tv_put(tl0tv_tx[i]);
        i = i + 1;
    }
    return 0;
}

@total fn tl0tv_compile() -> u64 {
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    sf_rep = 1;
    sf_check();
    sf_pv_final();
    gen_program();
    return 0;
}

// The code position of label l.
@total fn tl0tv_pos(l: u64) -> u64 {
    if l >= ASM_MAX_LABELS {
        return 0;
    }
    let v = asm_label_pos[l];
    if v == 0 || v > ASM_CAP {
        return 0;
    }
    return v - 1;
}

@total fn tl0tv_put_sym(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    if a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    let i = 0;
    while i < n && i < 256 fuel 256 {
        let j = a + i;
        if j >= POOL_CAP {
            return 0;
        }
        tl0tv_put(sym_pool[j]);
        i = i + 1;
    }
    return 0;
}

// Does symbol s start with the prefix?
@total fn tl0tv_match(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    let m = tl0tv_npre;
    if m > n || a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    if tl0tv_exact != 0 && m != n {
        return 0;
    }
    let i = 0;
    while i < m && i < 64 fuel 64 {
        let j = a + i;
        if j >= POOL_CAP || sym_pool[j] != tl0tv_pre[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}


@total fn tl0tv_word(a: u64, b: u64, c: u64, d: u64) -> u64 {
    tl0tv_put(a);
    if b != 0 {
        tl0tv_put(b);
    }
    if c != 0 {
        tl0tv_put(c);
    }
    if d != 0 {
        tl0tv_put(d);
    }
    return 0;
}

// Path i of side s's outcome kind, its pc range.
@total fn tl0tv_pi(s: u64, p: u64) -> u64 {
    if s > 1 || p >= TVP_PATHS {
        return 16384;
    }
    return s * TVP_PATHS + p;
}

// The pc entries of path i as one boolean term (with A).
@total fn tl0tv_pcterm(i: u64, acc: u64) -> u64 {
    if i >= 16384 {
        return tvt_k(0);
    }
    let a = acc;
    let q = tvp_ppc[i];
    let n = tvp_ppn[i];
    let k = 0;
    while k < n && k < TVP_PCRUN fuel TVP_PCRUN {
        let j = q + k;
        if j >= TVP_PCPOOL {
            return tvt_k(0);
        }
        let c = tvp_poolt[j];
        if tvp_poolv[j] == 0 {
            c = tvt_bnot(c);
        }
        a = tvt_band(a, c);
        k = k + 1;
    }
    return a;
}

// A pc term as the condition it decides: x for x ^ 1 with x boolean (the
// machine's negated branches), with tl0tv_neg 1 then, so a decision of
// c ^ 1 one way clashes with a decision of c the other way.
var tl0tv_neg: u64;
@total fn tl0tv_base(c: u64) -> u64 {
    tl0tv_neg = 0;
    if tvt_op(c) == TO_XOR && tvt_is1(tvt_b(c)) && tvt_isbool(tvt_a(c)) {
        tl0tv_neg = 1;
        return tvt_a(c);
    }
    return c;
}

// Mark path i's pc terms (v 1: mark, 0: clear).
@total fn tl0tv_markpc(i: u64, v: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    let q = tvp_ppc[i];
    let n = tvp_ppn[i];
    let k = 0;
    while k < n && k < TVP_PCRUN fuel TVP_PCRUN {
        let j = q + k;
        if j >= TVP_PCPOOL {
            return 0;
        }
        let t = tl0tv_base(tvp_poolt[j]);
        if t < TVT_CAP {
            if v {
                tl0tv_mark[t] = 1 + (tvp_poolv[j] ^ tl0tv_neg);
            } else {
                tl0tv_mark[t] = 0;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Whether path i decides some term the marked path decided the other way.
@total fn tl0tv_clash(i: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    let q = tvp_ppc[i];
    let n = tvp_ppn[i];
    let k = 0;
    while k < n && k < TVP_PCRUN fuel TVP_PCRUN {
        let j = q + k;
        if j >= TVP_PCPOOL {
            return 0;
        }
        let t = tl0tv_base(tvp_poolt[j]);
        if t < TVT_CAP && tl0tv_mark[t] != 0 && tl0tv_mark[t] != 1 + (tvp_poolv[j] ^ tl0tv_neg) {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// The outcomes of source path i and machine path j differ, as a boolean
// term (both returning).
@total fn tl0tv_mismatch(i: u64, j: u64) -> u64 {
    if i >= 16384 || j >= 16384 {
        return tvt_k(1);
    }
    let m = tvt_bor(tvt_ne(tvp_pret[i], tvp_pret[j]), tvt_bnot(tvp_pconv[j]));
    m = tvt_bor(m, tvt_ne(tvp_pcy[i], tvp_pcy[j]));
    if tvp_psn[i] != tvp_psn[j] {
        return tvt_k(1);
    }
    return tvt_bor(m, tl0tv_recmis(i, j, tvp_psn[i]));
}

// Records 0 .. n of paths i and j differ (stores and effects), as a term.
@total fn tl0tv_recmis(i: u64, j: u64, n: u64) -> u64 {
    let m = tvt_k(0);
    let k = 0;
    while k < n && k < TVP_STRUN fuel TVP_STRUN {
        if i >= 16384 || j >= 16384 {
            return tvt_k(1);
        }
        let x = wadd(tvp_pst[i], k);
        let y = wadd(tvp_pst[j], k);
        if x >= TVP_STPOOL || y >= TVP_STPOOL {
            return tvt_k(1);
        }
        if tvp_sps[x] != tvp_sps[y] {
            return tvt_k(1);
        }
        m = tvt_bor(m, tvt_bor(tvt_ne(tvp_spa[x], tvp_spa[y]), tvt_ne(tvp_spv[x], tvp_spv[y])));
        k = k + 1;
    }
    return m;
}

// The records of path i up to its last effect (tl0tv/path.tl tvp_event):
// what of a run that trapped or exited the kernel saw.
@total fn tl0tv_nev(i: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    let n = tvp_psn[i];
    let b = tvp_pst[i];
    while n > 0 fuel TVP_STRUN {
        let x = wadd(b, n - 1);
        if x >= TVP_STPOOL || tvp_sps[x] >= TVP_EV {
            break;
        }
        n = n - 1;
    }
    return n;
}

// Source path i and machine path j both trapped or both exited: whether
// the exit codes or what the kernel saw differ (each effect's bytes are
// memory, the same when the records before it agree), as a term; 0 for
// two traps with no effects (nothing to compare).
@total fn tl0tv_haltmis(i: u64, j: u64) -> u64 {
    if i >= 16384 || j >= 16384 {
        return tvt_k(1);
    }
    let n = tl0tv_nev(i);
    let m = tvt_k(0);
    if tvp_pk[i] == TVP_EXIT {
        m = tvt_ne(tvp_pret[i], tvp_pret[j]);
    } else if n == 0 && tl0tv_nev(j) == 0 {
        return 0;
    }
    if n != tl0tv_nev(j) {
        return tvt_k(1);
    }
    return tvt_bor(m, tl0tv_recmis(i, j, n));
}

var tl0tv_cex_i: u64;
var tl0tv_trace: u64;
@total fn tl0tv_trpc(i: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    put('P');
    put_num(i);
    put('\n');
    let q = tvp_ppc[i];
    let n = tvp_ppn[i];
    let k = 0;
    while k < n && k < TVP_PCRUN fuel TVP_PCRUN {
        let j = q + k;
        if j < TVP_PCPOOL {
            put(' ');
            put_num(tvp_poolv[j]);
            put(' ');
            put_num(tvp_poolt[j]);
            put(' ');
            tvt_print_d(5, tvp_poolt[j]);
            put('\n');
        }
        k = k + 1;
    }
    return 0;
}
// trace: one line per query (source path, answer, conflicts, pc length),
// and for a hard one the source path's return and each machine disjunct's
@total fn tl0tv_tr(s: u64, r: u64, c: u64, i: u64, nm: u64) -> u64 {
    put('q');
    put(' ');
    put_num(s);
    put(' ');
    put_num(r);
    put(' ');
    put_num(c);
    put(' ');
    put_num(tvp_ppn[i & 16383]);
    put(' ');
    let nd = 0;
    let m0 = 0;
    while m0 < nm && m0 < TVP_PATHS fuel TVP_PATHS {
        if tl0tv_qm[m0] != 0 {
            nd = nd + 1;
        }
        m0 = m0 + 1;
    }
    put_num(nd);
    put('\n');
    if s == 40 {
        tl0tv_trpc(i);
        m0 = 0;
        let k = 0;
        while m0 < nm && m0 < TVP_PATHS && k < 3 fuel TVP_PATHS {
            if tl0tv_qm[m0] != 0 {
                tl0tv_trpc(tl0tv_pi(1, m0));
                k = k + 1;
            }
            m0 = m0 + 1;
        }
    }
    if c >= 2000 {
        put('S');
        put(' ');
        tvt_print_d(7, tvp_pret[i & 16383]);
        put('\n');
        let m = 0;
        while m < nm && m < TVP_PATHS fuel TVP_PATHS {
            if tl0tv_qm[m] != 0 {
                let j = tl0tv_pi(1, m);
                put('M');
                put_num(m);
                put(' ');
                tvt_print_d(7, tvp_pret[j & 16383]);
                put('\n');
            }
            m = m + 1;
        }
    }
    flush();
    return 0;
}
var tl0tv_cex_j: u64;

// For each source path, one query: under the contract and its condition,
// is there a machine path (one whose condition does not clash outright)
// whose condition holds and whose outcome differs? The disjunction over
// the machine paths goes to the solver at once. 0 validated, 1
// counterexample (tl0tv_cex_i/j), 2 unknown.
var tl0tv_qm: [u64; TVP_PATHS];
@total fn tl0tv_pairs(asm: u64) -> u64 {
    let ns = tvp_np[0];
    let nm = tvp_np[1];
    let unk = 0;
    let s = 0;
    while s < ns && s < TVP_PATHS fuel TVP_PATHS {
        let i = tl0tv_pi(0, s);
        if i >= 16384 {
            return 2;
        }
        tl0tv_markpc(i, 1);
        let ki = tvp_pk[i];
        let d = tvt_k(0);
        let m = 0;
        while m < nm && m < TVP_PATHS fuel TVP_PATHS {
            let j = tl0tv_pi(1, m);
            tl0tv_qm[m] = 0;
            if j >= 16384 {
                tl0tv_markpc(i, 0);
                return 2;
            }
            let kj = tvp_pk[j];
            let h = 0;
            if ki == kj && (ki == TVP_TRAP || ki == TVP_EXIT) {
                h = tl0tv_haltmis(i, j);
            }
            if !(ki == TVP_TRAP && kj == TVP_TRAP && h == 0) && !tl0tv_clash(j) {
                tl0tv_npair = wadd(tl0tv_npair, 1);
                if tl0tv_npair > TL0TV_PAIRMAX || tvt_full {
                    tl0tv_markpc(i, 0);
                    return 2;
                }
                let q = tl0tv_pcterm(j, tvt_k(1));
                if ki == TVP_RET && kj == TVP_RET {
                    q = tvt_band(q, tl0tv_mismatch(i, j));
                } else if h != 0 {
                    q = tvt_band(q, h);
                }
                if !(tvt_isk(q) && tvt_v(q) == 0) {
                    tl0tv_qm[m] = q;
                    d = tvt_bor(d, q);
                }
            }
            m = m + 1;
        }
        tl0tv_markpc(i, 0);
        let q = tvt_band(tl0tv_pcterm(i, asm), d);
        // a source path that breaks a callee's unchecked contract obliges nothing
        if ki == TVP_UB {
            q = tvt_k(0);
        }
        if q == 0 {
            return 2;
        }
        if !(tvt_isk(q) && tvt_v(q) == 0) {
            tl0tv_nq = wadd(tl0tv_nq, 1);
            let c0 = tvb_conflicts;
            let r = tvp_sat(q, TL0TV_QBUDGET);
            if tl0tv_trace != 0 {
                tl0tv_tr(s, r, wsub(tvb_conflicts, c0), i, nm);
            }
            if r == 1 {
                tl0tv_cex_i = i;
                tl0tv_cex_j = tl0tv_which(nm);
                return 1;
            }
            if r == 2 {
                unk = 1;
            }
        }
        s = s + 1;
    }
    if unk {
        return 2;
    }
    return 0;
}

// The machine path whose disjunct the model makes true.
@total fn tl0tv_which(nm: u64) -> u64 {
    let t = 1;
    while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        let op = tvt_op(t);
        if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
            tvt_set(t, tvb_value(t));
        }
        t = t + 1;
    }
    tvt_eval_all();
    let first = TVP_PATHS;
    let m = 0;
    while m < nm && m < TVP_PATHS fuel TVP_PATHS {
        let q = tl0tv_qm[m];
        if q != 0 {
            if first == TVP_PATHS {
                first = m;
            }
            if tvt_get(q) != 0 {
                return TVP_PATHS + m;
            }
        }
        m = m + 1;
    }
    return TVP_PATHS + first;
}

// An outcome as lean/Tl0/Semantics.lean names it: ok v, trap(kind), exit
// code; #DE is the machine's divide fault, which tl0 has no counterpart of.
var tl0tv_tkn: [u8; 96] = "? add sub mul div shift bounds u8 fuel depth carryIn arena write pre span ";
@total fn tl0tv_kind(k: u64) -> u64 {
    return tl0tv_kind2(k, 0);
}
@total fn tl0tv_kind2(k: u64, tk: u64) -> u64 {
    if k == TVP_RET {
        tl0tv_word('o', 'k', 0, 0);
    } else if k == TVP_TRAP {
        tl0tv_word('t', 'r', 'a', 'p');
        if tk != 0 && tk < 15 {
            tl0tv_put('(');
            let i = 0;
            let w = 0;
            while i < 95 && w < tk fuel 96 {
                if tl0tv_tkn[i] == ' ' {
                    w = w + 1;
                }
                i = i + 1;
            }
            while i < 95 && tl0tv_tkn[i] != ' ' fuel 96 {
                tl0tv_put(tl0tv_tkn[i]);
                i = i + 1;
            }
            tl0tv_put(')');
        }
    } else if k == TVP_FAULT {
        tl0tv_word('#', 'D', 'E', 0);
    } else if k == TVP_EXIT {
        tl0tv_word('e', 'x', 'i', 't');
    } else if k == TVP_UB {
        tl0tv_word('u', 'b', 0, 0);
    } else {
        tl0tv_word('?', 0, 0, 0);
    }
    return 0;
}

// Print the counterexample: the parameters' values in the model, and the
// two outcomes evaluated there.
@total fn tl0tv_print_cex(np: u64) -> u64 {
    // inputs: their model values (0 for those no query blasted)
    let t = 1;
    while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        let op = tvt_op(t);
        if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
            tvt_set(t, tvb_value(t));
        }
        t = t + 1;
    }
    tvt_eval_all();
    let k = 0;
    while k < np && k < 64 fuel 64 {
        tl0tv_put(' ');
        tl0tv_put('v');
        tl0tv_putn(k);
        tl0tv_put('=');
        tl0tv_puth(tvt_get(tvt_var(k)));
        k = k + 1;
    }
    let i = tl0tv_cex_i;
    let j = tl0tv_cex_j;
    if i >= 16384 || j >= 16384 {
        return 0;
    }
    tl0tv_put(':');
    tl0tv_put(' ');
    tl0tv_p(23);
    tl0tv_kind2(tvp_pk[i], tvp_ptk[i]);
    if tvp_pk[i] == TVP_RET || tvp_pk[i] == TVP_EXIT {
        tl0tv_put(' ');
        tl0tv_puth(tvt_get(tvp_pret[i]));
    }
    tl0tv_put(',');
    tl0tv_put(' ');
    tl0tv_p(24);
    tl0tv_kind(tvp_pk[j]);
    if tvp_pk[j] == TVP_EXIT {
        tl0tv_put(' ');
        tl0tv_puth(tvt_get(tvp_pret[j]));
    }
    if tvp_pk[j] == TVP_RET {
        tl0tv_put(' ');
        tl0tv_puth(tvt_get(tvp_pret[j]));
        if tvt_get(tvp_pconv[j]) == 0 {
            tl0tv_p(27);
        }
    }
    tl0tv_put(' ');
    tl0tv_put('(');
    tl0tv_putn(tvp_psn[i]);
    tl0tv_put('/');
    tl0tv_putn(tvp_psn[j]);
    tl0tv_p(28);
    // the first record that differs: its index, size, address and value on each side
    let k2 = 0;
    while k2 < tvp_psn[i] && k2 < tvp_psn[j] && k2 < TVP_STRUN fuel TVP_STRUN {
        let x = wadd(tvp_pst[i], k2);
        let y = wadd(tvp_pst[j], k2);
        if x >= TVP_STPOOL || y >= TVP_STPOOL {
            break;
        }
        if tvp_sps[x] != tvp_sps[y] || tvt_get(tvp_spa[x]) != tvt_get(tvp_spa[y]) || tvt_get(tvp_spv[x]) != tvt_get(tvp_spv[y]) {
            tl0tv_put(' ');
            tl0tv_putn(k2);
            tl0tv_put(':');
            tl0tv_putn(tvp_sps[x]);
            tl0tv_put(' ');
            tl0tv_puth(tvt_get(tvp_spa[x]));
            tl0tv_put(' ');
            tl0tv_puth(tvt_get(tvp_spv[x]));
            tl0tv_put('/');
            tl0tv_putn(tvp_sps[y]);
            tl0tv_put(' ');
            tl0tv_puth(tvt_get(tvp_spa[y]));
            tl0tv_put(' ');
            tl0tv_puth(tvt_get(tvp_spv[y]));
            break;
        }
        k2 = k2 + 1;
    }
    return 0;
}

// Run both sides once more on the counterexample's inputs, with concrete
// memory holding the bytes the model gave the loads of the initial
// memory: 1 when the outcomes differ there too (the counterexample is
// real, not an artefact of memory as an uninterpreted function), 0 when
// they agree, 2 when a run did not finish.
@total fn tl0tv_cm_init() -> u64 {
    tvp_cm_clear();
    let t = 1;
    let n = tvt_n;
    while t < n && t < TVT_CAP fuel TVT_CAP {
        let op = tvt_op(t);
        if (op == TO_LD64 || op == TO_LD8) && tvt_v(t) == 0 {
            let w = 8;
            if op == TO_LD8 {
                w = 1;
            }
            tvp_cm_put(tvt_get(tvt_a(t)), tvt_get(t), w, 1);
        }
        t = t + 1;
    }
    return 0;
}

@total fn tl0tv_confirm(fi: u64, start: u64, np: u64) -> u64 {
    let id = 0;
    let n0 = tvt_n;
    while id < 96 fuel 96 {
        let v = tvt_var(id);
        if v < n0 {
            tvt_cval[id] = tvt_get(v);
        } else {
            tvt_cval[id] = 0;
        }
        id = id + 1;
    }
    tl0tv_cm_init();
    tvt_cmode = 1;
    tvp_conc = 1;
    tvp_prune = 0;
    tvp_reset();
    tvp_side_begin();
    tvq_run(fi);
    // the machine starts from the same memory
    tvt_cmode = 0;
    tl0tv_cm_init();
    tvt_cmode = 1;
    tvp_side_begin();
    tvm_run(start, np);
    tvt_cmode = 0;
    tvp_conc = 0;
    if tvp_np[0] != 1 || tvp_np[1] != 1 {
        return 2;
    }
    let i = 0;
    let j = TVP_PATHS;
    let ki = tvp_pk[i];
    let kj = tvp_pk[j];
    if ki == TVP_OOS || kj == TVP_OOS {
        return 2;
    }
    if ki != kj {
        return 1;
    }
    if ki == TVP_TRAP {
        return 0;
    }
    if tvp_pret[i] != tvp_pret[j] {
        return 1;
    }
    if ki == TVP_EXIT {
        return 0;
    }
    let ns = tvp_psn[i];
    if ns != tvp_psn[j] {
        return 1;
    }
    let k = 0;
    while k < ns && k < TVP_STRUN fuel TVP_STRUN {
        let x = tvp_pst[i] + k;
        let y = tvp_pst[j] + k;
        if x >= TVP_STPOOL || y >= TVP_STPOOL {
            return 2;
        }
        if tvp_spa[x] != tvp_spa[y] || tvp_spv[x] != tvp_spv[y] || tvp_sps[x] != tvp_sps[y] {
            return 1;
        }
        k = k + 1;
    }
    if tvp_pconv[j] != tvt_k(1) || tvp_pcy[i] != tvp_pcy[j] {
        return 1;
    }
    return 0;
}

// Whether path i is one no input takes: its condition, with the
// assumptions and the facts, unsatisfiable (a checked proof). A path that
// went out of scope obliges nothing then, whatever stopped it (a loop on
// a branch no input takes runs into a budget on decisions already made,
// with no new fork for pruning to rule out).
@total fn tl0tv_dead(i: u64) -> u64 {
    let a = tvt_k(1);
    if tvp_asm != 0 {
        a = tvp_asm;
    }
    if tvp_facts != 0 {
        a = tvt_band(a, tvp_facts);
    }
    let q = tl0tv_pcterm(i, a);
    if q == 0 || tvt_full {
        return 0;
    }
    if tvt_isk(q) {
        return tvt_v(q) == 0;
    }
    let nq = tvb_nq;
    let r = tvp_sat(q, TVP_PBUDGET);
    tvb_nq = nq;
    return r == 0;
}

// Run side s (0 source of fn fi, 1 machine code at start) to all paths;
// 0 when complete, else the first out-of-scope path's why.
var tl0tv_why_at: u64;
@total fn tl0tv_side(s: u64, fi: u64, start: u64, np: u64) -> u64 {
    tvp_side_begin();
    if s <= 1 {
        tvp_side = s;
    }
    let n = 0;
    while n < TVP_PATHS fuel TVP_PATHS {
        if s == 0 {
            tvq_run(fi);
        } else {
            tvm_run(start, np);
        }
        if s > 1 {
            return 1;
        }
        let c = tvp_np[s];
        if tvp_over || c == 0 || c > TVP_PATHS {
            return 1;
        }
        let i = s * TVP_PATHS + c - 1;
        if i < 16384 && tvp_pk[i] == TVP_OOS && tl0tv_dead(i) {
            // no input takes it: dropped (its pool entries left unused)
            tvp_np[s] = c - 1;
        } else if i < 16384 && tvp_pk[i] == TVP_OOS {
            tl0tv_why_at = tvp_why_at;
            if tvp_why == 0 {
                return 2;
            }
            return tvp_why;
        }
        if tvt_full {
            return 3;
        }
        if tvb_over {
            return 5;
        }
        if tl0tv_trace != 0 && (n & 63) == 0 {
            put('p');
            put(' ');
            put_num(s);
            put(' ');
            put_num(n);
            put(' ');
            put_num(tvp_npq);
            put(' ');
            put_num(tvb_conflicts);
            put(' ');
            put_num(tvp_npc);
            put(' ');
            put_num(tvt_n);
            put('\n');
            flush();
        }
        if !tvp_next() {
            return 0;
        }
        n = n + 1;
        if n >= TVP_SIDE_MAX || (tl0tv_bounded != 0 && n >= TL0TV_BOUND) {
            return 4;
        }
    }
    return 4;
}

// The entry facts the checker took for function i's parameters from its
// callers (tl0c/infer.tl in_param: a function with no attribute, off every
// cycle and called, starts with each parameter in the join of what its
// calls pass), as a boolean term; tl0tv_inf 1 when any is not all of u64.
var tl0tv_inf: u64;
@total fn tl0tv_entry(i: u64, np: u64) -> u64 {
    let a = tvt_k(1);
    tl0tv_inf = 0;
    if i >= SF_FN || sf_cyc[i] != 0 || in_nc[i] == 0 || !in_open(i) {
        return a;
    }
    let k = 0;
    while k < np && k < IN_NP fuel IN_NP {
        let q = i * IN_NP + k;
        if q < IN_PCAP {
            let lo = in_lo[q];
            let hi = in_hi[q];
            if lo != 0 || hi != TVT_ALL {
                tl0tv_inf = 1;
                let v = tvt_var(k);
                a = tvt_band(a, tvt_band(tvt_ule(tvt_k(lo), v), tvt_ule(v, tvt_k(hi))));
            }
        }
        k = k + 1;
    }
    return a;
}

// Set when the function just checked was validated (tl0tv_super runs then).
var tl0tv_after: u64;

// The end of function i's code: the next function's start, or asm_len.
@total fn tl0tv_end(start: u64) -> u64 {
    let e = asm_len;
    let j = 0;
    while j < n_fl && j < MAX_FN fuel MAX_FN {
        let s = fl_sym[j];
        if s < SYM_CAP {
            let p = tl0tv_pos(fn_label[s]);
            if p > start && p < e {
                e = p;
            }
        }
        j = j + 1;
    }
    return e;
}

// The code of validated function s, [st, end), for the Lean statement:
// "tl0tv-lean: NAME POS END TRAP", then its bytes in decimal, 32 a line,
// each line "tl0tv-lean: bytes B ...", then "tl0tv-lean: end".
@total fn tl0tv_lean_emit(s: u64, st: u64, end: u64, trap: u64) -> u64 {
    tl0tv_word('t', 'l', '0', 't');
    tl0tv_word('v', '-', 'l', 'e');
    tl0tv_word('a', 'n', ':', ' ');
    tl0tv_put_sym(s);
    tl0tv_put(' ');
    tl0tv_putn(st);
    tl0tv_put(' ');
    tl0tv_putn(end);
    tl0tv_put(' ');
    tl0tv_putn(trap);
    let q = st;
    let k = 0;
    while q < end && q < ASM_CAP fuel ASM_CAP {
        if k % 32 == 0 {
            tl0tv_put('\n');
            tl0tv_word('t', 'l', '0', 't');
            tl0tv_word('v', '-', 'l', 'e');
            tl0tv_word('a', 'n', ':', ' ');
            tl0tv_word('b', 'y', 't', 'e');
            tl0tv_put('s');
        }
        tl0tv_put(' ');
        tl0tv_putn(asm_code[q]);
        q = q + 1;
        k = k + 1;
    }
    tl0tv_put('\n');
    tl0tv_word('t', 'l', '0', 't');
    tl0tv_word('v', '-', 'l', 'e');
    tl0tv_word('a', 'n', ':', ' ');
    tl0tv_word('e', 'n', 'd', '\n');
    return 0;
}

// Planted bugs (the negative control): in function i's code [st, end),
// each conditional jump but the first (the depth guard) with its
// condition negated, each add r/m, r or add r, r/m made a sub, each VEX
// vpor made a vpxor (and the reverse) and each VEX.256 vmovdqu load made a
// VEX.128 one (its upper 16 bytes then 0); up to 4 of each. Every one must come out a counterexample (killed) or the
// validator could not tell that code from the program; one that comes out
// validated is printed SURVIVED (an equivalent mutant passes too: a jump
// to the next instruction, an add of 0).
@total fn tl0tv_mutants(i: u64, trap: u64, st: u64, end: u64) -> u64 {
    // the effects of the check that validated it
    let k = 0;
    while k < tl0tv_nevpc && k < 8 fuel 8 {
        tl0tv_evs[k] = tl0tv_evpc[k];
        k = k + 1;
    }
    tl0tv_nevs = k;
    let n = tvo_decode(st, end);
    k = 0;
    let nj = 0;
    let na = 0;
    let nv = 0;
    while k < n && k < TVO_INS fuel TVO_INS {
        let p = tvo_ip[k];
        let q = p;
        let b = 0;
        if q < ASM_CAP {
            b = asm_code[q];
        }
        if (b & 0xf0) == 0x40 && q + 1 < ASM_CAP {
            q = q + 1;
            b = asm_code[q];
        }
        let at = ASM_CAP;
        let x = 0;
        if tvo_ibr[k] == XD_BR_JCC {
            if nj >= 1 && nj <= 4 {
                if b == 0x0f && q + 1 < ASM_CAP {
                    at = q + 1;
                    x = 1;
                } else {
                    at = q;
                    x = 1;
                }
            }
            nj = wadd(nj, 1);
        } else if (b == 0x01 || b == 0x03) && na < 4 {
            at = q;
            x = 0x28;
            na = na + 1;
        } else if (b == 0xc5 || b == 0xc4) && nv < 4 {
            // the byte with L (and pp), then the opcode
            let lb = wadd(q, 1);
            if b == 0xc4 {
                lb = wadd(q, 2);
            }
            let ob = wadd(lb, 1);
            if ob < ASM_CAP && lb < ASM_CAP {
                let op = asm_code[ob];
                let lv = asm_code[lb];
                if op == 0xeb || op == 0xef {
                    at = ob;
                    x = 0x04;
                    nv = nv + 1;
                } else if op == 0x6f && (lv & 4) != 0 {
                    at = lb;
                    x = 0x04;
                    nv = nv + 1;
                }
            }
        }
        if at < ASM_CAP {
            tl0tv_mut1(i, trap, at, x, wsub(p, st));
        }
        k = k + 1;
    }
    tl0tv_loop_mutants(i, trap, st, end);
    tl0tv_eff_mutants(i, trap, st);
    return 0;
}

// The code positions after the syscalls the machine side ran (each
// effect's, tl0tv/path.tl tvp_event), for the planted bugs below.
var tl0tv_evpc: [u64; 8];
var tl0tv_nevpc: u64;
@total fn tl0tv_evpos(p: u64) -> u64 {
    let k = 0;
    while k < tl0tv_nevpc && k < 8 fuel 8 {
        if tl0tv_evpc[k] == p {
            return 0;
        }
        k = k + 1;
    }
    if tl0tv_nevpc < 8 {
        tl0tv_evpc[tl0tv_nevpc] = p;
        tl0tv_nevpc = tl0tv_nevpc + 1;
    }
    return 0;
}
// Whether the code at p holds bytes a, b, c (b or c 256: any).
@total fn tl0tv_at3(p: u64, a: u64, b: u64, c: u64) -> u64 {
    if p >= ASM_CAP - 3 {
        return 0;
    }
    return asm_code[p] == a && (b == 256 || asm_code[p + 1] == b) && (c == 256 || asm_code[p + 2] == c);
}
// Whether the code at p is three pushes of constants (mov eax, imm32;
// push rax), a write's fd, offset and length as tl0c pushes them.
@total fn tl0tv_rw(p: u64) -> u64 {
    let d = 0;
    while d < 3 fuel 3 {
        let q = wadd(p, wmul(d, 6));
        if !tl0tv_at3(q, 0xb8, 256, 256) || !tl0tv_at3(wadd(q, 5), 0x50, 256, 256) {
            return 0;
        }
        d = d + 1;
    }
    return 1;
}
// The syscall number's byte of the syscall at s (mov eax, imm32 or movabs
// rax, imm64 just before it), or ASM_CAP.
@total fn tl0tv_nrb(s: u64) -> u64 {
    if s >= 10 && tl0tv_at3(s - 10, 0x48, 0xb8, 256) {
        return wsub(s, 8);
    }
    if s >= 5 && s < ASM_CAP && asm_code[s - 5] == 0xb8 {
        return s - 4;
    }
    return ASM_CAP;
}

// Planted bugs in the effects function i's code ran (the syscalls of the
// check before, tl0tv_evpc; offsets in the report are from the function's
// start st to the byte planted, wrapping when the code is before it): a write (tl0c/x86.tl
// asm_sys_rw) dropped (its syscall made mov eax, eax), made another
// syscall (number 1 made 3) or given its offset as its length and the
// reverse (pop rdx and pop rsi swapped); for the arena's mapping
// (tl0c/gen.tl gen_runtime), the mmap made a file mapping (MAP_ANONYMOUS
// dropped: memory not zeroed) or a read-only one, mmap and madvise swapped
// (the effects reordered), and in arena_alloc's code the size's rounding
// wrong (add 7 made add 15, and -8 made and -4), its bound's ja negated
// and the store of the next free byte made a load (the allocation
// dropped). Each must come out a counterexample, as tl0tv_mutants' do.
var tl0tv_evs: [u64; 8];
var tl0tv_nevs: u64;
@total fn tl0tv_eff_mutants(i: u64, trap: u64, st: u64) -> u64 {
    let n = tl0tv_nevs;
    let mad = ASM_CAP;
    let wr = ASM_CAP;
    let k = 0;
    while k < n && k < 8 fuel 8 {
        let s = wsub(tl0tv_evs[k], 2);
        let nb = tl0tv_nrb(s);
        if nb < ASM_CAP && asm_code[nb] == 28 {
            mad = nb;
        }
        k = k + 1;
    }
    k = 0;
    while k < n && k < 8 fuel 8 {
        let s = wsub(tl0tv_evs[k], 2);
        let nb = tl0tv_nrb(s);
        if nb < ASM_CAP && s < ASM_CAP - 2 && asm_code[nb] == 1 && s >= 74 && tl0tv_at3(wsub(s, 57), 0x5a, 0x5e, 256) && tl0tv_rw(wsub(s, 75)) {
            // the arguments of this write and of the one before exchanged
            // (the two writes reordered)
            if wr < ASM_CAP {
                let d = 0;
                while d < 3 fuel 3 {
                    let p = wadd(wr, wmul(d, 6));
                    let q = wadd(wsub(s, 74), wmul(d, 6));
                    if p < ASM_CAP && q < ASM_CAP {
                        tl0tv_mq(p, asm_code[p] ^ asm_code[q]);
                        tl0tv_mq(q, asm_code[p] ^ asm_code[q]);
                    }
                    d = d + 1;
                }
                tl0tv_mutgo(i, trap, wsub(wsub(s, 74), st));
            }
            wr = wsub(s, 74);
        }
        if nb < ASM_CAP && s < ASM_CAP - 2 && asm_code[nb] == 1 {
            tl0tv_mut2(i, trap, s, 0x86, wadd(s, 1), 0xc5, wsub(s, st));
            tl0tv_mut2(i, trap, nb, 2, ASM_CAP, 0, wsub(nb, st));
            if s >= 57 && tl0tv_at3(wsub(s, 57), 0x5a, 0x5e, 256) {
                tl0tv_mut2(i, trap, wsub(s, 57), 4, wsub(s, 56), 4, wsub(wsub(s, 57), st));
            }
        } else if nb < ASM_CAP && asm_code[nb] == 9 {
            let j = 0;
            while j < 32 && j < s fuel 32 {
                let p = wsub(wsub(s, 1), j);
                if tl0tv_at3(p, 0x41, 0xba, 0x22) {
                    tl0tv_mut2(i, trap, wadd(p, 2), 0x20, ASM_CAP, 0, wsub(wadd(p, 2), st));
                }
                if tl0tv_at3(p, 0xba, 3, 0) {
                    tl0tv_mut2(i, trap, wadd(p, 1), 2, ASM_CAP, 0, wsub(wadd(p, 1), st));
                }
                j = j + 1;
            }
            if mad < ASM_CAP {
                tl0tv_mut2(i, trap, nb, 0x15, mad, 0x15, wsub(nb, st));
            }
            let a = tl0tv_pos(l_arena);
            j = 0;
            while j < 128 && a != 0 fuel 128 {
                let p = wadd(a, j);
                if tl0tv_at3(p, 0x48, 0x83, 0xc0) && tl0tv_at3(wadd(p, 3), 7, 256, 256) {
                    tl0tv_mut2(i, trap, wadd(p, 3), 0x08, ASM_CAP, 0, wsub(wadd(p, 3), st));
                } else if tl0tv_at3(p, 0x48, 0x83, 0xe0) && tl0tv_at3(wadd(p, 3), 0xf8, 256, 256) {
                    tl0tv_mut2(i, trap, wadd(p, 3), 0x04, ASM_CAP, 0, wsub(wadd(p, 3), st));
                } else if tl0tv_at3(p, 0x48, 0x3b, 0x71) && tl0tv_at3(wadd(p, 4), 0x0f, 0x87, 256) {
                    tl0tv_mut2(i, trap, wadd(p, 5), 1, ASM_CAP, 0, wsub(wadd(p, 5), st));
                } else if tl0tv_at3(p, 0x48, 0x89, 0x31) {
                    tl0tv_mut2(i, trap, wadd(p, 1), 2, ASM_CAP, 0, wsub(wadd(p, 1), st));
                }
                j = j + 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// One planted bug: byte at of the code xor x, checked quietly, then put
// back; prints its verdict at offset off.
@total fn tl0tv_mut1(i: u64, trap: u64, at: u64, x: u64, off: u64) -> u64 {
    return tl0tv_mut2(i, trap, at, x, ASM_CAP, 0, off);
}
// The same, with byte at2 xor x2 too (at2 ASM_CAP: none).
@total fn tl0tv_mut2(i: u64, trap: u64, at: u64, x: u64, at2: u64, x2: u64, off: u64) -> u64 {
    tl0tv_mq(at, x);
    tl0tv_mq(at2, x2);
    return tl0tv_mutgo(i, trap, off);
}
// The bytes (code position, xor) of the bug being planted, up to 8.
var tl0tv_mat: [u64; 8];
var tl0tv_mx: [u64; 8];
var tl0tv_mold: [u64; 8];
var tl0tv_mn: u64;
@total fn tl0tv_mq(at: u64, x: u64) -> u64 {
    if at < ASM_CAP && tl0tv_mn < 8 {
        tl0tv_mat[tl0tv_mn] = at;
        tl0tv_mx[tl0tv_mn] = x;
        tl0tv_mn = tl0tv_mn + 1;
    }
    return 0;
}
// Plant the queued bytes, check quietly, put them back; prints the verdict
// at offset off.
@total fn tl0tv_mutgo(i: u64, trap: u64, off: u64) -> u64 {
    let n = tl0tv_mn;
    tl0tv_mn = 0;
    if n == 0 || (tl0tv_monly != 0 && tl0tv_monly != wadd(off, 1)) {
        return 0;
    }
    let k = 0;
    while k < n && k < 8 fuel 8 {
        let at = tl0tv_mat[k];
        if at < ASM_CAP {
            tl0tv_mold[k] = asm_code[at];
            asm_code[at] = (asm_code[at] ^ tl0tv_mx[k]) & 255;
        }
        k = k + 1;
    }
    let c0 = tl0tv_nval;
    let c1 = tl0tv_ncex;
    let c2 = tl0tv_nunk;
    let c3 = tl0tv_noos;
    let c4 = tl0tv_tpaths;
    let c5 = tl0tv_tq;
    tl0tv_quiet = 1;
    tl0tv_check(i, trap);
    tl0tv_quiet = 0;
    if tl0tv_trace != 0 {
        put('v');
        put(' ');
        put_num(tl0tv_last);
        put('\n');
    }
    tl0tv_nval = c0;
    tl0tv_ncex = c1;
    tl0tv_nunk = c2;
    tl0tv_noos = c3;
    tl0tv_tpaths = c4;
    tl0tv_tq = c5;
    while k > 0 fuel 8 {
        k = k - 1;
        let at = tl0tv_mat[k];
        if at < ASM_CAP {
            asm_code[at] = tl0tv_mold[k] & 255;
        }
    }
    tl0tv_p(0);
    if i < MAX_FN {
        tl0tv_put_sym(fl_sym[i]);
    }
    tl0tv_p(16);
    tl0tv_put('+');
    tl0tv_putn(off);
    tl0tv_nmut = wadd(tl0tv_nmut, 1);
    if tl0tv_last == 1 {
        tl0tv_nkill = wadd(tl0tv_nkill, 1);
        tl0tv_p(17);
    } else {
        tl0tv_nsurv = wadd(tl0tv_nsurv, 1);
        tl0tv_p(18);
    }
    tl0tv_put('\n');
    flush();
    return 0;
}

// Planted bugs in loop bodies (between an IC_LOOP event and its IC_POOL,
// tl0c/cost.tl), up to 4: an add of an immediate to a register made a sub
// (81 or 83 /0 to /5: the induction runs backwards), a cmp's operands
// swapped (39 and 3b) ahead of an ordered jcc. Each must come out a
// counterexample, as tl0tv_mutants' do.
var tl0tv_lstk: [u64; 64];
@total fn tl0tv_loop_mutants(i: u64, trap: u64, st: u64, end: u64) -> u64 {
    let n = tvo_decode(st, end);
    let nm = 0;
    let k = 0;
    while k < n && k < TVO_INS && nm < 4 fuel TVO_INS {
        let p = tvo_ip[k];
        if tl0tv_inloop(p, st) {
            let q = p;
            let b = 0;
            if q < ASM_CAP {
                b = asm_code[q];
            }
            if (b & 0xf0) == 0x40 && q < ASM_CAP - 1 {
                q = q + 1;
                b = asm_code[q];
            }
            if (b == 0x81 || b == 0x83) && q < ASM_CAP - 2 && (asm_code[q + 1] & 0xf8) == 0xc0 {
                tl0tv_mut1(i, trap, q + 1, 0x28, wsub(p, st));
                nm = nm + 1;
            } else if (b == 0x39 || b == 0x3b) && k + 1 < n && tl0tv_ordered_jcc(tvo_ip[k + 1]) {
                // (a swap ahead of je or jne is the same test)
                tl0tv_mut1(i, trap, q, 2, wsub(p, st));
                nm = nm + 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Whether the instruction at p is a conditional jump that is not je/jne.
@total fn tl0tv_ordered_jcc(p: u64) -> u64 {
    if p >= ASM_CAP - 1 {
        return 0;
    }
    let b = asm_code[p];
    let cc = 4;
    if b >= 0x70 && b <= 0x7f {
        cc = b & 15;
    } else if b == 0x0f && asm_code[p + 1] >= 0x80 && asm_code[p + 1] <= 0x8f {
        cc = asm_code[p + 1] & 15;
    }
    return cc != 4 && cc != 5;
}

// Whether code position p (in a function starting at st) is in a loop's
// body: some IC_LOOP event at or before it whose IC_POOL comes after it.
@total fn tl0tv_inloop(p: u64, st: u64) -> u64 {
    let e = ic_n;
    if e > IC_CAP {
        e = IC_CAP;
    }
    let d = 0;
    let x = 0;
    while x < e fuel IC_CAP {
        let q = ic_ep[x];
        if q > p {
            return d > 0;
        }
        if q >= st {
            if ic_ek[x] == IC_LOOP {
                d = wadd(d, 1);
            } else if ic_ek[x] == IC_POOL && d > 0 {
                d = d - 1;
            }
        }
        x = x + 1;
    }
    return 0;
}

// What an out-of-scope code means, as a word before it: 1 to 5 tl0tv's
// budgets, 100 + n the source side (tl0tv/src.tl tvq_out), 200 + n the
// machine side (tl0tv/mach.tl tvm_oos).
var tl0tv_whys: [u8; 96] = "? table decisions stores terms paths budget intrinsic call ";
@total fn tl0tv_why_word(c: u64) -> u64 {
    let w = 0;
    if c == 1 || c == 3 {
        w = 1;
    } else if c == 2 {
        w = 2;
    } else if c == 4 {
        w = 5;
    } else if c == 5 {
        w = 6;
    } else if c == 113 {
        w = 7;
    } else if c == 112 || c == 105 {
        w = 8;
    }
    if w == 0 {
        return 0;
    }
    let i = 0;
    let k = 0;
    while i < 95 && k < w fuel 96 {
        if tl0tv_whys[i] == ' ' {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 95 && tl0tv_whys[i] != ' ' fuel 96 {
        tl0tv_put(tl0tv_whys[i]);
        i = i + 1;
    }
    tl0tv_put(' ');
    return 0;
}

// Check function i (fl index).
@total fn tl0tv_check(i: u64, trap: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    let sym = fl_sym[i];
    if sym >= SYM_CAP {
        return 0;
    }
    let start = tl0tv_pos(fn_label[sym]);
    let np = fn_np[sym];
    tl0tv_nevpc = 0;
    // a function that runs a loop: first with cut points at its loops'
    // heads (tl0tv/cut.tl), then random tests, then every path
    if tl0tv_nocut == 0 && tvc_has_loop(i) {
        let rc = tvc_check(i, start, np);
        if tl0tv_trace != 0 {
            put('c');
            put(' ');
            put_num(rc);
            put(' ');
            put_num(tvc_n);
            put(' ');
            put_num(tvc_runs);
            put('\n');
            flush();
        }
        if rc == 0 {
            tl0tv_last = 0;
            tl0tv_nval = wadd(tl0tv_nval, 1);
            if tl0tv_super != 0 {
                tl0tv_after = 1;
            }
            tl0tv_p(0);
            tl0tv_put_sym(sym);
            tl0tv_p(1);
            tl0tv_putn(tvc_tp0);
            tl0tv_p(5);
            tl0tv_putn(tvc_tp1);
            tl0tv_p(6);
            tl0tv_putn(tvc_tq);
            tl0tv_p(7);
            tl0tv_putn(tvb_conflicts);
            tl0tv_p(8);
            tvc_put_cuts(tvc_n);
            if tl0tv_inf {
                tl0tv_p(9);
            }
            tl0tv_put(')');
            tl0tv_put('\n');
            flush();
            tl0tv_tpaths = wadd(tl0tv_tpaths, wadd(tvc_tp0, tvc_tp1));
            tl0tv_tq = wadd(tl0tv_tq, tvc_tq);
            return 0;
        }
        if tvc_refute(i, start, np) {
            tl0tv_last = 1;
            tl0tv_ncex = wadd(tl0tv_ncex, 1);
            tl0tv_p(0);
            tl0tv_put_sym(sym);
            tvc_print_cex(np);
            flush();
            return 0;
        }
        tl0tv_bounded = 1;
    }
    tvb_reset();
    tvt_reset();
    tvs_reset();
    tvp_reset();
    tvm_trap = trap;
    tl0tv_nq = 0;
    tl0tv_npair = 0;
    tvb_nq = 0;
    tvb_over = 0;
    tvb_conflicts = 0;
    tvb_nr[0] = 0;
    tvb_nr[1] = 0;
    tvb_nr[2] = 0;
    tvb_nr[3] = 0;
    tvb_nbf = 0;
    tl0tv_p(0);
    tl0tv_put_sym(sym);
    let asm = tvt_band(tvq_assume(i), tl0tv_entry(i, np));
    tvp_asm = asm;
    tvp_prune = 1;
    tvp_nprune = 0;
    let w0 = tl0tv_side(0, i, 0, np);
    // bounded: the paths taken so far, for a counterexample only
    let part = 0;
    if tl0tv_bounded != 0 && w0 == 4 {
        w0 = 0;
        part = 1;
    }
    if tl0tv_trace != 0 {
        put('s');
        put(' ');
        put_num(w0);
        put(' ');
        put_num(tvp_np[0]);
        put('\n');
        let z = 0;
        while z < tvp_np[0] && z < 64 fuel 64 {
            put('k');
            put(' ');
            put_num(tvp_pk[z]);
            put(' ');
            put_num(tvp_ppn[z]);
            put(' ');
            tvt_print_d(4, tvp_pret[z]);
            put('\n');
            z = z + 1;
        }
        flush();
    }
    let w1 = 0;
    if w0 == 0 {
        w1 = tl0tv_side(1, i, start, np);
        if tl0tv_bounded != 0 && w1 == 4 {
            w1 = 0;
            part = 1;
        }
    }
    tl0tv_bounded = 0;
    if w0 != 0 || w1 != 0 {
        tl0tv_noos = wadd(tl0tv_noos, 1);
        tl0tv_p(4);
        if w0 != 0 {
            tl0tv_p(23);
            tl0tv_why_word(w0);
            tl0tv_putn(w0);
            tl0tv_p(25);
            let wa = tl0tv_why_at;
            if wa < MAX_TOK {
                tl0tv_putn(tok_line[wa]);
            }
        } else {
            tl0tv_p(24);
            tl0tv_why_word(w1);
            tl0tv_putn(w1);
            tl0tv_p(26);
            tl0tv_putn(wsub(tl0tv_why_at, start));
        }
        tl0tv_put(')');
        tl0tv_put('\n');
        tl0tv_last = 3;
        return 0;
    }
    let fx = tvp_facts;
    if fx != 0 {
        asm = tvt_band(asm, fx);
    }
    let r = tl0tv_pairs(asm);
    if part != 0 && r != 1 {
        // no disagreement among the paths taken: no proof either
        tl0tv_noos = wadd(tl0tv_noos, 1);
        tl0tv_p(4);
        tl0tv_p(26);
        tl0tv_putn(TL0TV_BOUND);
        tl0tv_put(')');
        tl0tv_put('\n');
        tl0tv_last = 3;
        flush();
        return 0;
    }
    tl0tv_last = r;
    if tvb_over && r == 0 {
        r = 2;
    }
    if r == 0 && tl0tv_super != 0 {
        tl0tv_after = 1;
    }
    if r == 0 {
        tl0tv_nval = wadd(tl0tv_nval, 1);
        tl0tv_p(1);
    } else if r == 1 {
        tl0tv_ncex = wadd(tl0tv_ncex, 1);
        tl0tv_p(2);
        tl0tv_print_cex(np);
        let np0 = tvp_np[0];
        let np1 = tvp_np[1];
        let cf = tl0tv_confirm(i, start, np);
        if cf == 1 {
            tl0tv_p(20);
        } else if cf == 0 {
            tl0tv_p(21);
        } else {
            tl0tv_p(22);
        }
        tvp_np[0] = np0;
        tvp_np[1] = np1;
        tl0tv_put(' ');
        tl0tv_put('(');
    } else {
        tl0tv_nunk = wadd(tl0tv_nunk, 1);
        tl0tv_p(3);
    }
    tl0tv_putn(tvp_np[0]);
    tl0tv_p(5);
    tl0tv_putn(tvp_np[1]);
    tl0tv_p(6);
    tl0tv_putn(tl0tv_nq);
    tl0tv_p(7);
    tl0tv_putn(tvb_conflicts);
    tl0tv_p(8);
    if r == 0 && tl0tv_inf {
        tl0tv_p(9);
    }
    tl0tv_tpaths = wadd(tl0tv_tpaths, wadd(tvp_np[0], tvp_np[1]));
    tl0tv_tq = wadd(tl0tv_tq, tl0tv_nq);
    tl0tv_put(')');
    tl0tv_put('\n');
    flush();
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        tl0tv_p(29);
        tl0tv_put('\n');
        flush();
        return 2;
    }
    let a = sys_argv(1);
    let n = 0;
    while n < 63 && load8(a + n) != 0 fuel 64 {
        tl0tv_pre[n] = load8(a + n);
        n = n + 1;
    }
    // NAME= checks that function alone
    if n > 0 && tl0tv_pre[n - 1] == '=' {
        tl0tv_exact = 1;
        n = n - 1;
    }
    tl0tv_npre = n;
    if argc() > 2 {
        let m = sys_argv(2);
        if load8(m) == 't' {
            tl0tv_trace = 1;
        }
        // xOFF: trace the planted bugs at code offset OFF only
        if load8(m) == 'x' {
            tl0tv_mutate = 1;
            tl0tv_trace = 1;
            let k = 1;
            let v = 0;
            while k < 12 && load8(m + k) >= '0' && load8(m + k) <= '9' && v < 100000000 fuel 12 {
                v = wadd(wmul(v, 10), wsub(load8(m + k), '0'));
                k = k + 1;
            }
            tl0tv_monly = wadd(v, 1);
            if load8(m + k) == 'n' {
                tl0tv_nocut = 1;
            }
        }
        // tm: trace while planting bugs
        if load8(m) == 't' && load8(m + 1) == 'm' {
            tl0tv_mutate = 1;
        }
        if load8(m) == 's' {
            tl0tv_super = 1;
        }
        if load8(m) == 'm' {
            tl0tv_mutate = 1;
        }
        if load8(m) == 'n' {
            tl0tv_nocut = 1;
            if load8(m + 1) == 't' {
                tl0tv_trace = 1;
            }
        }
        if load8(m) == 'd' {
            tl0tv_dump = 1;
        }
        if load8(m) == 'l' {
            tl0tv_lean = 1;
        }
    }
    read_all();
    tl0tv_compile();
    tvh_index_fns();
    tvp_globals();
    let trap = tl0tv_pos(t0_g_trap);
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        if tl0tv_match(fl_sym[i]) && tl0tv_dump != 0 {
            let s0 = fl_sym[i];
            if s0 < SYM_CAP {
                let st = tl0tv_pos(fn_label[s0]);
                let en = tl0tv_end(st);
                tvc_dump(st, en);
            }
        } else if tl0tv_match(fl_sym[i]) {
            tl0tv_after = 0;
            tl0tv_nfn = wadd(tl0tv_nfn, 1);
            tl0tv_check(i, trap);
            let s = fl_sym[i];
            if tl0tv_after != 0 && s < SYM_CAP {
                let st = tl0tv_pos(fn_label[s]);
                tvo_fn(s, st, tl0tv_end(st));
            }
            if tl0tv_lean != 0 && tl0tv_last == 0 && s < SYM_CAP {
                let st = tl0tv_pos(fn_label[s]);
                tl0tv_lean_emit(s, st, tl0tv_end(st), trap);
            }
            if tl0tv_mutate != 0 && tl0tv_last == 0 && s < SYM_CAP {
                let st = tl0tv_pos(fn_label[s]);
                tl0tv_mutants(i, trap, st, tl0tv_end(st));
            }
        }
        i = i + 1;
    }
    // tl0tv: V/N functions validated (P paths, Q queries; F FAIL, U unknown, O out of scope)
    tl0tv_p(0);
    tl0tv_putn(tl0tv_nval);
    tl0tv_put('/');
    tl0tv_putn(tl0tv_nfn);
    tl0tv_p(10);
    tl0tv_putn(tl0tv_tpaths);
    tl0tv_p(11);
    tl0tv_putn(tl0tv_tq);
    tl0tv_p(12);
    tl0tv_putn(tl0tv_ncex);
    tl0tv_p(13);
    tl0tv_putn(tl0tv_nunk);
    tl0tv_p(14);
    tl0tv_putn(tl0tv_noos);
    tl0tv_p(15);
    tl0tv_put('\n');
    if tl0tv_mutate != 0 {
        tl0tv_p(19);
        tl0tv_putn(tl0tv_nkill);
        tl0tv_put('/');
        tl0tv_putn(tl0tv_nmut);
        tl0tv_put('\n');
    }
    if tl0tv_super != 0 {
        tl0tv_p(30);
        tl0tv_putn(tvo_nfound);
        tl0tv_p(31);
        tl0tv_putn(tvo_saved_ins);
        tl0tv_p(32);
        tl0tv_putn(tvo_saved_bytes);
        tl0tv_p(33);
        tl0tv_putn(tvo_saved_cost);
        tl0tv_p(34);
        tl0tv_putn(tvo_nenc);
        tl0tv_p(35);
        tl0tv_putn(tvo_encb);
        tl0tv_p(36);
        tl0tv_put('\n');
    }
    flush();
    if tl0tv_ncex != 0 || tl0tv_nsurv != 0 {
        return 1;
    }
    return 0;
}
