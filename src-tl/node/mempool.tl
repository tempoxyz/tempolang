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
// in, at its valid_before when it is a Tempo transaction (0x76) that has
// one (mp_vb_expire), or after MP_TTL_MS. When the ring's positions are
// full, the oldest entry makes room only when it is older than
// MP_HOLD_MS (a straggler); else, while fewer than MP_N entries are live,
// the oldest live entries move to the tail past the holes (mp_compact),
// and only a ring of MP_N live entries refuses the newcomer (mp_add). The hashes of the last MP_INC
// transactions seen in blocks are kept, so one that reaches the mempool
// after its block (the feed lags the pool) is refused at once. A
// duplicate of a live entry is refused too.
//
// Both lookups are hash tables keyed by a hash's first 8 bytes (linear
// probing, deletion by backward shift): mp_ix maps live entries to their
// slot, mp_incx holds the included ring's keys. Before, each lookup walked
// the whole ring (6% of a validator's samples at 800 tx/s). A key's home is
// SipHash-1-3 of it under mp_hk, 64 random bits drawn once at mp_init (the
// world's rand; tl0c/det.tl's @keyed): keys whose low bits agree (their low
// bits were the home before) no longer share one probe chain. Only the
// @keyed functions read mp_hk or walk the tables, so no result depends on
// the key (tests/node/keyed).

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
enum MpState {
    Free,
    New,  // not decoded yet
    Ok,   // decodes as a transaction (node_propose)
}

// The raw transactions' buffers, in size classes: class k holds MP_N
// buffers of 512 << k bytes (512 .. MP_MAXTX), slot s's at mp_rb[k] + s
// times that. Class 0 is mp_init's slab (MP_SLOT = 512, faulted in by
// mp_touch before the clock); classes 1 .. MP_RCL are one reserved private
// mapping each (MAP_NORESERVE, on 4 KiB pages: MADV_NOHUGEPAGE), so a
// larger buffer costs only the pages its bytes touch. mp_add copies a
// transaction into its slot's buffer of the smallest class that holds it,
// unless the slot's buffer already does: nothing is allocated per
// transaction, and no outgrown buffer is left behind as the arena's were.
const MP_RC = 9;
const MP_RCL = 8;                   // the last class: 512 << MP_RCL is MP_MAXTX
var mp_rb: [u64; MP_RC];

machine MpReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var mp_ready: MpReady;
var mp_fd: u64;                   // 0: no source
// The feed's reader moved to the mempool process (TL_SPLITVAL): there
// (mp_out 1) each line's transaction goes on the ready ring, hashed
// (node/val_rpc.tl spv_feed_put), and the consensus process (mp_rd_off 1)
// only takes them (node/spv.tl spv_take) instead of hex-decoding and
// hashing the feed on its own thread.
machine MpOut {
    Off, On;
    * -> On;
}
var mp_out: MpOut;
machine MpRd {
    On, Off;
    * -> Off;
}
var mp_rd_off: MpRd;
// Off: applied blocks are not watched; On: mp_open or mp_enable watches them (node_build's selector turns it Off).
machine MpWatch {
    Off, On;
    Off -> On;
    On -> On;
    * -> Off;
}
var mp_on: MpWatch;
const MP_SLOT = 512;               // a slot's own buffer (mp_init's slab)
var mp_raw: [u64; MP_N];
var mp_cap: [u64; MP_N];
var mp_len: [Len; MP_N];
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
var mp_hk: u64;                   // the tables' key (nd_random64 at mp_init)
@keyed(mp_hk) var mp_ix: [u64; MP_IXN];         // live entries: slot + 1, 0 empty
@keyed(mp_hk) var mp_ixh: [u64; MP_IXN];        // a live cell's entry's home (mp_ix_hole reads it, not the entry's key)
@keyed(mp_hk) var mp_incx: [u64; MP_INCXN];     // included keys, 0 empty
var mp_lb: u64;
var mp_ll: u64;
// Drop while the rest of an overlong line is dropped, up to its newline; Keep otherwise.
machine MpSkip {
    Keep, Drop;
    Keep -> Drop;
    Drop -> Drop;
    * -> Keep;
}
var mp_skip: MpSkip;
var mp_tx: u64;                   // MP_MAXTX scratch
var mp_hh: u64;                   // 32 scratch
var mp_hh_pre: u64;               // mp_add's hash when the caller has it (32), else 0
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
var mp_n_vb: u64;                 // dropped: a 0x76 transaction past its valid_before (mp_vb_expire;
                                  // not a loss for pl_sink_lost: the pool's copy expired too)
var mp_n_full: u64;               // dropped: the ring was full, the oldest past MP_HOLD_MS
var mp_n_refuse: u64;             // refused: the ring was full of entries younger than that
// Compaction (mp_compact, W4): a full ring of positions with holes (live
// entries fewer than MP_N) makes room by moving its oldest live entries
// to the tail instead of refusing, so admission is full only when MP_N
// entries are live. TL_MP_COMPACT=0 turns it off (the tests' canary).
const MP_CMP_MAX = 4096;          // entries one admission may move
var mp_n_compact: u64;            // entries moved to the tail
var mp_cmp_k: [u8; 16] = "TL_MP_COMPACT=";
// Compaction's switch, read once on first use: Unread, then Off, or On when its env flag is set.
machine MpCmp {
    Unread, Off, On;
    Unread -> Off;
    Off -> On;
}
var mp_cmp_on: MpCmp;
// The ring's occupancy hold (on by default; TL_MP_OCC_HOLD=0 turns it off): at
// MP_OCC_LIM live entries the feed's next lines wait in the file
// (mp_poll), and the RPC holds (node/val_rpc.tl vr_hold_tick, from the
// consensus process's mp_live on spv's shared words, VRH_C_OCC), so a
// burst stops at the ring's real limit instead of filling it: a full ring
// refuses newcomers (mp_add), and each refused transaction strands its
// sender's later nonces until MP_TTL_MS (pipe_devnet at PER=300
// CHUNK=24000, a 96k tx/s feed: 16-34k refused, 35-90k aged out). MP_N
// less two RPC holds' worth (node/val_rpc.tl VR_HOLD): the blocks in
// flight and the build's selection stay in the ring until finalized.
// MP_N less one RPC hold's worth (node/val_rpc.tl VR_HOLD): at 65,536 the
// hold engaged under steady load and cost 5-9% tx/s on a bench box (blocks
// of 13.7k transactions against 17.2k); at 98,304 a steady 150k load never
// reaches it, and a burst still never fills the ring. TL_MP_OCC_LIM sets
// another limit (at most MP_N).
const MP_OCC_LIM = 98304;
machine MpOcc {
    Unread, Off, On;
    Unread -> Off;
    Off -> On;
}
var mp_occ_on: MpOcc;
var mp_occ_k: [u8; 16] = "TL_MP_OCC_HOLD=";
var mp_occ_k2: [u8; 16] = "TL_MP_OCC_LIM=";
var mp_occ_lim: u64;              // TL_MP_OCC_LIM (MP_OCC_LIM when unset; at most MP_N), read with the switch
var mp_n_occ: u64;                // mp_poll calls that left lines in the feed (the ring at MP_OCC_LIM)

// 1 unless TL_MP_OCC_HOLD=0 (read once).
fn mp_occ() -> u64 {
    if mp_occ_on == MpOcc.Unread {
        mp_occ_on = MpOcc.Off;
        if mp_env_flag_d(bufaddr(mp_occ_k), 15, 1) != 0 {
            mp_occ_on = MpOcc.On;
        }
        mp_occ_lim = mp_env_num(bufaddr(mp_occ_k2), 14, MP_OCC_LIM);
        if mp_occ_lim == 0 || mp_occ_lim > MP_N {
            mp_occ_lim = MP_OCC_LIM;
        }
    }
    if mp_occ_on == MpOcc.On {
        return 1;
    }
    return 0;
}

// 1 when the occupancy hold holds: on, and mp_live at MP_OCC_LIM.
// The feed's hold: the ring at MP_OCC_LIM, or with the reader in the
// mempool process the ready ring (spv_feed_full).
fn mp_feed_full() -> u64 {
    if mp_out == MpOut.On {
        if mp_ob_n > MP_OB - MP_MAXTX - 16 {
            return 1;
        }
        return 0;
    }
    return mp_occ_full();
}

// mp_out's batch: each line's transaction as its length (u64) then its
// bytes padded to 8, MP_OB bytes at most (mp_feed_full stops the feed
// before a line could overflow it); the mempool process empties it after
// each mp_poll (node/spv.tl spv_feed_drain).
const MP_OB = 4194304;
var mp_ob: [u8; MP_OB];
var mp_ob_n: u64;
@span(p, n) fn mp_ob_put(p: u64, n: u64) -> u64 {
    let b = mp_ob_n;
    if n > MP_MAXTX || b > MP_OB - MP_MAXTX - 16 {
        return 0;                         // never: mp_feed_full left room
    }
    let o = mem_sl(bufaddr(mp_ob), MP_OB, b, MP_MAXTX + 8);
    mem_st64(o, 1, 0, n);
    mem_copy(mem_sl(o, MP_MAXTX + 8, 8, n), p, n);
    mp_ob_n = b + 8 + ((n + 7) & 18446744073709551608);
    return 1;
}

fn mp_occ_full() -> u64 {
    if mp_occ() == 1 && mp_live >= mp_occ_lim {
        return 1;
    }
    return 0;
}

