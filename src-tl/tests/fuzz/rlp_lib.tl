@kinds("fuzz harness: token kinds live in u64 arrays and compare as numbers");
// frl_: code shared by the rlp and rlp_diff fuzz targets (fuzz/rlp.tl,
// fuzz/rlp_diff.tl). Links after rlp.tl (the shared decoder rlp_hdr/
// rlp_check_at and span writers rlp_put_*_s) and node/rlp.tl (the node's
// stream encoder enc_*).
//
// Token streams: an RLP value as a flat pre-order list of tokens, three
// streams (s = 0, 1, 2) of FRL_MAXT tokens each in the frl_k/a/l/p/c
// arrays at index s * FRL_MAXT + i:
//   FRL_STR   a = payload address, l = payload length
//   FRL_OPEN  a list; c = its payload length (computed by frl_sizes)
//   FRL_WOPEN a string whose payload is the encoding of its children
//             (node enc_wrap_end with 0x80: typed txs in a block body)
//   FRL_CLOSE ends the innermost OPEN or WOPEN
//   FRL_U64   a = value (rlp_put_u64_s / enc_u64 / rlp_u64)
//   FRL_UBE   a = address, l = length of a big-endian integer, leading
//             zeros allowed (rlp_put_uint_be_s / rlp_uint)
//   FRL_BOOL  a = 0 or 1 (enc_bool / rlp_bool)
// p is the item's start, for streams decoded from bytes.
//
// frl_ref_hdr / frl_ref_parse are an independent reference decoder of the
// canonical rules rlp.tl documents (alloy_rlp's), written from the spec, not
// from rlp.tl's code; frl_walk decodes the same bytes through rlp.tl's
// rlp_hdr, so the two streams can be compared.

const FRL_MAXT = 600000;
const FRL_STR = 0;
const FRL_OPEN = 1;
const FRL_CLOSE = 2;
const FRL_U64 = 3;
const FRL_UBE = 4;
const FRL_BOOL = 5;
const FRL_WOPEN = 6;
// rlp_check_at's depth rule: an item enclosed by this many lists is refused
const FRL_DEPTH = 1025;

var frl_k: [u64; 1800000];
var frl_a: [u64; 1800000];
var frl_l: [u64; 1800000];
var frl_p: [u64; 1800000];
var frl_c: [u64; 1800000];
var frl_n: [u64; 3];
// a stack (list ends, open token indices, accumulators)
var frl_se: [u64; 600002];
var frl_sa: [u64; 600002];
var frl_sk: [u64; 600002];

// the reference header: payload start, length, kind (1 list), item end
var frl_ho: u64;
var frl_hl: u64;
var frl_hk: u64;
var frl_he: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_ix(s: u64, i: u64) -> u64 {
    return s * FRL_MAXT + i;
}

// Append a token to stream s; 0 when the stream is full.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_emit(s: u64, k: u64, a: u64, l: u64, p: u64) -> u64 {
    let i = frl_n[s];
    if i >= FRL_MAXT {
        return 0;
    }
    let x = frl_ix(s, i);
    frl_k[x] = k;
    frl_a[x] = a;
    frl_l[x] = l;
    frl_p[x] = p;
    frl_c[x] = 0;
    frl_n[s] = i + 1;
    return 1;
}

// ---- reference decoder ----

// One header at q, the item ending by lim. 0 ok; 1 short, 2 single byte
// wrapped, 3 non-canonical size, 4 size overflow.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_ref_hdr(q: u64, lim: u64) -> u64 {
    if q >= lim {
        return 1;
    }
    let avail = lim - q;
    let b = load8(q);
    if b < 128 {
        frl_ho = q;
        frl_hl = 1;
        frl_hk = 0;
        frl_he = q + 1;
        return 0;
    }
    let kind = 0;
    let t = b - 128;
    if b >= 192 {
        kind = 1;
        t = b - 192;
    }
    let len = t;
    let hl = 1;
    if t >= 56 {
        let ll = t - 55;
        if ll >= 8 {
            // a length of 2^56 or more never fits any input
            return 4;
        }
        if avail < 1 + ll {
            return 1;
        }
        if load8(q + 1) == 0 {
            return 3;
        }
        len = 0;
        let i = 0;
        while i < ll fuel 8 {
            len = (len << 8) | load8(q + 1 + i);
            i = i + 1;
        }
        if len < 56 {
            return 3;
        }
        hl = 1 + ll;
    }
    if len > avail - hl {
        return 1;
    }
    if kind == 0 && len == 1 {
        if load8(q + 1) < 128 {
            return 2;
        }
    }
    frl_ho = q + hl;
    frl_hl = len;
    frl_hk = kind;
    frl_he = q + hl + len;
    return 0;
}

