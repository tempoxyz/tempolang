// Driver for tvx (src-tl/tvx.tl): translation validation of tl0c's x86-64
// code for a tl0 program, function by function. Built from tl0c's files
// (scripts/test.sh's tl0c list without tl0c/main.tl), sys.tl, tvx.tl and
// this file (scripts/tvx.sh).
//
//   tvx ELF SYMS LABEL [NAME | %K/N | BASE_ELF BASE_SYMS] < SOURCE
//
// SOURCE is the program tl0c compiled to ELF (byte for byte what it read),
// SYMS its "tlc build0 syms". Prints "tvx: FAIL <function>: ..." per
// function whose code disagrees with its body (with NAME, every result of
// that function alone; with %K/N, the functions whose index is K mod N;
// with LABEL -v, every function's), then "tvx: N/M functions of LABEL
// translation-validated (L loop-free, K with loops; U unvalidated by
// reason: ...)" and "tvx: P paths, F failed". With BASE_ELF and BASE_SYMS
// (the same source's build by another compiler) only the functions whose
// code differs from the base's are validated. Exits 1 if any function
// disagrees, 2 when the inputs do not match.

var vxd_steps: u64;
// The base build's function hashes (tvx ELF SYMS LABEL BASE_ELF BASE_SYMS).
var vxd_bh: [u64; MAX_FN];

// argv[3] (the label) and argv[4] (a function's name), copied.
var vxd_label: [u8; 4097];
var vxd_one: [u8; 4097];

fn vxd_args(ac: u64) -> u64 {
    let a = sys_argv(3);
    let i = 0;
    while i < 4096 fuel 4096 {
        let c = load8(a + i);
        vxd_label[i] = c;
        if c == 0 {
            break;
        }
        i = i + 1;
    }
    if ac == 5 {
        let b = sys_argv(4);
        i = 0;
        while i < 4096 fuel 4096 {
            let c = load8(b + i);
            vxd_one[i] = c;
            if c == 0 {
                break;
            }
            i = i + 1;
        }
    }
    return 0;
}

// Whether symbol s is spelled as vxd_one.
fn vxd_name_is(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let n = sym_len[s];
    let b = sym_start[s];
    if b > POOL_CAP || n > POOL_CAP - b || n >= 4096 {
        return 0;
    }
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let q = b + i;
        if q >= POOL_CAP {
            return 0;
        }
        if sym_pool[q] != vxd_one[i] {
            return 0;
        }
        i = i + 1;
    }
    return vxd_one[n] == 0;
}

fn vxd_report(fi: u64, r: u64) -> u64 {
    if fi >= MAX_FN {
        return 0;
    }
    put('t');
    put('v');
    put('x');
    put(':');
    put(' ');
    if r == 2 {
        put('F');
        put('A');
        put('I');
        put('L');
        put(' ');
    }
    vx_pstr(fl_sym[fi]);
    put(':');
    put(' ');
    if r == 1 {
        put('o');
        put('k');
        put(' ');
        put_num(vxd_steps);
        put(' ');
        put('s');
        put('t');
        put('e');
        put('p');
        put('s');
        put(' ');
        put_num(vx_paths);
        put(' ');
        put('p');
        put('a');
        put('t');
        put('h');
        put('s');
    } else if r == 0 {
        vx_pword(0, vx_why);
        if vx_why_op != 0 {
            put(' ');
            vx_phex(vx_why_op);
        }
        put(' ');
        put('a');
        put('t');
        put(' ');
        if vx_at_tok != 0 && vx_at < MAX_TOK {
            put('l');
            put('i');
            put('n');
            put('e');
            put(' ');
            put_num(tok_line[vx_at]);
        } else {
            vx_phex(wadd(ELF_TEXT_BASE, vx_at));
        }
    } else {
        vx_pword(1, vx_diff);
        put(' ');
        put('d');
        put('i');
        put('f');
        put('f');
        put('e');
        put('r');
        put('s');
        put(' ');
        put('(');
        if vx_diff == 4 || vx_diff == 7 {
            // the events each side made before they part
            vxd_txt(8);
            put_num(vx_nev);
            vxd_txt(25);
            vxd_txt(14);
            put_num(vx_sev);
            vxd_txt(26);
            put(')');
            vxd_line();
            return 0;
        }
        vxd_txt(8);
        if vx_diff == 3 {
            vxd_txt(wadd(9, vx_dterm0));
        } else {
            vx_pterm(5, vx_dterm0);
        }
        vxd_txt(14);
        if vx_diff == 3 {
            vxd_txt(wadd(15, vx_dterm1));
        } else {
            vx_pterm(5, vx_dterm1);
        }
        put(')');
        vxd_line();
        return 0;
    }
    put(10);
    return 0;
}