// The table index a key starts its probe at: keyed, so it is not a fixed
// function of the key's bytes.
@keyed(mp_hk) @pre(n >= 1) @total fn mp_home(k: u64, n: u64) -> u64 {
    return nd_khome(mp_hk, k, n);
}

@keyed(mp_hk) fn mp_ix_put(s: u64) -> u64 {
    let hm = mp_home(mp_h64[s], MP_IXN) & (MP_IXN - 1);
    let i = hm;
    let n = 0;
    while n < MP_IXN && mp_ix[i] != 0 fuel MP_IXN {
        n = n + 1;
        i = (i + 1) & (MP_IXN - 1);
    }
    if n == MP_IXN {
        rt_fatal(97);                   // full table: halts where the old probe ran out of fuel
    }
    mp_ix[i] = s + 1;
    mp_ixh[i] = hm;
    return 0;
}

// Removes table cell i, shifting back the cells after it that probed past it.
// (i0 < MP_IXN: mp_ix_del's probe index, so the masks below keep every
// index as it was.)
@keyed(mp_hk) fn mp_ix_hole(i0: u64) -> u64 {
    let i = i0 & (MP_IXN - 1);
    let j = i;
    let n = 0;
    let brk = 0;
    while n < MP_IXN fuel MP_IXN {
        n = n + 1;
        j = ((j & (MP_IXN - 1)) + 1) & (MP_IXN - 1);
        let v = mp_ix[j];
        if v == 0 {
            brk = 1;
            break;
        }
        if v > MP_N {
            rt_fatal(99);                   // a cell holds a slot + 1
            return 0;
        }
        let k = mp_ixh[j] & (MP_IXN - 1);
        // v may move to i when its home is not in (i, j] (cyclically)
        if (i <= j && (k <= i || k > j)) || (i > j && k <= i && k > j) {
            mp_ix[i & (MP_IXN - 1)] = v;
            mp_ixh[i & (MP_IXN - 1)] = k;
            i = j;
        }
    }
    if brk == 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
        return 0;
    }
    mp_ix[i & (MP_IXN - 1)] = 0;
    return 0;
}

@keyed(mp_hk) fn mp_ix_del(s: u64) -> u64 {
    if s >= MP_N {
        rt_fatal(99);
        return 0;
    }
    let i = mp_home(mp_h64[s], MP_IXN) & (MP_IXN - 1);
    let n = 0;
    while n < MP_IXN && mp_ix[i] != 0 fuel MP_IXN {
        n = n + 1;
        if mp_ix[i] == s + 1 {
            mp_ix_hole(i);
            return 0;
        }
        i = (i + 1) & (MP_IXN - 1);
    }
    if n == MP_IXN && mp_ix[i] != 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
    }
    return 0;
}

// The included set: key k (nonzero) present, 1.
@keyed(mp_hk) @halts("unreviewed") fn mp_incx_has(k: u64) -> u64 {
    return mp_incx_has_h(k, mp_home(k, MP_INCXN));
}

// mp_incx_has, mp_incx_put and mp_incx_del with k's home hm given (nd_khome's
// under MP_IXN or MP_INCXN: the masks agree below MP_INCXN).
@keyed(mp_hk) @halts("unreviewed") fn mp_incx_has_h(k: u64, hm: u64) -> u64 {
    let i = hm & (MP_INCXN - 1);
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

@keyed(mp_hk) fn mp_incx_put(k: u64) -> u64 {
    return mp_incx_put_h(k, mp_home(k, MP_INCXN));
}

@keyed(mp_hk) fn mp_incx_put_h(k: u64, hm: u64) -> u64 {
    let i = hm & (MP_INCXN - 1);
    let n = 0;
    while n < MP_INCXN && mp_incx[i] != 0 fuel MP_INCXN {
        n = n + 1;
        if mp_incx[i] == k {
            return 0;
        }
        i = (i + 1) & (MP_INCXN - 1);
    }
    if n == MP_INCXN && mp_incx[i] != 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
        return 0;
    }
    mp_incx[i] = k;
    return 0;
}

// Removes mp_incx cell i0 (< MP_INCXN), shifting back the cells after it
// that probed past it.
@keyed(mp_hk) fn mp_incx_hole(i0: u64) -> u64 {
    let i = i0 & (MP_INCXN - 1);
    let j = i;
    let n = 0;
    let brk = 0;
    while n < MP_INCXN fuel MP_INCXN {
        n = n + 1;
        j = ((j & (MP_INCXN - 1)) + 1) & (MP_INCXN - 1);
        let v = mp_incx[j];
        if v == 0 {
            brk = 1;
            break;
        }
        let h = mp_home(v, MP_INCXN) & (MP_INCXN - 1);
        if (i <= j && (h <= i || h > j)) || (i > j && h <= i && h > j) {
            mp_incx[i & (MP_INCXN - 1)] = v;
            i = j;
        }
    }
    if brk == 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
        return 0;
    }
    mp_incx[i & (MP_INCXN - 1)] = 0;
    return 0;
}

@keyed(mp_hk) fn mp_incx_del(k: u64) -> u64 {
    return mp_incx_del_h(k, mp_home(k, MP_INCXN));
}

@keyed(mp_hk) fn mp_incx_del_h(k: u64, hm: u64) -> u64 {
    let i = hm & (MP_INCXN - 1);
    let n = 0;
    while n < MP_INCXN && mp_incx[i] != 0 fuel MP_INCXN {
        n = n + 1;
        if mp_incx[i] == k {
            return mp_incx_hole(i);
        }
        i = (i + 1) & (MP_INCXN - 1);
    }
    if n == MP_INCXN && mp_incx[i] != 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
    }
    return 0;
}

@once fn mp_init() -> u64 {
    if mp_ready == MpReady.Ready {
        return 0;
    }
    mp_hk = nd_random64();
    mp_h = nd_alloc(MP_N * 32);
    mp_lb = nd_alloc(MP_LB);
    mp_tx = nd_alloc(MP_MAXTX);
    mp_hh = nd_alloc(32);
    // every slot's buffer from one slab, at MP_SLOT bytes (a transfer's
    // ~250 fit), so mp_add allocates only for a larger transaction
    let slab = nd_alloc(MP_N * MP_SLOT);
    mp_slab = slab;
    let s = 0;
    while s < MP_N fuel MP_N {
        mp_raw[s] = wadd(slab, s * MP_SLOT);
        mp_cap[s] = MP_SLOT;
        s = s + 1;
    }
    mp_rb[0] = slab;
    let k = 1;
    while k < MP_RC fuel MP_RC {
        mp_rb[k] = mp_rb_map(MP_N * (512 << k));
        k = k + 1;
    }
    mp_ready = MpReady.Ready;
    return 0;
}

// Class mappings (mp_rb): n private bytes kept on 4 KiB pages (node/hex.tl
// nd_map under nd_shm_sparse), 0 when the mapping fails.
@total @span(return, n) fn mp_rb_map(n: u64) -> u64 {
    nd_shm_sparse = 1;
    let m = nd_map(n, 0);
    nd_shm_sparse = 0;
    return m;
}

// The slot buffers' pages faulted in now (the validator, before its
// clock: node/val_glue.tl), not one first touch at a time as arrivals
// first fill them: the ring cycles through every slot within its first
// MP_N arrivals anyway, so the resident memory is the same. Each page's
// first byte is written back as it is: the mempool source is read before
// this (val_glue's "mempool read", a restart's whole file), so the slots
// may hold entries already, and a 0 stored there cleared the type byte
// of every eighth one (MP_SLOT = 512, eight slots a page), which
// pr_classify then refused (mp_reject).
var mp_slab: u64;
fn mp_touch() -> u64 {
    mp_init();
    let pg = 0;
    while pg < 16384 fuel 16384 {    // MP_N * MP_SLOT / 4096
        let a = mp_raw_of((pg * 4096) / MP_SLOT, MP_SLOT);
        store8(a, load8(a));
        pg = pg + 1;
    }
    return 0;
}

// Opens the source (a 0-terminated path) for non-blocking reads. 1 ok.
@span(path, 4096) fn mp_open(path: u64) -> u64 {
    mp_init();
    let fd = mp_sys_open(path);
    if fd > 0xffffffff {
        return 0;
    }
    mp_fd = fd;
    mp_on = MpWatch.On;
    return 1;
}

@span(path, 4096) fn mp_sys_open(path: u64) -> u64 {
    return syscall6(2, path, 2048, 0, 0, 0, 0);
}

// Watches applied blocks (mp_seen) without a source: drivers that mp_add.
fn mp_enable() -> u64 {
    mp_init();
    mp_on = MpWatch.On;
    return 0;
}

// Slot s's raw transaction (its first n bytes) and its 32-byte hash.
@trusted("mp_raw[s] is 0 or maps mp_cap[s] bytes: every assignment sets both (mp_init: slot s's MP_SLOT bytes of its slab; mp_add: slot s's buffer of mp_cap[s] = 512 << k bytes at mp_rb[k] + s * mp_cap[s], inside class k's MP_N such buffers (class 0 the slab, the others mp_init's mappings); rcw_one: the job's len bytes; node_build's nbk_fill/nbp_fill: an entry's len bytes, checked inside the NBP_SEL-byte selection; the arena never frees); halts unless s < MP_N, mp_raw[s] != 0 and n <= mp_cap[s]") @span(return, n) fn mp_raw_of(s: u64, n: u64) -> u64 {
    if s >= MP_N { rt_fatal(99); return 0; }
    if mp_raw[s] == 0 || n > mp_cap[s] { rt_fatal(99); return 0; }
    return mp_raw[s];
}

