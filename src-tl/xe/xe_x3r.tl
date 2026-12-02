// xe_x3r.tl: x3's ring and seen table made exact without the leader's
// reads (TL_X3_COV=1), so x3_ring_need reads nothing on L (prefix x3r_;
// docs/engine/xe_x3.md "The ring and the seen table", "Coverage").
//
// x3's cache is exact for the ring once every ring slot is held in its
// epoch (xe_x4.tl x4_covered: x3_hln >= XE_RN): every live seen entry then
// has a cell, so (a), (b) and (c) of x3_ring_need read nothing. A full ring
// comes round only after 3,000,000 hot transactions in one epoch; until
// then each candidate costs up to three node reads on L (over disk3 a
// record-table miss, the nonce tables' lookup and a fill each, ~1 us; in
// memory ~70 ns). TL_X3_COV=1 makes coverage hold from the start:
//
//   in memory   the whole ring read once an epoch (x3_ring_sync over it,
//               as TL_XE=4's x4_ring_load does), a one-time cost
//               (x3_once_us);
//   over disk3  disk3's feeder process reads its nonce tables a window of
//               X3R_N indices at a time (node/state_disk3_hot.tl d3hd_*:
//               each index's hash and its seen value, the committed values
//               at the tables' epoch S, with P their ring pointer), off L,
//               up to X3R_K windows asked at once (one a slot of the
//               feeder's channel); L installs up to TL_X3R_PER answered
//               windows a block (default 4: x3r_step, before x3_ring_need)
//               and asks for the next ones. It never waits.
//
// Installing a window (x3r_take), with T the kernel's pointer (the sealed
// tip's ring pointer), between blocks:
//   (w) first every slot of P .. T - 1 not held is read through x3_ring_sync
//       (the tip's values): those are the only slots a commit after S or a
//       pending block can have written. Held slots there hold the tip's
//       hash already (I1).
//   (i) then each tuple (i, h, v) with i outside P .. T - 1 and not held:
//       ring[i] := h, held (I1: no write of slot i after S, so the tip's
//       ring[i] is h); a cell (h, i, v) put when v is nonzero and h has no
//       cell. seen[h] changes after S only by a write of a slot in
//       P .. T - 1: an insert of h there (that slot is held after (w), and
//       the insert left h a cell, the kernel's or x3_ring_sync's, so h is
//       skipped), or an eviction of h from a slot there (the node zeroed
//       seen[h] only because v was at most that block's time: I2's second
//       case). A cell is only put naming a slot held from here (I1, I2
//       hold after).
// Windows are installed in any order (each tuple's install is on its own:
// (w) runs before each). When the epoch changes (a drop) every window is
// due again, and an answer asked in an earlier epoch is dropped; a window
// answered while the tables changed (2) is asked again. Once every
// index was offered, any slot still not held is read through x3_ring_sync
// (none expected), and coverage holds (x4_covered).
//
// TL_X3R_WAIT=1 (tests): L waits on the feeder for every window in its
// first step, so a short run covers through the same install.
// TL_X3R_CHECK=1 (tests): every slot a window installs is read back from
// the node at the tip (its hash, and its hash's seen value: equal, or 0);
// a difference counts in x3r_bad. x3r_chk counts the slots checked.
// TL_X3_STRICT=1 (tests): once covered in an epoch, x3_ring_need taking its
// read path counts in x3r_bad, and so does a load that gave up (x3r_st 3);
// the tests require x3r_bad=0 (counted, not halted: no halt site added,
// docs/ARCHITECTURE.md's halt ratchet).
// Counters on the XP and RESULT lines: x3r_cov (1 covered), x3r_ins (slots
// installed from windows), x3r_win (slots read on L by (w) and the end),
// x3r_us (L's us for it, a one-time cost), x3r_ns (windows not still).

use std::bytes;

@deterministic;

// A knob or a one-shot flag of this file (a machine, not a number).
enum X3rFlag {
    Off,
    On,
}

// The load's state this epoch (x3r_st).
enum X3rSt {
    Loading,   // windows asked for and installed
    Covered,   // every slot held with the clean-genesis token (x4_covered)
    Held,      // every slot held, no token (yet): only the candidates' own seen reads stay
    Gave,      // a value did not read: on demand this epoch
}

