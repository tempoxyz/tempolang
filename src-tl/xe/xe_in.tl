// xe_in.tl: xe intake on the node, prefix xin_ (docs/engine/xe_intake.md
// section 7). In a STATE_FILES=xe validator run with TL_XE_SRC=1
// (whatever TL_SPLITVAL says; 0, the default for now, keeps today's intake
// and xe's pipeline on xe_src.tl's v0 feed), the front workers (node/rpc_fw.tl, its FW_XE
// hooks, on only in xe builds) stage each eth_sendRawTransaction request
// through xe_fe (src-tl/xe/xe_fe.tl: HTTP, JSON, hex, one RLP walk, the
// hot shape), complete a batch once per loop (xe_fe_batch: hashes,
// recovery, replay hash, seen slot) and publish each hot record with its
// raw bytes on the worker's F->A ring and arena (src-tl/xe/xe_ring.tl:
// xq_new and xq_anew, made by xin_init before the workers fork).
//
// No mempool process: xe's intake owns the mempool role, and the node's
// state is held once, by the consensus process (today's mempool process
// mirrors it, ovl_mirror, a second copy as large as the first). The
// workers fork from the consensus process (xin_start, node/spv.tl
// spv_start's FW_XE hook), which runs admission in its intake step
// (node/val_glue.tl node_intake's hook, and before each selection):
// xin_drain drains every worker's ring, admits each contiguous run with
// xe_adm_batch (src-tl/xe/xe_adm.tl, in place on the ring's records,
// raw_ref the arena offset; record and raw bytes copied into admission's
// pool slab, xe_mem's region XM_R_RECS), which writes each record's
// verdict into its flags, releases the run and its arena bytes, wakes the
// worker, and publishes the admitted refs on the ready ring. The leader
// takes them through xe_src_* (src-tl/xe/xe_src_adm.tl), reading records
// and raw bytes in the slab, and sends finalized and dropped refs back on
// the fin ring, which admission frees (xe_adm_fin). The ready and fin
// rings are the seam a separate admission process would take (both ends
// are one role today). Nothing of today's intake runs for these: no
// pl_admit, no spv ready ring, no mp_add, no recovery workers, no
// classification.
//
// The worker answers a request once the ring's tail passed its record, in
// order per connection with its other requests (node/rpc_fw.tl
// fw_answer_conn): admitted, the answer xe_fe writes ({"jsonrpc","id",
// "result"}, rpc_one's bytes); already pending (XAD_R_DUP) or the pool
// full (XAD_R_FULL), rpc_one's error ("already known" -32000, "txpool is
// full" -32003, as node/rpc_pool.tl pl_admit refuses them); any other
// refusal, the request goes on today's path from there (fw_rpc staging,
// pl_admit), so its answer is pl_admit's byte for byte, whatever it says.
// A request xe_fe does not take, or not of the hot shape, goes today's
// path at once. While admission's pool is nearly full (the count it
// publishes on the shared page) a hot request is answered "txpool is full"
// at once, with no hold. Records stay in their ring entries until
// answered: the worker reserves an entry only once its previous record was
// answered.
//
// Roles (xq_set_role): the consensus process XIN_RA (admission and the
// leader), front worker s XIN_RF + s. The head's facts the hot shape takes
// (chain id, gas constants) go from admission to the workers on a shared
// page (xin_ctl, a version word odd while written), with admission's
// pooled count at offset 40.

const XIN_N = 4096;            // ring entries per worker (XR records)
const XIN_NM = 4095;
const XIN_AB = 16777216;       // arena bytes per worker
const XIN_AM = 16777215;
const XIN_RA = 2;              // the consensus process's role (admission, the leader)
const XIN_RF = 16;             // front worker s's role: XIN_RF + s
const XIN_RAWS = 2048;         // a staged raw transaction's room (XFE_MAXRAW)
const XIN_RAWB = 524288;       // XFE_B * XIN_RAWS
const XIN_IDB = 262144;        // XIN_N * XFE_IDMAX
const XIN_ANS = 4096;          // an answer's room
const XIN_QN = 131072;         // the ready and fin rings' u32 refs (XAD_POOL)
const XIN_R_INCL = 14;         // a verdict of xe_in's: the head shows it included (pl_admit's replay error)
const XIN_FULL = 126976;       // pooled refs from which a hot request is answered "txpool is full" (XAD_POOL - XIN_N)

var xin_on: u64;               // 1: the rings exist (xin_init ran)
var xin_k: u64;                // workers with rings
var xin_q: [u64; 16];          // worker s's ring and arena ids
var xin_a: [u64; 16];
var xin_rq: u64;               // the ready ring (A->L) and the fin ring (L->A): u32 refs
var xin_fq: u64;
var xin_ctl: u64;              // 4096 shared bytes: version, chain, gtx, gzero, gfloor, pooled
var xin_role: u64;             // this process: 0 none, 1 admission and the leader, 2 a worker
var xin_said: u64;             // the stats line's next time (ms)
// a worker's own
var xin_s: u64;                // its slot
var xin_next: u64;             // the ring position the next staged record takes
var xin_free: u64;             // positions below are answered (their entries reusable)
var xin_ab: [u8; 4096];        // per position: answered (or gone today's path)
var xin_idn: [u64; 4096];      // per position: the request id's length
var xin_hc: [u64; 4096];       // staged requests in staging order: connection, position
var xin_hp: [u64; 4096];
var xin_hh: u64;
@capacity(XIN_N, full) var xin_hn: u64;
var xin_cv: u64;               // the facts' version this worker took
var xin_raw0: u64;             // XIN_RAWB: staged raw bytes (nd_mmap)
var xin_id0: u64;              // XIN_IDB: ids per position
var xin_ans0: u64;             // XIN_ANS: an answer
var xin_n_st: u64;             // counters: staged, published, admitted answers, refusals, to today's path
var xin_n_pub: u64;
var xin_n_ok: u64;
var xin_n_ref: u64;
var xin_n_old: u64;
var xin_n_full: u64;
// admission's own (the mempool process)
var xin_n_in: u64;             // records drained, admitted, refs published to the leader, freed by it
var xin_n_adm: u64;
var xin_n_rdy: u64;
var xin_n_fin: u64;
var xin_n_mp: u64;             // general records from the mempool, over XAD_RAWC bytes, footprints kept
var xin_n_big: u64;
var xin_n_fp: u64;
var xin_mq: u64;               // the mempool ring position fed up to (xin_mfeed)
var xin_fb: [u8; 1024];        // a pass's pooled refs (u32 each), for xe_adm_fps
var xin_mrec: [u8; 256];       // the record xin_mfeed builds (XR_SZ)
var xin_now0: u64;
var xin_k_src: [u8; 16] = "TL_XE_SRC=";
var xin_k_acc: [u8; 16] = "TL_XE_ACCTS=";
var xin_f0: u64;               // this process's page faults when its role started (xo_faults)
var xin_fs: u64;               // admission's faults at the last stats line
var xin_fx: u64;               // faults inside xe's own calls (a worker's flushes; admission's drains)
var xin_fxs: u64;              // admission's xin_fx at the last stats line
const XIN_C_FLT = 1024;        // control page: worker s's page faults since its role started @1024 + 64 s, inside its flushes @+8

