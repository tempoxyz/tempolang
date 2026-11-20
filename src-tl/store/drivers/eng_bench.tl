// eng_bench: bulk import through store/eng.tl into a real file
// (filedisk + eng_file.tl): a synthetic state-bloat shape, OWNERS - 1
// token accounts plus a nonce-ring account sharing N slot entries
// round-robin (raw slot keys big-endian counters, random non-zero values),
// streamed in that order (random in hashed order). Prints entries/s and
// bytes/entry (the file's allocated blocks), then reopens with eng_open,
// checks the root and samples slots; with N <= 200000 also checks the root
// against state_root.tl's from-scratch root. Also checks the datadir lock
// (a second flock fails while open).
//
//   eng_bench PATH N [RAM_MIB] [OWNERS] [LOG_MIB] [DUMP] [STATS]
// With DUMP (a TEMPOSB v1 state dump: blocks of a 40-byte header "TEMPOSB\0",
// version BE16 = 1, flags 0, address 20, pairs BE64, then pairs x (slot 32,
// value 32)), N and OWNERS are ignored: each block's address becomes an
// account (nonce 0, balance 0, empty code) and its pairs its slots; the
// checks are the reopen root and the lock, and peak RSS is printed.
// DUMP '-' is none. With STATS = 1 the reopened tree is walked and its bytes counted per
// table (eng_stats lines, below). Last line: eng_bench ... ok=1; exit 0
// iff ok.

var eb_words: [u8; 512] = "eng_bench|entries|owners|import_ms|finish_ms|entries_per_s|bytes_per_entry|file_mib|kv_commits|reopen_ms|ok|root_match|scratch_match|lock_held|rc|log_mib|ram_mib|peak_rss_mib|dump_blocks|root64|";
var eb_dump: [u8; 4096];
const EB_BUF = 4194304;
var eb_fd: u64;
var eb_buf: u64;
var eb_pos: u64;
var eb_len: u64;
var eb_eof: u64;

// The next n (<= 64) bytes of the dump, or 0 at its end.
fn eb_take(n: u64) -> u64 {
    if eb_len - eb_pos < n {
        let k = eb_len - eb_pos;
        let i = 0;
        while i < k fuel 64 {
            store8(eb_buf + i, load8(eb_buf + eb_pos + i));
            i = i + 1;
        }
        eb_pos = 0;
        eb_len = k;
        while eb_len < n && eb_eof == 0 fuel 1099511627776 {
            let r = syscall6(0, eb_fd, eb_buf + eb_len, EB_BUF - eb_len, 0, 0, 0);
            if r == 0 || r > EB_BUF {
                eb_eof = 1;
            } else {
                eb_len = eb_len + r;
            }
        }
        if eb_len < n {
            return 0;
        }
    }
    let p = eb_buf + eb_pos;
    eb_pos = eb_pos + n;
    return p;
}

// Import the dump; entries, or 0 on a bad dump.
fn eb_import_dump(w: u64) -> u64 {
    let cnt = 0;
    let blocks = 0;
    let i = 0;
    while i < 96 fuel 96 {
        store8(w + 64 + i, 0);
        i = i + 1;
    }
    st_keccak256(w + 64, 0, w + 128);
    while 1 == 1 fuel 1099511627776 {
        let h = eb_take(40);
        if h == 0 {
            break;
        }
        if load8(h) != 'T' || load8(h + 9) != 1 || load8(h + 8) != 0 {
            return 0;
        }
        let pairs = 0;
        i = 0;
        while i < 8 fuel 8 {
            pairs = (pairs << 8) | load8(h + 32 + i);
            i = i + 1;
        }
        i = 0;
        while i < 20 fuel 20 {
            store8(w + 160 + i, load8(h + 12 + i));
            i = i + 1;
        }
        if eng_bulk_account(w + 160, 0, w + 64, w + 128, 0) != 0 {
            return 0;
        }
        blocks = blocks + 1;
        let k = 0;
        while k < pairs fuel 1099511627776 {
            let e = eb_take(64);
            if e == 0 {
                return 0;
            }
            if eng_bulk_slot(w + 160, e, e + 32) != 0 {
                return 0;
            }
            k = k + 1;
        }
        cnt = cnt + pairs;
    }
    eb_blocks = blocks;
    return cnt;
}

var eb_blocks: u64;
var eb_st: [u8; 256];

fn eb_rss_mib(w: u64) -> u64 {
    syscall6(98, 0, w, 0, 0, 0, 0);
    return load64(w + 32) / 1024;
}
var eb_arg: [u8; 64];
var eb_path: [u8; 4096];
var eb_ts: [u8; 16];

