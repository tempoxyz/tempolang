// ctx86: the machine-code half of the constant-time checks. ctlint
// (crypto/ctlint.tl) checks the tl0 source of every ct_ function; ctx86
// runs the tl0 compiler itself (tl0c's passes, in process, as tl0c_main
// does) on a whole program and checks the code it emitted for each ct_
// function:
//
//   jcc    every conditional jump goes to the trap (checked + - *, bounds,
//          fuel, the depth guard) or is a while loop's exit: its target is
//          right after the loop's backward jmp, which lands at or before
//          the jump (the loop's head); an if, && or || compiles to neither
//   call   every call goes to another ct_ function
//
// So neither the source nor the compiler's lowering puts a data-dependent
// branch or a call to unchecked code in a ct_ function unseen; ctlint's
// loop rule makes the loop conditions public. Every jump and call tl0c
// emits in a function body is a rel32 fixup of x86.tl's label table, so the
// fixup list names them all.
//
//   ctx86 LIST    LIST a build list (such as src-tl/tests/crypto_x25519.files:
//                 paths relative to src-tl/, run from the checkout); prints
//                 one line per violation and a summary; exit 1 on any.
//
// build: tlc build0 rt.tl x86.tl elf.tl tl0c/lex.tl tl0c/scope.tl
// tl0c/parse.tl tl0c/gen.tl tl0c/safety.tl tl0c/units.tl crypto/ctx86.tl -o ctx86

var cx_arg: [u8; 512];
var cx_list: [u8; 65536];
var cx_path: [u8; 512];
var cx_pre: [u8; 16] = "src-tl/";
var cx_m_open: [u8; 32] = "ctx86: cannot open ";
var cx_m_jcc: [u8; 64] = ": conditional jump that is neither the trap nor a loop exit\n";
var cx_m_call: [u8; 64] = ": call to a function that is not ct_\n";
var cx_fn_start: [u64; MAX_FN];
var cx_nviol: u64;

