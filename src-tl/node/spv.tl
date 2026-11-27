// The validator split in two (TL_SPLITVAL, default 1): node_start forks the
// mempool process (spv_role 2), which owns transaction admission: the RPC
// (its listener and front workers), peers' gossip and devp2p transactions,
// sender recovery and the RPC pool. The consensus process (spv_role 1,
// the validator's own) votes, verifies, builds and finalizes, and between
// network polls only drains the mempool process's ready transactions into
// the builder's mempool (spv_pump) instead of admitting anything. The rings
// and their records: node/val_rpc.tl (TL_SPLITVAL). The mempool process
// keeps its own copy of the state on the finalized tip by replaying the
// consensus process's mirror stream (node/state_full.tl ovl_mirror2) as a
// TL_PAR worker does, and gives each committed block to its RPC as
// vt_committed would. Off (or when a ring cannot be mapped) the validator
// is one process, as before. Names spv_.
//
// Admission shards (TL_ADM_SHARDS=K > 1, over disk3, which reserves a v2
// reader slot for each: store/state.tl st_rsx; docs/engine/admission_shards.md):
// the mempool process forks K shard processes after its front workers and
// becomes their dispatcher. It takes the front workers' calls off their
// rings in order, reads each one's cold keys ahead (node/val_rpc.tl
// vr_fr_pf, the one writer of the side table), and queues it to the shard
// of its sender (the one the worker recovered; shard 0 without one). A
// shard admits it into its own pool (vr_fr_one, its answer written in the
// entry), hands what turns pending to the consensus process on its own
// part of the ready ring, and posts the call back as answered; the
// dispatcher moves each worker's done word over its answered calls only
// in order, so the workers see what they saw before. Each committed block
// (state op 6) goes to every shard too, for its pool. Shard i's rings are
// in spv_shm (SPV_SHB bytes each: calls, answers, blocks), their cursors
// at spv_ctl + SPV_C_SH + 64 i and its words at SPV_C_SHW + 64 i.

var spv_ppid: u64;
var spv_pid: u64;
var spv_m2: u64;
var spv_sb: u64;              // a record's payload (mempool process)
var spv_eh: u64;              // a state record's header
var spv_stale: u64;
var spv_ts: [u8; 16];
var spv_pump_us: u64;         // consensus process: us spv_pump spent
var spv_n_take: u64;          // ready records taken
var spv_n_add: u64;           // of which the mempool took
var spv_n_gin: u64;           // gin records posted
var spv_n_gdrop: u64;         // and refused, the ring full
var spv_said: u64;
var spv_c_stale: u64;         // the mempool process's words, as spv_pump last read them
var spv_c_busy: u64;
var spv_c_rep: u64;
const SPV_SB = 268435456;
const SPV_EH = 88;            // node/state_full.tl SF_MLE
const SPV_PUMP_US = 1500;     // a pump's time slice
var spv_shm: u64;             // the admission shards' rings (SPV_SHMAX * SPV_SHB shared bytes)
var spv_shi: u64;             // in a shard: its index + 1
var spv_mpid: u64;            // in a shard: the dispatcher's pid
var spv_dc: [u64; 16];        // the dispatcher: each front worker's next call to dispatch
var spv_ans: [u8; 65536];     // and its answered calls (worker * RFR_N + position % RFR_N)
var spv_dn: [u8; 16];         // a call or answer record: worker, position
var spv_pj: u64;              // the consensus process: the ready ring part spv_pump reads next
var spv_n_disp: u64;          // calls dispatched (dispatcher), admitted (shard)
var spv_n_dans: u64;          // answers moved (dispatcher), blocks applied (shard)
var spv_n_bdrop: u64;         // blocks a shard did not take
const SPV_SHMAX = 15;         // shards at most (the ready ring in 16 parts)
const SPV_SHB = 75497472;     // a shard's rings: calls and answers SPV_SHQ each, blocks SPV_SHBK
const SPV_SHQ = 4194304;
const SPV_SHBK = 67108864;
const SPV_C_SH = 1024;        // shard i's cursors: calls, answers, blocks, ready (written, read)
const SPV_C_SHW = 2048;       // and its words: pending, pid, busy us, calls, blocks
const SPV_DISP = 256;         // calls a dispatch takes at most


