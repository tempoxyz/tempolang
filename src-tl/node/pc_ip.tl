// node pc_ip.tl: Rust std's IP address parsing and Display as the Validator
// Config precompiles use them (pc_vc.tl's ensure_address_is_ip_port,
// pc_vc2.tl's ip.rs checks, ingress keys and migration egress), plus the
// UTF-8 handling of their string arguments.
//
// Parsing is core::net::parser's Parser over the input bytes: IPv4 is four
// decimal octets of at most 3 digits without a leading zero; IPv6 is up to
// 8 groups of at most 4 hex digits, one "::" for a run of zero groups, and
// an IPv4 tail where at least two groups remain (never before the "::");
// SocketAddr is "<ipv4>:<port>" or "[<ipv6>(%<scope>)?]:<port>", the port a
// checked u16 and the scope a checked u32, both decimal with any number of
// leading zeros. A failed piece rewinds (read_atomically), and the whole
// input must be consumed. Display is Ipv6Addr's: "::ffff:a.b.c.d" for an
// IPv4-mapped address, else RFC 5952 (lowercase hex, the first longest run
// of two or more zero groups as "::").
//
// UTF-8: ip_utf8 is str::from_utf8's verdict, ip_lossy is
// String::from_utf8_lossy (each maximal invalid prefix, Utf8Chunks, becomes
// U+FFFD). Inputs are at most VC_STRCAP (8 MiB) bytes, inside every loop's
// fuel.

const IP_FAIL = 0xffffffffffffffff;

var ip_inited: u64;
var ip_o: u64;       // parsed address: 4 octets (V4) or 16 (V6); 16..19 an IPv4 tail
var ip_port: u64;
var ip_scope: u64;
var ip_seg: u64;     // 8 IPv6 groups, 8 bytes each
var ip_tl: u64;      // the groups after "::", 8 bytes each
var ip_nv: u64;      // ip_num: the value read
var ip_gn: u64;      // ip_groups: groups read
var ip_g4: u64;      // ip_groups: 1 when an IPv4 tail ended them
var ip_bad: u64;     // ip_utf8_seq: length of the maximal invalid prefix

@total @once fn ip_init() -> u64 {
    if ip_inited == 1 {
        return 0;
    }
    ip_inited = 1;
    ip_o = nd_alloc(32);
    ip_seg = nd_alloc(64);
    ip_tl = nd_alloc(64);
    return 0;
}

// char::to_digit(radix) of byte c, or IP_FAIL.
@total fn ip_digit(c: u64, radix: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if radix == 16 {
        if c >= 97 && c <= 102 {
            return c - 87;
        }
        if c >= 65 && c <= 70 {
            return c - 55;
        }
    }
    return IP_FAIL;
}

// Parser::read_number(radix, max_digits, allow_zero_prefix) at p[i..l]: maxd
// 0 is None (checked arithmetic against max as it reads), else at most maxd
// digits and then try_from (value <= max). The index past the number with
// the value in ip_nv, or IP_FAIL.
// v never wraps: maxd caps the digits at 4, or v <= max <= 2^32 before each step.
@span(p, l) fn ip_num(p: u64, i: u64, l: u64, radix: u64, maxd: u64, allow0: u64, max: u64) -> u64 {
    let st = i;
    let nd = 0;                         // digits read: i - st
    let v = 0;
    while i < l fuel 16777216 {
        let d = ip_digit(load8(p + i), radix);
        if d == IP_FAIL {
            break;
        }
        v = wadd(wmul(v, radix), d);
        i = i + 1;
        nd = nd + 1;
        if maxd != 0 && nd > maxd {
            return IP_FAIL;
        }
        if maxd == 0 && v > max {
            return IP_FAIL;
        }
    }
    if nd == 0 {
        return IP_FAIL;
    }
    if allow0 == 0 && nd > 1 && st < l && load8(p + st) == 48 {
        return IP_FAIL;
    }
    if v > max {
        return IP_FAIL;
    }
    ip_nv = v;
    return i;
}

// Parser::read_given_char: the index past c at p[i], or IP_FAIL.
@total @span(p, l) fn ip_char(p: u64, i: u64, l: u64, c: u64) -> u64 {
    if i == IP_FAIL {
        return IP_FAIL;
    }
    if i < l && load8(p + i) == c {
        return i + 1;
    }
    return IP_FAIL;
}

