// The validator's mempool (node lane): raw transactions (EIP-2718 bytes)
// that node_propose (node/propose.tl) builds its blocks from.
//
// Source: a file or FIFO opened with mp_open (val_glue: the node input's
// "M <path>" line), read without blocking by mp_poll, one transaction per
// line as hex ("T <hex>" or "<hex>", 0x optional), as
// scripts/node-devnet/mempool-feed.sh writes it from a tempo node's pool.
// Drivers add transactions directly with mp_add.
//
// Entries live in a ring of MP_N slots in arrival order, which is the order
// the builder tries them in. A transaction is dropped when a block that
// includes it is finalized (node_finalized calls mp_seen as it commits the
// block; a block only verified, proposed or on a proposal's path may still
// be nullified, so its transactions stay, and the builder skips them while
// such a block is the parent's ancestor), after MP_STRIKES builds it failed
// in, or after MP_TTL_MS. When the ring's positions are full, the oldest
// entry makes room only when it is older than MP_HOLD_MS (a straggler);
// else the newcomer is refused (mp_add). The hashes of the last MP_INC
// transactions seen in blocks are kept, so one that reaches the mempool
// after its block (the feed lags the pool) is refused at once. A
// duplicate of a live entry is refused too.
//
// Both lookups are hash tables keyed by a hash's first 8 bytes (linear
// probing, deletion by backward shift): mp_ix maps live entries to their
// slot, mp_incx holds the included ring's keys. Before, each lookup walked
// the whole ring (6% of a validator's samples at 800 tx/s).

const MP_N = 131072;              // a power of two (mp_slot); 18 s of a 7,000 tx/s feed
const MP_NONE = 18446744073709551615;
const MP_MAXTX = 131072;          // a larger transaction is refused
const MP_LB = 1048576;            // line buffer (a longer line is dropped)
const MP_STRIKES = 3;
const MP_TTL_MS = 120000;
const MP_HOLD_MS = 10000;         // a full ring drops its oldest entry only past this age
const MP_INC = 65536;
const MP_IXN = 262144;           // mp_ix: 2 * MP_N
const MP_INCXN = 131072;          // mp_incx: 2 * MP_INC
const MP_FREE = 0;
const MP_NEW = 1;                 // not decoded yet
const MP_OK = 2;                  // decodes as a transaction (node_propose)

var mp_ready: u64;
var mp_fd: u64;                   // 0: no source
var mp_on: u64;                   // 1: blocks are watched (mp_open, mp_enable)
var mp_raw: [u64; MP_N];
var mp_cap: [u64; MP_N];
var mp_len: [u64; MP_N];
var mp_st: [u64; MP_N];
var mp_strk: [u64; MP_N];
var mp_t: [u64; MP_N];
var mp_h64: [u64; MP_N];
var mp_h: u64;                    // MP_N * 32
var mp_head: u64;                 // ring positions (mod MP_N)
var mp_tail: u64;
var mp_live: u64;
var mp_inc: [u64; MP_INC];        // first 8 hash bytes of included txs
var mp_inc_n: u64;
var mp_ix: [u64; MP_IXN];         // live entries: slot + 1, 0 empty
var mp_incx: [u64; MP_INCXN];     // included keys, 0 empty
var mp_lb: u64;
var mp_ll: u64;
var mp_skip: u64;                 // dropping the rest of an overlong line
var mp_tx: u64;                   // MP_MAXTX scratch
var mp_hh: u64;                   // 32 scratch
var mp_now: u64;
// TL_TRACE (val_glue sets mp_tr from the environment; 0: off, one compare
// per transaction): of the transactions whose hash's first byte has its low
// mp_tr bits clear, "TA <hash's first 8 bytes> <unix us>" when admitted and
// "TC <hash> <block number (mp_tr_num)> <unix us>" when a committed block
// includes it (scripts/mixnet/trace.sh joins them).
var mp_tr: u64;
var mp_tr_num: u64;
var mp_trts: [u8; 16];

