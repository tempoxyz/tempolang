// The RPC hold's count and its thresholds (node/val_rpc.tl vr_hold_tick).
//
// The hold counts the transactions waiting for a block: those no block has
// taken yet. It used to count the pool's whole pending subpool, which
// keeps an entry until the mempool process applies the committed block that
// includes it (node/rpc_pool.tl rpool_on_block): at ~50k tx/s that is the
// block being built, the one waiting for its finalization and the one
// finalized but not yet replayed, about two blocks of entries no block can
// take again. So the hold stopped arrivals while nothing was waiting, and
// the leader proposed empty blocks.
//
// The waiting count is exact as of the last publication, and never low:
//   ring  the ready ring's records not taken yet: the mempool process's
//         own puts (val_rpc.tl spv_n_rput) less the takes the consensus
//         process published (VRH_C_TK, node/spv.tl spv_n_take1);
//   bw    the builder's mempool entries no unfinalized block holds:
//         mp_live less the transactions of the blocks above the finalized
//         tip (node/val_glue.tl vg_inf_count) and less those the build under
//         way selected (val_rpc.tl vr_sel_note), published as VRH_C_W.
// The consensus process publishes bw, then the takes, after every pump of
// the ring (each node_intake and the drain before a proposal), right after
// each selection and after each proposal; the mempool process reads the
// takes, then bw. A record taken after a publication still counts on the
// ring, and what a block takes or a finalization removes after it still
// counts in bw until the next one, so a reader of a stale pair (a long
// verify, a stalled loop) counts high and holds earlier, never admits more.
// With TL_SPLITVAL=0 the pool feeds the builder's mempool directly: the
// count is bw alone, in the same process.
//
// Two holds; either one stops the front workers (node/rpc_workers.tl):
//   waiting: from TL_RPC_HOLD (vr_hold_n) waiting transactions until below
//            three quarters of it (vrh_want): only when the pool cannot
//            drain, more waiting than the next blocks take;
//   pool:    the pending subpool within a 16th of its count or byte cap
//            (TL_POOL_PENDING, TL_POOL_PENDING_MB: node/rpc_pool.tl) until an
//            8th below both (vrh_back), so a send waits before decode
//            instead of being refused "txpool is full" after it (a 32nd
//            let the requests the front workers had already taken overshoot
//            the cap: 3,498 refused in a 60 s run at 150k offered); or, with
//            TL_RPC_HOLD_PEND set, from that many pending entries until
//            three quarters of it (the harness's network setting).
// Names vrh_.

@deterministic;

const VRH_C_W = 136;       // spv's shared words (node/val_rpc.tl SPV_C_*): bw,
const VRH_C_TK = 144;      // the ready records taken (type 1),
const VRH_C_FIN = 152;     // the finalized tip's number (the stats line)

// The hold's state (node/val_rpc.tl vr_hold_tick, vr_hold_ms).
var vr_k_hold: [u8; 16] = "TL_RPC_HOLD=";
var vr_k_holdms: [u8; 16] = "TL_RPC_HOLD_MS=";
var vr_k_rqus: [u8; 16] = "TL_FW_RQ_US=";
var vr_hold_n: u64;                // TL_RPC_HOLD: the waiting count's threshold (0: no waiting hold)
var vr_hold: u64;                  // 1 while the RPC holds
var vr_n_hold: u64;                // times it started holding
var vr_hold_t: u64;                // when it started (us)
var vr_hold_us: u64;               // time held, before the current hold (us)
var vrh_k_pend: [u8; 24] = "TL_RPC_HOLD_PEND=";
var vrh_pn: u64;                   // TL_RPC_HOLD_PEND (0: the pool's caps)
var vrh_hw: u64;                   // 1 while the waiting count holds
var vrh_hb: u64;                   // 1 while the pool holds
var vrh_n_back: u64;               // times the pool started a hold
var vrh_bt: u64;                   // when (us)
var vrh_back_us: u64;              // the pool's time held, before its current hold (us)
var vrh_cnt: u64;                  // the last count (the stats line)
var vrh_ring: u64;                 // of which on the ready ring
var vrh_k_log: [u8; 16] = "TL_HOLD_LOG=";
var vrh_log: u64;                  // 1: an "RH" line at each hold change (diagnostics)
// The consensus process's side (or the one process's).
var vrh_inf: u64;                  // transactions in the unfinalized blocks (vg_inf_count)
var vrh_seln: u64;                 // selected by the build under way, not noted yet
var vrh_bw: u64;                   // the last bw published
var vrh_xexp: u64;                 // live mempool entries xe's intake left unpooled, expired (src-tl/xe/xe_in.tl xin_xlive): not waiting

// The mempool's live entries that can wait: live less the expired ones
// xe's intake left there unpooled (xexp, vrh_xexp: 0 without it).
@total fn vrh_live(live: u64, xexp: u64) -> u64 {
    if xexp >= live {
        return 0;
    }
    return live - xexp;
}

// The builder's waiting entries: live less the unfinalized blocks' inf and
// the build's sel, 0 when those are more.
@total fn vrh_bwait(live: u64, inf: u64, sel: u64) -> u64 {
    let held = wadd(inf, sel);
    if held >= live {
        return 0;
    }
    return live - held;
}

// The waiting count from the mempool process's ready puts, the takes and bw
// published (a take the reader has not seen yet still counts on the ring).
@total fn vrh_wait(put: u64, tk: u64, bw: u64) -> u64 {
    let ring = 0;
    if put > tk {
        ring = put - tk;
    }
    return wadd(ring, bw);
}

// 1 to hold, 0 not to, from the count, the threshold n (0: never) and
// whether it holds now (held 1: it releases below three quarters of n).
@total fn vrh_want(cnt: u64, n: u64, held: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    if held == 0 {
        if cnt >= n {
            return 1;
        }
        return 0;
    }
    if cnt < wsub(n, n / 4) {
        return 0;
    }
    return 1;
}

// The pool's hold from the pending subpool's count p and bytes pb against
// its caps capn and capb: from a 16th below either cap until an 8th below
// both; with pn > 0 (TL_RPC_HOLD_PEND), vrh_want of p against pn instead.
@total fn vrh_back(p: u64, pb: u64, capn: u64, capb: u64, pn: u64, held: u64) -> u64 {
    if pn > 0 {
        return vrh_want(p, pn, held);
    }
    if held == 0 {
        if p >= wsub(capn, capn / 16) || pb >= wsub(capb, capb / 16) {
            return 1;
        }
        return 0;
    }
    if p < wsub(capn, capn / 8) && pb < wsub(capb, capb / 8) {
        return 0;
    }
    return 1;
}