// read_ipv4_addr at p[i..l] into dst[0..4]: the index past it, or IP_FAIL.
fn ip_v4(p: u64, i: u64, l: u64, dst: u64) -> u64 {
    let g = 0;
    while g < 4 fuel 4 {
        if g > 0 {
            i = ip_char(p, i, l, 46);
            if i == IP_FAIL {
                return IP_FAIL;
            }
        }
        i = ip_num(p, i, l, 10, 3, 0, 255);
        if i == IP_FAIL {
            return IP_FAIL;
        }
        store8(dst + g, ip_nv);
        g = g + 1;
    }
    return i;
}

// read_ipv6_addr's read_groups at p[i..l] into the 8-byte groups at dst, at
// most limit of them: the index past them, the count in ip_gn and whether
// an IPv4 tail ended them in ip_g4.
fn ip_groups(p: u64, i: u64, l: u64, dst: u64, limit: u64) -> u64 {
    ip_g4 = 0;
    let k = 0;
    while k < limit fuel 8 {
        if k + 1 < limit {
            let j = i;
            if k > 0 {
                j = ip_char(p, j, l, 58);
            }
            if j != IP_FAIL {
                j = ip_v4(p, j, l, ip_o + 16);
            }
            if j != IP_FAIL {
                store64(dst + 8 * k, load8(ip_o + 16) * 256 + load8(ip_o + 17));
                store64(dst + 8 * k + 8, load8(ip_o + 18) * 256 + load8(ip_o + 19));
                ip_gn = k + 2;
                ip_g4 = 1;
                return j;
            }
        }
        let j = i;
        if k > 0 {
            j = ip_char(p, j, l, 58);
        }
        if j != IP_FAIL {
            j = ip_num(p, j, l, 16, 4, 1, 0xffff);
        }
        if j == IP_FAIL {
            ip_gn = k;
            return i;
        }
        store64(dst + 8 * k, ip_nv);
        i = j;
        k = k + 1;
    }
    ip_gn = limit;
    return i;
}

// read_ipv6_addr at p[i..l] into ip_o[0..16]: the index past it, or IP_FAIL.
fn ip_v6(p: u64, i: u64, l: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        store64(ip_seg + 8 * k, 0);
        k = k + 1;
    }
    i = ip_groups(p, i, l, ip_seg, 8);
    let hs = ip_gn;
    if hs < 8 {
        if ip_g4 == 1 {
            return IP_FAIL;              // no IPv4 part before "::"
        }
        i = ip_char(p, i, l, 58);
        i = ip_char(p, i, l, 58);
        if i == IP_FAIL {
            return IP_FAIL;
        }
        i = ip_groups(p, i, l, ip_tl, 7 - hs);
        let ts = ip_gn;
        k = 0;
        while k < ts fuel 8 {
            store64(ip_seg + 8 * (8 - ts + k), load64(ip_tl + 8 * k));
            k = k + 1;
        }
    }
    k = 0;
    while k < 8 fuel 8 {
        let s = load64(ip_seg + 8 * k);
        store8(ip_o + 2 * k, s >> 8);
        store8(ip_o + 2 * k + 1, s & 255);
        k = k + 1;
    }
    return i;
}

// read_port at p[i..l] into ip_port: the index past it, or IP_FAIL.
fn ip_port_at(p: u64, i: u64, l: u64) -> u64 {
    i = ip_char(p, i, l, 58);
    if i == IP_FAIL {
        return IP_FAIL;
    }
    i = ip_num(p, i, l, 10, 0, 1, 0xffff);
    if i != IP_FAIL {
        ip_port = ip_nv;
    }
    return i;
}

