// tl0c state machines: the state a place holds (a global, one slot of a
// global array, a local), declared once as states and transitions and
// checked at compile time with no effect on the code (docs/TYPESTATE.md,
// "Machines"). A top-level item
//
//     machine Phase {
//         Idle, Building, Sealed;     the states (an enum's variants)
//         Idle -> Building;
//         Building -> Sealed | Idle;
//         Sealed -> Idle;
//         * -> Idle;                  a reset, legal from every state
//     }
//
// is an enum (tl0c/enum.tl: Phase.Idle ... are its consts, Phase a type
// that is a u64 at run time, match on it exhaustive) whose transition
// lines this file reads (mc_scan) and drops (mc_decl). A place typed
// Phase (var g: Phase, var t: [Phase; N], let s: Phase = Phase.Idle, a
// parameter s: Phase) holds one live state, and the rules, with their
// error codes, are:
//
//     260  a malformed machine: a line that is neither "A -> B | C;" nor
//          "* -> B;", an unknown state in a line, a state declared twice,
//          an edge declared twice, more than 64 states, or no state of
//          value 0 (the state of a zero-initialised place)
//     261  a store into a place of anything but one of its machine's
//          states or a value of its machine (a number, a computed value,
//          another machine's place, a cast Phase(x), a call of a function
//          that does not return the machine)
//     262  an illegal transition: place = Phase.B where a state the place
//          may hold there has no edge to B (A -> A only when declared)
//     263  a copy: a place read anywhere but as an operand of == or !=
//          with a state (in a condition, where it narrows, or as a 0/1
//          value, which narrows nothing), as a match scrutinee, lent
//          (passed whole to a parameter of its machine's type that the
//          callee never stores, mc_lend), or moved whole as a value of its
//          machine: stored into a place of the same machine, given to a
//          let (a local of that machine), returned from a function that
//          returns the machine (mc_srcset); never arithmetic, a plain u64
//          parameter or | of places
//     264  a call of a function declared @state(place, Phase.A | ...)
//          where the place may hold a state outside that set
//
// The states a place may hold are followed through each function's paths
// (mc_func): every state on entry, or the set the function's
// @state(place, ...) declares; "if place == M.A" narrows the then block
// to {A} and the else to the rest (!= mirrored, the conjuncts of a
// top-level &&, the disjuncts of ||, a match's arms, which enum.tl makes
// an if chain, its last arm a plain else); a block that leaves (return,
// break, continue, a call that never returns) does not reach what follows;
// "place = M.B" leaves {B}; a call joins the states the callee may store
// in the place, itself or through its callees (mc_mods, a fixed point
// over the call graph; a callee that stores none leaves the place alone;
// a call2 the address-taken functions' together; a callee's @ensures that
// keeps or pins the place is not read yet); branches join by union; a
// loop's head is what enters it joined with what its body's end and
// continues bring back, iterated to a fixed point, and after the loop the
// place holds what the condition's failing and the breaks leave. A
// global array's slot is followed per index name (t[i], i a local,
// parameter or global; or t[3]),
// which an assignment to the name forgets, and a store into one slot may
// reach any other slot of the same array by another name.
//
// The walk does not stop the process: its first error is printed and the
// rest of the walk only runs out (mc_err); mc_check stops at the end.

// Table sizes are literals, not consts: safety.tl's range inference takes
// a widening threshold from every const of the program (infer.tl IN_THR),
// so tl0c's own consts are kept few. A function follows up to 256 places
// (keys) in 512 state sets (slots) of 256 masks each (131072 words); up to
// 65536 machine-typed locals and parameters, 4096 @state entries, 64 marks
// waiting for the rewrite's output. The stored-state summaries hold any
// number of global places: 524288 words of place bits over all functions
// and 1048576 cells, one per place a function may store (a validator with
// 157 places and 11527 functions: 34584 words and 140334 cells).

// The checker's scalars live in three small arrays (safety.tl's walk
// tracks every scalar global of the program, up to a fixed count, so
// tl0c's own are kept few). mc_n: 0 a machine is declared, 1 global
// places numbered, 2 marks, 3 and 4 the mark queue's length and head, 5
// @state entries, 6 the function's stamp, 7 the function, 8 its keys, 9
// its open sets, 10 the walk's first error was printed (mc_err), 11 the
// ; that ends a machine's states for enum.tl's en_scan_enum and en_decl
// (0: an enum, which ends at its }), 12 the word machine's symbol + 1,
// 13 the global places' count when mc_st holds every row's stored-state
// summary (0: it does not), 14 and 15 the innermost loop's break and continue sets +
// 1 (0: none), 16 the words of an mc_fw row (0: no table), 17 the word test's
// symbol + 1, 18 the function being checked is test code (mc_testok), 19
// the word ordered's symbol + 1.
// mc_pl, mc_place's answer: 0 key + 1 (0: none, a slot by an
// expression), 1 machine, 2 base, 3 the place's end, 4 and 5 its index
// tokens, 6 a bare array name. mc_cm, mc_cmp's answer: 0 key + 1, 1
// state + 1, 2 the operator.
var mc_n: [u64; 24];
var mc_pl: [u64; 8];
var mc_cm: [u64; 4];

// Per enum: a machine; its reset targets (* -> B). Per variant (enum.tl's
// en_vs index): its targets, as a mask over its machine's states.
var mc_is: [u8; EN_MAXE];
var mc_rst: [u64; EN_MAXE];
var mc_adj: [u64; EN_MAXV];
// The same for the test-only edges (a line ending "test;"): legal only in
// test code (mc_testok).
var mc_trst: [u64; EN_MAXE];
var mc_tadj: [u64; EN_MAXV];
var mc_tdrv: [u8; 16] = "test driver";
// Per enum: an ordered machine ("machine NAME ordered {"): its states'
// values ascend in their order, and a place may be compared with < <= > >=.
var mc_ord: [u8; EN_MAXE];

// Per symbol: a scalar global place's or a global array place's machine +
// 1; a global place's number (1 to mc_n[1], one per place, no limit of its
// own: number b is bit (b - 1) % 64 of word (b - 1) / 64 of an mc_fw row);
// a hidden match scrutinee (enum.tl en_match's let __enN).
var mc_gp: [u64; SYM_CAP];
var mc_ga: [u64; SYM_CAP];
var mc_abit: [u64; SYM_CAP];
var mc_hid: [u8; SYM_CAP];
// Per symbol: mc_gmach's answer + 1 (0: not asked yet).
var mc_gm: [u64; SYM_CAP];
// Per function (row i; row n_fl: a call through a pointer, call2's): the
// global places a call of it may store, a bit per place, in mc_n[16] words
// from i * mc_n[16], sized to the program's places (mc_n[16] = 0: no
// table, every call may store every place); per word, the mc_st cell of
// its lowest bit's place (mc_fo). mc_st holds, per row, one cell per bit
// set, in place order: the states such a call may store there (its
// stored-state summary, mc_mods; mc_n[13] = 0: none). (n_fl + 1) * words
// of up to 524288, and cells up to 1048576.
var mc_fw: [u64; 524288];
var mc_fo: [u64; 524288];
// A fork's child branch (mc_childend): per callee symbol, the stamp of
// the function that calls it there and elsewhere; per call graph edge
// (safety.tl sf_edge), whether it is called only there (its summary does
// not reach the caller, which goes on as the parent).
var mc_cin: [u64; SYM_CAP];
var mc_cout: [u64; SYM_CAP];
var mc_eskip: [u8; SF_MAXE];
var mc_st: [u64; 1048576];
// Per function: its address is taken (a name not called); it calls through
// a pointer (call2, not @modifies_assumed).
var mc_adr: [u8; SF_FN];
var mc_hc2: [u8; SF_FN];
// Per symbol (before and after tl0c/scope.tl, as mc_gp): the machine + 1
// a function returns (enum.tl en_fret). Per function: the states its
// returns give (mc_rs), read once it was walked (mc_rsd).
var mc_frs: [u64; SYM_CAP];
var mc_rs: [u64; SF_FN];
var mc_rsd: [u8; SF_FN];

// Machine-typed locals and parameters: the rewritten name token and its
// machine, in token order (enum.tl en_check, en_fn_head through mc_mark,
// mc_tok_out).
var mc_lt: [u64; 65536];
var mc_lm: [u64; 65536];
var mc_pqt: [u64; 64];
var mc_pqm: [u64; 64];

// @state entries: place, index parameter's position + 1 (0: a scalar
// place), the states, the line; per function its first entry + 1 and
// count.
var mc_sp: [u64; 4096];
var mc_sx: [u64; 4096];
var mc_sm: [u64; 4096];
var mc_sl: [u64; 4096];
var mc_sfst: [u64; SF_FN];
var mc_sfn: [u64; SF_FN];

// The function being checked: its stamp; per symbol its machine local's
// machine + 1, a parameter or let shadowing a global place, a hidden
// scrutinee's place (key + 1), each valid when its stamp is mc_stamp.
var mc_lsm: [u64; SYM_CAP];
var mc_lss: [u64; SYM_CAP];
var mc_shs: [u64; SYM_CAP];
var mc_als: [u64; SYM_CAP];
var mc_alss: [u64; SYM_CAP];
// Its places (keys): base symbol, kind (0 a scalar global, 1 a local, 2
// a slot by name, 3 a slot by number), the name or number, machine.
var mc_kb: [u64; 256];
var mc_kx: [u64; 256];
var mc_ki: [u64; 256];
var mc_km: [u64; 256];
// State sets: slot s holds key k's mask at s * 256 + k (0: unreachable).
var mc_env: [u64; 131072];

// Messages, each ended by ~.
var mc_msg: [u8; 1024] = "malformed machine: ~unknown state ~ -> ~a line is neither A -> B | C; nor * -> B;~ has no ; after its states~ has more than 64 states~ has no state of value 0 (a zero-initialised place's)~ is given a value that is not one of its states~illegal transition: ~ may hold ~, which has no edge to ~ is read as a value: only compared with a state, matched, lent, or moved whole to its machine~call of ~ needs ~ in ~, here it may be ~malformed @state(place, M.A | M.B)~an edge twice: ~more machine places or nested blocks in a function than tl0c holds~ place~a state twice: ~ is ordered, but its states' values do not ascend in their order~";

// ---- errors ----

// Message k of mc_msg.
@total fn mc_m(k: u64) -> u64 {
    let p = 0;
    let j = 0;
    if k >= 32 {
        return 0;
    }
    while j < k fuel 32 {
        while p < 1024 && mc_msg[p] != '~' fuel 1024 {
            p = p + 1;
        }
        if p >= 1024 {
            return 0;
        }
        p = p + 1;
        j = j + 1;
    }
    while p < 1024 && mc_msg[p] != '~' fuel 1024 {
        err_put(mc_msg[p]);
        p = p + 1;
    }
    return 0;
}

fn mc_fail(code: u64, line: u64, k: u64) -> ! {
    en_err(code, line);
    mc_m(k);
    en_end();
    return 0;
}

// The walk's error at line: its head when it is the first (1: the caller
// prints the rest), else nothing (0).
@total fn mc_err(code: u64, line: u64) -> u64 {
    if mc_n[10] != 0 {
        return 0;
    }
    mc_n[10] = 1;
    en_err(code, line);
    return 1;
}

// A table of the walk is full (error 45).
@total fn mc_lim(line: u64) -> u64 {
    if mc_err(45, line) {
        mc_m(18);
    }
    return 0;
}

// The states of mask m of machine id, as M.A | M.B.
@total fn mc_say(id: u64, m: u64) -> u64 {
    if id >= EN_MAXE {
        return 0;
    }
    let vf = en_vfirst[id];
    let nv = en_nv[id];
    if vf >= EN_MAXV {
        return 0;
    }
    let k = 0;
    let first = 1;
    while k < nv && k < 64 fuel 64 {
        if ((m >> k) & 1) != 0 {
            if first == 0 {
                err_put(' ');
                err_put('|');
                err_put(' ');
            }
            first = 0;
            let x = vf + k;
            if x < EN_MAXV {
                en_sym(en_vm[x]);
            }
        }
        k = k + 1;
    }
    return 0;
}

// ---- the item ----

// Whether the tokens at i start "machine NAME {" or "machine NAME
// ordered {" (enum.tl, at the top level).
@total fn mc_item_at(i: u64) -> u64 {
    if i >= EN_TOK2 {
        return 0;
    }
    if en_isid(i, mc_n[12]) == 0 || tok_kind[i + 1] != TK_IDENT {
        return 0;
    }
    return en_p(i + 2, P_LB) || (mc_n[19] != 0 && en_isid(i + 2, mc_n[19]) && en_p(i + 3, P_LB));
}

