// xe_shard.tl: TL_XE_SHARD=P (2 to 8; off by default) under TL_XE=3 and
// TL_XE=4: the hot segment's candidates run on P shards by sender instead
// of the leader's serial kernel loop. Prefix xsd_.
//
// The shards are xe_par.tl's pool (src-tl/xe/xe_pool.tl, docs/engine/
// xe_parallel.md): P - 1 processes forked once and the leader L itself as
// shard 0. A round (xe_par.tl xy_par) checks its positions against
// xe_parallel.md's conservative conditions and the deferral hook
// (xe_shfb.tl), then applies them as per-shard commutative deltas: each
// account's debits and credits by its owner shard (a recipient another
// shard owns gets the amount as a credit message), the fee manager's
// balance and collected fees as the shards' fee sums merged in shard order
// by L, the ring slots and seen entries by the hashes' owners (evictions
// before inserts), the ring pointer once. xe_x3.tl x3_hot drives the
// rounds (x3_sh_round): a round over the remaining candidates whose gas
// limits fit in what is left of the block; when a position is flagged, the
// positions before it run again as a round of their own (a flagged round
// writes nothing), the flagged one runs serially through xe_tx1 as TL_XE=3
// runs it, and the rest start a new round. So the hot segment, its result
// cells and the arenas are what the serial loop leaves, and receipts,
// logs, bloom and gas follow from them as before.
//
// What the shards read and write, all shared and mapped before their fork:
// the kernel's state (xe_nb.tl xe_mm maps it shared when TL_XE_SHARD is
// set), the round's records (L copies each
// position's first XSD_RECB bytes, every field the round reads, into a
// staging slab here: the records' own slab, admission's or the feed's, is
// mapped after the node's startup), the refs (0 .. n - 1 into the staging
// slab, written once), the result cells (copied into x3's after the
// round), and the pool's own arenas and debit and credit columns
// (xe_par.tl). The pool forks at the node's startup, before any other fork
// (xe_glue.tl xe_warm: the process is small then; the offline builder's
// main, first), never on the block path; at the
// first round L pins each shard to a CPU in its own L3 (lib/layout.tl: the
// free cores first, then their SMT siblings; never another L3, so no
// barrier crosses a CCD), and runs with fewer shards when that L3 has too
// few CPUs.

@deterministic;

const XSD_PMAX = 8;
const XSD_NMAX = 4096;             // positions a round, at most (a longer segment takes several)
const XSD_REFB = 16384;            // XSD_NMAX * 4: the refs (u32)
const XSD_RESB = 32768;            // XSD_NMAX * XE_RES: a round's result cells
const XSD_STGB = 1048576;          // XSD_NMAX * XR_SZ: the staged records
const XSD_RECW = 20;               // words staged a record: XR_IDX .. XR_REPLAY + 32 (xe_par.tl xy_txa's fields)
const XSD_SPIN = 200000;           // TSC ticks a shard polls before sleeping

