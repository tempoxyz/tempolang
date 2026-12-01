// fz target node_codec: the node's schema-driven RLP codec (node/codec.tl:
// tree_check / tree_enc / tree_len, dec_field and its fast paths against
// dec_field_strict, dec_struct, dec_listof (eager and dec_lazy 1 with
// dec_txl), enc_field, enc_field2 / enc_len / enc_put), the transaction
// codec on top of it (node/tempo.tl: dec_tx, enc_tx_2718, enc_tx_2718_2,
// enc_tx), the recovery worker's bounded encoding check (node/enc_bnd.tl
// eb_canon) and signature bytes (node/sig.tl: sig_parse, sig_encode).
//
// Input byte 0 (mod 6) selects the mode; the rest is its data:
//   0  data as one generic RLP item (FieldKind.Tree)
//   1  data[0] picks a leaf kind and data[1] its arg; data[2..] decoded
//      by dec_field (fast paths) and dec_field_strict
//   2  data[0] picks a schema (headers, every tx body, key authorizations,
//      signatures' structs, a block); data[1..] decoded as that struct
//   3  data as a transaction's EIP-2718 bytes (wrapped as a block's list item)
//   4  data as a block's transaction list, decoded eagerly and lazily
//   5  data[0] % 3 picks a SigMode; data[1..] parsed as signature bytes
// Every accepted RLP input must also be accepted by ncz_rlp, an independent
// canonical-RLP validator written here, and must re-encode to exactly the
// input bytes (the codec takes canonical RLP only).
// fz_fail codes:
//  301 tree_check accepts what ncz_rlp rejects   302 the reverse
//  303 dec_field(FieldKind.Tree) disagrees with tree_check
//  304 enc_field(Tree) != input   305 enc_len(Tree) != n   306 enc_field2(Tree) != enc_field
//  311 dec_field vs dec_field_strict: error / codec_err / codec_err_at differ
//  312 ... pool slot (kind, value, span, present) differs  313 ... rd_end differs
//  314 leaf: enc_field != the bytes decoded   315 enc_len differs   316 enc_field2 differs
//  321 schema: enc_field != input   322 enc_len != n   323 enc_field2 != enc_field
//  324 schema: the encoding does not decode again   325 its re-encoding differs
//  326 schema accepted input that ncz_rlp rejects
//  331 tx: enc_tx_2718 != the EIP-2718 bytes   332 eb_canon != the general check
//  333 enc_tx_2718_2 != enc_tx_2718            334 enc_field (block-list form) != the item
//  335 enc_field2 != the item                  336 tx accepted, ncz_rlp rejects the item
//  341 tx list: eager and lazy (dec_lazy 1 + dec_txl) decodes disagree on acceptance
//  342 eager and lazy encodings differ         343 eager encoding != input
//  351 sig: sig_encode's bytes do not parse again (same mode)
//  352 ... parse to another type / parity / pre_hash / keychain user
//  353 ... their encoding differs (sig_encode not idempotent)
//  354 a canonical signature (v 27/28, pre_hash 0/1, webauthn, configurable)
//      does not encode to its own bytes

