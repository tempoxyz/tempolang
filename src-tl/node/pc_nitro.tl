// node pc_nitro.tl: the ZoneVerifier precompile 0x5a56..00 (T13+) for
// the node (lane node2, child "pc"; storage context in node/pc.tl).
// Reference tempoxyz/tempo 123d4f7: crates/precompiles/src/zone_verifier/
// {dispatch,mod,attestation}.rs and crates/nitro-attestation/src/
// {lib,cbor,x509}.rs. verify() binds a zone batch to an AWS Nitro
// attestation: COSE_Sign1 (CBOR) document, X.509 chain from the pinned AWS
// root (ES384 / P-384 + SHA-384 from node/pc_p384.tl), approved PCR0-2,
// timestamp skew, and user_data == the EIP-712 hash of the batch.
// Gas: input cost, then 40000 before parsing and 150000 per signature
// (cabundle + 1) before the cryptographic checks; every failure is false.

const ZV_BASE_GAS = 40000;
const ZV_SIG_GAS = 150000;
const ZV_MAX_DOC = 24576;
const ZV_MAX_PAYLOAD = 16384;
const ZV_MAX_CA = 32;

var zv_inited: u64;
var zv_buf: u64;          // 32 KiB scratch (Sig_structure, EIP-712 encoding)
var zv_w: u64;            // 64 scratch 32/48/64-byte cells
// parsed attestation
var zv_prot: u64;
var zv_prot_n: u64;
var zv_pay: u64;
var zv_pay_n: u64;
var zv_sig: u64;
var zv_ts: u64;
var zv_cert: u64;
var zv_cert_n: u64;
@capacity(ZV_MAX_CA, drop) var zv_ncab: u64;
var zv_cab: [u64; 32];
var zv_cabn: [u64; 32];
var zv_ud: u64;
var zv_ud_n: u64;
var zv_pcr: [u64; 3];     // value address of PCR0..2 (0: absent)
var zv_pcrn: [u64; 3];
// checked certificates (path: cabundle then the leaf)
var zv_pk: [u64; 33];     // 97-byte SEC1 key address
var zv_tbs: [u64; 33];
var zv_tbsn: [u64; 33];
var zv_sg: [u64; 33];     // DER signature
var zv_sgn: [u64; 33];
var zv_iss: [u64; 33];
var zv_issn: [u64; 33];
var zv_sub: [u64; 33];
var zv_subn: [u64; 33];
var zv_plc: [u64; 33];    // path length constraint + 1 (0: none)
var zv_nver: u64;         // attestations fully verified
var zv_xo: [u64; 32];     // extension OIDs seen in the current certificate
var zv_xn: [u64; 32];

@total @once fn zv_init() -> u64 {
    if zv_inited == 1 {
        return 0;
    }
    zv_inited = 1;
    zv_buf = nd_alloc(32768);
    zv_w = nd_alloc(64 * 64);
    return 0;
}

@trusted("word k of zv_w, its init: nd_alloc(64 * 64); k <= 4; before the init zv_w is 0 and the word is below 64 KiB, so a use faults") @span(return, 64) @pre(k <= 4) fn zv_c(k: u64) -> u64 {
    return zv_w + 64 * k;
}

@total fn zv_eqb(a: u64, an: u64, b: u64, bn: u64) -> u64 {
    if an != bn {
        return 0;
    }
    return hd_eq(a, b, an);
}

// ---- CBOR (minicbor profile) -------------------------------------------------

var cb_p: u64;
var cb_e: u64;
var cb_major: u64;
var cb_val: u64;
var cb_indef: u64;

// One item head at cb_p: sets cb_major, cb_val, cb_indef; 0 on error.
fn cb_head() -> u64 {
    let p = cb_p;
    let e = cb_e;
    if p >= e {
        return 0;
    }
    let b = load8(p);
    p = p + 1;
    cb_p = p;
    cb_major = b >> 5;
    let ai = b & 31;
    cb_indef = 0;
    if ai < 24 {
        cb_val = ai;
        return 1;
    }
    if ai == 31 {
        if cb_major == 2 || cb_major == 3 || cb_major == 4 || cb_major == 5 || cb_major == 7 {
            cb_indef = 1;
            cb_val = 0;
            return 1;
        }
        return 0;
    }
    let nb = 0;
    if ai == 24 { nb = 1; }
    if ai == 25 { nb = 2; }
    if ai == 26 { nb = 4; }
    if ai == 27 { nb = 8; }
    if nb == 0 {
        return 0;
    }
    if nb > e - p {                     // cb_p + nb > cb_e
        return 0;
    }
    cb_val = np_be(p, nb);
    cb_p = p + nb;
    return 1;
}

// A definite byte (major 2) or text (major 3) string: sets cb_val = length,
// returns its address or 0.
var cb_sp: u64;
fn cb_str(major: u64) -> u64 {
    if cb_head() == 0 || cb_major != major || cb_indef == 1 {
        return 0;
    }
    let p = cb_p;
    let e = cb_e;
    let v = cb_val;
    if p > e {
        return 0;                       // never: cb_head keeps cb_p <= cb_e
    }
    if v > e - p {
        return 0;
    }
    cb_sp = p;
    cb_p = p + v;
    return 1;
}

