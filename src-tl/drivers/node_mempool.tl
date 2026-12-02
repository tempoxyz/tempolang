// The mempool's hash tables (node/mempool.tl mp_ix, mp_incx) against a
// plain scan of the ring, no input. Built from rt.tl node/hex.tl, the node's
// crypto and codec, sys.tl, node/mempool.tl and this file (tests/node/mempool).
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
//  6. A full ring of positions holding one young live entry and holes
//     admits a newcomer by moving that entry to the tail (mp_compact).
//  7. Expiring transactions (0x76) leave at their valid_before (mp_poll's
//     clock, no feed open), and the RPC hold's waiting count (vr_hold.tl
//     vrh_bwait over mp_live) drops with them.
//  Argument occ <feed> (tm_occ): the ring's occupancy hold
//     (on by default, node/mempool.tl MP_OCC_LIM) over a feed file.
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
const TM_VBN = 4196;              // MP_VB_MAX + 100: expiring in one second

@span(s, n) @pre(n <= 64) fn tm_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@span(k, 16) fn tm_kv(k: u64, v: u64) -> u64 {
    put(' ');
    tm_puts(k, 16);
    put('=');
    put_num(v);
    return 0;
}

// Transaction i's bytes (100 of them) into tm_buf; tag tells apart sets.
fn tm_tx(i: u64, tag: u64) -> u64 {
    if tm_buf == 0 {
        exit(1);
    }
    let k = 0;
    while k < 100 fuel 100 {
        store8(tm_buf + k, wadd(wadd(wmul(i, 31), k * 7), tag) & 255);
        k = k + 1;
    }
    store64(tm_buf, i);
    store64(tm_buf + 8, tag);
    return 0;
}

// An expiring-style Tempo transaction's bytes (0x76, 27 of them) into
// tm_buf: chain id 1, no fees, gas 21,000, no calls, nonce key and nonce 0,
// valid_before vb (4 bytes, 0 none), valid_after 0, then i (8 bytes) to
// tell them apart. Only its valid_before is read (mp_add does not decode).
fn tm_t76(i: u64, vb: u64) -> u64 {
    if tm_buf == 0 {
        exit(1);
    }
    store8(tm_buf, 0x76);
    store8(tm_buf + 1, 0xd9);            // a list of 25 bytes
    store8(tm_buf + 2, 0x01);
    store8(tm_buf + 3, 0x80);
    store8(tm_buf + 4, 0x80);
    store8(tm_buf + 5, 0x82);
    store8(tm_buf + 6, 0x52);
    store8(tm_buf + 7, 0x08);
    store8(tm_buf + 8, 0xc0);
    store8(tm_buf + 9, 0xc0);
    store8(tm_buf + 10, 0x80);
    store8(tm_buf + 11, 0x80);
    if vb == 0 {
        store8(tm_buf + 12, 0x80);       // empty, then 4 bytes of the tail
        store8(tm_buf + 13, 0x83);
        store8(tm_buf + 14, 0);
        store8(tm_buf + 15, 0);
        store8(tm_buf + 16, 0);
    } else {
        store8(tm_buf + 12, 0x84);
        store8(tm_buf + 13, (vb >> 24) & 255);
        store8(tm_buf + 14, (vb >> 16) & 255);
        store8(tm_buf + 15, (vb >> 8) & 255);
        store8(tm_buf + 16, vb & 255);
    }
    store8(tm_buf + 17, 0x80);
    store8(tm_buf + 18, 0x88);
    let k = 0;
    while k < 8 fuel 8 {
        store8(tm_buf + 19 + k, (i >> (56 - k * 8)) & 255);
        k = k + 1;
    }
    return 27;
}

