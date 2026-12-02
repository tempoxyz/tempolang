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
    // The attribute checks (tl0c/safety.tl) first: units and sealed types
    // (tl0c/units.tl) run from its sf_passes, and the sums they prove
    // cannot carry (sf_pv_final) are compiled without their jb trap.
    sf_check();
    sf_pv_final();
    gen_program();
    // @insns budgets (tl0c/cost.tl) on the code just emitted, and the
    // @tick, @drain, @blocks bounds over it (tl0c/tick.tl); not on
    // instrumented code (san.tl), whose counters and checks are extra, nor
    // with an optimization switched off (gen.tl t0_opt_full), whose code
    // grows
    if t0_cov == 0 && t0_asan == 0 && t0_opt_full() {
        ic_check();
        qk_check();
    }
    // TL_COLD: the cold blocks past the end (gen.tl t0_cold_move)
    t0_cold_move();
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
    sf_check();
    sf_pv_final();
    gen_program();
    t0_cold_move();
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
        // a forwarder compiled in place at every call has no code
        if asm_label_pos[lb] != 0 {
            t0_sym_line(asm_label_pos[lb], s + 1);
        }
        i = i + 1;
    }
    if t0_cold_pos != 0 {
        t0_sym_line(t0_cold_pos, SYM_CAP + 1);
        t0_sym_cold();
    }
    t0_sym_budgets();
    flush();
    return 0;
}

// tl0c_syms' budget lines (tl0c/effects.tl): each budget's function with
// its address range, up to the next function's start or the code's end.
fn t0_sym_budgets() -> u64 {
    let nb = bg_count();
    if nb > 1024 {
        fail_at(1, 0);
    }
    let b = 0;
    while b < nb fuel 1024 {
        let f = bg_fn_of(b);
        let i = 0;
        while i < n_fl fuel MAX_FN {
            let s = fl_sym[i];
            if s >= SYM_CAP {
                fail_at(1, 0);
            }
            if s + 1 == f {
                let pa = t0_sym_pos(s);
                let pe = asm_len + 1;
                if t0_cold_pos != 0 {
                    pe = t0_cold_pos;
                }
                // the next function in the source order with code of its
                // own there, else where that order ends (gen_program puts
                // the forwarders it left out after it)
                let de = t0_dfr_end;
                if de < ASM_MAX_LABELS && asm_label_pos[de] != 0 && asm_label_pos[de] < pe {
                    pe = asm_label_pos[de];
                }
                let k = i + 1;
                let fd = 0;
                while k < n_fl && fd == 0 fuel MAX_FN {
                    if k >= MAX_FN {
                        fail_at(1, 0);
                    }
                    if il_dfr[k] == 0 {
                        pe = t0_sym_pos(fl_sym[k]);
                        fd = 1;
                    }
                    k = k + 1;
                }
                bg_syms_line(b, ELF_TEXT_BASE + ELF_HDR, pa, pe);
            }
            i = i + 1;
        }
        b = b + 1;
    }
    return 0;
}

// The code position (asm_label_pos) of function symbol s's label.
fn t0_sym_pos(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let lb = fn_label[s];
    if lb >= ASM_MAX_LABELS {
        fail_at(1, 0);
    }
    return asm_label_pos[lb];
}

// tl0c_sums: the same checks, then which sums compile without their carry
// check (safety.tl sf_pv_report) instead of the ELF.
fn tl0c_sums() -> u64 {
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    sf_check();
    sf_pv_final();
    sf_pv_report();
    t0_df_report();
    flush();
    return 0;
}

// Under TL_FATAL (gen.tl t0_fatal), a line for each block t0_cold_move
// moved, at its cold code, named for the function it came from with
// ".cold" after it: an exit site or a halt helper's return address there
// (an if whose block always exits is cold) then names its function, where
// "_cold" alone would not. Without TL_FATAL the syms are as before.
fn t0_sym_cold() -> u64 {
    if t0_fatal == 0 {
        return 0;
    }
    // (an index out of its table, which t0_cold_move never leaves, is
    // skipped: no new halt site)
    let j = 0;
    while j < t0_cv_n && j < T0_CR_CAP fuel T0_CR_CAP {
        let i = t0_cv_s[j];
        let co = t0_cv_co[j];
        if i < MAX_FN && t0_cold_pos <= ASM_CAP && co <= ASM_CAP {
            let s = fl_sym[i];
            if s < SYM_CAP {
                t0_sym_text(t0_cold_pos + co, s + 1, 1);
            }
        }
        j = j + 1;
    }
    return 0;
}

// One line of tl0c_syms: pos is asm_label_pos (offset + 1, 0 for the
// entry), s is the symbol + 1 (0 for "_start").
fn t0_sym_line(pos: u64, s: u64) -> u64 {
    return t0_sym_text(pos, s, 0);
}

// t0_sym_line's text, with ".cold" after the name when cold is 1.
fn t0_sym_text(pos: u64, s: u64, cold: u64) -> u64 {
    let a = ELF_TEXT_BASE + ELF_HDR;
    if pos > 0 {
        a = a + pos - 1;
    }
    // 16 hex digits: sh is 64, 60, .., 4 at the top of the loop.
    let sh = 64;
    let i = 0;
    while i < 16 && sh >= 4 fuel 16 {
        i = i + 1;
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
    } else if s == SYM_CAP + 1 {
        // the cold blocks (gen.tl t0_cold_move)
        put('_');
        put('c');
        put('o');
        put('l');
        put('d');
    } else {
        // A symbol's spelling is in sym_pool.
        if s > SYM_CAP {
            fail_at(1, 0);
        }
        let n = sym_len[s - 1];
        let b = sym_start[s - 1];
        if n > MAX_SRC || b > POOL_CAP {
            fail_at(1, 0);
        }
        let k = 0;
        while k < n fuel MAX_SRC {
            let q = b + k;
            if q >= POOL_CAP {
                fail_at(1, 0);
            }
            put(sym_pool[q]);
            k = k + 1;
        }
        if cold == 1 {
            put('.');
            put('c');
            put('o');
            put('l');
            put('d');
        }
    }
    put(10);
    return 0;
}
