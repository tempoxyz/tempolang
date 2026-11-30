// std::hex: hexadecimal digits and byte strings.
//
// Contract:
//   - std_hex_val(c)             c's value as a hex digit (0-9, a-f, A-F): 0..15,
//                                else 16
//   - std_hex_digit(v)           the lowercase digit of v & 15
//   - std_hex_decode(d, dn, s, sn)  the sn hex digits at s as sn / 2 bytes at d;
//                                returns sn / 2, or STD_HEX_BAD (nothing
//                                promised about d) when sn is odd, a byte is
//                                not a digit or sn / 2 > dn
//   - std_hex_encode(d, dn, s, sn)  the sn bytes at s as 2 * sn lowercase digits
//                                at d; returns 2 * sn, or STD_HEX_BAD (d
//                                untouched) when 2 * sn > dn
// Proven by tlc check0: every function @total; @span(d, dn, s, sn) on the
// buffers, so every load and store is proven inside them; the loops are
// bounded by @pre(sn <= STD_HEX_MAX).

const STD_HEX_BAD = 18446744073709551615;
const STD_HEX_MAX = 1073741824;

@total fn std_hex_val(c: u64) -> u64 {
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

@total fn std_hex_digit(v: u64) -> u64 {
    let x = v & 15;
    if x < 10 {
        return '0' + x;
    }
    return 'a' + x - 10;
}

@total @span(d, dn, s, sn) @pre(sn <= STD_HEX_MAX) fn std_hex_decode(d: u64, dn: u64, s: u64, sn: u64) -> u64 {
    if sn % 2 != 0 || sn / 2 > dn {
        return STD_HEX_BAD;
    }
    let m = sn / 2;
    let j = 0;
    while j < m fuel STD_HEX_MAX {
        let i = 2 * j;
        if i + 1 >= sn || j >= dn {
            return STD_HEX_BAD;
        }
        let h = std_hex_val(load8(s + i));
        let l = std_hex_val(load8(s + i + 1));
        if h > 15 || l > 15 {
            return STD_HEX_BAD;
        }
        store8(d + j, h * 16 + l);
        j = j + 1;
    }
    return m;
}

@total @span(d, dn, s, sn) @pre(sn <= STD_HEX_MAX) fn std_hex_encode(d: u64, dn: u64, s: u64, sn: u64) -> u64 {
    if sn > dn / 2 {
        return STD_HEX_BAD;
    }
    let i = 0;
    while i < sn fuel STD_HEX_MAX {
        let b = load8(s + i);
        let j = 2 * i;
        if j + 1 >= dn {
            return STD_HEX_BAD;
        }
        store8(d + j, std_hex_digit(b >> 4));
        store8(d + j + 1, std_hex_digit(b));
        i = i + 1;
    }
    return 2 * sn;
}