var xsd_k1: [u8; 16] = "TL_XE_SHARD=";
var xsd_k2: [u8; 24] = "TL_XE_SHARD_RERUN=";   // 1: a flagged round's prefix runs again as a round (step 1's way), not applied in place
var xsd_k3: [u8; 16] = "TL_XE_SRC=";      // xe's intake (xe_in.tl xin_want): the fork waits for its allocator (xsd_fork)
var xsd_k4: [u8; 24] = "TL_XE_SHARD_STAGE=";   // 1: rounds stage their records even when the shards hold admission's slab (step 1's way)
var xsd_k5: [u8; 24] = "TL_XE_SHARD_CORES=";   // 1: P - 1 cores of L's L3 set apart for the shards before the workers fork (xsd_cores)
enum XsdKnob {
    Unread,
    Read,
}
var xsd_rd: XsdKnob;               // Read once the knob was read
@range(8) var xsd_p: u64;          // shards (0: off)
@range(8) var xsd_np: u64;         // the pool's processes (L included)
var xsd_up: u64;                   // xsd_start: 0 not started, 2 ran (xsd_live says whether the pool runs), 3 mapped, its fork left to xsd_fork
enum XsdLive {
    Down,
    Up, // the pool runs (forked by xsd_start, or xsd_fork)
}
var xsd_live: XsdLive;
enum XsdRecs {
    Staged, // a round's records copied into the staging slab
    InPlace, // the pool forked after xe's allocator (xsd_fork): rounds read admission's records in place
}
var xsd_dir: XsdRecs;
var xsd_drefs_p: u64;              // a direct round's refs, admission's slots (shared, XSD_REFB)
enum XsdPin {
    Unplaced,
    Placed, // the first round placed the shards
}
var xsd_pinned: XsdPin;
enum XsdCpus {
    Free,
    NoneFree, // no CPU of L's L3 was free for a shard: the serial kernel
}
var xsd_bad: XsdCpus;              // NoneFree when no CPU of L's L3 was free for a shard: the serial kernel
var xsd_refs: [u8; 16384];         // the refs 0 .. XSD_NMAX - 1, written before the fork (each shard its copy)
var xsd_res_p: u64;                // the round's result cells (shared)
var xsd_stg_p: u64;                // the staged records (shared)
var xsd_res0: [u8; 32768];         // what the getters give before xsd_start mapped them (never used: xsd_ready)
var xsd_stg0: [u8; 1048576];
var xsd_dg: [u8; 32];              // xy_par's digest words (unused)
var xsd_skip: u64;                 // x3_sh_round: candidates below this run serially (this block)
var xsd_hi: u64;                   // x3_hot: candidates below this a round ran (this block)
var xsd_fl: u64;                   // flagged rounds this block
var xsd_k6: [u8; 24] = "TL_XE_SHARD_FLCAP=";   // flagged rounds a block, at most (default XSD_FLCAP), before its rest runs serially
const XSD_FLCAP = 8;
var xsd_flcap: u64;                // 0 until read
// a proposal's (l) and the run's (n) deferrals by the first flag's reason
// (xe_par.tl XY_F_*): shape (STATIC, INV), balance (FEE, AMT), zero (ZSND,
// ZRCV), hash/ring (REPLAY, RING, DUP, EVINS), other (OVF, FEEOVF, the
// hook); sticky: positions a round skipped for a stopped sender; cap:
// blocks that reached the flag cap (their rest on the serial kernel)
var xsd_l_dr: [u64; 5];
var xsd_n_dr: [u64; 5];
var xsd_l_stk: u64;
var xsd_n_stk: u64;
var xsd_l_cap: u64;
var xsd_n_cap: u64;
// the last proposal's (l) and the run's (n) counters
var xsd_l_rnd: u64;                // rounds that ran
var xsd_l_def: u64;                // positions the leader's serial kernel ran (deferred, or no round)
var xsd_l_ptx: u64;                // positions run on the shards
var xsd_l_us: u64;                 // us of the rounds (xy_par's calls)
var xsd_l_tk: u64;                 // TSC ticks of the same
var xsd_l_bar: u64;                // ticks the leader waited at the rounds' barriers
var xsd_l_atk: u64;                // ticks of route and phase A (to the second barrier)
var xsd_l_mtk: u64;                // ticks of the merge check, decision and apply
var xsd_l_fbus: u64;               // us of the serial kernel's positions
var xsd_l_sus: u64;                // us staging the rounds' records
var xsd_n_rnd: u64;
var xsd_n_def: u64;
var xsd_n_ptx: u64;
var xsd_n_us: u64;
var xsd_n_tk: u64;
var xsd_n_bar: u64;
var xsd_n_atk: u64;
var xsd_n_mtk: u64;
var xsd_n_fbus: u64;
var xsd_n_sus: u64;
var xsd_cpu: [u64; 8];             // shard s's CPU (s >= 1)
var xsd_l_sok: u64;                // the serial kernel's positions that succeeded
var xsd_n_sok: u64;
var xsd_n_fr: [u64; 16];           // flags by reason (xe_par.tl XY_F_*), the run's
var xsd_pl: [u64; 4096];           // x3_sh_round: the candidates left out of the round (kernel refusals before any state read)
var xsd_sq: [u64; 4096];           // x3_sh_round: position q's candidate
var xsd_pcw: [u64; 32768];         // a left-out candidate's result word (status | gas << 8), by candidate
var xsd_pst: [u64; 32768];         // its stamp: xsd_ser of the proposal that ran it
var xsd_ser: u64;                  // the proposal's serial (xsd_block)
var xsd_pcell: [u8; 64];           // the result cell a left-out candidate runs into
var xsd_l_skp: u64;                // candidates left out of rounds, run on L's serial kernel at staging
var xsd_n_skp: u64;
var xsd_l_pre: u64;                // rounds x3_sh_round ended before a position phase A flags whatever the state (xe_par.tl xy_inv_any)
var xsd_n_pre: u64;
var xsd_l_pfx: u64;                // flagged rounds whose positions below the flag were applied in place (xe_par.tl xy_prefix)
var xsd_n_pfx: u64;

