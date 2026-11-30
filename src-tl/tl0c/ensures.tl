// tl0c two-state function specs (docs/PROPERTIES.md, "tl0 properties"):
// what a function guarantees when it returns, and which globals and spans
// it may write, stated on the function and checked on every build.
//
//     @ensures(C)     at every return (and at a fall off the end), C holds.
//                     C is conjuncts "a op b" joined by &&, op one of
//                     < <= > >= == !=, each side one term: result (the
//                     value returned), a parameter (its value on entry), a
//                     scalar global (its value at the return), a number or
//                     const, or old(x), old(x) + K or old(x) - K with x a
//                     parameter or scalar global (its value on entry) and K
//                     a number or const. Proven at each return from the
//                     walk's facts (safety.tl's intervals and relations; a
//                     term whose value is unchanged since entry keeps its
//                     relations, so g == old(g) holds when nothing stored
//                     g; while every store to g is "g = g + e;" g >= old(g)
//                     holds, "g = g - e;" g <= old(g), and with e a number
//                     or const the exact change is kept, so g == old(g) + 1
//                     holds after one "g = g + 1;"), else 130. Checked in
//                     every function, @legacy and
//                     @trusted ones included, so a caller may rely on it:
//                     after a call, the result and the named globals are
//                     narrowed to what the clause says (sf_call_d), a
//                     relation between a global and an argument local is
//                     kept, and a global the clause keeps (g == old(g))
//                     keeps its facts across the call (sf_gh_call).
//     @ensures(C when P)  C holds at the returns where P can hold (tl-ledger's
//                     "ensures C when P", docs/PROPERTIES.md). P is conjuncts
//                     like C's whose terms are result, a parameter, old(x)
//                     +/- K, a number or a const (no bare global: it reads
//                     the state on entry or the result, never the one at
//                     the return). A return whose facts disprove a conjunct
//                     of P owes nothing; at the others result is first
//                     narrowed by P's conjuncts on it, then C is proven. A
//                     function may carry several @ensures, each its own
//                     clause, so "C1 when result == 0" and "C2 when result
//                     != 0" both fit. A caller assumes C after the call when
//                     its facts prove P (the arguments, the result's range
//                     after the other clauses), or later: for "let r =
//                     f(..);" or "r = f(..);" C is assumed on a branch that
//                     narrows r until P holds (inside "if r == 0 { .. }"),
//                     while r and every global C names keep the versions
//                     they had after the call (es_let, es_narrowed). The same
//                     holds for the call itself in an if's condition: an
//                     atom "f(..) op K" or "K op f(..)" (K a number or
//                     const) narrows that call's result in the branch where
//                     the condition (all of its && atoms) or its negation
//                     (a lone atom) holds (es_cond); a condition with || gives
//                     nothing. "when" is a word of the clause, not a term.
//     u64at(p, K)     a term of C (not of P): the little-endian word at
//                     p + K, p a parameter the function's @span names and K
//                     a number or const, as load64(p + K) reads it when the
//                     function returns. Proven at a return from the word
//                     facts below (store64(p + K, v) puts v's interval
//                     there); after a call whose argument for p is a local
//                     b or b + K0, the clause narrows the caller's word fact
//                     at b + K0 + K (es_mword), the form a code generator
//                     can take as "the word at b + K0 + K is in [lo, hi]".
//                     old(u64at(p, K)) is that word on entry: "u64at(p, K)
//                     == old(u64at(p, K))" (or <=, >=) holds at a return
//                     while the entry's word fact at p + K (es_mtag) is
//                     still live, so no store, call or branch may have
//                     written it; a caller then keeps its word fact at
//                     b + K0 + K across the call, even one that writes
//                     other memory.
//     @modifies(g, ...)  the function, and everything it calls, store no
//                     global outside the list: a scalar global assigned,
//                     an array or struct global stored through an index or
//                     field, or any non-scalar global whose address is taken
//                     (a bare mention, as in bufaddr(g) or an argument g,
//                     lets raw stores reach it). A store outside the list,
//                     or a call2 (an unknown callee), is 131 at the store,
//                     naming the global and the function it is in.
//     @modifies(.., p)  p a parameter the function's @span names: its bytes
//                     (the caller's region, tl0c/region.tl) may be written.
//                     A list that names at least one @span parameter frames
//                     the spans too: every @span parameter it leaves out is
//                     only read, so each mention of it in the body must be
//                     one side of a comparison, inside the address of a
//                     load64 or load8, or inside an argument of a callee
//                     that only reads it (one whose @modifies names a span
//                     but not this one, checked there the same way, or one
//                     that with all it calls writes no memory, es_mw), else
//                     131 at the mention: a store through it, a copy into a
//                     local, a return, or a pass to anything else. A list
//                     that names no @span parameter (@modifies() included)
//                     frames globals only and says nothing of the spans.
//
// Word facts. In a program that uses @modifies or u64at, the walk keeps a
// few facts about memory words (es_m*): "the word at b + K", b a local or
// parameter (at its current version) and K a number or const, is in
// [lo, hi] after "store64(b + K, v);" and until something may write it:
// another raw store (one to b + K' at least 8 bytes away keeps it), a
// builtin that is not pure, a store to an element or field of a global
// whose address some mention takes (or of anything else), a store to such
// a global, a branch or loop that does any of these (joined back), or a
// call. A call keeps every fact when its callee has @modifies and neither
// it nor anything it calls writes memory (es_mw: no raw store, no impure
// builtin, no call2, no store such a global's bytes could alias), which is
// what a callee that lists none of its spans and writes only scalar
// globals is, so a caller keeps what it knew about the bytes it passed
// through an unlisted span. load64(b + K) of a kept word gets its
// interval. (A callee that writes through a listed span clobbers every
// fact: nothing yet proves the span it writes apart from the others.)
//
// A term that is none of the above, old() of anything else, result in a
// function without a return type, a global or u64at in a when-condition, a
// u64at of anything but a @span parameter and a constant offset, or a
// @modifies name that is neither a global nor a @span parameter is 134 at
// the attribute. tlc check0 prints, for a program that uses them, "ensures
// fns N returns M calls K", "ensures when N vacuous M assumed K"
// (when-clauses, returns where one held vacuously, and the times a caller
// assumed one), "ensures words N assumed K" (u64at terms, and the word
// facts callers took from them), "modifies fns N reached M" and "modifies
// spans N read-only M calls kept K" (listed and unlisted @span parameters,
// and calls across which a caller kept live word facts).
//
// Bug class it stops: glue state that must be clear when a step ends (an
// owed side step, a mode flag) left set on some path, a helper that grows
// a hidden write to state or bytes its callers believe it leaves alone,
// and a result code whose meaning (what the call did) the caller misreads.

const ES_STK = 65536;      // the @modifies call-graph walk's stack (SF_FN)
const ES_CG = 32;
const ES_RO_HOPS = 64;      // nested wsub / wadd calls es_ro_at looks through          // old(g) terms of one callee, saved before a call
const ES_NC = 16;          // @ensures clauses of one function
const ES_PA = 16;          // a call's arguments a clause may read
const ES_PN = 8;           // open when-clauses (es_let), reused round robin
const ES_PV = 8;           // old(g) terms and globals of one open clause
const ES_PNA = 128;        // ES_PN * ES_PA
const ES_PNV = 64;         // ES_PN * ES_PV

var es_ens: [u64; SYM_CAP];     // @ensures: its "(" token + 1 per function
var es_mod: [u64; SYM_CAP];     // @modifies: its "(" token + 1
var es_pe: u64;                 // pending, while pass 1 reads them
var es_pm: u64;
// The walked function's clause ("(" + 1, 0 none) and each named term's
// interval and version on entry.
var es_cur: u64;
var es_slo: [u64; SYM_CAP];
var es_shi: [u64; SYM_CAP];
var es_sver: [u64; SYM_CAP];
// A global's latest version known at least (es_gev) or at most (es_lev)
// its value on entry, + 1: "g = g + e;" keeps g >= old(g), "g = g - e;"
// keeps g <= old(g) (a + or - that would wrap traps).
var es_gev: [u64; SYM_CAP];
var es_lev: [u64; SYM_CAP];
// A call's old(g) globals as they were before it (es_call_pre).
var es_cg: [u64; ES_CG];
// A call's old(u64at) words as the caller knew them before it (es_ow_put):
// base, offset, interval.
var es_owb: [u64; ES_CG];
var es_owk: [u64; ES_CG];
var es_owlo: [u64; ES_CG];
var es_owhi: [u64; ES_CG];
var es_now: u64;
var es_obase: u64;
var es_ona: u64;
var es_clo: [u64; ES_CG];
var es_chi: [u64; ES_CG];
@range(ES_CG) var es_ncg: u64;
// One parsed term: kind (ES_K_*), symbol, parameter index, value.
const ES_K_NUM = 1;
const ES_K_RES = 2;
const ES_K_PAR = 3;
const ES_K_GLB = 4;
const ES_K_OLDP = 5;
const ES_K_OLDG = 6;
const ES_K_WORD = 7;
const ES_K_OWORD = 8;
var es_tk: u64;
var es_tx: u64;
var es_tpk: u64;
var es_tv: u64;
var es_tneg: u64;
// es_term met a malformed u64at( (134's word 11).
var es_wbad: u64;
// A parsed conjunct: both sides and the operator.
var es_ak: u64;
var es_ax: u64;
var es_apk: u64;
var es_av: u64;
var es_aneg: u64;
var es_op: u64;
var es_bk: u64;
var es_bx: u64;
var es_bpk: u64;
var es_bv: u64;
var es_bneg: u64;
// A global's exact change since entry, while every store to it has been
// "g = g + K;" or "g = g - K;" (K a number or const): its version + 1 (0
// none), and the change's size and sign.
var es_dv: [u64; SYM_CAP];
var es_dm: [u64; SYM_CAP];
var es_dn: [u64; SYM_CAP];
// A side whose value es_side or es_cside cannot bound (old(x) - K below
// zero, old(x) + K past 2^64 - 1): its conjunct is not proven or assumed.
var es_bad: u64;
// A side's interval and symbol (SF_NONE: no relations).
var es_lo: u64;
var es_hi: u64;
var es_sy: u64;
// The @modifies walk's marks (an epoch per function) and stack.
var es_vis: [u64; ES_STK];
var es_stk: [u64; ES_STK];
var es_ep: u64;
// The call whose clauses es_call_post assumes: its arguments' intervals
// and locals (es_cside0 reads them while es_src is 0).
var es_lalo: [u64; ES_PA];
var es_lahi: [u64; ES_PA];
var es_las: [u64; ES_PA];
// Each argument's address shape (es_mshape): base local (SF_NONE: none)
// and offset, for u64at targets.
var es_lab: [u64; ES_PA];
var es_lak: [u64; ES_PA];
var es_lna: u64;
var es_src: u64;
// The last call left when-clauses open: its callee + 1 (0 none) and
// sf_ncall then (es_let).
var es_lj: u64;
var es_lseq: u64;
// Open when-clauses (es_let): the local that holds the result and its
// version, the callee + 1 (0: free), the clause's "(", the arguments, the
// old(g) globals as they were before the call, and the globals C names
// with their versions after it.
var es_pr: [u64; ES_PN];
var es_prv: [u64; ES_PN];
var es_pj: [u64; ES_PN];
var es_po: [u64; ES_PN];
var es_pna: [u64; ES_PN];
var es_palo: [u64; ES_PNA];
var es_pahi: [u64; ES_PNA];
var es_pnc: [u64; ES_PN];
var es_pcg: [u64; ES_PNV];
var es_pclo: [u64; ES_PNV];
var es_pchi: [u64; ES_PNV];
var es_png: [u64; ES_PN];
var es_pgs: [u64; ES_PNV];
var es_pgv: [u64; ES_PNV];
// Open clauses of a call in a condition (es_cond): the call's name token
// (SF_NONE for es_let's), the result's interval then, and when it opened.
var es_pt: [u64; ES_PN];
var es_prlo: [u64; ES_PN];
var es_prhi: [u64; ES_PN];
var es_pseq: [u64; ES_PN];
var es_pnext: u64;
var es_npend: u64;
// The result's interval while a return's when-condition narrows it.
var es_glo: u64;
var es_ghi: u64;
// Word facts (es_m*): ES_MC slots, slot k three pseudo symbols at the top
// of the symbol table (es_msym) so that the walk's log undoes them with
// everything else: its value (sf_loc 0: none), its base local and offset
// (vlo, vhi) and the base's version (vlo).
const ES_MC = 8;
var es_mon: u64;
var es_mrr: u64;
// A parsed address (es_mshape): base local and offset.
var es_mb: u64;
var es_mk: u64;
// Per function: it or something it calls may write memory (es_mw_all).
var es_mw: [u8; SF_FN];
// The first "=" at or after each token below es_neqn (es_mhavoc's scans).
var es_neq: [u64; MAX_TOK];
var es_neqn: u64;
// Per global: bufaddr(g) takes its address somewhere.
var es_gad: [u8; SYM_CAP];
// Counts for tlc check0.
var es_nspl: u64;
var es_nspu: u64;
var es_nkept: u64;
var es_nwhen: u64;
var es_nword: u64;
var es_nwas2: u64;
var es_nvac: u64;
var es_nwas: u64;
var es_nfn: u64;
var es_nret: u64;
var es_ncall: u64;
var es_nmod: u64;
var es_nreach: u64;

var es_words: [u8; 24] = "result\0old\0when\0u64at\0";

// ---- pass 1 ----

// sf_attrs read @ensures (m 0) or @modifies (m 1); tp is at its "(".
@total fn es_attr(m: u64) -> u64 {
    if tk_is_p(P_LP) == 0 {
        t0_fail(60);
    }
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if m == 0 {
        if es_pe == 0 {
            es_pe = t + 1;
        }
    } else {
        es_pm = t + 1;
    }
    let e = sf_match(t);
    if e >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = e + 1;
    return 0;
}

// decl_fn: function name's clauses.
@total fn es_attr_fn(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    es_ens[name] = es_pe;
    es_mod[name] = es_pm;
    if es_pe != 0 {
        es_nfn = sf_add64(es_nfn, 1);
    }
    if es_pm != 0 {
        es_nmod = sf_add64(es_nmod, 1);
    }
    es_pe = 0;
    es_pm = 0;
    return 0;
}

// ---- terms ----

