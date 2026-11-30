// tvx/loop.tl: while loops by induction (prefix tvl_), tv0's method one
// level down. A loop is cut where its condition was just evaluated at a
// back edge (the rotated bottom condition, or the top one after a
// continue), on both sides:
//
//   head   x86 reaches IC_HEAD (not inside an iteration of that loop):
//          it records every location it may hold a local in (the
//          registers but rsp and rbp, and the frame cells from rsp up to
//          its stack arguments) with its term, and havocs the ones the
//          loop's code [head, end) may write (a decoded scan: register and
//          [rbp+d] destinations, mul/div, calls, syscalls; r10, rsp and
//          rbp never) with LOOPVAR(activation, location), flags undefined,
//          and a new memory epoch (a TVE_LOOP effect on both sides). The
//          source at its while maps each local of the current body to the
//          havocked location holding its term (assigned locals first, then
//          the latest written; x86 write order breaks ties) and gives it
//          the same LOOPVAR; a local the body assigns that maps to none
//          stops the run (loop-map). The fuel: x86's counter is the
//          location the body's first instruction decrements before a jb to
//          the trap; it must hold the fuel at the head, and maps to the
//          source's fuel; without a counter the source's fuel trap must be
//          unreachable: tl0c's counted-loop lemma re-checked here
//          (x < C, C <= fuel, x = x + 1 the only assignment), else a
//          checker proof on the fuel token (assumed), else FAIL.
//   iterate both evaluate the condition on the havocked state; false
//          continues after the loop, true runs one body (the fuel step
//          first), whose break exits and whose end or continue evaluates
//          the condition again: the cut. x86 cuts on reaching the body or
//          the end label inside an iteration (an end reached by a break's
//          jmp exits instead). At the cut every location x86 did not havoc
//          must be unchanged (else the function is skipped, loop-inv),
//          rsp and rbp equal, every mapped pair equal (x86's term against
//          the source local's) and the effects since the head equal.
//
// Every concrete run is covered: from a state where the mapped pairs
// agree, the other locations are unchanged and the effects agree, a run
// of the loop either leaves it (compared on the exit path), ends the
// function (compared), or returns to the cut in such a state. A failure
// whose invariant was a guess (two locals with one term, a loop-invariant
// local matched to a havocked location, or a havocked location x86 reads
// that no local maps to) is reported as a skip, loop-invariant-guess, not
// a FAIL. ct_ loops (unrotated) are not handled.

const TVV_LOOP = 7;
const TVO_LOOP = 9;    // a cut was reached (val = 2 x the loop's activation + 1 when the condition held)
const TVO_LFAIL = 10;  // source: the states do not correspond (val = why)
const TVO_FUEL = 11;   // source: its fuel may run out where x86 has no counter
const TVE_LOOP = 4;    // a loop head: a new memory epoch (a = activation)

const TVL_NOPOS = 18446744073709551615;
const TVL_ND = 256;
var tvl_dh: [u64; TVL_ND];    // head (IC_HEAD / IC_LOOPC)
var tvl_db: [u64; TVL_ND];    // body (IC_LOOP)
var tvl_de: [u64; TVL_ND];    // end (IC_POOL)
var tvl_dc: [u64; TVL_ND];    // the condition's first token
var tvl_dct: [u64; TVL_ND];   // a ct_ loop
var tvl_nd: u64;
var tvl_dsk: [u64; 64];
const TVL_NB = 1024;
var tvl_bk: [u64; TVL_NB];    // IC_BRK and IC_RET positions (just after the jmp)
var tvl_nb: u64;

const TVL_NA = 64;
const TVL_NL = 512;
const TVL_NAL = 32768;
var tvl_ad: [u64; TVL_NA];
var tvl_ain: [u64; TVL_NA];
var tvl_afuel: [u64; TVL_NA];  // fuel location + 1, 0 without a counter
var tvl_arsp: [u64; TVL_NA];
var tvl_arbp: [u64; TVL_NA];
var tvl_aln: [u64; TVL_NA];
var tvl_nact: u64;
var tvl_st: [u64; TVL_NA];
var tvl_nst: u64;
var tvl_lc: [u64; TVL_NAL];    // location: register r, or 16 + frame cell
var tvl_lpre: [u64; TVL_NAL];
var tvl_lps: [u64; TVL_NAL];   // its pre value is a raw stack address
var tvl_lw: [u64; TVL_NAL];    // havocked
var tvl_lpost: [u64; TVL_NAL];
var tvl_lseq: [u64; TVL_NAL];
var tvl_lmap: [u64; TVL_NAL];  // source env slot + 1
var tvl_lrd: [u64; TVL_NAL];   // x86 read its havoc value
var tvl_wr: [u64; 16];
var tvl_pu: [u64; 16];
var tvl_wf: [u64; TVL_NL];
var tvl_nwf: u64;
var tvl_sact: u64;
var tvl_soft: u64;
var tvl_prev: u64;
var tvl_quiet: u64;
var tvl_np: u64;
var tvl_wseq: u64;
var tvl_rw: [u64; 16];
var tvl_fw: [u64; TVX86_FSN];
var tvl_sdone: [u64; TVS_ENV];
var tvl_sorig: [u64; TVS_ENV];
var tvl_stamp: u64;
var tvs_ew: [u64; TVS_ENV];   // the source write order of each env slot
var tvs_wseq: u64;
var tvs_lsp: u64;             // loops the source is inside
var tvs_jf: u64;              // 1 a break, 2 a continue is pending

