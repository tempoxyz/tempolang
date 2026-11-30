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
// leader), front worker s XIN_RF + s.
//
// TL_XE_ADM_PROC=1 (off by default until measured) moves admission into a
// process of its own (role XIN_RAP), forked once from the consensus process
// right after the front workers (so it holds their eventfds and ring header
// to wake them) and, like them, without the node's state
// (node/val_harness.tl vh_fork_idle): a worker's answer then waits for
// admission alone, not for the leader's next step between its proposals.
// It owns the worker rings' consumer ends, the ready ring's producer end
// and the fin ring's consumer end, and pool slots 0 .. XAD_POOL - XIN_GEN
// (and footprint slots below XIN_FPA); the consensus process keeps the top
// XIN_GEN slots for the general records it pools from its mempool (xe_adm.tl
// xe_adm_part: two admissions over one slab, never the same slot) and frees
// those itself. Admission's state reads come from what the leader publishes
// (src-tl/xe/xe_seam_node.tl's caches: seen values of its sealed blocks,
// balances by account index, token policies; its head's facts on the
// control page): a record whose sender's balance is not published yet waits
// in its ring (later records of that worker behind it) and the leader fills
// it at its next step, asked on a request ring; the leader refreshes each
// finalized ref's sender before it gives the ref back. A transaction today's
// path decided before (refused here for a reason pl_admit may not share) goes
// there again (XIN_R_FWD), so its answer stays pl_admit's. The head's facts the hot shape takes
// (chain id, gas constants) go from admission to the workers on a shared
// page (xin_ctl, a version word odd while written), with admission's
// pooled count at offset 40.
//
// TL_XE_ADM_K=K (1..8, with TL_XE_ADM_PROC=1) splits admission into K
// processes by sender (snd_part): each front worker has a ring and arena
// per shard and puts a record on its sender's shard's (shard 0 without a
// sender); each shard has its own pool slots (xin_plo), ready, fin and
// request rings, wake word and stats block; the leader drains the ready
// rings in turn and sends each ref back to the shard whose slots hold it.
// The account index keeps one writer, shard 0: the other shards find, and
// ask shard 0 to insert an address they miss before they admit its record
// (xin_ixneed), which waits for the answer as for a balance. With K = 1
// everything is as above (docs/engine/xe_intake.md section 8).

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
const XIN_RAP = 3;             // admission's own process's role (TL_XE_ADM_PROC=1)
const XIN_GEN = 16384;         // with it: the pool slots the consensus process keeps for general records (the top ones)
const XIN_FPA = 8192;          // and the footprint slots admission's process takes (the rest are the consensus process's)
const XIN_ALO = 114688;        // XAD_POOL - XIN_GEN: refs below are admission's process's
const XIN_RQN = 16384;         // the request ring's entries (xe_seam_node.tl XSN_RQE bytes each)
const XIN_C_HEAD = 512;        // control page: the leader's head facts: seq @512, timestamp @520, gas limit @528, number @536
const XIN_C_S = 2048;          // control page: admission shard j's own line @2048 + 64 j: asleep @0
const XIN_C_WK = 2816;         // shard j's wake word @2816 + 64 j (a futex: every waker writes it, a value of its own)
const XIN_C_FS = 3328;         // the leader's line: its fills on shard j's asks @3328 + 8 j (a count)
const XIN_ASPIN = 64;          // passes that found nothing before it sleeps
const XIN_ABS = 2000000;       // its sleep's backstop (ns): a lost wake costs at most this
const XIN_W_LEAD = 64;         // wakers' ids (a wake word's top byte): the leader; front worker s is 1 + s
const XIN_W_IX = 96;           // and admission shard 0 answering another shard's index asks
const XIN_W_ASK = 112;         // and shard j asking shard 0 for an index: XIN_W_ASK + j
const XIN_KMAX = 8;            // admission shards at most (TL_XE_ADM_K)
const XIN_RAS = 48;            // admission shard j >= 1's role: XIN_RAS + j (shard 0's is XIN_RAP)
const XIN_ABMIN = 4194304;     // with K shards, each ring's arena: XIN_AB / K rounded to a power of two, at least this
const XIN_IXN = 4096;          // shard j >= 1's index asks to shard 0: ring entries (seq @0, address @8)
const XIN_C_IX = 3392;         // shard 0's line: shard j's index asks answered up to its seq @3392 + 8 j
const XIN_IXC = 1024;          // a shard's index asks remembered (direct-mapped)
const XIN_SSB = 512;           // the shard stats page: shard j's block @512 j: counters @0 (16 words), refusals @128 (16)
const XIN_R_FWD = 15;          // a verdict of xe_in's: today's path decided this transaction before
const XIN_FWN = 65536;         // admission's process: transactions it sent today's path (direct-mapped)
const XIN_FWM = 65535;