// Admission's and the leader's tables (xe_adm.tl, xe_src_adm.tl: ~37 MiB
// of private globals; the pending and debit tables are touched at random,
// so all of them end up resident anyway): every page written once now (each
// element rewritten with its own value (xor a run-time 0), one per 4 KiB, then the last), so
// their first touches happen here and not in admission's loop. xin_z is
// 0 at run time, a value the compiler cannot fold, so the stores stay.
var xin_z: u64;
var xin_popd: u64;             // 1 once xin_pop_tables ran (the first drain)
@insns(68724)
fn xin_pop_tables() -> u64 {
    let i = 0;
    while i < 1048576 fuel 1048576 {
        xad_pt[i] = xad_pt[i] ^ xin_z;
        i = i + 512;
    }
    xad_pt[1048575] = xad_pt[1048575] ^ xin_z;
    i = 0;
    while i < 2097152 fuel 2097152 {
        xad_dt[i] = xad_dt[i] ^ xin_z;
        i = i + 512;
    }
    xad_dt[2097151] = xad_dt[2097151] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_fs[i] = xad_fs[i] ^ xin_z;
        i = i + 512;
    }
    xad_fs[131071] = xad_fs[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_live[i] = xad_live[i] ^ xin_z;
        i = i + 512;
    }
    xad_live[131071] = xad_live[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_nlo[i] = xad_nlo[i] ^ xin_z;
        i = i + 512;
    }
    xad_nlo[131071] = xad_nlo[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_nhi[i] = xad_nhi[i] ^ xin_z;
        i = i + 512;
    }
    xad_nhi[131071] = xad_nhi[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_rdq[i] = xad_rdq[i] ^ xin_z;
        i = i + 512;
    }
    xad_rdq[131071] = xad_rdq[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_lq[i] = xad_lq[i] ^ xin_z;
        i = i + 512;
    }
    xad_lq[131071] = xad_lq[131071] ^ xin_z;
    i = 0;
    while i < 16384 fuel 16384 {
        xad_fps[i] = xad_fps[i] ^ xin_z;
        i = i + 512;
    }
    xad_fps[16383] = xad_fps[16383] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xad_fpr[i] = xad_fpr[i] ^ xin_z;
        i = i + 512;
    }
    xad_fpr[131071] = xad_fpr[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xsa_q[i] = xsa_q[i] ^ xin_z;
        i = i + 512;
    }
    xsa_q[131071] = xsa_q[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xsa_pr[i] = xsa_pr[i] ^ xin_z;
        i = i + 512;
    }
    xsa_pr[131071] = xsa_pr[131071] ^ xin_z;
    i = 0;
    while i < 131072 fuel 131072 {
        xsa_st[i] = xsa_st[i] ^ (xin_z & 255);
        i = i + 4096;
    }
    xsa_st[131071] = xsa_st[131071] ^ (xin_z & 255);
    i = 0;
    while i < 131072 fuel 131072 {
        xsa_try[i] = xsa_try[i] ^ (xin_z & 255);
        i = i + 4096;
    }
    xsa_try[131071] = xsa_try[131071] ^ (xin_z & 255);
    return 0;
}

// Admission's account cap: TL_XE_ACCTS rounded up to a power of two, at
// least 1,024 and at most half of XAI_CAPMAX; unset: 131,072. The account
// index (xe_aix.tl) gets twice as many cells.
fn xin_acap() -> u64 {
    let want = imp_env(bufaddr(xin_k_acc), 12, 0);
    if want == 0 {
        return 131072;
    }
    let a = 1024;
    let k = 0;
    while k < 16 fuel 16 {
        if a < want && a < XAI_CAPMAX / 2 {
            a = a * 2;
        }
        k = k + 1;
    }
    return a;
}
var xin_m_known: [u8; 16] = "already known";
var xin_m_full: [u8; 16] = "txpool is full";
var xin_m_incl: [u8; 48] = "expiring nonce transaction already included";

// ---- setup ---------------------------------------------------------------

