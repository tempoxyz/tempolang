// xe_cdprop: the hot record's calldata offset as a property test. Built by
// tests/xe/cdprop.sh from a STATE_FILES=xe validator's source (the
// validator's main renamed, this file appended), so the front worker's walk
// (src-tl/xe/xe_fe.tl xfe_t76), admission's verdict flags (xe_adm.tl
// xad_vkeep), the sealer's memo read (xe_seal.tl xsl_memo_at) and the node's
// codec (node/tempo.tl dec_tx) are the ones the validator links.
//
// Each case is a random 0x76 transaction, canonical RLP, over every length
// class of what comes before and around the call's input: chain id 1..6
// bytes (xe_fe_cfg takes the same chain), priority and max fee 0..8 bytes,
// gas 1..8, nonce and valid_before 0..8, the outer list header 2 or 3 bytes.
// Hot cases (transfer, 68 bytes of calldata, or transferWithMemo, 100) have
// a TIP-20 target, an empty access list, valid_after 0, pathUSD as the fee
// token and a 65-byte signature; the others take one change each: an access
// list of 1 to 60 entries (list headers of 1, 2 and 3 bytes), calldata of
// 0..1500 bytes (string headers of 1, 2 and 3 bytes), or valid_after set
// (below valid_before when that is set, as tempo decodes).
// For every case:
//   walk    an RLP walk written here finds the input's offset and length,
//           and the codec's decode (dec_tx, as drivers/xe_intake.tl's
//           reference decodes) points at the same bytes
//   hot     xfe_t76 accepts it, hot exactly for the hot cases; a non-hot
//           record's flags hold no kind and no offset
//   packed  a hot record's kind and calldata offset (XR_K_SHIFT,
//           XR_CD_SHIFT) are the walk's, its recipient and amount the
//           decoded input's (bytes 16..36 and 36..68)
//   admit   after admission's verdict (xad_vkeep: admitted, and refused)
//           the flags still hold the same kind and offset, and the selector,
//           recipient, amount and memo read at raw + offset (+ 4, + 16,
//           + 36, + 68), as the receipt builders read them, are the decoded
//           input's; xsl_put takes the admitted record and xsl_memo_at (the
//           memo read of every hot receipt encoder) finds its memo at the
//           input's offset + 68
//
//   xe_cdprop SEED N [CASE]   CASE: print that case's bytes before it runs
//
// Prints "xe_cdprop ok seed= n= hot= memo= odd= ..." with the length classes
// seen, exit 0; "xe_cdprop: FAIL <check> case=<i> got=<v> want=<v>" lines
// and exit 1 on a mismatch; exit 2 when a length class never occurred.

const XCP_RAW = 2048;
const XCP_CH = 6;

var xcp_raw: [u8; 2048];
var xcp_rec: [u8; 256];
var xcp_adm: [u8; 256];
var xcp_ref: [u8; 256];
var xcp_pb: [u8; 2112];
var xcp_sl: [u8; 256];
var xcp_tb: [u8; 2080];
var xcp_body: [u8; 2048];
var xcp_calls: [u8; 2048];
var xcp_call: [u8; 2048];
var xcp_cd: [u8; 2048];
var xcp_al: [u8; 2048];
var xcp_ent: [u8; 128];
var xcp_arg: [u8; 32];

var xcp_rng: u64;
var xcp_rawn: u64;
var xcp_dump: u64;              // a case to print before it runs (argument 3)
var xcp_bad: u64;
var xcp_printed: u64;
var xcp_ho: u64;
var xcp_hl: u64;
var xcp_hk: u64;
var xcp_is: u64;                // the input item's first byte (its header's)
var xcp_n_hot: u64;
var xcp_n_memo: u64;
var xcp_n_odd: u64;
var xcp_n_even: u64;
var xcp_c_outer: [u64; 4];
var xcp_c_cdh: [u64; 4];
var xcp_c_alh: [u64; 4];
var xcp_c_len: [u64; 9];
var xcp_c_chain: [u64; 8];

