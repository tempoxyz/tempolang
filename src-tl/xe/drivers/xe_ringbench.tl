// xe_ringbench.tl: the xe ring library's microbenchmarks (prefix xv_),
// built into xe_sysbench with src-tl/xe/xe_ring.tl and driven through its
// real API; scripts/engine/xe_sys.sh runs them next to the C reference
// (scripts/engine/xe_sys.c, the same protocols: cached indexes, one index
// store per batch, a fence before reading the sleep flag, futex sleeps with
// a backstop) and takes medians. Lines read xe_sys bench=q... lang=tl.
//
//   xe_sysbench qring  A_CPU B_CPU ESZ B RECORDS PINGPONG POLLS FENCE CAP NT
//   xe_sysbench qarena A_CPU B_CPU RECORDS LMIN LMAX B POLLS SIZE NT
//   xe_sysbench qbar   P ROUNDS KIND POLLS CPU0 CPU1 ...
//   xe_sysbench qwake  A_CPU B_CPU ROUNDS MODE
//
// qring: a producer on A_CPU writes every byte of RECORDS entries of ESZ
// bytes into a CAP-entry ring in batches of B (it waits for room for a whole
// batch, reserves it, writes it, publishes it with one head store); a forked
// consumer on B_CPU peeks whatever is published, reads every byte (checking
// each entry's sequence number) and releases it with one tail store.
// POLLS: pause-polls before a futex sleep. FENCE 0 makes the ring with
// XQ_O_NOFENCE. PINGPONG 1: after each batch the consumer publishes one
// entry on a second ring and the producer waits for it: oneway_ns is half
// that round trip. ns is per batch, ns_rec per entry. NT 1: the ring has
// XQ_O_NT and the producer builds each entry in a private staging buffer and
// writes it with xq_put (non-temporal stores, an sfence before the head
// store); NT 0 writes in place with plain stores.
// qarena: raw-transaction-shaped bytes: per record LMIN..LMAX bytes into a
// SIZE-byte arena (xq_await, xq_aput, write) and a 16-byte (offset, length)
// entry in a ring, published every B records; the consumer reads the bytes
// and releases the arena to the last record's end per batch. ns_rec per
// record, gbs bytes per ns. NT 1: an XQ_O_NT arena written with xq_acopy
// from a staging buffer.
// qbar: P processes on the CPUs pass ROUNDS generations of an xq barrier,
// KIND 0 flat, 1 central; POLLS pause-polls before each futex sleep (0:
// sleep at once; a huge value: spin). ns per generation.
// qwake: one-way latency of a single entry carrying the producer's TSC,
// MODE 0 futex (the consumer is asleep in xq_wait when the entry is
// published: the producer waits for its sleep count to move, then 20 us),
// MODE 1 spin (the consumer polls). ns is the mean, min_ns the least.

const XV_FUEL = 1099511627776;

var xv_s_qring: [u8; 8] = "qring";
var xv_s_qarena: [u8; 8] = "qarena";
var xv_s_qbar: [u8; 8] = "qbar";
var xv_s_qwake: [u8; 8] = "qwake";
var xv_s_flat: [u8; 8] = "flat";
var xv_s_central: [u8; 8] = "central";
var xv_k_esz: [u8; 8] = " esz=";
var xv_k_polls: [u8; 8] = " polls=";
var xv_k_fence: [u8; 8] = " fence=";
var xv_k_cap: [u8; 8] = " cap=";
var xv_k_one: [u8; 16] = " oneway_ns=";
var xv_k_gbs: [u8; 8] = " gbs=";
var xv_k_lmin: [u8; 8] = " lmin=";
var xv_k_lmax: [u8; 8] = " lmax=";
var xv_k_size: [u8; 8] = " size=";
var xv_k_min: [u8; 16] = " min_ns=";
var xv_k_wk: [u8; 16] = " wakes_k=";
var xv_k_tout: [u8; 16] = " touts=";
var xv_k_nt: [u8; 8] = " nt=";
var xv_stg: [u8; 4096];

// ---- entry contents ----

