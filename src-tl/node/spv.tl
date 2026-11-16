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

fn spv_nap(us: u64) -> u64 {
    store64(bufaddr(spv_ts), 0);
    store64(bufaddr(spv_ts) + 8, us * 1000);
    syscall6(35, bufaddr(spv_ts), 0, 0, 0, 0, 0);
    return 0;
}

// node_start, before the recovery workers start: 1 when the mempool
// process runs.
fn spv_start() -> u64 {
    if vr_on == 0 || spv_env() != 1 {
        return 0;
    }
    if spv_role != 0 {
        return 0;
    }
    spv_ctl = spv_mmap(4096);
    spv_rdy = spv_mmap(SPV_RDY);
    spv_gin = spv_mmap(SPV_GIN);
    spv_m2 = spv_mmap(SPV_M2);
    spv_ob = spv_mmap(SPV_OB);
    if spv_ctl == 0 || spv_rdy == 0 || spv_gin == 0 || spv_m2 == 0 || spv_ob == 0 {
        vr_fr_n = rfr_start(vr_fr_k);
        return 0;
    }
    spv_sb = nd_mmap(SPV_SB);
    spv_eh = arena_alloc(SPV_EH);
    ovl_mirror_init();
    flush();
    na_eflush();
    spv_ppid = syscall6(39, 0, 0, 0, 0, 0, 0);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        spv_child();
    }
    if pid > 18446744073709547520 {
        vr_fr_n = rfr_start(vr_fr_k);
        return 0;
    }
    spv_pid = pid;
    ovl_mirror2(spv_m2, SPV_M2, spv_ctl + SPV_C_MW, spv_ctl + SPV_C_MR);
    spv_role = 1;
    return 1;
}

// --- the consensus process ---------------------------------------------------------

// A peer's transactions (a channel 6 batch, typ 1, or one devp2p
// transaction, typ 2) to the mempool process.
var spv_gn: [u8; 8];
fn spv_gin_put(typ: u64, p: u64, n: u64) -> u64 {
    store64(bufaddr(spv_gn), n);
    if spv_rput(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, typ, bufaddr(spv_gn), 8, p, n) == 0 {
        spv_n_gdrop = spv_n_gdrop + 1;
        return 0;
    }
    spv_n_gin = spv_n_gin + 1;
    return 1;
}

// One ready record (spv_sb, type typ): a transaction for the builder, or
// one pl_sink_del took out.
fn spv_take(typ: u64) -> u64 {
    let q = spv_sb;
    if typ == 2 {
        let s = mp_find(q);
        if s != MP_NONE {
            mp_drop(s);
            vr_n_del = vr_n_del + 1;
        }
        return 0;
    }
    if typ != 1 || spv_rn < 152 {
        return 0;
    }
    let f = load64(q);
    let h = q + 8;
    let raw = q + 152;
    let n = load64(q + 144);
    if n > spv_rn - 152 {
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
        spv_n_add = spv_n_add + 1;
        vr_n_sink = vr_n_sink + 1;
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
        let typ = spv_rget(spv_rdy, SPV_RDY, SPV_C_RW, SPV_C_RR, spv_sb, SPV_SB);
        if typ == 0 {
            break;
        }
        spv_take(typ);
        k = k + 1;
        if (k & 31) == 0 && imp_now_us() >= t0 + SPV_PUMP_US {
            more = 1;
            break;
        }
    }
    spv_n_take = spv_n_take + k;
    spv_c_stale = load64(spv_ctl + SPV_C_STALE);
    spv_c_busy = load64(spv_ctl + SPV_C_BUSY);
    spv_c_rep = load64(spv_ctl + SPV_C_REP);
    store64(spv_ctl + SPV_C_LOST, mp_n_strike + mp_n_old + mp_n_full + mp_n_refuse + mp_n_bad);
    if spv_said == 0 && (load64(spv_ctl + SPV_C_STALE) == 1 || ovl_mirror2_bad() == 1) {
        spv_said = 1;
        na_eputs(bufaddr(spv_m_stale), 48);
        na_enum(load64(spv_ctl + SPV_C_STALE));
        na_eput(47);
        na_enum(ovl_mirror2_bad());
        na_eput(10);
        na_eflush();
    }
    spv_pump_us = spv_pump_us + (imp_now_us() - t0);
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
        spv_take_block(spv_sb);
        return 0;
    }
    if spv_stale == 1 {
        return 0;
    }
    let bad = 0;
    let e = spv_eh;
    if op == 5 {
        if state_begin_block(load64(e + 80), 0) != IF_OK {
            bad = 1;
        } else if ovl_ws_apply(spv_sb, pn) != IF_OK {
            bad = 1;
        }
        state_par_settle();
    }
    if bad == 1 {
        spv_stale = 1;
        store64(spv_ctl + SPV_C_STALE, 1);
    }
    return 0;
}

