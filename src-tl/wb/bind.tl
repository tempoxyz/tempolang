// wb binding: declarative name binding over scope graphs (docs/
// WORKBENCH.md). A .bind file attaches rules to a language's
// constructors; walking a tree under them builds a scope graph (scopes
// with parent edges, declarations in scopes, references with the scope
// they are made in), then every reference resolves by one generic query:
// the nearest scope up the parent edges with a declaration of that name in
// one of the reference's namespaces (so an inner declaration shadows an
// outer one, and a name declared in a file's own scope is seen only from
// that file). The results: name errors (unresolved, duplicate), the
// reference-to-declaration map, and capture-free renaming of every
// declaration with its references (wb rename), from the same rules for
// every language.
//
// .bind lines:
//
//     namespaces val type attr
//     prelude val exit read write         declared in the root scope
//     keep main                           never renamed
//     Item.Fn: let pub = $2 ? file : global; decl $4 val in pub; ...
//
// Statements of a rule ($k is the node's k-th child, 1-based):
//
//     let V = new S           a new scope whose parent is S
//     let V = $k ? A : B      A when child k is present, else B
//     decl $k NS in S         child k (a name or a list of names)
//                             declares in S; "decl?" declares unless S
//                             already has it (else it refers to it)
//     ref $k NS|NS...         child k's names are references from the
//                             current scope
//     scope $k S              child k (or *: every child) is in scope S
//     skip $k                 nothing in child k binds or refers
//     with $k NS              references in child k also see NS
//     seq $k                  child k is a list whose elements see the
//                             declarations of the ones before it: an
//                             element's "decl .. in next" opens a scope
//                             for the elements after it
//
// S is cur (the current scope), root, next, or a name a let gave.

const WB_SC = 4194304;
const WB_DC = 4194304;
const WB_RF = 4194304;
const WB_NM = 1048576;
const WB_NMH = 2097152;
const WB_DH = 4194304;
const WB_NPOOL = 8388608;
const WB_RULES = 16384;
const WB_VARS = 16;
const WB_KIDS = 16;
const WB_FR = 4100;
const WB_DEPTH = 4000;

const BS_NEW = 1;
const BS_ALIAS = 2;
const BS_DECL = 3;
const BS_REF = 4;
const BS_SCOPE = 5;
const BS_SKIP = 6;
const BS_WITH = 7;
const BS_SEQ = 8;

const SE_CUR = 0;
const SE_ROOT = 1;
const SE_NEXT = 2;
const SE_VAR = 16;

var sc_par: [u64; WB_SC];
@capacity(WB_SC, fatal) var n_sc: u64;
var dc_nm: [u64; WB_DC];
var dc_ns: [u64; WB_DC];
var dc_sc: [u64; WB_DC];
var dc_tok: [u64; WB_DC];
var dc_next: [u64; WB_DC];
@capacity(WB_DC, fatal) var n_dc: u64;
var dh: [u64; WB_DH];
var rf_tok: [u64; WB_RF];
var rf_sc: [u64; WB_RF];
var rf_mask: [u64; WB_RF];
var rf_dc: [u64; WB_RF];
@capacity(WB_RF, fatal) var n_rf: u64;

var nm_s: [u64; WB_NM];
var nm_l: [u64; WB_NM];
var nm_keep: [u8; WB_NM];
@capacity(WB_NM, fatal) var n_nm: u64;
var nmh: [u64; WB_NMH];
var npool: [u8; WB_NPOOL];
@capacity(WB_NPOOL, fatal) var n_npool: u64;

// Per token: the declaration it makes + 1, the reference it is + 1.
var tk_dc: [u64; WT_CAP];
var tk_rf: [u64; WT_CAP];

// Rules: statements per production (contiguous).
var bs_k: [u8; WB_RULES];
var bs_a: [u64; WB_RULES];
var bs_b: [u64; WB_RULES];
var bs_c: [u64; WB_RULES];
var bs_d: [u64; WB_RULES];
@capacity(WB_RULES, fatal) var n_bs: u64;
var bp_0: [u64; WG_PRODS];
var bp_n: [u64; WG_PRODS];
// Namespaces and scope variables named in the .bind file (meta text).
var bns_s: [u64; 64];
var bns_l: [u64; 64];
var n_bns: u64;
var bvn_s: [u64; WB_VARS];
var bvn_l: [u64; WB_VARS];
var n_bvn: u64;

