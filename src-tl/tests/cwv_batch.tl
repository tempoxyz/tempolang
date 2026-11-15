// Batch verification of commonware certificates (consensus/verify.tl
// cwv_batch_*) over the recorded commonware run (consensus/cw_fixtures.tl):
// every C and K certificate verifies alone (cwv_cert), all of them verify
// as one batch, and so do batches of 1, 2, 3, 5, 8, 13 and all (each
// window choice), and a batch with one bad certificate fails: a flipped
// payload bit (wrong message), the vote and seed signatures swapped,
// another certificate's vote signature, the last certificate's payload,
// the last of each smaller batch, and in a batch of 8 a wrong message or
// a wrong seed signature at each position (one by one, only that
// certificate then fails). Duplicates: one certificate 2, 4 and 64 times
// (a 65th refused), every certificate twice, and a duplicated certificate
// beside a bad copy. Signatures under another key (twice the identity, both
// signatures doubled) verify against that key alone and as a batch, not
// against the identity, and one of them fails an identity batch (first
// position). Against another key the batch and the certificate alone
// fail, and with twelve keys
// in turn (more than bls_pk_lines keeps in slots) only the identity
// verifies. A signature plus the
// point of order 3 (x = 0), which the pairings cannot see, and a curve
// point outside G1 are refused by cwv_batch_add and cwv_cert. A cached
// message hash (cwv_hashq) gives the same answers, and a changed message
// misses the cache. cwv_in_subgroup agrees with g1_in_subgroup on the
// certificates' signatures (in G1) and on curve points outside it (x = 0,
// of order 3, and small x). With argument "bench" it also prints the
// process CPU microseconds per certificate alone, in the batch, and alone
// with both hashes cached (as a vote whose messages were seen), each the
// best of 5 runs, the cache off for the first two, then the CPU
// nanoseconds per signature alone and in batches of 1, 4, 16 and 64;
// keys12_us is a certificate alone with the twelve keys in turn.

const CB_MAX = 32;
var cb_buf: u64;
var cb_len: u64;
var cb_pos: u64;
var cb_certs: u64;
var cb_clen: [u64; CB_MAX];
@capacity(CB_MAX, drop) var cb_n: u64;
var cb_fail: u64;
var cb_ident: u64;
var cb_ns: [u8; 5] = "TEMPO";
var cb_arg: [u8; 8];
var cb_ts: [u8; 16];
var cb_bt: [u64; 4];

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
    return cb_batch_id(n, bad, alt, cb_ident);
}

fn cb_batch_id(n: u64, bad: u64, alt: u64, ident: u64) -> u64 {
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
    return cwv_batch_check(ident);
}

// The certificates cb_idx[0 .. n) (repeats allowed) as one batch, the one
// at position bad (n: none) decoded from alt instead; 1 when it verifies,
// 0 when it fails or a certificate is refused by cwv_batch_add.
var cb_idx: [u64; 72];
fn cb_batch_ix(n: u64, bad: u64, alt: u64) -> u64 {
    cwv_batch_reset();
    let i = 0;
    while i < n fuel 72 {
        let c = cb_cert(cb_idx[i]);
        if i == bad {
            c = alt;
        }
        if cw_decode_cert(c, cb_clen[cb_idx[i]]) != 1 || cwv_batch_add() != 1 {
            return 0;
        }
        i = i + 1;
    }
    return cwv_batch_check(cb_ident);
}

// After a failed batch, as a caller does: each certificate of
// cb_batch_ix(n, bad, alt) alone; the number that fail, which must be only
// the one at bad.
fn cb_one_by_one(n: u64, bad: u64, alt: u64) -> u64 {
    let nf = 0;
    let i = 0;
    while i < n fuel 72 {
        let c = cb_cert(cb_idx[i]);
        if i == bad {
            c = alt;
        }
        let ok = 0;
        if cw_decode_cert(c, cb_clen[cb_idx[i]]) == 1 && cwv_cert(cb_ident) == 1 {
            ok = 1;
        }
        if ok == 0 {
            nf = nf + 1;
            if i != bad {
                cb_bad(30);
            }
        } else if i == bad {
            cb_bad(31);
        }
        i = i + 1;
    }
    return nf;
}

