// fe_mul on 64-bit limbs (selfhost4): checks bench-backend3/fe64.tl's
// fe64_mul against the 8 x 32-bit ct_fe_mul of secp256k1.tl on 100000
// chained products, then times both (7 runs of 1000000 chained multiplies,
// lines 8 and 4; min and median in hundredths of a ns of process CPU time, so a loaded
// machine inflates them less). Build: rt.tl
// bench-backend3/secp256k1.tl bench-backend3/fe64.tl
// bench-backend3/femul64.tl. Exits 1 on a mismatch.
var fq_ts: [u8; 16];
var fq_r: [u64; 7];

fn fq_now() -> u64 {
    if syscall6(228, 2, bufaddr(fq_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(fq_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

// fe64 slot x = skf slot y (8 x 32-bit limbs).
fn fq_to64(x: u64, y: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        fe64[x * 4 + i] = skf[y * 8 + 2 * i] | (skf[y * 8 + 2 * i + 1] << 32);
        i = i + 1;
    }
    return 0;
}

fn fq_same(x: u64, y: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if fe64[x * 4 + i] != (skf[y * 8 + 2 * i] | (skf[y * 8 + 2 * i + 1] << 32)) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn fq_sort() -> u64 {
    let a = 0;
    while a < 7 fuel 7 {
        let b = a + 1;
        while b < 7 fuel 7 {
            if fq_r[b] < fq_r[a] {
                let x = fq_r[a];
                fq_r[a] = fq_r[b];
                fq_r[b] = x;
            }
            b = b + 1;
        }
        a = a + 1;
    }
    return 0;
}

fn fq_line(c: u64) -> u64 {
    fq_sort();
    put(c); put(':'); put(' ');
    put_num(fq_r[0]); put(' '); put_num(fq_r[3]); put(10);
    return 0;
}

fn main() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        skf[200 * 8 + i] = 305419896 + i * 1234567;
        skf[201 * 8 + i] = 2596069104 - i * 7654321;
        i = i + 1;
    }
    skf[200 * 8 + 7] = 1000;
    skf[201 * 8 + 7] = 4294967295;
    skf[201 * 8 + 6] = 4294967295;
    fq_to64(200, 200);
    fq_to64(201, 201);
    // Cross-check: x = x * y, and y = y * x, both ways.
    let k = 0;
    while k < 100000 fuel 100000 {
        ct_fe_mul(200, 200, 201);
        fe64_mul(200, 200, 201);
        ct_fe_mul(201, 201, 200);
        fe64_mul(201, 201, 200);
        if fq_same(200, 200) == 0 || fq_same(201, 201) == 0 {
            put('M'); put('I'); put('S'); put('M'); put('A'); put('T'); put('C'); put('H'); put(' ');
            put_num(k); put(10);
            flush();
            return 1;
        }
        k = k + 1;
    }
    put('o'); put('k'); put(' '); put_num(k * 2); put(10);
    let r = 0;
    while r < 7 fuel 7 {
        let t0 = fq_now();
        k = 0;
        while k < 1000000 fuel 1000000 {
            ct_fe_mul(200, 200, 201);
            k = k + 1;
        }
        fq_r[r] = (fq_now() - t0) / 10000;
        r = r + 1;
    }
    fq_line('8');
    r = 0;
    while r < 7 fuel 7 {
        let t0 = fq_now();
        k = 0;
        while k < 1000000 fuel 1000000 {
            fe64_mul(200, 200, 201);
            k = k + 1;
        }
        fq_r[r] = (fq_now() - t0) / 10000;
        r = r + 1;
    }
    fq_line('4');
    flush();
    return 0;
}
@legacy;
