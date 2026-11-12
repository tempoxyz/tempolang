// The tl-ledger parser in tl0 (built from rt.tl u256.tl lex.tl parse.tl):
// a port of src/parse.rs that reads a .tl file on stdin and prints its
// canonical AST dump, the format of tempolang::ast::Program::dump. The AST
// is flat: fixed tables of states, invariants, ops, parameters, locals,
// statements (linked by next), atoms (each condition a contiguous run) and
// expressions (literals in the U256 limb pool, slot = expression id). On the
// first error it prints "error <kind> <line>" and exits 1, like parse().

const MAX_STATES = 16;
const MAX_PARAMS = 6;
const MAX_LOCALS = 8;
const MAX_OPS = 4096;
const MAX_INVS = 4096;
const MAX_ALL_PARAMS = 24576;
const MAX_ALL_LOCALS = 32768;
const MAX_EXPRS = 65536;
const MAX_STMTS = 65536;
const MAX_ATOMS = 65536;
const NIL = 4294967295;
const NO_KEY = 255;

const K_SYNTAX = 0;
const K_NAME = 1;
const K_TYPE = 2;
const K_LIMIT = 3;

// Word ids: offsets into words. 0..15 are tl's reserved words.
const W_LEDGER = 0;
const W_STATE = 1;
const W_MAP = 2;
const W_ADDRESS = 3;
const W_U256 = 4;
const W_INVARIANT = 5;
const W_REQUIRE = 6;
const W_ELSE = 7;
const W_LET = 8;
const W_IF = 9;
const W_OP = 10;
const W_SUM = 11;
const W_MAX_U256 = 12;
const W_MAX_U128 = 13;
const N_RESERVED = 16;
const W_KIND = 16;
// Dump words.
const W_INV = 20;
const W_CONSERVE = 21;
const W_SCALAR = 22;
const W_PARAM = 23;
const W_LOCAL = 24;
const W_EXPR = 25;
const W_LIT = 26;
const W_ADD = 27;
const W_SUB = 28;
const W_CMP = 29;
const W_ADDR = 30;
const W_ASSIGN = 31;
const W_THEN = 32;
const W_END = 33;
const N_WORDS = 34;

var words: [u8; 256] = "ledgerstatemapaddressu256invariantrequireelseletifopsummax_u256max_u128truefalsesyntaxnametypelimitinvconservescalarparamlocalexprlitaddsubcmpaddrassignthenend";
var wl: [u64; N_WORDS];
var wo: [u64; N_WORDS];

var pos: u64;
var in_op: u64;

var st_s: [u64; MAX_STATES];
var st_e: [u64; MAX_STATES];
var st_kind: [u64; MAX_STATES];
var st_line: [u64; MAX_STATES];
var n_states: u64;

var inv_s: [u64; MAX_INVS];
var inv_e: [u64; MAX_INVS];
var inv_line: [u64; MAX_INVS];
var inv_ts: [u64; MAX_INVS];
var inv_te: [u64; MAX_INVS];
var inv_kind: [u64; MAX_INVS];
var inv_a: [u64; MAX_INVS];
var inv_b: [u64; MAX_INVS];
var n_invs: u64;

var op_s: [u64; MAX_OPS];
var op_e: [u64; MAX_OPS];
var op_line: [u64; MAX_OPS];
var op_p0: [u64; MAX_OPS];
var op_np: [u64; MAX_OPS];
var op_l0: [u64; MAX_OPS];
var op_nl: [u64; MAX_OPS];
var op_body: [u64; MAX_OPS];
var n_ops: u64;

var pa_s: [u64; MAX_ALL_PARAMS];
var pa_e: [u64; MAX_ALL_PARAMS];
var pa_ty: [u64; MAX_ALL_PARAMS];
var n_pa: u64;
var la_s: [u64; MAX_ALL_LOCALS];
var la_e: [u64; MAX_ALL_LOCALS];
var n_la: u64;
var cur_p0: u64;
var cur_np: u64;
var cur_l0: u64;
var cur_nl: u64;

