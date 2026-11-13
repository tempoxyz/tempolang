// P-384 / SHA-384 test driver (build: rt.tl node/pc_p384.tl
// drivers/node_pc_p384.tl; see tests/node/pc/p384.sh). Each stdin line is
//
//   V <hash48> <r48> <s48> <x48> <y48> <expected>   p384_verify (0 valid, 2 invalid)
//   H <message hex, "-" if empty> <digest48>          sha384
//
// in hex; other lines ('#' comments, blank) are skipped. Prints one line per
// case ("V <line> got <g> exp <e> ok|BAD", "H <line> ok|BAD") and the
// summaries "p384 cases=N ok=N bad=N" and "sha384 cases=N ok=N bad=N";
// returns 1 on any mismatch. With arguments "bench N" it verifies the first V
// line N times and prints the verify count.

var p384d_pos: u64;
var p384d_line: u64;
var p384d_arg: [u8; 16];
var p384d_lbl: [u8; 40] = "p384 sha384 cases= ok= bad= got exp BAD";

fn p384d_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

fn p384d_skip() -> u64 {
    while p384d_pos < len && (src[p384d_pos] == ' ' || src[p384d_pos] == '\t' || src[p384d_pos] == '\r') fuel MAX_SRC {
        p384d_pos = p384d_pos + 1;
    }
    return 0;
}

// Hex token -> bytes at dst; returns the byte count, or 1000000 if malformed.
fn p384d_hex(dst: u64) -> u64 {
    p384d_skip();
    if p384d_pos < len && src[p384d_pos] == '-' {
        p384d_pos = p384d_pos + 1;
        return 0;
    }
    let s = p384d_pos;
    while p384d_pos < len && p384d_hexv(src[p384d_pos]) < 16 fuel MAX_SRC {
        p384d_pos = p384d_pos + 1;
    }
    let n = p384d_pos - s;
    if n % 2 == 1 {
        return 1000000;
    }
    let i = 0;
    while i < n / 2 fuel MAX_SRC {
        store8(dst + i, p384d_hexv(src[s + 2 * i]) * 16 + p384d_hexv(src[s + 2 * i + 1]));
        i = i + 1;
    }
    return n / 2;
}

fn p384d_num() -> u64 {
    p384d_skip();
    let v = 0;
    while p384d_pos < len && src[p384d_pos] >= '0' && src[p384d_pos] <= '9' fuel 20 {
        v = v * 10 + src[p384d_pos] - '0';
        p384d_pos = p384d_pos + 1;
    }
    return v;
}

fn p384d_eol() -> u64 {
    while p384d_pos < len && src[p384d_pos] != '\n' fuel MAX_SRC {
        p384d_pos = p384d_pos + 1;
    }
    p384d_pos = p384d_pos + 1;
    return 0;
}

fn p384d_word(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel 40 {
        put(p384d_lbl[i]);
        i = i + 1;
    }
    return 0;
}

fn p384d_ok(good: u64) -> u64 {
    if good == 1 {
        put('o');
        put('k');
    } else {
        p384d_word(36, 39);
    }
    put('\n');
    return 0;
}

fn p384d_summary(s: u64, e: u64, total: u64, pass: u64) -> u64 {
    p384d_word(s, e);
    put(' ');
    p384d_word(12, 18);
    put_num(total);
    put(' ');
    p384d_word(19, 22);
    put_num(pass);
    put(' ');
    p384d_word(23, 27);
    put_num(total - pass);
    put('\n');
    return 0;
}

fn main() -> u64 {
    read_all();
    let m = arena_alloc(1048576);
    let h = m;
    let r = m + 48;
    let s = m + 96;
    let x = m + 144;
    let y = m + 192;
    let dg = m + 240;
    let hout = m + 304;
    let msg = m + 512;
    let nbench = 0;
    if argc() >= 3 {
        argv(2, p384d_arg, 0, 16);
        let j = 0;
        while p384d_arg[j] >= '0' && p384d_arg[j] <= '9' fuel 16 {
            nbench = nbench * 10 + p384d_arg[j] - '0';
            j = j + 1;
        }
    }
    let vt = 0;
    let vp = 0;
    let ht = 0;
    let hp = 0;
    while p384d_pos < len fuel 1000000 {
        p384d_line = p384d_line + 1;
        p384d_skip();
        let c = 0;
        if p384d_pos < len {
            c = src[p384d_pos];
        }
        p384d_pos = p384d_pos + 1;
        if c == 'V' {
            let k = p384d_hex(h) + p384d_hex(r) + p384d_hex(s) + p384d_hex(x) + p384d_hex(y);
            let exp = p384d_num();
            if k != 240 {
                exit(5);
            }
            if nbench > 0 {
                let b = 0;
                while b < nbench fuel 100000000 {
                    p384_verify(h, r, s, x, y);
                    b = b + 1;
                }
                put_num(p384_nver);
                put('\n');
                flush();
                return 0;
            }
            let got = p384_verify(h, r, s, x, y);
            vt = vt + 1;
            put('V');
            put(' ');
            put_num(p384d_line);
            put(' ');
            p384d_word(28, 31);
            put(' ');
            put_num(got);
            put(' ');
            p384d_word(32, 35);
            put(' ');
            put_num(exp);
            put(' ');
            if got == exp {
                vp = vp + 1;
                p384d_ok(1);
            } else {
                p384d_ok(0);
            }
        } else if c == 'H' {
            let mn = p384d_hex(msg);
            let dn = p384d_hex(dg);
            if mn > 500000 || dn != 48 {
                exit(5);
            }
            sha384(msg, mn, hout);
            let good = 1;
            let i = 0;
            while i < 48 fuel 48 {
                if load8(hout + i) != load8(dg + i) {
                    good = 0;
                }
                i = i + 1;
            }
            ht = ht + 1;
            hp = hp + good;
            put('H');
            put(' ');
            put_num(p384d_line);
            put(' ');
            p384d_ok(good);
        }
        p384d_pos = p384d_pos - 1;
        p384d_eol();
    }
    p384d_summary(0, 4, vt, vp);
    p384d_summary(5, 11, ht, hp);
    flush();
    if vp != vt || hp != ht || vt == 0 || ht == 0 {
        return 1;
    }
    return 0;
}