// The NUL-terminated string at a (n bytes mapped; stops at n).
@span(a, n)
@pre(n <= 512)
fn cx_puts(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(a + i) != 0 fuel 512 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

// open(2) for reading of the NUL-terminated path at p, and close(2).
@trusted("open(2) of a NUL-terminated path in a 512-byte global (cx_path, cx_arg)")
fn cx_open(p: u64) -> u64 {
    return syscall6(2, p, 0, 0, 0, 0, 0);
}

// read(2) from fd into src[off..MAX_SRC] and into cx_list[m..65535].
@trusted("read(2) into src[off..MAX_SRC], off <= MAX_SRC checked here")
fn cx_read_src(fd: u64, off: u64) -> u64 {
    if off > MAX_SRC {
        return 0;
    }
    return read(fd, src, off, MAX_SRC - off);
}

@trusted("read(2) into cx_list[m..65535], m <= 65535 checked here")
fn cx_read_lst(fd: u64, m: u64) -> u64 {
    if m > 65535 {
        return 0;
    }
    return read(fd, cx_list, m, 65535 - m);
}

// argv 1 into cx_arg[0..511]: its length.
@trusted("copies argv 1 into cx_arg[0..511]")
fn cx_argv1() -> u64 {
    return argv(1, cx_arg, 0, 511);
}

@trusted("close(2) of an fd this file opened")
fn cx_close(fd: u64) -> u64 {
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return 0;
}

// Append the file at cx_path to src (rt.tl's input buffer), then a newline
// and the 0x1c file separator, as scripts/test.sh's build does.
fn cx_add_file() -> u64 {
    let fd = cx_open(bufaddr(cx_path));
    if fd >= 0x8000000000000000 {
        cx_puts(cx_m_open, 32);
        cx_puts(cx_path, 512);
        put('\n');
        flush();
        rt_fatal(2);
    }
    let l = len;
    if l >= MAX_SRC - 2 {
        rt_fatal(3);
    }
    // every read but the last adds a byte, so MAX_SRC reads fill src
    let it = 0;
    while it < MAX_SRC fuel MAX_SRC {
        let r = cx_read_src(fd, l);
        if r == 0 {
            break;
        }
        if r > MAX_SRC - l {
            rt_fatal(2);
        }
        l = l + r;
        if l + 2 >= MAX_SRC {
            rt_fatal(3);
        }
        it = it + 1;
    }
    cx_close(fd);
    src[l] = '\n';
    src[l + 1] = 28;
    len = l + 2;
    return 0;
}

// Read the build list named by argv 1 and concatenate its files into src.
fn cx_read_list() -> u64 {
    let n = cx_argv1();
    if n > 511 {
        rt_fatal(2);
    }
    cx_arg[n] = 0;
    let fd = cx_open(bufaddr(cx_arg));
    if fd >= 0x8000000000000000 {
        cx_puts(cx_m_open, 32);
        cx_puts(cx_arg, 512);
        put('\n');
        flush();
        rt_fatal(2);
    }
    let m = 0;
    let it = 0;
    while it < 65536 && m < 65535 fuel 65536 {
        let r = cx_read_lst(fd, m);
        if r == 0 || r > 65535 - m {
            break;
        }
        m = m + r;
        it = it + 1;
    }
    cx_close(fd);
    if m > 65535 {
        rt_fatal(2);
    }
    let i = 0;
    // each path takes at least one byte of the list
    let t = 0;
    while t < 65536 && i < m fuel 65536 {
        while i < m && i < 65535 && (cx_list[i] == ' ' || cx_list[i] == '\n' || cx_list[i] == '\t') fuel 65536 {
            i = i + 1;
        }
        if i >= m {
            break;
        }
        let k = 0;
        while k < 7 fuel 8 {
            cx_path[k] = cx_pre[k];
            k = k + 1;
        }
        while i < m && i < 65535 && cx_list[i] != ' ' && cx_list[i] != '\n' && cx_list[i] != '\t' && k < 511 fuel 65536 {
            cx_path[k] = cx_list[i];
            k = k + 1;
            i = i + 1;
        }
        cx_path[k] = 0;
        cx_add_file();
        t = t + 1;
    }
    return 0;
}

// Does symbol s's name start with ct_?
fn cx_is_ct(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    if a >= POOL_CAP - 2 {
        return 0;
    }
    return sym_len[s] > 3 && sym_pool[a] == 'c' && sym_pool[a + 1] == 't' && sym_pool[a + 2] == '_';
}

fn cx_put_sym(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    if a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let j = a + i;
        if j >= POOL_CAP {
            return 0;
        }
        put(sym_pool[j]);
        i = i + 1;
    }
    return 0;
}

fn cx_label() -> u64 {
    put('c');
    put('t');
    put('x');
    put('8');
    put('6');
    put(' ');
    cx_puts(cx_arg, 512);
    put(':');
    put(' ');
    return 0;
}

// x + 1, or x at 2^64 - 1 (a count).
fn cx_inc(x: u64) -> u64 {
    if x == 0xffffffffffffffff {
        return x;
    }
    return x + 1;
}

@span(msg, 64)
fn cx_viol(s: u64, off: u64, msg: u64) -> u64 {
    cx_nviol = cx_inc(cx_nviol);
    cx_label();
    cx_put_sym(s);
    put('+');
    put_num(off);
    cx_puts(msg, 64);
    return 0;
}

// The signed 32-bit value at asm_code[p..p + 4].
fn cx_rel32(p: u64) -> u64 {
    if p >= ASM_CAP - 3 {
        rt_fatal(4);
    }
    return asm_code[p] | (asm_code[p + 1] << 8) | (asm_code[p + 2] << 16) | (asm_code[p + 3] << 24);
}

// The code offset of label l (its position, which x86.tl stores plus 1).
fn cx_pos(l: u64) -> u64 {
    if l >= ASM_MAX_LABELS {
        rt_fatal(4);
    }
    let v = asm_label_pos[l];
    if v == 0 || v > ASM_CAP {
        rt_fatal(4);
    }
    return v - 1;
}

// The code offset of function i's label.
fn cx_fn_pos(i: u64) -> u64 {
    if i >= MAX_FN {
        rt_fatal(4);
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        rt_fatal(4);
    }
    return cx_pos(fn_label[s]);
}