// A window of the ring this epoch (x3r_wst).
enum X3rWin {
    Due,       // to be asked for
    Asked,     // asked in a slot of the dump channel
    Done,      // installed
}

const X3R_N = 65536;               // ring indices a window (node/state_disk3_hot.tl D3HD_N)
const X3R_K = 8;                   // windows asked at once (node/state_disk3_hot.tl D3HD_K)
const X3R_NW = 46;                 // windows in the ring: XE_RN / X3R_N rounded up
const X3R_PER = 4;                 // windows installed a block by default (TL_X3R_PER)
const X3R_WMAX = 1000000;          // P .. T longer than this: the window skipped (asked again)

var x3r_on: X3rFlag;                   // TL_X3_COV: 1 on, 0 off
var x3r_strict: X3rFlag;               // TL_X3_STRICT: 1 halts on a ring read on L once covered
var x3r_ready: X3rFlag;
var x3r_ep: u64;                   // x3_ep + 1 of the epoch the load belongs to (0 none)
var x3r_st: X3rSt;                   // 0 loading, 1 covered, 2 loaded without the clean-genesis token, 3 gave up (this epoch)
// per window w (ring indices X3R_N w ..) its state (x3r_wst); per slot k the window it asked for plus 1 (0 idle) and the
// epoch it asked in plus 1 (x3r_sw, x3r_sep)
var x3r_wst: [X3rWin; 64];
var x3r_sw: [u64; 8];
var x3r_sep: [u64; 8];
var x3r_wdone: u64;                // windows installed this epoch
var x3r_per: u64;                  // TL_X3R_PER: windows installed a block at most
var x3r_k5: [u8; 16] = "TL_X3R_PER=";
var x3r_cep: u64;                  // x3_ep + 1 of the last epoch covered (strict)
var x3r_l_us: u64;                 // us of this proposal's step (one-time costs)
var x3r_n_us: u64;
var x3r_n_ins: u64;
var x3r_n_win: u64;
var x3r_n_ns: u64;
var x3r_n_cov: u64;
var x3r_n_late: u64;               // tokens minted after the first epoch's try (x3r_step)
var x3r_t0: u64;                   // imp_now_us of the first step (0 none)
var x3r_t1: u64;                   // us from the first step to the first coverage (0 not yet)
var x3r_nstep: u64;                // steps taken (blocks with hot candidates)
var x3r_b1: u64;                   // steps taken when coverage first held (0 not yet)
var x3r_info: [u8; 16];          // xn_ring_dump_get's answer: tuples written, P
var x3r_k1: [u8; 16] = "TL_X3_COV=";
var x3r_k2: [u8; 16] = "TL_X3_STRICT=";
var x3r_k3: [u8; 16] = "TL_X3R_WAIT=";
var x3r_wait: X3rFlag;                 // TL_X3R_WAIT: 1 (tests) L waits on the feeder for every window
var x3r_k4: [u8; 16] = "TL_X3R_CHECK=";
var x3r_check: X3rFlag;                // TL_X3R_CHECK: 1 (tests) every slot installed read back from the node; a difference halts (75)
var x3r_n_chk: u64;
var x3r_n_bad: u64;                 // strict and check failures (tests: x3r_bad must be 0)
var x3r_gave: X3rFlag;                 // 1 once a gave-up load was counted (this epoch)
var x3r_ci: [u8; 32];
var x3r_ck: [u8; 32];
var x3r_cv: [u8; 32];

fn x3r_init() -> u64 {
    if x3r_ready == X3rFlag.On {
        return 0;
    }
    x3r_ready = X3rFlag.On;
    x3r_on = X3rFlag.Off;
    if xe_getenv(bufaddr(x3r_k1), 10) == 1 {
        x3r_on = X3rFlag.On;
    }
    x3r_strict = X3rFlag.Off;
    if xe_getenv(bufaddr(x3r_k2), 13) == 1 {
        x3r_strict = X3rFlag.On;
    }
    x3r_wait = X3rFlag.Off;
    if xe_getenv(bufaddr(x3r_k3), 12) == 1 {
        x3r_wait = X3rFlag.On;
    }
    x3r_check = X3rFlag.Off;
    if xe_getenv(bufaddr(x3r_k4), 13) == 1 {
        x3r_check = X3rFlag.On;
    }
    x3r_per = xe_getenv(bufaddr(x3r_k5), 11);
    if x3r_per == 0 || x3r_per > X3R_K {
        x3r_per = X3R_PER;
    }
    return 0;
}

