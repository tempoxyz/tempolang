// tl0tv/src.tl: the semantics of tl0, run on terms. This is the
// specification tl0tv checks tl0c's machine code against: a direct reading
// of the tl0 source, with no code of tl0c's code generator, over the
// tokens tl0c's lexer made (tl0c/lex.tl) and the declarations its parser
// laid out (tl0c/parse.tl: consts, globals and their addresses, structs).
// Run on constant inputs it is an interpreter of tl0; run on terms it
// enumerates the function's paths (tl0tv/path.tl).
//
// What it gives each construct (docs/ARCHITECTURE.md, "tl0"):
//   + - * trap when the result does not fit in 64 bits (a carry, a borrow, a
//   high half that is not 0); / % trap on a zero divisor; << >> trap on a
//   count above 63; a[i] traps when i is not below the array's length; a
//   store to a u8 (store8, a u8 global, element or field) traps on a value
//   above 255; sar, rotl, rotr trap on a count above 63; wadd, wsub, wmul
//   wrap; comparisons, ! (x == 0), && and || (short-circuit) give 0 or 1; if
//   and while test a value != 0; "while c fuel N" traps when its body would
//   start an (N + 1)-th time; a function returns 0 when it ends without
//   return; arguments run once each, left to right, then the callee's body
//   runs with them (calls are expanded: tl0tv checks a function with
//   everything it calls); load64 / load8 read memory, store64 / store8 write
//   it and give the value; a global array or struct named as a value is its
//   address. All traps are one outcome (tl0c compiles every one to the same
//   ud2).
// exit(x) ends the run with exit code x; write, arena_alloc and syscall6
// are effects (tvq_write, tvq_arena; tl0tv/path.tl tvp_event). Out of scope
// (the path ends with TVP_OOS and the function is reported so): read, mmap,
// argc, argv, mprotect, call2, arena_reserve, a syscall6 of exit or of no
// constant number, calldepth, string literals, more than 8 nested calls.
// adc(a, b, c) traps when c > 1 and gives a + b + c, its carry out the
// carry state carry() reads; sbb the same with a - b - c and the borrow.
//
// The function's own @pre and @span (a span's region ends below 2^47) are
// assumed (tvq_assume): what a caller must establish, as the checker proves
// at every checked call. A callee's contract is not assumed: when some call
// does not prove its @pre or its spans, tl0c checks them on entry (the span
// lengths, and in a checked callee the region's end) and a false one traps
// (tl0c/gen.tl t0_pre_entry and t0_span_entry, tl0c/safety.tl sf_pv_ck and
// sf_pv_sck), and so does this semantics; a call that breaks what is left
// unchecked ends the path as ub (no obligation on the machine code).

const TVQ_LOC = 4096;
const TVQ_ARGS = 16;
const TVQ_DEPTH = 8;
const TVQ_STEPS = 1000000;
const TVQ_NORMAL = 0;
const TVQ_RETURN = 1;
const TVQ_BREAK = 2;
const TVQ_CONT = 3;
// tvq_abort: 1 trap, 2 out of scope.
const TVQ_TRAP = 1;
const TVQ_OUT = 2;
const TVQ_EXIT = 3;
// a call broke its callee's contract where tl0c checks nothing (Lean's ub)
const TVQ_UB = 4;
// the run reached a loop's cut point (tl0tv/cut.tl)
const TVQ_CUT = 5;
// the fuel left of each loop running, outermost first (terms, so a run that
// starts at a cut point can start with a counter it does not know), and the
// call sites of the calls running (each one's callee name token)
const TVQ_FLS = 64;
var tvq_flv: [u64; TVQ_FLS];
var tvq_nfl: u64;
var tvq_cst: [u64; TVQ_DEPTH];
// mapped memory lies below 2^47 (region.tl rg_spans)
const TVQ_MAPPED = 140737488355328;

var tvq_lsym: [u64; TVQ_LOC];
var tvq_lval: [u64; TVQ_LOC];
var tvq_nl: u64;
var tvq_fbase: u64;
var tvq_live: u64;
var tvq_pure: u64;
var tvq_st: u64;
var tvq_ret: u64;
var tvq_abort: u64;
var tvq_cd: u64;
var tvq_steps: u64;
// the carry state (adc, sbb, carry)
var tvq_cy: u64;
// in an attribute (tvq_pure): the trap conditions its arithmetic avoids
var tvq_pok: u64;
// A place: its address term and type (tvq_isp 1).
var tvq_isp: u64;
var tvq_pa: u64;
var tvq_pty: u64;
var tvq_argv: [u64; 128];

// Consume punctuation p, else out of scope (tl0c accepted the program, so
// this only happens on a form tl0tv does not parse).
@total fn tvq_want(p: u64) -> u64 {
    if tvh_eatp(p) {
        return 1;
    }
    tvq_out(10);
    return 0;
}

@total fn tvq_out(why: u64) -> u64 {
    if tvq_abort == 0 {
        tvq_abort = TVQ_OUT;
        tvp_oos(100 + why, tvh_tp);
    }
    return 0;
}
@total fn tvq_trap(k: u64) -> u64 {
    if tvq_abort == 0 {
        tvq_abort = TVQ_TRAP;
        tvp_tkind = k;
    }
    return 0;
}
// A trap of kind k when boolean c holds (live code only): 1 when the path
// traps. The kinds are lean/Tl0/Semantics.lean's Trap: 1 add, 2 sub, 3 mul,
// 4 div, 5 shift, 6 bounds, 7 u8, 8 fuel, 9 depth, 10 carryIn, 11 arena,
// 12 write; then 13 a callee's @pre and 14 its span lengths, checked on
// entry. tl0c compiles every kind to the one ud2, so the refinement compares
// a trap of any kind with the machine's trap; the kind is for the report.
@total fn tvq_chk(c: u64, k: u64) -> u64 {
    if tvq_pure != 0 && tvq_live != 0 && c != 0 {
        // an attribute's arithmetic: what it states does not overflow
        tvq_pok = tvt_band(tvq_pok, tvt_bnot(c));
        return 0;
    }
    if tvq_live == 0 || tvq_pure != 0 || tvq_abort != 0 {
        return 0;
    }
    if tvp_fork(c) {
        tvq_trap(k);
        return 1;
    }
    return 0;
}

