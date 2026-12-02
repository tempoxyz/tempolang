// r3_eqv.tl: r3's incremental root equals a from-scratch root, for every
// number of closes: a model check of the hot-leaf deferral (store/r3.tl
// r3_heat, r3_written, r3_hot, r3_hot_mark_all) whose transitions are the
// real functions run on the real engine.
//
//   r3_eqv            the proof; prints "r3_eqv: ..." lines, exits 1 on a
//                     counterexample (its trace, then the trace replayed
//                     on a real engine against a fresh engine's root)
//
// Why it decides root equality. An incremental close hashes the marked
// paths; a leaf whose value changed since the last root reaches the root
// only if its path is marked by the time the close hashes (the write's own
// r3_mark, or the close's walk of the hot list). The deferral lets a write
// mark nothing when the leaf is listed this close. So the close root
// equals a fresh engine's root of the same leaves exactly when no close
// hashes with a change pending (written, not marked) on an unlisted leaf;
// the rest of the close (hashing the marked paths, which r3_dst checks
// against the from-scratch encoders and genesis vectors) is not this
// proof's.
//
// The abstraction. What the deferral reads of one leaf is its header bits
// 24..31 (ep, the close number of its last write, 8 bits), 32..39 (cnt,
// its writes in that close), 40 (R3_H_HL), the close number r3_cur & 255,
// whether its key is in this close's hot list (r3_nhl / r3_hlk), the
// list-full flag r3_hlfull and r3_nohot. The state is
//   d = (cur - ep) & 255, cnt, HL, L (listed), P (a change pending: written
//   and not marked since), F (r3_hlfull), N (r3_nohot)
// 2^21 states. The first lemma checks, over all 2^16 (ep, cur) pairs and
// every cnt and HL, that r3_heat and r3_hot depend on ep and cur only
// through d (cur is also varied above bit 8). The transitions:
//   W  a write of a new value (same size class: the node stays): the state
//      placed into the real leaf's header, the list and the flags, then the
//      real write (r3_apply_slot_kv: the walk, r3_setval, r3_written) and
//      the state read back: header, listed if r3_nhl grew, marked if r3_mark
//      ran (r3_ops grew). P' = not marked.
//   X  the leaf (re)made: r3_new_leaf's header (ep = cnt = HL = 0, checked
//      on the real engine) at any close number, so any d, then W; the key
//      stays listed if it was (a delete, or r3_setval's move to the other
//      size class)
//   S  a hash-ahead pass meets the leaf: it may leave it (r3_collect's skip,
//      over-approximated: only its r3_hot(header), r3_hlfull and r3_nohot
//      conditions are kept, the others may hold) and then the change
//      reaches the close only through the list: P' = 1
//   F  other leaves fill the hot list: F' = 1 (r3_nhl = R3_HLCAP and
//      r3_hlfull set while the close runs; at the close only the leaf's own
//      entry is walked)
//   C  the close: the state placed, the real r3_hot_mark_all, then
//      P' = P and not marked (the safety check: P' must be 0), d' = d + 1,
//      L' = F' = 0; r3_close_end's r3_cur + 1 is the one step not run here
// From the initial states (no leaf yet, so the first event is X; every F
// and N), a breadth-first search visits every reachable state; the state
// space is finite, so the search covers traces of every length and the
// result holds for any number of closes (unbounded), within the
// abstraction above.
//
// A counterexample's trace (W, C, X(d), S, F) is replayed on a fresh real
// engine (inline, closes with other writes until the close number matches
// an X's d) and its last root compared with the root a fresh engine makes
// of the same final leaves in one close.

const E_NS = 2097152;     // 2^21 states
const E_NSM = 2097151;
const E_NIL = 4294967295;
const E_OCAP = 4096;      // account 2's slots a replay writes at most

var e_vis: [u8; 2097152];         // 1: visited
var e_par: [u64; 2097152];        // the state it was reached from (E_NIL: initial)
var e_how: [u64; 2097152];        // the event: 1 W, 2 S, 3 F, 4 C, 5 + d X(d)
var e_wm: [u64; 2097152];         // W's memo: successor + 1 (0: not yet)
var e_q: [u64; 2097152];          // the BFS queue
var e_tr: [u64; 4096];            // a counterexample's events, last first

var e_a: [u8; 32];
var e_s: [u8; 32];
var e_v: [u8; 32];
var e_z: [u8; 32];
var e_ch: [u8; 32];
var e_r1: [u8; 32];
var e_r2: [u8; 32];
var e_leaf: u64;          // the leaf's node id
var e_rb: u64;            // its root block
var e_val: u64;           // the value written next (alternates 5, 6)
var e_bad: u64;           // a check of the setup or a lemma failed

