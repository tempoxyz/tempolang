// crypto/jit_bound.tl: what one call into a generated page runs, computed
// from the page's bytes with x86dec.tl, the decoder tl0c's @insns budgets
// decode compiled code with (docs/ARCHITECTURE.md, "Static instruction
// budgets", @jit). Needs rt.tl, x86dec.tl and x86_jit.tl (its xj_vsnap
// copy of the page).
//
//   jb_page() -> e          decodes the page x86_jit.tl copied last
//                           (xj_vbuf, xj_vlen) and bounds its longest path
//                           from offset 0 to a ret: jb_c + jb_k * T
//                           instructions for T >= 1 trips of its loop (the
//                           times control enters the loop's top); 0, or a
//                           JB_E* code when it has no bound
//   jb_check(f, c, k, w)    at setup, right after page f was built: halts
//                           (exit 22, a line on stderr naming builder w,
//                           x86_jit.tl's perf-map name index) unless
//                           jb_c + jb_k * T <= c + k * T for every T >= 1,
//                           that is jb_k <= k and jb_c + jb_k <= c + k
//                           (c + k * T: what the page's users declare with
//                           @jit); a page checked once passes again
//
// The pages it bounds (anything else is a JB_E* error, so never a bound
// that is not computed):
//   - every byte decodes (no TZ_K_UNK), no call or jmp through a register,
//     every branch target an instruction start inside the page, and no
//     path runs off the page's end;
//   - at most one loop: one backward branch (jcc or jmp, at the loop's
//     end) to its top; branches from outside the loop go only to its top;
//     inside it, forward branches and exits;
//   - a call rel goes to a subroutine, straight-line code ending in ret,
//     counted where it is called (the call, the body and its ret);
//   - the stack: pushes and pops balance on every path (the same depth where
//     paths meet and around the loop), every ret is at depth 0 (so it returns
//     to the caller, or from a subroutine to its call: no forged return), and
//     nothing else names rsp (no rsp-based memory, no write of rsp).
// A trip runs at most L_back instructions (top to the backward branch,
// taken) and the last one at most L_last (top to an exit), so a path
// through the loop counts (T - 1) L_back + L_last; jb_k is L_back, jb_c
// the longest path at T = 1 less jb_k.

const JB_T = 512;                // branch targets and pending edges in a page
const JB_S = 64;                 // subroutines in a page
const JB_BIG = 1099511627776;    // counts stay below it (else JB_EBIG)
const JB_EUNK = 1;               // a byte the decoder does not know
const JB_EIND = 2;               // a call or jmp through a register
const JB_ETGT = 3;               // a branch target off the page or inside an instruction
const JB_ELOOP = 4;              // a second backward branch
const JB_EINTO = 5;              // a branch into the loop past its top
const JB_ESUB = 6;               // a subroutine that is not straight-line
const JB_EEND = 7;               // a path runs off the page's end
const JB_EBIG = 8;               // tables full or counts too large
const JB_ESNAP = 9;              // the page is not the one x86_jit.tl copied last
const JB_ESTK = 10;              // the stack: unbalanced, a ret off depth 0, or rsp named

var jb_c: u64;
var jb_k: u64;
var jb_n: u64;                   // the page's instructions (all of them)
var jb_top: u64;                 // its loop: top, the backward branch (JB_BIG: none)
var jb_back: u64;
var jb_tg: [u64; JB_T];          // branch targets
var jb_ntg: u64;
var jb_st: [u64; JB_S];          // subroutine entries and their counts
var jb_sc: [u64; JB_S];
var jb_ns: u64;
var jb_pt: [u64; JB_T];          // pending forward edges: target, lane, count
var jb_pl: [u64; JB_T];
var jb_pv: [u64; JB_T];
var jb_pd: [u64; JB_T];          // and the stack depth there
var jb_np: u64;
var jb_ok: [u64; 16];            // pages jb_check passed
var jb_nok: u64;

// The shared decoder's bytes (x86dec.tl xd_dec): the page copy.
@total fn xd_byte(q: u64) -> u64 {
    if q >= XJ_PAGE {
        return 0;
    }
    return xj_vbuf[q];
}

@total fn jb_add(a: u64, b: u64) -> u64 {
    if a >= JB_BIG || b >= JB_BIG {
        return JB_BIG;
    }
    return a + b;
}