// Decode p[0..n) as exactly one item into stream s (STR/OPEN/CLOSE); 0 ok,
// else an error (11 trailing bytes, 12 too deep, 13 stream full).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_ref_parse(s: u64, p: u64, n: u64) -> u64 {
    frl_n[s] = 0;
    let lim = p + n;
    let e = frl_ref_hdr(p, lim);
    if e != 0 {
        return e;
    }
    if frl_he != lim {
        return 11;
    }
    if frl_hk == 0 {
        frl_emit(s, FRL_STR, frl_ho, frl_hl, p);
        return 0;
    }
    frl_emit(s, FRL_OPEN, frl_ho, frl_hl, p);
    let d = 1;
    frl_se[1] = frl_he;
    let q = frl_ho;
    let it = 0;
    while it < 4194304 fuel 4194304 {
        it = it + 1;
        if q == frl_se[d] {
            if frl_emit(s, FRL_CLOSE, 0, 0, q) == 0 {
                return 13;
            }
            d = d - 1;
            if d == 0 {
                return 0;
            }
        } else {
            if d >= FRL_DEPTH {
                return 12;
            }
            let e2 = frl_ref_hdr(q, frl_se[d]);
            if e2 != 0 {
                return e2;
            }
            let k = FRL_STR;
            if frl_hk == 1 {
                k = FRL_OPEN;
            }
            if frl_emit(s, k, frl_ho, frl_hl, q) == 0 {
                return 13;
            }
            if frl_hk == 1 {
                d = d + 1;
                frl_se[d] = frl_he;
                q = frl_ho;
            } else {
                q = frl_he;
            }
        }
    }
    return 13;
}

// The same decode through rlp.tl's rlp_hdr (the decoder every rlp_list /
// rlp_str caller uses), into stream s. 0 ok, else rlp_hdr's error, 11
// trailing, 12 depth, 13 full, 14 a span outside its list.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_walk(s: u64, p: u64, n: u64) -> u64 {
    frl_n[s] = 0;
    let lim = p + n;
    let e = rlp_hdr(p, lim);
    if e != 0 {
        return e;
    }
    if rd_end != lim {
        return 11;
    }
    if rd_list == 0 {
        frl_emit(s, FRL_STR, rd_off, rd_len, p);
        return 0;
    }
    frl_emit(s, FRL_OPEN, rd_off, rd_len, p);
    let d = 1;
    frl_se[1] = rd_end;
    let q = rd_off;
    let it = 0;
    while it < 4194304 fuel 4194304 {
        it = it + 1;
        if q == frl_se[d] {
            if frl_emit(s, FRL_CLOSE, 0, 0, q) == 0 {
                return 13;
            }
            d = d - 1;
            if d == 0 {
                return 0;
            }
        } else {
            if d >= FRL_DEPTH {
                return 12;
            }
            let e2 = rlp_hdr(q, frl_se[d]);
            if e2 != 0 {
                return e2;
            }
            // rlp_hdr's span must lie inside the enclosing list
            if rd_off < q || rd_end > frl_se[d] || rd_end < rd_off {
                return 14;
            }
            if wsub(rd_end, rd_off) != rd_len {
                return 14;
            }
            let k = FRL_STR;
            if rd_list == 1 {
                k = FRL_OPEN;
            }
            if frl_emit(s, k, rd_off, rd_len, q) == 0 {
                return 13;
            }
            if rd_list == 1 {
                d = d + 1;
                frl_se[d] = rd_end;
                q = rd_off;
            } else {
                q = rd_end;
            }
        }
    }
    return 13;
}

