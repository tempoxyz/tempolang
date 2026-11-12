// The deterministic simulation test in tl0: tests/dst.rs's run_seed. A
// seeded SplitMix64 draws random operations of a tl-ledger program with the
// same value distributions (a small address pool so aliasing is common,
// zero and max amounts, existing cell values and their neighbours, infinite
// allowances), runs each through the program's native code and checks every
// invariant after each. The FNV-1a trace of outcomes equals the Rust DST's
// for the same seed, so the streams are identical.
//
// stdin: the program's source, a 0 byte, tlc gen's listing, a 0 byte, the
// machine code. argv: [seed [n_seeds [n_ops]]], decimal or 0x hex.
// Output per seed: "seed 0x.. ops N ok N reverts N trace 0x..", then totals.
// A failure prints "DST FAILURE seed=0x.. op#N: why" and exits 1.

var dst_abuf: [u8; 64];
var dst_ok: [u64; DST_MAX_OPS];
var dst_rev: [u64; DST_MAX_OPS];
var dst_n_ops_run: u64;
var dst_n_ok: u64;
var dst_n_rev: u64;
var dst_alias: u64;
var dst_zero: u64;
var dst_inf: u64;
var dst_tf: u64;
var dst_allow: u64;
var dst_seed: u64;
var dst_lit2: [u8; 16] = "transfer_from";

fn arg_num(i: u64) -> u64 {
    let n = argv(i, dst_abuf, 0, 64);
    let v = 0;
    let k = 0;
    let hex = 0;
    if n > 2 && dst_abuf[0] == '0' && (dst_abuf[1] == 'x' || dst_abuf[1] == 'X') {
        hex = 1;
        k = 2;
    }
    while k < n fuel 64 {
        let c = dst_abuf[k];
        if c != '_' {
            if hex {
                let d = hex_digit(c);
                if c >= 'A' && c <= 'F' {
                    d = c - 'A' + 10;
                }
                if d > 15 {
                    exit(2);
                }
                v = v * 16 + d;
            } else {
                if c < '0' || c > '9' {
                    exit(2);
                }
                v = v * 10 + c - '0';
            }
        }
        k = k + 1;
    }
    return v;
}