// 1 when coverage may be claimed under TL_XE=3 (xe_x4.tl x4_covered).
@total fn x3r_cov_on() -> u64 {
    if x3r_on == X3rFlag.On {
        return 1;
    }
    return 0;
}

// The ring distance from a to b (b - a mod XE_RN), both below XE_RN.
@total fn x3r_fwd(a: u64, b: u64) -> u64 {
    let d = wsub(wadd(b, XE_RN), a);
    if d >= XE_RN {
        d = wsub(d, XE_RN);
    }
    return d;
}

fn x3r_held(i: u64) -> u64 {
    if i >= XE_RN {
        return 1;
    }
    if load64(x3_rsl(i)) == x3_ep {
        return 1;
    }
    return 0;
}

// Every slot of the d from p on that is not held, read through
// x3_ring_sync in runs. 1, else 0 (a value did not read).
fn x3r_runs(p: u64, d: u64) -> u64 {
    if p >= XE_RN {
        return 0;
    }
    let k = 0;
    let rs = 0;
    let rn = 0;
    let i = p;
    while k < d && k < XE_RN fuel XE_RN {
        if x3r_held(i) == 0 {
            if rn == 0 {
                rs = i;
            }
            rn = wadd(rn, 1);
        } else if rn > 0 {
            if rs >= XE_RN || rn > XE_RN || x3_ring_sync(rs, rn) == 0 {
                return 0;
            }
            x3r_n_win = wadd(x3r_n_win, rn);
            rn = 0;
        }
        i = i + 1;
        if i >= XE_RN {
            i = 0;
        }
        k = k + 1;
    }
    if rn > 0 {
        if rs >= XE_RN || rn > XE_RN || x3_ring_sync(rs, rn) == 0 {
            return 0;
        }
        x3r_n_win = wadd(x3r_n_win, rn);
    }
    return 1;
}

// TL_X3R_CHECK=1: slot i just installed with hash rs and seen value e
// read back from the node at the tip: ring[i] must be the hash, and
// seen[hash] e or 0 (I2's second case). 1 (counted in x3r_bad) when not.
@span(rs, 32) fn x3r_chk(i: u64, rs: u64, e: u64) -> u64 {
    let ci = bufaddr(x3r_ci);
    let ck = bufaddr(x3r_ck);
    let cv = bufaddr(x3r_cv);
    let nm = xe_fixa_nm();
    hd_u64_32(ci, i);
    hd_map(ck, ci, 32, HD_RING);
    let bad = 0;
    if xn_rd(nm, ck, 0, cv) == 0 || mem_eq(cv, rs, 32) == 0 {
        bad = 1;
    } else if std_bytes_is_zero32(rs) == 0 {
        hd_map(ck, rs, 32, HD_SEEN);
        if xn_rd(nm, ck, 0, cv) == 0 || hd_iszero(cv, 24) == 0 {
            bad = 1;
        } else {
            let nv = bswap(load64(cv + 24));
            if nv != e && nv != 0 {
                bad = 1;
            }
        }
    }
    x3r_n_chk = wadd(x3r_n_chk, 1);
    x3r_n_bad = wadd(x3r_n_bad, bad);
    return bad;
}

