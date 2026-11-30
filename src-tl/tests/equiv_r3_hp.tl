// equiv_r3_hp.tl: store/r3.tl's hex-prefix encoder r3_hp (the path string
// of an extension or leaf, nibbles [s, e) of a node's key) equals
// store/mpt_mem.tl's mm_hp (the from-scratch model's encoder, over a
// nibble array) and a nibble-by-nibble spec written here, byte for byte,
// by exhaustive enumeration of the ranges.
//
//   equiv_r3_hp      (no arguments) the whole proof
//
// What is proven. For every nibble range 0 <= s <= e <= 64 (2145 ranges) x
// leaf flag 0 and 1 x 320 keys, the RLP string r3_hp writes (its length
// and bytes) equals mm_hp's of the same nibbles and the spec's: header
// byte ((2 * leaf + n % 2) << 4) | (nibble s when n = e - s is odd), then
// nibble pairs high-low, as an RLP string (a lone byte under 0x80 is
// itself, else 80 + length). r3_hp must write nothing outside its returned
// length (an 80-byte buffer around it holds a guard pattern).
//
// The keys: 256 with nibble i = (v + c * i) & 15 for every v, c in 0..15,
// so at every nibble position every value occurs and every adjacent pair
// of nibbles takes all 256 value pairs (each output byte is a function of
// one such pair, or of the flag and one nibble), and 64 random keys. The
// keys are not all 2^256: this is complete for encoders whose output byte
// j depends only on the nibbles it encodes (true of the three compared:
// each loads exactly those nibbles), and only tested for any other key
// dependence.
//
// Also checked, as a consequence: mm_hp's in-place path (its eight-nibble
// word step) equals the spec for every nibble string here (n <= 64).
//
// Prints "equiv r3_hp: fast == ref over ... (N cases)" and exits 0, or the
// first counterexample (key, s, e, leaf, the three strings) and exits 1.

const EH_GUARD = 0x5a;

var eh_rng: u64;
var eh_nb: [u8; 64];      // the key's nibbles
var eh_a: [u8; 80];       // r3_hp's string at 8
var eh_b: [u8; 80];       // mm_hp's at 8
var eh_c: [u8; 80];       // the spec's at 8
var eh_t: [u8; 224] = "equiv r3_hp: fast == ref over every nibble range 0<=s<=e<=64 x leaf 0,1 x 320 keys (every adjacent nibble pair at every position) (| cases)|equiv r3_hp: MISMATCH key=| s=| e=| leaf=|";
var eh_u: [u8; 64] = "r3_hp:|mm_hp:|spec: | len=| bytes=|guard byte | changed|";