// Every byte of an entry of esz bytes: words s, s + 1, ... (4 bytes: s's low 32 bits).
@total @span(e, esz) fn xv_wr(e: u64, esz: u64, s: u64) -> u64 {
    if esz < 8 {
        if esz >= 4 {
            store8(e, s & 255);
            store8(e + 1, (s >> 8) & 255);
            store8(e + 2, (s >> 16) & 255);
            store8(e + 3, (s >> 24) & 255);
        }
        return 0;
    }
    let j = 0;
    while j + 8 <= esz && j < 4096 fuel 4096 {
        store64(e + j, wadd(s, j));
        j = j + 8;
    }
    return 0;
}

// The sum of an entry's words (4 bytes: their value), its first word in xv_first.
var xv_first: u64;
@total @span(e, esz) fn xv_rd(e: u64, esz: u64) -> u64 {
    if esz < 8 {
        if esz >= 4 {
            let v = load8(e) | (load8(e + 1) << 8) | (load8(e + 2) << 16) | (load8(e + 3) << 24);
            xv_first = v;
            return v;
        }
        return 0;
    }
    xv_first = load64(e);
    let sum = 0;
    let j = 0;
    while j + 8 <= esz && j < 4096 fuel 4096 {
        sum = wadd(sum, load64(e + j));
        j = j + 8;
    }
    return sum;
}

@span(sh, shb) fn xv_spin_until(sh: u64, shb: u64, off: u64, v: u64) -> u64 {
    let k = 0;
    while xb_r64(sh, shb, off) < v && k < XV_FUEL fuel XV_FUEL {
        xo_pause();
        k = k + 1;
    }
    return 0;
}

// ---- qring ----

// Entry i of f built in the staging buffer and written by xq_put.
@pre(esz <= 4096) fn xv_wput(p: XqP, f: RgFree, i: u64, esz: u64, s: u64) -> u64 {
    xv_wr(bufaddr(xv_stg), esz, s);
    return xq_put(p, f, i, bufaddr(xv_stg), esz);
}

session XqBatch {
    RgFree: xv_wput;
}

// The producer's side: n entries (a multiple of b) in batches of b.
@pre(esz <= 4096) fn xv_prod(q: u64, qb: u64, n: u64, b: u64, esz: u64, pp: u64, polls: u64, nt: u64) -> u64 {
    let p = xq_prod(q, 1);
    let s = 0;
    let it = 0;
    while s < n && it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait_room(p, b, polls) < b {
            continue;
        }
        let f = xq_reserve(p, b);
        if f == 0 {
            continue;
        }
        let k = xq_free_n(f);
        let i = 0;
        while i < k && i < 4096 fuel 4096 {
            if nt == 1 {
                xv_wput(p, f, i, esz, wadd(s, i));
            } else {
                xv_wr(xq_slot(p, f, i, esz), esz, wadd(s, i));
            }
            i = i + 1;
        }
        xq_pub(p, f, k);
        s = wadd(s, k);
        if pp == 1 {
            xv_echo_wait(qb, polls);
        }
    }
    return s;
}

// Wait for and release one echo entry on ring qb (the producer consumes it).
fn xv_echo_wait(qb: u64, polls: u64) -> u64 {
    let c = xq_cons(qb, 3);
    let it = 0;
    while it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait(c, polls) != 0 {
            let f = xq_peek(c, 1);
            if f != 0 {
                xq_rel(c, f, 1);
                return 0;
            }
        }
    }
    return 0;
}

// Publish one echo entry on ring qb.
fn xv_echo(qb: u64, polls: u64) -> u64 {
    let p = xq_prod(qb, 4);
    let it = 0;
    while it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        let f = xq_reserve(p, 1);
        if f != 0 {
            xq_pub(p, f, 1);
            return 0;
        }
        xq_wait_room(p, 1, polls);
    }
    return 0;
}

