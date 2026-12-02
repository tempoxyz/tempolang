// mc_xfs: the finalize stage's floor and acknowledgment (src-tl/xe/xe_fin.tl,
// "the finalize stage": xfs_floor on the filer, xfw_take and xfs_take on the
// leader) under the model checker (src-tl/tests/mc.tl). With TL_XE_FIN_W=1
// the filer is the RPC store's only writer: it keeps every record's and
// summary's absolute ring position (laps * cap + offset) and, before it
// writes bytes that overwrite what started below A + n - cap (xfs_need),
// needs the leader's acknowledged floor (XFW_C_ACK, XFW_C_LACK) at or above
// that. It publishes floors (a floor notice in the record ring, its own
// view evicted below them) XFS_G = cap / XFS_GDIV ahead, and the leader,
// between requests, evicts its view below each floor and acknowledges it
// (xfs_take, from xfw_take: both floors stored, then the acknowledgments'
// count XFW_C_ASEQ bumped, then FUTEX_WAKE on it; the filer reads that
// count before its check and sleeps on the value it read).
// rs_evicted (XFW_C_EVR, XFW_C_EVL) is published monotonic before the bytes.
// tests/conc/xfs.files keeps the real xfw_ ring functions, xfs_floor,
// xfs_file, xfs_take and their helpers at their own lines, with node/
// rpc_store.tl's rs_alloc and rsl_alloc (the placement both views replay)
// and node/rpc.tl's rs_fifo_push and rs_drop_from.
//
//   mc_xfs B CAP LCAP SIZES PB RUNS TOUT READS
//     the filer (participant 1) files B blocks (1..B) into a record ring of
//     CAP bytes and a summary ring of LCAP bytes, as xfw_file's tail does:
//     xfs_floor (room for the record and its summary), the record ring's
//     entry (xfw_at), the record written into it, then xfs_file (the store's
//     copy, the slot, the summary, the notice published in the entry's
//     place). A record is RS_HDR bytes and n raw bytes, no transactions;
//     SIZES 0: n = 16 for every block, 1: n = 8 * (3 b % 5) (records of 80
//     to 112 bytes, so wraps fall at different places), 2: n = 40 for odd
//     b, 0 for even. Its summary is RS_HDR + n + 8 bytes (rsl_put's bound
//     that xfs_floor reserves is RS_HDR + n + 9). The leader (participant
//     0) runs xfw_take, then reads every record and summary its view holds
//     (the RPC's requests run there, between takes), until it replayed B
//     blocks; with nothing new it sleeps on the record ring's head (the
//     node's leader polls instead; tests/conc/xfs.files has the filer wake
//     the head word, mxf_rhw), so with TOUT 0 a filer waiting forever for
//     an acknowledgment is a deadlock. READS 1: check 4 off, so the
//     leader's reads (checks 1 and 5, races) are the only oracle of an
//     overwrite (tests/conc/cases xfs_m_nowait).
//
// Checks: the store's ring bytes, the summary ring's and the record ring's
// entries are data (a write by the filer of bytes the leader read without
// a happens-before is a race: the acknowledgment, a load of XFW_C_ACK
// reading the leader's store, is what orders the leader's reads of an
// evicted record before the filer overwrites it); every shared word has
// one writer (XFW_C_RH, EVR and EVL the filer, RT, ACK, LACK and ASEQ the
// leader); check 1: a record the leader's view holds does not hold its
// bytes (overwritten under it); check 5: a summary likewise; check 2: a
// floor (the filer's or the leader's xfs_pr, xfs_pl), an acknowledgment or
// rs_evicted went backwards; check 3: after a take the leader's view holds
// a record or summary that starts below the floor it acknowledged; check 4:
// the filer wrote a record or summary past what XFW_C_EVR / EVL (published
// before it) or the acknowledgment it waited for cover; check 6: the
// leader's replay diverged from the filer's placement (xfw_bad) or its
// view's head is not block B at the end. The leader's final view (its
// slots, offsets, absolute starts and floors) is the run's result, the same
// in every schedule. With TOUT 0 no futex wait times out: the filer's wait
// for an acknowledgment must be woken by the leader's take.
//
// Not modelled: the hash tables (rs_ht_put, rs_tx_put are stubs; their
// cells are not under the floor, see xe_fin.tl), the summary's encoding
// (rsl_put's stand-in below allocates, writes and slots one as long as the
// real one at most), the record's decode and fill (xfw_file's head), the
// job ring and the leader's RPC pool and subscriptions. The record ring
// never fills here (xfw_room's nap, a timed wait by design, is not
// reached), and EVR and EVL have no reader yet: their order before the
// bytes is x86-TSO's store order (tests/conc/xfs_nofence.files).

