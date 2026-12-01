// Fuzz target snappy: net/snappy.tl's block format codec (sn_encode,
// sn_encode_at, sn_decode, sn_len, sn_max), against an independent
// reference decoder written from google/snappy's format_description.txt.
//
// Input: a selector byte, then the bytes under test (at most 256 KiB).
// selector & 1:
//   0  compress: x = the bytes shaped by (selector >> 1) & 3 (0 as is,
//      1 repeated, 2 run-length expanded, 3 x + 65530.. pseudo-random bytes
//      + x so a match sits at the 65536 offset limit); sn_encode(x) must
//      fit sn_max, carry |x| in its header, never use tag 11, decode
//      through sn_decode and the reference to x, refuse a cap of |x| - 1,
//      and encode the same bytes again (deterministic)
//   1  decompress arbitrary bytes with cap by (selector >> 1) & 3 (16 MiB,
//      the header's length, one less, 255): sn_decode must agree with the
//      reference (accept / reject and output) and an accepted output must
//      compress and decompress back to itself
//
// fz_fail codes:
//   80 sn_encode wrote more than sn_max(n) bytes
//   81 sn_len of the encoding is not n
//   82 sn_decode refused the encoding (or returned another length)
//   83 sn_decode of the encoding is not the input bytes
//   84 sn_decode with cap n - 1 accepted an n-byte encoding
//   85 the reference decoder refuses sn_encode's output, or reads other bytes
//   86 sn_encode is not deterministic, or sn_encode_at differs
//   87 sn_decode and the reference disagree on accept / reject
//   88 sn_decode and the reference produce different bytes
//   89 re-compressing an accepted output does not decode (sn_decode)
//   90 re-compressing an accepted output decodes to other bytes
//   91 an accepted output's length is not sn_len of the input
//   92 sn_encode emitted a tag 11 copy (it documents it never does)

const FSN_MAXN = 262144;
const FSN_XCAP = 655360;
const FSN_DCAP = 16777216;
const FSN_ECAP = 19660864;
const FSN_BAD = 18446744073709551615;
// The buffers (zeroed globals: their regions are known to the checker).
var fsn_xb: [u8; 655360];
var fsn_eb: [u8; 19660864];
var fsn_e2b: [u8; 19660864];
var fsn_db: [u8; 16777280];
var fsn_rb: [u8; 16777280];
var fsn_tag3: u64;

// min(x, FSN_MAXN)
fn fsn_clamp(x: u64) -> u64 {
    if x > FSN_MAXN {
        return FSN_MAXN;
    }
    return x;
}

