// The checker fuzzer in tl0 (built from tests/fuzz_checker.files: rt.tl
// u256.tl num.tl lex.tl parse.tl prover.tl check.tl interp.tl sys.tl
// tests/lib/fc_gen.tl tests/fuzz_checker.tl), the
// port of tests/fuzz_checker.rs: random tl-ledger programs against the
// checker, with the interpreter as the oracle.
//
//   fuzz_checker            (no arguments) run - examples/tip20_core.tl 0x5eedc4ec 300
//   fuzz_checker run CHECK TIP20 SEED PROGRAMS
//       CHECK "-" checks in process with the linked check.tl.
//       CHECK is the tl0 checker (drivers/check.tl's build), TIP20 the path
//       of examples/tip20_core.tl, SEED decimal or 0x hex. Program 0 is
//       tip20_core (checked, counted as accepted, not fuzzed); the rest come
//       from the generator. Each program goes to CHECK on stdin; then a
//       forked child parses it, runs interp.tl on every operation the
//       checker accepted (no wrong ok allowed) or rejected for a semantic
//       reason (overflow, underflow, invariant, conservation: a
//       counterexample justifies it) from many random and extreme states
//       that satisfy the invariants, and reports its counts and the rng
//       state back, so the random stream is the Rust test's. Prints the
//       Rust test's summary and a "counts" line; exits 0 when the generator
//       made only parsable programs, no invariant failed at genesis, no
//       child crashed and there was no wrong ok, else 1.
//   fuzz_checker gen SEED N
//       For s in SEED..SEED+N, the program of a fresh rng seeded with s,
//       each followed by a 0 byte (the differential against fuzzgen.rs).

const FC_CKCAP = 1048576;
const FC_SLOT = 65566;
const FC_POOL = 65566;
const FC_S = 65570;
const FC_SUMM = 65573;
const FC_SUMA = 65574;
const FC_V = 65575;
const FC_ONE = 65576;
const FC_MAX = 65577;
const FC_T = 65578;
const FC_K77 = 65579;
const FC_Z = 65580;
const FC_T2 = 65581;
const FC_BUDGET = 40;
const FC_MAXD = 4096;

var fc_ck: u64;
var fc_ckn: u64;
var fc_ckst: u64;
// Diagnostics of the current program: kind class (0 other, 1 semantic,
// 2 genesis) and op name span in fc_ck.
var fc_dk: [u64; FC_MAXD];
var fc_ds: [u64; FC_MAXD];
var fc_de: [u64; FC_MAXD];
@capacity(FC_MAXD, fatal) var fc_nd: u64;
var fc_txt: u64;
var fc_txn: u64;

// Child results.
var fc_acc: u64;
var fc_calls: u64;
var fc_sem: u64;
var fc_just: u64;
var fc_other: u64;
var fc_wrong: u64;

