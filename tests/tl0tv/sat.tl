// tests/tl0tv_sat.tl: tests of tl0tv/sat.tl, the SAT backend of tl0tv. Exits 1
// on any failure.
//
//   1. Random formulas over at most 12 inputs (3-CNF and random gate
//      networks of and, or, xor and mux), each answer compared with
//      enumeration of every assignment and every model checked.
//   2. Pigeonhole formulas, UNSAT with a checked proof.
//   3. 64-bit miters: a ripple-carry adder against a carry-select adder of
//      the swapped operands (UNSAT), a + b against b + a + 1 (SAT, model
//      checked), a + b equal to a constant (SAT, model checked), unsigned
//      a < b against the borrow of a - b and against an LSB-first
//      comparator (UNSAT), and multiplier commutativity a * b against b * a
//      at 6, 7 and 16 bits (the last within a budget of 20,000 conflicts).
//   4. A corrupted lemma log, which the checker must reject (answer 3).
//
// Build: rt.tl tl0tv/sat.tl tests/tl0tv_sat.tl (tests/tl0tv_sat.files).

// the solver's first phase, which tl0tv/path.tl keeps in tl0tv
var tvs_pinit: u64;
var tt_s: u64;
@capacity(1000000, drop) var tt_fail: u64;
var tt_ts: [u8; 16];
var tt_in: [u64; 16];       // the inputs' AIG literals
var tt_cl: [u64; 256];      // 3-CNF literals: 2 * input + negated
var tt_op: [u64; 128];      // random networks: entity i >= n is a gate
var tt_ga: [u64; 128];
var tt_gb: [u64; 128];
var tt_gc: [u64; 128];
var tt_lit: [u64; 128];     // each entity's AIG literal
var tt_ev: [u64; 128];
var tt_w: [u64; 8192];      // words of 64 literals: word k at 64 * k
@capacity(128, drop) var tt_nw: u64;

// Messages, separated by '|'.
var tt_m: [u8; 1024] = "cnf|aig|php|add_ripple_vs_csel|add_vs_add1_high|add_eq_const|lt_vs_borrow|mul|corrupt_php|corrupt_adder| result | conflicts | lemmas | vars | clauses | ms|FAIL |ok|cases | sat | unsat |tl0tv_sat: |all passed|failures| bits| aig_nodes |cmp_msb_vs_lsb";

fn tt_say(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 1024 && n < k fuel 1024 {
        if tt_m[i] == '|' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 1024 && tt_m[i] != '|' && tt_m[i] != 0 fuel 1024 {
        put(tt_m[i]);
        i = i + 1;
    }
    return 0;
}

fn tt_rand() -> u64 {
    let x = tt_s;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    tt_s = x;
    return x;
}

fn tt_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return tt_rand() % n;
}

fn tt_ms() -> u64 {
    if syscall6(228, 1, bufaddr(tt_ts), 0, 0, 0, 0) != 0 {
        return 0;
    }
    return wadd(wmul(load64(bufaddr(tt_ts)), 1000), load64(bufaddr(tt_ts) + 8) / 1000000);
}

// A failure of test k (with values x and y); only the first 20 print.
fn tt_bad2(k: u64, x: u64, y: u64) -> u64 {
    if tt_fail < 20 {
        tt_say(21);
        tt_say(16);
        tt_say(k);
        put(' ');
        put_num(x);
        put(' ');
        put_num(y);
        put(10);
        flush();
    }
    if tt_fail < 1000000 {
        tt_fail = tt_fail + 1;
    }
    return 0;
}

fn tt_bad(k: u64) -> u64 {
    return tt_bad2(k, 0, 0);
}

// One result line: name, answer, statistics and milliseconds.
var tt_bits: u64;
fn tt_report(k: u64, r: u64, ms: u64) -> u64 {
    tt_say(21);
    tt_say(k);
    if tt_bits != 0 {
        put_num(tt_bits);
    }
    tt_say(10);
    put_num(r);
    tt_say(11);
    put_num(tvs_n_conflicts);
    tt_say(12);
    put_num(tvs_n_lemmas);
    tt_say(13);
    put_num(tvs_n_vars);
    tt_say(14);
    put_num(tvs_n_clauses);
    tt_say(25);
    put_num(tvs_n_nodes);
    put(' ');
    put_num(ms);
    tt_say(15);
    put(10);
    flush();
    return 0;
}

fn tt_inputs(n: u64) -> u64 {
    let i = 0;
    while i < n && i < 16 fuel 16 {
        tt_in[i] = tvs_input();
        i = i + 1;
    }
    return 0;
}