// The consensus process, before the front workers fork (xin_start),
// with k front workers to come: xe's allocator (the account index, admission's pool, the workers' xe_fe
// staging) and one ring and arena per worker. 1 when on.
fn xin_init(k: u64) -> u64 {
    if xin_on != 0 || k == 0 {
        return 0;
    }
    let n = k;
    if n > 16 {
        n = 16;
    }
    // xe's key table too (xe_st.tl): this process owns it (xs_open; the
    // workers forked later hold no owner handle), the leader interning the
    // general tier's footprints (xe_fp.tl)
    let acap = xin_acap();
    if xai_plan(2 * acap) != 0 || xe_adm_plan() != 0 || xe_fe_plan(n) != 0 || xs_plan(XFP_KCAP, XFP_WCAP) != 0 || xm_open(XO_POP) != 0 || xai_init(acap, wadd(imp_now_us(), 7)) != 0 {
        return 0;
    }
    xs_open(XFP_KCAP, XFP_WCAP);
    xin_ctl = nd_mmap_shared(4096);
    // nobody sleeps on these two (each side polls them in its loop): no
    // fence in their publish or release, so the leader's calls stay
    // allocation-free (xo_fence's first use maps its page)
    xin_rq = xq_new(XIN_QN, 4, XIN_RA, XIN_RA, XQ_O_NOFENCE);
    xin_fq = xq_new(XIN_QN, 4, XIN_RA, XIN_RA, XQ_O_NOFENCE);
    if xin_rq == XQ_NONE || xin_fq == XQ_NONE {
        return 0;
    }
    let s = 0;
    while s < n && s < 16 fuel 16 {
        let q = xq_new(XIN_N, XR_SZ, XIN_RF + s, XIN_RA, 0);
        let a = xq_anew(XIN_AB, XIN_RF + s, XIN_RA, 0);
        if q == XQ_NONE || a == XQ_NONE {
            return 0;
        }
        xin_q[s] = q;
        xin_a[s] = a;
        s = s + 1;
    }
    xin_k = n;
    xin_on = 1;
    return 1;
}

// node/spv.tl spv_start (and xin_listen): 1 when xe's
// intake takes this validator's transactions: TL_XE_SRC=1 and the RPC on,
// no mempool process yet (TL_XE_SRC=0, the default for now: today's intake,
// and xe's pipeline on xe_src.tl's v0 feed).
fn xin_want() -> u64 {
    if vr_on == 1 && spv_role == 0 && imp_env(bufaddr(xin_k_src), 10, 0) == 1 {
        return 1;
    }
    return 0;
}

// node/val_glue.tl's hook where the front workers would start (node/
// val_rpc.tl vr_listen's 1 << 33): with xe's intake, only their count, for
// xin_start to fork them after xe's rings; else vr_listen's as without it.
fn xin_listen() -> u64 {
    if xin_want() == 1 {
        vr_fr_k = imp_env(bufaddr(vr_k_rpcw), 8, wadd(VR_FR_K, wmul(VR_FR_KD - VR_FR_K, st_fetch)));  // st_fetch: 0 or 1
        vr_fr_pend = 0;
        return 0;
    }
    return vr_listen(1 << 33);
}

// node/spv.tl spv_start for xe's intake, whatever TL_SPLITVAL says: no
// mempool process (nothing mirrors the state); xe's rings (xin_init), then
// the front workers forked from this process, then its role (admission
// and the leader, xin_role_a). 0: no mempool process runs.
fn xin_start() -> u64 {
    xin_init(vr_fr_k);
    flush();
    na_eflush();
    if vr_fr_n == 0 {
        // they read no state: forked without it (node/val_harness.tl)
        vh_fork_idle(1);
        vr_fr_n = rfr_start(vr_fr_k);
        vh_fork_idle(0);
    }
    xin_role_a();
    return 0;
}

@insns(23)
@span(return, 4096) fn xin_ctlp() -> u64 {
    if xin_ctl == 0 {
        rt_fatal(97);
    }
    return mem_sl(xin_ctl, 4096, 0, 4096);
}

// The consensus process, once its front workers forked: its role,
// admission's pool.
fn xin_role_a() -> u64 {
    if xin_on != 1 || xin_role != 0 {
        return 0;
    }
    xq_set_role(XIN_RA);
    xe_adm_open();
    xin_role = 1;
    xin_f0 = xo_faults();
    xin_fs = xin_f0;
    return 0;
}

// The leader's: 1 when admission feeds xe's pipeline (xe_src_adm.tl).
@insns(13)
@total fn xin_src_on() -> u64 {
    if xin_role == 1 {
        return 1;
    }
    return 0;
}

// The leader's: the ready ring's id, the fin ring's.
@insns(10)
@total fn xin_rqid() -> u64 {
    return xin_rq;
}

@insns(10)
@total fn xin_fqid() -> u64 {
    return xin_fq;
}

// Admission's pooled count as it last published it.
@insns(29)
fn xin_pooled() -> u64 {
    if xin_on != 1 {
        return 0;
    }
    return load64(xin_ctlp() + 40);
}

// Front worker s after its clone (node/rpc_fw.tl fw_child): its role, its
// xe_fe staging and buffers.
fn xin_role_f(s: u64) -> u64 {
    if xin_on != 1 || xin_role != 0 || s >= xin_k || s >= 16 {
        return 0;
    }
    xq_set_role(XIN_RF + s);
    if xe_fe_init_xm(s) != 0 {
        xe_fe_init();
    }
    // a forked worker has none of the plan's page tables (xe_mem.tl
    // xm_attach): its staging's, then its own buffers, prefaulted, so its
    // loop takes no page fault (counted below, xin_fw_flush)
    xm_attach(1 << XM_R_FE);
    xin_raw0 = xo_map(XIN_RAWB, XO_PRIV | XO_POP);
    xin_id0 = xo_map(XIN_IDB, XO_PRIV | XO_POP);
    xin_ans0 = xo_map(XIN_ANS, XO_PRIV | XO_POP);
    xin_s = s;
    xin_role = 2;
    xin_f0 = xo_faults();
    return 0;
}

@insns(23)
@span(return, XIN_RAWB) fn xin_rawm() -> u64 {
    if xin_raw0 == 0 {
        rt_fatal(97);
    }
    return mem_sl(xin_raw0, XIN_RAWB, 0, XIN_RAWB);
}

