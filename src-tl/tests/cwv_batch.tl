// Batch verification of commonware certificates (consensus/verify.tl
// cwv_batch_*) over the recorded commonware run (consensus/cw_fixtures.tl):
// every C and K certificate verifies alone (cwv_cert), all of them verify
// as one batch (and a batch of one), and a batch with one bad certificate
// fails: a flipped payload bit (wrong message), the vote and seed
// signatures swapped, another certificate's vote signature, the last
// certificate's payload. cwv_in_subgroup agrees with g1_in_subgroup on
// the certificates' signatures (in G1) and on curve points outside it (x =
// 0, of order 3, and small x). With argument "bench" it also prints the
// process CPU microseconds per certificate alone and in the batch (the
// best of 5 runs of each).

const CB_MAX = 32;
var cb_buf: u64;
var cb_len: u64;
var cb_pos: u64;
var cb_certs: u64;
var cb_clen: [u64; CB_MAX];
var cb_n: u64;
var cb_fail: u64;
var cb_ident: u64;
var cb_ns: [u8; 5] = "TEMPO";
var cb_arg: [u8; 8];
var cb_ts: [u8; 16];

fn cb_us() -> u64 {
    syscall6(228, 2, bufaddr(cb_ts), 0, 0, 0, 0);
    return load64(bufaddr(cb_ts)) * 1000000 + load64(bufaddr(cb_ts) + 8) / 1000;
}

fn cb_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return 16;
}

fn cb_skip_sp() -> u64 {
    while cb_pos < cb_len && load8(cb_buf + cb_pos) == 32 fuel 1048576 {
        cb_pos = cb_pos + 1;
    }
    return 0;
}

// Skip one space-separated token.
fn cb_skip_tok() -> u64 {
    cb_skip_sp();
    while cb_pos < cb_len && load8(cb_buf + cb_pos) != 32 && load8(cb_buf + cb_pos) != 10 fuel 1048576 {
        cb_pos = cb_pos + 1;
    }
    return 0;
}

fn cb_hex(dst: u64) -> u64 {
    cb_skip_sp();
    let n = 0;
    while cb_pos + 1 < cb_len && cb_hexv(load8(cb_buf + cb_pos)) < 16 fuel 1048576 {
        let hi = cb_hexv(load8(cb_buf + cb_pos));
        let lo = cb_hexv(load8(cb_buf + cb_pos + 1));
        if lo > 15 {
            return n;
        }
        store8(dst + n, hi * 16 + lo);
        n = n + 1;
        cb_pos = cb_pos + 2;
    }
    return n;
}

fn cb_eol() -> u64 {
    while cb_pos < cb_len && load8(cb_buf + cb_pos) != 10 fuel 1048576 {
        cb_pos = cb_pos + 1;
    }
    if cb_pos < cb_len {
        cb_pos = cb_pos + 1;
    }
    return 0;
}

fn cb_bad(code: u64) -> u64 {
    cb_fail = cb_fail + 1;
    put('f'); put('a'); put('i'); put('l'); put(' '); put_num(code); put(10);
    return 0;
}

fn cb_cert(i: u64) -> u64 {
    return cb_certs + 1024 * i;
}

// Certificates [0, n) as one batch, certificate bad (n: none) decoded from
// alt instead; 1 when the batch verifies.
fn cb_batch(n: u64, bad: u64, alt: u64) -> u64 {
    cwv_batch_reset();
    let i = 0;
    while i < n fuel CB_MAX {
        let c = cb_cert(i);
        if i == bad {
            c = alt;
        }
        if cw_decode_cert(c, cb_clen[i]) != 1 || cwv_batch_add() != 1 {
            return 0;
        }
        i = i + 1;
    }
    return cwv_batch_check(cb_ident);
}

fn cb_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// Both subgroup checks on the point compressed in the 48 bytes at enc;
// returns the result, or 2 when it does not decode.
fn cb_sub(enc: u64) -> u64 {
    cwv_load(CWV_SIG, enc, 48);
    if g1_decompress(CWV_S1, CWV_SIG) != 1 {
        return 2;
    }
    ct_g1_from_affine(CWV_J1, CWV_S1);
    let a = cwv_in_subgroup(CWV_S1);
    if a != g1_in_subgroup(CWV_J1) {
        cb_bad(8);
    }
    return a;
}

