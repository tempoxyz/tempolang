// opbench: the cost of one op's x86-64 code from gen.tl, net of the call
// harness. Compiles the program on stdin with gen.tl in the same process
// (dst/native.tl's load_gen and map_code), lays out its cells in
// dst/store.tl's store, and locates the op's cell pointers and argument
// limbs with dst/native.tl's native_run (its slot table g_all_slot /
// g_op_s0, keys resolved to pool indices), so no layout constant lives here.
// Then calls the op back to back on those cells (sender = pool address 1,
// to = pool address 2, amount 1, balance[sender] = 2^128, every extern the
// op reads that gates it set the permissive way) and, interleaved, an empty
// stub (xor eax, eax; ret) through the same call2 loop; per run it records
// ns per call of each; prints the minimum and median over the runs and the
// net (transfer minus stub) of the minima, robust to a loaded machine.
//
// Built by scripts/opbench.sh from rt.tl u256.tl num.tl lex.tl parse.tl
// x86.tl errs.tl gen.tl dst/store.tl dst/native.tl and this file. stdin: the
// program's source (examples/tip20.tl or tip20_core.tl). argv:
// [n_calls [runs [tf [batch]]]], default 200000 and 41; tf = 1 benches
// transfer_from (spender pool 3, allowance[1][3] = 2^128) instead. Prints, in hundredths of a ns,
// "opbench: stub min=S med=M transfer min=T med=U net=N runs=R".
// batch = B > 0 times the op's batched entry (gen.tl's g_batch_op,
// dst/native.tl's native_batch) instead: n_calls / B calls of B identical
// records each (the same cells; balance and allowance 2^128 cover them),
// against a batched empty stub (mov rax, rsi; ret: every record ok, no
// work) through the same loop, so every figure is ns per record and net is
// the op's per-record cost in its batched loop, the call amortized away;
// the line ends " batch=B".
//
// Checked: the compiler pipeline it drives (parse.tl's program, dst/
// native.tl's load_gen, map_code, native_run and native_fill, all @legacy)
// is reached only through the @trusted forwarders below, as are the clock
// and argv intrinsics, the stub's executable page and the timed loops'
// call2 into gen.tl's code pages. The run times live in the fixed ob_t.

const OB_MAX_RUNS = 255;
var ob_abuf: [u8; 64];
var ob_ts: [u8; 16];
var ob_lit: [u8; 80] = "opbench: stub min= med= transfer net= runs=transfer_fromallowancebatch=";
var ob_nm: [u8; 64] = "balancemay_sendmay_receiveinvalid_recipientreserved_recipient";
// ns per call of run r: the stub's at ob_t[r], the op's at ob_t[256 + r].
var ob_t: [u64; 512];

