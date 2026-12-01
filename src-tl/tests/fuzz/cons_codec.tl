// fz target cons_codec: the commonware simplex wire codec (consensus/codec.tl:
// cw_decode_vote, cw_decode_cert, cw_encode_vote, cw_encode_cert and the
// slice getters cw_payload_s, cw_vsig_s, cw_ssig_s, cw_msg_of, cw_round_of).
//
// Input byte 0 selects the mode, the rest is its data:
//   0  data decoded as a vote           (reference decoder differential,
//   1  data decoded as a certificate     canonical re-encode, decode again)
//   2  data describes a vote: built, encoded, decoded, compared, then every
//      prefix and a one-byte extension of the encoding must be rejected
//   3  the same for a certificate
// Every decoded message is also checked against ccz_ref, an independent
// decoder of the format written from codec.tl's header comment (canonical
// LEB128 UInts: no 0x00 final byte after the first, no bits past u64 / u32).
//
// fz_fail codes:
//  101 cw accepts what the reference rejects     102 the reverse
//  103 decoded kind/epoch/view/parent/signer differ from the reference
//  104 payload / vote sig / seed sig slices differ from the reference
//  105 signed message slice (cw_msg_of) differs  106 round slice differs
//  107 re-encode length != input length (canonical codec)
//  108 re-encode bytes != input bytes
//  109 re-encoded bytes rejected                 110 second decode differs
//  111 structured: encode then decode rejected (valid value)
//  112 structured: decoded fields != built value
//  113 structured: encoded length != reference length formula
//  114 structured: a strict prefix of the encoding was accepted
//  115 structured: the encoding plus one byte was accepted
//  116 structured: invalid value (signer > u32 or tag > 2) accepted
//  117 structured: encoding differs from the reference encoder
// (the structured modes also decode the encoding as the other message type
// and as every prefix, each against the reference: 101..106)

// ---- reference decoder ----
var ccz_rp: u64;     // position
var ccz_rbad: u64;
var ccz_rkind: u64;
var ccz_re: u64;
var ccz_rv: u64;
var ccz_rpar: u64;
var ccz_rsig: u64;
var ccz_roff_pay: u64;
var ccz_roff_vs: u64;
var ccz_roff_ss: u64;
var ccz_roff_msg: u64;
var ccz_rlen_msg: u64;
var ccz_rlen_round: u64;

// canonical LEB128 of at most bits bits at ccz_rp of the n bytes at b
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_leb(b: u64, n: u64, bits: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 11 fuel 11 {
        if ccz_rp >= n {
            ccz_rbad = 1;
            return 0;
        }
        let x = load8(b + ccz_rp);
        ccz_rp = ccz_rp + 1;
        let sh = 7 * i;
        if sh >= bits {
            ccz_rbad = 1;
            return 0;
        }
        let low = x & 127;
        let more = x >> 7;
        let room = bits - sh;          // bits still free
        if room < 7 {
            // this byte holds the top bits: no continuation, low < 2^room
            if more != 0 || (low >> room) != 0 {
                ccz_rbad = 1;
                return 0;
            }
        }
        v = v | (low << sh);
        if more == 0 {
            if i > 0 && low == 0 {
                ccz_rbad = 1;          // a redundant zero final byte
                return 0;
            }
            return v;
        }
        i = i + 1;
    }
    ccz_rbad = 1;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_rtake(n: u64, k: u64) -> u64 {
    if ccz_rp > n || n - ccz_rp < k {
        ccz_rbad = 1;
        ccz_rp = n;
        return 0;
    }
    let o = ccz_rp;
    ccz_rp = ccz_rp + k;
    return o;
}

// 1 when the n bytes at b are a whole vote (cert = 0) or certificate.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_ref(b: u64, n: u64, cert: u64) -> u64 {
    ccz_rp = 0;
    ccz_rbad = 0;
    ccz_rpar = 0;
    ccz_rsig = 0;
    if n == 0 {
        return 0;
    }
    ccz_rkind = load8(b);
    if ccz_rkind > 2 {
        return 0;
    }
    ccz_rp = 1;
    ccz_re = ccz_leb(b, n, 64);
    if ccz_rbad != 0 { return 0; }
    ccz_rv = ccz_leb(b, n, 64);
    if ccz_rbad != 0 { return 0; }
    ccz_rlen_round = ccz_rp - 1;
    ccz_roff_msg = 1;
    if ccz_rkind != 1 {
        ccz_rpar = ccz_leb(b, n, 64);
        if ccz_rbad != 0 { return 0; }
        ccz_roff_pay = ccz_rtake(n, 32);
        if ccz_rbad != 0 { return 0; }
    }
    ccz_rlen_msg = ccz_rp - 1;
    if cert == 0 {
        ccz_rsig = ccz_leb(b, n, 32);
        if ccz_rbad != 0 { return 0; }
    }
    ccz_roff_vs = ccz_rtake(n, 48);
    if ccz_rbad != 0 { return 0; }
    ccz_roff_ss = ccz_rtake(n, 48);
    if ccz_rbad != 0 { return 0; }
    if ccz_rp != n {
        return 0;
    }
    return 1;
}