// Counters (val_glue's stats line, the drivers' summaries).
var mp_n_in: u64;                 // added
var mp_n_dup: u64;                // refused: already live
var mp_n_inc: u64;                // refused: already in a block
var mp_n_bad: u64;                // refused: not hex, empty, too large, or not a transaction
var mp_n_seen: u64;               // dropped: a block included it
var mp_n_strike: u64;             // dropped: failed MP_STRIKES builds
var mp_n_old: u64;                // dropped: older than MP_TTL_MS
var mp_n_full: u64;               // dropped: the ring was full, the oldest past MP_HOLD_MS
var mp_n_refuse: u64;             // refused: the ring was full of entries younger than that

// The table index a key starts its probe at (keys are hash bytes: their
// low bits are as good as any).
@pre(n >= 1) fn mp_home(k: u64, n: u64) -> u64 {
    return (k ^ (k >> 29)) & (n - 1);
}

fn mp_ix_put(s: u64) -> u64 {
    let i = mp_home(mp_h64[s], MP_IXN) & (MP_IXN - 1);
    let n = 0;
    while n < MP_IXN && mp_ix[i] != 0 fuel MP_IXN {
        n = n + 1;
        i = (i + 1) & (MP_IXN - 1);
    }
    if n == MP_IXN {
        rt_fatal(97);                   // full table: halts where the old probe ran out of fuel
    }
    mp_ix[i] = s + 1;
    return 0;
}

// Removes table cell i, shifting back the cells after it that probed past it.
fn mp_ix_hole(i0: u64) -> u64 {
    let i = i0;
    let j = i;
    while 1 fuel MP_IXN {
        j = (j + 1) & (MP_IXN - 1);
        let v = mp_ix[j];
        if v == 0 {
            break;
        }
        let k = mp_home(mp_h64[v - 1], MP_IXN) & (MP_IXN - 1);
        // v may move to i when its home is not in (i, j] (cyclically)
        if (i <= j && (k <= i || k > j)) || (i > j && k <= i && k > j) {
            mp_ix[i] = v;
            i = j;
        }
    }
    mp_ix[i] = 0;
    return 0;
}

fn mp_ix_del(s: u64) -> u64 {
    let i = mp_home(mp_h64[s], MP_IXN) & (MP_IXN - 1);
    while mp_ix[i] != 0 fuel MP_IXN {
        if mp_ix[i] == s + 1 {
            mp_ix_hole(i);
            return 0;
        }
        i = (i + 1) & (MP_IXN - 1);
    }
    return 0;
}

// The included set: key k (nonzero) present, 1.
@total fn mp_incx_has(k: u64) -> u64 {
    let i = mp_home(k, MP_INCXN) & (MP_INCXN - 1);
    let n = 0;
    while n < MP_INCXN && mp_incx[i] != 0 fuel MP_INCXN {
        n = n + 1;
        if mp_incx[i] == k {
            return 1;
        }
        i = (i + 1) & (MP_INCXN - 1);
    }
    if n == MP_INCXN {
        rt_fatal(97);                   // full table: halts where the old probe ran out of fuel
    }
    return 0;
}

fn mp_incx_put(k: u64) -> u64 {
    let i = mp_home(k, MP_INCXN) & (MP_INCXN - 1);
    while mp_incx[i] != 0 fuel MP_INCXN {
        if mp_incx[i] == k {
            return 0;
        }
        i = (i + 1) & (MP_INCXN - 1);
    }
    mp_incx[i] = k;
    return 0;
}

fn mp_incx_del(k: u64) -> u64 {
    let i = mp_home(k, MP_INCXN) & (MP_INCXN - 1);
    while mp_incx[i] != 0 fuel MP_INCXN {
        if mp_incx[i] == k {
            let j = i;
            while 1 fuel MP_INCXN {
                j = (j + 1) & (MP_INCXN - 1);
                let v = mp_incx[j];
                if v == 0 {
                    break;
                }
                let h = mp_home(v, MP_INCXN) & (MP_INCXN - 1);
                if (i <= j && (h <= i || h > j)) || (i > j && h <= i && h > j) {
                    mp_incx[i] = v;
                    i = j;
                }
            }
            mp_incx[i] = 0;
            return 0;
        }
        i = (i + 1) & (MP_INCXN - 1);
    }
    return 0;
}

