// The full-state node under drivers/sx_validator.tl (node lane): replaces
// consensus/hooks_stub.tl so the validator's votes depend on its own
// execution (scripts/node-devnet/build-validator.sh links it after
// node/voter.tl and node/propose.tl, whose hooks are renamed vt_node_*).
//
// Start (node_start, before the voter): reads the node input on stdin,
// in node/genesis.sh's format (plus "H <port> [<ring bytes>]": serve the follower's
// JSON-RPC on 127.0.0.1:port, node/val_rpc.tl, whose eth_sendRawTransaction
// feeds the mempool; prints "node: rpc <port> ok|fail"): C <chain id>, B 0 <hash> 0, the genesis
// alloc as A/S lines (the full state), R <block 0>, which anchors the node
// (vt_anchor) and becomes the voter's genesis digest; then, to catch up a
// running chain, fetch.sh lines (B/R, no prestate) of finalized blocks
// 1..N, each applied with node_block + node_finalized (no certificate:
// they come from the operator's RPC, scripts/node-devnet/val-input.sh).
// Then the blocks the validator's own block store (JOURNAL.blocks) holds
// above that, committed the same way (vg_store_replay), so a restart
// resumes from its last committed height even when the input is stale;
// every committed block is appended to the store (vg_commit).
// Prints "node: anchored ...", "node: from the block store ..." and
// "node: caught up ...". Without block 0 it exits 1 (fail 60). An "E" line
// (node/genesis.sh with no RPC) in place of B 0 and R builds block 0 from
// the genesis file and the alloc (vg_gen_synth): a validator then starts
// from genesis with no tempo node.
// "G *" (every peer) or "G <ed25519 key>" (that peer; one line each) names
// the tempolang peers the transactions the RPC pool turns pending are
// gossiped to on channel 6 (node_gossip_tx); a transaction gossiped to us
// (node_tx_in) enters the RPC pool as eth_sendRawTransaction's do, without
// being sent on again, so the next proposer holds it whichever validator
// it was sent to. tempo validators must not be named: they register no
// channel 6 and drop the connection.
// "D <word> ..." lines configure devp2p (net/dpeers.tl dw_config: "D key
// <path>", "D port <n>", "D peer enode://...", "D forks <gtime> <list>",
// "D net <id>"): after the catch-up the validator listens and dials with
// its persistent node key (prints "devp2p: enode://<key>@:<port> peers
// <n>", or "devp2p: ..." and runs without devp2p when the key or the
// port fails), and node_idle polls it: the transactions the RPC pool turns
// pending (not those a devp2p peer sent) are announced to tempo peers as
// NewPooledTransactionHashes and served from the mempool, and theirs enter
// the RPC pool as channel 6's do (node_dw_tx), so tempo and tempolang
// validators share one mempool.
//
// Hooks:
//   node_block      vt_node_block; a block whose parent is neither the tip
//                   nor held asks the resolver for the parent (backfill of
//                   the blocks between the catch-up and the first
//                   finalization seen), and a finalization that could not
//                   be applied is retried.
//   node_verify     the voter's context (sx_hook_*: epoch, view, parent
//                   view, the leader's key) checked against the block's
//                   TempoConsensusContext, then vt_node_verify: the block
//                   and its unfinalized ancestors executed over the full
//                   state, every root checked. Pending (2) asks the
//                   resolver for the block, or its first missing ancestor.
//                   A re-proposal of the epoch's last block (digest ==
//                   parent at that height) is valid; a verified block at
//                   the epoch's last height must carry the outcome we
//                   compute (vg_check_boundary, the epoch section below).
//   node_certify    vt_node_certify (verified, timestamp not ahead); the
//                   committed tip (a re-proposed boundary) certifies.
//   node_propose    re-proposes a parent at the epoch's last height; else
//                   vt_node_propose with this validator's context: a block
//                   on the parent built from the mempool (node/mempool.tl,
//                   the node input's "M <path>" line; polled here and on
//                   each finalization), with its real roots; its bytes
//                   are broadcast on channel 3 (tempo's broadcaster: the
//                   RLP block) and kept for the resolver. Prints
//                   "P <view> <number> <digest>[ t=<txs>] b=<ms>[ l| o]"
//                   (the block's transaction count, the build's time in
//                   ms, our dealer log or the outcome), "P <view>
//                   <number> <digest> r" (a re-proposal) or "P <view>
//                   fail <code>", each ending " w=<unix ms>" (the wall
//                   clock, vg_wall; F lines too). A built block's line
//                   also carries s=, x= (the selection's and execution's
//                   ms), c= (the selection cap) and its stages in us:
//                   pre= (0 built here, 1 by a forked child, 2 between
//                   messages), cls_us= lres_us= merge_us= (the selection's
//                   classification, lane nonce reads and merge), root_us=
//                   (receipts and state roots), seal_us=, lanes= (lanes
//                   read), wait_us= (node_propose on this thread: the
//                   critical path), send_us= (the broadcast, done before
//                   the line), oc_us= (an outcome's computation). The
//                   build seals what executed by VG_BUILD_MS.
//                   The extra data is the epoch section's (vt_extra).
//   node_finalized  "F <view> <digest>[ *]" as the stub prints, then
//                   vt_node_finalized commits every block up to it (each
//                   block's state root checked, so a committed block is a
//                   state-root match with the proposer's). Prints
//                   " n=<number>" (the block's height) when the tip
//                   reached it, " pend" when
//                   blocks are missing (fetched, retried), " fail=<code>"
//                   when a block did not import, then " w=<unix ms>".
//   node_idle       between the validator's network polls: the mempool's
//                   source, devp2p, the gossip batch going out.
//   node_intake     between the validator's network polls when no
//                   consensus message waits: the intake queue (peers'
//                   transactions) and the JSON-RPC requests that are ready
//                   (node/val_rpc.tl), for about VG_IN_US.
//   node_stop       the committed state (the finalized tip's, every
//                   candidate's overlay dropped) as a node/snap.tl snapshot
//                   at path, with the network identities node/fin.tl
//                   learned from the outcomes of genesis and every
//                   committed boundary block, so the RPC follower
//                   (scripts/mixnet/tl-follow.sh SNAP) resumes after the
//                   tip instead of re-executing from genesis. Prints
//                   "snapshot <number> ... root=".
// A "node:" stats line goes to stderr at most every 10 s, on finalizations.

var vg_lpk: [u8; 32];
var vg_pfin: u64;            // 32: a finalized digest not yet applied
var vg_pfin_on: u64;
var vg_pfin_epoch: u64;
var vg_pfin_view: u64;
var vg_inrun: u64;
var vg_anchored: u64;
var vg_caught: u64;
var vg_ver_ok: u64;
var vg_ver_bad: u64;
var vg_ver_pend: u64;
var vg_prop_ok: u64;
var vg_prop_fail: u64;
var vg_n_fed: u64;          // round logs fed from committed blocks
var vg_fin_ok: u64;
var vg_fin_pend: u64;
var vg_fin_bad: u64;
var vg_back: u64;
var vg_n_stored: u64;        // committed blocks appended to the block store
var vg_n_certs: u64;         // their finalizations attached by the commit
var vg_prop_wait: u64;       // proposals on a parent not held or verified yet
var vg_pf_view: u64;         // the last proposal failure printed
var vg_pf_code: u64;
var vg_last_stat: u64;
const VG_GMAX = 16;
var vg_g_all: u64;           // "G *": gossip to every peer
var vg_g_keys: u64;          // VG_GMAX x 32: the "G <key>" peers
@capacity(VG_GMAX, drop) var vg_g_n: u64;
var vg_n_gout: u64;          // transactions gossiped (messages queued)
var vg_n_gin: u64;           // gossiped to us
var vg_n_gnew: u64;          // of those, admitted to the pool
var vg_m_gos: [u8; 32] = " gossip out/in/new ";
var vg_m_dw: [u8; 64] = " devp2p peers live/ever/dropped/dup/bad/dialfail/ratelimited ";
var vg_m_dw2: [u8; 48] = " hashes out/in/asked txs in/new/served ";
var vg_m_node: [u8; 16] = "node:";
var vg_m_anc: [u8; 32] = " anchored genesis ";
var vg_m_cu: [u8; 32] = " caught up to ";
var vg_m_cuf: [u8; 32] = " catch-up failed at ";
var vg_m_tip: [u8; 8] = " tip ";
var vg_m_ver: [u8; 32] = " verify ok/invalid/pending ";
var vg_m_prop: [u8; 32] = " propose ok/fail/wait ";
var vg_m_fin: [u8; 32] = " final ok/pending/fail ";
var vg_m_blk: [u8; 32] = " blocks committed ";
var vg_m_back: [u8; 16] = " backfill ";
var vg_m_code: [u8; 16] = " code ";
var vg_m_slots: [u8; 32] = " slots full/evicted ";
var vg_m_mpo: [u8; 16] = " mempool ";
var vg_m_mpr: [u8; 24] = " mempool read ";
var vg_m_mpb: [u8; 24] = " dup/bad ";
var vg_m_rpc: [u8; 8] = " rpc ";
var vg_m_ok: [u8; 8] = " ok";
var vg_m_fail: [u8; 8] = " fail";
var vg_m_mp: [u8; 56] = " mempool live/in/seen/strike/bad/old/full/refused ";
// Build deadline (node/propose.tl vt_build_ms): what executed by then is
// sealed, so a proposal leaves well inside its view.
const VG_BUILD_MS = 300;
// Mempool classification after each finalized block (pr_preclassify): at
// most this long, as a peer's block arrives meanwhile.
const VG_PRECLASS_MS = 40;
// ... and between messages (node_idle): every VG_IDLE_MS the source is
// read and what arrived classified, for at most VG_IDLE_PRE_MS each time,
// so a build finds its entries classified and a peer's block finds its
// senders in the mempool whatever the rate (with classification only after
// finalized blocks, 80 of 197,000 senders at 5,000 tx/s came from it).
const VG_IDLE_MS = 25;
const VG_IDLE_PRE_MS = 10;
var vg_idle_t: u64;
// The selection's own budget (node/propose.tl vt_sel_ms).
const VG_SEL_MS = 100;
// The node input's "K <ms>" sets the build deadline (the selection a
// third of it).
var vg_build_ms: u64;
var vg_sel_ms: u64;
// Block cadence: tempo's leader builds for its target block time
// (--consensus.target-block-time, 550 ms by default) after the parent, so
// its block holds what the pool gathered over that time. A tl leader
// proposed as soon as the parent was notarized: on a mixed devnet its
// blocks came 50-150 ms after their parents with what had arrived since
// (at 2,000 tx/s, 59 txs a proposal and nine of ten empty, while tempo's
// carried 2,400), and on four tl validators the chain made 18 blocks a
// second, each verified, committed and served by every validator. So
// node_propose waits (returns 0; the voter asks again on its next step,
// at most 50 ms later) until the parent's timestamp plus VG_BLOCK_MS
// less the time the last build took, and a speculative build (below)
// starts no earlier. Not for the re-proposal of an epoch's last block,
// nor on a parent this validator holds neither as a candidate nor as its
// finalized tip. The node
// input's "T <ms>" sets it (0: propose at once, as before).
const VG_BLOCK_MS = 550;
var vg_block_ms: u64;
var vg_n_pace: u64;          // proposals that waited for the cadence
var vg_pace_v: u64;          // the view the wait began in, + 1
var vg_pace_t0: u64;         // and when (ms)
var vg_pace_ms: u64;         // the last proposal's wait (ms)
// Sender recovery workers (propose.tl rcw_start): the node input's
// "W <n>" line, 0 for none.
const VG_RECW = 2;
var vg_recw: u64;
var vg_m_rw: [u8; 24] = "recovery workers ";
var vg_m_rws: [u8; 48] = " workers posted/taken/full/waits ";
var vg_m_cc: [u8; 16] = " bal_cached ";
// Speculative builds (node/propose.tl pr_sp_build): after a verified block of
// view v, between messages, the block this validator would propose at
// v + 1, in a forked child (propose.tl pr_fork; the node input's "P 1"
// builds here instead, "P 0" turns them off).
const VG_SPEC = 2;
var vg_spec: u64;
var vg_sp_pend: u64;
var vg_sp_par: [u8; 32];
var vg_sp_view: u64;
var vg_sp_pview: u64;
var vg_sp_epoch: u64;
var vg_sp_any: u64;               // 1 once a speculative build was wanted
var vg_m_sp: [u8; 24] = " spec built/used ";
var vg_m_fk: [u8; 32] = " spec forks/waits/lost ";
var vg_m_skip: [u8; 32] = " spec other leader ";
var vg_m_px: [u8; 32] = " par blocks/rep/run ";      // with TL_PAR: verified, rebuilt and built (children's included)
var vg_m_pre: [u8; 80] = " preclassified/senders from mempool/selection full/cap/slow ";
var vg_m_bt: [u8; 88] = " built txs/blocks/retry/empty/skip/early/cut/fee/expired/fallback/max_ms/basefee ";

fn vg_puts(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@total @span(a, 32) fn vg_hex32(a: u64) -> u64 {
    vd_puthex(a, 32);
    return 0;
}

@total fn vg_stats(force: u64) -> u64 {
    let now = sk_now_ms();
    if force == 0 {
        if now < vg_last_stat {
            return 0;
        }
        if now - vg_last_stat < 10000 {
            return 0;
        }
    }
    vg_last_stat = now;
    na_eputs(vg_m_node, 16);
    na_eputs(vg_m_tip, 8);
    na_enum(vt_tip_num);
    na_eputs(vg_m_ver, 32);
    na_enum(vg_ver_ok);
    na_eput(47);
    na_enum(vg_ver_bad);
    na_eput(47);
    na_enum(vg_ver_pend);
    na_eputs(vg_m_prop, 32);
    na_enum(vg_prop_ok);
    na_eput(47);
    na_enum(vg_prop_fail);
    na_eput(47);
    na_enum(vg_prop_wait);
    na_eputs(vg_m_fin, 32);
    na_enum(vg_fin_ok);
    na_eput(47);
    na_enum(vg_fin_pend);
    na_eput(47);
    na_enum(vg_fin_bad);
    na_eputs(vg_m_blk, 32);
    na_enum(vt_n_final);
    na_eputs(vg_m_back, 16);
    na_enum(vg_back);
    na_eputs(vg_m_code, 16);
    na_enum(vt_last_code);
    na_eputs(vg_m_slots, 32);
    na_enum(vt_n_full);
    na_eput(47);
    na_enum(vt_n_evict);
    if (vg_n_gout | vg_n_gin) != 0 {
        na_eputs(vg_m_gos, 32);
        na_enum(vg_n_gout);
        na_eput(47);
        na_enum(vg_n_gin);
        na_eput(47);
        na_enum(vg_n_gnew);
    }
    vg_in_stats();
    vg_pool_stats();
    spv_stats();
    if (vg_n_st_sent | vg_n_st_in) != 0 {
        na_eputs(vg_m_st, 48);
        na_enum(vg_n_st_sent);
        na_eput(47);
        na_enum(vg_n_st_in);
        na_eput(47);
        na_enum(vg_n_st_built);
        na_eput(47);
        na_enum(vg_n_st_fail);
        na_eput(47);
        na_enum(vg_n_st_miss);
        na_eput(47);
        na_enum(vg_n_st_late);
        na_eput(47);
        na_enum(vg_n_st_hit);
        na_eput(47);
        na_enum(vg_n_st_ms);
        na_eputs(vg_m_st3, 48);
        na_enum(vg_n_stf_parse);
        na_eput(47);
        na_enum(pr_n_spf_par);
        na_eput(47);
        na_enum(pr_n_spf_build);
        na_eput(47);
        na_enum(pr_n_spf_seal);
        na_eput(47);
        na_enum(pr_spf_code);
        na_eput(47);
        na_enum(pr_spf_sk);
        na_eput(47);
        na_enum(vt_n_spec_cls);
        na_eput(47);
        na_enum(vg_n_stf_miss_n);
        na_eputs(vg_m_st2, 24);
        na_enum(vg_n_st_carry);
        na_eput(47);
        na_enum(vg_n_st_add);
    }
    if vg_sb_on == 1 {
        na_eputs(vg_m_sb, 72);
        na_enum(vg_n_sb_req);
        na_eput(47);
        na_enum(vg_n_sb_rin);
        na_eput(47);
        na_enum(vg_n_sb_built);
        na_eput(47);
        na_enum(vg_n_sb_btx);
        na_eput(47);
        na_enum(vg_n_sb_bms);
        na_eput(47);
        na_enum(vg_n_sb_in);
        na_eput(47);
        na_enum(vg_n_sb_used);
        na_eput(47);
        na_enum(vg_n_sb_union);
        na_eput(47);
        na_enum(vg_n_sb_wait);
        na_eput(47);
        na_enum(vg_n_sb_late);
        na_eputs(vg_m_sb2, 32);
        na_enum(imp_sb_rep);
        na_eput(47);
        na_enum(imp_sb_rerun);
        na_eput(47);
        na_enum(imp_sb_norec);
        na_eputs(vg_m_sb3, 24);
        na_enum(vg_n_sb_osel);
        na_eput(47);
        na_enum(vg_n_sb_otake);
    }
    if vg_mp_on == 1 {
        na_eputs(vg_m_mpl, 104);
        na_enum(vg_n_mp_round);
        na_eput(47);
        na_enum(vg_n_mp_ltx);
        na_eput(47);
        na_enum(vg_n_mp_lms);
        na_eput(47);
        na_enum(vg_n_mp_in);
        na_eput(47);
        na_enum(vg_n_mp_early);
        na_eput(47);
        na_enum(vg_n_mp_seal);
        na_eput(47);
        na_enum(vg_n_mp_stx);
        na_eput(47);
        na_enum(vg_n_mp_sms);
        na_eput(47);
        na_enum(vg_n_mp_wait);
        na_eput(47);
        na_enum(vg_n_mp_hit);
        na_eput(47);
        na_enum(vg_n_mp_miss);
        na_eput(47);
        na_enum(vg_n_mp_prop);
        na_eput(47);
        na_enum(vg_n_mp_fall);
        na_eput(47);
        na_enum(vg_n_mp_spec);
        na_eput(47);
        na_enum(vg_n_mp_sl);
        na_eput(47);
        na_enum(vg_n_mp_slost);
        na_eput(47);
        na_enum(vg_n_mp_oms);
    }
    if dw_on == 1 {
        na_eputs(vg_m_dw, 64);
        na_enum(dw_n_live);
        na_eput(47);
        na_enum(dw_n_lived);
        na_eput(47);
        na_enum(dw_n_drop);
        na_eput(47);
        na_enum(dw_n_dup);
        na_eput(47);
        na_enum(dw_n_bad);
        na_eput(47);
        na_enum(dw_n_dfail);
        na_eput(47);
        na_enum(dw_n_rate);
        na_eputs(vg_m_dw2, 48);
        na_enum(dw_n_aout);
        na_eput(47);
        na_enum(dw_n_ain);
        na_eput(47);
        na_enum(dw_n_req);
        na_eput(47);
        na_enum(dw_n_txin);
        na_eput(47);
        na_enum(dw_n_txnew);
        na_eput(47);
        na_enum(dw_n_served);
    }
    if mp_on == 1 {
        na_eputs(vg_m_mp, 56);
        na_enum(mp_live);
        na_eput(47);
        na_enum(mp_n_in);
        na_eput(47);
        na_enum(mp_n_seen);
        na_eput(47);
        na_enum(mp_n_strike);
        na_eput(47);
        na_enum(mp_n_bad);
        na_eput(47);
        na_enum(mp_n_old);
        na_eput(47);
        na_enum(mp_n_full);
        na_eput(47);
        na_enum(mp_n_refuse);
        na_eputs(vg_m_bt, 88);
        na_enum(vt_n_prop_tx);
        na_eput(47);
        na_enum(vt_n_prop_txblk);
        na_eput(47);
        na_enum(vt_n_build_retry);
        na_eput(47);
        na_enum(vt_n_build_empty);
        na_eput(47);
        na_enum(vt_n_build_skip);
        na_eput(47);
        na_enum(vt_n_build_early);
        na_eput(47);
        na_enum(vt_n_build_cut);
        na_eput(47);
        na_enum(vt_n_build_fee);
        na_eput(47);
        na_enum(vt_n_build_expired);
        na_eput(47);
        na_enum(vt_n_build_fallback);
        na_eput(47);
        na_enum(vt_build_ms_max);
        na_eput(47);
        na_enum(vt_n_build_basefee);
        na_eputs(vg_m_pre, 80);
        na_enum(vt_n_preclass);
        na_eput(47);
        na_enum(vt_n_mphint);
        na_eput(47);
        na_enum(vt_n_sel_full);
        na_eput(47);
        na_enum(vt_n_sel_cap);
        na_eput(47);
        na_enum(vt_n_sel_slow);
        na_eputs(vg_m_rws, 48);
        na_enum(vt_n_rcw_post);
        na_eput(47);
        na_enum(vt_n_rcw_hit);
        na_eput(47);
        na_enum(vt_n_rcw_full);
        na_eput(47);
        na_enum(vt_n_sel_wait);
        na_eputs(vg_m_cc, 16);
        na_enum(vt_n_sel_cc);
        na_eputs(vg_m_sp, 24);
        na_enum(vt_n_spec_built);
        na_eput('/');
        na_enum(vt_n_spec_used);
        na_eputs(vg_m_fk, 32);
        na_enum(vt_n_spec_forks);
        na_eput('/');
        na_enum(vt_n_spec_waits);
        na_eput('/');
        na_enum(vt_n_spec_lost);
        na_eputs(vg_m_skip, 32);
        na_enum(vg_n_sp_skip);
        if vg_co != 0 {
            na_eputs(vg_m_co, 24);
            na_enum(vg_n_co_sent);
            na_eput('/');
            na_enum(vg_n_co_fork);
        }
    }
    if imp_px_w != 0 {
        na_eputs(vg_m_px, 32);
        na_enum(imp_px_blocks);
        na_eput('/');
        na_enum(imp_px_rep);
        na_eput('/');
        na_enum(imp_px_run);
    }
    na_eput(10);
    na_eflush();
    return 0;
}

// Asks the resolver for digest d or the first missing block on its way
// back to the tip; 1 when something was asked for.
fn vg_want_missing(d: u64, at: u64) -> u64 {
    // the window brings the blocks above the tip in height order
    if vg_sy_run == 1 {
        return 0;
    }
    let s = vt_find(d);
    if s == VT_NONE {
        if vg_inrun == 1 {
            vd_wantv = vd_wantv + rv_want(d, at);
        }
        return 1;
    }
    let k = 0;
    while k < VT_DEPTH fuel VT_DEPTH {
        let pd = vt_par + s * 32;
        if vt_have_tip == 1 && mem_eq(pd, vt_tip, 32) == 1 {
            return 0;
        }
        let p = vt_find(pd);
        if p == VT_NONE {
            if vg_inrun == 1 {
                vg_back = vg_back + rv_want(pd, at);
            }
            return 1;
        }
        s = p;
        k = k + 1;
    }
    return 0;
}

fn vg_try_fin() -> u64 {
    if vg_pfin_on == 0 {
        return 0;
    }
    vg_commit(vg_pfin, vg_pfin_epoch, vg_pfin_view, 0, 0);
    // done once the tip is the block or above its height (a later
    // finalization committed it); its bytes missing keep it pending
    let ph = vg_height(vg_pfin);
    if vt_have_tip == 1 && (mem_eq(vt_tip, vg_pfin, 32) == 1 || (ph != U64_ALL && ph <= vt_tip_num)) {
        vg_pfin_on = 0;
        put('F');
        put(' ');
        put_num(vg_pfin_view);
        put(' ');
        vg_hex32(vg_pfin);
        put(' ');
        put('n');
        put('=');
        // the block's own height (the tip may be past it already)
        if ph != U64_ALL {
            put_num(ph);
        } else {
            put_num(vt_tip_num);
        }
        vg_wall();
        put(10);
        flush();
        vg_fin_ok = vg_fin_ok + 1;
        return 1;
    }
    vg_want_missing(vg_pfin, sx_now[0]);
    return 0;
}

// --- start ----------------------------------------------------------------------

// "M <path>": the mempool's source (node/mempool.tl: a file or FIFO of
// hex transactions, scripts/node-devnet/mempool-feed.sh), which proposals
// are built from.
fn vg_mempool_open() -> u64 {
    skip_sp();
    let p = arena_alloc(4096);
    let n = 0;
    while ip < in_len && inb[ip] != ' ' && inb[ip] != '
' && n < 4095 fuel 4096 {
        store8(p + n, inb[ip]);
        n = n + 1;
        ip = ip + 1;
    }
    store8(p + n, 0);
    let ok = mp_open(p);
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_mpo));
    vg_puts(p);
    if ok == 1 {
        vg_puts(bufaddr(vg_m_ok));
    } else {
        vg_puts(bufaddr(vg_m_fail));
    }
    put(10);
    flush();
    return 0;
}

