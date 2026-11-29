// wb grammar tables: the reader of a .syn syntax definition
// (docs/WORKBENCH.md). Built after rt.tl and sys.tl; wb/lexer.tl,
// wb/parse.tl, wb/print.tl and wb/bind.tl run on what it builds.
//
// A .syn file, one declaration per line ("//" comments):
//
//     language tl0
//     start Program
//     lexical ID = [A-Za-z_] [A-Za-z0-9_]*      a token sort (a pattern)
//     layout = [ \t\r\n]+                         skipped between tokens
//     reserved fn let if                          words an ID never is
//     Item.Const = "const" ID "=" Exp ";"         a production: a constructor
//     Exp = Atom                                  an injection (no constructor)
//     Exp.Paren = "(" Exp ")" {bracket}
//     Exp.Add = Exp "+" Exp {left}
//     priority Exp.Mul Exp.Div > Exp.Add Exp.Sub  levels, tightest first
//
// Symbols: "lit", a sort, a token sort, X* X+ X?, {X "sep"}* {X "sep"}+.
// Patterns: [class] (escapes \n \t \r \\ \] \xHH, ^ negates, a-z ranges),
// "text", ( alt | alt ), postfix * + ?, matched greedily and possessively.
//
// Every table is a fixed array; the reader stops with an error line
// ("wb: syn error N line L") on anything it does not know.

const WG_TXT = 1048576;
const WG_POOL = 1048576;
const WG_MT = 262144;
const WG_NAMES = 4096;
const WG_PRODS = 4096;
const WG_SYMS = 32768;
const WG_LITS = 1024;
const WG_RE = 16384;
const WG_CLS = 4096;
const WG_LAYOUT = 16;
const WG_NONE = 18446744073709551615;

// Symbol kinds.
const GY_LIT = 1;
const GY_NAME = 2;
const GY_STAR = 3;
const GY_PLUS = 4;
const GY_OPT = 5;
const GY_SSTAR = 6;
const GY_SPLUS = 7;

// Name kinds.
const GS_SORT = 1;
const GS_LEX = 2;

// Production operator shapes (gp_op): an ordinary production, a left
// recursive one (Exp "op" Exp, Exp "[" Exp "]") and a prefix operator
// ("-" Exp).
const GP_PLAIN = 0;
const GP_LEFT = 1;
const GP_PREFIX = 2;

// Associativity.
const GA_NONE = 0;
const GA_LEFT = 1;
const GA_RIGHT = 2;

// Pattern node kinds: a class, a literal (pool text), a sequence and an
// alternation (children from gr_a through gr_next), and the repetitions.
const GR_CLASS = 1;
const GR_LIT = 2;
const GR_SEQ = 3;
const GR_ALT = 4;
const GR_STAR = 5;
const GR_PLUS = 6;
const GR_OPT = 7;

// Meta tokens.
const MT_WORD = 1;
const MT_STR = 2;
const MT_CLASS = 3;
const MT_P = 4;
const MT_NL = 5;
const MT_EOF = 6;

var wg_txt: [u8; WG_TXT];
@range(WG_TXT) var wg_len: u64;
var wg_pool: [u8; WG_POOL];
@capacity(WG_POOL, fatal) var wg_npool: u64;

var mt_k: [u8; WG_MT];
var mt_s: [u64; WG_MT];
var mt_e: [u64; WG_MT];
var mt_line: [u64; WG_MT];
@capacity(WG_MT, fatal) var n_mt: u64;
@range(WG_MT) var mp: u64;

// Names (sorts and token sorts): text in the pool, kind, first and last
// production, pattern root.
var gs_s: [u64; WG_NAMES];
var gs_l: [u64; WG_NAMES];
var gs_kind: [u8; WG_NAMES];
var gs_p0: [u64; WG_NAMES];
var gs_pl: [u64; WG_NAMES];
var gs_re: [u64; WG_NAMES];
var gs_used: [u8; WG_NAMES];
@capacity(WG_NAMES, fatal) var n_gs: u64;

