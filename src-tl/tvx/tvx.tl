// tvx: translation validation of tl0c's machine code against tl0's
// semantics (docs/CERTIFIED.md, "Translation validation"). It runs tl0c's
// passes in process (as tl0c_main does, crypto/ctx86.tl's way) on the
// program on stdin, then for each function whose name starts with the
// prefix given (all functions without one):
//
//   1. enumerates the paths of the function's tl0 source (tvx/src.tl) and
//      of the x86-64 code tl0c emitted for it (tvx/mach.tl), each path a
//      path condition and an outcome over terms (tvx/term.tl);
//   2. for every pair of a source path and a machine path whose conditions
//      can hold together under the function's @pre and @span, asks that
//      the outcomes agree: both trap, or both return the same value after
//      the same stores (address, value and size, in order) with the
//      calling convention kept. A pair the rewrites do not settle is a
//      satisfiability query on the bit-blasted terms (tvx/blast.tl,
//      tvx/sat.tl), whose "no" is checked by reverse unit propagation;
//   3. prints one line per function: validated, a counterexample (the
//      parameters and both outcomes), unknown (a solver budget), or out of
//      scope (what tvx does not model, and where).
//
//   tvx [PREFIX] < program     (the program as tlc build0 reads it)
//
// Exits 1 when any function has a counterexample.

const TVX_QBUDGET = 200000;
// pairs whose conditions do not clash outright, per function
const TVX_PAIRMAX = 20000;
var tvx_npair: u64;

var tvx_pre: [u8; 64];
// tvx PREFIX super: the search of tvx/super.tl on each validated function
var tvx_super: u64;
var tvx_exact: u64;
// tvx PREFIX mutate: planted bugs in each validated function's code
var tvx_mutate: u64;
// the last check's result: 0 validated, 1 counterexample, 2 unknown, 3 out of scope
var tvx_last: u64;
var tvx_nkill: u64;
var tvx_nsurv: u64;
var tvx_npre: u64;
var tvx_mark: [u8; TVT_CAP];
var tvx_nval: u64;
var tvx_ncex: u64;
var tvx_noos: u64;
var tvx_nunk: u64;
var tvx_nq: u64;

@total fn tvx_compile() -> u64 {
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
@total fn tvx_pos(l: u64) -> u64 {
    if l >= ASM_MAX_LABELS {
        return 0;
    }
    let v = asm_label_pos[l];
    if v == 0 || v > ASM_CAP {
        return 0;
    }
    return v - 1;
}

@total fn tvx_put_sym(s: u64) -> u64 {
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
        put(sym_pool[j]);
        i = i + 1;
    }
    return 0;
}

