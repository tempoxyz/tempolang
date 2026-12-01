@kinds("fuzz harness: compares fuzz/rlp_lib.tl FRL_ token kinds as numbers");
// Fuzz target rlp: bytes -> rlp.tl's decoders -> encoders -> the same bytes.
//
// Input: a selector byte, then the bytes under test (at most 256 KiB).
// selector & 3:
//   0, 1  whole item: rlp_check_at and rlp_check against the reference
//         decoder (fuzz/rlp_lib.tl frl_ref_parse) and a walk through
//         rlp_hdr (frl_walk); an accepted item re-encodes through rlp.tl's
//         span writers and through the node's stream encoder to exactly
//         the input bytes (RLP is canonical), and every string in it is
//         read back with the typed readers (rlp_str/list/uint/u64/bool)
//   2     as 0, plus rlp_hdr against the reference header at the first 64
//         offsets, with limits short of the end
//   3     one scalar: rlp_uint(maxb = (selector >> 2) % 40), rlp_u64,
//         rlp_bool, rlp_fixed against the reference, and re-encoding
//
// fz_fail codes:
//   1  rlp_check_at accepts what the reference rejects
//   2  rlp_check_at rejects what the reference accepts
//   3  rlp_check(buf, 0, n) differs from rlp_check_at(buf, buf + n)
//   4  the rlp_hdr walk and the reference disagree on accept / reject
//   5  the rlp_hdr walk and the reference decode different items
//   6  the encoded size computed from the decoded items is not the input's
//   7  a list's decoded payload length is not the sum of its items
//   8  rlp_put_*_s re-encoding differs from the accepted input
//   9  node enc_* re-encoding differs from the accepted input
//   10 rlp_str refuses a string the walk accepted
//   11 rlp_list does not say RLP_E_STRING for a string
//   12 rlp_uint(maxb 32) accept / reject differs from the reference rule
//   13 rlp_uint(maxb len - 1) is not RLP_E_TOOBIG
//   14 rlp_u64 refuses a canonical integer of <= 8 bytes or reads another value
//   15 rlp_put_u64_s of the value read does not give the item's bytes
//   16 rlp_put_uint_be_s of the payload does not give the item's bytes
//   17 rlp_bool accept / reject differs from the reference rule
//   19 rlp_list / rlp_str disagree with the walk on a list
//   20 rlp_hdr and the reference header disagree on accept / reject
//   21 rlp_hdr and the reference header read different spans
//   22 rlp_uint (scalar) differs from the reference
//   23 rlp_u64 (scalar) differs from the reference
//   24 rlp_u64 (scalar) reads another value
//   25 rlp_bool (scalar) differs from the reference
//   26 rlp_fixed (scalar) differs from the reference
//   27 rlp_put_uint_be_s of an accepted scalar is not its bytes
//   28 rlp_put_bytes_s of an accepted string is not its bytes
//   29 node enc_str of an accepted string is not its bytes

const FRD_MAXN = 262144;
const FRD_OBN = 262208;
var frd_ob: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_buf() -> u64 {
    if frd_ob == 0 {
        frd_ob = arena_alloc(FRD_OBN);
    }
    return frd_ob;
}

// Big-endian value of the n <= 8 bytes at a.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_be(a: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n && i < 8 fuel 8 {
        v = (v << 8) | load8(a + i);
        i = i + 1;
    }
    return v;
}

