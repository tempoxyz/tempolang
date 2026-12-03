// tl0tv/cut.tl: loop cut points. A function whose paths run through a
// loop with a data-dependent trip count has a path per trip count (and per
// branch inside, per iteration), too many to enumerate. In cut mode the
// check is split at each loop's head, after its condition held: the cut
// point. The source's cut is (the loop's condition token, the call sites
// of the calls running there); the machine's is the loop body's first
// instruction (tl0c's IC_LOOP event, tl0c/cost.tl: tl0c rotates a loop, so
// the body is reached from the top condition and from the bottom one's
// back edge), in its context of followed calls.
//
// Each side runs from the function's entry, and from each cut, until it
// returns, traps, exits or reaches a cut (any, the same included): a
// segment. A run that starts at a cut starts with the cut's state:
//   - source: every local in scope, the fuel left of every running loop
//     and the carry state;
//   - machine: the sixteen registers and the frame slots any arrival
//     wrote; the flags undefined (a flag read before a write is out of
//     scope); memory, on both sides, a version of its own (tvp_vbase) no
//     load before the cut reads.
// Those values are terms over fresh inputs, tied together by the cut's
// candidate invariants, taken from the first arrival (T0, terms over the
// function's inputs or the fresh inputs of the cut it was reached from):
//   - a source slot keeps its T0 (S), a machine slot keeps its T0 (M);
//   - a source slot equals a machine slot (C), for every pair whose T0 are
//     the same term (tl0c keeps a local in a register or a frame slot, and
//     its fuel counter counts down as the source's does);
//   - a fuel counter f and a local k: f + k or f - k keeps its T0 value
//     (R): a loop tl0c compiled with no counter (the checker proved the
//     fuel lasts) traps in the source only where k reached its bound;
//     and k <= f (also R), for a count down from at most the fuel (whose
//     T0 differs by path: the count it starts at).
// Every class of slots the candidates make equal is one fresh input (or
// its T0, under S or M; a counter under R is its relation's term). Every
// arrival at a cut, in every segment, must hold all of that cut's
// candidates with the stores so far equal; each other outcome compares as
// tl0tv/main.tl's whole-function check does. A query that finds a pair of
// paths reaching the same cut where some candidates fail drops those
// (Houdini): its state satisfies all the candidates still standing, so
// under fewer they fail too. A segment whose cut lost a candidate runs
// again, until no candidate falls. Then the candidates are inductive and
// hold at the first arrival: by induction on the cuts a run passes, both
// sides of every run from the same inputs make the same stores and end the
// same way. A mismatch no candidate explains (a kind, a store, a cut the
// other side does not reach) ends cut mode, and tl0tv falls back to random
// tests and then to enumerating every path.
//
// A run that starts at cut c replays the fork results of the run that
// first arrived there (tvc_rec), from the function's entry, installing the
// state of each cut on the way, and takes c's state at c's head. It then
// evaluates the loop's condition again: a run where it is false or traps
// there obliges nothing (ub), since every real arrival held it, and the
// condition reads no state but the cut's (a store in it is out of scope).
// The interpreter's own stack at the cut holds no values the state misses:
// a loop in a callee is a cut only when every call running there is a
// whole statement (x = f(...); let x = f(...); return f(...); f(...);),
// so no operand or argument waits on it (tvc_clean); a loop met in another
// context is not a cut, on either side, in that function.

const TVC_N = 64;
const TVC_S = 128;
const TVC_M = 192;
const TVC_MF = 176;
const TVC_LOG = 65536;
const TVC_REC = 1048576;
const TVC_SNAP = 4194304;
const TVC_CORR = 65536;
const TVC_REL = 16384;
const TVC_MI = 256;
const TVC_ENTRY = 1000;
const TVC_NONE = 1000;
const TVC_VAR0 = 1048576;
const TVC_EVS = 16384;
const TVC_EVM = 16383;
const TVC_DIS = 64;
// segments run per function
const TVC_RUNS = 400;
const TVC_TESTS = 48;

var tvc_on: u64;
var tvc_seg: u64;

// ---- the fork log of the current run, and its replay ----
var tvc_log: [u8; TVC_LOG];
var tvc_nlog: u64;
var tvc_rp_on: u64;
var tvc_rp_k: u64;
var tvc_rp_o: u64;
var tvc_rp_n: u64;
var tvc_installed: u64;
// the log index at the head of the current iteration of each running loop
var tvc_hk: [u64; TVQ_FLS];

@total fn tvc_fork_log(d: u64) -> u64 {
    if tvc_on == 0 {
        return 0;
    }
    let n = tvc_nlog;
    if n < TVC_LOG {
        tvc_log[n] = d & 1;
        tvc_nlog = n + 1;
    } else {
        tvc_nlog = TVC_LOG + 1;
    }
    return 0;
}

@total fn tvc_fork_replay() -> u64 {
    let k = tvc_rp_k;
    let j = wadd(tvc_rp_o, k);
    if k >= tvc_rp_n || j >= TVC_REC {
        // the replay ran past its record before reaching its cut
        tvc_rp_on = 0;
        tvp_oos(301, 0);
        return 0;
    }
    let d = tvc_rec[j] & 1;
    tvc_rp_k = k + 1;
    tvc_fork_log(d);
    return d;
}

// ---- cuts (source) ----
var tvc_n: u64;
var tvc_tok: [u64; TVC_N];
var tvc_ch: [u64; TVC_N];
var tvc_cd: [u64; TVC_N];
var tvc_par: [u64; TVC_N];
var tvc_ro: [u64; TVC_N];
var tvc_rn: [u64; TVC_N];
var tvc_rec: [u8; TVC_REC];
var tvc_nrec: u64;
var tvc_snl: [u64; TVC_N];
var tvc_snfl: [u64; TVC_N];
var tvc_ssym: [u64; 8192];
var tvc_s0: [u64; 8192];
var tvc_sv: [u64; 8192];
var tvc_sinv: [u8; 8192];
// range candidates: source slot k stays at most tvc_rg (TVT_ALL: none),
// widened to the next 2^b - 1 by a counterexample; tvc_rasm is a cut's
// standing ranges over its start values, assumed by its segment
var tvc_rg: [u64; 8192];
// and at least tvc_lo (0: none), lowered to a power of two at most the
// counterexample's value
var tvc_lo: [u64; 8192];
var tvc_rasm: [u64; TVC_N];
// path-condition candidates: each decision of the first arrival's path
// (a fact of the inputs, such as a divisor checked before the loop) holds
// at every arrival (cut, term, side, alive)
const TVC_LIT = 16384;
const TVC_LITC = 96;
var tvc_lc: [u64; TVC_LIT];
var tvc_lt: [u64; TVC_LIT];
var tvc_lv: [u8; TVC_LIT];
var tvc_la: [u8; TVC_LIT];
var tvc_nlit: u64;
var tvc_dirty: [u8; TVC_N];
// the start values of each cut's ancestors (parent first) when it was
// first reached, which its replay installs on the way: the run it repeats
// had those values, and a fork the interpreter takes only for a value that
// is not a constant would otherwise come out of step
const TVC_FZD = 16;
var tvc_fz: [u64; 131072];
// the segment of the first arrival
var tvc_fseg: [u64; TVC_N];
// the segment run (tvc_gen) of that arrival: a cut whose machine side was
// not found then is reached anew by a later run
var tvc_fgen: [u64; TVC_N];
var tvc_gen: u64;
// the machine side: its cut id, slots (16 registers, then frame slots)
var tvc_mready: [u8; TVC_N];
var tvc_mid: [u64; TVC_N];
var tvc_mnl: [u64; TVC_N];
var tvc_mslot: [u64; 11264];
var tvc_m0: [u64; 12288];
var tvc_mv: [u64; 12288];
var tvc_minv: [u8; 12288];
// correspondence candidates (cut, source slot, machine slot, alive)
var tvc_kc: [u64; TVC_CORR];
var tvc_ks: [u64; TVC_CORR];
var tvc_kl: [u64; TVC_CORR];
var tvc_ka: [u8; TVC_CORR];
var tvc_nk: u64;
// fuel relations (cut, counter slot, local slot, 0: f + k, 1: f - k)
var tvc_rc: [u64; TVC_REL];
var tvc_rf: [u64; TVC_REL];
var tvc_rk: [u64; TVC_REL];
var tvc_rsg: [u8; TVC_REL];
var tvc_ra: [u8; TVC_REL];
var tvc_nr: u64;

// ---- machine cut ids ----
var tvc_nmi: u64;
var tvc_mi_pos: [u64; TVC_MI];
var tvc_mi_dep: [u64; TVC_MI];
var tvc_mi_ch: [u64; TVC_MI];
var tvc_mi_rets: [u64; 8192];

// ---- snapshots of arrivals: (slot, value), per path ----
var tvc_snk: [u64; TVC_SNAP];
var tvc_snv: [u64; TVC_SNAP];
var tvc_nsnap: u64;
var tvc_cur_o: u64;
var tvc_cur_n: u64;
var tvc_cur_cut: u64;
var tvc_po: [u64; 16384];
var tvc_pn: [u64; 16384];
var tvc_pcut: [u64; 16384];

// ---- loop bodies: code position -> condition token (IC_LOOP events) ----
var tvc_evp: [u64; TVC_EVS];
var tvc_evt: [u64; TVC_EVS];
var tvc_tkh: [u64; TVC_EVS];
var tvc_evbuilt: u64;
var tvc_dis: [u64; TVC_DIS];
var tvc_ndis: u64;
var tvc_dis_new: u64;

