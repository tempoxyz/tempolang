// tl0c lexer: a port of src/tl0/lex.rs (stage0's lexer) in tl0. Built
// after rt.tl (src, len, read_all), x86.tl and elf.tl; see
// src-tl/tl0c/main.tl for the whole compiler.
//
// Tokens go into fixed tables: kind, value, length (strings) and line.
// An identifier's value is its symbol: identifiers are interned into
// sym_pool through an open-addressing hash table, so every later name
// lookup is an index into a per-symbol table. The keywords and intrinsic
// names are interned first, in kw_text order, so their symbols are the
// constants S_*. A number's value is the number, a string's value its start
// in str_pool (escapes decoded), a punctuator's value its index P_* in
// stage0's PUNCT list.

const TK_IDENT = 1;
const TK_NUM = 2;
const TK_STR = 3;
const TK_P = 4;
const TK_EOF = 5;

// stage0's PUNCT, in order (two-byte operators first).
const P_ARROW = 0;
const P_EQEQ = 1;
const P_NE = 2;
const P_LE = 3;
const P_GE = 4;
const P_SHL = 5;
const P_SHR = 6;
const P_ANDAND = 7;
const P_OROR = 8;
const P_LP = 9;
const P_RP = 10;
const P_LB = 11;
const P_RB = 12;
const P_LS = 13;
const P_RS = 14;
const P_SEMI = 15;
const P_COLON = 16;
const P_COMMA = 17;
const P_DOT = 18;
const P_PLUS = 19;
const P_MINUS = 20;
const P_STAR = 21;
const P_SLASH = 22;
const P_PCT = 23;
const P_AMP = 24;
const P_PIPE = 25;
const P_CARET = 26;
const P_BANG = 27;
const P_LT = 28;
const P_GT = 29;
const P_EQ = 30;
// "@" starts a fn attribute (tl0c/safety.tl).
const P_AT = 31;
const P_NONE = 99;

// Symbols of kw_text's words: the keywords (S_CONST..S_CONTINUE), the type
// names, main and the intrinsics (S_EXIT..S_STORE64_NT).
const S_CONST = 0;
const S_STRUCT = 1;
const S_VAR = 2;
const S_FN = 3;
const S_LET = 4;
const S_IF = 5;
const S_ELSE = 6;
const S_WHILE = 7;
const S_FUEL = 8;
const S_RETURN = 9;
const S_BREAK = 10;
const S_CONTINUE = 11;
const S_U64 = 12;
const S_U8 = 13;
const S_MAIN = 14;
const S_EXIT = 15;
const S_READ = 16;
const S_WRITE = 17;
const S_WADD = 18;
const S_WSUB = 19;
const S_WMUL = 20;
const S_SAR = 21;
const S_SLT = 22;
const S_NEG = 23;
const S_ARENA = 24;
const S_MMAP = 25;
const S_LOAD64 = 26;
const S_LOAD8 = 27;
const S_STORE64 = 28;
const S_STORE8 = 29;
const S_ARGC = 30;
const S_ARGV = 31;
const S_MPROTECT = 32;
const S_CALL2 = 33;
const S_SYSCALL6 = 34;
const S_BUFADDR = 35;
// Intrinsics added after the seed (S_ARENA_RESERVE..S_NW_LAST): a program's
// function may not take their names (error 19, like every intrinsic).
const S_ARENA_RESERVE = 36;
const S_MULHI = 37;
const S_ADC = 38;
const S_SBB = 39;
const S_CARRY = 40;
const S_ROTL = 41;
const S_ROTR = 42;
const S_NOT = 43;
const S_BSWAP = 44;       // bswap(x): x's eight bytes in reverse order
const S_PREFETCH = 45;    // prefetch(a): asks for a's cache line, never faults; 0
const S_CALLDEPTH = 46;   // calldepth(): the call depth the prologues keep in r10
// The wide memory forms (gen.tl t0_vop): n a number or const, 16 <= n <= 256,
// moved and compared in 32-byte ymm chunks (16-byte xmm below 32 bytes).
const S_VCOPY = 47;       // vcopy(d, s, n): n bytes s -> d, all read before any written; 0
const S_VZERO = 48;       // vzero(d, n): n zero bytes at d; 0
const S_VISZERO = 49;     // viszero(a, n): 1 when the n bytes at a are all zero, else 0
const S_VEQ = 50;         // veq(a, b, n): 1 when the n bytes at a equal those at b, else 0
// Shared-memory forms (docs/ARCHITECTURE.md, tl0): one instruction or a
// short fixed sequence each, inline.
const S_MFENCE = 51;      // mfence(): a full fence (no later load passes an earlier store); 0
const S_PAUSE = 52;       // pause(): one spin-wait hint; 0
const S_RDTSC = 53;       // rdtsc(): lfence; rdtsc: the time-stamp counter
const S_LOAD32 = 54;      // load32(a): the 4 bytes at a, little-endian
const S_STORE32 = 55;     // store32(a, v): v (below 2^32, else a trap) into the 4 bytes at a; v
const S_SFENCE = 56;      // sfence(): earlier stores (non-temporal ones too) before later ones; 0
const S_STORE64_NT = 57;  // store64_nt(a, v): v into the 8 bytes at a past the caches (movnti); v
const S_NW_LAST = S_STORE64_NT;

