// tl0tv/path.tl: the paths of one side of a tl0tv check (the tl0 source or the
// machine code), enumerated depth first by running the side again with a
// prefix of fork decisions fixed (as tv0 does): each run follows the
// decisions recorded so far, takes 0 at every new fork, and records the
// condition and the decision in its path condition; after the run the last
// 0 decision becomes 1 and the decisions after it are dropped. A fork whose
// condition is a constant, or a condition (or its negation) the path has
// already decided, takes no decision. So every run is one path, the paths
// of a side partition its inputs, and a side's runs end when no 0 decision
// is left or a budget is spent (out of scope).
//
// A run records its stores to memory (tvp_store: address, value, size; the
// number of stores so far is the memory version a load reads, tvp_ver) and
// ends with an outcome (tvp_end): it returned a value, trapped (tl0's one
// trap), faulted (the machine divided by zero) or went out of scope (an
// operation tl0tv does not model; tvp_why says which).

const TVP_DEC = 4096;
const TVP_PATHS = 8192;
// paths one side may take before its function is out of scope
const TVP_SIDE_MAX = 2048;
const TVP_PCRUN = 2048;
const TVP_STRUN = 512;
const TVP_PCPOOL = 2097152;
const TVP_STPOOL = 1048576;

const TVP_RET = 1;
const TVP_TRAP = 2;
const TVP_OOS = 3;
const TVP_FAULT = 4;
const TVP_EXIT = 5;
// the source broke a callee's unchecked contract: nothing to compare
const TVP_UB = 6;
// the run reached a loop's cut point (tl0tv/cut.tl): its state is the
// path's snapshot, compared with the cut's candidate invariants
const TVP_CUT = 7;
const TVP_PBUDGET = 20000;

var tvp_dec: [u8; TVP_DEC];
var tvp_ndec: u64;
var tvp_nfix: u64;

// The trap kind a source run halted with (tl0tv/src.tl tvq_chk).
var tvp_tkind: u64;

// The current run: its path condition (term, decision) and stores.
var tvp_pct: [u64; TVP_PCRUN];
var tvp_pcv: [u8; TVP_PCRUN];
var tvp_npc: u64;
var tvp_sta: [u64; TVP_STRUN];
var tvp_stv: [u64; TVP_STRUN];
var tvp_sts: [u64; TVP_STRUN];
var tvp_nst: u64;
// Why the run went out of scope (0: it did not) and where.
var tvp_why: u64;
var tvp_why_at: u64;

// The finished paths of side 0 (source) and side 1 (machine code): path p
// of side s is index s * TVP_PATHS + p.
var tvp_pk: [u8; 16384];
var tvp_pret: [u64; 16384];
var tvp_pconv: [u64; 16384];
var tvp_pcy: [u64; 16384];
var tvp_ptk: [u8; 16384];
var tvp_ppc: [u64; 16384];
var tvp_ppn: [u64; 16384];
var tvp_pst: [u64; 16384];
var tvp_psn: [u64; 16384];
var tvp_np: [u64; 2];
var tvp_poolt: [u64; TVP_PCPOOL];
var tvp_poolv: [u8; TVP_PCPOOL];
var tvp_npool: u64;
var tvp_spa: [u64; TVP_STPOOL];
var tvp_spv: [u64; TVP_STPOOL];
var tvp_sps: [u64; TVP_STPOOL];
var tvp_nspool: u64;
// A side ran past a budget or a table: its paths are incomplete.
var tvp_over: u64;

// What the checker assumes of global scalars (tl0c/safety.tl sf_ghi: a
// @range, a u8, or the bound inference found every store to keep): at
// address tvp_ga[h], loads of size tvp_gn[h] are at most tvp_gh[h]. The
// checker proves every store keeps it, so it holds in every memory
// version; tvp_ld adds it to tvp_facts for each load it makes.
const TVP_GCAP = 65536;
const TVP_GMASK = 65535;
var tvp_ga: [u64; TVP_GCAP];
var tvp_gh: [u64; TVP_GCAP];
var tvp_gn: [u8; TVP_GCAP];
var tvp_facts: u64;

@total fn tvp_gslot(a: u64) -> u64 {
    return (wmul(a, 0x9e3779b97f4a7c15) >> 40) & TVP_GMASK;
}

