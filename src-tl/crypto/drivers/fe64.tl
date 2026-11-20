// Differential and bench driver for the 4 x 64-bit limb fields in
// src-tl/crypto/fe64/ (selfhost4 compiler: mulhi, adc, sbb, carry, not).
// Differential: for each of N cases per field (default 120000) it checks
// every fe64 op against the existing limb code on the same inputs: 400 pairs
// of 20 edge values (0, 1, 2^64 - 1, 2^255, 2^256 - 1, p - 2 .. p + 1,
// (p -+ 1) / 2, limb patterns, the other fields' p - 1), 2000 edge x random,
// then random (one in eight sparse: limbs from 0, 1, 2^32 +- 1, 2^63,
// 2^64 - 1, ...). Per field: reduce (canonical against x - p or x), mul, sqr,
// add, sub, alias (d = d * b), and raw (secp256k1: mul / sqr of unreduced
// inputs below 2^256), mont (P-256: from(to(a) to(b)) = a b) or weak
// (2^255 - 19: inputs with bit 255 set). References: secp256k1.tl ct_fe_*;
// drivers/p256_ref32.tl p2_fmul / p2_fsqr (times 2^-256 for the Montgomery products),
// p2_fadd / p2_fsub; x25519.tl ct_x2_* compared as canonical bytes.
// Prints "<field> <op>: <pass> / <total>" lines and "fe64: P / T passed";
// exits 1 at the first mismatch. Bench: see drivers/fe64_bench.tl.
// Build: rt.tl crypto/secp256k1.tl crypto/p256.tl crypto/drivers/p256_ref32.tl
// crypto/x25519.tl crypto/fe64/secp256k1_fe64.tl crypto/fe64/p256_fe64.tl
// crypto/fe64/f25519_fe64.tl crypto/drivers/fe64_bench.tl crypto/drivers/fe64.tl
// usage: fe64 [N] | fe64 b [N]
var f6d_w: [u64; 8];
var f6d_e: [u64; 4];
var f6d_g: [u64; 4];
var f6d_p: [u64; 12];
var f6d_pass: [u64; 24];
var f6d_tot: [u64; 24];
var f6d_arg: [u8; 16];
var f6d_bytes: [u8; 128];
var f6d_tab: [u8; 128] = "secp256k1 p256 25519 reduce mul sqr add sub alias raw mont weak ";

const F6D_ONES = 18446744073709551615;
const F6D_NEDGE = 20;

