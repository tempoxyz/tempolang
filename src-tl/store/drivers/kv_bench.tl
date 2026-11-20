// kv_bench.tl: kv.tl at scale on the simulated disk.
//
// Build: tlc build0 src-tl/rt.tl src-tl/store/kv_rng.tl
//   src-tl/store/simdisk.tl src-tl/store/kv.tl src-tl/store/drivers/kv_bench.tl
// Run: kv_bench [keys [batch [vlen [mode [disk_mib [log_mib [pool [upd [gap [canary [path]]]]]]]]]]]
//   (defaults 1000000 1000 32 1 320 16 40000 keys 100000 0); path: the
//   device file when built with filedisk.tl instead of simdisk.tl (every
//   commit then ends in a real fdatasync; mode 3's power losses become
//   process crashes: writes issued before the crash point stay); gap: mode 3
//   schedules each power loss at a random disk op 1..gap ahead (keep it
//   above a checkpoint's page count, or no checkpoint can finish);
//   canary: kv_canary (mode 3 must then report a violation, exit 3).
// Keys are pseudo-random 32-byte words (like keccak hashes), alternating
// between tables 1 (HashedAccounts) and 2 (HashedStorages); value word 0 is
// the key index. Commits hold batch puts, block = commit number.
// mode 0: load keys. 1: load, then upd random updates of existing keys.
// 2: load, checkpoint, restart (kv_open on the durable image), verify.
// 4: as 2, but the restart opens lazily (kv_tune(0, 1): no full scan).
// 3: load with crashes: every few thousand disk ops a power loss hits
//    (simdisk fault model), recovery must hold exactly commits 1..k with
//    k in {acked, acked + 1}, live = k * batch, kv_verify() = 0, sampled
//    gets present / absent; loading resumes from commit k + 1.
// Every mode ends with kv_verify() (tree invariants plus a full cursor
// walk of every table) and sampled kv_get checks. Wall time is measured
// outside (the language has no clock).

var kb_lbl: [u8; 512] = "kv_bench|mode|keys|batch|vlen|live|commits|checkpoints|pages_written|ckpt_pages_max|wal_bytes|height|pool_used|disk_pages_used|verify|gets_ok|gets_bad|crashes|survived|violations|reopen_rc|upd|load_ms|upd_ms|ckpt_ms|reopen_ms|verify_ms|evictions|loads|fsyncs|load_cpu_ms|upd_cpu_ms|reopen_cpu_ms|evict_steps|spills|";
var kb_arg: [u8; 32];
var kb_key: u64;
var kb_val: u64;
var kb_tmp: u64;
var kb_rng: u64;
var kb_vlen: u64;
var kb_batch: u64;
var kb_gets_ok: u64;
var kb_gets_bad: u64;
var kb_crashes: u64;
var kb_survived: u64;
var kb_violations: u64;
var kb_gap: u64;
var kb_ts: [u8; 16];