// Whether symbol s spells es_words' word w (0 result, 1 old, 2 when, 3
// u64at).
@total fn es_is(s: u64, w: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let i = 0;
    let k = 0;
    while k < w && i < 24 fuel 24 {
        if es_words[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    let n = sym_len[s];
    let st = sym_start[s];
    let j = 0;
    while j < n && j < 8 fuel 8 {
        let q = i + j;
        let p = st + j;
        if q >= 24 || p >= POOL_CAP {
            return 0;
        }
        if es_words[q] == 0 || sym_pool[p] != es_words[q] {
            return 0;
        }
        j = j + 1;
    }
    let q = i + n;
    return n < 8 && q < 24 && es_words[q] == 0;
}

// u64at(p, K) at t (p a @span parameter of function j, K a number or
// const): es_tx, es_tpk, es_tv, 1; else 0 with es_wbad set.
@total fn es_wterm(t: u64, j: u64) -> u64 {
    if t >= MAX_TOK - 8 {
        fail_at(1, 0);
    }
    es_wbad = 1;
    if tok_kind[t + 2] != TK_IDENT || !sf_isp(t + 3, P_COMMA) || !sf_isp(t + 5, P_RP) {
        return 0;
    }
    let p = sf_ts(t + 2);
    let k = sf_pidx(j, p);
    if k == SF_NONE || es_spanp(sf_fs(j), p) == 0 {
        return 0;
    }
    if tok_kind[t + 4] == TK_NUM {
        es_tv = tok_val[t + 4];
    } else if tok_kind[t + 4] == TK_IDENT && cn_def[sf_ts(t + 4)] {
        es_tv = cn_val[sf_ts(t + 4)];
    } else {
        return 0;
    }
    es_wbad = 0;
    es_tx = p;
    es_tpk = k;
    return 1;
}

// The term at t of function j's clause: es_tk (0 when it is no term),
// es_tx, es_tpk, es_tv (a number's value, old(x) + K's K) and es_tneg
// (old(x) - K); returns the token after it.
@total fn es_term(t: u64, j: u64) -> u64 {
    es_tk = 0;
    es_tx = SF_NONE;
    es_tpk = SF_NONE;
    es_tv = 0;
    es_tneg = 0;
    if t >= MAX_TOK - 8 {
        fail_at(1, 0);
    }
    if tok_kind[t] == TK_NUM {
        es_tk = ES_K_NUM;
        es_tv = tok_val[t];
        return t + 1;
    }
    if tok_kind[t] != TK_IDENT {
        return t;
    }
    let s = sf_ts(t);
    if es_is(s, 3) && sf_isp(t + 1, P_LP) {
        if es_wterm(t, j) == 0 {
            return t;
        }
        es_tk = ES_K_WORD;
        return t + 6;
    }
    if es_is(s, 1) && sf_isp(t + 1, P_LP) && tok_kind[t + 2] == TK_IDENT && es_is(sf_ts(t + 2), 3) && sf_isp(t + 3, P_LP) {
        // old(u64at(p, K)): the word on entry.
        if es_wterm(t + 2, j) == 0 || !sf_isp(t + 8, P_RP) {
            return t;
        }
        es_tk = ES_K_OWORD;
        return t + 9;
    }
    if es_is(s, 1) && sf_isp(t + 1, P_LP) {
        if tok_kind[t + 2] != TK_IDENT || !sf_isp(t + 3, P_RP) {
            return t;
        }
        let x = sf_ts(t + 2);
        let k = sf_pidx(j, x);
        if k != SF_NONE {
            es_tk = ES_K_OLDP;
            es_tx = x;
            es_tpk = k;
        } else if sf_gscalar(x) {
            es_tk = ES_K_OLDG;
            es_tx = x;
        }
        let pm = sf_isp(t + 4, P_PLUS) || sf_isp(t + 4, P_MINUS);
        if pm && tok_kind[t + 5] == TK_NUM {
            es_tv = tok_val[t + 5];
            es_tneg = sf_isp(t + 4, P_MINUS);
            return t + 6;
        }
        if pm && tok_kind[t + 5] == TK_IDENT && cn_def[sf_ts(t + 5)] {
            es_tv = cn_val[sf_ts(t + 5)];
            es_tneg = sf_isp(t + 4, P_MINUS);
            return t + 6;
        }
        return t + 4;
    }
    let k = sf_pidx(j, s);
    if k != SF_NONE {
        es_tk = ES_K_PAR;
        es_tx = s;
        es_tpk = k;
    } else if es_is(s, 0) {
        es_tk = ES_K_RES;
    } else if sf_gscalar(s) {
        es_tk = ES_K_GLB;
        es_tx = s;
    } else if cn_def[s] {
        es_tk = ES_K_NUM;
        es_tv = cn_val[s];
    }
    return t + 1;
}

// The conjunct at a of function j's clause ending at e (its ")"): both
// sides and the operator in es_a*, es_op, es_b*; returns the token after
// it (its && or e), or SF_NONE when it is malformed.
@total fn es_conj(a: u64, e: u64, j: u64) -> u64 {
    if e >= MAX_TOK - 8 || a > e {
        fail_at(1, 0);
    }
    let t = es_term(a, j);
    es_ak = es_tk;
    es_ax = es_tx;
    es_apk = es_tpk;
    es_av = es_tv;
    es_aneg = es_tneg;
    if es_ak == 0 || t >= e || tok_kind[t] != TK_P || !sf_cmp_op(tok_val[t]) {
        return SF_NONE;
    }
    es_op = tok_val[t];
    let u = es_term(t + 1, j);
    es_bk = es_tk;
    es_bx = es_tx;
    es_bpk = es_tpk;
    es_bv = es_tv;
    es_bneg = es_tneg;
    if es_bk == 0 || u > e {
        return SF_NONE;
    }
    if u != e && !sf_isp(u, P_ANDAND) {
        return SF_NONE;
    }
    return u;
}

// A clause's "(" token from the stored + 1.
@total fn es_open(c: u64) -> u64 {
    if c == 0 || c > MAX_TOK {
        fail_at(1, 0);
    }
    return c - 1;
}

// ---- messages ----

var es_ptxt: [u8; 96] = "-> == != <= >= << >> && || ( ) { } [ ] ; : , . + - * / % & | ^ ! < > = @ ";
var es_msg: [u8; 512] = "@ensures(\0) not proven at this return\0@modifies of \0 does not list \0, stored in \0 reaches call2 in \0@ensures term is not result, a parameter, a scalar global, a number, a const or old(x) +/- K\0@modifies names no global or span parameter\0@ensures when-condition term is not result, a parameter, a number, a const or old(x) +/- K\0 does not list span \0, written or passed on in \0@ensures u64at(p, K) needs a @span parameter p and a number or const K\0";

@total fn es_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 512 fuel 512 {
        if es_msg[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 512 && es_msg[i] != 0 fuel 512 {
        err_put(es_msg[i]);
        i = i + 1;
    }
    return 0;
}

@total fn es_putsym(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let n = sym_len[s];
    let st = sym_start[s];
    let j = 0;
    while j < n && j < 64 fuel 64 {
        let p = st + j;
        if p >= POOL_CAP {
            return 0;
        }
        err_put(sym_pool[p]);
        j = j + 1;
    }
    return 0;
}

// The source text of tokens a..e (exclusive), spaced around operators.
@total fn es_puttoks(a: u64, e: u64) -> u64 {
    if e > MAX_TOK {
        fail_at(1, 0);
    }
    let t = a;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let k = tok_kind[t];
        if k == TK_IDENT {
            es_putsym(sf_ts(t));
        } else if k == TK_NUM {
            err_num(tok_val[t]);
        } else if k == TK_P {
            let v = tok_val[t];
            let sp = v != P_LP && v != P_RP;
            if sp && v != P_COMMA {
                err_put(' ');
            }
            let i = 0;
            let w = 0;
            while w < v && i < 96 fuel 96 {
                if es_ptxt[i] == ' ' {
                    w = w + 1;
                }
                i = i + 1;
            }
            while i < 96 && es_ptxt[i] != ' ' fuel 96 {
                err_put(es_ptxt[i]);
                i = i + 1;
            }
            if sp {
                err_put(' ');
            }
        }
        t = t + 1;
    }
    return 0;
}

// "tl0c: error CODE line LINE: " (then the message, es_end).
@total fn es_head(code: u64, line: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        err_put(err_head[i]);
        i = i + 1;
    }
    err_num(code);
    i = 0;
    while i < 6 fuel 6 {
        err_put(err_line[i]);
        i = i + 1;
    }
    err_num(line);
    err_put(':');
    err_put(' ');
    return 0;
}

@total fn es_end() -> u64 {
    err_put('\n');
    err_flush();
    rt_fatal(1);
    return 0;
}

// A violation in a quiet walk (dropped) or in tlc check0 (listed): 1;
// 0 when it stops the build with its message.
@total fn es_quiet(code: u64, line: u64) -> u64 {
    if sf_quiet || sf_infer {
        return 1;
    }
    if sf_rep {
        sf_viol(code, line);
        return 1;
    }
    return 0;
}

// 130: the conjunct a..u of the clause, not proven at a return on line.
// 130: the conjunct a..u of the clause (its when-condition w..e, when w
// is not e), not proven at a return on line.
@total fn es_fail130(line: u64, a: u64, u: u64, w: u64, e: u64) -> u64 {
    if es_quiet(130, line) {
        return 0;
    }
    es_head(130, line);
    es_putw(0);
    es_puttoks(a, u);
    if w < e && w < MAX_TOK {
        err_put(' ');
        es_puttoks(w, w + 1);
        err_put(' ');
        es_puttoks(w + 1, e);
    }
    es_putw(1);
    return es_end();
}

// 131: function f's @modifies does not list global g, stored in function r
// (or a call2 there when g is SF_NONE).
@total fn es_fail131(line: u64, f: u64, g: u64, r: u64) -> u64 {
    if es_quiet(131, line) {
        return 0;
    }
    es_head(131, line);
    es_putw(2);
    es_putsym(f);
    if g == SF_NONE {
        es_putw(5);
    } else {
        es_putw(3);
        es_putsym(g);
        es_putw(4);
    }
    es_putsym(r);
    return es_end();
}

// 131: function f's @modifies does not list its span parameter p, which
// function f writes or passes on at line.
@total fn es_fail131s(line: u64, f: u64, p: u64) -> u64 {
    if es_quiet(131, line) {
        return 0;
    }
    es_head(131, line);
    es_putw(2);
    es_putsym(f);
    es_putw(9);
    es_putsym(p);
    es_putw(10);
    es_putsym(f);
    return es_end();
}

// 134 at line: a malformed term (w 6), @modifies name (w 7),
// when-condition term (w 8) or u64at term (w 11).
@total fn es_fail134(line: u64, w: u64) -> u64 {
    if es_quiet(134, line) {
        return 0;
    }
    es_head(134, line);
    es_putw(w);
    return es_end();
}

// ---- checks before the walks ----

// Every clause well formed (134), after sf_graph; then @modifies (131).
@total fn es_check() -> u64 {
    if es_nfn == 0 && es_nmod == 0 {
        return 0;
    }
    let i = 0;
    while i < n_fl fuel SF_FN {
        let s = sf_fs(i);
        if es_ens[s] != 0 {
            es_valid(i, s);
        }
        if es_mod[s] != 0 {
            es_mod_names(i, s);
        }
        i = i + 1;
    }
    // Which functions may write memory (es_ro_arg reads it), and word
    // facts.
    if es_nmod != 0 || es_nword != 0 {
        es_mw_all();
        es_mon = n_sym < SYM_CAP - 3 * ES_MC - 2;
    }
    i = 0;
    while i < n_fl fuel SF_FN {
        let s = sf_fs(i);
        if es_mod[s] != 0 {
            es_mod_fn(i, s);
            if es_spanmod(s) {
                es_mod_spans(i, s);
            }
        }
        i = i + 1;
    }
    return 0;
}

// Whether function s's @modifies names one of its @span parameters: only
// then are the @span parameters it leaves out read-only (a list of
// globals alone frames globals only).
@total fn es_spanmod(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if es_mod[s] == 0 {
        return 0;
    }
    let o = es_open(es_mod[s]);
    let e = sf_match(o);
    if e >= MAX_TOK {
        fail_at(1, 0);
    }
    let t = o + 1;
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && es_spanp(s, tok_val[t]) {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// Function i has a return type.
@total fn es_has_ret(i: u64) -> u64 {
    let t = sf_ft(i);
    if t >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let e = sf_match(t);
    if e >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    return sf_isp(e + 1, P_ARROW);
}

@total fn es_valid(i: u64, s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let o = es_open(es_ens[s]);
    let ret = es_has_ret(i);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let line = sf_tl(o);
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        let w = es_when(o, e);
        es_wbad = 0;
        if es_vpart(o + 1, w, i, ret, 0) == 0 {
            if es_wbad {
                return es_fail134(line, 11);
            }
            return es_fail134(line, 6);
        }
        if w != e {
            es_nwhen = sf_add64(es_nwhen, 1);
            es_wbad = 0;
            if es_vpart(w + 1, e, i, ret, 1) == 0 {
                if es_wbad {
                    return es_fail134(line, 11);
                }
                return es_fail134(line, 8);
            }
        }
        o = es_cnext(e);
    }
    return 0;
}

// The conjuncts a0..e (e: the clause's ")" or its when) well formed, at
// least one: result only with a return type, and in a when-condition (g)
// no bare global.
@total fn es_vpart(a0: u64, e: u64, i: u64, ret: u64, g: u64) -> u64 {
    let a = a0;
    let it = 0;
    while a < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(a, e, i);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 0;
        }
        if ret == 0 && (es_ak == ES_K_RES || es_bk == ES_K_RES) {
            return 0;
        }
        let aw = es_ak == ES_K_WORD || es_ak == ES_K_OWORD;
        let bw = es_bk == ES_K_WORD || es_bk == ES_K_OWORD;
        if g && (es_ak == ES_K_GLB || es_bk == ES_K_GLB || aw || bw) {
            return 0;
        }
        if g == 0 && aw {
            es_nword = sf_add64(es_nword, 1);
        }
        if g == 0 && bw {
            es_nword = sf_add64(es_nword, 1);
        }
        a = u + 1;
    }
    return a != a0;
}

// The next @ensures clause's "(" among the attributes after the clause
// ending at e (its ")"), or SF_NONE.
@total fn es_cnext(e: u64) -> u64 {
    if e >= MAX_TOK - 4 {
        fail_at(1, 0);
    }
    let t = e + 1;
    let it = 0;
    while it < 64 fuel 64 {
        it = it + 1;
        if t >= MAX_TOK - 4 {
            return SF_NONE;
        }
        if !sf_isp(t, P_AT) || tok_kind[t + 1] != TK_IDENT {
            return SF_NONE;
        }
        if !sf_isp(t + 2, P_LP) {
            t = t + 2;
        } else if sf_word_of(sf_ts(t + 1)) == 27 {
            return t + 2;
        } else {
            let m = sf_match(t + 2);
            if m >= MAX_TOK - 4 {
                return SF_NONE;
            }
            t = m + 1;
        }
    }
    return SF_NONE;
}

