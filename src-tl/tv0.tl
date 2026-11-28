// tv0: translation validation of gen0's tl-ledger modules, in tl0. For
// every op of a program gen0 accepts, the op's function in the module
// (src-tl/gen0.tl's output, prefix P: fn P_<op>(a) -> u64) is checked
// against src-tl/interp.tl's semantics of the op's body, with no trust in
// gen0's internals: tv0 reads only the module text and the program (parsed
// by parse.tl).
//
// The module's op functions use a closed subset of tl0, which tv0 parses
// itself (anything else fails validation): let w = P_ws(); let c = 0; then
// lr_set, lr_copy, lr_bool, lr_div, lr_divc, P_get, P_put, P_pfresh,
// P_pforget, c = N, return N, return LR_FAULT and if over c == N, lr_cmp,
// lr_add, lr_sub, lr_mul, lr_mulc, lr_iszero and lr_hi128 compared with
// == or != to a number, on 32-byte words at w + 32 k (the workspace; P_ws
// sets some of its words once, which no op may write: they are constants)
// and a + 32 i (argument i). P_rv, a revert's argument, is outside the
// interpreter's semantics and only written. P_pfresh and P_pforget only
// tell the embedder which packed words to load again (metering); they read
// and write no cell.
//
// Method (src-tl/tv.tl's, one level up): both sides run symbolically over
// hash-consed u256 terms (arguments, a cell's initial value per state and
// key terms, constants, +, -, *, /, unknown workspace words). A comparison
// is one predicate per pair of terms (less, equal, greater; a - b borrows
// exactly when a < b, a u128 cell overflows when its value is greater than
// 2^128 - 1, a divisor is zero when it equals 0), and an add's or a
// product's overflow one per pair. Each predicate is decided once per path,
// from earlier decisions (equalities are classes, kept by union-find;
// constants compare by value) or by forking, whichever side asks first. The
// module runs first, then the op's source statements on the same path; the
// paths are every assignment of the forked predicates, enumerated depth
// first. Cells are read through a write log per side and one table of
// initial reads both sides share: a read compares its keys with each
// earlier write's and initial read's of the same state, so the alias cases
// of keys (equal or not) are forks too. On every path the two must agree on
// the outcome (0 ok, k the 1-based index of the require's error in order of
// first appearance, LR_FAULT for the interpreter's overflow, underflow,
// division by zero or u128 overflow) and, when ok, on the final value of
// every cell either side wrote; a revert is rolled back by the embedder
// (the interpreter), so its cells are not compared. One assumption: a bool
// cell holds 0 or 1, so lr_bool of a bool cell's value is that value (the
// reference reads a bool as word != 0; the interpreter reads the word).
// A path budget per op bounds the run: an op past it fails validation.
//
// Built after rt.tl sys.tl u256.tl lex.tl parse.tl.

const T0_MB = 1048576;
const T0_TOK = 262144;
const T0_TOK8 = 262136;
const T0_FNS = 16384;
const T0_ST = 16384;
const T0_NW = 8192;
const T0_AS = 8192;
const T0_RV = 8212;
const T0_SL = 8216;
const T0_NODES = 65536;
const T0_NODES1 = 65535;
const T0_HT = 131072;
const T0_HMASK = 131071;
const T0_FACTS = 16384;
const T0_WL = 4096;
const T0_IR = 4096;
const T0_DV = 16384;
const T0_MAXP = 262144;
const T0_DEP = 256;
const T0_ERRS = 4096;
const T0_KS = 256;
const T0_AH = 65536;
const T0_AHM = 65535;
const T0_BIG = 4611686018427387904;
const T0_FAULT = 4294967295;
const T0_ALL = 18446744073709551615;

// Token kinds of the module text.
const MK_ID = 1;
const MK_NUM = 2;
const MK_P = 3;
const MK_STR = 4;
const MK_BAD = 5;
const MK_EOF = 6;
// Two-character punctuation: c1 * 256 + c2.
const MP_EQ = 15677;
const MP_NE = 8509;
const MP_ARROW = 11582;

// IR statement kinds of an op's function.
const M0_SET = 1;
const M0_COPY = 2;
const M0_RVC = 3;
const M0_BOOL = 4;
const M0_GET = 5;
const M0_PUT = 6;
const M0_NOP = 7;
const M0_DIV = 8;
const M0_DIVC = 9;
const M0_CSET = 10;
const M0_RET = 11;
const M0_IF = 12;
// Conditions of an if: c, lr_cmp, lr_add, lr_sub, lr_mul, lr_mulc,
// lr_iszero, lr_hi128 (compared with == or != to a number).
const MC_C = 1;
const MC_CMP = 2;
const MC_ADD = 3;
const MC_SUB = 4;
const MC_MUL = 5;
const MC_MULC = 6;
const MC_ISZ = 7;
const MC_HI = 8;

// Term kinds; term 0 is none.
const T0N_K = 1;
const T0N_ARG = 2;
const T0N_UNDEF = 3;
const T0N_INIT = 4;
const T0N_ADD = 5;
const T0N_SUB = 6;
const T0N_MUL = 7;
const T0N_DIV = 8;
const T0N_BOOL = 9;

// Fact kinds: a comparison (0 less, 1 equal, 2 greater, 3 not equal) and
// an add's or a product's overflow (0 or 1).
const T0F_CMP = 1;
const T0F_ADD = 2;
const T0F_MUL = 3;

// Why an op failed (t0_msg's index).
const W0_NOFN = 1;
const W0_TOKEN = 2;
const W0_LOOP = 3;
const W0_ADDR = 4;
const W0_DEEP = 5;
const W0_WSWRITE = 6;
const W0_NORET = 7;
const W0_SLOOP = 8;
const W0_SEXPR = 9;
const W0_SKEY = 10;
const W0_OUTCOME = 11;
const W0_CELL = 12;
const W0_PATHS = 13;
const W0_BUDGET = 14;
const W0_NONDET = 15;
const W0_DIVC0 = 16;
const W0_SSTMT = 17;
const W0_STATE = 18;

var t0_kw: [u8; 224] = "fnletifelsereturnwhilefuelconstwacu64LR_FAULTlr_setlr_copylr_boollr_addlr_sublr_mullr_mulclr_divlr_divclr_cmplr_iszerolr_hi128bufaddroplr_zeroarena_allocw_from_be_ws_get_put_pfresh_pforget_rv_w_call_N_OPS_E__S__O__an_aj_ael";
const KW_FN = 2;
const KW_LET = 515;
const KW_IF = 1282;
const KW_ELSE = 1796;
const KW_RETURN = 2822;
const KW_WHILE = 4357;
const KW_FUEL = 5636;
const KW_CONST = 6661;
const KW_W = 7937;
const KW_A = 8193;
const KW_C = 8449;
const KW_U64 = 8707;
const KW_LR_FAULT = 9480;
const KW_LR_SET = 11526;
const KW_LR_COPY = 13063;
const KW_LR_BOOL = 14855;
const KW_LR_ADD = 16646;
const KW_LR_SUB = 18182;
const KW_LR_MUL = 19718;
const KW_LR_MULC = 21255;
const KW_LR_DIV = 23046;
const KW_LR_DIVC = 24583;
const KW_LR_CMP = 26374;
const KW_LR_ISZERO = 27913;
const KW_LR_HI128 = 30216;
const KW_BUFADDR = 32263;
const KW_OP = 34050;
const KW_LR_ZERO = 34567;
const KW_ARENA_ALLOC = 36363;
const KW_W_FROM_BE = 39177;
const KWP_WS = 41475;
const KWP_GET = 42244;
const KWP_PUT = 43268;
const KWP_PFRESH = 44295;
const KWP_PFORGET = 46088;
const KWP_RV = 48131;
const KWP_W = 48898;
const KWP_CALL = 49413;
const KWP_N_OPS = 50694;
const KWP_E_ = 52227;
const KWP_S_ = 52995;
const KWP_O_ = 53763;

var t0_msgs: [u8; 1024] = "ok|module: no function for the op|module: unexpected token|module: loops are not supported yet|module: bad word address|module: nesting too deep|module: writes a word P_ws sets|module: falls off its end|source: for loops and walks are not supported yet|source: unsupported expression|source: unsupported key|outcome differs|cell differs|path budget exceeded|term, fact or decision budget exceeded|nondeterministic run|lr_divc by 0|source: unsupported statement|module: bad state index|";

// ---- the module text and its tokens ----

var t0_m: [u8; T0_MB];
@range(T0_MB) var t0_mn: u64;
var tk0_k: [u64; T0_TOK];
var tk0_v: [u64; T0_TOK];
@range(T0_MB) var tk0_s: [u64; T0_TOK];
@range(T0_MB) var tk0_e: [u64; T0_TOK];
@range(T0_MB) var tk0_l: [u64; T0_TOK];
@capacity(T0_TOK8, fatal) var t0_tn: u64;
// Functions: the token of each fn's name.
@range(T0_TOK) var t0_fn: [u64; T0_FNS];
@capacity(T0_FNS, fatal) var t0_nfn: u64;
// The prefix: module bytes t0_pxs..t0_pxs + t0_pxn.
@range(T0_MB) var t0_pxs: u64;
@range(T0_MB) var t0_pxn: u64;

// The module byte at i, or 0 past the end.
@total fn t0_mb(i: u64) -> u64 {
    if i < t0_mn && i < T0_MB {
        return t0_m[i];
    }
    return 0;
}