// P, or 0 when off (TL_XE_SHARD unset, or outside 2..8).
fn xsd_on() -> u64 {
    if xsd_rd == XsdKnob.Unread {
        xsd_rd = XsdKnob.Read;
        let p = xe_getenv(bufaddr(xsd_k1), 12);
        if p >= 2 && p <= XSD_PMAX {
            xsd_p = p;
        }
    }
    return xsd_p;
}

@span(return, XSD_REFB) fn xsd_refm() -> u64 {
    return bufaddr(xsd_refs);
}

// The shared buffers xsd_start mapped (before it, unshared stand-ins that
// no round uses).
@span(return, XSD_RESB) fn xsd_resm() -> u64 {
    if xsd_res_p == 0 {
        return bufaddr(xsd_res0);
    }
    return xsd_res_p;
}

@span(return, XSD_STGB) fn xsd_stgm() -> u64 {
    if xsd_stg_p == 0 {
        return bufaddr(xsd_stg0);
    }
    return xsd_stg_p;
}

// A direct round's refs (shared; before xsd_start mapped them, the
// unshared stand-in, which no round uses: xsd_dir).
@span(return, XSD_REFB) fn xsd_drefm() -> u64 {
    if xsd_drefs_p == 0 {
        return bufaddr(xsd_refs);
    }
    return xsd_drefs_p;
}

// Admission's record slab: the region's first XAD_PMAX records (xe_adm.tl:
// the pool's memory starts with its slots' records, and a node's pool of
// XAD_PMIN slots or more holds at least that many bytes; xsd_fork reads in
// place only then), so every slot a round names lies inside.
const XSD_ASLB = 134217728;         // XAD_PMAX * XR_SZ: every slot's record
@span(return, XSD_ASLB) fn xsd_aslab() -> u64 {
    return xm_at(XM_R_RECS, XSD_ASLB);
}

// Result cell q of the round.
@pre(q < 32768) fn xsd_cell(q: u64) -> u64 {
    return load64(mem_sl(xsd_resm(), XSD_RESB, XE_RES * q, XE_RES));
}

// Position q's record staged: the fields a round reads.
@span(r, XR_SZ) @pre(q < 32768) fn xsd_stage(q: u64, r: u64) -> u64 {
    let d = mem_sl(xsd_stgm(), XSD_STGB, XR_SZ * q, XR_SZ);
    let w = 0;
    while w < XSD_RECW fuel XSD_RECW {
        store64(d + 8 * w, load64(r + 8 * w));
        w = w + 1;
    }
    return 0;
}