// Fill the table from the globals tl0c laid out (after its passes).
@total fn tvp_globals() -> u64 {
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if gv_def[s] != 0 {
            let t = gv_ty[s];
            if t < MAX_TY && (ty_kind[t] == TYK_U64 || ty_kind[t] == TYK_U8) {
                let n = 8;
                let top = TVT_ALL;
                if ty_kind[t] == TYK_U8 {
                    n = 1;
                    top = 255;
                }
                let hi = sf_ghi(s);
                let a = gv_addr[s];
                if hi < top && a != 0 {
                    let h = tvp_gslot(a);
                    let k = 0;
                    while k < TVP_GCAP && tvp_ga[h] != 0 && tvp_ga[h] != a fuel TVP_GCAP {
                        h = (h + 1) & TVP_GMASK;
                        k = k + 1;
                    }
                    if tvp_ga[h] == 0 || tvp_ga[h] == a {
                        tvp_ga[h] = a;
                        tvp_gh[h] = hi;
                        tvp_gn[h] = n;
                    }
                }
            }
        }
        s = s + 1;
    }
    return 0;
}

// A load of n bytes at a in memory version ver, with its global fact.
@total fn tvp_ld(n: u64, ver: u64, a: u64) -> u64 {
    if tvp_conc != 0 && tvt_isk(a) {
        return tvt_k(tvp_cm_rd(tvt_v(a), n));
    }
    let l = tvt_ld(n, ver, a);
    if tvt_isk(a) && l != 0 {
        let v = tvt_v(a);
        let h = tvp_gslot(v);
        let k = 0;
        while k < TVP_GCAP && tvp_ga[h] != 0 fuel TVP_GCAP {
            if tvp_ga[h] == v {
                if tvp_gn[h] == n {
                    let f = tvt_ule(l, tvt_k(tvp_gh[h]));
                    if tvp_facts == 0 {
                        tvp_facts = f;
                    } else {
                        tvp_facts = tvt_band(tvp_facts, f);
                    }
                }
                return l;
            }
            h = (h + 1) & TVP_GMASK;
            k = k + 1;
        }
    }
    return l;
}

// Concrete memory (tvp_conc 1): bytes by address in an open-addressed
// table, 0 where never written; tl0tv fills it from a counterexample's
// model before running both sides on it.
const TVP_CMCAP = 65536;
const TVP_CMMASK = 65535;
var tvp_conc: u64;
var tvp_cma: [u64; TVP_CMCAP];
var tvp_cmv: [u8; TVP_CMCAP];
var tvp_cmu: [u8; TVP_CMCAP];

