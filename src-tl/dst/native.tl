// The native side of the DST: the x86-64 code gen.tl (the tl0 port of
// src/x86.rs) compiles from the parsed program in the same process, mapped
// executable and called through call2, as src/exec.rs's Native does. Each
// op is f(cells, args) with SysV rdi = an array of pointers to its slots'
// cells, rsi = its U256 arguments; it returns 0 or a 1-based error index.
// Needs rt.tl, u256.tl, parse.tl, x86.tl, gen.tl and dst/store.tl.

const DST_MAX_OPS = 64;
const DST_MAX_SLOTS = 64;
const DST_MAX_ERRS = 256;

var dst_code: u64;
var dst_code_len: u64;
var dst_op_off: [u64; DST_MAX_OPS];
var dst_op_ns: [u64; DST_MAX_OPS];
var dst_op_boff: [u64; DST_MAX_OPS];
var dst_n_lops: u64;
var dst_sl_st: [u64; 4096];
var dst_sl_k0: [u64; 4096];
var dst_sl_k1: [u64; 4096];
var dst_err_s: [u64; DST_MAX_ERRS];
var dst_err_e: [u64; DST_MAX_ERRS];
var dst_n_err: u64;
var dst_argi: [u64; MAX_PARAMS];
var dst_cellp: u64;
var dst_args: u64;
// Static homes of dst_cellp (DST_MAX_SLOTS pointers) and dst_args
// (MAX_PARAMS U256s).
var dst_cellb: [u8; 512];
var dst_argb: [u8; 384];