var e_m_lemma: [u8; 64] = "r3_eqv: lemma: r3_heat and r3_hot read cur - ep only (";
var e_m_states: [u8; 64] = "r3_eqv: states reachable ";
var e_m_of: [u8; 32] = " of 2097152, closes checked ";
var e_m_ok: [u8; 112] = "r3_eqv: ok: every close covers every change: incremental root == fresh root, any number of closes";
var e_m_fail: [u8; 112] = "r3_eqv: FAIL: a close hashes with a change pending on an unlisted leaf (incremental root != fresh root)";
var e_m_at: [u8; 40] = "r3_eqv: state before the close: d=";
var e_m_trace: [u8; 40] = "r3_eqv: trace (";
var e_m_replay: [u8; 40] = "r3_eqv: replay on the real engine: ";
var e_m_noreplay: [u8; 64] = "not run (the trace has a hash-ahead skip or a full list)";
var e_m_setup: [u8; 40] = "r3_eqv: FAIL: setup ";

@span(p, n) fn e_say(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let c = pf_r8(p, n, i);
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

@span(p, 32) fn e_key(p: u64, i: u64) -> u64 {
    pf_zero(p, 32);
    pf_w64(p, 32, 0, wadd(i, 1));
    st_keccak256(p, 32, p);
    return 0;
}

// The state's fields: d, cnt, then bits HL 0, L 1, P 2, F 3, N 4.
@total fn e_d(s: u64) -> u64 {
    return s & 255;
}

@total fn e_cnt(s: u64) -> u64 {
    return (s >> 8) & 255;
}

@total fn e_bit(s: u64, k: u64) -> u64 {
    return (s >> (16 + (k & 7))) & 1;
}

@total fn e_mk(d: u64, cnt: u64, hl: u64, l: u64, p: u64, f: u64, n: u64) -> u64 {
    return (d & 255) | ((cnt & 255) << 8) | ((hl & 1) << 16) | ((l & 1) << 17) | ((p & 1) << 18) | ((f & 1) << 19) | ((n & 1) << 20);
}

// ---- the real engine ----

fn e_acct(a: u64) -> u64 {
    let p = r3_prod(2);
    pf_zero(bufaddr(e_v), 32);
    e_v[31] = 9;
    e_key(bufaddr(e_a), a);
    r3_acct(p, bufaddr(e_a), 1, bufaddr(e_v), bufaddr(e_ch), bufaddr(e_z));
    return 0;
}

// slot j of account a set to v (0 deletes), through the ring
fn e_slot(a: u64, j: u64, v: u64) -> u64 {
    let p = r3_prod(1);
    e_key(bufaddr(e_a), a);
    e_key(bufaddr(e_s), wadd(1000, j));
    pf_zero(bufaddr(e_v), 32);
    pf_w64(bufaddr(e_v), 32, 24, bswap(v));
    r3_slot(p, bufaddr(e_a), bufaddr(e_s), bufaddr(e_v));
    return 0;
}

// account 1's slots 2..65: K (slot 0) sits under branches, so a mark
// its write leaves out is not made up by the root block's touched slots
fn e_fill() -> u64 {
    let j = 2;
    while j < 66 fuel 64 {
        e_slot(1, j, wadd(j, 50));
        j = j + 1;
    }
    return 0;
}

var e_wcur: u64;          // the replay worker's close number (r3_cur there)

unitless e_close.bn "the replay's close counter, passed to r3_close and r3_root as their close number";
fn e_close(bn: u64) -> u64 {
    e_wcur = wadd(e_wcur, 1);
    r3_close(r3_prod(3), bn);
    return r3_root(bn, bufaddr(e_r1));
}

// The leaf of account 1's slot 0 (key words in r3_kw, owner in r3_ow).
fn e_locate() -> u64 {
    e_key(bufaddr(e_a), 1);
    e_key(bufaddr(e_s), 1000);
    r3_kload(bufaddr(e_a), 1);
    r3_kload(bufaddr(e_s), 0);
    r3_isw = R3Side.Working;
    e_rb = r3_owner();
    let l = r3_walk_get(e_rb);
    r3_isw = R3Side.Producer;
    if l == 0 || l >= R3_PU {
        return 0;
    }
    let k = r3_kind(l);
    if k != R3Kind.Leaf && k != R3Kind.Long {
        return 0;
    }
    return l;
}

// State s into the leaf's header, the hot list and the flags. F is the
// list full (r3_nhl = R3_HLCAP, r3_hlfull set); at a close (cl 1) only
// the leaf's own entry is walked (the other keys' walks mark other paths).
fn e_place(s: u64, cl: u64) -> u64 {
    let cur = r3_cur & 255;
    let ep = (cur + 256 - e_d(s)) & 255;
    let ln = r3_nd(e_leaf);
    let h = load64(ln) & not(131071 << 24);
    store64(ln, h | (ep << 24) | (e_cnt(s) << 32) | (e_bit(s, 0) << 40));
    r3_nhl = 0;
    if e_bit(s, 1) == 1 {
        r3_hlrb[0] = e_rb;
        r3_hlk[0] = r3_kw[0];
        r3_hlk[1] = r3_kw[1];
        r3_hlk[2] = r3_kw[2];
        r3_hlk[3] = r3_kw[3];
        r3_nhl = 1;
    }
    if e_bit(s, 3) == 1 && cl == 0 {
        r3_nhl = R3_HLCAP;
    }
    r3_hlfull = R3HotList.Room;
    if e_bit(s, 3) == 1 {
        r3_hlfull = R3HotList.Full;
    }
    r3_nohot = e_bit(s, 4);
    return 0;
}

// The leaf's header read back into a state with l, p, f, n.
fn e_read(l: u64, p: u64, f: u64, n: u64) -> u64 {
    let h = load64(r3_nd(e_leaf));
    let cur = r3_cur & 255;
    let ep = (h >> 24) & 255;
    return e_mk((cur + 256 - ep) & 255, (h >> 32) & 255, (h >> 40) & 1, l, p, f, n);
}

// W: the real write of a new value.
fn e_w(s: u64) -> u64 {
    let i = s & E_NSM;
    if e_wm[i] != 0 {
        return wsub(e_wm[i], 1);
    }
    e_place(s, 0);
    let ops = r3_ops;
    let nhl = r3_nhl;
    e_val = 11 - (e_val & 7);
    pf_zero(bufaddr(e_v), 32);
    pf_w64(bufaddr(e_v), 32, 24, bswap(e_val));
    r3_isw = R3Side.Working;
    r3_apply_slot_kv(bufaddr(e_a), bufaddr(e_s), bufaddr(e_v));
    r3_isw = R3Side.Producer;
    // the same node (a value of the same size class)
    if e_locate() != e_leaf {
        e_bad = 1;
    }
    let listed = e_bit(s, 1);
    if r3_nhl > nhl {
        listed = 1;
    }
    let marked = 0;
    if r3_ops != ops {
        marked = 1;
    }
    // r3_nohot: every write marks
    if e_bit(s, 4) == 1 && marked == 0 {
        e_bad = 2;
    }
    let full = 0;
    if r3_hlfull == R3HotList.Full {
        full = 1;
    }
    let t = e_read(listed, 1 - marked, full, e_bit(s, 4));
    e_wm[i] = t + 1;
    return t;
}

// C: the real walk of the hot list; returns the state after the close, or
// E_NIL when the close hashes with a change pending.
fn e_c(s: u64) -> u64 {
    e_place(s, 1);
    let ops = r3_ops;
    r3_isw = R3Side.Working;
    r3_hot_mark_all();
    r3_isw = R3Side.Producer;
    let marked = 0;
    if r3_ops != ops {
        marked = 1;
    }
    if e_bit(s, 2) == 1 && marked == 0 {
        return E_NIL;
    }
    let t = e_read(0, 0, 0, e_bit(s, 4));
    // the close number moves on: d + 1
    return (t & not(255)) | ((e_d(t) + 1) & 255);
}

// S: a hash-ahead pass may leave the leaf; E_NIL when it may not.
fn e_sk(s: u64) -> u64 {
    e_place(s, 0);
    if r3_hot(load64(r3_nd(e_leaf))) == 1 && e_bit(s, 3) == 0 && e_bit(s, 4) == 0 {
        return s | (1 << 18);
    }
    return E_NIL;
}

// ---- the search ----

var e_qt: u64;
var e_closes: u64;

fn e_push(t: u64, from: u64, how: u64) -> u64 {
    let i = t & E_NSM;
    if e_vis[i] == 1 {
        return 0;
    }
    e_vis[i] = 1;
    e_par[i] = from;
    e_how[i] = how;
    if e_qt < E_NS {
        e_q[e_qt] = i;
        e_qt = wadd(e_qt, 1);
    }
    return 0;
}

// The search; returns E_NIL, or the state whose close fails.
fn e_bfs() -> u64 {
    let f = 0;
    while f < 2 fuel 2 {
        let n = 0;
        while n < 2 fuel 2 {
            let d = 0;
            while d < 256 fuel 256 {
                e_push(e_w(e_mk(d, 0, 0, 0, 0, f, n)), E_NIL, 5 + d);
                d = d + 1;
            }
            n = n + 1;
        }
        f = f + 1;
    }
    let qh = 0;
    while qh < e_qt && qh < E_NS fuel 2097152 {
        let s = e_q[qh];
        qh = qh + 1;
        e_push(e_w(s), s, 1);
        let t = e_sk(s);
        if t != E_NIL {
            e_push(t, s, 2);
        }
        e_push(s | (1 << 19), s, 3);
        e_closes = wadd(e_closes, 1);
        let c = e_c(s);
        if c == E_NIL {
            return s;
        }
        e_push(c, s, 4);
        // X(d): the leaf made again, the key's listing and the flags kept
        let d = 0;
        while d < 256 fuel 256 {
            e_push(e_w(e_mk(d, 0, 0, e_bit(s, 1), 0, e_bit(s, 3), e_bit(s, 4))), s, 5 + d);
            d = d + 1;
        }
    }
    return E_NIL;
}

// ---- the lemma: r3_heat and r3_hot read ep and cur only as cur - ep ----

var e_lh: [u64; 131072];      // per (d, cnt, HL): r3_heat's result << 9 | new cnt << 1 | HL
var e_lt: [u8; 131072];       // per (d, cnt, HL): r3_hot's answer + 1

fn e_lemma() -> u64 {
    let ln = r3_nd(e_leaf);
    let h0 = load64(ln) & not(131071 << 24);
    let cur0 = r3_cur;
    let n = 0;
    let cur = 0;
    while cur < 256 fuel 256 {
        // above bit 8 too
        r3_cur = wadd(cur0 & not(255), ((cur * 7) << 8) | cur);
        let ep = 0;
        while ep < 256 fuel 256 {
            let d = (cur + 256 - ep) & 255;
            let c = 0;
            while c < 256 fuel 256 {
                let hl = 0;
                while hl < 2 fuel 2 {
                    let hd = h0 | (ep << 24) | (c << 32) | (hl << 40);
                    let hot = r3_hot(hd);
                    store64(ln, hd);
                    let r = r3_heat(e_leaf);
                    let h1 = load64(ln);
                    // bits outside 24..39 unchanged, the close number set to cur
                    if (h1 & not(65535 << 24)) != (hd & not(65535 << 24)) || ((h1 >> 24) & 255) != cur {
                        e_bad = 3;
                    }
                    let k = (d << 9) | (c << 1) | hl;
                    let v = ((r & 3) << 9) | (((h1 >> 32) & 255) << 1) | ((h1 >> 40) & 1);
                    if k < 131072 {
                        if e_lt[k] == 0 {
                            e_lh[k] = v;
                            e_lt[k] = (hot & 1) + 1;
                        } else if e_lh[k] != v || e_lt[k] != (hot & 1) + 1 {
                            e_bad = 4;
                        }
                    }
                    n = wadd(n, 1);
                    hl = hl + 1;
                }
                c = c + 1;
            }
            ep = ep + 1;
        }
        cur = cur + 1;
    }
    r3_cur = cur0;
    store64(ln, h0);
    e_say(bufaddr(e_m_lemma), 64);
    put_num(n);
    put(' '); put('c'); put('a'); put('s'); put('e'); put('s'); put(')');
    if e_bad != 0 {
        put(' '); put('F'); put('A'); put('I'); put('L'); put(' ');
        put_num(e_bad);
    }
    put(10);
    flush();
    return e_bad;
}

// ---- the replay ----

var e_bn: u64;
unitless e_bn "the replay's close counter, passed to r3_close and r3_root as their close number";
var e_other: u64;         // account 2's next slot

// Events in e_tr[0..n) (last first) on a fresh engine; 1 when the last
// close's root differs from a fresh engine's root of the same leaves.
fn e_replay(n: u64) -> u64 {
    if r3_start(1, 0, 0) != 0 {
        return 2;
    }
    // a forked worker (r3_wsetup: r3_cur 1)
    e_wcur = 1;
    e_acct(1);
    e_acct(2);
    e_fill();
    e_bn = 1;
    e_close(1);
    e_other = 1;
    let have = 0;
    let v = 5;
    let i = n;
    if i > 4096 {
        return 4;
    }
    while i > 0 && i <= 4096 fuel 4096 {
        i = i - 1;
        let ev = e_tr[i];
        if ev == 1 {
            v = 11 - (v & 7);
            e_slot(1, 0, v);
        } else if ev == 4 {
            // another account's slot too, so the close is not empty
            e_slot(2, e_other, wadd(e_other, 100));
            e_other = wadd(e_other, 1);
            e_bn = wadd(e_bn, 1);
            if e_close(e_bn) != 0 {
                return 3;
            }
        } else if ev >= 5 {
            // close (other writes) until the close number is d, then the
            // leaf made again
            let d = wsub(ev, 5) & 255;
            let k = 0;
            while (e_wcur & 255) != d && k < 300 fuel 300 {
                e_slot(2, e_other, wadd(e_other, 100));
                e_other = wadd(e_other, 1);
                e_bn = wadd(e_bn, 1);
                e_close(e_bn);
                k = k + 1;
            }
            if have == 1 {
                e_slot(1, 0, 0);
            }
            have = 1;
            v = 11 - (v & 7);
            e_slot(1, 0, v);
        } else {
            // S and F: no replay drives a hash-ahead pass or fills the list
            return 5;
        }
    }
    rlp_copy_from(bufaddr(e_r2), 32, 0, bufaddr(e_r1), 32, 0, 32);
    // the same leaves in one close of a fresh engine
    r3_stop(r3_prod(7));
    if r3_respawn(1, 0, 0) != 0 {
        return 2;
    }
    e_acct(1);
    e_acct(2);
    e_fill();
    if have == 1 {
        e_slot(1, 0, v);
    }
    let j = 1;
    while j < e_other && j < E_OCAP fuel 4096 {
        e_slot(2, j, wadd(j, 100));
        j = j + 1;
    }
    e_close(1);
    if pf_cmp(bufaddr(e_r1), bufaddr(e_r2)) == 1 {
        return 0;
    }
    return 1;
}

@span(p, 32) fn e_hex8(p: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let b = pf_r8(p, 32, i);
        let hi = (b >> 4) & 15;
        let lo = b & 15;
        if hi < 10 {
            put(48 + hi);
        } else {
            put(87 + hi);
        }
        if lo < 10 {
            put(48 + lo);
        } else {
            put(87 + lo);
        }
        i = i + 1;
    }
    return 0;
}