// The consumer's side: results at res (bad @0, sum @8, done @16).
@span(res, 4096) fn xv_cons(q: u64, qb: u64, n: u64, b: u64, esz: u64, pp: u64, polls: u64, res: u64) -> u64 {
    let c = xq_cons(q, 2);
    let s = 0;
    let bad = 0;
    let sum = 0;
    let it = 0;
    while s < n && it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait(c, polls) == 0 {
            continue;
        }
        let f = xq_peek(c, 4096);
        if f == 0 {
            continue;
        }
        let k = xq_full_n(f);
        let i = 0;
        while i < k && i < 4096 fuel 4096 {
            sum = wadd(sum, xv_rd(xq_at(c, f, i, esz), esz));
            let want = wadd(s, i);
            if esz < 8 {
                want = want & 4294967295;
            }
            if xv_first != want {
                bad = wadd(bad, 1);
            }
            i = i + 1;
        }
        xq_rel(c, f, k);
        s = wadd(s, k);
        if pp == 1 && b != 0 && s % b == 0 {
            xv_echo(qb, polls);
        }
    }
    store64(res, bad);
    store64(res + 8, sum);
    store64(res + 16, 1);
    return 0;
}

fn xv_qring() -> u64 {
    let acpu = xb_num(2, 0);
    let bcpu = xb_num(3, 1);
    let esz = xb_num(4, 64);
    let b = xb_num(5, 64);
    let n = xb_num(6, 4194304);
    let pp = xb_num(7, 0);
    let polls = xb_num(8, 1000000);
    let fence = xb_num(9, 1);
    let cap = xb_num(10, 4096);
    let nt = xb_num(11, 0);
    if acpu >= 1024 || bcpu >= 1024 || b < 1 || b > 4096 || b > cap || n > XB_MAXQ || esz > 4096 {
        return xb_halt();
    }
    n = n / b * b;
    let opt = 0;
    if fence == 0 {
        opt = XQ_O_NOFENCE;
    }
    if nt == 1 {
        opt = opt | XQ_O_NT;
    }
    xq_set_role(1);
    let q = xq_new(cap, esz, 1, 2, opt);
    let qb = xq_new(64, 8, 2, 1, opt);
    if q == XQ_NONE || qb == XQ_NONE {
        return xb_halt();
    }
    let res = xo_map(4096, XO_POP);
    let pid = xo_fork();
    if pid == 0 {
        xq_set_role(2);
        xo_pin(bcpu);
        store64(res + 24, 1);
        xv_cons(q, qb, n, b, esz, pp, polls, res);
        xo_exit(0);
    }
    if xo_bad(pid) == 1 {
        return xb_halt();
    }
    xo_pin(acpu);
    xv_spin_until(res, 4096, 24, 1);
    let t0 = xo_now();
    xv_prod(q, qb, n, b, esz, pp, polls, nt);
    xv_spin_until(res, 4096, 16, 1);
    let t1 = xo_now();
    xo_reap(pid);
    let ns = wsub(t1, t0);
    let nb = n / b;
    xb_ps(xb_s_head, 16);
    xb_ps(xv_s_qring, 8);
    xb_kv(xb_k_a, 8, acpu);
    xb_kv(xb_k_bc, 8, bcpu);
    xb_kv(xv_k_esz, 8, esz);
    xb_kv(xb_k_b, 8, b);
    xb_kv(xb_k_pp, 8, pp);
    xb_kv(xv_k_polls, 8, polls);
    xb_kv(xv_k_fence, 8, fence);
    xb_kv(xv_k_cap, 8, cap);
    xb_kv(xv_k_nt, 8, nt);
    xb_ps(xb_s_lang, 16);
    if nb > 0 && n > 0 {
        xb_kfx(xb_k_ns, 8, xb_per(ns, nb));
        xb_kfx(xb_k_nrec, 16, xb_per(ns, n));
        if ns > 0 && n < 18446744073709 {
            xb_kfx(xb_k_mrs, 16, n * 100000 / ns);
        }
        if pp == 1 {
            xb_kfx(xv_k_one, 16, xb_per(ns, nb * 2));
        }
    }
    xb_kfx(xb_k_slk, 16, xb_per(wmul_safe(xq_stat(q, 0), 1000), nb));
    xb_kv(xb_k_err, 8, wadd(load64(res), wsub(1, load64(res + 16))));
    put(10);
    flush();
    return 0;
}