@total fn t0_isword(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

@total fn t0_addtok(k: u64, v: u64, s: u64, e: u64, l: u64) -> u64 {
    let n = t0_tn;
    if n >= T0_TOK8 || s > T0_MB || e > T0_MB || l > T0_MB {
        rt_fatal(1);
    }
    tk0_k[n] = k;
    tk0_v[n] = v;
    tk0_s[n] = s;
    tk0_e[n] = e;
    tk0_l[n] = l;
    t0_tn = n + 1;
    return 0;
}

// The value of the number at module bytes s..e (decimal or 0x hex); sets
// t0_nbad past 2^64 - 1 or on a stray character.
var t0_nbad: u64;
@total fn t0_numval(s: u64, e: u64) -> u64 {
    let v = 0;
    let i = s;
    let hex = 0;
    if t0_mb(s) == '0' && (t0_mb(s + 1) == 'x' || t0_mb(s + 1) == 'X') && e > s + 2 {
        hex = 1;
        i = s + 2;
    }
    while i < e && i < T0_MB fuel T0_MB {
        let c = t0_m[i];
        let d = 99;
        if c >= '0' && c <= '9' {
            d = c - '0';
        } else if hex && c >= 'a' && c <= 'f' {
            d = c - 'a' + 10;
        } else if hex && c >= 'A' && c <= 'F' {
            d = c - 'A' + 10;
        }
        let b = 10;
        if hex {
            b = 16;
        }
        if d >= b {
            t0_nbad = 1;
            return 0;
        }
        if v > T0_ALL / b {
            t0_nbad = 1;
            return 0;
        }
        let m = v * b;
        if m > T0_ALL - d {
            t0_nbad = 1;
            return 0;
        }
        v = m + d;
        i = i + 1;
    }
    return v;
}

// Tokenize t0_m[0..t0_mn]: identifiers, numbers, strings and character
// literals (kept whole), punctuation (== != && || -> <= >= << >> as one);
// // comments skipped. 1 on a table overflow.
fn t0_lex() -> u64 {
    t0_tn = 0;
    let i = 0;
    let line = 1;
    let n = t0_mn;
    if n > T0_MB {
        rt_fatal(1);
    }
    let pass = 0;
    while pass < T0_TOK8 fuel T0_TOK8 {
        let cmt = 0;
        while i < n && i < T0_MB fuel T0_MB {
            let c = t0_m[i];
            if c == '\n' {
                if line < T0_MB {
                    line = line + 1;
                }
                cmt = 0;
            } else if cmt != 0 {
                cmt = 1;
            } else if c == ' ' || c == '\t' || c == '\r' {
                cmt = 0;
            } else if c == '/' && t0_mb(i + 1) == '/' {
                cmt = 1;
            } else {
                break;
            }
            i = i + 1;
        }
        if i >= n || i >= T0_MB {
            t0_addtok(MK_EOF, 0, n, n, line);
            return 0;
        }
        let start = i;
        let c = t0_m[i];
        let k = MK_P;
        let v = c;
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' {
            while i < n && i < T0_MB && t0_isword(t0_m[i]) fuel T0_MB {
                i = i + 1;
            }
            k = MK_ID;
            v = 0;
        } else if c >= '0' && c <= '9' {
            while i < n && i < T0_MB && t0_isword(t0_m[i]) fuel T0_MB {
                i = i + 1;
            }
            t0_nbad = 0;
            v = t0_numval(start, i);
            k = MK_NUM;
            if t0_nbad {
                k = MK_BAD;
            }
        } else if c == '"' || c == 39 {
            i = i + 1;
            let esc = 0;
            while i < n && i < T0_MB fuel T0_MB {
                let ch = t0_m[i];
                i = i + 1;
                if esc != 0 {
                    esc = 0;
                } else if ch == 92 {
                    esc = 1;
                } else if ch == c || ch == '\n' {
                    break;
                }
            }
            k = MK_STR;
            v = 0;
        } else {
            let d = t0_mb(i + 1);
            if (d == '=' && (c == '=' || c == '!' || c == '<' || c == '>')) || (c == '&' && d == '&') || (c == '|' && d == '|') || (c == '-' && d == '>') || (c == '<' && d == '<') || (c == '>' && d == '>') {
                v = c * 256 + d;
                i = i + 2;
            } else {
                i = i + 1;
            }
        }
        if i > n {
            i = n;
        }
        t0_addtok(k, v, start, i, line);
        pass = pass + 1;
    }
    return 1;
}

@total fn t0_tk(t: u64) -> u64 {
    if t < t0_tn && t < T0_TOK {
        return tk0_k[t];
    }
    return MK_EOF;
}

@total fn t0_tv(t: u64) -> u64 {
    if t < t0_tn && t < T0_TOK {
        return tk0_v[t];
    }
    return 0;
}

@total fn t0_tl(t: u64) -> u64 {
    if t < t0_tn && t < T0_TOK {
        return tk0_l[t];
    }
    return 0;
}

// Token t is the punctuation v.
@total fn t0_pu(t: u64, v: u64) -> u64 {
    return t0_tk(t) == MK_P && t0_tv(t) == v;
}

// Module bytes p.. spell keyword w (offset << 8 | length): its length, or 0.
@total fn t0_mkw(p: u64, w: u64) -> u64 {
    let o = w >> 8;
    let n = w & 255;
    if o >= 224 || n > 224 - o || p > T0_MB {
        return 0;
    }
    let i = 0;
    while i < n fuel 224 {
        let j = o + i;
        if j >= 224 {
            return 0;
        }
        if t0_mb(p + i) != t0_kw[j] {
            return 0;
        }
        i = i + 1;
    }
    return n;
}

// Token t is the identifier w.
@total fn t0_is(t: u64, w: u64) -> u64 {
    if t0_tk(t) != MK_ID || t >= T0_TOK {
        return 0;
    }
    let s = tk0_s[t];
    let e = tk0_e[t];
    if e < s || e - s != (w & 255) {
        return 0;
    }
    return t0_mkw(s, w) != 0;
}

// Where token t continues after the prefix (an identifier starting with
// it), or T0_ALL.
@total fn t0_after(t: u64) -> u64 {
    if t0_tk(t) != MK_ID || t >= T0_TOK {
        return T0_ALL;
    }
    let s = tk0_s[t];
    let e = tk0_e[t];
    let n = t0_pxn;
    if e < s || e - s < n || n == 0 {
        return T0_ALL;
    }
    let i = 0;
    while i < n && i < T0_MB fuel T0_MB {
        if t0_mb(s + i) != t0_mb(t0_pxs + i) {
            return T0_ALL;
        }
        i = i + 1;
    }
    return s + n;
}

// Token t is the prefix followed by keyword w (which starts with '_').
@total fn t0_isp(t: u64, w: u64) -> u64 {
    let p = t0_after(t);
    if p == T0_ALL || t >= T0_TOK {
        return 0;
    }
    let e = tk0_e[t];
    if e < p || e - p != (w & 255) {
        return 0;
    }
    return t0_mkw(p, w) != 0;
}

