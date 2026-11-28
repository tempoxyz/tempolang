// Grammar-aware mutation of real tl sources for fuzz_tlc mutate (built
// before tests/fuzz_tlc.tl, whose tf_spawn, tf_keep and paths it uses).
//
//   fuzz_tlc mutate DIR SEED N TLC BASE [BASE ...]
//       Program i (SEED + i) is BASE[i % count] with 1 to 3 token edits:
//       a stray statement after a ';', '{' or '}' (a bare number, name,
//       call or expression), a token deleted, doubled, swapped with the
//       next or replaced (by another of the source's tokens, an edge
//       number or a keyword, attribute or punctuation), a run of up to 40
//       tokens deleted or copied elsewhere. A BASE ending in .files is a
//       build list (paths relative to src-tl/, joined with the 0x1c file
//       separator as scripts/build0.sh does); any other is one program.
//       TLC build0 must exit 0 or 1 within 60 s, never on a signal or
//       another status, and a rejection must say "tl0c: error N line L".
//       A failing program is kept as DIR/fail-SEED.tl. Prints the counts;
//       exits 1 on any failure.

const MT_TOKS = 262144;
const MT_EDITS = 4;

var mt_base: [u8; TG_PCAP];
var mt_bn: u64;
var mt_ts: [u64; MT_TOKS];
var mt_te: [u64; MT_TOKS];
var mt_tk: [u8; MT_TOKS];
@capacity(MT_TOKS, drop) var mt_nt: u64;     // full: the rest of the base is not tokenized

// Token kinds.
const MK_NAME = 0;
const MK_NUM = 1;
const MK_PUNCT = 2;
const MK_STR = 3;
const MK_ATTR = 4;

// Replacement and insertion texts, '|'-terminated; '~' stands for the
// 0x1c file separator. Items 0 to MT_STRAY - 1 are stray statements.
var mt_pool: [u8; 1024] = "1512;|0;|(1);|1 + 2;|x;|1512 == 0;|!0;|(0, 1);|[1];|\"s\";|'a';|-1;|;|{}|{ 1512; }|0 = 1;|return|return;|break;|continue;|let|let z = |fn|while|if|else|fuel|const|var|struct|enum|match|@total|@legacy;|@must|@run|@consensus|@bound(1)|@rec(1)|@pre(|@trusted(\"r\")|@range(|{|}|(|)|[|]|;|,|.|:|->|=|==|+|-|*|/|<<|>>|&&|!|0|18446744073709551615|18446744073709551616|340282366920938463463374607431768211457|0x|0xffffffffffffffffffffffffff|99999999999999999999999999999999|~|'|\"|'\\|u8|u64|u256|[u8; 0]|[u64; 18446744073709551615]|[u8; 4294967296]|_|\n|";
const MT_STRAY = 16;
// The first edge number and how many follow it.
const MT_EDGE = 59;
const MT_NEDGE = 7;
const MT_POOLN = 128;
var mt_ps: [u64; MT_POOLN];
var mt_pe: [u64; MT_POOLN];
@capacity(MT_POOLN, fatal) var mt_np: u64;

// Edits of the current program: before token at, drop skip tokens and
// emit the two texts (addr, len; len 0 for none).
var mt_at: [u64; MT_EDITS];
var mt_skip: [u64; MT_EDITS];
var mt_a1: [u64; MT_EDITS];
var mt_n1: [u64; MT_EDITS];
var mt_a2: [u64; MT_EDITS];
var mt_n2: [u64; MT_EDITS];
@capacity(MT_EDITS, fatal) var mt_ne: u64;

var mt_words: [u8; 128] = "mutated |rejected |compiled |timeouts |nomsg |fail |";
var mt_ws: [u64; 8];
var mt_we: [u64; 8];