fn main() -> u64 {
    cb_buf = arena_alloc(1048576);
    cb_len = cwf_load(cb_buf, 1048576);
    cb_certs = arena_alloc(1024 * CB_MAX);
    cb_ident = arena_alloc(128);
    let alt = arena_alloc(1024);
    let nsb = arena_alloc(8);
    cb_copy(nsb, bufaddr(cb_ns), 5);
    cwv_init(nsb, 5);
    let bench = 0;
    if argc() > 1 {
        argv(1, cb_arg, 0, 8);
        if cb_arg[0] == 'b' {
            bench = 1;
        }
    }
    while cb_pos < cb_len fuel 1048576 {
        let op = load8(cb_buf + cb_pos);
        cb_pos = cb_pos + 1;
        if op == 'I' {
            cb_hex(cb_ident);
        } else if (op == 'C' || op == 'K') && cb_n < CB_MAX {
            if op == 'C' {
                cb_skip_tok();
                cb_skip_tok();
                cb_skip_tok();
                cb_skip_tok();
                cb_skip_tok();
            }
            cb_clen[cb_n] = cb_hex(cb_cert(cb_n));
            cb_n = cb_n + 1;
        }
        cb_eol();
    }
    if cb_n < 4 {
        cb_bad(0);
        flush();
        return 1;
    }
    // each alone, then all as one batch (best of 5 each with "bench")
    let reps = 1;
    if bench == 1 {
        reps = 5;
    }
    let alone = 0;
    let batch = 0;
    let i = 0;
    let rep = 0;
    while rep < reps fuel 5 {
        let t0 = cb_us();
        i = 0;
        while i < cb_n fuel CB_MAX {
            if cw_decode_cert(cb_cert(i), cb_clen[i]) != 1 || cwv_cert(cb_ident) != 1 {
                cb_bad(1);
            }
            i = i + 1;
        }
        let t1 = cb_us();
        if cb_batch(cb_n, CB_MAX, 0) != 1 {
            cb_bad(2);
        }
        let t2 = cb_us();
        if rep == 0 || t1 - t0 < alone {
            alone = t1 - t0;
        }
        if rep == 0 || t2 - t1 < batch {
            batch = t2 - t1;
        }
        rep = rep + 1;
    }
    if cb_batch(1, CB_MAX, 0) != 1 {
        cb_bad(3);
    }
    // one bad certificate in the middle (layout: ..., payload, vote
    // signature, seed signature)
    let b = cb_n / 2;
    let n = cb_clen[b];
    cb_copy(alt, cb_cert(b), n);
    let p = alt + n - 96 - 1;
    store8(p, load8(p) ^ 1);
    if cb_batch(cb_n, b, alt) == 1 {
        cb_bad(4);
    }
    cb_copy(alt, cb_cert(b), n);
    cb_copy(alt + n - 96, cb_cert(b) + n - 48, 48);
    cb_copy(alt + n - 48, cb_cert(b) + n - 96, 48);
    if cb_batch(cb_n, b, alt) == 1 {
        cb_bad(5);
    }
    cb_copy(alt, cb_cert(b), n);
    cb_copy(alt + n - 96, cb_cert(b + 1) + cb_clen[b + 1] - 96, 48);
    if cb_batch(cb_n, b, alt) == 1 {
        cb_bad(6);
    }
    let m = cb_clen[cb_n - 1];
    cb_copy(alt, cb_cert(cb_n - 1), m);
    p = alt + m - 96 - 1;
    store8(p, load8(p) ^ 128);
    if cb_batch(cb_n, cb_n - 1, alt) == 1 {
        cb_bad(7);
    }
    // subgroup checks: every signature in, x = 0 (order 3) and small x out
    let ins = 0;
    i = 0;
    while i < cb_n fuel CB_MAX {
        let c = cb_cert(i) + cb_clen[i];
        if cb_sub(c - 96) != 1 || cb_sub(c - 48) != 1 {
            cb_bad(9);
        }
        ins = ins + 2;
        i = i + 1;
    }
    let outs = 0;
    let x = 0;
    while x < 24 fuel 24 {
        let k = 0;
        while k < 48 fuel 48 {
            store8(alt + k, 0);
            k = k + 1;
        }
        store8(alt, 128 | (32 * (x & 1)));
        store8(alt + 47, x >> 1);
        let r = cb_sub(alt);
        if r == 1 {
            cb_bad(10);
        }
        if r == 0 {
            outs = outs + 1;
        }
        x = x + 1;
    }
    if outs < 4 {
        cb_bad(11);
    }
    put('i'); put('n'); put(' '); put_num(ins); put(' '); put('o'); put('u'); put('t'); put(' '); put_num(outs); put(' ');
    put('c'); put('e'); put('r'); put('t'); put('s'); put(' '); put_num(cb_n);
    if bench == 1 {
        put(' '); put('a'); put('l'); put('o'); put('n'); put('e'); put('_'); put('u'); put('s'); put(' ');
        put_num(alone / cb_n);
        put(' '); put('b'); put('a'); put('t'); put('c'); put('h'); put('_'); put('u'); put('s'); put(' ');
        put_num(batch / cb_n);
    }
    if cb_fail == 0 {
        put(' '); put('o'); put('k');
    }
    put(10);
    flush();
    if cb_fail != 0 {
        return 1;
    }
    return 0;
}
