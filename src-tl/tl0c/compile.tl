// tl0c_main: the tl0 compiler (a port of stage0, src/tl0 until it was
// deleted). It reads one tl0 program from stdin (several files are given as
// their concatenation, each followed by a newline) and writes the static
// x86-64 ELF executable to stdout, byte for byte what stage0 wrote. On a
// compile error it writes "tl0c: error <code> line <line>" to stderr and
// exits 1. tl0c/main.tl runs it as tl0c; tlc.tl as tlc build0.

fn tl0c_main() -> u64 {
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    gen_program();
    // The attribute checks (tl0c/safety.tl), on a program pass 2 accepted.
    sf_check();
    // Units and sealed types (tl0c/units.tl).
    un_check();
    if asm_len > ELF_CODE_CAP {
        t0_lim(12);
    }
    let i = 0;
    while i < asm_len fuel ELF_CODE_CAP {
        elf_code[i] = asm_code[i];
        i = i + 1;
    }
    elf_code_len = asm_len;
    elf_data_size = data_size;
    elf_write();
    flush();
    return 0;
}

// tl0c_syms: the same compile, but instead of the ELF it writes one line
// per function, "<hex address> <name>", in code order: the addresses the
// ELF of the same program has (tl0c's output depends only on the source),
// so a profiler's samples on that ELF map back to functions
// (scripts/prof.sh). "_start" is the entry and "_rt" the runtime routines
// before the first function.
fn tl0c_syms() -> u64 {
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    gen_program();
    sf_check();
    un_check();
    t0_sym_line(0, 0);
    let i = 0;
    while i < n_fl fuel MAX_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        let lb = fn_label[s];
        if lb >= ASM_MAX_LABELS {
            fail_at(1, 0);
        }
        t0_sym_line(asm_label_pos[lb], s + 1);
        i = i + 1;
    }
    flush();
    return 0;
}

// One line of tl0c_syms: pos is asm_label_pos (offset + 1, 0 for the
// entry), s is the symbol + 1 (0 for "_start").
fn t0_sym_line(pos: u64, s: u64) -> u64 {
    let a = ELF_TEXT_BASE + ELF_HDR;
    if pos > 0 {
        a = a + pos - 1;
    }
    let sh = 64;
    while sh > 0 fuel 16 {
        sh = sh - 4;
        let d = (a >> sh) & 15;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
    }
    put(' ');
    if s == 0 {
        put('_');
        put('s');
        put('t');
        put('a');
        put('r');
        put('t');
    } else {
        let k = 0;
        while k < sym_len[s - 1] fuel MAX_SRC {
            put(sym_pool[sym_start[s - 1] + k]);
            k = k + 1;
        }
    }
    put(10);
    return 0;
}
@legacy;
