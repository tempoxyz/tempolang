// tlbench in tl0: ns per transfer on a tl-ledger program (examples/
// tip20_core.tl) through the tl0 interpreter (src-tl/interp.tl) and through
// the x86-64 code gen.tl emits, mapped with mmap/mprotect and called with
// call2 (src-tl/dst/native.tl, which compiles the program with gen.tl in
// the same process). The port of src/bin/tlbench.rs, with no
// Rust involved: scripts/bench.sh builds it with the seed tl0c.
//
// Built from rt.tl u256.tl num.tl lex.tl parse.tl interp.tl x86.tl gen.tl
// dst/native.tl bench/tlbench.tl. stdin: the program's source.
// argv: [n_interp [n_native [runs [n_harness]]]], defaults 500000,
// 50000000, 7 and n_native / 10 + 1: each run about 0.5 s on a current x86.
//
// Workload (as tlbench.rs): set_supply_cap(max_u128), mint 2^100 to each of
// the 8 addresses 0x1001..0x1008, then a fixed cycle of 4096 transfers
// [pool[i % 8], pool[(i / 8) % 8], 1 + i % 1000] (1 in 8 with from == to).
// Each side runs its runs back to back, continuing the cycle.
//
// Sides: "interp" is interp_call per transfer; "native" is the machine code
// called with cell pointers and arguments resolved ahead of time (tlbench.rs's
// x86 raw call); "harness" resolves the cells per call through native_run
// (tlbench.rs's x86 harness). Checks: every transfer returns ok; before
// timing, runs * n_interp transfers on the raw store and on a harness store
// give the same balances, which must equal the interpreter's after its
// timed runs (the same transfers). Prints a line per side and finally
// "tlbench: interp_ns median=X min=Y max=Z native_ns median=A min=B max=C runs=R"
// with ns per transfer to one decimal.

const TB_POOL = 8;
const TB_CYCLE = 4096;
const TB_MAX_RUNS = 64;
// Limb slots past interp.tl's (65536..65565); num.tl uses 65599.
const TB_ADDR = 65570;
const TB_X = 65578;
const TB_Y = 65579;
const SL_ARG0 = 65584;

var tb_abuf: [u8; 64];
var ts: [u8; 16];
var tb_lit: [u8; 32] = "transfermintset_supply_cap";
var tb_times: [u64; TB_MAX_RUNS];
var tb_med: u64;
var tb_min: u64;
var tb_max: u64;
var dst_cells: u64;
var tb_calls: u64;
var tb_raw: u64;
var tb_ns: u64;
var tb_store_raw: u64;
var tb_store_h: u64;
var tb_store_i: u64;
var tb_transfer: u64;
var tb_mint: u64;
var tb_cap: u64;
var tb_balance: u64;

fn cell_addr(v: u64, a: u64, b: u64) -> u64 {
    return dst_cells + ((v * TB_POOL + a) * TB_POOL + b) * 32;
}

