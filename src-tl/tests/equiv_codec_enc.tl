// equiv_codec_enc.tl: node/codec.tl's two-pass encoder (enc_field2: enc_len
// then enc_put, every header written once with its known length) equals the
// one-pass enc_field (each list's payload written after a reservation and
// moved down), and enc_len equals the length enc_field writes; tempo.tl's
// enc_tx_2718_2 equals enc_tx_2718. By exhaustive enumeration of:
//
//   - every string kind (K_FIX, K_UINT, K_BYTES, K_SIG, K_OPTFIX present)
//     x every length 0..1100 and 65530..65540 x the first byte: every
//     value 0..255 at lengths 0..2, the edges 0x00 0x7f 0x80 0xff past
//     them; bare and inside a one-item list; K_OPTFIX absent;
//   - every integer kind (K_U64, K_NZU64, K_ENUM) x every value 0..65536
//     and every 2^k - 2 .. 2^k + 2 (k 0..63), bare and inside a list;
//   - K_BOOL 0 and 1; K_TOPT absent and present over integers 0..300 and
//     lists of payload 0..300; K_OPTSTRUCT and K_MAYBELIST absent and
//     present over lists of payload 0..300;
//   - every list of 0..3 K_BYTES children of lengths 0..40 each, bare and
//     inside a list; every list of one-byte items of payload 0..300 and
//     65530..65540, bare and nested one, two and three lists deep;
//   - every transaction type (legacy, EIP-1559, Tempo) over field lists of
//     payload 0..300 and 65530..65540, as a pool item and in EIP-2718 form,
//     and between two small transactions in a block's list;
//   - K_TREE items: encoded lists of payload 0..300 nested one and two
//     deep, strings of length 0..300.
//
// String bytes past the first are a fixed pattern (not enumerated: both
// encoders copy them; only a one-byte string's first byte picks its form).
// Lengths past 65540 (the 3- and 4-byte length headers at 2^16 and 2^24)
// are not covered. Prints "equiv enc_field2: ..." and "equiv
// enc_tx_2718_2: ..." with their case counts and exits 0, or the first
// counterexample (the case number, both lengths) and exits 1.

var ee_ok: [u8; 64] = "equiv enc_field2: enc_field2 == enc_field over ";
var ee_dom: [u8; 96] = "leaf kinds x lengths/values, lists of 0..3, options, txs, trees (";
var ee_end: [u8; 16] = " cases)";
var ee_ok2: [u8; 96] = "equiv enc_tx_2718_2: enc_tx_2718_2 == enc_tx_2718 over every tx type x field lists of payload ";
var ee_dom2: [u8; 64] = "0..300 and 65530..65540 (";
var ee_bad: [u8; 80] = "equiv codec_enc: MISMATCH case kind len/value: ";
var ee_bad2: [u8; 48] = " one-pass len, two-pass len, enc_len: ";
var ee_data: u64;    // arena: string bytes
var ee_tree: u64;    // arena: an encoded item for K_TREE
var ee_old: u64;     // arena: the one-pass encoding
var ee_cases: u64;
var ee_c1: u64;      // the EIP-2718 form's cases
var ee_kind: u64;    // what the case is (printed on a mismatch)
var ee_arg: u64;
var ee_edge: [u64; 4];
const EE_DATA = 262144;