// The ; that ends the states of the machine at i (its { at i + 2, its }
// at rb).
fn mc_semi(i: u64, rb: u64) -> u64 {
    if i >= EN_TOK2 || rb >= MAX_TOK {
        fail_at(1, 0);
    }
    let s = en_enum_lb(i) + 1;
    while s < rb && en_p(s, P_SEMI) == 0 fuel MAX_TOK {
        s = s + 1;
    }
    if s >= rb {
        en_err(260, tok_line[i]);
        mc_m(0);
        en_sym(tok_val[i + 1]);
        mc_m(4);
        en_end();
    }
    return s;
}

// The state named by the token at j in machine id: its index.
fn mc_state(id: u64, j: u64) -> u64 {
    if j >= MAX_TOK || id >= EN_MAXE {
        fail_at(1, 0);
    }
    let line = tok_line[j];
    if tok_kind[j] != TK_IDENT {
        mc_fail(260, line, 3);
    }
    let m = en_dot(en_esym[id], tok_val[j]);
    if m >= SYM_CAP {
        fail_at(1, 0);
    }
    if en_vt[m] != id + 1 {
        en_err(260, line);
        mc_m(0);
        mc_m(1);
        en_sym(m);
        en_end();
    }
    let x = en_vix[m];
    let vf = en_vfirst[id];
    if x == 0 {
        fail_at(1, 0);
    }
    let x1 = x - 1;
    if x1 < vf {
        fail_at(1, 0);
    }
    return x1 - vf;
}

// Pass 1 (enum.tl en_pass1): the machine at i, an enum whose variants end
// at the first ;, then its transition lines.
fn mc_scan(i: u64) -> u64 {
    if i >= EN_TOK2 {
        fail_at(1, 0);
    }
    let rb = en_close(en_enum_lb(i));
    if rb >= MAX_TOK {
        fail_at(1, 0);
    }
    let s = mc_semi(i, rb);
    mc_n[11] = s;
    en_scan_enum(i);
    mc_n[11] = 0;
    let nm = tok_val[i + 1];
    if nm >= SYM_CAP {
        fail_at(1, 0);
    }
    let e1 = en_ename[nm];
    if e1 == 0 || e1 > EN_MAXE {
        fail_at(1, 0);
    }
    let id = e1 - 1;
    mc_is[id] = 1;
    mc_n[0] = 1;
    if en_enum_lb(i) == i + 3 {
        mc_ord[id] = 1;
    }
    let nv = en_nv[id];
    let vf = en_vfirst[id];
    if nv > 64 {
        en_err(260, tok_line[i]);
        mc_m(0);
        en_sym(nm);
        mc_m(5);
        en_end();
    }
    if vf >= EN_MAXV || s >= rb {
        fail_at(1, 0);
    }
    let j = s + 1;
    // Each line takes at least four tokens.
    let it = 0;
    while it < MAX_TOK && j < rb fuel MAX_TOK {
        it = it + 1;
        let line = tok_line[j];
        let all = 0;
        let a = 0;
        if en_p(j, P_STAR) {
            all = 1;
        } else {
            a = mc_state(id, j);
        }
        if j + 2 >= rb || en_p(j + 1, P_ARROW) == 0 {
            mc_fail(260, line, 3);
        }
        j = j + 2;
        // a line "A -> B | C test;": its edges are test-only (tst: the
        // word's token)
        let tst = MAX_TOK;
        let sc = j;
        while sc < rb && en_p(sc, P_SEMI) == 0 fuel MAX_TOK {
            sc = sc + 1;
        }
        if sc > j + 1 && sc < MAX_TOK && mc_n[17] != 0 && en_isid(sc - 1, mc_n[17]) {
            tst = sc - 1;
        }
        let more = 1;
        let n = 0;
        while more && n < 128 && j < rb fuel 128 {
            n = n + 1;
            let b = mc_state(id, j);
            if b >= 64 || a >= 64 {
                fail_at(1, 0);
            }
            let x = vf + a;
            let y = vf + b;
            if x >= EN_MAXV || y >= EN_MAXV {
                fail_at(1, 0);
            }
            let had = mc_adj[x] | mc_tadj[x];
            if all {
                had = mc_rst[id] | mc_trst[id];
            }
            if ((had >> b) & 1) != 0 {
                en_err(260, line);
                mc_m(0);
                mc_m(17);
                if all {
                    err_put('*');
                } else {
                    en_sym(en_vm[x]);
                }
                mc_m(2);
                en_sym(en_vm[y]);
                en_end();
            }
            if all && tst < MAX_TOK {
                mc_trst[id] = mc_trst[id] | (1 << b);
            } else if all {
                mc_rst[id] = mc_rst[id] | (1 << b);
            } else if tst < MAX_TOK {
                mc_tadj[x] = mc_tadj[x] | (1 << b);
            } else {
                mc_adj[x] = mc_adj[x] | (1 << b);
            }
            j = j + 1;
            if j >= rb {
                mc_fail(260, line, 3);
            }
            if j == tst {
                j = j + 1;
            }
            if en_p(j, P_SEMI) {
                more = 0;
            } else if en_p(j, P_PIPE) == 0 {
                mc_fail(260, line, 3);
            }
            j = j + 1;
        }
        if more {
            mc_fail(260, line, 3);
        }
    }
    return rb + 1;
}

// The rewrite (enum.tl en_rewrite): the machine at i becomes its enum's
// consts; its lines emit nothing.
fn mc_decl(i: u64) -> u64 {
    if i >= EN_TOK2 {
        fail_at(1, 0);
    }
    let rb = en_close(en_enum_lb(i));
    if rb >= MAX_TOK {
        fail_at(1, 0);
    }
    mc_n[11] = mc_semi(i, rb);
    en_decl(i, 0);
    mc_n[11] = 0;
    return rb + 1;
}

// After pass 1 (enum.tl en_post): each machine has a state of value 0.
fn mc_post() -> u64 {
    let e = 0;
    while e < en_n && e < EN_MAXE fuel EN_MAXE {
        if mc_is[e] {
            let a = en_vfirst[e];
            let n = en_nv[e];
            if a >= EN_MAXV || n > EN_MAXV {
                fail_at(1, 0);
            }
            let aend = a + n;
            let z = 0;
            let up = 1;
            let first = 1;
            let last = 0;
            while a < aend && a < EN_MAXV fuel EN_MAXV {
                let c = en_post_sym(en_vm[a]);
                if c >= SYM_CAP {
                    fail_at(1, 0);
                }
                let cv = cn_val[c];
                if cv == 0 {
                    z = 1;
                }
                if first == 0 && cv <= last {
                    up = 0;
                }
                first = 0;
                last = cv;
                a = a + 1;
            }
            if mc_ord[e] != 0 && up == 0 {
                en_err(260, en_eline[e]);
                mc_m(0);
                en_sym(en_esym[e]);
                mc_m(21);
                en_end();
            }
            if z == 0 {
                en_err(260, en_eline[e]);
                mc_m(0);
                en_sym(en_esym[e]);
                mc_m(6);
                en_end();
            }
        }
        e = e + 1;
    }
    return 0;
}

// enum.tl en_want: a value of another type given to a machine-typed place.
fn mc_want(want: u64, line: u64) -> u64 {
    if want == 0 || want > EN_MAXE {
        return 0;
    }
    if mc_is[want - 1] == 0 {
        return 0;
    }
    en_err(261, line);
    err_put('a');
    err_put(' ');
    en_sym(en_esym[want - 1]);
    mc_m(19);
    mc_m(7);
    en_end();
    return 0;
}

// enum.tl en_match's hidden scrutinee let.
@total fn mc_hide(s: u64) -> u64 {
    if s < SYM_CAP {
        mc_hid[s] = 1;
    }
    return 0;
}

// enum.tl: the input token t names a local or parameter of type t1 (an
// enum id + 1): a machine's is a place, marked where the rewrite emits it.
fn mc_mark(t: u64, t1: u64) -> u64 {
    if t1 == 0 || t1 > EN_MAXE || en_mute != 0 || t >= MAX_TOK {
        return 0;
    }
    if mc_is[t1 - 1] == 0 {
        return 0;
    }
    let n = mc_n[3];
    if n >= 64 {
        fail_lim(25, tok_line[t]);
    }
    mc_pqt[n] = t;
    mc_pqm[n] = t1 - 1;
    mc_n[3] = n + 1;
    return 0;
}

// enum.tl en_rewrite: the input token i is emitted next, at en_nout.
fn mc_tok_out(i: u64) -> u64 {
    let h = mc_n[4];
    while h < mc_n[3] && h < 64 fuel 64 {
        let t = mc_pqt[h];
        if t > i {
            mc_n[4] = h;
            return 0;
        }
        if t == i {
            let n = mc_n[2];
            if n >= 65536 {
                fail_lim(25, tok_line[i % MAX_TOK]);
            }
            mc_lt[n] = en_nout;
            mc_lm[n] = mc_pqm[h];
            mc_n[2] = n + 1;
        }
        h = h + 1;
    }
    mc_n[4] = 0;
    mc_n[3] = 0;
    return 0;
}

// The machine + 1 of the marked local whose rewritten name token is t
// (marks are in token order), or 0.
@total fn mc_marked(t: u64) -> u64 {
    let q = 0;
    while q < mc_n[2] && q < 65536 fuel 65536 {
        let v = mc_lt[q];
        if v == t {
            return mc_lm[q] + 1;
        }
        if v > t {
            return 0;
        }
        q = q + 1;
    }
    return 0;
}

// ---- tokens ----

@total fn mc_tk(t: u64) -> u64 {
    if t >= MAX_TOK {
        return TK_EOF;
    }
    return tok_kind[t];
}

@total fn mc_tv(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return tok_val[t];
}

@total fn mc_isp(t: u64, p: u64) -> u64 {
    return mc_tk(t) == TK_P && mc_tv(t) == p;
}

@total fn mc_iskw(t: u64, w: u64) -> u64 {
    return mc_tk(t) == TK_IDENT && mc_tv(t) == w;
}

@total fn mc_line(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return tok_line[t];
}

// Whether token t is a name read as such (not a field after .).
@total fn mc_name(t: u64) -> u64 {
    if mc_tk(t) != TK_IDENT {
        return 0;
    }
    if t > 0 && mc_isp(t - 1, P_DOT) {
        return 0;
    }
    return 1;
}

// The matching closer of the opener at t, or e (at most MAX_TOK) when it
// is not before e.
@total fn mc_close(t: u64, e: u64) -> u64 {
    if e > MAX_TOK {
        return MAX_TOK;
    }
    let d = 0;
    let j = t;
    while j < e fuel MAX_TOK {
        if tok_kind[j] == TK_P {
            let v = tok_val[j];
            if v == P_LP || v == P_LS || v == P_LB {
                if d < MAX_TOK {
                    d = d + 1;
                }
            } else if v == P_RP || v == P_RS || v == P_RB {
                if d <= 1 {
                    return j;
                }
                d = d - 1;
            }
        }
        j = j + 1;
    }
    return e;
}

// The first punctuation p at depth 0 in [s, e), or e (at most MAX_TOK).
@total fn mc_find(s: u64, e: u64, p: u64) -> u64 {
    if e > MAX_TOK {
        return MAX_TOK;
    }
    let d = 0;
    let j = s;
    while j < e fuel MAX_TOK {
        if tok_kind[j] == TK_P {
            let v = tok_val[j];
            if d == 0 && v == p {
                return j;
            }
            if v == P_LP || v == P_LS || v == P_LB {
                if d < MAX_TOK {
                    d = d + 1;
                }
            } else if (v == P_RP || v == P_RS || v == P_RB) && d > 0 {
                d = d - 1;
            }
        }
        j = j + 1;
    }
    return e;
}

// The first word w at depth 0 in [s, e), or e (at most MAX_TOK).
@total fn mc_findw(s: u64, e: u64, w: u64) -> u64 {
    if e > MAX_TOK {
        return MAX_TOK;
    }
    let d = 0;
    let j = s;
    while j < e fuel MAX_TOK {
        if tok_kind[j] == TK_P {
            let v = tok_val[j];
            if v == P_LP || v == P_LS || v == P_LB {
                if d < MAX_TOK {
                    d = d + 1;
                }
            } else if (v == P_RP || v == P_RS || v == P_RB) && d > 0 {
                d = d - 1;
            }
        } else if d == 0 && tok_kind[j] == TK_IDENT && tok_val[j] == w {
            return j;
        }
        j = j + 1;
    }
    return e;
}

