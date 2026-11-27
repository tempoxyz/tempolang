// RPC admission microbenchmark (docs/engine/microbench.md, "RPC
// admission"): the CPU the validator's mempool process spends admitting one
// eth_sendRawTransaction (node/rpc_pool.tl pl_admit, TL_SPLITVAL's mempool
// process: spv_role 2, so pl_sink_add is node/val_rpc.tl's spv_sink onto the
// ready ring), per transaction and per stage, offline: no sockets, no
// front-worker rings, the state in memory (STATE_FILES=full). Built with the
// validator's sources (scripts/node-witness/build-valrpc.sh with
// DRIVER=src-tl/drivers/engine_admit.tl) by scripts/engine/admit_bench.sh,
// and by tests/node/adm_fast/run.sh (COUNT 2).
//
// usage: engine_admit [N [RUNS [COUNT]]] < input
// input: src-tl/node/genesis.sh <genesis> - lines (C, V, A, S, E: block 0
// is built from the alloc's state root, as drivers/node_build.tl does), then
//   F <address, 40 hex>   an alloc account at nonce 1 holding 2^100 units of
//                         pathUSD (0x20c0..00) and AlphaUSD (0x20c0..01)
//                         (drivers/node_build.tl's F lines)
//   X <sender> <kind> 0x<signed EIP-2718 bytes>   drivers/node_load.tl lines
//   M, N, Q               alloc storage (tests/node/adm_fast: ea_mline,
//                         ea_nline, ea_qline below)
// The first N (default 20000, at most EA_MAXN and below the pending
// subpool's cap) X lines are admitted. Senders are recovered once at setup
// (scalar, untimed) for the supplied-sender stages.
//
// Each pass admits all N into an empty pool, as the mempool process admits
// them from the rings (the raw bytes copied into pl_buf first, as
// vr_fr_one does), after one warm-up pass; the pool is emptied (pl_remove
// of every entry, the ready ring drained) between passes, untimed. Times
// are process CPU time (clock_gettime(CLOCK_PROCESS_CPUTIME_ID)), printed
//   admit <stage> <best ns/tx> <median ns/tx>
// over RUNS passes (default 7):
//   pl_admit        the node's own pl_admit (for a 0x76 always its scalar
//                   recover_sender), whole
//   seq_rec         the same steps called one by one from this driver
//                   (ea_seq: pl_admit's sequence, its pl_validate and
//                   pl_exec copied line for line so their parts can be
//                   timed), recovering the sender: must match pl_admit
//   seq_sup         the same with the sender supplied (copied from setup's
//                   recovery, as a front worker's sender would be for a
//                   0x76 if pl_admit took it), no recovery
//   t_<stage>       seq_sup's stages timed one by one within a pass (one
//                   clock read at each boundary, its calibrated cost, the
//                   clock line, subtracted per stage), and t_recover the
//                   sender recovery in the same pass with recovery:
//     copy        raw bytes into pl_buf (vr_fr_one's mem_copy)
//     head_env    pl_head_env (cached per head)
//     decode      rs_pool_mark, pl_decode (rlp_list, copy, dec_tx)
//     keccak      the tx hash, keccak256 of the raw bytes
//     sender      supplied: 20 bytes copied (recover: recover_sender)
//     sc_note     pl_sc_note (sc_put into the builder's sender cache)
//     fields      rpc_acct_known, pl_fields, pl_shed_new
//     stateless   pl_validate's checks before pl_exec (pl_fields again,
//                 pl_aa_limits, valid_before, valid_after, chain id)
//     blk_begin   pl_exec's state_begin_block, exec_block_begin,
//                 gas_set_fork and flags
//     exec_tx     exec_tx -> handler.tl hd_aa, validation only (hd_vonly),
//                 or node/adm_fast.tl's af_admit when it accepts (then
//                 blk_begin and abort are 0; TL_ADM_FAST=0 turns it off)
//     abort       state_abort
//     nonce_low   the nonce-too-low read (skipped for expiring nonces)
//     find        pl_find_hash, pl_find_slot
//     room        pl_admit_room
//     put         pl_free_slot, pl_put (raw copy, indexes), rs_pool_release
//     place       pl_place
//     fit         pl_fit
//     announce    pl_announce_new -> pl_announce: pl_sink_add -> spv_sink
//                 (ready-ring record: header 152 B + raw), the pending
//                 filter ring copy (pla_*), rpc_pending_add
//     t_sum       their sum (supplied sender)
//   sink            spv_sink alone, per pooled entry (part of announce)
//   x_blk_abort     pl_exec's per-transaction block alone: state_begin_block,
//                   exec_block_begin (sx_reset: the execution's account and
//                   slot cache starts empty; the EIP-2935 and system-contract
//                   block-begin writes), state_abort
//   x_blk_warm_pc   the same with hd_aa's tp_warm_precompiles inside: each
//                   precompile account loaded from the state again (its
//                   excess over x_blk_abort is that load, per transaction)
// Per block, with the N entries pooled (block_* lines in us per call, and
// ns per tx amortized over a 40,000-transaction block):
//   block_scan      rpool_on_block on a head with no transactions: the
//                   PL_N scan expiring entries force, pl_announce_new and
//                   pl_sink_lost
//   block_reoffer   the same after the builder lost one (pl_sink_lost 1):
//                   every pending entry offered to spv_sink again
//   block_included  rpool_on_block's included-transaction part for a block
//                   that included all N: pl_find_hash and pl_remove each,
//                   then pl_sender_pass per transaction (called in its
//                   order from this driver; the pool refilled untimed)
// Checks (exit 1, "admit FAIL <code>"): every pass admits every
// transaction (result 0), seq_rec and pl_admit agree, and a duplicate is
// refused as "already known" ("admit dup").
// COUNT 1 (the count build, drivers/engine_admit_state.tl as the state
// front): one seq_rec pass and one pl_admit pass with every state call
// counted, "admit reads <stage> <kind>=<per tx x 100> ..." per stage and
// "admit read0 ..." for each state call of tx 0 (kind, stage, address,
// slot). COUNT 2: ea_diff below. COUNT 3: the same through the front
// workers' rings (ea_stage: each transaction staged as
// node/rpc_workers.tl rfr_dispatch stages it, with node/rpc_fw.tl
// fw_sender's sender and node/adm_fast.tl precompute, then admitted by
// node/val_rpc.tl vr_fr_one as vr_fr_drain admits it; TL_ADM_PRE=0 leaves
// the precompute unused). COUNT 4: COUNT 3 with stale heads: five of every
// six transactions staged against a published head that is not the
// validator's (timestamp +1 or -1, chain id 1338, gp(GP_TX) - 1, gas limit
// - 1), so their precompute must go unused.
//
// Ring passes (after the stages, in the timed run): every transaction
// staged once (untimed, as a front worker would), then vr_fr_one over them
// as the validator's serial part, with the precompute used and unused:
//   ring_pre, ring_nopre            all N into an empty pool, each admitted
//   ring_full_pre, ring_full_nopre  the first half admitted (untimed) under
//                                   a pending cap of half, then the second
//                                   half, each refused "txpool is full" as
//                                   at a full pool (per tx of that half)
//
// Checked: the node code it drives (node/rpc_pool.tl, val_rpc.tl, propose.tl,
// import.tl, the state front and backend) is @legacy, and is reached only
// through the one-line @trusted forwarders below (eal_*), each with its row
// in docs/ARCHITECTURE.md's trusted table; the few raw reads of the pool's
// arena blocks (pl_env, the ready ring's control words, rpc_emsg) go through
// the accessors after them. The driver's own buffers are fixed global
// arrays.

const EA_MAXN = 49152;
const EA_RAW = 1024;
const EA_NS = 20;
const EA_LOGN = 256;
const EA_BLK = 40000;
const EA_PC = 1048576;

// ---- the legacy node code it drives: one-line forwarders -------------------