// Raw syscalls without memory arguments, and the calls into files that are
// not checked yet, each a one-line audited forwarder.
@total fn spv_nanosleep() -> u64 { return syscall6(35, bufaddr(spv_ts), 0, 0, 0, 0, 0); }
@total fn spv_exit_group() -> u64 { return syscall6(231, 0, 0, 0, 0, 0, 0); }
@trusted("node/val_rpc.tl's vr_fr_one (@legacy, not checked yet)") fn spvl_vr_fr_one(e: u64) -> u64 { return vr_fr_one(e); }
@trusted("node/val_rpc.tl's vr_fr_pf (@legacy, not checked yet)") fn spvl_vr_fr_pf(e: u64) -> u64 { return vr_fr_pf(e); }
@trusted("node/val_rpc.tl's spv_take_block (@legacy, not checked yet)") fn spvl_spv_take_block(q: u64) -> u64 { return spv_take_block(q); }
@trusted("node/state_full.tl's ovl_ws_apply (@legacy, not checked yet)") fn spvl_ovl_ws_apply(p: u64, n: u64) -> u64 { return ovl_ws_apply(p, n); }
@trusted("node/rpc_workers.tl's rfr_start (@legacy, not checked yet)") fn spvl_rfr_start(k: u64) -> u64 { return rfr_start(k); }

// The mappings as spans of n bytes (the shared words: node/val_rpc.tl
// spv_ctlp).
@trusted("each is 0 or the mapping of its size spv_start made at its only assignment, never unmapped or freed: w 1 spv_m2 (nd_shm SPV_M2), 2 spv_sb (nd_mmap SPV_SB), 3 spv_eh (nd_alloc SPV_EH), 4 spv_rdy (nd_shm SPV_RDY, node/val_rpc.tl), 5 spv_gin (nd_shm SPV_GIN), 6 spv_shm (nd_shm SPV_SHMAX * SPV_SHB); halts on 0, on another w and on n past the mapping's size") @span(return, n) fn spv_mp(w: u64, n: u64) -> u64 {
    let a = 0; let c = 0;
    if w == 1 { a = spv_m2; c = SPV_M2; }
    if w == 2 { a = spv_sb; c = SPV_SB; }
    if w == 3 { a = spv_eh; c = SPV_EH; }
    if w == 4 { a = spv_rdy; c = SPV_RDY; }
    if w == 5 { a = spv_gin; c = SPV_GIN; }
    if w == 6 { a = spv_shm; c = SPV_SHMAX * SPV_SHB; }
    if a == 0 || n > c { exit(72); }
    return a;
}
@span(return, SPV_M2) fn spv_m2p() -> u64 { return spv_mp(1, SPV_M2); }
@span(return, SPV_SB) fn spv_sbp() -> u64 { return spv_mp(2, SPV_SB); }
@span(return, SPV_EH) fn spv_ehp() -> u64 { return spv_mp(3, SPV_EH); }

// Shard i's ring j (0 calls, 1 answers: SPV_SHQ bytes; 2 blocks: SPV_SHBK)
// and its cursor words' offset in spv_ctl.
@span(return, n) fn spv_shq(i: u64, j: u64, n: u64) -> u64 {
    let o = 0;
    let c = SPV_SHQ;
    if j == 1 { o = SPV_SHQ; }
    if j == 2 { o = 2 * SPV_SHQ; c = SPV_SHBK; }
    if i >= SPV_SHMAX || j > 2 || n > c {
        exit(72);
    }
    return mem_sl(spv_mp(6, SPV_SHMAX * SPV_SHB), SPV_SHMAX * SPV_SHB, i * SPV_SHB + o, n);
}
@total fn spv_shc(i: u64, j: u64) -> u64 {
    if i >= SPV_SHMAX || j > 3 {
        exit(72);
    }
    return SPV_C_SH + 64 * i + 16 * j;
}

fn spv_nap(us: u64) -> u64 {
    store64(bufaddr(spv_ts), 0);
    store64(bufaddr(spv_ts) + 8, us * 1000);
    spv_nanosleep();
    return 0;
}