const NCZ_BUF = 2097152;
var ncz_ready: u64;
var ncz_e1: u64;     // NCZ_BUF bytes: a copy of an encoding
var ncz_e2: u64;
var ncz_it: u64;     // NCZ_BUF bytes: a built list item / a decode copy
var ncz_e1n: u64;
var ncz_stk: [u64; 80];
var ncz_sch: [u64; 32];
var ncz_nsch: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_init() -> u64 {
    if ncz_ready != 0 {
        return 0;
    }
    tempo_schemas();
    enc_init();
    ncz_e1 = arena_alloc(NCZ_BUF);
    ncz_e2 = arena_alloc(NCZ_BUF);
    ncz_it = arena_alloc(NCZ_BUF);
    ncz_sch[0] = S_HEADER; ncz_sch[1] = S_INNER; ncz_sch[2] = S_CTX; ncz_sch[3] = S_LEGACY;
    ncz_sch[4] = S_2930; ncz_sch[5] = S_1559; ncz_sch[6] = S_7702; ncz_sch[7] = S_TEMPO;
    ncz_sch[8] = S_KEYAUTH; ncz_sch[9] = S_SKA; ncz_sch[10] = S_TAUTH; ncz_sch[11] = S_CA_SIG;
    ncz_sch[12] = S_TOKLIM; ncz_sch[13] = S_CALL; ncz_sch[14] = S_ACCESS_ITEM; ncz_sch[15] = S_AUTH7702;
    ncz_sch[16] = S_WITHDRAWAL; ncz_sch[17] = S_BLOCK; ncz_sch[18] = S_SELRULE; ncz_sch[19] = S_CSCOPE;
    ncz_sch[20] = S_CA_CONFIG; ncz_sch[21] = S_VRS; ncz_sch[22] = S_CA_OWNER;
    ncz_nsch = 23;
    ncz_ready = 1;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_reset() -> u64 {
    pn = 1;
    codec_err = 0;
    codec_err_at = 0;
    cap_full = 0;
    dec_lazy = 0;
    sg_depth = 0;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 2097152 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 2097152 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// The last encoding (wb[0, wp)) equals the n bytes at a.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_out_is(a: u64, n: u64) -> u64 {
    if wp != n || wb == 0 {
        return 0;
    }
    return ncz_eq(wb, a, n);
}

// The last encoding into d (NCZ_BUF bytes); its length (0 when too long).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_save(d: u64) -> u64 {
    let n = wp;
    if n > NCZ_BUF || wb == 0 {
        return 0;
    }
    ncz_cp(d, wb, n);
    return n;
}

// ---- reference canonical RLP (iterative) ----
var ncz_hp: u64;     // header result: payload start, payload length, list
var ncz_hl: u64;
var ncz_hlist: u64;

// The header of the item at offset q of the n bytes at p, inside [q, lim):
// 1 and ncz_h* when canonical and inside, else 0.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_hdr(p: u64, q: u64, lim: u64) -> u64 {
    if q >= lim {
        return 0;
    }
    let b = load8(p + q);
    let room = lim - q - 1;            // bytes after the first
    if b < 128 {
        ncz_hp = q;
        ncz_hl = 1;
        ncz_hlist = 0;
        return 1;
    }
    let list = 0;
    let s = b - 128;
    if b >= 192 {
        list = 1;
        s = b - 192;
    }
    ncz_hlist = list;
    if s <= 55 {
        if s > room {
            return 0;
        }
        if list == 0 && s == 1 && load8(p + q + 1) < 128 {
            return 0;
        }
        ncz_hp = q + 1;
        ncz_hl = s;
        return 1;
    }
    let ll = s - 55;                   // 1..8 length bytes
    if ll > room || ll > 7 {
        return 0;
    }
    if load8(p + q + 1) == 0 {
        return 0;
    }
    let L = 0;
    let i = 0;
    while i < ll fuel 8 {
        L = (L << 8) | load8(p + q + 1 + i);
        i = i + 1;
    }
    if L < 56 || L > room - ll {
        return 0;
    }
    ncz_hp = q + 1 + ll;
    ncz_hl = L;
    return 1;
}

// 1 when the n bytes at p are exactly one canonical RLP item whose lists
// nest at most 64 deep (an item at depth 65 is refused, as tree_check).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_rlp(p: u64, n: u64) -> u64 {
    if ncz_hdr(p, 0, n) == 0 {
        return 0;
    }
    if ncz_hlist == 0 {
        return ncz_hp + ncz_hl == n;
    }
    if ncz_hp + ncz_hl != n {
        return 0;
    }
    let sp = 1;
    ncz_stk[0] = n;
    let pos = ncz_hp;
    let st = 0;
    while sp > 0 && st < 4194304 fuel 4194304 {
        st = st + 1;
        let end = ncz_stk[sp - 1];
        if pos == end {
            sp = sp - 1;
            continue;
        }
        if sp >= 65 {
            return 0;
        }
        if ncz_hdr(p, pos, end) == 0 {
            return 0;
        }
        if ncz_hlist == 1 {
            if sp >= 79 {
                return 0;
            }
            ncz_stk[sp] = ncz_hp + ncz_hl;
            sp = sp + 1;
            pos = ncz_hp;
        } else {
            pos = ncz_hp + ncz_hl;
        }
    }
    if sp != 0 {
        return 0;
    }
    return 1;
}

