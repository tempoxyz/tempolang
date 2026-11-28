// tl0c/cost.tl: static instruction budgets (docs/ARCHITECTURE.md, "Static
// instruction budgets"):
//
//     @insns(N)            the function's code, callees included, runs at
//                          most N x86-64 instructions on its longest path
//                          (136 when the bound is above N; 137 when it
//                          has none: a loop with only its fuel, recursion
//                          or a call through a pointer on the way)
//     @cost(N, "reason")   a call to this function counts N instructions,
//                          taken on trust like @trusted (its body is not
//                          walked for its callers' bounds); the scorecard
//                          counts them (cost_assumed, a ratchet)
//
// The bound follows the code gen.tl emitted. gen records events as it
// compiles each function's second pass (ic_ev: an if's arms, a loop's
// body, a call of a function), each at its code position; the code between
// two events is straight-line, and ic_dec decodes it into instructions and
// their classes (tl0c/target_zen4.tl). A function's bound is then:
// straight-line code its instruction count; an if the larger of its arms;
// a loop its body times its trip bound (safety.tl's proven iteration bound
// of the loop's condition, sf_iters; a loop with only its fuel has none: a
// fuel is a safety stop, not a cost); a call the callee's bound (its
// @cost if it has one). Inlined calls are in the caller's code, with their
// loops and ifs, so they count as compiled. A cycle estimate goes beside it:
// each instruction's issue cost on the machine (tz_cost), @cost callees at
// TZ_CPI_CC a cycle each.
//
// tlc check0 prints one line per @insns function,
//     insns <fn> line L ins N budget B cycles C top <a> N, <b> N, <c> N
// (ins inf and "unbounded <why>" when there is no bound), and a summary
// "insns budgets N over M unbounded K cost_assumed A" in a program with
// @insns or @cost; build0 prints the line of a failing budget to stderr
// after its error. tlc build0 insns prints every function's bound.

const IC_CAP = 4194304;          // events in a program
const IC_D = 4096;               // nested ifs and loops in one function's code
const IC_DFS = 8519680;          // the bound walk's steps (events + 2 x functions)
const IC_TOP = 64;               // contributors kept for a report
const IC_IF = 1;                 // an if's condition is compiled; its first arm starts
const IC_ARM = 2;                // the next arm starts
const IC_FI = 3;                 // the if ends
const IC_LOOP = 4;               // a loop's body starts (runs trip times)
const IC_LOOPC = 5;              // a ct_ loop's condition starts (runs trip + 1 times)
const IC_POOL = 6;               // the loop ends
const IC_CALL = 7;               // a call of function symbol arg
const IC_INL = 8;                // an inlined body of function symbol arg starts
const IC_LNI = 9;                // it ends
const IC_WCALL2 = 1;             // why unbounded: a call through a pointer in fn
const IC_WLOOP = 2;              // a loop (token) with only its fuel
const IC_WREC = 3;               // recursion through fn
const IC_WFULL = 4;              // the event table is full
const IC_WNONE = 5;              // a callee with no compiled code
const IC_WBIG = 6;               // a bound past 2^62 (trip bounds multiplied) in fn

var ic_ek: [u8; IC_CAP];
var ic_ep: [u64; IC_CAP];        // code position (asm_len)
var ic_ea: [u64; IC_CAP];        // the loop's condition token, or the callee symbol
var ic_n: u64;
var ic_full: u64;
var ic_f0: [u64; MAX_FN];        // per function: its first event + 1 (0: no code recorded)
var ic_f1: [u64; MAX_FN];        // its events' end
var ic_fp0: [u64; MAX_FN];       // its code [fp0, fp1)
var ic_fp1: [u64; MAX_FN];
// Per loop (its condition's first token): the most iterations a real walk
// of safety.tl proved, + 1 (0: never walked), IC_UNB when one walk proved none.
var ic_trip: [u64; MAX_TOK];
const IC_UNB = 4611686018427387904;
const IC_UNB1 = 4611686018427387903;
const IC_D1 = 4095;
const IC_D2 = 4094;
// Per function symbol: @insns N + 1, @cost N + 1 and its reason's token.
var ic_bud: [u64; SYM_CAP];
var ic_cst: [u64; SYM_CAP];
var ic_ins_p: u64;               // pending while sf_attrs reads them
var ic_cst_p: u64;
var ic_nbud: u64;
var ic_ncst: u64;

// ---- recording (gen.tl) ----

// An event at the current code position, in a function's second pass only
// (the first pass's code is rewound).
@total fn ic_ev(k: u64, a: u64) -> u64 {
    if rc_mode != 0 {
        return 0;
    }
    let n = ic_n;
    if n >= IC_CAP {
        ic_full = 1;
        return 0;
    }
    ic_ek[n] = k & 255;
    ic_ep[n] = asm_len;
    ic_ea[n] = a;
    ic_n = n + 1;
    return 0;
}

