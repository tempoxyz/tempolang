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
//   eng_bench PATH N [RAM_MIB] [OWNERS] [LOG_MIB]
// Last line: eng_bench ... ok=1; exit 0 iff ok.

var eb_words: [u8; 512] = "eng_bench|entries|owners|import_ms|finish_ms|entries_per_s|bytes_per_entry|file_mib|kv_commits|reopen_ms|ok|root_match|scratch_match|lock_held|rc|log_mib|ram_mib|";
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
    while o < owners fuel 1048576 {
        eb_be(w + 64, 0);
        eb_be(w + 96, 1000 + o);
        rc = rc | eng_bulk_account(eb_owner_addr(o), o, w + 96, w + 128, 0);
        o = o + 1;
    }
    let i = 0;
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
    // sample slots
    let k = 0;
    while k < 1000 && k < n fuel 1000 {
        let j = kv_mix(k) % n;
        eb_be(w, j / owners);
        eb_val(w + 64, j);
        if eng_slot(eb_addr + 32 * (j % owners), w, w + 32) != 1 || eb_eq(w + 32, w + 64, 32) == 0 {
            ok = 0;
        }
        k = k + 1;
    }
    let sm = 2;
    if n <= 200000 {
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
    eb_kv(10, ok);
    mv_put('\n');
    mv_flush();
    if ok == 1 {
        return 0;
    }
    return 1;
}
@legacy;