var xin_on: u64;               // 1: the rings exist (xin_init ran)
var xin_k: u64;                // workers with rings
var xin_q: [u64; 128];         // worker s's ring and arena to admission shard j: ids at 8 s + j
var xin_a: [u64; 128];
var xin_ak: u64;               // admission shards (TL_XE_ADM_K with TL_XE_ADM_PROC=1, else 1)
var xin_absz: u64;             // each arena's bytes (XIN_AB with one shard)
var xin_rqs: [u64; 8];         // shard j's ready ring (A->L) and fin ring (L->A), u32 refs; its request ring (A->L)
var xin_fqs: [u64; 8];
var xin_rqqs: [u64; 8];
var xin_ixq: [u64; 8];         // shard j >= 1's index asks to shard 0
var xin_apids: [u64; 8];       // the shards' pids
var xin_sst: u64;              // the shard stats page (4096 shared bytes, XIN_SSB a shard)
var xin_k_ak: [u8; 16] = "TL_XE_ADM_K=";
var xin_rq: u64;               // this process's ready ring (A->L) and fin ring (L->A): u32 refs (shard 0's in the leader)
var xin_fq: u64;
var xin_ctl: u64;              // 4096 shared bytes: version, chain, gtx, gzero, gfloor, pooled
var xin_role: u64;             // this process: 0 none, 1 admission and the leader (only the leader when xin_aon), 2 a worker, 3 admission's own process
var xin_aon: u64;              // 1: TL_XE_ADM_PROC=1, admission in a process of its own
var xin_apid: u64;             // its pid (the consensus process's)
var xin_rqq: u64;              // the request ring (admission -> the leader)
var xin_k_ap: [u8; 16] = "TL_XE_ADM_PROC=";
var xin_k_cpu: [u8; 16] = "TL_XE_ADM_CPU=";
var xin_ahd: [u64; 4];         // admission's process: the head facts it took (seq, timestamp, gas limit, number)
var xin_aidle: u64;            // passes in a row that found nothing
var xin_aj: u64;               // admission's process: its shard (0 .. xin_ak - 1)
var xin_bh: [u64; 16];         // its rings waiting for a balance: worker s's ring head + 1 when it waited, 0 not waiting
var xin_bfs: u64;              // the leader's fill count when they waited, and at this pass's start
var xin_pfs: u64;
var xin_wkn: u64;              // this process's wakes written (the low bits of its wake word values)
var xin_n_wk: u64;
var xin_bix: u64;              // shard 0's answers to this shard's index asks when its rings waited, and at this pass's start
var xin_pix: u64;
var xin_ixk: [u64; 1024];      // this shard's index asks: the address's key, its seq
var xin_ixs: [u64; 1024];
var xin_ixseq: u64;            // its last ask's seq
var xin_n_ixw: u64;            // records that waited for an index, asks sent, asks shard 0 answered
var xin_n_ixa: u64;
var xin_n_ixd: u64;
var xin_n_wait: u64;           // records that waited for a balance, sent today's path again (XIN_R_FWD), passes, sleeps
var xin_n_fwd: u64;
var xin_n_pass: u64;
var xin_n_nap: u64;
var xin_acpu: u64;             // the CPU it pinned itself to + 1 (0: none)
var xin_fwk: [u64; 65536];     // its forwarded transactions: replay key | 1, valid_before
var xin_fwv: [u64; 65536];
var xin_lfin: u64;             // the leader: its own general refs freed (with 3)
var xin_lstep_n: u64;          // its steps
var xin_lhd: u64;              // the head number it last published
var xin_rfk: [u64; 4096];      // its refreshes this step: account idx + 1, step
var xin_rfs: [u64; 4096];
var xin_tmp4: [u8; 8];
var xin_tmp16: [u8; 16];
var xin_fma: [u8; 24];         // the fee manager's address (0xfeec, 18 zero bytes)
var xin_abusy: u64;            // ns admission spent in passes that had records or fins (the stats line's abusy_us)
var xin_said: u64;             // the stats line's next time (ms)
// a worker's own
var xin_s: u64;                // its slot
var xin_next: u64;             // the ring position the next staged record takes
var xin_free: u64;             // positions below are answered (their entries reusable)
var xin_ab: [u8; 4096];        // per position: answered (or gone today's path)
var xin_idn: [u64; 4096];      // per position: the request id's length
var xin_tj: [u8; 4096];        // per position: the admission shard whose ring took its record + 1 (0: not published yet)
var xin_tq: [u64; 4096];       // and its place in that ring
var xin_fsh: [u8; 256];        // a flush's records' shards (XFE_B)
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
    xin_aon = 0;
    if imp_env(bufaddr(xin_k_ap), 15, 0) == 1 {
        xin_aon = 1;
    }
    // admission's shards (TL_XE_ADM_K, only in a process of its own)
    xin_ak = 1;
    xin_absz = XIN_AB;
    if xin_aon == 1 {
        let kk = imp_env(bufaddr(xin_k_ak), 12, 1);
        if kk > XIN_KMAX {
            kk = XIN_KMAX;
        }
        if kk > 1 {
            xin_ak = kk;
            // one arena per consumer (released in order), each a power of
            // two: K = 2 halves XIN_AB, more shards take XIN_ABMIN each
            xin_absz = XIN_ABMIN;
            if kk == 2 {
                xin_absz = XIN_AB / 2;
            }
        }
    }
    // the sender partition's seed, before every fork: front workers route
    // by it and every shard owns the same senders
    snd_seed_init();
    if xai_plan(2 * acap) != 0 || xe_adm_plan() != 0 || xe_fe_plan(n) != 0 || xs_plan(XFP_KCAP, XFP_WCAP) != 0 || xm_open(XO_POP) != 0 || xai_init(acap, wadd(imp_now_us(), 7)) != 0 {
        return 0;
    }
    xs_open(XFP_KCAP, XFP_WCAP);
    xin_ctl = nd_mmap_shared(4096);
    xin_sst = nd_mmap_shared(4096);
    // per shard: nobody sleeps on these (each side polls them in its loop,
    // and a shard's wake word stands for all of them): no fence in their
    // publish or release, so the leader's calls stay allocation-free
    // (xo_fence's first use maps its page)
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let ar = xin_arole(j);
        let rq = xq_new(XIN_QN, 4, ar, XIN_RA, XQ_O_NOFENCE);
        let fq = xq_new(XIN_QN, 4, XIN_RA, ar, XQ_O_NOFENCE);
        if rq == XQ_NONE || fq == XQ_NONE {
            return 0;
        }
        xin_rqs[j] = rq;
        xin_fqs[j] = fq;
        if xin_aon == 1 {
            // admission's own process: its asks to the leader, and (shards
            // but 0) its asks to shard 0 for addresses' indexes
            let rqq = xq_new(XIN_RQN, XSN_RQE, ar, XIN_RA, XQ_O_NOFENCE);
            if rqq == XQ_NONE {
                return 0;
            }
            xin_rqqs[j] = rqq;
            if j > 0 {
                let ix = xq_new(XIN_IXN, 32, ar, XIN_RAP, XQ_O_NOFENCE);
                if ix == XQ_NONE {
                    return 0;
                }
                xin_ixq[j] = ix;
            }
        }
        j = j + 1;
    }
    xin_rq = xin_rqs[0];
    xin_fq = xin_fqs[0];
    if xin_aon == 1 {
        // the caches the leader publishes for admission (xe_seam_node.tl),
        // mapped before every fork
        xin_rqq = xin_rqqs[0];
        if xsn_ap_map(acap, xin_rqq) != 0 {
            return 0;
        }
        // the fee manager indexed now, while this process still writes the
        // account index: after the fork only admission's process inserts,
        // and the leader's x3 finds it (xe_idx.tl xi_init)
        let fm = bufaddr(xin_fma);
        store8(fm, 0xfe);
        store8(fm + 1, 0xec);
        xai_insert(fm);
    }
    // worker s's ring and arena to each shard j
    let s = 0;
    while s < n && s < 16 fuel 16 {
        let j2 = 0;
        while j2 < xin_ak && j2 < XIN_KMAX fuel XIN_KMAX {
            let ar2 = xin_arole(j2);
            let q = xq_new(XIN_N, XR_SZ, XIN_RF + s, ar2, 0);
            let a = xq_anew(xin_absz, XIN_RF + s, ar2, 0);
            if q == XQ_NONE || a == XQ_NONE {
                return 0;
            }
            xin_q[8 * s + j2] = q;
            xin_a[8 * s + j2] = a;
            j2 = j2 + 1;
        }
        s = s + 1;
    }
    xin_k = n;
    xin_on = 1;
    return 1;
}

// Admission shard j's xq role: XIN_RA (the consensus process) without a
// process of its own, else XIN_RAP for shard 0 and XIN_RAS + j for the rest.
@total fn xin_arole(j: u64) -> u64 {
    if xin_aon != 1 {
        return XIN_RA;
    }
    if j == 0 {
        return XIN_RAP;
    }
    return XIN_RAS + (j & 7);
}

// Worker s's ring (and arena) to this process's shard: its index in xin_q.
@total fn xin_qi(s: u64) -> u64 {
    return 8 * (s & 15) + (xin_aj & 7);
}

// Shard j's pool slots: from xin_plo(j) to xin_plo(j + 1) (admission's
// XIN_ALO split evenly, the last shard taking the remainder); its footprint
// slots likewise from XIN_FPA.
@total fn xin_plo(j: u64) -> u64 {
    if xin_ak == 0 || j >= xin_ak {
        return XIN_ALO;
    }
    return j * (XIN_ALO / xin_ak);
}

@total fn xin_fplo(j: u64) -> u64 {
    if xin_ak == 0 || j >= xin_ak {
        return XIN_FPA;
    }
    return j * (XIN_FPA / xin_ak);
}