// ---- qarena ----

// Write len bytes at w: whole words, then the tail bytes.
@total @span(w, len) fn xv_fill(w: u64, len: u64, v: u64) -> u64 {
    let j = 0;
    while j + 8 <= len && j < 65536 fuel 65536 {
        store64(w + j, wadd(v, j));
        j = j + 8;
    }
    while j < len && j < 65536 fuel 65536 {
        store8(w + j, v & 255);
        j = j + 1;
    }
    return 0;
}

@total @span(w, len) fn xv_sum(w: u64, len: u64) -> u64 {
    let s = 0;
    let j = 0;
    while j + 8 <= len && j < 65536 fuel 65536 {
        s = wadd(s, load64(w + j));
        j = j + 8;
    }
    while j < len && j < 65536 fuel 65536 {
        s = wadd(s, load8(w + j));
        j = j + 1;
    }
    return s;
}

@total @span(e, 16) fn xv_rec(e: u64, off: u64, len: u64) -> u64 {
    store64(e, off);
    store64(e + 8, len);
    return 0;
}

@total @pre(len <= 4096) fn xv_aone(pa: XqP, len: u64, polls: u64, nt: u64) -> u64 {
    let it = 0;
    while it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        let off = xq_aput(pa, len);
        if off != XQ_NONE {
            if nt == 1 {
                xv_fill(bufaddr(xv_stg), len, off);
                xq_acopy(pa, off, bufaddr(xv_stg), len);
            } else {
                xv_fill(xq_aw(pa, off, len), len, off);
            }
            return off;
        }
        xq_await(pa, len, polls);
    }
    return 0;
}

// The producer: n records (a multiple of b); the bytes written.
@pre(lmax <= 3840) fn xv_aprod(q: u64, a: u64, n: u64, lmin: u64, lmax: u64, b: u64, polls: u64, nt: u64) -> u64 {
    let p = xq_prod(q, 5);
    let pa = xq_prod(a, 6);
    let rng = 88172645463325252;
    let bytes = 0;
    let s = 0;
    let it = 0;
    while s < n && it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait_room(p, b, polls) < b {
            continue;
        }
        let f = xq_reserve(p, b);
        if f == 0 {
            continue;
        }
        let k = xq_free_n(f);
        let i = 0;
        while i < k && i < 4096 fuel 4096 {
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 7);
            rng = rng ^ (rng << 17);
            let len = lmin;
            let span = wsub(lmax, lmin);
            if span != 0 {
                len = wadd(lmin, rng % span);
            }
            if len > 3840 {
                len = 3840;
            }
            let off = xv_aone(pa, len, polls, nt);
            xv_rec(xq_slot(p, f, i, 16), off, len);
            bytes = wadd(bytes, len);
            i = i + 1;
        }
        xq_pub(p, f, k);
        s = wadd(s, k);
    }
    return bytes;
}

@span(e, 16) fn xv_off(e: u64) -> u64 { return load64(e); }
@span(e, 16) fn xv_len(e: u64) -> u64 { return load64(e + 8); }

@span(res, 4096) fn xv_acons(q: u64, a: u64, n: u64, polls: u64, res: u64) -> u64 {
    let c = xq_cons(q, 7);
    let ca = xq_cons(a, 8);
    let s = 0;
    let sum = 0;
    let it = 0;
    while s < n && it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait(c, polls) == 0 {
            continue;
        }
        let f = xq_peek(c, 4096);
        if f == 0 {
            continue;
        }
        let k = xq_full_n(f);
        let end = 0;
        let i = 0;
        while i < k && i < 4096 fuel 4096 {
            let off = xv_off(xq_at(c, f, i, 16));
            let len = xv_len(xq_at(c, f, i, 16));
            if len >= 1 && len <= 65536 {
                sum = wadd(sum, xv_sum(xq_ar(a, off, len), len));
            }
            end = wadd(off, len);
            i = i + 1;
        }
        xq_arel(ca, end);
        xq_rel(c, f, k);
        s = wadd(s, k);
    }
    store64(res + 8, sum);
    store64(res + 16, 1);
    return 0;
}