// ---- helpers ----
var ccz_kv: u64;
// cw_kind as a plain number
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_kind() -> u64 {
    ccz_kv = cw_kind;
    return ccz_kv;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var ccz_enc: u64;    // 256 bytes: cw_encode_* output
var ccz_enc2: u64;   // 256 bytes: the reference encoder's output
var ccz_val: u64;    // 160 bytes: payload 32, vsig 48, ssig 48 of a built value
var ccz_ready: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_init() -> u64 {
    if ccz_ready == 0 {
        ccz_enc = arena_alloc(256);
        ccz_enc2 = arena_alloc(256);
        ccz_val = arena_alloc(160);
        ccz_ready = 1;
    }
    return 0;
}

// cw's decode of the n bytes at b against the reference; returns accept.
// cert: 0 vote, 1 certificate.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_check_dec(b: u64, n: u64, cert: u64) -> u64 {
    let want = ccz_ref(b, n, cert);
    let got = 0;
    if cert == 1 {
        got = cw_decode_cert(b, n);
    } else {
        got = cw_decode_vote(b, n);
    }
    if got == 1 && want == 0 {
        fz_fail(101);
    }
    if got != 1 && want == 1 {
        fz_fail(102);
    }
    if got != 1 {
        return 0;
    }
    if ccz_kind() != ccz_rkind || cw_epoch != ccz_re || cw_view != ccz_rv || cw_parent != ccz_rpar {
        fz_fail(103);
    }
    if cert == 0 && cw_signer != ccz_rsig {
        fz_fail(103);
    }
    let pay = cw_payload_s();
    if ccz_rkind != 1 {
        if pay != b + ccz_roff_pay {
            fz_fail(104);
        }
    } else if ccz_iszero(pay, 32) == 0 {
        fz_fail(104);
    }
    if cw_vsig_s() != b + ccz_roff_vs || cw_ssig_s() != b + ccz_roff_ss {
        fz_fail(104);
    }
    if cw_msglen != ccz_rlen_msg || cw_msg_of(ccz_rlen_msg) != b + ccz_roff_msg {
        fz_fail(105);
    }
    if cw_roundlen != ccz_rlen_round || cw_round_of(ccz_rlen_round) != b + 1 {
        fz_fail(106);
    }
    return 1;
}

// Re-encode what cw last decoded into ccz_enc; its length.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_reenc(cert: u64) -> u64 {
    if cert == 1 {
        return cw_encode_cert(ccz_enc, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload_s(), cw_vsig_s(), cw_ssig_s());
    }
    return cw_encode_vote(ccz_enc, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload_s(), cw_signer, cw_vsig_s(), cw_ssig_s());
}