fn spv_replay() -> u64 {
    let k = 0;
    while k < 64 fuel 64 {
        let w = load64(spv_ctl + SPV_C_MW);
        let r = load64(spv_ctl + SPV_C_MR);
        if w == r {
            break;
        }
        spv_cg(spv_m2, SPV_M2, r, spv_eh, SPV_EH);
        let len = load64(spv_eh);
        let op = load64(spv_eh + 8);
        if len < SPV_EH || len - SPV_EH > SPV_SB || w - r < len {
            syscall6(60, 9, 0, 0, 0, 0, 0);
        }
        let pn = len - SPV_EH;
        if pn > 0 {
            spv_cg(spv_m2, SPV_M2, r + SPV_EH, spv_sb, pn);
        }
        store64(spv_ctl + SPV_C_MR, r + len);
        spv_apply(op, pn);
        store64(spv_ctl + SPV_C_OPS, load64(spv_ctl + SPV_C_OPS) + 1);
        k = k + 1;
    }
    return k;
}

// Peers' transactions the consensus process received, into the intake
// queue (node/val_glue.tl node_tx_in, vg_iq_put).
fn spv_gin_drain() -> u64 {
    let k = 0;
    while k < 256 fuel 256 {
        let typ = spv_rget(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, spv_sb, SPV_SB);
        if typ == 0 {
            break;
        }
        // the payload is padded: its own length is its first word
        let n = load64(spv_sb);
        if n + 8 <= spv_rn {
            if typ == 1 {
                node_tx_in(spv_sb + 8, n);
            } else {
                vg_iq_put(spv_sb + 8, n, 0);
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
    na_enum(load64(spv_ctl + SPV_C_OPS));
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

fn spv_child() -> u64 {
    spv_role = 2;
    imp_pdeath(spv_ppid);
    store64(spv_ctl + SPV_C_PID, syscall6(39, 0, 0, 0, 0, 0, 0));
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_vpx = 0;
    imp_px_pool = 0;
    if_txquiet = 1;
    // the RPC's front workers and the sender recovery workers, this
    // process's own
    vr_fr_n = rfr_start(vr_fr_k);
    rcw_start(vg_recw);
    vg_inrun = 1;
    let busy = 0;
    let rep = 0;
    let idle = 0;
    let next = imp_now_ms() + 1000;
    while 1 fuel 18446744073709551615 {
        let t0 = imp_now_us();
        let req0 = vr_n_req + vg_n_iq_adm + vr_n_fr;
        let did = spv_replay();
        let t1 = imp_now_us();
        if did > 0 {
            rep = rep + (t1 - t0);
        }
        did = did + spv_gin_drain();
        node_intake(imp_now_ms());
        store64(spv_ctl + SPV_C_PEND, pl_cn[2 * PL_PENDING] + pl_cn[2 * PL_PENDING + 1]);
        store64(spv_ctl + SPV_C_QUE, pl_cn[2 * PL_QUEUED] + pl_cn[2 * PL_QUEUED + 1]);
        if did > 0 || vr_n_req + vg_n_iq_adm + vr_n_fr != req0 {
            busy = busy + (imp_now_us() - t0);
            idle = 0;
        } else {
            idle = idle + 1;
            if idle < 32 {
                syscall6(24, 0, 0, 0, 0, 0, 0);
            } else {
                spv_nap(100);
            }
        }
        let now = imp_now_ms();
        if now >= next {
            next = now + 1000;
            store64(spv_ctl + SPV_C_BUSY, busy);
            store64(spv_ctl + SPV_C_REP, rep);
            store64(spv_ctl + SPV_C_LOOP, load64(spv_ctl + SPV_C_LOOP) + 1);
            spv_child_line(busy, rep);
            if syscall6(110, 0, 0, 0, 0, 0, 0) != spv_ppid {
                syscall6(231, 0, 0, 0, 0, 0, 0);
            }
        }
    }
    return 0;
}

@legacy;