// Function i's second pass starts (beg 1, at its label) or ends (beg 0).
@total fn ic_fn(i: u64, beg: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let n = ic_n;
    if n >= IC_CAP {
        ic_full = 1;
        return 0;
    }
    if beg {
        ic_f0[i] = n + 1;
        ic_fp0[i] = asm_len;
    } else {
        ic_f1[i] = n;
        ic_fp1[i] = asm_len;
    }
    return 0;
}

// safety.tl's real walk of the loop whose condition starts at token cs:
// it proved n iterations (pr 1) or none (pr 0).
@total fn ic_trip_note(cs: u64, n: u64, pr: u64) -> u64 {
    if cs >= MAX_TOK {
        fail_at(1, 0);
    }
    let v = IC_UNB;
    if pr && n < IC_UNB1 {
        v = n + 1;
    }
    if ic_trip[cs] < v {
        ic_trip[cs] = v;
    }
    return 0;
}

// ---- the attributes (safety.tl sf_attrs, word 22 insns and 23 cost) ----

// @insns(N): after "insns".
fn ic_attr_insns() -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    let v = ce_value(ce_expr(1));
    want_p(P_RP);
    if v >= IC_UNB {
        t0_fail(60);
    }
    ic_ins_p = v + 1;
    return 0;
}

// @cost(N, "reason"): after "cost"; the reason is required.
fn ic_attr_cost() -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    let v = ce_value(ce_expr(1));
    if v >= IC_UNB {
        t0_fail(60);
    }
    if eat_p(P_COMMA) == 0 {
        t0_fail(60);
    }
    if sf_tk(tp) != TK_STR {
        t0_fail(60);
    }
    let tq = tp;
    if tq >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = tq + 1;
    want_p(P_RP);
    ic_cst_p = v + 1;
    return 0;
}

// Whether either is pending (they go before a fn only).
@total fn ic_pending() -> u64 {
    return ic_ins_p != 0 || ic_cst_p != 0;
}

@total fn ic_attr_reset() -> u64 {
    ic_ins_p = 0;
    ic_cst_p = 0;
    return 0;
}

// decl_fn: function name's @insns and @cost.
@total fn ic_attr_fn(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    if ic_ins_p != 0 && ic_bud[name] == 0 {
        ic_nbud = sf_sadd(ic_nbud, 1);
    }
    if ic_cst_p != 0 && ic_cst[name] == 0 {
        ic_ncst = sf_sadd(ic_ncst, 1);
    }
    ic_bud[name] = ic_ins_p;
    ic_cst[name] = ic_cst_p;
    ic_ins_p = 0;
    ic_cst_p = 0;
    return 0;
}

// ---- decoding the emitted code ----

var ic_p0: u64;                  // the instruction being decoded
var ic_lim: u64;                 // the end of the code being decoded
var ic_k: u64;                   // its class (TZ_K_*)
var ic_mem: u64;                 // its ModRM names memory
var ic_reg: u64;                 // its ModRM reg field

// The byte at offset o of the instruction being decoded (0 past the code).
@total fn ic_at(o: u64) -> u64 {
    let p0 = ic_p0;
    if p0 >= ASM_CAP || o > 64 {
        return 0;
    }
    let q = p0 + o;
    if q >= ic_lim || q >= ASM_CAP {
        return 0;
    }
    return asm_code[q];
}

// The ModRM byte at offset o and what follows it (SIB, displacement): its
// length; sets ic_mem and ic_reg.
@total fn ic_modrm(o: u64) -> u64 {
    if o > 32 {
        return 1;
    }
    let m = ic_at(o);
    let md = m >> 6;
    let rm = m & 7;
    ic_reg = (m >> 3) & 7;
    ic_mem = md != 3;
    if md == 3 {
        return 1;
    }
    let n = 1;
    if rm == 4 {
        n = 2;
        let sib = ic_at(o + 1);
        if md == 0 && (sib & 7) == 5 {
            n = 6;
        }
    } else if md == 0 && rm == 5 {
        n = 5;
    }
    if md == 1 {
        n = n + 1;
    } else if md == 2 {
        n = n + 4;
    }
    return n;
}

// Whether a map 1 (0f) opcode b takes an imm8 (also under VEX and EVEX).
@total fn ic_imm8_0f(b: u64) -> u64 {
    return (b >= 0x70 && b <= 0x73) || b == 0xa4 || b == 0xac || b == 0xba || b == 0xc2 || b == 0xc4 || b == 0xc5 || b == 0xc6;
}

// A legacy prefix byte.
@total fn ic_prefix(b: u64) -> u64 {
    return b == 0x66 || b == 0x67 || b == 0xf0 || b == 0xf2 || b == 0xf3 || b == 0x2e || b == 0x36 || b == 0x3e || b == 0x26 || b == 0x64 || b == 0x65;
}

