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
// "result"}, rpc_one's bytes); already pending (XadRej.Dup) or the pool
// full (XadRej.Full), rpc_one's error ("already known" -32000, "txpool is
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
// Admission runs in a process of its own by default (TL_XE_ADM_PROC=0 keeps
// it in the consensus process, the old path): it moves admission into a
// process of its own (role XIN_RAP), forked once from the consensus process
// right after the front workers (so it holds their eventfds and ring header
// to wake them) and, like them, without the node's state
// (node/val_harness.tl vh_fork_idle): a worker's answer then waits for
// admission alone, not for the leader's next step between its proposals.
// It owns the worker rings' consumer ends, the ready ring's producer end
// and the fin ring's consumer end, and pool slots 0 .. xin_alo (the pool's
// slots, xe_adm_cap(), less XIN_GEN)
// (and footprint slots below XIN_FPA); the consensus process keeps the top
// XIN_GEN slots for the general records it pools from its mempool (xe_adm.tl
// xe_adm_part: two admissions over one slab, never the same slot) and frees
// those itself. Admission's state reads come from what the leader publishes
// (src-tl/xe/xe_seam_node.tl's caches: balances by account index, token
// policies; its head's facts on the
// control page): a record whose sender's balance is not published yet waits
// in its ring (later records of that worker behind it) and the leader fills
// it at its next step, asked on a request ring; the leader refreshes each
// finalized ref's sender before it gives the ref back, marking it finalized
// (XIN_FINC) so admission puts its seen value in its own seen table as it
// frees it (xin_fins). A transaction today's
// path decided before (refused here for a reason pl_admit may not share) goes
// there again (XadRej.Fwd), so its answer stays pl_admit's. The head's facts the hot shape takes
// (chain id, gas constants) go from admission to the workers on a shared
// page (xin_ctl, a version word odd while written), with admission's
// pooled count at offset 40.
//
// TL_XE_ADM_K=K (1..8, with TL_XE_ADM_PROC=1) splits admission into K
// processes by sender (snd_part): each front worker has a ring and arena
// per shard and puts a record on its sender's shard's (shard 0 without a
// sender); each shard has its own pool slots (xin_plo), ready, fin and
// request rings, seen table and stats words (xin_sso); the leader drains
// the ready rings in turn and sends each ref back to the shard whose slots
// hold it. The account index keeps one writer, shard 0: the other shards
// find, and ask shard 0 to insert an address they miss (xe_seam_node.tl xsn_ixget), the
// record parked until it answered, as for a balance. With K = 1 everything
// is as above (docs/engine/admission_shards.md).

@deterministic;

const XIN_N = 4096;            // ring entries per worker (XR records)
const XIN_NM = 4095;
const XIN_AB = 16777216;       // arena bytes per worker
const XIN_AM = 16777215;
const XIN_FEE_FLOOR = 600000000; // the pool's minimum fee cap (node/rpc_pool.tl PL_FEE_FLOOR)
const XIN_RA = 2;              // the consensus process's role (admission, the leader)
const XIN_RF = 16;             // front worker s's role: XIN_RF + s
const XIN_RAWS = 2048;         // a staged raw transaction's room (XFE_MAXRAW)
const XIN_RAWB = 524288;       // XFE_B * XIN_RAWS
const XIN_MFB = 4194304;       // a worker's mempool-file read buffer (xin_mf_step)
const XIN_MFL = 8192;          // a mempool-file line's most bytes (longer ones dropped)
const XIN_IDB = 262144;        // XIN_N * XFE_IDMAX
const XIN_ANS = 4096;          // an answer's room
const XIN_QN = XAD_PMAX;       // the ready and fin rings' u32 refs at most (xin_qn: the pool's slots, a power of two)
const XIN_RAP = 3;             // admission's own process's role (TL_XE_ADM_PROC=1)
const XIN_GEN = 16384;         // with it: the pool slots the consensus process keeps for general records (the top ones; xin_gen)
const XIN_FPA = 8192;          // and the footprint slots admission's process takes (the rest are the consensus process's)
const XIN_RQN = 16384;         // the request ring's entries (xe_seam_node.tl XSN_RQE bytes each)
const XIN_C_HEAD = 512;        // control page: the leader's head facts: seq @512, timestamp @520, gas limit @528, number @536, per-tx gas cap @544, base fee @552
const XIN_C_A = 2560;          // admission's process's counters (its own lines): 16 words
const XIN_C_AR = 2688;         // and its refusals by code: 16 words
const XIN_C_NAP = 4088;        // a word nobody writes: admission's process sleeps on it (a timed wait)
const XIN_ASPIN = 64;          // passes that found nothing before it sleeps
const XIN_ANAP = 50000;        // its sleep (ns): the longest a published record waits for it when busy lately
const XIN_AIDLE = 2048;        // passes in a row with nothing after which it sleeps XIN_ANAPL instead
const XIN_ANAPL = 1000000;     // (an idle node's admission wakes 1,000 times a second, not 20,000)
const XIN_C_S = 2048;          // control page: admission shard j's own line @2048 + 64 j: its own pooled refs @8
const XIN_KMAX = 8;            // admission shards at most (TL_XE_ADM_K)
const XIN_PAIRS = 64;          // front workers times shards at most (their rings and arenas)
const XIN_RAS = 48;            // admission shard j >= 1's role: XIN_RAS + j (shard 0's is XIN_RAP)
const XIN_ABMIN = 4194304;     // with K shards, each ring's arena: XIN_AB / K rounded to a power of two, at least this
const XIN_IXN = 4096;          // shard j >= 1's index asks to shard 0: ring entries (seq @0, address @8)
const XIN_C_IX = 2880;         // shard 0's line: shard j's index asks answered up to its seq @2880 + 8 j
const XIN_C_IXA = 2944;        // and its index asks answered (a shard's own: asks sent, XIN_SSB's @288)
const XIN_IXC = 1024;          // a shard's index asks remembered (direct-mapped)
const XIN_SSB = 512;           // the shard stats page: shard j's block @512 j: counters @0 (16 words), refusals @128 (16), seen @256 (2), sx @272, dgive @280, index asks @288
const XIN_FWN = 65536;         // admission's process: transactions it sent today's path (direct-mapped)
const XIN_FWM = 65535;
const XIN_FINC = 2147483648;   // a fin ring word's bit 31: its ref was finalized (included), else dropped (refs < 2^19, XAD_PMAX)
const XIN_C_AS = 2816;         // control page: admission's process's seen cells put, overwritten early (2 words)
const XIN_C_SX = 2832;         // and the records it sent today's path for a seen value it could not know
const XIN_C_DG = 2840;         // and its pool slots given back twice (xe_adm_dgive)
const XIN_WN = 4096;           // admission's process: records parked waiting for a balance (a copy each, with its raw bytes)
const XIN_WNM = 4095;
const XIN_WRB = 1048576;       // XIN_WN * XR_SZ
const XIN_WXB = 2097152;       // XIN_WN * XAD_RAWC
const XIN_WBM = 16383;         // its sender buckets (XIN_WBM + 1)
const XIN_WGAP = 100000;       // ns between its walks over the parked records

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
// The pool's size (xe_seam_node.tl xe_adm_size, chosen in xin_init before
// any fork, so every role holds the same values).
var xin_cap: u64;              // the pool's slots
var xin_qn: u64;               // the ready and fin rings' entries: the power of two at least xin_cap
var xin_alo: u64;              // xin_cap - xin_gen: refs below are admission's process's (with xin_aon)
var xin_gen: u64;              // the general slots: XIN_GEN, or fewer with TL_XE_GEN=<slots> (a test's)
var xin_full: u64;             // xin_cap - XIN_N: xin_full_at()
var xin_mff: u64;              // the mempool file's workers' threshold (xin_mf_line): xin_full, or a ring short of full a worker (xin_init)
var xin_k_mfg: [u8; 16] = "TL_XE_MF_GAP=";
var xin_k_xs: [u8; 16] = "TL_XE_S=";
var xin_fullt: u64;            // TL_XE_FULL_T=<n> (a test's; 0 off): admission refuses a ring's record as a full pool when n divides its hash's first byte
var xin_k_fullt: [u8; 16] = "TL_XE_FULL_T=";
var xin_ctl: u64;              // 4096 shared bytes: version, chain, gtx, gzero, gfloor, pooled
// This process's role: None until it takes one, then Lead (admission and
// the leader; only the leader when xin_aon), Worker (a front worker) or Adm
// (admission's own process, from whatever the forking process held). Set
// once at a role's start; * -> None is the intake reference check's reset
// (src-tl/tests/refck_xein.tl rfxi_role), which plays every role in one
// process.
machine XinRole {
    None, Lead = 1, Worker = 2, Adm = 3;
    None -> Lead | Worker;
    * -> Adm;
    * -> None;
}
var xin_role: XinRole;
var xin_aon: u64;              // 1: admission in a process of its own (the default; TL_XE_ADM_PROC=0 clears it)
var xin_apid: u64;             // its pid (the consensus process's)
var xin_rqq: u64;              // the request ring (admission -> the leader)
var xin_k_ap: [u8; 16] = "TL_XE_ADM_PROC=";
var xin_k_cpu: [u8; 16] = "TL_XE_ADM_CPU=";
var xin_k_sb: [u8; 16] = "TL_XE_SEEN_SB=";   // a test's: the seen cache's buckets (xe_seam_node.tl xsn_ap_map)
var xin_k_gen: [u8; 16] = "TL_XE_GEN=";      // a test's: fewer general slots than XIN_GEN (tests/xe/gen.sh)
var xin_ahd: [u64; 4];         // admission's process: the head facts it took (seq, timestamp, gas limit, number)
var xin_aidle: u64;            // passes in a row that found nothing
var xin_aj: u64;               // admission's process: its shard (0 .. xin_ak - 1)
var xin_n_ixa: u64;            // index asks answered (shard 0; the others' sent: xe_seam_node.tl xsn_n_ixa)
var xin_n_wait: u64;           // passes a ring waited for a balance (the parked table full), records sent today's path again (XadRej.Fwd), passes, sleeps
var xin_n_fwd: u64;
var xin_n_pass: u64;
var xin_n_nap: u64;
var xin_acpu: u64;             // the CPU it pinned itself to + 1 (0: none)
var xin_fwk: [u64; 65536];     // its forwarded transactions: replay key | 1, valid_before
var xin_fwv: [u64; 65536];
var xin_lfin: u64;             // the leader: its own general refs freed (with 3)
var xin_lstep_n: u64;          // its steps
var xin_lhd: u64;              // the head number it last published
var xin_rfk: [u64; 32768];     // its refreshes this step: step << 24 | account idx + 1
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
var xin_mfo: [u64; 4096];      // per position: its mempool-file line's file offset + 1 (0: not a line's)
var xin_mfn: [u64; 4096];      // and that line's bytes (its line end included)
var xin_fsh: [u8; 256];        // a flush's records' shards (XFE_B)
var xin_hc: [u64; 4096];       // staged requests in staging order: connection, position
var xin_hp: [u64; 4096];
var xin_hh: u64;
@capacity(XIN_N, full) var xin_hn: u64;
var xin_bc: [u64; 4096];       // decided requests held behind a parked record (their own, or their connection's first): connection, position
var xin_bp: [u64; 4096];
@capacity(XIN_N, drop) var xin_nheld: u64;
var xin_n_stale: u64;          // listed positions found freed (never; xin_fw_answers)
enum XinHeld {
    No, // not on the held list
    Held, // decided, held behind a parked record (on the held list)
}
var xin_bk: [XinHeld; 4096];   // per position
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
var xin_n_mp: u64;             // general records pooled from the mempool (xin_mfeed: the stats line's mp, cumulative); xin_n_big: never proposable ones (empty or over XBG_MAX: an alert); xin_n_fp: footprints kept
var xin_n_big: u64;
var xin_n_fp: u64;
var xin_mq: u64;               // the mempool ring position fed up to (xin_mfeed)
var xin_fb: [u8; 1024];        // a pass's pooled refs (u32 each), for xe_adm_fps
var xin_wr: [u8; 1048576];     // admission's process: parked records (XR_SZ each), their raw bytes (XAD_RAWC each)
var xin_wx: [u8; 2097152];
var xin_wsv: [u64; 4096];      // per slot: its worker + 1 (0: free), its ring position
var xin_wpv: [u64; 4096];
var xin_wo: [u64; 4096];       // the parked slots in arrival order
@capacity(XIN_WN, full) var xin_wn: u64;
var xin_wfs: [u64; 4096];      // the free slots (a stack, filled at the first park)
@capacity(XIN_WN, drop) var xin_wfn: u64;
enum XinWini {
    No, // the parked table's free stack not filled yet
    Yes, // filled (the first park)
}
var xin_wini: XinWini;
var xin_wb: [u64; 16384];      // parked records per sender bucket
var xin_wbs: [u64; 16384];     // per bucket: the walk that found a record of it still waiting
var xin_ww: u64;               // walks, the last one's time (ns)
var xin_wt: u64;
var xin_n_park: u64;           // records parked
var xin_mrec: [u8; 256];       // the record xin_mfeed builds (XR_SZ)
var xin_now0: u64;
var xin_k_src: [u8; 16] = "TL_XE_SRC=";
var xin_k_acc: [u8; 16] = "TL_XE_ACCTS=";
var xin_f0: u64;               // this process's page faults when its role started (xo_faults)
var xin_fs: u64;               // admission's faults at the last stats line
var xin_fx: u64;               // faults inside xe's own calls (a worker's flushes; admission's drains)
var xin_fxs: u64;              // admission's xin_fx at the last stats line
const XIN_C_FLT = 1024;        // control page: worker s's page faults since its role started @1024 + 64 s, inside its flushes @+8, listed positions found freed @+16

// Admission's and the leader's tables (xe_adm.tl, xe_src_adm.tl: ~37 MiB
// of private globals; the pending and debit tables are touched at random,
// so all of them end up resident anyway): every page written once now (each
// element rewritten with its own value (xor a run-time 0), one per 4 KiB, then the last), so
// their first touches happen here and not in admission's loop. xin_z is
// 0 at run time, a value the compiler cannot fold, so the stores stay.
var xin_z: u64;
var xin_popd: u64;             // 1 once xin_pop_tables ran (the first drain)
@insns(237179)
fn xin_pop_tables() -> u64 {
    // the pending and debit tables: the homes in use and a probe run past
    // the last (xe_adm.tl xad_hm: the pool's size picks them)
    let e = 2 * ((xad_hmp & XAD_PTM) + 1 + XAD_PCAP);
    let i = 0;
    while i < e && i < XAD_PTW fuel XIN_MFL {
        xad_pt[i] = xad_pt[i] ^ xin_z;
        i = i + 512;
    }
    e = 4 * ((xad_hmd & XAD_DTM) + 1 + XAD_PCAP);
    i = 0;
    while i < e && i < XAD_DTW fuel 16384 {
        xad_dt[i] = xad_dt[i] ^ xin_z;
        i = i + 512;
    }
    // per pool slot: the pool's slots; the rings: their mask's
    e = xe_adm_cap();
    i = 0;
    while i < e && i < XAD_PMAX fuel 1024 {
        xad_fs[i] = xad_fs[i] ^ xin_z;
        xad_live[i] = xad_live[i] ^ xin_z;
        xad_nlo[i] = xad_nlo[i] ^ xin_z;
        xad_nhi[i] = xad_nhi[i] ^ xin_z;
        xad_fpr[i] = xad_fpr[i] ^ xin_z;
        i = i + 512;
    }
    e = (xe_adm_qmk() & XAD_PMK) + 1;
    i = 0;
    while i < e && i < XAD_PMAX fuel 1024 {
        xad_rdq[i] = xad_rdq[i] ^ xin_z;
        xad_lq[i] = xad_lq[i] ^ xin_z;

        i = i + 512;
    }
    i = 0;
    while i < 16384 fuel 16384 {
        xad_fps[i] = xad_fps[i] ^ xin_z;
        i = i + 512;
    }
    xad_fps[16383] = xad_fps[16383] ^ xin_z;
    return 0;
}

