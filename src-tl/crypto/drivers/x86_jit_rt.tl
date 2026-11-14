// Run-time check of crypto/x86_jit.tl's two generated functions (build:
// tlc build0 rt.tl crypto/sha256.tl crypto/blake2f.tl crypto/x86_jit.tl
// crypto/sha256_shani.tl crypto/drivers/x86_jit_rt.tl -o x). "x" builds both, runs them through
// call2 on LCG-random inputs and compares with tl0 references: blake2b's
// 10-round loop (300 runs of 1..3 blocks from random v, m) against
// crypto/blake2f.tl's b2f_rounds and a private reference (xr_*, itself
// checked on BLAKE2b-512("abc")), plus 100 EIP-152 F calls blake2f(...)
// with b2f_jit set to the JIT vs unset (rounds 0..50); sha256 (1..4 blocks from random H)
// against crypto/sha256.tl's ct_sha256_block; when cpuid reports SHA-NI
// (x86_jit.tl's xjn_have), xjn_sha256_build's code (300 runs of 1..8
// unaligned blocks from random H) against ct_sha256_block and 300 random
// messages (0..1200 bytes in 3 pieces) through crypto/sha256_shani.tl's
// sha256_use_shani vs the tl0 rounds, else "sha-ni: skipped (no cpu
// support)" ("x z" forces that path). Needs crypto/sha256_shani.tl in the
// build. Prints MISMATCH lines and
// "x86_jit: N blake2b + M sha256 run-time checks ok"; exit 1 on any
// mismatch. Bench modes (time them with /usr/bin/time): "x b N" / "x B N"
// run N blake2b 10-round blocks on the JIT / b2f_rounds, "x s N" /
// "x S N" N sha256 blocks on the JIT / ct_sha256_block, "x n N" N on the
// SHA-NI code.

var mode: [u8; 16];
var xr_rng: u64;
var xr_v: [u64; 16];
var xr_m: [u64; 16];
var xr_sigma: [u8; 160] = "0123456789abcdefea489fd61c02b753b8c052fdae3671947931dcbe265a40f8905724afe1bc683d2c6a0b834d75fe19c51fed4a0763928bdb7ec13950f4862a6fe9b308c2d714a5a2847615fb9e3cd0";

fn xr_next() -> u64 {
    xr_rng = wadd(wmul(xr_rng, 6364136223846793005), 1442695040888963407);
    let hi = xr_rng >> 32;
    xr_rng = wadd(wmul(xr_rng, 6364136223846793005), 1442695040888963407);
    return (hi << 32) | (xr_rng >> 32);
}

fn xr_ror(x: u64, n: u64) -> u64 {
    return (x >> n) | ((x & ((1 << n) - 1)) << (64 - n));
}

