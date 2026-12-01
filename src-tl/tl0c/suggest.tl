// tl0c/suggest.tl: what the checker already proves, offered back as
// annotations (tlc check0 --suggest), and each function's proven facts as a
// certificate with each file's audit surface (tlc check0 --facts); for
// tl-ledger, each op's facts clause (tlc facts --suggest FILE). The rules,
// the counts on the node and what stays required: docs/HILLCLIMB.md,
// "Implemented: suggestions".
//
// Nothing here changes what the checker accepts or the code it emits: tlc
// check0 without a flag prints what it printed before, byte for byte, and a
// flag only adds lines after the report. Suggestions are warnings: they
// never change the exit code.
//
// --suggest: for each function that is not @trusted, one line per
// annotation it lacks and could carry,
//
//     suggest L fn NAME: ATTR
//
// with L the line of the program on stdin (scripts/suggest.sh maps it to
// FILE:LINE, and --apply inserts ATTR before the fn and checks again):
//
//     @total           inferred total (safety.tl sf_inf: a function of a
//                      @legacy file whose trap sites are all proven and that
//                      calls only checked functions; elsewhere every
//                      function is checked by default and @total is implied)
//     @span(p, N, .., return, R)
//                      region.tl's inferred requirements: parameter p needs
//                      N bytes mapped (rg_req, or its overflow need rg_ovf
//                      when larger: p + c is proven inside the span), every
//                      return has R (rg_ret); for a function with no @span
//     @pre(p <= K && ..)
//                      region.tl's overflow needs (rg_ovf: p + c must not
//                      carry, K = 2^64 - 1 - c) on parameters with no
//                      region requirement (a @span(p, N) discharges p's:
//                      a mapped region lies below 2^47); for a function
//                      with no @pre
//     @insns(N)        cost.tl's bound, when finite, for a function with no
//                      @insns and no @cost
//     @pure_in(G)      gens.tl's rules hold for G: quiet (no store, no I/O, no
//                      global write, nor in a callee), cannot reach G's
//                      ender, names only G's data, read list and scratch and
//                      globals nobody assigns (its quiet callees too), and
//                      names G's data or calls a @pure_in(G) function; never
//                      for a function it would memoise (every parameter
//                      staged at block or earlier), whose code would change
//     @stage(p: S, ..) S, earlier than dynamic, is the join over every call
//                      of the stage of p's argument (sg_estage: gens.tl's
//                      join, with unstaged values dynamic); for
//                      a function with no @stage and no @pure_in whose name
//                      is never a value, only in a program with a gen or a
//                      @stage
//
// then "suggest: total A span B pre C insns D pure_in E stage F".
//
// --facts: per function a certificate, one record per fact, each
// "cert NAME line L FACT HOW ..." with HOW how it holds (declared: written;
// default: checked because its file is; inferred: proven with nothing
// written; trusted; unchecked):
//
//     total declared|default|inferred|trusted|unchecked lines N traps T unproven U
//     span declared | span inferred(p, N, ..)
//     pre declared | pre inferred(p <= K && ..)
//     insns inferred N|inf [budget B] [cost_assumed C]
//     alloc inferred none|direct|reach
//     pure_in declared | pure_in inferred(G)
//     stage declared | stage inferred(p: S, ..)
//     rec inferred     (on a call cycle)
//     rests_on K lines T [a, b, c, d +M]
//                      the @trusted functions reachable from it (itself
//                      included) and their lines: the assumptions every
//                      record of the function rests on
//
// A fact with nothing declared or inferred has no record (no span record
// for a function with no region requirement). @ensures and @modifies are
// ensures.tl's and print nowhere here.
//
// then per file of the input "audit file K first NAME fns F trusted_fns TF
// trusted_lines TL unproven U surface S": the @trusted functions reachable
// from the file's functions, their lines, the unproven trap sites in its
// functions that are not @trusted, and S = TL + U, what an auditor reads
// beyond the certificates; and "audit: files K fns F surface S" over them.

const SG_SUGGEST = 1;
const SG_FACTS = 2;
const SG_TL = 704;
const SG_PCAP = 524288;      // SF_FN * RG_PMAX
const SG_TOP = 4;            // trusted names a certificate lists

