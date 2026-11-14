// Line-oriented stdin reading shared by tl-store's vector drivers: the
// whole input in one buffer, space-separated tokens, hex decoding, and a
// buffered stdout. Prefix mv_.

const MV_IN = 33554432;
var mv_in: [u8; MV_IN];
var mv_len: u64;
var mv_pos: u64;
var mv_name_s: u64;
var mv_name_e: u64;
var mv_kb: u64;
var mv_vb: u64;
var mv_tok_s: u64;
var mv_tok_e: u64;
var mv_obuf: [u8; 4096];
var mv_on: u64;

fn mv_put(c: u64) -> u64 {
    if mv_on == 4096 {
        write(1, mv_obuf, 0, mv_on);
        mv_on = 0;
    }
    mv_obuf[mv_on] = c;
    mv_on = mv_on + 1;
    return 0;
}

fn mv_flush() -> u64 {
    write(1, mv_obuf, 0, mv_on);
    mv_on = 0;
    return 0;
}

fn mv_puts(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel 1099511627776 {
        mv_put(mv_in[i]);
        i = i + 1;
    }
    return 0;
}

fn mv_num(v: u64) -> u64 {
    if v >= 10 {
        mv_num(v / 10);
    }
    mv_put('0' + v % 10);
    return 0;
}

fn mv_hexout(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { mv_put('0' + h); } else { mv_put('a' + h - 10); }
        if l < 10 { mv_put('0' + l); } else { mv_put('a' + l - 10); }
        i = i + 1;
    }
    return 0;
}

fn mv_read_all() -> u64 {
    while 1 fuel 1099511627776 {
        let r = read(0, mv_in, mv_len, MV_IN - mv_len);
        if r == 0 {
            break;
        }
        if r > MV_IN {
            exit(2);
        }
        mv_len = mv_len + r;
        if mv_len == MV_IN {
            exit(3);
        }
    }
    return 0;
}

fn mv_skip_sp() -> u64 {
    while mv_pos < mv_len fuel 1099511627776 {
        if mv_in[mv_pos] != ' ' && mv_in[mv_pos] != '\t' && mv_in[mv_pos] != '\r' {
            break;
        }
        mv_pos = mv_pos + 1;
    }
    return 0;
}

// Next space-separated token on the line into mv_tok_s..mv_tok_e.
fn mv_tok() -> u64 {
    mv_skip_sp();
    mv_tok_s = mv_pos;
    while mv_pos < mv_len fuel 1099511627776 {
        let c = mv_in[mv_pos];
        if c == ' ' || c == '\n' || c == '\t' || c == '\r' {
            break;
        }
        mv_pos = mv_pos + 1;
    }
    mv_tok_e = mv_pos;
    return mv_tok_e - mv_tok_s;
}

fn mv_eol() -> u64 {
    while mv_pos < mv_len fuel 1099511627776 {
        if mv_in[mv_pos] == '\n' {
            mv_pos = mv_pos + 1;
            break;
        }
        mv_pos = mv_pos + 1;
    }
    return 0;
}

fn mv_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return c - 'a' + 10; }
    if c >= 'A' && c <= 'F' { return c - 'A' + 10; }
    exit(4);
    return 0;
}

// Decode the current token as hex (optional 0x, "-" is empty, odd length
// gets a leading zero nibble) into dst; returns the byte count.
fn mv_unhex(dst: u64) -> u64 {
    let s = mv_tok_s;
    let e = mv_tok_e;
    if e - s == 1 && mv_in[s] == '-' {
        return 0;
    }
    if e - s >= 2 && mv_in[s] == '0' && (mv_in[s + 1] == 'x' || mv_in[s + 1] == 'X') {
        s = s + 2;
    }
    let n = e - s;
    let o = 0;
    if n % 2 == 1 {
        store8(dst, mv_hexv(mv_in[s]));
        s = s + 1;
        o = 1;
    }
    while s < e fuel 1099511627776 {
        store8(dst + o, (mv_hexv(mv_in[s]) << 4) | mv_hexv(mv_in[s + 1]));
        s = s + 2;
        o = o + 1;
    }
    return o;
}

@legacy;