@total fn jb_max(a: u64, b: u64) -> u64 {
    if a > b {
        return a;
    }
    return b;
}

// What the instruction xd_dec just decoded does to the stack: 0 nothing
// (or a call or ret, which the walk handles), 1 a push, 2 a pop, 3
// anything else that names rsp (refused): rsp-based memory, a write or read
// of rsp as a general register, pop rsp, enter, leave.
@total fn jb_stk() -> u64 {
    let op = xd_op;
    let map = xd_map;
    if xd_mem && xd_base == 4 {
        return 3;
    }
    if xd_vex == 0 && map == 0 {
        if op == 0xc8 || op == 0xc9 {
            return 3;
        }
        if (op >= 0x58 && op <= 0x5f) || (op >= 0x91 && op <= 0x97) || (op >= 0xb8 && op <= 0xbf) {
            if ((op & 7) | (xd_xb << 3)) == 4 {
                return 3;
            }
        }
    }
    if xd_k == TZ_K_PUSH {
        return 1;
    }
    if xd_k == TZ_K_POP {
        if xd_rm3 == 4 {
            return 3;
        }
        return 2;
    }
    if xd_vex == 0 && map == 1 && (op == 0xa0 || op == 0xa8) {
        return 1;
    }
    if xd_vex == 0 && map == 1 && (op == 0xa1 || op == 0xa9) {
        return 2;
    }
    if xd_k == TZ_K_CALL || xd_k == TZ_K_RET {
        return 0;
    }
    if xd_k != TZ_K_VEC {
        if (xd_regop == 0 && xd_regx == 4) || xd_rm3 == 4 || (xd_vex != 0 && xd_vv == 4) {
            return 3;
        }
        return 0;
    }
    // vector forms with a general-register operand
    if map == 1 && op == 0x7e && xd_rm3 == 4 {
        return 3;
    }
    if map == 1 && (op == 0x50 || op == 0xd7 || op == 0x2c || op == 0x2d || op == 0x93) && xd_regx == 4 {
        return 3;
    }
    if map == 3 && op >= 0x14 && op <= 0x17 && xd_rm3 == 4 {
        return 3;
    }
    return 0;
}

// The count of the subroutine at t (decoded by jb_scan), or JB_BIG.
@total fn jb_sub(t: u64) -> u64 {
    let i = 0;
    while i < jb_ns && i < JB_S fuel JB_S {
        if jb_st[i] == t {
            return jb_sc[i];
        }
        i = i + 1;
    }
    return JB_BIG;
}

// The subroutine at t: straight-line code to its ret; its count (the ret
// included) into the table. 0, or a JB_E* code.
fn jb_subscan(t: u64, n: u64) -> u64 {
    if jb_sub(t) < JB_BIG {
        return 0;
    }
    if jb_ns >= JB_S {
        return JB_EBIG;
    }
    let p = t;
    let c = 0;
    let dep = 0;
    let it = 0;
    while it < 65536 && p < n fuel 65536 {
        it = it + 1;
        let l = xd_dec(p);
        if xd_k == TZ_K_UNK {
            return JB_EUNK;
        }
        c = jb_add(c, 1);
        let sk = jb_stk();
        if sk == 3 {
            return JB_ESTK;
        } else if sk == 1 {
            dep = jb_add(dep, 1);
        } else if sk == 2 {
            if dep == 0 {
                return JB_ESTK;
            }
            dep = dep - 1;
        }
        if xd_br == XD_BR_RET {
            if dep != 0 {
                return JB_ESTK;
            }
            let s = jb_ns;
            if s >= JB_S {
                return JB_EBIG;
            }
            jb_st[s] = t;
            jb_sc[s] = c;
            jb_ns = s + 1;
            return 0;
        }
        if xd_br != 0 {
            return JB_ESUB;
        }
        p = jb_add(p, l);
    }
    return JB_ESUB;
}

