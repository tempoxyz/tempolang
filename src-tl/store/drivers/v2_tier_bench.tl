// v2_tier_bench.tl: what one datadir v2 merge reads and writes under
// random-key churn (docs/engine/merge_tiers.md). A merge (store/v2_merge.tl
// v2m_write) is store/v2.tl's v2_commit_data over the collapsed layers, so
// this driver stages one merge's writes as one batch over simdisk and
// commits it (v2_commit: v2_root_pending, then v2_commit_data), and counts
// per merge, from the index and the store's counters, the pages each owner
// had, the pages of it the merge replaced (each read, decoded and written
// again) and the pages it wrote. Counts only: no clock is read.
//
// The workload is the Nonce precompile's expiring-nonce ring and seen set
// in one owner: a ring of R slots (raw key: the index) holding hashes, and
// seen[h] for every h the ring holds. Each transaction writes ring[ptr] := h
// (a new hash), seen[h] := expiry and deletes seen[old], old the hash
// ring[ptr] held (SEEN 0: the ring alone, the seen set moved out of the
// store). G more writes per transaction go to random slots of a second
// owner of H slots (a token's balances).
//
//   v2_tier_bench R MERGES TXM [SEEN [G H [SIMMB [BUCKET]]]]
//
// R ring slots; MERGES merges measured, each over TXM transactions; SEEN 1
// (default) or 0; G generic writes per transaction (default 0) over H
// slots; SIMMB the simulated device's MiB (default 4096); BUCKET v2's
// leaves per bucket (default 512). Each merge prints one line "tier m= tx=
// staged= nP= nT= nW= hP= hT= hW= rd= drd= rrd= wr= pat= enc=": the
// staged slots (distinct keys), the nonce owner's FS pages before (nP), of
// them replaced (nT) and pages written for it (nW), the same for the
// second owner (hP hT hW), FS and FA pages the data phase routed (rd, page
// cache hits included) and read from the device (drd), pages the root read
// (rrd), every page written (wr: FS, FA, TT pages, index chunks, meta and
// the superblock), FS pages patched in place (pat) and decoded pages
// encoded again (enc). The last line sums merges 2..MERGES (the first one
// meets the populated store's fresh pages).

var tb_addr: [u8; 32];
var tb_addr2: [u8; 32];
var tb_hk: [u8; 32];
var tb_hk2: [u8; 32];
var tb_slot: [u8; 32];
var tb_val: [u8; 32];
var tb_bal: [u8; 32];
var tb_ch: [u8; 32];
var tb_cc: [u8; 32];
var tb_root: [u8; 32];
var tb_cb: [u8; 32];
var tb_path: [u8; 4096];
var tb_rng: u64;
var tb_ring: [u64; 4194304];      // the counter whose hash ring[i] holds
var tb_mark: [u8; 16777216];      // a page id's owner mark before the merge (1 nonce, 2 the other)
var tb_ptr: u64;
var tb_ctr: u64;
var tb_blk: u64;
var tb_seen: u64;
var tb_sum: [u64; 16];
var tb_vals: [u64; 16];

@span(p, 4097) fn tb_digits(p: u64, n: u64, def: u64) -> u64 {
    let v = 0;
    let j = 0;
    let any = 0;
    while j < n && j < 40 fuel 40 {
        let c = load8(p + j);
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + c - '0';
            any = 1;
        }
        j = j + 1;
    }
    if any == 0 {
        return def;
    }
    return v;
}

fn tb_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let p = sys_argv(i);
    return tb_digits(p, sys_n, def);
}

@total fn tb_r() -> u64 {
    let x = tb_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    tb_rng = x;
    return x;
}

// The hash of counter c into tb_cb (the ring's values and seen's keys).
fn tb_hash(c: u64) -> u64 {
    pf_zero(bufaddr(tb_cb), 32);
    pf_w64(bufaddr(tb_cb), 32, 0, c);
    pf_w64(bufaddr(tb_cb), 32, 8, 0x5eed);
    st_keccak256(bufaddr(tb_cb), 16, bufaddr(tb_cb));
    return 0;
}

// A raw slot key holding index i (ring indices; the other owner's slots).
fn tb_idx(i: u64) -> u64 {
    pf_zero(bufaddr(tb_slot), 32);
    pf_w64(bufaddr(tb_slot), 32, 24, bswap(wadd(i, 1)));
    return 0;
}

fn tb_val_of(v: u64) -> u64 {
    pf_zero(bufaddr(tb_val), 32);
    pf_w64(bufaddr(tb_val), 32, 24, bswap(v | 1));
    return 0;
}