// " line L path P" of a failure, and the newline.
fn vxd_line() -> u64 {
    if vx_stok < MAX_TOK {
        put(' ');
        put('l');
        put('i');
        put('n');
        put('e');
        put(' ');
        put_num(tok_line[vx_stok]);
    }
    put(' ');
    put('p');
    put('a');
    put('t');
    put('h');
    put(' ');
    put_num(vx_paths);
    put(10);
    return 0;
}

fn main() -> u64 {
    let ac = argc();
    if ac < 4 || ac > 6 {
        exit(2);
    }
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
    // tvx ELF SYMS LABEL BASE_ELF BASE_SYMS: only the functions whose code
    // differs from the base build's
    let changed = ac == 6;
    if changed {
        if vx_load_elf(sys_argv(4)) != 0 || vx_load_syms(sys_argv(5)) != 0 {
            exit(2);
        }
        let k = 0;
        while k < n_fl && k < MAX_FN fuel MAX_FN {
            vxd_bh[k] = vx_fhash(k);
            k = k + 1;
        }
    }
    if vx_load_elf(sys_argv(1)) != 0 {
        exit(2);
    }
    if vx_load_syms(sys_argv(2)) != 0 {
        exit(2);
    }
    vxd_args(ac);
    let one = ac == 5;
    let nch = 0;
    // NAME %K/N: the functions whose index is K mod N (a shard)
    let shk = 0;
    let shn = 0;
    if one != 0 && vxd_one[0] == '%' {
        one = 0;
        let q = 1;
        let x = 0;
        while q < 64 && vxd_one[q] >= '0' && vxd_one[q] <= '9' && x < 1000000 fuel 64 {
            x = wadd(wmul(x, 10), wsub(vxd_one[q], '0'));
            q = q + 1;
        }
        shk = x;
        if q < 64 && vxd_one[q] == '/' {
            q = q + 1;
        }
        x = 0;
        while q < 64 && vxd_one[q] >= '0' && vxd_one[q] <= '9' && x < 1000000 fuel 64 {
            x = wadd(wmul(x, 10), wsub(vxd_one[q], '0'));
            q = q + 1;
        }
        shn = x;
    }
    // LABEL -v: a line per function
    let verbose = vxd_label[0] == '-' && vxd_label[1] == 'v' && vxd_label[2] == 0;
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let s = fl_sym[i];
        if s < SYM_CAP {
            vx_s2f[s] = i + 1;
        }
        i = i + 1;
    }
    let ok = 0;
    let bad = 0;
    let lf = 0;
    let lp = 0;
    let tot = 0;
    i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let fi = i;
        i = i + 1;
        if one != 0 && !vxd_name_is(fl_sym[fi]) {
            continue;
        }
        if shn != 0 && fi % shn != shk {
            continue;
        }
        if changed {
            if vx_fhash(fi) == vxd_bh[fi] {
                continue;
            }
            nch = wadd(nch, 1);
        }
        tot = wadd(tot, 1);
        let st0 = vx_steps;
        let r = vx_fn(fi);
        vxd_steps = wsub(vx_steps, st0);
        if r == 1 {
            ok = wadd(ok, 1);
            if vx_has_loop(fi) {
                lp = wadd(lp, 1);
            } else {
                lf = wadd(lf, 1);
            }
        } else if r == 2 {
            bad = wadd(bad, 1);
            vxd_report(fi, r);
        } else if vx_why < VX_N_W {
            vx_nwhy[vx_why] = wadd(vx_nwhy[vx_why], 1);
        }
        if (one != 0 || verbose) && r != 2 {
            vxd_report(fi, r);
        }
        if one != 0 {
            vxd_dump();
        }
        flush();
    }
    put('t');
    put('v');
    put('x');
    put(':');
    put(' ');
    put_num(ok);
    put('/');
    put_num(tot);
    put(' ');
    put('f');
    put('u');
    put('n');
    put('c');
    put('t');
    put('i');
    put('o');
    put('n');
    put('s');
    put(' ');
    put('o');
    put('f');
    put(' ');
    let j = 0;
    while j < 4096 && vxd_label[j] != 0 fuel 4096 {
        put(vxd_label[j]);
        j = j + 1;
    }
    put(' ');
    vxd_txt(1);
    put_num(lf);
    vxd_txt(2);
    put_num(lp);
    vxd_txt(3);
    put_num(wsub(wsub(tot, ok), bad));
    vxd_txt(4);
    let w = 1;
    let first = 1;
    while w < VX_N_W fuel VX_N_W {
        if vx_nwhy[w] != 0 {
            if first == 0 {
                put(',');
            }
            first = 0;
            put(' ');
            vx_pword(0, w);
            put(' ');
            put_num(vx_nwhy[w]);
        }
        w = w + 1;
    }
    put(')');
    put(10);
    vxd_txt(5);
    put_num(vx_npaths_tot);
    vxd_txt(6);
    put_num(bad);
    vxd_txt(7);
    put(10);
    flush();
    if bad != 0 {
        exit(1);
    }
    return 0;
}