@total fn tvp_cm_clear() -> u64 {
    let i = 0;
    while i < TVP_CMCAP fuel TVP_CMCAP {
        tvp_cmu[i] = 0;
        i = i + 1;
    }
    return 0;
}
@total fn tvp_cm_slot(a: u64) -> u64 {
    let h = (wmul(a, 0x9e3779b97f4a7c15) >> 40) & TVP_CMMASK;
    let k = 0;
    while k < TVP_CMCAP && tvp_cmu[h] != 0 && tvp_cma[h] != a fuel TVP_CMCAP {
        h = (h + 1) & TVP_CMMASK;
        k = k + 1;
    }
    return h;
}
@total fn tvp_cm_rd(a: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n && i < 8 fuel 8 {
        let h = tvp_cm_slot(wadd(a, i));
        if tvp_cmu[h] != 0 {
            v = v | (tvp_cmv[h] << (8 * i));
        } else if tvp_cm_seed != 0 {
            v = v | (tvp_cm_byte(wadd(a, i)) << (8 * i));
        }
        i = i + 1;
    }
    return v;
}
// Random tests (tl0tv/cut.tl tvc_refute): a byte never written is a hash
// of its address and the test's seed (0 when tvp_cm_seed is 0), except
// the bytes of a global scalar the checker bounds, which hold 0, the
// bound or a hash below it, so the bound holds.
var tvp_cm_seed: u64;
@total fn tvp_cm_byte(a: u64) -> u64 {
    let b = 0;
    while b < 8 fuel 8 {
        if a >= b {
            let g = a - b;
            let h = tvp_gslot(g);
            let k = 0;
            while k < 64 && tvp_ga[h] != 0 fuel 64 {
                if tvp_ga[h] == g && tvp_gn[h] > b {
                    let x = wmul(wadd(g, wmul(tvp_cm_seed, 0xbf58476d1ce4e5b9)), 0x9e3779b97f4a7c15);
                    let hi = tvp_gh[h];
                    let v = 0;
                    if (x & 3) == 1 {
                        v = hi;
                    } else if (x & 3) >= 2 && hi < 0xffffffffffffffff {
                        v = (x >> 8) % (hi + 1);
                    }
                    return (v >> (8 * b)) & 255;
                }
                h = (h + 1) & TVP_GMASK;
                k = k + 1;
            }
        }
        b = b + 1;
    }
    // per 8-byte word: zero, a small number or random bytes, so loads
    // meet zeros and equal values often
    let x = wmul(wadd(a >> 3, wmul(tvp_cm_seed, 0x9e3779b97f4a7c15)), 0xbf58476d1ce4e5b9);
    x = x ^ (x >> 31);
    x = wmul(x, 0x94d049bb133111eb);
    x = x ^ (x >> 29);
    let kind = x & 3;
    if kind == 0 {
        return 0;
    }
    if kind == 1 {
        if (a & 7) == 0 {
            return (x >> 8) % 5;
        }
        return 0;
    }
    let y = wmul(wadd(x, a & 7), 0x9e3779b97f4a7c15);
    return (y >> 40) & 255;
}
// A write of n bytes of v at a (keep 1: an initial byte, not over one
// already there).
@total fn tvp_cm_put(a: u64, v: u64, n: u64, keep: u64) -> u64 {
    let i = 0;
    while i < n && i < 8 fuel 8 {
        let h = tvp_cm_slot(wadd(a, i));
        if !(keep != 0 && tvp_cmu[h] != 0) {
            tvp_cma[h] = wadd(a, i);
            tvp_cmv[h] = (v >> (8 * i)) & 255;
            tvp_cmu[h] = 1;
        }
        i = i + 1;
    }
    return 0;
}
@total fn tvp_cm_wr(a: u64, v: u64, n: u64) -> u64 {
    return tvp_cm_put(a, v, n, 0);
}

// Pruning at forks: the assumptions of the function being checked, so a
// fork that the path condition (with them and the facts so far) already
// decides takes no decision (tl0tv/blast.tl answers).
var tvp_asm: u64;
var tvp_prune: u64;
// The side being run, and the paths it may enumerate before forks prune.
@range(2) var tvp_side: u64;
const TVP_PRUNE_AFTER = 48;
// forks pruning may ask the solver about, per function
const TVP_PQMAX = 20000;
var tvp_npq: u64;
var tvp_nprune: u64;

// What pruning answered for fork condition c under path condition pc (both
// hash-consed terms, so a run that replays a prefix asks the same pair):
// tvp_pm_get gives the answer (0, 1 or 2) or 3 when it was not asked. Each
// run replays the decisions of the one before it, so without this every
// fork of the replayed prefix went to the solver again on every run.
const TVP_PMCAP = 65536;
const TVP_PMMASK = 65535;
var tvp_pmp: [u64; TVP_PMCAP];
var tvp_pmc: [u64; TVP_PMCAP];
var tvp_pmv: [u8; TVP_PMCAP];
@total fn tvp_pm_slot(pc: u64, c: u64) -> u64 {
    return (wmul(wadd(wmul(pc, 0x9e3779b97f4a7c15), c), 0xbf58476d1ce4e5b9) >> 40) & TVP_PMMASK;
}
@total fn tvp_pm_get(pc: u64, c: u64) -> u64 {
    let h = tvp_pm_slot(pc, c);
    let k = 0;
    while k < 64 && tvp_pmp[h] != 0 fuel 64 {
        if tvp_pmp[h] == pc && tvp_pmc[h] == c {
            return tvp_pmv[h];
        }
        h = (h + 1) & TVP_PMMASK;
        k = k + 1;
    }
    return 3;
}
@total fn tvp_pm_put(pc: u64, c: u64, v: u64) -> u64 {
    let h = tvp_pm_slot(pc, c);
    let k = 0;
    while k < 64 fuel 64 {
        if tvp_pmp[h] == 0 {
            tvp_pmp[h] = pc;
            tvp_pmc[h] = c;
            tvp_pmv[h] = v & 3;
            return 0;
        }
        h = (h + 1) & TVP_PMMASK;
        k = k + 1;
    }
    return 0;
}
@total fn tvp_pm_reset() -> u64 {
    let h = 0;
    while h < TVP_PMCAP fuel TVP_PMCAP {
        tvp_pmp[h] = 0;
        h = h + 1;
    }
    return 0;
}