// The instruction at code position p (below ic_lim): its length (1 to 64),
// and its class in ic_k. Covers the general-purpose one-byte and 0f maps,
// 0f38 and 0f3a, VEX and EVEX: what tl0c and its JITs emit; anything else
// is one byte of class TZ_K_UNK (one instruction a byte: never fewer).
@total fn ic_dec(p: u64) -> u64 {
    ic_p0 = p;
    ic_k = TZ_K_UNK;
    ic_mem = 0;
    ic_reg = 0;
    let i = 0;
    let osz = 0;
    let rep = 0;
    while i < 14 && ic_prefix(ic_at(i)) fuel 14 {
        let b = ic_at(i);
        if b == 0x66 {
            osz = 1;
        } else if b == 0xf2 || b == 0xf3 {
            rep = 1;
        }
        i = i + 1;
    }
    if i > 14 {
        return 1;
    }
    let o = i;
    let rexw = 0;
    let b0 = ic_at(o);
    if b0 >= 0x40 && b0 <= 0x4f {
        rexw = (b0 >> 3) & 1;
        o = o + 1;
    }
    let op = ic_at(o);
    o = o + 1;
    let k = TZ_K_ALU;
    let mr = 0;
    let imm = 0;
    // 1 a mov that loads with memory (else a register move), 2 one that stores
    let mv = 0;
    if op == 0x0f {
        let b = ic_at(o);
        o = o + 1;
        if b == 0x38 {
            let c = ic_at(o);
            o = o + 1;
            mr = 1;
            k = TZ_K_VEC;
            if c >= 0xf0 {
                // movbe, crc32, adcx/adox
                k = TZ_K_ALU;
            }
        } else if b == 0x3a {
            o = o + 1;
            mr = 1;
            imm = 1;
            k = TZ_K_VEC;
        } else if b >= 0x80 && b <= 0x8f {
            imm = 4;
            k = TZ_K_JCC;
        } else if b == 0x05 {
            k = TZ_K_SYS;
        } else if b == 0x0b {
            k = TZ_K_NOP;
        } else if b == 0x31 || b == 0xa2 || b == 0x06 || b == 0x07 || b == 0x08 || b == 0x09 || b == 0x0e || b == 0x30 || b == 0x32 || b == 0x33 || b == 0x34 || b == 0x35 || b == 0x37 || b == 0x77 || b == 0xa0 || b == 0xa1 || b == 0xa8 || b == 0xa9 || b == 0xaa {
            k = TZ_K_ALU;
        } else if b >= 0xc8 && b <= 0xcf {
            k = TZ_K_SHIFT;
        } else {
            mr = 1;
            if ic_imm8_0f(b) {
                imm = 1;
            }
            if b == 0xaf {
                k = TZ_K_MUL;
            } else if b == 0x18 || b == 0x1f || b == 0x0d || b == 0xae {
                k = TZ_K_NOP;
            } else if b == 0xb6 || b == 0xb7 || b == 0xbe || b == 0xbf {
                mv = 1;
            } else if b == 0xa4 || b == 0xa5 || b == 0xac || b == 0xad {
                k = TZ_K_SHIFT;
            } else if (b >= 0x40 && b <= 0x4f) || (b >= 0x90 && b <= 0x9f) || b == 0xa3 || b == 0xab || b == 0xb3 || b == 0xbb || b == 0xbc || b == 0xbd || b == 0xb0 || b == 0xb1 || b == 0xc0 || b == 0xc1 || b == 0xb8 || b == 0xba || b == 0xc7 {
                k = TZ_K_ALU;
            } else {
                k = TZ_K_VEC;
            }
        }
    } else if op == 0xc5 {
        // VEX2: map 0f
        o = o + 1;
        let c = ic_at(o);
        o = o + 1;
        mr = 1;
        k = TZ_K_VEC;
        if ic_imm8_0f(c) {
            imm = 1;
        }
    } else if op == 0xc4 || op == 0x62 {
        // VEX3 (two payload bytes) or EVEX (three): the map in the first
        let m = ic_at(o);
        if op == 0xc4 {
            m = m & 31;
            o = o + 2;
        } else {
            m = m & 7;
            o = o + 3;
        }
        let c = ic_at(o);
        o = o + 1;
        mr = 1;
        k = TZ_K_VEC;
        if m == 3 || (m == 1 && ic_imm8_0f(c)) {
            imm = 1;
        }
        if op == 0xc4 && m == 2 && c == 0xf6 {
            k = TZ_K_MUL;
        } else if op == 0xc4 && m == 2 && (c == 0xf5 || c == 0xf7) {
            k = TZ_K_SHIFT;
        } else if op == 0xc4 && m == 2 && (c == 0xf2 || c == 0xf3) {
            k = TZ_K_ALU;
        } else if op == 0xc4 && m == 3 && c == 0xf0 {
            k = TZ_K_SHIFT;
        }
    } else if op < 0x40 {
        let lo = op & 7;
        if lo <= 3 {
            mr = 1;
        } else if lo == 4 {
            imm = 1;
        } else if lo == 5 {
            imm = 4;
            if osz {
                imm = 2;
            }
        } else {
            k = TZ_K_UNK;
        }
    } else if op >= 0x50 && op <= 0x57 {
        k = TZ_K_PUSH;
    } else if op >= 0x58 && op <= 0x5f {
        k = TZ_K_POP;
    } else if op == 0x63 {
        mr = 1;
        mv = 1;
    } else if op == 0x68 || op == 0x6a {
        k = TZ_K_PUSH;
        imm = 4;
        if op == 0x6a {
            imm = 1;
        }
    } else if op == 0x69 || op == 0x6b {
        mr = 1;
        k = TZ_K_MUL;
        imm = 1;
        if op == 0x69 {
            imm = 4;
            if osz {
                imm = 2;
            }
        }
    } else if op >= 0x70 && op <= 0x7f {
        imm = 1;
        k = TZ_K_JCC;
    } else if op == 0x80 || op == 0x83 {
        mr = 1;
        imm = 1;
    } else if op == 0x81 {
        mr = 1;
        imm = 4;
        if osz {
            imm = 2;
        }
    } else if op >= 0x84 && op <= 0x87 {
        mr = 1;
    } else if op == 0x88 || op == 0x89 {
        mr = 1;
        mv = 2;
    } else if op == 0x8a || op == 0x8b {
        mr = 1;
        mv = 1;
    } else if op == 0x8c || op == 0x8e {
        mr = 1;
    } else if op == 0x8d {
        mr = 1;
        k = TZ_K_LEA;
    } else if op == 0x8f {
        mr = 1;
        k = TZ_K_POP;
    } else if op == 0x90 {
        k = TZ_K_NOP;
    } else if op == 0x9c {
        k = TZ_K_PUSH;
    } else if op == 0x9d {
        k = TZ_K_POP;
    } else if op >= 0x91 && op <= 0x9f {
        k = TZ_K_ALU;
    } else if op >= 0xa0 && op <= 0xa3 {
        imm = 8;
        k = TZ_K_LOAD;
        if op >= 0xa2 {
            k = TZ_K_STORE;
        }
    } else if (op >= 0xa4 && op <= 0xa7) || (op >= 0xaa && op <= 0xaf) {
        k = TZ_K_STR;
        if rep == 0 {
            k = TZ_K_LDOP;
        }
    } else if op == 0xa8 {
        imm = 1;
    } else if op == 0xa9 {
        imm = 4;
        if osz {
            imm = 2;
        }
    } else if op >= 0xb0 && op <= 0xb7 {
        imm = 1;
    } else if op >= 0xb8 && op <= 0xbf {
        imm = 4;
        if rexw {
            imm = 8;
        } else if osz {
            imm = 2;
        }
    } else if op == 0xc0 || op == 0xc1 {
        mr = 1;
        imm = 1;
        k = TZ_K_SHIFT;
    } else if op == 0xc2 || op == 0xca {
        imm = 2;
        k = TZ_K_RET;
    } else if op == 0xc3 || op == 0xcb {
        k = TZ_K_RET;
    } else if op == 0xc6 {
        mr = 1;
        imm = 1;
        mv = 2;
    } else if op == 0xc7 {
        mr = 1;
        imm = 4;
        if osz {
            imm = 2;
        }
        mv = 2;
    } else if op == 0xc8 {
        imm = 3;
    } else if op == 0xc9 {
        k = TZ_K_POP;
    } else if op == 0xcc {
        k = TZ_K_NOP;
    } else if op == 0xcd {
        imm = 1;
        k = TZ_K_SYS;
    } else if op >= 0xd0 && op <= 0xd3 {
        mr = 1;
        k = TZ_K_SHIFT;
    } else if op >= 0xd8 && op <= 0xdf {
        mr = 1;
        k = TZ_K_VEC;
    } else if op >= 0xe0 && op <= 0xe3 {
        imm = 1;
        k = TZ_K_JCC;
    } else if op >= 0xe4 && op <= 0xe7 {
        imm = 1;
    } else if op == 0xe8 {
        imm = 4;
        k = TZ_K_CALL;
    } else if op == 0xe9 {
        imm = 4;
        k = TZ_K_JMP;
    } else if op == 0xeb {
        imm = 1;
        k = TZ_K_JMP;
    } else if op == 0xf4 {
        k = TZ_K_NOP;
    } else if op == 0xf6 || op == 0xf7 || op == 0xfe || op == 0xff {
        mr = 1;
    } else if op == 0xf5 || (op >= 0xf8 && op <= 0xfd) {
        k = TZ_K_ALU;
    } else {
        k = TZ_K_UNK;
    }
    if k == TZ_K_UNK {
        ic_k = TZ_K_UNK;
        return 1;
    }
    let ml = 0;
    if mr {
        ml = ic_modrm(o);
    }
    if ml > 6 {
        ml = 6;
    }
    let r = ic_reg;
    if op == 0xf6 || op == 0xf7 {
        if r <= 1 {
            imm = 1;
            if op == 0xf7 {
                imm = 4;
                if osz {
                    imm = 2;
                }
            }
        } else if r == 4 || r == 5 {
            k = TZ_K_MUL;
        } else if r >= 6 {
            k = TZ_K_DIV;
        }
    } else if op == 0xff {
        if r == 2 || r == 3 {
            k = TZ_K_ICALL;
        } else if r == 4 || r == 5 {
            k = TZ_K_JMP;
        } else if r == 6 {
            k = TZ_K_PUSH;
        }
    }
    if mr && ic_mem {
        if mv == 1 {
            k = TZ_K_LOAD;
        } else if mv == 2 {
            k = TZ_K_STORE;
        } else if k == TZ_K_ALU || k == TZ_K_SHIFT {
            k = TZ_K_LDOP;
        }
    }
    ic_k = k;
    let n = o + ml + imm;
    if n == 0 {
        return 1;
    }
    if n > 64 {
        return 64;
    }
    return n;
}