@trusted("node/rpc_pool.tl's pl_init (@legacy, not checked yet)") fn eal_pl_init() -> u64 { return pl_init(); }
@trusted("node/rpc_pool.tl's pl_head_env (@legacy, not checked yet)") fn eal_pl_head_env() -> u64 { return pl_head_env(); }
@trusted("node/rpc_pool.tl's pl_decode of the n bytes at pl_buf (@legacy, not checked yet)") fn eal_pl_decode(n: u64) -> u64 { return pl_decode(n); }
@trusted("node/rpc_pool.tl's pl_admit of the n bytes at pl_buf (@legacy, not checked yet)") fn eal_pl_admit(n: u64) -> u64 { return pl_admit(n); }
@trusted("node/rpc_pool.tl's pl_find_hash of the 32 bytes at h32 (@legacy, not checked yet)") fn eal_pl_find_hash(h32: u64) -> u64 { return pl_find_hash(h32); }
@trusted("node/rpc_pool.tl's pl_find_slot of the 20 bytes at a20 (@legacy, not checked yet)") fn eal_pl_find_slot(a20: u64) -> u64 { return pl_find_slot(a20); }
@trusted("node/rpc_pool.tl's pl_shed_new (@legacy, not checked yet)") fn eal_pl_shed_new() -> u64 { return pl_shed_new(); }
@trusted("node/rpc_pool.tl's pl_fields of decoded slot t (@legacy, not checked yet)") fn eal_pl_fields(t: u64) -> u64 { return pl_fields(t); }
@trusted("node/rpc_pool.tl's pl_aa_limits of struct slot s (@legacy, not checked yet)") fn eal_pl_aa_limits(s: u64) -> u64 { return pl_aa_limits(s); }
@trusted("node/rpc_pool.tl's pl_intrinsic of decoded slot t (@legacy, not checked yet)") fn eal_pl_intrinsic(t: u64) -> u64 { return pl_intrinsic(t); }
@trusted("node/rpc_pool.tl's pl_state_nonce of the 20 bytes at a20 and the 32-byte key32 (@legacy, not checked yet)") fn eal_pl_state_nonce(a20: u64, kind: u64, key32: u64) -> u64 { return pl_state_nonce(a20, kind, key32); }
@trusted("node/rpc_pool.tl's pl_admit_room (@legacy, not checked yet)") fn eal_pl_admit_room(n: u64) -> u64 { return pl_admit_room(n); }
@trusted("node/rpc_pool.tl's pl_lost_fill of pl_lfpk(the 20 bytes at a20, kind, the 32-byte key32) (@legacy, not checked yet)") fn eal_pl_lost_fill(a20: u64, kind: u64, key32: u64, nonce: u64) -> u64 { return pl_lost_fill(pl_lfpk(a20, kind, key32), nonce); }
@trusted("node/val_rpc.tl's pl_sc_note of decoded slot t, the 32 bytes at h32 and the 20 bytes at a20 (@legacy, not checked yet)") fn eal_pl_sc_note(t: u64, h32: u64, a20: u64) -> u64 { return pl_sc_note(t, h32, a20); }
@trusted("node/rpc_pool.tl's pl_put of the n bytes at pl_buf and the 32 bytes at h32 (@legacy, not checked yet)") fn eal_pl_put(i: u64, n: u64, h32: u64) -> u64 { return pl_put(i, n, h32); }
@trusted("node/rpc_pool.tl's pl_place (@legacy, not checked yet)") fn eal_pl_place(i: u64, vsn: u64) -> u64 { return pl_place(i, vsn); }
@trusted("node/rpc_pool.tl's pl_fit (@legacy, not checked yet)") fn eal_pl_fit(i: u64) -> u64 { return pl_fit(i); }
@trusted("node/rpc_pool.tl's pl_announce_new (@legacy, not checked yet)") fn eal_pl_announce_new() -> u64 { return pl_announce_new(); }
@trusted("node/rpc_pool.tl's pl_remove (@legacy, not checked yet), granted lanegap: the bench drops every entry at once, which opens no lane gap") @grant(lanegap) fn eal_pl_remove(i: u64) -> u64 { return pl_remove(i); }
@trusted("node/rpc_pool.tl's pl_rawp: entry i's raw bytes (@legacy, not checked yet)") fn eal_pl_rawp(i: u64) -> u64 { return pl_rawp(i); }
@trusted("node/rpc_pool.tl's pl_head_bf (@legacy, not checked yet)") fn eal_pl_head_bf() -> u64 { return pl_head_bf(); }
@trusted("node/rpc_pool.tl's pl_sender_pass of the 20 bytes at a20 (@legacy, not checked yet)") fn eal_pl_sender_pass(a20: u64) -> u64 { return pl_sender_pass(a20); }
@trusted("node/rpc_pool.tl's rpool_on_block (@legacy, not checked yet)") fn eal_rpool_on_block() -> u64 { return rpool_on_block(); }
@trusted("node/val_rpc.tl's vr_listen (@legacy, not checked yet)") fn eal_vr_listen(port: u64) -> u64 { return vr_listen(port); }
@trusted("node/val_rpc.tl's vr_fr_one of the RFR_ES-byte front-worker ring entry e (@legacy, not checked yet)") @span(e, RFR_ES) fn eal_vr_fr_one(e: u64) -> u64 { return vr_fr_one(e); }
@trusted("node/val_rpc.tl's vr_anchor of the n block bytes at b (@legacy, not checked yet)") fn eal_vr_anchor(b: u64, n: u64) -> u64 { return vr_anchor(b, n); }
@trusted("node/val_rpc.tl's spv_sink of the n bytes at p and the 32 bytes at h32 (@legacy, not checked yet)") fn eal_spv_sink(p: u64, n: u64, h32: u64) -> u64 { return spv_sink(p, n, h32); }
@trusted("node/propose.tl's pr_init (@legacy, not checked yet)") fn eal_pr_init() -> u64 { return pr_init(); }
@trusted("node/import.tl's imp_init (@legacy, not checked yet)") fn eal_imp_init(chain: u64) -> u64 { return imp_init(chain); }
@trusted("node/import.tl's imp_v_line (@legacy, not checked yet)") fn eal_imp_v_line() -> u64 { return imp_v_line(); }
@trusted("the state front's state_begin_block (node/state_api.tl or drivers/engine_admit_state.tl, @legacy or trusted)") fn eal_state_begin_block(number: u64, root32: u64) -> u64 { return state_begin_block(number, root32); }
@trusted("the state front's state_abort (node/state_api.tl or drivers/engine_admit_state.tl, @legacy or trusted)") fn eal_state_abort() -> u64 { return state_abort(); }
@trusted("the state front's state_account of the 20 bytes at a20 into the 32-byte bal32 and codehash32 (@legacy or trusted)") fn eal_state_account(a20: u64, bal32: u64, ch32: u64) -> u64 { return state_account(a20, bal32, ch32); }
@trusted("the state front's state_set_account of the 20 bytes at a20, the 32-byte bal32 and codehash32 (@legacy or trusted)") fn eal_state_set_account(a20: u64, nonce: Nonce, bal32: u64, ch32: u64) -> u64 { return state_set_account(a20, nonce, bal32, ch32); }
@trusted("node/state_full.tl's state_root into the 32 bytes at out32 (@legacy, not checked yet)") fn eal_state_root(out32: u64) -> u64 { return state_root(out32); }
@trusted("node/state_full.tl's prestate_reset (@legacy, not checked yet)") fn eal_prestate_reset() -> u64 { return prestate_reset(); }
@trusted("node/state_full.tl's prestate_account of the 20 bytes at a20, the 32-byte bal32 and code_len bytes of code (@legacy, not checked yet)") fn eal_prestate_account(a20: u64, bal32: u64, nonce: Nonce, code: u64, code_len: u64) -> u64 { return prestate_account(a20, bal32, nonce, code, code_len); }
@trusted("node/state_full.tl's prestate_slot of the 20 bytes at a20 and 32-byte key32 and val32 (@legacy, not checked yet)") fn eal_prestate_slot(a20: u64, key32: u64, val32: u64) -> u64 { return prestate_slot(a20, key32, val32); }

// ---- the pool's arena blocks, read and written raw ---------------------------

