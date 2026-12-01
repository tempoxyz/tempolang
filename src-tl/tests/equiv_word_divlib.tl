// equiv_word_divlib.tl: the case runners the equiv_word_div* and
// equiv_word_sdiv* drivers share (no main). ed_case checks exec/word.tl's
// w_div and w_mod on the words in ed_a, ed_b against ew_udivmod
// (equiv_word_lib.tl: binary long division, x / 0 = x % 0 = 0); eq_case
// checks w_sdiv and w_smod on eq_a, eq_b against eq_ref: with |x| = x or
// -x as bit 255 of x is 0 or 1, SDIV(a, b) = |a| / |b| negated when exactly
// one of a, b is negative, SMOD(a, b) = |a| % |b| negated when a is
// negative, both 0 when b = 0 (so -2^255 / -1 = -2^255; all mod 2^256).
// Each runs both functions with a garbage destination and, when alias is
// 1, also with the destination aliasing each operand; on a mismatch it
// prints the inputs and outputs and returns 1. Also the operand sets:
// ed_word (the 1,296 limb-edge words), ed_near (2^k - 1, 2^k + 1),
// ed_v64 (191 u64 edges) and eq_negd (-(2^k), -(2^k + 1)).

var ed_a: [u8; 32];
var ed_b: [u8; 32];
var ed_q: [u8; 32];
var ed_r: [u8; 32];
var ed_d: [u8; 32];
var ed_t: [u8; 32];
var ed_u: [u8; 32];

var ed_n0: [u8; 32] = "equiv w_div";
var ed_n1: [u8; 32] = "equiv w_mod";
var ed_ka: [u8; 8] = "a";
var ed_kb: [u8; 8] = "b";
var ed_kf: [u8; 8] = "fast";
var ed_kfa: [u8; 16] = "fast(d=a)";
var ed_kfb: [u8; 16] = "fast(d=b)";
var ed_kr: [u8; 8] = "ref";

// The six limb values: 0, 1, 2^32 - 1, 2^32, 2^63, 2^64 - 1.
@total fn ed_lim(e: u64) -> u64 {
    if e == 0 {
        return 0;
    }
    if e == 1 {
        return 1;
    }
    if e == 2 {
        return 4294967295;
    }
    if e == 3 {
        return 4294967296;
    }
    if e == 4 {
        return 9223372036854775808;
    }
    return 18446744073709551615;
}

// Limb-edge word i of the 1,296: limb k is ed_lim((i / 6^k) % 6).
@span(d, 32) fn ed_word(i: u64, d: u64) -> u64 {
    return ew_set4(d, ed_lim(i % 6), ed_lim((i / 6) % 6), ed_lim((i / 36) % 6), ed_lim((i / 216) % 6));
}

// Divisor i of the 510: 2^k - 1 (i even) or 2^k + 1, k = i / 2 + 1.
@span(d, 32) fn ed_near(i: u64, d: u64) -> u64 {
    let k = (i / 2 + 1) & 255;
    ew_set4(d, 0, 0, 0, 0);
    if (i & 1) == 0 {
        let j = 0;
        while j < k fuel 256 {
            ew_setbit(d, j);
            j = j + 1;
        }
        return 0;
    }
    ew_setbit(d, k);
    return ew_setbit(d, 0);
}

// u64 value i of the 191: 0, 2^64 - 1, then 2^k - 1, 2^k, 2^k + 1 for k = 1..63.
@total fn ed_v64(i: u64) -> u64 {
    if i == 0 {
        return 0;
    }
    if i == 1 {
        return 18446744073709551615;
    }
    let k = (i - 2) / 3 + 1;
    let p = 1 << (k & 63);
    let m = (i - 2) % 3;
    if m == 0 {
        return wsub(p, 1);
    }
    if m == 1 {
        return p;
    }
    return wadd(p, 1);
}

@span(d, 32, a, 32, b, 32) fn ed_fast(op: u64, d: u64, a: u64, b: u64) -> u64 {
    if op == 0 {
        return w_div(d, a, b);
    }
    return w_mod(d, a, b);
}