fn xr_sg(i: u64) -> u64 {
    let c = xr_sigma[i];
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

fn xr_g(a: u64, b: u64, c: u64, d: u64, x: u64, y: u64) -> u64 {
    xr_v[a] = wadd(wadd(xr_v[a], xr_v[b]), x);
    xr_v[d] = xr_ror(xr_v[d] ^ xr_v[a], 32);
    xr_v[c] = wadd(xr_v[c], xr_v[d]);
    xr_v[b] = xr_ror(xr_v[b] ^ xr_v[c], 24);
    xr_v[a] = wadd(wadd(xr_v[a], xr_v[b]), y);
    xr_v[d] = xr_ror(xr_v[d] ^ xr_v[a], 16);
    xr_v[c] = wadd(xr_v[c], xr_v[d]);
    xr_v[b] = xr_ror(xr_v[b] ^ xr_v[c], 63);
    return 0;
}

// r rounds on xr_v with message xr_m (round i uses sigma[i % 10]).
fn xr_rounds(r: u64) -> u64 {
    let i = 0;
    while i < r fuel 1099511627776 {
        let s = 16 * (i % 10);
        xr_g(0, 4, 8, 12, xr_m[xr_sg(s)], xr_m[xr_sg(s + 1)]);
        xr_g(1, 5, 9, 13, xr_m[xr_sg(s + 2)], xr_m[xr_sg(s + 3)]);
        xr_g(2, 6, 10, 14, xr_m[xr_sg(s + 4)], xr_m[xr_sg(s + 5)]);
        xr_g(3, 7, 11, 15, xr_m[xr_sg(s + 6)], xr_m[xr_sg(s + 7)]);
        xr_g(0, 5, 10, 15, xr_m[xr_sg(s + 8)], xr_m[xr_sg(s + 9)]);
        xr_g(1, 6, 11, 12, xr_m[xr_sg(s + 10)], xr_m[xr_sg(s + 11)]);
        xr_g(2, 7, 8, 13, xr_m[xr_sg(s + 12)], xr_m[xr_sg(s + 13)]);
        xr_g(3, 4, 9, 14, xr_m[xr_sg(s + 14)], xr_m[xr_sg(s + 15)]);
        i = i + 1;
    }
    return 0;
}

var xr_bad: u64;

// The reference itself against BLAKE2b-512("abc") (RFC 7693 appendix A):
// h0 = IV0 ^ 0x01010040, 12 rounds over v = h || IV with t = 3 and the
// final flag, then h0 ^= v0 ^ v8 must be 0x0d4d1c983fa580ba (digest bytes
// ba 80 a5 3f 98 1c 4d 0d).
fn xr_selftest() -> u64 {
    xr_v[0] = 0x6a09e667f3bcc908 ^ 0x01010040;
    xr_v[1] = 0xbb67ae8584caa73b;
    xr_v[2] = 0x3c6ef372fe94f82b;
    xr_v[3] = 0xa54ff53a5f1d36f1;
    xr_v[4] = 0x510e527fade682d1;
    xr_v[5] = 0x9b05688c2b3e6c1f;
    xr_v[6] = 0x1f83d9abfb41bd6b;
    xr_v[7] = 0x5be0cd19137e2179;
    let i = 0;
    while i < 8 fuel 8 {
        xr_v[8 + i] = xr_v[i];
        xr_m[i] = 0;
        xr_m[8 + i] = 0;
        i = i + 1;
    }
    xr_v[8] = 0x6a09e667f3bcc908;
    let h0 = xr_v[0];
    xr_v[12] = xr_v[12] ^ 3;
    xr_v[14] = xr_v[14] ^ 18446744073709551615;
    xr_m[0] = 0x636261;
    xr_rounds(12);
    if (h0 ^ xr_v[0] ^ xr_v[8]) != 0x0d4d1c983fa580ba {
        put_msg(9);
        put('
');
        xr_bad = xr_bad + 1;
    }
    return 0;
}

// One blake2b check: random v, m; nb blocks on the JIT vs 10 nb rounds of
// both references (xr_rounds and crypto/blake2f.tl's b2f_rounds).
fn xr_b2_check(f: u64, st: u64, nb: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        xr_v[i] = xr_next();
        xr_m[i] = xr_next();
        b2f_v[i] = xr_v[i];
        b2f_m[i] = xr_m[i];
        store64(st + 8 * i, xr_v[i]);
        store64(st + 128 + 8 * i, xr_m[i]);
        i = i + 1;
    }
    call2(f, st, nb);
    xr_rounds(10 * nb);
    b2f_rounds(10 * nb);
    i = 0;
    while i < 16 fuel 16 {
        if load64(st + 8 * i) != xr_v[i] || b2f_v[i] != xr_v[i] {
            put_msg(0);
            put_num(nb);
            put_msg(1);
            put_num(i);
            put('\n');
            xr_bad = xr_bad + 1;
            return 1;
        }
        i = i + 1;
    }
    if load64(st + 128) != xr_m[0] || load64(st + 248) != xr_m[15] {
        put_msg(2);
        put('\n');
        xr_bad = xr_bad + 1;
        return 1;
    }
    return 0;
}

// One EIP-152 F check: blake2f with b2f_jit = the JIT vs b2f_jit = 0, on
// random h, m, t, f and rounds 0..50 (whole JIT blocks plus a tl0 rest).
fn xr_f_check(f: u64, h: u64, h2: u64, m: u64, t: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let x = xr_next();
        store64(h + 8 * i, x);
        store64(h2 + 8 * i, x);
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        store64(m + 8 * i, xr_next());
        i = i + 1;
    }
    store64(t, xr_next());
    store64(t + 8, xr_next());
    let rounds = xr_next() % 51;
    let fin = xr_next() & 1;
    b2f_jit = 0;
    blake2f(rounds, h, m, t, fin);
    b2f_jit = f;
    blake2f(rounds, h2, m, t, fin);
    b2f_jit = 0;
    i = 0;
    while i < 8 fuel 8 {
        if load64(h + 8 * i) != load64(h2 + 8 * i) {
            put_msg(10);
            put_num(rounds);
            put('\n');
            xr_bad = xr_bad + 1;
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn xr_put32le(a: u64, v: u64) -> u64 {
    store8(a, v & 255);
    store8(a + 1, (v >> 8) & 255);
    store8(a + 2, (v >> 16) & 255);
    store8(a + 3, (v >> 24) & 255);
    return 0;
}

fn xr_get32le(a: u64) -> u64 {
    return load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
}

// One sha256 check: random H and nb random blocks.
fn xr_s2_check(f: u64, st: u64, sb: u64, nb: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        s2h[k] = xr_next() & 4294967295;
        xr_put32le(st + 4 * k, s2h[k]);
        k = k + 1;
    }
    let i = 0;
    while i < 64 * nb fuel 256 {
        store8(sb + i, xr_next() & 255);
        i = i + 1;
    }
    xr_put32le(st + 288, nb);
    call2(f, st, sb);
    let b = 0;
    while b < nb fuel 4 {
        i = 0;
        while i < 64 fuel 64 {
            s2blk[i] = load8(sb + 64 * b + i);
            i = i + 1;
        }
        ct_sha256_block();
        b = b + 1;
    }
    k = 0;
    while k < 8 fuel 8 {
        if xr_get32le(st + 4 * k) != s2h[k] {
            put_msg(3);
            put_num(nb);
            put_msg(4);
            put_num(k);
            put('\n');
            xr_bad = xr_bad + 1;
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// messages, '|'-separated; put_msg(k) prints the k-th.
var xr_msgs: [u8; 240] = "MISMATCH blake2b nb=| v|MISMATCH blake2b m clobbered|MISMATCH sha256 nb=| H|x86_jit: FAIL|x86_jit: | blake2b + | sha256 run-time checks ok|MISMATCH reference blake2b(abc)|MISMATCH blake2f jit vs tl0 rounds=|";

fn put_msg(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while w < k fuel 16 {
        while xr_msgs[i] != '|' fuel 240 {
            i = i + 1;
        }
        i = i + 1;
        w = w + 1;
    }
    while xr_msgs[i] != '|' fuel 240 {
        put(xr_msgs[i]);
        i = i + 1;
    }
    return 0;
}

fn xr_atoi() -> u64 {
    let v = 0;
    let i = 2;
    while mode[i] >= '0' && mode[i] <= '9' fuel 12 {
        v = v * 10 + mode[i] - '0';
        i = i + 1;
    }
    return v;
}

fn main() -> u64 {
    xr_rng = 20261112;
    sha256_consts();
    let st = arena_alloc(512);
    let sb = arena_alloc(512);
    let fb = xj_blake2b_build();
    let fs = xj_sha256_build();
    if argc() > 1 {
        argv(1, mode, 0, 1);
    }
    if mode[0] == 'z' {
        xjn_ok = 2;                 // as if cpuid lacked the SHA extensions
    } else if argc() > 1 {
        argv(2, mode, 2, 12);
        let n = xr_atoi();
        let c = mode[0];
        let i = 0;
        while i < 16 fuel 16 {
            xr_v[i] = xr_next();
            xr_m[i] = xr_next();
            store64(st + 8 * i, xr_v[i]);
            store64(st + 128 + 8 * i, xr_m[i]);
            i = i + 1;
        }
        if c == 'b' {
            call2(fb, st, n);
        } else if c == 'B' {
            b2f_rounds(10 * n);
        } else if c == 'n' {
            if xjn_have() != 1 {
                put_msg2(3);
                put('
');
                flush();
                return 0;
            }
            let fn2 = xjn_sha256_build();
            let j = 0;
            while j < n fuel 1099511627776 {
                xr_put32le(xjn_st + 288, 1);
                call2(fn2, xjn_st, sb);
                j = j + 1;
            }
        } else if c == 's' {
            let j = 0;
            while j < n fuel 1099511627776 {
                xr_put32le(st + 288, 1);
                call2(fs, st, sb);
                j = j + 1;
            }
        } else {
            let j = 0;
            while j < n fuel 1099511627776 {
                ct_sha256_block();
                j = j + 1;
            }
        }
        put_num(load8(st) + (xr_v[0] & 255) + (s2h[0] & 255));
        put('\n');
        flush();
        return 0;
    }
    xr_selftest();
    let nb2 = 0;
    let ns2 = 0;
    while nb2 < 300 fuel 300 {
        xr_b2_check(fb, st, 1 + nb2 % 3);
        nb2 = nb2 + 1;
    }
    let h = arena_alloc(64);
    let h2 = arena_alloc(64);
    let mb = arena_alloc(128);
    let tb = arena_alloc(16);
    let nf = 0;
    while nf < 100 fuel 100 {
        xr_f_check(fb, h, h2, mb, tb);
        nf = nf + 1;
    }
    nb2 = nb2 + nf;
    while ns2 < 300 fuel 300 {
        xr_s2_check(fs, st, sb, 1 + ns2 % 4);
        ns2 = ns2 + 1;
    }
    xr_shani();
    if xr_bad != 0 {
        put_msg(5);
        put('\n');
        flush();
        return 1;
    }
    put_msg(6);
    put_num(nb2);
    put_msg(7);
    put_num(ns2);
    put_msg(8);
    put('\n');
    flush();
    return 0;
}

// ---- SHA-NI (x86_jit.tl's xjn_sha256_build, crypto/sha256_shani.tl)

// One SHA-NI compression check: random H and nb (1..8) random blocks at a
// random offset in sb (unaligned), vs ct_sha256_block; K and the shuffle in
// st must be left as they were.
fn xr_n_check(f: u64, st: u64, sb: u64, nb: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        s2h[k] = xr_next() & 4294967295;
        xr_put32le(st + 4 * k, s2h[k]);
        k = k + 1;
    }
    let off = xr_next() % 16;
    let p = sb + off;
    let i = 0;
    while i < 64 * nb fuel 512 {
        store8(p + i, xr_next() & 255);
        i = i + 1;
    }
    xr_put32le(st + 288, nb);
    let k0 = load64(st + 32);
    let k63 = load64(st + 280);
    let sh = load64(st + 304);
    call2(f, st, p);
    let b = 0;
    while b < nb fuel 8 {
        i = 0;
        while i < 64 fuel 64 {
            s2blk[i] = load8(p + 64 * b + i);
            i = i + 1;
        }
        ct_sha256_block();
        b = b + 1;
    }
    k = 0;
    while k < 8 fuel 8 {
        if xr_get32le(st + 4 * k) != s2h[k] {
            put_msg2(0);
            put_num(nb);
            put_msg(4);
            put_num(k);
            put('\n');
            xr_bad = xr_bad + 1;
            return 1;
        }
        k = k + 1;
    }
    if load64(st + 32) != k0 || load64(st + 280) != k63 || load64(st + 304) != sh {
        put_msg2(1);
        put('\n');
        xr_bad = xr_bad + 1;
        return 1;
    }
    return 0;
}

var xr_dig: [u8; 32];

// One message check: sha256 of a random message (0..1200 bytes, random
// unaligned start, fed in 1..3 random pieces) with sha256_use_shani vs the
// tl0 rounds.
fn xr_msg_check(buf: u64) -> u64 {
    let n = xr_next() % 1201;
    let p = buf + xr_next() % 16;
    let i = 0;
    while i < n fuel 1200 {
        store8(p + i, xr_next() & 255);
        i = i + 1;
    }
    let c1 = xr_next() % (n + 1);
    let c2 = c1 + xr_next() % (n - c1 + 1);
    sha256_use_generic();
    sha256_mem(p, n);
    i = 0;
    while i < 32 fuel 32 {
        xr_dig[i] = s2out[i];
        i = i + 1;
    }
    sha256_use_shani();
    sha256_init();
    sha256_update(p, c1);
    sha256_update(p + c1, c2 - c1);
    sha256_update(p + c2, n - c2);
    sha256_final();
    sha256_use_generic();
    i = 0;
    while i < 32 fuel 32 {
        if s2out[i] != xr_dig[i] {
            put_msg2(2);
            put_num(n);
            put('\n');
            xr_bad = xr_bad + 1;
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

var xr_msgs2: [u8; 200] = "MISMATCH sha-ni nb=|MISMATCH sha-ni K or shuffle clobbered|MISMATCH sha-ni message len=|sha-ni: skipped (no cpu support)|sha-ni: | blocks + | messages vs ct_sha256_block / tl0 rounds ok|";

fn put_msg2(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while w < k fuel 16 {
        while xr_msgs2[i] != '|' fuel 200 {
            i = i + 1;
        }
        i = i + 1;
        w = w + 1;
    }
    while xr_msgs2[i] != '|' fuel 200 {
        put(xr_msgs2[i]);
        i = i + 1;
    }
    return 0;
}

// The SHA-NI checks (300 compressions of 1..8 blocks, 300 messages), or
// the skip line when cpuid lacks the extensions; returns 0.
fn xr_shani() -> u64 {
    if xjn_have() != 1 {
        put_msg2(3);
        put('\n');
        return 0;
    }
    let f = xjn_sha256_build();
    let sb = arena_alloc(1280);
    let nn = 0;
    while nn < 300 fuel 300 {
        xr_n_check(f, xjn_st, sb, 1 + nn % 8);
        nn = nn + 1;
    }
    let nm = 0;
    while nm < 300 fuel 300 {
        xr_msg_check(sb);
        nm = nm + 1;
    }
    if xr_bad == 0 {
        put_msg2(4);
        put_num(nn);
        put_msg2(5);
        put_num(nm);
        put_msg2(6);
        put('\n');
    }
    return 0;
}

@legacy;