@trusted("raw syscall: clock_gettime(CLOCK_MONOTONIC) into its own 16-byte ob_ts; nanoseconds")
fn ob_now() -> u64 {
    if syscall6(228, 1, bufaddr(ob_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(ob_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

@trusted("the argv intrinsic: at most 64 bytes of argument i into the 64-byte ob_abuf; its length")
fn ob_argv(i: u64) -> u64 {
    return argv(i, ob_abuf, 0, 64);
}

// parse.tl's program over the source read_all and lex took in, the DST
// store's pool, and gen.tl's code for it mapped executable.
@trusted("parse.tl's program, dst/store.tl's pool_init and dst/native.tl's load_gen and map_code (@legacy, not checked yet): parse, compile and map the program on stdin")
fn ob_gen() -> u64 {
    program();
    pool_init();
    load_gen();
    map_code();
    return 0;
}

@trusted("dst/native.tl's native_run of op (@legacy, not checked yet): the first call, which fills dst_cellp and dst_args")
fn ob_first(op: u64) -> u64 {
    return native_run(op);
}

// An executable page holding the empty stub: mov rax, rsi; ret for a
// batched entry (batch != 0), else xor eax, eax; ret.
@trusted("its own fresh 4096-byte mmap: writes the 3- or 4-byte stub, then maps it read and execute")
fn ob_stub(batch: u64) -> u64 {
    let stub = mmap(4096);
    if batch != 0 {
        store8(stub, 0x48);
        store8(stub + 1, 0x89);
        store8(stub + 2, 0xf0);
        store8(stub + 3, 0xc3);
    } else {
        store8(stub, 0x31);
        store8(stub + 1, 0xc0);
        store8(stub + 2, 0xc3);
    }
    mprotect(stub, 4096, 5);
    return stub;
}

// b records of op's batched entry, each filled by native_fill.
@trusted("an arena block of b records of dst_stride(op) bytes, each filled by dst/native.tl's native_fill (@legacy, not checked yet)")
fn ob_recs(op: u64, b: u64) -> u64 {
    let st = dst_stride(op);
    let recs = arena_alloc(b * st);
    let k = 0;
    while k < b fuel 100000000 {
        native_fill(op, recs + k * st);
        k = k + 1;
    }
    return recs;
}

fn ob_arg(i: u64) -> u64 {
    let n = ob_argv(i);
    let v = 0;
    let k = 0;
    while k < n && k < 64 fuel 64 {
        let c = ob_abuf[k];
        if c < '0' || c > '9' {
            exit(2);
        }
        if v > 100000000000000000 {
            exit(2);
        }
        v = v * 10 + (c - '0');
        k = k + 1;
    }
    return v;
}

@pre(o <= 80 && n <= 80) fn ob_txt(o: u64, n: u64) -> u64 {
    let k = o;
    let e = o + n;
    while k < e && k < 80 fuel 80 {
        put(ob_lit[k]);
        k = k + 1;
    }
    return 0;
}

// Whether src[s..e] is the name ob_nm[o..o+n] (or, with lit, ob_lit's).
@pre(o <= 80 && n <= 80) fn ob_is(s: u64, e: u64, o: u64, n: u64, lit: u64) -> u64 {
    if e < s || e - s != n {
        return 0;
    }
    let i = 0;
    let k = o;
    let j = s;
    while i < n && k < 80 && j < MAX_SRC fuel 80 {
        let c = 0;
        if lit != 0 {
            c = ob_lit[k];
        } else if k < 64 {
            c = ob_nm[k];
        } else {
            return 0;
        }
        if src[j] != c {
            return 0;
        }
        i = i + 1;
        k = k + 1;
        j = j + 1;
    }
    if i < n {
        return 0;
    }
    return 1;
}

// The state named ob_nm[o..o+n] (ob_lit[o..o+n] with lit), or n_states.
@pre(o <= 80 && n <= 80) fn ob_state_in(o: u64, n: u64, lit: u64) -> u64 {
    let v = 0;
    while v < n_states && v < MAX_STATES fuel MAX_STATES {
        if ob_is(st_s[v], st_e[v], o, n, lit) != 0 {
            return v;
        }
        v = v + 1;
    }
    return n_states;
}

@pre(o <= 80 && n <= 80) fn ob_state(o: u64, n: u64) -> u64 {
    return ob_state_in(o, n, 0);
}

// Cell (state named ob_nm[o..o+n], pool a, 0) = the limb slot s, if present.
@pre(o <= 80 && n <= 80) fn ob_set(o: u64, n: u64, a: u64, s: u64) -> u64 {
    let v = ob_state(o, n);
    if v < n_states {
        cell_set(v, a, 0, s);
    }
    return 0;
}

// Sorts ob_t[b..b+n) ascending.
@pre(b <= 256 && n <= OB_MAX_RUNS) fn ob_sort(b: u64, n: u64) -> u64 {
    let i = 1;
    while i < n fuel OB_MAX_RUNS {
        let j = i;
        while j > 0 && ob_t[b + j - 1] > ob_t[b + j] fuel OB_MAX_RUNS {
            let x = ob_t[b + j];
            ob_t[b + j] = ob_t[b + j - 1];
            ob_t[b + j - 1] = x;
            j = j - 1;
        }
        i = i + 1;
    }
    return 0;
}

@trusted("call2 into gen.tl's mapped code pages (the op at f, or the stub) n times; ns per call x 100")
fn ob_loop(f: u64, cp: u64, args: u64, n: u64) -> u64 {
    let t0 = ob_now();
    let i = 0;
    while i < n fuel 4000000000 {
        if call2(f, cp, args) != 0 {
            exit(96);
        }
        i = i + 1;
    }
    return (ob_now() - t0) * 100 / n;
}

// iters calls of f(recs, b) (a batched entry), all b records ok: ns per
// record.
@trusted("call2 into gen.tl's mapped code pages (the batched entry at f, or the stub) iters times on the b records at recs; ns per record x 100")
fn ob_bloop(f: u64, recs: u64, b: u64, iters: u64) -> u64 {
    let t0 = ob_now();
    let i = 0;
    while i < iters fuel 4000000000 {
        if call2(f, recs, b) != b {
            exit(96);
        }
        i = i + 1;
    }
    return (ob_now() - t0) * 100 / (iters * b);
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    ob_gen();
    let n = 200000;
    let runs = 41;
    if argc() > 1 {
        n = ob_arg(1);
    }
    if argc() > 2 {
        runs = ob_arg(2);
    }
    if runs == 0 || runs > OB_MAX_RUNS || n == 0 {
        exit(2);
    }
    // argv[3] = 1 benches transfer_from instead of transfer.
    let tf = 0;
    if argc() > 3 {
        tf = ob_arg(3);
    }
    let bsz = 0;
    if argc() > 4 {
        bsz = ob_arg(4);
    }
    if bsz > 100000000 {
        exit(2);
    }
    let op = 0;
    if tf != 0 {
        while op < n_ops && op < DST_MAX_OPS && ob_is(op_s[op], op_e[op], 43, 13, 1) == 0 fuel DST_MAX_OPS {
            op = op + 1;
        }
        if op >= n_ops || op >= DST_MAX_OPS || op_np[op] != 4 {
            exit(3);
        }
    } else {
        while op < n_ops && op < DST_MAX_OPS && ob_is(op_s[op], op_e[op], 24, 8, 1) == 0 fuel DST_MAX_OPS {
            op = op + 1;
        }
        if op >= n_ops || op >= DST_MAX_OPS || op_np[op] != 3 {
            exit(3);
        }
    }
    let ai = 0;
    if tf != 0 {
        // transfer_from(spender = pool 3, from = pool 1, to = pool 2, 1)
        // with allowance[from][spender] = 2^128 (finite: decremented).
        dst_argi[0] = 3;
        u_copy(SL_ARG0, SL_POOL + 3);
        ai = 1;
        u_set(SL_T, 0, 0, 1, 0);
        let va = ob_state_in(56, 9, 1);
        if va < n_states {
            cell_set(va, 1, 3, SL_T);
        }
    }
    // transfer(sender = pool 1, to = pool 2, amount = 1).
    dst_argi[ai] = 1;
    u_copy(SL_ARG0 + ai, SL_POOL + 1);
    dst_argi[ai + 1] = 2;
    u_copy(SL_ARG0 + ai + 1, SL_POOL + 2);
    dst_argi[ai + 2] = 0;
    u_set(SL_ARG0 + ai + 2, 1, 0, 0, 0);
    u_set(SL_T, 0, 0, 1, 0);
    ob_set(0, 7, 1, SL_T);
    u_set(SL_T, 1, 0, 0, 0);
    ob_set(7, 8, 1, SL_T);
    ob_set(15, 11, 2, SL_T);
    // The first call fills dst_cellp and dst_args as every DST call does.
    if ob_first(op) != 0 {
        exit(97);
    }
    let f = dst_code + dst_op_off[op];
    let cp = dst_cellp;
    let args = dst_args;
    let stub = ob_stub(bsz);
    if bsz != 0 {
        let recs = ob_recs(op, bsz);
        let iters = n / bsz;
        if iters == 0 {
            iters = 1;
        }
        let fb = dst_code + dst_op_boff[op];
        let r2 = 0;
        while r2 < runs fuel OB_MAX_RUNS {
            ob_t[r2] = ob_bloop(stub, recs, bsz, iters);
            ob_t[256 + r2] = ob_bloop(fb, recs, bsz, iters);
            r2 = r2 + 1;
        }
    } else {
        let r = 0;
        while r < runs fuel OB_MAX_RUNS {
            ob_t[r] = ob_loop(stub, cp, args, n);
            ob_t[256 + r] = ob_loop(f, cp, args, n);
            r = r + 1;
        }
    }
    ob_sort(0, runs);
    ob_sort(256, runs);
    let a0 = ob_t[0];
    let am = ob_t[runs / 2];
    let b0 = ob_t[256];
    let bm = ob_t[256 + runs / 2];
    ob_txt(0, 18);
    put_num(a0);
    ob_txt(18, 5);
    put_num(am);
    ob_txt(23, 9);
    ob_txt(13, 5);
    put_num(b0);
    ob_txt(18, 5);
    put_num(bm);
    ob_txt(32, 5);
    if b0 > a0 {
        put_num(b0 - a0);
    } else {
        put('0');
    }
    ob_txt(37, 6);
    put_num(runs);
    if bsz != 0 {
        put(' ');
        ob_txt(65, 6);
        put_num(bsz);
    }
    put('\n');
    flush();
    return 0;
}
