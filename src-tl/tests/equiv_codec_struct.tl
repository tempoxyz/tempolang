// equiv_codec_struct.tl: node/codec.tl dec_struct's inline K_FIX fast path
// (a hash or address field read in the struct's own loop, without a
// dec_field call) against a reference decoder written here that sends every
// field to dec_field_strict, by exhaustive enumeration:
//
//   schemas of two K_FIX fields of length arg (min 0) for every arg 0..57
//   x every list payload length 0..60 (a one-byte list header to 55, a
//   two-byte one past it, the field ending before, at or past the
//   payload's end)
//   x every first payload byte 0..255 (the first field's header)
//   x the byte at payload offset 1 + arg (the second field's header when the
//   first is arg bytes long) in 17 values: 0x80 + arg and the edges 0x00
//   0x01 0x02 0x3f 0x40 0x7e 0x7f 0x80 0x81 0xa0 0xb7 0xb8 0xbf 0xc0 0xf8
//   0xff
//
// other payload bytes a fixed pattern (not enumerated). The reference is
// dec_struct's loop for this schema (fields while the payload lasts, each
// at the offset the last one ended, then the payload must be used up)
// with dec_field_strict for every field: both must give the same error,
// error code and position, end and field count, and each field slot the
// reference decoded must be the same in dec_struct's.
//
// A mismatch prints arg, the payload length, the byte at offset 2 and the
// second header. Prints "equiv codec_struct: ..." with the case count and exits 0, or the
// first counterexample and exits 1.

var es_buf: u64;                   // 256 bytes (nd_alloc)
var es_cases: u64;
var es_k: u64;                     // the reference's field count
var es_sch: [u64; 64];
var es_b2: [u64; 16];
var es_txt: [u8; 256] = "equiv codec_struct: dec_struct == fields through dec_field_strict over two K_FIX fields x arg 0..57 x payload 0..60 x first byte x second header (| cases)|equiv codec_struct: MISMATCH arg len b0 b2: | fast e/code/at/end/n: | ref: |";
const ES_SENT = 0x5a5a5a5a5a5a5a5a;
const ES_I = 10;                   // dec_struct's slot; its fields from pn = 11
const ES_R = 20;                   // the reference's field slots

