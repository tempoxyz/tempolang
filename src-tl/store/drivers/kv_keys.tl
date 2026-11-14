// kv_keys.tl: model test of kv.tl variable-length keys and values (tests/store/kv_keys.sh).
const N = 400;
var g_keys: u64;
var g_klen: u64;
var g_tab: u64;
var g_has: u64;
var g_vl: u64;
var g_val: u64;
var g_st: u64;
var g_buf: u64;
var g_buf2: u64;
var g_bad: u64;
var g_arg: [u8; 16];

fn g_num(i: u64) -> u64 {
    let n = argv(i, g_arg, 0, 16);
    let v = 0;
    let j = 0;
    while j < n fuel 17 { v = v * 10 + (g_arg[j] - '0'); j = j + 1; }
    return v;
}

// memcmp-lexicographic of (ta, a, la) vs (tb, b, lb): 0 <, 1 =, 2 >
fn bcmp(ta: u64, a: u64, la: u64, tb: u64, b: u64, lb: u64) -> u64 {
    if ta < tb { return 0; }
    if ta > tb { return 2; }
    let i = 0;
    while i < la && i < lb fuel 70 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y { return 0; }
        if x > y { return 2; }
        i = i + 1;
    }
    if la == lb { return 1; }
    if la < lb { return 0; }
    return 2;
}

fn bad(code: u64) -> u64 {
    if g_bad < 10 { put('B'); put_num(code); put(10); }
    g_bad = g_bad + 1;
    return 0;
}

fn check() -> u64 {
    let live = 0;
    let i = 0;
    while i < N fuel 1000 {
        let r = kv_getk(load64(g_tab + i * 8), g_keys + i * 64, load64(g_klen + i * 8), g_buf);
        if load64(g_has + i * 8) == 1 {
            live = live + 1;
            let vl = load64(g_vl + i * 8);
            if r != vl + 1 { bad(1); } else {
                let j = 0;
                while j < vl fuel 1100 {
                    if load8(g_buf + j) != load8(g_val + i * 1024 + j) { bad(2); break; }
                    j = j + 1;
                }
            }
        } else if r != 0 { bad(3); }
        i = i + 1;
    }
    if live != kv_live { bad(4); }
    if kv_verify() != 0 { bad(5); }
    // cursor walk per table: strictly increasing by bytes, count
    let cnt = 0;
    let t = 1;
    while t < 4 fuel 5 {
        let ok = kv_seekk(t, g_buf2, 0);
        let pl = 9999;
        while ok == 1 fuel 100000 {
            let kl = kv_cur_klen();
            if kv_cur_key(g_buf) != kl { bad(6); }
            if pl != 9999 {
                if bcmp(t, g_buf2 + 128, pl, t, g_buf, kl) != 0 { bad(7); }
            }
            sd_copy(g_buf2 + 128, g_buf, 72);
            pl = kl;
            cnt = cnt + 1;
            ok = kv_next();
        }
        t = t + 1;
    }
    if cnt != kv_live { bad(8); }
    // random seeks against brute force
    let q = 0;
    while q < 200 fuel 300 {
        let pt = 1 + kvr_below(g_st, 3);
        let pl = kvr_below(g_st, 65);
        let j = 0;
        while j < pl fuel 70 { store8(g_buf2 + j, kvr_below(g_st, 3)); j = j + 1; }
        // brute: smallest model key in table pt that is >= probe
        let best = N;
        i = 0;
        while i < N fuel 1000 {
            if load64(g_has + i * 8) == 1 && load64(g_tab + i * 8) == pt {
                if bcmp(pt, g_keys + i * 64, load64(g_klen + i * 8), pt, g_buf2, pl) != 0 {
                    if best == N { best = i; } else if bcmp(pt, g_keys + i * 64, load64(g_klen + i * 8), pt, g_keys + best * 64, load64(g_klen + best * 8)) == 0 { best = i; }
                }
            }
            i = i + 1;
        }
        let ok = kv_seekk(pt, g_buf2, pl);
        if best == N { if ok != 0 { bad(9); } } else if ok != 1 { bad(10); } else {
            let kl = kv_cur_key(g_buf);
            if bcmp(pt, g_buf, kl, pt, g_keys + best * 64, load64(g_klen + best * 8)) != 1 { bad(11); }
            let vl = kv_cur_val(g_buf);
            if vl != load64(g_vl + best * 8) { bad(12); }
        }
        q = q + 1;
    }
    return 0;
}

