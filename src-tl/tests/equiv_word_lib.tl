// equiv_word_lib.tl: shared pieces of the equiv_word_* drivers (proofs that
// exec/word.tl's 256-bit word functions equal simple references, over
// enumerated domains). Words are four u64 limbs, little-endian, as in
// word.tl. This file holds bit access, word printing, the success and
// mismatch lines, the value-word set ew_val (EW_NV words), the shift-word
// set ew_shw (EW_NS words), and the references the drivers share: binary
// long division (ew_udivmod), two's complement negation (ew_negw), a
// schoolbook product over 16-bit digits (ew_mulref) and a bit-at-a-time
// 512-bit reduction (ew_modref). It calls nothing in word.tl.

const EW_ONES = 18446744073709551615;

var ew_hexd: [u8; 16] = "0123456789abcdef";

// ---- bits and limbs ----

@span(a, 32) @pre(i < 256) fn ew_bit(a: u64, i: u64) -> u64 {
    return (load64(a + 8 * (i >> 6)) >> (i & 63)) & 1;
}

@span(d, 32) @pre(i < 256) fn ew_setbit(d: u64, i: u64) -> u64 {
    let p = d + 8 * (i >> 6);
    store64(p, load64(p) | (1 << (i & 63)));
    return 0;
}

@span(d, 32) fn ew_set4(d: u64, l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    store64(d, l0);
    store64(d + 8, l1);
    store64(d + 16, l2);
    store64(d + 24, l3);
    return 0;
}

@span(d, 32, a, 32) fn ew_cp(d: u64, a: u64) -> u64 {
    return ew_set4(d, load64(a), load64(a + 8), load64(a + 16), load64(a + 24));
}

@span(a, 32, b, 32) fn ew_same(a: u64, b: u64) -> u64 {
    if load64(a) != load64(b) || load64(a + 8) != load64(b + 8) {
        return 0;
    }
    if load64(a + 16) != load64(b + 16) || load64(a + 24) != load64(b + 24) {
        return 0;
    }
    return 1;
}

// A destination full of garbage, so every limb must be written.
@span(d, 32) fn ew_junk(d: u64) -> u64 {
    return ew_set4(d, 0xdeadbeefdeadbeef, 0x0123456789abcdef, 0xfedcba9876543210, 0xa5a5a5a55a5a5a5a);
}

@total fn ew_mix(x: u64) -> u64 {
    let z = wadd(x, 11400714819323198485);
    z = wmul(z ^ (z >> 30), 13787848793156543929);
    z = wmul(z ^ (z >> 27), 10723151780598845931);
    return z ^ (z >> 31);
}

// ---- printing ----