// ---- locals ----

@total fn tvq_local(s: u64) -> u64 {
    let i = tvq_nl;
    if i > TVQ_LOC {
        i = TVQ_LOC;
    }
    let b = tvq_fbase;
    while i > b fuel TVQ_LOC {
        i = i - 1;
        if tvq_lsym[i] == s {
            return i + 1;
        }
    }
    return 0;
}
@total fn tvq_push(s: u64, v: u64) -> u64 {
    let n = tvq_nl;
    if n >= TVQ_LOC {
        tvq_out(1);
        return 0;
    }
    tvq_lsym[n] = s;
    tvq_lval[n] = v;
    tvq_nl = n + 1;
    return 0;
}

// ---- operators ----

@total fn tvq_binop(op: u64, l: u64, r: u64) -> u64 {
    if tvq_live == 0 {
        return tvt_k(0);
    }
    if op == P_PLUS {
        let s = tvt_add(l, r);
        tvq_chk(tvt_ult(s, l), 1);
        return s;
    }
    if op == P_MINUS {
        tvq_chk(tvt_ult(l, r), 2);
        return tvt_sub(l, r);
    }
    if op == P_STAR {
        tvq_chk(tvt_ne(tvt_mulh(l, r), tvt_k(0)), 3);
        return tvt_mul(l, r);
    }
    if op == P_SLASH || op == P_PCT {
        tvq_chk(tvt_eq(r, tvt_k(0)), 4);
        if op == P_PCT {
            return tvt_urem(l, r);
        }
        return tvt_udiv(l, r);
    }
    if op == P_SHL || op == P_SHR {
        tvq_chk(tvt_ult(tvt_k(63), r), 5);
        if op == P_SHR {
            return tvt_shr(l, r);
        }
        return tvt_shl(l, r);
    }
    if op == P_AMP {
        return tvt_and(l, r);
    }
    if op == P_PIPE {
        return tvt_or(l, r);
    }
    if op == P_CARET {
        return tvt_xor(l, r);
    }
    if op == P_EQEQ {
        return tvt_eq(l, r);
    }
    if op == P_NE {
        return tvt_ne(l, r);
    }
    if op == P_LT {
        return tvt_ult(l, r);
    }
    if op == P_LE {
        return tvt_ule(l, r);
    }
    if op == P_GT {
        return tvt_ult(r, l);
    }
    if op == P_GE {
        return tvt_uge(l, r);
    }
    tvq_out(2);
    return tvt_k(0);
}

// The value of a place: a u64 or u8 is loaded, an array or struct is its
// address.
@total fn tvq_load_place() -> u64 {
    tvq_isp = 0;
    if tvq_live == 0 {
        return tvt_k(0);
    }
    let t = tvq_pty;
    if t >= MAX_TY {
        tvq_out(3);
        return tvt_k(0);
    }
    let k = ty_kind[t];
    if k == TYK_U64 {
        return tvp_ld(8, tvp_ver(), tvq_pa);
    }
    if k == TYK_U8 {
        return tvp_ld(1, tvp_ver(), tvq_pa);
    }
    return tvq_pa;
}

// A store of v to the place (address a, type t): a u8 traps above 255.
@total fn tvq_store_place(a: u64, t: u64, v: u64) -> u64 {
    if tvq_live == 0 || tvq_abort != 0 {
        return 0;
    }
    if t >= MAX_TY {
        tvq_out(3);
        return 0;
    }
    let k = ty_kind[t];
    if k == TYK_U64 {
        tvp_store(a, v, 8);
    } else if k == TYK_U8 {
        if tvq_chk(tvt_ult(tvt_k(255), v), 7) {
            return 0;
        }
        tvp_store(a, v, 1);
    } else {
        tvq_out(4);
    }
    return 0;
}

// ---- expressions ----

@rec(1024) fn tvq_expr(dep: u64, min: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return 0;
    }
    let v = tvq_unary(dep - 1);
    let steps = 0;
    while steps < 4096 fuel 4096 {
        if tvq_abort != 0 {
            return tvt_k(0);
        }
        let lv = tvh_level(tvh_tp);
        if lv == 0 || lv < min {
            break;
        }
        let op = tvh_val(tvh_tp);
        tvh_adv();
        if op == P_ANDAND || op == P_OROR {
            if tvq_live == 0 {
                tvq_expr(dep - 1, lv + 1);
                v = tvt_k(0);
            } else if tvq_pure != 0 {
                let r = tvq_expr(dep - 1, lv + 1);
                if op == P_ANDAND {
                    v = tvt_band(v, r);
                } else {
                    v = tvt_bor(v, r);
                }
            } else {
                let d = tvp_fork(tvt_truthy(v));
                if (op == P_ANDAND && d == 0) || (op == P_OROR && d == 1) {
                    tvq_live = 0;
                    tvq_expr(dep - 1, lv + 1);
                    tvq_live = 1;
                    v = tvt_k(d);
                } else {
                    v = tvt_truthy(tvq_expr(dep - 1, lv + 1));
                }
            }
        } else {
            let r = tvq_expr(dep - 1, lv + 1);
            v = tvq_binop(op, v, r);
        }
        steps = steps + 1;
    }
    return v;
}

// A unary expression's value.
@rec(1024) fn tvq_unary(dep: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return 0;
    }
    let v = tvq_postfix(dep - 1);
    if tvq_isp {
        return tvq_load_place();
    }
    return v;
}

