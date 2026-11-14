// keccak256_many (crypto/keccak.tl) against the reference permutation:
// pseudo-random messages of lengths 0..2000 (and every length around the
// rate's multiples up to 4500, past the 8-way code's 32-block limit) in
// batches of 1..300, digests compared with keccak256_mem on
// ct_keccak_f_ref; one batch hashes in place (dst = src). Build: tlc
// build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/x86_jit.tl
// crypto/keccak_jit.tl crypto/drivers/keccak_many.tl. Run by
// tests/crypto/keccak/run.sh.
//   keccak_many        on keccak_use_jit() (8-way AVX-512 when cpuid has it)
//   keccak_many p      xjk_ok = 2 first: the plain fallback (one at a time)
//   keccak_many g      without keccak_use_jit(): ct_keccak_f one at a time
//   keccak_many b MS   hashes/s of keccak256 and keccak256_many at 32, 136,
//                      532 bytes and mixed 70..600 (MS CPU ms each)

var km_rng: u64;
var km_m0: [u8; 32] = "keccak256_many: ";

var km_m1: [u8; 64] = " messages of 0..4492 bytes (301 ending at a PROT_NONE page) in ";
var km_m2: [u8; 48] = " batches, keccak256 and sha3-256 each, ";
var km_m3: [u8; 32] = "8-way AVX-512";
var km_m4: [u8; 32] = "one at a time (generated code)";
var km_m5: [u8; 32] = "one at a time (ct_keccak_f)";
var km_m6: [u8; 16] = ", mismatches ";
var km_arg: [u8; 16];
var km_ts: [u8; 16];

fn km_next(n: u64) -> u64 {
    km_rng = wadd(wmul(km_rng, 6364136223846793005), 1442695040888963407);
    return (km_rng >> 33) % n;
}

