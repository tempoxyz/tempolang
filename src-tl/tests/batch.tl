// batch: gen.tl's batched entries (g_batch_op) against n single calls.
// For every op and many random record runs (random arguments and pool
// keys, random small cell values so requires fail at random records), runs
// the records one by one through the single entry until the first failure,
// then from the same store through the batched entry, and checks the
// failing index, the failing record's error and every cell agree; it
// requires runs where the failure falls strictly inside the batch.
// argv[1] = 1 instead benches op 0 (transfer of examples/tip20_core.tl,
// from pool 1 to pool 2, amount 1): ns per record single (call2 per record
// from tl0) and batched, min over runs, in hundredths of a ns.
//
// Each run's store comes from dst/main.tl's TIP-20 environment (env_init,
// init_roles, redraw_externs) over random small cells, so it covers both
// examples/tip20_core.tl and examples/tip20.tl: bool cells are 0 or 1, and
// cells whose values key other cells (role_admins) hold pool values, as
// native_key needs.
//
// Built from rt.tl u256.tl num.tl lex.tl parse.tl interp.tl x86.tl gen.tl
// dst/rng.tl dst/store.tl dst/native.tl dst/modes.tl dst/main.tl and this
// file. stdin: the program. Prints "batch: runs=R mid=M fail=F ok" or the
// bench line; exits 1 on a mismatch, 2 when an op that opens with a
// require never fails, or one that fails never fails strictly inside a
// batch (printing "batch: no mid-batch failure op=O").

const BT_MAXN = 64;
const BT_RUNS = 400;
var bt_abuf: [u8; 64];
var bt_ts: [u8; 16];
var bt_lit: [u8; 128] = "batch: runs= mid= fail= ok BATCH MISMATCH op= bench: ns/rec*100 single= batched=batch: no mid-batch failure op=";
var bt_key: [u64; MAX_STATES];

fn bt_txt(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 128 {
        put(bt_lit[o + i]);
        i = i + 1;
    }
    return 0;
}