@span(return, 32) fn mp_hash_of(s: u64) -> u64 {
    if mp_h == 0 || s >= MP_N { rt_fatal(99); return 0; }
    return mp_h + s * 32;
}

@span(return, 32) fn mp_hhp() -> u64 {
    if mp_hh == 0 { rt_fatal(99); return 0; }
    return mp_hh;
}

@span(return, MP_LB) fn mp_lbp() -> u64 {
    if mp_lb == 0 { rt_fatal(99); return 0; }
    return mp_lb;
}

@span(return, MP_MAXTX) fn mp_txp() -> u64 {
    if mp_tx == 0 { rt_fatal(99); return 0; }
    return mp_tx;
}

// A hash's first 8 bytes (the tables' key).
@span(h32, 8) fn mp_key(h32: u64) -> u64 {
    return load64(h32);
}

// read(2) from the source into mp_lb's bytes [ll, MP_LB).
@halts("unreviewed") fn mp_read_lb(ll: u64) -> u64 {
    if mp_lb == 0 || ll > MP_LB { rt_fatal(99); return 0; }
    return syscall6(0, mp_fd, mp_lb + ll, MP_LB - ll, 0, 0, 0);
}

@total fn mp_slot(q: u64) -> u64 {
    return q & (MP_N - 1);
}

fn mp_drop(s: u64) -> u64 {
    return mp_drop_at(s, MP_IXN);
}

// mp_drop of slot s whose mp_ix cell is i when mp_ix[i] holds it (mp_find_h's
// mp_fi), else found again (i = MP_IXN: not known).
@keyed(mp_hk) fn mp_drop_at(s: u64, i: u64) -> u64 {
    if s >= MP_N {
        rt_fatal(99);
        return 0;
    }
    if mp_st[s] != MpState.Free {
        mp_st[s] = MpState.Free;
        let lv = mp_live;
        if lv == 0 {
            rt_fatal(99);                   // where the old decrement trapped
            return 0;
        }
        mp_live = lv - 1;
        if i < MP_IXN && mp_ix[i] == s + 1 {
            mp_ix_hole(i);
        } else {
            mp_ix_del(s);
        }
        mp_vb_unlink(s);
    }
    let h = mp_head;
    let t = mp_tail;
    let c = 0;
    while c < MP_N && h < t && mp_st[mp_slot(h)] == MpState.Free fuel MP_N {
        c = c + 1;
        h = h + 1;
    }
    mp_head = h;
    if c == MP_N && h < t && mp_st[mp_slot(h)] == MpState.Free {
        rt_fatal(97);                       // where the old loop ran out of fuel
    }
    return 0;
}

// The ring's positions are full (mp_tail - mp_head == MP_N) and its oldest
// entry is young: while live entries are fewer than MP_N (the rest are
// holes behind it), the oldest live entry moves to the tail. Position
// mp_tail is the same slot as mp_head (mod MP_N), so the move is the two
// counters' step: nothing is copied, its slot, hash index, classification
// and lane stay (propose.tl pr_seq reads its position from the slot), and
// mp_head then steps past the holes behind it. Up to MP_CMP_MAX moves; 1
// when a position is free after.
fn mp_compact() -> u64 {
    if mp_cmp_on == MpCmp.Unread {
        mp_cmp_on = MpCmp.Off;
        if mp_env_flag(bufaddr(mp_cmp_k), 14) != 0 {
            mp_cmp_on = MpCmp.On;
        }
    }
    let k = 0;
    while k < MP_CMP_MAX && mp_cmp_on == MpCmp.On fuel MP_CMP_MAX {
        let hd = mp_head;
        let tl = mp_tail;
        if hd > tl || tl >= MP_NONE - 1 {
            rt_fatal(99);
            return 0;
        }
        if tl - hd < MP_N {
            return 1;
        }
        if mp_live >= MP_N || mp_st[mp_slot(hd)] == MpState.Free {
            return 0;                       // no hole to reclaim (mp_drop leaves a live head)
        }
        let t1 = wadd(tl, 1);
        mp_tail = t1;
        let h = wadd(hd, 1);
        let c = 0;
        while c < MP_N && h < t1 && mp_st[mp_slot(h)] == MpState.Free fuel MP_N {
            c = c + 1;
            h = wadd(h, 1);
        }
        mp_head = h;
        mp_n_compact = wadd(mp_n_compact, 1);
        k = k + 1;
    }
    let h2 = mp_head;
    let t2 = mp_tail;
    if h2 <= t2 && t2 - h2 < MP_N {
        return 1;
    }
    return 0;
}

// mp_find with h32's home hm given (nd_khome's under MP_IXN: mp_seen_n's
// lookahead); the cell it was found at in mp_fi.
var mp_fi: u64;
@keyed(mp_hk) @span(h32, 32) fn mp_find_h(h32: u64, hm: u64) -> u64 {
    let k = mp_key(h32);
    let i = hm & (MP_IXN - 1);
    let n = 0;
    while n < MP_IXN && mp_ix[i] != 0 fuel MP_IXN {
        n = n + 1;
        let v = mp_ix[i];
        if v == 0 || v > MP_N {
            rt_fatal(99);                   // a cell holds a slot + 1
            return MP_NONE;
        }
        let s = v - 1;
        if mp_h64[s] == k && mem_eq(mp_hash_of(s), h32, 32) == 1 {
            mp_fi = i;
            return s;
        }
        i = (i + 1) & (MP_IXN - 1);
    }
    if n == MP_IXN && mp_ix[i] != 0 {
        rt_fatal(97);                       // full table: where the old loop ran out of fuel
    }
    return MP_NONE;
}

// The live entry with hash h32, or MP_NONE.
@keyed(mp_hk) @span(h32, 32) fn mp_find(h32: u64) -> u64 {
    return mp_find_h(h32, mp_home(mp_key(h32), MP_IXN));
}

// The one live entry whose hash begins with the 8 bytes k (mp_h64, as
// mp_key reads them), or MP_NONE when none does and MP_NONE - 1 when two or
// more do (block parts' short ids: node/val_glue.tl vgb_bp2_txs).
@keyed(mp_hk) fn mp_find64(k: u64) -> u64 {
    let i = mp_home(k, MP_IXN) & (MP_IXN - 1);
    let n = 0;
    let r = MP_NONE;
    while n < MP_IXN && mp_ix[i] != 0 fuel MP_IXN {
        n = n + 1;
        let v = mp_ix[i];
        if v == 0 || v > MP_N {
            return MP_NONE;                 // a cell holds a slot + 1 (mp_find halts on one)
        }
        let s = v - 1;
        if mp_h64[s] == k {
            if r != MP_NONE {
                return MP_NONE - 1;
            }
            r = s;
        }
        i = (i + 1) & (MP_IXN - 1);
    }
    return r;
}

@total @span(h32, 8) fn mp_was_included(h32: u64) -> u64 {
    let k = mp_key(h32);
    if k == 0 {
        return 0;
    }
    return mp_incx_has(k);
}

// Forgets that the transaction with hash h32 was included (drivers: one
// included longer ago than the last MP_INC).
@span(h32, 32) fn mp_unseen(h32: u64) -> u64 {
    let k = mp_key(h32);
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

// MpIn: mp_add's verdict that the bytes went into the pool (1), which only
// mp_add makes (115 elsewhere); 0 is refused.
sealed MpIn = mp_add;

// Adds n raw bytes at p. 1 added, 0 refused (counted).
@run(report) fn mp_add(p: u64, n: u64) -> MpIn {
    mp_init();
    let hh = mp_hhp();
    if n == 0 || n > MP_MAXTX {
        mp_n_bad = wadd(mp_n_bad, 1);
        return 0;
    }
    // the smallest class that holds n (mp_rb; MP_MAXTX is the last's)
    let rk = 0;
    while rk < MP_RCL fuel MP_RCL {
        if (512 << rk) >= n {
            break;
        }
        rk = rk + 1;
    }
    let rc = 512 << rk;
    if rc < n || mp_rb[rk] == 0 {
        mp_n_bad = wadd(mp_n_bad, 1);       // never: mp_init maps every class
        return 0;
    }
    // the hash the caller has already (node/spv.tl spv_pump)
    if mp_hh_pre != 0 {
        mem_copy(hh, mp_hh_pre, 32);
    } else {
        keccak256(p, n, hh);
    }
    if mp_was_included(hh) == 1 {
        mp_n_inc = wadd(mp_n_inc, 1);
        return 0;
    }
    if mp_find(hh) != MP_NONE {
        mp_n_dup = wadd(mp_n_dup, 1);
        return 0;
    }
    let hd = mp_head;
    let tl = mp_tail;
    if hd > tl {
        rt_fatal(99);                       // where the old subtraction trapped
        return 0;
    }
    if tl - hd == MP_N {
        // The ring's positions are full (holes included). Its oldest entry
        // older than MP_HOLD_MS is a straggler (a nonce gap that never
        // filled, with the holes of everything included after it) and
        // makes room. A younger one is a backlog's: the oldest entries are
        // their senders' next nonces, and dropping them stranded every
        // later nonce of those senders (347,093 dropped at 5,000-7,000
        // tx/s on the box), so the newcomer is refused instead and the
        // nonce chains already held stay whole.
        let h0 = mp_slot(hd);
        if mp_st[h0] != MpState.Free {
            let t0 = mp_t[h0];
            let lim = MP_NONE - MP_HOLD_MS;
            if t0 > lim {
                rt_fatal(99);               // where the old sum trapped
                return 0;
            }
            if mp_now <= t0 + MP_HOLD_MS && mp_compact() == 0 {
                mp_n_refuse = wadd(mp_n_refuse, 1);
                return 0;
            }
        }
        if wsub(mp_tail, mp_head) == MP_N {
            mp_n_full = wadd(mp_n_full, 1);
            mp_drop(h0);
        }
    }
    let t1 = mp_tail;
    if t1 >= MP_NONE {
        rt_fatal(99);                       // where the old increment trapped
        return 0;
    }
    let s = mp_slot(t1);
    mp_tail = t1 + 1;
    if mp_raw[s] == 0 || mp_cap[s] < n {
        mp_raw[s] = wadd(mp_rb[rk], wmul(s, rc));   // s < MP_N, rc <= MP_MAXTX: inside the class's buffers
        mp_cap[s] = rc;
    }
    mem_copy(mp_raw[s], p, n);
    mp_len[s] = n;
    mp_st[s] = MpState.New;
    mp_strk[s] = 0;
    mp_t[s] = mp_now;
    mp_h64[s] = load64(hh);
    mem_copy(mp_hash_of(s), hh, 32);
    mp_ix_put(s);
    mp_vb_link(s, mp_vb_of(mp_raw_of(s, n), n));
    let lv = mp_live;
    if lv >= MP_NONE {
        rt_fatal(99);                       // where the old increment trapped
        return 0;
    }
    mp_live = lv + 1;
    mp_n_in = wadd(mp_n_in, 1);
    if mp_tr != 0 {
        mp_tr_tx('A', hh);
    }
    return 1;
}

// The mempool's world seam (tl0c/det.tl): its feed, the trace clock and the
// sender cache's environment switch.
world mempool_os { disk: mp_sys_open, mp_read_lb; clock: mp_tr_us; env: sc_sys_open, sc_sys_read, sc_sys_close; }

// clock_gettime(2) CLOCK_REALTIME into the 16-byte global mp_trts, in
// microseconds (checked: tl0c/safety.tl sf_sys_ok).
@total fn mp_tr_us() -> u64 {
    syscall6(228, 0, bufaddr(mp_trts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(mp_trts)), 1000000), load64(bufaddr(mp_trts) + 8) / 1000);
}

