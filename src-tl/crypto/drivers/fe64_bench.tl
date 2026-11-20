// Shared by drivers/fe64.tl (the 4 x 64-bit limb fields, selfhost4 compiler)
// and drivers/fe64_old.tl (any tl0 compiler): a PRNG, process-CPU-time
// benches of the existing limb field ops and the report format. A bench op
// runs f6d_n chained calls (x = x * y or x = x^2) seven times and prints
// "<op> <min> <median>" in ns per call. Ops 0..7 are the existing code:
// secp256k1 8 x 32 (ct_fe_mul / ct_fe_sqr), P-256 8 x 32 Solinas (p2_fmul /
// p2_fsqr, drivers/p256_ref32.tl), P-256 4 x 64 Montgomery as p256.tl's
// verification engine has it (ct_p6_mul / ct_p6_sqr), 2^255 - 19 radix 2^25.5
// (ct_x2_mul); 8..13 are the fe64 ops, timed by f6d_time_new (drivers/fe64.tl;
// drivers/fe64_old.tl stubs it). Inputs: skf and p2f slots 200, 201, p6v
// slots 448, 449, x2_f slots 0, 1.
@slots(skf, 6) const F6D_SK = 200;
var f6d_ts: [u8; 16];
var f6d_r: [u64; 7];
var f6d_n: u64;
var f6d_seed: u64;
var f6d_buf: [u8; 64];
var f6d_ord: [u64; 14];
var f6d_names: [u8; 512] = "secp256k1.mul.8x32 secp256k1.sqr.8x32 p256.mul.8x32 p256.sqr.8x32 p256.mul.p6 p256.sqr.p6 25519.mul.r25.5 25519.sqr.r25.5 secp256k1.mul.4x64 secp256k1.sqr.4x64 p256.mul.4x64 p256.sqr.4x64 25519.mul.4x64 25519.sqr.4x64 ";

fn f6d_now() -> u64 {
    if syscall6(228, 2, bufaddr(f6d_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(f6d_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

// splitmix64
fn f6d_rand() -> u64 {
    f6d_seed = wadd(f6d_seed, 11400714819323198485);
    let z = f6d_seed;
    z = wmul(z ^ (z >> 30), 13787848793156543929);
    z = wmul(z ^ (z >> 27), 10723151780598845931);
    return z ^ (z >> 31);
}

// Print word w of a space-separated table t (0: f6d_names).
fn f6d_word(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w fuel 64 {
        while f6d_names[i] != ' ' fuel 512 {
            i = i + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    while f6d_names[i] != ' ' fuel 512 {
        put(f6d_names[i]);
        i = i + 1;
    }
    return 0;
}

// v hundredths -> "v/100.vv"
fn f6d_putc(v: u64) -> u64 {
    put_num(v / 100);
    put('.');
    put('0' + (v / 10) % 10);
    put('0' + v % 10);
    return 0;
}

fn f6d_report(op: u64) -> u64 {
    let a = 0;
    while a < 7 fuel 7 {
        let b = a + 1;
        while b < 7 fuel 7 {
            if f6d_r[b] < f6d_r[a] {
                let x = f6d_r[a];
                f6d_r[a] = f6d_r[b];
                f6d_r[b] = x;
            }
            b = b + 1;
        }
        a = a + 1;
    }
    put('b'); put('e'); put('n'); put('c'); put('h'); put(' ');
    f6d_word(op);
    put(' ');
    f6d_putc(f6d_r[0]);
    put(' ');
    f6d_putc(f6d_r[3]);
    put(10);
    flush();
    return 0;
}

fn f6d_bench_init() -> u64 {
    p2_init();
    let i = 0;
    while i < 8 fuel 8 {
        skf[200 * 8 + i] = f6d_rand() & 4294967295;
        skf[201 * 8 + i] = f6d_rand() & 4294967295;
        p2f[200 * 8 + i] = f6d_rand() & 4294967295;
        p2f[201 * 8 + i] = f6d_rand() & 4294967295;
        i = i + 1;
    }
    // top limbs below 2^31 keep every input below p
    skf[200 * 8 + 7] = skf[200 * 8 + 7] >> 1;
    skf[201 * 8 + 7] = skf[201 * 8 + 7] >> 1;
    p2f[200 * 8 + 7] = p2f[200 * 8 + 7] >> 1;
    p2f[201 * 8 + 7] = p2f[201 * 8 + 7] >> 1;
    p6_from32(448, 200);
    p6_from32(449, 201);
    i = 0;
    while i < 64 fuel 64 {
        store8(bufaddr(f6d_buf) + i, f6d_rand() & 255);
        i = i + 1;
    }
    ct_x2_frombytes(0, bufaddr(f6d_buf));
    ct_x2_frombytes(1, bufaddr(f6d_buf) + 32);
    // interleaved: each existing op next to its 4 x 64 counterpart
    f6d_ord[0] = 0; f6d_ord[1] = 8; f6d_ord[2] = 1; f6d_ord[3] = 9;
    f6d_ord[4] = 2; f6d_ord[5] = 4; f6d_ord[6] = 10; f6d_ord[7] = 3;
    f6d_ord[8] = 5; f6d_ord[9] = 11; f6d_ord[10] = 6; f6d_ord[11] = 12;
    f6d_ord[12] = 7; f6d_ord[13] = 13;
    return 0;
}

// Hundredths of a ns per call of f6d_n chained calls of existing op.
fn f6d_time_old(op: u64) -> u64 {
    let t0 = f6d_now();
    let k = 0;
    if op == 0 {
        while k < f6d_n fuel 1000000000 {
            ct_fe_mul(F6D_SK, F6D_SK, F6D_SK + 1);
            k = k + 1;
        }
    } else if op == 1 {
        while k < f6d_n fuel 1000000000 {
            ct_fe_sqr(F6D_SK, F6D_SK);
            k = k + 1;
        }
    } else if op == 2 {
        while k < f6d_n fuel 1000000000 {
            p2_fmul(200, 200, 201);
            k = k + 1;
        }
    } else if op == 3 {
        while k < f6d_n fuel 1000000000 {
            p2_fsqr(200, 200);
            k = k + 1;
        }
    } else if op == 4 {
        while k < f6d_n fuel 1000000000 {
            ct_p6_mul(448, 448, 449);
            k = k + 1;
        }
    } else if op == 5 {
        while k < f6d_n fuel 1000000000 {
            ct_p6_sqr(448, 448);
            k = k + 1;
        }
    } else if op == 6 {
        while k < f6d_n fuel 1000000000 {
            ct_x2_mul(0, 0, 1);
            k = k + 1;
        }
    } else {
        while k < f6d_n fuel 1000000000 {
            ct_x2_mul(0, 0, 0);
            k = k + 1;
        }
    }
    return (f6d_now() - t0) * 100 / f6d_n;
}

// Run every bench op (only the existing ones when old is 1).
fn f6d_bench_all(old: u64) -> u64 {
    let j = 0;
    while j < 14 fuel 14 {
        let op = f6d_ord[j];
        if op < 8 || old == 0 {
            let r = 0;
            while r < 7 fuel 7 {
                if op < 8 {
                    f6d_r[r] = f6d_time_old(op);
                } else {
                    f6d_r[r] = f6d_time_new(op);
                }
                r = r + 1;
            }
            f6d_report(op);
        }
        j = j + 1;
    }
    return 0;
}

@legacy;