// The clause o..e's (its "(" and ")") "when" outside parentheses, else e.
@total fn es_when(o: u64, e: u64) -> u64 {
    if e >= MAX_TOK || o >= e {
        fail_at(1, 0);
    }
    let t = o + 1;
    let d = 0;
    while t < e fuel MAX_TOK {
        if sf_isp(t, P_LP) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(t, P_RP) {
            if d > 0 {
                d = d - 1;
            }
        } else if d == 0 && tok_kind[t] == TK_IDENT && es_is(sf_ts(t), 2) {
            return t;
        }
        t = t + 1;
    }
    return e;
}

// Every @modifies name is a global: 134 otherwise.
// Every @modifies name is a global or a @span parameter: 134 otherwise.
@total fn es_mod_names(i: u64, s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let o = es_open(es_mod[s]);
    let line = sf_tl(o);
    let e = sf_match(o);
    if e >= MAX_TOK || o >= e {
        fail_at(1, 0);
    }
    let t = o + 1;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if tok_kind[t] != TK_IDENT {
            return es_fail134(line, 7);
        }
        let x = sf_ts(t);
        if es_spanp(s, x) {
            if sf_quiet == 0 && sf_infer == 0 {
                es_nspl = sf_add64(es_nspl, 1);
            }
        } else if gv_def[x] == 0 {
            return es_fail134(line, 7);
        }
        let u = t + 1;
        if u >= MAX_TOK {
            fail_at(1, 0);
        }
        if u != e && !sf_isp(u, P_COMMA) {
            return es_fail134(line, 7);
        }
        t = u + 1;
    }
    return 0;
}

// The pair after the @span pair at t (name, ",", length of 1 or 3 tokens,
// ",").
@total fn es_snext(t: u64) -> u64 {
    if t >= MAX_TOK - 8 {
        fail_at(1, 0);
    }
    if sf_isp(t + 3, P_STAR) {
        return t + 6;
    }
    return t + 4;
}

// Whether x is a parameter function s's @span names (not its return).
@total fn es_spanp(s: u64, x: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let t = rg_spn[s];
    if t == 0 || t > MAX_TOK {
        return 0;
    }
    let e = sf_match(t - 1);
    let c = 0;
    while t < e && c < 64 fuel 64 {
        c = c + 1;
        if tok_kind[t] == TK_IDENT && tok_val[t] == x && !sf_iskw(t, S_RETURN) {
            return 1;
        }
        t = es_snext(t);
    }
    return 0;
}

// Function i (symbol s) with @modifies: each @span parameter it does not
// list is only read (es_ro).
@total fn es_mod_spans(i: u64, s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let t = rg_spn[s];
    if t == 0 || t > MAX_TOK {
        return 0;
    }
    let e = sf_match(t - 1);
    let c = 0;
    while t < e && c < 64 fuel 64 {
        c = c + 1;
        if tok_kind[t] == TK_IDENT && !sf_iskw(t, S_RETURN) {
            let p = tok_val[t];
            if es_lists(s, p) == 0 {
                es_nspu = sf_add64(es_nspu, 1);
                es_ro(i, s, p);
            }
        }
        t = es_snext(t);
    }
    return 0;
}

// Every mention of span parameter p in function i's (symbol s) body only
// reads its bytes (es_ro_at), else 131.
@total fn es_ro(i: u64, s: u64, p: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let bs = sf_bs[i];
    let t = bs;
    let e = sf_be[i];
    if e >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if t > 0 && tok_kind[t] == TK_IDENT && tok_val[t] == p && !sf_isp(t - 1, P_DOT) {
            if es_ro_at(bs, t) == 0 {
                es_fail131s(tok_line[t], s, p);
            }
        }
        t = t + 1;
    }
    return 0;
}

// The mention at t (body from bs) only reads: an operand of a comparison
// (its value becomes 0 or 1, es_ro_cmp), or inside the innermost call
// around it an argument that only reads: load64's or load8's address, or a
// @span parameter a callee with @modifies leaves out of its list.
@total fn es_ro_at(bs: u64, t0: u64) -> u64 {
    let t = t0;
    let hop = 0;
    while hop < ES_RO_HOPS fuel ES_RO_HOPS {
        hop = hop + 1;
        let w = es_ro_at1(bs, t);
        if w < MAX_TOK {
            // the mention is an argument of wsub or wadd at w: the call's
            // value is read-only where the call itself is
            t = w;
        } else {
            return w == MAX_TOK + 1;
        }
    }
    return 0;
}

// es_ro_at for one call level: MAX_TOK + 1 when the mention at t only
// reads, MAX_TOK when it may not, or the name token of a wsub or wadd call
// it is an argument of (es_ro_at then asks about that call's value).
@total fn es_ro_at1(bs: u64, t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if es_ro_cmp(bs, t) {
        return MAX_TOK + 1;
    }
    let u = t;
    let d = 0;
    let it = 0;
    while u > bs && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        u = u - 1;
        if sf_isp(u, P_RP) || sf_isp(u, P_RS) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(u, P_LS) {
            if d == 0 {
                return MAX_TOK;
            }
            d = d - 1;
        } else if sf_isp(u, P_LP) {
            if d > 0 {
                d = d - 1;
            } else if u > 0 && tok_kind[u - 1] == TK_IDENT {
                let c = sf_ts(u - 1);
                if c == S_WSUB || c == S_WADD {
                    return u - 1;
                }
                if es_ro_arg(c, u, t) {
                    return MAX_TOK + 1;
                }
                return MAX_TOK;
            }
        } else if d == 0 && (sf_isp(u, P_SEMI) || sf_isp(u, P_LB) || sf_isp(u, P_RB)) {
            return MAX_TOK;
        }
    }
    return MAX_TOK;
}

// The operand around t, out to the nearest "(", "[", ",", ";", "{", "}",
// "=", && or || on either side (or the matching ")", "]"), is one side of a
// comparison.
@total fn es_ro_cmp(bs: u64, t: u64) -> u64 {
    if t >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    let u = t;
    let d = 0;
    let it = 0;
    while u > bs && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        u = u - 1;
        if sf_isp(u, P_RP) || sf_isp(u, P_RS) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(u, P_LP) || sf_isp(u, P_LS) {
            if d == 0 {
                break;
            }
            d = d - 1;
        } else if d == 0 && tok_kind[u] == TK_P && sf_cmp_op(tok_val[u]) {
            return 1;
        } else if d == 0 && es_ro_stop(u) {
            break;
        }
    }
    u = t + 1;
    d = 0;
    it = 0;
    while u < MAX_TOK - 1 && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if sf_isp(u, P_LP) || sf_isp(u, P_LS) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(u, P_RP) || sf_isp(u, P_RS) {
            if d == 0 {
                return 0;
            }
            d = d - 1;
        } else if d == 0 && tok_kind[u] == TK_P && sf_cmp_op(tok_val[u]) {
            return 1;
        } else if d == 0 && es_ro_stop(u) {
            return 0;
        }
        u = u + 1;
    }
    return 0;
}

// A token that ends an operand: "," ";" "{" "}" "=" && || or a keyword.
@total fn es_ro_stop(u: u64) -> u64 {
    if sf_isp(u, P_COMMA) || sf_isp(u, P_SEMI) || sf_isp(u, P_LB) || sf_isp(u, P_RB) || sf_isp(u, P_EQ) || sf_isp(u, P_ANDAND) || sf_isp(u, P_OROR) {
        return 1;
    }
    return sf_iskw(u, S_RETURN) || sf_iskw(u, S_IF) || sf_iskw(u, S_WHILE) || sf_iskw(u, S_LET);
}

// Callee c's call opens at lp; the mention at t is in which argument, and
// does that argument only read.
@total fn es_ro_arg(c: u64, lp: u64, t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    let k = 0;
    let d = 0;
    let u = lp + 1;
    while u < t fuel MAX_TOK {
        if sf_isp(u, P_LP) || sf_isp(u, P_LS) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if (sf_isp(u, P_RP) || sf_isp(u, P_RS)) && d > 0 {
            d = d - 1;
        } else if d == 0 && sf_isp(u, P_COMMA) {
            if k >= MAX_TOK {
                fail_at(1, 0);
            }
            k = k + 1;
        }
        u = u + 1;
    }
    if c == S_LOAD64 || c == S_LOAD8 {
        return k == 0;
    }
    // The wide forms (lex.tl S_VCOPY..S_VEQ) read every argument but
    // vcopy's and vzero's destination (the first).
    if c == S_VISZERO || c == S_VEQ {
        return 1;
    }
    if c == S_VCOPY || c == S_VZERO {
        return k != 0;
    }
    if c >= SYM_CAP || !sf_user(c) {
        return 0;
    }
    if es_mod[c] == 0 {
        // A callee that, with all it calls, writes no memory only reads.
        return es_mw[sf_fn_of(c)] == 0;
    }
    let q = rg_pnth(sf_fn_of(c), k);
    if q == SF_NONE {
        return 0;
    }
    if !es_spanp(c, q) || es_lists(c, q) != 0 {
        return 0;
    }
    // c checks its unlisted spans read-only, or writes no memory at all.
    return es_spanmod(c) || es_mw[sf_fn_of(c)] == 0;
}

// ---- which functions may write memory ----

// es_mw for every function: its body writes memory (es_mw_body), or a
// function it calls may; and es_gad.
@total fn es_mw_all() -> u64 {
    let t = 1;
    while t < MAX_TOK && t + 3 < t0_n_tok fuel MAX_TOK {
        if t < MAX_TOK - 4 && tok_kind[t] == TK_IDENT && es_gaddr(t) {
            es_gad[sf_ts(t)] = 1;
        }
        t = t + 1;
    }
    // es_neq, from the end down.
    let n = t0_n_tok;
    if n > MAX_TOK {
        n = MAX_TOK;
    }
    let u = n;
    let nx = n;
    while u > 0 fuel MAX_TOK {
        u = u - 1;
        if tok_kind[u] == TK_P && tok_val[u] == P_EQ {
            nx = u;
        }
        es_neq[u] = nx;
    }
    es_neqn = n;
    if n_fl > SF_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n_fl fuel SF_FN {
        es_mw[i] = es_mw_body(i);
        i = i + 1;
    }
    let pass = 0;
    let changed = 1;
    while changed && pass < SF_MPASS fuel SF_MPASS {
        changed = 0;
        pass = pass + 1;
        i = 0;
        while i < n_fl fuel SF_FN {
            if es_mw[i] == 0 {
                let k = sf_ef[i];
                let ke = sf_eend(i);
                while k < ke fuel SF_MAXE {
                    let j = sf_edge[k];
                    if j >= SF_FN {
                        fail_at(1, 0);
                    }
                    if es_mw[j] != 0 {
                        es_mw[i] = 1;
                        changed = 1;
                    }
                    k = k + 1;
                }
            }
            i = i + 1;
        }
    }
    if changed {
        i = 0;
        while i < n_fl fuel SF_FN {
            es_mw[i] = 1;
            i = i + 1;
        }
    }
    return 0;
}

// Whether the mention at t takes a global array or struct's address: it
// is no element or field access (bufaddr(g), an argument g, any value g).
@total fn es_gaddr(t: u64) -> u64 {
    if t == 0 || t >= MAX_TOK - 2 {
        return 0;
    }
    let g = sf_ts(t);
    if gv_def[g] == 0 || sf_gscalar(g) || sf_isp(t - 1, P_DOT) || tok_val[t - 1] == S_LET {
        return 0;
    }
    if sf_isp(t + 1, P_LS) || sf_isp(t + 1, P_DOT) || sf_isp(t + 1, P_COLON) {
        return 0;
    }
    return 1;
}

// The place stored at the "=" at t, "G[..] =" or "G.f =" with G a global
// whose address no mention takes: its bytes alias no word fact's (1).
@total fn es_gplace(t: u64) -> u64 {
    if t < 2 || t >= MAX_TOK {
        return 0;
    }
    let r = SF_NONE;
    if sf_isp(t - 1, P_RS) {
        let u = t - 1;
        let d = 0;
        let it = 0;
        while u > 0 && it < MAX_TOK fuel MAX_TOK {
            it = it + 1;
            if sf_isp(u, P_RS) {
                if d >= MAX_TOK {
                    fail_at(1, 0);
                }
                d = d + 1;
            } else if sf_isp(u, P_LS) {
                if d == 0 {
                    break;
                }
                d = d - 1;
                if d == 0 {
                    if tok_kind[u - 1] == TK_IDENT && (u < 2 || !sf_isp(u - 2, P_DOT)) {
                        r = sf_ts(u - 1);
                    }
                    break;
                }
            }
            u = u - 1;
        }
    } else if sf_isp(t - 2, P_DOT) && t >= 3 && tok_kind[t - 3] == TK_IDENT && (t < 4 || !sf_isp(t - 4, P_DOT)) {
        r = sf_ts(t - 3);
    }
    if r >= SYM_CAP {
        return 0;
    }
    return gv_def[r] != 0 && es_gad[r] == 0;
}

