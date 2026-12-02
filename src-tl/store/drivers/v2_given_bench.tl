// v2_given_bench.tl: datadir v2 under given roots (store/v2_wal.tl
// v2_finalize_given) while one owner's storage grows, the way disk3's r3
// path finalizes: r3 (store/r3.tl, inline) computes each block's root and
// storage roots, v2 stages the same writes and finalizes with them, and
// the merges (in-line over simdisk, every K blocks) root the layers
// themselves and check that root. Each block puts W new slots into one
// owner (its account updated too). Prints, per group of G blocks, the
// owner's leaves, its trie's depth, and the time finalizations took (in-line
// merges included: their cost is the point), so whether a merge's cost
// stays flat as the owner grows shows directly.
//
//   v2_given_bench BLOCKS W K G [SIMMB [W0 B0 [RECS [CHURN]]]]
//
// CHURN N > 0: a fixed-size live set (the expiring-nonce seen set's
// pattern): slot i's key is i, each block puts its W (W0) new keys and
// zeroes the oldest live ones past N, so after the fill the set stays at
// N keys and every block deletes as many as it adds. The last line then
// gives the owner's FS pages, their fill (sum of pf_used over pages * 4096),
// the datadir's pages (the file's, and those in use: not free), pages read
// and written per merge (in-line merges, their roots' reads included), and
// pages joined (store/v2.tl's page join, TL_V2_JOIN=1). Every group's line
// also gives its reads and writes.
//
// The first B0 blocks put W0 slots each (a fast fill), the rest W. RECS 1
// (default) hands r3's bucket records to v2 (store/r3.tl r3_bk_get, store/
// v2_merge.tl v2g_buckets): the merges install them instead of rebuilding
// the buckets, a full re-root every TL_V2_RECHECK-th merge; RECS 0 hands
// none (every merge rebuilds its dirty buckets). The bench is its own r3
// provider: r3 started from the empty state, the owner's bucket depth is v2's
// live one, and a bucket's base count is the bench's own count of the
// owner's keys under it as of the last close (r3_bk_reset when v2 changes
// the owner's depth).

var gb_arg: [u8; 64];
var gb_addr: [u8; 32];
var gb_hk: [u8; 32];
var gb_slot: [u8; 32];
var gb_hs: [u8; 32];
var gb_val: [u8; 32];
var gb_bal: [u8; 32];
var gb_ch: [u8; 32];
var gb_cc: [u8; 32];
var gb_root: [u8; 32];
var gb_ts: [u8; 16];
var gb_path: [u8; 4096];
var gb_srs: [u8; 73728];        // 1024 storage-root records of 72 bytes
var gb_rng: u64;
var gb_cnt: [u64; 17895696];    // the owner's keys under each prefix of 1..6 nibbles (offsets 0, 16, 272, 4368, 69904, 1118480)
var gb_blk: [u64; 1048576];     // this block's keys' first 24 bits
@range(1048576) var gb_nblk: u64;
var gb_recs: [u8; 38797312];    // a block's bucket records (131072 of R3_BKE)
var gb_lastd: u64;
var gb_nrec: u64;
var gb_rt0: u64;
var gb_lo: u64;                 // churn: the oldest live key
var gb_hi: u64;                 // churn: the next new key
var gb_rd0: u64;
var gb_wr0: u64;

@trusted("the argv intrinsic: at most 60 bytes of argument i into the 64-byte gb_arg; its length") fn gb_argv(i: u64) -> u64 {
    return argv(i, gb_arg, 0, 60);
}

fn gb_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = gb_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 60 fuel 60 {
        let c = gb_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

// clock_gettime(CLOCK_MONOTONIC) into its own 16-byte gb_ts: nanoseconds.
@total fn gb_now() -> u64 {
    syscall6(228, 1, bufaddr(gb_ts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(gb_ts)), 1000000000), load64(bufaddr(gb_ts) + 8));
}

@total fn gb_sim(n: u64) -> u64 {
    sd_init(n, 1);
    return 0;
}

// ---- the bench as r3's provider (empty base; see the header) ----

@span(owner, 32, key, 32, out, 288) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    return 0;
}

@span(owner, 32, key, 32, buf, 917504) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    return 0;
}

@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    if st != 1 {
        return 0;
    }
    let t = v2_trie_find(owner);
    if t == V2_NONE {
        return 0;
    }
    return v2_tr_d(v2_trp(t));
}