// Instructions in code [a, b): their count in ic_sn, their issue cost in
// ic_sc (hundredths of a cycle); ic_sx when one calls through a pointer.
var ic_sn: u64;
var ic_sc: u64;
var ic_sx: u64;
@total fn ic_seg(a: u64, b: u64) -> u64 {
    ic_sn = 0;
    ic_sc = 0;
    if b > ASM_CAP || a >= b {
        return 0;
    }
    ic_lim = b;
    let p = a;
    let n = 0;
    let c = 0;
    let it = 0;
    while it < ASM_CAP && p < b fuel ASM_CAP {
        it = it + 1;
        let l = ic_dec(p);
        if l == 0 || l > 64 {
            l = 1;
        }
        let k = ic_k;
        n = sf_sadd(n, 1);
        c = sf_sadd(c, tz_cost(k));
        if k == TZ_K_ICALL {
            ic_sx = 1;
        }
        p = p + l;
    }
    ic_sn = n;
    ic_sc = c;
    return 0;
}

// ---- bounds ----

var ic_fi: [u64; SYM_CAP];       // function symbol -> its index + 1
var ic_st: [u8; MAX_FN];         // 0 not reached, 1 open, 2 bound known
var ic_ins: [u64; MAX_FN];       // bound (SF_INF: none)
var ic_cyc: [u64; MAX_FN];       // cycle estimate, hundredths
var ic_why: [u8; MAX_FN];        // IC_W*: why there is none
var ic_wa: [u64; MAX_FN];        // the function (symbol) or loop token the why names
var ic_cur: [u64; MAX_FN];       // next event the walk scans
var ic_stk: [u64; MAX_FN];
var ic_prepd: u64;
// One function's walk: per open if/loop its kind, sums, max of finished
// arms, multiplier and the product of the multipliers around it.
var ic_sk: [u8; IC_D];
var ic_sv: [u64; IC_D];
var ic_sc2: [u64; IC_D];
var ic_sm: [u64; IC_D];
var ic_smc: [u64; IC_D];
var ic_smul: [u64; IC_D];
var ic_sprod: [u64; IC_D];
var ic_stok: [u64; IC_D];
// A report's contributors: key (callee symbol x 2, or loop token x 2 + 1)
// and instructions.
var ic_tk: [u64; IC_TOP];
var ic_tv: [u64; IC_TOP];
var ic_tn: u64;
var ic_track: u64;