fn e_ev(ev: u64) -> u64 {
    if ev == 1 {
        put('W');
    } else if ev == 2 {
        put('S');
    } else if ev == 3 {
        put('F');
    } else if ev == 4 {
        put('C');
    } else {
        put('X');
        put('(');
        put_num(wsub(ev, 5));
        put(')');
    }
    return 0;
}

// one run of the trace: " W", or " Cx256"
fn e_run(ev: u64, r: u64) -> u64 {
    if r == 0 {
        return 0;
    }
    put(' ');
    e_ev(ev);
    if r > 1 {
        put('x');
        put_num(r);
    }
    return 0;
}

// The search in this process (a child: the engine it pokes is its own):
// 0 proven, 1 a setup or lemma check failed, 2 a counterexample, its
// events in e_tr[0..e_ntr) (last first).
var e_ntr: u64;

fn e_prove() -> u64 {
    if r3_start(1, 1, 0) != 0 {
        return 1;
    }
    // close 1: two accounts, slots 0 and 1 of account 1
    e_acct(1);
    e_acct(2);
    e_fill();
    e_slot(1, 0, 5);
    e_slot(1, 1, 7);
    e_close(1);
    e_val = 5;
    e_leaf = e_locate();
    if e_leaf == 0 {
        e_say(bufaddr(e_m_setup), 40);
        put('l');
        put(10);
        flush();
        return 1;
    }
    // made by r3_new_leaf (close number, count and HL 0) in close 1 and
    // written once there: ep 1, cnt 1, HL 0
    if ((load64(r3_nd(e_leaf)) >> 24) & 131071) != 1 + (1 << 8) {
        e_bad = 5;
    }
    if e_lemma() != 0 {
        return 1;
    }
    let bad = e_bfs();
    e_say(bufaddr(e_m_states), 64);
    put_num(e_qt);
    e_say(bufaddr(e_m_of), 32);
    put_num(e_closes);
    put(10);
    if e_bad != 0 {
        e_say(bufaddr(e_m_setup), 40);
        put_num(e_bad);
        put(10);
        flush();
        return 1;
    }
    if bad == E_NIL {
        e_say(bufaddr(e_m_ok), 112);
        put(10);
        flush();
        return 0;
    }
    e_say(bufaddr(e_m_fail), 112);
    put(10);
    e_say(bufaddr(e_m_at), 40);
    put_num(e_d(bad));
    put(' '); put('c'); put('n'); put('t'); put('='); put_num(e_cnt(bad));
    put(' '); put('H'); put('L'); put('='); put_num(e_bit(bad, 0));
    put(' '); put('l'); put('i'); put('s'); put('t'); put('e'); put('d'); put('='); put_num(e_bit(bad, 1));
    put(' '); put('p'); put('e'); put('n'); put('d'); put('i'); put('n'); put('g'); put('='); put_num(e_bit(bad, 2));
    put(' '); put('f'); put('u'); put('l'); put('l'); put('='); put_num(e_bit(bad, 3));
    put(' '); put('n'); put('o'); put('h'); put('o'); put('t'); put('='); put_num(e_bit(bad, 4));
    put(10);
    // the trace: the failing close, then back to an initial state
    e_tr[0] = 4;
    let n = 1;
    let s = bad & E_NSM;
    let k = 0;
    while s != E_NIL && n < 4096 && k < 4096 fuel 4096 {
        let i = s & E_NSM;
        e_tr[n] = e_how[i];
        n = n + 1;
        s = e_par[i];
        k = k + 1;
    }
    e_say(bufaddr(e_m_trace), 40);
    put_num(n);
    put(' '); put('e'); put('v'); put('e'); put('n'); put('t'); put('s'); put(')'); put(':');
    // run-length: "C x256"
    let i = n;
    let prev = 0;
    let r = 0;
    while i > 0 && i <= 4096 fuel 4096 {
        i = i - 1;
        let ev = e_tr[i];
        if ev == prev && r < 4096 {
            r = r + 1;
        } else {
            e_run(prev, r);
            prev = ev;
            r = 1;
        }
    }
    e_run(prev, r);
    put(10);
    flush();
    e_ntr = n;
    return 2;
}