// ---- mode 0: generic tree ----
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_tree(b: u64, m: u64) -> u64 {
    let want = ncz_rlp(b, m);
    ncz_reset();
    let e = tree_check(TREE_DEP, b, b + m);
    let got = 0;
    if e == 0 && rd_end == b + m {
        got = 1;
    }
    if got == 1 && want == 0 {
        fz_fail(301);
    }
    if got == 0 && want == 1 {
        fz_fail(302);
    }
    ncz_reset();
    let s = pool_alloc(1);
    let e2 = dec_field(DEC_DEP, FieldKind.Tree, 0, s, b, m);
    let got2 = 0;
    if e2 == 0 && rd_end == b + m {
        got2 = 1;
    }
    if got2 != got {
        fz_fail(303);
    }
    if got == 0 {
        return 0;
    }
    enc_init();
    enc_field(DEC_DEP, s);
    if ncz_out_is(b, m) == 0 {
        fz_fail(304);
    }
    if enc_len(DEC_DEP, s) != m {
        fz_fail(305);
    }
    enc_init();
    enc_field2(s);
    if ncz_out_is(b, m) == 0 {
        fz_fail(306);
    }
    return 1;
}

// ---- mode 1: leaves, fast vs strict ----
const NCZ_SENT = 0x5a5a5a5a5a5a5a5a;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_fill(i: u64) -> u64 {
    pk[i] = NCZ_SENT;
    pv[i] = NCZ_SENT;
    po[i] = NCZ_SENT;
    pl[i] = NCZ_SENT;
    pp[i] = NCZ_SENT;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_leaf(b: u64, m: u64) -> u64 {
    if m < 2 {
        return 0;
    }
    let ks = load8(b) % 9;
    let a = load8(b + 1);
    let d = b + 2;
    let lim = m - 2;
    let kind = 1;
    let arg = 0;
    if ks == 0 {
        kind = FieldKind.Fix; arg = a % 64;
    } else if ks == 1 {
        kind = FieldKind.U64;
    } else if ks == 2 {
        kind = FieldKind.Uint; arg = 1 + a % 40;   // (arg 0: no schema has one; the fast path takes a lone byte for it, the strict path refuses)
    } else if ks == 3 {
        kind = FieldKind.Bytes;
    } else if ks == 4 {
        kind = FieldKind.OptFix; arg = a % 64;
    } else if ks == 5 {
        kind = FieldKind.Bool;
    } else if ks == 6 {
        kind = FieldKind.NzU64; arg = a % 3;
    } else if ks == 7 {
        kind = FieldKind.Enum; arg = a;
    } else {
        kind = FieldKind.TOpt; arg = S_W_NZ;
    }
    ncz_reset();
    pn = 3;
    ncz_fill(1);
    ncz_fill(2);
    rd_end = NCZ_SENT;
    let e1 = dec_field(DEC_DEP, FieldKind(kind), arg, 1, d, lim);
    let c1 = codec_err;
    let a1 = codec_err_at;
    let r1 = rd_end;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = NCZ_SENT;
    let e2 = dec_field_strict(DEC_DEP, FieldKind(kind), arg, 2, d, lim);
    let r2 = rd_end;
    if e1 != e2 || c1 != codec_err || a1 != codec_err_at {
        fz_fail(311);
    }
    if kind != FieldKind.TOpt {
        // (TOpt allocates its child: pv differs by slot)
        if pk[1] != pk[2] || pv[1] != pv[2] || po[1] != po[2] || pl[1] != pl[2] || pp[1] != pp[2] {
            fz_fail(312);
        }
    }
    if e1 == 0 && r1 != r2 {
        fz_fail(313);
    }
    if e1 != 0 {
        return 0;
    }
    if r1 < d || r1 > d + lim {
        fz_fail(313);
    }
    let used = r1 - d;
    enc_init();
    enc_field(DEC_DEP, 1);
    if ncz_out_is(d, used) == 0 {
        fz_fail(314);
    }
    if enc_len(DEC_DEP, 1) != used {
        fz_fail(315);
    }
    enc_init();
    enc_field2(1);
    if ncz_out_is(d, used) == 0 {
        fz_fail(316);
    }
    return 1;
}

// ---- mode 2: schema structs ----
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_dec_struct(sc: u64, b: u64, m: u64) -> u64 {
    ncz_reset();
    let s = pool_alloc(1);
    let e = dec_field(DEC_DEP, FieldKind.Struct, sc, s, b, m);
    if e != 0 || rd_end != b + m {
        return POOL;
    }
    return s;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_schema(b: u64, m: u64) -> u64 {
    if m < 1 {
        return 0;
    }
    let sc = ncz_sch[load8(b) % ncz_nsch];
    let d = b + 1;
    let n = m - 1;
    let s = ncz_dec_struct(sc, d, n);
    if s >= POOL {
        return 0;
    }
    if ncz_rlp(d, n) == 0 {
        fz_fail(326);
    }
    enc_init();
    enc_field(DEC_DEP, s);
    if ncz_out_is(d, n) == 0 {
        fz_fail(321);
    }
    let l1 = ncz_save(ncz_e1);
    if enc_len(DEC_DEP, s) != n {
        fz_fail(322);
    }
    enc_init();
    enc_field2(s);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(323);
    }
    // the encoding decodes again, to the same encoding
    ncz_cp(ncz_it, ncz_e1, l1);
    let s2 = ncz_dec_struct(sc, ncz_it, l1);
    if s2 >= POOL {
        fz_fail(324);
    }
    enc_init();
    enc_field(DEC_DEP, s2);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(325);
    }
    return 1;
}