// node_start, before the recovery workers start: 1 when the mempool
// process runs.
fn spv_start() -> u64 {
    // over a disk store: with TL_SPLITVAL=1, when the store serves forked
    // readers (st_fork_rd 1, node/state_disk.tl)
    if vr_on == 0 || spv_role != 0 || st_fetch > st_fork_rd || vgl_imp_env(bufaddr(spv_k), 12, wmul(spv_dflt, wsub(1, st_fetch))) != 1 {
        return 0;
    }
    spv_ctl = nd_shm(4096);
    spv_rdy = nd_shm(SPV_RDY);
    spv_gin = nd_shm(SPV_GIN);
    spv_m2 = nd_shm(SPV_M2);
    spv_ob = nd_shm(SPV_OB);
    if spv_ctl == 0 || spv_rdy == 0 || spv_gin == 0 || spv_m2 == 0 || spv_ob == 0 {
        vr_fr_n = spvl_rfr_start(vr_fr_k);
        return 0;
    }
    spv_sb = nd_mmap(SPV_SB);
    spv_eh = nd_alloc(SPV_EH);
    spv_shk_start();
    vpl_ovl_mirror_init();
    flush();
    na_eflush();
    spv_ppid = nd_getpid();
    let pid = nd_fork();
    if pid == 0 {
        spv_child(imp_pdeath(spv_ppid));
    }
    if pid > 18446744073709547520 {
        vr_fr_n = spvl_rfr_start(vr_fr_k);
        return 0;
    }
    spv_pid = pid;
    let c = spv_ctlp();
    ovl_mirror2(spv_m2, SPV_M2, c + SPV_C_MW, c + SPV_C_MR);
    spv_role = 1;
    return 1;
}

// Admission shards: as many as disk3 reserved reader slots for
// (TL_ADM_SHARDS, store/state.tl st_rsx), their rings mapped and the ready
// ring split in 2^spv_rsh parts (the mempool process's part 0, shard i's
// i + 1), before anything forks.
fn spv_shk_start() -> u64 {
    let k = 0;
    while k < SPV_SHMAX && st_rsx[k] != 0 fuel SPV_SHMAX {
        k = k + 1;
    }
    if k < 2 {
        return 0;
    }
    spv_shm = nd_shm(SPV_SHMAX * SPV_SHB);
    if spv_shm == 0 {
        return 0;
    }
    spv_shk = k;
    spv_rsh = 1;
    while (1 << spv_rsh) < k + 1 && spv_rsh < 4 fuel 4 {
        spv_rsh = spv_rsh + 1;
    }
    return k;
}

// --- the consensus process ---------------------------------------------------------

// A peer's transactions (a channel 6 batch, typ 1, or one devp2p
// transaction, typ 2) to the mempool process.
var spv_gn: [u8; 8];
@span(p, n) fn spv_gin_put(typ: u64, p: u64, n: u64) -> u64 {
    store64(bufaddr(spv_gn), n);
    if n > SPV_GIN || spv_rput(spv_mp(5, SPV_GIN), SPV_GIN, SPV_C_GW, SPV_C_GR, typ, bufaddr(spv_gn), 8, p, n) == 0 {
        spv_n_gdrop = wadd(spv_n_gdrop, 1);
        return 0;
    }
    spv_n_gin = wadd(spv_n_gin, 1);
    return 1;
}

// One ready record (spv_sb, type typ): a transaction for the builder, or
// one pl_sink_del took out.
fn spv_take(typ: u64) -> u64 {
    let q = spv_sbp();
    if typ == 2 {
        let s = mp_find(q);
        if s != MP_NONE {
            mp_drop(s);
            vr_n_del = wadd(vr_n_del, 1);
        }
        return 0;
    }
    // spv_rget halts on a payload longer than SPV_SB
    let rn = spv_rn;
    if typ != 1 || rn < 152 || rn > SPV_SB {
        return 0;
    }
    let f = load64(q);
    let h = q + 8;
    let raw = q + 152;
    let n = load64(q + 144);
    let lim = rn - 152;
    if n > lim {
        return 0;
    }
    if (f & 2) == 2 {
        let e = q + 64;
        sc_put(e, e + 32, load8(e + 52), load8(e + 53), e + 56);
    }
    if (f & 9) != 0 {
        if (f & 4) == 4 {
            pl_sink_from = q + 40;
        }
        if (f & 1) == 1 {
            node_gossip_tx(raw, n);
        }
        dw_announce(raw, n, h);
        pl_sink_from = 0;
    }
    if mp_find(h) != MP_NONE || mp_was_included(h) == 1 {
        return 0;
    }
    mp_hh_pre = h;
    let r = mp_add(raw, n);
    mp_hh_pre = 0;
    if r == 1 {
        spv_n_add = wadd(spv_n_add, 1);
        vr_n_sink = wadd(vr_n_sink, 1);
    }
    return r;
}

