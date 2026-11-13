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
    t0_scope();
    decls();
    gen_program();
    // The attribute checks (tl0c/safety.tl), on a program pass 2 accepted.
    sf_check();
    if asm_len > ELF_CODE_CAP {
        t0_fail(45);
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