// Module bytes p..e equal source bytes s..e2.
@total fn t0_meqsrc(p: u64, e: u64, s: u64, e2: u64) -> u64 {
    if p > T0_MB || s > MAX_SRC || e < p || e2 < s || e - p != e2 - s || e > T0_MB || e2 > MAX_SRC {
        return 0;
    }
    let i = 0;
    while i < e - p && i < T0_MB fuel T0_MB {
        if t0_mb(p + i) != at(s + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Token t is the prefix, '_' and source bytes s..e (an op's function).
@total fn t0_isop(t: u64, s: u64, e: u64) -> u64 {
    let p = t0_after(t);
    if p >= T0_MB || t >= T0_TOK || t0_mb(p) != '_' {
        return 0;
    }
    return t0_meqsrc(p + 1, tk0_e[t], s, e);
}

// The prefix from "const P_N_OPS = n;" and every fn's name token; 1 when
// there is no such const.
fn t0_scan() -> u64 {
    t0_nfn = 0;
    t0_pxn = 0;
    let t = 0;
    let n = t0_tn;
    while t < n && t < T0_TOK8 fuel T0_TOK {
        if t0_is(t, KW_FN) && t0_tk(t + 1) == MK_ID && t0_pu(t + 2, '(') {
            if t0_nfn >= T0_FNS {
                fail(K_LIMIT, 0);
            }
            t0_fn[t0_nfn] = t + 1;
            t0_nfn = t0_nfn + 1;
        }
        if t0_pxn == 0 && t0_is(t, KW_CONST) && t0_tk(t + 1) == MK_ID {
            let s = tk0_s[t + 1];
            let e = tk0_e[t + 1];
            if e > s && e >= 7 {
                let d = e - s;
                if d >= 7 && t0_mkw(e - 6, KWP_N_OPS) != 0 {
                    t0_pxs = s;
                    t0_pxn = d - 6;
                }
            }
        }
        t = t + 1;
    }
    return t0_pxn == 0;
}

// The fn named by the prefix and keyword w, or by the prefix, '_' and
// source bytes s..e when w is 0: its name token, or T0_ALL.
fn t0_findfn(w: u64, s: u64, e: u64) -> u64 {
    let i = 0;
    while i < t0_nfn && i < T0_FNS fuel T0_FNS {
        let t = t0_fn[i];
        if (w != 0 && t0_isp(t, w)) || (w == 0 && t0_isop(t, s, e)) {
            return t;
        }
        i = i + 1;
    }
    return T0_ALL;
}

// ---- the workspace and the op functions, parsed ----

// The workspace: t0_wsn words; word k set once by P_ws to constant
// t0_wsc[k] - 1 (an index into t0_kl), 0 when not set.
@range(T0_NW) var t0_wsn: u64;
var t0_wsc: [u64; T0_NW];
var t0_kl: [u64; T0_KS];
@capacity(T0_KS, drop) var t0_nk: u64;

// Parse position, the first error (W0_*) and its line.
@capacity(T0_TOK8, drop) var t0_p: u64;
var t0_perr: u64;
var t0_pline: u64;

@total fn t0_err(w: u64) -> u64 {
    if t0_perr == 0 {
        t0_perr = w;
        t0_pline = t0_tl(t0_p);
    }
    return 0;
}

@total fn t0_adv() -> u64 {
    if t0_p < T0_TOK8 {
        t0_p = t0_p + 1;
    } else {
        t0_err(W0_TOKEN);
    }
    return 0;
}

// Consume punctuation v.
@total fn t0_eat(v: u64) -> u64 {
    if t0_perr != 0 {
        return 0;
    }
    if !t0_pu(t0_p, v) {
        return t0_err(W0_TOKEN);
    }
    return t0_adv();
}

// Consume identifier w.
@total fn t0_eatw(w: u64) -> u64 {
    if t0_perr != 0 {
        return 0;
    }
    if !t0_is(t0_p, w) {
        return t0_err(W0_TOKEN);
    }
    return t0_adv();
}

// Consume the prefix and identifier w.
@total fn t0_eatp(w: u64) -> u64 {
    if t0_perr != 0 {
        return 0;
    }
    if !t0_isp(t0_p, w) {
        return t0_err(W0_TOKEN);
    }
    return t0_adv();
}

// Consume a number: its value.
@total fn t0_num() -> u64 {
    if t0_perr != 0 {
        return 0;
    }
    if t0_tk(t0_p) != MK_NUM {
        t0_err(W0_TOKEN);
        return 0;
    }
    let v = t0_tv(t0_p);
    t0_adv();
    return v;
}

// fn P_ws() -> u64 { if P_w == 0 { P_w = arena_alloc(N); lr_zero(P_w);
// lr_set(P_w + K, l0, l1, l2, l3); ... } return P_w; }: the workspace's
// size and its set words; 1 when the fn has another shape.
fn t0_pws() -> u64 {
    let t = t0_findfn(KWP_WS, 0, 0);
    if t == T0_ALL {
        return 1;
    }
    t0_perr = 0;
    if t > T0_TOK8 {
        return 1;
    }
    t0_p = t;
    t0_adv();
    t0_eat('(');
    t0_eat(')');
    t0_eat(MP_ARROW);
    t0_eatw(KW_U64);
    t0_eat('{');
    t0_eatw(KW_IF);
    t0_eatp(KWP_W);
    t0_eat(MP_EQ);
    if t0_num() != 0 {
        t0_err(W0_TOKEN);
    }
    t0_eat('{');
    t0_eatp(KWP_W);
    t0_eat('=');
    t0_eatw(KW_ARENA_ALLOC);
    t0_eat('(');
    let size = t0_num();
    t0_eat(')');
    t0_eat(';');
    t0_eatw(KW_LR_ZERO);
    t0_eat('(');
    t0_eatp(KWP_W);
    t0_eat(')');
    t0_eat(';');
    if size % 32 != 0 || size == 0 || size > T0_NW * 32 {
        return 1;
    }
    t0_wsn = size / 32;
    let k = 0;
    while k < T0_NW fuel T0_NW {
        t0_wsc[k] = 0;
        k = k + 1;
    }
    t0_nk = 0;
    // word 0 is zero
    t0_kl[0] = 0;
    t0_kl[1] = 0;
    t0_kl[2] = 0;
    t0_kl[3] = 0;
    t0_nk = 4;
    t0_wsc[0] = 1;
    let it = 0;
    while it < 64 && t0_perr == 0 && t0_is(t0_p, KW_LR_SET) fuel 64 {
        t0_adv();
        t0_eat('(');
        t0_eatp(KWP_W);
        let off = 0;
        if t0_pu(t0_p, '+') {
            t0_adv();
            off = t0_num();
        }
        let wk = off / 32;
        if off % 32 != 0 || wk >= t0_wsn || wk >= T0_NW || t0_nk > T0_KS - 4 {
            return 1;
        }
        let j = 0;
        while j < 4 fuel 4 {
            t0_eat(',');
            t0_kl[t0_nk + j] = t0_num();
            j = j + 1;
        }
        t0_eat(')');
        t0_eat(';');
        t0_wsc[wk] = t0_nk / 4 + 1;
        t0_nk = t0_nk + 4;
        it = it + 1;
    }
    t0_eat('}');
    t0_eatw(KW_RETURN);
    t0_eatp(KWP_W);
    t0_eat(';');
    t0_eat('}');
    return t0_perr != 0;
}

// The op function's statements: kind, operands a..f, next statement,
// then and else blocks (NIL: none).
var ms_k: [u64; T0_ST];
var ms_a: [u64; T0_ST];
var ms_b: [u64; T0_ST];
var ms_c: [u64; T0_ST];
var ms_d: [u64; T0_ST];
var ms_e: [u64; T0_ST];
var ms_f: [u64; T0_ST];
var ms_n: [u64; T0_ST];
var ms_t: [u64; T0_ST];
var ms_el: [u64; T0_ST];
@capacity(T0_ST, drop) var t0_ns: u64;
// The op's parameter count (argument words a + 32 i, i below it).
@range(MAX_PARAMS) var t0_np: u64;

@total fn t0_new(k: u64) -> u64 {
    let n = t0_ns;
    if n >= T0_ST {
        t0_err(W0_BUDGET);
        return 0;
    }
    ms_k[n] = k;
    ms_a[n] = 0;
    ms_b[n] = 0;
    ms_c[n] = 0;
    ms_d[n] = 0;
    ms_e[n] = 0;
    ms_f[n] = 0;
    ms_n[n] = NIL;
    ms_t[n] = NIL;
    ms_el[n] = NIL;
    t0_ns = n + 1;
    return n;
}

// A word: w, w + K, a, a + K (K a multiple of 32 inside the workspace or
// the arguments), or bufaddr(P_rv) when rv: its slot.
@total fn t0_addr(rv: u64) -> u64 {
    if t0_perr != 0 {
        return 0;
    }
    let t = t0_p;
    let isw = t0_is(t, KW_W);
    if isw || t0_is(t, KW_A) {
        t0_adv();
        let off = 0;
        if t0_pu(t0_p, '+') {
            t0_adv();
            off = t0_num();
        }
        if off % 32 != 0 {
            t0_err(W0_ADDR);
            return 0;
        }
        let k = off / 32;
        if isw {
            if k >= t0_wsn {
                t0_err(W0_ADDR);
                return 0;
            }
            return k;
        }
        if k >= t0_np {
            t0_err(W0_ADDR);
            return 0;
        }
        return T0_AS + k;
    }
    if rv && t0_is(t, KW_BUFADDR) && t0_pu(t + 1, '(') && t0_isp(t + 2, KWP_RV) && t0_pu(t + 3, ')') {
        t0_adv();
        t0_adv();
        t0_adv();
        t0_adv();
        return T0_RV;
    }
    t0_err(W0_TOKEN);
    return 0;
}

// ", word" and ", number" as parts of argument lists.
@total fn t0_caddr() -> u64 {
    t0_eat(',');
    return t0_addr(0);
}

@total fn t0_cnum() -> u64 {
    t0_eat(',');
    return t0_num();
}

// The condition of an if, as statement s's operands.
fn t0_pcond(s: u64) -> u64 {
    if s >= T0_ST {
        fail(K_LIMIT, 0);
    }
    let t = t0_p;
    if t0_is(t, KW_C) {
        t0_adv();
        ms_a[s] = MC_C;
    } else if t0_is(t, KW_LR_CMP) {
        t0_adv();
        t0_eat('(');
        ms_a[s] = MC_CMP;
        ms_b[s] = t0_addr(0);
        ms_c[s] = t0_caddr();
        t0_eat(')');
    } else if t0_is(t, KW_LR_ADD) || t0_is(t, KW_LR_SUB) || t0_is(t, KW_LR_MUL) {
        if t0_is(t, KW_LR_ADD) {
            ms_a[s] = MC_ADD;
        } else if t0_is(t, KW_LR_SUB) {
            ms_a[s] = MC_SUB;
        } else {
            ms_a[s] = MC_MUL;
        }
        t0_adv();
        t0_eat('(');
        ms_b[s] = t0_addr(0);
        ms_c[s] = t0_caddr();
        ms_d[s] = t0_caddr();
        t0_eat(')');
    } else if t0_is(t, KW_LR_MULC) {
        t0_adv();
        t0_eat('(');
        ms_a[s] = MC_MULC;
        ms_b[s] = t0_addr(0);
        ms_c[s] = t0_caddr();
        ms_d[s] = t0_cnum();
        t0_eat(')');
    } else if t0_is(t, KW_LR_ISZERO) || t0_is(t, KW_LR_HI128) {
        if t0_is(t, KW_LR_ISZERO) {
            ms_a[s] = MC_ISZ;
        } else {
            ms_a[s] = MC_HI;
        }
        t0_adv();
        t0_eat('(');
        ms_b[s] = t0_addr(0);
        t0_eat(')');
    } else {
        return t0_err(W0_TOKEN);
    }
    if t0_pu(t0_p, MP_EQ) {
        ms_e[s] = 0;
    } else if t0_pu(t0_p, MP_NE) {
        ms_e[s] = 1;
    } else {
        return t0_err(W0_TOKEN);
    }
    t0_adv();
    ms_f[s] = t0_num();
    return 0;
}

// One statement other than an if: its index.
fn t0_pstmt() -> u64 {
    let t = t0_p;
    let s = 0;
    if t0_is(t, KW_C) {
        t0_adv();
        t0_eat('=');
        s = t0_new(M0_CSET);
        ms_a[s] = t0_num();
    } else if t0_is(t, KW_RETURN) {
        t0_adv();
        s = t0_new(M0_RET);
        if t0_is(t0_p, KW_LR_FAULT) {
            t0_adv();
            ms_a[s] = T0_FAULT;
        } else {
            ms_a[s] = t0_num();
        }
    } else if t0_is(t, KW_LR_SET) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_SET);
        ms_a[s] = t0_addr(0);
        ms_b[s] = t0_cnum();
        ms_c[s] = t0_cnum();
        ms_d[s] = t0_cnum();
        ms_e[s] = t0_cnum();
        t0_eat(')');
    } else if t0_is(t, KW_LR_COPY) {
        t0_adv();
        t0_eat('(');
        let d = t0_addr(1);
        let x = t0_caddr();
        t0_eat(')');
        if d == T0_RV {
            s = t0_new(M0_RVC);
        } else {
            s = t0_new(M0_COPY);
        }
        ms_a[s] = d;
        ms_b[s] = x;
    } else if t0_is(t, KW_LR_BOOL) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_BOOL);
        ms_a[s] = t0_addr(0);
        t0_eat(')');
    } else if t0_is(t, KW_LR_DIV) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_DIV);
        ms_a[s] = t0_addr(0);
        ms_b[s] = t0_caddr();
        ms_c[s] = t0_caddr();
        t0_eat(')');
    } else if t0_is(t, KW_LR_DIVC) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_DIVC);
        ms_a[s] = t0_addr(0);
        ms_b[s] = t0_caddr();
        ms_c[s] = t0_cnum();
        t0_eat(')');
    } else if t0_isp(t, KWP_GET) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_GET);
        ms_a[s] = t0_addr(0);
        ms_b[s] = t0_cnum();
        ms_c[s] = t0_caddr();
        ms_d[s] = t0_caddr();
        t0_eat(')');
    } else if t0_isp(t, KWP_PUT) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_PUT);
        ms_a[s] = t0_num();
        ms_b[s] = t0_caddr();
        ms_c[s] = t0_caddr();
        ms_d[s] = t0_caddr();
        t0_eat(')');
    } else if t0_isp(t, KWP_PFRESH) {
        t0_adv();
        t0_eat('(');
        t0_eat(')');
        s = t0_new(M0_NOP);
    } else if t0_isp(t, KWP_PFORGET) {
        t0_adv();
        t0_eat('(');
        s = t0_new(M0_NOP);
        ms_a[s] = t0_num();
        ms_b[s] = t0_caddr();
        ms_c[s] = t0_caddr();
        t0_eat(')');
    } else if t0_is(t, KW_LET) || t0_is(t, KW_WHILE) {
        t0_err(W0_LOOP);
        return 0;
    } else {
        t0_err(W0_TOKEN);
        return 0;
    }
    t0_eat(';');
    if s >= T0_ST {
        fail(K_LIMIT, 0);
    }
    return s;
}

