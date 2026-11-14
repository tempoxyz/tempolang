// tl-exec differential comparator (dumps from drivers/statedump.tl and
// oracle/evm-ref, format in dump.tl):
//   { cat tl.dump; echo ====; cat ref.dump; } | diff [logs] [all]
// Walks both dumps case by case and prints the first divergent line of each
// divergent case:
//   DIFF <class> <case label> | tl: <line> | ref: <line>
// then "CLASS <name> <n>" per class and "CASES <n> SAME <n> DIFF <n>".
// Tempo forks (labels whose first word is Genesis or T<n>) count under
// tempo-<class>: tl0 has no Tempo semantics yet. "logs"/"log" lines are
// skipped unless argv has "logs" (tl0 counts LOG opcodes, the reference
// counts surviving logs). With "all", every divergent line is printed
// (still one count per case).

var df_names: [u8; 512] = "validity|status|gas|accounts|nonce|balance|code|storage|logs|unsupported|shape|tempo-validity|tempo-status|tempo-gas|tempo-accounts|tempo-nonce|tempo-balance|tempo-code|tempo-storage|tempo-logs|tempo-unsupported|tempo-shape|";
const DC_VALIDITY = 0;
const DC_STATUS = 1;
const DC_GAS = 2;
const DC_ACCOUNTS = 3;
const DC_NONCE = 4;
const DC_BALANCE = 5;
const DC_CODE = 6;
const DC_STORAGE = 7;
const DC_LOGS = 8;
const DC_UNSUPPORTED = 9;
const DC_SHAPE = 10;
const DC_N = 11;
const DF_MAXL = 8388608;      // lines per side

var df_count: [u64; 32];
var df_arg: [u8; 64];
var df_logs: u64;
var df_all: u64;
// line tables: start addresses and lengths
var df_a: u64;
var df_al: u64;
var df_na: u64;
var df_b: u64;
var df_bl: u64;
var df_nb: u64;