@total fn ic_prep() -> u64 {
    if ic_prepd {
        return 0;
    }
    ic_prepd = 1;
    let n = n_fl;
    if n > MAX_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n fuel MAX_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        ic_fi[s] = i + 1;
        i = i + 1;
    }
    return 0;
}

// A contribution to the report being tracked.
@total fn ic_note(key: u64, v: u64) -> u64 {
    if ic_track == 0 {
        return 0;
    }
    let n = ic_tn;
    if n > IC_TOP {
        n = IC_TOP;
    }
    let j = 0;
    while j < n fuel IC_TOP {
        if ic_tk[j] == key {
            ic_tv[j] = sf_sadd(ic_tv[j], v);
            return 0;
        }
        j = j + 1;
    }
    if n < IC_TOP {
        ic_tk[n] = key;
        ic_tv[n] = v;
        ic_tn = n + 1;
    }
    return 0;
}

// Function index f's callee symbol s: its bound, cycles in ic_ccyc; 0 in
// ic_cok when it has none (ic_cwhy, ic_cwa say why).
var ic_ccyc: u64;
var ic_cok: u64;
var ic_cwhy: u64;
var ic_cwa: u64;
@total fn ic_callee(s: u64) -> u64 {
    ic_cok = 1;
    ic_ccyc = 0;
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let cs = ic_cst[s];
    if cs != 0 {
        let v = cs - 1;
        ic_ccyc = sf_smul(v, TZ_CPI_CC);
        return v;
    }
    let h1 = ic_fi[s];
    if h1 == 0 || h1 > MAX_FN {
        ic_cok = 0;
        ic_cwhy = IC_WNONE;
        ic_cwa = s;
        return SF_INF;
    }
    let h = h1 - 1;
    if ic_st[h] != 2 {
        ic_cok = 0;
        ic_cwhy = IC_WREC;
        ic_cwa = s;
        return SF_INF;
    }
    if ic_ins[h] >= SF_INF {
        ic_cok = 0;
        ic_cwhy = ic_why[h];
        ic_cwa = ic_wa[h];
        return SF_INF;
    }
    ic_ccyc = ic_cyc[h];
    return ic_ins[h];
}

