// tl0c/tick.tl: queues with a byte budget, constant work per tick, and
// deadlines on blocking waits (docs/HILLCLIMB.md, "Implemented: tick").
//
// Queues. A fill counter's @capacity (tl0c/capck.tl) takes a third
// argument, the queue's byte budget (a literal or a const):
//
//     @capacity(N, policy, B) var q_n: u64;
//
// The policy is one of capck.tl's words or its aliases: full or reject
// (the inserting function is @must, its caller handles the full result),
// drop or drop_newest (the insert is shed), evict or drop_oldest (a ring
// that drops its oldest record), backpressure (as reject: the producer
// keeps the item and its caller sees the full result), fatal, trusted.
// The queue's static storage is inferred, not declared: every global
// array some code indexes with the counter itself (q[q_n] = ..), and every
// other global array of the counter's file whose length is a multiple of
// N (its per-slot tables), each array counted for one queue only. The
// bytes those arrays take must be at most B (220). Heap bytes the entries
// hold (a buffer of its own per entry) are counted by a byte counter,
//
//     @bytes(q_n) var q_used: u64;
//
// which the interval prover tracks like a @capacity counter whose bound is
// B less the static bytes, under q_n's policy: a store not proven to keep
// it within that room is 221 (capck.tl's 73 for a byte counter), an
// increment in a function that does not carry out the policy is 222 (its
// 74). @bytes that does not name a @capacity counter with a budget, or
// that sits beside @capacity, is 223.
//
// Constant work per tick. @tick(B) on a function that runs one turn of an
// event loop (a dispatcher, a stage root):
//
//     229  its instruction bound (tl0c/cost.tl, the constant one @insns
//          compares) is above B
//     230  it has no bound (a loop with only its fuel, recursion without a
//          proven depth, a call through a pointer without @jit)
//     226  a loop in a function it reaches (calls, not @event callees) takes
//          records out of a @capacity queue (its body or condition pops:
//          stores x = x - .. to the counter, itself or through a callee),
//          and the function is not @drain(Q): a drain until empty. A loop
//          that only reads a counter is a full sweep of a fixed table and
//          is accepted (its cost is the table's capacity, which 229
//          charges); a per-event walk of a buffer is charged events times
//          the buffer by the bound itself.
//     227  in a @drain(Q) function, such a loop whose proven trip bound
//          (safety.tl's real walks, cost.tl ic_trips) is above Q or
//          missing: the quota is the loop's own constant, the rest is
//          carried to the next tick
//
// Deadlines. @blocks(p) on a function that may block (a poll or epoll
// wait, a futex wait, a socket read, a join) names its timeout parameter p
// in milliseconds; @blocks with no argument blocks with no timeout at all.
//
//     228  a call of a @blocks(p) function whose argument for p is not
//          proven below QK_DMAX (2^31 ms: what poll and epoll take; -1, no
//          timeout, is 2^64 - 1), or a call of a @blocks function, in a
//          function that is neither @stage_root("reason") nor @blocks
//          itself passing its own timeout parameter on
//
// In a file that declares a @blocks or @stage_root function, a raw syscall6
// that may block is a wait too: poll (7) and epoll_wait (232) need a deadline in
// their timeout argument, a futex wait (202, FUTEX_WAIT or _BITSET) a
// timeout pointer that is not the literal 0, a wait4 (61) WNOHANG (228
// otherwise).
//
// @stage_root("reason") marks the functions allowed to wait without a
// deadline (a process's main loop that sleeps until work arrives). tlc
// check0 prints one "queue" line per @capacity counter, one "tick" line per
// root and one summary line when the program uses any of these
// attributes.

const QK_W0 = 57;                // attribute words (safety.tl sf_attrs): QK_W0 + 1 ..
const QK_WN = 6;
const QK_DMAX = 2147483648;      // a deadline is below 2^31 ms
const QK_QMAX = 4096;            // byte counters in a program
const QK_LIT = 64;               // qk_slots: a literal length that names a const capacity
const QK_TOK3 = 2097149;         // MAX_TOK - 3 (a guard bound check0 reads as a const)
var qk_words: [u8; 48] = "bytes tick drain blocks stage_root deadlines ";
var qk_txt: [u8; 224] = "queue \0 line \0 entries \0 policy \0 bytes \0 budget \0none\0tick \0 ins \0inf\0queues \0 budgeted \0 over \0 byte_counters \0 ticks \0 drains \0 blocks \0 stage_roots \0 waits \0";
var qk_pol: [u8; 72] = "? full fatal drop trusted evict backpressure ";

// Pending attributes while sf_attrs reads them.
var qk_pb: u64;                  // @bytes: the queue's symbol + 1
var qk_pqb: u64;                 // @capacity's budget + 1
var qk_pqs: u64;                 // or its const's symbol + 1
var qk_pt: u64;                  // @tick B + 1
var qk_pts: u64;
var qk_pd: u64;                  // @drain Q + 1
var qk_pds: u64;
var qk_pk: u64;                  // @blocks: 1, or its parameter's symbol + 2
var qk_ps: u64;                  // @stage_root
var qk_pdl: u64;                 // @deadlines; (a module attribute)
var qk_ndl: u64;                 // files with @deadlines;
var qk_any: u64;                 // the program uses one of them