// 1 when streams s and t hold the same tokens (kind, address, length, start).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_same(s: u64, t: u64) -> u64 {
    let n = frl_n[s];
    if frl_n[t] != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 600000 {
        let x = frl_ix(s, i);
        let y = frl_ix(t, i);
        if frl_k[x] != frl_k[y] || frl_a[x] != frl_a[y] || frl_l[x] != frl_l[y] || frl_p[x] != frl_p[y] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- sizes ----

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_blen(v: u64) -> u64 {
    let n = 0;
    while v > 0 && n < 8 fuel 9 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_hlen(len: u64) -> u64 {
    if len < 56 {
        return 1;
    }
    return 1 + frl_blen(len);
}

// Leading zero bytes of the n bytes at a.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_lead(a: u64, n: u64) -> u64 {
    let z = 0;
    while z < n fuel 16777216 {
        if load8(a + z) != 0 {
            break;
        }
        z = z + 1;
    }
    return z;
}

// The encoded size of a non-container token at x.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_tsize(x: u64) -> u64 {
    let k = frl_k[x];
    let a = frl_a[x];
    let l = frl_l[x];
    if k == FRL_STR {
        if l == 1 {
            if load8(a) < 128 {
                return 1;
            }
        }
        return wadd(frl_hlen(l), l);
    }
    if k == FRL_U64 {
        if a < 128 {
            return 1;
        }
        return 1 + frl_blen(a);
    }
    if k == FRL_UBE {
        let z = frl_lead(a, l);
        let m = l - z;
        if m == 1 {
            if load8(a + z) < 128 {
                return 1;
            }
        }
        return wadd(frl_hlen(m), m);
    }
    return 1;
}

// Payload sizes of every container of stream s into frl_c; returns the
// encoded size of the whole stream.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_sizes(s: u64) -> u64 {
    let n = frl_n[s];
    let d = 0;
    frl_sa[0] = 0;
    let i = 0;
    while i < n fuel 600000 {
        let x = frl_ix(s, i);
        let k = frl_k[x];
        if k == FRL_OPEN || k == FRL_WOPEN {
            if d < 600000 {
                d = d + 1;
                frl_sk[d] = x;
                frl_sa[d] = 0;
            }
        } else if k == FRL_CLOSE {
            if d > 0 {
                let pay = frl_sa[d];
                frl_c[frl_sk[d]] = pay;
                d = d - 1;
                frl_sa[d] = wadd(frl_sa[d], wadd(frl_hlen(pay), pay));
            }
        } else {
            frl_sa[d] = wadd(frl_sa[d], frl_tsize(x));
        }
        i = i + 1;
    }
    return frl_sa[0];
}

// ---- encoders ----

// Stream s through rlp.tl's span writers into buf[0..cap); returns the
// bytes written (each writer halts past cap: give it exactly the size).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_enc_sh(s: u64, buf: u64, cap: u64) -> u64 {
    let n = frl_n[s];
    let o = 0;
    let i = 0;
    while i < n fuel 600000 {
        let x = frl_ix(s, i);
        let k = frl_k[x];
        if k == FRL_OPEN {
            o = wadd(o, rlp_put_hdr_s(buf, cap, o, 0xc0, frl_c[x]));
        } else if k == FRL_WOPEN {
            o = wadd(o, rlp_put_hdr_s(buf, cap, o, 0x80, frl_c[x]));
        } else if k == FRL_STR {
            o = wadd(o, rlp_put_bytes_s(buf, cap, o, frl_a[x], frl_l[x]));
        } else if k == FRL_U64 {
            o = wadd(o, rlp_put_u64_s(buf, cap, o, frl_a[x]));
        } else if k == FRL_UBE {
            o = wadd(o, rlp_put_uint_be_s(buf, cap, o, frl_a[x], frl_l[x]));
        } else if k == FRL_BOOL {
            o = wadd(o, rlp_put_u64_s(buf, cap, o, frl_a[x]));
        }
        i = i + 1;
    }
    return o;
}

var frl_ndinit: u64;