fn fc_str_eq(a: u64, n: u64, b: u64, m: u64) -> u64 {
    if n != m {
        return 0;
    }
    let i = 0;
    while i < n fuel FC_CKCAP {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn fc_cstr_len(p: u64) -> u64 {
    let n = 0;
    while load8(p + n) != 0 fuel 4096 {
        n = n + 1;
    }
    return n;
}

fn fc_parse_u64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    if load8(p) == '0' && (load8(p + 1) == 'x' || load8(p + 1) == 'X') {
        i = 2;
        while load8(p + i) != 0 fuel 20 {
            let c = load8(p + i);
            let d = 0;
            if c >= '0' && c <= '9' {
                d = c - '0';
            } else if c >= 'a' && c <= 'f' {
                d = c - 'a' + 10;
            } else if c >= 'A' && c <= 'F' {
                d = c - 'A' + 10;
            } else {
                flush();
                exit(2);
            }
            v = (v << 4) | d;
            i = i + 1;
        }
        return v;
    }
    while load8(p + i) != 0 fuel 21 {
        let c = load8(p + i);
        if c < '0' || c > '9' {
            flush();
            exit(2);
        }
        v = v * 10 + (c - '0');
        i = i + 1;
    }
    return v;
}

fn fc_put_hex(v: u64) -> u64 {
    if v >= 16 {
        fc_put_hex(v >> 4);
    }
    let d = v & 15;
    if d < 10 {
        return put('0' + d);
    }
    return put('a' + d - 10);
}

fn fc_puts(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel FC_CKCAP {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

// Write the bytes of a string literal-free word, NUL-free: s is a global
// byte array, n its length.
var fc_msg: [u8; 512] = "fuzz_checker: seed 0x~, ~ programs (~ unparsable), ~ accepted whole, ~ accepted ops fuzzed with ~ interpreter calls, ~ wrong oks; ~ semantic rejections, ~ with a counterexample found, ~ without (~% over-rejection upper bound); ~ other rejections (require after write, limits)\n~";
var fc_cnt: [u8; 256] = "counts programs=~ unparsable=~ accepted_whole=~ accepted_ops=~ calls=~ wrong=~ semantic=~ justified=~ over=~ other=~ crashes=~ genesis=~\n~";
var fc_msgi: u64;

// Print fc_msg (or fc_cnt) up to its next '~'.
fn fc_msg_part(which: u64) -> u64 {
    while 1 fuel 512 {
        let c = 0;
        if which == 0 {
            c = fc_msg[fc_msgi];
        } else {
            c = fc_cnt[fc_msgi];
        }
        fc_msgi = fc_msgi + 1;
        if c == '~' {
            return 0;
        }
        put(c);
    }
    return 0;
}

// ---- running the checker ----

// Run the checker at path on the n bytes at p; its stdout in fc_ck[0..fc_ckn]
// and its exit status in fc_ckst.
fn fc_check(path: u64, p: u64, n: u64) -> u64 {
    let fds = arena_alloc(8);
    if syscall6(SYS_PIPE2, fds, 0, 0, 0, 0, 0) != 0 {
        flush();
        exit(4);
    }
    let in_r = load64(fds) & 4294967295;
    let in_w = load64(fds) >> 32;
    if path == 0 {
        // In process: check.tl is linked in (fuzz_checker.files); a forked
        // child checks the program like drivers/check.tl.
        sys_close(in_r);
        sys_close(in_w);
        let cpid = sys_fork_capture();
        if cpid == 0 {
            let j = 0;
            while j < n fuel MAX_SRC {
                src[j] = load8(p + j);
                j = j + 1;
            }
            len = n;
            if lex() != 0 {
                fail(K_SYNTAX, lex_line);
            }
            program();
            check();
            flush();
            exit(0);
        }
        fc_ckn = sys_collect(fc_ck, FC_CKCAP);
        fc_ckst = sys_wait(cpid);
        return 0;
    }
    let pid = sys_fork_capture();
    if pid == 0 {
        syscall6(SYS_DUP2, in_r, 0, 0, 0, 0, 0);
        sys_close(in_r);
        sys_close(in_w);
        let av = arena_alloc(16);
        store64(av, path);
        let envp = arena_alloc(8);
        syscall6(SYS_EXECVE, path, av, envp, 0, 0, 0);
        exit(127);
    }
    sys_close(in_r);
    let k = 0;
    while k < n fuel 1048577 {
        let r = syscall6(SYS_WRITE, in_w, p + k, n - k, 0, 0, 0);
        if slt(r, 0) == 1 {
            break;
        }
        k = k + r;
    }
    sys_close(in_w);
    fc_ckn = sys_collect(fc_ck, FC_CKCAP);
    fc_ckst = sys_wait(pid);
    return 0;
}

// Does the checker output at i start with the word at s (n bytes)?
fn fc_at(i: u64, s: u64, n: u64) -> u64 {
    if i + n > fc_ckn {
        return 0;
    }
    return fc_str_eq(fc_ck + i, n, s, n);
}

var fc_kw: [u8; 64] = "diag overflow underflow invariant conservation genesis error ";

// Parse the "diag <kind> <line> <op>|..." lines of fc_ck.
fn fc_parse_diags() -> u64 {
    let kw = bufaddr(fc_kw);
    fc_nd = 0;
    let i = 0;
    while i < fc_ckn fuel FC_CKCAP {
        if fc_at(i, kw, 5) {
            let j = i + 5;
            let cls = 0;
            if fc_at(j, kw + 5, 9) || fc_at(j, kw + 14, 10) || fc_at(j, kw + 24, 10) || fc_at(j, kw + 34, 13) {
                cls = 1;
            } else if fc_at(j, kw + 47, 8) {
                cls = 2;
            }
            // Skip the kind and the line.
            while j < fc_ckn && load8(fc_ck + j) != ' ' fuel FC_CKCAP {
                j = j + 1;
            }
            j = j + 1;
            while j < fc_ckn && load8(fc_ck + j) != ' ' fuel FC_CKCAP {
                j = j + 1;
            }
            j = j + 1;
            let s = j;
            while j < fc_ckn && load8(fc_ck + j) != '|' fuel FC_CKCAP {
                j = j + 1;
            }
            if fc_nd == FC_MAXD {
                flush();
                exit(8);
            }
            fc_dk[fc_nd] = cls;
            fc_ds[fc_nd] = s;
            fc_de[fc_nd] = j;
            fc_nd = fc_nd + 1;
            i = j;
        }
        while i < fc_ckn && load8(fc_ck + i) != '\n' fuel FC_CKCAP {
            i = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- states and arguments (fuzz_checker.rs) ----

fn fc_slots_init() -> u64 {
    u_set(FC_POOL, 0, 0, 0, 0);
    u_set(FC_POOL + 1, 1, 0, 0, 0);
    u_set(FC_POOL + 2, 2, 0, 0, 0);
    u_set(FC_POOL + 3, U64_MAX, U64_MAX, M32, 0);
    u_set(FC_ONE, 1, 0, 0, 0);
    u_set(FC_MAX, U64_MAX, U64_MAX, U64_MAX, U64_MAX);
    u_set(FC_K77, 77, 0, 0, 0);
    u_zero(FC_Z);
    return 0;
}

fn fc_value(d: u64) -> u64 {
    let c = fc_below(13);
    if c == 0 {
        return u_zero(d);
    }
    if c == 1 {
        return u_set(d, 1, 0, 0, 0);
    }
    if c == 2 {
        return u_set(d, 2, 0, 0, 0);
    }
    if c == 3 {
        return u_set(d, U64_MAX, U64_MAX, 0, 0);
    }
    if c == 4 {
        return u_set(d, U64_MAX - 1, U64_MAX, 0, 0);
    }
    if c == 5 {
        return u_set(d, 0, 0, 1, 0);
    }
    if c == 6 {
        return u_set(d, U64_MAX, U64_MAX, U64_MAX, U64_MAX);
    }
    if c == 7 {
        return u_set(d, U64_MAX - 1, U64_MAX, U64_MAX, U64_MAX);
    }
    if c == 8 {
        return u_set(d, fc_next() % 1000, 0, 0, 0);
    }
    if c == 9 {
        return u_set(d, fc_next(), 0, 0, 0);
    }
    if c == 10 {
        let a = fc_next();
        let b = fc_next();
        return u_set(d, a, b, 0, 0);
    }
    if c == 11 {
        let a = fc_next();
        let b = fc_next();
        let e = fc_next();
        let f = fc_next();
        return u_set(d, a, b, e, f);
    }
    return u_set(d, U64_MAX, U64_MAX, U64_MAX, U64_MAX >> 1);
}

// d = near(d): one more or one less (unless that wraps), or itself.
fn fc_near(d: u64) -> u64 {
    let c = fc_below(4);
    if c == 0 {
        if u_add(FC_T2, d, FC_ONE) == 0 {
            u_copy(d, FC_T2);
        }
    } else if c == 1 {
        if u_sub(FC_T2, d, FC_ONE) == 0 {
            u_copy(d, FC_T2);
        }
    }
    return 0;
}

// An amount for a cell: 0 with chance num/den, else small or value().
fn fc_amount(d: u64, num: u64, den: u64, small: u64, modulo: u64) -> u64 {
    if num != 0 && fc_chance(num, den) {
        return u_zero(d);
    }
    if small {
        return u_set(d, fc_next() % modulo, 0, 0, 0);
    }
    return fc_value(d);
}

var fc_summ_ok: u64;
var fc_suma_ok: u64;

// One random state into interp.tl's table (random_state).
fn fc_random_state(cm: u64, cm1: u64, ca: u64) -> u64 {
    interp_reset();
    let small = fc_chance(1, 2);
    u_zero(FC_SUMM);
    fc_summ_ok = 1;
    let k = 0;
    while k < 4 fuel 4 {
        fc_amount(FC_V, 2, 5, small, 50);
        if fc_summ_ok && u_add(FC_SUMM, FC_SUMM, FC_V) != 0 {
            fc_summ_ok = 0;
        }
        st_put(0, FC_POOL + k, FC_Z, FC_V);
        k = k + 1;
    }
    u_zero(FC_SUMA);
    fc_suma_ok = 1;
    k = 0;
    while k < 16 fuel 16 {
        fc_amount(FC_V, 3, 5, small, 50);
        if fc_suma_ok && u_add(FC_SUMA, FC_SUMA, FC_V) != 0 {
            fc_suma_ok = 0;
        }
        st_put(1, FC_POOL + k / 4, FC_POOL + k % 4, FC_V);
        k = k + 1;
    }
    if fc_chance(1, 3) {
        fc_amount(FC_V, 0, 1, small, 50);
        if fc_summ_ok && u_add(FC_SUMM, FC_SUMM, FC_V) != 0 {
            fc_summ_ok = 0;
        }
        st_put(0, FC_K77, FC_Z, FC_V);
    }
    let i = 0;
    while i < 3 fuel 3 {
        fc_amount(FC_S + i, 0, 1, small, 400);
        if i > 0 {
            if fc_chance(1, 2) {
                let j = fc_below(i);
                u_copy(FC_S + i, FC_S + j);
                fc_near(FC_S + i);
            }
        }
        i = i + 1;
    }
    if !fc_summ_ok {
        u_copy(FC_SUMM, FC_MAX);
    }
    if !fc_suma_ok {
        u_copy(FC_SUMA, FC_MAX);
    }
    if cm {
        u_copy(FC_S, FC_SUMM);
    }
    if ca {
        u_copy(FC_S + 2, FC_SUMA);
    }
    if cm1 {
        u_copy(FC_S + 1, FC_SUMM);
    }
    if fc_chance(1, 2) {
        // i over 1, 2, 0.
        let n = 0;
        while n < 3 fuel 3 {
            let s = (n + 1) % 3;
            n = n + 1;
            if (s == 0 && cm) || (s == 1 && cm1) || (s == 2 && ca) {
                continue;
            }
            if fc_chance(1, 2) {
                let j = fc_below(3);
                u_copy(FC_T, FC_S + j);
                fc_near(FC_T);
                u_copy(FC_S + s, FC_T);
            }
        }
    }
    // Scalar s<i> is state 2 + i (after m and a; fuzz_checker.rs's
    // scalar_key had 3 + i, which never set s0 and put s2 in no state).
    i = 0;
    while i < 3 fuel 3 {
        st_put(2 + i, FC_Z, FC_Z, FC_S + i);
        i = i + 1;
    }
    return 0;
}

// The arguments of op into IS_ARG.. (args_for).
fn fc_args(op: u64) -> u64 {
    let p = 0;
    while p < op_np[op] fuel MAX_PARAMS {
        if pa_ty[op_p0[op] + p] == 0 {
            u_copy(IS_ARG + p, FC_POOL + fc_below(4));
        } else if fc_chance(2, 5) {
            let k0 = FC_POOL + fc_below(4);
            let c = fc_below(3);
            if c == 0 {
                st_get(FC_T, 2 + fc_below(3), FC_Z, FC_Z);
            } else if c == 1 {
                st_get(FC_T, 0, k0, FC_Z);
            } else {
                let k1 = FC_POOL + fc_below(4);
                st_get(FC_T, 1, k0, k1);
            }
            if fc_chance(1, 3) {
                u_sub(FC_T, FC_MAX, FC_T);
            }
            fc_near(FC_T);
            u_copy(IS_ARG + p, FC_T);
        } else {
            fc_value(IS_ARG + p);
        }
        p = p + 1;
    }
    return 0;
}

// What the search found: 0 nothing, 1 a fault, 2 a broken invariant (its
// index in fc_vinv).
var fc_vinv: u64;

// Run op from many invariant-satisfying states (search); the first fault
// or broken invariant ends it.
fn fc_search(op: u64) -> u64 {
    let found = 0;
    let it = 0;
    while it < FC_BUDGET * 25 fuel 1000 {
        if found >= FC_BUDGET {
            break;
        }
        it = it + 1;
        fc_random_state(fc_cm, fc_cm1, fc_ca);
        if it_check_invariants() != NIL {
            continue;
        }
        found = found + 1;
        let c = 0;
        while c < 6 fuel 6 {
            fc_args(op);
            let r = interp_call(op);
            fc_calls = fc_calls + 1;
            if r == STOP_OVERFLOW || r == STOP_UNDERFLOW {
                return 1;
            }
            let inv = it_check_invariants();
            if inv != NIL {
                fc_vinv = inv;
                return 2;
            }
            c = c + 1;
        }
    }
    return 0;
}

// The child: parse the program in src and fuzz every operation; prints
// "R acc calls sem just other wrong rng" and one "W" line per wrong ok.
fn fc_child() -> u64 {
    if lex() != 0 {
        exit(9);
    }
    program();
    interp_init();
    let op = 0;
    while op < n_ops fuel MAX_OPS {
        let d = 0;
        while d < fc_nd fuel FC_MAXD {
            if fc_str_eq(fc_ck + fc_ds[d], fc_de[d] - fc_ds[d], bufaddr(src) + op_s[op], op_e[op] - op_s[op]) {
                break;
            }
            d = d + 1;
        }
        if d == fc_nd {
            fc_acc = fc_acc + 1;
            let v = fc_search(op);
            if v != 0 {
                fc_wrong = fc_wrong + 1;
                put('W');
                put(' ');
                put_src(op_s[op], op_e[op]);
                put(' ');
                if v == 1 {
                    fc_puts(bufaddr(fc_kw) + 5, 9);
                    put_num(stop);
                } else {
                    fc_puts(bufaddr(fc_kw) + 24, 10);
                    put_src(inv_s[fc_vinv], inv_e[fc_vinv]);
                }
                put('\n');
            }
        } else if fc_dk[d] == 1 {
            fc_sem = fc_sem + 1;
            if fc_search(op) != 0 {
                fc_just = fc_just + 1;
            }
        } else {
            fc_other = fc_other + 1;
        }
        op = op + 1;
    }
    put('R');
    put(' ');
    put_num(fc_acc);
    put(' ');
    put_num(fc_calls);
    put(' ');
    put_num(fc_sem);
    put(' ');
    put_num(fc_just);
    put(' ');
    put_num(fc_other);
    put(' ');
    put_num(fc_wrong);
    put(' ');
    put_num(fc_rng);
    put('\n');
    flush();
    exit(0);
    return 0;
}

var fc_rp: u64;

fn fc_rnum(b: u64) -> u64 {
    while fc_rp < fc_ckn && load8(b + fc_rp) == ' ' fuel FC_CKCAP {
        fc_rp = fc_rp + 1;
    }
    let v = 0;
    while fc_rp < fc_ckn && load8(b + fc_rp) >= '0' && load8(b + fc_rp) <= '9' fuel 21 {
        v = wadd(wmul(v, 10), load8(b + fc_rp) - '0');
        fc_rp = fc_rp + 1;
    }
    return v;
}

var fc_dflt_tip: [u8; 32] = "examples/tip20_core.tl";

fn fc_run() -> u64 {
    // No arguments (scripts/test.sh's src-tl/tests hook, run from the
    // repository root): the in-process checker, 300 programs of seed
    // 0x5eedc4ec. CHECK "-" also means in process.
    let check = 0;
    let tip = bufaddr(fc_dflt_tip);
    let seed = 1592640748;
    let programs = 300;
    if argc() >= 6 {
        check = sys_argv(2);
        if load8(check) == '-' && load8(check + 1) == 0 {
            check = 0;
        }
        tip = sys_argv(3);
        seed = fc_parse_u64(sys_argv(4));
        programs = fc_parse_u64(sys_argv(5));
    }
    let tipbuf = arena_alloc(MAX_SRC);
    let tipn = sys_read_file(tip, tipbuf, MAX_SRC);
    if tipn == U64_ALL {
        flush();
        exit(2);
    }
    fc_ck = arena_alloc(FC_CKCAP);
    let res = arena_alloc(FC_CKCAP);
    fc_slots_init();
    fc_rng = seed;
    let parse_fail = 0;
    let acc_whole = 0;
    let acc_ops = 0;
    let calls = 0;
    let sem = 0;
    let just = 0;
    let other = 0;
    let wrong = 0;
    let crashes = 0;
    let genesis = 0;
    let n = 0;
    while n < programs fuel 1000000000 {
        if n == 0 {
            fc_txt = tipbuf;
            fc_txn = tipn;
        } else {
            fc_gen_program();
            fc_txt = fc_b;
            fc_txn = fc_bn;
        }
        fc_check(check, fc_txt, fc_txn);
        if fc_ckst != 0 {
            parse_fail = parse_fail + 1;
            if parse_fail <= 3 {
                put_num(fc_ckst);
                put(' ');
                fc_puts(fc_ck, fc_ckn);
                fc_puts(fc_txt, fc_txn);
            }
            n = n + 1;
            continue;
        }
        fc_parse_diags();
        let d = 0;
        while d < fc_nd fuel FC_MAXD {
            if fc_dk[d] == 2 {
                genesis = genesis + 1;
                break;
            }
            d = d + 1;
        }
        if fc_nd == 0 {
            acc_whole = acc_whole + 1;
        }
        if n == 0 {
            n = n + 1;
            continue;
        }
        let i = 0;
        while i < fc_txn fuel MAX_SRC {
            src[i] = load8(fc_txt + i);
            i = i + 1;
        }
        len = fc_txn;
        fc_acc = 0;
        fc_calls = 0;
        fc_sem = 0;
        fc_just = 0;
        fc_other = 0;
        fc_wrong = 0;
        let pid = sys_fork_capture();
        if pid == 0 {
            fc_child();
        }
        let rn = sys_collect(res, FC_CKCAP);
        let st = sys_wait(pid);
        // The R line is last; W lines before it.
        let r0 = rn;
        if rn > 0 {
            r0 = rn - 1;
        }
        while r0 > 0 && load8(res + r0 - 1) != '\n' fuel FC_CKCAP {
            r0 = r0 - 1;
        }
        if st != 0 || rn == 0 || load8(res + r0) != 'R' {
            crashes = crashes + 1;
            if crashes <= 3 {
                put_str_crash(st);
                fc_puts(res, rn);
                fc_puts(fc_txt, fc_txn);
            }
            n = n + 1;
            continue;
        }
        let save = fc_ckn;
        fc_ckn = rn;
        fc_rp = r0 + 1;
        acc_ops = acc_ops + fc_rnum(res);
        calls = calls + fc_rnum(res);
        sem = sem + fc_rnum(res);
        just = just + fc_rnum(res);
        other = other + fc_rnum(res);
        let w = fc_rnum(res);
        fc_rng = fc_rnum(res);
        fc_ckn = save;
        if w > 0 {
            if wrong < 5 {
                put_wrong();
                fc_puts(res, r0);
                fc_puts(fc_txt, fc_txn);
            }
            wrong = wrong + w;
        }
        n = n + 1;
    }
    let over = sem - just;
    let den = sem;
    if den == 0 {
        den = 1;
    }
    let tenths = (over * 2000 + den) / (2 * den);
    fc_msgi = 0;
    fc_msg_part(0);
    fc_put_hex(seed);
    fc_msg_part(0);
    put_num(programs);
    fc_msg_part(0);
    put_num(parse_fail);
    fc_msg_part(0);
    put_num(acc_whole);
    fc_msg_part(0);
    put_num(acc_ops);
    fc_msg_part(0);
    put_num(calls);
    fc_msg_part(0);
    put_num(wrong);
    fc_msg_part(0);
    put_num(sem);
    fc_msg_part(0);
    put_num(just);
    fc_msg_part(0);
    put_num(over);
    fc_msg_part(0);
    put_num(tenths / 10);
    put('.');
    put_num(tenths % 10);
    fc_msg_part(0);
    put_num(other);
    fc_msg_part(0);
    fc_msgi = 0;
    fc_msg_part(1);
    put_num(programs);
    fc_msg_part(1);
    put_num(parse_fail);
    fc_msg_part(1);
    put_num(acc_whole);
    fc_msg_part(1);
    put_num(acc_ops);
    fc_msg_part(1);
    put_num(calls);
    fc_msg_part(1);
    put_num(wrong);
    fc_msg_part(1);
    put_num(sem);
    fc_msg_part(1);
    put_num(just);
    fc_msg_part(1);
    put_num(over);
    fc_msg_part(1);
    put_num(other);
    fc_msg_part(1);
    put_num(crashes);
    fc_msg_part(1);
    put_num(genesis);
    fc_msg_part(1);
    flush();
    if parse_fail != 0 || wrong != 0 || crashes != 0 || genesis != 0 {
        return 1;
    }
    // The default run must reproduce the Rust test's counts for seed
    // 0x5eedc4ec and 300 programs, which pins the same random stream.
    if argc() < 6 {
        if acc_whole != 53 || acc_ops != 165 || calls != 33501 || sem != 411 || just != 251 || other != 0 {
            return 1;
        }
    }
    return 0;
}

var fc_lbl: [u8; 32] = "CRASH status WRONG OK ";

fn put_str_crash(st: u64) -> u64 {
    fc_puts(bufaddr(fc_lbl), 13);
    put_num(st);
    return put('\n');
}

fn put_wrong() -> u64 {
    fc_puts(bufaddr(fc_lbl) + 13, 9);
    return put('\n');
}

fn fc_gen_mode() -> u64 {
    let seed = fc_parse_u64(sys_argv(2));
    let n = fc_parse_u64(sys_argv(3));
    let s = 0;
    while s < n fuel 1000000000 {
        fc_rng = seed + s;
        fc_gen_program();
        fc_puts(fc_b, fc_bn);
        put(0);
        s = s + 1;
    }
    flush();
    return 0;
}

fn main() -> u64 {
    init_words();
    fc_init();
    if argc() < 2 {
        return fc_run();
    }
    let mode = sys_argv(1);
    if load8(mode) == 'g' {
        return fc_gen_mode();
    }
    if argc() < 6 {
        exit(2);
    }
    return fc_run();
}
@legacy;
