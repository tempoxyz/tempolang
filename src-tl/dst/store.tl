// The DST's state store, PoolCells of src/exec.rs in tl0: every cell of the
// program for a fixed pool of addresses in one arena block, laid out
// cells[state][a][b] as little-endian U256 (four u64 limbs), which is the
// layout the native code reads and writes through its cell pointers. And
// the invariant evaluator, interp::check_invariants over this store, on
// 384-bit two's complement integers (sums of u256 cells, Add and Sub).
// Needs rt.tl, u256.tl and parse.tl's tables.

const DST_POOL = 6;
// Limb slots past parse.tl's expression literals (0..65535) and interp.tl's
// (65536..65565); num.tl uses 65599.
const SL_POOL = 65570;
const SL_VAL = 65578;
const SL_EXIST = 65579;
const SL_PRE = 65580;
const SL_CI = 65581;
const SL_CN = 65582;
const SL_ARG0 = 65584;
const DW_LIMBS = 6;
const DW_SLOTS = 64;

var dst_cells: u64;
var dst_wide: [u64; 384];
var dst_wsp: u64;

// The pool of tests/dst.rs: 0, 1, 2, 3, a TIP-20-prefixed address and the
// largest address.
fn pool_init() -> u64 {
    u_set(SL_POOL, 0, 0, 0, 0);
    u_set(SL_POOL + 1, 1, 0, 0, 0);
    u_set(SL_POOL + 2, 2, 0, 0, 0);
    u_set(SL_POOL + 3, 3, 0, 0, 0);
    u_set(SL_POOL + 4, 1, 0, 0x20c00000, 0);
    u_set(SL_POOL + 5, U64_MAX, U64_MAX, 4294967295, 0);
    dst_cells = arena_alloc(n_states * DST_POOL * DST_POOL * 32);
    return 0;
}

fn store_clear() -> u64 {
    let i = 0;
    while i < n_states * DST_POOL * DST_POOL * 4 fuel 4096 {
        store64(dst_cells + i * 8, 0);
        i = i + 1;
    }
    return 0;
}

fn cell_addr(v: u64, a: u64, b: u64) -> u64 {
    return dst_cells + ((v * DST_POOL + a) * DST_POOL + b) * 32;
}

// Limb slot d = cell (v, a, b).
fn cell_get(d: u64, v: u64, a: u64, b: u64) -> u64 {
    let p = cell_addr(v, a, b);
    u_set(d, load64(p), load64(p + 8), load64(p + 16), load64(p + 24));
    return 0;
}

// What the interpreter's state.get(Key { state: v, k0: pool[a], k1: pool[b] })
// returns: a scalar lives at key (0, 0) and a map[address] at (k0, 0), so a
// key with another k0 or k1 is absent (zero). Pool address 0 is index 0.
fn key_get(d: u64, v: u64, a: u64, b: u64) -> u64 {
    let k = st_kind[v];
    if (k == 0 && (a != 0 || b != 0)) || (k == 1 && b != 0) {
        u_zero(d);
        return 0;
    }
    cell_get(d, v, a, b);
    return 0;
}

// Wide (384-bit) integers in dst_wide, allocated as a stack.
fn w_new() -> u64 {
    if dst_wsp == DW_SLOTS {
        exit(70);
    }
    dst_wsp = dst_wsp + 1;
    return dst_wsp - 1;
}

fn w_set_slot(w: u64, s: u64) -> u64 {
    let i = 0;
    while i < DW_LIMBS fuel DW_LIMBS {
        if i < 4 {
            dst_wide[w * DW_LIMBS + i] = limb[s * 4 + i];
        } else {
            dst_wide[w * DW_LIMBS + i] = 0;
        }
        i = i + 1;
    }
    return 0;
}

fn w_set_mem(w: u64, p: u64) -> u64 {
    let i = 0;
    while i < DW_LIMBS fuel DW_LIMBS {
        if i < 4 {
            dst_wide[w * DW_LIMBS + i] = load64(p + i * 8);
        } else {
            dst_wide[w * DW_LIMBS + i] = 0;
        }
        i = i + 1;
    }
    return 0;
}

// d = a + b (or a - b when sub), mod 2^384.
fn w_addsub(d: u64, a: u64, b: u64, sub: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < DW_LIMBS fuel DW_LIMBS {
        let x = dst_wide[a * DW_LIMBS + i];
        let y = dst_wide[b * DW_LIMBS + i];
        if sub {
            dst_wide[d * DW_LIMBS + i] = sub64(x, y, c);
        } else {
            dst_wide[d * DW_LIMBS + i] = add64(x, y, c);
        }
        c = u_carry;
        i = i + 1;
    }
    return 0;
}

// Signed: 0 if a < b, 1 if equal, 2 if a > b.
fn w_cmp(a: u64, b: u64) -> u64 {
    let i = DW_LIMBS;
    while i > 0 fuel DW_LIMBS {
        i = i - 1;
        let x = dst_wide[a * DW_LIMBS + i];
        let y = dst_wide[b * DW_LIMBS + i];
        if i == DW_LIMBS - 1 {
            x = x ^ 0x8000000000000000;
            y = y ^ 0x8000000000000000;
        }
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
    }
    return 1;
}

// Wide slot w = invariant expression e (Lit, Scalar, Add, Sub).
fn w_eval(e: u64, w: u64) -> u64 {
    let k = ek[e];
    if k == 0 {
        w_set_slot(w, e);
    } else if k == 3 {
        w_set_mem(w, cell_addr(e_a[e], 0, 0));
    } else if k == 5 || k == 6 {
        let l = w_new();
        let r = w_new();
        w_eval(e_a[e], l);
        w_eval(e_b[e], r);
        w_addsub(w, l, r, k == 6);
        dst_wsp = dst_wsp - 2;
    } else {
        exit(71);
    }
    return 0;
}

fn ds_cmp_holds(op: u64, c: u64) -> u64 {
    if op == 0 {
        return c != 2;
    }
    if op == 1 {
        return c == 0;
    }
    if op == 2 {
        return c != 0;
    }
    if op == 3 {
        return c == 2;
    }
    if op == 4 {
        return c == 1;
    }
    return c != 1;
}

// The first invariant that fails on the native store, or NIL when all hold.
fn store_invariants() -> u64 {
    dst_wsp = 0;
    let i = 0;
    while i < n_invs fuel MAX_INVS {
        let holds = 1;
        if inv_kind[i] == 1 {
            let s = w_new();
            let t = w_new();
            let x = w_new();
            u_zero(SL_VAL);
            w_set_slot(s, SL_VAL);
            let a = 0;
            while a < DST_POOL fuel DST_POOL {
                let b = 0;
                while b < DST_POOL fuel DST_POOL {
                    w_set_mem(x, cell_addr(inv_a[i], a, b));
                    w_addsub(s, s, x, 0);
                    b = b + 1;
                }
                a = a + 1;
            }
            w_set_mem(t, cell_addr(inv_b[i], 0, 0));
            holds = w_cmp(s, t) == 1;
            dst_wsp = 0;
        } else {
            let k = inv_a[i];
            while k < inv_a[i] + inv_b[i] fuel MAX_ATOMS {
                let l = w_new();
                let r = w_new();
                w_eval(a_y[k], l);
                w_eval(a_z[k], r);
                if !ds_cmp_holds(a_x[k], w_cmp(l, r)) {
                    holds = 0;
                }
                dst_wsp = 0;
                k = k + 1;
            }
        }
        if !holds {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