// Statements up to (not past) the block's '}': the first, or NIL.
@rec(T0_DEP) fn t0_pblock(dep: u64) -> u64 {
    if dep == 0 {
        t0_err(W0_DEEP);
        return NIL;
    }
    let first = NIL;
    let last = NIL;
    let it = 0;
    while it < T0_ST && t0_perr == 0 && !t0_pu(t0_p, '}') && t0_tk(t0_p) != MK_EOF fuel T0_ST {
        let s = 0;
        if t0_is(t0_p, KW_IF) {
            t0_adv();
            s = t0_new(M0_IF);
            t0_pcond(s);
            t0_eat('{');
            let th = t0_pblock(dep - 1);
            t0_eat('}');
            let el = NIL;
            if t0_is(t0_p, KW_ELSE) {
                t0_adv();
                t0_eat('{');
                el = t0_pblock(dep - 1);
                t0_eat('}');
            }
            if s >= T0_ST {
                fail(K_LIMIT, 0);
            }
            ms_t[s] = th;
            ms_el[s] = el;
        } else {
            s = t0_pstmt();
        }
        if t0_perr != 0 {
            return NIL;
        }
        if first == NIL {
            first = s;
        } else {
            if last >= T0_ST {
                fail(K_LIMIT, 0);
            }
            ms_n[last] = s;
        }
        last = s;
        it = it + 1;
    }
    return first;
}

// fn P_<op>(a: u64) -> u64 { let w = P_ws(); let c = 0; ... } at name
// token t: its first statement (t0_perr set on any other shape).
fn t0_pfn(t: u64) -> u64 {
    t0_perr = 0;
    t0_ns = 0;
    if t > T0_TOK8 {
        t0_err(W0_TOKEN);
        return NIL;
    }
    t0_p = t;
    t0_adv();
    t0_eat('(');
    t0_eatw(KW_A);
    t0_eat(':');
    t0_eatw(KW_U64);
    t0_eat(')');
    t0_eat(MP_ARROW);
    t0_eatw(KW_U64);
    t0_eat('{');
    t0_eatw(KW_LET);
    t0_eatw(KW_W);
    t0_eat('=');
    t0_eatp(KWP_WS);
    t0_eat('(');
    t0_eat(')');
    t0_eat(';');
    t0_eatw(KW_LET);
    t0_eatw(KW_C);
    t0_eat('=');
    if t0_num() != 0 {
        t0_err(W0_TOKEN);
    }
    t0_eat(';');
    if t0_perr != 0 {
        return NIL;
    }
    let first = t0_pblock(T0_DEP);
    t0_eat('}');
    return first;
}


// ---- terms, decisions and facts (per path) ----

var nk0: [u64; T0_NODES];
var n0a: [u64; T0_NODES];
var n0b: [u64; T0_NODES];
var n0c: [u64; T0_NODES];
var n0d: [u64; T0_NODES];
@capacity(T0_NODES1, drop) var t0_nn: u64;
var t0_ht: [u64; T0_HT];
var t0_htg: [u64; T0_HT];
@capacity(T0_BIG, fatal) var t0_gen: u64;
// A budget ran out on this path (terms, facts, decisions, cells).
var t0_ovf: u64;

@total fn t0_nk(t: u64) -> u64 {
    if t < T0_NODES {
        return nk0[t];
    }
    return 0;
}

@total fn t0_na(t: u64) -> u64 {
    if t < T0_NODES {
        return n0a[t];
    }
    return 0;
}

@total fn t0_nb(t: u64) -> u64 {
    if t < T0_NODES {
        return n0b[t];
    }
    return 0;
}

@total fn t0_nc(t: u64) -> u64 {
    if t < T0_NODES {
        return n0c[t];
    }
    return 0;
}

@total fn t0_nd(t: u64) -> u64 {
    if t < T0_NODES {
        return n0d[t];
    }
    return 0;
}

fn t0_node(k: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let h = wmul(wadd(k, 0x9e3779b97f4a7c15), 0xff51afd7ed558ccd);
    h = wmul(wadd(h, a), 0xc4ceb9fe1a85ec53);
    h = wmul(wadd(h, b), 0x9e3779b97f4a7c15);
    h = wmul(wadd(h, c), 0xff51afd7ed558ccd);
    h = wmul(wadd(h, d), 0xc4ceb9fe1a85ec53);
    let i = (h >> 40) & T0_HMASK;
    let q = 0;
    while q < T0_HT fuel T0_HT {
        if t0_htg[i] != t0_gen {
            let n = t0_nn;
            if n >= T0_NODES1 {
                t0_ovf = 1;
                return 0;
            }
            nk0[n] = k;
            n0a[n] = a;
            n0b[n] = b;
            n0c[n] = c;
            n0d[n] = d;
            t0_htg[i] = t0_gen;
            t0_ht[i] = n;
            t0_nn = n + 1;
            return n;
        }
        let n = t0_ht[i];
        if n < T0_NODES && nk0[n] == k && n0a[n] == a && n0b[n] == b && n0c[n] == c && n0d[n] == d {
            return n;
        }
        i = (i + 1) & T0_HMASK;
        q = q + 1;
    }
    t0_ovf = 1;
    return 0;
}

fn t0_k(l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    return t0_node(T0N_K, l0, l1, l2, l3);
}

fn t0_kz() -> u64 {
    return t0_k(0, 0, 0, 0);
}

@total fn t0_isk(t: u64) -> u64 {
    return t0_nk(t) == T0N_K;
}

@total fn t0_iszk(t: u64) -> u64 {
    return t0_isk(t) && (t0_na(t) | t0_nb(t) | t0_nc(t) | t0_nd(t)) == 0;
}

@total fn t0_ismax(t: u64) -> u64 {
    return t0_isk(t) && (t0_na(t) & t0_nb(t) & t0_nc(t) & t0_nd(t)) == T0_ALL;
}

// Constants a and b: 0 if a < b, 1 if equal, 2 if greater.
@total fn t0_kcmp(a: u64, b: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        let x = 0;
        let y = 0;
        if k == 0 {
            x = t0_nd(a);
            y = t0_nd(b);
        } else if k == 1 {
            x = t0_nc(a);
            y = t0_nc(b);
        } else if k == 2 {
            x = t0_nb(a);
            y = t0_nb(b);
        } else {
            x = t0_na(a);
            y = t0_na(b);
        }
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        k = k + 1;
    }
    return 1;
}

// A commutative term: operands in id order.
fn t0_cnode(k: u64, a: u64, b: u64) -> u64 {
    if a > b {
        return t0_node(k, b, a, 0, 0);
    }
    return t0_node(k, a, b, 0, 0);
}

// a + b with its carry into t0_carry when both are constants (folded).
var t0_carry: u64;
fn t0_add(a: u64, b: u64) -> u64 {
    if t0_isk(a) && t0_isk(b) {
        let x0 = wadd(t0_na(a), t0_na(b));
        let c0 = x0 < t0_na(a);
        let y1 = wadd(t0_nb(a), t0_nb(b));
        let x1 = wadd(y1, c0);
        let c1 = (y1 < t0_nb(a)) | (x1 < y1);
        let y2 = wadd(t0_nc(a), t0_nc(b));
        let x2 = wadd(y2, c1);
        let c2 = (y2 < t0_nc(a)) | (x2 < y2);
        let y3 = wadd(t0_nd(a), t0_nd(b));
        let x3 = wadd(y3, c2);
        t0_carry = (y3 < t0_nd(a)) | (x3 < y3);
        return t0_k(x0, x1, x2, x3);
    }
    return t0_cnode(T0N_ADD, a, b);
}

fn t0_sub(a: u64, b: u64) -> u64 {
    if t0_isk(a) && t0_isk(b) {
        let x0 = wsub(t0_na(a), t0_na(b));
        let c0 = t0_na(a) < t0_na(b);
        let y1 = wsub(t0_nb(a), t0_nb(b));
        let x1 = wsub(y1, c0);
        let c1 = (t0_nb(a) < t0_nb(b)) | (y1 < c0);
        let y2 = wsub(t0_nc(a), t0_nc(b));
        let x2 = wsub(y2, c1);
        let c2 = (t0_nc(a) < t0_nc(b)) | (y2 < c1);
        let y3 = wsub(t0_nd(a), t0_nd(b));
        let x3 = wsub(y3, c2);
        return t0_k(x0, x1, x2, x3);
    }
    return t0_node(T0N_SUB, a, b, 0, 0);
}

// Decisions: the path's forks in order, value and arity; t0_fi the next.
var dv_v: [u64; T0_DV];
var dv_a: [u64; T0_DV];
@range(T0_DV) var t0_ndv: u64;
@range(T0_DV) var t0_fi: u64;
var t0_nondet: u64;

// One fork of arity n (2 or 3): its value on this path.
fn t0_decide(n: u64) -> u64 {
    let f = t0_fi;
    if f < t0_ndv && f < T0_DV {
        if dv_a[f] != n {
            t0_nondet = 1;
        }
        t0_fi = f + 1;
        return dv_v[f];
    }
    if f >= T0_DV - 1 {
        t0_ovf = 1;
        return 0;
    }
    dv_v[f] = 0;
    dv_a[f] = n;
    t0_ndv = f + 1;
    t0_fi = f + 1;
    return 0;
}

// Union-find over terms: a class's root and its constant (0: none).
var uf_p: [u64; T0_NODES];
var uf_k: [u64; T0_NODES];
var uf_g: [u64; T0_NODES];

fn t0_ufinit(x: u64) -> u64 {
    if x >= T0_NODES {
        fail(K_LIMIT, 0);
    }
    if uf_g[x] != t0_gen {
        uf_g[x] = t0_gen;
        uf_p[x] = x;
        uf_k[x] = 0;
        if t0_isk(x) {
            uf_k[x] = x;
        }
    }
    return 0;
}

fn t0_find(x: u64) -> u64 {
    if x >= T0_NODES {
        fail(K_LIMIT, 0);
    }
    let r = x;
    let q = 0;
    while q < T0_NODES fuel T0_NODES {
        t0_ufinit(r);
        let p = uf_p[r];
        if p == r || p >= T0_NODES {
            return r;
        }
        r = p;
        q = q + 1;
    }
    return r;
}

fn t0_union(x: u64, y: u64) -> u64 {
    let rx = t0_find(x);
    let ry = t0_find(y);
    if rx == ry || rx >= T0_NODES || ry >= T0_NODES {
        return 0;
    }
    uf_p[rx] = ry;
    if uf_k[ry] == 0 {
        uf_k[ry] = uf_k[rx];
    }
    return 0;
}

@total fn t0_kof(r: u64) -> u64 {
    if r < T0_NODES && uf_g[r] == t0_gen {
        return uf_k[r];
    }
    if t0_isk(r) {
        return r;
    }
    return 0;
}

// Facts: kind, terms, value.
var f0_k: [u64; T0_FACTS];
var f0_x: [u64; T0_FACTS];
var f0_y: [u64; T0_FACTS];
var f0_v: [u64; T0_FACTS];
@capacity(T0_FACTS, drop) var t0_nf: u64;

