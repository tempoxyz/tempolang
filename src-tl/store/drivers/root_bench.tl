// root_bench.tl: state-root throughput of trie_db.tl on kv.tl at scale.
// Prefix rb_.
//
// Build: tlc build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl
//   src-tl/rlp.tl src-tl/store/mpt.tl src-tl/store/mpt_mem.tl
//   src-tl/store/lines.tl src-tl/store/kv_rng.tl src-tl/store/filedisk.tl
//   (or simdisk.tl) src-tl/store/kv.tl src-tl/store/tdb_kv.tl
//   src-tl/store/trie_db.tl src-tl/store/drivers/root_bench.tl
// Run: root_bench accounts contract_every slots_avg blocks updates chunk
//   pool disk_mib log_mib check lazy [path]
//
// It drives trie_db the way state_kv.tl does at commit (tables 1-4 in
// trie_db's formats, leaves and trie nodes in one kv_commit per block),
// without state.tl's in-memory copy of every account, so the state can
// be larger than memory. Hashed addresses and slots are pseudo-random
// words generated from their index (kv_mix), never kept in memory.
//
// Load: accounts 0..N in commits of chunk accounts; account i is a
// contract when contract_every > 0 and i % contract_every == 0, with
// 1 + h(i) % (2 slots_avg - 1) storage slots (mean slots_avg), each a
// non-zero value; a contract's storage root comes from td_trie_root over
// its slots, then the chunk's account leaves go through the account trie.
// Blocks: blocks commits of updates random writes each: a random account;
// half the writes are a random contract's random existing slot (a new
// non-zero value), half a random account's nonce + 1 and new balance (its
// record read back from kv). Writes are grouped by account (sorted), each touched contract's
// storage root recomputed from its changed slots, then the account trie.
// Per block it times the root (reads, storage roots, account root) and
// the commit (td_stage + kv_commit) separately, in microseconds.
// End: check = 1 compares the last incremental root with td_full_root
// (the root from scratch over the stored leaves, mpt.tl, plus every stored
// storage root and branch node rebuilt and compared: small states only,
// its scratch holds ~200k accounts). Then checkpoint, process crash,
// kv_open (lazy = 1 skips the full scan) and the root from the stored
// nodes (empty prefix set), which must equal the last root; with check =
// 1 the from-scratch check runs again after the reopen. check = 2 is
// check = 1 with trie_db's canary 1 (a changed branch's stored hash
// reused): the checks must then report mismatches.
// Prints one line; exit 0 iff every check holds.

const RB_FUEL = 1099511627776;

var rb_lbl: [u8; 1024] = "root_bench|accounts|contracts|slots|blocks|updates|chunk|load_ms|load_commits|blk_root_us_avg|blk_root_us_max|blk_commit_us_avg|blk_commit_us_max|blk_ms_avg|upd_per_s|slot_writes|acct_writes|ckpt_ms|reopen_ms|reroot_us|check|full_ms|mismatches|height|disk_pages|bytes_per_entry|checkpoints|evictions|loads|node_puts|node_dels|lazy|blk_root_us_p50|load_entries_per_s|blk_read_us_avg|blk_sroot_us_avg|blk_aroot_us_avg|load_cpu_ms|blk_cpu_ms|upd_per_cpu_s|reopen_cpu_ms|node_dels_dropped|";
var rb_arg: [u8; 64];
var rb_ts: [u8; 16];
var rb_rng: u64;
var rb_t: u64;
var rb_hk: u64;
var rb_k: u64;
var rb_v: u64;
var rb_rec: u64;
var rb_acc: u64;
var rb_ov: u64;
var rb_ob: u64;
var rb_obq: u64;
var rb_sov: u64;
var rb_sb: u64;
var rb_sbq: u64;
var rb_kempty: u64;
var rb_root: u64;
var rb_cevery: u64;
var rb_savg: u64;
var rb_bad: u64;
var rb_ncon: u64;