// Modes 0 / 1: decode, then the canonical round trip.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_mode_dec(b: u64, n: u64, cert: u64) -> u64 {
    if ccz_check_dec(b, n, cert) == 0 {
        return 0;
    }
    let k = ccz_kind();
    let e = cw_epoch;
    let v = cw_view;
    let par = cw_parent;
    let sg = cw_signer;
    let m = ccz_reenc(cert);
    if m != n {
        fz_fail(107);
    }
    if ccz_eq(ccz_enc, b, n) == 0 {
        fz_fail(108);
    }
    if ccz_check_dec(ccz_enc, m, cert) == 0 {
        fz_fail(109);
    }
    if ccz_kind() != k || cw_epoch != e || cw_view != v || cw_parent != par || cw_signer != sg {
        fz_fail(110);
    }
    if ccz_eq(cw_vsig_s(), b + ccz_roff_vs, 48) == 0 || ccz_eq(cw_ssig_s(), b + ccz_roff_ss, 48) == 0 {
        fz_fail(110);
    }
    if k != 1 && ccz_eq(cw_payload_s(), b + ccz_roff_pay, 32) == 0 {
        fz_fail(110);
    }
    return 1;
}

// ---- structured values ----
var ccz_dp: u64;     // the description: bytes left
var ccz_dn: u64;
var ccz_db: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_byte() -> u64 {
    if ccz_dp >= ccz_dn {
        ccz_dp = wadd(ccz_dp, 1);
        return wmul(ccz_dp, 37) & 255;
    }
    let x = load8(ccz_db + ccz_dp);
    ccz_dp = ccz_dp + 1;
    return x;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_u64raw() -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | ccz_byte();
        i = i + 1;
    }
    return v;
}

// An integer at the LEB128 edges (2^(7j) and around), or raw.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_edge(bits: u64) -> u64 {
    let s = ccz_byte();
    let sel = s & 15;
    if sel == 0 { return 0; }
    if sel == 1 { return 1; }
    if sel < 11 {
        // 2^(7j) - 1, 2^(7j), 2^(7j) + 1 for j = 1..9
        let j = (s >> 4) % 10;
        if j == 0 { j = 1; }
        let sh = 7 * j;
        let base = 1 << sh;
        let d = sel % 3;
        if d == 0 { return base - 1; }
        if d == 1 { return base; }
        return base + 1;
    }
    if sel == 11 { return 4294967295; }
    if sel == 12 { return 4294967296; }
    if sel == 13 { return 18446744073709551615; }
    if sel == 14 { return 9223372036854775808; }
    let v = ccz_u64raw();
    if bits == 32 && (s & 16) == 0 {
        v = v & 4294967295;
    }
    return v;
}