// The shard owning pool slot r (one of admission's, below XIN_ALO).
@total fn xin_rsh(r: u64) -> u64 {
    if xin_ak <= 1 {
        return 0;
    }
    let j = r / (XIN_ALO / xin_ak);
    if j >= xin_ak {
        j = xin_ak - 1;
    }
    return j & 7;
}

// The sender partition (to be replaced by src-tl/lib/snd_part.tl, which
// defines the same snd_seed, snd_seed_init and snd_part, once it lands):
// which of n shards owns the 20-byte sender at a20, the same in every
// process forked after snd_seed_init.
var snd_seed: u64;
var snd_seeded: u64;
@total fn snd_seed_init() -> u64 {
    if snd_seeded == 0 {
        snd_seed = nd_random64();
        snd_seeded = 1;
    }
    return snd_seed;
}

@total @span(a20, 20) @pre(n >= 1 && n <= 64) fn snd_part(a20: u64, n: u64) -> u64 {
    let k = load64(a20) ^ load64(a20 + 8) ^ (load64(a20 + 12) >> 32) ^ snd_seed;
    let h = wmul(k, 0x9E3779B97F4A7C15) >> 32;
    return (h * n) >> 32;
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
        if xin_aon == 1 && xin_on == 1 {
            // after the workers: it wakes them (their eventfds and ring
            // header), and it reads no state either
            xin_afork();
        }
        vh_fork_idle(0);
    }
    xin_role_a();
    return 0;
}

// TL_XE_ADM_PROC=1: admission's own processes forked, one per shard (each
// never returns: xin_achild); their pids kept.
fn xin_afork() -> u64 {
    let pp = xo_getpid();
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        flush();
        na_eflush();
        let pid = xo_fork();
        if pid == 0 {
            xin_achild(pp, j);
            exit(0);
        }
        if pid > 18446744073709547520 {
            rt_fatal(97);
        }
        xin_apids[j] = pid;
        if j == 0 {
            xin_apid = pid;
            // the account index's one writer is shard 0 now: the leader's
            // x3 only finds (xe_idx.tl xi_get_ax), and the other shards
            // find and ask shard 0 (xin_ixneed)
            xi_wpid = pid;
        }
        j = j + 1;
    }
    // the workers' publish eventfd (node/rpc_fw.tl fw_map) wakes whoever
    // drains their rings, admission's process now: the consensus process
    // stops polling it (net/peers.tl np_poll), so a publish no longer
    // wakes the leader for nothing
    np_xfd = 0;
    return 0;
}

// Admission shard j's process after its fork: it dies with the consensus
// process, pins itself (TL_XE_ADM_CPU=c: CPU c + j; else the j-th role A's
// CPU in xe_topo.tl's table, XE_TOPO or its default, folded onto the CPUs
// this process may use; none when the table has no j-th A), builds its own
// generated code (as a front worker does: it forks before the node sets its
// up), takes its role, its pool slots, its rings, the leader's caches for
// its seams, and runs.
fn xin_achild(pp: u64, j: u64) -> u64 {
    xo_pdeath(pp);
    let c = imp_env(bufaddr(xin_k_cpu), 14, 1048576);
    if c < 1024 {
        let cc = wadd(c, j & 7);
        if cc < 1024 && xo_pin(cc) == 0 {
            xin_acpu = cc + 1;
        }
    } else {
        if xn_env() == 0 {
            xn_spec_default();
        }
        if xn_parse() == 0 && xn_assign() == 0 {
            let r = xn_rid(XN_K_A, j & 7);
            let cpu = xn_cpu_of(r);
            if r != 0 && cpu < 1024 && xo_pin(cpu) == 0 {
                xin_acpu = cpu + 1;
            }
        }
    }
    pc_jit_init();
    n_out = 0;
    xin_aj = j & 7;
    xq_set_role(xin_arole(xin_aj));
    // page tables over the shared regions it reads and writes (a forked
    // child has none: xe_mem.tl xm_attach)
    xm_attach((1 << XM_R_RECS) | (1 << XM_R_FP) | (1 << XM_R_AIX));
    xe_adm_open();
    xe_adm_tfix();
    if xe_adm_part(xin_plo(xin_aj), xin_plo(xin_aj + 1), xin_fplo(xin_aj), xin_fplo(xin_aj + 1)) != 0 || xsn_ap_on() != 0 {
        rt_fatal(97);
    }
    // its own rings with the leader; shards but 0 only find in the account
    // index (shard 0 inserts, on their asks: xin_ixneed)
    xin_rq = xin_rqs[xin_aj];
    xin_fq = xin_fqs[xin_aj];
    xin_rqq = xin_rqqs[xin_aj];
    xsn_ap_shard(xin_rqq, xin_aj);
    xin_role = 3;
    xin_f0 = xo_faults();
    xin_fs = xin_f0;
    xin_aloop();
    return 0;
}

// Admission's process: passes until the consensus process is gone
// (PR_SET_PDEATHSIG); after XIN_ASPIN passes that found nothing, it sleeps
// until woken (xin_asleep).
fn xin_aloop() -> u64 {
    let k = 0;
    while k < XQ_FUEL fuel XQ_FUEL {
        let n = xin_astep();
        if n == 0 {
            xin_aidle = wadd(xin_aidle, 1);
            if xin_aidle > XIN_ASPIN {
                xin_asleep();
            }
        } else {
            xin_aidle = 0;
        }
        k = k + 1;
    }
    exit(0);
    return 0;
}

// Admission's process, idle: asleep on its wake word until a front worker
// publishes records on one of its rings (xin_fw_flush), the leader sends
// fins or fills its asks (xin_lfill, xe_src_adm.tl xsa_flush), or the
// backstop (XIN_ABS) passes. The wake word's value is read before the
// asleep word is set, and the asleep word is set, fenced, before the rings
// are looked at again (xin_apend); a waker publishes, fences, then reads
// the asleep word and, when set, writes the wake word (a value of its own:
// its id in the top byte, its own count below) and wakes. So either this
// side sees the new entries or the waker sees it asleep and changes the
// word, which the futex wait compares: no wake is lost but to the
// backstop. Rings waiting for a balance (xin_bh) are tried again after.
fn xin_asleep() -> u64 {
    let c = xin_ctlp();
    let j = xin_aj & 7;
    let w = mem_sl(c, 4096, XIN_C_WK + 64 * j, 8);
    let fl = mem_sl(c, 4096, XIN_C_S + 64 * j, 8);
    let seen = load64(w);
    store64(fl, 1);
    xo_fence();
    if xin_apend() == 0 {
        xin_n_nap = wadd(xin_n_nap, 1);
        xo_wait(w, seen, XIN_ABS);
    }
    store64(fl, 0);
    let s = 0;
    while s < 16 fuel 16 {
        xin_bh[s] = 0;
        s = s + 1;
    }
    return 0;
}

