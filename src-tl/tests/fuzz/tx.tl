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
// Buffers (global arrays of TQ_RCAP bytes each, so every access is an
// index or a span the checker proves):
var tq_wa: [u8; TQ_RCAP];   // the wrapped block-list item (first decode)
var tq_w2a: [u8; TQ_RCAP];  // the second decode's wrapped item
var tq_wn: u64;
var tq_reb: [u8; TQ_RCAP];  // a copy of an encoding
var tq_refb: [u8; TQ_RCAP]; // reference payloads
var tq_rn: u64;
var tq_tmpb: [u8; TQ_RCAP]; // scratch for list payloads
var tq_mb: [u8; TQ_RCAP];   // mode 1 rebuilt transaction
var tq_h1: [u8; 32];
var tq_h2: [u8; 32];
var tq_snd: [u8; 20];
// top-level items of a list payload: offset (into the walked span) and
// total length
var tq_io: [u64; 64];
var tq_il: [u64; 64];
var tq_ni: u64;

fn tq_init() -> u64 {
    if tq_inited == 1 {
        return 0;
    }
    tq_inited = 1;
    tempo_schemas();
    enc_init();
    sh_init();
    return 0;
}

@span(a, n, b, n) @pre(n <= 33554432) fn tq_eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 33554432 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The k bytes at address a, which a decode put in one of the harness's
// buffers (a pool slot's span into a wrapped item, an rq_* value in the
// JSON copy), as a span of k bytes; halts (31) when they lie in none.
var tq_rjb: [u8; TQ_RCAP];  // a copy of the rj output
@span(return, k) fn tq_at(a: u64, k: u64) -> u64 {
    let w = bufaddr(tq_wa);
    if a >= w {
        let ow = a - w;
        if ow <= TQ_RCAP && k <= TQ_RCAP - ow {
            return mem_sl(w, TQ_RCAP, ow, k);
        }
    }
    let w2 = bufaddr(tq_w2a);
    if a >= w2 {
        let ow2 = a - w2;
        if ow2 <= TQ_RCAP && k <= TQ_RCAP - ow2 {
            return mem_sl(w2, TQ_RCAP, ow2, k);
        }
    }
    let w3 = bufaddr(tq_rjb);
    if a >= w3 {
        let ow3 = a - w3;
        if ow3 <= TQ_RCAP && k <= TQ_RCAP - ow3 {
            return mem_sl(w3, TQ_RCAP, ow3, k);
        }
    }
    if k == 0 {
        return mem_sl(w, TQ_RCAP, 0, k);
    }
    fz_fail(31);
    return 0;
}

// ---- RLP walking and writing (independent of the code under test) ----------

// Header of the item at offset p of span b (inside [p, e), e <= n): sets
// tq_po (payload offset), tq_pl (payload length), tq_lst; returns the
// item's total length, or 0 when it does not fit.
var tq_po: u64;
var tq_pl: u64;
var tq_lst: u64;
@span(b, n) @pre(n <= TQ_RCAP) fn tq_item(b: u64, n: u64, p: u64, e: u64) -> u64 {
    if p >= e || e > n || p >= n {
        return 0;
    }
    let c = load8(b + p);
    let room = e - p;
    tq_lst = 0;
    if c < 0x80 {
        tq_po = p;
        tq_pl = 1;
        return 1;
    }
    let s = c - 0x80;
    if c >= 0xc0 {
        s = c - 0xc0;
        tq_lst = 1;
    }
    if s <= 55 {
        if 1 + s > room {
            return 0;
        }
        tq_po = p + 1;
        tq_pl = s;
        return 1 + s;
    }
    let ll = s - 55;
    if ll > 8 {
        return 0;
    }
    let hl = 1 + ll;
    if hl > room {
        return 0;
    }
    let l = 0;
    let i = 0;
    while i < ll fuel 8 {
        let q = p + 1 + i;
        if q >= e || q >= n {
            return 0;
        }
        l = (l << 8) | load8(b + q);
        i = i + 1;
    }
    let rest = room - hl;
    if l > rest {
        return 0;
    }
    tq_po = p + hl;
    tq_pl = l;
    return hl + l;
}