// The anchor (genesis) as the RPC's first block, once the genesis state is
// loaded (prestate_reset): the RPC reads state from its first block on.
var vg_rpc_anch: u64;
fn vg_rpc_anchor() -> u64 {
    if vg_rpc_anch == 1 || vg_anchored == 0 {
        return 0;
    }
    vg_rpc_anch = 1;
    return vr_anchor(vt_tip_raw, vt_tip_len);
}

// TL_TRACE=<n> (1..8) in the environment: trace lines on stdout, off by
// default (node/mempool.tl mp_tr: sampled transactions; drivers/
// sx_validator.tl vd_tr: "TB" stage lines, here b (build start), p
// (proposal sent, a = its transactions), v/w (verify start/end, a = the
// result), f (finalization seen), c (committed)).
var vg_tr_k: [u8; 16] = "TL_TRACE=";
fn vg_tr_init() -> u64 {
    let cap = 65536;
    let b = arena_alloc(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(imp_px_env), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 0 {
        while n < cap fuel 64 {
            let r = syscall6(0, fd, b + n, cap - n, 0, 0, 0);
            if slt(r, 1) == 1 {
                break;
            }
            n = n + r;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    let t = imp_px_getenv(b, n, bufaddr(vg_tr_k), 9, 0);
    if t > 8 {
        t = 8;
    }
    mp_tr = t;
    vd_tr = t;
    return 0;
}

// ---- block 0 from the genesis file ---------------------------------------
// "E <nonce> <timestamp> <gas limit> <base fee> <flags> <blob gas used>
// <excess blob gas> <difficulty> <mix hash> <coinbase> <extra data>"
// (src-tl/node/genesis.sh with no RPC: hex fields with 0x, the difficulty
// as 32 bytes) in place of B 0 and R: block 0 is built here, as reth's
// make_genesis_header and tempo's TempoChainSpec::from_genesis build it,
// once the A/S lines after it are loaded (the next B line or the end of the
// input): the state root is the loaded alloc's, the Tempo fields are general
// and shared gas limit 0 and timestamp_millis_part timestamp % 1000, and
// flags say which optional fields the forks active at genesis add (1 base
// fee, London at block 0; 2 withdrawals root and an empty withdrawals list,
// Shanghai; 4 blob gas used, excess blob gas and a zero parent beacon root,
// Cancun; 8 the empty requests hash, Prague). Then it anchors as an R line
// of block 0 does (vg_anchor0), so a validator starts from genesis with no
// tempo node to read block 0 from.
var vg_e_on: u64;
var vg_e_nonce: u64;        // 8
var vg_e_ts: u64;
var vg_e_gl: u64;
var vg_e_bf: u64;
var vg_e_fl: u64;
var vg_e_bu: u64;
var vg_e_xb: u64;
var vg_e_diff: u64;         // 32
var vg_e_mix: u64;          // 32
var vg_e_cb: u64;           // 32 (20 used)
var vg_e_extra: u64;        // 65536
var vg_e_xn: u64;
var vg_e_zero: u64;         // 256 zero bytes (parent hash, bloom, beacon root)
var vg_e_root: u64;         // 32
// sha256 of nothing: EIP-7685's requests hash with no requests
var vg_e_req: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
var vg_m_egen: [u8; 32] = " genesis built, state root ";

fn vg_gen_line() -> u64 {
    if vg_e_nonce == 0 {
        vg_e_nonce = arena_alloc(64);
        vg_e_diff = arena_alloc(64);
        vg_e_mix = arena_alloc(64);
        vg_e_cb = arena_alloc(64);
        vg_e_extra = arena_alloc(65536);
        vg_e_zero = arena_alloc(256);
        vg_e_root = arena_alloc(64);
    }
    if get_hex(vg_e_nonce) != 8 {
        vd_die(61);
    }
    vg_e_ts = get_dec();
    vg_e_gl = get_dec();
    vg_e_bf = get_dec();
    vg_e_fl = get_dec();
    vg_e_bu = get_dec();
    vg_e_xb = get_dec();
    if get_hex(vg_e_diff) != 32 || get_hex(vg_e_mix) != 32 || get_hex(vg_e_cb) != 20 {
        vd_die(61);
    }
    // the extra data: a DKG outcome is a few kB, the line's own bound
    skip_sp();
    let k = ip;
    while k < in_len && inb[k] != ' ' && inb[k] != '\n' fuel IN_CAP {
        k = k + 1;
    }
    if k - ip > 2 * 65536 + 2 {
        vd_die(61);
    }
    vg_e_xn = get_hex(vg_e_extra);
    vg_e_on = 1;
    return 0;
}

// Block 0 from the E line over the sealed alloc, into raw, anchored.
fn vg_gen_synth(gen: u64) -> u64 {
    if state_root(vg_e_root) != IF_OK {
        vd_die(62);
    }
    let req = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(req + i, hex_val(vg_e_req[2 * i]) * 16 + hex_val(vg_e_req[2 * i + 1]));
        i = i + 1;
    }
    let z = imp_trim32(vg_e_diff);
    enc_init();
    let b = enc_list_begin();
    let h = enc_list_begin();
    enc_u64(0);
    enc_u64(0);
    enc_u64(vg_e_ts % 1000);
    let e = enc_list_begin();
    enc_str(vg_e_zero, 32);
    enc_str(imp_empty_ommers, 32);
    enc_str(vg_e_cb, 20);
    enc_str(vg_e_root, 32);
    enc_str(imp_empty_root, 32);
    enc_str(imp_empty_root, 32);
    enc_str(vg_e_zero, 256);
    enc_str(vg_e_diff + z, 32 - z);
    enc_u64(0);
    enc_u64(vg_e_gl);
    enc_u64(0);
    enc_u64(vg_e_ts);
    enc_str(vg_e_extra, vg_e_xn);
    enc_str(vg_e_mix, 32);
    enc_str(vg_e_nonce, 8);
    if (vg_e_fl & 1) != 0 {
        enc_u64(vg_e_bf);
    }
    if (vg_e_fl & 2) != 0 {
        enc_str(imp_empty_root, 32);
    }
    if (vg_e_fl & 4) != 0 {
        enc_u64(vg_e_bu);
        enc_u64(vg_e_xb);
        enc_str(vg_e_zero, 32);
    }
    if (vg_e_fl & 8) != 0 {
        enc_str(req, 32);
    }
    enc_list_end(e);
    enc_list_end(h);
    let t = enc_list_begin();
    enc_list_end(t);
    let o = enc_list_begin();
    enc_list_end(o);
    if (vg_e_fl & 2) != 0 {
        let w = enc_list_begin();
        enc_list_end(w);
    }
    enc_list_end(b);
    if cap_full != 0 || wp > RAW_CAP {
        vd_die(62);
    }
    let n = wp;
    mem_copy(raw, wb, n);
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_egen));
    vg_hex32(vg_e_root);
    put(10);
    vg_anchor0(gen, n);
    return 0;
}

// raw (node/vectors.tl) as the RAW_CAP-byte block node_start allocated.
var vg_rawa: u64;
@trusted("vg_rawa is the RAW_CAP-byte arena block node_start allocated into raw (its only assignment, made with raw's; the arena never frees); halts unless raw is that block") @span(return, RAW_CAP) fn vg_rawb() -> u64 {
    if vg_rawa == 0 || raw != vg_rawa {
        rt_fatal(70);
        return 0;
    }
    return raw;
}

// Slot i's block (node/voter.tl vt_raw / vt_len) as a span of its n bytes.
@trusted("vt_raw[i] / vt_cap[i] are assigned together only in vt_keep_slot, to arena_alloc(n + 64) / n + 64 (the arena never frees), so vt_raw[i] maps vt_cap[i] bytes; halts unless i < VT_N, vt_raw[i] != 0, n is vt_len[i] and n <= vt_cap[i]") @span(return, n) fn vt_rawb(i: u64, n: u64) -> u64 {
    if i >= VT_N || vt_raw[i] == 0 || n != vt_len[i] || n > vt_cap[i] {
        rt_fatal(70);
        return 0;
    }
    return vt_raw[i];
}

// Block 0 (n bytes in raw) as the anchor: the voter's genesis digest into
// gen, epoch 0's identity from its extra data, kept for the devp2p peers.
fn vg_anchor0(gen: u64, n: u64) -> u64 {
    if vt_anchor(raw, n) != 0 {
        vd_die(60);
    }
    vg_anchored = 1;
    // epoch 0's identity, from the genesis outcome
    if ep_hdr(span_sl(vg_rawb(), RAW_CAP, 0, n), n) == 1 && ep_h_xn != 0 {
        nfin_learn(ep_hx(ep_h_xn), ep_h_xn);
    }
    mem_copy(gen, vt_tip, 32);
    // block 0 for the devp2p peers (node_dw_block)
    if n <= VG_GEN_MAX {
        vg_gen_raw = arena_alloc(n);
        mem_copy(vg_gen_raw, raw, n);
        vg_gen_n = n;
        mem_copy(bufaddr(vg_gen_h), gen, 32);
    }
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_anc));
    vg_hex32(gen);
    put(10);
    flush();
    return 0;
}

// The node input's "U 1" (or 2): each block the catch-up commits prints
// "node: vx <number> txs=<n> us=<us>", the time vt_at took executing it
// (decode, checks, execution and roots: what verifying it costs), for
// scripts/node-build/bench.sh CHECK=1.
var vg_vx: u64;
var vg_m_vx: [u8; 8] = " vx ";
var vg_m_vxt: [u8; 8] = " txs=";
var vg_m_vxu: [u8; 8] = " us=";
var vg_m_vxs: [u8; 16] = " vx summary";
var vg_m_vxh: [u8; 16] = " mp_hints=";
var vg_m_vxr: [u8; 16] = " rcw_hints=";
var vg_m_vpx: [u8; 64] = " vpx forks/hands/early/waits/restarts/missed ";
// node/vpx.tl's counts (with TL_PAR)
fn vg_vpx_put() -> u64 {
    if imp_px_w == 0 {
        return 0;
    }
    vg_puts(bufaddr(vg_m_vpx));
    put_num(vpx_forks);
    put(47);
    put_num(vpx_hands);
    put(47);
    put_num(vpx_early);
    put(47);
    put_num(vpx_waits);
    put(47);
    put_num(vpx_restarts);
    put(47);
    put_num(vpx_r_bad);
    return 0;
}
// "U 2" also fills the mempool before the catch-up's first block: the
// whole source (an "M" line before the blocks) is read, the recovery
// workers recover its senders and the entries are classified for the next
// block (pr_preclassify), as a validator that held the blocks'
// transactions in its pool before their proposals came.
var vg_vx_pw: u64;
var vg_m_vxp: [u8; 16] = " prewarm ";
fn vg_vx_prewarm() -> u64 {
    if vg_vx_pw == 1 || mp_fd == 0 {
        return 0;
    }
    vg_vx_pw = 1;
    flush();
    rcw_start(vg_recw);
    let t0 = sk_now_ms();
    while mp_poll(t0) > 0 fuel 1000000 {
    }
    let ts: u64 = imp_p_ms;
    let idle = 0;
    while pr_pcq < mp_tail && idle < 20000 fuel 100000000 {
        let q = pr_pcq;
        pr_preclassify(ts + 1, 1000);
        if pr_pcq == q {
            idle = idle + 1;
            store64(tmp, 0);
            store64(tmp + 8, 200000);
            syscall6(35, tmp, 0, 0, 0, 0, 0);
        } else {
            idle = 0;
        }
    }
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_vxp));
    put_num(mp_live);
    put(32);
    put_num(vt_n_rcw_hit);
    put(32);
    put_num(sk_now_ms() - t0);
    put(10);
    flush();
    return 0;
}

// After the catch-up, with "U 1": each block node_verify executed prints
// "node: vx <number> txs=<n> us=<us> view=<v> arr_ms=<ms> ok=<verdict>
// w=<unix ms>": vt_at's time for it and the time since its bytes arrived
// (node_block) to the verdict.
var vg_arr: [u64; VT_N];
var vg_arr_d: [u64; VT_N];          // the first 8 bytes of the digest it is for
var vg_m_vxv: [u8; 8] = " view=";
var vg_m_vxa: [u8; 16] = " arr_ms=";
var vg_m_vxo: [u8; 8] = " ok=";
fn vg_vx_vline(digest: u64, r: u64) -> u64 {
    let s = vt_find(digest);
    let now = sk_now_ms();
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_vx));
    if s == VT_NONE {
        put('?');
    } else {
        put_num(vt_num[s]);
    }
    vg_puts(bufaddr(vg_m_vxt));
    put_num(vt_vx_ltx);
    vg_puts(bufaddr(vg_m_vxu));
    put_num(vt_vx_last);
    vg_puts(bufaddr(vg_m_vxv));
    put_num(sx_hook_view);
    vg_puts(bufaddr(vg_m_vxa));
    if s != VT_NONE && vg_arr_d[s] == load64(digest) && now >= vg_arr[s] {
        put_num(now - vg_arr[s]);
    } else {
        put('?');
    }
    vg_puts(bufaddr(vg_m_vxo));
    put_num(r);
    vg_wall();
    put(10);
    return 0;
}

fn vg_vx_line(num: u64) -> u64 {
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_vx));
    put_num(num);
    vg_puts(bufaddr(vg_m_vxt));
    put_num(vt_vx_ltx);
    vg_puts(bufaddr(vg_m_vxu));
    put_num(vt_vx_last);
    put(10);
    return 0;
}

// TL_PAR's default in the validator (node/import.tl imp_px_dflt): a quarter
// of the CPUs this process may run on (sched_getaffinity), so four
// validators on one box split it, and none below eight CPUs, where two
// workers lose to sequential verification. Verified blocks then run on
// persistent TL_PAR workers (node/vpx.tl) without anyone setting TL_PAR,
// and so do built blocks: TL_WARM_BUILD defaults to 1 here (node/import.tl
// imp_wm_hand), the speculative builder posting its block to the same
// workers rather than forking its own (TL_PAR_BUILD stays 0 under this
// default, so a build the workers cannot take runs sequentially). On a
// 22-CPU slice shared by four validators that is 5 workers each, the
// setting box 20e5 measured. TL_PAR=<n> in the environment still wins,
// TL_WARM_BUILD=0 keeps builds off the workers, TL_PAR=0 turns them off.
var vg_cpu: [u8; 128];
fn vg_par_default() -> u64 {
    let nb = syscall6(204, 0, 128, bufaddr(vg_cpu), 0, 0, 0);
    if slt(nb, 1) == 1 || nb > 128 {
        return 0;
    }
    let nc = 0;
    let i = 0;
    while i < nb * 8 fuel 1024 {
        nc = nc + ((load8(bufaddr(vg_cpu) + i / 8) >> (i % 8)) & 1);
        i = i + 1;
    }
    let w = nc / 4;
    if w < 2 {
        w = 0;
    }
    imp_px_dflt = w;
    imp_wm_dflt = 1;
    return 0;
}

fn node_start(gen: u64) -> u64 {
    vg_tr_init();
    vg_par_default();
    tempo_schemas();
    // the transport's ChaCha20-Poly1305 on generated code (crypto/chacha_jit.tl)
    cp_use_jit();
    raw = arena_alloc(RAW_CAP);
    vg_rawa = raw;
    bh = arena_alloc(64);
    tmp = arena_alloc(64);
    vg_pfin = arena_alloc(32);
    let pa = arena_alloc(64);
    let pb = arena_alloc(64);
    let pc = arena_alloc(1048576);
    pr_init();
    nfin_init();
    // no per-transaction TXG debug lines (every block is executed here)
    if_txquiet = 1;
    // epoch boundaries write the committee (node_adapter.tl na_committee)
    imp_epoch_len = ep_len;
    if_epoch_len = ep_len;
    read_in();
    vg_recw = VG_RECW;
    vg_spec = VG_SPEC;
    vg_build_ms = VG_BUILD_MS;
    vg_sel_ms = VG_SEL_MS;
    vg_block_ms = VG_BLOCK_MS;
    let chain = 4217;
    let inited = 0;
    let num = 0;
    let cfail = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' {
            chain = get_dec();
        } else if tag == 'M' {
            vg_mempool_open();
        } else if tag == 'W' {
            vg_recw = get_dec();
        } else if tag == 'P' {
            vg_spec = get_dec();
        } else if tag == 'K' {
            vg_build_ms = get_dec();
            vg_sel_ms = vg_build_ms / 3;
        } else if tag == 'T' {
            vg_block_ms = get_dec();
        } else if tag == 'G' {
            vg_gossip_line();
        } else if tag == 'O' {
            vg_co = get_dec();
            if vg_co != 0 {
                vg_co = 1;
                pr_fx_st = 1;
                if vg_st_on == 0 {
                    vg_st_on = 1;
                    vg_st_ms = VG_BUILD_MS;
                }
            }
        } else if tag == 'Z' {
            vg_st_on = 1;
            vg_st_ms = get_dec();
            if vg_st_ms == 0 {
                vg_st_ms = VG_BUILD_MS;
            }
        } else if tag == 'D' {
            vg_devp2p_line();
        } else if tag == 'U' {
            vg_vx = get_dec();
        } else if tag == 'H' {
            // H <port> [<bytes>]: the RPC's block ring in that many bytes
            // (node/rpc.tl, default RS_CAP)
            let port = get_dec();
            let ringb = get_dec();
            if ringb != 0 && rpc_on == 0 {
                rs_cap = ringb;
            }
            vg_puts(bufaddr(vg_m_node));
            vg_puts(bufaddr(vg_m_rpc));
            put_num(port);
            // the mempool process (node/spv.tl) by default: TL_SPLITVAL=0
            // keeps the validator one process
            spv_dflt = 1;
            if vr_listen(port) == 0 {
                vg_puts(bufaddr(vg_m_ok));
            } else {
                vg_puts(bufaddr(vg_m_fail));
            }
            put(10);
            flush();
        } else if tag == 'B' {
            if inited == 0 {
                imp_init(chain);
                vt_init();
                vpx_init();
                nfin_chain = chain;
                inited = 1;
            }
            num = get_dec();
            get_hex(bh);
            get_dec();
            // ends the genesis load on the first block after it (st_load_done)
            prestate_reset();
            if vg_anchored == 0 && vg_e_on == 1 {
                vg_gen_synth(gen);
            }
            vg_rpc_anchor();
        } else if tag == 'E' {
            if inited == 0 {
                imp_init(chain);
                vt_init();
                vpx_init();
                nfin_chain = chain;
                inited = 1;
            }
            num = 0;
            prestate_reset();
            vg_gen_line();
        } else if tag == 'A' {
            get_hex(pa);
            get_hex(pb);
            let pnonce = get_dec();
            let cl = get_hex(pc);
            prestate_account(pa, pb, pnonce, pc, cl);
        } else if tag == 'S' {
            get_hex(pa);
            get_hex(pb);
            get_hex(pc);
            prestate_slot(pa, pb, pc);
        } else if tag == 'R' {
            let n = get_hex(raw);
            if vg_anchored == 0 {
                if num != 0 {
                    vd_die(60);
                }
                vg_anchor0(gen, n);
            } else {
                if vg_vx == 2 {
                    vg_vx_prewarm();
                }
                vt_node_block(bh, raw, n);
                vg_commit(bh, 0, num, 0, 0);
                if mem_eq(vt_tip, bh, 32) == 0 {
                    vg_puts(bufaddr(vg_m_node));
                    vg_puts(bufaddr(vg_m_cuf));
                    put_num(num);
                    vg_puts(bufaddr(vg_m_code));
                    put_num(vt_last_code);
                    put(10);
                    cfail = 1;
                    break;
                }
                vg_caught = vg_caught + 1;
                vg_input_boundary(span_sl(vg_rawb(), RAW_CAP, 0, n), n);
                if vg_vx != 0 {
                    vg_vx_line(num);
                }
            }
        } else {
            skip_line();
        }
    }
    if vg_anchored == 0 && vg_e_on == 1 {
        prestate_reset();
        vg_gen_synth(gen);
    }
    if vg_anchored == 0 {
        vd_die(60);
    }
    prestate_reset();
    vg_rpc_anchor();
    if cfail == 0 {
        vg_store_replay();
    }
    vg_puts(bufaddr(vg_m_node));
    vg_puts(bufaddr(vg_m_cu));
    put_num(vt_tip_num);
    put(32);
    vg_hex32(vt_tip);
    put(10);
    if vg_vx != 0 {
        // the stages (TL_STAGES=1), the senders taken from the mempool and
        // TL_PAR's counts over the catch-up
        vg_puts(bufaddr(vg_m_node));
        vg_puts(bufaddr(vg_m_vxs));
        imp_st_summary();
        vg_puts(bufaddr(vg_m_vxh));
        put_num(vt_n_mphint);
        vg_puts(bufaddr(vg_m_vxr));
        put_num(vt_n_rwhint);
        vg_vpx_put();
        imp_px_summary();
        put(10);
    }
    if mp_fd != 0 {
        // what the mempool source holds already
        let a = mp_poll(sk_now_ms());
        vg_puts(bufaddr(vg_m_node));
        vg_puts(bufaddr(vg_m_mpr));
        put_num(a);
        vg_puts(bufaddr(vg_m_mpb));
        put_num(mp_n_dup);
        put(47);
        put_num(mp_n_bad);
        put(10);
    }
    if dw_cfg == 1 {
        dw_start(gen, chain);
    }
    // TL_SPLITVAL (default 1): admission in a process of its own (node/spv.tl),
    // forked before the recovery workers so each process has its own
    spv_start();
    if mp_fd != 0 || vr_on == 1 {
        // sender recovery workers for the mempool (propose.tl rcw_start)
        flush();
        let nw = rcw_start(vg_recw);
        vg_puts(bufaddr(vg_m_node));
        vg_puts(bufaddr(vg_m_rw));
        put_num(nw);
        put(10);
    }
    flush();
    vg_inrun = 1;
    return 0;
}

