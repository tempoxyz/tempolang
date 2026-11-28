// The canary runner (built from rt.tl sys.tl u256.tl lex.tl parse.tl num.tl
// prover.tl check.tl tests/lib/canary_table.tl tests/canaries.tl): checks
// examples/tip20_core.tl (its path is argv[1]) and every mutation of it in
// tests/lib/canary_table.tl with check.tl, each program in a forked child whose
// canonical output ("diag <kind> <line> <op>|<invariant>|<aliasing>|<path>"
// lines, then "stats ...", or "error <kind> <line>") the parent parses.
// The pass rules are tests/canaries.rs's and tests/canaries_more.rs's:
//
// - the base is accepted with stats 6 12 17 69;
// - each find matches the base exactly once;
// - CANARIES: exactly one diagnostic, with kind, op and invariant equal and
//   the alias case containing the expected substring;
// - MORE_CANARIES: the first diagnostic of the op matches the same way;
// - BLIND_SPOTS: accepted (no diagnostic);
// - ill-formed programs: a parse error of the given kind, or for genesis
//   exactly one diagnostic of that kind.
//
// It prints one summary line per group and exits 1 if anything failed.

const CN_OUT_CAP = 1048576;

var cn_base: u64;
var cn_nbase: u64;
var cn_buf: u64;
var cn_nbuf: u64;
var cn_code: u64;
var cn_failed: u64;

// Text helpers over NUL-terminated strings and (address, length) runs.
fn cn_strlen(p: u64) -> u64 {
    let n = 0;
    while load8(p + n) != 0 fuel 1048576 {
        n = n + 1;
    }
    return n;
}

// Field k of a record (fields are NUL-terminated, back to back).
fn cn_field(rec: u64, k: u64) -> u64 {
    let p = rec;
    let i = 0;
    while i < k fuel 16 {
        p = p + cn_strlen(p) + 1;
        i = i + 1;
    }
    return p;
}