// Reference decode of src[0..n) into dst with at most cap bytes: length
// or FSN_BAD. Counts tag 11 elements in fsn_tag3.
@span(src, n, dst, cap) @pre(cap <= FSN_DCAP) fn fsn_rdec(src: u64, n: u64, dst: u64, cap: u64) -> u64 {
    fsn_tag3 = 0;
    let v = 0;
    let i = 0;
    let done = 0;
    while i < 5 fuel 5 {
        if i >= n {
            return FSN_BAD;
        }
        let b = load8(src + i);
        v = v | ((b & 127) << (7 * i));
        i = i + 1;
        if b < 128 {
            done = 1;
            break;
        }
    }
    if done == 0 || v > 4294967295 || v > cap {
        return FSN_BAD;
    }
    let total = v;
    let o = 0;
    // each element takes a byte or more, so it < n and the it bound never ends it early
    let it = 0;
    while i < n && it < 16777216 fuel 16777216 {
        it = it + 1;
        let t = load8(src + i);
        i = i + 1;
        let kind = t & 3;
        if kind == 0 {
            let len = (t >> 2) + 1;
            if len > 60 {
                let nb = len - 60;
                if i > n || nb > n - i {
                    return FSN_BAD;
                }
                len = 0;
                let k = 0;
                while k < nb fuel 4 {
                    let q = i + k;
                    if q >= n {
                        return FSN_BAD;
                    }
                    len = len | (load8(src + q) << (8 * k));
                    k = k + 1;
                }
                if len >= 4294967296 {
                    return FSN_BAD;
                }
                len = len + 1;
                i = i + nb;
            }
            if i > n || o > total || len > n - i || len > total - o {
                return FSN_BAD;
            }
            let k2 = 0;
            while k2 < len fuel 16777216 {
                let q = o + k2;
                let s = i + k2;
                if q >= cap || s >= n {
                    return FSN_BAD;
                }
                store8(dst + q, load8(src + s));
                k2 = k2 + 1;
            }
            i = i + len;
            o = o + len;
        } else {
            let len = 0;
            let off = 0;
            if kind == 1 {
                if i >= n {
                    return FSN_BAD;
                }
                len = 4 + ((t >> 2) & 7);
                off = ((t >> 5) << 8) | load8(src + i);
                i = i + 1;
            } else if kind == 2 {
                if i > n || n - i < 2 {
                    return FSN_BAD;
                }
                len = (t >> 2) + 1;
                off = load8(src + i) | (load8(src + i + 1) << 8);
                i = i + 2;
            } else {
                if i > n || n - i < 4 {
                    return FSN_BAD;
                }
                fsn_tag3 = fsn_tag3 + 1;
                len = (t >> 2) + 1;
                off = load8(src + i) | (load8(src + i + 1) << 8) | (load8(src + i + 2) << 16) | (load8(src + i + 3) << 24);
                i = i + 4;
            }
            if off == 0 || off > o || o > total || len > total - o {
                return FSN_BAD;
            }
            let k3 = 0;
            while k3 < len fuel 64 {
                let q = o + k3;
                let s = o - off + k3;
                if q >= cap || s >= cap {
                    return FSN_BAD;
                }
                store8(dst + q, load8(dst + s));
                k3 = k3 + 1;
            }
            o = o + len;
        }
    }
    if o != total {
        return FSN_BAD;
    }
    return total;
}

@span(a, n, b, n) @pre(n <= FSN_ECAP) fn fsn_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 19660864 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// x shaped from d[0..m) into fsn_x; returns its length.
@span(d, m) @pre(m <= FSN_MAXN && sel <= 255) fn fsn_shape(sel: u64, d: u64, m: u64) -> u64 {
    let t = (sel >> 1) & 3;
    let x = bufaddr(fsn_xb);
    if t == 0 || m == 0 {
        let i = 0;
        while i < m fuel 262144 {
            store8(x + i, load8(d + i));
            i = i + 1;
        }
        return m;
    }
    if t == 1 {
        let u = m;
        if u > 4096 {
            u = 4096;
        }
        let tot = u * (1 + (sel >> 3));
        if tot > FSN_MAXN {
            tot = FSN_MAXN;
        }
        let i = 0;
        while i < tot fuel 262144 {
            let q = i % u;
            if q >= m {
                return 0;
            }
            store8(x + i, load8(d + q));
            i = i + 1;
        }
        return tot;
    }
    if t == 2 {
        let o = 0;
        let i = 0;
        while i < m && i + 1 < m && o < FSN_MAXN fuel 262144 {
            let b = load8(d + i);
            let c = (load8(d + i + 1) % 64) + 1;
            let j = 0;
            while j < c && o < FSN_MAXN fuel 64 {
                store8(x + o, b);
                o = o + 1;
                j = j + 1;
            }
            i = i + 2;
        }
        return o;
    }
    // x, then 65530 + (sel >> 3) pseudo-random bytes, then x again
    let u = m;
    if u > 65536 {
        u = 65536;
    }
    let o = 0;
    let i = 0;
    while i < u && i < m fuel 65536 {
        store8(x + o, load8(d + i));
        o = o + 1;
        i = i + 1;
    }
    let gap = 65530 + (sel >> 3);
    let r = 0x9e3779b97f4a7c15 ^ u;
    let j = 0;
    while j < gap fuel 65600 {
        r = wadd(wmul(r, 6364136223846793005), 1442695040888963407);
        store8(x + o, r >> 56);
        o = o + 1;
        j = j + 1;
    }
    i = 0;
    while i < u && i < m fuel 65536 {
        store8(x + o, load8(d + i));
        o = o + 1;
        i = i + 1;
    }
    return o;
}