// Function i's own body writes memory: a builtin that is not pure (exit,
// write and the carry's adc and sbb aside; call2 among them), an element or
// field store but one to a global whose address no mention takes, or a
// store to a global whose address is taken.
@total fn es_mw_body(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    if t == 0 || e >= MAX_TOK - 2 {
        return 1;
    }
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if tok_kind[t] == TK_IDENT {
            let c = tok_val[t];
            if c >= SYM_CAP {
                fail_at(1, 0);
            }
            let intr = (c >= S_EXIT && c <= S_BUFADDR) || (c >= S_ARENA_RESERVE && c <= S_NW_LAST);
            if intr && !pu_intrinsic_pure(c) && c != S_EXIT && c != S_WRITE && c != S_ADC && c != S_SBB {
                return 1;
            }
            if sf_isp(t + 1, P_EQ) && t > 0 && !sf_isp(t - 1, P_DOT) && gv_def[c] && es_gad[c] && es_local(i, c) == 0 {
                return 1;
            }
        } else if sf_isp(t, P_EQ) && t > 0 && (sf_isp(t - 1, P_RS) || (t > 1 && sf_isp(t - 2, P_DOT))) && es_gplace(t) == 0 {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// ---- word facts ----

// Slot k's pseudo symbol w (0 value, 1 base and offset, 2 base version).
@total fn es_msym(k: u64, w: u64) -> u64 {
    if k >= ES_MC || w > 2 {
        fail_at(1, 0);
    }
    return SYM_CAP - 1 - (3 * k + w);
}

// The address at token t, "b", "b + K" or "b - 0"-free forms only, ended
// by "," or ")": es_mb (a local or parameter) and es_mk; 0 otherwise.
@total fn es_mshape(t: u64) -> u64 {
    if t >= MAX_TOK - 4 {
        return 0;
    }
    if tok_kind[t] != TK_IDENT {
        return 0;
    }
    let b = sf_ts(t);
    if sf_loc[b] == 0 || sf_loc[b] == 3 {
        return 0;
    }
    es_mb = b;
    es_mk = 0;
    if sf_isp(t + 1, P_COMMA) || sf_isp(t + 1, P_RP) {
        return 1;
    }
    if !sf_isp(t + 1, P_PLUS) || !(sf_isp(t + 3, P_COMMA) || sf_isp(t + 3, P_RP)) {
        return 0;
    }
    if tok_kind[t + 2] == TK_NUM {
        es_mk = tok_val[t + 2];
        return 1;
    }
    if tok_kind[t + 2] == TK_IDENT && cn_def[sf_ts(t + 2)] {
        es_mk = cn_val[sf_ts(t + 2)];
        return 1;
    }
    return 0;
}

// The live slot for the word at b + k (b at its current version), or
// ES_MC.
@total fn es_mfind(b: u64, k: u64) -> u64 {
    if b >= SYM_CAP {
        fail_at(1, 0);
    }
    let i = 0;
    while i < ES_MC fuel ES_MC {
        let v = es_msym(i, 0);
        let m = es_msym(i, 1);
        if sf_loc[v] != 0 && sf_vlo[m] == b && sf_vhi[m] == k && sf_vlo[es_msym(i, 2)] == sf_ver[b] {
            return i;
        }
        i = i + 1;
    }
    return ES_MC;
}

// Whether some word fact is live.
@total fn es_mlive() -> u64 {
    let i = 0;
    while i < ES_MC fuel ES_MC {
        if sf_loc[es_msym(i, 0)] != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Every word fact is gone.
@total fn es_mkill() -> u64 {
    if es_mon == 0 {
        return 0;
    }
    let i = 0;
    while i < ES_MC fuel ES_MC {
        let v = es_msym(i, 0);
        if sf_loc[v] != 0 {
            sf_set(v, 0, 0, T0_U64_MAX);
        }
        i = i + 1;
    }
    return 0;
}

// A store of w bytes at b + k: every fact it may overlap is gone (all but
// b's own words at least 8 bytes away).
@total fn es_mclob(b: u64, k: u64, w: u64) -> u64 {
    let i = 0;
    while i < ES_MC fuel ES_MC {
        let v = es_msym(i, 0);
        let m = es_msym(i, 1);
        if sf_loc[v] != 0 {
            let keep = 0;
            if sf_vlo[m] == b && b < SYM_CAP && sf_vlo[es_msym(i, 2)] == sf_ver[b] {
                let k2 = sf_vhi[m];
                keep = (k <= T0_U64_MAX - w && k + w <= k2) || (k2 <= T0_U64_MAX - 8 && k2 + 8 <= k);
            }
            if keep == 0 {
                sf_set(v, 0, 0, T0_U64_MAX);
            }
        }
        i = i + 1;
    }
    return 0;
}

// The word at b + k is in [lo, hi] now.
@total fn es_mset(b: u64, k: u64, lo: u64, hi: u64) -> u64 {
    if es_mon == 0 || b >= SYM_CAP || lo > hi {
        return 0;
    }
    let i = es_mfind(b, k);
    if i == ES_MC {
        i = 0;
        while i < ES_MC && sf_loc[es_msym(i, 0)] != 0 fuel ES_MC {
            i = i + 1;
        }
        if i == ES_MC {
            i = es_mrr % ES_MC;
            es_mrr = sf_add64(es_mrr, 1);
        }
        sf_set(es_msym(i, 1), 1, b, k);
    }
    // A new value: no longer the entry's (es_mtag).
    sf_set(es_msym(i, 2), 1, sf_ver[b], 0);
    sf_set(es_msym(i, 0), 1, lo, hi);
    return 0;
}

// At entry: the word at p + k is its entry value, whatever it is (slot's
// tag 1), until something writes or may write it.
@total fn es_mtag(p: u64, k: u64) -> u64 {
    if es_mon == 0 || p >= SYM_CAP {
        return 0;
    }
    es_mset(p, k, 0, T0_U64_MAX);
    let i = es_mfind(p, k);
    if i < ES_MC {
        sf_set(es_msym(i, 2), 1, sf_ver[p], 1);
    }
    return 0;
}

// The word at p + k (p its entry value) still holds its entry value.
@total fn es_munch(p: u64, k: u64) -> u64 {
    if es_mon == 0 || p >= SYM_CAP || sf_ver[p] != es_sver[p] {
        return 0;
    }
    let i = es_mfind(p, k);
    if i >= ES_MC {
        return 0;
    }
    return sf_vhi[es_msym(i, 2)] == 1;
}

// A builtin n with its arguments at base (na): store64 and store8 clobber
// (store64 at a known word sets it), load64 of a known word gets its
// interval (sf_rlo, sf_rhi), any other builtin that is not pure clobbers
// everything.
@total fn es_mbuiltin(n: u64, base: u64, na: u64) -> u64 {
    if es_mon == 0 {
        return 0;
    }
    if base >= SF_ARGS - 1 {
        fail_at(1, 0);
    }
    if n == S_STORE64 || n == S_STORE8 {
        if na >= 2 && es_mshape(rg_at[base]) {
            let b = es_mb;
            let k = es_mk;
            let w = 8;
            if n == S_STORE8 {
                w = 1;
            }
            es_mclob(b, k, w);
            if n == S_STORE64 {
                es_mset(b, k, sf_asl[base + 1], sf_ash[base + 1]);
            }
        } else {
            es_mkill();
        }
        return 0;
    }
    if n == S_LOAD64 {
        if na >= 1 && es_mshape(rg_at[base]) {
            let i = es_mfind(es_mb, es_mk);
            if i < ES_MC {
                let v = es_msym(i, 0);
                sf_rlo = sf_vlo[v];
                sf_rhi = sf_vhi[v];
            }
        }
        return 0;
    }
    if !pu_intrinsic_pure(n) && n != S_EXIT && n != S_WRITE && n != S_ADC && n != S_SBB {
        es_mkill();
    }
    return 0;
}

// Whether a call of c keeps every word fact: a builtin that writes no
// memory, or a callee with @modifies that writes none (nor anything it
// calls).
@total fn es_mkeeps(c: u64) -> u64 {
    if c >= SYM_CAP {
        fail_at(1, 0);
    }
    if c == S_CALL2 {
        return 0;
    }
    if sf_user(c) {
        return es_mod[c] != 0 && es_mw[sf_fn_of(c)] == 0;
    }
    let intr = (c >= S_EXIT && c <= S_BUFADDR) || (c >= S_ARENA_RESERVE && c <= S_NW_LAST);
    return intr && (pu_intrinsic_pure(c) || c == S_EXIT || c == S_WRITE || c == S_ADC || c == S_SBB);
}

// Before a call of n: a callee with @modifies that writes no memory (nor
// anything it calls) keeps every word fact; any other call clobbers them.
@total fn es_mcall(n: u64) -> u64 {
    if es_mon == 0 || n >= SYM_CAP {
        return 0;
    }
    if n != S_CALL2 && sf_user(n) && es_mkeeps(n) {
        if sf_quiet == 0 && sf_infer == 0 && es_mlive() {
            es_nkept = sf_add64(es_nkept, 1);
        }
        return 0;
    }
    return es_mkill();
}

// A statement stored an element or field (place, its "=" at t) or global
// g (SF_NONE: none): memory it may alias is no longer known.
@total fn es_mstore(place: u64, t: u64, g: u64) -> u64 {
    if es_mon == 0 {
        return 0;
    }
    if place && es_gplace(t) == 0 {
        return es_mkill();
    }
    if place == 0 && g < SYM_CAP && es_gad[g] != 0 {
        es_mkill();
    }
    return 0;
}

// Tokens s..e ran on some path the walk joins back (a branch, a loop): a
// call or a write there may have changed any word.
@total fn es_mhavoc(s: u64, e: u64) -> u64 {
    // Nothing to forget, or nothing in s..e (es_next) can write.
    if es_mon == 0 || es_mlive() == 0 {
        return 0;
    }
    let t = es_next(s);
    let q = 0;
    while t < e && t < T0_TOK1 && q < MAX_TOK fuel MAX_TOK {
        q = q + 1;
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) {
            if es_mkeeps(sf_ts(t)) == 0 {
                return es_mkill();
            }
        } else if sf_isp(t, P_EQ) && t > 0 && (sf_isp(t - 1, P_RS) || (t > 1 && sf_isp(t - 2, P_DOT))) && es_gplace(t) == 0 {
            return es_mkill();
        } else if sf_isp(t, P_EQ) && t > 0 && tok_kind[t - 1] == TK_IDENT && es_gad[sf_ts(t - 1)] != 0 {
            return es_mkill();
        }
        t = es_next(t + 1);
    }
    return 0;
}

// The first token at or after t that es_mhavoc tests: a call (sf_nct) or
// an "=" (es_neq, built by es_mw_all); t itself past the tables.
@total fn es_next(t: u64) -> u64 {
    if t >= MAX_TOK || es_neqn == 0 || t >= es_neqn {
        return t;
    }
    let c = sf_nct(t);
    let q = es_neq[t];
    if c < q {
        return c;
    }
    return q;
}

// Whether function s's @modifies lists global g.
@total fn es_lists(s: u64, g: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let o = es_open(es_mod[s]);
    let e = sf_match(o);
    if e >= MAX_TOK {
        fail_at(1, 0);
    }
    let t = o + 1;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if tok_kind[t] == TK_IDENT && tok_val[t] == g {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// Whether function r has a parameter or a let named s (which shadows a
// global of that name).
@total fn es_local(r: u64, s: u64) -> u64 {
    if sf_pidx(r, s) != SF_NONE {
        return 1;
    }
    if r >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[r];
    let e = sf_be[r];
    if e >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if tok_kind[t] == TK_IDENT && tok_val[t] == S_LET && tok_kind[t + 1] == TK_IDENT && tok_val[t + 1] == s {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// Whether the global g at token t is stored there (g, then [..] and .f
// selectors, then =), or its address taken (a non-scalar global without
// a selector).
@total fn es_store_at(t: u64, g: u64) -> u64 {
    if t >= MAX_TOK - 2 || g >= SYM_CAP {
        fail_at(1, 0);
    }
    let u = t + 1;
    let sel = 0;
    let steps = 0;
    while steps < 64 fuel 64 {
        steps = steps + 1;
        if u >= MAX_TOK - 2 {
            fail_at(1, 0);
        }
        if sf_isp(u, P_LS) {
            let m = sf_match(u);
            if m >= MAX_TOK - 2 {
                fail_at(1, 0);
            }
            u = m + 1;
            sel = 1;
        } else if sf_isp(u, P_DOT) && tok_kind[u + 1] == TK_IDENT {
            u = u + 2;
            sel = 1;
        } else {
            break;
        }
    }
    if sf_isp(u, P_EQ) {
        return 1;
    }
    return sel == 0 && sf_gscalar(g) == 0;
}

// Function i (symbol s) with @modifies: every function it reaches stores
// only listed globals (131).
@total fn es_mod_fn(i: u64, s: u64) -> u64 {
    es_ep = sf_add64(es_ep, 1);
    let ep = es_ep;
    if i >= ES_STK {
        fail_at(1, 0);
    }
    es_vis[i] = ep;
    es_stk[0] = i;
    let n = 1;
    let it = 0;
    while n > 0 && it < ES_STK fuel ES_STK {
        it = it + 1;
        n = n - 1;
        if n >= ES_STK {
            fail_at(1, 0);
        }
        let r = es_stk[n];
        if r >= SF_FN {
            fail_at(1, 0);
        }
        es_nreach = sf_add64(es_nreach, 1);
        es_mod_body(s, r);
        let k = sf_ef[r];
        let ke = sf_eend(r);
        while k < ke fuel SF_MAXE {
            let c = sf_edge[k];
            if c >= ES_STK {
                fail_at(1, 0);
            }
            if es_vis[c] != ep {
                es_vis[c] = ep;
                if n >= ES_STK {
                    fail_at(1, 0);
                }
                es_stk[n] = c;
                n = n + 1;
            }
            k = k + 1;
        }
    }
    return 0;
}

// Function r's body under function s's @modifies.
@total fn es_mod_body(s: u64, r: u64) -> u64 {
    if r >= SF_FN {
        fail_at(1, 0);
    }
    let rs = sf_fs(r);
    let t = sf_bs[r];
    let e = sf_be[r];
    if e >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        if tok_kind[t] == TK_IDENT && t > 0 {
            let g = tok_val[t];
            if g >= SYM_CAP {
                fail_at(1, 0);
            }
            if g == S_CALL2 && sf_isp(t + 1, P_LP) {
                es_fail131(tok_line[t], s, SF_NONE, rs);
            } else if gv_def[g] && !sf_isp(t - 1, P_DOT) && tok_val[t - 1] != S_LET {
                if es_store_at(t, g) && es_lists(s, g) == 0 && es_local(r, g) == 0 {
                    es_fail131(tok_line[t], s, g, rs);
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// ---- the walk ----

// sf_walk of function i (symbol s) after its @pre: the clause's globals
// are tracked from entry and every named term's entry state is kept.
@total fn es_enter(i: u64, s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    es_pclear();
    // A new function: no word fact of another walk is live.
    es_mkill();
    es_cur = es_ens[s];
    if es_cur == 0 {
        return 0;
    }
    let o = es_open(es_cur);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        let w = es_when(o, e);
        if es_snaps(o + 1, w, i) == 0 {
            es_cur = 0;
            return 0;
        }
        if w != e && es_snaps(w + 1, e, i) == 0 {
            es_cur = 0;
            return 0;
        }
        o = es_cnext(e);
    }
    return 0;
}

// Every term of the conjuncts a0..e: its entry state (0: malformed).
@total fn es_snaps(a0: u64, e: u64, i: u64) -> u64 {
    let t = a0;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, e, i);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 0;
        }
        es_snap(es_ak, es_ax);
        es_snap(es_bk, es_bx);
        if es_ak == ES_K_OWORD {
            es_mtag(es_ax, es_av);
        }
        if es_bk == ES_K_OWORD {
            es_mtag(es_bx, es_bv);
        }
        t = u + 1;
    }
    return 1;
}

// A new walk: no when-clause is open.
@total fn es_pclear() -> u64 {
    es_lj = 0;
    if es_npend == 0 {
        return 0;
    }
    let q = 0;
    while q < ES_PN fuel ES_PN {
        es_pj[q] = 0;
        q = q + 1;
    }
    es_npend = 0;
    return 0;
}

@total fn es_snap(k: u64, x: u64) -> u64 {
    if k == ES_K_GLB || k == ES_K_OLDG {
        sf_gtrack(x);
    }
    if k == ES_K_GLB || k == ES_K_OLDG || k == ES_K_PAR || k == ES_K_OLDP || k == ES_K_WORD || k == ES_K_OWORD {
        if x >= SYM_CAP {
            fail_at(1, 0);
        }
        es_slo[x] = sf_vlo[x];
        es_shi[x] = sf_vhi[x];
        let v = sf_ver[x];
        es_sver[x] = v;
        if v >= T0_U64_MAX {
            fail_at(1, 0);
        }
        es_gev[x] = v + 1;
        es_lev[x] = v + 1;
        es_dv[x] = v + 1;
        es_dm[x] = 0;
        es_dn[x] = 0;
    }
    return 0;
}

// The signed change (m, n) plus (k, kn), in es_lo (size) and es_hi (sign);
// 0 when its size passes 2^62.
@total fn es_sadd(m: u64, n: u64, k: u64, kn: u64) -> u64 {
    let big = 4611686018427387904;
    if m > big {
        return 0;
    }
    if k > big {
        return 0;
    }
    if n == kn {
        if m + k > big {
            return 0;
        }
        es_lo = m + k;
        es_hi = n;
    } else if m >= k {
        es_lo = m - k;
        es_hi = n;
    } else {
        es_lo = k - m;
        es_hi = kn;
    }
    if es_lo == 0 {
        es_hi = 0;
    }
    return 1;
}

// Signed (am, an) op (bm, bn).
@total fn es_scmp(op: u64, am: u64, an: u64, bm: u64, bn: u64) -> u64 {
    let a0 = am == 0;
    let b0 = bm == 0;
    let c = 1;      // 0 a < b, 1 a == b, 2 a > b
    if a0 && b0 {
        c = 1;
    } else if (an != 0 && !a0) && (bn == 0 || b0) {
        c = 0;
    } else if (an == 0 || a0) && (bn != 0 && !b0) {
        c = 2;
    } else if an == 0 {
        if am < bm {
            c = 0;
        } else if am > bm {
            c = 2;
        }
    } else {
        if am > bm {
            c = 0;
        } else if am < bm {
            c = 2;
        }
    }
    if op == P_EQEQ {
        return c == 1;
    }
    if op == P_NE {
        return c != 1;
    }
    if op == P_LT {
        return c == 0;
    }
    if op == P_LE {
        return c <= 1;
    }
    if op == P_GT {
        return c == 2;
    }
    return c >= 1;
}

// safety.tl stored scalar global g at statement s0, its version before
// the store ov: "g = g + ..." and "g = g - ..." keep its order to entry.
@total fn es_assigned(g: u64, s0: u64, ov: u64) -> u64 {
    if es_cur == 0 || g >= SYM_CAP || s0 >= MAX_TOK - 4 || ov >= T0_U64_MAX {
        return 0;
    }
    if !(tok_kind[s0] == TK_IDENT && tok_val[s0] == g && sf_isp(s0 + 1, P_EQ) && tok_kind[s0 + 2] == TK_IDENT && tok_val[s0 + 2] == g) {
        return 0;
    }
    let v = sf_ver[g];
    if v >= T0_U64_MAX {
        fail_at(1, 0);
    }
    if sf_isp(s0 + 3, P_PLUS) && es_gev[g] == ov + 1 {
        es_gev[g] = v + 1;
    }
    if sf_isp(s0 + 3, P_MINUS) && es_lev[g] == ov + 1 {
        es_lev[g] = v + 1;
    }
    // g = g + K; or g = g - K;: the exact change goes on.
    let k = SF_NONE;
    if tok_kind[s0 + 4] == TK_NUM {
        k = tok_val[s0 + 4];
    } else if tok_kind[s0 + 4] == TK_IDENT && cn_def[sf_ts(s0 + 4)] {
        k = cn_val[sf_ts(s0 + 4)];
    }
    let pm = sf_isp(s0 + 3, P_PLUS) || sf_isp(s0 + 3, P_MINUS);
    if pm && k != SF_NONE && sf_isp(s0 + 5, P_SEMI) && es_dv[g] == ov + 1 {
        if es_sadd(es_dm[g], es_dn[g], k, sf_isp(s0 + 3, P_MINUS)) {
            es_dm[g] = es_lo;
            es_dn[g] = es_hi;
            es_dv[g] = v + 1;
        }
    }
    return 0;
}

// "g op old(g) +/- (k, kn)" from g's exact change since entry, or for
// k == 0 its order (es_order); else 0 (the intervals decide).
@total fn es_delta(g: u64, op: u64, k: u64, kn: u64) -> u64 {
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    let v = sf_ver[g];
    if v >= T0_U64_MAX {
        fail_at(1, 0);
    }
    if es_dv[g] == v + 1 && sf_loc[g] != 0 {
        return es_scmp(op, es_dm[g], es_dn[g], k, kn);
    }
    if k == 0 {
        return es_order(g, op);
    }
    return 0;
}

// "g op old(g)" from g's versions since entry, else 0 (the intervals
// decide).
@total fn es_order(g: u64, op: u64) -> u64 {
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    let v = sf_ver[g];
    if v >= T0_U64_MAX {
        fail_at(1, 0);
    }
    let same = v == es_sver[g] && sf_loc[g] != 0;
    if op == P_EQEQ {
        return same;
    }
    if op == P_GE {
        return same || es_gev[g] == v + 1;
    }
    if op == P_LE {
        return same || es_lev[g] == v + 1;
    }
    return 0;
}

// A side of the walked function's clause at a return whose value is in
// [rlo, rhi] (rs: its bare local, or SF_NONE): es_lo, es_hi, es_sy.
@total fn es_side(k: u64, x: u64, v: u64, n: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    es_side0(k, x, v, rlo, rhi, rs);
    if k == ES_K_OLDP || k == ES_K_OLDG {
        es_shift(v, n);
    }
    return 0;
}

// es_lo..es_hi (es_sy) moved by +/- v (n): es_bad when it leaves the u64s.
@total fn es_shift(v: u64, n: u64) -> u64 {
    if v == 0 {
        return 0;
    }
    es_sy = SF_NONE;
    let lo = es_lo;
    let hi = es_hi;
    if n != 0 {
        if lo < v || hi < v {
            es_bad = 1;
            return 0;
        }
        es_lo = wsub(lo, v);
        es_hi = wsub(hi, v);
        return 0;
    }
    if hi > T0_U64_MAX - v || lo > T0_U64_MAX - v {
        es_bad = 1;
        return 0;
    }
    // Checked above: neither end passes 2^64 - 1.
    es_lo = wadd(lo, v);
    es_hi = wadd(hi, v);
    return 0;
}

@total fn es_side0(k: u64, x: u64, v: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    es_sy = SF_NONE;
    es_lo = 0;
    es_hi = T0_U64_MAX;
    if k == ES_K_NUM {
        es_lo = v;
        es_hi = v;
        return 0;
    }
    if k == ES_K_RES {
        es_lo = rlo;
        es_hi = rhi;
        es_sy = rs;
        return 0;
    }
    if x >= SYM_CAP {
        fail_at(1, 0);
    }
    if k == ES_K_OWORD {
        return 0;
    }
    if k == ES_K_WORD {
        // The word fact at p + K, p still its value on entry.
        if es_mon && sf_ver[x] == es_sver[x] && sf_loc[x] != 0 {
            let m = es_mfind(x, v);
            if m < ES_MC {
                let mv = es_msym(m, 0);
                es_lo = sf_vlo[mv];
                es_hi = sf_vhi[mv];
            }
        }
        return 0;
    }
    if k == ES_K_GLB {
        if sf_loc[x] != 0 {
            es_lo = sf_vlo[x];
            es_hi = sf_vhi[x];
            es_sy = x;
        } else {
            es_hi = sf_ghi(x);
        }
        return 0;
    }
    // A parameter or old(x): its entry state, live while x is unchanged.
    if sf_ver[x] == es_sver[x] && sf_loc[x] != 0 {
        es_lo = sf_vlo[x];
        es_hi = sf_vhi[x];
        es_sy = x;
    } else {
        es_lo = es_slo[x];
        es_hi = es_shi[x];
    }
    return 0;
}

// a op b for the sides' intervals and symbols (the same unchanged symbol
// on both sides is one value).
@total fn es_holds(op: u64, alo: u64, ahi: u64, la: u64, blo: u64, bhi: u64, lb: u64) -> u64 {
    if la != SF_NONE && la == lb {
        return op == P_EQEQ || op == P_LE || op == P_GE;
    }
    return sf_pre_holds(op, alo, ahi, la, blo, bhi, lb);
}

// A return on line (or the fall off the end) with its value in
// [rlo, rhi], rs its bare local or SF_NONE: every conjunct holds, else 130.
@total fn es_ret(line: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    if es_cur == 0 || sf_quiet || sf_infer {
        return 0;
    }
    let i = sf_cur;
    es_nret = sf_add64(es_nret, 1);
    let o = es_open(es_cur);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        let w = es_when(o, e);
        es_glo = rlo;
        es_ghi = rhi;
        let live = 1;
        if w != e {
            live = es_rguard(w + 1, e, i, rs);
            if live == 0 {
                es_nvac = sf_add64(es_nvac, 1);
            }
        }
        if live {
            es_rpart(line, o + 1, w, e, i, es_glo, es_ghi, rs);
        }
        o = es_cnext(e);
    }
    return 0;
}

// The when-condition a0..e of the walked function's clause at a return,
// the result in [es_glo, es_ghi] (rs its local): 0 when the return's facts
// disprove a conjunct (the clause holds vacuously); else 1, with the
// result narrowed by its conjuncts on result.
@total fn es_rguard(a0: u64, e: u64, i: u64, rs: u64) -> u64 {
    let a = a0;
    let it = 0;
    while a < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(a, e, i);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 1;
        }
        let op = es_op;
        let ak = es_ak;
        let bk = es_bk;
        let bx = es_bx;
        let bv = es_bv;
        let bn = es_bneg;
        es_bad = 0;
        es_side(ak, es_ax, es_av, es_aneg, es_glo, es_ghi, rs);
        let alo = es_lo;
        let ahi = es_hi;
        let la = es_sy;
        es_side(bk, bx, bv, bn, es_glo, es_ghi, rs);
        if es_bad == 0 {
            if es_holds(sf_negate(op), alo, ahi, la, es_lo, es_hi, es_sy) {
                return 0;
            }
            if ak == ES_K_RES && bk != ES_K_RES {
                if es_narrow(op, es_glo, es_ghi, es_lo, es_hi) == 0 {
                    return 0;
                }
                es_glo = es_lo;
                es_ghi = es_hi;
            } else if bk == ES_K_RES && ak != ES_K_RES {
                if es_narrow(es_flip(op), es_glo, es_ghi, alo, ahi) == 0 {
                    return 0;
                }
                es_glo = es_lo;
                es_ghi = es_hi;
            }
        }
        a = u + 1;
    }
    return 1;
}

// The conjuncts a0..w of the walked function's clause (o's when-condition
// w..e) at a return whose value is in [rlo, rhi]: each holds, else 130.
@total fn es_rpart(line: u64, a0: u64, w: u64, e: u64, i: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    let t = a0;
    let it = 0;
    while t < w && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, w, i);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 0;
        }
        let op = es_op;
        let bk = es_bk;
        let bx = es_bx;
        let bv = es_bv;
        let bn = es_bneg;
        es_bad = 0;
        es_side(es_ak, es_ax, es_av, es_aneg, rlo, rhi, rs);
        let alo = es_lo;
        let ahi = es_hi;
        let la = es_sy;
        es_side(bk, bx, bv, bn, rlo, rhi, rs);
        let ord = 0;
        if es_ak == ES_K_GLB && bk == ES_K_OLDG && es_ax == bx {
            ord = es_delta(bx, op, bv, bn);
        } else if es_ak == ES_K_OLDG && bk == ES_K_GLB && es_ax == bx {
            ord = es_delta(bx, es_flip(op), es_av, es_aneg);
        } else if ((es_ak == ES_K_WORD && bk == ES_K_OWORD) || (es_ak == ES_K_OWORD && bk == ES_K_WORD)) && es_ax == bx && es_av == bv {
            // The word still holds its entry value (es_mtag's tag).
            ord = (op == P_EQEQ || op == P_LE || op == P_GE) && es_munch(bx, bv);
        }
        if ord == 0 && (es_bad != 0 || es_holds(op, alo, ahi, la, es_lo, es_hi, es_sy) == 0) {
            es_fail130(line, t, u, w, e);
        }
        t = u + 1;
    }
    return 0;
}

// ---- call sites ----

// Before a call of n (sf_call_d, before its stores put tracked globals
// back to their range): the old(g) globals of n's clause as they are.
@total fn es_call_pre(n: u64, base: u64, na: u64) -> u64 {
    es_ncg = 0;
    es_now = 0;
    es_obase = base;
    es_ona = na;
    if n >= SYM_CAP {
        fail_at(1, 0);
    }
    if es_ens[n] == 0 || sf_fi[n] == 0 {
        return 0;
    }
    let j = sf_fn_of(n);
    let o = es_open(es_ens[n]);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        let w = es_when(o, e);
        if es_cpre(o + 1, w, j) == 0 {
            return 0;
        }
        if w != e && es_cpre(w + 1, e, j) == 0 {
            return 0;
        }
        o = es_cnext(e);
    }
    return 0;
}