fn xv_qarena() -> u64 {
    let acpu = xb_num(2, 0);
    let bcpu = xb_num(3, 1);
    let n = xb_num(4, 1048576);
    let lmin = xb_num(5, 100);
    let lmax = xb_num(6, 600);
    let b = xb_num(7, 64);
    let polls = xb_num(8, 1000000);
    let size = xb_num(9, 4194304);
    let nt = xb_num(10, 0);
    if acpu >= 1024 || bcpu >= 1024 || b < 1 || b > 1024 || n > XB_MAXQ || lmin < 1 || lmax < lmin || lmax > 3840 || size < 65536 {
        return xb_halt();
    }
    n = n / b * b;
    xq_set_role(1);
    let q = xq_new(4096, 16, 1, 2, 0);
    let aopt = 0;
    if nt == 1 {
        aopt = XQ_O_NT;
    }
    let a = xq_anew(size, 1, 2, aopt);
    if q == XQ_NONE || a == XQ_NONE {
        return xb_halt();
    }
    let res = xo_map(4096, XO_POP);
    let pid = xo_fork();
    if pid == 0 {
        xq_set_role(2);
        xo_pin(bcpu);
        store64(res + 24, 1);
        xv_acons(q, a, n, polls, res);
        xo_exit(0);
    }
    if xo_bad(pid) == 1 {
        return xb_halt();
    }
    xo_pin(acpu);
    xv_spin_until(res, 4096, 24, 1);
    let t0 = xo_now();
    let bytes = xv_aprod(q, a, n, lmin, lmax, b, polls, nt);
    xv_spin_until(res, 4096, 16, 1);
    let t1 = xo_now();
    xo_reap(pid);
    let ns = wsub(t1, t0);
    xb_ps(xb_s_head, 16);
    xb_ps(xv_s_qarena, 8);
    xb_kv(xb_k_a, 8, acpu);
    xb_kv(xb_k_bc, 8, bcpu);
    xb_kv(xv_k_lmin, 8, lmin);
    xb_kv(xv_k_lmax, 8, lmax);
    xb_kv(xb_k_b, 8, b);
    xb_kv(xv_k_polls, 8, polls);
    xb_kv(xv_k_size, 8, size);
    xb_kv(xv_k_nt, 8, nt);
    xb_ps(xb_s_lang, 16);
    if n > 0 && ns > 0 {
        xb_kfx(xb_k_ns, 8, xb_per(ns, n / b));
        xb_kfx(xb_k_nrec, 16, xb_per(ns, n));
        if bytes < 184467440737095 {
            xb_kfx(xv_k_gbs, 8, bytes * 100 / ns);
        }
    }
    xb_kv(xb_k_err, 8, wsub(1, load64(res + 16)));
    put(10);
    flush();
    return 0;
}

// ---- qbar ----

var xv_cpus: [u64; 16];