// Walk frames: scope variables, per-child overrides, the scope a
// sequence element opened.
var fr_var: [u64; 65600];
var fr_ccur: [u64; 65600];
var fr_cmask: [u64; 65600];
var fr_cflag: [u8; 65600];
var fr_next: [u64; WB_FR];

var bn_msg: [u8; 64] = "wb: bind error \0unresolved \0duplicate \0";

@total fn bn_fail(code: u64, line: u64) -> u64 {
    flush();
    let i = 0;
    while i < 15 fuel 15 {
        put(bn_msg[i]);
        i = i + 1;
    }
    put_num(code);
    put(' ');
    put_num(line);
    put('\n');
    flush();
    exit(1);
    return 0;
}

// ---- names ----

// Byte i of a name's text: from the source (from 0) or the grammar pool.
@total fn bn_byte(from: u64, i: u64) -> u64 {
    if from == 0 {
        return wl_src(i);
    }
    if i < WG_POOL {
        return wg_pool[i];
    }
    return 256;
}

// The name id of text at s, length l (from: 0 source, 1 pool).
@total fn bn_intern(from: u64, s: u64, l: u64) -> u64 {
    if l > 4096 || s > MAX_SRC {
        bn_fail(1, 0);
    }
    let h = 5381;
    let j = 0;
    while j < l && j < 4096 fuel 4096 {
        h = wadd(wmul(h, 33), bn_byte(from, s + j));
        j = j + 1;
    }
    h = h % WB_NMH;
    let it = 0;
    while it < WB_NMH fuel WB_NMH {
        it = it + 1;
        if h >= WB_NMH {
            bn_fail(1, 0);
        }
        let x = nmh[h];
        if x == 0 {
            break;
        }
        let k = x - 1;
        if k < WB_NM && nm_l[k] == l {
            let a = nm_s[k];
            let same = 1;
            let q = 0;
            while q < l && q < 4096 fuel 4096 {
                let p = a + q;
                if p >= WB_NPOOL || npool[p] != bn_byte(from, s + q) {
                    same = 0;
                    break;
                }
                q = q + 1;
            }
            if same {
                return k;
            }
        }
        h = (h + 1) % WB_NMH;
    }
    let n = n_nm;
    if n >= WB_NM || h >= WB_NMH {
        bn_fail(1, 0);
    }
    let a = n_npool;
    if a > WB_NPOOL - 4096 {
        bn_fail(1, 0);
    }
    let q = 0;
    while q < l && q < 4096 fuel 4096 {
        let p = a + q;
        if p >= WB_NPOOL {
            bn_fail(1, 0);
        }
        npool[p] = bn_byte(from, s + q) & 255;
        q = q + 1;
    }
    n_npool = a + l;
    nm_s[n] = a;
    nm_l[n] = l;
    nm_keep[n] = 0;
    nmh[h] = n + 1;
    n_nm = n + 1;
    return n;
}

@total fn bn_tok_name(t: u64) -> u64 {
    if t >= WT_CAP || wt_e[t] < wt_s[t] {
        bn_fail(2, 0);
    }
    let s = wt_s[t];
    let e = wt_e[t];
    if e < s {
        bn_fail(2, 0);
    }
    return bn_intern(0, s, e - s);
}

@total fn bn_put_name(k: u64) -> u64 {
    if k >= WB_NM {
        return 0;
    }
    let a = nm_s[k];
    let l = nm_l[k];
    if a > WB_NPOOL {
        return 0;
    }
    let q = 0;
    while q < l && q < 4096 fuel 4096 {
        let p = a + q;
        if p >= WB_NPOOL {
            return 0;
        }
        put(npool[p]);
        q = q + 1;
    }
    return 0;
}

// ---- the scope graph ----