var sg_txt: [u8; SG_TL] = "suggest \0 fn \0: \0@total\0@span(\0, \0)\0@pre(\0 <= \0 && \0@insns(\0@pure_in(\0@stage(\0return\0suggest: total \0 span \0 pre \0 insns \0 pure_in \0 stage \0\n\0cert \0 line \0 lines \0 total \0declared\0default\0inferred\0trusted\0unchecked\0 traps \0 unproven \0 span declared\0 span inferred(\0 pre declared\0 pre inferred(\0 insns \0inf\0 budget \0 cost_assumed \0 alloc \0none\0direct\0reach\0 pure_in declared\0 pure_in inferred(\0 stage declared\0 stage inferred(\0 rec\0 rests_on \0 fns \0 +\0audit file \0 first \0 fns \0 trusted_fns \0 trusted_lines \0 unproven \0 surface \0audit: files \0 op \0: facts\n\0suggest: ops \0const\0fork\0chain\0block\0tx\0dynamic\0 lines \0 insns inferred \0 alloc inferred \0 rec inferred\0";
var sg_flags: [u8; 24] = "--suggest\0--facts\0";

// The flag: 0 none, SG_SUGGEST, SG_FACTS.
var sg_mode: u64;
// Suggestions printed, per kind (total, span, pre, insns, pure_in, stage).
var sg_cnt: [u64; 8];
// Per function and parameter (fl_* x RG_PMAX): the join of the stages of
// its arguments over every call (0 no call, 1..5 const..tx, 7 unknown or
// dynamic somewhere), once sg_stage_prep ran (sg_psd).
var sg_ps: [u8; SG_PCAP];
var sg_psd: u64;
// Walks over the call graph: a stamp per function, the work stack. The
// stamp steps by sg_add, not as a @capacity counter: capck.tl names a
// callee's stores of the first 128 counters one by one (cy_wa, cy_wb) and
// the rest by one bit (cy_wo), and a counter declared here would move
// tlc.tl's fx_nsw onto that bit (fx_calg's window table then unproven).
var sg_seen: [u64; SF_FN];
var sg_stamp: u64;
var sg_stk: [u64; SF_FN];
// The last sg_reach: @trusted functions reached, their lines, the first
// SG_TOP of them, @cost callees reached, and allocation (1 in a start, 2
// only beyond).
var sg_rt: u64;
var sg_rl: u64;
var sg_rn: [u64; SG_TOP];
var sg_rc: u64;
var sg_ra: u64;
// Per function: sg_pure's answer + 1 once asked (0: not yet).
var sg_pg: [u8; SF_FN];
// Per function: its file (tl0c/scope.tl's index).
var sg_ff: [u64; SF_FN];

@total fn sg_w(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < SG_TL fuel SG_TL {
        if sg_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < SG_TL && sg_txt[i] != 0 fuel SG_TL {
        put(sg_txt[i]);
        i = i + 1;
    }
    return 0;
}

// The flag at a (NUL-terminated): SG_SUGGEST for --suggest, SG_FACTS for
// --facts, else 0.
@span(a, 16) fn sg_arg(a: u64) -> u64 {
    let f = 0;
    let o = 0;
    while f < 2 fuel 2 {
        let i = 0;
        let same = 1;
        while i < 12 && o + i < 24 fuel 12 {
            let c = sg_flags[o + i];
            if load8(a + i) != c {
                same = 0;
                break;
            }
            if c == 0 {
                break;
            }
            i = i + 1;
        }
        if same {
            return f + 1;
        }
        o = 10;
        f = f + 1;
    }
    return 0;
}

// Function i's lines, from its name to its closing brace.
@total fn sg_lines(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let l0 = sf_tl(fl_tok[i]);
    let l1 = sf_tl(sf_be[i]);
    if l1 < l0 {
        return 1;
    }
    let d = l1 - l0;
    if d >= MAX_SRC {
        return 1;
    }
    return d + 1;
}

@total fn sg_add(x: u64, n: u64) -> u64 {
    if x > T0_U64_MAX - n {
        return T0_U64_MAX;
    }
    return x + n;
}

@total fn sg_next() -> u64 {
    let s = sg_add(sg_stamp, 1);
    if s == T0_U64_MAX {
        fail_at(1, 0);
    }
    sg_stamp = s;
    return s;
}

// ---- what each annotation would say ----

// Function i's region requirements (@span pairs, the return's included).
fn sg_span_n(i: u64) -> u64 {
    let s = sf_fs(i);
    if i >= SF_FN {
        fail_at(1, 0);
    }
    if rg_spn[s] != 0 {
        return 0;
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = gn_params(i);
    let n = 0;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        if rg_req[x0 + k] != 0 {
            n = sg_add(n, 1);
        }
        k = k + 1;
    }
    if rg_ret[i] != 0 {
        n = sg_add(n, 1);
    }
    return n;
}

// "p, N, .., return, R" for function i.
fn sg_span_put(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = gn_params(i);
    let first = 1;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        let v = rg_req[x0 + k];
        if v != 0 {
            // p + c beside p's requirement: the span covers c too (a span
            // proves p + c for c up to its length; a @pre on an address
            // is not something a caller's interval proves)
            let o = rg_ovf[x0 + k];
            if o > v {
                v = o;
            }
            if first == 0 {
                sg_w(5);
            }
            first = 0;
            sf_put_name(gn_psym[k]);
            sg_w(5);
            put_num(v);
        }
        k = k + 1;
    }
    if rg_ret[i] != 0 {
        if first == 0 {
            sg_w(5);
        }
        sg_w(13);
        sg_w(5);
        put_num(rg_ret[i]);
    }
    return 0;
}