// Adds n instructions and c cycles (hundredths) to the innermost open
// construct d.
@total fn ic_add(d: u64, n: u64, c: u64) -> u64 {
    if d >= IC_D {
        fail_at(1, 0);
    }
    ic_sv[d] = sf_sadd(ic_sv[d], n);
    ic_sc2[d] = sf_sadd(ic_sc2[d], c);
    return 0;
}

// Opens construct d (kind k, multiplier m) inside d - 1.
@total fn ic_open(d: u64, k: u64, m: u64, tok: u64) -> u64 {
    if d >= IC_D || d == 0 {
        fail_at(1, 0);
    }
    ic_sk[d] = k & 255;
    ic_sv[d] = 0;
    ic_sc2[d] = 0;
    ic_sm[d] = 0;
    ic_smc[d] = 0;
    ic_smul[d] = m;
    ic_sprod[d] = sf_smul(ic_sprod[d - 1], m);
    ic_stok[d] = tok;
    return 0;
}

// Function index f's bound from its events, its callees' bounds known (or
// open: recursion). Sets ic_ins, ic_cyc, ic_why and ic_wa.
fn ic_eval(f: u64) -> u64 {
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let s = fl_sym[f];
    let e0 = ic_f0[f];
    let e1 = ic_f1[f];
    ic_ins[f] = SF_INF;
    ic_cyc[f] = SF_INF;
    if ic_full {
        ic_why[f] = IC_WFULL;
        ic_wa[f] = s;
        return 0;
    }
    if e0 == 0 {
        ic_why[f] = IC_WNONE;
        ic_wa[f] = s;
        return 0;
    }
    if e1 > IC_CAP {
        ic_why[f] = IC_WNONE;
        ic_wa[f] = s;
        return 0;
    }
    ic_sk[0] = 0;
    ic_sv[0] = 0;
    ic_sc2[0] = 0;
    ic_smul[0] = 1;
    ic_sprod[0] = 1;
    ic_sx = 0;
    let d = 0;
    let bad = 0;
    let why = 0;
    let wa = 0;
    let lp = ic_fp0[f];
    let e = e0 - 1;
    // inside an inlined @cost body: its nesting (its code and events are
    // its @cost, added at its end)
    let skip = 0;
    let ksym = 0;
    while e < e1 && e < IC_CAP fuel IC_CAP {
        if d >= IC_D {
            fail_at(1, 0);
        }
        let p = ic_ep[e];
        let k = ic_ek[e];
        let a = ic_ea[e];
        if skip != 0 {
            lp = p;
            if k == IC_INL {
                skip = sf_sadd(skip, 1);
            } else if k == IC_LNI {
                skip = skip - 1;
                if skip == 0 {
                    let v = ic_callee(ksym);
                    if ksym < SYM_CAP {
                        ic_note(ksym * 2, sf_smul(v, ic_sprod[d]));
                    }
                    ic_add(d, v, ic_ccyc);
                }
            }
        } else if k == IC_INL && a < SYM_CAP && ic_cst[a] != 0 {
            if p > lp {
                ic_seg(lp, p);
                ic_add(d, ic_sn, ic_sc);
            }
            lp = p;
            skip = 1;
            ksym = a;
        } else {
        if p > lp {
            ic_seg(lp, p);
            ic_add(d, ic_sn, ic_sc);
            if ic_sx && why == 0 {
                why = IC_WCALL2;
                wa = s;
            }
        }
        lp = p;
        if k == IC_IF {
            if d >= IC_D2 {
                bad = 1;
            } else {
                ic_open(d + 1, IC_IF, 1, 0);
                ic_open(d + 2, IC_ARM, 1, 0);
                d = d + 2;
            }
        } else if k == IC_ARM || k == IC_FI {
            if d < 2 {
                bad = 1;
            } else if ic_sk[d] != IC_ARM {
                bad = 1;
            } else {
                // the arm into its if: the larger
                let q = d - 1;
                if ic_sv[d] > ic_sm[q] {
                    ic_sm[q] = ic_sv[d];
                }
                if ic_sc2[d] > ic_smc[q] {
                    ic_smc[q] = ic_sc2[d];
                }
                if k == IC_ARM {
                    ic_open(d, IC_ARM, 1, 0);
                } else {
                    ic_add(q - 1, ic_sm[q], ic_smc[q]);
                    d = q - 1;
                }
            }
        } else if k == IC_LOOP || k == IC_LOOPC {
            let m = SF_INF;
            if a < MAX_TOK {
                let t = ic_trip[a];
                if t != 0 && t < IC_UNB {
                    m = t - 1;
                    if k == IC_LOOPC {
                        m = m + 1;
                    }
                }
            }
            if m >= SF_INF && why == 0 {
                why = IC_WLOOP;
                wa = a;
            }
            if d >= IC_D1 {
                bad = 1;
            } else {
                ic_open(d + 1, k, m, a);
                d = d + 1;
            }
        } else if k == IC_POOL {
            if d < 1 {
                bad = 1;
            } else if ic_sk[d] != IC_LOOP && ic_sk[d] != IC_LOOPC {
                bad = 1;
            } else {
                let m = ic_smul[d];
                let v = sf_smul(ic_sv[d], m);
                let t = ic_stok[d];
                if t < MAX_TOK {
                    ic_note(t * 2 + 1, sf_smul(v, ic_sprod[d - 1]));
                }
                ic_add(d - 1, v, sf_smul(ic_sc2[d], m));
                d = d - 1;
            }
        } else if k == IC_CALL {
            let v = ic_callee(a);
            if ic_cok == 0 && why == 0 {
                why = ic_cwhy;
                wa = ic_cwa;
            }
            if a < SYM_CAP {
                ic_note(a * 2, sf_smul(v, ic_sprod[d]));
            }
            ic_add(d, v, ic_ccyc);
        }
        }
        e = e + 1;
    }
    let p1 = ic_fp1[f];
    if p1 > lp {
        ic_seg(lp, p1);
        ic_add(d, ic_sn, ic_sc);
        if ic_sx && why == 0 {
            why = IC_WCALL2;
            wa = s;
        }
    }
    if bad || d != 0 || skip != 0 {
        why = IC_WNONE;
        wa = s;
    }
    if why == 0 && ic_sv[0] >= SF_INF {
        why = IC_WBIG;
        wa = s;
    }
    if why != 0 {
        ic_why[f] = why & 255;
        ic_wa[f] = wa;
        return 0;
    }
    ic_why[f] = 0;
    ic_ins[f] = ic_sv[0];
    ic_cyc[f] = ic_sc2[0];
    return 0;
}