fn df_name(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 512 fuel 600 {
        let c = df_names[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            n = n + 1;
        } else if n == k {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn df_put_line(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel J_STEPS {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

// Lines of [p, e) into (starts, lens); returns the count.
fn df_lines(p: u64, e: u64, st: u64, ln: u64) -> u64 {
    let n = 0;
    let s = p;
    while s < e fuel DF_MAXL {
        let q = s;
        while q < e && load8(q) != '\n' fuel J_STEPS {
            q = q + 1;
        }
        store64(st + 8 * n, s);
        store64(ln + 8 * n, q - s);
        n = n + 1;
        s = q + 1;
    }
    return n;
}

fn df_starts(p: u64, n: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    // 1 when the line starts with the given bytes (0 ends the pattern)
    if a != 0 && (n < 1 || load8(p) != a) { return 0; }
    if b != 0 && (n < 2 || load8(p + 1) != b) { return 0; }
    if c != 0 && (n < 3 || load8(p + 2) != c) { return 0; }
    if d != 0 && (n < 4 || load8(p + 3) != d) { return 0; }
    return 1;
}

fn df_skip(p: u64, n: u64) -> u64 {
    if df_logs {
        return 0;
    }
    return df_starts(p, n, 'l', 'o', 'g', 0);
}

fn df_eq(p: u64, pn: u64, q: u64, qn: u64) -> u64 {
    if pn != qn {
        return 0;
    }
    let i = 0;
    while i < pn fuel J_STEPS {
        if load8(p + i) != load8(q + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Start of space-separated field f of a line (n when absent); length in df_fl.
var df_fl: u64;
fn df_field(p: u64, n: u64, f: u64) -> u64 {
    let i = 0;
    let k = 0;
    while i < n fuel J_STEPS {
        let s = i;
        while i < n && load8(p + i) != ' ' fuel J_STEPS {
            i = i + 1;
        }
        if k == f {
            df_fl = i - s;
            return s;
        }
        k = k + 1;
        i = i + 1;
    }
    df_fl = 0;
    return n;
}

fn df_field_eq(p: u64, pn: u64, q: u64, qn: u64, f: u64) -> u64 {
    let a = df_field(p, pn, f);
    let al = df_fl;
    let b = df_field(q, qn, f);
    return df_eq(p + a, al, q + b, df_fl);
}

// Class of a divergence between line p (tl) and line q (reference).
fn df_class(p: u64, pn: u64, q: u64, qn: u64) -> u64 {
    if df_starts(p, pn, 'u', 'n', 's', 0) {
        return DC_UNSUPPORTED;
    }
    let pi = df_starts(p, pn, 'i', 'n', 'v', 0);
    let qi = df_starts(q, qn, 'i', 'n', 'v', 0);
    if pi != qi {
        return DC_VALIDITY;
    }
    if df_starts(p, pn, 's', 't', 'a', 0) && df_starts(q, qn, 's', 't', 'a', 0) {
        return DC_STATUS;
    }
    if df_starts(p, pn, 'g', 'a', 's', 0) && df_starts(q, qn, 'g', 'a', 's', 0) {
        return DC_GAS;
    }
    if df_starts(p, pn, 'l', 'o', 'g', 0) || df_starts(q, qn, 'l', 'o', 'g', 0) {
        return DC_LOGS;
    }
    let pa = df_starts(p, pn, 'a', 'c', 'c', 0);
    let qa = df_starts(q, qn, 'a', 'c', 'c', 0);
    if pa && qa {
        if !df_field_eq(p, pn, q, qn, 1) {
            return DC_ACCOUNTS;
        }
        if !df_field_eq(p, pn, q, qn, 2) {
            return DC_NONCE;
        }
        if !df_field_eq(p, pn, q, qn, 3) {
            return DC_BALANCE;
        }
        return DC_CODE;
    }
    let ps = df_starts(p, pn, 's', 'l', 'o', 0);
    let qs = df_starts(q, qn, 's', 'l', 'o', 0);
    if ps || qs {
        if (ps && qa) || (qs && pa) {
            return DC_STORAGE;     // a slot one side lacks before the next account
        }
        if ps && qs {
            if !df_field_eq(p, pn, q, qn, 1) {
                return DC_ACCOUNTS;
            }
            return DC_STORAGE;
        }
        return DC_STORAGE;
    }
    if pa || qa {
        return DC_ACCOUNTS;        // an account one side lacks (other side at "end")
    }
    return DC_SHAPE;
}

// 1 when the case label (line after "case ") names a Tempo fork.
fn df_tempo(p: u64, n: u64) -> u64 {
    if n < 6 {
        return 0;
    }
    let c = load8(p + 5);
    if c == 'G' {
        return 1;
    }
    return c == 'T' && n > 6 && load8(p + 6) >= '0' && load8(p + 6) <= '9';
}

fn df_report(cls: u64, label: u64, ll: u64, p: u64, pn: u64, q: u64, qn: u64) -> u64 {
    put_s('D', 'I', 'F', 'F');
    put(' ');
    df_name(cls);
    put(' ');
    df_put_line(label + 5, ll - 5);
    put_s(' ', '|', ' ', 't');
    put_s('l', ':', ' ', 0);
    df_put_line(p, pn);
    put_s(' ', '|', ' ', 'r');
    put_s('e', 'f', ':', ' ');
    df_put_line(q, qn);
    put('\n');
    return 0;
}

fn df_ln(t: u64, i: u64) -> u64 {
    return load64(t + 8 * i);
}

// Line index of the next "case" line at or after i (n when none).
fn df_next_case(st: u64, ln: u64, n: u64, i: u64) -> u64 {
    while i < n fuel DF_MAXL {
        if df_starts(df_ln(st, i), df_ln(ln, i), 'c', 'a', 's', 'e') {
            return i;
        }
        i = i + 1;
    }
    return n;
}

fn main() -> u64 {
    exec_init();
    j_init();
    let ai = 1;
    while ai < argc() fuel 8 {
        let n = argv(ai, df_arg, 0, 64);
        if n == 4 && df_arg[0] == 'l' && df_arg[1] == 'o' && df_arg[2] == 'g' && df_arg[3] == 's' {
            df_logs = 1;
        }
        if n == 3 && df_arg[0] == 'a' && df_arg[1] == 'l' && df_arg[2] == 'l' {
            df_all = 1;
        }
        ai = ai + 1;
    }
    j_read_stdin();
    // split at the "====" line
    let p = j_in;
    let e = j_in + j_n;
    let sep = e;
    let s = p;
    while s < e fuel J_STEPS {
        if (s == p || load8(s - 1) == '\n') && s + 4 <= e && load8(s) == '=' && load8(s + 1) == '=' && load8(s + 2) == '=' && load8(s + 3) == '=' {
            sep = s;
            break;
        }
        s = s + 1;
    }
    let bstart = sep;
    while bstart < e && load8(bstart) != '\n' fuel J_STEPS {
        bstart = bstart + 1;
    }
    if bstart < e {
        bstart = bstart + 1;
    }
    df_a = arena_alloc(8 * DF_MAXL);
    df_al = arena_alloc(8 * DF_MAXL);
    df_b = arena_alloc(8 * DF_MAXL);
    df_bl = arena_alloc(8 * DF_MAXL);
    df_na = df_lines(p, sep, df_a, df_al);
    df_nb = df_lines(bstart, e, df_b, df_bl);
    let cases = 0;
    let same = 0;
    let ndiff = 0;
    let i = df_next_case(df_a, df_al, df_na, 0);
    let j = df_next_case(df_b, df_bl, df_nb, 0);
    while i < df_na || j < df_nb fuel DF_MAXL {
        let label = 0;
        let ll = 0;
        if i < df_na {
            label = df_ln(df_a, i);
            ll = df_ln(df_al, i);
        } else {
            label = df_ln(df_b, j);
            ll = df_ln(df_bl, j);
        }
        let ie = df_next_case(df_a, df_al, df_na, i + 1);
        let je = df_next_case(df_b, df_bl, df_nb, j + 1);
        cases = cases + 1;
        let tempo = df_tempo(label, ll) * DC_N;
        let x = i;
        let y = j;
        let found = 0;
        while (x < ie || y < je) && (found == 0 || df_all) fuel DF_MAXL {
            while x < ie && df_skip(df_ln(df_a, x), df_ln(df_al, x)) fuel DF_MAXL {
                x = x + 1;
            }
            while y < je && df_skip(df_ln(df_b, y), df_ln(df_bl, y)) fuel DF_MAXL {
                y = y + 1;
            }
            let lp = 0;
            let pn = 0;
            let lq = 0;
            let qn = 0;
            if x < ie {
                lp = df_ln(df_a, x);
                pn = df_ln(df_al, x);
            }
            if y < je {
                lq = df_ln(df_b, y);
                qn = df_ln(df_bl, y);
            }
            if x >= ie && y >= je {
                break;
            }
            if !df_eq(lp, pn, lq, qn) {
                let cls = df_class(lp, pn, lq, qn);
                if found == 0 {
                    df_count[tempo + cls] = df_count[tempo + cls] + 1;
                }
                found = 1;
                df_report(tempo + cls, label, ll, lp, pn, lq, qn);
                if cls == DC_UNSUPPORTED || cls == DC_VALIDITY || cls == DC_SHAPE {
                    break;
                }
                // resynchronize on account/slot order: advance the smaller line
                let pa = df_starts(lp, pn, 'a', 'c', 'c', 0) || df_starts(lp, pn, 's', 'l', 'o', 0);
                let qa = df_starts(lq, qn, 'a', 'c', 'c', 0) || df_starts(lq, qn, 's', 'l', 'o', 0);
                if pa && qa && !df_field_eq(lp, pn, lq, qn, 1) {
                    let fa = df_field(lp, pn, 1);
                    let fal = df_fl;
                    let fb = df_field(lq, qn, 1);
                    let k = 0;
                    let lt = 0;
                    while k < fal && k < df_fl fuel 64 {
                        if load8(lp + fa + k) != load8(lq + fb + k) {
                            lt = load8(lp + fa + k) < load8(lq + fb + k);
                            break;
                        }
                        k = k + 1;
                    }
                    if lt {
                        x = x + 1;
                    } else {
                        y = y + 1;
                    }
                    continue;
                }
                if pa && !qa {
                    x = x + 1;
                    continue;
                }
                if qa && !pa {
                    y = y + 1;
                    continue;
                }
            }
            x = x + 1;
            y = y + 1;
        }
        if found {
            ndiff = ndiff + 1;
        } else {
            same = same + 1;
        }
        // a case missing on one side: the labels differ
        if i < df_na && j < df_nb && !df_eq(df_ln(df_a, i), df_ln(df_al, i), df_ln(df_b, j), df_ln(df_bl, j)) {
            put_s('M', 'I', 'S', 'M');
            put_s('A', 'T', 'C', 'H');
            put(' ');
            df_put_line(df_ln(df_a, i), df_ln(df_al, i));
            put_s(' ', '|', ' ', 0);
            df_put_line(df_ln(df_b, j), df_ln(df_bl, j));
            put('\n');
            flush();
            return 1;
        }
        i = ie;
        j = je;
    }
    let k = 0;
    while k < 2 * DC_N fuel 64 {
        if df_count[k] != 0 {
            put_s('C', 'L', 'A', 'S');
            put_s('S', ' ', 0, 0);
            df_name(k);
            put(' ');
            put_num(df_count[k]);
            put('\n');
        }
        k = k + 1;
    }
    put_s('C', 'A', 'S', 'E');
    put_s('S', ' ', 0, 0);
    put_num(cases);
    put_s(' ', 'S', 'A', 'M');
    put_s('E', ' ', 0, 0);
    put_num(same);
    put_s(' ', 'D', 'I', 'F');
    put_s('F', ' ', 0, 0);
    put_num(ndiff);
    put('\n');
    flush();
    return 0;
}
@legacy;
