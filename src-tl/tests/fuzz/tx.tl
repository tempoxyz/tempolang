// fuzz target tx: single-transaction decode / encode of the node codec.
// exec/tx.tl applies transactions (no codec) and node/rpc_tx.tl only writes
// JSON from decoded slots, so the transaction codec under test is
// node/codec.tl + node/tempo.tl (TempoTxEnvelope: legacy, EIP-2930 0x01,
// EIP-1559 0x02, EIP-7702 0x04, Tempo 0x76, with node/sig.tl's signature
// formats) and node/sighash.tl's signing / fee payer encodings.
//
// Input: byte 0 % 4 selects the mode.
//   0, 3: bytes 1.. are one raw EIP-2718 transaction (eth_sendRawTransaction
//      bytes: a legacy RLP list, or type byte || RLP list), decoded as
//      node/rpc_pool.tl pl_decode does (wrapped as a block-list item, dec_tx).
//   1: structure-aware: byte 1 = op count m, then m 3-byte ops, then a raw
//      transaction; each op rewrites one top-level field of the payload list
//      (or a field of a nested list) with an edge value, an empty string or
//      list, a deletion, a duplicate, ...; headers are rebuilt canonically and
//      the result goes through mode 0's checks.
//   2: dec_field's fast paths against dec_field_strict on a leaf field kind
//      (byte 1: one of the schemas' (kind, arg) pairs, byte 3: limit cut)
//      over bytes 4..; byte 2 unused.
//
// fz_fail codes (mode 0, on an accepted transaction t):
//   1  dec_field fast path != dec_field_strict (error, error position,
//      slot or end)
//   2  enc_tx_2718(t) != the raw bytes (decode accepted a non-canonical form)
//   3  enc_tx_2718_2(t) != the raw bytes
//   4  enc_tx(t) (block-list form) != the wrapped item
//   5  enc_tx_len(t) != the wrapped item's length
//   6  dec_tx_raw(t)'s kept bytes != the transaction's EIP-2718 bytes
//   7  the re-encoding does not decode
//   8  decode(encode(decode(x))) != decode(x) (pool trees differ)
//   9  tx_sigenc payload != reference signing payload built from the raw
//      RLP items (legacy EIP-155 / pre-155, typed, Tempo with / without fee
//      payer, key authorization present / absent)
//   10 tx_sigenc verdict (2: legacy v rejected) != reference
//   11 tx_sighash differs between t and its re-decode
//   12 0x76 signature: sig_encode of the parse does not parse again
//   13 0x76 signature: sig_encode not idempotent
//   14 tx_fee_payer_hash payload != reference (or its presence verdict)
//   15 decode succeeded for a transaction whose type byte is not 1, 2, 4,
//      0x76
//   20 node/rpc_tx.tl rpc_tx_json's object rejected by lib/json's strict
//      parser (checked in a forked child: lib/json exits on rejection)
//   21 its "type" is not the type byte (rq_get / rq_qty)
//   22 its "hash" is not keccak256 of the raw bytes

const TQ_CAP = 1048704;
const TQ_RCAP = 4194304;