@once fn mp_init() -> u64 {
    if mp_ready == 1 {
        return 0;
    }
    mp_h = arena_alloc(MP_N * 32);
    mp_lb = arena_alloc(MP_LB);
    mp_tx = arena_alloc(MP_MAXTX);
    mp_hh = arena_alloc(32);
    mp_ready = 1;
    return 0;
}

// Opens the source (a 0-terminated path) for non-blocking reads. 1 ok.
fn mp_open(path: u64) -> u64 {
    mp_init();
    let fd = syscall6(2, path, 2048, 0, 0, 0, 0);    // O_RDONLY | O_NONBLOCK
    if fd > 0xffffffff {
        return 0;
    }
    mp_fd = fd;
    mp_on = 1;
    return 1;
}

// Watches applied blocks (mp_seen) without a source: drivers that mp_add.
fn mp_enable() -> u64 {
    mp_init();
    mp_on = 1;
    return 0;
}

@total fn mp_slot(q: u64) -> u64 {
    return q & (MP_N - 1);
}

fn mp_drop(s: u64) -> u64 {
    if mp_st[s] != MP_FREE {
        mp_st[s] = MP_FREE;
        mp_live = mp_live - 1;
        mp_ix_del(s);
    }
    while mp_head < mp_tail && mp_st[mp_slot(mp_head)] == MP_FREE fuel MP_N {
        mp_head = mp_head + 1;
    }
    return 0;
}

// The live entry with hash h32, or MP_NONE.
fn mp_find(h32: u64) -> u64 {
    let k = load64(h32);
    let i = mp_home(k, MP_IXN) & (MP_IXN - 1);
    while mp_ix[i] != 0 fuel MP_IXN {
        let s = mp_ix[i] - 1;
        if mp_h64[s] == k && mem_eq(mp_h + s * 32, h32, 32) == 1 {
            return s;
        }
        i = (i + 1) & (MP_IXN - 1);
    }
    return MP_NONE;
}

@total @span(h32, 8) fn mp_was_included(h32: u64) -> u64 {
    let k = load64(h32);
    if k == 0 {
        return 0;
    }
    return mp_incx_has(k);
}

// Forgets that the transaction with hash h32 was included (drivers: one
// included longer ago than the last MP_INC).
fn mp_unseen(h32: u64) -> u64 {
    let k = load64(h32);
    if k == 0 || mp_incx_has(k) == 0 {
        return 0;
    }
    mp_incx_del(k);
    let i = 0;
    while i < MP_INC fuel MP_INC {
        if mp_inc[i] == k {
            mp_inc[i] = 0;
        }
        i = i + 1;
    }
    return 0;
}

// Adds n raw bytes at p. 1 added, 0 refused (counted).
fn mp_add(p: u64, n: u64) -> u64 {
    mp_init();
    if n == 0 || n > MP_MAXTX {
        mp_n_bad = mp_n_bad + 1;
        return 0;
    }
    keccak256(p, n, mp_hh);
    if mp_was_included(mp_hh) == 1 {
        mp_n_inc = mp_n_inc + 1;
        return 0;
    }
    if mp_find(mp_hh) != MP_NONE {
        mp_n_dup = mp_n_dup + 1;
        return 0;
    }
    if mp_tail - mp_head == MP_N {
        // The ring's positions are full (holes included). Its oldest entry
        // older than MP_HOLD_MS is a straggler (a nonce gap that never
        // filled, with the holes of everything included after it) and
        // makes room. A younger one is a backlog's: the oldest entries are
        // their senders' next nonces, and dropping them stranded every
        // later nonce of those senders (347,093 dropped at 5,000-7,000
        // tx/s on the box), so the newcomer is refused instead and the
        // nonce chains already held stay whole.
        let h0 = mp_slot(mp_head);
        if mp_st[h0] != MP_FREE && mp_now <= mp_t[h0] + MP_HOLD_MS {
            mp_n_refuse = mp_n_refuse + 1;
            return 0;
        }
        mp_n_full = mp_n_full + 1;
        mp_drop(h0);
    }
    let s = mp_slot(mp_tail);
    mp_tail = mp_tail + 1;
    if mp_raw[s] == 0 || mp_cap[s] < n {
        let c = n + 64;
        if c < 512 {
            c = 512;
        }
        mp_raw[s] = arena_alloc(c);
        mp_cap[s] = c;
    }
    mem_copy(mp_raw[s], p, n);
    mp_len[s] = n;
    mp_st[s] = MP_NEW;
    mp_strk[s] = 0;
    mp_t[s] = mp_now;
    mp_h64[s] = load64(mp_hh);
    mem_copy(mp_h + s * 32, mp_hh, 32);
    mp_ix_put(s);
    mp_live = mp_live + 1;
    mp_n_in = mp_n_in + 1;
    if mp_tr != 0 {
        mp_tr_tx('A', mp_hh);
    }
    return 1;
}

