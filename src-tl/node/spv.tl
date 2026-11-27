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


// Raw syscalls without memory arguments, and the calls into files that are
// not checked yet, each a one-line audited forwarder.
@total fn spv_nanosleep() -> u64 { return syscall6(35, bufaddr(spv_ts), 0, 0, 0, 0, 0); }
@total fn spv_exit_group() -> u64 { return syscall6(231, 0, 0, 0, 0, 0, 0); }
@trusted("node/val_rpc.tl's spv_rput (@legacy, not checked yet)") fn spvl_spv_rput(base: u64, cap: u64, cw: u64, cr: u64, typ: u64, a: u64, an: u64, b: u64, bn: u64) -> u64 { return spv_rput(base, cap, cw, cr, typ, a, an, b, bn); }
@trusted("node/val_rpc.tl's spv_rget (@legacy, not checked yet)") fn spvl_spv_rget(base: u64, cap: u64, cw: u64, cr: u64, dst: u64, dcap: u64) -> u64 { return spv_rget(base, cap, cw, cr, dst, dcap); }
@trusted("node/val_rpc.tl's spv_take_block (@legacy, not checked yet)") fn spvl_spv_take_block(q: u64) -> u64 { return spv_take_block(q); }
@trusted("node/state_full.tl's ovl_ws_apply (@legacy, not checked yet)") fn spvl_ovl_ws_apply(p: u64, n: u64) -> u64 { return ovl_ws_apply(p, n); }
@trusted("node/rpc_workers.tl's rfr_start (@legacy, not checked yet)") fn spvl_rfr_start(k: u64) -> u64 { return rfr_start(k); }

// The shared words, the record payload buffer and the state record header
// as spans.
@trusted("spv_ctl (node/val_rpc.tl) is 0 or the 4096-byte shared mapping spv_start made with nd_shm (its only assignment; never unmapped); halts on 0") @span(return, 4096) fn spv_ctlp() -> u64 {
    if spv_ctl == 0 {
        exit(72);
    }
    return spv_ctl;
}
@trusted("spv_m2 is 0 or the SPV_M2-byte shared mapping spv_start made with nd_shm (its only assignment; never unmapped); halts on 0") @span(return, SPV_M2) fn spv_m2p() -> u64 { if spv_m2 == 0 { exit(72); } return spv_m2; }
@trusted("spv_sb is 0 or the SPV_SB-byte nd_mmap mapping spv_start made (its only assignment; never unmapped); halts on 0") @span(return, SPV_SB) fn spv_sbp() -> u64 {
    if spv_sb == 0 {
        exit(72);
    }
    return spv_sb;
}
@trusted("spv_eh is 0 or the SPV_EH-byte arena block spv_start allocated (its only assignment; the arena never frees); halts on 0") @span(return, SPV_EH) fn spv_ehp() -> u64 {
    if spv_eh == 0 {
        exit(72);
    }
    return spv_eh;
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
    // the builder takes pre-classified entries (node/pre_cls.tl; TL_PRECLS=0
    // off, 2 its canary), split or not
    pc_on = vgl_imp_env(bufaddr(spv_pck), 10, 1);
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
    // the expiring-nonce marks of every block from here on (node/sel_seen.tl;
    // TL_SEL_SEEN=1 on, 2 its canary; off by default: the bench box lost
    // ~10% cold with it, the seen slot's miss moving to execution's
    // hd_ftn_mark), in this process only
    xm_start(vgl_imp_env(bufaddr(spv_ssk), 12, 0), spv_held_top());
    return 1;
}

var spv_ssk: [u8; 16] = "TL_SEL_SEEN=";
var spv_pck: [u8; 16] = "TL_PRECLS=";

// The highest block the voter finalized or holds (verified or not): the
// marks of every block numbered above it are still to be made.
@total fn spv_held_top() -> u64 {
    let f = vt_tip_num;
    let s = 0;
    while s < VT_N fuel VT_N {
        if vt_st[s] != VT_EMPTY && vt_num[s] > f {
            f = vt_num[s];
        }
        s = s + 1;
    }
    return f;
}

// --- the consensus process ---------------------------------------------------------

// A peer's transactions (a channel 6 batch, typ 1, or one devp2p
// transaction, typ 2) to the mempool process.
var spv_gn: [u8; 8];
fn spv_gin_put(typ: u64, p: u64, n: u64) -> u64 {
    store64(bufaddr(spv_gn), n);
    if spvl_spv_rput(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, typ, bufaddr(spv_gn), 8, p, n) == 0 {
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
    if typ != 1 || rn < SPV_RH || rn > SPV_SB {
        return 0;
    }
    let f = load64(q);
    let h = q + 8;
    let raw = q + SPV_RH;
    let n = load64(q + 144);
    let lim = rn - SPV_RH;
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
    mp_adm_pre = load64(q + 152);   // the record's stamp (node/val_rpc.tl spv_sink)
    let r = mp_add(raw, n);
    mp_hh_pre = 0;
    mp_adm_pre = 0;
    if r == 1 {
        // its pre-classified block (node/pre_cls.tl), when the record has one
        pc_put(mp_slot(wsub(mp_tail, 1)), q + SPV_PC, h);
        spv_n_add = wadd(spv_n_add, 1);
        vr_n_sink = wadd(vr_n_sink, 1);
    }
    return r;
}

// node_intake in the consensus process: the ready ring into the builder's
// mempool for at most SPV_PUMP_US; 2 or 1 while it is busy (as
// vr_poll_until's), 0 when it was empty.
fn spv_pump(now: u64) -> u64 {
    let t0 = imp_now_us();
    let k = 0;
    let more = 0;
    while 1 fuel 18446744073709551615 {
        let typ = spvl_spv_rget(spv_rdy, SPV_RDY, SPV_C_RW, SPV_C_RR, spv_sb, SPV_SB);
        if typ == 0 {
            break;
        }
        spv_take(typ);
        k = wadd(k, 1);
        if (k & 31) == 0 && imp_now_us() >= wadd(t0, SPV_PUMP_US) {
            more = 1;
            break;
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
var spv_m_ss: [u8; 48] = " selseen fast/read/nostamp floor/lift ";
var spv_m_pc: [u8; 32] = " precls put/take/fork ";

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
    // node/sel_seen.tl: pr_seen's answers without the store read, its
    // reads (a mark above the stamp or the stamp below the floor), its
    // reads for want of a stamp; the floor and its raises
    na_eputs(bufaddr(spv_m_ss), 48);
    na_enum(xm_n_fast);
    na_eput(47);
    na_enum(xm_n_read);
    na_eput(47);
    na_enum(xm_n_nost);
    na_eput(32);
    na_enum(xm_floor);
    na_eput(47);
    na_enum(xm_n_lift);
    // node/pre_take.tl: blocks stored with their slots, entries classified
    // from one, blocks of another fork passed over
    na_eputs(bufaddr(spv_m_pc), 22);
    na_enum(pc_n_put);
    na_eput(47);
    na_enum(pc_n_take);
    na_eput(47);
    na_enum(pc_n_fork);
    return 0;
}


// --- the mempool process -----------------------------------------------------------

// A state record (a committed block's write set 5, the block itself 6)
// over this process's state.
fn spv_apply(op: u64, pn: u64) -> u64 {
    if op == 6 {
        spvl_spv_take_block(spv_sb);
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
        let typ = spvl_spv_rget(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, spv_sb, SPV_SB);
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

var spv_m_mp: [u8; 32] = "node: mpool busy/rep/ops ";
var spv_m_blk: [u8; 16] = " blk ";
var spv_m_rdy: [u8; 24] = " ready put/drop ";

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