// The old(g) globals of conjuncts a0..e of callee j's clause (0: malformed).
@total fn es_cpre(a0: u64, e: u64, j: u64) -> u64 {
    let t = a0;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, e, j);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 0;
        }
        if es_ak == ES_K_OLDG {
            es_cg_put(es_ax);
        }
        if es_bk == ES_K_OLDG {
            es_cg_put(es_bx);
        }
        if es_ak == ES_K_OWORD {
            es_ow_put(es_apk, es_av);
        }
        if es_bk == ES_K_OWORD {
            es_ow_put(es_bpk, es_bv);
        }
        t = u + 1;
    }
    return 1;
}

// old(u64at(p, k)) of a callee, p its parameter pk: the caller's word fact
// at the argument's base + K0 + k before the call, saved.
@total fn es_ow_put(pk: u64, k: u64) -> u64 {
    if es_mon == 0 || es_now >= ES_CG || pk >= es_ona || pk >= SF_ARGS || es_obase >= SF_ARGS {
        return 0;
    }
    let ix = es_obase + pk;
    if ix >= SF_ARGS || es_mshape(rg_at[ix]) == 0 {
        return 0;
    }
    let mk = es_mk;
    if mk > T0_U64_MAX - k {
        return 0;
    }
    let off = mk + k;
    let m = es_mfind(es_mb, off);
    if m >= ES_MC {
        return 0;
    }
    let i = es_now;
    es_owb[i] = es_mb;
    es_owk[i] = off;
    es_owlo[i] = sf_vlo[es_msym(m, 0)];
    es_owhi[i] = sf_vhi[es_msym(m, 0)];
    es_now = i + 1;
    return 0;
}