// The next record of the ready ring's part j (0 the mempool process's,
// i + 1 shard i's) into spv_sb: its type, 0 none.
fn spv_rdget(j: u64) -> u64 {
    let sh = spv_rsh;
    if sh > 4 || j >= 16 {
        exit(72);
    }
    let part = SPV_RDY >> sh;
    let cw = SPV_C_RW;
    if j > 0 {
        cw = spv_shc(j - 1, 3);
    }
    let ring = mem_sl(spv_mp(4, SPV_RDY), SPV_RDY, j * part, part);
    return spv_rget(ring, part, cw, wadd(cw, 8), spv_sbp(), SPV_SB);
}

// node_intake in the consensus process: the ready ring into the builder's
// mempool for at most SPV_PUMP_US; 2 or 1 while it is busy (as
// vr_poll_until's), 0 when it was empty.
fn spv_pump(now: u64) -> u64 {
    let t0 = imp_now_us();
    let k = 0;
    let more = 0;
    // the parts in turn (the mempool process's, then each shard's), up to
    // 32 records of one before the next, until all are empty
    let np = 1;
    if spv_shk > 1 && spv_shk <= SPV_SHMAX {
        np = spv_shk + 1;
    }
    let empty = 0;
    while empty < np fuel 18446744073709551615 {
        let j = spv_pj % np;
        spv_pj = j + 1;
        let got = 0;
        while got < 32 fuel 32 {
            let typ = spv_rdget(j);
            if typ == 0 {
                break;
            }
            spv_take(typ);
            got = got + 1;
        }
        k = wadd(k, got);
        if got == 0 {
            empty = empty + 1;
        } else {
            empty = 0;
            if imp_now_us() >= wadd(t0, SPV_PUMP_US) {
                more = 1;
                break;
            }
        }
    }
    spv_n_take = wadd(spv_n_take, k);
    let c = spv_ctlp();
    spv_c_stale = load64(c + SPV_C_STALE);
    spv_c_busy = load64(c + SPV_C_BUSY);
    spv_c_rep = load64(c + SPV_C_REP);
    store64(c + SPV_C_LOST, wadd(wadd(wadd(wadd(mp_n_strike, mp_n_old), mp_n_full), mp_n_refuse), mp_n_bad));
    if spv_said == 0 && (load64(c + SPV_C_STALE) == 1 || ovl_mirror2_bad() == 1) {
        spv_said = 1;
        na_eputs(bufaddr(spv_m_stale), 48);
        na_enum(load64(c + SPV_C_STALE));
        na_eput(47);
        na_enum(ovl_mirror2_bad());
        na_eput(10);
        na_eflush();
    }
    spv_pump_us = wadd(spv_pump_us, wsub(imp_now_us(), t0));
    if more == 1 {
        return 2;
    }
    if k > 0 {
        return 1;
    }
    return 0;
}

var spv_m_stale: [u8; 48] = "node: splitval mempool process stale ";
var spv_m_st: [u8; 96] = " spv blk/drop take/add gin/drop st/bad/stale pump_ms mp_busy_ms/rep_ms ";

// The consensus process's part of the stats line.
@total fn spv_stats() -> u64 {
    if spv_role != 1 {
        return 0;
    }
    na_eputs(bufaddr(spv_m_st), 96);
    na_enum(spv_n_blk);
    na_eput(47);
    na_enum(spv_n_blkdrop);
    na_eput(32);
    na_enum(spv_n_take);
    na_eput(47);
    na_enum(spv_n_add);
    na_eput(32);
    na_enum(spv_n_gin);
    na_eput(47);
    na_enum(spv_n_gdrop);
    na_eput(32);
    na_enum(ovl_mirror2_n());
    na_eput(47);
    na_enum(ovl_mirror2_bad());
    na_eput(47);
    na_enum(spv_c_stale);
    na_eput(32);
    na_enum(spv_pump_us / 1000);
    na_eput(32);
    na_enum(spv_c_busy / 1000);
    na_eput(47);
    na_enum(spv_c_rep / 1000);
    return 0;
}