// --- transaction gossip (channel 6) -------------------------------------------------

fn vg_gossip_line() -> u64 {
    while ip < in_len && inb[ip] == ' ' fuel IN_CAP {
        ip = ip + 1;
    }
    // devp2p then announces the pool to tempo peers only (net/dpeers.tl dw_tl)
    dw_skip_tl = 1;
    if ip < in_len && inb[ip] == '*' {
        vg_g_all = 1;
        ip = ip + 1;
        return 0;
    }
    if vg_g_keys == 0 {
        vg_g_keys = arena_alloc(32 * VG_GMAX);
    }
    if get_hex(tmp) == 32 && vg_g_n < VG_GMAX {
        mem_copy(vg_g_keys + 32 * vg_g_n, tmp, 32);
        vg_g_n = vg_g_n + 1;
    }
    return 0;
}

// Sends one channel 6 message to the gossip peers (the "G" lines): the
// number of peers it was queued for.
// The "G <key>" peer j's 32-byte key.
@trusted("vg_g_keys is 0 or the 32 * VG_GMAX-byte arena block vg_gossip_line allocated (its only assignment; the arena never frees); halts on 0 and on j >= VG_GMAX") @span(return, 32) fn vg_gkey(j: u64) -> u64 {
    if vg_g_keys == 0 || j >= VG_GMAX { rt_fatal(99); return 0; }
    return vg_g_keys + 32 * j;
}

@total @span(p, n) fn vg_gossip_send(p: u64, n: u64) -> u64 {
    let k = 0;
    if vg_g_all == 1 {
        k = np_bcast(6, 0, p, n);
    } else {
        let j = 0;
        while j < vg_g_n fuel VG_GMAX {
            let i = np_index(vg_gkey(j));
            if i != U64_ALL && i != np_me {
                k = wadd(k, np_send(i, 6, 0, p, n));
            }
            j = j + 1;
        }
    }
    return k;
}

// --- transaction gossip in batches, intake off the consensus path ----------------
//
// Gossip out. Each transaction the RPC pool turns pending was one channel 6
// message to every peer: at 10,000 tx/s into four validators each one
// sealed and wrote 7,500 messages a second to every peer and read and
// decrypted 22,500, a network poll each, in the streams that carry its
// votes. node_gossip_tx now appends the transaction to a batch (tag
// VG_GB_TAG, version 2, then per transaction a u64 LE length, the 20-byte
// sender its pool recovered and its bytes; version 1, without the sender,
// is still read) that goes out VG_GB_MS after its first transaction
// (node_idle), when VG_GB_CAP bytes are reached, and before a streamed
// selection. The RPC pool hands each entry to it once, as it first turns
// pending (node/rpc_pool.tl pl_sink_new), and a peer's copy of one the pool
// holds or a block included is not queued (vg_n_iq_known).
//
// Intake. A transaction from a peer (a batch's, an older peer's single
// one, or devp2p's, node_dw_tx) is not admitted where it is read: it is
// copied to the intake queue (VG_IQ_CAP bytes; one that does not fit is
// dropped, a peer's copy: the validator it was sent to holds it). The
// loop drains the queue between its network polls (node_intake, called by
// drivers/sx_validator.tl only when no message was waiting, or after a
// burst of them), for about VG_IN_US together with the RPC's requests:
// each queued transaction is posted to the sender recovery workers
// (node/propose.tl rcw_*, up to VG_IQ_AHEAD ahead of admission) and
// admitted (node/rpc_pool.tl's rules) once its worker is done, so the
// validator's thread does not recover a peer's sender nor wait for one
// (only a job still not done VG_IQ_WAIT_MS after it was posted is
// recovered there). A transaction both channel 6 and devp2p bring is
// queued once (vg_seen), and devp2p does not ask for one queued lately.
// Before, channel 6 and devp2p admitted each transaction as it was read,
// its sender recovered on the validator's thread (some 55 us), and the
// RPC served 16 requests of 100 transactions between two polls.
const VG_GB_TAG = 0xf6;
const VG_GB_CAP = 262144;      // a batch's bytes
const VG_GB_MS = 5;            // a batch waits at most this long
const VG_IQ_CAP = 16777216;    // the intake queue's bytes (some 100,000 transfers)
const VG_IQ_AHEAD = 4096;      // queued transactions posted ahead of admission
const VG_IQ_SELF = 18446744073709551615;  // a record's job: none; a wrap marker's length
const VG_IN_US = 2000;         // node_intake's budget a call
var vg_gb: u64;                // the batch going out
var vg_gbn: u64;               // its bytes (2: empty)
var vg_gbt: u64;               // the time of its first transaction
var vg_n_gbout: u64;           // batches sent
var vg_n_gbin: u64;            // batches received
var vg_iq: u64;                // the queue: records of a u64 length, a u64 job (position + 1), the hash and the bytes, 8-aligned
const VG_IQ_HDR = 88;           // length, job, hash, the time it was posted (ms), 1 + the peer's sender, the sender (20)
const VG_IQ_WAIT_MS = 50;       // a job not done this long after it was posted is recovered here
// Hashes queued lately (VG_SEEN slots of a hash's first 8 bytes, the
// newest one in its slot): a transaction channel 6 and devp2p both bring
// is queued once, and devp2p does not ask for one that is queued.
const VG_SEEN = 262144;
var vg_seen: u64;
var vg_n_iq_dup: u64;          // not queued: queued lately
var vg_n_iq_known: u64;        // not queued: the pool holds it or a block included it
var vg_n_iq_claim: u64;        // admitted with the sender the peer sent (its job not done yet)
var vg_iq_h: u64;              // admitted up to (byte position)
var vg_iq_p: u64;              // posted to the workers up to
var vg_iq_t: u64;              // queued up to
var vg_iq_n: u64;              // records queued, not admitted
@capacity(VG_IQ_AHEAD, drop) var vg_iq_np: u64;  // of which posted
var vg_iq_hi: u64;             // the most bytes queued at once (since the last stats line)
var vg_n_iq_in: u64;           // queued
var vg_n_iq_drop: u64;         // dropped: the queue was full
var vg_n_iq_shed: u64;         // dropped: the RPC was holding (vr_hold)
var vg_n_iq_adm: u64;          // admitted (tried)
var vg_n_iq_self: u64;         // of which recovered on this thread (no job)
var vg_n_iq_late: u64;         // of those, their job late
var vg_in_rpc_max: u64;        // the longest RPC part of a node_intake call (us)
var vg_n_in_slow: u64;         // node_intake calls over twice their budget
var vg_in_max: u64;            // the longest node_intake call (us, since the last stats line)
var vg_in_hot: u64;            // the RPC's busy level at the last node_intake
var vg_m_in: [u8; 128] = " intake q/hi/in/dup/drop/adm/self/late/new/bout/bin/slow/max_us/rpc_max_us/known/reoffer/claim/full/low/other ";

// Appends transaction p (n bytes) to the batch going out; 1 queued.
fn node_gossip_tx(p: u64, n: u64) -> u64 {
    if vg_g_all == 0 && vg_g_n == 0 {
        return 0;
    }
    if n == 0 || n + 30 > VG_GB_CAP {
        return 0;
    }
    if vg_gb == 0 {
        vg_gb = nd_alloc(VG_GB_CAP);
        store8(vg_gb, VG_GB_TAG);
        store8(vg_gb + 1, 2);
        vg_gbn = 2;
    }
    if vg_gbn + 28 + n > VG_GB_CAP {
        vg_gb_flush();
    }
    if vg_gbn == 2 {
        vg_gbt = sk_now_ms();
    }
    store64(vg_gb + vg_gbn, n);
    // the sender the pool recovered (zeros: none), so peers need not
    // recover it to admit the transaction
    if pl_sink_from != 0 {
        mem_copy(vg_gb + vg_gbn + 8, pl_sink_from, 20);
    } else {
        store64(vg_gb + vg_gbn + 8, 0);
        store64(vg_gb + vg_gbn + 16, 0);
        store64(vg_gb + vg_gbn + 20, 0);
    }
    mem_copy(vg_gb + vg_gbn + 28, p, n);
    vg_gbn = vg_gbn + 28 + n;
    vg_n_gout = vg_n_gout + 1;
    return 1;
}

// The batch buffer's first n bytes.
@trusted("vg_gb is 0 or the VG_GB_CAP-byte block node_gossip_tx allocated (its only assignment); halts on 0 and on n > VG_GB_CAP") @span(return, n) fn vg_gbp(n: u64) -> u64 {
    if vg_gb == 0 || n > VG_GB_CAP { rt_fatal(99); return 0; }
    return vg_gb;
}

// Sends the batch going out, if it holds a transaction.
@total fn vg_gb_flush() -> u64 {
    if vg_gb == 0 || vg_gbn <= 2 {
        return 0;
    }
    let gn = vg_gbn;
    vg_gossip_send(vg_gbp(gn), gn);
    vg_gbn = 2;
    vg_n_gbout = wadd(vg_n_gbout, 1);
    return 1;
}

fn node_tx_in(p: u64, n: u64) -> u64 {
    if n >= 2 && load8(p) == VG_ST_TAG && (load8(p + 1) == 1 || load8(p + 1) == 2) {
        return vg_st_in(p, n);
    }
    if n >= 2 && load8(p) == VG_SB_REQ && load8(p + 1) == 1 {
        return vg_sb_req_in(p, n);
    }
    if n >= 2 && load8(p) == VG_SB_BLK && load8(p + 1) == 1 {
        return vg_sb_blk_in(p, n);
    }
    // the mempool process admits peers' transactions (node/spv.tl)
    if spv_role == 1 {
        return spv_gin_put(1, p, n);
    }
    if n >= 2 && load8(p) == VG_GB_TAG && load8(p + 1) == 1 {
        vg_n_gbin = vg_n_gbin + 1;
        let q = 2;
        let a = 0;
        while q + 8 <= n fuel 1048576 {
            let m = load64(p + q);
            if m == 0 || m > n - q - 8 {
                break;
            }
            vg_n_gin = vg_n_gin + 1;
            a = a + vg_iq_put(p + q + 8, m, 0);
            q = q + 8 + m;
        }
        return a;
    }
    // version 2: each transaction after the sender its pool recovered
    if n >= 2 && load8(p) == VG_GB_TAG && load8(p + 1) == 2 {
        vg_n_gbin = vg_n_gbin + 1;
        let q = 2;
        let a = 0;
        while q + 28 <= n fuel 1048576 {
            let m = load64(p + q);
            if m == 0 || m > n - q - 28 {
                break;
            }
            vg_n_gin = vg_n_gin + 1;
            a = a + vg_iq_put(p + q + 28, m, p + q + 8);
            q = q + 28 + m;
        }
        return a;
    }
    vg_n_gin = vg_n_gin + 1;
    return vg_iq_put(p, n, 0);
}

// Queues transaction p (n bytes) from a peer for admission: 1 queued, 0
// dropped (the queue is full). Without the RPC pool it goes to the
// mempool at once, as before.
fn vg_iq_put(p: u64, n: u64, from20: u64) -> u64 {
    if vr_on == 0 {
        if mp_on == 1 {
            return mp_add(p, n);
        }
        return 0;
    }
    if n == 0 || n > VG_IQ_CAP / 4 {
        return 0;
    }
    // the RPC holding (node/val_rpc.tl vr_hold_tick): the pool has the
    // next blocks' worth, and the peer that sent this holds it
    if vr_hold == 1 {
        vg_n_iq_shed = vg_n_iq_shed + 1;
        return 0;
    }
    if vg_iq == 0 {
        vg_iq = nd_mmap(VG_IQ_CAP);
        vg_seen = nd_mmap(8 * VG_SEEN);
    }
    keccak256(p, n, bufaddr(vg_iq_hash));
    let hk = load64(bufaddr(vg_iq_hash));
    let sl = vg_seen + 8 * (hk % VG_SEEN);
    if load64(sl) == hk {
        vg_n_iq_dup = vg_n_iq_dup + 1;
        return 0;
    }
    // one the pool holds (its RPC took it first) or a block included is
    // not queued: no recovery job, no admission
    if vr_pool_has(bufaddr(vg_iq_hash)) == 1 || mp_was_included(bufaddr(vg_iq_hash)) == 1 {
        store64(sl, hk);
        vg_n_iq_known = vg_n_iq_known + 1;
        return 0;
    }
    let sz = VG_IQ_HDR + ((n + 7) & 18446744073709551608);
    let t = vg_iq_t;
    let off = t % VG_IQ_CAP;
    let pad = 0;
    if off + sz > VG_IQ_CAP {
        pad = VG_IQ_CAP - off;
    }
    if t + pad + sz - vg_iq_h > VG_IQ_CAP {
        vg_n_iq_drop = vg_n_iq_drop + 1;
        return 0;
    }
    if pad > 0 {
        store64(vg_iq + off, VG_IQ_SELF);   // the ring's tail is skipped
        t = t + pad;
        off = 0;
    }
    store64(vg_iq + off, n);
    store64(vg_iq + off + 8, 0);
    mem_copy(vg_iq + off + 16, bufaddr(vg_iq_hash), 32);
    store64(vg_iq + off + 56, 0);
    if from20 != 0 && (load64(from20) | load64(from20 + 8) | load64(from20 + 12)) != 0 {
        store64(vg_iq + off + 56, 1);
        mem_copy(vg_iq + off + 64, from20, 20);
    }
    mem_copy(vg_iq + off + VG_IQ_HDR, p, n);
    store64(sl, hk);
    vg_iq_t = t + sz;
    vg_iq_n = vg_iq_n + 1;
    vg_n_iq_in = vg_n_iq_in + 1;
    if vg_iq_t - vg_iq_h > vg_iq_hi {
        vg_iq_hi = vg_iq_t - vg_iq_h;
    }
    return 1;
}

// The ring offset of the record at byte position vg_iq_cur[0], past a
// wrap marker (vg_iq_cur[0] moved to the record).
var vg_iq_cur: [u64; 1];
var vg_iq_hash: [u8; 32];
fn vg_iq_at() -> u64 {
    let q = vg_iq_cur[0];
    let off = q % VG_IQ_CAP;
    if load64(vg_iq + off) == VG_IQ_SELF {
        vg_iq_cur[0] = q + (VG_IQ_CAP - off);
        return 0;
    }
    return off;
}

// 1 when a transaction with hash h32 was queued lately (devp2p's
// announcements: not asked for again).
fn vg_iq_seen(h32: u64) -> u64 {
    if vg_seen == 0 {
        return 0;
    }
    let hk = load64(h32);
    if load64(vg_seen + 8 * (hk % VG_SEEN)) == hk {
        return 1;
    }
    return 0;
}

// Posts queued transactions to the recovery workers, up to VG_IQ_AHEAD
// ahead of admission and while the ring has a free job.
fn vg_iq_post() -> u64 {
    if rcw_n == 0 || rcw_ro == 1 {
        return 0;
    }
    while vg_iq_p < vg_iq_t && vg_iq_np < VG_IQ_AHEAD fuel VG_IQ_AHEAD {
        vg_iq_cur[0] = vg_iq_p;
        let off = vg_iq_at();
        let q = vg_iq_cur[0];
        let n = load64(vg_iq + off);
        let jp = VG_IQ_SELF;
        if n <= RCW_PAY {
            let pos = rcw_post;
            let j = rcw_job(pos);
            if pos >= RCW_N && load64(j + 8) != pos - RCW_N + 1 {
                vt_n_rcw_full = vt_n_rcw_full + 1;
                return 0;               // no free job: later
            }
            store64(j + 8, 0);
            mem_copy(j + RCW_HDR, vg_iq + off + VG_IQ_HDR, n);
            store64(j + 16, n);
            mem_copy(j + 96, vg_iq + off + 16, 32);
            store64(j, pos + 1);
            rcw_post = pos + 1;
            vt_n_rcw_post = vt_n_rcw_post + 1;
            jp = pos + 1;
        }
        store64(vg_iq + off + 8, jp);
        store64(vg_iq + off + 48, imp_now_ms());
        vg_iq_p = q + VG_IQ_HDR + ((n + 7) & 18446744073709551608);
        vg_iq_np = vg_iq_np + 1;
    }
    return 0;
}

// Admits queued transactions whose senders are recovered, until the clock
// passes end (us) or the next one's worker is not done: the count.
fn vg_iq_admit(end: u64) -> u64 {
    let k = 0;
    while vg_iq_h < vg_iq_t fuel 1048576 {
        vg_iq_cur[0] = vg_iq_h;
        let off = vg_iq_at();
        let q = vg_iq_cur[0];
        let n = load64(vg_iq + off);
        let jp = load64(vg_iq + off + 8);
        if jp == 0 && rcw_n != 0 {
            return k;                   // not posted yet (no free job)
        }
        let posted = 0;
        if q < vg_iq_p {
            posted = 1;
        }
        // one a block committed since it was queued is not admitted
        if mp_was_included(vg_iq + off + 16) == 1 {
            vg_n_iq_known = vg_n_iq_known + 1;
        } else {
            let use = 0;
            let claim = 0;
            let cjp = 0;
            if jp != 0 && jp != VG_IQ_SELF {
                let j = rcw_job(jp - 1);
                if load64(j) == jp {
                    if load64(j + 8) == jp {
                        use = jp;
                    } else if imp_now_ms() < load64(vg_iq + off + 48) + VG_IQ_WAIT_MS {
                        return k;       // its worker is on it
                    } else {
                        vg_n_iq_late = vg_n_iq_late + 1;
                        // late: the peer's sender rather than a recovery
                        // here; the job, done later, gives the builder its own
                        if load64(vg_iq + off + 56) == 1 {
                            claim = 1;
                            cjp = jp;
                        }
                    }
                }
            } else if load64(vg_iq + off + 56) == 1 {
                claim = 1;
            }
            if claim == 1 {
                vg_n_iq_claim = vg_n_iq_claim + 1;
                vr_claim20 = vg_iq + off + 64;
                vr_claim_jp = cjp;
            } else if use == 0 {
                vg_n_iq_self = vg_n_iq_self + 1;
            }
            vg_n_gnew = vg_n_gnew + vr_gossip_in_job(vg_iq + off + VG_IQ_HDR, n, use);
            vr_claim20 = 0;
            vr_claim_jp = 0;
            vg_n_iq_adm = vg_n_iq_adm + 1;
        }
        vg_iq_h = q + VG_IQ_HDR + ((n + 7) & 18446744073709551608);
        if vg_iq_p < vg_iq_h {
            vg_iq_p = vg_iq_h;
        }
        vg_iq_n = vg_iq_n - 1;
        if posted == 1 {
            vg_iq_np = vg_iq_np - 1;
        }
        k = k + 1;
        if (k & 3) == 0 && imp_now_us() >= end {
            return k;
        }
    }
    return k;
}

// Between the validator's network polls when no consensus message waits
// (drivers/sx_validator.tl): the intake queue and the RPC's requests, for
// about VG_IN_US (the queue half of it first, the RPC at least one
// request). Returns the RPC's busy level (node/val_rpc.tl vr_poll_until).
fn node_intake(now: u64) -> u64 {
    if spv_role == 1 {
        return spv_pump(now);
    }
    let t0 = imp_now_us();
    let end = t0 + VG_IN_US;
    if vg_iq_n > 0 {
        vg_iq_post();
        vg_iq_admit(t0 + VG_IN_US / 2);
    }
    let t1 = imp_now_us();
    vg_in_hot = vr_poll_until(end);
    if imp_now_us() - t1 > vg_in_rpc_max {
        vg_in_rpc_max = imp_now_us() - t1;
    }
    if vg_iq_n > 0 && imp_now_us() < end {
        vg_iq_post();
        vg_iq_admit(end);
    }
    vg_iq_post();
    let d = imp_now_us() - t0;
    if d > vg_in_max {
        vg_in_max = d;
    }
    if d > 2 * VG_IN_US {
        vg_n_in_slow = vg_n_in_slow + 1;
    }
    return vg_in_hot;
}

var vg_m_rpcw: [u8; 8] = " rpcw ";
var vg_m_gskip: [u8; 8] = " gskip ";
var vg_m_hold: [u8; 40] = " hold n/ms/req/req_ms/shed/drop ";
// The RPC pool (node/rpc_pool.tl) on the stats line: its pending and queued
// entries (of which gossiped in), refusals for want of room and at the
// sender's queued cap, entries evicted from pending and queued, pending
// entries demoted by an eviction before them, and eviction scans.
var vg_m_pool: [u8; 64] = " rpool pend/queued/gossip/full/acct/evp/evq/cut/trim/shed ";
@total fn vg_pool_stats() -> u64 {
    if vr_on == 0 || pl_ready == 0 {
        return 0;
    }
    na_eputs(vg_m_pool, 56);
    na_enum(wadd(pl_cn[2], pl_cn[3]));
    na_eput(47);
    na_enum(wadd(pl_cn[4], pl_cn[5]));
    na_eput(47);
    na_enum(wadd(pl_cn[2], pl_cn[4]));
    na_eput(47);
    na_enum(pl_n_full);
    na_eput(47);
    na_enum(pl_n_acct);
    na_eput(47);
    na_enum(pl_n_evp);
    na_eput(47);
    na_enum(pl_n_evq);
    na_eput(47);
    na_enum(pl_n_cut);
    na_eput(47);
    na_enum(pl_n_trim);
    na_eput(47);
    na_enum(pl_n_shed);
    return 0;
}