@total fn es_cg_put(g: u64) -> u64 {
    if g >= SYM_CAP || es_ncg >= ES_CG {
        return 0;
    }
    let k = es_ncg;
    es_cg[k] = g;
    if sf_loc[g] != 0 {
        es_clo[k] = sf_vlo[g];
        es_chi[k] = sf_vhi[g];
    } else {
        es_clo[k] = 0;
        es_chi[k] = sf_ghi(g);
    }
    es_ncg = k + 1;
    return 0;
}

// Whether callee j's clause keeps global g (a conjunct g == old(g)).
@total fn es_keeps(j: u64, g: u64) -> u64 {
    let s = sf_fs(j);
    if es_ens[s] == 0 {
        return 0;
    }
    let o = es_open(es_ens[s]);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        // A when-clause keeps g only where its condition holds.
        if es_when(o, e) == e {
            let t = o + 1;
            let it = 0;
            while t < e && it < MAX_TOK fuel MAX_TOK {
                it = it + 1;
                let u = es_conj(t, e, j);
                if u == SF_NONE || u >= MAX_TOK - 8 {
                    return 0;
                }
                if es_op == P_EQEQ && es_ax == g && es_bx == g && es_av == 0 && es_bv == 0 && ((es_ak == ES_K_GLB && es_bk == ES_K_OLDG) || (es_ak == ES_K_OLDG && es_bk == ES_K_GLB)) {
                    return 1;
                }
                t = u + 1;
            }
        }
        o = es_cnext(e);
    }
    return 0;
}

// A caller-side side of a callee's conjunct (the call's arguments, or an
// open when-clause's, es_src): es_lo, es_hi, es_sy; 0 when it is the result
// or a global (a target, not a value).
@total fn es_cside(k: u64, x: u64, pk: u64, v: u64, n: u64) -> u64 {
    let r = es_cside0(k, x, pk, v);
    if r != 0 && (k == ES_K_OLDP || k == ES_K_OLDG) {
        es_bad = 0;
        es_shift(v, n);
        if es_bad != 0 {
            return 0;
        }
    }
    return r;
}

@total fn es_cside0(k: u64, x: u64, pk: u64, v: u64) -> u64 {
    es_sy = SF_NONE;
    es_lo = 0;
    es_hi = T0_U64_MAX;
    if k == ES_K_NUM {
        es_lo = v;
        es_hi = v;
        return 1;
    }
    if k == ES_K_PAR || k == ES_K_OLDP {
        if pk >= ES_PA {
            return 1;
        }
        if es_src == 0 {
            if pk < es_lna {
                es_lo = es_lalo[pk];
                es_hi = es_lahi[pk];
                let a = es_las[pk];
                if a < SYM_CAP && sf_loc[a] != 0 {
                    es_sy = a;
                }
            }
            return 1;
        }
        let q = es_src - 1;
        if q >= ES_PN {
            fail_at(1, 0);
        }
        let ix = q * ES_PA + pk;
        if ix >= ES_PNA {
            fail_at(1, 0);
        }
        if pk < es_pna[q] {
            es_lo = es_palo[ix];
            es_hi = es_pahi[ix];
        }
        return 1;
    }
    if k == ES_K_OWORD {
        if es_src == 0 && pk < ES_PA && pk < es_lna && es_lab[pk] < SYM_CAP {
            let b = es_lab[pk];
            let lk = es_lak[pk];
            if lk > T0_U64_MAX - v {
                return 1;
            }
            let off = lk + v;
            let i = 0;
            while i < es_now && i < ES_CG fuel ES_CG {
                if es_owb[i] == b && es_owk[i] == off {
                    es_lo = es_owlo[i];
                    es_hi = es_owhi[i];
                    return 1;
                }
                i = i + 1;
            }
        }
        return 1;
    }
    if k == ES_K_OLDG {
        if es_src == 0 {
            let i = 0;
            while i < es_ncg fuel ES_CG {
                if es_cg[i] == x {
                    es_lo = es_clo[i];
                    es_hi = es_chi[i];
                    return 1;
                }
                i = i + 1;
            }
        } else {
            let q = es_src - 1;
            if q >= ES_PN {
                fail_at(1, 0);
            }
            let i = 0;
            while i < es_pnc[q] && i < ES_PV fuel ES_PV {
                let ix = q * ES_PV + i;
                if ix >= ES_PNV {
                    fail_at(1, 0);
                }
                if es_pcg[ix] == x {
                    es_lo = es_pclo[ix];
                    es_hi = es_pchi[ix];
                    return 1;
                }
                i = i + 1;
            }
        }
        if x < SYM_CAP {
            es_hi = sf_ghi(x);
        }
        return 1;
    }
    return 0;
}

// [lo, hi] narrowed by "value op [blo, bhi]": es_lo, es_hi; 0 when the
// result is empty (an infeasible path: left as it was).
@total fn es_narrow(op: u64, lo: u64, hi: u64, blo: u64, bhi: u64) -> u64 {
    let nlo = lo;
    let nhi = hi;
    if op == P_LT {
        if bhi == 0 {
            return 0;
        }
        nhi = sf_min(nhi, bhi - 1);
    } else if op == P_LE {
        nhi = sf_min(nhi, bhi);
    } else if op == P_GT {
        if blo == T0_U64_MAX {
            return 0;
        }
        nlo = sf_max(nlo, blo + 1);
    } else if op == P_GE {
        nlo = sf_max(nlo, blo);
    } else if op == P_EQEQ {
        nlo = sf_max(nlo, blo);
        nhi = sf_min(nhi, bhi);
    } else if op == P_NE && blo == bhi {
        if nlo == blo && nlo < T0_U64_MAX {
            nlo = nlo + 1;
        } else if nhi == blo && nhi > 0 {
            nhi = nhi - 1;
        }
    }
    if nlo > nhi {
        return 0;
    }
    es_lo = nlo;
    es_hi = nhi;
    return 1;
}

// op with its sides swapped (a op b is b op' a).
@total fn es_flip(op: u64) -> u64 {
    if op == P_LT {
        return P_GT;
    }
    if op == P_LE {
        return P_GE;
    }
    if op == P_GT {
        return P_LT;
    }
    if op == P_GE {
        return P_LE;
    }
    return op;
}

// Global g after a call is "g op [blo, bhi]" (bs: that side's local, for a
// relation).
@total fn es_glob(g: u64, op: u64, blo: u64, bhi: u64, bs: u64) -> u64 {
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    sf_gtrack(g);
    if es_narrow(op, sf_vlo[g], sf_vhi[g], blo, bhi) {
        sf_set(g, sf_loc[g], es_lo, es_hi);
    }
    if bs != SF_NONE && bs < SYM_CAP && sf_loc[bs] != 0 && bs != g {
        if op == P_LE || op == P_EQEQ {
            sf_rel_add(g, bs, 0);
        }
        if op == P_LT {
            sf_rel_add(g, bs, 1);
        }
        if op == P_GE || op == P_EQEQ {
            sf_rel_add(bs, g, 0);
        }
        if op == P_GT {
            sf_rel_add(bs, g, 1);
        }
    }
    return 0;
}

// After a call of function j (arguments at base, na of them), its value
// in sf_rlo / sf_rhi: the callee's clause narrows the value and the
// globals it names.
@total fn es_call_post(j: u64, base: u64, na: u64, at: u64) -> u64 {
    let s = sf_fs(j);
    es_lj = 0;
    if es_ens[s] == 0 {
        return 0;
    }
    if sf_quiet == 0 && sf_infer == 0 {
        es_ncall = sf_add64(es_ncall, 1);
    }
    // Clauses an earlier walk of this call left open on it are stale.
    if at >= 2 {
        let q = 0;
        while q < ES_PN fuel ES_PN {
            if es_pt[q] == at - 2 {
                es_pj[q] = 0;
            }
            q = q + 1;
        }
    }
    // The arguments, as the clause's terms read them.
    es_src = 0;
    es_lna = 0;
    let k = 0;
    while k < na && k < ES_PA fuel ES_PA {
        if base >= SF_ARGS {
            fail_at(1, 0);
        }
        let ix = base + k;
        if ix >= SF_ARGS {
            fail_at(1, 0);
        }
        es_lalo[k] = sf_asl[ix];
        es_lahi[k] = sf_ash[ix];
        es_las[k] = sf_ass[ix];
        es_lab[k] = SF_NONE;
        if es_mon && es_mshape(rg_at[ix]) {
            es_lab[k] = es_mb;
            es_lak[k] = es_mk;
        }
        k = k + 1;
        es_lna = k;
    }
    // The clauses without a condition, then each when-clause whose
    // condition the facts prove (under the result they narrowed); one they
    // leave open waits for es_let.
    let pass = 0;
    while pass < 2 fuel 2 {
        let o = es_open(es_ens[s]);
        let nc = 0;
        while o != SF_NONE && nc < ES_NC fuel ES_NC {
            nc = nc + 1;
            let e = sf_match(o);
            if e >= MAX_TOK - 8 || o >= e {
                fail_at(1, 0);
            }
            let w = es_when(o, e);
            if pass == 0 && w == e {
                es_cons(j, o + 1, w, 0);
            } else if pass == 1 && w != e {
                let g = es_cguard(j, w + 1, e, sf_rlo, sf_rhi, SF_NONE);
                if g == 2 {
                    es_cons(j, o + 1, w, 0);
                    es_was();
                } else if g == 1 {
                    if j >= SF_FN {
                        fail_at(1, 0);
                    }
                    es_lj = j + 1;
                    es_lseq = sf_ncall;
                    // Open on the call itself for "if f(..) op K" (es_cond).
                    if at >= 2 && at < MAX_TOK {
                        es_popen2(SF_NONE, at - 2, j, o, w);
                    }
                }
            }
            o = es_cnext(e);
        }
        pass = pass + 1;
    }
    return 0;
}

// A caller assumed a when-clause.
@total fn es_was() -> u64 {
    if sf_quiet == 0 && sf_infer == 0 {
        es_nwas = sf_add64(es_nwas, 1);
    }
    return 0;
}

// The conjuncts a0..w of callee j's clause hold after the call: they
// narrow its value (sf_rlo, sf_rhi) and the globals they name. q: 0 right
// after the call, else open clause q - 1 (es_src), whose globals count
// only while their versions are the ones after the call.
@total fn es_cons(j: u64, a0: u64, w: u64, q: u64) -> u64 {
    let t = a0;
    let it = 0;
    while t < w && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, w, j);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 0;
        }
        let op = es_op;
        let ak = es_ak;
        let ax = es_ax;
        let bk = es_bk;
        let bx = es_bx;
        let bv = es_bv;
        let bpk = es_bpk;
        let av = es_av;
        let apk = es_apk;
        let an = es_aneg;
        let bn = es_bneg;
        let bval = es_cside(bk, bx, bpk, bv, bn);
        let blo = es_lo;
        let bhi = es_hi;
        let bs = es_sy;
        let aval = es_cside(ak, ax, apk, av, an);
        if ak == ES_K_RES && bval {
            if es_narrow(op, sf_rlo, sf_rhi, blo, bhi) {
                sf_rlo = es_lo;
                sf_rhi = es_hi;
            }
        } else if bk == ES_K_RES && aval {
            if es_narrow(es_flip(op), sf_rlo, sf_rhi, es_lo, es_hi) {
                sf_rlo = es_lo;
                sf_rhi = es_hi;
            }
        } else if ak == ES_K_GLB && bval {
            if q == 0 || es_pver(q - 1, ax) {
                es_glob(ax, op, blo, bhi, bs);
            }
        } else if bk == ES_K_GLB && aval {
            if q == 0 || es_pver(q - 1, bx) {
                es_glob(bx, es_flip(op), es_lo, es_hi, es_sy);
            }
        } else if ak == ES_K_WORD && bval && q == 0 {
            es_mword(apk, av, op, blo, bhi);
        } else if bk == ES_K_WORD && aval && q == 0 {
            es_mword(bpk, bv, es_flip(op), es_lo, es_hi);
        }
        t = u + 1;
    }
    return 0;
}

// After a call: the callee's u64at(p, k) op [blo, bhi], p its parameter
// pk, whose argument was a local b plus K0: the word fact at b + K0 + k
// (kept by es_mcall, or [0, 2^64 - 1]) narrowed.
@total fn es_mword(pk: u64, k: u64, op: u64, blo: u64, bhi: u64) -> u64 {
    if es_mon == 0 || pk >= ES_PA || pk >= es_lna {
        return 0;
    }
    let b = es_lab[pk];
    let k0 = es_lak[pk];
    if b >= SYM_CAP || k0 > T0_U64_MAX - k {
        return 0;
    }
    let off = k0 + k;
    let lo = 0;
    let hi = T0_U64_MAX;
    let m = es_mfind(b, off);
    if m < ES_MC {
        let mv = es_msym(m, 0);
        lo = sf_vlo[mv];
        hi = sf_vhi[mv];
    }
    if es_narrow(op, lo, hi, blo, bhi) {
        es_mset(b, off, es_lo, es_hi);
        if sf_quiet == 0 && sf_infer == 0 {
            es_nwas2 = sf_add64(es_nwas2, 1);
        }
    }
    return 0;
}

// Callee j's when-condition a0..e for the call's arguments (es_src) and a
// result in [rlo, rhi] (rs its local): 2 when every conjunct holds, 0
// when one is disproved, else 1.
@total fn es_cguard(j: u64, a0: u64, e: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    let r = 2;
    let t = a0;
    let it = 0;
    while t < e && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, e, j);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            return 1;
        }
        let op = es_op;
        let bk = es_bk;
        let bx = es_bx;
        let bpk = es_bpk;
        let bv = es_bv;
        let bn = es_bneg;
        let aval = es_gside(es_ak, es_ax, es_apk, es_av, es_aneg, rlo, rhi, rs);
        let alo = es_lo;
        let ahi = es_hi;
        let la = es_sy;
        let bval = es_gside(bk, bx, bpk, bv, bn, rlo, rhi, rs);
        if aval == 0 || bval == 0 {
            r = 1;
        } else if es_holds(op, alo, ahi, la, es_lo, es_hi, es_sy) == 0 {
            if es_holds(sf_negate(op), alo, ahi, la, es_lo, es_hi, es_sy) {
                return 0;
            }
            r = 1;
        }
        t = u + 1;
    }
    return r;
}

// es_cside, with the result in [rlo, rhi] (rs its local).
@total fn es_gside(k: u64, x: u64, pk: u64, v: u64, n: u64, rlo: u64, rhi: u64, rs: u64) -> u64 {
    if k == ES_K_RES {
        es_lo = rlo;
        es_hi = rhi;
        es_sy = rs;
        return 1;
    }
    return es_cside(k, x, pk, v, n);
}

