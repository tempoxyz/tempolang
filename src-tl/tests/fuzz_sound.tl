// Differential soundness fuzzing of tl0c's checker and of gen.tl's check
// elision, for fuzz_tlc sound (built with tests/fuzz_tlc.tl, whose
// tf_spawn, tf_path and paths it uses, and tests/lib/tl0_gen.tl's rng).
//
//   fuzz_tlc sound DIR SEED N TLC
//       Program i (SEED + i) is a random helper h and function f, checked
//       by default, written three ways from one random draw:
//         P  as drawn: @pre on h and f, @range on g0 and r0, checks on;
//         T  the same without attributes, @legacy, with h's @pre
//            asserted on entry and every store to a @range global
//            asserted, each by a trap (gen.tl's own proofs still elide
//            checks);
//         R  T with every read of a variable, global or element passed
//            through op(x), an identity call, so neither prover knows a
//            bound and every check stays.
//       main (@trusted) calls f on 48 argument tuples (edges of the drawn
//       bounds, small and huge values) that satisfy f's @pre, after
//       random stores to the globals, and writes each result as 8 bytes.
//       T and R must build. R is the oracle: T must print and exit as R
//       does (an elided check that was needed shows as a missing trap or
//       other bytes). When P builds (the checker proved every site in h
//       and f), R must not trap and P must print what R prints: a trap
//       in R is an unsound proof. A P the checker rejects must say
//       "tl0c: error N line L"; the counts per N are printed. Failing
//       programs are kept as DIR/sound-SEED-{p,t,r}.tl. Exits 1 on any
//       failure.
//   fuzz_tlc sprint SEED K
//       Program SEED's text K (0 P, 1 T, 2 R) on stdout.
//
// The draw leans to what the prover handles (indexes guarded by if and
// while conditions, @pre and @range bounds, masks, % and >>, counted
// loops) with off-by-one bounds, assignments after a guard, || and !, so
// that many programs are accepted and the rest are near misses.

const SD_CAP = 65536;
const SD_IN = 48;
const SD_MAXW = 16;
const SD_NONE = 18446744073709551615;

var sd_b: [u8; 196608];
var sd_n: [u64; 3];
var sd_m: u64;
// The text table, '|'-separated (the SX_ constants); '~' prints as '|'.
var sd_txt: [u8; 1024] = "fn |(|)|: u64|, |) -> u64 {\n|}\n|let | = |;\n|return |if | {\n|} else {\n|while | fuel |break;\n|continue;\n|op(|sd_chk(|@pre(|@range(|) |var |: [u64; |: [u8; |];\n|: u64;\n| && | ~~ |!(|[|]| < | <= | > | >= | == | != | + | - | * | / | % | & | ~ | ^ | << | >> |wadd(|wsub(|wmul(|mulhi(|sar(|rotr(|neg(|\n@legacy;\n|@trusted(\"harness\") fn main() -> u64 {\n|return 0;\n}\n|out(|return sd_trap[op(1)];\n|h(|f(|";
var sd_pre0: [u8; 160] = "var sd_ob: [u8; 8];\n@trusted(\"out\") fn out(v: u64) -> u64 {\nstore64(bufaddr(sd_ob), v);\nsyscall6(1, 1, bufaddr(sd_ob), 8, 0, 0, 0);\nreturn 0;\n}\n";
var sd_pre1: [u8; 192] = "var sd_trap: [u64; 1];\nfn op(x: u64) -> u64 {\nreturn x;\n}\nfn sd_chk(v: u64, n: u64) -> u64 {\nif op(v) > op(n) {\nreturn sd_trap[op(1)];\n}\nreturn v;\n}\n";
var sd_ts: [u64; 80];
var sd_te: [u64; 80];
// Raw memory: a second table (sd_s2), and R's region registry: sd_at(a, w)
// traps unless a..a+w lies in m0 or a block f allocated (R allocates 64
// bytes more than it registers, so blocks are never adjacent).
var sd_tx2: [u8; 256] = "bufaddr(m0)|arena_alloc(|sd_alloc(|load64(|load8(|store64(|store8(|sd_at(| + 8 * (|z0|sd_reg(bufaddr(m0), |);\n|var m0: [u8; |, z0: u64|@trusted(\"arena\") fn blk|() -> u64 {\nreturn |blk|m0|@span(z0, |@capacity(|, drop) |";
var sd_ts2: [u64; 24];
var sd_te2: [u64; 24];
var sd_pre2: [u8; 512] = "var sd_rb: [u64; 512];\nvar sd_rz: [u64; 512];\nvar sd_rn: u64;\nfn sd_reg(p: u64, n: u64) -> u64 {\nif sd_rn < 512 {\nsd_rb[sd_rn] = p;\nsd_rz[sd_rn] = n;\nsd_rn = sd_rn + 1;\n}\nreturn p;\n}\nfn sd_alloc(n: u64) -> u64 {\nreturn sd_reg(arena_alloc(n + 64), n);\n}\nfn sd_at(a: u64, w: u64) -> u64 {\nlet i = 0;\nwhile i < sd_rn fuel 512 {\nif a >= sd_rb[i] && a + w <= sd_rb[i] + sd_rz[i] {\nreturn a;\n}\ni = i + 1;\n}\nreturn sd_trap[op(1)];\n}\n";
var sd_raw: u64;
var sd_nm: u64;
var sd_hz: u64;
// Features (fuzz_tlc sound ... FEAT): bit 0 @span(z0, K) on h (sd_hk the
// bytes h may touch), bit 1 g0 as a @capacity(N, drop) fill counter.
var sd_feat: u64;
var sd_hk: u64;
var sd_nbk: u64;
var sd_bsz: [u64; 4];

const SX_FN = 0;
const SX_LP = 1;
const SX_RP = 2;
const SX_U64 = 3;
const SX_COMMA = 4;
const SX_HEAD = 5;
const SX_CLOSE = 6;
const SX_LET = 7;
const SX_EQ = 8;
const SX_SEMI = 9;
const SX_RET = 10;
const SX_IF = 11;
const SX_OPEN = 12;
const SX_ELSE = 13;
const SX_WHILE = 14;
const SX_FUEL = 15;
const SX_BREAK = 16;
const SX_CONT = 17;
const SX_OP = 18;
const SX_CHK = 19;
const SX_PRE = 20;
const SX_RANGE = 21;
const SX_RPS = 22;
const SX_VAR = 23;
const SX_AU64 = 24;
const SX_AU8 = 25;
const SX_AEND = 26;
const SX_SU64 = 27;
const SX_AND = 28;
const SX_OR = 29;
const SX_NOT = 30;
const SX_LB = 31;
const SX_RB = 32;
const SX_LT = 33;
const SX_ADD = 39;
const SX_WADD = 49;
const SX_LEGACY = 56;
const SX_MAIN = 57;
const SX_MAINEND = 58;
const SX_OUT = 59;
const SX_TRAP = 60;
const SX_H = 61;
const SX_F = 62;