fn mp_tr_us() -> u64 {
    syscall6(228, 0, bufaddr(mp_trts), 0, 0, 0, 0);
    return load64(bufaddr(mp_trts)) * 1000000 + load64(bufaddr(mp_trts) + 8) / 1000;
}

fn mp_tr_tx(tag: u64, h32: u64) -> u64 {
    if (load8(h32) & ((1 << mp_tr) - 1)) != 0 {
        return 0;
    }
    put('T');
    put(tag);
    put(' ');
    let i = 0;
    while i < 8 fuel 8 {
        put_hex_byte(load8(h32 + i));
        i = i + 1;
    }
    if tag == 'C' {
        put(' ');
        put_num(mp_tr_num);
    }
    put(' ');
    put_num(mp_tr_us());
    put(10);
    return 0;
}

@total fn mp_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

// One input line (without its newline): "T <hex>" or "<hex>".
fn mp_line(p: u64, n: u64) -> u64 {
    let i = 0;
    if n > 0 && load8(p) == 'T' {
        i = 1;
    }
    while i < n && (load8(p + i) == ' ' || load8(p + i) == '\r') fuel 16 {
        i = i + 1;
    }
    let e = n;
    while e > i && (load8(p + e - 1) == ' ' || load8(p + e - 1) == '\r') fuel 16 {
        e = e - 1;
    }
    if i == e {
        return 0;                 // blank line
    }
    if i + 1 < e && load8(p + i) == '0' && load8(p + i + 1) == 'x' {
        i = i + 2;
    }
    if (e - i) % 2 != 0 || (e - i) / 2 > MP_MAXTX {
        mp_n_bad = mp_n_bad + 1;
        return 0;
    }
    let m = 0;
    while i < e fuel MP_LB {
        let h = mp_hexv(load8(p + i));
        let l = mp_hexv(load8(p + i + 1));
        if h > 15 || l > 15 {
            mp_n_bad = mp_n_bad + 1;
            return 0;
        }
        store8(mp_tx + m, h * 16 + l);
        m = m + 1;
        i = i + 2;
    }
    return mp_add(mp_tx, m);
}

// Drops entries past MP_TTL_MS (now: ms). Entries arrive in time order,
// so only the oldest live ones can be past it.
fn mp_expire(now: u64) -> u64 {
    mp_now = now;
    while mp_head < mp_tail fuel MP_N {
        let s = mp_slot(mp_head);
        if mp_st[s] == MP_FREE {
            mp_head = mp_head + 1;
            continue;
        }
        if now <= mp_t[s] + MP_TTL_MS {
            break;
        }
        mp_n_old = mp_n_old + 1;
        mp_drop(s);               // advances mp_head past free slots
    }
    return 0;
}