// The pool, once, before anything maps xe's arenas (xsd_warm: the node's
// startup, the offline builder's main): the arenas mapped shared (xe_nb.tl
// xe_mm then keeps them), the shared buffers, then P - 1 shards forked
// (each on CPU s until the first round places it).
@once fn xsd_start() -> u64 {
    if xsd_up != 0 {
        return xsd_up;
    }
    xsd_up = 2;
    let p = xsd_on();
    if p < 2 || p > XSD_PMAX || xe_m != 0 {
        xsd_p = 0;                   // (the arenas already private: the serial kernel)
        return 2;
    }
    xsd_res_p = nd_map(XSD_RESB, 1);
    xsd_stg_p = nd_map(XSD_STGB, 1);
    xsd_drefs_p = nd_map(XSD_REFB, 1);
    if xsd_res_p == 0 || xsd_stg_p == 0 || xsd_drefs_p == 0 {
        return 2;
    }
    xe_m = nd_mmap_shared(XE_BYTES); // xe_nb.tl xe_mm keeps it
    nd_pool_note(xe_m, XE_BYTES, ND_P_XE_M);
    let refs = xsd_refm();
    let q = 0;
    while q < XSD_NMAX fuel XSD_NMAX {
        let a = mem_sl(refs, XSD_REFB, 4 * q, 4);
        store8(a, q & 255);
        store8(a + 1, (q >> 8) & 255);
        store8(a + 2, (q >> 16) & 255);
        store8(a + 3, 0);
        q = q + 1;
    }
    if tcx_shd() == 1 {
        xsh_k_all = XshDefer.All;               // CANARIES=1 builds: every position deferred (xe_shfb.tl)
    }
    let shc = tcx_shcredit();        // CANARIES=1 builds: the credit canaries (xe_shfb.tl)
    if shc == 1 {
        xsh_k_mdrop = XshMerge.DropLast;
    } else if shc == 2 {
        xsh_k_mdrop = XshMerge.TwiceFirst;
    }
    xy_k_node = XyPlace.Node;
    xy_k_amask = 1 << XM_R_RECS;     // (a pool forked after xm_open: xsd_fork) the workers' page tables over admission's records only
    xy_k_pfx = XyPrefix.InPlace;     // a flagged round applies its positions below the flag (xe_par.tl xy_prefix)
    if xe_getenv(bufaddr(xsd_k2), 18) == 1 {
        xy_k_pfx = XyPrefix.Rerun;
    }
    if xe_getenv(bufaddr(xsd_k3), 10) == 1 {
        // xe's intake runs (TL_XE_SRC=1, xe_in.tl xin_want): the fork waits
        // for its allocator (xsd_fork, from xin_start), so the shards read
        // admission's records in place; without that call (no intake after
        // all) the pool never forks and every round is the serial kernel's
        xsd_up = 3;
        return 3;
    }
    return xsd_open(p);
}

// The pool's P - 1 shards forked (xsd_start's mappings made).
fn xsd_open(p: u64) -> u64 {
    if xsd_live != XsdLive.Down {
        return 2;
    }
    flush();                         // nothing buffered is printed twice
    if xy_open(xe_mm(), p, XSD_SPIN) != 0 {
        return 2;
    }
    xsd_np = p;
    xsd_live = XsdLive.Up;
    return 1;
}

// xe_in.tl xin_start, after xin_init's xm_open and inside its fork window
// (the state's fixed range left out of the fork, as for the front
// workers): the pool xsd_start mapped forked now, so the shards hold
// admission's record slab (XM_R_RECS, shared) and a round reads its
// positions' records there by their slots (xsd_dir) instead of copies
// staged by the leader. Nothing when the pool is off or already forked.
fn xsd_fork() -> u64 {
    if xsd_up != 3 || xsd_live != XsdLive.Down {
        return 0;
    }
    if XSV_ADM == 1 && xm_len(XM_R_RECS) >= XSD_ASLB {
        xy_add_slab(xsd_aslab());    // the workers read admission's records in place (xe_par.tl xy_rec)
    }
    if xsd_open(xsd_p) != 1 {
        return 0;
    }
    if XSV_ADM == 1 && xm_len(XM_R_RECS) >= XSD_ASLB && xe_getenv(bufaddr(xsd_k4), 18) != 1 {
        xsd_dir = XsdRecs.InPlace;
    }
    return 1;
}

// Startup (xe_glue.tl xe_warm, first, before any other fork): the pool
// when TL_XE_SHARD is set. A plain call, so the startup surely runs
// xsd_start's region (its allocations are not the block path's).
fn xsd_warm() -> u64 {
    xsd_start();
    return 0;
}