var vxd_tx: [u8; 512] = "|translation-validated (| loop-free, | with loops; | unvalidated by reason:|tvx: | paths, | failed|machine |?|returns|traps|exits|?|, source |returns|returns|break|continue|traps|exits|stops|fails|stops at the depth guard|ruled out| calls and syscalls| matched first|";

fn vxd_txt(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 512 && n < k fuel 512 {
        if vxd_tx[i] == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 512 && vxd_tx[i] != '|' && vxd_tx[i] != 0 fuel 512 {
        put(vxd_tx[i]);
        i = i + 1;
    }
    return 0;
}

// The last path's literals and machine events (one function's run).
fn vxd_dump() -> u64 {
    let i = 0;
    while i < vx_nll && i < VX_LITS fuel VX_LITS {
        let a = vx_ll[i];
        put(' ');
        put(' ');
        put('l');
        put('i');
        put('t');
        put(' ');
        vx_pterm(5, a);
        put(' ');
        put('=');
        put(' ');
        put_num(vx_aval(a));
        put(10);
        i = i + 1;
    }
    let e = 0;
    while e < vx_nev && e < VX_EV fuel VX_EV {
        put(' ');
        put(' ');
        put('e');
        put('v');
        put(' ');
        put_num(e);
        put(' ');
        put_num(vx_ek[e]);
        put(' ');
        vx_pstr(vx_ef[e]);
        put(' ');
        vx_phex(wadd(ELF_TEXT_BASE, vx_eat[e]));
        let j = 0;
        while j < vx_en[e] && j < VX_EA fuel VX_EA {
            put(' ');
            vx_pterm(4, vx_eget(e, j));
            j = j + 1;
        }
        put(' ');
        put('m');
        put('e');
        put('m');
        put(' ');
        vx_pterm(4, vx_em[e]);
        put(10);
        e = e + 1;
    }
    put(' ');
    put(' ');
    put('s');
    put('r');
    put('c');
    put(' ');
    put('e');
    put('v');
    put(' ');
    put_num(vx_sev);
    put(' ');
    put('s');
    put('m');
    put('e');
    put('m');
    put(' ');
    vx_pterm(5, vx_smem);
    put(10);
    return 0;
}