// Stream s through the node's stream encoder (enc_*), output at wb[0..wp];
// fault is enc_fault (0: none). Returns wp.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_enc_nd(s: u64, fault: u64) -> u64 {
    if frl_ndinit == 0 {
        enc_init();
        frl_ndinit = 1;
    }
    wp = 0;
    cap_full = 0;
    enc_fault = fault;
    enc_nh = 0;
    let n = frl_n[s];
    let d = 0;
    let i = 0;
    while i < n fuel 600000 {
        let x = frl_ix(s, i);
        let k = frl_k[x];
        if k == FRL_OPEN || k == FRL_WOPEN {
            if d < 600000 {
                d = d + 1;
                frl_sk[d] = k;
                frl_sa[d] = enc_list_begin();
            }
        } else if k == FRL_CLOSE {
            if d > 0 {
                if frl_sk[d] == FRL_OPEN {
                    enc_list_end(frl_sa[d]);
                } else {
                    enc_wrap_end(frl_sa[d], 0x80);
                }
                d = d - 1;
            }
        } else if k == FRL_STR {
            enc_str(frl_a[x], frl_l[x]);
        } else if k == FRL_U64 {
            enc_u64(frl_a[x]);
        } else if k == FRL_UBE {
            let z = frl_lead(frl_a[x], frl_l[x]);
            enc_str(frl_a[x] + z, frl_l[x] - z);
        } else if k == FRL_BOOL {
            enc_bool(frl_a[x]);
        }
        i = i + 1;
    }
    enc_fault = 0;
    return wp;
}

// ---- typed decode ----

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 33554432 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var frl_tstep: u64;

// Decode buf[0..n) with rlp.tl's typed readers as stream s says it was
// built: 0 when every token reads back as itself and the bytes end with
// the stream; else a code saying what differed (1..12), the token index in
// frl_tstep.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frl_tdec(s: u64, buf: u64, n: u64) -> u64 {
    let cnt = frl_n[s];
    let q = buf;
    let lim = buf + n;
    let d = 0;
    let i = 0;
    while i < cnt fuel 600000 {
        frl_tstep = i;
        let x = frl_ix(s, i);
        let k = frl_k[x];
        let a = frl_a[x];
        let l = frl_l[x];
        if k == FRL_OPEN {
            if rlp_list(q, lim) != 0 {
                return 1;
            }
            if rd_len != frl_c[x] {
                return 2;
            }
            if d < 600000 {
                d = d + 1;
                frl_se[d] = lim;
            }
            lim = rd_end;
            q = rd_off;
        } else if k == FRL_WOPEN {
            if rlp_str(q, lim) != 0 {
                return 3;
            }
            if rd_len != frl_c[x] {
                return 2;
            }
            if d < 600000 {
                d = d + 1;
                frl_se[d] = lim;
            }
            lim = rd_end;
            q = rd_off;
        } else if k == FRL_CLOSE {
            if q != lim {
                return 4;
            }
            if d == 0 {
                return 5;
            }
            lim = frl_se[d];
            d = d - 1;
        } else if k == FRL_STR {
            if rlp_str(q, lim) != 0 {
                return 6;
            }
            if rd_len != l || frl_eqb(rd_off, a, l) == 0 {
                return 7;
            }
            let e2 = rd_end;
            if rlp_fixed(q, lim, l) != 0 {
                return 6;
            }
            if rlp_fixed(q, lim, l + 1) != RLP_E_LENGTH {
                return 6;
            }
            q = e2;
        } else if k == FRL_U64 {
            if rlp_u64(q, lim) != 0 {
                return 8;
            }
            if rd_val != a {
                return 9;
            }
            q = rd_end;
        } else if k == FRL_UBE {
            let z = frl_lead(a, l);
            if rlp_uint(q, lim, l) != 0 {
                return 10;
            }
            if rd_len != l - z || frl_eqb(rd_off, a + z, l - z) == 0 {
                return 11;
            }
            q = rd_end;
        } else if k == FRL_BOOL {
            if rlp_bool(q, lim) != 0 {
                return 12;
            }
            if rd_val != a {
                return 12;
            }
            q = rd_end;
        }
        i = i + 1;
    }
    frl_tstep = cnt;
    if q != buf + n || d != 0 {
        return 4;
    }
    return 0;
}