fn tb_accounts() -> u64 {
    if v2_put_account(bufaddr(tb_addr), tb_blk, bufaddr(tb_bal), bufaddr(tb_ch), bufaddr(tb_cc)) != 0 {
        return 4;
    }
    if v2_put_account(bufaddr(tb_addr2), tb_blk, bufaddr(tb_bal), bufaddr(tb_ch), bufaddr(tb_cc)) != 0 {
        return 4;
    }
    return 0;
}

// ring[p] := hash(c), seen[hash(c)] := expiry (as tb_seen says).
fn tb_put_ring(p: u64, c: u64) -> u64 {
    tb_hash(c);
    tb_idx(p);
    if v2_put_slot(bufaddr(tb_addr), bufaddr(tb_slot), bufaddr(tb_cb)) != 0 {
        return 5;
    }
    if tb_seen == 1 {
        tb_val_of(wadd(c, 1000000));
        if v2_put_slot(bufaddr(tb_addr), bufaddr(tb_cb), bufaddr(tb_val)) != 0 {
            return 5;
        }
    }
    return 0;
}

// seen[hash(c)] deleted.
fn tb_del_seen(c: u64) -> u64 {
    if tb_seen == 0 {
        return 0;
    }
    tb_hash(c);
    pf_zero(bufaddr(tb_val), 32);
    if v2_put_slot(bufaddr(tb_addr), bufaddr(tb_cb), bufaddr(tb_val)) != 0 {
        return 5;
    }
    return 0;
}

fn tb_commit() -> u64 {
    tb_blk = wadd(tb_blk, 1);
    let rc = v2_commit(tb_blk);
    if rc != 0 {
        put_num(rc);
        put(10);
        flush();
        return 7;
    }
    return 0;
}

// Owner hk's FS pages: the count; with mark != 0 each page id marked so,
// with mark 0 only the pages whose id was marked m (kept by the merge).
@span(hk, 32) fn tb_walk(hk: u64, mark: u64, m: u64) -> u64 {
    let k1 = v2_k8(hk);
    let pos = v2_first(V2Idx.Fs, k1);
    let n = 0;
    let it = 0;
    while pos != V2X_NONE && it < 16777216 fuel 16777216 {
        it = it + 1;
        let e = v2x_at(V2Idx.Fs, pos);
        if v2x_k1(e) != k1 {
            break;
        }
        let pid = v2x_pid(e);
        if pid < 16777216 {
            if mark != 0 {
                tb_mark[pid] = mark;
                n = n + 1;
            } else if tb_mark[pid] == m {
                n = n + 1;
            }
        }
        pos = v2x_next(V2Idx.Fs, pos);
    }
    return n;
}

// Every page id's mark cleared (a freed id an earlier merge marked may be
// reused by this one).
fn tb_clear() -> u64 {
    let i = 0;
    while i < v2_np && i < 16777216 fuel 16777216 {
        tb_mark[i] = 0;
        i = i + 1;
    }
    return 0;
}

var tb_words: [u8; 160] = "tier m=| tx=| staged=| nP=| nT=| nW=| hP=| hT=| hW=| rd=| drd=| rrd=| wr=| pat=| enc=|tier sum merges=|";

fn tb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 160 && w < k fuel 160 {
        if tb_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 160 && tb_words[i] != '|' fuel 160 {
        put(tb_words[i]);
        i = i + 1;
    }
    return 0;
}

// The populated store: the ring (and seen set) full, the other owner's H
// slots, committed in batches.
fn tb_populate(r: u64, h: u64) -> u64 {
    let per = 524288;
    let staged = 0;
    let rc = tb_accounts();
    if rc != 0 {
        return rc;
    }
    let i = 0;
    while i < r && i < 4194304 fuel 4194304 {
        tb_ring[i] = tb_ctr;
        rc = tb_put_ring(i, tb_ctr);
        if rc != 0 {
            return rc;
        }
        tb_ctr = wadd(tb_ctr, 1);
        staged = wadd(staged, wadd(1, tb_seen));
        if staged >= per {
            rc = tb_commit();
            if rc == 0 {
                rc = tb_accounts();
            }
            if rc != 0 {
                return rc;
            }
            staged = 0;
        }
        i = i + 1;
    }
    let j = 0;
    while j < h && j < 16777216 fuel 16777216 {
        tb_idx(j);
        tb_val_of(tb_r());
        if v2_put_slot(bufaddr(tb_addr2), bufaddr(tb_slot), bufaddr(tb_val)) != 0 {
            return 5;
        }
        staged = wadd(staged, 1);
        if staged >= per {
            rc = tb_commit();
            if rc == 0 {
                rc = tb_accounts();
            }
            if rc != 0 {
                return rc;
            }
            staged = 0;
        }
        j = j + 1;
    }
    return tb_commit();
}

