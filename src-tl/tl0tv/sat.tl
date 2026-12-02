// tl0tv/sat.tl: the SAT backend of tl0tv, the translation validator that proves
// bitvector equivalences. The caller bit-blasts its terms into an and-inverter
// graph (AIG) with tvs_input, tvs_and and the gates built from it, and asks
// tvs_solve whether some assignment of the inputs makes a literal true.
//
// A literal is 2 * node + negated. Node 0 is the constant false, so literal
// 0 (TVS_FALSE) is false and 1 (TVS_TRUE) is true. An input node has fanins
// 0, 0; an AND node has two fanin literals, never constants, kept ordered
// (a < b) and hash-consed, so building the same gate twice returns the same
// node. Nodes are numbered in creation order, so fanins come before gates.
//
// tvs_solve(root, conflicts) encodes the cone of influence of root by Tseitin
// (three clauses per AND gate and root as a unit clause) and runs a CDCL solver
// over it: two watched literals with blockers (binary clauses propagate from the
// watch entry alone), first-UIP learning with recursive minimization,
// non-chronological backjumping, VSIDS (decay 29/30) on a heap, phase saving
// (first tvs_pinit, 0 true), Luby restarts (100 conflicts a unit) and deletion of
// half the learned clauses by LBD every 2,000 + 300k conflicts. It answers 1 SAT,
// 0 UNSAT, 2 unknown (out of conflicts or a table full) or 3 (a check failed: a
// solver bug, treat as unknown). The solver is not trusted: a SAT answer is
// checked by evaluating the AIG under the model (tvs_model), an UNSAT answer by
// tvs_check, a separate RUP checker that rebuilds the clauses from the AIG and
// replays the solver's proof (each learned clause and each deletion, in order).
//
// Each solve starts from scratch; the AIG stays until tvs_reset. Tables are
// fixed global arrays (4M nodes, 128M clause words, 64M proof words, 64M
// checker literals, 16M checker clauses): when the AIG is full, building
// returns TVS_FALSE and marks it broken, and tvs_solve answers 2 until the
// next tvs_reset; a solve that fills a table answers 2. Arrays are reached
// through masks or guards, so every index is proven in range.

const TVS_FALSE = 0;
const TVS_TRUE = 1;

const TVS_NCAP = 4194304;       // AIG nodes; also solver and checker variables
const TVS_NMASK = 4194303;
const TVS_LCAP = 8388608;       // literals, two per node
const TVS_LMASK = 8388607;
const TVS_LCAP2 = 8388610;
const TVS_HCAP = 8388608;       // structural hash cells, at most half live
const TVS_HMASK = 8388607;
const TVS_MCAP = 134217728;     // solver clause arena words
const TVS_MMASK = 134217727;
const TVS_MTOP = 130023416;     // arena top past which no clause is added
const TVS_WCAP = 134217728;     // watch pool words
const TVS_WMASK = 134217727;
const TVS_WTOP = 100663296;     // pool top past which no list grows
const TVS_WLMAX = 16777215;     // longest watch list
const TVS_PCAP = 67108864;      // lemma log words
const TVS_PTOP = 62914558;      // log top past which no lemma is logged
const TVS_PMASK = 67108863;
const TVS_KCAP = 67108864;      // checker literal slots
const TVS_KMASK = 67108863;
const TVS_CCAP = 16777216;      // checker clauses
const TVS_CMASK = 16777215;
const TVS_RCAP = 4194304;       // learned clauses the solver may delete
const TVS_GMASK = 1099511627775;
const TVS_W32 = 4294967295;
const TVS_A61 = 2305843009213693951;
const TVS_AMAX = 1152921504606846976;
const TVS_FUEL = 4611686018427387904;
const TVS_LEARNT = 281474976710656;    // clause meta bit 48: learned
const TVS_DEL = 562949953421312;       // clause meta bit 49: deleted
const TVS_LOGDEL = 4611686018427387904; // log word bit 62: a deletion
const TVS_BIN = 9223372036854775808;    // watch entry bit 63: a binary clause

// Statistics: tvs_n_nodes is the AIG's size, the rest are of the last solve.
@capacity(TVS_NCAP, drop) var tvs_n_nodes: u64;
var tvs_n_vars: u64;
var tvs_n_clauses: u64;
var tvs_n_conflicts: u64;
var tvs_n_lemmas: u64;
// Test hook: when nonzero, tvs_solve flips the first literal of lemma
// tvs_corrupt - 1 in the log before checking an UNSAT answer, so a test can
// show that the checker rejects a bad proof.
var tvs_corrupt: u64;

// ---- The AIG ----

var tvs_fa: [u64; TVS_NCAP];
var tvs_fb: [u64; TVS_NCAP];
// Hash cells, gen << 22 | node. A cell is live only under the current gen,
// so tvs_reset empties the table by bumping gen (2^40 resets before reuse).
var tvs_ht: [u64; TVS_HCAP];
var tvs_gen: u64;
var tvs_broken: u64;    // a table filled or a bad literal came in

var tvs_mok: u64;       // tvs_mv holds the last model, for nodes below tvs_mvn
var tvs_mvn: u64;
var tvs_mv: [u8; TVS_NCAP];

fn tvs_reset() -> u64 {
    tvs_gen = wadd(tvs_gen, 1) & TVS_GMASK;
    tvs_n_nodes = 1;
    tvs_broken = 0;
    tvs_mok = 0;
    tvs_n_vars = 0;
    tvs_n_clauses = 0;
    tvs_n_conflicts = 0;
    tvs_n_lemmas = 0;
    return 0;
}

fn tvs_input() -> u64 {
    let n = tvs_n_nodes;
    if n == 0 {
        n = 1;
    }
    if n >= TVS_NCAP {
        tvs_broken = 1;
        return TVS_FALSE;
    }
    tvs_fa[n] = 0;
    tvs_fb[n] = 0;
    tvs_n_nodes = n + 1;
    return 2 * n;
}

fn tvs_not(a: u64) -> u64 {
    return a ^ 1;
}

fn tvs_and(a: u64, b: u64) -> u64 {
    let n = tvs_n_nodes;
    if n == 0 {
        n = 1;
    }
    if a >= 2 * n || b >= 2 * n {
        tvs_broken = 1;
        return TVS_FALSE;
    }
    let x = a;
    let y = b;
    if x > y {
        x = b;
        y = a;
    }
    if x == TVS_FALSE {
        return TVS_FALSE;
    }
    if x == TVS_TRUE || x == y {
        return y;
    }
    if (x ^ 1) == y {
        return TVS_FALSE;
    }
    let g = tvs_gen & TVS_GMASK;
    let h = ((wmul(x, 0x9e3779b97f4a7c15) ^ wmul(y, 0xc4ceb9fe1a85ec53)) >> 41) & TVS_HMASK;
    let k = 0;
    while k < TVS_HCAP fuel TVS_HCAP {
        let e = tvs_ht[h];
        let m = e & TVS_NMASK;
        if (e >> 22) != g || m == 0 {
            break;
        }
        if tvs_fa[m] == x && tvs_fb[m] == y {
            return 2 * m;
        }
        h = (h + 1) & TVS_HMASK;
        k = k + 1;
    }
    if k >= TVS_HCAP || n >= TVS_NCAP {
        tvs_broken = 1;
        return TVS_FALSE;
    }
    tvs_fa[n] = x;
    tvs_fb[n] = y;
    tvs_ht[h] = (g << 22) | n;
    tvs_n_nodes = n + 1;
    return 2 * n;
}

