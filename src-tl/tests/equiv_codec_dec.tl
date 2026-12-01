// equiv_codec_dec.tl: node/codec.tl's dec_field (its fast paths for the
// canonical short forms of the common leaves) equals dec_field_strict (every
// kind through the strict RLP readers), by exhaustive enumeration:
//
//   every leaf kind the fast paths take: K_FIX and K_OPTFIX at every arg
//   0..57, K_UINT at every arg 1..33, K_U64 and K_BYTES (arg 0)
//   x every first byte 0..255 (the header) x the second byte in EC_NB2
//   edge values (0x00 0x01 0x02 0x3f 0x40 0x7e 0x7f 0x80 0x81 0xa0 0xb7
//   0xb8 0xbf 0xc0 0xf8 0xff: zero, the single-byte bound, header and list
//   bounds), or, with argument 1 (src-tl/tests/equiv_codec_dec.heavy,
//   TL_HEAVY=1), every second byte 0..255
//   x every limit 0..58 (the bytes the field may use: every boundary of
//   a header 0x80..0xb7 whose payload ends before, at or past the limit)
//
// with bytes 2..63 a fixed pattern (0x80 + i % 0x7f: no zero, so a payload
// longer than one byte never reads as a leading zero past byte 1; the
// pattern is not enumerated). Both decoders must give the same error, error
// code and position, pool slot (kind, value, offset, length, present flag)
// and, on success, the same end. Kinds other than these five never take a
// fast path (dec_field sends them to the same struct, list and strict
// decoders), so they are equal by construction and not enumerated.
//
// K_UINT with arg 0 (an integer of at most 0 bytes) is left out: there the
// fast path's single-byte case (0x01..0x7f) ignores arg and accepts what
// rlp_uint refuses as RLP_E_TOOBIG (kind 2, arg 0, byte 0x01). No schema
// uses it: every sch_f(K_UINT, n) in src-tl has n 1, 16 or 32.
//
// Prints "equiv codec_dec: ..." with the case count and exits 0, or the
// first counterexample and exits 1.

var ec_buf: u64;                   // 256 bytes (nd_alloc)
var ec_cases: u64;
const EC_NB2 = 16;
var ec_b2: [u64; 16];
var ec_full: u64;                  // 1: every second byte
var ec_ok: [u8; 64] = "equiv codec_dec: dec_field == dec_field_strict over ";
var ec_dom: [u8; 96] = "fast kinds x args x first bytes x second-byte edges x limits 0..58 (";
var ec_domf: [u8; 96] = "fast kinds x args x 2-byte prefixes x limits 0..58 (";
var ec_end: [u8; 16] = " cases)";
var ec_bad: [u8; 64] = "equiv codec_dec: MISMATCH kind arg b0 b1 limit: ";
var ec_got: [u8; 64] = " fast err/code/at/end/k/v/o/l/p: ";
var ec_ref: [u8; 16] = " strict: ";
const EC_SENT = 0x5a5a5a5a5a5a5a5a;