// SocketAddr::from_str(p[0..l]): 4 (V4: ip_o[0..4], ip_port), 6 (V6:
// ip_o[0..16], ip_scope, ip_port) or 0 (AddrParseError).
fn ip_sock(p: u64, l: u64) -> u64 {
    ip_init();
    let i = ip_v4(p, 0, l, ip_o);
    if i != IP_FAIL {
        i = ip_port_at(p, i, l);
    }
    if i != IP_FAIL {
        // read_socket_addr_v4 matched: no V6 attempt, the rest must be empty
        if i == l {
            return 4;
        }
        return 0;
    }
    i = ip_char(p, 0, l, 91);
    if i == IP_FAIL {
        return 0;
    }
    i = ip_v6(p, i, l);
    if i == IP_FAIL {
        return 0;
    }
    // read_scope_id().unwrap_or(0)
    ip_scope = 0;
    let j = ip_char(p, i, l, 37);
    if j != IP_FAIL {
        j = ip_num(p, j, l, 10, 0, 1, 0xffffffff);
    }
    if j != IP_FAIL {
        ip_scope = ip_nv;
        i = j;
    }
    i = ip_char(p, i, l, 93);
    if i == IP_FAIL {
        return 0;
    }
    i = ip_port_at(p, i, l);
    if i == IP_FAIL || i != l {
        return 0;
    }
    return 6;
}

// IpAddr::from_str(p[0..l]): 4 (ip_o[0..4]), 6 (ip_o[0..16]) or 0.
fn ip_addr(p: u64, l: u64) -> u64 {
    ip_init();
    let i = ip_v4(p, 0, l, ip_o);
    if i != IP_FAIL {
        // read_ipv4_addr matched: no V6 attempt
        if i == l {
            return 4;
        }
        return 0;
    }
    i = ip_v6(p, 0, l);
    if i == IP_FAIL || i != l {
        return 0;
    }
    return 6;
}

// Ipv6Addr::to_ipv4_mapped of ip_o is some (::ffff:a.b.c.d): the V6 address
// IpAddr::to_canonical turns into V4.
fn ip_mapped() -> u64 {
    return hd_iszero(ip_o, 10) && load8(ip_o + 10) == 255 && load8(ip_o + 11) == 255;
}

// Decimal v (< 256) at dst: the bytes written.
fn ip_fmt_dec(dst: u64, v: u64) -> u64 {
    let n = 0;
    if v >= 100 {
        store8(dst + n, 48 + v / 100);
        n = n + 1;
    }
    if v >= 10 {
        store8(dst + n, 48 + v / 10 % 10);
        n = n + 1;
    }
    store8(dst + n, 48 + v % 10);
    return n + 1;
}

// Ipv4Addr Display of the 4 octets at o into dst: the length.
fn ip_fmt4(dst: u64, o: u64) -> u64 {
    let n = 0;
    let k = 0;
    while k < 4 fuel 4 {
        if k > 0 {
            store8(dst + n, 46);
            n = n + 1;
        }
        n = n + ip_fmt_dec(dst + n, load8(o + k));
        k = k + 1;
    }
    return n;
}

// {:x} of group v at dst: the bytes written.
@total @span(dst, 4) fn ip_fmt_hex(dst: u64, v: u64) -> u64 {
    let n = 0;
    let k = 0;
    while k < 4 && n < 4 fuel 4 {
        let d = (v >> (12 - 4 * k)) & 15;
        if d != 0 || n > 0 || k == 3 {
            if d < 10 {
                store8(dst + n, 48 + d);
            } else {
                store8(dst + n, 87 + d);
            }
            n = n + 1;
        }
        k = k + 1;
    }
    return n;
}

// Groups [a, b) of ip_o colon-separated at dst: the bytes written.
fn ip_fmt_groups(dst: u64, a: u64, b: u64) -> u64 {
    let n = 0;
    let k = a;
    while k < b fuel 8 {
        if k > a {
            store8(dst + n, 58);
            n = n + 1;
        }
        n = n + ip_fmt_hex(dst + n, load8(ip_o + 2 * k) * 256 + load8(ip_o + 2 * k + 1));
        k = k + 1;
    }
    return n;
}

