// A mutation canary driver (built from rt.tl sys.tl u256.tl lex.tl parse.tl
// num.tl prover.tl check.tl tests/mutant_check.tl): argv[1] is a tl-ledger
// program, argv[2] a patch file "FIND@@@@\nREPLACE@@@@\n" (FIND and REPLACE
// may span lines and end in a newline). FIND must occur exactly once in the
// program; the driver replaces it and checks the result like
// drivers/check.tl, printing check()'s diagnostics and stats, or the parse
// error ("error <kind> <line>", exit 1). Exit 2: bad usage, an unreadable
// file, a malformed patch or a FIND that does not occur exactly once.
//
// The patches in tests/bugc/ are behaviour canaries: mutants of our ledger
// programs that a checker must reject, or (blind spots, frozen as accepted)
// mutants it cannot see yet.

const MU_CAP = 65536;

var mu_patch: [u8; MU_CAP];
var mu_sep: [u8; 8] = "@@@@\n";
var mu_l_usage: [u8; 48] = "usage: mutant_check <file.tl> <patch>\n";
var mu_l_patch: [u8; 40] = "mutant_check: malformed patch\n";
var mu_l_once: [u8; 56] = "mutant_check: FIND does not occur exactly once\n";
var mu_l_read: [u8; 40] = "mutant_check: cannot read a file\n";

fn mu_puts(p: u64) -> u64 {
    let i = 0;
    while load8(p + i) != 0 fuel 4096 {
        put(load8(p + i));
        i = i + 1;
    }
    flush();
    return 0;
}

fn mu_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Where b (bn bytes) first occurs in a (an bytes) at or after from, or U64_ALL.
fn mu_find(a: u64, an: u64, from: u64, b: u64, bn: u64) -> u64 {
    if bn > an {
        return U64_ALL;
    }
    let i = from;
    while i + bn <= an fuel 1048577 {
        if mu_eq(a + i, b, bn) == 1 {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

// The separator at or after from that starts a line (offset 0 or after '\n').
fn mu_sep_at(p: u64, n: u64, from: u64) -> u64 {
    let i = from;
    while i < n fuel MU_CAP {
        let k = mu_find(p, n, i, bufaddr(mu_sep), 5);
        if k == U64_ALL {
            return U64_ALL;
        }
        if k == 0 || load8(p + k - 1) == '\n' {
            return k;
        }
        i = k + 1;
    }
    return U64_ALL;
}

fn main() -> u64 {
    if argc() < 3 {
        mu_puts(bufaddr(mu_l_usage));
        return 2;
    }
    init_words();
    let pp = bufaddr(mu_patch);
    let pn = sys_read_file(sys_argv(2), pp, MU_CAP);
    if pn == U64_ALL {
        mu_puts(bufaddr(mu_l_read));
        return 2;
    }
    let s1 = mu_sep_at(pp, pn, 0);
    if s1 == U64_ALL {
        mu_puts(bufaddr(mu_l_patch));
        return 2;
    }
    let s2 = mu_sep_at(pp, pn, s1 + 5);
    if s2 == U64_ALL || s1 == 0 {
        mu_puts(bufaddr(mu_l_patch));
        return 2;
    }
    let rp = pp + s1 + 5;
    let rn = s2 - s1 - 5;
    if sys_load_src(sys_argv(1)) != 0 {
        mu_puts(bufaddr(mu_l_read));
        return 2;
    }
    let bn = len;
    let base = arena_alloc(bn + 1);
    let i = 0;
    while i < bn fuel MAX_SRC {
        store8(base + i, src[i]);
        i = i + 1;
    }
    let at = mu_find(base, bn, 0, pp, s1);
    if at == U64_ALL || mu_find(base, bn, at + 1, pp, s1) != U64_ALL {
        mu_puts(bufaddr(mu_l_once));
        return 2;
    }
    if bn - s1 + rn >= MAX_SRC {
        mu_puts(bufaddr(mu_l_patch));
        return 2;
    }
    let o = at;
    i = 0;
    while i < rn fuel MU_CAP {
        src[o] = load8(rp + i);
        o = o + 1;
        i = i + 1;
    }
    i = at + s1;
    while i < bn fuel MAX_SRC {
        src[o] = load8(base + i);
        o = o + 1;
        i = i + 1;
    }
    if o > MAX_SRC {
        fail(K_LIMIT, 0);
    }
    len = o;
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    check();
    flush();
    return 0;
}
@legacy;