// Reads what the source has (never blocks); returns the entries added.
// The clock moves without a source too: gossip, devp2p and RPC entries
// take their arrival time from it (mp_t).
fn mp_poll(now: u64) -> u64 {
    mp_now = now;
    if mp_fd == 0 {
        return 0;
    }
    let added = 0;
    while 1 fuel 4096 {
        let r = syscall6(0, mp_fd, mp_lb + mp_ll, MP_LB - mp_ll, 0, 0, 0);
        if r == 0 || r > MP_LB {
            break;                // nothing now (EOF of a file, EAGAIN) or an error
        }
        let end = mp_ll + r;
        let st = 0;
        let i = mp_ll;
        while i < end fuel MP_LB {
            if load8(mp_lb + i) == '\n' {
                if mp_skip == 0 {
                    added = added + mp_line(mp_lb + st, i - st);
                }
                mp_skip = 0;
                st = i + 1;
            }
            i = i + 1;
        }
        // keep the partial last line
        let rest = end - st;
        if rest == MP_LB {
            mp_skip = 1;          // overlong: drop it up to its newline
            mp_n_bad = mp_n_bad + 1;
            rest = 0;
        } else if st > 0 && rest > 0 {
            let k = 0;
            while k < rest fuel MP_LB {
                store8(mp_lb + k, load8(mp_lb + st + k));
                k = k + 1;
            }
        }
        mp_ll = rest;
    }
    mp_expire(now);
    return added;
}

// The transactions of the decoded block in pool slot blk were included:
// drop them and remember their hashes.
@effect(final) fn mp_seen(blk: u64) -> u64 {
    if mp_on == 0 {
        return 0;
    }
    let txs = fld(blk, B_TXS);
    let n = pl[txs];
    let k = 0;
    while k < n fuel 65536 {
        enc_init();
        enc_tx_2718(pv[txs] + k);
        keccak256(wb, wp, mp_hh);
        if mp_tr != 0 {
            mp_tr_tx('C', mp_hh);
        }
        sc_del(mp_hh);
        mp_include(mp_hh);
        k = k + 1;
    }
    return 0;
}

// The transaction with hash h32 was included: remember it (the last MP_INC)
// and drop its live entry.
fn mp_include(h32: u64) -> u64 {
    let hk = load64(h32);
    if hk != 0 && mp_incx_has(hk) == 0 {
        let r = mp_inc_n % MP_INC;
        if mp_inc[r] != 0 {
            mp_incx_del(mp_inc[r]);
        }
        mp_inc[r] = hk;
        mp_incx_put(hk);
        mp_inc_n = mp_inc_n + 1;
    }
    if mp_live > 0 {
        let s = mp_find(h32);
        if s != MP_NONE {
            mp_n_seen = mp_n_seen + 1;
            mp_drop(s);
        }
    }
    return 0;
}

// A build failed on entry s: drop it after MP_STRIKES.
fn mp_strike(s: u64) -> u64 {
    mp_strk[s] = mp_strk[s] + 1;
    if mp_strk[s] >= MP_STRIKES {
        mp_n_strike = mp_n_strike + 1;
        mp_drop(s);
    }
    return 0;
}