// Statement kinds: 0 require, 1 let, 2 assign, 3 if.
var sk: [u64; MAX_STMTS];
var s_line: [u64; MAX_STMTS];
var s_ts: [u64; MAX_STMTS];
var s_te: [u64; MAX_STMTS];
var s_a: [u64; MAX_STMTS];
var s_b: [u64; MAX_STMTS];
var s_c: [u64; MAX_STMTS];
var s_d: [u64; MAX_STMTS];
var s_e: [u64; MAX_STMTS];
var s_f: [u64; MAX_STMTS];
var s_next: [u64; MAX_STMTS];
var n_stmts: u64;

// Atom kinds: 0 cmp (op, l, r), 1 addr (eq, a, b).
var ak: [u64; MAX_ATOMS];
var a_x: [u64; MAX_ATOMS];
var a_y: [u64; MAX_ATOMS];
var a_z: [u64; MAX_ATOMS];
var n_atoms: u64;

// Expression kinds: 0 lit, 1 param, 2 local, 3 scalar, 4 map, 5 add, 6 sub.
var ek: [u64; MAX_EXPRS];
var e_a: [u64; MAX_EXPRS];
var e_b: [u64; MAX_EXPRS];
var e_c: [u64; MAX_EXPRS];
var n_exprs: u64;

var mk0: u64;
var mk1: u64;

fn init_words() -> u64 {
    wl[0] = 6;
    wl[1] = 5;
    wl[2] = 3;
    wl[3] = 7;
    wl[4] = 4;
    wl[5] = 9;
    wl[6] = 7;
    wl[7] = 4;
    wl[8] = 3;
    wl[9] = 2;
    wl[10] = 2;
    wl[11] = 3;
    wl[12] = 8;
    wl[13] = 8;
    wl[14] = 4;
    wl[15] = 5;
    wl[16] = 6;
    wl[17] = 4;
    wl[18] = 4;
    wl[19] = 5;
    wl[20] = 3;
    wl[21] = 8;
    wl[22] = 6;
    wl[23] = 5;
    wl[24] = 5;
    wl[25] = 4;
    wl[26] = 3;
    wl[27] = 3;
    wl[28] = 3;
    wl[29] = 3;
    wl[30] = 4;
    wl[31] = 6;
    wl[32] = 4;
    wl[33] = 3;
    let i = 0;
    let o = 0;
    while i < N_WORDS fuel N_WORDS {
        wo[i] = o;
        o = o + wl[i];
        i = i + 1;
    }
    return 0;
}

fn put_word(w: u64) -> u64 {
    let i = 0;
    while i < wl[w] fuel 16 {
        put(words[wo[w] + i]);
        i = i + 1;
    }
    return 0;
}

fn fail(kind: u64, line: u64) -> u64 {
    flush();
    put('e');
    put('r');
    put('r');
    put('o');
    put('r');
    put(' ');
    put_word(W_KIND + kind);
    put(' ');
    put_num(line);
    put('\n');
    flush();
    exit(1);
    return 0;
}

