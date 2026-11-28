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
// Exits 3 if the program has no op transfer, 97 if the first call reverts.

const OB_MAX_RUNS = 255;
var ob_abuf: [u8; 64];
var ob_ts: [u8; 16];
var ob_lit: [u8; 80] = "opbench: stub min= med= transfer net= runs=transfer_fromallowancebatch=";
var ob_nm: [u8; 64] = "balancemay_sendmay_receiveinvalid_recipientreserved_recipient";

fn ob_now() -> u64 {
    if syscall6(228, 1, bufaddr(ob_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(ob_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn ob_arg(i: u64) -> u64 {
    let n = argv(i, ob_abuf, 0, 64);
    let v = 0;
    let k = 0;
    while k < n fuel 64 {
        let c = ob_abuf[k];
        if c < '0' || c > '9' {
            exit(2);
        }
        v = v * 10 + c - '0';
        k = k + 1;
    }
    return v;
}

fn ob_txt(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 80 {
        put(ob_lit[o + i]);
        i = i + 1;
    }
    return 0;
}

// Whether src[s..e] is the name ob_nm[o..o+n] (or, with lit, ob_lit's).
fn ob_is(s: u64, e: u64, o: u64, n: u64, lit: u64) -> u64 {
    if e - s != n {
        return 0;
    }
    let i = 0;
    while i < n fuel 64 {
        let c = ob_nm[(o + i) & 63];
        if lit != 0 {
            c = ob_lit[o + i];
        }
        if src[s + i] != c {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The state named ob_nm[o..o+n] (ob_lit[o..o+n] with lit), or n_states.
fn ob_state_in(o: u64, n: u64, lit: u64) -> u64 {
    let v = 0;
    while v < n_states fuel MAX_STATES {
        if ob_is(st_s[v], st_e[v], o, n, lit) != 0 {
            return v;
        }
        v = v + 1;
    }
    return n_states;
}

fn ob_state(o: u64, n: u64) -> u64 {
    return ob_state_in(o, n, 0);
}

// Cell (state named ob_nm[o..o+n], pool a, 0) = the limb slot s, if present.
fn ob_set(o: u64, n: u64, a: u64, s: u64) -> u64 {
    let v = ob_state(o, n);
    if v < n_states {
        cell_set(v, a, 0, s);
    }
    return 0;
}

fn ob_sort(a: u64, n: u64) -> u64 {
    let i = 1;
    while i < n fuel OB_MAX_RUNS {
        let j = i;
        while j > 0 && load64(a + 8 * (j - 1)) > load64(a + 8 * j) fuel OB_MAX_RUNS {
            let x = load64(a + 8 * j);
            store64(a + 8 * j, load64(a + 8 * (j - 1)));
            store64(a + 8 * (j - 1), x);
            j = j - 1;
        }
        i = i + 1;
    }
    return 0;
}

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
    program();
    pool_init();
    load_gen();
    map_code();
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
    let op = 0;
    if tf != 0 {
        while op < n_ops && ob_is(op_s[op], op_e[op], 43, 13, 1) == 0 fuel MAX_OPS {
            op = op + 1;
        }
        if op >= n_ops || op_np[op] != 4 {
            exit(3);
        }
    } else {
        while op < n_ops && ob_is(op_s[op], op_e[op], 24, 8, 1) == 0 fuel MAX_OPS {
            op = op + 1;
        }
        if op >= n_ops || op_np[op] != 3 {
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
    if native_run(op) != 0 {
        exit(97);
    }
    let f = dst_code + dst_op_off[op];
    let cp = dst_cellp;
    let args = dst_args;
    let stub = mmap(4096);
    if bsz != 0 {
        // mov rax, rsi; ret
        store8(stub, 0x48);
        store8(stub + 1, 0x89);
        store8(stub + 2, 0xf0);
        store8(stub + 3, 0xc3);
    } else {
        // xor eax, eax; ret
        store8(stub, 0x31);
        store8(stub + 1, 0xc0);
        store8(stub + 2, 0xc3);
    }
    mprotect(stub, 4096, 5);
    let ta = arena_alloc(8 * OB_MAX_RUNS);
    let tb = arena_alloc(8 * OB_MAX_RUNS);
    if bsz != 0 {
        let st = dst_stride(op);
        let recs = arena_alloc(bsz * st);
        let k = 0;
        while k < bsz fuel 100000000 {
            native_fill(op, recs + k * st);
            k = k + 1;
        }
        let iters = n / bsz;
        if iters == 0 {
            iters = 1;
        }
        let fb = dst_code + dst_op_boff[op];
        let r2 = 0;
        while r2 < runs fuel OB_MAX_RUNS {
            store64(ta + 8 * r2, ob_bloop(stub, recs, bsz, iters));
            store64(tb + 8 * r2, ob_bloop(fb, recs, bsz, iters));
            r2 = r2 + 1;
        }
    } else {
        let r = 0;
        while r < runs fuel OB_MAX_RUNS {
            store64(ta + 8 * r, ob_loop(stub, cp, args, n));
            store64(tb + 8 * r, ob_loop(f, cp, args, n));
            r = r + 1;
        }
    }
    ob_sort(ta, runs);
    ob_sort(tb, runs);
    let a0 = load64(ta);
    let am = load64(ta + 8 * (runs / 2));
    let b0 = load64(tb);
    let bm = load64(tb + 8 * (runs / 2));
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
@legacy;