// Pass 1: every instruction decodes; the branch targets, the loop (the one
// backward branch) and the subroutines. 0, or a JB_E* code.
fn jb_scan(n: u64) -> u64 {
    jb_ntg = 0;
    jb_ns = 0;
    jb_n = 0;
    jb_top = JB_BIG;
    jb_back = JB_BIG;
    let p = 0;
    let it = 0;
    while it < 65536 && p < n fuel 65536 {
        it = it + 1;
        let l = xd_dec(p);
        if xd_k == TZ_K_UNK {
            return JB_EUNK;
        }
        if xd_br == XD_BR_ICALL || xd_br == XD_BR_IJMP {
            return JB_EIND;
        }
        if jb_add(p, l) > n {
            return JB_EEND;
        }
        jb_n = jb_add(jb_n, 1);
        if xd_br == XD_BR_JCC || xd_br == XD_BR_JMP || xd_br == XD_BR_CALL {
            let t = xd_tgt;
            if t >= n {
                return JB_ETGT;
            }
            let g = jb_ntg;
            if g >= JB_T {
                return JB_EBIG;
            }
            jb_tg[g] = t;
            jb_ntg = g + 1;
            if t <= p && xd_br != XD_BR_CALL {
                if jb_back != JB_BIG {
                    return JB_ELOOP;
                }
                jb_top = t;
                jb_back = p;
            }
        }
        p = jb_add(p, l);
    }
    // the subroutines (after the loop is known: none inside it)
    p = 0;
    it = 0;
    while it < 65536 && p < n fuel 65536 {
        it = it + 1;
        let l = xd_dec(p);
        if xd_br == XD_BR_CALL {
            let t = xd_tgt;
            if jb_back != JB_BIG && t > jb_top && t <= jb_back {
                return JB_EINTO;
            }
            let e = jb_subscan(t, n);
            if e != 0 {
                return e;
            }
        }
        p = jb_add(p, l);
    }
    return 0;
}

// A pending edge to t on lane ln (0 a path before the loop, 1 one through
// it, 2 inside it, counting from its top) with count v. 0, or JB_EBIG.
@total fn jb_push(t: u64, ln: u64, v: u64, dp: u64) -> u64 {
    let i = jb_np;
    if i >= JB_T {
        return JB_EBIG;
    }
    jb_pt[i] = t;
    jb_pl[i] = ln;
    jb_pv[i] = v;
    jb_pd[i] = dp;
    jb_np = i + 1;
    return 0;
}

// A lane reached with depth dp where it already holds depth d (r: it was
// reached): the depth, or JB_BIG when they differ.
@total fn jb_dmeet(r: u64, d: u64, dp: u64) -> u64 {
    if r != 0 && d != dp {
        return JB_BIG;
    }
    return dp;
}