fn tvs_or(a: u64, b: u64) -> u64 {
    return tvs_and(a ^ 1, b ^ 1) ^ 1;
}

fn tvs_xor(a: u64, b: u64) -> u64 {
    return tvs_or(tvs_and(a, b ^ 1), tvs_and(a ^ 1, b));
}

fn tvs_xnor(a: u64, b: u64) -> u64 {
    return tvs_xor(a, b) ^ 1;
}

fn tvs_mux(s: u64, t: u64, e: u64) -> u64 {
    if t == e {
        return t;
    }
    return tvs_or(tvs_and(s, t), tvs_and(s ^ 1, e));
}

// ---- The solver ----
//
// Variables are 1 .. tvs_nv (the cone's nodes in discovery order, the root
// first); a solver literal is 2 * var + negated. The clause at arena offset
// c: tvs_mem[c] = length | lbd << 32 | learned << 48 | deleted << 49, then
// its literals. Positions 0 and 1 are watched, and a reason clause keeps its
// implied literal at 0. Offset 0 is no clause.
//
// Literal l's watch list is tvs_wpool[tvs_wb[l] .. tvs_wb[l] + tvs_wn[l]]
// (capacity tvs_wc[l]; a full list moves to the pool top at twice the size),
// entries c | blocker << 32: the clauses watching l, visited when l becomes
// false, and another literal of the clause that, when true, saves the visit.

var tvs_v2n: [u64; TVS_NCAP];
var tvs_n2v: [u64; TVS_NCAP];
var tvs_mark: [u64; TVS_NCAP];   // tvs_stamp when the node is in the cone
var tvs_stamp: u64;
var tvs_val: [u8; TVS_LCAP];     // 1 when the literal is true
var tvs_lev: [u64; TVS_NCAP];
var tvs_rsn: [u64; TVS_NCAP];
var tvs_trail: [u64; TVS_NCAP];
var tvs_tlim: [u64; TVS_NCAP];   // trail size where each decision level starts
var tvs_mem: [u64; TVS_MCAP];
var tvs_wpool: [u64; TVS_WCAP];
var tvs_wb: [u64; TVS_LCAP];
var tvs_wn: [u64; TVS_LCAP];
var tvs_wc: [u64; TVS_LCAP];
var tvs_act: [u64; TVS_NCAP];
var tvs_heap: [u64; TVS_NCAP];
var tvs_hpos: [u64; TVS_NCAP];   // heap index + 1, 0 when out of the heap
var tvs_phase: [u8; TVS_NCAP];
var tvs_seen: [u8; TVS_NCAP];
var tvs_lrn: [u64; TVS_NCAP];    // the clause being built; the cone's DFS stack
var tvs_clr: [u64; TVS_NCAP];    // literals whose seen mark analysis clears
var tvs_stk: [u64; TVS_NCAP];
var tvs_lst: [u64; TVS_NCAP];    // per-level stamps for the LBD
var tvs_lref: [u64; TVS_RCAP];   // learned clauses that may be deleted
var tvs_lidx: [u64; TVS_RCAP];   // and their lemma numbers
// The proof: a lemma is its length, then its AIG literals; the deletion of
// lemma k (counted from 0) is the word TVS_LOGDEL | k.
var tvs_log: [u64; TVS_PCAP];
var tvs_hist: [u64; 64];
var tvs_nv: u64;
@capacity(TVS_NCAP, drop) var tvs_ntr: u64;
var tvs_qh: u64;
@capacity(TVS_NCAP, drop) var tvs_dl: u64;
@capacity(TVS_NCAP, drop) var tvs_hn: u64;
@capacity(TVS_RCAP, drop) var tvs_nlr: u64;
@capacity(TVS_NCAP, drop) var tvs_ncl: u64;
var tvs_mtop: u64;
var tvs_wtop: u64;
var tvs_full: u64;      // the arena, watch pool or log filled during this solve
var tvs_ptop: u64;
var tvs_inc: u64;
var tvs_nl: u64;
var tvs_lbd: u64;
var tvs_lstamp: u64;

priv fn tvs_enq(l: u64, r: u64) -> u64 {
    let t = tvs_ntr;
    if t >= TVS_NCAP {
        return 0;
    }
    tvs_val[l & TVS_LMASK] = 1;
    let v = (l >> 1) & TVS_NMASK;
    tvs_lev[v] = tvs_dl;
    tvs_rsn[v] = r;
    tvs_trail[t] = l;
    tvs_ntr = t + 1;
    return 1;
}

// Appends entry e to literal l's watch list.
priv fn tvs_watch(l: u64, e: u64) -> u64 {
    let x = l & TVS_LMASK;
    let n = tvs_wn[x] & TVS_WLMAX;
    let b = tvs_wb[x] & TVS_WMASK;
    if n >= tvs_wc[x] {
        let nc = 2 * n;
        if nc < 4 {
            nc = 4;
        }
        let top = tvs_wtop;
        if top > TVS_WTOP {
            tvs_full = 1;
            return 0;
        }
        let i = 0;
        while i < n fuel TVS_WLMAX {
            tvs_wpool[top + i] = tvs_wpool[(b + i) & TVS_WMASK];
            i = i + 1;
        }
        b = top;
        tvs_wb[x] = top;
        tvs_wc[x] = nc;
        tvs_wtop = top + nc;
    }
    tvs_wpool[(b + n) & TVS_WMASK] = e;
    tvs_wn[x] = n + 1;
    return 0;
}

priv fn tvs_hup(i0: u64) -> u64 {
    let i = i0 & TVS_NMASK;
    let v = tvs_heap[i] & TVS_NMASK;
    let a = tvs_act[v];
    let k = 0;
    while i > 0 && k < 64 fuel 64 {
        k = k + 1;
        let p = (i - 1) >> 1;
        let u = tvs_heap[p] & TVS_NMASK;
        if tvs_act[u] >= a {
            break;
        }
        tvs_heap[i] = u;
        tvs_hpos[u] = i + 1;
        i = p;
    }
    tvs_heap[i] = v;
    tvs_hpos[v] = i + 1;
    return 0;
}