// Wake admission shard j if it sleeps (xin_asleep): after a fence, its
// asleep word; when set, its wake word written with a value of this
// waker's own (who in the top byte, its count of wakes below, so two wakers
// never write the value the sleeper read) and one futex wake. 1 when it
// woke it.
fn xin_kick(j: u64, who: u64) -> u64 {
    if xin_aon != 1 || j >= 8 {
        return 0;
    }
    xo_fence();
    let c = xin_ctlp();
    if load64(mem_sl(c, 4096, XIN_C_S + 64 * j, 8)) == 0 {
        return 0;
    }
    xin_wkn = wadd(xin_wkn, 1);
    let w = mem_sl(c, 4096, XIN_C_WK + 64 * j, 8);
    store64(w, ((who & 255) << 24) | (xin_wkn & 16777215));
    xo_wake(w, 1);
    xin_n_wk = wadd(xin_n_wk, 1);
    return 1;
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
    if xin_aon == 1 {
        // the general records only: the top XIN_GEN slots (its role stays
        // 1, the leader's; xin_aon says admission runs elsewhere)
        if xe_adm_part(XIN_ALO, XAD_POOL, XIN_FPA, XFP_NS) != 0 {
            rt_fatal(97);
        }
        // the fence's page mapped now (xo_fence maps it on first use): the
        // leader's wakes (xin_kick) then never map
        xo_fence();
    }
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

// The leader's: shard j's ready ring's id, its fin ring's, the shards.
@insns(11)
@total fn xin_rqid(j: u64) -> u64 {
    return xin_rqs[j & 7];
}

@insns(11)
@total fn xin_fqid(j: u64) -> u64 {
    return xin_fqs[j & 7];
}

@total fn xin_nshard() -> u64 {
    if xin_ak == 0 {
        return 1;
    }
    return xin_ak;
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
    if xin_wpooled() >= XIN_FULL {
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
    xin_tj[p & XIN_NM] = 0;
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

// The staged batch completed (xe_fe_batch) and published: each record on
// the ring of the admission shard that owns its sender (snd_part; shard 0
// for a record with no sender, and every record with one shard), copied
// into its entry, its raw bytes into that ring's arena (raw_ref the arena
// offset, pos the bytes' end, for the release), and its position's shard
// and ring place noted (xin_tj, xin_tq) for its answer. The staged records
// hold the last n positions, in staging order.
fn xin_fw_flush() -> u64 {
    let n = xe_fe_count();
    if xin_role != 2 || n == 0 || xin_s >= 16 || n > XFE_B {
        return 0;
    }
    let f0 = xo_faults();
    xe_fe_batch();
    let i = 0;
    while i < n && i < XFE_B fuel XFE_B {
        let j = 0;
        let x = xe_fe_rec(i);
        if xin_ak > 1 && xin_ak <= XIN_KMAX && (xr_flags(x) & XR_F_SENDER) != 0 {
            j = snd_part(mem_sl(x, XR_SZ, XR_SENDER, 20), xin_ak) & 7;
        }
        xin_fsh[i] = j;
        i = i + 1;
    }
    // with shards, every ring's room first, so a batch is published whole
    // or not at all (with one shard its one reservation is that check)
    if xin_ak > 1 && xin_fw_room(n) == 0 {
        xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
        return 0;                    // no room: published next loop (xin_fw_try keeps the rings' room)
    }
    let t0 = wsub(xin_next, n);
    let m = 0;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let k = xin_fw_pub(j, n, t0);
        if k == XQ_NONE {
            xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
            return 0;                // (one shard) no room: published next loop
        }
        m = wadd(m, k);
        j = j + 1;
    }
    xin_n_pub = wadd(xin_n_pub, m);
    xe_fe_reset();
    // this worker's page faults since its role started, for admission's
    // stats line (one writer per line of the control page)
    let f1 = xo_faults();
    xin_fx = wadd(xin_fx, wsub(f1, f0));
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15), 8), wsub(f1, xin_f0));
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 8, 8), xin_fx);
    if xin_aon == 1 {
        // node/rpc_fw.tl writes the publish eventfd after a flush that
        // published: nobody polls it with admission in its own process
        // (xin_afork), which xin_kick woke instead, so no write
        return 0;
    }
    return m;
}

// With shards: 1 when every shard's ring has room for its records of the
// n staged (xin_fsh), each reservation published empty.
fn xin_fw_room(n: u64) -> u64 {
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let c = 0;
        let i = 0;
        while i < n && i < XFE_B fuel XFE_B {
            if xin_fsh[i] == j {
                c = wadd(c, 1);
            }
            i = i + 1;
        }
        if c > 0 {
            let p = xq_prod(xin_q[8 * (xin_s & 15) + j], 1);
            let f = xq_reserve(p, c);
            if f == 0 {
                return 0;
            }
            let m = xq_free_n(f);
            xq_pub(p, f, 0);
            if m < c {
                return 0;
            }
        }
        j = j + 1;
    }
    return 1;
}

// Shard j's records of the n staged (positions t0 ..) onto this worker's
// ring and arena to it, then shard j woken if it sleeps (xin_kick): how many,
// XQ_NONE when the ring had no room.
fn xin_fw_pub(j: u64, n: u64, t0: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < n && i < XFE_B fuel XFE_B {
        if xin_fsh[i] == j {
            c = wadd(c, 1);
        }
        i = i + 1;
    }
    if c == 0 || j >= XIN_KMAX {
        return 0;
    }
    let qi = 8 * (xin_s & 15) + j;
    // the ring's next place: this worker is its only producer, so the head
    // word is its own count of entries published
    let q0 = xq_stat(xin_q[qi], 6);
    let p = xq_prod(xin_q[qi], 1);
    let pa = xq_prod(xin_a[qi], 2);
    let f = xq_reserve(p, c);
    if f == 0 {
        return XQ_NONE;
    }
    let m = xq_free_n(f);
    let am = wsub(xin_absz, 1);
    let k = 0;
    i = 0;
    while i < n && k < m && i < XFE_B fuel XFE_B {
        if xin_fsh[i] == j {
            let d = xq_slot(p, f, k, XR_SZ);
            xe_fe_copy(i, d);
            let len = xr_raw_len(d);      // at most XIN_RAWS (XFE_MAXRAW), xe_fe's cap
            let off = XQ_NONE;
            if len > 0 && len <= XIN_RAWS {
                off = xq_aput(pa, len);
            }
            if off != XQ_NONE && len <= XIN_RAWS {
                xq_acopy(pa, off, mem_sl(xin_rawm(), XIN_RAWB, i * XIN_RAWS, len), len);
                store64(d + XR_RAW, off & am);
                store64(d + XR_POS, wadd(off, len));
            } else {
                store64(d + XR_RAW, xin_absz);  // past the arena: admission refuses it (today's path)
                store64(d + XR_POS, 0);
            }
            let t = wadd(t0, i) & XIN_NM;
            xin_tq[t] = wadd(q0, k);
            xin_tj[t] = j + 1;
            k = k + 1;
        }
        i = i + 1;
    }
    xq_pub(p, f, k);
    // the shard's own process woken when it sleeps (xin_asleep)
    xin_kick(j, 1 + xin_s);
    return k;
}

// A worker: admission's pooled count as the shards last published it (the
// leader's XIN_GEN slots counted full); with one shard, the count it
// publishes at offset 40.
fn xin_wpooled() -> u64 {
    let c = xin_ctlp();
    if xin_ak <= 1 {
        return load64(c + 40);
    }
    let t = XIN_GEN;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, load64(mem_sl(c, 4096, XIN_C_S + 64 * j + 8, 8)));
        j = j + 1;
    }
    return t;
}

