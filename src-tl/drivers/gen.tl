// Driver for tests/selfhost_gen.rs: reads a tl-ledger program on stdin,
// parses it with src-tl/parse.tl, compiles it with src-tl/gen.tl and prints
// what tlc gen does: first the code as one line of lowercase hex (the bytes
// tlc gen writes to its output file), then tlc gen's report without the
// "<out>: " prefix of its first line, the op table and the error table.
// Built from rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl drivers/gen.tl.
// A program compile refuses prints "error <message>" and exits 1, the
// message as tempolang::x86::compile's Err; a parse error prints parse.tl's
// "error <kind> <line>" and exits 1. tl0 has no type checker yet, so the
// driver compiles whatever parses: tlc gen checks first.

var gd_text: [u8; 175] = " bytes of x86-64 (SysV: rdi = cell pointers, rsi = args, rax = 0 or error index)\n bytes    cells: [error op ``: line ` follows a state write`: more than 64 cells, ]\n  error : ";

fn gd_puts(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 256 {
        put(gd_text[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gd_hex(d: u64) -> u64 {
    if d < 10 {
        put('0' + d);
    } else {
        put('a' + d - 10);
    }
    return 0;
}

// {:#06x}: 0x and at least four hex digits.
fn gd_hex4(v: u64) -> u64 {
    put('0');
    put('x');
    let n = 4;
    while (v >> (4 * n)) != 0 && n < 16 fuel 16 {
        n = n + 1;
    }
    while n > 0 fuel 16 {
        n = n - 1;
        gd_hex((v >> (4 * n)) & 15);
    }
    return 0;
}

fn gd_digits(v: u64) -> u64 {
    let n = 1;
    while v >= 10 fuel 20 {
        v = v / 10;
        n = n + 1;
    }
    return n;
}

// {:4}: right-aligned in four columns.
fn gd_num4(v: u64) -> u64 {
    let n = gd_digits(v);
    while n < 4 fuel 4 {
        put(' ');
        n = n + 1;
    }
    put_num(v);
    return 0;
}

fn gd_param(op_i: u64, k: u64) -> u64 {
    put_src(pa_s[op_p0[op_i] + k], pa_e[op_p0[op_i] + k]);
    return 0;
}

fn gd_slot(op_i: u64, sl: u64) -> u64 {
    if sl < G_MAP {
        put_src(st_s[sl], st_e[sl]);
        return 0;
    }
    let v = sl - G_MAP;
    let st = v >> 16;
    put_src(st_s[st], st_e[st]);
    put('[');
    gd_param(op_i, (v >> 8) & 255);
    put(']');
    if (v & 255) != NO_KEY {
        put('[');
        gd_param(op_i, v & 255);
        put(']');
    }
    return 0;
}

fn main() -> u64 {
    init_words();
    read_all();
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    if compile() != 0 {
        gd_puts(99, 10);
        put_src(op_s[g_fail_op], op_e[g_fail_op]);
        if g_fail == 1 {
            gd_puts(109, 8);
            put_num(s_line[g_fail_stmt]);
            put(':');
            put(' ');
            put(96);
            put_src(s_ts[g_fail_stmt], s_te[g_fail_stmt]);
            gd_puts(117, 23);
        } else {
            gd_puts(140, 21);
        }
        put('\n');
        flush();
        exit(1);
    }
    let i = 0;
    while i < asm_len fuel ASM_CAP {
        gd_hex(asm_code[i] >> 4);
        gd_hex(asm_code[i] & 15);
        i = i + 1;
    }
    put('\n');
    put_num(asm_len);
    gd_puts(0, 81);
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        put(' ');
        put(' ');
        gd_hex4(g_op_off[o]);
        put(' ');
        gd_num4(g_op_len[o]);
        gd_puts(81, 8);
        put_src(op_s[o], op_e[o]);
        gd_puts(89, 10);
        let k = 0;
        while k < g_op_ns[o] fuel G_MAX_SLOTS {
            if k != 0 {
                gd_puts(161, 2);
            }
            gd_slot(o, g_all_slot[g_op_s0[o] + k]);
            k = k + 1;
        }
        gd_puts(163, 2);
        o = o + 1;
    }
    i = 0;
    while i < g_n_errs fuel MAX_STMTS {
        gd_puts(165, 8);
        put_num(i + 1);
        gd_puts(173, 2);
        put_src(g_err_s[i], g_err_e[i]);
        put('\n');
        i = i + 1;
    }
    flush();
    return 0;
}
