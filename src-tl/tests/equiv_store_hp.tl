// equiv_store_hp.tl: the store's hex-prefix path encoders (each writes
// the RLP string of a trie path's hex-prefix encoding) against one spec
// written here (Yellow Paper appendix C: flag nibble 2 for a leaf, 0 for an
// extension, + 1 and the first nibble for an odd length, then nibble pairs;
// then the RLP string: one byte below 0x80 alone, else a 0x80 + length
// header, or 0xb8 and a length byte past 55 bytes). By exhaustive
// enumeration of:
//
//   1. mpt_mem.tl mm_hp (eight nibbles packed to four bytes per step, then
//      a byte loop; past 108 nibbles mm_hp_long): every length n 0..200 x
//      leaf 0/1 x the nibble arrays: all 0, all 15, the pattern
//      (7 i + 3) & 15, and each of the first two with any one nibble set to
//      any value 0..15;
//   2. mm_hp_long called directly, over the same domain;
//   3. pages.tl pf_hp_key (a leaf's path, nibbles [s, 64) of a 32-byte key):
//      every s 0..64 x the keys: all 0, all 0xff, the pattern, and each of
//      the first two with any one nibble set to any value 0..15;
//   4. pages.tl pf_hp_path (an extension's path, pf_path[s, t)): every
//      0 <= s <= t <= 63 (tl0c requires s < 64 at its call sites; the node's
//      one caller, pf_node_fin, has t < 64) x the paths: the three bases
//      and each of the first two with any one nibble set to 15 or 1;
//   5. v2.tl v2_hp (nibbles [s, e) of a key, leaf or not): every s 0..64 at
//      e = 64 with leaf 1 over the keys of 3; every 0 <= s <= e <= 64 x
//      leaf 0/1 over the keys of 4.
//
// Every encoder must write the spec's bytes from its offset and return
// their count, and write nothing before its offset (mm_hp's contract lets
// it write up to 8 bytes past its result; those are not compared).
// Contents are covered by single-nibble deviations from three bases, not
// every array: complete for code that moves each nibble by shifts, ors
// and masks alone (an output bit is then the or of a fixed set of input
// bits, each set alone here), which these encoders do; an encoder that
// added or compared nibbles could differ elsewhere.
//
// Prints one "equiv NAME: ..." line per pair with its case count and exits
// 0, or the first counterexample and exits 1.

var ep_nib: [u64; 256];            // the path's nibbles (the spec's input)
var ep_a: [u8; 256];               // the same, a byte each (mm_hp's input)
var ep_k: [u8; 32];                // a key
var ep_sp: [u8; 256];              // the spec's string
var ep_out: [u8; 512];             // an encoder's slot
var ep_n: [u64; 8];                // cases per pair
var ep_txt: [u8; 704] = "equiv mm_hp: mm_hp == hex-prefix spec over nibble arrays of length 0..200 x leaf 0/1 x single-nibble deviations (|equiv mm_hp_long: mm_hp_long == hex-prefix spec over nibble arrays of length 0..200 x leaf 0/1 x single-nibble deviations (|equiv pf_hp_key: pf_hp_key == hex-prefix spec over every start 0..64 x single-nibble key deviations (|equiv pf_hp_path: pf_hp_path == hex-prefix spec over every nibble range below 64 x path deviations (|equiv v2_hp: v2_hp == hex-prefix spec over every nibble range of 64 nibbles x leaf 0/1 x key deviations (| cases)|equiv store_hp: MISMATCH pair n-or-s e leaf at got want: |";
const EP_G = 0x5c;
const EP_OFF = 16;

