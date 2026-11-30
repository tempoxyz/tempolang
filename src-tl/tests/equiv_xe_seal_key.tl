// equiv_xe_seal_key.tl: xe/xe_seal.tl's ordered-trie key paths (the
// transactions and receipts tries, key rlp(i) for transaction i) against
// references, by exhaustive enumeration:
//
//   1. xsl_kv and xsl_kl (rlp(i) as a big-endian number and its length in
//      nibbles, by comparisons and one or) == rlp.tl's rlp_put_u64_s (the
//      node's integer encoder) for every i below 2^24, the whole domain
//      xsl_kv states (16,777,216 cases; from 2^24 rlp(i) has 5 bytes and
//      xsl_kv keeps 3: no ordered trie of a block gets there);
//   2. xsl_hpw (a leaf's or extension's hex-prefix path as an RLP string,
//      packed into one word) == a hex-prefix spec written here (Yellow
//      Paper appendix C: flag nibble 2 for a leaf, + 1 and the first
//      nibble for an odd length, then nibble pairs; as an RLP string) over
//      the nibbles of the reference's rlp(i), for every i below 2^17, every
//      start d 0..len(rlp(i)) in nibbles, every length r 0..8 that fits
//      (d + r <= len) and both flags (0 extension, 2 leaf);
//   3. xsl_hpput (the same path written as bytes) == the same spec over
//      the same domain, its length == xsl_hplen(r), and it writes nothing
//      outside its result.
//
// Prints one "equiv NAME: ..." line per pair with its case count and exits
// 0, or the first counterexample and exits 1.

var ek_rb: [u8; 64];               // the reference's rlp(i)
var ek_nib: [u64; 16];             // its nibbles
var ek_sp: [u8; 64];               // the spec's string
var ek_pb: [u8; 64];               // xsl_hpput's slot (guards around it)
var ek_n1: u64;
var ek_n2: u64;
var ek_n3: u64;
var ek_txt: [u8; 384] = "equiv xsl_kv: xsl_kv/xsl_kl == rlp_put_u64_s over every i < 2^24 (|equiv xsl_hpw: xsl_hpw == hex-prefix spec over i < 2^17 x every nibble start x length 0..8 x flag 0/2 (|equiv xsl_hpput: xsl_hpput == hex-prefix spec over i < 2^17 x every nibble start x length 0..8 x flag 0/2 (| cases)|equiv xe_seal_key: MISMATCH pair i d r flag: |";
const EK_G = 0xa5;

