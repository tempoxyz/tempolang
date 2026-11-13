// BLS12-381 test driver: reads vector lines "op tok tok ..." (hex tokens)
// from stdin, runs op on the inputs and compares with the expected tokens
// on the same line; prints "fail <line> <op>" per mismatch and
// "pass <n> fail <m>" at the end. Build:
//   tlc build0 src-tl/rt.tl src-tl/crypto/bls12381_consts.tl
//     src-tl/crypto/bls12381_fp.tl src-tl/crypto/bls12381_tower.tl
//     src-tl/crypto/bls12381_curve.tl src-tl/crypto/bls12381_pairing.tl
//     src-tl/crypto/drivers/bls_test.tl -o bls_test

const D_RAW = 4096;
const D_IN = 5120;
const D_OUT = 6144;
const D_TMP = 7168;

var pos: u64;
var ntok: u64;
var n_pass: u64;
var n_fail: u64;
var bt_addr: [u64; 16];
var bt_len: [u64; 16];
var nbt: u64;
var d_bytes: u64;
var d_bpos: u64;
var d_xout: u64;

// Parse the line at pos into raw slots D_RAW.. and Montgomery D_IN..;
// returns the op (first token) or 0 at end of input.
fn read_line() -> u64 {
    ntok = 0;
    nbt = 0;
    d_bpos = d_bytes;
    let op = 0;
    let first = 1;
    while pos < len fuel 1048576 {
        let c = src[pos];
        if c == 35 && first == 1 {
            while pos < len && src[pos] != 10 fuel 1048576 {
                pos = pos + 1;
            }
            continue;
        }
        if c == 10 {
            pos = pos + 1;
            if first == 0 {
                return op;
            }
            continue;
        }
        if c == 32 {
            pos = pos + 1;
            continue;
        }
        if c == 35 && first == 0 {
            pos = pos + 1;
            bt_addr[nbt] = d_bpos;
            let nb = 0;
            while pos + 1 < len && hexval(src[pos]) < 16 fuel 1048576 {
                store8(d_bpos, hexval(src[pos]) * 16 + hexval(src[pos + 1]));
                d_bpos = d_bpos + 1;
                nb = nb + 1;
                pos = pos + 2;
            }
            bt_len[nbt] = nb;
            nbt = nbt + 1;
            continue;
        }
        if first == 1 {
            op = 0;
            while pos < len && hexval(src[pos]) < 16 fuel 32 {
                op = op * 16 + hexval(src[pos]);
                pos = pos + 1;
            }
            first = 0;
            continue;
        }
        let s = D_RAW + ntok;
        fp_zero_raw(s);
        while pos < len && hexval(src[pos]) < 16 fuel 200 {
            fp_push_hex(s, hexval(src[pos]));
            pos = pos + 1;
        }
        ct_fp_to_mont(D_IN + ntok, s);
        ntok = ntok + 1;
    }
    if first == 0 {
        return op;
    }
    return 0;
}

// Compare n Fp slots at D_OUT with the expected at D_IN + off.
fn check_out(off: u64, n: u64) -> u64 {
    let ok = 1;
    let i = 0;
    while i < n fuel 64 {
        ok = ok & ct_fp_eq(D_OUT + i, D_IN + off + i);
        i = i + 1;
    }
    return ok;
}

fn check_raw(off: u64, n: u64) -> u64 {
    let ok = 1;
    let i = 0;
    while i < n fuel 64 {
        ok = ok & ct_fp_eq(D_OUT + i, D_RAW + off + i);
        i = i + 1;
    }
    return ok;
}

fn run_op(op: u64) -> u64 {
    let a = D_IN;
    let o = D_OUT;
    if op == 1 { ct_fp_add(o, a, a + 1); return check_out(2, 1); }
    if op == 2 { ct_fp_sub(o, a, a + 1); return check_out(2, 1); }
    if op == 3 { ct_fp_mul(o, a, a + 1); return check_out(2, 1); }
    if op == 4 { ct_fp_inv(o, a); return check_out(1, 1); }
    if op == 5 { ct_fp_sqrt_cand(o, a); return check_out(1, 1); }
    if op == 6 { ct_fp2_mul(o, a, a + 2); return check_out(4, 2); }
    if op == 7 { ct_fp2_inv(o, a); return check_out(2, 2); }
    if op == 8 { ct_fp2_sqr(o, a); return check_out(2, 2); }
    if op == 9 { ct_fp6_mul(o, a, a + 6); return check_out(12, 6); }
    if op == 10 { ct_fp6_inv(o, a); return check_out(6, 6); }
    if op == 11 { ct_fp12_mul(o, a, a + 12); return check_out(24, 12); }
    if op == 12 { ct_fp12_sqr(o, a); return check_out(12, 12); }
    if op == 13 { ct_fp12_inv(o, a); return check_out(12, 12); }
    if op == 14 { ct_fp12_frob(o, a, 1); return check_out(12, 12); }
    if op == 15 { ct_fp12_frob(o, a, 2); return check_out(12, 12); }
    if op == 16 { ct_fp12_frob(o, a, 3); return check_out(12, 12); }
    return run_op2(op);
}