@trusted("pl_env and pl_xenv are rpc_pool.tl's BE_SIZE-byte nd_alloc blocks (pl_init allocates both, eal_pl_init ran first), and TPE_SIZE <= BE_SIZE: exec_block_begin on pl_xenv") fn eal_exec_block_begin() -> u64 { return exec_block_begin(pl_xenv); }
@trusted("pl_xenv is rpc_pool.tl's BE_SIZE-byte block (pl_init) and pl_from20 a 32-byte array: exec_tx of decoded slot t from the 20 bytes at a20") fn eal_exec_tx(t: u64, a20: u64) -> u64 { return exec_tx(t, a20, pl_xenv); }
@trusted("pl_env is rpc_pool.tl's BE_SIZE-byte block (pl_init): node/adm_fast.tl af_admit of decoded slot t from the 20 bytes at a20 at the head env, as pl_exec calls it") fn eal_af_admit(t: u64, a20: u64) -> u64 { return af_admit(t, a20, pl_env, pl_xmode, pl_env_n, pl_env_h); }
@trusted("pl_env is rpc_pool.tl's BE_SIZE-byte block (pl_init): its u64 at off, which is checked to leave 8 bytes (0 when pl_env is 0)") fn ea_env64(off: u64) -> u64 {
    if pl_env == 0 || off > BE_SIZE - 8 { return 0; }
    return load64(pl_env + off);
}
@trusted("pl_xenv is rpc_pool.tl's BE_SIZE-byte block (pl_init): its u64 at off, which is checked to leave 8 bytes, := v") fn ea_xenv_set(off: u64, v: u64) -> u64 {
    if pl_xenv == 0 || off > BE_SIZE - 8 { return 0; }
    store64(pl_xenv + off, v);
    return 0;
}
@trusted("pl_tw(12) and pl_tw(13) are rpc_pool.tl's 32-byte scratch words: pl_exec's 2D-nonce branch copied line for line (the tx's nonce into nonces[a20][key])") fn ea_k2d(a20: u64) -> u64 {
    let sl = pl_tw(12);
    pl_nonce_slot(sl, a20, plf_nk);
    let v = pl_tw(13);
    let i = 0;
    while i < 32 fuel 32 {
        store8(v + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(v + 24 + i, (plf_nonce >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return state_sstore(pl_nonce_addr(), sl, v);
}
@trusted("spv_ctl is the 4096-byte control block main maps (nd_mmap): the ready ring's write cursor at SPV_C_RW") fn ea_ring_w() -> u64 {
    if spv_ctl == 0 { return 0; }
    return load64(spv_ctl + SPV_C_RW);
}
@trusted("spv_ctl is the 4096-byte control block main maps (nd_mmap): the ready ring's read cursor at SPV_C_RR := its write cursor (the ring drained)") fn ea_ring_drain() -> u64 {
    if spv_ctl == 0 { return 0; }
    store64(spv_ctl + SPV_C_RR, load64(spv_ctl + SPV_C_RW));
    return 0;
}
@trusted("spv_rdy is the SPV_RDY-byte ready ring main maps (nd_mmap): the PC_SZ-byte pre-classified block of the type-1 record at cursor w (at w + 16 + SPV_PC, checked to lie in the ring unwrapped) into dst, else zeros") @span(dst, PC_SZ) fn ea_rec_pc(w: u64, dst: u64) -> u64 {
    hd_zero(dst, PC_SZ);
    let o = w % SPV_RDY;
    if spv_rdy == 0 || o + 16 + SPV_PC + PC_SZ > SPV_RDY || load64(spv_rdy + o + 8) != 1 { return 0; }
    hd_copy(dst, mem_sl(spv_rdy, SPV_RDY, o + 16 + SPV_PC, PC_SZ), PC_SZ);
    return 1;
}
@trusted("node/import.tl's imp_is_payment of decoded slot t under fork hf (@legacy, not checked yet)") fn eal_imp_is_payment(t: u64, hf: u64) -> u64 { return imp_is_payment(t, hf); }
@trusted("rpc_emsg is rpc.tl's 4096-byte nd_alloc block (rpc_init): its byte k, k < 4096 checked (0 when rpc_emsg is 0)") fn ea_emsg_at(k: u64) -> u64 {
    if rpc_emsg == 0 || k >= 4096 { return 0; }
    return load8(rpc_emsg + k);
}
@trusted("clock_gettime(2) syscall (CLOCK_PROCESS_CPUTIME_ID): writes the 16 bytes at ts") @span(ts, 16) fn ea_clock(ts: u64) -> u64 {
    return syscall6(228, 2, ts, 0, 0, 0, 0);
}
@trusted("argv: copies command-line argument i into the 32-byte ea_args, at most 31 bytes") fn ea_arg_copy(i: u64) -> u64 {
    return argv(i, ea_args, 0, 31);
}

// ---- state --------------------------------------------------------------------

var ea_ts: [u8; 16];
var ea_args: [u8; 32];
var ea_n: u64;
var ea_runs: u64;
var ea_fail: u64;
var ea_raw: [u8; 50331648];   // EA_MAXN x EA_RAW
var ea_rawn: [u64; EA_MAXN];
var ea_from: [u8; 1572864];   // EA_MAXN x 32
var ea_res: [u64; EA_MAXN];
var ea_tmp: [u8; EA_RAW];
var ea_t: u64;                // the last clock read (timed passes)
var ea_mode: u64;             // 0 untimed, 1 timed stages, 2 counted
var ea_acc: [u64; 32];
var ea_tim: [u64; 64];
var ea_st: [u64; 2048];       // timed passes: [stage * 64 + run]
var ea_clk: u64;              // a clock read's cost (ns)
var ea_best: u64;
var ea_med: u64;
var ea_hs: [u8; 1572864];     // EA_MAXN x 32: pooled hashes (block_included)
var ea_ss: [u8; 1572864];     // EA_MAXN x 32: and senders
var ea_ns: u64;
var ea_z32: [u8; 32];

// the count build's state calls (drivers/engine_admit_state.tl ea_note)
var ea_cnt_on: u64;
var ea_cnt_st: u64;           // the stage now running + 1 (0 before the first)
var ea_cnt: [u64; 512];       // [stage * 10 + kind]
var ea_log_on: u64;
var ea_logk: [u64; EA_LOGN];  // tx 0's calls: kind, stage, address 20, slot 32
var ea_logs: [u64; EA_LOGN];
var ea_loga: [u8; 8192];      // EA_LOGN x 32
var ea_logq: [u8; 8192];
@capacity(EA_LOGN, drop) var ea_log_n: u64;

// genesis (drivers/node_build.tl's E line and F lines)
var ea_e_nonce: [u8; 64];
var ea_e_ts: u64;
var ea_e_gl: u64;
var ea_e_bf: u64;
var ea_e_fl: u64;
var ea_e_bu: u64;
var ea_e_xb: u64;
var ea_e_diff: [u8; 64];
var ea_e_mix: [u8; 64];
var ea_e_cb: [u8; 64];
var ea_e_extra: [u8; 65536];
var ea_e_xn: u64;
var ea_e_zero: [u8; 256];
var ea_e_root: [u8; 64];
var ea_e_om: [u8; 32];
var ea_e_er: [u8; 32];
var ea_e_rq: [u8; 32];
var ea_e_req: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
var ea_tok0: [u8; 32];
var ea_tok1: [u8; 32];
var ea_big: [u8; 32];
var ea_zero: [u8; 64];
var ea_k: [u8; 64];
var ea_pa: [u8; 64];
var ea_pb: [u8; 64];
var ea_pc: [u8; 1048576];
var ea_qw: [u8; 1088];
var ea_qh: [u8; 64];
var ea_qs: [u8; 32];
var ea_non: [u8; 32];
var ea_hex: [u8; 16] = "0123456789abcdef";

var ea_m_adm: [u8; 8] = "admit ";
var ea_m_fail: [u8; 8] = "FAIL ";
var ea_m_n: [u8; 8] = "n=";
var ea_m_runs: [u8; 8] = " runs=";
var ea_m_f: [u8; 8] = " fail=";
var ea_m_ok: [u8; 8] = " ok=";
var ea_m_r: [u8; 8] = " r=";
var ea_m_msg: [u8; 8] = " msg=";
var ea_m_clk: [u8; 16] = "clock ";
var ea_m_pool: [u8; 16] = " pooled=";
var ea_m_tx: [u8; 16] = " per_tx_40k=";
var ea_m_dup: [u8; 8] = "dup";
var ea_m_fast: [u8; 8] = "fast ";
var ea_m_rd: [u8; 8] = "reads ";
var ea_m_rd0: [u8; 8] = "read0 ";
var ea_m_adm2: [u8; 16] = "pl_admit_total";
var ea_s_admit: [u8; 16] = "pl_admit";
var ea_s_rec: [u8; 16] = "seq_rec";
var ea_s_sup: [u8; 16] = "seq_sup";
var ea_s_sink: [u8; 16] = "sink";
var ea_s_xblk: [u8; 16] = "x_blk_abort";
var ea_s_xpc: [u8; 16] = "x_blk_warm_pc";
var ea_s_sum: [u8; 16] = "t_sum";
var ea_s_trec: [u8; 16] = "t_recover";
var ea_s_bscan: [u8; 16] = "block_scan";
var ea_s_rpre: [u8; 16] = "ring_pre";
var ea_s_rnop: [u8; 16] = "ring_nopre";
var ea_s_rfpre: [u8; 16] = "ring_full_pre";
var ea_s_rfnop: [u8; 16] = "ring_full_nopre";
var ea_m_pre: [u8; 8] = "pre ";
var ea_m_pcv: [u8; 8] = "pcv ";
var ea_pubs: [u64; 8];        // the published head, saved around a stale staging
var ea_s_breo: [u8; 16] = "block_reoffer";
var ea_s_binc: [u8; 16] = "block_included";
var ea_sn: [u8; 512] = "copy head_env decode keccak sender sc_note fields stateless blk_begin exec_tx abort nonce_low find room put place fit announce ";
var ea_kn: [u8; 128] = "- acct slot exists has_storage code set_acct sstore begin abort ";

fn ea_now() -> u64 {
    if ea_clock(bufaddr(ea_ts)) != 0 {
        exit(90);
    }
    return wadd(wmul(load64(bufaddr(ea_ts)), 1000000000), load64(bufaddr(ea_ts) + 8));
}

// Raw transaction i's bytes (EA_RAW each), its sender (32 each).
fn ea_rawp(i: u64) -> u64 {
    return wadd(bufaddr(ea_raw), wmul(EA_RAW, i));
}

fn ea_fromp(i: u64) -> u64 {
    return wadd(bufaddr(ea_from), wmul(32, i));
}

fn ea_len(i: u64) -> u64 {
    if i >= EA_MAXN {
        return 0;
    }
    return ea_rawn[i];
}

// The NUL-terminated string in the n-byte s.
@span(s, n) @pre(n <= 4096) fn ea_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn ea_adm() -> u64 {
    return ea_puts(bufaddr(ea_m_adm), 8);
}

// Word k (space separated) of the list in the n-byte s.
@span(s, n) @pre(n <= 512) fn ea_word(s: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let w = k;
    while w > 0 && i < n && load8(s + i) != 0 fuel 512 {
        if load8(s + i) == ' ' {
            w = w - 1;
        }
        i = i + 1;
    }
    while i < n && load8(s + i) != ' ' && load8(s + i) != 0 fuel 512 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn ea_bad(code: u64) -> u64 {
    ea_adm();
    ea_puts(bufaddr(ea_m_fail), 8);
    put_num(code);
    put('\n');
    flush();
    ea_fail = wadd(ea_fail, 1);
    return 0;
}

fn ea_arg_num(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = ea_arg_copy(i);
    let v = 0;
    let k = 0;
    while k < n && k < 31 fuel 32 {
        v = wsub(wadd(wmul(v, 10), ea_args[k]), '0');
        k = k + 1;
    }
    return v;
}

// rpc_emsg's message (at most m bytes).
fn ea_emsg(m: u64) -> u64 {
    let k = 0;
    while k < rpc_emsg_n && k < m && k < 4096 fuel 4096 {
        put(ea_emsg_at(k));
        k = k + 1;
    }
    return 0;
}

// x * 10 / m (0 when m is 0), printed with one decimal.
fn ea_p10(x: u64, m: u64) -> u64 {
    let v = 0;
    if m != 0 {
        v = wmul(x, 10) / m;
    }
    put_num(v / 10);
    put('.');
    put_num(v % 10);
    return 0;
}

// ---- the count build's state front (drivers/engine_admit_state.tl) ---------

@span(a20, 20, s32, 32) fn ea_note_at(kind: u64, a20: u64, s32: u64, ha: u64, hs: u64) -> u64 {
    let c = wadd(wmul(ea_cnt_st, 10), kind);
    if c < 512 {
        ea_cnt[c] = wadd(ea_cnt[c], 1);
    }
    let e = ea_log_n;
    if ea_log_on == 1 && e < EA_LOGN {
        ea_logk[e] = kind;
        ea_logs[e] = ea_cnt_st;
        let i = 0;
        while i < 32 fuel 32 {
            let x = 0;
            if ha == 1 && i < 20 {
                x = load8(a20 + i);
            }
            ea_loga[32 * e + i] = x;
            let y = 0;
            if hs == 1 {
                y = load8(s32 + i);
            }
            ea_logq[32 * e + i] = y;
            i = i + 1;
        }
        ea_log_n = e + 1;
    }
    return 0;
}

// What engine_admit_state.tl's front calls per state call: a20 and s32 are
// 0 or 20 and 32 bytes (the front's trusted forwarders pass them on).
@trusted("the state front's arguments: a20 is 0 or a 20-byte address, s32 0 or a 32-byte slot, as node/iface.tl's state calls take them") fn ea_note(kind: u64, a20: u64, s32: u64) -> u64 {
    if ea_cnt_on == 0 {
        return 0;
    }
    let ha = a20 != 0;
    let hs = s32 != 0;
    let a = a20;
    if ha == 0 { a = bufaddr(ea_z32); }
    let s = s32;
    if hs == 0 { s = bufaddr(ea_z32); }
    return ea_note_at(kind, a, s, ha, hs);
}

// ---- genesis (drivers/node_build.tl nb_gen_line, nb_gen_synth, nb_fund) ----

fn ea_gen_line() -> u64 {
    hd_zero(bufaddr(ea_e_zero), 256);
    if get_hex(bufaddr(ea_e_nonce), 64) != 8 {
        exit(61);
    }
    ea_e_ts = get_dec();
    ea_e_gl = get_dec();
    ea_e_bf = get_dec();
    ea_e_fl = get_dec();
    ea_e_bu = get_dec();
    ea_e_xb = get_dec();
    if get_hex(bufaddr(ea_e_diff), 64) != 32 || get_hex(bufaddr(ea_e_mix), 64) != 32 || get_hex(bufaddr(ea_e_cb), 64) != 20 {
        exit(61);
    }
    ea_e_xn = get_hex(bufaddr(ea_e_extra), 65536);
    return 0;
}

fn ea_gen_synth() -> u64 {
    if eal_state_root(bufaddr(ea_e_root)) != IF_OK {
        exit(62);
    }
    let i = 0;
    while i < 32 fuel 32 {
        ea_e_rq[i] = wadd(wmul(hex_val(ea_e_req[2 * i]), 16), hex_val(ea_e_req[2 * i + 1])) & 255;
        i = i + 1;
    }
    mem_copy(bufaddr(ea_e_om), imp_empty_ommers, 32);
    mem_copy(bufaddr(ea_e_er), imp_empty_root, 32);
    let z = imp_trim32(bufaddr(ea_e_diff));
    if z > 32 {
        z = 32;
    }
    let xn = ea_e_xn;
    if xn > 65536 {
        xn = 65536;
    }
    enc_init();
    let b = enc_list_begin();
    let h = enc_list_begin();
    enc_u64(0);
    enc_u64(0);
    enc_u64(ea_e_ts % 1000);
    let e = enc_list_begin();
    enc_str(bufaddr(ea_e_zero), 32);
    enc_str(bufaddr(ea_e_om), 32);
    enc_str(bufaddr(ea_e_cb), 20);
    enc_str(bufaddr(ea_e_root), 32);
    enc_str(bufaddr(ea_e_er), 32);
    enc_str(bufaddr(ea_e_er), 32);
    enc_str(bufaddr(ea_e_zero), 256);
    enc_str(bufaddr(ea_e_diff) + z, 32 - z);
    enc_u64(0);
    enc_u64(ea_e_gl);
    enc_u64(0);
    enc_u64(ea_e_ts);
    enc_str(bufaddr(ea_e_extra), xn);
    enc_str(bufaddr(ea_e_mix), 32);
    enc_str(bufaddr(ea_e_nonce), 8);
    if (ea_e_fl & 1) != 0 {
        enc_u64(ea_e_bf);
    }
    if (ea_e_fl & 2) != 0 {
        enc_str(bufaddr(ea_e_er), 32);
    }
    if (ea_e_fl & 4) != 0 {
        enc_u64(ea_e_bu);
        enc_u64(ea_e_xb);
        enc_str(bufaddr(ea_e_zero), 32);
    }
    if (ea_e_fl & 8) != 0 {
        enc_str(bufaddr(ea_e_rq), 32);
    }
    enc_list_end(e);
    enc_list_end(h);
    let t = enc_list_begin();
    enc_list_end(t);
    let o = enc_list_begin();
    enc_list_end(o);
    if (ea_e_fl & 2) != 0 {
        let w = enc_list_begin();
        enc_list_end(w);
    }
    enc_list_end(b);
    if cap_full != 0 || wp > RAW_CAP {
        exit(62);
    }
    let n = wp;
    mem_copy(raw, wb, n);
    return n;
}

// pathUSD and AlphaUSD balances[a20] := 2^100 (the 20 bytes at the 64-byte a20).
@span(a20, 64) fn ea_fund(a20: u64) -> u64 {
    eal_prestate_account(a20, bufaddr(ea_zero), 1, bufaddr(ea_zero), 0);
    hd_map(bufaddr(ea_k), a20, 20, HD_T20_BALANCES);
    eal_prestate_slot(bufaddr(ea_tok0), bufaddr(ea_k), bufaddr(ea_big));
    eal_prestate_slot(bufaddr(ea_tok1), bufaddr(ea_k), bufaddr(ea_big));
    return 0;
}

// M <address> <key, 64 hex> <slot> <value, 64 hex>: the alloc's storage
// slot keccak256(key || slot) of address := value (a mapping entry:
// tests/node/adm_fast's balances, policies, nonce ring and seen set).
fn ea_mline() -> u64 {
    let pa = bufaddr(ea_pa);
    let pb = bufaddr(ea_pb);
    let pc = bufaddr(ea_qs);
    get_hex(pa, 64);
    hd_zero(pb, 64);
    get_hex(pb, 32);
    let sl = get_dec();
    hd_zero(pc, 32);
    get_hex(pc, 32);
    hd_put64be(pb + 56, sl);
    keccak256(pb, 64, pb);
    eal_prestate_slot(pa, pb, pc);
    return 0;
}

// N <address> <key1, 64 hex> <slot> <key2, 64 hex> <value, 64 hex>: the
// nested mapping entry keccak256(key2 || keccak256(key1 || slot)) := value.
fn ea_nline() -> u64 {
    let pa = bufaddr(ea_pa);
    let pb = bufaddr(ea_pb);
    let pc = bufaddr(ea_qs);
    get_hex(pa, 64);
    hd_zero(pb, 64);
    get_hex(pb, 32);
    let sl = get_dec();
    hd_put64be(pb + 56, sl);
    keccak256(pb, 64, pb + 32);
    get_hex(pb, 32);
    keccak256(pb, 64, pb);
    hd_zero(pc, 32);
    get_hex(pc, 32);
    eal_prestate_slot(pa, pb, pc);
    return 0;
}

// Q <tx index> <value, 64 hex>: the nonce precompile's
// expiring_nonce_seen[replay hash of X line <tx index>] := value, the hash
// as handler.tl hd_aa makes it (keccak of the signing payload || sender).
fn ea_qline() -> u64 {
    let i = get_dec();
    let pc = bufaddr(ea_qs);
    hd_zero(pc, 32);
    get_hex(pc, 32);
    if i >= ea_n || i >= EA_MAXN {
        exit(64);
    }
    let n = ea_len(i);
    mem_copy(pl_buf, ea_rawp(i), n);
    rs_pool_mark();
    let t = eal_pl_decode(n);
    let h = bufaddr(ea_qh);
    let snd = bufaddr(ea_pa);
    if t >= POOL || recover_sender(t, snd) != IF_OK || tx_sighash(t, h) != 0 {
        exit(65);
    }
    let w = wp;
    if w > 1024 {
        exit(65);
    }
    let q = bufaddr(ea_qw);
    mem_copy(q, wb, w);
    mem_copy(wadd(q, w), snd, 20);
    keccak256(q, wadd(w, 20), h);
    rs_pool_release();
    hd_zero(h + 32, 24);
    hd_put64be(h + 56, 1);
    keccak256(h, 64, bufaddr(ea_pb));
    let a = bufaddr(ea_non);
    hd_zero(a, 32);
    store8(a, 0x4e); store8(a + 1, 0x4f); store8(a + 2, 0x4e); store8(a + 3, 0x43); store8(a + 4, 0x45);
    eal_prestate_slot(a, bufaddr(ea_pb), pc);
    return 0;
}

// ---- admission, step by step (node/rpc_pool.tl pl_admit) -------------------

// The clock at the end of stage k (ea_mode 1), or the stage the state calls
// after it count in (ea_mode 2).
fn ea_tick(k: u64) -> u64 {
    if ea_mode == 1 {
        let t = ea_now();
        if k < 32 {
            ea_acc[k] = wadd(ea_acc[k], wsub(t, ea_t));
        }
        ea_t = t;
    } else if ea_mode == 2 {
        ea_cnt_st = wadd(k, 1);
    }
    return 0;
}

// pl_validate's checks before pl_exec, line for line (errors as codes, no
// message): 0 ok.
fn ea_stateless(n: u64) -> u64 {
    let t = pl_t;
    if t >= POOL {
        return 9;
    }
    let s = pool_v(t);
    let ty = TxType(pool_o(t));
    eal_pl_fields(t);
    if ty == TxType.Legacy && pool_l(fld(s, 7)) == 0 && pool_l(fld(s, 8)) == 0 {
        return 1;
    }
    if n > PL_MAXIN {
        return 2;
    }
    if ty == TxType.Tempo && eal_pl_aa_limits(s) != 0 {
        return 3;
    }
    if ty == TxType.Tempo && plf_vb != 0 {
        let ts = ea_env64(BE_TIMESTAMP);
        if plf_vb <= wadd(ts, 3) {
            return 4;
        }
    }
    if ty == TxType.Tempo && plf_va != 0 {
        let mx = wadd(fol_now_us() / 1000000, PL_VA_MAX);
        if plf_va > mx {
            return 5;
        }
    }
    if plf_has_chain == 1 && plf_chain != ea_env64(BE_CHAIN_ID) {
        return 6;
    }
    if ty != TxType.Tempo {
        gas_set_fork(FORK_OSAKA, na_tempo(ea_env64(BE_HARDFORK)));
        eal_pl_intrinsic(t);
        if plf_gas < pl_ireq || plf_gas < pl_freq {
            return 7;
        }
    }
    return 0;
}

// node/rpc_pool.tl pl_exec, line for line, with stage ticks 8 (block
// begin), 9 (exec_tx) and 10 (abort).
fn ea_exec(t: u64) -> u64 {
    let a20 = bufaddr(pl_from20);
    if pl_bal == 0 {
        pl_bal = nd_alloc(32);
        pl_ch = nd_alloc(32);
    }
    pl_txerr = 0;
    pl_inv = 0;
    // node/adm_fast.tl's fast path: its time goes to exec_tx (tick 9)
    if eal_af_admit(t, a20) == 1 {
        ea_tick(9);
        ea_tick(10);
        return IF_OK;
    }
    if eal_state_begin_block(wadd(ea_env64(BE_NUMBER), 1), 0) != IF_OK {
        return IF_UNAVAILABLE;
    }
    mem_copy(pl_xenv, pl_env, BE_SIZE);
    ea_xenv_set(BE_BASE_FEE, 0);
    if eal_exec_block_begin() != IF_OK {
        eal_state_abort();
        return IF_UNAVAILABLE;
    }
    gas_set_fork(FORK_OSAKA, na_tempo(ea_env64(BE_HARDFORK)));
    if plf_kind == PL_K2D {
        ea_k2d(a20);
    } else if plf_kind == PL_KPROTO {
        eal_state_account(a20, pl_bal, pl_ch);
        eal_state_set_account(a20, plf_nonce, pl_bal, pl_ch);
    }
    let q = if_txquiet;
    if_txquiet = 1;
    af_pre(pl_xmode);
    ea_tick(8);
    let r = eal_exec_tx(t, a20);
    ea_tick(9);
    hd_vonly = 0;
    tz_vonly = 0;
    if_txquiet = q;
    pl_txerr = na_txerr;
    pl_inv = hd_inv_last;
    eal_state_abort();
    ea_tick(10);
    return r;
}

// pl_admit's steps for transaction i, called one by one (rec 1: the
// sender recovered, else supplied): 0 admitted, else the failing step.
fn ea_seq(i: u64, rec: u64) -> u64 {
    let n = ea_len(i);
    if ea_mode == 1 {
        ea_t = ea_now();
    } else if ea_mode == 2 {
        ea_cnt_st = 0;
    }
    mem_copy(pl_buf, ea_rawp(i), n);
    ea_tick(0);
    if eal_pl_head_env() != 0 {
        return 10;
    }
    ea_tick(1);
    rs_pool_mark();
    pl_t = eal_pl_decode(n);
    if pl_t >= POOL {
        rs_pool_release();
        return 11;
    }
    ea_tick(2);
    let h = pl_tw(14);
    keccak256(pl_buf, n, h);
    if pl_nfr == 0 {
        rs_pool_release();
        return 12;
    }
    ea_tick(3);
    let rc = IF_OK;
    if rec == 1 {
        rc = recover_sender(pl_t, bufaddr(pl_from20));
    } else {
        mem_copy(bufaddr(pl_from20), ea_fromp(i), 20);
    }
    if rc != IF_OK {
        rs_pool_release();
        return 13;
    }
    ea_tick(4);
    eal_pl_sc_note(pl_t, h, bufaddr(pl_from20));
    ea_tick(5);
    if rpc_acct_known(bufaddr(pl_from20)) == 0 {
        rs_pool_release();
        return 14;
    }
    eal_pl_fields(pl_t);
    if eal_pl_shed_new() == 1 && eal_pl_find_slot(bufaddr(pl_from20)) == PL_NONE {
        rs_pool_release();
        return 15;
    }
    ea_tick(6);
    if ea_stateless(n) != 0 {
        rs_pool_release();
        return 16;
    }
    ea_tick(7);
    if ea_exec(pl_t) != IF_OK {
        rs_pool_release();
        return 17;
    }
    pl_vsn = 0;
    if plf_kind != PL_KEXP {
        let sn = eal_pl_state_nonce(bufaddr(pl_from20), plf_kind, plf_nk);
        pl_vsn = sn;
        if plf_nonce < sn {
            rs_pool_release();
            return 18;
        }
    }
    ea_tick(11);
    if eal_pl_find_hash(h) != PL_NONE {
        rs_pool_release();
        return 19;
    }
    // no replacements here (each transaction is its own expiring nonce)
    if eal_pl_find_slot(bufaddr(pl_from20)) != PL_NONE {
        rs_pool_release();
        return 20;
    }
    ea_tick(12);
    if eal_pl_admit_room(n) != 0 {
        rs_pool_release();
        return 21;
    }
    ea_tick(13);
    let s = pl_free_slot();
    if s == PL_NONE {
        rs_pool_release();
        return 22;
    }
    if plf_kind != PL_KEXP {
        eal_pl_lost_fill(bufaddr(pl_from20), plf_kind, plf_nk, plf_nonce);
    }
    eal_pl_put(s, n, h);
    rs_pool_release();
    pl_direct = wadd(s, 1);
    ea_tick(14);
    eal_pl_place(s, pl_vsn);
    ea_tick(15);
    eal_pl_fit(s);
    ea_tick(16);
    eal_pl_announce_new();
    pl_direct = 0;
    ea_tick(17);
    return 0;
}

// ---- passes --------------------------------------------------------------------

// Empties the pool (every entry, as val_rpc's pl_sink_more drops them all)
// and drains the ready ring.
fn ea_reset() -> u64 {
    let i = 0;
    while i < PL_N fuel PL_N {
        if pl_used[i] == 1 {
            eal_pl_remove(i);
        }
        i = i + 1;
    }
    pl_nln = 0;
    ea_ring_drain();
    return 0;
}

// One pass over all N: kind 0 pl_admit, 1 seq_rec, 2 seq_sup, 3 spv_sink
// per pooled entry, 4 pl_exec's block alone (state_begin_block,
// exec_block_begin, state_abort), 5 the same with hd_aa's
// tp_warm_precompiles in it. Results into ea_res; the admitted count.
fn ea_pass(kind: u64) -> u64 {
    let ok = 0;
    if kind == 3 {
        let j = 0;
        while j < PL_N fuel PL_N {
            if pl_used[j] == 1 {
                pl_sink_new = 1;
                pl_sink_from = wadd(pl_from, wmul(j, 32));
                eal_spv_sink(eal_pl_rawp(j), pl_len[j], wadd(pl_hash, wmul(j, 32)));
                pl_sink_new = 0;
                pl_sink_from = 0;
                ok = wadd(ok, 1);
            }
            j = j + 1;
        }
        return ok;
    }
    let i = 0;
    if kind == 4 || kind == 5 {
        while i < ea_n && i < EA_MAXN fuel EA_MAXN {
            if eal_state_begin_block(wadd(ea_env64(BE_NUMBER), 1), 0) != IF_OK {
                ea_bad(50);
            }
            mem_copy(pl_xenv, pl_env, BE_SIZE);
            ea_xenv_set(BE_BASE_FEE, 0);
            if eal_exec_block_begin() != IF_OK {
                ea_bad(51);
            }
            if kind == 5 {
                tp_warm_precompiles(FORK_OSAKA);
            }
            eal_state_abort();
            ok = wadd(ok, 1);
            i = i + 1;
        }
        return ok;
    }
    while i < ea_n && i < EA_MAXN fuel EA_MAXN {
        let r = 0;
        if kind == 0 {
            mem_copy(pl_buf, ea_rawp(i), ea_len(i));
            r = eal_pl_admit(ea_len(i));
        } else {
            r = ea_seq(i, wsub(2, kind));
        }
        ea_res[i] = r;
        if r == 0 {
            ok = wadd(ok, 1);
        }
        i = i + 1;
    }
    return ok;
}

// Best and median of the first k (at most 64) values in ea_tim into
// ea_best, ea_med.
fn ea_stat(k: u64) -> u64 {
    let m = k;
    if m > 64 {
        m = 64;
    }
    if m == 0 {
        ea_best = 0;
        ea_med = 0;
        return 0;
    }
    let i = 1;
    while i < m fuel 64 {
        let v = ea_tim[i];
        let j = i;
        while j > 0 && ea_tim[j - 1] > v fuel 64 {
            ea_tim[j] = ea_tim[j - 1];
            j = j - 1;
        }
        ea_tim[j] = v;
        i = i + 1;
    }
    ea_best = ea_tim[0];
    ea_med = ea_tim[m / 2];
    return 0;
}

// "admit <name> <best> <median>" with ns totals over m items, per item.
@span(name, 16) fn ea_line(name: u64, b: u64, md: u64, m: u64) -> u64 {
    ea_adm();
    ea_puts(name, 16);
    put(' ');
    ea_p10(b, m);
    put(' ');
    ea_p10(md, m);
    put('\n');
    flush();
    return 0;
}

fn ea_check(kind: u64, ok: u64) -> u64 {
    if ok != ea_n {
        let i = 0;
        while i < ea_n && i < EA_MAXN && ea_res[i] == 0 fuel EA_MAXN {
            i = i + 1;
        }
        let r = 0;
        if i < EA_MAXN {
            r = ea_res[i];
        }
        ea_adm();
        ea_puts(bufaddr(ea_m_fail), 8);
        put_num(wadd(100, kind));
        ea_puts(bufaddr(ea_m_ok), 8); put_num(ok);
        ea_puts(bufaddr(ea_m_r), 8); put_num(r);
        ea_puts(bufaddr(ea_m_msg), 8);
        ea_emsg(200);
        put('\n');
        flush();
        ea_fail = wadd(ea_fail, 1);
        return 1;
    }
    return 0;
}

// Pass kind: a warm-up, then ea_runs timed passes over an empty pool.
@span(name, 16) fn ea_bench(kind: u64, name: u64) -> u64 {
    ea_mode = 0;
    if kind == 3 {
        ea_reset();
        ea_pass(0);
        ea_pass(3);
        ea_ring_drain();
    } else {
        ea_reset();
        ea_check(kind, ea_pass(kind));
    }
    let r = 0;
    while r < ea_runs && r < 64 fuel 64 {
        if kind != 3 {
            ea_reset();
        }
        let t0 = ea_now();
        let ok = ea_pass(kind);
        ea_tim[r] = wsub(ea_now(), t0);
        if kind == 3 {
            ea_ring_drain();
        } else {
            ea_check(kind, ok);
        }
        r = r + 1;
    }
    ea_stat(ea_runs);
    return ea_line(name, ea_best, ea_med, ea_n);
}

// Transaction i staged in a front worker's ring entry (worker slot
// i / RFR_N, position i % RFR_N) as node/rpc_workers.tl rfr_dispatch
// stages it: its bytes and hash, then node/rpc_fw.tl fw_sender (its
// sender and node/adm_fast.tl's precompute) and fw_flush; stale (COUNT 4)
// against a published head moved as the header says for i % 6 = 1..5.
fn ea_stage(i: u64, stale: u64) -> u64 {
    let n = ea_len(i);
    if i >= EA_MAXN || n == 0 || n >= EA_RAW || fw_ring == 0 {
        return ea_bad(70);
    }
    let h = rfr_hdr(AF_PUB);
    let m = i % 6;
    if stale == 1 && m != 0 {
        let k = 0;
        while k < 8 fuel 8 {
            ea_pubs[k] = load64(h + 8 * k);
            k = k + 1;
        }
        if m == 1 {
            store64(h + 24, wadd(load64(h + 24), 1));
        } else if m == 2 {
            store64(h + 24, wsub(load64(h + 24), 1));
        } else if m == 3 {
            store64(h + 8, 1338);
        } else if m == 4 {
            store64(h + 32, wsub(load64(h + 32), 1));
        } else {
            store64(h + 16, wsub(load64(h + 16), 1));
        }
    }
    rwp_ms = i / RFR_N;
    let e = rfr_ent(rwp_ms, i % RFR_N);
    store64(e, n);
    store64(e + 8, 0);
    mem_copy(e + RFR_EBYTES, ea_rawp(i), n);
    keccak256(ea_rawp(i), n, e + 16);
    mem_copy(pl_buf, ea_rawp(i), n);
    rs_pool_mark();
    fw_sender(eal_pl_decode(n), i % RFR_N);
    rs_pool_release();
    fw_flush();
    if stale == 1 && m != 0 {
        let k = 0;
        while k < 8 fuel 8 {
            store64(h + 8 * k, ea_pubs[k]);
            k = k + 1;
        }
    }
    return 0;
}

// Transactions lo..hi through vr_fr_one from their ring entries (staged):
// results into ea_res; how many were admitted.
fn ea_rpass(lo: u64, hi: u64) -> u64 {
    let ok = 0;
    let i = lo;
    while i < hi && i < EA_MAXN fuel EA_MAXN {
        let e = rfr_ent(i / RFR_N, i % RFR_N);
        rpc_ecode = 0;
        rpc_emsg_n = 0;
        eal_vr_fr_one(e);
        let r = load64(e + 72);
        ea_res[i] = r;
        if r == 0 {
            ok = wadd(ok, 1);
        } else if load64(e + 88) != 32003 {
            ea_res[i] = 2;
        }
        i = i + 1;
    }
    return ok;
}

// A ring pass (header): pre the precompute used (TL_ADM_PRE), full the
// refused half.
@span(name, 16) fn ea_rbench(pre: u64, full: u64, name: u64) -> u64 {
    let h = ea_n / 2;
    let cap = pl_cap_p;
    let lo = 0;
    if full == 1 {
        lo = h;
    }
    let r = 0;
    while r <= ea_runs && r < 64 fuel 64 {
        ea_reset();
        af_pre = 1;
        if full == 1 {
            pl_cap_p = h;
            if ea_rpass(0, h) != h {
                ea_bad(71);
            }
        }
        af_pre = pre;
        let t0 = ea_now();
        let ok = ea_rpass(lo, ea_n);
        let dt = wsub(ea_now(), t0);
        af_pre = 1;
        pl_cap_p = cap;
        if (full == 0 && ok != ea_n) || (full == 1 && ok != 0) {
            ea_bad(wadd(72, full));
        }
        let i = lo;
        while full == 1 && i < ea_n && i < EA_MAXN fuel EA_MAXN {
            if ea_res[i] != 1 {
                ea_bad(74);
            }
            i = i + 1;
        }
        if r > 0 {
            ea_tim[r - 1] = dt;
        }
        r = r + 1;
    }
    ea_stat(ea_runs);
    return ea_line(name, ea_best, ea_med, wsub(ea_n, lo));
}

// A clock read's cost (ns): the mean of 100000 back to back.
fn ea_calib() -> u64 {
    let k = 0;
    let t0 = ea_now();
    while k < 100000 fuel 100000 {
        ea_now();
        k = k + 1;
    }
    return wsub(ea_now(), t0) / 100001;
}

// The runs' totals of stage s into ea_tim.
fn ea_stage_tim(s: u64) -> u64 {
    let j = 0;
    while j < ea_runs && j < 64 fuel 64 {
        if s < 32 {
            ea_tim[j] = ea_st[s * 64 + j];
        }
        j = j + 1;
    }
    return 0;
}

// The timed-stage passes: rec 0 every stage (sender supplied), rec 1 only
// the recovery's (t_recover).
fn ea_stages(rec: u64) -> u64 {
    let r = 0;
    while r < wadd(ea_runs, 1) && r < 65 fuel 65 {
        ea_reset();
        let s = 0;
        while s < 32 fuel 32 {
            ea_acc[s] = 0;
            s = s + 1;
        }
        ea_mode = 1;
        ea_check(wadd(10, rec), ea_pass(wsub(2, rec)));
        ea_mode = 0;
        // the first pass warms up
        if r > 0 {
            s = 0;
            while s < EA_NS fuel 32 {
                let v = ea_acc[s];
                let o = wmul(ea_clk, ea_n);
                if v > o {
                    v = v - o;
                } else {
                    v = 0;
                }
                ea_st[s * 64 + r - 1] = v;
                s = s + 1;
            }
        }
        r = r + 1;
    }
    if rec == 1 {
        ea_stage_tim(4);
        ea_stat(ea_runs);
        return ea_line(bufaddr(ea_s_trec), ea_best, ea_med, ea_n);
    }
    let s2 = 0;
    while s2 < 18 fuel 32 {
        ea_stage_tim(s2);
        ea_stat(ea_runs);
        ea_adm();
        put('t'); put('_');
        ea_word(bufaddr(ea_sn), 512, s2);
        put(' ');
        ea_p10(ea_best, ea_n);
        put(' ');
        ea_p10(ea_med, ea_n);
        put('\n');
        s2 = s2 + 1;
    }
    let j2 = 0;
    while j2 < ea_runs && j2 < 64 fuel 64 {
        let t = 0;
        let s3 = 0;
        while s3 < 18 fuel 32 {
            t = wadd(t, ea_st[s3 * 64 + j2]);
            s3 = s3 + 1;
        }
        ea_tim[j2] = t;
        j2 = j2 + 1;
    }
    ea_stat(ea_runs);
    return ea_line(bufaddr(ea_s_sum), ea_best, ea_med, ea_n);
}

@span(name, 16) fn ea_bline(name: u64) -> u64 {
    ea_stat(ea_runs);
    ea_adm();
    ea_puts(name, 16);
    put(' ');
    ea_p10(ea_best, 1000);
    put(' ');
    ea_p10(ea_med, 1000);
    ea_puts(bufaddr(ea_m_pool), 16);
    put_num(ea_ns);
    ea_puts(bufaddr(ea_m_tx), 16);
    ea_p10(ea_med, EA_BLK);
    put('\n');
    flush();
    return 0;
}

// The per-block passes over a pool holding all N.
fn ea_blocks() -> u64 {
    ea_mode = 0;
    ea_reset();
    ea_check(20, ea_pass(0));
    ea_ns = pl_count;
    eal_rpool_on_block();
    let r = 0;
    while r < ea_runs && r < 64 fuel 64 {
        let t0 = ea_now();
        eal_rpool_on_block();
        ea_tim[r] = wsub(ea_now(), t0);
        r = r + 1;
    }
    ea_bline(bufaddr(ea_s_bscan));
    r = 0;
    while r < ea_runs && r < 64 fuel 64 {
        spv_n_rdrop = wadd(spv_n_rdrop, 1);
        let t0 = ea_now();
        eal_rpool_on_block();
        ea_tim[r] = wsub(ea_now(), t0);
        ea_ring_drain();
        r = r + 1;
    }
    ea_bline(bufaddr(ea_s_breo));
    r = 0;
    while r < ea_runs && r < 64 fuel 64 {
        // the block's transactions: every pooled entry, in admission order
        ea_reset();
        ea_check(21, ea_pass(0));
        let m = 0;
        let i = 0;
        while i < ea_n && i < EA_MAXN fuel EA_MAXN {
            let hp = wadd(bufaddr(ea_hs), wmul(32, i));
            let sp = wadd(bufaddr(ea_ss), wmul(32, i));
            keccak256(ea_rawp(i), ea_len(i), hp);
            mem_copy(sp, bufaddr(ea_z32), 32);
            mem_copy(sp, ea_fromp(i), 20);
            m = i + 1;
            i = i + 1;
        }
        let t0 = ea_now();
        pl_blk = wadd(pl_blk, 1);
        eal_pl_head_bf();
        let k = 0;
        while k < m && k < EA_MAXN fuel EA_MAXN {
            let j = eal_pl_find_hash(wadd(bufaddr(ea_hs), wmul(32, k)));
            if j != PL_NONE {
                eal_pl_remove(j);
            }
            k = k + 1;
        }
        k = 0;
        while k < m && k < EA_MAXN fuel EA_MAXN {
            eal_pl_sender_pass(wadd(bufaddr(ea_ss), wmul(32, k)));
            k = k + 1;
        }
        ea_tim[r] = wsub(ea_now(), t0);
        if pl_count != 0 {
            ea_bad(22);
        }
        r = r + 1;
    }
    ea_bline(bufaddr(ea_s_binc));
    return 0;
}

// A duplicate: tx 0 again into a pool holding it, refused "already known".
fn ea_dup() -> u64 {
    ea_reset();
    ea_check(30, ea_pass(0));
    mem_copy(pl_buf, ea_rawp(0), ea_len(0));
    let r = eal_pl_admit(ea_len(0));
    ea_adm();
    ea_puts(bufaddr(ea_m_dup), 8);
    ea_puts(bufaddr(ea_m_r), 8); put_num(r);
    ea_puts(bufaddr(ea_m_msg), 8);
    ea_emsg(200);
    put('\n');
    flush();
    let same = rpc_emsg_n == 13;
    let k = 0;
    while k < 13 fuel 13 {
        if ea_emsg_at(k) != pm_known[k] {
            same = 0;
        }
        k = k + 1;
    }
    if r != 1 || same == 0 {
        ea_bad(31);
    }
    return 0;
}

// The 32 bytes of row e of tx 0's log a (address 20, slot 32) in hex.
fn ea_loghex(slot: u64, e: u64, n: u64) -> u64 {
    if e >= EA_LOGN {
        return 0;
    }
    let i = 0;
    while i < n && i < 32 fuel 32 {
        let b = ea_loga[32 * e + i];
        if slot == 1 {
            b = ea_logq[32 * e + i];
        }
        put(ea_hex[(b >> 4) & 15]);
        put(ea_hex[b & 15]);
        i = i + 1;
    }
    return 0;
}

fn ea_cnt_zero() -> u64 {
    let i = 0;
    while i < 512 fuel 512 {
        ea_cnt[i] = 0;
        i = i + 1;
    }
    return 0;
}

// COUNT 1: the state calls of a seq_rec pass by stage, and of a pl_admit
// pass in all, per tx x 100; tx 0's calls one by one.
fn ea_counts() -> u64 {
    ea_reset();
    ea_cnt_zero();
    ea_cnt_on = 1;
    ea_mode = 2;
    let ok = 0;
    let k = 0;
    while k < ea_n && k < EA_MAXN fuel EA_MAXN {
        ea_log_on = k == 0;
        let r = ea_seq(k, 1);
        ea_res[k] = r;
        if r == 0 {
            ok = wadd(ok, 1);
        }
        k = k + 1;
    }
    ea_log_on = 0;
    ea_mode = 0;
    ea_check(40, ok);
    let s = 0;
    while s < 19 fuel 32 {
        let any = 0;
        let q = 1;
        while q < 10 fuel 10 {
            any = wadd(any, ea_cnt[s * 10 + q]);
            q = q + 1;
        }
        if any > 0 {
            ea_adm();
            ea_puts(bufaddr(ea_m_rd), 8);
            ea_word(bufaddr(ea_sn), 512, s);
            q = 1;
            while q < 10 fuel 10 {
                if ea_cnt[s * 10 + q] > 0 {
                    put(' ');
                    ea_word(bufaddr(ea_kn), 128, q);
                    put('=');
                    ea_p10(ea_cnt[s * 10 + q], ea_n);
                }
                q = q + 1;
            }
            put('\n');
        }
        s = s + 1;
    }
    // the node's own pl_admit, all stages in one
    ea_reset();
    ea_cnt_zero();
    ea_cnt_st = 31;
    ea_check(41, ea_pass(0));
    ea_cnt_on = 0;
    ea_adm();
    ea_puts(bufaddr(ea_m_rd), 8);
    ea_puts(bufaddr(ea_m_adm2), 16);
    let q2 = 1;
    while q2 < 10 fuel 10 {
        if ea_cnt[310 + q2] > 0 {
            put(' ');
            ea_word(bufaddr(ea_kn), 128, q2);
            put('=');
            ea_p10(ea_cnt[310 + q2], ea_n);
        }
        q2 = q2 + 1;
    }
    put('\n');
    let e = 0;
    while e < ea_log_n && e < EA_LOGN fuel EA_LOGN {
        ea_adm();
        ea_puts(bufaddr(ea_m_rd0), 8);
        ea_word(bufaddr(ea_kn), 128, ea_logk[e]);
        put(' ');
        ea_word(bufaddr(ea_sn), 512, ea_logs[e]);
        put(' ');
        ea_loghex(0, e, 20);
        put(' ');
        ea_loghex(1, e, 32);
        put('\n');
        e = e + 1;
    }
    flush();
    return 0;
}

// COUNT 2 (tests/node/adm_fast): every transaction through pl_admit once,
// in order, into one pool: "D <i> <result> <error code> <message>" each,
// then the pool, "P <slot> <hash's first 8 bytes> <sub> <seq> <new> <kind>
// <nonce> <max fee> <priority fee> <gas> <valid_before>" per entry and
// "R <pooled> <ready ring cursor>", the lines two runs (TL_ADM_FAST=1 and 0)
// must agree on.
// ring: 0 pl_admit at once, 1 through the rings (COUNT 3), 2 with stale
// heads (COUNT 4).
fn ea_diff(ring: u64) -> u64 {
    let i = 0;
    while i < ea_n && i < EA_MAXN fuel EA_MAXN {
        let n = ea_len(i);
        let r = 0;
        if ring == 0 {
            mem_copy(pl_buf, ea_rawp(i), n);
            rpc_ecode = 0;
            rpc_emsg_n = 0;
            r = eal_pl_admit(n);
        } else {
            ea_stage(i, ring - 1);
            rpc_ecode = 0;
            rpc_emsg_n = 0;
            let e = rfr_ent(i / RFR_N, i % RFR_N);
            let w0 = ea_ring_w();
            eal_vr_fr_one(e);
            r = load64(e + 72);
            if r == 0 {
                ea_pcv(i, w0);
            }
        }
        put('D'); put(' '); put_num(i); put(' '); put_num(r); put(' '); put_num(rpc_ecode); put(' ');
        if r != 0 {
            ea_emsg(4096);
        }
        put('\n');
        i = i + 1;
    }
    let j = 0;
    let c = 0;
    while j < PL_N fuel PL_N {
        if pl_used[j] == 1 {
            put('P'); put(' '); put_num(j); put(' '); put_num(pl_h64[j]); put(' '); put_num(pl_sub[j]); put(' ');
            put_num(pl_seq[j]); put(' '); put_num(pl_new[j]); put(' '); put_num(pl_kind[j]); put(' ');
            put_num(pl_nonce[j]); put(' '); put_num(pl_mf[j]); put(' '); put_num(pl_mp[j]); put(' ');
            put_num(pl_gas[j]); put(' '); put_num(pl_vb[j]); put('\n');
            c = wadd(c, 1);
        }
        j = j + 1;
    }
    put('R'); put(' '); put_num(c); put(' '); put_num(ea_ring_w()); put('\n');
    return 0;
}

// The pre-classified block (node/pre_cls.tl) that transaction i's ready
// record (at cursor w0) carries, against the one made again from scratch:
// decoded again, its canonical check, its sender (recovered at the start),
// the replay hash keccak(signing payload || sender), pc_mk under the head
// env's fork, is_payment under it, the hash. Counted as equal (a block),
// unequal, or none (the record has no block).
var ea_pcb: [u8; 224];
var ea_pcr: [u8; 224];
var ea_pch: [u8; 32];
var ea_pcx: [u8; 4096];
var ea_n_pcok: u64;
var ea_n_pcbad: u64;
var ea_n_pcnone: u64;
// The reference block of decoded tx t (transaction i, the n bytes at raw)
// into r (zeros when it gets none).
@span(raw, n, r, PC_SZ) fn ea_pcref(i: u64, t: u64, raw: u64, n: u64, r: u64) -> u64 {
    hd_zero(r, PC_SZ);
    if i >= EA_MAXN || t >= POOL || pc_canon(t, raw, n) == 0 || tx_sighash(t, bufaddr(ea_pch)) != 0 {
        return 0;
    }
    let wn = wp;
    if wn > 4076 {
        return 0;
    }
    let pb = bufaddr(ea_pcx);
    let a20 = mem_sl(bufaddr(ea_from), 1572864, 32 * i, 20);
    hd_copy(pb, enc_at(0, wn), wn);
    hd_copy(pb + wn, a20, 20);
    keccak256(pb, wn + 20, bufaddr(ea_pch));
    let hf = na_tempo(ea_env64(BE_HARDFORK));
    if pc_mk(t, a20, hf, bufaddr(ea_pch), r) == 1 {
        pc_pay(r, eal_imp_is_payment(t, hf));
        keccak256(raw, n, r + 192);
    }
    return 0;
}

fn ea_pcv(i: u64, w0: u64) -> u64 {
    let n = ea_len(i);
    if ea_ring_w() == w0 || i >= EA_MAXN || n == 0 || n > EA_RAW {
        return 0;
    }
    let b = bufaddr(ea_pcb);
    ea_rec_pc(w0, b);
    if load64(b) == 0 {
        ea_n_pcnone = wadd(ea_n_pcnone, 1);
        return 0;
    }
    let raw = mem_sl(bufaddr(ea_raw), 50331648, wmul(EA_RAW, i), n);
    mem_copy(pl_buf, raw, n);
    rs_pool_mark();
    ea_pcref(i, eal_pl_decode(n), raw, n, bufaddr(ea_pcr));
    rs_pool_release();
    if hd_eq(b, bufaddr(ea_pcr), PC_SZ) {
        ea_n_pcok = wadd(ea_n_pcok, 1);
    } else {
        ea_n_pcbad = wadd(ea_n_pcbad, 1);
    }
    return 0;
}

// No peers (node/val_rpc.tl's hooks, as drivers/node_valrpc.tl).
fn node_gossip_tx(p: u64, n: u64) -> u64 {
    return 0;
}

fn dw_announce(p: u64, n: u64, h32: u64) -> u64 {
    return 0;
}

// The input (header above): genesis lines, F, M, N, Q and X lines.
fn ea_input(want: u64) -> u64 {
    let chain = 1337;
    let inited = 0;
    let n = 0;
    let it = 0;
    while it < 100000000 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'V' {
            if eal_imp_v_line() != 0 {
                exit(41);
            }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'E' {
            if inited == 0 {
                eal_imp_init(chain);
                vt_init();
                inited = 1;
            }
            eal_prestate_reset();
            ea_gen_line();
        } else if tag == 'A' {
            get_hex(bufaddr(ea_pa), 64);
            get_hex(bufaddr(ea_pb), 64);
            let pnonce = get_dec();
            let cl = get_hex(bufaddr(ea_pc), EA_PC);
            eal_prestate_account(bufaddr(ea_pa), bufaddr(ea_pb), pnonce, bufaddr(ea_pc), cl);
        } else if tag == 'S' {
            get_hex(bufaddr(ea_pa), 64);
            get_hex(bufaddr(ea_pb), 64);
            get_hex(bufaddr(ea_pc), EA_PC);
            eal_prestate_slot(bufaddr(ea_pa), bufaddr(ea_pb), bufaddr(ea_pc));
        } else if tag == 'F' {
            get_hex(bufaddr(ea_pa), 64);
            ea_fund(bufaddr(ea_pa));
        } else if tag == 'M' {
            ea_mline();
        } else if tag == 'N' {
            ea_nline();
        } else if tag == 'Q' {
            ea_n = n;
            ea_qline();
        } else if tag == 'X' && n < want && n < EA_MAXN {
            get_dec();
            get_dec();
            let m = get_hex(bufaddr(ea_tmp), EA_RAW);
            skip_line();
            if m > 0 && m < EA_RAW {
                mem_copy(ea_rawp(n), bufaddr(ea_tmp), m);
                ea_rawn[n] = m;
                n = n + 1;
            }
        } else {
            skip_line();
        }
        it = it + 1;
    }
    if inited == 0 || n == 0 {
        exit(60);
    }
    return n;
}

fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    pc_jit_init();
    sk_init();
    raw = nd_mmap(RAW_CAP);
    hd_zero(bufaddr(ea_zero), 64);
    hd_zero(bufaddr(ea_big), 32);
    store8(bufaddr(ea_big) + 19, 16);
    hd_zero(bufaddr(ea_tok0), 32);
    hd_zero(bufaddr(ea_tok1), 32);
    store8(bufaddr(ea_tok0), 0x20);
    store8(bufaddr(ea_tok0) + 1, 0xc0);
    store8(bufaddr(ea_tok1), 0x20);
    store8(bufaddr(ea_tok1) + 1, 0xc0);
    store8(bufaddr(ea_tok1) + 19, 1);
    let want = ea_arg_num(1, 20000);
    ea_runs = ea_arg_num(2, 7);
    let count = ea_arg_num(3, 0);
    if want == 0 || want > EA_MAXN || ea_runs < 1 || ea_runs > 63 {
        exit(2);
    }
    if_txquiet = 1;
    eal_pr_init();
    if eal_vr_listen(0) != 0 {
        exit(42);
    }
    vr_on = 1;
    fw_map();
    eal_pl_init();
    read_in();
    ea_n = ea_input(want);
    // block 0 from the alloc: the voter's tip and the RPC's head
    eal_prestate_reset();
    let n0 = ea_gen_synth();
    if vt_anchor(raw, n0) != 0 {
        exit(63);
    }
    eal_vr_anchor(raw, n0);
    // the mempool process's sink: the ready ring (node/val_rpc.tl spv_sink)
    spv_ctl = nd_mmap(4096);
    spv_rdy = nd_mmap(SPV_RDY);
    spv_role = 2;
    // the senders, recovered once
    let i = 0;
    while i < ea_n && i < EA_MAXN fuel EA_MAXN {
        mem_copy(pl_buf, ea_rawp(i), ea_len(i));
        rs_pool_mark();
        let t = eal_pl_decode(ea_len(i));
        mem_copy(bufaddr(pl_from20), bufaddr(ea_z32), 20);
        if t >= POOL || recover_sender(t, bufaddr(pl_from20)) != IF_OK {
            ea_bad(3);
        }
        mem_copy(ea_fromp(i), bufaddr(pl_from20), 20);
        rs_pool_release();
        i = i + 1;
    }
    if count >= 2 && count <= 4 {
        ea_diff(count - 2);
    } else if count == 1 {
        ea_counts();
    } else {
        ea_clk = ea_calib();
        ea_adm();
        ea_puts(bufaddr(ea_m_clk), 16);
        put_num(ea_clk);
        put('\n');
        ea_bench(0, bufaddr(ea_s_admit));
        ea_bench(1, bufaddr(ea_s_rec));
        ea_bench(2, bufaddr(ea_s_sup));
        ea_stages(0);
        ea_stages(1);
        ea_bench(3, bufaddr(ea_s_sink));
        ea_bench(4, bufaddr(ea_s_xblk));
        ea_bench(5, bufaddr(ea_s_xpc));
        ea_blocks();
        // the rings: every transaction staged once, at the published head
        ea_reset();
        let j = 0;
        while j < ea_n && j < EA_MAXN fuel EA_MAXN {
            ea_stage(j, 0);
            j = j + 1;
        }
        ea_rbench(1, 0, bufaddr(ea_s_rpre));
        ea_rbench(0, 0, bufaddr(ea_s_rnop));
        ea_rbench(1, 1, bufaddr(ea_s_rfpre));
        ea_rbench(0, 1, bufaddr(ea_s_rfnop));
    }
    if count < 2 {
        ea_dup();
    }
    // node/adm_fast.tl's counts: accepted there, heads learned, heads without facts
    ea_adm();
    ea_puts(bufaddr(ea_m_fast), 8);
    put_num(af_n_fast); put(' '); put_num(af_n_learn); put(' '); put_num(af_n_nofact);
    put('\n');
    // and the front workers' precompute: taken whole, taken but stale
    ea_adm();
    ea_puts(bufaddr(ea_m_pre), 8);
    put_num(af_n_pre); put(' '); put_num(af_n_stale);
    put('\n');
    // the ready records' pre-classified blocks (ea_pcv): equal to the ones
    // made again, unequal, none
    ea_adm();
    ea_puts(bufaddr(ea_m_pcv), 8);
    put_num(ea_n_pcok); put(' '); put_num(ea_n_pcbad); put(' '); put_num(ea_n_pcnone);
    put('\n');
    ea_adm();
    ea_puts(bufaddr(ea_m_n), 8); put_num(ea_n);
    ea_puts(bufaddr(ea_m_runs), 8); put_num(ea_runs);
    ea_puts(bufaddr(ea_m_f), 8); put_num(ea_fail);
    put('\n');
    flush();
    if ea_fail != 0 {
        exit(1);
    }
    return 0;
}