fn bytes_eq(s1: u64, e1: u64, s2: u64, e2: u64) -> u64 {
    if e1 < s1 || e2 < s2 || s1 > MAX_SRC || s2 > MAX_SRC {
        rt_fatal(2);
    }
    if e1 - s1 != e2 - s2 {
        return 0;
    }
    let i = 0;
    while i < e1 - s1 && i < 1048576 fuel 1048576 {
        let p = s1 + i;
        let q = s2 + i;
        if p >= MAX_SRC || q >= MAX_SRC {
            rt_fatal(2);
        }
        if src[p] != src[q] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Compile the parsed program with gen.tl (the tl0 port of src/x86.rs) and
// take each op's entry offset, cell slots and the error names from its
// tables: no tlc gen, no listing. Exits 79 if compile refuses the program.
fn load_gen() -> u64 {
    g_batch = 1;
    if dst_compile() != 0 {
        rt_fatal(79);
    }
    if n_ops > DST_MAX_OPS || g_n_errs > DST_MAX_ERRS {
        rt_fatal(75);
    }
    let op = 0;
    while op < n_ops fuel MAX_OPS {
        dst_op_off[op] = g_op_off[op];
        dst_op_ns[op] = g_op_ns[op];
        dst_op_boff[op] = g_op_boff[op];
        let i = 0;
        while i < g_op_ns[op] && i < DST_MAX_SLOTS fuel DST_MAX_SLOTS {
            let k = op * DST_MAX_SLOTS + i;
            if op >= MAX_OPS {
                rt_fatal(2);
            }
            let s0 = g_op_s0[op];
            if s0 >= G_ALL_SLOTS {
                rt_fatal(2);
            }
            let ix = s0 + i;
            if ix >= G_ALL_SLOTS {
                rt_fatal(2);
            }
            let sl = g_all_slot[ix];
            if k >= 4096 {
                rt_fatal(2);
            }
            dst_sl_st[k] = g_sl_st(sl);
            dst_sl_k0[k] = g_sl_k0(sl);
            dst_sl_k1[k] = g_sl_k1(sl);
            i = i + 1;
        }
        op = op + 1;
    }
    dst_n_lops = n_ops;
    let e = 0;
    while e < g_n_errs && e < DST_MAX_ERRS fuel DST_MAX_ERRS {
        dst_err_s[e] = g_err_s[e];
        dst_err_e[e] = g_err_e[e];
        e = e + 1;
    }
    dst_n_err = g_n_errs;
    return 0;
}

@trusted("calls gen.tl's compile until gen.tl is checked by the compiler swarm") fn dst_compile() -> u64 { return compile(); }

// Copy gen.tl's asm_code[0..asm_len] into fresh pages and make them
// read-only and executable.
@trusted("maps fresh pages (mmap), copies gen.tl's asm_code[0..asm_len] into them (asm_len <= ASM_CAP) and makes them read-only and executable (mprotect)") fn map_code() -> u64 {
    dst_code_len = asm_len;
    let n = (dst_code_len / 4096 + 1) * 4096;
    dst_code = mmap(n);
    let i = 0;
    while i < dst_code_len fuel ASM_CAP {
        store8(dst_code + i, asm_code[i]);
        i = i + 1;
    }
    mprotect(dst_code, n, 5);
    if DST_MAX_SLOTS * 8 > 512 || MAX_PARAMS * 32 > 384 {
        rt_fatal(2);
    }
    dst_cellp = bufaddr(dst_cellb);
    dst_args = bufaddr(dst_argb);
    return 0;
}

// The pool index of the limb slot u's value; exits for one outside the pool.
fn pool_index(u: u64) -> u64 {
    let i = 0;
    let pl = dst_pool;
    if pl > DST_POOL || u >= U_POOL {
        rt_fatal(2);
    }
    while i < pl fuel DST_POOL {
        if u_cmp(u, SL_POOL + i) == 1 {
            return i;
        }
        i = i + 1;
    }
    rt_fatal(79);
    return 0;
}

// The pool index of a key before the call, as src/exec.rs's
// PoolCells::key_index: an argument's (dst_argi), a constant's value's, or
// a cell key's pre-state value's (cell (s, arg k, 0)).
fn native_key(k: u64) -> u64 {
    return native_key_d(ASM_MAX_DEPTH, k);
}

// native_key with a depth budget dep (above the call-depth trap's).
@rec(ASM_MAX_DEPTH) fn native_key_d(dep: u64, k: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if k == NO_KEY {
        return 0;
    }
    if k >= KEY_NODE {
        let n = k - KEY_NODE;
        if n >= MAX_KNODES {
            rt_fatal(2);
        }
        let a = native_key_d(dep - 1, kn_k0[n]);
        let b = native_key_d(dep - 1, kn_k1[n]);
        cell_get(SL_VAL, kn_st[n], a, b);
        return pool_index(SL_VAL);
    }
    if k >= KEY_SCALAR {
        cell_get(SL_VAL, k - KEY_SCALAR, 0, 0);
        return pool_index(SL_VAL);
    }
    if k >= KEY_CELL {
        let c = k - KEY_CELL;
        cell_get(SL_VAL, c / 8, dst_argi[c & 7], 0);
        return pool_index(SL_VAL);
    }
    if k >= KEY_CONST {
        return pool_index(CN_SLOT + k - KEY_CONST);
    }
    if k >= MAX_PARAMS {
        rt_fatal(2);
    }
    return dst_argi[k];
}

// Run op natively on the store with arguments SL_ARG0.. (addresses are
// pool indices dst_argi): 0 or the 1-based error index.
fn native_run(op: u64) -> u64 {
    let i = 0;
    if op >= DST_MAX_OPS {
        rt_fatal(2);
    }
    while i < dst_op_ns[op] && i < DST_MAX_SLOTS fuel DST_MAX_SLOTS {
        let k = op * DST_MAX_SLOTS + i;
        if k >= 4096 {
            rt_fatal(2);
        }
        let a = native_key(dst_sl_k0[k]);
        let b = native_key(dst_sl_k1[k]);
        store64(bufaddr(dst_cellb) + i * 8, cell_addr(dst_sl_st[k], a, b));
        i = i + 1;
    }
    let j = 0;
    if op >= MAX_OPS {
        rt_fatal(2);
    }
    while j < op_np[op] * 4 && j < 48 fuel 48 {
        store64(bufaddr(dst_argb) + j * 8, limb[SL_ARG0 * 4 + j]);
        j = j + 1;
    }
    return dst_call(dst_op_off[op], bufaddr(dst_cellb), bufaddr(dst_argb));
}


// --- Batched calls (gen.tl's g_batch_op) ---
// A record is the op's cell pointers (8 bytes each, slot order) then its
// arguments (32 bytes each); records are contiguous, dst_stride(op) apart.

fn dst_stride(op: u64) -> u64 {
    if op >= DST_MAX_OPS {
        rt_fatal(2);
    }
    if op >= MAX_OPS {
        rt_fatal(2);
    }
    return 8 * dst_op_ns[op] + 32 * op_np[op];
}

// Write op's record for the store and arguments SL_ARG0.. (as native_run
// sets them up) at rec (at most DST_MAX_SLOTS pointers and 8 arguments).
@span(rec, 768) fn native_fill(op: u64, rec: u64) -> u64 {
    let i = 0;
    if op >= DST_MAX_OPS {
        rt_fatal(2);
        return 0;
    }
    let ns = dst_op_ns[op];
    if ns > DST_MAX_SLOTS {
        rt_fatal(2);
        return 0;
    }
    while i < ns && i < DST_MAX_SLOTS fuel DST_MAX_SLOTS {
        let k = op * DST_MAX_SLOTS + i;
        if k >= 4096 {
            rt_fatal(2);
        }
        let a = native_key(dst_sl_k0[k]);
        let b = native_key(dst_sl_k1[k]);
        store64(rec + i * 8, cell_addr(dst_sl_st[k], a, b));
        i = i + 1;
    }
    let ap = rec + 8 * ns;
    let j = 0;
    if op >= MAX_OPS {
        rt_fatal(2);
    }
    while j < op_np[op] * 4 && j < 32 fuel 32 {
        store64(ap + j * 8, limb[SL_ARG0 * 4 + j]);
        j = j + 1;
    }
    return 0;
}

// One record through op's single entry: 0 or the 1-based error index.
fn native_one(op: u64, rec: u64) -> u64 {
    if op >= DST_MAX_OPS {
        rt_fatal(2);
    }
    let ns = dst_op_ns[op];
    if ns > DST_MAX_SLOTS {
        rt_fatal(2);
        return 0;
    }
    return dst_call(dst_op_off[op], rec, wadd(rec, 8 * ns));
}

// n records at recs through op's batched entry: the index of the first
// failing record (its error: native_one on it again, as a failing record
// leaves its cells untouched), or n when all succeed.
fn native_batch(op: u64, recs: u64, n: u64) -> u64 {
    if op >= DST_MAX_OPS {
        rt_fatal(2);
    }
    return dst_call(dst_op_boff[op], recs, n);
}

// Call the generated code at dst_code + off with SysV rdi = a, rsi = b.
@trusted("calls generated code at dst_code + off (an entry offset gen.tl gave, inside the mapping of map_code) through call2") fn dst_call(off: u64, a: u64, b: u64) -> u64 {
    return call2(dst_code + off, a, b);
}