// Productions: sort, constructor (pool text, length 0 for an injection),
// first symbol and count, shape, level (0: none), associativity, the next
// production of the sort, the .syn line, bracket flag.
var gp_sort: [u64; WG_PRODS];
var gp_cs: [u64; WG_PRODS];
var gp_cl: [u64; WG_PRODS];
var gp_y0: [u64; WG_PRODS];
var gp_ny: [u64; WG_PRODS];
var gp_op: [u8; WG_PRODS];
var gp_lv: [u64; WG_PRODS];
var gp_as: [u8; WG_PRODS];
var gp_next: [u64; WG_PRODS];
var gp_line: [u64; WG_PRODS];
var gp_br: [u8; WG_PRODS];
@capacity(WG_PRODS, fatal) var n_gp: u64;

// Symbols: kind, the name or literal, whether it is a literal, the
// separator literal.
var gy_k: [u8; WG_SYMS];
var gy_a: [u64; WG_SYMS];
var gy_lit: [u8; WG_SYMS];
var gy_sep: [u64; WG_SYMS];
// Whether the separator is a token sort (a name) rather than a literal.
var gy_sepn: [u8; WG_SYMS];
@capacity(WG_SYMS, fatal) var n_gy: u64;

// Literals: pool text, length, whether word-like, reserved.
var gl_s: [u64; WG_LITS];
var gl_l: [u64; WG_LITS];
var gl_word: [u8; WG_LITS];
var gl_res: [u8; WG_LITS];
@capacity(WG_LITS, fatal) var n_gl: u64;

// Pattern nodes and classes (256 bits each, four words).
var gr_k: [u8; WG_RE];
var gr_a: [u64; WG_RE];
var gr_b: [u64; WG_RE];
var gr_next: [u64; WG_RE];
@capacity(WG_RE, fatal) var n_gr: u64;
var gc_bits: [u64; WG_CLS];
@capacity(WG_CLS, fatal) var n_gc: u64;

var gz_re: [u64; WG_LAYOUT];
@capacity(WG_LAYOUT, fatal) var n_gz: u64;
var g_start: u64;
var g_lang_s: u64;
var g_lang_l: u64;
// The number of groups of the longest priority line.
var g_maxlv: u64;

var wg_msg: [u8; 32] = "wb: syn error ";
var wg_ln: [u8; 8] = " line ";