priv fn tvs_hdown(i0: u64) -> u64 {
    let n = tvs_hn;
    let i = i0 & TVS_NMASK;
    let v = tvs_heap[i] & TVS_NMASK;
    let a = tvs_act[v];
    let k = 0;
    while k < 64 fuel 64 {
        k = k + 1;
        let l = 2 * i + 1;
        if l >= n {
            break;
        }
        let c = l;
        let u = tvs_heap[l & TVS_NMASK] & TVS_NMASK;
        if l + 1 < n {
            let w = tvs_heap[(l + 1) & TVS_NMASK] & TVS_NMASK;
            if tvs_act[w] > tvs_act[u] {
                c = l + 1;
                u = w;
            }
        }
        if tvs_act[u] <= a {
            break;
        }
        tvs_heap[i] = u;
        tvs_hpos[u] = i + 1;
        i = c & TVS_NMASK;
    }
    tvs_heap[i] = v;
    tvs_hpos[v] = i + 1;
    return 0;
}

priv fn tvs_hins(v: u64) -> u64 {
    let n = tvs_hn;
    if n >= TVS_NCAP {
        return 0;
    }
    tvs_heap[n] = v & TVS_NMASK;
    tvs_hpos[v & TVS_NMASK] = n + 1;
    tvs_hn = n + 1;
    tvs_hup(n);
    return 0;
}

priv fn tvs_hpop() -> u64 {
    let n = tvs_hn;
    if n == 0 {
        return 0;
    }
    let v = tvs_heap[0] & TVS_NMASK;
    let last = tvs_heap[(n - 1) & TVS_NMASK] & TVS_NMASK;
    tvs_hn = n - 1;
    tvs_hpos[v] = 0;
    if n > 1 {
        tvs_heap[0] = last;
        tvs_hpos[last] = 1;
        tvs_hdown(0);
    }
    return v;
}

// Divides every activity by 2^32 when one passes 2^60 (the order stays).
priv fn tvs_rescale() -> u64 {
    let v = 0;
    let n = tvs_nv;
    while v <= n && v < TVS_NCAP fuel TVS_NCAP {
        tvs_act[v] = tvs_act[v] >> 32;
        v = v + 1;
    }
    let i = tvs_inc >> 32;
    if i < 64 {
        i = 64;
    }
    tvs_inc = i;
    return 0;
}

priv fn tvs_bump(v0: u64) -> u64 {
    let v = v0 & TVS_NMASK;
    let s = (tvs_act[v] & TVS_A61) + (tvs_inc & TVS_A61);
    tvs_act[v] = s;
    if s > TVS_AMAX {
        tvs_rescale();
    }
    let p = tvs_hpos[v];
    if p != 0 {
        tvs_hup(p - 1);
    }
    return 0;
}

// A clause of the n literals tvs_lrn[0 .. n] at the arena top, its first two
// literals watched; 0 when the arena is full.
priv fn tvs_addcl(n: u64, meta: u64) -> u64 {
    let c = tvs_mtop;
    if c == 0 || c > TVS_MTOP || n < 2 || n > TVS_NCAP {
        tvs_full = 1;
        return 0;
    }
    let l0 = tvs_lrn[0] & TVS_LMASK;
    let l1 = tvs_lrn[1] & TVS_LMASK;
    tvs_mem[c] = n | meta;
    let j = 0;
    while j < n fuel TVS_NCAP {
        tvs_mem[c + 1 + j] = tvs_lrn[j];
        j = j + 1;
    }
    tvs_mtop = c + 1 + n;
    let bin = 0;
    if n == 2 {
        bin = TVS_BIN;
    }
    tvs_watch(l0, c | (l1 << 32) | bin);
    tvs_watch(l1, c | (l0 << 32) | bin);
    return c;
}

// Unit propagation over the watch lists; the conflict clause, or 0.
priv fn tvs_propagate() -> u64 {
    let confl = 0;
    let qh = tvs_qh;
    while confl == 0 && qh < tvs_ntr && qh < TVS_NCAP fuel TVS_NCAP {
        let f = (tvs_trail[qh] ^ 1) & TVS_LMASK;
        qh = qh + 1;
        let b = tvs_wb[f] & TVS_WMASK;
        let n = tvs_wn[f] & TVS_WLMAX;
        let i = 0;
        let j = 0;
        while i < n && confl == 0 fuel TVS_WLMAX {
            let e = tvs_wpool[(b + i) & TVS_WMASK];
            i = i + 1;
            let keep = e;
            let bl = (e >> 32) & TVS_LMASK;
            if tvs_val[bl] == 0 && (e & TVS_BIN) != 0 {
                // A binary clause: the blocker is the other literal. Binary
                // clauses are never deleted.
                let c = e & TVS_MMASK;
                if tvs_val[bl ^ 1] != 0 {
                    confl = c;
                } else {
                    tvs_mem[(c + 1) & TVS_MMASK] = bl;
                    tvs_mem[(c + 2) & TVS_MMASK] = f;
                    tvs_enq(bl, c);
                }
            } else if tvs_val[bl] == 0 {
                let c = e & TVS_MMASK;
                let meta = tvs_mem[c];
                keep = 0;
                if (meta & TVS_DEL) == 0 {
                    let l0 = tvs_mem[(c + 1) & TVS_MMASK] & TVS_LMASK;
                    if l0 == f {
                        // Keep the false literal at position 1.
                        l0 = tvs_mem[(c + 2) & TVS_MMASK] & TVS_LMASK;
                        tvs_mem[(c + 1) & TVS_MMASK] = l0;
                        tvs_mem[(c + 2) & TVS_MMASK] = f;
                    }
                    keep = c | (l0 << 32);
                    if tvs_val[l0] == 0 {
                        let len = meta & TVS_W32;
                        let k = 2;
                        while k < len && k < TVS_NCAP fuel TVS_NCAP {
                            let q = tvs_mem[(c + 1 + k) & TVS_MMASK] & TVS_LMASK;
                            if tvs_val[q ^ 1] == 0 {
                                tvs_mem[(c + 1 + k) & TVS_MMASK] = f;
                                tvs_mem[(c + 2) & TVS_MMASK] = q;
                                tvs_watch(q, keep);
                                keep = 0;
                                break;
                            }
                            k = k + 1;
                        }
                        if keep != 0 {
                            if tvs_val[l0 ^ 1] != 0 {
                                confl = c;
                            } else {
                                tvs_enq(l0, c);
                            }
                        }
                    }
                }
            }
            if keep != 0 {
                tvs_wpool[(b + (j & TVS_WLMAX)) & TVS_WMASK] = keep;
                j = (j & TVS_WLMAX) + 1;
            }
        }
        // After a conflict, keep the entries not visited.
        while i < n fuel TVS_WLMAX {
            tvs_wpool[(b + (j & TVS_WLMAX)) & TVS_WMASK] = tvs_wpool[(b + i) & TVS_WMASK];
            j = (j & TVS_WLMAX) + 1;
            i = i + 1;
        }
        tvs_wn[f] = j;
    }
    tvs_qh = qh;
    return confl;
}