fn rb_say(k: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < k fuel 1024 {
        if rb_lbl[i] == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while rb_lbl[i] != '|' fuel 64 {
        mv_put(rb_lbl[i]);
        i = i + 1;
    }
    return 0;
}

fn rb_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    rb_say(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn rb_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, rb_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        let c = rb_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

// Microseconds of clock c (clock_gettime): 1 monotonic, 2 this
// process's CPU time (the Hand is shared: wall time includes waiting).
fn rb_clk(c: u64) -> u64 {
    if syscall6(228, c, bufaddr(rb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(rb_ts);
    return load64(p) * 1000000 + load64(p + 8) / 1000;
}

fn rb_us() -> u64 { return rb_clk(1); }
fn rb_cpu() -> u64 { return rb_clk(2); }

fn rb_eq32(a: u64, b: u64) -> u64 {
    if load64(a) == load64(b) && load64(a + 8) == load64(b + 8)
        && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24) {
        return 1;
    }
    return 0;
}

fn rb_be8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// 32 pseudo-random bytes from (a, b, salt) to dst.
fn rb_word(dst: u64, a: u64, b: u64, salt: u64) -> u64 {
    let w = 0;
    while w < 4 fuel 4 {
        store64(dst + 8 * w, kv_mix(wadd(wmul(a, 0x9E3779B97F4A7C15) ^ wmul(b + 1, 0xC2B2AE3D27D4EB4F), salt + w)));
        w = w + 1;
    }
    return dst;
}

// Hashed address of account i.
fn rb_hkey(dst: u64, i: u64) -> u64 { return rb_word(dst, i, 0, 0x51A7E); }
// Hashed slot j of account i.
fn rb_hslot(dst: u64, i: u64, j: u64) -> u64 { return rb_word(dst, i, j + 1, 0x5107); }

fn rb_is_contract(i: u64) -> u64 {
    if rb_cevery == 0 || rb_savg == 0 {
        return 0;
    }
    return i % rb_cevery == 0;
}

fn rb_nslots(i: u64) -> u64 {
    if rb_is_contract(i) == 0 {
        return 0;
    }
    return 1 + kv_mix(wadd(i, 0x5E7)) % (2 * rb_savg - 1);
}

// A non-zero slot value (version ver) of slot j of account i, 32 bytes BE:
// mostly small numbers, like mainnet's counters and balances.
fn rb_sval(dst: u64, i: u64, j: u64, ver: u64) -> u64 {
    let h = kv_mix(wadd(wmul(i, 31) + j, wmul(ver + 7, 0x2545F4914F6CDD1D)));
    store64(dst, 0);
    store64(dst + 8, 0);
    store64(dst + 16, 0);
    if h % 4 == 0 {
        rb_word(dst, i, j, ver);
    } else {
        let x = (h >> 8) | 1;
        rlp_wr_be_s(dst, 32, 24, x >> ((h & 3) * 16), 8);
        if load64(dst + 24) == 0 {
            store8(dst + 31, 1);
        }
    }
    return dst;
}

// Overlay entry (key 32 | vlen | value address | value) in the account
// buffer (which = 0, rb_obq) or the slot buffer (1, rb_sbq).
fn rb_ent(which: u64, k: u64, v: u64, vl: u64) -> u64 {
    let e = rb_obq;
    if which == 1 {
        e = rb_sbq;
    }
    let n = 48 + ((vl + 7) / 8) * 8;
    if which == 1 {
        rb_sbq = rb_sbq + n;
    } else {
        rb_obq = rb_obq + n;
    }
    rlp_copy(e, k, 32);
    store64(e + 32, vl);
    store64(e + 40, e + 48);
    rlp_copy(e + 48, v, vl);
    return e;
}

// The account trie leaf of the 104-byte record r (nonce BE 8 | balance 32 |
// storage root 32 | code hash 32) to out; its length.
fn rb_leaf(r: u64, out: u64) -> u64 {
    let pay = rb_t + 2048;
    let o = 0;
    o = o + rlp_put_u64_s(pay, 6144, o, rb_be8(r));
    o = o + rlp_put_uint_be_s(pay, 6144, o, r + 8, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, r + 40, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, r + 72, 32);
    return mpt_wrap_s(out, rlp_hlen(o) + o, 0, pay, o);
}

fn rb_slot_leaf(v: u64, out: u64) -> u64 {
    return rlp_put_uint_be_s(out, 33, 0, v, 32);
}

// Stage slot write (i, j, ver) of account rb_hk and make its overlay entry
// n; returns 1.
fn rb_slot_put(i: u64, j: u64, ver: u64, n: u64) -> u64 {
    rlp_copy(rb_k, rb_hk, 32);
    rb_hslot(rb_k + 32, i, j);
    rb_sval(rb_v, i, j, ver);
    kv_putk(2, rb_k, 64, rb_v, 32);
    let l = rb_slot_leaf(rb_v, rb_acc);
    store64(rb_sov + 8 * n, rb_ent(1, rb_k + 32, rb_acc, l));
    return 1;
}

// The fresh record of account i at load, to rb_rec.
fn rb_new_rec(i: u64) -> u64 {
    let r = rb_rec;
    rlp_wr_be_s(r, 128, 0, i % 1000, 8);
    store64(r + 8, 0);
    store64(r + 16, 0);
    store64(r + 24, kv_mix(wadd(i, 0xBA1)) & 0xFFFFFFFFFFFF);
    store64(r + 32, kv_mix(wadd(i, 0xBA2)));
    rlp_copy(r + 40, mpt_eroot, 32);
    if rb_is_contract(i) == 1 {
        rb_word(r + 72, i, 0, 0xC0DE);
    } else {
        rlp_copy(r + 72, rb_kempty, 32);
    }
    return r;
}

// Stage account record rb_rec of hashed address rb_hk; overlay entry n.
fn rb_acct_put(n: u64) -> u64 {
    kv_put(1, rb_hk, rb_rec, 104);
    let l = rb_leaf(rb_rec, rb_acc);
    store64(rb_ov + 8 * n, rb_ent(0, rb_hk, rb_acc, l));
    return 0;
}

// Load accounts [a, b) as one commit (block blk); returns the entries
// (accounts + slots) written.
fn rb_load_chunk(a: u64, b: u64, blk: u64) -> u64 {
    td_begin();
    rb_obq = rb_ob;
    let n = 0;
    let ent = 0;
    let i = a;
    while i < b fuel RB_FUEL {
        rb_hkey(rb_hk, i);
        rb_new_rec(i);
        let ns = rb_nslots(i);
        if ns > 0 {
            rb_sbq = rb_sb;
            let j = 0;
            while j < ns fuel RB_FUEL {
                rb_slot_put(i, j, 0, j);
                j = j + 1;
            }
            let m = td_sort(rb_sov, ns);
            td_trie_root(4, 2, rb_hk, rb_sov, m, 0, rb_rec + 40);
            ent = ent + ns;
        }
        rb_acct_put(n);
        n = n + 1;
        i = i + 1;
    }
    n = td_sort(rb_ov, n);
    td_trie_root(3, 1, 0, rb_ov, n, 0, rb_root);
    td_stage();
    kv_commit(blk);
    return ent + (b - a);
}

var rb_ukey: u64;   // per write: account << 20 | position (then sorted)
var rb_uslot: u64;  // per position: slot index, or KV_BAD for the account
var rb_n_slotw: u64;
var rb_n_acctw: u64;
var rb_t_read: u64;
var rb_t_sroot: u64;
var rb_t_aroot: u64;

// One block of u random writes (block number blk, slot values versioned
// by ver0 + position); returns its root time in us (the commit's at rb_t).
fn rb_block(u: u64, nacc: u64, blk: u64, ver0: u64) -> u64 {
    let p = 0;
    while p < u fuel RB_FUEL {
        let i = kvr_below(rb_rng, nacc);
        let s = KV_BAD;
        if rb_ncon > 0 && kvr_below(rb_rng, 2) == 0 {
            i = rb_cevery * kvr_below(rb_rng, rb_ncon);
            s = kvr_below(rb_rng, rb_nslots(i));
        }
        store64(rb_ukey + 8 * p, (i << 20) | p);
        store64(rb_uslot + 8 * p, s);
        p = p + 1;
    }
    let t0 = rb_us();
    kv_sort(rb_ukey, u);
    td_begin();
    rb_obq = rb_ob;
    let n = 0;
    p = 0;
    while p < u fuel RB_FUEL {
        let i = load64(rb_ukey + 8 * p) >> 20;
        let q = p;
        while q < u && (load64(rb_ukey + 8 * q) >> 20) == i fuel RB_FUEL {
            q = q + 1;
        }
        rb_hkey(rb_hk, i);
        let tr = rb_us();
        if kv_get(1, rb_hk, rb_rec) != 105 {
            rb_bad = rb_bad + 1;
        }
        rb_t_read = rb_t_read + (rb_us() - tr);
        let acct = 0;
        let sn = 0;
        rb_sbq = rb_sb;
        let x = p;
        while x < q fuel RB_FUEL {
            let pos = load64(rb_ukey + 8 * x) & 0xFFFFF;
            let s = load64(rb_uslot + 8 * pos);
            if s == KV_BAD {
                acct = 1;
                rb_n_acctw = rb_n_acctw + 1;
            } else {
                sn = sn + rb_slot_put(i, s, ver0 + pos, sn);
                rb_n_slotw = rb_n_slotw + 1;
            }
            x = x + 1;
        }
        if acct == 1 {
            rlp_wr_be_s(rb_rec, 128, 0, rb_be8(rb_rec) + 1, 8);
            store64(rb_rec + 32, kv_mix(wadd(i, ver0 + p)));
        }
        if sn > 0 {
            let ts = rb_us();
            sn = td_sort(rb_sov, sn);
            td_trie_root(4, 2, rb_hk, rb_sov, sn, 0, rb_rec + 40);
            rb_t_sroot = rb_t_sroot + (rb_us() - ts);
        }
        rb_acct_put(n);
        n = n + 1;
        p = q;
    }
    let ta = rb_us();
    n = td_sort(rb_ov, n);
    td_trie_root(3, 1, 0, rb_ov, n, 0, rb_root);
    let t1 = rb_us();
    rb_t_aroot = rb_t_aroot + (t1 - ta);
    td_stage();
    kv_commit(blk);
    store64(rb_t, rb_us() - t1);
    return t1 - t0;
}

// Mismatches of the from-scratch root and stored-node rebuild.
fn rb_full_check() -> u64 {
    let f = rb_t + 64;
    td_full_root(f);
    let bad = 0;
    if rb_eq32(f, rb_root) == 0 {
        bad = bad + 1;
    }
    bad = bad + td_fbad + td_vbad;
    return bad;
}

fn rb_avg(s: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return s / n;
}

fn main() -> u64 {
    let nacc = rb_argnum(1, 100000);
    rb_cevery = rb_argnum(2, 10);
    rb_savg = rb_argnum(3, 50);
    let blocks = rb_argnum(4, 100);
    let upd = rb_argnum(5, 10000);
    let chunk = rb_argnum(6, 2000);
    let pool = rb_argnum(7, 40000);
    let disk = rb_argnum(8, 4096) * 1048576;
    let log = rb_argnum(9, 64) * 1048576;
    let check = rb_argnum(10, 0);
    let lazy = rb_argnum(11, 0);
    if check == 2 {
        td_canary = 1;
        check = 1;
    }
    if upd >= 1048576 || upd == 0 || chunk == 0 || nacc == 0 || nacc >= 17592186044416 {
        exit(64);
    }
    // The pool, trie_db's buffers and kv's per-page arrays outgrow the
    // default 1 GiB arena.
    arena_reserve(2147483648 + 2 * pool * 4096 + (disk / 4096) * 64);
    mpt_init();
    td_init();
    rb_t = arena_alloc(8192);
    rb_hk = arena_alloc(64);
    rb_k = arena_alloc(128);
    rb_v = arena_alloc(64);
    rb_rec = arena_alloc(128);
    rb_acc = arena_alloc(512);
    rb_root = arena_alloc(32);
    rb_kempty = arena_alloc(32);
    st_keccak256(rb_t, 0, rb_kempty);
    let ocap = chunk;
    if upd > ocap {
        ocap = upd;
    }
    rb_ov = mmap(8 * ocap + 8);
    rb_ob = mmap(256 * ocap + 4096);
    let scap = 2 * rb_savg + upd + 8;
    rb_sov = mmap(8 * scap);
    rb_sb = mmap(96 * scap + 4096);
    rb_ukey = mmap(8 * upd + 8);
    rb_uslot = mmap(8 * upd + 8);
    rb_rng = arena_alloc(8);
    kvr_seed(rb_rng, 42);
    sd_use_arg(12);
    kv_config(disk, log, pool);
    kv_init();
    sd_init(disk, 7);
    kv_open();
    rlp_copy(rb_root, mpt_eroot, 32);
    if rb_cevery > 0 && rb_savg > 0 {
        rb_ncon = (nacc + rb_cevery - 1) / rb_cevery;
    }

    let t0 = rb_us();
    let c0 = rb_cpu();
    let blk = 0;
    let ent = 0;
    let a = 0;
    while a < nacc fuel RB_FUEL {
        let b = a + chunk;
        if b > nacc {
            b = nacc;
        }
        blk = blk + 1;
        ent = ent + rb_load_chunk(a, b, blk);
        a = b;
    }
    let load_us = rb_us() - t0;
    let load_cpu = rb_cpu() - c0;
    let load_commits = blk;
    let nput0 = td_n_puts;
    let ndel0 = td_n_dels;
    let nsav0 = td_n_dels_saved;

    let lat = mmap(8 * blocks + 8);
    let rsum = 0;
    let rmax = 0;
    let csum = 0;
    let cmax = 0;
    let bi = 0;
    t0 = rb_us();
    c0 = rb_cpu();
    while bi < blocks fuel RB_FUEL {
        blk = blk + 1;
        let r = rb_block(upd, nacc, blk, 1 + bi * upd);
        let c = load64(rb_t);
        store64(lat + 8 * bi, r);
        rsum = rsum + r;
        csum = csum + c;
        if r > rmax {
            rmax = r;
        }
        if c > cmax {
            cmax = c;
        }
        bi = bi + 1;
    }
    let blk_us = rb_us() - t0;
    let blk_cpu = rb_cpu() - c0;
    kv_sort(lat, blocks);
    let p50 = 0;
    if blocks > 0 {
        p50 = load64(lat + 8 * (blocks / 2));
    }

    let full_us = 0;
    if check == 1 {
        let tf = rb_us();
        rb_bad = rb_bad + rb_full_check();
        full_us = rb_us() - tf;
    }
    let last = rb_t + 128;
    rlp_copy(last, rb_root, 32);
    let tc = rb_us();
    kv_checkpoint();
    let ckpt_us = rb_us() - tc;
    sd_crash();
    kv_tune(0, lazy);
    tc = rb_us();
    c0 = rb_cpu();
    if kv_open() != 0 {
        rb_bad = rb_bad + 1;
    }
    let reopen_us = rb_us() - tc;
    let reopen_cpu = rb_cpu() - c0;
    tc = rb_us();
    td_begin();
    td_trie_root(3, 1, 0, rb_ov, 0, 0, rb_root);
    let reroot_us = rb_us() - tc;
    if rb_eq32(rb_root, last) == 0 {
        rb_bad = rb_bad + 1;
    }
    if check == 1 {
        rb_bad = rb_bad + rb_full_check();
    }

    let ncon = rb_ncon;
    let pages = kv_hw - 1 - kv_nfree;
    rb_say(0);
    rb_kv(1, nacc);
    rb_kv(2, ncon);
    rb_kv(3, ent - nacc);
    rb_kv(4, blocks);
    rb_kv(5, upd);
    rb_kv(6, chunk);
    rb_kv(7, load_us / 1000);
    rb_kv(8, load_commits);
    rb_kv(33, ent * 1000000 / (load_us + 1));
    rb_kv(9, rb_avg(rsum, blocks));
    rb_kv(32, p50);
    rb_kv(10, rmax);
    rb_kv(11, rb_avg(csum, blocks));
    rb_kv(12, cmax);
    rb_kv(13, rb_avg(blk_us / 1000, blocks));
    rb_kv(14, blocks * upd * 1000000 / (blk_us + 1));
    rb_kv(15, rb_n_slotw);
    rb_kv(16, rb_n_acctw);
    rb_kv(17, ckpt_us / 1000);
    rb_kv(18, reopen_us / 1000);
    rb_kv(31, lazy);
    rb_kv(19, reroot_us);
    rb_kv(20, check);
    rb_kv(21, full_us / 1000);
    rb_kv(22, rb_bad);
    rb_kv(23, kv_height);
    rb_kv(24, pages);
    rb_kv(25, pages * 4096 / ent);
    rb_kv(26, kv_n_checkpoints);
    rb_kv(27, kv_n_evict);
    rb_kv(28, kv_n_loads);
    rb_kv(29, td_n_puts - nput0);
    rb_kv(30, td_n_dels - ndel0);
    rb_kv(34, rb_avg(rb_t_read, blocks));
    rb_kv(35, rb_avg(rb_t_sroot, blocks));
    rb_kv(36, rb_avg(rb_t_aroot, blocks));
    rb_kv(37, load_cpu / 1000);
    rb_kv(38, blk_cpu / 1000);
    rb_kv(39, blocks * upd * 1000000 / (blk_cpu + 1));
    rb_kv(40, reopen_cpu / 1000);
    rb_kv(41, td_n_dels_saved - nsav0);
    mv_put('\n');
    mv_flush();
    if rb_bad != 0 {
        return 1;
    }
    return 0;
}
@legacy;
