// equiv_word_mul.tl: proves exec/word.tl's products equal ew_mulref
// (equiv_word_lib.tl), a schoolbook product over 16-bit digits written for
// these drivers (every digit product below 2^32, column sums in u64, then
// one carry pass), over enumerated domains:
//
//   w_mul(d, a, b)        d = a * b mod 2^256 (straight-line, 32-bit digits);
//   w_mulp(a, b, 1)       the 512-bit product into the scratch P (8 limbs);
//   w_mulp(a, b, 0)       its low 256 bits (P's low 4 limbs);
//   w_mul64(a, b)         the 128-bit product of two u64: low returned,
//                         high in w_c.
//
// Domain of the three word products, every pair: the 1,296 words whose
// four limbs each take one of 0, 1, 2^32 - 1, 2^32, 2^63, 2^64 - 1
// (6^4), as a and as b: 1,679,616 cases each. w_mul also runs with its
// destination aliasing a, and aliasing b; both must equal the reference.
// Domain of w_mul64, every pair: 0, 2^64 - 1, and 2^k - 1, 2^k, 2^k + 1
// for k = 1..63 (191 values; 1 = 2^0 among them), 36,481 pairs, and then
// every pair of values below 2^8 (65,536 pairs): 102,017 cases.
//
// Exhaustive over the limb-edge words (every carry pattern those limbs
// make, including all-ones columns), not over all 2^512 operand pairs.
// The reference is written in equiv_word_lib.tl.
//
// No arguments. Prints one line per function,
//   equiv word_mul/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

const EM_NW = 1296;

var em_a: [u8; 32];
var em_b: [u8; 32];
var em_d: [u8; 32];
var em_t: [u8; 32];
var em_u: [u8; 32];
var em_rl: [u8; 32];    // the reference product, low 256 bits
var em_rh: [u8; 32];    // and high 256 bits
var em_pl: [u8; 32];    // w_mulp's P, low and high
var em_ph: [u8; 32];

var em_ok0: [u8; 128] = "equiv word_mul/w_mul: fast == ref over 6^4 x 6^4 limb-edge word pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";
var em_ok1: [u8; 128] = "equiv word_mul/w_mulp(full): fast == ref over 6^4 x 6^4 limb-edge word pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";
var em_ok2: [u8; 128] = "equiv word_mul/w_mulp(low): fast == ref over 6^4 x 6^4 limb-edge word pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";
var em_ok3: [u8; 128] = "equiv word_mul/w_mul64: fast == ref over 191 x 191 edge u64 pairs and every pair below 2^8";
var em_n0: [u8; 32] = "equiv word_mul/w_mul";
var em_n1: [u8; 32] = "equiv word_mul/w_mulp(full)";
var em_n2: [u8; 32] = "equiv word_mul/w_mulp(low)";
var em_n3: [u8; 32] = "equiv word_mul/w_mul64";
var em_ka: [u8; 8] = "a";
var em_kb: [u8; 8] = "b";
var em_kf: [u8; 8] = "fast";
var em_kfa: [u8; 16] = "fast(d=a)";
var em_kfb: [u8; 16] = "fast(d=b)";
var em_kfh: [u8; 16] = "fast_high";
var em_kr: [u8; 8] = "ref";
var em_krh: [u8; 16] = "ref_high";

// The six limb values: 0, 1, 2^32 - 1, 2^32, 2^63, 2^64 - 1.
@total fn em_lim(e: u64) -> u64 {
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

// Word i of the 1,296: limb k is em_lim((i / 6^k) % 6).
@span(d, 32) fn em_word(i: u64, d: u64) -> u64 {
    return ew_set4(d, em_lim(i % 6), em_lim((i / 6) % 6), em_lim((i / 36) % 6), em_lim((i / 216) % 6));
}

// P's 8 limbs after w_mulp into em_pl, em_ph.
fn em_readp() -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        store64(bufaddr(em_pl) + 8 * k, w_sg(W_CP + k));
        store64(bufaddr(em_ph) + 8 * k, w_sg(W_CP + 4 + k));
        k = k + 1;
    }
    return 0;
}

fn em_head(op: u64) -> u64 {
    if op == 0 {
        return ew_bad(bufaddr(em_n0), 32);
    }
    if op == 1 {
        return ew_bad(bufaddr(em_n1), 32);
    }
    return ew_bad(bufaddr(em_n2), 32);
}

