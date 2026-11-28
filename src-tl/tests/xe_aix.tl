// xe_aix's checks (src-tl/xe/xe_aix.tl), against a model: addresses
// inserted one at a time and in batches get indexes 0, 1, ... in order and
// keep them; every inserted address is found with its index, every other
// one is not; batched lookups equal single ones; a full index refuses new
// addresses and still finds old ones; a forked reader that attached finds
// every address with no page fault in its steady-state blocks. A third of
// the addresses share bytes 0..12 and another third bytes 8..20 (ground
// addresses): the keyed home keeps their probes short.
//
//   xe_aix [seed]
// Prints one summary line; exit 0 iff no mismatch.

const XT_N = 30000;               // addresses in the model
const XT_IN = 20000;              // inserted one at a time; then 8,000 in batches
const XT_BIN = 28000;             // inserted in all; 28,000 .. 30,000 never
const XT_CAP = 65536;
const XT_AB = 600000;             // XT_N * 20

var xt_rng: u64;
var xt_bad: u64;
var xt_arg: [u8; 64];
var xt_out: [u8; 2048];           // XAI_BO

@trusted("the argv intrinsic: at most 60 bytes of argument i into the 64-byte xt_arg; its length") fn xt_argv(i: u64) -> u64 {
    return argv(i, xt_arg, 0, 60);
}

