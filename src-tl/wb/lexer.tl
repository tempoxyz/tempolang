// wb lexer: tokens of src[0..len] (rt.tl) from the tables wb/gram.tl
// read out of a .syn file. At each position the layout patterns are
// skipped, then the longest match of a token sort's pattern or a
// punctuation literal of the grammar is the token (a literal wins a tie).
// A token whose text equals a word-like literal of the grammar ("fn",
// "while") records it in wt_lit, which is how the parser matches keywords:
// a keyword is an ID token with that text, and a reserved one is not an ID.

const WT_CAP = 4194304;
const WT_LIT0 = 1048576;
const WT_EOF = 2097152;
const WL_HASH = 4096;

var wt_k: [u64; WT_CAP];
var wt_s: [u64; WT_CAP];
var wt_e: [u64; WT_CAP];
var wt_line: [u64; WT_CAP];
var wt_lit: [u64; WT_CAP];
@capacity(WT_CAP, fatal) var n_wt: u64;

// Token sorts in name order, and the punctuation literals by first byte.
var wx_lex: [u64; WG_NAMES];
var n_wx: u64;
var wl_h: [u64; WL_HASH];

var wl_msg: [u8; 32] = "wb: lex error line ";

@total fn wl_fail(line: u64) -> u64 {
    flush();
    let i = 0;
    while i < 19 fuel 19 {
        put(wl_msg[i]);
        i = i + 1;
    }
    put_num(line);
    put('\n');
    flush();
    exit(1);
    return 0;
}

@total fn wl_src(i: u64) -> u64 {
    if i < len && i < MAX_SRC {
        return src[i];
    }
    return 256;
}

// Hash of bytes from read(k) for k in 0..l: a pool or a source run.
@total fn wl_hash_src(s: u64, l: u64) -> u64 {
    let h = 5381;
    let j = 0;
    while j < l && j < 64 fuel 64 {
        h = wadd(wmul(h, 33), wl_src(s + j));
        j = j + 1;
    }
    return h % WL_HASH;
}

@total fn wl_hash_pool(s: u64, l: u64) -> u64 {
    let h = 5381;
    let j = 0;
    while j < l && j < 64 fuel 64 {
        let p = s + j;
        let c = 0;
        if p < WG_POOL {
            c = wg_pool[p];
        }
        h = wadd(wmul(h, 33), c);
        j = j + 1;
    }
    return h % WL_HASH;
}

// The word literal spelled by src[s..e], or WG_NONE.
@total fn wl_word_at(s: u64, e: u64) -> u64 {
    if e < s || s > MAX_SRC {
        return WG_NONE;
    }
    let l = e - s;
    let h = wl_hash_src(s, l);
    let it = 0;
    while it < WL_HASH fuel WL_HASH {
        it = it + 1;
        if h >= WL_HASH {
            return WG_NONE;
        }
        let x = wl_h[h];
        if x == 0 || x > WG_LITS {
            return WG_NONE;
        }
        let k = x - 1;
        if gl_l[k] == l {
            let a = gl_s[k];
            let j = 0;
            let same = 1;
            while j < l && j < WG_POOL fuel WG_POOL {
                let p = a + j;
                if p >= WG_POOL || wg_pool[p] != wl_src(s + j) {
                    same = 0;
                    break;
                }
                j = j + 1;
            }
            if same {
                return k;
            }
        }
        h = (h + 1) % WL_HASH;
    }
    return WG_NONE;
}