priv fn tvs_cancel(lvl: u64) -> u64 {
    if tvs_dl <= lvl {
        return 0;
    }
    let t = tvs_tlim[lvl & TVS_NMASK];
    let i = tvs_ntr;
    let k = 0;
    while i > t && k < TVS_NCAP fuel TVS_NCAP {
        k = k + 1;
        i = i - 1;
        let l = tvs_trail[i & TVS_NMASK];
        let v = (l >> 1) & TVS_NMASK;
        tvs_val[l & TVS_LMASK] = 0;
        tvs_phase[v] = l & 1;
        if tvs_hpos[v] == 0 {
            tvs_hins(v);
        }
    }
    tvs_ntr = i;
    tvs_qh = i;
    tvs_dl = lvl & TVS_NMASK;
    return 0;
}

// Opens a decision level on the most active unassigned variable, with its
// saved phase; 0 when every variable is assigned.
priv fn tvs_decide() -> u64 {
    let k = 0;
    while tvs_hn > 0 && k < TVS_NCAP fuel TVS_NCAP {
        k = k + 1;
        let v = tvs_hpop();
        if tvs_val[2 * v] == 0 && tvs_val[2 * v + 1] == 0 {
            let d = tvs_dl;
            if d >= TVS_NCAP {
                return 0;
            }
            tvs_tlim[d] = tvs_ntr;
            tvs_dl = d + 1;
            tvs_enq(2 * v + (tvs_phase[v] & 1), 0);
            return 1;
        }
    }
    return 0;
}

priv fn tvs_clear(l: u64) -> u64 {
    let n = tvs_ncl;
    if n < TVS_NCAP {
        tvs_clr[n] = l;
        tvs_ncl = n + 1;
    }
    return 0;
}

// Whether learned literal p follows from the rest of the clause: every
// path back through reasons ends in a marked literal or at level 0, and
// only passes levels in abs (a 64-bit set of levels mod 64).
priv fn tvs_redundant(p: u64, abs: u64) -> u64 {
    let top = tvs_ncl;
    let sp = 1;
    tvs_stk[0] = p;
    let it = 0;
    while sp > 0 && sp <= TVS_NCAP && it < TVS_NCAP fuel TVS_NCAP {
        it = it + 1;
        sp = sp - 1;
        let c = tvs_rsn[(tvs_stk[sp] >> 1) & TVS_NMASK] & TVS_MMASK;
        let len = tvs_mem[c] & TVS_W32;
        let j = 1;
        while j < len && j < TVS_NCAP fuel TVS_NCAP {
            let l = tvs_mem[(c + 1 + j) & TVS_MMASK];
            let v = (l >> 1) & TVS_NMASK;
            if tvs_seen[v] == 0 && tvs_lev[v] > 0 {
                if tvs_rsn[v] != 0 && (abs & (1 << (tvs_lev[v] & 63))) != 0 && sp < TVS_NCAP {
                    tvs_seen[v] = 1;
                    tvs_stk[sp] = l;
                    sp = sp + 1;
                    tvs_clear(l);
                } else {
                    let k = top;
                    while k < tvs_ncl && k < TVS_NCAP fuel TVS_NCAP {
                        tvs_seen[(tvs_clr[k] >> 1) & TVS_NMASK] = 0;
                        k = k + 1;
                    }
                    if top <= TVS_NCAP {
                        tvs_ncl = top;
                    }
                    return 0;
                }
            }
            j = j + 1;
        }
    }
    return 1;
}