@insns(33)
@span(return, XFE_IDMAX) fn xin_idp(pos: u64) -> u64 {
    if xin_id0 == 0 {
        rt_fatal(97);
    }
    return mem_sl(xin_id0, XIN_IDB, (pos & XIN_NM) * XFE_IDMAX, XFE_IDMAX);
}

@insns(23)
@span(return, XIN_ANS) fn xin_ansm() -> u64 {
    if xin_ans0 == 0 {
        rt_fatal(97);
    }
    return mem_sl(xin_ans0, XIN_ANS, 0, XIN_ANS);
}

// ---- the head's facts (admission writes, the workers read) ----

// Admission: the chain id and gas constants of its head env.
@insns(104)
fn xin_pub_facts() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    let c = xin_ctlp();
    let chain = load64(imp_env_m() + BE_CHAIN_ID);
    let gtx = gp(GP_TX);
    let gz = gp(GP_TX_DATA_ZERO);
    let gf = gp(GP_TX_FLOOR_PER_TOKEN);
    // nothing until the head's gas table is set as well as its chain id: a
    // worker stages with these, and a record staged with a zero base gas
    // carries only the expiring nonce's part of its intrinsic gas, which
    // TL_XE=3's kernel trusts and charges (the block's gas sum then differs
    // from an import's: E_GAS_SUM). Until then every request takes today's
    // path (xe_fe without the chain id takes none).
    if chain == 0 || gtx == 0 || gz == 0 || (load64(c + 8) == chain && load64(c + 16) == gtx && load64(c + 24) == gz && load64(c + 32) == gf) {
        return 0;
    }
    let v = load64(c);
    store64(c, wadd(v, 1) | 1);
    store64(c + 8, chain);
    store64(c + 16, gtx);
    store64(c + 24, gz);
    store64(c + 32, gf);
    store64(c, wadd(v | 1, 1));
    return 0;
}

// A worker: the facts into xe_fe when they changed.
@insns(68)
fn xin_take_facts() -> u64 {
    let c = xin_ctlp();
    let v = load64(c);
    if v == xin_cv || (v & 1) == 1 {
        return 0;
    }
    let chain = load64(c + 8);
    let gtx = load64(c + 16);
    let gz = load64(c + 24);
    let gf = load64(c + 32);
    if load64(c) != v {
        return 0;
    }
    xe_fe_cfg(chain, gtx, gz, gf, HD_EXP_GAS);
    xin_cv = v;
    return 0;
}

// ---- a front worker -----------------------------------------------------------

// Connection c's request at b[pos..he + clen) (its head ends at he, its
// body clen bytes), an eth_send... call: staged through xe_fe when it is
// one record of the hot shape (queued on c as an xe request: 1), else 0
// (today's path takes it); 3 when the ring has no room (wait).
@must fn xin_fw_try(c: u64, b: u64, pos: u64, he: u64, clen: u64) -> u64 {
    if xin_role != 2 || xin_s >= 16 {
        return 0;
    }
    xin_take_facts();
    if wsub(xin_next, xin_free) >= XIN_N || xin_hn == XIN_N {
        return 3;
    }
    if he < pos || he > FW_IB || clen > FW_IB - he || fw_keep(b, pos, he) == 0 {
        return 0;                    // (a request that closes its connection: today's path)
    }
    let hl = he - pos;
    let n = hl + clen;
    if xe_fe_count() >= XFE_B {
        xin_fw_flush();
    }
    let i = xe_fe_count();
    if i >= XFE_B {
        return 0;
    }
    let st = xe_fe_stage(mem_sl(fw_ibuf(c), FW_IB, pos, n), n, mem_sl(xin_rawm(), XIN_RAWB, i * XIN_RAWS, XIN_RAWS), XIN_RAWS);
    if st != XFE_OK {
        return 0;
    }
    let x = xe_fe_rec(i);
    if xe_fe_used() != n || (xr_flags(x) & XR_F_HOT) == 0 {
        xe_fe_drop_last();
        return 0;
    }
    let qn = fw_cg(c, FC_QN);
    if qn >= FW_PQ {
        xe_fe_drop_last();
        return 0;
    }
    let p = xin_next;
    let idn = xe_fe_idn(i);
    if idn > XFE_IDMAX {
        xe_fe_drop_last();
        return 0;
    }
    if load64(xin_ctlp() + 40) >= XIN_FULL {
        // admission's pool nearly full: "txpool is full" at once, no hold
        hd_copy(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), mem_sl(xe_fe_idp(i), XFE_IDMAX, 0, idn), idn);
        xe_fe_drop_last();
        xin_n_full = wadd(xin_n_full, 1);
        xin_rj_err(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), idn, XAD_R_FULL);
        if fw_immediate(c, 1) != 0 {
            return 1;
        }
        fw_cs(c, FC_POS, he + clen);
        return 1;
    }
    hd_copy(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), mem_sl(xe_fe_idp(i), XFE_IDMAX, 0, idn), idn);
    xin_idn[p & XIN_NM] = idn;
    xin_ab[p & XIN_NM] = 0;
    fw_qs(c, qn, 0, 1 | 2 | 8);
    fw_qs(c, qn, 1, he | (clen << 32));
    fw_qs(c, qn, 2, p);
    fw_qs(c, qn, 3, 0);
    fw_cs(c, FC_QN, qn + 1);
    let hi = wadd(xin_hh, xin_hn) & XIN_NM;
    xin_hc[hi] = c;
    xin_hp[hi] = p;
    xin_hn = xin_hn + 1;
    xin_next = wadd(p, 1);
    xin_n_st = wadd(xin_n_st, 1);
    fw_cs(c, FC_POS, he + clen);
    return 1;
}

