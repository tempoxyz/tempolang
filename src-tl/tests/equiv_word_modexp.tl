// equiv_word_modexp.tl: tests exec/word.tl's w_addmod, w_mulmod (EVM ADDMOD
// and MULMOD: the 257-bit sum or 512-bit product reduced by Knuth's
// algorithm D, 0 when n = 0) and w_exp (EVM EXP, right-to-left binary
// powering mod 2^256) against references composed from equiv_word_lib.tl:
//
//   ADDMOD(a, b, n) = ew_modref of the 257-bit sum (limb adds with carry);
//   MULMOD(a, b, n) = ew_modref of ew_mulref(a, b) (16-bit schoolbook);
//   EXP(b, e)       = left-to-right square and multiply over e's bits,
//                     from its top set bit down, with ew_mulref's low half;
//
// ew_modref reduces one bit at a time (shift, compare, subtract). Domains:
// every triple (a, b, n) of the 41 words of ex_word (0, 1, 2, 3, 2^31,
// 2^32, 2^63, 2^64, 2^127, 2^128, 2^191, 2^192, 2^254, 2^255, 2^255 + 1,
// 2^255 + 2^64, 2^255 + 2^128, 2^k - 1 for k = 32, 64, 128, 192, 255, ten
// patterns and eight fixed pseudo-random words; n = 0 among them):
// 68,921 cases for each of w_addmod and w_mulmod; every base of the 41 x
// 52 exponents (0..40, 255, 256, 257, 2^64 - 1, 2^64, 2^128 + 1, 2^255,
// 2^256 - 1 and three fixed pseudo-random words): 2,132 cases for w_exp.
// Each case runs the function with its destination filled with garbage
// and aliasing each source in turn; all must equal the reference.
//
// A small set: this checks agreement on these words only and is a test,
// not a proof over any whole input space. The references are written in
// equiv_word_lib.tl.
//
// No arguments. Prints one line per function,
//   equiv word_modexp/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var ex_a: [u8; 32];
var ex_b: [u8; 32];
var ex_n: [u8; 32];
var ex_lo: [u8; 32];
var ex_hi: [u8; 32];
var ex_r: [u8; 32];
var ex_d: [u8; 32];
var ex_t: [u8; 32];

var ex_ok0: [u8; 128] = "equiv word_modexp/w_addmod: fast == ref over 41^3 (a, b, n) triples of edge words";
var ex_ok1: [u8; 128] = "equiv word_modexp/w_mulmod: fast == ref over 41^3 (a, b, n) triples of edge words";
var ex_ok2: [u8; 128] = "equiv word_modexp/w_exp: fast == ref over 41 bases x 52 exponents";
var ex_n0: [u8; 32] = "equiv word_modexp/w_addmod";
var ex_n1: [u8; 32] = "equiv word_modexp/w_mulmod";
var ex_n2: [u8; 32] = "equiv word_modexp/w_exp";
var ex_ka: [u8; 8] = "a";
var ex_kb: [u8; 8] = "b";
var ex_kn: [u8; 8] = "n";
var ex_kf: [u8; 8] = "fast";
var ex_kal: [u8; 8] = "alias";
var ex_kr: [u8; 8] = "ref";

// Word i of the 41, as an ew_val index.
@total fn ex_idx(i: u64) -> u64 {
    if i == 0 { return 0; }
    if i == 1 { return 1; }
    if i == 2 { return 2; }
    if i == 3 { return 3; }
    if i == 4 { return 33; }
    if i == 5 { return 34; }
    if i == 6 { return 65; }
    if i == 7 { return 66; }
    if i == 8 { return 129; }
    if i == 9 { return 130; }
    if i == 10 { return 193; }
    if i == 11 { return 194; }
    if i == 12 { return 256; }
    if i == 13 { return 257; }
    if i == 14 { return 258; }
    if i == 15 { return 322; }
    if i == 16 { return 386; }
    if i == 17 { return 514; }
    if i == 18 { return 544; }
    if i == 19 { return 576; }
    if i == 20 { return 640; }
    if i == 21 { return 704; }
    if i == 22 { return 767; }
    return 768 + ((i - 23) & 15);
}

@span(d, 32) fn ex_word(i: u64, d: u64) -> u64 {
    return ew_val(ex_idx(i), d);
}

// Exponent i of the 52.
@span(d, 32) fn ex_expo(i: u64, d: u64) -> u64 {
    if i < 41 {
        return ew_set4(d, i, 0, 0, 0);
    }
    if i == 41 { return ew_set4(d, 255, 0, 0, 0); }
    if i == 42 { return ew_set4(d, 256, 0, 0, 0); }
    if i == 43 { return ew_set4(d, 257, 0, 0, 0); }
    if i == 44 { return ew_set4(d, EW_ONES, 0, 0, 0); }
    if i == 45 { return ew_set4(d, 0, 1, 0, 0); }
    if i == 46 { return ew_set4(d, 1, 0, 1, 0); }
    if i == 47 { return ew_set4(d, 0, 0, 0, 0x8000000000000000); }
    if i == 48 { return ew_set4(d, EW_ONES, EW_ONES, EW_ONES, EW_ONES); }
    return ew_val(778 + ((i - 49) & 3), d);
}

// lo, hi = a + b (hi 0 or 1).
@span(lo, 32, hi, 32, a, 32, b, 32) fn ex_addref(lo: u64, hi: u64, a: u64, b: u64) -> u64 {
    let c = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let x = load64(a + 8 * k);
        let s = wadd(wadd(x, load64(b + 8 * k)), c);
        // carry out: the sum wrapped
        if c == 0 {
            c = s < x;
        } else {
            c = s <= x;
        }
        store64(lo + 8 * k, s);
        k = k + 1;
    }
    return ew_set4(hi, c, 0, 0, 0);
}