// Milliseconds of clock c (clock_gettime): 1 monotonic, 2 this
// process's CPU time (the Hand is shared: wall time includes waiting).
fn kb_clk(c: u64) -> u64 {
    if syscall6(228, c, bufaddr(kb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(kb_ts);
    return load64(p) * 1000 + load64(p + 8) / 1000000;
}

fn kb_ms() -> u64 { return kb_clk(1); }
fn kb_cpu() -> u64 { return kb_clk(2); }

fn kb_say(k: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < k fuel 512 {
        if kb_lbl[i] == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while kb_lbl[i] != '|' fuel 64 {
        put(kb_lbl[i]);
        i = i + 1;
    }
    return 0;
}

fn kb_kv(k: u64, v: u64) -> u64 {
    put(' ');
    kb_say(k);
    put('=');
    put_num(v);
    return 0;
}

fn kb_arg_num(i: u64, dflt: u64) -> u64 {
    if i >= argc() {
        return dflt;
    }
    let n = argv(i, kb_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < n fuel 33 {
        let c = kb_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

// Key i at kb_key; its table.
fn kb_mkkey(i: u64) -> u64 {
    let w = 0;
    while w < 4 fuel 5 {
        store64(kb_key + w * 8, kv_mix(wadd(wmul(i, 4) + w, 0x7E3A9)));
        w = w + 1;
    }
    return 1 + (i & 1);
}

fn kb_mkval(i: u64, ver: u64) -> u64 {
    store64(kb_val, i);
    let w = 8;
    while w < 136 fuel 20 {
        store64(kb_val + w, kv_mix(wadd(i, wmul(ver + 1, w))));
        w = w + 8;
    }
    return 0;
}

fn kb_put(i: u64, ver: u64) -> u64 {
    let t = kb_mkkey(i);
    kb_mkval(i, ver);
    kv_put(t, kb_key, kb_val, kb_vlen);
    return 0;
}

// 1 when key i is present (want = 1) or absent (want = 0) as expected.
fn kb_get(i: u64, want: u64) -> u64 {
    let t = kb_mkkey(i);
    let r = kv_get(t, kb_key, kb_tmp);
    let ok = 0;
    if want == 1 {
        ok = r == kb_vlen + 1 && (kb_vlen < 8 || load64(kb_tmp) == i);
    } else {
        ok = r == 0;
    }
    if ok {
        kb_gets_ok = kb_gets_ok + 1;
    } else {
        kb_gets_bad = kb_gets_bad + 1;
    }
    return ok;
}

fn kb_sample(nlive: u64, absent_from: u64) -> u64 {
    let ok = 1;
    let j = 0;
    while j < 2000 fuel 2001 {
        if nlive > 0 {
            ok = ok & kb_get(kvr_below(kb_rng, nlive), 1);
        }
        ok = ok & kb_get(absent_from + kvr_below(kb_rng, 1000), 0);
        j = j + 1;
    }
    return ok;
}

fn main() -> u64 {
    let keys = kb_arg_num(1, 1000000);
    kb_batch = kb_arg_num(2, 1000);
    kb_vlen = kb_arg_num(3, 32);
    let mode = kb_arg_num(4, 1);
    let disk = kb_arg_num(5, 320) * 1048576;
    let log = kb_arg_num(6, 16) * 1048576;
    let pool = kb_arg_num(7, 40000);
    let upd = kb_arg_num(8, keys);
    kb_gap = kb_arg_num(9, 100000);
    let canary = kb_arg_num(10, 0);
    if kb_vlen > KV_VMAX || kb_batch == 0 {
        exit(64);
    }
    // The pool, the per-page arrays and the simulated disk (two copies)
    // outgrow the default 1 GiB arena.
    arena_reserve(1073741824 + 2 * pool * 4096 + (disk / 4096) * 64 + 2 * disk);
    kb_key = arena_alloc(64);
    kb_val = arena_alloc(192);
    kb_tmp = arena_alloc(192);
    kb_rng = arena_alloc(8);
    kvr_seed(kb_rng, 42);
    sd_use_arg(11);
    kv_config(disk, log, pool);
    kv_init();
    sd_init(disk, 7);
    kv_open();
    kv_canary = canary;
    let reopen = 0;
    let t0 = kb_ms();
    let c0 = kb_cpu();
    let c_load = 0;
    let c_upd = 0;
    let c_reopen = 0;
    let t_load = 0;
    let t_upd = 0;
    let t_ckpt = 0;
    let t_reopen = 0;
    let ncommits = keys / kb_batch;
    let c = 0;
    if mode == 3 {
        sd_crash_at = sd_ops + 1 + kvr_below(kb_rng, kb_gap);
    }
    while c < ncommits fuel 1099511627776 {
        let i = 0;
        while i < kb_batch fuel 1099511627776 {
            kb_put(c * kb_batch + i, 0);
            i = i + 1;
        }
        kv_commit(c + 1);
        if mode == 3 && sd_crashed == 1 {
            kb_crashes = kb_crashes + 1;
            sd_crash();
            let rc = kv_open();
            let k = kv_seq;
            let bad = rc != 0 || (k != c && k != c + 1) || kv_block != k || kv_live != k * kb_batch;
            if bad == 0 {
                bad = kv_verify() != 0 || kb_sample(k * kb_batch, k * kb_batch) == 0;
            }
            if bad {
                kb_violations = kb_violations + 1;
                put_num(kb_crashes);
                put(' ');
                put_num(rc);
                put(' ');
                put_num(c);
                put(' ');
                put_num(k);
                put(10);
                flush();
                exit(3);
            }
            kb_survived = kb_survived + 1;
            c = k;
            sd_crash_at = sd_ops + 1 + kvr_below(kb_rng, kb_gap);
        } else {
            c = c + 1;
        }
    }
    sd_crash_at = 0;
    t_load = kb_ms() - t0;
    c_load = kb_cpu() - c0;
    t0 = kb_ms();
    c0 = kb_cpu();
    if mode == 1 {
        let u = 0;
        let blk = ncommits;
        while u < upd fuel 1099511627776 {
            kb_put(kvr_below(kb_rng, ncommits * kb_batch), 1 + u);
            u = u + 1;
            if u % kb_batch == 0 {
                blk = blk + 1;
                kv_commit(blk);
            }
        }
    }
    t_upd = kb_ms() - t0;
    c_upd = kb_cpu() - c0;
    if mode == 2 || mode == 4 {
        t0 = kb_ms();
        kv_checkpoint();
        t_ckpt = kb_ms() - t0;
        sd_crash();
        // Mode 4 reopens lazily: no full scan, pages verified when read.
        kv_tune(0, mode == 4);
        t0 = kb_ms();
        c0 = kb_cpu();
        reopen = kv_open();
        t_reopen = kb_ms() - t0;
        c_reopen = kb_cpu() - c0;
    }
    t0 = kb_ms();
    let v = kv_verify();
    let t_vfy = kb_ms() - t0;
    kb_sample(ncommits * kb_batch, ncommits * kb_batch);
    kb_say(0);
    kb_kv(1, mode);
    kb_kv(2, keys);
    kb_kv(3, kb_batch);
    kb_kv(4, kb_vlen);
    kb_kv(5, kv_live);
    kb_kv(6, kv_n_commits);
    kb_kv(7, kv_n_checkpoints);
    kb_kv(8, kv_n_pages);
    kb_kv(9, kv_n_ckpt_max);
    kb_kv(10, kv_n_wal_bytes);
    kb_kv(11, kv_height);
    kb_kv(12, kv_pool_n - kv_nsfree);
    kb_kv(13, kv_hw - 1 - kv_nfree);
    kb_kv(14, v);
    kb_kv(15, kb_gets_ok);
    kb_kv(16, kb_gets_bad);
    kb_kv(17, kb_crashes);
    kb_kv(18, kb_survived);
    kb_kv(19, kb_violations);
    kb_kv(20, reopen);
    kb_kv(21, upd);
    kb_kv(22, t_load);
    kb_kv(23, t_upd);
    kb_kv(24, t_ckpt);
    kb_kv(25, t_reopen);
    kb_kv(26, t_vfy);
    kb_kv(27, kv_n_evict);
    kb_kv(28, kv_n_loads);
    kb_kv(29, sd_fsyncs);
    kb_kv(30, c_load);
    kb_kv(31, c_upd);
    kb_kv(32, c_reopen);
    kb_kv(33, kv_n_esteps);
    kb_kv(34, kv_n_spills);
    put(10);
    flush();
    if v != 0 || kb_gets_bad != 0 || reopen != 0 {
        return 1;
    }
    return 0;
}

@legacy;