// First-UIP analysis of the conflict clause confl. The learned clause goes
// to tvs_lrn[0 .. tvs_nl], the asserting literal first and a literal of the
// backjump level second, its LBD to tvs_lbd; returns the backjump level.
// tvs_nl is 0 when the trail is not as a conflict leaves it (a solver bug).
priv fn tvs_analyze(confl: u64) -> u64 {
    let dl = tvs_dl;
    let pathc = 0;
    let p = 0;
    let n = 1;
    let idx = tvs_ntr;
    let c = confl & TVS_MMASK;
    let first = 0;
    let it = 0;
    tvs_nl = 0;
    while it < TVS_NCAP fuel TVS_NCAP {
        it = it + 1;
        let len = tvs_mem[c] & TVS_W32;
        let j = first;
        while j < len && j < TVS_NCAP fuel TVS_NCAP {
            let q = tvs_mem[(c + 1 + j) & TVS_MMASK];
            let v = (q >> 1) & TVS_NMASK;
            if tvs_seen[v] == 0 && tvs_lev[v] > 0 {
                tvs_bump(v);
                tvs_seen[v] = 1;
                if tvs_lev[v] >= dl {
                    pathc = (pathc & TVS_NMASK) + 1;
                } else if n < TVS_NCAP {
                    tvs_lrn[n] = q;
                    n = n + 1;
                }
            }
            j = j + 1;
        }
        let k = 0;
        let found = 0;
        while idx > 0 && k < TVS_NCAP fuel TVS_NCAP {
            k = k + 1;
            idx = idx - 1;
            if tvs_seen[(tvs_trail[idx & TVS_NMASK] >> 1) & TVS_NMASK] != 0 {
                found = 1;
                break;
            }
        }
        if found == 0 {
            return 0;
        }
        p = tvs_trail[idx & TVS_NMASK];
        let pv = (p >> 1) & TVS_NMASK;
        tvs_seen[pv] = 0;
        if pathc <= 1 {
            break;
        }
        pathc = pathc - 1;
        c = tvs_rsn[pv] & TVS_MMASK;
        first = 1;
        if c == 0 {
            return 0;
        }
    }
    tvs_lrn[0] = p ^ 1;
    // Drop the literals the others imply (recursive minimization).
    let abs = 0;
    tvs_ncl = 0;
    let i = 1;
    while i < n && i < TVS_NCAP fuel TVS_NCAP {
        tvs_clear(tvs_lrn[i]);
        abs = abs | (1 << (tvs_lev[(tvs_lrn[i] >> 1) & TVS_NMASK] & 63));
        i = i + 1;
    }
    let m = 1;
    i = 1;
    while i < n && i < TVS_NCAP fuel TVS_NCAP {
        let q = tvs_lrn[i];
        if tvs_rsn[(q >> 1) & TVS_NMASK] == 0 || tvs_redundant(q, abs) == 0 {
            if m < TVS_NCAP {
                tvs_lrn[m] = q;
                m = m + 1;
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < tvs_ncl && i < TVS_NCAP fuel TVS_NCAP {
        tvs_seen[(tvs_clr[i] >> 1) & TVS_NMASK] = 0;
        i = i + 1;
    }
    // The backjump level is the highest level among the rest; its literal
    // goes to position 1 to be watched. The LBD counts distinct levels.
    let bt = 0;
    let bi = 1;
    let stamp = wadd(tvs_lstamp, 1);
    tvs_lstamp = stamp;
    let lbd = 1;
    tvs_lst[dl & TVS_NMASK] = stamp;
    i = 1;
    while i < m && i < TVS_NCAP fuel TVS_NCAP {
        let lv = tvs_lev[(tvs_lrn[i] >> 1) & TVS_NMASK] & TVS_NMASK;
        if lv > bt {
            bt = lv;
            bi = i;
        }
        if tvs_lst[lv] != stamp && lbd < 65535 {
            tvs_lst[lv] = stamp;
            lbd = lbd + 1;
        }
        i = i + 1;
    }
    let t = tvs_lrn[1];
    tvs_lrn[1] = tvs_lrn[bi];
    tvs_lrn[bi] = t;
    tvs_nl = m;
    tvs_lbd = lbd;
    return bt;
}

// Appends tvs_lrn[0 .. tvs_nl] to the lemma log in AIG literals; 0 when the
// log is full.
priv fn tvs_logl() -> u64 {
    let n = tvs_nl;
    let p = tvs_ptop;
    if p > TVS_PTOP || n > TVS_NCAP {
        tvs_full = 1;
        return 0;
    }
    tvs_log[p] = n;
    let j = 0;
    while j < n fuel TVS_NCAP {
        let l = tvs_lrn[j];
        tvs_log[p + 1 + j] = 2 * (tvs_v2n[(l >> 1) & TVS_NMASK] & TVS_NMASK) + (l & 1);
        j = j + 1;
    }
    tvs_ptop = p + 1 + n;
    tvs_n_lemmas = wadd(tvs_n_lemmas, 1);
    return 1;
}

priv fn tvs_locked(c: u64) -> u64 {
    let l = tvs_mem[(c + 1) & TVS_MMASK];
    if tvs_val[l & TVS_LMASK] != 0 && tvs_rsn[(l >> 1) & TVS_NMASK] == c {
        return 1;
    }
    return 0;
}

// Deletes about half of the learned clauses that are not reasons and have
// an LBD above 2, the highest LBDs first and the oldest first among equals,
// then drops them from the watch lists.
priv fn tvs_reduce() -> u64 {
    let n = tvs_nlr;
    let i = 0;
    while i < 64 fuel 64 {
        tvs_hist[i] = 0;
        i = i + 1;
    }
    let total = 0;
    i = 0;
    while i < n fuel TVS_RCAP {
        let c = tvs_lref[i] & TVS_MMASK;
        let b = (tvs_mem[c] >> 32) & 63;
        if b > 2 && tvs_locked(c) == 0 {
            tvs_hist[b] = (tvs_hist[b] & TVS_W32) + 1;
            total = (total & TVS_W32) + 1;
        }
        i = i + 1;
    }
    let want = total / 2;
    let t = 63;
    let acc = 0;
    while t > 2 && t < 64 fuel 64 {
        let h = tvs_hist[t] & TVS_W32;
        if (acc & TVS_W32) + h >= want {
            break;
        }
        acc = (acc & TVS_W32) + h;
        t = t - 1;
    }
    // Delete every deletable clause above LBD t and want - acc at LBD t.
    let rest = 0;
    if want > acc {
        rest = want - acc;
    }
    let m = 0;
    i = 0;
    while i < n fuel TVS_RCAP {
        let c = tvs_lref[i] & TVS_MMASK;
        let meta = tvs_mem[c];
        let b = (meta >> 32) & 63;
        let del = 0;
        if b > 2 && b >= t && tvs_locked(c) == 0 {
            if b > t {
                del = 1;
            } else if rest > 0 {
                del = 1;
                rest = rest - 1;
            }
        }
        if del == 1 {
            tvs_mem[c] = meta | TVS_DEL;
            let p = tvs_ptop;
            if p < TVS_PTOP {
                tvs_log[p] = TVS_LOGDEL | (tvs_lidx[i] & TVS_W32);
                tvs_ptop = p + 1;
            }
        } else if m < TVS_RCAP {
            tvs_lref[m] = c;
            tvs_lidx[m] = tvs_lidx[i];
            m = m + 1;
        }
        i = i + 1;
    }
    tvs_nlr = m;
    let l = 2;
    while l < 2 * tvs_nv + 2 && l < TVS_LCAP fuel TVS_LCAP {
        let b = tvs_wb[l] & TVS_WMASK;
        let k = tvs_wn[l] & TVS_WLMAX;
        let j = 0;
        i = 0;
        while i < k fuel TVS_WLMAX {
            let e = tvs_wpool[(b + i) & TVS_WMASK];
            if (tvs_mem[e & TVS_MMASK] & TVS_DEL) == 0 {
                tvs_wpool[(b + (j & TVS_WLMAX)) & TVS_WMASK] = e;
                j = (j & TVS_WLMAX) + 1;
            }
            i = i + 1;
        }
        tvs_wn[l] = j;
        l = l + 1;
    }
    return 0;
}

priv fn tvs_luby(x0: u64) -> u64 {
    let x = x0 & TVS_W32;
    let size = 1;
    let seq = 0;
    while size < x + 1 && seq < 40 fuel 40 {
        seq = seq + 1;
        size = 2 * size + 1;
    }
    let k = 0;
    while size > 1 && size - 1 != x && k < 64 fuel 64 {
        k = k + 1;
        size = (size - 1) >> 1;
        if seq > 0 {
            seq = seq - 1;
        }
        if size == 0 {
            break;
        }
        x = x % size;
    }
    return 1 << seq;
}

// Numbers the cone of root's node (a DFS) and adds its Tseitin clauses and
// the root unit; 0 when a table is full.
priv fn tvs_encode(root: u64) -> u64 {
    let st = wadd(tvs_stamp, 1);
    tvs_stamp = st;
    let r = (root >> 1) & TVS_NMASK;
    let nv = 0;
    let sp = 1;
    tvs_mark[r] = st;
    tvs_lrn[0] = r;
    let k = 0;
    while sp > 0 && sp <= TVS_NCAP && k < TVS_NCAP fuel TVS_NCAP {
        k = k + 1;
        sp = sp - 1;
        let n = tvs_lrn[sp] & TVS_NMASK;
        if nv >= TVS_NMASK {
            return 0;
        }
        nv = nv + 1;
        tvs_v2n[nv] = n;
        tvs_n2v[n] = nv;
        let a = tvs_fa[n];
        if a != 0 {
            let m = (a >> 1) & TVS_NMASK;
            if tvs_mark[m] != st && sp < TVS_NCAP {
                tvs_mark[m] = st;
                tvs_lrn[sp] = m;
                sp = sp + 1;
            }
            m = (tvs_fb[n] >> 1) & TVS_NMASK;
            if tvs_mark[m] != st && sp < TVS_NCAP {
                tvs_mark[m] = st;
                tvs_lrn[sp] = m;
                sp = sp + 1;
            }
        }
    }
    if sp != 0 {
        return 0;
    }
    tvs_nv = nv;
    tvs_n_vars = nv;
    let v = 0;
    while v <= nv && v < TVS_NCAP fuel TVS_NCAP {
        tvs_val[2 * v] = 0;
        tvs_val[2 * v + 1] = 0;
        tvs_wn[2 * v] = 0;
        tvs_wn[2 * v + 1] = 0;
        tvs_wc[2 * v] = 0;
        tvs_wc[2 * v + 1] = 0;
        tvs_lev[v] = 0;
        tvs_rsn[v] = 0;
        tvs_act[v] = 0;
        tvs_phase[v] = tvs_pinit & 1;
        tvs_seen[v] = 0;
        tvs_hpos[v] = v;
        if v > 0 {
            tvs_heap[v - 1] = v;
        }
        v = v + 1;
    }
    tvs_hpos[0] = 0;
    tvs_hn = nv;
    tvs_mtop = 1;
    tvs_wtop = 0;
    tvs_full = 0;
    let nc = 1;
    v = 1;
    while v <= nv && v < TVS_NCAP fuel TVS_NCAP {
        let n = tvs_v2n[v] & TVS_NMASK;
        let a = tvs_fa[n];
        if a != 0 {
            let b = tvs_fb[n];
            let la = 2 * (tvs_n2v[(a >> 1) & TVS_NMASK] & TVS_NMASK) + (a & 1);
            let lb = 2 * (tvs_n2v[(b >> 1) & TVS_NMASK] & TVS_NMASK) + (b & 1);
            tvs_lrn[0] = 2 * v + 1;
            tvs_lrn[1] = la;
            tvs_addcl(2, 0);
            tvs_lrn[1] = lb;
            tvs_addcl(2, 0);
            tvs_lrn[0] = 2 * v;
            tvs_lrn[1] = la ^ 1;
            tvs_lrn[2] = lb ^ 1;
            tvs_addcl(3, 0);
            nc = wadd(nc, 3);
        }
        v = v + 1;
    }
    tvs_n_clauses = nc;
    tvs_ntr = 0;
    tvs_qh = 0;
    tvs_dl = 0;
    tvs_nlr = 0;
    tvs_ptop = 0;
    tvs_inc = 1048576;
    tvs_enq(2 + (root & 1), 0);
    return 1 - tvs_full;
}

// CDCL search: 1 SAT (every variable assigned), 0 UNSAT (a conflict at
// level 0), 2 out of conflicts or room, 3 a solver bug.
priv fn tvs_search(budget: u64) -> u64 {
    let restarts = 0;
    let since = 0;
    let limit = 100;
    let next_reduce = 2000;
    let gap = 2000;
    let it = 0;
    while it < TVS_FUEL fuel TVS_FUEL {
        it = it + 1;
        let confl = tvs_propagate();
        if tvs_full != 0 {
            return 2;
        }
        if confl != 0 {
            tvs_n_conflicts = wadd(tvs_n_conflicts, 1);
            if tvs_dl == 0 {
                return 0;
            }
            let bt = tvs_analyze(confl);
            if tvs_nl == 0 {
                return 3;
            }
            tvs_cancel(bt);
            if tvs_logl() == 0 {
                return 2;
            }
            if tvs_nl == 1 {
                tvs_enq(tvs_lrn[0], 0);
            } else {
                let c = tvs_addcl(tvs_nl, TVS_LEARNT | (tvs_lbd << 32));
                if c == 0 {
                    return 2;
                }
                let nl = tvs_nlr;
                if nl < TVS_RCAP {
                    tvs_lref[nl] = c;
                    tvs_lidx[nl] = wsub(tvs_n_lemmas, 1);
                    tvs_nlr = nl + 1;
                }
                tvs_enq(tvs_lrn[0], c);
            }
            let i = tvs_inc & TVS_A61;
            i = i + i / 29;
            tvs_inc = i;
            if i > TVS_AMAX {
                tvs_rescale();
            }
            if tvs_n_conflicts >= budget {
                return 2;
            }
            since = since + 1;
            if since >= limit {
                tvs_cancel(0);
                restarts = (restarts + 1) & TVS_W32;
                limit = 100 * tvs_luby(restarts);
                since = 0;
            }
            if tvs_n_conflicts >= next_reduce {
                tvs_reduce();
                gap = (gap + 300) & TVS_W32;
                next_reduce = wadd(next_reduce, gap);
            }
        } else if tvs_decide() == 0 {
            return 1;
        }
    }
    return 2;
}

// ---- The checker ----
//
// The trusted part. It numbers its own variables, builds its own clauses from
// the AIG and reads the solver only through the lemma log and the list of cone
// nodes (tvs_v2n). Any set of gate definitions is sound: an input assignment
// that makes the root true extends, by evaluating the AIG, to a model of the
// root unit and every definition, so if those clauses are unsatisfiable so is
// the root. A wrong node list can only make the check fail.
//
// Each lemma, in order, must be RUP: assigning the negation of its literals
// and propagating units over the clauses and the earlier lemmas reaches a
// conflict. Then propagating the units alone must reach a conflict (the
// empty clause). The top-level assignment stays; a lemma's own assignments
// are undone after its check.
//
// Propagation uses its own two watched literals per clause, as linked lists
// (tvs_kn0, tvs_kn1: the next clause + 1 in the list of the literal at
// position 0 and 1). Soundness does not rest on the watch bookkeeping: an
// assignment is made only after reading every other literal of its clause
// false, and a conflict only after reading all of them false. A watch bug
// can only miss a propagation and reject a good proof.

var tvs_klit: [u64; TVS_KCAP];   // clause i: tvs_klit[tvs_kcs[i] .. tvs_kcs[i + 1]]
var tvs_kcs: [u64; TVS_CCAP];
var tvs_kn0: [u64; TVS_CCAP];
var tvs_kn1: [u64; TVS_CCAP];
var tvs_kwh: [u64; TVS_LCAP];    // watch list heads: clause + 1, 0 for none
var tvs_kdel: [u8; TVS_CCAP];    // 1 when the clause is deleted
var tvs_kdq: [u64; TVS_CCAP];    // deletions: lemmas before it << 32 | lemma
var tvs_kval: [u8; TVS_LCAP];    // 1 when the literal is true
var tvs_ktr: [u64; TVS_NCAP];
var tvs_kmark: [u64; TVS_NCAP];
var tvs_kvar: [u64; TVS_NCAP];
var tvs_kstamp: u64;
@capacity(TVS_NCAP, drop) var tvs_knv: u64;
@capacity(TVS_KCAP, drop) var tvs_knl: u64;
@capacity(TVS_CCAP, drop) var tvs_knc: u64;
@capacity(TVS_NCAP, drop) var tvs_kntr: u64;
@capacity(TVS_CCAP, drop) var tvs_kndq: u64;
var tvs_kqh: u64;
var tvs_kbad: u64;     // 1 bad input, 2 out of room
var tvs_kfail: u64;    // 1 + the index of the lemma that failed its check

// The checker literal of AIG literal l; with add 0, only for a node already
// numbered.
priv fn tvs_kmap(l: u64, add: u64) -> u64 {
    let n = l >> 1;
    if n >= TVS_NCAP || n >= tvs_n_nodes {
        tvs_kbad = 1;
        return 0;
    }
    if tvs_kmark[n] != tvs_kstamp {
        let v = tvs_knv;
        if add == 0 || v >= TVS_NCAP {
            tvs_kbad = 1;
            return 0;
        }
        tvs_kmark[n] = tvs_kstamp;
        tvs_kvar[n] = v;
        tvs_kval[2 * v] = 0;
        tvs_kval[2 * v + 1] = 0;
        tvs_kwh[2 * v] = 0;
        tvs_kwh[2 * v + 1] = 0;
        tvs_knv = v + 1;
    }
    return 2 * (tvs_kvar[n] & TVS_NMASK) + (l & 1);
}

priv fn tvs_kpush(l: u64) -> u64 {
    let p = tvs_knl;
    if p >= TVS_KCAP {
        tvs_kbad = 2;
        return 0;
    }
    tvs_klit[p] = l & TVS_LMASK;
    tvs_knl = p + 1;
    return 0;
}

priv fn tvs_kend() -> u64 {
    let c = tvs_knc;
    if c + 1 >= TVS_CCAP {
        tvs_kbad = 2;
        return 0;
    }
    tvs_knc = c + 1;
    tvs_kcs[c + 1] = tvs_knl;
    tvs_kdel[c] = 0;
    return 0;
}

priv fn tvs_kset(l: u64) -> u64 {
    let t = tvs_kntr;
    if t >= TVS_NCAP {
        tvs_kbad = 1;
        return 0;
    }
    tvs_kval[l & TVS_LMASK] = 1;
    tvs_ktr[t] = l;
    tvs_kntr = t + 1;
    return 0;
}

// Propagates the queued assignments; 1 on a conflict.
priv fn tvs_kprop() -> u64 {
    let qh = tvs_kqh;
    while qh < tvs_kntr && qh < TVS_NCAP fuel TVS_NCAP {
        let f = (tvs_ktr[qh] ^ 1) & TVS_LMASK;
        qh = qh + 1;
        tvs_kqh = qh;
        let prev = 0;
        let c1 = tvs_kwh[f];
        let k = 0;
        while c1 != 0 && k < TVS_CCAP fuel TVS_CCAP {
            k = k + 1;
            let c = (c1 - 1) & TVS_CMASK;
            let s = tvs_kcs[c] & TVS_KMASK;
            let e = tvs_kcs[(c + 1) & TVS_CMASK] & TVS_KMASK;
            if tvs_klit[s] == f {
                tvs_klit[s] = tvs_klit[(s + 1) & TVS_KMASK];
                tvs_klit[(s + 1) & TVS_KMASK] = f;
                let t = tvs_kn0[c];
                tvs_kn0[c] = tvs_kn1[c];
                tvs_kn1[c] = t;
            }
            let nxt = tvs_kn1[c];
            if tvs_klit[(s + 1) & TVS_KMASK] != f {
                tvs_kbad = 1;
                return 0;
            }
            let l0 = tvs_klit[s] & TVS_LMASK;
            // A deleted clause leaves the list (moved without a new watch).
            let moved = tvs_kdel[c] & 1;
            if moved == 0 && tvs_kval[l0] == 0 {
                // Look for a literal that is not false to watch instead.
                let p = s + 2;
                while p < e fuel TVS_KCAP {
                    let q = tvs_klit[p] & TVS_LMASK;
                    if tvs_kval[q ^ 1] == 0 {
                        tvs_klit[p] = f;
                        tvs_klit[(s + 1) & TVS_KMASK] = q;
                        tvs_kn1[c] = tvs_kwh[q];
                        tvs_kwh[q] = c + 1;
                        moved = 1;
                        break;
                    }
                    p = p + 1;
                }
                // Not moved: every literal past position 0 is false.
                if moved == 0 {
                    if tvs_kval[l0 ^ 1] != 0 {
                        return 1;
                    }
                    tvs_kset(l0);
                }
            }
            if moved == 1 {
                if prev == 0 {
                    tvs_kwh[f] = nxt;
                } else {
                    tvs_kn1[(prev - 1) & TVS_CMASK] = nxt;
                }
            } else {
                prev = c + 1;
            }
            c1 = nxt;
        }
    }
    return 0;
}

// Adds clause i at the top level: watches two literals that are not false
// when it has them, and propagates it when it is unit; 1 on a conflict.
priv fn tvs_kadd(i: u64) -> u64 {
    let c = i & TVS_CMASK;
    let s = tvs_kcs[c] & TVS_KMASK;
    let e = tvs_kcs[(c + 1) & TVS_CMASK] & TVS_KMASK;
    let w = 0;
    let p = s;
    while p < e && w < 2 fuel TVS_KCAP {
        let l = tvs_klit[p] & TVS_LMASK;
        if tvs_kval[l ^ 1] == 0 {
            tvs_klit[p] = tvs_klit[(s + w) & TVS_KMASK];
            tvs_klit[(s + w) & TVS_KMASK] = l;
            w = w + 1;
        }
        p = p + 1;
    }
    if w == 0 {
        return 1;
    }
    if e >= s + 2 {
        let l0 = tvs_klit[s] & TVS_LMASK;
        let l1 = tvs_klit[(s + 1) & TVS_KMASK] & TVS_LMASK;
        tvs_kn0[c] = tvs_kwh[l0];
        tvs_kwh[l0] = c + 1;
        tvs_kn1[c] = tvs_kwh[l1];
        tvs_kwh[l1] = c + 1;
    }
    let u = tvs_klit[s] & TVS_LMASK;
    if w == 1 && tvs_kval[u] == 0 {
        tvs_kset(u);
        return tvs_kprop();
    }
    return 0;
}

// Whether clause i is RUP over the clauses added so far; undoes its
// assignments after.
priv fn tvs_krup(i: u64) -> u64 {
    let t0 = tvs_kntr;
    let confl = 0;
    let p = tvs_kcs[i & TVS_CMASK] & TVS_KMASK;
    let e = tvs_kcs[(i + 1) & TVS_CMASK] & TVS_KMASK;
    while p < e fuel TVS_KCAP {
        let l = tvs_klit[p] & TVS_LMASK;
        if tvs_kval[l] != 0 {
            confl = 1;
            break;
        }
        if tvs_kval[l ^ 1] == 0 {
            tvs_kset(l ^ 1);
        }
        p = p + 1;
    }
    if confl == 0 {
        confl = tvs_kprop();
    }
    let t = tvs_kntr;
    while t > t0 fuel TVS_NCAP {
        t = t - 1;
        tvs_kval[tvs_ktr[t] & TVS_LMASK] = 0;
    }
    tvs_kntr = t;
    tvs_kqh = t;
    return confl;
}

// Checks the lemma log against the definitions of the nodes tvs_v2n[1 ..
// tvs_nv] and the root unit: 1 verified, 0 rejected, 2 out of room.
priv fn tvs_check(root: u64) -> u64 {
    tvs_kstamp = wadd(tvs_kstamp, 1);
    tvs_knv = 0;
    tvs_knl = 0;
    tvs_knc = 0;
    tvs_kbad = 0;
    tvs_kfail = 0;
    tvs_kcs[0] = 0;
    let v = 1;
    while v <= tvs_nv && v < TVS_NCAP fuel TVS_NCAP {
        let n = tvs_v2n[v] & TVS_NMASK;
        let a = tvs_fa[n];
        if a != 0 {
            let g = tvs_kmap(2 * n, 1);
            let x = tvs_kmap(a, 1);
            let y = tvs_kmap(tvs_fb[n], 1);
            tvs_kpush(g ^ 1);
            tvs_kpush(x);
            tvs_kend();
            tvs_kpush(g ^ 1);
            tvs_kpush(y);
            tvs_kend();
            tvs_kpush(g);
            tvs_kpush(x ^ 1);
            tvs_kpush(y ^ 1);
            tvs_kend();
        }
        v = v + 1;
    }
    tvs_kpush(tvs_kmap(root, 1));
    tvs_kend();
    let norig = tvs_knc;
    let p = 0;
    let top = tvs_ptop;
    let k = 0;
    let nlem = 0;
    tvs_kndq = 0;
    while p < top && top <= TVS_PCAP && tvs_kbad == 0 && k < TVS_PCAP fuel TVS_PCAP {
        k = k + 1;
        let w = tvs_log[p & TVS_PMASK];
        if (w & TVS_LOGDEL) != 0 {
            let d = tvs_kndq;
            let x = w & TVS_W32;
            if x >= nlem || d >= TVS_CCAP {
                return 0;
            }
            tvs_kdq[d] = (nlem << 32) | x;
            tvs_kndq = d + 1;
            p = p + 1;
        } else {
            if w > TVS_NCAP {
                return 0;
            }
            let j = 0;
            while j < w fuel TVS_NCAP {
                tvs_kpush(tvs_kmap(tvs_log[(p + 1 + j) & TVS_PMASK], 0));
                j = j + 1;
            }
            tvs_kend();
            nlem = (nlem & TVS_W32) + 1;
            p = p + 1 + w;
        }
    }
    if p != top || tvs_kbad == 1 {
        return 0;
    }
    if tvs_kbad != 0 {
        return 2;
    }
    tvs_kntr = 0;
    tvs_kqh = 0;
    let i = 0;
    let d = 0;
    while i < tvs_knc fuel TVS_CCAP {
        if i >= norig && tvs_krup(i) == 0 {
            tvs_kfail = i - norig + 1;
            return 0;
        }
        if tvs_kadd(i) == 1 {
            if tvs_kbad == 0 {
                return 1;
            }
            return 0;
        }
        i = i + 1;
        // Deletions logged after the first i - norig lemmas.
        while d < tvs_kndq && i >= norig && (tvs_kdq[d] >> 32) == i - norig fuel TVS_CCAP {
            tvs_kdel[(norig + (tvs_kdq[d] & TVS_W32)) & TVS_CMASK] = 1;
            d = d + 1;
        }
    }
    return 0;
}

// ---- Models ----

// Evaluates the AIG under the model for the nodes below upto: an input in
// the cone takes its solver value, any other input 0.
priv fn tvs_meval(upto: u64) -> u64 {
    let i = tvs_mvn;
    while i < upto && i < TVS_NCAP fuel TVS_NCAP {
        let a = tvs_fa[i];
        let x = 0;
        if a != 0 {
            let b = tvs_fb[i];
            x = ((tvs_mv[(a >> 1) & TVS_NMASK] & 1) ^ (a & 1)) & ((tvs_mv[(b >> 1) & TVS_NMASK] & 1) ^ (b & 1));
        } else if i > 0 && tvs_mark[i] == tvs_stamp {
            x = tvs_val[(2 * (tvs_n2v[i] & TVS_NMASK)) & TVS_LMASK] & 1;
        }
        tvs_mv[i] = x;
        i = i + 1;
    }
    tvs_mvn = i;
    return 0;
}

fn tvs_model(lit: u64) -> u64 {
    let n = lit >> 1;
    if tvs_mok == 0 || n >= TVS_NCAP || n >= tvs_n_nodes {
        return 0;
    }
    if n >= tvs_mvn {
        tvs_meval(n + 1);
    }
    return (tvs_mv[n] & 1) ^ (lit & 1);
}

fn tvs_solve(root: u64, conflicts: u64) -> u64 {
    tvs_mok = 0;
    tvs_mvn = 0;
    tvs_n_vars = 0;
    tvs_n_clauses = 0;
    tvs_n_conflicts = 0;
    tvs_n_lemmas = 0;
    let nn = tvs_n_nodes;
    if nn == 0 {
        nn = 1;
    }
    if tvs_broken != 0 || root >= 2 * nn {
        return 2;
    }
    if root == TVS_FALSE {
        return 0;
    }
    tvs_nv = 0;
    if root == TVS_TRUE {
        tvs_stamp = wadd(tvs_stamp, 1);
        tvs_mok = 1;
        return 1;
    }
    if tvs_encode(root) == 0 {
        return 2;
    }
    let r = tvs_search(conflicts);
    if r == 1 {
        tvs_mok = 1;
        if tvs_model(root) != 1 {
            tvs_mok = 0;
            return 3;
        }
        return 1;
    }
    if r != 0 {
        return r;
    }
    if tvs_corrupt != 0 {
        let p = 0;
        let k = 0;
        let it = 0;
        while p < tvs_ptop && it < TVS_PCAP fuel TVS_PCAP {
            it = it + 1;
            let w = tvs_log[p & TVS_PMASK];
            let len = w & TVS_W32;
            if (w & TVS_LOGDEL) != 0 {
                len = 0;
            } else {
                k = (k & TVS_W32) + 1;
                if k == tvs_corrupt && len > 0 {
                    tvs_log[(p + 1) & TVS_PMASK] = tvs_log[(p + 1) & TVS_PMASK] ^ 1;
                }
            }
            p = p + 1 + len;
        }
    }
    let c = tvs_check(root);
    if c == 1 {
        return 0;
    }
    if c == 2 {
        return 2;
    }
    return 3;
}