fn ep_say(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 704 && w < k fuel 704 {
        if ep_txt[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 704 && ep_txt[i] != '|' && ep_txt[i] != 0 fuel 704 {
        put(ep_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn ep_fail(pair: u64, s: u64, e: u64, leaf: u64, at: u64, got: u64, want: u64) -> u64 {
    ep_say(6);
    put_num(pair);
    put(' ');
    put_num(s);
    put(' ');
    put_num(e);
    put(' ');
    put_num(leaf);
    put(' ');
    put_num(at);
    put(' ');
    put_num(got);
    put(' ');
    put_num(want);
    put('\n');
    flush();
    exit(1);
    return 1;
}

// The spec over ep_nib[s, e) into ep_sp: its length.
@pre(leaf <= 1) fn ep_spec(s: u64, e: u64, leaf: u64) -> u64 {
    if s > e || e > 256 {
        exit(2);
    }
    let n = e - s;
    let fl = 2 * leaf;
    let hb = n / 2 + 1;                 // hex-prefix bytes
    let h = 1;                          // the header's bytes
    if hb == 1 {
        h = 0;
    } else if hb > 55 {
        h = 2;
    }
    let j = s;
    let first = fl << 4;
    if n % 2 == 1 && s < 256 {
        first = (((fl + 1) << 4) | ep_nib[s]) & 255;
        j = s + 1;
    }
    ep_sp[h] = first;
    let k = 0;
    while k < n / 2 && k < 128 fuel 128 {
        let a = wadd(j, 2 * k);
        if a >= 255 || h + 1 + k >= 256 {
            exit(2);
        }
        ep_sp[h + 1 + k] = ((ep_nib[a] << 4) | ep_nib[a + 1]) & 255;
        k = k + 1;
    }
    if h == 1 && hb <= 55 {
        ep_sp[0] = 0x80 + hb;
    } else if h == 2 {
        ep_sp[0] = 0xb8;
        ep_sp[1] = hb;
    }
    return h + hb;
}

// The slot's first 160 bytes: every result here (at most 2 + 101 bytes from
// EP_OFF) and the 8 bytes mm_hp may write past it.
fn ep_clear() -> u64 {
    let j = 0;
    while j < 160 fuel 160 {
        ep_out[j] = EP_G;
        j = j + 1;
    }
    return 0;
}

// An encoder's result (length got) at EP_OFF against the spec's sl bytes;
// nothing before EP_OFF written.
fn ep_cmp(pair: u64, s: u64, e: u64, leaf: u64, got: u64, sl: u64) -> u64 {
    if got != sl {
        ep_fail(pair, s, e, leaf, 999, got, sl);
    }
    let j = 0;
    while j < EP_OFF fuel EP_OFF {
        if ep_out[j] != EP_G {
            ep_fail(pair, s, e, leaf, j, ep_out[j], EP_G);
        }
        j = j + 1;
    }
    j = 0;
    while j < sl && j < 256 fuel 256 {
        if ep_out[EP_OFF + j] != ep_sp[j] {
            ep_fail(pair, s, e, leaf, j, ep_out[EP_OFF + j], ep_sp[j]);
        }
        j = j + 1;
    }
    if pair >= 2 && EP_OFF + sl < 160 && ep_out[EP_OFF + sl] != EP_G {
        ep_fail(pair, s, e, leaf, sl, ep_out[EP_OFF + sl], EP_G);
    }
    if pair < 8 {
        ep_n[pair] = wadd(ep_n[pair], 1);
    }
    return 0;
}

// Base b (0: all 0, 1: the pattern, 2: all 15) with nibble p set to v (p
// 256: none) into ep_nib and ep_a (every 256), and the key's 64 nibbles
// into ep_k and pf_path.
@pre(v <= 15) fn ep_base(b: u64, p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 256 fuel 256 {
        ep_set(i, ep_bnib(b, i));
        i = i + 1;
    }
    if p < 256 {
        ep_set(p, v);
    }
    return 0;
}

// Base b's nibble i.
@total fn ep_bnib(b: u64, i: u64) -> u64 {
    if b == 1 {
        return wadd(wmul(7, i), 3) & 15;
    }
    if b == 2 {
        return 15;
    }
    return 0;
}

// Nibble i (< 256) to v everywhere it is kept.
fn ep_set(i: u64, v: u64) -> u64 {
    if i >= 256 || v > 15 {
        exit(2);
    }
    ep_nib[i] = v;
    ep_a[i] = v;
    if i < 64 {
        pf_path[i] = v;
        let q = i / 2;
        if i % 2 == 0 {
            ep_k[q] = (v << 4) | (ep_k[q] & 15);
        } else {
            ep_k[q] = (ep_k[q] & 0xf0) | v;
        }
    }
    return 0;
}

// Pairs 1 and 2 at length n over the current nibbles.
@pre(n <= 200) fn ep_mm(n: u64) -> u64 {
    let leaf = 0;
    while leaf <= 1 fuel 2 {
        let sl = ep_spec(0, n, leaf);
        ep_clear();
        let got = mm_hp(ep_out, 512, EP_OFF, ep_a, n, leaf);
        ep_cmp(0, n, 0, leaf, got, sl);
        ep_clear();
        got = mm_hp_long(ep_out, 512, EP_OFF, ep_a, n, leaf);
        ep_cmp(1, n, 0, leaf, got, sl);
        leaf = leaf + 1;
    }
    return 0;
}

fn ep_pairs12() -> u64 {
    let n = 0;
    while n <= 200 fuel 201 {
        let b = 0;
        while b < 3 fuel 3 {
            ep_base(b, 256, 0);
            ep_mm(n);
            b = b + 1;
        }
        b = 0;
        while b < 2 fuel 2 {
            let p = 0;
            ep_base(b, 256, 0);
            while p < n && p < 200 fuel 200 {
                let v = 0;
                while v < 16 fuel 16 {
                    ep_set(p, v);
                    ep_mm(n);
                    v = v + 1;
                }
                ep_set(p, ep_bnib(b, p));
                p = p + 1;
            }
            b = b + 1;
        }
        n = n + 1;
    }
    return 0;
}

// Pair 3 and v2_hp's leaf paths over the current key.
fn ep_key() -> u64 {
    let s = 0;
    while s <= 64 fuel 65 {
        let sl = ep_spec(s, 64, 1);
        ep_clear();
        let got = pf_hp_key(ep_out, 512, EP_OFF, ep_k, s);
        ep_cmp(2, s, 64, 1, got, sl);
        ep_clear();
        got = v2_hp(ep_out, 512, EP_OFF, ep_k, s, 64, 1);
        ep_cmp(4, s, 64, 1, got, sl);
        s = s + 1;
    }
    return 0;
}

fn ep_pair3() -> u64 {
    let b = 0;
    while b < 3 fuel 3 {
        ep_base(b, 256, 0);
        ep_key();
        b = b + 1;
    }
    b = 0;
    while b < 2 fuel 2 {
        let p = 0;
        ep_base(b, 256, 0);
        while p < 64 fuel 64 {
            let v = 0;
            while v < 16 fuel 16 {
                ep_set(p, v);
                ep_key();
                v = v + 1;
            }
            ep_set(p, ep_bnib(b, p));
            p = p + 1;
        }
        b = b + 1;
    }
    return 0;
}

// Pairs 4 and 5 over every range of the current path and key.
fn ep_ranges() -> u64 {
    let s = 0;
    while s <= 64 fuel 65 {
        let e = s;
        while e <= 64 fuel 65 {
            let sl = 0;
            let got = 0;
            if s < 64 && e < 64 {
                sl = ep_spec(s, e, 0);
                ep_clear();
                got = pf_hp_path(ep_out, 512, EP_OFF, s, e);
                ep_cmp(3, s, e, 0, got, sl);
            }
            let leaf = 0;
            while leaf <= 1 fuel 2 {
                sl = ep_spec(s, e, leaf);
                ep_clear();
                got = v2_hp(ep_out, 512, EP_OFF, ep_k, s, e, leaf);
                ep_cmp(4, s, e, leaf, got, sl);
                leaf = leaf + 1;
            }
            e = e + 1;
        }
        s = s + 1;
    }
    return 0;
}

fn ep_pair45() -> u64 {
    let b = 0;
    while b < 3 fuel 3 {
        ep_base(b, 256, 0);
        ep_ranges();
        b = b + 1;
    }
    b = 0;
    while b < 2 fuel 2 {
        let p = 0;
        ep_base(b, 256, 0);
        while p < 64 fuel 64 {
            ep_set(p, 15);
            ep_ranges();
            ep_set(p, 1);
            ep_ranges();
            ep_set(p, ep_bnib(b, p));
            p = p + 1;
        }
        b = b + 1;
    }
    return 0;
}

fn main() -> u64 {
    mpt_init();
    ep_pairs12();
    ep_pair3();
    ep_pair45();
    let k = 0;
    while k < 5 fuel 5 {
        ep_say(k);
        put_num(ep_n[k]);
        ep_say(5);
        put('\n');
        k = k + 1;
    }
    flush();
    return 0;
}
