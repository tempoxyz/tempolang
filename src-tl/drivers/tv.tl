// Driver for translation validation (src-tl/tv.tl): reads a tl-ledger
// program on stdin, compiles it with gen.tl and validates every op's code.
// Built from rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl tv.tl drivers/tv.tl.
// Prints "tv <op> ok cases=N paths=N" or "tv <op> FAIL why=W at=0xPOS" per
// op, then "tv validated V/N ops cases=C paths=P" and exits 0 iff every op
// validated. With the argument "mutate" it then mutates the code (each jcc
// condition, each ALU opcode, each load/store displacement, each immediate)
// one byte at a time and prints "tv mutants killed K/M": a mutant is killed
// when validation rejects it (or the mutated op still validates because the
// mutation was equivalent; those are listed as "survived"). With "swap" it
// instead swaps the operands of every commutative source form (a + b,
// a == b, a != b) and validates again (the code is unchanged: every op must
// still validate, "tv swapped commutative N ok"), then swaps one
// non-commutative form at a time (a - b, a < b, ...) and prints "tv swap
// mutants killed K/M": a mutant is killed when some op is rejected.

var tvd_arg: [u8; 16];
var tvd_txt: [u8; 80] = "tv  ok cases= paths= FAIL why= at=validated  opsmutants killed  cases=";

fn tvd_puts(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 80 {
        put(tvd_txt[o + i]);
        i = i + 1;
    }
    return 0;
}

fn tvd_hex(v: u64) -> u64 {
    put('0');
    put('x');
    let n = 1;
    while (v >> (4 * n)) != 0 && n < 16 fuel 16 {
        n = n + 1;
    }
    while n > 0 fuel 16 {
        n = n - 1;
        let d = (v >> (4 * n)) & 15;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
    }
    return 0;
}

// One mutant of op o at byte p: new value nv. 1 if validation rejects it.
fn tvd_mutant(o: u64, p: u64, nv: u64) -> u64 {
    let old = asm_code[p];
    asm_code[p] = nv;
    let r = tv_op(o);
    asm_code[p] = old;
    return r;
}

var tvd_killed: u64;
var tvd_total: u64;

fn tvd_try(o: u64, p: u64, nv: u64) -> u64 {
    tvd_total = tvd_total + 1;
    if tvd_mutant(o, p, nv) {
        tvd_killed = tvd_killed + 1;
    } else {
        put('s');
        put('u');
        put('r');
        put('v');
        put(' ');
        put_src(op_s[o], op_e[o]);
        put(' ');
        tvd_hex(p);
        put(' ');
        tvd_hex(nv);
        put('\n');
    }
    return 0;
}

// Linear sweep of op o's code, mutating instructions gen.tl emits.
fn tvd_mutate(o: u64) -> u64 {
    let pc = g_op_off[o];
    let end = pc + g_op_len[o];
    while pc < end fuel 1048576 {
        let b = asm_code[pc];
        let rex = 0;
        let q = pc;
        if b >= 0x40 && b <= 0x4f {
            rex = b;
            q = q + 1;
            b = asm_code[q];
        }
        if b == 0x0f && asm_code[q + 1] >= 0x82 && asm_code[q + 1] <= 0x85 {
            tvd_try(o, q + 1, asm_code[q + 1] ^ 1);
            pc = q + 6;
        } else if b == 0x0f {
            pc = q + 2;
        } else if b == 0xe9 {
            pc = q + 5;
        } else if b >= 0xb8 && b <= 0xbf {
            tvd_try(o, q + 1, asm_code[q + 1] ^ 1);
            if rex & 8 {
                pc = q + 9;
            } else {
                pc = q + 5;
            }
        } else if b == 0x81 {
            pc = q + 6;
        } else if b == 0x89 || b == 0x8b || alu_code(b) != 9 {
            let m = asm_code[q + 1];
            let op = alu_code(b);
            if op == 0 || op == 1 {
                tvd_try(o, q, b ^ 0x10);
            } else if op == 2 || op == 3 {
                tvd_try(o, q, b ^ 0x30);
            } else if op == 4 {
                tvd_try(o, q, b ^ 0x38);
            }
            // The register field: another register.
            if (m >> 6) != 3 || op != 4 {
                tvd_try(o, q + 1, m ^ 8);
            }
            let len = 2;
            if (m >> 6) == 1 {
                tvd_try(o, q + 2, asm_code[q + 2] ^ 8);
                len = 3;
            } else if (m >> 6) == 2 {
                tvd_try(o, q + 2, asm_code[q + 2] ^ 8);
                len = 6;
            }
            pc = q + len;
        } else {
            pc = q + 1;
        }
    }
    return 0;
}