// (w) and (i): the answered window installed. 1, 0 when it was skipped
// (asked again), 2 when the load gives up (a value did not read, or the
// answer is not the window asked for).
fn x3r_take(k: u64, ri: u64, rn: u64) -> u64 {
    let n = load64(bufaddr(x3r_info));
    let p = load64(bufaddr(x3r_info) + 8);
    let t = load64(xe_misc() + XM_PTR);
    if p >= XE_RN || t >= XE_RN || n > X3R_N || n > rn {
        return 2;
    }
    let d = x3r_fwd(p, t);
    if d > X3R_WMAX {
        return 0;
    }
    if x3r_runs(p, d) == 0 {
        return 2;
    }
    let mm = xe_mm();
    let j = 0;
    while j < n && j < X3R_N fuel X3R_N {
        let tu = xn_ring_dump_at(k, j);
        let i = wsub(load64(tu), 1);
        if i >= XE_RN || i != wadd(ri, j) % XE_RN {
            return 2;
        }
        if x3r_held(i) == 0 && x3r_fwd(p, i) >= d {
            if hd_iszero(tu + 64, 24) == 0 {
                return 2;
            }
            let rs = xe_ring(i);
            hd_copy(rs, tu + 32, 32);
            x3_hold(i);
            x3r_n_ins = wadd(x3r_n_ins, 1);
            let e = bswap(load64(tu + 88));
            if e != 0 && std_bytes_is_zero32(rs) == 0 && xe_seen_find(mm, rs) == 0 {
                xe_seen_put(mm, rs, i, e);
            }
            if x3r_check == X3rFlag.On {
                x3r_chk(i, rs, e);
            }
        }
        j = j + 1;
    }
    if n < rn {
        return 0;
    }
    return 1;
}

// The first coverage of the process (x3r_cov_us, x3r_cov_blk on the XP and
// RESULT lines): the us and the steps since the first step.
fn x3r_mark_cov() -> u64 {
    if x3r_t1 == 0 {
        let now = imp_now_us();
        x3r_t1 = 1;
        if now > x3r_t0 {
            x3r_t1 = wsub(now, x3r_t0);
        }
        x3r_b1 = x3r_nstep;
    }
    return 0;
}

// The load's end: any slot still not held read through x3_ring_sync (none
// expected: (w) and (i) hold every index), then covered, else gave up.
fn x3r_finish() -> u64 {
    if x4_covered() == 0 {
        let t = load64(xe_misc() + XM_PTR);
        if x3r_runs(t, XE_RN) == 0 {
            x3r_st = X3rSt.Gave;
            return 0;
        }
    }
    if x4_covered() == 1 {
        x3r_st = X3rSt.Covered;
        x3r_cep = wadd(x3_ep, 1);
        x3r_n_cov = wadd(x3r_n_cov, 1);
        x3r_mark_cov();
        return 1;
    }
    let gc = x3_gc;
    if gc == 0 {
        // every slot held, but no clean-genesis token (yet): x3_ring_need's
        // (a) and (b) read nothing, its candidates' own seen reads stay;
        // covered once the token is minted (x3r_step)
        x3r_st = X3rSt.Held;
        return 0;
    }
    x3r_st = X3rSt.Gave;
    return 0;
}

// In memory: the whole ring read once an epoch (x4_ring_load's read), its
// reads apart from x3_rfill_n.
fn x3r_mem() -> u64 {
    let p0 = load64(xe_misc() + XM_PTR);
    if p0 >= XE_RN {
        x3r_st = X3rSt.Gave;
        return 0;
    }
    let rn = x3_l_rfn;
    let ok = x3_ring_sync(p0, XE_RN);
    x3_l_rfn = rn;
    if ok == 0 {
        x3r_st = X3rSt.Gave;
        return 0;
    }
    return x3r_finish();
}

// Window w's first ring index and length.
@total fn x3r_wi(w: u64) -> u64 {
    return wmul(w, X3R_N);
}
@total fn x3r_wn(w: u64) -> u64 {
    let i = wmul(w, X3R_N);
    if i >= XE_RN {
        return 0;
    }
    let n = XE_RN - i;
    if n > X3R_N {
        return X3R_N;
    }
    return n;
}