// Refused after decoding (not a transaction, a system tx, a subblock tx).
fn mp_reject(s: u64) -> u64 {
    mp_n_bad = mp_n_bad + 1;
    mp_drop(s);
    return 0;
}
// ---- sender cache (TL_SIGCACHE, default 1; 0 off) ----
// A transaction's sender keyed by its hash (keccak256 of its EIP-2718
// bytes, the full 32 bytes): recover_sender's result is a function of the
// bytes alone, so once the validator recovered one anywhere (RPC admission,
// a gossiped transaction, a recovery worker, pr_classify, a batched
// classification pass) the others take it instead of recovering it again:
// rcw_dispatch hands it to the worker with the job (which then only
// classifies) or posts none for a 0x76 one, pr_classify takes it, and
// vt_mempool_hints hints a block's import with it (sc_hint). Only senders
// the validator recovered itself are kept (a peer's claimed sender never
// is: val_rpc.tl pl_claim_take).
//
// SC_SETS sets of SC_WAYS entries of SC_SZ bytes (1,048,576 entries, 92
// MB, allocated once: at 45,000 tx/s offered a pool's pending senders
// outgrew the 524,288 before, 680,000 entries replaced live in 300 s): hash (32), sender (20) at 32, keychain user flag at 52,
// inner signature type at 53, access key id (20) at 56, the put's stamp
// (u64) at 80. A put fills an empty way of the hash's set, else replaces
// its oldest (the lowest stamp). A finalized block's transactions leave it
// (mp_seen, mp_seen_hashes: sc_del), since no later block can include the
// same bytes again, so it holds what is still pending rather than what
// blocks already took. Before, one direct-mapped entry per hash's low bits
// (131,072, never emptied): a pending transaction's entry was often
// replaced before its block came. Simulated with random hashes, 13,000-tx
// blocks admitted 6 (10, 14) blocks before their hints are made and every
// tx put twice: 32% (20%, 15%) of a block's senders were still there,
// 99.9% (99.8%, 99.3%) now. An entry whose hash starts with 8 zero bytes
// is empty (such a hash is never kept: a miss).
const SC_WAYS = 8;
const SC_SETS = 131072;           // a power of two
const SC_SZ = 88;
var sc_k: [u8; 16] = "TL_SIGCACHE=";
var sc_on: u64;                   // 0 not read yet, 1 off, 2 on
var sc_tab: u64;
var sc_stamp: u64;
var vt_n_sc_put: u64;
var vt_n_sc_hit: u64;
var vt_n_sc_miss: u64;
var vt_n_sc_del: u64;             // entries a finalized block removed
var vt_n_sc_repl: u64;            // entries a put replaced while still live
var vt_n_sc_job: u64;             // senders a recovery worker's done job put (sc_job_put)
var vt_n_sc_jbad: u64;            // done jobs whose hash was not their bytes' (never put)

var sc_envp: [u8; 24] = "/proc/self/environ";
var sc_envb: [u8; 65536];

