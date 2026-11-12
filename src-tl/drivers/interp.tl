// Differential driver for src-tl/interp.tl (built from rt.tl u256.tl num.tl
// lex.tl parse.tl interp.tl drivers/interp.tl). stdin is a .tl program, one
// 0 byte, then whitespace-separated commands:
//
//   o K a0.0 a0.1 a0.2 a0.3 a1.0 ...   run op K on its arguments, each a
//                                      U256 as 4 decimal limbs, low first
//   d                                  dump the state
//   g SEED N                           generate and run N random ops
//   r                                  reset the state to empty
//
// g is the DST generator in tl0: SplitMix64 from SEED picks each op and its
// arguments (addresses from a six-address pool that favours its first three,
// so aliasing is common; amounts from edge values and existing cells) and
// prints the op as an o command line before its outcome line, so the
// differential test replays exactly what ran.
//
// Per o it prints "<outcome> <name> <cells> <hash> <invariant>": the
// outcome "ok -", "revert NAME" or "fault overflow|underflow", the number of
// nonzero cells, st_hash() and the first failing invariant or "-". Per d it
// prints "cell <var> <k0 limbs> <k1 limbs> <value limbs>" per nonzero cell,
// in table order, then "end". A program that does not parse prints
// "error <kind> <line>" and exits 1, as drivers/parse.tl does.

var ip: u64;
var total_len: u64;

fn skip_ws() -> u64 {
    while ip < total_len && (src[ip] == ' ' || src[ip] == '\n' || src[ip] == '\t' || src[ip] == '\r') fuel MAX_SRC {
        ip = ip + 1;
    }
    return 0;
}

fn get_num() -> u64 {
    skip_ws();
    let v = 0;
    while ip < total_len && src[ip] >= '0' && src[ip] <= '9' fuel 21 {
        v = v * 10 + (src[ip] - '0');
        ip = ip + 1;
    }
    return v;
}

fn put_str4(a: u64, b: u64, c: u64, d: u64) -> u64 {
    put(a);
    put(b);
    put(c);
    return put(d);
}

fn put_limbs(a: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        sp();
        put_num(limb[a * 4 + j]);
        j = j + 1;
    }
    return 0;
}

fn put_ent_limbs(e: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        sp();
        put_num(load64(e + j * 8));
        j = j + 1;
    }
    return 0;
}

fn cmd_op() -> u64 {
    let op = get_num();
    if op >= n_ops {
        flush();
        exit(5);
    }
    let p = 0;
    while p < op_np[op] fuel MAX_PARAMS {
        let j = 0;
        while j < 4 fuel 4 {
            limb[(IS_ARG + p) * 4 + j] = get_num();
            j = j + 1;
        }
        // Address arguments must fit in 160 bits.
        if pa_ty[op_p0[op] + p] == 0 && (limb[(IS_ARG + p) * 4 + 3] != 0 || limb[(IS_ARG + p) * 4 + 2] > 4294967295) {
            flush();
            exit(6);
        }
        p = p + 1;
    }
    return run_op(op);
}

// Run op on the arguments in IS_ARG.. and print its outcome line.
fn run_op(op: u64) -> u64 {
    let r = interp_call(op);
    if r == STOP_NONE {
        put('o');
        put('k');
        sp();
        put('-');
    } else if r == STOP_REVERT {
        put_str4('r', 'e', 'v', 'e');
        put('r');
        put('t');
        sp();
        put_src(stop_s, stop_e);
    } else {
        put_str4('f', 'a', 'u', 'l');
        put('t');
        sp();
        if r == STOP_OVERFLOW {
            put_str4('o', 'v', 'e', 'r');
        } else {
            put_str4('u', 'n', 'd', 'e');
            put('r');
        }
        put_str4('f', 'l', 'o', 'w');
    }
    sp();
    put_num(st_count());
    sp();
    put_num(st_hash());
    sp();
    let inv = check_invariants();
    if inv == NIL {
        put('-');
    } else {
        put_src(inv_s[inv], inv_e[inv]);
    }
    return put('\n');
}

fn cmd_dump() -> u64 {
    let i = 0;
    while i < tab_cap fuel MAX_TAB {
        let e = ent(i);
        if load64(e) != 0 && (load64(e + 80) | load64(e + 88) | load64(e + 96) | load64(e + 104)) != 0 {
            put_str4('c', 'e', 'l', 'l');
            sp();
            put_num(load64(e + 8));
            put_ent_limbs(e + 16);
            put_ent_limbs(e + 48);
            put_ent_limbs(e + 80);
            put('\n');
        }
        i = i + 1;
    }
    put('e');
    put('n');
    put('d');
    return put('\n');
}

