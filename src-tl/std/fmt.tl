// std::fmt: formatted output on the runtime's buffered stdout (rt.tl's put,
// put_num and flush, which every program links first).
//
// Contract:
//   - put(c), put_num(v), flush()    rt.tl's: one byte, v in decimal, write out
//   - std_fmt_hex(v, w)              v in lowercase hex, at least w digits
//                                    (zero-padded; w above 16 counts as 16)
//   - std_fmt_dec(v, w)              v in decimal, right-aligned in w columns
//                                    (space-padded; w above 20 counts as 20)
//   - std_fmt_bytes(b, n)            the n bytes at b as they are
//   - std_fmt_hexbytes(b, n)         the n bytes at b as 2 * n lowercase digits
// Proven by tlc check0: every function @total; @span(b, n) on the byte
// output, @pre(n <= STD_FMT_MAX) bounding its loops.

use std::hex;

const STD_FMT_MAX = 17179869184;

@total fn std_fmt_hex(v: u64, w: u64) -> u64 {
    let nd = 1;
    while nd < 16 fuel 16 {
        if (v >> (4 * nd)) == 0 {
            break;
        }
        nd = nd + 1;
    }
    if w > nd && w <= 16 {
        nd = w;
    } else if w > 16 {
        nd = 16;
    }
    let k = nd;
    while k > 0 fuel 16 {
        k = k - 1;
        put(std_hex_digit(v >> (4 * k)));
    }
    return 0;
}

@total fn std_fmt_dec(v: u64, w: u64) -> u64 {
    let nd = 1;
    let x = v / 10;
    while x != 0 && nd < 20 fuel 20 {
        nd = nd + 1;
        x = x / 10;
    }
    let p = nd;
    while p < w && p < 20 fuel 20 {
        put(' ');
        p = p + 1;
    }
    put_num(v);
    return 0;
}

@total @span(b, n) @pre(n <= STD_FMT_MAX) fn std_fmt_bytes(b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_FMT_MAX {
        put(load8(b + i));
        i = i + 1;
    }
    return 0;
}

@total @span(b, n) @pre(n <= STD_FMT_MAX) fn std_fmt_hexbytes(b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel STD_FMT_MAX {
        let c = load8(b + i);
        put(std_hex_digit(c >> 4));
        put(std_hex_digit(c));
        i = i + 1;
    }
    return 0;
}