@total fn wb_isal(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

@total fn wb_isword(c: u64) -> u64 {
    return wb_isal(c) || (c >= '0' && c <= '9');
}

// Stop: "wb: syn error CODE line LINE" on stdout, exit 1.
@total fn wg_fail(code: u64, line: u64) -> u64 {
    flush();
    let i = 0;
    while i < 14 fuel 14 {
        put(wg_msg[i]);
        i = i + 1;
    }
    put_num(code);
    i = 0;
    while i < 6 fuel 6 {
        put(wg_ln[i]);
        i = i + 1;
    }
    put_num(line);
    put('\n');
    flush();
    exit(1);
    return 0;
}

// The current meta token's line (0 past the end).
@total fn wg_line() -> u64 {
    let t = mp;
    if t < n_mt && t < WG_MT {
        return mt_line[t];
    }
    return 0;
}

@total fn wg_err(code: u64) -> u64 {
    wg_fail(code, wg_line());
    return 0;
}

@total fn wg_at(i: u64) -> u64 {
    if i < wg_len && i < WG_TXT {
        return wg_txt[i];
    }
    return 256;
}

@total fn wm_push(k: u64, s: u64, e: u64, line: u64) -> u64 {
    let n = n_mt;
    if n >= WG_MT {
        wg_fail(1, line);
    }
    mt_k[n] = k & 255;
    mt_s[n] = s;
    mt_e[n] = e;
    mt_line[n] = line;
    n_mt = n + 1;
    return 0;
}

// The end of a quoted run starting after its opening byte at i, closed by
// q (a backslash escapes the next byte), or the text's end.
@total fn wm_close(i: u64, q: u64) -> u64 {
    let j = i;
    let it = 0;
    while it < WG_TXT && j < wg_len && j < WG_TXT fuel WG_TXT {
        it = it + 1;
        let c = wg_txt[j];
        if c == q {
            return j;
        }
        if c == '\n' {
            return wg_len;
        }
        if c == '\\' {
            j = j + 1;
        }
        j = j + 1;
    }
    return wg_len;
}

// Meta-lex wg_txt[0..wg_len].
fn wm_lex() -> u64 {
    let i = 0;
    let line = 1;
    let n = wg_len;
    n_mt = 0;
    if n > WG_TXT {
        wg_fail(1, 0);
    }
    let it = 0;
    while it < WG_TXT && i < n fuel WG_TXT {
        it = it + 1;
        if line >= WG_TXT {
            wg_fail(1, 0);
        }
        let c = wg_txt[i];
        if c == '\n' {
            wm_push(MT_NL, i, i + 1, line);
            line = line + 1;
            i = i + 1;
        } else if c == ' ' || c == '\t' || c == '\r' {
            i = i + 1;
        } else if c == '/' && wg_at(i + 1) == '/' {
            while i < n && wg_txt[i] != '\n' fuel WG_TXT {
                i = i + 1;
            }
        } else if wb_isal(c) {
            let s = i;
            while i < n && wb_isword(wg_txt[i]) fuel WG_TXT {
                i = i + 1;
            }
            wm_push(MT_WORD, s, i, line);
        } else if c == '"' || c == '[' {
            let q = '"';
            let k = MT_STR;
            if c == '[' {
                q = ']';
                k = MT_CLASS;
            }
            let e = wm_close(i + 1, q);
            if e >= n {
                wg_fail(2, line);
            }
            wm_push(k, i + 1, e, line);
            i = e + 1;
        } else {
            wm_push(MT_P, i, i + 1, line);
            i = i + 1;
        }
    }
    wm_push(MT_EOF, n, n, line);
    return 0;
}

// Move the meta cursor to t.
@total fn wm_go(t: u64) -> u64 {
    if t > WG_MT {
        wg_fail(1, 0);
    }
    mp = t;
    return 0;
}

@total fn wm_kind(t: u64) -> u64 {
    if t < n_mt && t < WG_MT {
        return mt_k[t];
    }
    return MT_EOF;
}

// Whether meta token t is the punctuation byte c.
@total fn wm_isp(t: u64, c: u64) -> u64 {
    if wm_kind(t) != MT_P || t >= WG_MT {
        return 0;
    }
    return wg_at(mt_s[t]) == c;
}

@total fn wm_eatp(c: u64) -> u64 {
    if wm_isp(mp, c) {
        wm_go(mp + 1);
        return 1;
    }
    return 0;
}

@total fn wm_wantp(c: u64) -> u64 {
    if wm_eatp(c) == 0 {
        wg_err(3);
    }
    return 0;
}

// The meta keywords, space separated (wm_isw t k: the k-th).
var wm_kw: [u8; 256] = "language start lexical layout reserved priority left right bracket namespaces prelude keep let new decl ref scope skip with seq in cur root next ";
var wm_kwo: [u64; 32];
var wm_kwl: [u64; 32];

@total fn wm_kwinit() -> u64 {
    let i = 0;
    let k = 0;
    let s = 0;
    while i < 256 && k < 32 fuel 256 {
        let c = wm_kw[i];
        if c == 0 {
            break;
        }
        if c == ' ' {
            if i < s {
                return 0;
            }
            wm_kwo[k] = s;
            wm_kwl[k] = i - s;
            k = k + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether meta token t is the word wm_kw's k-th.
@total fn wm_isw(t: u64, k: u64) -> u64 {
    if wm_kind(t) != MT_WORD || k >= 32 || t >= WG_MT {
        return 0;
    }
    let s = mt_s[t];
    let e = mt_e[t];
    let o = wm_kwo[k];
    let l = wm_kwl[k];
    if e < s || e - s != l || l > 32 || o > 256 || s > WG_TXT {
        return 0;
    }
    let j = 0;
    while j < l && j < 32 fuel 32 {
        let x = o + j;
        if x >= 256 {
            return 0;
        }
        if wg_at(s + j) != wm_kw[x] {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

const KW_LANGUAGE = 0;
const KW_START = 1;
const KW_LEXICAL = 2;
const KW_LAYOUT = 3;
const KW_RESERVED = 4;
const KW_PRIORITY = 5;
const KW_LEFT = 6;
const KW_RIGHT = 7;
const KW_BRACKET = 8;
const KW_NAMESPACES = 9;
const KW_PRELUDE = 10;
const KW_KEEP = 11;
const KW_LET = 12;
const KW_NEW = 13;
const KW_DECL = 14;
const KW_REF = 15;
const KW_SCOPE = 16;
const KW_SKIP = 17;
const KW_WITH = 18;
const KW_SEQ = 19;
const KW_IN = 20;
const KW_CUR = 21;
const KW_ROOT = 22;
const KW_NEXT = 23;

// Append byte c to the pool.
@total fn wg_put(c: u64) -> u64 {
    let n = wg_npool;
    if n >= WG_POOL {
        wg_fail(4, 0);
    }
    wg_pool[n] = c & 255;
    wg_npool = n + 1;
    return 0;
}

@total fn wg_hex(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 0;
}

// The escaped byte at i (after a backslash): its value; wg_esc_n how many
// bytes it took.
var wg_esc_n: u64;
@total fn wg_esc(i: u64) -> u64 {
    let c = wg_at(i);
    wg_esc_n = 1;
    if c == 'n' {
        return '\n';
    }
    if c == 't' {
        return '\t';
    }
    if c == 'r' {
        return '\r';
    }
    if c == '0' {
        return 0;
    }
    if c == 'x' {
        wg_esc_n = 3;
        return wg_hex(wg_at(i + 1)) * 16 + wg_hex(wg_at(i + 2));
    }
    return c & 255;
}

// Copy wg_txt[s..e] into the pool, escapes decoded: its pool start (the
// length is wg_npool - start).
@total fn wg_intern_text(s: u64, e: u64) -> u64 {
    let p = wg_npool;
    let i = s;
    let it = 0;
    while it < WG_TXT && i < e && i < WG_TXT fuel WG_TXT {
        it = it + 1;
        let c = wg_txt[i];
        if c == '\\' {
            wg_put(wg_esc(i + 1));
            i = i + 1 + wg_esc_n;
        } else {
            wg_put(c);
            i = i + 1;
        }
    }
    return p;
}

// Whether pool[a..a+l] equals txt[s..s+l].
@total fn wg_eq_txt(a: u64, l: u64, s: u64) -> u64 {
    if a > WG_POOL || s > WG_TXT {
        return 0;
    }
    let j = 0;
    while j < l && j < WG_POOL fuel WG_POOL {
        let p = a + j;
        if p >= WG_POOL || wg_pool[p] != wg_at(s + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Whether pool[a..a+l] equals pool[b..b+l].
@total fn wg_eq_pool(a: u64, b: u64, l: u64) -> u64 {
    if a > WG_POOL || b > WG_POOL {
        return 0;
    }
    let j = 0;
    while j < l && j < WG_POOL fuel WG_POOL {
        let p = a + j;
        let q = b + j;
        if p >= WG_POOL || q >= WG_POOL || wg_pool[p] != wg_pool[q] {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// The name spelled by meta word t (created on first use).
@total fn wg_name(t: u64) -> u64 {
    if t >= WG_MT || wm_kind(t) != MT_WORD {
        wg_err(5);
    }
    let s = mt_s[t];
    let e = mt_e[t];
    if e < s {
        wg_err(5);
    }
    let l = e - s;
    let i = 0;
    while i < n_gs && i < WG_NAMES fuel WG_NAMES {
        if gs_l[i] == l && wg_eq_txt(gs_s[i], l, s) {
            return i;
        }
        i = i + 1;
    }
    let n = n_gs;
    if n >= WG_NAMES {
        wg_err(6);
    }
    gs_s[n] = wg_intern_text(s, e);
    gs_l[n] = l;
    gs_kind[n] = 0;
    gs_p0[n] = WG_NONE;
    gs_pl[n] = WG_NONE;
    gs_re[n] = WG_NONE;
    n_gs = n + 1;
    return n;
}

// The literal with pool text p, length l (created on first use; the
// pool text just added is dropped when it already exists).
@total fn wg_lit(p: u64, l: u64) -> u64 {
    if p > WG_POOL || l > WG_POOL {
        wg_err(7);
    }
    let i = 0;
    while i < n_gl && i < WG_LITS fuel WG_LITS {
        if gl_l[i] == l && wg_eq_pool(gl_s[i], p, l) {
            if p + l == wg_npool {
                wg_npool = p;
            }
            return i;
        }
        i = i + 1;
    }
    let n = n_gl;
    if n >= WG_LITS {
        wg_err(7);
    }
    if l == 0 {
        wg_err(8);
    }
    gl_s[n] = p;
    gl_l[n] = l;
    let w = 1;
    let j = 0;
    while j < l && j < WG_POOL fuel WG_POOL {
        let q = p + j;
        if q >= WG_POOL || wb_isword(wg_pool[q]) == 0 {
            w = 0;
        }
        j = j + 1;
    }
    gl_word[n] = w;
    gl_res[n] = 0;
    n_gl = n + 1;
    return n;
}

// The literal of meta string token t.
@total fn wg_lit_tok(t: u64) -> u64 {
    if t >= WG_MT || wm_kind(t) != MT_STR {
        wg_err(9);
    }
    let p = wg_intern_text(mt_s[t], mt_e[t]);
    if wg_npool < p {
        wg_err(9);
    }
    return wg_lit(p, wg_npool - p);
}

// ---- patterns ----

@total fn gr_new(k: u64, a: u64, b: u64) -> u64 {
    let n = n_gr;
    if n >= WG_RE {
        wg_err(10);
    }
    gr_k[n] = k & 255;
    gr_a[n] = a;
    gr_b[n] = b;
    gr_next[n] = WG_NONE;
    n_gr = n + 1;
    return n;
}

@total fn gc_set(c: u64, k: u64) -> u64 {
    if c > 255 || k >= WG_CLS / 4 {
        wg_err(11);
    }
    let w = 4 * k + (c >> 6);
    if w >= WG_CLS {
        wg_err(11);
    }
    gc_bits[w] = gc_bits[w] | (1 << (c & 63));
    return 0;
}

@total fn gc_has(k: u64, c: u64) -> u64 {
    if c > 255 || k >= WG_CLS / 4 {
        return 0;
    }
    let w = 4 * k + (c >> 6);
    if w >= WG_CLS {
        return 0;
    }
    return (gc_bits[w] >> (c & 63)) & 1;
}

// The class of meta class token t: a new class index.
@total fn gc_class(t: u64) -> u64 {
    let k = n_gc;
    if t >= WG_MT || k >= WG_CLS / 4 {
        wg_err(12);
    }
    n_gc = k + 1;
    gc_bits[4 * k] = 0;
    gc_bits[4 * k + 1] = 0;
    gc_bits[4 * k + 2] = 0;
    gc_bits[4 * k + 3] = 0;
    let i = mt_s[t];
    let e = mt_e[t];
    let neg = 0;
    if i < e && wg_at(i) == '^' {
        neg = 1;
        i = i + 1;
    }
    let prev = 256;
    let it = 0;
    while it < WG_TXT && i < e && i < WG_TXT fuel WG_TXT {
        it = it + 1;
        let c = wg_txt[i];
        if c == '\\' {
            c = wg_esc(i + 1);
            i = i + 1 + wg_esc_n;
            gc_set(c, k);
            prev = c;
        } else if c == '-' && prev < 256 && i + 1 < e {
            let d = wg_at(i + 1);
            let dn = 1;
            if d == '\\' {
                d = wg_esc(i + 2);
                dn = 1 + wg_esc_n;
            }
            let x = prev;
            while x <= d && x < 256 fuel 256 {
                gc_set(x, k);
                x = x + 1;
            }
            i = i + 1 + dn;
            prev = 256;
        } else {
            gc_set(c, k);
            prev = c;
            i = i + 1;
        }
    }
    if neg {
        let j = 0;
        while j < 4 fuel 4 {
            let w = 4 * k + j;
            if w >= WG_CLS {
                wg_err(12);
            }
            gc_bits[w] = gc_bits[w] ^ 18446744073709551615;
            j = j + 1;
        }
    }
    return k;
}

// pattern := seq ("|" seq)*; seq := post+; post := atom ("*" | "+" | "?")?
// atom := [class] | "text" | "(" pattern ")". Ends at a newline or ")".
@rec(64) fn gr_alt(dep: u64) -> u64 {
    if dep == 0 {
        wg_err(13);
    }
    let first = gr_seq(dep - 1);
    if wm_isp(mp, '|') == 0 {
        return first;
    }
    let a = gr_new(GR_ALT, first, 0);
    let last = first;
    let it = 0;
    while it < WG_MT && wm_eatp('|') fuel WG_MT {
        it = it + 1;
        let x = gr_seq(dep - 1);
        if last >= WG_RE {
            wg_err(13);
        }
        gr_next[last] = x;
        last = x;
    }
    return a;
}

@rec(64) fn gr_seq(dep: u64) -> u64 {
    if dep == 0 {
        wg_err(13);
    }
    let s = gr_new(GR_SEQ, WG_NONE, 0);
    let last = WG_NONE;
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_NL || k == MT_EOF || wm_isp(mp, '|') || wm_isp(mp, ')') {
            break;
        }
        let x = gr_post(dep - 1);
        if last == WG_NONE {
            if s >= WG_RE {
                wg_err(13);
            }
            gr_a[s] = x;
        } else {
            if last >= WG_RE {
                wg_err(13);
            }
            gr_next[last] = x;
        }
        last = x;
    }
    if last == WG_NONE {
        wg_err(14);
    }
    return s;
}

@rec(64) fn gr_post(dep: u64) -> u64 {
    if dep == 0 {
        wg_err(13);
    }
    let x = 0;
    let k = wm_kind(mp);
    let t = mp;
    if k == MT_CLASS {
        x = gr_new(GR_CLASS, gc_class(t), 0);
        wm_go(t + 1);
    } else if k == MT_STR {
        if t >= WG_MT {
            wg_err(13);
        }
        let p = wg_intern_text(mt_s[t], mt_e[t]);
        if wg_npool < p {
            wg_err(13);
        }
        x = gr_new(GR_LIT, p, wg_npool - p);
        wm_go(t + 1);
    } else if wm_eatp('(') {
        x = gr_alt(dep - 1);
        wm_wantp(')');
    } else {
        wg_err(15);
    }
    if wm_eatp('*') {
        return gr_new(GR_STAR, x, 0);
    }
    if wm_eatp('+') {
        return gr_new(GR_PLUS, x, 0);
    }
    if wm_eatp('?') {
        return gr_new(GR_OPT, x, 0);
    }
    return x;
}

// ---- declarations ----

@total fn gy_new(k: u64, a: u64, lit: u64, sep: u64) -> u64 {
    let n = n_gy;
    if n >= WG_SYMS {
        wg_err(16);
    }
    gy_k[n] = k & 255;
    gy_a[n] = a;
    gy_lit[n] = lit & 1;
    gy_sep[n] = sep;
    n_gy = n + 1;
    return n;
}

// One symbol of a production at mp.
@total fn gy_parse() -> u64 {
    if wm_eatp('{') {
        let t = mp;
        let e = wg_name(t);
        if e < WG_NAMES {
            gs_used[e] = 1;
        }
        wm_go(t + 1);
        let sepn = 0;
        let sep = 0;
        if wm_kind(mp) == MT_WORD {
            sep = wg_name(mp);
            sepn = 1;
        } else {
            sep = wg_lit_tok(mp);
        }
        wm_go(mp + 1);
        wm_wantp('}');
        let y = 0;
        if wm_eatp('*') {
            y = gy_new(GY_SSTAR, e, 0, sep);
        } else {
            wm_wantp('+');
            y = gy_new(GY_SPLUS, e, 0, sep);
        }
        if y < WG_SYMS {
            gy_sepn[y] = sepn;
        }
        return y;
    }
    let lit = 0;
    let a = 0;
    let t = mp;
    if wm_kind(t) == MT_STR {
        a = wg_lit_tok(t);
        lit = 1;
    } else {
        a = wg_name(t);
        if a < WG_NAMES {
            gs_used[a] = 1;
        }
    }
    wm_go(t + 1);
    if wm_eatp('*') {
        return gy_new(GY_STAR, a, lit, WG_NONE);
    }
    if wm_eatp('+') {
        return gy_new(GY_PLUS, a, lit, WG_NONE);
    }
    if wm_eatp('?') {
        return gy_new(GY_OPT, a, lit, WG_NONE);
    }
    if lit {
        return gy_new(GY_LIT, a, 1, WG_NONE);
    }
    return gy_new(GY_NAME, a, 0, WG_NONE);
}

// Sort.Ctor = syms {attrs} / Sort = syms, at mp (the sort's word).
@total fn gp_parse() -> u64 {
    let line = wg_line();
    let t = mp;
    let s = wg_name(t);
    wm_go(t + 1);
    let cs = 0;
    let cl = 0;
    if wm_eatp('.') {
        let c = mp;
        if wm_kind(c) != MT_WORD || c >= WG_MT {
            wg_err(17);
        }
        let c0 = mt_s[c];
        let c1 = mt_e[c];
        if c1 < c0 {
            wg_err(17);
        }
        cs = wg_intern_text(c0, c1);
        cl = c1 - c0;
        wm_go(c + 1);
    }
    wm_wantp('=');
    if s >= WG_NAMES {
        wg_err(17);
    }
    if gs_kind[s] == GS_LEX {
        wg_err(18);
    }
    gs_kind[s] = GS_SORT;
    let n = n_gp;
    if n >= WG_PRODS {
        wg_err(19);
    }
    n_gp = n + 1;
    gp_sort[n] = s;
    gp_cs[n] = cs;
    gp_cl[n] = cl;
    gp_y0[n] = n_gy;
    gp_op[n] = GP_PLAIN;
    gp_lv[n] = 0;
    gp_as[n] = GA_NONE;
    gp_next[n] = WG_NONE;
    gp_line[n] = line;
    gp_br[n] = 0;
    let ny = 0;
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_NL || k == MT_EOF {
            break;
        }
        if wm_isp(mp, '{') && (wm_isw(mp + 1, KW_LEFT) || wm_isw(mp + 1, KW_RIGHT) || wm_isw(mp + 1, KW_BRACKET)) {
            wm_go(mp + 1);
            if wm_isw(mp, KW_LEFT) {
                gp_as[n] = GA_LEFT;
            } else if wm_isw(mp, KW_RIGHT) {
                gp_as[n] = GA_RIGHT;
            } else {
                gp_br[n] = 1;
            }
            wm_go(mp + 1);
            wm_wantp('}');
        } else {
            gy_parse();
            if ny >= WG_SYMS {
                wg_err(16);
            }
            ny = ny + 1;
        }
    }
    gp_ny[n] = ny;
    if ny == 0 {
        wg_err(20);
    }
    // Link it after the sort's last production.
    let pl = gs_pl[s];
    if pl == WG_NONE {
        gs_p0[s] = n;
    } else {
        if pl >= WG_PRODS {
            wg_err(19);
        }
        gp_next[pl] = n;
    }
    gs_pl[s] = n;
    return n;
}

// The production Sort.Ctor named at mp (two words around a ".").
@total fn gp_named() -> u64 {
    let t = mp;
    let s = wg_name(t);
    wm_go(t + 1);
    wm_wantp('.');
    let c = mp;
    if wm_kind(c) != MT_WORD || c >= WG_MT {
        wg_err(21);
    }
    let cs = mt_s[c];
    let ce = mt_e[c];
    if ce < cs {
        wg_err(21);
    }
    wm_go(c + 1);
    let p = 0;
    while p < n_gp && p < WG_PRODS fuel WG_PRODS {
        if gp_sort[p] == s && gp_cl[p] == ce - cs && wg_eq_txt(gp_cs[p], ce - cs, cs) {
            return p;
        }
        p = p + 1;
    }
    wg_err(21);
    return 0;
}

// priority A.B C.D > E.F ...: the groups get levels from the top down
// (the first group binds tightest): a level is the number of groups from
// it to the end of the line.
var gq_p: [u64; WG_PRODS];
var gq_g: [u64; WG_PRODS];
@total fn gp_priority() -> u64 {
    let np = 0;
    let groups = 1;
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_NL || k == MT_EOF {
            break;
        }
        if wm_eatp('>') {
            if groups >= WG_PRODS {
                wg_err(22);
            }
            groups = groups + 1;
        } else {
            let p = gp_named();
            if np >= WG_PRODS {
                wg_err(22);
            }
            gq_p[np] = p;
            gq_g[np] = groups;
            np = np + 1;
        }
    }
    let j = 0;
    while j < np && j < WG_PRODS fuel WG_PRODS {
        let p = gq_p[j];
        let g = gq_g[j];
        if p >= WG_PRODS || groups < g {
            wg_err(22);
        }
        gp_lv[p] = groups - g + 1;
        j = j + 1;
    }
    if groups > g_maxlv {
        g_maxlv = groups;
    }
    return 0;
}

@total fn wm_endline() -> u64 {
    let k = wm_kind(mp);
    if k == MT_NL {
        wm_go(mp + 1);
        return 0;
    }
    if k != MT_EOF {
        wg_err(23);
    }
    return 0;
}

// Read the .syn text in wg_txt[0..wg_len] into the tables.
fn wg_read() -> u64 {
    wm_kwinit();
    wm_lex();
    wm_go(0);
    g_start = WG_NONE;
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_EOF {
            break;
        }
        if k == MT_NL {
            wm_go(mp + 1);
        } else if wm_isw(mp, KW_LANGUAGE) {
            wm_go(mp + 1);
            let t = mp;
            if wm_kind(t) != MT_WORD || t >= WG_MT {
                wg_err(24);
            }
            let l0 = mt_s[t];
            let l1 = mt_e[t];
            g_lang_s = l0;
            g_lang_l = 0;
            if l1 >= l0 {
                g_lang_l = l1 - l0;
            }
            wm_go(t + 1);
            wm_endline();
        } else if wm_isw(mp, KW_START) {
            wm_go(mp + 1);
            g_start = wg_name(mp);
            wm_go(mp + 1);
            wm_endline();
        } else if wm_isw(mp, KW_LEXICAL) && wm_kind(mp + 1) == MT_WORD && wm_isp(mp + 2, '=') {
            wm_go(mp + 1);
            let s = wg_name(mp);
            if s >= WG_NAMES || gs_kind[s] != 0 {
                wg_err(25);
            }
            wm_go(mp + 2);
            gs_kind[s] = GS_LEX;
            gs_re[s] = gr_alt(64);
            wm_endline();
        } else if wm_isw(mp, KW_LAYOUT) && wm_isp(mp + 1, '=') {
            wm_go(mp + 2);
            let n = n_gz;
            if n >= WG_LAYOUT {
                wg_err(26);
            }
            gz_re[n] = gr_alt(64);
            n_gz = n + 1;
            wm_endline();
        } else if wm_isw(mp, KW_RESERVED) {
            wm_go(mp + 1);
            let it2 = 0;
            while it2 < WG_MT && wm_kind(mp) == MT_WORD fuel WG_MT {
                it2 = it2 + 1;
                let t = mp;
                if t >= WG_MT {
                    wg_err(27);
                }
                let p = wg_intern_text(mt_s[t], mt_e[t]);
                if wg_npool < p {
                    wg_err(27);
                }
                let l = wg_lit(p, wg_npool - p);
                if l >= WG_LITS {
                    wg_err(27);
                }
                gl_res[l] = 1;
                wm_go(t + 1);
            }
            wm_endline();
        } else if wm_isw(mp, KW_PRIORITY) {
            wm_go(mp + 1);
            gp_priority();
            wm_endline();
        } else if wm_kind(mp) == MT_WORD {
            gp_parse();
            wm_endline();
        } else {
            wg_err(28);
        }
    }
    wg_finish();
    return 0;
}

// After reading: every used name is defined; the shapes of the operator
// productions.
@total fn wg_finish() -> u64 {
    if g_start == WG_NONE || g_start >= WG_NAMES {
        wg_fail(29, 0);
    }
    let i = 0;
    while i < n_gs && i < WG_NAMES fuel WG_NAMES {
        if gs_kind[i] == 0 {
            wg_fail(30, i);
        }
        i = i + 1;
    }
    let p = 0;
    while p < n_gp && p < WG_PRODS fuel WG_PRODS {
        let s = gp_sort[p];
        let y0 = gp_y0[p];
        let ny = gp_ny[p];
        if y0 >= WG_SYMS || ny == 0 || ny > WG_SYMS - y0 {
            wg_fail(31, gp_line[p]);
        }
        let yl = y0 + ny - 1;
        if yl >= WG_SYMS {
            wg_fail(31, gp_line[p]);
        }
        let lrec = gy_k[y0] == GY_NAME && gy_a[y0] == s;
        let rrec = gy_k[yl] == GY_NAME && gy_a[yl] == s;
        if lrec {
            if ny < 2 {
                wg_fail(32, gp_line[p]);
            }
            gp_op[p] = GP_LEFT;
            if gp_lv[p] == 0 {
                wg_fail(33, gp_line[p]);
            }
        } else if rrec && gp_lv[p] != 0 {
            gp_op[p] = GP_PREFIX;
        }
        p = p + 1;
    }
    return 0;
}

// Load the .syn file at path (a NUL-terminated string) and read it.
fn wg_load(path: u64) -> u64 {
    let n = sys_read_file(path, bufaddr(wg_txt), WG_TXT);
    if n == U64_ALL || n >= WG_TXT {
        wg_fail(1, 0);
    }
    wg_len = n;
    wg_read();
    return 0;
}

// Print pool[s..s+l].
@total fn wg_putp(s: u64, l: u64) -> u64 {
    if s > WG_POOL {
        return 0;
    }
    let j = 0;
    while j < l && j < WG_POOL fuel WG_POOL {
        let p = s + j;
        if p >= WG_POOL {
            return 0;
        }
        put(wg_pool[p]);
        j = j + 1;
    }
    return 0;
}