// The staged batch completed (xe_fe_batch) and published on the ring: each
// record copied into its entry, its raw bytes into the arena (raw_ref the
// arena offset, pos the bytes' end, for the release).
fn xin_fw_flush() -> u64 {
    let n = xe_fe_count();
    if xin_role != 2 || n == 0 || xin_s >= 16 {
        return 0;
    }
    let f0 = xo_faults();
    xe_fe_batch();
    let p = xq_prod(xin_q[xin_s], 1);
    let pa = xq_prod(xin_a[xin_s], 2);
    let f = xq_reserve(p, n);
    if f == 0 {
        xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
        return 0;                    // no room: published next loop (xin_fw_try keeps the ring's room)
    }
    let m = xq_free_n(f);
    let i = 0;
    while i < m && i < n && i < XFE_B fuel XFE_B {
        let d = xq_slot(p, f, i, XR_SZ);
        xe_fe_copy(i, d);
        let len = xr_raw_len(d);      // at most XIN_RAWS (XFE_MAXRAW), xe_fe's cap
        let off = XQ_NONE;
        if len > 0 && len <= XIN_RAWS {
            off = xq_aput(pa, len);
        }
        if off != XQ_NONE && len <= XIN_RAWS {
            xq_acopy(pa, off, mem_sl(xin_rawm(), XIN_RAWB, i * XIN_RAWS, len), len);
            store64(d + XR_RAW, off & XIN_AM);
            store64(d + XR_POS, wadd(off, len));
        } else {
            store64(d + XR_RAW, XIN_AB);    // past the arena: admission refuses it (today's path)
            store64(d + XR_POS, 0);
        }
        i = i + 1;
    }
    xq_pub(p, f, m);
    xin_n_pub = wadd(xin_n_pub, m);
    xe_fe_reset();
    // this worker's page faults since its role started, for admission's
    // stats line (one writer per line of the control page)
    let f1 = xo_faults();
    xin_fx = wadd(xin_fx, wsub(f1, f0));
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15), 8), wsub(f1, xin_f0));
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 8, 8), xin_fx);
    return m;
}

// The ring entry of position p, its record.
@insns(67)
@span(return, XR_SZ) fn xin_ent(p: u64) -> u64 {
    return xq_ent(xin_q[xin_s & 15], p, XR_SZ);
}

// 1 when position p's record was decided (the ring's tail passed it).
@insns(42)
fn xin_decided(p: u64) -> u64 {
    if wsub(wsub(load64(xq_word(xin_q[xin_s & 15], XQ_TAIL)), p), 1) < XIN_N {
        return 1;
    }
    return 0;
}

// node/rpc_fw.tl fw_answer_conn: 1 when connection c's first pending
// request can be answered now (not an xe request, or a decided one whose
// answer xin_fw_answer writes), 0 when it waits; a refusal other than
// already known or a full pool sends the request on today's path here
// (staged into the worker's ring as fw_parse stages it), and it waits for
// that answer.
fn xin_fw_ready(c: u64) -> u64 {
    let w0 = fw_qg(c, 0, 0);
    if (w0 & 8) == 0 {
        return 1;
    }
    let p = fw_qg(c, 0, 2);
    if xin_decided(p) == 0 {
        return 0;
    }
    let x = xin_ent(p);
    let fl = xr_flags(x);
    let code = (fl >> 8) & 255;
    if (fl & XR_F_ADMIT) != 0 || code == XAD_R_DUP || code == XAD_R_FULL || code == XIN_R_INCL {
        return 1;
    }
    // today's path from here
    let w1 = fw_qg(c, 0, 1);
    let bo = w1 & 4294967295;
    let bn = w1 >> 32;
    let room = wsub(wadd(fw_cons, RFR_N), fw_cur);
    if bo > FW_IB || bn > FW_IB - bo || fw_dwait == 1 || room == 0 || room > RFR_N || fw_hn >= RFR_N {
        return 0;
    }
    let base = fw_cur;
    let ns = fw_rpc(1, base, room, mem_sl(fw_ibuf(c), FW_IB, bo, bn), bn);
    rfr_shed = 0;
    if rfr_main == 1 || rfr_again == 1 || ns > room {
        fw_flush();
        return 0;
    }
    xin_ab[p & XIN_NM] = 1;
    xin_n_old = wadd(xin_n_old, 1);
    if ns == 0 {
        // answered at once (rj holds it): kept as a stashed answer
        return xin_stash(c);
    }
    let fl2 = 1 | 2;
    if rfr_ci == ns {
        fl2 = fl2 | 4;
    }
    fw_qs(c, 0, 0, fl2 | (ns << 8));
    fw_qs(c, 0, 2, base);
    fw_cur = wadd(base, ns);
    if fw_hn < RFR_N {
        let hi = wadd(fw_hh, fw_hn) & 4095;
        fw_hc[hi] = c;
        fw_he[hi] = fw_cur;
        fw_hn = fw_hn + 1;
    }
    return 0;
}

// rj's answer kept as connection c's first request's stashed answer (as
// node/rpc_fw.tl fw_immediate stashes one): 1, or 0 when it closed c.
fn xin_stash(c: u64) -> u64 {
    let bn = rj_n;
    if fw_sblive == 0 {
        fw_sbn = 0;
    }
    let o = fw_sbn;
    let h = fw_head(1, bn);
    if bn > RJ_CAP || h == 0 || h > 256 || o > FW_SB {
        fw_close(c);
        return 0;
    }
    let room = FW_SB - o;
    if bn > room || h > room - bn {
        fw_close(c);
        return 0;
    }
    let sb = fw_sbuf();
    mem_copy(mem_sl(sb, FW_SB, o, h), bufaddr(fw_hd), h);
    mem_copy(mem_sl(sb, FW_SB, o + h, bn), mem_sl(rj_mem(), RJ_CAP, 0, bn), bn);
    fw_sbn = o + h + bn;
    fw_sblive = wadd(fw_sblive, 1);
    fw_qs(c, 0, 0, 2);
    fw_qs(c, 0, 3, o | ((h + bn) << 32));
    return 1;
}