// Function i's overflow needs on its parameters.
fn sg_pre_n(i: u64) -> u64 {
    let s = sf_fs(i);
    if i >= SF_FN {
        fail_at(1, 0);
    }
    if (sf_attr[s] & SF_A_PRE) != 0 {
        return 0;
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = gn_params(i);
    let n = 0;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        if rg_ovf[x0 + k] != 0 && rg_req[x0 + k] == 0 {
            n = sg_add(n, 1);
        }
        k = k + 1;
    }
    return n;
}

// "p <= K && .." for function i.
fn sg_pre_put(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = gn_params(i);
    let first = 1;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        let v = rg_ovf[x0 + k];
        if v != 0 && rg_req[x0 + k] == 0 {
            if first == 0 {
                sg_w(9);
            }
            first = 0;
            sf_put_name(gn_psym[k]);
            sg_w(8);
            put_num(T0_U64_MAX - v);
        }
        k = k + 1;
    }
    return 0;
}

// Function i's bound from cost.tl + 1, 0 when it has none.
fn sg_ins(i: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    ic_need(i);
    let v = ic_ins[i];
    if v >= SF_INF {
        return 0;
    }
    return v + 1;
}

// Whether function i0 and the quiet functions it calls (not @pure_in ones,
// checked on their own) name only globals a pure function of generation g
// may read (gens.tl 153, as gn_reads walks it).
fn sg_reads_ok(i0: u64, g: u64) -> u64 {
    if i0 >= SF_FN {
        fail_at(1, 0);
    }
    let st = sg_next();
    sg_seen[i0] = st;
    sg_stk[0] = i0;
    let sp = 1;
    let it = 0;
    while it < SF_FN && sp > 0 && sp <= SF_FN fuel SF_FN {
        it = it + 1;
        sp = sp - 1;
        let i = sg_stk[sp];
        if i >= SF_FN {
            fail_at(1, 0);
        }
        let t = sf_bs[i];
        let be = sf_be[i];
        while t < be fuel MAX_TOK {
            if un_tk(t) == TK_IDENT && (t == 0 || un_tp(t - 1, P_DOT) == 0) {
                let c = un_tv(t);
                if c >= SYM_CAP {
                    fail_at(1, 0);
                }
                if un_tp(t + 1, P_LP) {
                    if sf_user(c) {
                        let cf = sf_fn_of(c);
                        if gn_fgen[c] == 0 && gn_q[cf] != 0 && sg_seen[cf] != st {
                            sg_seen[cf] = st;
                            if sp >= SF_FN {
                                fail_at(1, 0);
                            }
                            sg_stk[sp] = cf;
                            sp = sp + 1;
                        }
                    }
                } else if gv_def[c] && gn_isl_any(i, c) == 0 && gn_readable(c, g) == 0 {
                    return 0;
                }
            }
            t = t + 1;
        }
    }
    return 1;
}