// The first round: each shard onto a CPU of L's L3 whose core no hot role
// holds (the free cores first, then their SMT siblings), or, with no hot
// roles (a small machine: everything floats), onto the allowed CPUs after
// the first. The shards a round uses: P, or fewer when L's L3 has too few
// such CPUs.
fn xsd_place() -> u64 {
    xsd_pinned = XsdPin.Placed;
    let lc = ly_hot_cpu(LY_R_LEADER);
    let got = 0;
    if lc != LY_NONE && ly_more_cpu(0) != LY_NONE {
        // the cores xsd_cores set apart, one a shard
        let s0 = 1;
        while s0 < xsd_np && s0 < XSD_PMAX fuel XSD_PMAX {
            let c0 = ly_more_cpu(s0 - 1);
            if c0 == LY_NONE {
                break;
            }
            xsd_cpu[s0] = c0;
            got = got + 1;
            s0 = s0 + 1;
        }
    } else if lc == LY_NONE {
        let s = 1;
        while s < xsd_np && s < XSD_PMAX fuel XSD_PMAX {
            if ly_n > 0 && ly_n <= LY_CMAX {
                xsd_cpu[s] = ly_cpu[s % ly_n];
                got = got + 1;
            }
            s = s + 1;
        }
    } else {
        let l3 = ly_l3(lc);
        let pass = 0;
        while pass < 2 fuel 2 {
            let k = 0;
            while k < ly_n && k < LY_CMAX && got + 1 < xsd_np fuel 1024 {
                let first = ly_first_of_core(k);
                if ly_l3v[k] == l3 && ly_core_held(ly_core[k]) == 0 && ((pass == 0 && first == 1) || (pass == 1 && first == 0)) {
                    let s = got + 1;
                    if s < XSD_PMAX {
                        xsd_cpu[s] = ly_cpu[k];
                        got = got + 1;
                    }
                }
                k = k + 1;
            }
            pass = pass + 1;
        }
    }
    let s = 1;
    while s <= got && s < XSD_PMAX && s < XH_PMAX fuel XSD_PMAX {
        ly_rm_one(xsd_cpu[s]);
        ly_aff(1, xh_pids[s]);
        s = s + 1;
    }
    let p = got + 1;
    if p > xsd_np {
        p = xsd_np;
    }
    if p < 2 {
        xsd_bad = XsdCpus.NoneFree;
        return 0;
    }
    xsd_p = p;
    put('x'); put('e'); put('_'); put('s'); put('h'); put('a'); put('r'); put('d'); put(':'); put(' '); put('p'); put('=');
    put_num(p);
    put(' '); put('p'); put('o'); put('o'); put('l'); put('=');
    put_num(xsd_np);
    put(' '); put('l'); put('e'); put('a'); put('d'); put('e'); put('r'); put('=');
    if lc == LY_NONE {
        put('-');
    } else {
        put_num(lc);
    }
    put(' '); put('c'); put('p'); put('u'); put('s'); put('=');
    let t = 1;
    while t < p && t < XSD_PMAX fuel XSD_PMAX {
        if t > 1 {
            put(',');
        }
        put_num(xsd_cpu[t]);
        t = t + 1;
    }
    put('\n');
    return p;
}

// xe_in.tl xin_listen, once the leader's and admission's cores are
// reserved and before any worker forks: with TL_XE_SHARD_CORES=1, P - 1
// more cores of L's L3 set apart for the shards (lib/layout.tl
// ly_hot_more), which the pool's mask then leaves out, so the front
// workers, admission's helpers and every worker forked later run elsewhere
// (r3's workers, forked before, are not moved). How many it set apart.
fn xsd_cores() -> u64 {
    let p = xsd_on();
    if p < 2 || xe_getenv(bufaddr(xsd_k5), 18) != 1 {
        return 0;
    }
    return ly_hot_more(p - 1);
}