@span(d, m) @pre(m <= FSN_MAXN && sel <= 255) fn fsn_compress(sel: u64, d: u64, m: u64) -> u64 {
    let n = fsn_shape(sel, d, m);
    let x = bufaddr(fsn_xb);
    let fsn_e = bufaddr(fsn_eb);
    let fsn_e2 = bufaddr(fsn_e2b);
    let fsn_d = bufaddr(fsn_db);
    let fsn_r = bufaddr(fsn_rb);
    if n > FSN_XCAP {
        // fsn_shape writes at most 2 * 65536 + 65530 + 31 bytes
        return 0;
    }
    let mx = sn_max(n);
    if mx > FSN_ECAP - 32 {
        // sn_max(n) is about 7 n / 6 here
        return 0;
    }
    let l = sn_encode(x, n, fsn_e, mx);
    if l > mx {
        fz_fail(80);
    }
    if sn_len(fsn_e, l) != n {
        fz_fail(81);
    }
    let r = sn_decode(fsn_e, l, fsn_d, n);
    if r != n {
        fz_fail(82);
    }
    if fsn_eq(fsn_d, x, n) == 0 {
        fz_fail(83);
    }
    if n > 0 {
        if sn_decode(fsn_e, l, fsn_d, n - 1) != U64_ALL {
            fz_fail(84);
        }
    }
    let rr = fsn_rdec(fsn_e, l, fsn_r, n);
    if rr != n || fsn_eq(fsn_r, x, n) == 0 {
        fz_fail(85);
    }
    if fsn_tag3 != 0 {
        fz_fail(92);
    }
    // again, at an offset of a larger buffer
    let off = sel >> 3;
    let l2 = sn_encode_at(x, n, fsn_e2, mx + off, off);
    if l2 != l || fsn_eq(fsn_e2 + off, fsn_e, l) == 0 {
        fz_fail(86);
    }
    return 0;
}

@span(d, m) @pre(m <= FSN_MAXN && sel <= 255) fn fsn_decompress(sel: u64, d: u64, m: u64) -> u64 {
    let t = (sel >> 1) & 3;
    let fsn_e = bufaddr(fsn_eb);
    let fsn_d = bufaddr(fsn_db);
    let fsn_r = bufaddr(fsn_rb);
    let cap = FSN_DCAP;
    let hl = sn_len(d, m);
    if t == 1 && hl != U64_ALL && hl <= FSN_DCAP {
        cap = hl;
    } else if t == 2 && hl != U64_ALL && hl <= FSN_DCAP && hl > 0 {
        cap = hl - 1;
    } else if t == 3 {
        cap = 255;
    }
    let r = sn_decode(d, m, fsn_d, cap);
    let rr = fsn_rdec(d, m, fsn_r, cap);
    if (r == U64_ALL) != (rr == FSN_BAD) {
        fz_fail(87);
    }
    if r == U64_ALL {
        return 0;
    }
    if r != rr || r > FSN_DCAP || fsn_eq(fsn_d, fsn_r, r) == 0 {
        fz_fail(88);
    }
    if r != hl {
        fz_fail(91);
    }
    let mx = sn_max(r);
    if mx > FSN_ECAP {
        return 0;
    }
    let l = sn_encode(fsn_d, r, fsn_e, mx);
    if l > mx {
        fz_fail(80);
    }
    let r2 = sn_decode(fsn_e, l, fsn_r, r);
    if r2 != r {
        fz_fail(89);
    }
    if fsn_eq(fsn_r, fsn_d, r) == 0 {
        fz_fail(90);
    }
    return 0;
}

@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let sel = load8(p);
    let m = fsn_clamp(n - 1);
    let d = mem_sl(p, n, 1, m);
    if (sel & 1) == 0 {
        return fsn_compress(sel, d, m);
    }
    return fsn_decompress(sel, d, m);
}
