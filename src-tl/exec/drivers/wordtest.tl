// Word and keccak test driver: one case per stdin line,
//   <op> <hex> [<hex> [<hex>]]
// with words as up to 64 hex digits (no 0x) and byte strings (keccak,
// frombe) as an even number of hex digits ('-' for empty). Prints the
// result per line: a word as 64 hex digits, a keccak digest as 64 hex
// digits. Every case also reruns the op with the destination aliasing each
// source and round-trips the result through w_to_be/w_from_be; a mismatch
// appends " ALIAS", " TOBE" or " WK" to the line. Unknown ops print "?".

var wt_by: u64;
var wt_by2: u64;
var wt_nb: u64;

@total fn wt_pack(c0: u64, c1: u64, c2: u64, c3: u64, c4: u64, c5: u64, c6: u64) -> u64 {
    return c0 | (c1 << 8) | (c2 << 16) | (c3 << 24) | (c4 << 32) | (c5 << 40) | (c6 << 48);
}

@total fn wt_hexval(c: u64) -> u64 {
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

fn wt_digit(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

@total fn wt_opcode(h: u64) -> u64 {
    if h == wt_pack('a', 'd', 'd', 0, 0, 0, 0) { return 1; }
    if h == wt_pack('s', 'u', 'b', 0, 0, 0, 0) { return 2; }
    if h == wt_pack('m', 'u', 'l', 0, 0, 0, 0) { return 3; }
    if h == wt_pack('d', 'i', 'v', 0, 0, 0, 0) { return 4; }
    if h == wt_pack('s', 'd', 'i', 'v', 0, 0, 0) { return 5; }
    if h == wt_pack('m', 'o', 'd', 0, 0, 0, 0) { return 6; }
    if h == wt_pack('s', 'm', 'o', 'd', 0, 0, 0) { return 7; }
    if h == wt_pack('e', 'x', 'p', 0, 0, 0, 0) { return 8; }
    if h == wt_pack('s', 'i', 'g', 'n', 'e', 'x', 't') { return 9; }
    if h == wt_pack('b', 'y', 't', 'e', 0, 0, 0) { return 10; }
    if h == wt_pack('s', 'h', 'l', 0, 0, 0, 0) { return 11; }
    if h == wt_pack('s', 'h', 'r', 0, 0, 0, 0) { return 12; }
    if h == wt_pack('s', 'a', 'r', 0, 0, 0, 0) { return 13; }
    if h == wt_pack('a', 'n', 'd', 0, 0, 0, 0) { return 14; }
    if h == wt_pack('o', 'r', 0, 0, 0, 0, 0) { return 15; }
    if h == wt_pack('x', 'o', 'r', 0, 0, 0, 0) { return 16; }
    if h == wt_pack('l', 't', 0, 0, 0, 0, 0) { return 17; }
    if h == wt_pack('g', 't', 0, 0, 0, 0, 0) { return 18; }
    if h == wt_pack('s', 'l', 't', 0, 0, 0, 0) { return 19; }
    if h == wt_pack('s', 'g', 't', 0, 0, 0, 0) { return 20; }
    if h == wt_pack('e', 'q', 0, 0, 0, 0, 0) { return 21; }
    // unary 40..
    if h == wt_pack('n', 'o', 't', 0, 0, 0, 0) { return 40; }
    if h == wt_pack('c', 'l', 'z', 0, 0, 0, 0) { return 41; }
    if h == wt_pack('i', 's', 'z', 'e', 'r', 'o', 0) { return 42; }
    if h == wt_pack('b', 'y', 't', 'e', 'l', 'e', 'n') { return 43; }
    if h == wt_pack('l', 'o', 'w', '6', '4', 0, 0) { return 44; }
    if h == wt_pack('f', 'i', 't', 's', '6', '4', 0) { return 45; }
    if h == wt_pack('s', 'e', 't', '6', '4', 0, 0) { return 46; }
    // ternary 60..
    if h == wt_pack('a', 'd', 'd', 'm', 'o', 'd', 0) { return 60; }
    if h == wt_pack('m', 'u', 'l', 'm', 'o', 'd', 0) { return 61; }
    // bytes 80..
    if h == wt_pack('k', 'e', 'c', 'c', 'a', 'k', 0) { return 80; }
    if h == wt_pack('f', 'r', 'o', 'm', 'b', 'e', 0) { return 81; }
    return 0;
}

fn wt_run(op: u64, d: u64, a: u64, b: u64, n: u64) -> u64 {
    if op == 1 { return w_add(d, a, b); }
    if op == 2 { return w_sub(d, a, b); }
    if op == 3 { return w_mul(d, a, b); }
    if op == 4 { return w_div(d, a, b); }
    if op == 5 { return w_sdiv(d, a, b); }
    if op == 6 { return w_mod(d, a, b); }
    if op == 7 { return w_smod(d, a, b); }
    if op == 8 { return w_exp(d, a, b); }
    if op == 9 { return w_signext(d, a, b); }
    if op == 10 { return w_byte(d, a, b); }
    if op == 11 { return w_shl(d, a, b); }
    if op == 12 { return w_shr(d, a, b); }
    if op == 13 { return w_sar(d, a, b); }
    if op == 14 { return w_and(d, a, b); }
    if op == 15 { return w_or(d, a, b); }
    if op == 16 { return w_xor(d, a, b); }
    if op == 17 { return w_set64(d, w_lt(a, b)); }
    if op == 18 { return w_set64(d, w_gt(a, b)); }
    if op == 19 { return w_set64(d, w_slt(a, b)); }
    if op == 20 { return w_set64(d, w_sgt(a, b)); }
    if op == 21 { return w_set64(d, w_eq(a, b)); }
    if op == 40 { return w_not(d, a); }
    if op == 41 { return w_clz(d, a); }
    if op == 42 { return w_set64(d, w_is_zero(a)); }
    if op == 43 { return w_set64(d, w_bytelen(a)); }
    if op == 44 { return w_set64(d, w_low64(a)); }
    if op == 45 { return w_set64(d, w_fits64(a)); }
    if op == 46 { return w_set64(d, w_low64(a)); }
    if op == 60 { return w_addmod(d, a, b, n); }
    if op == 61 { return w_mulmod(d, a, b, n); }
    return 0;
}

// Parses the hex token src[s..e] into word w; when bytes is 1 also into
// wt_by (wt_nb bytes).
fn wt_parse(s: u64, e: u64, w: u64, bytes: u64) -> u64 {
    w_zero(w);
    if e - s == 1 && src[s] == '-' {
        if bytes != 0 {
            wt_nb = 0;
        }
        return 0;
    }
    let nd = e - s;
    let i = 0;
    while i < nd fuel 2000000 {
        let v = wt_hexval(src[s + i]);
        let p = nd - 1 - i;
        if p < 64 {
            let k = p / 16;
            store64(w + 8 * k, load64(w + 8 * k) | (v << ((p % 16) * 4)));
        }
        i = i + 1;
    }
    if bytes != 0 {
        wt_nb = nd / 2;
        i = 0;
        while i < wt_nb fuel 1000000 {
            store8(wt_by + i, wt_hexval(src[s + 2 * i]) * 16 + wt_hexval(src[s + 2 * i + 1]));
            i = i + 1;
        }
    }
    return 0;
}

fn wt_put_word(w: u64) -> u64 {
    let k = 4;
    while k > 0 fuel 4 {
        k = k - 1;
        let l = load64(w + 8 * k);
        let j = 16;
        while j > 0 fuel 16 {
            j = j - 1;
            put(wt_digit((l >> (4 * j)) & 15));
        }
    }
    return 0;
}

fn main() -> u64 {
    exec_init();
    read_all();
    wt_by = arena_alloc(1048576);
    wt_by2 = arena_alloc(64);
    let a = w_new();
    let b = w_new();
    let n = w_new();
    let d = w_new();
    let t = w_new();
    let pos = 0;
    while pos < len fuel 1048576 {
        let s = pos;
        while pos < len && src[pos] != ' ' && src[pos] != '\n' fuel 64 {
            pos = pos + 1;
        }
        let h = 0;
        let i = 0;
        while i < pos - s && i < 7 fuel 7 {
            h = h | (src[s + i] << (8 * i));
            i = i + 1;
        }
        let op = wt_opcode(h);
        let nargs = 0;
        w_zero(a);
        w_zero(b);
        w_zero(n);
        wt_nb = 0;
        while pos < len && src[pos] == ' ' fuel 8 {
            while pos < len && src[pos] == ' ' fuel 1000 {
                pos = pos + 1;
            }
            let ts = pos;
            while pos < len && src[pos] != ' ' && src[pos] != '\n' fuel 2000000 {
                pos = pos + 1;
            }
            if pos > ts {
                if nargs == 0 {
                    wt_parse(ts, pos, a, 1);
                } else if nargs == 1 {
                    wt_parse(ts, pos, b, 0);
                } else {
                    wt_parse(ts, pos, n, 0);
                }
                nargs = nargs + 1;
            }
        }
        if pos < len {
            pos = pos + 1;
        }
        if pos - s <= 1 {
            continue;
        }
        if op == 0 {
            put('?');
            put('\n');
            continue;
        }
        if op == 80 {
            keccak256(wt_by, wt_nb, wt_by2);
            i = 0;
            while i < 32 fuel 32 {
                put(wt_digit(load8(wt_by2 + i) >> 4));
                put(wt_digit(load8(wt_by2 + i) & 15));
                i = i + 1;
            }
            w_keccak(d, wt_by, 0, wt_nb);
            w_from_be(t, wt_by2, 0, 32);
            if w_eq(d, t) == 0 {
                put(' ');
                put('W');
                put('K');
            }
            put('\n');
            continue;
        }
        let bad = 0;
        if op == 81 {
            w_from_be(d, wt_by, 0, wt_nb);
        } else {
            wt_run(op, d, a, b, n);
            w_copy(t, a);
            wt_run(op, t, t, b, n);
            bad = bad | (w_eq(t, d) == 0);
            if op < 40 || op >= 60 {
                w_copy(t, b);
                wt_run(op, t, a, t, n);
                bad = bad | (w_eq(t, d) == 0);
            }
            if op >= 60 {
                w_copy(t, n);
                wt_run(op, t, a, b, t);
                bad = bad | (w_eq(t, d) == 0);
            }
        }
        wt_put_word(d);
        if bad != 0 {
            put(' ');
            put('A');
            put('L');
            put('I');
            put('A');
            put('S');
        }
        w_to_be(wt_by2, 3, d);
        w_from_be(t, wt_by2, 3, 32);
        if w_eq(t, d) == 0 {
            put(' ');
            put('T');
            put('O');
            put('B');
            put('E');
        }
        put('\n');
    }
    flush();
    return 0;
}

@legacy;