// The bounds of function index f0 and everything it calls, callees first
// (an explicit stack: a call back into an open function is recursion).
fn ic_need(f0: u64) -> u64 {
    if f0 >= MAX_FN {
        fail_at(1, 0);
    }
    if ic_st[f0] == 2 {
        return 0;
    }
    ic_stk[0] = f0;
    let sp = 1;
    let it = 0;
    while it < IC_DFS && sp > 0 && sp <= MAX_FN fuel IC_DFS {
        it = it + 1;
        let g = ic_stk[sp - 1];
        if g >= MAX_FN {
            fail_at(1, 0);
        }
        if ic_st[g] == 0 {
            ic_st[g] = 1;
            let e0 = ic_f0[g];
            if e0 == 0 {
                ic_cur[g] = ic_f1[g];
            } else {
                ic_cur[g] = e0 - 1;
            }
        }
        let e = ic_cur[g];
        let e1 = ic_f1[g];
        let push = MAX_FN;
        let j = 0;
        while j < IC_CAP && e < e1 && e < IC_CAP && push == MAX_FN fuel IC_CAP {
            j = j + 1;
            if ic_ek[e] == IC_CALL {
                let cs = ic_ea[e];
                if cs < SYM_CAP && ic_cst[cs] == 0 {
                    let h1 = ic_fi[cs];
                    if h1 != 0 && h1 <= MAX_FN {
                        if ic_st[h1 - 1] == 0 {
                            push = h1 - 1;
                        }
                    }
                }
            }
            e = e + 1;
        }
        ic_cur[g] = e;
        if push < MAX_FN && sp < MAX_FN {
            ic_stk[sp] = push;
            sp = sp + 1;
        } else {
            ic_eval(g);
            ic_st[g] = 2;
            sp = sp - 1;
        }
    }
    return 0;
}

// ---- checks and reports ----

var ic_txt: [u8; 256] = "insns \0 line \0 ins \0 budget \0 cycles \0 top \0, \0inf\0 unbounded \0call2 in \0loop line \0recursion through \0events table full\0no code: \0insns budgets \0 over \0 unbounded \0 cost_assumed \0 cyc \0fn \0past 2^62 in \0";
var ic_nover: u64;
var ic_nunb: u64;

@total fn ic_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 256 fuel 256 {
        if ic_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 256 && ic_txt[i] != 0 fuel 256 {
        put(ic_txt[i]);
        i = i + 1;
    }
    return 0;
}

// Cycles from hundredths, rounded up.
@total fn ic_cycles(c: u64) -> u64 {
    if c >= SF_INF {
        return c;
    }
    return (c + 99) / 100;
}

@total fn ic_put_inf(v: u64) -> u64 {
    if v >= SF_INF {
        ic_putw(7);
    } else {
        put_num(v);
    }
    return 0;
}

// Why function index f has no bound.
fn ic_put_why(f: u64) -> u64 {
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let w = ic_why[f];
    let a = ic_wa[f];
    ic_putw(8);
    if w == IC_WCALL2 {
        ic_putw(9);
        sf_put_name(a);
    } else if w == IC_WLOOP {
        ic_putw(10);
        if a < MAX_TOK {
            put_num(tok_line[a]);
        }
    } else if w == IC_WREC {
        ic_putw(11);
        sf_put_name(a);
    } else if w == IC_WFULL {
        ic_putw(12);
    } else if w == IC_WBIG {
        ic_putw(20);
        sf_put_name(a);
    } else {
        ic_putw(13);
        sf_put_name(a);
    }
    return 0;
}