// 1 when the shards can take a round (the pool started, placed).
fn xsd_ready() -> u64 {
    if xsd_on() == 0 {
        return 0;
    }
    if xsd_live != XsdLive.Up {
        return 0;
    }
    if xsd_pinned == XsdPin.Unplaced {
        xsd_place();
    }
    if xsd_bad == XsdCpus.NoneFree {
        return 0;
    }
    return 1;
}

// A new proposal's hot segment: the per-block state and counters.
fn xsd_block() -> u64 {
    xsd_skip = 0;
    xsd_hi = 0;
    xsd_fl = 0;
    xsd_l_rnd = 0;
    xsd_l_def = 0;
    xsd_l_ptx = 0;
    xsd_l_us = 0;
    xsd_l_tk = 0;
    xsd_l_bar = 0;
    xsd_l_atk = 0;
    xsd_l_mtk = 0;
    xsd_l_fbus = 0;
    xsd_l_sus = 0;
    xsd_l_sok = 0;
    xsd_l_pfx = 0;
    xsd_l_pre = 0;
    xsd_l_skp = 0;
    xsd_l_stk = 0;
    xsd_l_cap = 0;
    let dz = 0;
    while dz < 5 fuel 5 {
        xsd_l_dr[dz] = 0;
        dz = dz + 1;
    }
    xsd_ser = wadd(xsd_ser, 1);
    return 0;
}

// A position the leader's serial kernel ran (ok 1: a plain success), in us.
fn xsd_serial(ok: u64, us: u64) -> u64 {
    xsd_l_def = wadd(xsd_l_def, 1);
    xsd_l_fbus = wadd(xsd_l_fbus, us);
    if ok == 1 {
        xsd_l_sok = wadd(xsd_l_sok, 1);
    }
    return 0;
}

// One round over the first n staged positions, results to the round's
// cells (xsd_cell). xy_par's answer: 0 ran, else 1 + the first flag.
fn xsd_round(n: u64, dir: u64) -> u64 {
    if n == 0 || n > XSD_NMAX || xsd_live != XsdLive.Up {
        return 1;
    }
    let b0 = xh_waited(0);
    let u0 = imp_now_us();
    let t0 = xo_tsc();
    let f = 0;
    if dir == 1 {
        // admission's records by their slots (xsd_dir)
        let ns = xe_adm_cap();
        if ns == 0 || ns > XAD_PMAX {
            return 1;
        }
        f = xy_par(xsd_aslab(), XAD_PMAX, xsd_drefm(), n, xsd_resm(), 0, bufaddr(xsd_dg), xsd_p);
    } else {
        f = xy_par(xsd_stgm(), XSD_NMAX, xsd_refm(), n, xsd_resm(), 0, bufaddr(xsd_dg), xsd_p);
    }
    let t1 = xo_tsc();
    let u1 = imp_now_us();
    xsd_l_rnd = wadd(xsd_l_rnd, 1);
    xsd_l_us = wadd(xsd_l_us, wsub(u1, u0));
    xsd_l_tk = wadd(xsd_l_tk, wsub(t1, t0));
    xsd_l_bar = wadd(xsd_l_bar, wsub(xh_waited(0), b0));
    xsd_l_atk = wadd(xsd_l_atk, wsub(xy_t[1], xy_t[0]));
    xsd_l_mtk = wadd(xsd_l_mtk, wsub(xy_t[4], xy_t[1]));
    if f == 0 {
        xsd_l_ptx = wadd(xsd_l_ptx, n);
    } else {
        if xy_applied > 0 {
            xsd_l_ptx = wadd(xsd_l_ptx, xy_applied);
            xsd_l_pfx = wadd(xsd_l_pfx, 1);
        }
        let r = 0;
        while r < 16 fuel 16 {
            xsd_n_fr[r] = wadd(xsd_n_fr[r], xy_fr[r]);
            r = r + 1;
        }
        let c = xy_fclass();
        if c < 5 {
            xsd_l_dr[c] = wadd(xsd_l_dr[c], 1);
        }
        xsd_l_stk = wadd(xsd_l_stk, xy_lsk);
    }
    return f;
}

