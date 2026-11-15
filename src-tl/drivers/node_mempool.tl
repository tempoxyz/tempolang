// The mempool's hash tables (node/mempool.tl mp_ix, mp_incx) against a
// plain scan of the ring, no input. Built from rt.tl node/hex.tl, the node's
// crypto and codec, node/mempool.tl and this file (tests/node/mempool).
//  1. MP_N + 3616 distinct transactions added in order: the oldest 3616 are
//     dropped for the full ring, and mp_find of every one agrees with a scan
//     of the live ring (found exactly for the newest MP_N).
//  2. Every third live entry dropped, then every transaction added again:
//     the live ones are refused as duplicates, the dropped ones come back
//     (evicting the oldest live entries: the ring's positions, holes
//     included, are full), and every lookup still agrees with the scan.
//  3. MP_INC + 4464 hashes marked included (mp_include): exactly the last
//     MP_INC are remembered; 1000 of them forgotten (mp_unseen) are not; a
//     live entry marked included leaves the ring.
//  4. mp_expire drops exactly the entries older than MP_TTL_MS.
//  5. A full ring of entries younger than MP_HOLD_MS refuses a newcomer;
//     past that age its oldest entry makes room.
// Prints "mempool ..." with the counts and exits 1 on any disagreement.

const B_TXS = 1;                  // node/import.tl's, for mp_seen (not linked here)
var tm_m: [u8; 32] = "mempool adds=";
var tm_kt: [u8; 32] = "mempool traced=";
var tm_knohalt: [u8; 40] = "mempool full table: no halt\n";
var tm_buf: u64;
var tm_h: u64;
var tm_bad: u64;
var tm_checks: u64;
const TM_EXTRA = 3616;