// The ring entry of position p, its record (once published: in the ring
// of its shard, at its place there).
@insns(79)
@span(return, XR_SZ) fn xin_ent(p: u64) -> u64 {
    let i = p & XIN_NM;
    return xq_ent(xin_q[8 * (xin_s & 15) + ((xin_tj[i] + 7) & 7)], xin_tq[i], XR_SZ);
}

// 1 when position p's record was decided (published, and its ring's tail
// passed its place).
@insns(58)
fn xin_decided(p: u64) -> u64 {
    let i = p & XIN_NM;
    let tj = xin_tj[i];
    if tj == 0 {
        return 0;
    }
    if wsub(wsub(load64(xq_word(xin_q[8 * (xin_s & 15) + ((tj + 7) & 7)], XQ_TAIL)), xin_tq[i]), 1) < XIN_N {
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
@insns(78)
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
    if xin_role == 1 && xin_aon == 1 {
        return xin_lstep();
    }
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
    let tb0 = xo_now();
    let nf = xin_fins();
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
    let tb1 = xo_now();
    let nh = wadd(total, nf);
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
    let tb2 = xo_now();
    xin_ready();
    if nh != 0 {
        xin_abusy = wadd(xin_abusy, wadd(wsub(tb1, tb0), wsub(xo_now(), tb2)));
    }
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
    let qi = xin_qi(s);
    let c = xq_cons(xin_q[qi], 3);
    let f = xq_peek(c, 255);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let absz = xin_absz;
    let raw = xq_ar(xin_a[qi], 0, absz);
    // the run's state keys read ahead in one batch (xe_seam_node.tl
    // xe_adm_pf; a no-op on the in-memory state)
    // (not in admission's own process: it holds no state, and its seams
    // read the leader's caches)
    if xin_role != 3 && xn_pf_on() != 0 {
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
    let wt = 0;
    while j < n && j < 255 fuel 255 {
        let r = xq_at(c, f, j, XR_SZ);
        let ref = XAD_NONE;
        if xin_role == 3 && (xin_fwd_has(r) == 1 || xsn_kv_get(XSN_T_MP, r + XR_HASH) > xad_now) {
            // today's path decided it before (it forwarded it, or the
            // leader's mempool holds it): there again
            xad_refuse(r, XIN_R_FWD);
            xin_n_fwd = wadd(xin_n_fwd, 1);
        } else if xin_role != 3 && mp_find(r + XR_HASH) != MP_NONE {
            // already pending as a general record (today's path took it,
            // xin_mfeed pools it: no pending cell of admission's), as
            // pl_admit's "already known" (admission's own process cannot
            // read the mempool: its forward table stands in, xin_fwd_has)
            xad_refuse(r, XAD_R_DUP);
        } else if xin_role == 3 && xin_aj != 0 && xin_ixwait(r) == 1 {
            // (shards but 0) its sender or recipient has no account index
            // yet and shard 0 has not answered the ask: it waits (and the
            // records behind it), the later ones' addresses asked too
            xin_n_ixw = wadd(xin_n_ixw, 1);
            wt = 1;
            break;
        } else {
            xsn_unk = 0;
            ref = xe_adm_one(r, raw, absz);
            if ref == XAD_NONE && xsn_unk == 1 {
                // its sender's balance not published yet: it waits (and
                // the records behind it), the later ones' senders asked too
                xe_adm_unref(XAD_R_ACCT);
                xin_n_wait = wadd(xin_n_wait, 1);
                wt = 1;
                break;
            }
        }
        if ref == XAD_NONE {
            xin_dup(r);
            xin_fwd_note(r);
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
    if wt == 1 {
        // the waiting run's other senders asked for now, so one leader
        // step fills them all
        let i = j + 1;
        while i < n && i < 255 fuel 255 {
            let r2 = xq_at(c, f, i, XR_SZ);
            if xin_aj != 0 {
                xin_ixwait(r2);
            }
            if (xr_flags(r2) & (XR_F_HOT | XR_F_SENDER)) == (XR_F_HOT | XR_F_SENDER) {
                let si = xe_adm_idx(r2 + XR_SENDER);
                if si < XAD_NOIX {
                    xe_adm_bal(r2 + XR_SENDER, si, bufaddr(xin_tmp16));
                }
            }
            i = i + 1;
        }
        xsn_unk = 0;
    }
    // admission's process: a ring that waits is not tried again until it
    // has more records or the leader filled asks (xin_apend)
    if wt == 1 {
        xin_bh[s] = wadd(xq_stat(xin_q[qi], 6), 1);
        xin_bfs = xin_pfs;
        xin_bix = xin_pix;
    } else {
        xin_bh[s] = 0;
    }
    xin_n_in = wadd(xin_n_in, j);
    xq_rel(c, f, j);
    xin_fps(k);
    if end != 0 {
        xq_arel(xq_cons(xin_a[qi], 4), end);
    }
    // the worker shares this process's file table (node/rpc_workers.tl's
    // clone; admission's own process forked after it, holding the same
    // eventfd): its eventfd written once a run, when it sleeps with records out
    if j > 0 {
        rfr_wake(s);
    }
    return j;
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
        if mp_st[s] != MP_FREE && xin_aon == 1 {
            // admission's own process cannot read the mempool: its hash in
            // the leader's table instead (xe_seam_node.tl XSN_T_MP)
            xsn_kv_put(XSN_T_MP, mp_hash_of(s), wadd(xin_lts(), XSN_MPT), xin_lts());
        }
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

// The stats line with admission in its own process (xin_lstep): the same
// fields, admission's counters from its control page lines, then its own.
@total fn xin_lstats() -> u64 {
    if xin_role != 1 {
        return 0;
    }
    let ap = 0;
    if xin_aon == 1 {
        ap = 1;
    }
    na_eputs(bufaddr(xin_m_st), 32);
    na_enum(xin_sv(ap, 0, xin_n_in));
    na_eput(47);
    na_enum(xin_sv(ap, 1, xin_n_adm));
    na_eput(47);
    na_enum(xin_sv(ap, 2, xin_n_rdy));
    na_eput(47);
    na_enum(wadd(xin_sv(ap, 3, xin_n_fin), xin_lfin));
    na_eput(47);
    na_enum(wadd(xin_sv(ap, 4, 0), wsub(xe_adm_pooled(), wmul(ap, XIN_ALO))));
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
        let v = xad_n_ref[k];
        if ap == 1 {
            v = xin_sv(1, 16 + k, 0);
        }
        if v != 0 {
            na_eput(32);
            na_enum(k);
            na_eput(58);
            na_enum(v);
        }
        k = k + 1;
    }
    na_eputs(bufaddr(xin_m_mp), 16);
    na_enum(xin_n_mp);
    na_eput(47);
    na_enum(xin_n_big);
    na_eput(47);
    na_enum(wadd(xin_n_fp, xin_sv(ap, 5, 0)));
    if ap == 1 {
        // admission's process: cpu + 1, records that waited for a balance,
        // sent today's path again, asks (dropped), the leader's fills on
        // asks, refreshes at finalization, token reads, seen cells put,
        // taken back, overwritten early, its passes, sleeps, page faults
        na_eputs(bufaddr(xin_m_ap), 61);
        na_enum(xin_sv(1, 12, 0));
        na_eput(47);
        na_enum(xin_sv(1, 6, 0));
        na_eput(47);
        na_enum(xin_sv(1, 7, 0));
        na_eput(47);
        na_enum(xin_sv(1, 8, 0));
        na_eput(47);
        na_enum(xin_sv(1, 9, 0));
        na_eput(47);
        na_enum(xsn_count(2));
        na_eput(47);
        na_enum(xsn_count(3));
        na_eput(47);
        na_enum(xsn_count(4));
        na_eput(47);
        na_enum(xsn_count(5));
        na_eput(47);
        na_enum(xsn_count(6));
        na_eput(47);
        na_enum(xsn_count(7));
        na_eput(47);
        na_enum(xin_sv(1, 10, 0));
        na_eput(47);
        na_enum(xin_sv(1, 11, 0));
        na_eput(47);
        na_enum(xin_sv(1, 13, 0));
    }
    // admission's time in passes that had work (us)
    na_eputs(bufaddr(xin_m_ab), 10);
    na_enum(xin_sv(ap, 14, xin_abusy) / 1000);
    if ap == 1 {
        // each shard's records drained, admitted, time in passes with work
        // (us), records that waited for an index, its sleeps
        na_eputs(bufaddr(xin_m_sh), 33);
        let j = 0;
        while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
            let b = xin_ssp(j);
            na_eput(32);
            na_enum(j);
            na_eput(58);
            na_enum(load64(b));
            na_eput(47);
            na_enum(load64(b + 8));
            na_eput(47);
            na_enum(load64(b + 112) / 1000);
            na_eput(47);
            na_enum(load64(b + 120));
            na_eput(47);
            na_enum(load64(b + 88));
            j = j + 1;
        }
    }
    na_eput(10);
    na_eflush();
    return 0;
}

var xin_m_ab: [u8; 16] = " abusy_us ";
var xin_m_sh: [u8; 40] = " shards in/adm/busy_us/ixask/nap";
var xin_m_ap: [u8; 64] = " ap cpu/wait/fwd/ask/askd/fill/ref/tok/sp/sd/ev/pass/nap/flt ";

// The stats line's counter i (16 + k: refusals of code k): admission's
// processes' (their blocks of the stats page) summed over the shards (the
// CPU, 12, shard 0's) when ap is 1, else v.
fn xin_sv(ap: u64, i: u64, v: u64) -> u64 {
    if ap != 1 || i >= 32 {
        return v;
    }
    if i == 12 {
        return load64(xin_ssp(0) + 96);
    }
    let t = 0;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, load64(mem_sl(xin_ssp(j), XIN_SSB, 8 * i, 8)));
        j = j + 1;
    }
    return t;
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


// ---- admission's own process (TL_XE_ADM_PROC=1) ------------------------------

// One pass: the leader's head facts (xe_adm_head when they changed), the
// fin ring's refs freed, every worker's ring admitted (xin_drain1: its
// waits and forwards), the admitted refs on the ready ring, the pooled
// count for the workers (with the leader's XIN_GEN slots counted full, so
// the workers' XIN_FULL keeps its meaning), the counters. What it did.
fn xin_astep() -> u64 {
    if xin_role != 3 {
        return 0;
    }
    if xin_popd == 0 {
        xin_popd = 1;
        xin_pop_tables();
        if xo_stack(XO_STKF) != 0 {
            return 0;
        }
        xin_f0 = xo_faults();
        xin_fs = xin_f0;
    }
    xin_n_pass = wadd(xin_n_pass, 1);
    xin_ahead();
    xin_pfs = load64(mem_sl(xin_ctlp(), 4096, XIN_C_FS + 8 * (xin_aj & 7), 8));
    xin_pix = load64(mem_sl(xin_ctlp(), 4096, XIN_C_IX + 8 * (xin_aj & 7), 8));
    if xin_apend() == 0 {
        if (xin_n_pass & 255) == 0 {
            xin_apub();
        }
        return 0;
    }
    let tb0 = xo_now();
    let total = xin_fins();
    if xin_aj == 0 && xin_ak > 1 {
        total = wadd(total, xin_ixserve());
    }
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        total = wadd(total, xin_drain1(s));
        s = s + 1;
    }
    total = wadd(total, xin_ready());
    if total != 0 {
        xin_abusy = wadd(xin_abusy, wsub(xo_now(), tb0));
    }
    // the pooled count for the workers' XIN_FULL: with one shard its whole
    // count at offset 40 (the leader's XIN_GEN slots count as pooled
    // there), with more each shard's own slots on its line
    if xin_ak <= 1 {
        store64(xin_ctlp() + 40, xe_adm_pooled());
    }
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_S + 64 * (xin_aj & 7) + 8, 8), xin_own());
    if total != 0 || (xin_n_pass & 1023) == 0 {
        xin_apub();
    }
    return total;
}

