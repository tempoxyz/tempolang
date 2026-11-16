// node/vectors.tl's get_hex (the replay's hex input, 16 digits per step
// through hex16 and the digit pairs after them) against a plain decoder: every
// even length 0..80 digits, lowercase, uppercase and mixed, with and without 0x,
// ending at a space, a newline or the end of input, at every alignment of
// the input buffer. "bad": the token on stdin must exit 5 (src-tl/tests/
// node_hex.run: a bad digit inside or after the first 16, an odd count).
// "long 20": the token into a 20-byte destination; a longer one must exit 5
// before get_hex stores past it.

var nh_rng: u64;
var nh_out: u64;
var nh_ref: u64;

fn nh_next() -> u64 {
    nh_rng = wadd(wmul(nh_rng, 6364136223846793005), 1442695040888963407);
    return nh_rng >> 33;
}

fn nh_digit(v: u64, style: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    if style == 1 || (style == 2 && nh_next() % 2 == 0) {
        return 'A' + v - 10;
    }
    return 'a' + v - 10;
}

// One case: align, prefix 0x?, n digits in style, terminator kind; 0 if ok.
fn nh_case(align: u64, pfx: u64, n: u64, style: u64, term: u64) -> u64 {
    in_len = 0;
    let i = 0;
    while i < align fuel 16 {
        inb[in_len] = ' ';
        in_len = in_len + 1;
        i = i + 1;
    }
    if pfx == 1 {
        inb[in_len] = '0';
        inb[in_len + 1] = 'x';
        in_len = in_len + 2;
    }
    i = 0;
    while i < n fuel 160 {
        let v = nh_next() % 16;
        if i % 2 == 0 {
            store8(nh_ref + i / 2, v * 16);
        } else {
            store8(nh_ref + i / 2, load8(nh_ref + i / 2) + v);
        }
        inb[in_len] = nh_digit(v, style);
        in_len = in_len + 1;
        i = i + 1;
    }
    if term == 1 {
        inb[in_len] = ' ';
        in_len = in_len + 1;
        inb[in_len] = 'x';
        in_len = in_len + 1;
    } else if term == 2 {
        inb[in_len] = '\n';
        in_len = in_len + 1;
    }
    ip = 0;
    // cap is the token's own length: get_hex fills it and stores nothing past it
    store8(nh_out + n / 2, 0xa5);
    let got = get_hex(nh_out, n / 2);
    if got != n / 2 {
        return 1;
    }
    if load8(nh_out + n / 2) != 0xa5 {
        return 4;
    }
    i = 0;
    while i < n / 2 fuel 80 {
        if load8(nh_out + i) != load8(nh_ref + i) {
            return 2;
        }
        i = i + 1;
    }
    // the token's end is where the next read starts
    if term == 1 && inb[ip] != ' ' {
        return 3;
    }
    return 0;
}

fn main() -> u64 {
    nh_out = arena_alloc(256);
    nh_ref = arena_alloc(256);
    if argc() == 2 {
        read_in();
        ip = 0;
        get_tag();
        get_hex(nh_out, 256);
        return 0;
    }
    // "long 20": the token into a 20-byte destination (exit 5 past it)
    if argc() == 3 {
        read_in();
        ip = 0;
        get_tag();
        if get_hex(nh_out, 20) > 20 {
            return 1;
        }
        return 0;
    }
    nh_rng = 7;
    let cases = 0;
    let n = 0;
    while n <= 80 fuel 81 {
        let align = 0;
        while align < 8 fuel 8 {
            let k = 0;
            while k < 18 fuel 18 {
                // an empty token before a space would read the next word
                let e = 0;
                if n > 0 || k / 6 != 1 {
                    e = nh_case(align, k % 2, n, (k / 2) % 3, k / 6);
                    cases = cases + 1;
                }
                if e != 0 {
                    put_num(n);
                    put(' ');
                    put_num(align);
                    put(' ');
                    put_num(k);
                    put(' ');
                    put_num(e);
                    put('\n');
                    flush();
                    return 1;
                }
                k = k + 1;
            }
            align = align + 1;
        }
        n = n + 2;
    }
    put_num(cases);
    put('\n');
    flush();
    return 0;
}
@legacy;