const MAX_TOK = 2097152;
const SYM_CAP = 131072;
const SYM_HCAP = 262144;
const POOL_CAP = 1048576;
const STR_CAP = 1048576;
const T0_U64_MAX = 18446744073709551615;

var tok_kind: [u8; MAX_TOK];
var tok_val: [u64; MAX_TOK];
var tok_len: [u64; MAX_TOK];
var tok_line: [u64; MAX_TOK];
@capacity(MAX_TOK, fatal) var t0_n_tok: u64;

var sym_slot: [u64; SYM_HCAP];
var sym_start: [u64; SYM_CAP];
var sym_len: [u64; SYM_CAP];
var sym_pool: [u8; POOL_CAP];
@capacity(POOL_CAP, fatal) var n_pool: u64;
@capacity(SYM_CAP, fatal) var n_sym: u64;

var str_pool: [u8; STR_CAP];
@capacity(STR_CAP, fatal) var n_str: u64;

var kw_text: [u8; 512] = "const struct var fn let if else while fuel return break continue u64 u8 main exit read write wadd wsub wmul sar slt neg arena_alloc mmap load64 load8 store64 store8 argc argv mprotect call2 syscall6 bufaddr arena_reserve mulhi adc sbb carry rotl rotr not bswap prefetch calldepth vcopy vzero viszero veq mfence pause rdtsc load32 store32 sfence store64_nt ";

// ---- errors ----
// A compile error writes "tl0c: error <code> line <line>" to stderr and
// exits 1 (stage0 exits 1 with its message; the codes name the check).

var err_buf: [u8; 128];
var err_head: [u8; 16] = "tl0c: error ";
var err_line: [u8; 8] = " line ";
var n_err: u64;

@total fn err_put(c: u64) -> u64 {
    if n_err < 128 && c < 256 {
        err_buf[n_err] = c;
        n_err = n_err + 1;
    }
    return 0;
}

// The digits of v, most significant first, ending at err_dig[19] (err_num).
var err_dig: [u8; 20];

@total fn err_num(v: u64) -> u64 {
    let n = 0;
    let x = v;
    while n < 20 && (n == 0 || x != 0) fuel 20 {
        err_dig[19 - n] = x % 10;
        x = x / 10;
        n = n + 1;
    }
    let k = 0;
    if n <= 20 {
        k = 20 - n;
    }
    while k < 20 fuel 20 {
        err_put('0' + err_dig[k]);
        k = k + 1;
    }
    return 0;
}

@total fn err_flush() -> u64 {
    write(2, err_buf, 0, n_err);
    return 0;
}

@total fn fail_at(code: u64, line: u64) -> u64 {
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
    err_put('\n');
    err_flush();
    rt_fatal(1);
    return 0;
}

// What each of tl0c's fixed tables holds, '|'-terminated, for fail_lim.
var lim_txt: [u8; 512] = "tokens|names|string bytes|files|types|structs|struct fields|functions|initialized data bytes|globals|locals in a function|loops in a function|code bytes|enums|enum variants|enum-typed places|safety checker entries|safety checker log entries|call arguments in the safety checker|product units|unit uses|unit log entries|session transitions or uses|session snapshot entries or loops|";