// node/rpc_fw.tl fw_answer_head: connection c's first pending request, an
// xe request xin_fw_ready found decided, answered.
fn xin_fw_answer(c: u64) -> u64 {
    let p = fw_qg(c, 0, 2);
    let x = xin_ent(p);
    let fl = xr_flags(x);
    let idn = xin_idn[p & XIN_NM];
    xin_ab[p & XIN_NM] = 1;
    if idn > XFE_IDMAX {
        fw_close(c);
        return 1;
    }
    let id = mem_sl(xin_idp(p), XFE_IDMAX, 0, idn);
    if (fl & XR_F_ADMIT) != 0 {
        xin_n_ok = wadd(xin_n_ok, 1);
        let a = xin_ansm();
        let n = xe_fe_ans(mem_sl(x, XR_SZ, XR_HASH, 32), id, idn, a, XIN_ANS);
        if n == 0 || n > XIN_ANS {
            fw_close(c);
            return 1;
        }
        return fw_put(c, mem_sl(a, XIN_ANS, 0, n), n);
    }
    xin_n_ref = wadd(xin_n_ref, 1);
    xin_rj_err(id, idn, (fl >> 8) & 255);
    return fw_put_rj(c, 1);
}

// rpc_one's error answer for request id[0..idn) into rj: "txpool is full"
// (-32003) for XAD_R_FULL, else "already known" (-32000).
@span(id, idn) fn xin_rj_err(id: u64, idn: u64, code: u64) -> u64 {
    rj_init();
    rj_obj();
    rj_key(rk_jsonrpc); rj_strz(rk_v20);
    rj_key(rk_id); rj_json(id, idn);
    rj_key(rk_error);
    rj_obj();
    rj_key(rk_code);
    rj_pre();
    rj_b('-');
    rj_afterkey = 1;
    if code == XAD_R_FULL {
        rj_num(32003);
        rj_key(rk_message); rj_str(bufaddr(xin_m_full), 14);
    } else if code == XIN_R_INCL {
        rj_num(32000);
        rj_key(rk_message); rj_str(bufaddr(xin_m_incl), 43);
    } else {
        rj_num(32000);
        rj_key(rk_message); rj_str(bufaddr(xin_m_known), 13);
    }
    rj_end_obj();
    rj_end_obj();
    return 0;
}

// After node/rpc_fw.tl fw_loop's answers: every connection whose xe
// request the ring's tail passed, answered in order (fw_answer_conn), and
// the answered positions freed for reuse.
fn xin_fw_answers(d: u64) -> u64 {
    if xin_role != 2 {
        return 0;
    }
    let k = 0;
    while xin_hn > 0 && k < XIN_N fuel XIN_N {
        let hi = xin_hh & XIN_NM;
        let p = xin_hp[hi];
        if xin_decided(p) == 0 {
            break;
        }
        fw_answer_conn(xin_hc[hi], d);
        if xin_ab[p & XIN_NM] == 0 && fw_cg(xin_hc[hi], FC_FD) != 0 {
            break;
        }
        xin_hh = wadd(xin_hh, 1);
        if xin_hn > 0 {
            xin_hn = xin_hn - 1;
        }
        k = k + 1;
    }
    k = 0;
    while xin_free != xin_next && k < XIN_N fuel XIN_N {
        let i = xin_free & XIN_NM;
        if xin_ab[i] == 0 || xin_decided(xin_free) == 0 {
            break;
        }
        xin_ab[i] = 0;
        xin_free = wadd(xin_free, 1);
        k = k + 1;
    }
    return 0;
}

// node/rpc_fw.tl fw_close: connection c's xe requests will never be
// answered; their entries are free once decided.
@insns(2210)
fn xin_fw_closed(c: u64) -> u64 {
    if xin_role != 2 {
        return 0;
    }
    let qn = fw_cg(c, FC_QN);
    let j = 0;
    while j < qn && j < FW_PQ fuel FW_PQ {
        if (fw_qg(c, j, 0) & 8) != 0 {
            xin_ab[fw_qg(c, j, 2) & XIN_NM] = 1;
        }
        j = j + 1;
    }
    return 0;
}

// 1 when this worker's oldest unanswered record was decided (fw_loop
// then does not sleep).
@insns(55)
fn xin_fw_due() -> u64 {
    if xin_role == 2 && xin_hn > 0 && xin_decided(xin_hp[xin_hh & XIN_NM]) == 1 {
        return 1;
    }
    return 0;
}

// 1 while this worker has records not answered (fw_loop's short wait).
@insns(19)
@total fn xin_busy() -> u64 {
    if xin_role == 2 && (xin_next != xin_free || xe_fe_count() != 0) {
        return 1;
    }
    return 0;
}

// ---- admission (the consensus process) ---------------------------------------