fn tvd_all() -> u64 {
    let o = 0;
    let ok = 0;
    while o < n_ops fuel MAX_OPS {
        if tv_op(o) == 0 {
            ok = ok + 1;
        }
        o = o + 1;
    }
    return ok;
}

fn tvd_swap_e(i: u64) -> u64 {
    let t = e_a[i];
    e_a[i] = e_b[i];
    e_b[i] = t;
    return 0;
}

fn tvd_swap_a(i: u64) -> u64 {
    let t = a_y[i];
    a_y[i] = a_z[i];
    a_z[i] = t;
    return 0;
}

// The "swap" mode; ok is the number of ops validated unmutated.
fn tvd_swap() -> u64 {
    let n = 0;
    let i = 0;
    while i < n_exprs fuel MAX_EXPRS {
        if ek[i] == 5 {
            tvd_swap_e(i);
            n = n + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < n_atoms fuel MAX_ATOMS {
        if ak[i] != 1 && a_x[i] >= 4 {
            tvd_swap_a(i);
            n = n + 1;
        }
        i = i + 1;
    }
    let ok = tvd_all();
    put('t');
    put('v');
    put(' ');
    put('s');
    put('w');
    put('a');
    put('p');
    put(' ');
    put_num(n);
    put(' ');
    put_num(ok);
    put('/');
    put_num(n_ops);
    put('
');
    let bad = ok != n_ops;
    let k = 0;
    let m = 0;
    i = 0;
    while i < n_exprs fuel MAX_EXPRS {
        if ek[i] > 5 && e_a[i] != e_b[i] {
            tvd_swap_e(i);
            m = m + 1;
            if tvd_all() != n_ops {
                k = k + 1;
            }
            tvd_swap_e(i);
        }
        i = i + 1;
    }
    i = 0;
    while i < n_atoms fuel MAX_ATOMS {
        if ak[i] != 1 && a_x[i] < 4 && a_y[i] != a_z[i] {
            tvd_swap_a(i);
            m = m + 1;
            if tvd_all() != n_ops {
                k = k + 1;
            }
            tvd_swap_a(i);
        }
        i = i + 1;
    }
    tvd_puts(0, 3);
    put('s');
    put('w');
    put('a');
    put('p');
    put(' ');
    tvd_puts(48,15);
    put_num(k);
    put('/');
    put_num(m);
    put('
');
    return bad;
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    if compile() != 0 {
        put('e');
        put('r');
        put('r');
        put('\n');
        flush();
        exit(1);
    }
    tv_init();
    let ok = 0;
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        tvd_puts(0, 3);
        put_src(op_s[o], op_e[o]);
        if tv_op(o) == 0 {
            ok = ok + 1;
            tvd_puts(3,10);
            put_num(tv_cases);
            tvd_puts(13,7);
            put_num(tv_paths);
        } else {
            tvd_puts(20,10);
            put_num(tv_why);
            tvd_puts(30,4);
            tvd_hex(tv_at);
        }
        put('\n');
        o = o + 1;
    }
    tvd_puts(0, 3);
    tvd_puts(34,10);
    put_num(ok);
    put('/');
    put_num(n_ops);
    tvd_puts(44,4);
    tvd_puts(63,7);
    put_num(tv_tot_cases);
    tvd_puts(13,7);
    put_num(tv_tot_paths);
    put('\n');
    let mut_ = 0;
    if argc() > 1 {
        let n = argv(1, tvd_arg, 0, 16);
        if n == 6 && tvd_arg[0] == 'm' {
            mut_ = 1;
        }
        if n == 4 && tvd_arg[0] == 's' && ok == n_ops {
            let b = tvd_swap();
            flush();
            exit(b);
        }
    }
    if mut_ && ok == n_ops {
        tvd_killed = 0;
        tvd_total = 0;
        o = 0;
        while o < n_ops fuel MAX_OPS {
            tvd_mutate(o);
            o = o + 1;
        }
        tvd_puts(0, 3);
        tvd_puts(48,15);
        put_num(tvd_killed);
        put('/');
        put_num(tvd_total);
        put('\n');
    }
    flush();
    if ok != n_ops {
        exit(1);
    }
    return 0;
}

@legacy;