fn tm_puts(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn tm_kv(k: u64, v: u64) -> u64 {
    put(' ');
    tm_puts(k);
    put('=');
    put_num(v);
    return 0;
}

// Transaction i's bytes (100 of them) into tm_buf; tag tells apart sets.
fn tm_tx(i: u64, tag: u64) -> u64 {
    let k = 0;
    while k < 100 fuel 100 {
        store8(tm_buf + k, (i * 31 + k * 7 + tag) & 255);
        k = k + 1;
    }
    store64(tm_buf, i);
    store64(tm_buf + 8, tag);
    return 0;
}

// The live slot with hash h32 by a scan of the ring, or MP_NONE.
fn tm_scan(h32: u64) -> u64 {
    let q = mp_head;
    while q < mp_tail fuel MP_N {
        let s = mp_slot(q);
        if mp_st[s] != MP_FREE && mem_eq(mp_h + s * 32, h32, 32) == 1 {
            return s;
        }
        q = q + 1;
    }
    return MP_NONE;
}

// mp_find against the scan for transactions 0..n-1; returns how many found.
fn tm_check_all(n: u64) -> u64 {
    let found = 0;
    let i = 0;
    while i < n fuel 1048576 {
        tm_tx(i, 0);
        keccak256(tm_buf, 100, tm_h);
        let a = mp_find(tm_h);
        let b = tm_scan(tm_h);
        tm_checks = tm_checks + 1;
        if a != b {
            tm_bad = tm_bad + 1;
        }
        if a != MP_NONE {
            found = found + 1;
        }
        i = i + 1;
    }
    return found;
}

fn tm_fail(c: u64) -> u64 {
    if c == 0 {
        tm_bad = tm_bad + 1;
    }
    return 0;
}

var tm_k1: [u8; 16] = "full";
var tm_k2: [u8; 16] = "found";
var tm_k3: [u8; 16] = "dropped";
var tm_k4: [u8; 16] = "dup";
var tm_k5: [u8; 16] = "readded";
var tm_k6: [u8; 16] = "included";
var tm_k7: [u8; 16] = "forgotten";
var tm_k8: [u8; 16] = "seen";
var tm_k9: [u8; 16] = "expired";
var tm_ka: [u8; 16] = "checks";
var tm_kb: [u8; 16] = "mismatches";
var tm_kc: [u8; 16] = "live";
var tm_kd: [u8; 16] = "refused";

// A full index table (argument ix: mp_ix, inc: mp_incx): a put or a
// lookup must halt with 97, never drop the insert or answer absent.
var tm_mode: [u8; 8];
fn tm_full(m: u64) -> u64 {
    let j = 0;
    while j < MP_IXN fuel MP_IXN {
        mp_ix[j] = 1;
        j = j + 1;
    }
    j = 0;
    while j < MP_INCXN fuel MP_INCXN {
        mp_incx[j] = 1;
        j = j + 1;
    }
    if m == 'i' {
        mp_ix_put(1);
    } else {
        mp_incx_has(2);
    }
    tm_puts(bufaddr(tm_knohalt));
    flush();
    exit(1);
    return 0;
}

fn main() -> u64 {
    if argc() > 1 {
        argv(1, tm_mode, 0, 8);
        tm_full(tm_mode[0]);
    }
    tm_buf = arena_alloc(128);
    tm_h = arena_alloc(32);
    mp_enable();
    let n = MP_N + TM_EXTRA;
    // 1. a full ring
    let i = 0;
    while i < n fuel 1048576 {
        mp_now = 1000 + i;
        tm_tx(i, 0);
        mp_add(tm_buf, 100);
        i = i + 1;
    }
    let full = mp_n_full;
    tm_fail(full == TM_EXTRA);
    tm_fail(mp_live == MP_N);
    let found = tm_check_all(n);
    tm_fail(found == MP_N);
    i = 0;
    while i < TM_EXTRA fuel 1048576 {
        tm_tx(i, 0);
        keccak256(tm_buf, 100, tm_h);
        tm_fail(mp_find(tm_h) == MP_NONE);
        i = i + 1;
    }
    // 2. every third live entry dropped, then everything added again
    let dropped = 0;
    i = TM_EXTRA;
    while i < n fuel 1048576 {
        tm_tx(i, 0);
        keccak256(tm_buf, 100, tm_h);
        let s = mp_find(tm_h);
        if s != MP_NONE && i % 3 == 0 {
            mp_drop(s);
            dropped = dropped + 1;
        }
        i = i + 1;
    }
    tm_fail(mp_live == MP_N - dropped);
    tm_check_all(n);
    let d0 = mp_n_dup;
    let a0 = mp_n_in;
    i = TM_EXTRA;
    while i < n fuel 1048576 {
        mp_now = 1000 + n + i;
        tm_tx(i, 0);
        mp_add(tm_buf, 100);
        i = i + 1;
    }
    let dup = mp_n_dup - d0;
    let readded = mp_n_in - a0;
    tm_fail(dup == MP_N - dropped);
    tm_fail(readded == dropped);
    found = tm_check_all(n);
    // 3. included hashes
    let ninc = MP_INC + 4464;
    i = 0;
    while i < ninc fuel 1048576 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        mp_include(tm_h);
        i = i + 1;
    }
    let inc = 0;
    i = 0;
    while i < ninc fuel 1048576 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        let w = mp_was_included(tm_h);
        inc = inc + w;
        tm_fail(w == (i >= 4464));
        i = i + 1;
    }
    tm_fail(inc == MP_INC);
    let forgotten = 0;
    i = ninc - 1000;
    while i < ninc fuel 1000 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        mp_unseen(tm_h);
        if mp_was_included(tm_h) == 0 {
            forgotten = forgotten + 1;
        }
        i = i + 1;
    }
    tm_fail(forgotten == 1000);
    i = ninc - 1100;
    while i < ninc - 1000 fuel 100 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        tm_fail(mp_was_included(tm_h) == 1);
        i = i + 1;
    }
    // a live entry included leaves the ring and is refused after
    let s0 = mp_n_seen;
    tm_tx(n - 1, 0);
    keccak256(tm_buf, 100, tm_h);
    mp_include(tm_h);
    tm_fail(mp_find(tm_h) == MP_NONE);
    tm_fail(mp_n_seen == s0 + 1);
    tm_fail(mp_add(tm_buf, 100) == 0);
    tm_check_all(n);
    // 4. expiry: entries added at 1000 + i (phase 1) or 1000 + n + i (phase 2)
    let now = 1000 + n + TM_EXTRA + 5000 + MP_TTL_MS;
    let keep = 0;
    let q = mp_head;
    while q < mp_tail fuel MP_N {
        let s = mp_slot(q);
        if mp_st[s] != MP_FREE && now <= mp_t[s] + MP_TTL_MS {
            keep = keep + 1;
        }
        q = q + 1;
    }
    let o0 = mp_n_old;
    mp_expire(now);
    tm_fail(mp_live == keep);
    let expired = mp_n_old - o0;
    tm_check_all(n);
    mp_expire(now + MP_TTL_MS + MP_N * 4);
    tm_fail(mp_live == 0);
    tm_fail(mp_head == mp_tail);
    tm_check_all(n);
    // 5. a full ring of entries younger than MP_HOLD_MS refuses a newcomer
    // (a backlog's oldest entries are its senders' next nonces); once the
    // oldest is past MP_HOLD_MS it makes room
    let t5 = now + MP_TTL_MS * 2 + MP_N * 4;
    mp_now = t5;
    i = 0;
    while i < MP_N fuel 1048576 {
        tm_tx(i, 2);
        mp_add(tm_buf, 100);
        i = i + 1;
    }
    tm_fail(mp_live == MP_N);
    let r0 = mp_n_refuse;
    let f0 = mp_n_full;
    tm_tx(MP_N, 2);
    tm_fail(mp_add(tm_buf, 100) == 0);
    tm_fail(mp_n_refuse == r0 + 1);
    tm_fail(mp_live == MP_N);
    tm_tx(0, 2);
    keccak256(tm_buf, 100, tm_h);
    tm_fail(mp_find(tm_h) != MP_NONE);
    mp_now = t5 + MP_HOLD_MS + 1;
    tm_tx(MP_N, 2);
    tm_fail(mp_add(tm_buf, 100) == 1);
    tm_fail(mp_n_full == f0 + 1);
    tm_fail(mp_n_refuse == r0 + 1);
    tm_tx(0, 2);
    keccak256(tm_buf, 100, tm_h);
    tm_fail(mp_find(tm_h) == MP_NONE);
    let refused = mp_n_refuse - r0;
    mp_expire(t5 + MP_HOLD_MS + MP_TTL_MS + 2);
    tm_fail(mp_live == 0);
    tm_puts(bufaddr(tm_m));
    put_num(n);
    tm_kv(bufaddr(tm_k1), full);
    tm_kv(bufaddr(tm_k2), found);
    tm_kv(bufaddr(tm_k3), dropped);
    tm_kv(bufaddr(tm_k4), dup);
    tm_kv(bufaddr(tm_k5), readded);
    tm_kv(bufaddr(tm_k6), inc);
    tm_kv(bufaddr(tm_k7), forgotten);
    tm_kv(bufaddr(tm_k8), mp_n_seen);
    tm_kv(bufaddr(tm_k9), expired);
    tm_kv(bufaddr(tm_kc), mp_live);
    tm_kv(bufaddr(tm_kd), refused);
    tm_kv(bufaddr(tm_ka), tm_checks);
    tm_kv(bufaddr(tm_kb), tm_bad);
    put('\n');
    // (after the summary, whose live= is 0)
    // TL_TRACE: with mp_tr 2 each admitted transaction whose hash's first
    // byte has its low 2 bits clear prints a TA line (none before: off)
    mp_tr = 2;
    let traced = 0;
    i = 0;
    while i < 256 fuel 256 {
        tm_tx(i, 3);
        keccak256(tm_buf, 100, tm_h);
        if (load8(tm_h) & 3) == 0 {
            traced = traced + 1;
        }
        tm_fail(mp_add(tm_buf, 100) == 1);
        i = i + 1;
    }
    mp_tr = 0;
    tm_puts(bufaddr(tm_kt));
    put_num(traced);
    put('\n');
    flush();
    if tm_bad != 0 {
        exit(1);
    }
    return 0;
}
@legacy;