// The block's flag cap (TL_XE_SHARD_FLCAP, default XSD_FLCAP): past it a
// block's rest runs on the serial kernel, so a block flagging every few
// positions costs at most that many split rounds.
fn xsd_cap() -> u64 {
    if xsd_flcap == 0 {
        let c = xe_getenv(bufaddr(xsd_k6), 18);
        if c == 0 {
            c = XSD_FLCAP;
        }
        xsd_flcap = c;
    }
    return xsd_flcap;
}

// us of t ticks at the rounds' measured rate.
@total fn xsd_us(t: u64, us: u64, tk: u64) -> u64 {
    if tk == 0 || us >= 4294967296 {
        return 0;
    }
    let d = tk / (us + 1);
    if d >= 4294967296 {
        return 0;
    }
    return t / (d + 1);
}

// The proposal's counters into the run's (x3_hot's end).
fn xsd_done() -> u64 {
    xsd_n_rnd = wadd(xsd_n_rnd, xsd_l_rnd);
    xsd_n_def = wadd(xsd_n_def, xsd_l_def);
    xsd_n_ptx = wadd(xsd_n_ptx, xsd_l_ptx);
    xsd_n_us = wadd(xsd_n_us, xsd_l_us);
    xsd_n_tk = wadd(xsd_n_tk, xsd_l_tk);
    xsd_n_bar = wadd(xsd_n_bar, xsd_l_bar);
    xsd_n_atk = wadd(xsd_n_atk, xsd_l_atk);
    xsd_n_mtk = wadd(xsd_n_mtk, xsd_l_mtk);
    xsd_n_fbus = wadd(xsd_n_fbus, xsd_l_fbus);
    xsd_n_sus = wadd(xsd_n_sus, xsd_l_sus);
    xsd_n_sok = wadd(xsd_n_sok, xsd_l_sok);
    xsd_n_pfx = wadd(xsd_n_pfx, xsd_l_pfx);
    xsd_n_pre = wadd(xsd_n_pre, xsd_l_pre);
    xsd_n_skp = wadd(xsd_n_skp, xsd_l_skp);
    xsd_n_stk = wadd(xsd_n_stk, xsd_l_stk);
    xsd_n_cap = wadd(xsd_n_cap, xsd_l_cap);
    let dn = 0;
    while dn < 5 fuel 5 {
        xsd_n_dr[dn] = wadd(xsd_n_dr[dn], xsd_l_dr[dn]);
        dn = dn + 1;
    }
    return 0;
}

fn xsd_kv(k: u64, v: u64) -> u64 {
    put(' '); put('x'); put('s'); put('h'); put('_');
    if k == 0 { put('p'); }
    if k == 1 { put('d'); put('e'); put('f'); }
    if k == 2 { put('t'); put('x'); }
    if k == 3 { put('r'); put('n'); put('d'); }
    if k == 4 { put('b'); put('a'); put('r'); put('_'); put('u'); put('s'); }
    if k == 5 { put('a'); put('_'); put('u'); put('s'); }
    if k == 6 { put('m'); put('e'); put('r'); put('g'); put('e'); put('_'); put('u'); put('s'); }
    if k == 7 { put('f'); put('b'); put('_'); put('u'); put('s'); }
    if k == 8 { put('r'); put('n'); put('d'); put('_'); put('u'); put('s'); }
    if k == 9 { put('s'); put('t'); put('g'); put('_'); put('u'); put('s'); }
    if k == 10 { put('n'); put('s'); put('_'); put('t'); put('x'); }
    if k == 11 { put('d'); put('e'); put('f'); put('_'); put('o'); put('k'); }
    if k == 12 { put('p'); put('f'); put('x'); }
    if k == 13 { put('p'); put('r'); put('e'); }
    if k == 14 { put('s'); put('k'); put('i'); put('p'); }
    if k == 15 { put('d'); put('_'); put('s'); put('h'); put('a'); put('p'); put('e'); }
    if k == 16 { put('d'); put('_'); put('b'); put('a'); put('l'); }
    if k == 17 { put('d'); put('_'); put('z'); put('e'); put('r'); put('o'); }
    if k == 18 { put('d'); put('_'); put('h'); put('a'); put('s'); put('h'); }
    if k == 19 { put('d'); put('_'); put('o'); put('t'); put('h'); put('e'); put('r'); }
    if k == 20 { put('s'); put('t'); put('i'); put('c'); put('k'); put('y'); }
    if k == 21 { put('c'); put('a'); put('p'); }
    put('=');
    put_num(v);
    return 0;
}

