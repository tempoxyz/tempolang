// The random tl-ledger program generator of the checker fuzzer, a port of
// tests/common/fuzzgen.rs: SplitMix64 and the same draws in the same order,
// so a seed yields byte-identical program text. Build after rt.tl u256.tl
// num.tl (mul64). fc_gen_program() leaves the program in the builder
// fc_b[0..fc_bn] and which conservation invariants it declared in fc_cm
// (sum(m) == s0), fc_cm1 (sum(m) == s1) and fc_ca (sum(a) == s2).

const FC_SEP = 126;
const FC_LSEP = 124;
const FC_BCAP = 1048576;

// The fixed strings, separated by '~'; template lines by '|'; '@' marks a
// placeholder (@x amount, @1 @2 @3 keys, @s @t scalars, @b @c locals).
var fc_strs: [u8; 2048] = "ledger fuzz;\nstate m: map[address] u256;\nstate a: map[address][address] u256;\nstate s0: u256;\nstate s1: u256;\nstate s2: u256;\n~sum(m) == s0~s0 <= s1~s1 <= max_u128~s2 <= s1~s0 + s2 <= s1~sum(a) == s2~s1 - s0 >= 0~s0 <= 1000~s2 + s1 <= max_u256~sum(m) == s1~s0 - s1 <= 5~0~1~2~1000~max_u128~max_u256~340282366920938463463374607431768211456~<=~<~>=~>~==~!=~+=~-=~=~require @x <= m[@1] else E;|m[@1] -= @x;|m[@2] += @x;~require @x <= s1 - s0 else E;|s0 += @x;|m[@1] += @x;~require @x <= m[@1] else E;|m[@1] -= @x;|s0 -= @x;~a[@1][@2] = @x;~require @x <= a[@1][@2] else E;|require @x <= m[@1] else E;|if a[@1][@2] != max_u256 { a[@1][@2] -= @x; }|m[@1] -= @x;|m[@3] += @x;~require @x >= s0 else E;|require @x <= max_u128 else E;|s1 = @x;~let @b = m[@1];|let @c = m[@2];|require @x <= @b else E;|m[@1] = @b - @x;|m[@2] = @c + @x;~require @x <= @s else E;|@s -= @x;|@t += @x;~require @x <= a[@1][@2] else E;|a[@1][@2] -= @x;|a[@2][@3] += @x;|s2 = s2;~require ~ else E;~let ~ = ~ && ~if ~ { ~ }~ else { ~ else ~invariant i~: ~;\n~op op~: address~: u256~) {\n~    ~}\n~, ~<=~<=~s1~s0~max_u128~s0~<~>=~s2~s1~max_u256~s2~";

const S_HDR = 0;
const S_INV = 1;
const S_LIT = 12;
const S_CMP = 19;
const S_ASG = 25;
const S_TPL = 28;
const S_REQ = 37;
const S_ELSEE = 38;
const S_LET = 39;
const S_EQ = 40;
const S_AND = 41;
const S_IF = 42;
const S_OPEN = 43;
const S_CLOSE = 44;
const S_ELSEB = 45;
const S_ELSE = 46;
const S_INVI = 47;
const S_COLON = 48;
const S_SEMI = 49;
const S_OPOP = 50;
const S_ADDR = 51;
const S_U256 = 52;
const S_BODY = 53;
const S_PAD = 54;
const S_END = 55;
const S_COMMA = 56;
const S_PA = 57;
const S_PB = 63;
const S_N = 69;

var fc_so: [u64; 80];
var fc_sl: [u64; 80];
var fc_pct: [u64; 11];

var fc_rng: u64;
var fc_b: u64;
@capacity(FC_BCAP, fatal) var fc_bn: u64;

// The current op's shape: address and amount parameter counts, locals, index.
var fc_naddr: u64;
var fc_nnum: u64;
var fc_nloc: u64;
var fc_opi: u64;
// Template placeholders.
var fc_tx: u64;
var fc_tk1: u64;
var fc_tk2: u64;
var fc_tk3: u64;
var fc_ts: u64;
var fc_tt: u64;
// The op's lines, as string handles (length word, then bytes).
var fc_line: [u64; 256];
var fc_nl: u64;
var fc_cm: u64;
var fc_cm1: u64;
var fc_ca: u64;
var fc_pat: [u8; 8];
var fc_rep: [u8; 8];