// tl0c's passes over src, as tl0c_main runs them.
@trusted("tl0c's lexer, scopes, parser and generator: tl0c/gen.tl keeps @legacy for its recursive generator")
fn cx_compile() -> u64 {
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    // The checks first, as tl0c_main: the sums they prove cannot carry
    // compile without their jb trap (tl0c/safety.tl sf_pv_final). Report
    // mode: a program the checks reject (x86bad) still compiles here.
    sf_rep = 1;
    sf_check();
    sf_pv_final();
    gen_program();
    return 0;
}

var cx_ntrap: u64;
var cx_nloop: u64;
var cx_ncall: u64;

// Is fixup k's target, the call at at, a ct_ function's start?
fn cx_call_ok(tgt: u64) -> u64 {
    let j = 0;
    let ok = 0;
    while j < n_fl && j < MAX_FN fuel MAX_FN {
        if cx_fn_start[j] == tgt && cx_is_ct(fl_sym[j]) {
            ok = 1;
        }
        j = j + 1;
    }
    return ok;
}

// Check the jumps and calls of ct_ function s at code a..b.
fn cx_scan(s: u64, a: u64, b: u64, trap: u64) -> u64 {
    let k = 0;
    while k < asm_n_fixups && k < ASM_MAX_FIXUPS fuel ASM_MAX_FIXUPS {
        let at = asm_fix_at[k];
        if at >= a && at < b && at >= 2 && at < ASM_CAP {
            let tgt = cx_pos(asm_fix_label[k]);
            if asm_code[at - 2] == 0x0f && (asm_code[at - 1] & 0xf0) == 0x80 {
                if tgt == trap {
                    cx_ntrap = cx_inc(cx_ntrap);
                } else {
                    // a loop exit: jmp rel32 (backward, to at or
                    // before this jump) right before the target
                    let ok = 0;
                    if a < ASM_CAP && tgt >= a + 5 && tgt <= b && asm_code[tgt - 5] == 0xe9 {
                        let rel = cx_rel32(tgt - 4);
                        if rel >= 0x80000000 && rel < 0x100000000 {
                            let back = 0x100000000 - rel;
                            if back <= tgt && tgt - back >= a && tgt - back <= at - 2 {
                                ok = 1;
                            }
                        }
                    }
                    if ok {
                        cx_nloop = cx_inc(cx_nloop);
                    } else {
                        let off = at - a;
                        if off < 2 {
                            rt_fatal(4);
                        }
                        cx_viol(s, off - 2, cx_m_jcc);
                    }
                }
            } else if asm_code[at - 1] == 0xe8 {
                cx_ncall = cx_inc(cx_ncall);
                if !cx_call_ok(tgt) {
                    let off = at - a;
                    if off < 1 {
                        rt_fatal(4);
                    }
                    cx_viol(s, off - 1, cx_m_call);
                }
            }
        }
        k = k + 1;
    }
    return 0;
}

fn main() -> u64 {
    cx_read_list();
    cx_compile();
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        cx_fn_start[i] = cx_fn_pos(i);
        i = i + 1;
    }
    let trap = cx_pos(t0_g_trap);
    let nct = 0;
    let bytes = 0;
    i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let s = fl_sym[i];
        if cx_is_ct(s) {
            nct = cx_inc(nct);
            let a = cx_fn_start[i];
            let b = asm_len;
            if i + 1 < n_fl && i + 1 < MAX_FN {
                b = cx_fn_start[i + 1];
            }
            if b >= a && b - a < ASM_CAP && bytes < 0x8000000000000000 {
                bytes = bytes + (b - a);
            }
            cx_scan(s, a, b, trap);
        }
        i = i + 1;
    }
    cx_label();
    put_num(nct);
    put(' ');
    put('c');
    put('t');
    put('_');
    put(' ');
    put_num(bytes);
    put(' ');
    put('B');
    put(' ');
    put_num(cx_ntrap);
    put(' ');
    put('t');
    put('r');
    put('a');
    put('p');
    put(' ');
    put_num(cx_nloop);
    put(' ');
    put('l');
    put('o');
    put('o');
    put('p');
    put(' ');
    put_num(cx_ncall);
    put(' ');
    put('c');
    put('a');
    put('l');
    put('l');
    put(' ');
    put_num(cx_nviol);
    put(' ');
    put('v');
    put('\n');
    flush();
    if cx_nviol != 0 {
        return 1;
    }
    return 0;
}