@total fn gb_off(d: u64) -> Off {
    if d == 1 {
        return 0;
    }
    if d == 2 {
        return 16;
    }
    if d == 3 {
        return 272;
    }
    if d == 4 {
        return 4368;
    }
    if d == 5 {
        return 69904;
    }
    return 1118480;
}

@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    if d < 1 || d > 6 {
        return 0;
    }
    let p = bswap(pf_r64(key, 32, 0)) >> (64 - 4 * d);
    let i = gb_off(d) + p;
    if i >= 17895696 {
        return 0;
    }
    return gb_cnt[i];
}

// The block's keys into the counts (after its close: r3 asks for a
// bucket's count as of the last close); a key with bit 63 set was deleted.
@total fn gb_count() -> u64 {
    let i = 0;
    while i < gb_nblk && i < 1048576 fuel 1048576 {
        let k = gb_blk[i] & 16777215;
        let del = gb_blk[i] >> 63;
        let d = 1;
        while d <= 6 fuel 6 {
            let j = gb_off(d) + (k >> (24 - 4 * d));
            if j < 17895696 {
                if del == 1 {
                    gb_cnt[j] = wsub(gb_cnt[j], 1);
                } else {
                    gb_cnt[j] = wadd(gb_cnt[j], 1);
                }
            }
            d = d + 1;
        }
        i = i + 1;
    }
    gb_nblk = 0;
    return 0;
}

@total fn gb_r() -> u64 {
    let x = gb_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    gb_rng = x;
    return x;
}

@span(p, 32) fn gb_rand(p: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        pf_w64(p, 32, 8 * j, gb_r());
        j = j + 1;
    }
    return 0;
}

@total fn gb_ms(ns: u64) -> u64 {
    put_num(ns / 1000000);
    put('.');
    let f = (ns / 10000) % 100;
    if f < 10 {
        put('0');
    }
    put_num(f);
    return 0;
}

var gb_words: [u8; 224] = "v2_given_bench block=| leaves=| depth=| fin_ms_mean=| fin_ms_max=| merges=| total_s=| merge_root_ms=| merge_root_share_pct=| records=| reads=| writes=|";

fn gb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 224 && w < k fuel 224 {
        if gb_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 224 && gb_words[i] != '|' fuel 224 {
        put(gb_words[i]);
        i = i + 1;
    }
    return 0;
}

// Churn: key i (a 32-byte big-endian counter) into gb_slot, hashed into gb_hs.
@total fn gb_key(i: u64) -> u64 {
    pf_zero(bufaddr(gb_slot), 32);
    pf_w64(bufaddr(gb_slot), 32, 0, 0x6e6f6e6365736565);
    pf_w64(bufaddr(gb_slot), 32, 24, bswap(i));
    st_keccak256(bufaddr(gb_slot), 32, bufaddr(gb_hs));
    return 0;
}

var gb_pg: [u8; 4096];
var gb_cwords: [u8; 240] = "v2_given_bench churn live=| fs_pages=| fill_pct_x100=| file_pages=| used_pages=| datadir_bytes=| merges=| reads_per_merge=| writes_per_merge=| joins=| join=|";