fn mt_init() -> u64 {
    let i = 0;
    let st = 0;
    while mt_pool[i] != 0 fuel 1024 {
        if mt_pool[i] == '|' {
            if mt_np == MT_POOLN {
                exit(5);
            }
            mt_ps[mt_np] = st;
            mt_pe[mt_np] = i;
            mt_np = mt_np + 1;
            st = i + 1;
        } else if mt_pool[i] == '~' {
            mt_pool[i] = 28;
        }
        i = i + 1;
    }
    i = 0;
    st = 0;
    let k = 0;
    while mt_words[i] != 0 fuel 128 {
        if mt_words[i] == '|' {
            mt_ws[k] = st;
            mt_we[k] = i;
            k = k + 1;
            st = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn mt_say(m: u64, v: u64) -> u64 {
    let i = mt_ws[m];
    while i < mt_we[m] fuel 128 {
        put(mt_words[i]);
        i = i + 1;
    }
    put_num(v);
    put(' ');
    return 0;
}

var mt_dotfiles: [u8; 8] = ".files";
var mt_srcdir: [u8; 8] = "src-tl/";
var mt_path: [u8; 4096];

// 1 when the n bytes at p end with ".files".
fn mt_is_list(p: u64, n: u64) -> u64 {
    if n < 6 {
        return 0;
    }
    let i = 0;
    while i < 6 fuel 8 {
        if load8(p + n - 6 + i) != mt_dotfiles[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Append file p (NUL-terminated) to mt_base, then a newline and, when sep,
// the file separator.
fn mt_add_file(p: u64, sep: u64) -> u64 {
    if mt_bn + 4 >= TG_PCAP {
        exit(3);
    }
    let n = sys_read_file(p, bufaddr(mt_base) + mt_bn, TG_PCAP - mt_bn - 4);
    if n == U64_ALL {
        exit(2);
    }
    mt_bn = mt_bn + n;
    mt_base[mt_bn] = 10;
    mt_bn = mt_bn + 1;
    if sep {
        mt_base[mt_bn] = 28;
        mt_bn = mt_bn + 1;
    }
    return 0;
}

// Load BASE p (n bytes): a .tl program or a .files build list.
fn mt_load(p: u64, n: u64) -> u64 {
    mt_bn = 0;
    if mt_is_list(p, n) == 0 {
        mt_add_file(p, 0);
        return 0;
    }
    let lst = arena_alloc(65536);
    let ln = sys_read_file(p, lst, 65536);
    if ln == U64_ALL {
        exit(2);
    }
    let i = 0;
    while i < ln fuel 65536 {
        let k = 0;
        while k < 7 fuel 8 {
            mt_path[k] = mt_srcdir[k];
            k = k + 1;
        }
        while i < ln && load8(lst + i) != 10 && k < 4095 fuel 65536 {
            mt_path[k] = load8(lst + i);
            k = k + 1;
            i = i + 1;
        }
        i = i + 1;
        if k > 7 {
            mt_path[k] = 0;
            mt_add_file(bufaddr(mt_path), 1);
        }
    }
    return 0;
}

fn mt_isname(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

fn mt_pair(c: u64, d: u64) -> u64 {
    if d == '=' && (c == '=' || c == '!' || c == '<' || c == '>') {
        return 1;
    }
    if (c == '&' && d == '&') || (c == '|' && d == '|') || (c == '<' && d == '<') || (c == '>' && d == '>') {
        return 1;
    }
    return (c == '-' && d == '>') || (c == ':' && d == ':');
}

// Split mt_base into tokens (comments and white space between them).
fn mt_tokens() -> u64 {
    mt_nt = 0;
    let i = 0;
    while i < mt_bn && mt_nt < MT_TOKS fuel TG_PCAP {
        let c = mt_base[i];
        let s = i;
        let k = MK_PUNCT;
        if c == ' ' || c == 9 || c == 10 || c == 13 {
            i = i + 1;
            continue;
        }
        if c == '/' && i + 1 < mt_bn && mt_base[i + 1] == '/' {
            while i < mt_bn && mt_base[i] != 10 fuel TG_PCAP {
                i = i + 1;
            }
            continue;
        }
        if c == '"' || c == 39 {
            k = MK_STR;
            i = i + 1;
            while i < mt_bn && mt_base[i] != c && mt_base[i] != 10 fuel TG_PCAP {
                if mt_base[i] == 92 {
                    i = i + 1;
                }
                i = i + 1;
            }
            i = i + 1;
        } else if c == '@' || mt_isname(c) {
            k = MK_NAME;
            if c == '@' {
                k = MK_ATTR;
            } else if c >= '0' && c <= '9' {
                k = MK_NUM;
            }
            i = i + 1;
            while i < mt_bn && mt_isname(mt_base[i]) fuel TG_PCAP {
                i = i + 1;
            }
        } else {
            i = i + 1;
            if i < mt_bn && mt_pair(c, mt_base[i]) {
                i = i + 1;
            }
        }
        if i > mt_bn {
            i = mt_bn;
        }
        mt_ts[mt_nt] = s;
        mt_te[mt_nt] = i;
        mt_tk[mt_nt] = k;
        mt_nt = mt_nt + 1;
    }
    return 0;
}

fn mt_edit(at: u64, skip: u64) -> u64 {
    let e = mt_ne;
    if e == MT_EDITS {
        exit(5);
    }
    mt_at[e] = at;
    mt_skip[e] = skip;
    mt_n1[e] = 0;
    mt_n2[e] = 0;
    mt_ne = e + 1;
    return e;
}

// Edit e's first (which 1) or second text: token t of the source.
fn mt_tok_text(e: u64, which: u64, t: u64) -> u64 {
    let a = bufaddr(mt_base) + mt_ts[t];
    let n = mt_te[t] - mt_ts[t];
    if which == 1 {
        mt_a1[e] = a;
        mt_n1[e] = n;
    } else {
        mt_a2[e] = a;
        mt_n2[e] = n;
    }
    return 0;
}

// Edit e's first or second text: pool item j.
fn mt_pool_text(e: u64, which: u64, j: u64) -> u64 {
    let a = bufaddr(mt_pool) + mt_ps[j];
    let n = mt_pe[j] - mt_ps[j];
    if which == 1 {
        mt_a1[e] = a;
        mt_n1[e] = n;
    } else {
        mt_a2[e] = a;
        mt_n2[e] = n;
    }
    return 0;
}

// The first token at or after t of kind k (t when none is near).
fn mt_find_kind(t: u64, k: u64) -> u64 {
    let i = t;
    while i < mt_nt && i < t + 4096 fuel MT_TOKS {
        if mt_tk[i] == k {
            return i;
        }
        i = i + 1;
    }
    return t;
}

// The token after the first ';', '{' or '}' at or after t (t when none is
// near).
fn mt_find_stmt(t: u64) -> u64 {
    let i = t;
    while i + 1 < mt_nt && i < t + 4096 fuel MT_TOKS {
        if mt_tk[i] == MK_PUNCT && mt_te[i] == mt_ts[i] + 1 {
            let c = mt_base[mt_ts[i]];
            if c == ';' || c == '{' || c == '}' {
                return i + 1;
            }
        }
        i = i + 1;
    }
    return t;
}

// One random edit.
fn mt_pick() -> u64 {
    let t = tg_below(mt_nt);
    let kind = tg_below(12);
    if kind <= 2 {
        // A stray statement: one of the pool's, or a name or number of the
        // source followed by ';' or by "(1);".
        let e = mt_edit(mt_find_stmt(t), 0);
        let v = tg_below(4);
        if v <= 1 {
            mt_pool_text(e, 1, tg_below(MT_STRAY));
        } else {
            mt_tok_text(e, 1, mt_find_kind(tg_below(mt_nt), tg_below(2)));
            if v == 3 {
                mt_pool_text(e, 2, 2);
            } else {
                mt_pool_text(e, 2, 12);
            }
        }
    } else if kind == 3 {
        mt_edit(t, 1);
    } else if kind == 4 {
        let e = mt_edit(t, 0);
        mt_tok_text(e, 1, t);
    } else if kind == 5 && t + 1 < mt_nt {
        let e = mt_edit(t, 2);
        mt_tok_text(e, 1, t + 1);
        mt_tok_text(e, 2, t);
    } else if kind == 6 {
        let e = mt_edit(t, 1);
        let o = tg_below(mt_nt);
        if tg_ch(1, 2) {
            o = mt_find_kind(o, mt_tk[t]);
        }
        mt_tok_text(e, 1, o);
    } else if kind == 7 {
        let e = mt_edit(mt_find_kind(t, MK_NUM), 1);
        mt_pool_text(e, 1, MT_EDGE + tg_below(MT_NEDGE));
    } else if kind == 8 {
        let e = mt_edit(t, tg_below(2));
        mt_pool_text(e, 1, tg_below(mt_np));
    } else if kind == 9 {
        let w = tg_below(40) + 1;
        if t + w > mt_nt {
            w = mt_nt - t;
        }
        mt_edit(t, w);
    } else {
        let s = tg_below(mt_nt);
        let w = tg_below(40);
        if s + w >= mt_nt {
            w = mt_nt - s - 1;
        }
        let e = mt_edit(t, 0);
        mt_a1[e] = bufaddr(mt_base) + mt_ts[s];
        mt_n1[e] = mt_te[s + w] - mt_ts[s];
    }
    return 0;
}

// Append n bytes at a to tg_p (dropped past its capacity).
fn mt_raw(a: u64, n: u64) -> u64 {
    if tg_pn + n + 2 >= TG_PCAP {
        return 0;
    }
    let i = 0;
    while i < n fuel TG_PCAP {
        tg_p[tg_pn + i] = load8(a + i);
        i = i + 1;
    }
    tg_pn = tg_pn + n;
    return 0;
}

var mt_sp: [u8; 8] = " ";

// tg_p: mt_base with mt_pick's edits, each inserted text set off by spaces.
fn mt_build() -> u64 {
    mt_ne = 0;
    let edits = tg_below(3) + 1;
    while mt_ne < edits fuel MT_EDITS {
        mt_pick();
    }
    tg_pn = 0;
    let pos = 0;
    let t = 0;
    let drop = 0;
    while t <= mt_nt fuel TG_PCAP {
        let st = mt_bn;
        if t < mt_nt {
            st = mt_ts[t];
        }
        if drop == 0 {
            mt_raw(bufaddr(mt_base) + pos, st - pos);
        }
        let e = 0;
        while e < mt_ne fuel MT_EDITS {
            if mt_at[e] == t {
                if mt_n1[e] != 0 {
                    mt_raw(bufaddr(mt_sp), 1);
                    mt_raw(mt_a1[e], mt_n1[e]);
                    mt_raw(bufaddr(mt_sp), 1);
                }
                if mt_n2[e] != 0 {
                    mt_raw(mt_a2[e], mt_n2[e]);
                    mt_raw(bufaddr(mt_sp), 1);
                }
                if mt_skip[e] > drop {
                    drop = mt_skip[e];
                }
            }
            e = e + 1;
        }
        if t == mt_nt {
            break;
        }
        if drop > 0 {
            drop = drop - 1;
        } else {
            mt_raw(bufaddr(mt_base) + mt_ts[t], mt_te[t] - mt_ts[t]);
        }
        pos = mt_te[t];
        t = t + 1;
    }
    return 0;
}

var mt_errpfx: [u8; 16] = "tl0c: error ";

// 1 when DIR/p.err starts "tl0c: error " and a digit.
fn mt_has_msg() -> u64 {
    let b = tf_got;
    let n = sys_read_file(tf_perr, b, TF_CAP);
    if n == U64_ALL || n < 13 {
        return 0;
    }
    let i = 0;
    while i < 12 fuel 16 {
        if load8(b + i) != mt_errpfx[i] {
            return 0;
        }
        i = i + 1;
    }
    return load8(b + 12) >= '0' && load8(b + 12) <= '9';
}

fn mt_run() -> u64 {
    mt_init();
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    tf_paths();
    let tlc = sys_argv(5);
    let nb = argc() - 6;
    let progs = 0;
    let rejected = 0;
    let compiled = 0;
    let timeouts = 0;
    let nomsg = 0;
    let loaded = U64_ALL;
    let i = 0;
    while i < n fuel 100000000 {
        let b = i % nb;
        if b != loaded {
            let p = sys_argv(6 + b);
            mt_load(p, sys_n);
            mt_tokens();
            loaded = b;
        }
        tg_rs = seed + i;
        mt_build();
        if sys_write_file(tf_ptl, bufaddr(tg_p), tg_pn) != 0 {
            exit(4);
        }
        progs = progs + 1;
        let av = tf_av2(tlc, bufaddr(tf_build0));
        let st = tf_spawn(av, tf_ptl, tf_bin[0], tf_perr, 60);
        if st == 1 {
            rejected = rejected + 1;
            if mt_has_msg() == 0 {
                nomsg = nomsg + 1;
                tf_keep(seed + i, M_NOMSG, st);
            }
        } else if st == 0 {
            compiled = compiled + 1;
        } else if tf_sig == 1 && st == 142 {
            timeouts = timeouts + 1;
            tf_keep(seed + i, M_TIMEOUTS, st);
        } else {
            tf_keep(seed + i, M_CSTATUS, st);
        }
        i = i + 1;
    }
    mt_say(0, progs);
    mt_say(1, rejected);
    mt_say(2, compiled);
    mt_say(3, timeouts);
    mt_say(4, nomsg);
    mt_say(5, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

// ---- fuzz_tlc t0lim DIR TLC: tl0c past each fixed table ----
//
// Programs past tl0c's tables (functions, globals, structs, locals: the
// safety checker's unit log, which build0 fills before gen's locals,
// tokens, string bytes, files, enums, and remainder chains whose code
// passes ASM_CAP, about 11 bytes of code a token so 16 MiB fits under
// MAX_TOK): TLC build0 exits 1 with the error naming the table (lex.tl's
// fail_lim, x86.tl's asm_full), never a signal, another status or a bare
// number. Prints "fail 0 T STATUS" per program (fail 1 when it failed).

const ML_CAP = 4194304;
var ml_p: [u8; ML_CAP];
@capacity(ML_CAP, drop) var ml_n: u64;      // full: further bytes are dropped
var ml_txt: [u8; 1024] = "fn f~() -> u64 { return 0; }\n|var v~: u64;\n|struct S~ { a: u64 }\n|let a~ = 0;\n|+1|\n^|var s~: [u8; 65536] = \"|enum E~ { A, }\n| % 7|fn main() -> u64 {\nlet i = 0;\nlet a = 0|;\nreturn 0; }\n|fn main() -> u64 { return 0; }\n|@legacy;\n|\";\n|functions than|globals than|structs than|unit log entries than|tokens than|string bytes than|files than|enums than|generated code past|";
var ml_s: [u64; 32];
var ml_e: [u64; 32];

fn ml_put(c: u64) -> u64 {
    if ml_n < ML_CAP {
        if c == '^' {
            c = 28;
        }
        ml_p[ml_n] = c;
        ml_n = ml_n + 1;
    }
    return 0;
}

fn ml_num(v: u64) -> u64 {
    if v >= 10 {
        ml_num(v / 10);
    }
    ml_put('0' + v % 10);
    return 0;
}

// Item k of ml_txt, its '~' spelled as the number v.
fn ml_item(k: u64, v: u64) -> u64 {
    let i = ml_s[k];
    while i < ml_e[k] fuel 1024 {
        if ml_txt[i] == '~' {
            ml_num(v);
        } else {
            ml_put(ml_txt[i]);
        }
        i = i + 1;
    }
    return 0;
}

fn ml_rep(k: u64, n: u64) -> u64 {
    let v = 0;
    while v < n fuel ML_CAP {
        ml_item(k, v);
        v = v + 1;
    }
    return 0;
}

// Program t: past the table ml_txt's item 14 + t names.
fn ml_prog(t: u64) -> u64 {
    ml_n = 0;
    if t == 3 || t == 4 || t == 8 {
        ml_item(9, 0);
        if t == 3 {
            ml_put(';');
            ml_rep(3, 65537);
            ml_put('0');
        } else if t == 4 {
            ml_rep(4, 1100000);
        } else {
            ml_put(';');
            let s = 0;
            while s < 14000 fuel 14000 {
                ml_put('a');
                ml_put('=');
                ml_put('a');
                ml_rep(8, 64);
                ml_put(';');
                ml_put(10);
                s = s + 1;
            }
            ml_put('0');
        }
        ml_item(10, 0);
    } else {
        if t == 0 {
            ml_rep(0, 65537);
        } else if t == 1 {
            ml_rep(1, 65537);
        } else if t == 2 {
            ml_rep(2, 65537);
        } else if t == 5 {
            let v = 0;
            while v < 17 fuel 17 {
                ml_item(6, v);
                let j = 0;
                while j < 65000 fuel 65536 {
                    ml_put('x');
                    j = j + 1;
                }
                ml_item(13, 0);
                v = v + 1;
            }
        } else if t == 6 {
            ml_item(11, 0);
            ml_rep(5, 65537);
        } else {
            ml_rep(7, 4097);
        }
        if t != 6 {
            ml_item(11, 0);
        }
    }
    ml_item(12, 0);
    return 0;
}

// 1 when the n bytes at b hold ml_txt's item k.
fn ml_has(b: u64, n: u64, k: u64) -> u64 {
    let w = ml_e[k] - ml_s[k];
    let i = 0;
    while i + w <= n fuel TF_CAP {
        let j = 0;
        while j < w && load8(b + i + j) == ml_txt[ml_s[k] + j] fuel 64 {
            j = j + 1;
        }
        if j == w {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn ml_run() -> u64 {
    mt_init();
    let i = 0;
    let k = 0;
    let st = 0;
    while ml_txt[i] != 0 fuel 1024 {
        if ml_txt[i] == '|' {
            ml_s[k] = st;
            ml_e[k] = i;
            k = k + 1;
            st = i + 1;
        }
        i = i + 1;
    }
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    tf_paths();
    let tlc = sys_argv(3);
    let t = 0;
    let bad = 0;
    while t < 9 fuel 9 {
        ml_prog(t);
        if sys_write_file(tf_ptl, bufaddr(ml_p), ml_n) != 0 {
            exit(4);
        }
        let av = tf_av2(tlc, bufaddr(tf_build0));
        let s = tf_spawn(av, tf_ptl, tf_bin[0], tf_perr, 120);
        let n = sys_read_file(tf_perr, tf_got, TF_CAP);
        let ok = s == 1 && tf_sig == 0 && n != U64_ALL && ml_has(tf_got, n, 14 + t);
        mt_say(5, ok == 0);
        put_num(t);
        put(' ');
        put_num(s);
        put(10);
        bad = bad + (ok == 0);
        t = t + 1;
    }
    flush();
    return bad != 0;
}
@legacy;