// Admission's process: the pool slots its shard holds now (its xe_adm
// counts every slot outside its range as taken).
@total fn xin_own() -> u64 {
    return wsub(xe_adm_pooled(), wsub(XAD_POOL, wsub(xin_plo(xin_aj + 1), xin_plo(xin_aj))));
}

// Shards but 0: 1 when record r (hot, with its sender: the ones xe_adm_one
// takes indexes for) must wait for its sender's or recipient's account
// index, each such address asked of shard 0 (xin_ixneed).
@span(r, XR_SZ) fn xin_ixwait(r: u64) -> u64 {
    if (xr_flags(r) & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) {
        return 0;
    }
    let w = xin_ixneed(mem_sl(r, XR_SZ, XR_SENDER, 20));
    if xin_ixneed(mem_sl(r, XR_SZ, XR_TO, 20)) == 1 {
        w = 1;
    }
    return w;
}

// Shards but 0: 1 while the address at a has no account index and shard 0
// has not answered an ask for it yet (asked now, unless asked before and
// still unanswered); 0 when it has one, or shard 0 answered and it still
// has none (the index full: no index, the general tier, as shard 0's own
// insert answers it). The account index has one writer, shard 0, as it had
// one in a single admission process: no two processes ever insert.
@span(a, 20) fn xin_ixneed(a: u64) -> u64 {
    if xai_find(a) != XAI_NONE {
        return 0;
    }
    let key = xai_home(a) | 1;
    let h = (key >> 40) & (XIN_IXC - 1);
    let done = load64(mem_sl(xin_ctlp(), 4096, XIN_C_IX + 8 * (xin_aj & 7), 8));
    if xin_ixk[h] == key {
        if xin_ixs[h] <= done {
            return 0;
        }
        return 1;
    }
    let j = xin_aj & 7;
    if j == 0 {
        return 0;
    }
    let p = xq_prod(xin_ixq[j], 43);
    let f = xq_reserve(p, 1);
    if f == 0 {
        return 1;                    // the ring full: asked again at a later pass
    }
    if xq_free_n(f) == 0 {
        xq_pub(p, f, 0);
        return 1;
    }
    let seq = wadd(xin_ixseq, 1);
    let d = xq_slot(p, f, 0, 32);
    store64(d, seq);
    mem_copy(d + 8, a, 20);
    xq_pub(p, f, 1);
    xin_ixseq = seq;
    xin_ixk[h] = key;
    xin_ixs[h] = seq;
    xin_n_ixa = wadd(xin_n_ixa, 1);
    xin_kick(0, XIN_W_ASK + j);
    return 1;
}

// Shard 0: the other shards' index asks answered: each address inserted
// into the account index (xai_insert, as shard 0's own xe_adm_idx), then
// that shard told up to which ask (its line's word) and woken if it
// sleeps. How many.
fn xin_ixserve() -> u64 {
    let t = 0;
    let j = 1;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, xin_ixserve1(j));
        j = j + 1;
    }
    return t;
}