// Args: [pool [budget [lazy]]] (kv_config pool slots, kv_tune).
fn main() -> u64 {
    sd_init(4194304, 7);
    if argc() > 1 {
        kv_config(KV_DISK, KV_LOG_DEF, g_num(1));
    }
    if argc() > 2 {
        let lz = 0;
        if argc() > 3 { lz = g_num(3); }
        kv_tune(g_num(2), lz);
    }
    kv_init();
    kv_open();
    g_keys = arena_alloc(N * 64);
    g_klen = arena_alloc(N * 8);
    g_tab = arena_alloc(N * 8);
    g_has = arena_alloc(N * 8);
    g_vl = arena_alloc(N * 8);
    g_val = arena_alloc(N * 1024);
    g_buf = arena_alloc(2048);
    g_buf2 = arena_alloc(2048);
    g_st = arena_alloc(8);
    kvr_seed(g_st, 42);
    let i = 0;
    while i < N fuel 1000 {
        // distinct (table, key): retry until unique
        let tries = 0;
        while tries < 100 fuel 101 {
            let kl = kvr_below(g_st, 65);
            if i % 4 == 0 { kl = 32; }
            store64(g_klen + i * 8, kl);
            store64(g_tab + i * 8, 1 + kvr_below(g_st, 3));
            let j = 0;
            while j < kl fuel 70 { store8(g_keys + i * 64 + j, kvr_below(g_st, 3)); j = j + 1; }
            let d = 0;
            let k = 0;
            while k < i fuel 1000 {
                if bcmp(load64(g_tab + i * 8), g_keys + i * 64, kl, load64(g_tab + k * 8), g_keys + k * 64, load64(g_klen + k * 8)) == 1 { d = 1; }
                k = k + 1;
            }
            if d == 0 { break; }
            tries = tries + 1;
        }
        i = i + 1;
    }
    let step = 0;
    while step < 6000 fuel 10000 {
        let k = kvr_below(g_st, N);
        let op = kvr_below(g_st, 10);
        if op < 7 {
            let vl = kvr_below(g_st, 1025);
            if op == 0 { vl = 1024; }
            let j = 0;
            while j < vl fuel 1100 { store8(g_val + k * 1024 + j, kvr_below(g_st, 256)); j = j + 1; }
            store64(g_vl + k * 8, vl);
            store64(g_has + k * 8, 1);
            if load64(g_klen + k * 8) == 32 && op == 1 {
                kv_put(load64(g_tab + k * 8), g_keys + k * 64, g_val + k * 1024, vl);
            } else {
                kv_putk(load64(g_tab + k * 8), g_keys + k * 64, load64(g_klen + k * 8), g_val + k * 1024, vl);
            }
        } else {
            store64(g_has + k * 8, 0);
            kv_delk(load64(g_tab + k * 8), g_keys + k * 64, load64(g_klen + k * 8));
        }
        if step % 7 == 6 { kv_commit(step); }
        if step % 500 == 499 { kv_commit(step); check(); }
        if step % 1300 == 1299 { kv_checkpoint(); }
        if step % 2100 == 2099 { kv_commit(step); kv_open(); check(); }
        step = step + 1;
    }
    kv_commit(99999);
    check();
    kv_checkpoint();
    kv_open();
    check();
    put('b'); put('a'); put('d'); put('='); put_num(g_bad); put(' '); put_num(kv_live); put(' '); put_num(kv_height);
    put(' '); put('e'); put('v'); put('='); put_num(kv_n_evict); put(' '); put('l'); put('d'); put('='); put_num(kv_n_loads);
    put(' '); put('b'); put('c'); put('='); put_num(kv_n_budget_ckpts); put(' '); put('c'); put('k'); put('='); put_num(kv_n_checkpoints); put(10);
    flush();
    if g_bad != 0 { return 1; }
    return 0;
}

@legacy;