fn main() -> u64 {
    bls_init();
    curve_init();
    pairing_init();
    h2c_init();
    d_bytes = arena_alloc(1048576);
    d_xout = arena_alloc(8192);
    read_all();
    pos = 0;
    let line = 0;
    while 1 fuel 1048576 {
        let op = read_line();
        if op == 0 {
            break;
        }
        line = line + 1;
        if run_op(op) == 1 {
            n_pass = n_pass + 1;
        } else {
            n_fail = n_fail + 1;
            put('f'); put('a'); put('i'); put('l'); put(' ');
            put_num(line); put(' '); put_num(op); put(10);
        }
    }
    put('p'); put('a'); put('s'); put('s'); put(' ');
    put_num(n_pass);
    put(' '); put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(n_fail);
    put(10);
    flush();
    return n_fail != 0;
}

fn rawv(i: u64) -> u64 {
    return fe[(D_RAW + i) * NL];
}

fn same_out(i: u64, n: u64, inf: u64, infi: u64) -> u64 {
    let ok = check_out(i, n);
    if inf != rawv(infi) {
        return 0;
    }
    return ok;
}

fn run_op2(op: u64) -> u64 {
    let a = D_IN;
    let o = D_OUT;
    let t = D_TMP;
    let r = D_RAW;
    if op == 17 {
        ct_g1_from_affine(t, a);
        ct_g1_from_affine(t + 3, a + 2);
        ct_g1_add(t, t, t + 3);
        return same_out(4, 2, ct_g1_to_affine(o, t), 6);
    }
    if op == 18 {
        ct_g1_from_affine(t, a);
        ct_g1_dbl(t, t);
        return same_out(2, 2, ct_g1_to_affine(o, t), 4);
    }
    if op == 19 {
        ct_g1_from_affine(t, a);
        ct_g1_mul(t, t, r + 2);
        return same_out(3, 2, ct_g1_to_affine(o, t), 5);
    }
    if op == 20 {
        ct_g2_from_affine(t, a);
        ct_g2_from_affine(t + 6, a + 4);
        ct_g2_add(t, t, t + 6);
        return same_out(8, 4, ct_g2_to_affine(o, t), 12);
    }
    if op == 21 {
        ct_g2_from_affine(t, a);
        ct_g2_dbl(t, t);
        return same_out(4, 4, ct_g2_to_affine(o, t), 8);
    }
    if op == 22 {
        ct_g2_from_affine(t, a);
        ct_g2_mul(t, t, r + 4);
        return same_out(5, 4, ct_g2_to_affine(o, t), 9);
    }
    if op == 23 {
        let c = g1_decompress(o, r);
        if c != rawv(1) {
            return 0;
        }
        if c == 0 {
            return 1;
        }
        return check_out(2, 2);
    }
    if op == 24 {
        g1_compress(o, a, rawv(2));
        return check_raw(3, 1);
    }
    if op == 25 {
        let c = g2_decompress(o, r);
        if c != rawv(2) {
            return 0;
        }
        if c == 0 {
            return 1;
        }
        return check_out(3, 4);
    }
    if op == 26 {
        g2_compress(o, a, rawv(4));
        return check_raw(5, 2);
    }
    if op == 27 {
        let ok = g1_on_curve(a);
        ct_g1_from_affine(t, a);
        if ok == 1 {
            ok = g1_in_subgroup(t);
        }
        return ok == rawv(2);
    }
    if op == 28 {
        let ok = g2_on_curve(a);
        ct_g2_from_affine(t, a);
        if ok == 1 {
            ok = g2_in_subgroup(t);
        }
        return ok == rawv(4);
    }
    return run_op3(op);
}

fn run_op3(op: u64) -> u64 {
    let a = D_IN;
    let o = D_OUT;
    let t = D_TMP;
    let r = D_RAW;
    if op == 29 {
        pairing(o, a, a + 2);
        return check_out(6, 12);
    }
    if op == 30 {
        // e(aP, bQ) == e(P, Q)^(ab mod r), raw a, b, ab at tokens 6, 7, 8
        ct_g1_from_affine(t, a);
        ct_g1_mul(t, t, r + 6);
        ct_g1_to_affine(t + 3, t);
        ct_g2_from_affine(t + 6, a + 2);
        ct_g2_mul(t + 6, t + 6, r + 7);
        ct_g2_to_affine(t + 12, t + 6);
        pairing(t + 20, t + 3, t + 12);
        pairing(t + 40, a, a + 2);
        fp12_pow(t + 40, t + 40, r + 8, 280);
        return ct_fp12_eq(t + 20, t + 40);
    }
    if op == 31 {
        return minsig_verify(r, r + 1, a + 3) == rawv(5);
    }
    if op >= 80 {
        return run_op4(op);
    }
    if op >= 64 {
        return run_bench(op);
    }
    return 0;
}