// The XP line's (t 0, the last proposal) or the RESULT line's (t 1, the
// run) fields: shards a round uses, positions the leader's serial kernel
// ran (deferred by the shards, or no round could take them), positions the
// shards ran, rounds, then us: the leader's waits at the rounds' barriers,
// route and phase A, the merge (check, decision, apply), the serial
// kernel's positions, the rounds in all, staging their records; the
// rounds' ns a position the shards ran, and the serial kernel's positions
// that succeeded; on the RESULT line, xsh_why: the shards' flags by
// reason (xe_par.tl XY_F_*) over the flagged rounds.
fn xsd_print(t: u64) -> u64 {
    if xsd_on() == 0 {
        return 0;
    }
    let rnd = xsd_l_rnd;
    let def = xsd_l_def;
    let ptx = xsd_l_ptx;
    let us = xsd_l_us;
    let tk = xsd_l_tk;
    let bar = xsd_l_bar;
    let atk = xsd_l_atk;
    let mtk = xsd_l_mtk;
    let fb = xsd_l_fbus;
    let sus = xsd_l_sus;
    let sok = xsd_l_sok;
    let pfx = xsd_l_pfx;
    let pre = xsd_l_pre;
    let skp = xsd_l_skp;
    if t == 1 {
        skp = xsd_n_skp;
        sok = xsd_n_sok;
        pfx = xsd_n_pfx;
        pre = xsd_n_pre;
        rnd = xsd_n_rnd;
        def = xsd_n_def;
        ptx = xsd_n_ptx;
        us = xsd_n_us;
        tk = xsd_n_tk;
        bar = xsd_n_bar;
        atk = xsd_n_atk;
        mtk = xsd_n_mtk;
        fb = xsd_n_fbus;
        sus = xsd_n_sus;
    }
    let p = 0;
    if xsd_live == XsdLive.Up {
        p = xsd_p;
    }
    xsd_kv(0, p);
    xsd_kv(1, def);
    xsd_kv(2, ptx);
    xsd_kv(3, rnd);
    xsd_kv(4, xsd_us(bar, us, tk));
    xsd_kv(5, xsd_us(atk, us, tk));
    xsd_kv(6, xsd_us(mtk, us, tk));
    xsd_kv(7, fb);
    xsd_kv(8, us);
    xsd_kv(9, sus);
    xsd_kv(10, xe_per(us, 1000, ptx));
    xsd_kv(11, sok);
    xsd_kv(12, pfx);
    xsd_kv(13, pre);
    xsd_kv(14, skp);
    let di = 0;
    while di < 5 fuel 5 {
        if t == 1 {
            xsd_kv(15 + di, xsd_n_dr[di]);
        } else {
            xsd_kv(15 + di, xsd_l_dr[di]);
        }
        di = di + 1;
    }
    if t == 1 {
        xsd_kv(20, xsd_n_stk);
        xsd_kv(21, xsd_n_cap);
    } else {
        xsd_kv(20, xsd_l_stk);
        xsd_kv(21, xsd_l_cap);
    }
    if t <= 1 {
        // " xsh_why=<XY_F_* reason>:<count>,...": why the shards deferred
        // (the run's, so far on an XP line)
        put(' '); put('x'); put('s'); put('h'); put('_'); put('w'); put('h'); put('y'); put('=');
        let any = 0;
        let r = 0;
        while r < 16 fuel 16 {
            if xsd_n_fr[r] != 0 {
                if any == 1 {
                    put(',');
                }
                put_num(r);
                put(':');
                put_num(xsd_n_fr[r]);
                any = 1;
            }
            r = r + 1;
        }
        if any == 0 {
            put('-');
        }
    }
    return 0;
}