// Global g of open clause q still has the version it had after the call.
@total fn es_pver(q: u64, g: u64) -> u64 {
    if q >= ES_PN || g >= SYM_CAP {
        fail_at(1, 0);
    }
    let i = 0;
    while i < es_png[q] && i < ES_PV fuel ES_PV {
        let ix = q * ES_PV + i;
        if ix >= ES_PNV {
            fail_at(1, 0);
        }
        if es_pgs[ix] == g {
            return es_pgv[ix] == sf_ver[g] && sf_loc[g] == 3;
        }
        i = i + 1;
    }
    return 0;
}

// "let n = f(..);" or "n = f(..);" (s0 the call, semi its ";") right after
// es_call_post left some of f's when-clauses open: each becomes open on n,
// for es_narrowed. Any "let n = ..;" or "n = ..;": the scaled-relation
// facts (es_sc_let).
@total fn es_let(n: u64, s0: u64, semi: u64) -> u64 {
    es_sc_let(n, s0, semi);
    if es_lj == 0 || es_lseq != sf_ncall || n >= SYM_CAP {
        es_lj = 0;
        return 0;
    }
    let j = es_lj - 1;
    es_lj = 0;
    if s0 >= MAX_TOK - 2 || semi >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[s0] != TK_IDENT || !sf_isp(s0 + 1, P_LP) || sf_loc[n] == 0 {
        return 0;
    }
    let m = sf_match(s0 + 1);
    if m >= MAX_TOK - 1 || m + 1 != semi {
        return 0;
    }
    let f = sf_ts(s0);
    if !sf_user(f) || sf_fn_of(f) != j {
        return 0;
    }
    es_src = 0;
    let o = es_open(es_ens[f]);
    let nc = 0;
    while o != SF_NONE && nc < ES_NC fuel ES_NC {
        nc = nc + 1;
        let e = sf_match(o);
        if e >= MAX_TOK - 8 || o >= e {
            fail_at(1, 0);
        }
        let w = es_when(o, e);
        if w != e && es_cguard(j, w + 1, e, sf_vlo[n], sf_vhi[n], SF_NONE) == 1 {
            es_popen(n, j, o, w);
        }
        o = es_cnext(e);
    }
    return 0;
}

// Open callee j's when-clause o (its when w) on local n: the call's
// arguments and old(g) globals, and the globals C names (tracked from
// here) with their versions now.
@total fn es_popen(n: u64, j: u64, o: u64, w: u64) -> u64 {
    return es_popen2(n, SF_NONE, j, o, w);
}

// es_popen on local n, or (n SF_NONE) on the call whose name is token ct,
// its result now in [sf_rlo, sf_rhi] (es_cond).
@total fn es_popen2(n: u64, ct: u64, j: u64, o: u64, w: u64) -> u64 {
    if j >= SF_FN || (n >= SYM_CAP && n != SF_NONE) {
        fail_at(1, 0);
    }
    let q = es_pnext % ES_PN;
    es_pnext = sf_add64(es_pnext, 1);
    es_pseq[q] = es_pnext;
    es_pr[q] = n;
    es_prv[q] = 0;
    if n < SYM_CAP {
        es_prv[q] = sf_ver[n];
    }
    es_pt[q] = ct;
    es_prlo[q] = sf_rlo;
    es_prhi[q] = sf_rhi;
    es_pj[q] = j + 1;
    es_po[q] = o;
    let k = 0;
    while k < es_lna && k < ES_PA fuel ES_PA {
        let ix = q * ES_PA + k;
        if ix >= ES_PNA {
            fail_at(1, 0);
        }
        es_palo[ix] = es_lalo[k];
        es_pahi[ix] = es_lahi[k];
        k = k + 1;
    }
    es_pna[q] = k;
    k = 0;
    while k < es_ncg && k < ES_PV fuel ES_PV {
        let ix = q * ES_PV + k;
        if ix >= ES_PNV {
            fail_at(1, 0);
        }
        es_pcg[ix] = es_cg[k];
        es_pclo[ix] = es_clo[k];
        es_pchi[ix] = es_chi[k];
        k = k + 1;
    }
    es_pnc[q] = k;
    es_png[q] = 0;
    let t = o + 1;
    let it = 0;
    while t < w && it < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let u = es_conj(t, w, j);
        if u == SF_NONE || u >= MAX_TOK - 8 {
            es_pj[q] = 0;
            return 0;
        }
        if es_ak == ES_K_GLB {
            es_pglob(q, es_ax);
        }
        if es_bk == ES_K_GLB {
            es_pglob(q, es_bx);
        }
        t = u + 1;
    }
    es_npend = 1;
    return 0;
}

@total fn es_pglob(q: u64, g: u64) -> u64 {
    if q >= ES_PN || g >= SYM_CAP {
        fail_at(1, 0);
    }
    let ng = es_png[q];
    if ng >= ES_PV {
        return 0;
    }
    sf_gtrack(g);
    let ix = q * ES_PV + ng;
    if ix >= ES_PNV {
        fail_at(1, 0);
    }
    es_pgs[ix] = g;
    es_pgv[ix] = sf_ver[g];
    es_png[q] = ng + 1;
    return 0;
}

// sf_constrain narrowed local x: an open when-clause on x whose condition
// now holds (x and the call's globals unchanged since) is assumed.
@total fn es_narrowed(x: u64) -> u64 {
    if es_npend == 0 || x >= SYM_CAP {
        return 0;
    }
    if sf_loc[x] == 0 || sf_vlo[x] > sf_vhi[x] {
        return 0;
    }
    let q = 0;
    while q < ES_PN fuel ES_PN {
        let pj = es_pj[q];
        if pj != 0 && es_pr[q] == x && es_prv[q] == sf_ver[x] {
            let j = pj - 1;
            let o = es_po[q];
            let e = sf_match(o);
            if e >= MAX_TOK - 8 || o >= e {
                fail_at(1, 0);
            }
            let w = es_when(o, e);
            let src = es_src;
            es_src = q + 1;
            if w != e && es_cguard(j, w + 1, e, sf_vlo[x], sf_vhi[x], x) == 2 {
                let slo = sf_rlo;
                let shi = sf_rhi;
                sf_rlo = sf_vlo[x];
                sf_rhi = sf_vhi[x];
                es_cons(j, o + 1, w, q + 1);
                if sf_rlo <= sf_rhi && (sf_rlo != sf_vlo[x] || sf_rhi != sf_vhi[x]) {
                    sf_set(x, sf_loc[x], sf_rlo, sf_rhi);
                }
                sf_rlo = slo;
                sf_rhi = shi;
                es_was();
            }
            es_src = src;
        }
        q = q + 1;
    }
    return 0;
}

// sf_if assumed its condition cs..ce (pos) or its negation: an atom
// "f(..) op K" or "K op f(..)" (K a number or const) of a call whose
// when-clause es_call_post left open narrows that call's result, and a
// clause whose condition the narrowed result proves is assumed (its
// globals unchanged since the call). A condition with || (or, negated,
// with &&) gives nothing.
@total fn es_cond(cs: u64, ce: u64, pos: u64) -> u64 {
    if es_npend == 0 || ce >= MAX_TOK || cs >= ce {
        return 0;
    }
    let t = cs;
    let a = cs;
    let d = 0;
    while t < ce fuel MAX_TOK {
        if sf_isp(t, P_LP) || sf_isp(t, P_LS) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(t, P_RP) || sf_isp(t, P_RS) {
            if d == 0 {
                return 0;
            }
            d = d - 1;
        } else if d == 0 && sf_isp(t, P_OROR) {
            return 0;
        } else if d == 0 && sf_isp(t, P_ANDAND) {
            if pos == 0 {
                return 0;
            }
            es_catom(a, t, pos);
            a = t + 1;
        }
        t = t + 1;
    }
    return es_catom(a, ce, pos);
}

// One atom a..e of es_cond.
@total fn es_catom(a: u64, e: u64, pos: u64) -> u64 {
    if e >= MAX_TOK - 4 || a + 3 > e {
        return 0;
    }
    let ct = SF_NONE;
    let op = 0;
    let kt = SF_NONE;
    if tok_kind[a] == TK_IDENT && sf_isp(a + 1, P_LP) {
        let m = sf_match(a + 1);
        if m >= MAX_TOK - 4 || m + 3 != e || tok_kind[m + 1] != TK_P || !sf_cmp_op(tok_val[m + 1]) {
            return 0;
        }
        ct = a;
        op = tok_val[m + 1];
        kt = m + 2;
    } else if tok_kind[a + 1] == TK_P && sf_cmp_op(tok_val[a + 1]) && tok_kind[a + 2] == TK_IDENT && sf_isp(a + 3, P_LP) {
        let m = sf_match(a + 3);
        if m + 1 != e {
            return 0;
        }
        ct = a + 2;
        op = es_flip(tok_val[a + 1]);
        kt = a;
    } else {
        return 0;
    }
    let kv = 0;
    if tok_kind[kt] == TK_NUM {
        kv = tok_val[kt];
    } else if tok_kind[kt] == TK_IDENT && cn_def[sf_ts(kt)] {
        kv = cn_val[sf_ts(kt)];
    } else {
        return 0;
    }
    if pos == 0 {
        op = sf_negate(op);
    }
    // Every clause the latest walk of that call left open.
    // (es_call_post drops a call's older ones before it opens new ones.)
    let q = 0;
    while q < ES_PN fuel ES_PN {
        if es_pj[q] != 0 && es_pt[q] == ct {
            es_capply(q, op, kv);
        }
        q = q + 1;
    }
    return 0;
}

// Open clause q, its call's result op kv: assumed when that proves its
// condition.
@total fn es_capply(q: u64, op: u64, kv: u64) -> u64 {
    if q >= ES_PN {
        fail_at(1, 0);
    }
    if es_narrow(op, es_prlo[q], es_prhi[q], kv, kv) == 0 {
        return 0;
    }
    let lo = es_lo;
    let hi = es_hi;
    let pj = es_pj[q];
    if pj == 0 {
        return 0;
    }
    let j = pj - 1;
    let o = es_po[q];
    let e = sf_match(o);
    if e >= MAX_TOK - 8 || o >= e {
        fail_at(1, 0);
    }
    let w = es_when(o, e);
    let src = es_src;
    es_src = q + 1;
    if w != e && es_cguard(j, w + 1, e, lo, hi, SF_NONE) == 2 {
        let slo = sf_rlo;
        let shi = sf_rhi;
        sf_rlo = lo;
        sf_rhi = hi;
        es_cons(j, o + 1, w, q + 1);
        sf_rlo = slo;
        sf_rhi = shi;
        es_was();
    }
    es_src = src;
    return 0;
}

// ---- report ----

var es_txt: [u8; 256] = "ensures fns \0 returns \0 calls \0modifies fns \0 reached \0ensures when \0 vacuous \0 assumed \0modifies spans \0 read-only \0 calls kept \0ensures words \0 assumed \0";

@total fn es_rputw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 256 fuel 256 {
        if es_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 256 && es_txt[i] != 0 fuel 256 {
        put(es_txt[i]);
        i = i + 1;
    }
    return 0;
}

// tlc check0's lines for programs that use @ensures or @modifies.
@total fn es_report() -> u64 {
    if es_nfn != 0 {
        es_rputw(0);
        put_num(es_nfn);
        es_rputw(1);
        put_num(es_nret);
        es_rputw(2);
        put_num(es_ncall);
        put('\n');
    }
    if es_nwhen != 0 {
        es_rputw(5);
        put_num(es_nwhen);
        es_rputw(6);
        put_num(es_nvac);
        es_rputw(7);
        put_num(es_nwas);
        put('\n');
    }
    if es_nword != 0 {
        es_rputw(11);
        put_num(es_nword);
        es_rputw(12);
        put_num(es_nwas2);
        put('\n');
    }
    if es_nmod != 0 {
        es_rputw(3);
        put_num(es_nmod);
        es_rputw(4);
        put_num(es_nreach);
        put('\n');
    }
    if es_nspl != 0 || es_nspu != 0 || es_nkept != 0 {
        es_rputw(8);
        put_num(es_nspl);
        es_rputw(9);
        put_num(es_nspu);
        es_rputw(10);
        put_num(es_nkept);
        put('\n');
    }
    return 0;
}

// ---- scaled relations ----
// A fact (m + C) * K <= N (m and N plain locals, K a number or const from 1
// to ES_SC_KMAX, C 0 or 1) is kept beside safety.tl's relations as the entry
// m to N + ES_SC0 (C 0) or N + ES_SC1 (C 1) with K in sf_rls, which no a <= b
// query (sf_rel, sf_rel_max, sf_gd_rel, sf_fits) matches, named by the two
// locals' versions like the others. It comes from a condition atom the walk
// assumes, a @pre conjunct among them (es_sc_atom): "(m + C) * K <= N" or
// "m * K <= N" (also with <, or N on the left with >= or >, or the negation
// of the opposite comparison). The atom's + and * are checked, so where it
// held it held without wrapping. Then (es_sc_let):
//   "c = A & m;" (A one token or a parenthesized group) gives c <= m, while
//     m has such a fact (so a program without one walks as before);
//   "o = c * K0;" (or K0 * c) with c + d <= m known, K0 <= K and d + C >= 1
//     gives o + K <= N: o + K <= c * K + K = (c + 1) * K <= (m + C) * K <= N,
//     the relation sf_gd_call folds an inlined accessor's guard
//     "if i > n || n - i < W" with (i = o + C2, C2 + W <= K).
// A loop keeps c <= m at its head (es_lp_pre / es_lp_post around the head's
// havoc) when it held on entry, every assignment of c in the body is
// "c = A & m;" and the body does not assign m: each value c has at the head
// is the entry's or one of those. These relations rest on no region fact
// (es_rel_x marks them), so a fold they prove stands in a function whose
// region contracts some call did not prove (sf_pv_taint).
const ES_SC0 = SYM_CAP + SYM_CAP + SYM_CAP;
const ES_SC1 = ES_SC0 + SYM_CAP;
const ES_SC_KMAX = 4294967296;
const ES_LP = 64;          // es_lp_pre's stack (nested loops push above)
var es_scp: u64;    // es_sc_term: m's token, C and K
var es_scc: u64;
var es_sck: u64;
var es_scq: u64;    // es_sc_shape: N's token
var es_lpx: [u64; ES_LP];
var es_lpm: [u64; ES_LP];
var es_lpv: [u64; ES_LP];
var es_lpu: [u64; ES_LP];
@capacity(ES_LP, drop) var es_nlp: u64;