@total fn sc_new(par: u64) -> u64 {
    let n = n_sc;
    if n >= WB_SC {
        bn_fail(3, 0);
    }
    sc_par[n] = par;
    n_sc = n + 1;
    return n;
}

@total fn dh_slot(s: u64, nm: u64) -> u64 {
    return wadd(wmul(s, 1000003), nm) % WB_DH;
}

// The declaration of name nm in scope s with a namespace in mask, or
// WG_NONE.
@total fn dc_find(s: u64, nm: u64, mask: u64) -> u64 {
    let h = dh_slot(s, nm);
    if h >= WB_DH {
        return WG_NONE;
    }
    let x = dh[h];
    let it = 0;
    while x != 0 && it < WB_DC fuel WB_DC {
        it = it + 1;
        let d = x - 1;
        if d >= WB_DC {
            return WG_NONE;
        }
        if dc_sc[d] == s && dc_nm[d] == nm && (dc_ns[d] & mask) != 0 {
            return d;
        }
        x = dc_next[d];
    }
    return WG_NONE;
}

var bn_ndup: u64;
var bn_dup_tok: [u64; 4096];

// Declare name nm (token t, WG_NONE for the prelude) in scope s.
@total fn dc_add(s: u64, nm: u64, ns: u64, t: u64, merge: u64) -> u64 {
    let old = dc_find(s, nm, ns);
    if old != WG_NONE {
        if merge {
            if t < WT_CAP {
                bn_add_ref_to(t, old);
            }
            return old;
        }
        let k = bn_ndup;
        if k < 4096 {
            bn_dup_tok[k] = t;
            bn_ndup = k + 1;
        }
    }
    let n = n_dc;
    if n >= WB_DC {
        bn_fail(4, 0);
    }
    let h = dh_slot(s, nm);
    if h >= WB_DH {
        bn_fail(4, 0);
    }
    dc_nm[n] = nm;
    dc_ns[n] = ns;
    dc_sc[n] = s;
    dc_tok[n] = t;
    dc_next[n] = dh[h];
    dh[h] = n + 1;
    n_dc = n + 1;
    if t < WT_CAP {
        tk_dc[t] = n + 1;
    }
    return n;
}

@total fn bn_add_ref(t: u64, s: u64, mask: u64) -> u64 {
    let n = n_rf;
    if n >= WB_RF {
        bn_fail(5, 0);
    }
    rf_tok[n] = t;
    rf_sc[n] = s;
    rf_mask[n] = mask;
    rf_dc[n] = WG_NONE;
    n_rf = n + 1;
    if t < WT_CAP {
        tk_rf[t] = n + 1;
    }
    return n;
}

// A reference already resolved to declaration d (a merged declaration).
@total fn bn_add_ref_to(t: u64, d: u64) -> u64 {
    let r = bn_add_ref(t, 0, 0);
    if r < WB_RF {
        rf_dc[r] = d;
    }
    return 0;
}