// The longest paths (pass 2): sets jb_c and jb_k. 0, or a JB_E* code.
fn jb_paths(n: u64) -> u64 {
    jb_np = 0;
    let r0 = 1;                  // lane 0: reached, count before this instruction, stack depth
    let v0 = 0;
    let d0 = 0;
    let r1 = 0;                  // lane 1: through the loop (its last trip counted)
    let v1 = 0;
    let d1 = 0;
    let rw = 0;                  // inside the loop: reached, count from its top
    let w = 0;
    let dw = 0;
    let ent = 0;                 // the loop's entry count and depth (lane 0 at its top)
    let edep = 0;
    let lr = 0;                  // the loop is reached
    let lb = 0;                  // L_back
    let inl = 0;
    let c0 = 0;                  // the longest paths to a ret: lane 0, lane 1
    let c1 = 0;
    let p = 0;
    let it = 0;
    while it < 65536 && p < n fuel 65536 {
        it = it + 1;
        let l = xd_dec(p);
        let q = jb_add(p, l);
        // no target inside this instruction
        let j = 0;
        while j < jb_ntg && j < JB_T fuel JB_T {
            let t = jb_tg[j];
            if t > p && t < q {
                return JB_ETGT;
            }
            j = j + 1;
        }
        // the pending edges that land here (the same depth on every edge)
        j = 0;
        let ir = 0;
        while ir < JB_T && j < jb_np && j < JB_T fuel JB_T {
            ir = ir + 1;
            if jb_pt[j] == p {
                let ln = jb_pl[j];
                let v = jb_pv[j];
                let dp = jb_pd[j];
                if ln == 0 {
                    d0 = jb_dmeet(r0, d0, dp);
                    if r0 == 0 {
                        v0 = v;
                    }
                    r0 = 1;
                    v0 = jb_max(v0, v);
                } else if ln == 1 {
                    d1 = jb_dmeet(r1, d1, dp);
                    if r1 == 0 {
                        v1 = v;
                    }
                    r1 = 1;
                    v1 = jb_max(v1, v);
                } else {
                    dw = jb_dmeet(rw, dw, dp);
                    if rw == 0 {
                        w = v;
                    }
                    rw = 1;
                    w = jb_max(w, v);
                }
                if d0 == JB_BIG || d1 == JB_BIG || dw == JB_BIG {
                    return JB_ESTK;
                }
                let m = jb_np - 1;
                if m >= JB_T {
                    return JB_EBIG;
                }
                jb_pt[j] = jb_pt[m];
                jb_pl[j] = jb_pl[m];
                jb_pv[j] = jb_pv[m];
                jb_pd[j] = jb_pd[m];
                jb_np = m;
            } else {
                j = j + 1;
            }
        }
        if p == jb_top {
            if r1 != 0 {
                return JB_ELOOP;
            }
            inl = 1;
            lr = r0;
            ent = v0;
            edep = d0;
            rw = r0;
            w = 0;
            dw = d0;
            r0 = 0;
            v0 = 0;
        }
        let br = xd_br;
        let t = xd_tgt;
        let cost = 1;
        if br == XD_BR_CALL {
            cost = jb_add(1, jb_sub(t));
        }
        // the stack: a push or pop moves every reached lane's depth; a ret
        // must be at depth 0; nothing else may name rsp
        let sk = jb_stk();
        if sk == 3 && (r0 != 0 || r1 != 0 || (inl != 0 && rw != 0)) {
            return JB_ESTK;
        }
        if inl != 0 {
            if rw != 0 {
                let wn = jb_add(w, cost);
                if br == XD_BR_JCC || br == XD_BR_JMP {
                    if p == jb_back {
                        if dw != edep {
                            return JB_ESTK;
                        }
                        lb = jb_max(lb, wn);
                    } else if t > jb_back {
                        if jb_push(t, 1, jb_add(ent, wn), dw) != 0 {
                            return JB_EBIG;
                        }
                    } else if t > p {
                        if jb_push(t, 2, wn, dw) != 0 {
                            return JB_EBIG;
                        }
                    } else {
                        return JB_ELOOP;
                    }
                    if br == XD_BR_JMP {
                        rw = 0;
                    }
                } else if br == XD_BR_RET {
                    if dw != 0 {
                        return JB_ESTK;
                    }
                    c1 = jb_max(c1, jb_add(ent, wn));
                    rw = 0;
                } else if sk == 1 {
                    dw = jb_add(dw, 1);
                } else if sk == 2 {
                    if dw == 0 {
                        return JB_ESTK;
                    }
                    dw = dw - 1;
                }
                w = wn;
            }
            if p == jb_back {
                if rw != 0 {
                    d1 = jb_dmeet(r1, d1, dw);
                    if d1 == JB_BIG {
                        return JB_ESTK;
                    }
                    if r1 == 0 {
                        v1 = 0;
                    }
                    r1 = 1;
                    v1 = jb_max(v1, jb_add(ent, w));
                }
                inl = 0;
                rw = 0;
            }
        } else {
            if br == XD_BR_JCC || br == XD_BR_JMP {
                if jb_back != JB_BIG && t > jb_top && t <= jb_back {
                    return JB_EINTO;
                }
                if t <= p {
                    return JB_ELOOP;
                }
                if r0 != 0 {
                    if jb_push(t, 0, jb_add(v0, cost), d0) != 0 {
                        return JB_EBIG;
                    }
                }
                if r1 != 0 {
                    if t == jb_top {
                        return JB_ELOOP;
                    }
                    if jb_push(t, 1, jb_add(v1, cost), d1) != 0 {
                        return JB_EBIG;
                    }
                }
                if br == XD_BR_JMP {
                    r0 = 0;
                    r1 = 0;
                }
            } else if br == XD_BR_RET {
                if (r0 != 0 && d0 != 0) || (r1 != 0 && d1 != 0) {
                    return JB_ESTK;
                }
                if r0 != 0 {
                    c0 = jb_max(c0, jb_add(v0, cost));
                }
                if r1 != 0 {
                    c1 = jb_max(c1, jb_add(v1, cost));
                }
                r0 = 0;
                r1 = 0;
            } else if sk == 1 {
                d0 = jb_add(d0, 1);
                d1 = jb_add(d1, 1);
            } else if sk == 2 {
                if (r0 != 0 && d0 == 0) || (r1 != 0 && d1 == 0) {
                    return JB_ESTK;
                }
                if d0 > 0 {
                    d0 = d0 - 1;
                }
                if d1 > 0 {
                    d1 = d1 - 1;
                }
            }
            v0 = jb_add(v0, cost);
            v1 = jb_add(v1, cost);
        }
        p = q;
    }
    if r0 != 0 || r1 != 0 || rw != 0 {
        return JB_EEND;
    }
    if jb_np != 0 {
        return JB_ETGT;
    }
    let k = 0;
    if lr != 0 {
        k = lb;
    }
    let cm = jb_max(c0, c1);
    if cm >= JB_BIG || k >= JB_BIG {
        return JB_EBIG;
    }
    jb_k = k;
    jb_c = 0;
    if cm > k {
        jb_c = cm - k;
    }
    return 0;
}