fn xin_ixserve1(j: u64) -> u64 {
    if j == 0 || j >= XIN_KMAX {
        return 0;
    }
    let c = xq_cons(xin_ixq[j], 44);
    let f = xq_peek(c, XIN_IXN);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let last = 0;
    let i = 0;
    while i < n && i < XIN_IXN fuel XIN_IXN {
        let e = xq_at(c, f, i, 32);
        xai_insert(mem_sl(e, 32, 8, 20));
        last = load64(e);
        i = i + 1;
    }
    xq_rel(c, f, n);
    store64(mem_sl(xin_ctlp(), 4096, XIN_C_IX + 8 * j, 8), last);
    xin_n_ixd = wadd(xin_n_ixd, n);
    xin_kick(j, XIN_W_IX);
    return n;
}

// Shard j's block of the stats page.
@span(return, XIN_SSB) fn xin_ssp(j: u64) -> u64 {
    if xin_sst == 0 {
        rt_fatal(97);
    }
    return mem_sl(xin_sst, 4096, XIN_SSB * (j & 7), XIN_SSB);
}

// Admission's process: 1 when it has work: the fin ring or a worker's ring
// holds entries it has not released (two shared words a ring, no clock
// read), but a ring whose first record waits for a balance only once more
// records came or the leader filled asks since (its fill count), or
// admitted refs wait for room on the ready ring.
fn xin_apend() -> u64 {
    if wsub(xq_stat(xin_fq, 6), xq_stat(xin_fq, 7)) != 0 {
        return 1;
    }
    if xin_aj == 0 {
        // shard 0: the other shards' index asks
        let j = 1;
        while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
            if wsub(xq_stat(xin_ixq[j], 6), xq_stat(xin_ixq[j], 7)) != 0 {
                return 1;
            }
            j = j + 1;
        }
    }
    let bl = 0;
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        let q = xin_q[xin_qi(s)];
        let h = xq_stat(q, 6);
        if wsub(h, xq_stat(q, 7)) != 0 {
            if xin_bh[s] != wadd(h, 1) {
                return 1;
            }
            bl = 1;
        }
        s = s + 1;
    }
    if bl == 1 && (load64(mem_sl(xin_ctlp(), 4096, XIN_C_FS + 8 * (xin_aj & 7), 8)) != xin_bfs || load64(mem_sl(xin_ctlp(), 4096, XIN_C_IX + 8 * (xin_aj & 7), 8)) != xin_bix) {
        return 1;
    }
    if wadd(wsub(xad_rt, xad_rh), wsub(xad_lt, xad_lh)) != 0 {
        return 1;
    }
    return 0;
}

// Admission's process: the head facts the leader published (xin_lhead),
// taken when they changed. 1 when they did.
fn xin_ahead() -> u64 {
    let c = xin_ctlp();
    let v = load64(c + XIN_C_HEAD);
    if v == xin_ahd[0] || (v & 1) == 1 {
        return 0;
    }
    let ts = load64(c + XIN_C_HEAD + 8);
    let gl = load64(c + XIN_C_HEAD + 16);
    let num = load64(c + XIN_C_HEAD + 24);
    if load64(c + XIN_C_HEAD) != v {
        return 0;
    }
    xin_ahd[0] = v;
    xin_ahd[1] = ts;
    xin_ahd[2] = gl;
    xin_ahd[3] = num;
    xe_adm_head(ts, 0, gl);
    xsn_hd = num;
    return 1;
}

// Admission's process: its counters onto its shard's block of the stats
// page (the leader's stats line sums them), the page faults every 1,024
// passes.
fn xin_apub() -> u64 {
    let c = xin_ssp(xin_aj);
    store64(c, xin_n_in);
    store64(c + 8, xin_n_adm);
    store64(c + 16, xin_n_rdy);
    store64(c + 24, xin_n_fin);
    store64(c + 32, xin_own());
    store64(c + 40, xin_n_fp);
    store64(c + 48, wadd(xin_n_wait, xin_n_ixw));
    store64(c + 56, xin_n_fwd);
    store64(c + 64, xsn_count(0));
    store64(c + 72, xsn_count(1));
    store64(c + 80, xin_n_pass);
    store64(c + 88, xin_n_nap);
    store64(c + 96, xin_acpu);
    store64(c + 112, xin_abusy);
    store64(c + 120, xin_n_ixa);
    if (xin_n_pass & 1023) == 0 {
        store64(c + 104, wsub(xo_faults(), xin_f0));
    }
    let k = 0;
    while k < 16 fuel 16 {
        store64(mem_sl(c, XIN_SSB, 128 + 8 * k, 8), xad_n_ref[k]);
        k = k + 1;
    }
    return 0;
}

// Admission's process: 1 when today's path decided record r's transaction
// before (xin_fwd_note) and its valid_before has not passed.
@span(r, XR_SZ) fn xin_fwd_has(r: u64) -> u64 {
    if (xr_flags(r) & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) {
        return 0;
    }
    let k = load64(r + XR_REPLAY) | 1;
    let h = (k >> 48) & XIN_FWM;
    if xin_fwk[h] == k && xin_fwv[h] > xad_now {
        return 1;
    }
    return 0;
}

// Admission's process: record r refused for a reason its worker sends to
// today's path (pl_admit may take it into the mempool, as a general record
// the leader pools): its transaction remembered, so a repeat goes there
// again instead of being admitted beside it here.
@span(r, XR_SZ) fn xin_fwd_note(r: u64) -> u64 {
    if xin_role != 3 {
        return 0;
    }
    let fl = xr_flags(r);
    let code = (fl >> 8) & 255;
    if (fl & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) || code == 0 || code == XAD_R_DUP || code == XAD_R_FULL || code == XIN_R_INCL {
        return 0;
    }
    let k = load64(r + XR_REPLAY) | 1;
    let h = (k >> 48) & XIN_FWM;
    xin_fwk[h] = k;
    xin_fwv[h] = load64(r + XR_VB);
    return 0;
}

// ---- the leader with admission in its own process ------------------------------

// node_intake's step (xin_drain) in the consensus process: the facts
// (chain and gas constants for the workers, the head for admission, the
// token policies again at a new head), admission's asks filled, the
// general records pooled from the mempool (its own slots) and queued for
// the leader, admission's ready refs moved onto the leader's queue and the
// finalized ones sent back (xe_src_adm.tl xsa_pump, each A ref's sender's
// balance refreshed first), the stats line. What it did.
fn xin_lstep() -> u64 {
    if xin_popd == 0 {
        xin_popd = 1;
        xin_pop_tables();
        if xo_stack(XO_STKF) != 0 {
            return 0;
        }
        xin_f0 = xo_faults();
        xin_fs = xin_f0;
    }
    let f0 = xo_faults();
    xin_lstep_n = wadd(xin_lstep_n, 1);
    xin_pub_facts();
    xin_lhead();
    let total = xin_lfill();
    let m = 0;
    while m < 16 fuel 16 {
        let k = xin_mfeed();
        total = wadd(total, k);
        if k < 255 {
            break;
        }
        m = m + 1;
    }
    total = wadd(total, xin_lready());
    total = wadd(total, xsa_pump());
    xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
    let now = imp_now_ms();
    if now >= xin_said {
        xin_said = wadd(now, 1000);
        xin_lstats();
        xin_lalive();
    }
    return total;
}

