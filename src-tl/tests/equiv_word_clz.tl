// equiv_word_clz.tl: proves exec/word.tl's leading-zero counts equal
// bit-at-a-time references written here (scan from the top bit down to the
// first set bit), over enumerated domains:
//
//   w_nlz32(x)   leading zeros of a non-zero 32-bit x: every x in
//                1..2^24 - 1, and for each k = 24..31 the 2^16 values at
//                each end of [2^k, 2^(k+1)), and 2^k, 2^k + 1, 2^(k+1) - 1
//                for every k = 0..31: 17,825,887 cases;
//   w_clz64(x)   leading zeros of a u64, 64 for 0: 0, every 2^a + 2^b
//                (a > b), every 2^k, 2^k - 1, 2^k + 1 and 2^64 - 2^k, and
//                every x << s for x below 2^16 and s in 0, 8, .., 48:
//                461,025 cases;
//   w_bitlen(a)  the number of significant bits of a word, and
//   w_clz(d, a)  d = 256 - w_bitlen(a): the 786 ew_val words, every
//                2^a + 2^b (a > b, 32,640), the 1,296 limb-edge words (limbs
//                0, 1, 2^32 - 1, 2^32, 2^63, 2^64 - 1): 34,722 cases each.
//
// w_nlz32 of 0 is outside its contract (word.tl: "non-zero x"; it returns
// 31) and is not compared. None of the domains is the whole input space
// (2^32 - 1, 2^64, 2^256): w_nlz32's is every value below 2^24 and both
// ends of every octave above. The references are written in this file.
//
// No arguments. Prints one line per function,
//   equiv word_clz/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var ez_a: [u8; 32];
var ez_d: [u8; 32];
var ez_r: [u8; 32];

var ez_ok0: [u8; 128] = "equiv word_clz/w_nlz32: fast == ref over every x in 1..2^24-1, both 2^16-ends of each octave above, 2^k-1,2^k,2^k+1";
var ez_ok1: [u8; 128] = "equiv word_clz/w_clz64: fast == ref over 0, 2^a+2^b, 2^k+-1, 2^64-2^k, x<<s (x<2^16, s=0,8..48)";
var ez_ok2: [u8; 128] = "equiv word_clz/w_bitlen: fast == ref over 786 value words, every 2^a+2^b, 6^4 limb-edge words";
var ez_ok3: [u8; 128] = "equiv word_clz/w_clz: fast == ref over 786 value words, every 2^a+2^b, 6^4 limb-edge words";
var ez_n0: [u8; 32] = "equiv word_clz/w_nlz32";
var ez_n1: [u8; 32] = "equiv word_clz/w_clz64";
var ez_n2: [u8; 32] = "equiv word_clz/w_bitlen";
var ez_n3: [u8; 32] = "equiv word_clz/w_clz";
var ez_kx: [u8; 8] = "x";
var ez_kf: [u8; 8] = "fast";
var ez_kr: [u8; 8] = "ref";

// Leading zeros of the w-bit x (w <= 64): bits w - 1 down to the first set.
@pre(w <= 64) fn ez_ref(x: u64, w: u64) -> u64 {
    let n = 0;
    let i = w;
    while i > 0 fuel 64 {
        i = i - 1;
        if ((x >> (i & 63)) & 1) != 0 {
            return n;
        }
        n = n + 1;
    }
    return n;
}

fn ez_bad(which: u64, x: u64, f: u64, r: u64) -> u64 {
    if which == 0 {
        ew_bad(bufaddr(ez_n0), 32);
    } else {
        ew_bad(bufaddr(ez_n1), 32);
    }
    ew_fnum(bufaddr(ez_kx), 8, x);
    ew_fnum(bufaddr(ez_kf), 8, f);
    ew_fnum(bufaddr(ez_kr), 8, r);
    return ew_end();
}

fn ez_n32(x: u64) -> u64 {
    let f = w_nlz32(x);
    let r = ez_ref(x, 32);
    if f != r {
        return ez_bad(0, x, f, r);
    }
    return 0;
}

fn ez_nlz32() -> u64 {
    let cases = 0;
    let x = 1;
    while x < 16777216 fuel 16777216 {
        if ez_n32(x) != 0 {
            return 1;
        }
        cases = wadd(cases, 1);
        x = x + 1;
    }
    let k = 24;
    while k < 32 fuel 8 {
        let lo = 1 << k;
        let hi = (1 << (k + 1)) - 65536;
        let j = 0;
        while j < 65536 fuel 65536 {
            if ez_n32(lo + j) != 0 || ez_n32(hi + j) != 0 {
                return 1;
            }
            cases = wadd(cases, 2);
            j = j + 1;
        }
        k = k + 1;
    }
    k = 0;
    while k < 32 fuel 32 {
        let p = 1 << k;
        if ez_n32(p) != 0 || ez_n32(p + 1) != 0 || ez_n32((p << 1) - 1) != 0 {
            return 1;
        }
        cases = wadd(cases, 3);
        k = k + 1;
    }
    ew_ok(bufaddr(ez_ok0), 128, cases);
    return 0;
}