// Whether function i could be @pure_in generation g as it is.
fn sg_pure_in(i: u64, g: u64) -> u64 {
    if i >= SF_FN || g >= GN_MAX {
        fail_at(1, 0);
    }
    let s = sf_fs(i);
    let bit = 1 << g;
    if (gn_rch[i] & bit) != 0 || (gn_grow[s] & bit) != 0 || (gn_prot[s] & bit) != 0 {
        return 0;
    }
    gn_marklocals(i);
    let uses = 0;
    let t = sf_bs[i];
    let be = sf_be[i];
    while t < be fuel MAX_TOK {
        if un_tk(t) == TK_IDENT && (t == 0 || un_tp(t - 1, P_DOT) == 0) {
            let c = un_tv(t);
            if c >= SYM_CAP {
                fail_at(1, 0);
            }
            if un_tp(t + 1, P_LP) {
                if c == S_STORE64 || c == S_STORE8 || gn_io(c) {
                    return 0;
                }
                if sf_user(c) {
                    if gn_fgen[c] == g + 1 {
                        uses = 1;
                    } else if gn_q[sf_fn_of(c)] == 0 || (gn_prot[c] & bit) != 0 {
                        return 0;
                    }
                }
            } else if gv_def[c] && gn_isl[c] == 0 {
                if gn_assign_eq(t) != 0 {
                    return 0;
                }
                if (gn_prot[c] & bit) != 0 {
                    uses = 1;
                }
            }
        }
        t = t + 1;
    }
    if uses == 0 {
        return 0;
    }
    return sg_reads_ok(i, g);
}

// The generation + 1 function i could be @pure_in (0: none), kept.
fn sg_pure(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let c = sg_pg[i];
    if c != 0 {
        return c - 1;
    }
    let g = sg_pure1(i);
    if g >= 255 {
        fail_at(1, 0);
    }
    sg_pg[i] = g + 1;
    return g;
}

fn sg_pure1(i: u64) -> u64 {
    if gn_n == 0 || i >= SF_FN {
        return 0;
    }
    let s = sf_fs(i);
    if gn_fgen[s] != 0 || (sf_attr[s] & SF_A_TRUSTED) != 0 || gn_q[i] == 0 || gn_is_ender(s) || gn_all_early(s) {
        return 0;
    }
    let g = 0;
    while g < gn_n && g < GN_MAX fuel GN_MAX {
        if sg_pure_in(i, g) {
            return g + 1;
        }
        g = g + 1;
    }
    return 0;
}

// The later of two stages: the join of the stage order (0 unknown, then
// 1 to 6), which gens.tl kept as gn_join before modes.tl took the stage
// flow.
@total fn sg_join(a: u64, b: u64) -> u64 {
    if a > b {
        return a;
    }
    return b;
}

// The stage of the expression tokens [a, b) for inference: as gn_estage,
// the latest stage of what it names, but a value nobody staged (a
// parameter or global with no @stage, a call with no declared result
// stage, a load) is dynamic (6) rather than unknown, so a join with it is
// dynamic: gens.tl lets unknown values go anywhere, while a suggested
// stage must hold for every value.
fn sg_estage(a: u64, b: u64) -> u64 {
    let st = 0;
    let t = a;
    let it = 0;
    while it < MAX_TOK && t < b && t < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let k = un_tk(t);
        if k == TK_NUM || k == TK_STR {
            st = sg_join(st, 1);
        } else if k == TK_IDENT && (t == 0 || un_tp(t - 1, P_DOT) == 0) {
            let s = un_tv(t);
            if s >= SYM_CAP {
                fail_at(1, 0);
            }
            if un_tp(t + 1, P_LP) {
                if sf_user(s) && gn_rst[s] != 0 {
                    st = sg_join(st, gn_rst[s]);
                } else {
                    st = 6;
                }
                t = sf_match(t + 1) + 1;
                continue;
            }
            if gn_isl[s] {
                st = sg_join(st, gn_ls[s]);
            } else if cn_def[s] {
                st = sg_join(st, 1);
            } else if gv_def[s] {
                let v = gn_vstage[s];
                if v == 0 {
                    v = 6;
                }
                st = sg_join(st, v);
            }
        }
        t = t + 1;
    }
    return st;
}