// Break byte of an indefinite collection.
fn cb_brk() -> u64 {
    if cb_p < cb_e && load8(cb_p) == 0xff {
        cb_p = cb_p + 1;
        return 1;
    }
    return 0;
}

fn cb_is_null() -> u64 {
    if cb_p < cb_e && load8(cb_p) == 0xf6 {
        cb_p = cb_p + 1;
        return 1;
    }
    return 0;
}

@total @span(p, n) @pre(len >= 2) fn zv_name(p: u64, n: u64, c0: u64, c1: u64, len: u64) -> u64 {
    if n != len {
        return 0;
    }
    return load8(p) == c0 && load8(p + 1) == c1;
}

// AttestationDocument fields of the payload (deny_unknown_fields, required
// fields, duplicate-free); 1 ok.
fn zv_parse_payload() -> u64 {
    cb_p = zv_pay;
    cb_e = zv_pay + zv_pay_n;
    if cb_head() == 0 || cb_major != 5 {
        return 0;
    }
    let indef = cb_indef;
    let left = cb_val;
    let seen = 0;
    zv_ud = 0;
    zv_ud_n = 0;
    zv_ncab = 0;
    zv_pcr[0] = 0; zv_pcr[1] = 0; zv_pcr[2] = 0;
    let mid_n = 0;
    let npcr = 0;
    while 1 fuel 64 {
        if indef == 1 {
            if cb_brk() {
                break;
            }
        } else {
            if left == 0 {
                break;
            }
            left = left - 1;
        }
        if cb_str(3) == 0 {
            return 0;
        }
        let kp = cb_sp;
        let kn = cb_val;
        let f = 0;
        if zv_name(kp, kn, 0x6d, 0x6f, 9) { f = 1; }        // module_id
        else if zv_name(kp, kn, 0x64, 0x69, 6) { f = 2; }   // digest
        else if zv_name(kp, kn, 0x74, 0x69, 9) { f = 3; }   // timestamp
        else if zv_name(kp, kn, 0x70, 0x63, 4) { f = 4; }   // pcrs
        else if zv_name(kp, kn, 0x63, 0x65, 11) { f = 5; }  // certificate
        else if zv_name(kp, kn, 0x63, 0x61, 8) { f = 6; }   // cabundle
        else if zv_name(kp, kn, 0x70, 0x75, 10) { f = 7; }  // public_key
        else if zv_name(kp, kn, 0x75, 0x73, 9) { f = 8; }   // user_data
        else if zv_name(kp, kn, 0x6e, 0x6f, 5) { f = 9; }   // nonce
        if f == 0 {
            return 0;
        }
        // full name check (first two bytes and length matched above)
        if f == 1 && hd_eq(kp, zv_lit(1), 9) == 0 { return 0; }
        if f == 2 && hd_eq(kp, zv_lit(2), 6) == 0 { return 0; }
        if f == 3 && hd_eq(kp, zv_lit(3), 9) == 0 { return 0; }
        if f == 4 && hd_eq(kp, zv_lit(4), 4) == 0 { return 0; }
        if f == 5 && hd_eq(kp, zv_lit(5), 11) == 0 { return 0; }
        if f == 6 && hd_eq(kp, zv_lit(6), 8) == 0 { return 0; }
        if f == 7 && hd_eq(kp, zv_lit(7), 10) == 0 { return 0; }
        if f == 8 && hd_eq(kp, zv_lit(8), 9) == 0 { return 0; }
        if f == 9 && hd_eq(kp, zv_lit(9), 5) == 0 { return 0; }
        let bit = 1 << f;
        if (seen & bit) != 0 {
            return 0;
        }
        seen = seen | bit;
        if f == 1 {
            // module_id: &str (minicbor str() runs str::from_utf8)
            if cb_str(3) == 0 { return 0; }
            if np_abi_utf8(cb_sp, cb_val) == 0 { return 0; }
            mid_n = cb_val;
        } else if f == 2 {
            if cb_str(3) == 0 { return 0; }
            if zv_eqb(cb_sp, cb_val, zv_lit(10), 6) == 0 { return 0; }
        } else if f == 3 {
            if cb_head() == 0 || cb_major != 0 || cb_val == 0 { return 0; }
            zv_ts = cb_val;
        } else if f == 4 {
            if cb_head() == 0 || cb_major != 5 { return 0; }
            let pind = cb_indef;
            let pleft = cb_val;
            let keys0 = 0; let keys1 = 0; let keys2 = 0; let keys3 = 0;
            while 1 fuel 300 {
                if pind == 1 {
                    if cb_brk() { break; }
                } else {
                    if pleft == 0 { break; }
                    pleft = pleft - 1;
                }
                if cb_head() == 0 || cb_major != 0 || cb_val > 255 { return 0; }
                let idx = cb_val;
                let kb = 1 << (idx & 63);
                let dup = 0;
                if idx < 64 { dup = (keys0 & kb) != 0; keys0 = keys0 | kb; }
                else if idx < 128 { dup = (keys1 & kb) != 0; keys1 = keys1 | kb; }
                else if idx < 192 { dup = (keys2 & kb) != 0; keys2 = keys2 | kb; }
                else { dup = (keys3 & kb) != 0; keys3 = keys3 | kb; }
                if dup { return 0; }
                if cb_str(2) == 0 { return 0; }
                if idx >= 32 { npcr = 1000; }
                if cb_val != 32 && cb_val != 48 && cb_val != 64 { npcr = 1000; }
                if idx < 3 {
                    zv_pcr[idx] = cb_sp;
                    zv_pcrn[idx] = cb_val;
                }
                npcr = npcr + 1;
            }
        } else if f == 5 {
            if cb_str(2) == 0 { return 0; }
            zv_cert = cb_sp;
            zv_cert_n = cb_val;
        } else if f == 6 {
            if cb_head() == 0 || cb_major != 4 { return 0; }
            let aind = cb_indef;
            let aleft = cb_val;
            while 1 fuel 40 {
                if aind == 1 {
                    if cb_brk() { break; }
                } else {
                    if aleft == 0 { break; }
                    aleft = aleft - 1;
                }
                if zv_ncab == ZV_MAX_CA { return 0; }
                if cb_str(2) == 0 { return 0; }
                zv_cab[zv_ncab] = cb_sp;
                zv_cabn[zv_ncab] = cb_val;
                zv_ncab = zv_ncab + 1;
            }
        } else {
            if cb_is_null() == 0 {
                if cb_str(2) == 0 { return 0; }
                if f == 7 && (cb_val == 0 || cb_val > 1024) { return 0; }
                if f != 7 && cb_val > 512 { return 0; }
                if f == 8 {
                    zv_ud = cb_sp;
                    zv_ud_n = cb_val;
                }
            }
        }
    }
    if cb_p != cb_e {
        return 0;
    }
    // required fields
    if (seen & 0x7e) != 0x7e {
        return 0;
    }
    if mid_n == 0 || npcr == 0 || npcr >= 1000 {
        return 0;
    }
    if zv_cert_n == 0 || zv_cert_n > 1024 || zv_ncab == 0 {
        return 0;
    }
    let i = 0;
    while i < zv_ncab fuel 32 {
        if zv_cabn[i] == 0 || zv_cabn[i] > 1024 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// parse_attestation: tag 18 (optional), [protected {1: -35}, {}, payload, sig(96)].
fn zv_parse(doc: u64, n: u64) -> u64 {
    cb_p = doc;
    cb_e = doc + n;
    if cb_p < cb_e && (load8(cb_p) >> 5) == 6 {
        if cb_head() == 0 || cb_val != 18 {
            return 0;
        }
    }
    if cb_head() == 0 || cb_major != 4 || cb_indef == 1 || cb_val != 4 {
        return 0;
    }
    if cb_str(2) == 0 {
        return 0;
    }
    zv_prot = cb_sp;
    zv_prot_n = cb_val;
    // unprotected: empty map (definite 0 or indefinite with break)
    if cb_head() == 0 || cb_major != 5 {
        return 0;
    }
    if cb_indef == 1 {
        if cb_brk() == 0 {
            return 0;
        }
    } else if cb_val != 0 {
        return 0;
    }
    if cb_str(2) == 0 {
        return 0;
    }
    zv_pay = cb_sp;
    zv_pay_n = cb_val;
    if cb_str(2) == 0 {
        return 0;
    }
    zv_sig = cb_sp;
    let sn = cb_val;
    if cb_p != cb_e {
        return 0;
    }
    // protected header {1: -35}
    let sp = cb_p;
    let se = cb_e;
    cb_p = zv_prot;
    cb_e = zv_prot + zv_prot_n;
    if cb_head() == 0 || cb_major != 5 || cb_indef == 1 || cb_val != 1 {
        return 0;
    }
    if cb_head() == 0 || cb_major != 0 || cb_val != 1 {
        return 0;
    }
    if cb_head() == 0 || cb_major != 1 || cb_val != 34 {
        return 0;
    }
    if cb_p != cb_e {
        return 0;
    }
    cb_p = sp;
    cb_e = se;
    if zv_pay_n == 0 || zv_pay_n > ZV_MAX_PAYLOAD || sn != 96 {
        return 0;
    }
    return zv_parse_payload();
}

// ASCII field names and constants as byte strings (zv_lit(k)).
var zv_lits: u64;
@once fn zv_lit(k: u64) -> u64 {
    if zv_lits == 0 {
        zv_lits = nd_alloc(16 * 12);
        zv_put_s(0, 0x6d6f64756c655f69, 0x6400000000000000);  // module_id
        zv_put_s(1, 0x6d6f64756c655f69, 0x6400000000000000);
        zv_put_s(2, 0x6469676573740000, 0);                   // digest
        zv_put_s(3, 0x74696d657374616d, 0x7000000000000000);  // timestamp
        zv_put_s(4, 0x7063727300000000, 0);                   // pcrs
        zv_put_s(5, 0x6365727469666963, 0x6174650000000000);  // certificate
        zv_put_s(6, 0x636162756e646c65, 0);                   // cabundle
        zv_put_s(7, 0x7075626c69635f6b, 0x6579000000000000);  // public_key
        zv_put_s(8, 0x757365725f646174, 0x6100000000000000);  // user_data
        zv_put_s(9, 0x6e6f6e6365000000, 0);                   // nonce
        zv_put_s(10, 0x5348413338340000, 0);                  // SHA384
        zv_put_s(11, 0x5369676e61747572, 0x6531000000000000); // Signature1
    }
    return zv_lits + 16 * k;
}

fn zv_put_s(k: u64, a: u64, b: u64) -> u64 {
    hd_put64be(zv_lits + 16 * k, a);
    hd_put64be(zv_lits + 16 * k + 8, b);
    return 0;
}

// ---- DER (x509-cert profile) -------------------------------------------------

var dr_p: u64;
var dr_e: u64;
var dr_cp: u64;     // content of the last element
var dr_cn: u64;
var dr_tag: u64;

// Next element at dr_p (single-byte tag, minimal definite length): sets
// dr_tag, dr_cp, dr_cn and advances dr_p past it; 0 on error.
fn dr_next() -> u64 {
    let q = dr_p;
    let e = dr_e;
    if q > e {                          // dr_p + 2 > dr_e
        return 0;
    }
    if 2 > e - q {
        return 0;
    }
    dr_tag = load8(q);
    if (dr_tag & 31) == 31 {
        return 0;
    }
    let l = load8(q + 1);
    let p = q + 2;
    let n = 0;
    if l < 128 {
        n = l;
    } else {
        let nb = l & 127;
        if nb == 0 || nb > 2 {
            return 0;
        }
        if nb > e - p {                 // p + nb > dr_e
            return 0;
        }
        n = np_be(p, nb);
        if load8(p) == 0 {
            return 0;
        }
        if nb == 1 && n < 128 {
            return 0;
        }
        p = p + nb;
    }
    if n > e - p {
        return 0;
    }
    dr_cp = p;
    dr_cn = n;
    dr_p = p + n;
    return 1;
}

fn dr_expect(tag: u64) -> u64 {
    if dr_next() == 0 || dr_tag != tag {
        return 0;
    }
    return 1;
}

// Minimal positive INTEGER content (UintRef): sets dr_cp/dr_cn to the
// magnitude without the sign byte; 0 if negative or non-minimal.
fn dr_uint() -> u64 {
    if dr_expect(2) == 0 || dr_cn == 0 {
        return 0;
    }
    if load8(dr_cp) >= 0x80 {
        return 0;
    }
    if load8(dr_cp) == 0 {
        if dr_cn == 1 {
            return 1;
        }
        if load8(dr_cp + 1) < 0x80 {
            return 0;
        }
        dr_cp = dr_cp + 1;
        dr_cn = dr_cn - 1;
    }
    return 1;
}

// Unix seconds of a UTCTime / GeneralizedTime content (Z form), or TP_MAX.
fn zv_time(tag: u64, p: u64, n: u64) -> u64 {
    let y = 0;
    let q = p;
    if tag == 0x17 && n == 13 {
        y = zv_dd(q);
        if y >= 50 { y = y + 1900; } else { y = y + 2000; }
        q = q + 2;
    } else if tag == 0x18 && n == 15 {
        y = zv_dd(q) * 100 + zv_dd(q + 2);
        q = q + 4;
    } else {
        return TP_MAX;
    }
    if load8(p + n - 1) != 0x5a {
        return TP_MAX;
    }
    let mo = zv_dd(q);
    let d = zv_dd(q + 2);
    let h = zv_dd(q + 4);
    let mi = zv_dd(q + 6);
    let s = zv_dd(q + 8);
    if mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59 {
        return TP_MAX;
    }
    // days from civil (Howard Hinnant)
    let yy = y;
    if mo <= 2 { yy = yy - 1; }
    let era = yy / 400;
    let yoe = yy - era * 400;
    let mp = (mo + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    return days * 86400 + h * 3600 + mi * 60 + s;
}

@total @span(p, 2) fn zv_dd(p: u64) -> u64 {
    let a = load8(p);
    let b = load8(p + 1);
    if a < 48 || a > 57 || b < 48 || b > 57 {
        return 1000;
    }
    return (a - 48) * 10 + (b - 48);
}

// OID content equality against a constant (zv_oid(k)).
var zv_oids: u64;
@once fn zv_oid(k: u64) -> u64 {
    if zv_oids == 0 {
        zv_oids = arena_alloc(16 * 5);
        // 0 ecdsa-with-SHA384 2a8648ce3d040303 (8)
        hd_put64be(zv_oids, 0x2a8648ce3d040303);
        // 1 id-ecPublicKey 2a8648ce3d0201 (7)
        hd_put64be(zv_oids + 16, 0x2a8648ce3d020100);
        // 2 secp384r1 2b81040022 (5)
        hd_put64be(zv_oids + 32, 0x2b81040022000000);
        // 3 basicConstraints 551d13 (3), 4 keyUsage 551d0f (3)
        hd_put64be(zv_oids + 48, 0x551d130000000000);
        hd_put64be(zv_oids + 64, 0x551d0f0000000000);
    }
    return zv_oids + 16 * k;
}

fn zv_oid_is(p: u64, n: u64, k: u64) -> u64 {
    let len = 8;
    if k == 1 { len = 7; }
    if k == 2 { len = 5; }
    if k >= 3 { len = 3; }
    return zv_eqb(p, n, zv_oid(k), len);
}

// AlgorithmIdentifier content is exactly OID ecdsa-with-SHA384 (no params).
fn zv_alg_ok(p: u64, n: u64) -> u64 {
    let sp = dr_p;
    let se = dr_e;
    dr_p = p;
    dr_e = wadd(p, n);
    let ok = dr_expect(6) && zv_oid_is(dr_cp, dr_cn, 0) && dr_p == dr_e;
    dr_p = sp;
    dr_e = se;
    return ok;
}

// check_certificate(der, index i, ca = 1 / leaf = 0) at block time now.
fn zv_cert_check(der: u64, n: u64, i: u64, ca: u64, now: u64) -> u64 {
    dr_p = der;
    dr_e = der + n;
    if dr_expect(0x30) == 0 || dr_p != dr_e {
        return 0;
    }
    let ce = dr_cp + dr_cn;
    dr_p = dr_cp;
    dr_e = ce;
    // tbsCertificate (raw DER kept for the signature digest)
    let tbs_start = dr_p;
    if dr_expect(0x30) == 0 {
        return 0;
    }
    zv_tbs[i] = tbs_start;
    zv_tbsn[i] = dr_p - tbs_start;
    let tcp = dr_cp;
    let te = dr_cp + dr_cn;
    // signatureAlgorithm (outer) and signatureValue
    if dr_expect(0x30) == 0 || zv_alg_ok(dr_cp, dr_cn) == 0 {
        return 0;
    }
    let oalg = dr_cp;
    let oalgn = dr_cn;
    if dr_expect(0x03) == 0 || dr_cn < 2 || load8(dr_cp) != 0 || dr_p != dr_e {
        return 0;
    }
    zv_sg[i] = dr_cp + 1;
    zv_sgn[i] = dr_cn - 1;
    // inside tbs
    dr_p = tcp;
    dr_e = te;
    // [0] EXPLICIT version v3
    if dr_expect(0xa0) == 0 || dr_cn != 3 || load8(dr_cp) != 2 || load8(dr_cp + 1) != 1 || load8(dr_cp + 2) != 2 {
        return 0;
    }
    // serialNumber
    if dr_expect(2) == 0 || dr_cn == 0 || dr_cn > 21 {
        return 0;
    }
    // signature (inner) == outer
    if dr_expect(0x30) == 0 || zv_alg_ok(dr_cp, dr_cn) == 0 || zv_eqb(dr_cp, dr_cn, oalg, oalgn) == 0 {
        return 0;
    }
    // issuer
    let ip = dr_p;
    if dr_expect(0x30) == 0 {
        return 0;
    }
    zv_iss[i] = ip;
    zv_issn[i] = dr_p - ip;
    // validity
    if dr_expect(0x30) == 0 {
        return 0;
    }
    let vp = dr_p;
    dr_p = dr_cp;
    let ve = dr_cp + dr_cn;
    let se = dr_e;
    dr_e = ve;
    if dr_next() == 0 {
        return 0;
    }
    let nb = zv_time(dr_tag, dr_cp, dr_cn);
    if dr_next() == 0 || dr_p != ve {
        return 0;
    }
    let na = zv_time(dr_tag, dr_cp, dr_cn);
    if nb == TP_MAX || na == TP_MAX || now < nb || now > na {
        return 0;
    }
    dr_p = vp;
    dr_e = se;
    // subject
    let sp = dr_p;
    if dr_expect(0x30) == 0 {
        return 0;
    }
    zv_sub[i] = sp;
    zv_subn[i] = dr_p - sp;
    // subjectPublicKeyInfo
    if dr_expect(0x30) == 0 {
        return 0;
    }
    let kp = dr_p;
    let ke = dr_cp + dr_cn;
    dr_p = dr_cp;
    dr_e = ke;
    if dr_expect(0x30) == 0 {
        return 0;
    }
    let ap = dr_p;
    dr_p = dr_cp;
    dr_e = dr_cp + dr_cn;
    if dr_expect(6) == 0 || zv_oid_is(dr_cp, dr_cn, 1) == 0 {
        return 0;
    }
    if dr_expect(6) == 0 || zv_oid_is(dr_cp, dr_cn, 2) == 0 || dr_p != dr_e {
        return 0;
    }
    dr_p = ap;
    dr_e = ke;
    if dr_expect(3) == 0 || dr_cn != 98 || load8(dr_cp) != 0 || load8(dr_cp + 1) != 4 || dr_p != ke {
        return 0;
    }
    zv_pk[i] = dr_cp + 1;
    dr_p = kp;
    dr_e = te;
    // optional [1] / [2] unique ids, [3] extensions
    let bc_seen = 0;
    let bc_crit = 0;
    let bc_ca = 0;
    let bc_plc = 0;
    let ku_seen = 0;
    let ku_bits = 0;
    zv_plc[i] = 0;
    while dr_p < te fuel 4 {
        if dr_next() == 0 {
            return 0;
        }
        if dr_tag == 0xa3 {
            let xe = dr_cp + dr_cn;
            dr_p = dr_cp;
            dr_e = xe;
            if dr_expect(0x30) == 0 || dr_p != xe {
                return 0;
            }
            let le = dr_cp + dr_cn;
            dr_p = dr_cp;
            dr_e = le;
            let nx = 0;
            while dr_p < le fuel 32 {
                if dr_expect(0x30) == 0 {
                    return 0;
                }
                let ne = dr_p;
                dr_p = dr_cp;
                dr_e = dr_cp + dr_cn;
                let ee = dr_e;
                if dr_expect(6) == 0 {
                    return 0;
                }
                let op = dr_cp;
                let on = dr_cn;
                let j = 0;
                while j < nx fuel 32 {
                    if zv_eqb(op, on, zv_xo[j], zv_xn[j]) {
                        return 0;
                    }
                    j = j + 1;
                }
                if nx == 32 {
                    return 0;
                }
                zv_xo[nx] = op;
                zv_xn[nx] = on;
                nx = nx + 1;
                let crit = 0;
                if dr_next() == 0 {
                    return 0;
                }
                if dr_tag == 1 {
                    if dr_cn != 1 || load8(dr_cp) != 0xff {
                        return 0;
                    }
                    crit = 1;
                    if dr_next() == 0 {
                        return 0;
                    }
                }
                if dr_tag != 4 || dr_p != ee {
                    return 0;
                }
                let vp2 = dr_cp;
                let vn2 = dr_cn;
                let isbc = zv_oid_is(op, on, 3);
                let isku = zv_oid_is(op, on, 4);
                if crit == 1 && isbc == 0 && isku == 0 {
                    return 0;
                }
                if isbc {
                    bc_seen = 1;
                    bc_crit = crit;
                    dr_p = vp2;
                    dr_e = vp2 + vn2;
                    if dr_expect(0x30) == 0 || dr_p != dr_e {
                        return 0;
                    }
                    let be = dr_cp + dr_cn;
                    dr_p = dr_cp;
                    dr_e = be;
                    if dr_p < be && load8(dr_p) == 1 {
                        dr_next();
                        if dr_cn != 1 || load8(dr_cp) != 0xff {
                            return 0;
                        }
                        bc_ca = 1;
                    }
                    if dr_p < be {
                        if dr_uint() == 0 || dr_cn > 1 {
                            return 0;
                        }
                        bc_plc = 1 + load8(dr_cp);
                    }
                    if dr_p != be {
                        return 0;
                    }
                }
                if isku {
                    ku_seen = 1;
                    dr_p = vp2;
                    dr_e = vp2 + vn2;
                    if dr_expect(3) == 0 || dr_p != dr_e || dr_cn < 2 || load8(dr_cp) > 7 {
                        return 0;
                    }
                    ku_bits = load8(dr_cp + 1);
                }
                dr_p = ne;
                dr_e = le;
            }
            dr_p = xe;
            dr_e = te;
        } else if dr_tag != 0x81 && dr_tag != 0x82 && dr_tag != 0xa1 && dr_tag != 0xa2 {
            return 0;
        }
    }
    if dr_p != te {
        return 0;
    }
    if ca == 1 {
        if bc_seen == 0 || bc_crit == 0 || bc_ca == 0 {
            return 0;
        }
        if ku_seen == 0 || (ku_bits & 0x04) == 0 {
            return 0;
        }
        zv_plc[i] = bc_plc;
    } else {
        if bc_seen == 1 && (bc_ca == 1 || bc_plc != 0) {
            return 0;
        }
        if ku_seen == 0 || (ku_bits & 0x80) == 0 {
            return 0;
        }
    }
    // signature DER shape: SEQ { INTEGER r, INTEGER s }, each 1..48 bytes
    dr_p = zv_sg[i];
    dr_e = zv_sg[i] + zv_sgn[i];
    if dr_expect(0x30) == 0 || dr_p != dr_e {
        return 0;
    }
    dr_p = dr_cp;
    if dr_uint() == 0 || dr_cn > 48 {
        return 0;
    }
    if dr_uint() == 0 || dr_cn > 48 || dr_p != dr_e {
        return 0;
    }
    return 1;
}

// DER ECDSA signature -> 48-byte r and s (left-padded) into r48 / s48.
fn zv_der_rs(sig: u64, n: u64, r48: u64, s48: u64) -> u64 {
    dr_p = sig;
    dr_e = sig + n;
    dr_expect(0x30);
    dr_p = dr_cp;
    dr_uint();
    hd_zero(r48, 48);
    hd_copy(r48 + 48 - dr_cn, dr_cp, dr_cn);
    dr_uint();
    hd_zero(s48, 48);
    hd_copy(s48 + 48 - dr_cn, dr_cp, dr_cn);
    return 0;
}

// validate_chain + the document signature (verify_parsed); 1 valid.
fn zv_verify_parsed(now: u64) -> u64 {
    // cabundle[0] is the pinned AWS Nitro root (533 bytes; keccak256 compared)
    if zv_cabn[0] != 533 {
        return 0;
    }
    let h = zv_c(0);
    keccak256(zv_cab[0], 533, h);
    if np_be(h, 8) != 0x311d96fcd5c5e0cc || np_be(h + 8, 8) != 0xf72ef548e2ea7d4c || np_be(h + 16, 8) != 0x0cd53ad7c4cc49e6 || np_be(h + 24, 8) != 0x7471aed41d61f185 {
        return 0;
    }
    let i = 0;
    while i < zv_ncab fuel 32 {
        if zv_cert_check(zv_cab[i], zv_cabn[i], i, 1, now) == 0 {
            return 0;
        }
        i = i + 1;
    }
    if zv_cert_check(zv_cert, zv_cert_n, zv_ncab, 0, now) == 0 {
        return 0;
    }
    let np = zv_ncab + 1;
    let c = 1;
    while c < np fuel 33 {
        if zv_eqb(zv_iss[c], zv_issn[c], zv_sub[c - 1], zv_subn[c - 1]) == 0 {
            return 0;
        }
        c = c + 1;
    }
    let a = 0;
    while a < zv_ncab fuel 32 {
        if zv_plc[a] != 0 {
            let below = 0;
            let b = a + 1;
            while b < zv_ncab fuel 32 {
                if zv_eqb(zv_sub[b], zv_subn[b], zv_iss[b], zv_issn[b]) == 0 {
                    below = below + 1;
                }
                b = b + 1;
            }
            if below > zv_plc[a] - 1 {
                return 0;
            }
        }
        a = a + 1;
    }
    let dg = zv_c(1);
    let r48 = zv_c(2);
    let s48 = zv_c(3);
    c = 1;
    while c < np fuel 33 {
        sha384(zv_tbs[c], zv_tbsn[c], dg);
        zv_der_rs(zv_sg[c], zv_sgn[c], r48, s48);
        let pk = zv_pk[c - 1];
        if p384_verify(dg, r48, s48, pk + 1, pk + 49) != 0 {
            return 0;
        }
        c = c + 1;
    }
    // Sig_structure ["Signature1", protected, h'', payload]
    let b = zv_buf;
    let p = b;
    store8(p, 0x84);
    store8(p + 1, 0x6a);
    hd_copy(p + 2, zv_lit(11), 10);
    p = p + 12;
    p = zv_bhead(p, zv_prot_n);
    hd_copy(p, zv_prot, zv_prot_n);
    p = p + zv_prot_n;
    store8(p, 0x40);
    p = p + 1;
    p = zv_bhead(p, zv_pay_n);
    hd_copy(p, zv_pay, zv_pay_n);
    p = p + zv_pay_n;
    sha384(b, p - b, dg);
    let lk = zv_pk[zv_ncab];
    if p384_verify(dg, zv_sig, zv_sig + 48, lk + 1, lk + 49) != 0 {
        return 0;
    }
    return 1;
}

// CBOR byte-string head for length n at p; returns the end.
@total @span(p, 3) fn zv_bhead(p: u64, n: u64) -> u64 {
    if n < 24 {
        store8(p, 0x40 + n);
        return p + 1;
    }
    if n < 256 {
        store8(p, 0x58);
        store8(p + 1, n);
        return p + 2;
    }
    store8(p, 0x59);
    store8(p + 1, (n >> 8) & 255);
    store8(p + 2, n & 255);
    return p + 3;
}

// APPROVED_PCRS at T13 (pcrs.json): PCR0, PCR1, PCR2.
var zv_pcrs: u64;
@once fn zv_pcr_ok() -> u64 {
    if zv_pcrs == 0 {
        zv_pcrs = arena_alloc(144);
        let q = zv_pcrs;
        hd_put64be(q, 0xd64354677406bfda); hd_put64be(q + 8, 0x618e6f694528eec9); hd_put64be(q + 16, 0xe96c967296a40212);
        hd_put64be(q + 24, 0x49ad0153234f10f9); hd_put64be(q + 32, 0x5861cd13509fbb72); hd_put64be(q + 40, 0x40f7a6d38ce69302);
        hd_put64be(q + 48, 0x0cfa8adbf2c8842a); hd_put64be(q + 56, 0xffa4e9d2bf3cd59b); hd_put64be(q + 64, 0xa3782c538ca5086c);
        hd_put64be(q + 72, 0x203d2382ed8b9945); hd_put64be(q + 80, 0xf289537c86dcbe52); hd_put64be(q + 88, 0xac85057e8895fdbd);
        hd_put64be(q + 96, 0x7cde50b7d313a691); hd_put64be(q + 104, 0xc03106281a84f6ae); hd_put64be(q + 112, 0x3c7bcdcffc8063bd);
        hd_put64be(q + 120, 0x1729d5f4969f535c); hd_put64be(q + 128, 0x508553c7102475bc); hd_put64be(q + 136, 0x1f02b97432ab56b9);
    }
    if gas_tempo < Fork.T13 {
        return 0;
    }
    let k = 0;
    while k < 3 fuel 3 {
        if zv_pcr[k] == 0 || zv_eqb(zv_pcr[k], zv_pcrn[k], zv_pcrs + 48 * k, 48) == 0 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// The Nitro checks of a non-empty proof under the Nitro configuration (the
// call's arguments at inp + 4): np_flag, and their gas (verify_with_policy
// past its configuration checks).
fn zv_attest(inp: u64, cfg: u64, cfgn: u64, proof: u64, proofn: u64) -> u64 {
    np_flag = 0;
    let now = load64(np_env + BE_TIMESTAMP);
    if proofn > ZV_MAX_DOC {
        return NP_OK;
    }
    let r = np_use(ZV_BASE_GAS);
    if r != NP_OK {
        return r;
    }
    if zv_parse(proof, proofn) == 0 {
        return NP_OK;
    }
    r = np_use((zv_ncab + 1) * ZV_SIG_GAS);
    if r != NP_OK {
        return r;
    }
    if zv_verify_parsed(now) == 0 {
        return NP_OK;
    }
    zv_nver = zv_nver + 1;
    if zv_pcr_ok() == 0 {
        return NP_OK;
    }
    let maxts = now * 1000 + 300000;
    if zv_ts > maxts || zv_ud_n != 32 {
        return NP_OK;
    }
    // EIP-712 hashStruct(NitroBatchAttestation)
    let b = zv_buf;
    hd_put64be(b, 0xb6f39555cba9bf38);
    hd_put64be(b + 8, 0x842c669ea0c90bca);
    hd_put64be(b + 16, 0x6aad793881d75a00);
    hd_put64be(b + 24, 0x34e33352fbecb25e);
    np_u64_32(b + 32, load64(np_env + BE_CHAIN_ID));
    hd_zero(b + 64, 32);
    store8(b + 76, 0x5a);
    store8(b + 77, 0x56);
    hd_copy(b + 96, inp + 4, 15 * 32);
    keccak256(cfg, cfgn, b + 96 + 15 * 32);
    let cm = zv_c(4);
    keccak256(b, 19 * 32, cm);
    np_flag = hd_eq(cm, zv_ud, 32);
    return NP_OK;
}

// The call for the generated module (pc_lg_zone_verifier.tl, from
// examples/precompiles/zone_verifier.tl), for its host.
var zv_inp: u64;
var zv_n: u64;
var zv_c20: u64;

// 0x5a56.. ZoneVerifier: verify's calldata past the cap (a proof longer
// than MAX_DOCUMENT_SIZE) answers false after its input cost, before
// decoding; the rest is the generated module's.
fn np_zv_abi(caller20: u64, inp: u64, n: u64) -> u64 {
    zv_init();
    if n > 4 + 17 * 32 + 64 + 32 + ZV_MAX_DOC && np_be(inp, 4) == 0xebb2ddc9 {
        let r = np_use(np_input_cost(n));
        if r != NP_OK {
            return r;
        }
        return np_ret64(0);
    }
    zv_inp = inp;
    zv_n = n;
    zv_c20 = caller20;
    return tlg_zone_verifier_abi(caller20, inp, n);
}

// The generated verify's host, after np_abi_ok decoded the call (strict
// from T11, and the verifier is T13+): its inputs, portal_of
// (portal_address(zoneId), the 0x5ad0 prefix and the zone id), the
// configuration and proof flags, and attested, the Nitro checks with their
// gas, run only when verify reads it.
fn np_zv_host(a: u64) -> u64 {
    let inp = zv_inp;
    np_arg_bytes(inp, zv_n, 15);
    let cfg = np_dp;
    let cfgn = np_dn;
    np_arg_bytes(inp, zv_n, 16);
    let p = bufaddr(tlg_zone_verifier_in_portal_of);
    hd_zero(p, 20);
    store8(p, 0x5a);
    store8(p + 1, 0xd0);
    hd_put64be(p + 12, load64(a + 32));
    let nitro = cfgn == 1 && load8(cfg) == 1;
    tlg_zone_verifier_in_config_nitro = nitro;
    tlg_zone_verifier_in_config_no_proof = cfgn == 1 && load8(cfg) == 2;
    tlg_zone_verifier_in_proof_empty = np_dn == 0;
    tlg_zone_verifier_in_attested = 0;
    if nitro && np_dn != 0 && hd_eq(p, zv_c20, 20) == 1 {
        let r = zv_attest(inp, cfg, cfgn, np_dp, np_dn);
        if r != NP_OK {
            return r;
        }
        tlg_zone_verifier_in_attested = np_flag;
    }
    return NP_OK;
}

@legacy;
