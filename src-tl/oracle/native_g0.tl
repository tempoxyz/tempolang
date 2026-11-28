// The oracle's third side over gen0's tl0 module instead of gen.tl's
// machine code: the same API as oracle/native.tl (which it replaces in the
// replay build), running the module src-tl/gen0.tl emits for the program
// with prefix g0m (tests/oracle/run.sh's gen0 replays generate it), so a
// trace recorded against Tempo's Rust precompiles also checks the code the
// node links. Its cells are a table of their own in interp.tl's hash table
// code, as native.tl's; the module reaches them through g0m_get and g0m_put.
//
// Build after rt.tl u256.tl lex.tl parse.tl num.tl prover.tl check.tl
// interp.tl sys.tl x86.tl errs.tl exec/word.tl node/pc_lg.tl and the module.

const NAT_FAULT = 4;
const NAT_SKIP = 5;          // never: gen0 runs every op

var nat_tab: u64;
var nat_cap: u64;
var nat_used: u64;
var nat_ready: u64;
var nat_args: u64;
var nat_stop_s: u64;
var nat_stop_e: u64;
var nat_calls: u64;
var nat_faults: u64;
var nat_mut_op: u64;
var nat_mut_n: u64;
var nat_mut_on: u64;
var nat_mut_at: u64;
// 1 while a rollback op runs (g0m_put journals its writes)
var nat_rb: u64;

fn nat_swap() -> u64 {
    let t = tab;
    tab = nat_tab;
    nat_tab = t;
    t = tab_cap;
    tab_cap = nat_cap;
    nat_cap = t;
    t = tab_used;
    tab_used = nat_used;
    nat_used = t;
    return 0;
}

fn nat_init() -> u64 {
    nat_cap = 64;
    nat_tab = arena_alloc(nat_cap * ENT_WORDS * 8);
    nat_used = 0;
    nat_args = arena_alloc(MAX_PARAMS * 32);
    w_init();
    return 0;
}

fn nat_reset() -> u64 {
    let i = 0;
    while i < nat_cap * ENT_WORDS fuel MAX_TAB {
        store64(nat_tab + i * 8, 0);
        i = i + 1;
    }
    nat_used = 0;
    return 0;
}

fn nat_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    nat_swap();
    st_put(s, k0, k1, v);
    nat_swap();
    return 0;
}

fn nat_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    nat_swap();
    st_get(d, s, k0, k1);
    nat_swap();
    return 0;
}

// Limb slot q = the word at p.
fn g0n_in(q: u64, p: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        limb[q * 4 + j] = load64(p + 8 * j);
        j = j + 1;
    }
    return 0;
}

// The module's cells (called inside nat_call, where the tables are swapped
// already), keys and value through slots IS_K0, IS_K1 and IS_V (st_grow
// uses IS_T2 and IS_CUR).
fn g0m_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    g0n_in(IS_K0, k0);
    g0n_in(IS_K1, k1);
    st_get(IS_V, s, IS_K0, IS_K1);
    let j = 0;
    while j < 4 fuel 4 {
        store64(d + 8 * j, limb[IS_V * 4 + j]);
        j = j + 1;
    }
    return 0;
}

// A rollback op's writes are journaled (interp.tl's journal, the cell's old
// value in IS_CUR), so its revert after writes leaves the cells as they
// were, as the interpreter's own call does (any other op reverts before
// its first write).
fn g0m_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    g0n_in(IS_K0, k0);
    g0n_in(IS_K1, k1);
    if nat_rb {
        st_get(IS_CUR, s, IS_K0, IS_K1);
        journal(s);
    }
    g0n_in(IS_V, v);
    return st_put(s, IS_K0, IS_K1, IS_V);
}

// A fresh op's unpacked read ("node fresh"): the replay's cells are not
// packed words, so there is nothing to forget.
fn g0m_pfresh() -> u64 {
    return 0;
}