// Function i's locals' stages for inference: each parameter its declared
// stage or dynamic, each let the join over its assignments (sg_estage).
fn sg_locals(i: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let s = sf_fs(i);
    gn_marklocals(i);
    let np = gn_params(i);
    let b = gn_pstb[s];
    let k = 0;
    while k < np && k < 256 fuel 256 {
        if b != 0 {
            let y = gn_psym[k];
            let q = b - 1 + k;
            if y >= SYM_CAP || b > 1048576 || q >= 1048576 {
                fail_at(1, 0);
            }
            gn_ls[y] = gn_psv[q];
        }
        let y0 = gn_psym[k];
        if y0 >= SYM_CAP {
            fail_at(1, 0);
        }
        if gn_ls[y0] == 0 {
            gn_ls[y0] = 6;
        }
        k = k + 1;
    }
    let bs = sf_bs[i];
    let be = sf_be[i];
    let ch = 1;
    let round = 0;
    while ch && round < 16 fuel 16 {
        ch = 0;
        round = round + 1;
        let t = bs;
        while t < be fuel MAX_TOK {
            let n = SYM_CAP;
            let e0 = 0;
            let v = SYM_CAP;
            if un_tk(t) == TK_IDENT {
                v = un_tv(t);
                if v >= SYM_CAP {
                    fail_at(1, 0);
                }
            }
            if v == S_LET {
                n = un_tv(t + 1);
                let q = sf_find_p(t, P_EQ);
                if q >= MAX_TOK {
                    fail_at(1, 0);
                }
                e0 = q + 1;
            } else if v < SYM_CAP && gn_assign_eq(t) == t + 1 && gn_isl[v] {
                n = v;
                e0 = t + 2;
            }
            if n < SYM_CAP {
                let st = sg_estage(e0, gn_arg_end(e0, be));
                if st > 7 {
                    fail_at(1, 0);
                }
                if st > gn_ls[n] {
                    gn_ls[n] = st;
                    ch = 1;
                }
            }
            t = t + 1;
        }
    }
    return 0;
}

// Every call's argument stages, joined per callee parameter (sg_ps).
fn sg_stage_prep() -> u64 {
    if sg_psd != 0 {
        return 0;
    }
    sg_psd = 1;
    if gn_n == 0 && gn_nstaged == 0 {
        return 0;
    }
    let i = 0;
    while i < n_fl fuel MAX_FN {
        sg_locals(i);
        let t = sf_bs[i];
        let be = sf_be[i];
        while t < be fuel MAX_TOK {
            if un_tk(t) == TK_IDENT && (t == 0 || un_tp(t - 1, P_DOT) == 0) && un_tp(t + 1, P_LP) {
                let c = un_tv(t);
                if c >= SYM_CAP {
                    fail_at(1, 0);
                }
                if sf_user(c) {
                    let j = sf_fn_of(c);
                    let r = sf_match(t + 1);
                    let k = t + 2;
                    let a = 0;
                    while k < r && a < 4096 fuel 4096 {
                        let e = gn_arg_end(k, r);
                        if e >= MAX_TOK {
                            fail_at(1, 0);
                        }
                        if a < RG_PMAX {
                            let x = j * RG_PMAX + a;
                            let st = sg_estage(k, e);
                            if x >= SG_PCAP {
                                fail_at(1, 0);
                            }
                            if st == 0 || st >= 6 {
                                sg_ps[x] = 7;
                            } else if sg_ps[x] != 7 && st > sg_ps[x] {
                                sg_ps[x] = st;
                            }
                        }
                        k = e + 1;
                        a = a + 1;
                    }
                }
            }
            t = t + 1;
        }
        i = i + 1;
    }
    gn_locals_clear();
    return 0;
}

// Function i's parameters with an inferred stage, earlier than dynamic.
fn sg_stage_n(i: u64) -> u64 {
    if sg_psd == 0 || (gn_n == 0 && gn_nstaged == 0) || i >= SF_FN {
        return 0;
    }
    let s = sf_fs(i);
    // a function with @pure_in, written or suggested, is never staged
    // here: with every parameter early it would be memoised
    if gn_fstage[s] != 0 || gn_fgen[s] != 0 || (sf_attr[s] & SF_A_TRUSTED) != 0 || rg_addr[i] != 0 || sg_pure(i) != 0 {
        return 0;
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = fn_np[s];
    let n = 0;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        let v = sg_ps[x0 + k];
        if v != 0 && v < 6 {
            n = sg_add(n, 1);
        }
        k = k + 1;
    }
    return n;
}

