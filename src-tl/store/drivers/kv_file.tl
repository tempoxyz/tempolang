// kv_file.tl: kv.tl on a real file (filedisk.tl): load, reopen in a new
// process and verify, benchmark, and the writer of the kill test.
//
// Build: tlc build0 src-tl/rt.tl src-tl/store/filedisk.tl src-tl/store/kv.tl
//   src-tl/store/drivers/kv_file.tl -o kv_file
// Run: kv_file mode path [keys [batch [vlen [disk_mib [log_kib [pool [direct [ack]]]]]]]]
//   (defaults 100000 1000 32 64 4096 8000 0 0 0)
// mode 0 load: formats path (sd_init: a fresh zeroed file of disk_mib),
//   commits keys / batch batches of batch puts (block = commit number),
//   then one explicit kv_checkpoint, then fdatasync and close. With ack = 1 it prints
//   (and flushes) "acked <block>" after every kv_commit returns: the kill
//   test's writer. Prints puts/s, per-commit latency (avg, p50, p99, max,
//   in us, over commits that did not checkpoint; commits that had to
//   checkpoint first are counted apart), the final checkpoint's time and
//   fsync stats, all from CLOCK_MONOTONIC inside the process.
// mode 1 verify: attaches path as it is (sd_attach, same geometry), times
//   kv_open, then checks kv_verify() = 0, live = block * batch, every key
//   0..live-1 present with its exact value and 1000 keys past live absent.
//   Exits 0 when all hold, 2 when kv_open reports corruption (rc printed),
//   3 on any mismatch.
// ack = 2 is the kill test's canary: "acked" is printed 50 ms before
//   kv_commit is called, so a kill in that window must show a violation.
// direct = 1 opens the file O_DIRECT (filedisk sd_direct).
// Keys are kv_bench's: pseudo-random 32-byte words alternating tables 1
// and 2; value word 0 is the key index.

var kf_lbl: [u8; 400] = "kv_file|mode|keys|batch|direct|commits|checkpoints|load_ms|puts_per_s|commit_us_avg|commit_us_p50|commit_us_p99|commit_us_max|ckpt_commits|ckpt_commit_ms_avg|final_ckpt_ms|final_ckpt_pages|fsyncs|fsync_us_avg|mib_written|block|live|open_ms|verify|gets_ok|gets_bad|rc|vlen|height|";
var kf_arg: [u8; 4096];
var kf_key: u64;
var kf_ts: u64;

fn kf_now() -> u64 {
    if kf_ts == 0 {
        kf_ts = arena_alloc(16);
    }
    if syscall6(228, 1, kf_ts, 0, 0, 0, 0) != 0 {
        exit(88);
    }
    return load64(kf_ts) * 1000000000 + load64(kf_ts + 8);
}
var kf_val: u64;
var kf_tmp: u64;
var kf_vlen: u64;
var kf_ok: u64;
var kf_bad: u64;