// src[s1..e1] is dst_lit2[s..s+n].
fn lit_eq(s1: u64, e1: u64, s: u64, n: u64) -> u64 {
    if e1 - s1 != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 16 {
        if src[s1 + i] != dst_lit2[s + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var dst_lit3: [u8; 16] = "allowance";

fn find_names() -> u64 {
    dst_tf = NIL;
    dst_allow = NIL;
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if lit_eq(op_s[i], op_e[i], 0, 13) {
            dst_tf = i;
        }
        i = i + 1;
    }
    i = 0;
    while i < n_states fuel MAX_STATES {
        let n = st_e[i] - st_s[i];
        if n == 9 {
            let same = 1;
            let k = 0;
            while k < 9 fuel 9 {
                if src[st_s[i] + k] != dst_lit3[k] {
                    same = 0;
                }
                k = k + 1;
            }
            if same {
                dst_allow = i;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn dst_fail_head(i: u64) -> u64 {
    put_word_raw_fail();
    put_hex(dst_seed);
    put(' ');
    put('o');
    put('p');
    put('#');
    put_num(i);
    put(':');
    put(' ');
    return 0;
}

var dst_fmsg: [u8; 32] = "DST FAILURE seed=";

fn put_word_raw_fail() -> u64 {
    let i = 0;
    while i < 17 fuel 17 {
        put(dst_fmsg[i]);
        i = i + 1;
    }
    return 0;
}

// interesting() of tests/dst.rs into limb slot d.
fn interesting(d: u64) -> u64 {
    let v = rng_below(n_states);
    let a = rng_below(DST_POOL);
    let b = rng_below(DST_POOL);
    st_get(SL_EXIST, v, SL_POOL + a, SL_POOL + b);
    let c = rng_below(16);
    if c <= 1 {
        u_zero(d);
    } else if c == 2 {
        u_set(d, 1, 0, 0, 0);
    } else if c == 3 {
        u_set(d, rng_next() & 0xffff, 0, 0, 0);
    } else if c == 4 {
        u_set(d, U64_MAX, U64_MAX, U64_MAX, U64_MAX);
    } else if c == 5 {
        u_set(d, U64_MAX, U64_MAX, 0, 0);
    } else if c == 6 {
        u_set(d, 0, 0, 1, 0);
    } else if c == 7 {
        u_set(d, U64_MAX - 1, U64_MAX, U64_MAX, U64_MAX);
    } else if c <= 10 {
        u_copy(d, SL_EXIST);
    } else if c == 11 {
        u_set(d, 1, 0, 0, 0);
        u_add(d, SL_EXIST, d);
    } else if c == 12 {
        u_set(d, 1, 0, 0, 0);
        u_sub(d, SL_EXIST, d);
    } else if c == 13 {
        rng_u256(d);
    } else if c == 14 {
        rng_u128(d);
    } else {
        u_set(d, rng_next(), 0, 0, 0);
    }
    return 0;
}

// address() of tests/dst.rs: a pool index, favouring the first three.
fn address() -> u64 {
    if rng_bool() {
        return rng_below(3);
    }
    return rng_below(DST_POOL);
}

fn is_zero(s: u64) -> u64 {
    return (limb[s * 4] | limb[s * 4 + 1] | limb[s * 4 + 2] | limb[s * 4 + 3]) == 0;
}

fn is_max(s: u64) -> u64 {
    return limb[s * 4] == U64_MAX && limb[s * 4 + 1] == U64_MAX && limb[s * 4 + 2] == U64_MAX && limb[s * 4 + 3] == U64_MAX;
}

// Failure messages: 0 interpreter fault, 1 invariant, 2 in the interpreter,
// 3 in native code, 4 outcome differs, 5 cell differs.
var dst_msgs: [u8; 192] = "interpreter fault in op |invariant | fails in the interpreter| fails in native code|outcomes differ in op |cells differ after op |";

fn put_msg(m: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < m fuel 192 {
        if dst_msgs[i] == '|' {
            k = k + 1;
        }
        i = i + 1;
    }
    while dst_msgs[i] != '|' fuel 192 {
        put(dst_msgs[i]);
        i = i + 1;
    }
    return 0;
}

// "outcomes differ in op NAME: interpreter W native G".
fn dst_fail_outcome(i: u64, op: u64, want: u64, got: u64) -> u64 {
    dst_fail_head(i);
    put_msg(4);
    put_src(op_s[op], op_e[op]);
    put(':');
    put(' ');
    if want == 1 {
        put_src(stop_s, stop_e);
    } else {
        put_num(want);
    }
    put(' ');
    put_num(got);
    nl();
    flush();
    exit(1);
    return 0;
}

// Every cell over the pool: interpreter state against the native store.
fn compare_cells(i: u64, op: u64) -> u64 {
    let v = 0;
    while v < n_states fuel MAX_STATES {
        let k = st_kind[v];
        let na = DST_POOL;
        let nb = DST_POOL;
        if k == 0 {
            na = 1;
        }
        if k != 2 {
            nb = 1;
        }
        let a = 0;
        while a < na fuel DST_POOL {
            let b = 0;
            while b < nb fuel DST_POOL {
                let ka = SL_POOL + a;
                let kb = SL_POOL + b;
                if k == 0 {
                    ka = IS_ZERO;
                }
                if k != 2 {
                    kb = IS_ZERO;
                }
                st_get(SL_CI, v, ka, kb);
                cell_get(SL_CN, v, a, b);
                if u_cmp(SL_CI, SL_CN) != 1 {
                    dst_fail_head(i);
                    put_msg(5);
                    put_src(op_s[op], op_e[op]);
                    put(':');
                    put(' ');
                    put_src(st_s[v], st_e[v]);
                    put('[');
                    put_num(a);
                    put(']');
                    put('[');
                    put_num(b);
                    put(']');
                    nl();
                    flush();
                    exit(1);
                }
                b = b + 1;
            }
            a = a + 1;
        }
        v = v + 1;
    }
    return 0;
}

fn run_seed(seed: u64, n: u64) -> u64 {
    dst_seed = seed;
    store_clear();
    interp_init();
    rng_seed(seed);
    tr_init(seed);
    let ok0 = dst_n_ok;
    let rev0 = dst_n_rev;
    let i = 0;
    while i < n fuel 1000000000 {
        let op = rng_below(n_ops);
        let p0 = op_p0[op];
        let np = op_np[op];
        let j = 0;
        while j < np fuel MAX_PARAMS {
            if pa_ty[p0 + j] == 0 {
                let a = address();
                dst_argi[j] = a;
                u_copy(SL_ARG0 + j, SL_POOL + a);
            } else {
                interesting(SL_ARG0 + j);
            }
            j = j + 1;
        }
        u_zero(SL_PRE);
        if op == dst_tf && dst_allow != NIL {
            st_get(SL_PRE, dst_allow, SL_POOL + dst_argi[1], SL_POOL + dst_argi[0]);
        }
        let j2 = 0;
        while j2 < np fuel MAX_PARAMS {
            u_copy(IS_ARG + j2, SL_ARG0 + j2);
            j2 = j2 + 1;
        }
        let want = interp_call(op);
        let got = native_run(op);
        if want >= 2 {
            dst_fail_head(i);
            put_msg(0);
            put_src(op_s[op], op_e[op]);
            nl();
            flush();
            exit(1);
        }
        if got > dst_n_err || (want == 0 && got != 0) || (want == 1 && got == 0) {
            dst_fail_outcome(i, op, want, got);
        }
        if want == 1 && !bytes_eq(stop_s, stop_e, dst_err_s[got - 1], dst_err_e[got - 1]) {
            dst_fail_outcome(i, op, want, got);
        }
        compare_cells(i, op);
        let inv = check_invariants();
        if inv != NIL {
            dst_fail_head(i);
            put_msg(1);
            put_src(inv_s[inv], inv_e[inv]);
            put_msg(2);
            nl();
            flush();
            exit(1);
        }
        inv = store_invariants();
        if inv != NIL {
            dst_fail_head(i);
            put_msg(1);
            put_src(inv_s[inv], inv_e[inv]);
            put_msg(3);
            nl();
            flush();
            exit(1);
        }
        dst_n_ops_run = dst_n_ops_run + 1;
        tr_u64(op);
        if got == 0 {
            dst_n_ok = dst_n_ok + 1;
            dst_ok[op] = dst_ok[op] + 1;
            tr_byte('o');
            tr_byte('k');
            let alias = 0;
            let x = 0;
            while x < np fuel MAX_PARAMS {
                let y = x + 1;
                while y < np fuel MAX_PARAMS {
                    if pa_ty[p0 + x] == 0 && pa_ty[p0 + y] == 0 && dst_argi[x] == dst_argi[y] {
                        alias = 1;
                    }
                    y = y + 1;
                }
                x = x + 1;
            }
            dst_alias = dst_alias + alias;
            if np > 0 && pa_ty[p0 + np - 1] == 1 && is_zero(SL_ARG0 + np - 1) {
                dst_zero = dst_zero + 1;
            }
            if op == dst_tf && is_max(SL_PRE) {
                dst_inf = dst_inf + 1;
            }
        } else {
            dst_n_rev = dst_n_rev + 1;
            dst_rev[op] = dst_rev[op] + 1;
            tr_src(dst_err_s[got - 1], dst_err_e[got - 1]);
        }
        i = i + 1;
    }
    put_lit_seed();
    put_hex(seed);
    put_kv_ops(n, dst_n_ok - ok0, dst_n_rev - rev0);
    put_hex(tr_h);
    nl();
    flush();
    return 0;
}

var dst_words: [u8; 64] = "seed  ops  ok  reverts  trace ";

fn put_w(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel 64 {
        put(dst_words[i]);
        i = i + 1;
    }
    return 0;
}

fn put_lit_seed() -> u64 {
    put_w(0, 5);
    return 0;
}

fn put_kv_ops(n: u64, ok: u64, rev: u64) -> u64 {
    put_w(5, 10);
    put_num(n);
    put_w(10, 14);
    put_num(ok);
    put_w(14, 23);
    put_num(rev);
    put_w(23, 30);
    return 0;
}

// The DST over src[0..z1] (the program), src[z1 + 1..z2] (tlc gen's
// listing) and src[z2 + 1..total] (the code); the seed arguments start
// after argv[ab] (dst/stdin.tl reads all three from stdin, tlc dst makes
// the listing and code with gen.tl).
fn dst_main(z1: u64, z2: u64, total: u64, ab: u64) -> u64 {
    len = z1;
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    pool_init();
    load_listing(z1 + 1, z2);
    map_code(z2 + 1, total);
    find_names();
    let first = 0x5eed0001;
    let seeds = 1;
    let n = 40000;
    if argc() > ab + 1 {
        first = arg_num(ab + 1);
    }
    if argc() > ab + 2 {
        seeds = arg_num(ab + 2);
    }
    if argc() > ab + 3 {
        n = arg_num(ab + 3);
    }
    let s = 0;
    while s < seeds fuel 1000000 {
        run_seed(first + s, n);
        s = s + 1;
    }
    put_w(5, 10);
    put_num(dst_n_ops_run);
    put_w(10, 14);
    put_num(dst_n_ok);
    put_w(14, 23);
    put_num(dst_n_rev);
    put(' ');
    put_num(dst_alias);
    put(' ');
    put_num(dst_zero);
    put(' ');
    put_num(dst_inf);
    nl();
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        put_src(op_s[i], op_e[i]);
        put(' ');
        put_num(dst_ok[i]);
        put(' ');
        put_num(dst_rev[i]);
        nl();
        i = i + 1;
    }
    flush();
    return 0;
}