// Function index f's report line (its bound known): f's @insns budget b.
fn ic_line(f: u64, b: u64) -> u64 {
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let s = fl_sym[f];
    ic_putw(0);
    sf_put_name(s);
    ic_putw(1);
    put_num(sf_fn_line(f));
    ic_putw(2);
    ic_put_inf(ic_ins[f]);
    ic_putw(3);
    put_num(b);
    if ic_ins[f] >= SF_INF {
        ic_put_why(f);
        put('\n');
        return 0;
    }
    ic_putw(4);
    put_num(ic_cycles(ic_cyc[f]));
    ic_top(f);
    put('\n');
    return 0;
}

// Function index f's three largest contributors (callees and loops, each
// times the trip bounds around it): " top <a> N, <b> N, <c> N".
fn ic_top(f: u64) -> u64 {
    ic_track = 1;
    ic_tn = 0;
    ic_eval(f);
    ic_track = 0;
    let n = ic_tn;
    if n > IC_TOP {
        n = IC_TOP;
    }
    let r = 0;
    while r < 3 fuel 3 {
        let best = IC_TOP;
        let bv = 0;
        let j = 0;
        while j < n fuel IC_TOP {
            if ic_tv[j] > bv {
                bv = ic_tv[j];
                best = j;
            }
            j = j + 1;
        }
        if best < IC_TOP {
            if r == 0 {
                ic_putw(5);
            } else {
                ic_putw(6);
            }
            let key = ic_tk[best];
            if (key & 1) == 1 {
                ic_putw(10);
                let t = key >> 1;
                if t < MAX_TOK {
                    put_num(tok_line[t]);
                }
            } else {
                sf_put_name(key >> 1);
            }
            put(' ');
            put_num(bv);
            ic_tv[best] = 0;
        }
        r = r + 1;
    }
    return 0;
}

// build0's rejection of a budget: "tl0c: error <code> line <line>" as
// fail_at writes it (fuzz_mut and the tests read a rejection's first line),
// then the function's insns line, out[k0, k1); exits 1.
fn ic_fail(code: u64, line: u64, k0: u64, k1: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        err_put(err_head[i]);
        i = i + 1;
    }
    err_num(code);
    i = 0;
    while i < 6 fuel 6 {
        err_put(err_line[i]);
        i = i + 1;
    }
    err_num(line);
    err_put('\n');
    err_flush();
    if k1 > k0 && k1 <= OUT_CAP {
        write(2, out, k0, k1 - k0);
    }
    rt_fatal(1);
    return 0;
}

// After gen_program and sf_check: every @insns function's bound against its
// budget: 136 over it, 137 without one. In build0 (sf_rep 0) the error goes
// to stderr first, as every rejection's, then the failing function's line.
fn ic_check() -> u64 {
    if ic_nbud == 0 {
        return 0;
    }
    ic_prep();
    let n = n_fl;
    if n > MAX_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n fuel MAX_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        let b1 = ic_bud[s];
        if b1 != 0 {
            ic_need(i);
            let b = b1 - 1;
            let v = ic_ins[i];
            if v >= SF_INF || v > b {
                let code = 136;
                if v >= SF_INF {
                    code = 137;
                    ic_nunb = sf_sadd(ic_nunb, 1);
                } else {
                    ic_nover = sf_sadd(ic_nover, 1);
                }
                if sf_rep == 0 && sf_quiet == 0 && sf_infer == 0 {
                    let k0 = n_out;
                    ic_line(i, b);
                    ic_fail(code, sf_fn_line(i), k0, n_out);
                }
                sf_viol(code, sf_fn_line(i));
            }
        }
        i = i + 1;
    }
    return 0;
}

// tlc check0's insns lines and summary (after ic_check).
fn ic_report() -> u64 {
    if ic_nbud == 0 && ic_ncst == 0 {
        return 0;
    }
    let n = n_fl;
    if n > MAX_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n fuel MAX_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        let b1 = ic_bud[s];
        if b1 != 0 {
            ic_line(i, b1 - 1);
        }
        i = i + 1;
    }
    ic_putw(14);
    put_num(ic_nbud);
    ic_putw(15);
    put_num(ic_nover);
    ic_putw(16);
    put_num(ic_nunb);
    ic_putw(17);
    put_num(ic_ncst);
    put('\n');
    flush();
    return 0;
}

// tlc build0 insns: the build's checks and code, then every function's
// bound, "fn <name> line L ins N cyc C top <a> N, <b> N, <c> N" (ins inf
// and why when none).
fn tl0c_insns() -> u64 {
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    sf_check();
    sf_pv_final();
    gen_program();
    ic_prep();
    let n = n_fl;
    if n > MAX_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n fuel MAX_FN {
        ic_need(i);
        let s = fl_sym[i];
        ic_putw(19);
        sf_put_name(s);
        ic_putw(1);
        put_num(sf_fn_line(i));
        ic_putw(2);
        ic_put_inf(ic_ins[i]);
        if ic_ins[i] >= SF_INF {
            ic_put_why(i);
        } else {
            ic_putw(18);
            put_num(ic_cycles(ic_cyc[i]));
            ic_top(i);
        }
        put('\n');
        i = i + 1;
    }
    flush();
    return 0;
}