// A postfix expression: a value, or a place (tvq_isp 1, tvq_pa, tvq_pty;
// returns 0).
@rec(1024) fn tvq_postfix(dep: u64) -> u64 {
    tvq_isp = 0;
    if dep == 0 || tvq_abort != 0 {
        tvq_out(5);
        return tvt_k(0);
    }
    let t = tvh_tp;
    if tvh_isp(t, P_BANG) {
        tvh_adv();
        let x = tvq_unary(dep - 1);
        if tvq_live == 0 {
            return tvt_k(0);
        }
        return tvt_eq(x, tvt_k(0));
    }
    let v = 0;
    let k = tvh_kind(t);
    if k == TK_NUM {
        tvh_adv();
        v = tvt_k(tvh_val(t));
    } else if tvh_isp(t, P_LP) {
        tvh_adv();
        v = tvq_expr(dep - 1, 1);
        tvq_want(P_RP);
    } else if k == TK_IDENT {
        let s = tvh_val(t);
        tvh_adv();
        if tvh_isp(tvh_tp, P_LP) {
            tvh_adv();
            v = tvq_call(dep - 1, s);
        } else {
            let l = tvq_local(s);
            if l != 0 && l <= TVQ_LOC {
                v = tvq_lval[l - 1];
            } else if s < SYM_CAP && cn_def[s] != 0 {
                v = tvt_k(cn_val[s]);
            } else if s < SYM_CAP && gv_def[s] != 0 {
                tvq_isp = 1;
                tvq_pa = tvt_k(gv_addr[s]);
                tvq_pty = gv_ty[s];
            } else {
                tvq_out(6);
                return tvt_k(0);
            }
        }
    } else {
        tvq_out(7);
        return tvt_k(0);
    }
    let steps = 0;
    while steps < 256 && tvq_abort == 0 fuel 256 {
        if tvh_isp(tvh_tp, P_LS) {
            tvh_adv();
            if tvq_isp == 0 {
                tvq_out(8);
                return tvt_k(0);
            }
            let pa = tvq_pa;
            let pt = tvq_pty;
            let i = tvq_expr(dep - 1, 1);
            tvq_want(P_RS);
            if pt >= MAX_TY || ty_kind[pt] != TYK_ARR {
                tvq_out(9);
                return tvt_k(0);
            }
            let e = ty_a[pt];
            let n = ty_b[pt];
            if tvq_live {
                tvq_chk(tvt_uge(i, tvt_k(n)), 6);
            }
            tvq_isp = 1;
            tvq_pa = tvt_add(pa, tvt_mul(i, tvt_k(ty_size(e))));
            tvq_pty = e;
        } else if tvh_isp(tvh_tp, P_DOT) {
            tvh_adv();
            if tvq_isp == 0 {
                tvq_out(8);
                return tvt_k(0);
            }
            let f = tvh_val(tvh_tp);
            tvh_adv();
            let pt = tvq_pty;
            if pt >= MAX_TY || ty_kind[pt] != TYK_STRUCT {
                tvq_out(9);
                return tvt_k(0);
            }
            let a = ty_a[pt];
            if a >= SYM_CAP {
                tvq_out(9);
                return tvt_k(0);
            }
            let r = st_of[a];
            if r == 0 || r > MAX_ST {
                tvq_out(9);
                return tvt_k(0);
            }
            let i = st_first[r - 1];
            let nf = st_nf[r - 1];
            if i > MAX_FD || nf > MAX_FD - i {
                tvq_out(9);
                return tvt_k(0);
            }
            let e = i + nf;
            while i < e && i < MAX_FD && fd_sym[i] != f fuel MAX_FD {
                i = i + 1;
            }
            if i >= e || i >= MAX_FD {
                tvq_out(9);
                return tvt_k(0);
            }
            tvq_pa = tvt_add(tvq_pa, tvt_k(fd_off[i]));
            tvq_pty = fd_ty[i];
        } else {
            break;
        }
        steps = steps + 1;
    }
    if tvq_isp {
        return 0;
    }
    return v;
}

// The arguments of a call, after its "(": their values in tvq_argv from
// index b, their count.
@rec(1024) fn tvq_args(dep: u64, b: u64) -> u64 {
    let n = 0;
    if b > 112 {
        tvq_out(11);
        return 0;
    }
    if tvh_isp(tvh_tp, P_RP) {
        tvh_adv();
        return 0;
    }
    while n < TVQ_ARGS && tvq_abort == 0 && dep > 0 fuel TVQ_ARGS {
        let v = tvq_expr(dep - 1, 1);
        let j = b + n;
        if j < 128 {
            tvq_argv[j] = v;
        }
        n = n + 1;
        if tvh_isp(tvh_tp, P_COMMA) {
            tvh_adv();
        } else {
            tvq_want(P_RP);
            return n;
        }
    }
    tvq_out(11);
    return n;
}

@total fn tvq_arg(b: u64, k: u64) -> u64 {
    let j = wadd(b, k);
    if j >= 128 {
        return 0;
    }
    return tvq_argv[j];
}

// A call of s, after its "(".
@rec(1024) fn tvq_call(dep: u64, s: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return tvt_k(0);
    }
    // the argument frames of nested calls stack up in tvq_argv
    let cd = tvq_cd;
    if cd >= TVQ_DEPTH {
        tvq_out(12);
        return tvt_k(0);
    }
    let b = cd * TVQ_ARGS;
    tvq_cst[cd] = wsub(tvh_tp, 2);
    tvq_cd = cd + 1;
    let na = tvq_args(dep - 1, b);
    let r = tvq_apply(dep - 1, s, b, na);
    if tvq_cd > 0 {
        tvq_cd = tvq_cd - 1;
    }
    return r;
}

