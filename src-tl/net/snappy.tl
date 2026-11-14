// Snappy block format (google/snappy format_description.txt), the
// compression devp2p v5 applies to every message after Hello (EIP-706):
// a varint of the uncompressed length, then literals and copies.
//
// Build: net/snappy.tl YOURS.tl (+ rt.tl for arena_alloc).
// API (arena addresses):
//   sn_decode(src, n, dst, cap) -> length | U64_ALL   strict: a length
//       over cap (devp2p caps messages at 16 MiB), a copy reaching before
//       the output's start or past its end, a truncated element or a
//       total that differs from the header is refused
//   sn_len(src, n) -> the header's uncompressed length | U64_ALL
//   sn_encode(src, n, dst) -> length      dst needs sn_max(n) bytes
//   sn_max(n) -> 32 + n + n / 6
// The encoder is greedy over a 4-byte hash table (14 bits, positions of
// the current call only): literals up to 2^32, copies of 4..64 bytes with a
// 1-byte offset (tag 01) when they fit, else a 2-byte offset (tag 10);
// offsets stay under 65536, so it never emits tag 11 (the decoder takes
// all four).

const SN_HBITS = 14;
var sn_tab: [u64; 16384];
var sn_hlen: u64;

fn sn_max(n: u64) -> u64 {
    return 32 + n + n / 6;
}

// The varint at src[0..n]: value in sn_v, its byte count returned (0 bad).
var sn_v: u64;
fn sn_varint(src: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n && i < 5 fuel 5 {
        let b = load8(src + i);
        v = v | ((b & 127) << (7 * i));
        i = i + 1;
        if b < 128 {
            if v > 4294967295 {
                return 0;
            }
            sn_v = v;
            return i;
        }
    }
    return 0;
}

fn sn_len(src: u64, n: u64) -> u64 {
    if sn_varint(src, n) == 0 {
        return U64_ALL;
    }
    return sn_v;
}

fn sn_decode(src: u64, n: u64, dst: u64, cap: u64) -> u64 {
    let h = sn_varint(src, n);
    if h == 0 || sn_v > cap {
        return U64_ALL;
    }
    let total = sn_v;
    let i = h;
    let o = 0;
    while i < n fuel 1099511627776 {
        let t = load8(src + i);
        i = i + 1;
        let kind = t & 3;
        if kind == 0 {
            let ln = (t >> 2) + 1;
            if ln > 60 {
                let nb = ln - 60;
                if i + nb > n {
                    return U64_ALL;
                }
                ln = 0;
                let k = 0;
                while k < nb fuel 4 {
                    ln = ln | (load8(src + i + k) << (8 * k));
                    k = k + 1;
                }
                ln = ln + 1;
                i = i + nb;
            }
            if i + ln > n || o + ln > total {
                return U64_ALL;
            }
            let k = 0;
            while k < ln fuel 4294967296 {
                store8(dst + o + k, load8(src + i + k));
                k = k + 1;
            }
            i = i + ln;
            o = o + ln;
        } else {
            let ln = 0;
            let off = 0;
            if kind == 1 {
                if i + 1 > n {
                    return U64_ALL;
                }
                ln = 4 + ((t >> 2) & 7);
                off = ((t >> 5) << 8) | load8(src + i);
                i = i + 1;
            } else {
                if kind == 2 {
                    if i + 2 > n {
                        return U64_ALL;
                    }
                    off = load8(src + i) | (load8(src + i + 1) << 8);
                    i = i + 2;
                } else {
                    if i + 4 > n {
                        return U64_ALL;
                    }
                    off = load8(src + i) | (load8(src + i + 1) << 8) | (load8(src + i + 2) << 16) | (load8(src + i + 3) << 24);
                    i = i + 4;
                }
                ln = (t >> 2) + 1;
            }
            if off == 0 || off > o || o + ln > total {
                return U64_ALL;
            }
            // byte at a time: an overlapping copy repeats the pattern
            let k = 0;
            while k < ln fuel 64 {
                store8(dst + o + k, load8(dst + o + k - off));
                k = k + 1;
            }
            o = o + ln;
        }
    }
    if o != total {
        return U64_ALL;
    }
    return total;
}

fn sn_lit(src: u64, s: u64, e: u64, dst: u64, o: u64) -> u64 {
    if e == s {
        return o;
    }
    let ln = e - s - 1;
    if ln < 60 {
        store8(dst + o, ln << 2);
        o = o + 1;
    } else {
        let nb = 1;
        while (ln >> (8 * nb)) != 0 fuel 3 {
            nb = nb + 1;
        }
        store8(dst + o, (59 + nb) << 2);
        o = o + 1;
        let k = 0;
        while k < nb fuel 4 {
            store8(dst + o, (ln >> (8 * k)) & 255);
            o = o + 1;
            k = k + 1;
        }
    }
    let k = 0;
    while k < e - s fuel 4294967296 {
        store8(dst + o + k, load8(src + s + k));
        k = k + 1;
    }
    return o + e - s;
}

// One copy element of 4..64 bytes at offset off (< 65536).
fn sn_copy(dst: u64, o: u64, off: u64, ln: u64) -> u64 {
    if ln <= 11 && off < 2048 {
        store8(dst + o, 1 | ((ln - 4) << 2) | ((off >> 8) << 5));
        store8(dst + o + 1, off & 255);
        return o + 2;
    }
    store8(dst + o, 2 | ((ln - 1) << 2));
    store8(dst + o + 1, off & 255);
    store8(dst + o + 2, off >> 8);
    return o + 3;
}

fn sn_ld32(a: u64) -> u64 {
    return load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
}

fn sn_encode(src: u64, n: u64, dst: u64) -> u64 {
    let o = 0;
    let v = n;
    while v >= 128 fuel 5 {
        store8(dst + o, (v & 127) | 128);
        o = o + 1;
        v = v >> 7;
    }
    store8(dst + o, v);
    o = o + 1;
    let i = 0;
    while i < 16384 fuel 16384 {
        sn_tab[i] = 0;
        i = i + 1;
    }
    let lit = 0;
    i = 0;
    while i + 4 <= n fuel 1099511627776 {
        let w = sn_ld32(src + i);
        let hs = ((w * 0x1e35a7bd) & 4294967295) >> (32 - SN_HBITS);
        let cand = sn_tab[hs];
        sn_tab[hs] = i + 1;
        let m = 0;
        if cand != 0 && i - (cand - 1) < 65536 {
            let c = cand - 1;
            if sn_ld32(src + c) == w {
                m = 4;
                while i + m < n && load8(src + c + m) == load8(src + i + m) fuel 1099511627776 {
                    m = m + 1;
                }
                o = sn_lit(src, lit, i, dst, o);
                let off = i - c;
                let left = m;
                while left > 0 fuel 1099511627776 {
                    let ln = left;
                    if ln > 64 {
                        ln = 64;
                        if left - 64 < 4 {
                            ln = 60;
                        }
                    }
                    o = sn_copy(dst, o, off, ln);
                    left = left - ln;
                }
                i = i + m;
                lit = i;
            }
        }
        if m == 0 {
            i = i + 1;
        }
    }
    return sn_lit(src, lit, n, dst, o);
}
@legacy;