// Resolve every reference: the nearest scope up the parent edges with a
// matching declaration.
fn bn_resolve() -> u64 {
    let i = 0;
    while i < n_rf && i < WB_RF fuel WB_RF {
        if rf_dc[i] == WG_NONE {
            let t = rf_tok[i];
            let nm = bn_tok_name(t);
            let s = rf_sc[i];
            let mask = rf_mask[i];
            let it = 0;
            while s != WG_NONE && s < WB_SC && it < WB_SC fuel WB_SC {
                it = it + 1;
                let d = dc_find(s, nm, mask);
                if d != WG_NONE {
                    rf_dc[i] = d;
                    break;
                }
                s = sc_par[s];
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- the .bind file ----

@total fn bb_err(code: u64) -> u64 {
    bn_fail(100 + code, wg_line());
    return 0;
}

// The namespace named by meta word t: its bit.
@total fn bb_ns(t: u64) -> u64 {
    if t >= WG_MT || wm_kind(t) != MT_WORD {
        bb_err(1);
    }
    let s = mt_s[t];
    let e = mt_e[t];
    if e < s {
        bb_err(1);
    }
    let i = 0;
    while i < n_bns && i < 64 fuel 64 {
        let a = bns_s[i];
        let l = bns_l[i];
        if l == e - s && wg_eq_txt(a, l, s) {
            return 1 << i;
        }
        i = i + 1;
    }
    bb_err(2);
    return 0;
}

// NS|NS|...: the union of their bits.
@total fn bb_mask() -> u64 {
    let m = bb_ns(mp);
    wm_go(mp + 1);
    let it = 0;
    while it < 64 && wm_eatp('|') fuel 64 {
        it = it + 1;
        m = m | bb_ns(mp);
        wm_go(mp + 1);
    }
    return m;
}

// A scope expression at mp.
@total fn bb_scope() -> u64 {
    let t = mp;
    if wm_isw(t, KW_CUR) {
        wm_go(t + 1);
        return SE_CUR;
    }
    if wm_isw(t, KW_ROOT) {
        wm_go(t + 1);
        return SE_ROOT;
    }
    if wm_isw(t, KW_NEXT) {
        wm_go(t + 1);
        return SE_NEXT;
    }
    return SE_VAR + bb_var(0);
}

// The scope variable named at mp (made when def is 1).
@total fn bb_var(def: u64) -> u64 {
    let t = mp;
    if t >= WG_MT || wm_kind(t) != MT_WORD {
        bb_err(3);
    }
    let s = mt_s[t];
    let e = mt_e[t];
    if e < s {
        bb_err(3);
    }
    wm_go(t + 1);
    let i = 0;
    while i < n_bvn && i < WB_VARS fuel WB_VARS {
        if bvn_l[i] == e - s && wg_eq_txt(bvn_s[i], e - s, s) {
            return i;
        }
        i = i + 1;
    }
    if def == 0 {
        bb_err(4);
    }
    let n = n_bvn;
    if n >= WB_VARS {
        bb_err(5);
    }
    bvn_s[n] = wg_intern_text(s, e);
    bvn_l[n] = e - s;
    n_bvn = n + 1;
    return n;
}

// $k: the child index (0-based); * is WB_KIDS (every child).
@total fn bb_kid() -> u64 {
    if wm_eatp('*') {
        return WB_KIDS;
    }
    wm_wantp('$');
    let t = mp;
    if wm_kind(t) != MT_P || t >= WG_MT {
        bb_err(6);
    }
    let c = wg_at(mt_s[t]);
    if c < '1' || c > '9' {
        bb_err(6);
    }
    wm_go(t + 1);
    return c - '1';
}

@total fn bs_new(k: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let n = n_bs;
    if n >= WB_RULES {
        bb_err(7);
    }
    bs_k[n] = k & 255;
    bs_a[n] = a;
    bs_b[n] = b;
    bs_c[n] = c;
    bs_d[n] = d;
    n_bs = n + 1;
    return n;
}

// One statement at mp.
fn bb_stmt() -> u64 {
    let t = mp;
    if wm_isw(t, KW_LET) {
        wm_go(t + 1);
        let v = bb_var(1);
        wm_wantp('=');
        if wm_isw(mp, KW_NEW) {
            wm_go(mp + 1);
            return bs_new(BS_NEW, v, bb_scope(), 0, 0);
        }
        let k = bb_kid();
        wm_wantp('?');
        let a = bb_scope();
        wm_wantp(':');
        return bs_new(BS_ALIAS, v, k, a, bb_scope());
    }
    if wm_isw(t, KW_DECL) {
        wm_go(t + 1);
        let merge = wm_eatp('?');
        let k = bb_kid();
        let m = bb_mask();
        if wm_isw(mp, KW_IN) == 0 {
            bb_err(8);
        }
        wm_go(mp + 1);
        return bs_new(BS_DECL, k, m, bb_scope(), merge);
    }
    if wm_isw(t, KW_REF) {
        wm_go(t + 1);
        let k = bb_kid();
        return bs_new(BS_REF, k, bb_mask(), 0, 0);
    }
    if wm_isw(t, KW_SCOPE) {
        wm_go(t + 1);
        let k = bb_kid();
        return bs_new(BS_SCOPE, k, bb_scope(), 0, 0);
    }
    if wm_isw(t, KW_SKIP) {
        wm_go(t + 1);
        return bs_new(BS_SKIP, bb_kid(), 0, 0, 0);
    }
    if wm_isw(t, KW_WITH) {
        wm_go(t + 1);
        let k = bb_kid();
        return bs_new(BS_WITH, k, bb_mask(), 0, 0);
    }
    if wm_isw(t, KW_SEQ) {
        wm_go(t + 1);
        return bs_new(BS_SEQ, bb_kid(), 0, 0, 0);
    }
    bb_err(9);
    return 0;
}

// Words of a line until its end (prelude NS ..., keep ...): each name
// declared in the root scope (ns != 0) or kept.
fn bb_words(ns: u64) -> u64 {
    let it = 0;
    while it < WG_MT && wm_kind(mp) == MT_WORD fuel WG_MT {
        it = it + 1;
        let t = mp;
        if t >= WG_MT {
            bb_err(10);
        }
        let s = mt_s[t];
        let e = mt_e[t];
        if e < s {
            bb_err(10);
        }
        let p = wg_intern_text(s, e);
        if wg_npool < p {
            bb_err(10);
        }
        let nm = bn_intern(1, p, wg_npool - p);
        if ns != 0 {
            dc_add(0, nm, ns, WG_NONE, 1);
        }
        if nm < WB_NM {
            nm_keep[nm] = 1;
        }
        wm_go(t + 1);
    }
    return 0;
}

// Read the .bind text in wg_txt[0..wg_len].
fn bb_read() -> u64 {
    wm_lex();
    wm_go(0);
    sc_new(WG_NONE);
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_EOF {
            break;
        }
        if k == MT_NL {
            wm_go(mp + 1);
        } else if wm_isw(mp, KW_NAMESPACES) {
            wm_go(mp + 1);
            let it2 = 0;
            while it2 < 64 && wm_kind(mp) == MT_WORD fuel 64 {
                it2 = it2 + 1;
                let t = mp;
                let n = n_bns;
                if n >= 64 || t >= WG_MT {
                    bb_err(11);
                }
                let q0 = mt_s[t];
                let q1 = mt_e[t];
                bns_s[n] = wg_intern_text(q0, q1);
                bns_l[n] = 0;
                if q1 >= q0 {
                    bns_l[n] = q1 - q0;
                }
                n_bns = n + 1;
                wm_go(t + 1);
            }
            wm_endline();
        } else if wm_isw(mp, KW_PRELUDE) {
            wm_go(mp + 1);
            let ns = bb_ns(mp);
            wm_go(mp + 1);
            bb_words(ns);
            wm_endline();
        } else if wm_isw(mp, KW_KEEP) {
            wm_go(mp + 1);
            bb_words(0);
            wm_endline();
        } else if wm_kind(mp) == MT_WORD {
            let p = gp_named();
            if p >= WG_PRODS {
                bb_err(12);
            }
            wm_wantp(':');
            bp_0[p] = n_bs;
            let n = 0;
            let it3 = 0;
            while it3 < 64 fuel 64 {
                it3 = it3 + 1;
                let k2 = wm_kind(mp);
                if k2 == MT_NL || k2 == MT_EOF {
                    break;
                }
                bb_stmt();
                n = n + 1;
                if wm_eatp(';') == 0 {
                    break;
                }
            }
            bp_n[p] = n;
            wm_endline();
        } else {
            bb_err(13);
        }
    }
    return 0;
}

fn bb_load(path: u64) -> u64 {
    let n = sys_read_file(path, bufaddr(wg_txt), WG_TXT);
    if n == U64_ALL || n >= WG_TXT {
        bn_fail(6, 0);
    }
    wg_len = n;
    bb_read();
    return 0;
}

// ---- the walk ----

// The scope expression e in frame f with current scope cur.
@total fn bw_scope(e: u64, f: u64, cur: u64) -> u64 {
    if e == SE_CUR {
        return cur;
    }
    if e == SE_ROOT {
        return 0;
    }
    if e == SE_NEXT {
        if f >= WB_FR {
            bn_fail(7, 0);
        }
        if fr_next[f] == WG_NONE {
            fr_next[f] = sc_new(cur);
        }
        return fr_next[f];
    }
    if e < SE_VAR {
        return cur;
    }
    let v = e - SE_VAR;
    if v >= WB_VARS || f >= WB_FR {
        bn_fail(7, 0);
    }
    let x = f * WB_VARS + v;
    if x >= 65600 {
        bn_fail(7, 0);
    }
    return fr_var[x];
}

// The name tokens of node n (a token, a list of tokens, or nothing).
var bw_tl: [u64; 4096];
var bw_ntl: u64;
@total fn bw_toks(n: u64) -> u64 {
    bw_ntl = 0;
    if n >= WN_CAP || n >= n_wn {
        return 0;
    }
    let p = wn_p[n];
    if p == WN_TOK {
        bw_tl[0] = wn_a[n];
        bw_ntl = 1;
        return 1;
    }
    if p == WN_LIST {
        let i = 0;
        let nk = wn_n[n];
        while i < nk && i < 4096 fuel 4096 {
            let c = wn_kid(n, i);
            if c < WN_CAP && wn_p[c] == WN_TOK {
                let m = bw_ntl;
                if m < 4096 {
                    bw_tl[m] = wn_a[c];
                    bw_ntl = m + 1;
                }
            }
            i = i + 1;
        }
    }
    return bw_ntl;
}

// Copy frame f - 1's variables into frame f.
@total fn bw_enter(f: u64) -> u64 {
    if f == 0 || f >= WB_FR {
        bn_fail(8, 0);
    }
    let v = 0;
    while v < WB_VARS fuel WB_VARS {
        let a = (f - 1) * WB_VARS + v;
        let b = f * WB_VARS + v;
        if b >= 65600 {
            bn_fail(8, 0);
        }
        fr_var[b] = fr_var[a];
        v = v + 1;
    }
    return 0;
}

// Visit node n in frame f with scope cur and the extra namespaces mask.
@rec(WB_DEPTH) fn bw_visit(dep: u64, n: u64, cur: u64, mask: u64, f: u64) -> u64 {
    if dep == 0 || f >= WB_FR - 2 {
        bn_fail(9, 0);
    }
    if n >= WN_CAP || n >= n_wn {
        return 0;
    }
    bw_enter(f);
    let p = wn_p[n];
    if p == WN_TOK || p == WN_NONE {
        return 0;
    }
    let nk = wn_n[n];
    if p == WN_LIST {
        let i = 0;
        while i < nk && i < WK_CAP fuel WK_CAP {
            bw_visit(dep - 1, wn_kid(n, i), cur, mask, f + 1);
            i = i + 1;
        }
        return 0;
    }
    if p >= WG_PRODS {
        return 0;
    }
    // Per-child defaults.
    let k = 0;
    while k < WB_KIDS fuel WB_KIDS {
        let x = f * WB_KIDS + k;
        if x >= 65600 {
            bn_fail(9, 0);
        }
        fr_ccur[x] = WG_NONE;
        fr_cmask[x] = 0;
        fr_cflag[x] = 0;
        k = k + 1;
    }
    let s0 = bp_0[p];
    let ns = bp_n[p];
    let j = 0;
    while j < ns && j < WB_RULES fuel WB_RULES {
        let b = s0 + j;
        if b >= WB_RULES {
            bn_fail(9, 0);
        }
        bw_stmt(b, n, cur, mask, f);
        j = j + 1;
    }
    let i = 0;
    while i < nk && i < WB_KIDS fuel WB_KIDS {
        let x = f * WB_KIDS + i;
        if x >= 65600 {
            bn_fail(9, 0);
        }
        let fl = fr_cflag[x];
        if (fl & 1) == 0 {
            let c = cur;
            if fr_ccur[x] != WG_NONE {
                c = fr_ccur[x];
            }
            let m = mask | fr_cmask[x];
            let kid = wn_kid(n, i);
            if (fl & 2) != 0 {
                bw_seq(dep - 1, kid, c, m, f + 1);
            } else {
                bw_visit(dep - 1, kid, c, m, f + 1);
            }
        }
        i = i + 1;
    }
    return 0;
}

// A sequence: list n's elements, each seeing the scope the one before
// opened ("decl .. in next").
@rec(WB_DEPTH) fn bw_seq(dep: u64, n: u64, cur: u64, mask: u64, f: u64) -> u64 {
    if dep == 0 || f >= WB_FR - 2 {
        bn_fail(9, 0);
    }
    if n >= WN_CAP || n >= n_wn {
        return 0;
    }
    bw_enter(f);
    if wn_p[n] != WN_LIST {
        return bw_visit(dep - 1, n, cur, mask, f + 1);
    }
    let c = cur;
    let nk = wn_n[n];
    let i = 0;
    while i < nk && i < WK_CAP fuel WK_CAP {
        let g = f + 1;
        fr_next[g] = WG_NONE;
        bw_visit(dep - 1, wn_kid(n, i), c, mask, g);
        if fr_next[g] != WG_NONE {
            c = fr_next[g];
        }
        i = i + 1;
    }
    return 0;
}

// Statement b of node n's rule, in frame f.
@total fn bw_stmt(b: u64, n: u64, cur: u64, mask: u64, f: u64) -> u64 {
    if b >= WB_RULES || f >= WB_FR {
        return 0;
    }
    let k = bs_k[b];
    let a = bs_a[b];
    if a > WB_KIDS {
        return 0;
    }
    if k == BS_NEW {
        let x = f * WB_VARS + a;
        if a >= WB_VARS || x >= 65600 {
            bn_fail(10, 0);
        }
        fr_var[x] = sc_new(bw_scope(bs_b[b], f, cur));
        return 0;
    }
    if k == BS_ALIAS {
        let x = f * WB_VARS + a;
        if a >= WB_VARS || x >= 65600 {
            bn_fail(10, 0);
        }
        let c = wn_kid(n, bs_b[b]);
        let present = c < WN_CAP && wn_p[c] != WN_NONE;
        if present {
            fr_var[x] = bw_scope(bs_c[b], f, cur);
        } else {
            fr_var[x] = bw_scope(bs_d[b], f, cur);
        }
        return 0;
    }
    if k == BS_DECL || k == BS_REF {
        let c = wn_kid(n, a);
        let nt = bw_toks(c);
        let s = cur;
        if k == BS_DECL {
            s = bw_scope(bs_c[b], f, cur);
        }
        let i = 0;
        while i < nt && i < 4096 fuel 4096 {
            let t = bw_tl[i];
            if k == BS_DECL {
                dc_add(s, bn_tok_name(t), bs_b[b], t, bs_d[b]);
            } else {
                bn_add_ref(t, cur, bs_b[b] | mask);
            }
            i = i + 1;
        }
        return 0;
    }
    // Per-child flags: SCOPE, SKIP, WITH, SEQ (a == WB_KIDS: every child).
    let lo = a;
    let hi = a + 1;
    if a >= WB_KIDS {
        lo = 0;
        hi = WB_KIDS;
    }
    let i = lo;
    while i < hi && i < WB_KIDS fuel WB_KIDS {
        let x = f * WB_KIDS + i;
        if x >= 65600 {
            bn_fail(10, 0);
        }
        if k == BS_SCOPE {
            fr_ccur[x] = bw_scope(bs_b[b], f, cur);
        } else if k == BS_SKIP {
            fr_cflag[x] = fr_cflag[x] | 1;
        } else if k == BS_WITH {
            fr_cmask[x] = fr_cmask[x] | bs_b[b];
        } else if k == BS_SEQ {
            fr_cflag[x] = fr_cflag[x] | 2;
        }
        i = i + 1;
    }
    return 0;
}

// Build the scope graph of tree r and resolve it.
fn bn_run(r: u64) -> u64 {
    let g = sc_new(0);
    let v = 0;
    while v < WB_VARS fuel WB_VARS {
        fr_var[v] = g;
        v = v + 1;
    }
    fr_next[0] = WG_NONE;
    bw_visit(WB_DEPTH, r, g, 0, 1);
    bn_resolve();
    return 0;
}