fn bt_now() -> u64 {
    if syscall6(228, 1, bufaddr(bt_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(bt_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn bt_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n / 8 fuel 4000000 {
        store64(d + i * 8, load64(s + i * 8));
        i = i + 1;
    }
    return 0;
}

fn bt_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n / 8 fuel 4000000 {
        if load64(a + i * 8) != load64(b + i * 8) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bt_bad(op: u64, r: u64) -> u64 {
    bt_txt(27, 18);
    put_num(op);
    put(' ');
    put_num(r);
    put(10);
    flush();
    exit(1);
    return 0;
}

// The states whose cell values key other cells (KEY_CELL in some op's
// slot keys): their cells must hold pool values.
fn bt_key_states() -> u64 {
    let k = 0;
    while k < n_ops * DST_MAX_SLOTS fuel 4096 {
        let j = 0;
        while j < 2 fuel 2 {
            let x = dst_sl_k0[k];
            if j == 1 {
                x = dst_sl_k1[k];
            }
            if x != NO_KEY && x >= KEY_CELL {
                bt_key[(x - KEY_CELL) / 8] = 1;
            }
            j = j + 1;
        }
        k = k + 1;
    }
    return 0;
}

// Random small values in every cell (limb 0 below 8, some zero), bools 0
// or 1, key states pool values; then the environment over them.
fn bt_rand_store() -> u64 {
    let i = 0;
    while i < n_states * DST_POOL * DST_POOL fuel 18432 {
        let p = dst_cells + i * 32;
        let v = i / (DST_POOL * DST_POOL);
        store64(p, rng_below(8));
        // Scalars (supplies, caps) get (1 + state) * 2^64 more, so unchecked
        // arithmetic on them never wraps (gen.tl traps on that, as the
        // invariants rule it out) and a later-declared bound (supply_cap)
        // stays above an earlier one (total_supply).
        if st_kind[v] == 0 {
            store64(p + 8, 1 + v);
        } else {
            store64(p + 8, 0);
        }
        store64(p + 16, 0);
        store64(p + 24, 0);
        if st_bool[v] {
            store64(p, rng_below(4) == 0);
            store64(p + 8, 0);
        } else if bt_key[v] {
            let q = rng_below(DST_POOL);
            store64(p, limb[(SL_POOL + q) * 4]);
            store64(p + 8, limb[(SL_POOL + q) * 4 + 1]);
            store64(p + 16, limb[(SL_POOL + q) * 4 + 2]);
            store64(p + 24, limb[(SL_POOL + q) * 4 + 3]);
        }
        i = i + 1;
    }
    // dst/main.tl's environment writes the interpreter's table too: empty
    // it so it never grows across runs.
    interp_reset();
    if rng_below(4) != 0 {
        init_roles();
    }
    redraw_externs();
    return 0;
}

// Random arguments: a pool index per argument (its key) and a value that is
// that pool entry, a small amount or a random u128.
fn bt_rand_args(op: u64) -> u64 {
    let j = 0;
    while j < op_np[op] fuel 8 {
        let pi = rng_below(DST_POOL - 1);
        dst_argi[j] = pi;
        let c = rng_below(4);
        if c < 2 {
            u_copy(SL_ARG0 + j, SL_POOL + pi);
        } else if c == 2 {
            u_set(SL_ARG0 + j, rng_below(6), 0, 0, 0);
        } else {
            // Above the 2^64-scale scalars, below max_u128 (supply caps).
            rng_u128(SL_ARG0 + j);
        }
        j = j + 1;
    }
    return 0;
}

fn bt_check() -> u64 {
    let sz = n_states * DST_POOL * DST_POOL * 32;
    let s0 = arena_alloc(sz);
    let sa = arena_alloc(sz);
    let recs = arena_alloc(BT_MAXN * (8 * DST_MAX_SLOTS + 256));
    let runs = 0;
    let mid = 0;
    let fails = 0;
    let op = 0;
    while op < n_ops fuel DST_MAX_OPS {
        let mid0 = mid;
        let fails0 = fails;
        let t = 0;
        while t < BT_RUNS fuel BT_RUNS {
            bt_rand_store();
            let n = 1 + rng_below(BT_MAXN);
            let st = dst_stride(op);
            let r = 0;
            while r < n fuel BT_MAXN {
                bt_rand_args(op);
                native_fill(op, recs + r * st);
                r = r + 1;
            }
            bt_copy(s0, dst_cells, sz);
            // n single calls, stopping at the first failure.
            let fa = n;
            let ea = 0;
            r = 0;
            while r < n && fa == n fuel BT_MAXN {
                let e = native_one(op, recs + r * st);
                if e != 0 {
                    fa = r;
                    ea = e;
                }
                r = r + 1;
            }
            bt_copy(sa, dst_cells, sz);
            bt_copy(dst_cells, s0, sz);
            let fb = native_batch(op, recs, n);
            if fb != fa || bt_eq(sa, dst_cells, sz) == 0 {
                bt_bad(op, t);
            }
            if fb < n {
                fails = fails + 1;
                if fb > 0 {
                    mid = mid + 1;
                }
                if native_one(op, recs + fb * st) != ea || bt_eq(sa, dst_cells, sz) == 0 {
                    bt_bad(op, t);
                }
            }
            runs = runs + 1;
            t = t + 1;
        }
        // An op that opens with a require must fail somewhere, and an op
        // that fails must fail strictly inside a batch somewhere.
        let req = op_body[op] != NIL && sk[op_body[op]] == 0;
        if (req && fails == fails0) || (fails != fails0 && mid == mid0) {
            bt_txt(80, 31);
            put_num(op);
            put(10);
            flush();
            exit(2);
        }
        op = op + 1;
    }
    bt_txt(0, 12);
    put_num(runs);
    bt_txt(12, 5);
    put_num(mid);
    bt_txt(17, 6);
    put_num(fails);
    bt_txt(23, 3);
    put(10);
    flush();
    return 0;
}

fn bt_bench(n: u64, runs: u64) -> u64 {
    let op = 0;
    let v = 0;
    while v < n_states fuel 64 {
        store64(cell_addr(v, 1, 0), 0x4000000000000000);
        v = v + 1;
    }
    let j = 0;
    while j < op_np[op] fuel 8 {
        dst_argi[j] = 1 + (j & 1);
        u_copy(SL_ARG0 + j, SL_POOL + 1 + (j & 1));
        j = j + 1;
    }
    if op_np[op] > 2 {
        u_set(SL_ARG0 + op_np[op] - 1, 1, 0, 0, 0);
    }
    let st = dst_stride(op);
    let recs = arena_alloc(n * st);
    let r = 0;
    while r < n fuel 100000000 {
        native_fill(op, recs + r * st);
        r = r + 1;
    }
    let f = dst_code + dst_op_off[op];
    let aoff = 8 * dst_op_ns[op];
    let smin = 0xffffffffffffffff;
    let bmin = 0xffffffffffffffff;
    let k = 0;
    while k < runs fuel 1000 {
        let t0 = bt_now();
        r = 0;
        while r < n fuel 100000000 {
            let p = recs + r * st;
            if call2(f, p, p + aoff) != 0 {
                exit(96);
            }
            r = r + 1;
        }
        let ts = (bt_now() - t0) * 100 / n;
        let t1 = bt_now();
        if native_batch(op, recs, n) != n {
            exit(97);
        }
        let tb = (bt_now() - t1) * 100 / n;
        if ts < smin {
            smin = ts;
        }
        if tb < bmin {
            bmin = tb;
        }
        k = k + 1;
    }
    bt_txt(46, 25);
    put_num(smin);
    bt_txt(71, 9);
    put_num(bmin);
    put(10);
    flush();
    return 0;
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    pool_init();
    interp_init();
    load_gen();
    map_code();
    find_names();
    env_init();
    bt_key_states();
    rng_seed(0xba7c4);
    let mode = 0;
    if argc() > 1 {
        mode = argv(1, bt_abuf, 0, 64);
        mode = bt_abuf[0] - '0';
    }
    if mode == 1 {
        let n = 1000;
        let runs = 200;
        bt_bench(n, runs);
        return 0;
    }
    bt_check();
    return 0;
}
@legacy;