// --- the mempool process -----------------------------------------------------------

// A state record (a committed block's write set 5, the block itself 6)
// over this process's state.
fn spv_apply(op: u64, pn: u64) -> u64 {
    if op == 6 {
        spvl_spv_take_block(spv_sb);
        spv_bfwd(pn);
        return 0;
    }
    if spv_stale == 1 {
        return 0;
    }
    let bad = 0;
    let e = spv_ehp();
    if op == 5 {
        af_gen = wadd(af_gen, 1);    // node/adm_fast.tl's per-head facts are stale
        if vpl_state_begin_block(load64(e + 80), 0) != IF_OK {
            bad = 1;
        } else if spvl_ovl_ws_apply(spv_sb, pn) != IF_OK {
            bad = 1;
        }
        vpl_state_par_settle();
    }
    if bad == 1 {
        spv_stale = 1;
        store64(spv_ctlp() + SPV_C_STALE, 1);
    }
    return 0;
}

// The dispatcher: committed block record (op 6's pn bytes in spv_sb) to
// every shard's block ring, waiting up to ~10 s for room in each.
fn spv_bfwd(pn: u64) -> u64 {
    if spv_shk < 2 || pn > SPV_SB {
        return 0;
    }
    let i = 0;
    while i < spv_shk && i < SPV_SHMAX fuel SPV_SHMAX {
        let c = spv_shc(i, 2);
        let t = 0;
        let ok = 0;
        if wadd(pn, 24) <= SPV_SHBK {
            while t < 100000 && ok == 0 fuel 100000 {
                ok = spv_rput(spv_shq(i, 2, SPV_SHBK), SPV_SHBK, c, wadd(c, 8), 6, spv_sbp(), pn, spv_sbp(), 0);
                if ok == 0 {
                    spv_nap(100);
                }
                t = t + 1;
            }
        }
        if ok == 0 {
            spv_n_bdrop = wadd(spv_n_bdrop, 1);
        }
        i = i + 1;
    }
    return 0;
}

fn spv_replay() -> u64 {
    let k = 0;
    while k < 64 fuel 64 {
        let c = spv_ctlp();
        let w = load64(c + SPV_C_MW);
        let r = load64(c + SPV_C_MR);
        if w == r {
            break;
        }
        let eh = spv_ehp();
        spv_cg(spv_m2p(), SPV_M2, r, eh, SPV_EH);
        let len = load64(eh);
        let op = load64(eh + 8);
        if len < SPV_EH {
            syscall6(60, 9, 0, 0, 0, 0, 0);
            return k;
        }
        let pn = len - SPV_EH;
        // The cursors only grow, so w < r means corrupt shared memory: exit 9
        // as the old checked w - r trapped.
        if w < r {
            syscall6(60, 9, 0, 0, 0, 0, 0);
            return k;
        }
        if pn > SPV_SB || w - r < len {
            syscall6(60, 9, 0, 0, 0, 0, 0);
            return k;
        }
        if pn > 0 {
            spv_cg(spv_m2p(), SPV_M2, wadd(r, SPV_EH), spv_sbp(), pn);
        }
        store64(c + SPV_C_MR, wadd(r, len));
        spv_apply(op, pn);
        store64(c + SPV_C_OPS, wadd(load64(c + SPV_C_OPS), 1));
        k = k + 1;
    }
    return k;
}

// Peers' transactions the consensus process received, into the intake
// queue (node/val_glue.tl node_tx_in, vg_iq_put).
fn spv_gin_drain() -> u64 {
    let k = 0;
    while k < 256 fuel 256 {
        let typ = spv_rget(spv_mp(5, SPV_GIN), SPV_GIN, SPV_C_GW, SPV_C_GR, spv_sbp(), SPV_SB);
        if typ == 0 {
            break;
        }
        // the payload is padded: its own length is its first word
        // (spv_rget halts on a payload longer than SPV_SB)
        let sb = spv_sbp();
        let n = load64(sb);
        let rn = spv_rn;
        if rn >= 8 && rn <= SPV_SB {
            let lim = rn - 8;
            if n <= lim {
                if typ == 1 {
                    node_tx_in(sb + 8, n);
                } else {
                    vg_iq_put(sb + 8, n, 0);
                }
            }
        }
        k = k + 1;
    }
    return k;
}

