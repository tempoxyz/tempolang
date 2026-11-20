// eng_open_bench: open an existing eng.tl datadir (store/eng.tl over
// eng_file.tl) and read its state root: the datadir's startup cost alone,
// for scripts/storage/startup.sh's eng mode (docs/ARCHITECTURE.md, "Storage
// scorecard"). Run it after dropping the page cache for a cold open.
//
//   eng_open_bench PATH [RAM_MIB]
// Prints: eng_open open_us=<open> root_us=<eng_root> peak_rss_mib=<n>
// rc=<eng_open's> root=<hex>; exit 0 iff the open succeeded.

var eo_path: [u8; 4096];
var eo_arg: [u8; 64];
var eo_ts: [u8; 16];
var eo_st: [u8; 256];
var eo_ru: [u8; 256];
var eo_root: [u8; 64];

fn eo_us() -> u64 {
    syscall6(228, 1, bufaddr(eo_ts), 0, 0, 0, 0);
    let p = bufaddr(eo_ts);
    return load64(p) * 1000000 + load64(p + 8) / 1000;
}

fn eo_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, eo_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (eo_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

var eo_words: [u8; 64] = "eng_open|open_us|root_us|peak_rss_mib|rc|root|";

// prints word k of eo_words
fn eo_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 64 fuel 64 {
        let c = eo_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else {
            if w == k {
                mv_put(c);
            }
        }
        i = i + 1;
    }
    return 0;
}

fn eo_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    eo_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(64);
    }
    let pl = argv(1, eo_path, 0, 4095);
    eo_path[pl] = 0;
    let ram = eo_argnum(2, 1024);
    // size the arena as eng_bench does, from the datadir file's size
    let fd = syscall6(2, bufaddr(eo_path), 0, 0, 0, 0, 0);
    if fd > 1000000 {
        exit(66);
    }
    syscall6(5, fd, bufaddr(eo_st), 0, 0, 0, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let disk = load64(bufaddr(eo_st) + 48) / 4096 + 8192;
    arena_reserve(1073741824 + 2 * ram * 128 * 4096 + disk * 64 + 536870912);
    let t0 = eo_us();
    let rc = eng_open(bufaddr(eo_path), ram);
    let t1 = eo_us();
    if rc == 0 {
        eng_root(bufaddr(eo_root));
    }
    let t2 = eo_us();
    syscall6(98, 0, bufaddr(eo_ru), 0, 0, 0, 0);
    eo_word(0);
    eo_kv(1, t1 - t0);
    eo_kv(2, t2 - t1);
    eo_kv(3, load64(bufaddr(eo_ru) + 32) / 1024);
    eo_kv(4, rc);
    mv_put(' ');
    eo_word(5);
    mv_put('=');
    mv_hexout(bufaddr(eo_root), 32);
    mv_put('\n');
    mv_flush();
    if rc == 0 {
        eng_close();
        return 0;
    }
    return 1;
}
@legacy;