// The page x86_jit.tl copied last: its bound in jb_c, jb_k. 0, or a JB_E*
// code.
fn jb_page() -> u64 {
    jb_c = 0;
    jb_k = 0;
    let n = xj_vlen;
    if n == 0 || n > XJ_PAGE {
        return JB_EEND;
    }
    xd_lim = n;
    let e = jb_scan(n);
    if e != 0 {
        return e;
    }
    return jb_paths(n);
}

// ---- the setup check ----

var jb_msg: [u8; 256];
@capacity(256, drop) var jb_mn: u64;
var jb_txt: [u8; 160] = "jit bound: \0 page decodes to \0 + \0 * trips, over its declared \0 * trips\0 page has no bound (error \0)\0 page is not the one x86_jit.tl copied last\0";

@total fn jb_putc(c: u64) -> u64 {
    let i = jb_mn;
    if i < 256 {
        jb_msg[i] = c & 255;
        jb_mn = i + 1;
    }
    return 0;
}

// Word w of jb_txt.
@total fn jb_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 160 fuel 160 {
        if jb_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 160 && jb_txt[i] != 0 fuel 160 {
        jb_putc(jb_txt[i]);
        i = i + 1;
    }
    return 0;
}

var jb_nd: [u8; 20];
@total fn jb_putn(v: u64) -> u64 {
    let n = 0;
    let x = v;
    while n < 20 fuel 20 {
        jb_nd[n] = 48 + x % 10;
        n = n + 1;
        x = x / 10;
        if x == 0 {
            break;
        }
    }
    while n > 0 fuel 20 {
        n = n - 1;
        jb_putc(jb_nd[n]);
    }
    return 0;
}

// x86_jit.tl's perf-map name w (its builders' names, space-separated).
@total fn jb_putname(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 128 fuel 128 {
        if xj_jm_names[i] == 32 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 128 && xj_jm_names[i] != 32 && xj_jm_names[i] != 0 fuel 128 {
        jb_putc(xj_jm_names[i]);
        i = i + 1;
    }
    return 0;
}

// Writes the message and halts (exit 22).
@total fn jb_halt() -> u64 {
    jb_putc(10);
    let n = jb_mn;
    if n > 256 {
        n = 256;
    }
    write(2, jb_msg, 0, n);
    rt_fatal(22);
    return 0;
}

fn jb_check(f: u64, c: u64, k: u64, w: u64) -> u64 {
    let i = 0;
    while i < jb_nok && i < 16 fuel 16 {
        if jb_ok[i] == f {
            return 0;
        }
        i = i + 1;
    }
    jb_mn = 0;
    jb_putw(0);
    jb_putname(w);
    let e = JB_ESNAP;
    if f != 0 && f == xj_vfn {
        e = jb_page();
    }
    if e == JB_ESNAP {
        jb_putw(7);
        return jb_halt();
    }
    if e != 0 {
        jb_putw(5);
        jb_putn(e);
        jb_putw(6);
        return jb_halt();
    }
    if jb_k > k || jb_add(jb_c, jb_k) > jb_add(c, k) {
        jb_putw(1);
        jb_putn(jb_c);
        jb_putw(2);
        jb_putn(jb_k);
        jb_putw(3);
        jb_putn(c);
        jb_putw(2);
        jb_putn(k);
        jb_putw(4);
        return jb_halt();
    }
    let o = jb_nok;
    if o < 16 {
        jb_ok[o] = f;
        jb_nok = o + 1;
    }
    return 0;
}