// node/val_glue.tl node_intake's hook: the leader's freed refs back in the
// pool, every worker's published records admitted (xe_adm_one each, in
// place) and released, the admitted refs published to the leader and
// moved onto its queue (xe_src_adm.tl xsa_pump): how many records.
fn xin_drain() -> u64 {
    if xin_role != 1 {
        return 0;
    }
    if xin_popd == 0 {
        // once, at the first drain: the validator forks its recovery and
        // block-sender workers after spv_start (node/val_glue.tl), and each
        // fork leaves this process's private pages copy-on-write, so pages
        // written before them fault again at their next write here
        xin_popd = 1;
        xin_pop_tables();
        if xo_stack(XO_STKF) != 0 {
            return 0;
        }
        xin_f0 = xo_faults();
        xin_fs = xin_f0;
    }
    let f0 = xo_faults();
    xin_pub_facts();
    xin_fins();
    let gl = 0;
    if imp_env != 0 {
        gl = load64(imp_env_m() + BE_GAS_LIMIT);
    }
    if gl == 0 {
        gl = 18446744073709551615;
    }
    // the head's timestamp (s), as pl_admit's window and expiry checks
    let ts = 0;
    if imp_env != 0 {
        ts = load64(imp_env_m() + BE_TIMESTAMP);
    }
    xe_adm_head(ts, 0, gl);
    let total = 0;
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        total = wadd(total, xin_drain1(s));
        s = s + 1;
    }
    // the mempool's new entries, 255 a batch, up to 16 batches a step
    let m = 0;
    while m < 16 fuel 16 {
        let k = xin_mfeed();
        total = wadd(total, k);
        if k < 255 {
            break;
        }
        m = m + 1;
    }
    xin_ready();
    xsa_pump();
    store64(xin_ctlp() + 40, xe_adm_pooled());
    xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
    let now = imp_now_ms();
    if now >= xin_said {
        xin_said = wadd(now, 1000);
        xin_stats();
    }
    return total;
}

// The fin ring's refs (finalized or dropped by the leader) freed.
fn xin_fins() -> u64 {
    let c = xq_cons(xin_fq, 5);
    let f = xq_peek(c, XIN_QN);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let j = 0;
    while j < n && j < XIN_QN fuel XIN_QN {
        xin_n_fin = wadd(xin_n_fin, xe_adm_fin(xq_at(c, f, j, 4), 1));
        j = j + 1;
    }
    xq_rel(c, f, n);
    return n;
}

// Admission's ready queue onto the ready ring (in arrival order).
fn xin_ready() -> u64 {
    let have = wadd(wsub(xad_rt, xad_rh), wsub(xad_lt, xad_lh));
    if have == 0 {
        return 0;
    }
    let p = xq_prod(xin_rq, 6);
    let f = xq_reserve(p, have);
    if f == 0 {
        return 0;
    }
    let n = xq_free_n(f);
    let j = 0;
    while j < XIN_QN && j < n fuel XIN_QN {
        if xe_adm_pop(xq_slot(p, f, j, 4), 1) != 1 {
            break;
        }
        j = j + 1;
    }
    xq_pub(p, f, j);
    xin_n_rdy = wadd(xin_n_rdy, j);
    return j;
}

// Worker s's ring: up to 255 records admitted in place (xe_adm_one, as
// xe_adm_batch does each) and released, and their arena bytes.
fn xin_drain1(s: u64) -> u64 {
    if s >= 16 {
        return 0;
    }
    let c = xq_cons(xin_q[s], 3);
    let f = xq_peek(c, 255);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let raw = xq_ar(xin_a[s], 0, XIN_AB);
    // the run's state keys read ahead in one batch (xe_seam_node.tl
    // xe_adm_pf; a no-op on the in-memory state)
    if xn_pf_on() != 0 {
        let p = 0;
        while p < n && p < 255 fuel 255 {
            xe_adm_pf(xq_at(c, f, p, XR_SZ));
            p = p + 1;
        }
        xn_pf_flush();
    }
    let j = 0;
    let end = 0;
    let k = 0;
    while j < n && j < 255 fuel 255 {
        let r = xq_at(c, f, j, XR_SZ);
        let ref = XAD_NONE;
        if mp_find(r + XR_HASH) != MP_NONE {
            // already pending as a general record (today's path took it,
            // xin_mfeed pools it: no pending cell of admission's), as
            // pl_admit's "already known"
            xad_refuse(r, XAD_R_DUP);
        } else {
            ref = xe_adm_one(r, raw, XIN_AB);
        }
        if ref == XAD_NONE {
            xin_dup(r);
        }
        if ref != XAD_NONE {
            xin_n_adm = wadd(xin_n_adm, 1);
            if k < 255 {
                xe_st32(mem_sl(bufaddr(xin_fb), 1024, k * 4, 4), ref);
                k = k + 1;
            }
        }
        if load64(r + XR_POS) != 0 {
            end = load64(r + XR_POS);
        }
        j = j + 1;
    }
    xin_n_in = wadd(xin_n_in, n);
    xq_rel(c, f, n);
    xin_fps(k);
    if end != 0 {
        xq_arel(xq_cons(xin_a[s], 4), end);
    }
    // the worker shares this process's file table (node/rpc_workers.tl's
    // clone): its eventfd written once a run, when it sleeps with records out
    rfr_wake(s);
    return n;
}


// A record admission refused as already pending (XAD_R_DUP) answers as
// pl_admit would: its pl_validate (the expiring nonce's window, expiry and
// replay against the committed state) runs before its "already known". So
// one whose valid_before passed or lies past the window, or that the head
// already shows included (seen), goes on today's path instead (its error
// is pl_admit's: "expiring nonce transaction already included", ...).
// A transaction the head shows included (seen), in its window, is answered
// at once with pl_admit's replay error (XIN_R_INCL: "expiring nonce
// transaction already included"), as pl_fail_expiring words it.
@span(r, XR_SZ) fn xin_dup(r: u64) -> u64 {
    let code = (xr_flags(r) >> 8) & 255;
    let now = xad_now;
    let vb = load64(r + XR_VB);
    if code == XAD_R_SEEN {
        xad_refuse(r, XIN_R_INCL);   // in its window: xe_adm_one checked that first
        return 0;
    }
    if code != XAD_R_DUP {
        return 0;
    }
    if vb <= now || vb - now > XAD_EXPIRY {
        xad_refuse(r, XAD_R_SEEN);   // today's path: pl_admit's expiry errors
    } else if xe_adm_seen(r + XR_SEEN) > now {
        xad_refuse(r, XIN_R_INCL);
    }
    return 0;
}

