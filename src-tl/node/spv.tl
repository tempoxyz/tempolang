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
var spv_shslot: [u64; 8];     // shard j's reader slot (node/rpc_state_*.tl rpc_shard_slot)
var spv_shpid: [u64; 8];      // shard j's pid (the mempool process)
var spv_shpr: u64;            // the ready ring spv_pump starts at (round-robin)
var spv_clr: u64;             // a shard: the pool clears it followed (SPV_C_CLR)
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

// The state ring, the record payload buffer and the state record header
// as spans (the shared words: node/val_rpc.tl spv_ctlp).
@total @span(return, SPV_M2) fn spv_m2p() -> u64 { if spv_m2 == 0 { exit(72); } return spv_m2; }
@total @span(return, SPV_SB) fn spv_sbp() -> u64 {
    if spv_sb == 0 {
        exit(72);
    }
    return spv_sb;
}
@total @span(return, SPV_EH) fn spv_ehp() -> u64 {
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
    // xe's intake (STATE_FILES=xe, TL_XE_SRC=1) owns the
    // mempool role whatever TL_SPLITVAL says: no mempool process (nothing
    // mirrors the state), the front workers forked from this process,
    // which admits (src-tl/xe/xe_in.tl xin_start)
    if FW_XE == 1 {
        if xin_want() == 1 {
            return xin_start();
        }
    }
    // over a disk store: with TL_SPLITVAL=1, when the store serves forked
    // readers (st_fork_rd 1, node/state_disk2.tl)
    if vr_on == 0 || spv_role != 0 || st_fetch > st_fork_rd || imp_env(bufaddr(spv_k), 12, wmul(spv_dflt, wsub(1, st_fetch))) != 1 {
        return 0;
    }
    // admission sharded by sender (TL_SPV_SHARDS, node/val_rpc.tl): a reader
    // slot per shard past the first, reserved here as the store's reserved
    // the mempool process's (node/rpc_state_*.tl rpc_shard_slot), as many
    // shards as slots
    spv_nsh = imp_env(bufaddr(spv_k_sh), 14, 1);
    if spv_nsh > SPV_SH_MAX {
        spv_nsh = SPV_SH_MAX;
    }
    if spv_nsh < 1 {
        spv_nsh = 1;
    }
    let mapped = spv_map();
    spv_m2 = nd_shm(SPV_M2);
    if mapped == 0 || spv_m2 == 0 {
        vr_fr_n = rfr_start(vr_fr_k);
        return 0;
    }
    let j = 1;
    while j < spv_nsh && j < SPV_SH_MAX fuel SPV_SH_MAX {
        spv_shslot[j] = rpc_shard_slot();
        if spv_shslot[j] == 0 {
            spv_nsh = j;
        }
        j = j + 1;
    }
    spv_sb = nd_mmap(SPV_SB);
    nd_pool_note(spv_sb, SPV_SB, ND_P_SPV_SB);
    spv_eh = nd_alloc(SPV_EH);
    ovl_mirror_init();
    flush();
    na_eflush();
    spv_ppid = nd_getpid();
    let pid = nd_fork();
    if pid == 0 {
        spv_child(imp_pdeath(spv_ppid));
    }
    if pid > 18446744073709547520 {
        vr_fr_n = rfr_start(vr_fr_k);
        return 0;
    }
    spv_pid = pid;
    let c = spv_ctlp();
    ovl_mirror2(spv_m2, SPV_M2, c + SPV_C_MW, c + SPV_C_MR);
    spv_role = 1;
    // the mempool process serves the RPC, older blocks' proofs included
    // (node/rpc_proof_full.tl): this process files no history for them
    if_nohist = 1;
    return 1;
}

// --- the consensus process ---------------------------------------------------------