const IMP_MAX_TX = 65536;
const U64_ALL = 18446744073709551615;

enum XfwRole {
    Off, // no filer
    Leader, // the leader, with its filer
    Filer, // the filer
}
enum XfwRec {
    Ok,
    Bad,
}
machine RsHave {
    Empty, Stored;
    Empty -> Stored;
    Stored -> Stored;
}
var rs_mem: u64;
var rs_cap: u64;
var rjm_reorgs: u64;

var mxf_b: u64;
var mxf_sizes: u64;
var mxf_c4: u64;                // 1: check 4 on (the filer's own bound check)
var mxf_pr: u64;                // the floors and rs_evicted last seen (filer or leader)
var mxf_pl: u64;
var mxf_evr: u64;
var mxf_evl: u64;
var mxf_ack: u64;
var mxf_lack: u64;

// ---- stubs for what the kept functions call ----

@trusted("mc harness: nd_mmap_shared's stand-in: mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE), shared with the participants forked after it; halts when it fails") @span(return, n) fn mxf_shm(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        exit(96);
    }
    return p;
}

@trusted("mc harness: the clock (stats only)") fn imp_now_us() -> u64 {
    return 1;
}

@trusted("mc harness: xfw_room's liveness poll (the leader never drains there: the filer's rooms are drain 0)") fn xfw_alive() -> u64 {
    return 0;
}

@trusted("mc harness: with the stage the leader replays notices, never rs_put") fn rs_put(q: u64, total: u64) -> u64 {
    mc_fail(6, total, 1);
    return 0;
}

@trusted("mc harness: no block is re-sent") fn rs_same(num: u64, h32: u64, rc: u64) -> u64 {
    return 0;
}

@trusted("mc harness: the hash tables are not modelled") fn rs_tx_put(h32: u64, num: u64, idx: u64) -> u64 {
    return 0;
}

@trusted("mc harness: the hash tables are not modelled") fn rs_ht_put(h32: u64, num: u64) -> u64 {
    return 0;
}

@trusted("mc harness: the RPC caches are not modelled") fn rjc_drop(s: u64) -> u64 {
    return 0;
}

@trusted("mc harness: no subscriptions") fn rws_on_reorg(from: u64, to: u64) -> u64 {
    return 0;
}

@trusted("mc harness: no subscriptions") fn rws_on_block(s: u64) -> u64 {
    return 0;
}

@trusted("mc harness: no RPC pool") fn rpool_on_block() -> u64 {
    return 0;
}

// node/voter.tl's vt_copy: the first n bytes of src into dst, a word at a
// time through the hooks (n is a multiple of 8 here).
@trusted("mc harness: vt_copy through the hooks") fn vt_copy(dst: u64, src: u64, sn: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n && i < 4096 fuel 512 {
        mc_hst(dst + i, mc_hld(src + i));
        i = i + 8;
    }
    return 0;
}

// Word i of block b's record and of its summary.
@trusted("mc harness") fn mxf_rw(b: u64, i: u64) -> u64 {
    return mc_mix(wadd(wmul(b, 1024), i));
}

@trusted("mc harness") fn mxf_lw(b: u64, i: u64) -> u64 {
    return mc_mix(wadd(wmul(b, 1024), wadd(i, 512)));
}

// Block b's raw bytes (a multiple of 8).
@trusted("mc harness") fn mxf_n(b: u64) -> u64 {
    if mxf_sizes == 1 {
        return 8 * ((3 * b) % 5);
    }
    if mxf_sizes == 2 {
        if (b & 1) == 1 {
            return 40;
        }
        return 0;
    }
    return 16;
}

// node/rpc.tl rsl_put's stand-in: block num's summary (RS_HDR + ntx * 32 +
// n + 8 bytes, within the RS_HDR + ntx * 32 + n + 9 xfs_floor reserves)
// allocated by the real rsl_alloc, written and slotted as rsl_put does.
@trusted("mc harness: rsl_put's stand-in over the real rsl_alloc") fn rsl_put(rec: u64, total: u64) -> u64 {
    if rsl_mem == 0 || total < RS_HDR {
        return 0;
    }
    let num = mc_hld(rec);
    let ntx = mc_hld(rec + 8);
    let n = mc_hld(rec + 16);
    if ntx > 0 || n > total {
        return 0;
    }
    let ln = RS_HDR + n + 8;
    let o = rsl_alloc(ln);
    if o == RS_NONE {
        return 0;
    }
    let i = 0;
    while i < ln / 8 && i < 64 fuel 64 {
        mc_hst(rsl_mem + o + 8 * i, mxf_lw(num, i));
        i = i + 1;
    }
    let s = num % RS_SLOTS;
    rsl_num[s] = wadd(num, 1);
    rsl_off[s] = o;
    rsl_len[s] = ln;
    rsl_fifo_push(s, o);
    return 0;
}