// The leader's own tables (xe_src_adm.tl xsa_*), written once as xin_pop_tables does.
fn xin_pop_leader() -> u64 {
    let e = xe_adm_cap();
    let i = 0;
    while i < e && i < XAD_PMAX fuel 1024 {
        xsa_pr[i] = xsa_pr[i] ^ xin_z;
        i = i + 512;
    }
    e = (xe_adm_qmk() & XAD_PMK) + 1;
    i = 0;
    while i < e && i < XAD_PMAX fuel 1024 {
        xsa_q[i] = xsa_q[i] ^ xin_z;
        i = i + 512;
    }
    e = xe_adm_cap();
    i = 0;
    while i < e && i < XAD_PMAX fuel 128 {
        xsa_st[i] = xsa_st[i] ^ (xin_z & 255);
        xsa_try[i] = xsa_try[i] ^ (xin_z & 255);
        i = i + 4096;
    }
    return 0;
}

// Admission's account cap: TL_XE_ACCTS rounded up to a power of two, at
// least 1,024 and at most half of XAI_CAPMAX; unset: 1,048,576. The account
// index (xe_aix.tl) gets twice as many cells. An account past the cap has
// no index, so its transactions run in the general segment (x3_why 67):
// at 131,072 bloat1gf public-mix at 40k offered left 597k of 826k
// transactions general, at 1,048,576 about 1,000 (xe over disk3: cold tx/s
// 9,802 -> 15,886 / 15,702), for ~150 MB more peak RSS than 262,144
// (docs/EXEC_ENGINE.md, the regions a cap sizes).
fn xin_acap() -> u64 {
    let want = imp_env(bufaddr(xin_k_acc), 12, 0);
    if want == 0 {
        return 1048576;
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
// A batch request (a JSON array of hot calls, xin_fw_tryb) some of whose
// verdicts send it on today's path: its decided calls' verdicts kept in a
// slot (XIN_BSE bytes a call: kind @0, 1 admitted, 2 already known, 3 the
// pool full, 4 included, 0 today's path's; the tx hash @8) until it is
// answered, which rfr_dispatch then answers through xin_bov (armed: xin_bsa
// the slot + 1, xin_bsi the next call; xin_bsu a slot's calls, 0 free).
const XIN_BSN = 16;
const XIN_BSE = 40;
const XIN_BSV = 163840;          // XIN_BSN * XFE_B * XIN_BSE
var xin_bsv: [u8; 163840];
var xin_bsu: [u64; 16];
var xin_bsa: u64;
var xin_bsi: u64;
var xin_n_bat: u64;              // batch requests staged

// ---- setup ---------------------------------------------------------------

// The pool size xe_adm_size chose and why, logged once (node only: the
// offline builder links xe_seam_node.tl without the node's log).
fn xin_pool_say() -> u64 {
    let n = xsn_pn;
    let why = xsn_pwhy;
    let rate = xsn_prv;
    na_eputs(bufaddr(xsn_m_pool), 20);
    na_enum(n);
    na_eputs(bufaddr(xsn_m_by), 4);
    if why == XsnPw.Rate {
        na_eputs(bufaddr(xsn_m_w1), 4);
    } else if why == XsnPw.Mem {
        na_eputs(bufaddr(xsn_m_w2), 6);
    } else if why == XsnPw.Env {
        na_eputs(bufaddr(xsn_m_w3), 10);
    } else {
        na_eputs(bufaddr(xsn_m_w0), 5);
    }
    na_eputs(bufaddr(xsn_m_rate), 6);
    na_enum(rate);
    na_eputs(bufaddr(xsn_m_mem), 12);
    na_enum(xsn_pmem);
    na_eputs(bufaddr(xsn_m_mb), 9);
    na_enum(n * XAD_SLOTB / 1048576);
    na_eput(10);
    na_eflush();
    return 0;
}

// xe's regions planned and mapped (xe_mem.tl: one mapping, before any fork):
// the account index (acap accounts), admission's pool, n front workers'
// staging, xe's key table and write-set ring. 0, or 1.
fn xin_map(n: u64, acap: u64, kcap: u64, wcap: u64) -> u64 {
    xe_adm_size();
    xin_pool_say();
    if acap > XAI_CAPMAX / 2 {
        return 1;
    }
    if xai_plan(2 * acap) != 0 || xe_adm_plan() != 0 || xe_fe_plan(n) != 0 || xs_plan(kcap, wcap) != 0 || xm_open(XO_POP) != 0 || xai_init(acap, wadd(imp_now_us(), 7)) != 0 {
        return 1;
    }
    return 0;
}

// xe over disk3's phase 2 (TL_XE_D3P2=1, node/state_disk3_xe.tl
// d3_xe_p2_start, from xe/xe_nst_d3.tl xn_p2_regions): xe's regions mapped
// before the store opens, so its stager and r3's workers fork over them,
// sized for the most front workers xin_init takes (16), and xe's key table
// and ring this process's (xs_open). xin_init then uses them as mapped. 1
// when they are (now or before), 0 when they cannot be.
// whether xin_premap mapped them
machine XinPre {
    No, Yes;
    No -> Yes;
}
var xin_pre: XinPre;
// Phase 2's key table and write-set ring: every pending block's whole write
// set goes through them (a block's entries and kids live until the stager
// and r3 are past it, node/state_disk3_xe.tl d3e_p2_release), where phase 1's
// hold only the front's footprints (xe_fp.tl XFP_KCAP, XFP_WCAP: 16,384
// entries were a few hundred transactions). The key table as large as the
// general tier's tip (xe_gw_d3.tl XG_KMAX).
const XIN_P2_KCAP = 1048576;
const XIN_P2_WCAP = 1048576;
fn xin_premap() -> u64 {
    if xin_pre == XinPre.Yes {
        return 1;
    }
    if xin_on != 0 || xin_map(16, xin_acap(), XIN_P2_KCAP, XIN_P2_WCAP) != 0 {
        return 0;
    }
    if xs_open(XIN_P2_KCAP, XIN_P2_WCAP) != 0 {
        return 0;
    }
    xin_pre = XinPre.Yes;
    return 1;
}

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
    if imp_env(bufaddr(xin_k_ap), 15, 1) != 0 {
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
        // every worker's rings to every shard: at most XIN_PAIRS
        if kk * n > XIN_PAIRS {
            kk = XIN_PAIRS / n;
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
    if xin_pre == XinPre.No && xin_map(n, acap, XFP_KCAP, XFP_WCAP) != 0 {
        return 0;
    }
    // the pool's size (xe_adm_plan chose it): the split, the rings, the
    // workers' threshold
    let pn = xe_adm_size();
    if pn < XIN_GEN + XIN_N || pn > XAD_PMAX {
        return 0;
    }
    xin_cap = pn;
    // the general slots: TL_XE_GEN lowers them (a test's, so a few dozen
    // general transactions go past them), never raises them
    let g = imp_env(bufaddr(xin_k_gen), 10, XIN_GEN);
    if g == 0 || g > XIN_GEN {
        g = XIN_GEN;
    }
    xin_gen = g;
    xin_alo = pn - g;
    xin_full = pn - XIN_N;
    // The mempool file's workers stop staging at xin_mff (xin_mf_line):
    // xin_full, or with TL_XE_MF_GAP=1 or TL_XE_S=1 (read once here, before
    // the workers fork) (n + 3) XIN_N short of full: room for each worker's
    // undecided records (up to XIN_N each) and what one admission step
    // decides before it publishes the pooled count (xin_astep: xin_wretry's
    // parked records, then the rings' runs). At one ring's gap a saturated
    // pool refused the overflow (XadRej.Full): n4 at RATE 300000 (live
    // ~506k of 524,288 slots) refused 177 to 7,783 a validator a run. With
    // this gap it still refused 0 to 3 a run (Dec 15 2026, cause not found);
    // xin_mf_redo forwards such a line to today's path, so none is lost.
    xin_mff = xin_full;
    if (imp_env(bufaddr(xin_k_mfg), 13, 0) == 1 || imp_env(bufaddr(xin_k_xs), 8, 0) == 1) && n <= 16 && pn > wadd(XIN_GEN, wmul(n + 3, XIN_N)) {
        xin_mff = wsub(pn, wmul(n + 3, XIN_N));
    }
    xin_fullt = imp_env(bufaddr(xin_k_fullt), 13, 0);
    xin_qn = xad_p2m(pn) + 1;
    xs_open(XFP_KCAP, XFP_WCAP);
    xbg_init();                    // the general tier's raw bytes over a slot (xe_src.tl's big store), before any fork
    xin_ctl = nd_mmap_shared(4096);
    xin_sst = nd_mmap_shared(4096);
    // per shard: nobody sleeps on these (each side polls them in its
    // loop): no fence in their publish or release, so the leader's calls
    // stay allocation-free
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let ar = xin_arole(j);
        let rq = xq_new(xin_qn, 4, ar, XIN_RA, XQ_O_NOFENCE);
        let fq = xq_new(xin_qn, 4, XIN_RA, ar, XQ_O_NOFENCE);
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
        if xsn_ap_map(acap, xin_rqq, imp_env(bufaddr(xin_k_sb), 14, 0)) != 0 {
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
    // worker s's ring and arena to each shard j: one loop over the pairs,
    // at most XIN_PAIRS (xin_ak was cut to fit), so the mappings keep a
    // proven bound
    let p = 0;
    let s = 0;
    let j2 = 0;
    while s < n && s < 16 && p < XIN_PAIRS fuel XIN_PAIRS {
        if j2 >= XIN_KMAX {
            return 0;
        }
        let ar2 = xin_arole(j2);
        let q = xq_new(XIN_N, XR_SZ, XIN_RF + s, ar2, 0);
        let a = xq_anew(xin_absz, XIN_RF + s, ar2, 0);
        if q == XQ_NONE || a == XQ_NONE {
            return 0;
        }
        xin_q[8 * s + j2] = q;
        xin_a[8 * s + j2] = a;
        p = p + 1;
        j2 = j2 + 1;
        if j2 >= xin_ak {
            j2 = 0;
            s = s + 1;
        }
    }
    if s < n {
        return 0;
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
// xin_alo split evenly, the last shard taking the remainder); its footprint
// slots likewise from XIN_FPA.
@total fn xin_plo(j: u64) -> u64 {
    if xin_ak == 0 || j >= xin_ak {
        return xin_alo;
    }
    return j * (xin_alo / xin_ak);
}

@total fn xin_fplo(j: u64) -> u64 {
    if xin_ak == 0 || j >= xin_ak {
        return XIN_FPA;
    }
    return j * (XIN_FPA / xin_ak);
}

// The shard owning pool slot r (one of admission's, below xin_alo).
@total fn xin_rsh(r: u64) -> u64 {
    if xin_ak <= 1 {
        return 0;
    }
    let w = xin_alo / xin_ak;
    if w == 0 {
        return 0;
    }
    let j = r / w;
    if j >= xin_ak {
        j = xin_ak - 1;
    }
    return j & 7;
}

// node/spv.tl spv_start (and xin_listen): 1 when xe's
// intake takes this validator's transactions: TL_XE_SRC=1 and the RPC on,
// no mempool process yet (TL_XE_SRC=0, the default for now: today's intake,
// and xe's pipeline on xe_src.tl's v0 feed).
fn xin_want() -> u64 {
    if vr_on == 1 && spv_role == SpvRole.Off && imp_env(bufaddr(xin_k_src), 10, 0) == 1 {
        return 1;
    }
    return 0;
}

// node/val_glue.tl's hook where the front workers would start (node/
// val_rpc.tl vr_listen's 1 << 33): with xe's intake, only their count, for
// xin_start to fork them after xe's rings; else vr_listen's as without it.
fn xin_listen() -> u64 {
    if xin_want() == 1 {
        // the leader (this process) and admission's process take a core
        // each on one L3 (lib/layout.tl) before the front workers are
        // counted on the rest
        ly_hot(LY_R_LEADER);
        if imp_env(bufaddr(xin_k_ap), 15, 1) != 0 {
            ly_hot(LY_R_ADM);
        }
        vr_fr_k = ly_use(LY_FRONT, imp_env(bufaddr(vr_k_rpcw), 8, ly_count(LY_FRONT)));
        vr_fr_pend = VrFrPend.Idle;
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
    // the node input's mempool file the workers' (xin_mf_take), before they fork
    xin_mf_take();
    flush();
    na_eflush();
    if vr_fr_n == 0 {
        // no RPC hold wait (node/rpc_fw.tl fw_hold, rfr_hold_ms, read by
        // the workers forked below): while the hold is on, a request xe's
        // intake does not take is refused "txpool is full" at once, before
        // decode, as a hot one is at admission's pool bound (xin_fw_try);
        // held, it stalled the connection's hot requests behind it, and a
        // transaction whose valid_before passed in the hold was refused
        // after it all the same
        if xin_on == 1 {
            rfr_hold_ms = 0;
        }
        // they read no state: forked without it (node/val_harness.tl)
        vh_fork_idle(1);
        vr_fr_n = rfr_start(vr_fr_k);
        if xin_aon == 1 && xin_on == 1 {
            // after the workers: it wakes them (their eventfds and ring
            // header), and it reads no state either
            xin_afork();
            ly_use(LY_ADM, 1);
        }
        vh_fork_idle(0);
    }
    // the leader on its own core from now on (lib/layout.tl; nothing when
    // there are too few cores): every worker forked later narrows itself
    // to the pool's CPUs (ly_child)
    ly_pin(LY_R_LEADER);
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
            // find and ask shard 0 (xe_seam_node.tl xsn_ixneed)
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
// process, pins itself (TL_XE_ADM_CPU=c: CPU c + j; else shard 0 the core
// lib/layout.tl reserved for it beside the leader's, and with too few cores
// for one, or another shard, the j-th role A's CPU in xe_topo.tl's table,
// XE_TOPO or its default, folded onto the CPUs this process may use; none
// when the table has no j-th A), builds its own generated code (as a front
// worker does: it forks before the node sets its up), takes its role, its
// pool slots, its rings, the leader's caches for its seams, and runs.
fn xin_achild(pp: u64, j: u64) -> ! {
    xo_pdeath(pp);
    let hc = LY_NONE;
    if j == 0 {
        hc = ly_hot_cpu(LY_R_ADM);
    }
    let c = imp_env(bufaddr(xin_k_cpu), 14, hc);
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
            let r = xn_rid(XnRole.Adm, j & 7);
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
    // not the pool slab (XM_R_RECS): the consensus process populated it at
    // xm_open, so admission's first touch of a slot is a minor fault, once,
    // and its share of the slab stays the slots it has used (a small pool
    // at a test's load, not the whole startup-sized slab)
    xm_attach((1 << XM_R_FP) | (1 << XM_R_AIX));
    xe_adm_open();
    xe_adm_tfix();
    // its own rings with the leader; shards but 0 only find in the account
    // index (shard 0 inserts, on their asks: xin_ixserve)
    xin_rq = xin_rqs[xin_aj];
    xin_fq = xin_fqs[xin_aj];
    xin_rqq = xin_rqqs[xin_aj];
    if xe_adm_part(xin_plo(xin_aj), xin_plo(xin_aj + 1), xin_fplo(xin_aj), xin_fplo(xin_aj + 1)) != 0 || xsn_ap_on() != 0 || xsn_ap_shard(xin_rqq, xin_aj, xin_ixq[xin_aj & 7]) != 0 {
        rt_fatal(97);
    }
    xin_role = XinRole.Adm;
    xin_sink = imp_env(bufaddr(xin_k_sink), 11, 0);
    xin_f0 = xo_faults();
    xin_fs = xin_f0;
    xin_aloop();
    return 0;
}

// Admission's process: passes until the consensus process is gone
// (PR_SET_PDEATHSIG); after XIN_ASPIN passes that found nothing, each
// further one waits XIN_ANAP first.
@input @run(report) fn xin_aloop() -> ! {
    let k = 0;
    while k < XQ_FUEL fuel XQ_FUEL {
        let n = xin_astep();
        if n == 0 {
            xin_aidle = wadd(xin_aidle, 1);
            if xin_aidle > XIN_ASPIN {
                // idle a while (XIN_AIDLE passes, ~0.1 s): longer naps
                let ns = XIN_ANAP;
                if xin_aidle > XIN_AIDLE {
                    ns = XIN_ANAPL;
                }
                xin_n_nap = wadd(xin_n_nap, 1);
                xo_wait(mem_sl(xin_ctlp(), 4096, XIN_C_NAP, 8), 0, ns);
            }
        } else {
            xin_aidle = 0;
        }
        k = k + 1;
    }
    exit(0);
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
    if xin_on != 1 || xin_role != XinRole.None {
        return 0;
    }
    xq_set_role(XIN_RA);
    xe_adm_open();
    xin_role = XinRole.Lead;
    if xin_aon == 1 {
        // the general records only: the top XIN_GEN slots (its role stays
        // 1, the leader's; xin_aon says admission runs elsewhere)
        if xe_adm_part(xin_alo, xin_cap, XIN_FPA, XFP_NS) != 0 {
            rt_fatal(97);
        }
    }
    xin_f0 = xo_faults();
    xin_fs = xin_f0;
    return 0;
}

// The leader's: 1 when admission feeds xe's pipeline (xe_src_adm.tl).
@insns(13)
@total fn xin_src_on() -> u64 {
    if xin_role == XinRole.Lead {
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

// The count from which a front worker answers a hot request "txpool is
// full" at once (xin_stage): when the control page's word at +40 is at
// least this. That word is xe_adm_pooled() of the process that admits hot
// records, rewritten after each of its steps, so it counts pool slots that
// process does not have free:
//   TL_XE_ADM_PROC=0 (admission in the consensus process): every pooled ref
//     of the one admission (hot records and the general records of
//     xin_mfeed) out of the pool's xin_cap slots;
//   admission's own process (the default): its pooled hot refs plus the
//     consensus process's XIN_GEN general slots, counted full whether used
//     or not (xe_adm_part leaves them off its free stack), out of xin_cap.
// So the threshold is xin_cap - XIN_N in both modes: a ring's worth of
// slots (XIN_N, a worker's records in flight) short of full; in admission's
// own process that is xin_cap - XIN_GEN - XIN_N of its own refs. 0 before
// xin_init sized the pool.
@insns(8)
@total fn xin_full_at() -> u64 {
    return xin_full;
}

// The pool's slots (0 before xin_init).
@insns(8)
@total fn xin_pool_cap() -> u64 {
    return xin_cap;
}

// Admission's pooled count as it last published it (the control page's
// word at +40: xin_full_at says what it counts).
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
    if xin_on != 1 || xin_role != XinRole.None || s >= xin_k || s >= 16 {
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
    xin_fy_n = imp_env(bufaddr(xin_k_fy), 13, 0);
    xin_fy_d = xin_fy_at(imp_env(bufaddr(xin_k_fyd), 14, 0));
    xin_role = XinRole.Worker;
    xin_f0 = xo_faults();
    return 0;
}

// TL_XE_FYIELD=n (off by default, read by each worker at its start): the
// workers 0 .. n - 1 sleep at the top of their loop while an r3 close is in
// flight (store/state_r3.tl sr3_fy_wait: the close word r3_close posts),
// at most XIN_FY_MAX a close, so r3's workers have the pool's CPUs while
// the leader, or a verifier's import, waits for the root.
// TL_XE_FYDEPTH=p (1 .. 100; off by default: every close): only while
// admission's pooled count (xin_pooled) is at least p% of xin_full_at, so a
// front with a shallow pool keeps admitting through the close and only a
// backlog of blocks the pool already holds pays for the r3 workers' CPUs.
const XIN_FY_MAX = 20000000;
var xin_k_fy: [u8; 16] = "TL_XE_FYIELD=";
var xin_k_fyd: [u8; 16] = "TL_XE_FYDEPTH=";
var xin_fy_n: u64;
var xin_fy_d: u64;                 // the pooled count it sleeps from (0: always)
var xin_fy_ns: u64;                // ns this worker slept through closes
var xin_fy_k: u64;                 // its sleeps
fn xin_fy() -> u64 {
    if xin_role != XinRole.Worker || xin_s >= xin_fy_n {
        return 0;
    }
    if xin_fy_d != 0 && xin_pooled() < xin_fy_d {
        return 0;
    }
    let ns = sr3_fy_wait(XIN_FY_MAX);
    if ns != 0 {
        xin_fy_ns = wadd(xin_fy_ns, ns);
        xin_fy_k = wadd(xin_fy_k, 1);
    }
    return 0;
}

// TL_XE_FYDEPTH's p as the pooled count xin_fy sleeps from: p% of
// xin_full_at, at least 1; 0 (always) for p 0 or over 100.
@total fn xin_fy_at(p: u64) -> u64 {
    if p == 0 || p > 100 {
        return 0;
    }
    let d = xin_full / 100 * p;
    if d == 0 {
        return 1;
    }
    return d;
}

// A front worker's loop (node/rpc_fw.tl fw_loop) each turn: TL_XE_FYIELD's
// sleep (xin_fy), then xin_busy.
fn xin_fyb() -> u64 {
    xin_fy();
    return xin_busy();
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

// The head's base intrinsic gas, gp(GP_TX), as a GasReady: 0 until the gas
// table is set (exec/gas.tl gas_set_fork; every schedule sets it). Only
// this function makes one (115), and the facts' base-gas store
// (xin_facts_gas) takes one only once its 0 is ruled out (116): a worker
// stages with the published facts, and a record staged with a zero base
// gas carries only the expiring nonce's part of its intrinsic gas, which
// TL_XE=3's kernel trusts and charges (the block's gas sum then differs
// from an import's: ImpErr.GasSum).
sealed GasReady = xin_gas_ready;
fn xin_gas_ready() -> GasReady {
    return gp(GP_TX);
}

// The base gas into admission's control slot c (its third word, between
// the sequence word's odd and even stores): a GasReady, so the facts never
// carry a base gas from before the gas table was set.
unitless xin_facts_gas "a store into the facts slot: its result is a status (0), not gas";
@span(c, 4096) fn xin_facts_gas(c: u64, gtx: GasReady) -> u64 {
    store64(c + 16, gtx);
    return 0;
}

// Admission: the chain id and gas constants of its head env.
@insns(104)
@refines(rfxi_ref_facts, rfxi_abs_intake) fn xin_pub_facts() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    let c = xin_ctlp();
    let chain = load64(imp_env_m() + BE_CHAIN_ID);
    let gtx = xin_gas_ready();
    let gz = gp(GP_TX_DATA_ZERO);
    let gf = gp(GP_TX_FLOOR_PER_TOKEN);
    // nothing until the head's gas table is set as well as its chain id: a
    // worker stages with these, and a record staged with a zero base gas
    // carries only the expiring nonce's part of its intrinsic gas, which
    // TL_XE=3's kernel trusts and charges (the block's gas sum then differs
    // from an import's: ImpErr.GasSum). Until then every request takes today's
    // path (xe_fe without the chain id takes none).
    if chain == 0 || gtx == 0 || gz == 0 || (load64(c + 8) == chain && load64(c + 16) == gtx && load64(c + 24) == gz && load64(c + 32) == gf) {
        return 0;
    }
    let v = load64(c);
    store64(c, wadd(v, 1) | 1);
    store64(c + 8, chain);
    xin_facts_gas(c, gtx);
    store64(c + 24, gz);
    store64(c + 32, gf);
    store64(c, wadd(v | 1, 1));
    return 0;
}

// A worker: the facts into xe_fe when they changed.
@insns(68)
@refines(rfxi_ref_facts, rfxi_abs_intake) fn xin_take_facts() -> u64 {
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
    if xin_role != XinRole.Worker || xin_s >= 16 {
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
    if xe_fe_isarr(mem_sl(fw_ibuf(c), FW_IB, he, clen), clen) == 1 {
        return xin_fw_tryb(c, he, clen);
    }
    if xe_fe_count() >= XFE_B {
        xin_fw_flush();
    }
    let i = xe_fe_count();
    if i >= XFE_B {
        return 0;
    }
    let st = xe_fe_stage(mem_sl(fw_ibuf(c), FW_IB, pos, n), n, mem_sl(xin_rawm(), XIN_RAWB, i * XIN_RAWS, XIN_RAWS), XIN_RAWS);
    if st != XfeStat.Ok {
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
    if xin_wpooled() >= xin_full_at() {
        // admission's pool nearly full: "txpool is full" at once, no hold
        hd_copy(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), mem_sl(xe_fe_idp(i), XFE_IDMAX, 0, idn), idn);
        xe_fe_drop_last();
        xin_n_full = wadd(xin_n_full, 1);
        xin_rj_err(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), idn, XadRej.Full);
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

// xin_fw_try's batch request: the body b[he..he + clen), a JSON array of
// 1..XFE_B eth_sendRawTransaction calls, each staged as xin_fw_try stages
// one, the request queued on c as one xe request (1 | 2 | 8 | 32: its
// first position, its calls k) and listed once a position; 1, or 0 when
// any call is not of the hot shape (today's path takes the request, none
// staged), 3 when the ring or the staging has no room for all k (wait).
@must fn xin_fw_tryb(c: u64, he: u64, clen: u64) -> u64 {
    if he > FW_IB || clen > FW_IB - he {
        return 0;
    }
    let bq = mem_sl(fw_ibuf(c), FW_IB, he, clen);
    let k = xe_fe_bscan(bq, clen);
    if k == 0 || k > XFE_B {
        return 0;
    }
    if wsub(xin_next, xin_free) > XIN_N - k || xin_hn > XIN_N - k {
        return 3;
    }
    let qn = fw_cg(c, FC_QN);
    if qn >= FW_PQ {
        return 0;
    }
    if xe_fe_count() > XFE_B - k {
        xin_fw_flush();
    }
    let i0 = xe_fe_count();
    if i0 > XFE_B - k {
        return 3;
    }
    let j = 0;
    let bad = 0;
    while j < k && j < XFE_B fuel XFE_B {
        let i = i0 + j;
        let st = xe_fe_stage_el(bq, clen, j, mem_sl(xin_rawm(), XIN_RAWB, (i & 255) * XIN_RAWS, XIN_RAWS), XIN_RAWS);
        if st != XfeStat.Ok {
            bad = 1;
            break;
        }
        if (xr_flags(xe_fe_rec(i)) & XR_F_HOT) == 0 || xe_fe_idn(i) > XFE_IDMAX {
            bad = 1;
            break;
        }
        j = j + 1;
    }
    if bad == 1 {
        let d = 0;
        while xe_fe_count() > i0 && d < XFE_B fuel XFE_B {
            xe_fe_drop_last();
            d = d + 1;
        }
        return 0;
    }
    if xin_wpooled() >= xin_full_at() {
        // admission's pool nearly full: "txpool is full" for each call at once
        rj_init();
        rj_arr();
        j = 0;
        while j < k && j < XFE_B fuel XFE_B {
            let idn = xe_fe_idn(i0 + j);
            xin_rj_errel(mem_sl(xe_fe_idp(i0 + j), XFE_IDMAX, 0, idn), idn, XadRej.Full);
            j = j + 1;
        }
        rj_end_arr();
        let d = 0;
        while xe_fe_count() > i0 && d < XFE_B fuel XFE_B {
            xe_fe_drop_last();
            d = d + 1;
        }
        xin_n_full = wadd(xin_n_full, k);
        if fw_immediate(c, 1) != 0 {
            return 1;
        }
        fw_cs(c, FC_POS, he + clen);
        return 1;
    }
    let p0 = xin_next;
    j = 0;
    while j < k && j < XFE_B fuel XFE_B {
        let p = wadd(p0, j);
        let idn = xe_fe_idn(i0 + j);
        hd_copy(mem_sl(xin_idp(p), XFE_IDMAX, 0, idn), mem_sl(xe_fe_idp(i0 + j), XFE_IDMAX, 0, idn), idn);
        xin_idn[p & XIN_NM] = idn;
        xin_ab[p & XIN_NM] = 0;
        xin_tj[p & XIN_NM] = 0;
        if xin_hn < XIN_N {
            // (always: xin_fw_tryb checked the list's room for all k)
            let hi = wadd(xin_hh, xin_hn) & XIN_NM;
            xin_hc[hi] = c;
            xin_hp[hi] = p;
            xin_hn = xin_hn + 1;
        }
        j = j + 1;
    }
    fw_qs(c, qn, 0, 1 | 2 | 8 | 32);
    fw_qs(c, qn, 1, he | (clen << 32));
    fw_qs(c, qn, 2, p0);
    fw_qs(c, qn, 3, k);
    fw_cs(c, FC_QN, qn + 1);
    xin_next = wadd(p0, k);
    xin_n_st = wadd(xin_n_st, k);
    xin_n_bat = wadd(xin_n_bat, 1);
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
@refines(rfxi_refview, rfxi_abs_intake) fn xin_fw_flush() -> u64 {
    let n = xe_fe_count();
    if xin_role != XinRole.Worker || n == 0 || xin_s >= 16 || n > XFE_B {
        return 0;
    }
    let f0 = xo_faults();
    // a front worker's queued recoveries of today's path first, so the
    // batch below queues its own (xe_fe_batch_recover recovers one at a
    // time, ~4x the batch's cost a signature, while the queue holds any)
    if srq_n > 0 {
        fw_flush();
    }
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
// ring and arena to it: how many,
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
    let t = xin_gen;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, load64(mem_sl(c, 4096, XIN_C_S + 64 * j + 8, 8)));
        j = j + 1;
    }
    return t;
}

// The ring entry of position p, its record (once published: in the ring
// of its shard, at its place there; with one shard the position is the
// place, as before shards).
@insns(79)
@span(return, XR_SZ) fn xin_ent(p: u64) -> u64 {
    if xin_ak <= 1 {
        return xq_ent(xin_q[8 * (xin_s & 15)], p, XR_SZ);   // one shard: the position is its ring place
    }
    let i = p & XIN_NM;
    return xq_ent(xin_q[8 * (xin_s & 15) + ((xin_tj[i] + 7) & 7)], xin_tq[i], XR_SZ);
}

// 1 when position p's record was decided (published, and its ring's tail
// passed its place).
@insns(58)
fn xin_decided(p: u64) -> u64 {
    if xin_ak <= 1 {
        if wsub(wsub(load64(xq_word(xin_q[8 * (xin_s & 15)], XQ_TAIL)), p), 1) < XIN_N {
            return 1;
        }
        return 0;
    }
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
    if (w0 & 32) != 0 {
        return xin_fw_readyb(c);
    }
    let p = fw_qg(c, 0, 2);
    if xin_decided(p) == 0 || xin_parked(p) == 1 {
        return 0;
    }
    let x = xin_ent(p);
    let fl = xr_flags(x);
    let code = (fl >> 8) & 255;
    if (fl & XR_F_ADMIT) != 0 || code == XadRej.Dup || code == XadRej.Full || code == XadRej.Incl {
        return 1;
    }
    // today's path from here
    let w1 = fw_qg(c, 0, 1);
    let bo = w1 & 4294967295;
    let bn = w1 >> 32;
    let room = wsub(wadd(fw_cons, RFR_N), fw_cur);
    if bo > FW_IB || bn > FW_IB - bo || fw_dwait == FwDwait.Wait || room == 0 || room > RFR_N || fw_hn >= RFR_N {
        return 0;
    }
    let base = fw_cur;
    let ns = fw_rpc(1, base, room, mem_sl(fw_ibuf(c), FW_IB, bo, bn), bn);
    rfr_shed = RfrShed.No;
    if rfr_main == RfrMain.Main || rfr_again == RfrAgain.Again || ns > room {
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

// The verdict kind xin_bsv keeps for position p's decided record: 1
// admitted, 2 already known, 3 the pool full, 4 included, 0 today's path's.
fn xin_vkind(p: u64) -> u64 {
    let fl = xr_flags(xin_ent(p));
    let code = (fl >> 8) & 255;
    if (fl & XR_F_ADMIT) != 0 {
        return 1;
    }
    if code == XadRej.Dup {
        return 2;
    }
    if code == XadRej.Full {
        return 3;
    }
    if code == XadRej.Incl {
        return 4;
    }
    return 0;
}

// xin_fw_ready for a batch request (xin_fw_tryb): 1 when every call is
// decided with a verdict xin_fw_answer writes; when some go today's path,
// the request goes there here (xin_fw_ready's single path), the others'
// verdicts kept in a slot (xin_bsv) its answers take, and it waits.
fn xin_fw_readyb(c: u64) -> u64 {
    let p0 = fw_qg(c, 0, 2);
    let k = fw_qg(c, 0, 3);
    if k == 0 || k > XFE_B {
        return 1;                    // never: xin_fw_answer closes it
    }
    let j = 0;
    let nf = 0;
    while j < k && j < XFE_B fuel XFE_B {
        let p = wadd(p0, j);
        if xin_decided(p) == 0 || xin_parked(p) == 1 {
            return 0;
        }
        if xin_vkind(p) == 0 {
            nf = nf + 1;
        }
        j = j + 1;
    }
    if nf == 0 {
        return 1;
    }
    let w1 = fw_qg(c, 0, 1);
    let bo = w1 & 4294967295;
    let bn = w1 >> 32;
    let room = wsub(wadd(fw_cons, RFR_N), fw_cur);
    if bo > FW_IB || bn > FW_IB - bo || fw_dwait == FwDwait.Wait || room == 0 || room > RFR_N || fw_hn >= RFR_N {
        return 0;
    }
    let sl = 0;
    let t = 0;
    while t < XIN_BSN fuel XIN_BSN {
        if xin_bsu[t] == 0 {
            sl = t + 1;
            break;
        }
        t = t + 1;
    }
    if sl == 0 {
        return 0;
    }
    j = 0;
    while j < k && j < XFE_B fuel XFE_B {
        let p = wadd(p0, j);
        let v = mem_sl(bufaddr(xin_bsv), XIN_BSV, ((sl - 1) * XFE_B + j) * XIN_BSE, XIN_BSE);
        let kd = xin_vkind(p);
        store8(v, kd);
        if kd == 1 {
            hd_copy(mem_sl(v, XIN_BSE, 8, 32), mem_sl(xin_ent(p), XR_SZ, XR_HASH, 32), 32);
        }
        j = j + 1;
    }
    xin_bsa = sl;
    xin_bsi = 0;
    let base = fw_cur;
    let ns = fw_rpc(1, base, room, mem_sl(fw_ibuf(c), FW_IB, bo, bn), bn);
    xin_bsa = 0;
    rfr_shed = RfrShed.No;
    if rfr_main == RfrMain.Main || rfr_again == RfrAgain.Again || ns > room {
        fw_flush();
        return 0;
    }
    j = 0;
    while j < k && j < XFE_B fuel XFE_B {
        xin_ab[wadd(p0, j) & XIN_NM] = 1;
        j = j + 1;
    }
    xin_n_old = wadd(xin_n_old, nf);
    if ns == 0 {
        // answered at once (rj holds it): kept as a stashed answer
        return xin_stash(c);
    }
    xin_bsu[sl - 1] = k;
    let fl2 = 1 | 2;
    if rfr_ci == ns {
        fl2 = fl2 | 4;
    }
    fw_qs(c, 0, 0, fl2 | (ns << 8));
    fw_qs(c, 0, 2, base);
    fw_qs(c, 0, 3, sl << 32);
    fw_cur = wadd(base, ns);
    if fw_hn < RFR_N {
        let hi = wadd(fw_hh, fw_hn) & 4095;
        fw_hc[hi] = c;
        fw_he[hi] = fw_cur;
        fw_hn = fw_hn + 1;
    }
    return 0;
}

// node/rpc_pool.tl rfr_dispatch's next call of a batch request whose
// verdicts a slot keeps (armed by xin_bov_arm): its answer (1 an error, 0
// a result) when the slot decided it, else 2 (staged as usual).
fn xin_bov() -> u64 {
    let sl = xin_bsa;
    if sl == 0 || sl > XIN_BSN {
        return 2;
    }
    let i = xin_bsi;
    xin_bsi = wadd(i, 1);
    if i >= XFE_B {
        return 2;
    }
    let v = mem_sl(bufaddr(xin_bsv), XIN_BSV, ((sl - 1) * XFE_B + i) * XIN_BSE, XIN_BSE);
    let kd = load8(v);
    if kd == 1 {
        return rj_hex(mem_sl(v, XIN_BSE, 8, 32), 32);
    }
    if kd == 2 {
        return rpc_fail(1, 32000, bufaddr(xin_m_known), 16);
    }
    if kd == 3 {
        return rpc_fail(1, 32003, bufaddr(xin_m_full), 16);
    }
    if kd == 4 {
        return rpc_fail(1, 32000, bufaddr(xin_m_incl), 48);
    }
    return 2;
}

// node/rpc_fw.tl fw_answer: the slot sl (+ 1; 0 none) a batch request
// kept armed for its answer (ph 2), or with a 0 freed.
fn xin_bov_arm(sl: u64) -> u64 {
    if sl == 0 || sl > XIN_BSN {
        xin_bsa = 0;
        return 0;
    }
    xin_bsa = sl;
    xin_bsi = 0;
    return 0;
}

fn xin_bov_free(sl: u64) -> u64 {
    xin_bsa = 0;
    if sl != 0 && sl <= XIN_BSN {
        xin_bsu[sl - 1] = 0;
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
    if (fw_qg(c, 0, 0) & 32) != 0 {
        return xin_fw_answerb(c);
    }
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

// xin_fw_answer for a batch request: every call's answer in one array, as
// node/rpc.tl rpc_handle writes a batch's.
fn xin_fw_answerb(c: u64) -> u64 {
    let p0 = fw_qg(c, 0, 2);
    let k = fw_qg(c, 0, 3);
    let j = 0;
    while j < k && j < XFE_B fuel XFE_B {
        xin_ab[wadd(p0, j) & XIN_NM] = 1;
        j = j + 1;
    }
    if k == 0 || k > XFE_B {
        fw_close(c);
        return 1;
    }
    rj_init();
    rj_arr();
    j = 0;
    while j < k && j < XFE_B fuel XFE_B {
        let p = wadd(p0, j);
        let x = xin_ent(p);
        let fl = xr_flags(x);
        let idn = xin_idn[p & XIN_NM];
        if idn > XFE_IDMAX {
            fw_close(c);
            return 1;
        }
        let id = mem_sl(xin_idp(p), XFE_IDMAX, 0, idn);
        if (fl & XR_F_ADMIT) != 0 {
            xin_n_ok = wadd(xin_n_ok, 1);
            rj_obj();
            rj_key(rk_jsonrpc); rj_strz(rk_v20);
            rj_key(rk_id); rj_json(id, idn);
            rj_key(rk_result);
            rj_hex(mem_sl(x, XR_SZ, XR_HASH, 32), 32);
            rj_end_obj();
        } else {
            xin_n_ref = wadd(xin_n_ref, 1);
            xin_rj_errel(id, idn, (fl >> 8) & 255);
        }
        j = j + 1;
    }
    rj_end_arr();
    return fw_put_rj(c, 1);
}

// rpc_one's error answer for request id[0..idn) into rj: "txpool is full"
// (-32003) for XadRej.Full, else "already known" (-32000).
@span(id, idn) fn xin_rj_err(id: u64, idn: u64, code: u64) -> u64 {
    rj_init();
    return xin_rj_errel(id, idn, code);
}

// xin_rj_err's answer appended to rj (an element of a batch's).
@span(id, idn) fn xin_rj_errel(id: u64, idn: u64, code: u64) -> u64 {
    if idn > XFE_IDMAX {
        return 0;                    // never: an id is at most XFE_IDMAX bytes
    }
    rj_obj();
    rj_key(rk_jsonrpc); rj_strz(rk_v20);
    rj_key(rk_id); rj_json(id, idn);
    rj_key(rk_error);
    rj_obj();
    rj_key(rk_code);
    rj_pre();
    rj_b('-');
    rj_afterkey = 1;
    if code == XadRej.Full {
        rj_num(32003);
        rj_key(rk_message); rj_str(bufaddr(xin_m_full), 14);
    } else if code == XadRej.Incl {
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

// 1 when position p's record (the ring's tail passed it) is parked in
// admission's process: its verdict comes later, written into its entry.
fn xin_parked(p: u64) -> u64 {
    if ((xr_flags(xin_ent(p)) >> 8) & 255) == XadRej.Wait {
        return 1;
    }
    return 0;
}

// 1 when connection c's request at position p, decided but not answered,
// waits on a parked record: its own, or its connection's first request's.
fn xin_held(c: u64, p: u64) -> u64 {
    if xin_parked(p) == 1 {
        return 1;
    }
    if fw_cg(c, FC_QN) != 0 && (fw_qg(c, 0, 0) & 8) != 0 {
        let q = fw_qg(c, 0, 2);
        let k = 1;
        if (fw_qg(c, 0, 0) & 32) != 0 {
            k = fw_qg(c, 0, 3);
        }
        let j = 0;
        while j < k && j < XFE_B fuel XFE_B {
            if xin_decided(wadd(q, j)) == 1 && xin_parked(wadd(q, j)) == 1 {
                return 1;
            }
            j = j + 1;
        }
    }
    return 0;
}

// After node/rpc_fw.tl fw_loop's answers: every connection whose xe
// request the ring's tail passed, answered in order (fw_answer_conn), and
// the answered positions freed for reuse. A request held behind a parked
// record is set aside (xin_bc, xin_bp) and answered once that record's
// verdict came, so the requests behind it on other connections are
// answered meanwhile and the oldest unanswered one (xin_fw_due) is never
// a parked one.
fn xin_fw_answers(d: u64) -> u64 {
    if xin_role != XinRole.Worker {
        return 0;
    }
    let k = 0;
    while xin_hn > 0 && k < XIN_N fuel XIN_N {
        let hi = xin_hh & XIN_NM;
        let p = xin_hp[hi];
        let c = xin_hc[hi];
        if wsub(p, xin_free) >= XIN_N {
            // never: a listed position is not freed (the loop below stops at
            // the list's oldest); one that was would read another
            // position's answered flag and stop the list for good. Dropped
            // and counted (the stats line's fwq stale, which the tests
            // require 0)
            xin_n_stale = wadd(xin_n_stale, 1);
            store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 16, 8), xin_n_stale);
        } else {
            if xin_decided(p) == 0 {
                break;
            }
            fw_answer_conn(c, d);
            if xin_ab[p & XIN_NM] == 0 && fw_cg(c, FC_FD) != 0 {
                if xin_nheld >= XIN_N || xin_held(c, p) == 0 {
                    break;
                }
                xin_bc[xin_nheld & XIN_NM] = c;
                xin_bp[xin_nheld & XIN_NM] = p;
                xin_bk[p & XIN_NM] = XinHeld.Held;
                xin_nheld = xin_nheld + 1;
            }
        }
        xin_hh = wadd(xin_hh, 1);
        if xin_hn > 0 {
            xin_hn = xin_hn - 1;
        }
        k = k + 1;
    }
    xin_fw_held(d);
    k = 0;
    while xin_free != xin_next && k < XIN_N fuel XIN_N {
        let i = xin_free & XIN_NM;
        if xin_ab[i] == 0 || xin_bk[i] == XinHeld.Held || xin_decided(xin_free) == 0 || xin_parked(xin_free) == 1 {
            break;
        }
        // a position still on the list stays until the loop above takes it
        // off: xin_fw_held (or a verdict, or the ring's tail, admission's
        // process moving either meanwhile) can answer the list's oldest after
        // that loop stopped at it, and freeing it then reset its answered
        // flag for the position that reuses it, so the list never moved
        // again: the worker stopped answering the connection, then staging
        // anything once the list filled
        if xin_hn > 0 && xin_free == xin_hp[xin_hh & XIN_NM] {
            break;
        }
        if xin_mf_redo(xin_free) == 2 {
            break;                   // the pipe full: from this position next loop
        }
        xin_ab[i] = 0;
        xin_free = wadd(xin_free, 1);
        k = k + 1;
    }
    return 0;
}

// The held requests whose parked record has its verdict now answered, in
// staging order (each connection's in request order), then the answered
// ones (or a closed connection's: xin_fw_closed) dropped from the list.
fn xin_fw_held(d: u64) -> u64 {
    let i = 0;
    while i < xin_nheld && i < XIN_N fuel XIN_N {
        let p = xin_bp[i];
        if xin_ab[p & XIN_NM] == 0 && xin_parked(p) == 0 {
            fw_answer_conn(xin_bc[i], d);
        }
        i = i + 1;
    }
    let w = 0;
    i = 0;
    while i < xin_nheld && i < XIN_N fuel XIN_N {
        let p = xin_bp[i];
        if xin_ab[p & XIN_NM] == 0 && w < XIN_N {
            xin_bc[w] = xin_bc[i];
            xin_bp[w] = p;
            w = w + 1;
        } else {
            xin_bk[p & XIN_NM] = XinHeld.No;
        }
        i = i + 1;
    }
    xin_nheld = w;
    return 0;
}

// node/rpc_fw.tl fw_close: connection c's xe requests will never be
// answered; their entries are free once decided.
@insns(289100)
fn xin_fw_closed(c: u64) -> u64 {
    if xin_role != XinRole.Worker {
        return 0;
    }
    let qn = fw_cg(c, FC_QN);
    let j = 0;
    while j < qn && j < FW_PQ fuel FW_PQ {
        let w0 = fw_qg(c, j, 0);
        if (w0 & 8) != 0 {
            let k = 1;
            if (w0 & 32) != 0 {
                k = fw_qg(c, j, 3);
            }
            let t = 0;
            while t < k && t < XFE_B fuel XFE_B {
                xin_ab[wadd(fw_qg(c, j, 2), t) & XIN_NM] = 1;
                t = t + 1;
            }
        } else if (w0 & 1) != 0 {
            xin_bov_free(fw_qg(c, j, 3) >> 32);
        }
        j = j + 1;
    }
    return 0;
}

// 1 when this worker's oldest unanswered record was decided (fw_loop
// then does not sleep).
@insns(78)
fn xin_fw_due() -> u64 {
    if xin_role == XinRole.Worker && xin_hn > 0 && xin_decided(xin_hp[xin_hh & XIN_NM]) == 1 {
        return 1;
    }
    return 0;
}

// The records this worker staged and has not published yet (node/
// rpc_fw.tl fw_xflush_due holds them for a fuller recovery batch).
@total fn xin_staged() -> u64 {
    if xin_role != XinRole.Worker {
        return 0;
    }
    return xe_fe_count();
}

// 1 while this worker has records not answered (fw_loop's short wait).
@insns(19)
@total fn xin_busy() -> u64 {
    if xin_role == XinRole.Worker && (xin_next != xin_free || xe_fe_count() != 0) {
        return 1;
    }
    return 0;
}

// ---- the node input's mempool file, through the front workers ----------------

// With xe's intake and the node input's "M <path>" (node/val_glue.tl
// vg_mempool_open: scripts/netbench/n4.sh feeds every validator that way),
// the file's transactions take the front workers' path (before, mp_poll
// read it on the consensus thread, xin_mfeed pooled each line as a general
// record, 255 a pass, and its recovery, preclassification and mirror stayed
// on that thread: n4 159.1k -> 173.2k tx/s, Dec 12 2026). xin_start hands the
// file to the workers before they fork (xin_mf_take); each worker reads
// the whole file with pread at its own offset and stages its share of the
// lines (line i is worker i mod xin_k's) through xe_fe_stage_hex, as a
// hot request's record: recovered in xin_fw_flush's batch, published on
// its ring, admitted by admission. A line's position is answered at once
// (nobody waits for its answer): it is freed once admission decided it,
// whatever the verdict. A line that is not one transaction of the hot shape
// goes to the consensus process's mempool through a pipe that process
// reads in the file's place (xin_mf_fwd), as a general RPC request goes
// there (the stats line's mf <staged>/<dropped>/<forwarded>). A full ring,
// pipe or nearly full pool leaves the line for a later loop. Every
// validator takes every line, as with transactions gossiped to all: a
// transaction a peer's block holds is held back from this node's
// selections while that block is unfinalized and freed once it is final
// (node/pr_held.tl mh_x*: without that the leaders proposed what their
// parents held, 205 of 385 blocks empty on n4, Dec 11 2026), and its
// sender goes to the sender cache so a peer's block is not recovered
// again (xe_src_adm.tl xsa_sc). Without front workers the file stays the
// consensus process's.
var xin_mf_fd: u64;            // the file (0: off), inherited by the workers
var xin_mf_off: Off;           // its file offset read up to
var xin_mf_ll: u64;            // its buffer's bytes
// Skip: the line being read is over XIN_MFL bytes (dropped up to its end).
enum XinMfSk {
    Line,
    Skip,
}
var xin_mf_sk: XinMfSk;
var xin_mf_st: u64;            // the first of them not taken
var xin_mf_ln: u64;            // the file's lines taken (every worker's)
var xin_n_mf: u64;             // its lines staged
var xin_n_mfx: u64;            // and dropped
var xin_n_mfg: u64;            // and forwarded to the consensus process's mempool (xin_mf_fwd)
var xin_mf_wfd: u64;           // the forwarding pipe's write end + 1 (0: none), the workers'
var xin_mf_pp: [u8; 8];        // pipe2's two fds

// xin_start, before the workers fork: the mempool file theirs (1), or 0
// (no workers, or no pipe). The consensus process reads, in
// the file's place, a pipe the workers forward to it what is not of the hot
// shape (xin_mf_fwd): its mempool and xe's general tier take those as they
// took the file's lines before.
fn xin_mf_take() -> u64 {
    if xin_on != 1 || mp_fd == 0 || xin_k == 0 {
        return 0;
    }
    // pipe2, O_NONBLOCK: a full pipe leaves the line for a later loop
    if xin_mf_sys(XinMfOp.Pipe, bufaddr(xin_mf_pp), 8) != 0 {
        return 0;
    }
    let rfd = xin_mf_pp[0] | (xin_mf_pp[1] << 8) | (xin_mf_pp[2] << 16);
    let wfd = xin_mf_pp[4] | (xin_mf_pp[5] << 8) | (xin_mf_pp[6] << 16);
    xin_mf_fd = mp_fd;
    xin_mf_wfd = wfd + 1;
    mp_fd = rfd;
    mh_xon = MhX.On;                 // peers' unfinalized blocks' transactions held (node/pr_held.tl)
    mp_xadm = MpXadm.On;             // finalized ones marked there, not in the mempool's included set
    return 1;
}

// 1 while this worker reads the mempool file (node/rpc_fw.tl fw_loop then
// waits at most 1 ms).
@total fn xin_mf_on() -> u64 {
    if xin_mf_fd != 0 && xin_role == XinRole.Worker {
        return 1;
    }
    return 0;
}

// A worker's mempool-file buffer (zero pages until a worker reads the file:
// only the front workers touch it, each its own copy after the fork).
var xin_mf_buf: [u8; XIN_MFB];
@span(return, XIN_MFB) fn xin_mfbp() -> u64 {
    return bufaddr(xin_mf_buf);
}

// The mempool file's world seam (tl0c/det.tl), outside block execution,
// one function for its three calls (op):
//   Read   pread(2) at this worker's offset into the n bytes at p,
//          the node input's transactions (as the RPC sockets' bytes)
//   Write  write(2) of the n bytes at p to the forwarding pipe: what
//          it took, or an error (EAGAIN when full: over n)
//   Reread pread(2) of the n bytes at offset xin_mf_ro into p: a line
//          staged before, again (xin_mf_redo)
//   Pipe   pipe2(O_NONBLOCK) into the n (8) bytes at p: its two fds
//          (xin_mf_take, process setup before the workers fork; 64
//          KB: a full one waits a loop); 0, or pipe2's error
world xin_mf_os { disk: xin_mf_sys; }
enum XinMfOp {
    Read,
    Write,
    Pipe,
    Reread,
}
var xin_mf_ro: Off;            // Reread's file offset
@total @span(p, n) fn xin_mf_sys(op: XinMfOp, p: u64, n: u64) -> u64 {
    if op == XinMfOp.Read {
        return syscall6(17, xin_mf_fd, p, n, xin_mf_off, 0, 0);
    }
    if op == XinMfOp.Reread {
        return syscall6(17, xin_mf_fd, p, n, xin_mf_ro, 0, 0);
    }
    if op == XinMfOp.Write {
        if xin_mf_wfd == 0 {
            return wsub(0, 9);
        }
        return syscall6(1, wsub(xin_mf_wfd, 1), p, n, 0, 0, 0);
    }
    if n < 8 {
        return 1;
    }
    return syscall6(293, p, 2048, 0, 0, 0, 0);
}

// This worker's line [st, i] (its line end at i) forwarded to the consensus
// process's mempool through the pipe (xin_mf_take): 0 forwarded or dropped
// (counted), 2 not now (the pipe full). One write of at most PIPE_BUF
// (4096) bytes, atomic, so no two workers' lines interleave; a longer line
// that is not of the hot shape (over ~2 KB of transaction) is dropped and
// counted: send that one over RPC.
fn xin_mf_fwd(st: u64, i: u64) -> u64 {
    if i >= XIN_MFB || st > i || wsub(i, st) >= 4096 || xin_mf_wfd == 0 {
        xin_n_mfx = wadd(xin_n_mfx, 1);
        return 0;
    }
    let n = wadd(wsub(i, st), 1);
    let r = xin_mf_sys(XinMfOp.Write, mem_sl(xin_mfbp(), XIN_MFB, st, n), n);
    if r == n {
        xin_n_mfg = wadd(xin_n_mfg, 1);
        return 0;
    }
    if r > n {
        return 2;                    // full (EAGAIN): from this line next loop
    }
    xin_n_mfx = wadd(xin_n_mfx, 1);  // (never: a short pipe write under PIPE_BUF)
    return 0;
}

// Position p's mempool-file line, once admission decided it, when its
// verdict is today's path's (xin_vkind 0: not admitted, already pending
// or included) or the pool full (xin_vkind 3): forwarded to the consensus
// process's mempool through the pipe, as xin_mf_fwd forwards a line not of
// the hot shape, so pl_admit decides it as it decides an RPC request
// admission refused that way (xin_fw_ready), and xin_mfeed pools it as a
// general record once a slot is free (a full pool leaves it for a later
// pass). A full pool's refusal was dropped here: a transfer all four n4
// validators refused so (TL_XE_S=1, RATE 300000) was never included
// (lost=1 in 3 of 5 runs, Dec 15 2026; tests/xe/multi.sh S_FULL). A file
// line has nobody to retry it:
// dropped here, a transaction the seen cache could not know (xe_seam_node.tl
// xsn_sunk: its bucket overwrote a cell expiring at or after it, ~RATE * VW
// over the cache's 1.5M cells) was refused XadRej.Seen at every validator
// and never included (n4 RATE 190000: lost 1-44 a run, Dec 12 2026). The
// line is read again from the file (it is append-only) at the offset
// xin_mf_line kept. 0 done (or nothing to do), 2 not now (the pipe full).
var xin_mf_rb: [u8; 4096];
fn xin_mf_redo(p: u64) -> u64 {
    let i = p & XIN_NM;
    let o = xin_mfo[i];
    if o == 0 {
        return 0;
    }
    xin_mfo[i] = 0;
    let v = xin_vkind(p);
    if (v != 0 && v != 3) || xin_mf_wfd == 0 {
        return 0;
    }
    let n = xin_mfn[i];
    if n == 0 {
        return 0;
    }
    if n > 4096 {
        return 0;
    }
    xin_mf_ro = wsub(o, 1);
    let got = xin_mf_sys(XinMfOp.Reread, mem_sl(bufaddr(xin_mf_rb), 4096, 0, n), n);
    let last = n - 1;
    if got != n || mem_ld8(bufaddr(xin_mf_rb), 4096, last) != 10 {
        xin_n_mfx = wadd(xin_n_mfx, 1);   // (never: the file is append-only)
        return 0;
    }
    let r = xin_mf_sys(XinMfOp.Write, mem_sl(bufaddr(xin_mf_rb), 4096, 0, n), n);
    if r > n {
        xin_mfo[i] = o;              // full (EAGAIN): this position next loop
        return 2;
    }
    if r == n {
        xin_n_mfg = wadd(xin_n_mfg, 1);
    } else {
        xin_n_mfx = wadd(xin_n_mfx, 1);   // (never: a short pipe write under PIPE_BUF)
    }
    return 0;
}

// Byte i of a worker's buffer (10, a line end, past it).
fn xin_mfc(i: u64) -> u64 {
    if i >= XIN_MFB {
        return 10;
    }
    return mem_ld8(xin_mfbp(), XIN_MFB, i);
}

// Byte i of a worker's buffer set to v (nothing past it).
fn xin_mfs(i: u64, v: u64) -> u64 {
    if i >= XIN_MFB {
        return 0;
    }
    mem_st8(xin_mfbp(), XIN_MFB, i, v & 255);
    return 0;
}

// The first line end (a 10 byte) of a worker's buffer from st, before lim:
// its offset, or lim.
fn xin_mf_eol(st: u64, lim: u64) -> u64 {
    let i = st;
    let c = 0;
    while i < lim && c < XIN_MFL fuel XIN_MFL {
        if xin_mfc(i) == 10 {
            return i;
        }
        i = wadd(i, 1);
        c = c + 1;
    }
    return lim;
}

// A worker's buffer: its rest bytes from st moved to its front, then the
// file read after them; the bytes it holds then (rest when nothing new).
fn xin_mf_refill(st: u64, rest: u64) -> u64 {
    if rest > XIN_MFL || st > XIN_MFB {
        return 0;
    }
    if st > 0 {
        let j = 0;
        while j < rest && j < XIN_MFL fuel XIN_MFL {
            xin_mfs(j, xin_mfc(wadd(st, j)));
            j = j + 1;
        }
    }
    let room = XIN_MFB - rest;
    let r = xin_mf_sys(XinMfOp.Read, mem_sl(xin_mfbp(), XIN_MFB, rest, room), room);
    if r == 0 || r > room {
        return rest;
    }
    xin_mf_off = wadd(xin_mf_off, r);
    return rest + r;
}

// This worker's line from st to its end i (its hex: past "T", spaces and
// "0x", up to spaces and CR at its end) staged: 1 staged, 0 dropped
// (counted), 2 not now (the ring, the pool or the staging full).
fn xin_mf_line(st: u64, i: u64) -> u64 {
    if wsub(xin_next, xin_free) >= XIN_N || xin_wpooled() >= xin_mff {
        return 2;
    }
    if xe_fe_count() >= XFE_B {
        xin_fw_flush();
        if xe_fe_count() >= XFE_B {
            return 2;
        }
    }
    if i > XIN_MFB || st > i || wsub(i, st) > XIN_MFL {
        xin_n_mfx = wadd(xin_n_mfx, 1);
        return 0;
    }
    let a = st;
    if a < i && xin_mfc(a) == 'T' {
        a = wadd(a, 1);
    }
    let c = 0;
    while a < i && c < XIN_MFL fuel XIN_MFL {
        if xin_mfc(a) != ' ' {
            break;
        }
        a = wadd(a, 1);
        c = c + 1;
    }
    if wsub(i, a) >= 2 && xin_mfc(a) == '0' && (xin_mfc(wadd(a, 1)) == 'x' || xin_mfc(wadd(a, 1)) == 'X') {
        a = wadd(a, 2);
    }
    let e = i;
    c = 0;
    while e > a && c < XIN_MFL fuel XIN_MFL {
        let z = xin_mfc(wsub(e, 1));
        if z != ' ' && z != 13 {
            break;
        }
        e = wsub(e, 1);
        c = c + 1;
    }
    let n = wsub(e, a);
    let ok = 0;
    let ix = xe_fe_count();
    if n > 0 && n <= 2 * XIN_RAWS && ix < XFE_B {
        let sx = xe_fe_stage_hex(mem_sl(xin_mfbp(), XIN_MFB, a, n), n, mem_sl(xin_rawm(), XIN_RAWB, ix * XIN_RAWS, XIN_RAWS), XIN_RAWS);
        if sx == XfeStat.Ok {
            if (xr_flags(xe_fe_rec(ix)) & XR_F_HOT) == 0 {
                xe_fe_drop_last();
            } else {
                ok = 1;
            }
        }
    }
    if ok == 0 {
        // not of the hot shape: the consensus process's mempool's (as a
        // general request over RPC goes to it)
        return xin_mf_fwd(st, i);
    }
    let p = xin_next;
    xin_idn[p & XIN_NM] = 0;
    xin_ab[p & XIN_NM] = 1;          // nobody waits for its answer
    xin_mfo[p & XIN_NM] = wadd(wadd(wsub(xin_mf_off, xin_mf_ll), st), 1);
    xin_mfn[p & XIN_NM] = wadd(wsub(i, st), 1);
    xin_tj[p & XIN_NM] = 0;
    xin_next = wadd(p, 1);
    xin_n_st = wadd(xin_n_st, 1);
    xin_n_mf = wadd(xin_n_mf, 1);
    return 1;
}

// A worker's loop (node/rpc_fw.tl fw_loop): its new lines of the mempool
// file staged, until the ring or the staging is full, the pool nearly full,
// or the file read to its end. The lines staged.
fn xin_mf_step() -> u64 {
    if xin_mf_on() == 0 || xin_s >= 16 || xin_k == 0 {
        return 0;
    }
    xin_take_facts();
    if xin_cv == 0 {
        return 0;                    // no head facts yet: no line would stage hot
    }
    let kk = xin_k;
    let k = 0;
    let x0 = wadd(xin_n_mfx, xin_n_mfg);
    let it = 0;
    while it < 16384 fuel 16384 {
        it = it + 1;
        let st = xin_mf_st;
        let ll = xin_mf_ll;
        if ll > XIN_MFB || st > ll {
            xin_mf_st = 0;           // (never) the buffer dropped
            xin_mf_ll = 0;
            break;
        }
        // its line end, within XIN_MFL bytes
        let lim = wadd(st, XIN_MFL);
        if lim > ll {
            lim = ll;
        }
        let i = xin_mf_eol(st, lim);
        if i >= lim && lim < ll {
            // overlong (never, for a transaction): dropped up to its end
            if xin_mf_sk == XinMfSk.Line {
                xin_n_mfx = wadd(xin_n_mfx, 1);
            }
            xin_mf_sk = XinMfSk.Skip;
            xin_mf_st = lim;
            continue;
        }
        if i >= ll {
            // no whole line: the partial one (under XIN_MFL bytes) to the
            // front, then read
            let rest = wsub(ll, st);
            if xin_mf_sk == XinMfSk.Skip {
                rest = 0;
            }
            xin_mf_st = 0;
            let got = xin_mf_refill(st, rest);
            xin_mf_ll = got;
            if got <= rest {
                break;               // nothing new yet
            }
            continue;
        }
        if xin_mf_sk == XinMfSk.Skip {
            // an overlong line's end: counted once, dropped above
            xin_mf_sk = XinMfSk.Line;
        } else if xin_mf_ln % kk == xin_s {
            let w = xin_mf_line(st, i);
            if w == 2 {
                break;               // from this line next loop
            }
            k = wadd(k, w);
        }
        xin_mf_ln = wadd(xin_mf_ln, 1);
        xin_mf_st = wadd(i, 1);
    }
    if k > 0 || wadd(xin_n_mfx, xin_n_mfg) != x0 {
        store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 24, 8), xin_n_mf);
        store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 32, 8), xin_n_mfx);
        store64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * (xin_s & 15) + 40, 8), xin_n_mfg);
    }
    return k;
}

// ---- admission (the consensus process) ---------------------------------------

// node/val_glue.tl node_intake's hook: the leader's freed refs back in the
// pool, every worker's published records admitted (xe_adm_one each, in
// place) and released, the admitted refs published to the leader and
// moved onto its queue (xe_src_adm.tl xsa_pump): how many records.
// TL_XSA_DEFER (default 1; 0 off): the proposal's own intake step
// (node/val_glue.tl node_propose, xin_drain_prop) leaves the senders'
// balance refresh and the fin ring (src-tl/xe/xe_src_adm.tl xsa_flush,
// ~4 ms a full block at 32k senders) to the next intake step, after the
// proposal went out, rather than before its selection: what it gives back
// lets admission admit those senders' next transactions, which reach a
// block after this one either way. At most one proposal's step defers it
// (xsa_held): the one after flushes first.
var xin_k_pdef: [u8; 16] = "TL_XSA_DEFER=";
var xin_pdef_rd: u64;          // TL_XSA_DEFER read
var xin_pdef_on: u64;
var xin_pdef: u64;             // 1 inside xin_drain_prop

// 1 when the step running now is a proposal's and TL_XSA_DEFER is on.
fn xin_pdefer() -> u64 {
    if xin_pdef_rd == 0 {
        xin_pdef_rd = 1;
        xin_pdef_on = imp_env(bufaddr(xin_k_pdef), 13, 1);
    }
    if xin_pdef == 1 && xin_pdef_on != 0 {
        return 1;
    }
    return 0;
}

// xin_drain from node_propose, before its selection (xin_pdefer).
fn xin_drain_prop() -> u64 {
    xin_pdef = 1;
    let t = xin_drain();
    xin_pdef = 0;
    return t;
}

fn xin_drain() -> u64 {
    if xin_role == XinRole.Lead && xin_aon == 1 {
        return xin_lstep();
    }
    if xin_role != XinRole.Lead {
        return 0;
    }
    if xin_popd == 0 {
        // once, at the first drain: the validator forks its recovery and
        // block-sender workers after spv_start (node/val_glue.tl), and each
        // fork leaves this process's private pages copy-on-write, so pages
        // written before them fault again at their next write here
        xin_popd = 1;
        xin_pop_tables();
        xin_pop_leader();   // the leader's tables: not admission's process's
        if xo_stack(XO_STKF) != 0 {
            return 0;
        }
        xin_f0 = xo_faults();
        xin_fs = xin_f0;
    }
    let f0 = xo_faults();
    xin_pub_facts();
    let tb0 = imp_fast_ns();
    let nf = xin_fins();
    let gl = 0;
    if imp_env != 0 {
        gl = load64(imp_env_m() + BE_GAS_LIMIT);
    }
    if gl == 0 {
        gl = 18446744073709551615;
    }
    // the head's timestamp (s), as pl_admit's window and expiry checks, and
    // its base fee, pl_admit's line between pending and queued (pl_resub):
    // a transaction below it goes today's path, which queues it
    let ts = 0;
    let bf = 0;
    if imp_env != 0 {
        ts = load64(imp_env_m() + BE_TIMESTAMP);
        bf = load64(imp_env_m() + BE_BASE_FEE);
    }
    // a hot record under the head's base fee or the pool's fee cap floor
    // takes pl_admit's path, which queues the first and refuses the second
    // to the client
    if bf < XIN_FEE_FLOOR {
        bf = XIN_FEE_FLOOR;
    }
    xe_adm_head(ts, bf, xin_gcap(gl, gp(GP_TX_GAS_CAP)));
    let total = 0;
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        total = wadd(total, xin_drain1(s));
        s = s + 1;
    }
    let tb1 = imp_fast_ns();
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
    let tb2 = imp_fast_ns();
    xin_ready();
    let tb3 = imp_fast_ns();
    if nh != 0 {
        xin_abusy = wadd(xin_abusy, wadd(wsub(tb1, tb0), wsub(tb3, tb2)));
    }
    xsa_pump();
    store64(xin_ctlp() + 40, xe_adm_pooled());
    xin_fx = wadd(xin_fx, wsub(xo_faults(), f0));
    let now = tb3 / 1000000;
    if now >= xin_said {
        xin_said = wadd(now, 1000);
        if xin_role == XinRole.Lead {
            xin_stats();
            xin_stats_end();           // the big store's fields, then dgive last
            na_eput(10);
            na_eflush();
        }
    }
    return total;
}

// The fin ring's refs (finalized or dropped by the leader) freed. In
// admission's own process a finalized one (XIN_FINC) first puts its
// transaction's seen value (replay key -> valid_before) in the seen table
// its seen checks read (xe_seam_node.tl xe_adm_seen): until the ref is
// freed its pending cell refuses a repeat, from then on the seen value
// does, with nothing between (this process alone writes both).
fn xin_fins() -> u64 {
    let c = xq_cons(xin_fq, 5);
    let f = xq_peek(c, XIN_QN);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let t = bufaddr(xin_tmp4);
    let j = 0;
    while j < n && j < XIN_QN fuel XIN_QN {
        let w = xe_ld32(xq_at(c, f, j, 4));
        let r = w & XAD_PMK;
        xe_st32(mem_sl(t, 8, 0, 4), r);
        let k = xe_adm_fin(mem_sl(t, 8, 0, 4), 1);
        xin_n_fin = wadd(xin_n_fin, k);
        // (a freed slot's record stays as it was until this process pools
        // another transaction in it)
        if k == 1 && (w & XIN_FINC) != 0 && xin_role == XinRole.Adm {
            let x = xe_adm_rec(r);
            if (xr_flags(x) & XR_F_SENDER) != 0 {
                xsn_kv_put(XSN_T_SEEN, x + XR_SEEN, load64(x + XR_VB), xad_now);
            }
        }
        j = j + 1;
    }
    xq_rel(c, f, n);
    return n;
}

// TL_XE_SINK=1 (a bench's, off by default; read by admission's process at
// its start): admission's admitted refs are finalized at once in its own
// process (their seen values put, their slots, pending cells and debits
// freed, as xin_fins does for a finalized block's), never sent to the
// leader, so a load measures the front workers and admission alone, above
// what the leader's blocks carry (scripts/engine/xe_box.sh run with
// TL_XE_SINK=1: the stats line's in/adm/rdy/fin rates; blocks stay empty).
var xin_k_sink: [u8; 16] = "TL_XE_SINK=";
var xin_sink: u64;

fn xin_sink_step() -> u64 {
    let t = bufaddr(xin_tmp4);
    let j = 0;
    while j < XIN_QN fuel XIN_QN {
        if xe_adm_pop(mem_sl(t, 8, 0, 4), 1) != 1 {
            break;
        }
        let r = xe_ld32(mem_sl(t, 8, 0, 4)) & XAD_PMK;
        let x = xe_adm_rec(r);
        if (xr_flags(x) & XR_F_SENDER) != 0 {
            xsn_kv_put(XSN_T_SEEN, x + XR_SEEN, load64(x + XR_VB), xad_now);
        }
        xin_n_fin = wadd(xin_n_fin, xe_adm_fin(mem_sl(t, 8, 0, 4), 1));
        j = j + 1;
    }
    xin_n_rdy = wadd(xin_n_rdy, j);
    return j;
}

// Admission's ready queue onto the ready ring (in arrival order).
fn xin_ready() -> u64 {
    if xin_sink == 1 && xin_role == XinRole.Adm {
        return xin_sink_step();
    }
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
@refines(rfxi_ref_admit, rfxi_abs_intake) fn xin_drain1(s: u64) -> u64 {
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
    if xin_role != XinRole.Adm && xn_pf_on() != 0 {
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
    let pos0 = xq_stat(xin_q[qi], 7);   // the run's first ring position (the tail)
    while j < n && j < 255 fuel 255 {
        let r = xq_at(c, f, j, XR_SZ);
        let ref = XAD_NONE;
        let pk = 0;
        if xin_role == XinRole.Adm && (xin_fwd_has(r) == 1 || xsn_kv_get(XSN_T_MP, r + XR_HASH) > xad_now) {
            // today's path decided it before (it forwarded it, or the
            // leader's mempool holds it): there again
            xad_refuse(r, XadRej.Fwd);
            xin_n_fwd = wadd(xin_n_fwd, 1);
        } else if xin_role != XinRole.Adm && mp_find(r + XR_HASH) != MP_NONE {
            // already pending as a general record (today's path took it,
            // xin_mfeed pools it: no pending cell of admission's), as
            // pl_admit's "already known" (admission's own process cannot
            // read the mempool: its forward table stands in, xin_fwd_has)
            xad_refuse(r, XadRej.Dup);
        } else if xin_fullt > 1 && load8(r + XR_HASH) % xin_fullt == 0 {
            // TL_XE_FULL_T=<n> (a test's, tests/xe/multi.sh S_FULL): a full
            // pool for each record whose hash's first byte n divides, the
            // same records at every validator
            xad_refuse(r, XadRej.Full);
        } else if xin_wn > 0 && xin_wb[xin_wbk(r)] != 0 && xin_rawok(r) == 1 {
            // a record of its sender (or of one in its bucket) is parked:
            // parked behind it, so a sender's records are decided in
            // arrival order
            if xin_park(s, wadd(pos0, j), r, raw, absz) == 0 {
                xin_n_wait = wadd(xin_n_wait, 1);
                wt = 1;
                break;
            }
            pk = 1;
        } else {
            xsn_unk = 0;
            ref = xe_adm_one(r, raw, absz);
            if ref == XAD_NONE && xsn_unk == 1 {
                // its sender's balance not published yet (asked for):
                // parked, and the records behind it go on (xin_wretry
                // decides it once the leader filled the cell); with the
                // parked table full it waits in its ring (and the records
                // behind it), the later ones' senders asked too
                xe_adm_unref(XadRej.Acct);
                if xin_park(s, wadd(pos0, j), r, raw, absz) == 0 {
                    xin_n_wait = wadd(xin_n_wait, 1);
                    wt = 1;
                    break;
                }
                pk = 1;
            }
        }
        if ref == XAD_NONE && pk == 0 {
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
            if (xr_flags(r2) & (XR_F_HOT | XR_F_SENDER)) == (XR_F_HOT | XR_F_SENDER) {
                let si = xai_find(r2 + XR_SENDER);
                if si >= XAD_NOIX {
                    si = XR_NOIDX;          // none yet: asked by address (xe_seam_node.tl xsn_bal_get)
                }
                xe_adm_bal(r2 + XR_SENDER, si, bufaddr(xin_tmp16));
            }
            i = i + 1;
        }
        xsn_unk = 0;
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


// ---- admission's parked records (its own process) ------------------------------

// Parked slot e's record copy.
@span(return, XR_SZ) fn xin_wrec(e: u64) -> u64 {
    return mem_sl(bufaddr(xin_wr), XIN_WRB, XR_SZ * (e & XIN_WNM), XR_SZ);
}

// Record r's sender bucket.
@total @span(r, XR_SZ) fn xin_wbk(r: u64) -> u64 {
    return (wmul(load64(r + XR_SENDER), 0x9E3779B97F4A7C15) >> 50) & XIN_WBM;
}

// 1 when record r has the hot shape and its recovered sender, and its raw
// bytes lie in its worker's arena within XAD_RAWC (else xe_adm_one refuses
// its shape, and it is never parked).
@total @span(r, XR_SZ) fn xin_rawok(r: u64) -> u64 {
    if (xr_flags(r) & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) {
        return 0;
    }
    let len = xr_raw_len(r);
    let off = load64(r + XR_RAW);
    if len > XAD_RAWC || off > xin_absz || len > xin_absz - off {
        return 0;
    }
    return 1;
}

// Admission's process: record r, at position pos of worker s's ring
// (its raw bytes in raw, the worker's arena of ab bytes), parked until the leader
// publishes its sender's balance: copied with its raw bytes, so its ring
// entry and arena bytes are released with the run, and its entry marked
// XadRej.Wait, which its worker takes as not decided yet. 1, or 0 when the
// parked table is full (nothing done).
@must @span(r, XR_SZ, raw, ab) fn xin_park(s: u64, pos: u64, r: u64, raw: u64, ab: u64) -> u64 {
    if xin_role != XinRole.Adm || s >= 16 || xin_rawok(r) == 0 {
        return 0;
    }
    if xin_wini == XinWini.No {
        xin_wini = XinWini.Yes;
        let i = 0;
        while i < XIN_WN fuel XIN_WN {
            xin_wfs[i & XIN_WNM] = XIN_WNM - (i & XIN_WNM);
            i = i + 1;
        }
        xin_wfn = XIN_WN;
    }
    if xin_wn >= XIN_WN || xin_wfn == 0 || xin_wfn > XIN_WN {
        return 0;
    }
    let len = xr_raw_len(r);
    let off = load64(r + XR_RAW);
    if len > XAD_RAWC || off > ab || len > ab - off {
        return 0;
    }
    xin_wfn = xin_wfn - 1;
    let e = xin_wfs[xin_wfn & XIN_WNM] & XIN_WNM;
    let x = xin_wrec(e);
    mem_copy(x, r, XR_SZ);
    mem_copy(mem_sl(bufaddr(xin_wx), XIN_WXB, XAD_RAWC * e, len), mem_sl(raw, ab, off, len), len);
    store64(x + XR_RAW, XAD_RAWC * e);
    xin_wsv[e] = s + 1;
    xin_wpv[e] = pos;
    let b = xin_wbk(x);
    xin_wb[b] = wadd(xin_wb[b], 1);
    xin_wo[xin_wn & XIN_WNM] = e;
    xin_wn = xin_wn + 1;
    xin_n_park = wadd(xin_n_park, 1);
    // its entry: not decided yet (the code bits, as xad_refuse writes them,
    // without counting a refusal)
    let fl = xad_vkeep(xr_flags(r), XadRej.Wait << 8);
    store64(r + XR_COLF, xr_colf_set(r, fl));
    return 1;
}

// Admission's process, at most once per XIN_WGAP ns while records are
// parked: each parked record whose sender's cell the leader filled since
// decided (xe_adm_one, in arrival order: a record stays behind an earlier
// one of its bucket still waiting), its verdict (the whole flags word)
// written into its ring entry, and its worker woken. How many decided.
fn xin_wretry() -> u64 {
    if xin_wn == 0 {
        return 0;
    }
    let now = xo_now();
    if wsub(now, xin_wt) < XIN_WGAP {
        return 0;
    }
    xin_wt = now;
    xin_ww = wadd(xin_ww, 1);
    let raw = mem_sl(bufaddr(xin_wx), XIN_WXB, 0, XIN_WXB);
    let wake = 0;
    let done = 0;
    let k = 0;
    let w = 0;
    let i = 0;
    while i < xin_wn && i < XIN_WN fuel XIN_WN {
        let e = xin_wo[i] & XIN_WNM;
        let x = xin_wrec(e);
        let b = xin_wbk(x);
        let left = 1;
        if xin_wbs[b] != xin_ww {
            // its cell known now? (an unknown one is asked again, at most
            // every XSN_RQMS; a sender with no index yet by address, as
            // xe_adm_one finds it: indexed only once admitted)
            let si = xai_find(x + XR_SENDER);
            if si >= XAD_NOIX {
                si = XR_NOIDX;
            }
            xsn_unk = 0;
            xe_adm_bal(x + XR_SENDER, si, bufaddr(xin_tmp16));
            if xsn_unk == 0 {
                let ref = xe_adm_one(x, raw, XIN_WXB);
                if ref == XAD_NONE && xsn_unk == 1 {
                    xe_adm_unref(XadRej.Acct);
                } else {
                    left = 0;
                    if ref == XAD_NONE {
                        xin_dup(x);
                        xin_fwd_note(x);
                    } else {
                        xin_n_adm = wadd(xin_n_adm, 1);
                        if k == 255 {
                            xin_fps(k);
                            k = 0;
                        }
                        xe_st32(mem_sl(bufaddr(xin_fb), 1024, (k & 255) * 4, 4), ref);
                        k = (k & 255) + 1;
                    }
                    let s = wsub(xin_wsv[e], 1) & 15;
                    let q = xq_ent(xin_q[xin_qi(s)], xin_wpv[e], XR_SZ);
                    store64(q + XR_COLF, xr_colf_of(x));
                    wake = wake | (1 << s);
                    xin_wsv[e] = 0;
                    xin_wb[b] = wsub(xin_wb[b], 1);
                    if xin_wfn < XIN_WN {
                        xin_wfs[xin_wfn & XIN_WNM] = e;
                        xin_wfn = xin_wfn + 1;
                    }
                    done = wadd(done, 1);
                }
            }
            xsn_unk = 0;
        }
        if left == 1 && w < XIN_WN {
            xin_wbs[b] = xin_ww;
            xin_wo[w] = e;
            w = w + 1;
        }
        i = i + 1;
    }
    xin_wn = w;
    xin_fps(k);
    if wake != 0 {
        // the verdicts before the workers' asleep words are read (as
        // xq_rel fences between its tail store and that read)
        xo_fence();
        let s = 0;
        while s < xin_k && s < 16 fuel 16 {
            if ((wake >> s) & 1) == 1 {
                rfr_wake(s);
            }
            s = s + 1;
        }
    }
    return done;
}

// A record admission refused as already pending (XadRej.Dup) answers as
// pl_admit would: its pl_validate (the expiring nonce's window, expiry and
// replay against the committed state) runs before its "already known". So
// one whose valid_before passed or lies past the window, or that the head
// already shows included (seen), goes on today's path instead (its error
// is pl_admit's: "expiring nonce transaction already included", ...).
// A transaction the head shows included (seen), in its window, is answered
// at once with pl_admit's replay error (XadRej.Incl: "expiring nonce
// transaction already included"), as pl_fail_expiring words it. In
// admission's own process a seen value its cache cannot know (the key's
// cell may have been overwritten: xe_seam_node.tl xsn_sunk) is today's
// path's to decide (XadRej.Seen kept), and a pending one stays "already
// known".
@span(r, XR_SZ) fn xin_dup(r: u64) -> u64 {
    let code = (xr_flags(r) >> 8) & 255;
    let now = xad_now;
    let vb = load64(r + XR_VB);
    if code == XadRej.Seen {
        if xsn_sunk == 1 {
            xsn_n_sx = wadd(xsn_n_sx, 1);
            return 0;
        }
        xad_refuse(r, XadRej.Incl);   // in its window: xe_adm_one checked that first
        return 0;
    }
    if code != XadRej.Dup {
        return 0;
    }
    xad_vb = vb;
    if vb <= now || vb - now > XAD_EXPIRY {
        xad_refuse(r, XadRej.Seen);   // today's path: pl_admit's expiry errors
    } else if xe_adm_seen(r + XR_SEEN) > now && xsn_sunk == 0 {
        xad_refuse(r, XadRej.Incl);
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
// (xsv_v0_sender), its gas limit (one RLP walk), its bytes (over a slot,
// XAD_RAWC, in a cell of xe_src.tl's big store its record names: a deploy,
// big calldata, a P256 or WebAuthn signature). Up to 255 a pass; a full
// pool, or no free cell for bytes over a slot, leaves the rest for a later
// pass. Only an entry the big store cannot hold (empty or over XBG_MAX, the
// mempool's own cap: none) is left to the mempool, counted (xin_n_big: the
// stats line's big, an alert; never proposed). The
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
        if mp_st[s] != MpState.Free && xin_aon == 1 {
            // admission's own process cannot read the mempool: its hash in
            // the leader's table instead (xe_seam_node.tl XSN_T_MP)
            xsn_kv_put(XSN_T_MP, mp_hash_of(s), wadd(xin_lts(), XSN_MPT), xin_lts());
        }
        if mp_st[s] != MpState.Free {
            let n = mp_len[s & (MP_N - 1)];
            if n == 0 || n > XBG_MAX {
                xin_n_big = wadd(xin_n_big, 1);
            } else {
                let raw = mp_raw_of(s, n);
                let bc = XBG_NONE;
                if n > XAD_RAWC {
                    bc = xbg_take(n);
                    if bc == XBG_NONE {
                        break;               // no free cell: from q next pass
                    }
                    mem_copy(xbg_at(bc, n), raw, n);
                }
                let x = bufaddr(xin_mrec);
                let i = 0;
                while i < 32 fuel 32 {
                    store64(x + i * 8, 0);
                    i = i + 1;
                }
                if bc != XBG_NONE {
                    store64(x + XR_RAW, wadd(XR_RAW_BIG, bc));
                }
                let h = mp_hash_of(s);
                mem_copy(x + XR_HASH, h, 32);
                xr_set_len(x, n, 0);
                store64(x + XR_GAS, xsv_v0_gas(raw, n));
                store64(x + XR_VB, mp_vb_of(raw, n));    // its valid_before (0: none), for xe_pipe.tl xpp_expired
                store64(x + XR_POS, q);
                let fl = 0;
                if xsv_v0_sender(h, x, s & (MP_N - 1)) == 1 {
                    fl = XR_F_SENDER;
                }
                xr_set_colf(x, XR_NOCOL, XR_NOCOL, fl);
                xr_set_idx(x, XR_NOIDX, XR_NOIDX);
                let ref = XAD_NONE;
                if bc == XBG_NONE {
                    ref = xe_adm_put(x, raw, n);
                } else {
                    ref = xe_adm_putb(x);
                }
                if ref == XAD_NONE {
                    xbg_free(bc);
                    break;                   // the pool is full: from q next pass
                }
                xbg_own(bc, ref);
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

// Transactions the general tier never proposes (empty, or over the big
// store's XBG_MAX: xin_mfeed): 0 unless something is wrong.
@insns(10)
@total fn xin_unprop() -> u64 {
    return xin_n_big;
}

// The stats line's big store fields (xe_src.tl): " bigraw <raws stored>/<cells
// taken now>/<taken back>/<passes stopped for want of a cell>".
var xin_m_bg: [u8; 8] = " bigraw ";
fn xin_bigline() -> u64 {
    na_eputs(bufaddr(xin_m_bg), 8);
    na_enum(xe_src_big(0));
    na_eput(47);
    na_enum(xe_src_big(1));
    na_eput(47);
    na_enum(xe_src_big(2));
    na_eput(47);
    na_enum(xe_src_big(3));
    return 0;
}

// Admission's stats line, once a second: records drained / admitted /
// published to the leader / freed by it / pooled.
var xin_m_st: [u8; 32] = "node: xin in/adm/rdy/fin/pool ";
var xin_m_ref: [u8; 16] = " refused";
var xin_m_mp: [u8; 16] = " mp/big/fp ";
var xin_m_flt: [u8; 24] = " flt proc/xe/fw/fwxe ";
@insns(81500)
@total fn xin_stats() -> u64 {
    if xin_role != XinRole.Lead {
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
    xin_mf_stats();
    return 0;
}
var xin_m_mf: [u8; 8] = " mf ";

// The consensus process's line ends: the big store's fields, then pool slots
// given back twice (xe_adm_dgive: 0 unless a ref is freed twice), last so the
// fields before keep their places and tests/xe/in.sh reads it at the end.
fn xin_stats_end() -> u64 {
    xin_bigline();
    na_eputs(bufaddr(xin_m_dg), 7);
    na_enum(xe_adm_dgive(0));
    return 0;
}

// The stats line's mempool-file field (xin_mf_take on): " mf <staged>/
// <dropped>/<forwarded>", every worker's.
@total fn xin_mf_stats() -> u64 {
    if xin_mf_fd != 0 {
        // the mempool file's lines the workers staged / dropped / forwarded (xin_mf_step)
        let ms = 0;
        let mx = 0;
        let mg = 0;
        let w2 = 0;
        while w2 < xin_k && w2 < 16 fuel 16 {
            ms = wadd(ms, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w2 + 24, 8)));
            mx = wadd(mx, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w2 + 32, 8)));
            mg = wadd(mg, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w2 + 40, 8)));
            w2 = w2 + 1;
        }
        na_eputs(bufaddr(xin_m_mf), 4);
        na_enum(ms);
        na_eput(47);
        na_enum(mx);
        na_eput(47);
        na_enum(mg);
    }
    return 0;
}

// The stats line with admission in its own process (xin_lstep): the same
// fields, admission's counters from its control page lines, then its own.
@total fn xin_lstats() -> u64 {
    if xin_role != XinRole.Lead {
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
    na_enum(wadd(xin_sv(ap, 4, 0), wsub(xe_adm_pooled(), wmul(ap, xin_alo))));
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
    xin_mf_stats();
    xin_bigline();
    if ap == 1 {
        // admission's process: cpu + 1, passes a ring waited behind a record
        // whose sender's balance is not published (the parked table full),
        // sent today's path again, asks (dropped), the leader's fills on
        // asks, refreshes at finalization, token reads, key table cells
        // put (admission's seen values, the leader's mempool hashes), taken
        // back, overwritten early (both), records sent today's path for a
        // seen value the cache could not know, its passes, sleeps, page
        // faults, records parked for a balance
        na_eputs(bufaddr(xin_m_ap), 69);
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
        na_enum(wadd(xsn_count(5), xin_sva(XIN_C_AS)));
        na_eput(47);
        na_enum(xsn_count(6));
        na_eput(47);
        na_enum(wadd(xsn_count(7), xin_sva(XIN_C_AS + 8)));
        na_eput(47);
        na_enum(xin_sva(XIN_C_SX));
        na_eput(47);
        na_enum(xin_sv(1, 10, 0));
        na_eput(47);
        na_enum(xin_sv(1, 11, 0));
        na_eput(47);
        na_enum(xin_sv(1, 13, 0));
        na_eput(47);
        na_enum(xin_sv(1, 15, 0));
    }
    // the workers' listed positions found freed (xin_fw_answers: 0)
    let st = 0;
    w = 0;
    while w < xin_k && w < 16 fuel 16 {
        st = wadd(st, load64(mem_sl(xin_ctlp(), 4096, XIN_C_FLT + 64 * w + 16, 8)));
        w = w + 1;
    }
    na_eputs(bufaddr(xin_m_fwq), 11);
    na_enum(st);
    // admission's time in passes that had work (us)
    na_eputs(bufaddr(xin_m_ab), 10);
    na_enum(xin_sv(ap, 14, xin_abusy) / 1000);
    if ap == 1 && xin_ak > 1 {
        // each shard's records drained, admitted, time in passes with work
        // (us), index asks (shards but 0: sent; shard 0: answered), sleeps
        na_eputs(bufaddr(xin_m_sh), 32);
        let j = 0;
        while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
            na_eput(32);
            na_enum(j);
            na_eput(58);
            na_enum(xin_shw(j, XIN_C_A));
            na_eput(47);
            na_enum(xin_shw(j, XIN_C_A + 8));
            na_eput(47);
            na_enum(xin_shw(j, XIN_C_A + 112) / 1000);
            na_eput(47);
            na_enum(xin_shw(j, XIN_C_IXA));
            na_eput(47);
            na_enum(xin_shw(j, XIN_C_A + 88));
            j = j + 1;
        }
    }
    // pool slots given back twice: the leader's own (its general records')
    // and admission's processes' (their control page words), last
    let dg = xe_adm_dgive(0);
    if ap == 1 {
        dg = wadd(dg, xin_sva(XIN_C_DG));
    }
    na_eputs(bufaddr(xin_m_dg), 7);
    na_enum(dg);
    na_eput(10);
    na_eflush();
    return 0;
}

var xin_m_ab: [u8; 16] = " abusy_us ";
var xin_m_fwq: [u8; 16] = " fwq stale ";
var xin_m_dg: [u8; 8] = " dgive ";
var xin_m_ap: [u8; 72] = " ap cpu/wait/fwd/ask/askd/fill/ref/tok/sp/sd/ev/sx/pass/nap/flt/park ";
var xin_m_sh: [u8; 40] = " shards in/adm/busy_us/ixask/nap";

// The stats line's counter i (16 + k: refusals of code k): admission's
// processes' (their control page words, xin_sso) summed over the shards
// (the CPU, 12, shard 0's) when ap is 1, else v.
fn xin_sv(ap: u64, i: u64, v: u64) -> u64 {
    if ap != 1 || i >= 32 {
        return v;
    }
    if i == 12 {
        return xin_shw(0, XIN_C_A + 96);
    }
    return xin_sva(XIN_C_A + 8 * i);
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
// the workers' xin_full_at() keeps its meaning), the counters. What it did.
fn xin_astep() -> u64 {
    if xin_role != XinRole.Adm {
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
    if xin_aj != 0 {
        // how far shard 0 answered this shard's index asks (xe_seam_node.tl xsn_ixneed)
        xsn_ixdone = load64(mem_sl(xin_ctlp(), 4096, XIN_C_IX + 8 * (xin_aj & 7), 8));
    }
    if xin_apend() == 0 {
        if (xin_n_pass & 1023) == 0 {
            xin_apub();
        }
        return 0;
    }
    let tb0 = imp_fast_ns();
    let total = xin_fins();
    // the parked records the leader's fills decide, before the newer ones
    total = wadd(total, xin_wretry());
    if xin_aj == 0 && xin_ak > 1 {
        // the other shards' index asks answered
        total = wadd(total, xin_ixserve());
    }
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        total = wadd(total, xin_drain1(s));
        s = s + 1;
    }
    total = wadd(total, xin_ready());
    if total != 0 {
        xin_abusy = wadd(xin_abusy, wsub(imp_fast_ns(), tb0));
    }
    // the pooled count for the workers' xin_full_at(): with one shard its whole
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

// Admission's process: 1 when a worker's ring, the fin ring or (shard 0)
// another shard's index ask ring holds entries it has not released (two
// shared words a ring, no clock read), or records are parked.
@total fn xin_apend() -> u64 {
    if xin_wn != 0 || wsub(xq_stat(xin_fq, 6), xq_stat(xin_fq, 7)) != 0 {
        return 1;
    }
    let s = 0;
    while s < xin_k && s < 16 fuel 16 {
        let q = xin_q[xin_qi(s)];
        if wsub(xq_stat(q, 6), xq_stat(q, 7)) != 0 {
            return 1;
        }
        s = s + 1;
    }
    if xin_aj == 0 {
        let j = 1;
        while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
            if wsub(xq_stat(xin_ixq[j], 6), xq_stat(xin_ixq[j], 7)) != 0 {
                return 1;
            }
            j = j + 1;
        }
    }
    return 0;
}

// Admission's process: the pool slots its shard holds now (its xe_adm
// counts every slot outside its range as taken; with one shard, its
// pooled count less the leader's general slots).
@total fn xin_own() -> u64 {
    return wsub(xe_adm_pooled(), wsub(xin_cap, wsub(xin_plo(xin_aj + 1), xin_plo(xin_aj))));
}

// Shard 0: the other shards' index asks answered: each address inserted
// into the account index (xai_insert, as shard 0's own xe_adm_idx), then
// that shard told up to which ask (its word on shard 0's line). How many.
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
    xin_n_ixa = wadd(xin_n_ixa, n);
    return n;
}

// Shard j's block of the stats page (shards but 0; shard 0 writes the
// control page's words, as the one admission process does).
// Before the page is mapped (never, past xin_init) a block of no page,
// so the stats are lost rather than the process halted.
var xin_ssz: [u8; 512];
@span(return, XIN_SSB) fn xin_ssp(j: u64) -> u64 {
    if xin_sst == 0 {
        return mem_sl(bufaddr(xin_ssz), XIN_SSB, 0, XIN_SSB);
    }
    return mem_sl(xin_sst, 4096, XIN_SSB * (j & 7), XIN_SSB);
}

// Where admission shard j keeps its control page word at offset o (one of
// XIN_C_A's 16, XIN_C_AR's 16, XIN_C_AS's 2, XIN_C_SX, XIN_C_DG,
// XIN_C_IXA): shard 0 on the control page, the others in their block of
// the stats page (XIN_SSB's layout). Its offset there, or XIN_SSB when o
// is none of them.
@total fn xin_sso(o: u64) -> u64 {
    if o >= XIN_C_A && o < XIN_C_A + 256 {
        return o - XIN_C_A;
    }
    if o >= XIN_C_AS && o < XIN_C_AS + 16 {
        return 256 + (o - XIN_C_AS);
    }
    if o == XIN_C_SX {
        return 272;
    }
    if o == XIN_C_DG {
        return 280;
    }
    if o == XIN_C_IXA {
        return 288;
    }
    return XIN_SSB;
}

// Admission's process: its word o (xin_sso) set to v.
fn xin_ast(o: u64, v: u64) -> u64 {
    if xin_aj == 0 {
        store64(mem_sl(xin_ctlp(), 4096, o & 4088, 8), v);
        return 0;
    }
    let b = xin_sso(o);
    if b < XIN_SSB {
        store64(mem_sl(xin_ssp(xin_aj), XIN_SSB, b & 504, 8), v);
    }
    return 0;
}

// The leader: shard j's word o (xin_sso).
fn xin_shw(j: u64, o: u64) -> u64 {
    if j == 0 {
        return load64(mem_sl(xin_ctlp(), 4096, o & 4088, 8));
    }
    let b = xin_sso(o);
    if b >= XIN_SSB || j >= xin_ak {
        return 0;
    }
    return load64(mem_sl(xin_ssp(j), XIN_SSB, b & 504, 8));
}

// The leader: word o (xin_sso) summed over the shards.
fn xin_sva(o: u64) -> u64 {
    let t = 0;
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        t = wadd(t, xin_shw(j, o));
        j = j + 1;
    }
    return t;
}

// The gas limit admission caps a transaction's at, at a head of block gas
// limit gl and per-transaction gas cap cap (gp(GP_TX_GAS_CAP), 0: none):
// the lower of the two, as af_hchk refuses gl > glh || (gcap != 0 &&
// gl > gcap).
@total fn xin_gcap(gl: u64, cap: u64) -> u64 {
    if cap != 0 && cap < gl {
        return cap;
    }
    return gl;
}

// Admission's process: the head facts the leader published (xin_lhead),
// taken when they changed. 1 when they did.
@refines(rfxi_ref_admit, rfxi_abs_intake) fn xin_ahead() -> u64 {
    let c = xin_ctlp();
    let v = load64(c + XIN_C_HEAD);
    if v == xin_ahd[0] || (v & 1) == 1 {
        return 0;
    }
    let ts = load64(c + XIN_C_HEAD + 8);
    let gl = load64(c + XIN_C_HEAD + 16);
    let num = load64(c + XIN_C_HEAD + 24);
    let cap = load64(c + XIN_C_HEAD + 32);
    let bf = load64(c + XIN_C_HEAD + 40);
    if load64(c + XIN_C_HEAD) != v {
        return 0;
    }
    xin_ahd[0] = v;
    xin_ahd[1] = ts;
    xin_ahd[2] = gl;
    xin_ahd[3] = num;
    xe_adm_head(ts, bf, xin_gcap(gl, cap));
    xsn_hd = num;
    return 1;
}

// Admission's process: its counters onto its shard's block of the stats
// page (the leader's stats line sums them), the page faults every 1,024
// passes.
fn xin_apub() -> u64 {
    xin_ast(XIN_C_A, xin_n_in);
    xin_ast(XIN_C_A + 8, xin_n_adm);
    xin_ast(XIN_C_A + 16, xin_n_rdy);
    xin_ast(XIN_C_A + 24, xin_n_fin);
    xin_ast(XIN_C_A + 32, xin_own());
    xin_ast(XIN_C_A + 40, xin_n_fp);
    xin_ast(XIN_C_A + 48, xin_n_wait);
    xin_ast(XIN_C_A + 56, xin_n_fwd);
    xin_ast(XIN_C_A + 64, xsn_count(0));
    xin_ast(XIN_C_A + 72, xsn_count(1));
    xin_ast(XIN_C_A + 80, xin_n_pass);
    xin_ast(XIN_C_A + 88, xin_n_nap);
    xin_ast(XIN_C_A + 96, xin_acpu);
    xin_ast(XIN_C_A + 112, xin_abusy);
    xin_ast(XIN_C_AS, xsn_count(5));
    xin_ast(XIN_C_AS + 8, xsn_count(7));
    xin_ast(XIN_C_SX, xsn_count(8));
    xin_ast(XIN_C_DG, xe_adm_dgive(0));
    xin_ast(XIN_C_A + 120, xin_n_park);
    xin_ast(XIN_C_IXA, wadd(xin_n_ixa, xsn_n_ixa));
    if (xin_n_pass & 1023) == 0 {
        xin_ast(XIN_C_A + 104, wsub(xo_faults(), xin_f0));
    }
    let k = 0;
    while k < 16 fuel 16 {
        xin_ast(XIN_C_AR + 8 * k, xad_n_ref[k]);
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
    if xin_role != XinRole.Adm {
        return 0;
    }
    let fl = xr_flags(r);
    let code = (fl >> 8) & 255;
    if (fl & (XR_F_HOT | XR_F_SENDER)) != (XR_F_HOT | XR_F_SENDER) || code == 0 || code == XadRej.Dup || code == XadRej.Full || code == XadRej.Incl {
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
@run(report) fn xin_lstep() -> u64 {
    if xin_popd == 0 {
        xin_popd = 1;
        xin_pop_tables();
        xin_pop_leader();   // the leader's tables: not admission's process's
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
// number, per-transaction gas cap, base fee: pl_admit's pending line)
// when they changed, and the token policies read again at a new number.
@refines(rfxi_ref_admit, rfxi_abs_intake) fn xin_lhead() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    let gl = load64(imp_env_m() + BE_GAS_LIMIT);
    if gl == 0 {
        gl = 18446744073709551615;
    }
    let ts = load64(imp_env_m() + BE_TIMESTAMP);
    let num = load64(imp_env_m() + BE_NUMBER);
    // the fork's per-transaction gas cap from the head's gas table (0:
    // none), as af_facts takes it for af_hchk: admission's process has no
    // table of its own
    let cap = gp(GP_TX_GAS_CAP);
    let bf = load64(imp_env_m() + BE_BASE_FEE);
    let c = xin_ctlp();
    let v = load64(c + XIN_C_HEAD);
    if v != 0 && load64(c + XIN_C_HEAD + 8) == ts && load64(c + XIN_C_HEAD + 16) == gl && load64(c + XIN_C_HEAD + 24) == num && load64(c + XIN_C_HEAD + 32) == cap && load64(c + XIN_C_HEAD + 40) == bf {
        return 0;
    }
    store64(c + XIN_C_HEAD, wadd(v | 1, 0));
    store64(c + XIN_C_HEAD + 8, ts);
    store64(c + XIN_C_HEAD + 16, gl);
    store64(c + XIN_C_HEAD + 24, num);
    store64(c + XIN_C_HEAD + 32, cap);
    store64(c + XIN_C_HEAD + 40, bf);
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
    let i = 0;
    while i < n && i < XIN_RQN fuel XIN_RQN {
        let e = xq_at(c, f, i, XSN_RQE);
        let w = load64(e);
        let a = mem_sl(e, XSN_RQE, 8, 20);
        if (w & 255) == XsnRk.Bal {
            xsn_bal_fill(w >> 8, a, xin_lhd, 0, 0);
        } else if (w & 255) == XsnRk.New {
            xsn_new_fill(a, xin_lhd);
        } else if (w & 255) == XsnRk.Tok {
            xsn_tok_add(a);
        }
        i = i + 1;
    }
    xq_rel(c, f, n);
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
    if xin_role == XinRole.Lead && xin_aon == 1 && r >= xin_alo {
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
    let p = xin_lpick(r);
    if p == 0 {
        return 0;
    }
    xin_lread(wsub(p, 1), r);
    return 1;
}

// xin_lref's first half: the sender of admission's ref r to read again, as
// its index + 1, once a step a sender; 0 none (xsa_flush picks a step's
// senders first, then reads them with their state prefetched ahead).
fn xin_lpick(r: u64) -> u64 {
    if xin_role != XinRole.Lead || xin_aon != 1 || r >= xin_alo {
        return 0;
    }
    // the sender's index in admission's account index (shared, its one
    // writer admission's process): the record's own XR_IDX, which
    // admission wrote, when xi's indexes are that index (xe_idx.tl xi_ax:
    // TL_XE=3's x3_prep keeps it, and any index xi gives is the same
    // one); else (xi's own indexes overwrite it) found in the index. A
    // sender admission admitted is in the index's cells (one in its stash
    // has no cell and goes today's path).
    let x = xe_src_rec(r);
    let si = XAI_NONE;
    if xi_ax == 1 {
        si = xr_sender_idx(x);
    } else {
        si = xai_find(x + XR_SENDER);
    }
    if si >= XAD_NOIX {
        return 0;
    }
    // once a step a sender: a direct-mapped table of the step and index
    // (an index past 24 bits is read again every time)
    if si < 16777215 {
        let h = si & 32767;
        let k = (xin_lstep_n << 24) | wadd(si, 1);
        if xin_rfk[h] == k {
            return 0;
        }
        xin_rfk[h] = k;
    }
    return wadd(si, 1);
}

// xin_lref's second half: sender si (xin_lpick's) of ref r read again. Its
// balances key: xi's record of the account holds it (XA_BKEY) once the
// kernel met it; else xsn_bal_fill hashes it.
fn xin_lread(si: u64, r: u64) -> u64 {
    let bk = xi_bkey(si);
    if bk != 0 {
        xsn_bal_h = xin_lbh(si);
    }
    xsn_bal_fill(si, xe_src_rec(r) + XR_SENDER, xin_lhd, 1, bk);
    xsn_bal_h = 0;
    return 0;
}

// pathUSD's token id in xi's records (xe_idx.tl xi_trec), found from the
// table (read only: xi_tokid takes an id) once, or once a head while it
// names none (xin_ptid XE_NTOK); 0 in xin_ptid_hd: not looked for yet.
var xin_ptid: u64;
var xin_ptid_hd: u64;
fn xin_lptid() -> u64 {
    if xin_ptid_hd != 0 && (xin_ptid < XE_NTOK || xin_ptid_hd == wadd(xin_lhd, 1)) {
        return xin_ptid;
    }
    xin_ptid_hd = wadd(xin_lhd, 1);
    let p = bufaddr(xsn_path);
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        let r = xi_trec(t);
        if load64(r + XT_USED) != 0 && load64(r + 12) == load64(p) && load64(r + 20) == load64(p + 8) && load32(r + 28) == load32(p + 16) {
            xin_ptid = t;
            return t;
        }
        t = t + 1;
    }
    xin_ptid = XE_NTOK;
    return XE_NTOK;
}

// Sender si's pathUSD balances slot record as xe's kernel last wrote it
// (xi's record XA_HB: a handle the store checks), 0 none. Only with xi_ax
// (si is xi's index: xi_bkey(si) != 0).
fn xin_lbh(si: u64) -> u64 {
    let t = xin_lptid();
    if t >= XE_NTOK || si >= XI_MAX {
        return 0;
    }
    return load64(xi_rec(si) + XA_HB + 8 * t);
}

// Hints ahead of xin_lread(si, r), whose reads were DRAM misses: stage 0
// xi's record of the account, its balance cell and the state's account
// cell; 1 the account record; 2 pathUSD's balances[a] slot's cell; 3 its
// record (store/state.tl bk_state_sprefetch). Reads nothing it writes.
fn xin_lpf(si: u64, r: u64, stage: u64) -> u64 {
    if si >= XI_MAX {
        return 0;
    }
    let a = xe_src_rec(r) + XR_SENDER;
    if stage == 0 {
        if xi_ax == 1 && xi_okm != 0 {
            prefetch(xi_okp(si));
            prefetch(xi_rec(si) + XA_BKEY);
        }
        if xsn_bal0 != 0 && si < xsn_baln {
            prefetch(xsn_balc(si));
        }
        return bk_state_sprefetch(a, a, 2);
    }
    if stage == 1 {
        if xi_bkey(si) != 0 && xin_ptid_hd != 0 && xin_ptid < XE_NTOK {
            prefetch(xi_rec(si) + XA_HB + 8 * xin_ptid);
        }
        return bk_state_sprefetch(a, a, 3);
    }
    if xi_bkey(si) == 0 {
        return 0;
    }
    // with the slot's record at hand (xin_lbh): the record, the capture
    // set cells and the overlay record xin_lread's read takes
    // (node/state_full.tl bk_state_head_spf), not the slot's lookup
    let h = xin_lbh(si);
    if h != 0 {
        if stage == 2 {
            bk_state_head_spf(h, 0);
            return bk_state_head_spf(h, 1);
        }
        return bk_state_head_spf(h, 2);
    }
    // the slot is pathUSD's (xe_seam_node.tl xsn_bal_read_k reads
    // balances[a] of xsn_path), so its cell is found under pathUSD's
    // account record, not the sender's
    return bk_state_sprefetch(bufaddr(xsn_path), mem_sl(xi_rec(si), XI_REC, XA_BKEY, 32), stage - 2);
}

// The leader: its head's timestamp (s), 0 before it has one.
fn xin_lts() -> u64 {
    if imp_env == 0 {
        return 0;
    }
    return load64(imp_env_m() + BE_TIMESTAMP);
}

// The leader, once a second: admission's process still runs (it is this
// process's child); the node stops when it died, its intake gone.
var xin_m_dead: [u8; 48] = "node: xin admission process died, status ";
fn xin_lalive() -> u64 {
    let j = 0;
    while j < xin_ak && j < XIN_KMAX fuel XIN_KMAX {
        let pid = xin_apids[j];
        if pid != 0 && xo_wait4(pid, 1, RT_CH_XE_INTAKE) == pid {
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
