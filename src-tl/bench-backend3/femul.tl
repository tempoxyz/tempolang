// fe_mul bench (backend3): ns per ct_fe_mul of crypto/secp256k1.tl
// (copied from lane/crypto at aa5b68f). Build: rt.tl
// bench-backend3/secp256k1.tl bench-backend3/femul.tl. Runs 7 timed runs
// of 1000000 chained multiplies; prints "femul: <min> <median>
// (hundredths of a ns per multiply) and a checksum of the result limbs.
var fb_ts: [u8; 16];
var fb_r: [u64; 7];

fn fb_now() -> u64 {
    if syscall6(228, 1, bufaddr(fb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(fb_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn main() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        skf[200 * 8 + i] = 305419896 + i * 1234567;
        skf[201 * 8 + i] = 2596069104 - i * 7654321;
        i = i + 1;
    }
    skf[200 * 8 + 7] = 1000;
    skf[201 * 8 + 7] = 2000;
    let r = 0;
    while r < 7 fuel 7 {
        let t0 = fb_now();
        let k = 0;
        while k < 1000000 fuel 1000000 {
            ct_fe_mul(200, 200, 201);
            k = k + 1;
        }
        fb_r[r] = (fb_now() - t0) / 10000;
        r = r + 1;
    }
    let a = 0;
    while a < 7 fuel 7 {
        let b = a + 1;
        while b < 7 fuel 7 {
            if fb_r[b] < fb_r[a] {
                let x = fb_r[a];
                fb_r[a] = fb_r[b];
                fb_r[b] = x;
            }
            b = b + 1;
        }
        a = a + 1;
    }
    let sum = 0;
    i = 0;
    while i < 8 fuel 8 {
        sum = sum ^ skf[200 * 8 + i];
        i = i + 1;
    }
    put('f'); put('e'); put('m'); put('u'); put('l'); put(':'); put(' ');
    put_num(fb_r[0]); put(' '); put_num(fb_r[3]); put(' '); put_num(sum); put(10);
    flush();
    return 0;
}

@legacy;