// LEB128 byte count of v
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_leblen(v: u64) -> u64 {
    let x = v;
    let k = 1;
    while x >= 128 fuel 10 {
        x = x >> 7;
        k = k + 1;
    }
    return k;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_putleb(o: u64, pos: u64, v: u64) -> u64 {
    let x = v;
    let p = pos;
    while x >= 128 fuel 10 {
        store8(o + p, (x & 127) | 128);
        x = x >> 7;
        p = p + 1;
    }
    store8(o + p, x);
    return p + 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_putb(o: u64, pos: u64, s: u64, k: u64) -> u64 {
    let i = 0;
    while i < k fuel 256 {
        store8(o + pos + i, load8(s + i));
        i = i + 1;
    }
    return pos + k;
}

// The reference encoder (into ccz_enc2): its length.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_refenc(cert: u64, kind: u64, e: u64, v: u64, par: u64, sg: u64) -> u64 {
    let o = ccz_enc2;
    store8(o, kind & 255);
    let p = ccz_putleb(o, 1, e);
    p = ccz_putleb(o, p, v);
    if kind != 1 {
        p = ccz_putleb(o, p, par);
        p = ccz_putb(o, p, ccz_val, 32);
    }
    if cert == 0 {
        p = ccz_putleb(o, p, sg);
    }
    p = ccz_putb(o, p, ccz_val + 32, 48);
    return ccz_putb(o, p, ccz_val + 80, 48);
}

// Modes 2 / 3: a value from the description, encoded and decoded.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ccz_mode_build(b: u64, n: u64, cert: u64) -> u64 {
    ccz_db = b;
    ccz_dn = n;
    ccz_dp = 0;
    let kb = ccz_byte();
    let kind = kb % 3;
    if (kb & 248) == 248 {
        kind = 3 + (kb & 7);           // an invalid tag (3..10)
    }
    let e = ccz_edge(64);
    let v = ccz_edge(64);
    let par = ccz_edge(64);
    let sg = ccz_edge(32);
    let fill = ccz_byte();
    let i = 0;
    while i < 128 fuel 128 {
        let x = ccz_byte();
        if (fill & 3) == 0 {
            x = 0;
        } else if (fill & 3) == 1 {
            x = 255;
        }
        store8(ccz_val + i, x);
        i = i + 1;
    }
    let m = 0;
    if cert == 1 {
        m = cw_encode_cert(ccz_enc, kind, e, v, par, ccz_val, ccz_val + 32, ccz_val + 80);
    } else {
        m = cw_encode_vote(ccz_enc, kind, e, v, par, ccz_val, sg, ccz_val + 32, ccz_val + 80);
    }
    let want = 1 + ccz_leblen(e) + ccz_leblen(v) + 96;
    if kind != 1 {
        want = want + ccz_leblen(par) + 32;
    }
    if cert == 0 {
        want = want + ccz_leblen(sg);
    }
    if m != want {
        fz_fail(113);
    }
    let rm = ccz_refenc(cert, kind, e, v, par, sg);
    if rm != m || ccz_eq(ccz_enc, ccz_enc2, m) == 0 {
        fz_fail(117);
    }
    let valid = 1;
    if kind > 2 || (cert == 0 && sg > 4294967295) {
        valid = 0;
    }
    let ok = ccz_check_dec(ccz_enc, m, cert);
    if valid == 0 {
        if ok == 1 {
            fz_fail(116);
        }
    } else {
        if ok == 0 {
            fz_fail(111);
        }
        let ep = par;
        if kind == 1 {
            ep = 0;
        }
        if ccz_kind() != kind || cw_epoch != e || cw_view != v || cw_parent != ep {
            fz_fail(112);
        }
        if cert == 0 && cw_signer != sg {
            fz_fail(112);
        }
        if ccz_eq(cw_vsig_s(), ccz_val + 32, 48) == 0 || ccz_eq(cw_ssig_s(), ccz_val + 80, 48) == 0 {
            fz_fail(112);
        }
        if kind != 1 && ccz_eq(cw_payload_s(), ccz_val, 32) == 0 {
            fz_fail(112);
        }
    }
    // the same bytes as the other message type: whatever the reference says
    ccz_check_dec(ccz_enc, m, 1 - cert);
    // every strict prefix rejects; so does one more byte (copied to fresh
    // memory so a read past the end lands in the copy's zeroed tail)
    let L = 0;
    while L < m fuel 256 {
        let c = arena_alloc(L + 1);
        ccz_putb(c, 0, ccz_enc, L);
        if ccz_check_dec(c, L, cert) == 1 {
            fz_fail(114);
        }
        L = L + 1;
    }
    let c2 = arena_alloc(m + 2);
    ccz_putb(c2, 0, ccz_enc, m);
    store8(c2 + m, ccz_byte());
    if ccz_check_dec(c2, m + 1, cert) == 1 {
        fz_fail(115);
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    ccz_init();
    if n == 0 {
        return 0;
    }
    let sel = load8(p) & 3;
    let b = p + 1;
    let m = n - 1;
    if sel == 0 {
        ccz_mode_dec(b, m, 0);
    } else if sel == 1 {
        ccz_mode_dec(b, m, 1);
    } else if sel == 2 {
        ccz_mode_build(b, m, 0);
    } else {
        ccz_mode_build(b, m, 1);
    }
    return 0;
}
