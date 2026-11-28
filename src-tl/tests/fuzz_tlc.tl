// Compiler fuzzing (built from src-tl/tests/fuzz_tlc.files: rt.tl sys.tl
// tests/lib/tl0_gen.tl tests/lib/ledger_gen.tl tests/fuzz_tlc.tl): tl0c
// with tests/lib/tl0_gen.tl's programs, and the tl-ledger checker, interpreter
// and native code with tests/lib/ledger_gen.tl's.
//
//   fuzz_tlc gen SEED
//       The tl0 program of SEED with tests/tl0's "// expect:" header.
//   fuzz_tlc lgen SEED
//       The ledger program of SEED.
//   fuzz_tlc run DIR SEED N TLC [TLC ...]
//       Programs SEED..SEED+N-1: each TLC compiles it (tlc build0, stdin
//       the program, 120 s at most), every TLC's ELF must be byte-identical
//       to the first's, and the first's ELF, run (20 s at most), must print
//       the evaluator's output and exit with its status (132 when it
//       traps). A failing program is kept as DIR/fail-SEED.tl. Prints the
//       counts; exits 1 on any failure.
//   fuzz_tlc total DIR SEED N TLC
//       The same with tg_total_mode: every function is @total and drawn
//       from trap-free forms. A build the safety checker rejects is
//       counted (the checker's incompleteness); one it accepts must run
//       to the evaluator's result and never trap.
//   fuzz_tlc stress DIR SEED N TLC [TLC ...]
//       The same as run with tg_stress: deep if/else nesting, deep
//       expressions, long functions, many block lets and edge constants.
//       fuzz_tlc sgen SEED, sgarble DIR SEED N TLC and sreduce DIR SEED
//       TLC are gen, garble and reduce for its programs.
//   fuzz_tlc garble DIR SEED N TLC
//       Each program with 1 to 4 random edits (bytes deleted, inserted,
//       replaced, a range duplicated or the tail cut): TLC must exit 0 or 1
//       within 60 s, never die on a signal; a build that compiles must,
//       run with stdin empty, exit or trap (SIGILL), never die on another
//       signal (a timeout is counted, not failed: an edit can raise fuel).
//   fuzz_tlc reduce DIR SEED TLC
//       Shrink a failing tl0 program of run mode (no trap kept): each
//       statement in turn becomes "g0 = g0;", each expression the number
//       0, kept when the evaluator still runs it without a trap and TLC's
//       build still disagrees with it; repeated until nothing changes.
//       Writes DIR/reduced.tl with the expect header.
//   fuzz_tlc lstress DIR SEED N TLC DST
//       ledger with tg_stress (long ops, deep terms and if / else chains,
//       edge constants); fuzz_tlc lsgen SEED prints one.
//   fuzz_tlc lgarble DIR SEED N TLC DST
//       ledger with each program garbled first (garble's edits): TLC check
//       exits 0 or 1, a rejection's every diagnostic has a kind and its
//       own message (no "error[]", no bare "parse error"), and what it
//       accepts runs the same in the interpreter and native code.
//   fuzz_tlc deep DIR SEED N TLC
//       Programs nested past what a recursive descent follows, 1 to
//       100000 levels, in one of 20 shapes. 14 tl0 shapes (parentheses,
//       unary !, sums, nested calls, a const, array types, conditions,
//       indexes, &&, if, while, blocks with lets, else if chains, @total)
//       go to TLC build0: it exits 0 or 1, never on a signal (tl0c's error
//       48 past its depth), compiles every one up to 512 levels, and what
//       it compiles exits 1 (0 for an odd run of !). 6 ledger shapes (sums,
//       products, parentheses either side, else if chains, nested ifs) go
//       to TLC check: exit 0 or 1, never a signal.
//   fuzz_tlc ledger DIR SEED N TLC DST
//       Each ledger program goes to TLC check (exit 0 or 1, never a signal);
//       one it accepts runs the DST program DST (src-tl/tests/dst.files, the
//       program on stdin, run from the repository root) from seed SEED + i,
//       2 seeds of 2000 ops in generator mode i % 4 (mode 4 is
//       tests/cover.tl's): the interpreter and gen0's module must
//       agree on every outcome, cell and invariant (exit 0). Prints the
//       accepted and rejected counts.
//   fuzz_tlc limits DIR TLC
//       TLC check at tl's own bounds, where it once exited 7 or printed an
//       empty kind. Calibrated first (bisecting RLIMIT_STACK): base, the
//       smallest stack a shallow program checks under, and the first
//       nesting of 64, 128, ... parentheses whose check needs more than
//       twice that and 16 KiB (need). Under stacks from twice base and 8
//       KiB up to need, where the forked parser dies on SIGSEGV, it must
//       exit 0 or 1 and never print "error[]", and report the parser's
//       signal as error[limit] at least once; with twice need it checks
//       (exit 0). Prints the three numbers. a / b nested 255 deep (the most check.tl's term stack holds at the parse
//       depth bound) exits 1 with error[limit], and a + b nested 255 deep
//       with a and b bounded exits 0.
//
//   fuzz_tlc mutate DIR SEED N TLC BASE [BASE ...]
//   fuzz_tlc t0lim DIR TLC
//       Grammar-aware mutations of real sources and tl0c past each of its
//       fixed tables: tests/fuzz_mut.tl.
//
// DIR holds the scratch files (p.tl, p0.bin, p1.bin, ..., p.out, p.err).