// A fresh let's packed word ("node fresh OP CELL"): likewise nothing to
// forget.
fn g0m_pforget(s: u64, k0: u64, k1: u64) -> u64 {
    return 0;
}

// The error table (errs.tl's Program::errors, the module's numbering).
// Native-only jcc mutants have no meaning here: 2 (the replay stops).
fn nat_compile() -> u64 {
    if nat_mut_on {
        return 2;
    }
    g_n_errs = 0;
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        g_errors(op_body[o]);
        o = o + 1;
    }
    if n_ops != g0m_N_OPS {
        return 1;
    }
    nat_ready = 1;
    return 0;
}

fn nat_mutate(op: u64, n: u64) -> u64 {
    nat_mut_op = op;
    nat_mut_n = n;
    nat_mut_on = 1;
    return 0;
}

// The module's array arguments (lang3) read the call's ABI data (its
// g0m_aj / g0m_an and pa_data, pa_len, as node/pc_abi.tl's decoder leaves
// them): nat_abi lays the interpreter's arrays (it_aptr, it_alen, as the
// replay set them) out as calldata, a head word per parameter (an array's
// holds its offset) and each array's length and big-endian elements.
var pa_data: u64;
var pa_len: u64;
var nat_cd: u64;
var nat_cw: u64;
const NAT_CD_WORDS = 4096;
fn nat_abi(op: u64) -> u64 {
    if nat_cd == 0 {
        nat_cd = arena_alloc(NAT_CD_WORDS * 32);
        nat_cw = arena_alloc(32);
    }
    let np = op_np[op];
    let o = np * 32;
    let p = 0;
    while p < np fuel MAX_PARAMS {
        g0m_aj[p] = p;
        g0m_an[p] = 0;
        lr_set(nat_cw, 0, 0, 0, 0);
        if pa_role[op_p0[op] + p] == 1 {
            let n = it_alen[p];
            if o / 32 + 1 + n > NAT_CD_WORDS {
                rt_fatal(31);
            }
            g0m_an[p] = n;
            lr_set(nat_cw, o, 0, 0, 0);
            w_to_be(nat_cd, p * 32, nat_cw);
            lr_set(nat_cw, n, 0, 0, 0);
            w_to_be(nat_cd, o, nat_cw);
            o = o + 32;
            let k = 0;
            while k < n fuel NAT_CD_WORDS {
                w_to_be(nat_cd, o, it_aptr[p] + k * 32);
                o = o + 32;
                k = k + 1;
            }
        } else {
            w_to_be(nat_cd, p * 32, nat_cw);
        }
        p = p + 1;
    }
    pa_data = nat_cd;
    pa_len = o;
    return 0;
}

// Run op through the module with arguments IS_ARG.. on the side's cells.
fn nat_call(op: u64) -> u64 {
    nat_calls = nat_calls + 1;
    nat_abi(op);
    let j = 0;
    while j < op_np[op] * 4 fuel 48 {
        store64(nat_args + j * 8, limb[IS_ARG * 4 + j]);
        j = j + 1;
    }
    // The constants as the replay set them (TOKEN from NEW).
    let c = 0;
    while c < n_consts fuel MAX_CONSTS {
        let p = g0m_const(c);
        let i = 0;
        while i < 4 fuel 4 {
            store64(p + 8 * i, limb[(CN_SLOT + c) * 4 + i]);
            i = i + 1;
        }
        c = c + 1;
    }
    nat_swap();
    jr_n = 0;
    nat_rb = op_rollback(op);
    let r = g0m_call(op, nat_args);
    if r != 0 && nat_rb {
        rollback();
    }
    jr_n = 0;
    nat_rb = 0;
    nat_swap();
    if r == 0 {
        return STOP_NONE;
    }
    if r == LR_FAULT || r > g_n_errs {
        nat_faults = nat_faults + 1;
        return NAT_FAULT;
    }
    nat_stop_s = g_err_s[r - 1];
    nat_stop_e = g_err_e[r - 1];
    return STOP_REVERT;
}
@legacy;
