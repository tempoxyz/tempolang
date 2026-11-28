// Test driver for crypto/chacha_jit.tl, built by tests/crypto/chacha20poly1305/
// run.sh (rt.tl crypto/chacha20poly1305.tl crypto/jit_map.tl
// crypto/x86_jit.tl crypto/chacha_jit.tl crypto/drivers/vecfile.tl
// crypto/drivers/chacha20poly1305.tl crypto/drivers/chacha20poly1305_jit.tl).
// With no argument: the vector lines of drivers/chacha20poly1305.tl
// (chacha20poly1305_drv_main) on stdin, run on the generated code. With
// "x": seal and open every length 0..1100 with four aad lengths, on the
// generated code and on the tl0 rounds, and the two must agree byte for
// byte (in place too), first with both generated (mode 2 when cpuid has
// AVX-512, else 1), then with Poly1305 alone (mode 1, the path a CPU
// without AVX-512 takes). Then the incremental AEAD (cp_aead_begin,
// cp_seal_part / cp_open_part, cp_seal_end / cp_open_end) on each of those
// modes and on the tl0 rounds: every length 0..CPI_MAX cut into parts of
// 64 and of 4096 bytes and at random multiples of 64 must give cp_seal's
// bytes and tag and open back to the plaintext (in place too); a flipped
// tag or ciphertext bit fails, and a part after a part that was not a
// multiple of 64 fails.

const CPJ_MAX = 1100;
const CPJ_BUF = 1200;

var cpj_x: u64;
var cpj_po: u64;              // 1: Poly1305 generated, ChaCha20 in tl0
var cpj_m_bad: [u8; 48] = "chacha20poly1305 jit: MISMATCH n=";
var cpj_m_aad: [u8; 8] = " aad=";
var cpj_m_step: [u8; 8] = " step=";
var cpj_m_mode: [u8; 32] = "chacha20poly1305 jit: mode ";
var cpj_m_ok: [u8; 48] = " seals and opens agree with the tl0 rounds";

fn cpj_rand() -> u64 {
    let x = cpj_x;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    cpj_x = x;
    return x;
}

fn cpj_fail(n: u64, an: u64, what: u64) -> u64 {
    vf_puts(bufaddr(cpj_m_bad), 48);
    put_num(n);
    vf_puts(bufaddr(cpj_m_aad), 8);
    put_num(an);
    vf_puts(bufaddr(cpj_m_step), 8);
    put_num(what);
    put(10);
    flush();
    exit(1);
    return 0;
}

fn cpj_jit() -> u64 {
    cp_use_jit();
    if cpj_po == 1 {
        cp_jit_cc = 0;
    }
    return 0;
}

// n random bytes at a.
@span(a, n)
fn cpj_fill(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel CPJ_BUF {
        store8(a + i, cpj_rand() & 255);
        i = i + 1;
    }
    return 0;
}