// IpAddr Display of the parsed address (kind 4 or 6) into dst: the length
// (at most 39).
fn ip_fmt(dst: u64, kind: u64) -> u64 {
    if kind == 4 {
        return ip_fmt4(dst, ip_o);
    }
    if ip_mapped() {
        store8(dst, 58);
        store8(dst + 1, 58);
        store8(dst + 2, 102);
        store8(dst + 3, 102);
        store8(dst + 4, 102);
        store8(dst + 5, 102);
        store8(dst + 6, 58);
        return 7 + ip_fmt4(dst + 7, ip_o + 12);
    }
    // the first longest run of zero groups
    let ls = 0;
    let ll = 0;
    let cs = 0;
    let cl = 0;
    let k = 0;
    while k < 8 fuel 8 {
        if load8(ip_o + 2 * k) == 0 && load8(ip_o + 2 * k + 1) == 0 {
            if cl == 0 {
                cs = k;
            }
            cl = cl + 1;
            if cl > ll {
                ls = cs;
                ll = cl;
            }
        } else {
            cl = 0;
        }
        k = k + 1;
    }
    if ll > 1 {
        let n = ip_fmt_groups(dst, 0, ls);
        store8(dst + n, 58);
        store8(dst + n + 1, 58);
        n = n + 2;
        return n + ip_fmt_groups(dst + n, ls + ll, 8);
    }
    return ip_fmt_groups(dst, 0, 8);
}

// ingress_key preimage of the parsed socket address (kind 4 or 6) at dst:
// octets || port u16 be (V4), octets || scope_id u32 be || port u16 be
// (V6); the length.
fn ip_key_pre(dst: u64, kind: u64) -> u64 {
    if kind == 4 {
        hd_copy(dst, ip_o, 4);
        store8(dst + 4, (ip_port >> 8) & 255);
        store8(dst + 5, ip_port & 255);
        return 6;
    }
    hd_copy(dst, ip_o, 16);
    store8(dst + 16, (ip_scope >> 24) & 255);
    store8(dst + 17, (ip_scope >> 16) & 255);
    store8(dst + 18, (ip_scope >> 8) & 255);
    store8(dst + 19, ip_scope & 255);
    store8(dst + 20, (ip_port >> 8) & 255);
    store8(dst + 21, ip_port & 255);
    return 22;
}

// ---- UTF-8 ------------------------------------------------------------------

// The length of the valid UTF-8 sequence at p[j] (j < l), or 0 when it is
// invalid, with ip_bad the length of its maximal invalid prefix (Utf8Chunks:
// the lead byte and the continuation bytes accepted before the failure).
@span(p, l) @pre(j < l) fn ip_utf8_seq(p: u64, j: u64, l: u64) -> u64 {
    let c = load8(p + j);
    if c < 0x80 {
        return 1;
    }
    let k = 0;
    let lo = 0x80;
    let hi = 0xbf;
    if c >= 0xc2 && c <= 0xdf {
        k = 1;
    } else if c >= 0xe0 && c <= 0xef {
        k = 2;
        if c == 0xe0 {
            lo = 0xa0;
        }
        if c == 0xed {
            hi = 0x9f;
        }
    } else if c >= 0xf0 && c <= 0xf4 {
        k = 3;
        if c == 0xf0 {
            lo = 0x90;
        }
        if c == 0xf4 {
            hi = 0x8f;
        }
    } else {
        ip_bad = 1;
        return 0;
    }
    let m = l - j;
    let i = 1;
    while i <= k fuel 3 {
        if i >= m {                     // j + i >= l
            ip_bad = i;
            return 0;
        }
        if i > 1 {
            lo = 0x80;
            hi = 0xbf;
        }
        let d = load8(p + (j + i));
        if d < lo || d > hi {
            ip_bad = i;
            return 0;
        }
        i = i + 1;
    }
    return k + 1;
}

// str::from_utf8(p[0..l]).is_ok()
fn ip_utf8(p: u64, l: u64) -> u64 {
    let j = 0;
    while j < l fuel 16777216 {
        let s = ip_utf8_seq(p, j, l);
        if s == 0 {
            return 0;
        }
        j = j + s;
    }
    return 1;
}

// String::from_utf8_lossy(p[0..l]) into dst (room for 3 l bytes): the length.
fn ip_lossy(p: u64, l: u64, dst: u64) -> u64 {
    let j = 0;
    let n = 0;
    while j < l fuel 16777216 {
        let s = ip_utf8_seq(p, j, l);
        if s == 0 {
            store8(dst + n, 0xef);
            store8(dst + n + 1, 0xbf);
            store8(dst + n + 2, 0xbd);
            n = n + 3;
            j = j + ip_bad;
        } else {
            hd_copy(dst + n, p + j, s);
            n = n + s;
            j = j + s;
        }
    }
    return n;
}
@legacy;