fn fc_init() -> u64 {
    let k = 0;
    let i = 0;
    fc_so[0] = 0;
    while k < S_N fuel 2048 {
        if fc_strs[i] == FC_SEP {
            fc_sl[k] = i - fc_so[k];
            k = k + 1;
            fc_so[k] = i + 1;
        }
        i = i + 1;
    }
    fc_pct[0] = 70;
    fc_pct[1] = 50;
    fc_pct[2] = 40;
    fc_pct[3] = 20;
    fc_pct[4] = 15;
    fc_pct[5] = 25;
    fc_pct[6] = 10;
    fc_pct[7] = 8;
    fc_pct[8] = 15;
    fc_pct[9] = 10;
    fc_pct[10] = 10;
    fc_b = arena_alloc(FC_BCAP);
    fc_bn = 0;
    return 0;
}

// SplitMix64, as tests/common/fuzzgen.rs's Rng.
fn fc_next() -> u64 {
    fc_rng = wadd(fc_rng, 0x9e3779b97f4a7c15);
    let z = fc_rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

fn fc_below(n: u64) -> u64 {
    mul64(fc_next(), n);
    return m_hi;
}

fn fc_chance(num: u64, den: u64) -> u64 {
    return fc_below(den) < num;
}

// ---- the builder ----

fn fc_c(ch: u64) -> u64 {
    if fc_bn == FC_BCAP {
        flush();
        exit(7);
    }
    store8(fc_b + fc_bn, ch);
    fc_bn = fc_bn + 1;
    return 0;
}

fn fc_num(v: u64) -> u64 {
    if v >= 10 {
        fc_num(v / 10);
    }
    return fc_c('0' + v % 10);
}

fn fc_local(j: u64) -> u64 {
    fc_c('v');
    fc_num(fc_opi);
    fc_c('_');
    return fc_num(j);
}

// Expand one placeholder letter.
fn fc_ph(ch: u64) -> u64 {
    if ch == 'x' {
        return fc_c(fc_tx);
    }
    if ch == '1' {
        return fc_c(fc_tk1);
    }
    if ch == '2' {
        return fc_c(fc_tk2);
    }
    if ch == '3' {
        return fc_c(fc_tk3);
    }
    if ch == 's' {
        fc_c('s');
        return fc_c('0' + fc_ts);
    }
    if ch == 't' {
        fc_c('s');
        return fc_c('0' + fc_tt);
    }
    if ch == 'b' {
        return fc_local(0);
    }
    return fc_local(1);
}

// Append string k (placeholders expanded).
fn fc_s(k: u64) -> u64 {
    let i = fc_so[k];
    while i < fc_so[k] + fc_sl[k] fuel 2048 {
        if fc_strs[i] == '@' {
            fc_ph(fc_strs[i + 1]);
            i = i + 2;
        } else {
            fc_c(fc_strs[i]);
            i = i + 1;
        }
    }
    return 0;
}

// The bytes from mark on as a new string handle; the builder drops them.
fn fc_take(mark: u64) -> u64 {
    if mark > fc_bn {
        flush();
        exit(7);
    }
    let n = fc_bn - mark;
    let h = arena_alloc(n + 8);
    store64(h, n);
    let i = 0;
    while i < n fuel FC_BCAP {
        store8(h + 8 + i, load8(fc_b + mark + i));
        i = i + 1;
    }
    fc_bn = mark;
    return h;
}

fn fc_put_h(h: u64) -> u64 {
    let i = 0;
    while i < load64(h) fuel FC_BCAP {
        fc_c(load8(h + 8 + i));
        i = i + 1;
    }
    return 0;
}

// ---- the grammar (fuzzgen.rs's Gen) ----

fn fc_addr() -> u64 {
    return 'p' + fc_below(fc_naddr);
}

fn fc_numv() -> u64 {
    return 'x' + fc_below(fc_nnum);
}

fn fc_cell() -> u64 {
    let c = fc_below(3);
    if c == 0 {
        fc_c('s');
        return fc_c('0' + fc_below(3));
    }
    if c == 1 {
        fc_c('m');
        fc_c('[');
        fc_c(fc_addr());
        return fc_c(']');
    }
    fc_c('a');
    fc_c('[');
    fc_c(fc_addr());
    fc_c(']');
    fc_c('[');
    fc_c(fc_addr());
    return fc_c(']');
}

fn fc_term() -> u64 {
    let c = fc_below(10);
    if c <= 3 {
        return fc_c(fc_numv());
    }
    if c <= 5 {
        return fc_s(S_LIT + fc_below(7));
    }
    if c == 6 && fc_nloc > 0 {
        return fc_local(fc_below(fc_nloc));
    }
    return fc_cell();
}

fn fc_expr(depth: u64) -> u64 {
    if depth > 0 {
        if fc_chance(1, 3) {
            let op = '-';
            if fc_chance(1, 2) {
                op = '+';
            }
            fc_c('(');
            fc_expr(depth - 1);
            fc_c(' ');
            fc_c(op);
            fc_c(' ');
            fc_expr(depth - 1);
            return fc_c(')');
        }
    }
    return fc_term();
}

fn fc_cmp() -> u64 {
    let op = S_CMP + fc_below(6);
    if fc_naddr >= 2 {
        if fc_chance(1, 5) {
            let eq = S_CMP + 5;
            if fc_chance(1, 2) {
                eq = S_CMP + 4;
            }
            fc_c('p');
            fc_c(' ');
            fc_s(eq);
            fc_c(' ');
            return fc_c('q' + fc_below(fc_naddr - 1));
        }
    }
    if fc_chance(1, 2) {
        let mark = fc_bn;
        fc_expr(1);
        let e = fc_take(mark);
        fc_c(fc_numv());
        fc_c(' ');
        if fc_below(4) == 1 {
            fc_s(S_CMP + 1);
        } else {
            fc_s(S_CMP);
        }
        fc_c(' ');
        return fc_put_h(e);
    }
    fc_expr(1);
    fc_c(' ');
    fc_s(op);
    fc_c(' ');
    return fc_expr(1);
}

fn fc_cond() -> u64 {
    fc_cmp();
    if fc_chance(1, 4) {
        fc_s(S_AND);
        fc_cmp();
    }
    return 0;
}

fn fc_assign() -> u64 {
    fc_cell();
    fc_c(' ');
    let k = fc_below(5);
    if k == 2 {
        fc_s(S_ASG + 2);
    } else {
        fc_s(S_ASG + k % 3);
    }
    fc_c(' ');
    if fc_chance(2, 3) {
        fc_c(fc_numv());
    } else {
        fc_expr(1);
    }
    return fc_c(';');
}

fn fc_let() -> u64 {
    fc_s(S_LET);
    fc_local(fc_nloc);
    fc_s(S_EQ);
    fc_expr(1);
    fc_nloc = fc_nloc + 1;
    return fc_c(';');
}

fn fc_push_line(h: u64) -> u64 {
    if fc_nl == 256 {
        flush();
        exit(7);
    }
    fc_line[fc_nl] = h;
    fc_nl = fc_nl + 1;
    return 0;
}

fn fc_template() -> u64 {
    fc_tk1 = fc_addr();
    fc_tk2 = fc_addr();
    fc_tk3 = fc_addr();
    fc_tx = fc_numv();
    fc_ts = fc_below(3);
    fc_tt = fc_below(3);
    let c = fc_below(9);
    if c == 6 {
        fc_nloc = fc_nloc + 2;
    }
    let k = S_TPL + c;
    let mark = fc_bn;
    let i = fc_so[k];
    while i < fc_so[k] + fc_sl[k] fuel 2048 {
        let ch = fc_strs[i];
        if ch == '@' {
            fc_ph(fc_strs[i + 1]);
            i = i + 2;
        } else if ch == FC_LSEP {
            fc_push_line(fc_take(mark));
            i = i + 1;
        } else {
            fc_c(ch);
            i = i + 1;
        }
    }
    return fc_push_line(fc_take(mark));
}

// An if with assignments, possibly nested, else, or else-if.
fn fc_if(depth: u64) -> u64 {
    fc_s(S_IF);
    fc_cond();
    fc_s(S_OPEN);
    fc_assign();
    if depth > 0 {
        if fc_chance(1, 3) {
            fc_c(' ');
            fc_if(depth - 1);
        }
    }
    fc_s(S_CLOSE);
    let c = fc_below(3);
    if c == 0 {
        fc_s(S_ELSEB);
        fc_assign();
        fc_s(S_CLOSE);
    } else if c == 1 && depth > 0 {
        fc_s(S_ELSE);
        fc_if(depth - 1);
    }
    return 0;
}

fn fc_random_body() -> u64 {
    let mark = fc_bn;
    let n = fc_below(3);
    let i = 0;
    while i < n fuel 3 {
        fc_s(S_REQ);
        fc_cond();
        fc_s(S_ELSEE);
        fc_push_line(fc_take(mark));
        i = i + 1;
    }
    if fc_chance(1, 3) {
        fc_let();
        fc_push_line(fc_take(mark));
    }
    n = 1 + fc_below(3);
    i = 0;
    while i < n fuel 4 {
        fc_assign();
        fc_push_line(fc_take(mark));
        i = i + 1;
    }
    if fc_chance(1, 3) {
        fc_if(2);
        fc_push_line(fc_take(mark));
    }
    return 0;
}

fn fc_is_let(h: u64) -> u64 {
    return load64(h) >= 3 && load8(h + 8) == 'l' && load8(h + 9) == 'e' && load8(h + 10) == 't';
}

// h with the first occurrence of the n bytes at pa replaced by the m bytes
// at ra (str::replacen(.., 1)), as a new handle; h itself when absent.
fn fc_replacen(h: u64, pa: u64, n: u64, ra: u64, m: u64) -> u64 {
    let l = load64(h);
    if n > l {
        return h;
    }
    let i = 0;
    while i + n <= l fuel FC_BCAP {
        let j = 0;
        while j < n && load8(h + 8 + i + j) == load8(pa + j) fuel FC_BCAP {
            j = j + 1;
        }
        if j == n {
            let mark = fc_bn;
            let k = 0;
            while k < i fuel FC_BCAP {
                fc_c(load8(h + 8 + k));
                k = k + 1;
            }
            k = 0;
            while k < m fuel FC_BCAP {
                fc_c(load8(ra + k));
                k = k + 1;
            }
            k = i + n;
            while k < l fuel FC_BCAP {
                fc_c(load8(h + 8 + k));
                k = k + 1;
            }
            return fc_take(mark);
        }
        i = i + 1;
    }
    return h;
}

fn fc_replace_s(i: u64, a: u64, b: u64) -> u64 {
    let base = bufaddr(fc_strs);
    fc_line[i] = fc_replacen(fc_line[i], base + fc_so[a], fc_sl[a], base + fc_so[b], fc_sl[b]);
    return 0;
}

fn fc_mutate() -> u64 {
    if fc_nl == 0 {
        return 0;
    }
    let i = fc_below(fc_nl);
    let c = fc_below(6);
    if c == 0 && fc_nl > 1 && !fc_is_let(fc_line[i]) {
        let j = i;
        while j + 1 < fc_nl fuel 256 {
            fc_line[j] = fc_line[j + 1];
            j = j + 1;
        }
        fc_nl = fc_nl - 1;
        return 0;
    }
    if c == 1 {
        if !fc_is_let(fc_line[i]) {
            fc_push_line(0);
            let j = fc_nl - 1;
            while j > i fuel 256 {
                fc_line[j] = fc_line[j - 1];
                j = j - 1;
            }
        }
        return 0;
    }
    if c == 2 {
        let from = fc_addr();
        let to = fc_addr();
        fc_pat[0] = '[';
        fc_pat[1] = from;
        fc_pat[2] = ']';
        fc_rep[0] = '[';
        fc_rep[1] = to;
        fc_rep[2] = ']';
        fc_line[i] = fc_replacen(fc_line[i], bufaddr(fc_pat), 3, bufaddr(fc_rep), 3);
        return 0;
    }
    if c == 3 {
        if fc_chance(1, 2) {
            return fc_replace_s(i, S_ASG + 1, S_ASG);
        }
        return fc_replace_s(i, S_ASG, S_ASG + 1);
    }
    if c == 4 {
        let k = fc_below(6);
        return fc_replace_s(i, S_PA + k, S_PB + k);
    }
    let mark = fc_bn;
    fc_assign();
    return fc_push_line(fc_take(mark));
}

fn fc_gen_program() -> u64 {
    fc_bn = 0;
    fc_s(S_HDR);
    fc_cm = 0;
    fc_cm1 = 0;
    fc_ca = 0;
    let i = 0;
    while i < 11 fuel 11 {
        if fc_below(100) < fc_pct[i] {
            fc_s(S_INVI);
            fc_num(i);
            fc_s(S_COLON);
            fc_s(S_INV + i);
            fc_s(S_SEMI);
            if i == 0 {
                fc_cm = 1;
            } else if i == 9 {
                fc_cm1 = 1;
            } else if i == 5 {
                fc_ca = 1;
            }
        }
        i = i + 1;
    }
    let ops = 1 + fc_below(3);
    let k = 0;
    while k < ops fuel 3 {
        fc_naddr = 1 + fc_below(3);
        fc_nnum = 1 + fc_below(2);
        fc_nloc = 0;
        fc_opi = k;
        fc_nl = 0;
        if fc_chance(3, 5) {
            fc_template();
        } else {
            fc_random_body();
        }
        if fc_chance(1, 2) {
            fc_mutate();
        }
        if fc_chance(1, 5) {
            fc_mutate();
        }
        fc_s(S_OPOP);
        fc_num(k);
        fc_c('(');
        let p = 0;
        while p < fc_naddr fuel 3 {
            if p > 0 {
                fc_s(S_COMMA);
            }
            fc_c('p' + p);
            fc_s(S_ADDR);
            p = p + 1;
        }
        p = 0;
        while p < fc_nnum fuel 2 {
            fc_s(S_COMMA);
            fc_c('x' + p);
            fc_s(S_U256);
            p = p + 1;
        }
        fc_s(S_BODY);
        let l = 0;
        while l < fc_nl fuel 256 {
            fc_s(S_PAD);
            fc_put_h(fc_line[l]);
            fc_c('\n');
            l = l + 1;
        }
        fc_s(S_END);
        k = k + 1;
    }
    return 0;
}
@legacy;