fn f6d_tword(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w fuel 64 {
        while f6d_tab[i] != ' ' fuel 128 {
            i = i + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    while f6d_tab[i] != ' ' fuel 128 {
        put(f6d_tab[i]);
        i = i + 1;
    }
    return 0;
}

// Name of op o of field f (the last op is raw, mont or weak by field).
fn f6d_opname(f: u64, o: u64) -> u64 {
    if o == 6 {
        return f6d_tword(9 + f);
    }
    return f6d_tword(3 + o);
}

fn f6d_chk(f: u64, o: u64, ok: u64, c: u64) -> u64 {
    f6d_tot[f * 8 + o] = f6d_tot[f * 8 + o] + 1;
    if ok {
        f6d_pass[f * 8 + o] = f6d_pass[f * 8 + o] + 1;
        return 0;
    }
    put('M'); put('I'); put('S'); put('M'); put('A'); put('T'); put('C'); put('H'); put(' ');
    f6d_tword(f);
    put(' ');
    f6d_opname(f, o);
    put(' '); put('c'); put('a'); put('s'); put('e'); put(' ');
    put_num(c);
    put(10);
    flush();
    exit(1);
    return 1;
}

// f6d_w[o..o+4] = edge value k for field f (p in f6d_p[f * 4 ..]).
fn f6d_edge(o: u64, k: u64, f: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        f6d_w[o + i] = 0;
        i = i + 1;
    }
    let p0 = f6d_p[f * 4];
    let p1 = f6d_p[f * 4 + 1];
    let p2 = f6d_p[f * 4 + 2];
    let p3 = f6d_p[f * 4 + 3];
    if k == 1 {
        f6d_w[o] = 1;
    } else if k == 2 {
        f6d_w[o] = 2;
    } else if k == 3 {
        f6d_w[o] = F6D_ONES;
    } else if k == 4 {
        f6d_w[o + 1] = 1;
    } else if k == 5 {
        f6d_w[o] = F6D_ONES;
        f6d_w[o + 1] = F6D_ONES;
    } else if k == 6 {
        f6d_w[o + 3] = 1;
    } else if k == 7 {
        f6d_w[o + 3] = 9223372036854775808;
    } else if k >= 8 && k <= 11 {
        let v = F6D_ONES;
        if k == 9 {
            v = 18446744069414584320;
        }
        if k == 10 {
            v = 4294967295;
        }
        if k == 11 {
            v = 12297829382473034410;
        }
        i = 0;
        while i < 4 fuel 4 {
            f6d_w[o + i] = v;
            i = i + 1;
        }
    } else if k == 12 || k == 13 {
        let d = k - 11;
        f6d_w[o] = sbb(p0, d, 0);
        f6d_w[o + 1] = sbb(p1, 0, carry());
        f6d_w[o + 2] = sbb(p2, 0, carry());
        f6d_w[o + 3] = sbb(p3, 0, carry());
    } else if k == 14 || k == 15 {
        let d = k - 14;
        f6d_w[o] = adc(p0, d, 0);
        f6d_w[o + 1] = adc(p1, 0, carry());
        f6d_w[o + 2] = adc(p2, 0, carry());
        f6d_w[o + 3] = adc(p3, 0, carry());
    } else if k == 16 || k == 17 {
        let d = k - 16;
        let h0 = (p0 >> 1) | (p1 << 63);
        let h1 = (p1 >> 1) | (p2 << 63);
        let h2 = (p2 >> 1) | (p3 << 63);
        let h3 = p3 >> 1;
        f6d_w[o] = adc(h0, d, 0);
        f6d_w[o + 1] = adc(h1, 0, carry());
        f6d_w[o + 2] = adc(h2, 0, carry());
        f6d_w[o + 3] = adc(h3, 0, carry());
    } else if k == 18 {
        f6d_w[o] = 18446744073709551596;
        f6d_w[o + 1] = F6D_ONES;
        f6d_w[o + 2] = F6D_ONES;
        f6d_w[o + 3] = 9223372036854775807;
    } else if k == 19 {
        f6d_w[o] = 18446744069414583342;
        f6d_w[o + 1] = F6D_ONES;
        f6d_w[o + 2] = F6D_ONES;
        f6d_w[o + 3] = F6D_ONES;
    }
    return 0;
}

// f6d_w[o..o+4] = a random value, sparse when s is 1.
fn f6d_rval(o: u64, s: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        let v = f6d_rand();
        if s == 1 {
            let t = f6d_rand() & 7;
            if t == 0 {
                v = 0;
            } else if t == 1 {
                v = 1;
            } else if t == 2 {
                v = F6D_ONES;
            } else if t == 3 {
                v = 9223372036854775808;
            } else if t == 4 {
                v = 4294967295;
            } else if t == 5 {
                v = 4294967296;
            } else if t == 6 {
                v = 18446744069414584320;
            }
        }
        f6d_w[o + i] = v;
        i = i + 1;
    }
    return 0;
}

// Case c's inputs a = f6d_w[0..4], b = f6d_w[4..8] for field f.
fn f6d_pick(c: u64, f: u64) -> u64 {
    if c < F6D_NEDGE * F6D_NEDGE {
        f6d_edge(0, c / F6D_NEDGE, f);
        f6d_edge(4, c % F6D_NEDGE, f);
    } else if c < F6D_NEDGE * F6D_NEDGE + 2000 {
        if (c & 1) == 1 {
            f6d_edge(0, (c / 2) % F6D_NEDGE, f);
            f6d_rval(4, (c >> 1) & 1);
        } else {
            f6d_rval(0, (c >> 1) & 1);
            f6d_edge(4, (c / 2) % F6D_NEDGE, f);
        }
    } else {
        f6d_rval(0, ((c & 7) == 0) || ((c & 15) == 3));
        f6d_rval(4, ((c & 7) == 1) || ((c & 15) == 3));
    }
    return 0;
}