@rec(1024) fn tvq_apply(dep: u64, s: u64, b: u64, na: u64) -> u64 {
    if dep == 0 || tvq_live == 0 || tvq_abort != 0 {
        return tvt_k(0);
    }
    let x = tvq_arg(b, 0);
    let y = tvq_arg(b, 1);
    if s >= S_EXIT && s <= S_NW_LAST && s < SYM_CAP && fn_def[s] == 0 {
        if s == S_LOAD64 {
            return tvp_ld(8, tvp_ver(), x);
        }
        if s == S_LOAD8 {
            return tvp_ld(1, tvp_ver(), x);
        }
        if s == S_EXIT {
            if tvq_abort == 0 {
                tvq_abort = TVQ_EXIT;
                tvq_ret = x;
            }
            return tvt_k(0);
        }
        if s == S_STORE64 {
            tvp_store(x, y, 8);
            return y;
        }
        if s == S_CARRY {
            return tvq_cy;
        }
        if s == S_ADC || s == S_SBB {
            // the carry-in is 0 or 1; the carry or borrow out is the new state
            let c = tvq_arg(b, 2);
            if tvq_chk(tvt_ult(tvt_k(1), c), 10) {
                return tvt_k(0);
            }
            if s == S_ADC {
                let t = tvt_add(x, y);
                let r = tvt_add(t, c);
                tvq_cy = tvt_bor(tvt_ult(t, x), tvt_ult(r, t));
                return r;
            }
            let t = tvt_sub(x, y);
            let r = tvt_sub(t, c);
            tvq_cy = tvt_bor(tvt_ult(x, y), tvt_ult(t, c));
            return r;
        }
        if s == S_STORE8 {
            if tvq_chk(tvt_ult(tvt_k(255), y), 7) {
                return tvt_k(0);
            }
            tvp_store(x, y, 1);
            return y;
        }
        if s == S_WADD {
            return tvt_add(x, y);
        }
        if s == S_WSUB {
            return tvt_sub(x, y);
        }
        if s == S_WMUL {
            return tvt_mul(x, y);
        }
        if s == S_SLT {
            return tvt_slt(x, y);
        }
        if s == S_NEG {
            return tvt_sub(tvt_k(0), x);
        }
        if s == S_MULHI {
            return tvt_mulh(x, y);
        }
        if s == S_NOT {
            return tvt_not(x);
        }
        if s == S_BSWAP {
            return tvt_bswap(x);
        }
        if s == S_PREFETCH {
            return tvt_k(0);
        }
        if s == S_SAR || s == S_ROTL || s == S_ROTR {
            if tvq_chk(tvt_ult(tvt_k(63), y), 5) {
                return tvt_k(0);
            }
            if s == S_SAR {
                return tvt_sar(x, y);
            }
            if s == S_ROTL {
                return tvt_rotl(x, y);
            }
            return tvt_rotr(x, y);
        }
        if s == S_BUFADDR {
            // bufaddr(g): parsed as a value, g a global array: its address
            return x;
        }
        if s == S_VCOPY || s == S_VZERO || s == S_VISZERO || s == S_VEQ {
            return tvq_wide(s, x, y, tvq_arg(b, 2));
        }
        if s == S_ARENA {
            return tvq_arena(x);
        }
        if s == S_WRITE {
            return tvq_write(x, y, tvq_arg(b, 2), tvq_arg(b, 3));
        }
        if s == S_SYSCALL6 && tvt_isk(x) && tvt_v(x) != 60 {
            return tvp_event(tvt_v(x), y, tvq_arg(b, 2), tvq_arg(b, 3), tvq_arg(b, 4), tvq_arg(b, 5), tvq_arg(b, 6));
        }
        tvq_out(13);
        return tvt_k(0);
    }
    if s >= SYM_CAP || fn_def[s] == 0 {
        tvq_out(14);
        return tvt_k(0);
    }
    let fi1 = tvh_fidx[s];
    if fi1 == 0 || fi1 > MAX_FN {
        tvq_out(14);
        return tvt_k(0);
    }
    let fi = fi1 - 1;
    let back = tvh_tp;
    let fb = tvq_fbase;
    let nl0 = tvq_nl;
    tvq_fbase = nl0;
    tvq_bind_params(fi, b, na);
    // a @pre some call does not prove is checked on entry (tl0c's
    // t0_pre_entry): false traps
    if fi < SF_FN && sf_pv_sck(fi) {
        tvq_chk(tvt_bnot(tvq_attrs(dep - 1, fi, 2)), 14);
    }
    if fi < SF_FN && sf_pv_ck(fi) {
        tvq_chk(tvt_bnot(tvq_attrs(dep - 1, fi, 1)), 13);
    }
    // what is left of the contract unchecked is the caller's obligation: a
    // call that breaks it has no meaning (the Lean semantics' ub; the
    // checker proves it at every checked call, a @trusted caller vouches)
    if tvq_abort == 0 && tvq_live != 0 {
        let c = tvq_attrs(dep - 1, fi, 0);
        if !(tvt_isk(c) && tvt_v(c) != 0) && tvp_fork(tvt_bnot(c)) {
            tvq_abort = TVQ_UB;
        }
    }
    tvq_body(dep - 1, fi);
    let r = tvt_k(0);
    if tvq_st == TVQ_RETURN {
        r = tvq_ret;
    }
    tvq_st = TVQ_NORMAL;
    tvq_nl = nl0;
    tvq_fbase = fb;
    tvh_tp = back;
    return r;
}