fn es_say(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 256 && w < k fuel 256 {
        if es_txt[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 256 && es_txt[i] != '|' && es_txt[i] != 0 fuel 256 {
        put(es_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn es_num(v: u64) -> u64 {
    put(' ');
    return put_num(v);
}

fn es_fill(i: u64) -> u64 {
    if i >= POOL {
        exit(2);
    }
    pk[i] = ES_SENT;
    pv[i] = ES_SENT;
    po[i] = ES_SENT;
    pl[i] = ES_SENT;
    pp[i] = ES_SENT;
    return 0;
}

@pre(a < 32 && b < 32) fn es_same(a: u64, b: u64) -> u64 {
    if pk[a] != pk[b] || pv[a] != pv[b] || po[a] != po[b] || pl[a] != pl[b] || pp[a] != pp[b] {
        return 0;
    }
    return 1;
}

// The reference: the struct at p[0..n) as dec_struct decodes it for a
// schema of two K_FIX fields of length arg, each field through
// dec_field_strict into slots ES_R, ES_R + 1; the field count to es_k.
@span(p, n) fn es_ref(arg: u64, p: u64, n: u64) -> u64 {
    let e = rlp_list(p, p + n);
    if e != 0 {
        return fail(e, p);
    }
    let end = rd_end;
    let q = rd_off;
    if q < p || end < p || end - p > n || q > end {
        exit(2);
    }
    let qo = q - p;
    let eo = end - p;
    if eo > n || qo > eo {
        exit(2);
    }
    let k = 0;
    while k < 2 fuel 2 {
        if qo == eo {
            break;
        }
        if qo > eo {
            exit(2);
        }
        e = dec_field_strict(DEC_DEP, FieldKind.Fix, arg, ES_R + k, p + qo, eo - qo);
        if e != 0 {
            return e;
        }
        let r = rd_end;
        if r < p || r - p > eo {
            exit(2);
        }
        qo = r - p;
        k = k + 1;
    }
    if qo != eo {
        return fail(RLP_E_LENGTH, wadd(p, qo));
    }
    es_k = k;
    rd_end = end;
    return 0;
}

@span(buf, 256) @pre(len <= 60 && arg <= 57) fn es_check(buf: u64, arg: u64, len: u64, b2: u64) -> u64 {
    let base = buf;
    let n = len + 1;
    if len > 55 {
        n = len + 2;
    }
    es_fill(ES_I);
    es_fill(ES_I + 1);
    es_fill(ES_I + 2);
    es_fill(ES_R);
    es_fill(ES_R + 1);
    pn = ES_I + 1;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = ES_SENT;
    let e1 = dec_struct(DEC_DEP, es_sch[arg], ES_I, buf, n);
    let c1 = codec_err;
    let a1 = codec_err_at;
    let r1 = rd_end;
    let k1 = pl[ES_I];
    codec_err = 0;
    codec_err_at = 0;
    rd_end = ES_SENT;
    es_k = ES_SENT;
    let e2 = es_ref(arg, buf, n);
    es_cases = wadd(es_cases, 1);
    let ok = 1;
    if e1 != e2 || c1 != codec_err || a1 != codec_err_at {
        ok = 0;
    }
    if e1 == 0 && (r1 != rd_end || k1 != es_k) {
        ok = 0;
    }
    // a field slot the reference decoded (pool_alloc clears dec_struct's)
    if pk[ES_R] != ES_SENT && es_same(ES_I + 1, ES_R) == 0 {
        ok = 0;
    }
    if pk[ES_R + 1] != ES_SENT && es_same(ES_I + 2, ES_R + 1) == 0 {
        ok = 0;
    }
    if ok == 0 {
        es_say(2);
        put_num(arg);
        es_num(len);
        es_num(load8(buf + 2));
        es_num(b2);
        es_say(3);
        es_num(e1);
        es_num(c1);
        es_num(wsub(a1, base));
        es_num(wsub(r1, base));
        es_num(k1);
        es_say(4);
        es_num(e2);
        es_num(codec_err);
        es_num(wsub(codec_err_at, base));
        es_num(wsub(rd_end, base));
        es_num(es_k);
        put('\n');
        flush();
        exit(1);
    }
    return ok;
}

@span(buf, 256) @pre(arg <= 57) fn es_all(buf: u64, arg: u64) -> u64 {
    let len = 0;
    while len <= 60 fuel 61 {
        let h = 1;
        if len > 55 {
            h = 2;
            store8(buf, 0xf8);
            store8(buf + 1, len);
        } else {
            store8(buf, 0xc0 + len);
        }
        let b0 = 0;
        while b0 < 256 fuel 256 {
            store8(buf + h, b0);
            let j = 0;
            while j < 17 fuel 17 {
                let b2 = 0x80 + arg;
                if j < 16 {
                    b2 = es_b2[j];
                }
                if h + 1 + arg < 256 {
                    store8(buf + h + 1 + arg, b2);
                }
                es_check(buf, arg, len, b2);
                j = j + 1;
            }
            b0 = b0 + 1;
        }
        len = len + 1;
    }
    return 0;
}

fn main() -> u64 {
    es_buf = nd_alloc(256);
    if es_buf == 0 {
        exit(2);
    }
    es_b2[0] = 0x00; es_b2[1] = 0x01; es_b2[2] = 0x02; es_b2[3] = 0x3f;
    es_b2[4] = 0x40; es_b2[5] = 0x7e; es_b2[6] = 0x7f; es_b2[7] = 0x80;
    es_b2[8] = 0x81; es_b2[9] = 0xa0; es_b2[10] = 0xb7; es_b2[11] = 0xb8;
    es_b2[12] = 0xbf; es_b2[13] = 0xc0; es_b2[14] = 0xf8; es_b2[15] = 0xff;
    let arg = 0;
    while arg <= 57 fuel 58 {
        let sc = sch_new(0);
        sch_f(FieldKind.Fix, arg);
        sch_f(FieldKind.Fix, arg);
        es_sch[arg] = sc;
        arg = arg + 1;
    }
    arg = 0;
    while arg <= 57 fuel 58 {
        let i = 0;
        while i < 256 fuel 256 {
            store8(es_buf + i, 0x80 + i % 0x7f);
            i = i + 1;
        }
        es_all(es_buf, arg);
        arg = arg + 1;
    }
    es_say(0);
    put_num(es_cases);
    es_say(1);
    put('\n');
    flush();
    return 0;
}