// --- admission shards ------------------------------------------------------------

// The shard of front-worker entry e: its recovered sender's, else 0.
@span(e, RFR_ES) fn spv_route(e: u64) -> u64 {
    if spv_shk < 2 || (load64(e + 8) & 1) == 0 {
        return 0;
    }
    let x = load64(e + 48) ^ load64(e + 56);
    x = x ^ (x >> 29);
    return x % spv_shk;
}

// The dispatcher: the shards' answers in, each worker's done word moved
// over its calls answered in order (and the worker woken), the shards'
// pending entries summed for the hold (spv_shp): the answers moved.
fn spv_dans() -> u64 {
    let c = spv_ctlp();
    let p = 0;
    let i = 0;
    while i < spv_shk && i < SPV_SHMAX fuel SPV_SHMAX {
        let a = spv_shc(i, 1);
        let n = 0;
        while n < 65536 fuel 65536 {
            if spv_rget(spv_shq(i, 1, SPV_SHQ), SPV_SHQ, a, wadd(a, 8), bufaddr(spv_dn), 16) == 0 {
                break;
            }
            let s = load64(bufaddr(spv_dn));
            let d = load64(bufaddr(spv_dn) + 8);
            if s < FW_MAX {
                spv_ans[s * RFR_N + (d & 4095)] = 1;
            }
            n = n + 1;
        }
        p = wadd(p, load64(c + SPV_C_SHW + 64 * i));
        i = i + 1;
    }
    spv_shp = p;
    let k = 0;
    let s = 0;
    while s < FW_MAX fuel FW_MAX {
        if rwp_pid[s] != 0 {
            let h = rfr_hdr(s);
            let d = load64(h + 64);
            let d0 = d;
            let it = 0;
            while d < spv_dc[s] && it < RFR_N fuel RFR_N {
                let x = s * RFR_N + (d & 4095);
                if spv_ans[x] == 0 {
                    break;
                }
                spv_ans[x] = 0;
                d = wadd(d, 1);
                it = it + 1;
            }
            if d != d0 {
                store64(h + 64, d);
                rfr_wake(s);
                k = wadd(k, wsub(d, d0));
            }
        }
        s = s + 1;
    }
    spv_n_dans = wadd(spv_n_dans, k);
    return k;
}

// The dispatcher (in node_intake's place for the front workers' rings,
// node/val_rpc.tl vr_fr_drain): the answers moved, then up to SPV_DISP new
// calls, in ring order, read ahead and queued to their shards: how many of
// both.
fn spv_disp() -> u64 {
    let k = spv_dans();
    let m = 0;
    let s = 0;
    while s < FW_MAX && m < SPV_DISP fuel FW_MAX {
        if rwp_pid[s] != 0 {
            let h = rfr_hdr(s);
            let d = spv_dc[s];
            let full = 0;
            let it = 0;
            while d < load64(h) && m < SPV_DISP && full == 0 && it < SPV_DISP fuel SPV_DISP {
                it = it + 1;
                let e = rfr_ent(s, d);
                let i = spv_route(e);
                let q = spv_shc(i, 0);
                store64(bufaddr(spv_dn), s);
                store64(bufaddr(spv_dn) + 8, d);
                spvl_vr_fr_pf(e);
                if spv_rput(spv_shq(i, 0, SPV_SHQ), SPV_SHQ, q, wadd(q, 8), 1, bufaddr(spv_dn), 16, bufaddr(spv_dn), 0) == 0 {
                    full = 1;
                } else {
                    d = wadd(d, 1);
                    m = m + 1;
                }
            }
            spv_dc[s] = d;
        }
        s = s + 1;
    }
    spv_n_disp = wadd(spv_n_disp, m);
    return wadd(k, m);
}

var spv_m_sh: [u8; 24] = "node: shard ";
var spv_m_shs: [u8; 48] = " busy_ms/calls/blocks/pending/bdrop ";