var tf_buf: [u8; 4096];
var tf_dir: u64;
var tf_dn: u64;
var tf_bin: [u64; 8];
var tf_tlc: [u64; 8];
var tf_ptl: u64;
var tf_pout: u64;
var tf_perr: u64;
var tf_null: u64;
var tf_got: u64;
var tf_ref: u64;
var tf_cmp: u64;
var tf_fail: u64;
var tf_msg: [u8; 640] = "programs |slow |repairs |traps |ok |fail |seed |ELF differs from the first compiler's: |compile status |run status |expected |stdout differs|rejected |compiled |run_timeouts |garbled |crashes |odd_status |the safety checker accepted @total functions that trap or break a @pre or @range (1) |accepted |check status |dst status |base_stack_kib |depth |deep_stack_kib |no kind or message: check status |";
var tf_ms: [u64; 32];
var tf_me: [u64; 32];

const TF_CAP = 16777216;
const M_PROGRAMS = 0;
const M_SLOW = 1;
const M_REPAIRS = 2;
const M_TRAPS = 3;
const M_OK = 4;
const M_FAIL = 5;
const M_SEED = 6;
const M_ELF = 7;
const M_CSTATUS = 8;
const M_RSTATUS = 9;
const M_EXPECTED = 10;
const M_STDOUT = 11;
const M_REJECTED = 12;
const M_COMPILED = 13;
const M_TIMEOUTS = 14;
const M_GARBLED = 15;
const M_CRASHES = 16;
const M_ODD = 17;
const M_UNSOUND = 18;
const M_ACCEPTED = 19;
const M_CKSTATUS = 20;
const M_DSTSTATUS = 21;
const M_BASE = 22;
const M_DEPTH = 23;
const M_NEED = 24;
const M_NOMSG = 25;