var xcp_m_fail: [u8; 24] = "xe_cdprop: FAIL ";
var xcp_m_names: [u8; 256] = "build|xfe|walk|node|hot|cold|kind|packed|to|amount|admit|admit-kind|selector|memo|refused|seal|";
var xcp_m_case: [u8; 8] = " case=";
var xcp_m_got: [u8; 8] = " got=";
var xcp_m_want: [u8; 8] = " want=";
var xcp_m_ok: [u8; 24] = "xe_cdprop ok seed=";
var xcp_m_fd: [u8; 24] = "xe_cdprop: FAILED seed=";
var xcp_m_n: [u8; 8] = " n=";
var xcp_m_hot: [u8; 8] = " hot=";
var xcp_m_memo: [u8; 8] = " memo=";
var xcp_m_odd: [u8; 8] = " odd=";
var xcp_m_even: [u8; 8] = " even=";
var xcp_m_outer: [u8; 16] = " outer_hdr=";
var xcp_m_cdh: [u8; 16] = " input_hdr=";
var xcp_m_alh: [u8; 16] = " alist_hdr=";
var xcp_m_lens: [u8; 16] = " int_lens=";
var xcp_m_ch: [u8; 16] = " chain_lens=";
var xcp_m_bd: [u8; 16] = " failures=";
var xcp_m_tx: [u8; 16] = "xe_cdprop: tx 0x";
var xcp_m_hexd: [u8; 16] = "0123456789abcdef";

// ---- output and arguments ----