// Segment k of ek_txt (up to its '|').
fn ek_say(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 384 && w < k fuel 384 {
        if ek_txt[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 384 && ek_txt[i] != '|' && ek_txt[i] != 0 fuel 384 {
        put(ek_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn ek_fail(pair: u64, i: u64, d: u64, r: u64, fl: u64, got: u64, want: u64) -> u64 {
    ek_say(4);
    put_num(pair);
    put(' ');
    put_num(i);
    put(' ');
    put_num(d);
    put(' ');
    put_num(r);
    put(' ');
    put_num(fl);
    put(' ');
    put_num(got);
    put(' ');
    put_num(want);
    put('\n');
    flush();
    exit(1);
    return 1;
}

// rlp(i) into ek_rb and its nibbles into ek_nib: its length in bytes.
fn ek_ref(i: u64) -> u64 {
    let n = rlp_put_u64_s(ek_rb, 64, 0, i);
    if n > 8 {
        exit(2);
    }
    let j = 0;
    while j < n && j < 8 fuel 8 {
        let b = ek_rb[j];
        ek_nib[2 * j] = b >> 4;
        ek_nib[2 * j + 1] = b & 15;
        j = j + 1;
    }
    return n;
}

// The spec: the RLP string of the hex-prefix encoding of ek_nib[d, d + r)
// with flag fl, into ek_sp: its length.
@pre(d <= 16 && r <= 16 && fl <= 2) fn ek_spec(d: u64, r: u64, fl: u64) -> u64 {
    if d + r > 16 {
        exit(2);
    }
    let hb = 1 + r / 2;
    let o = 0;
    if hb > 1 {
        ek_sp[0] = 0x80 + hb;
        o = 1;
    }
    let j = d;
    if r % 2 == 1 && d < 16 {
        ek_sp[o] = ((fl + 1) << 4) | ek_nib[d];
        j = d + 1;
    } else {
        ek_sp[o] = fl << 4;
    }
    o = o + 1;
    let k = 0;
    while k < r / 2 && k < 8 fuel 8 {
        let a = j + 2 * k;
        if a + 1 >= 16 || o >= 40 {
            exit(2);
        }
        ek_sp[o] = (ek_nib[a] << 4) | ek_nib[a + 1];
        o = o + 1;
        k = k + 1;
    }
    if o == 1 && ek_sp[0] >= 0x80 {
        exit(2);                    // never: a one-byte path's flag byte is below 0x40
    }
    return o;
}

fn ek_kv() -> u64 {
    let i = 0;
    while i < 16777216 fuel 16777216 {
        let n = ek_ref(i);
        let v = 0;
        let j = 0;
        while j < n && j < 8 fuel 8 {
            v = (v << 8) | ek_rb[j];
            j = j + 1;
        }
        if xsl_kv(i) != v {
            ek_fail(1, i, 0, 0, 0, xsl_kv(i), v);
        }
        if xsl_kl(i) != 2 * n {
            ek_fail(1, i, 0, 0, 0, xsl_kl(i), 2 * n);
        }
        ek_n1 = wadd(ek_n1, 1);
        i = i + 1;
    }
    return 0;
}

// Both encoders at (i, d, r, fl) against the spec.
@pre(d <= 16 && r <= 8 && fl <= 2) fn ek_one(i: u64, d: u64, r: u64, fl: u64) -> u64 {
    let sl = ek_spec(d, r, fl);
    // xsl_hpw: the bytes packed little-endian, their count in the top byte
    let w = xsl_hpw(i, d, r, fl);
    if (w >> 56) != sl {
        ek_fail(2, i, d, r, fl, w >> 56, sl);
    }
    let j = 0;
    while j < sl && j < 7 fuel 7 {
        let b = (w >> (8 * j)) & 255;
        if b != ek_sp[j] {
            ek_fail(2, i, d, r, fl, b, ek_sp[j]);
        }
        j = j + 1;
    }
    if (w & 0x00ffffffffffffff) >> (8 * (sl & 7)) != 0 {
        ek_fail(2, i, d, r, fl, w, 0);
    }
    ek_n2 = wadd(ek_n2, 1);
    // xsl_hpput at offset 8 of a guarded slot
    j = 0;
    while j < 64 fuel 64 {
        ek_pb[j] = EK_G;
        j = j + 1;
    }
    let pl = xsl_hpput(ek_pb, 64, 8, i, d, r, fl);
    if pl != sl || xsl_hplen(r) != sl {
        ek_fail(3, i, d, r, fl, pl, sl);
    }
    j = 0;
    while j < 64 fuel 64 {
        let want = EK_G;
        if j >= 8 && j < 8 + sl {
            want = ek_sp[j - 8];
        }
        if ek_pb[j] != want {
            ek_fail(3, i, d, r, fl, ek_pb[j], want);
        }
        j = j + 1;
    }
    ek_n3 = wadd(ek_n3, 1);
    return 0;
}

fn ek_hp() -> u64 {
    let i = 0;
    while i < 131072 fuel 131072 {
        let kl = 2 * ek_ref(i);
        if kl > 16 {
            exit(2);
        }
        let d = 0;
        while d <= kl fuel 17 {
            let r = 0;
            while r <= 8 && d + r <= kl fuel 9 {
                ek_one(i, d, r, 0);
                ek_one(i, d, r, 2);
                r = r + 1;
            }
            d = d + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    ek_kv();
    ek_hp();
    ek_say(0);
    put_num(ek_n1);
    ek_say(3);
    put('\n');
    ek_say(1);
    put_num(ek_n2);
    ek_say(3);
    put('\n');
    ek_say(2);
    put_num(ek_n3);
    ek_say(3);
    put('\n');
    flush();
    return 0;
}