// Over disk3: every slot's answer taken (up to x3r_per installed this
// block; one asked in an earlier epoch dropped), then each idle slot asks
// for the next due window. Once every window is installed, the load ends.
fn x3r_poll() -> u64 {
    let ep1 = wadd(x3_ep, 1);
    let ins = 0;
    let k = 0;
    while k < X3R_K fuel X3R_K {
        let w1 = x3r_sw[k];
        if w1 != 0 && x3r_st == X3rSt.Loading {
            let w = wsub(w1, 1);
            let r = xn_ring_dump_get(k, bufaddr(x3r_info));
            if r != 0 && x3r_sep[k] != ep1 {
                // asked before a drop: the window is due again (x3r_step
                // reset it), the answer dropped
                x3r_sw[k] = 0;
            } else if r == 1 && ins < x3r_per && w < X3R_NW {
                x3r_sw[k] = 0;
                let t = x3r_take(k, x3r_wi(w), x3r_wn(w));
                if t == 2 {
                    x3r_st = X3rSt.Gave;
                } else if t == 1 {
                    x3r_wst[w] = X3rWin.Done;
                    x3r_wdone = wadd(x3r_wdone, 1);
                } else {
                    x3r_wst[w] = X3rWin.Due;
                }
                ins = ins + 1;
            } else if r == 2 && w < X3R_NW {
                x3r_sw[k] = 0;
                x3r_wst[w] = X3rWin.Due;
                x3r_n_ns = wadd(x3r_n_ns, 1);
            }
        }
        k = k + 1;
    }
    if x3r_st == X3rSt.Loading && x3r_wdone >= X3R_NW {
        x3r_finish();
    }
    // the idle slots ask for the due windows, lowest first
    let w2 = 0;
    let k2 = 0;
    while k2 < X3R_K && x3r_st == X3rSt.Loading fuel X3R_K {
        if x3r_sw[k2] == 0 {
            while w2 < X3R_NW && x3r_wst[w2] != X3rWin.Due fuel X3R_NW {
                w2 = w2 + 1;
            }
            if w2 < X3R_NW && x3r_wn(w2) > 0 {
                if xn_ring_dump_req(k2, x3r_wi(w2), x3r_wn(w2)) == 1 {
                    x3r_sw[k2] = wadd(w2, 1);
                    x3r_sep[k2] = ep1;
                    x3r_wst[w2] = X3rWin.Asked;
                }
                w2 = w2 + 1;
            }
        }
        k2 = k2 + 1;
    }
    return 0;
}

// Before x3_ring_need, on L (x3_hot): a step of the load. It never waits
// (but with TL_X3R_WAIT=1).
fn x3r_step() -> u64 {
    x3r_l_us = 0;
    x3r_init();
    if x3r_on == X3rFlag.Off {
        return 0;
    }
    if x3r_t0 == 0 {
        x3r_t0 = imp_now_us();
        if x3r_t0 == 0 {
            x3r_t0 = 1;
        }
    }
    x3r_nstep = wadd(x3r_nstep, 1);
    // the clean-genesis token, when the first epoch's try found none yet
    // and the backend's check has since passed (over disk3: the nonce
    // tables' clean-ring token, xe_nst_d3.tl xn_gnm)
    if x3_gtry == 1 && x3_gc == 0 && xn_gnm() == 1 {
        x3_gc = x3_gclean();
        x3r_n_late = wadd(x3r_n_late, 1);
    }
    let dump = xn_ring_dump_has();
    if xe_x4 == 1 && dump == 0 {
        return 0;                    // TL_XE=4 in memory: x4_ring_load
    }
    if x3r_ep != wadd(x3_ep, 1) {
        x3r_ep = wadd(x3_ep, 1);
        x3r_st = X3rSt.Loading;
        x3r_wdone = 0;
        let w = 0;
        while w < 64 fuel 64 {
            x3r_wst[w] = X3rWin.Due;
            w = w + 1;
        }
        x3r_gave = X3rFlag.Off;
    }
    if x3r_st == X3rSt.Held && x4_covered() == 1 {
        x3r_st = X3rSt.Covered;                  // the token came after the load
        x3r_cep = wadd(x3_ep, 1);
        x3r_n_cov = wadd(x3r_n_cov, 1);
        x3r_mark_cov();
    }
    if x3r_st != X3rSt.Loading {
        return 0;
    }
    let t0 = imp_now_us();
    if x4_covered() == 1 {
        x3r_finish();
    } else if dump == 0 {
        x3r_mem();                   // in memory: the whole ring read here
    } else {
        x3r_poll();
        // TL_X3R_WAIT=1 (tests): L waits on the feeder for every window,
        // so a short run loads the whole ring through the same install
        let it = 0;
        while x3r_wait == X3rFlag.On && x3r_st == X3rSt.Loading && it < 4096 fuel 4096 {
            let k = 0;
            while k < X3R_K && x3r_st == X3rSt.Loading fuel X3R_K {
                if x3r_sw[k] != 0 && xn_ring_dump_wait(k) == 0 {
                    x3r_st = X3rSt.Gave;
                }
                k = k + 1;
            }
            x3r_poll();
            it = it + 1;
        }
    }
    let t1 = imp_now_us();
    if t1 > t0 {
        x3r_l_us = t1 - t0;
        x3r_n_us = wadd(x3r_n_us, x3r_l_us);
    }
    if x3r_strict == X3rFlag.On && x3r_st == X3rSt.Gave && x3r_gave == X3rFlag.Off {
        x3r_gave = X3rFlag.On;
        x3r_n_bad = wadd(x3r_n_bad, 1);
    }
    return 0;
}