@trusted("test driver: prints the NUL-terminated bytes at s, at most n") fn xcp_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@trusted("test driver: check k's name") fn xcp_name(k: u64) -> u64 {
    let s = bufaddr(xcp_m_names);
    let i = 0;
    let w = 0;
    while i < 256 && w < k fuel 256 {
        if load8(s + i) == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 256 && load8(s + i) != '|' && load8(s + i) != 0 fuel 256 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

// The case's raw bytes, "xe_cdprop: tx 0x<hex>" (the first failure's).
@trusted("test driver: output") fn xcp_hex() -> u64 {
    xcp_puts(bufaddr(xcp_m_tx), 16);
    let j = 0;
    while j < xcp_rawn && j < XCP_RAW fuel 2048 {
        let b = xcp_raw[j];
        put(xcp_m_hexd[b >> 4]);
        put(xcp_m_hexd[b & 15]);
        j = j + 1;
    }
    put(10);
    return 0;
}

@trusted("test driver: output") fn xcp_fail(k: u64, i: u64, got: u64, want: u64) -> u64 {
    xcp_bad = wadd(xcp_bad, 1);
    if xcp_printed >= 20 {
        return 0;
    }
    xcp_printed = xcp_printed + 1;
    xcp_puts(bufaddr(xcp_m_fail), 24);
    xcp_name(k);
    xcp_puts(bufaddr(xcp_m_case), 8);
    put_num(i);
    xcp_puts(bufaddr(xcp_m_got), 8);
    put_num(got);
    xcp_puts(bufaddr(xcp_m_want), 8);
    put_num(want);
    put(10);
    if xcp_printed == 1 {
        xcp_hex();
    }
    return 0;
}

@trusted("test driver: a decimal argument") fn xcp_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = argv(i, xcp_arg, 0, 30);
    let v = 0;
    let j = 0;
    while j < n && j < 30 fuel 30 {
        let c = xcp_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

@trusted("test driver: splitmix") fn xcp_rand() -> u64 {
    xcp_rng = wadd(xcp_rng, 0x9e3779b97f4a7c15);
    let z = xcp_rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

// A value of exactly l bytes (0: zero; 1: any of 1..255, so both the
// single-byte form below 0x80 and 0x81 xx occur).
@trusted("test driver") fn xcp_vlen(l: u64) -> u64 {
    if l == 0 {
        return 0;
    }
    let v = xcp_rand();
    if l < 8 {
        v = v & ((1 << (8 * l)) - 1);
    }
    let top = 1 << (8 * (l - 1));
    if v < top {
        v = v | top;
    }
    return v;
}

// ---- RLP written here ----

@trusted("test driver: the big-endian length of v") fn xcp_blen(v: u64) -> u64 {
    let n = 0;
    let x = v;
    while x != 0 && n < 8 fuel 8 {
        n = n + 1;
        x = x >> 8;
    }
    return n;
}

// A header for len bytes (base 0x80 a string, 0xc0 a list) at d + o: the
// new offset.
@trusted("test driver: writes into a buffer of XCP_RAW bytes") fn xcp_hdr(d: u64, o: u64, base: u64, len: u64) -> u64 {
    if len <= 55 {
        store8(d + o, base + len);
        return o + 1;
    }
    let n = xcp_blen(len);
    store8(d + o, base + 55 + n);
    let j = 0;
    while j < n fuel 8 {
        store8(d + o + 1 + j, (len >> (8 * (n - 1 - j))) & 255);
        j = j + 1;
    }
    return o + 1 + n;
}

// The string of len bytes at s, at d + o: the new offset.
@trusted("test driver: writes into a buffer of XCP_RAW bytes") fn xcp_str(d: u64, o: u64, s: u64, len: u64) -> u64 {
    if len == 1 && load8(s) < 0x80 {
        store8(d + o, load8(s));
        return o + 1;
    }
    let p = xcp_hdr(d, o, 0x80, len);
    let j = 0;
    while j < len fuel 2048 {
        store8(d + p + j, load8(s + j));
        j = j + 1;
    }
    return p + len;
}

// The canonical integer v at d + o: the new offset.
@trusted("test driver: writes into a buffer of XCP_RAW bytes") fn xcp_uint(d: u64, o: u64, v: u64) -> u64 {
    if v == 0 {
        store8(d + o, 0x80);
        return o + 1;
    }
    if v < 0x80 {
        store8(d + o, v);
        return o + 1;
    }
    let n = xcp_blen(v);
    store8(d + o, 0x80 + n);
    let j = 0;
    while j < n fuel 8 {
        store8(d + o + 1 + j, (v >> (8 * (n - 1 - j))) & 255);
        j = j + 1;
    }
    return o + 1 + n;
}

// A list of the len bytes at s, at d + o: the new offset.
@trusted("test driver: writes into a buffer of XCP_RAW bytes") fn xcp_list(d: u64, o: u64, s: u64, len: u64) -> u64 {
    let p = xcp_hdr(d, o, 0xc0, len);
    let j = 0;
    while j < len fuel 2048 {
        store8(d + p + j, load8(s + j));
        j = j + 1;
    }
    return p + len;
}

@trusted("test driver") fn xcp_fill(d: u64, n: u64, b: u64) -> u64 {
    let j = 0;
    while j < n fuel 2048 {
        store8(d + j, b);
        j = j + 1;
    }
    return 0;
}

@trusted("test driver") fn xcp_rbytes(d: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 2048 {
        let b = xcp_rand() & 255;
        if xcp_rand() % 6 == 0 {
            b = 0;                       // zero bytes too
        }
        store8(d + j, b);
        j = j + 1;
    }
    return 0;
}

// ---- the walk written here (any long form, 1..8 length bytes) ----

// The item at p[o..n): its end, its payload in xcp_ho, xcp_hl, its kind in
// xcp_hk (0 string, 1 list); n + 1 when it does not fit.
@trusted("test driver: reads the raw bytes") fn xcp_item(p: u64, n: u64, o: u64) -> u64 {
    if o >= n {
        return n + 1;
    }
    let b = load8(p + o);
    if b < 0x80 {
        xcp_ho = o;
        xcp_hl = 1;
        xcp_hk = 0;
        return o + 1;
    }
    let k = 0;
    if b >= 0xc0 {
        k = 1;
        b = b - 0x40;
    }
    let off = o + 1;
    let len = b - 0x80;
    if b >= 0xb8 {
        let ll = b - 0xb7;
        len = 0;
        let j = 0;
        while j < ll && off < n fuel 8 {
            len = (len << 8) | load8(p + off);
            off = off + 1;
            j = j + 1;
        }
    }
    if off > n || len > n - off {
        return n + 1;
    }
    xcp_ho = off;
    xcp_hl = len;
    xcp_hk = k;
    return off + len;
}

// The call's input in the 0x76 transaction p[0..n): its offset (xcp_ho)
// and length (xcp_hl); 1 when found.
@trusted("test driver") fn xcp_walk(p: u64, n: u64) -> u64 {
    if n < 2 || load8(p) != 0x76 {
        return 0;
    }
    let e = xcp_item(p, n, 1);
    if e != n || xcp_hk != 1 {
        return 0;
    }
    let o = xcp_ho;
    let i = 0;
    while i < 4 fuel 4 {
        o = xcp_item(p, n, o);         // chain id, priority fee, max fee, gas
        if o > n {
            return 0;
        }
        i = i + 1;
    }
    let ce = xcp_item(p, n, o);         // calls
    if ce > n || xcp_hk != 1 {
        return 0;
    }
    let c1 = xcp_item(p, n, xcp_ho);    // the call
    if c1 > n || xcp_hk != 1 {
        return 0;
    }
    let q = xcp_item(p, n, xcp_ho);     // to
    q = xcp_item(p, n, q);              // value
    if q > n {
        return 0;
    }
    xcp_is = q;
    q = xcp_item(p, n, q);              // input
    if q != c1 || xcp_hk != 0 {
        return 0;
    }
    return 1;
}

// Chain ids of 1 to 6 bytes (1 and 127 in the single-byte form).
@total fn xcp_chain(k: u64) -> u64 {
    if k == 0 {
        return 1;
    }
    if k == 1 {
        return 127;
    }
    if k == 2 {
        return 1337;
    }
    if k == 3 {
        return 70000;
    }
    if k == 4 {
        return 33554432;
    }
    return 1099511627776;
}

// ---- one case ----

// Builds case i (variant v: 0 hot, 1 an access list, 2 calldata of another
// length, 3 valid_after set; kind 1 transfer, 2 transferWithMemo) into
// xcp_raw: its length.
@trusted("test driver: builds the transaction") fn xcp_build(v: u64, kind: u64, chain: u64) -> u64 {
    let raw = bufaddr(xcp_raw);
    let body = bufaddr(xcp_body);
    let cd = bufaddr(xcp_cd);
    // calldata
    let cn = 68;
    if kind == 2 {
        cn = 100;
    }
    if v == 2 {
        let c = xcp_rand() % 3;
        cn = xcp_rand() % 56;
        if c == 1 {
            cn = 56 + xcp_rand() % 200;
        } else if c == 2 {
            cn = 256 + xcp_rand() % 1245;
        }
        if cn == 68 || cn == 100 {
            cn = cn + 1;
        }
    }
    xcp_rbytes(cd, cn);
    if cn >= 4 {
        if kind == 2 {
            store8(cd, 0x95);
            store8(cd + 1, 0x77);
            store8(cd + 2, 0x7d);
            store8(cd + 3, 0x59);
        } else {
            store8(cd, 0xa9);
            store8(cd + 1, 0x05);
            store8(cd + 2, 0x9c);
            store8(cd + 3, 0xbb);
        }
    }
    if cn >= 68 {
        xcp_fill(cd + 4, 12, 0);          // recipient's 12 high bytes
        if load8(cd + 16) == 0xfd {
            store8(cd + 16, 0x11);        // never a TIP-1022 virtual address
        }
        xcp_fill(cd + 36, 16, 0);         // amount's 16 high bytes
    }
    // the call: [to, value, input]
    let call = bufaddr(xcp_call);
    let ent = bufaddr(xcp_ent);
    xcp_fill(ent, 20, 0);
    store8(ent, 0x20);
    store8(ent + 1, 0xc0);
    xcp_rbytes(ent + 12, 8);
    let co = xcp_str(call, 0, ent, 20);
    co = xcp_uint(call, co, 0);
    co = xcp_str(call, co, cd, cn);
    let calls = bufaddr(xcp_calls);
    let cs = xcp_list(calls, 0, call, co); // the call: [to, value, input]
    // the fields
    let maxf = xcp_vlen(1 + xcp_rand() % 8);
    let prio = maxf >> (xcp_rand() % 64);
    if xcp_rand() % 9 == 0 {
        prio = 0;
    }
    let gas = xcp_vlen(1 + xcp_rand() % 8);
    let nl = xcp_rand() % 9;
    let vl = xcp_rand() % 9;
    xcp_c_len[nl] = wadd(xcp_c_len[nl], 1);
    xcp_c_len[xcp_blen(maxf)] = wadd(xcp_c_len[xcp_blen(maxf)], 1);
    let o = xcp_uint(body, 0, chain);
    o = xcp_uint(body, o, prio);
    o = xcp_uint(body, o, maxf);
    o = xcp_uint(body, o, gas);
    o = xcp_list(body, o, calls, cs);   // 4 calls: one
    // 5 access list
    if v == 1 {
        let al = bufaddr(xcp_al);
        let ne = 1 + xcp_rand() % 60;
        let c = xcp_rand() % 3;
        if c == 0 {
            ne = 1 + xcp_rand() % 2;
        } else if c == 1 {
            ne = 3 + xcp_rand() % 7;
        }
        let ao = 0;
        let e = 0;
        while e < ne && ao < 1300 fuel 64 {
            xcp_rbytes(ent, 20);
            let eo = xcp_str(ent + 32, 0, ent, 20);
            let nk = 0;
            if xcp_rand() % 4 == 0 {
                nk = 1;
            }
            if nk == 1 {
                store8(ent + 32 + eo, 0xe1);
                store8(ent + 32 + eo + 1, 0xa0);
                xcp_rbytes(ent + 32 + eo + 2, 32);
                eo = eo + 34;
            } else {
                store8(ent + 32 + eo, 0xc0);
                eo = eo + 1;
            }
            ao = xcp_list(al, ao, ent + 32, eo);
            e = e + 1;
        }
        let a0 = o;
        o = xcp_list(body, o, al, ao);
        let hl = o - a0 - ao;
        xcp_c_alh[hl & 3] = wadd(xcp_c_alh[hl & 3], 1);
    } else {
        store8(body + o, 0xc0);
        o = o + 1;
    }
    // 6 nonce key 2^256 - 1
    xcp_fill(ent, 32, 0xff);
    o = xcp_str(body, o, ent, 32);
    // 7 nonce, 8 valid_before, 9 valid_after
    o = xcp_uint(body, o, xcp_vlen(nl));
    let vb = xcp_vlen(vl);
    let va = 0;
    if v == 3 {
        va = xcp_vlen(1 + xcp_rand() % 8);
        // tempo decodes only valid_before > valid_after when both are set
        // (dec_tx's dec_tempo_ok): the larger of the two is valid_before
        if vb != 0 && va >= vb {
            let t = vb;
            vb = va;
            va = t;
            if va == vb {
                if va > 1 {
                    va = va - 1;
                } else {
                    vb = 2;
                }
            }
        }
    }
    o = xcp_uint(body, o, vb);
    o = xcp_uint(body, o, va);
    // 10 fee token pathUSD, 11 no fee payer, 12 no authorizations
    xcp_fill(ent, 20, 0);
    store8(ent, 0x20);
    store8(ent + 1, 0xc0);
    o = xcp_str(body, o, ent, 20);
    store8(body + o, 0x80);
    store8(body + o + 1, 0xc0);
    o = o + 2;
    // 14 the signature: r, s, v (parity 0 or 1)
    xcp_rbytes(ent, 64);
    let pv = xcp_rand() % 4;
    if pv >= 2 {
        pv = 25 + pv;                    // 27, 28
    }
    store8(ent + 64, pv);
    o = xcp_str(body, o, ent, 65);
    // 0x76 || list
    store8(raw, 0x76);
    let e2 = xcp_list(raw, 1, body, o);
    let h = e2 - 1 - o;
    xcp_c_outer[h & 3] = wadd(xcp_c_outer[h & 3], 1);
    return e2;
}

// The node's decode of the n raw bytes (dec_tx under pl_decode's string
// head, as drivers/xe_intake.tl's xit_refdec): its pool slot, or POOL.
@trusted("test driver: the node's decode") @grant(decode) fn xcp_dec(n: u64) -> u64 {
    let tb = bufaddr(xcp_tb);
    hd_copy(tb + 16, bufaddr(xcp_raw), n);
    let s = 15;
    if n <= 55 {
        store8(tb + 15, 0x80 + n);
    } else if n < 256 {
        store8(tb + 14, 0xb8);
        store8(tb + 15, n);
        s = 14;
    } else {
        store8(tb + 13, 0xb9);
        store8(tb + 14, (n >> 8) & 255);
        store8(tb + 15, n & 255);
        s = 13;
    }
    let t = pool_alloc(1);
    if t >= POOL {
        return POOL;
    }
    codec_err = 0;
    if dec_tx(DEC_DEP, t, tb + s, n + 16 - s) != 0 {
        return POOL;
    }
    return t;
}

@trusted("test driver") fn xcp_eqb(a: u64, b: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 64 {
        if load8(a + j) != load8(b + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

@trusted("test driver: one case") @grant(decode) fn xcp_case(i: u64) -> u64 {
    let r = xcp_rand() % 8;
    let v = 0;
    if r == 5 {
        v = 1;
    } else if r == 6 {
        v = 2;
    } else if r == 7 {
        v = 3;
    }
    let kind = 1 + (xcp_rand() & 1);
    let ci = xcp_rand() % XCP_CH;
    let chain = xcp_chain(ci);
    xcp_c_chain[xcp_blen(chain)] = wadd(xcp_c_chain[xcp_blen(chain)], 1);
    let n = xcp_build(v, kind, chain);
    xcp_rawn = n;
    if i == xcp_dump {
        xcp_hex();
        flush();
    }
    if n > XCP_RAW {
        return xcp_fail(0, i, n, XCP_RAW);
    }
    let raw = bufaddr(xcp_raw);
    // walk
    if xcp_walk(raw, n) == 0 {
        return xcp_fail(2, i, 0, 1);
    }
    let wo = xcp_ho;
    let wl = xcp_hl;
    let hlen = wo - xcp_is;             // 0: a single byte below 0x80
    xcp_c_cdh[hlen & 3] = wadd(xcp_c_cdh[hlen & 3], 1);
    rs_pool_mark();
    let t = xcp_dec(n);
    if t >= POOL {
        rs_pool_release();
        return xcp_fail(3, i, 0, 1);
    }
    let s = pool_v(t);
    let c = fld(fld(s, 4), 0);
    let df = fld(c, 2);
    let dl = pool_l(df);
    let dp = bufaddr(xcp_tb) + 16;
    if dl != 0 {
        dp = pool_span(df, dl);
    }
    let no = wsub(dp, bufaddr(xcp_tb) + 16);
    if dl != wl || (dl != 0 && no != wo) {
        rs_pool_release();
        return xcp_fail(2, i, no, wo);
    }
    // the front worker's record
    xe_fe_cfg(chain, 21000, 4, 10, HD_EXP_GAS);
    xfe_okft = 0;
    let x = bufaddr(xcp_rec);
    let w = xfe_t76(raw, n, x, bufaddr(xcp_pb), bufaddr(xcp_sl));
    if w != 0 {
        rs_pool_release();
        return xcp_fail(1, i, w, 0);
    }
    let fl = xr_flags(x);
    if v != 0 {
        if (fl & XR_F_HOT) != 0 || ((fl >> 4) & 16777215) != 0 {
            xcp_fail(5, i, fl, 0);
        }
        rs_pool_release();
        return 0;
    }
    if (fl & XR_F_HOT) == 0 {
        rs_pool_release();
        return xcp_fail(4, i, fl, 1);
    }
    xcp_n_hot = xcp_n_hot + 1;
    if kind == 2 {
        xcp_n_memo = xcp_n_memo + 1;
    }
    if (wo & 1) == 1 {
        xcp_n_odd = xcp_n_odd + 1;
    } else {
        xcp_n_even = xcp_n_even + 1;
    }
    if ((fl >> XR_K_SHIFT) & 15) != kind {
        xcp_fail(6, i, (fl >> XR_K_SHIFT) & 15, kind);
    }
    let cd = (fl >> XR_CD_SHIFT) & 4095;
    if cd != wo {
        xcp_fail(7, i, cd, wo);
    }
    if xcp_eqb(x + XR_TO, dp + 16, 20) == 0 {
        xcp_fail(8, i, 0, 1);
    }
    if load64(x + XR_AMT) != bswap(load64(dp + 60)) || load64(x + XR_AMT + 8) != bswap(load64(dp + 52)) {
        xcp_fail(9, i, load64(x + XR_AMT), bswap(load64(dp + 60)));
    }
    // admission's verdicts, then the bytes at raw + offset as the receipt
    // builders slice them
    hd_copy(bufaddr(xcp_adm), x, XR_SZ);
    let y = bufaddr(xcp_adm);
    let af = xad_vkeep(fl | XR_F_SENDER, XR_F_ADMIT);
    xr_set_colf(y, 0, 0, af);
    let ac = (af >> XR_CD_SHIFT) & 4095;
    if ac != wo || (af & XR_F_ADMIT) == 0 {
        xcp_fail(10, i, ac, wo);
    }
    if ((af >> XR_K_SHIFT) & 15) != kind {
        xcp_fail(11, i, (af >> XR_K_SHIFT) & 15, kind);
    }
    let z = bufaddr(xcp_ref);
    hd_copy(z, x, XR_SZ);
    xad_refuse(z, XadRej.Gas);
    let rf = xr_flags(z);
    if ((rf >> XR_CD_SHIFT) & 4095) != wo || ((rf >> XR_K_SHIFT) & 15) != kind || ((rf >> 8) & 255) != (XadRej.Gas & 255) {
        xcp_fail(14, i, (rf >> XR_CD_SHIFT) & 4095, wo);
    }
    if ac > n || n - ac < dl {
        rs_pool_release();
        return xcp_fail(12, i, ac, wo);
    }
    if xcp_eqb(raw + ac, dp, 4) == 0 || xcp_eqb(raw + ac + 16, x + XR_TO, 20) == 0 || load64(raw + ac + 60) != load64(dp + 60) || load64(raw + ac + 52) != load64(dp + 52) {
        xcp_fail(12, i, ac, wo);
    }
    if kind == 2 && xcp_eqb(raw + ac + 68, dp + 68, 32) == 0 {
        xcp_fail(13, i, ac, wo);
    }
    // the sealer takes the record (xe_seal.tl xsl_put), and the hot receipt
    // encoders' memo read (xsl_memo_at) finds the memo at offset + 68
    let mo = xsl_memo_at(y, raw, n);
    if xsl_put(0, raw, n, y, 1, 21000, 0) != 0 {
        xcp_fail(15, i, 1, 0);
    } else if kind == 2 && mo != wo + 68 {
        xcp_fail(15, i, mo, wo + 68);
    } else if kind == 1 && mo != 0 {
        xcp_fail(15, i, mo, 0);
    }
    xsl_bad = 0;
    rs_pool_release();
    return 0;
}

// " <label>=" then the counts of length class 0 .. k - 1 of table w (0
// outer header, 1 input header, 2 access list header, 3 integer lengths, 4
// chain id lengths), comma-separated.
@trusted("test driver") fn xcp_putc(m: u64, w: u64, k: u64) -> u64 {
    xcp_puts(m, 16);
    let j = 0;
    while j < k && j < 9 fuel 9 {
        if j > 0 {
            put(',');
        }
        let v = 0;
        if w == 0 && j < 4 {
            v = xcp_c_outer[j];
        } else if w == 1 && j < 4 {
            v = xcp_c_cdh[j];
        } else if w == 2 && j < 4 {
            v = xcp_c_alh[j];
        } else if w == 3 {
            v = xcp_c_len[j];
        } else if w == 4 && j < 8 {
            v = xcp_c_chain[j];
        }
        put_num(v);
        j = j + 1;
    }
    return 0;
}

@trusted("test driver: main") fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    let seed = xcp_num(1, 1);
    let n = xcp_num(2, 20000);
    xcp_dump = xcp_num(3, 18446744073709551615);
    xcp_rng = wmul(seed, 0x2545f4914f6cdd1d) ^ 0xc0ffee;
    let i = 0;
    while i < n fuel 100000000 {
        xcp_case(i);
        i = i + 1;
    }
    let miss = 0;
    if xcp_c_outer[2] == 0 || xcp_c_outer[3] == 0 || xcp_c_cdh[0] == 0 || xcp_c_cdh[1] == 0 || xcp_c_cdh[2] == 0 || xcp_c_cdh[3] == 0 {
        miss = 1;
    }
    if xcp_c_alh[1] == 0 || xcp_c_alh[2] == 0 || xcp_c_alh[3] == 0 || xcp_n_odd == 0 || xcp_n_even == 0 || xcp_n_memo == 0 {
        miss = 1;
    }
    let k = 0;
    while k < 9 fuel 9 {
        if xcp_c_len[k] == 0 {
            miss = 1;
        }
        k = k + 1;
    }
    if xcp_bad == 0 {
        xcp_puts(bufaddr(xcp_m_ok), 24);
    } else {
        xcp_puts(bufaddr(xcp_m_fd), 24);
    }
    put_num(seed);
    xcp_puts(bufaddr(xcp_m_n), 8);
    put_num(n);
    xcp_puts(bufaddr(xcp_m_hot), 8);
    put_num(xcp_n_hot);
    xcp_puts(bufaddr(xcp_m_memo), 8);
    put_num(xcp_n_memo);
    xcp_puts(bufaddr(xcp_m_odd), 8);
    put_num(xcp_n_odd);
    xcp_puts(bufaddr(xcp_m_even), 8);
    put_num(xcp_n_even);
    xcp_putc(bufaddr(xcp_m_outer), 0, 4);
    xcp_putc(bufaddr(xcp_m_cdh), 1, 4);
    xcp_putc(bufaddr(xcp_m_alh), 2, 4);
    xcp_putc(bufaddr(xcp_m_lens), 3, 9);
    xcp_putc(bufaddr(xcp_m_ch), 4, 7);
    xcp_puts(bufaddr(xcp_m_bd), 16);
    put_num(xcp_bad);
    put(10);
    flush();
    if xcp_bad != 0 {
        return 1;
    }
    if miss != 0 {
        return 2;
    }
    return 0;
}