// One case: both functions against the reference, each with a garbage
// destination and, when alias is 1, also aliasing the dividend and the
// divisor; 0 when all agree.
fn ed_case(alias: u64) -> u64 {
    let a = bufaddr(ed_a);
    let b = bufaddr(ed_b);
    let q = bufaddr(ed_q);
    let r = bufaddr(ed_r);
    let d = bufaddr(ed_d);
    let t = bufaddr(ed_t);
    let u = bufaddr(ed_u);
    ew_udivmod(q, r, a, b);
    let op = 0;
    while op < 2 fuel 2 {
        ew_junk(d);
        ed_fast(op, d, a, b);
        if alias != 0 {
            ew_cp(t, a);
            ed_fast(op, t, t, b);
            ew_cp(u, b);
            ed_fast(op, u, a, u);
        } else {
            ew_cp(t, d);
            ew_cp(u, d);
        }
        let ok = 0;
        if op == 0 {
            ok = ew_same(d, q) & ew_same(t, q) & ew_same(u, q);
        } else {
            ok = ew_same(d, r) & ew_same(t, r) & ew_same(u, r);
        }
        if ok == 0 {
            if op == 0 {
                ew_bad(bufaddr(ed_n0), 32);
            } else {
                ew_bad(bufaddr(ed_n1), 32);
            }
            ew_field(bufaddr(ed_ka), 8, a);
            ew_field(bufaddr(ed_kb), 8, b);
            ew_field(bufaddr(ed_kf), 8, d);
            if alias != 0 {
                ew_field(bufaddr(ed_kfa), 16, t);
                ew_field(bufaddr(ed_kfb), 16, u);
            }
            if op == 0 {
                ew_field(bufaddr(ed_kr), 8, q);
            } else {
                ew_field(bufaddr(ed_kr), 8, r);
            }
            return ew_end();
        }
        op = op + 1;
    }
    return 0;
}


var eq_a: [u8; 32];
var eq_b: [u8; 32];
var eq_ua: [u8; 32];
var eq_ub: [u8; 32];
var eq_q: [u8; 32];
var eq_r: [u8; 32];
var eq_d: [u8; 32];
var eq_t: [u8; 32];
var eq_u: [u8; 32];

var eq_n0: [u8; 32] = "equiv w_sdiv";
var eq_n1: [u8; 32] = "equiv w_smod";
var eq_ka: [u8; 8] = "a";
var eq_kb: [u8; 8] = "b";
var eq_kf: [u8; 8] = "fast";
var eq_kfa: [u8; 16] = "fast(d=a)";
var eq_kfb: [u8; 16] = "fast(d=b)";
var eq_kr: [u8; 8] = "ref";

// Divisor i of the 510: -(2^k) (i even) or -(2^k + 1), k = i / 2 + 1.
@span(d, 32) fn eq_negd(i: u64, d: u64) -> u64 {
    let k = (i / 2 + 1) & 255;
    ew_set4(d, (i & 1), 0, 0, 0);
    ew_setbit(d, k);
    return ew_negw(d, d);
}

// The reference: q = SDIV(a, b), r = SMOD(a, b).
@span(q, 32, r, 32, a, 32, b, 32) fn eq_ref(q: u64, r: u64, a: u64, b: u64) -> u64 {
    let ua = bufaddr(eq_ua);
    let ub = bufaddr(eq_ub);
    let sa = ew_bit(a, 255);
    let sb = ew_bit(b, 255);
    ew_cp(ua, a);
    if sa != 0 {
        ew_negw(ua, a);
    }
    ew_cp(ub, b);
    if sb != 0 {
        ew_negw(ub, b);
    }
    ew_udivmod(q, r, ua, ub);
    if sa != sb {
        ew_negw(q, q);
    }
    if sa != 0 {
        ew_negw(r, r);
    }
    return 0;
}

@span(d, 32, a, 32, b, 32) fn eq_fast(op: u64, d: u64, a: u64, b: u64) -> u64 {
    if op == 0 {
        return w_sdiv(d, a, b);
    }
    return w_smod(d, a, b);
}

fn eq_case(alias: u64) -> u64 {
    let a = bufaddr(eq_a);
    let b = bufaddr(eq_b);
    let q = bufaddr(eq_q);
    let r = bufaddr(eq_r);
    let d = bufaddr(eq_d);
    let t = bufaddr(eq_t);
    let u = bufaddr(eq_u);
    eq_ref(q, r, a, b);
    let op = 0;
    while op < 2 fuel 2 {
        ew_junk(d);
        eq_fast(op, d, a, b);
        if alias != 0 {
            ew_cp(t, a);
            eq_fast(op, t, t, b);
            ew_cp(u, b);
            eq_fast(op, u, a, u);
        } else {
            ew_cp(t, d);
            ew_cp(u, d);
        }
        let ok = 0;
        if op == 0 {
            ok = ew_same(d, q) & ew_same(t, q) & ew_same(u, q);
        } else {
            ok = ew_same(d, r) & ew_same(t, r) & ew_same(u, r);
        }
        if ok == 0 {
            if op == 0 {
                ew_bad(bufaddr(eq_n0), 32);
            } else {
                ew_bad(bufaddr(eq_n1), 32);
            }
            ew_field(bufaddr(eq_ka), 8, a);
            ew_field(bufaddr(eq_kb), 8, b);
            ew_field(bufaddr(eq_kf), 8, d);
            if alias != 0 {
                ew_field(bufaddr(eq_kfa), 16, t);
                ew_field(bufaddr(eq_kfb), 16, u);
            }
            if op == 0 {
                ew_field(bufaddr(eq_kr), 8, q);
            } else {
                ew_field(bufaddr(eq_kr), 8, r);
            }
            return ew_end();
        }
        op = op + 1;
    }
    return 0;
}