var tq_inited: u64;
var tq_w: u64;            // the wrapped block-list item
var tq_wn: u64;
var tq_re: u64;           // a copy of an encoding
var tq_ref: u64;          // reference payloads
var tq_rn: u64;
var tq_tmp: u64;          // scratch for list payloads
var tq_m: u64;            // mode 1 rebuilt transaction
var tq_h1: [u8; 32];
var tq_h2: [u8; 32];
var tq_snd: [u8; 20];
// top-level items of a list payload: offset (absolute) and total length
var tq_io: [u64; 64];
var tq_il: [u64; 64];
var tq_ni: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_init() -> u64 {
    if tq_inited == 1 {
        return 0;
    }
    tq_inited = 1;
    tempo_schemas();
    enc_init();
    sh_init();
    tq_w = arena_alloc(TQ_CAP);
    tq_re = arena_alloc(TQ_RCAP);
    tq_ref = arena_alloc(TQ_RCAP);
    tq_tmp = arena_alloc(TQ_RCAP);
    tq_m = arena_alloc(TQ_RCAP);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 33554432 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- RLP walking and writing (independent of the code under test) ----------

// Header of the item at p (inside [p, e)): sets tq_po (payload start),
// tq_pl (payload length), tq_lst; returns the item's total length, or 0 when
// it does not fit.
var tq_po: u64;
var tq_pl: u64;
var tq_lst: u64;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_item(p: u64, e: u64) -> u64 {
    if p >= e {
        return 0;
    }
    let b = load8(p);
    let room = e - p;
    tq_lst = 0;
    if b < 0x80 {
        tq_po = p;
        tq_pl = 1;
        return 1;
    }
    let base = 0x80;
    if b >= 0xc0 {
        base = 0xc0;
        tq_lst = 1;
    }
    let s = b - base;
    if s <= 55 {
        if 1 + s > room {
            return 0;
        }
        tq_po = p + 1;
        tq_pl = s;
        return 1 + s;
    }
    let ll = s - 55;
    if ll > 8 || 1 + ll > room {
        return 0;
    }
    let l = 0;
    let i = 0;
    while i < ll fuel 8 {
        l = (l << 8) | load8(p + 1 + i);
        i = i + 1;
    }
    if l > room - 1 - ll {
        return 0;
    }
    tq_po = p + 1 + ll;
    tq_pl = l;
    return 1 + ll + l;
}

// The items of the list payload [p, e) into tq_io / tq_il (at most 64);
// returns their count, or 65 when malformed or longer.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_items(p: u64, e: u64) -> u64 {
    tq_ni = 0;
    let q = p;
    while q < e fuel 1048576 {
        let l = tq_item(q, e);
        if l == 0 || tq_ni >= 64 {
            tq_ni = 65;
            return 65;
        }
        tq_io[tq_ni] = q;
        tq_il[tq_ni] = l;
        tq_ni = wadd(tq_ni, 1);
        q = q + l;
    }
    return tq_ni;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_rput(b: u64) -> u64 {
    if tq_rn >= TQ_RCAP {
        fz_fail(31);
    }
    store8(tq_ref + tq_rn, b);
    tq_rn = wadd(tq_rn, 1);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_rcopy(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4194304 {
        tq_rput(load8(a + i));
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_belen(v: u64) -> u64 {
    let n = 0;
    while v > 0 fuel 9 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

// A header (base 0x80 / 0xc0) for len bytes, written at a; its size.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_hdr_at(a: u64, base: u64, len: u64) -> u64 {
    if len <= 55 {
        store8(a, base + len);
        return 1;
    }
    let ll = tq_belen(len);
    store8(a, base + 55 + ll);
    let i = 0;
    while i < ll fuel 8 {
        store8(a + 1 + i, (len >> (8 * (ll - 1 - i))) & 255);
        i = i + 1;
    }
    return 1 + ll;
}

// Wraps the payload tq_tmp[0..n) as a list appended to tq_ref.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_rlist(n: u64) -> u64 {
    if tq_rn + 9 + n > TQ_RCAP {
        fz_fail(31);
    }
    tq_rn = tq_rn + tq_hdr_at(tq_ref + tq_rn, 0xc0, n);
    tq_rcopy(tq_tmp, n);
    return 0;
}

// tq_tmp writer
var tq_tn: u64;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_tput(b: u64) -> u64 {
    if tq_tn >= TQ_RCAP {
        fz_fail(31);
    }
    store8(tq_tmp + tq_tn, b);
    tq_tn = wadd(tq_tn, 1);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_tcopy(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4194304 {
        tq_tput(load8(a + i));
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_titem(k: u64) -> u64 {
    if k >= tq_ni || k >= 64 {
        fz_fail(31);
    }
    return tq_tcopy(tq_io[k], tq_il[k]);
}

// RLP of a u64 integer into tq_tmp.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_tuint(v: u64) -> u64 {
    if v == 0 {
        return tq_tput(0x80);
    }
    if v < 0x80 {
        return tq_tput(v);
    }
    let n = tq_belen(v);
    tq_tput(0x80 + n);
    let i = 0;
    while i < n fuel 8 {
        tq_tput((v >> (8 * (n - 1 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

// ---- pool tree comparison ---------------------------------------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_peq(dep: u64, a: u64, b: u64) -> u64 {
    if dep == 0 || a >= POOL || b >= POOL {
        return 0;
    }
    let k = pk[a];
    if k != pk[b] || pp[a] != pp[b] {
        return 0;
    }
    if k == FieldKind.U64 || k == FieldKind.NzU64 || k == FieldKind.Enum || k == FieldKind.Bool {
        return pv[a] == pv[b];
    }
    if k == FieldKind.Uint || k == FieldKind.Fix || k == FieldKind.Bytes || k == FieldKind.Sig || k == FieldKind.OptFix || k == FieldKind.Tree || k == FieldKind.TxB {
        if pl[a] != pl[b] {
            return 0;
        }
        return tq_eqb(po[a], po[b], pl[a]);
    }
    if k == FieldKind.TOpt {
        if pp[a] == 0 {
            return 1;
        }
        return tq_peq(dep - 1, pv[a], pv[b]);
    }
    if k == FieldKind.Tx {
        if po[a] != po[b] {
            return 0;
        }
        if tq_peq(dep - 1, pv[a], pv[b]) == 0 {
            return 0;
        }
        return tq_peq(dep - 1, wadd(pv[a], 1), wadd(pv[b], 1));
    }
    if (k == FieldKind.OptStruct || k == FieldKind.MaybeList) && pp[a] == 0 {
        return 1;
    }
    if pl[a] != pl[b] || po[a] != po[b] {
        return 0;
    }
    let n = pl[a];
    let i = 0;
    while i < n fuel 1048576 {
        if tq_peq(dep - 1, wadd(pv[a], i), wadd(pv[b], i)) == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- decoding as pl_decode does ---------------------------------------------

// Wraps raw transaction b (n bytes) as its block-list item in tq_w and
// decodes it into a fresh slot; returns the slot, or POOL on rejection.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_dec(b: u64, n: u64) -> u64 {
    if n == 0 || n > TQ_CAP - 16 {
        return POOL;
    }
    let b0 = load8(b);
    let w = 0;
    if b0 >= 0xc0 {
        if rlp_list(b, b + n) != 0 || rd_end != b + n {
            return POOL;
        }
    } else {
        if b0 >= 0x80 || n < 2 {
            return POOL;
        }
        if rlp_list(b + 1, b + n) != 0 || rd_end != b + n {
            return POOL;
        }
        w = tq_hdr_at(tq_w, 0x80, n);
    }
    let i = 0;
    while i < n fuel 1048576 {
        store8(tq_w + w + i, load8(b + i));
        i = i + 1;
    }
    tq_wn = w + n;
    let t = pool_alloc(1);
    if t >= POOL {
        return POOL;
    }
    codec_err = 0;
    if dec_tx(DEC_DEP, t, tq_w, tq_wn) != 0 {
        return POOL;
    }
    if rd_end != tq_w + tq_wn {
        return POOL;
    }
    return t;
}

// The encoder output (wb, wp) equals the n bytes at a.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_enc_is(a: u64, n: u64) -> u64 {
    if wp != n || cap_full != 0 {
        return 0;
    }
    return tq_eqb(wb, a, n);
}

// ---- reference signing payloads -------------------------------------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_unsigned_n(ty: u64) -> u64 {
    if ty == 1 { return 8; }
    if ty == 2 { return 9; }
    if ty == 4 { return 10; }
    return 6;
}

// Reference payload of tx_sigenc for raw b (n bytes, accepted) into tq_ref;
// returns the verdict tx_sigenc must give (0, or 2 for a rejected legacy v).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_sig_ref(b: u64, n: u64) -> u64 {
    tq_rn = 0;
    tq_tn = 0;
    let b0 = load8(b);
    if b0 >= 0xc0 {
        tq_item(b, b + n);
        tq_items(tq_po, tq_po + tq_pl);
        if tq_ni != 9 {
            fz_fail(9);
        }
        let k = 0;
        while k < 6 fuel 6 {
            tq_titem(k);
            k = k + 1;
        }
        tq_item(tq_io[6], tq_io[6] + tq_il[6]);
        let v = 0;
        if tq_io[6] < tq_po {
            let j = 0;
            while j < tq_pl && j < 8 fuel 8 {
                v = (v << 8) | load8(tq_po + j);
                j = j + 1;
            }
        } else {
            v = load8(tq_po);
        }
        if v >= 35 {
            tq_tuint((v - 35) / 2);
            tq_tput(0x80);
            tq_tput(0x80);
        } else if v != 27 && v != 28 {
            return 2;
        }
        tq_rlist(tq_tn);
        return 0;
    }
    tq_item(b + 1, b + n);
    tq_items(tq_po, tq_po + tq_pl);
    if b0 == 0x76 {
        if tq_ni != 14 && tq_ni != 15 {
            fz_fail(9);
        }
        let fp = load8(tq_io[11]) != 0x80;
        let k2 = 0;
        while k2 < 10 fuel 10 {
            tq_titem(k2);
            k2 = k2 + 1;
        }
        if fp {
            tq_tput(0x80);
            tq_tput(0);
        } else {
            tq_titem(10);
            tq_tput(0x80);
        }
        tq_titem(12);
        if tq_ni == 15 {
            tq_titem(13);
        }
        tq_rput(0x76);
        tq_rlist(tq_tn);
        return 0;
    }
    let un = tq_unsigned_n(b0);
    if tq_ni != un + 3 {
        fz_fail(9);
    }
    let k3 = 0;
    while k3 < un fuel 16 {
        tq_titem(k3);
        k3 = k3 + 1;
    }
    tq_rput(b0);
    tq_rlist(tq_tn);
    return 0;
}

// Reference fee payer payload (0x76 with a fee payer only): 0x78 ||
// rlp(fields 0..10, fee token, sender, auths, key authorization?).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_fp_ref(b: u64, n: u64) -> u64 {
    tq_rn = 0;
    tq_tn = 0;
    tq_item(b + 1, b + n);
    tq_items(tq_po, tq_po + tq_pl);
    let k = 0;
    while k < 11 fuel 11 {
        tq_titem(k);
        k = k + 1;
    }
    tq_tput(0x94);
    tq_tcopy(bufaddr(tq_snd), 20);
    tq_titem(12);
    if tq_ni == 15 {
        tq_titem(13);
    }
    tq_rput(0x78);
    tq_rlist(tq_tn);
    return 0;
}

// ---- mode 0 ----------------------------------------------------------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @grant(decode) fn tq_raw(b: u64, n: u64) -> u64 {
    pn = 1;
    cap_full = 0;
    let t = tq_dec(b, n);
    if t >= POOL {
        return 0;
    }
    let ty = po[t];
    if ty != 0 && ty != 1 && ty != 2 && ty != 4 && ty != 0x76 {
        fz_fail(15);
    }
    let wn = tq_wn;
    // encodings
    enc_init();
    enc_tx_2718(t);
    if tq_enc_is(b, n) == 0 {
        fz_fail(2);
    }
    enc_init();
    enc_tx_2718_2(t);
    if tq_enc_is(b, n) == 0 {
        fz_fail(3);
    }
    enc_init();
    enc_tx(DEC_DEP, t);
    if tq_enc_is(tq_w, wn) == 0 {
        fz_fail(4);
    }
    if enc_tx_len(DEC_DEP, t) != wn {
        fz_fail(5);
    }
    let rs = dec_tx_raw(t);
    if rs >= POOL || pl[rs] != n || tq_eqb(po[rs], b, n) == 0 {
        fz_fail(6);
    }
    // re-decode the encoding (a copy: tq_dec rewrites tq_w)
    enc_init();
    enc_tx_2718(t);
    let en = wp;
    let i = 0;
    while i < en fuel 1048576 {
        store8(tq_re + i, load8(wb + i));
        i = i + 1;
    }
    // t's spans point into tq_w: keep the original wrapped bytes alive by
    // decoding the copy from a second buffer region
    let t2 = tq_dec2(tq_re, en);
    if t2 >= POOL {
        fz_fail(7);
    }
    if tq_peq(64, t, t2) == 0 {
        fz_fail(8);
    }
    // signing payload against the reference
    let want = tq_sig_ref(b, n);
    let got = tx_sigenc(t);
    if got != want {
        fz_fail(10);
    }
    if got == 0 && tq_enc_is(tq_ref, tq_rn) == 0 {
        fz_fail(9);
    }
    if got == 0 {
        tx_sighash(t, bufaddr(tq_h1));
        tx_sighash(t2, bufaddr(tq_h2));
        if tq_eqb(bufaddr(tq_h1), bufaddr(tq_h2), 32) == 0 {
            fz_fail(11);
        }
    }
    if ty == 0x76 {
        tq_sigck(t);
        // fee payer hash with a sender taken from the transaction's bytes
        let j = 0;
        while j < 20 fuel 20 {
            tq_snd[j] = load8(b + (j * 7) % n);
            j = j + 1;
        }
        let fpr = tx_fee_payer_hash(t, bufaddr(tq_snd), bufaddr(tq_h1));
        let s = pv[t];
        let has = pp[fld(s, T_FEE_PAYER)];
        if (fpr == 1) != (has == 0) {
            fz_fail(14);
        }
        if fpr == 0 {
            tq_fp_ref(b, n);
            if tq_enc_is(tq_ref, tq_rn) == 0 {
                fz_fail(14);
            }
        }
    }
    tq_rpc(t, b, n);
    return 0;
}

// The second decode lives in tq_w2 so the first tree's spans stay valid.
var tq_w2: u64;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_dec2(b: u64, n: u64) -> u64 {
    if tq_w2 == 0 {
        tq_w2 = arena_alloc(TQ_CAP);
    }
    let keep = tq_w;
    tq_w = tq_w2;
    let t = tq_dec(b, n);
    tq_w = keep;
    return t;
}

// 0x76 signature: parse, sig_encode, parse again, encode again.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @grant(decode) fn tq_sigck(t: u64) -> u64 {
    let s = pv[t];
    let f = fld(s, T_SIG);
    if f >= POOL {
        return 0;
    }
    let a = po[f];
    let n = pl[f];
    if sig_parse(DEC_DEP, a, n, SigMode.Tempo) != 0 {
        fz_fail(12);
    }
    enc_init();
    sig_encode(a, n);
    let n1 = wp;
    if n1 > TQ_RCAP {
        return 0;
    }
    let i = 0;
    while i < n1 fuel 4194304 {
        store8(tq_re + i, load8(wb + i));
        i = i + 1;
    }
    if sig_parse(DEC_DEP, tq_re, n1, SigMode.Tempo) != 0 {
        fz_fail(12);
    }
    enc_init();
    sig_encode(tq_re, n1);
    if tq_enc_is(tq_re, n1) == 0 {
        fz_fail(13);
    }
    return 0;
}

// ---- node/rpc_tx.tl: the transaction's JSON-RPC object -------------------------

var tq_jinit: u64;
var tq_st: [u8; 8];
var tq_zero: [u8; 64];
var tq_rjc: u64;          // a copy of the rj output

// Points lib/json at b (n bytes); its globals are @range: stores proven.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_jsrc(b: u64, n: u64) -> u64 {
    if b >= 140737488355328 || n >= 268435456 {
        fz_fail(31);
    }
    js_in = b % 140737488355328;
    js_len = n % 268435456;
    j_in = b % 140737488355328;
    j_n = n % 268435456;
    return 0;
}

// rpc_tx_json of accepted slot t (raw b, n bytes): strict JSON (lib/json,
// in a forked child: it exits on a rejection), "type" the type byte, "hash"
// keccak(raw).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @grant(decode) fn tq_rpc(t: u64, b: u64, n: u64) -> u64 {
    if tq_jinit == 0 {
        tq_jinit = 1;
        j_init();
        tq_rjc = arena_alloc(TQ_RCAP);
    }
    keccak256(b, n, bufaddr(tq_h1));
    rj_init();
    rx_kid_ok = tx_keyid(t, bufaddr(rx_kid));
    rpc_tx_json(t, bufaddr(tq_h1), bufaddr(tq_zero), bufaddr(tq_zero), 1, 2, 0, 7);
    if rj_full == 1 || rj_n > TQ_RCAP {
        return 0;
    }
    let jn = rj_n;
    let i = 0;
    while i < jn fuel 4194304 {
        store8(tq_rjc + i, load8(rj + i));
        i = i + 1;
    }
    // "type" and "hash" through rq_*
    if rq_get(tq_rjc, jn, bufaddr(rx_k_type)) != 1 {
        fz_fail(21);
    }
    let ty = rq_qty(rq_vo, rq_vn);
    let want = po[t];
    if rq_bad != 0 || ty != want {
        fz_fail(21);
    }
    if rq_get(tq_rjc, jn, bufaddr(rx_k_hash)) != 1 {
        fz_fail(22);
    }
    if rq_hex(rq_vo, rq_vn, bufaddr(tq_h2), 32) != 32 || tq_eqb(bufaddr(tq_h1), bufaddr(tq_h2), 32) == 0 {
        fz_fail(22);
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        j_count = 1;
        j_sp = 0;
        j_kpos = 0;
        tq_jsrc(tq_rjc, jn);
        let root = j_parse();
        if j_kind(root) != 1 {
            fz_fail(20);
        }
        exit(0);
    }
    if pid > 18446744073709547520 {
        fz_fail(31);
    }
    if syscall6(61, pid, bufaddr(tq_st), 0, 0, 0, 0) != pid {
        fz_fail(31);
    }
    let st = tq_st[0] | (tq_st[1] << 8) | (tq_st[2] << 16) | (tq_st[3] << 24);
    let sig = st & 127;
    if sig != 0 {
        let me = syscall6(39, 0, 0, 0, 0, 0, 0);
        syscall6(62, me, sig, 0, 0, 0, 0);
        exit(128 + sig);
    }
    if ((st >> 8) & 255) != 0 {
        fz_fail(20);
    }
    return 0;
}

// ---- mode 1: field-level rewrites ------------------------------------------------

// Writes item k's replacement under op (kind, param) into tq_tmp.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_rewrite(k: u64, kind: u64, prm: u64) -> u64 {
    let o = tq_io[k];
    let l = tq_il[k];
    if kind == 0 {
        // an integer of prm % 33 bytes of 0xff (0: zero)
        let nb = prm % 33;
        if nb == 0 {
            return tq_tput(0x80);
        }
        tq_tput(0x80 + nb);
        let i = 0;
        while i < nb fuel 33 {
            tq_tput(255);
            i = i + 1;
        }
        return 0;
    }
    if kind == 1 {
        return tq_tput(0x80);
    }
    if kind == 2 {
        return tq_tput(0xc0);
    }
    if kind == 3 {
        if prm >= 0x80 {
            tq_tput(0x81);
        }
        return tq_tput(prm);
    }
    if kind == 4 {
        return 0;                       // deleted
    }
    if kind == 5 {
        tq_tcopy(o, l);
        return tq_tcopy(o, l);
    }
    if kind == 6 {
        // a string of 20, 32, 65, 130 or prm bytes of prm
        let sl = prm;
        let sel = prm % 5;
        if sel == 0 { sl = 20; }
        if sel == 1 { sl = 32; }
        if sel == 2 { sl = 65; }
        if sel == 3 { sl = 130; }
        tq_tn = tq_tn + tq_hdr_at(tq_tmp + tq_tn, 0x80, sl);
        let j = 0;
        while j < sl fuel 256 {
            tq_tput(prm ^ j);
            j = j + 1;
        }
        return 0;
    }
    tq_item(o, o + l);
    if kind == 7 {
        // the payload one byte longer (prm appended), same kind
        let base = 0x80;
        if tq_lst == 1 {
            base = 0xc0;
        }
        tq_tn = tq_tn + tq_hdr_at(tq_tmp + tq_tn, base, tq_pl + 1);
        tq_tcopy(tq_po, tq_pl);
        return tq_tput(prm);
    }
    if kind == 8 && tq_lst == 1 {
        // a nested list with its (prm % 16)-th item deleted / replaced
        let po = tq_po;
        let pe = tq_po + tq_pl;
        let mark = tq_tn;
        tq_tn = wadd(tq_tn, 9);              // room for the header, moved below
        let q = po;
        let idx = 0;
        let tgt = prm % 16;
        while q < pe fuel 1048576 {
            let il = tq_item(q, pe);
            if il == 0 {
                break;
            }
            if idx == tgt {
                if prm >= 128 {
                    tq_tput(0x80);
                }
            } else {
                tq_tcopy(q, il);
            }
            q = q + il;
            idx = idx + 1;
        }
        let pl = tq_tn - mark - 9;
        let hs = tq_hdr_at(tq_tmp + mark, 0xc0, pl);
        let m = 0;
        while m < pl fuel 4194304 {
            store8(tq_tmp + mark + hs + m, load8(tq_tmp + mark + 9 + m));
            m = m + 1;
        }
        tq_tn = mark + hs + pl;
        return 0;
    }
    // kind 9 and others: the item truncated to prm % (l + 1) payload bytes
    let base2 = 0x80;
    if tq_lst == 1 {
        base2 = 0xc0;
    }
    let cut = prm % (tq_pl + 1);
    tq_tn = tq_tn + tq_hdr_at(tq_tmp + tq_tn, base2, cut);
    return tq_tcopy(tq_po, cut);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_mode1(p: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let m = load8(p + 1) % 9;
    let ops = p + 2;
    if n < 2 + 3 * m + 2 {
        return 0;
    }
    let b = ops + 3 * m;
    let bn = n - 2 - 3 * m;
    if bn > 65536 {
        return 0;
    }
    // the payload list
    let b0 = load8(b);
    let lp = b;
    let typed = 0;
    if b0 < 0xc0 {
        typed = 1;
        lp = b + 1;
    }
    let il = tq_item(lp, b + bn);
    if il == 0 || tq_lst == 0 {
        return 0;
    }
    tq_items(tq_po, tq_po + tq_pl);
    if tq_ni > 64 {
        return 0;
    }
    // apply the ops on items; ops naming the same item: the first wins
    tq_tn = 0;
    let k = 0;
    while k < tq_ni fuel 64 {
        let done = 0;
        let j = 0;
        while j < m fuel 9 {
            let o = ops + 3 * j;
            if done == 0 && load8(o) % 20 == k {
                tq_rewrite(k, load8(o + 1) % 10, load8(o + 2));
                done = 1;
            }
            j = j + 1;
        }
        if done == 0 {
            tq_titem(k);
        }
        k = k + 1;
    }
    // ops past the last item append a value
    let j2 = 0;
    while j2 < m fuel 9 {
        if load8(ops + 3 * j2) % 20 == 19 && tq_ni < 19 {
            tq_tput(0x80 + (load8(ops + 3 * j2 + 2) & 1) * 0x40);
        }
        j2 = j2 + 1;
    }
    let pl = tq_tn;
    let q = 0;
    if typed == 1 {
        store8(tq_m, b0);
        q = 1;
    }
    q = q + tq_hdr_at(tq_m + q, 0xc0, pl);
    let c = 0;
    while c < pl fuel 4194304 {
        store8(tq_m + q + c, load8(tq_tmp + c));
        c = c + 1;
    }
    return tq_raw(tq_m, q + pl);
}

// ---- mode 2: dec_field fast paths against dec_field_strict --------------------

// The (kind, arg) pairs the schemas use (node/tempo.tl, consensus and
// header schemas): fast paths are only claimed for those (a Uint of arg 0,
// which no schema has, takes the fast path where strict says TOOBIG).
var tq_ka: u64;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_kind(s: u64) -> u64 {
    let k = s % 16;
    tq_ka = 0;
    if k == 0 { return FieldKind.U64; }
    if k == 1 { tq_ka = 1; return FieldKind.Uint; }
    if k == 2 { tq_ka = 16; return FieldKind.Uint; }
    if k == 3 { tq_ka = 32; return FieldKind.Uint; }
    if k == 4 { tq_ka = 4; return FieldKind.Fix; }
    if k == 5 { tq_ka = 8; return FieldKind.Fix; }
    if k == 6 { tq_ka = 20; return FieldKind.Fix; }
    if k == 7 { tq_ka = 32; return FieldKind.Fix; }
    if k == 8 { tq_ka = 256; return FieldKind.Fix; }
    if k == 9 { return FieldKind.Bytes; }
    if k == 10 { tq_ka = 20; return FieldKind.OptFix; }
    if k == 11 { return FieldKind.Bool; }
    if k == 12 { tq_ka = 3; return FieldKind.Enum; }
    if k == 13 { tq_ka = 255; return FieldKind.Enum; }
    if k == 14 { tq_ka = s >> 7; return FieldKind.NzU64; }
    return FieldKind.Tree;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn tq_mode2(p: u64, n: u64) -> u64 {
    if n < 5 {
        return 0;
    }
    let kind = tq_kind(load8(p + 1));
    let arg = tq_ka;
    let a = p + 4;
    let an = n - 4;
    let lim = an;
    let cut = load8(p + 3);
    if cut < 200 && an > 0 {
        lim = an - cut % (an + 1);
    }
    pn = 4;
    pk[1] = 0x5a5a; pv[1] = 0x5a5a; po[1] = 0x5a5a; pl[1] = 0x5a5a; pp[1] = 0x5a5a;
    pk[2] = 0x5a5a; pv[2] = 0x5a5a; po[2] = 0x5a5a; pl[2] = 0x5a5a; pp[2] = 0x5a5a;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = 0x5a5a;
    let e1 = dec_field(DEC_DEP, FieldKind(kind), arg, 1, a, lim);
    let c1 = codec_err;
    let a1 = codec_err_at;
    let r1 = rd_end;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = 0x5a5a;
    let e2 = dec_field_strict(DEC_DEP, FieldKind(kind), arg, 2, a, lim);
    if e1 != e2 || c1 != codec_err || a1 != codec_err_at {
        fz_fail(1);
    }
    if e1 == 0 && r1 != rd_end {
        fz_fail(1);
    }
    if e1 == 0 && (pk[1] != pk[2] || pv[1] != pv[2] || po[1] != po[2] || pl[1] != pl[2] || pp[1] != pp[2]) {
        fz_fail(1);
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    tq_init();
    if n < 2 {
        return 0;
    }
    let mode = load8(p) % 4;
    if mode == 1 {
        return tq_mode1(p, n);
    }
    if mode == 2 {
        return tq_mode2(p, n);
    }
    return tq_raw(p + 1, n - 1);
}