// The wide memory forms over byte memory (tl0c/lex.tl S_VCOPY..S_VEQ):
// n, the last argument, a constant 16..256 (tl0c refuses anything else,
// error 39; a term that is not a constant is out of scope here).
// viszero(a, n) is 1 when the n bytes at a are all 0, else 0; veq(a, b, n)
// is 1 when the n bytes at a equal the n at b, else 0; vcopy(d, s, n)
// reads the n bytes at s, all before it writes any (a memmove), then
// writes them at d, and vzero(d, n) writes n zero bytes at d; both give 0.
// A run's stores are compared in order (tl0tv/main.tl), and one form's
// byte order, like a byte written twice with the same value, is not
// observable in tl0, so vcopy and vzero write their bytes in one fixed
// order: c-byte blocks (c 32, or 16 when n is below 32) at 0, c, 2c, ...
// while one fits, then, when c does not divide n, the block ending at n
// (its first bytes written again); each block's bytes in address order.
var tvq_vb: [u64; 256];
@total fn tvq_wide(s: u64, x: u64, y: u64, z: u64) -> u64 {
    let two = s == S_VCOPY || s == S_VEQ;
    let nt = y;
    if two {
        nt = z;
    }
    let n = tvt_v(nt);
    if !tvt_isk(nt) || n < 16 || n > 256 {
        tvq_out(23);
        return tvt_k(0);
    }
    let ver = tvp_ver();
    if s == S_VISZERO || s == S_VEQ {
        let acc = tvt_k(0);
        let i = 0;
        while i < n && i < 256 fuel 256 {
            let v = tvp_ld(1, ver, tvt_add(x, tvt_k(i)));
            if s == S_VEQ {
                v = tvt_xor(v, tvp_ld(1, ver, tvt_add(y, tvt_k(i))));
            }
            acc = tvt_or(acc, v);
            i = i + 1;
        }
        return tvt_eq(acc, tvt_k(0));
    }
    let i = 0;
    while i < n && i < 256 fuel 256 {
        let v = tvt_k(0);
        if s == S_VCOPY {
            v = tvp_ld(1, ver, tvt_add(y, tvt_k(i)));
        }
        tvq_vb[i] = v;
        i = i + 1;
    }
    let c = 32;
    if n < 32 {
        c = 16;
    }
    let o = 0;
    let k = 0;
    while o < n && k < 16 fuel 16 {
        let st = o;
        if wadd(o, c) > n && n >= c {
            st = n - c;
        }
        let j = 0;
        while j < c fuel 32 {
            let i = wadd(st, j);
            if i < 256 {
                tvp_store(tvt_add(x, tvt_k(i)), tvq_vb[i], 1);
            }
            j = j + 1;
        }
        o = wadd(o, c);
        k = k + 1;
    }
    return tvt_k(0);
}

// arena_alloc(n), as lean/Tl0/Semantics.lean has it: n + 7 carrying
// traps; else n + 7 rounded down to 8 bytes from the arena's next free
// byte, the value, and an allocation that carries or ends past the arena
// traps. The state is where tl0c's runtime keeps it (gen.tl gen_runtime):
// the next free byte at rt_vars, 0 until the first allocation, the end at
// rt_vars + 8. The first maps the arena, fresh zeroed memory: the
// kernel's mmap of T0_ARENA_SIZE private anonymous unreserved read-write
// bytes (an error, above 2^64 - 4096, traps) and its madvise(MADV_HUGEPAGE),
// as effects; the state is then its base and end. (arena_reserve's sizes
// are out of scope.)
@total fn tvq_arena(n: u64) -> u64 {
    let z = tvt_k(0);
    let a = tvt_add(n, tvt_k(7));
    let rv = tvt_k(rt_vars);
    let re = tvt_k(wadd(rt_vars, 8));
    if rs_used != 0 {
        tvq_out(24);
    }
    if tvq_abort != 0 || tvq_chk(tvt_ult(a, n), 11) {
        return z;
    }
    let cur = tvp_ld(8, tvp_ver(), rv);
    if tvp_fork(tvt_eq(cur, z)) {
        let sz = tvt_k(T0_ARENA_SIZE);
        cur = tvp_event(9, z, sz, tvt_k(3), tvt_k(0x4022), tvt_k(TVT_ALL), z);
        if tvq_chk(tvt_ult(tvt_k(0xfffffffffffff000), cur), 11) {
            return z;
        }
        tvp_event(28, cur, sz, tvt_k(14), z, z, z);
        tvp_store(rv, cur, 8);
        tvp_store(re, tvt_add(cur, sz), 8);
    }
    let e = tvt_add(cur, tvt_and(a, tvt_k(0xfffffffffffffff8)));
    if tvq_chk(tvt_bor(tvt_ult(e, cur), tvt_ult(tvp_ld(8, tvp_ver(), re), e)), 11) {
        return z;
    }
    tvp_store(rv, e, 8);
    return cur;
}

// write(fd, buf, off, len), buf a global [u8; N], as lean/Tl0/Semantics.lean
// has it: off + len carrying or above N traps; else the kernel takes the
// len bytes at buf + off for fd, an effect (whose bytes are memory, the
// same on both sides of a pair whose records before it agree).
@total fn tvq_write(fd: u64, buf: u64, off: u64, len: u64) -> u64 {
    let s = 0;
    while s < SYM_CAP && !(gv_def[s] != 0 && gv_addr[s] == tvt_v(buf)) fuel SYM_CAP {
        s = s + 1;
    }
    if !tvt_isk(buf) || s >= SYM_CAP || gv_ty[s] >= MAX_TY || ty_kind[gv_ty[s]] != TYK_ARR {
        tvq_out(25);
        return tvt_k(0);
    }
    let e = tvt_add(off, len);
    if tvq_chk(tvt_bor(tvt_ult(e, off), tvt_ult(tvt_k(ty_b[gv_ty[s]]), e)), 12) {
        return tvt_k(0);
    }
    return tvp_event(1, fd, tvt_add(buf, off), len, 0, 0, 0);
}