// The phase the solver (tl0tv/sat.tl tvs_encode) first gives each
// variable: 0 true, 1 false. Only the search reads it.
var tvs_pinit: u64;
const TVP_SAT0 = 4000;

// tvb_sat, the search restarted when it runs out of conflicts: a query the
// solver does not settle in TVP_SAT0 conflicts is asked again with the other
// first phase, then both again with four times the conflicts, up to budget.
// Each answer is tvb_sat's (a checked model or a checked proof); only how
// long the search takes to find one changes.
@total fn tvp_sat(q: u64, budget: u64) -> u64 {
    let b = TVP_SAT0;
    let r = 2;
    let k = 0;
    while k < 16 fuel 16 {
        if b > budget {
            b = budget;
        }
        tvs_pinit = k & 1;
        r = tvb_sat(q, b);
        // settled, or unknown for another reason than the conflicts
        if r != 2 || tvs_n_conflicts < b || (b >= budget && (k & 1) == 1) {
            break;
        }
        if (k & 1) == 1 {
            b = wmul(b, 4);
        }
        k = k + 1;
    }
    tvs_pinit = 0;
    return r;
}

// Models of satisfiable queries, kept to answer later ones: a query that
// one of them (an assignment of every input, completed with 0 and with loads
// made consistent) makes true is satisfiable, and needs no solve. They only
// ever stand for a solver's model (pruning acts on unsatisfiable answers
// alone, cut mode drops candidates a model breaks), so a model that misses
// changes nothing but time, and no proof rests on one.
const TVP_MK = 4;
const TVP_MLD = 16384;
const TVP_MLDM = 16383;
var tvp_mval: [u64; 4194304];
var tvp_mlen: [u64; TVP_MK];
var tvp_mnext: u64;
@capacity(TVP_MK, drop) var tvp_mcnt: u64;
var tvp_mla: [u64; TVP_MLD];
var tvp_mlo: [u64; TVP_MLD];
var tvp_mlv: [u64; TVP_MLD];
var tvp_mls: [u64; TVP_MLD];
var tvp_mstamp: u64;

// Keeps the last satisfiable solve's values of the inputs blasted so far.
@total fn tvp_mcap() -> u64 {
    let k = tvp_mnext;
    if k >= TVP_MK {
        k = 0;
    }
    let base = k * TVT_CAP;
    let n = tvt_n;
    let t = 1;
    while t < n && t < TVT_CAP fuel TVT_CAP {
        let op = tvt_op(t);
        if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
            tvp_mval[(base + t) & 4194303] = tvb_value(t);
        }
        t = t + 1;
    }
    tvp_mlen[k] = n;
    tvp_mnext = (k + 1) % TVP_MK;
    if tvp_mcnt < TVP_MK {
        tvp_mcnt = tvp_mcnt + 1;
    }
    return 0;
}