// The items of the list payload at offset p, length l of span b into tq_io /
// tq_il (at most 64); returns their count, or 65 when malformed or longer.
@span(b, n) @pre(n <= TQ_RCAP) fn tq_items(b: u64, n: u64, p: u64, l: u64) -> u64 {
    tq_ni = 0;
    if p > n || l > n - p {
        tq_ni = 65;
        return 65;
    }
    let e = p + l;
    let q = p;
    let c = 0;
    while q < e && c < 65 fuel 65 {
        let il = tq_item(b, n, q, e);
        let k = tq_ni;
        if il == 0 || k >= 64 {
            tq_ni = 65;
            return 65;
        }
        tq_io[k] = q;
        tq_il[k] = il;
        tq_ni = k + 1;
        q = q + il;
        c = c + 1;
    }
    return tq_ni;
}

@pre(v <= 255) fn tq_rput(v: u64) -> u64 {
    let k = tq_rn;
    if k >= TQ_RCAP {
        fz_fail(31);
    }
    tq_refb[k] = v;
    tq_rn = k + 1;
    return 0;
}

fn tq_belen(v: u64) -> u64 {
    let n = 0;
    while v > 0 && n < 9 fuel 9 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

// A header (base 0x80 / 0xc0) for len bytes, written at offset off of the
// TQ_RCAP-byte buffer a; its size.
@span(a, TQ_RCAP) @pre(base <= 0xc0) fn tq_hdr_at(a: u64, off: u64, base: u64, len: u64) -> u64 {
    if off > TQ_RCAP - 9 {
        fz_fail(31);
    }
    if len <= 55 {
        store8(a + off, base + len);
        return 1;
    }
    let ll = tq_belen(len);
    if ll > 8 {
        fz_fail(31);
    }
    store8(a + off, base + 55 + ll);
    // big-endian: the low byte last
    let v = len;
    let j = ll;
    while j > 0 fuel 8 {
        store8(a + off + j, v & 255);
        v = v >> 8;
        j = j - 1;
    }
    return 1 + ll;
}

// Wraps the payload tq_tmpb[0..n) as a list appended to tq_refb.
fn tq_rlist(n: u64) -> u64 {
    let r = tq_rn;
    if n > TQ_RCAP - 9 || r > TQ_RCAP - 9 - n {
        fz_fail(31);
    }
    let h = tq_hdr_at(bufaddr(tq_refb), r, 0xc0, n);
    tq_rn = r + h;
    let i = 0;
    while i < n fuel 4194304 {
        tq_rput(tq_tmpb[i]);
        i = i + 1;
    }
    return 0;
}

// tq_tmpb writer
var tq_tn: u64;
@pre(v <= 255) fn tq_tput(v: u64) -> u64 {
    let k = tq_tn;
    if k >= TQ_RCAP {
        fz_fail(31);
    }
    tq_tmpb[k] = v;
    tq_tn = k + 1;
    return 0;
}

// tq_tn moved past k bytes a header write put at its old value.
fn tq_tadv(k: u64) -> u64 {
    let t = tq_tn;
    if t > TQ_RCAP || k > TQ_RCAP - t {
        fz_fail(31);
    }
    tq_tn = t + k;
    return 0;
}

// The l bytes at offset off of span b appended to tq_tmpb.
@span(b, n) @pre(n <= TQ_RCAP) fn tq_tcopy(b: u64, n: u64, off: u64, l: u64) -> u64 {
    let s = mem_sl(b, n, off, l);
    if l > n {
        fz_fail(31);
    }
    let i = 0;
    while i < l fuel 4194304 {
        tq_tput(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@span(b, n) @pre(n <= TQ_RCAP) fn tq_titem(b: u64, n: u64, k: u64) -> u64 {
    if k >= tq_ni || k >= 64 {
        fz_fail(31);
    }
    return tq_tcopy(b, n, tq_io[k], tq_il[k]);
}

// RLP of a u64 integer into tq_tmpb.
fn tq_tuint(v: u64) -> u64 {
    if v == 0 {
        return tq_tput(0x80);
    }
    if v < 0x80 {
        return tq_tput(v);
    }
    let n = tq_belen(v);
    if n == 0 || n > 8 {
        fz_fail(31);
    }
    tq_tput(0x80 + n);
    let sh = 8 * (n - 1);
    let i = 0;
    while i < n fuel 8 {
        tq_tput((v >> sh) & 255);
        if sh >= 8 {
            sh = sh - 8;
        }
        i = i + 1;
    }
    return 0;
}

// ---- pool tree comparison ---------------------------------------------------

@rec(DEC_DEP) fn tq_peq(dep: u64, a: u64, b: u64) -> u64 {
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
        let ln = pl[a];
        if ln != pl[b] {
            return 0;
        }
        if ln > 33554432 {
            fz_fail(31);
        }
        return tq_eqb(tq_at(po[a], ln), tq_at(po[b], ln), ln);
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
    while i < n && i < POOL fuel POOL {
        if tq_peq(dep - 1, wadd(pv[a], i), wadd(pv[b], i)) == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- decoding as pl_decode does ---------------------------------------------

// Wraps raw transaction b (n bytes) as its block-list item in buffer w and
// decodes it into a fresh slot; returns the slot, or POOL on rejection.
@span(w, TQ_RCAP, b, n) @pre(n <= TQ_RCAP) fn tq_dec(w: u64, b: u64, n: u64) -> u64 {
    if n == 0 || n > TQ_CAP - 16 {
        return POOL;
    }
    let b0 = load8(b);
    let h = 0;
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
        h = tq_hdr_at(w, 0, 0x80, n);
    }
    let i = 0;
    while i < n fuel TQ_CAP {
        store8(w + h + i, load8(b + i));
        i = i + 1;
    }
    let wn = h + n;
    tq_wn = wn;
    let t = pool_alloc(1);
    if t >= POOL {
        return POOL;
    }
    codec_err = 0;
    if dec_tx(DEC_DEP, t, w, wn) != 0 {
        return POOL;
    }
    if rd_end != w + wn {
        return POOL;
    }
    return t;
}

// The encoder output (wb, wp) equals the n bytes at a.
@span(a, n) fn tq_enc_is(a: u64, n: u64) -> u64 {
    if wp != n || cap_full != 0 || n > ENC_CAP {
        return 0;
    }
    return tq_eqb(enc_at(0, n), a, n);
}

// ---- reference signing payloads -------------------------------------------------

fn tq_unsigned_n(ty: u64) -> u64 {
    if ty == 1 { return 8; }
    if ty == 2 { return 9; }
    if ty == 4 { return 10; }
    return 6;
}

// Reference payload of tx_sigenc for raw b (n bytes, accepted) into tq_refb;
// returns the verdict tx_sigenc must give (0, or 2 for a rejected legacy v).
@span(b, n) @pre(n <= TQ_RCAP) fn tq_sig_ref(b: u64, n: u64) -> u64 {
    tq_rn = 0;
    tq_tn = 0;
    if n == 0 {
        fz_fail(9);
    }
    let b0 = load8(b);
    if b0 >= 0xc0 {
        tq_item(b, n, 0, n);
        tq_items(b, n, tq_po, tq_pl);
        if tq_ni != 9 {
            fz_fail(9);
        }
        let k = 0;
        while k < 6 fuel 6 {
            tq_titem(b, n, k);
            k = k + 1;
        }
        let o6 = tq_io[6];
        let l6 = tq_il[6];
        if o6 > n || l6 > n - o6 {
            fz_fail(9);
        }
        tq_item(b, n, o6, o6 + l6);
        let vo = tq_po;
        let v = 0;
        if o6 < vo {
            let j = 0;
            while j < tq_pl && j < 8 fuel 8 {
                if vo >= n {
                    fz_fail(9);
                }
                let q = vo + j;
                if q >= n {
                    fz_fail(9);
                }
                v = (v << 8) | load8(b + q);
                j = j + 1;
            }
        } else {
            if vo >= n {
                fz_fail(9);
            }
            v = load8(b + vo);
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
    tq_item(b, n, 1, n);
    tq_items(b, n, tq_po, tq_pl);
    if b0 == 0x76 {
        if tq_ni != 14 && tq_ni != 15 {
            fz_fail(9);
        }
        let o11 = tq_io[11];
        if o11 >= n {
            fz_fail(9);
        }
        let fp = load8(b + o11) != 0x80;
        let k2 = 0;
        while k2 < 10 fuel 10 {
            tq_titem(b, n, k2);
            k2 = k2 + 1;
        }
        if fp {
            tq_tput(0x80);
            tq_tput(0);
        } else {
            tq_titem(b, n, 10);
            tq_tput(0x80);
        }
        tq_titem(b, n, 12);
        if tq_ni == 15 {
            tq_titem(b, n, 13);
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
        tq_titem(b, n, k3);
        k3 = k3 + 1;
    }
    tq_rput(b0);
    tq_rlist(tq_tn);
    return 0;
}

// Reference fee payer payload (0x76 with a fee payer only): 0x78 ||
// rlp(fields 0..10, fee token, sender, auths, key authorization?).
@span(b, n) @pre(n <= TQ_RCAP) fn tq_fp_ref(b: u64, n: u64) -> u64 {
    tq_rn = 0;
    tq_tn = 0;
    tq_item(b, n, 1, n);
    tq_items(b, n, tq_po, tq_pl);
    let k = 0;
    while k < 11 fuel 11 {
        tq_titem(b, n, k);
        k = k + 1;
    }
    tq_tput(0x94);
    tq_tcopy(bufaddr(tq_snd), 20, 0, 20);
    tq_titem(b, n, 12);
    if tq_ni == 15 {
        tq_titem(b, n, 13);
    }
    tq_rput(0x78);
    tq_rlist(tq_tn);
    return 0;
}

// ---- mode 0 ----------------------------------------------------------------------

@grant(decode) @span(b, n) @pre(n <= TQ_RCAP) fn tq_raw(b: u64, n: u64) -> u64 {
    pn = 1;
    cap_full = 0;
    let t = tq_dec(bufaddr(tq_wa), b, n);
    if t >= POOL || n == 0 {
        return 0;
    }
    let ty = po[t];
    if ty != 0 && ty != 1 && ty != 2 && ty != 4 && ty != 0x76 {
        fz_fail(15);
    }
    let wn = tq_wn;
    if wn > TQ_RCAP {
        fz_fail(31);
    }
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
    if tq_enc_is(bufaddr(tq_wa), wn) == 0 {
        fz_fail(4);
    }
    if enc_tx_len(DEC_DEP, t) != wn {
        fz_fail(5);
    }
    let rs = dec_tx_raw(t);
    if rs >= POOL || pl[rs] != n || tq_eqb(tq_at(po[rs], n), b, n) == 0 {
        fz_fail(6);
    }
    // re-decode the encoding (a copy: tq_dec rewrites its buffer)
    enc_init();
    enc_tx_2718(t);
    let en = wp;
    if en > 1048576 {
        fz_fail(31);
    }
    let e = enc_at(0, en);
    let i = 0;
    while i < en fuel 1048576 {
        tq_reb[i] = load8(e + i);
        i = i + 1;
    }
    // t's spans point into tq_wa: keep the original wrapped bytes alive by
    // decoding the copy from a second buffer region
    let t2 = tq_dec2(bufaddr(tq_reb), en);
    if t2 >= POOL {
        fz_fail(7);
    }
    if tq_peq(DEC_DEP, t, t2) == 0 {
        fz_fail(8);
    }
    // signing payload against the reference
    let want = tq_sig_ref(b, n);
    let got = tx_sigenc(t);
    if got != want {
        fz_fail(10);
    }
    let rn = tq_rn;
    if rn > TQ_RCAP {
        fz_fail(31);
    }
    if got == 0 && tq_enc_is(bufaddr(tq_refb), rn) == 0 {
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
            let x = (j * 7) % n;
            if x >= n {
                fz_fail(31);
            }
            tq_snd[j] = load8(b + x);
            j = j + 1;
        }
        let fpr = tx_fee_payer_hash(t, bufaddr(tq_snd), bufaddr(tq_h1));
        let s = pv[t];
        let ff = fld(s, T_FEE_PAYER);
        if ff >= POOL {
            fz_fail(14);
        }
        let has = pp[ff];
        if (fpr == 1) != (has == 0) {
            fz_fail(14);
        }
        if fpr == 0 {
            tq_fp_ref(b, n);
            let rn2 = tq_rn;
            if rn2 > TQ_RCAP {
                fz_fail(31);
            }
            if tq_enc_is(bufaddr(tq_refb), rn2) == 0 {
                fz_fail(14);
            }
        }
    }
    tq_rpc(t, b, n);
    return 0;
}

// The second decode lives in tq_w2a so the first tree's spans stay valid.
@span(b, n) @pre(n <= TQ_RCAP) fn tq_dec2(b: u64, n: u64) -> u64 {
    return tq_dec(bufaddr(tq_w2a), b, n);
}

// 0x76 signature: parse, sig_encode, parse again, encode again.
@grant(decode) fn tq_sigck(t: u64) -> u64 {
    if t >= POOL {
        return 0;
    }
    let s = pv[t];
    let f = fld(s, T_SIG);
    if f >= POOL {
        return 0;
    }
    let n = pl[f];
    let a = tq_at(po[f], n);
    if sig_parse(DEC_DEP, a, n, SigMode.Tempo) != 0 {
        fz_fail(12);
    }
    enc_init();
    sig_encode(a, n);
    let n1 = wp;
    if n1 > TQ_RCAP {
        return 0;
    }
    let e = enc_at(0, n1);
    let i = 0;
    while i < n1 fuel 4194304 {
        tq_reb[i] = load8(e + i);
        i = i + 1;
    }
    if sig_parse(DEC_DEP, bufaddr(tq_reb), n1, SigMode.Tempo) != 0 {
        fz_fail(12);
    }
    enc_init();
    sig_encode(bufaddr(tq_reb), n1);
    if tq_enc_is(bufaddr(tq_reb), n1) == 0 {
        fz_fail(13);
    }
    return 0;
}


// ---- node/rpc_tx.tl: the transaction's JSON-RPC object -------------------------

var tq_jinit: u64;
var tq_st: [u8; 8];
var tq_zero: [u8; 64];

// Points lib/json at b (n bytes); its globals are @range: stores proven.
fn tq_jsrc(b: u64, n: u64) -> u64 {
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
@grant(decode) @span(b, n) fn tq_rpc(t: u64, b: u64, n: u64) -> u64 {
    if tq_jinit == 0 {
        tq_jinit = 1;
        j_init();
    }
    if t >= POOL {
        return 0;
    }
    keccak256(b, n, bufaddr(tq_h1));
    rj_init();
    rx_kid_ok = tx_keyid(t, bufaddr(rx_kid));
    rpc_tx_json(t, bufaddr(tq_h1), bufaddr(tq_zero), bufaddr(tq_zero), 1, 2, 0, 7);
    let jn = rj_n;
    if rj_full == 1 || jn > TQ_RCAP {
        return 0;
    }
    let r = rj_mem();
    let i = 0;
    while i < jn fuel 4194304 {
        tq_rjb[i] = load8(r + i);
        i = i + 1;
    }
    // "type" and "hash" through rq_*
    if rq_get(bufaddr(tq_rjb), jn, bufaddr(rx_k_type)) != 1 {
        fz_fail(21);
    }
    let vn = rq_vn;
    if vn > TQ_RCAP {
        fz_fail(21);
    }
    let ty = rq_qty(tq_at(rq_vo, vn), vn);
    let want = po[t];
    if rq_bad != 0 || ty != want {
        fz_fail(21);
    }
    if rq_get(bufaddr(tq_rjb), jn, bufaddr(rx_k_hash)) != 1 {
        fz_fail(22);
    }
    let vn2 = rq_vn;
    if vn2 > TQ_RCAP {
        fz_fail(22);
    }
    if rq_hex(tq_at(rq_vo, vn2), vn2, bufaddr(tq_h2), 32) != 32 || tq_eqb(bufaddr(tq_h1), bufaddr(tq_h2), 32) == 0 {
        fz_fail(22);
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        j_count = 1;
        j_sp = 0;
        j_kpos = 0;
        tq_jsrc(bufaddr(tq_rjb), jn);
        let root = j_parse();
        if js_bad != 0 || j_kind(root) != 1 {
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

// Writes item k (of span b) 's replacement under op (kind, param) into
// tq_tmpb.
@span(b, n) @pre(n <= TQ_RCAP && prm <= 255) fn tq_rewrite(b: u64, n: u64, k: u64, kind: u64, prm: u64) -> u64 {
    if k >= 64 {
        fz_fail(31);
    }
    let o = tq_io[k];
    let l = tq_il[k];
    if o > n || l > n - o {
        fz_fail(31);
    }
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
        tq_tcopy(b, n, o, l);
        return tq_tcopy(b, n, o, l);
    }
    if kind == 6 {
        // a string of 20, 32, 65, 130 or prm bytes of prm
        let sl = prm;
        let sel = prm % 5;
        if sel == 0 { sl = 20; }
        if sel == 1 { sl = 32; }
        if sel == 2 { sl = 65; }
        if sel == 3 { sl = 130; }
        tq_tadv(tq_hdr_at(bufaddr(tq_tmpb), tq_tn, 0x80, sl));
        let j = 0;
        while j < sl fuel 256 {
            tq_tput((prm ^ j) & 255);
            j = j + 1;
        }
        return 0;
    }
    tq_item(b, n, o, o + l);
    let ip = tq_po;
    let ipl = tq_pl;
    if ip > n || ipl > n - ip || ipl >= TQ_RCAP {
        fz_fail(31);
    }
    if kind == 7 {
        // the payload one byte longer (prm appended), same kind
        let base = 0x80;
        if tq_lst == 1 {
            base = 0xc0;
        }
        tq_tadv(tq_hdr_at(bufaddr(tq_tmpb), tq_tn, base, ipl + 1));
        tq_tcopy(b, n, ip, ipl);
        return tq_tput(prm);
    }
    if kind == 8 && tq_lst == 1 {
        // a nested list with its (prm % 16)-th item deleted / replaced
        let pe = ip + ipl;
        let mark = tq_tn;
        if mark > TQ_RCAP - 9 {
            fz_fail(31);
        }
        let m9 = mark + 9;
        tq_tn = m9;                      // room for the header, moved below
        let q = ip;
        let idx = 0;
        let tgt = prm % 16;
        let c = 0;
        while q < pe && c < 1048576 fuel 1048576 {
            let il = tq_item(b, n, q, pe);
            if il == 0 {
                break;
            }
            if idx == tgt {
                if prm >= 128 {
                    tq_tput(0x80);
                }
            } else {
                tq_tcopy(b, n, q, il);
            }
            q = q + il;
            idx = idx + 1;
            c = c + 1;
        }
        let cur = tq_tn;
        if cur < m9 || cur > TQ_RCAP {
            fz_fail(31);
        }
        let plen = cur - m9;
        let hs = tq_hdr_at(bufaddr(tq_tmpb), mark, 0xc0, plen);
        let m = 0;
        while m < plen fuel 4194304 {
            let src = m9 + m;
            let dst = mark + hs + m;
            if src >= TQ_RCAP || dst >= TQ_RCAP {
                fz_fail(31);
            }
            tq_tmpb[dst] = tq_tmpb[src];
            m = m + 1;
        }
        tq_tn = mark + hs + plen;
        return 0;
    }
    // kind 9 and others: the item truncated to prm % (l + 1) payload bytes
    let base2 = 0x80;
    if tq_lst == 1 {
        base2 = 0xc0;
    }
    let cut = prm % (ipl + 1);
    tq_tadv(tq_hdr_at(bufaddr(tq_tmpb), tq_tn, base2, cut));
    return tq_tcopy(b, n, ip, cut);
}

@span(p, n) @pre(n <= 1048576) fn tq_mode1(p: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let m = load8(p + 1) % 9;
    let bo = 2 + 3 * m;
    if n < bo + 2 {
        return 0;
    }
    let bn = n - bo;
    if bn > 65536 {
        return 0;
    }
    let opn = 3 * m;
    let ops = mem_sl(p, n, 2, opn);
    let b = mem_sl(p, n, bo, bn);
    if bn < 2 {
        return 0;
    }
    // the payload list
    let b0 = load8(b);
    let lp = 0;
    let typed = 0;
    if b0 < 0xc0 {
        typed = 1;
        lp = 1;
    }
    let il = tq_item(b, bn, lp, bn);
    if il == 0 || tq_lst == 0 {
        return 0;
    }
    tq_items(b, bn, tq_po, tq_pl);
    if tq_ni > 64 {
        return 0;
    }
    // apply the ops on items; ops naming the same item: the first wins
    tq_tn = 0;
    let k = 0;
    while k < tq_ni && k < 64 fuel 64 {
        let done = 0;
        let j = 0;
        while j < m fuel 9 {
            let o = 3 * j;
            if o + 2 >= opn {
                fz_fail(31);
            }
            if done == 0 && load8(ops + o) % 20 == k {
                tq_rewrite(b, bn, k, load8(ops + o + 1) % 10, load8(ops + o + 2));
                done = 1;
            }
            j = j + 1;
        }
        if done == 0 {
            tq_titem(b, bn, k);
        }
        k = k + 1;
    }
    // ops past the last item append a value
    let j2 = 0;
    while j2 < m fuel 9 {
        let o2 = 3 * j2;
        if o2 + 2 >= opn {
            fz_fail(31);
        }
        if load8(ops + o2) % 20 == 19 && tq_ni < 19 {
            tq_tput(0x80 + (load8(ops + o2 + 2) & 1) * 0x40);
        }
        j2 = j2 + 1;
    }
    let plen = tq_tn;
    if plen > TQ_RCAP - 16 {
        fz_fail(31);
    }
    let q = 0;
    if typed == 1 {
        tq_mb[0] = b0;
        q = 1;
    }
    q = q + tq_hdr_at(bufaddr(tq_mb), q, 0xc0, plen);
    let c = 0;
    while c < plen fuel 4194304 {
        tq_mb[q + c] = tq_tmpb[c];
        c = c + 1;
    }
    return tq_raw(bufaddr(tq_mb), q + plen);
}

// ---- mode 2: dec_field fast paths against dec_field_strict --------------------

// The (kind, arg) pairs the schemas use (node/tempo.tl, consensus and
// header schemas): fast paths are only claimed for those (a Uint of arg 0,
// which no schema has, takes the fast path where strict says TOOBIG).
var tq_ka: u64;
fn tq_kind(s: u64) -> FieldKind {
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

@span(p, n) @pre(n <= 1048576) fn tq_mode2(p: u64, n: u64) -> u64 {
    if n < 5 {
        return 0;
    }
    let kind = tq_kind(load8(p + 1));
    let arg = tq_ka;
    let an = n - 4;
    let cut = load8(p + 3);
    let cc = 0;
    if cut < 200 && an > 0 {
        cc = cut % (an + 1);
    }
    if cc > an {
        fz_fail(31);
    }
    let lim = an - cc;
    let a = mem_sl(p, n, 4, lim);
    pn = 4;
    pk[1] = 0x5a5a; pv[1] = 0x5a5a; po[1] = 0x5a5a; pl[1] = 0x5a5a; pp[1] = 0x5a5a;
    pk[2] = 0x5a5a; pv[2] = 0x5a5a; po[2] = 0x5a5a; pl[2] = 0x5a5a; pp[2] = 0x5a5a;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = 0x5a5a;
    let e1 = dec_field(DEC_DEP, kind, arg, 1, a, lim);
    let c1 = codec_err;
    let a1 = codec_err_at;
    let r1 = rd_end;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = 0x5a5a;
    let e2 = dec_field_strict(DEC_DEP, kind, arg, 2, a, lim);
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

@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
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
    let m1 = n - 1;
    return tq_raw(mem_sl(p, n, 1, m1), m1);
}