// Typed reads of the items of stream 0 (decoded from d[0..m)).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_typed(d: u64, m: u64) -> u64 {
    let lim = d + m;
    let ob = frd_buf();
    let cnt = frl_n[0];
    if cnt > 4096 {
        cnt = 4096;
    }
    let i = 0;
    while i < cnt fuel 4096 {
        let x = frl_ix(0, i);
        let k = frl_k[x];
        let pos = frl_p[x];
        let a = frl_a[x];
        let l = frl_l[x];
        if k == FRL_STR {
            let ilen = wsub(a + l, pos);
            if rlp_str(pos, lim) != 0 {
                fz_fail(10);
            }
            if rlp_list(pos, lim) != RLP_E_STRING {
                fz_fail(11);
            }
            let canon = 0;
            if l == 0 {
                canon = 1;
            } else if load8(a) != 0 {
                canon = 1;
            }
            let eu = rlp_uint(pos, lim, 32);
            let want = 0;
            if canon == 1 && l <= 32 {
                want = 1;
            }
            if (eu == 0) != want {
                fz_fail(12);
            }
            if l > 0 {
                if rlp_uint(pos, lim, l - 1) != RLP_E_TOOBIG {
                    fz_fail(13);
                }
            }
            if canon == 1 && l <= 8 {
                if rlp_u64(pos, lim) != 0 {
                    fz_fail(14);
                }
                let v = rd_val;
                if v != frd_be(a, l) {
                    fz_fail(14);
                }
                if ilen <= 16 {
                    let w = rlp_put_u64_s(ob, ilen, 0, v);
                    if w != ilen || frl_eqb(ob, pos, ilen) == 0 {
                        fz_fail(15);
                    }
                }
            }
            if canon == 1 && l <= 32 {
                let w2 = rlp_put_uint_be_s(ob, ilen, 0, a, l);
                if w2 != ilen || frl_eqb(ob, pos, ilen) == 0 {
                    fz_fail(16);
                }
            }
            let bw = 0;
            if l == 0 {
                bw = 1;
            } else if l == 1 && load8(a) == 1 {
                bw = 1;
            }
            if (rlp_bool(pos, lim) == 0) != bw {
                fz_fail(17);
            }
        } else if k == FRL_OPEN {
            if rlp_list(pos, lim) != 0 {
                fz_fail(19);
            }
            if rd_off != a || rd_len != l {
                fz_fail(19);
            }
            if rlp_str(pos, lim) != RLP_E_LIST {
                fz_fail(19);
            }
        }
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_whole(d: u64, m: u64) -> u64 {
    let e1 = rlp_check_at(d, d + m);
    let e2 = frl_ref_parse(0, d, m);
    if e2 == 13 {
        return 0;
    }
    if e1 == 0 && e2 != 0 {
        fz_fail(1);
    }
    if e1 != 0 && e2 == 0 {
        fz_fail(2);
    }
    if rlp_check(d, 0, m) != e1 {
        fz_fail(3);
    }
    let e3 = frl_walk(1, d, m);
    if e3 == 13 {
        return 0;
    }
    if (e3 == 0) != (e2 == 0) {
        fz_fail(4);
    }
    if e2 != 0 {
        return 0;
    }
    if frl_same(0, 1) == 0 {
        fz_fail(5);
    }
    let tot = frl_sizes(0);
    if tot != m {
        fz_fail(6);
    }
    let cnt = frl_n[0];
    let i = 0;
    while i < cnt fuel 600000 {
        let x = frl_ix(0, i);
        if frl_k[x] == FRL_OPEN {
            if frl_c[x] != frl_l[x] {
                fz_fail(7);
            }
        }
        i = i + 1;
    }
    let ob = frd_buf();
    let w = frl_enc_sh(0, ob, m);
    if w != m || frl_eqb(ob, d, m) == 0 {
        fz_fail(8);
    }
    let w2 = frl_enc_nd(0, 0);
    if cap_full == 0 {
        if w2 != m || frl_eqb(wb, d, m) == 0 {
            fz_fail(9);
        }
    }
    frd_typed(d, m);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_hdrs(d: u64, m: u64) -> u64 {
    let i = 0;
    while i < m && i < 64 fuel 64 {
        let lim = d + m;
        let cut = i % 4;
        if cut > 0 && m - i > cut {
            lim = lim - cut;
        }
        let r1 = rlp_hdr(d + i, lim);
        let r2 = frl_ref_hdr(d + i, lim);
        if (r1 == 0) != (r2 == 0) {
            fz_fail(20);
        }
        if r1 == 0 {
            if rd_off != frl_ho || rd_len != frl_hl || rd_list != frl_hk || rd_end != frl_he {
                fz_fail(21);
            }
        }
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn frd_scalar(sel: u64, d: u64, m: u64) -> u64 {
    let maxb = (sel >> 2) % 40;
    let lim = d + m;
    let rh = frl_ref_hdr(d, lim);
    let isstr = 0;
    let canon = 0;
    if rh == 0 && frl_hk == 0 {
        isstr = 1;
        if frl_hl == 0 {
            canon = 1;
        } else if load8(frl_ho) != 0 {
            canon = 1;
        }
    }
    let ho = frl_ho;
    let hl = frl_hl;
    let he = frl_he;
    let wu = 0;
    if isstr == 1 && canon == 1 && hl <= maxb {
        wu = 1;
    }
    if (rlp_uint(d, lim, maxb) == 0) != wu {
        fz_fail(22);
    }
    let w8 = 0;
    if isstr == 1 && canon == 1 && hl <= 8 {
        w8 = 1;
    }
    if (rlp_u64(d, lim) == 0) != w8 {
        fz_fail(23);
    }
    if w8 == 1 {
        if rd_val != frd_be(ho, hl) {
            fz_fail(24);
        }
    }
    let wbo = 0;
    if isstr == 1 {
        if hl == 0 {
            wbo = 1;
        } else if hl == 1 && load8(ho) == 1 {
            wbo = 1;
        }
    }
    if (rlp_bool(d, lim) == 0) != wbo {
        fz_fail(25);
    }
    let wf = 0;
    if isstr == 1 && hl == maxb {
        wf = 1;
    }
    if (rlp_fixed(d, lim, maxb) == 0) != wf {
        fz_fail(26);
    }
    if isstr == 0 {
        return 0;
    }
    let ilen = he - d;
    let ob = frd_buf();
    if wu == 1 {
        let w = rlp_put_uint_be_s(ob, ilen, 0, ho, hl);
        if w != ilen || frl_eqb(ob, d, ilen) == 0 {
            fz_fail(27);
        }
    }
    let w2 = rlp_put_bytes_s(ob, ilen, 0, ho, hl);
    if w2 != ilen || frl_eqb(ob, d, ilen) == 0 {
        fz_fail(28);
    }
    frl_n[2] = 0;
    frl_emit(2, FRL_STR, ho, hl, d);
    let w3 = frl_enc_nd(2, 0);
    if cap_full == 0 {
        if w3 != ilen || frl_eqb(wb, d, ilen) == 0 {
            fz_fail(29);
        }
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let sel = load8(p);
    let d = p + 1;
    let m = n - 1;
    if m > FRD_MAXN {
        m = FRD_MAXN;
    }
    let mode = sel & 3;
    if mode == 3 {
        return frd_scalar(sel, d, m);
    }
    if mode == 2 {
        frd_hdrs(d, m);
    }
    return frd_whole(d, m);
}