fn tf_init_msg() -> u64 {
    let i = 0;
    let k = 0;
    let st = 0;
    while tf_msg[i] != 0 fuel 640 {
        if tf_msg[i] == '|' {
            tf_ms[k] = st;
            tf_me[k] = i;
            k = k + 1;
            st = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn tf_say(m: u64) -> u64 {
    let i = tf_ms[m];
    while i < tf_me[m] fuel 640 {
        put(tf_msg[i]);
        i = i + 1;
    }
    return 0;
}

fn tf_count(m: u64, v: u64) -> u64 {
    tf_say(m);
    put_num(v);
    put(' ');
    return 0;
}

fn tf_num(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    if load8(p) == '0' && load8(p + 1) == 'x' {
        i = 2;
        while load8(p + i) != 0 fuel 20 {
            let c = load8(p + i);
            let d = c - '0';
            if c >= 'a' {
                d = c - 'a' + 10;
            }
            v = v * 16 + d;
            i = i + 1;
        }
        return v;
    }
    while load8(p + i) != 0 fuel 20 {
        v = v * 10 + load8(p + i) - '0';
        i = i + 1;
    }
    return v;
}

// DIR/name as a NUL-terminated string in the arena (name: up to 32 bytes
// at tf_buf, n of them).
fn tf_path(n: u64) -> u64 {
    let p = arena_alloc(tf_dn + n + 2);
    let i = 0;
    while i < tf_dn fuel 4096 {
        store8(p + i, load8(tf_dir + i));
        i = i + 1;
    }
    store8(p + tf_dn, '/');
    i = 0;
    while i < n fuel 32 {
        store8(p + tf_dn + 1 + i, tf_buf[i]);
        i = i + 1;
    }
    store8(p + tf_dn + 1 + n, 0);
    return p;
}

fn tf_paths() -> u64 {
    tf_buf[0] = 'p';
    tf_buf[1] = '.';
    tf_buf[2] = 't';
    tf_buf[3] = 'l';
    tf_ptl = tf_path(4);
    tf_buf[0] = 'p';
    tf_buf[1] = '.';
    tf_buf[2] = 'o';
    tf_buf[3] = 'u';
    tf_buf[4] = 't';
    tf_pout = tf_path(5);
    tf_buf[2] = 'e';
    tf_buf[3] = 'r';
    tf_buf[4] = 'r';
    tf_perr = tf_path(5);
    let k = 0;
    while k < 8 fuel 8 {
        tf_buf[0] = 'p';
        tf_buf[1] = '0' + k;
        tf_buf[2] = '.';
        tf_buf[3] = 'b';
        tf_buf[4] = 'i';
        tf_buf[5] = 'n';
        tf_bin[k] = tf_path(6);
        k = k + 1;
    }
    tf_null = arena_alloc(16);
    store64(tf_null, 0x6c756e2f7665642f);
    store64(tf_null + 8, 0x6c);
    tf_got = arena_alloc(TF_CAP);
    tf_ref = arena_alloc(TF_CAP);
    tf_cmp = arena_alloc(TF_CAP);
    return 0;
}

// 1 when a signal ended tf_spawn's last child: its status is then 128 +
// the signal, while an exit status of 129 to 255 (exit(641) is 129) is a
// plain exit.
var tf_sig: u64;

// RLIMIT_STACK in bytes for tf_spawn's children (0: inherited).
var tf_stack: u64;

// Spawn argv av with stdin from path ip, stdout to op (created 0755),
// stderr to ep, killed by SIGALRM after secs; its status (128 + signal
// when a signal ended it, with tf_sig set).
fn tf_spawn(av: u64, ip: u64, op: u64, ep: u64, secs: u64) -> u64 {
    flush();
    let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) == 1 {
        exit(4);
    }
    if pid == 0 {
        let fi = syscall6(SYS_OPEN, ip, 0, 0, 0, 0, 0);
        let fo = syscall6(SYS_OPEN, op, O_WRONLY_CREAT_TRUNC, 493, 0, 0, 0);
        let fe = syscall6(SYS_OPEN, ep, O_WRONLY_CREAT_TRUNC, 420, 0, 0, 0);
        if slt(fi, 0) == 1 || slt(fo, 0) == 1 || slt(fe, 0) == 1 {
            exit(126);
        }
        syscall6(SYS_DUP2, fi, 0, 0, 0, 0, 0);
        syscall6(SYS_DUP2, fo, 1, 0, 0, 0, 0);
        syscall6(SYS_DUP2, fe, 2, 0, 0, 0, 0);
        syscall6(37, secs, 0, 0, 0, 0, 0);
        if tf_stack != 0 {
            // setrlimit(RLIMIT_STACK, {tf_stack, tf_stack})
            let rl = arena_alloc(16);
            store64(rl, tf_stack);
            store64(rl + 8, tf_stack);
            syscall6(160, 3, rl, 0, 0, 0, 0);
        }
        let envp = arena_alloc(8);
        syscall6(SYS_EXECVE, load64(av), av, envp, 0, 0, 0);
        exit(127);
    }
    let st = arena_alloc(8);
    while syscall6(SYS_WAIT4, pid, st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
    }
    let s = load64(st) & 65535;
    tf_sig = (s & 127) != 0;
    if tf_sig == 0 {
        return (s >> 8) & 255;
    }
    return 128 + (s & 127);
}

fn tf_av2(a: u64, b: u64) -> u64 {
    let av = arena_alloc(24);
    store64(av, a);
    store64(av + 8, b);
    store64(av + 16, 0);
    return av;
}

var tf_build0: [u8; 8] = "build0";

fn tf_compile(tlc: u64, k: u64) -> u64 {
    let av = tf_av2(tlc, bufaddr(tf_build0));
    return tf_spawn(av, tf_ptl, tf_bin[k], tf_perr, 120);
}

// A tl0 program (not one starting "ledger") is written with the @legacy;
// module marker after it: generated programs are not checked by default
// (tl0c/checked.tl), they test the compiler's other passes.
var tf_ledger: [u8; 8] = "ledger";
var tf_legacy: [u8; 16] = "\n@legacy;\n";

fn tf_write_prog() -> u64 {
    let n = tg_pn;
    let k = 0;
    while k < 6 && k < n && tg_p[k] == tf_ledger[k] fuel 8 {
        k = k + 1;
    }
    if k < 6 && n + 10 <= TG_PCAP {
        let i = 0;
        while i < 10 fuel 16 {
            tg_p[n + i] = tf_legacy[i];
            i = i + 1;
        }
        tg_pn = n + 10;
    }
    let r = sys_write_file(tf_ptl, bufaddr(tg_p), tg_pn);
    tg_pn = n;
    if r != 0 {
        exit(4);
    }
    return 0;
}

fn tf_same(a: u64, na: u64, b: u64, nb: u64) -> u64 {
    if na != nb {
        return 0;
    }
    let i = 0;
    while i < na fuel TF_CAP {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Keep the failing program as DIR/fail-SEED.tl and say why.
fn tf_keep(seed: u64, why: u64, v: u64) -> u64 {
    tf_fail = tf_fail + 1;
    tf_say(M_FAIL);
    tf_say(M_SEED);
    put_num(seed);
    put(' ');
    tf_say(why);
    put_num(v);
    put(10);
    let n = 0;
    tf_buf[0] = 'f';
    tf_buf[1] = 'a';
    tf_buf[2] = 'i';
    tf_buf[3] = 'l';
    tf_buf[4] = '-';
    n = 5;
    let p = 1;
    while seed / p >= 10 fuel 19 {
        p = p * 10;
    }
    while p > 0 fuel 20 {
        tf_buf[n] = '0' + seed / p % 10;
        n = n + 1;
        p = p / 10;
    }
    tf_buf[n] = '.';
    tf_buf[n + 1] = 't';
    tf_buf[n + 2] = 'l';
    sys_write_file(tf_path(n + 3), bufaddr(tg_p), tg_pn);
    flush();
    return 0;
}

// The program with tests/tl0's expect header into the output.
fn tf_header() -> u64 {
    put('/');
    put('/');
    put(' ');
    put('e');
    put('x');
    put('p');
    put('e');
    put('c');
    put('t');
    put(':');
    put(' ');
    return 0;
}

fn tf_gen(seed: u64) -> u64 {
    if tg_program(seed) != 0 {
        exit(3);
    }
    if tg_exit == 132 {
        tf_header();
        put('t');
        put('r');
        put('a');
        put('p');
        put(10);
    } else {
        tf_header();
        put('e');
        put('x');
        put('i');
        put('t');
        put(' ');
        put_num(tg_exit);
        put(10);
    }
    tf_header();
    put('s');
    put('t');
    put('d');
    put('o');
    put('u');
    put('t');
    put(' ');
    put('"');
    let i = 0;
    while i < tg_on fuel TG_OCAP {
        if tg_o[i] == 10 {
            put('\\');
            put('n');
        } else {
            put(tg_o[i]);
        }
        i = i + 1;
    }
    put('"');
    put(10);
    i = 0;
    while i < tg_pn fuel TG_PCAP {
        put(tg_p[i]);
        i = i + 1;
    }
    flush();
    return 0;
}

// Run program seed through every compiler and the first's ELF.
fn tf_one(seed: u64, ntlc: u64, total: u64) -> u64 {
    tf_write_prog();
    let k = 0;
    let nref = 0;
    while k < ntlc fuel 8 {
        let st = tf_compile(tf_tlc[k], k);
        if st != 0 {
            if total != 0 && st == 1 && k == 0 {
                return 2;
            }
            return tf_keep(seed, M_CSTATUS, st) + 1;
        }
        let n = sys_read_file(tf_bin[k], tf_got, TF_CAP);
        if k == 0 {
            nref = n;
            let i = 0;
            while i < n fuel TF_CAP {
                store8(tf_ref + i, load8(tf_got + i));
                i = i + 1;
            }
        } else if tf_same(tf_ref, nref, tf_got, n) == 0 {
            return tf_keep(seed, M_ELF, k) + 1;
        }
        k = k + 1;
    }
    if total != 0 && (tg_exit == 132 || tg_viol != 0) {
        return tf_keep(seed, M_UNSOUND, tg_viol) + 1;
    }
    let av = tf_av2(tf_bin[0], 0);
    let st = tf_spawn(av, tf_null, tf_pout, tf_perr, 20);
    if st != tg_exit {
        tf_keep(seed, M_RSTATUS, st);
        tf_say(M_EXPECTED);
        put_num(tg_exit);
        put(10);
        flush();
        return 1;
    }
    let n = sys_read_file(tf_pout, tf_got, TF_CAP);
    if tf_same(tf_got, n, bufaddr(tg_o), tg_on) == 0 {
        return tf_keep(seed, M_STDOUT, 0) + 1;
    }
    return 0;
}

fn tf_run(total: u64) -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    let ntlc = argc() - 5;
    if ntlc == 0 || ntlc > 8 || (total != 0 && ntlc != 1) {
        exit(2);
    }
    tf_paths();
    let k = 0;
    while k < ntlc fuel 8 {
        tf_tlc[k] = sys_argv(5 + k);
        k = k + 1;
    }
    tg_total_mode = total;
    let progs = 0;
    let ok = 0;
    let rejected = 0;
    let i = 0;
    while i < n fuel 100000000 {
        if tg_program(seed + i) == 0 {
            progs = progs + 1;
            let r = tf_one(seed + i, ntlc, total);
            if r == 0 {
                ok = ok + 1;
            } else if r == 2 {
                rejected = rejected + 1;
            }
        }
        i = i + 1;
    }
    tf_count(M_PROGRAMS, progs);
    tf_count(M_OK, ok);
    tf_count(M_SLOW, tg_slow);
    tf_count(M_REPAIRS, tg_repairs);
    tf_count(M_TRAPS, tg_kept);
    if total != 0 {
        tf_count(M_COMPILED, progs - rejected - tf_fail);
        tf_count(M_REJECTED, rejected);
    }
    tf_count(M_FAIL, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

var tf_alpha: [u8; 64] = "(){}[];,=+-*/%<>!&|^@0123456789xvfg \n'\"\\:._abcdeuwlt#~?$";

fn tf_garble() -> u64 {
    let edits = tg_below(4) + 1;
    let e = 0;
    while e < edits fuel 4 {
        let kind = tg_below(5);
        let at = tg_below(tg_pn + 1);
        if kind == 0 && tg_pn > 0 {
            let w = tg_below(8) + 1;
            if at + w > tg_pn {
                w = tg_pn - at;
            }
            let i = at;
            while i + w < tg_pn fuel TG_PCAP {
                tg_p[i] = tg_p[i + w];
                i = i + 1;
            }
            tg_pn = tg_pn - w;
        } else if kind == 1 && tg_pn + 1 < TG_PCAP {
            let i = tg_pn;
            while i > at fuel TG_PCAP {
                tg_p[i] = tg_p[i - 1];
                i = i - 1;
            }
            let c = tf_alpha[tg_below(57)];
            if tg_ch(1, 16) {
                c = tg_below(256);
            }
            tg_p[at] = c;
            tg_pn = tg_pn + 1;
        } else if kind == 2 && at < tg_pn {
            let c = tf_alpha[tg_below(57)];
            if tg_ch(1, 16) {
                c = tg_below(256);
            }
            tg_p[at] = c;
        } else if kind == 3 && tg_pn > 0 {
            let from = tg_below(tg_pn);
            let w = tg_below(64) + 1;
            if from + w > tg_pn {
                w = tg_pn - from;
            }
            if tg_pn + w < TG_PCAP {
                let i = tg_pn + w - 1;
                while i >= at + w fuel TG_PCAP {
                    tg_p[i] = tg_p[i - w];
                    i = i - 1;
                }
                let j = 0;
                while j < w fuel 64 {
                    let src_i = from + j;
                    if src_i >= at {
                        src_i = src_i + w;
                    }
                    tg_p[at + j] = tg_p[src_i];
                    j = j + 1;
                }
                tg_pn = tg_pn + w;
            }
        } else if kind == 4 && tg_ch(1, 4) {
            tg_pn = at;
        }
        e = e + 1;
    }
    return 0;
}

fn tf_garble_run() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    tf_paths();
    let tlc = sys_argv(5);
    let progs = 0;
    let rejected = 0;
    let compiled = 0;
    let timeouts = 0;
    let odd = 0;
    let i = 0;
    while i < n fuel 100000000 {
        if tg_program(seed + i) == 0 {
            progs = progs + 1;
            tf_garble();
            tf_write_prog();
            let st = tf_compile(tlc, 0);
            if st == 1 {
                rejected = rejected + 1;
            } else if st == 0 {
                compiled = compiled + 1;
                let av = tf_av2(tf_bin[0], 0);
                let rs = tf_spawn(av, tf_null, tf_pout, tf_perr, 5);
                if tf_sig == 1 && rs == 142 {
                    timeouts = timeouts + 1;
                } else if tf_sig == 1 && rs != 132 {
                    tf_keep(seed + i, M_RSTATUS, rs);
                }
            } else if st >= 128 {
                tf_keep(seed + i, M_CSTATUS, st);
            } else {
                odd = odd + 1;
                tf_keep(seed + i, M_ODD, st);
            }
        }
        i = i + 1;
    }
    tf_count(M_GARBLED, progs);
    tf_count(M_REJECTED, rejected);
    tf_count(M_COMPILED, compiled);
    tf_count(M_TIMEOUTS, timeouts);
    tf_count(M_ODD, odd);
    tf_count(M_FAIL, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

// A decimal string in the arena.
fn tf_dstr(v: u64) -> u64 {
    let p = arena_alloc(24);
    let q = 1;
    while v / q >= 10 fuel 19 {
        q = q * 10;
    }
    let n = 0;
    while q > 0 fuel 20 {
        store8(p + n, '0' + v / q % 10);
        n = n + 1;
        q = q / 10;
    }
    store8(p + n, 0);
    return p;
}

var tf_check: [u8; 8] = "check";

// lgarble: tf_ledger garbles each program first (tf_garble).
var tf_lgarble: u64;

fn tf_ledger() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    tf_paths();
    let tlc = sys_argv(5);
    if argc() < 7 {
        exit(2);
    }
    let dst = sys_argv(6);
    tl_init();
    let accepted = 0;
    let rejected = 0;
    let i = 0;
    while i < n fuel 100000000 {
        lg_program(seed + i);
        if tf_lgarble != 0 {
            tf_garble();
        }
        tf_write_prog();
        let av = arena_alloc(32);
        store64(av, tlc);
        store64(av + 8, bufaddr(tf_check));
        store64(av + 16, tf_ptl);
        store64(av + 24, 0);
        let st = tf_spawn(av, tf_null, tf_pout, tf_perr, 120);
        if st == 1 {
            rejected = rejected + 1;
            // Every diagnostic has a kind and a message: no "error[]", and
            // no parse error without its own text.
            tf_gotn = sys_read_file(tf_perr, tf_got, TF_CAP);
            if tf_gotn == U64_ALL {
                tf_gotn = 0;
            }
            if tl_has(tf_got, tf_gotn, 5) || tl_has(tf_got, tf_gotn, 8) {
                tf_keep(seed + i, M_NOMSG, st);
            }
        } else if st != 0 {
            tf_keep(seed + i, M_CKSTATUS, st);
        } else {
            accepted = accepted + 1;
            let dv = arena_alloc(48);
            store64(dv, dst);
            store64(dv + 8, tf_dstr(seed + i));
            store64(dv + 16, tf_dstr(2));
            store64(dv + 24, tf_dstr(2000));
            store64(dv + 32, tf_dstr(i % 4));
            store64(dv + 40, 0);
            let ds = tf_spawn(dv, tf_ptl, tf_pout, tf_perr, 300);
            if ds != 0 {
                tf_keep(seed + i, M_DSTSTATUS, ds);
            }
        }
        i = i + 1;
    }
    tf_count(M_PROGRAMS, n);
    tf_count(M_ACCEPTED, accepted);
    tf_count(M_REJECTED, rejected);
    tf_count(M_FAIL, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

// Whether TLC's build of the program in tg_p disagrees with the evaluator
// (tg_o, tg_exit): its build fails, its status or its stdout differ.
fn tf_bad(tlc: u64) -> u64 {
    tf_write_prog();
    let st = tf_compile(tlc, 0);
    if st != 0 {
        return 1;
    }
    let av = tf_av2(tf_bin[0], 0);
    st = tf_spawn(av, tf_null, tf_pout, tf_perr, 20);
    if st != tg_exit {
        return 1;
    }
    let n = sys_read_file(tf_pout, tf_got, TF_CAP);
    return tf_same(tf_got, n, bufaddr(tg_o), tg_on) == 0;
}

fn tf_reduce() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    tf_paths();
    let tlc = sys_argv(4);
    if tg_program(seed) != 0 || tg_exit == 132 || tf_bad(tlc) == 0 {
        exit(3);
    }
    let changed = 1;
    let tries = 0;
    let kept = 0;
    let g = tg_node(E_GLB, 0, 0, 0, 0);
    while changed != 0 fuel 64 {
        changed = 0;
        let n = 1;
        let top = tg_n;
        while n < top fuel TG_NCAP {
            let k = tg_k[n];
            let ok = 0;
            let ka = tg_a[n];
            let kb = tg_b[n];
            let kd = tg_d[n];
            if n == g {
                ok = 0;
            } else if (k == S_SET && !(ka == 1 && kb == 0 && kd == g)) || k == S_IF || k == S_LOOP || k == S_RET || k == S_ADC || k == S_CALLS || k == S_BRK || k == S_CONT {
                tg_k[n] = S_SET;
                tg_a[n] = 1;
                tg_b[n] = 0;
                tg_d[n] = g;
                ok = 1;
            } else if k != E_NUM && k != E_ARG && k < S_SET && k != 0 {
                tg_k[n] = E_NUM;
                tg_a[n] = 0;
                ok = 1;
            }
            if ok != 0 {
                tries = tries + 1;
                tv_main();
                let good = 0;
                if tv_trap == 0 {
                    tg_print();
                    good = tf_bad(tlc);
                }
                if good != 0 {
                    kept = kept + 1;
                    changed = 1;
                } else {
                    tg_k[n] = k;
                    tg_a[n] = ka;
                    tg_b[n] = kb;
                    tg_d[n] = kd;
                }
            }
            n = n + 1;
        }
    }
    tv_main();
    tg_print();
    tf_bad(tlc);
    tf_buf[0] = 'r';
    tf_buf[1] = 'e';
    tf_buf[2] = 'd';
    tf_buf[3] = '.';
    tf_buf[4] = 't';
    tf_buf[5] = 'l';
    let p = tf_path(6);
    tf_say(M_PROGRAMS);
    put_num(tries);
    put(' ');
    tf_say(M_OK);
    put_num(kept);
    put(10);
    flush();
    sys_write_file(p, bufaddr(tg_p), tg_pn);
    return 0;
}

// ---- deep ----
// Each shape is 5 parts ended by '|': a prefix, a part repeated d times, a
// middle, a part repeated d times and a suffix.
var df_txt: [u8; 4096] = "fn main() -> u64 { return |(|1|)|; }\n|fn main() -> u64 { return |!|1||; }\n|fn main() -> u64 { return |(|1| + 0)|; }\n|fn id(a: u64) -> u64 { return a; }\nfn main() -> u64 { return |id(|1|)|; }\n|const C = |(|1|)|;\nfn main() -> u64 { return C; }\n|var g: |[|u64|; 1]|;\nfn main() -> u64 { return 1; }\n|fn main() -> u64 { let x = 1;\nif |(|x == 1|)| { x = 2; }\nreturn x - 1; }\n|var a: [u64; 4];\nfn main() -> u64 { return 1 + |a[|0|]|; }\n|fn main() -> u64 { let x = 1;\nif |(x == 1 && |x == 1|)| { x = 2; }\nreturn x - 1; }\n|fn main() -> u64 { let x = 0;\n|if x == 0 { |x = 1;\n|} |return x; }\n|fn main() -> u64 { let x = 0;\n|while x < 1 fuel 2 { |x = x + 1;\n|} |return x; }\n|fn main() -> u64 { let x = 0;\n|if x == 0 { let y = 1; |x = y;\n|} |return x; }\n|fn main() -> u64 { let x = 3;\nif x == 0 { x = 1; }| else if x == 0 { x = 2; }|||\nreturn 1; }\n|@total\nfn main() -> u64 { return |(|1|)|; }\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n    require a| + a||| >= 0 else E0;\n}\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n    require |(|a| + 1)| >= 0 else E0;\n}\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n    require |a + (|a|)| >= 0 else E0;\n}\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n    if a == 0 { s0 = s0; }| else if a == 1 { s0 = s0; }|||\n}\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n|    if a > 0 {\n|    s0 = s0;\n|    }\n|}\n|ledger fz;\nstate m: map[address] u256;\nstate s0: u256;\ninvariant i0: sum(m) == s0;\nop o0(p: address, a: u64) {\n    require a| * a||| >= 0 else E0;\n}\n|";
// Shapes 0 to 13 are tl0 for tlc build0, 14 to 19 ledger for tlc check.
const DF_TL0 = 14;
const DF_SHAPES = 20;
var df_s: [u64; 128];
var df_e: [u64; 128];

fn df_init() -> u64 {
    let i = 0;
    let k = 0;
    let st = 0;
    while df_txt[i] != 0 fuel 4096 {
        if df_txt[i] == '|' {
            df_s[k] = st;
            df_e[k] = i;
            k = k + 1;
            st = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn df_len(k: u64) -> u64 {
    return df_e[k] - df_s[k];
}

// Part k of df_txt onto the program.
fn df_put(k: u64) -> u64 {
    let i = df_s[k];
    while i < df_e[k] fuel 4096 {
        tg_p[tg_pn] = df_txt[i];
        tg_pn = tg_pn + 1;
        i = i + 1;
    }
    return 0;
}

// Program SEED: shape SEED % DF_SHAPES, nested d deep, a quarter of them
// under 64 and the rest up to 4000, 16000 or 100000 (cut to fit TG_PCAP).
// Returns d.
fn df_program(seed: u64) -> u64 {
    tg_rs = seed;
    tg_pn = 0;
    let r = tg_below(4);
    let d = tg_below(64) + 1;
    if r == 1 {
        d = tg_below(4000) + 1;
    } else if r == 2 {
        d = tg_below(16000) + 1;
    } else if r == 3 {
        d = tg_below(100000) + 1;
    }
    let b = seed % DF_SHAPES * 5;
    let per = df_len(b + 1) + df_len(b + 3);
    let fixed = df_len(b) + df_len(b + 2) + df_len(b + 4);
    if fixed + d * per + 1 > TG_PCAP {
        d = (TG_PCAP - fixed - 1) / per;
    }
    df_put(b);
    let i = 0;
    while i < d fuel 100001 {
        df_put(b + 1);
        i = i + 1;
    }
    df_put(b + 2);
    i = 0;
    while i < d fuel 100001 {
        df_put(b + 3);
        i = i + 1;
    }
    df_put(b + 4);
    return d;
}

fn df_run() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    tf_paths();
    df_init();
    let tlc = sys_argv(5);
    let compiled = 0;
    let rejected = 0;
    let i = 0;
    while i < n fuel 100000000 {
        let s = seed + i;
        let d = df_program(s);
        tf_write_prog();
        if s % DF_SHAPES >= DF_TL0 {
            let av = arena_alloc(32);
            store64(av, tlc);
            store64(av + 8, bufaddr(tf_check));
            store64(av + 16, tf_ptl);
            store64(av + 24, 0);
            let cs = tf_spawn(av, tf_null, tf_pout, tf_perr, 120);
            if cs == 0 {
                compiled = compiled + 1;
            } else if cs == 1 {
                rejected = rejected + 1;
            } else {
                tf_keep(s, M_CKSTATUS, cs);
            }
            i = i + 1;
            continue;
        }
        let st = tf_compile(tlc, 0);
        if st == 1 && d > 512 {
            rejected = rejected + 1;
        } else if st == 0 {
            compiled = compiled + 1;
            let want = 1;
            if s % DF_SHAPES == 1 && d % 2 == 1 {
                want = 0;
            }
            let av = tf_av2(tf_bin[0], 0);
            let rs = tf_spawn(av, tf_null, tf_pout, tf_perr, 20);
            if rs != want {
                tf_keep(s, M_RSTATUS, rs);
            }
        } else {
            tf_keep(s, M_CSTATUS, st);
        }
        i = i + 1;
    }
    tf_count(M_PROGRAMS, n);
    tf_count(M_COMPILED, compiled);
    tf_count(M_REJECTED, rejected);
    tf_count(M_FAIL, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

// fuzz_tlc limits (see the header).
var tl_txt: [u8; 512] = "ledger fz;\nstate s0: u256;\nop o0(a: u256, b: u256) {\n    require a <= 1000 else E0;\n    require b >= 1 else E1;\n    require b <= 1000 else E2;\n    s0 = |(|a|)|;\n}\n|error[]|error[limit]: parse error (the parser stopped on signal |error[limit]|]: parse error\n||";
var tl_s: [u64; 16];
var tl_e: [u64; 16];

fn tl_put(k: u64) -> u64 {
    let i = tl_s[k];
    while i < tl_e[k] fuel 512 {
        tg_p[tg_pn] = tl_txt[i];
        tg_pn = tg_pn + 1;
        i = i + 1;
    }
    return 0;
}

// Parts: 0 to 4 the program around its operand, 5 to 8 texts tl_has looks
// for, 9 empty (no opening text: a chain, not a nesting).
// The program: part 0, part 1 d times, part 2 (an operand, or the string
// at op), part 3 d times, part 4.
fn tl_prog(d: u64, open: u64, close: u64) -> u64 {
    tg_pn = 0;
    tl_put(0);
    let i = 0;
    while i < d fuel 65536 {
        tl_put(open);
        i = i + 1;
    }
    tl_put(2);
    i = 0;
    while i < d fuel 65536 {
        if close == 3 {
            tl_put(3);
        } else {
            let j = 0;
            while tf_tail[close + j] != 0 fuel 16 {
                tg_p[tg_pn] = tf_tail[close + j];
                tg_pn = tg_pn + 1;
                j = j + 1;
            }
        }
        i = i + 1;
    }
    tl_put(4);
    return 0;
}

// " / b" at 0 and " + b" at 5 (each NUL-terminated).
var tf_tail: [u8; 16] = " / b\0 + b\0";

// 1 when the n bytes at a hold part k of tl_txt.
fn tl_has(a: u64, n: u64, k: u64) -> u64 {
    let m = tl_e[k] - tl_s[k];
    let i = 0;
    while i + m <= n fuel TF_CAP {
        let j = 0;
        while j < m && load8(a + i + j) == tl_txt[tl_s[k] + j] fuel 512 {
            j = j + 1;
        }
        if j == m {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// TLC check on tg_p: its status, with its stderr in tf_got (tf_gotn bytes).
var tf_gotn: u64;
var tl_runs: u64;
fn tl_check(tlc: u64) -> u64 {
    tl_runs = tl_runs + 1;
    tf_write_prog();
    let av = arena_alloc(32);
    store64(av, tlc);
    store64(av + 8, bufaddr(tf_check));
    store64(av + 16, tf_ptl);
    store64(av + 24, 0);
    let st = tf_spawn(av, tf_null, tf_pout, tf_perr, 120);
    tf_gotn = sys_read_file(tf_perr, tf_got, TF_CAP);
    if tf_gotn == U64_ALL {
        tf_gotn = 0;
    }
    return st;
}

// The largest stack tl_min_stack tries (KiB).
const TL_KIB = 8192;

// The smallest RLIMIT_STACK in KiB, 4 .. TL_KIB, under which TLC checks
// the parenthesized program d deep with exit 0 (bisection: the stack a
// check needs grows with d); TL_KIB + 1 when none is enough.
fn tl_min_stack(tlc: u64, d: u64) -> u64 {
    tl_prog(d, 1, 3);
    let lo = 4;
    let hi = TL_KIB + 1;
    while lo < hi fuel 32 {
        let mid = (lo + hi) / 2;
        tf_stack = mid * 1024;
        let s = tl_check(tlc);
        tf_stack = 0;
        if s == 0 {
            hi = mid;
        } else {
            lo = mid + 1;
        }
    }
    return lo;
}

// tl_txt's parts into tl_s and tl_e.
fn tl_init() -> u64 {
    let i = 0;
    let k = 0;
    let st = 0;
    while tl_txt[i] != 0 fuel 512 {
        if tl_txt[i] == '|' {
            tl_s[k] = st;
            tl_e[k] = i;
            k = k + 1;
            st = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn tf_limits() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    tf_paths();
    let tlc = sys_argv(3);
    tl_init();
    // The parser's own stack, calibrated rather than fixed, so a change to
    // tl's frame sizes moves the numbers but not the test: base is the
    // smallest stack a shallow program checks under; the nesting is the
    // first of 64, 128, ... whose parentheses need 8 KiB more than lo,
    // twice base and 8 KiB (need). The runs stay above lo: tlc itself, not
    // only its parser, dies near base, which moves from run to run.
    let base = tl_min_stack(tlc, 1);
    let deep = 0;
    let need = 0;
    let d = 64;
    while d <= 32768 && deep == 0 fuel 16 {
        need = tl_min_stack(tlc, d);
        if need > base * 2 + 16 {
            deep = d;
        }
        d = d * 2;
    }
    tf_count(M_BASE, base);
    tf_count(M_DEPTH, deep);
    tf_count(M_NEED, need);
    let reported = 0;
    if base > TL_KIB || deep == 0 {
        tf_keep(3, M_CKSTATUS, base);
    } else {
        // From lo up to need the forked parser dies on SIGSEGV:
        // tlc exits 0 or 1, never prints "error[]", and reports the signal
        // as error[limit] at least once.
        tl_prog(deep, 1, 3);
        let k = 0;
        while k < 4 fuel 4 {
            let lo = base * 2 + 8;
            let kib = lo + (need - lo) * k / 4;
            tf_stack = kib * 1024;
            let s1 = tl_check(tlc);
            tf_stack = 0;
            if (s1 != 0 && s1 != 1) || tl_has(tf_got, tf_gotn, 5) {
                tf_keep(kib, M_CKSTATUS, s1);
            }
            reported = reported + tl_has(tf_got, tf_gotn, 6);
            k = k + 1;
        }
        if reported == 0 {
            tf_keep(0, M_CKSTATUS, 0);
        }
        // With twice need it checks (a stack near need passes or fails
        // with where the kernel places it).
        if need * 2 <= TL_KIB {
            tf_stack = need * 2 * 1024;
            let s0 = tl_check(tlc);
            tf_stack = 0;
            if s0 != 0 {
                tf_keep(need, M_CKSTATUS, s0);
            }
        }
    }
    // check.tl's term stack at the parse depth bound.
    tl_prog(255, 9, 0);
    let s2 = tl_check(tlc);
    if s2 != 1 || !tl_has(tf_got, tf_gotn, 7) {
        tf_keep(1, M_CKSTATUS, s2);
    }
    tl_prog(255, 9, 5);
    let s3 = tl_check(tlc);
    if s3 != 0 {
        tf_keep(2, M_CKSTATUS, s3);
    }
    tf_count(M_PROGRAMS, tl_runs);
    tf_count(M_REJECTED, reported);
    tf_count(M_FAIL, tf_fail);
    put(10);
    flush();
    return tf_fail != 0;
}

fn main() -> u64 {
    tf_init_msg();
    if argc() < 3 {
        exit(2);
    }
    let m = sys_argv(1);
    let c = load8(m);
    if c == 'l' && load8(m + 1) == 's' {
        tg_stress = 1;
        if load8(m + 2) == 'g' {
            lg_program(tf_num(sys_argv(2)));
            let i = 0;
            while i < tg_pn fuel TG_PCAP {
                put(tg_p[i]);
                i = i + 1;
            }
            flush();
            return 0;
        }
        if argc() < 6 {
            exit(2);
        }
        return tf_ledger();
    }
    if c == 'c' {
        if load8(m + 1) == 'p' {
            if argc() < 3 {
                exit(2);
            }
            return cz_print();
        }
        if argc() < 6 {
            exit(2);
        }
        return cz_run();
    }
    if c == 's' && load8(m + 1) == 'o' {
        if argc() < 6 {
            exit(2);
        }
        return sd_run();
    }
    if c == 's' && load8(m + 1) == 'p' {
        if argc() < 4 {
            exit(2);
        }
        return sd_print();
    }
    if c == 's' {
        tg_stress = 1;
        if load8(m + 1) == 'g' && load8(m + 2) == 'e' {
            return tf_gen(tf_num(sys_argv(2)));
        }
        if load8(m + 1) == 'g' {
            if argc() < 6 {
                exit(2);
            }
            return tf_garble_run();
        }
        if load8(m + 1) == 'r' {
            return tf_reduce();
        }
        if argc() < 6 {
            exit(2);
        }
        return tf_run(0);
    }
    if c == 'd' {
        if argc() < 6 {
            exit(2);
        }
        return df_run();
    }
    if c == 'g' && load8(m + 1) == 'e' {
        return tf_gen(tf_num(sys_argv(2)));
    }
    if c == 'l' && load8(m + 1) == 'g' && load8(m + 2) == 'a' {
        if argc() < 6 {
            exit(2);
        }
        tf_lgarble = 1;
        return tf_ledger();
    }
    if c == 'l' && load8(m + 1) == 'g' {
        lg_program(tf_num(sys_argv(2)));
        let i = 0;
        while i < tg_pn fuel TG_PCAP {
            put(tg_p[i]);
            i = i + 1;
        }
        flush();
        return 0;
    }
    if c == 'r' && load8(m + 1) == 'e' && load8(m + 2) == 'c' {
        if argc() < 6 {
            exit(2);
        }
        return rz_run();
    }
    if c == 'r' && load8(m + 1) == 'p' {
        return rz_print();
    }
    if c == 'r' && load8(m + 2) == 'd' {
        return tf_reduce();
    }
    if c == 't' && load8(m + 1) == '0' {
        if argc() < 4 {
            exit(2);
        }
        return ml_run();
    }
    if c == 'm' {
        if argc() < 7 {
            exit(2);
        }
        return mt_run();
    }
    if c == 'l' && load8(m + 1) == 'i' {
        if argc() < 4 {
            exit(2);
        }
        return tf_limits();
    }
    if argc() < 6 {
        exit(2);
    }
    if c == 'r' {
        return tf_run(0);
    }
    if c == 't' {
        return tf_run(1);
    }
    if c == 'l' {
        return tf_ledger();
    }
    return tf_garble_run();
}
@legacy;