fn t0_fact(k: u64, x: u64, y: u64, v: u64) -> u64 {
    let n = t0_nf;
    if n >= T0_FACTS {
        t0_ovf = 1;
        return 0;
    }
    f0_k[n] = k;
    f0_x[n] = x;
    f0_y[n] = y;
    f0_v[n] = v;
    t0_nf = n + 1;
    return 0;
}

// The comparison fact of classes rx, ry: 0 less, 2 greater, 3 not equal,
// 4 none.
fn t0_cmpfact(rx: u64, ry: u64) -> u64 {
    let best = 4;
    let i = 0;
    while i < t0_nf && i < T0_FACTS fuel T0_FACTS {
        if f0_k[i] == T0F_CMP {
            let a = t0_find(f0_x[i]);
            let b = t0_find(f0_y[i]);
            let v = f0_v[i];
            if a == ry && b == rx && v <= 2 {
                v = 2 - v;
            }
            if (a == rx && b == ry) || (a == ry && b == rx) {
                if v != 3 || best == 4 {
                    best = v;
                }
            }
        }
        i = i + 1;
    }
    return best;
}

// Alias forks: a hash of their outcomes on this path.
var t0_ah: u64;
// The path's forks, for the report of a failure: fact kind (T0F_*),
// terms and the outcome chosen.
var lg_k: [u64; T0_DV];
var lg_x: [u64; T0_DV];
var lg_y: [u64; T0_DV];
var lg_v: [u64; T0_DV];
@capacity(T0_DV, drop) var t0_nlg: u64;

fn t0_log(k: u64, x: u64, y: u64, v: u64) -> u64 {
    let n = t0_nlg;
    if n >= T0_DV {
        return 0;
    }
    lg_k[n] = k;
    lg_x[n] = x;
    lg_y[n] = y;
    lg_v[n] = v;
    t0_nlg = n + 1;
    return 0;
}