// Bind function fi's parameters to the arguments at b (VAR k when
// b is TVQ_TOP: the function being checked).
const TVQ_TOP = 1000000;
@total fn tvq_bind_params(fi: u64, b: u64, na: u64) -> u64 {
    if fi >= MAX_FN {
        tvq_out(14);
        return 0;
    }
    let t = fl_tok[fi];
    if t >= MAX_TOK - 1 || !tvh_isp(t, P_LP) {
        tvq_out(15);
        return 0;
    }
    t = t + 1;
    let k = 0;
    while k < 64 && t < MAX_TOK && !tvh_isp(t, P_RP) fuel 64 {
        let s = tvh_val(t);
        let v = tvt_var(k);
        if b != TVQ_TOP {
            v = tvq_arg(b, k);
        }
        tvq_push(s, v);
        // skip ": type" to the comma or ")"
        let j = 0;
        while j < 16 && t < MAX_TOK && !tvh_isp(t, P_COMMA) && !tvh_isp(t, P_RP) fuel 16 {
            t = t + 1;
            j = j + 1;
        }
        if tvh_isp(t, P_COMMA) {
            t = t + 1;
        }
        k = k + 1;
    }
    if b != TVQ_TOP && k != na {
        tvq_out(16);
    }
    return 0;
}

// Function fi's body.
@rec(1024) fn tvq_body(dep: u64, fi: u64) -> u64 {
    if fi >= MAX_FN || dep == 0 {
        tvq_out(14);
        return 0;
    }
    let lb = t0_find_lb(fl_tok[fi]);
    tvq_block(dep - 1, lb);
    return 0;
}

// ---- statements ----

@rec(1024) fn tvq_block(dep: u64, lb: u64) -> u64 {
    if dep == 0 || lb >= MAX_TOK - 1 || !tvh_isp(lb, P_LB) {
        tvq_out(17);
        return 0;
    }
    let mark = tvq_nl;
    tvh_tp = lb + 1;
    let n = 0;
    while n < 100000 && tvq_abort == 0 && tvq_st == TVQ_NORMAL && !tvh_isp(tvh_tp, P_RB) && tvh_kind(tvh_tp) != TK_EOF fuel 100000 {
        tvq_stmt(dep - 1);
        n = n + 1;
    }
    if tvq_nl >= mark {
        tvq_nl = mark;
    }
    tvh_tp = t0_block_end(lb);
    return 0;
}