fn now_ns() -> u64 {
    let r = syscall6(228, 1, bufaddr(ts), 0, 0, 0, 0);
    if r != 0 {
        exit(90);
    }
    let p = bufaddr(ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn arg_num(i: u64) -> u64 {
    let n = argv(i, tb_abuf, 0, 64);
    let v = 0;
    let k = 0;
    while k < n fuel 64 {
        let c = tb_abuf[k];
        if c != '_' {
            if c < '0' || c > '9' {
                exit(2);
            }
            v = v * 10 + c - '0';
        }
        k = k + 1;
    }
    return v;
}

// src[s..e] is tb_lit[o..o+n].
fn name_is(s: u64, e: u64, o: u64, n: u64) -> u64 {
    if e - s != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 32 {
        if src[s + i] != tb_lit[o + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn op_named(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if name_is(op_s[i], op_e[i], o, n) {
            return i;
        }
        i = i + 1;
    }
    exit(91);
    return 0;
}

fn state_balance() -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if st_e[i] - st_s[i] == 7 && src[st_s[i]] == 'b' && src[st_s[i] + 6] == 'e' {
            return i;
        }
        i = i + 1;
    }
    exit(92);
    return 0;
}

// Both sides' arguments: limb slots IS_ARG.. for the interpreter, SL_ARG0..
// and dst_argi for native_run.
fn set_args(np: u64, a0: u64, a1: u64, a2: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        limb[(IS_ARG + 0) * 4 + j] = limb[a0 * 4 + j];
        limb[(SL_ARG0 + 0) * 4 + j] = limb[a0 * 4 + j];
        if np > 1 {
            limb[(IS_ARG + 1) * 4 + j] = limb[a1 * 4 + j];
            limb[(SL_ARG0 + 1) * 4 + j] = limb[a1 * 4 + j];
        }
        if np > 2 {
            limb[(IS_ARG + 2) * 4 + j] = limb[a2 * 4 + j];
            limb[(SL_ARG0 + 2) * 4 + j] = limb[a2 * 4 + j];
        }
        j = j + 1;
    }
    return 0;
}

// Run op on the native store at dst_cells; trap on anything but ok.
fn native_ok(op: u64) -> u64 {
    if native_run(op) != 0 {
        exit(93);
    }
    return 0;
}

fn setup_native(store: u64) -> u64 {
    dst_cells = store;
    u_set(TB_X, U64_MAX, U64_MAX, 0, 0);
    set_args(1, TB_X, 0, 0);
    native_ok(tb_cap);
    u_set(TB_Y, 0, 68719476736, 0, 0);
    let i = 0;
    while i < TB_POOL fuel TB_POOL {
        dst_argi[0] = i;
        set_args(2, TB_ADDR + i, TB_Y, 0);
        native_ok(tb_mint);
        i = i + 1;
    }
    return 0;
}

fn setup_interp() -> u64 {
    u_set(TB_X, U64_MAX, U64_MAX, 0, 0);
    set_args(1, TB_X, 0, 0);
    if interp_call(tb_cap) != STOP_NONE {
        exit(94);
    }
    u_set(TB_Y, 0, 68719476736, 0, 0);
    let i = 0;
    while i < TB_POOL fuel TB_POOL {
        set_args(2, TB_ADDR + i, TB_Y, 0);
        if interp_call(tb_mint) != STOP_NONE {
            exit(94);
        }
        i = i + 1;
    }
    return 0;
}

// The cycle: 12 argument limbs per call at tb_calls, and for the raw side
// tb_ns cell pointers per call into tb_store_raw at tb_raw.
fn build_calls() -> u64 {
    tb_calls = arena_alloc(TB_CYCLE * 96);
    tb_ns = dst_op_ns[tb_transfer];
    tb_raw = arena_alloc(TB_CYCLE * 8 * (tb_ns + 1));
    dst_cells = tb_store_raw;
    let k = 0;
    while k < TB_CYCLE fuel TB_CYCLE {
        let a = k % TB_POOL;
        let b = (k / TB_POOL) % TB_POOL;
        let c = tb_calls + k * 96;
        store64(c, 0x1001 + a);
        store64(c + 32, 0x1001 + b);
        store64(c + 64, 1 + k % 1000);
        dst_argi[0] = a;
        dst_argi[1] = b;
        let i = 0;
        while i < tb_ns fuel DST_MAX_SLOTS {
            let s = tb_transfer * DST_MAX_SLOTS + i;
            let x = 0;
            let y = 0;
            if dst_sl_k0[s] != NO_KEY {
                x = dst_argi[dst_sl_k0[s]];
            }
            if dst_sl_k1[s] != NO_KEY {
                y = dst_argi[dst_sl_k1[s]];
            }
            store64(tb_raw + (k * (tb_ns + 1) + i) * 8, cell_addr(dst_sl_st[s], x, y));
            i = i + 1;
        }
        k = k + 1;
    }
    return 0;
}

// Load call k's arguments into IS_ARG.. (interp) or SL_ARG0.. and dst_argi.
fn load_call(k: u64, native: u64) -> u64 {
    let c = tb_calls + k * 96;
    let base = IS_ARG * 4;
    if native {
        base = SL_ARG0 * 4;
        dst_argi[0] = k % TB_POOL;
        dst_argi[1] = (k / TB_POOL) % TB_POOL;
    }
    let j = 0;
    while j < 12 fuel 12 {
        limb[base + j] = load64(c + j * 8);
        j = j + 1;
    }
    return 0;
}

// n transfers from cycle position start on side: 0 interp, 1 raw native,
// 2 harness native (on dst_cells). Returns elapsed ns.
fn run_side(side: u64, start: u64, n: u64) -> u64 {
    let entry = dst_code + dst_op_off[tb_transfer];
    let t0 = now_ns();
    let i = 0;
    let k = start % TB_CYCLE;
    while i < n fuel 4000000000 {
        if side == 0 {
            load_call(k, 0);
            if interp_call(tb_transfer) != STOP_NONE {
                exit(95);
            }
        } else if side == 1 {
            if call2(entry, tb_raw + k * (tb_ns + 1) * 8, tb_calls + k * 96) != 0 {
                exit(96);
            }
        } else {
            load_call(k, 1);
            if native_run(tb_transfer) != 0 {
                exit(97);
            }
        }
        k = k + 1;
        if k == TB_CYCLE {
            k = 0;
        }
        i = i + 1;
    }
    return now_ns() - t0;
}

// Per-transfer times (ns * 10) of runs runs of n into tb_times, then
// median, min and max.
fn bench(side: u64, n: u64, runs: u64, start: u64) -> u64 {
    let r = 0;
    while r < runs fuel TB_MAX_RUNS {
        let t = run_side(side, start + r * n, n);
        tb_times[r] = t * 10 / n;
        r = r + 1;
    }
    // Insertion sort.
    let i = 1;
    while i < runs fuel TB_MAX_RUNS {
        let j = i;
        while j > 0 && tb_times[j - 1] > tb_times[j] fuel TB_MAX_RUNS {
            let x = tb_times[j];
            tb_times[j] = tb_times[j - 1];
            tb_times[j - 1] = x;
            j = j - 1;
        }
        i = i + 1;
    }
    tb_min = tb_times[0];
    tb_max = tb_times[runs - 1];
    if runs % 2 == 1 {
        tb_med = tb_times[runs / 2];
    } else {
        tb_med = (tb_times[runs / 2 - 1] + tb_times[runs / 2]) / 2;
    }
    return 0;
}

fn put_d1(v: u64) -> u64 {
    put_num(v / 10);
    put('.');
    put_num(v % 10);
    return 0;
}

var tb_txt: [u8; 96] = " median= min= max= interp_ns native_ns harness_ns runs=tlbench: ratio= harness_ratio= n=";

fn txt(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 96 {
        put(tb_txt[o + i]);
        i = i + 1;
    }
    return 0;
}

fn put_stats3(med: u64, min: u64, max: u64) -> u64 {
    txt(0, 8);
    put_d1(med);
    txt(8, 5);
    put_d1(min);
    txt(13, 5);
    put_d1(max);
    return 0;
}

// "tlbench: <name> median=X min=Y max=Z n=N".
fn put_side(o: u64, l: u64, med: u64, min: u64, max: u64, n: u64) -> u64 {
    txt(55, 8);
    txt(o, l);
    put_stats3(med, min, max);
    txt(85, 3);
    put_num(n);
    put('\n');
    return 0;
}

// Compare the balance cells of two native stores.
fn stores_equal(s1: u64, s2: u64) -> u64 {
    let i = 0;
    while i < TB_POOL * TB_POOL * 4 fuel 4096 {
        let o = (tb_balance * TB_POOL * TB_POOL) * 32 + i * 8;
        if load64(s1 + o) != load64(s2 + o) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    load_gen();
    map_code();
    tb_transfer = op_named(0, 8);
    tb_mint = op_named(8, 4);
    tb_cap = op_named(12, 14);
    tb_balance = state_balance();
    let ni = 500000;
    let nn = 50000000;
    let runs = 7;
    let nh = 0;
    if argc() > 1 {
        ni = arg_num(1);
    }
    if argc() > 2 {
        nn = arg_num(2);
    }
    if argc() > 3 {
        runs = arg_num(3);
    }
    if argc() > 4 {
        nh = arg_num(4);
    }
    if nh == 0 {
        nh = nn / 10 + 1;
    }
    if runs == 0 || runs > TB_MAX_RUNS || ni == 0 || nn == 0 {
        exit(2);
    }
    let i = 0;
    while i < TB_POOL fuel TB_POOL {
        u_set(TB_ADDR + i, 0x1001 + i, 0, 0, 0);
        i = i + 1;
    }
    let cells = n_states * TB_POOL * TB_POOL * 32;
    tb_store_raw = arena_alloc(cells);
    tb_store_h = arena_alloc(cells);
    tb_store_i = arena_alloc(cells);
    setup_native(tb_store_raw);
    setup_native(tb_store_h);
    setup_native(tb_store_i);
    interp_init();
    setup_interp();
    build_calls();

    // Checks first, untimed: runs * ni transfers on the raw store and on a
    // harness store give the same balances (the interpreter's are compared
    // with them after its timed runs, which do the same transfers).
    run_side(1, 0, runs * ni);
    dst_cells = tb_store_i;
    run_side(2, 0, runs * ni);
    if !stores_equal(tb_store_raw, tb_store_i) {
        flush();
        exit(98);
    }

    bench(0, ni, runs, 0);
    let im = tb_med;
    let imin = tb_min;
    let imax = tb_max;
    bench(1, nn, runs, runs * ni);
    let nm = tb_med;
    let nmin = tb_min;
    let nmax = tb_max;
    dst_cells = tb_store_h;
    bench(2, nh, runs, 0);
    let hm = tb_med;
    let hmin = tb_min;
    let hmax = tb_max;

    // The interpreter after runs * ni transfers == the native stores checked
    // above.
    dst_cells = tb_store_i;
    i = 0;
    while i < TB_POOL fuel TB_POOL {
        st_get(TB_X, tb_balance, TB_ADDR + i, IS_ZERO);
        let p = cell_addr(tb_balance, i, 0);
        let j = 0;
        while j < 4 fuel 4 {
            if limb[TB_X * 4 + j] != load64(p + j * 8) {
                flush();
                exit(99);
            }
            j = j + 1;
        }
        i = i + 1;
    }

    put_side(18, 10, im, imin, imax, ni);
    put_side(28, 10, nm, nmin, nmax, nn);
    put_side(38, 11, hm, hmin, hmax, nh);
    // interp / native and interp / harness, one decimal.
    txt(55, 8);
    txt(63, 7);
    put_d1(im * 10 / nm);
    txt(70, 15);
    put_d1(im * 10 / hm);
    put('\n');
    txt(55, 8);
    txt(18, 10);
    put_stats3(im, imin, imax);
    txt(28, 10);
    put_stats3(nm, nmin, nmax);
    txt(49, 6);
    put_num(runs);
    put('\n');
    flush();
    return 0;
}
@legacy;