// x == y: 1 or 0 (alias: the decision is about cell keys).
// The constant bounds of class r from its facts against constants: t0_lo
// and t0_hi (r < k gives r <= k - 1, r > k gives r >= k + 1).
var t0_lo: u64;
var t0_hi: u64;
fn t0_bounds(r: u64) -> u64 {
    t0_lo = t0_kz();
    t0_hi = t0_k(T0_ALL, T0_ALL, T0_ALL, T0_ALL);
    let i = 0;
    while i < t0_nf && i < T0_FACTS fuel T0_FACTS {
        if f0_k[i] == T0F_CMP && f0_v[i] != 3 {
            let a = t0_find(f0_x[i]);
            let b = t0_find(f0_y[i]);
            let v = f0_v[i];
            let o = 0;
            if a == r {
                o = b;
            } else if b == r && v <= 2 {
                o = a;
                v = 2 - v;
            }
            let kc = 0;
            if o != 0 {
                kc = t0_kof(o);
            }
            if kc != 0 && v == 0 && !t0_iszk(kc) {
                let c = t0_sub(kc, t0_k(1, 0, 0, 0));
                if t0_kcmp(c, t0_hi) == 0 {
                    t0_hi = c;
                }
            }
            if kc != 0 && v == 2 && !t0_ismax(kc) {
                let c = t0_add(kc, t0_k(1, 0, 0, 0));
                if t0_kcmp(c, t0_lo) == 2 {
                    t0_lo = c;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// The outcomes of class rx against class ry (constants kx, ky, 0 when
// none; fact f as t0_cmpfact's) that can hold on this path: t0_alt,
// t0_aeq, t0_agt.
var t0_alt: u64;
var t0_aeq: u64;
var t0_agt: u64;
fn t0_allow(rx: u64, ry: u64, kx: u64, ky: u64, f: u64) -> u64 {
    t0_alt = f == 4 || f == 3 || f == 0;
    t0_aeq = f == 4;
    t0_agt = f == 4 || f == 3 || f == 2;
    if kx == 0 && ky == 0 {
        return 0;
    }
    let r = rx;
    let k = ky;
    if kx != 0 {
        r = ry;
        k = kx;
    }
    t0_bounds(r);
    let lt = t0_kcmp(t0_lo, k) == 0;
    let eq = t0_kcmp(t0_lo, k) != 2 && t0_kcmp(t0_hi, k) != 0;
    let gt = t0_kcmp(t0_hi, k) == 2;
    if kx != 0 {
        let x = lt;
        lt = gt;
        gt = x;
    }
    t0_alt = t0_alt && lt;
    t0_aeq = t0_aeq && eq;
    t0_agt = t0_agt && gt;
    return 0;
}

fn t0_eq(x: u64, y: u64, alias: u64) -> u64 {
    if x == y {
        return 1;
    }
    let rx = t0_find(x);
    let ry = t0_find(y);
    if rx == ry {
        return 1;
    }
    let kx = t0_kof(rx);
    let ky = t0_kof(ry);
    if kx != 0 && ky != 0 {
        return t0_kcmp(kx, ky) == 1;
    }
    let f = t0_cmpfact(rx, ry);
    if f != 4 {
        return 0;
    }
    t0_allow(rx, ry, kx, ky, f);
    if !t0_aeq {
        t0_fact(T0F_CMP, rx, ry, 3);
        return 0;
    }
    if !t0_alt && !t0_agt {
        t0_union(rx, ry);
        return 1;
    }
    let d = t0_decide(2);
    if alias {
        t0_ah = wmul(wadd(wadd(t0_ah, d), 1), 0x9e3779b97f4a7c15);
    }
    if d == 1 {
        t0_log(T0F_CMP, x, y, 1);
        t0_union(rx, ry);
        return 1;
    }
    t0_log(T0F_CMP, x, y, 3);
    t0_fact(T0F_CMP, rx, ry, 3);
    return 0;
}

// x against y: 0 less, 1 equal, 2 greater.
fn t0_cmp(x: u64, y: u64) -> u64 {
    if x == y {
        return 1;
    }
    let rx = t0_find(x);
    let ry = t0_find(y);
    if rx == ry {
        return 1;
    }
    let kx = t0_kof(rx);
    let ky = t0_kof(ry);
    if kx != 0 && ky != 0 {
        return t0_kcmp(kx, ky);
    }
    let f = t0_cmpfact(rx, ry);
    if f == 0 || f == 2 {
        return f;
    }
    t0_allow(rx, ry, kx, ky, f);
    let lt = t0_alt;
    let eq = t0_aeq;
    let gt = t0_agt;
    let n = lt + eq + gt;
    let v = 0;
    if n == 0 {
        // no outcome: an infeasible path, which both sides then share
        return 1;
    }
    let forked = n > 1;
    if n == 1 {
        v = 0;
    } else {
        v = t0_decide(n);
    }
    // the v-th allowed outcome, in the order less, equal, greater
    let r = 0;
    if lt {
        if v == 0 {
            r = 0;
        } else if eq {
            if v == 1 {
                r = 1;
            } else {
                r = 2;
            }
        } else {
            r = 2;
        }
    } else if eq {
        if v == 0 {
            r = 1;
        } else {
            r = 2;
        }
    } else {
        r = 2;
    }
    if forked {
        t0_log(T0F_CMP, x, y, r);
    }
    if r == 1 {
        t0_union(rx, ry);
    } else {
        t0_fact(T0F_CMP, rx, ry, r);
    }
    return r;
}

// The overflow (1) of a + b (k T0F_ADD) or a * b (T0F_MUL).
fn t0_ovfl(k: u64, a: u64, b: u64) -> u64 {
    let ra = t0_find(a);
    let rb = t0_find(b);
    let ka = t0_kof(ra);
    let kb = t0_kof(rb);
    if k == T0F_ADD && ka != 0 && kb != 0 {
        t0_add(ka, kb);
        return t0_carry;
    }
    if (ka != 0 && t0_iszk(ka)) || (kb != 0 && t0_iszk(kb)) {
        return 0;
    }
    if k == T0F_MUL && ((ka != 0 && t0_kcmp(ka, t0_k(1, 0, 0, 0)) == 1) || (kb != 0 && t0_kcmp(kb, t0_k(1, 0, 0, 0)) == 1)) {
        return 0;
    }
    let i = 0;
    while i < t0_nf && i < T0_FACTS fuel T0_FACTS {
        if f0_k[i] == k {
            let x = t0_find(f0_x[i]);
            let y = t0_find(f0_y[i]);
            if (x == ra && y == rb) || (x == rb && y == ra) {
                return f0_v[i];
            }
        }
        i = i + 1;
    }
    let v = t0_decide(2);
    t0_log(k, a, b, v);
    t0_fact(k, ra, rb, v);
    return v;
}

// Whether terms x and y are equal on this path: one class, or the same
// operation on equal operands (an add or a product in either order).
fn t0_teq(x: u64, y: u64) -> u64 {
    return t0_teq_d(16, x, y);
}

@rec(16) fn t0_teq_d(dep: u64, x: u64, y: u64) -> u64 {
    if x == y || t0_find(x) == t0_find(y) {
        return 1;
    }
    if dep == 0 {
        return 0;
    }
    let k = t0_nk(x);
    if k != t0_nk(y) {
        return 0;
    }
    if k == T0N_ADD || k == T0N_MUL || k == T0N_SUB || k == T0N_DIV {
        if t0_teq_d(dep - 1, t0_na(x), t0_na(y)) && t0_teq_d(dep - 1, t0_nb(x), t0_nb(y)) {
            return 1;
        }
        if (k == T0N_ADD || k == T0N_MUL) && t0_teq_d(dep - 1, t0_na(x), t0_nb(y)) && t0_teq_d(dep - 1, t0_nb(x), t0_na(y)) {
            return 1;
        }
        return 0;
    }
    if k == T0N_BOOL {
        return t0_teq_d(dep - 1, t0_na(x), t0_na(y));
    }
    if k == T0N_INIT {
        return t0_na(x) == t0_na(y) && t0_teq_d(dep - 1, t0_nb(x), t0_nb(y)) && t0_teq_d(dep - 1, t0_nc(x), t0_nc(y));
    }
    return 0;
}

// ---- cells: a write log per side (0 module, 1 source) and the initial
// reads both share ----

var wl_s: [u64; T0_WL * 2];
var wl_0: [u64; T0_WL * 2];
var wl_1: [u64; T0_WL * 2];
var wl_v: [u64; T0_WL * 2];
var t0_nwl: [u64; 2];
var ir_s: [u64; T0_IR];
var ir_0: [u64; T0_IR];
var ir_1: [u64; T0_IR];
var ir_v: [u64; T0_IR];
@capacity(T0_IR, drop) var t0_nir: u64;

// Cell (s, k0, k1) on side sd: the latest write's value, else its initial
// value (one term per alias class of keys).
fn t0_read(sd: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if sd > 1 {
        fail(K_LIMIT, 0);
    }
    let n = t0_nwl[sd];
    if n > T0_WL {
        fail(K_LIMIT, 0);
    }
    let i = n;
    while i > 0 fuel T0_WL {
        i = i - 1;
        let j = sd * T0_WL + i;
        if wl_s[j] == s && t0_eq(k0, wl_0[j], 1) && t0_eq(k1, wl_1[j], 1) {
            return wl_v[j];
        }
    }
    i = 0;
    while i < t0_nir && i < T0_IR fuel T0_IR {
        if ir_s[i] == s && t0_eq(k0, ir_0[i], 1) && t0_eq(k1, ir_1[i], 1) {
            return ir_v[i];
        }
        i = i + 1;
    }
    let t = t0_node(T0N_INIT, s, k0, k1, 0);
    let m = t0_nir;
    if m >= T0_IR {
        t0_ovf = 1;
        return t;
    }
    ir_s[m] = s;
    ir_0[m] = k0;
    ir_1[m] = k1;
    ir_v[m] = t;
    t0_nir = m + 1;
    return t;
}

fn t0_write(sd: u64, s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if sd > 1 {
        fail(K_LIMIT, 0);
    }
    let n = t0_nwl[sd];
    if n >= T0_WL {
        t0_ovf = 1;
        return 0;
    }
    let j = sd * T0_WL + n;
    wl_s[j] = s;
    wl_0[j] = k0;
    wl_1[j] = k1;
    wl_v[j] = v;
    t0_nwl[sd] = n + 1;
    return 0;
}


// ---- the module side ----

// Workspace and argument words on this path: a term per slot.
var mw_t: [u64; T0_SL];
var mw_g: [u64; T0_SL];
var t0_mc: u64;
var t0_mout: u64;
var t0_mdone: u64;
var t0_mfail: u64;

// Slot sl's term: written on this path, else its value on entry: a word
// P_ws set (a constant), an argument, or unknown (a word an earlier call
// left there).
fn t0_wget(sl: u64) -> u64 {
    if sl >= T0_SL {
        fail(K_LIMIT, 0);
    }
    if mw_g[sl] == t0_gen {
        return mw_t[sl];
    }
    if sl < T0_NW {
        let c = t0_wsc[sl];
        if c != 0 && c < T0_KS / 4 {
            let o = (c - 1) * 4;
            return t0_k(t0_kl[o], t0_kl[o + 1], t0_kl[o + 2], t0_kl[o + 3]);
        }
        return t0_node(T0N_UNDEF, sl, 0, 0, 0);
    }
    if sl >= T0_AS && sl < T0_AS + MAX_PARAMS {
        return t0_node(T0N_ARG, sl - T0_AS, 0, 0, 0);
    }
    return t0_node(T0N_UNDEF, sl, 0, 0, 0);
}

fn t0_wset(sl: u64, t: u64) -> u64 {
    if sl >= T0_SL {
        fail(K_LIMIT, 0);
    }
    if sl < T0_NW && t0_wsc[sl] != 0 {
        t0_mfail = W0_WSWRITE;
        return 0;
    }
    mw_t[sl] = t;
    mw_g[sl] = t0_gen;
    return 0;
}

// lr_bool: a constant's 0 or 1; a bool cell's initial value as it is (it
// holds 0 or 1); otherwise the term "t != 0".
fn t0_bool(t: u64) -> u64 {
    let kc = t0_kof(t0_find(t));
    if kc != 0 {
        if t0_iszk(kc) {
            return t0_kz();
        }
        return t0_k(1, 0, 0, 0);
    }
    if t0_nk(t) == T0N_INIT {
        let s = t0_na(t);
        if s < MAX_STATES && st_bool[s] != 0 && st_ext[s] == 0 {
            return t;
        }
    }
    return t0_node(T0N_BOOL, t, 0, 0, 0);
}

@total fn t0_okstate(s: u64) -> u64 {
    return s < n_states && s < MAX_STATES;
}

// Statement s's condition on this path (an if): 1 when it holds.
fn t0_mcond(s: u64) -> u64 {
    if s >= T0_ST {
        fail(K_LIMIT, 0);
    }
    let ck = ms_a[s];
    let n = ms_f[s];
    let v = 0;
    if ck == MC_C {
        v = t0_mc;
    } else if ck == MC_CMP {
        let x = t0_wget(ms_b[s]);
        let y = t0_wget(ms_c[s]);
        if n == 1 {
            if t0_eq(x, y, 0) {
                v = 1;
            } else {
                v = 3;
            }
        } else {
            v = t0_cmp(x, y);
        }
    } else if ck == MC_ADD || ck == MC_SUB || ck == MC_MUL || ck == MC_MULC {
        let x = t0_wget(ms_c[s]);
        let y = 0;
        if ck == MC_MULC {
            y = t0_k(ms_d[s], 0, 0, 0);
        } else {
            y = t0_wget(ms_d[s]);
        }
        let r = 0;
        if ck == MC_ADD {
            v = t0_ovfl(T0F_ADD, x, y);
            r = t0_add(x, y);
        } else if ck == MC_SUB {
            v = t0_cmp(x, y) == 0;
            r = t0_sub(x, y);
        } else {
            v = t0_ovfl(T0F_MUL, x, y);
            r = t0_cnode(T0N_MUL, x, y);
        }
        t0_wset(ms_b[s], r);
    } else if ck == MC_ISZ {
        v = t0_eq(t0_wget(ms_b[s]), t0_kz(), 0);
    } else {
        v = t0_cmp(t0_wget(ms_b[s]), t0_k(T0_ALL, T0_ALL, 0, 0)) == 2;
    }
    if ms_e[s] == 0 {
        return v == n;
    }
    return v != n;
}

// Run the module's statements from s on this path.
@rec(T0_DEP) fn t0_mrun(dep: u64, s0: u64) -> u64 {
    if dep == 0 {
        t0_mfail = W0_DEEP;
        return 0;
    }
    let s = s0;
    let it = 0;
    while it < T0_ST && s < T0_ST && t0_mdone == 0 && t0_mfail == 0 && t0_ovf == 0 fuel T0_ST {
        let k = ms_k[s];
        if k == M0_SET {
            t0_wset(ms_a[s], t0_k(ms_b[s], ms_c[s], ms_d[s], ms_e[s]));
        } else if k == M0_COPY {
            t0_wset(ms_a[s], t0_wget(ms_b[s]));
        } else if k == M0_RVC {
            t0_wget(ms_b[s]);
        } else if k == M0_BOOL {
            t0_wset(ms_a[s], t0_bool(t0_wget(ms_a[s])));
        } else if k == M0_GET {
            if !t0_okstate(ms_b[s]) {
                t0_mfail = W0_STATE;
                return 0;
            }
            let k0 = t0_wget(ms_c[s]);
            let k1 = t0_wget(ms_d[s]);
            t0_wset(ms_a[s], t0_read(0, ms_b[s], k0, k1));
        } else if k == M0_PUT {
            if !t0_okstate(ms_a[s]) {
                t0_mfail = W0_STATE;
                return 0;
            }
            t0_write(0, ms_a[s], t0_wget(ms_b[s]), t0_wget(ms_c[s]), t0_wget(ms_d[s]));
        } else if k == M0_NOP {
            if ms_b[s] != 0 && !t0_okstate(ms_a[s]) {
                t0_mfail = W0_STATE;
                return 0;
            }
        } else if k == M0_DIV {
            let x = t0_wget(ms_b[s]);
            let y = t0_wget(ms_c[s]);
            t0_wset(ms_a[s], t0_node(T0N_DIV, x, y, 0, 0));
        } else if k == M0_DIVC {
            if ms_c[s] == 0 {
                t0_mfail = W0_DIVC0;
                return 0;
            }
            let x = t0_wget(ms_b[s]);
            t0_wset(ms_a[s], t0_node(T0N_DIV, x, t0_k(ms_c[s], 0, 0, 0), 0, 0));
        } else if k == M0_CSET {
            t0_mc = ms_a[s];
        } else if k == M0_RET {
            t0_mout = ms_a[s];
            t0_mdone = 1;
            return 0;
        } else {
            if t0_mcond(s) {
                t0_mrun(dep - 1, ms_t[s]);
            } else {
                t0_mrun(dep - 1, ms_el[s]);
            }
        }
        s = ms_n[s];
        it = it + 1;
    }
    return 0;
}

// ---- the source side (src-tl/interp.tl's semantics) ----

var s0_arg: [u64; MAX_PARAMS];
var s0_loc: [u64; 16];
// 0 running, 1 revert (error index s0_err), 2 fault, 3 unsupported (s0_why).
var s0_stop: u64;
var s0_err: u64;
var s0_why: u64;

@total fn t0_sfail(w: u64) -> u64 {
    if s0_stop == 0 {
        s0_stop = 3;
        s0_why = w;
    }
    return 0;
}

// The u256 at limb pool slot q.
fn t0_lit(q: u64) -> u64 {
    if q >= PA_UWORDS {
        fail(K_LIMIT, 0);
    }
    return t0_k(limb[q * 4], limb[q * 4 + 1], limb[q * 4 + 2], limb[q * 4 + 3]);
}

// The value of KeyRef k (interp.tl's key_val_at).
@rec(4) fn t0_skey(dep: u64, k: u64) -> u64 {
    if k == NO_KEY {
        return t0_kz();
    }
    if k == KEY_BOUND || k == KEY_BOUND2 || dep == 0 {
        t0_sfail(W0_SKEY);
        return 0;
    }
    if k < KEY_CONST {
        if k >= MAX_PARAMS {
            t0_sfail(W0_SKEY);
            return 0;
        }
        return s0_arg[k];
    }
    if k < KEY_CELL {
        return t0_lit(CN_SLOT + k - KEY_CONST);
    }
    if k < KEY_SCALAR {
        let c = k - KEY_CELL;
        if (c & 7) >= MAX_PARAMS {
            t0_sfail(W0_SKEY);
            return 0;
        }
        return t0_read(1, c >> 3, s0_arg[c & 7], t0_kz());
    }
    if k < KEY_NODE {
        return t0_read(1, k - KEY_SCALAR, t0_kz(), t0_kz());
    }
    let n = k - KEY_NODE;
    if n >= MAX_KNODES {
        t0_sfail(W0_SKEY);
        return 0;
    }
    let a = t0_skey(dep - 1, kn_k0[n]);
    let b = t0_skey(dep - 1, kn_k1[n]);
    if s0_stop != 0 {
        return 0;
    }
    return t0_read(1, kn_st[n], a, b);
}

// The value of expression id, or s0_stop set.
@rec(T0_DEP) fn t0_seval(dep: u64, id: u64) -> u64 {
    if dep == 0 || id >= MAX_EXPRS {
        t0_sfail(W0_SEXPR);
        return 0;
    }
    let k = ek[id];
    if k == 0 {
        return t0_lit(id);
    }
    if k == 1 {
        let pi = e_a[id];
        if pi >= MAX_PARAMS {
            t0_sfail(W0_SEXPR);
            return 0;
        }
        return s0_arg[pi];
    }
    if k == 2 {
        let li = e_a[id];
        if li >= 16 {
            t0_sfail(W0_SEXPR);
            return 0;
        }
        return s0_loc[li];
    }
    if k == 3 {
        return t0_read(1, e_a[id], t0_kz(), t0_kz());
    }
    if k == 4 {
        let k0 = t0_skey(4, e_b[id]);
        let k1 = t0_skey(4, e_c[id]);
        if s0_stop != 0 {
            return 0;
        }
        return t0_read(1, e_a[id], k0, k1);
    }
    if k == 9 || k == 10 {
        let x = t0_seval(dep - 1, e_a[id]);
        if s0_stop != 0 {
            return 0;
        }
        let lb = e_b[id];
        if lb >= PA_UWORDS {
            fail(K_LIMIT, 0);
        }
        let c = t0_k(limb[lb * 4], 0, 0, 0);
        if k == 9 {
            if t0_ovfl(T0F_MUL, x, c) {
                s0_stop = 2;
                return 0;
            }
            return t0_cnode(T0N_MUL, x, c);
        }
        return t0_node(T0N_DIV, x, c, 0, 0);
    }
    if k != 5 && k != 6 && k != 11 && k != 12 {
        t0_sfail(W0_SEXPR);
        return 0;
    }
    let a = t0_seval(dep - 1, e_a[id]);
    if s0_stop != 0 {
        return 0;
    }
    let b = t0_seval(dep - 1, e_b[id]);
    if s0_stop != 0 {
        return 0;
    }
    if k == 5 {
        if t0_ovfl(T0F_ADD, a, b) {
            s0_stop = 2;
            return 0;
        }
        return t0_add(a, b);
    }
    if k == 6 {
        if t0_cmp(a, b) == 0 {
            s0_stop = 2;
            return 0;
        }
        return t0_sub(a, b);
    }
    if k == 11 {
        if t0_ovfl(T0F_MUL, a, b) {
            s0_stop = 2;
            return 0;
        }
        return t0_cnode(T0N_MUL, a, b);
    }
    if t0_eq(b, t0_kz(), 0) {
        s0_stop = 2;
        return 0;
    }
    return t0_node(T0N_DIV, a, b, 0, 0);
}

// The conjunction of atoms a0..a0+n, short-circuiting left to right.
fn t0_scond(a0: u64, n: u64) -> u64 {
    if a0 > MAX_ATOMS || n > MAX_ATOMS {
        fail(K_LIMIT, 0);
    }
    let k = a0;
    while k < a0 + n && k < MAX_ATOMS fuel MAX_ATOMS {
        let h = 0;
        if ak[k] == 1 {
            let ya = a_y[k];
            let za = a_z[k];
            if ya >= MAX_PARAMS || za >= MAX_PARAMS {
                t0_sfail(W0_SEXPR);
                return 0;
            }
            h = t0_eq(s0_arg[ya], s0_arg[za], 0) == a_x[k];
        } else {
            let l = t0_seval(T0_DEP, a_y[k]);
            if s0_stop != 0 {
                return 0;
            }
            let r = t0_seval(T0_DEP, a_z[k]);
            if s0_stop != 0 {
                return 0;
            }
            let op = a_x[k];
            if op == 4 {
                h = t0_eq(l, r, 0);
            } else if op == 5 {
                h = !t0_eq(l, r, 0);
            } else {
                let c = t0_cmp(l, r);
                if op == 0 {
                    h = c != 2;
                } else if op == 1 {
                    h = c == 0;
                } else if op == 2 {
                    h = c != 0;
                } else {
                    h = c == 2;
                }
            }
        }
        if !h {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// The program's errors in order of first appearance (errs.tl's numbering,
// computed here again).
var t0_es: [u64; T0_ERRS];
var t0_ee: [u64; T0_ERRS];
@capacity(T0_ERRS, fatal) var t0_nerr: u64;

fn t0_errk(st: u64) -> u64 {
    if st >= MAX_STMTS {
        fail(K_LIMIT, 0);
    }
    let k = 0;
    while k < t0_nerr && k < T0_ERRS fuel T0_ERRS {
        if src_eq(t0_es[k], t0_ee[k], s_c[st], s_d[st]) {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

@rec(T0_DEP) fn t0_errs(dep: u64, st0: u64) -> u64 {
    if dep == 0 {
        fail(K_LIMIT, 0);
    }
    let st = st0;
    let it = 0;
    while it < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        if sk[st] == 0 {
            if t0_errk(st) == 0 {
                if t0_nerr >= T0_ERRS {
                    fail(K_LIMIT, 0);
                }
                t0_es[t0_nerr] = s_c[st];
                t0_ee[t0_nerr] = s_d[st];
                t0_nerr = t0_nerr + 1;
            }
        } else if sk[st] == 3 {
            t0_errs(dep - 1, s_c[st]);
            t0_errs(dep - 1, s_d[st]);
        } else if sk[st] == 4 {
            t0_errs(dep - 1, s_c[st]);
        }
        st = s_next[st];
        it = it + 1;
    }
    return 0;
}

// Run the source statements from st on this path.
@rec(T0_DEP) fn t0_sblock(dep: u64, st0: u64) -> u64 {
    if dep == 0 {
        t0_sfail(W0_SSTMT);
        return 0;
    }
    let st = st0;
    let it = 0;
    while it < MAX_STMTS && st < MAX_STMTS && s0_stop == 0 && t0_ovf == 0 fuel MAX_STMTS {
        let k = sk[st];
        if k == 0 {
            let c = t0_scond(s_a[st], s_b[st]);
            if s0_stop != 0 {
                return 0;
            }
            if !c {
                s0_stop = 1;
                s0_err = t0_errk(st);
                return 0;
            }
        } else if k == 1 {
            let v = t0_seval(T0_DEP, s_b[st]);
            if s0_stop != 0 {
                return 0;
            }
            let li = s_a[st];
            if li >= 16 {
                t0_sfail(W0_SSTMT);
                return 0;
            }
            s0_loc[li] = v;
        } else if k == 2 {
            let v = t0_seval(T0_DEP, s_f[st]);
            if s0_stop != 0 {
                return 0;
            }
            let k0 = t0_kz();
            let k1 = t0_kz();
            if s_a[st] != 0 {
                k0 = t0_skey(4, s_c[st]);
                k1 = t0_skey(4, s_d[st]);
                if s0_stop != 0 {
                    return 0;
                }
            }
            let sb = s_b[st];
            if sb >= n_states || sb >= MAX_STATES {
                t0_sfail(W0_SSTMT);
                return 0;
            }
            let nv = v;
            let aop = s_e[st];
            if aop != 0 {
                let cur = t0_read(1, sb, k0, k1);
                if aop == 1 {
                    if t0_ovfl(T0F_ADD, cur, v) {
                        s0_stop = 2;
                        return 0;
                    }
                    nv = t0_add(cur, v);
                } else {
                    if t0_cmp(cur, v) == 0 {
                        s0_stop = 2;
                        return 0;
                    }
                    nv = t0_sub(cur, v);
                }
            }
            if st_u128[sb] && t0_cmp(nv, t0_k(T0_ALL, T0_ALL, 0, 0)) == 2 {
                s0_stop = 2;
                return 0;
            }
            t0_write(1, sb, k0, k1, nv);
        } else if k == 3 {
            let c = t0_scond(s_a[st], s_b[st]);
            if s0_stop != 0 {
                return 0;
            }
            if c {
                t0_sblock(dep - 1, s_c[st]);
            } else {
                t0_sblock(dep - 1, s_d[st]);
            }
            if s0_stop != 0 {
                return 0;
            }
        } else if k == 4 {
            t0_sfail(W0_SLOOP);
            return 0;
        } else {
            t0_sfail(W0_SSTMT);
            return 0;
        }
        st = s_next[st];
        it = it + 1;
    }
    return 0;
}

// ---- one op: every path ----

var t0_paths: u64;
@capacity(T0_BIG, drop) var t0_cases: u64;
// The failure's details: path, module and source outcomes, state.
var t0_dpath: u64;
var t0_dm: u64;
var t0_ds: u64;
var t0_dst: u64;
// Distinct alias outcomes (t0_ah) of the op's paths.
var t0_ahv: [u64; T0_AH];
var t0_ahg: [u64; T0_AH];
@capacity(T0_BIG, fatal) var t0_opg: u64;

fn t0_ahadd(h: u64) -> u64 {
    let i = (h >> 32) & T0_AHM;
    let q = 0;
    while q < T0_AH fuel T0_AH {
        if t0_ahg[i] != t0_opg {
            t0_ahg[i] = t0_opg;
            t0_ahv[i] = h;
            if t0_cases < T0_BIG {
                t0_cases = t0_cases + 1;
            }
            return 0;
        }
        if t0_ahv[i] == h {
            return 0;
        }
        i = (i + 1) & T0_AHM;
        q = q + 1;
    }
    return 0;
}

fn t0_newpath() -> u64 {
    if t0_gen >= T0_BIG {
        fail(K_LIMIT, 0);
    }
    t0_gen = t0_gen + 1;
    t0_nn = 1;
    nk0[0] = 0;
    t0_nf = 0;
    t0_nwl[0] = 0;
    t0_nwl[1] = 0;
    t0_nir = 0;
    t0_fi = 0;
    t0_ah = 0x2545f4914f6cdd1d;
    t0_nlg = 0;
    t0_mc = 0;
    t0_mout = 0;
    t0_mdone = 0;
    t0_mfail = 0;
    t0_ovf = 0;
    t0_nondet = 0;
    s0_stop = 0;
    s0_err = 0;
    s0_why = 0;
    return 0;
}

// Compare the final cells of both sides: 0 when equal.
fn t0_cells() -> u64 {
    let sd = 0;
    while sd < 2 fuel 2 {
        let n = t0_nwl[sd];
        if n > T0_WL {
            fail(K_LIMIT, 0);
        }
        let i = 0;
        while i < n fuel T0_WL {
            let j = sd * T0_WL + i;
            let s = wl_s[j];
            let a = wl_0[j];
            let b = wl_1[j];
            let vm = t0_read(0, s, a, b);
            let vs = t0_read(1, s, a, b);
            if !t0_teq(vm, vs) {
                t0_dst = s;
                return 1;
            }
            i = i + 1;
        }
        sd = sd + 1;
    }
    return 0;
}

// Validate op o: 0, or why it failed (W0_*; t0_pline for the module's).
@range(MAX_OPS) var t0_cop: u64;
fn t0_op(o: u64) -> u64 {
    if o >= MAX_OPS {
        fail(K_LIMIT, 0);
    }
    t0_cop = o;
    t0_paths = 0;
    t0_cases = 0;
    if t0_opg >= T0_BIG {
        fail(K_LIMIT, 0);
    }
    t0_opg = t0_opg + 1;
    t0_pline = 0;
    let t = t0_findfn(0, op_s[o], op_e[o]);
    if t == T0_ALL {
        return W0_NOFN;
    }
    t0_np = op_np[o];
    let first = t0_pfn(t);
    if t0_perr != 0 {
        return t0_perr;
    }
    t0_ndv = 0;
    let np = 0;
    while np < T0_MAXP fuel T0_MAXP {
        t0_newpath();
        t0_dpath = np;
        t0_mrun(T0_DEP, first);
        if t0_mfail != 0 {
            return t0_mfail;
        }
        if t0_ovf != 0 {
            return W0_BUDGET;
        }
        if t0_mdone == 0 {
            return W0_NORET;
        }
        let i = 0;
        while i < MAX_PARAMS fuel MAX_PARAMS {
            s0_arg[i] = t0_node(T0N_ARG, i, 0, 0, 0);
            i = i + 1;
        }
        i = 0;
        while i < 16 fuel 16 {
            s0_loc[i] = t0_kz();
            i = i + 1;
        }
        t0_sblock(T0_DEP, op_body[o]);
        if s0_stop == 3 {
            return s0_why;
        }
        if t0_ovf != 0 {
            return W0_BUDGET;
        }
        let want = 0;
        if s0_stop == 1 {
            want = s0_err;
        } else if s0_stop == 2 {
            want = T0_FAULT;
        }
        if t0_mout != want {
            t0_dm = t0_mout;
            t0_ds = want;
            return W0_OUTCOME;
        }
        if want == 0 && t0_cells() != 0 {
            return W0_CELL;
        }
        if t0_ovf != 0 {
            return W0_BUDGET;
        }
        if t0_nondet != 0 {
            return W0_NONDET;
        }
        t0_paths = np + 1;
        t0_ahadd(t0_ah);
        // the next path: the last fork not at its last value, advanced
        let q = 0;
        while q < T0_DV && t0_ndv > 0 fuel T0_DV {
            let j = t0_ndv - 1;
            let v = dv_v[j];
            if v < T0_BIG && v + 1 < dv_a[j] {
                break;
            }
            t0_ndv = j;
            q = q + 1;
        }
        if t0_ndv == 0 {
            return 0;
        }
        let j = t0_ndv - 1;
        let v = dv_v[j];
        if v >= T0_BIG {
            fail(K_LIMIT, 0);
        }
        dv_v[j] = v + 1;
        np = np + 1;
    }
    return W0_PATHS;
}


// ---- the module's tables ----

// Each "const P_E_<name> = v;", "P_S_<name>" and "P_O_<name>" must name
// error v (1-based), state v and op v, each exactly once, and P_call must
// dispatch op N to P_<op N> (else LR_FAULT): 0 when they do, else 1 (the
// errors), 2 (the states), 3 (the ops) or 4 (P_call).
fn t0_tables() -> u64 {
    let ne = 0;
    let ns = 0;
    let no = 0;
    let t = 0;
    let n = t0_tn;
    while t < n && t < T0_TOK8 fuel T0_TOK {
        if t0_is(t, KW_CONST) && t0_tk(t + 1) == MK_ID && t0_pu(t + 2, '=') && t0_tk(t + 3) == MK_NUM && t0_pu(t + 4, ';') {
            let p = t0_after(t + 1);
            let e = tk0_e[t + 1];
            let v = t0_tv(t + 3);
            if p != T0_ALL && p <= T0_MB - 3 {
                if t0_mkw(p, KWP_E_) != 0 {
                    if v == 0 || v > t0_nerr || v > T0_ERRS || !t0_meqsrc(p + 3, e, t0_es[v - 1], t0_ee[v - 1]) {
                        return 1;
                    }
                    if ne < T0_TOK {
                        ne = ne + 1;
                    }
                } else if t0_mkw(p, KWP_S_) != 0 {
                    if v >= n_states || v >= MAX_STATES || !t0_meqsrc(p + 3, e, st_s[v], st_e[v]) {
                        return 2;
                    }
                    if ns < T0_TOK {
                        ns = ns + 1;
                    }
                } else if t0_mkw(p, KWP_O_) != 0 {
                    if v >= n_ops || v >= MAX_OPS || !t0_meqsrc(p + 3, e, op_s[v], op_e[v]) {
                        return 3;
                    }
                    if no < T0_TOK {
                        no = no + 1;
                    }
                }
            }
        }
        t = t + 1;
    }
    if ne != t0_nerr {
        return 1;
    }
    if ns != n_states {
        return 2;
    }
    if no != n_ops {
        return 3;
    }
    let c = t0_findfn(KWP_CALL, 0, 0);
    if c == T0_ALL {
        return 4;
    }
    t0_perr = 0;
    if c > T0_TOK8 {
        return 4;
    }
    t0_p = c;
    t0_adv();
    t0_eat('(');
    t0_eatw(KW_OP);
    t0_eat(':');
    t0_eatw(KW_U64);
    t0_eat(',');
    t0_eatw(KW_A);
    t0_eat(':');
    t0_eatw(KW_U64);
    t0_eat(')');
    t0_eat(MP_ARROW);
    t0_eatw(KW_U64);
    t0_eat('{');
    let o = 0;
    while o < n_ops && o < MAX_OPS && t0_perr == 0 fuel MAX_OPS {
        t0_eatw(KW_IF);
        t0_eatw(KW_OP);
        t0_eat(MP_EQ);
        if t0_num() != o {
            return 4;
        }
        t0_eat('{');
        t0_eatw(KW_RETURN);
        if t0_perr != 0 || !t0_isop(t0_p, op_s[o], op_e[o]) {
            return 4;
        }
        t0_adv();
        t0_eat('(');
        t0_eatw(KW_A);
        t0_eat(')');
        t0_eat(';');
        t0_eat('}');
        o = o + 1;
    }
    t0_eatw(KW_RETURN);
    t0_eatw(KW_LR_FAULT);
    t0_eat(';');
    t0_eat('}');
    if t0_perr != 0 {
        return 4;
    }
    return 0;
}

// The program's errors in order of first appearance.
fn t0_errors() -> u64 {
    t0_nerr = 0;
    let o = 0;
    while o < n_ops && o < MAX_OPS fuel MAX_OPS {
        t0_errs(T0_DEP, op_body[o]);
        o = o + 1;
    }
    return 0;
}

// ---- reports ----

// Term t, readably: a number, a parameter's name, state[key][key], (a + b).
fn t0_pterm(t: u64) -> u64 {
    return t0_pterm_d(8, t);
}

fn t0_phex(v: u64) -> u64 {
    let k = 16;
    while k > 0 fuel 16 {
        k = k - 1;
        let d = (v >> (4 * k)) & 15;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
    }
    return 0;
}

@rec(8) fn t0_pterm_d(dep: u64, t: u64) -> u64 {
    let k = t0_nk(t);
    if dep == 0 {
        put('.');
        put('.');
        return 0;
    }
    if k == T0N_K {
        if (t0_nb(t) | t0_nc(t) | t0_nd(t)) == 0 {
            return put_num(t0_na(t));
        }
        put('0');
        put('x');
        t0_phex(t0_nd(t));
        t0_phex(t0_nc(t));
        t0_phex(t0_nb(t));
        return t0_phex(t0_na(t));
    }
    if k == T0N_ARG {
        let p0 = op_p0[t0_cop];
        let ai = t0_na(t);
        if p0 < MAX_ALL_PARAMS && ai < op_np[t0_cop] && ai < MAX_PARAMS {
            let p = p0 + ai;
            if p < MAX_ALL_PARAMS {
                return put_src(pa_s[p], pa_e[p]);
            }
        }
        put('a');
        return put_num(t0_na(t));
    }
    if k == T0N_UNDEF {
        put('w');
        put('[');
        put_num(t0_na(t));
        return put(']');
    }
    if k == T0N_INIT {
        let s = t0_na(t);
        if s < MAX_STATES {
            put_src(st_s[s], st_e[s]);
        }
        if !t0_iszk(t0_nb(t)) || !t0_iszk(t0_nc(t)) {
            put('[');
            t0_pterm_d(dep - 1, t0_nb(t));
            put(']');
        }
        if !t0_iszk(t0_nc(t)) {
            put('[');
            t0_pterm_d(dep - 1, t0_nc(t));
            put(']');
        }
        return 0;
    }
    if k == T0N_BOOL {
        put('b');
        put('(');
        t0_pterm_d(dep - 1, t0_na(t));
        return put(')');
    }
    put('(');
    t0_pterm_d(dep - 1, t0_na(t));
    put(' ');
    if k == T0N_ADD {
        put('+');
    } else if k == T0N_SUB {
        put('-');
    } else if k == T0N_MUL {
        put('*');
    } else {
        put('/');
    }
    put(' ');
    t0_pterm_d(dep - 1, t0_nb(t));
    return put(')');
}

// The failing path's forks, one per line: "  x < y", "  x + y overflows".
fn t0_plog() -> u64 {
    let i = 0;
    while i < t0_nlg && i < T0_DV fuel T0_DV {
        put(' ');
        put(' ');
        let k = lg_k[i];
        let v = lg_v[i];
        t0_pterm(lg_x[i]);
        if k == T0F_CMP {
            if v == 0 {
                put(' ');
                put('<');
            } else if v == 1 {
                put(' ');
                put('=');
                put('=');
            } else if v == 2 {
                put(' ');
                put('>');
            } else {
                put(' ');
                put('!');
                put('=');
            }
            put(' ');
            t0_pterm(lg_y[i]);
        } else {
            if k == T0F_ADD {
                put(' ');
                put('+');
            } else {
                put(' ');
                put('*');
            }
            put(' ');
            t0_pterm(lg_y[i]);
            if v == 0 {
                put(' ');
                put('f');
                put('i');
                put('t');
                put('s');
            } else {
                put(' ');
                put('o');
                put('v');
                put('e');
                put('r');
                put('f');
                put('l');
                put('o');
                put('w');
                put('s');
            }
        }
        put('\n');
        i = i + 1;
    }
    return 0;
}

// Print message k of t0_msgs ('|'-separated).
fn t0_msg(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 1024 && n < k fuel 1024 {
        if t0_msgs[i] == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 1024 && t0_msgs[i] != '|' && t0_msgs[i] != 0 fuel 1024 {
        put(t0_msgs[i]);
        i = i + 1;
    }
    return 0;
}