// Does symbol s start with the prefix?
@total fn tvx_match(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    let m = tvx_npre;
    if m > n || a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    if tvx_exact != 0 && m != n {
        return 0;
    }
    let i = 0;
    while i < m && i < 64 fuel 64 {
        let j = a + i;
        if j >= POOL_CAP || sym_pool[j] != tvx_pre[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}


var tvx_m_ok: [u8; 16] = "validated (";
var tvx_m_cex: [u8; 32] = "COUNTEREXAMPLE";
var tvx_m_oos: [u8; 32] = "out of scope (";
var tvx_m_unk: [u8; 32] = "unknown (";

@total fn tvx_puts16(i: u64) -> u64 {
    let k = 0;
    while k < 15 && tvx_m_ok[k] != 0 fuel 16 {
        put(tvx_m_ok[k]);
        k = k + 1;
    }
    return 0;
}
@total fn tvx_puts32(which: u64) -> u64 {
    let k = 0;
    while k < 31 fuel 32 {
        let c = tvx_m_cex[k];
        if which == 1 {
            c = tvx_m_oos[k];
        } else if which == 2 {
            c = tvx_m_unk[k];
        }
        if c == 0 {
            return 0;
        }
        put(c);
        k = k + 1;
    }
    return 0;
}

@total fn tvx_word(a: u64, b: u64, c: u64, d: u64) -> u64 {
    put(a);
    if b != 0 {
        put(b);
    }
    if c != 0 {
        put(c);
    }
    if d != 0 {
        put(d);
    }
    return 0;
}

// Path i of side s's outcome kind, its pc range.
@total fn tvx_pi(s: u64, p: u64) -> u64 {
    if s > 1 || p >= TVP_PATHS {
        return 16384;
    }
    return s * TVP_PATHS + p;
}

// The pc entries of path i as one boolean term (with A).
@total fn tvx_pcterm(i: u64, acc: u64) -> u64 {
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

// Mark path i's pc terms (v 1: mark, 0: clear).
@total fn tvx_markpc(i: u64, v: u64) -> u64 {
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
        let t = tvp_poolt[j];
        if t < TVT_CAP {
            if v {
                tvx_mark[t] = 1 + tvp_poolv[j];
            } else {
                tvx_mark[t] = 0;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Whether path i decides some term the marked path decided the other way.
@total fn tvx_clash(i: u64) -> u64 {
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
        let t = tvp_poolt[j];
        if t < TVT_CAP && tvx_mark[t] != 0 && tvx_mark[t] != 1 + tvp_poolv[j] {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// The outcomes of source path i and machine path j differ, as a boolean
// term (both returning).
@total fn tvx_mismatch(i: u64, j: u64) -> u64 {
    if i >= 16384 || j >= 16384 {
        return tvt_k(1);
    }
    let m = tvt_bor(tvt_ne(tvp_pret[i], tvp_pret[j]), tvt_bnot(tvp_pconv[j]));
    m = tvt_bor(m, tvt_ne(tvp_pcy[i], tvp_pcy[j]));
    let n = tvp_psn[i];
    if n != tvp_psn[j] {
        return tvt_k(1);
    }
    let k = 0;
    while k < n && k < TVP_STRUN fuel TVP_STRUN {
        let x = tvp_pst[i] + k;
        let y = tvp_pst[j] + k;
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

var tvx_cex_i: u64;
var tvx_cex_j: u64;

// For each source path, one query: under the contract and its condition,
// is there a machine path (one whose condition does not clash outright)
// whose condition holds and whose outcome differs? The disjunction over
// the machine paths goes to the solver at once. 0 validated, 1
// counterexample (tvx_cex_i/j), 2 unknown.
var tvx_qm: [u64; TVP_PATHS];
@total fn tvx_pairs(asm: u64) -> u64 {
    let ns = tvp_np[0];
    let nm = tvp_np[1];
    let unk = 0;
    let s = 0;
    while s < ns && s < TVP_PATHS fuel TVP_PATHS {
        let i = tvx_pi(0, s);
        if i >= 16384 {
            return 2;
        }
        tvx_markpc(i, 1);
        let ki = tvp_pk[i];
        let d = tvt_k(0);
        let m = 0;
        while m < nm && m < TVP_PATHS fuel TVP_PATHS {
            let j = tvx_pi(1, m);
            tvx_qm[m] = 0;
            if j >= 16384 {
                tvx_markpc(i, 0);
                return 2;
            }
            let kj = tvp_pk[j];
            if !(ki == TVP_TRAP && kj == TVP_TRAP) && !tvx_clash(j) {
                tvx_npair = wadd(tvx_npair, 1);
                if tvx_npair > TVX_PAIRMAX || tvt_full {
                    tvx_markpc(i, 0);
                    return 2;
                }
                let q = tvx_pcterm(j, tvt_k(1));
                if ki == TVP_RET && kj == TVP_RET {
                    q = tvt_band(q, tvx_mismatch(i, j));
                } else if ki == TVP_EXIT && kj == TVP_EXIT {
                    q = tvt_band(q, tvt_ne(tvp_pret[i], tvp_pret[j]));
                }
                if !(tvt_isk(q) && tvt_v(q) == 0) {
                    tvx_qm[m] = q;
                    d = tvt_bor(d, q);
                }
            }
            m = m + 1;
        }
        tvx_markpc(i, 0);
        let q = tvt_band(tvx_pcterm(i, asm), d);
        if q == 0 {
            return 2;
        }
        if !(tvt_isk(q) && tvt_v(q) == 0) {
            tvx_nq = wadd(tvx_nq, 1);
            let r = tvb_sat(q, TVX_QBUDGET);
            if r == 1 {
                tvx_cex_i = i;
                tvx_cex_j = tvx_which(nm);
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
@total fn tvx_which(nm: u64) -> u64 {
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
        let q = tvx_qm[m];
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
var tvx_tkn: [u8; 96] = "? add sub mul div shift bounds u8 fuel depth carryIn arena write pre ";
@total fn tvx_kind(k: u64) -> u64 {
    return tvx_kind2(k, 0);
}
@total fn tvx_kind2(k: u64, tk: u64) -> u64 {
    if k == TVP_RET {
        tvx_word('o', 'k', 0, 0);
    } else if k == TVP_TRAP {
        tvx_word('t', 'r', 'a', 'p');
        if tk != 0 && tk < 14 {
            put('(');
            let i = 0;
            let w = 0;
            while i < 95 && w < tk fuel 96 {
                if tvx_tkn[i] == ' ' {
                    w = w + 1;
                }
                i = i + 1;
            }
            while i < 95 && tvx_tkn[i] != ' ' fuel 96 {
                put(tvx_tkn[i]);
                i = i + 1;
            }
            put(')');
        }
    } else if k == TVP_FAULT {
        tvx_word('#', 'D', 'E', 0);
    } else if k == TVP_EXIT {
        tvx_word('e', 'x', 'i', 't');
    } else {
        tvx_word('?', 0, 0, 0);
    }
    return 0;
}

// Print the counterexample: the parameters' values in the model, and the
// two outcomes evaluated there.
@total fn tvx_print_cex(np: u64) -> u64 {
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
        put(' ');
        put('v');
        put_num(k);
        put('=');
        tvt_put_hex(tvt_get(tvt_var(k)));
        k = k + 1;
    }
    let i = tvx_cex_i;
    let j = tvx_cex_j;
    if i >= 16384 || j >= 16384 {
        return 0;
    }
    put(':');
    put(' ');
    tvx_word('t', 'l', '0', ' ');
    tvx_kind2(tvp_pk[i], tvp_ptk[i]);
    if tvp_pk[i] == TVP_RET || tvp_pk[i] == TVP_EXIT {
        put(' ');
        tvt_put_hex(tvt_get(tvp_pret[i]));
    }
    put(',');
    put(' ');
    tvx_word('x', '8', '6', ' ');
    tvx_kind(tvp_pk[j]);
    if tvp_pk[j] == TVP_EXIT {
        put(' ');
        tvt_put_hex(tvt_get(tvp_pret[j]));
    }
    if tvp_pk[j] == TVP_RET {
        put(' ');
        tvt_put_hex(tvt_get(tvp_pret[j]));
        if tvt_get(tvp_pconv[j]) == 0 {
            tvx_word(' ', 'c', 'o', 'n');
            tvx_word('v', 0, 0, 0);
        }
    }
    put(' ');
    put('(');
    put_num(tvp_psn[i]);
    put('/');
    put_num(tvp_psn[j]);
    tvx_word(' ', 's', 't', ')');
    return 0;
}

// Run both sides once more on the counterexample's inputs, with concrete
// memory holding the bytes the model gave the loads of the initial
// memory: 1 when the outcomes differ there too (the counterexample is
// real, not an artefact of memory as an uninterpreted function), 0 when
// they agree, 2 when a run did not finish.
@total fn tvx_cm_init() -> u64 {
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

@total fn tvx_confirm(fi: u64, start: u64, np: u64) -> u64 {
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
    tvx_cm_init();
    tvt_cmode = 1;
    tvp_conc = 1;
    tvp_prune = 0;
    tvp_reset();
    tvp_side_begin();
    tvq_run(fi);
    // the machine starts from the same memory
    tvt_cmode = 0;
    tvx_cm_init();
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

// Run side s (0 source of fn fi, 1 machine code at start) to all paths;
// 0 when complete, else the first out-of-scope path's why.
var tvx_why_at: u64;
@total fn tvx_side(s: u64, fi: u64, start: u64, np: u64) -> u64 {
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
        if i < 16384 && tvp_pk[i] == TVP_OOS {
            tvx_why_at = tvp_why_at;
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
        if !tvp_next() {
            return 0;
        }
        n = n + 1;
        if n >= TVP_SIDE_MAX {
            return 4;
        }
    }
    return 4;
}

// The entry facts the checker took for function i's parameters from its
// callers (tl0c/infer.tl in_param: a function with no attribute, off every
// cycle and called, starts with each parameter in the join of what its
// calls pass), as a boolean term; tvx_inf 1 when any is not all of u64.
var tvx_inf: u64;
@total fn tvx_entry(i: u64, np: u64) -> u64 {
    let a = tvt_k(1);
    tvx_inf = 0;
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
                tvx_inf = 1;
                let v = tvt_var(k);
                a = tvt_band(a, tvt_band(tvt_ule(tvt_k(lo), v), tvt_ule(v, tvt_k(hi))));
            }
        }
        k = k + 1;
    }
    return a;
}

// Set when the function just checked was validated (tvx_super runs then).
var tvx_after: u64;

// The end of function i's code: the next function's start, or asm_len.
@total fn tvx_end(start: u64) -> u64 {
    let e = asm_len;
    let j = 0;
    while j < n_fl && j < MAX_FN fuel MAX_FN {
        let s = fl_sym[j];
        if s < SYM_CAP {
            let p = tvx_pos(fn_label[s]);
            if p > start && p < e {
                e = p;
            }
        }
        j = j + 1;
    }
    return e;
}

// Planted bugs (the negative control): in function i's code [st, end),
// each conditional jump but the first (the depth guard) with its
// condition negated, and each add r/m, r or add r, r/m made a sub; up to 4
// of each. Every one must come out a counterexample (killed) or the
// validator could not tell that code from the program; one that comes out
// validated is printed SURVIVED (an equivalent mutant passes too: a jump
// to the next instruction, an add of 0).
@total fn tvx_mutants(i: u64, trap: u64, st: u64, end: u64) -> u64 {
    let n = tvo_decode(st, end);
    let k = 0;
    let nj = 0;
    let na = 0;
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
        }
        if at < ASM_CAP {
            let old = asm_code[at];
            asm_code[at] = old ^ x;
            put('m');
            put('u');
            put('t');
            put(' ');
            put('+');
            put_num(wsub(p, st));
            put(' ');
            tvx_check(i, trap);
            asm_code[at] = old;
            if tvx_last == 1 {
                tvx_nkill = wadd(tvx_nkill, 1);
            } else if tvx_last == 0 {
                tvx_nsurv = wadd(tvx_nsurv, 1);
                tvx_word('S', 'U', 'R', 'V');
                tvx_word('I', 'V', 'E', 'D');
                put('
');
            }
        }
        k = k + 1;
    }
    return 0;
}

// What an out-of-scope code means, as a word before it: 1 to 5 tvx's
// budgets, 100 + n the source side (tvx/src.tl tvq_out), 200 + n the
// machine side (tvx/mach.tl tvm_oos).
var tvx_whys: [u8; 96] = "? table decisions stores terms paths budget intrinsic call ";
@total fn tvx_why_word(c: u64) -> u64 {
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
        if tvx_whys[i] == ' ' {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 95 && tvx_whys[i] != ' ' fuel 96 {
        put(tvx_whys[i]);
        i = i + 1;
    }
    put(' ');
    return 0;
}

// Check function i (fl index).
@total fn tvx_check(i: u64, trap: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    let sym = fl_sym[i];
    if sym >= SYM_CAP {
        return 0;
    }
    let start = tvx_pos(fn_label[sym]);
    let np = fn_np[sym];
    tvb_reset();
    tvt_reset();
    tvs_reset();
    tvp_reset();
    tvm_trap = trap;
    tvx_nq = 0;
    tvx_npair = 0;
    tvb_nq = 0;
    tvb_over = 0;
    tvb_conflicts = 0;
    tvb_nr[0] = 0;
    tvb_nr[1] = 0;
    tvb_nr[2] = 0;
    tvb_nr[3] = 0;
    tvb_nbf = 0;
    put('t');
    put('v');
    put('x');
    put(' ');
    tvx_put_sym(sym);
    put(':');
    put(' ');
    let asm = tvt_band(tvq_assume(i), tvx_entry(i, np));
    tvp_asm = asm;
    tvp_prune = 1;
    tvp_nprune = 0;
    let w0 = tvx_side(0, i, 0, np);
    let w1 = 0;
    if w0 == 0 {
        w1 = tvx_side(1, i, start, np);
    }
    if w0 != 0 || w1 != 0 {
        tvx_noos = wadd(tvx_noos, 1);
        tvx_puts32(1);
        if w0 != 0 {
            tvx_word('t', 'l', '0', ' ');
            tvx_why_word(w0);
            put_num(w0);
            tvx_word(' ', 'l', 'i', 'n');
            tvx_word('e', ' ', 0, 0);
            let wa = tvx_why_at;
            if wa < MAX_TOK {
                put_num(tok_line[wa]);
            }
        } else {
            tvx_word('x', '8', '6', ' ');
            tvx_why_word(w1);
            put_num(w1);
            tvx_word(' ', 'a', 't', ' ');
            put('+');
            put_num(wsub(tvx_why_at, start));
        }
        put(')');
        put('\n');
        tvx_last = 3;
        return 0;
    }
    let fx = tvp_facts;
    if fx != 0 {
        asm = tvt_band(asm, fx);
    }
    let r = tvx_pairs(asm);
    tvx_last = r;
    if tvb_over && r == 0 {
        r = 2;
    }
    if r == 0 && tvx_super != 0 {
        tvx_after = 1;
    }
    if r == 0 {
        tvx_nval = wadd(tvx_nval, 1);
        tvx_puts16(0);
        if tvx_inf {
            tvx_word('e', 'n', 't', 'r');
            tvx_word('y', ' ', 'f', 'a');
            tvx_word('c', 't', 's', ',');
            put(' ');
        }
    } else if r == 1 {
        tvx_ncex = wadd(tvx_ncex, 1);
        tvx_puts32(0);
        tvx_print_cex(np);
        let np0 = tvp_np[0];
        let np1 = tvp_np[1];
        let cf = tvx_confirm(i, start, np);
        if cf == 1 {
            tvx_word(' ', '[', 'c', 'o');
            tvx_word('n', 'f', 'i', 'r');
            tvx_word('m', 'e', 'd', ']');
        } else if cf == 0 {
            tvx_word(' ', '[', 'n', 'o');
            tvx_word('t', ' ', 'c', 'o');
            tvx_word('n', 'f', 'i', 'r');
            tvx_word('m', 'e', 'd', ']');
        } else {
            tvx_word(' ', '[', 'u', 'n');
            tvx_word('c', 'h', 'e', 'c');
            tvx_word('k', 'e', 'd', ']');
        }
        tvp_np[0] = np0;
        tvp_np[1] = np1;
        put(' ');
        put('(');
    } else {
        tvx_nunk = wadd(tvx_nunk, 1);
        tvx_puts32(2);
    }
    put_num(tvp_np[0]);
    tvx_word(' ', 't', 'l', '0');
    put(' ');
    put_num(tvp_np[1]);
    tvx_word(' ', 'x', '8', '6');
    tvx_word(' ', 'p', 'a', 't');
    tvx_word('h', 's', ',', ' ');
    put_num(tvx_nq);
    tvx_word(' ', 'q', 'u', 'e');
    tvx_word('r', 'i', 'e', 's');
    tvx_word(',', ' ', 0, 0);
    put_num(tvb_conflicts);
    tvx_word(' ', 'c', 'o', 'n');
    tvx_word('f', 'l', 'i', 'c');
    tvx_word('t', 's', ' ', 'r');
    put_num(tvb_nr[0]);
    put('/');
    put_num(tvb_nr[1]);
    put('/');
    put_num(tvb_nr[2]);
    put('/');
    put_num(tvb_nr[3]);
    put('/');
    put_num(tvb_nbf);
    put(' ');
    put('p');
    put_num(tvp_nprune);
    tvx_word(')', '\n', 0, 0);
    flush();
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        tvx_word('u', 's', 'a', 'g');
        tvx_word('e', ':', ' ', 't');
        tvx_word('v', 'x', ' ', 'P');
        tvx_word('R', 'E', 'F', 'I');
        tvx_word('X', '[', '=', ']');
        tvx_word(' ', '[', 's', 'u');
        tvx_word('p', 'e', 'r', '|');
        tvx_word('m', 'u', 't', 'a');
        tvx_word('t', 'e', ']', '\n');
        flush();
        return 2;
    }
    let a = sys_argv(1);
    let n = 0;
    while n < 63 && load8(a + n) != 0 fuel 64 {
        tvx_pre[n] = load8(a + n);
        n = n + 1;
    }
    // NAME= checks that function alone
    if n > 0 && tvx_pre[n - 1] == '=' {
        tvx_exact = 1;
        n = n - 1;
    }
    tvx_npre = n;
    if argc() > 2 {
        let m = sys_argv(2);
        if load8(m) == 's' {
            tvx_super = 1;
        }
        if load8(m) == 'm' {
            tvx_mutate = 1;
        }
    }
    read_all();
    tvx_compile();
    tvq_index_fns();
    tvp_globals();
    let trap = tvx_pos(t0_g_trap);
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        if tvx_match(fl_sym[i]) {
            tvx_after = 0;
            tvx_check(i, trap);
            let s = fl_sym[i];
            if tvx_after != 0 && s < SYM_CAP {
                let st = tvx_pos(fn_label[s]);
                tvo_fn(s, st, tvx_end(st));
            }
            if tvx_mutate != 0 && tvx_last == 0 && s < SYM_CAP {
                let st = tvx_pos(fn_label[s]);
                tvx_mutants(i, trap, st, tvx_end(st));
            }
        }
        i = i + 1;
    }
    tvx_word('t', 'v', 'x', ' ');
    put_num(tvx_nval);
    tvx_word(' ', 'v', 'a', 'l');
    tvx_word('i', 'd', 'a', 't');
    tvx_word('e', 'd', ',', ' ');
    put_num(tvx_ncex);
    tvx_word(' ', 'c', 'o', 'u');
    tvx_word('n', 't', 'e', 'r');
    tvx_word('e', 'x', 'a', 'm');
    tvx_word('p', 'l', 'e', 's');
    tvx_word(',', ' ', 0, 0);
    put_num(tvx_nunk);
    tvx_word(' ', 'u', 'n', 'k');
    tvx_word('n', 'o', 'w', 'n');
    tvx_word(',', ' ', 0, 0);
    put_num(tvx_noos);
    tvx_word(' ', 'o', 'u', 't');
    tvx_word(' ', 'o', 'f', ' ');
    tvx_word('s', 'c', 'o', 'p');
    tvx_word('e', '\n', 0, 0);
    if tvx_mutate != 0 {
        tvx_word('t', 'v', 'x', ' ');
        tvx_word('m', 'u', 't', 'a');
        tvx_word('n', 't', 's', ' ');
        put_num(tvx_nkill);
        tvx_word(' ', 'k', 'i', 'l');
        tvx_word('l', 'e', 'd', ',');
        put(' ');
        put_num(tvx_nsurv);
        tvx_word(' ', 'n', 'o', 't');
        put('\n');
    }
    if tvx_super != 0 {
        tvx_word('t', 'v', 'o', ' ');
        put_num(tvo_nfound);
        tvx_word(' ', 'f', 'i', 'n');
        tvx_word('d', 'i', 'n', 'g');
        tvx_word('s', ',', ' ', 0);
        put_num(tvo_saved_ins);
        tvx_word(' ', 'i', 'n', 's');
        tvx_word('n', 's', ',', ' ');
        put_num(tvo_saved_bytes);
        tvx_word(' ', 'b', 'y', 't');
        tvx_word('e', 's', ',', ' ');
        put_num(tvo_saved_cost);
        tvx_word(' ', 'c', 'o', 's');
        tvx_word('t', ';', ' ', 0);
        put_num(tvo_nenc);
        tvx_word(' ', 's', 'h', 'o');
        tvx_word('r', 't', 'e', 'r');
        tvx_word(' ', 'e', 'n', 'c');
        tvx_word('o', 'd', 'i', 'n');
        tvx_word('g', 's', ',', ' ');
        put_num(tvo_encb);
        tvx_word(' ', 'b', 'y', 't');
        tvx_word('e', 's', '\n', 0);
    }
    flush();
    if tvx_ncex != 0 {
        return 1;
    }
    return 0;
}