// (m + c) * k <= n with m and n plain locals (c 0 or 1).
@total fn es_sc_add(m: u64, n: u64, k: u64, c: u64) -> u64 {
    if m >= SYM_CAP || n >= SYM_CAP || k == 0 || k > ES_SC_KMAX {
        fail_at(1, 0);
    }
    if sf_nrl < SF_REL {
        let kind = ES_SC0;
        if c != 0 {
            kind = ES_SC1;
        }
        sf_rls[sf_nrl] = k;
        sf_rlg[sf_nrl] = 0;
        sf_rla[sf_nrl] = m;
        sf_rlb[sf_nrl] = n + kind;
        sf_rlva[sf_nrl] = sf_ver[m];
        sf_rlvb[sf_nrl] = sf_ver[n];
        sf_nrl = sf_nrl + 1;
    }
    return 0;
}

// The largest K of a live fact (m + C) * K <= n with C >= c (0: none).
@total fn es_sc_k(m: u64, n: u64, c: u64) -> u64 {
    if m >= SYM_CAP || n >= SYM_CAP {
        fail_at(1, 0);
    }
    let best = 0;
    let i = 0;
    while i < sf_nrl fuel SF_REL {
        let b = sf_rlb[i];
        if sf_rla[i] == m && (b == n + ES_SC1 || (c == 0 && b == n + ES_SC0)) && sf_rlva[i] == sf_ver[m] && sf_rlvb[i] == sf_ver[n] && sf_rls[i] > best {
            best = sf_rls[i];
        }
        i = i + 1;
    }
    return best;
}

// a + d <= b (sf_rel_d), marked (sf_rlg 2) when x: it rests on no region
// fact, only on conditions the code evaluated and on what it computed, so
// sf_gd_call's fold keeps it in a function whose region facts sf_pv_taint
// marks, as it keeps a guard's relation (sf_rlg 1).
@total fn es_rel_x(a: u64, b: u64, d: u64, x: u64) -> u64 {
    let m = sf_nrl;
    sf_rel_d(a, b, d);
    if x != 0 && m < SF_REL && sf_nrl == m + 1 {
        sf_rlg[m] = 2;
    }
    return 0;
}

// Whether a marked x <= m (es_rel_x) is live.
@total fn es_rel_xm(x: u64, m: u64) -> u64 {
    if x >= SYM_CAP || m >= SYM_CAP {
        fail_at(1, 0);
    }
    let i = 0;
    while i < sf_nrl fuel SF_REL {
        if sf_rla[i] == x && sf_rlb[i] == m && sf_rlg[i] == 2 && sf_rlva[i] == sf_ver[x] && sf_rlvb[i] == sf_ver[m] {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether m has a live scaled fact.
@total fn es_sc_any(m: u64) -> u64 {
    if m >= SYM_CAP {
        fail_at(1, 0);
    }
    let i = 0;
    while i < sf_nrl fuel SF_REL {
        let b = sf_rlb[i];
        if sf_rla[i] == m && b >= ES_SC0 && b < ES_SC1 + SYM_CAP && sf_rlva[i] == sf_ver[m] {
            let n = b - ES_SC0;
            if n >= SYM_CAP {
                n = n - SYM_CAP;
            }
            if n < SYM_CAP && sf_rlvb[i] == sf_ver[n] {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// Tokens from t as "( m + C ) * K" (7) or "m * K" (3), m a name and C, K
// numbers or consts (K 1 to ES_SC_KMAX): their count, with m's token, C and
// K in es_scp, es_scc and es_sck; else 0.
@total fn es_sc_term(t: u64) -> u64 {
    if t >= MAX_TOK - 8 {
        return 0;
    }
    if sf_isp(t, P_LP) && sf_tk(t + 1) == TK_IDENT && sf_isp(t + 2, P_PLUS) && sf_isp(t + 4, P_RP) && sf_isp(t + 5, P_STAR) && sf_gd_num(t + 3) {
        let c = sf_gdv;
        if c <= ES_SC_KMAX && sf_gd_num(t + 6) && sf_gdv != 0 && sf_gdv <= ES_SC_KMAX {
            es_scp = t + 1;
            es_scc = c;
            es_sck = sf_gdv;
            return 7;
        }
        return 0;
    }
    if sf_tk(t) == TK_IDENT && sf_isp(t + 1, P_STAR) && sf_gd_num(t + 2) && sf_gdv != 0 && sf_gdv <= ES_SC_KMAX {
        es_scp = t;
        es_scc = 0;
        es_sck = sf_gdv;
        return 3;
    }
    return 0;
}

// Tokens s..e (e past the last) as "S op q" or "q op S", S a scaled term
// (es_sc_term) and q one token (es_scq): op as "S op q" reads, else 0.
@total fn es_sc_shape(s: u64, e: u64) -> u64 {
    if e >= MAX_TOK - 8 || s >= e || e - s < 5 || e - s > 9 {
        return 0;
    }
    let l = es_sc_term(s);
    if l != 0 && s + l + 2 == e && sf_tk(s + l) == TK_P && sf_cmp_op(sf_tv(s + l)) {
        es_scq = s + l + 1;
        return sf_tv(s + l);
    }
    if sf_tk(s + 1) == TK_P && sf_cmp_op(sf_tv(s + 1)) {
        l = es_sc_term(s + 2);
        if l != 0 && s + 2 + l == e {
            es_scq = s;
            return sf_flip(sf_tv(s + 1));
        }
    }
    return 0;
}

// The atom s..e assumed true (pos) or false: its scaled fact, if it is one.
@total fn es_sc_atom(s: u64, e: u64, pos: u64) -> u64 {
    let op = es_sc_shape(s, e);
    if op == 0 {
        return 0;
    }
    if pos == 0 {
        op = sf_negate(op);
    }
    if (op != P_LE && op != P_LT) || sf_tk(es_scq) != TK_IDENT {
        return 0;
    }
    let m = sf_ts(es_scp);
    let n = sf_ts(es_scq);
    if m == n || sf_loc[m] != 1 || sf_loc[n] != 1 {
        return 0;
    }
    es_sc_add(m, n, es_sck, es_scc != 0);
    return 0;
}

// Whether @pre's conjunct a..t is a scaled bound "S <= q" or "S < q" (or q
// on the left), m a parameter and q a parameter, number or const.
@total fn es_sc_pre_ok(a: u64, t: u64) -> u64 {
    let op = es_sc_shape(a, t);
    if op != P_LE && op != P_LT {
        return 0;
    }
    if sf_loc[sf_ts(es_scp)] == 0 {
        return 0;
    }
    let q = es_scq;
    if sf_tk(q) == TK_NUM {
        return 1;
    }
    return sf_tk(q) == TK_IDENT && (sf_loc[sf_ts(q)] != 0 || cn_def[sf_ts(q)]);
}

// Callee j's @pre conjunct a..t, a scaled bound, at the call whose arguments
// start at base: whether it holds, by the arguments' intervals (computed
// without wrapping) or the caller's scaled fact on its bare locals.
fn es_sc_pre(j: u64, a: u64, t: u64, base: u64, na: u64) -> u64 {
    let op = es_sc_shape(a, t);
    if op != P_LE && op != P_LT {
        return 0;
    }
    let qt = es_scq;
    let c = es_scc;
    let k = es_sck;
    if k == 0 || c > ES_SC_KMAX {
        return 0;
    }
    if sf_pre_term(j, es_scp, base, na) == 0 {
        return 0;
    }
    let phi = sf_rhi;
    let lp = sf_rsym;
    if sf_pre_term(j, qt, base, na) == 0 {
        return 0;
    }
    let qlo = sf_rlo;
    let lq = sf_rsym;
    if phi <= T0_U64_MAX - c {
        let v = phi + c;
        if v <= T0_U64_MAX / k {
            let w = v * k;
            if w < qlo || (op == P_LE && w == qlo) {
                return 1;
            }
        }
    }
    if op == P_LE && c <= 1 && lp < SYM_CAP && lq < SYM_CAP && lp != lq && sf_loc[lp] == 1 && sf_loc[lq] == 1 && es_sc_k(lp, lq, c) >= k {
        return 1;
    }
    return 0;
}

// Tokens s..e (e the ";") as "A & m", A one token or a parenthesized group:
// m's symbol, else SF_NONE.
@total fn es_and_m(s: u64, e: u64) -> u64 {
    if e >= MAX_TOK || s >= e || e < 3 {
        return SF_NONE;
    }
    let a = e - 3;
    if a < s || !sf_isp(a + 1, P_AMP) || sf_tk(a + 2) != TK_IDENT {
        return SF_NONE;
    }
    if !(a == s || (sf_isp(s, P_LP) && sf_match(s) == a)) {
        return SF_NONE;
    }
    return sf_ts(a + 2);
}

// "let n = .." or "n = .." (s the expression's first token, e its ";"),
// right after n took its value: the scaled-relation facts above.
@total fn es_sc_let(n: u64, s: u64, e: u64) -> u64 {
    if n >= SYM_CAP || e >= MAX_TOK || s >= e || sf_loc[n] != 1 {
        return 0;
    }
    let m = es_and_m(s, e);
    if m != SF_NONE {
        if m < SYM_CAP && m != n && sf_loc[m] == 1 && es_sc_any(m) {
            es_rel_x(n, m, 0, 1);
        }
        return 0;
    }
    if e - s != 3 || !sf_isp(s + 1, P_STAR) {
        return 0;
    }
    let ct = s + 2;
    let kt = s;
    if sf_tk(s) == TK_IDENT && !cn_def[sf_ts(s)] {
        ct = s;
        kt = s + 2;
    }
    if sf_tk(ct) != TK_IDENT || sf_gd_num(kt) == 0 || sf_gdv == 0 || sf_gdv > ES_SC_KMAX {
        return 0;
    }
    let k0 = sf_gdv;
    let c = sf_ts(ct);
    if c == n || sf_loc[c] != 1 {
        return 0;
    }
    // c itself as m (d 0)
    let q0 = 0;
    let lim = sf_nrl;
    while q0 < lim && q0 < SF_REL fuel SF_REL {
        let b0 = sf_rlb[q0];
        if sf_rla[q0] == c && b0 >= ES_SC1 && b0 < ES_SC1 + SYM_CAP && sf_rlva[q0] == sf_ver[c] && sf_rls[q0] >= k0 {
            let n0 = b0 - ES_SC1;
            if n0 < SYM_CAP && n0 != n && sf_rlvb[q0] == sf_ver[n0] {
                es_rel_x(n, n0, sf_rls[q0], 1);
            }
        }
        q0 = q0 + 1;
    }
    // c + d <= m, then (m + C) * K <= N with K >= k0 and d + C >= 1
    let i = 0;
    while i < lim && i < SF_REL fuel SF_REL {
        let mm = sf_rlb[i];
        if sf_rla[i] == c && mm < SYM_CAP && sf_rlva[i] == sf_ver[c] && sf_rlvb[i] == sf_ver[mm] {
            let d = sf_rls[i];
            let x = sf_rlg[i] != 0;
            let q = 0;
            while q < lim && q < SF_REL fuel SF_REL {
                let b = sf_rlb[q];
                if sf_rla[q] == mm && b >= ES_SC0 && b < ES_SC1 + SYM_CAP && sf_rlva[q] == sf_ver[mm] && sf_rls[q] >= k0 {
                    let nn = b - ES_SC0;
                    let cc = 0;
                    if nn >= SYM_CAP {
                        nn = nn - SYM_CAP;
                        cc = 1;
                    }
                    if nn < SYM_CAP && nn != n && sf_rlvb[q] == sf_ver[nn] && (cc != 0 || d >= 1) {
                        es_rel_x(n, nn, sf_rls[q], x);
                    }
                }
                q = q + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// Whether every assignment of x in tokens bs..be ("x = ..", "let x = ..")
// is "x = A & m;".
@total fn es_lp_all(x: u64, m: u64, bs: u64, be: u64) -> u64 {
    if be >= MAX_TOK - 2 || bs == 0 {
        return 0;
    }
    let t = bs;
    while t < be fuel MAX_TOK {
        if sf_tk(t) == TK_IDENT && sf_ts(t) == x && ((sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT)) || sf_iskw(t - 1, S_LET)) {
            if !sf_isp(t + 1, P_EQ) || es_lp_mask(t + 2, be) != m {
                return 0;
            }
        }
        t = t + 1;
    }
    return 1;
}

// The m of "A & m;" from token s (before be), else SF_NONE.
@total fn es_lp_mask(s: u64, be: u64) -> u64 {
    let e = s;
    while e < be && e < MAX_TOK && !sf_isp(e, P_SEMI) fuel MAX_TOK {
        e = e + 1;
    }
    if e >= be {
        return SF_NONE;
    }
    return es_and_m(s, e);
}

// On reaching a loop (sf_while_d), body bs..be: the relations x <= m live
// here that the body keeps (see above), pushed for es_lp_post after the
// head's havoc; the stack's height before them, for es_lp_post. The body's
// own loops, walked in between (sf_lw_fix_d), push and pop above them.
@total fn es_lp_pre(bs: u64, be: u64) -> u64 {
    let b = es_nlp;
    if be >= MAX_TOK - 2 || bs == 0 {
        return b;
    }
    let t = bs;
    while t < be && es_nlp < ES_LP fuel MAX_TOK {
        if sf_tk(t) == TK_IDENT && sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT) {
            let x = sf_ts(t);
            let m = es_lp_mask(t + 2, be);
            if x < SYM_CAP && m < SYM_CAP && m != x && sf_loc[x] == 1 && sf_loc[m] == 1 && es_rel_xm(x, m) && es_lp_all(x, m, bs, be) {
                let k = b;
                let dup = 0;
                while k < es_nlp && k < ES_LP fuel ES_LP {
                    if es_lpx[k] == x && es_lpm[k] == m {
                        dup = 1;
                    }
                    k = k + 1;
                }
                if dup == 0 && es_nlp < ES_LP {
                    es_lpx[es_nlp] = x;
                    es_lpm[es_nlp] = m;
                    es_lpv[es_nlp] = sf_ver[m];
                    es_lpu[es_nlp] = sf_ver[x];
                    es_nlp = es_nlp + 1;
                }
            }
        }
        t = t + 1;
    }
    return b;
}

// After the head's havoc: x <= m again for the entries es_lp_pre pushed
// above height b, where m kept its version; then they are popped.
@total fn es_lp_post(b: u64) -> u64 {
    let i = b;
    while i < es_nlp && i < ES_LP fuel ES_LP {
        let x = es_lpx[i];
        let m = es_lpm[i];
        if x >= SYM_CAP || m >= SYM_CAP {
            fail_at(1, 0);
        }
        if sf_ver[m] == es_lpv[i] && sf_ver[x] != es_lpu[i] {
            es_rel_x(x, m, 0, 1);
        }
        i = i + 1;
    }
    if b <= es_nlp {
        es_nlp = b;
    }
    return 0;
}

