// xe_ring_test.tl: property test of xe's SPSC rings (src-tl/xe/xe_ring.tl)
// across a real fork, tests/xe/run.sh.
//
//   xe_ring_test SEED N RSZ
//
// A producer process (xm_spawn) writes N records of RSZ bytes (256: with a
// raw-bytes arena, variable lengths 1..300; 8: refs) into a small ring
// (8..256 records, the arena 1-8 KiB, so both wrap thousands of times) in
// random batches of 1..256 with random pauses; the consumer (this process)
// reads them in random batches with random pauses, sleeping on the futex
// when the ring is empty. Every record must arrive once, in order, with
// its bytes (and its raw bytes) intact. A forked copy of the producer must
// halt at its first publish (exit 102, before it writes), and so must a
// forked copy of the consumer at its first release. Prints
//   xe_ring seed= n= rsz= cap= got= bad= sleeps= wakes= fork= ok=
// and exits 1 unless ok.

var xrt_x: u64;               // the PRNG

@total fn xrt_rnd() -> u64 {
    let x = xrt_x;
    x = x ^ (x >> 12);
    x = x ^ (x << 25);
    x = x ^ (x >> 27);
    xrt_x = x;
    return wmul(x, 0x2545F4914F6CDD1D);
}

@total fn xrt_mix(i: u64) -> u64 {
    let z = wmul(wadd(i, 0x9E3779B97F4A7C15), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 31), 0x94D049BB133111EB);
    return z ^ (z >> 29);
}

@total fn xrt_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = sys_argv_raw(i);
    let v = 0;
    let k = 0;
    while k < n && k < 20 fuel 20 {
        let c = sys_arg[k];
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + (c - '0');
        }
        k = k + 1;
    }
    return v;
}

// Spins about ns nanoseconds.
@total fn xrt_pause(ns: u64) -> u64 {
    let t = wadd(r3s_now(), ns);
    let k = 0;
    while k < 100000000 && r3s_now() < t fuel 100000000 {
        k = k + 1;
    }
    return 0;
}

// The raw length of record i (1..300).
@total fn xrt_len(i: u64) -> u64 {
    return 1 + xrt_mix(i ^ 0x5555) % 300;
}

// The producer: n records into ring q (raw bytes into arena b when rsz is
// 256); res: the shared result words.
@span(res, 64) fn xrt_produce(q: u64, b: u64, rsz: u64, n: u64, res: u64) -> u64 {
    xq_claim(q);
    if b != XQ_NONE {
        xq_claim(b);
    }
    // a forked copy of the producer halts at its first publish
    let h0 = xq_head(q);
    let g = r3s_fork();
    if g == 0 {
        store64(res + 16, 1);
        let pg = xq_prod(q);
        store64(res + 24, 1);
        xq_publish(pg, q, 1);
        return r3s_exit(0);
    }
    if g < 18446744073709547520 {
        r3s_reap(g, 0);
    }
    if load64(xq_c(q)) != h0 {
        store64(res + 24, 2);
    }
    let p = xq_prod(q);
    let pb = p;
    if b != XQ_NONE {
        pb = xq_prod(b);
    }
    let i = 0;
    let it = 0;
    while i < n && it < 1000000000 fuel 1000000000 {
        it = it + 1;
        let want = 1 + xrt_rnd() % 256;
        if want > n - i {
            want = n - i;
        }
        let m = xq_room_wait(p, q, want, 1000000);
        let h = xq_head(q);
        let j = 0;
        while j < m && i < n && j < 256 fuel 256 {
            let r = xq_at(q, wadd(h, j), rsz);
            if rsz == 256 {
                let len = xrt_len(i);
                let off = xb_reserve(pb, b, len);
                if off == XQ_NONE {
                    break;
                }
                let raw = xb_at(b, off, len);
                let k = 0;
                while k < len && k < 300 fuel 300 {
                    store8(raw + k, wadd(wmul(i, 31), k) & 255);
                    k = k + 1;
                }
                store64(r, i);
                store64(r + 8, xrt_mix(i));
                store64(r + 72, len);
                store64(r + 80, off);
                store64(r + 248, i ^ 18446744073709551615);
            } else {
                store64(r, i);
            }
            j = j + 1;
            i = i + 1;
        }
        if j != 0 {
            xq_publish(p, q, j);
        }
        if xrt_rnd() % 64 == 0 {
            xrt_pause(xrt_rnd() % 200000);
        }
    }
    store64(res, i);
    store64(res + 8, xq_wakes(q));
    return r3s_exit(0);
}