@total fn vg_in_stats() -> u64 {
    if (vg_n_iq_in | vg_n_gbout | vr_n_req) == 0 {
        return 0;
    }
    na_eputs(vg_m_in, 128);
    na_enum(vg_iq_n);
    na_eput(47);
    na_enum(vg_iq_hi);
    na_eput(47);
    na_enum(vg_n_iq_in);
    na_eput(47);
    na_enum(vg_n_iq_dup);
    na_eput(47);
    na_enum(vg_n_iq_drop);
    na_eput(47);
    na_enum(vg_n_iq_adm);
    na_eput(47);
    na_enum(vg_n_iq_self);
    na_eput(47);
    na_enum(vg_n_iq_late);
    na_eput(47);
    na_enum(vg_n_gnew);
    na_eput(47);
    na_enum(vg_n_gbout);
    na_eput(47);
    na_enum(vg_n_gbin);
    na_eput(47);
    na_enum(vg_n_in_slow);
    na_eput(47);
    na_enum(vg_in_max);
    na_eput(47);
    na_enum(vg_in_rpc_max);
    na_eput(47);
    na_enum(vg_n_iq_known);
    na_eput(47);
    na_enum(vr_n_reoffer);
    na_eput(47);
    na_enum(vg_n_iq_claim);
    na_eput(47);
    na_enum(pl_n_gfull);
    na_eput(47);
    na_enum(pl_n_glow);
    na_eput(47);
    na_enum(pl_n_gother);
    // node/val_rpc.tl's front workers: " rpcw <workers>/<calls admitted
    // from their rings>/<with their sender>/<ms vr_poll and vr_poll_until
    // spent, front workers or not>"
    na_eputs(vg_m_rpcw, 8);
    na_enum(vr_fr_n);
    na_eput(47);
    na_enum(vr_n_fr);
    na_eput(47);
    na_enum(vr_n_fr_rec);
    na_eput(47);
    na_enum(vr_rpc_us / 1000);
    na_eputs(bufaddr(vg_m_gskip), 8);
    na_enum(vr_n_gskip);
    na_eputs(bufaddr(vg_m_hold), 40);
    na_enum(vr_n_hold);
    na_eput(47);
    na_enum(vr_hold_msv);
    na_eput(47);
    na_enum(vr_hreq);
    na_eput(47);
    na_enum(vr_hreq_ms);
    na_eput(47);
    na_enum(vr_hshed);
    na_eput(47);
    na_enum(vg_n_iq_shed);
    vg_in_max = 0;
    vg_in_rpc_max = 0;
    vg_iq_hi = 0;
    return 0;
}

// --- streamed selections (channel 6, tempolang peers only) ------------------------
//
// "Z <ms>" on the node input turns streaming on with a build budget of ms
// (0: VG_BUILD_MS). Our proposal then selects only what its measured work
// per transaction fits in the budget and executes all of it (node/propose.tl
// vt_stream), and between the selection and the execution sends the
// gossip peers (the "G" lines) the selection: tag VG_ST_TAG, version 1,
// epoch, view, parent view, timestamp (ms) as u64 LE, the parent digest,
// our key, the fee recipient (20), the extra data's length (u64) and bytes,
// the transaction count (u64) and per transaction its hash (32), a length
// (u64) and that many bytes: the raw transaction when it reached our pool
// less than VG_ST_FRESH_MS ago (one gossip may not have reached the peer
// yet; the peer adds it to its pool, mp_add hashing it, so a lacking peer
// still rebuilds), else none (0). A peer that holds or now has every
// transaction rebuilds the block from it (pr_spec) while we
// build: the same parent, header and transactions give the same digest,
// and the block is kept verified with its overlay, so our proposal verifies
// at once (a "hit"). Any difference (a transaction it lacks, a cut, a
// struck transaction we selected again around) gives another digest, and
// our block is then verified as usual. Tempo validators register no
// channel 6 and are never sent one.
const VG_ST_TAG = 0xf5;
const VG_ST_CAP = 8388608;      // 8 MiB: the overlap's selections carry every transaction
const VG_ST_HDR = 134;          // 2 + 4 * 8 + 32 + 32 + 20 + 8 + 8 (+ extra, hashes)
const VG_ST_RING = 8;
const VG_ST_WAIT_MS = 2000;     // a selection whose parent we lack waits this long
const VG_ST_FRESH_MS = 2000;    // a transaction this young goes with its bytes
const VG_ST_REC = 40;           // per transaction: hash, length (+ bytes)
var vg_st_on: u64;
var vg_st_ms: u64;
// Overlap (the node input's "O 1", tl-validator-full.sh OVERLAP): the
// speculative child (propose.tl pr_fork, pr_fx_st) leaves its selection
// for us to stream as soon as it has made it, while it executes (not after
// node_propose takes its block, when streaming had nothing left to do), so
// the tempolang peers rebuild the block alongside it and verify its
// proposal by its digest; and a peer that rebuilt a streamed block forks
// its own next block on it at once (vg_co_want) instead of after the
// proposal arrives and verifies. Build and verification of a height then
// run together, and the next height's build starts when they end. Turns
// streaming on ("Z").
var vg_co: u64;
var vg_co_gen: u64;              // the child generation already streamed
var vg_n_co_sent: u64;           // selections streamed from a child
var vg_n_co_fork: u64;           // forks on a rebuilt streamed block
var vg_m_co: [u8; 24] = " overlap sent/fork ";
var vg_st_tx: u64;              // VG_ST_CAP: the selection we send
var vg_st_rx: u64;              // VG_ST_CAP: the last one received
var vg_st_rxn: u64;
var vg_st_have: u64;            // 1: vg_st_rx waits for its parent
var vg_st_t: u64;
var vg_st_ring: u64;            // VG_ST_RING * 32: digests rebuilt
var vg_st_ri: u64;
var vg_st_dig: [u8; 32];
var vg_st_led: [u8; 32];
var vg_n_st_sent: u64;
var vg_n_st_in: u64;
var vg_n_st_built: u64;
var vg_n_st_fail: u64;
var vg_n_st_miss: u64;          // a transaction not in our pool
var vg_n_st_late: u64;          // its parent never came
var vg_n_st_hit: u64;           // a proposal we had rebuilt
var vg_n_st_ms: u64;            // the rebuilds' time (ms)
var vg_n_st_carry: u64;         // transactions sent with their bytes
var vg_n_st_add: u64;           // received ones our pool lacked, added
var vg_m_st: [u8; 48] = " stream sent/in/built/fail/miss/late/hit/ms ";
var vg_m_st2: [u8; 24] = " stream carried/added ";
var vg_m_st3: [u8; 48] = " stream fail parse/parent/build/seal/missn ";
var vg_n_stf_parse: u64;
var vg_n_stf_miss_n: u64;       // hashes missing, summed over missed selections

@total @once fn vg_st_init() -> u64 {
    if vg_st_tx == 0 {
        vg_st_tx = nd_alloc(VG_ST_CAP);
        vg_st_rx = nd_alloc(VG_ST_CAP);
        vg_st_ring = nd_alloc(32 * VG_ST_RING);
    }
    return 0;
}

// Sends the selection pr_begin made (pr_sel, pr_b_ts) for view.
fn vg_st_send(view: u64) -> u64 {
    if pr_nsel == 0 || VG_ST_HDR + vt_extra_n + VG_ST_REC * pr_nsel > VG_ST_CAP {
        return 0;
    }
    vg_st_init();
    let b = vg_st_tx;
    store8(b, VG_ST_TAG);
    store8(b + 1, 2);
    store64(b + 2, vt_ctx_epoch);
    store64(b + 10, view);
    store64(b + 18, vt_ctx_pview);
    store64(b + 26, pr_b_ts);
    mem_copy(b + 34, imp_p_hash, 32);
    mem_copy(b + 66, vt_ctx_leader, 32);
    mem_copy(b + 98, vt_fee_recipient, 20);
    store64(b + 118, vt_extra_n);
    let p = b + 126;
    if vt_extra_n > 0 {
        mem_copy(p, vt_extra, vt_extra_n);
        p = p + vt_extra_n;
    }
    store64(p, pr_nsel);
    p = p + 8;
    // the bytes of young transactions while the hash-only rest still fits
    let room = VG_ST_CAP - (p - b) - VG_ST_REC * pr_nsel;
    let now = sk_now_ms();
    let i = 0;
    while i < pr_nsel fuel PR_MAXTX {
        let s = pr_sel[i];
        mem_copy(p, mp_h + s * 32, 32);
        store64(p + 32, 0);
        p = p + VG_ST_REC;
        if now <= mp_t[s] + VG_ST_FRESH_MS && mp_len[s] <= room {
            store64(p - 8, mp_len[s]);
            mem_copy(p, mp_raw[s], mp_len[s]);
            p = p + mp_len[s];
            room = room - mp_len[s];
            vg_n_st_carry = vg_n_st_carry + 1;
        }
        i = i + 1;
    }
    vg_n_st_sent = vg_n_st_sent + 1;
    // the transactions gossiped before it go first
    vg_gb_flush();
    return vg_gossip_send(b, p - b);
}

// The child's selection (vg_co), streamed once per child as vg_st_send
// streams ours: its consensus context from the fork's header. Only once
// its view's seed names us the leader: every validator forks a build for
// the next view before it knows who leads it (the seed comes with the
// parent's notarization), and the peers rebuild the first stream of a
// view they get, so a stream from a validator that does not lead would
// only cost them a build and the leader's block a full verification.
fn vg_co_send() -> u64 {
    if vg_co == 0 || pr_fx_gen == vg_co_gen {
        return 0;
    }
    let q = pr_fx_sel();
    if q == 0 || sx_leader(load64(pr_fx + 32)) != sx_me[sx_inst] {
        return 0;                    // only once we know we lead its view
    }
    vg_co_gen = pr_fx_gen;
    let n = pr_fx_sel_n;
    if n < 8 || 126 + n > VG_ST_CAP {
        return 0;
    }
    vg_st_init();
    let h = pr_fx;
    let b = vg_st_tx;
    store8(b, VG_ST_TAG);
    store8(b + 1, 2);
    store64(b + 2, load64(h + 48));
    store64(b + 10, load64(h + 32));
    store64(b + 18, load64(h + 40));
    store64(b + 26, load64(h + 280));
    mem_copy(b + 34, h + 104, 32);
    if sx_participant_pk(vd_me, b + 66) != 1 {
        return 0;
    }
    mem_copy(b + 98, vt_fee_recipient, 20);
    store64(b + 118, 0);
    mem_copy(b + 126, q, n);
    vg_n_st_sent = vg_n_st_sent + 1;
    vg_n_co_sent = vg_n_co_sent + 1;
    if vd_tr != 0 {
        vd_tr_ev('s', load64(h + 32), load64(q));
    }
    vg_gb_flush();
    return vg_gossip_send(b, 126 + n);
}

// node_propose for the view the child builds: its selection streamed
// first, waiting for it (bounded) when the child has not made it yet.
fn vg_co_wait(view: u64) -> u64 {
    if vg_co == 0 || pr_fx_pid == 0 || pr_fx == 0 || pr_fx_gen == vg_co_gen {
        return 0;
    }
    if load64(pr_fx) != pr_fx_gen || load64(pr_fx + 32) != view {
        return 0;
    }
    let t0 = sk_now_ms();
    while pr_fx_sel() == 0 && load64(pr_fx + 8) == 1 && sk_now_ms() < t0 + VG_CO_WAIT_MS fuel 100000000 {
        store64(pr_fx_ts, 0);
        store64(pr_fx_ts + 8, 200000);
        syscall6(35, pr_fx_ts, 0, 0, 0, 0, 0);
    }
    return vg_co_send();
}
const VG_CO_WAIT_MS = 300;

// A rebuilt streamed block of view v (vg_co): our next block forks on it
// now, as on a verified proposal (vg_spec_want), with the stream's epoch.
fn vg_co_want(digest: u64, v: u64, e: u64) -> u64 {
    // sub-block rounds build on the leader's request instead (vg_spec_want)
    if vg_co == 0 || vg_spec == 0 || vg_inrun == 0 || mp_fd == 0 || vg_sb_cfg() == 1 {
        return 0;
    }
    if e != sx_hook_epoch || (e == vg_sp_epoch && vg_sp_any == 1 && (v < vg_sp_pview || (v == vg_sp_pview && mem_eq(bufaddr(vg_sp_par), digest, 32) == 1))) {
        return 0;
    }
    if vg_other_leads(v + 1) == 1 {
        return 0;
    }
    vg_sp_any = 1;
    mem_copy(bufaddr(vg_sp_par), digest, 32);
    vg_sp_pview = v;
    vg_sp_view = v + 1;
    vg_sp_epoch = e;
    vg_sp_pend = 1;
    vg_n_co_fork = vg_n_co_fork + 1;
    return 1;
}

fn vg_st_in(p: u64, n: u64) -> u64 {
    vg_n_st_in = vg_n_st_in + 1;
    if n < VG_ST_HDR || n > VG_ST_CAP || vt_ready == 0 || pr_ready == 0 {
        return 0;
    }
    vg_st_init();
    mem_copy(vg_st_rx, p, n);
    vg_st_rxn = n;
    vg_st_have = 1;
    vg_st_t = sk_now_ms();
    vg_st_try();
    return 0;
}

// Rebuilds the waiting selection once its parent is here.
fn vg_st_try() -> u64 {
    if vg_st_have == 0 {
        return 0;
    }
    let b = vg_st_rx;
    let n = vg_st_rxn;
    let xn = load64(b + 118);
    if xn > n || 126 + xn + 8 > n {
        vg_st_have = 0;
        return 0;
    }
    let q = b + 126 + xn;
    let k = load64(q);
    q = q + 8;
    let ver = load8(b + 1);
    let rec = 32;
    if ver == 2 {
        rec = VG_ST_REC;
    }
    if k == 0 || k > PR_MAXTX || (q - b) + rec * k > n {
        vg_st_have = 0;
        return 0;
    }
    let parent = b + 34;
    if vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0 {
        let s = vt_find(parent);
        if s == VT_NONE {
            if sk_now_ms() > vg_st_t + VG_ST_WAIT_MS {
                vg_st_have = 0;
                vg_n_st_late = vg_n_st_late + 1;
            }
            return 0;
        }
    }
    vg_st_have = 0;
    // first the young transactions our pool lacks (an add may drop the
    // pool's oldest entry), then every hash to its pool slot
    let i = 0;
    let h = q;
    while ver == 2 && i < k fuel PR_MAXTX {
        let m = load64(h + 32);
        if m > n || (h - b) + VG_ST_REC + m > n {
            vg_n_st_fail = vg_n_st_fail + 1;
            vg_n_stf_parse = vg_n_stf_parse + 1;
            return 0;
        }
        if m > 0 && mp_find(h) == MP_NONE && mp_add(h + VG_ST_REC, m) == 1 {
            vg_n_st_add = vg_n_st_add + 1;
        }
        h = h + VG_ST_REC + m;
        i = i + 1;
    }
    i = 0;
    h = q;
    while i < k fuel PR_MAXTX {
        let s = mp_find(h);
        if s == MP_NONE {
            vg_n_st_miss = vg_n_st_miss + 1;
            while i < k fuel PR_MAXTX {
                if mp_find(h) == MP_NONE {
                    vg_n_stf_miss_n = vg_n_stf_miss_n + 1;
                }
                if ver == 2 {
                    h = h + VG_ST_REC + load64(h + 32);
                } else {
                    h = h + 32;
                }
                i = i + 1;
            }
            return 0;
        }
        pr_sel[i] = s;
        if ver == 2 {
            h = h + VG_ST_REC + load64(h + 32);
        } else {
            h = h + 32;
        }
        i = i + 1;
    }
    pr_nsel = k;
    // the leader's header fields, ours restored after
    let fr = vt_fee_recipient;
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    mem_copy(vg_st_led, b + 66, 32);
    vt_ctx_epoch = load64(b + 2);
    vt_ctx_pview = load64(b + 18);
    mem_copy(vt_ctx_leader, vg_st_led, 32);
    vt_fee_recipient = b + 98;
    vt_extra = b + 126;
    vt_extra_n = xn;
    vt_ctx_on = 0;
    if vd_tr != 0 {
        vd_tr_ev('y', load64(b + 10), k);
    }
    let t0 = sk_now_ms();
    let v = pr_spec(parent, load64(b + 10), load64(b + 26), bufaddr(vg_st_dig));
    if vd_tr != 0 {
        vd_tr_ev('z', load64(b + 10), v);
    }
    vg_n_st_ms = vg_n_st_ms + sk_now_ms() - t0;
    vt_fee_recipient = fr;
    vt_extra_n = 0;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    pr_nsel = 0;
    if v == 1 {
        vg_n_st_built = vg_n_st_built + 1;
        mem_copy(vg_st_ring + 32 * (vg_st_ri % VG_ST_RING), bufaddr(vg_st_dig), 32);
        vg_st_ri = vg_st_ri + 1;
        vg_co_want(bufaddr(vg_st_dig), load64(b + 10), load64(b + 2));
    } else {
        vg_n_st_fail = vg_n_st_fail + 1;
    }
    return v;
}