// The state of machine id the token t names: its index + 1, or 0.
@total fn mc_var(t: u64, id: u64) -> u64 {
    if mc_tk(t) != TK_IDENT || id >= EN_MAXE {
        return 0;
    }
    let v = mc_tv(t);
    if v >= SYM_CAP || en_vt[v] != id + 1 {
        return 0;
    }
    let x = en_vix[v];
    let vf = en_vfirst[id];
    if x <= vf {
        return 0;
    }
    return x - vf;
}

// For @once guards (safety.tl sf_once_setval, read before mc_check
// numbers the places): scalar global g's machine + 1, 0 when g is no
// machine place. g is the symbol tl0c/scope.tl left in the tokens; en_gv
// is keyed by the one before it, as mc_check reads both. Each answer is
// kept in mc_gm (+ 1; 0 not asked yet): the walks ask per function.
@total fn mc_gmach(g: u64) -> u64 {
    if mc_n[0] == 0 || g >= SYM_CAP {
        return 0;
    }
    let c = mc_gm[g];
    if c != 0 {
        return c - 1;
    }
    let r = 0;
    let y = 0;
    while y < n_sym && y < SYM_CAP && r == 0 fuel SYM_CAP {
        if y == g || (sc_file[y] != 0 && sc_new[y] == g) {
            let e = en_gv[y];
            if e != 0 && e <= EN_MAXE && mc_is[e - 1] != 0 {
                r = e;
            }
        }
        y = y + 1;
    }
    mc_gm[g] = r + 1;
    return r;
}

// The value of state b of machine id (its const's value).
@total fn mc_sval(id: u64, b: u64) -> u64 {
    if id >= EN_MAXE {
        return EN_NONE;
    }
    let x = en_vfirst[id] + b;
    if b >= en_nv[id] || x >= EN_MAXV {
        return EN_NONE;
    }
    let c = en_post_sym(en_vm[x]);
    if c >= SYM_CAP {
        return EN_NONE;
    }
    return cn_val[c];
}

// The value token t gives scalar global g in a test or a store: a number
// for a plain global; for a machine place one of its machine's states (the
// variant symbol enum.tl leaves), never a number or another machine's
// state. EN_NONE otherwise.
@total fn mc_gval(g: u64, t: u64) -> u64 {
    if t >= MAX_TOK {
        return EN_NONE;
    }
    let m1 = mc_gmach(g);
    if m1 == 0 {
        if tok_kind[t] == TK_NUM {
            return tok_val[t];
        }
        return EN_NONE;
    }
    let b = mc_var(t, m1 - 1);
    if b == 0 {
        return EN_NONE;
    }
    return mc_sval(m1 - 1, b - 1);
}

// Every state of machine id.
@total fn mc_full(id: u64) -> u64 {
    if id >= EN_MAXE {
        return T0_U64_MAX;
    }
    let nv = en_nv[id];
    if nv >= 64 {
        return T0_U64_MAX;
    }
    return (1 << nv) - 1;
}

// The states of machine id with an edge to state b.
@total fn mc_into(id: u64, b: u64) -> u64 {
    if id >= EN_MAXE || b >= 64 {
        return 0;
    }
    if ((mc_rst[id] >> b) & 1) != 0 {
        return T0_U64_MAX;
    }
    let vf = en_vfirst[id];
    let nv = en_nv[id];
    if vf >= EN_MAXV {
        return 0;
    }
    let m = 0;
    let a = 0;
    while a < nv && a < 64 fuel 64 {
        let x = vf + a;
        if x < EN_MAXV && ((mc_adj[x] >> b) & 1) != 0 {
            m = m | (1 << a);
        }
        a = a + 1;
    }
    return m;
}

// The states of machine id with a test-only edge to state b.
@total fn mc_into_t(id: u64, b: u64) -> u64 {
    if id >= EN_MAXE || b >= 64 {
        return 0;
    }
    if ((mc_trst[id] >> b) & 1) != 0 {
        return T0_U64_MAX;
    }
    let vf = en_vfirst[id];
    let nv = en_nv[id];
    if vf >= EN_MAXV {
        return 0;
    }
    let m = 0;
    let a = 0;
    while a < nv && a < 64 fuel 64 {
        let x = vf + a;
        if x < EN_MAXV && ((mc_tadj[x] >> b) & 1) != 0 {
            m = m | (1 << a);
        }
        a = a + 1;
    }
    return m;
}

// Whether function i is test code, where test-only edges are legal: its
// file's first line is "// @test_only" (tl0c/scope.tl fs_test, the mark
// scripts/testonly.sh keeps out of every node build), or it is
// @trusted("test driver...").
@total fn mc_testok(i: u64) -> u64 {
    if i >= MAX_FN || i >= SF_FN {
        return 0;
    }
    let f = sf_file_of(fl_tok[i]);
    if f < MAX_FILES1 && fs_test[f] != 0 {
        return 1;
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        return 0;
    }
    let tr = sf_trs[s];
    if tr == 0 {
        return 0;
    }
    let t = tr - 1;
    if t >= MAX_TOK || tok_kind[t] != TK_STR || tok_len[t] < 11 {
        return 0;
    }
    let o = tok_val[t];
    if o >= STR_CAP - 16 {
        return 0;
    }
    let k = 0;
    while k < 11 fuel 11 {
        if str_pool[o + k] != mc_tdrv[k] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// The bit of state b + 1 (0 when out of range).
@total fn mc_bit(b1: u64) -> u64 {
    if b1 == 0 || b1 > 64 {
        return 0;
    }
    return 1 << (b1 - 1);
}

// ---- keys and state sets ----

@total fn mc_kfind(b: u64, x: u64, i: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        if mc_kb[k] == b && mc_kx[k] == x && mc_ki[k] == i {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

@total fn mc_get(s: u64, k: u64) -> u64 {
    if s >= 512 || k >= 256 {
        return T0_U64_MAX;
    }
    return mc_env[s * 256 + k];
}

@total fn mc_put(s: u64, k: u64, m: u64) -> u64 {
    if s >= 512 || k >= 256 {
        return 0;
    }
    mc_env[s * 256 + k] = m;
    return 0;
}

// Key (b, x, i) of machine id (+ 1; 0: the table is full), made if new:
// every open set holds every state for it.
@total fn mc_kadd(b: u64, x: u64, i: u64, id: u64, line: u64) -> u64 {
    let f = mc_kfind(b, x, i);
    if f != 0 {
        return f;
    }
    let k = mc_n[8];
    if k >= 256 {
        mc_lim(line);
        return 0;
    }
    mc_kb[k] = b;
    mc_kx[k] = x;
    mc_ki[k] = i;
    mc_km[k] = id;
    mc_n[8] = k + 1;
    let s = 0;
    while s < mc_n[9] && s < 512 fuel 512 {
        mc_put(s, k, mc_full(id));
        s = s + 1;
    }
    return k + 1;
}

// A new state set (the last one, a scratch set, when all are open).
@total fn mc_slot(line: u64) -> u64 {
    let s = mc_n[9];
    if s >= 511 {
        mc_lim(line);
        return 511;
    }
    mc_n[9] = s + 1;
    return s;
}

@total fn mc_free(n: u64) -> u64 {
    let s = mc_n[9];
    if s >= n {
        mc_n[9] = s - n;
    }
    return 0;
}

// d = s; d |= s; d = unreachable.
@total fn mc_copy(d: u64, s: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        mc_put(d, k, mc_get(s, k));
        k = k + 1;
    }
    return 0;
}

@total fn mc_join(d: u64, s: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        mc_put(d, k, mc_get(d, k) | mc_get(s, k));
        k = k + 1;
    }
    return 0;
}

@total fn mc_bot(d: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        mc_put(d, k, 0);
        k = k + 1;
    }
    return 0;
}

// Key k may hold any state again (in a reachable set).
@total fn mc_forget(s: u64, k: u64) -> u64 {
    if k >= 256 || mc_get(s, k) == 0 {
        return 0;
    }
    return mc_put(s, k, mc_full(mc_km[k]));
}

// The name x was assigned: the slots indexed by it are forgotten.
@total fn mc_killx(x: u64, s: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        if mc_kx[k] == 2 && mc_ki[k] == x {
            mc_forget(s, k);
        }
        k = k + 1;
    }
    return 0;
}

// ---- places ----

// Whether token t (a name) is a place: mc_pk, mc_pm, mc_pb, mc_pe, the
// index tokens [mc_pi0, mc_pi1) and mc_pbare; with add, its key is made.
@total fn mc_place(t: u64, add: u64) -> u64 {
    if t >= MAX_TOK || mc_name(t) == 0 {
        return 0;
    }
    let v = tok_val[t];
    if v >= SYM_CAP {
        return 0;
    }
    mc_pl[0] = 0;
    mc_pl[2] = v;
    mc_pl[3] = t + 1;
    mc_pl[4] = 0;
    mc_pl[5] = 0;
    mc_pl[6] = 0;
    let line = tok_line[t];
    let lm = mc_lsm[v];
    if mc_lss[v] == mc_n[6] && lm != 0 {
        mc_pl[1] = lm - 1;
        if add {
            mc_kadd(v, 1, 0, lm - 1, line);
        }
        mc_pl[0] = mc_kfind(v, 1, 0);
        return 1;
    }
    if mc_shs[v] == mc_n[6] {
        return 0;
    }
    let g = mc_gp[v];
    if g != 0 {
        mc_pl[1] = g - 1;
        if add {
            mc_kadd(v, 0, 0, g - 1, line);
        }
        mc_pl[0] = mc_kfind(v, 0, 0);
        return 1;
    }
    let ga = mc_ga[v];
    if ga != 0 {
        mc_pl[1] = ga - 1;
        if mc_isp(t + 1, P_LS) == 0 {
            mc_pl[6] = 1;
            return 1;
        }
        let c = mc_close(t + 1, MAX_TOK);
        mc_pl[4] = t + 2;
        mc_pl[5] = c;
        if c < MAX_TOK {
            mc_pl[3] = c + 1;
        } else {
            mc_pl[3] = c;
        }
        if c == t + 3 {
            let x = 0;
            if mc_tk(t + 2) == TK_IDENT {
                x = 2;
            } else if mc_tk(t + 2) == TK_NUM {
                x = 3;
            }
            if x != 0 {
                if add {
                    mc_kadd(v, x, mc_tv(t + 2), ga - 1, line);
                }
                mc_pl[0] = mc_kfind(v, x, mc_tv(t + 2));
            }
        }
        return 1;
    }
    return 0;
}

// What may stand before and after a compared operand: an operand of a
// lower-precedence operator, a statement's or a condition's edge.
@total fn mc_lowb(t: u64) -> u64 {
    if mc_tk(t) == TK_P {
        let v = mc_tv(t);
        return v == P_LP || v == P_ANDAND || v == P_OROR || v == P_COMMA || v == P_EQ || v == P_LB || v == P_RB || v == P_SEMI || v == P_LS;
    }
    return mc_iskw(t, S_IF) || mc_iskw(t, S_WHILE) || mc_iskw(t, S_RETURN);
}

@total fn mc_lowa(t: u64) -> u64 {
    if mc_tk(t) == TK_P {
        let v = mc_tv(t);
        return v == P_RP || v == P_ANDAND || v == P_OROR || v == P_COMMA || v == P_SEMI || v == P_LB || v == P_RS;
    }
    return mc_iskw(t, S_FUEL);
}

@total fn mc_eqop(t: u64) -> u64 {
    return mc_isp(t, P_EQEQ) || mc_isp(t, P_NE);
}

// Whether token t is a comparison a place of machine id may take: == or
// !=, and for an ordered machine < <= > >= too.
@total fn mc_relop(t: u64, id: u64) -> u64 {
    if mc_eqop(t) {
        return 1;
    }
    if id >= EN_MAXE || mc_ord[id] == 0 {
        return 0;
    }
    return mc_isp(t, P_LT) || mc_isp(t, P_LE) || mc_isp(t, P_GT) || mc_isp(t, P_GE);
}

@total fn mc_isrel(t: u64) -> u64 {
    return mc_eqop(t) || mc_isp(t, P_LT) || mc_isp(t, P_LE) || mc_isp(t, P_GT) || mc_isp(t, P_GE);
}