@total fn wl_init() -> u64 {
    n_wx = 0;
    let i = 0;
    while i < n_gs && i < WG_NAMES fuel WG_NAMES {
        if gs_kind[i] == GS_LEX {
            let n = n_wx;
            if n >= WG_NAMES {
                return 0;
            }
            wx_lex[n] = i;
            n_wx = n + 1;
        }
        i = i + 1;
    }
    let k = 0;
    while k < n_gl && k < WG_LITS fuel WG_LITS {
        if gl_word[k] {
            let h = wl_hash_pool(gl_s[k], gl_l[k]);
            let it = 0;
            while it < WL_HASH && h < WL_HASH && wl_h[h] != 0 fuel WL_HASH {
                it = it + 1;
                h = (h + 1) % WL_HASH;
            }
            if h < WL_HASH {
                wl_h[h] = k + 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// ---- patterns, matched greedily and possessively ----

// The end of pattern node r matched at i, or WG_NONE.
@rec(256) fn wr_match(dep: u64, r: u64, i: u64) -> u64 {
    if dep == 0 || r >= WG_RE || i > MAX_SRC {
        return WG_NONE;
    }
    let k = gr_k[r];
    if k == GR_CLASS {
        let c = wl_src(i);
        if c < 256 && gc_has(gr_a[r], c) {
            return i + 1;
        }
        return WG_NONE;
    }
    if k == GR_LIT {
        let a = gr_a[r];
        let l = gr_b[r];
        if a > WG_POOL {
            return WG_NONE;
        }
        let j = 0;
        while j < l && j < WG_POOL fuel WG_POOL {
            let p = a + j;
            if p >= WG_POOL || wg_pool[p] != wl_src(i + j) {
                return WG_NONE;
            }
            j = j + 1;
        }
        if l > MAX_SRC {
            return WG_NONE;
        }
        return i + l;
    }
    if k == GR_SEQ {
        let x = gr_a[r];
        let at = i;
        let it = 0;
        while x != WG_NONE && it < WG_RE fuel WG_RE {
            it = it + 1;
            at = wr_match(dep - 1, x, at);
            if at == WG_NONE || x >= WG_RE {
                return WG_NONE;
            }
            x = gr_next[x];
        }
        return at;
    }
    if k == GR_ALT {
        let x = gr_a[r];
        let it = 0;
        while x != WG_NONE && it < WG_RE fuel WG_RE {
            it = it + 1;
            let e = wr_match(dep - 1, x, i);
            if e != WG_NONE {
                return e;
            }
            if x >= WG_RE {
                return WG_NONE;
            }
            x = gr_next[x];
        }
        return WG_NONE;
    }
    if k == GR_OPT {
        let e = wr_match(dep - 1, gr_a[r], i);
        if e == WG_NONE {
            return i;
        }
        return e;
    }
    // GR_STAR, GR_PLUS: as many as match, each taking a byte at least.
    let at = i;
    let n = 0;
    let it = 0;
    while it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        let e = wr_match(dep - 1, gr_a[r], at);
        if e == WG_NONE || e <= at {
            break;
        }
        at = e;
        n = n + 1;
    }
    if k == GR_PLUS && n == 0 {
        return WG_NONE;
    }
    return at;
}

// The newlines in src[s..e].
@total fn wl_lines(s: u64, e: u64) -> u64 {
    let n = 0;
    let i = s;
    while i < e && i < MAX_SRC fuel MAX_SRC {
        if src[i] == '\n' && n < MAX_SRC {
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

@total fn wl_push(k: u64, s: u64, e: u64, line: u64) -> u64 {
    let n = n_wt;
    if n >= WT_CAP {
        wl_fail(line);
    }
    wt_k[n] = k;
    wt_s[n] = s;
    wt_e[n] = e;
    wt_line[n] = line;
    wt_lit[n] = WG_NONE;
    if k < WT_LIT0 {
        wt_lit[n] = wl_word_at(s, e);
    }
    n_wt = n + 1;
    return 0;
}

// Lex src[0..len] into wt_*, ending with a WT_EOF token.
fn wl_lex() -> u64 {
    wl_init();
    n_wt = 0;
    let i = 0;
    let line = 1;
    let n = len;
    if n > MAX_SRC {
        wl_fail(0);
    }
    let it = 0;
    while it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        // Layout.
        let lt = 0;
        while lt < MAX_SRC && i < n fuel MAX_SRC {
            lt = lt + 1;
            let moved = 0;
            let z = 0;
            while z < n_gz && z < WG_LAYOUT fuel WG_LAYOUT {
                let e = wr_match(256, gz_re[z], i);
                if e != WG_NONE && e > i && e <= n {
                    line = wadd(line, wl_lines(i, e));
                    i = e;
                    moved = 1;
                    break;
                }
                z = z + 1;
            }
            if moved == 0 {
                break;
            }
        }
        if i >= n {
            wl_push(WT_EOF, n, n, line);
            return 0;
        }
        let best = 0;
        let bk = WG_NONE;
        let x = 0;
        while x < n_wx && x < WG_NAMES fuel WG_NAMES {
            let nm = wx_lex[x];
            if nm < WG_NAMES {
                let e = wr_match(256, gs_re[nm], i);
                if e != WG_NONE && e > i && e <= n && e - i > best {
                    best = e - i;
                    bk = nm;
                }
            }
            x = x + 1;
        }
        let c = wl_src(i);
        let k = 0;
        while k < n_gl && k < WG_LITS fuel WG_LITS {
            let l = gl_l[k];
            let a = gl_s[k];
            if gl_word[k] == 0 && l >= best && l > 0 && a < WG_POOL && wg_pool[a] == c {
                let j = 1;
                let same = 1;
                while j < l && j < 64 fuel 64 {
                    let p = a + j;
                    if p >= WG_POOL || wg_pool[p] != wl_src(i + j) {
                        same = 0;
                        break;
                    }
                    j = j + 1;
                }
                if same && l <= n - i {
                    best = l;
                    bk = WT_LIT0 + k;
                }
            }
            k = k + 1;
        }
        if best == 0 || best > n - i {
            wl_fail(line);
        }
        wl_push(bk, i, i + best, line);
        line = wadd(line, wl_lines(i, i + best));
        i = i + best;
    }
    wl_fail(line);
    return 0;
}

// Print the text of token t.
@total fn wl_put_tok(t: u64) -> u64 {
    if t >= WT_CAP {
        return 0;
    }
    put_src(wt_s[t], wt_e[t]);
    return 0;
}