// Whether the statement at t assigns: an "=" at depth 0 before its ";".
@total fn tvq_assigns(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    let i = t;
    let d = 0;
    let n = 0;
    while i < MAX_TOK && n < 65536 fuel 65536 {
        n = n + 1;
        let k = tvh_kind(i);
        if k == TK_EOF {
            return 0;
        }
        if k == TK_P {
            let p = tok_val[i];
            if (p == P_LP || p == P_LS) && d < 65536 {
                d = d + 1;
            } else if (p == P_RP || p == P_RS) && d > 0 {
                d = d - 1;
            } else if p == P_SEMI || p == P_LB || p == P_RB {
                return 0;
            } else if p == P_EQ && d == 0 {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

@rec(1024) fn tvq_stmt(dep: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return 0;
    }
    let st = tvq_steps;
    if st >= TVQ_STEPS {
        tvq_out(18);
        return 0;
    }
    tvq_steps = st + 1;
    let t = tvh_tp;
    if t >= MAX_TOK - 4 {
        tvq_out(22);
        return 0;
    }
    if tvh_iskw(t, S_LET) {
        tvh_adv();
        let s = tvh_val(tvh_tp);
        tvh_adv();
        if tvh_isp(tvh_tp, P_COLON) {
            tvh_adv();
            tvh_adv();
        }
        tvq_want(P_EQ);
        let v = tvq_expr(dep - 1, 1);
        tvq_want(P_SEMI);
        tvq_push(s, v);
        return 0;
    }
    if tvh_iskw(t, S_IF) {
        tvh_adv();
        return tvq_if(dep - 1);
    }
    if tvh_iskw(t, S_WHILE) {
        tvh_adv();
        return tvq_while(dep - 1);
    }
    if tvh_iskw(t, S_RETURN) {
        tvh_adv();
        let v = tvt_k(0);
        if !tvh_isp(tvh_tp, P_SEMI) {
            v = tvq_expr(dep - 1, 1);
        }
        tvq_want(P_SEMI);
        // an exit in the expression keeps its code in tvq_ret
        if tvq_abort != TVQ_EXIT {
            tvq_ret = v;
        }
        tvq_st = TVQ_RETURN;
        return 0;
    }
    if tvh_iskw(t, S_BREAK) {
        tvh_adv();
        tvq_want(P_SEMI);
        tvq_st = TVQ_BREAK;
        return 0;
    }
    if tvh_iskw(t, S_CONTINUE) {
        tvh_adv();
        tvq_want(P_SEMI);
        tvq_st = TVQ_CONT;
        return 0;
    }
    if tvq_assigns(t) {
        if tvh_kind(t) == TK_IDENT && tvh_isp(t + 1, P_EQ) {
            let s = tvh_val(t);
            tvh_tp = t + 2;
            let v = tvq_expr(dep - 1, 1);
            tvq_want(P_SEMI);
            let l = tvq_local(s);
            if l != 0 && l <= TVQ_LOC {
                tvq_lval[l - 1] = v;
                return 0;
            }
            if s < SYM_CAP && gv_def[s] != 0 {
                tvq_store_place(tvt_k(gv_addr[s]), gv_ty[s], v);
                return 0;
            }
            tvq_out(19);
            return 0;
        }
        tvq_postfix(dep - 1);
        if tvq_isp == 0 {
            tvq_out(20);
            return 0;
        }
        tvq_isp = 0;
        let a = tvq_pa;
        let ty = tvq_pty;
        tvq_want(P_EQ);
        let v = tvq_expr(dep - 1, 1);
        tvq_want(P_SEMI);
        tvq_store_place(a, ty, v);
        return 0;
    }
    tvq_expr(dep - 1, 1);
    tvq_want(P_SEMI);
    return 0;
}

// After "if": the condition, its block, and else if / else. Once a branch
// is taken, the later conditions are parsed without effects (tvq_live 0) and
// their blocks skipped; tvq_live is given back on every way out.
@rec(1024) fn tvq_if(dep: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return 0;
    }
    let live0 = tvq_live;
    let taken = 0;
    let n = 0;
    while n < 1024 && tvq_abort == 0 fuel 1024 {
        let c = tvq_expr(dep - 1, 1);
        let lb = tvh_tp;
        tvq_live = live0;
        if tvq_abort != 0 {
            return 0;
        }
        let d = 0;
        if taken == 0 && tvq_live {
            d = tvp_fork(tvt_truthy(c));
        }
        if d {
            taken = 1;
            tvq_block(dep - 1, lb);
            if tvq_abort != 0 {
                return 0;
            }
        } else {
            tvh_tp = t0_block_end(lb);
        }
        if !tvh_iskw(tvh_tp, S_ELSE) {
            return 0;
        }
        tvh_adv();
        if tvh_iskw(tvh_tp, S_IF) {
            tvh_adv();
            // a branch already taken: parse the condition without effects
            if taken {
                tvq_live = 0;
            }
        } else {
            let eb = tvh_tp;
            if taken {
                tvh_tp = t0_block_end(eb);
            } else {
                tvq_block(dep - 1, eb);
            }
            return 0;
        }
        n = n + 1;
    }
    tvq_live = live0;
    return 0;
}

// After "while": loop until the condition is 0; the (fuel + 1)-th start
// of the body traps.
@rec(1024) fn tvq_while(dep: u64) -> u64 {
    if dep == 0 {
        tvq_out(5);
        return 0;
    }
    let tw = tvh_tp;
    let j = tw;
    while j < MAX_TOK && !tvh_iskw(j, S_FUEL) && tvh_kind(j) != TK_EOF fuel MAX_TOK {
        j = j + 1;
    }
    if !tvh_iskw(j, S_FUEL) || j >= MAX_TOK - 2 {
        tvq_out(21);
        return 0;
    }
    let ft = j + 1;
    let fl = 0;
    if tvh_kind(ft) == TK_NUM {
        fl = tvh_val(ft);
    } else {
        let fs = tvh_val(ft);
        if fs >= SYM_CAP || cn_def[fs] == 0 {
            tvq_out(21);
            return 0;
        }
        fl = cn_val[fs];
    }
    let lb = j + 2;
    let endt = t0_block_end(lb);
    let lv = tvq_nfl;
    if lv >= TVQ_FLS {
        tvq_out(23);
        return 0;
    }
    tvq_flv[lv] = tvt_k(fl);
    tvq_nfl = lv + 1;
    let it = 0;
    while it < TVQ_STEPS && tvq_abort == 0 fuel TVQ_STEPS {
        tvh_tp = tw;
        // cut mode: a run that starts here takes the cut's state now
        let fresh = 0;
        if tvc_on != 0 && tvq_live != 0 && tvq_pure == 0 {
            fresh = tvc_src_head(tw, lv);
        }
        let c = tvq_expr(dep - 1, 1);
        if tvq_abort != 0 {
            // at a cut's start the condition held without a trap
            if fresh != 0 && tvq_abort == TVQ_TRAP {
                tvq_abort = TVQ_UB;
            }
            break;
        }
        if tvp_fork(tvt_truthy(c)) == 0 {
            if fresh != 0 {
                tvq_abort = TVQ_UB;
            }
            break;
        }
        if fresh == 0 && tvc_on != 0 && tvq_live != 0 && tvq_pure == 0 && tvc_src_arrive(tw, lv) != 0 {
            tvq_abort = TVQ_CUT;
            break;
        }
        let f = tvq_flv[lv];
        if tvp_fork(tvt_eq(f, tvt_k(0))) {
            tvq_trap(8);
            break;
        }
        tvq_flv[lv] = tvt_sub(f, tvt_k(1));
        tvq_block(dep - 1, lb);
        if tvq_st == TVQ_BREAK {
            tvq_st = TVQ_NORMAL;
            break;
        }
        if tvq_st == TVQ_CONT {
            tvq_st = TVQ_NORMAL;
        }
        if tvq_st != TVQ_NORMAL {
            break;
        }
        it = it + 1;
    }
    tvq_nfl = lv;
    tvh_tp = endt;
    return 0;
}

// ---- the function being checked ----

// One run of function fi on side 0, as a path (tl0tv/path.tl).
@total fn tvq_run(fi: u64) -> u64 {
    tvp_run_begin();
    tvq_nl = 0;
    tvq_fbase = 0;
    tvq_live = 1;
    tvq_pure = 0;
    tvq_st = TVQ_NORMAL;
    tvq_ret = 0;
    tvq_abort = 0;
    tvq_cd = 0;
    tvq_steps = 0;
    tvq_nfl = 0;
    tvq_cy = tvp_cy0();
    tvq_bind_params(fi, TVQ_TOP, 0);
    tvq_body(1024, fi);
    let kind = TVP_RET;
    let r = tvt_k(0);
    if tvq_abort == TVQ_TRAP {
        kind = TVP_TRAP;
    } else if tvq_abort == TVQ_EXIT {
        kind = TVP_EXIT;
        r = tvq_ret;
    } else if tvq_abort == TVQ_UB {
        kind = TVP_UB;
    } else if tvq_abort == TVQ_OUT {
        kind = TVP_OOS;
    } else if tvq_abort == TVQ_CUT {
        kind = TVP_CUT;
        r = tvt_k(1);
    } else if tvq_st == TVQ_RETURN {
        r = tvq_ret;
    }
    if r == 0 {
        kind = TVP_OOS;
        tvp_oos(99, 0);
    }
    tvp_cy = tvq_cy;
    tvp_end(0, kind, r, tvt_k(1));
    return 0;
}

// The precondition function fi's @pre and @span give its parameters, as a
// boolean term: what the checker proves at each checked call.
@total fn tvq_assume(fi: u64) -> u64 {
    if fi >= MAX_FN {
        return tvt_k(1);
    }
    tvq_nl = 0;
    tvq_fbase = 0;
    tvq_live = 1;
    tvq_abort = 0;
    tvq_bind_params(fi, TVQ_TOP, 0);
    return tvq_attrs(1024, fi, 0);
}

// The conjunction of function fi's @pre and @span (which 0), its @pre alone
// (1), or what tl0c's t0_span_entry checks on entry (2), over the parameters
// bound in the current frame; tvq_afi is fi (tvq_attr reads its spans).
var tvq_afi: u64;
@rec(1024) fn tvq_attrs(dep: u64, fi: u64, which: u64) -> u64 {
    if fi >= MAX_FN || dep == 0 {
        return tvt_k(1);
    }
    tvq_afi = fi;
    let t0 = tvh_tp;
    let pure0 = tvq_pure;
    tvq_pure = 1;
    let a = tvt_k(1);
    // the attributes before "fn NAME (": walk back over @name(...) and @name
    let t = fl_tok[fi];
    if t < 3 {
        tvq_pure = pure0;
        tvh_tp = t0;
        return a;
    }
    t = t - 3;
    let n = 0;
    while n < 64 && t > 1 fuel 64 {
        let e = t;
        let a0 = 0;
        if tvh_isp(t, P_RP) {
            let d = 0;
            let i = t;
            if i >= MAX_TOK {
                break;
            }
            while i > 0 fuel MAX_TOK {
                if tvh_isp(i, P_RP) && d < MAX_TOK {
                    d = d + 1;
                } else if tvh_isp(i, P_LP) {
                    if d > 0 {
                        d = d - 1;
                    }
                    if d == 0 {
                        break;
                    }
                }
                i = i - 1;
            }
            a0 = i;
            if i < 2 {
                break;
            }
            t = i - 1;
        }
        if tvh_kind(t) != TK_IDENT || t < 1 || !tvh_isp(t - 1, P_AT) {
            break;
        }
        let nm = t;
        // tl0c's attribute words (tl0c/safety.tl sf_word_of): 9 pre, 17 span
        let isp = sf_word_of(tvh_val(nm)) == 9;
        if a0 != 0 && (which == 0 || (which == 1 && isp) || (which == 2 && !isp)) {
            a = tvt_band(a, tvq_attr(dep - 1, nm, a0, e, which));
        }
        if t < 2 {
            break;
        }
        t = t - 2;
        n = n + 1;
    }
    tvq_pure = pure0;
    tvh_tp = t0;
    return a;
}

// Attribute at name token nm with arguments in parentheses lp .. rp.
@rec(1024) fn tvq_attr(dep: u64, nm: u64, lp: u64, rp: u64, which: u64) -> u64 {
    let s = tvh_val(nm);
    if dep == 0 || lp >= MAX_TOK - 2 {
        return tvt_k(1);
    }
    tvq_pok = tvt_k(1);
    if sf_word_of(s) == 9 {
        tvh_tp = lp + 1;
        let c = tvq_expr(dep - 1, 1);
        if tvq_abort != 0 {
            tvq_abort = 0;
            return tvt_k(1);
        }
        return tvt_band(tvq_pok, tvt_truthy(c));
    }
    if sf_word_of(s) == 17 {
        // @span(p, n, q, m, ...): each length n is a number of mapped bytes,
        // so it does not wrap and is at most 2^47 (region.tl rg_spans), and
        // the region ends below 2^47: p + n neither carries nor reaches 2^47.
        // On entry (which 2, gen.tl t0_span_entry) a length but a constant
        // is checked, and in a checked function the end of each span whose
        // length is a parameter times K or a constant below 2^47.
        let a = tvt_k(1);
        let t = lp + 1;
        let k = 0;
        while k < 16 && t < rp && t < MAX_TOK - 2 fuel 16 {
            let p = tvh_val(t);
            let t0s = t + 2;
            tvh_tp = t + 2;
            let pok0 = tvq_pok;
            tvq_pok = tvt_k(1);
            let n = tvq_expr(dep - 1, 1);
            let okn = tvq_pok;
            tvq_pok = pok0;
            t = tvh_tp;
            if tvh_isp(t, P_COMMA) && t < MAX_TOK {
                t = t + 1;
            }
            let l = tvq_local(p);
            if tvq_abort == 0 && l != 0 && l <= TVQ_LOC && n != 0 {
                let pv = tvq_lval[l - 1];
                if !tvt_isk(n) {
                    a = tvt_band(a, tvt_band(okn, tvt_ule(n, tvt_k(TVQ_MAPPED))));
                }
                let e = tvt_add(pv, n);
                let inr = tvt_band(tvt_bnot(tvt_ult(e, pv)), tvt_ult(e, tvt_k(TVQ_MAPPED)));
                if which != 2 {
                    a = tvt_band(a, inr);
                } else if tvq_afi < SF_FN && sf_is_checked(tvq_afi) && t0s < MAX_TOK {
                    let lk = rg_slen(tvq_afi, t0s);
                    if lk == 2 || (lk == 1 && rg_sc < SF_ADDR_TOP) {
                        a = tvt_band(a, inr);
                    }
                }
            }
            tvq_abort = 0;
            k = k + 1;
        }
        return tvt_band(a, tvq_pok);
    }
    return tvt_k(1);
}