// Whether src[s..e] spells word w.
fn src_is(s: u64, e: u64, w: u64) -> u64 {
    if e - s != wl[w] {
        return 0;
    }
    let i = 0;
    while i < wl[w] fuel 16 {
        if src[s + i] != words[wo[w] + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn src_eq(s1: u64, e1: u64, s2: u64, e2: u64) -> u64 {
    if e1 - s1 != e2 - s2 {
        return 0;
    }
    let i = 0;
    while i < e1 - s1 fuel MAX_SRC {
        if src[s1 + i] != src[s2 + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn is_kw(t: u64, w: u64) -> u64 {
    return tk_tag[t] == T_IDENT && src_is(tk_s[t], tk_e[t], w);
}

fn peek_at(n: u64) -> u64 {
    if pos + n < n_tok {
        return pos + n;
    }
    return n_tok - 1;
}

fn expect(tag: u64) -> u64 {
    if tk_tag[pos] != tag {
        fail(K_SYNTAX, tk_line[pos]);
    }
    pos = pos + 1;
    return pos - 1;
}

fn expect_word(w: u64) -> u64 {
    if !is_kw(pos, w) {
        fail(K_SYNTAX, tk_line[pos]);
    }
    pos = pos + 1;
    return pos - 1;
}

fn find_state(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if src_eq(st_s[i], st_e[i], s, e) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn find_param(s: u64, e: u64) -> u64 {
    if !in_op {
        return NIL;
    }
    let i = 0;
    while i < cur_np fuel MAX_PARAMS {
        if src_eq(pa_s[cur_p0 + i], pa_e[cur_p0 + i], s, e) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn find_local(s: u64, e: u64) -> u64 {
    if !in_op {
        return NIL;
    }
    let i = 0;
    while i < cur_nl fuel MAX_LOCALS {
        if src_eq(la_s[cur_l0 + i], la_e[cur_l0 + i], s, e) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn find_op(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if src_eq(op_s[i], op_e[i], s, e) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn find_inv(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < n_invs fuel MAX_INVS {
        if src_eq(inv_s[i], inv_e[i], s, e) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

// A fresh, unreserved, undeclared identifier: its token.
fn new_name() -> u64 {
    let t = expect(T_IDENT);
    let s = tk_s[t];
    let e = tk_e[t];
    let w = 0;
    while w < N_RESERVED fuel N_RESERVED {
        if src_is(s, e, w) {
            fail(K_NAME, tk_line[t]);
        }
        w = w + 1;
    }
    if find_state(s, e) != NIL || find_param(s, e) != NIL || find_local(s, e) != NIL
        || find_op(s, e) != NIL || find_inv(s, e) != NIL {
        fail(K_NAME, tk_line[t]);
    }
    return t;
}

fn add_expr(kind: u64, a: u64, b: u64, c: u64) -> u64 {
    if n_exprs == MAX_EXPRS {
        fail(K_LIMIT, tk_line[pos]);
    }
    ek[n_exprs] = kind;
    e_a[n_exprs] = a;
    e_b[n_exprs] = b;
    e_c[n_exprs] = c;
    n_exprs = n_exprs + 1;
    return n_exprs - 1;
}

fn add_atom(kind: u64, x: u64, y: u64, z: u64) -> u64 {
    if n_atoms == MAX_ATOMS {
        fail(K_LIMIT, tk_line[pos]);
    }
    ak[n_atoms] = kind;
    a_x[n_atoms] = x;
    a_y[n_atoms] = y;
    a_z[n_atoms] = z;
    n_atoms = n_atoms + 1;
    return n_atoms - 1;
}

fn add_stmt(kind: u64, line: u64, ts: u64, te: u64) -> u64 {
    if n_stmts == MAX_STMTS {
        fail(K_LIMIT, line);
    }
    sk[n_stmts] = kind;
    s_line[n_stmts] = line;
    s_ts[n_stmts] = ts;
    s_te[n_stmts] = te;
    s_next[n_stmts] = NIL;
    n_stmts = n_stmts + 1;
    return n_stmts - 1;
}

// str::trim_end over ASCII whitespace: the end of src[s..e] without it.
fn trim_end(s: u64, e: u64) -> u64 {
    while e > s fuel MAX_SRC {
        let c = src[e - 1];
        if c != ' ' && c != '\t' && c != '\n' && c != '\r' && c != 11 && c != 12 {
            break;
        }
        e = e - 1;
    }
    return e;
}

fn skip_us(i: u64, e: u64) -> u64 {
    while i < e && src[i] == '_' fuel MAX_SRC {
        i = i + 1;
    }
    return i;
}

// U256::parse of src[s..e] into pool slot d: 1 if it is a u256 literal.
fn parse_lit(d: u64, s: u64, e: u64) -> u64 {
    u_zero(d);
    let i = skip_us(s, e);
    let radix = 10;
    if i < e && src[i] == '0' {
        let j = skip_us(i + 1, e);
        if j < e {
            let c = src[j];
            if c == 'x' || c == 'X' {
                radix = 16;
                i = j + 1;
            } else if c == 'o' {
                radix = 8;
                i = j + 1;
            } else if c == 'b' {
                radix = 2;
                i = j + 1;
            }
        }
    }
    let any = 0;
    while i < e fuel MAX_SRC {
        let c = src[i];
        if c != '_' {
            let v = 99;
            if c >= '0' && c <= '9' {
                v = c - '0';
            } else if c >= 'a' && c <= 'z' {
                v = c - 'a' + 10;
            } else if c >= 'A' && c <= 'Z' {
                v = c - 'A' + 10;
            }
            if v >= radix {
                return 0;
            }
            if u_mul_small_add(d, radix, v) {
                return 0;
            }
            any = 1;
        }
        i = i + 1;
    }
    return any;
}

fn program() -> u64 {
    expect_word(W_LEDGER);
    expect(T_IDENT);
    expect(T_SEMI);
    while tk_tag[pos] != T_EOF fuel MAX_TOKS {
        if is_kw(pos, W_STATE) {
            state();
        } else if is_kw(pos, W_INVARIANT) {
            invariant();
        } else if is_kw(pos, W_OP) {
            op();
        } else {
            fail(K_SYNTAX, tk_line[pos]);
        }
    }
    return 0;
}

fn state() -> u64 {
    let kw = expect_word(W_STATE);
    let nt = new_name();
    expect(T_COLON);
    let kind = 0;
    if is_kw(pos, W_MAP) {
        pos = pos + 1;
        expect(T_LBRACKET);
        expect_word(W_ADDRESS);
        expect(T_RBRACKET);
        kind = 1;
        if tk_tag[pos] == T_LBRACKET {
            pos = pos + 1;
            expect_word(W_ADDRESS);
            expect(T_RBRACKET);
            kind = 2;
        }
    }
    expect_word(W_U256);
    expect(T_SEMI);
    if n_states >= MAX_STATES {
        fail(K_LIMIT, tk_line[kw]);
    }
    st_s[n_states] = tk_s[nt];
    st_e[n_states] = tk_e[nt];
    st_kind[n_states] = kind;
    st_line[n_states] = tk_line[kw];
    n_states = n_states + 1;
    return 0;
}

fn invariant() -> u64 {
    let kw = expect_word(W_INVARIANT);
    let nt = new_name();
    expect(T_COLON);
    let start = tk_s[pos];
    let kind = 0;
    let a = 0;
    let b = 0;
    if is_kw(pos, W_SUM) {
        a = sum();
        expect(T_EQ);
        b = scalar_name();
        kind = 1;
    } else if tk_tag[pos] == T_IDENT && tk_tag[peek_at(1)] == T_EQ && is_kw(peek_at(2), W_SUM) {
        b = scalar_name();
        expect(T_EQ);
        a = sum();
        kind = 1;
    } else {
        a = n_atoms;
        cond();
        b = n_atoms - a;
        let k = a;
        while k < n_atoms fuel MAX_ATOMS {
            if ak[k] == 0 && a_x[k] == 5 {
                fail(K_SYNTAX, tk_line[kw]);
            }
            k = k + 1;
        }
    }
    let end = expect(T_SEMI);
    if n_invs == MAX_INVS {
        fail(K_LIMIT, tk_line[kw]);
    }
    inv_s[n_invs] = tk_s[nt];
    inv_e[n_invs] = tk_e[nt];
    inv_line[n_invs] = tk_line[kw];
    inv_ts[n_invs] = start;
    inv_te[n_invs] = trim_end(start, tk_s[end]);
    inv_kind[n_invs] = kind;
    inv_a[n_invs] = a;
    inv_b[n_invs] = b;
    n_invs = n_invs + 1;
    return 0;
}

fn sum() -> u64 {
    expect_word(W_SUM);
    expect(T_LPAREN);
    let t = expect(T_IDENT);
    expect(T_RPAREN);
    let idx = find_state(tk_s[t], tk_e[t]);
    if idx == NIL {
        fail(K_NAME, tk_line[t]);
    }
    if st_kind[idx] == 0 {
        fail(K_TYPE, tk_line[t]);
    }
    return idx;
}

fn scalar_name() -> u64 {
    let t = expect(T_IDENT);
    let idx = find_state(tk_s[t], tk_e[t]);
    if idx == NIL {
        fail(K_NAME, tk_line[t]);
    }
    if st_kind[idx] != 0 {
        fail(K_TYPE, tk_line[t]);
    }
    return idx;
}

fn op() -> u64 {
    let kw = expect_word(W_OP);
    let nt = new_name();
    if n_ops == MAX_OPS {
        fail(K_LIMIT, tk_line[kw]);
    }
    cur_p0 = n_pa;
    cur_np = 0;
    cur_l0 = n_la;
    cur_nl = 0;
    in_op = 1;
    expect(T_LPAREN);
    while tk_tag[pos] != T_RPAREN fuel MAX_TOKS {
        if cur_np != 0 {
            expect(T_COMMA);
        }
        let pt = new_name();
        expect(T_COLON);
        let tt = pos;
        let ty = 0;
        if is_kw(tt, W_ADDRESS) {
            ty = 0;
        } else if is_kw(tt, W_U256) {
            ty = 1;
        } else {
            fail(K_SYNTAX, tk_line[tt]);
        }
        pos = pos + 1;
        if cur_np >= MAX_PARAMS {
            fail(K_LIMIT, tk_line[tt]);
        }
        pa_s[n_pa] = tk_s[pt];
        pa_e[n_pa] = tk_e[pt];
        pa_ty[n_pa] = ty;
        n_pa = n_pa + 1;
        cur_np = cur_np + 1;
    }
    expect(T_RPAREN);
    let body = block();
    op_s[n_ops] = tk_s[nt];
    op_e[n_ops] = tk_e[nt];
    op_line[n_ops] = tk_line[kw];
    op_p0[n_ops] = cur_p0;
    op_np[n_ops] = cur_np;
    op_l0[n_ops] = cur_l0;
    op_nl[n_ops] = cur_nl;
    op_body[n_ops] = body;
    n_ops = n_ops + 1;
    in_op = 0;
    return 0;
}

// A block's statements: the first, linked by s_next, or NIL.
fn block() -> u64 {
    expect(T_LBRACE);
    let first = NIL;
    let last = NIL;
    while tk_tag[pos] != T_RBRACE fuel MAX_TOKS {
        let s = stmt();
        if first == NIL {
            first = s;
        } else {
            s_next[last] = s;
        }
        last = s;
    }
    expect(T_RBRACE);
    return first;
}

fn stmt() -> u64 {
    let first = pos;
    let line = tk_line[first];
    if is_kw(first, W_REQUIRE) {
        pos = pos + 1;
        let a0 = n_atoms;
        cond();
        let na = n_atoms - a0;
        expect_word(W_ELSE);
        let et = expect(T_IDENT);
        let semi = expect(T_SEMI);
        let s = add_stmt(0, line, tk_s[first], tk_e[semi]);
        s_a[s] = a0;
        s_b[s] = na;
        s_c[s] = tk_s[et];
        s_d[s] = tk_e[et];
        return s;
    }
    if is_kw(first, W_LET) {
        pos = pos + 1;
        let nt = new_name();
        expect(T_ASSIGN);
        let e = expr();
        let semi = expect(T_SEMI);
        if cur_nl >= MAX_LOCALS {
            fail(K_LIMIT, line);
        }
        la_s[n_la] = tk_s[nt];
        la_e[n_la] = tk_e[nt];
        n_la = n_la + 1;
        cur_nl = cur_nl + 1;
        let s = add_stmt(1, line, tk_s[first], tk_e[semi]);
        s_a[s] = cur_nl - 1;
        s_b[s] = e;
        return s;
    }
    if is_kw(first, W_IF) {
        pos = pos + 1;
        let a0 = n_atoms;
        cond();
        let na = n_atoms - a0;
        let head_end = tk_s[pos];
        let th = block();
        let el = NIL;
        if is_kw(pos, W_ELSE) {
            pos = pos + 1;
            if is_kw(pos, W_IF) {
                el = stmt();
            } else {
                el = block();
            }
        }
        let s = add_stmt(3, line, tk_s[first], trim_end(tk_s[first], head_end));
        s_a[s] = a0;
        s_b[s] = na;
        s_c[s] = th;
        s_d[s] = el;
        return s;
    }
    // Assignment.
    let tt = expect(T_IDENT);
    let st = find_state(tk_s[tt], tk_e[tt]);
    if st == NIL {
        if find_local(tk_s[tt], tk_e[tt]) != NIL || find_param(tk_s[tt], tk_e[tt]) != NIL {
            fail(K_TYPE, tk_line[tt]);
        }
        fail(K_NAME, tk_line[tt]);
    }
    let target = 0;
    let k0 = 0;
    let k1 = 0;
    if st_kind[st] != 0 {
        map_keys(st);
        target = 1;
        k0 = mk0;
        k1 = mk1;
    }
    let ot = pos;
    let aop = 0;
    if tk_tag[ot] == T_ASSIGN {
        aop = 0;
    } else if tk_tag[ot] == T_PLUS_ASSIGN {
        aop = 1;
    } else if tk_tag[ot] == T_MINUS_ASSIGN {
        aop = 2;
    } else {
        fail(K_SYNTAX, tk_line[ot]);
    }
    pos = pos + 1;
    let e = expr();
    let semi = expect(T_SEMI);
    let s = add_stmt(2, line, tk_s[first], tk_e[semi]);
    s_a[s] = target;
    s_b[s] = st;
    s_c[s] = k0;
    s_d[s] = k1;
    s_e[s] = aop;
    s_f[s] = e;
    return s;
}

// The keys of a map reference into mk0, mk1.
fn map_keys(st: u64) -> u64 {
    let k0 = key();
    let k1 = NO_KEY;
    if st_kind[st] == 2 {
        k1 = key();
    }
    mk0 = k0;
    mk1 = k1;
    return 0;
}

fn key() -> u64 {
    expect(T_LBRACKET);
    let t = expect(T_IDENT);
    expect(T_RBRACKET);
    let idx = find_param(tk_s[t], tk_e[t]);
    if idx == NIL {
        fail(K_NAME, tk_line[t]);
    }
    if pa_ty[cur_p0 + idx] != 0 {
        fail(K_TYPE, tk_line[t]);
    }
    return idx;
}

fn cond() -> u64 {
    while 1 fuel MAX_TOKS {
        atom();
        if tk_tag[pos] != T_ANDAND {
            break;
        }
        pos = pos + 1;
    }
    return 0;
}

fn address_param(t: u64) -> u64 {
    if tk_tag[t] != T_IDENT {
        return NIL;
    }
    let idx = find_param(tk_s[t], tk_e[t]);
    if idx == NIL {
        return NIL;
    }
    if pa_ty[cur_p0 + idx] != 0 {
        return NIL;
    }
    return idx;
}

fn atom() -> u64 {
    let a = address_param(pos);
    if a != NIL {
        let ot = peek_at(1);
        if tk_tag[ot] != T_EQ && tk_tag[ot] != T_NE {
            fail(K_TYPE, tk_line[ot]);
        }
        let bt = peek_at(2);
        let b = address_param(bt);
        if b == NIL {
            fail(K_TYPE, tk_line[bt]);
        }
        pos = pos + 3;
        return add_atom(1, tk_tag[ot] == T_EQ, a, b);
    }
    let l = expr();
    let ot = pos;
    let t = tk_tag[ot];
    let cop = 99;
    if t == T_LE { cop = 0; }
    if t == T_LT { cop = 1; }
    if t == T_GE { cop = 2; }
    if t == T_GT { cop = 3; }
    if t == T_EQ { cop = 4; }
    if t == T_NE { cop = 5; }
    if cop == 99 {
        fail(K_SYNTAX, tk_line[ot]);
    }
    pos = pos + 1;
    let r = expr();
    return add_atom(0, cop, l, r);
}

fn expr() -> u64 {
    let l = term();
    while tk_tag[pos] == T_PLUS || tk_tag[pos] == T_MINUS fuel MAX_TOKS {
        let kind = 6;
        if tk_tag[pos] == T_PLUS {
            kind = 5;
        }
        pos = pos + 1;
        let r = term();
        l = add_expr(kind, l, r, 0);
    }
    return l;
}

fn term() -> u64 {
    let t = pos;
    let tag = tk_tag[t];
    if tag == T_NUMBER {
        pos = pos + 1;
        if n_exprs == MAX_EXPRS {
            fail(K_LIMIT, tk_line[t]);
        }
        if !parse_lit(n_exprs, tk_s[t], tk_e[t]) {
            fail(K_SYNTAX, tk_line[t]);
        }
        return add_expr(0, 0, 0, 0);
    }
    if tag == T_LPAREN {
        pos = pos + 1;
        let e = expr();
        expect(T_RPAREN);
        return e;
    }
    if tag == T_IDENT {
        pos = pos + 1;
        let s = tk_s[t];
        let e = tk_e[t];
        if src_is(s, e, W_MAX_U256) {
            if n_exprs == MAX_EXPRS {
                fail(K_LIMIT, tk_line[t]);
            }
            u_set(n_exprs, U64_MAX, U64_MAX, U64_MAX, U64_MAX);
            return add_expr(0, 0, 0, 0);
        }
        if src_is(s, e, W_MAX_U128) {
            if n_exprs == MAX_EXPRS {
                fail(K_LIMIT, tk_line[t]);
            }
            u_set(n_exprs, U64_MAX, U64_MAX, 0, 0);
            return add_expr(0, 0, 0, 0);
        }
        let i = find_local(s, e);
        if i != NIL {
            return add_expr(2, i, 0, 0);
        }
        i = find_param(s, e);
        if i != NIL {
            if pa_ty[cur_p0 + i] != 1 {
                fail(K_TYPE, tk_line[t]);
            }
            return add_expr(1, i, 0, 0);
        }
        let st = find_state(s, e);
        if st != NIL {
            if st_kind[st] == 0 {
                return add_expr(3, st, 0, 0);
            }
            if !in_op {
                fail(K_TYPE, tk_line[t]);
            }
            map_keys(st);
            return add_expr(4, st, mk0, mk1);
        }
        fail(K_NAME, tk_line[t]);
    }
    fail(K_SYNTAX, tk_line[t]);
    return 0;
}

// --- The canonical dump (tempolang::ast::Program::dump) ---

fn sp() -> u64 {
    put(' ');
    return 0;
}

fn nl() -> u64 {
    put('\n');
    return 0;
}

fn indent(depth: u64) -> u64 {
    let i = 0;
    while i < depth fuel MAX_TOKS {
        put(' ');
        put(' ');
        i = i + 1;
    }
    return 0;
}

fn bar(s: u64, e: u64) -> u64 {
    put(' ');
    put('|');
    put(' ');
    put_src(s, e);
    put('\n');
    return 0;
}

fn dump_atoms(a0: u64, n: u64, depth: u64) -> u64 {
    let k = a0;
    while k < a0 + n fuel MAX_ATOMS {
        indent(depth);
        if ak[k] == 0 {
            put_word(W_CMP);
        } else {
            put_word(W_ADDR);
        }
        sp();
        put_num(a_x[k]);
        sp();
        put_num(a_y[k]);
        sp();
        put_num(a_z[k]);
        nl();
        k = k + 1;
    }
    return 0;
}

fn dump_stmts(s: u64, depth: u64) -> u64 {
    while s != NIL fuel MAX_STMTS {
        indent(depth);
        let k = sk[s];
        if k == 0 {
            put_word(W_REQUIRE);
            sp();
            put_num(s_line[s]);
            sp();
            put_src(s_c[s], s_d[s]);
            sp();
            put_num(s_b[s]);
            bar(s_ts[s], s_te[s]);
            dump_atoms(s_a[s], s_b[s], depth + 1);
        } else if k == 1 {
            put_word(W_LET);
            sp();
            put_num(s_line[s]);
            sp();
            put_num(s_a[s]);
            sp();
            put_num(s_b[s]);
            bar(s_ts[s], s_te[s]);
        } else if k == 2 {
            put_word(W_ASSIGN);
            sp();
            put_num(s_line[s]);
            sp();
            put_num(s_e[s]);
            sp();
            if s_a[s] == 0 {
                put_word(W_SCALAR);
                sp();
                put_num(s_b[s]);
            } else {
                put_word(W_MAP);
                sp();
                put_num(s_b[s]);
                sp();
                put_num(s_c[s]);
                sp();
                put_num(s_d[s]);
            }
            sp();
            put_num(s_f[s]);
            bar(s_ts[s], s_te[s]);
        } else {
            put_word(W_IF);
            sp();
            put_num(s_line[s]);
            sp();
            put_num(s_b[s]);
            bar(s_ts[s], s_te[s]);
            dump_atoms(s_a[s], s_b[s], depth + 1);
            indent(depth);
            put_word(W_THEN);
            nl();
            dump_stmts(s_c[s], depth + 1);
            indent(depth);
            put_word(W_ELSE);
            nl();
            dump_stmts(s_d[s], depth + 1);
            indent(depth);
            put_word(W_END);
            nl();
        }
        s = s_next[s];
    }
    return 0;
}

fn dump() -> u64 {
    put_word(W_LEDGER);
    sp();
    put_src(tk_s[1], tk_e[1]);
    nl();
    let i = 0;
    while i < n_states fuel MAX_STATES {
        put_word(W_STATE);
        sp();
        put_src(st_s[i], st_e[i]);
        sp();
        put_num(st_kind[i]);
        sp();
        put_num(st_line[i]);
        nl();
        i = i + 1;
    }
    i = 0;
    while i < n_invs fuel MAX_INVS {
        put_word(W_INV);
        sp();
        put_src(inv_s[i], inv_e[i]);
        sp();
        put_num(inv_line[i]);
        sp();
        if inv_kind[i] == 1 {
            put_word(W_CONSERVE);
            sp();
            put_num(inv_a[i]);
            sp();
            put_num(inv_b[i]);
            bar(inv_ts[i], inv_te[i]);
        } else {
            put_word(W_SCALAR);
            sp();
            put_num(inv_b[i]);
            bar(inv_ts[i], inv_te[i]);
            dump_atoms(inv_a[i], inv_b[i], 1);
        }
        i = i + 1;
    }
    i = 0;
    while i < n_ops fuel MAX_OPS {
        put_word(W_OP);
        sp();
        put_src(op_s[i], op_e[i]);
        sp();
        put_num(op_line[i]);
        sp();
        put_num(op_np[i]);
        sp();
        put_num(op_nl[i]);
        nl();
        let k = 0;
        while k < op_np[i] fuel MAX_PARAMS {
            indent(1);
            put_word(W_PARAM);
            sp();
            put_src(pa_s[op_p0[i] + k], pa_e[op_p0[i] + k]);
            sp();
            put_num(pa_ty[op_p0[i] + k]);
            nl();
            k = k + 1;
        }
        k = 0;
        while k < op_nl[i] fuel MAX_LOCALS {
            indent(1);
            put_word(W_LOCAL);
            sp();
            put_src(la_s[op_l0[i] + k], la_e[op_l0[i] + k]);
            nl();
            k = k + 1;
        }
        dump_stmts(op_body[i], 1);
        i = i + 1;
    }
    i = 0;
    while i < n_exprs fuel MAX_EXPRS {
        put_word(W_EXPR);
        sp();
        put_num(i);
        sp();
        let k = ek[i];
        if k == 0 {
            put_word(W_LIT);
            sp();
            u_put(i);
        } else if k == 1 {
            put_word(W_PARAM);
            sp();
            put_num(e_a[i]);
        } else if k == 2 {
            put_word(W_LOCAL);
            sp();
            put_num(e_a[i]);
        } else if k == 3 {
            put_word(W_SCALAR);
            sp();
            put_num(e_a[i]);
        } else if k == 4 {
            put_word(W_MAP);
            sp();
            put_num(e_a[i]);
            sp();
            put_num(e_b[i]);
            sp();
            put_num(e_c[i]);
        } else {
            if k == 5 {
                put_word(W_ADD);
            } else {
                put_word(W_SUB);
            }
            sp();
            put_num(e_a[i]);
            sp();
            put_num(e_b[i]);
        }
        nl();
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    dump();
    flush();
    return 0;
}