// The loops of function i from its cost events.
fn tvl_scan(i: u64) -> u64 {
    tvl_nd = 0;
    tvl_nb = 0;
    if i >= MAX_FN {
        return 0;
    }
    let e0 = ic_f0[i];
    let e1 = ic_f1[i];
    if e0 == 0 || e1 > IC_CAP {
        return 0;
    }
    let e = e0 - 1;
    let sp = 0;
    while e < e1 fuel IC_CAP {
        let k = ic_ek[e];
        if k == IC_HEAD || k == IC_LOOPC {
            let n = tvl_nd;
            if n < TVL_ND && sp < 64 {
                tvl_dh[n] = ic_ep[e];
                tvl_db[n] = TVL_NOPOS;
                tvl_de[n] = TVL_NOPOS;
                tvl_dc[n] = ic_ea[e];
                tvl_dct[n] = k == IC_LOOPC;
                tvl_dsk[sp] = n;
                sp = sp + 1;
                tvl_nd = n + 1;
            }
        } else if k == IC_LOOP {
            if sp > 0 && sp <= 64 {
                let d = tvl_dsk[sp - 1];
                if d < TVL_ND {
                    tvl_db[d] = ic_ep[e];
                }
            }
        } else if k == IC_POOL {
            if sp > 0 && sp <= 64 {
                let d = tvl_dsk[sp - 1];
                if d < TVL_ND {
                    tvl_de[d] = ic_ep[e];
                }
                sp = sp - 1;
            }
        } else if k == IC_BRK || k == IC_RET {
            let nb = tvl_nb;
            if nb < TVL_NB {
                tvl_bk[nb] = ic_ep[e];
                tvl_nb = nb + 1;
            }
        }
        e = e + 1;
    }
    return 0;
}

// x86: start a path of function i.
fn tvl_x_begin(i: u64, np: u64) -> u64 {
    tvl_scan(i);
    tvl_nact = 0;
    tvl_nst = 0;
    tvl_soft = 0;
    tvl_prev = TVL_NOPOS;
    tvl_quiet = 0;
    tvl_np = np;
    return 0;
}

// x86 wrote register r / frame cell k (write order, for tie breaks).
fn tvl_wreg(r: u64) -> u64 {
    tvl_wseq = wadd(tvl_wseq, 1);
    tvl_rw[r & 15] = tvl_wseq;
    return 0;
}

fn tvl_wcell(k: u64) -> u64 {
    if k >= TVX86_FSN {
        return 0;
    }
    tvl_wseq = wadd(tvl_wseq, 1);
    tvl_fw[k] = tvl_wseq;
    return 0;
}

// Activation a's location index of code c, TVL_NL if none.
fn tvl_find(a: u64, c: u64) -> u64 {
    if a >= TVL_NA {
        return TVL_NL;
    }
    let n = tvl_aln[a];
    let j = 0;
    while j < n && j < TVL_NL fuel TVL_NL {
        if tvl_lc[a * TVL_NL + j] == c {
            return j;
        }
        j = j + 1;
    }
    return TVL_NL;
}

// x86 read term v: note a havoc value read.
fn tvl_rdnote(v: u64) -> u64 {
    if tvl_quiet != 0 || tvl_nact == 0 {
        return 0;
    }
    if tvt_kind(v) != TVK_VAR || tvt_ta(v) != TVV_LOOP {
        return 0;
    }
    let a = tvt_tb(v);
    let j = tvl_find(a, tvt_tc(v));
    if j < TVL_NL && a < TVL_NA {
        tvl_lrd[a * TVL_NL + j] = 1;
    }
    return 0;
}