// 1 when tm_t76(i, vb)'s transaction is live.
fn tm_live76(i: u64, vb: u64) -> u64 {
    let n = tm_t76(i, vb);
    keccak256(tm_buf, n, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    if mp_find(tm_h) == MP_NONE {
        return 0;
    }
    return 1;
}

// The live slot with hash h32 by a scan of the ring, or MP_NONE.
@span(h32, 32) fn tm_scan(h32: u64) -> u64 {
    let q = mp_head;
    // the ring holds at most MP_N positions
    let c = 0;
    while q < mp_tail && c < MP_N fuel MP_N {
        let s = mp_slot(q);
        if s >= MP_N {
            exit(1);
        }
        if mp_st[s] != MpState.Free && mem_eq(mp_hash_of(s), h32, 32) == 1 {
            return s;
        }
        q = wadd(q, 1);
        c = c + 1;
    }
    return MP_NONE;
}

// The live entries by a scan of the ring.
fn tm_nlive() -> u64 {
    let q = mp_head;
    let k = 0;
    let c = 0;
    while q < mp_tail && c < MP_N fuel MP_N {
        if mp_st[mp_slot(q)] != MpState.Free {
            k = k + 1;
        }
        q = wadd(q, 1);
        c = c + 1;
    }
    return k;
}

// mp_find against the scan for transactions 0..n-1; returns how many found.
fn tm_check_all(n: u64) -> u64 {
    let found = 0;
    let i = 0;
    while i < n fuel 1048576 {
        tm_tx(i, 0);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        let a = mp_find(tm_h);
        if tm_h == 0 {
            exit(1);
        }
        let b = tm_scan(tm_h);
        tm_checks = wadd(tm_checks, 1);
        if a != b {
            tm_bad = wadd(tm_bad, 1);
        }
        if a != MP_NONE {
            found = wadd(found, 1);
        }
        i = i + 1;
    }
    return found;
}

fn tm_fail(c: u64) -> u64 {
    if c == 0 {
        tm_bad = wadd(tm_bad, 1);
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
var tm_kcm: [u8; 32] = "mempool compact accepted=";
var tm_kmv: [u8; 16] = "moved";
var tm_kvb: [u8; 32] = "mempool valid_before left=";
var tm_kw0: [u8; 16] = "waiting_before";
var tm_kw1: [u8; 16] = "waiting_after";
var tm_kttl: [u8; 24] = "mempool ttl left=";

// The ring's occupancy hold over a feed file (argument occ <feed>, more
// lines than MP_OCC_LIM): the feed read to its end; then the ring's 1000
// oldest entries dropped and the feed read again. With the hold on
// the first reads stop at MP_OCC_LIM live entries (the other lines wait in
// the feed, mp_n_occ counts the stops) and the second adds exactly the
// 1000 that left; without it every line is added at once. Prints
// "mempool occ live=<first> stops=<n> added=<second> live=<after>"
// (TL_MP_OCC_HOLD=0: no stops).
var tm_kocc: [u8; 24] = "mempool occ live=";
var tm_kstops: [u8; 16] = "stops";
var tm_kadded: [u8; 16] = "added";
var tm_klive: [u8; 16] = "live";
@span(path, 4096) fn tm_occ(path: u64) -> ! {
    if mp_open(path) != 1 {
        exit(1);
    }
    let k = 0;
    while k < 64 && mp_poll(1000) > 0 fuel 64 {
        k = k + 1;
    }
    let l1 = mp_live;
    let i = 0;
    while i < 1000 && mp_live > 0 fuel 1000 {
        mp_drop(mp_slot(mp_head));
        i = i + 1;
    }
    let a2 = 0;
    k = 0;
    while k < 64 fuel 64 {
        let r = mp_poll(1001);
        if r == 0 {
            break;
        }
        a2 = wadd(a2, r);
        k = k + 1;
    }
    tm_puts(bufaddr(tm_kocc), 24);
    put_num(l1);
    tm_kv(bufaddr(tm_kstops), mp_n_occ);
    tm_kv(bufaddr(tm_kadded), a2);
    tm_kv(bufaddr(tm_klive), mp_live);
    put('\n');
    flush();
    exit(0);
    return 0;
}

// A full index table (argument ix: mp_ix, inc: mp_incx): a put or a
// lookup must halt with 97, never drop the insert or answer absent.
fn tm_full(m: u64) -> ! {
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
    tm_puts(bufaddr(tm_knohalt), 40);
    flush();
    exit(1);
    return 0;
}

fn main() -> u64 {
    if argc() > 1 {
        let a = sys_argv(1);       // src-tl/sys.tl
        if load8(a) == 'o' && argc() > 2 {
            tm_occ(sys_argv(2));
        }
        tm_full(load8(a));
    }
    tm_buf = nd_alloc(128);
    tm_h = nd_alloc(32);
    mp_enable();
    let n = MP_N + TM_EXTRA;
    // 1. a full ring
    let i = 0;
    while i < n fuel 1048576 {
        mp_now = wadd(1000, i);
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
        if tm_h == 0 {
            exit(1);
        }
        tm_fail(mp_find(tm_h) == MP_NONE);
        i = i + 1;
    }
    // 2. every third live entry dropped, then everything added again
    let dropped = 0;
    i = TM_EXTRA;
    while i < n fuel 1048576 {
        tm_tx(i, 0);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        let s = mp_find(tm_h);
        if s != MP_NONE && i % 3 == 0 {
            mp_drop(s);
            dropped = wadd(dropped, 1);
        }
        i = i + 1;
    }
    tm_fail(mp_live == wsub(MP_N, dropped));
    tm_check_all(n);
    let d0 = mp_n_dup;
    let a0 = mp_n_in;
    i = TM_EXTRA;
    while i < n fuel 1048576 {
        mp_now = wadd(wadd(1000, n), i);
        tm_tx(i, 0);
        mp_add(tm_buf, 100);
        i = i + 1;
    }
    let dup = wsub(mp_n_dup, d0);
    let readded = wsub(mp_n_in, a0);
    tm_fail(dup == wsub(MP_N, dropped));
    tm_fail(readded == dropped);
    found = tm_check_all(n);
    // 3. included hashes
    let ninc = MP_INC + 4464;
    i = 0;
    while i < ninc fuel 1048576 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        mp_include(tm_h);
        i = i + 1;
    }
    let inc = 0;
    i = 0;
    while i < ninc fuel 1048576 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        let w = mp_was_included(tm_h);
        inc = wadd(inc, w);
        tm_fail(w == (i >= 4464));
        i = i + 1;
    }
    tm_fail(inc == MP_INC);
    let forgotten = 0;
    i = ninc - 1000;
    while i < ninc fuel 1000 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        mp_unseen(tm_h);
        if mp_was_included(tm_h) == 0 {
            forgotten = wadd(forgotten, 1);
        }
        i = i + 1;
    }
    tm_fail(forgotten == 1000);
    i = ninc - 1100;
    let lim = ninc - 1000;
    while i < lim fuel 100 {
        tm_tx(i, 1);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        tm_fail(mp_was_included(tm_h) == 1);
        i = i + 1;
    }
    // a live entry included leaves the ring and is refused after
    let s0 = mp_n_seen;
    tm_tx(n - 1, 0);
    keccak256(tm_buf, 100, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    mp_include(tm_h);
    tm_fail(mp_find(tm_h) == MP_NONE);
    tm_fail(mp_n_seen == wadd(s0, 1));
    tm_fail(mp_add(tm_buf, 100) == 0);
    tm_check_all(n);
    // 4. expiry: entries added at 1000 + i (phase 1) or 1000 + n + i (phase 2)
    let now = 1000 + n + TM_EXTRA + 5000 + MP_TTL_MS;
    let keep = 0;
    let q = mp_head;
    let c = 0;
    while q < mp_tail && c < MP_N fuel MP_N {
        let s = mp_slot(q);
        if s >= MP_N {
            exit(1);
        }
        if mp_st[s] != MpState.Free && now <= wadd(mp_t[s], MP_TTL_MS) {
            keep = wadd(keep, 1);
        }
        q = wadd(q, 1);
        c = c + 1;
    }
    let o0 = mp_n_old;
    mp_expire(now);
    tm_fail(mp_live == keep);
    let expired = wsub(mp_n_old, o0);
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
    tm_fail(mp_n_refuse == wadd(r0, 1));
    tm_fail(mp_live == MP_N);
    tm_tx(0, 2);
    keccak256(tm_buf, 100, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    tm_fail(mp_find(tm_h) != MP_NONE);
    mp_now = t5 + MP_HOLD_MS + 1;
    tm_tx(MP_N, 2);
    tm_fail(mp_add(tm_buf, 100) == 1);
    tm_fail(mp_n_full == wadd(f0, 1));
    tm_fail(mp_n_refuse == wadd(r0, 1));
    tm_tx(0, 2);
    keccak256(tm_buf, 100, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    tm_fail(mp_find(tm_h) == MP_NONE);
    let refused = wsub(mp_n_refuse, r0);
    mp_expire(t5 + MP_HOLD_MS + MP_TTL_MS + 2);
    tm_fail(mp_live == 0);
    tm_puts(bufaddr(tm_m), 32);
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
        if tm_h == 0 {
            exit(1);
        }
        if (load8(tm_h) & 3) == 0 {
            traced = wadd(traced, 1);
        }
        tm_fail(mp_add(tm_buf, 100) == 1);
        i = i + 1;
    }
    mp_tr = 0;
    tm_puts(bufaddr(tm_kt), 32);
    put_num(traced);
    put('\n');
    // 6. holes behind a young live entry (node/mempool.tl mp_compact): a
    // full ring whose entries but the oldest were dropped (live 1, its
    // positions full) admits a newcomer by moving the oldest to the tail
    // (moved 1), which stays found; with TL_MP_COMPACT=0 it is refused.
    let t6 = wadd(mp_now, MP_TTL_MS * 4);
    mp_expire(t6);
    tm_fail(mp_live == 0);
    mp_now = t6;
    i = 0;
    while i < MP_N fuel 1048576 {
        tm_tx(i, 4);
        tm_fail(mp_add(tm_buf, 100) == 1);
        i = i + 1;
    }
    i = 1;
    while i < MP_N fuel 1048576 {
        tm_tx(i, 4);
        keccak256(tm_buf, 100, tm_h);
        if tm_h == 0 {
            exit(1);
        }
        let s6 = mp_find(tm_h);
        if s6 != MP_NONE {
            mp_drop(s6);
        }
        i = i + 1;
    }
    tm_fail(mp_live == 1);
    tm_fail(wsub(mp_tail, mp_head) == MP_N);
    let c6 = mp_n_compact;
    let r6 = mp_n_refuse;
    tm_tx(MP_N, 4);
    let acc = mp_add(tm_buf, 100);
    tm_fail(acc == 1);
    tm_fail(mp_live == 2);
    tm_fail(mp_n_refuse == r6);
    let moved = wsub(mp_n_compact, c6);
    tm_tx(0, 4);
    keccak256(tm_buf, 100, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    tm_fail(mp_find(tm_h) != MP_NONE);
    tm_tx(MP_N, 4);
    keccak256(tm_buf, 100, tm_h);
    if tm_h == 0 {
        exit(1);
    }
    tm_fail(mp_find(tm_h) != MP_NONE);
    tm_puts(bufaddr(tm_kcm), 32);
    put_num(acc);
    tm_kv(bufaddr(tm_kmv), moved);
    tm_kv(bufaddr(tm_kc), mp_live);
    put('\n');
    // 7. valid_before (node/mempool.tl mp_vb_expire): an expiring Tempo
    // transaction (0x76) can never be included once its valid_before
    // (seconds) has passed, so it leaves the pool then, through mp_poll's
    // clock with no feed open (the RPC-fed validator's case), and the RPC
    // hold's waiting count (node/vr_hold.tl vrh_bwait over mp_live) no
    // longer counts it. One with no valid_before, one later, and a plain
    // transaction stay.
    mp_expire(wadd(t6, MP_TTL_MS * 4));
    tm_fail(mp_live == 0);
    let t7 = 1800000000000;            // unix ms
    let s7 = t7 / 1000;
    mp_now = t7;
    i = 0;
    while i < 3 fuel 3 {
        tm_fail(mp_add(tm_buf, tm_t76(i, s7 + 10)) == 1);
        i = i + 1;
    }
    tm_fail(mp_add(tm_buf, tm_t76(3, s7 + 100)) == 1);
    tm_fail(mp_add(tm_buf, tm_t76(4, s7 + 100)) == 1);
    tm_fail(mp_add(tm_buf, tm_t76(5, 0)) == 1);
    tm_fail(mp_add(tm_buf, tm_t76(6, s7 + 1000)) == 1);   // past the wheel (MP_VBW s)
    tm_tx(7, 5);
    tm_fail(mp_add(tm_buf, 100) == 1);
    tm_fail(mp_live == 8);
    let v7 = mp_n_vb;
    let w0 = vrh_bwait(mp_live, 0, 0);
    tm_fail(w0 == 8);
    mp_poll(t7 + 9999);                // before valid_before: all stay
    tm_fail(mp_live == 8);
    mp_poll(t7 + 10000);               // valid_before <= now: the three leave
    let l7 = mp_live;
    tm_fail(l7 == 5);
    tm_fail(tm_live76(0, s7 + 10) == 0);
    tm_fail(tm_live76(2, s7 + 10) == 0);
    tm_fail(tm_live76(3, s7 + 100) == 1);
    tm_fail(tm_live76(5, 0) == 1);
    let w7 = vrh_bwait(mp_live, 0, 0);
    tm_fail(w7 == 5);
    tm_fail(vrh_bwait(mp_live, 1, 0) == 4);
    // one dropped before its valid_before (a finalized block's) is not
    // counted again at it; a copy that arrives expired leaves at the next
    // second; one past the wheel at its own
    tm_t76(3, s7 + 100);
    keccak256(tm_buf, 27, tm_h);
    mp_include(tm_h);
    mp_poll(t7 + 100000);
    tm_fail(mp_live == 3);
    tm_fail(tm_live76(4, s7 + 100) == 0);
    mp_now = t7 + 100000;
    tm_fail(mp_add(tm_buf, tm_t76(1, s7 + 10)) == 1);
    tm_fail(mp_live == 4);
    mp_poll(t7 + 101000);
    tm_fail(mp_live == 3);
    tm_fail(tm_live76(6, s7 + 1000) == 1);
    mp_vb_expire(t7 + 1000000);       // the wheel itself: past MP_TTL_MS, mp_poll's TTL would take them first (8)
    tm_fail(mp_live == 2);
    tm_fail(tm_live76(6, s7 + 1000) == 0);
    tm_fail(tm_live76(5, 0) == 1);
    // counted once each: the three, the second at s7 + 100, the late copy,
    // the one past the wheel (not the one a block included)
    tm_fail(wsub(mp_n_vb, v7) == 6);
    // a call visits at most MP_VB_MAX entries: more expiring in one second
    // leave over two calls
    let t8 = t7 + 1000000;
    mp_now = t8;
    i = 0;
    while i < TM_VBN fuel TM_VBN {
        tm_fail(mp_add(tm_buf, tm_t76(wadd(1000, i), s7 + 1010)) == 1);
        i = i + 1;
    }
    tm_fail(TM_VBN == MP_VB_MAX + 100);
    tm_fail(mp_live == MP_VB_MAX + 102);
    mp_vb_expire(t7 + 1010000);
    tm_fail(mp_live == 102);
    tm_fail(tm_nlive() == 102);
    mp_vb_expire(t7 + 1010000);
    tm_fail(mp_live == 2);
    tm_fail(tm_live76(1000, s7 + 1010) == 0);
    tm_fail(tm_live76(wadd(1000, TM_VBN - 1), s7 + 1010) == 0);
    tm_fail(tm_nlive() == 2);
    tm_fail(wsub(mp_n_vb, v7) == MP_VB_MAX + 106);
    tm_puts(bufaddr(tm_kvb), 32);
    put_num(wsub(8, l7));
    tm_kv(bufaddr(tm_kw0), w0);
    tm_kv(bufaddr(tm_kw1), w7);
    tm_kv(bufaddr(tm_kc), mp_live);
    put('\n');
    // 8. the TTL with no feed open (the RPC-fed validator's case): mp_poll
    // runs mp_expire before it returns for want of a feed, so the two
    // entries left from 7 (added at t7, past MP_TTL_MS now) leave.
    tm_fail(mp_live == 2);
    let o8 = mp_n_old;
    mp_poll(t7 + 1010001);
    let l8 = mp_live;
    tm_fail(l8 == 0);
    tm_fail(wsub(mp_n_old, o8) == 2);
    tm_puts(bufaddr(tm_kttl), 24);
    put_num(wsub(2, l8));
    tm_kv(bufaddr(tm_kc), l8);
    put('\n');
    flush();
    if tm_bad != 0 {
        exit(1);
    }
    return 0;
}