// ---- mode 3: one transaction ----
// The block-list item of the m EIP-2718 bytes at b into ncz_it: its length.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_item(b: u64, m: u64) -> u64 {
    if m > 0 && load8(b) >= 192 {
        ncz_cp(ncz_it, b, m);
        return m;
    }
    let h = 1;
    if m == 1 && load8(b) < 128 {
        // a lone byte would be its own item: keep the (non-canonical)
        // header, which the decoder must refuse
        store8(ncz_it, 129);
    } else if m <= 55 {
        store8(ncz_it, 128 + m);
    } else {
        let nb = be_len(m);
        store8(ncz_it, 183 + nb);
        let i = 0;
        while i < nb fuel 8 {
            store8(ncz_it + 1 + i, (m >> (8 * (nb - 1 - i))) & 255);
            i = i + 1;
        }
        h = 1 + nb;
    }
    ncz_cp(ncz_it + h, b, m);
    return h + m;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @grant(decode) fn ncz_tx(b: u64, m: u64) -> u64 {
    if m > NCZ_BUF - 16 {
        return 0;
    }
    let il = ncz_item(b, m);
    ncz_reset();
    let s = pool_alloc(1);
    let e = dec_field(DEC_DEP, FieldKind.Tx, 0, s, ncz_it, il);
    if e != 0 || rd_end != ncz_it + il {
        return 0;
    }
    if ncz_rlp(ncz_it, il) == 0 {
        fz_fail(336);
    }
    enc_init();
    enc_tx_2718(s);
    let c0 = ncz_out_is(b, m);
    if c0 == 0 {
        fz_fail(331);
    }
    let l1 = ncz_save(ncz_e1);
    let c1 = eb_canon(s, b, m);
    if m <= RCW_PAY && c1 != c0 {
        fz_fail(332);
    }
    if m > RCW_PAY && c1 != 0 {
        fz_fail(332);
    }
    enc_init();
    enc_tx_2718_2(s);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(333);
    }
    enc_init();
    enc_field(DEC_DEP, s);
    if ncz_out_is(ncz_it, il) == 0 {
        fz_fail(334);
    }
    enc_init();
    enc_field2(s);
    if ncz_out_is(ncz_it, il) == 0 {
        fz_fail(335);
    }
    return 1;
}