// Word k of the text t (n bytes, words ending in '|').
@span(t, n) fn eh_word(t: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < n && w < k fuel 256 {
        if load8(t + i) == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < n && load8(t + i) != '|' fuel 256 {
        put(load8(t + i));
        i = i + 1;
    }
    return 0;
}

fn eh_say(k: u64) -> u64 {
    return eh_word(mpt_sl(bufaddr(eh_t), 224, 0, 224), 224, k);
}

fn eh_sayu(k: u64) -> u64 {
    return eh_word(mpt_sl(bufaddr(eh_u), 64, 0, 64), 64, k);
}

fn eh_hexd(v: u64) -> u64 {
    if v < 10 {
        return put('0' + v);
    }
    return put('a' + v - 10);
}

// v as 2 * nb hex digits.
fn eh_hex(v: u64, nb: u64) -> u64 {
    let i = 0;
    while i < nb && i < 8 fuel 8 {
        let sh = (wsub(nb, i + 1) & 7) << 3;
        eh_hexd((v >> (sh + 4)) & 15);
        eh_hexd((v >> sh) & 15);
        i = i + 1;
    }
    return 0;
}

@total fn eh_next() -> u64 {
    let z = wadd(eh_rng, 11400714819323198485);
    eh_rng = z;
    z = (z ^ (z >> 30)) ^ rotl(z, 17);
    z = z ^ (z >> 27) ^ rotl(z, 41);
    return z ^ (z >> 31);
}

// Key kv into r3_kw (big-endian words) and its nibbles into eh_nb: kv <
// 256 nibble i = (v + c * i) & 15 (v = kv & 15, c = kv >> 4), else random.
fn eh_key(kv: u64) -> u64 {
    let v = kv & 15;
    let c = (kv >> 4) & 15;
    let j = 0;
    while j < 4 fuel 4 {
        let w = eh_next();
        if kv < 256 {
            w = 0;
            let q = 0;
            while q < 16 fuel 16 {
                w = (w << 4) | ((v + c * ((j << 4) + q)) & 15);
                q = q + 1;
            }
        }
        r3_kw[j] = w;
        let q = 0;
        while q < 16 fuel 16 {
            eh_nb[(j << 4) + q] = (w >> (60 - (q << 2))) & 15;
            q = q + 1;
        }
        j = j + 1;
    }
    return 0;
}

// The spec: nibbles [s, e) of eh_nb, leaf flag, as an RLP string at
// eh_c[8 ..]: its length.
fn eh_spec(s: u64, e: u64, leaf: u64) -> u64 {
    if s > e || e > 64 {
        return 0;
    }
    let n = e - s;
    let odd = n & 1;
    let h = ((2 * (leaf & 1)) + odd) << 4;
    if odd == 1 {
        h = h | eh_nb[s & 63];
    }
    let p = 1 + (n >> 1);
    let at = 9;
    if p == 1 && h < 0x80 {
        at = 8;
    } else {
        eh_c[8] = 0x80 + p;
    }
    eh_c[at] = h;
    let j = 0;
    while j < (n >> 1) && j < 32 fuel 32 {
        let i = s + odd + 2 * j;
        if i + 1 < 64 {
            eh_c[at + 1 + j] = ((eh_nb[i] << 4) | eh_nb[i + 1]) & 255;
        }
        j = j + 1;
    }
    return (at - 8) + p;
}

// An 80-byte buffer's bytes [8, 8 + l): hex.
@span(b, 80) fn eh_dump(b: u64, l: u64) -> u64 {
    let k = 0;
    while k < l && k < 72 fuel 72 {
        eh_hex(load8(b + 8 + k), 1);
        k = k + 1;
    }
    return put(10);
}

fn eh_fail(s: u64, e: u64, leaf: u64, la: u64, lb: u64, lc: u64, gk: u64) -> u64 {
    eh_say(2);
    let j = 0;
    while j < 4 fuel 4 {
        eh_hex(r3_kw[j], 8);
        j = j + 1;
    }
    eh_say(3);
    put_num(s);
    eh_say(4);
    put_num(e);
    eh_say(5);
    put_num(leaf);
    put(10);
    eh_sayu(0);
    eh_sayu(3);
    put_num(la);
    eh_sayu(4);
    eh_dump(mpt_sl(bufaddr(eh_a), 80, 0, 80), la);
    eh_sayu(1);
    eh_sayu(3);
    put_num(lb);
    eh_sayu(4);
    eh_dump(mpt_sl(bufaddr(eh_b), 80, 0, 80), lb);
    eh_sayu(2);
    eh_sayu(3);
    put_num(lc);
    eh_sayu(4);
    eh_dump(mpt_sl(bufaddr(eh_c), 80, 0, 80), lc);
    if gk < 80 {
        eh_sayu(5);
        put_num(gk);
        eh_sayu(6);
        put(10);
    }
    flush();
    exit(1);
    return 0;
}

// One range through the three: returns 1 (a mismatch exits).
fn eh_case(id: u64, s: u64, e: u64, leaf: u64) -> u64 {
    if s > e || e > 64 {
        return 0;
    }
    let k = 0;
    while k < 80 fuel 80 {
        eh_a[k] = EH_GUARD;
        k = k + 1;
    }
    let la = r3_hp(bufaddr(eh_a), 80, 8, id, s, e, leaf);
    let n = wsub(e, s);
    let lb = mm_hp(bufaddr(eh_b), 80, 8, mpt_sl(bufaddr(eh_nb), 64, s, n), n, leaf);
    let lc = eh_spec(s, e, leaf);
    let gk = 80;
    k = 0;
    while k < 80 fuel 80 {
        if (k < 8 || k >= wadd(8, la)) && eh_a[k] != EH_GUARD && gk == 80 {
            gk = k;
        }
        k = k + 1;
    }
    if la != lc || lb != lc || lc > 40 || gk < 80 {
        return eh_fail(s, e, leaf, la, lb, lc, gk);
    }
    k = 0;
    while k < lc && k < 40 fuel 40 {
        if eh_a[8 + k] != eh_c[8 + k] || eh_b[8 + k] != eh_c[8 + k] {
            return eh_fail(s, e, leaf, la, lb, lc, gk);
        }
        k = k + 1;
    }
    return 1;
}

fn main() -> u64 {
    eh_rng = 0x5eedbe11;
    r3_config(0, 0);
    let id = r3_new(R3_K_LEAF);
    let n = 0;
    let kv = 0;
    while kv < 320 fuel 320 {
        eh_key(kv);
        r3_kset(id);
        let s = 0;
        while s < 65 fuel 65 {
            let e = s;
            while e < 65 fuel 65 {
                n = wadd(n, eh_case(id, s, e, 0));
                n = wadd(n, eh_case(id, s, e, 1));
                e = e + 1;
            }
            s = s + 1;
        }
        kv = kv + 1;
    }
    eh_say(0);
    put_num(n);
    eh_say(1);
    put(10);
    flush();
    return 0;
}