fn main() -> u64 {
    let seed = xrt_num(1, 1);
    let n = xrt_num(2, 100000);
    let big = xrt_num(3, 256) == 256;
    let rsz = 8 + 248 * big;
    xrt_x = wadd(xrt_mix(seed), 1);
    let cap = 1 << (3 + xrt_rnd() % 6);
    let ab = 1 << (10 + xrt_rnd() % 4);
    xm_init(16777216);
    let q = xq_new(cap, rsz, 0);
    let b = XQ_NONE;
    if rsz == 256 {
        b = xb_new(ab);
    }
    let res = xm_alloc(64);
    xm_fault();
    let pid = xm_spawn(XM_NOCPU);
    if pid == 0 {
        return xrt_produce(q, b, rsz, n, res);
    }
    xq_claim_cons(q);
    if b != XQ_NONE {
        xq_claim_cons(b);
    }
    // a forked copy of the consumer halts at its first release
    let t0 = xq_released(q);
    let g = r3s_fork();
    if g == 0 {
        store64(res + 32, 1);
        let cg = xq_cons(q);
        store64(res + 40, 1);
        xq_release(cg, q, 0);
        return r3s_exit(0);
    }
    if g < 18446744073709547520 {
        r3s_reap(g, 0);
    }
    let c = xq_cons(q);
    let cb = c;
    if b != XQ_NONE {
        cb = xq_cons(b);
    }
    let got = 0;
    let bad = 0;
    let it = 0;
    while got < n && it < 1000000000 fuel 1000000000 {
        it = it + 1;
        let max = 1 + xrt_rnd() % 256;
        let k = xq_wait(c, q, max, 2000000);
        let t = xq_pos(q);
        let rend = 0;
        let j = 0;
        while j < k && j < 256 fuel 256 {
            let r = xq_at(q, wadd(t, j), rsz);
            if load64(r) != got {
                bad = wadd(bad, 1);
            }
            if rsz == 256 {
                let len = load64(r + 72);
                let off = load64(r + 80);
                if load64(r + 8) != xrt_mix(got) || load64(r + 248) != (got ^ 18446744073709551615) || len != xrt_len(got) || len > 300 {
                    bad = wadd(bad, 1);
                } else {
                    let raw = xb_at(b, off, len);
                    let m = 0;
                    while m < len && m < 300 fuel 300 {
                        if load8(raw + m) != wadd(wmul(got, 31), m) & 255 {
                            bad = wadd(bad, 1);
                        }
                        m = m + 1;
                    }
                    rend = wadd(off, len);
                }
            }
            got = wadd(got, 1);
            j = j + 1;
        }
        if k != 0 {
            xq_release(c, q, k);
            if rend != 0 {
                xb_release(cb, b, rend);
            }
        }
        if xrt_rnd() % 64 == 0 {
            xrt_pause(xrt_rnd() % 200000);
        }
    }
    xm_join(0);
    let fork_ok = load64(res + 16) == 1 && load64(res + 24) == 0 && load64(res + 32) == 1 && load64(res + 40) == 0 && xq_released(q) == got && t0 == 0;
    let sleeps = xq_sleeps(q);
    let ok = got == n && bad == 0 && load64(res) == n && fork_ok && (sleeps != 0 || n < 10000);
    put('x'); put('e'); put('_'); put('r'); put('i'); put('n'); put('g');
    put(' '); put('s'); put('e'); put('e'); put('d'); put('='); put_num(seed);
    put(' '); put('n'); put('='); put_num(n);
    put(' '); put('r'); put('s'); put('z'); put('='); put_num(rsz);
    put(' '); put('c'); put('a'); put('p'); put('='); put_num(cap);
    put(' '); put('g'); put('o'); put('t'); put('='); put_num(got);
    put(' '); put('b'); put('a'); put('d'); put('='); put_num(bad);
    put(' '); put('s'); put('l'); put('e'); put('e'); put('p'); put('s'); put('='); put_num(sleeps);
    put(' '); put('w'); put('a'); put('k'); put('e'); put('s'); put('='); put_num(load64(res + 8));
    put(' '); put('f'); put('o'); put('r'); put('k'); put('='); put_num(fork_ok);
    put(' '); put('o'); put('k'); put('='); put_num(ok);
    put(10);
    flush();
    if ok {
        return 0;
    }
    return 1;
}