// x3_ring_need about to read the node (not covered): with TL_X3_STRICT=1,
// a halt when this epoch was covered (coverage lost without a drop).
fn x3r_need_reads() -> u64 {
    if x3r_strict == X3rFlag.On && x3r_cep != 0 && x3r_cep == wadd(x3_ep, 1) {
        x3r_n_bad = wadd(x3r_n_bad, 1);
    }
    return 0;
}

// " x3r_on=... x3r_cov=... x3r_ins=... x3r_win=... x3r_us=... x3r_ns=...
// x3r_late= x3r_gc= x3r_cov_us= x3r_cov_blk=" on the XP line (t 0: this
// proposal's us) or the RESULT line (t 1: totals), always (zeros when off;
// x3r_cov_us the us from the first step to the first coverage, x3r_cov_blk
// the steps taken by then, 0 for not yet).
fn x3r_print(t: u64) -> u64 {
    x3r_init();
    put(' '); put('x'); put('3'); put('r'); put('_'); put('o'); put('n'); put('=');
    if x3r_on == X3rFlag.On {
        put_num(1);
    } else {
        put_num(0);
    }
    put(' '); put('x'); put('3'); put('r'); put('_'); put('c'); put('o'); put('v'); put('=');
    if x3r_st == X3rSt.Covered && x3r_ep == wadd(x3_ep, 1) {
        put_num(1);
    } else {
        put_num(0);
    }
    put(' '); put('x'); put('3'); put('r'); put('_'); put('i'); put('n'); put('s'); put('=');
    put_num(x3r_n_ins);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('w'); put('i'); put('n'); put('=');
    put_num(x3r_n_win);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('u'); put('s'); put('=');
    if t == 0 {
        put_num(x3r_l_us);
    } else {
        put_num(x3r_n_us);
    }
    put(' '); put('x'); put('3'); put('r'); put('_'); put('n'); put('s'); put('=');
    put_num(x3r_n_ns);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('l'); put('a'); put('t'); put('e'); put('=');
    put_num(x3r_n_late);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('g'); put('c'); put('=');
    let gc = x3_gc;
    if gc != 0 {
        put_num(1);
    } else {
        put_num(0);
    }
    put(' '); put('x'); put('3'); put('r'); put('_'); put('c'); put('o'); put('v'); put('_'); put('u'); put('s'); put('=');
    put_num(x3r_t1);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('c'); put('o'); put('v'); put('_'); put('b'); put('l'); put('k'); put('=');
    put_num(x3r_b1);
    put(' '); put('x'); put('3'); put('r'); put('_'); put('w'); put('d'); put('=');
    put_num(x3r_wdone);
    if x3r_check == X3rFlag.On {
        put(' '); put('x'); put('3'); put('r'); put('_'); put('c'); put('h'); put('k'); put('=');
        put_num(x3r_n_chk);
    }
    if x3r_check == X3rFlag.On || x3r_strict == X3rFlag.On {
        put(' '); put('x'); put('3'); put('r'); put('_'); put('b'); put('a'); put('d'); put('=');
        put_num(x3r_n_bad);
    }
    return 0;
}