// "state op place" read as "place op' state".
@total fn mc_flip(op: u64) -> u64 {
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

// The states of machine id for which "place op state b1 - 1" holds (op
// == or an ordered machine's < <= > >=, whose states' values ascend in
// their order); != is =='s complement, which the caller takes.
@total fn mc_opmask(id: u64, op: u64, b1: u64) -> u64 {
    let m = mc_bit(b1);
    if m == 0 {
        return 0;
    }
    let all = mc_full(id);
    // below: the states before b1 - 1
    let below = m - 1;
    if op == P_LT {
        return below & all;
    }
    if op == P_LE {
        return (below | m) & all;
    }
    if op == P_GT {
        return all & ((below | m) ^ T0_U64_MAX);
    }
    if op == P_GE {
        return all & (below ^ T0_U64_MAX);
    }
    return m;
}

// 263: the place [t0, t1) of machine id inside the condition term [s, e)
// is read only as an operand of == or != with one of its states (a lent
// argument is mc_lend's, at the call).
@total fn mc_ctx_ok(t0: u64, t1: u64, s: u64, e: u64, id: u64) -> u64 {
    if t1 >= MAX_TOK || e > MAX_TOK || t0 >= t1 || s > t0 {
        return 0;
    }
    let before = t0 == s || (t0 > 0 && mc_lowb(t0 - 1));
    if before && t1 + 2 <= e && mc_relop(t1, id) && mc_var(t1 + 1, id) != 0 && (t1 + 2 == e || mc_lowa(t1 + 2)) {
        return 1;
    }
    let after = t1 == e || mc_lowa(t1);
    if after && t0 >= 2 && t0 >= s + 2 && mc_relop(t0 - 1, id) && mc_var(t0 - 2, id) != 0 && (t0 - 2 == s || (t0 >= 3 && mc_lowb(t0 - 3))) {
        return 1;
    }
    return 0;
}

// ---- what calls may store ----

// Whether a call of function j may store scalar global g (safety.tl
// sf_mods, as sf_gh_call reads it).
@total fn mc_may_s(j: u64, g: u64) -> u64 {
    if sf_mok == 0 || j >= SF_FN || g >= SYM_CAP {
        return 1;
    }
    if sf_mall[j] {
        return 1;
    }
    let b = sf_gix[g];
    if b == 0 {
        return 0;
    }
    if b > sf_ncap {
        return 1;
    }
    let bi = b - 1;
    let w = sf_gw;
    if w > SF_MBW {
        return 1;
    }
    let x = j * w + bi / 64;
    if x >= SF_MBW {
        return 1;
    }
    return ((sf_mb[x] >> (bi % 64)) & 1) != 0;
}

// Whether a call of function j may store a slot of array place g.
@total fn mc_may_a(j: u64, g: u64) -> u64 {
    if j >= SF_FN || j >= n_fl || g >= SYM_CAP {
        return 1;
    }
    return mc_fbit(j, mc_abit[g]);
}

// Whether a call of function j (SF_FN: call2) may store key k's place
// or, for a slot by a global's name, that global.
@total fn mc_may_k(j: u64, k: u64) -> u64 {
    if k >= 256 {
        return 1;
    }
    let x = mc_kx[k];
    if x == 1 {
        return 0;
    }
    if j >= SF_FN {
        // call2: an unknown function, unless this one is @modifies_assumed
        let f = mc_n[7];
        if f < MAX_FN {
            let fs = fl_sym[f];
            if fs < SYM_CAP && sf_c2a[fs] != 0 {
                return 0;
            }
        }
        return 1;
    }
    if x == 0 {
        return mc_may_s(j, mc_kb[k]);
    }
    if mc_may_a(j, mc_kb[k]) {
        return 1;
    }
    let g = mc_ki[k];
    if x == 2 && g < SYM_CAP && gv_def[g] != 0 {
        return mc_may_s(j, g);
    }
    return 0;
}

// The function a name calls (+ 1; SF_FN + 1 for call2), or 0.
@total fn mc_callee(t: u64) -> u64 {
    if mc_name(t) == 0 || mc_isp(t + 1, P_LP) == 0 {
        return 0;
    }
    let v = mc_tv(t);
    if v == S_CALL2 {
        return SF_FN + 1;
    }
    if v >= SYM_CAP {
        return 0;
    }
    let f = sf_fi[v];
    if f > SF_FN {
        return 0;
    }
    return f;
}

// The states the store whose = is at q0 (in a body ending at e) gives a
// place of machine id: its state's bit, or every state (a value that is
// not one of them, 261 at the walk).
@total fn mc_sset(q0: u64, e: u64, id: u64) -> u64 {
    if q0 < MAX_TOK && q0 + 2 < e && mc_isp(q0 + 2, P_SEMI) {
        let m = mc_bit(mc_var(q0 + 1, id));
        if m != 0 {
            return m;
        }
    }
    return T0_U64_MAX;
}

// The bits set in x.
@total fn mc_pop(x: u64) -> u64 {
    let c = 0;
    let y = x;
    let k = 0;
    while y != 0 && k < 64 && c < 64 fuel 64 {
        c = c + (y & 1);
        y = y >> 1;
        k = k + 1;
    }
    return c;
}

// The index of word w of mc_fw's row r (a function, or n_fl: call2's), or
// 524288 when there is none.
@total fn mc_fx(r: u64, w: u64) -> u64 {
    let nw = mc_n[16];
    if nw == 0 || nw > 2048 || w >= nw || r > SF_FN {
        return 524288;
    }
    let x = r * nw + w;
    if x >= 524288 {
        return 524288;
    }
    return x;
}

// Word w's places of mc_n[1]: its bits for places 1 to mc_n[1].
@total fn mc_wmask(w: u64) -> u64 {
    let np = mc_n[1];
    let q = np / 64;
    if w < q {
        return T0_U64_MAX;
    }
    let r = np % 64;
    if w > q || r == 0 {
        return 0;
    }
    return T0_U64_MAX >> (64 - r);
}

// Whether row r may store place number b (1 without a table).
@total fn mc_fbit(r: u64, b: u64) -> u64 {
    if b == 0 {
        return 1;
    }
    let x = mc_fx(r, (b - 1) / 64);
    if x >= 524288 {
        return 1;
    }
    return ((mc_fw[x] >> ((b - 1) % 64)) & 1) != 0;
}

// mc_st's cell of row r and place number b, or 1048576 when there is
// none (no summary, or the row does not store the place).
@total fn mc_cell(r: u64, b: u64) -> u64 {
    if mc_n[13] == 0 || b == 0 {
        return 1048576;
    }
    let x = mc_fx(r, (b - 1) / 64);
    if x >= 524288 {
        return 1048576;
    }
    let bi = (b - 1) % 64;
    let f = mc_fw[x];
    if ((f >> bi) & 1) == 0 {
        return 1048576;
    }
    let c = mc_fo[x];
    let k = 0;
    while k < bi && c < 1048576 fuel 64 {
        c = c + ((f >> k) & 1);
        k = k + 1;
    }
    if c >= 1048576 {
        return 1048576;
    }
    return c;
}

// Whether function i's @modifies_assumed exempts its call2s.
@total fn mc_c2ok(i: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    let fs = fl_sym[i];
    if fs >= SYM_CAP {
        return 0;
    }
    return sf_c2a[fs] != 0;
}

// Whether the token at t starts "if X == 0 {" in a body [s0, e), X a
// local or parameter an earlier "X = F(...)" or "let X = F(...)" gives a
// fork's result (tl0c/units.tl un_fork_at: syscall6 of clone, fork, vfork
// or clone3, or a fork wrapper), whose block is the child's alone: no
// return, break or continue in it, and its last statement a call that
// never returns (mc_noret). Its } then, else 0. A store there is the
// child's copy of the place: the parent, which goes on past the block,
// never holds it.
@total fn mc_childend(t: u64, s0: u64, e: u64) -> u64 {
    if t >= MAX_TOK || e > MAX_TOK || t + 4 >= e || mc_iskw(t, S_IF) == 0 || mc_tk(t + 1) != TK_IDENT {
        return 0;
    }
    if mc_isp(t + 2, P_EQEQ) == 0 || mc_tk(t + 3) != TK_NUM || mc_tv(t + 3) != 0 || mc_isp(t + 4, P_LB) == 0 {
        return 0;
    }
    let x = mc_tv(t + 1);
    let forked = 0;
    let u = s0;
    while u < t fuel MAX_TOK {
        if tok_kind[u] == TK_IDENT && tok_val[u] == x && mc_isp(u + 1, P_EQ) && un_fork_at(u + 2) {
            forked = 1;
        }
        u = u + 1;
    }
    if forked == 0 {
        return 0;
    }
    let rb = mc_close(t + 4, e);
    if rb >= e || rb < t + 7 || mc_isp(rb - 1, P_SEMI) == 0 {
        return 0;
    }
    let r1 = rb - 1;
    let k = t + 5;
    let st = t + 5;
    while k < r1 && k < MAX_TOK fuel MAX_TOK {
        if mc_iskw(k, S_RETURN) || mc_iskw(k, S_BREAK) || mc_iskw(k, S_CONTINUE) {
            return 0;
        }
        if mc_isp(k, P_SEMI) || mc_isp(k, P_LB) || mc_isp(k, P_RB) {
            st = k + 1;
        }
        k = k + 1;
    }
    if mc_noret(st, r1) == 0 {
        return 0;
    }
    return rb;
}

// The call graph edges a fork's child branch alone takes (mc_eskip), for
// function i whose body is [s0, e) and stamp st.
@total fn mc_child_edges(i: u64, s0: u64, e: u64, st: u64) -> u64 {
    if i >= SF_FN || e > MAX_TOK {
        return 0;
    }
    let ce = 0;
    let t = s0;
    while t < e fuel MAX_TOK {
        if t >= ce {
            let c = mc_childend(t, s0, e);
            if c != 0 {
                ce = c;
            }
        }
        if tok_kind[t] == TK_IDENT && mc_isp(t + 1, P_LP) {
            let v = tok_val[t];
            if v < SYM_CAP {
                if t < ce {
                    mc_cin[v] = st;
                } else {
                    mc_cout[v] = st;
                }
            }
        }
        t = t + 1;
    }
    let k = sf_ef[i];
    let ke = sf_eend(i);
    while k < ke && k < SF_MAXE fuel SF_MAXE {
        let j = sf_edge[k];
        mc_eskip[k] = 0;
        if j < SF_FN && j < MAX_FN {
            let v = fl_sym[j];
            if v < SYM_CAP && mc_cin[v] == st && mc_cout[v] != st {
                mc_eskip[k] = 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Row i's places |= row j's; whether they grew.
@total fn mc_frow_or(i: u64, j: u64) -> u64 {
    let nw = mc_n[16];
    let grew = 0;
    let w = 0;
    while w < nw && w < 2048 fuel 2048 {
        let xi = mc_fx(i, w);
        let xj = mc_fx(j, w);
        if xi < 524288 && xj < 524288 {
            let a = mc_fw[xi];
            let o = a | mc_fw[xj];
            if o != a {
                mc_fw[xi] = o;
                grew = 1;
            }
        }
        w = w + 1;
    }
    return grew;
}

// Row i's cells |= row j's (a callee's, or call2's) for each place row j
// may store; 1 when they grew, 2 when row i lacks one of row j's places
// (its places are not row j's joined).
@total fn mc_orrow(i: u64, j: u64) -> u64 {
    let nw = mc_n[16];
    let grew = 0;
    let w = 0;
    while w < nw && w < 2048 fuel 2048 {
        let xi = mc_fx(i, w);
        let xj = mc_fx(j, w);
        if xi < 524288 && xj < 524288 && mc_fw[xj] != 0 {
            let fi = mc_fw[xi];
            let fj = mc_fw[xj];
            if (fi | fj) != fi {
                return 2;
            }
            let ci = mc_fo[xi];
            let cj = mc_fo[xj];
            let m = fi;
            let k = 0;
            while m != 0 && k < 64 && ci < 1048576 && cj < 1048576 fuel 64 {
                if (m & 1) != 0 {
                    if ((fj >> k) & 1) != 0 {
                        let a = mc_st[ci];
                        let o = a | mc_st[cj];
                        if o != a {
                            mc_st[ci] = o;
                            grew = 1;
                        }
                        cj = cj + 1;
                    }
                    ci = ci + 1;
                }
                m = m >> 1;
                k = k + 1;
            }
        }
        w = w + 1;
    }
    return grew;
}

// Function i's own stores, "g = M.X" and "t[..] = M.X" in its body
// outside a fork's child branch (mc_childend, which stores the child's
// copy): fill 0 sets its row's places (every place without a body) and
// notes its call2s and child-only edges; fill 1 its cells' states (every
// state without a body).
@total fn mc_own(i: u64, fill: u64) -> u64 {
    if i >= n_fl || i >= SF_FN {
        return 0;
    }
    let full = 0;
    let s0 = sf_bs[i];
    let e = sf_be[i];
    if s0 == 0 || e > MAX_TOK || s0 >= e {
        s0 = 0;
        e = 0;
        full = T0_U64_MAX;
    }
    let nw = mc_n[16];
    let w = 0;
    while w < nw && w < 2048 fuel 2048 {
        let x = mc_fx(i, w);
        if x < 524288 {
            if fill == 0 {
                mc_fw[x] = full & mc_wmask(w);
            } else {
                let c = mc_fo[x];
                let n = mc_pop(mc_fw[x]);
                let k = 0;
                while k < n && c < 1048576 fuel 64 {
                    mc_st[c] = full;
                    c = c + 1;
                    k = k + 1;
                }
            }
        }
        w = w + 1;
    }
    if fill == 0 {
        mc_hc2[i] = 0;
        mc_child_edges(i, s0, e, i + 1);
    }
    let ce = 0;
    let t = s0;
    while t < e fuel MAX_TOK {
        if t >= ce {
            let c = mc_childend(t, s0, e);
            if c != 0 {
                ce = c;
            }
        }
        let v = tok_val[t];
        let ga = 0;
        let gp = 0;
        let pb = 0;
        if tok_kind[t] == TK_IDENT && v < SYM_CAP {
            ga = mc_ga[v];
            gp = mc_gp[v];
            pb = mc_abit[v];
        }
        if fill == 0 && v == S_CALL2 && tok_kind[t] == TK_IDENT && mc_c2ok(i) == 0 {
            mc_hc2[i] = 1;
        }
        if (ga != 0 || gp != 0) && mc_name(t) && t >= ce {
            let q0 = MAX_TOK;
            let id = 0;
            if ga != 0 && mc_isp(t + 1, P_LS) {
                let c = mc_close(t + 1, e);
                if c < MAX_TOK && mc_isp(c + 1, P_EQ) {
                    q0 = c + 1;
                    id = ga - 1;
                }
            } else if gp != 0 && mc_isp(t + 1, P_EQ) {
                q0 = t + 1;
                id = gp - 1;
            }
            if q0 < e && pb >= 1 {
                if fill == 0 {
                    let x = mc_fx(i, (pb - 1) / 64);
                    if x < 524288 {
                        mc_fw[x] = mc_fw[x] | (1 << ((pb - 1) % 64));
                    }
                } else {
                    let x = mc_cell(i, pb);
                    if x < 1048576 {
                        mc_st[x] = mc_st[x] | mc_sset(q0, e, id);
                    }
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// One pass over the call graph: each row joins its callees' (fill 0 their
// places, mc_frow_or; fill 1 their cells, mc_orrow), call2's row the
// address-taken functions', and a function that makes a call2 call2's
// row; the functions in order, or from the last when back (passes take
// turns, so a long chain of calls settles in a few whichever way its
// functions are ordered). The largest answer: 0, 1 (a row grew) or 2
// (mc_orrow's).
@total fn mc_flow(fill: u64, back: u64) -> u64 {
    let r2 = n_fl;
    let res = 0;
    let g = 0;
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        if mc_adr[i] != 0 {
            if fill == 0 {
                g = mc_frow_or(r2, i);
            } else {
                g = mc_orrow(r2, i);
            }
            if g > res {
                res = g;
            }
        }
        i = i + 1;
    }
    let n = 0;
    let ib = n_fl;
    while n < n_fl && n < SF_FN fuel SF_FN {
        i = n;
        if back != 0 && ib > 0 {
            ib = ib - 1;
            i = ib;
        }
        if mc_hc2[i] != 0 {
            if fill == 0 {
                g = mc_frow_or(i, r2);
            } else {
                g = mc_orrow(i, r2);
            }
            if g > res {
                res = g;
            }
        }
        let k = sf_ef[i];
        let ke = sf_eend(i);
        while k < ke && k < SF_MAXE fuel SF_MAXE {
            let j = sf_edge[k];
            if j < n_fl && mc_eskip[k] == 0 {
                if fill == 0 {
                    g = mc_frow_or(i, j);
                } else {
                    g = mc_orrow(i, j);
                }
                if g > res {
                    res = g;
                }
            }
            k = k + 1;
        }
        n = n + 1;
    }
    return res;
}

// The global places each function may store, and the states it may store
// in each (its stored-state summary): its own stores "g = M.X" and
// "t[..] = M.X", then its callees' to a fixed point over safety.tl's call
// graph. A call through a pointer (call2, unless the function is
// @modifies_assumed) runs a function whose address the program takes or
// code tl0c generated, which cannot name a place (a place's address is a
// read of it, 263): its summary is the address-taken functions' together.
// A function with no body may store every state of every place. The
// places settle first, then each row gets a cell per place it may store
// and the states settle over the same edges. When the places do not
// settle or their table is too small (mc_n[16] stays 0), every call may
// store every place; when the states do not or their cells do not fit
// (mc_n[13] stays 0), safety.tl's sf_mods decides alone.
@total fn mc_mods() -> u64 {
    let np = mc_n[1];
    mc_n[13] = 0;
    mc_n[16] = 0;
    let nw = 0;
    if np != 0 && np <= SYM_CAP {
        nw = (np + 63) / 64;
    }
    if nw != 0 && n_fl < SF_FN && (n_fl + 1) * nw <= 524288 {
        mc_n[16] = nw;
    }
    // the functions whose address is taken: a name a body or a global's
    // initialiser does not call (tokens outside every body but those of
    // a fn's header and the attributes before it)
    let t = 0;
    let d = 0;
    let hd = 0;
    let st = 1;
    while t < t0_n_tok && t < MAX_TOK fuel MAX_TOK {
        let v = tok_val[t];
        let k = tok_kind[t];
        if d == 0 && st != 0 {
            // a top-level item: only a var's tokens count
            hd = k != TK_IDENT || v != S_VAR;
            st = 0;
        }
        if k == TK_P && v == P_LB {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if k == TK_P && v == P_RB {
            if d > 0 {
                d = d - 1;
            }
            if d == 0 {
                st = 1;
            }
        } else if d == 0 && k == TK_P && v == P_SEMI {
            st = 1;
        }
        if k == TK_IDENT && v < SYM_CAP && (d > 0 || hd == 0) && mc_name(t) && mc_isp(t + 1, P_LP) == 0 && mc_isp(t + 1, P_DOT) == 0 {
            let f = sf_fi[v];
            if f != 0 && f <= SF_FN {
                mc_adr[f - 1] = 1;
            }
        }
        t = t + 1;
    }
    nw = mc_n[16];
    let r2 = n_fl;
    let w = 0;
    while w < nw && w < 2048 fuel 2048 {
        let x = mc_fx(r2, w);
        if x < 524288 {
            mc_fw[x] = 0;
        }
        w = w + 1;
    }
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        mc_own(i, 0);
        i = i + 1;
    }
    if nw == 0 {
        return 0;
    }
    let pass = 0;
    let changed = 1;
    while changed && pass < SF_MPASS fuel SF_MPASS {
        changed = mc_flow(0, pass % 2) != 0;
        pass = pass + 1;
    }
    if changed {
        mc_n[16] = 0;
        return 0;
    }
    // the cells: per row, one per place it may store, in place order
    let tot = 0;
    let r = 0;
    while r <= n_fl && r < SF_FN fuel SF_FN {
        w = 0;
        while w < nw && w < 2048 fuel 2048 {
            let x = mc_fx(r, w);
            if x < 524288 {
                mc_fo[x] = tot;
                if tot <= 1048576 {
                    tot = tot + mc_pop(mc_fw[x]);
                }
            }
            w = w + 1;
        }
        r = r + 1;
    }
    if tot > 1048576 {
        return 0;
    }
    mc_n[13] = np;
    w = 0;
    while w < nw && w < 2048 fuel 2048 {
        let x = mc_fx(r2, w);
        if x < 524288 {
            let c = mc_fo[x];
            let n = mc_pop(mc_fw[x]);
            let k = 0;
            while k < n && c < 1048576 fuel 64 {
                mc_st[c] = 0;
                c = c + 1;
                k = k + 1;
            }
        }
        w = w + 1;
    }
    i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        mc_own(i, 1);
        i = i + 1;
    }
    pass = 0;
    let res = 1;
    while res == 1 && pass < SF_MPASS fuel SF_MPASS {
        res = mc_flow(1, pass % 2);
        pass = pass + 1;
    }
    if res != 0 {
        mc_n[13] = 0;
    }
    return 0;
}

// The states a call of function j (SF_FN: call2) may store in key k's
// place: 0 (none: the call leaves it), its summary's states, or every
// state (T0_U64_MAX) without a summary, or for a slot by a global's name
// when the call may store that global.
@total fn mc_stk(j: u64, k: u64) -> u64 {
    if k >= 256 {
        return T0_U64_MAX;
    }
    let x = mc_kx[k];
    if x == 1 {
        return 0;
    }
    let c2ok = mc_c2ok(mc_n[7]);
    if j >= SF_FN && c2ok {
        return 0;
    }
    let base = mc_kb[k];
    let pb = 0;
    if base < SYM_CAP {
        pb = mc_abit[base];
    }
    if mc_n[13] == 0 || pb == 0 {
        if mc_may_k(j, k) {
            return T0_U64_MAX;
        }
        return 0;
    }
    let g = mc_ki[k];
    if x == 2 && g < SYM_CAP && gv_def[g] != 0 && (j >= SF_FN || mc_may_s(j, g)) {
        return T0_U64_MAX;
    }
    let r = j;
    if j >= SF_FN {
        r = n_fl;
    }
    if r > n_fl {
        return T0_U64_MAX;
    }
    if mc_fbit(r, pb) == 0 {
        return 0;
    }
    let c = mc_cell(r, pb);
    if c >= 1048576 {
        return T0_U64_MAX;
    }
    return mc_st[c];
}

// ---- @state(place, M.A | M.B) ----

// The position + 1 of parameter x of function j (0: none).
@total fn mc_param_pos(j: u64, x: u64) -> u64 {
    if j >= MAX_FN {
        return 0;
    }
    let t = fl_tok[j];
    if t >= MAX_TOK {
        return 0;
    }
    let c = mc_close(t, MAX_TOK);
    let k = 0;
    let n = 0;
    let q = t + 1;
    while q < c fuel MAX_TOK {
        if mc_tk(q) == TK_IDENT && mc_isp(q + 1, P_COLON) && (q == t + 1 || mc_isp(q - 1, P_COMMA)) {
            if n < MAX_TOK {
                n = n + 1;
            }
            if mc_tv(q) == x {
                k = n;
            }
        }
        q = q + 1;
    }
    return k;
}

// The attribute's ( at t: its place, then its states (60 when malformed);
// returns its ).
@total fn mc_state_attr(t: u64) -> u64 {
    if t >= MAX_TOK {
        return MAX_TOK;
    }
    let line = tok_line[t];
    let c = mc_close(t, MAX_TOK);
    let p = mc_tv(t + 1);
    if mc_tk(t + 1) != TK_IDENT || p >= SYM_CAP {
        if mc_err(60, line) {
            mc_m(16);
        }
        return c;
    }
    let id = 0;
    let x = 0;
    let q = t + 2;
    let g = mc_gp[p];
    let ga = mc_ga[p];
    if g != 0 {
        id = g - 1;
    } else if ga != 0 && mc_isp(q, P_LS) && mc_tk(q + 1) == TK_IDENT && mc_isp(q + 2, P_RS) {
        id = ga - 1;
        let xv = mc_tv(q + 1);
        if xv < SYM_CAP {
            x = xv + 1;
        }
        q = q + 3;
    }
    let ok = (g != 0 || x != 0) && mc_isp(q, P_COMMA);
    q = q + 1;
    let m = 0;
    let n = 0;
    while ok && q < c && n < 128 fuel 128 {
        n = n + 1;
        let b = mc_var(q, id);
        if b == 0 || b > 64 {
            ok = 0;
        } else {
            m = m | (1 << (b - 1));
        }
        q = q + 1;
        if q < c {
            if mc_isp(q, P_PIPE) == 0 {
                ok = 0;
            }
            q = q + 1;
        }
    }
    if ok == 0 || m == 0 || q != c {
        if mc_err(60, line) {
            mc_m(16);
        }
        return c;
    }
    let ne = mc_n[5];
    if ne >= 4096 {
        mc_lim(line);
        return c;
    }
    mc_sp[ne] = p;
    mc_sx[ne] = x;
    mc_sm[ne] = m;
    mc_sl[ne] = line;
    mc_n[5] = ne + 1;
    return c;
}

// The @state attributes over the program's tokens: each belongs to the
// fn it precedes.
@total fn mc_states() -> u64 {
    let d = 0;
    let t = 0;
    let p0 = mc_n[5];
    let it = 0;
    while it < MAX_TOK && t < t0_n_tok && t < MAX_TOK fuel MAX_TOK {
        it = it + 1;
        let k = tok_kind[t];
        let v = tok_val[t];
        if k == TK_P && v == P_LB {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if k == TK_P && v == P_RB {
            if d > 0 {
                d = d - 1;
            }
        } else if d == 0 && k == TK_P && v == P_SEMI {
            mc_n[5] = p0;
        } else if d == 0 && k == TK_P && v == P_AT && mc_tk(t + 1) == TK_IDENT && sf_word_of(mc_tv(t + 1) % SYM_CAP) == 54 && mc_isp(t + 2, P_LP) {
            let c = mc_state_attr(t + 2);
            if c > t {
                t = c;
            }
        } else if d == 0 && k == TK_IDENT && v == S_FN && mc_tk(t + 1) == TK_IDENT {
            let f = mc_tv(t + 1);
            let n = mc_n[5];
            if f < SYM_CAP && n > p0 && n <= 4096 {
                let j1 = sf_fi[f];
                if j1 != 0 && j1 <= SF_FN {
                    let j = j1 - 1;
                    mc_sfst[j] = p0 + 1;
                    mc_sfn[j] = n - p0;
                    let q = p0;
                    while q < n && q < 4096 fuel 4096 {
                        let x = mc_sx[q];
                        if x != 0 {
                            let pos = mc_param_pos(j, x - 1);
                            if pos == 0 && mc_err(60, mc_sl[q]) {
                                mc_m(16);
                            }
                            mc_sx[q] = pos;
                        }
                        q = q + 1;
                    }
                }
            }
            p0 = mc_n[5];
        }
        if t < MAX_TOK {
            t = t + 1;
        }
    }
    return 0;
}

// The first token of argument pos (1-based) of the call whose ( is at t
// and ) at c, or c when there is none.
@total fn mc_arg(t: u64, c: u64, pos: u64) -> u64 {
    if t >= MAX_TOK || c > MAX_TOK {
        return c;
    }
    let a = t + 1;
    let n = 1;
    while n < pos && n < 256 && a < c fuel 256 {
        let f = mc_find(a, c, P_COMMA);
        if f >= MAX_TOK {
            return c;
        }
        a = f + 1;
        n = n + 1;
    }
    if a >= c {
        return c;
    }
    return a;
}

// The first entry of function j's @state list and its end.
@total fn mc_sfirst(j: u64) -> u64 {
    if j >= SF_FN {
        return 0;
    }
    let f = mc_sfst[j];
    if f == 0 || f > 4096 {
        return 0;
    }
    return f - 1;
}

@total fn mc_send(j: u64) -> u64 {
    if j >= SF_FN {
        return 0;
    }
    let f = mc_sfst[j];
    let n = mc_sfn[j];
    if f == 0 || f > 4096 || n > 4096 {
        return 0;
    }
    return f - 1 + n;
}

// The machine of @state entry q's place.
@total fn mc_smach(q: u64) -> u64 {
    if q >= 4096 {
        return 0;
    }
    let p = mc_sp[q];
    if p >= SYM_CAP {
        return 0;
    }
    let g = mc_gp[p];
    if g != 0 {
        return g - 1;
    }
    let ga = mc_ga[p];
    if ga != 0 {
        return ga - 1;
    }
    return 0;
}

// The key @state entry q names at the call whose ( is at t and ) at c
// (+ 1; 0: none, any state), made with add.
@total fn mc_skey(q: u64, t: u64, c: u64, add: u64) -> u64 {
    if q >= 4096 {
        return 0;
    }
    let p = mc_sp[q];
    let line = mc_line(t);
    if p >= SYM_CAP {
        return 0;
    }
    let id = mc_smach(q);
    if mc_sx[q] == 0 {
        if mc_gp[p] == 0 {
            return 0;
        }
        if add {
            mc_kadd(p, 0, 0, id, line);
        }
        return mc_kfind(p, 0, 0);
    }
    if mc_ga[p] == 0 {
        return 0;
    }
    let a = mc_arg(t, c, mc_sx[q]);
    if a >= MAX_TOK {
        return 0;
    }
    let b = mc_find(a, c, P_COMMA);
    if b != a + 1 {
        return 0;
    }
    let x = 0;
    if mc_tk(a) == TK_IDENT {
        x = 2;
    } else if mc_tk(a) == TK_NUM {
        x = 3;
    } else {
        return 0;
    }
    if add {
        mc_kadd(p, x, mc_tv(a), id, line);
    }
    return mc_kfind(p, x, mc_tv(a));
}

// ---- the walk ----

// The name token of parameter pos (1-based) of function j, or MAX_TOK.
@total fn mc_param_tok(j: u64, pos: u64) -> u64 {
    if j >= MAX_FN || pos == 0 {
        return MAX_TOK;
    }
    let t = fl_tok[j];
    if t >= MAX_TOK {
        return MAX_TOK;
    }
    let c = mc_close(t, MAX_TOK);
    let n = 0;
    let q = t + 1;
    while q < c fuel MAX_TOK {
        if mc_tk(q) == TK_IDENT && mc_isp(q + 1, P_COLON) && (q == t + 1 || mc_isp(q - 1, P_COMMA)) {
            n = n + 1;
            if n == pos {
                return q;
            }
        }
        q = q + 1;
    }
    return MAX_TOK;
}

// Lending: whether argument pos of the call whose name is at t, the
// tokens [a, f), is a whole place of machine id that the callee only
// compares or matches: its parameter there has the place's machine type
// and its body never stores it (the callee's walk holds the rest: its
// reads of the parameter are 263's, a pass on is lending again, no
// return of it). The callee's known set for it is every state; nothing it
// learns flows back.
@total fn mc_lend(t: u64, pos: u64, a: u64, f: u64) -> u64 {
    let f1 = mc_callee(t);
    if f1 == 0 || f1 > SF_FN || f > MAX_TOK {
        return 0;
    }
    let j = f1 - 1;
    if mc_place(a, 0) == 0 || mc_pl[3] != f || mc_pl[6] != 0 {
        return 0;
    }
    let id = mc_pl[1];
    let q = mc_param_tok(j, pos);
    if q >= MAX_TOK || mc_marked(q) != id + 1 {
        return 0;
    }
    let x = tok_val[q];
    let b = sf_bs[j];
    let e = sf_be[j];
    if b == 0 || e > MAX_TOK || b >= e {
        return 0;
    }
    let u = b;
    while u < e fuel MAX_TOK {
        if tok_kind[u] == TK_IDENT && tok_val[u] == x && mc_name(u) && (mc_isp(u + 1, P_EQ) || (u > 0 && mc_iskw(u - 1, S_LET))) {
            return 0;
        }
        u = u + 1;
    }
    return 1;
}

// The call at t (its ( at t + 1, its ) at c) with state set s: 264 for a
// callee's @state, then each place it may store may also hold the states
// its summary stores there (mc_stk; every state without one). The
// callee's own stores were checked from its entry set (every state, or
// its @state), which holds every state a caller can reach it in.
@total fn mc_call(t: u64, c: u64, s: u64) -> u64 {
    let f = mc_callee(t);
    if f == 0 {
        return 0;
    }
    let j = f - 1;
    let v = mc_tv(t);
    let q = mc_sfirst(j);
    let qe = mc_send(j);
    while q < qe && q < 4096 fuel 4096 {
        let k1 = mc_skey(q, t + 1, c, 0);
        let id = mc_smach(q);
        let have = mc_full(id);
        if k1 != 0 {
            have = mc_get(s, k1 - 1);
        }
        let want = mc_sm[q];
        if (have & (want ^ T0_U64_MAX)) != 0 && mc_err(264, mc_line(t)) {
            mc_m(12);
            en_sym(v);
            mc_m(13);
            en_sym(mc_sp[q] % SYM_CAP);
            mc_m(14);
            mc_say(id, want);
            mc_m(15);
            mc_say(id, have);
        }
        q = q + 1;
    }
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        let m = mc_stk(j, k);
        let h = mc_get(s, k);
        if m != 0 && h != 0 {
            mc_put(s, k, (h | m) & mc_full(mc_km[k]));
        }
        k = k + 1;
    }
    return 0;
}

// The expression [a, e) with state set s: its reads (263) and calls. A
// comparison of a place with a state may stand anywhere: in a condition
// it narrows (mc_atom_d), elsewhere it is a 0/1 value (a let, an argument,
// a return), the code a u64 flag's compare makes, which narrows nothing.
@rec(ASM_MAX_DEPTH) fn mc_expr_d(dep: u64, a: u64, e: u64, s: u64) -> u64 {
    if dep == 0 {
        return mc_lim(mc_line(a));
    }
    if e > MAX_TOK {
        return 0;
    }
    let t = a;
    let it = 0;
    while it < MAX_TOK && t < e fuel MAX_TOK {
        it = it + 1;
        let n = t + 1;
        if mc_callee(t) != 0 {
            let c = mc_close(t + 1, e);
            // the arguments: a lent place (mc_lend) only has its index read
            let a1 = t + 2;
            let pos = 1;
            while a1 < c && pos < 256 fuel 256 {
                let f = mc_find(a1, c, P_COMMA);
                if mc_lend(t, pos, a1, f) {
                    let i0 = mc_pl[4];
                    let i1 = mc_pl[5];
                    if i1 > i0 {
                        mc_expr_d(dep - 1, i0, i1, s);
                    }
                } else {
                    mc_expr_d(dep - 1, a1, f, s);
                }
                a1 = f + 1;
                pos = pos + 1;
            }
            if a1 < c {
                mc_expr_d(dep - 1, a1, c, s);
            }
            mc_call(t, c, s);
            n = c + 1;
        } else if mc_place(t, 0) {
            let id = mc_pl[1];
            let t1 = mc_pl[3];
            let bare = mc_pl[6];
            let i0 = mc_pl[4];
            let i1 = mc_pl[5];
            if i1 > i0 {
                mc_expr_d(dep - 1, i0, i1, s);
            }
            let ok = 0;
            if bare == 0 {
                ok = mc_ctx_ok(t, t1, a, e, id);
            }
            if ok == 0 {
                let ln = mc_line(t);
                if mc_err(263, ln) {
                    en_sym(mc_tv(t));
                    mc_m(11);
                }
            }
            if t1 > t {
                n = t1;
            }
        }
        t = n;
    }
    return 0;
}

// A comparison [a, e) of a place (or a match's hidden scrutinee) with a
// state: mc_ck, mc_cv, mc_cop.
@total fn mc_cmp(a: u64, e: u64) -> u64 {
    mc_cm[0] = 0;
    if a >= MAX_TOK || e > MAX_TOK {
        return 0;
    }
    let v = tok_val[a];
    if tok_kind[a] == TK_IDENT && v < SYM_CAP && mc_alss[v] == mc_n[6] && mc_als[v] != 0 {
        let k1 = mc_als[v];
        if k1 != 0 && k1 <= 256 && a + 3 == e && mc_eqop(a + 1) {
            let b = mc_var(a + 2, mc_km[k1 - 1]);
            if b != 0 {
                mc_cm[0] = k1;
                mc_cm[1] = b;
                mc_cm[2] = mc_tv(a + 1);
                return 1;
            }
        }
        return 0;
    }
    if mc_place(a, 0) {
        let pe = mc_pl[3];
        let pk = mc_pl[0];
        let pm = mc_pl[1];
        if pk != 0 && pe < MAX_TOK && pe + 2 == e && mc_relop(pe, pm) {
            let b = mc_var(pe + 1, pm);
            if b != 0 {
                mc_cm[0] = pk;
                mc_cm[1] = b;
                mc_cm[2] = mc_tv(pe);
                return 1;
            }
        }
        return 0;
    }
    if a + 3 <= e && mc_isrel(a + 1) && mc_place(a + 2, 0) {
        let pk = mc_pl[0];
        let pm = mc_pl[1];
        if pk != 0 && mc_pl[3] == e && mc_relop(a + 1, pm) {
            let b = mc_var(a, pm);
            if b != 0 {
                mc_cm[0] = pk;
                mc_cm[1] = b;
                mc_cm[2] = mc_flip(mc_tv(a + 1));
                return 1;
            }
        }
    }
    return 0;
}




@rec(ASM_MAX_DEPTH) fn mc_atom_d(dep: u64, a: u64, e: u64, i: u64, th: u64, el: u64) -> u64 {
    if dep == 0 {
        return mc_lim(mc_line(a));
    }
    if e > MAX_TOK || a >= MAX_TOK {
        return 0;
    }
    if e > a + 1 && mc_isp(a, P_LP) && mc_close(a, e) == e - 1 {
        return mc_cond_d(dep - 1, a + 1, e - 1, i, th, el);
    }
    if e > a + 2 && mc_isp(a, P_BANG) && mc_isp(a + 1, P_LP) && mc_close(a + 1, e) == e - 1 {
        return mc_cond_d(dep - 1, a + 2, e - 1, i, el, th);
    }
    mc_copy(th, i);
    mc_expr_d(ASM_MAX_DEPTH, a, e, th);
    mc_copy(el, th);
    if mc_cmp(a, e) {
        let k1 = mc_cm[0];
        let m = mc_bit(mc_cm[1]);
        if k1 != 0 && k1 <= 256 && m != 0 && mc_cm[2] != P_EQEQ && mc_cm[2] != P_NE {
            m = mc_opmask(mc_km[k1 - 1], mc_cm[2], mc_cm[1]);
        }
        if k1 != 0 && k1 <= 256 && m != 0 {
            let k = k1 - 1;
            let yes = th;
            let no = el;
            if mc_cm[2] == P_NE {
                yes = el;
                no = th;
            }
            mc_put(yes, k, mc_get(yes, k) & m);
            mc_put(no, k, mc_get(no, k) & (m ^ T0_U64_MAX));
        }
    }
    return 0;
}

@rec(ASM_MAX_DEPTH) fn mc_conj_d(dep: u64, a: u64, e: u64, i: u64, th: u64, el: u64) -> u64 {
    if dep == 0 {
        return mc_lim(mc_line(a));
    }
    if e > MAX_TOK {
        return 0;
    }
    let line = mc_line(a);
    let o = mc_find(a, e, P_ANDAND);
    if o >= e {
        return mc_atom_d(dep - 1, a, e, i, th, el);
    }
    let cur = mc_slot(line);
    let t2 = mc_slot(line);
    let f2 = mc_slot(line);
    mc_copy(cur, i);
    mc_bot(el);
    let p = a;
    let it = 0;
    while it < MAX_TOK && p < e fuel MAX_TOK {
        it = it + 1;
        let q = mc_find(p, e, P_ANDAND);
        mc_atom_d(dep - 1, p, q, cur, t2, f2);
        mc_join(el, f2);
        mc_copy(cur, t2);
        if q >= e {
            p = e;
        } else {
            p = q + 1;
        }
    }
    mc_copy(th, cur);
    mc_free(3);
    return 0;
}

// The condition [a, e) from set i: the sets where it holds (th) and
// where it does not (el).
@rec(ASM_MAX_DEPTH) fn mc_cond_d(dep: u64, a: u64, e: u64, i: u64, th: u64, el: u64) -> u64 {
    if dep == 0 {
        return mc_lim(mc_line(a));
    }
    if e > MAX_TOK {
        return 0;
    }
    let line = mc_line(a);
    let o = mc_find(a, e, P_OROR);
    if o >= e {
        return mc_conj_d(dep - 1, a, e, i, th, el);
    }
    let cur = mc_slot(line);
    let t2 = mc_slot(line);
    let f2 = mc_slot(line);
    mc_copy(cur, i);
    mc_bot(th);
    let p = a;
    let it = 0;
    while it < MAX_TOK && p < e fuel MAX_TOK {
        it = it + 1;
        let q = mc_find(p, e, P_OROR);
        mc_conj_d(dep - 1, p, q, cur, t2, f2);
        mc_join(th, t2);
        mc_copy(cur, f2);
        if q >= e {
            p = e;
        } else {
            p = q + 1;
        }
    }
    mc_copy(el, cur);
    mc_free(3);
    return 0;
}

// The machine + 1 function i returns (fn f() -> M), or 0.
@total fn mc_fret(i: u64) -> u64 {
    if i >= MAX_FN || i >= SF_FN {
        return 0;
    }
    let y = fl_sym[i];
    if y >= SYM_CAP {
        return 0;
    }
    return mc_frs[y];
}

// The states the value [t, q) (a store's right side, a let's, a return's)
// gives a place of machine id when it is no state: a whole place of the
// same machine (a parameter, a local, a global, a slot), the states it
// may hold in set s (every state where s holds none for it), its index
// read; or a call of a function that returns the machine, the states its
// returns give (every state before it was walked: mc_check walks such
// functions first), its arguments read and its stores joined. 0 when it
// is neither: a number, a computed value, another machine's place, a
// plain function's result (261 at a store, a read as a value at a return).
@total fn mc_srcset(t: u64, q: u64, id: u64, s: u64) -> u64 {
    if t >= MAX_TOK || q > MAX_TOK || t >= q {
        return 0;
    }
    let all = mc_full(id);
    let f = mc_callee(t);
    if f != 0 {
        if f > SF_FN || mc_close(t + 1, q) + 1 != q || mc_fret(f - 1) != id + 1 {
            return 0;
        }
        mc_expr_d(ASM_MAX_DEPTH, t, q, s);
        let r = 0;
        if mc_rsd[f - 1] != 0 {
            r = mc_rs[f - 1] & all;
        }
        if r == 0 {
            return all;
        }
        return r;
    }
    if mc_place(t, 0) == 0 || mc_pl[3] != q || mc_pl[6] != 0 || mc_pl[1] != id {
        return 0;
    }
    let k1 = mc_pl[0];
    let i0 = mc_pl[4];
    let i1 = mc_pl[5];
    if i1 > i0 {
        mc_expr_d(ASM_MAX_DEPTH, i0, i1, s);
    }
    if k1 == 0 || k1 > 256 {
        return all;
    }
    let m = mc_get(s, k1 - 1) & all;
    if m == 0 {
        return all;
    }
    return m;
}

// The store "place = rhs" (the place at t with mc_place's answer k1, id,
// base; its = at q0, the ; at q) with state set s. The right side is one
// of the machine's states, or a value of the same machine (mc_srcset: a
// place, a parameter or local, a call of a function returning it), whose
// every state must be reachable by an edge from every state the place may
// hold.
@total fn mc_store(t: u64, q0: u64, q: u64, s: u64, k1: u64, id: u64, base: u64) -> u64 {
    if q0 >= MAX_TOK {
        return 0;
    }
    let line = mc_line(t);
    let m = 0;
    if q == q0 + 2 {
        m = mc_bit(mc_var(q0 + 1, id));
    }
    if m == 0 {
        m = mc_srcset(q0 + 1, q, id, s);
    }
    if m == 0 {
        if mc_err(261, line) {
            en_sym(base % SYM_CAP);
            mc_m(7);
        }
        return 0;
    }
    let have = mc_full(id);
    if k1 != 0 {
        have = mc_get(s, k1 - 1);
    }
    // the first target some state the place may hold has no edge to
    let bad = 0;
    let tb = 0;
    let r = 0;
    while r < 64 && bad == 0 fuel 64 {
        if ((m >> r) & 1) != 0 {
            let into = mc_into(id, r);
            if mc_n[18] != 0 {
                into = into | mc_into_t(id, r);
            }
            bad = have & (into ^ T0_U64_MAX);
            tb = r;
        }
        r = r + 1;
    }
    if bad != 0 && mc_err(262, line) {
        let a = 0;
        while a < 63 && ((bad >> a) & 1) == 0 fuel 64 {
            a = a + 1;
        }
        mc_m(8);
        en_sym(base % SYM_CAP);
        mc_m(9);
        mc_say(id, 1 << a);
        mc_m(10);
        mc_say(id, 1 << tb);
    }
    if k1 != 0 && mc_get(s, k1 - 1) != 0 {
        mc_put(s, k1 - 1, m);
    }
    // another slot of the array may be this one by another name
    let lit = 0;
    if k1 != 0 && k1 <= 256 && mc_kx[k1 - 1] == 3 {
        lit = 1;
    }
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        if k + 1 != k1 && mc_kb[k] == base && (mc_kx[k] == 2 || mc_kx[k] == 3) {
            let other = 0;
            if lit != 0 && mc_kx[k] == 3 && k1 != 0 && k1 <= 256 && mc_ki[k1 - 1] != mc_ki[k] {
                other = 1;
            }
            let h = mc_get(s, k);
            if other == 0 && h != 0 {
                mc_put(s, k, h | m);
            }
        }
        k = k + 1;
    }
    return 0;
}

// Whether the statement [t, q) is a call that never returns.
@total fn mc_noret(t: u64, q: u64) -> u64 {
    if t >= MAX_TOK || q > MAX_TOK || mc_tk(t) != TK_IDENT || mc_isp(t + 1, P_LP) == 0 {
        return 0;
    }
    if q == 0 || mc_close(t + 1, q) != q - 1 {
        return 0;
    }
    let v = tok_val[t];
    if v >= SYM_CAP {
        return 0;
    }
    return v == S_EXIT || en_noret[v] != 0 || ses_noret[v] != 0;
}





// if c { .. } [else if .. | else { .. }] at t with set s.
@rec(ASM_MAX_DEPTH) fn mc_if_d(dep: u64, t: u64, e: u64, s: u64) -> u64 {
    if dep == 0 {
        mc_lim(mc_line(t));
        return MAX_TOK;
    }
    if e > MAX_TOK || t >= e {
        return MAX_TOK;
    }
    let line = mc_line(t);
    let lb = mc_find(t + 1, e, P_LB);
    if lb >= e {
        return e;
    }
    let rb = mc_close(lb, e);
    let th = mc_slot(line);
    let el = mc_slot(line);
    mc_cond_d(ASM_MAX_DEPTH, t + 1, lb, s, th, el);
    mc_stmts_d(dep - 1, lb + 1, rb, th);
    let n = e;
    if rb < e {
        n = rb + 1;
    }
    if n + 1 < e && mc_iskw(n, S_ELSE) {
        if mc_iskw(n + 1, S_IF) {
            n = mc_if_d(dep - 1, n + 1, e, el);
        } else if mc_isp(n + 1, P_LB) {
            let c = mc_close(n + 1, e);
            mc_stmts_d(dep - 1, n + 2, c, el);
            n = e;
            if c < e {
                n = c + 1;
            }
        }
    }
    mc_copy(s, th);
    mc_join(s, el);
    mc_free(2);
    return n;
}

// Whether every key's states in set a are in set b.
@total fn mc_within(a: u64, b: u64) -> u64 {
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        if (mc_get(a, k) & (mc_get(b, k) ^ T0_U64_MAX)) != 0 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// while c [fuel f] { .. } at t with set s. The head's set is the entry's
// joined with what the body's end and its continues bring back, iterated
// to a fixed point (each round adds a state to some key, or it is done;
// past 64 rounds every key at the head holds every state, a fixed point
// too); after the loop, s is where the condition fails joined with the
// body's breaks (exhausted fuel traps: it leaves no path).
@rec(ASM_MAX_DEPTH) fn mc_while_d(dep: u64, t: u64, e: u64, s: u64) -> u64 {
    if dep == 0 {
        mc_lim(mc_line(t));
        return MAX_TOK;
    }
    if e > MAX_TOK || t >= e {
        return MAX_TOK;
    }
    let line = mc_line(t);
    let lb = mc_find(t + 1, e, P_LB);
    if lb >= e {
        return e;
    }
    let rb = mc_close(lb, e);
    let fu = mc_findw(t + 1, lb, S_FUEL);
    let hd = mc_slot(line);
    let th = mc_slot(line);
    let el = mc_slot(line);
    let bk = mc_slot(line);
    let cn = mc_slot(line);
    let ob = mc_n[14];
    let oc = mc_n[15];
    mc_n[14] = bk + 1;
    mc_n[15] = cn + 1;
    mc_copy(hd, s);
    let done = 0;
    let round = 0;
    while done == 0 && round < 66 fuel 66 {
        round = round + 1;
        if round == 66 {
            let k = 0;
            while k < mc_n[8] && k < 256 fuel 256 {
                mc_forget(hd, k);
                k = k + 1;
            }
        }
        mc_bot(bk);
        mc_bot(cn);
        mc_cond_d(ASM_MAX_DEPTH, t + 1, fu, hd, th, el);
        if fu < lb {
            mc_expr_d(ASM_MAX_DEPTH, fu + 1, lb, hd);
        }
        mc_stmts_d(dep - 1, lb + 1, rb, th);
        mc_join(th, cn);
        if mc_within(th, hd) || round == 66 {
            done = 1;
        } else {
            mc_join(hd, th);
        }
    }
    mc_copy(s, el);
    mc_join(s, bk);
    mc_n[14] = ob;
    mc_n[15] = oc;
    mc_free(5);
    if rb < e {
        return rb + 1;
    }
    return e;
}

// One statement at t (in a block ending at e): the token after it.
@rec(ASM_MAX_DEPTH) fn mc_stmt_d(dep: u64, t: u64, e: u64, s: u64) -> u64 {
    if dep == 0 {
        mc_lim(mc_line(t));
        return MAX_TOK;
    }
    if e > MAX_TOK || t >= e {
        return MAX_TOK;
    }
    if mc_iskw(t, S_IF) {
        return mc_if_d(dep - 1, t, e, s);
    }
    if mc_iskw(t, S_WHILE) {
        return mc_while_d(dep - 1, t, e, s);
    }
    if mc_isp(t, P_LB) {
        let c = mc_close(t, e);
        mc_stmts_d(dep - 1, t + 1, c, s);
        return c + 1;
    }
    let q = mc_find(t, e, P_SEMI);
    if mc_iskw(t, S_RETURN) || mc_iskw(t, S_BREAK) || mc_iskw(t, S_CONTINUE) {
        // a function that returns a machine: what its returns give
        let fn1 = mc_n[7];
        let fr = 0;
        if mc_iskw(t, S_RETURN) && q > t + 1 {
            fr = mc_fret(fn1);
        }
        if fr != 0 && fn1 < SF_FN {
            let m = 0;
            if q == t + 2 {
                m = mc_bit(mc_var(t + 1, fr - 1));
            }
            if m == 0 {
                m = mc_srcset(t + 1, q, fr - 1, s);
            }
            if m == 0 {
                mc_expr_d(ASM_MAX_DEPTH, t + 1, q, s);
                m = mc_full(fr - 1);
            }
            mc_rs[fn1] = mc_rs[fn1] | m;
        } else {
            mc_expr_d(ASM_MAX_DEPTH, t + 1, q, s);
        }
        // a break's set joins the loop's exit, a continue's its head
        let to = 0;
        if mc_iskw(t, S_BREAK) {
            to = mc_n[14];
        } else if mc_iskw(t, S_CONTINUE) {
            to = mc_n[15];
        }
        if to != 0 {
            mc_join(to - 1, s);
        }
        mc_bot(s);
        return q + 1;
    }
    if mc_iskw(t, S_LET) {
        let x = mc_tv(t + 1);
        let q0 = mc_find(t + 2, q, P_EQ);
        if x >= SYM_CAP || q0 >= q {
            return q + 1;
        }
        let id1 = mc_marked(t + 1);
        if id1 == 0 && mc_lss[x] == mc_n[6] && mc_lsm[x] != 0 && mc_place(q0 + 1, 0) && mc_pl[3] == q && mc_pl[6] == 0 && mc_pl[1] + 1 == mc_lsm[x] {
            // a copy of a place (mc_func): a local of its machine
            id1 = mc_lsm[x];
        }
        if mc_hid[x] != 0 && mc_place(q0 + 1, 0) {
            let pk = mc_pl[0];
            if mc_pl[3] == q && pk != 0 && mc_pl[6] == 0 {
                // a match's hidden scrutinee: its compares are the place's
                mc_als[x] = pk;
                mc_alss[x] = mc_n[6];
                return q + 1;
            }
        }
        if id1 != 0 {
            mc_lsm[x] = id1;
            mc_lss[x] = mc_n[6];
            let m = 0;
            if q == q0 + 2 {
                m = mc_bit(mc_var(q0 + 1, id1 - 1));
            }
            if m == 0 {
                m = mc_srcset(q0 + 1, q, id1 - 1, s);
            }
            if m == 0 {
                if mc_err(261, mc_line(t)) {
                    en_sym(x);
                    mc_m(7);
                }
                return q + 1;
            }
            let k1 = mc_kadd(x, 1, 0, id1 - 1, mc_line(t));
            if k1 != 0 && mc_get(s, k1 - 1) != 0 {
                mc_put(s, k1 - 1, m);
            }
            return q + 1;
        }
        mc_expr_d(ASM_MAX_DEPTH, q0 + 1, q, s);
        mc_killx(x, s);
        return q + 1;
    }
    let q0 = mc_find(t, q, P_EQ);
    if q0 < q {
        if mc_place(t, 0) && mc_pl[3] == q0 {
            let i0 = mc_pl[4];
            let i1 = mc_pl[5];
            let pk = mc_pl[0];
            let pm = mc_pl[1];
            let pb = mc_pl[2];
            // a bare array name: EN_MAXE, which no enum id reaches
            if mc_pl[6] {
                pm = EN_MAXE;
            }
            if i1 > i0 {
                mc_expr_d(ASM_MAX_DEPTH, i0, i1, s);
            }
            if pm == EN_MAXE {
                if mc_err(261, mc_line(t)) {
                    en_sym(pb % SYM_CAP);
                    mc_m(7);
                }
                return q + 1;
            }
            mc_store(t, q0, q, s, pk, pm, pb);
            return q + 1;
        }
        mc_expr_d(ASM_MAX_DEPTH, t, q0, s);
        mc_expr_d(ASM_MAX_DEPTH, q0 + 1, q, s);
        if q0 == t + 1 && mc_tk(t) == TK_IDENT {
            mc_killx(mc_tv(t), s);
        }
        return q + 1;
    }
    mc_expr_d(ASM_MAX_DEPTH, t, q, s);
    if mc_noret(t, q) {
        mc_bot(s);
    }
    return q + 1;
}

// The statements of [a, e) with state set s.
@rec(ASM_MAX_DEPTH) fn mc_stmts_d(dep: u64, a: u64, e: u64, s: u64) -> u64 {
    if dep == 0 {
        return mc_lim(mc_line(a));
    }
    if e > MAX_TOK {
        return 0;
    }
    let t = a;
    let it = 0;
    while it < MAX_TOK && t < e fuel MAX_TOK {
        it = it + 1;
        let n = mc_stmt_d(dep - 1, t, e, s);
        if n <= t {
            n = t + 1;
        }
        t = n;
    }
    return 0;
}

// Function i: its places, its entry set, its body.
@total fn mc_func(i: u64) -> u64 {
    if i >= SF_FN || i >= MAX_FN {
        return 0;
    }
    let b = sf_bs[i];
    let e = sf_be[i];
    let f0 = fl_tok[i];
    if b == 0 || e <= b || e >= MAX_TOK || f0 >= b {
        return 0;
    }
    let st = mc_n[6];
    if st >= T0_U64_MAX {
        return 0;
    }
    mc_n[6] = st + 1;
    mc_n[7] = i;
    mc_n[18] = mc_testok(i);
    mc_n[8] = 0;
    mc_n[9] = 0;
    mc_rs[i] = 0;
    // machine-typed parameters and locals
    let q = 0;
    while q < mc_n[2] && q < 65536 fuel 65536 {
        let lt = mc_lt[q];
        if lt >= f0 && lt < e {
            let x = mc_tv(lt);
            if x < SYM_CAP {
                mc_lsm[x] = mc_lm[q] + 1;
                mc_lss[x] = mc_n[6];
            }
        }
        q = q + 1;
    }
    // parameters and lets that shadow a global place
    let t = f0;
    while t < e fuel MAX_TOK {
        let v = tok_val[t];
        if tok_kind[t] == TK_IDENT && v < SYM_CAP && (mc_gp[v] != 0 || mc_ga[v] != 0) && mc_marked(t) == 0 {
            if (t < b && mc_isp(t + 1, P_COLON)) || (t > 0 && mc_iskw(t - 1, S_LET)) {
                mc_shs[v] = mc_n[6];
            }
        }
        t = t + 1;
    }
    // copies: "let x = P;", P a whole place, makes x a local of P's
    // machine (it holds P's states there: mc_srcset), its reads a place's
    t = b + 1;
    while t < e fuel MAX_TOK {
        if mc_iskw(t, S_LET) && mc_tk(t + 1) == TK_IDENT && mc_isp(t + 2, P_EQ) {
            let x = mc_tv(t + 1);
            let q4 = mc_find(t + 3, e, P_SEMI);
            if x < SYM_CAP && mc_gp[x] == 0 && mc_ga[x] == 0 && mc_place(t + 3, 0) && mc_pl[3] == q4 && mc_pl[6] == 0 && mc_marked(t + 1) == 0 {
                mc_lsm[x] = mc_pl[1] + 1;
                mc_lss[x] = mc_n[6];
            }
        }
        t = t + 1;
    }
    // the places the body names, and those its calls' @state name
    t = b + 1;
    while t < e fuel MAX_TOK {
        let f = mc_callee(t);
        if mc_place(t, 1) == 0 && f != 0 {
            let c = mc_close(t + 1, e);
            let q2 = mc_sfirst(f - 1);
            let qe = mc_send(f - 1);
            while q2 < qe && q2 < 4096 fuel 4096 {
                mc_skey(q2, t + 1, c, 1);
                q2 = q2 + 1;
            }
        }
        t = t + 1;
    }
    // its own @state: those places hold only the declared states on entry
    let s = mc_slot(mc_line(b));
    let k = 0;
    while k < mc_n[8] && k < 256 fuel 256 {
        mc_put(s, k, mc_full(mc_km[k]));
        k = k + 1;
    }
    let q3 = mc_sfirst(i);
    let qe3 = mc_send(i);
    while q3 < qe3 && q3 < 4096 fuel 4096 {
        let p = mc_sp[q3];
        let pos = mc_sx[q3];
        let id = mc_smach(q3);
        let k1 = 0;
        if p < SYM_CAP && pos == 0 && mc_gp[p] != 0 {
            k1 = mc_kadd(p, 0, 0, id, mc_line(b));
        } else if p < SYM_CAP && pos != 0 && mc_ga[p] != 0 {
            let a = mc_arg(f0, mc_close(f0, b), pos);
            k1 = mc_kadd(p, 2, mc_tv(a), id, mc_line(b));
        }
        if k1 != 0 {
            mc_put(s, k1 - 1, mc_get(s, k1 - 1) & mc_sm[q3]);
        }
        q3 = q3 + 1;
    }
    mc_stmts_d(ASM_MAX_DEPTH, b + 1, e, s);
    mc_n[9] = 0;
    mc_rsd[i] = 1;
    return 0;
}

// From tl0c/units.tl un_check (sf_passes): every function of a program
// that declares a machine; the first error stops the compiler.
fn mc_check() -> u64 {
    if mc_n[0] == 0 {
        return 0;
    }
    // the places, by their symbols before and after tl0c/scope.tl
    let y = 0;
    while y < n_sym && y < SYM_CAP fuel SYM_CAP {
        let g = en_gv[y];
        let a = en_gae[y];
        let ys = y;
        if sc_file[y] != 0 && sc_new[y] < SYM_CAP {
            ys = sc_new[y];
        }
        let pl = 0;
        if g != 0 && g <= EN_MAXE && mc_is[g - 1] != 0 {
            mc_gp[y] = g;
            mc_gp[ys] = g;
            pl = 1;
        }
        if a != 0 && a <= EN_MAXE && mc_is[a - 1] != 0 {
            mc_ga[y] = a;
            mc_ga[ys] = a;
            pl = 1;
        }
        let fr = en_fret[y];
        if fr != 0 && fr <= EN_MAXE && mc_is[fr - 1] != 0 {
            mc_frs[y] = fr;
            mc_frs[ys] = fr;
        }
        if pl != 0 && mc_abit[y] == 0 {
            let na = mc_n[1];
            if na < SYM_CAP {
                mc_n[1] = na + 1;
            }
            mc_abit[y] = mc_n[1];
            mc_abit[ys] = mc_n[1];
        }
        y = y + 1;
    }
    mc_mods();
    mc_states();
    // the functions that return a machine first: a caller that stores or
    // binds one's result takes the states its returns give (mc_srcset)
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        if mc_fret(i) != 0 {
            mc_func(i);
        }
        i = i + 1;
    }
    i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        if mc_fret(i) == 0 {
            mc_func(i);
        }
        i = i + 1;
    }
    if mc_n[10] != 0 {
        en_end();
    }
    return 0;
}