// Whether model k makes boolean term q true: every term up to q evaluated,
// inputs from the model (0 past it), each load given the value of the first
// load of its size, version and address (so equal loads read equal values).
@total fn tvp_mtry(k: u64, q: u64, upto: u64) -> u64 {
    if k >= TVP_MK || q >= TVT_CAP || q >= tvt_n || upto < q {
        return 0;
    }
    let st = wadd(tvp_mstamp, 1);
    tvp_mstamp = st;
    let base = k * TVT_CAP;
    let len = tvp_mlen[k];
    let t = 1;
    while t <= upto && t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        let op = tvt_op(t);
        let x = 0;
        if op == TO_K {
            x = tvt_v(t);
        } else if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
            if t < len {
                x = tvp_mval[(base + t) & 4194303];
            }
            if op != TO_VAR {
                let a = tvt_get(tvt_a(t));
                let key = op | (tvt_v(t) << 8);
                let h = (wmul(wadd(wmul(a, 0x9e3779b97f4a7c15), key), 0xbf58476d1ce4e5b9) >> 40) & TVP_MLDM;
                let found = 0;
                let p = 0;
                while p < 64 && found == 0 fuel 64 {
                    if tvp_mls[h] != st {
                        tvp_mls[h] = st;
                        tvp_mla[h] = a;
                        tvp_mlo[h] = key;
                        tvp_mlv[h] = x;
                        found = 1;
                    } else if tvp_mla[h] == a && tvp_mlo[h] == key {
                        x = tvp_mlv[h];
                        found = 1;
                    }
                    h = (h + 1) & TVP_MLDM;
                    p = p + 1;
                }
                if found == 0 {
                    return 0;
                }
                if op == TO_LD8 {
                    x = x & 255;
                }
            }
        } else {
            x = tvt_fold(op, tvt_get(tvt_a(t)), tvt_get(tvt_b(t)), tvt_get(tvt_c(t)));
        }
        tvt_set(t, x);
        t = t + 1;
    }
    return tvt_get(q) != 0;
}