fn cn_eq(a: u64, an: u64, b: u64, bn: u64) -> u64 {
    if an != bn {
        return 0;
    }
    let i = 0;
    while i < an fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Where b (bn bytes) occurs in a (an bytes) at or after from, or U64_ALL.
fn cn_find(a: u64, an: u64, from: u64, b: u64, bn: u64) -> u64 {
    if bn > an {
        return U64_ALL;
    }
    let i = from;
    while i + bn <= an fuel 1048577 {
        if cn_eq(a + i, bn, b, bn) == 1 {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn cn_puts(p: u64) -> u64 {
    let n = cn_strlen(p);
    let i = 0;
    while i < n fuel 1048576 {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn cn_putn(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

var cn_lit: [u8; 128] = "diag error stats FAIL ";

// Put the bytes of cn_lit[s..s+n].
fn cn_putl(s: u64, n: u64) -> u64 {
    cn_putn(bufaddr(cn_lit) + s, n);
    return 0;
}

// Copy n bytes at p into rt.tl's src buffer at offset at.
fn cn_to_src(at: u64, p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        src[at + i] = load8(p + i);
        i = i + 1;
    }
    return 0;
}

// Check src[0..len] with check.tl in a forked child; its output lands in
// cn_buf/cn_nbuf and its exit code in cn_code.
fn cn_run() -> u64 {
    let pid = sys_fork_capture();
    if pid == 0 {
        if lex() != 0 {
            fail(K_SYNTAX, lex_line);
        }
        program();
        check();
        flush();
        exit(0);
    }
    cn_nbuf = sys_collect(cn_buf, CN_OUT_CAP);
    cn_code = sys_wait(pid);
    return 0;
}

// Load base with find replaced by replace into src; 1 (and a FAIL line)
// unless find occurs exactly once.
fn cn_mutate(rec: u64) -> u64 {
    let find = cn_field(rec, 1);
    let fl = cn_strlen(find);
    let rep = cn_field(rec, 2);
    let rl = cn_strlen(rep);
    let at = cn_find(cn_base, cn_nbase, 0, find, fl);
    let again = U64_ALL;
    if at != U64_ALL {
        again = cn_find(cn_base, cn_nbase, at + 1, find, fl);
    }
    if at == U64_ALL || again != U64_ALL {
        cn_fail_head(rec);
        cn_puts(bufaddr(cn_msg_once));
        put('\n');
        return 1;
    }
    cn_to_src(0, cn_base, at);
    cn_to_src(at, rep, rl);
    cn_to_src(at + rl, cn_base + at + fl, cn_nbase - at - fl);
    let nl = cn_nbase - fl + rl;
    if nl > MAX_SRC {
        fail(K_LIMIT, 0);
    }
    len = nl;
    return 0;
}

var cn_msg_once: [u8; 64] = "must match the base exactly once";
var cn_msg_parse: [u8; 64] = "does not check (exit or parse error):";
var cn_msg_want: [u8; 64] = "expected ";
var cn_msg_got: [u8; 64] = ", got:";
var cn_msg_none: [u8; 64] = "no diagnostic in op ";
var cn_msg_accept: [u8; 64] = "expected no diagnostic";

fn cn_fail_head(rec: u64) -> u64 {
    cn_failed = cn_failed + 1;
    cn_putl(17, 5);
    put('\'');
    cn_puts(rec);
    put('\'');
    put(':');
    put(' ');
    return 0;
}

// The captured output, indented, after a FAIL line.
fn cn_dump() -> u64 {
    let i = 0;
    let bol = 1;
    while i < cn_nbuf fuel CN_OUT_CAP {
        if bol == 1 {
            put(' ');
            put(' ');
        }
        let c = load8(cn_buf + i);
        put(c);
        bol = c == '\n';
        i = i + 1;
    }
    return 0;
}

// Diagnostic lines in cn_buf: cn_dl_s[i]..cn_dl_e[i] (after "diag ", before
// the newline), and their fields.
var cn_dl_s: [u64; 4096];
var cn_dl_e: [u64; 4096];
var cn_ndiag: u64;
var cn_stats_s: u64;
var cn_stats_e: u64;

// 1 when the captured run exited 0 and its output parsed into diag lines
// and one final stats line.
fn cn_parse_out() -> u64 {
    cn_ndiag = 0;
    cn_stats_s = 0;
    cn_stats_e = 0;
    if cn_code != 0 {
        return 0;
    }
    let i = 0;
    while i < cn_nbuf fuel CN_OUT_CAP {
        let e = i;
        while e < cn_nbuf && load8(cn_buf + e) != '\n' fuel CN_OUT_CAP {
            e = e + 1;
        }
        if e - i >= 5 && cn_eq(cn_buf + i, 5, bufaddr(cn_lit), 5) == 1 {
            if cn_ndiag == 4096 {
                return 0;
            }
            cn_dl_s[cn_ndiag] = i + 5;
            cn_dl_e[cn_ndiag] = e;
            cn_ndiag = cn_ndiag + 1;
        } else if e - i >= 6 && cn_eq(cn_buf + i, 6, bufaddr(cn_lit) + 11, 6) == 1 {
            cn_stats_s = i + 6;
            cn_stats_e = e;
        } else {
            return 0;
        }
        i = e + 1;
    }
    return cn_stats_e != 0;
}

// Field f of diagnostic d: 0 kind, 1 line, 2 op, 3 invariant, 4 aliasing,
// 5 path; the start in cn_fs, the length returned.
var cn_fs: u64;
fn cn_dfield(d: u64, f: u64) -> u64 {
    let p = cn_dl_s[d];
    let e = cn_dl_e[d];
    let k = 0;
    while k < f fuel 8 {
        let sep = ' ';
        if k >= 2 {
            sep = '|';
        }
        while p < e && load8(cn_buf + p) != sep fuel CN_OUT_CAP {
            p = p + 1;
        }
        p = p + 1;
        k = k + 1;
    }
    let q = p;
    let sep = ' ';
    if f >= 2 {
        sep = '|';
    }
    if f == 5 {
        sep = '\n';
    }
    while q < e && load8(cn_buf + q) != sep fuel CN_OUT_CAP {
        q = q + 1;
    }
    cn_fs = cn_buf + p;
    return q - p;
}

// 1 when diagnostic d has the record's kind (field 3), op (4), invariant
// (5) and an alias case containing field 6.
fn cn_matches(d: u64, rec: u64) -> u64 {
    let k = 0;
    while k < 3 fuel 4 {
        let want = cn_field(rec, 3 + k);
        let fi = 0;
        if k > 0 {
            fi = k + 1;
        }
        let n = cn_dfield(d, fi);
        if cn_eq(cn_fs, n, want, cn_strlen(want)) == 0 {
            return 0;
        }
        k = k + 1;
    }
    let al = cn_field(rec, 6);
    let n = cn_dfield(d, 4);
    return cn_find(cn_fs, n, 0, al, cn_strlen(al)) != U64_ALL;
}

fn cn_want(rec: u64) -> u64 {
    cn_puts(bufaddr(cn_msg_want));
    put('e');
    put('r');
    put('r');
    put('o');
    put('r');
    put('[');
    cn_puts(cn_field(rec, 3));
    put(']');
    put(' ');
    cn_puts(cn_field(rec, 4));
    put('|');
    cn_puts(cn_field(rec, 5));
    put('|');
    put('*');
    cn_puts(cn_field(rec, 6));
    put('*');
    cn_puts(bufaddr(cn_msg_got));
    put('\n');
    cn_dump();
    return 0;
}

// Mutate and check; 1 when the run produced a parsed result.
fn cn_prepare(rec: u64) -> u64 {
    if cn_mutate(rec) != 0 {
        return 0;
    }
    cn_run();
    if cn_parse_out() == 0 {
        cn_fail_head(rec);
        cn_puts(bufaddr(cn_msg_parse));
        put('\n');
        cn_dump();
        return 0;
    }
    return 1;
}

fn cn_print_diag(d: u64) -> u64 {
    put(' ');
    put(' ');
    cn_putl(0, 5);
    cn_putn(cn_buf + cn_dl_s[d], cn_dl_e[d] - cn_dl_s[d]);
    put('\n');
    return 0;
}

var cn_l_canary: [u8; 32] = "canary rejected: ";
var cn_l_canaries: [u8; 32] = "canaries: ";
var cn_l_more: [u8; 32] = "more canaries: ";
var cn_l_expected: [u8; 64] = " rejected with the expected error";
var cn_l_blind: [u8; 32] = "blind spots: ";
var cn_l_accepted: [u8; 32] = " accepted";
var cn_l_bad: [u8; 32] = "ill-formed programs: ";
var cn_l_bad_tail: [u8; 64] = " rejected with the expected kind";
var cn_l_base: [u8; 64] = "checker: tip20_core.tl accepted: ";
var cn_l_ops: [u8; 32] = " ops, ";
var cn_l_cases: [u8; 32] = " alias cases, ";
var cn_l_paths: [u8; 32] = " paths, ";
var cn_l_obl: [u8; 32] = " proof obligations";
var cn_l_stats: [u8; 32] = "6 12 17 69";
var cn_l_usage: [u8; 64] = "usage: canaries examples/tip20_core.tl\n";

fn cn_count(label: u64, caught: u64, total: u64, tail: u64) -> u64 {
    cn_puts(label);
    put_num(caught);
    put('/');
    put_num(total);
    cn_puts(tail);
    put('\n');
    return 0;
}

// The base program: accepted with the pinned stats, printed as
// tests/canaries.rs prints them.
fn cn_base_check() -> u64 {
    cn_to_src(0, cn_base, cn_nbase);
    let nb = cn_nbase;
    if nb > MAX_SRC {
        fail(K_LIMIT, 0);
    }
    len = nb;
    cn_run();
    let ok = cn_parse_out();
    if ok == 1 && cn_ndiag != 0 {
        ok = 0;
    }
    if ok == 1 {
        let n = cn_stats_e - cn_stats_s;
        let want = bufaddr(cn_l_stats);
        if cn_eq(cn_buf + cn_stats_s, n, want, cn_strlen(want)) == 0 {
            ok = 0;
        }
    }
    if ok == 0 {
        cn_failed = cn_failed + 1;
        cn_putl(17, 5);
        cn_puts(bufaddr(cn_l_base));
        cn_puts(bufaddr(cn_msg_want));
        cn_puts(bufaddr(cn_l_stats));
        cn_puts(bufaddr(cn_msg_got));
        put('\n');
        cn_dump();
        return 1;
    }
    // stats a b c d -> "a ops, b alias cases, c paths, d proof obligations"
    cn_puts(bufaddr(cn_l_base));
    let p = cn_buf + cn_stats_s;
    let e = cn_buf + cn_stats_e;
    let k = 0;
    while k < 4 fuel 4 {
        while p < e && load8(p) != ' ' fuel 64 {
            put(load8(p));
            p = p + 1;
        }
        p = p + 1;
        if k == 0 {
            cn_puts(bufaddr(cn_l_ops));
        } else if k == 1 {
            cn_puts(bufaddr(cn_l_cases));
        } else if k == 2 {
            cn_puts(bufaddr(cn_l_paths));
        } else {
            cn_puts(bufaddr(cn_l_obl));
        }
        k = k + 1;
    }
    put('\n');
    return 0;
}

fn cn_canaries() -> u64 {
    let caught = 0;
    let i = 0;
    while cn_canary(i) != 0 fuel 4096 {
        let rec = cn_canary(i);
        i = i + 1;
        if cn_prepare(rec) == 0 {
            continue;
        }
        if cn_ndiag != 1 || cn_matches(0, rec) == 0 {
            cn_fail_head(rec);
            cn_want(rec);
            continue;
        }
        cn_puts(bufaddr(cn_l_canary));
        cn_puts(rec);
        put('\n');
        cn_print_diag(0);
        caught = caught + 1;
    }
    cn_count(bufaddr(cn_l_canaries), caught, i, bufaddr(cn_l_expected));
    return 0;
}

fn cn_more_canaries() -> u64 {
    let caught = 0;
    let i = 0;
    while cn_more(i) != 0 fuel 4096 {
        let rec = cn_more(i);
        i = i + 1;
        if cn_prepare(rec) == 0 {
            continue;
        }
        let op = cn_field(rec, 4);
        let d = 0;
        let hit = U64_ALL;
        while d < cn_ndiag fuel 4096 {
            let n = cn_dfield(d, 2);
            if cn_eq(cn_fs, n, op, cn_strlen(op)) == 1 {
                hit = d;
                break;
            }
            d = d + 1;
        }
        if hit == U64_ALL {
            cn_fail_head(rec);
            cn_puts(bufaddr(cn_msg_none));
            cn_puts(op);
            cn_puts(bufaddr(cn_msg_got));
            put('\n');
            cn_dump();
            continue;
        }
        if cn_matches(hit, rec) == 0 {
            cn_fail_head(rec);
            cn_want(rec);
            continue;
        }
        caught = caught + 1;
    }
    cn_count(bufaddr(cn_l_more), caught, i, bufaddr(cn_l_expected));
    return 0;
}

fn cn_blind_spots() -> u64 {
    let ok = 0;
    let i = 0;
    while cn_blind(i) != 0 fuel 4096 {
        let rec = cn_blind(i);
        i = i + 1;
        if cn_prepare(rec) == 0 {
            continue;
        }
        if cn_ndiag != 0 {
            cn_fail_head(rec);
            cn_puts(bufaddr(cn_msg_accept));
            cn_puts(bufaddr(cn_msg_got));
            put('\n');
            cn_dump();
            continue;
        }
        ok = ok + 1;
    }
    cn_count(bufaddr(cn_l_blind), ok, i, bufaddr(cn_l_accepted));
    return 0;
}

// Ill-formed programs: record (source, kind).
fn cn_ill_formed() -> u64 {
    let ok = 0;
    let i = 0;
    while cn_bad(i) != 0 fuel 4096 {
        let rec = cn_bad(i);
        i = i + 1;
        let s = rec;
        let sl = cn_strlen(s);
        let kind = cn_field(rec, 1);
        let kl = cn_strlen(kind);
        cn_to_src(0, s, sl);
        if sl > MAX_SRC {
            fail(K_LIMIT, 0);
        }
        len = sl;
        cn_run();
        let good = 0;
        if cn_parse_out() == 1 {
            // Checked: exactly one diagnostic of the kind (genesis).
            if cn_ndiag == 1 {
                let n = cn_dfield(0, 0);
                good = cn_eq(cn_fs, n, kind, kl);
            }
        } else if cn_code == 1 && cn_nbuf > 6 && cn_eq(cn_buf, 6, bufaddr(cn_lit) + 5, 6) == 1 {
            // "error <kind> <line>"
            let e = 6;
            while e < cn_nbuf && load8(cn_buf + e) != ' ' fuel 64 {
                e = e + 1;
            }
            good = cn_eq(cn_buf + 6, e - 6, kind, kl);
        }
        if good == 0 {
            cn_fail_head(rec);
            cn_puts(bufaddr(cn_msg_want));
            cn_puts(kind);
            cn_puts(bufaddr(cn_msg_got));
            put('\n');
            cn_dump();
            continue;
        }
        ok = ok + 1;
    }
    cn_count(bufaddr(cn_l_bad), ok, i, bufaddr(cn_l_bad_tail));
    return 0;
}

var cn_dflt_base: [u8; 32] = "examples/tip20_core.tl";

fn main() -> u64 {
    init_words();
    // No arguments (scripts/test.sh's hook runs from the repository root):
    // examples/tip20_core.tl.
    let path = bufaddr(cn_dflt_base);
    if argc() >= 2 {
        path = sys_argv(1);
    }
    if sys_load_src(path) != 0 {
        cn_puts(bufaddr(cn_l_usage));
        flush();
        return 2;
    }
    // A sugared program (tip20_core.tl is written in tl-ledger's Rust-style
    // sugar) is mutated as the plain program it stands for (lex.tl dsl_run).
    dsl_run();
    cn_nbase = len;
    cn_base = arena_alloc(len + 1);
    let i = 0;
    while i < len fuel MAX_SRC {
        store8(cn_base + i, src[i]);
        i = i + 1;
    }
    cn_buf = arena_alloc(CN_OUT_CAP);
    cn_base_check();
    cn_canaries();
    cn_more_canaries();
    cn_blind_spots();
    cn_ill_formed();
    flush();
    if cn_failed != 0 {
        return 1;
    }
    return 0;
}
@legacy;