// "p: S, .." for function i.
fn sg_stage_put(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let x0 = i * RG_PMAX;
    if x0 >= SG_PCAP - RG_PMAX {
        fail_at(1, 0);
    }
    let np = gn_params(i);
    let first = 1;
    let k = 0;
    while k < np && k < RG_PMAX fuel RG_PMAX {
        let v = sg_ps[x0 + k];
        if v != 0 && v < 6 {
            if first == 0 {
                sg_w(5);
            }
            first = 0;
            sf_put_name(gn_psym[k]);
            sg_w(2);
            sg_w(62 + v);
        }
        k = k + 1;
    }
    return 0;
}

// ---- tlc check0 --suggest ----

fn sg_head(i: u64, kind: u64) -> u64 {
    if kind >= 8 {
        fail_at(1, 0);
    }
    sg_cnt[kind] = sg_add(sg_cnt[kind], 1);
    sg_w(0);
    put_num(sf_fn_line(i));
    sg_w(1);
    sf_put_name(sf_fs(i));
    sg_w(2);
    return 0;
}

fn sg_suggest(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let s = sf_fs(i);
    let a = sf_attr[s];
    if (a & SF_A_TRUSTED) != 0 {
        return 0;
    }
    if sf_inf[i] == 1 && (a & SF_A_TOTAL) == 0 {
        sg_head(i, 0);
        sg_w(3);
        sg_w(20);
    }
    if sg_span_n(i) != 0 {
        sg_head(i, 1);
        sg_w(4);
        sg_span_put(i);
        sg_w(6);
        sg_w(20);
    }
    if sg_pre_n(i) != 0 {
        sg_head(i, 2);
        sg_w(7);
        sg_pre_put(i);
        sg_w(6);
        sg_w(20);
    }
    if ic_bud[s] == 0 && ic_cst[s] == 0 {
        let b = sg_ins(i);
        if b != 0 {
            sg_head(i, 3);
            sg_w(10);
            put_num(b - 1);
            sg_w(6);
            sg_w(20);
        }
    }
    let g = sg_pure(i);
    if g != 0 && g <= GN_MAX {
        sg_head(i, 4);
        sg_w(11);
        sf_put_name(gn_name[g - 1]);
        sg_w(6);
        sg_w(20);
    }
    if sg_stage_n(i) != 0 {
        sg_head(i, 5);
        sg_w(12);
        sg_stage_put(i);
        sg_w(6);
        sg_w(20);
    }
    return 0;
}

// ---- tlc check0 --facts ----

// Push function j for sg_reach when not yet seen with stamp st.
fn sg_push(j: u64, st: u64, sp: u64) -> u64 {
    if j >= SF_FN {
        fail_at(1, 0);
    }
    if sg_seen[j] == st {
        return sp;
    }
    sg_seen[j] = st;
    if sp >= SF_FN {
        fail_at(1, 0);
    }
    sg_stk[sp] = j;
    return sp + 1;
}

// Everything the sp functions on sg_stk (pushed with stamp st) reach:
// sg_rt, sg_rl, sg_rn, sg_rc, sg_ra.
fn sg_reach(st: u64, sp0: u64) -> u64 {
    sg_rt = 0;
    sg_rl = 0;
    sg_rc = 0;
    sg_ra = 0;
    let n0 = sp0;
    let sp = sp0;
    let popped = 0;
    while popped < SF_FN && sp > 0 && sp <= SF_FN fuel SF_FN {
        sp = sp - 1;
        let j = sg_stk[sp];
        let s = sf_fs(j);
        if j >= SF_FN {
            fail_at(1, 0);
        }
        if (sf_attr[s] & SF_A_TRUSTED) != 0 {
            if sg_rt < SG_TOP {
                sg_rn[sg_rt] = s;
            }
            sg_rt = sg_add(sg_rt, 1);
            sg_rl = sg_add(sg_rl, sg_lines(j));
        }
        if ic_cst[s] != 0 {
            sg_rc = sg_add(sg_rc, 1);
        }
        if sf_dal[j] != 0 {
            if popped < n0 {
                sg_ra = 1;
            } else if sg_ra == 0 {
                sg_ra = 2;
            }
        }
        popped = popped + 1;
        let ef = sf_ef[j];
        let kn = sf_en[j];
        if ef > SF_MAXE || kn > SF_MAXE - ef {
            fail_at(1, 0);
        }
        let k = 0;
        while k < kn fuel SF_MAXE {
            let ei = ef + k;
            if ei >= SF_MAXE {
                fail_at(1, 0);
            }
            sp = sg_push(sf_edge[ei], st, sp);
            k = k + 1;
        }
    }
    return 0;
}

