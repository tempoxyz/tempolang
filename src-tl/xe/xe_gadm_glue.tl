// xe_gadm_glue.tl: xe's general admission in a process of its own
// (TL_XE_GADM=1, docs/engine/xe_intake.md section 9), node/spv.tl's mempool
// process for the front workers' rings only. Linked into the STATE_FILES=xe
// validator only (a *_glue.tl file of xe.files, node/sources.sh XE_GLUE):
// node/spv.tl, node/val_rpc.tl and node/val_glue.tl call it under FW_XE, so
// the full and disk3 validators do not link it. Names spv_g.

@deterministic;

// This process's part in xe's general admission: Lead the consensus process
// once the process runs (spv_role 0), Admit the process itself (spv_role
// 2); Off otherwise. Set once, by spv_gstart's fork, on each side.
machine SpvGp {
    Off, Lead = 1, Admit = 2;
    Off -> Lead;
    Off -> Admit;
}
var spv_gp: SpvGp;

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
// (node/val_rpc.tl spv_sink). The consensus process (spv_gp Lead, spv_role 0)
// keeps everything else as without it: its RPC store and reads, the
// hand-over connections, peers' transactions, xe's admission; it stops
// draining the rings (vr_fr_n 0), and node_intake and the drain before each
// proposal (spv_gdrain) move the ready ring into the builder's mempool
// (spv_pump, spv_gdrain), from where xe's intake pools them (src-tl/xe/xe_in.tl
// xin_mfeed). 1 when the process runs; 0 (this process admits, as without
// it) when TL_XE_GADM is not 1, the RPC store's ring is not the file's
// (TL_RPC_RING_FILE=0) or a mapping or the fork failed.
var spv_kgp: [u8; 16] = "TL_XE_GADM=";
var spv_m_gnord: [u8; 80] = "node: TL_XE_GADM=1 over a disk store needs TL_SPLITVAL=1 (its reader slot): off";
fn spv_gstart() -> u64 {
    if spv_gp != SpvGp.Off {
        return 0;
    }
    if vr_fr_n == 0 || rs_fback != 1 || imp_env(bufaddr(spv_kgp), 11, 0) != 1 {
        return 0;
    }
    // over a disk store (xe over disk3) the process reads the state as a
    // forked reader, through the v2 reader slot the store reserves only
    // with TL_SPLITVAL=1 (node/state_disk3.tl d3_rd, st_fork_rd 1); without
    // it the store halts the first read (92), so admission stays here
    if st_fetch == 1 && st_fork_rd != 1 {
        flush();
        na_eputs(bufaddr(spv_m_gnord), 80);
        na_eput(10);
        na_eflush();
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
    let pid = spv_fork(1);              // node/spv.tl: the child never returns
    if pid > 18446744073709547520 {
        return 0;
    }
    spv_pid = pid;
    let c = spv_ctlp();
    ovl_mirror2(spv_m2, SPV_M2, c + SPV_C_MW, c + SPV_C_MR);
    if spv_gp == SpvGp.Off {
        spv_gp = SpvGp.Lead;         // (the child never gets here: spv_fork)
    }
    vr_fr_n = 0;                         // the rings are the child's now
    return 1;
}

// General admission's process: on the front workers' CPUs (lib/layout.tl;
// it forked from the leader, pinned to its core), it replays the mirror
// stream and admits the workers' rings' calls, at most SPV_PUMP_US a pass;
// a stats line a second (spv_child_line). It reads no other ring and
// answers nothing else.
@state(spv_gp, SpvGp.Off)
fn spv_gchild(armed: PdArmed) -> u64 {
    spv_role = SpvRole.Mempool;
    spv_gp = SpvGp.Admit;
    st_fork_rd = wmul(st_fork_rd, 3);   // over a disk store, its reader slot's holder (node/state_disk3.tl d3_rd)
    ly_child();
    nd_prefault(spv_m2, SPV_M2, 0);
    store64(spv_ctlp() + SPV_C_PID, nd_getpid());
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_vpx = 0;
    imp_px_pool = 0;
    if_txquiet = 1;
    vg_inrun = VgInRun.On;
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
        k = wadd(k, spv_gserve());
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
                return 0;    // the parent is gone: spv_fork's px_exit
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
    if rs_have == RsHave.Empty || rpc_n_blocks == spv_gnb {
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
// of the ring or a slot that is not its number's (never: the consensus
// process writes it from its own store) is not taken: the process's copy
// is stale from then on (spv_stale, as a write set it could not apply),
// which the consensus process reports (spv_said's line).
@span(q, SPV_SB) fn spv_ghead(q: u64, pn: u64) -> u64 {
    let num = load64(q);
    let s = load64(q + 8);
    let off = load64(q + 16);
    let len = load64(q + 24);
    if pn < 40 || s >= RS_SLOTS || s != num % RS_SLOTS || off > RS_MAX || len > RS_MAX - off {
        spv_stale = SpvCopy.Stale;
        store64(spv_ctlp() + SPV_C_STALE, 1);
        return 0;
    }
    rs_num[s] = wadd(num, 1);
    rs_off[s] = off;
    rs_len[s] = len;
    rs_head = num;
    rs_have = RsHave.Stored;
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

// --- the RPC's pending reads (TL_XE_GADM=1) ----------------------------------------------
// With the process running, the RPC pool that holds the RPC's general
// transactions is the process's, not the consensus process's, which still
// answers eth_getTransactionCount at "pending" and eth_getTransactionByHash
// (node/rpc.tl, from its RPC store first). So node/rpc_pool.tl's pending
// reads there (rpool_pending_nonce, rpool_tx_by_hash, through pl_sink_nonce
// and pl_sink_tx below) ask the process over the shared words: the
// question (its kind, the account nonce, the address or hash), then its
// number at SPV_C_GQS; the process answers between its passes (spv_gserve:
// its pool's pending nonce past that account nonce, or a pooled
// transaction's raw bytes and sender in the op 6 scratch spv_ob, which
// nothing else uses with the process) and writes the number at SPV_C_GQA.
// The consensus process waits up to SPV_GQ_US for the answer, else answers
// from its own pool (counted: spv_n_gqto). An answer is the process's pool
// as of the question, which holds every transaction whose admission it
// answered before.
enum SpvGq {
    None,
    Nonce, // the pending nonce: the account nonce past the sender's pooled transactions
    Tx, // a pooled transaction by hash
}
const SPV_C_GQS = 128;        // the question's number (the consensus process's)
const SPV_C_GQA = 136;        // the number answered (the process's)
const SPV_C_GQK = 144;        // its kind (SpvGq)
const SPV_C_GQN = 152;        // the account nonce
const SPV_C_GQR = 160;        // the answer: the pending nonce, or the raw bytes' length (0: not pooled)
const SPV_C_GQX = 192;        // the address (20 bytes) or the hash (32)
const SPV_GQ_US = 250000;     // the consensus process's wait for an answer
const SPV_C_GQT = 168;        // questions not answered within SPV_GQ_US (the consensus process's count)
const SPV_GQ_RAW = 64;        // spv_ob: the sender at 0 (20 bytes), the raw bytes from here
var spv_gqn: u64;             // questions asked (the consensus process)
var spv_n_gqto: u64;          // and not answered within SPV_GQ_US
var spv_n_gans: u64;          // questions answered (the process)

// node/rpc_pool.tl's pending reads in xe's validator (under FW_XE, so the
// other builds link neither): pl_sink_nonce, address a20's pending nonce
// past account nonce n from the process's pool, PL_NONE when this process's
// pool answers (no process, or no answer in time); pl_sink_tx, 1 the pooled
// transaction with hash h32 written from the process's pool, 0 not pooled
// there, 2 when this process's pool answers.
@span(a20, 20) fn pl_sink_nonce(a20: u64, n: u64) -> Nonce {
    if spv_gp == SpvGp.Lead {
        return spv_gnonce(a20, n);
    }
    return PL_NONE;
}

@span(h32, 32) fn pl_sink_tx(h32: u64) -> u64 {
    if spv_gp == SpvGp.Lead {
        return spv_gtx(h32);
    }
    return 2;
}

// The consensus process: question k (its kind and fields written) asked,
// then its answer waited for: 1 answered, 0 not within SPV_GQ_US (or the
// process is gone).
fn spv_gask(k: SpvGq) -> u64 {
    let c = spv_ctlp();
    store64(c + SPV_C_GQK, k);
    spv_gqn = wadd(spv_gqn, 1);
    let q = spv_gqn;
    xo_fence();
    store64(c + SPV_C_GQS, q);
    let t0 = imp_now_us();
    let it = 0;
    while load64(c + SPV_C_GQA) != q fuel 18446744073709551615 {
        it = wadd(it, 1);
        if (it & 63) == 0 {
            if wsub(imp_now_us(), t0) >= SPV_GQ_US {
                spv_n_gqto = wadd(spv_n_gqto, 1);
                store64(c + SPV_C_GQT, spv_n_gqto);
                return 0;
            }
            nd_yield();
        } else {
            xo_pause();
        }
    }
    xo_fence();
    return 1;
}

// pl_sink_nonce with the process: address a20's pending
// nonce past account nonce n from the process's pool, PL_NONE when it did
// not answer (this process's pool answers then).
@span(a20, 20) fn spv_gnonce(a20: u64, n: Nonce) -> Nonce {
    let c = spv_ctlp();
    mem_copy(mem_sl(c, 4096, SPV_C_GQX, 20), a20, 20);
    store64(c + SPV_C_GQN, n);
    if spv_gask(SpvGq.Nonce) == 0 {
        return PL_NONE;
    }
    return load64(c + SPV_C_GQR);
}

// pl_sink_tx with the process: the transaction with hash
// h32 written (rj) as a pending one when the process's pool holds it: 1, 0
// when it does not; 2 when it did not answer.
@span(h32, 32) fn spv_gtx(h32: u64) -> u64 {
    let c = spv_ctlp();
    mem_copy(mem_sl(c, 4096, SPV_C_GQX, 32), h32, 32);
    if spv_gask(SpvGq.Tx) == 0 {
        return 2;
    }
    let n = load64(c + SPV_C_GQR);
    if n == 0 {
        return 0;
    }
    if n > PL_BUFCAP || n > SPV_OB - SPV_GQ_RAW || spv_ob == 0 {
        return 2;
    }
    let q = mem_sl(spv_ob, SPV_OB, 0, SPV_OB);
    mem_copy(pl_buf, mem_sl(q, SPV_OB, SPV_GQ_RAW, n), n);
    mem_copy(bufaddr(spv_gfr), q, 20);
    pl_tx_json_buf(n, h32, bufaddr(spv_gfr));
    return 1;
}
var spv_gfr: [u8; 32];

// General admission's process, between its passes: the consensus process's
// question answered from its pool (1), or 0 when none waits.
fn spv_gserve() -> u64 {
    let c = spv_ctlp();
    let q = load64(c + SPV_C_GQS);
    if q == load64(c + SPV_C_GQA) {
        return 0;
    }
    xo_fence();
    let k = load64(c + SPV_C_GQK);
    let x = mem_sl(c, 4096, SPV_C_GQX, 32);
    let r = 0;
    if k == SpvGq.Nonce {
        r = rpool_pending_nonce(x, load64(c + SPV_C_GQN));
    } else if k == SpvGq.Tx {
        // rpool_raw: 0 when not pooled, else its length (its bytes at rpool_rawp)
        let n = rpool_raw(x);
        if n > 0 && n <= SPV_OB - SPV_GQ_RAW && spv_ob != 0 {
            let i = pl_find_hash(x);
            if i < PL_N {
                let o = mem_sl(spv_ob, SPV_OB, 0, SPV_OB);
                mem_copy(mem_sl(o, SPV_OB, SPV_GQ_RAW, n), rpool_rawp, n);
                mem_copy(o, pl_fromp(i), 20);
                r = n;
            }
        }
    }
    store64(c + SPV_C_GQR, r);
    xo_fence();
    store64(c + SPV_C_GQA, q);
    spv_n_gans = wadd(spv_n_gans, 1);
    return 1;
}

// node/spv.tl spv_child_line's part: " gq <answered>/<not answered in time>".
var spv_m_gq: [u8; 8] = " gq ";
fn spv_gline() -> u64 {
    na_eputs(bufaddr(spv_m_gq), 4);
    na_enum(spv_n_gans);
    na_eput(47);
    na_enum(load64(spv_ctlp() + SPV_C_GQT));
    return 0;
}