fn km_ns() -> u64 {
    if syscall6(228, 2, bufaddr(km_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(km_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn km_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 64 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn km_say(a: u64, b: u64, c: u64, d: u64) -> u64 {
    put(a);
    put(b);
    put(c);
    return put(d);
}

// cnt messages: lengths at lens, addresses at srcs, data at buf
fn km_fill(cnt: u64, buf: u64, srcs: u64, lens: u64) -> u64 {
    let off = 0;
    let i = 0;
    while i < cnt fuel 1000000 {
        let n = km_next(2001);
        if i >= cnt - 300 {
            // around the rate's multiples, up to 4488 (33 blocks)
            let r = i - (cnt - 300);
            n = r;
            if r >= 4 {
                n = 136 * (r / 9) + r % 9 - 4;
            }
        }
        store64(srcs + 8 * i, buf + off);
        store64(lens + 8 * i, n);
        let j = 0;
        while j < n fuel 8192 {
            store8(buf + off + j, km_next(256));
            j = j + 1;
        }
        off = off + n + km_next(9);
        i = i + 1;
    }
    return off;
}

fn km_test(mode: u64) -> u64 {
    let cnt = 4300;
    let buf = arena_alloc(cnt * 2010 + 8192);
    let srcs = arena_alloc(8 * cnt);
    let lens = arena_alloc(8 * cnt);
    let dsts = arena_alloc(8 * cnt);
    let ref = arena_alloc(32 * cnt);
    let ref3 = arena_alloc(32 * cnt);
    let got = arena_alloc(32 * cnt);
    km_rng = 7;
    km_fill(cnt, buf, srcs, lens);
    k_use_ref = 1;
    let i = 0;
    while i < cnt fuel 1000000 {
        keccak256_mem(load64(srcs + 8 * i), load64(lens + 8 * i));
        let j = 0;
        while j < 32 fuel 32 {
            store8(ref + 32 * i + j, kout[j]);
            j = j + 1;
        }
        sha3_256_mem(load64(srcs + 8 * i), load64(lens + 8 * i));
        j = 0;
        while j < 32 fuel 32 {
            store8(ref3 + 32 * i + j, kout[j]);
            j = j + 1;
        }
        i = i + 1;
    }
    k_use_ref = 0;
    if mode == 'p' {
        xjk_ok = 2;
    }
    if mode != 'g' {
        keccak_use_jit();
    }
    if (mode == 'p' || mode == 'g') && k_jit8 != 0 {
        exit(3);
    }
    i = 0;
    while i < cnt fuel 1000000 {
        store64(dsts + 8 * i, got + 32 * i);
        store64(got + 32 * i, 0);
        i = i + 1;
    }
    let batches = 0;
    i = 0;
    while i < cnt fuel 1000000 {
        let b = 1 + km_next(300);
        if b > cnt - i {
            b = cnt - i;
        }
        keccak256_many(b, srcs + 8 * i, lens + 8 * i, dsts + 8 * i);
        batches = batches + 1;
        i = i + b;
    }
    // in place: 64 messages of 32..2000 bytes copied out, dst = src
    let tmp = arena_alloc(64 * 2008);
    let ts = arena_alloc(8 * 64);
    let tl = arena_alloc(8 * 64);
    let tidx = arena_alloc(8 * 64);
    let k = 0;
    i = 0;
    while k < 64 fuel 1000000 {
        let n = load64(lens + 8 * i);
        if n >= 32 {
            let j = 0;
            while j < n fuel 4096 {
                store8(tmp + 2008 * k + j, load8(load64(srcs + 8 * i) + j));
                j = j + 1;
            }
            store64(ts + 8 * k, tmp + 2008 * k);
            store64(tl + 8 * k, n);
            store64(tidx + 8 * k, i);
            k = k + 1;
        }
        i = i + 1;
    }
    keccak256_many(64, ts, tl, ts);
    batches = batches + 1;
    let bad = 0;
    // one at a time: keccak256 and sha3_256_mem
    let one = arena_alloc(32);
    i = 0;
    while i < cnt fuel 1000000 {
        keccak256(load64(srcs + 8 * i), load64(lens + 8 * i), one);
        sha3_256_mem(load64(srcs + 8 * i), load64(lens + 8 * i));
        let j = 0;
        while j < 32 fuel 32 {
            if load8(one + j) != load8(ref + 32 * i + j) || kout[j] != load8(ref3 + 32 * i + j) {
                bad = bad + 1;
                j = 32;
            } else {
                j = j + 1;
            }
        }
        i = i + 1;
    }
    // messages ending at an inaccessible page: n = 0..300 bytes before
    // it, hashed in place against copies hashed in the arena
    let pg = mmap(131072);
    mprotect(pg + 65536, 65536, 0);
    i = 0;
    while i < 65536 fuel 65536 {
        store8(pg + i, km_next(256));
        i = i + 1;
    }
    let es = arena_alloc(8 * 301);
    let el = arena_alloc(8 * 301);
    let ed = arena_alloc(8 * 301);
    let eo = arena_alloc(32 * 301);
    let cp = arena_alloc(304);
    i = 0;
    while i < 301 fuel 301 {
        let p = pg + 65536 - i;
        store64(es + 8 * i, p);
        store64(el + 8 * i, i);
        store64(ed + 8 * i, eo + 32 * i);
        let j = 0;
        while j < i fuel 301 {
            store8(cp + j, load8(p + j));
            j = j + 1;
        }
        keccak256(cp, i, one);
        keccak256(p, i, cp);
        j = 0;
        while j < 32 fuel 32 {
            if load8(cp + j) != load8(one + j) {
                bad = bad + 1;
                j = 32;
            } else {
                j = j + 1;
            }
        }
        store64(cp, load64(one));
        store64(cp + 8, load64(one + 8));
        store64(cp + 16, load64(one + 16));
        store64(cp + 24, load64(one + 24));
        store64(ref3 + 32 * i, load64(one));
        store64(ref3 + 32 * i + 8, load64(one + 8));
        store64(ref3 + 32 * i + 16, load64(one + 16));
        store64(ref3 + 32 * i + 24, load64(one + 24));
        i = i + 1;
    }
    keccak256_many(301, es, el, ed);
    i = 0;
    while i < 301 * 4 fuel 1204 {
        if load64(eo + 8 * i) != load64(ref3 + 8 * i) {
            bad = bad + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < cnt fuel 1000000 {
        let j = 0;
        while j < 32 fuel 32 {
            if load8(got + 32 * i + j) != load8(ref + 32 * i + j) {
                bad = bad + 1;
                j = 32;
            } else {
                j = j + 1;
            }
        }
        i = i + 1;
    }
    k = 0;
    while k < 64 fuel 64 {
        let x = load64(tidx + 8 * k);
        let j = 0;
        while j < 32 fuel 32 {
            if load8(tmp + 2008 * k + j) != load8(ref + 32 * x + j) {
                bad = bad + 1;
                j = 32;
            } else {
                j = j + 1;
            }
        }
        k = k + 1;
    }
    km_puts(bufaddr(km_m0));
    put_num(cnt + 64 + 301);
    km_puts(bufaddr(km_m1));
    put_num(batches);
    km_puts(bufaddr(km_m2));
    if k_jit8 != 0 {
        km_puts(bufaddr(km_m3));
    } else if mode != 'g' {
        km_puts(bufaddr(km_m4));
    } else {
        km_puts(bufaddr(km_m5));
    }
    km_puts(bufaddr(km_m6));
    put_num(bad);
    put('\n');
    flush();
    if bad != 0 {
        return 1;
    }
    return 0;
}

// rate of n-byte hashes (n = 0: mixed 70..600), batches of 256 when many
fn km_rate(n: u64, many: u64, ms: u64, buf: u64, srcs: u64, lens: u64, dsts: u64) -> u64 {
    km_rng = 11;
    let i = 0;
    while i < 256 fuel 256 {
        let l = n;
        if n == 0 {
            l = 70 + km_next(531);
        }
        store64(srcs + 8 * i, buf + 640 * i);
        store64(lens + 8 * i, l);
        store64(dsts + 8 * i, buf + 640 * 256 + 32 * i);
        i = i + 1;
    }
    let c = 0;
    let t0 = km_ns();
    let el = 0;
    while el < ms * 1000000 fuel 1099511627776 {
        if many {
            keccak256_many(256, srcs, lens, dsts);
        } else {
            i = 0;
            while i < 256 fuel 256 {
                keccak256(load64(srcs + 8 * i), load64(lens + 8 * i), load64(dsts + 8 * i));
                i = i + 1;
            }
        }
        c = c + 256;
        el = km_ns() - t0;
    }
    return c * 1000000000 / el;
}

fn km_bench(ms: u64) -> u64 {
    keccak_use_jit();
    let buf = arena_alloc(640 * 256 + 32 * 256);
    let i = 0;
    while i < 640 * 256 fuel 1000000 {
        store8(buf + i, (i * 7) & 255);
        i = i + 1;
    }
    let srcs = arena_alloc(8 * 256);
    let lens = arena_alloc(8 * 256);
    let dsts = arena_alloc(8 * 256);
    let s = 0;
    while s < 4 fuel 4 {
        let n = 32;
        if s == 1 { n = 136; }
        if s == 2 { n = 532; }
        if s == 3 { n = 0; }
        put_num(n);
        km_say(' ', 'B', ':', ' ');
        put_num(km_rate(n, 0, ms, buf, srcs, lens, dsts));
        km_say(' ', '/', 's', ' ');
        km_say('s', 'i', 'n', 'g');
        km_say('l', 'e', ',', ' ');
        put_num(km_rate(n, 1, ms, buf, srcs, lens, dsts));
        km_say(' ', '/', 's', ' ');
        km_say('m', 'a', 'n', 'y');
        put('\n');
        flush();
        s = s + 1;
    }
    return 0;
}

fn main() -> u64 {
    let m = 0;
    if argc() >= 2 {
        argv(1, km_arg, 0, 8);
        m = km_arg[0];
    }
    if m == 'b' {
        let ms = 300;
        if argc() >= 3 {
            argv(2, km_arg, 0, 8);
            ms = 0;
            let j = 0;
            while km_arg[j] >= '0' && km_arg[j] <= '9' fuel 8 {
                ms = ms * 10 + km_arg[j] - '0';
                j = j + 1;
            }
        }
        return km_bench(ms);
    }
    return km_test(m);
}
@legacy;