// 0 when the environment sets TL_SIGCACHE=0, else 1.
fn sc_env() -> u64 {
    let fd = syscall6(2, bufaddr(sc_envp), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 1;
    }
    let n = 0;
    while n < 65536 fuel 64 {
        let r = syscall6(0, fd, bufaddr(sc_envb) + n, 65536 - n, 0, 0, 0);
        if slt(r, 1) == 1 {
            break;
        }
        n = n + r;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let i = 0;
    while i + 12 < n fuel 65536 {
        let prev = 0;
        if i > 0 {
            prev = sc_envb[i - 1];
        }
        if prev == 0 && mem_eq(bufaddr(sc_envb) + i, bufaddr(sc_k), 12) == 1 {
            if sc_envb[i + 12] == '0' {
                return 0;
            }
            return 1;
        }
        i = i + 1;
    }
    return 1;
}

fn sc_enabled() -> u64 {
    if sc_on == 0 {
        sc_on = 1;
        if sc_env() != 0 {
            sc_on = 2;
        }
    }
    if sc_on != 2 {
        return 0;
    }
    if sc_tab == 0 {
        sc_tab = arena_alloc(SC_SETS * SC_WAYS * SC_SZ);
        let i = 0;
        while i < SC_SETS * SC_WAYS fuel 2097152 {
            store64(sc_tab + i * SC_SZ, 0);
            i = i + 1;
        }
    }
    return 1;
}

// The first entry of hash h32's set.
fn sc_set(h32: u64) -> u64 {
    return sc_tab + ((load64(h32) >> 7) & (SC_SETS - 1)) * (SC_WAYS * SC_SZ);
}

// The entry of set e0 holding hash h32, or 0.
fn sc_way(e0: u64, h32: u64) -> u64 {
    let w = 0;
    while w < SC_WAYS fuel SC_WAYS {
        let e = e0 + w * SC_SZ;
        if load64(e) == load64(h32) && mem_eq(e, h32, 32) == 1 {
            return e;
        }
        w = w + 1;
    }
    return 0;
}

// Keeps hash h32's sender (and, kc 1, its keychain access key id kid20 and
// inner signature type ot).
fn sc_put(h32: u64, sender20: u64, kc: u64, ot: u64, kid20: u64) -> u64 {
    if sc_enabled() == 0 || load64(h32) == 0 {
        return 0;
    }
    let e0 = sc_set(h32);
    let e = sc_way(e0, h32);
    if e == 0 {
        // an empty way, else the oldest
        e = e0;
        let w = 0;
        while w < SC_WAYS fuel SC_WAYS {
            let x = e0 + w * SC_SZ;
            if load64(x) == 0 {
                e = x;
                break;
            }
            if load64(x + 80) < load64(e + 80) {
                e = x;
            }
            w = w + 1;
        }
        if load64(e) != 0 {
            vt_n_sc_repl = vt_n_sc_repl + 1;
        }
    }
    store64(e, 0);
    mem_copy(e + 32, sender20, 20);
    store8(e + 52, kc);
    store8(e + 53, ot);
    if kc == 1 {
        mem_copy(e + 56, kid20, 20);
    }
    sc_stamp = sc_stamp + 1;
    store64(e + 80, sc_stamp);
    mem_copy(e + 8, h32 + 8, 24);
    store64(e, load64(h32));
    vt_n_sc_put = vt_n_sc_put + 1;
    return 0;
}

// The entry holding hash h32's sender, or 0.
fn sc_get(h32: u64) -> u64 {
    if sc_enabled() == 0 || load64(h32) == 0 {
        return 0;
    }
    let e = sc_way(sc_set(h32), h32);
    if e == 0 {
        vt_n_sc_miss = vt_n_sc_miss + 1;
        return 0;
    }
    vt_n_sc_hit = vt_n_sc_hit + 1;
    return e;
}

// Hash h32's transaction was finalized: its entry, if any, is emptied.
fn sc_del(h32: u64) -> u64 {
    if sc_on != 2 || sc_tab == 0 || load64(h32) == 0 {
        return 0;
    }
    let e = sc_way(sc_set(h32), h32);
    if e != 0 {
        store64(e, 0);
        vt_n_sc_del = vt_n_sc_del + 1;
    }
    return 0;
}

// A block's sender hint (import.tl imp_hint's 21 bytes at out21) for hash
// h32 from the cache: 1 with status 0 and the sender, else 0 and out21
// untouched. The hash is the full transaction's, so a transaction differing
// in any byte (another signature, a tampered field) misses and is
// recovered from its own bytes.
fn sc_hint(h32: u64, out21: u64) -> u64 {
    let e = sc_get(h32);
    if e == 0 {
        return 0;
    }
    store8(out21, 0);
    mem_copy(out21 + 1, e + 32, 20);
    return 1;
}

// ---- recovery workers' senders into the cache (TL_SIGALL) ----
// Every sender a recovery worker recovers (propose.tl rcw_worker: the
// mempool's arrivals, the intake queue's gossiped and RPC transactions)
// goes in the cache as soon as its job is done (propose.tl rcw_harvest),
// not only when the validator classifies its entry: the job ring holds
// 65,536 arrivals, under 1.5 s at 45,000 tx/s, while a transaction waits
// seconds for its block, so a job overwritten before its entry was
// classified left the selection or a peer's block to recover it again on
// the validator's thread. A job (offsets of propose.tl's layout): 16
// length, 24 recover_sender's code (0 ok), 32 sender (20), 56 keychain
// user flag, 57 inner signature type, 59 this check, 64 access key id
// (20), 96 the hash it was posted with, 256 the bytes. The hash comes from
// whoever posted the job (a gossiped transaction's from the intake queue),
// so the worker checks it is keccak256 of the bytes it recovered from
// (sc_job_mark: byte 59 1 when equal) and only such a job is kept: no hash
// ever maps to the sender of other bytes.
var sc_jh: [u8; 32];

// Worker: marks job j's hash as its bytes' (byte 59: 1) or not (0).
fn sc_job_mark(j: u64) -> u64 {
    store8(j + 59, 0);
    let len = load64(j + 16);
    keccak256(j + 256, len, bufaddr(sc_jh));
    if mem_eq(bufaddr(sc_jh), j + 96, 32) == 1 {
        store8(j + 59, 1);
    }
    return 0;
}

// Done job j's sender into the cache when it recovered one from bytes
// whose hash it was posted with: 1 kept.
fn sc_job_put(j: u64) -> u64 {
    if load64(j + 24) != 0 {
        return 0;
    }
    if load8(j + 59) != 1 {
        vt_n_sc_jbad = vt_n_sc_jbad + 1;
        return 0;
    }
    if sc_enabled() == 0 || load64(j + 96) == 0 {
        return 0;
    }
    sc_put(j + 96, j + 32, load8(j + 56), load8(j + 57), j + 64);
    vt_n_sc_job = vt_n_sc_job + 1;
    return 1;
}

// The hash of decoded transaction t (keccak256 of its EIP-2718 bytes) into
// mp_hh.
fn mp_tx_hash(t: u64) -> u64 {
    enc_init();
    enc_tx_2718(t);
    keccak256(wb, wp, mp_hh);
    return 0;
}

// ---- block transaction hashes ----
// vt_mempool_hints hashes every transaction of a peer's block it verifies;
// the block's hashes are kept here (MH_N blocks, by block hash) so that
// node_finalized's mp_seen takes them (mp_seen_hashes) instead of decoding
// the block again and encoding and hashing each transaction once more.
const MH_N = 4;
var mh_dig: [u8; 128];            // MH_N * 32
var mh_n: [u64; MH_N];            // 0: empty
var mh_buf: [u64; MH_N];          // MH_CAP * 32 bytes each, allocated when first used
var mh_next: u64;
const MH_CAP = 65536;
var mh_cur: u64;                  // the buffer being filled (mh_begin), 0 none
var mh_cn: u64;
var vt_n_mh_hit: u64;             // finalized blocks whose hashes were kept

// Starts keeping n hashes for block d32 (replacing the oldest kept block).
fn mh_begin(d32: u64, n: u64) -> u64 {
    mh_cur = 0;
    if n == 0 || n > MH_CAP {
        return 0;
    }
    let i = mh_next % MH_N;
    mh_next = mh_next + 1;
    if mh_buf[i] == 0 {
        mh_buf[i] = arena_alloc(MH_CAP * 32);
    }
    mh_n[i] = 0;
    mem_copy(bufaddr(mh_dig) + i * 32, d32, 32);
    mh_cur = i + 1;
    mh_cn = n;
    return 0;
}

// Hash k (of mh_begin's n) is h32.
fn mh_put(k: u64, h32: u64) -> u64 {
    if mh_cur == 0 || k >= mh_cn {
        return 0;
    }
    mem_copy(mh_buf[mh_cur - 1] + k * 32, h32, 32);
    return 0;
}

// All n hashes are in.
fn mh_end() -> u64 {
    if mh_cur != 0 {
        mh_n[mh_cur - 1] = mh_cn;
    }
    mh_cur = 0;
    return 0;
}

// Kept block d32's slot + 1, or 0.
fn mh_find(d32: u64) -> u64 {
    let i = 0;
    while i < MH_N fuel MH_N {
        if mh_n[i] != 0 && mem_eq(bufaddr(mh_dig) + i * 32, d32, 32) == 1 {
            return i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// node_finalized: block d32's transactions were included, from its kept
// hashes; 1 done, 0 not kept (the caller decodes it for mp_seen).
@effect(final) fn mp_seen_hashes(d32: u64) -> u64 {
    if mp_on == 0 {
        return 1;
    }
    let s = mh_find(d32);
    if s == 0 {
        return 0;
    }
    let b = mh_buf[s - 1];
    let n = mh_n[s - 1];
    let k = 0;
    while k < n fuel MH_CAP {
        mem_copy(mp_hh, b + k * 32, 32);
        if mp_tr != 0 {
            mp_tr_tx('C', mp_hh);
        }
        sc_del(mp_hh);
        mp_include(mp_hh);
        k = k + 1;
    }
    mh_n[s - 1] = 0;
    vt_n_mh_hit = vt_n_mh_hit + 1;
    return 1;
}
@legacy;
