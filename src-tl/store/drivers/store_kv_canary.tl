// KV exact-key canary for src-tl/store/kv.tl: keys that are prefixes of
// each other stay distinct. Commit 1 writes 4f, 5030, 503012, 51 (and 300
// filler keys so the tree has internal pages); commit 2 inserts 50, a
// prefix of two stored keys. Then 50 and 5030 must both read back their
// own values, a seek to 50 must land exactly on 50 (not on the stored key
// that merely starts with it), and the cursor must walk 50, 5030, 503012,
// 51 in order. Prints "kv_seek ok checks=.." or "kv_seek FAIL ..." and
// exits 0 iff every check passed.

var kc_checks: u64;
var kc_bad: u64;
var kc_k: u64;
var kc_v: u64;
var kc_d: u64;

fn kc_check(ok: u64, step: u64) -> u64 {
    kc_checks = kc_checks + 1;
    if ok == 1 {
        return 0;
    }
    if kc_bad < 10 {
        put('k'); put('v'); put('_'); put('s'); put('e'); put('e'); put('k');
        put(' '); put('F'); put('A'); put('I'); put('L'); put(' ');
        put('s'); put('t'); put('e'); put('p'); put('=');
        put_num(step);
        put('\n');
    }
    kc_bad = kc_bad + 1;
    return 0;
}

// Key bytes (big-endian, up to 3) of x with n bytes, at kc_k.
fn kc_key(x: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 8 {
        store8(kc_k + i, (x >> (8 * (n - 1 - i))) & 255);
        i = i + 1;
    }
    return kc_k;
}

fn kc_put(x: u64, n: u64, val: u64) -> u64 {
    store8(kc_v, val);
    kv_putk(1, kc_key(x, n), n, kc_v, 1);
    return 0;
}

// Value byte of key x (n bytes), or 0 when absent.
fn kc_get(x: u64, n: u64) -> u64 {
    if kv_getk(1, kc_key(x, n), n, kc_d) != 2 {
        return 0;
    }
    return load8(kc_d);
}

// The cursor is at key x of n bytes.
fn kc_at(x: u64, n: u64) -> u64 {
    if kv_cur_klen() != n {
        return 0;
    }
    kv_cur_key(kc_d);
    let i = 0;
    while i < n fuel 8 {
        if load8(kc_d + i) != ((x >> (8 * (n - 1 - i))) & 255) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn main() -> u64 {
    kc_k = arena_alloc(128);
    kc_v = arena_alloc(64);
    kc_d = arena_alloc(2048);
    kv_config(8388608, KV_LOG_DEF, 512);
    kv_init();
    sd_init(8388608, 1);
    kv_open();
    kc_put(0x4f, 1, 'd');
    kc_put(0x5030, 2, 'a');
    kc_put(0x503012, 3, 'b');
    kc_put(0x51, 1, 'c');
    let i = 0;
    while i < 300 fuel 300 {
        kc_put(0x600000 + i * 7, 3, 'f');
        i = i + 1;
    }
    kv_commit(1);
    kc_put(0x50, 1, 'e');
    kv_commit(2);
    kc_check(kc_get(0x50, 1) == 'e', 1);
    kc_check(kc_get(0x5030, 2) == 'a', 2);
    kc_check(kc_get(0x503012, 3) == 'b', 3);
    kc_check(kc_get(0x5031, 2) == 0, 4);
    kc_check(kv_seekk(1, kc_key(0x50, 1), 1) == 1, 5);
    kc_check(kc_at(0x50, 1), 6);
    kc_check(kv_next() == 1, 7);
    kc_check(kc_at(0x5030, 2), 8);
    kc_check(kv_next() == 1, 9);
    kc_check(kc_at(0x503012, 3), 10);
    kc_check(kv_next() == 1, 11);
    kc_check(kc_at(0x51, 1), 12);
    kc_check(kv_seekk(1, kc_key(0x5030, 2), 2) == 1, 13);
    kc_check(kc_at(0x5030, 2), 14);
    // The whole table: 4 + 1 + 300 keys, strictly increasing.
    let n = 0;
    let ok = kv_seekk(1, kc_k, 0);
    while ok == 1 fuel 1000 {
        n = n + 1;
        ok = kv_next();
    }
    kc_check(n == 305, 15);
    put('k'); put('v'); put('_'); put('s'); put('e'); put('e'); put('k'); put(' ');
    if kc_bad == 0 {
        put('o'); put('k');
    } else {
        put('F'); put('A'); put('I'); put('L');
    }
    put(' '); put('c'); put('h'); put('e'); put('c'); put('k'); put('s'); put('=');
    put_num(kc_checks);
    put('\n');
    flush();
    if kc_bad == 0 {
        return 0;
    }
    return 1;
}
@legacy;