fn xv_qbar() -> u64 {
    let p = xb_num(2, 2);
    let rounds = xb_num(3, 1000000);
    let kind = xb_num(4, 0);
    let polls = xb_num(5, 1000000000);
    if p < 2 || p > 16 || rounds < 1 || rounds >= XB_MAXQ || kind > 1 {
        return xb_halt();
    }
    let i = 0;
    while i < p && i < 16 fuel 16 {
        let c = xb_num(6 + i, i);
        if c >= 1024 {
            return xb_halt();
        }
        xv_cpus[i] = c;
        i = i + 1;
    }
    xq_set_role(10);
    let b = xq_bnew(p, 10, kind);
    if b == XQ_NONE {
        return xb_halt();
    }
    let sh = xo_map(4096, XO_POP);
    let me = 0;
    i = 1;
    while i < p && i < 16 fuel 16 {
        let pid = xo_fork();
        if pid == 0 {
            me = i;
            break;
        }
        if xo_bad(pid) == 1 {
            return xb_halt();
        }
        i = i + 1;
    }
    if me >= 16 {
        return xb_halt();
    }
    if me != 0 {
        xq_set_role(10 + me);
    }
    xo_pin(xv_cpus[me]);
    let t = xq_btok(b, 9);
    // a warm-up generation, then the timed rounds
    xq_bar(t, polls);
    let t0 = xo_now();
    let c0 = xo_cpu();
    let g = 0;
    while g < rounds && g < XB_MAXQ fuel XB_MAXQ {
        xq_bar(t, polls);
        g = g + 1;
    }
    let t1 = xo_now();
    let c1 = xo_cpu();
    if me != 0 {
        xo_exit(0);
        return 0;
    }
    i = 1;
    while i < p && i < 16 fuel 16 {
        xo_reap(18446744073709551615);
        i = i + 1;
    }
    let sl = 0;
    let to = 0;
    i = 0;
    while i < p && i < 16 fuel 16 {
        sl = wadd(sl, xq_bstat(b, i, 0));
        to = wadd(to, xq_bstat(b, i, 1));
        i = i + 1;
    }
    xb_ps(xb_s_head, 16);
    xb_ps(xv_s_qbar, 8);
    xb_kv(xb_k_p, 8, p);
    xb_ps(xb_k_cpus, 8);
    i = 0;
    while i < p && i < 16 fuel 16 {
        if i > 0 {
            put(',');
        }
        put_num(xv_cpus[i]);
        i = i + 1;
    }
    xb_ps(xb_k_kind, 8);
    if kind == 1 {
        xb_ps(xv_s_central, 8);
    } else {
        xb_ps(xv_s_flat, 8);
    }
    xb_kv(xv_k_polls, 8, polls);
    xb_ps(xb_s_lang, 16);
    xb_kfx(xb_k_ns, 8, xb_per(wsub(t1, t0), rounds));
    xb_kfx(xb_k_cpu, 8, xb_per(wsub(c1, c0), rounds));
    xb_kfx(xb_k_slk, 16, xb_per(wmul_safe(sl, 1000), rounds));
    xb_kv(xv_k_tout, 16, to);
    xb_kv(xb_k_err, 8, sh & 0);
    put(10);
    flush();
    return 0;
}

// ---- qwake ----

// TSC ticks per 1000 ns (over 20 ms of xo_now).
fn xv_tpus() -> u64 {
    let n0 = xo_now();
    let t0 = xo_tsc();
    let k = 0;
    while wsub(xo_now(), n0) < 20000000 && k < XV_FUEL fuel XV_FUEL {
        k = k + 1;
    }
    let dn = wsub(xo_now(), n0);
    let dt = wsub(xo_tsc(), t0);
    if dn == 0 || dt > 18446744073709 {
        return 1000;
    }
    return dt * 1000 / dn;
}

@span(e, 8) fn xv_w8(e: u64, v: u64) -> u64 {
    store64(e, v);
    return 0;
}

@span(e, 8) fn xv_r8(e: u64) -> u64 {
    return load64(e);
}

// The consumer: rounds entries, each one's latency (ticks) summed at res @0, min @8.
@span(res, 4096) fn xv_wcons(q: u64, qb: u64, rounds: u64, polls: u64, res: u64) -> u64 {
    let c = xq_cons(q, 20);
    let pb = xq_prod(qb, 21);
    let s = 0;
    let sum = 0;
    let mn = 18446744073709551615;
    let it = 0;
    while s < rounds && it < XV_FUEL fuel XV_FUEL {
        it = it + 1;
        if xq_wait(c, polls) == 0 {
            continue;
        }
        let f = xq_peek(c, 1);
        if f == 0 {
            continue;
        }
        let ts = xv_r8(xq_at(c, f, 0, 8));
        let d = wsub(xo_tsc(), ts);
        xq_rel(c, f, 1);
        sum = wadd(sum, d);
        if d < mn {
            mn = d;
        }
        s = s + 1;
        let g = xq_reserve(pb, 1);
        if g != 0 {
            xq_pub(pb, g, 1);
        }
    }
    store64(res, sum);
    store64(res + 8, mn);
    store64(res + 16, 1);
    return 0;
}

