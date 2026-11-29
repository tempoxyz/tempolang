// Test driver for crypto/chacha_jit.tl, built by tests/crypto/chacha20poly1305/
// run.sh (rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/chacha20poly1305.tl
// crypto/jit_map.tl crypto/x86_jit.tl crypto/chacha_jit.tl
// crypto/drivers/vecfile.tl crypto/drivers/chacha20poly1305.tl
// crypto/drivers/chacha20poly1305_jit.tl x86dec.tl crypto/jit_bound.tl
// crypto/jit_bound_cp.tl).
// With no argument: the vector lines of drivers/chacha20poly1305.tl
// (chacha20poly1305_drv_main) on stdin, run on the generated code. With
// "x": seal and open every length 0..1100 with four aad lengths, on the
// generated code and on the tl0 rounds, and the two must agree byte for
// byte (in place too), first with both generated (mode 2 when cpuid has
// AVX-512, else 1), then with Poly1305 alone (mode 1, the path a CPU
// without AVX-512 takes).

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

fn main() -> u64 {
    if argc() >= 2 {
        cpj_cross();
        cpj_po = 1;
        return cpj_cross();
    }
    cp_use_jit();
    return chacha20poly1305_drv_main();
}