// Masks: 1 P, 2 T, 4 R.
const SD_P = 1;
const SD_T = 2;
const SD_R = 4;
const SD_ALL = 7;

// The draw: array sizes, ranges, the current function's parameters
// (letter and count), locals, live loop counters, h's and f's arity and
// the @pre conjuncts of h (0..3) and f (4..7): parameter, operator (0 <,
// 1 <=, 2 >, 3 >=, 4 ==, 5 !=), token kind (0 number, 1 parameter) and
// value.
var sd_na: u64;
var sd_nb: u64;
var sd_nr: u64;
var sd_gr: u64;
var sd_rr: u64;
var sd_pl: u64;
var sd_np: u64;
var sd_nv: u64;
var sd_wl: [u64; SD_MAXW];
var sd_nwl: u64;
var sd_wn: u64;
var sd_hn: u64;
var sd_fn: u64;
var sd_inf: u64;
var sd_cp: [u64; 8];
var sd_co: [u64; 8];
var sd_ck: [u64; 8];
var sd_cv: [u64; 8];
var sd_cn: [u64; 2];
var sd_args: [u64; 4];

fn sd_init() -> u64 {
    let k = 0;
    let s = 0;
    let i = 0;
    while i < 1024 && k < 80 fuel 1024 {
        if sd_txt[i] == '|' {
            sd_ts[k] = s;
            sd_te[k] = i;
            k = k + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    k = 0;
    s = 0;
    i = 0;
    while i < 256 && k < 24 fuel 256 {
        if sd_tx2[i] == '|' {
            sd_ts2[k] = s;
            sd_te2[k] = i;
            k = k + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Repair spans: the text a rejected P line is patched at, in all three
// texts at once (kind 0 blanked: a whole assignment or store; kind 1
// turned into 0: a condition, a let's value or a returned value; kind 2
// a loop condition after its counter, " < 0"), and
// the P line each starts on.
const SD_SPANS = 1024;
const SD_REP = 24;
var sd_sl: [u64; SD_SPANS];
var sd_sk: [u64; SD_SPANS];
var sd_sa: [u64; 3072];
var sd_sz: [u64; 3072];
var sd_ns: u64;
var sd_line: u64;

fn sd_open() -> u64 {
    let i = sd_ns;
    if i >= SD_SPANS {
        return SD_NONE;
    }
    sd_ns = i + 1;
    sd_sl[i] = sd_line + 1;
    let k = 0;
    while k < 3 fuel 3 {
        sd_sa[i * 3 + k] = sd_n[k];
        k = k + 1;
    }
    return i;
}

fn sd_close(i: u64, kind: u64) -> u64 {
    if i >= SD_SPANS {
        return 0;
    }
    sd_sk[i] = kind;
    let k = 0;
    while k < 3 fuel 3 {
        sd_sz[i * 3 + k] = sd_n[k];
        k = k + 1;
    }
    return 0;
}

// Kind 2, a loop's condition after its counter, becomes " < 0".
var sd_lt0: [u8; 8] = " < 0";

// Patch the span on P line l: 1 when there was one.
fn sd_patch(l: u64) -> u64 {
    let i = sd_ns;
    while i > 0 fuel SD_SPANS {
        i = i - 1;
        if sd_sl[i] == l {
            sd_sl[i] = 0;
            let k = 0;
            while k < 3 fuel 3 {
                let a = sd_sa[i * 3 + k];
                let z = sd_sz[i * 3 + k];
                let j = 0;
                while a < z fuel SD_CAP {
                    let c = ' ';
                    if j == 0 && sd_sk[i] == 1 {
                        c = '0';
                    }
                    if j < 4 && sd_sk[i] == 2 {
                        c = sd_lt0[j];
                    }
                    if sd_b[k * SD_CAP + a] != 10 {
                        sd_b[k * SD_CAP + a] = c;
                    }
                    j = j + 1;
                    a = a + 1;
                }
                k = k + 1;
            }
            return 1;
        }
    }
    return 0;
}

fn sd_s2(t: u64) -> u64 {
    let i = sd_ts2[t];
    while i < sd_te2[t] fuel 256 {
        sd_c(sd_tx2[i]);
        i = i + 1;
    }
    return 0;
}

fn sd_c(c: u64) -> u64 {
    if c == 10 && (sd_m & SD_P) != 0 {
        sd_line = sd_line + 1;
    }
    let k = 0;
    while k < 3 fuel 3 {
        if ((sd_m >> k) & 1) != 0 {
            if sd_n[k] >= SD_CAP {
                exit(5);
            }
            sd_b[k * SD_CAP + sd_n[k]] = c;
            sd_n[k] = sd_n[k] + 1;
        }
        k = k + 1;
    }
    return 0;
}

fn sd_s(t: u64) -> u64 {
    let i = sd_ts[t];
    while i < sd_te[t] fuel 1024 {
        let c = sd_txt[i];
        if c == '~' {
            c = '|';
        }
        sd_c(c);
        i = i + 1;
    }
    return 0;
}

fn sd_z(p: u64) -> u64 {
    let i = 0;
    while load8(p + i) != 0 fuel 4096 {
        sd_c(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn sd_num(v: u64) -> u64 {
    let p = 1;
    while v / p >= 10 fuel 20 {
        p = p * 10;
    }
    while p > 0 fuel 21 {
        sd_c('0' + v / p % 10);
        p = p / 10;
    }
    return 0;
}

fn sd_name(c: u64, k: u64) -> u64 {
    sd_c(c);
    sd_num(k);
    return 0;
}

// Write only into the buffers of mask m (within the current mask); the
// old mask, to restore.
fn sd_only(m: u64) -> u64 {
    let old = sd_m;
    sd_m = old & m;
    return old;
}

fn sd_r(k: u64) -> u64 {
    return tg_below(k);
}

// n - 1, n or n + 1.
fn sd_near(n: u64) -> u64 {
    let r = sd_r(8);
    if r < 3 && n > 0 {
        return n - 1;
    }
    if r < 6 {
        return n;
    }
    return n + 1;
}

// A mask or modulus for n elements: near n - 1 (for &) or n (for %).
fn sd_less(n: u64) -> u64 {
    let t = sd_near(n);
    if t > 0 {
        return t - 1;
    }
    return t;
}

// A bound for comparisons: an array size or range (or one off), small.
fn sd_bound() -> u64 {
    let r = sd_r(10);
    if r < 3 {
        return sd_near(sd_na);
    }
    if r < 4 {
        return sd_near(sd_nb);
    }
    if r < 5 {
        return sd_near(sd_nr);
    }
    if r < 6 {
        return sd_near(sd_gr);
    }
    if r < 7 {
        return sd_near(sd_rr);
    }
    return sd_r(20);
}

fn sd_lit() -> u64 {
    let r = sd_r(20);
    if r < 10 {
        sd_num(sd_r(10));
    } else if r < 16 {
        sd_num(sd_bound());
    } else if r < 17 {
        sd_num(9223372036854775808);
    } else if r < 18 {
        sd_num(18446744073709551615);
    } else if r < 19 {
        sd_num(4294967296);
    } else {
        sd_num(sd_r(256));
    }
    return 0;
}

// A variable: kind * 64 + index (0 parameter, 1 local, 2 loop counter).
fn sd_pick() -> u64 {
    let n = sd_np + sd_nv + sd_nwl;
    let r = sd_r(n);
    if r < sd_np {
        return r;
    }
    if r < sd_np + sd_nv {
        return 64 + r - sd_np;
    }
    return 128 + sd_wl[r - sd_np - sd_nv];
}

// The variable a condition last compared with a bound (indexes prefer
// it), or SD_NONE.
var sd_hot: u64;

// 1 when variable v is in scope.
fn sd_live(v: u64) -> u64 {
    if v < 128 {
        return 1;
    }
    let i = 0;
    while i < sd_nwl fuel SD_MAXW {
        if 128 + sd_wl[i] == v {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn sd_lhs(v: u64) -> u64 {
    let k = v >> 6;
    if k == 0 {
        sd_name(sd_pl, v & 63);
    } else if k == 1 {
        sd_name('v', v & 63);
    } else {
        sd_name('w', v & 63);
    }
    return 0;
}

// A read: the name in P and T, op(name) in R.
fn sd_read(v: u64) -> u64 {
    let m = sd_only(SD_P | SD_T);
    sd_lhs(v);
    sd_m = m & SD_R;
    sd_s(SX_OP);
    sd_lhs(v);
    sd_s(SX_RP);
    sd_m = m;
    return 0;
}

fn sd_ronly(t: u64) -> u64 {
    let m = sd_only(SD_R);
    sd_s(t);
    sd_m = m;
    return 0;
}

// An element read: a0 (u64, sd_na elements), b0 (u8, sd_nb), r0 (u64 at
// most sd_rr, sd_nr) by kind 0 1 2; g0 (at most sd_gr) for kind 3.
fn sd_elem(k: u64, d: u64) -> u64 {
    sd_ronly(SX_OP);
    if k == 3 {
        sd_c('g');
        sd_c('0');
    } else {
        if k == 0 {
            sd_c('a');
        } else if k == 1 {
            sd_c('b');
        } else {
            sd_c('r');
        }
        sd_c('0');
        sd_s(SX_LB);
        if k == 0 {
            sd_idx(sd_na, d);
        } else if k == 1 {
            sd_idx(sd_nb, d);
        } else {
            sd_idx(sd_nr, d);
        }
        sd_s(SX_RB);
    }
    sd_ronly(SX_RP);
    return 0;
}

// An index into an array of n elements.
fn sd_idx(n: u64, d: u64) -> u64 {
    let r = sd_r(20);
    if sd_hot != SD_NONE && sd_live(sd_hot) != 0 && sd_r(5) < 3 {
        sd_read(sd_hot);
    } else if r < 4 || d == 0 {
        sd_read(sd_pick());
    } else if r < 11 {
        sd_s(SX_LP);
        sd_read(sd_pick());
        if sd_r(2) == 0 {
            sd_s(SX_ADD + 5);
            sd_num(sd_less(n));
        } else {
            sd_s(SX_ADD + 4);
            sd_num(sd_near(n));
        }
        sd_s(SX_RP);
    } else if r < 13 {
        sd_s(SX_LP);
        sd_read(sd_pick());
        sd_s(SX_ADD + sd_r(2));
        if sd_r(2) == 0 {
            sd_read(sd_pick());
        } else {
            sd_num(1 + sd_r(2));
        }
        sd_s(SX_RP);
    } else if r < 14 {
        sd_s(SX_LP);
        sd_read(sd_pick());
        sd_s(SX_ADD + 9);
        sd_num(sd_r(64));
        sd_s(SX_RP);
    } else if r < 15 {
        sd_elem(1, d - 1);
    } else if r < 16 {
        sd_elem(2 + sd_r(2), d - 1);
    } else if r < 18 {
        sd_num(sd_less(n));
    } else {
        sd_expr(d - 1);
    }
    return 0;
}

// A pointer of the current function (m0, an arena block of f, or h's z0):
// its byte size (32 for z0, whose callers pass any of f's).
fn sd_ptr(arg: u64) -> u64 {
    let n = 1 + sd_nbk;
    if sd_pl == 'q' {
        n = 1 + sd_hz;
    }
    let k = sd_r(n);
    if k == 0 {
        // A bare array name is a pointer only as an argument.
        if arg != 0 && sd_r(2) == 0 {
            sd_s2(17);
        } else {
            sd_s2(0);
        }
        return sd_nm;
    }
    if sd_pl == 'q' {
        sd_s2(9);
        return sd_hk;
    }
    sd_name('m', k);
    return sd_bsz[k];
}

// h's pointer argument: a pointer, or (with @span) one plus an offset
// that leaves about sd_hk bytes (one off either way: a near miss).
fn sd_parg() -> u64 {
    if sd_feat & 1 == 0 || sd_r(3) != 0 {
        return sd_ptr(1);
    }
    let sz = sd_ptr(0);
    sd_s(SX_ADD);
    if sz > sd_hk {
        sd_num(sd_near(sz - sd_hk));
    } else {
        sd_num(sd_r(2));
    }
    return 0;
}

// The address of a raw access of w bytes: a pointer plus an offset.
fn sd_addr(w: u64, d: u64) -> u64 {
    let sz = sd_ptr(0);
    let r = sd_r(10);
    if r < 2 {
        return 0;
    }
    if r < 6 && w == 8 {
        sd_s2(8);
        sd_idx(sz / 8, d);
        sd_s(SX_RP);
        return 0;
    }
    sd_s(SX_ADD);
    if r < 8 {
        sd_s(SX_LP);
        sd_idx(sz, d);
        sd_s(SX_RP);
    } else if sz >= w {
        sd_num(sd_near(sz - w));
    } else {
        sd_num(0);
    }
    return 0;
}

// t (a load or store of w bytes) at an address R checks.
fn sd_rawat(t: u64, w: u64, d: u64) -> u64 {
    sd_s2(t);
    let m = sd_only(SD_R);
    sd_s2(7);
    sd_m = m;
    sd_addr(w, d);
    m = sd_only(SD_R);
    sd_s(SX_COMMA);
    sd_num(w);
    sd_s(SX_RP);
    sd_m = m;
    return 0;
}

fn sd_load(d: u64) -> u64 {
    if sd_r(3) == 0 {
        sd_rawat(4, 1, d);
    } else {
        sd_rawat(3, 8, d);
    }
    sd_s(SX_RP);
    return 0;
}

fn sd_rawstore() -> u64 {
    let sp = sd_open();
    if sd_r(3) == 0 {
        sd_rawat(6, 1, 2);
    } else {
        sd_rawat(5, 8, 2);
    }
    sd_s(SX_COMMA);
    sd_expr(2);
    sd_s2(11);
    sd_close(sp, 0);
    return 0;
}

fn sd_expr(d: u64) -> u64 {
    let r = sd_r(100);
    if d == 0 {
        if r < 60 {
            sd_read(sd_pick());
        } else {
            sd_lit();
        }
        return 0;
    }
    if r < 20 {
        sd_read(sd_pick());
    } else if r < 30 {
        sd_lit();
    } else if r < 50 {
        if sd_raw != 0 && sd_r(3) == 0 {
            sd_load(d - 1);
        } else {
            sd_elem(sd_r(4), d - 1);
        }
    } else if r < 62 {
        sd_s(SX_LP);
        sd_expr(d - 1);
        let k = sd_r(3);
        if k == 0 {
            sd_s(SX_ADD + 5);
            sd_num(sd_less(sd_bound()));
        } else if k == 1 {
            sd_s(SX_ADD + 4);
            sd_num(sd_bound());
        } else {
            sd_s(SX_ADD + 9);
            sd_num(sd_r(66));
        }
        sd_s(SX_RP);
    } else if r < 82 {
        sd_s(SX_LP);
        sd_expr(d - 1);
        // Half the time an operator that cannot trap (& | ^) or one whose
        // proof is easy (% >>).
        if sd_r(2) == 0 {
            let o = 4 + sd_r(5);
            if o == 8 {
                o = 9;
            }
            sd_s(SX_ADD + o);
        } else {
            sd_s(SX_ADD + sd_r(10));
        }
        sd_expr(d - 1);
        sd_s(SX_RP);
    } else if r < 90 {
        let k = sd_r(7);
        sd_s(SX_WADD + k);
        sd_expr(d - 1);
        if k != 6 {
            sd_s(SX_COMMA);
            if k == 4 || k == 5 {
                sd_num(sd_r(66));
            } else {
                sd_expr(d - 1);
            }
        }
        sd_s(SX_RP);
    } else if r < 96 && sd_inf != 0 {
        sd_s(SX_H);
        let i = 0;
        while i < sd_hn fuel 4 {
            if i > 0 {
                sd_s(SX_COMMA);
            }
            sd_expr(d - 1);
            i = i + 1;
        }
        if sd_hz != 0 {
            sd_s(SX_COMMA);
            sd_parg();
        }
        sd_s(SX_RP);
    } else {
        sd_read(sd_pick());
    }
    return 0;
}

fn sd_rel() -> u64 {
    sd_s(SX_LT + sd_r(6));
    return 0;
}

fn sd_cond(d: u64) -> u64 {
    let r = sd_r(100);
    if d > 0 && r < 14 {
        sd_cond(d - 1);
        sd_s(SX_AND);
        sd_cond(d - 1);
        return 0;
    }
    if d > 0 && r < 22 {
        sd_s(SX_LP);
        sd_cond(d - 1);
        sd_s(SX_OR);
        sd_cond(d - 1);
        sd_s(SX_RP);
        return 0;
    }
    if d > 0 && r < 28 {
        sd_s(SX_NOT);
        sd_cond(d - 1);
        sd_s(SX_RP);
        return 0;
    }
    if r < 70 {
        let v = sd_pick();
        sd_hot = v;
        if sd_r(5) == 0 {
            sd_num(sd_bound());
            sd_rel();
            sd_read(v);
        } else {
            sd_read(v);
            sd_rel();
            sd_num(sd_bound());
        }
        return 0;
    }
    if r < 85 {
        sd_read(sd_pick());
        sd_rel();
        sd_read(sd_pick());
        return 0;
    }
    sd_expr(1);
    sd_rel();
    sd_expr(1);
    return 0;
}

// The value stored to a @range(n) global: R asserts it first.
fn sd_rstore(n: u64, d: u64) -> u64 {
    let m = sd_only(SD_T | SD_R);
    sd_s(SX_CHK);
    sd_m = m;
    sd_expr(d);
    m = sd_only(SD_T | SD_R);
    sd_s(SX_COMMA);
    sd_num(n);
    sd_s(SX_RP);
    sd_m = m;
    return 0;
}

fn sd_block(d: u64, inl: u64) -> u64 {
    let n = 1 + sd_r(3);
    let i = 0;
    let w = sd_nwl;
    while i < n fuel 3 {
        sd_stmt(d, inl);
        i = i + 1;
    }
    sd_nwl = w;
    return 0;
}

// a0[i] = e; b0[i] = e; or r0[i] = e (kind 0 1 2).
fn sd_astore(k: u64) -> u64 {
    let sp = sd_open();
    let n = sd_na;
    if k == 0 {
        sd_c('a');
    } else if k == 1 {
        sd_c('b');
        n = sd_nb;
    } else {
        sd_c('r');
        n = sd_nr;
    }
    sd_c('0');
    sd_s(SX_LB);
    sd_idx(n, 2);
    sd_s(SX_RB);
    sd_s(SX_EQ);
    if k == 2 {
        sd_rstore(sd_rr, 2);
    } else {
        sd_expr(2);
    }
    sd_s(SX_SEMI);
    sd_close(sp, 0);
    return 0;
}

fn sd_assign(v: u64) -> u64 {
    let sp = sd_open();
    sd_lhs(v);
    sd_s(SX_EQ);
    sd_expr(2);
    sd_s(SX_SEMI);
    sd_close(sp, 0);
    return 0;
}

// A condition (or value) that a repair may turn into 0.
fn sd_cond0(d: u64) -> u64 {
    let sp = sd_open();
    sd_cond(d);
    sd_close(sp, 1);
    return 0;
}

fn sd_expr0(d: u64) -> u64 {
    let sp = sd_open();
    sd_expr(d);
    sd_close(sp, 1);
    return 0;
}

fn sd_stmt(d: u64, inl: u64) -> u64 {
    let r = sd_r(100);
    if d > 0 && r < 30 {
        sd_s(SX_IF);
        let sp = sd_open();
        if sd_r(2) == 0 {
            // A guard on an index: v < n (or one off, or <=), then more.
            let v = sd_pick();
            sd_hot = v;
            sd_read(v);
            sd_s(SX_LT + (sd_r(4) == 0));
            let k = sd_r(3);
            if k == 0 {
                sd_num(sd_near(sd_na));
            } else if k == 1 {
                sd_num(sd_near(sd_nb));
            } else {
                sd_num(sd_near(sd_nr));
            }
            if sd_r(4) == 0 {
                sd_s(SX_AND);
                sd_cond(1);
            }
        } else {
            sd_cond(2);
        }
        sd_close(sp, 1);
        sd_s(SX_OPEN);
        sd_block(d - 1, inl);
        if sd_r(3) == 0 {
            sd_s(SX_ELSE);
            sd_block(d - 1, inl);
        }
        sd_s(SX_CLOSE);
        return 0;
    }
    if r < 32 {
        sd_s(SX_IF);
        sd_cond0(2);
        sd_s(SX_OPEN);
        sd_s(SX_RET);
        sd_expr0(2);
        sd_s(SX_SEMI);
        sd_s(SX_CLOSE);
        return 0;
    }
    if d > 0 && r < 44 && sd_nwl < SD_MAXW {
        sd_loop(d);
        return 0;
    }
    if r < 58 {
        let v = sd_pick();
        if v >= 128 && sd_r(3) != 0 {
            v = sd_r(sd_np);
        }
        sd_assign(v);
        return 0;
    }
    if r < 70 {
        sd_astore(0);
        return 0;
    }
    if r < 76 {
        sd_astore(1);
        return 0;
    }
    if r < 82 && sd_feat & 2 != 0 && sd_r(2) == 0 {
        sd_capinc();
        return 0;
    }
    if r < 82 {
        let sp = sd_open();
        sd_c('g');
        sd_c('0');
        sd_s(SX_EQ);
        sd_rstore(sd_gr, 2);
        sd_s(SX_SEMI);
        sd_close(sp, 0);
        return 0;
    }
    if r < 87 {
        if sd_raw != 0 && sd_r(3) != 0 {
            sd_rawstore();
        } else {
            sd_astore(2);
        }
        return 0;
    }
    if inl != 0 && r < 91 {
        if sd_r(2) == 0 {
            sd_s(SX_BREAK);
        } else {
            sd_s(SX_CONT);
        }
        return 0;
    }
    sd_assign(sd_pick());
    return 0;
}

// g0 + 1 (T and R: checked against g0's capacity by sd_chk).
fn sd_gplus() -> u64 {
    let m = sd_only(SD_T | SD_R);
    sd_s(SX_CHK);
    sd_m = m;
    sd_c('g');
    sd_c('0');
    sd_s(SX_ADD);
    sd_num(1);
    m = sd_only(SD_T | SD_R);
    sd_s(SX_COMMA);
    sd_num(sd_gr);
    sd_s(SX_RP);
    sd_m = m;
    return 0;
}

// An insert into the @capacity counter g0, with the room check one off
// either way: if g0 < N { g0 = g0 + 1; } (or <=), or
// if g0 == N { return e; } g0 = g0 + 1; (or >=).
fn sd_capinc() -> u64 {
    let sp = sd_open();
    sd_s(SX_IF);
    sd_c('g');
    sd_c('0');
    let k = sd_r(2);
    if k == 0 {
        sd_s(SX_LT + sd_r(2));
    } else if sd_r(3) == 0 {
        sd_s(SX_LT + 3);
    } else {
        sd_s(SX_LT + 4);
    }
    sd_num(sd_near(sd_gr));
    sd_s(SX_OPEN);
    if k != 0 {
        sd_s(SX_RET);
        sd_expr(1);
        sd_s(SX_SEMI);
        sd_s(SX_CLOSE);
    }
    sd_c('g');
    sd_c('0');
    sd_s(SX_EQ);
    sd_gplus();
    sd_s(SX_SEMI);
    if k == 0 {
        sd_s(SX_CLOSE);
    }
    sd_close(sp, 0);
    return 0;
}

fn sd_inc(k: u64, s: u64) -> u64 {
    sd_name('w', k);
    sd_s(SX_EQ);
    sd_read(128 + k);
    sd_s(SX_ADD);
    sd_num(s);
    sd_s(SX_SEMI);
    return 0;
}

// let wK = start; while wK < B [&& c] fuel F { [inc] body [inc] }
fn sd_loop(d: u64) -> u64 {
    let k = sd_wn;
    sd_wn = sd_wn + 1;
    sd_s(SX_LET);
    sd_name('w', k);
    sd_s(SX_EQ);
    if sd_r(4) == 0 {
        sd_expr0(1);
    } else {
        sd_num(sd_r(3));
    }
    sd_s(SX_SEMI);
    sd_wl[sd_nwl] = k;
    sd_nwl = sd_nwl + 1;
    let b = sd_bound();
    if b > 40 {
        b = 40;
    }
    sd_s(SX_WHILE);
    sd_read(128 + k);
    let sp = sd_open();
    if sd_r(10) < 7 {
        sd_s(SX_LT + sd_r(2));
        if sd_r(5) == 0 {
            sd_read(sd_pick());
        } else {
            sd_num(b);
        }
    } else {
        sd_rel();
        sd_num(b);
    }
    if sd_r(5) == 0 {
        sd_s(SX_AND);
        sd_cond(1);
    }
    sd_close(sp, 2);
    sd_s(SX_FUEL);
    let f = sd_r(4);
    if f == 0 && b > 0 {
        sd_num(b - 1);
    } else if f == 1 {
        sd_num(b + 1);
    } else if f == 2 {
        sd_num(b + sd_r(30));
    } else {
        sd_num(b);
    }
    sd_s(SX_OPEN);
    let s = 1;
    if sd_r(8) == 0 {
        s = sd_r(3);
    }
    let first = sd_r(4) == 0;
    if first != 0 {
        sd_inc(k, s);
    }
    sd_block(d - 1, 1);
    if first == 0 {
        sd_inc(k, s);
    }
    sd_s(SX_CLOSE);
    return 0;
}

// @pre conjuncts for function j (0 h, 1 f) over np parameters.
fn sd_draw_pre(j: u64, np: u64) -> u64 {
    let n = sd_r(3);
    sd_cn[j] = n;
    let i = 0;
    while i < n fuel 2 {
        let c = j * 4 + i;
        sd_cp[c] = sd_r(np);
        let o = sd_r(10);
        if o < 4 {
            sd_co[c] = 0;
        } else if o < 7 {
            sd_co[c] = 1;
        } else {
            sd_co[c] = sd_r(6);
        }
        if np > 1 && sd_r(4) == 0 {
            sd_ck[c] = 1;
            sd_cv[c] = sd_r(np);
        } else {
            sd_ck[c] = 0;
            sd_cv[c] = sd_bound();
        }
        i = i + 1;
    }
    return 0;
}

// Function j's conjuncts over its names (a == 0) or main's arguments.
fn sd_pre_text(j: u64, a: u64) -> u64 {
    let i = 0;
    while i < sd_cn[j] fuel 2 {
        let c = j * 4 + i;
        if i > 0 {
            sd_s(SX_AND);
        }
        if a != 0 {
            sd_num(sd_args[sd_cp[c]]);
        } else {
            sd_name(sd_pl, sd_cp[c]);
        }
        sd_s(SX_LT + sd_co[c]);
        if sd_ck[c] == 0 {
            sd_num(sd_cv[c]);
        } else if a != 0 {
            sd_num(sd_args[sd_cv[c]]);
        } else {
            sd_name(sd_pl, sd_cv[c]);
        }
        i = i + 1;
    }
    return 0;
}

// fn h(q0, ...) (j 0) or fn f(p0, ...) (j 1): @pre in P, asserted in R.
fn sd_func(j: u64) -> u64 {
    sd_np = sd_hn;
    sd_pl = 'q';
    sd_inf = 0;
    let nv = 0;
    if j == 1 {
        sd_np = sd_fn;
        sd_pl = 'p';
        sd_inf = sd_hn != 0;
        nv = sd_r(3);
    }
    sd_nv = 0;
    sd_nwl = 0;
    sd_wn = 0;
    sd_hot = SD_NONE;
    sd_draw_pre(j, sd_np);
    if sd_cn[j] != 0 {
        let m = sd_only(SD_P);
        sd_s(SX_PRE);
        sd_pre_text(j, 0);
        sd_s(SX_RPS);
        sd_m = m;
    }
    if j == 0 && sd_hz != 0 && sd_feat & 1 != 0 {
        let m = sd_only(SD_P);
        sd_s2(18);
        sd_num(sd_hk);
        sd_s(SX_RPS);
        sd_m = m;
    }
    sd_s(SX_FN);
    if j == 0 {
        sd_c('h');
    } else {
        sd_c('f');
    }
    sd_s(SX_LP);
    let i = 0;
    while i < sd_np fuel 4 {
        if i > 0 {
            sd_s(SX_COMMA);
        }
        sd_name(sd_pl, i);
        sd_s(SX_U64);
        i = i + 1;
    }
    if j == 0 && sd_hz != 0 {
        sd_s2(13);
    }
    sd_s(SX_HEAD);
    if sd_cn[j] != 0 {
        let m = sd_only(SD_T | SD_R);
        sd_s(SX_IF);
        sd_s(SX_NOT);
        sd_pre_text(j, 0);
        sd_s(SX_RP);
        sd_s(SX_OPEN);
        sd_s(SX_TRAP);
        sd_s(SX_CLOSE);
        sd_m = m;
    }
    // Locals first, each from the parameters and the locals before it.
    while sd_nv < nv fuel 4 {
        sd_s(SX_LET);
        sd_name('v', sd_nv);
        sd_s(SX_EQ);
        sd_expr0(2);
        sd_s(SX_SEMI);
        sd_nv = sd_nv + 1;
    }
    // f's arena blocks m1.. (sd_alloc in R).
    let b = 1;
    while j == 1 && b <= sd_nbk fuel 3 {
        sd_s(SX_LET);
        sd_name('m', b);
        sd_s(SX_EQ);
        sd_s2(16);
        sd_num(b);
        sd_s(SX_LP);
        sd_s(SX_RP);
        sd_s(SX_SEMI);
        b = b + 1;
    }
    let n = sd_r(4);
    if j == 1 {
        n = 1 + sd_r(5);
    }
    i = 0;
    while i < n fuel 8 {
        sd_stmt(3, 0);
        i = i + 1;
    }
    sd_nwl = 0;
    sd_s(SX_RET);
    sd_expr0(2);
    sd_s(SX_SEMI);
    sd_s(SX_CLOSE);
    return 0;
}

// var c0: u64 (n 0) or [u64; n] / [u8; n], with @range(rng) in P.
fn sd_global(c: u64, rng: u64, n: u64, u8: u64) -> u64 {
    if rng != SD_NONE {
        let m = sd_only(SD_P);
        if c == 'g' && sd_feat & 2 != 0 {
            sd_s2(19);
            sd_num(rng);
            sd_s2(20);
        } else {
            sd_s(SX_RANGE);
            sd_num(rng);
            sd_s(SX_RPS);
        }
        sd_m = m;
    }
    sd_s(SX_VAR);
    sd_c(c);
    sd_c('0');
    if n == 0 {
        sd_s(SX_SU64);
        return 0;
    }
    if u8 != 0 {
        sd_s(SX_AU8);
    } else {
        sd_s(SX_AU64);
    }
    sd_num(n);
    sd_s(SX_AEND);
    return 0;
}

// An argument for f: an edge of the draw, small, or huge.
fn sd_arg() -> u64 {
    let r = sd_r(12);
    if r < 5 {
        return sd_near(sd_bound());
    }
    if r < 8 {
        return sd_r(8);
    }
    if r < 9 {
        return 18446744073709551615 - sd_r(2);
    }
    if r < 10 {
        return 9223372036854775808 - sd_r(2);
    }
    if r < 11 {
        return sd_r(1000);
    }
    return tg_rnd();
}

// c0[k] = v; (c0 = v; for k SD_NONE), a statement of main.
fn sd_mset(c: u64, k: u64, v: u64) -> u64 {
    sd_c(c);
    sd_c('0');
    if k != SD_NONE {
        sd_s(SX_LB);
        sd_num(k);
        sd_s(SX_RB);
    }
    sd_s(SX_EQ);
    sd_num(v);
    sd_s(SX_SEMI);
    return 0;
}

fn sd_main() -> u64 {
    sd_s(SX_MAIN);
    sd_pl = 'p';
    if sd_raw != 0 {
        let m = sd_only(SD_R);
        sd_s2(10);
        sd_num(sd_nm);
        sd_s2(11);
        sd_m = m;
    }
    let i = 0;
    while i < SD_IN fuel SD_IN {
        if sd_r(3) == 0 {
            sd_mset('g', SD_NONE, sd_r(sd_gr + 1));
        }
        if sd_r(3) == 0 {
            sd_mset('a', sd_r(sd_na), sd_arg());
        }
        if sd_r(3) == 0 {
            sd_mset('b', sd_r(sd_nb), sd_r(256));
        }
        if sd_r(3) == 0 {
            sd_mset('r', sd_r(sd_nr), sd_r(sd_rr + 1));
        }
        let k = 0;
        while k < sd_fn fuel 4 {
            sd_args[k] = sd_arg();
            k = k + 1;
        }
        if sd_cn[1] != 0 {
            sd_s(SX_IF);
            sd_pre_text(1, 1);
            sd_s(SX_OPEN);
        }
        sd_s(SX_OUT);
        sd_s(SX_F);
        k = 0;
        while k < sd_fn fuel 4 {
            if k > 0 {
                sd_s(SX_COMMA);
            }
            sd_num(sd_args[k]);
            k = k + 1;
        }
        sd_s(SX_RP);
        sd_s(SX_RP);
        sd_s(SX_SEMI);
        if sd_cn[1] != 0 {
            sd_s(SX_CLOSE);
        }
        i = i + 1;
    }
    sd_s(SX_MAINEND);
    return 0;
}

// Draw program seed into the three buffers.
fn sd_gen(seed: u64) -> u64 {
    tg_rs = wmul(seed, 0x2545f4914f6cdd1d) ^ 0x50a7d;
    sd_n[0] = 0;
    sd_n[1] = 0;
    sd_n[2] = 0;
    sd_ns = 0;
    sd_line = 0;
    sd_m = SD_ALL;
    sd_na = 1 + sd_r(16);
    sd_nb = 1 + sd_r(16);
    sd_nr = 1 + sd_r(16);
    sd_gr = sd_r(20);
    sd_rr = sd_r(20);
    if sd_r(4) == 0 {
        sd_na = 1 << sd_r(5);
    }
    sd_z(bufaddr(sd_pre0));
    sd_m = SD_T | SD_R;
    sd_z(bufaddr(sd_pre1));
    sd_m = SD_ALL;
    sd_global('a', SD_NONE, sd_na, 0);
    sd_global('b', SD_NONE, sd_nb, 1);
    sd_global('g', sd_gr, 0, 0);
    sd_global('r', sd_rr, sd_nr, 0);
    sd_raw = sd_r(2);
    if sd_feat & 1 != 0 {
        sd_raw = 1;
    }
    sd_nm = 8 + sd_r(64);
    sd_hz = 0;
    sd_nbk = 0;
    if sd_raw != 0 {
        sd_s2(12);
        sd_num(sd_nm);
        sd_s(SX_AEND);
        sd_m = SD_R;
        sd_z(bufaddr(sd_pre2));
        sd_m = SD_ALL;
        // blk1..blk3: arena blocks from a @trusted helper (an arena_alloc
        // in checked code is an unproven trap site; the helper's return
        // carries its region).
        let k = 1;
        while k < 4 fuel 3 {
            sd_bsz[k] = 8 + sd_r(64);
            sd_s2(14);
            sd_num(k);
            sd_s2(15);
            let m = sd_only(SD_P | SD_T);
            sd_s2(1);
            sd_m = SD_R;
            sd_s2(2);
            sd_m = m;
            sd_num(sd_bsz[k]);
            sd_s(SX_RP);
            sd_s(SX_SEMI);
            sd_s(SX_CLOSE);
            k = k + 1;
        }
    }
    sd_hn = sd_r(3);
    if sd_raw != 0 && sd_hn != 0 {
        sd_hz = sd_r(2);
    }
    if sd_feat & 1 != 0 {
        sd_hn = 1 + sd_r(2);
        sd_hz = 1;
    }
    sd_hk = 32;
    if sd_feat & 1 != 0 {
        sd_hk = 8 + sd_r(64);
    }
    sd_fn = 1 + sd_r(3);
    sd_cn[0] = 0;
    if sd_hn != 0 {
        sd_func(0);
    }
    if sd_raw != 0 {
        sd_nbk = sd_r(3);
    }
    sd_func(1);
    sd_main();
    sd_m = SD_T | SD_R;
    sd_s(SX_LEGACY);
    sd_m = SD_ALL;
    return 0;
}

// ---- the driver ----
var sd_words: [u8; 256] = "programs |accepted |rejected |R traps |T differs from R, status |unsound: R traps where the checker accepted P, status |P differs from R, status |did not build, status |R status |no error line |rejected by error |seed |fail |repairs |with feature |";
var sd_ws: [u64; 16];
var sd_we: [u64; 16];
var sd_rej: [u64; 128];
var sd_fails: u64;
var sd_acc: u64;
var sd_traps: u64;
var sd_path: [u64; 8];
var sd_names: [u8; 64] = "sp.tl\0st.tl\0sr.tl\0sp.out\0st.out\0sr.out\0s.err\0";

fn sd_word(k: u64) -> u64 {
    let i = sd_ws[k];
    while i < sd_we[k] fuel 256 {
        put(sd_words[i]);
        i = i + 1;
    }
    return 0;
}

fn sd_cut() -> u64 {
    let k = 0;
    let s = 0;
    let i = 0;
    while i < 256 && k < 16 fuel 256 {
        if sd_words[i] == '|' {
            sd_ws[k] = s;
            sd_we[k] = i;
            k = k + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn sd_paths() -> u64 {
    let k = 0;
    let i = 0;
    while k < 7 fuel 7 {
        let n = 0;
        while sd_names[i] != 0 fuel 64 {
            tf_buf[n] = sd_names[i];
            n = n + 1;
            i = i + 1;
        }
        sd_path[k] = tf_path(n);
        i = i + 1;
        k = k + 1;
    }
    return 0;
}

// Build text k into tf_bin[k]: the compiler's exit status.
fn sd_build(tlc: u64, k: u64) -> u64 {
    if sys_write_file(sd_path[k], bufaddr(sd_b) + k * SD_CAP, sd_n[k]) != 0 {
        exit(4);
    }
    let av = tf_av2(tlc, bufaddr(tf_build0));
    return tf_spawn(av, sd_path[k], tf_bin[k], sd_path[6], 120);
}

// Run tf_bin[k]: its status, its output in sd_path[3 + k].
fn sd_exec(k: u64) -> u64 {
    let av = tf_av2(tf_bin[k], 0);
    return tf_spawn(av, tf_null, sd_path[3 + k], sd_path[6], 20);
}

fn sd_same_out(a: u64, b: u64) -> u64 {
    let na = sys_read_file(sd_path[3 + a], tf_got, TF_CAP);
    let nb = sys_read_file(sd_path[3 + b], tf_ref, TF_CAP);
    return tf_same(tf_got, na, tf_ref, nb);
}

// tl0c's error number N from "tl0c: error N line L" on stderr, or SD_NONE.
fn sd_errno() -> u64 {
    let n = sys_read_file(sd_path[6], tf_got, TF_CAP);
    if n < 13 || n > TF_CAP || load8(tf_got) != 't' || load8(tf_got + 6) != 'e' || load8(tf_got + 11) != ' ' {
        return SD_NONE;
    }
    let v = 0;
    let i = 12;
    while i < n && load8(tf_got + i) >= '0' && load8(tf_got + i) <= '9' fuel 20 {
        v = v * 10 + load8(tf_got + i) - '0';
        i = i + 1;
    }
    if i == 12 {
        return SD_NONE;
    }
    // " line L"
    sd_eline = 0;
    i = i + 6;
    while i < n && load8(tf_got + i) >= '0' && load8(tf_got + i) <= '9' fuel 20 {
        sd_eline = sd_eline * 10 + load8(tf_got + i) - '0';
        i = i + 1;
    }
    return v;
}

var sd_eline: u64;
var sd_reps: u64;

// Keep the three texts as DIR/sound-SEED-{p,t,r}.tl and say why.
fn sd_keep(seed: u64, why: u64, v: u64) -> u64 {
    sd_fails = sd_fails + 1;
    sd_word(12);
    sd_word(11);
    put_num(seed);
    put(' ');
    sd_word(why);
    put_num(v);
    put(10);
    let k = 0;
    while k < 3 fuel 3 {
        tf_buf[0] = 's';
        tf_buf[1] = 'o';
        tf_buf[2] = 'u';
        tf_buf[3] = 'n';
        tf_buf[4] = 'd';
        tf_buf[5] = '-';
        let n = 6;
        let p = 1;
        while seed / p >= 10 fuel 19 {
            p = p * 10;
        }
        while p > 0 fuel 20 {
            tf_buf[n] = '0' + seed / p % 10;
            n = n + 1;
            p = p / 10;
        }
        tf_buf[n] = '-';
        tf_buf[n + 1] = sd_names[1 + 6 * k];
        tf_buf[n + 2] = '.';
        tf_buf[n + 3] = 't';
        tf_buf[n + 4] = 'l';
        sys_write_file(tf_path(n + 5), bufaddr(sd_b) + k * SD_CAP, sd_n[k]);
        k = k + 1;
    }
    flush();
    return 0;
}

// One program: 0 rejected, 1 accepted, 2 failed.
fn sd_one(seed: u64, tlc: u64) -> u64 {
    sd_gen(seed);
    // The checker first: patch each rejected line (in all three texts)
    // until P builds or no span is left on the line.
    let e = SD_NONE;
    let sp = sd_build(tlc, 0);
    let rep = 0;
    while sp == 1 && rep < SD_REP fuel SD_REP {
        e = sd_errno();
        if e == SD_NONE {
            sd_keep(seed, 9, 0);
            return 2;
        }
        if sd_patch(sd_eline) == 0 {
            break;
        }
        rep = rep + 1;
        sp = sd_build(tlc, 0);
    }
    if sp == 1 {
        e = sd_errno();
    }
    sd_reps = sd_reps + rep;
    let st = sd_build(tlc, 1);
    if st != 0 {
        sd_keep(seed, 7, st);
        return 2;
    }
    st = sd_build(tlc, 2);
    if st != 0 {
        sd_keep(seed, 7, st);
        return 2;
    }
    let sr = sd_exec(2);
    if sr != 0 && sr != 132 {
        sd_keep(seed, 8, sr);
        return 2;
    }
    if sr == 132 {
        sd_traps = sd_traps + 1;
    }
    let s1 = sd_exec(1);
    // T's raw accesses are unchecked: a raw program R stops is not compared.
    if (sd_raw == 0 || sr == 0) && (s1 != sr || sd_same_out(1, 2) == 0) {
        sd_keep(seed, 4, s1);
        return 2;
    }
    if sp == 1 {
        if e == SD_NONE {
            sd_keep(seed, 9, 0);
            return 2;
        }
        sd_rej[e & 127] = sd_rej[e & 127] + 1;
        return 0;
    }
    if sp != 0 {
        sd_keep(seed, 7, sp);
        return 2;
    }
    if sr != 0 {
        sd_keep(seed, 5, sr);
        return 2;
    }
    let s0 = sd_exec(0);
    if s0 != sr || sd_same_out(0, 2) == 0 {
        sd_keep(seed, 6, s0);
        return 2;
    }
    if sd_feat_used() != 0 {
        sd_fhit = sd_fhit + 1;
    }
    return 1;
}

// Accepted programs that use a FEAT feature: a call of h with @span on
// it (P holds "h(" past h's own "fn h("), or a g0 insert.
var sd_fhit: u64;
var sd_pat: [u8; 16] = "h(|g0 = g0 + 1|";
fn sd_count(a: u64, n: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < sd_n[0] fuel SD_CAP {
        let k = 0;
        while k < n && i + k < sd_n[0] && sd_b[i + k] == sd_pat[a + k] fuel 16 {
            k = k + 1;
        }
        if k == n {
            c = c + 1;
        }
        i = i + 1;
    }
    return c;
}
fn sd_feat_used() -> u64 {
    if sd_feat & 1 != 0 && sd_hz != 0 && sd_count(0, 2) > 1 {
        return 1;
    }
    return sd_feat & 2 != 0 && sd_count(3, 11) != 0;
}

fn sd_run() -> u64 {
    tf_dir = sys_argv(2);
    tf_dn = sys_n;
    let seed = tf_num(sys_argv(3));
    let n = tf_num(sys_argv(4));
    let tlc = sys_argv(5);
    sd_feat = 0;
    if argc() > 6 {
        sd_feat = tf_num(sys_argv(6));
    }
    tf_paths();
    sd_init();
    sd_cut();
    sd_paths();
    let rej = 0;
    let i = 0;
    while i < n fuel 100000000 {
        let r = sd_one(seed + i, tlc);
        if r == 1 {
            sd_acc = sd_acc + 1;
        } else if r == 0 {
            rej = rej + 1;
        }
        i = i + 1;
    }
    sd_word(0);
    put_num(n);
    put(' ');
    sd_word(1);
    put_num(sd_acc);
    put(' ');
    sd_word(2);
    put_num(rej);
    put(' ');
    sd_word(3);
    put_num(sd_traps);
    put(' ');
    sd_word(13);
    put_num(sd_reps);
    put(' ');
    if sd_feat != 0 {
        sd_word(14);
        put_num(sd_fhit);
        put(' ');
    }
    sd_word(12);
    put_num(sd_fails);
    put(10);
    sd_word(10);
    let e = 0;
    while e < 128 fuel 128 {
        if sd_rej[e] != 0 {
            put(' ');
            put_num(e);
            put(':');
            put_num(sd_rej[e]);
        }
        e = e + 1;
    }
    put(10);
    flush();
    return sd_fails != 0;
}

fn sd_print() -> u64 {
    sd_init();
    sd_feat = 0;
    if argc() > 4 {
        sd_feat = tf_num(sys_argv(4));
    }
    sd_gen(tf_num(sys_argv(2)));
    let k = tf_num(sys_argv(3)) % 3;
    let i = 0;
    while i < sd_n[k] fuel SD_CAP {
        put(sd_b[k * SD_CAP + i]);
        i = i + 1;
    }
    flush();
    return 0;
}
@legacy;
