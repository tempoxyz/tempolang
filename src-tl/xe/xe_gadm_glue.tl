// xe_gadm_glue.tl: xe's general admission in a process of its own
// (TL_XE_GADM=1, docs/engine/xe_intake.md section 9), node/spv.tl's mempool
// process for the front workers' rings only. Linked into the STATE_FILES=xe
// validator only (a *_glue.tl file of xe.files, node/sources.sh XE_GLUE):
// node/spv.tl, node/val_rpc.tl and node/val_glue.tl call it under FW_XE, so
// the full and disk3 validators do not link it. Names spv_g.

@deterministic;

var spv_gp: u64;              // 1 the consensus process (spv_role 0), 2 general admission's process
                              // (spv_role 2); 0 otherwise

// --- xe's general admission (TL_XE_GADM=1) -------------------------------------------
// With xe's intake (STATE_FILES=xe, TL_XE_SRC=1) there is no mempool process:
// a request xe's front workers do not take (a general eth_sendRawTransaction,
// or a hot one admission sent today's path) is admitted by pl_admit from the
// workers' rings (node/val_rpc.tl vr_fr_drain), and in the consensus process
// that runs only between the leader's steps (node_intake), so its answer
// waited for the build of the block in progress (100s of ms). A front worker
// answers a connection's requests in order, so every hot request pipelined
// behind it waited as well. pl_admit cannot run inside the build: it opens
// and aborts a block on the state (node/rpc_pool.tl pl_exec: state_begin_block
// stacks on the build's open block, so it would read the build's writes, and
// state_abort aborts every pending block, the build's too).
//
// TL_XE_GADM=1 (off by default: one more copy of the state's changed pages)
// forks general admission's process here, after xin_start: the mempool
// process's role (spv_role 2) for the workers' rings only. It replays the
// consensus process's mirror stream (node/state_full.tl ovl_mirror2: each
// finalized block's write set) over its own copy of the state, so pl_admit
// reads the finalized tip, then the head the consensus process's RPC store
// filed (state op 7, spv_ghead_post): the store's ring maps one file in
// both processes (node/rpc.tl rs_fback), so it reads the head's record in
// place, for pl_admit's head facts and its pool's pass over the block
// (rpool_on_block); it files nothing there. It drains the front workers'
// rings (vr_fr_drain), its pool's new entries going onto the ready ring
// (node/val_rpc.tl spv_sink). The consensus process (spv_gp 1, spv_role 0)
// keeps everything else as without it: its RPC store and reads, the
// hand-over connections, peers' transactions, xe's admission; it stops
// draining the rings (vr_fr_n 0), and node_intake and the drain before each
// proposal (spv_gdrain) move the ready ring into the builder's mempool
// (spv_pump, spv_gdrain), from where xe's intake pools them (src-tl/xe/xe_in.tl
// xin_mfeed). 1 when the process runs; 0 (this process admits, as without
// it) when TL_XE_GADM is not 1, the RPC store's ring is not the file's
// (TL_RPC_RING_FILE=0) or a mapping or the fork failed.
var spv_kgp: [u8; 16] = "TL_XE_GADM=";
fn spv_gstart() -> u64 {
    if vr_fr_n == 0 || rs_fback != 1 || imp_env(bufaddr(spv_kgp), 11, 0) != 1 {
        return 0;
    }
    if spv_map() == 0 {
        return 0;
    }
    spv_m2 = nd_shm(SPV_M2);
    if spv_m2 == 0 {
        return 0;
    }
    spv_sb = nd_mmap(SPV_SB);
    nd_pool_note(spv_sb, SPV_SB, ND_P_SPV_SB);
    nd_prefault(spv_m2, SPV_M2, 1);      // spv_start's reason
    spv_eh = nd_alloc(SPV_EH);
    ovl_mirror_init();
    flush();
    na_eflush();
    spv_ppid = nd_getpid();
    let pid = nd_fork();
    if pid == 0 {
        spv_gchild(imp_pdeath_cons(spv_ppid));
        spv_exit_group(0);             // never past its loop: it runs none of this process's code
    }
    if pid > 18446744073709547520 {
        return 0;
    }
    spv_pid = pid;
    let c = spv_ctlp();
    ovl_mirror2(spv_m2, SPV_M2, c + SPV_C_MW, c + SPV_C_MR);
    spv_gp = 1;
    vr_fr_n = 0;                         // the rings are the child's now
    return 1;
}