// Admission shard i (forked by the mempool process, mp its pid): its
// committed blocks applied to its pool, its calls admitted and answered,
// until the mempool process is gone.
fn spv_shard(armed: PdArmed, i: u64, mp: u64) -> u64 {
    if i >= SPV_SHMAX {
        exit(72);
    }
    spv_shi = i + 1;
    spv_mpid = mp;
    st_shard = i + 1;               // its own reader slot, no read-ahead (node/state_disk3.tl)
    rcw_n = 0;                      // the recovery workers are the dispatcher's
    let sh = spv_rsh;
    if sh > 4 {
        exit(72);
    }
    spv_rdo = (i + 1) * (SPV_RDY >> sh);
    spv_rco = wsub(spv_shc(i, 3), SPV_C_RW);
    let c = spv_ctlp();
    let w = SPV_C_SHW + 64 * i;
    store64(c + w + 8, nd_getpid());
    let qc = spv_shc(i, 0);
    let ac = spv_shc(i, 1);
    let bc = spv_shc(i, 2);
    let busy = 0;
    let idle = 0;
    let next = wadd(imp_now_ms(), 1000);
    while 1 fuel 18446744073709551615 {
        let t0 = imp_now_us();
        let did = 0;
        while did < 4 fuel 4 {
            if spv_rget(spv_shq(i, 2, SPV_SHBK), SPV_SHBK, bc, wadd(bc, 8), spv_sbp(), SPV_SB) != 6 {
                break;
            }
            spvl_spv_take_block(spv_sb);
            spv_n_dans = wadd(spv_n_dans, 1);
            did = did + 1;
        }
        let n = 0;
        while n < SPV_DISP fuel SPV_DISP {
            if spv_rget(spv_shq(i, 0, SPV_SHQ), SPV_SHQ, qc, wadd(qc, 8), bufaddr(spv_dn), 16) == 0 {
                break;
            }
            let s = load64(bufaddr(spv_dn));
            if s < FW_MAX {
                spvl_vr_fr_one(rfr_ent(s, load64(bufaddr(spv_dn) + 8)));
            }
            // the answers ring holds every call a worker may have out
            let t = 0;
            while spv_rput(spv_shq(i, 1, SPV_SHQ), SPV_SHQ, ac, wadd(ac, 8), 1, bufaddr(spv_dn), 16, bufaddr(spv_dn), 0) == 0 && t < 1000000 fuel 1000000 {
                spv_nap(10);
                t = t + 1;
            }
            n = n + 1;
        }
        spv_n_disp = wadd(spv_n_disp, n);
        store64(c + w, wadd(pl_cn[2 * PL_PENDING], pl_cn[2 * PL_PENDING + 1]));
        if did + n > 0 {
            busy = wadd(busy, wsub(imp_now_us(), t0));
            idle = 0;
        } else {
            idle = wadd(idle, 1);
            if idle < 32 {
                nd_yield();
            } else {
                spv_nap(100);
            }
        }
        let now = imp_now_ms();
        if now >= next {
            next = wadd(now, 1000);
            store64(c + w + 16, busy);
            store64(c + w + 24, spv_n_disp);
            store64(c + w + 32, spv_n_dans);
            na_eputs(bufaddr(spv_m_sh), 24);
            na_enum(i);
            na_eputs(bufaddr(spv_m_shs), 48);
            na_enum(busy / 1000);
            na_eput(47);
            na_enum(spv_n_disp);
            na_eput(47);
            na_enum(spv_n_dans);
            na_eput(47);
            na_enum(load64(c + w));
            na_eput(47);
            na_enum(spv_n_rdrop);
            na_eput(10);
            na_eflush();
            if nd_getppid() != mp {
                spv_exit_group();
            }
        }
    }
    spv_exit_group();
    return 0;
}

// The mempool process, after its front workers: its admission shards
// forked (each over its own reader slot; none has read the state yet).
fn spv_shards() -> u64 {
    if spv_shk < 2 {
        return 0;
    }
    flush();
    na_eflush();
    let mp = nd_getpid();
    let i = 0;
    while i < spv_shk && i < SPV_SHMAX fuel SPV_SHMAX {
        let pid = nd_fork();
        if pid == 0 {
            spv_shard(imp_pdeath(mp), i, mp);
        }
        if pid > 18446744073709547520 {
            // a call queued to a shard that never runs is never answered
            exit(72);
        }
        i = i + 1;
    }
    return 0;
}