// f6d_e = f6d_w[o..o+4] mod p of field f, for values below 2p.
fn f6d_expred(o: u64, f: u64) -> u64 {
    let x0 = f6d_w[o];
    let x1 = f6d_w[o + 1];
    let x2 = f6d_w[o + 2];
    let x3 = f6d_w[o + 3];
    let p0 = f6d_p[f * 4];
    let p1 = f6d_p[f * 4 + 1];
    let p2 = f6d_p[f * 4 + 2];
    let p3 = f6d_p[f * 4 + 3];
    let t0 = sbb(x0, p0, 0);
    let t1 = sbb(x1, p1, carry());
    let t2 = sbb(x2, p2, carry());
    let t3 = sbb(x3, p3, carry());
    if carry() == 1 {
        t0 = x0;
        t1 = x1;
        t2 = x2;
        t3 = x3;
    }
    f6d_e[0] = t0;
    f6d_e[1] = t1;
    f6d_e[2] = t2;
    f6d_e[3] = t3;
    return 0;
}

fn f6d_ge() -> u64 {
    return f6d_g[0] == f6d_e[0] && f6d_g[1] == f6d_e[1] && f6d_g[2] == f6d_e[2] && f6d_g[3] == f6d_e[3];
}

// fe64 slot x equals skf slot y.
fn f6d_sk(x: u64, y: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if fe64_v[x * 4 + i] != (skf[y * 8 + 2 * i] | (skf[y * 8 + 2 * i + 1] << 32)) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// p64 slot x equals p2f slot y.
fn f6d_p2(x: u64, y: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if p64_v[x * 4 + i] != (p2f[y * 8 + 2 * i] | (p2f[y * 8 + 2 * i + 1] << 32)) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn f6d_mem(a: u64, b: u64) -> u64 {
    return load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24);
}

fn f6d_secp(c: u64) -> u64 {
    f6d_pick(c, 0);
    let i = 0;
    while i < 4 fuel 4 {
        fe64_v[10 * 4 + i] = f6d_w[i];
        fe64_v[11 * 4 + i] = f6d_w[4 + i];
        fe64_v[17 * 4 + i] = f6d_w[i];
        fe64_v[18 * 4 + i] = f6d_w[i];
        i = i + 1;
    }
    ct_fe64_reduce(10);
    ct_fe64_reduce(11);
    f6d_expred(0, 0);
    i = 0;
    while i < 4 fuel 4 {
        f6d_g[i] = fe64_v[10 * 4 + i];
        i = i + 1;
    }
    f6d_chk(0, 0, f6d_ge(), c);
    ct_fe64_to32(200, 10);
    ct_fe64_to32(201, 11);
    ct_fe_mul(F6D_SK + 2, F6D_SK, F6D_SK + 1);
    ct_fe64_mul(12, 10, 11);
    f6d_chk(0, 1, f6d_sk(12, 202), c);
    ct_fe_sqr(F6D_SK + 3, F6D_SK);
    ct_fe64_sqr(13, 10);
    f6d_chk(0, 2, f6d_sk(13, 203), c);
    ct_fe_add(F6D_SK + 4, F6D_SK, F6D_SK + 1);
    ct_fe64_add(14, 10, 11);
    f6d_chk(0, 3, f6d_sk(14, 204), c);
    ct_fe_sub(F6D_SK + 5, F6D_SK, F6D_SK + 1);
    ct_fe64_sub(15, 10, 11);
    f6d_chk(0, 4, f6d_sk(15, 205), c);
    ct_fe64_from32(16, 200);
    ct_fe64_mul(16, 16, 11);
    f6d_chk(0, 5, f6d_sk(16, 202), c);
    ct_fe64_mul(17, 17, 11);
    ct_fe64_sqr(18, 18);
    f6d_chk(0, 6, f6d_sk(17, 202) && f6d_sk(18, 203), c);
    return 0;
}

fn f6d_p256(c: u64) -> u64 {
    f6d_pick(c, 1);
    let i = 0;
    while i < 4 fuel 4 {
        p64_v[10 * 4 + i] = f6d_w[i];
        p64_v[11 * 4 + i] = f6d_w[4 + i];
        i = i + 1;
    }
    ct_p64_reduce(10);
    ct_p64_reduce(11);
    f6d_expred(0, 1);
    i = 0;
    while i < 4 fuel 4 {
        f6d_g[i] = p64_v[10 * 4 + i];
        i = i + 1;
    }
    f6d_chk(1, 0, f6d_ge(), c);
    ct_p64_to32(200, 10);
    ct_p64_to32(201, 11);
    // slot 206 holds 2^-256 mod p
    p2_fmul(202, 200, 201);
    p2_fmul(202, 202, 206);
    ct_p64_mul(12, 10, 11);
    f6d_chk(1, 1, f6d_p2(12, 202), c);
    p2_fsqr(203, 200);
    p2_fmul(203, 203, 206);
    ct_p64_sqr(13, 10);
    f6d_chk(1, 2, f6d_p2(13, 203), c);
    p2_fadd(204, 200, 201);
    ct_p64_add(14, 10, 11);
    f6d_chk(1, 3, f6d_p2(14, 204), c);
    p2_fsub(205, 200, 201);
    ct_p64_sub(15, 10, 11);
    f6d_chk(1, 4, f6d_p2(15, 205), c);
    ct_p64_copy(16, 10);
    ct_p64_mul(16, 16, 11);
    f6d_chk(1, 5, f6d_p2(16, 202), c);
    p2_fmul(207, 200, 201);
    ct_p64_tomont(17, 10);
    ct_p64_tomont(18, 11);
    ct_p64_mul(17, 17, 18);
    ct_p64_frommont(17, 17);
    f6d_chk(1, 6, f6d_p2(17, 207), c);
    return 0;
}

fn f6d_25519(c: u64) -> u64 {
    f6d_pick(c, 2);
    let ba = bufaddr(f6d_bytes);
    let bb = ba + 32;
    let o1 = ba + 64;
    let o2 = ba + 96;
    let i = 0;
    while i < 4 fuel 4 {
        store64(ba + 8 * i, f6d_w[i]);
        store64(bb + 8 * i, f6d_w[4 + i]);
        f25_v[17 * 4 + i] = f6d_w[i];
        f25_v[18 * 4 + i] = f6d_w[i];
        i = i + 1;
    }
    ct_x2_frombytes(0, ba);
    ct_x2_frombytes(1, bb);
    ct_f25_frombytes(10, ba);
    ct_f25_frombytes(11, bb);
    ct_x2_copy(2, 0);
    ct_x2_tobytes(o2, 2);
    ct_f25_copy(16, 10);
    ct_f25_tobytes(o1, 16);
    f6d_chk(2, 0, f6d_mem(o1, o2), c);
    ct_x2_mul(2, 0, 1);
    ct_x2_tobytes(o2, 2);
    ct_f25_mul(12, 10, 11);
    ct_f25_tobytes(o1, 12);
    f6d_chk(2, 1, f6d_mem(o1, o2), c);
    ct_f25_copy(16, 10);
    ct_f25_mul(16, 16, 11);
    ct_f25_tobytes(o1, 16);
    f6d_chk(2, 5, f6d_mem(o1, o2), c);
    ct_x2_mul(3, 0, 0);
    ct_x2_tobytes(o2, 3);
    ct_f25_sqr(13, 10);
    ct_f25_tobytes(o1, 13);
    f6d_chk(2, 2, f6d_mem(o1, o2), c);
    ct_x2_add(4, 0, 1);
    ct_x2_tobytes(o2, 4);
    ct_f25_add(14, 10, 11);
    ct_f25_tobytes(o1, 14);
    f6d_chk(2, 3, f6d_mem(o1, o2), c);
    ct_x2_sub(5, 0, 1);
    ct_x2_tobytes(o2, 5);
    ct_f25_sub(15, 10, 11);
    ct_f25_tobytes(o1, 15);
    f6d_chk(2, 4, f6d_mem(o1, o2), c);
    // weak inputs: a with bit 255 kept (and b unreduced from mul) against
    // the canonical a; also the weak sum and difference
    ct_f25_reduce(18);
    ct_f25_copy(19, 17);
    ct_f25_copy(20, 18);
    ct_f25_mul(17, 17, 11);
    ct_f25_mul(18, 18, 11);
    ct_f25_tobytes(o1, 17);
    ct_f25_tobytes(o2, 18);
    let ok = f6d_mem(o1, o2);
    ct_f25_sqr(19, 19);
    ct_f25_sqr(20, 20);
    ct_f25_sub(21, 19, 12);
    ct_f25_sub(22, 20, 12);
    ct_f25_add(21, 21, 19);
    ct_f25_add(22, 22, 20);
    ct_f25_tobytes(o1, 21);
    ct_f25_tobytes(o2, 22);
    f6d_chk(2, 6, ok && f6d_mem(o1, o2), c);
    return 0;
}

fn f6d_init() -> u64 {
    f6d_p[0] = 18446744069414583343;
    f6d_p[1] = F6D_ONES;
    f6d_p[2] = F6D_ONES;
    f6d_p[3] = F6D_ONES;
    f6d_p[4] = P64_P0;
    f6d_p[5] = P64_P1;
    f6d_p[6] = 0;
    f6d_p[7] = P64_P3;
    f6d_p[8] = 18446744073709551597;
    f6d_p[9] = F6D_ONES;
    f6d_p[10] = F6D_ONES;
    f6d_p[11] = 9223372036854775807;
    p2_init();
    p64_init();
    p2_set(206, P64_RINV32_0, P64_RINV32_1, P64_RINV32_2, P64_RINV32_3, P64_RINV32_4, P64_RINV32_5, P64_RINV32_6, P64_RINV32_7);
    return 0;
}

fn f6d_time_new(op: u64) -> u64 {
    let t0 = f6d_now();
    let k = 0;
    if op == 8 {
        while k < f6d_n fuel 1000000000 {
            ct_fe64_mul(20, 20, 21);
            k = k + 1;
        }
    } else if op == 9 {
        while k < f6d_n fuel 1000000000 {
            ct_fe64_sqr(20, 20);
            k = k + 1;
        }
    } else if op == 10 {
        while k < f6d_n fuel 1000000000 {
            ct_p64_mul(20, 20, 21);
            k = k + 1;
        }
    } else if op == 11 {
        while k < f6d_n fuel 1000000000 {
            ct_p64_sqr(20, 20);
            k = k + 1;
        }
    } else if op == 12 {
        while k < f6d_n fuel 1000000000 {
            ct_f25_mul(20, 20, 21);
            k = k + 1;
        }
    } else {
        while k < f6d_n fuel 1000000000 {
            ct_f25_sqr(20, 20);
            k = k + 1;
        }
    }
    return (f6d_now() - t0) * 100 / f6d_n;
}

fn f6d_num(i: u64) -> u64 {
    let j = 0;
    while j < 16 fuel 16 {
        f6d_arg[j] = 0;
        j = j + 1;
    }
    argv(i, f6d_arg, 0, 15);
    let n = 0;
    j = 0;
    while f6d_arg[j] >= '0' && f6d_arg[j] <= '9' fuel 15 {
        n = n * 10 + f6d_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

fn main() -> u64 {
    f6d_seed = 1;
    f6d_init();
    let n = 120000;
    if argc() > 1 {
        argv(1, f6d_arg, 0, 15);
        if f6d_arg[0] == 'b' {
            f6d_n = 1000000;
            if argc() > 2 {
                f6d_n = f6d_num(2);
            }
            f6d_seed = 7;
            f6d_bench_init();
            ct_fe64_from32(20, 200);
            ct_fe64_from32(21, 201);
            ct_p64_from32(20, 200);
            ct_p64_from32(21, 201);
            ct_f25_frombytes(20, bufaddr(f6d_buf));
            ct_f25_frombytes(21, bufaddr(f6d_buf) + 32);
            f6d_bench_all(0);
            return 0;
        }
        n = f6d_num(1);
    }
    let c = 0;
    while c < n fuel 100000000 {
        f6d_secp(c);
        f6d_p256(c);
        f6d_25519(c);
        c = c + 1;
    }
    let pass = 0;
    let tot = 0;
    let f = 0;
    while f < 3 fuel 3 {
        let o = 0;
        while o < 7 fuel 7 {
            f6d_tword(f);
            put(' ');
            f6d_opname(f, o);
            put(':'); put(' ');
            put_num(f6d_pass[f * 8 + o]);
            put(' '); put('/'); put(' ');
            put_num(f6d_tot[f * 8 + o]);
            put(10);
            pass = pass + f6d_pass[f * 8 + o];
            tot = tot + f6d_tot[f * 8 + o];
            o = o + 1;
        }
        f = f + 1;
    }
    put('f'); put('e'); put('6'); put('4'); put(':'); put(' ');
    put_num(pass);
    put(' '); put('/'); put(' ');
    put_num(tot);
    put(' '); put('p'); put('a'); put('s'); put('s'); put('e'); put('d');
    put(10);
    flush();
    if pass != tot {
        return 1;
    }
    return 0;
}

@legacy;