// "cert NAME line L": the head of each of function i's records.
fn sg_chead(i: u64) -> u64 {
    sg_w(21);
    sf_put_name(sf_fs(i));
    sg_w(22);
    put_num(sf_fn_line(i));
    return 0;
}

// Function i's certificate: one record per fact.
fn sg_cert(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let s = sf_fs(i);
    let a = sf_attr[s];
    sg_chead(i);
    sg_w(24);
    if (a & SF_A_TRUSTED) != 0 {
        sg_w(28);
    } else if sf_dflt[i] != 0 {
        sg_w(26);
    } else if (a & SF_A_TOTAL) != 0 {
        sg_w(25);
    } else if sf_inf[i] == 1 {
        sg_w(27);
    } else {
        sg_w(29);
    }
    sg_w(69);
    put_num(sg_lines(i));
    sg_w(30);
    put_num(sf_ntr[i]);
    sg_w(31);
    put_num(sf_nun[i]);
    sg_w(20);
    if rg_spn[s] != 0 {
        sg_chead(i);
        sg_w(32);
        sg_w(20);
    } else if sg_span_n(i) != 0 {
        sg_chead(i);
        sg_w(33);
        sg_span_put(i);
        sg_w(6);
        sg_w(20);
    }
    if (a & SF_A_PRE) != 0 {
        sg_chead(i);
        sg_w(34);
        sg_w(20);
    } else if sg_pre_n(i) != 0 {
        sg_chead(i);
        sg_w(35);
        sg_pre_put(i);
        sg_w(6);
        sg_w(20);
    }
    sg_chead(i);
    sg_w(70);
    let b = sg_ins(i);
    if b != 0 {
        put_num(b - 1);
    } else {
        sg_w(37);
    }
    let bd = ic_bud[s];
    if bd != 0 {
        sg_w(38);
        put_num(bd - 1);
    }
    let cs = ic_cst[s];
    if cs != 0 {
        sg_w(39);
        put_num(cs - 1);
    }
    sg_w(20);
    if gn_fgen[s] != 0 {
        sg_chead(i);
        sg_w(44);
        sg_w(20);
    } else {
        let g = sg_pure(i);
        if g != 0 && g <= GN_MAX {
            sg_chead(i);
            sg_w(45);
            sf_put_name(gn_name[g - 1]);
            sg_w(6);
            sg_w(20);
        }
    }
    if gn_fstage[s] != 0 {
        sg_chead(i);
        sg_w(46);
        sg_w(20);
    } else if sg_stage_n(i) != 0 {
        sg_chead(i);
        sg_w(47);
        sg_stage_put(i);
        sg_w(6);
        sg_w(20);
    }
    if sf_cyc[i] != 0 {
        sg_chead(i);
        sg_w(72);
        sg_w(20);
    }
    let st = sg_next();
    sg_reach(st, sg_push(i, st, 0));
    sg_chead(i);
    sg_w(71);
    sg_w(41 + sg_ra);
    sg_w(20);
    sg_chead(i);
    sg_w(49);
    put_num(sg_rt);
    sg_w(69);
    put_num(sg_rl);
    let k = 0;
    while k < sg_rt && k < SG_TOP fuel SG_TOP {
        if k == 0 {
            put(' ');
        } else {
            sg_w(5);
        }
        sf_put_name(sg_rn[k]);
        k = k + 1;
    }
    if sg_rt > SG_TOP {
        sg_w(51);
        put_num(sg_rt - SG_TOP);
    }
    sg_w(20);
    return 0;
}