@pre(n <= 96) fn ee_say(w: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 96 {
        let c = 0;
        if w == 0 && i < 64 {
            c = ee_ok[i];
        } else if w == 1 {
            c = ee_dom[i];
        } else if w == 2 && i < 16 {
            c = ee_end[i];
        } else if w == 3 && i < 80 {
            c = ee_bad[i];
        } else if w == 4 && i < 48 {
            c = ee_bad2[i];
        } else if w == 5 {
            c = ee_ok2[i];
        } else if w == 6 && i < 64 {
            c = ee_dom2[i];
        }
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

fn ee_num(v: u64) -> u64 {
    put(' ');
    return put_num(v);
}

// Slot s's fields (a full pool, s = POOL, halts as the store trapped).
fn ee_set(s: u64, kind: FieldKind, v: u64, o: u64, l: u64, p: u64) -> u64 {
    if s >= POOL {
        exit(2);
    }
    pk[s] = kind;
    pv[s] = v;
    po[s] = o;
    pl[s] = l;
    pp[s] = p;
    return s;
}

fn ee_slot(kind: FieldKind, v: u64, o: u64, l: u64, p: u64) -> u64 {
    return ee_set(pool_alloc(1), kind, v, o, l, p);
}

fn ee_pv(s: u64) -> u64 {
    if s >= POOL {
        exit(2);
    }
    return pv[s];
}

// A list of n one-byte items (u64 values below 0x80): an n-byte payload.
@pre(n <= 65540) fn ee_list_n(n: u64) -> u64 {
    let c = pool_alloc(n);
    if c >= POOL || n > POOL - c {
        exit(2);
    }
    let k = 0;
    while k < n fuel 65540 {
        ee_set(c + k, FieldKind.U64, 1 + k % 0x7f, 0, 0, 1);
        k = k + 1;
    }
    return ee_slot(FieldKind.Struct, c, 0, n, 1);
}

// A one-item list holding a copy of slot s.
fn ee_wrap(s: u64) -> u64 {
    if s >= POOL {
        exit(2);
    }
    let c = ee_slot(FieldKind(pk[s]), pv[s], po[s], pl[s], pp[s]);
    return ee_slot(FieldKind.Struct, c, 0, 1, 1);
}

// Slot s both ways (form 1: the EIP-2718 tx forms); halts on a mismatch.
@grant(decode) fn ee_check(s: u64, form: u64) -> u64 {
    enc_init();
    if form == 1 {
        enc_tx_2718(s);
    } else {
        enc_field(DEC_DEP, s);
    }
    let n = wp;
    if wb == 0 || ee_old == 0 || n > ENC_CAP {
        exit(2);
    }
    mem_copy(ee_old, wb, n);
    enc_init();
    if form == 1 {
        enc_tx_2718_2(s);
    } else {
        enc_field2(s);
    }
    ee_cases = wadd(ee_cases, 1);
    if form == 1 {
        ee_c1 = wadd(ee_c1, 1);
    }
    let ok = 1;
    if wb == 0 || ee_old == 0 {
        exit(2);
    }
    if wp != n || mem_eq(wb, ee_old, n) == 0 {
        ok = 0;
    }
    let el = n;
    if form == 0 {
        el = enc_len(DEC_DEP, s);
    }
    if el != n {
        ok = 0;
    }
    if ok == 0 {
        ee_say(3, 80);
        put_num(ee_cases);
        ee_num(ee_kind);
        ee_num(ee_arg);
        ee_say(4, 48);
        put_num(n);
        ee_num(wp);
        ee_num(el);
        put('\n');
        flush();
        exit(1);
    }
    return ok;
}

// A string of kind k, n bytes from ee_data + o, bare and in a list.
fn ee_str(k: FieldKind, o: u64, n: u64) -> u64 {
    ee_kind = k;
    ee_arg = n;
    pn = 1;
    ee_check(ee_slot(k, 0, ee_data + o, n, 1), 0);
    pn = 1;
    ee_check(ee_wrap(ee_slot(k, 0, ee_data + o, n, 1)), 0);
    return 0;
}

// Kind k at length n with every first byte it is checked at: ee_data[o]
// holds the first byte (o = 1 + its value: offsets 1..256 hold 0..255).
fn ee_str_firsts(k: FieldKind, n: u64) -> u64 {
    if n == 0 {
        return ee_str(k, 1, 0);
    }
    if n <= 2 {
        let b = 0;
        while b < 256 fuel 256 {
            ee_str(k, 1 + b, n);
            b = b + 1;
        }
        return 0;
    }
    let e = 0;
    while e < 4 fuel 4 {
        ee_str(k, 1 + ee_edge[e], n);
        e = e + 1;
    }
    return 0;
}

fn ee_strings() -> u64 {
    let kk = 0;
    while kk < 5 fuel 5 {
        let k = FieldKind.Fix;
        if kk == 1 {
            k = FieldKind.Uint;
        } else if kk == 2 {
            k = FieldKind.Bytes;
        } else if kk == 3 {
            k = FieldKind.Sig;
        } else if kk == 4 {
            k = FieldKind.OptFix;
        }
        let n = 0;
        while n <= 1100 fuel 1101 {
            ee_str_firsts(k, n);
            n = n + 1;
        }
        n = 65530;
        while n <= 65540 fuel 11 {
            ee_str_firsts(k, n);
            n = n + 1;
        }
        kk = kk + 1;
    }
    ee_kind = FieldKind.OptFix;
    ee_arg = 0;
    pn = 1;
    ee_check(ee_slot(FieldKind.OptFix, 0, ee_data, 20, 0), 0);
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.OptFix, 0, ee_data, 20, 0)), 0);
    return 0;
}