fn eb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 512 fuel 512 {
        let c = eb_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        } else if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn eb_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    eb_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn eb_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, eb_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (eb_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn eb_us() -> u64 {
    syscall6(228, 1, bufaddr(eb_ts), 0, 0, 0, 0);
    let p = bufaddr(eb_ts);
    return load64(p) * 1000000 + load64(p + 8) / 1000;
}

fn eb_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn eb_be(dst: u64, v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(dst + 31 - i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// Entry i's value: never zero.
fn eb_val(dst: u64, i: u64) -> u64 {
    eb_be(dst, kv_mix(i + 0x9E3779B97F4A7C15) | 1);
    return 0;
}

var eb_addr: u64;
var eb_w: u64;

fn eb_owner_addr(o: u64) -> u64 {
    let a = eb_addr + 32 * o;
    let i = 0;
    while i < 20 fuel 20 {
        store8(a + i, (o * 37 + i * 11 + 1) & 255);
        i = i + 1;
    }
    return a;
}

// --- STATS (argument 7 = 1): where the bytes go. After the reopen, walk
// kv's tree from the root page on disk and count, per table, leaf and
// internal pages, entries, key, value and entry bytes (kv_esize: the 16-byte
// header and both 8-byte paddings) and the 2-byte directory slots; leaves
// hold one table each (the bulk build streams every table on its own), an
// internal page counts under the table of its first child's key. Prints one
// 'eng_stats' line per table and a total before the eng_bench line.

var eb_swords: [u8; 512] = "eng_stats|table|leaf_pages|internal_pages|entries|key_bytes|value_bytes|entry_bytes|dir_bytes|free_bytes|pages|hw_pages|log_bytes|";
var eb_sacc: u64;   // 16 tables x 10 words
var eb_sbuf: u64;   // KV_MAXH + 1 pages

fn eb_sword(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 512 fuel 512 {
        let c = eb_swords[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        } else if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn eb_skv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    eb_sword(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn eb_sadd(t: u64, f: u64, v: u64) -> u64 {
    let a = eb_sacc + (t * 10 + f) * 8;
    store64(a, load64(a) + v);
    return 0;
}

fn eb_swalk(pg: u64, h: u64, lvl: u64) -> u64 {
    if lvl > KV_MAXH || pg == 0 {
        exit(81);
    }
    let b = eb_sbuf + lvl * KV_PAGE;
    sd_read(kv_pgoff(pg), b, KV_PAGE);
    let n = kv_n(b);
    if h == 1 {
        if n == 0 {
            return 0;
        }
        let t = load64(b + kv_dir(b, 0)) & 15;
        eb_sadd(t, 0, 1);
        let i = 0;
        let used = 0;
        while i < n fuel 4096 {
            let e = b + kv_dir(b, i);
            let et = load64(e) & 15;
            eb_sadd(et, 2, 1);
            eb_sadd(et, 3, kv_klen(e));
            eb_sadd(et, 4, kv_vlen(e));
            eb_sadd(et, 5, kv_esize(e));
            eb_sadd(et, 6, 2);
            used = used + kv_esize(e) + 2;
            i = i + 1;
        }
        eb_sadd(t, 7, KV_PAGE - KV_PH - used);
        return 0;
    }
    let t = load64(kv_ikey(b, 0)) & 15;
    if n > 1 {
        t = load64(kv_ikey(b, 1)) & 15;
    }
    eb_sadd(t, 1, 1);
    eb_sadd(t, 7, KV_PAGE - KV_PH - n * KV_IE);
    let i = 0;
    while i < n fuel 64 {
        eb_swalk(load64(b + KV_PH + i * KV_IE), h - 1, lvl + 1);
        i = i + 1;
    }
    return 0;
}

fn eb_stats() -> u64 {
    eb_sacc = arena_alloc(16 * 10 * 8);
    eb_sbuf = arena_alloc((KV_MAXH + 1) * KV_PAGE);
    let i = 0;
    while i < 160 fuel 160 {
        store64(eb_sacc + i * 8, 0);
        i = i + 1;
    }
    eb_swalk(load64(kv_spg + kv_root * 8), kv_height, 0);
    let tot = 0;
    let t = 0;
    while t < 16 fuel 16 {
        let a = eb_sacc + t * 80;
        if load64(a) + load64(a + 8) > 0 {
            eb_sword(0);
            eb_skv(1, t);
            let f = 0;
            while f < 8 fuel 8 {
                eb_skv(2 + f, load64(a + f * 8));
                f = f + 1;
            }
            mv_put('\n');
            tot = tot + load64(a) + load64(a + 8);
        }
        t = t + 1;
    }
    eb_sword(0);
    eb_skv(10, tot);
    eb_skv(11, kv_hw);
    eb_skv(12, kv_log_size);
    mv_put('\n');
    mv_flush();
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        exit(64);
    }
    let pl = argv(1, eb_path, 0, 4095);
    eb_path[pl] = 0;
    let n = eb_argnum(2, 100000);
    let ram = eb_argnum(3, 1024);
    let owners = eb_argnum(4, 5);
    let log = eb_argnum(5, 256);
    let dump = 0;
    let dl = 0;
    if argc() > 6 {
        dl = argv(6, eb_dump, 0, 4095);
        eb_dump[dl] = 0;
    }
    // DUMP '-': none (so STATS can follow a synthetic run)
    if dl == 1 && eb_dump[0] == '-' {
        dl = 0;
    }
    if dl > 0 {
        eb_fd = syscall6(2, bufaddr(eb_dump), 0, 0, 0, 0, 0);
        if eb_fd > 1000000 {
            exit(66);
        }
        dump = 1;
        // size the datadir from the dump's size (64 B per entry)
        syscall6(5, eb_fd, bufaddr(eb_st), 0, 0, 0, 0);
        n = load64(bufaddr(eb_st) + 48) / 64;
        owners = 1;
    }
    let disk = (n * 1024 + log * 1048576 + 8388608) / 4096 + 8192;
    arena_reserve(1073741824 + 2 * ram * 128 * 4096 + disk * 64 + 536870912);
    eb_addr = arena_alloc(32 * owners);
    eb_w = arena_alloc(4096);
    let w = eb_w;
    eng_config(0, log);
    eng_config_ram(ram);
    let t0 = eb_us();
    let rc = eng_bulk_begin(bufaddr(eb_path), n + owners);
    if rc != 0 {
        eb_word(0);
        eb_kv(14, rc);
        mv_put('\n');
        mv_flush();
        return 1;
    }
    let o = 0;
    let i = 0;
    if dump == 1 {
        eb_buf = arena_alloc(EB_BUF);
        n = eb_import_dump(w);
        if n == 0 {
            rc = 99;
        }
        o = owners;
        i = n;
    }
    while o < owners fuel 1048576 {
        eb_be(w + 64, 0);
        eb_be(w + 96, 1000 + o);
        rc = rc | eng_bulk_account(eb_owner_addr(o), o, w + 96, w + 128, 0);
        o = o + 1;
    }
    while i < n fuel 1099511627776 {
        eb_be(w, i / owners);
        eb_val(w + 32, i);
        rc = rc | eng_bulk_slot(eb_addr + 32 * (i % owners), w, w + 32);
        i = i + 1;
    }
    let t1 = eb_us();
    rc = rc | eng_bulk_finish(0, 0, w + 256);
    let t2 = eb_us();
    eng_close();
    // the file's allocated bytes (fstat st_blocks * 512)
    let fd = syscall6(2, bufaddr(eb_path), 0, 0, 0, 0, 0);
    syscall6(5, fd, w + 1024, 0, 0, 0, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let bytes = load64(w + 1024 + 64) * 512;
    let t3 = eb_us();
    let orc = eng_open(bufaddr(eb_path), ram);
    let t4 = eb_us();
    eng_root(w + 288);
    let ok = 0;
    let rm = eb_eq(w + 256, w + 288, 32);
    if rc == 0 && orc == 0 && rm == 1 {
        ok = 1;
    }
    // the lock: another open file description cannot flock it
    let fd2 = syscall6(2, bufaddr(eb_path), 2, 0, 0, 0, 0);
    let held = 0;
    if syscall6(73, fd2, 6, 0, 0, 0, 0) != 0 {
        held = 1;
    }
    syscall6(3, fd2, 0, 0, 0, 0, 0);
    if held == 0 {
        ok = 0;
    }
    if eb_argnum(7, 0) == 1 && orc == 0 {
        eb_stats();
    }
    // sample slots
    let k = 0;
    while k < 1000 && k < n && dump == 0 fuel 1000 {
        let j = kv_mix(k) % n;
        eb_be(w, j / owners);
        eb_val(w + 64, j);
        if eng_slot(eb_addr + 32 * (j % owners), w, w + 32) != 1 || eb_eq(w + 32, w + 64, 32) == 0 {
            ok = 0;
        }
        k = k + 1;
    }
    let sm = 2;
    if n <= 200000 && dump == 0 {
        sr_init();
        sr_begin();
        o = 0;
        while o < owners fuel 1048576 {
            eb_be(w + 96, 1000 + o);
            sr_account(eb_addr + 32 * o, o, w + 96, w + 128);
            i = o;
            while i < n fuel 1099511627776 {
                eb_be(w, i / owners);
                eb_val(w + 32, i);
                sr_slot(w, w + 32);
                i = i + owners;
            }
            o = o + 1;
        }
        sr_root(w + 320);
        sm = eb_eq(w + 320, w + 256, 32);
        if sm == 0 {
            ok = 0;
        }
    }
    eng_close();
    eb_word(0);
    eb_kv(1, n);
    eb_kv(2, owners);
    eb_kv(15, log);
    eb_kv(16, ram);
    eb_kv(3, (t1 - t0) / 1000);
    eb_kv(4, (t2 - t1) / 1000);
    eb_kv(5, n * 1000000 / (t2 - t0 + 1));
    eb_kv(6, bytes / (n + 1));
    eb_kv(7, bytes / 1048576);
    eb_kv(8, eng_n_kvc);
    eb_kv(9, (t4 - t3) / 1000);
    eb_kv(14, rc * 100 + orc);
    eb_kv(11, rm);
    eb_kv(12, sm);
    eb_kv(13, held);
    eb_kv(17, eb_rss_mib(w + 2048));
    eb_kv(18, eb_blocks);
    eb_kv(10, ok);
    mv_put('\n');
    mv_flush();
    if ok == 1 {
        return 0;
    }
    return 1;
}
@legacy;