@span(p, n) fn ew_puts(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 256 fuel 256 {
        let c = load8(p + i);
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

// 0x and 64 hex digits, most significant first.
@span(a, 32) fn ew_putw(a: u64) -> u64 {
    put('0');
    put('x');
    let k = 0;
    while k < 4 fuel 4 {
        let l = load64(a + 8 * (3 - k));
        let j = 0;
        while j < 16 fuel 16 {
            put(ew_hexd[(l >> (60 - 4 * j)) & 15]);
            j = j + 1;
        }
        k = k + 1;
    }
    return 0;
}

var ew_t_ok1: [u8; 8] = " (";
var ew_t_ok2: [u8; 16] = " cases)";
var ew_t_bad: [u8; 16] = ": MISMATCH";

// The success line: the text at p, then " (N cases)".
@span(p, n) fn ew_ok(p: u64, n: u64, cases: u64) -> u64 {
    ew_puts(p, n);
    ew_puts(bufaddr(ew_t_ok1), 8);
    put_num(cases);
    ew_puts(bufaddr(ew_t_ok2), 16);
    put('\n');
    flush();
    return 0;
}

// "<name>: MISMATCH" starts a counterexample; ew_field adds " key=word",
// ew_fnum " key=number", ew_end ends the line.
@span(p, n) fn ew_bad(p: u64, n: u64) -> u64 {
    ew_puts(p, n);
    return ew_puts(bufaddr(ew_t_bad), 16);
}

@span(k, n, a, 32) fn ew_field(k: u64, n: u64, a: u64) -> u64 {
    put(' ');
    ew_puts(k, n);
    put('=');
    return ew_putw(a);
}

@span(k, n) fn ew_fnum(k: u64, n: u64, v: u64) -> u64 {
    put(' ');
    ew_puts(k, n);
    put('=');
    return put_num(v);
}

fn ew_end() -> u64 {
    put('\n');
    flush();
    return 1;
}

// ---- the value words ----
//
// EW_NV words, by index i:
//   0            0
//   1            2^256 - 1
//   2..257       2^k, k = i - 2 (every single-bit word)
//   258..512     2^k + 2^255, k = i - 258 in 0..254 (the sign bit beside each other bit)
//   513..767     2^k - 1, k = i - 512 in 1..255 (every low mask)
//   768..777     0x55.., 0xaa.., 0x0f.., 0xf0.., 0x00ff.., the bytes 0x1f..0x00
//                (byte j = j), its complement, 2^63 in every limb, 1 in every
//                limb, 2^63 - 1 in every limb
//   778..785     eight fixed pseudo-random words (ew_mix of their index)
const EW_NV = 786;

@span(d, 32) fn ew_val(i: u64, d: u64) -> u64 {
    ew_set4(d, 0, 0, 0, 0);
    if i == 0 {
        return 0;
    }
    if i == 1 {
        return ew_set4(d, EW_ONES, EW_ONES, EW_ONES, EW_ONES);
    }
    if i < 258 {
        return ew_setbit(d, i - 2);
    }
    if i < 513 {
        ew_setbit(d, 255);
        return ew_setbit(d, i - 258);
    }
    if i < 768 {
        let k = i - 512;
        let j = 0;
        while j < k && j < 256 fuel 256 {
            ew_setbit(d, j);
            j = j + 1;
        }
        return 0;
    }
    if i == 768 {
        return ew_set4(d, 0x5555555555555555, 0x5555555555555555, 0x5555555555555555, 0x5555555555555555);
    }
    if i == 769 {
        return ew_set4(d, 0xaaaaaaaaaaaaaaaa, 0xaaaaaaaaaaaaaaaa, 0xaaaaaaaaaaaaaaaa, 0xaaaaaaaaaaaaaaaa);
    }
    if i == 770 {
        return ew_set4(d, 0x0f0f0f0f0f0f0f0f, 0x0f0f0f0f0f0f0f0f, 0x0f0f0f0f0f0f0f0f, 0x0f0f0f0f0f0f0f0f);
    }
    if i == 771 {
        return ew_set4(d, 0xf0f0f0f0f0f0f0f0, 0xf0f0f0f0f0f0f0f0, 0xf0f0f0f0f0f0f0f0, 0xf0f0f0f0f0f0f0f0);
    }
    if i == 772 {
        return ew_set4(d, 0x00ff00ff00ff00ff, 0x00ff00ff00ff00ff, 0x00ff00ff00ff00ff, 0x00ff00ff00ff00ff);
    }
    if i == 773 {
        return ew_set4(d, 0x0706050403020100, 0x0f0e0d0c0b0a0908, 0x1716151413121110, 0x1f1e1d1c1b1a1918);
    }
    if i == 774 {
        return ew_set4(d, 0xf8f9fafbfcfdfeff, 0xf0f1f2f3f4f5f6f7, 0xe8e9eaebecedeeef, 0xe0e1e2e3e4e5e6e7);
    }
    if i == 775 {
        return ew_set4(d, 0x8000000000000000, 0x8000000000000000, 0x8000000000000000, 0x8000000000000000);
    }
    if i == 776 {
        return ew_set4(d, 1, 1, 1, 1);
    }
    if i == 777 {
        return ew_set4(d, 0x7fffffffffffffff, 0x7fffffffffffffff, 0x7fffffffffffffff, 0x7fffffffffffffff);
    }
    let s = wmul(i, 4);
    return ew_set4(d, ew_mix(s), ew_mix(wadd(s, 1)), ew_mix(wadd(s, 2)), ew_mix(wadd(s, 3)));
}

// ---- the shift (index) words ----
//
// EW_NS words, by index i: 0..511 the number i; then 2^64 - 1, 2^64,
// 2^64 + 1, 2^64 + 5, 2^128, 2^128 + 3, 2^192, 2^192 + 255, 2^255,
// 2^255 + 1, 2^256 - 1, 2^32, 2^63, 2^63 + 7: every amount below 512, and
// words of 512 or more through each limb (a high limb set beside a small
// low limb among them).
const EW_NS = 526;

@span(d, 32) fn ew_shw(i: u64, d: u64) -> u64 {
    if i < 512 {
        return ew_set4(d, i, 0, 0, 0);
    }
    let j = i - 512;
    if j == 0 { return ew_set4(d, EW_ONES, 0, 0, 0); }
    if j == 1 { return ew_set4(d, 0, 1, 0, 0); }
    if j == 2 { return ew_set4(d, 1, 1, 0, 0); }
    if j == 3 { return ew_set4(d, 5, 1, 0, 0); }
    if j == 4 { return ew_set4(d, 0, 0, 1, 0); }
    if j == 5 { return ew_set4(d, 3, 0, 1, 0); }
    if j == 6 { return ew_set4(d, 0, 0, 0, 1); }
    if j == 7 { return ew_set4(d, 255, 0, 0, 1); }
    if j == 8 { return ew_set4(d, 0, 0, 0, 0x8000000000000000); }
    if j == 9 { return ew_set4(d, 1, 0, 0, 0x8000000000000000); }
    if j == 10 { return ew_set4(d, EW_ONES, EW_ONES, EW_ONES, EW_ONES); }
    if j == 11 { return ew_set4(d, 4294967296, 0, 0, 0); }
    if j == 12 { return ew_set4(d, 0x8000000000000000, 0, 0, 0); }
    return ew_set4(d, 0x8000000000000007, 0, 0, 0);
}

// The word a as an amount: its value when below 512, else 512 (a shift or
// index of 512 or more acts as 512 does in every reference here).
@span(a, 32) fn ew_amount(a: u64) -> u64 {
    if load64(a + 8) != 0 || load64(a + 16) != 0 || load64(a + 24) != 0 {
        return 512;
    }
    let v = load64(a);
    if v >= 512 {
        return 512;
    }
    return v;
}

// ---- reference division ----
//
// q = a / b and r = a % b by binary long division, one bit of a at a time
// from bit 255 down (shift r left, bring the bit in, subtract b when
// r >= b and set the quotient bit). b = 0 gives q = r = 0 (EVM DIV/MOD).
// r stays below b, so r << 1 fits in 257 bits: the bit shifted out (c)
// means r >= b, and r - b then fits in 256 bits again. Two shortcuts that
// give what the loop would: a < b is q = 0, r = a; and the loop starts at
// a's top set bit (above it r stays 0, which is below b).
@span(q, 32, r, 32, a, 32, b, 32) fn ew_udivmod(q: u64, r: u64, a: u64, b: u64) -> u64 {
    let b0 = load64(b);
    let b1 = load64(b + 8);
    let b2 = load64(b + 16);
    let b3 = load64(b + 24);
    let a0 = load64(a);
    let a1 = load64(a + 8);
    let a2 = load64(a + 16);
    let a3 = load64(a + 24);
    let q0 = 0;
    let q1 = 0;
    let q2 = 0;
    let q3 = 0;
    let r0 = 0;
    let r1 = 0;
    let r2 = 0;
    let r3 = 0;
    if (b0 | b1 | b2 | b3) == 0 {
        ew_set4(q, 0, 0, 0, 0);
        return ew_set4(r, 0, 0, 0, 0);
    }
    let lt = 0;
    if a3 != b3 {
        lt = a3 < b3;
    } else if a2 != b2 {
        lt = a2 < b2;
    } else if a1 != b1 {
        lt = a1 < b1;
    } else {
        lt = a0 < b0;
    }
    if lt != 0 {
        ew_set4(q, 0, 0, 0, 0);
        return ew_set4(r, a0, a1, a2, a3);
    }
    // a >= b > 0: i = 1 + the index of a's top set bit
    let i = 256;
    while i > 0 && ew_bit(a, i - 1) == 0 fuel 256 {
        i = i - 1;
    }
    while i > 0 fuel 256 {
        i = i - 1;
        let k = i >> 6;
        let ai = a0;
        if k == 1 {
            ai = a1;
        } else if k == 2 {
            ai = a2;
        } else if k == 3 {
            ai = a3;
        }
        let c = r3 >> 63;
        r3 = (r3 << 1) | (r2 >> 63);
        r2 = (r2 << 1) | (r1 >> 63);
        r1 = (r1 << 1) | (r0 >> 63);
        r0 = (r0 << 1) | ((ai >> (i & 63)) & 1);
        let ge = c;
        if ge == 0 {
            ge = 1;
            if r3 != b3 {
                ge = r3 > b3;
            } else if r2 != b2 {
                ge = r2 > b2;
            } else if r1 != b1 {
                ge = r1 > b1;
            } else if r0 != b0 {
                ge = r0 > b0;
            }
        }
        if ge != 0 {
            let w0 = r0 < b0;
            r0 = wsub(r0, b0);
            let t1 = wsub(r1, b1);
            let w1 = (r1 < b1) | (t1 < w0);
            r1 = wsub(t1, w0);
            let t2 = wsub(r2, b2);
            let w2 = (r2 < b2) | (t2 < w1);
            r2 = wsub(t2, w1);
            r3 = wsub(wsub(r3, b3), w2);
            let qb = 1 << (i & 63);
            if k == 0 {
                q0 = q0 | qb;
            } else if k == 1 {
                q1 = q1 | qb;
            } else if k == 2 {
                q2 = q2 | qb;
            } else {
                q3 = q3 | qb;
            }
        }
    }
    ew_set4(q, q0, q1, q2, q3);
    return ew_set4(r, r0, r1, r2, r3);
}

// d = 2^256 - a (two's complement: every bit flipped, plus one).
@span(d, 32, a, 32) fn ew_negw(d: u64, a: u64) -> u64 {
    let x0 = load64(a) ^ EW_ONES;
    let x1 = load64(a + 8) ^ EW_ONES;
    let x2 = load64(a + 16) ^ EW_ONES;
    let x3 = load64(a + 24) ^ EW_ONES;
    let s0 = wadd(x0, 1);
    let c = s0 == 0;
    let s1 = wadd(x1, c);
    c = c & (s1 == 0);
    let s2 = wadd(x2, c);
    c = c & (s2 == 0);
    return ew_set4(d, s0, s1, s2, wadd(x3, c));
}

// ---- reference product ----
//
// lo, hi = the 512-bit product a * b, schoolbook over 16-bit digits: every
// digit product is below 2^32, each column of at most 16 of them sums in a
// u64, and one pass turns the columns into 16-bit digits.
var ew_da: [u64; 16];
var ew_db: [u64; 16];
var ew_col: [u64; 32];

@span(a, 32) fn ew_digits(which: u64, a: u64) -> u64 {
    let k = 0;
    while k < 16 fuel 16 {
        let v = (load64(a + 8 * (k >> 2)) >> (16 * (k & 3))) & 65535;
        if which == 0 {
            ew_da[k] = v;
        } else {
            ew_db[k] = v;
        }
        k = k + 1;
    }
    return 0;
}

@span(lo, 32, hi, 32, a, 32, b, 32) fn ew_mulref(lo: u64, hi: u64, a: u64, b: u64) -> u64 {
    ew_digits(0, a);
    ew_digits(1, b);
    let k = 0;
    while k < 32 fuel 32 {
        ew_col[k] = 0;
        k = k + 1;
    }
    let i = 0;
    while i < 16 fuel 16 {
        let x = ew_da[i];
        let j = 0;
        while j < 16 fuel 16 {
            let p = (x & 65535) * (ew_db[j] & 65535);
            ew_col[i + j] = wadd(ew_col[i + j], p);
            j = j + 1;
        }
        i = i + 1;
    }
    let carry = 0;
    let l0 = 0;
    let l1 = 0;
    let l2 = 0;
    let l3 = 0;
    let h0 = 0;
    let h1 = 0;
    let h2 = 0;
    let h3 = 0;
    k = 0;
    while k < 32 fuel 32 {
        let s = wadd(ew_col[k], carry);
        let dg = (s & 65535) << (16 * (k & 3));
        carry = s >> 16;
        let m = k >> 2;
        if m == 0 {
            l0 = l0 | dg;
        } else if m == 1 {
            l1 = l1 | dg;
        } else if m == 2 {
            l2 = l2 | dg;
        } else if m == 3 {
            l3 = l3 | dg;
        } else if m == 4 {
            h0 = h0 | dg;
        } else if m == 5 {
            h1 = h1 | dg;
        } else if m == 6 {
            h2 = h2 | dg;
        } else {
            h3 = h3 | dg;
        }
        k = k + 1;
    }
    ew_set4(lo, l0, l1, l2, l3);
    return ew_set4(hi, h0, h1, h2, h3);
}

// ---- reference reduction ----
//
// r = (hi * 2^256 + lo) mod n, one bit at a time from bit 511 down (shift
// r left, bring the bit in, subtract n when r >= n); 0 when n = 0 (EVM
// ADDMOD / MULMOD). As in ew_udivmod, a bit shifted out of r means r >= n.
@span(r, 32, lo, 32, hi, 32, n, 32) fn ew_modref(r: u64, lo: u64, hi: u64, n: u64) -> u64 {
    let n0 = load64(n);
    let n1 = load64(n + 8);
    let n2 = load64(n + 16);
    let n3 = load64(n + 24);
    if (n0 | n1 | n2 | n3) == 0 {
        return ew_set4(r, 0, 0, 0, 0);
    }
    let r0 = 0;
    let r1 = 0;
    let r2 = 0;
    let r3 = 0;
    let i = 512;
    while i > 0 fuel 512 {
        i = i - 1;
        let bit = 0;
        if i >= 256 {
            bit = ew_bit(hi, (i - 256) & 255);
        } else {
            bit = ew_bit(lo, i & 255);
        }
        let c = r3 >> 63;
        r3 = (r3 << 1) | (r2 >> 63);
        r2 = (r2 << 1) | (r1 >> 63);
        r1 = (r1 << 1) | (r0 >> 63);
        r0 = (r0 << 1) | bit;
        let ge = c;
        if ge == 0 {
            ge = 1;
            if r3 != n3 {
                ge = r3 > n3;
            } else if r2 != n2 {
                ge = r2 > n2;
            } else if r1 != n1 {
                ge = r1 > n1;
            } else if r0 != n0 {
                ge = r0 > n0;
            }
        }
        if ge != 0 {
            let w0 = r0 < n0;
            r0 = wsub(r0, n0);
            let t1 = wsub(r1, n1);
            let w1 = (r1 < n1) | (t1 < w0);
            r1 = wsub(t1, w0);
            let t2 = wsub(r2, n2);
            let w2 = (r2 < n2) | (t2 < w1);
            r2 = wsub(t2, w1);
            r3 = wsub(wsub(r3, n3), w2);
        }
    }
    return ew_set4(r, r0, r1, r2, r3);
}
