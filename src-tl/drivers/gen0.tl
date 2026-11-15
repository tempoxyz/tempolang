// gen0: tl-ledger program -> tl0 module (src-tl/gen0.tl). Built from rt.tl
// sys.tl u256.tl num.tl lex.tl parse.tl prover.tl check.tl x86.tl flow.tl
// gen.tl gen0.tl and this file.
//
//   gen0 FILE PREFIX    parse and check FILE as tlc check does; when it is
//                       accepted, print its module with names PREFIX_*;
//                       otherwise print nothing and exit 1 (tlc check FILE
//                       gives the diagnostics)

// flow.tl's diagnostics flush; tlc.tl, which defines it for tlc, is not in this build.
@trusted("raw write(2) of out[0..n_out], n_out <= OUT_CAP") fn tlc_eflush() -> u64 {
    sys_write_part(2, bufaddr(out), 0, n_out);
    n_out = 0;
    return 0;
}

fn main() -> u64 {
    init_words();
    if argc() != 3 {
        exit(2);
    }
    let path = sys_argv(1);
    if sys_load_src(path) != 0 {
        exit(2);
    }
    if lex() != 0 {
        exit(1);
    }
    program();
    ck_rec = 1;
    check();
    if ck_nrec + ck_nlost != 0 {
        exit(1);
    }
    let fl = flow_check(path);
    if fl != 0 {
        exit(1);
    }
    return gen0(sys_argv(2), path);
}
@legacy;