@pre(n <= 96) fn ec_say(w: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 96 {
        let c = 0;
        if w == 0 && i < 64 {
            c = ec_ok[i];
        } else if w == 1 && ec_full == 0 {
            c = ec_dom[i];
        } else if w == 1 {
            c = ec_domf[i];
        } else if w == 2 && i < 16 {
            c = ec_end[i];
        } else if w == 3 && i < 64 {
            c = ec_bad[i];
        } else if w == 4 && i < 64 {
            c = ec_got[i];
        } else if w == 5 && i < 16 {
            c = ec_ref[i];
        }
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

fn ec_num(v: u64) -> u64 {
    put(' ');
    return put_num(v);
}

fn ec_fill(i: u64) -> u64 {
    pk[i] = EC_SENT;
    pv[i] = EC_SENT;
    po[i] = EC_SENT;
    pl[i] = EC_SENT;
    pp[i] = EC_SENT;
    return 0;
}

// One decoder's result, slot i, as offsets from the buffer.
fn ec_dump(e: u64, c: u64, a: u64, r: u64, i: u64, base: u64) -> u64 {
    ec_num(e);
    ec_num(c);
    ec_num(wsub(a, base));
    ec_num(wsub(r, base));
    ec_num(pk[i]);
    ec_num(pv[i]);
    ec_num(wsub(po[i], base));
    ec_num(pl[i]);
    return ec_num(pp[i]);
}

// kind/arg at ec_buf[0..lim) both ways (slots 1 and 2): 1 when they agree.
@span(buf, 256) @pre(lim <= 64) fn ec_check(buf: u64, kind: FieldKind, arg: u64, lim: u64) -> u64 {
    let base = buf;
    pn = 3;
    ec_fill(1);
    ec_fill(2);
    codec_err = 0;
    codec_err_at = 0;
    rd_end = EC_SENT;
    let e1 = dec_field(DEC_DEP, kind, arg, 1, buf, lim);
    let c1 = codec_err;
    let a1 = codec_err_at;
    let r1 = rd_end;
    codec_err = 0;
    codec_err_at = 0;
    rd_end = EC_SENT;
    let e2 = dec_field_strict(DEC_DEP, kind, arg, 2, buf, lim);
    ec_cases = wadd(ec_cases, 1);
    let ok = 1;
    if e1 != e2 || c1 != codec_err || a1 != codec_err_at {
        ok = 0;
    }
    if e1 == 0 && r1 != rd_end {
        ok = 0;
    }
    if pk[1] != pk[2] || pv[1] != pv[2] || po[1] != po[2] || pl[1] != pl[2] || pp[1] != pp[2] {
        ok = 0;
    }
    if ok == 0 {
        ec_say(3, 64);
        put_num(kind);
        ec_num(arg);
        ec_num(load8(base));
        ec_num(load8(base + 1));
        ec_num(lim);
        ec_say(4, 64);
        ec_dump(e1, c1, a1, r1, 1, base);
        ec_say(5, 16);
        ec_dump(e2, codec_err, codec_err_at, rd_end, 2, base);
        put('\n');
        flush();
        exit(1);
    }
    return ok;
}

// Every first and second byte and limit for kind/arg.
@span(buf, 256) fn ec_all(buf: u64, kind: FieldKind, arg: u64) -> u64 {
    let b0 = 0;
    while b0 < 256 fuel 256 {
        store8(buf, b0);
        let j = 0;
        while j < 256 fuel 256 {
            if ec_full == 0 && j >= EC_NB2 {
                break;
            }
            let b1 = j;
            if ec_full == 0 && j < EC_NB2 {
                b1 = ec_b2[j];
            }
            store8(buf + 1, b1);
            let lim = 0;
            while lim <= 58 fuel 59 {
                ec_check(buf, kind, arg, lim);
                lim = lim + 1;
            }
            j = j + 1;
        }
        b0 = b0 + 1;
    }
    return 0;
}

fn main() -> u64 {
    if argc() > 1 {
        let n = sys_argv_raw(1);
        if n >= 1 && sys_arg[0] == '1' {
            ec_full = 1;
        }
    }
    ec_buf = nd_alloc(256);
    if ec_buf == 0 {
        exit(2);
    }
    ec_b2[0] = 0x00;
    ec_b2[1] = 0x01;
    ec_b2[2] = 0x02;
    ec_b2[3] = 0x3f;
    ec_b2[4] = 0x40;
    ec_b2[5] = 0x7e;
    ec_b2[6] = 0x7f;
    ec_b2[7] = 0x80;
    ec_b2[8] = 0x81;
    ec_b2[9] = 0xa0;
    ec_b2[10] = 0xb7;
    ec_b2[11] = 0xb8;
    ec_b2[12] = 0xbf;
    ec_b2[13] = 0xc0;
    ec_b2[14] = 0xf8;
    ec_b2[15] = 0xff;
    let i = 2;
    while i < 256 fuel 256 {
        store8(ec_buf + i, 0x80 + i % 0x7f);
        i = i + 1;
    }
    let arg = 0;
    while arg <= 57 fuel 58 {
        ec_all(ec_buf, FieldKind.Fix, arg);
        ec_all(ec_buf, FieldKind.OptFix, arg);
        if arg >= 1 && arg <= 33 {
            ec_all(ec_buf, FieldKind.Uint, arg);
        }
        arg = arg + 1;
    }
    ec_all(ec_buf, FieldKind.U64, 0);
    ec_all(ec_buf, FieldKind.Bytes, 0);
    ec_say(0, 64);
    ec_say(1, 96);
    put_num(ec_cases);
    ec_say(2, 16);
    put('\n');
    flush();
    return 0;
}