// The footprints (xe_adm.tl xe_adm_fps) of the k refs a pass just pooled,
// at xin_fb: the general-tier ones get theirs (hot ones keep none).
fn xin_fps(k: u64) -> u64 {
    if k == 0 || k > 255 {
        return 0;
    }
    xin_n_fp = wadd(xin_n_fp, xe_adm_fps(bufaddr(xin_fb), k, xm_at(XM_R_FP, XFP_REGB)));
    return 0;
}

// The general tier: what reached the consensus process's mempool another
// way (today's RPC path for shapes xe_fe does not take and for refusals it
// gives to pl_admit, peers' gossip, the node input's M file), each new
// entry pooled as a general record (xe_adm_put: pl_admit checked it), from
// a cursor over the mempool's ring positions, as xe_src.tl's v0 feed reads
// them: its hash (mp_add's), its sender when the node has it already
// (xsv_v0_sender), its gas limit (one RLP walk), its bytes. Up to 255 a
// pass; a transaction over XAD_RAWC bytes is left to the mempool (counted:
// not proposed), and a full pool leaves the rest for a later pass. The
// entry stays in the mempool, which the finalization of the block that
// includes it empties by the hashes the seal kept (xe_pipe.tl
// xe_seal_keep); a dropped one is taken out of it (xe_src_adm.tl
// xsa_unpool). The entries pooled.
fn xin_mfeed() -> u64 {
    let q = xin_mq;
    if q < mp_head {
        q = mp_head;
    }
    let k = 0;
    let c = 0;
    while c < 4096 && k < 255 && q < mp_tail fuel 4096 {
        c = c + 1;
        let s = mp_slot(q);
        if mp_st[s] != MP_FREE {
            let n = mp_len[s & (MP_N - 1)];
            if n == 0 || n > XAD_RAWC {
                xin_n_big = wadd(xin_n_big, 1);
            } else {
                let x = bufaddr(xin_mrec);
                let i = 0;
                while i < 32 fuel 32 {
                    store64(x + i * 8, 0);
                    i = i + 1;
                }
                let raw = mp_raw_of(s, n);
                let h = mp_hash_of(s);
                mem_copy(x + XR_HASH, h, 32);
                xr_set_len(x, n, 0);
                store64(x + XR_GAS, xsv_v0_gas(raw, n));
                store64(x + XR_POS, q);
                let fl = 0;
                if xsv_v0_sender(h, x, s & (MP_N - 1)) == 1 {
                    fl = XR_F_SENDER;
                }
                xr_set_colf(x, XR_NOCOL, XR_NOCOL, fl);
                xr_set_idx(x, XR_NOIDX, XR_NOIDX);
                let ref = xe_adm_put(x, raw, n);
                if ref == XAD_NONE {
                    break;                   // the pool is full: from q next pass
                }
                xsa_note(ref, q);
                xe_st32(mem_sl(bufaddr(xin_fb), 1024, k * 4, 4), ref);
                k = k + 1;
                xin_n_mp = wadd(xin_n_mp, 1);
            }
        }
        q = q + 1;
    }
    xin_mq = q;
    xin_fps(k);
    return k;
}

// Admission's stats line, once a second: records drained / admitted /
// published to the leader / freed by it / pooled.
var xin_m_st: [u8; 32] = "node: xin in/adm/rdy/fin/pool ";
var xin_m_ref: [u8; 16] = " refused";
var xin_m_mp: [u8; 16] = " mp/big/fp ";
var xin_m_flt: [u8; 24] = " flt proc/xe/fw/fwxe ";
@insns(79390)
@total fn xin_stats() -> u64 {
    if xin_role != 1 {
        return 0;
    }
    na_eputs(bufaddr(xin_m_st), 32);
    na_enum(xin_n_in);
    na_eput(47);
    na_enum(xin_n_adm);
    na_eput(47);
    na_enum(xin_n_rdy);
    na_eput(47);
    na_enum(xin_n_fin);
    na_eput(47);
    na_enum(xe_adm_pooled());
    // refusals by code (xe_adm.tl XAD_R_*), the nonzero ones as code:count
    // page faults: this process's (admission, the leader, the rest of the
    // consensus process) since the last line, then the workers' since their
    // start (xe_mem.tl's meter: both 0 in the steady state)
    let f = xo_faults();
    na_eputs(bufaddr(xin_m_flt), 21);
    na_enum(wsub(f, xin_fs));
    na_eput(47);
    na_enum(wsub(xin_fx, xin_fxs));
    na_eput(47);
    xin_fs = f;
    xin_fxs = xin_fx;
    let wf = 0;
    let wx = 0;
    let w = 0;
    while w < xin_k && w < 16 fuel 16 {
        wf = wadd(wf, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w, 8)));
        wx = wadd(wx, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w + 8, 8)));
        w = w + 1;
    }
    na_enum(wf);
    na_eput(47);
    na_enum(wx);
    na_eputs(bufaddr(xin_m_ref), 16);
    let k = 1;
    while k < 16 fuel 16 {
        if xad_n_ref[k] != 0 {
            na_eput(32);
            na_enum(k);
            na_eput(58);
            na_enum(xad_n_ref[k]);
        }
        k = k + 1;
    }
    na_eputs(bufaddr(xin_m_mp), 16);
    na_enum(xin_n_mp);
    na_eput(47);
    na_enum(xin_n_big);
    na_eput(47);
    na_enum(xin_n_fp);
    na_eput(10);
    na_eflush();
    return 0;
}

// Counters for the stats line.
@insns(25)
@total fn xin_count(k: u64) -> u64 {
    if k == 0 { return xin_n_st; }
    if k == 1 { return xin_n_pub; }
    if k == 2 { return xin_n_ok; }
    if k == 3 { return xin_n_ref; }
    if k == 4 { return xin_n_old; }
    if k == 5 { return xin_n_in; }
    if k == 6 { return xin_n_full; }
    return xin_n_adm;
}