// xfw_rpub's shim (tests/conc/xfs.files): the record ring's head stored,
// the harness's leader woken (it sleeps on that word when it has nothing).
@trusted("mc harness: the head's wake for the harness's leader") fn mxf_rhw() -> u64 {
    mc_wake(0, xfw_cword(XFW_C_RH), 1);
    return 0;
}

// ---- the run ----

@trusted("mc harness: the run root's setup as xfw_start and rpc_init leave it (the shared control page and rings, the store's two rings shared, nothing stored), then the regions") fn mch_setup() -> u64 {
    xfw_m = mxf_shm(XFW_MB);
    // the rings as rpc_init maps them (RS_MAX and RSL_MAX bytes reserved,
    // rs_cap and rsl_cap used), shared
    rs_mem = mxf_shm(RS_MAX);
    rsl_mem = mxf_shm(RSL_MAX);
    xfs_on = 1;
    rs_head_off = 0;
    rsl_head_off = 0;
    rs_fifo_n = 0;
    rsl_fn = 0;
    xfs_rb = 0;
    xfs_lb = 0;
    xfs_pr = 0;
    xfs_pl = 0;
    let cp = xfw_cp();
    mc_quiet(cp, 4096);
    mc_shared(cp + XFW_C_RH, 8);
    mc_shared(cp + XFW_C_RT, 8);
    mc_shared(cp + XFW_C_ACK, 8);
    mc_shared(cp + XFW_C_LACK, 8);
    mc_shared(cp + XFW_C_ASEQ, 8);
    mc_shared(cp + XFW_C_EVR, 8);
    mc_shared(cp + XFW_C_EVL, 8);
    mc_data(xfw_rrg(), XFW_RN);
    mc_data(rs_mem, rs_cap);
    mc_data(rsl_mem, rsl_cap);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

// Check 2 over a value that must not go backwards.
@trusted("mc harness") fn mxf_mono(prev: u64, v: u64, what: u64) -> u64 {
    if v < prev {
        mc_fail(2, what, v);
    }
    return v;
}

@trusted("mc harness: the filer, xfw_file's tail on the real xfs_floor and xfs_file") fn mxf_filer() -> u64 {
    xfw_on = XfwRole.Filer;
    let r = xfw_rrg();
    let b = 1;
    while b <= mxf_b && b < 32 fuel 32 {
        let n = mxf_n(b);
        let total = RS_HDR + n;
        xfs_floor(total, 0, n);
        mxf_pr = mxf_mono(mxf_pr, xfs_pr, 1);
        mxf_pl = mxf_mono(mxf_pl, xfs_pl, 2);
        mxf_evr = mxf_mono(mxf_evr, xfw_cr(XFW_C_EVR), 3);
        mxf_evl = mxf_mono(mxf_evl, xfw_cr(XFW_C_EVL), 4);
        let ack = xfw_cr(XFW_C_ACK);
        let lack = xfw_cr(XFW_C_LACK);
        // the record into the record ring's entry (rs_fill's), then filed
        let pos = xfw_at(r, xfw_rhd, total, XFW_C_RT, 0);
        let hd = xfw_hd;
        let s = xfw_slot(r, pos);
        let rec = s + XFW_EH;
        mc_hst(rec, b);
        mc_hst(rec + 8, 0);
        mc_hst(rec + 16, n);
        mc_hst(rec + 24, 0);
        let i = 4;
        while i < total / 8 && i < 64 fuel 64 {
            mc_hst(rec + 8 * i, mxf_rw(b, i));
            i = i + 1;
        }
        if xfs_file(s, hd, rec, total, total) != 1 {
            mc_fail(6, b, 2);
        }
        // check 4: what it wrote is covered by rs_evicted and the acknowledgment
        let sl = b % RS_SLOTS;
        if rs_num[sl] != b + 1 || rsl_num[sl] != b + 1 {
            mc_fail(6, b, 3);
        }
        let e = xfs_need(wadd(xfs_sa[sl], total), rs_cap);
        if mxf_c4 == 1 && (e > mxf_evr || e > ack) {
            mc_fail(4, b, e);
        }
        let le = xfs_need(wadd(xfs_lsa[sl], rsl_len[sl]), rsl_cap);
        if mxf_c4 == 1 && (le > mxf_evl || le > lack) {
            mc_fail(4, b, wadd(le, 1048576));
        }
        b = b + 1;
    }
    return 0;
}

// The leader's view after a take: its floors and acknowledgments never go
// back (check 2), nothing in it starts below them (check 3), and every
// record and summary it holds is that block's bytes (checks 1 and 5).
@trusted("mc harness: the leader's reads of its view (an RPC request's, between takes)") fn mxf_view() -> u64 {
    if xfw_bad != XfwRec.Ok {
        mc_fail(6, 0, 4);
    }
    mxf_pr = mxf_mono(mxf_pr, xfs_pr, 5);
    mxf_pl = mxf_mono(mxf_pl, xfs_pl, 6);
    mxf_ack = mxf_mono(mxf_ack, xfw_cr(XFW_C_ACK), 7);
    mxf_lack = mxf_mono(mxf_lack, xfw_cr(XFW_C_LACK), 8);
    let b = 1;
    while b <= mxf_b && b < 32 fuel 32 {
        let s = b % RS_SLOTS;
        if rs_num[s] == b + 1 {
            if xfs_sa[s] < xfs_pr {
                mc_fail(3, b, xfs_sa[s]);
            }
            let o = rs_off[s];
            let len = rs_len[s];
            if len != RS_HDR + mxf_n(b) || wadd(o, len) > rs_cap {
                mc_fail(6, b, 5);
            }
            let i = 0;
            while i < len / 8 && i < 64 fuel 64 {
                let w = mc_hld(rs_mem + o + 8 * i);
                let want = mxf_rw(b, i);
                if i == 0 {
                    want = b;
                } else if i == 1 || i == 3 {
                    want = 0;
                } else if i == 2 {
                    want = mxf_n(b);
                }
                if w != want {
                    mc_fail(1, b, i);
                }
                i = i + 1;
            }
        }
        if rsl_num[s] == b + 1 {
            if xfs_lsa[s] < xfs_pl {
                mc_fail(3, b, wadd(xfs_lsa[s], 1048576));
            }
            let o = rsl_off[s];
            let len = rsl_len[s];
            if wadd(o, len) > rsl_cap {
                mc_fail(6, b, 6);
            }
            let i = 0;
            while i < len / 8 && i < 64 fuel 64 {
                if mc_hld(rsl_mem + o + 8 * i) != mxf_lw(b, i) {
                    mc_fail(5, b, i);
                }
                i = i + 1;
            }
        }
        b = b + 1;
    }
    return 0;
}

@trusted("mc harness: the leader, the real xfw_take between its reads") fn mxf_leader() -> u64 {
    xfw_on = XfwRole.Leader;
    let it = 0;
    while xfw_n_put < mxf_b && it < 256 fuel 256 {
        xfw_take();
        mxf_view();
        if xfw_n_put >= mxf_b {
            break;
        }
        // nothing new: sleep on the record ring's head (the filer's
        // publish wakes it; the node's leader polls)
        mc_wait(0, xfw_cword(XFW_C_RH), xfw_rtl, 0);
        it = it + 1;
    }
    if rs_head != mxf_b || xfw_n_put != mxf_b {
        mc_fail(6, rs_head, xfw_n_put);
    }
    // the final view, the same in every schedule
    let h = wadd(xfs_pr, wmul(xfs_pl, 7));
    let b = 1;
    while b <= mxf_b && b < 32 fuel 32 {
        let s = b % RS_SLOTS;
        h = mc_mix(wadd(h, rs_num[s]));
        h = mc_mix(wadd(h, wadd(rs_off[s], wmul(xfs_sa[s], 3))));
        h = mc_mix(wadd(h, rsl_num[s]));
        h = mc_mix(wadd(h, wadd(rsl_off[s], wmul(xfs_lsa[s], 3))));
        b = b + 1;
    }
    mc_result(h);
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mxf_leader();
    }
    return mxf_filer();
}


// xe's general admission (xe/xe_gadm_glue.tl, TL_XE_GADM=1): the filer's
// hook after each head it files. The model runs without it (spv_gp Off),
// so the post never runs.
machine SpvGp {
    Off, Lead = 1, Admit = 2;
    Off -> Lead;
    Off -> Admit;
}
var spv_gp: SpvGp;
@total fn spv_ghead_post() -> u64 {
    return 0;
}
fn main() -> u64 {
    mxf_b = mv_argnum(1, 8);
    rs_cap = mv_argnum(2, 512);
    rsl_cap = mv_argnum(3, 512);
    mxf_sizes = mv_argnum(4, 0);
    let pb = mv_argnum(5, 1);
    let runs = mv_argnum(6, 1000000);
    let tout = mv_argnum(7, 0);
    mxf_c4 = 1;
    if mv_argnum(8, 0) == 1 {
        mxf_c4 = 0;
    }
    if mxf_b == 0 || mxf_b > 31 || rs_cap < 512 || rs_cap > 4096 || rsl_cap < 512 || rsl_cap > 4096 || mxf_sizes > 2 {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(5);
    }
    return r;
}