// An integer of each kind, bare and in a list.
fn ee_int(v: u64) -> u64 {
    ee_arg = v;
    ee_kind = FieldKind.U64;
    pn = 1;
    ee_check(ee_slot(FieldKind.U64, v, 0, 0, 1), 0);
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.U64, v, 0, 0, 1)), 0);
    ee_kind = FieldKind.NzU64;
    pn = 1;
    ee_check(ee_slot(FieldKind.NzU64, v, 0, 0, 1), 0);
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.NzU64, v, 0, 0, 1)), 0);
    ee_kind = FieldKind.Enum;
    pn = 1;
    ee_check(ee_slot(FieldKind.Enum, v, 0, 0, 1), 0);
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.Enum, v, 0, 0, 1)), 0);
    return 0;
}

fn ee_ints() -> u64 {
    let v = 0;
    while v <= 65536 fuel 65537 {
        ee_int(v);
        v = v + 1;
    }
    let k = 0;
    while k < 64 fuel 64 {
        let d = 0;
        while d < 5 fuel 5 {
            ee_int(wsub(wadd(1 << k, d), 2));
            d = d + 1;
        }
        k = k + 1;
    }
    return 0;
}

fn ee_opts() -> u64 {
    ee_kind = FieldKind.Bool;
    ee_arg = 0;
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.Bool, 0, 0, 0, 1)), 0);
    ee_arg = 1;
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.Bool, 1, 0, 0, 1)), 0);
    ee_kind = FieldKind.TOpt;
    ee_arg = 0;
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.TOpt, 0, 0, 0, 0)), 0);
    ee_kind = FieldKind.OptStruct;
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.OptStruct, 0, 0, 0, 0)), 0);
    ee_kind = FieldKind.MaybeList;
    pn = 1;
    ee_check(ee_wrap(ee_slot(FieldKind.MaybeList, 0, 0, 0, 0)), 0);
    let n = 0;
    while n <= 300 fuel 301 {
        ee_arg = n;
        ee_kind = FieldKind.TOpt;
        pn = 1;
        let u = ee_slot(FieldKind.U64, n, 0, 0, 1);
        ee_check(ee_wrap(ee_slot(FieldKind.TOpt, u, 0, 0, 1)), 0);
        pn = 1;
        let l = ee_list_n(n);
        ee_check(ee_wrap(ee_slot(FieldKind.TOpt, l, 0, 0, 1)), 0);
        ee_kind = FieldKind.OptStruct;
        pn = 1;
        l = ee_list_n(n);
        ee_check(ee_wrap(ee_slot(FieldKind.OptStruct, ee_pv(l), 0, n, 1)), 0);
        ee_kind = FieldKind.MaybeList;
        pn = 1;
        l = ee_list_n(n);
        ee_check(ee_wrap(ee_slot(FieldKind.MaybeList, ee_pv(l), 0, n, 1)), 0);
        n = n + 1;
    }
    return 0;
}

// Lists: every 0..3 strings of lengths 0..40 (from ee_data + 0x86: first
// byte 0x85, never the one-byte form); lists of one-byte items nested.
fn ee_lists() -> u64 {
    ee_kind = FieldKind.Struct;
    let nc = 0;
    while nc <= 3 fuel 4 {
        let tot = 1;
        if nc == 1 {
            tot = 41;
        } else if nc == 2 {
            tot = 1681;
        } else if nc == 3 {
            tot = 68921;
        }
        let j = 0;
        let x = 0;
        while x < tot fuel 68921 {
            pn = 1;
            let c = pool_alloc(nc);
            let y = x;
            j = 0;
            while j < nc fuel 3 {
                ee_set(c + j, FieldKind.Bytes, 0, ee_data + 0x86, y % 41, 1);
                y = y / 41;
                j = j + 1;
            }
            ee_arg = nc * 100000 + x;
            let l = ee_slot(FieldKind.Struct, c, 0, nc, 1);
            ee_check(l, 0);
            ee_check(ee_wrap(l), 0);
            x = x + 1;
        }
        nc = nc + 1;
    }
    let j = 0;
    while j < 312 fuel 312 {
        ee_nested(ee_len312(j));
        j = j + 1;
    }
    return 0;
}