@span(d, 32, a, 32, b, 32, n, 32) fn ex_fast(op: u64, d: u64, a: u64, b: u64, n: u64) -> u64 {
    if op == 0 {
        return w_addmod(d, a, b, n);
    }
    return w_mulmod(d, a, b, n);
}

fn ex_badhead(op: u64) -> u64 {
    if op == 0 {
        return ew_bad(bufaddr(ex_n0), 32);
    }
    if op == 1 {
        return ew_bad(bufaddr(ex_n1), 32);
    }
    return ew_bad(bufaddr(ex_n2), 32);
}

// w_addmod (op 0) or w_mulmod (op 1) over every triple.
fn ex_mod(op: u64) -> u64 {
    let a = bufaddr(ex_a);
    let b = bufaddr(ex_b);
    let n = bufaddr(ex_n);
    let lo = bufaddr(ex_lo);
    let hi = bufaddr(ex_hi);
    let r = bufaddr(ex_r);
    let d = bufaddr(ex_d);
    let t = bufaddr(ex_t);
    let cases = 0;
    let i = 0;
    while i < 41 fuel 41 {
        let j = 0;
        while j < 41 fuel 41 {
            let k = 0;
            while k < 41 fuel 41 {
                ex_word(i, a);
                ex_word(j, b);
                ex_word(k, n);
                if op == 0 {
                    ex_addref(lo, hi, a, b);
                } else {
                    ew_mulref(lo, hi, a, b);
                }
                ew_modref(r, lo, hi, n);
                ew_junk(d);
                ex_fast(op, d, a, b, n);
                let bad = ew_same(d, r) == 0;
                let al = 0;
                while al < 3 && bad == 0 fuel 3 {
                    if al == 0 {
                        ew_cp(t, a);
                        ex_fast(op, t, t, b, n);
                    } else if al == 1 {
                        ew_cp(t, b);
                        ex_fast(op, t, a, t, n);
                    } else {
                        ew_cp(t, n);
                        ex_fast(op, t, a, b, t);
                    }
                    if ew_same(t, r) == 0 {
                        bad = 1;
                        ew_cp(d, t);
                    }
                    al = al + 1;
                }
                if bad != 0 {
                    ex_badhead(op);
                    ew_field(bufaddr(ex_ka), 8, a);
                    ew_field(bufaddr(ex_kb), 8, b);
                    ew_field(bufaddr(ex_kn), 8, n);
                    ew_fnum(bufaddr(ex_kal), 8, al);
                    ew_field(bufaddr(ex_kf), 8, d);
                    ew_field(bufaddr(ex_kr), 8, r);
                    return ew_end();
                }
                cases = wadd(cases, 1);
                k = k + 1;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    if op == 0 {
        ew_ok(bufaddr(ex_ok0), 128, cases);
    } else {
        ew_ok(bufaddr(ex_ok1), 128, cases);
    }
    return 0;
}

// r = b^e mod 2^256, left to right from e's top set bit.
@span(r, 32, b, 32, e, 32) fn ex_expref(r: u64, b: u64, e: u64) -> u64 {
    let hi = bufaddr(ex_hi);
    let lo = bufaddr(ex_lo);
    ew_set4(r, 1, 0, 0, 0);
    let i = 256;
    while i > 0 && ew_bit(e, i - 1) == 0 fuel 256 {
        i = i - 1;
    }
    while i > 0 fuel 256 {
        i = i - 1;
        ew_mulref(lo, hi, r, r);
        ew_cp(r, lo);
        if ew_bit(e, i) != 0 {
            ew_mulref(lo, hi, r, b);
            ew_cp(r, lo);
        }
    }
    return 0;
}

fn ex_exp() -> u64 {
    let a = bufaddr(ex_a);
    let b = bufaddr(ex_b);
    let r = bufaddr(ex_r);
    let d = bufaddr(ex_d);
    let t = bufaddr(ex_t);
    let cases = 0;
    let i = 0;
    while i < 41 fuel 41 {
        let j = 0;
        while j < 52 fuel 52 {
            ex_word(i, a);
            ex_expo(j, b);
            ex_expref(r, a, b);
            ew_junk(d);
            w_exp(d, a, b);
            let al = 0;
            let bad = ew_same(d, r) == 0;
            if bad == 0 {
                ew_cp(t, a);
                w_exp(t, t, b);
                al = 1;
                bad = ew_same(t, r) == 0;
            }
            if bad == 0 {
                ew_cp(t, b);
                w_exp(t, a, t);
                al = 2;
                bad = ew_same(t, r) == 0;
            }
            if bad != 0 {
                if al != 0 {
                    ew_cp(d, t);
                }
                ex_badhead(2);
                ew_field(bufaddr(ex_ka), 8, a);
                ew_field(bufaddr(ex_kb), 8, b);
                ew_fnum(bufaddr(ex_kal), 8, al);
                ew_field(bufaddr(ex_kf), 8, d);
                ew_field(bufaddr(ex_kr), 8, r);
                return ew_end();
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    ew_ok(bufaddr(ex_ok2), 128, cases);
    return 0;
}

fn main() -> u64 {
    w_init();
    if ex_mod(0) != 0 {
        return 1;
    }
    if ex_mod(1) != 0 {
        return 1;
    }
    if ex_exp() != 0 {
        return 1;
    }
    return 0;
}