// ---- the generator ----

const G_POOL = 65570;
const G_ONE = 65576;
const G_X = 65577;

var rng: u64;

// SplitMix64, as tests/common's Rng.
fn rnext() -> u64 {
    rng = wadd(rng, 0x9e3779b97f4a7c15);
    let z = rng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

// Uniform in 0..n.
fn below(n: u64) -> u64 {
    mul64(rnext(), n);
    return m_hi;
}

fn gen_init() -> u64 {
    u_set(G_POOL, 0, 0, 0, 0);
    u_set(G_POOL + 1, 1, 0, 0, 0);
    u_set(G_POOL + 2, 2, 0, 0, 0);
    u_set(G_POOL + 3, 3, 0, 0, 0);
    u_set(G_POOL + 4, 1, 0, 549453824, 0);
    u_set(G_POOL + 5, U64_MAX, U64_MAX, M32, 0);
    u_set(G_ONE, 1, 0, 0, 0);
    return 0;
}

// An amount into slot d: edge values, existing cells and their neighbours,
// random words.
fn ir_interesting(d: u64) -> u64 {
    let v = below(n_states);
    let k0 = G_POOL + below(6);
    let k1 = G_POOL + below(6);
    st_get(G_X, v, k0, k1);
    let c = below(16);
    if c < 2 {
        u_zero(d);
    } else if c == 2 {
        u_copy(d, G_ONE);
    } else if c == 3 {
        u_set(d, rnext() & 65535, 0, 0, 0);
    } else if c == 4 {
        u_set(d, U64_MAX, U64_MAX, U64_MAX, U64_MAX);
    } else if c == 5 {
        u_set(d, U64_MAX, U64_MAX, 0, 0);
    } else if c == 6 {
        u_set(d, 0, 0, 1, 0);
    } else if c == 7 {
        u_set(d, U64_MAX - 1, U64_MAX, U64_MAX, U64_MAX);
    } else if c <= 10 {
        u_copy(d, G_X);
    } else if c == 11 {
        u_add(d, G_X, G_ONE);
    } else if c == 12 {
        u_sub(d, G_X, G_ONE);
    } else if c == 13 {
        let a = rnext();
        let b = rnext();
        let e = rnext();
        u_set(d, a, b, e, rnext());
    } else if c == 14 {
        let a = rnext();
        u_set(d, a, rnext(), 0, 0);
    } else {
        u_set(d, rnext(), 0, 0, 0);
    }
    return 0;
}

fn cmd_gen() -> u64 {
    rng = get_num();
    let n = get_num();
    gen_init();
    let i = 0;
    while i < n fuel 1000000000 {
        let op = below(n_ops);
        put('o');
        sp();
        put_num(op);
        let p = 0;
        while p < op_np[op] fuel MAX_PARAMS {
            if pa_ty[op_p0[op] + p] == 0 {
                if rnext() >> 63 == 1 {
                    u_copy(IS_ARG + p, G_POOL + below(3));
                } else {
                    u_copy(IS_ARG + p, G_POOL + below(6));
                }
            } else {
                ir_interesting(IS_ARG + p);
            }
            put_limbs(IS_ARG + p);
            p = p + 1;
        }
        put('\n');
        run_op(op);
        i = i + 1;
    }
    return 0;
}

// The commands after the program: src[0..len] holds the program, a 0 byte
// and the commands (main reads them all from stdin; tlc run loads the
// program from a file and appends stdin).
fn ir_go() -> u64 {
    total_len = len;
    let z = 0;
    while z < total_len && src[z] != 0 fuel MAX_SRC {
        z = z + 1;
    }
    len = z;
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    len = total_len;
    interp_init();
    ip = z + 1;
    while 1 fuel MAX_SRC {
        skip_ws();
        if ip >= total_len {
            break;
        }
        let c = src[ip];
        ip = ip + 1;
        if c == 'o' {
            cmd_op();
        } else if c == 'd' {
            cmd_dump();
        } else if c == 'r' {
            interp_reset();
        } else if c == 'g' {
            cmd_gen();
        } else {
            flush();
            exit(4);
        }
    }
    flush();
    return 0;
}