// Per symbol.
var qk_vtok: [u64; SYM_CAP];     // a var's name token + 1
var qk_qb: [u64; SYM_CAP];       // a @capacity counter's budget + 1
var qk_qs: [u64; SYM_CAP];       // or its const's symbol + 1
var qk_bof: [u64; SYM_CAP];      // a @bytes counter's queue symbol + 1
var qk_aq: [u64; SYM_CAP];       // an array's queue symbol + 1
var qk_sb: [u64; SYM_CAP];       // a queue's static bytes
var qk_tk: [u64; SYM_CAP];       // @tick B + 1
var qk_tks: [u64; SYM_CAP];
var qk_dr: [u64; SYM_CAP];       // @drain Q + 1
var qk_drs: [u64; SYM_CAP];
var qk_bk: [u64; SYM_CAP];       // @blocks: 1, or its parameter's symbol + 2
var qk_sr: [u8; SYM_CAP];        // @stage_root
var qk_bl: [u64; QK_QMAX];       // the @bytes counters
// qk_bl's fill, stepped by sf_sadd behind its own full check rather than a
// @capacity counter: capck.tl names a callee's stores of the first 128
// counters one by one (cy_wa, cy_wb) and the rest by one bit (cy_wo), and a
// counter declared here moves tlc.tl's fx_nsw onto that bit.
var qk_nb: u64;
// Per function: the counters it takes records out of (x = x - ..),
// itself or through a callee: bit k of qk_ca (k < 64) or
// qk_cb for the counter cy_list[k]; qk_co past the 128th. qk_re: reached from a @tick root (its index + 1).
var qk_ca: [u64; SF_FN];
var qk_cb: [u64; SF_FN];
var qk_co: [u8; SF_FN];
var qk_re: [u64; SF_FN];
var qk_stk: [u64; SF_FN];
var qk_fw: [u8; MAX_FILES];       // a file that declares a wait (@blocks, @stage_root)
var qk_nq: u64;
var qk_nbud: u64;
var qk_nover: u64;
var qk_nt: u64;
var qk_nd: u64;
var qk_nbk: u64;
var qk_nsr: u64;
var qk_nw: u64;