// Each file's audit surface, then the totals.
fn sg_audit() -> u64 {
    let i = 0;
    while i < n_fl fuel MAX_FN {
        sg_ff[i] = sf_file_of(sf_ft(i));
        i = i + 1;
    }
    let nfile = 0;
    let nfn = 0;
    let surf = 0;
    let f = 0;
    while f <= n_fs && f < MAX_FILES1 fuel MAX_FILES1 {
        let st = sg_next();
        let sp = 0;
        let fns = 0;
        let un = 0;
        let first = SF_FN;
        i = 0;
        while i < n_fl fuel MAX_FN {
            if sg_ff[i] == f {
                if first == SF_FN {
                    first = i;
                }
                fns = sg_add(fns, 1);
                if (sf_attr[sf_fs(i)] & SF_A_TRUSTED) == 0 {
                    un = sg_add(un, sf_nun[i]);
                }
                sp = sg_push(i, st, sp);
            }
            i = i + 1;
        }
        if first < SF_FN {
            sg_reach(st, sp);
            let sv = sg_add(sg_rl, un);
            sg_w(52);
            put_num(f);
            sg_w(53);
            sf_put_name(sf_fs(first));
            sg_w(54);
            put_num(fns);
            sg_w(55);
            put_num(sg_rt);
            sg_w(56);
            put_num(sg_rl);
            sg_w(57);
            put_num(un);
            sg_w(58);
            put_num(sv);
            sg_w(20);
            nfile = sg_add(nfile, 1);
            nfn = sg_add(nfn, fns);
            surf = sg_add(surf, sv);
        }
        f = f + 1;
    }
    sg_w(59);
    put_num(nfile);
    sg_w(50);
    put_num(nfn);
    sg_w(58);
    put_num(surf);
    sg_w(20);
    return 0;
}

// After check0's report: the flag's lines.
fn sg_report() -> u64 {
    ic_prep();
    sg_stage_prep();
    let i = 0;
    if sg_mode == SG_SUGGEST {
        while i < n_fl fuel MAX_FN {
            sg_suggest(i);
            i = i + 1;
        }
        sg_w(14);
        put_num(sg_cnt[0]);
        let k = 1;
        while k < 6 fuel 6 {
            sg_w(14 + k);
            put_num(sg_cnt[k]);
            k = k + 1;
        }
        sg_w(20);
    } else if sg_mode == SG_FACTS {
        while i < n_fl fuel MAX_FN {
            sg_cert(i);
            i = i + 1;
        }
        sg_audit();
    }
    gn_locals_clear();
    flush();
    return 0;
}

// tlc check0 --suggest | --facts (flag m): check0, then the flag's lines.
fn sg_check0(m: u64) -> u64 {
    sg_mode = m;
    sf_check0_run();
    sg_report();
    if sf_nv != 0 {
        rt_fatal(1);
    }
    return 0;
}

// ---- tlc facts --suggest FILE (tl-ledger) ----

// tlc facts' check, then for each op that checked with no facts clause, and
// whose facts fit the tables, "suggest FILE:LINE op NAME: facts" and the
// clause tlc facts prints for it; then "suggest: ops N". The exit code is
// tlc facts'.
fn sg_facts() -> u64 {
    let path = sys_argv(3);
    tlc_load(path);
    fx_on = 1;
    ck_rec = 1;
    check();
    tlc_diags(path);
    let lost = tlc_lost(path);
    let nf = flow_check(path);
    let nfx = fx_clauses(path);
    let n = 0;
    let o = 0;
    while o < n_ops && o < MAX_OPS fuel MAX_OPS {
        if op_fx0[o] == NIL && !ck_oprej[o] && !fx_op_lim[o] {
            sg_w(0);
            tlc_z(path);
            put(':');
            put_num(op_line[o]);
            sg_w(60);
            put_src(op_s[o], op_e[o]);
            sg_w(61);
            fx_print_op(o);
            n = sg_add(n, 1);
        }
        o = o + 1;
    }
    sg_w(62);
    put_num(n);
    sg_w(20);
    flush();
    if ck_nrec != 0 || lost != 0 || nf != 0 || nfx != 0 {
        rt_fatal(1);
    }
    return 0;
}
@halts("the compiler: a bad program or a full table stops it with its error code");