// ---- mode 4: a block's transaction list, eager vs lazy ----
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_txlist(b: u64, m: u64) -> u64 {
    ncz_reset();
    let s1 = pool_alloc(1);
    let e1 = dec_field(DEC_DEP, FieldKind.ListOf, S_TX1, s1, b, m);
    let ok1 = 0;
    if e1 == 0 && rd_end == b + m {
        ok1 = 1;
    }
    codec_err = 0;
    codec_err_at = 0;
    dec_lazy = 1;
    let s2 = pool_alloc(1);
    let e2 = dec_field(DEC_DEP, FieldKind.ListOf, S_TX1, s2, b, m);
    dec_lazy = 0;
    let ok2 = 0;
    if e2 == 0 && rd_end == b + m && s2 < POOL {
        ok2 = 1;
        let c = pv[s2];
        let k = 0;
        let cnt = pl[s2];
        while k < cnt fuel 1048576 {
            if dec_txl(wadd(c, k)) != 0 {
                ok2 = 0;
                break;
            }
            k = k + 1;
        }
    }
    if ok1 != ok2 {
        fz_fail(341);
    }
    if ok1 == 0 {
        return 0;
    }
    enc_init();
    enc_field(DEC_DEP, s1);
    if ncz_out_is(b, m) == 0 {
        fz_fail(343);
    }
    let l1 = ncz_save(ncz_e1);
    enc_init();
    enc_field(DEC_DEP, s2);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(342);
    }
    enc_init();
    enc_field2(s2);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(342);
    }
    return 1;
}

// ---- mode 5: signature bytes ----
var ncz_st: [u64; 8];

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_sig_parse(a: u64, n: u64, mode: u64) -> u64 {
    sg_depth = 1;
    let e = sig_parse(DEC_DEP, a, n, mode);
    sg_depth = 0;
    return e;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_sig_rec(a: u64) -> u64 {
    ncz_st[0] = sg_type;
    ncz_st[1] = sg_prim;
    ncz_st[2] = sg_par;
    ncz_st[3] = sg_pre != 0;
    ncz_st[4] = sg_wa_len;
    ncz_st[5] = 0;
    if sg_user != 0 {
        ncz_st[5] = wsub(sg_user, a) + 1;
    }
    ncz_st[6] = sg_v;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_sig_same(a: u64) -> u64 {
    let u = 0;
    if sg_user != 0 {
        u = wsub(sg_user, a) + 1;
    }
    if ncz_st[0] != sg_type || ncz_st[1] != sg_prim || ncz_st[4] != sg_wa_len || ncz_st[5] != u {
        return 0;
    }
    if sg_prim == SigType.Secp && ncz_st[2] != sg_par {
        return 0;
    }
    if sg_prim == SigType.P256 && ncz_st[3] != (sg_pre != 0) {
        return 0;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ncz_sig(b: u64, m: u64) -> u64 {
    if m < 1 {
        return 0;
    }
    let mode = load8(b) % 3;
    let d = b + 1;
    let n = m - 1;
    ncz_reset();
    if ncz_sig_parse(d, n, mode) != 0 {
        return 0;
    }
    ncz_sig_rec(d);
    let prim = sg_prim;
    let v = sg_v;
    let pre = sg_pre;
    enc_init();
    sig_encode(d, n);
    let l1 = ncz_save(ncz_e1);
    let canon = 0;
    if prim == SigType.Secp && (v == 27 || v == 28) {
        canon = 1;
    }
    if prim == SigType.P256 && pre <= 1 {
        canon = 1;
    }
    if prim == SigType.WebAuthn || prim == SigType.Config {
        canon = 1;
    }
    if canon == 1 && (l1 != n || ncz_eq(ncz_e1, d, n) == 0) {
        fz_fail(354);
    }
    ncz_cp(ncz_it, ncz_e1, l1);
    if ncz_sig_parse(ncz_it, l1, mode) != 0 {
        fz_fail(351);
    }
    if ncz_sig_same(ncz_it) == 0 {
        fz_fail(352);
    }
    enc_init();
    sig_encode(ncz_it, l1);
    if wp != l1 || ncz_eq(wb, ncz_e1, l1) == 0 {
        fz_fail(353);
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    ncz_init();
    if n == 0 {
        return 0;
    }
    let sel = load8(p) % 6;
    let b = p + 1;
    let m = n - 1;
    if sel == 0 {
        ncz_tree(b, m);
    } else if sel == 1 {
        ncz_leaf(b, m);
    } else if sel == 2 {
        ncz_schema(b, m);
    } else if sel == 3 {
        ncz_tx(b, m);
    } else if sel == 4 {
        ncz_txlist(b, m);
    } else {
        ncz_sig(b, m);
    }
    return 0;
}