// The j-th of the payload lengths 0..300 and 65530..65540.
@total fn ee_len312(j: u64) -> u64 {
    if j <= 300 {
        return j;
    }
    return wadd(65229, j);
}

fn ee_nested(n: u64) -> u64 {
    if n > 65540 {
        exit(2);
    }
    ee_arg = n;
    pn = 1;
    let l = ee_list_n(n);
    ee_check(l, 0);
    ee_check(ee_wrap(l), 0);
    ee_check(ee_wrap(ee_wrap(l)), 0);
    ee_check(ee_wrap(ee_wrap(ee_wrap(l))), 0);
    return 0;
}

// Transactions of each type over field lists of payload n.
fn ee_txs() -> u64 {
    ee_kind = FieldKind.Tx;
    let j = 0;
    while j < 312 fuel 312 {
        let n = ee_len312(j);
        if n > 65540 {
            exit(2);
        }
        ee_arg = n;
        let t = 0;
        while t < 3 fuel 3 {
            let ty = TxType.Legacy;
            if t == 1 {
                ty = TxType.Eip1559;
            } else if t == 2 {
                ty = TxType.Tempo;
            }
            pn = 1;
            let l = ee_list_n(n);
            let x = ee_slot(FieldKind.Tx, l, ty, 1, 1);
            ee_check(x, 0);
            ee_check(x, 1);
            let s0 = ee_list_n(3);
            let s2 = ee_list_n(2);
            let c = ee_slot(FieldKind.Tx, s0, TxType.Tempo, 1, 1);
            ee_slot(FieldKind.Tx, l, ty, 1, 1);
            ee_slot(FieldKind.Tx, s2, TxType.Legacy, 1, 1);
            ee_check(ee_slot(FieldKind.ListOf, c, 0, 3, 1), 0);
            t = t + 1;
        }
        j = j + 1;
    }
    return 0;
}

// Generic trees (K_TREE): nested lists and strings re-encoded item by item.
fn ee_trees() -> u64 {
    ee_kind = FieldKind.Tree;
    if ee_data == 0 || ee_tree == 0 {
        exit(2);
    }
    let n = 0;
    while n <= 300 fuel 301 {
        ee_arg = n;
        let d = 1;
        while d <= 2 fuel 2 {
            pn = 1;
            let l = ee_wrap(ee_list_n(n));
            if d == 2 {
                l = ee_wrap(l);
            }
            enc_init();
            enc_field(DEC_DEP, l);
            mem_copy(ee_tree, wb, wp);
            let tl = wp;
            pn = 1;
            ee_check(ee_wrap(ee_slot(FieldKind.Tree, 0, ee_tree, tl, 1)), 0);
            d = d + 1;
        }
        enc_init();
        enc_str(ee_data + 0x86, n);
        mem_copy(ee_tree, wb, wp);
        let sl = wp;
        pn = 1;
        ee_check(ee_wrap(ee_slot(FieldKind.Tree, 0, ee_tree, sl, 1)), 0);
        n = n + 1;
    }
    return 0;
}

fn main() -> u64 {
    ee_data = nd_alloc(EE_DATA);
    ee_tree = nd_alloc(EE_DATA);
    ee_old = nd_alloc(ENC_CAP);
    if ee_data == 0 || ee_tree == 0 || ee_old == 0 {
        exit(2);
    }
    let i = 0;
    while i < EE_DATA fuel EE_DATA {
        store8(ee_data + i, (i * 31 + 7) & 255);
        i = i + 1;
    }
    // offsets 1..256 hold the bytes 0..255 (each a string's first byte)
    i = 0;
    while i < 256 fuel 256 {
        store8(ee_data + 1 + i, i);
        i = i + 1;
    }
    ee_edge[0] = 0x00;
    ee_edge[1] = 0x7f;
    ee_edge[2] = 0x80;
    ee_edge[3] = 0xff;
    enc_init();
    ee_strings();
    ee_ints();
    ee_opts();
    ee_lists();
    ee_txs();
    ee_trees();
    ee_say(0, 64);
    ee_say(1, 96);
    put_num(wsub(ee_cases, ee_c1));
    ee_say(2, 16);
    put('\n');
    ee_say(5, 96);
    ee_say(6, 64);
    put_num(ee_c1);
    ee_say(2, 16);
    put('\n');
    flush();
    return 0;
}
