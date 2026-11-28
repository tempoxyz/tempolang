// Test driver for crypto/chacha_jit.tl (build: tlc build0 rt.tl
// crypto/chacha20poly1305.tl crypto/jit_map.tl crypto/x86_jit.tl
// crypto/chacha_jit.tl crypto/drivers/chacha20poly1305.tl
// crypto/drivers/chacha20poly1305_jit.tl -o cpj). With no argument: the
// vector lines of drivers/chacha20poly1305.tl (chacha20poly1305_drv_main) on stdin, run on the
// generated code. With "x": seal and open every length 0..1100 with four
// aad lengths, on the generated code and on the tl0 rounds, and the two
// must agree byte for byte (in place too), first with both generated
// (mode 2 when cpuid has AVX-512, else 1), then with Poly1305 alone (mode
// 1, the path a CPU without AVX-512 takes).

var cpj_x: u64;
var cpj_po: u64;              // 1: Poly1305 generated, ChaCha20 in tl0
var cpj_m_bad: [u8; 48] = "chacha20poly1305 jit: MISMATCH n=";
var cpj_m_aad: [u8; 8] = " aad=";
var cpj_m_step: [u8; 8] = " step=";
var cpj_m_mode: [u8; 32] = "chacha20poly1305 jit: mode ";
var cpj_m_ok: [u8; 48] = " seals and opens agree with the tl0 rounds";

// The bytes at a up to the first 0.
fn cpj_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 64 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn cpj_rand() -> u64 {
    let x = cpj_x;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    cpj_x = x;
    return x;
}

fn cpj_fail(n: u64, an: u64, what: u64) -> u64 {
    cpj_puts(bufaddr(cpj_m_bad));
    put_num(n);
    cpj_puts(bufaddr(cpj_m_aad));
    put_num(an);
    cpj_puts(bufaddr(cpj_m_step));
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

fn cpj_cross() -> u64 {
    let mode = cp_use_jit();
    let key = arena_alloc(64);
    let aad = arena_alloc(64);
    let pt = arena_alloc(1200);
    let a = arena_alloc(1200);
    let b = arena_alloc(1200);
    let o = arena_alloc(1200);
    cpj_x = 0x9e3779b97f4a7c15;
    let cases = 0;
    let n = 0;
    while n <= 1100 fuel 1101 {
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
            let i = 0;
            while i < 44 fuel 44 {
                store8(key + i, cpj_rand() & 255);
                i = i + 1;
            }
            i = 0;
            while i < an fuel 64 {
                store8(aad + i, cpj_rand() & 255);
                i = i + 1;
            }
            i = 0;
            while i < n fuel 1200 {
                store8(pt + i, cpj_rand() & 255);
                i = i + 1;
            }
            cpj_jit();
            cp_seal(key, key + 32, aad, an, pt, n, a, a + n);
            cp_use_generic();
            cp_seal(key, key + 32, aad, an, pt, n, b, b + n);
            i = 0;
            while i < n + 16 fuel 1216 {
                if load8(a + i) != load8(b + i) {
                    cpj_fail(n, an, 1);
                }
                i = i + 1;
            }
            cpj_jit();
            if cp_open(key, key + 32, aad, an, a, n, a + n, o) != n {
                cpj_fail(n, an, 2);
            }
            i = 0;
            while i < n fuel 1200 {
                if load8(o + i) != load8(pt + i) {
                    cpj_fail(n, an, 3);
                }
                i = i + 1;
            }
            // in place, and a flipped tag bit must fail
            i = 0;
            while i < n fuel 1200 {
                store8(a + i, load8(pt + i));
                i = i + 1;
            }
            cp_seal(key, key + 32, aad, an, a, n, a, a + n);
            cp_open(key, key + 32, aad, an, a, n, a + n, a);
            i = 0;
            while i < n fuel 1200 {
                if load8(a + i) != load8(pt + i) {
                    cpj_fail(n, an, 4);
                }
                i = i + 1;
            }
            store8(b + n, load8(b + n) ^ 1);
            if cp_open(key, key + 32, aad, an, b, n, b + n, o) != CP_FAIL {
                cpj_fail(n, an, 5);
            }
            cases = cases + 1;
            j = j + 1;
        }
        n = n + 1;
    }
    cpj_puts(bufaddr(cpj_m_mode));
    put_num(mode - cpj_po);
    put(',');
    put(' ');
    put_num(cases);
    cpj_puts(bufaddr(cpj_m_ok));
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
    return cd_run();
}
@legacy;