fn xt_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = xt_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 60 fuel 60 {
        let c = xt_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

@total fn xt_next() -> u64 {
    xt_rng = wadd(xt_rng, 0x9e3779b97f4a7c15);
    return xai_mix(xt_rng);
}

var xt_words: [u8; 128] = "xe_aix test accounts=| probes_x100=| child_bad=| child_faults=| ok=| FAIL |";

@total fn xt_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 128 && w < k fuel 128 {
        if xt_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 128 && xt_words[i] != '|' fuel 128 {
        put(xt_words[i]);
        i = i + 1;
    }
    return 0;
}

@total fn xt_fail(what: u64, a: u64, b: u64) -> u64 {
    if xt_bad < 10 {
        xt_word(5); put_num(what); put(' '); put_num(a); put(' '); put_num(b); put(10);
    }
    xt_bad = wadd(xt_bad, 1);
    return 0;
}

@trusted("raw syscall: wait4(pid, &st, 0, NULL) with its own 8-byte status word; the child's exit code (st >> 8 & 255), 255 when the wait fails") fn xt_wait(pid: u64) -> u64 {
    let st = rt_alloc(8);
    store64(st, 0);
    let r = syscall6(61, pid, st, 0, 0, 0, 0);
    if r != pid {
        return 255;
    }
    return (load64(st) >> 8) & 255;
}

// Address u of the model.
@span(as, XT_AB) @pre(u < XT_N) fn xt_ap(as: u64, u: u64) -> u64 {
    return as + 20 * u;
}

// The model's addresses: random, then a third sharing bytes 0..12, then a
// third sharing bytes 8..20 (each distinct in the bytes left).
@span(as, XT_AB) fn xt_fill(as: u64) -> u64 {
    let c0 = xt_next();
    let c1 = xt_next();
    let c2 = xt_next();
    let u = 0;
    while u < XT_N fuel XT_N {
        let p = as + 20 * u;
        if u % 3 == 0 {
            store64(p, xt_next());
            store64(p + 8, xt_next());
            store64(p + 12, xt_next());
        } else if u % 3 == 1 {
            store64(p, c0);
            store64(p + 8, c1);
            store64(p + 12, wadd(c1 >> 32, u << 32));
        } else {
            store64(p, wadd(c2, u));
            store64(p + 8, c1);
            store64(p + 12, c0);
        }
        u = u + 1;
    }
    return 0;
}

// The index the model gives address u: its insertion order (u for all).
// Check every address: inserted ones (u < upto) found as u, others absent.
@span(as, XT_AB) @pre(upto <= XT_N) fn xt_check_all(as: u64, upto: u64, tag: u64) -> u64 {
    let u = 0;
    let bad = 0;
    while u < XT_N fuel XT_N {
        let k = xai_find(as + 20 * u);
        let want = XAI_NONE;
        if u < upto {
            want = u;
        }
        if k != want {
            if tag != 0 {
                xt_fail(tag, u, k);
            }
            bad = wadd(bad, 1);
        }
        u = u + 1;
    }
    return bad;
}

fn main() -> u64 {
    xt_rng = xt_num(1, 1);
    if xai_plan(XT_CAP) != 0 {
        xt_fail(1, 0, 0);
    }
    if xai_plan(XT_CAP) == 0 {
        xt_fail(1, 1, 0);
    }
    if xm_open(XO_POP) != 0 {
        xt_fail(2, 0, 0);
    }
    if xai_init(XT_CAP, 7) == 0 {
        xt_fail(3, 0, 0);
    }
    if xai_init(XT_BIN, xt_next()) != 0 {
        xt_fail(3, 1, 0);
    }
    let as = xo_map(XT_AB, XO_PRIV | XO_POP);
    xt_fill(as);
    // one at a time, twice each: the second insert returns the same index
    xai_probes = 0;
    let u = 0;
    while u < XT_IN fuel XT_IN {
        let k = xai_insert(as + 20 * u);
        if k != u {
            xt_fail(4, u, k);
        }
        if xai_insert(as + 20 * u) != u {
            xt_fail(5, u, 0);
        }
        u = u + 1;
    }
    let pr = xai_probes;
    // two inserts per address at load <= 0.31 here: linear probing averages
    // well under one extra cell each; a hash the ground thirds defeat
    // (one that ignores some of the address's bytes) goes far past it
    if pr > 2 * XT_IN {
        xt_fail(15, pr, 0);
    }
    xt_check_all(as, XT_IN, 6);
    // batches: 8,000 more inserted, then every address looked up in batches
    let b = XT_IN;
    while b < XT_BIN fuel XT_BIN {
        let n = XT_BIN - b;
        if n > XAI_B {
            n = XAI_B;
        }
        if b + XAI_B <= XT_N {
            if xai_insert_many(as + 20 * b, n, bufaddr(xt_out)) != 0 {
                xt_fail(7, b, 0);
            }
            let j = 0;
            while j < n fuel XAI_B {
                if load64(bufaddr(xt_out) + 8 * j) != b + j {
                    xt_fail(8, b + j, load64(bufaddr(xt_out) + 8 * j));
                }
                j = j + 1;
            }
        }
        b = b + XAI_B;
    }
    // 117 whole batches (29,952 addresses; check_all covers the rest)
    let q = 0;
    while q < 117 fuel 117 {
        let bq = q * XAI_B;
        if bq + XAI_B <= XT_N {
            xai_find_many(as + 20 * bq, XAI_B, bufaddr(xt_out));
            let j = 0;
            while j < XAI_B fuel XAI_B {
                let want = XAI_NONE;
                if bq + j < XT_BIN {
                    want = bq + j;
                }
                if load64(bufaddr(xt_out) + 8 * j) != want {
                    xt_fail(9, bq + j, load64(bufaddr(xt_out) + 8 * j));
                }
                j = j + 1;
            }
        }
        q = q + 1;
    }
    // full: a new address is refused, old ones still found
    if xai_count() != XT_BIN {
        xt_fail(10, xai_count(), 0);
    }
    if xai_insert(as + 20 * (XT_N - 1)) != XAI_NONE {
        xt_fail(11, 0, 0);
    }
    if xai_insert(as + 20 * 5) != 5 {
        xt_fail(12, 0, 0);
    }
    xt_check_all(as, XT_BIN, 13);
    flush();
    // a forked reader that attached: every address, no steady-state fault
    let cb = 255;
    let cf = 255;
    let pid = xo_fork();
    if pid == 0 {
        xm_attach(1 << XM_R_AIX);
        xm_fault_warm(1);
        let bad = 0;
        let r = 0;
        while r < 4 fuel 4 {
            xm_fault_begin();
            bad = wadd(bad, xt_check_all(as, XT_BIN, 0));
            xm_fault_end();
            r = r + 1;
        }
        let code = 0;
        if bad != 0 {
            code = 1;
        }
        if xm_fault_bad() != 0 {
            code = code | 2;
        }
        xo_exit(code);
    }
    if pid < 18446744073709547520 {
        cb = xt_wait(pid);
    }
    if cb != 0 {
        xt_fail(14, cb, 0);
    }
    xt_word(0); put_num(xai_count());
    xt_word(1); put_num(wmul(pr, 100) / XT_IN);
    xt_word(2); put_num(cb);
    xt_word(4);
    if xt_bad == 0 {
        put('1');
    } else {
        put('0');
    }
    put(10);
    flush();
    if xt_bad != 0 {
        return 1;
    }
    return 0;
}
