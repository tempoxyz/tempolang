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

fn cx_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 512 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

// Append the file at cx_path to src (rt.tl's input buffer), then a newline
// and the 0x1c file separator, as scripts/test.sh's build does.
fn cx_add_file() -> u64 {
    let fd = syscall6(2, bufaddr(cx_path), 0, 0, 0, 0, 0);
    if fd >= 0x8000000000000000 {
        cx_puts(bufaddr(cx_m_open));
        cx_puts(bufaddr(cx_path));
        put('\n');
        flush();
        exit(2);
    }
    while 1 fuel 1073741824 {
        let r = read(fd, src, len, MAX_SRC - len);
        if r == 0 {
            break;
        }
        if r > MAX_SRC {
            exit(2);
        }
        len = len + r;
        if len + 2 >= MAX_SRC {
            exit(3);
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    src[len] = '\n';
    src[len + 1] = 28;
    len = len + 2;
    return 0;
}

// Read the build list named by argv 1 and concatenate its files into src.
fn cx_read_list() -> u64 {
    let n = argv(1, cx_arg, 0, 511);
    cx_arg[n] = 0;
    let fd = syscall6(2, bufaddr(cx_arg), 0, 0, 0, 0, 0);
    if fd >= 0x8000000000000000 {
        cx_puts(bufaddr(cx_m_open));
        cx_puts(bufaddr(cx_arg));
        put('\n');
        flush();
        exit(2);
    }
    let m = 0;
    while 1 fuel 65536 {
        let r = read(fd, cx_list, m, 65535 - m);
        if r == 0 || r > 65536 {
            break;
        }
        m = m + r;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let i = 0;
    while i < m fuel 65536 {
        while i < m && (cx_list[i] == ' ' || cx_list[i] == '\n' || cx_list[i] == '\t') fuel 65536 {
            i = i + 1;
        }
        if i == m {
            break;
        }
        let k = 0;
        while k < 7 fuel 8 {
            cx_path[k] = cx_pre[k];
            k = k + 1;
        }
        while i < m && cx_list[i] != ' ' && cx_list[i] != '\n' && cx_list[i] != '\t' && k < 511 fuel 65536 {
            cx_path[k] = cx_list[i];
            k = k + 1;
            i = i + 1;
        }
        cx_path[k] = 0;
        cx_add_file();
    }
    return 0;
}

// Does symbol s's name start with ct_?
fn cx_is_ct(s: u64) -> u64 {
    let a = sym_start[s];
    return sym_len[s] > 3 && sym_pool[a] == 'c' && sym_pool[a + 1] == 't' && sym_pool[a + 2] == '_';
}

fn cx_put_sym(s: u64) -> u64 {
    let i = 0;
    while i < sym_len[s] fuel 4096 {
        put(sym_pool[sym_start[s] + i]);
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
    cx_puts(bufaddr(cx_arg));
    put(':');
    put(' ');
    return 0;
}

fn cx_viol(s: u64, off: u64, msg: u64) -> u64 {
    cx_nviol = cx_nviol + 1;
    cx_label();
    cx_put_sym(s);
    put('+');
    put_num(off);
    cx_puts(msg);
    return 0;
}

// The signed 32-bit value at asm_code[p..p + 4].
fn cx_rel32(p: u64) -> u64 {
    return asm_code[p] | (asm_code[p + 1] << 8) | (asm_code[p + 2] << 16) | (asm_code[p + 3] << 24);
}

fn main() -> u64 {
    cx_read_list();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    gen_program();
    let i = 0;
    while i < n_fl fuel MAX_FN {
        cx_fn_start[i] = asm_label_pos[fn_label[fl_sym[i]]] - 1;
        i = i + 1;
    }
    let trap = asm_label_pos[t0_g_trap] - 1;
    let nct = 0;
    let nloop = 0;
    let ntrap = 0;
    let ncall = 0;
    let bytes = 0;
    i = 0;
    while i < n_fl fuel MAX_FN {
        let s = fl_sym[i];
        if cx_is_ct(s) {
            nct = nct + 1;
            let a = cx_fn_start[i];
            let b = asm_len;
            if i + 1 < n_fl {
                b = cx_fn_start[i + 1];
            }
            bytes = bytes + (b - a);
            let k = 0;
            while k < asm_n_fixups fuel ASM_MAX_FIXUPS {
                let at = asm_fix_at[k];
                if at >= a && at < b {
                    let tgt = asm_label_pos[asm_fix_label[k]] - 1;
                    if asm_code[at - 2] == 0x0f && (asm_code[at - 1] & 0xf0) == 0x80 {
                        if tgt == trap {
                            ntrap = ntrap + 1;
                        } else {
                            // a loop exit: jmp rel32 (backward, to at or
                            // before this jump) right before the target
                            let ok = 0;
                            if tgt >= a + 5 && tgt <= b && asm_code[tgt - 5] == 0xe9 {
                                let rel = cx_rel32(tgt - 4);
                                if rel >= 0x80000000 {
                                    let back = 0x100000000 - rel;
                                    if back <= tgt && tgt - back >= a && tgt - back <= at - 2 {
                                        ok = 1;
                                    }
                                }
                            }
                            if ok {
                                nloop = nloop + 1;
                            } else {
                                cx_viol(s, at - 2 - a, bufaddr(cx_m_jcc));
                            }
                        }
                    } else if asm_code[at - 1] == 0xe8 {
                        ncall = ncall + 1;
                        let j = 0;
                        let ok = 0;
                        while j < n_fl fuel MAX_FN {
                            if cx_fn_start[j] == tgt && cx_is_ct(fl_sym[j]) {
                                ok = 1;
                            }
                            j = j + 1;
                        }
                        if !ok {
                            cx_viol(s, at - 1 - a, bufaddr(cx_m_call));
                        }
                    }
                }
                k = k + 1;
            }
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
    put_num(ntrap);
    put(' ');
    put('t');
    put('r');
    put('a');
    put('p');
    put(' ');
    put_num(nloop);
    put(' ');
    put('l');
    put('o');
    put('o');
    put('p');
    put(' ');
    put_num(ncall);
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
@legacy;