// Whether a kept model makes q true (newest first); every term up to upto
// keeps its value under that model (tvt_get).
@total fn tvp_mwit(q: u64) -> u64 {
    return tvp_mwit_upto(q, q);
}
@total fn tvp_mwit_upto(q: u64, upto: u64) -> u64 {
    if tvt_isk(q) {
        return tvt_v(q) != 0;
    }
    let i = 0;
    let n = tvp_mcnt;
    while i < n && i < TVP_MK fuel TVP_MK {
        let k = (tvp_mnext + TVP_MK - 1 - i) % TVP_MK;
        if tvp_mtry(k, q, upto) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The path condition so far, with the assumptions and facts, as a term.
@total fn tvp_pcterm() -> u64 {
    let a = tvt_k(1);
    if tvp_asm != 0 {
        a = tvp_asm;
    }
    if tvp_facts != 0 {
        a = tvt_band(a, tvp_facts);
    }
    let i = 0;
    let n = tvp_npc;
    while i < n && i < TVP_PCRUN fuel TVP_PCRUN {
        let c = tvp_pct[i];
        if tvp_pcv[i] == 0 {
            c = tvt_bnot(c);
        }
        a = tvt_band(a, c);
        i = i + 1;
    }
    return a;
}

@total fn tvp_reset() -> u64 {
    tvp_pm_reset();
    tvp_mcnt = 0;
    tvp_mnext = 0;
    tvp_npq = 0;
    tvp_facts = 0;
    tvp_np[0] = 0;
    tvp_np[1] = 0;
    tvp_npool = 0;
    tvp_nspool = 0;
    tvp_over = 0;
    return 0;
}

// Before a side's first run.
@total fn tvp_side_begin() -> u64 {
    tvp_ndec = 0;
    tvp_nfix = 0;
    return 0;
}

@total fn tvp_run_begin() -> u64 {
    tvp_ndec = 0;
    tvp_npc = 0;
    tvp_nst = 0;
    tvp_vbase = 0;
    tvp_why = 0;
    tvp_why_at = 0;
    tvp_tkind = 0;
    tvc_run_begin();
    return 0;
}

// Give up on this run: an operation out of tl0tv's scope (why, at).
@total fn tvp_oos(why: u64, at: u64) -> u64 {
    if tvp_why == 0 {
        tvp_why = why;
        tvp_why_at = at;
    }
    return 0;
}

// The decision already recorded on this path for condition c, or 2.
@total fn tvp_known(c: u64) -> u64 {
    let neg = 0;
    let x = c;
    // c is x ^ 1 for a boolean x: look x up and flip it.
    if tvt_op(c) == TO_XOR && tvt_is1(tvt_b(c)) && tvt_isbool(tvt_a(c)) {
        x = tvt_a(c);
        neg = 1;
    }
    let i = 0;
    let n = tvp_npc;
    while i < n && i < TVP_PCRUN fuel TVP_PCRUN {
        if tvp_pct[i] == x {
            return tvp_pcv[i] ^ neg;
        }
        i = i + 1;
    }
    return 2;
}

// The branch a run takes on boolean condition c (1 when c holds). In cut
// mode (tl0tv/cut.tl) a run that starts at a loop's cut point first
// replays the forks that led there, and every result is logged.
@total fn tvp_fork(c: u64) -> u64 {
    if c == 0 {
        tvp_oos(1, 0);
        return 0;
    }
    if tvc_rp_on != 0 {
        return tvc_fork_replay();
    }
    let d = tvp_fork1(c);
    tvc_fork_log(d);
    return d;
}
@total fn tvp_fork1(c: u64) -> u64 {
    if tvt_isk(c) {
        return tvt_v(c) != 0;
    }
    let kd = tvp_known(c);
    if kd != 2 {
        return kd;
    }
    let k = tvp_ndec;
    if k >= TVP_DEC || tvp_npc >= TVP_PCRUN {
        tvp_oos(2, 0);
        return 0;
    }
    // Every fork the path has not decided takes a slot of tvp_dec, a forced
    // one too (2 | its side: never flipped), so a run that replays a prefix
    // meets each recorded result at its own fork: when pruning starts (after
    // TVP_PRUNE_AFTER paths) a fork of the prefix that was a decision stays
    // one, rather than being forced and shifting the decisions after it onto
    // the wrong forks (which skipped paths).
    let d = 0;
    if k < tvp_nfix {
        d = tvp_dec[k] & 1;
    } else {
        tvp_dec[k] = 0;
        if tvp_prune != 0 && tvp_conc == 0 && tvp_np[tvp_side] >= TVP_PRUNE_AFTER {
            // a side the path condition rules out: no decision, kept as a fact
            let pc = tvp_pcterm();
            let forced = tvp_pm_get(pc, c);
            if forced == 3 && tvp_npq < TVP_PQMAX {
                // pruning's solver calls have their own budget: past it forks
                // just fork, and the function's queries keep theirs
                let nq = tvb_nq;
                forced = 2;
                tvp_npq = wadd(tvp_npq, 1);
                // a side an earlier model already satisfies needs no solve
                let q1 = tvt_band(pc, c);
                if tvp_mwit(q1) == 0 {
                    let r1 = tvp_sat(q1, TVP_PBUDGET);
                    if r1 == 0 {
                        forced = 0;
                    } else if r1 == 1 {
                        tvp_mcap();
                    }
                }
                if forced == 2 {
                    let q0 = tvt_band(pc, tvt_bnot(c));
                    if tvp_mwit(q0) == 0 {
                        let r0 = tvp_sat(q0, TVP_PBUDGET);
                        if r0 == 0 {
                            forced = 1;
                        } else if r0 == 1 {
                            tvp_mcap();
                        }
                    }
                }
                tvb_nq = nq;
                tvp_pm_put(pc, c, forced);
            }
            if forced == 0 || forced == 1 {
                tvp_dec[k] = 2 | forced;
                d = forced;
                tvp_nprune = wadd(tvp_nprune, 1);
            }
        }
    }
    tvp_ndec = k + 1;
    let j = tvp_npc;
    tvp_pct[j] = c;
    tvp_pcv[j] = d & 1;
    tvp_npc = j + 1;
    return d & 1;
}

// After a run: the next decision prefix (1), or none is left (0).
@total fn tvp_next() -> u64 {
    let k = tvp_ndec;
    if k > TVP_DEC {
        return 0;
    }
    while k > 0 fuel TVP_DEC {
        k = k - 1;
        if tvp_dec[k] == 0 {
            tvp_dec[k] = 1;
            tvp_nfix = k + 1;
            return 1;
        }
    }
    return 0;
}

// The memory version a load reads: the stores so far, after the version
// the run started from (0 at the function's entry; a cut point's own
// version, tl0tv/cut.tl, when the run starts there).
var tvp_vbase: u64;
@total fn tvp_ver() -> u64 {
    return wadd(tvp_vbase, tvp_nst);
}

// A store of size n (8 or 1) of value v at address a.
@total fn tvp_store(a: u64, v: u64, n: u64) -> u64 {
    if tvp_conc != 0 && tvt_isk(a) && tvt_isk(v) && n <= 8 {
        tvp_cm_wr(tvt_v(a), tvt_v(v), n);
    }
    let j = tvp_nst;
    if j >= TVP_STRUN {
        tvp_oos(3, 0);
        return 0;
    }
    tvp_sta[j] = a;
    tvp_stv[j] = v;
    tvp_sts[j] = n;
    tvp_nst = j + 1;
    return 0;
}

// An effect: syscall nr (a number) with arguments a .. f (write, 1, and
// madvise, 28, read only a .. c), as three records of size TVP_EV + nr
// among the stores, compared in order with them (tl0tv/main.tl), and a
// new memory version after it (the kernel may write memory). Its answer
// is write's length c (lean/Tl0/Semantics.lean: the kernel takes every
// byte), else an input of its own, tvp_evid, numbered by the version it
// was made at (so the same on both sides of a pair whose records agree);
// tvp_evid + 1 and + 2 are free for the machine's rcx and r11.
const TVP_EV = 16;
var tvp_evid: u64;
@total fn tvp_event(nr: u64, a: u64, b: u64, c: u64, d: u64, e: u64, f: u64) -> u64 {
    tvp_evid = 0x4000000000000000 | (tvp_ver() << 2);
    if tvp_side == 1 {
        tl0tv_evpos(tvm_pc);
    }
    let z = tvt_k(0);
    let r3 = nr == 1 || nr == 28;
    let sz = wadd(TVP_EV, nr);
    tvp_store(a, b, sz);
    if r3 {
        tvp_store(c, z, sz);
        tvp_store(z, z, sz);
        if nr == 1 {
            return c;
        }
    } else {
        tvp_store(c, d, sz);
        tvp_store(e, f, sz);
    }
    return tvt_var(tvp_evid);
}

// The run ends on side s with outcome kind (TVP_*), its return value and,
// for the machine, the term that its calling convention held.
// The carry state at entry: r11, which holds 0 or 1 in a program that
// uses adc, sbb or carry (tl0c keeps the carry there and no local in it),
// else an ordinary register the function must give back.
@total fn tvp_cy0() -> u64 {
    if cy_used != 0 {
        return tvt_and(tvt_var(64 + 11), tvt_k(1));
    }
    return tvt_var(64 + 11);
}

// The carry state a run ends with.
var tvp_cy: u64;

@total fn tvp_end(s: u64, kind: u64, ret: u64, conv: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    tvc_end_check(s);
    let p = tvp_np[s];
    let npc = tvp_npc;
    let nst = tvp_nst;
    if p >= TVP_PATHS || npc > TVP_PCRUN || nst > TVP_STRUN || tvp_npool > TVP_PCPOOL - npc || tvp_nspool > TVP_STPOOL - nst {
        tvp_over = 1;
        return 0;
    }
    let k = kind;
    if tvp_why != 0 {
        k = TVP_OOS;
    }
    let i = s * TVP_PATHS + p;
    tvp_pk[i] = k & 255;
    tvp_pret[i] = ret;
    tvp_pconv[i] = conv;
    tvp_pcy[i] = tvp_cy;
    tvp_ptk[i] = tvp_tkind & 255;
    tvp_ppc[i] = tvp_npool;
    tvp_ppn[i] = npc;
    tvp_pst[i] = tvp_nspool;
    tvp_psn[i] = nst;
    let j = 0;
    while j < npc && j < TVP_PCRUN fuel TVP_PCRUN {
        let q = tvp_npool;
        if q >= TVP_PCPOOL {
            return 0;
        }
        tvp_poolt[q] = tvp_pct[j];
        tvp_poolv[q] = tvp_pcv[j];
        tvp_npool = q + 1;
        j = j + 1;
    }
    j = 0;
    while j < nst && j < TVP_STRUN fuel TVP_STRUN {
        let q = tvp_nspool;
        if q >= TVP_STPOOL {
            return 0;
        }
        tvp_spa[q] = tvp_sta[j];
        tvp_spv[q] = tvp_stv[j];
        tvp_sps[q] = tvp_sts[j];
        tvp_nspool = q + 1;
        j = j + 1;
    }
    tvc_end_path(i, k);
    tvp_np[s] = p + 1;
    return 0;
}