fn ez_c64(x: u64) -> u64 {
    let f = w_clz64(x);
    let r = ez_ref(x, 64);
    if f != r {
        return ez_bad(1, x, f, r);
    }
    return 0;
}

fn ez_clz64() -> u64 {
    let cases = 1;
    if ez_c64(0) != 0 {
        return 1;
    }
    let a = 0;
    while a < 64 fuel 64 {
        let pa = 1 << a;
        let b = 0;
        while b < a fuel 64 {
            if ez_c64(pa | (1 << b)) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            b = b + 1;
        }
        if ez_c64(pa) != 0 || ez_c64(wsub(pa, 1)) != 0 || ez_c64(wadd(pa, 1)) != 0 || ez_c64(wsub(0, pa)) != 0 {
            return 1;
        }
        cases = wadd(cases, 4);
        a = a + 1;
    }
    let s = 0;
    while s <= 48 fuel 7 {
        let x = 0;
        while x < 65536 fuel 65536 {
            if ez_c64(x << s) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            x = x + 1;
        }
        s = s + 8;
    }
    ew_ok(bufaddr(ez_ok1), 128, cases);
    return 0;
}

@total fn ez_lim(e: u64) -> u64 {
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

// Word i of the 34,722: ew_val (786), then 2^a + 2^b (a > b), then the
// limb-edge words.
@span(d, 32) fn ez_word(i: u64, d: u64) -> u64 {
    if i < 786 {
        return ew_val(i, d);
    }
    if i < 786 + 32640 {
        let j = i - 786;
        // pair j: a = the largest with a (a - 1) / 2 <= j, b = j - a (a - 1) / 2
        let a = 1;
        while a < 255 && (a + 1) * a / 2 <= j fuel 256 {
            a = a + 1;
        }
        let b = wsub(j, a * (a - 1) / 2);
        ew_set4(d, 0, 0, 0, 0);
        ew_setbit(d, a & 255);
        return ew_setbit(d, b & 255);
    }
    let e = i - 786 - 32640;
    return ew_set4(d, ez_lim(e % 6), ez_lim((e / 6) % 6), ez_lim((e / 36) % 6), ez_lim((e / 216) % 6));
}

// Significant bits of the word at a: 256 - its leading zeros, bit by bit.
@span(a, 32) fn ez_bitlen_ref(a: u64) -> u64 {
    let i = 256;
    while i > 0 fuel 256 {
        if ew_bit(a, i - 1) != 0 {
            return i;
        }
        i = i - 1;
    }
    return 0;
}

fn ez_words() -> u64 {
    let a = bufaddr(ez_a);
    let d = bufaddr(ez_d);
    let r = bufaddr(ez_r);
    let cases = 0;
    let i = 0;
    while i < 34722 fuel 34722 {
        ez_word(i, a);
        let ref = ez_bitlen_ref(a);
        let f = w_bitlen(a);
        if f != ref {
            ew_bad(bufaddr(ez_n2), 32);
            ew_field(bufaddr(ez_kx), 8, a);
            ew_fnum(bufaddr(ez_kf), 8, f);
            ew_fnum(bufaddr(ez_kr), 8, ref);
            return ew_end();
        }
        ew_junk(d);
        w_clz(d, a);
        ew_set4(r, 256 - ref, 0, 0, 0);
        if ew_same(d, r) == 0 {
            ew_bad(bufaddr(ez_n3), 32);
            ew_field(bufaddr(ez_kx), 8, a);
            ew_field(bufaddr(ez_kf), 8, d);
            ew_field(bufaddr(ez_kr), 8, r);
            return ew_end();
        }
        cases = wadd(cases, 1);
        i = i + 1;
    }
    ew_ok(bufaddr(ez_ok2), 128, cases);
    ew_ok(bufaddr(ez_ok3), 128, cases);
    return 0;
}

fn main() -> u64 {
    if ez_nlz32() != 0 {
        return 1;
    }
    if ez_clz64() != 0 {
        return 1;
    }
    if ez_words() != 0 {
        return 1;
    }
    return 0;
}