// A peer's transactions (a channel 6 batch, typ 1, or one devp2p
// transaction, typ 2) to the mempool process.
var spv_gn: [u8; 8];
@span(p, n) fn spv_gin_put(typ: u64, p: u64, n: u64) -> u64 {
    store64(bufaddr(spv_gn), n);
    if spv_gin == 0 || spv_rput(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, typ, bufaddr(spv_gn), 8, p, n) == 0 {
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

// The next record of shard j's ready ring into spv_sb: its type, 0 none.
fn spv_rget_sh(j: u64) -> u64 {
    if j == 0 {
        if spv_rdy == 0 {
            return 0;
        }
        return spv_rget(spv_rdy, SPV_RDY, SPV_C_RW, SPV_C_RR, spv_sbp(), SPV_SB);
    }
    if spv_rdyx == 0 || j >= SPV_SH_MAX {
        return 0;
    }
    return spv_rget(spv_rdyj(j), SPV_RDY, spv_shw(j, 0), spv_shw(j, 8), spv_sbp(), SPV_SB);
}

// node_intake in the consensus process: the ready ring into the builder's
// mempool for at most SPV_PUMP_US; 2 or 1 while it is busy (as
// vr_poll_until's), 0 when it was empty.
fn spv_pump(now: u64) -> u64 {
    let t0 = imp_now_us();
    let k = 0;
    let more = 0;
    // the shards' rings in turn (TL_SPV_SHARDS), each until empty, a
    // different one first each call
    let ns = spv_nsh;
    if ns < 1 {
        ns = 1;
    }
    if ns > SPV_SH_MAX {
        ns = SPV_SH_MAX;
    }
    spv_shpr = wadd(spv_shpr, 1);
    let q = 0;
    while q < ns && more == 0 fuel SPV_SH_MAX {
        let j = wadd(spv_shpr, q) % ns;
        while 1 fuel 18446744073709551615 {
            let typ = spv_rget_sh(j);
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
        q = q + 1;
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
        spv_take_block(spv_sbp());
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
        } else if ovl_ws_apply(mem_sl(spv_sbp(), SPV_SB, 0, pn), pn) != IF_OK {
            bad = 1;
        }
        state_par_settle();
    }
    if bad == 1 {
        spv_stale = 1;
        store64(spv_ctlp() + SPV_C_STALE, 1);
    }
    return 0;
}

fn spv_replay() -> u64 {
    // sharded (TL_SPV_SHARDS): each shard's own cursor; shard 0 publishes
    // their lowest as the replayed word the writer reads (spv_mr_pub)
    let mr = SPV_C_MR;
    if spv_nsh > 1 {
        mr = spv_shw(spv_shi, 16);
    }
    let k = 0;
    while k < 64 fuel 64 {
        let c = spv_ctlp();
        let w = load64(c + SPV_C_MW);
        let r = load64(c + mr);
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
        store64(c + mr, wadd(r, len));
        spv_apply(op, pn);
        store64(c + SPV_C_OPS, wadd(load64(c + SPV_C_OPS), 1));
        k = k + 1;
    }
    return k;
}

// Shard 0: the shards' lowest state cursor as the replayed word.
fn spv_mr_pub() -> u64 {
    if spv_nsh <= 1 || spv_shi != 0 {
        return 0;
    }
    let c = spv_ctlp();
    let lo = load64(c + spv_shw(0, 16));
    let j = 1;
    while j < spv_nsh && j < SPV_SH_MAX fuel SPV_SH_MAX {
        let r = load64(c + spv_shw(j, 16));
        if r < lo {
            lo = r;
        }
        j = j + 1;
    }
    if lo > load64(c + SPV_C_MR) {
        store64(c + SPV_C_MR, lo);
    }
    return 0;
}

// Peers' transactions the consensus process received, into the intake
// queue (node/val_glue.tl node_tx_in, vg_iq_put).
fn spv_gin_drain() -> u64 {
    let k = 0;
    while k < 256 fuel 256 {
        let typ = 0;
        if spv_gin != 0 {
            typ = spv_rget(spv_gin, SPV_GIN, SPV_C_GW, SPV_C_GR, spv_sbp(), SPV_SB);
        }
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

// The mempool process (shard 0): shards 1 .. spv_nsh - 1 forked, their
// cursors at the rings' and the stream's current positions first.
fn spv_sh_fork() -> u64 {
    let c = spv_ctlp();
    let j = 0;
    while j < spv_nsh && j < SPV_SH_MAX fuel SPV_SH_MAX {
        store64(c + spv_shw(j, 16), load64(c + SPV_C_MR));
        store64(c + spv_shw(j, 24), 0);
        let s = 0;
        while s < FW_MAX fuel FW_MAX {
            store64(c + spv_fcw(j, s), load64(rfr_hdr(s) + 64));
            s = s + 1;
        }
        j = j + 1;
    }
    flush();
    na_eflush();
    let me = nd_getpid();
    j = 1;
    while j < spv_nsh && j < SPV_SH_MAX fuel SPV_SH_MAX {
        let pid = nd_fork();
        if pid == 0 {
            spv_shard(j, me, imp_pdeath(me));
        }
        if pid > 18446744073709547520 {
            // no fork: the shards already forked partition by spv_nsh, so
            // the count cannot shrink under them; the mempool process
            // stops (its children with it: their death signal)
            na_eputs(bufaddr(spv_m_shf), 32);
            na_enum(j);
            na_eput(10);
            na_eflush();
            spv_exit_group();
        }
        spv_shpid[j] = pid;
        j = j + 1;
    }
    return 0;
}

var spv_m_sh: [u8; 16] = "node: mshard ";
var spv_m_shf: [u8; 32] = "node: mshard fork failed ";
var spv_m_sh1: [u8; 32] = " busy/rep/ops ";
var spv_m_sh2: [u8; 16] = " adm ";

// Shard j's loop (a child of the mempool process me): the state stream at
// its own cursor (pool maintenance at each committed block), then its own
// entries of the front workers' rings; nothing else.
fn spv_shard(j: u64, me: u64, armed: PdArmed) -> u64 {
    spv_shi = j;
    rpc_shard_child(spv_shslot[j & 7]);
    let c = spv_ctlp();
    store64(c + spv_shw(j, 40), nd_getpid());
    spv_clr = load64(c + SPV_C_CLR);
    let busy = 0;
    let rep = 0;
    let idle = 0;
    let next = wadd(imp_now_ms(), 1000);
    while 1 fuel 18446744073709551615 {
        let t0 = imp_now_us();
        let did = spv_replay();
        let t1 = imp_now_us();
        if did > 0 {
            rep = wadd(rep, wsub(t1, t0));
        }
        if load64(c + SPV_C_CLR) != spv_clr {
            spv_clr = load64(c + SPV_C_CLR);
            vr_pool_clear();
        }
        let k = vr_fr_drain(wadd(imp_now_us(), VG_IN_US));
        if k > 0 {
            did = wadd(did, k);
        }
        rpc_admit_flush();
        spv_pend_pub();
        if did > 0 {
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
            store64(c + spv_shw(j, 32), busy);
            store64(c + spv_shw(j, 48), wadd(load64(c + spv_shw(j, 48)), 1));
            na_eputs(bufaddr(spv_m_sh), 16);
            na_enum(j);
            na_eputs(bufaddr(spv_m_sh1), 32);
            na_enum(busy / 1000);
            na_eput(47);
            na_enum(rep / 1000);
            na_eput(47);
            na_enum(vr_n_blk);
            na_eputs(bufaddr(spv_m_sh2), 16);
            na_enum(vr_n_fr);

            na_eputs(bufaddr(spv_m_rdy), 24);
            na_enum(spv_n_rput);
            na_eput(47);
            na_enum(spv_n_rdrop);
            vg_pool_stats();
            na_eput(10);
            na_eflush();
            if nd_getppid() != me {
                spv_exit_group();
            }
        }
    }
    return 0;
}

// armed: its death signal, made after the fork (#518)
fn spv_child(armed: PdArmed) -> u64 {
    spv_role = 2;
    st_fork_rd = wmul(st_fork_rd, 3);   // a reader of the disk store (node/state_disk2_rd.tl)
    store64(spv_ctlp() + SPV_C_PID, nd_getpid());
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_vpx = 0;
    imp_px_pool = 0;
    if_txquiet = 1;
    // the RPC's front workers and the sender recovery workers, this
    // process's own, forked without the state they never read
    // (node/val_harness.tl vh_fork_idle)
    // the shards (TL_SPV_SHARDS): before this process's first state read
    // (each takes its own reader slot at its own; vh_fork_idle(1) claims
    // this process's), so before the front workers, whose ring they share
    // (mapped here first), and the recovery workers (a shard recovers what
    // it needs itself)
    if spv_nsh > 1 {
        if vr_fr_k == 0 || rh_lfd == 0 {
            spv_nsh = 1;
        } else {
            fw_map();
            spv_sh_fork();
        }
    }
    vh_fork_idle(1);
    vr_fr_n = rfr_start(vr_fr_k);
    rcw_start(vg_recw);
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
        rpc_admit_flush();
        if spv_nsh > 1 {
            spv_mr_pub();
            spv_pend_pub();
        }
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