// The leader: its head's facts on the control page (timestamp, gas limit,
// number) when they changed, and the token policies read again at a new
// number.
fn xin_lhead() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    let gl = load64(imp_env_m() + BE_GAS_LIMIT);
    if gl == 0 {
        gl = 18446744073709551615;
    }
    let ts = load64(imp_env_m() + BE_TIMESTAMP);
    let num = load64(imp_env_m() + BE_NUMBER);
    let c = xin_ctlp();
    let v = load64(c + XIN_C_HEAD);
    if v != 0 && load64(c + XIN_C_HEAD + 8) == ts && load64(c + XIN_C_HEAD + 16) == gl && load64(c + XIN_C_HEAD + 24) == num {
        return 0;
    }
    store64(c + XIN_C_HEAD, wadd(v | 1, 0));
    store64(c + XIN_C_HEAD + 8, ts);
    store64(c + XIN_C_HEAD + 16, gl);
    store64(c + XIN_C_HEAD + 24, num);
    store64(c + XIN_C_HEAD, wadd(v | 1, 1));
    if v == 0 {
        // the two tokens admission's columns fix (pathUSD, AlphaUSD) in the
        // table from the start, so their transfers are hot from the first
        // record rather than after admission asked
        let t = bufaddr(xin_fma);
        store8(t, 0x20);
        store8(t + 1, 0xc0);
        xsn_tok_add(t);
        store8(t + 19, 1);
        xsn_tok_add(t);
        store8(t, 0xfe);
        store8(t + 1, 0xec);
        store8(t + 19, 0);
    }
    if num != xin_lhd {
        xin_lhd = num;
        xsn_tok_refresh();
    }
    return 1;
}

// The leader: admission's asks (balances by account index, token
// policies) filled from the state. How many.
fn xin_lfill() -> u64 {
    let t = 0;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, xin_lfill1(j));
        j = j + 1;
    }
    return t;
}

// Shard j's asks.
fn xin_lfill1(j: u64) -> u64 {
    if j >= XIN_KMAX {
        return 0;
    }
    let c = xq_cons(xin_rqqs[j], 42);
    let f = xq_peek(c, XIN_RQN);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let j = 0;
    while j < n && j < XIN_RQN fuel XIN_RQN {
        let e = xq_at(c, f, j, XSN_RQE);
        let w = load64(e);
        let a = mem_sl(e, XSN_RQE, 8, 20);
        if (w & 255) == XSN_RK_BAL {
            xsn_bal_fill(w >> 8, a, xin_lhd, 0);
        } else if (w & 255) == XSN_RK_TOK {
            xsn_tok_add(a);
        }
        j = j + 1;
    }
    xq_rel(c, f, n);
    // the shard told (a ring of its may wait for these cells): the count,
    // then a wake if it sleeps
    let fs = mem_sl(xin_ctlp(), 4096, XIN_C_FS + 8 * j, 8);
    store64(fs, wadd(load64(fs), 1));
    xin_kick(j, XIN_W_LEAD);
    return n;
}

// The leader: its own general refs (xin_mfeed's) onto its queue.
fn xin_lready() -> u64 {
    let t = bufaddr(xin_tmp4);
    let k = 0;
    while k < XIN_QN fuel XIN_QN {
        if xe_adm_pop(mem_sl(t, 8, 0, 4), 1) != 1 {
            break;
        }
        xsa_lpush(xe_ld32(t));
        k = k + 1;
    }
    return k;
}

// The leader: 1 when ref r is one of its own general records (pooled and
// freed here), not admission's process's.
@total fn xin_lown(r: u64) -> u64 {
    if xin_role == 1 && xin_aon == 1 && r >= XIN_ALO {
        return 1;
    }
    return 0;
}

// The leader: its own general ref r freed (finalized or dropped).
fn xin_lfree(r: u64) -> u64 {
    if xe_adm_drop(r & XAD_PMK) == 0 {
        xin_lfin = wadd(xin_lfin, 1);
    }
    return 0;
}

// The leader, before admission's ref r goes back on the fin ring: its
// sender's balance cell read again (once a step a sender), so admission
// never frees the pending debit of a transaction whose block the cell
// does not show yet.
fn xin_lref(r: u64) -> u64 {
    if xin_role != 1 || xin_aon != 1 || r >= XIN_ALO {
        return 0;
    }
    // the sender's index in admission's account index (shared, its one
    // writer admission's process; a reader here is safe): not the
    // record's XR_IDX, which TL_XE=3's x3_prep overwrites with its own
    // index. A sender admission admitted is in the index's cells (one in
    // its stash has no cell and goes today's path).
    let x = xe_src_rec(r);
    let si = xai_find(x + XR_SENDER);
    if si >= XAD_NOIX {
        return 0;
    }
    let h = si & 4095;
    if xin_rfk[h] == wadd(si, 1) && xin_rfs[h] == xin_lstep_n {
        return 0;
    }
    xin_rfk[h] = wadd(si, 1);
    xin_rfs[h] = xin_lstep_n;
    xsn_bal_fill(si, x + XR_SENDER, xin_lhd, 1);
    return 1;
}

// The leader, at a seal (xe_pipe.tl xe_fin_keep): the seen values of the
// block's transactions admission admitted, for its seen checks.
@span(refs, n * 4) fn xin_lsealed(refs: u64, n: u64) -> u64 {
    if xin_role != 1 || xin_aon != 1 {
        return 0;
    }
    let now = 0;
    if imp_env != 0 {
        now = load64(imp_env_m() + BE_TIMESTAMP);
    }
    let i = 0;
    while i < n && i < XIN_QN fuel XIN_QN {
        let r = xe_ld32(refs + i * 4) & XAD_PMK;
        if r < XIN_ALO {
            let x = xe_src_rec(r);
            if (xr_flags(x) & XR_F_SENDER) != 0 {
                xsn_kv_put(XSN_T_SEEN, x + XR_SEEN, load64(x + XR_VB), now);
            }
        }
        i = i + 1;
    }
    return 0;
}

// The leader: its head's timestamp (s), 0 before it has one.
fn xin_lts() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    return load64(imp_env_m() + BE_TIMESTAMP);
}

// The leader: admission's ref r back on its queue (its block not
// finalized): its seen value, if put, taken back.
fn xin_lback(r: u64) -> u64 {
    if xin_role != 1 || xin_aon != 1 || r >= XIN_ALO {
        return 0;
    }
    let x = xe_src_rec(r);
    if (xr_flags(x) & XR_F_SENDER) != 0 {
        xsn_kv_del(XSN_T_SEEN, x + XR_SEEN);
    }
    return 0;
}

// The leader, once a second: admission's process still runs (it is this
// process's child); the node stops when it died, its intake gone.
var xin_m_dead: [u8; 48] = "node: xin admission process died, status ";
fn xin_lalive() -> u64 {
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let pid = xin_apids[j];
        if pid != 0 && xo_wait4(pid, 1) == pid {
            na_eputs(bufaddr(xin_m_dead), 41);
            na_enum(xo_wstat);
            na_eput(10);
            na_eflush();
            rt_fatal(97);
        }
        j = j + 1;
    }
    return 0;
}