// A program past one of tl0c's fixed tables (k: lim_txt's item): error
// 45 naming it, "tl0c: error 45 line L: more T than tl0c holds".
@total fn fail_lim(k: u64, line: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        err_put(err_head[i]);
        i = i + 1;
    }
    err_num(45);
    i = 0;
    while i < 6 fuel 6 {
        err_put(err_line[i]);
        i = i + 1;
    }
    err_num(line);
    err_put(':');
    err_put(' ');
    err_put('m');
    err_put('o');
    err_put('r');
    err_put('e');
    err_put(' ');
    i = 0;
    let n = 0;
    while i < 512 && lim_txt[i] != 0 && n < k fuel 512 {
        if lim_txt[i] == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 512 && lim_txt[i] != '|' && lim_txt[i] != 0 fuel 512 {
        err_put(lim_txt[i]);
        i = i + 1;
    }
    i = 0;
    while i < 32 && lim_tail[i] != 0 fuel 32 {
        err_put(lim_tail[i]);
        i = i + 1;
    }
    err_flush();
    rt_fatal(1);
    return 0;
}

var lim_tail: [u8; 32] = " than tl0c holds\n";

// ---- symbols ----

// Byte i of the source (which 0), of kw_text (which 1) or of en_nbuf (2).
@total fn lx_byte(which: u64, i: u64) -> u64 {
    if which == 0 {
        if i >= MAX_SRC {
            fail_at(1, 0);
        }
        return src[i];
    }
    if which == 2 {
        if i >= 512 {
            fail_at(1, 0);
        }
        return en_nbuf[i];          // a name tl0c/enum.tl spells (E.V)
    }
    if i >= 512 {
        fail_at(1, 0);
    }
    return kw_text[i];
}

// The symbol of the bytes s..e (of the source, kw_text or en_nbuf), interned.
fn sym_intern(which: u64, s: u64, e: u64) -> u64 {
    // All three texts lie within MAX_SRC bytes (lx_byte).
    if s > e || e > MAX_SRC {
        fail_at(1, 0);
    }
    let h = 14695981039346656037;
    let i = s;
    while i < e fuel MAX_SRC {
        h = wmul(h ^ lx_byte(which, i), 1099511628211);
        i = i + 1;
    }
    let n = e - s;
    let idx = h & (SYM_HCAP - 1);
    // At most SYM_CAP slots are taken, so a free one is in reach.
    let probe = 0;
    while probe < SYM_HCAP && sym_slot[idx] != 0 fuel SYM_HCAP {
        probe = probe + 1;
        let sl = sym_slot[idx];
        if sl == 0 || sl > SYM_CAP {
            fail_at(1, 0);
        }
        let y = sl - 1;
        if sym_len[y] == n {
            let st = sym_start[y];
            if st > POOL_CAP {
                fail_at(1, 0);
            }
            let k = 0;
            let same = 1;
            while k < n fuel MAX_SRC {
                let q = st + k;
                if q >= POOL_CAP {
                    fail_at(1, 0);
                }
                if sym_pool[q] != lx_byte(which, s + k) {
                    same = 0;
                    break;
                }
                k = k + 1;
            }
            if same {
                return y;
            }
        }
        idx = (idx + 1) & (SYM_HCAP - 1);
    }
    if probe >= SYM_HCAP {
        fail_at(1, 0);
    }
    if n_sym == SYM_CAP || n_pool + n > POOL_CAP {
        fail_lim(1, 0);
    }
    if idx >= SYM_HCAP {
        fail_at(1, 0);
    }
    let y = n_sym;
    sym_start[y] = n_pool;
    sym_len[y] = n;
    sym_slot[idx] = y + 1;
    n_sym = y + 1;
    i = 0;
    if n > MAX_SRC {
        fail_at(1, 0);
    }
    while i < n fuel MAX_SRC {
        let b = lx_byte(which, s + i);
        if n_pool >= POOL_CAP {
            fail_at(1, 0);
        }
        sym_pool[n_pool] = b;
        n_pool = n_pool + 1;
        i = i + 1;
    }
    return y;
}

// Intern kw_text's words, so the S_* constants are their symbols.
@total fn lx_init() -> u64 {
    let i = 0;
    // Each word takes a byte at least, so w <= i.
    let w = 0;
    while w < 512 && i < 512 && kw_text[i] != 0 fuel 512 {
        w = w + 1;
        let s = i;
        while i < 512 && kw_text[i] != ' ' fuel 512 {
            i = i + 1;
        }
        sym_intern(1, s, i);
        i = i + 1;
    }
    return 0;
}

// ---- the lexer ----