@total fn vg_st_rebuilt(d: u64) -> u64 {
    if vg_st_ring == 0 {
        return 0;
    }
    let i = 0;
    while i < VG_ST_RING fuel VG_ST_RING {
        if mem_eq(wadd(vg_st_ring, 32 * i), d, 32) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// --- sub-blocks (TL_SUBBLK, tl to tl only) -----------------------------------
//
// TL_SUBBLK=<ms> (0 or unset: off) splits a block's build among the round's
// vd_n participants by sender (node/propose.tl pr_sb_*). The leader, asked
// to propose, sends its gossip peers (the "G" lines: tl validators only,
// as tempo drops channel 6) a request (tag VG_SB_REQ, version 1: epoch,
// view, parent view, timestamp, parent digest, leader key, fee recipient,
// a zero word and the partition count np), then builds its own partition's
// sub-block while the others build theirs. Participant i, on a request
// from the leader, selects and executes partition i of its pool on that
// parent with those header fields (pr_subblock, at most TL_SUBBLK_BUILD
// ms, default VG_SB_BMS, each transaction recorded as a TL_PAR worker
// records it: node/import.tl imp_sb_run) and sends the leader what
// executed (tag VG_SB_BLK, version 1: epoch, view, parent digest, i, the
// count, then per transaction its hash, the length of its bytes (always
// sent), its record's length (0: none), the bytes and
// the record, each padded to 8). The leader waits until every partition's
// sub-block came, or TL_SUBBLK ms passed (node_propose returns 0
// meanwhile and the voter asks again), not waiting for a partition that
// missed the last VG_SB_MISS rounds (a validator that does not speak
// this: a tempo node drops these messages). It then selects the missing
// partitions itself and executes the union in build mode: sub-blocks in
// the order (view + j) mod np, j = 0..np-1, each in its builder's order,
// then its own selection. A record replays only while every read it made
// answers the same on the leader's state (imp_sb_commit); anything else
// executes there, and a transaction that does not import in the union is
// struck as in any build. The sealed block is an ordinary block: its
// digest, roots and receipts are the leader's execution's, and verifiers
// import it as any other, so nothing a peer sends is taken on trust: a
// wrong or withheld sub-block costs only what it would have added.
const VG_SB_REQ = 0xf7;
const VG_SB_BLK = 0xf8;
const VG_SB_NMAX = 8;
const VG_SB_CAP = 16711680;     // a sub-block's bytes (under net/peers.tl NP_CAP)
const VG_SB_HDR = 72;           // 2 + 8 + 8 + 32 + 8 + 8, padded
const VG_SB_TREC = 48;          // hash, bytes' length, record's length
const VG_SB_BMS = 250;          // a builder's budget (ms)
const VG_SB_MISS = 3;
const VG_SB_XNS = 30000;        // a builder's first estimate (ns a transaction)
var vg_sb_cfgd: u64;
var vg_sb_on: u64;
var vg_sb_ms: u64;              // the leader's wait
var vg_sb_bms: u64;
var vg_sb_cap: u64;
var vg_sb_xns: u64;             // a builder's measured ns a transaction
var vg_sb_v: u64;               // view + 1 of the round we lead (0: none)
var vg_sb_par: [u8; 32];
var vg_sb_t0: u64;
var vg_sb_ts: u64;
var vg_sb_np: u64;
var vg_sb_got: u64;
var vg_sb_len: [u64; VG_SB_NMAX];
var vg_sb_miss: [u64; VG_SB_NMAX];
var vg_sb_buf: u64;             // VG_SB_NMAX * VG_SB_CAP
var vg_sb_tx: u64;              // VG_SB_CAP: what we send
var vg_sb_rq: u64;              // VG_ST_CAP: the last request
var vg_sb_rqn: u64;
var vg_sb_rqhave: u64;
var vg_sb_rqt: u64;
var vg_sb_from: u64;            // the peer the request came from (the leader)
var vg_sb_led: [u8; 32];
var vg_sb_mark: [u64; MP_N];    // vg_sb_v of the union a slot went into
var vg_sb_k1: [u8; 16] = "TL_SUBBLK=";
var vg_sb_k2: [u8; 24] = "TL_SUBBLK_BUILD=";
var vg_sb_k3: [u8; 16] = "TL_SUBBLK_CAP=";
var vg_n_sb_req: u64;           // requests sent (rounds led)
var vg_n_sb_rin: u64;           // requests received
var vg_n_sb_built: u64;         // sub-blocks built and sent
var vg_n_sb_btx: u64;           // their transactions
var vg_n_sb_bms: u64;           // their build time (ms)
var vg_n_sb_in: u64;            // sub-blocks received for our round
var vg_n_sb_used: u64;          // of their transactions, in the union
var vg_n_sb_union: u64;         // union transactions handed to the build
var vg_n_sb_wait: u64;          // rounds sealed at the wait's end, short of a sub-block
var vg_n_sb_late: u64;          // requests whose parent never came
var vg_m_sb: [u8; 72] = " subblk req/rin/built/btx/bms/in/used/union/wait/late ";
var vg_m_sb2: [u8; 32] = " subrec rep/rerun/norec ";
var vg_n_sb_osel: u64;          // the leader's own selections for its unions
var vg_n_sb_otake: u64;         // of those, in the union (no sub-block had them)
var vg_m_sb3: [u8; 24] = " sublead sel/took ";

fn vg_sb_cfg() -> u64 {
    if vg_sb_cfgd == 0 {
        vg_sb_init();
    }
    return vg_sb_on;
}

@once fn vg_sb_init() -> u64 {
    if vg_sb_cfgd == 1 {
        return 0;
    }
    vg_sb_cfgd = 1;
    vg_sb_ms = imp_env(bufaddr(vg_sb_k1), 10, 0);
    vg_sb_bms = imp_env(bufaddr(vg_sb_k2), 16, VG_SB_BMS);
    vg_sb_cap = imp_env(bufaddr(vg_sb_k3), 14, 0);
    vg_sb_xns = VG_SB_XNS;
    // TL_MP=<ms>: multi-proposer lanes (vg_mp_*), on the sub-block builder
    let mw = imp_env(bufaddr(vg_mp_k1), 6, 0);
    if mw > 0 {
        vg_mp_on = 1;
        vg_sb_ms = mw;
        vg_mp_pb = nd_alloc(VG_SB_NMAX * VG_SB_CAP);
        vg_ml_on = imp_env(bufaddr(vg_ml_k), 11, 1);
    }
    if vg_sb_ms > 0 {
        vg_sb_on = 1;
        vg_sb_buf = nd_alloc(VG_SB_NMAX * VG_SB_CAP);
        vg_sb_tx = nd_alloc(VG_SB_CAP);
        vg_sb_rq = nd_alloc(VG_ST_CAP);
    }
    return 0;
}

// The parent's timestamp (ms), or U64_ALL when we lack it.
fn vg_sb_pms(parent: u64) -> u64 {
    let s = vt_find(parent);
    if s != VT_NONE {
        return vt_ms[s];
    }
    if vt_have_tip == 1 && mem_eq(parent, vt_tip, 32) == 1 {
        return vt_tip_ms;
    }
    return U64_ALL;
}

fn vg_sb_req_send(view: u64, parent: u64, ts: u64, np: u64) -> u64 {
    let b = vg_sb_tx;
    store8(b, VG_SB_REQ);
    store8(b + 1, 1);
    store64(b + 2, vt_ctx_epoch);
    store64(b + 10, view);
    store64(b + 18, vt_ctx_pview);
    store64(b + 26, ts);
    mem_copy(b + 34, parent, 32);
    mem_copy(b + 66, vt_ctx_leader, 32);
    mem_copy(b + 98, vt_fee_recipient, 20);
    store64(b + 118, 0);
    store64(b + 126, np);
    vg_gb_flush();
    return vg_gossip_send(b, 134);
}

fn vg_sb_req_in(p: u64, n: u64) -> u64 {
    vg_n_sb_rin = vg_n_sb_rin + 1;
    if vg_sb_cfg() == 0 || n < 134 || n > VG_ST_CAP || vt_ready == 0 || pr_ready == 0 {
        return 0;
    }
    mem_copy(vg_sb_rq, p, n);
    vg_sb_rqn = n;
    vg_sb_from = np_from;
    vg_sb_rqhave = 1;
    vg_sb_rqt = sk_now_ms();
    vg_sb_try();
    return 0;
}

// A builder's cap: TL_SUBBLK_CAP, else what its budget executes at its
// measured rate.
fn vg_sb_bcap() -> u64 {
    if vg_sb_cap > 0 {
        return vg_sb_cap;
    }
    if vg_sb_xns == 0 {
        return 0;
    }
    return vg_sb_bms * 1000000 / vg_sb_xns + 64;
}

// Our partition's sub-block of the request at vg_sb_rq (the header fields
// of vg_sb_req_send) into o: its length, or 0.
fn vg_sb_build(o: u64) -> u64 {
    let b = vg_sb_rq;
    let np = load64(b + 126);
    let parent = b + 34;
    let bm = vt_build_ms;
    let sm = vt_sel_ms;
    vt_extra_n = 0;
    vt_build_ms = vg_sb_bms;
    vt_sel_ms = vg_sb_bms / 3;
    pr_sb_np = np;
    pr_sb_mask = 1 << vd_me;
    pr_sb_cap = vg_sb_bcap();
    let t0 = sk_now_ms();
    let v = pr_subblock(parent, load64(b + 10), load64(b + 26));
    let dt = sk_now_ms() - t0;
    pr_sb_np = 0;
    pr_sb_cap = 0;
    vt_build_ms = bm;
    vt_sel_ms = sm;
    if v != 1 {
        pr_nsel = 0;
        return 0;
    }
    vg_n_sb_bms = vg_n_sb_bms + dt;
    let k = pr_nsel;
    if k >= 256 {
        let x = dt * 1000000 / k;
        if x > 0 {
            vg_sb_xns = (vg_sb_xns * 3 + x) / 4;
        }
    }
    return vg_sb_write(b, o, k);
}

// The executed selection (pr_sel, records by the same index) written as
// the sub-block for request b into o: its length.
fn vg_sb_write(b: u64, o: u64, k: u64) -> u64 {
    let parent = b + 34;
    store8(o, VG_SB_BLK);
    store8(o + 1, 1);
    store64(o + 2, load64(b + 2));
    store64(o + 10, load64(b + 10));
    mem_copy(o + 18, parent, 32);
    store64(o + 50, vd_me);
    store64(o + 66, 0);
    let q = o + VG_SB_HDR;
    let end = o + VG_SB_CAP;
    let i = 0;
    while i < k fuel PR_MAXTX {
        let s = pr_sel[i];
        // always with its bytes: the leader may never have had it (its
        // sender is in our partition, so the RPC that took it need not be
        // the leader's), and one it lacks it leaves out of the union, with
        // every later nonce of that sender
        let bl = mp_len[s];
        let rl = imp_sb_rln[i];
        let need = VG_SB_TREC + ((bl + 7) & 18446744073709551608) + ((rl + 7) & 18446744073709551608);
        if q + need > end {
            break;
        }
        mem_copy(q, mp_h + s * 32, 32);
        store64(q + 32, bl);
        store64(q + 40, rl);
        q = q + VG_SB_TREC;
        if bl > 0 {
            mem_copy(q, mp_raw[s], bl);
            q = q + ((bl + 7) & 18446744073709551608);
        }
        if rl > 0 {
            mem_copy(q, imp_sb_rbuf + imp_sb_rof[i] - 1, rl);
            q = q + ((rl + 7) & 18446744073709551608);
        }
        i = i + 1;
    }
    store64(o + 58, i);
    pr_nsel = 0;
    vg_n_sb_btx = vg_n_sb_btx + i;
    return q - o;
}

// Builds and sends our partition's sub-block for the waiting request once
// its parent is here.
fn vg_sb_try() -> u64 {
    if vg_sb_rqhave == 0 {
        return 0;
    }
    let b = vg_sb_rq;
    let np = load64(b + 126);
    if load64(b + 118) != 0 || vg_sb_rqn < 134 || np < 2 || np > VG_SB_NMAX || np != vd_n || vd_me >= np {
        vg_sb_rqhave = 0;
        return 0;
    }
    if vg_sb_pms(b + 34) == U64_ALL {
        if sk_now_ms() > vg_sb_rqt + VG_ST_WAIT_MS {
            vg_sb_rqhave = 0;
            vg_n_sb_late = vg_n_sb_late + 1;
        }
        return 0;
    }
    vg_sb_rqhave = 0;
    let li = vg_sb_from;
    if li >= np_n || li == np_me {
        return 0;
    }
    // the leader's header fields, ours restored after
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    let fr = vt_fee_recipient;
    vt_fee_recipient = b + 98;
    mem_copy(vg_sb_led, b + 66, 32);
    vt_ctx_epoch = load64(b + 2);
    vt_ctx_pview = load64(b + 18);
    mem_copy(vt_ctx_leader, vg_sb_led, 32);
    vt_ctx_on = 0;
    let n = vg_sb_build(vg_sb_tx);
    vt_fee_recipient = fr;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    if n == 0 {
        return 0;
    }
    vg_n_sb_built = vg_n_sb_built + 1;
    vg_gb_flush();
    np_send(li, 6, 0, vg_sb_tx, n);
    return 1;
}

// A sub-block's layout checked: 1 when every transaction's lengths stay
// inside its n bytes.
fn vg_sb_ok(p: u64, n: u64) -> u64 {
    let k = load64(p + 58);
    if k > PR_MAXTX {
        return 0;
    }
    let q = VG_SB_HDR;
    let i = 0;
    while i < k fuel PR_MAXTX {
        if q + VG_SB_TREC > n {
            return 0;
        }
        let bl = load64(p + q + 32);
        let rl = load64(p + q + 40);
        if bl > MP_MAXTX || rl > VG_SB_CAP {
            return 0;
        }
        q = q + VG_SB_TREC + ((bl + 7) & 18446744073709551608) + ((rl + 7) & 18446744073709551608);
        if q > n {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn vg_sb_blk_in(p: u64, n: u64) -> u64 {
    if vg_sb_cfg() == 1 && vg_mp_on == 1 {
        return vg_mp_lane_in(p, n);
    }
    if vg_sb_cfg() == 0 || n < VG_SB_HDR || n > VG_SB_CAP || vg_sb_v == 0 {
        return 0;
    }
    if load64(p + 10) + 1 != vg_sb_v || mem_eq(p + 18, bufaddr(vg_sb_par), 32) == 0 {
        return 0;
    }
    let part = load64(p + 50);
    if part >= vg_sb_np || part == vd_me || vg_sb_len[part] != 0 || vg_sb_ok(p, n) == 0 {
        return 0;
    }
    mem_copy(vg_sb_buf + part * VG_SB_CAP, p, n);
    vg_sb_len[part] = n;
    vg_sb_got = vg_sb_got + 1;
    vg_n_sb_in = vg_n_sb_in + 1;
    return 0;
}

// The leader's round: 0 while it waits for the sub-blocks (the request
// sent and its own sub-block built on the first call), 1 to seal the
// union, 2 to build as usual.
fn vg_sb_lead(parent: u64, view: u64, ts: u64) -> u64 {
    if vg_sb_v != view + 1 || mem_eq(bufaddr(vg_sb_par), parent, 32) == 0 {
        let pms = vg_sb_pms(parent);
        if pms == U64_ALL {
            return 2;
        }
        vg_sb_v = view + 1;
        mem_copy(bufaddr(vg_sb_par), parent, 32);
        vg_sb_t0 = sk_now_ms();
        vg_sb_np = vd_n;
        vg_sb_got = 0;
        let i = 0;
        while i < VG_SB_NMAX fuel VG_SB_NMAX {
            vg_sb_len[i] = 0;
            i = i + 1;
        }
        vg_sb_ts = ts;
        if vg_sb_ts <= pms {
            vg_sb_ts = pms + 1;
        }
        vg_sb_req_send(view, parent, vg_sb_ts, vg_sb_np);
        vg_n_sb_req = vg_n_sb_req + 1;
        // our own, from the request we sent (still in vg_sb_tx)
        let b = vg_sb_rq;
        mem_copy(b, vg_sb_tx, 134);
        vg_sb_rqhave = 0;
        vg_sb_len[vd_me] = vg_sb_build(vg_sb_buf + vd_me * VG_SB_CAP);
        return 0;
    }
    let q = 0;
    let due = 0;
    while q < vg_sb_np fuel VG_SB_NMAX {
        if q != vd_me && vg_sb_len[q] == 0 && vg_sb_miss[q] < VG_SB_MISS {
            due = due + 1;
        }
        q = q + 1;
    }
    if due == 0 {
        return 1;
    }
    if sk_now_ms() >= vg_sb_t0 + vg_sb_ms {
        vg_n_sb_wait = vg_n_sb_wait + 1;
        return 1;
    }
    return 0;
}

// The young transactions sub-block q carries that our pool lacks, added.
fn vg_sb_add(q: u64) -> u64 {
    let b = vg_sb_buf + q * VG_SB_CAP;
    let k = load64(b + 58);
    let h = b + VG_SB_HDR;
    let i = 0;
    while i < k fuel PR_MAXTX {
        let bl = load64(h + 32);
        let rl = load64(h + 40);
        if bl > 0 && mp_find(h) == MP_NONE {
            mp_add(h + VG_SB_TREC, bl);
        }
        h = h + VG_SB_TREC + ((bl + 7) & 18446744073709551608) + ((rl + 7) & 18446744073709551608);
        i = i + 1;
    }
    return 0;
}

// Sub-block q's transactions appended to pr_sel with their records (the
// ones our pool holds, not in the union yet, of partition q when we know
// their sender).
fn vg_sb_append(q: u64) -> u64 {
    let b = vg_sb_buf + q * VG_SB_CAP;
    let k = load64(b + 58);
    let h = b + VG_SB_HDR;
    let m0 = pr_nsel;
    let i = 0;
    while i < k fuel PR_MAXTX {
        let bl = load64(h + 32);
        let rl = load64(h + 40);
        let s = mp_find(h);
        if s != MP_NONE && vg_sb_mark[s] != vg_sb_v && (pr_hs[s] != 1 || pr_sb_of(pr_from + s * 32, vg_sb_np) == q) {
            let rk = 0;
            if rl > 0 {
                rk = h + VG_SB_TREC + ((bl + 7) & 18446744073709551608);
            }
            if pr_sb_take(s, rk) == 0 {
                break;
            }
            vg_sb_mark[s] = vg_sb_v;
        }
        h = h + VG_SB_TREC + ((bl + 7) & 18446744073709551608) + ((rl + 7) & 18446744073709551608);
        i = i + 1;
    }
    if q != vd_me {
        vg_n_sb_used = vg_n_sb_used + pr_nsel - m0;
    }
    return 0;
}

var vg_sb_own: [u64; PR_MAXTX];

// The transactions partition q's sub-block carries (0: none came).
fn vg_sb_count(q: u64) -> u64 {
    if vg_sb_len[q] == 0 {
        return 0;
    }
    return load64(vg_sb_buf + q * VG_SB_CAP + 58);
}

// Seals the union of our round's sub-blocks: 1 with the digest at out.
fn vg_sb_seal(parent: u64, view: u64, out: u64) -> u64 {
    let np = vg_sb_np;
    if np == 0 || np > VG_SB_NMAX {
        return 0;
    }
    let q = 0;
    while q < np fuel VG_SB_NMAX {
        if vg_sb_len[q] != 0 {
            vg_sb_miss[q] = 0;
            if q != vd_me {
                vg_sb_add(q);
            }
        } else if q != vd_me && vg_sb_miss[q] < 1000 {
            vg_sb_miss[q] = vg_sb_miss[q] + 1;
        }
        q = q + 1;
    }
    if vg_st_on == 1 && vg_mp_on == 0 {
        vt_build_ms = vg_st_ms;
        vt_stream = 1;
    }
    // Selected here: the partitions no sub-block covers, and those whose
    // sub-block came short of a builder's cap. A pool past TL_GOSSIP_DEEP
    // stops gossiping its own clients' transactions and, holding, drops
    // peers' copies (node/val_rpc.tl vr_backlog): it then holds the
    // senders of every partition sent to it, the partition's builder
    // does not, and only a leader takes them, as main's does. Ours go
    // after the sub-blocks, those a sub-block took once (vg_sb_mark).
    pr_sb_np = np;
    pr_sb_mask = 0;
    let bc = vg_sb_bcap();
    let nm = 0;
    q = 0;
    while q < np fuel VG_SB_NMAX {
        if vg_mp_on == 0 && (vg_sb_len[q] == 0 || bc == 0 || vg_sb_count(q) < bc) {
            pr_sb_mask = pr_sb_mask | (1 << q);
            nm = nm + 1;
        }
        q = q + 1;
    }
    pr_sb_cap = bc * nm;
    if nm == 0 {
        pr_sb_cap = 1;
    }
    let ok = pr_begin(parent, view, vg_sb_ts);
    pr_sb_np = 0;
    pr_sb_cap = 0;
    if ok != 1 {
        vt_stream = 0;
        return 0;
    }
    let own = 0;
    if nm > 0 {
        own = pr_nsel;
        vg_n_sb_osel = vg_n_sb_osel + own;
    }
    let i = 0;
    while i < own fuel PR_MAXTX {
        vg_sb_own[i] = pr_sel[i];
        i = i + 1;
    }
    pr_sb_ustart();
    let j = 0;
    while j < np fuel VG_SB_NMAX {
        q = (view + j) % np;
        if vg_sb_len[q] != 0 {
            vg_sb_append(q);
        }
        j = j + 1;
    }
    i = 0;
    while i < own fuel PR_MAXTX {
        let s = vg_sb_own[i];
        if s < MP_N && vg_sb_mark[s] != vg_sb_v {
            if pr_sb_take(s, 0) == 0 {
                break;
            }
            vg_sb_mark[s] = vg_sb_v;
            vg_n_sb_otake = vg_n_sb_otake + 1;
        }
        i = i + 1;
    }
    imp_sb_n = pr_nsel;
    vg_n_sb_union = vg_n_sb_union + pr_nsel;
    if vg_st_on == 1 && vg_mp_on == 0 {
        vg_st_send(view);
    }
    pr_sb_union = 1;
    let r = pr_end(parent, view, out);
    pr_sb_union = 0;
    imp_sb_n = 0;
    vt_stream = 0;
    return r;
}

// Multi-proposer lanes (TL_MP=<ms>, tl-only; docs/ARCHITECTURE.md
// "Multi-proposer lanes"). Every validator builds its own partition's
// lane (the senders whose address's last 8 bytes mod vd_n is its index,
// as a sub-block: selected, executed in build mode and recorded) on the
// newest block it verified or proposed, and sends it to every peer; no
// leader asks for it. Once it holds all vd_n lanes of a round (or
// TL_MP ms passed: a missing lane is empty), it seals the union itself
// (vg_sb_seal: the lanes in the view's rotation, replayed from their
// records, no deadline, no transactions of its own) with the header every
// validator derives alike: the lanes' f+1-th smallest timestamp (each
// lane carries its builder's clock), zero beneficiary, no extra data, and
// the consensus context of the view's leader (sx_leader). The leader proposes that digest without building
// (vg_mp_prop), and every validator whose union matched finds it already
// verified (VT_VALID): the leader's round trip and its serial seal are
// gone. A validator whose union differs (a lane it missed, a pool that
// refused a transaction) verifies the leader's block as any other: the
// lanes are an optimization under Simplex, never a source of agreement.
const VG_MP_H = 4;               // sealed unions node_propose can take
var vg_mp_on: u64;
var vg_mp_gen: u64;              // the round's union marks (vg_sb_v)
var vg_mp_act: u64;              // 1: a round is open
var vg_mp_cv: u64;               // its view (the union's)
var vg_mp_ep: u64;               // its epoch
var vg_mp_sealed: u64;           // 1: its union sealed or given up
var vg_mp_kpend: u64;            // a round to open at the next idle step
var vg_mp_kpar: [u8; 32];
var vg_mp_kcv: u64;
var vg_mp_kep: u64;
var vg_mp_pb: u64;               // VG_SB_NMAX * VG_SB_CAP: lanes ahead of their round
var vg_mp_pl: [u64; VG_SB_NMAX];
var vg_mp_fee: [u8; 32];         // the unions' beneficiary: zero
var vg_mp_hd: [u8; 128];         // VG_MP_H sealed digests,
var vg_mp_hp: [u8; 128];         // their parents,
var vg_mp_hv: [u64; VG_MP_H];    // views,
var vg_mp_he: [u64; VG_MP_H];    // epochs
var vg_mp_hn: [u64; VG_MP_H];    // and transactions
var vg_mp_hs: [u64; VG_MP_H];    // 1: the leader builds instead (lanes missing)
var vg_mp_rv: u64;               // the last round vg_mp_start refused: view
var vg_mp_rp: [u8; 32];          // and parent
var vg_mp_hi: u64;
var vg_mp_sv: u64;               // the last view vg_mp_seen counted
var vg_mp_pms: u64;              // the open round's parent's timestamp (ms)
var vg_mp_vv: u64;               // the newest view we verified or proposed
var vg_n_mp_spec: u64;           // rounds opened on our own union, before its vote
var vg_mp_ts: [u64; VG_SB_NMAX]; // its lanes' timestamps, sorted at the seal
var vg_mp_dig: [u8; 32];
var vg_mp_k1: [u8; 8] = "TL_MP=";
var vg_n_mp_round: u64;          // rounds opened (our lane built and sent)
var vg_n_mp_ltx: u64;            // our lanes' transactions
var vg_n_mp_lms: u64;            // their build time (ms)
var vg_n_mp_in: u64;             // peers' lanes taken into an open round
var vg_n_mp_early: u64;          // of them, ones that came before the round
var vg_n_mp_seal: u64;           // unions sealed
var vg_n_mp_stx: u64;            // their transactions
var vg_n_mp_sms: u64;            // their seal time (ms)
var vg_n_mp_wait: u64;           // sealed at TL_MP's end, short of a lane
var vg_n_mp_hit: u64;            // blocks to verify that were our union
var vg_n_mp_miss: u64;           // ones of a view we sealed, another digest
var vg_n_mp_prop: u64;           // proposals of our sealed union
var vg_n_mp_fall: u64;           // proposals built the usual way instead
var vg_m_mpl: [u8; 104] = " mp round/ltx/lms/in/early/seal/stx/sms/wait/hit/miss/prop/fall/spec/sl/slost/oms ";

// The round of view cv on par (a block we verified or proposed), opened at
// the next idle step: a later view replaces a pending or open round, and
// so does another parent for the same view (a leader's block that was not
// our union).
fn vg_mp_kick(par: u64, cv: u64, ep: u64) -> u64 {
    if vg_mp_on == 0 {
        return 0;
    }
    if cv > vg_mp_vv + 1 && cv <= vg_mp_vv + 1000000 {
        vg_mp_vv = cv - 1;
    }
    if vg_mp_act == 1 && (cv < vg_mp_cv || (cv == vg_mp_cv && mem_eq(par, bufaddr(vg_sb_par), 32) == 1)) {
        return 0;
    }
    if vg_mp_kpend == 1 && cv < vg_mp_kcv {
        return 0;
    }
    mem_copy(bufaddr(vg_mp_kpar), par, 32);
    vg_mp_kcv = cv;
    vg_mp_kep = ep;
    vg_mp_kpend = 1;
    return 1;
}

// Opens the pending round: the request every validator derives alike,
// the lanes that came ahead of it, and our own lane built and sent.
fn vg_mp_start() -> u64 {
    let sp = vg_ml_poll(bufaddr(vg_mp_kpar), vg_mp_kcv);
    if sp == 1 {
        return 0;                    // its lane is still building: the next idle step looks again
    }
    vg_mp_kpend = 0;
    let par = bufaddr(vg_mp_kpar);
    let cv = vg_mp_kcv;
    let pms = vg_sb_pms(par);
    vg_mp_rv = cv;
    mem_copy(bufaddr(vg_mp_rp), par, 32);
    if pms == U64_ALL || cv == 0 || vd_n < 2 || vd_n > VG_SB_NMAX || vd_me >= vd_n || pr_ready == 0 || mp_fd == 0 {
        return 0;
    }
    if ep_len != 0 {
        // not near an epoch's boundary (outcome, dealer logs, re-proposal)
        let ph = vg_height(par);
        if ph == U64_ALL || ph + 2 >= ep_last(vg_mp_kep) || vg_can_log(vg_mp_kep, ph + 1) == 1 {
            vg_mp_act = 0;
            return 0;
        }
    }
    vg_mp_rv = 0;
    vg_mp_gen = vg_mp_gen + 1;
    vg_sb_v = vg_mp_gen;
    vg_mp_act = 1;
    vg_mp_sealed = 0;
    vg_mp_cv = cv;
    vg_mp_ep = vg_mp_kep;
    mem_copy(bufaddr(vg_sb_par), par, 32);
    vg_sb_np = vd_n;
    vg_sb_got = 0;
    vg_mp_pms = pms;
    vg_sb_t0 = sk_now_ms();
    // our lane's timestamp: our clock (the union takes the lanes' f+1-th
    // smallest, vg_mp_tick)
    vg_sb_ts = vg_sb_t0;
    if sp == 2 {
        vg_sb_ts = load64(vg_ml + 24);
        if vg_sb_ts <= pms {
            sp = 0;
            vg_n_mp_slost = vg_n_mp_slost + 1;
        }
    }
    if vg_sb_ts <= pms {
        vg_sb_ts = pms + 1;
    }
    let b = vg_sb_rq;
    store8(b, VG_SB_REQ);
    store8(b + 1, 1);
    store64(b + 2, vg_mp_ep);
    store64(b + 10, cv);
    store64(b + 18, cv - 1);
    store64(b + 26, vg_sb_ts);
    mem_copy(b + 34, par, 32);
    mem_copy(b + 66, bufaddr(vg_mp_fee), 32);
    mem_copy(b + 98, bufaddr(vg_mp_fee), 20);
    store64(b + 118, 0);
    store64(b + 126, vd_n);
    vg_sb_rqn = 134;
    vg_sb_rqhave = 0;
    let q = 0;
    while q < VG_SB_NMAX fuel VG_SB_NMAX {
        vg_sb_len[q] = 0;
        let pn = vg_mp_pl[q];
        if pn != 0 {
            let pb = vg_mp_pb + q * VG_SB_CAP;
            if q != vd_me && q < vd_n && load64(pb + 10) == cv && mem_eq(pb + 18, par, 32) == 1 {
                mem_copy(vg_sb_buf + q * VG_SB_CAP, pb, pn);
                vg_sb_len[q] = pn;
                vg_sb_got = vg_sb_got + 1;
                vg_n_mp_in = vg_n_mp_in + 1;
                vg_n_mp_early = vg_n_mp_early + 1;
                vg_mp_pl[q] = 0;
            } else if load64(pb + 10) <= cv {
                vg_mp_pl[q] = 0;
            }
        }
        q = q + 1;
    }
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    let fr = vt_fee_recipient;
    vt_fee_recipient = b + 98;
    vt_ctx_epoch = vg_mp_ep;
    vt_ctx_pview = cv - 1;
    vt_ctx_on = 0;
    let o = vg_sb_buf + vd_me * VG_SB_CAP;
    let t0 = sk_now_ms();
    let n = 0;
    if sp == 2 {
        // the lane the sealer child built on our own lane's state
        // (vg_ml_child): the union's digest is its parent
        n = load64(vg_ml + 16);
        mem_copy(o, vg_ml + VG_ML_HDR, n);
        mem_copy(o + 18, par, 32);
        t0 = t0 - load64(vg_ml + 32);
        vg_n_mp_oms = vg_n_mp_oms + load64(vg_ml + 48);
        vg_n_mp_sl = vg_n_mp_sl + 1;
        vg_ml_reap();
    } else {
        vg_ml_reap();
        n = vg_sb_build(o);
        if n == 0 {
            pr_nsel = 0;
            n = vg_sb_write(b, o, 0);
        }
    }
    vt_fee_recipient = fr;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    store64(o + 66, vg_sb_ts);
    vg_sb_len[vd_me] = n;
    vg_n_mp_lms = vg_n_mp_lms + sk_now_ms() - t0;
    vg_n_mp_ltx = vg_n_mp_ltx + load64(o + 58);
    vg_n_mp_round = vg_n_mp_round + 1;
    vg_gb_flush();
    np_bcast(6, 0, o, n);
    return 1;
}

// A peer's lane: into the open round, or kept for a round ahead of it.
fn vg_mp_lane_in(p: u64, n: u64) -> u64 {
    if n < VG_SB_HDR || n > VG_SB_CAP || vg_sb_ok(p, n) == 0 {
        return 0;
    }
    let part = load64(p + 50);
    if part >= VG_SB_NMAX || part == vd_me {
        return 0;
    }
    let cv = load64(p + 10);
    if vg_mp_act == 1 && vg_mp_sealed == 0 && cv == vg_mp_cv && part < vg_sb_np && mem_eq(p + 18, bufaddr(vg_sb_par), 32) == 1 {
        if vg_sb_len[part] == 0 {
            mem_copy(vg_sb_buf + part * VG_SB_CAP, p, n);
            vg_sb_len[part] = n;
            vg_sb_got = vg_sb_got + 1;
            vg_n_mp_in = vg_n_mp_in + 1;
        }
        return 0;
    }
    if vg_mp_act == 0 || cv >= vg_mp_cv {
        mem_copy(vg_mp_pb + part * VG_SB_CAP, p, n);
        vg_mp_pl[part] = n;
    }
    return 0;
}

// The idle step: open a pending round, or seal the open one's union once
// every lane is in (or TL_MP ms passed) and its view's leader is known.
fn vg_mp_tick() -> u64 {
    if vg_sb_cfgd == 0 {
        vg_sb_cfg();
    }
    if vg_mp_on == 0 {
        return 0;
    }
    if vg_mp_kpend == 1 {
        return vg_mp_start();
    }
    if vg_mp_act == 0 || vg_mp_sealed == 1 {
        return 0;
    }
    let have = 0;
    let q = 0;
    while q < vg_sb_np fuel VG_SB_NMAX {
        if vg_sb_len[q] != 0 {
            have = have + 1;
        }
        q = q + 1;
    }
    let now = sk_now_ms();
    if have < vg_sb_np && now < vg_sb_t0 + vg_sb_ms {
        return 0;
    }
    let l = sx_leader(vg_mp_cv);
    if l == SX_NOLEADER || l >= SX_NMAX {
        if now > vg_sb_t0 + 4 * vg_sb_ms {
            vg_mp_sealed = 1;
        }
        return 0;
    }
    // the union's timestamp: the f+1-th smallest of the lanes' (at most f
    // faulty lanes can't move it past every honest clock), after the parent's
    let nt = 0;
    q = 0;
    while q < vg_sb_np fuel VG_SB_NMAX {
        if vg_sb_len[q] != 0 {
            let t = load64(vg_sb_buf + q * VG_SB_CAP + 66);
            let j = nt;
            while j > 0 && vg_mp_ts[j - 1] > t fuel VG_SB_NMAX {
                vg_mp_ts[j] = vg_mp_ts[j - 1];
                j = j - 1;
            }
            vg_mp_ts[j] = t;
            nt = nt + 1;
        }
        q = q + 1;
    }
    let fq = (vg_sb_np - 1) / 3;
    if fq >= nt {
        fq = nt - 1;
    }
    vg_sb_ts = vg_mp_ts[fq];
    if vg_sb_ts <= vg_mp_pms {
        vg_sb_ts = vg_mp_pms + 1;
    }
    // a missing lane is empty; the leader builds a full block instead
    // (every partition) when fewer than 2f+1 lanes came, or on every 4th
    // view, so an absent validator's partition still lands
    let short = 0;
    if have < vg_sb_np {
        vg_n_mp_wait = vg_n_mp_wait + 1;
        if have < vg_sb_np - fq || vg_mp_cv % 4 == 0 {
            short = 1;
        }
    }
    vg_mp_sealed = 1;
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    let fr = vt_fee_recipient;
    let bm = vt_build_ms;
    vt_fee_recipient = bufaddr(vg_mp_fee);
    vt_ctx_epoch = vg_mp_ep;
    vt_ctx_pview = vg_mp_cv - 1;
    sx_participant_pk(l, vt_ctx_leader);
    vt_extra_n = 0;
    vt_build_ms = 0;
    vt_ctx_on = 0;
    if short == 0 && vg_mp_cv <= vg_mp_vv + 1 {
        vg_ml_fork();
    }
    let t0 = sk_now_ms();
    let r = vg_sb_seal(bufaddr(vg_sb_par), vg_mp_cv, bufaddr(vg_mp_dig));
    if r == 1 && vg_ml_pid != 0 {
        mem_copy(bufaddr(vg_ml_dig), bufaddr(vg_mp_dig), 32);
    }
    let k = pr_nsel;
    vt_fee_recipient = fr;
    vt_build_ms = bm;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    if r != 1 {
        return 0;
    }
    let h = vg_mp_hi % VG_MP_H;
    vg_mp_hi = vg_mp_hi + 1;
    mem_copy(bufaddr(vg_mp_hd) + 32 * h, bufaddr(vg_mp_dig), 32);
    mem_copy(bufaddr(vg_mp_hp) + 32 * h, bufaddr(vg_sb_par), 32);
    vg_mp_hv[h] = vg_mp_cv;
    vg_mp_he[h] = vg_mp_ep;
    vg_mp_hn[h] = k;
    vg_mp_hs[h] = short;
    // the next round on this union at once: its lanes are built while the
    // union's view is voted on (at most two views past the newest block
    // we verified or proposed; a leader's other block replaces the round)
    if short == 0 && vg_mp_cv <= vg_mp_vv + 1 {
        let vv = vg_mp_vv;
        vg_mp_kick(bufaddr(vg_mp_dig), vg_mp_cv + 1, vg_mp_ep);
        vg_mp_vv = vv;
        vg_n_mp_spec = vg_n_mp_spec + 1;
    }
    vg_n_mp_seal = vg_n_mp_seal + 1;
    vg_n_mp_stx = vg_n_mp_stx + k;
    vg_n_mp_sms = vg_n_mp_sms + sk_now_ms() - t0;
    return 1;
}

// The next lane beside the seal (TL_MP_SPEC, default 1 under TL_MP): the
// round's lane for view v + 1 builds on the union of view v, so it waited
// for that union's seal (a replay of every lane) on the validator's one
// thread. At the seal, vg_ml_fork forks a child that seals the union of our
// own lane alone (its records replayed: a quarter of the seal's work under
// four validators) and builds our next lane on that state, while the
// validator seals the full union and keeps voting; the next round takes
// the child's lane (its parent field set to the union's digest) instead of
// building. Our lane's senders are our partition's alone, so the other
// lanes' writes it missed are those a union replays across lanes anyway:
// a record whose reads they changed is refused and its transaction runs
// (imp_sb_commit), and a transaction the union refused leaves the next
// lane's later nonces to fail there, so the union stays what every
// validator derives from the lanes. The child uses the warm workers
// (vpx_wm_busy holds the verifier's hand-offs meanwhile). Mapping: 0
// generation, 8 state (1 building, 2 done, 3 failed), 16 lane bytes, 24
// its timestamp, 32 its build ms, 40 its view, 48 the own union's ms, 56
// its transactions, 64 the own union's digest; the lane at VG_ML_HDR.
const VG_ML_HDR = 4096;
var vg_ml_on: u64;
var vg_ml_k: [u8; 16] = "TL_MP_SPEC=";
var vg_ml: u64;                  // the shared mapping, 0 none
var vg_ml_pid: u64;
var vg_ml_gen: u64;
var vg_ml_cv: u64;               // the child's lane's view
var vg_ml_t0: u64;
var vg_ml_dig: [u8; 32];         // the union its lane goes on, once sealed
var vg_n_mp_sl: u64;             // lanes the child built that a round took
var vg_n_mp_slost: u64;          // children reaped without their lane taken
var vg_n_mp_oms: u64;            // the children's own-union ms

fn vg_ml_reap() -> u64 {
    vpx_wm_oth = 0;
    if vg_ml_pid != 0 {
        imp_wm_done1();
        syscall6(62, vg_ml_pid, 9, 0, 0, 0, 0);
        syscall6(61, vg_ml_pid, 0, 0, 0, 0, 0);
        vg_ml_pid = 0;
    }
    return 0;
}

// The child of the round being sealed (the glue set its consensus
// context and vg_sb_ts, the union's timestamp): our own lane's union, then
// our next lane on it.
fn vg_ml_child() -> u64 {
    if imp_wm_box != 0 && imp_px_pool == 1 {
        imp_px_pub = 0;
    } else {
        imp_px_own();
    }
    ovl_mirror(0, 0, 0, 0, 0);
    rcw_ro = 1;
    let h = vg_ml;
    let st = 3;
    let q = 0;
    while q < VG_SB_NMAX fuel VG_SB_NMAX {
        if q != vd_me {
            vg_sb_len[q] = 0;
        }
        q = q + 1;
    }
    let uts = vg_sb_ts;
    let d = h + 64;
    let t0 = sk_now_ms();
    let r = vg_sb_seal(bufaddr(vg_sb_par), vg_mp_cv, d);
    store64(h + 48, sk_now_ms() - t0);
    if r == 1 {
        let cv = vg_mp_cv + 1;
        let ts = sk_now_ms();
        if ts <= uts {
            ts = uts + 1;
        }
        let b = vg_sb_rq;
        store8(b, VG_SB_REQ);
        store8(b + 1, 1);
        store64(b + 2, vg_mp_ep);
        store64(b + 10, cv);
        store64(b + 18, cv - 1);
        store64(b + 26, ts);
        mem_copy(b + 34, d, 32);
        mem_copy(b + 66, bufaddr(vg_mp_fee), 32);
        mem_copy(b + 98, bufaddr(vg_mp_fee), 20);
        store64(b + 118, 0);
        store64(b + 126, vd_n);
        vt_fee_recipient = b + 98;
        vt_ctx_epoch = vg_mp_ep;
        vt_ctx_pview = cv - 1;
        vt_ctx_on = 0;
        let o = h + VG_ML_HDR;
        let t1 = sk_now_ms();
        let n = vg_sb_build(o);
        if n == 0 {
            pr_nsel = 0;
            n = vg_sb_write(b, o, 0);
        }
        store64(o + 66, ts);
        store64(h + 16, n);
        store64(h + 24, ts);
        store64(h + 32, sk_now_ms() - t1);
        store64(h + 56, load64(o + 58));
        st = 2;
    }
    store64(h + 8, st);
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Starts the child for the round being sealed: 1 started.
fn vg_ml_fork() -> u64 {
    vg_ml_reap();
    if vg_ml_on == 0 || ovl_on() == 0 || vt_self_check != 0 {
        return 0;
    }
    if vg_ml == 0 {
        let m = syscall6(9, 0, VG_ML_HDR + VG_SB_CAP, 3, 0x21, 18446744073709551615, 0);
        if m > 18446744073709547520 {
            return 0;
        }
        vg_ml = m;
    }
    let h = vg_ml;
    vg_ml_gen = vg_ml_gen + 1;
    store64(h, vg_ml_gen);
    store64(h + 8, 1);
    store64(h + 40, vg_mp_cv + 1);
    vg_ml_cv = vg_mp_cv + 1;
    store64(bufaddr(vg_ml_dig), 0);
    store64(bufaddr(vg_ml_dig) + 8, 0);
    store64(bufaddr(vg_ml_dig) + 16, 0);
    store64(bufaddr(vg_ml_dig) + 24, 0);
    vg_ml_t0 = sk_now_ms();
    let pp = syscall6(39, 0, 0, 0, 0, 0, 0);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        imp_pdeath(pp);
        vg_ml_child();
    }
    if pid > 18446744073709547520 {
        return 0;
    }
    if imp_wm_box != 0 {
        imp_px_pub = 0;
        vpx_wm_oth = h + 8;          // the verifier holds its hand-offs while the child builds
    }
    vg_ml_pid = pid;
    return 1;
}

// The child's lane for a round opening on par at view cv: 2 ready, 1
// still building (within twice the lane's budget past its start), else 0
// (none, another round's, failed or late: reaped).
fn vg_ml_poll(par: u64, cv: u64) -> u64 {
    if vg_ml_pid == 0 {
        return 0;
    }
    let st = load64(vg_ml + 8);
    if load64(vg_ml) == vg_ml_gen && cv == vg_ml_cv && mem_eq(par, bufaddr(vg_ml_dig), 32) == 1 {
        if st == 2 {
            return 2;
        }
        if st == 1 && sk_now_ms() < vg_ml_t0 + 2 * vg_sb_ms + 100 {
            return 1;
        }
    }
    vg_ml_reap();
    vg_n_mp_slost = vg_n_mp_slost + 1;
    return 0;
}

// node_propose under TL_MP: 1 our sealed union for (parent, view) at out,
// 0 not yet (the voter asks again), 2 build the usual way.
fn vg_mp_prop(parent: u64, view: u64, out: u64) -> u64 {
    if view != sx_hook_parent_view + 1 {
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    let k = 0;
    while k < VG_MP_H fuel VG_MP_H {
        if vg_mp_hv[k] == view && vg_mp_he[k] == sx_hook_epoch && mem_eq(bufaddr(vg_mp_hp) + 32 * k, parent, 32) == 1 {
            let d = bufaddr(vg_mp_hd) + 32 * k;
            let s = vt_find(d);
            if vg_mp_hs[k] == 1 {
                // lanes missing: a full block of our own, every partition
                vg_n_mp_fall = vg_n_mp_fall + 1;
                return 2;
            }
            if s != VT_NONE && vt_st[s] == VT_VALID {
                mem_copy(out, d, 32);
                pr_nsel = vg_mp_hn[k];
                pr_ms = 0;
                pr_ms_sel = 0;
                pr_ms_exec = 0;
                pr_selcap = 0;
                pr_pre = 3;
                vg_n_mp_prop = vg_n_mp_prop + 1;
                return 1;
            }
        }
        k = k + 1;
    }
    if vg_mp_act == 1 && vg_mp_cv == view && mem_eq(parent, bufaddr(vg_sb_par), 32) == 1 {
        if vg_mp_sealed == 0 && sk_now_ms() < vg_sb_t0 + 4 * vg_sb_ms {
            return 0;
        }
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    if vg_mp_kpend == 1 && vg_mp_kcv == view && mem_eq(parent, bufaddr(vg_mp_kpar), 32) == 1 {
        return 0;
    }
    if vg_mp_rv == view && mem_eq(parent, bufaddr(vg_mp_rp), 32) == 1 {
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    if vg_mp_kick(parent, view, sx_hook_epoch) == 1 {
        return 0;
    }
    vg_n_mp_fall = vg_n_mp_fall + 1;
    return 2;
}

// A block to verify of view v: our union (a hit) or not (counted once a view).
fn vg_mp_seen(d32: u64, v: u64) -> u64 {
    if v == vg_mp_sv {
        return 0;
    }
    let k = 0;
    while k < VG_MP_H fuel VG_MP_H {
        if vg_mp_hv[k] == v {
            vg_mp_sv = v;
            if mem_eq(bufaddr(vg_mp_hd) + 32 * k, d32, 32) == 1 {
                vg_n_mp_hit = vg_n_mp_hit + 1;
            } else {
                vg_n_mp_miss = vg_n_mp_miss + 1;
            }
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// --- devp2p (net/dpeers.tl) ---------------------------------------------------------

var vg_dl: [u8; 512];
fn vg_devp2p_line() -> u64 {
    let n = 0;
    while ip < in_len && inb[ip] != '\n' fuel IN_CAP {
        if n < 511 {
            vg_dl[n] = inb[ip];
            n = n + 1;
        }
        ip = ip + 1;
    }
    return dw_config(bufaddr(vg_dl), n);
}

fn node_dw_have(h32: u64) -> u64 {
    if mp_find(h32) != MP_NONE || mp_was_included(h32) == 1 || vg_iq_seen(h32) == 1 {
        return 1;
    }
    return vr_pool_has(h32);
}

fn node_dw_get(h32: u64) -> u64 {
    let s = mp_find(h32);
    if s != MP_NONE {
        dw_gp = mp_raw[s];
        return mp_len[s];
    }
    let n = vr_pool_raw(h32);
    dw_gp = vr_rawp;
    return n;
}

// A devp2p peer turned live (a tempo node that restarted, or reconnected
// after a drop): the mempool's newest VG_DW_POOL entries announced to it
// alone, so it requests what it missed while it was away.
const VG_DW_POOL = 16384;
@total fn node_dw_live(i: u64) -> u64 {
    if mp_on == 0 {
        return 0;
    }
    // a tempolang peer has the pool from channel 6 (dw_skip_tl)
    if i < DW_MAX && dw_skip_tl == 1 && dw_tl[i] == 1 {
        return 0;
    }
    let q = mp_head;
    let t = mp_tail;
    if t > VG_DW_POOL {
        if t - VG_DW_POOL > q {
            q = t - VG_DW_POOL;
        }
    }
    let n = 0;
    while n < MP_N && q < mp_tail fuel MP_N {
        n = n + 1;
        let s = mp_slot(q);
        if mp_st[s] != MP_FREE {
            let rn = mp_len[s];
            dw_ann_add(i, mp_raw_of(s, rn), rn, mp_hash_of(s));
        }
        q = q + 1;
    }
    dw_ann_to(i);
    return 0;
}

// A finalized block from the block store for net/dpeers.tl's eth/68
// replies, by hash (h32) or else by number: its raw RLP at dw_gp, the
// length returned (0: not held).
var vg_dwb: u64;
const VG_DWB = 16777216;
const VG_GEN_MAX = 1048576;
var vg_gen_raw: u64;    // block 0 (the store holds finalized blocks only)
var vg_gen_n: u64;
var vg_gen_h: [u8; 32];
// The VG_DWB-byte block buffer, allocated on first use.
@trusted("vg_dwb is 0 or the VG_DWB-byte block allocated here (its only assignment); nd_alloc halts rather than return 0") @span(return, VG_DWB) fn vg_dwbp() -> u64 {
    if vg_dwb == 0 {
        vg_dwb = nd_alloc(VG_DWB);
    }
    if vg_dwb == 0 { rt_fatal(99); return 0; }
    return vg_dwb;
}

// By hash (h32: a 32-byte hash, read only when not 0) or by number (h32 0).
@total @span(h32, 32) fn node_dw_block(h32: u64, num: u64) -> u64 {
    if vg_gen_n != 0 && ((h32 == 0 && num == 0) || (h32 != 0 && mem_eq(h32, bufaddr(vg_gen_h), 32) == 1)) {
        dw_gp = vg_gen_raw;
        return vg_gen_n;
    }
    let e = U64_ALL;
    if h32 != 0 {
        e = bs_by_dig(h32);
    } else {
        e = bs_by_height(num);
    }
    if e == U64_ALL || BS_HDR + bs_ecl(e) + bs_ebl(e) > VG_DWB {
        return 0;
    }
    if bs_read(e, vg_dwbp(), VG_DWB) != 1 {
        return 0;
    }
    dw_gp = vg_dwb + BS_HDR + bs_cl;
    return bs_bl;
}

// A devp2p peer's transaction: queued for admission as channel 6's are.
fn node_dw_tx(p: u64, n: u64) -> u64 {
    if spv_role == 1 {
        return spv_gin_put(2, p, n);
    }
    return vg_iq_put(p, n, 0);
}

// --- hooks ------------------------------------------------------------------------

fn node_idle(now: u64) -> u64 {
    if vg_inrun == 1 && mp_fd != 0 && now >= vg_idle_t + VG_IDLE_MS {
        vg_idle_t = now;
        mp_poll(now);
        rcw_dispatch();
        if pr_ready == 1 {
            pr_preclassify(now, VG_IDLE_PRE_MS);
        }
    }
    vg_spec_cut();
    if vg_sp_pend == 1 {
        vg_spec_run();
    }
    vg_co_send();
    if dw_on == 1 {
        dw_set_head(vt_tip, vt_tip_num);
        dw_poll(now);
    }
    vg_st_try();
    vg_sb_try();
    vg_mp_tick();
    // the gossip batch going out, once it is VG_GB_MS old
    if vg_gbn > 2 && now >= vg_gbt + VG_GB_MS {
        vg_gb_flush();
    }
    if vg_iq_n > 0 {
        return 2;
    }
    if vg_gbn > 2 && vg_in_hot == 0 {
        return 1;
    }
    return vg_in_hot;
}

// 1 when view v's leader is known (the seed of the view before it, or
// round robin) and is another validator: a speculative build for v is
// wasted work that competes with verification for the cores.
var vg_n_sp_skip: u64;             // speculative builds not started or cut short for that
@total fn vg_other_leads(v: u64) -> u64 {
    let l = sx_leader(v);
    if l == SX_NOLEADER || l >= SX_NMAX || l == sx_me[sx_inst] {
        return 0;
    }
    return 1;
}

// The forked child still building for a view that another validator
// turned out to lead (its seed came after the fork): stop it.
fn vg_spec_cut() -> u64 {
    if pr_fx_pid == 0 || pr_fx == 0 || load64(pr_fx + 8) != 1 {
        return 0;
    }
    if vg_other_leads(load64(pr_fx + 32)) == 0 {
        return 0;
    }
    pr_fx_reap();
    vg_n_sp_skip = vg_n_sp_skip + 1;
    return 1;
}

// A speculative build on the verified block digest of view v, for the
// next idle step (the latest view only: a fetched ancestor's is late).
// Views count from 0 again in each epoch, so a later epoch's view is the
// latest whatever its number (comparing the views alone kept every
// speculative build off from an epoch's boundary until its views passed
// the last epoch's: 120-height epochs on four tl validators at 30k tx/s
// built every proposal inline). With the overlap (vg_co) a different block
// of the same view replaces the one a rebuilt stream forked on.
fn vg_spec_want(digest: u64, v: u64) -> u64 {
    // sub-block rounds build on the leader's request instead
    if vg_spec == 0 || vg_inrun == 0 || mp_fd == 0 || vg_sb_cfg() == 1 {
        return 0;
    }
    if sx_hook_epoch < vg_sp_epoch || (sx_hook_epoch == vg_sp_epoch && vg_sp_any == 1 && (v < vg_sp_pview || (v == vg_sp_pview && (vg_co == 0 || mem_eq(bufaddr(vg_sp_par), digest, 32) == 1)))) {
        return 0;
    }
    vg_sp_any = 1;
    mem_copy(bufaddr(vg_sp_par), digest, 32);
    vg_sp_pview = v;
    vg_sp_view = v + 1;
    vg_sp_epoch = sx_hook_epoch;
    vg_sp_pend = 1;
    return 1;
}

// The pending speculative build: not near an epoch's boundary (its
// outcome, re-proposal and dealer logs go through node_propose).
fn vg_spec_run() -> u64 {
    vg_sp_pend = 0;
    if pr_ready == 0 {
        return 0;
    }
    if vg_other_leads(vg_sp_view) == 1 {
        vg_n_sp_skip = vg_n_sp_skip + 1;
        return 0;
    }
    let par = bufaddr(vg_sp_par);
    if vg_pace_wait(par, sk_now_ms()) > 0 {
        vg_sp_pend = 1;              // not before the cadence's build time
        return 0;
    }
    if ep_len != 0 {
        let ph = vg_height(par);
        if ph == U64_ALL || ph + 2 >= ep_last(vg_sp_epoch) || vg_can_log(vg_sp_epoch, ph + 1) == 1 {
            return 0;
        }
    }
    vt_extra_n = 0;
    vt_ctx_epoch = vg_sp_epoch;
    vt_ctx_pview = vg_sp_pview;
    sx_participant_pk(vd_me, vt_ctx_leader);
    vt_build_ms = vg_build_ms;
    vt_sel_ms = vg_sel_ms;
    let now = sk_now_ms();
    mp_poll(now);
    if vg_spec == 2 {
        vpx_wm_tick();               // TL_WARM_BUILD: the workers the child builds on
        flush();
        if vd_tr != 0 {
            vd_tr_ev('q', vg_sp_view, 0);
        }
        return pr_fork(par, vg_sp_view, now);
    }
    return pr_sp_build(par, vg_sp_view, now);
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    vt_node_block(digest, bytes, len);
    let s = vt_find(digest);
    if s != VT_NONE {
        vg_want_missing(digest, sx_now[0]);
        if vg_arr_d[s] != load64(digest) {
            vg_arr_d[s] = load64(digest);
            vg_arr[s] = sk_now_ms();
        }
        // its workers start on it now (node/vpx.tl), before node_verify
        vpx_hand(s, 1);
    }
    vg_try_fin();
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    // the epoch's boundary block re-proposed in a later view (commonware
    // marshal: no block past an epoch's last height)
    if ep_len != 0 && mem_eq(digest, parent, 32) == 1 {
        let ph = vg_height(digest);
        if ph == U64_ALL {
            vg_ver_pend = vg_ver_pend + 1;
            vg_want_missing(digest, sx_now[0] + vd_fetch);
            return 2;
        }
        if ph == ep_last(sx_hook_epoch) {
            vg_n_repro = vg_n_repro + 1;
            vg_ver_ok = vg_ver_ok + 1;
            vd_ver_ok = vd_ver_ok + 1;
            return 1;
        }
        vg_ver_bad = vg_ver_bad + 1;
        vd_ver_no = vd_ver_no + 1;
        return 0;
    }
    vt_ctx_on = 1;
    vt_ctx_epoch = sx_hook_epoch;
    vt_ctx_view = sx_hook_view;
    vt_ctx_pview = sx_hook_parent_view;
    if sx_participant_pk(sx_hook_leader, vt_ctx_leader) != 1 {
        vg_ver_bad = vg_ver_bad + 1;
        vt_ctx_on = 0;
        return 0;
    }
    if vg_st_rebuilt(digest) == 1 {
        vg_n_st_hit = vg_n_st_hit + 1;
    }
    if vd_tr != 0 {
        vd_tr_ev('v', sx_hook_view, 0);
    }
    vpx_want(digest, 0);
    if vg_mp_on == 1 {
        vg_mp_seen(digest, sx_hook_view);
    }
    let vx0 = vt_vx_n;
    let r = vt_node_verify(parent, digest);
    if vg_vx != 0 && vt_vx_n > vx0 {
        vg_vx_vline(digest, r);
    }
    if vd_tr != 0 {
        vd_tr_ev('w', sx_hook_view, r);
    }
    vt_ctx_on = 0;
    if r == 1 {
        r = vg_check_boundary(parent, digest);
    }
    if r == 1 {
        vg_ver_ok = vg_ver_ok + 1;
        vd_ver_ok = vd_ver_ok + 1;
        vg_spec_want(digest, sx_hook_view);
        vg_mp_kick(digest, sx_hook_view + 1, sx_hook_epoch);
    } else if r == 0 {
        vg_ver_bad = vg_ver_bad + 1;
        vd_ver_no = vd_ver_no + 1;
        put('X');
        put(' ');
        put_num(sx_hook_view);
        put(' ');
        put_num(vt_last_code);
        put(' ');
        vg_hex32(digest);
        put(10);
        flush();
    } else {
        vg_ver_pend = vg_ver_pend + 1;
        vg_want_missing(digest, sx_now[0] + vd_fetch);
    }
    return r;
}

var vg_cpar: [u8; 32];

fn node_certify(digest: u64) -> u64 {
    // a boundary block re-proposed after we committed it
    if vt_have_tip == 1 && mem_eq(digest, vt_tip, 32) == 1 {
        return 1;
    }
    // A notarized block we never verified: our notarize vote came from the
    // journal (we restarted after voting) or its bytes came late. Verify it
    // here with the view's context when its leader is known (the voter set
    // sx_hook_*), else vt_node_certify verifies its execution alone; a
    // block that is missing (or its ancestors) is fetched.
    let s = vt_find(digest);
    if s == VT_NONE {
        vg_want_missing(digest, sx_now[0] + vd_fetch);
        return 2;
    }
    if vt_st[s] == VT_HAVE && sx_hook_leader != SX_NOLEADER {
        mem_copy(bufaddr(vg_cpar), vt_par + s * 32, 32);
        if node_verify(bufaddr(vg_cpar), digest) == 0 {
            return 0;
        }
    }
    let r = vt_node_certify(digest);
    if r == 2 {
        vg_want_missing(digest, sx_now[0] + vd_fetch);
    }
    return r;
}

// " w=<unix ms>" (the wall clock) at the end of every P and F line, so a
// soak's proposals and finalizations line up with the other nodes' logs.
@total fn vg_wall() -> u64 {
    put(' ');
    put('w');
    put('=');
    put_num(sk_now_ms());
    return 0;
}

// " <key>=<value>" on a P line.
fn vg_kv(k: u64, v: u64) -> u64 {
    put(' ');
    vg_puts(k);
    put('=');
    put_num(v);
    return 0;
}

// ms until a block on parent is due to be built (the cadence above), 0
// when now: its timestamp plus vg_block_ms, less the last build's time
// (at most half the cadence).
fn vg_pace_wait(parent: u64, now: u64) -> u64 {
    if vg_block_ms == 0 {
        return 0;
    }
    // the parent: a candidate, or the finalized tip (a block finalizes
    // within a view or two, before its child's leader is known)
    let pms = 0;
    let pn = 0;
    let s = vt_find(parent);
    if s != VT_NONE {
        pms = vt_ms[s];
        pn = vt_num[s];
    } else if vt_have_tip == 1 && mem_eq(parent, vt_tip, 32) == 1 {
        pms = vt_tip_ms;
        pn = vt_tip_num;
    } else {
        return 0;
    }
    if ep_len != 0 && pn == ep_last(ep_of(pn)) {
        return 0;
    }
    let lead = pr_ms;
    if lead > vg_block_ms / 2 {
        lead = vg_block_ms / 2;
    }
    let due = pms + vg_block_ms - lead;
    if now >= due {
        return 0;
    }
    return due - now;
}

var vg_k_pre: [u8; 8] = "pre";
var vg_k_cls: [u8; 8] = "cls_us";
var vg_k_lres: [u8; 8] = "lres_us";
var vg_k_mrg: [u8; 16] = "merge_us";
var vg_k_root: [u8; 8] = "root_us";
var vg_k_seal: [u8; 8] = "seal_us";
var vg_k_lanes: [u8; 8] = "lanes";
var vg_k_wait: [u8; 8] = "wait_us";
var vg_k_send: [u8; 8] = "send_us";
var vg_k_oc: [u8; 8] = "oc_us";
var vg_k_pace: [u8; 8] = "pace_ms";
var vg_k_hs: [u8; 8] = "hs_ms";
var vg_k_pa: [u8; 8] = "pa_ms";
var vg_pa_ms: u64;

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    if vd_tr != 0 {
        vd_tr_ev('b', view, 0);
    }
    let qu = imp_now_us();
    let ocu = 0;
    vt_extra_n = 0;
    let what = 0;
    let pnow = sk_now_ms();
    mp_poll(pnow);
    if vg_pace_v != view + 1 {
        vg_pace_v = view + 1;
        vg_pace_t0 = pnow;
    }
    if vg_pace_wait(parent, pnow) > 0 {
        return 0;
    }
    vg_pace_ms = pnow - vg_pace_t0;
    vg_pa_ms = U64_ALL;
    let pas = vt_find(parent);
    if pas != VT_NONE && vg_arr_d[pas] == load64(vt_dig + pas * 32) && pnow >= vg_arr[pas] {
        vg_pa_ms = pnow - vg_arr[pas];
    }
    if vg_pace_ms > 0 {
        vg_n_pace = vg_n_pace + 1;
    }
    if ep_len != 0 {
        let ph = vg_height(parent);
        let e = sx_hook_epoch;
        if ph != U64_ALL && ph == ep_last(e) {
            // the parent is the epoch's last block: re-propose it
            mem_copy(out, parent, 32);
            vg_n_repro_prop = vg_n_repro_prop + 1;
            put('P');
            put(' ');
            put_num(view);
            put(' ');
            put_num(ph);
            put(' ');
            vg_hex32(out);
            put(' ');
            put('r');
            vg_wall();
            put(10);
            flush();
            return 1;
        }
        if ph != U64_ALL && ph + 1 == ep_last(e) {
            ocu = imp_now_us();
            let on = vg_outcome(parent, e, ph + 1);
            ocu = imp_now_us() - ocu;
            if on == 0 {
                vg_prop_fail = vg_prop_fail + 1;
                vg_puts(bufaddr(vg_m_pnoout));
                put_num(view);
                vg_wall();
                put(10);
                flush();
                return 0;
            }
            vt_extra = vg_oc;
            vt_extra_n = on;
            what = 1;
        } else if ph != U64_ALL && vg_can_log(e, ph + 1) == 1 {
            vt_extra = bufaddr(vd_dlog);
            vt_extra_n = vd_dlogn;
            what = 2;
        } else if ph != U64_ALL && vg_log_hold(e, ph + 1, view) == 1 {
            // our log is a few acks away: this view may be our only one
            // before the boundary, so wait for it (the voter asks again)
            return 0;
        }
    }
    vt_ctx_epoch = sx_hook_epoch;
    vt_ctx_pview = sx_hook_parent_view;
    sx_participant_pk(vd_me, vt_ctx_leader);
    vt_build_ms = vg_build_ms;
    vt_sel_ms = vg_sel_ms;
    let sbr = 2;
    let mpr = 2;
    if what == 0 && vg_sb_cfg() == 1 && vg_mp_on == 1 {
        mpr = vg_mp_prop(parent, view, out);
        if mpr == 0 {
            vt_extra_n = 0;
            return 0;
        }
    }
    if mpr == 2 && vg_mp_on == 0 && what == 0 && vd_n > 1 && vd_n <= VG_SB_NMAX && vd_me < vd_n && (vg_g_all == 1 || vg_g_n > 0) && vg_sb_cfg() == 1 {
        sbr = vg_sb_lead(parent, view, ts_ms);
        if sbr == 0 {
            vt_extra_n = 0;
            return 0;
        }
    }
    let r = 0;
    if mpr != 1 && sbr != 1 {
        vg_co_wait(view);
    }
    if mpr == 1 {
        r = 1;
    } else if sbr == 1 {
        r = vg_sb_seal(parent, view, out);
    } else if vg_st_on == 1 && pr_fx_take(parent, view, ts_ms, out) == 1 {
        // a speculative child already built it: nothing to stream
        vt_n_propose = vt_n_propose + 1;
        r = 1;
    } else if vg_st_on == 1 {
        // streamed: the selection goes to the tempolang peers before we
        // execute it, so they rebuild the block while we do
        vt_build_ms = vg_st_ms;
        vt_stream = 1;
        if pr_begin(parent, view, ts_ms) == 1 {
            vg_st_send(view);
            r = pr_end(parent, view, out);
        }
        vt_stream = 0;
    } else {
        r = vt_node_propose(parent, view, ts_ms, out);
    }
    vt_extra_n = 0;
    if r != 1 {
        // the voter asks again on every step until the view ends: count
        // and print a view's failure once per code
        vg_prop_fail = vg_prop_fail + 1;
        let c = vt_propose_code;
        if c == PR_NOPARENT || c == PR_UNVERIFIED || c == PR_NOPATH {
            vg_prop_wait = vg_prop_wait + 1;
            vg_want_missing(parent, sx_now[0]);
        }
        if view != vg_pf_view || c != vg_pf_code {
            vg_pf_view = view;
            vg_pf_code = c;
            put('P');
            put(' ');
            put_num(view);
            put(' ');
            put('f');
            put('a');
            put('i');
            put('l');
            put(' ');
            put_num(c);
            vg_wall();
            put(10);
            flush();
        }
        return 0;
    }
    let s = vt_find(out);
    if s == VT_NONE {
        vg_prop_fail = vg_prop_fail + 1;
        return 0;
    }
    // sent before the line is printed, so the line carries the send's time
    let wu = imp_now_us() - qu;
    let su = imp_now_us();
    np_bcast(3, 0, vt_raw[s], vt_len[s]);
    su = imp_now_us() - su;
    put('P');
    put(' ');
    put_num(view);
    put(' ');
    vg_prop_ok = vg_prop_ok + 1;
    put_num(vt_num[s]);
    put(' ');
    vg_hex32(out);
    if pr_nsel > 0 {
        put(' ');
        put('t');
        put('=');
        put_num(pr_nsel);
    }
    put(' ');
    put('b');
    put('=');
    put_num(pr_ms);
    // of it: the selection's and the build execution's ms
    put(' ');
    put('s');
    put('=');
    put_num(pr_ms_sel);
    put(' ');
    put('x');
    put('=');
    put_num(pr_ms_exec);
    // the selection's cap (the transactions fitted to the deadline)
    if pr_selcap > 0 {
        put(' ');
        put('c');
        put('=');
        put_num(pr_selcap);
    }
    // the stages (us): how it was built (0 here, 1 a forked child, 2
    // between messages), the selection's classification, lane nonce reads
    // and merge, the roots, the seal, the lanes read; then the time
    // node_propose took on this thread (the wait for a forked child and its
    // overlay's seal, or the whole build), the broadcast's, and an
    // outcome's computation at the epoch's last height
    vg_kv(bufaddr(vg_k_pre), pr_pre);
    vg_kv(bufaddr(vg_k_cls), pr_stg[PR_G_CLS]);
    vg_kv(bufaddr(vg_k_lres), pr_stg[PR_G_LRES]);
    vg_kv(bufaddr(vg_k_mrg), pr_stg[PR_G_MERGE]);
    vg_kv(bufaddr(vg_k_root), pr_stg[PR_G_ROOT]);
    vg_kv(bufaddr(vg_k_seal), pr_stg[PR_G_SEAL]);
    vg_kv(bufaddr(vg_k_lanes), pr_stg[PR_G_LANES]);
    if vg_pace_ms > 0 {
        vg_kv(bufaddr(vg_k_pace), vg_pace_ms);
    }
    if pr_pre == 1 {
        vg_kv(bufaddr(vg_k_hs), pr_fx_hs);
    }
    if vg_pa_ms != U64_ALL {
        vg_kv(bufaddr(vg_k_pa), vg_pa_ms);
    }
    vg_kv(bufaddr(vg_k_wait), wu);
    vg_kv(bufaddr(vg_k_send), su);
    if what == 1 {
        vg_kv(bufaddr(vg_k_oc), ocu);
    }
    if what == 1 {
        vg_n_out_prop = vg_n_out_prop + 1;
        put(' ');
        put('o');
    } else if what == 2 {
        vg_n_log_prop = vg_n_log_prop + 1;
        put(' ');
        put('l');
    }
    vg_wall();
    put(10);
    flush();
    if vd_tr != 0 {
        vd_tr_ev('p', view, pr_nsel);
    }
    rv_store(out, vt_raw[s], vt_len[s]);
    rv_have(out);
    vg_spec_want(out, view);
    vg_mp_kick(out, view + 1, sx_hook_epoch);
    let e = sb_next % VD_NB;
    sb_len[e] = 0;
    if sb_parse(e, vt_raw[s], vt_len[s]) == 1 {
        sb_next = sb_next + 1;
        // as a peer's block: our own boundary block is a candidate (else
        // its finalization never enters the next epoch) and our own log
        // counts
        vd_block_epoch(e, sk_now_ms(), vt_rawb(s, vt_len[s]), vt_len[s]);
    }
    return 1;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    vd_fin = vd_fin + 1;
    if vd_tr != 0 {
        vd_tr_ev('f', view, 0);
    }
    mp_poll(sk_now_ms());
    let s = sx_slot(view);
    let mine = 0;
    if s != SX_W * SX_NI && sv_myfin[s] != 0 {
        mine = 1;
        vd_fin_mine = vd_fin_mine + 1;
    }
    // committed before the line is printed, so nothing the commit prints
    // lands inside it
    vg_commit(digest, epoch, view, cert, certlen);
    if vd_tr != 0 {
        vd_tr_ev('c', view, 0);
    }
    put('F');
    put(' ');
    put_num(view);
    put(' ');
    vd_puthex(digest, 32);
    if mine == 1 {
        put(' ');
        put('*');
    }
    if vt_have_tip == 1 && mem_eq(vt_tip, digest, 32) == 1 {
        vg_fin_ok = vg_fin_ok + 1;
        // committed: its certificate to the devp2p peers (tempo/1), as
        // consensus_getFinalization's bytes (without the certificate tag)
        if cert != 0 && certlen > 1 && VoteKind(load8(cert)) == VoteKind.Finalize {
            dw_fin(cert + 1, certlen - 1);
        }
        vg_pfin_on = 0;
        put(' ');
        put('n');
        put('=');
        put_num(vt_tip_num);
    } else if vt_find(digest) != VT_NONE && vt_code[vt_find(digest)] != 0 && vt_code[vt_find(digest)] < 100 {
        vg_fin_bad = vg_fin_bad + 1;
        put(' ');
        put('f');
        put('a');
        put('i');
        put('l');
        put('=');
        put_num(vt_last_code);
    } else {
        // bytes missing (here or an ancestor): fetch and retry on arrival
        vg_fin_pend = vg_fin_pend + 1;
        mem_copy(vg_pfin, digest, 32);
        vg_pfin_on = 1;
        vg_pfin_epoch = epoch;
        vg_pfin_view = view;
        vg_want_missing(digest, sx_now[0]);
        put(' ');
        put('p');
        put('e');
        put('n');
        put('d');
    }
    vg_wall();
    put(10);
    flush();
    vg_stats(0);
    // what arrived meanwhile, classified now rather than in our next build
    mp_poll(sk_now_ms());
    pr_preclassify(sk_now_ms(), VG_PRECLASS_MS);
    return 0;
}

// --- epochs and the DKG (consensus/epoch.tl, dkg.tl, outcome.tl, vcfg.tl) ---
//
// Every committed block's extra data is kept (oc_keep): the epoch's dealer
// logs, which the boundary's outcome is computed over. A proposal at the
// epoch's last height carries that outcome (vg_outcome: the finalized logs,
// then those on the unfinalized chain to the parent, observed over the
// round; the next players and the rotation epoch read from the validator
// config at the parent's state); one in the rest of the epoch carries our
// signed dealer log once it is built at the midpoint (sx_validator's
// vd_deal_tick), until a committed block of the epoch carries it (Tempo's
// proposer does the same with its own log). A parent at the epoch's last
// height is re-proposed. A boundary block a peer proposes is valid only
// with the outcome we compute (as tempo's verify_boundary_outcome checks);
// when we cannot compute one we abstain (2), as tempo does.

var vg_va: u64;              // 20: the validator config V2 address
var vg_nx: u64;              // the next players' set
var vg_oc: u64;              // the outcome of a boundary on vg_oc_par
var vg_oc_n: u64;
var vg_oc_ep: u64;
var vg_oc_par: u64;          // 32
var vg_mylog_fin: u64;       // epoch + 1 whose committed blocks carry our log
var vg_cs: [u64; VT_DEPTH];  // the blocks a commit covers: slots, heights
var vg_ch: [u64; VT_DEPTH];
var vg_n_repro: u64;
var vg_n_repro_prop: u64;
var vg_n_out_prop: u64;
var vg_n_log_prop: u64;
var vg_n_out_eq: u64;
var vg_n_out_ne: u64;
var vg_n_out_na: u64;
var vg_n_kept: u64;
var vg_m_pnoout: [u8; 48] = "P fail no-outcome view ";
var vg_m_oeq: [u8; 8] = "O ";

@once fn vg_ep_init() -> u64 {
    if vg_va != 0 {
        return 0;
    }
    vg_va = arena_alloc(32);
    let i = 0;
    while i < 20 fuel 20 {
        store8(vg_va + i, 0);
        i = i + 1;
    }
    store8(vg_va, 204);
    store8(vg_va + 1, 204);
    store8(vg_va + 2, 204);
    store8(vg_va + 3, 204);
    store8(vg_va + 19, 1);
    vg_nx = arena_alloc(4096);
    vg_oc = arena_alloc(EP_SCAP);
    vg_oc_par = arena_alloc(32);
    oc_init();
    return 0;
}

// consensus/vcfg.tl reads the validator config through the node's state.
fn vc_sload(slot32: u64, out32: u64) -> u64 {
    vg_ep_init();
    if state_sload(vg_va, slot32, out32) != IF_OK {
        let i = 0;
        while i < 32 fuel 32 {
            store8(out32 + i, 0);
            i = i + 1;
        }
    }
    return 0;
}

// Height of the block with digest d (held by the driver or the node, or
// the tip); U64_ALL when unknown.
fn vg_height(d: u64) -> u64 {
    let s = vt_find(d);
    if s != VT_NONE {
        return vt_num[s];
    }
    if vt_have_tip == 1 && mem_eq(d, vt_tip, 32) == 1 {
        return vt_tip_num;
    }
    let e = sb_find(d);
    if e != U64_ALL && sb_num[e] != U64_ALL {
        return sb_num[e];
    }
    return U64_ALL;
}

// A committed block's extra data: kept for the outcome; our own log of the
// round seen on chain.
@span(b, n) fn vg_keep_block(b: u64, n: u64, d: u64) -> u64 {
    if ep_len == 0 || ep_hdr(b, n) == 0 || ep_h_xn == 0 {
        return 0;
    }
    let h = ep_h_num;
    if h == ep_last(ep_of(h)) {
        vg_bd_keep(ep_of(h), d, ep_hx(ep_h_xn), ep_h_xn);
        // the next epoch's identity, for the snapshot (node_stop)
        nfin_learn(ep_hx(ep_h_xn), ep_h_xn);
        return 0;
    }
    vg_ep_init();
    vg_n_kept = vg_n_kept + oc_keep(h, ep_hx(ep_h_xn), ep_h_xn);
    // a log of the round the voter runs, committed after it entered the
    // epoch (the node commits catch-up blocks itself, not through the
    // voter's block path): the round needs it now (a reveal for a round we
    // missed); node_logs only feeds what was held at entry
    if dk_on == 1 && ep_of(h) == dk_epoch {
        vg_n_fed = vg_n_fed + dk_on_log(ep_hx(ep_h_xn), ep_h_xn);
    }
    if ep_h_xn > 32 && dk_on == 1 && ep_of(h) == dk_epoch && mem_eq(ep_hx(ep_h_xn), bufaddr(vd_mypk), 32) == 1 {
        vg_mylog_fin = dk_epoch + 1;
    }
    return 0;
}

// A peer's ingress address from the validator config at the committed
// state ((ip << 16) | port, U64_ALL when unknown).
@total @span(key, 32) fn node_peer_addr(key: u64) -> u64 {
    return vc_ingress(key);
}

// The active validators at the committed state as a set encoding at out
// (consensus/vcfg.tl vc_players); their number, 0 when unknown.
@total @span(out, VC_PLEN) fn node_active(out: u64) -> u64 {
    return vc_players(out);
}

// A block of the node input (final): the last epoch boundary, where a
// validator without a share starts (the driver's vd_in_*).
@span(b, n) fn vg_input_boundary(b: u64, n: u64) -> u64 {
    if ep_len == 0 || ep_hdr(b, n) == 0 || ep_h_xn == 0 || ep_h_xn > VD_OCAP {
        return 0;
    }
    let h = ep_h_num;
    if h != ep_last(ep_of(h)) {
        return 0;
    }
    ep_cpy(span_sl(vd_inxp(), VD_OCAP, 0, ep_h_xn), ep_hx(ep_h_xn), ep_h_xn);
    vd_in_n = ep_h_xn;
    vd_in_ep = ep_of(h) + 1;
    mem_copy(bufaddr(vd_in_dig), bh, 32);
    return 0;
}

// The validator's own block store (JOURNAL.blocks, net/bstore.tl), read
// at start after the node input: the blocks stored at the heights above the
// input's tip, while each one links to the tip, are committed as the node
// input's are (no certificate: every stored block is final, stored with a
// checked finalization, as the ancestor of one, or as committed here). A
// restart so resumes from its own last committed height whatever the node
// input (an RPC's cache, stale when the RPCs stalled or stopped) holds,
// instead of fetching every block since from its peers. Prints "node: from
// the block store <n> blocks <first>..<last>" when it committed any.
var vg_m_sr: [u8; 32] = " from the block store ";
var vg_m_srb: [u8; 16] = " blocks ";
var vg_sr_n: u64;

fn vg_store_replay() -> u64 {
    if bs_n == 0 || vt_have_tip == 0 {
        return 0;
    }
    let buf = nd_alloc(BS_HDR + BS_CMAX + BS_BMAX);
    let from = vt_tip_num + 1;
    while 1 == 1 fuel 4294967296 {
        let h = vt_tip_num + 1;
        let e = bs_by_height(h);
        if e == U64_ALL || bs_read(e, buf, BS_HDR + BS_CMAX + BS_BMAX) == 0 {
            break;
        }
        let b = buf + BS_HDR + bs_cl;
        let n = bs_bl;
        mem_copy(bh, buf + 24, 32);
        vt_node_block(bh, b, n);
        vg_commit(bh, 0, h, 0, 0);
        if vt_tip_num != h || mem_eq(vt_tip, bh, 32) == 0 {
            break;
        }
        vg_sr_n = vg_sr_n + 1;
        vg_input_boundary(span_sl(buf, BS_HDR + BS_CMAX + BS_BMAX, BS_HDR + bs_cl, n), n);
    }
    if vg_sr_n > 0 {
        vg_puts(bufaddr(vg_m_node));
        vg_puts(bufaddr(vg_m_sr));
        put_num(vg_sr_n);
        vg_puts(bufaddr(vg_m_srb));
        put_num(from);
        put('.');
        put('.');
        put_num(vt_tip_num);
        put(10);
        flush();
    }
    return vg_sr_n;
}

// vt_node_finalized, keeping the extra data of every block it commits and
// appending each one the block store lacks to it, so the store holds every
// committed height and a restart resumes from it (vg_store_replay). The
// blocks below the finalized one are stored without a certificate (the
// resolver adds one when it gets it, or backfills it); the finalized one
// gets the finalization the voter or the catch-up passed with it (checked:
// a channel-1 certificate, tag then body) through the resolver's own path
// (rv_cert), so the store answers Finalized{h} for it at once and a peer
// catching up never waits on a certificate the store could have kept.
// Certificates the commit had but cwv_known did not (kept without one).
var vg_n_cert_unk: u64;

fn vg_commit(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    let n = 0;
    let s = vt_find(digest);
    if s != VT_NONE {
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
            n = 0;
        }
    }
    let i = 0;
    while i < n fuel VT_DEPTH {
        vg_cs[i] = vt_chain[i];
        vg_ch[i] = vt_num[vt_chain[i]];
        i = i + 1;
    }
    let tip0 = vt_tip_num;
    if n == 1 {
        vpx_want(digest, 0);         // a block committed unverified (node/vpx.tl)
    }
    vt_node_finalized(digest, epoch, view, cert, certlen);
    i = 0;
    while i < n fuel VT_DEPTH {
        if vt_have_tip == 1 && vg_ch[i] <= vt_tip_num && vg_ch[i] > tip0 {
            vg_keep_block(vt_rawb(vg_cs[i], vt_len[vg_cs[i]]), vt_len[vg_cs[i]], vt_dig + 32 * vg_cs[i]);
            if bs_by_height(vg_ch[i]) == U64_ALL && bs_put(vg_ch[i], vt_dig + 32 * vg_cs[i], 0, 0, vt_raw[vg_cs[i]], vt_len[vg_cs[i]]) == 1 {
                vg_n_stored = vg_n_stored + 1;
                rv_bf_stored(vg_ch[i]);
            }
        }
        i = i + 1;
    }
    if cert != 0 && certlen > 1 && VoteKind(load8(cert)) == VoteKind.Finalize && vt_have_tip == 1 && mem_eq(vt_tip, digest, 32) == 1 {
        let e = bs_by_dig(digest);
        if e != U64_ALL && bs_ecl(e) == 0 {
            // the voter keeps only certificates its caller verified: their
            // bytes are among the ones cwv_cert checked last
            let ok = cwv_known(cert, certlen);
            if ok == 1 {
                rv_cert(ok, cert, certlen);
                vg_n_certs = vg_n_certs + 1;
            } else {
                vg_n_cert_unk = vg_n_cert_unk + 1;
            }
        }
    }
    return 0;
}

// A view we lead at height h of epoch e while we deal in its round and our
// log is not built yet (its acks are on their way: the epoch just began):
// 1 while the proposal should wait for it, at most VG_LOG_HOLD ms from the
// first time the voter asked for this view. Tempo's verify takes a
// dealer's log only in a block the dealer proposes, and the leader of each
// view is random, so a dealer whose only views come at the start of the
// epoch, before its acks are in, can never put its log on chain otherwise
// and the round fails. The hold stays well under the leader timeout, so
// the view is not nullified for it.
const VG_LOG_HOLD = 1200;
var vg_hold_view: u64;
var vg_hold_at: u64;
var vg_n_hold: u64;
fn vg_log_hold(e: u64, h: u64, view: u64) -> u64 {
    if dk_d_on == 0 || vd_dealt == 1 || dk_epoch != e || vd_hasshare == 0 {
        return 0;
    }
    if ep_of(h) != e || h >= ep_last(e) || vg_mylog_fin == e + 1 {
        return 0;
    }
    let now = sk_now_ms();
    if vg_hold_view != view + 1 {
        vg_hold_view = view + 1;
        vg_hold_at = now;
        vg_n_hold = wadd(vg_n_hold, 1);
    }
    if now < vg_hold_at {
        return 1;
    }
    if now - vg_hold_at < VG_LOG_HOLD {
        return 1;
    }
    return 0;
}

// Our signed log goes into a proposal at height h of epoch e: built,
// this epoch's round, not at the boundary, not yet on chain.
fn vg_can_log(e: u64, h: u64) -> u64 {
    if dk_d_on == 0 || vd_dealt == 0 || vd_dlogn == 0 || dk_epoch != e {
        return 0;
    }
    if ep_of(h) != e || h >= ep_last(e) || vg_mylog_fin == e + 1 {
        return 0;
    }
    return 1;
}

// The outcome a boundary block at height h (epoch e) on parent carries, at
// vg_oc (cached per parent); its length, 0 when it cannot be computed.
fn vg_outcome(parent: u64, e: u64, h: u64) -> u64 {
    vg_ep_init();
    if ep_len == 0 || dk_on == 0 || dk_epoch != e {
        return 0;
    }
    if vg_oc_n != 0 && vg_oc_ep == e && mem_eq(vg_oc_par, parent, 32) == 1 {
        return vg_oc_n;
    }
    let n = 0;
    if vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0 {
        let s = vt_find(parent);
        if s == VT_NONE || vt_st[s] != VT_VALID {
            return 0;
        }
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
            return 0;
        }
    }
    // logs: the committed blocks', then the unfinalized chain's (oldest
    // first; a dealer's first log counts)
    oc_begin();
    oc_add_kept(e, h);
    let i = 0;
    while i < n fuel VT_DEPTH {
        let c = vt_chain[i];
        if ep_hdr(vt_raw[c], vt_len[c]) == 1 && ep_h_xn > 0 && ep_of(ep_h_num) == e && ep_h_num < h {
            oc_add(ep_hx(ep_h_xn), ep_h_xn);
        }
        i = i + 1;
    }
    // the parent's state: next players, rotation epoch
    let ok = 1;
    if vt_at(n, 0, 0) != 0 {
        ok = 0;
    }
    let nn = 0;
    let rot = 0;
    if ok == 1 {
        nn = vc_players(vg_nx);
        rot = vc_rotation();
    }
    vt_rewind();
    if nn == 0 {
        return 0;
    }
    let full = 0;
    if rot == e + 1 {
        full = 1;
    }
    let len = oc_outcome(vg_oc, bufaddr(vd_cur), vd_curn, vg_nx, nn, full);
    if len == 0 {
        return 0;
    }
    vg_oc_n = len;
    vg_oc_ep = e;
    mem_copy(vg_oc_par, parent, 32);
    return len;
}

// A verified block at the epoch's last height must carry our outcome:
// 1 it does (or it is no boundary), 0 another one, 2 we cannot tell yet.
// Prints "O <height> eq|ne|na <selected dealers> <bytes>".
fn vg_check_boundary(parent: u64, digest: u64) -> u64 {
    if ep_len == 0 {
        return 1;
    }
    let s = vt_find(digest);
    if s == VT_NONE {
        return 1;
    }
    let h = vt_num[s];
    let e = sx_hook_epoch;
    if h != ep_last(e) {
        return 1;
    }
    if ep_hdr(vt_raw[s], vt_len[s]) == 0 {
        return 0;
    }
    let x = ep_h_x;
    let xn = ep_h_xn;
    let n = vg_outcome(parent, e, h);
    let r = 1;
    vg_puts(bufaddr(vg_m_oeq));
    put_num(h);
    put(' ');
    if n == 0 {
        vg_n_out_na = vg_n_out_na + 1;
        r = 2;
        put('n');
        put('a');
    } else if n == xn && mem_eq(vg_oc, x, n) == 1 {
        vg_n_out_eq = vg_n_out_eq + 1;
        put('e');
        put('q');
    } else {
        vg_n_out_ne = vg_n_out_ne + 1;
        r = 0;
        put('n');
        put('e');
    }
    put(' ');
    put_num(oc_nsel);
    put(' ');
    put_num(n);
    put('/');
    put_num(xn);
    put(10);
    flush();
    return r;
}



// --- epochs the node is ahead of the voter in -----------------------------------
//
// A node that commits blocks the voter has not finalized (the operator's
// RPC at start, a restart several epochs behind, the catch-up window)
// keeps what the voter needs to follow it epoch by epoch without walking
// back over the network: each committed boundary block (the epoch's last
// height: its digest and extra data, the next epoch's outcome; VG_NBD
// epochs) and every dealer log (oc_keep, not dropped for epochs at or
// above the voter's, node_floor).
//   node_floor(e)                 the voter's epoch: logs of e and above
//                                 are kept
//   node_logs(e) -> k             every kept dealer log of epoch e fed to
//                                 the DKG round (dk_on_log)
//   node_boundary(e, d, x, cap)   the committed boundary of epoch e: its
//                                 digest into d, its extra data into x;
//                                 the extra data's length, 0 when none
const VG_NBD = 1024;
const VG_BDCAP = 16384;
var vg_bd_ep: [u64; VG_NBD];
var vg_bd_n: [u64; VG_NBD];
var vg_bd_p: [u64; VG_NBD];     // each one's own allocation, vg_bd_c bytes
var vg_bd_c: [u64; VG_NBD];
var vg_bd_dig: u64;
var vg_n_bd: u64;

// vg_bd_dig and the buffers made with it, on first use.
@total @once fn vg_bd_dig_once() -> u64 {
    if vg_bd_dig == 0 {
        vg_bd_dig = nd_alloc(32 * VG_NBD);
    }
    return 0;
}

fn vg_bd_keep(e: u64, d: u64, x: u64, xn: u64) -> u64 {
    if xn == 0 || xn > VG_BDCAP {
        return 0;
    }
    vg_bd_dig_once();
    let i = e % VG_NBD;
    if vg_bd_c[i] < xn {
        let c = (xn + 2047) & 0xfffffffffffff800;
        vg_bd_p[i] = arena_alloc(c);
        vg_bd_c[i] = c;
    }
    mem_copy(vg_bd_dig + 32 * i, d, 32);
    mem_copy(vg_bd_p[i], x, xn);
    vg_bd_ep[i] = e;
    vg_bd_n[i] = xn;
    vg_n_bd = vg_n_bd + 1;
    return 1;
}

@total fn node_floor(e: u64) -> u64 {
    oc_floor = e;
    return 0;
}

@total fn node_logs(e: u64) -> u64 {
    if ep_len == 0 {
        return 0;
    }
    oc_init();
    let k = 0;
    let i = 0;
    while i < OC_NK fuel OC_NK {
        let h = oc_kh[i];
        if oc_kn[i] != 0 && ep_of(h) == e && h < ep_last(e) {
            let kn = oc_kn[i];
            k = wadd(k, dk_on_log(oc_kp_of(i, kn), kn));
        }
        i = i + 1;
    }
    return k;
}

fn node_boundary(e: u64, d: u64, x: u64, cap: u64) -> u64 {
    let i = e % VG_NBD;
    if vg_bd_n[i] == 0 || vg_bd_ep[i] != e || vg_bd_n[i] > cap {
        return 0;
    }
    mem_copy(d, vg_bd_dig + 32 * i, 32);
    mem_copy(x, vg_bd_p[i], vg_bd_n[i]);
    return vg_bd_n[i];
}

// --- catch-up (sx_validator's vd_sync over the resolver's rv_sy_*) ---------
//
// node_sync: the next height to fetch with its finalization (Finalized{h}),
// with the tip's digest at tip, when a finalization has waited VG_SY_WAIT
// ms for blocks we lack, or names a block known to be more than 2 heights
// above the tip; else 0. node_sync_commit commits one such block (the
// certificate was checked by the driver): 1 when it is the tip, or the tip
// is already past its height.
const VG_SY_WAIT = 500;
const VG_SY_STALL = 10000;
var vg_sy_since: u64;
var vg_synced: u64;
var vg_sy_run: u64;          // the window runs: no walks back by digest
var vg_sy_later: u64;        // a later epoch's finalization was seen
var vg_sy_lat_t: u64;
var vg_sy_lat_h: u64;

fn node_sync(tip: u64, now: u64) -> u64 {
    vg_sy_run = 0;
    if vg_inrun == 0 || vt_have_tip == 0 || (vg_pfin_on == 0 && vg_sy_later == 0) {
        vg_sy_since = 0;
        return 0;
    }
    if vg_sy_since == 0 {
        vg_sy_since = now;
    }
    if vg_sy_later == 0 {
        let ph = vg_height(vg_pfin);
        if now < vg_sy_since + VG_SY_WAIT && (ph == U64_ALL || ph <= vt_tip_num + 2) {
            return 0;
        }
    }
    vg_sy_run = 1;
    mem_copy(tip, vt_tip, 32);
    return vt_tip_num + 1;
}

// The voter (in epoch vep) verified a finalization of epoch later > vep:
// 1 when the node catches up over the window from its tip, the voter
// following it across the boundaries it commits (node_boundary); 0 when
// the voter should walk back instead: no tip, the boundary of vep already
// behind the tip but not kept, or VG_SY_STALL ms without the tip moving.
// later 0: the voter reached the network's epoch.
@total fn node_sync_later(vep: u64, later: u64, now: u64) -> u64 {
    if later == 0 {
        vg_sy_later = 0;
        return 0;
    }
    if vg_inrun == 0 || vt_have_tip == 0 || ep_len == 0 {
        vg_sy_later = 0;
        return 0;
    }
    let i = vep % VG_NBD;
    if vt_tip_num >= ep_last(vep) && (vg_bd_n[i] == 0 || vg_bd_ep[i] != vep) {
        vg_sy_later = 0;
        return 0;
    }
    if vg_sy_later == 0 || vt_tip_num > vg_sy_lat_h {
        vg_sy_later = 1;
        vg_sy_lat_t = now;
        vg_sy_lat_h = vt_tip_num;
        return 1;
    }
    if now > vg_sy_lat_t {
        if now - vg_sy_lat_t > VG_SY_STALL {
            vg_sy_later = 0;
            return 0;
        }
    }
    return 1;
}

fn node_sync_commit(digest: u64, h: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    if vt_have_tip == 1 && vt_tip_num >= h {
        return 1;
    }
    vg_commit(digest, epoch, view, cert, certlen);
    if vt_have_tip == 1 && mem_eq(vt_tip, digest, 32) == 1 {
        vg_synced = vg_synced + 1;
        return 1;
    }
    return 0;
}

// --- snapshot (node/snap.tl) -------------------------------------------------

fn node_stop(path: u64) -> u64 {
    if path == 0 || vg_anchored == 0 || vt_have_tip == 0 {
        return 0;
    }
    vt_rewind();
    sn_init();
    if fol_ts == 0 {
        fol_ts = arena_alloc(16);
    }
    let n = 0;
    while n < 4000 && load8(path + n) != 0 fuel 4096 {
        store8(sn_path + n, load8(path + n));
        store8(sn_tmp + n, load8(path + n));
        n = n + 1;
    }
    store8(sn_path + n, 0);
    store8(sn_tmp + n, '.');
    store8(sn_tmp + n + 1, 't');
    store8(sn_tmp + n + 2, 'm');
    store8(sn_tmp + n + 3, 'p');
    store8(sn_tmp + n + 4, 0);
    return snap_write(ep_len);
}
@legacy;