fn mp_tr_tx(tag: u64, h32: u64) -> u64 {
    let t = mp_tr;
    if t > 63 {
        exit(72);
    }
    if (load8(h32) & ((1 << t) - 1)) != 0 {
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


// One input line (without its newline), mp_lb's bytes [a, b): "T <hex>"
// or "<hex>".
fn mp_line(a: u64, b: u64) -> u64 {
    let p = mp_lbp();
    if b > MP_LB {
        rt_fatal(99);
        return 0;
    }
    if a > b {
        rt_fatal(99);
        return 0;
    }
    let i = a;
    if a < b && load8(p + a) == 'T' {
        i = a + 1;
    }
    let c = 0;
    while c < 16 && i < b fuel 16 {
        let ch = load8(p + i);
        if ch != ' ' && ch != '\r' {
            break;
        }
        c = c + 1;
        i = i + 1;
    }
    if c == 16 && i < b {
        let ch = load8(p + i);
        if ch == ' ' || ch == '\r' {
            rt_fatal(97);                   // where the old loop ran out of fuel
            return 0;
        }
    }
    if i > b {
        rt_fatal(99);
        return 0;
    }
    let e = b;
    let c2 = 0;
    while c2 < 16 && e > i fuel 16 {
        let e1 = e - 1;
        if e1 >= b {
            rt_fatal(99);
            return 0;
        }
        let ch = load8(p + e1);
        if ch != ' ' && ch != '\r' {
            break;
        }
        c2 = c2 + 1;
        e = e1;
    }
    if e > b {
        rt_fatal(99);
        return 0;
    }
    if c2 == 16 && e > i {
        let ch = load8(p + (e - 1));
        if ch == ' ' || ch == '\r' {
            rt_fatal(97);                   // where the old loop ran out of fuel
            return 0;
        }
    }
    if i >= e {
        return 0;                 // blank line
    }
    let i1 = i + 1;
    if i1 < e && load8(p + i) == '0' && load8(p + i1) == 'x' {
        i = i + 2;
    }
    if i > e {
        rt_fatal(99);
        return 0;
    }
    let d = e - i;
    if d % 2 != 0 || d / 2 > MP_MAXTX {
        mp_n_bad = wadd(mp_n_bad, 1);
        return 0;
    }
    let tx = mp_txp();
    let m = 0;
    while i < e fuel MP_LB {
        let j = i + 1;
        if j >= e {
            rt_fatal(99);                   // d is even
            return 0;
        }
        if m >= MP_MAXTX {
            rt_fatal(99);                   // d / 2 <= MP_MAXTX
            return 0;
        }
        let h = hex_val(load8(p + i));
        let l = hex_val(load8(p + j));
        if h > 15 || l > 15 {
            mp_n_bad = wadd(mp_n_bad, 1);
            return 0;
        }
        store8(tx + m, h * 16 + l);
        m = m + 1;
        i = i + 2;
    }
    if mp_out == MpOut.On {
        return mp_ob_put(tx, m);
    }
    return mp_add(tx, m);
}

// Drops entries past MP_TTL_MS (now: ms). Entries arrive in time order,
// so only the oldest live ones can be past it. Then those past their
// valid_before (mp_vb_expire).
fn mp_expire(now: u64) -> u64 {
    mp_now = now;
    mp_vb_expire(now);
    let c = 0;
    let brk = 0;
    while c < MP_N && mp_head < mp_tail fuel MP_N {
        c = c + 1;
        let hd = mp_head;
        let s = mp_slot(hd);
        if mp_st[s] == MpState.Free {
            if hd >= MP_NONE {
                rt_fatal(99);               // hd < mp_tail
                return 0;
            }
            mp_head = hd + 1;
            continue;
        }
        let t0 = mp_t[s];
        let lim = MP_NONE - MP_TTL_MS;
        if t0 > lim {
            rt_fatal(99);                   // where the old sum trapped
            return 0;
        }
        if now <= t0 + MP_TTL_MS {
            brk = 1;
            break;
        }
        mp_n_old = wadd(mp_n_old, 1);
        mp_drop(s);               // advances mp_head past free slots
    }
    if brk == 0 && c == MP_N && mp_head < mp_tail {
        rt_fatal(97);                       // where the old loop ran out of fuel
    }
    return 0;
}

// ---- valid_before ----
// A Tempo transaction (0x76) whose valid_before (seconds) has passed can
// never be included again, but the ring dropped one only at MP_TTL_MS
// (and mp_expire runs only with a feed open), or when a build's selection
// reached it (propose.tl pr_try). Under overload the backlog filled with
// expired ones, which still counted in the RPC hold's waiting count
// (vr_hold.tl: mp_live less the unfinalized blocks' transactions and the
// build's), so the hold stopped every send while each block struck and
// executed them again. The field is read at mp_add (mp_vb_of: nine RLP
// headers, a 0x76 transaction only), not at classification: a validator
// proposing through xe's pipeline classifies no entry ahead of a build
// (propose.tl pr_cls_skip), and a backlog's tail is never classified.
//
// Entries are not ordered by valid_before, so they hang on a wheel of
// MP_VBW one-second buckets, doubly linked through mp_vbn / mp_vbp so that
// mp_drop unlinks one in O(1) whatever drops it (a free slot is never on
// the wheel). An entry's bucket is its valid_before mod MP_VBW, clamped to
// the seconds not walked yet (mp_vbs .. mp_vbs + MP_VBW - 1). mp_vb_expire
// walks the buckets of the seconds from mp_vbs to now: an entry at or past
// its valid_before is dropped (mp_drop: the hash index, mp_live and the
// head as for any drop), a later one (clamped, or a lap ahead) moves to
// the bucket of min(valid_before, the walked second + MP_VBW - 1), past
// now unless now is that second. Cost per call, bounded whatever the pool
// holds: one bucket per second elapsed since the last call, at most MP_VBW
// (a jump of the clock walks each bucket once), and at most MP_VB_MAX
// entries visited, the rest left to the next call (mp_vbs stays at the
// unfinished second); a second call in the same second is one compare.
//
// An entry an unfinalized block holds (pr_held.tl) is dropped at its
// valid_before as mp_expire drops one at MP_TTL_MS and pr_try at its
// valid_before: that block's finalization (mp_seen) finds it gone, as
// after either of those, and no later block can include it. Until then
// the hold's bw counts it once less (its block's count still has it).
const MP_VBW = 512;               // buckets (seconds, a power of two): past the 300 s window
const MP_VB_MAX = 4096;           // entries one mp_vb_expire visits
var mp_vb: [u64; MP_N];           // slot's valid_before (s), 0 none
var mp_vbk: [u64; MP_N];          // its bucket + 1 while on the wheel, 0 off it
var mp_vbn: [u64; MP_N];          // the next slot + 1 in its bucket, 0 none
var mp_vbp: [u64; MP_N];          // the previous slot + 1, 0 the bucket's first
var mp_vbh: [u64; MP_VBW];        // a bucket's first slot + 1, 0 empty
var mp_vbs: u64;                  // the next second to walk (0: none walked yet)

// A 0x76 transaction's valid_before (seconds) from its EIP-2718 bytes: its
// list's field 8 (node/tempo.tl S_TEMPO); 0 for none, another type, or
// bytes that do not parse (then MP_TTL_MS and the build drop it as before).
@span(p, n) fn mp_vb_of(p: u64, n: u64) -> u64 {
    if n < 2 || load8(p) != 0x76 {
        return 0;
    }
    let e0 = wadd(p, n);
    if rlp_list(p + 1, e0) != 0 {
        return 0;
    }
    let o = rd_off;
    let e = rd_end;
    let i = 0;
    while i < 8 fuel 8 {
        if rlp_hdr(o, e) != 0 {
            return 0;
        }
        o = rd_end;
        i = i + 1;
    }
    if rlp_u64(o, e) != 0 {
        return 0;
    }
    return rd_val;
}

// Slot s (live) with valid_before vb onto the wheel (none for 0): its
// bucket's first. The guards below never fire (a free slot is off the
// wheel: mp_drop) and halt nothing: a bad link only leaves an entry to
// MP_TTL_MS and the build, as before this wheel.
fn mp_vb_link(s: u64, vb: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    if mp_vbk[s] != 0 {
        mp_vb_unlink(s);
    }
    mp_vb[s] = vb;
    if vb == 0 {
        return 0;
    }
    let lo = mp_vbs;
    let hi = wadd(lo, MP_VBW - 1);
    let k = vb;
    if k < lo {
        k = lo;
    }
    if k > hi {
        k = hi;
    }
    let b = k & (MP_VBW - 1);
    let f = mp_vbh[b];
    if f > MP_N {
        return 0;
    }
    mp_vbn[s] = f;
    mp_vbp[s] = 0;
    if f != 0 {
        mp_vbp[f - 1] = s + 1;
    }
    mp_vbh[b] = s + 1;
    mp_vbk[s] = b + 1;
    return 0;
}

// Slot s off the wheel (mp_drop's, for any drop), if it is on it.
fn mp_vb_unlink(s: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    let k = mp_vbk[s];
    if k == 0 {
        return 0;
    }
    let nx = mp_vbn[s];
    let pv = mp_vbp[s];
    if k > MP_VBW || nx > MP_N || pv > MP_N {
        return 0;                           // never: links hold a slot + 1, a bucket + 1
    }
    if pv == 0 {
        mp_vbh[k - 1] = nx;
    } else {
        mp_vbn[pv - 1] = nx;
    }
    if nx != 0 {
        mp_vbp[nx - 1] = pv;
    }
    mp_vbk[s] = 0;
    mp_vbn[s] = 0;
    mp_vbp[s] = 0;
    mp_vb[s] = 0;
    return 0;
}

// Drops the entries whose valid_before is at or before now (ms): the wheel's
// buckets of the seconds since the last call (see above for the bound).
fn mp_vb_expire(now: u64) -> u64 {
    let ns = now / 1000;
    let c = mp_vbs;
    if c > ns {
        return 0;                           // this second walked (or the clock went back)
    }
    if ns - c >= MP_VBW {
        c = wsub(ns, MP_VBW - 1);           // a jump: each bucket once (ns >= MP_VBW)
    }
    let v = 0;
    let k = 0;
    while c <= ns && k < MP_VBW fuel MP_VBW {
        k = k + 1;
        mp_vbs = c;                         // mp_vb_link's lowest second
        let b = c & (MP_VBW - 1);
        while v < MP_VB_MAX && mp_vbh[b] != 0 fuel MP_VB_MAX {
            v = v + 1;
            let f = mp_vbh[b];
            if f == 0 || f > MP_N {
                return 0;                   // never: the loop's test, a slot + 1
            }
            let s = f - 1;
            let vb = mp_vb[s];
            if mp_st[s] == MpState.Free {
                mp_vb_unlink(s);            // never: a free slot is off the wheel (mp_drop)
            } else if vb <= ns {
                mp_n_vb = wadd(mp_n_vb, 1);
                mp_drop(s);                 // unlinks it
            } else {
                mp_vb_unlink(s);
                mp_vb_link(s, vb);          // a later bucket than b
            }
        }
        if mp_vbh[b] != 0 {
            return 0;                       // MP_VB_MAX visited: second c again next call
        }
        c = c + 1;
    }
    mp_vbs = c;
    return 0;
}

// Moves the line buffer's bytes [st, ll) to its front; returns their count.
fn mp_lb_keep(st: u64, ll: u64) -> u64 {
    let lb = mp_lbp();
    if ll > MP_LB || st > ll {
        rt_fatal(99);               // st <= ll <= MP_LB
        return 0;
    }
    let rest = ll - st;
    if st > 0 {
        let k = 0;
        while k < rest fuel MP_LB {
            let q = st + k;
            if q >= MP_LB {
                rt_fatal(99);       // st + rest = ll <= MP_LB
                return 0;
            }
            store8(lb + k, load8(lb + q));
            k = k + 1;
        }
    }
    return rest;
}

// Reads what the source has (never blocks), at most MP_PQ steps a call: a
// step takes one whole line from the buffer or reads more. What is left
// (lines already read, the rest in the descriptor) waits for the next call,
// so one turn's work is a constant (@tick: the line handler's bound,
// mp_line, times MP_PQ). Returns the entries added. The clock moves
// without a source too: gossip, devp2p and RPC entries take their arrival
// time from it (mp_t).
const MP_PQ = 65536;
@insns(500000000000000000) @tick(500000000000000000) fn mp_poll(now: u64) -> u64 {
    mp_now = now;
    // with no feed too (the RPC-fed validator's case: mp_fd 0), so the
    // TTL and valid_before (mp_expire runs mp_vb_expire) run there:
    // before, the return below came first and an entry no block took
    // lived until the ring needed its position
    mp_expire(now);
    if mp_fd == 0 || mp_rd_off == MpRd.Off {
        return 0;
    }
    let lb = mp_lbp();
    let added = 0;
    let ll = mp_ll;                 // bytes in the buffer
    let st = 0;                     // the first one not taken
    let sc = 0;                     // [st, sc) has no newline
    let it = 0;
    while it < MP_PQ fuel MP_PQ {
        it = it + 1;
        if ll > MP_LB || st > ll {
            rt_fatal(99);           // st <= ll <= MP_LB
            return 0;
        }
        let i = st;
        if sc > st && sc <= ll {
            i = sc;
        }
        while i < ll fuel MP_LB {
            if load8(lb + i) == '\n' {
                break;
            }
            i = i + 1;
        }
        if i < ll {
            if mp_skip == MpSkip.Keep && mp_feed_full() == 1 {
                mp_n_occ = wadd(mp_n_occ, 1);
                break;                      // the ring at MP_OCC_LIM: this line and the rest wait
            }
            if mp_skip == MpSkip.Keep {
                added = wadd(added, mp_line(st, i));
            }
            mp_skip = MpSkip.Keep;
            st = i + 1;
            sc = st;
            continue;
        }
        // no whole line: keep the partial last one at the front, then read
        if st == 0 && ll == MP_LB {
            mp_skip = MpSkip.Drop;            // overlong: drop it up to its newline
            mp_n_bad = wadd(mp_n_bad, 1);
            ll = 0;
        } else {
            ll = mp_lb_keep(st, ll);
        }
        st = 0;
        sc = ll;
        let r = mp_read_lb(ll);
        if r == 0 || r > MP_LB - ll {
            break;                  // nothing now (EOF of a file, EAGAIN) or an error
        }
        ll = ll + r;
    }
    // the steps ran out with lines left: they wait at the front
    mp_ll = mp_lb_keep(st, ll);
    mp_expire(now);                 // again: the entries the feed just added
    return added;
}

// The hashes of the transactions of the decoded block in pool slot blk,
// into mp_hx's current slot (mp_hxp(k): transaction k's); their count. Up
// to MP_HXB at a time, keccak256_many hashes their EIP-2718 bytes together
// (eight at once on AVX-512): the bytes each came as (codec.tl
// dec_tx_raw), else its encoding in enc's buffer. Kept for the block
// mp_hx_for named: the same block's next mp_txh hashes nothing, so a
// block's verification (voter.tl vt_mempool_hints) and its finalization
// (mp_seen) hash its transactions once between them.
//
// mp_hx is a ring of MP_HXR slots keyed by block digest, so the hashes kept
// for a block (its verification's, or its seal's: node/pr_hx.tl
// pr_hx_seal, xe/xe_pipe.tl xe_seal_keep, node/pipe.tl pp_hx_arm) survive
// the next blocks' until its finalization takes them (mp_seen_kept, which
// frees the slot): a proposer that seals block N+1 before N finalizes no
// longer loses N's hashes, and N's finalization no longer decodes the
// block and hashes every transaction again. A writer takes a free slot
// (mp_hx_open), else the oldest; mp_hxp reads the current slot (the last
// opened or found).
const MP_HXN = 65536;             // node/import.tl's IMP_MAX_TX: a larger block halts (97)
const MP_HXB = 256;               // a keccak256_many batch
const MP_HXBYTES = 2097152;       // MP_HXN * 32: a slot
const MP_HXR = 8;                 // slots
const MP_HXALL = 16777216;        // MP_HXR * MP_HXBYTES
var mp_hx: [u8; MP_HXALL];
var mp_hx_c: u64;                 // the current slot (below MP_HXR)
var mp_hx_next: u64;              // the next slot to take when none is free
var mp_hx_n: [u64; 8];            // hashes in slot i
// Held: mp_hx holds block mp_hx_d's transaction hashes; Stale: it does not.
machine MpHx {
    Stale, Held;
    Stale -> Held;
    Held -> Held;
    * -> Stale;
}
var mp_hx_ok: [MpHx; 8];           // 1: slot i holds block mp_hx_d[i]'s
var mp_hx_d: [u8; 256];           // MP_HXR * 32
var mp_hx_key: [u8; 32];          // the block the next mp_txh is for, when mp_hx_kon
// On: mp_hx_key names the block the next mp_txh is for (mp_hx_for).
machine MpHxKon {
    Off, On;
    Off -> On;
    On -> On;
    * -> Off;
}
var mp_hx_kon: MpHxKon;
var mp_hx_src: [u8; 2048];       // MP_HXB words each: keccak256_many's arrays
var mp_hx_len: [u8; 2048];
var mp_hx_dst: [u8; 2048];
var mp_n_hxhit: u64;              // mp_txh calls that found their block's hashes kept
// Pooled marks (xe/xe_pipe.tl xe_seal_keep over admission): when
// mp_hx_pon[i] is 1, bit k of slot i's 1024 words in mp_hx_pm is set for
// transaction k when it came from this process's mempool, and finalization
// (mp_seen_n) takes only those out of it; the others never entered it.
var mp_hx_pm: [u64; 8192];        // MP_HXR * MP_HXN / 64
// Whether slot i's mempool marks (mp_hx_pm) are set.
enum MpPon {
    Off,
    On,
}
var mp_hx_pon: [MpPon; 8];
var mp_n_hxskip: u64;             // kept hashes finalization left alone (not pooled)

// The next mp_txh is for the block with hash d32 (its hashes are kept for it).
@span(d32, 32) fn mp_hx_for(d32: u64) -> u64 {
    mem_copy(bufaddr(mp_hx_key), d32, 32);
    mp_hx_kon = MpHxKon.On;
    return 0;
}

// Transaction k's hash in mp_hx's current slot.
@span(return, 32) @pre(k < MP_HXN) fn mp_hxp(k: u64) -> u64 {
    return mem_sl(bufaddr(mp_hx), MP_HXALL, (mp_hx_c & 7) * MP_HXBYTES + 32 * k, 32);
}

// The current slot's first b bytes (b <= MP_HXBYTES), to write.
@span(return, b) @pre(b <= MP_HXBYTES) fn mp_hxw(b: u64) -> u64 {
    return mem_sl(bufaddr(mp_hx), MP_HXALL, (mp_hx_c & 7) * MP_HXBYTES, b);
}

// The slot keeping block d32's hashes, else MP_HXR.
@span(d32, 32) fn mp_hx_find(d32: u64) -> u64 {
    let i = 0;
    while i < MP_HXR fuel MP_HXR {
        if mp_hx_ok[i] == MpHx.Held && mem_eq(mem_sl(bufaddr(mp_hx_d), 256, 32 * i, 32), d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return MP_HXR;
}

// 1 (and the slot current) when block d32's hashes are kept.
@span(d32, 32) fn mp_hx_use(d32: u64) -> u64 {
    let i = mp_hx_find(d32);
    if i >= MP_HXR {
        return 0;
    }
    mp_hx_c = i;
    return 1;
}

// A slot to write a block's hashes into, made current and not yet keyed:
// a free one, else the oldest taken.
fn mp_hx_open() -> u64 {
    let i = 0;
    let s = mp_hx_next & 7;
    while i < MP_HXR fuel MP_HXR {
        let t = (mp_hx_next + i) & 7;
        if mp_hx_ok[t] == MpHx.Stale {
            s = t;
            break;
        }
        i = i + 1;
    }
    mp_hx_ok[s] = MpHx.Stale;
    mp_hx_n[s] = 0;
    mp_hx_pon[s] = MpPon.Off;
    mp_hx_c = s;
    mp_hx_next = (s + 1) & 7;
    return s;
}

// The current slot's transactions 0..n-1 marked pooled (p = 1) or not, by
// whole words: mp_hx_pmark sets the pooled ones' bits after.
fn mp_hx_pclear(n: u64) -> u64 {
    let c = mp_hx_c & 7;
    let w = 0;
    while w < 1024 && w * 64 < n fuel 1024 {
        mp_hx_pm[(c * 1024 + w) & 8191] = 0;
        w = w + 1;
    }
    mp_hx_pon[c] = MpPon.On;
    return 0;
}

// Transaction k of the current slot came from this process's mempool.
@pre(k < MP_HXN) fn mp_hx_pmark(k: u64) -> u64 {
    let i = (mp_hx_c & 7) * 1024 + k / 64;
    mp_hx_pm[i & 8191] = mp_hx_pm[i & 8191] | (1 << (k % 64));
    return 0;
}

// 1 when finalization takes transaction k of the current slot out of the
// mempool: every one unless the slot's seal marked which were pooled.
@pre(k < MP_HXN) fn mp_hx_pooled(k: u64) -> u64 {
    let c = mp_hx_c & 7;
    if mp_hx_pon[c] == MpPon.Off {
        return 1;
    }
    return (mp_hx_pm[(c * 1024 + k / 64) & 8191] >> (k % 64)) & 1;
}

// Block d32's kept hashes are no longer wanted (its finalization and the
// JSON-RPC's store, node/val_rpc.tl rs_hx_has, took them): its slot is
// free again.
@span(d32, 32) fn mp_hx_free(d32: u64) -> u64 {
    let i = mp_hx_find(d32);
    if i < MP_HXR {
        mp_hx_ok[i] = MpHx.Stale;
    }
    return 0;
}

// Transaction k's hash in slot i (mp_hx_find's).
@span(return, 32) @pre(k < MP_HXN) fn mp_hxsp(i: u64, k: u64) -> u64 {
    return mem_sl(bufaddr(mp_hx), MP_HXALL, (i & 7) * MP_HXBYTES + 32 * k, 32);
}

// Slot i's first b bytes (b <= MP_HXBYTES), to copy out.
@span(return, b) @pre(b <= MP_HXBYTES) fn mp_hxs_sl(i: u64, b: u64) -> u64 {
    return mem_sl(bufaddr(mp_hx), MP_HXALL, (i & 7) * MP_HXBYTES, b);
}

// The current slot holds n hashes, kept for block d32 (another slot
// keeping d32 is freed).
@span(d32, 32) fn mp_hx_close(d32: u64, n: u64) -> u64 {
    let c = mp_hx_c & 7;
    let o = mp_hx_find(d32);
    if o < MP_HXR && o != c {
        mp_hx_ok[o] = MpHx.Stale;
    }
    mp_hx_n[c] = n;
    mem_copy(mem_sl(bufaddr(mp_hx_d), 256, 32 * c, 32), d32, 32);
    mp_hx_ok[c] = MpHx.Held;
    return 0;
}

// The current slot keyed to the block with hash d32's n transaction
// hashes, as a mp_txh for it would leave it, once the caller opened it
// (mp_hx_open) and copied them in (node/voter.tl vt_vs_hx_use: the bank
// its arrival hashed them into).
@span(d32, 32) @pre(n <= MP_HXN) fn mp_hx_set(d32: u64, n: u64) -> u64 {
    mp_hx_close(d32, n);
    mp_hx_kon = MpHxKon.Off;
    return 0;
}

// keccak256_many over the first m entries of mp_hx_src / mp_hx_len /
// mp_hx_dst (mp_txh fills them).
@pre(m <= MP_HXB) fn mp_hx_hash(m: u64) -> u64 {
    if m > 0 {
        keccak256_many(m, bufaddr(mp_hx_src), bufaddr(mp_hx_len), bufaddr(mp_hx_dst));
    }
    return 0;
}

@grant(decode) fn mp_txh(blk: u64) -> u64 {
    // fld(blk, B_TXS), with its traps as halts
    if blk >= POOL {
        rt_fatal(99);
        return 0;
    }
    let b0 = pv[blk];
    let txs = wadd(b0, B_TXS);
    if txs < b0 || txs >= POOL {
        rt_fatal(99);
        return 0;
    }
    let n = pl[txs];
    let base = pv[txs];
    if n > MP_HXN {
        rt_fatal(97);                       // where the old loop ran out of fuel
        return 0;
    }
    let key = mp_hx_kon;
    mp_hx_kon = MpHxKon.Off;
    if key == MpHxKon.On {
        let f = mp_hx_find(bufaddr(mp_hx_key));
        if f < MP_HXR && mp_hx_n[f] == n {
            mp_hx_c = f;
            mp_n_hxhit = wadd(mp_n_hxhit, 1);
            return n;
        }
    }
    mp_hx_open();
    let nb = (n + MP_HXB - 1) / MP_HXB;
    let bi = 0;
    while bi < nb && bi < MP_HXN / MP_HXB fuel 256 {
        let k = bi * MP_HXB;
        enc_init();
        let m = 0;                          // encodings waiting for keccak256_many
        let j = 0;
        while j < MP_HXB && k + j < n fuel MP_HXB {
            if wp >= ENC_CAP / 2 {
                // the buffer is half full: hash what it holds and start
                // it again (a transaction is at most MP_MAXTX bytes)
                mp_hx_hash(m);
                m = 0;
                enc_init();
            }
            if m >= MP_HXB || k + j >= MP_HXN {
                rt_fatal(99);               // m <= j < MP_HXB and k + j < n <= MP_HXN
                return 0;
            }
            let q = wadd(base, k + j);
            if q < base {
                rt_fatal(99);               // where the old sum trapped
                return 0;
            }
            let r = dec_tx_raw(q);          // the bytes it came as, else its encoding
            if r < POOL {
                let rn = pool_l(r);
                mem_st64(bufaddr(mp_hx_src), MP_HXB, m, pool_span(r, rn));
                mem_st64(bufaddr(mp_hx_len), MP_HXB, m, rn);
            } else {
                let o = wp;
                if pool_k(q) == FieldKind.TxL {
                    enc_txl(q);             // kept as its bytes (codec.tl dec_lazy): those
                } else {
                    enc_tx_2718(q);
                }
                if wp < o {
                    rt_fatal(99);           // the writers only append
                    return 0;
                }
                mem_st64(bufaddr(mp_hx_src), MP_HXB, m, wb + o);
                mem_st64(bufaddr(mp_hx_len), MP_HXB, m, wp - o);
            }
            mem_st64(bufaddr(mp_hx_dst), MP_HXB, m, mp_hxp(k + j));
            m = m + 1;
            j = j + 1;
        }
        mp_hx_hash(m);
        bi = bi + 1;
    }
    mp_hx_n[mp_hx_c & 7] = n;
    if key == MpHxKon.On {
        mp_hx_close(bufaddr(mp_hx_key), n);
    }
    return n;
}

// The transactions of the decoded block in pool slot blk were included:
// drop them and remember their hashes.
@effect(final) fn mp_seen(blk: u64) -> u64 {
    if mp_on == MpWatch.Off {
        return 0;
    }
    return mp_seen_n(mp_txh(blk));
}

// mp_seen for the block mp_hx_for named, without decoding it, when mp_hx
// still holds its hashes (its verification's, voter.tl vt_mempool_hints):
// 1 done, 0 not kept (the caller decodes it and calls mp_seen, which keys
// its hashes to that block as mp_hx_for asked).
@effect(final) fn mp_seen_kept() -> u64 {
    if mp_on == MpWatch.Off {
        mp_hx_kon = MpHxKon.Off;
        return 1;
    }
    if mp_hx_kon == MpHxKon.Off || mp_hx_use(bufaddr(mp_hx_key)) == 0 {
        return 0;
    }
    mp_hx_kon = MpHxKon.Off;
    mp_n_hxhit = wadd(mp_n_hxhit, 1);
    return mp_seen_n(mp_hx_n[mp_hx_c & 7]);
}

// The first n hashes of mp_hx were included.
// Hashes are taken MP_PFD ahead: each one's home (one SipHash for both
// tables, kept in mp_pfk) and its tables' cells prefetched, and MP_PFD2
// ahead the slot its live cell names (its mp_h64 key and hash), so the
// lookups below find their lines in cache instead of a miss each (9.6% of
// the xe leader's samples were these lookups).
const MP_PFD = 12;
const MP_PFD2 = 4;
var mp_pfk: [u64; 16];            // position k's home (k & 15), from mp_seen_pf
var mp_pfv: [u64; 16];            // its mp_ix cell, read ahead (the load is the prefetch)
var mp_pfi: [u64; 16];            // its mp_incx cell, likewise
// Position p of the pooled list (mp_seen_list) is transaction k: its
// home and cells read ahead into ring entry p & 15.
@keyed(mp_hk) @pre(k < MP_HXN) fn mp_seen_pf(p: u64, k: u64) -> u64 {
    let hm = nd_khome(mp_hk, mp_key(mp_hxp(k)), MP_IXN);
    mp_pfk[p & 15] = hm;
    mp_pfv[p & 15] = mp_ix[hm & (MP_IXN - 1)];
    mp_pfi[p & 15] = mp_incx[hm & (MP_INCXN - 1)];
    return 0;
}

fn mp_seen_pf2(p: u64) -> u64 {
    let v = mp_pfv[p & 15];
    if v != 0 && v <= MP_N {
        mp_pfi[p & 15] = mp_pfi[p & 15] ^ (mp_h64[v - 1] & 0);
        if mp_h != 0 {
            prefetch(wadd(mp_h, 32 * (v - 1)));
        }
    }
    return 0;
}

// The current slot's pooled transactions among its first n (mp_hx_pooled),
// in order, into mp_sq: how many. A slot whose seal marked them is scanned
// a word at a time, so the ones that never entered the mempool (xe's
// admission's, most of an xe block) cost no hash and no table read (they
// were ~35% of the xe leader's finalize, ~2.3 ms a block at 300k tx/s).
var mp_sq: [u64; MP_HXN];
fn mp_seen_list(n: u64) -> u64 {
    let c = mp_hx_c & 7;
    let m = 0;
    if mp_hx_pon[c] == MpPon.Off {
        while m < n && m < MP_HXN fuel MP_HXN {
            mp_sq[m] = m;
            m = m + 1;
        }
        return m;
    }
    let w = 0;
    while w < 1024 && w * 64 < n fuel 1024 {
        let bits = mp_hx_pm[(c * 1024 + w) & 8191];
        if bits != 0 {
            let b = 0;
            while b < 64 fuel 64 {
                let k = w * 64 + b;
                if (bits >> b) & 1 == 1 && k < n && m < MP_HXN {
                    mp_sq[m] = k;
                    m = m + 1;
                }
                b = b + 1;
            }
        }
        w = w + 1;
    }
    return m;
}

// On once xe's admission takes the node input's mempool file (xe_in.tl
// xin_mf_take, with node/pr_held.tl's mh_xon): every finalized block's
// transactions are marked by hash there (mh_xblock, mh_xfinal), which xe's
// selection asks first, so with the pool empty a finalized block's hashes
// skip the included set, as the seal already skips xe admission's own in
// a leader's block (mp_seen_list): its siphash and probes were 3.4% of a
// follower's consensus thread (perf n4 at 270k, Dec 13 2026).
machine MpXadm {
    Off, On;
    Off -> On;
    On -> On;
}
var mp_xadm: MpXadm;
var mp_n_hxadm: u64;               // hashes that skipped the included set so

@effect(final) fn mp_seen_n(n: u64) -> u64 {
    if mp_xadm == MpXadm.On && mp_live == 0 && mp_tr == 0 {
        mp_n_hxadm = wadd(mp_n_hxadm, n);
        return 1;
    }
    let m = mp_seen_list(n);
    if n > m {
        mp_n_hxskip = wadd(mp_n_hxskip, n - m);
    }
    let p = 0;
    while p < MP_PFD && p < m && p < MP_HXN fuel MP_PFD {
        mp_seen_pf(p, mp_sq[p] & (MP_HXN - 1));
        p = p + 1;
    }
    let q = 0;
    while q < m && q < MP_HXN fuel MP_HXN {
        let qa = wadd(q, MP_PFD);
        if qa < m && qa < MP_HXN {
            mp_seen_pf(qa, mp_sq[qa] & (MP_HXN - 1));
        }
        let qb = wadd(q, MP_PFD2);
        if qb < m && qb < MP_HXN {
            mp_seen_pf2(qb);
        }
        let h = mp_hxp(mp_sq[q] & (MP_HXN - 1));
        if mp_tr != 0 {
            mp_tr_tx('C', h);
        }
        mp_include_h(h, mp_pfk[q & 15]);
        q = q + 1;
    }
    return 1;
}


// The transaction with hash h32 was included: remember it (the last MP_INC)
// and drop its live entry.
@keyed(mp_hk) @span(h32, 32) fn mp_include(h32: u64) -> u64 {
    return mp_include_h(h32, nd_khome(mp_hk, mp_key(h32), MP_IXN));
}

// mp_include with h32's home hm given (nd_khome's under MP_IXN, which masks
// to its MP_INCXN home too); each ring entry's home kept (mp_inch) for its
// removal.
var mp_inch: [u64; MP_INC];       // mp_inc[r]'s home
@keyed(mp_hk) @span(h32, 32) fn mp_include_h(h32: u64, hm: u64) -> u64 {
    let hk = mp_key(h32);
    if hk != 0 && mp_incx_has_h(hk, hm) == 0 {
        let r = mp_inc_n % MP_INC;
        if mp_inc[r] != 0 {
            mp_incx_del_h(mp_inc[r], mp_inch[r]);
        }
        mp_inc[r] = hk;
        mp_inch[r] = hm;
        mp_incx_put_h(hk, hm);
        let ni = mp_inc_n;
        if ni >= MP_NONE {
            rt_fatal(99);                   // where the old increment trapped
            return 0;
        }
        mp_inc_n = ni + 1;
    }
    if mp_live > 0 {
        let s = mp_find_h(h32, hm);
        if s != MP_NONE {
            mp_n_seen = wadd(mp_n_seen, 1);
            mp_drop_at(s, mp_fi);
        }
    }
    return 0;
}

// A build failed on entry s: drop it after MP_STRIKES. @effect(strike):
// only a caller that knows the build's own failure left s out may strike
// it (propose.tl pr_strike, which keeps an entry above its sender's nonce,
// #573; node_build's selector, mirroring the executor's pr_strike); a
// strike of every skipped entry dropped a sender's later nonces.
@effect(strike) fn mp_strike(s: u64) -> u64 {
    if s >= MP_N {
        rt_fatal(99);
        return 0;
    }
    let k = mp_strk[s];
    if k >= MP_NONE {
        rt_fatal(99);                       // where the old increment trapped
        return 0;
    }
    mp_strk[s] = k + 1;
    if k + 1 >= MP_STRIKES {
        mp_n_strike = wadd(mp_n_strike, 1);
        mp_drop(s);
    }
    return 0;
}

// Refused after decoding (not a transaction, a system tx, a subblock tx).
fn mp_reject(s: u64) -> u64 {
    mp_n_bad = wadd(mp_n_bad, 1);
    mp_drop(s);
    return 0;
}
// ---- sender cache (TL_SIGCACHE, default 1; 0 off) ----
// A transaction's sender keyed by its hash (keccak256 of its EIP-2718
// bytes): recover_sender's result is a function of the bytes alone, so once
// the validator recovered one anywhere (RPC admission, a gossiped
// transaction, a recovery worker, pr_classify, a batched classification
// pass) the others take it instead of recovering it again: rcw_dispatch
// hands it to the worker with the job (which then only classifies) or
// posts none for a 0x76 one, pr_classify takes it, and vt_mempool_hints
// hints a block's import with it. Direct-mapped, SC_N entries of SC_SZ
// bytes: hash (32), sender (20) at 32, keychain user flag at 52, inner
// signature type at 53, access key id (20) at 56. Only recovered senders
// are kept; a newer hash replaces an older one in its entry.
const SC_N = 1048576;             // a power of two (xe's intake puts every admitted hot record: xe_src_adm.tl xsa_sc)
const SC_SZ = 104;
var sc_k: [u8; 16] = "TL_SIGCACHE=";
// The switch, read once on first use: Unread, then Off, or On when sc_env says so.
machine ScOn {
    Unread, Off, On;
    Unread -> Off;
    Off -> On;
}
var sc_on: ScOn;
var sc_tab: u64;
var vt_n_sc_put: u64;
var vt_n_sc_hit: u64;

var sc_envp: [u8; 4096] = "/proc/self/environ";   // 4096: the open contract reads PATH_MAX bytes at a path
var sc_envb: [u8; 65536];

// open(2) of the 0-terminated global path sc_envp, read-only.
@total fn sc_sys_open() -> u64 {
    return syscall6(2, bufaddr(sc_envp), 0, 0, 0, 0, 0);
}

// A read from fd into the 65536-byte global sc_envb's bytes [n, 65536);
// halts unless n <= 65536.
fn sc_sys_read(fd: u64, n: u64) -> u64 {
    if n > 65536 { rt_fatal(99); return 0; }
    let b = bufaddr(sc_envb);
    return syscall6(0, fd, b + n, 65536 - n, 0, 0, 0);
}

fn sc_sys_close(fd: u64) -> u64 {
    return syscall6(3, fd, 0, 0, 0, 0, 0);
}

// 0 when the environment sets TL_SIGCACHE=0, else 1.
fn sc_env() -> u64 {
    return mp_env_flag(bufaddr(sc_k), 12);
}

// 0 when the environment sets the kn-byte key at k (its "NAME=") to a
// value starting with 0, else 1 (node/pr_held.tl's TL_PURGE too).
@span(k, kn) fn mp_env_flag(k: u64, kn: u64) -> u64 {
    return mp_env_flag_d(k, kn, 1);
}

// mp_env_flag with d when the key is unset: 0 when its value starts with
// 0, else 1.
@span(k, kn) fn mp_env_flag_d(k: u64, kn: u64, d: u64) -> u64 {
    let a = mp_env_at(k, kn);
    if a == 0 || a > 65536 {
        return d;
    }
    if sc_envb[a - 1] == '0' {
        return 0;
    }
    return 1;
}

// The number the environment sets the kn-byte key at k (its "NAME=") to,
// else d (unset, or no digits).
@span(k, kn) fn mp_env_num(k: u64, kn: u64, d: u64) -> u64 {
    let a = mp_env_at(k, kn);
    if a == 0 || a > 65536 {
        return d;
    }
    let v = 0;
    let q = a - 1;
    let nd = 0;
    while q < 65536 && sc_envb[q] >= '0' && sc_envb[q] <= '9' && nd < 19 fuel 19 {
        v = wadd(wmul(v, 10), wsub(sc_envb[q], '0'));
        q = q + 1;
        nd = nd + 1;
    }
    if nd == 0 {
        return d;
    }
    return v;
}

// The position + 1 in sc_envb of the value of the kn-byte key at k (its
// "NAME="), else 0 (unset or no environment).
@span(k, kn) fn mp_env_at(k: u64, kn: u64) -> u64 {
    let fd = sc_sys_open();
    if slt(fd, 0) == 1 {
        return 0;
    }
    let n = 0;
    let c = 0;
    let brk = 0;
    while c < 64 && n < 65536 fuel 64 {
        c = c + 1;
        let r = sc_sys_read(fd, n);
        if slt(r, 1) == 1 {
            brk = 1;
            break;
        }
        if r > 65536 {
            rt_fatal(99);                   // read returns at most what it was asked for
            return 0;
        }
        let n2 = n + r;
        if n2 > 65536 {
            rt_fatal(99);
            return 0;
        }
        n = n2;
    }
    if brk == 0 && c == 64 && n < 65536 {
        rt_fatal(97);                       // where the old loop ran out of fuel
        return 0;
    }
    sc_sys_close(fd);
    if n > 65536 {
        rt_fatal(99);
        return 0;
    }
    if n <= kn {
        return 0;
    }
    let lim = n - kn;
    let i = 0;
    while i < lim fuel 65536 {
        let prev = 0;
        if i > 0 {
            prev = sc_envb[i - 1];
        }
        let j = i + kn;
        if prev == 0 && j < 65536 && mem_eq(mem_sl(bufaddr(sc_envb), 65536, i, kn), k, kn) == 1 {
            return j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// The sender cache's table on first use (reserved at startup by
// node/val_glue.tl nd_warm; untouched unless the cache is on).
@total fn sc_tab_buf() -> u64 {
    if sc_tab == 0 {
        sc_tab = nd_alloc(SC_N * SC_SZ);
    }
    return 0;
}

fn sc_enabled() -> u64 {
    if sc_on == ScOn.Unread {
        sc_on = ScOn.Off;
        if sc_env() != 0 {
            sc_on = ScOn.On;
        }
    }
    if sc_on != ScOn.On {
        return 0;
    }
    sc_tab_buf();
    return 1;
}

@span(h32, 8, return, SC_SZ) fn sc_slot(h32: u64) -> u64 {
    if sc_tab == 0 { rt_fatal(99); return 0; }
    return sc_tab + (mp_key(h32) & (SC_N - 1)) * SC_SZ;
}

// Hash h32's entry on its way (both its lines: SC_SZ straddles them), for a
// caller that will sc_put or sc_get it soon; nothing with the cache off.
@span(h32, 8) fn sc_pf(h32: u64) -> u64 {
    if sc_on != ScOn.On || sc_tab == 0 {
        return 0;
    }
    let e = sc_tab + (mp_key(h32) & (SC_N - 1)) * SC_SZ;
    prefetch(e);
    prefetch(e + SC_SZ - 1);
    return 0;
}

// Keeps hash h32's sender (and, kc 1, its keychain access key id kid20 and
// inner signature type ot).
@span(h32, 32) fn sc_put(h32: u64, sender20: u64, kc: u64, ot: u64, kid20: u64) -> u64 {
    if sc_enabled() == 0 {
        return 0;
    }
    let e = sc_slot(h32);
    mem_copy(e, h32, 32);
    mem_copy(e + 32, sender20, 20);
    if kc > 255 {
        rt_fatal(99);                       // where the old store8 trapped
        return 0;
    }
    store8(e + 52, kc);
    if ot > 255 {
        rt_fatal(99);                       // where the old store8 trapped
        return 0;
    }
    store8(e + 53, ot);
    store8(e + 54, 0);
    if kc == 1 {
        mem_copy(e + 56, kid20, 20);
    }
    vt_n_sc_put = wadd(vt_n_sc_put, 1);
    return 0;
}

// sc_put of a primitive signature's sender (no keychain fields), by words:
// one per admitted hot record (xe_src_adm.tl xsa_sc), where sc_put's
// byte-tailed copies were most of its 2% of the consensus thread (perf n4
// at 270k, Dec 13 2026).
@span(h32, 32, sender20, 20) fn sc_put_w(h32: u64, sender20: u64) -> u64 {
    if sc_enabled() == 0 {
        return 0;
    }
    let e = sc_slot(h32);
    store64(e, load64(h32));
    store64(e + 8, load64(h32 + 8));
    store64(e + 16, load64(h32 + 16));
    store64(e + 24, load64(h32 + 24));
    store64(e + 32, load64(sender20));
    store64(e + 40, load64(sender20 + 8));
    store32(e + 48, load32(sender20 + 16));
    store32(e + 52, 0);              // kc, ot, the fee payer flag: 0
    vt_n_sc_put = wadd(vt_n_sc_put, 1);
    return 0;
}

// Attaches hash h32's recovered fee payer address to an existing cache entry.
@span(h32, 32, fp20, 20) fn sc_put_fp(h32: u64, fp20: u64) -> u64 {
    if sc_enabled() == 0 {
        return 0;
    }
    let e = sc_slot(h32);
    if mem_eq(e, h32, 32) == 1 {
        mem_copy(mem_sl(e, SC_SZ, 76, 20), fp20, 20);
        store8(e + 54, 1);
    }
    return 0;
}

// Hash h32's sender into the 20 bytes at out20: 1, or 0 when the cache
// does not hold it (as sc_get).
@span(h32, 32, out20, 20) fn sc_take20(h32: u64, out20: u64) -> u64 {
    if sc_enabled() == 0 {
        return 0;
    }
    let e = sc_slot(h32);
    if mem_eq(e, h32, 32) == 0 {
        return 0;
    }
    vt_n_sc_hit = wadd(vt_n_sc_hit, 1);
    mem_copy(out20, mem_sl(e, SC_SZ, 32, 20), 20);
    return 1;
}

// The entry holding hash h32's sender, or 0.
@span(h32, 32) fn sc_get(h32: u64) -> u64 {
    if sc_enabled() == 0 {
        return 0;
    }
    let e = sc_slot(h32);
    if mem_eq(e, h32, 32) == 0 {
        return 0;
    }
    vt_n_sc_hit = wadd(vt_n_sc_hit, 1);
    return e;
}

@deterministic;