fn xv_qwake() -> u64 {
    let acpu = xb_num(2, 0);
    let bcpu = xb_num(3, 1);
    let rounds = xb_num(4, 2000);
    let mode = xb_num(5, 0);
    if acpu >= 1024 || bcpu >= 1024 || rounds < 1 || rounds > 1000000 {
        return xb_halt();
    }
    let polls = 0;
    if mode == 1 {
        polls = 1000000000;
    }
    xq_set_role(1);
    xq_set_backstop(50000000);
    let q = xq_new(64, 8, 1, 2, 0);
    let qb = xq_new(64, 8, 2, 1, 0);
    if q == XQ_NONE || qb == XQ_NONE {
        return xb_halt();
    }
    let tpus = xv_tpus();
    let res = xo_map(4096, XO_POP);
    let pid = xo_fork();
    if pid == 0 {
        xq_set_role(2);
        xo_pin(bcpu);
        xv_wcons(q, qb, rounds, polls, res);
        xo_exit(0);
    }
    if xo_bad(pid) == 1 {
        return xb_halt();
    }
    xo_pin(acpu);
    let p = xq_prod(q, 22);
    let cb = xq_cons(qb, 23);
    let r = 0;
    while r < rounds && r < 1000000 fuel 1000000 {
        if mode == 0 {
            // the consumer's sleep count moves when it goes to sleep: then 20 us more
            let it = 0;
            while xq_stat(q, 0) <= r && it < XV_FUEL fuel XV_FUEL {
                xo_pause();
                it = it + 1;
            }
            let t0 = xo_now();
            let k = 0;
            while wsub(xo_now(), t0) < 20000 && k < XV_FUEL fuel XV_FUEL {
                k = k + 1;
            }
        } else {
            let t0 = xo_now();
            let k = 0;
            while wsub(xo_now(), t0) < 2000 && k < XV_FUEL fuel XV_FUEL {
                k = k + 1;
            }
        }
        let f = xq_reserve(p, 1);
        if f != 0 {
            xv_w8(xq_slot(p, f, 0, 8), xo_tsc());
            xq_pub(p, f, 1);
        }
        let it2 = 0;
        while it2 < XV_FUEL fuel XV_FUEL {
            it2 = it2 + 1;
            if xq_wait(cb, 1000000000) != 0 {
                let g = xq_peek(cb, 1);
                if g != 0 {
                    xq_rel(cb, g, 1);
                    break;
                }
            }
        }
        r = r + 1;
    }
    xv_spin_until(res, 4096, 16, 1);
    xo_reap(pid);
    let sum = load64(res);
    let mn = load64(res + 8);
    xb_ps(xb_s_head, 16);
    xb_ps(xv_s_qwake, 8);
    xb_kv(xb_k_a, 8, acpu);
    xb_kv(xb_k_bc, 8, bcpu);
    xb_ps(xb_k_wait, 8);
    if mode == 0 {
        xb_ps(xb_s_futex, 8);
    } else {
        xb_ps(xb_s_spin, 8);
    }
    xb_ps(xb_s_lang, 16);
    if tpus > 0 && sum < 184467440737095 && mn < 184467440737095 {
        xb_kfx(xb_k_ns, 8, sum * 100000 / tpus / rounds);
        xb_kfx(xv_k_min, 16, mn * 100000 / tpus);
    }
    xb_kv(xv_k_tout, 16, xq_stat(q, 1));
    xb_kv(xb_k_err, 8, wsub(1, load64(res + 16)));
    put(10);
    flush();
    return 0;
}

// The q benches by xb_arg[1] (the second letter of the mode).
fn xv_main() -> u64 {
    let c = xb_arg[1];
    if c == 'r' {
        return xv_qring();
    }
    if c == 'a' {
        return xv_qarena();
    }
    if c == 'b' {
        return xv_qbar();
    }
    if c == 'w' {
        return xv_qwake();
    }
    return xb_halt();
}