// Bench ops: op 0x40 n a b: n Fp muls; 0x41 n P Q: n pairings;
// 0x42 n sig pk H: n MinSig verifies; 0x43 n P k: n G1 ct scalar mults;
// 0x44 n #msg: n hash_to_G1; 0x45 n sig pk #msg: n message-level MinSig
// verifies (hash included); 0x46 n a: n Fp squarings; 0x47 / 0x48 / 0x49
// / 0x4a n a..: n Fp12 products, cyclotomic squarings, sparse line
// products, Fp2 products (bls5 microbenches, accumulating into the temp);
// 0x4b n sig pk H: n cold-key MinSig verifies (the key's line cache is
// emptied before each, so every verify decompresses, subgroup-checks and
// precomputes the key's lines).
fn run_bench(op: u64) -> u64 {
    let a = D_IN;
    let t = D_TMP;
    let r = D_RAW;
    let n = rawv(0);
    let i = 0;
    while i < n fuel 100000000 {
        if op == 64 { ct_fp_mul(t, a + 1, a + 2); }
        if op == 65 { pairing(t, a + 1, a + 3); }
        if op == 66 { minsig_verify(r + 1, r + 2, a + 4); }
        if op == 67 { ct_g1_from_affine(t, a + 1); ct_g1_mul(t, t, r + 3); }
        if op == 68 { hash_to_g1(t, bt_addr[0], bt_len[0], h2c_dstpop, 43); }
        if op == 69 { minsig_verify_msg(r + 1, r + 2, bt_addr[0], bt_len[0]); }
        if op == 70 { ct_fp_sqr(t, a + 1); }
        if op == 71 { ct_fp12_mul(t, t, a + 1); }
        if op == 72 { bp_cyc_sqr(t, t); }
        if op == 73 { bp_fp12_mul_line(t, a + 1); }
        if op == 74 { ct_fp2_mul(t, t, a + 1); }
        if op == 75 {
            let c = 0;
            while c < BL_NCACHE fuel 8 {
                bl_cvalid[c] = 0;
                c = c + 1;
            }
            minsig_verify(r + 1, r + 2, a + 4);
        }
        i = i + 1;
    }
    return 1;
}

// ---- hash_to_G1, message-level MinSig, Fr and threshold ops ----
// Byte-string tokens are written "#hex" ("#" alone is empty); they are
// stored at arena addresses bt_addr[i] and do not take a slot.

fn bytes_eq(a: u64, b: u64, n: u64) -> u64 {
    let x = 0;
    let i = 0;
    while i < n fuel 1048576 {
        x = x | (load8(a + i) ^ load8(b + i));
        i = i + 1;
    }
    return x == 0;
}

fn fr_raw_check(d: u64, want: u64) -> u64 {
    ct_fr_from_mont(D_TMP + 60, d);
    return ct_fp_eq(D_TMP + 60, want);
}

fn run_op4(op: u64) -> u64 {
    let a = D_IN;
    let o = D_OUT;
    let t = D_TMP;
    let r = D_RAW;
    if op == 80 {
        let n = rawv(0);
        expand_message_xmd(bt_addr[0], bt_len[0], bt_addr[1], bt_len[1], n, d_xout);
        if bt_len[2] != n {
            return 0;
        }
        return bytes_eq(d_xout, bt_addr[2], n);
    }
    if op == 81 {
        hash_to_field_g1(o, bt_addr[0], bt_len[0], bt_addr[1], bt_len[1]);
        return check_out(0, 2);
    }
    if op == 82 {
        hash_to_g1(o, bt_addr[0], bt_len[0], bt_addr[1], bt_len[1]);
        return check_out(0, 2);
    }
    if op == 83 {
        map_to_curve_g1(o, a);
        return check_out(1, 2);
    }
    if op == 84 {
        return minsig_verify_msg(r, r + 1, bt_addr[0], bt_len[0]) == rawv(3);
    }
    if op == 85 {
        return minsig_verify_ns(r, r + 1, bt_addr[0], bt_len[0], bt_addr[1], bt_len[1]) == rawv(3);
    }
    if op == 86 {
        // raw a, b, a*b, a+b, a-b, 1/a (all mod r)
        ct_fr_to_mont(t, r);
        ct_fr_to_mont(t + 1, r + 1);
        ct_fr_mul(t + 2, t, t + 1);
        let ok = fr_raw_check(t + 2, r + 2);
        ct_fr_add(t + 2, t, t + 1);
        ok = ok & fr_raw_check(t + 2, r + 3);
        ct_fr_sub(t + 2, t, t + 1);
        ok = ok & fr_raw_check(t + 2, r + 4);
        ct_fr_inv(t + 2, t);
        return ok & fr_raw_check(t + 2, r + 5);
    }
    if op == 87 {
        // n, n participant indices, n compressed partials, expected, ok
        let n = rawv(0);
        let i = 0;
        while i < n fuel 256 {
            th_idx[i] = rawv(1 + i);
            ct_fp_copy(TH_CSIG + i, r + 1 + n + i);
            i = i + 1;
        }
        let ok = threshold_recover_bytes(o, n);
        if ok != rawv(2 + 2 * n) {
            return 0;
        }
        if ok == 0 {
            return 1;
        }
        return check_raw(1 + 2 * n, 1);
    }
    return 0;
}