@total fn qk_puts(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 224 fuel 224 {
        if qk_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 224 && qk_txt[i] != 0 fuel 224 {
        put(qk_txt[i]);
        i = i + 1;
    }
    return 0;
}

// Byte j of word table tb (0 qk_words, 1 qk_pol), 0 past its end.
@total fn qk_wc(tb: u64, j: u64) -> u64 {
    if tb == 0 {
        if j < 48 {
            return qk_words[j];
        }
        return 0;
    }
    if j < 72 {
        return qk_pol[j];
    }
    return 0;
}

// The word symbol s spells in table tb: its number from 1, or 0.
@total fn qk_word_in(s: u64, tb: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let n = sym_len[s];
    let st = sym_start[s];
    let i = 0;
    let w = 1;
    let ws = 0;
    while i < 72 fuel 72 {
        let c = qk_wc(tb, i);
        if c == 0 {
            return 0;
        }
        if c == ' ' {
            // ws is the word's start, at most i; w counts words, at most i + 1.
            if ws > i || w > 72 {
                fail_at(1, 0);
            }
            if i - ws == n {
                let k = 0;
                let q = st;
                let j = ws;
                while k < n && k < 72 && q < POOL_CAP && j < 72 fuel 72 {
                    if sym_pool[q] != qk_wc(tb, j) {
                        break;
                    }
                    k = k + 1;
                    q = q + 1;
                    j = j + 1;
                }
                if k == n {
                    return w;
                }
            }
            w = w + 1;
            ws = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// safety.tl sf_word_of found no word: one of ours, QK_W0 + k, or 0.
@total fn qk_word(s: u64) -> u64 {
    let w = qk_word_in(s, 0);
    if w == 0 || w > QK_WN {
        return 0;
    }
    return QK_W0 + w;
}

// capck.tl cy_word's policy: the aliases reject, drop_newest, drop_oldest
// (6, 7, 8) are full, drop and evict; backpressure (9) is policy 6.
@total fn qk_policy(p: u64) -> u64 {
    if p == 6 {
        return 1;
    }
    if p == 7 {
        return 3;
    }
    if p == 8 {
        return 5;
    }
    if p == 9 {
        return 6;
    }
    return p;
}

@total fn qk_reset_p() -> u64 {
    qk_pb = 0;
    qk_pqb = 0;
    qk_pqs = 0;
    qk_pt = 0;
    qk_pts = 0;
    qk_pd = 0;
    qk_pds = 0;
    qk_pk = 0;
    qk_ps = 0;
    qk_pdl = 0;
    return 0;
}

// sf_attrs, a module attribute: @deadlines; puts this file's raw waits
// under 228 (as a file with a @blocks or @stage_root function).
@total fn qk_module() -> u64 {
    if qk_pdl != 0 {
        let f = sf_file_of(tp);
        if f >= MAX_FILES {
            fail_at(1, 0);
        }
        if qk_fw[f] == 0 {
            qk_ndl = sf_sadd(qk_ndl, 1);
        }
        qk_fw[f] = 1;
    }
    qk_pdl = 0;
    return 0;
}

// A function attribute of ours is pending (they go before a fn only).
@total fn qk_fpending() -> u64 {
    return qk_pt != 0 || qk_pts != 0 || qk_pd != 0 || qk_pds != 0 || qk_pk != 0 || qk_ps != 0;
}

// An attribute's number: a const's name (resolved by qk_val once every
// const is known: qk_cs gets its symbol + 1) or an expression of literals
// (its value + 1 in qk_cv).
var qk_cv: u64;
var qk_cs: u64;
@total fn qk_num() -> u64 {
    qk_cv = 0;
    qk_cs = 0;
    let t = tp;
    if t >= T0_TOK1 {
        fail_at(1, 0);
    }
    if tok_kind[t] == TK_IDENT && (sf_isp(t + 1, P_COMMA) || sf_isp(t + 1, P_RP)) {
        let c = tok_val[t];
        if c >= SYM_CAP {
            fail_at(1, 0);
        }
        qk_cs = c + 1;
        tp = t + 1;
        return 0;
    }
    let v = ce_value(ce_expr(1));
    if v == T0_U64_MAX {
        t0_fail(60);
    }
    qk_cv = v + 1;
    return 0;
}

// The value an attribute's number names: (v + 1, const symbol + 1); a
// const not declared is 223 at line.
@total fn qk_val(v1: u64, cs: u64, line: u64) -> u64 {
    if cs != 0 {
        let c = cs - 1;
        if c >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[c] == 0 {
            fail_at(223, line);
        }
        return cn_val[c];
    }
    if v1 == 0 {
        fail_at(1, 0);
    }
    return v1 - 1;
}

// capck.tl cy_attr, after the policy: ", B".
@total fn qk_attr_qbytes() -> u64 {
    qk_num();
    qk_pqb = qk_cv;
    qk_pqs = qk_cs;
    qk_any = 1;
    return 0;
}

// A reason string in parentheses.
@total fn qk_reason() -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    if sf_tk(tp) != TK_STR {
        t0_fail(60);
    }
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = t + 1;
    want_p(P_RP);
    return 0;
}

// The identifier at tp, past it: its symbol.
@total fn qk_ident() -> u64 {
    if sf_tk(tp) != TK_IDENT {
        t0_fail(60);
    }
    let s = sf_tv(tp);
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = t + 1;
    return s;
}

// sf_attrs: our word k (1 bytes .. 5 stage_root), after the word.
@total fn qk_attr(k: u64) -> u64 {
    qk_any = 1;
    if k == 1 {
        // @bytes(q): the queue's counter, declared anywhere in the program.
        if eat_p(P_LP) == 0 {
            t0_fail(60);
        }
        let q = qk_ident();
        want_p(P_RP);
        if cy_pn != 0 {
            t0_fail(223);
        }
        if q >= T0_U64_MAX {
            fail_at(1, 0);
        }
        qk_pb = q + 1;
        // a @capacity counter to capck.tl: its bound and policy are set by
        // qk_resolve from the queue's (T0_U64_MAX marks it until then)
        cy_pn = T0_U64_MAX;
        cy_pp = 3;
        cy_ps = 0;
        return 0;
    }
    if k == 2 || k == 3 {
        if eat_p(P_LP) == 0 {
            t0_fail(60);
        }
        qk_num();
        want_p(P_RP);
        if k == 2 {
            qk_pt = qk_cv;
            qk_pts = qk_cs;
        } else {
            qk_pd = qk_cv;
            qk_pds = qk_cs;
        }
        return 0;
    }
    if k == 4 {
        qk_pk = 1;
        if eat_p(P_LP) {
            let p = qk_ident();
            want_p(P_RP);
            if p >= T0_U64_MAX - 1 {
                fail_at(1, 0);
            }
            qk_pk = p + 2;
        }
        return 0;
    }
    if k == 5 {
        qk_reason();
        qk_ps = 1;
        return 0;
    }
    if k == 6 {
        qk_pdl = 1;
        return 0;
    }
    t0_fail(60);
    return 0;
}

// sf_attr_var, before capck.tl cy_attr_var: var name's token, its
// @capacity budget, its @bytes.
@total fn qk_attr_var(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    let t = tp;
    if t == 0 || t > MAX_TOK {
        fail_at(1, 0);
    }
    qk_vtok[name] = t;
    if qk_pdl != 0 {
        t0_fail(60);
    }
    if qk_pb != 0 && cy_pn != T0_U64_MAX {
        // @capacity beside @bytes
        fail_at(223, tok_line[t - 1]);
    }
    if qk_pqb != 0 || qk_pqs != 0 {
        if cy_pn == 0 {
            fail_at(1, 0);
        }
        qk_qb[name] = qk_pqb;
        qk_qs[name] = qk_pqs;
    }
    if qk_pb != 0 {
        if qk_nb >= QK_QMAX {
            t0_fail(45);
        }
        qk_bof[name] = qk_pb;
        qk_bl[qk_nb] = name;
        qk_nb = sf_sadd(qk_nb, 1);
    }
    qk_pb = 0;
    qk_pqb = 0;
    qk_pqs = 0;
    return 0;
}

// sf_attr_fn: function name's @tick, @drain, @blocks, @stage_root.
@total fn qk_attr_fn(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    if qk_pdl != 0 {
        t0_fail(60);
    }
    qk_tk[name] = qk_pt;
    qk_tks[name] = qk_pts;
    qk_dr[name] = qk_pd;
    qk_drs[name] = qk_pds;
    qk_bk[name] = qk_pk;
    qk_sr[name] = qk_ps & 1;
    qk_reset_p();
    return 0;
}

// The length of global array g (0 for anything else).
@total fn qk_arr_len(g: u64) -> u64 {
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    if gv_def[g] == 0 {
        return 0;
    }
    let ty = gv_ty[g];
    if ty >= MAX_TY {
        fail_at(1, 0);
    }
    let k = ty_kind[ty];
    if k == TYK_ARR {
        return ty_b[ty];
    }
    if k == TYK_ARRN {
        let c = ty_b[ty];
        if c >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[c] == 0 {
            return 0;
        }
        return cn_val[c];
    }
    return 0;
}

// The bytes global array g takes (0 for anything else).
@total fn qk_arr_bytes(g: u64) -> u64 {
    let n = qk_arr_len(g);
    if n == 0 || g >= SYM_CAP {
        return 0;
    }
    let ty = gv_ty[g];
    if ty >= MAX_TY {
        fail_at(1, 0);
    }
    let e = ty_a[ty];
    if e >= MAX_TY {
        fail_at(1, 0);
    }
    let es = 8;
    if ty_kind[e] == TYK_U8 {
        es = 1;
    } else if ty_kind[e] != TYK_U64 {
        es = ty_size(e);
    }
    return sf_smul(es, n);
}

// Whether s is a queue counter (a @capacity counter that is no @bytes one).
@total fn qk_isq(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    return cy_n[s] != 0 && qk_bof[s] == 0;
}

// Whether global array g's length is written as queue counter q's
// capacity: its declaration "g: [T; L]" names the same const L as q's
// @capacity, or L is a literal equal to the capacity (at least QK_LIT when
// the capacity is a const: a short literal length is too common to tell).
@total fn qk_slots(g: u64, q: u64) -> u64 {
    if g >= SYM_CAP || q >= SYM_CAP {
        fail_at(1, 0);
    }
    let t = qk_vtok[g];
    if t == 0 || t >= QK_TOK3 - 3 {
        return 0;
    }
    if !sf_isp(t, P_COLON) || !sf_isp(t + 1, P_LS) || !sf_isp(t + 3, P_SEMI) || !sf_isp(t + 5, P_RS) {
        return 0;
    }
    let l = t + 4;
    let ns = cy_ns[q];
    let c = cy_n[q];
    if ns != 0 && tok_kind[l] == TK_IDENT {
        return tok_val[l] == ns - 1;
    }
    return c != 0 && tok_kind[l] == TK_NUM && tok_val[l] == c - 1 && (ns == 0 || c > QK_LIT);
}

// The arrays each queue owns (qk_aq), then its static bytes (qk_sb).
@total fn qk_storage() -> u64 {
    let n = t0_n_tok;
    if n > MAX_TOK {
        fail_at(1, 0);
    }
    // indexed by the counter itself: "g[q" (not a call q(..))
    let t = 1;
    while t < n && t < QK_TOK3 fuel MAX_TOK {
        if t + 3 < n && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LS) && tok_kind[t + 2] == TK_IDENT && !sf_isp(t + 3, P_LP) && !sf_isp(t - 1, P_DOT) {
            let g = tok_val[t];
            let q = tok_val[t + 2];
            if g >= SYM_CAP || q >= SYM_CAP {
                fail_at(1, 0);
            }
            if qk_aq[g] == 0 && qk_isq(q) && qk_arr_len(g) != 0 {
                qk_aq[g] = q + 1;
            }
        }
        t = t + 1;
    }
    // the per-slot tables: an array of the counter's own file whose length
    // is the counter's capacity, written as the same const (or the same
    // literal when the capacity is one), for the first such queue
    let g = 0;
    while g < SYM_CAP fuel SYM_CAP {
        if qk_aq[g] == 0 && qk_vtok[g] != 0 && qk_arr_len(g) != 0 {
            let fg = sf_file_of(qk_vtok[g]);
            let i = 0;
            while i < cy_nv && i < CY_MAX && qk_aq[g] == 0 fuel CY_MAX {
                let q = cy_list[i];
                if q >= SYM_CAP {
                    fail_at(1, 0);
                }
                if qk_isq(q) && qk_vtok[q] != 0 && qk_slots(g, q) && sf_file_of(qk_vtok[q]) == fg {
                    qk_aq[g] = q + 1;
                }
                i = i + 1;
            }
        }
        g = g + 1;
    }
    let ga = 0;
    while ga < SYM_CAP fuel SYM_CAP {
        let a = qk_aq[ga];
        if a != 0 {
            let q = a - 1;
            if q >= SYM_CAP {
                fail_at(1, 0);
            }
            qk_sb[q] = sf_sadd(qk_sb[q], qk_arr_bytes(ga));
        }
        ga = ga + 1;
    }
    return 0;
}

// capck.tl cy_check, once every @capacity bound is resolved: each queue's
// storage against its budget (220), then each @bytes counter's bound and
// policy (223 when it names no budgeted queue).
@total fn qk_resolve() -> u64 {
    if qk_any == 0 {
        return 0;
    }
    qk_storage();
    let i = 0;
    while i < cy_nv && i < CY_MAX fuel CY_MAX {
        let q = cy_list[i];
        if q >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_isq(q) && (qk_qb[q] != 0 || qk_qs[q] != 0) {
            let b = qk_val(qk_qb[q], qk_qs[q], cy_line[q]);
            if qk_sb[q] > b {
                sf_viol(220, cy_line[q]);
            }
        }
        i = i + 1;
    }
    let k = 0;
    while k < qk_nb && k < QK_QMAX fuel QK_QMAX {
        let c = qk_bl[k];
        if c >= SYM_CAP {
            fail_at(1, 0);
        }
        let a = qk_bof[c];
        if a == 0 {
            fail_at(1, 0);
        }
        let q = a - 1;
        if q >= SYM_CAP {
            fail_at(1, 0);
        }
        if !qk_isq(q) || (qk_qb[q] == 0 && qk_qs[q] == 0) || cy_n[q] == T0_U64_MAX {
            fail_at(223, cy_line[c]);
        }
        let b = qk_val(qk_qb[q], qk_qs[q], cy_line[q]);
        let r = 0;
        let sb = qk_sb[q];
        if b > sb {
            r = b - sb;
        }
        if r == T0_U64_MAX {
            r = r - 1;
        }
        cy_n[c] = r + 1;
        cy_pol[c] = cy_pol[q];
        k = k + 1;
    }
    return 0;
}

// Whether tokens j.. spell "a OP K - b" or "a + b OP K" (OP > or >=,
// a and b the symbol or number tokens given, K a const of value at most
// room), with nothing binding tighter before j.
@total fn qk_cmp_room(j: u64, xa: u64, xb: u64, room: u64) -> u64 {
    if j == 0 || j >= QK_TOK3 - 3 {
        return 0;
    }
    // an operand of the condition's top-level || (or the whole of it): an
    // && beside the comparison would make the guard conditional
    if !(sf_isp(j - 1, P_LP) || sf_isp(j - 1, P_OROR) || sf_iskw(j - 1, S_IF)) {
        return 0;
    }
    let k = 0;
    let z = 0;
    if qk_same(j, xa) && sf_isp(j + 1, P_PLUS) && qk_same(j + 2, xb) && (sf_isp(j + 3, P_GT) || sf_isp(j + 3, P_GE)) {
        k = j + 4;
        z = j + 5;
    } else if qk_same(j, xa) && (sf_isp(j + 1, P_GT) || sf_isp(j + 1, P_GE)) && sf_isp(j + 3, P_MINUS) && qk_same(j + 4, xb) {
        k = j + 2;
        z = j + 5;
    } else {
        return 0;
    }
    // and nothing after it but the end of the condition or another ||
    if !(sf_isp(z, P_OROR) || sf_isp(z, P_RP) || sf_isp(z, P_LB)) {
        return 0;
    }
    if k + 1 >= MAX_TOK || tok_kind[k] != TK_IDENT {
        return 0;
    }
    let c = tok_val[k];
    if c >= SYM_CAP {
        fail_at(1, 0);
    }
    return cn_def[c] != 0 && cn_val[c] <= room;
}

// Whether token j and token e are the same symbol or the same number.
@total fn qk_same(j: u64, e: u64) -> u64 {
    if j >= MAX_TOK || e >= MAX_TOK {
        return 0;
    }
    let k = tok_kind[j];
    return (k == TK_IDENT || k == TK_NUM) && k == tok_kind[e] && tok_val[j] == tok_val[e];
}

// A @bytes counter's store "x = .." at token t in the function being
// walked (hi: the most the store's value may be, c - 1: x's room): an
// increment "x = x + e;" (e one name or number) needs a guard before it, an
// if whose condition holds x + e > K, x > K - e or e > K - x (or >=) for a
// const K of at most the room and whose block returns; any other store
// needs the interval prover's bound, as capck.tl's 73.
@total fn qk_bstore(x: u64, t: u64, hi: u64, c: u64) -> u64 {
    if t >= QK_TOK3 - 2 || c == 0 {
        fail_at(1, 0);
    }
    if !(tok_kind[t + 2] == TK_IDENT && tok_val[t + 2] == x && sf_isp(t + 3, P_PLUS) && sf_isp(t + 5, P_SEMI)) {
        return hi <= c - 1;
    }
    let e = t + 4;
    let i = sf_cur;
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let room = c - 1;
    let j = sf_bs[i];
    while j < t && j < QK_TOK3 fuel MAX_TOK {
        if sf_iskw(j, S_IF) {
            // the condition runs to the "{" outside its parentheses
            let ce = j + 1;
            let d = 0;
            let ok = 0;
            while ce < t && ce < QK_TOK3 fuel MAX_TOK {
                if sf_isp(ce, P_LP) {
                    if d >= MAX_TOK {
                        fail_at(1, 0);
                    }
                    d = d + 1;
                } else if sf_isp(ce, P_RP) && d > 0 {
                    d = d - 1;
                } else if d == 0 && sf_isp(ce, P_LB) {
                    break;
                }
                if qk_cmp_room(ce, t, e, room) || qk_cmp_room(ce, e, t, room) {
                    ok = 1;
                }
                ce = ce + 1;
            }
            if ok && ce < t && sf_isp(ce, P_LB) {
                let be = sf_match(ce);
                let k = ce;
                while k < be && k < MAX_TOK fuel MAX_TOK {
                    if sf_iskw(k, S_RETURN) {
                        return 1;
                    }
                    k = k + 1;
                }
            }
        }
        j = j + 1;
    }
    return 0;
}

// capck.tl cy_store's codes for counter x: 73 and 74, or 221 and 222 for
// a @bytes counter.
@total fn qk_code(x: u64, c: u64) -> u64 {
    if x >= SYM_CAP {
        fail_at(1, 0);
    }
    if qk_bof[x] == 0 {
        return c;
    }
    if c == 73 {
        return 221;
    }
    return 222;
}

// ---- @tick, @drain ----

// Whether token t takes records out of a queue counter x: a pop or an
// eviction "x = x - ..": the counter's symbol + 1, or 0 (an insert, a
// reset "x = 0" or any other store is not a take).
@total fn qk_take_at(t: u64) -> u64 {
    if t == 0 || t >= QK_TOK3 {
        return 0;
    }
    if tok_kind[t] != TK_IDENT || !sf_isp(t + 1, P_EQ) || sf_isp(t - 1, P_DOT) {
        return 0;
    }
    let x = tok_val[t];
    if x >= SYM_CAP {
        fail_at(1, 0);
    }
    if !qk_isq(x) {
        return 0;
    }
    if tok_kind[t + 2] == TK_IDENT && tok_val[t + 2] == x && sf_isp(t + 3, P_MINUS) {
        return x + 1;
    }
    return 0;
}

// Set counter x's bit in function i's mask (qk_ca, qk_cb, qk_co).
@total fn qk_setbit(i: u64, x: u64) -> u64 {
    if i >= SF_FN || x >= SYM_CAP {
        fail_at(1, 0);
    }
    let ix = cy_ix[x];
    if ix == 0 {
        return 0;
    }
    let k = ix - 1;
    if k < 64 {
        qk_ca[i] = qk_ca[i] | (1 << k);
    } else if k < 128 {
        qk_cb[i] = qk_cb[i] | (1 << (k - 64));
    } else {
        qk_co[i] = 1;
    }
    return 0;
}

// Whether tokens b..e take records out of a queue: a store qk_take_at, or
// a call of a function that does. A call through a pointer is not
// followed: the node's run generated code (crypto JIT pages, @jit), which
// touches no tl0 global.
@total fn qk_takes(b: u64, e: u64) -> u64 {
    let t = b;
    while t < e && t < T0_TOK1 fuel MAX_TOK {
        if qk_take_at(t) != 0 {
            return 1;
        }
        if t > 0 && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && !sf_isp(t - 1, P_DOT) {
            let v = tok_val[t];
            if v >= SYM_CAP {
                fail_at(1, 0);
            }
            let fi = sf_fi[v];
            if fi > SF_FN {
                fail_at(1, 0);
            }
            if fi != 0 {
                let j = fi - 1;
                if qk_ca[j] != 0 || qk_cb[j] != 0 || qk_co[j] != 0 {
                    return 1;
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// The counters each function takes records out of, along the call graph.
@total fn qk_masks() -> u64 {
    let i = 0;
    while i < n_fl && i < SF_FN && i < MAX_FN fuel SF_FN {
        let b = sf_bs[i];
        let e = sf_be[i];
        let t = b;
        while t < e && t < T0_TOK1 fuel MAX_TOK {
            let x = qk_take_at(t);
            if x != 0 {
                qk_setbit(i, x - 1);
            }
            t = t + 1;
        }
        i = i + 1;
    }
    let more = 1;
    let r = 0;
    while more && r < SF_FN fuel SF_FN {
        r = r + 1;
        more = 0;
        let ib = 0;
        while ib < n_fl && ib < SF_FN fuel SF_FN {
            let en = sf_en[ib];
            let ef = sf_ef[ib];
            if en > SF_MAXE || ef > SF_MAXE {
                fail_at(1, 0);
            }
            let e = 0;
            while e < en fuel SF_MAXE {
                let x = ef + e;
                if x >= SF_MAXE {
                    fail_at(1, 0);
                }
                let c = sf_edge[x];
                if c >= SF_FN {
                    fail_at(1, 0);
                }
                let a = qk_ca[ib] | qk_ca[c];
                let b = qk_cb[ib] | qk_cb[c];
                let o = qk_co[ib] | qk_co[c];
                if a != qk_ca[ib] || b != qk_cb[ib] || o != qk_co[ib] {
                    qk_ca[ib] = a;
                    qk_cb[ib] = b;
                    qk_co[ib] = o;
                    more = 1;
                }
                e = e + 1;
            }
            ib = ib + 1;
        }
    }
    return 0;
}

// Mark the functions root r (an index) reaches, @event callees left out.
@total fn qk_reach(r: u64) -> u64 {
    if r >= SF_FN || r >= T0_U64_MAX {
        fail_at(1, 0);
    }
    if qk_re[r] != 0 {
        return 0;
    }
    qk_re[r] = r + 1;
    qk_stk[0] = r;
    let sp = 1;
    let it = 0;
    while sp > 0 && it < SF_MAXE fuel SF_MAXE {
        it = it + 1;
        sp = sp - 1;
        if sp >= SF_FN {
            fail_at(1, 0);
        }
        let i = qk_stk[sp];
        if i >= SF_FN {
            fail_at(1, 0);
        }
        let en = sf_en[i];
        let ef = sf_ef[i];
        if en > SF_MAXE || ef > SF_MAXE {
            fail_at(1, 0);
        }
        let e = 0;
        while e < en fuel SF_MAXE {
            let x = ef + e;
            if x >= SF_MAXE {
                fail_at(1, 0);
            }
            let c = sf_edge[x];
            if c >= SF_FN || c >= MAX_FN {
                fail_at(1, 0);
            }
            let cs = fl_sym[c];
            if cs >= SYM_CAP {
                fail_at(1, 0);
            }
            if qk_re[c] == 0 && ic_evf[cs] == 0 {
                qk_re[c] = r + 1;
                if sp >= SF_FN {
                    fail_at(1, 0);
                }
                qk_stk[sp] = c;
                sp = sp + 1;
            }
            e = e + 1;
        }
    }
    return 0;
}

// The loops of function i (reached from a @tick root): 226 and 227.
fn qk_loops(i: u64) -> u64 {
    if i >= SF_FN || i >= MAX_FN {
        fail_at(1, 0);
    }
    let f = fl_sym[i];
    if f >= SYM_CAP {
        fail_at(1, 0);
    }
    let b = sf_bs[i];
    let e = sf_be[i];
    let t = b;
    while t < e && t < T0_TOK1 fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_val[t] == S_WHILE {
            let cs = t + 1;
            // the body: from the first "{" after the condition (tl0 has
            // no braces inside an expression)
            let lb = cs;
            while lb < e && lb < MAX_TOK && !sf_isp(lb, P_LB) fuel MAX_TOK {
                lb = lb + 1;
            }
            let le = lb;
            if lb < e {
                le = sf_match(lb);
            }
            if qk_takes(cs, le) {
                if qk_dr[f] == 0 && qk_drs[f] == 0 {
                    sf_viol(226, tok_line[t]);
                } else {
                    let q = qk_val(qk_dr[f], qk_drs[f], tok_line[t]);
                    let n = ic_trips(cs);
                    if n == 0 || n >= IC_UNB || n - 1 > q {
                        sf_viol(227, tok_line[t]);
                    }
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// After gen_program and ic_check (build0 and check0): every @tick root's
// bound (229, 230), the loops of what it reaches (226, 227), and every
// call of a @blocks function (228).
fn qk_check() -> u64 {
    if qk_any == 0 {
        return 0;
    }
    let n = n_fl;
    if n > SF_FN || n > MAX_FN {
        fail_at(1, 0);
    }
    let roots = 0;
    let i = 0;
    while i < n fuel SF_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_tk[s] != 0 || qk_tks[s] != 0 {
            roots = 1;
        }
        if qk_dr[s] != 0 || qk_drs[s] != 0 {
            qk_nd = sf_sadd(qk_nd, 1);
        }
        if qk_bk[s] != 0 {
            qk_nbk = sf_sadd(qk_nbk, 1);
        }
        if qk_sr[s] != 0 {
            qk_nsr = sf_sadd(qk_nsr, 1);
        }
        if qk_bk[s] != 0 || qk_sr[s] != 0 {
            let fi = sf_file_of(fl_tok[i]);
            if fi >= MAX_FILES {
                fail_at(1, 0);
            }
            qk_fw[fi] = 1;
        }
        i = i + 1;
    }
    // deadlines in a program that declares a wait (@blocks or @stage_root)
    if qk_nbk != 0 || qk_nsr != 0 || qk_ndl != 0 {
        qk_waits();
    }
    if roots == 0 {
        return 0;
    }
    ic_prep();
    qk_masks();
    // the loops of what each root reaches first (226, 227), then the roots'
    // bounds (229, 230)
    let ix = 0;
    while ix < n fuel SF_FN {
        let s = fl_sym[ix];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_tk[s] != 0 || qk_tks[s] != 0 {
            qk_reach(ix);
        }
        ix = ix + 1;
    }
    let iy = 0;
    while iy < n fuel SF_FN {
        if qk_re[iy] != 0 {
            qk_loops(iy);
        }
        iy = iy + 1;
    }
    let iz = 0;
    while iz < n fuel SF_FN {
        let s = fl_sym[iz];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_tk[s] != 0 || qk_tks[s] != 0 {
            qk_nt = sf_sadd(qk_nt, 1);
            let line = sf_fn_line(iz);
            let b = qk_val(qk_tk[s], qk_tks[s], line);
            let v = ic_bound(iz);
            if v >= SF_INF || v > b {
                let code = 229;
                if v >= SF_INF {
                    code = 230;
                }
                if sf_rep == 0 && sf_quiet == 0 && sf_infer == 0 {
                    let k0 = n_out;
                    ic_line(iz);
                    ic_fail(code, line, k0, n_out);
                }
                sf_viol(code, line);
            }
        }
        iz = iz + 1;
    }
    return 0;
}

// ---- @blocks, @stage_root ----

// The first token of argument k (from 0) of the call whose "(" is at t, or
// 0 when it has fewer.
@total fn qk_arg(t: u64, k: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    let e = sf_match(t);
    let a = t + 1;
    let n = 0;
    let d = 0;
    if a >= e {
        return 0;
    }
    let j = a;
    while j < e && j < MAX_TOK fuel MAX_TOK {
        if sf_isp(j, P_LP) || sf_isp(j, P_LS) || sf_isp(j, P_LB) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if (sf_isp(j, P_RP) || sf_isp(j, P_RS) || sf_isp(j, P_RB)) && d > 0 {
            d = d - 1;
        } else if d == 0 && sf_isp(j, P_COMMA) {
            if n == k {
                return a;
            }
            if n >= MAX_TOK {
                fail_at(1, 0);
            }
            n = n + 1;
            a = j + 1;
        }
        j = j + 1;
    }
    if n == k {
        return a;
    }
    return 0;
}

// The position (from 0) of parameter p in function f's list, or SF_NONE.
@total fn qk_pidx(f: u64, p: u64) -> u64 {
    if f >= SYM_CAP {
        fail_at(1, 0);
    }
    let fi = sf_fi[f];
    if fi == 0 || fi > SF_FN || fi > MAX_FN {
        return SF_NONE;
    }
    return ic_lin_pidx(ic_lin_ft(fi - 1), p);
}

// Whether the call of @blocks function g (k its qk_bk) whose name is at t,
// in function f, waits with a deadline or may wait without one.
@total fn qk_wait_ok(f: u64, g: u64, k: u64, t: u64) -> u64 {
    if f >= SYM_CAP || g >= SYM_CAP || t >= T0_TOK1 {
        fail_at(1, 0);
    }
    if qk_sr[f] != 0 {
        return 1;
    }
    if k < 2 {
        return 0;
    }
    let pi = qk_pidx(g, k - 2);
    if pi == SF_NONE {
        return 0;
    }
    return qk_dl(f, qk_arg(t + 1, pi));
}

// Whether argument token a (0: none) of a call in function f is a
// deadline: f's own @blocks parameter passed on to its callers, or a value
// the real walks proved below QK_DMAX.
@total fn qk_dl(f: u64, a: u64) -> u64 {
    if f >= SYM_CAP {
        fail_at(1, 0);
    }
    if a == 0 || a >= T0_TOK1 {
        return 0;
    }
    // its own @blocks parameter, passed on to its callers
    let fk = qk_bk[f];
    if fk >= 2 && tok_kind[a] == TK_IDENT && tok_val[a] == fk - 2 && (sf_isp(a + 1, P_COMMA) || sf_isp(a + 1, P_RP)) {
        return 1;
    }
    if fk >= 2 && qk_lowered(f, a, fk - 2) {
        return 1;
    }
    let h = ic_ahi[a];
    // 0: the call was never walked (a @legacy function): nothing to prove
    return h == 0 || (h < IC_UNB && h - 1 < QK_DMAX);
}

// Whether tokens x.. and y.. spell the same n tokens.
@total fn qk_eqs(x: u64, y: u64, n: u64) -> u64 {
    let k = 0;
    while k < n && k < 64 fuel 64 {
        if x + k >= MAX_TOK || y + k >= MAX_TOK || !qk_same_tok(x + k, y + k) {
            return 0;
        }
        k = k + 1;
    }
    return k == n;
}

@total fn qk_same_tok(j: u64, e: u64) -> u64 {
    if j >= MAX_TOK || e >= MAX_TOK {
        return 0;
    }
    return tok_kind[j] == tok_kind[e] && tok_val[j] == tok_val[e];
}

// Whether argument token a of a call in function f is a local v alone that
// only ever holds f's @blocks parameter p or less: every store to v is
// "let v = p;", "v = 0;" or the min idiom "if E < v { v = E;" (E up to 64
// tokens).
@total fn qk_lowered(f: u64, a: u64, p: u64) -> u64 {
    if f >= SYM_CAP || a >= T0_TOK1 {
        fail_at(1, 0);
    }
    if tok_kind[a] != TK_IDENT || !(sf_isp(a + 1, P_COMMA) || sf_isp(a + 1, P_RP)) {
        return 0;
    }
    let v = tok_val[a];
    let fi = sf_fi[f];
    if fi == 0 || fi > SF_FN {
        return 0;
    }
    let b = sf_bs[fi - 1];
    let e = sf_be[fi - 1];
    let init = 0;
    if b >= QK_TOK3 {
        return 0;
    }
    let t = b + 1;
    while t < e && t < QK_TOK3 fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_val[t] == v && sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT) {
            if sf_iskw(t - 1, S_LET) {
                if init != 0 || tok_kind[t + 2] != TK_IDENT || tok_val[t + 2] != p || !sf_isp(t + 3, P_SEMI) {
                    return 0;
                }
                init = 1;
            } else if !(tok_kind[t + 2] == TK_NUM && tok_val[t + 2] == 0 && sf_isp(t + 3, P_SEMI)) {
                // "if E < v { v = E;": E is t + 2 .. the ";", n tokens
                let n = 0;
                while t + 2 + n < e && t + 2 + n < MAX_TOK && n < 64 && !sf_isp(t + 2 + n, P_SEMI) fuel 64 {
                    n = n + 1;
                }
                // the if's condition starts at c: "E < v {" ends at t - 1
                if n == 0 || n >= 64 || t < 70 || !sf_isp(t - 1, P_LB) {
                    return 0;
                }
                let lt = t - 3;
                let c = lt - n;
                if !sf_iskw(c - 1, S_IF) || !qk_eqs(c, t + 2, n) || !sf_isp(lt, P_LT) || tok_kind[lt + 1] != TK_IDENT || tok_val[lt + 1] != v {
                    return 0;
                }
            }
        }
        t = t + 1;
    }
    return init;
}

// The value of argument token a when it is a literal or a const alone
// (followed by "," or ")"), + 1; 0 otherwise.
@total fn qk_lit(a: u64) -> u64 {
    if a == 0 || a >= T0_TOK1 {
        return 0;
    }
    if !(sf_isp(a + 1, P_COMMA) || sf_isp(a + 1, P_RP)) {
        return 0;
    }
    let v = T0_U64_MAX;
    if tok_kind[a] == TK_NUM {
        v = tok_val[a];
    } else if tok_kind[a] == TK_IDENT {
        let c = tok_val[a];
        if c >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[c] != 0 {
            v = cn_val[c];
        }
    }
    if v == T0_U64_MAX {
        return 0;
    }
    return v + 1;
}

// A raw syscall6 at token t (its "(" at t + 1) in function f that may
// block: poll (7) and epoll_wait (232) need a deadline in their timeout
// argument, a futex wait (202, op FUTEX_WAIT or FUTEX_WAIT_BITSET) a
// timeout pointer that is not the literal 0, a wait4 (61) WNOHANG in its
// options. 1 when it waits with a deadline or does not block; a syscall
// whose number or mode is not a literal or const is not read.
@total fn qk_sysok(f: u64, t: u64) -> u64 {
    if t >= T0_TOK1 {
        fail_at(1, 0);
    }
    let o = t + 1;
    let nr = qk_lit(qk_arg(o, 0));
    if nr == 0 {
        return 1;
    }
    let n = nr - 1;
    if n == 7 {
        return qk_dl(f, qk_arg(o, 3));
    }
    if n == 232 {
        return qk_dl(f, qk_arg(o, 4));
    }
    if n == 202 {
        let op = qk_lit(qk_arg(o, 2));
        if op == 0 {
            return 1;
        }
        let m = (op - 1) & 127;
        if m != 0 && m != 9 {
            return 1;
        }
        let ts = qk_lit(qk_arg(o, 4));
        return ts != 1;
    }
    if n == 61 {
        let op = qk_lit(qk_arg(o, 3));
        if op == 0 {
            return 1;
        }
        return ((op - 1) & 1) != 0;
    }
    return 1;
}

// 228 in every function: its calls of @blocks functions.
@total fn qk_waits() -> u64 {
    let i = 0;
    while i < n_fl && i < SF_FN && i < MAX_FN fuel SF_FN {
        let f = fl_sym[i];
        if f >= SYM_CAP {
            fail_at(1, 0);
        }
        let b = sf_bs[i];
        let e = sf_be[i];
        let fi = sf_file_of(fl_tok[i]);
        if fi >= MAX_FILES {
            fail_at(1, 0);
        }
        let raw = qk_fw[fi];
        let t = b;
        while t < e && t < T0_TOK1 fuel MAX_TOK {
            if t > 0 && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && !sf_isp(t - 1, P_DOT) {
                let g = tok_val[t];
                if g >= SYM_CAP {
                    fail_at(1, 0);
                }
                let k = qk_bk[g];
                if k != 0 {
                    qk_nw = sf_sadd(qk_nw, 1);
                    if qk_wait_ok(f, g, k, t) == 0 {
                        sf_viol(228, tok_line[t]);
                    }
                } else if g == S_SYSCALL6 && raw != 0 && qk_sr[f] == 0 && qk_sysok(f, t) == 0 {
                    qk_nw = sf_sadd(qk_nw, 1);
                    sf_viol(228, tok_line[t]);
                }
            }
            t = t + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- the report (tlc check0) ----

@total fn qk_put_pol(p: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < p && i < 72 fuel 72 {
        if qk_pol[i] == ' ' {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 72 && qk_pol[i] != ' ' && qk_pol[i] != 0 fuel 72 {
        put(qk_pol[i]);
        i = i + 1;
    }
    return 0;
}

fn qk_report() -> u64 {
    if qk_any == 0 {
        return 0;
    }
    let i = 0;
    while i < cy_nv && i < CY_MAX fuel CY_MAX {
        let q = cy_list[i];
        if q >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_isq(q) {
            qk_nq = sf_sadd(qk_nq, 1);
            qk_puts(0);
            sf_put_name(q);
            qk_puts(1);
            put_num(cy_line[q]);
            qk_puts(2);
            let c = cy_n[q];
            if c == 0 || c == T0_U64_MAX {
                fail_at(1, 0);
            }
            put_num(c - 1);
            qk_puts(3);
            qk_put_pol(cy_pol[q]);
            qk_puts(4);
            put_num(qk_sb[q]);
            qk_puts(5);
            if qk_qb[q] != 0 || qk_qs[q] != 0 {
                let b = qk_val(qk_qb[q], qk_qs[q], cy_line[q]);
                qk_nbud = sf_sadd(qk_nbud, 1);
                if qk_sb[q] > b {
                    qk_nover = sf_sadd(qk_nover, 1);
                }
                put_num(b);
            } else {
                qk_puts(6);
            }
            put('\n');
        }
        i = i + 1;
    }
    let n = n_fl;
    if n > SF_FN || n > MAX_FN {
        fail_at(1, 0);
    }
    let iw = 0;
    while iw < n fuel SF_FN {
        let s = fl_sym[iw];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if qk_tk[s] != 0 || qk_tks[s] != 0 {
            qk_puts(7);
            sf_put_name(s);
            qk_puts(1);
            put_num(sf_fn_line(iw));
            qk_puts(8);
            let v = ic_bound(iw);
            if v >= SF_INF {
                qk_puts(9);
            } else {
                put_num(v);
            }
            qk_puts(5);
            put_num(qk_val(qk_tk[s], qk_tks[s], sf_fn_line(iw)));
            put('\n');
        }
        iw = iw + 1;
    }
    qk_puts(10);
    put_num(qk_nq);
    qk_puts(11);
    put_num(qk_nbud);
    qk_puts(12);
    put_num(qk_nover);
    qk_puts(13);
    put_num(qk_nb);
    qk_puts(14);
    put_num(qk_nt);
    qk_puts(15);
    put_num(qk_nd);
    qk_puts(16);
    put_num(qk_nbk);
    qk_puts(17);
    put_num(qk_nsr);
    qk_puts(18);
    put_num(qk_nw);
    put('\n');
    flush();
    return 0;
}
@halts("the compiler: a bad program or a full table stops it with its error code");