var spv_m_mp: [u8; 32] = "node: mpool busy/rep/ops ";
var spv_m_blk: [u8; 16] = " blk ";
var spv_m_rdy: [u8; 24] = " ready put/drop ";
var spv_m_dsp: [u8; 32] = " shards k/disp/ans/pend/bdrop ";

fn spv_child_line(busy: u64, rep: u64) -> u64 {
    na_eputs(bufaddr(spv_m_mp), 32);
    na_enum(busy / 1000);
    na_eput(47);
    na_enum(rep / 1000);
    na_eput(47);
    na_enum(load64(spv_ctlp() + SPV_C_OPS));
    na_eputs(bufaddr(spv_m_blk), 16);
    na_enum(vr_n_blk);
    na_eputs(bufaddr(spv_m_rdy), 24);
    na_enum(spv_n_rput);
    na_eput(47);
    na_enum(spv_n_rdrop);
    if spv_shk > 1 {
        na_eputs(bufaddr(spv_m_dsp), 32);
        na_enum(spv_shk);
        na_eput(47);
        na_enum(spv_n_disp);
        na_eput(47);
        na_enum(spv_n_dans);
        na_eput(47);
        na_enum(spv_shp);
        na_eput(47);
        na_enum(spv_n_bdrop);
    }
    if (vg_n_gout | vg_n_gin) != 0 {
        na_eputs(bufaddr(vg_m_gos), 32);
        na_enum(vg_n_gout);
        na_eput(47);
        na_enum(vg_n_gin);
        na_eput(47);
        na_enum(vg_n_gnew);
    }
    vg_in_stats();
    vg_pool_stats();
    na_eput(10);
    na_eflush();
    return 0;
}

// armed: its death signal, made after the fork (#518)
fn spv_child(armed: PdArmed) -> u64 {
    spv_role = 2;
    st_fork_rd = wmul(st_fork_rd, 3);   // a reader of the disk store (node/state_disk.tl sdk_reader)
    store64(spv_ctlp() + SPV_C_PID, nd_getpid());
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_vpx = 0;
    imp_px_pool = 0;
    if_txquiet = 1;
    // the RPC's front workers and the sender recovery workers, this
    // process's own, forked without the state they never read
    // (node/val_harness.tl vh_fork_idle)
    vh_fork_idle(1);
    vr_fr_n = spvl_rfr_start(vr_fr_k);
    vgl_rcw_start(vg_recw);
    vh_fork_idle(0);
    spv_shards();
    vg_inrun = 1;
    let busy = 0;
    let rep = 0;
    let idle = 0;
    let next = wadd(imp_now_ms(), 1000);
    while 1 fuel 18446744073709551615 {
        let t0 = imp_now_us();
        let req0 = wadd(wadd(vr_n_req, vg_n_iq_adm), vr_n_fr);
        let did = spv_replay();
        let t1 = imp_now_us();
        if did > 0 {
            rep = wadd(rep, wsub(t1, t0));
        }
        did = did + spv_gin_drain();
        node_intake(imp_now_ms());
        if spv_shk > 1 {
            did = wadd(did, spv_disp());
        }
        rpc_admit_flush();
        if did > 0 || wadd(wadd(vr_n_req, vg_n_iq_adm), vr_n_fr) != req0 {
            busy = wadd(busy, wsub(imp_now_us(), t0));
            idle = 0;
        } else {
            idle = wadd(idle, 1);
            if idle < 32 {
                nd_yield();
            } else {
                spv_nap(100);
            }
        }
        let now = imp_now_ms();
        if now >= next {
            next = wadd(now, 1000);
            let c = spv_ctlp();
            store64(c + SPV_C_BUSY, busy);
            store64(c + SPV_C_REP, rep);
            store64(c + SPV_C_LOOP, wadd(load64(c + SPV_C_LOOP), 1));
            spv_child_line(busy, rep);
            if nd_getppid() != spv_ppid {
                spv_exit_group();
            }
        }
    }
    return 0;
}