// why cut mode stopped (0 validated), and its totals
var tvc_why: u64;
var tvc_tp0: u64;
var tvc_tp1: u64;
var tvc_tq: u64;
var tvc_runs: u64;

@total fn tvc_mix(h: u64, v: u64) -> u64 {
    let x = wmul(wadd(h, v), 0x9e3779b97f4a7c15);
    return x ^ (x >> 29);
}

@total fn tvc_ev_build() -> u64 {
    if tvc_evbuilt != 0 {
        return 0;
    }
    tvc_evbuilt = 1;
    let e = ic_n;
    if e > IC_CAP {
        e = IC_CAP;
    }
    let i = 0;
    while i < e fuel IC_CAP {
        if ic_ek[i] == IC_LOOP {
            let p = ic_ep[i];
            let t = ic_ea[i];
            let h = tvc_mix(0, p) & TVC_EVM;
            let k = 0;
            while k < TVC_EVS && tvc_evp[h] != 0 && tvc_evp[h] != wadd(p, 1) fuel TVC_EVS {
                h = (h + 1) & TVC_EVM;
                k = k + 1;
            }
            if tvc_evp[h] == 0 {
                tvc_evp[h] = wadd(p, 1);
                tvc_evt[h] = t;
            } else if tvc_evt[h] != t {
                // two loops' bodies at one position: neither is a cut
                tvc_evt[h] = 0;
            }
            let g = tvc_mix(1, t) & TVC_EVM;
            k = 0;
            while k < TVC_EVS && tvc_tkh[g] != 0 && tvc_tkh[g] != wadd(t, 1) fuel TVC_EVS {
                g = (g + 1) & TVC_EVM;
                k = k + 1;
            }
            if tvc_tkh[g] == 0 {
                tvc_tkh[g] = wadd(t, 1);
            }
        }
        i = i + 1;
    }
    return 0;
}

// The condition token of the loop whose body starts at code position p, or 0.
@total fn tvc_ev_tok(p: u64) -> u64 {
    let h = tvc_mix(0, p) & TVC_EVM;
    let k = 0;
    while k < TVC_EVS && tvc_evp[h] != 0 fuel TVC_EVS {
        if tvc_evp[h] == wadd(p, 1) {
            return tvc_evt[h];
        }
        h = (h + 1) & TVC_EVM;
        k = k + 1;
    }
    return 0;
}

// Whether the loop of condition token t is a cut: tl0c marked its body and
// this function's check has not ruled it out.
@total fn tvc_tok_on(t: u64) -> u64 {
    if t == 0 {
        return 0;
    }
    let i = 0;
    while i < tvc_ndis && i < TVC_DIS fuel TVC_DIS {
        if tvc_dis[i] == t {
            return 0;
        }
        i = i + 1;
    }
    let g = tvc_mix(1, t) & TVC_EVM;
    let k = 0;
    while k < TVC_EVS && tvc_tkh[g] != 0 fuel TVC_EVS {
        if tvc_tkh[g] == wadd(t, 1) {
            return 1;
        }
        g = (g + 1) & TVC_EVM;
        k = k + 1;
    }
    return 0;
}

@total fn tvc_dis_add(t: u64) -> u64 {
    let n = tvc_ndis;
    if n < TVC_DIS {
        tvc_dis[n] = t;
        tvc_ndis = n + 1;
        tvc_dis_new = 1;
    }
    return 0;
}

// ---- the source's context ----

@total fn tvc_tkind(t: u64) -> u64 {
    if t >= MAX_TOK {
        return TK_EOF;
    }
    return tok_kind[t];
}
@total fn tvc_tval(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return tok_val[t];
}
@total fn tvc_isp(t: u64, p: u64) -> u64 {
    return tvc_tkind(t) == TK_P && tvc_tval(t) == p;
}
@total fn tvc_iskw(t: u64, s: u64) -> u64 {
    return tvc_tkind(t) == TK_IDENT && tvc_tval(t) == s;
}
@total fn tvc_stmt_start(t: u64) -> u64 {
    return tvc_isp(t, P_SEMI) || tvc_isp(t, P_LB) || tvc_isp(t, P_RB);
}

// Whether the call whose callee name is token t is a whole statement:
// f(...); or return f(...); or x = f(...); or let x[: T] = f(...);
@total fn tvc_site_clean(t: u64) -> u64 {
    if t < 6 || t >= MAX_TOK - 2 || tvc_tkind(t) != TK_IDENT || !tvc_isp(t + 1, P_LP) {
        return 0;
    }
    let d = 0;
    let i = t + 1;
    let e = 0;
    let n = 0;
    while i < MAX_TOK && e == 0 && n < 65536 fuel 65536 {
        n = n + 1;
        if tvc_isp(i, P_LP) {
            d = wadd(d, 1);
        } else if tvc_isp(i, P_RP) {
            if d <= 1 {
                e = i;
            } else {
                d = d - 1;
            }
        } else if tvc_tkind(i) == TK_EOF {
            return 0;
        }
        i = i + 1;
    }
    if e == 0 || !tvc_isp(wadd(e, 1), P_SEMI) {
        return 0;
    }
    let p = t - 1;
    if tvc_iskw(p, S_RETURN) || tvc_stmt_start(p) {
        return 1;
    }
    if !tvc_isp(p, P_EQ) || tvc_tkind(t - 2) != TK_IDENT {
        return 0;
    }
    if tvc_iskw(t - 3, S_LET) || tvc_stmt_start(t - 3) {
        return 1;
    }
    return tvc_tkind(t - 3) == TK_IDENT && tvc_isp(t - 4, P_COLON) && tvc_tkind(t - 5) == TK_IDENT && tvc_iskw(t - 6, S_LET);
}

@total fn tvc_clean() -> u64 {
    let x = 0;
    let n = tvq_cd;
    while x < n && x < TVQ_DEPTH fuel TVQ_DEPTH {
        if !tvc_site_clean(tvq_cst[x]) {
            return 0;
        }
        x = x + 1;
    }
    return 1;
}

@total fn tvc_chain() -> u64 {
    let h = 7;
    let x = 0;
    let n = tvq_cd;
    while x < n && x < TVQ_DEPTH fuel TVQ_DEPTH {
        h = tvc_mix(h, tvq_cst[x]);
        x = x + 1;
    }
    return h;
}

// The number of source slots of cut c: its locals, fuel counters, carry.
@total fn tvc_ns(c: u64) -> u64 {
    if c >= TVC_N {
        return 0;
    }
    return wadd(wadd(tvc_snl[c], tvc_snfl[c]), 1);
}