// The three word products over every pair; 0 when all agree.
fn em_words() -> u64 {
    let a = bufaddr(em_a);
    let b = bufaddr(em_b);
    let d = bufaddr(em_d);
    let t = bufaddr(em_t);
    let u = bufaddr(em_u);
    let rl = bufaddr(em_rl);
    let rh = bufaddr(em_rh);
    let pl = bufaddr(em_pl);
    let ph = bufaddr(em_ph);
    let cases = 0;
    let ai = 0;
    while ai < EM_NW fuel 1296 {
        let bi = 0;
        while bi < EM_NW fuel 1296 {
            em_word(ai, a);
            em_word(bi, b);
            ew_mulref(rl, rh, a, b);
            // w_mul, and aliased
            ew_junk(d);
            w_mul(d, a, b);
            ew_cp(t, a);
            w_mul(t, t, b);
            ew_cp(u, b);
            w_mul(u, a, u);
            if ew_same(d, rl) == 0 || ew_same(t, rl) == 0 || ew_same(u, rl) == 0 {
                em_head(0);
                ew_field(bufaddr(em_ka), 8, a);
                ew_field(bufaddr(em_kb), 8, b);
                ew_field(bufaddr(em_kf), 8, d);
                ew_field(bufaddr(em_kfa), 16, t);
                ew_field(bufaddr(em_kfb), 16, u);
                ew_field(bufaddr(em_kr), 8, rl);
                return ew_end();
            }
            // w_mulp, the whole product
            w_mulp(a, b, 1);
            em_readp();
            if ew_same(pl, rl) == 0 || ew_same(ph, rh) == 0 {
                em_head(1);
                ew_field(bufaddr(em_ka), 8, a);
                ew_field(bufaddr(em_kb), 8, b);
                ew_field(bufaddr(em_kf), 8, pl);
                ew_field(bufaddr(em_kfh), 16, ph);
                ew_field(bufaddr(em_kr), 8, rl);
                ew_field(bufaddr(em_krh), 16, rh);
                return ew_end();
            }
            // w_mulp, the low half
            w_mulp(a, b, 0);
            em_readp();
            if ew_same(pl, rl) == 0 {
                em_head(2);
                ew_field(bufaddr(em_ka), 8, a);
                ew_field(bufaddr(em_kb), 8, b);
                ew_field(bufaddr(em_kf), 8, pl);
                ew_field(bufaddr(em_kr), 8, rl);
                return ew_end();
            }
            cases = wadd(cases, 1);
            bi = bi + 1;
        }
        ai = ai + 1;
    }
    ew_ok(bufaddr(em_ok0), 128, cases);
    ew_ok(bufaddr(em_ok1), 128, cases);
    ew_ok(bufaddr(em_ok2), 128, cases);
    return 0;
}

// u64 value i of the 191: 0, 2^64 - 1, then 2^k - 1, 2^k, 2^k + 1 for k = 1..63.
@total fn em_v64(i: u64) -> u64 {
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

// One w_mul64 case against the reference (the word product of the two
// values, limbs 0 and 1); 0 when they agree.
fn em_one64(x: u64, y: u64) -> u64 {
    let a = bufaddr(em_a);
    let b = bufaddr(em_b);
    let rl = bufaddr(em_rl);
    ew_set4(a, x, 0, 0, 0);
    ew_set4(b, y, 0, 0, 0);
    ew_mulref(rl, bufaddr(em_rh), a, b);
    w_c = 12345;
    let lo = w_mul64(x, y);
    let hi = w_c;
    if lo == load64(rl) && hi == load64(rl + 8) {
        return 0;
    }
    let d = bufaddr(em_d);
    ew_set4(d, lo, hi, 0, 0);
    ew_bad(bufaddr(em_n3), 32);
    ew_field(bufaddr(em_ka), 8, a);
    ew_field(bufaddr(em_kb), 8, b);
    ew_field(bufaddr(em_kf), 8, d);
    ew_field(bufaddr(em_kr), 8, rl);
    return ew_end();
}

fn em_64() -> u64 {
    let cases = 0;
    let i = 0;
    while i < 191 fuel 191 {
        let j = 0;
        while j < 191 fuel 191 {
            if em_one64(em_v64(i), em_v64(j)) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < 256 fuel 256 {
        let j = 0;
        while j < 256 fuel 256 {
            if em_one64(i, j) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    ew_ok(bufaddr(em_ok3), 128, cases);
    return 0;
}

fn main() -> u64 {
    w_init();
    // w_mul64 first: w_mulp calls it
    if em_64() != 0 {
        return 1;
    }
    if em_words() != 0 {
        return 1;
    }
    return 0;
}