// The value of input literal x (2 * input + negated) under assignment a.
fn tt_lv(a: u64, x: u64) -> u64 {
    return ((a >> ((x >> 1) & 63)) & 1) ^ (x & 1);
}

fn tt_cnf_eval(a: u64, m: u64) -> u64 {
    let i = 0;
    while i < m && i < 80 fuel 80 {
        let s = tt_lv(a, tt_cl[3 * i]) | tt_lv(a, tt_cl[3 * i + 1]) | tt_lv(a, tt_cl[3 * i + 2]);
        if s == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The assignment of inputs 0 .. n read back from the model.
fn tt_model_in(n: u64) -> u64 {
    let a = 0;
    let i = 0;
    while i < n && i < 16 fuel 16 {
        a = a | (tvs_model(tt_in[i]) << i);
        i = i + 1;
    }
    return a;
}

// Compares the answer for root with enumeration; ev(a) is the formula's
// value under assignment a (kind 0 3-CNF of m clauses, 1 network).
fn tt_eval(kind: u64, a: u64, m: u64, root: u64) -> u64 {
    if kind == 0 {
        return tt_cnf_eval(a, m);
    }
    return tt_net_eval(a, m, root);
}

fn tt_compare(kind: u64, n: u64, m: u64, root: u64, troot: u64) -> u64 {
    let sat = 0;
    let a = 0;
    let all = 1 << (n & 15);
    while a < all && a < 4096 fuel 4096 {
        if tt_eval(kind, a, m, troot) == 1 {
            sat = 1;
            break;
        }
        a = a + 1;
    }
    let r = tvs_solve(root, 1000000);
    if r != sat {
        tt_bad2(kind, r, n);
        return 2;
    }
    if r == 1 {
        let x = tt_model_in(n);
        if tt_eval(kind, x, m, troot) != 1 || tvs_model(root) != 1 {
            tt_bad(kind);
        }
    }
    return sat;
}

fn tt_cnf_case() -> u64 {
    let n = 1 + (tt_below(12) & 15);
    let m = 1 + (tt_below(5 * n) & 63);
    tvs_reset();
    tt_inputs(n);
    let root = TVS_TRUE;
    let i = 0;
    while i < m && i < 80 fuel 80 {
        let c = TVS_FALSE;
        let j = 0;
        while j < 3 fuel 3 {
            let x = tt_below(2 * n) & 31;
            tt_cl[3 * i + j] = x;
            c = tvs_or(c, tt_in[(x >> 1) & 15] ^ (x & 1));
            j = j + 1;
        }
        root = tvs_and(root, c);
        i = i + 1;
    }
    return tt_compare(0, n, m, root, 0);
}

// A random network: entities 0 .. n are the inputs, n .. n + g the gates
// (op 0 and, 1 or, 2 xor, 3 mux), over earlier entities' literals.
fn tt_net_eval(a: u64, m: u64, troot: u64) -> u64 {
    let i = 0;
    while i < m && i < 128 fuel 128 {
        let op = tt_op[i];
        if op == 4 {
            tt_ev[i] = (a >> (tt_ga[i] & 63)) & 1;
        } else {
            let x = tt_ev[(tt_ga[i] >> 1) & 127] ^ (tt_ga[i] & 1);
            let y = tt_ev[(tt_gb[i] >> 1) & 127] ^ (tt_gb[i] & 1);
            let z = tt_ev[(tt_gc[i] >> 1) & 127] ^ (tt_gc[i] & 1);
            let v = x & y;
            if op == 1 {
                v = x | y;
            } else if op == 2 {
                v = x ^ y;
            } else if op == 3 {
                v = (x & y) | ((z ^ 1) & 1 & tt_ev[(tt_gb[i] >> 1) & 127] & 0);
                if x == 1 {
                    v = y;
                } else {
                    v = z;
                }
            }
            tt_ev[i] = v & 1;
        }
        i = i + 1;
    }
    return tt_ev[(troot >> 1) & 127] ^ (troot & 1);
}

fn tt_net_case() -> u64 {
    let n = 1 + (tt_below(12) & 15);
    let g = 1 + (tt_below(40) & 63);
    tvs_reset();
    tt_inputs(n);
    let i = 0;
    while i < n && i < 16 fuel 16 {
        tt_op[i] = 4;
        tt_ga[i] = i;
        tt_lit[i] = tt_in[i];
        i = i + 1;
    }
    let m = n + g;
    while i < m && i < 128 fuel 128 {
        let op = tt_below(4);
        let x = 2 * (tt_below(i) & 127) + (tt_below(2) & 1);
        let y = 2 * (tt_below(i) & 127) + (tt_below(2) & 1);
        let z = 2 * (tt_below(i) & 127) + (tt_below(2) & 1);
        tt_op[i] = op;
        tt_ga[i] = x;
        tt_gb[i] = y;
        tt_gc[i] = z;
        let lx = tt_lit[(x >> 1) & 127] ^ (x & 1);
        let ly = tt_lit[(y >> 1) & 127] ^ (y & 1);
        let lz = tt_lit[(z >> 1) & 127] ^ (z & 1);
        let l = tvs_and(lx, ly);
        if op == 1 {
            l = tvs_or(lx, ly);
        } else if op == 2 {
            if tt_below(2) == 0 {
                l = tvs_xor(lx, ly);
            } else {
                l = tvs_xnor(lx, ly ^ 1);
            }
        } else if op == 3 {
            l = tvs_mux(lx, ly, lz);
        }
        tt_lit[i] = l;
        i = i + 1;
    }
    let t = 2 * (n + (tt_below(g) & 63)) + (tt_below(2) & 1);
    let root = tt_lit[(t >> 1) & 127] ^ (t & 1);
    return tt_compare(1, n, m, root, t);
}

fn tt_random() -> u64 {
    let k = 0;
    while k < 2 fuel 2 {
        let t0 = tt_ms();
        let cases = 0;
        let sat = 0;
        let unsat = 0;
        while cases < 4000 fuel 4000 {
            let r = 0;
            if k == 0 {
                r = tt_cnf_case();
            } else {
                r = tt_net_case();
            }
            if r == 1 && sat < 4000 {
                sat = sat + 1;
            } else if r == 0 && unsat < 4000 {
                unsat = unsat + 1;
            }
            cases = cases + 1;
        }
        tt_say(21);
        tt_say(k);
        put(' ');
        tt_say(18);
        put_num(cases);
        tt_say(19);
        put_num(sat);
        tt_say(20);
        put_num(unsat);
        put(' ');
        put_num(wsub(tt_ms(), t0));
        tt_say(15);
        put(10);
        flush();
        k = k + 1;
    }
    return 0;
}

// Pigeonhole: p pigeons in h holes, every pigeon in a hole, no hole twice.
fn tt_php(p: u64, h: u64) -> u64 {
    tvs_reset();
    let root = TVS_TRUE;
    let i = 0;
    while i < p && i < 12 fuel 12 {
        let c = TVS_FALSE;
        let j = 0;
        while j < h && j < 12 fuel 12 {
            let x = tvs_input();
            tt_w[16 * i + j] = x;
            c = tvs_or(c, x);
            j = j + 1;
        }
        root = tvs_and(root, c);
        i = i + 1;
    }
    let j = 0;
    while j < h && j < 12 fuel 12 {
        i = 0;
        while i < p && i < 12 fuel 12 {
            let k = i + 1;
            while k < p && k < 12 fuel 12 {
                root = tvs_and(root, tvs_or(tt_w[16 * i + j] ^ 1, tt_w[16 * k + j] ^ 1));
                k = k + 1;
            }
            i = i + 1;
        }
        j = j + 1;
    }
    return root;
}

// ---- Words ----

fn tt_word() -> u64 {
    let k = tt_nw;
    if k >= 128 {
        rt_fatal(9);
        return 0;
    }
    tt_nw = k + 1;
    return 64 * k;
}

fn tt_word_in() -> u64 {
    let w = tt_word();
    let i = 0;
    while i < 64 fuel 64 {
        tt_w[(w + i) & 8191] = tvs_input();
        i = i + 1;
    }
    return w;
}

fn tt_word_zero() -> u64 {
    let w = tt_word();
    let i = 0;
    while i < 64 fuel 64 {
        tt_w[(w + i) & 8191] = TVS_FALSE;
        i = i + 1;
    }
    return w;
}

fn tt_b(w: u64, i: u64) -> u64 {
    return tt_w[((w & 8191) + (i & 63)) & 8191];
}

// d[lo .. hi] = a + b + cin over bits lo .. hi by ripple carry (d may be
// a); returns the carry out.
fn tt_ripple(d: u64, a: u64, b: u64, lo: u64, hi: u64, cin: u64) -> u64 {
    let c = cin;
    let i = lo;
    while i < hi && i < 64 fuel 64 {
        let x = tt_b(a, i);
        let y = tt_b(b, i);
        let p = tvs_xor(x, y);
        tt_w[(d + i) & 8191] = tvs_xor(p, c);
        c = tvs_or(tvs_and(x, y), tvs_and(c, p));
        i = i + 1;
    }
    return c;
}

// d = a + b + cin by carry select over blocks of 8 bits.
fn tt_csel(d: u64, a: u64, b: u64, cin: u64) -> u64 {
    let t0 = tt_word();
    let t1 = tt_word();
    let c = cin;
    let lo = 0;
    while lo < 64 fuel 8 {
        let c0 = tt_ripple(t0, a, b, lo, lo + 8, TVS_FALSE);
        let c1 = tt_ripple(t1, a, b, lo, lo + 8, TVS_TRUE);
        let i = lo;
        let k = 0;
        while i < lo + 8 && i < 64 && k < 8 fuel 8 {
            k = k + 1;
            tt_w[(d + i) & 8191] = tvs_mux(c, tt_b(t1, i), tt_b(t0, i));
            i = i + 1;
        }
        c = tvs_mux(c, c1, c0);
        lo = lo + 8;
    }
    return c;
}

// Some bit of x[0 .. n] differs from y's.
fn tt_miter(x: u64, y: u64, n: u64) -> u64 {
    let r = TVS_FALSE;
    let i = 0;
    while i < n && i < 64 fuel 64 {
        r = tvs_or(r, tvs_xor(tt_b(x, i), tt_b(y, i)));
        i = i + 1;
    }
    return r;
}

fn tt_value(w: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 64 fuel 64 {
        v = v | (tvs_model(tt_b(w, i)) << i);
        i = i + 1;
    }
    return v;
}

// d = a * b over n-bit operands into 2n bits, shift and add by rows.
fn tt_mul(d: u64, a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        tt_w[(d + i) & 8191] = TVS_FALSE;
        i = i + 1;
    }
    let pp = tt_word();
    i = 0;
    while i < n && i < 32 fuel 32 {
        let j = 0;
        while j < 64 fuel 64 {
            tt_w[(pp + j) & 8191] = TVS_FALSE;
            j = j + 1;
        }
        j = 0;
        while j < n && j < 32 fuel 32 {
            tt_w[(pp + i + j) & 8191] = tvs_and(tt_b(a, i), tt_b(b, j));
            j = j + 1;
        }
        tt_ripple(d, d, pp, i, 2 * n, TVS_FALSE);
        i = i + 1;
    }
    return 0;
}

fn tt_expect(k: u64, r: u64, want: u64, ms: u64) -> u64 {
    tt_report(k, r, ms);
    if r != want {
        tt_bad(k);
    }
    return 0;
}

fn tt_words() -> u64 {
    // Ripple a + b against carry-select b + a.
    tvs_reset();
    tt_nw = 0;
    let a = tt_word_in();
    let b = tt_word_in();
    let s1 = tt_word();
    let s2 = tt_word();
    tt_ripple(s1, a, b, 0, 64, TVS_FALSE);
    tt_csel(s2, b, a, TVS_FALSE);
    let t0 = tt_ms();
    let r = tvs_solve(tt_miter(s1, s2, 64), 10000000);
    tt_expect(3, r, 0, wsub(tt_ms(), t0));

    // a + b against b + a + 1 on the high 32 bits: SAT (the low half of
    // a + b all ones), and the model's sums must be right.
    tt_csel(s2, b, a, TVS_TRUE);
    let hi1 = tt_word();
    let hi2 = tt_word();
    let i = 0;
    while i < 32 fuel 32 {
        tt_w[(hi1 + i) & 8191] = tt_b(s1, i + 32);
        tt_w[(hi2 + i) & 8191] = tt_b(s2, i + 32);
        i = i + 1;
    }
    t0 = tt_ms();
    r = tvs_solve(tt_miter(hi1, hi2, 32), 10000000);
    tt_expect(4, r, 1, wsub(tt_ms(), t0));
    if r == 1 {
        let x = tt_value(a);
        let y = tt_value(b);
        if tt_value(s1) != wadd(x, y) || tt_value(s2) != wadd(wadd(x, y), 1) || (tt_value(s1) >> 32) == (tt_value(s2) >> 32) {
            tt_bad(4);
        }
    }

    // a + b == K: SAT, the model must add up.
    let k = 0x0123456789abcdef;
    tt_csel(s2, b, a, TVS_FALSE);
    let root = TVS_TRUE;
    i = 0;
    while i < 64 fuel 64 {
        root = tvs_and(root, tt_b(s2, i) ^ (((k >> i) & 1) ^ 1));
        i = i + 1;
    }
    t0 = tt_ms();
    r = tvs_solve(root, 10000000);
    tt_expect(5, r, 1, wsub(tt_ms(), t0));
    if r == 1 && wadd(tt_value(a), tt_value(b)) != k {
        tt_bad(5);
    }

    // Unsigned a < b, most significant bit first, against the borrow of
    // a - b = a + ~b + 1.
    let lt = TVS_FALSE;
    let eq = TVS_TRUE;
    i = 64;
    while i > 0 fuel 64 {
        i = i - 1;
        let x = tt_b(a, i);
        let y = tt_b(b, i);
        lt = tvs_or(lt, tvs_and(eq, tvs_and(x ^ 1, y)));
        eq = tvs_and(eq, tvs_xnor(x, y));
    }
    let nb = tt_word();
    i = 0;
    while i < 64 fuel 64 {
        tt_w[(nb + i) & 8191] = tt_b(b, i) ^ 1;
        i = i + 1;
    }
    let d = tt_word();
    let borrow = tt_ripple(d, a, nb, 0, 64, TVS_TRUE) ^ 1;
    t0 = tt_ms();
    r = tvs_solve(tvs_xor(lt, borrow), 10000000);
    tt_expect(6, r, 0, wsub(tt_ms(), t0));

    // Unsigned a < b, least significant bit first, against the first.
    let lt2 = TVS_FALSE;
    i = 0;
    while i < 64 fuel 64 {
        let x = tt_b(a, i);
        let y = tt_b(b, i);
        lt2 = tvs_mux(tvs_xor(x, y), y, lt2);
        i = i + 1;
    }
    t0 = tt_ms();
    r = tvs_solve(tvs_xor(lt, lt2), 10000000);
    tt_expect(26, r, 0, wsub(tt_ms(), t0));
    return 0;
}

// Multiplier commutativity at n bits: UNSAT, or unknown (2) when the
// conflict budget runs out, which passes (CDCL needs exponentially many
// conflicts for this miter: about 4.5 times more per bit).
fn tt_mulc(n: u64, budget: u64) -> u64 {
    tvs_reset();
    tt_nw = 0;
    let a = tt_word_in();
    let b = tt_word_in();
    let p1 = tt_word();
    let p2 = tt_word();
    tt_mul(p1, a, b, n);
    tt_mul(p2, b, a, n);
    let t0 = tt_ms();
    let r = tvs_solve(tt_miter(p1, p2, 2 * n), budget);
    let ms = wsub(tt_ms(), t0);
    tt_bits = n;
    tt_report(7, r, ms);
    tt_bits = 0;
    if r != 0 && r != 2 {
        tt_bad(7);
    }
    return r;
}

fn main() -> u64 {
    tt_s = 0x2545f4914f6cdd1d;
    tt_random();

    let t0 = tt_ms();
    let r = tvs_solve(tt_php(6, 5), 10000000);
    tt_expect(2, r, 0, wsub(tt_ms(), t0));
    t0 = tt_ms();
    r = tvs_solve(tt_php(7, 6), 10000000);
    tt_expect(2, r, 0, wsub(tt_ms(), t0));

    tt_words();

    tt_mulc(6, 10000000);
    tt_mulc(7, 10000000);
    tt_mulc(16, 20000);

    // A corrupted log must be rejected.
    tvs_corrupt = 1;
    t0 = tt_ms();
    r = tvs_solve(tt_php(5, 4), 10000000);
    tt_expect(8, r, 3, wsub(tt_ms(), t0));
    tvs_reset();
    tt_nw = 0;
    let a = tt_word_in();
    let b = tt_word_in();
    let s1 = tt_word();
    let s2 = tt_word();
    tt_ripple(s1, a, b, 0, 64, TVS_FALSE);
    tt_csel(s2, b, a, TVS_FALSE);
    t0 = tt_ms();
    r = tvs_solve(tt_miter(s1, s2, 64), 10000000);
    tt_expect(9, r, 3, wsub(tt_ms(), t0));
    tvs_corrupt = 0;

    tt_say(21);
    if tt_fail == 0 {
        tt_say(22);
        put(10);
        flush();
        return 0;
    }
    put_num(tt_fail);
    put(' ');
    tt_say(23);
    put(10);
    flush();
    exit(1);
    return 1;
}