fn kf_say(k: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < k fuel 400 {
        if kf_lbl[i] == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while kf_lbl[i] != '|' fuel 64 {
        put(kf_lbl[i]);
        i = i + 1;
    }
    return 0;
}

fn kf_kv(k: u64, v: u64) -> u64 {
    put(' ');
    kf_say(k);
    put('=');
    put_num(v);
    return 0;
}

fn kf_num(i: u64, dflt: u64) -> u64 {
    if i >= argc() {
        return dflt;
    }
    let n = argv(i, kf_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < n fuel 33 {
        let c = kf_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

fn kf_mkkey(i: u64) -> u64 {
    let w = 0;
    while w < 4 fuel 5 {
        store64(kf_key + w * 8, kv_mix(wadd(wmul(i, 4) + w, 0x7E3A9)));
        w = w + 1;
    }
    return 1 + (i & 1);
}

fn kf_mkval(i: u64) -> u64 {
    store64(kf_val, i);
    let w = 8;
    while w < 136 fuel 20 {
        store64(kf_val + w, kv_mix(wadd(i, wmul(7, w))));
        w = w + 8;
    }
    return 0;
}

// 1 when key i is present with its value (want 1) or absent (want 0).
fn kf_check(i: u64, want: u64) -> u64 {
    let t = kf_mkkey(i);
    let r = kv_get(t, kf_key, kf_tmp);
    let ok = 1;
    if want == 1 {
        if r != kf_vlen + 1 {
            ok = 0;
        } else {
            kf_mkval(i);
            let b = 0;
            while b < kf_vlen fuel 129 {
                if load8(kf_tmp + b) != load8(kf_val + b) {
                    ok = 0;
                }
                b = b + 1;
            }
        }
    } else {
        ok = r == 0;
    }
    if ok == 1 {
        kf_ok = kf_ok + 1;
    } else {
        kf_bad = kf_bad + 1;
    }
    return ok;
}

fn kf_acked(b: u64) -> u64 {
    put('a');
    put('c');
    put('k');
    put('e');
    put('d');
    put(' ');
    put_num(b);
    put(10);
    flush();
    return 0;
}

// Shell sort of n words at a.
fn kf_sort(a: u64, n: u64) -> u64 {
    let gap = 1;
    while gap * 3 + 1 < n fuel 64 {
        gap = gap * 3 + 1;
    }
    while gap > 0 fuel 64 {
        let i = gap;
        while i < n fuel SD_FUEL {
            let v = load64(a + i * 8);
            let j = i;
            while j >= gap && load64(a + (j - gap) * 8) > v fuel SD_FUEL {
                store64(a + j * 8, load64(a + (j - gap) * 8));
                j = j - gap;
            }
            store64(a + j * 8, v);
            i = i + 1;
        }
        gap = gap / 3;
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        exit(64);
    }
    let mode = kf_num(1, 0);
    sd_use_arg(2);
    let keys = kf_num(3, 100000);
    let batch = kf_num(4, 1000);
    kf_vlen = kf_num(5, 32);
    let disk = kf_num(6, 64) * 1048576;
    let log = kf_num(7, 4096) * 1024;
    let pool = kf_num(8, 8000);
    let direct = kf_num(9, 0);
    let ack = kf_num(10, 0);
    let defer = kf_num(11, 0);
    if kf_vlen > KV_VMAX || kf_vlen < 8 || batch == 0 || direct > 1 {
        exit(64);
    }
    kf_key = arena_alloc(64);
    kf_val = arena_alloc(192);
    kf_tmp = arena_alloc(192);
    sd_direct = direct;
    kv_config(disk, log, pool);
    if mode == 0 {
        sd_init(disk, 0);
        // defer: commits over a 200-node budget leave their checkpoint's tail
        // to filedisk's syncer (the node's mode), a forked process.
        if defer == 1 { kv_tune(200, 0); kv_defer_on(); }
        let rc = kv_open();
        if rc != 0 {
            exit(65);
        }
        let ncom = keys / batch;
        let lat = arena_alloc(ncom * 8 + 8);
        let nlat = 0;
        let nck = 0;
        let ck_ns = 0;
        let t0 = kf_now();
        let c = 0;
        while c < ncom fuel SD_FUEL {
            let i = 0;
            while i < batch fuel SD_FUEL {
                let k = c * batch + i;
                let t = kf_mkkey(k);
                kf_mkval(k);
                kv_put(t, kf_key, kf_val, kf_vlen);
                i = i + 1;
            }
            if ack == 2 {
                // Canary: acknowledge, then wait 50 ms before the commit
                // even reaches the OS.
                kf_acked(c + 1);
                store64(kf_tmp, 0);
                store64(kf_tmp + 8, 50000000);
                syscall6(35, kf_tmp, 0, 0, 0, 0, 0);
            }
            let cks = kv_n_checkpoints;
            let ta = kf_now();
            kv_commit(c + 1);
            let dt = kf_now() - ta;
            if kv_n_checkpoints != cks {
                nck = nck + 1;
                ck_ns = ck_ns + dt;
            } else {
                store64(lat + nlat * 8, dt);
                nlat = nlat + 1;
            }
            if ack == 1 {
                kf_acked(c + 1);
            }
            c = c + 1;
        }
        let load_ns = kf_now() - t0;
        let pg0 = kv_n_pages;
        let tc = kf_now();
        kv_checkpoint();
        let fck = kf_now() - tc;
        let fpages = kv_n_pages - pg0;
        let sumlat = 0;
        let j = 0;
        while j < nlat fuel SD_FUEL {
            sumlat = sumlat + load64(lat + j * 8);
            j = j + 1;
        }
        kf_sort(lat, nlat);
        let fs = sd_fsyncs;
        sd_fsync();
        syscall6(3, sd_fd, 0, 0, 0, 0, 0);
        kf_say(0);
        kf_kv(1, 0);
        kf_kv(2, ncom * batch);
        kf_kv(3, batch);
        kf_kv(27, kf_vlen);
        kf_kv(4, direct);
        kf_kv(5, kv_n_commits);
        kf_kv(6, kv_n_checkpoints);
        kf_kv(28, kv_height);
        kf_kv(7, load_ns / 1000000);
        kf_kv(8, ncom * batch * 1000 / (load_ns / 1000000 + 1));
        if nlat > 0 {
            kf_kv(9, sumlat / nlat / 1000);
            kf_kv(10, load64(lat + (nlat / 2) * 8) / 1000);
            kf_kv(11, load64(lat + (nlat * 99 / 100) * 8) / 1000);
            kf_kv(12, load64(lat + (nlat - 1) * 8) / 1000);
        }
        kf_kv(13, nck);
        if nck > 0 {
            kf_kv(14, ck_ns / nck / 1000000);
        }
        kf_kv(15, fck / 1000000);
        kf_kv(16, fpages);
        kf_kv(17, fs);
        kf_kv(19, sd_bytes_written / 1048576);
        put(10);
        flush();
        return 0;
    }
    if mode == 1 {
        sd_attach(disk);
        let t0 = kf_now();
        let rc = kv_open();
        let open_ns = kf_now() - t0;
        if rc != 0 {
            kf_say(0);
            kf_kv(1, 1);
            kf_kv(26, rc);
            put(10);
            flush();
            exit(2);
        }
        let vr = kv_verify();
        let live = kv_block * batch;
        let i = 0;
        while i < live fuel SD_FUEL {
            kf_check(i, 1);
            i = i + 1;
        }
        i = 0;
        while i < 1000 fuel 1001 {
            kf_check(live + i, 0);
            i = i + 1;
        }
        let good = vr == 0 && kf_bad == 0 && kv_live == live;
        kf_say(0);
        kf_kv(1, 1);
        kf_kv(20, kv_block);
        kf_kv(21, kv_live);
        kf_kv(22, open_ns / 1000000);
        kf_kv(23, vr);
        kf_kv(24, kf_ok);
        kf_kv(25, kf_bad);
        kf_kv(28, kv_height);
        put(10);
        flush();
        if good == 0 {
            exit(3);
        }
        return 0;
    }
    exit(64);
    return 0;
}
@legacy;