// One merge's transactions staged.
fn tb_stage(r: u64, txm: u64, g: u64, h: u64) -> u64 {
    if r == 0 || (g > 0 && h == 0) {
        return 2;
    }
    let rc = tb_accounts();
    if rc != 0 {
        return rc;
    }
    let t = 0;
    while t < txm && t < 1000000 fuel 1000000 {
        let p = tb_ptr % r;
        if p < 4194304 {
            tb_del_seen(tb_ring[p]);
            tb_ring[p] = tb_ctr;
        }
        rc = tb_put_ring(p, tb_ctr);
        if rc != 0 {
            return rc;
        }
        tb_ctr = wadd(tb_ctr, 1);
        tb_ptr = wadd(tb_ptr, 1);
        let q = 0;
        while q < g && q < 8 && h > 0 fuel 8 {
            tb_idx(tb_r() % h);
            tb_val_of(tb_r());
            if v2_put_slot(bufaddr(tb_addr2), bufaddr(tb_slot), bufaddr(tb_val)) != 0 {
                return 5;
            }
            q = q + 1;
        }
        t = t + 1;
    }
    return 0;
}

fn tb_print(m: u64) -> u64 {
    let v = 0;
    while v < 15 fuel 15 {
        tb_word(v);
        put_num(tb_vals[v]);
        if m >= 2 {
            tb_sum[v] = wadd(tb_sum[v], tb_vals[v]);
        }
        v = v + 1;
    }
    put(10);
    flush();
    return 0;
}

fn main() -> u64 {
    let r = tb_num(1, 100000);
    let merges = tb_num(2, 4);
    let txm = tb_num(3, 100000);
    tb_seen = tb_num(4, 1);
    let g = tb_num(5, 0);
    let h = tb_num(6, 0);
    let simmb = tb_num(7, 4096);
    let bucket = tb_num(8, 512);
    if r == 0 || r > 4194304 || txm == 0 || txm > 1000000 || g > 8 || simmb > 65536 || simmb < 64 || tb_seen > 1 {
        return 2;
    }
    if (g > 0 && h == 0) || h > 16777216 {
        return 2;
    }
    tb_rng = 88172645463325252;
    sd_init(simmb * 1048576, 1);
    v2_config(bucket);
    tb_path[0] = 0;
    if v2_create(bufaddr(tb_path), 0) != 0 {
        return 3;
    }
    tb_addr[0] = 0x42;
    tb_addr2[0] = 0x43;
    st_keccak256(bufaddr(tb_addr), 20, bufaddr(tb_hk));
    st_keccak256(bufaddr(tb_addr2), 20, bufaddr(tb_hk2));
    tb_bal[31] = 7;
    let rc = tb_populate(r, h);
    if rc != 0 {
        return rc;
    }
    let m = 1;
    while m <= merges && m < 1048576 fuel 1048576 {
        rc = tb_stage(r, txm, g, h);
        if rc != 0 {
            return rc;
        }
        tb_vals[2] = v2_nss;
        tb_clear();
        let np = tb_walk(bufaddr(tb_hk), 1, 0);
        let hp = tb_walk(bufaddr(tb_hk2), 2, 0);
        let r0 = v2_reads;
        if v2_root_pending(bufaddr(tb_root)) != 0 {
            return 6;
        }
        let r1 = v2_reads;
        let h1 = v2_pc_hits;
        let w1 = v2_writes;
        let p1 = v2_patches;
        let e1 = v2_patchno;
        rc = tb_commit();
        if rc != 0 {
            return rc;
        }
        let nk = tb_walk(bufaddr(tb_hk), 0, 1);
        let hk = tb_walk(bufaddr(tb_hk2), 0, 2);
        let np2 = tb_walk(bufaddr(tb_hk), 3, 0);
        let hp2 = tb_walk(bufaddr(tb_hk2), 3, 0);
        tb_vals[0] = m;
        tb_vals[1] = txm;
        tb_vals[3] = np;
        tb_vals[4] = wsub(np, nk);
        tb_vals[5] = wsub(np2, nk);
        tb_vals[6] = hp;
        tb_vals[7] = wsub(hp, hk);
        tb_vals[8] = wsub(hp2, hk);
        tb_vals[9] = wsub(wadd(v2_reads, v2_pc_hits), wadd(r1, h1));
        tb_vals[10] = wsub(v2_reads, r1);
        tb_vals[11] = wsub(r1, r0);
        tb_vals[12] = wsub(v2_writes, w1);
        tb_vals[13] = wsub(v2_patches, p1);
        tb_vals[14] = wsub(v2_patchno, e1);
        tb_print(m);
        m = m + 1;
    }
    if merges >= 2 {
        tb_word(15);
        put_num(merges - 1);
        let v2 = 1;
        while v2 < 15 fuel 15 {
            tb_word(v2);
            put_num(tb_sum[v2]);
            v2 = v2 + 1;
        }
        put(10);
        flush();
    }
    return 0;
}
