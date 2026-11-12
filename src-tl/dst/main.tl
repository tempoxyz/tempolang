// The deterministic simulation test in tl0: tests/dst.rs's run_seed. A
// seeded SplitMix64 draws random operations of a tl-ledger program with the
// same value distributions (a small address pool so aliasing is common,
// zero and max amounts, existing cell values and their neighbours, infinite
// allowances), runs each through the program's native code and checks every
// invariant after each. The FNV-1a trace of outcomes equals the Rust DST's
// for the same seed, so the streams are identical.
//
// stdin: the program's source. Its native code comes from gen.tl in the
// same process (dst/native.tl), so nothing but tl0 runs. argv: [seed [n_seeds [n_ops [mode]]]], decimal or 0x hex;
// mode (default 0, the stream above) picks a generator of dst/modes.tl.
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
var dst_dbg: u64;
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
                let d = 99;
                if c >= '0' && c <= '9' {
                    d = c - '0';
                } else if c >= 'a' && c <= 'f' {
                    d = c - 'a' + 10;
                } else if c >= 'A' && c <= 'F' {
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

// interesting() of tests/dst.rs into limb slot d: a random existing cell
// keyed by its kind (a scalar at (0, 0), a map at (k0, 0)).
fn interesting(d: u64) -> u64 {
    let v = rng_below(n_states);
    let ka = IS_ZERO;
    let kb = IS_ZERO;
    if st_kind[v] != 0 {
        ka = SL_POOL + rng_below(DST_POOL);
    }
    if st_kind[v] == 2 {
        kb = SL_POOL + rng_below(DST_POOL);
    }
    st_get(SL_EXIST, v, ka, kb);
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
    return rng_below(DST_ADDRS);
}

// role() of tests/dst.rs: DEFAULT_ADMIN_ROLE (0), a small id, or a role id.
fn role() -> u64 {
    let c = rng_below(8);
    if c <= 1 {
        return 0;
    }
    if c == 2 {
        return 1 + rng_below(2);
    }
    return DST_ADDRS + rng_below(DST_POOL - DST_ADDRS);
}

// ---- the TIP-20 environment of tests/dst.rs (mode 0) ----

var dst_names: [u8; 320] = "pause renounce_role set_role_admin revoke_role set_supply_cap roles role_admins supply_cap reward_balance balance total_supply TOKEN SELF invalid_recipient invalid protected retired reserved cycles too_long timestamp transfer_from allowance ";
var dst_nm_s: [u64; 32];
var dst_nm_n: [u64; 32];
var dst_w: [u64; DST_MAX_OPS];
var dst_wtotal: u64;
var dst_xc: [u64; MAX_STATES];
var dst_roles: u64;
var dst_admins: u64;
var dst_cap: u64;
var dst_rewards: u64;
var dst_bal: u64;
var dst_supply: u64;
var dst_me: u64;

fn names_init() -> u64 {
    let i = 0;
    let w = 0;
    let s = 0;
    while dst_names[i] != 0 fuel 320 {
        if dst_names[i] == ' ' {
            dst_nm_s[w] = s;
            dst_nm_n[w] = i - s;
            w = w + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// src[s..] starts with word w of dst_names.
fn nm_at(s: u64, w: u64) -> u64 {
    let k = 0;
    while k < dst_nm_n[w] fuel 32 {
        if src[s + k] != dst_names[dst_nm_s[w] + k] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

fn nm_eq(s: u64, e: u64, w: u64) -> u64 {
    if e - s != dst_nm_n[w] {
        return 0;
    }
    return nm_at(s, w);
}

fn nm_has(s: u64, e: u64, w: u64) -> u64 {
    let n = dst_nm_n[w];
    let i = s;
    while i + n <= e fuel 1024 {
        if nm_at(i, w) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn state_nm(w: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if nm_eq(st_s[i], st_e[i], w) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn op_nm(w: u64) -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if nm_eq(op_s[i], op_e[i], w) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

// Write one cell on both sides (put_at): the environment, not an
// operation. A scalar lives at (0, 0) and a map[k] v at (k, 0).
fn put_at(v: u64, a0: u64, b0: u64, val: u64) -> u64 {
    let k = st_kind[v];
    let a = a0;
    let b = b0;
    let ka = SL_POOL + a;
    let kb = SL_POOL + b;
    if k == 0 {
        a = 0;
        ka = IS_ZERO;
    }
    if k != 2 {
        b = 0;
        kb = IS_ZERO;
    }
    st_put(v, ka, kb, val);
    cell_set(v, a, b, val);
    return 0;
}

// The names the environment needs, op weights, extern classes and the
// token's own pool index (self_index).
fn env_init() -> u64 {
    names_init();
    dst_roles = state_nm(5);
    dst_admins = state_nm(6);
    dst_cap = state_nm(7);
    dst_rewards = state_nm(8);
    dst_bal = state_nm(9);
    dst_supply = state_nm(10);
    dst_wtotal = 0;
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        let w = 4;
        if nm_eq(op_s[o], op_e[o], 0) || nm_eq(op_s[o], op_e[o], 1) || nm_eq(op_s[o], op_e[o], 2) {
            w = 1;
        } else if nm_eq(op_s[o], op_e[o], 3) || nm_eq(op_s[o], op_e[o], 4) {
            w = 2;
        }
        dst_w[o] = w;
        dst_wtotal = dst_wtotal + w;
        o = o + 1;
    }
    let s = 0;
    while s < n_states fuel MAX_STATES {
        let c = 5;
        if nm_eq(st_s[s], st_e[s], 13) {
            c = 0;
        } else if st_bool[s] {
            c = 2;
            let w = 14;
            while w <= 19 fuel 6 {
                if nm_has(st_s[s], st_e[s], w) {
                    c = 1;
                }
                w = w + 1;
            }
        } else if nm_has(st_s[s], st_e[s], 20) {
            c = 3;
        } else if st_b32[s] {
            c = 4;
        }
        dst_xc[s] = c;
        s = s + 1;
    }
    // The token's address: the const TOKEN or SELF, else the
    // TIP-20-prefixed pool address; its pool index, else 4.
    u_copy(SL_T, SL_POOL + 4);
    let cn = n_consts;
    let c2 = 0;
    while c2 < n_consts fuel MAX_CONSTS {
        if cn == n_consts && (nm_eq(cn_s[c2], cn_e[c2], 11) || nm_eq(cn_s[c2], cn_e[c2], 12)) {
            cn = c2;
        }
        c2 = c2 + 1;
    }
    if cn < n_consts {
        u_copy(SL_T, CN_SLOT + cn);
    }
    dst_me = 4;
    let i = DST_POOL;
    while i > 0 fuel DST_POOL {
        i = i - 1;
        if u_cmp(SL_T, SL_POOL + i) == 1 {
            dst_me = i;
        }
    }
    return 0;
}

// init_roles: the admin and every named role, given to pool addresses 1
// and 2, every named role administered by DEFAULT_ADMIN_ROLE and
// UNGRANTABLE_ROLE its own admin role.
fn init_roles() -> u64 {
    if dst_roles == NIL {
        return 0;
    }
    u_set(SL_T, 1, 0, 0, 0);
    put_at(dst_roles, 1, 0, SL_T);
    put_at(dst_roles, 1, DST_ADDRS + 2, SL_T);
    put_at(dst_roles, 2, DST_ADDRS + 2, SL_T);
    put_at(dst_roles, 2, DST_ADDRS, SL_T);
    put_at(dst_roles, 1, DST_ADDRS + 1, SL_T);
    put_at(dst_roles, 1, DST_ADDRS + 3, SL_T);
    put_at(dst_roles, 2, DST_ADDRS + 4, SL_T);
    if dst_admins != NIL {
        u_zero(SL_T);
        let r = DST_ADDRS;
        while r < DST_POOL - 1 fuel DST_POOL {
            put_at(dst_admins, r, 0, SL_T);
            r = r + 1;
        }
        put_at(dst_admins, DST_POOL - 1, 0, SL_POOL + DST_POOL - 1);
    }
    return 0;
}

// init_token: a supply cap and, with frozen legacy rewards, reward balances
// and the token's own balance that pays them, minted at creation.
fn init_token() -> u64 {
    if dst_cap == NIL {
        return 0;
    }
    let c = rng_below(4);
    if c <= 1 {
        u_set(SL_VAL, U64_MAX, U64_MAX, 0, 0);
    } else if c == 2 {
        rng_u128(SL_VAL);
    } else {
        u_set(SL_VAL, rng_next() >> 16, 0, 0, 0);
    }
    put_at(dst_cap, 0, 0, SL_VAL);
    if dst_rewards == NIL || dst_bal == NIL || dst_supply == NIL {
        return 0;
    }
    let a = 1;
    while a < DST_ADDRS fuel DST_ADDRS {
        u_zero(SL_T);
        if rng_bool() {
            u_set(SL_T, rng_next() >> 24, 0, 0, 0);
        }
        put_at(dst_rewards, a, 0, SL_T);
        a = a + 1;
    }
    u_set(SL_T, rng_next() >> 20, 0, 0, 0);
    if u_cmp(SL_T, SL_VAL) == 2 {
        u_copy(SL_T, SL_VAL);
    }
    put_at(dst_bal, dst_me, 0, SL_T);
    put_at(dst_supply, 0, 0, SL_T);
    return 0;
}

// redraw_externs: every extern cell from the environment.
fn redraw_externs() -> u64 {
    let st = 0;
    while st < n_states fuel MAX_STATES {
        if st_ext[st] {
            let k = st_kind[st];
            let na = 1;
            let nb = 1;
            if k != 0 {
                na = DST_POOL;
            }
            if k == 2 {
                nb = DST_POOL;
            }
            let c = dst_xc[st];
            let a = 0;
            while a < na fuel DST_POOL {
                let b = 0;
                while b < nb fuel DST_POOL {
                    if c == 0 {
                        u_set(SL_T, a == 0 || a == dst_me, 0, 0, 0);
                    } else if c == 1 {
                        u_set(SL_T, rng_below(8) == 0, 0, 0, 0);
                    } else if c == 2 {
                        u_set(SL_T, rng_below(4) != 0, 0, 0, 0);
                    } else if c == 3 {
                        u_set(SL_T, 1000000 + rng_below(16), 0, 0, 0);
                    } else if c == 4 {
                        let x = rng_below(3 + DST_POOL - DST_ADDRS);
                        if x >= 3 {
                            x = x + DST_ADDRS - 3;
                        }
                        u_copy(SL_T, SL_POOL + x);
                    } else {
                        u_copy(SL_T, SL_POOL + rng_below(DST_ADDRS));
                    }
                    put_at(st, a, b, SL_T);
                    b = b + 1;
                }
                a = a + 1;
            }
        }
        st = st + 1;
    }
    return 0;
}

// draw_op: ops that undo setup are drawn less often.
fn draw_op() -> u64 {
    let x = rng_below(dst_wtotal);
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        if x < dst_w[o] {
            return o;
        }
        x = x - dst_w[o];
        o = o + 1;
    }
    exit(2);
    return 0;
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
    interp_reset();
    rng_seed(seed);
    tr_init(seed);
    if dst_mode == 0 {
        init_roles();
        init_token();
        redraw_externs();
    }
    let ok0 = dst_n_ok;
    let rev0 = dst_n_rev;
    let i = 0;
    while i < n fuel 1000000000 {
        let op = 0;
        if dst_mode == 0 {
            if rng_below(64) == 0 {
                redraw_externs();
            }
            if rng_below(256) == 0 {
                init_roles();
            }
            op = draw_op();
        } else {
            op = rng_below(n_ops);
        }
        let p0 = op_p0[op];
        let np = op_np[op];
        if dst_mode != 0 {
            mode_args(op);
        } else {
            let j = 0;
            while j < np fuel MAX_PARAMS {
                let ty = pa_ty[p0 + j];
                if ty == 0 {
                    md_set_addr(op, j, address());
                } else if ty == 3 {
                    md_set_addr(op, j, role());
                } else if ty == 2 {
                    md_set_addr(op, j, rng_below(DST_U64S));
                } else {
                    interesting(SL_ARG0 + j);
                }
                j = j + 1;
            }
            md_steer(op);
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
        if dst_dbg {
            put_num(i);
            put(' ');
            put_src(op_s[op], op_e[op]);
            let q = 0;
            while q < np fuel MAX_PARAMS {
                put(' ');
                put_hex(limb[(SL_ARG0 + q) * 4 + 3]);
                put_hex(limb[(SL_ARG0 + q) * 4 + 2]);
                put_hex(limb[(SL_ARG0 + q) * 4 + 1]);
                put_hex(limb[(SL_ARG0 + q) * 4]);
                q = q + 1;
            }
            put(' ');
            put_num(got);
            nl();
        }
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
        let inv = it_check_invariants();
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
            md_note(op, got);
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
    interp_init();
    load_gen();
    map_code();
    find_names();
    env_init();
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
    if argc() > ab + 4 {
        dst_mode = arg_num(ab + 4);
    }
    if argc() > ab + 5 {
        dst_dbg = arg_num(ab + 5);
    }
    mode_init();
    let s = 0;
    while s < seeds fuel 1000000 {
        run_seed(mode_seed(first + s), n);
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
    if dst_mode == 0 && dst_n_ops_run >= 10000 {
        not_vacuous();
    }
    mode_report();
    flush();
    return 0;
}

var dst_vac: [u8; 64] = "DST VACUOUS: never succeeded never reverted aliasing zero inf";

// "DST VACUOUS: [op ]what", exit 3; what is dst_vac[s..e].
fn vacuous(s: u64, e: u64, op: u64) -> u64 {
    let i = 0;
    while i < 13 fuel 13 {
        put(dst_vac[i]);
        i = i + 1;
    }
    if op != NIL {
        put_src(op_s[op], op_e[op]);
        put(' ');
    }
    i = s;
    while i < e fuel 64 {
        put(dst_vac[i]);
        i = i + 1;
    }
    nl();
    flush();
    exit(3);
    return 0;
}

// tests/dst.rs's non-vacuity over a run of at least 10000 ops: every op
// succeeded somewhere, every op that opens with a require reverted
// somewhere, and successes with aliased addresses (when an op has two),
// a zero amount and (when the program has transfer_from) an infinite
// allowance all happened.
fn not_vacuous() -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if dst_ok[i] == 0 {
            vacuous(13, 28, i);
        }
        if op_body[i] != NIL && sk[op_body[i]] == 0 && dst_rev[i] == 0 {
            vacuous(29, 43, i);
        }
        i = i + 1;
    }
    // Aliasing can only happen in an op with two address parameters.
    let can_alias = 0;
    i = 0;
    while i < n_ops fuel MAX_OPS {
        let na = 0;
        let j = 0;
        while j < op_np[i] fuel MAX_PARAMS {
            if pa_ty[op_p0[i] + j] == 0 {
                na = na + 1;
            }
            j = j + 1;
        }
        if na >= 2 {
            can_alias = 1;
        }
        i = i + 1;
    }
    if can_alias && dst_alias == 0 {
        vacuous(44, 52, NIL);
    }
    if dst_zero == 0 {
        vacuous(53, 57, NIL);
    }
    if dst_tf != NIL && dst_allow != NIL && dst_inf == 0 {
        vacuous(58, 61, NIL);
    }
    return 0;
}