@total fn tvl_isbrk() -> u64 {
    let p = tvl_prev;
    if p >= ASM_CAP - 8 {
        return 0;
    }
    if asm_code[p] != 0xe9 {
        return 0;
    }
    let i = 0;
    while i < tvl_nb && i < TVL_NB fuel TVL_NB {
        if tvl_bk[i] == p + 5 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

@total fn tvl_isact(d: u64) -> u64 {
    let i = 0;
    while i < tvl_nst && i < TVL_NA fuel TVL_NA {
        let a = tvl_st[i];
        if a < TVL_NA && tvl_ad[a] == d {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// A backward jump to t is a loop's back edge or continue.
@total fn tvl_backok(t: u64) -> u64 {
    let i = 0;
    while i < tvl_nst && i < TVL_NA fuel TVL_NA {
        let a = tvl_st[i];
        if a < TVL_NA {
            let d = tvl_ad[a];
            if d < TVL_ND && (tvl_db[d] == t || tvl_dh[d] == t) {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn tvl_markc(k: u64) -> u64 {
    if k >= TVX86_FSN {
        return 1;
    }
    let i = 0;
    while i < tvl_nwf && i < TVL_NL fuel TVL_NL {
        if tvl_wf[i] == k {
            return 0;
        }
        i = i + 1;
    }
    let n = tvl_nwf;
    if n >= TVL_NL {
        return 1;
    }
    tvl_wf[n] = k;
    tvl_nwf = n + 1;
    return 0;
}

@total fn tvl_wrop(o: u64) -> u64 {
    return o == TVX86_O_MOV || o == TVX86_O_MOVZX || o == TVX86_O_ADD || o == TVX86_O_OR || o == TVX86_O_ADC || o == TVX86_O_SBB || o == TVX86_O_AND || o == TVX86_O_SUB || o == TVX86_O_XOR || o == TVX86_O_IMUL || o == TVX86_O_NEG || o == TVX86_O_NOT || o == TVX86_O_SHL || o == TVX86_O_SHR || o == TVX86_O_SAR || o == TVX86_O_ROL || o == TVX86_O_ROR || o == TVX86_O_BSWAP || o == TVX86_O_SETCC || o == TVX86_O_POP || o == TVX86_O_LEA || o == TVX86_O_INC || o == TVX86_O_DEC || o == TVX86_O_MOVNT;
}

// The locations the decoded instruction may write: 1 if it writes a
// frame cell tvx cannot name.
fn tvl_mark(rbp: u64) -> u64 {
    let o = tvx86_o;
    if tvl_wrop(o) {
        if tvx86_dk == TVX86_K_REG {
            let r = tvx86_dr & 15;
            if !(o == TVX86_O_POP && tvl_pu[r] != 0) {
                tvl_wr[r] = 1;
            }
        } else if tvx86_dk == TVX86_K_MEM && tvx86_mb == 5 {
            if tvx86_mi != TVX86_NONE {
                return 1;
            }
            let c = tvx86_cell(wadd(rbp, tvx86_md), tvx86_sz);
            if tvl_markc(c) {
                return 1;
            }
        }
    }
    if o == TVX86_O_MUL || o == TVX86_O_DIV {
        tvl_wr[0] = 1;
        tvl_wr[2] = 1;
    }
    // what a call or syscall clobbers; the registers its wrapping pushes
    // and pops restore (rbx, r8-r15) are left to the cut's check
    if o == TVX86_O_CALL || o == TVX86_O_CALLR || o == TVX86_O_SYSCALL || o == TVX86_O_SYS || o == TVX86_O_VEC {
        tvl_wr[0] = 1;
        tvl_wr[1] = 1;
        tvl_wr[2] = 1;
        tvl_wr[6] = 1;
        tvl_wr[7] = 1;
    }
    if o == TVX86_O_SYS {
        tvl_wr[3] = 1;
    }
    return 0;
}

fn tvl_addloc(a: u64, c: u64, pre: u64, ps: u64, w: u64, seq: u64) -> u64 {
    let ai = a & 63;
    let n = tvl_aln[ai];
    if n >= TVL_NL {
        return 1;
    }
    let x = ai * TVL_NL + n;
    tvl_lc[x] = c;
    tvl_lpre[x] = pre;
    tvl_lps[x] = ps;
    tvl_lw[x] = w;
    tvl_lpost[x] = pre;
    tvl_lseq[x] = seq;
    tvl_lmap[x] = 0;
    tvl_lrd[x] = 0;
    tvl_aln[ai] = n + 1;
    return 0;
}

// x86 reached loop d's head: record, havoc, enter. 1 if the path ended.
fn tvl_x_head(d: u64) -> u64 {
    let a = tvl_nact;
    if a >= TVL_NA || tvl_nst >= TVL_NA || d >= TVL_ND {
        tvx86_skip(TVX86_R_FULL);
        return 1;
    }
    let h = tvl_dh[d];
    let bd = tvl_db[d];
    let en = tvl_de[d];
    if bd == TVL_NOPOS || en == TVL_NOPOS || bd < h || en < bd || en > tvx86_lim {
        tvx86_skip(TVX86_R_LSHAPE);
        return 1;
    }
    if tvx86_rs[4] == 0 || tvx86_rs[5] == 0 {
        tvx86_skip(TVX86_R_STACK);
        return 1;
    }
    let rbp = tvx86_r[5];
    tvl_nact = a + 1;
    tvl_ad[a] = d;
    tvl_ain[a] = 0;
    tvl_arsp[a] = tvx86_r[4];
    tvl_arbp[a] = rbp;
    tvl_afuel[a] = 0;
    tvl_aln[a] = 0;
    let r = 0;
    while r < 16 fuel 16 {
        tvl_wr[r] = 0;
        tvl_pu[r] = 0;
        r = r + 1;
    }
    tvl_wr[0] = 1;
    tvl_wr[1] = 1;
    tvl_wr[2] = 1;
    tvl_nwf = 0;
    // the pushes first (a pop of a pushed register restores it)
    let p = h;
    let w0 = 0;
    while w0 < ASM_CAP && p < en fuel ASM_CAP {
        let l = tvx86_dec(p);
        if l == 0 || l > 15 {
            tvx86_skip(TVX86_R_INSN);
            return 1;
        }
        if tvx86_o == TVX86_O_PUSH && tvx86_sk == TVX86_K_REG {
            tvl_pu[tvx86_sr & 15] = 1;
        }
        p = wadd(p, l);
        w0 = w0 + 1;
    }
    p = h;
    w0 = 0;
    while w0 < ASM_CAP && p < en fuel ASM_CAP {
        let l = tvx86_dec(p);
        if l == 0 || l > 15 {
            tvx86_skip(TVX86_R_INSN);
            return 1;
        }
        if tvl_mark(rbp) {
            tvx86_skip(TVX86_R_STACK);
            return 1;
        }
        p = wadd(p, l);
        w0 = w0 + 1;
    }
    tvl_wr[4] = 0;
    tvl_wr[5] = 0;
    tvl_wr[10] = 0;
    // the fuel counter: sub [rbp+d] / r, 1 then jb to the trap
    let fc = TVL_NOPOS;
    let l = tvx86_dec(bd);
    if l != 0 && l <= 15 && tvx86_o == TVX86_O_SUB && tvx86_sk == TVX86_K_IMM && tvx86_imm == 1 && tvx86_sz == 8 {
        if tvx86_dk == TVX86_K_REG {
            fc = tvx86_dr & 15;
        } else if tvx86_dk == TVX86_K_MEM && tvx86_mb == 5 && tvx86_mi == TVX86_NONE {
            let c = tvx86_cell(wadd(rbp, tvx86_md), 8);
            if c < TVX86_FSN {
                fc = 16 + c;
            }
        }
        if fc != TVL_NOPOS {
            let l2 = tvx86_dec(wadd(bd, l));
            if !(l2 != 0 && tvx86_o == TVX86_O_JCC && tvx86_cc == 2 && tvx86_tgt == tvc_trap_pos) {
                fc = TVL_NOPOS;
            }
        }
    }
    if fc != TVL_NOPOS {
        tvl_afuel[a] = fc + 1;
    }
    tvl_quiet = 1;
    r = 0;
    while r < 16 fuel 16 {
        if r != 4 && r != 5 {
            if tvl_addloc(a, r, tvx86_r[r], tvx86_rs[r], tvl_wr[r], tvl_rw[r]) {
                tvl_quiet = 0;
                tvx86_skip(TVX86_R_FULL);
                return 1;
            }
        }
        r = r + 1;
    }
    let lo = tvx86_cell(tvx86_r[4], 8);
    let hi = tvx86_cell(TVX86_SB, 8);
    if lo >= TVX86_FSN || hi >= TVX86_FSN || lo > hi {
        tvl_quiet = 0;
        tvx86_skip(TVX86_R_STACK);
        return 1;
    }
    hi = wadd(wadd(hi, tvl_np), 2);
    if hi > TVX86_FSN {
        hi = TVX86_FSN;
    }
    let k = lo;
    while k < hi fuel TVX86_FSN {
        let v = tvx86_fget(k);
        let w = 0;
        let i = 0;
        while i < tvl_nwf && i < TVL_NL fuel TVL_NL {
            if tvl_wf[i] == k {
                w = 1;
            }
            i = i + 1;
        }
        if tvl_addloc(a, 16 + k, v, tvx86_eas, w, tvl_fw[k]) {
            tvl_quiet = 0;
            tvx86_skip(TVX86_R_FULL);
            return 1;
        }
        k = k + 1;
    }
    tvl_quiet = 0;
    // every havocked frame cell is one the record names
    let i = 0;
    while i < tvl_nwf && i < TVL_NL fuel TVL_NL {
        if tvl_wf[i] < lo || tvl_wf[i] >= hi {
            tvx86_skip(TVX86_R_STACK);
            return 1;
        }
        i = i + 1;
    }
    // havoc
    let n = tvl_aln[a];
    let j = 0;
    while j < n && j < TVL_NL fuel TVL_NL {
        let x = a * TVL_NL + j;
        if tvl_lw[x] != 0 {
            let c = tvl_lc[x];
            let v = tvt_var(TVV_LOOP, a, c);
            if c < 16 {
                tvx86_r[c] = v;
                tvx86_rs[c] = 0;
                tvx86_lb[c] = 0;
            } else {
                tvx86_fset(c - 16, v, 0);
            }
        }
        j = j + 1;
    }
    tvx86_setf(TVX86_F_UNDEF, 0, 0, 0, 8);
    tvx86_fcfk = 2;
    tvc_push(TVC_X86, TVE_LOOP, a, 0, 0);
    let ns = tvl_nst;
    tvl_st[ns] = a;
    tvl_nst = ns + 1;
    return 0;
}

// x86 cut at activation a (dir 1: at the body, the condition held; 0: at
// the end): record the state, check what it kept.
fn tvl_x_cut(a: u64, dir: u64) -> u64 {
    if a >= TVL_NA {
        tvx86_skip(TVX86_R_FULL);
        return 1;
    }
    if tvx86_rs[4] == 0 || tvx86_r[4] != tvl_arsp[a] || tvx86_rs[5] == 0 || tvx86_r[5] != tvl_arbp[a] {
        tvx86_skip(TVX86_R_LINV);
        return 1;
    }
    tvl_quiet = 1;
    let n = tvl_aln[a];
    let j = 0;
    while j < n && j < TVL_NL fuel TVL_NL {
        let x = a * TVL_NL + j;
        let c = tvl_lc[x];
        let v = 0;
        let s = 0;
        if c < 16 {
            v = tvx86_r[c];
            s = tvx86_rs[c];
        } else {
            v = tvx86_fget(c - 16);
            s = tvx86_eas;
        }
        tvl_lpost[x] = v;
        if tvl_lw[x] == 0 {
            let same = v == tvl_lpre[x] && s == tvl_lps[x];
            if same == 0 && s == 0 && tvl_lps[x] == 0 {
                same = tvc_teq(v, tvl_lpre[x]);
            }
            if same == 0 {
                tvl_quiet = 0;
                tvx86_skip(TVX86_R_LINV);
                return 1;
            }
        } else if s != 0 {
            tvl_quiet = 0;
            tvx86_skip(TVX86_R_STACK);
            return 1;
        }
        j = j + 1;
    }
    tvl_quiet = 0;
    tvc_out(TVC_X86, TVO_LOOP, a * 2 + (dir & 1));
    return 1;
}

// x86 is about to run the instruction at pc: loop entries, exits and cuts.
// 1 when the path ended here.
fn tvl_x_at(pc: u64) -> u64 {
    if tvl_nd == 0 {
        return 0;
    }
    let q = 0;
    while tvl_nst > 0 && tvl_nst <= TVL_NA && q < TVL_NA fuel TVL_NA {
        let a = tvl_st[tvl_nst - 1];
        if a >= TVL_NA {
            return 0;
        }
        let d = tvl_ad[a];
        if d >= TVL_ND {
            return 0;
        }
        if pc < tvl_dh[d] || pc > tvl_de[d] {
            // left without passing its end (a return from an inlined body)
            tvl_nst = tvl_nst - 1;
        } else if pc == tvl_de[d] {
            if tvl_ain[a] != 0 && tvl_isbrk() == 0 {
                return tvl_x_cut(a, 0);
            }
            tvl_nst = tvl_nst - 1;
        } else if pc == tvl_db[d] {
            if tvl_ain[a] != 0 {
                return tvl_x_cut(a, 1);
            }
            tvl_ain[a] = 1;
            break;
        } else {
            break;
        }
        q = q + 1;
    }
    let d = 0;
    while d < tvl_nd && d < TVL_ND fuel TVL_ND {
        if tvl_dh[d] == pc && tvl_dct[d] == 0 && tvl_isact(d) == 0 {
            return tvl_x_head(d);
        }
        d = d + 1;
    }
    return 0;
}

// ---- the source side ----

// The source wrote env slot n (write order, for tie breaks).
fn tvl_swrite(n: u64) -> u64 {
    if n >= TVS_ENV {
        return 0;
    }
    tvs_wseq = wadd(tvs_wseq, 1);
    tvs_ew[n] = tvs_wseq;
    return 0;
}

// Does the body (b, e) assign local s ("s =" or a shadowing "let s =")?
fn tvl_assigned(s: u64, b: u64, e: u64) -> u64 {
    let i = b;
    while i < e && i < MAX_TOK - 2 fuel MAX_TOK {
        if tvs_kind(i) == TK_IDENT && tvs_val(i) == s && tvs_isp(i + 1, P_EQ) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Map the current body's locals to activation a's havocked locations and
// give each mapped one its LOOPVAR. 0 if the run stopped.
fn tvl_s_map(a: u64, b: u64, e: u64) -> u64 {
    if a >= TVL_NA {
        tvs_stop(TSR_LMAP);
        return 0;
    }
    let n = tvl_aln[a];
    if n > TVL_NL {
        tvs_stop(TSR_LMAP);
        return 0;
    }
    let base = a * TVL_NL;
    let fl = tvl_afuel[a];
    let s0 = tvs_eb;
    let s1 = tvs_en;
    if s1 > TVS_ENV || s0 > s1 {
        tvs_stop(TSR_ENV);
        return 0;
    }
    tvl_stamp = wadd(tvl_stamp, 1);
    let s = s0;
    while s < s1 fuel TVS_ENV {
        tvl_sorig[s] = tvs_ev[s];
        s = s + 1;
    }
    let q = s0;
    while q < s1 fuel TVS_ENV {
        // the next slot: assigned in the body first, then the latest written
        let best = TVS_ENV;
        let bk = 0;
        let ba = 0;
        s = s0;
        while s < s1 fuel TVS_ENV {
            if tvl_sdone[s] != tvl_stamp {
                let asg = tvl_assigned(tvs_es[s], b, e);
                let key = tvs_ew[s] & 0x3fffffffffffffff;
                if asg {
                    key = key | 0x4000000000000000;
                }
                if best == TVS_ENV || key > bk {
                    best = s;
                    bk = key;
                    ba = asg;
                }
            }
            s = s + 1;
        }
        if best >= TVS_ENV {
            break;
        }
        tvl_sdone[best] = tvl_stamp;
        let t = tvl_sorig[best];
        let dup = 0;
        s = s0;
        while s < s1 fuel TVS_ENV {
            if s != best && tvl_sorig[s] == t {
                dup = 1;
            }
            s = s + 1;
        }
        let cj = TVL_NL;
        let cs = 0;
        let cnt = 0;
        let kept = 0;
        let j = 0;
        while j < n && j < TVL_NL fuel TVL_NL {
            let x = base + j;
            let c = tvl_lc[x];
            if tvl_lps[x] == 0 && tvl_lpre[x] == t {
                if tvl_lw[x] == 0 {
                    kept = 1;
                } else if tvl_lmap[x] == 0 && c > 2 && wadd(c, 1) != fl {
                    cnt = wadd(cnt, 1);
                    if cj == TVL_NL || tvl_lseq[x] > cs {
                        cj = j;
                        cs = tvl_lseq[x];
                    }
                }
            }
            j = j + 1;
        }
        if ba == 0 && kept != 0 {
            cj = TVL_NL;
        }
        if cj < TVL_NL {
            if cnt > 1 || dup != 0 || ba == 0 {
                tvl_soft = 1;
            }
            tvl_lmap[base + cj] = best + 1;
            tvs_ev[best] = tvt_var(TVV_LOOP, a, tvl_lc[base + cj]);
        } else if ba != 0 {
            tvs_stop(TSR_LMAP);
            return 0;
        }
        q = q + 1;
    }
    // a havocked location x86 read that no local maps to: x86 state the
    // invariant does not relate
    let j = 0;
    while j < n && j < TVL_NL fuel TVL_NL {
        let x = base + j;
        if tvl_lw[x] != 0 && tvl_lmap[x] == 0 && tvl_lrd[x] != 0 && wadd(tvl_lc[x], 1) != fl {
            tvl_soft = 1;
        }
        j = j + 1;
    }
    return 1;
}

// Tokens [t, t + 6) are "x = x + 1 ;".
fn tvl_inc_at(t: u64, xs: u64) -> u64 {
    if t >= MAX_TOK - 7 {
        return 0;
    }
    return tvs_kind(t) == TK_IDENT && tvs_val(t) == xs && tvs_isp(t + 1, P_EQ) && tvs_kind(t + 2) == TK_IDENT && tvs_val(t + 2) == xs && tvs_isp(t + 3, P_PLUS) && tvs_kind(t + 4) == TK_NUM && tvs_val(t + 4) == 1 && tvs_isp(t + 5, P_SEMI);
}

// tl0c's counted-loop lemma (gen.tl t0_counted), re-checked on the tokens:
// the condition is x < C [&& ...] with no top-level ||, C <= the fuel, x a
// local, and the body's only assignment to x is x = x + 1; first, or last
// in a body without continue. x then grows by one per iteration and the
// body runs only while x < C: at most C <= fuel times.
fn tvl_counted(c: u64, j: u64, fv: u64) -> u64 {
    if c >= MAX_TOK - 4 || j >= MAX_TOK - 9 || c >= j {
        return 0;
    }
    if !(tvs_kind(c) == TK_IDENT && tvs_isp(c + 1, P_LT)) {
        return 0;
    }
    let xs = tvs_val(c);
    if tvs_local(xs) == 0 {
        return 0;
    }
    let ck = tvs_kind(c + 2);
    let cv = tvs_val(c + 2);
    let bound = 0;
    if ck == TK_NUM {
        bound = cv;
    } else if ck == TK_IDENT && cv > S_CONTINUE && cv < SYM_CAP && cn_def[cv] != 0 {
        bound = cn_val[cv];
    } else if ck == TK_IDENT && tvs_local(cv) != 0 {
        // an inlined body's parameter bound to a constant (tl0c binds it
        // as a const): its term is that constant, and the body must not
        // assign it
        let lc = tvs_local(cv);
        if lc == 0 || lc > TVS_ENV {
            return 0;
        }
        let ct = tvs_ev[lc - 1];
        if tvt_isk(ct) == 0 || tvl_assigned(cv, j + 2, sf_match(j + 2)) != 0 {
            return 0;
        }
        bound = tvt_kval(ct);
    } else {
        return 0;
    }
    if bound > fv {
        return 0;
    }
    if !(c + 3 == j || tvs_isp(c + 3, P_ANDAND)) {
        return 0;
    }
    let d = 0;
    let i = c + 3;
    while i < j fuel MAX_TOK {
        if tvs_kind(i) == TK_P {
            let v = tvs_val(i);
            if v == P_LP || v == P_LS {
                d = wadd(d, 1);
            } else if (v == P_RP || v == P_RS) && d > 0 {
                d = d - 1;
            } else if v == P_OROR && d == 0 {
                return 0;
            }
        }
        i = i + 1;
    }
    let b = j + 2;
    if tvs_isp(b, P_LB) == 0 {
        return 0;
    }
    let m = sf_match(b);
    if m <= b || m >= MAX_TOK - 2 {
        return 0;
    }
    let e = m + 1;
    if e < b + 8 {
        return 0;
    }
    let qx = b + 1;
    let top = tvl_inc_at(b + 1, xs);
    if top == 0 {
        qx = e - 7;
        if !(tvs_isp(qx - 1, P_SEMI) || tvs_isp(qx - 1, P_LB) || tvs_isp(qx - 1, P_RB)) {
            return 0;
        }
        if tvl_inc_at(qx, xs) == 0 || tvs_isp(qx + 6, P_RB) == 0 {
            return 0;
        }
    }
    i = b + 1;
    while i < e && i < MAX_TOK - 2 fuel MAX_TOK {
        if i != qx && tvs_kind(i) == TK_IDENT && tvs_val(i) == xs && (tvs_isp(i + 1, P_EQ) || tvs_isp(i + 1, P_COLON)) {
            return 0;
        }
        if top == 0 && tvs_iskw(i, S_CONTINUE) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The source's cut at activation a (fz: its fuel; v: the condition held):
// the direction must be x86's, so the rotated bottom condition is checked.
fn tvl_s_cut(a: u64, fz: u64, v: u64) -> u64 {
    tvs_st = 1;
    let o = a * 2 + (v & 1);
    if a >= TVL_NA || tvc_ok[0] != TVO_LOOP || tvc_ov[0] != o {
        tvc_out(TVC_SRC, TVO_LOOP, o);
        return 0;
    }
    let n = tvl_aln[a];
    let fl = tvl_afuel[a];
    let j = 0;
    while j < n && j < TVL_NL fuel TVL_NL {
        let x = a * TVL_NL + j;
        let m = tvl_lmap[x];
        if m != 0 && m <= TVS_ENV {
            if tvc_teq(tvl_lpost[x], tvs_ev[m - 1]) == 0 {
                tvc_out(TVC_SRC, TVO_LFAIL, 1);
                return 0;
            }
        }
        if fl != 0 && tvl_lc[x] == fl - 1 && tvc_teq(tvl_lpost[x], fz) == 0 {
            tvc_out(TVC_SRC, TVO_LFAIL, 2);
            return 0;
        }
        j = j + 1;
    }
    tvc_out(TVC_SRC, TVO_LOOP, o);
    return 0;
}

// while cond fuel F { body } at tvs_tp ("while").
@rec(TVS_DEP) fn tvs_while(dep: u64) -> u64 {
    if dep == 0 {
        tvs_stop(TSR_DEEP);
        return 0;
    }
    let t = tvs_tp;
    if t >= MAX_TOK - 8 {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    let c0 = t + 1;
    let j = c0;
    let w = 0;
    while w < MAX_TOK && j < MAX_TOK - 4 && tvs_iskw(j, S_FUEL) == 0 fuel MAX_TOK {
        if tvs_kind(j) == TK_EOF {
            tvs_stop(TSR_SYNTAX);
            return 0;
        }
        j = j + 1;
        w = w + 1;
    }
    if j >= MAX_TOK - 4 {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    let fv = 0;
    let fk = tvs_kind(j + 1);
    let fs = tvs_val(j + 1);
    if fk == TK_NUM {
        fv = fs;
    } else if fk == TK_IDENT && fs < SYM_CAP && cn_def[fs] != 0 {
        fv = cn_val[fs];
    } else {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    let b = j + 2;
    if tvs_isp(b, P_LB) == 0 {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    let e = sf_match(b);
    if e <= b || e >= MAX_TOK - 1 {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    // a ct_ loop (unrotated, also one inlined from a ct_ function) is not
    // handled: x86 does not activate it
    let k = 0;
    while k < tvl_nd && k < TVL_ND fuel TVL_ND {
        if tvl_dc[k] == c0 && tvl_dct[k] != 0 {
            tvs_stop(TSR_WHILE);
            return 0;
        }
        k = k + 1;
    }
    let a = tvl_sact;
    tvl_sact = wadd(a, 1);
    if a >= tvl_nact || a >= TVL_NA {
        // x86 never reached this loop on the path
        tvs_st = 1;
        tvc_out(TVC_SRC, TVO_LFAIL, 4);
        return 0;
    }
    let d = tvl_ad[a];
    if d >= TVL_ND || tvl_dc[d] != c0 {
        tvs_st = 1;
        tvc_out(TVC_SRC, TVO_LFAIL, 5);
        return 0;
    }
    tvc_push(TVC_SRC, TVE_LOOP, a, 0, 0);
    if tvl_s_map(a, b, e) == 0 {
        return 0;
    }
    let fz = tvt_k(fv);
    let fl = tvl_afuel[a];
    if fl != 0 {
        let pj = tvl_find(a, fl - 1);
        if pj >= TVL_NL || tvc_teq(tvl_lpre[a * TVL_NL + pj], fz) == 0 {
            // the counter does not start at the fuel
            tvs_st = 1;
            tvc_out(TVC_SRC, TVO_LFAIL, 3);
            return 0;
        }
        fz = tvt_var(TVV_LOOP, a, fl - 1);
    } else if tvl_counted(c0, j, fv) == 0 {
        if sf_pvs[j] == 4 {
            tvs_nassume = wadd(tvs_nassume, 1);
        } else {
            tvs_st = 1;
            tvc_out(TVC_SRC, TVO_FUEL, 0);
            return 0;
        }
    }
    let en0 = tvs_en;
    let it = 0;
    let q = 0;
    while q < 4 fuel 4 {
        tvs_tp = c0;
        let c = tvs_expr(dep - 1, 1);
        if tvs_st != 0 {
            return 0;
        }
        if tvs_tp != j {
            tvs_stop(TSR_SYNTAX);
            return 0;
        }
        let v = tvp_decide(tvt_ne(c, tvt_k(0)));
        if it != 0 {
            return tvl_s_cut(a, fz, v);
        }
        if v == 0 {
            tvs_tp = e + 1;
            return 0;
        }
        if fl != 0 {
            if tvs_trap(tvt_ult(fz, tvt_k(1)), MAX_TOK) {
                return 0;
            }
            fz = tvt_sub(fz, tvt_k(1));
        }
        it = 1;
        tvs_tp = b;
        tvs_lsp = wadd(tvs_lsp, 1);
        tvs_block(dep - 1);
        tvs_lsp = wsub(tvs_lsp, 1);
        tvs_en = en0;
        if tvs_st != 0 || tvs_rflag != 0 {
            return 0;
        }
        if tvs_jf == 1 {
            tvs_jf = 0;
            tvs_tp = e + 1;
            return 0;
        }
        tvs_jf = 0;
        q = q + 1;
    }
    tvs_stop(TSR_SYNTAX);
    return 0;
}

var tvl_m306: [u8; 32] = "loop-invariant-guess";
fn tvl_lit306() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let c = tvl_m306[i];
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

var tvl_m307: [u8; 32] = "loop-path-mismatch";
fn tvl_lit307() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let c = tvl_m307[i];
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}