// Whether the interpreter is in cut c's context with c's layout.
@total fn tvc_ctx_is(c: u64, tw: u64) -> u64 {
    if c >= TVC_N || tvc_tok[c] != tw || tvc_cd[c] != tvq_cd || tvc_ch[c] != tvc_chain() {
        return 0;
    }
    let nl = tvq_nl;
    if tvc_snl[c] != nl || tvc_snfl[c] != tvq_nfl || nl > TVQ_LOC || tvc_ns(c) > TVC_S {
        return 0;
    }
    let k = 0;
    while k < nl && k < TVC_S fuel TVC_S {
        let q = c * TVC_S + k;
        if q >= 8192 || k >= TVQ_LOC || tvc_ssym[q] != tvq_lsym[k] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// The source state takes the start values cut c had when cut d was first
// reached (ancestor number x of d).
@total fn tvc_src_install_fz(c: u64, d: u64, x: u64) -> u64 {
    if c >= TVC_N || d >= TVC_N || x >= TVC_FZD {
        return 0;
    }
    let o = (d * TVC_FZD + x) * TVC_S;
    let nl = tvc_snl[c];
    let nf = tvc_snfl[c];
    let k = 0;
    while k < nl && k < TVQ_LOC && k < TVC_S fuel TVC_S {
        tvq_lval[k] = tvc_fz[o + k];
        k = k + 1;
    }
    let j = 0;
    while j < nf && j < TVQ_FLS fuel TVQ_FLS {
        let q = wadd(nl, j);
        if q < TVC_S {
            tvq_flv[j] = tvc_fz[o + q];
        }
        j = j + 1;
    }
    let q = wadd(nl, nf);
    if q < TVC_S {
        tvq_cy = tvc_fz[o + q];
    }
    return 0;
}

// The source state takes cut c's start values.
@total fn tvc_src_install(c: u64) -> u64 {
    if c >= TVC_N {
        return 0;
    }
    let nl = tvc_snl[c];
    let nf = tvc_snfl[c];
    let k = 0;
    while k < nl && k < TVQ_LOC && k < TVC_S fuel TVC_S {
        tvq_lval[k] = tvc_sv[c * TVC_S + k];
        k = k + 1;
    }
    let j = 0;
    while j < nf && j < TVQ_FLS fuel TVQ_FLS {
        let q = wadd(c * TVC_S, wadd(nl, j));
        if q < 8192 {
            tvq_flv[j] = tvc_sv[q];
        }
        j = j + 1;
    }
    let q = wadd(c * TVC_S, wadd(nl, nf));
    if q < 8192 {
        tvq_cy = tvc_sv[q];
    }
    return 0;
}

@total fn tvc_vbase(c: u64) -> u64 {
    return (wadd(c, 1) & 0xffff) << 40;
}

// At the head of the loop of token tw, level lv: 1 when the run starts here
// (it took the cut's state).
@total fn tvc_src_head(tw: u64, lv: u64) -> u64 {
    if lv < TVQ_FLS {
        tvc_hk[lv] = tvc_nlog;
    }
    if tvc_rp_on == 0 {
        return 0;
    }
    let c = tvc_seg;
    if c >= TVC_N {
        return 0;
    }
    let k = tvc_rp_k;
    // the cuts the first arrival's run started from, on the way
    let a = tvc_par[c];
    let n = 0;
    while a < TVC_N && n < TVC_FZD fuel TVC_FZD {
        if tvc_rn[a] == k && tvc_ctx_is(a, tw) {
            tvc_src_install_fz(a, c, n);
        }
        a = tvc_par[a];
        n = n + 1;
    }
    if k != tvc_rp_n || tvc_tok[c] != tw {
        return 0;
    }
    tvc_rp_on = 0;
    if !tvc_ctx_is(c, tw) {
        tvp_oos(302, 0);
        return 0;
    }
    tvc_src_install(c);
    tvp_npc = 0;
    tvp_nst = 0;
    tvp_vbase = tvc_vbase(c);
    tvc_installed = 1;
    return 1;
}

@total fn tvc_snap(k: u64, v: u64) -> u64 {
    let n = tvc_nsnap;
    if n >= TVC_SNAP {
        tvp_oos(303, 0);
        return 0;
    }
    tvc_snk[n] = k;
    tvc_snv[n] = v;
    tvc_nsnap = n + 1;
    return 0;
}

// A source run reached the cut point of the loop of token tw (level lv),
// live: 1 when the run ends there (an arrival, its state snapshotted).
@total fn tvc_src_arrive(tw: u64, lv: u64) -> u64 {
    if tvc_rp_on != 0 || !tvc_tok_on(tw) {
        return 0;
    }
    if !tvc_clean() {
        tvc_dis_add(tw);
        tvp_oos(304, 0);
        return 1;
    }
    let ch = tvc_chain();
    let c = 0;
    while c < tvc_n && c < TVC_N fuel TVC_N {
        if tvc_tok[c] == tw && tvc_ch[c] == ch && tvc_cd[c] == tvq_cd {
            break;
        }
        c = c + 1;
    }
    let nl = tvq_nl;
    let nf = tvq_nfl;
    if c >= TVC_N || nl > TVQ_LOC || nf > TVQ_FLS || wadd(wadd(nl, nf), 1) > TVC_S {
        tvp_oos(305, 0);
        return 1;
    }
    if c == tvc_n || (c < TVC_N && tvc_mready[c] == 0 && tvc_fgen[c] != tvc_gen) {
        // a new cut: its layout, the run that reached it, T0
        let hk = 0;
        if lv < TVQ_FLS {
            hk = tvc_hk[lv];
        }
        let o = tvc_nrec;
        if hk > TVC_LOG || tvc_nlog > TVC_LOG || o > TVC_REC || hk > TVC_REC - o {
            tvp_oos(306, 0);
            return 1;
        }
        let i = 0;
        while i < hk && i < TVC_LOG fuel TVC_LOG {
            let q = o + i;
            if q < TVC_REC {
                tvc_rec[q] = tvc_log[i] & 1;
            }
            i = i + 1;
        }
        tvc_nrec = o + hk;
        // the start values this run installed: its own cut's, and those
        // its replay installed (the parent's own copies)
        let a = tvc_seg;
        let x = 0;
        while a < TVC_N && x < TVC_FZD fuel TVC_FZD {
            let o = (c * TVC_FZD + x) * TVC_S;
            let y = 0;
            while y < TVC_S fuel TVC_S {
                let sg = tvc_seg;
                if x == 0 {
                    tvc_fz[o + y] = tvc_sv[a * TVC_S + y];
                } else if sg < TVC_N {
                    tvc_fz[o + y] = tvc_fz[(sg * TVC_FZD + x - 1) * TVC_S + y];
                }
                y = y + 1;
            }
            a = tvc_par[a];
            x = x + 1;
        }
        if a < TVC_N {
            tvp_oos(315, 0);
            return 1;
        }
        tvc_tok[c] = tw;
        tvc_ch[c] = ch;
        tvc_cd[c] = tvq_cd;
        tvc_par[c] = tvc_seg;
        tvc_ro[c] = o;
        tvc_rn[c] = hk;
        tvc_snl[c] = nl;
        tvc_snfl[c] = nf;
        tvc_dirty[c] = 1;
        tvc_fseg[c] = tvc_seg;
        tvc_fgen[c] = tvc_gen;
        tvc_mready[c] = 0;
        tvc_mnl[c] = 0;
        let k = 0;
        while k < nl && k < TVC_S && k < TVQ_LOC fuel TVC_S {
            tvc_ssym[c * TVC_S + k] = tvq_lsym[k];
            k = k + 1;
        }
        if c == tvc_n {
            tvc_n = c + 1;
        }
        tvc_cur_o = tvc_nsnap;
        tvc_snapsrc(nl, nf);
        // T0 and the source's candidates
        let ns = tvc_ns(c);
        let q = 0;
        while q < ns && q < TVC_S fuel TVC_S {
            let x = c * TVC_S + q;
            let y = wadd(tvc_cur_o, q);
            if y < TVC_SNAP {
                tvc_s0[x] = tvc_snv[y];
                tvc_sinv[x] = 1;
            }
            q = q + 1;
        }
        // fuel relations: each counter with each local (again: standing)
        let had = 0;
        let q0 = 0;
        while q0 < tvc_nr && q0 < TVC_REL fuel TVC_REL {
            if tvc_rc[q0] == c {
                tvc_ra[q0] = 1;
                had = 1;
            }
            q0 = q0 + 1;
        }
        let f = 0;
        if had != 0 {
            f = nf;
        }
        while f < nf && f < TVQ_FLS fuel TVQ_FLS {
            let l = 0;
            while l < nl && l < TVC_S fuel TVC_S {
                let g = 0;
                while g < 3 fuel 3 {
                    let r = tvc_nr;
                    if r < TVC_REL {
                        tvc_rc[r] = c;
                        tvc_rf[r] = wadd(nl, f);
                        tvc_rk[r] = l;
                        tvc_rsg[r] = g & 3;
                        tvc_ra[r] = 1;
                        tvc_nr = r + 1;
                    }
                    g = g + 1;
                }
                l = l + 1;
            }
            f = f + 1;
        }
    } else {
        if !tvc_ctx_is(c, tw) {
            tvp_oos(307, 0);
            return 1;
        }
        tvc_cur_o = tvc_nsnap;
        tvc_snapsrc(nl, nf);
    }
    tvc_cur_cut = c;
    tvc_cur_n = wsub(tvc_nsnap, tvc_cur_o);
    return 1;
}

@total fn tvc_snapsrc(nl: u64, nf: u64) -> u64 {
    let k = 0;
    while k < nl && k < TVQ_LOC fuel TVQ_LOC {
        tvc_snap(k, tvq_lval[k]);
        k = k + 1;
    }
    let j = 0;
    while j < nf && j < TVQ_FLS fuel TVQ_FLS {
        tvc_snap(wadd(nl, j), tvq_flv[j]);
        j = j + 1;
    }
    tvc_snap(wadd(nl, nf), tvq_cy);
    return 0;
}

// A source run of a segment that never took its cut's state proves nothing.
@total fn tvc_end_check(s: u64) -> u64 {
    if tvc_on != 0 && s == 0 && tvc_seg < TVC_N && tvc_installed == 0 {
        if tl0tv_trace != 0 {
            put('r');
            put(' ');
            put_num(tvc_seg);
            put(' ');
            put_num(tvc_rp_on);
            put(' ');
            put_num(tvc_rp_k);
            put(' ');
            put_num(tvc_rp_n);
            put(' ');
            put_num(tvc_tok[tvc_seg]);
            put(' ');
            put_num(tvc_par[tvc_seg]);
            put(' ');
            put_num(tvp_why);
            put('\n');
        }
        tvp_oos(308, 0);
    }
    return 0;
}

@total fn tvc_end_path(i: u64, k: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    if tvc_on != 0 && k == TVP_CUT {
        tvc_po[i] = tvc_cur_o;
        tvc_pn[i] = tvc_cur_n;
        tvc_pcut[i] = tvc_cur_cut;
    } else {
        tvc_pcut[i] = TVC_NONE;
        tvc_pn[i] = 0;
    }
    return 0;
}

@total fn tvc_run_begin() -> u64 {
    tvc_nlog = 0;
    tvc_installed = 0;
    tvc_rp_on = 0;
    tvc_cur_n = 0;
    tvc_cur_cut = TVC_NONE;
    let c = tvc_seg;
    if tvc_on != 0 && tvp_side == 0 && c < TVC_N {
        tvc_rp_on = 1;
        tvc_rp_k = 0;
        tvc_rp_o = tvc_ro[c];
        tvc_rp_n = tvc_rn[c];
    }
    return 0;
}

// ---- the machine side ----

@total fn tvc_rets_hash() -> u64 {
    let h = 11;
    let x = 0;
    let n = tvm_depth;
    while x < n && x < 32 fuel 32 {
        h = tvc_mix(h, tvm_rets[x]);
        x = x + 1;
    }
    return h;
}

// A machine run starts at its segment's cut with the cut's state.
@total fn tvc_mach_begin() -> u64 {
    tvc_installed = 0;
    let c = tvc_seg;
    if c >= TVC_N {
        return 0;
    }
    let mi = tvc_mid[c];
    if tvc_mready[c] == 0 || mi >= TVC_MI {
        tvp_oos(309, 0);
        tvm_end = 4;
        return 0;
    }
    tvm_frame_clear();
    let r = 0;
    while r < 16 fuel 16 {
        tvm_r[r] = tvc_mv[c * TVC_M + r];
        r = r + 1;
    }
    let n = tvc_mnl[c];
    let j = 0;
    while j < n && j < TVC_MF fuel TVC_MF {
        tvm_slot_set(tvc_mslot[c * TVC_MF + j], tvc_mv[c * TVC_M + 16 + j]);
        j = j + 1;
    }
    let d = tvc_mi_dep[mi];
    let x = 0;
    while x < d && x < 32 fuel 32 {
        tvm_rets[x] = tvc_mi_rets[mi * 32 + x];
        x = x + 1;
    }
    if d <= 32 {
        tvm_depth = d;
    }
    tvm_pc = tvc_mi_pos[mi];
    tvm_fk = TVF_NONE;
    tvm_fcf = 0;
    tvp_vbase = tvc_vbase(c);
    tvc_installed = 1;
    return 0;
}

// Whether the machine is at a cut (an arrival: its state snapshotted).
@total fn tvc_mach_at() -> u64 {
    let p = tvm_pc;
    let tk = tvc_ev_tok(p);
    if tk == 0 || !tvc_tok_on(tk) {
        return 0;
    }
    let d = tvm_depth;
    let h = tvc_rets_hash();
    let id = 0;
    while id < tvc_nmi && id < TVC_MI fuel TVC_MI {
        if tvc_mi_pos[id] == p && tvc_mi_dep[id] == d && tvc_mi_ch[id] == h {
            break;
        }
        id = id + 1;
    }
    if id >= TVC_MI || d > 32 {
        tvp_oos(310, 0);
        return 1;
    }
    if id == tvc_nmi {
        tvc_mi_pos[id] = p;
        tvc_mi_dep[id] = d;
        tvc_mi_ch[id] = h;
        let x = 0;
        while x < d && x < 32 fuel 32 {
            tvc_mi_rets[id * 32 + x] = tvm_rets[x];
            x = x + 1;
        }
        tvc_nmi = id + 1;
    }
    tvc_cur_o = tvc_nsnap;
    tvc_cur_cut = id;
    let r = 0;
    while r < 16 fuel 16 {
        tvc_snap(r, tvm_r[r]);
        r = r + 1;
    }
    let k = 0;
    let n = tvm_nfl;
    while k < n && k < TVM_FLW fuel TVM_FLW {
        let i = tvm_fl[k];
        if i < TVM_FS {
            tvc_snap(wadd(16, i), tvm_fv[i]);
        }
        k = k + 1;
    }
    tvc_cur_n = wsub(tvc_nsnap, tvc_cur_o);
    return 1;
}

// The value machine path j's snapshot gives frame slot f (its entry input
// when the path never wrote it).
@total fn tvc_mframe(j: u64, f: u64) -> u64 {
    if j >= 16384 {
        return 0;
    }
    let o = tvc_po[j];
    let n = tvc_pn[j];
    let k = 16;
    while k < n && k < 65536 fuel 65536 {
        let q = wadd(o, k);
        if q >= TVC_SNAP {
            return 0;
        }
        if tvc_snk[q] == wadd(16, f) {
            return tvc_snv[q];
        }
        k = k + 1;
    }
    return tvt_var(wadd(TVM_V_SLOT, f));
}

// The value of machine slot l of cut c in machine path j's snapshot.
@total fn tvc_mval(c: u64, j: u64, l: u64) -> u64 {
    if j >= 16384 || c >= TVC_N {
        return 0;
    }
    if l < 16 {
        let q = wadd(tvc_po[j], l);
        if q >= TVC_SNAP {
            return 0;
        }
        return tvc_snv[q];
    }
    let x = wadd(c * TVC_MF, l - 16);
    if x >= 11264 {
        return 0;
    }
    return tvc_mframe(j, tvc_mslot[x]);
}

// The value of source slot k in source path i's snapshot.
@total fn tvc_sval(i: u64, k: u64) -> u64 {
    if i >= 16384 {
        return 0;
    }
    let q = wadd(tvc_po[i], k);
    if q >= TVC_SNAP || k >= tvc_pn[i] {
        return 0;
    }
    return tvc_snv[q];
}

// Add the frame slots machine path j wrote that cut c does not list yet (no
// candidates: fresh inputs); 1 when it added any.
@total fn tvc_grow1(c: u64, j: u64) -> u64 {
    if c >= TVC_N || j >= 16384 {
        return 0;
    }
    let o = tvc_po[j];
    let n = tvc_pn[j];
    let added = 0;
    let k = 16;
    while k < n && k < 65536 fuel 65536 {
        let q = wadd(o, k);
        if q >= TVC_SNAP {
            return added;
        }
        let f = wsub(tvc_snk[q], 16);
        let nl = tvc_mnl[c];
        let x = 0;
        let have = 0;
        while x < nl && x < TVC_MF fuel TVC_MF {
            if tvc_mslot[c * TVC_MF + x] == f {
                have = 1;
                break;
            }
            x = x + 1;
        }
        if have == 0 {
            if nl >= TVC_MF {
                tvc_why = 311;
                return added;
            }
            tvc_mslot[c * TVC_MF + nl] = f;
            let y = c * TVC_M + 16 + nl;
            tvc_minv[y] = 0;
            tvc_m0[y] = 0;
            tvc_mnl[c] = nl + 1;
            added = 1;
        }
        k = k + 1;
    }
    return added;
}

// A new cut's machine side and T0: the first pair of a source arrival at
// it and a machine arrival at a body of its loop whose conditions hold
// together under asm (an arrival on a path no input takes says nothing of
// the cut's state); its slots, and the candidates.
@total fn tvc_resolve(asm: u64) -> u64 {
    let c = 0;
    while c < tvc_n && c < TVC_N fuel TVC_N {
        if tvc_mready[c] == 0 && tvc_fgen[c] == tvc_gen {
            let ns0 = tvp_np[0];
            let nm = tvp_np[1];
            let pick = TVP_PATHS;
            let ps = TVP_PATHS;
            let tries = 0;
            let s = 0;
            while s < ns0 && s < TVP_PATHS && pick == TVP_PATHS && tries < 64 fuel TVP_PATHS {
                if tvp_pk[s] == TVP_CUT && tvc_pcut[s] == c {
                    tl0tv_markpc(s, 1);
                    let m = 0;
                    while m < nm && m < TVP_PATHS && pick == TVP_PATHS && tries < 64 fuel TVP_PATHS {
                        let j = TVP_PATHS + m;
                        if tvp_pk[j] == TVP_CUT && !tl0tv_clash(j) {
                            let id = tvc_pcut[j];
                            if id < TVC_MI && tvc_ev_tok(tvc_mi_pos[id]) == tvc_tok[c] {
                                tries = tries + 1;
                                let q = tvt_band(tl0tv_pcterm(s, asm), tl0tv_pcterm(j, tvt_k(1)));
                                if tvb_sat(q, TL0TV_QBUDGET) == 1 {
                                    pick = m;
                                    ps = s;
                                }
                            }
                        }
                        m = m + 1;
                    }
                    tl0tv_markpc(s, 0);
                }
                s = s + 1;
            }
            if pick < TVP_PATHS && ps < TVP_PATHS {
                let j = TVP_PATHS + pick;
                tvc_mid[c] = tvc_pcut[j];
                tvc_mnl[c] = 0;
                tvc_mready[c] = 1;
                // T0 of the source from that arrival
                let nsl = tvc_ns(c);
                let k = 0;
                while k < nsl && k < TVC_S fuel TVC_S {
                    let x = c * TVC_S + k;
                    tvc_s0[x] = tvc_sval(ps, k);
                    tvc_sinv[x] = 1;
                    tvc_rg[x] = tvt_ub(tvc_s0[x]);
                    tvc_lo[x] = 0;
                    if tvt_isk(tvc_s0[x]) {
                        tvc_lo[x] = tvt_v(tvc_s0[x]);
                    }
                    tvc_var_rng(x, tvc_s0[x]);
                    // a guess: small, widened by counterexamples in steps
                    if tvc_rg[x] > 63 {
                        tvc_rg[x] = 63;
                    }
                    // and not 0 (a divisor checked before the loop)
                    if tvc_lo[x] == 0 && !tvt_isk(tvc_s0[x]) {
                        tvc_lo[x] = 1;
                    }
                    k = k + 1;
                }
                tvc_lits(c, ps);
                tvc_grow1(c, j);
                let nm2 = wadd(16, tvc_mnl[c]);
                let l = 0;
                while l < nm2 && l < TVC_M fuel TVC_M {
                    let x = c * TVC_M + l;
                    tvc_m0[x] = tvc_mval(c, j, l);
                    tvc_minv[x] = 1;
                    l = l + 1;
                }
                k = 0;
                while k < nsl && k < TVC_S fuel TVC_S {
                    let t = tvc_s0[c * TVC_S + k];
                    l = 0;
                    while l < nm2 && l < TVC_M fuel TVC_M {
                        if tvc_m0[c * TVC_M + l] == t {
                            let r = tvc_nk;
                            if r < TVC_CORR {
                                tvc_kc[r] = c;
                                tvc_ks[r] = k;
                                tvc_kl[r] = l;
                                tvc_ka[r] = 1;
                                tvc_nk = r + 1;
                            }
                        }
                        l = l + 1;
                    }
                    k = k + 1;
                }
            } else if tl0tv_trace != 0 {
                put('m');
                put(' ');
                put_num(c);
                put(' ');
                put_num(tvc_tok[c]);
                put('\n');
            }
        }
        c = c + 1;
    }
    return 0;
}

// Every machine arrival's frame slots are listed by the cuts it maps from.
@total fn tvc_grow() -> u64 {
    let nm = tvp_np[1];
    let m = 0;
    while m < nm && m < TVP_PATHS fuel TVP_PATHS {
        let j = TVP_PATHS + m;
        if tvp_pk[j] == TVP_CUT {
            let id = tvc_pcut[j];
            let c = 0;
            while c < tvc_n && c < TVC_N fuel TVC_N {
                if tvc_mready[c] != 0 && tvc_mid[c] == id && tvc_grow1(c, j) {
                    tvc_dirty[c] = 1;
                }
                c = c + 1;
            }
        }
        m = m + 1;
    }
    return 0;
}

// ---- start states ----
var tvc_uf: [u64; 320];
var tvc_ufinv: [u8; 320];
var tvc_ufmin: [u64; 320];
var tvc_ufval: [u64; 320];
var tvc_ufrel: [u64; 320];

@total fn tvc_find(x: u64) -> u64 {
    let r = x;
    let n = 0;
    while r < 320 && tvc_uf[r] != r && n < 320 fuel 320 {
        r = tvc_uf[r];
        n = n + 1;
    }
    if r >= 320 {
        return 0;
    }
    return r;
}

@total fn tvc_t0(c: u64, x: u64) -> u64 {
    if c >= TVC_N {
        return 0;
    }
    let ns = tvc_ns(c);
    if x < ns {
        let q = wadd(c * TVC_S, x);
        if q < 8192 {
            return tvc_s0[q];
        }
        return 0;
    }
    let q = wadd(c * TVC_M, x - ns);
    if q < 12288 {
        return tvc_m0[q];
    }
    return 0;
}

// The first correspondence candidate that may be cut c's (they are added
// cut by cut).
@total fn tvc_ko_first(c: u64) -> u64 {
    let r = 0;
    while r < tvc_nk && r < TVC_CORR fuel TVC_CORR {
        if tvc_kc[r] == c {
            return r;
        }
        r = r + 1;
    }
    return tvc_nk;
}

// Cut c's start values from its standing candidates.
@total fn tvc_build(c: u64) -> u64 {
    if c >= TVC_N {
        return 0;
    }
    let ns = tvc_ns(c);
    let nl = tvc_snl[c];
    let nm = wadd(16, tvc_mnl[c]);
    let nn = wadd(ns, nm);
    if nn > 320 || ns > TVC_S || nm > TVC_M {
        tvc_why = 312;
        return 0;
    }
    let x = 0;
    while x < nn && x < 320 fuel 320 {
        tvc_uf[x] = x;
        tvc_ufinv[x] = 0;
        tvc_ufmin[x] = x;
        tvc_ufval[x] = 0;
        tvc_ufrel[x] = TVC_REL;
        x = x + 1;
    }
    let r = tvc_ko_first(c);
    while r < tvc_nk && r < TVC_CORR fuel TVC_CORR {
        if tvc_kc[r] == c && tvc_ka[r] != 0 && tvc_ks[r] < ns && tvc_kl[r] < nm {
            let a = tvc_find(tvc_ks[r]);
            let b = tvc_find(wadd(ns, tvc_kl[r]));
            if a != b {
                if a < b {
                    tvc_uf[b] = a;
                } else {
                    tvc_uf[a] = b;
                }
            }
        }
        r = r + 1;
    }
    x = 0;
    while x < nn && x < 320 fuel 320 {
        let rt = tvc_find(x);
        let iv = 0;
        if x < ns {
            let q = wadd(c * TVC_S, x);
            if q < 8192 {
                iv = tvc_sinv[q];
            }
        } else {
            let q = wadd(c * TVC_M, x - ns);
            if q < 12288 {
                iv = tvc_minv[q];
            }
        }
        if iv != 0 {
            tvc_ufinv[rt] = 1;
        }
        if x < tvc_ufmin[rt] {
            tvc_ufmin[rt] = x;
        }
        x = x + 1;
    }
    // a counter class with a standing relation to a local of another class
    let q = 0;
    while q < tvc_nr && q < TVC_REL fuel TVC_REL {
        if tvc_rc[q] == c && tvc_ra[q] != 0 && tvc_rsg[q] < 2 && tvc_rk[q] < nl && tvc_rf[q] < ns {
            let rf = tvc_find(tvc_rf[q]);
            let rk = tvc_find(tvc_rk[q]);
            if rf != rk && tvc_ufinv[rf] == 0 && tvc_ufrel[rf] == TVC_REL && tvc_ufrel[rk] == TVC_REL {
                tvc_ufrel[rf] = q;
            }
        }
        q = q + 1;
    }
    x = 0;
    while x < nn && x < 320 fuel 320 {
        if tvc_uf[x] == x {
            if tvc_ufinv[x] != 0 {
                tvc_ufval[x] = tvc_t0(c, tvc_ufmin[x]);
            } else if tvc_ufrel[x] == TVC_REL {
                tvc_ufval[x] = tvt_var(wadd(TVC_VAR0, wadd(c * 1024, tvc_ufmin[x])));
            }
        }
        x = x + 1;
    }
    x = 0;
    while x < nn && x < 320 fuel 320 {
        let q2 = tvc_ufrel[x];
        if tvc_uf[x] == x && q2 < TVC_REL {
            let f0 = tvc_t0(c, tvc_rf[q2]);
            let k0 = tvc_t0(c, tvc_rk[q2]);
            let kv = tvc_ufval[tvc_find(tvc_rk[q2])];
            if tvc_rsg[q2] == 0 {
                tvc_ufval[x] = tvt_sub(tvt_add(f0, k0), kv);
            } else {
                tvc_ufval[x] = tvt_add(kv, tvt_sub(f0, k0));
            }
        }
        x = x + 1;
    }
    let ra = tvt_k(1);
    x = 0;
    while x < nn && x < 320 fuel 320 {
        let v = tvc_ufval[tvc_find(x)];
        if x < ns {
            let q = wadd(c * TVC_S, x);
            if q < 8192 && tvc_rg[q] != TVT_ALL {
                ra = tvt_band(ra, tvt_ule(v, tvt_k(tvc_rg[q])));
            }
            if q < 8192 && tvc_lo[q] != 0 {
                ra = tvt_band(ra, tvt_ule(tvt_k(tvc_lo[q]), v));
            }
        }
        if x < ns {
            let q = wadd(c * TVC_S, x);
            if q < 8192 {
                tvc_sv[q] = v;
            }
        } else {
            let q = wadd(c * TVC_M, x - ns);
            if q < 12288 {
                tvc_mv[q] = v;
            }
        }
        x = x + 1;
    }
    let q4 = 0;
    while q4 < tvc_nlit && q4 < TVC_LIT fuel TVC_LIT {
        if tvc_lc[q4] == c && tvc_la[q4] != 0 {
            ra = tvt_band(ra, tvc_lit(q4));
        }
        q4 = q4 + 1;
    }
    // (R) a local at most a counter
    let q6 = 0;
    while q6 < tvc_nr && q6 < TVC_REL fuel TVC_REL {
        let xk = wadd(c * TVC_S, tvc_rk[q6]);
        let xf = wadd(c * TVC_S, tvc_rf[q6]);
        if tvc_rc[q6] == c && tvc_ra[q6] != 0 && tvc_rsg[q6] == 2 && xk < 8192 && xf < 8192 {
            ra = tvt_band(ra, tvt_ule(tvc_sv[xk], tvc_sv[xf]));
        }
        q6 = q6 + 1;
    }
    tvc_rasm[c] = ra;
    return 0;
}

// Literal q as a boolean term.
@total fn tvc_lit(q: u64) -> u64 {
    if q >= TVC_LIT {
        return tvt_k(1);
    }
    if tvc_lv[q] != 0 {
        return tvc_lt[q];
    }
    return tvt_bnot(tvc_lt[q]);
}

// Like other candidate invariants, a guessed literal must hold on every
// incoming edge (tvc_cutmis); a counterexample can drop it (tvc_drop).
@total fn tvc_lit_add(c: u64, t: u64, v: u64) -> u64 {
    let r = tvc_nlit;
    if r < TVC_LIT {
        tvc_lc[r] = c;
        tvc_lt[r] = t;
        tvc_lv[r] = v & 1;
        tvc_la[r] = 1;
        tvc_nlit = r + 1;
    }
    return 0;
}

// Keep terms over immutable arguments and entry memory (version 0).
// Each cut has its own memory versions and fresh local variables.
@rec(8) fn tvc_input_term(dep: u64, t: u64) -> u64 {
    let op = tvt_op(t);
    if op == TO_K {
        return 1;
    }
    if op == TO_VAR {
        return tvt_v(t) < TVM_V_REG;
    }
    if dep == 0 {
        return 0;
    }
    if op == TO_LD8 || op == TO_LD64 {
        return tvt_v(t) == 0 && tvc_input_term(dep - 1, tvt_a(t));
    }
    if op < TO_ADD || op > TO_ITE {
        return 0;
    }
    let b = tvt_b(t);
    let c = tvt_c(t);
    return tvc_input_term(dep - 1, tvt_a(t))
        && (b == 0 || tvc_input_term(dep - 1, b))
        && (c == 0 || tvc_input_term(dep - 1, c));
}

// Cut c's candidates: source path s's decisions and standing literals
// of the segment it came from (for example a callee's unchecked span).
@total fn tvc_lits(c: u64, s: u64) -> u64 {
    if s >= 16384 {
        return 0;
    }
    let q0 = 0;
    let n0 = tvc_nlit;
    while q0 < n0 && q0 < TVC_LIT fuel TVC_LIT {
        if tvc_lc[q0] == c {
            tvc_la[q0] = 0;
        } else if tvc_lc[q0] == tvc_seg && tvc_la[q0] != 0 && tvc_input_term(8, tvc_lt[q0]) {
            tvc_lit_add(c, tvc_lt[q0], tvc_lv[q0]);
        }
        q0 = q0 + 1;
    }
    let o = tvp_ppc[s];
    let n = tvp_ppn[s];
    let k = 0;
    while k < n && k < TVC_LITC fuel TVC_LITC {
        let x = wadd(o, k);
        if x < TVP_PCPOOL {
            tvc_lit_add(c, tvp_poolt[x], tvp_poolv[x]);
        }
        k = k + 1;
    }
    return 0;
}

// ---- checking arrivals ----

// Source path i and machine path j both reached a cut: the boolean term
// that they did not reach the same one with its candidates and the same
// stores.
@total fn tvc_cutmis(i: u64, j: u64) -> u64 {
    if i >= 16384 || j >= 16384 {
        return tvt_k(1);
    }
    let c = tvc_pcut[i];
    if c >= TVC_N || tvc_mready[c] == 0 || tvc_mid[c] != tvc_pcut[j] {
        return tvt_k(1);
    }
    let n = tvp_psn[i];
    if n != tvp_psn[j] {
        return tvt_k(1);
    }
    let m = tvt_k(0);
    let k = 0;
    while k < n && k < TVP_STRUN fuel TVP_STRUN {
        let x = wadd(tvp_pst[i], k);
        let y = wadd(tvp_pst[j], k);
        if x >= TVP_STPOOL || y >= TVP_STPOOL || tvp_sps[x] != tvp_sps[y] {
            return tvt_k(1);
        }
        m = tvt_bor(m, tvt_bor(tvt_ne(tvp_spa[x], tvp_spa[y]), tvt_ne(tvp_spv[x], tvp_spv[y])));
        k = k + 1;
    }
    let ns = tvc_ns(c);
    let nm = wadd(16, tvc_mnl[c]);
    k = 0;
    while k < ns && k < TVC_S fuel TVC_S {
        if tvc_sinv[c * TVC_S + k] != 0 {
            m = tvt_bor(m, tvt_ne(tvc_sval(i, k), tvc_s0[c * TVC_S + k]));
        }
        k = k + 1;
    }
    k = 0;
    while k < ns && k < TVC_S fuel TVC_S {
        let x = c * TVC_S + k;
        if tvc_rg[x] != TVT_ALL {
            m = tvt_bor(m, tvt_bnot(tvt_ule(tvc_sval(i, k), tvt_k(tvc_rg[x]))));
        }
        if tvc_lo[x] != 0 {
            m = tvt_bor(m, tvt_bnot(tvt_ule(tvt_k(tvc_lo[x]), tvc_sval(i, k))));
        }
        k = k + 1;
    }
    let l = 0;
    while l < nm && l < TVC_M fuel TVC_M {
        let x = c * TVC_M + l;
        if tvc_minv[x] != 0 {
            m = tvt_bor(m, tvt_ne(tvc_mval(c, j, l), tvc_m0[x]));
        }
        l = l + 1;
    }
    let r = tvc_ko_first(c);
    while r < tvc_nk && r < TVC_CORR fuel TVC_CORR {
        if tvc_kc[r] == c && tvc_ka[r] != 0 {
            m = tvt_bor(m, tvt_ne(tvc_sval(i, tvc_ks[r]), tvc_mval(c, j, tvc_kl[r])));
        }
        r = r + 1;
    }
    let q5 = 0;
    while q5 < tvc_nlit && q5 < TVC_LIT fuel TVC_LIT {
        if tvc_lc[q5] == c && tvc_la[q5] != 0 {
            m = tvt_bor(m, tvt_bnot(tvc_lit(q5)));
        }
        q5 = q5 + 1;
    }
    let q = 0;
    while q < tvc_nr && q < TVC_REL fuel TVC_REL {
        if tvc_rc[q] == c && tvc_ra[q] != 0 {
            let f = tvc_sval(i, tvc_rf[q]);
            let v = tvc_sval(i, tvc_rk[q]);
            let f0 = tvc_t0(c, tvc_rf[q]);
            let k0 = tvc_t0(c, tvc_rk[q]);
            if tvc_rsg[q] == 2 {
                m = tvt_bor(m, tvt_ult(f, v));
            } else if tvc_rsg[q] == 0 {
                m = tvt_bor(m, tvt_ne(tvt_add(f, v), tvt_add(f0, k0)));
            } else {
                m = tvt_bor(m, tvt_ne(tvt_sub(f, v), tvt_sub(f0, k0)));
            }
        }
        q = q + 1;
    }
    return m;
}

// In the model of the last query (tl0tv_which evaluated every term), drop
// the candidates of the cut source path i reached that fail: the number
// dropped.
@total fn tvc_drop(i: u64, j: u64) -> u64 {
    if i >= 16384 || j >= 16384 {
        return 0;
    }
    let c = tvc_pcut[i];
    if c >= TVC_N || tvc_mready[c] == 0 || tvc_mid[c] != tvc_pcut[j] {
        return 0;
    }
    let nd = 0;
    let ns = tvc_ns(c);
    let nm = wadd(16, tvc_mnl[c]);
    let k = 0;
    while k < ns && k < TVC_S fuel TVC_S {
        let x = c * TVC_S + k;
        if tvc_sinv[x] != 0 && tvt_get(tvc_sval(i, k)) != tvt_get(tvc_s0[x]) {
            tvc_sinv[x] = 0;
            nd = nd + 1;
            if tl0tv_trace != 0 {
                put('S');
                put(' ');
                put_num(k);
                put(' ');
                if k < tvc_snl[c] {
                    tl0tv_put_sym(tvc_ssym[x]);
                }
                put(' ');
                tvt_print_d(3, tvc_sval(i, k));
                put(' ');
                tvt_print_d(3, tvc_s0[x]);
                put('\n');
            }
        }
        k = k + 1;
    }
    k = 0;
    while k < ns && k < TVC_S fuel TVC_S {
        let x = c * TVC_S + k;
        let w = tvt_get(tvc_sval(i, k));
        let u = tvc_rg[x];
        if u != TVT_ALL && w > u {
            let b = 0;
            while b < 64 && (w >> b) != 0 fuel 64 {
                b = b + 1;
            }
            // in steps, so a range settles in a few runs
            if b < 6 {
                b = 6;
            } else if b < 8 {
                b = 8;
            } else if b < 16 {
                b = 16;
            } else if b < 32 {
                b = 32;
            } else {
                b = 64;
            }
            if b >= 64 {
                tvc_rg[x] = TVT_ALL;
            } else {
                tvc_rg[x] = (1 << b) - 1;
            }
            nd = nd + 1;
        }
        let lo = tvc_lo[x];
        if lo != 0 && w < lo {
            let p = 0;
            if w != 0 {
                p = 1;
            }
            tvc_lo[x] = p;
            nd = nd + 1;
        }
        k = k + 1;
    }
    let l = 0;
    while l < nm && l < TVC_M fuel TVC_M {
        let x = c * TVC_M + l;
        if tvc_minv[x] != 0 && tvt_get(tvc_mval(c, j, l)) != tvt_get(tvc_m0[x]) {
            tvc_minv[x] = 0;
            nd = nd + 1;
        }
        l = l + 1;
    }
    let r = tvc_ko_first(c);
    while r < tvc_nk && r < TVC_CORR fuel TVC_CORR {
        if tvc_kc[r] == c && tvc_ka[r] != 0 && tvt_get(tvc_sval(i, tvc_ks[r])) != tvt_get(tvc_mval(c, j, tvc_kl[r])) {
            tvc_ka[r] = 0;
            nd = nd + 1;
        }
        r = r + 1;
    }
    let q5 = 0;
    while q5 < tvc_nlit && q5 < TVC_LIT fuel TVC_LIT {
        if tvc_lc[q5] == c && tvc_la[q5] != 0 && (tvt_get(tvc_lt[q5]) != 0) != (tvc_lv[q5] != 0) {
            tvc_la[q5] = 0;
            nd = nd + 1;
        }
        q5 = q5 + 1;
    }
    let q = 0;
    while q < tvc_nr && q < TVC_REL fuel TVC_REL {
        if tvc_rc[q] == c && tvc_ra[q] != 0 {
            let f = tvt_get(tvc_sval(i, tvc_rf[q]));
            let v = tvt_get(tvc_sval(i, tvc_rk[q]));
            let f0 = tvt_get(tvc_t0(c, tvc_rf[q]));
            let k0 = tvt_get(tvc_t0(c, tvc_rk[q]));
            let bad = 0;
            if tvc_rsg[q] == 2 {
                bad = f < v;
            } else if tvc_rsg[q] == 0 {
                bad = wadd(f, v) != wadd(f0, k0);
            } else {
                bad = wsub(f, v) != wsub(f0, k0);
            }
            if bad {
                tvc_ra[q] = 0;
                nd = nd + 1;
            }
        }
        q = q + 1;
    }
    if nd != 0 {
        tvc_dirty[c] = 1;
    }
    if tl0tv_trace != 0 {
        put('d');
        put(' ');
        put_num(c);
        put(' ');
        put_num(nd);
        put('\n');
    }
    return nd;
}

// tl0tv/main.tl tl0tv_which for a model already in the terms' values.
@total fn tvc_whichv(nm: u64) -> u64 {
    let first = TVP_PATHS;
    let m = 0;
    while m < nm && m < TVP_PATHS fuel TVP_PATHS {
        let q = tl0tv_qm[m];
        if q != 0 {
            if first == TVP_PATHS {
                first = m;
            }
            if tvt_get(q) != 0 {
                return TVP_PATHS + m;
            }
        }
        m = m + 1;
    }
    return TVP_PATHS + first;
}

// tl0tv/main.tl tl0tv_pairs for a segment, with cut arrivals compared by
// the candidates, which a counterexample may drop: 0 every pair agrees,
// 1 a mismatch no candidate explains, 2 unknown.
@total fn tvc_pairs(asm: u64) -> u64 {
    let ns = tvp_np[0];
    let nm = tvp_np[1];
    let s = 0;
    while s < ns && s < TVP_PATHS fuel TVP_PATHS {
        let i = s;
        let ki = tvp_pk[i];
        let again = 1;
        let it = 0;
        while again != 0 && ki != TVP_UB && it < 4096 fuel 4096 {
            again = 0;
            it = it + 1;
            tl0tv_markpc(i, 1);
            let d = tvt_k(0);
            let m = 0;
            while m < nm && m < TVP_PATHS fuel TVP_PATHS {
                let j = TVP_PATHS + m;
                tl0tv_qm[m] = 0;
                let kj = tvp_pk[j];
                let h = 0;
                if ki == kj && (ki == TVP_TRAP || ki == TVP_EXIT) {
                    h = tl0tv_haltmis(i, j);
                }
                if !(ki == TVP_TRAP && kj == TVP_TRAP && h == 0) && !tl0tv_clash(j) {
                    tl0tv_npair = wadd(tl0tv_npair, 1);
                    if tl0tv_npair > TL0TV_PAIRMAX || tvt_full {
                        tl0tv_markpc(i, 0);
                        return 2;
                    }
                    let q = tl0tv_pcterm(j, tvt_k(1));
                    if ki == TVP_RET && kj == TVP_RET {
                        q = tvt_band(q, tl0tv_mismatch(i, j));
                    } else if h != 0 {
                        q = tvt_band(q, h);
                    } else if ki == TVP_CUT && kj == TVP_CUT {
                        q = tvt_band(q, tvc_cutmis(i, j));
                    }
                    if !(tvt_isk(q) && tvt_v(q) == 0) {
                        tl0tv_qm[m] = q;
                        d = tvt_bor(d, q);
                    }
                }
                m = m + 1;
            }
            tl0tv_markpc(i, 0);
            let q = tvt_band(tl0tv_pcterm(i, asm), d);
            if q == 0 {
                return 2;
            }
            if !(tvt_isk(q) && tvt_v(q) == 0) {
                tvc_tq = wadd(tvc_tq, 1);
                // a kept model (tl0tv/path.tl) that makes q true is a model
                // of q, used as the solver's would be
                let wit = tvp_mwit_upto(q, wsub(tvt_n, 1));
                let r = 1;
                if wit == 0 {
                    r = tvp_sat(q, TL0TV_QBUDGET);
                    if r == 1 {
                        tvp_mcap();
                    }
                }
                if r == 2 {
                    return 2;
                }
                if r == 1 {
                    let j = 0;
                    if wit != 0 {
                        j = tvc_whichv(nm);
                    } else {
                        j = tl0tv_which(nm);
                    }
                    // the model must make that pair's disjunct true
                    let ok = 0;
                    if j >= TVP_PATHS && j < 16384 {
                        let mq = tl0tv_qm[j - TVP_PATHS];
                        ok = mq != 0 && tvt_get(mq) != 0;
                    }
                    if tl0tv_trace != 0 {
                        put('h');
                        put(' ');
                        put_num(tvc_seg);
                        put(' ');
                        put_num(s);
                        put(' ');
                        put_num(ki);
                        put(' ');
                        put_num(wsub(j, TVP_PATHS));
                        put(' ');
                        put_num(tvp_pk[j & 16383]);
                        put(' ');
                        put_num(ok);
                        put(' ');
                        put_num(tvc_pcut[i]);
                        put('\n');
                    }
                    if tl0tv_trace != 0 && ki != TVP_CUT {
                        put('T');
                        put(' ');
                        put_num(tvp_ptk[i]);
                        put('\n');
                        tl0tv_trpc(i);
                    }
                    if ok == 0 || ki != TVP_CUT || j >= 16384 || tvp_pk[j & 16383] != TVP_CUT || tvc_drop(i, j) == 0 {
                        return 1;
                    }
                    again = 1;
                }
            }
        }
        // a path still dropping candidates when the count ran out
        if again != 0 && ki != TVP_UB {
            return 2;
        }
        s = s + 1;
    }
    return 0;
}

// One segment (from the entry or cut c): both sides' paths, the new cuts'
// machine side, their pairs. 0 every pair agrees, else why not.
@total fn tvc_segment(c: u64, fi: u64, start: u64, np: u64, asmf: u64) -> u64 {
    let asm0 = asmf;
    if c < TVC_N && tvc_rasm[c] != 0 {
        asm0 = tvt_band(asmf, tvc_rasm[c]);
    }
    tvc_seg = c;
    tvc_gen = wadd(tvc_gen, 1);
    tvp_reset();
    tvc_nsnap = 0;
    tvb_nq = 0;
    tvb_over = 0;
    tl0tv_npair = 0;
    tvp_asm = asm0;
    tvp_prune = 1;
    let w0 = tl0tv_side(0, fi, 0, np);
    if w0 != 0 {
        if tvc_dis_new != 0 {
            return 7;
        }
        return wadd(1000, w0);
    }
    let w1 = tl0tv_side(1, fi, start, np);
    if w1 != 0 {
        return wadd(2000, w1);
    }
    tvc_tp0 = wadd(tvc_tp0, tvp_np[0]);
    tvc_tp1 = wadd(tvc_tp1, tvp_np[1]);
    let asm = asm0;
    if tvp_facts != 0 {
        asm = tvt_band(asm, tvp_facts);
    }
    tvc_resolve(asm);
    tvc_grow();
    if tvc_why != 0 {
        return tvc_why;
    }
    let r = tvc_pairs(asm);
    if r != 0 {
        return r;
    }
    if tvb_over {
        return 2;
    }
    return 0;
}

@total fn tvc_reset_fn() -> u64 {
    tvc_n = 0;
    tvc_nmi = 0;
    tvc_nrec = 0;
    tvc_nk = 0;
    tvc_nr = 0;
    tvc_nlit = 0;
    tvc_why = 0;
    tvc_dis_new = 0;
    tvc_tp0 = 0;
    tvc_tp1 = 0;
    tvc_tq = 0;
    tvc_runs = 0;
    let c = 0;
    while c < TVC_N fuel TVC_N {
        tvc_dirty[c] = 0;
        tvc_mready[c] = 0;
        c = c + 1;
    }
    return 0;
}

// Cut mode for function fi (code at start, np parameters) under asm0:
// 0 validated, else why not (tl0tv then checks it the other ways).
@total fn tvc_run_all(fi: u64, start: u64, np: u64, asm0: u64) -> u64 {
    let r = tvc_segment(TVC_ENTRY, fi, start, np, asm0);
    if r != 0 {
        return r;
    }
    let n = 0;
    while n < TVC_RUNS fuel TVC_RUNS {
        // the first dirty cut whose machine side is known
        let c = 0;
        let unready = 0;
        while c < tvc_n && c < TVC_N && (tvc_dirty[c] == 0 || tvc_mready[c] == 0) fuel TVC_N {
            if tvc_dirty[c] != 0 {
                unready = 1;
            }
            c = c + 1;
        }
        if c >= tvc_n || c >= TVC_N {
            if unready != 0 {
                return 313;
            }
            return 0;
        }
        tvc_dirty[c] = 0;
        tvc_build(c);
        if tvc_why != 0 {
            return tvc_why;
        }
        r = tvc_segment(c, fi, start, np, asm0);
        tvc_runs = wadd(tvc_runs, 1);
        if r != 0 {
            return r;
        }
        n = n + 1;
    }
    return 314;
}

// Whether function fi's body, or a function it calls, has a while loop.
var tvc_seen: [u8; MAX_FN];
@total fn tvc_has_loop(fi: u64) -> u64 {
    let i = 0;
    while i < MAX_FN fuel MAX_FN {
        tvc_seen[i] = 0;
        i = i + 1;
    }
    return tvc_hl(256, fi);
}
@rec(256) fn tvc_hl(dep: u64, fi: u64) -> u64 {
    if dep == 0 || fi >= MAX_FN || tvc_seen[fi] != 0 {
        return 0;
    }
    tvc_seen[fi] = 1;
    let lb = t0_find_lb(fl_tok[fi]);
    let e = t0_block_end(lb);
    let t = lb;
    while t < e && t < MAX_TOK fuel MAX_TOK {
        if tvc_iskw(t, S_WHILE) {
            return 1;
        }
        if tvc_tkind(t) == TK_IDENT && tvc_isp(wadd(t, 1), P_LP) {
            let s = tvc_tval(t);
            if s < SYM_CAP && fn_def[s] != 0 {
                let f1 = tvh_fidx[s];
                if f1 != 0 && f1 <= MAX_FN && tvc_hl(dep - 1, f1 - 1) {
                    return 1;
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// Check function fi in cut mode (with its own resets of tl0tv's state):
// 0 validated, else why not.
@total fn tvc_check(fi: u64, start: u64, np: u64) -> u64 {
    tvc_ev_build();
    tvc_ndis = 0;
    let a = 0;
    while a < 8 fuel 8 {
        tvb_reset();
        tvt_reset();
        tvs_reset();
        tvp_reset();
        tvb_conflicts = 0;
        tvc_reset_fn();
        let asm = tvt_band(tvq_assume(fi), tl0tv_entry(fi, np));
        tvc_on = 1;
        let r = tvc_run_all(fi, start, np, asm);
        tvc_on = 0;
        tvc_seg = TVC_NONE;
        tvc_rp_on = 0;
        if r != 7 {
            return r;
        }
        a = a + 1;
    }
    return 7;
}

// ---- random tests: a concrete counterexample, when cut mode gave up ----

@total fn tvc_rand(seed: u64, k: u64) -> u64 {
    let h = tvc_mix(tvc_mix(seed, k), 0x5851f42d4c957f2d);
    h = tvc_mix(h, seed);
    let sel = h & 7;
    let v = h >> 8;
    if sel < 3 {
        return v % 19;
    }
    if sel == 3 {
        return 1 << (v & 63);
    }
    if sel == 4 {
        return v % 300;
    }
    if sel == 5 {
        return wsub(0, v % 8);
    }
    return h;
}

// Run both sides concretely on the inputs in tvt_cval and memory seeded by
// seed: 1 when their outcomes differ, 0 when they agree, 2 when a run did
// not finish.
@total fn tvc_conc(fi: u64, start: u64, np: u64, seed: u64) -> u64 {
    tvt_cmode = 1;
    tvp_conc = 1;
    tvp_prune = 0;
    tvp_cm_seed = seed;
    tvp_reset();
    tvp_cm_clear();
    tvp_side_begin();
    tvp_side = 0;
    tvq_run(fi);
    tvp_cm_clear();
    tvp_side_begin();
    tvp_side = 1;
    tvm_run(start, np);
    tvt_cmode = 0;
    tvp_conc = 0;
    tvp_cm_seed = 0;
    if tvp_np[0] != 1 || tvp_np[1] != 1 {
        return 2;
    }
    let i = 0;
    let j = TVP_PATHS;
    let ki = tvp_pk[i];
    let kj = tvp_pk[j];
    if ki == TVP_OOS || kj == TVP_OOS || ki == TVP_UB {
        return 2;
    }
    if ki != kj {
        return 1;
    }
    if ki == TVP_TRAP {
        return 0;
    }
    if tvp_pret[i] != tvp_pret[j] {
        return 1;
    }
    if ki == TVP_EXIT {
        return 0;
    }
    let ns = tvp_psn[i];
    if ns != tvp_psn[j] {
        return 1;
    }
    let k = 0;
    while k < ns && k < TVP_STRUN fuel TVP_STRUN {
        let x = wadd(tvp_pst[i], k);
        let y = wadd(tvp_pst[j], k);
        if x >= TVP_STPOOL || y >= TVP_STPOOL {
            return 2;
        }
        if tvp_spa[x] != tvp_spa[y] || tvp_spv[x] != tvp_spv[y] || tvp_sps[x] != tvp_sps[y] {
            return 1;
        }
        k = k + 1;
    }
    if tvp_pconv[j] != tvt_k(1) || tvp_pcy[i] != tvp_pcy[j] {
        return 1;
    }
    return 0;
}

var tvc_cex_seed: u64;
// Random tests of function fi: inputs that satisfy its contract (a model
// of its assumptions with as many parameters as they allow pinned to a
// random value), memory a hash of each address; 1 when one shows the two
// sides differ (the parameters left in tvt_cval, the runs in path 0 of each
// side).
@total fn tvc_refute(fi: u64, start: u64, np: u64) -> u64 {
    let t = 0;
    while t < TVC_TESTS fuel TVC_TESTS {
        tvb_reset();
        tvt_reset();
        tvs_reset();
        tvp_reset();
        tvb_nq = 0;
        tvb_over = 0;
        let seed = wadd(t, 1);
        let asm = tvt_band(tvq_assume(fi), tl0tv_entry(fi, np));
        let keep = np;
        if keep > 64 {
            keep = 64;
        }
        let r = 0;
        let tries = 0;
        while tries < 66 fuel 66 {
            let q = asm;
            let k = 0;
            while k < keep && k < 64 fuel 64 {
                q = tvt_band(q, tvt_eq(tvt_var(k), tvt_k(tvc_rand(seed, k))));
                k = k + 1;
            }
            r = tvb_sat(q, 20000);
            if r == 1 || keep == 0 {
                break;
            }
            keep = keep - 1;
            tries = tries + 1;
        }
        if r == 1 {
            let id = 0;
            while id < 96 fuel 96 {
                let v = tvt_var(id);
                let x = 0;
                if v < TVT_CAP && tvb_base[v] != 0 {
                    x = tvb_value(v);
                }
                tvt_cval[id] = x;
                id = id + 1;
            }
            let cr = tvc_conc(fi, start, np, seed);
            if tl0tv_trace != 0 {
                put('t');
                put(' ');
                put_num(seed);
                put(' ');
                put_num(cr);
                put(' ');
                put_num(tvp_pk[0]);
                put(' ');
                put_num(tvp_pk[TVP_PATHS]);
                put(' ');
                tvt_print_d(3, tvp_pret[0]);
                put(' ');
                tvt_print_d(3, tvp_pret[TVP_PATHS]);
                put('\n');
                flush();
            }
            if cr == 1 {
                tvc_cex_seed = seed;
                return 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

// Print the random test's counterexample (after "tl0tv: NAME").
@total fn tvc_print_cex(np: u64) -> u64 {
    tl0tv_p(2);
    let k = 0;
    while k < np && k < 64 fuel 64 {
        tl0tv_put(' ');
        tl0tv_put('v');
        tl0tv_putn(k);
        tl0tv_put('=');
        tl0tv_puth(tvt_cval[k]);
        k = k + 1;
    }
    let i = 0;
    let j = TVP_PATHS;
    tl0tv_put(':');
    tl0tv_put(' ');
    tl0tv_p(23);
    tl0tv_kind2(tvp_pk[i], tvp_ptk[i]);
    if tvp_pk[i] == TVP_RET || tvp_pk[i] == TVP_EXIT {
        tl0tv_put(' ');
        tl0tv_puth(tvt_v(tvp_pret[i]));
    }
    tl0tv_put(',');
    tl0tv_put(' ');
    tl0tv_p(24);
    tl0tv_kind(tvp_pk[j]);
    if tvp_pk[j] == TVP_RET || tvp_pk[j] == TVP_EXIT {
        tl0tv_put(' ');
        tl0tv_puth(tvt_v(tvp_pret[j]));
    }
    tl0tv_p(20);
    tl0tv_put(' ');
    tl0tv_put('(');
    tl0tv_put('t');
    tl0tv_put('e');
    tl0tv_put('s');
    tl0tv_put('t');
    tl0tv_put(' ');
    tl0tv_putn(tvc_cex_seed);
    tl0tv_put(')');
    tl0tv_put('\n');
    return 0;
}

// ", N loop cuts" after a validated function's counts.
var tvc_tx: [u8; 16] = ", loop cuts ";
@total fn tvc_put_cuts(n: u64) -> u64 {
    tl0tv_put(',');
    tl0tv_put(' ');
    tl0tv_putn(n);
    let i = 1;
    while i < 11 fuel 16 {
        tl0tv_put(tvc_tx[i]);
        i = i + 1;
    }
    return 0;
}

// tl0tv NAME= dump: the code of [st, en) as hex, then each loop body's
// offset in it.
@total fn tvc_hexd(d: u64) -> u64 {
    if d < 10 {
        put(48 + d);
    } else if d < 16 {
        put(87 + d);
    }
    return 0;
}
@total fn tvc_dump(st: u64, en: u64) -> u64 {
    tvc_ev_build();
    let p = st;
    while p < en && p < ASM_CAP fuel ASM_CAP {
        let b = asm_code[p];
        tvc_hexd(b >> 4);
        tvc_hexd(b & 15);
        p = p + 1;
    }
    put('\n');
    p = st;
    while p < en && p < ASM_CAP fuel ASM_CAP {
        let t = tvc_ev_tok(p);
        if t != 0 {
            put('L');
            put(' ');
            put_num(wsub(p, st));
            put(' ');
            put_num(t);
            put('\n');
        }
        p = p + 1;
    }
    flush();
    return 0;
}

// A T0 that is another cut's start value (a fresh input of class x of cut
// p) starts with the range that class's least source slot stands at there.
@total fn tvc_var_rng(x: u64, t: u64) -> u64 {
    if x >= 8192 || tvt_op(t) != TO_VAR {
        return 0;
    }
    let id = tvt_v(t);
    if id < TVC_VAR0 {
        return 0;
    }
    let r = id - TVC_VAR0;
    let p = r / 1024;
    let k = r % 1024;
    if p >= TVC_N || k >= tvc_ns(p) || k >= TVC_S {
        return 0;
    }
    let q = p * TVC_S + k;
    tvc_rg[x] = tvc_rg[q];
    tvc_lo[x] = tvc_lo[q];
    return 0;
}