fn gb_cword(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 240 && w < k fuel 240 {
        if gb_cwords[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 240 && gb_cwords[i] != '|' fuel 240 {
        put(gb_cwords[i]);
        i = i + 1;
    }
    return 0;
}

// The churn's last line (reads and writes taken before the walk, which
// reads every page of the owner).
fn gb_churn_stats(live: u64) -> u64 {
    let rd = v2_reads;
    let wr = v2_writes;
    let k1 = v2_k8(bufaddr(gb_hk));
    let pos = v2_first(V2Idx.Fs, k1);
    let n = 0;
    let used = 0;
    let it = 0;
    while pos != V2X_NONE && it < 67108864 fuel 67108864 {
        it = it + 1;
        let e = v2x_at(V2Idx.Fs, pos);
        if v2x_k1(e) != k1 {
            break;
        }
        if v2_pget(v2x_pid(e), v2x_cs(e), PageKind.Fs, bufaddr(gb_pg)) == 0 {
            return 9;
        }
        used = wadd(used, pf_used(bufaddr(gb_pg), 4096));
        n = n + 1;
        pos = v2x_next(V2Idx.Fs, pos);
    }
    let m = v2m_merges;
    gb_cword(0);
    put_num(live);
    gb_cword(1);
    put_num(n);
    gb_cword(2);
    let nb = wmul(n, 4096);
    if nb > 0 {
        put_num(wmul(used, 10000) / nb);
    }
    gb_cword(3);
    put_num(v2_np);
    gb_cword(4);
    put_num(wsub(v2_np, wadd(v2_nfl, v2_npf)));
    gb_cword(5);
    put_num(wmul(v2_np, 4096));
    gb_cword(6);
    put_num(m);
    gb_cword(7);
    if m > 0 {
        put_num(rd / m);
    }
    gb_cword(8);
    if m > 0 {
        put_num(wr / m);
    }
    gb_cword(9);
    put_num(v2_joins);
    gb_cword(10);
    put_num(v2_join_on());
    put(10);
    flush();
    return 0;
}

// The owner's trie depth in v2 (0: rooted whole at each merge).
fn gb_depth() -> u64 {
    let t = v2_trie_find(bufaddr(gb_hk));
    if t == V2_NONE {
        return 0;
    }
    return v2_tr_d(v2_trp(t));
}

fn main() -> u64 {
    let blocks = gb_num(1, 256);
    let w = gb_num(2, 16384);
    let k = gb_num(3, 8);
    let g = gb_num(4, 32);
    let simmb = gb_num(5, 4096);
    let w0 = gb_num(6, w);
    let b0 = gb_num(7, 0);
    let recs = gb_num(8, 1);
    let churn = gb_num(9, 0);
    if g == 0 || w == 0 || w > 1048576 || w0 == 0 || w0 > 1048576 || simmb > 65536 {
        return 2;
    }
    gb_rng = 88172645463325252;
    gb_sim(simmb * 1048576);
    if churn > 0 {
        // a churn block stages its deletes too: room for K of them
        v2wd_reserve(268435456);
    } else {
        v2wd_reserve(8388608);
    }
    v2w_config(k, 4294967296, 0);
    v2_config(0);
    gb_path[0] = 0;
    if v2w_create(bufaddr(gb_path), 0) != 0 {
        put_num(90);
        put(10);
        flush();
        return 3;
    }
    r3_start(1, 1, 0);
    gb_addr[0] = 0x42;
    st_keccak256(bufaddr(gb_addr), 20, bufaddr(gb_hk));
    gb_rand(bufaddr(gb_ch));
    gb_bal[31] = 7;
    let leaves = 0;
    let tg = 0;
    let tmax = 0;
    let t0 = gb_now();
    let b = 1;
    while b <= blocks && b < 1048576 fuel 1048576 {
        // the account, then W new slots
        if v2_put_account(bufaddr(gb_addr), b, bufaddr(gb_bal), bufaddr(gb_ch), bufaddr(gb_cc)) != 0 {
            return 4;
        }
        r3_acct(r3_prod(0), bufaddr(gb_hk), b, bufaddr(gb_bal), bufaddr(gb_ch), bufaddr(gb_cc));
        // a depth v2 changed: r3 asks again (its counts from ours)
        let dnow = gb_depth();
        if dnow != gb_lastd {
            r3_bk_reset();
            gb_lastd = dnow;
        }
        let wb = w;
        if b <= b0 {
            wb = w0;
        }
        let i = 0;
        while i < wb && i < 1048576 fuel 1048576 {
            if churn > 0 {
                gb_key(gb_hi);
                gb_hi = wadd(gb_hi, 1);
            } else {
                gb_rand(bufaddr(gb_slot));
                st_keccak256(bufaddr(gb_slot), 32, bufaddr(gb_hs));
            }
            if gb_nblk < 1048576 {
                gb_blk[gb_nblk] = bswap(pf_r64(bufaddr(gb_hs), 32, 0)) >> 40;
                gb_nblk = gb_nblk + 1;
            }
            pf_zero(bufaddr(gb_val), 32);
            pf_w64(bufaddr(gb_val), 32, 24, bswap(gb_r() | 1));
            if v2_put_slot(bufaddr(gb_addr), bufaddr(gb_slot), bufaddr(gb_val)) != 0 {
                return 5;
            }
            r3_slot(r3_prod(0), bufaddr(gb_hk), bufaddr(gb_hs), bufaddr(gb_val));
            i = i + 1;
        }
        leaves = wadd(leaves, wb);
        // churn: the oldest live keys zeroed, back to the set's size
        let it7 = 0;
        while churn > 0 && wsub(gb_hi, gb_lo) > churn && it7 < 1048576 fuel 1048576 {
            it7 = it7 + 1;
            gb_key(gb_lo);
            gb_lo = wadd(gb_lo, 1);
            if gb_nblk < 1048576 {
                gb_blk[gb_nblk] = (bswap(pf_r64(bufaddr(gb_hs), 32, 0)) >> 40) | 9223372036854775808;
                gb_nblk = gb_nblk + 1;
            }
            pf_zero(bufaddr(gb_val), 32);
            if v2_put_slot(bufaddr(gb_addr), bufaddr(gb_slot), bufaddr(gb_val)) != 0 {
                return 5;
            }
            r3_slot(r3_prod(0), bufaddr(gb_hk), bufaddr(gb_hs), bufaddr(gb_val));
            leaves = wsub(leaves, 1);
        }
        r3_close(r3_prod(0), b);
        if r3_root(b, bufaddr(gb_root)) != 0 {
            return 6;
        }
        let n = r3_sroot_n(b);
        if n > 1024 {
            n = 0;
        }
        let j = 0;
        while j < n && j < 1024 fuel 1024 {
            let e = 72 * j;
            let ex = r3_sroot_get(b, j, mpt_sl(bufaddr(gb_srs), 73728, e, 32), mpt_sl(bufaddr(gb_srs), 73728, e + 32, 32));
            pf_w64(bufaddr(gb_srs), 73728, e + 64, ex);
            j = j + 1;
        }
        let nr = r3_bk_n(b);
        if nr > 131072 || recs == 0 {
            nr = 0;
        }
        let q = 0;
        while q < nr && q < 131072 fuel 131072 {
            r3_bk_get(b, q, mpt_sl(bufaddr(gb_recs), 38797312, 296 * q, 296));
            q = q + 1;
        }
        gb_nrec = wadd(gb_nrec, nr);
        let ta = gb_now();
        if nr > 0 && v2g_buckets(b, bufaddr(gb_recs), 296 * nr) != 0 {
            return 8;
        }
        let rc = v2_finalize_given(b, bufaddr(gb_root), bufaddr(gb_srs), 72 * n);
        let dt = wsub(gb_now(), ta);
        if rc != 0 {
            put_num(rc);
            put(10);
            flush();
            return 7;
        }
        gb_count();
        tg = wadd(tg, dt);
        if dt > tmax {
            tmax = dt;
        }
        if b % g == 0 {
            let tg0 = tg;
            gb_word(0);
            put_num(b);
            gb_word(1);
            put_num(leaves);
            gb_word(2);
            put_num(gb_depth());
            gb_word(3);
            gb_ms(tg / g);
            gb_word(4);
            gb_ms(tmax);
            gb_word(5);
            put_num(v2m_stat(1));
            gb_word(6);
            put_num(wsub(gb_now(), t0) / 1000000000);
            // the merges' roots (store/v2_root.tl v2r_roots, in-line here)
            // over the group
            let rt = wsub(v2r_trt, gb_rt0);
            gb_word(7);
            gb_ms(rt / g);
            gb_word(8);
            if tg0 > 0 && rt < 184467440737095516 {
                put_num(rt * 100 / tg0);
            }
            gb_rt0 = v2r_trt;
            gb_word(9);
            put_num(gb_nrec);
            gb_word(10);
            put_num(wsub(v2_reads, gb_rd0));
            gb_word(11);
            put_num(wsub(v2_writes, gb_wr0));
            gb_rd0 = v2_reads;
            gb_wr0 = v2_writes;
            put(10);
            flush();
            tg = 0;
            tmax = 0;
        }
        b = b + 1;
    }
    if churn > 0 {
        return gb_churn_stats(wsub(gb_hi, gb_lo));
    }
    return 0;
}

unitless gb_ms "prints nanoseconds as milliseconds and returns 0, not a time";

// r3's eviction (store/r3.tl r3_evict): this provider keeps one view, so
// it refuses to move it and nothing is evicted.
@total fn r3p_advance(view: u64) -> u64 {
    return 1;
}
unitless r3p_advance.view "the provider's own view token (disk3: a store generation; the test driver: a slot index), not a quantity";

// r3's provider mode (store/r3.tl r3_pmode): this provider answers one
// way, so a mode changes nothing.
@total fn r3p_mode(m: u64) -> u64 {
    return 0;
}

// r3's read-ahead (store/r3.tl r3_pf_scan): this provider reads no device,
// so hints do nothing.
@total fn r3p_pf_open() -> u64 {
    return 0;
}

@total @span(h, 81920) fn r3p_prefetch(h: u64, n: u64) -> u64 {
    return 0;
}