@total fn t0_is_alpha(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

@total fn t0_is_digit(c: u64) -> u64 {
    return c >= '0' && c <= '9';
}

@total fn t0_is_word(c: u64) -> u64 {
    return t0_is_alpha(c) || t0_is_digit(c) || c == '_';
}

// The source byte at i, or 256 past the end (Rust's b.get(i) == None).
@total fn lx_get(i: u64) -> u64 {
    if i < len {
        if i >= MAX_SRC {
            fail_at(1, 0);
        }
        return src[i];
    }
    return 256;
}

@total fn lx_escape(c: u64, line: u64) -> u64 {
    if c == 'n' {
        return 10;
    }
    if c == 't' {
        return 9;
    }
    if c == 'r' {
        return 13;
    }
    if c == '0' {
        return 0;
    }
    if c == '\\' || c == '\'' || c == '"' {
        return c;
    }
    fail_at(3, line);
    return 0;
}

fn lx_push(kind: u64, val: u64, n: u64, line: u64) -> u64 {
    if t0_n_tok == MAX_TOK {
        fail_lim(0, line);
    }
    tok_kind[t0_n_tok] = kind;
    tok_val[t0_n_tok] = val;
    tok_len[t0_n_tok] = n;
    tok_line[t0_n_tok] = line;
    t0_n_tok = t0_n_tok + 1;
    return 0;
}

@total fn str_push(c: u64, line: u64) -> u64 {
    if n_str == STR_CAP {
        fail_lim(2, line);
    }
    if c > 255 {
        fail_at(1, 0);
    }
    str_pool[n_str] = c;
    n_str = n_str + 1;
    return 0;
}

// A digit's value in base, or P_NONE.
@total fn lx_digit(c: u64, base: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if base == 16 && c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if base == 16 && c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return P_NONE;
}

// The number src[s..e]: underscores dropped, then 0x hex or decimal, as
// stage0 parses it (an overflow or a stray letter is an error).
fn lx_number(s: u64, e: u64, line: u64) -> u64 {
    // A token of src.
    if s > e || e > MAX_SRC {
        fail_at(1, 0);
    }
    let p0 = e;
    let p1 = e;
    let i = s;
    while i < e fuel MAX_SRC {
        if src[i] != '_' {
            if p0 == e {
                p0 = i;
            } else {
                p1 = i;
                break;
            }
        }
        i = i + 1;
    }
    let base = 10;
    let j = s;
    if p1 < e {
        if p0 >= MAX_SRC || p1 >= MAX_SRC {
            // p0 < p1 once p1 is set.
            fail_at(1, 0);
        }
        if src[p0] == '0' && src[p1] == 'x' {
            base = 16;
            j = p1 + 1;
        }
    }
    let v = 0;
    let nd = 0;
    while j < e fuel MAX_SRC {
        let c = src[j];
        if c != '_' {
            let d = lx_digit(c, base);
            if d == P_NONE {
                fail_at(2, line);
            }
            // v * base + d past the u64 range is 2, checked as two steps.
            if v > T0_U64_MAX / base {
                fail_at(2, line);
            }
            let m = v * base;
            if m > T0_U64_MAX - d {
                fail_at(2, line);
            }
            v = m + d;
            if nd >= MAX_SRC {
                fail_at(1, 0);
            }
            nd = nd + 1;
        }
        j = j + 1;
    }
    if nd == 0 {
        fail_at(2, line);
    }
    return v;
}

@total fn lx_punct2(c: u64, d: u64) -> u64 {
    if c == '-' && d == '>' {
        return P_ARROW;
    }
    if c == '=' && d == '=' {
        return P_EQEQ;
    }
    if c == '!' && d == '=' {
        return P_NE;
    }
    if c == '<' && d == '=' {
        return P_LE;
    }
    if c == '>' && d == '=' {
        return P_GE;
    }
    if c == '<' && d == '<' {
        return P_SHL;
    }
    if c == '>' && d == '>' {
        return P_SHR;
    }
    if c == '&' && d == '&' {
        return P_ANDAND;
    }
    if c == '|' && d == '|' {
        return P_OROR;
    }
    return P_NONE;
}

@total fn lx_punct1(c: u64) -> u64 {
    if c == '(' {
        return P_LP;
    }
    if c == ')' {
        return P_RP;
    }
    if c == '{' {
        return P_LB;
    }
    if c == '}' {
        return P_RB;
    }
    if c == '[' {
        return P_LS;
    }
    if c == ']' {
        return P_RS;
    }
    if c == ';' {
        return P_SEMI;
    }
    if c == ':' {
        return P_COLON;
    }
    if c == ',' {
        return P_COMMA;
    }
    if c == '.' {
        return P_DOT;
    }
    if c == '+' {
        return P_PLUS;
    }
    if c == '-' {
        return P_MINUS;
    }
    if c == '*' {
        return P_STAR;
    }
    if c == '/' {
        return P_SLASH;
    }
    if c == '%' {
        return P_PCT;
    }
    if c == '&' {
        return P_AMP;
    }
    if c == '|' {
        return P_PIPE;
    }
    if c == '^' {
        return P_CARET;
    }
    if c == '!' {
        return P_BANG;
    }
    if c == '<' {
        return P_LT;
    }
    if c == '>' {
        return P_GT;
    }
    if c == '=' {
        return P_EQ;
    }
    if c == '@' {
        return P_AT;
    }
    return P_NONE;
}

// Lex src[0..len] into the token table, ending with TK_EOF.
fn t0_lex() -> u64 {
    let i = 0;
    let line = 1;
    // src holds the source.
    let n = len;
    if n > MAX_SRC {
        fail_at(1, 0);
    }
    // Each token takes a byte, and lx_push stops at MAX_TOK tokens.
    let it = 0;
    while it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        // Each step takes a byte at least, so w stays below n.
        let w = 0;
        while w < MAX_SRC && i < n fuel MAX_SRC {
            w = w + 1;
            let c = src[i];
            if c == '\n' {
                if line > MAX_SRC {
                    fail_at(1, 0);
                }
                line = line + 1;
                i = i + 1;
            } else if c == ' ' || c == '\t' || c == '\r' {
                i = i + 1;
            } else if c == 28 {
                // A file separator (tl0c/scope.tl): the next token starts
                // a file.
                scope_file_break();
                i = i + 1;
            } else if c == '/' && lx_get(i + 1) == '/' {
                while i < n && src[i] != '\n' fuel MAX_SRC {
                    i = i + 1;
                }
            } else {
                break;
            }
        }
        if i >= n {
            lx_push(TK_EOF, 0, 0, line);
            return 0;
        }
        let c = src[i];
        let start = i;
        if t0_is_alpha(c) || c == '_' {
            while i < n && t0_is_word(src[i]) fuel MAX_SRC {
                i = i + 1;
            }
            lx_push(TK_IDENT, sym_intern(0, start, i), 0, line);
        } else if t0_is_digit(c) {
            while i < n && t0_is_word(src[i]) fuel MAX_SRC {
                i = i + 1;
            }
            // tok_len of a number: its source offset + 1 (@budget prints
            // numbers as written, tl0c/effects.tl)
            lx_push(TK_NUM, lx_number(start, i, line), start + 1, line);
        } else if c == '\'' {
            let b1 = lx_get(i + 1);
            let b2 = lx_get(i + 2);
            let b3 = lx_get(i + 3);
            if b1 == '\\' && b2 != 256 && b3 == '\'' {
                lx_push(TK_NUM, lx_escape(b2, line), 0, line);
                i = i + 4;
            } else if b1 != 256 && b2 == '\'' {
                lx_push(TK_NUM, b1, 0, line);
                i = i + 3;
                // a newline written as itself ends a line too
                if b1 == '\n' {
                    if line > MAX_SRC {
                        fail_at(1, 0);
                    }
                    line = line + 1;
                }
            } else {
                fail_at(4, line);
            }
        } else if c == '"' {
            i = i + 1;
            let s0 = n_str;
            // Each byte of the string takes a step.
            let k = 0;
            let done = 0;
            while k < MAX_SRC fuel MAX_SRC {
                k = k + 1;
                let b = lx_get(i);
                if b == 256 || b == '\n' {
                    fail_at(5, line);
                }
                // b is src[i], so i < n.
                if i >= MAX_SRC {
                    fail_at(1, 0);
                }
                if b == '"' {
                    done = 1;
                    break;
                }
                if b == '\\' {
                    let e = lx_get(i + 1);
                    if e == 256 {
                        e = ' ';
                    }
                    str_push(lx_escape(e, line), line);
                    i = i + 2;
                } else {
                    str_push(b, line);
                    i = i + 1;
                }
            }
            if done == 0 || i >= MAX_SRC {
                fail_at(1, 0);
            }
            i = i + 1;
            let ns = n_str;
            if ns < s0 {
                fail_at(1, 0);
            }
            lx_push(TK_STR, s0, ns - s0, line);
        } else {
            let p = lx_punct2(c, lx_get(i + 1));
            if p != P_NONE {
                i = i + 2;
            } else {
                p = lx_punct1(c);
                if p == P_NONE {
                    fail_at(6, line);
                }
                i = i + 1;
            }
            lx_push(TK_P, p, 0, line);
        }
    }
    fail_at(1, 0);
    return 0;
}