// cb_idx[i] = (start + i) mod cb_n for i < n.
fn cb_ix_run(n: u64, start: u64) -> u64 {
    let i = 0;
    while i < n fuel 72 {
        cb_idx[i] = (start + i) % cb_n;
        i = i + 1;
    }
    return 0;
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

// The raw slot s as 48 big-endian bytes at d.
@slots(fe, s)
fn cb_put48(d: u64, s: u64) -> u64 {
    let j = 0;
    while j < 48 fuel 48 {
        store8(d + 47 - j, fp_raw_byte(s, j));
        j = j + 1;
    }
    return 0;
}

// Test slots (drivers' range of bls12381_fp.tl).
@slots(fe, 18) const CB_T = 12900;

// The 48-byte signature at enc plus the point (0, 2) of order 3,
// compressed back over itself.
fn cb_add_t3(enc: u64) -> u64 {
    cwv_load(CB_T, enc, 48);
    if g1_decompress(CB_T + 1, CB_T) != 1 {
        cb_bad(20);
        return 0;
    }
    ct_g1_from_affine(CB_T + 3, CB_T + 1);
    ct_fp_copy(CB_T + 6, S_ZERO);
    ct_fp_add(CB_T + 7, S_ONE, S_ONE);
    ct_fp_copy(CB_T + 8, S_ONE);
    ct_g1_add(CB_T + 9, CB_T + 3, CB_T + 6);
    ct_g1_to_affine(CB_T + 1, CB_T + 9);
    g1_compress(CB_T, CB_T + 1, 0);
    cb_put48(enc, CB_T);
    return 0;
}

// Twice the 96-byte key at k, compressed into d.
fn cb_key2(d: u64, k: u64) -> u64 {
    cwv_load(CB_T, k, 48);
    cwv_load(CB_T + 1, k + 48, 48);
    if g2_decompress(CB_T + 2, CB_T) != 1 {
        cb_bad(21);
        return 0;
    }
    ct_g2_from_affine(CB_T + 6, CB_T + 2);
    ct_g2_dbl(CB_T + 12, CB_T + 6);
    ct_g2_to_affine(CB_T + 2, CB_T + 12);
    g2_compress(CB_T, CB_T + 2, 0);
    cb_put48(d, CB_T);
    cb_put48(d + 48, CB_T + 1);
    return 0;
}

// Twice the 48-byte signature at enc, compressed back over itself (the
// signature under twice the key).
fn cb_sig2(enc: u64) -> u64 {
    cwv_load(CB_T, enc, 48);
    if g1_decompress(CB_T + 1, CB_T) != 1 {
        cb_bad(29);
        return 0;
    }
    ct_g1_from_affine(CB_T + 3, CB_T + 1);
    ct_g1_dbl(CB_T + 6, CB_T + 3);
    ct_g1_to_affine(CB_T + 1, CB_T + 6);
    g1_compress(CB_T, CB_T + 1, 0);
    cb_put48(enc, CB_T);
    return 0;
}

// Certificate i with its signature at offset off from the end (96 vote,
// 48 seed) replaced by the 48 bytes at enc, into alt; its length.
fn cb_with_sig(alt: u64, i: u64, off: u64, enc: u64) -> u64 {
    let n = cb_clen[i];
    cb_copy(alt, cb_cert(i), n);
    cb_copy(alt + n - off, enc, 48);
    return n;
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
    let cached = 0;
    let i = 0;
    let rep = 0;
    cwv_hcoff = bench;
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
    cwv_hcoff = 0;
    // each alone twice, the second time with both hashes cached
    rep = 0;
    while rep < reps fuel 5 {
        cwv_hcache_clear();
        let h0 = cwv_hchit;
        let tc = 0;
        i = 0;
        while i < cb_n fuel CB_MAX {
            if cw_decode_cert(cb_cert(i), cb_clen[i]) != 1 || cwv_cert(cb_ident) != 1 {
                cb_bad(12);
            }
            let t3 = cb_us();
            if cw_decode_cert(cb_cert(i), cb_clen[i]) != 1 || cwv_cert(cb_ident) != 1 {
                cb_bad(13);
            }
            tc = tc + cb_us() - t3;
            i = i + 1;
        }
        if cwv_hchit - h0 < 2 * cb_n {
            cb_bad(14);
        }
        if rep == 0 || tc < cached {
            cached = tc;
        }
        rep = rep + 1;
    }
    // with "bench": batches of 1, 4, 16 and 64 certificates (in turn,
    // repeated past cb_n), the cache off, best of 5 each
    if bench == 1 {
        cwv_hcoff = 1;
        let bs = 0;
        while bs < 4 fuel 4 {
            let sz = 1 << (2 * bs);
            cb_ix_run(sz, 0);
            rep = 0;
            while rep < reps fuel 5 {
                let t4 = cb_us();
                if cb_batch_ix(sz, sz, 0) != 1 {
                    cb_bad(43);
                }
                let dt = cb_us() - t4;
                if rep == 0 || dt < cb_bt[bs] {
                    cb_bt[bs] = dt;
                }
                rep = rep + 1;
            }
            bs = bs + 1;
        }
        cwv_hcoff = 0;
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
    // a changed message right after the cached one misses the cache
    cwv_hcache_clear();
    if cw_decode_cert(cb_cert(b), n) != 1 || cwv_cert(cb_ident) != 1 {
        cb_bad(15);
    }
    cb_copy(alt, cb_cert(b), n);
    p = alt + n - 96 - 1;
    store8(p, load8(p) ^ 1);
    if cw_decode_cert(alt, n) != 1 || cwv_cert(cb_ident) == 1 {
        cb_bad(16);
    }
    // batches of each size, and each with its last certificate bad
    let szs = 0;
    while szs < 7 fuel 7 {
        let sz = 1;
        if szs == 1 {
            sz = 2;
        } else if szs == 2 {
            sz = 3;
        } else if szs == 3 {
            sz = 5;
        } else if szs == 4 {
            sz = 8;
        } else if szs == 5 {
            sz = 13;
        } else if szs == 6 {
            sz = cb_n;
        }
        if sz > cb_n {
            sz = cb_n;
        }
        if cb_batch(sz, CB_MAX, 0) != 1 {
            cb_bad(17);
        }
        let ml = cb_clen[sz - 1];
        cb_copy(alt, cb_cert(sz - 1), ml);
        p = alt + ml - 96 - 1;
        store8(p, load8(p) ^ 4);
        if cb_batch(sz, sz - 1, alt) == 1 {
            cb_bad(18);
        }
        szs = szs + 1;
    }
    // one bad certificate at each position of a batch of 8: a wrong
    // message (payload bit), then a wrong seed signature (the vote's in its
    // place); the batch fails and one by one only that certificate does
    let nb = 8;
    if nb > cb_n {
        nb = cb_n;
    }
    cb_ix_run(nb, 0);
    let pos = 0;
    while pos < nb fuel 8 {
        let ci = cb_idx[pos];
        let ln = cb_clen[ci];
        cb_copy(alt, cb_cert(ci), ln);
        p = alt + ln - 96 - 1;
        store8(p, load8(p) ^ 2);
        if cb_batch_ix(nb, pos, alt) == 1 {
            cb_bad(32);
        }
        if cb_one_by_one(nb, pos, alt) != 1 {
            cb_bad(33);
        }
        cb_copy(alt, cb_cert(ci), ln);
        cb_copy(alt + ln - 48, cb_cert(ci) + ln - 96, 48);
        if cb_batch_ix(nb, pos, alt) == 1 {
            cb_bad(34);
        }
        if cb_one_by_one(nb, pos, alt) != 1 {
            cb_bad(35);
        }
        pos = pos + 1;
    }
    // duplicates: one certificate 2, 4 and 64 times, every certificate
    // twice (up to 64), a duplicated one beside a bad copy of itself; a
    // 65th certificate is refused
    let dz = 0;
    while dz < 3 fuel 3 {
        let dn = 2;
        if dz == 1 {
            dn = 4;
        } else if dz == 2 {
            dn = 64;
        }
        i = 0;
        while i < dn fuel 64 {
            cb_idx[i] = b;
            i = i + 1;
        }
        if cb_batch_ix(dn, dn, 0) != 1 {
            cb_bad(36);
        }
        dz = dz + 1;
    }
    let dn2 = 2 * cb_n;
    if dn2 > 64 {
        dn2 = 64;
    }
    i = 0;
    while i < dn2 fuel 64 {
        cb_idx[i] = i % cb_n;
        i = i + 1;
    }
    if cb_batch_ix(dn2, dn2, 0) != 1 {
        cb_bad(37);
    }
    i = 0;
    while i < 64 fuel 64 {
        cb_idx[i] = b;
        i = i + 1;
    }
    if cb_batch_ix(64, 64, 0) != 1 || cw_decode_cert(cb_cert(b), n) != 1 || cwv_batch_add() == 1 {
        cb_bad(38);
    }
    cb_copy(alt, cb_cert(b), n);
    p = alt + n - 96 - 1;
    store8(p, load8(p) ^ 8);
    if cb_batch_ix(4, 2, alt) == 1 || cb_one_by_one(4, 2, alt) != 1 {
        cb_bad(39);
    }
    // another key: twice the identity
    let k2 = arena_alloc(128);
    cb_key2(k2, cb_ident);
    // signatures under that key (both doubled): every certificate so made
    // verifies against it, alone and as one batch, and not against the
    // identity; one of them in a batch of the identity's fails
    let dbl = arena_alloc(1024 * CB_MAX);
    i = 0;
    while i < cb_n fuel CB_MAX {
        let ln = cb_clen[i];
        let dc = dbl + 1024 * i;
        cb_copy(dc, cb_cert(i), ln);
        cb_sig2(dc + ln - 96);
        cb_sig2(dc + ln - 48);
        if cw_decode_cert(dc, ln) != 1 || cwv_cert(k2) != 1 || cwv_cert(cb_ident) == 1 {
            cb_bad(40);
        }
        i = i + 1;
    }
    cwv_batch_reset();
    let allk2 = 1;
    i = 0;
    while i < cb_n fuel CB_MAX {
        if cw_decode_cert(dbl + 1024 * i, cb_clen[i]) != 1 || cwv_batch_add() != 1 {
            allk2 = 0;
        }
        i = i + 1;
    }
    if allk2 != 1 || cwv_batch_check(k2) != 1 || cwv_batch_check(cb_ident) == 1 {
        cb_bad(41);
    }
    cb_ix_run(cb_n, 0);
    if cb_batch_ix(cb_n, 0, dbl) == 1 || cb_one_by_one(cb_n, 0, dbl) != 1 {
        cb_bad(42);
    }
    if cb_batch_id(cb_n, CB_MAX, 0, k2) == 1 {
        cb_bad(19);
    }
    if cw_decode_cert(cb_cert(0), cb_clen[0]) != 1 || cwv_cert(k2) == 1 {
        cb_bad(22);
    }
    // more keys than bls_pk_lines keeps in slots: the identity's lines
    // come back from its saved entries and still verify, the others fail
    let kk = arena_alloc(128 * 12);
    cb_copy(kk, cb_ident, 96);
    let q = 1;
    while q < 12 fuel 12 {
        cb_key2(kk + 128 * q, kk + 128 * (q - 1));
        q = q + 1;
    }
    q = 0;
    let tk = cb_us();
    while q < 24 fuel 24 {
        let want = 0;
        if q % 12 == 0 {
            want = 1;
        }
        let ci = q % cb_n;
        if cw_decode_cert(cb_cert(ci), cb_clen[ci]) != 1 || cwv_cert(kk + 128 * (q % 12)) != want {
            cb_bad(28);
        }
        q = q + 1;
    }
    let keys_us = (cb_us() - tk) / 24;
    // a signature plus the point of order 3: the pairings cannot tell, the
    // subgroup check refuses it (vote, then seed signature)
    let enc = arena_alloc(64);
    let alt2 = arena_alloc(1024);
    let side = 0;
    while side < 2 fuel 2 {
        let off = 96 - 48 * side;
        let ln = cb_clen[b];
        cb_copy(enc, cb_cert(b) + ln - off, 48);
        cb_add_t3(enc);
        cb_with_sig(alt, b, off, enc);
        if cw_decode_cert(alt, ln) != 1 {
            cb_bad(23);
        }
        cwv_batch_reset();
        if cwv_batch_add() == 1 {
            cb_bad(24);
        }
        if cw_decode_cert(alt, ln) != 1 || cwv_cert(cb_ident) == 1 {
            cb_bad(25);
        }
        if cb_batch(cb_n, b, alt) == 1 {
            cb_bad(26);
        }
        side = side + 1;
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
            // as a vote signature: refused
            cb_with_sig(alt2, b, 96, alt);
            cwv_batch_reset();
            if cw_decode_cert(alt2, cb_clen[b]) != 1 || cwv_batch_add() == 1 || cwv_cert(cb_ident) == 1 {
                cb_bad(27);
            }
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
        put(' '); put('c'); put('a'); put('c'); put('h'); put('e'); put('d'); put('_'); put('u'); put('s'); put(' ');
        put_num(cached / cb_n);
        put(' '); put('k'); put('e'); put('y'); put('s'); put('1'); put('2'); put('_'); put('u'); put('s'); put(' ');
        put_num(keys_us);
        // per signature (two per certificate), in ns: alone, then batched
        put(' '); put('s'); put('i'); put('g'); put('_'); put('n'); put('s'); put(' ');
        put('a'); put('l'); put('o'); put('n'); put('e'); put(' ');
        put_num(alone * 500 / cb_n);
        let bs = 0;
        while bs < 4 fuel 4 {
            let sz = 1 << (2 * bs);
            put(' '); put('b'); put_num(sz); put(' ');
            put_num(cb_bt[bs] * 500 / sz);
            bs = bs + 1;
        }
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
@legacy;