// 1 when the n bytes at a and at b are equal.
@span(a, n, b, n)
fn cpj_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel CPJ_BUF {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn cpj_cross() -> u64 {
    let mode = cp_use_jit();
    let key = rt_alloc(32);
    let nonce = rt_alloc(12);
    let aad = rt_alloc(64);
    let pt = rt_alloc(CPJ_BUF);
    let a = rt_alloc(CPJ_BUF);
    let b = rt_alloc(CPJ_BUF);
    let o = rt_alloc(CPJ_BUF);
    let ta = rt_alloc(16);
    let tb = rt_alloc(16);
    cpj_x = 0x9e3779b97f4a7c15;
    let cases = 0;
    let n = 0;
    while n <= CPJ_MAX fuel 1101 {
        let j = 0;
        while j < 4 fuel 4 {
            let an = 0;
            if j == 1 {
                an = 5;
            }
            if j == 2 {
                an = 16;
            }
            if j == 3 {
                an = 33;
            }
            cpj_fill(key, 32);
            cpj_fill(nonce, 12);
            cpj_fill(aad, an);
            cpj_fill(pt, n);
            cpj_jit();
            cp_seal(key, nonce, aad, an, pt, n, a, ta);
            cp_use_generic();
            cp_seal(key, nonce, aad, an, pt, n, b, tb);
            if cpj_same(a, b, n) == 0 || cpj_same(ta, tb, 16) == 0 {
                cpj_fail(n, an, 1);
            }
            cpj_jit();
            if cp_open(key, nonce, aad, an, a, n, ta, o) != n {
                cpj_fail(n, an, 2);
            }
            if cpj_same(o, pt, n) == 0 {
                cpj_fail(n, an, 3);
            }
            // in place, and a flipped tag bit must fail
            let i = 0;
            while i < n fuel CPJ_BUF {
                store8(a + i, load8(pt + i));
                i = i + 1;
            }
            cp_seal(key, nonce, aad, an, a, n, a, ta);
            cp_open(key, nonce, aad, an, a, n, ta, a);
            if cpj_same(a, pt, n) == 0 {
                cpj_fail(n, an, 4);
            }
            store8(tb, load8(tb) ^ 1);
            if cp_open(key, nonce, aad, an, b, n, tb, o) != CP_FAIL {
                cpj_fail(n, an, 5);
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        n = n + 1;
    }
    vf_puts(bufaddr(cpj_m_mode), 32);
    if mode >= cpj_po {
        put_num(mode - cpj_po);
    }
    put(',');
    put(' ');
    put_num(cases);
    vf_puts(bufaddr(cpj_m_ok), 48);
    put(10);
    flush();
    return 0;
}

const CPI_MAX = 10240;
const CPI_BUF = 10304;
var cpi_m_bad: [u8; 48] = "chacha20poly1305 incremental: MISMATCH n=";
var cpi_m_ok: [u8; 48] = "chacha20poly1305 incremental: mode ";
var cpi_m_ok2: [u8; 48] = " split seals and opens agree with cp_seal";

fn cpi_fail(n: u64, p: u64, what: u64) -> u64 {
    vf_puts(bufaddr(cpi_m_bad), 41);
    put_num(n);
    vf_puts(bufaddr(cpj_m_step), 8);
    put_num(what);
    put(' ');
    put_num(p);
    put(10);
    flush();
    exit(1);
    return 0;
}

// 1 when the n bytes at a and at b are equal (n <= CPI_BUF).
@span(a, n, b, n)
fn cpi_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel CPI_BUF {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The size of the next part of a split: ps (64 or 4096), or with ps 0 a
// random multiple of 64 up to 4096 (the caller cuts it to the bytes left).
fn cpi_part(ps: u64) -> u64 {
    if ps == 0 {
        return 64 * (1 + cpj_rand() % 64);
    }
    return ps;
}

// The first k bytes of src (m bytes) sealed (enc 1) or opened into dst.
@span(st, CP_ST, src, m, dst, m)
fn cpi_head(st: u64, src: u64, m: u64, dst: u64, k: u64, enc: u64) -> u64 {
    if k > m {
        return CP_FAIL;
    }
    if enc == 1 {
        return cp_seal_part(st, src, k, dst);
    }
    return cp_open_part(st, src, k, dst);
}

// Bytes p..p + k of src (n bytes) sealed (enc 1) or opened into dst.
@span(st, CP_ST, src, n, dst, n)
fn cpi_part1(st: u64, src: u64, n: u64, dst: u64, p: u64, k: u64, enc: u64) -> u64 {
    if p > n {
        return CP_FAIL;
    }
    return cpi_head(st, src + p, n - p, dst + p, k, enc);
}

// Seal pt (n bytes) in parts into o with tag t: 1 when every call took.
@span(st, CP_ST, key, 32, nonce, 12, aad, an, pt, n, o, n, t, 16)
fn cpi_seal(st: u64, key: u64, nonce: u64, aad: u64, an: u64, pt: u64, n: u64, o: u64, t: u64, ps: u64) -> u64 {
    cp_aead_begin(st, key, nonce, aad, an);
    let p = 0;
    let j = 0;
    while p < n && j < CPI_BUF fuel CPI_BUF {
        j = j + 1;
        let k = n - p;
        let q = cpi_part(ps);
        if q < k {
            k = q;
        }
        if cpi_part1(st, pt, n, o, p, k, 1) != k {
            return 0;
        }
        p = p + k;
    }
    return cp_seal_end(st, n, t) != CP_FAIL;
}

// Open ct (n bytes, tag t) in parts into o: cp_open_end's result.
@span(st, CP_ST, key, 32, nonce, 12, aad, an, ct, n, t, 16, o, n)
fn cpi_open(st: u64, key: u64, nonce: u64, aad: u64, an: u64, ct: u64, n: u64, t: u64, o: u64, ps: u64) -> u64 {
    cp_aead_begin(st, key, nonce, aad, an);
    let p = 0;
    let j = 0;
    while p < n && j < CPI_BUF fuel CPI_BUF {
        j = j + 1;
        let k = n - p;
        let q = cpi_part(ps);
        if q < k {
            k = q;
        }
        if cpi_part1(st, ct, n, o, p, k, 0) != k {
            return CP_FAIL;
        }
        p = p + k;
    }
    return cp_open_end(st, n, t);
}

// Every length 0..CPI_MAX (step 1, or 37 on the tl0 rounds), three splits
// each, against cp_seal in the current mode.
@pre(step >= 1 && step <= 64)
fn cpi_run(mode: u64, step: u64) -> u64 {
    let st = rt_alloc(CP_ST);
    let key = rt_alloc(32);
    let nonce = rt_alloc(12);
    let aad = rt_alloc(64);
    let pt = rt_alloc(CPI_BUF);
    let a = rt_alloc(CPI_BUF);
    let b = rt_alloc(CPI_BUF);
    let o = rt_alloc(CPI_BUF);
    let ta = rt_alloc(16);
    let tb = rt_alloc(16);
    cpj_x = 0x2545f4914f6cdd1d;
    let cases = 0;
    let n = 0;
    let it = 0;
    while n <= CPI_MAX && it <= CPI_MAX fuel 10241 {
        it = it + 1;
        let an = (n % 3) * 13;
        cpj_fill(key, 32);
        cpj_fill(nonce, 12);
        cpj_fill(aad, an);
        let i = 0;
        while i < n fuel CPI_BUF {
            store8(pt + i, cpj_rand() & 255);
            i = i + 1;
        }
        cp_seal(key, nonce, aad, an, pt, n, a, ta);
        let s = 0;
        while s < 3 fuel 3 {
            let ps = 64;
            if s == 1 {
                ps = 4096;
            }
            if s == 2 {
                ps = 0;
            }
            if cpi_seal(st, key, nonce, aad, an, pt, n, b, tb, ps) == 0 {
                cpi_fail(n, ps, 1);
            }
            if cpi_same(a, b, n) == 0 || cpi_same(ta, tb, 16) == 0 {
                cpi_fail(n, ps, 2);
            }
            if cpi_open(st, key, nonce, aad, an, a, n, ta, o, ps) != n || cpi_same(o, pt, n) == 0 {
                cpi_fail(n, ps, 3);
            }
            // in place
            if cpi_open(st, key, nonce, aad, an, b, n, tb, b, ps) != n || cpi_same(b, pt, n) == 0 {
                cpi_fail(n, ps, 4);
            }
            // a flipped tag bit, a flipped ciphertext bit
            store8(tb, load8(ta) ^ 128);
            if cpi_open(st, key, nonce, aad, an, a, n, tb, o, ps) != CP_FAIL {
                cpi_fail(n, ps, 5);
            }
            if n > 0 {
                let x = cpj_rand() % n;
                store8(a + x, load8(a + x) ^ 1);
                if cpi_open(st, key, nonce, aad, an, a, n, ta, o, ps) != CP_FAIL {
                    cpi_fail(n, ps, 6);
                }
                store8(a + x, load8(a + x) ^ 1);
            }
            cases = wadd(cases, 1);
            s = s + 1;
        }
        // a part after a part that is not a multiple of 64, a wrong total
        if n >= 128 && n % 64 != 0 {
            cp_aead_begin(st, key, nonce, aad, an);
            cp_seal_part(st, pt, n - 64, b);
            if cp_seal_part(st, pt + n - 64, 64, b + n - 64) != CP_FAIL || cp_seal_end(st, n, tb) != CP_FAIL {
                cpi_fail(n, 0, 7);
            }
            cp_aead_begin(st, key, nonce, aad, an);
            cp_open_part(st, a, n, o);
            if cp_open_end(st, n - 1, ta) != CP_FAIL {
                cpi_fail(n, 0, 8);
            }
        }
        n = n + step;
    }
    vf_puts(bufaddr(cpi_m_ok), 35);
    put_num(mode);
    put(',');
    put(' ');
    put_num(cases);
    vf_puts(bufaddr(cpi_m_ok2), 41);
    put(10);
    flush();
    return 0;
}

fn main() -> u64 {
    if argc() >= 2 {
        cpj_cross();
        cpj_po = 1;
        cpj_cross();
        cpj_po = 0;
        let m = cp_use_jit();
        cpi_run(m, 1);
        if m > 1 {
            cp_jit_cc = 0;
            cpi_run(1, 1);
        }
        cp_use_generic();
        return cpi_run(0, 37);
    }
    cp_use_jit();
    return chacha20poly1305_drv_main();
}