// General admission's process: on the front workers' CPUs (lib/layout.tl;
// it forked from the leader, pinned to its core), it replays the mirror
// stream and admits the workers' rings' calls, at most SPV_PUMP_US a pass;
// a stats line a second (spv_child_line). It reads no other ring and
// answers nothing else.
fn spv_gchild(armed: PdArmed) -> u64 {
    spv_role = 2;
    spv_gp = 2;
    ly_child();
    nd_prefault(spv_m2, SPV_M2, 0);
    store64(spv_ctlp() + SPV_C_PID, nd_getpid());
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_vpx = 0;
    imp_px_pool = 0;
    if_txquiet = 1;
    vg_inrun = 1;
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
        let k = vr_fr_drain(wadd(t1, SPV_PUMP_US));
        rpc_admit_flush();
        if did > 0 || k > 0 {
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
                spv_exit_group(0);
            }
        }
    }
    return 0;
}

// The consensus process, after its RPC store filed a block (node/val_rpc.tl
// vt_committed, vr_anchor): the store's new head to general admission's
// process as state op 7 (its number, slot, the record's offset and length
// in the store's ring, the head's timestamp), once per block filed.
var spv_gh: [u8; 40];
var spv_gnb: u64;             // rpc_n_blocks at the last post
fn spv_ghead_post() -> u64 {
    if rs_have == 0 || rpc_n_blocks == spv_gnb {
        return 0;
    }
    let s = rs_slot(rs_head);
    if s >= RS_SLOTS {
        return 0;                    // RS_NONE: not stored
    }
    spv_gnb = rpc_n_blocks;
    let ho: u64 = rs_off[s];
    let hl: u64 = rs_len[s];
    let ht: u64 = rpc_head_ts;
    let b = bufaddr(spv_gh);
    mem_st64(b, 5, 0, rs_head);
    mem_st64(b, 5, 1, s);
    mem_st64(b, 5, 2, ho);
    mem_st64(b, 5, 3, hl);
    mem_st64(b, 5, 4, ht);
    if ovl_mirror2_op(7, b, b, rs_head, b, 40) == 1 {
        spv_n_blk = wadd(spv_n_blk, 1);
    } else {
        spv_n_blkdrop = wadd(spv_n_blkdrop, 1);
    }
    return 0;
}

// State op 7 in general admission's process (pn payload bytes at q): the
// consensus process's RPC head as this process's (the record read in place
// in the shared ring), then its pool's pass over that block. A record out
// of the ring or a slot that is not its number's: exit 9, as spv_replay's
// other corrupt records.
@span(q, SPV_SB) fn spv_ghead(q: u64, pn: u64) -> u64 {
    let num = load64(q);
    let s = load64(q + 8);
    let off = load64(q + 16);
    let len = load64(q + 24);
    if pn < 40 || s >= RS_SLOTS || s != num % RS_SLOTS || off > RS_MAX || len > RS_MAX - off {
        syscall6(60, 9, 0, 0, 0, 0, 0);
        return 0;
    }
    rs_num[s] = wadd(num, 1);
    rs_off[s] = off;
    rs_len[s] = len;
    rs_head = num;
    rs_have = 1;
    rpc_head_ts = load64(q + 32);
    rpc_n_blocks = wadd(rpc_n_blocks, 1);
    vr_n_blk = wadd(vr_n_blk, 1);
    rpool_on_block();
    return 0;
}

// Before a proposal (node/val_glue.tl node_propose, after spv_drain): the
// ready ring drained into the builder's mempool for at most SPV_DRAIN_US, as
// spv_drain does for the mempool process's (the records taken).
fn spv_gdrain() -> u64 {
    let t0 = imp_now_us();
    let k0 = spv_n_take;
    spv_pump_for(SPV_DRAIN_US);
    spv_l_drain = wsub(spv_n_take, k0);
    spv_n_drain = wadd(spv_n_drain, spv_l_drain);
    spv_drain_us = wadd(spv_drain_us, wsub(imp_now_us(), t0));
    return spv_l_drain;
}