// The proof runs in a child (it writes the leaf's header and the hot list
// of its own inline engine); a counterexample's trace comes back through a
// shared page and is replayed here on a fresh engine with a forked worker.
fn main() -> u64 {
    keccak_use_jit();
    r3_config(0, 0);
    e_key(bufaddr(e_ch), 777);
    let sh = os_shm(65536, 0, R3S_HALT);
    let pid = r3s_fork();
    if pid == 0 {
        let v = e_prove();
        pf_w64(sh, 65536, 0, v + 1);
        let q = 0;
        while q < e_ntr && q < 4096 fuel 4096 {
            pf_w64(sh, 65536, 16 + (q << 3), e_tr[q]);
            q = q + 1;
        }
        pf_w64(sh, 65536, 8, e_ntr);
        flush();
        return 0;
    }
    if pid > 18446744073709547520 {
        return 1;
    }
    r3s_reap(pid, 0);
    let v = pf_r64(sh, 65536, 0);
    if v == 1 {
        return 0;
    }
    if v != 3 {
        e_say(bufaddr(e_m_setup), 40);
        put_num(v);
        put(10);
        flush();
        return 1;
    }
    let n = pf_r64(sh, 65536, 8);
    let q = 0;
    while q < n && q < 4096 fuel 4096 {
        e_tr[q] = pf_r64(sh, 65536, 16 + (q << 3));
        q = q + 1;
    }
    let rr = e_replay(n);
    e_say(bufaddr(e_m_replay), 40);
    if rr == 1 {
        put('r'); put('o'); put('o'); put('t'); put(' ');
        e_hex8(bufaddr(e_r2));
        put(' '); put('!'); put('='); put(' '); put('f'); put('r'); put('e'); put('s'); put('h'); put(' ');
        e_hex8(bufaddr(e_r1));
    } else if rr == 0 {
        put('r'); put('o'); put('o'); put('t'); put('s'); put(' '); put('a'); put('g'); put('r'); put('e'); put('e');
    } else if rr == 5 {
        e_say(bufaddr(e_m_noreplay), 64);
    } else {
        put('e'); put('r'); put('r'); put(' ');
        put_num(rr);
    }
    put(10);
    flush();
    return 1;
}
