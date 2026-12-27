// xe_x3.tl: TL_XE=3, the node pipeline's hot segment on the xe kernel over
// the pipeline's XR slab refs (docs/engine/xe_x3.md). Prefix x3_.
//
// Per proposal (xe_pipe.tl xg_propose), on the leader L:
//   x3_hot     every selected ref's record (xe_src.tl's slab) is completed
//              once as admission would (x3_prep: one walk of its raw bytes,
//              xe_fe.tl xfe_t76, the sender when missing, the replay hash and
//              seen key, account indexes and token columns from xe_idx.tl);
//              the cold cells of those that have the kernel's shape are
//              filled from the node state (x3_acc, x3_bal); the kernel
//              (xe_kern.tl xe_tx) runs them in selection order, and one it
//              does not run to a plain success (XeStat.Slow, invalid, or a
//              revert, which is taken back out of the arenas: the kernel's
//              revert rows are not yet checked against the generic path)
//              goes to the general segment while the next runs. A gas limit
//              that no longer fits the block ends it (the import's gas cut:
//              the rest back to the queue's head). The block is then ordered
//              [hot segment][the rest in selection order] (x3_order): a hot
//              transaction is an expiring-nonce one whose fee payer is its
//              sender, so no per-sender nonce order ties it to the others,
//              and the builder chooses the block's order. TL_XE3_ARRIVAL=1
//              keeps arrival order: the hot segment is the leading run only.
//              Each transaction that does not run hot has a reason (x3_rsn,
//              counted in x3_why on the XP line).
//   the general segment: xe_pipe.tl's seam executes the rest (build-mode
//              imp_execute on a block of just those refs); at its start,
//              after exec_block_begin, node/import.tl asks xe_hot_put, which
//              writes the hot segment's final values into the node state
//              (each key once: every balance cell the kernel wrote, the fee
//              manager's balance and collected_fees per fee token, the
//              evicted seen entries zeroed, each transaction's seen entry
//              and ring slot, the ring pointer), puts its receipts into the
//              open receipts trie (keys 0 .. h - 1, cumulative gas, bloom,
//              lanes, the RPC's kept receipts) and returns h, the general
//              segment's first receipt index; imp_gas_sum starts at the hot
//              segment's gas. Roots, receipts root and the seal stay the
//              node's.
//   x3_after   once the execution is final: the cache follows what the
//              general segment and the block's end wrote: the ring slots the
//              general segment wrote, from the kernel's pointer to the
//              node's, are read again with their hashes' seen values
//              (x3_ring_sync), and each cached cell whose
//              record the open block's journal shows written after the hot
//              segment's writes is refreshed in place from that record (a
//              balance slot of a token xe knows, a receive policy, a
//              user_tokens entry, an account record's code, nonce-0 and
//              commitment facts: x3_inv), with no read through the state.
//   x3_sealed  the block sealed: the cache now reflects it (x3_tag).
//
// The cache: the kernel's arenas (xe_nb.tl xe_mm: balances per token
// column, flags, ring, seen, misc) stay valid across blocks as a cache of
// the node state. An account's facts (its flags byte) and its balance per
// token are filled on first touch and tagged with the fill epoch x3_ep (its
// cache record, x3_ar). The ring and seen table are filled on demand, each
// block before its kernel runs (x3_ring_need): the ring slots the block's
// candidates can write (tagged with x3_ep when filled: x3_rsl), the seen
// value of each hash those slots hold and of each candidate's replay hash
// that the table has no cell for; then kept by the kernel and x3_ring_sync.
// A missing seen cell says nothing about the node's entry: only the hashes
// x3_ring_need read this block may be looked up without one (the argument:
// docs/engine/xe_x3.md "The ring and the seen table"). The fee manager's
// balances, collected fees and the tokens' configs are read again every
// block (xe_nb.tl xe_tcfg, xe_fee, keyed by xe_run). A proposal whose
// parent is not the block the cache reflects (a decoy, a rewind, a failed
// or never-sealed proposal) drops the cache first (x3_drop: a new epoch,
// every account and ring slot stale, the seen table emptied, nothing
// read): correctness first; x3_drop counts them.
//
// xe_ser_block is not used: it runs a whole block on xe_par.tl's own state
// and does not stop at a transaction it refuses; this loop is xe_batch's
// (the same prefetches) over xe_tx on xe_mm.
//
// Cold reads: on a backend that batches (xe_nst.tl xn_pf_on, disk3's), the
// fills' keys are queued and issued together before they are read
// (x3_pf_block for the candidates' accounts, x3_ring_need the block's ring
// slots and seen entries in two rounds, x3_ring_sync a step of the general
// segment's slots at a time). A cold cache's account fills past
// X3_FILL_SS a candidate are a one-time cost the selection does not learn
// (x3_once_us); the ring and seen fills are the block's own work.
//
// TL_XE3_CANARY=1 skips the general segment's refresh (x3_after), so a
// mixed load's chain must differ; TL_XE3_CANARY=2 skips reading the
// candidates' seen entries (x3_ring_need), so a replay of a transaction the
// cache never saw runs hot and the chain must differ; TL_XE3_CANARY=3 mints
// the clean-genesis token without its check (x3_gclean), so a genesis's
// seen entry outside the ring is missed and the chain must differ;
// TL_XE3_CANARY=4 mints the expired-genesis token and takes its block-time
// bound without their checks (x3_gexp, x3_gx_cov), the same
// (tests/node/xe_x3/run.sh).
//
// The clean-genesis token (GenesisClean, x3_gclean): on a chain whose
// genesis held no NonceManager storage, x3_ring_need reads nothing while
// every ring slot that may hold a hash is held this epoch, and holds a slot
// the ring has not reached as empty without reading it (docs/engine/
// xe_x3.md "When the reads are skipped"). The expired-genesis token
// (GenesisExpired, x3_gexp): on a chain whose genesis seen values are all
// at or below a time before its blocks (a state-bloat dump's full ring),
// an epoch that holds every slot written since genesis reads no seen
// entry, only the ring slots (docs/engine/xe_x3.md "The expired-genesis
// token").

use std::bytes;

@deterministic;

const X3_AR = 128;                 // an account's cache record
const X3_ARB = 268435456;          // XI_MAX * X3_AR
const X3_AFE = 0;                  // the epoch its facts (flags byte) were filled in, 0 none
const X3_ABE = 8;                  // + 8 t: the epoch its balance in token t was filled in
const X3_ADS = 40;                 // + 8 t: the block serial that listed the cell as written
const X3_ARM = 72;                 // 1: its keys are in the reverse map
const X3_AUE = 80;                 // the epoch user_tokens[account] was read in (0 none)
const X3_AUN = 88;                 // 1: it was nonzero (a stored fee token preference)
const X3_APF = 96;                 // the prefetch pass that last queued its keys << 8 | the keys queued (x3_pf_acc)
const X3_TS = 256;                 // per position of the hot segment
const X3_TSB = 16777216;            // PR_MAXTX * X3_TS
const X3_TOLD = 0;                 // the ring slot's hash before the transaction (the one it evicts)
const X3_TRK = 32;                 // the ring slot's key
const X3_TOK = 64;                 // the evicted hash's seen key
const X3_TEXP = 96;                // exp[pos] before
const X3_TPOS = 104;               // the ring position
const X3_TFL = 112;                // 1: the slot held a hash (x3_ring_need: what it reads for the slot)
const X3_TCF = 120;                // x3_ring_need: 1 the candidate's seen entry read (into X3_TSTR)
const X3_TPRE = 128;               // a keccak preimage (64)
const X3_TSTR = 192;               // the trie key of its seen entry's slot (keccak256 of the seen key)
const X3_TRTR = 224;               // the trie key of its ring slot (when the slot was empty: a new record)
const X3_RESB = 524288;            // PR_MAXTX * XE_RES: the result cells
const X3_RMN = 16777216;           // reverse map cells at most: a slot key -> account index + 1 (u32), 8 per account of the cap (xi_cap: three keys an account, load <= 3/8)
const X3_RMB = 67108864;           // X3_RMN * 4: mapped whole, touched only in the first 8 x xi_cap() cells (x3_rmask)
const X3_DLN = 98304;              // dirty cells a block (3 a transaction)
const X3_DLB = 786432;             // X3_DLN * 8
const X3_SB = 512;
const X3_SV = 0;                   // scratch: a value
const X3_SK = 32;                  // a zero word
const X3_SA = 64;                  // an address (20)
const X3_SK2 = 96;                 // a slot key (32)
const X3_SP = 128;                 // a preimage (64)
const X3_SACC = 192;               // an account's balance and code hash (64)
const X3_SCN = 256;                // the coinbase, pad32
const X3_SKP = 288;                // the ring pointer's key
const X3_SCH = 320;                // the rest unused
const X3_U32 = 4294967295;
const X3_RCH = 4096;               // ring slots a step of x3_ring_sync (their keys hashed XE_KB at a time, then queued and read together)
const X3_RCHS = 733;               // its steps for a whole ring: XE_RN / X3_RCH rounded up
const X3_RSB = 24000000;           // XE_RN * 8: each ring slot's fill epoch (x3_rsl)
const X3_HLB = 12000000;           // XE_RN * 4: the slots held this epoch, in the order they were (u32: x3_hold)
const X3_HLD = 750000;             // a drop deletes the cells of at most this many held slots' hashes, else empties the table
const X3_HDB = 48000000;           // XE_RN * 16: per ring slot, its record in the node state and the seen record of the hash it holds (x3_hdl)
const X3_R3E_N = 4096;             // the segment's writes between its streams to r3 (x3_r3_tick)
const X3_FILL_SS = 200;            // us a candidate: cold fills up to this are a block's own work, past it a cache filled from nothing (x3_once_us)
// xe's verify (src-tl/xe/xe_x3v.tl): a peer's block's leading hot run on
// the kernel. Its records and raw bytes are arenas of their own, a ref being
// the block position (x3_srec, x3_sraw), never the pipeline's slab
const X3_VRB = 16777216;            // PR_MAXTX * XR_SZ: the block's records
const X3_VWB = 33554432;           // PR_MAXTX * XSV_RAWC: their raw bytes
var x3_vm: u64;                    // 1: x3's records are a peer block's (xe_vfy_begin to xe_vfy_end)
// A peer block's records and raw bytes: one MAP_SHARED mapping each, made
// at startup (xe_x4.tl x4k_pre) so helpers forked later (xe_pw) read the
// same bytes, else at their first use; no allocation on the block path,
// untouched pages cost nothing.
var x3_vrec_p: u64;
var x3_vraw_p: u64;
var x3_vskip: u64;                 // xe_hot_skip: the block's leading transactions xe_hot_put wrote (verifying)
// TL_SVER's streamed verify (xe_x3v.tl xe_sv_*): a stream's chunks run
// (On: xe_sv_begin to xe_sv_end or xe_sv_abort), and xe_hot_put then
// writes the chunk at positions x3s_k0 .. x3_h, its receipts' gas from x3s_cum.
machine X3sOn {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var x3s_on: X3sOn;
var x3s_k0: u64;
var x3s_cum: u64;

var x3_k2: [u8; 16] = "TL_XE3_ARRIVAL=";
var x3_k3: [u8; 16] = "TL_XE3_NOR3E=";
var x3_k4: [u8; 16] = "TL_XE3_R3E_N=";
// TL_XE3_COLD=<k> (a test knob: tests/node/xe_x3's gpf input): the first k
// proposals run with x3 off, as before T12, so blocks write the node's
// ring before the cache's first epoch
var x3_k5: [u8; 16] = "TL_XE3_COLD=";
var x3_coldn: u64;
var x3_coldk: u64;
var x3_arr: u64;                   // TL_XE3_ARRIVAL=1: the block in arrival order, the hot segment its leading run

// x3_why's reasons, one per transaction of a block that the kernel did not
// run (x3_rsn per selection position, 0: it did): 1 TL_XE=3 off for the
// block (the fork, a zone, TL_PAR workers), 2 no hot segment (no cache this
// proposal, or no candidate); the record (x3_walk, x3_prep): 60 its raw
// bytes' length, 61 not a 0x76 transaction, 62 the walk refused it, 63 not
// the hot shape (xfe_t76's: a fee token other than pathUSD, a fee payer,
// an access or authorization list, a virtual recipient, ...), 64 not a
// transfer or transferWithMemo, 65 its signature, 66 no sender (recovery
// failed), 67 the account index or token ids full; 70 the fee token's side
// unread (xe_fee), 71 a cell the state did not answer, 72 a stored fee
// token preference; the kernel (xe_nb.tl xe_kwhy's codes): 51 a revert,
// 52-57 invalid (price, gas, time, fee, replay, the ring full), 100 + an
// XeStat.Slow case (106-109 the fee part, 110-115 the call's configs and flags,
// 116-118 TIP-1060 credits and overflow, 119 gas); 80 after a gas cut (back
// to the queue), 90 after the segment ended (TL_XE3_ARRIVAL=1).
const X3_WN = 128;
const X3_W_OFF = 1;
const X3_W_CACHE = 2;
const X3_W_RAW = 60;
const X3_W_TYPE = 61;
const X3_W_WALK = 62;
const X3_W_SHAPE = 63;
const X3_W_KIND = 64;
const X3_W_SIG = 65;
const X3_W_SENDER = 66;
const X3_W_IDX = 67;
const X3_W_FEE = 70;
const X3_W_READ = 71;
const X3_W_UTOK = 72;
const X3_W_CUT = 80;
const X3_W_AFTER = 90;
var x3_rsn: [u64; 65536];           // per selection position (PR_MAXTX)
var x3_cand: [u64; 65536];         // the candidates' positions, then the hot segment's
var x3_rkp: [u64; 65536];          // x3_ring_need: 1 + the ring position whose slot key x3_tsp(j) + X3_TRK holds (0: none); x3_keys skips hashing it again
var x3_okp: [u64; 65536];          // x3_ring_need: 1 + the ring position whose hash's seen key x3_tsp(j) + X3_TOK holds (0: none); x3_keys skips hashing it again
var x3_hdm_p: u64;
// x3_ring_need's record guesses for slots with no handle yet (the first
// pass over the ring after a start: no read or write has left one): the
// node state's records stay where they were made, and a ring loaded or
// written in order makes slot p + 1's record a fixed stride after slot p's
// and its hash's seen record a fixed offset from the slot's. Once two
// strides (offsets) in a row agree, the next slot's record (seen record)
// is offered as the read's handle, which the state checks (st_hint_slot:
// a guess that is not that slot's record only costs the line it read);
// xn_guess_on() 0 (a backend whose handles are not records) never guesses.
var x3_gr: u64;                    // the last slot record read (0: none)
var x3_gj: u64;                    // its candidate index in this x3_ring_need
var x3_gs: u64;                    // the last stride between consecutive slots' records
var x3_gok: u64;                   // 1: the last two strides agreed (guess)
var x3_go: u64;                    // the last offset from a slot's record to its hash's seen record
var x3_gook: u64;                  // 1: the last two offsets agreed (guess)
var x3_gn: u64;                    // guesses offered (run total)
var x3_gh: u64;                    // guesses right
var x3_rtmp: [u8; 262144];         // the selection's refs while x3_order reorders them (XPP_REFB)
var x3_lwhy: [u64; 128];           // this proposal's reasons
var x3_twhy: [u64; 128];           // the run's
machine X3Ready {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var x3_ready: X3Ready;
var x3_rsm_p: u64;
var x3_hlm_p: u64;
var x3_hln: u64;                   // slots held this epoch (x3_hold)
var x3_accm_p: u64;
var x3_tsm_p: u64;
var x3_rmm_p: u64;
var x3_rmask: u64;                 // the reverse map's used cells - 1: 8 x xi_cap() - 1
var x3_dlm_p: u64;
var x3_sbm_p: u64;
var x3_resm_p: u64;
var x3_tmpm_p: u64;                // XR_SZ: a record decoded

// The cache.
var x3_ep: u64;                    // the fill epoch (1 after the first fill)
var x3_valid: u64;                 // 1: the arenas reflect the post-state of block x3_tag
var x3_tag: [u8; 32];
// Live: this proposal or verify keeps the cache (x3_hot or x3v_hot to the
// seal); any step that cannot keep it drops it (* -> Off).
machine X3Live {
    Off, Live = 1;
    Off -> Live;
    * -> Off;
}
var x3_live: X3Live;
var x3_ser: u64;                   // block serial (dirty marks)
var x3_fk: Fork;                   // the Tempo fork the cache's facts were read under (a change drops it)

// The proposal.
var x3_m: u64;                     // hot candidates
var x3_h: u64;                     // the hot segment's transactions
var x3_cut: u64;                   // 1: the block ended in it (gas)
var x3_gas: Gas;                   // its gas
var x3_now: u64;
var x3_bf: u64;
var x3_gl: u64;
var x3_ptr0: u64;
var x3_ptr1: u64;
@range(X3_DLN) var x3_dn: u64;     // dirty cells listed (x3_dirty halts before it passes X3_DLN)
var x3_fu: [u64; 4];               // per fee token: 1 the segment paid in it
// Armed: the next import's xe_hot_put writes the segment (one-shot: it
// disarms; x3_arm_off and the seal disarm too). Armed -> Armed: an arm
// whose import never reached xe_hot_put (xpp_exec_once's retry) arms again.
machine X3Arm {
    Off, Armed = 1;
    Off -> Armed;
    Armed -> Armed;
    * -> Off;
}
var x3_arm: X3Arm;
var x3_hb: u64;                    // xe_hot_base: the receipts xe_hot_put put
var x3_jm: u64;                    // the journal's length after the segment's writes
// Set: xe_hot_put ran in the last execution (the journal's mark x3_jm).
machine X3Jset {
    Off, Set = 1;
    Off -> Set;
    * -> Off;
}
var x3_jset: X3Jset;
var x3_r3e: u64;                   // 1: the segment's records go to r3 at once (xe_hot_put; TL_XE3_NOR3E=1: at the root, as before)
var x3_r3n: u64;                   // with x3_r3e: they go every that many writes while the segment is written (x3_r3_tick; TL_XE3_R3E_N, default X3_R3E_N)
var x3_r3c: u64;                   // writes since the last of them

// Counters: the last proposal's, then totals.
var x3_l_hot: u64;
var x3_l_gen: u64;
var x3_l_fill: u64;
var x3_l_inv: u64;
var x3_l_ring: u64;
var x3_l_pus: u64;                 // us: the records' completion (walk, sender recovery, hashes)
var x3_l_fus: u64;                 // us: fill (the records' completion and the cold cells), kernel, emit, general
var x3_l_kus: u64;
var x3_l_eus: u64;
var x3_l_rus: u64;                 // us: emit's receipts (in x3_l_eus)
// receipt bloom parts x3_tail leaves for x3_bl_or: template x3_tj
// (xe_bltp's, odd with a memo), the sender's and recipient's bits, the memo's
var x3_tj: u64;
var x3_tms: u64;
var x3_tmr: u64;
var x3_tmm: u64;
var x3_bor: [u64; 32];             // the epoch template j was last ORed into the block's bloom
var x3_bor_ep: u64;                // a block's receipts loop's epoch (bumped at key 0)
var x3_rtw: u64;                   // bit 0: xe_rt holds a tail x3_tail encoded, bit 1: xe_rt2 (xsl_htail's warm path)
var x3_l_xus: u64;                 // us: the execution's rest (x3_done): exe less fill, kernel, emit and roots
var x3_l_rfus: u64;                // us: the ring and seen fills (x3_ring_need) and drops (x3_drop) of this proposal
var x3_l_rfn: u64;                 // the node reads they made (ring slots, seen entries)
var x3_l_t2: u64;                  // the clock when x3_hot ended (0: the first import's start taken)
var x3_l_aus: u64;                 // us: from x3_hot's end to the first import's start (the general block's assembly and decode)
var x3_l_ius: u64;                 // us: the imports (every round's imp_execute, with emit and roots)
var x3_l_afus: u64;                // us: x3_after (the cache's catch-up)
var x3_l_r3s0: u64;                // r3's streaming and wait us (xn_r3_us) at x3_hot's start
var x3_l_r3w0: u64;
var x3_l_r3s: u64;                 // us: of this proposal's roots, r3's streaming and its wait
var x3_l_r3w: u64;
var x3_l_once: u64;                // us: its one-time costs, which the selection does not learn (x3_once_us)
var x3_l_pfq: u64;                 // keys queued for prefetch (xn_pf, xn_pf_acct)
var x3_pfs: u64;                   // prefetch passes (X3_APF's serial)
var x3_u_rf: u64;                  // the run's ring-fill us
var x3_n_rfn: u64;                 // the run's ring-fill reads
var x3_u_once: u64;
var x3_n_pfq: u64;
var x3_n_hot: u64;
var x3_n_gen: u64;
var x3_n_fill: u64;
var x3_n_inv: u64;
var x3_n_drop: u64;
var x3_n_keep: u64;                // blocks the cache followed without a hot segment (x3_keep0, xe_x3v.tl x3v_keep)
var x3_n_ep: u64;                  // epochs (the first one, then the drops')
var x3_n_cov: u64;                 // x3_ring_need calls that read nothing (the ring covered: x3_ring_cov)
var x3_n_esk: u64;                 // ring slots held as empty without a read (x3_et)
var x3_n_rev: u64;
var x3_n_cut: u64;
var x3_n_ring: u64;                // ring slots caught up from general transactions
var x3_n_blk: u64;                 // proposals with a hot segment
var x3_u_prep: u64;
var x3_u_fill: u64;
var x3_u_k: u64;
var x3_u_e: u64;
var x3_u_r: u64;
var x3_u_x: u64;                   // the executions' us (xe_exec_run's clock)
var x3_u_rest: u64;                // the executions' rests (x3_l_xus) in all
var x3_u_xblk: u64;                // executions x3_done counted

// ---- memory --------------------------------------------------------------------

@span(return, X3_ARB) fn x3_accm() -> u64 {
    if x3_accm_p == 0 {
        x3_accm_p = nd_mmap(X3_ARB);
        nd_pool_note(x3_accm_p, X3_ARB, ND_P_X3_ACCM_P);
    }
    if x3_accm_p == 0 { exit(99); }
    return x3_accm_p;
}

@span(return, X3_TSB) fn x3_tsm() -> u64 {
    if x3_tsm_p == 0 {
        x3_tsm_p = nd_mmap(X3_TSB);
    }
    if x3_tsm_p == 0 { exit(99); }
    return x3_tsm_p;
}

@span(return, X3_RMB) fn x3_rmm() -> u64 {
    if x3_rmm_p == 0 {
        x3_rmm_p = nd_mmap(X3_RMB);
    }
    if x3_rmm_p == 0 { exit(99); }
    return x3_rmm_p;
}

@span(return, X3_RSB) fn x3_rsm() -> u64 {
    if x3_rsm_p == 0 {
        x3_rsm_p = nd_mmap(X3_RSB);
    }
    if x3_rsm_p == 0 { exit(99); }
    return x3_rsm_p;
}

// Ring slot p's fill epoch: x3_ep when the cache holds the node's hash for
// it this epoch (x3_ring_need, x3_ring_sync, the kernel's writes); every
// seen cell names a slot so held.
@span(return, 8) @pre(p < XE_RN) fn x3_rsl(p: u64) -> u64 {
    return mem_sl(x3_rsm(), X3_RSB, 8 * p, 8);
}

@span(return, X3_HDB) fn x3_hdm() -> u64 {
    if x3_hdm_p == 0 {
        x3_hdm_p = nd_mmap(X3_HDB);
    }
    if x3_hdm_p == 0 { exit(99); }
    return x3_hdm_p;
}

// Ring slot p's record handles (xe_nst.tl's: what a read found or a write
// left, offered to the next read or write of the same slot, which checks
// it and looks the slot up when it is stale, so a stale one is only
// slower): + 0 the slot's record, + 8 the seen record of the hash the
// slot held when it was last read or written. Kept across epochs (a drop
// changes nothing the node holds), 0 for none.
@span(return, 16) @pre(p < XE_RN) fn x3_hdl(p: u64) -> u64 {
    return mem_sl(x3_hdm(), X3_HDB, 16 * p, 16);
}

@span(return, X3_HLB) fn x3_hlm() -> u64 {
    if x3_hlm_p == 0 {
        x3_hlm_p = nd_mmap(X3_HLB);
    }
    if x3_hlm_p == 0 { exit(99); }
    return x3_hlm_p;
}

// Ring slot p held from here this epoch (it holds the node's hash): its
// epoch x3_ep, and p listed for the next drop (x3_drop), once an epoch.
@pre(p < XE_RN) fn x3_hold(p: u64) -> u64 {
    let sl = x3_rsl(p);
    if load64(sl) == x3_ep {
        return 0;
    }
    store64(sl, x3_ep);
    let n = x3_hln;
    if n < XE_RN {
        xe_st32(mem_sl(x3_hlm(), X3_HLB, 4 * n, 4), p);
    }
    x3_hln = wadd(n, 1);
    return 0;
}

@span(return, X3_DLB) fn x3_dlm() -> u64 {
    if x3_dlm_p == 0 {
        x3_dlm_p = nd_mmap(X3_DLB);
    }
    if x3_dlm_p == 0 { exit(99); }
    return x3_dlm_p;
}

@span(return, X3_SB) fn x3_sbm() -> u64 {
    if x3_sbm_p == 0 {
        x3_sbm_p = nd_alloc(X3_SB);
    }
    if x3_sbm_p == 0 { exit(99); }
    return x3_sbm_p;
}

@span(return, X3_RESB) fn x3_resm() -> u64 {
    if x3_resm_p == 0 {
        x3_resm_p = nd_mmap(X3_RESB);
    }
    if x3_resm_p == 0 { exit(99); }
    return x3_resm_p;
}

@span(return, XR_SZ) fn x3_tmpm() -> u64 {
    if x3_tmpm_p == 0 {
        x3_tmpm_p = nd_alloc(XR_SZ);
    }
    if x3_tmpm_p == 0 { exit(99); }
    return x3_tmpm_p;
}

// The walks' staging (XE_KB slots): signing payloads, signatures and
// hashes (xe_fe.tl's XFS_* layout), keccak256_many's arrays.
const X3_STPB = 540672;            // XE_KB * XFE_PBS
const X3_STSB = 65536;             // XE_KB * XFE_SLS
var x3_stpb_p: u64;
var x3_stsl_p: u64;
var x3_sref: [u64; 256];
var x3_spn: [u64; 256];            // the signing payload's length, 0: nothing to hash
var x3_spar: [u64; 256];
var x3_sq: [u64; 256];             // the recovery's queue position
var x3_src: [u64; 256];            // 1: its replay hash and seen key came from the replay cache (pass 4)
var x3_swk: [u64; 256];            // 1: its walk is the lanes' (xq_stage stages its raw bytes, x3_wpre)
var x3_swn: [u64; 256];            // its raw length then
var x3_sadm: [u64; 256];           // 1: admission completed the record (x3_adm): only its indexes and columns are due

// Record x completed by xe's admission (TL_XE_SRC=1, src-tl/xe/xe_in.tl:
// a ref of admission's pool, xe_src_adm.tl) as the kernel's shape: its
// hot fields from xe_fe.tl's walk (xfe_t76 with the fee token pathUSD
// named), its sender recovered and its replay hash and seen key hashed by
// the front workers (xe_fe_batch_seen, the same keccaks as x3_prep's), a
// transfer or transferWithMemo. 1 when so: x3_prep then skips its walk,
// recovery and hashes; admission's indexes and columns (its account
// index's, xe_aix.tl, and xe_adm_tcol's) are the kernel's (xe_idx.tl
// xi_ax), so they are kept, unless xi_init ran before the index opened
// (then xi's are mapped as for the v0 feed). A transferWithMemo's memo
// must be where its flags say (xe_seal.tl xsl_memo_at, in raw ref's bytes), else
// x3_prep walks it again.
@span(x, XR_SZ) fn x3_adm(x: u64, ref: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            let f = xr_flags(x);
            let kind = (f >> XR_K_SHIFT) & 15;
            if (f & 7) == 7 && kind == XR_K_TRANSFER {
                return 1;
            }
            if (f & 7) == 7 && kind == XR_K_MEMO {
                let n = xr_raw_len(x);
                if n <= XSV_RAWC && xsl_memo_at(x, x3_sraw(ref, n), n) != 0 {
                    return 1;
                }
            }
        }
    }
    return 0;
}

@pre(c < XE_KB) @span(return, XFE_PBS) fn x3_stpb(c: u64) -> u64 {
    if x3_stpb_p == 0 {
        x3_stpb_p = nd_mmap(X3_STPB);
    }
    if x3_stpb_p == 0 { exit(99); }
    return mem_sl(x3_stpb_p, X3_STPB, XFE_PBS * c, XFE_PBS);
}

@pre(c < XE_KB) @span(return, XFE_SLS) fn x3_stsl(c: u64) -> u64 {
    if x3_stsl_p == 0 {
        x3_stsl_p = nd_mmap(X3_STSB);
    }
    if x3_stsl_p == 0 { exit(99); }
    return mem_sl(x3_stsl_p, X3_STSB, XFE_SLS * c, XFE_SLS);
}

@span(return, XE_KAB) fn x3_kam() -> u64 {
    return xe_kam();
}

// Account i's cache record.
@span(return, X3_AR) @pre(i < XI_MAX) fn x3_ar(i: u64) -> u64 {
    return mem_sl(x3_accm(), X3_ARB, X3_AR * i, X3_AR);
}

// Hot position i's scratch and result cell.
// x3_ring_sync's scratch lines (X3_RCH, private): not x3_tsp's, which
// TL_XE_S's state process may still read for the last hot post
// (xe_x4.tl x4s_*) when the general segment's ring slots are caught up.
var x3_ysm: [u8; 1048576];         // X3_TS * X3_RCH
@span(return, X3_TS) @pre(i < X3_RCH) fn x3_ysp(i: u64) -> u64 {
    return mem_sl(bufaddr(x3_ysm), X3_TS * X3_RCH, X3_TS * i, X3_TS);
}

@insns(40) @span(return, X3_TS) @pre(i < PR_MAXTX) fn x3_tsp(i: u64) -> u64 {
    return mem_sl(x3_tsm(), X3_TSB, X3_TS * i, X3_TS);
}

// TL_X3_HKR=1 over disk3 (xe_nst_d3.tl xn_hk_on): the trie keys
// (keccak256 of the 32-byte slot key) of the slots x3_ring_need reads,
// hashed in its batches and hinted to the state at each read (xn_hk_hint,
// store/mpt.tl st_hk_hint), so a read the record table misses is answered
// without hashing the key again (state_disk3_hot.tl d3h_answer1).
// x3_hkr[j]: the key position j's round reads (X3_TRK, or X3_TOK); x3_hkc[j]:
// candidate j's seen key's (XR_SEEN).
var x3_hkr: [u8; 1048576];
var x3_hkc: [u8; 1048576];
var x3_n_stk: u64;                 // seen trie keys x3_keys_at took from the lanes (x3_stk)
var x3_n_hk: u64;                   // trie keys hashed for read hints, in all (XP line's x3_hk)
@span(return, 32) @pre(i < PR_MAXTX) fn x3_hkrp(i: u64) -> u64 {
    return mem_sl(bufaddr(x3_hkr), 1048576, 32 * i, 32);
}
@span(return, 32) @pre(i < PR_MAXTX) fn x3_hkcp(i: u64) -> u64 {
    return mem_sl(bufaddr(x3_hkc), 1048576, 32 * i, 32);
}

// Round 1's trie keys: each position's slot key (X3_TFL 1) or its held
// hash's seen key (2), and each candidate's seen key (X3_TCF 1), in
// keccak256_many batches. TL_XE3_CANARY=5 (test builds): every one off by
// a byte, which TL_D3H_CHECK=1 must catch at the first it takes.
fn x3_hk_r1_at(j0: u64, nc: u64) -> u64 {
    let kb = 0;
    let j = j0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        let x = x3_tsp(j);
        let fl = load64(x + X3_TFL);
        if fl == 1 || fl == 2 {
            let k = x + X3_TRK;
            if fl == 2 {
                k = x + X3_TOK;
            }
            xe_kput(kb, k, 32, x3_hkrp(j));
            kb = kb + 1;
            x3_n_hk = wadd(x3_n_hk, 1);
        }
        if kb >= XE_KB {
            xe_kmany(XE_KB);
            kb = 0;
        }
        let pk = x3_cand[j];
        if load64(x + X3_TCF) == 1 && pk < PR_MAXTX {
            xe_kput(kb, x3_rec(pk) + XR_SEEN, 32, x3_hkcp(j));
            kb = kb + 1;
            x3_n_hk = wadd(x3_n_hk, 1);
        }
        if kb >= XE_KB {
            xe_kmany(XE_KB);
            kb = 0;
        }
        j = j + 1;
    }
    if kb <= XE_KB {
        xe_kmany(kb);
    }
    if tcx_x3() == 5 {
        let jx = j0;
        while jx < nc && jx < PR_MAXTX fuel PR_MAXTX {
            let c = x3_hkrp(jx);
            store8(c, load8(c) ^ 1);
            let cc = x3_hkcp(jx);
            store8(cc, load8(cc) ^ 1);
            jx = jx + 1;
        }
    }
    return 0;
}

// Round 2's: the seen keys of the hashes round 1's slots held (X3_TFL 3).
fn x3_hk_r2_at(j0: u64, nc: u64) -> u64 {
    let kb = 0;
    let j = j0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        let x = x3_tsp(j);
        if load64(x + X3_TFL) == 3 {
            xe_kput(kb, x + X3_TOK, 32, x3_hkrp(j));
            kb = kb + 1;
            x3_n_hk = wadd(x3_n_hk, 1);
        }
        if kb >= XE_KB {
            xe_kmany(XE_KB);
            kb = 0;
        }
        j = j + 1;
    }
    if kb <= XE_KB {
        xe_kmany(kb);
    }
    return 0;
}

@insns(48) @span(return, XE_RES) @pre(i < PR_MAXTX) fn x3_cell(i: u64) -> u64 {
    return mem_sl(x3_resm(), X3_RESB, XE_RES * i, XE_RES);
}

@span(return, 32) @pre(o < X3_SCH) fn x3_s(o: u64) -> u64 {
    return mem_sl(x3_sbm(), X3_SB, o, 32);
}

// The two mappings, once (xe_glue.tl's startup mappings, before any fork).
fn x3_vmap() -> u64 {
    if x3_vrec_p == 0 {
        x3_vrec_p = nd_mmap_shared(X3_VRB);
    }
    if x3_vraw_p == 0 {
        x3_vraw_p = nd_mmap_shared(X3_VWB);
    }
    return 0;
}

// Each mapped private at its first use when x3_vmap did not run (a build
// without xe_glue.tl's xpv_init: the offline builder, refck_x3; no helpers
// read them there). xpv_init calls both right after x3_vmap, so the
// validator's block path never maps.
@span(return, X3_VRB) fn x3_vrecm() -> u64 {
    if x3_vrec_p == 0 {
        x3_vrec_p = nd_mmap(X3_VRB);
    }
    if x3_vrec_p == 0 { exit(99); }
    return x3_vrec_p;
}

@span(return, X3_VWB) fn x3_vrawm() -> u64 {
    if x3_vraw_p == 0 {
        x3_vraw_p = nd_mmap(X3_VWB);
    }
    if x3_vraw_p == 0 { exit(99); }
    return x3_vraw_p;
}

// Ref r's record: the pipeline's (xe_src.tl), or verifying a peer's block
// (x3_vm), block position r's.
@span(return, XR_SZ) fn x3_srec(r: u64) -> u64 {
    if x3_vm == 1 {
        return mem_sl(x3_vrecm(), X3_VRB, wmul(XR_SZ, r), XR_SZ);
    }
    return xe_src_rec(r);
}

// Ref r's raw bytes, the first n (n <= XSV_RAWC: x3_walk and the memo's
// keys check it first).
@pre(n <= XSV_RAWC) @span(return, n) fn x3_sraw(r: u64, n: u64) -> u64 {
    if x3_vm == 1 {
        return mem_sl(x3_vrawm(), X3_VWB, wmul(XSV_RAWC, r), n);
    }
    return xe_src_raw(r, n);
}

// The ref at block position k: the selection's (xpp_refs), or k itself
// verifying a peer's block.
fn x3_ref(k: u64) -> u64 {
    if x3_vm == 1 {
        return k;
    }
    return xpp_ref(k);
}

// The record at block position k of the selection (xpp_refs), or of the
// peer's block being verified.
@insns(110) @span(return, XR_SZ) fn x3_rec(k: u64) -> u64 {
    if k >= PR_MAXTX {
        rt_fatal(98);
    }
    if x3_vm == 1 {
        return mem_sl(x3_vrecm(), X3_VRB, XR_SZ * k, XR_SZ);
    }
    return xe_src_rec(xpp_ref(k));
}

fn x3_init() -> u64 {
    if x3_ready == X3Ready.Ready {
        return 0;
    }
    x3_ready = X3Ready.Ready;
    x3_arr = 0;
    if xe_getenv(bufaddr(x3_k2), 15) == 1 {
        x3_arr = 1;
    }
    x3_r3e = 1;
    if xe_getenv(bufaddr(x3_k3), 13) == 1 {
        x3_r3e = 0;
    }
    x3_r3n = xe_getenv(bufaddr(x3_k4), 13);
    if x3_r3n == 0 {
        x3_r3n = X3_R3E_N;
    }
    x3_coldn = xe_getenv(bufaddr(x3_k5), 12);
    x3_ep = 0;
    x3_valid = 0;
    let s = x3_sbm();
    hd_zero(s, X3_SB);
    hd_u64_32(mem_sl(s, X3_SB, X3_SKP, 32), HD_RING_PTR);
    return 0;
}

// ---- the record --------------------------------------------------------------

// The leader's mark on a record: 0 not looked at, else (hardfork + 1) <<
// 16 | its reason << 8 (x3_why's code when it is not the kernel's shape) |
// X3_MNOFT when it names no fee token | 1 not the kernel's shape, or 2
// completed for the kernel under that hardfork. Kept beside the slab, never
// in the record (admission owns the slab; the record's last word is
// XR_SEEN_KID or a general record's slot): X3_MKN cells of X3_MKC bytes, one
// per ref of xe_src.tl's slab (the record's index there), each the
// arrival it was set for (the record's XR_POS and first XR_HASH word: a
// ref reused by another arrival reads 0) and the mark.
const X3_MNOFT = 16;
const X3_MKN = 131072;             // xe_src.tl's XSV_N
const X3_MKT = 196608;             // X3_MKN, then PR_MAXTX cells for the verify records (x3_vrecm)
const X3_MKC = 24;                 // XR_POS, XR_HASH's first word, the mark
const X3_MKB = 4718592;            // X3_MKT * X3_MKC
const X3_MKA = 418078720;          // X3_MKB + X3_SRB + X3_KSB: the marks, x3_srm's tables, then x3_ksm's cells, one mapping
var x3_mkm_p: u64;

@span(return, X3_MKA) fn x3_mka() -> u64 {
    if x3_mkm_p == 0 {
        x3_mkm_p = nd_mmap(X3_MKA);
    }
    if x3_mkm_p == 0 { exit(99); }
    return x3_mkm_p;
}

@span(return, X3_MKB) fn x3_mkm() -> u64 {
    return mem_sl(x3_mka(), X3_MKA, 0, X3_MKB);
}

// Record x's seen key and that key's trie key (keccak256), as the recovery
// lanes hashed them (xe_rl.tl xrl_tkout, written at xq_flush0): one
// 64-byte cell beside each mark cell (x3_stc of x3_mki's index). x3_keys_at
// takes the trie key only while the cell's key is the record's XR_SEEN, and
// hashes it itself otherwise.
const X3_STB = 10485760;           // X3_MKT * 64
const X3_SRB = 29360128;           // X3_STB + X3_RKB: this table and the ring key window below (in x3_mka's mapping after the marks)
@span(return, X3_SRB) fn x3_srm() -> u64 {
    return mem_sl(x3_mka(), X3_MKA, X3_MKB, X3_SRB);
}

@span(return, X3_STB) fn x3_stm() -> u64 {
    return mem_sl(x3_srm(), X3_SRB, 0, X3_STB);
}

@span(return, 64) @pre(i < X3_MKT) fn x3_stc(i: u64) -> u64 {
    return mem_sl(x3_stm(), X3_STB, 64 * i, 64);
}

// Ring slot keys ahead of the ring pointer: each recovery round (xe_rl.tl)
// also hashes one slot key keccak256(u(pos) . u(2)) and its trie key an
// entry, for the positions after the last round's (x3_rkf), while they
// stay less than X3_RKW - EB_MAX ahead of the pointer; its join keeps them
// here (x3_rk_take), cell pos mod X3_RKW: the position + 1, the key, the
// trie key. x3_keys_at takes a slot's keys from its cell while the cell
// names that position, and hashes them itself otherwise.
const X3_RKW = 262144;
const X3_RKC = 72;
const X3_RKB = 18874368;           // X3_RKW * X3_RKC
var x3_rkf: u64;                   // the next position a round hashes + 1 (0: none yet)
var x3_n_rkt: u64;                 // ring slot keys x3_keys_at took from the cells
@span(return, X3_RKB) fn x3_rkm() -> u64 {
    return mem_sl(x3_srm(), X3_SRB, X3_STB, X3_RKB);
}

@span(return, X3_RKC) @pre(i < X3_RKW) fn x3_rkc(i: u64) -> u64 {
    return mem_sl(x3_rkm(), X3_RKB, X3_RKC * i, X3_RKC);
}

// Each ring slot's keys by position, kept by x3_keys_at for the slot's
// next turn (XE_RN positions later): cell p (X3_KSC bytes) the hash the
// block wrote there (its XR_REPLAY) and that hash's seen key (its XR_SEEN,
// keccak256(hash . u(HD_SEEN))), the slot key keccak256(u(p) . u(HD_RING)),
// p + 1 once that key is set. Each cell holds only a hash with its own seen
// key and a position with its own slot key, so x3_keys_at takes the evicted
// hash's seen key while the cell's hash is X3_TOLD, the slot key while the
// cell names p, and hashes them itself otherwise.
const X3_KSC = 128;
const X3_KSB = 384000000;          // XE_RN * X3_KSC (in x3_mka's mapping after x3_srm's tables)
@span(return, X3_KSB) fn x3_ksm() -> u64 {
    return mem_sl(x3_mka(), X3_MKA, X3_MKB + X3_SRB, X3_KSB);
}

@span(return, X3_KSC) @pre(p < XE_RN) fn x3_ksc(p: u64) -> u64 {
    return mem_sl(x3_ksm(), X3_KSB, X3_KSC * p, X3_KSC);
}

// The next round's first ring position + 1 over its n entries (x3_rkf
// then n further), 0 when that would run X3_RKW - EB_MAX or more ahead
// of the pointer. A frontier behind the pointer (or further ahead than a
// window: a pointer that moved back) starts again at the pointer.
fn x3_rk_next(n: u64) -> u64 {
    if n == 0 || n > EB_MAX {
        return 0;
    }
    let p = load64(xe_misc() + XM_PTR);
    if p >= XE_RN {
        return 0;
    }
    let f = x3_rkf;
    if f == 0 || f > XE_RN {
        f = p + 1;
    }
    let ahead = f - 1;
    if ahead >= p {
        ahead = ahead - p;
    } else {
        ahead = ahead + XE_RN - p;
    }
    if ahead > X3_RKW {
        f = p + 1;
        ahead = 0;
    }
    if ahead + n > X3_RKW - EB_MAX {
        return 0;
    }
    let nf = f - 1 + n;
    if nf >= XE_RN {
        nf = nf - XE_RN;
    }
    x3_rkf = nf + 1;
    return f;
}

// Round (bank b)'s ring keys into the cells: entry e's for position
// (rp - 1 + e) mod XE_RN; nothing for rp 0.
@span(sh, XRL_SH) @pre(b < 2) fn x3_rk_take(sh: u64, b: u64, rp: u64, n: u64) -> u64 {
    if rp == 0 || rp > XE_RN || n > EB_MAX {
        return 0;
    }
    let e = 0;
    let pos = rp - 1;
    while e < n && e < EB_MAX fuel EB_MAX {
        let c = x3_rkc(pos & (X3_RKW - 1));
        hd_copy(mem_sl(c, X3_RKC, 8, 64), xrl_rkout(sh, b, e), 64);
        store64(c, pos + 1);
        pos = pos + 1;
        if pos >= XE_RN {
            pos = 0;
        }
        e = e + 1;
    }
    return 0;
}

// Record x's index in the slab (its mark cell), X3_MKN + its position for
// a verify record (x3_vrecm), X3_MKT for a record outside both (it keeps
// no mark).
@span(x, XR_SZ) fn x3_mki(x: u64) -> u64 {
    // no verify records before they are mapped (x3_vrecm): x is not one
    let vb = x3_vrec_p;
    if vb != 0 && x >= vb {
        let ov = x - vb;
        let iv = ov / XR_SZ;
        if iv < PR_MAXTX && ov == XR_SZ * iv {
            return X3_MKN + iv;
        }
    }
    if xsv_slab == 0 || x < xsv_slab {
        return X3_MKT;
    }
    let o = x - xsv_slab;
    let i = o / XR_SZ;
    if i >= X3_MKN || o != XR_SZ * i {
        return X3_MKT;
    }
    return i;
}

@span(x, XR_SZ) fn x3_mark(x: u64) -> u64 {
    let i = x3_mki(x);
    if i >= X3_MKT {
        return 0;
    }
    let m = mem_sl(x3_mkm(), X3_MKB, X3_MKC * i, X3_MKC);
    if load64(m) != load64(x + XR_POS) || load64(m + 8) != load64(x + XR_HASH) {
        return 0;
    }
    return load64(m + 16);
}

@span(x, XR_SZ) fn x3_set_mark(x: u64, v: u64) -> u64 {
    let i = x3_mki(x);
    if i >= X3_MKT {
        return 0;
    }
    let m = mem_sl(x3_mkm(), X3_MKB, X3_MKC * i, X3_MKC);
    store64(m, load64(x + XR_POS));
    store64(m + 8, load64(x + XR_HASH));
    store64(m + 16, v & X3_U32);
    return 0;
}

// Record x not the kernel's shape under hardfork hf, for reason why: the
// reason, marked.
@span(x, XR_SZ) @pre(why < 256) fn x3_nohot(x: u64, hf: u64, why: u64) -> u64 {
    x3_set_mark(x, (wadd(hf, 1) << 16) | (why << 8) | 1);
    return why;
}

// Selection positions k0 .. k0 + c - 1 (c <= XE_KB, up to n) completed as
// admission leaves their records for the kernel (once a hardfork: the
// mark): the hot shape's fields from one walk of the raw bytes (xfe_t76,
// whose fee token is pathUSD or none), the sender when the record has none
// (the signing hashes in one keccak256_many, one batched recovery:
// xe_fe.tl's xe_fe_batch_recover), the replay hashes keccak256(signing
// payload || sender) and seen keys keccak256(replay hash || u(1)) in one
// keccak256_many each, the account indexes and token columns, flags hot,
// sender and admitted. Each position's reason (x3_rsn: 0 the kernel's
// shape, else x3_why's code) is set; returns c. With the lanes on, a
// batch's passes 2-5 finish while the caller walks the next one: complete
// at the batch reaching n (or a call at k0 >= n), so a caller looping
// k = k + c while k < n finds every record complete after its loop.
fn x3_prep(k0: u64, n: u64, hf: u64) -> u64 {
    if k0 >= n || n > PR_MAXTX {
        xq_flush();
        return 0;
    }
    let c = 0;
    // pass 1: the walks (the lanes' when they may run this batch: x3_wpre)
    let wl = 0;
    if srq_n == 0 && xrl_on() == 1 && xrl_sh != 0 {
        wl = 1;
    }
    while c < XE_KB && wadd(k0, c) < n && wadd(k0, c) < PR_MAXTX fuel XE_KB {
        let ref = x3_ref(wadd(k0, c));
        x3_sref[c] = ref;
        x3_spn[c] = 0;
        x3_sq[c] = XE_U64;
        x3_sadm[c] = 0;
        x3_swk[c] = 0;
        let x = x3_srec(ref);
        let why = 0;
        if x3_adm(x, ref) == 1 {
            x3_sadm[c] = 1;
        } else {
            let mk = x3_mark(x);
            if (mk >> 16) == wadd(hf, 1) {
                if (mk & 15) != 2 {
                    why = (mk >> 8) & 255;
                    if why == 0 {
                        why = X3_W_SHAPE;
                    }
                }
            } else if wl == 1 {
                why = x3_wpre(c, ref, hf);
            } else {
                why = x3_walk(c, ref, hf);
            }
        }
        let p1 = wadd(k0, c);
        if p1 < PR_MAXTX {
            x3_rsn[p1] = why;
        }
        c = c + 1;
    }
    // passes 2-4 and 5 on the lanes, pipelined (xq_stage: joined by the
    // next batch's, or here when this batch reaches n, so every position
    // below n is complete when the caller's loop ends), else here after
    // the pending round's
    let m = 0;
    if xq_stage(k0, c, hf) == 1 {
        if wadd(k0, c) >= n {
            xq_flush();
        }
        return c;
    }
    x3_wrest(k0, c, hf);
    xq_flush();
    // pass 2: the signing hashes of those without a sender
    let j = 0;
    while j < c && j < XE_KB fuel XE_KB {
        let x2 = x3_srec(x3_sref[j]);
        if x3_spn[j] != 0 && (xr_flags(x2) & XR_F_SENDER) == 0 && m < XE_KB {
            xe_kput(m, x3_stpb(j), x3_spn[j], x3_stsl(j) + XFS_SH);
            m = m + 1;
        }
        j = j + 1;
    }
    xe_kmany(m);
    // pass 3: their senders, one batched recovery
    let queue = 0;
    if srq_n == 0 {
        queue = 1;
    }
    let j3 = 0;
    while j3 < c && j3 < XE_KB fuel XE_KB {
        let x3 = x3_srec(x3_sref[j3]);
        if x3_spn[j3] != 0 && (xr_flags(x3) & XR_F_SENDER) == 0 {
            let sl = x3_stsl(j3);
            let d = mem_sl(x3, XR_SZ, XR_SENDER, 20);
            let pos = XE_U64;
            if queue == 1 {
                pos = srq_arm(d);
            }
            let rc = secp256k1_recover(mem_sl(sl, XFE_SLS, XFS_SH, 32), x3_spar[j3], mem_sl(sl, XFE_SLS, XFS_R, 32), mem_sl(sl, XFE_SLS, XFS_S, 32), d);
            if queue == 1 {
                srq_disarm();
            }
            if queue == 1 && srq_n > pos {
                x3_sq[j3] = pos;
            } else if rc == 0 {
                xfe_flag(x3, XR_F_SENDER);
            }
        }
        j3 = j3 + 1;
    }
    if queue == 1 {
        srq_flush();
        let j4 = 0;
        while j4 < c && j4 < XE_KB fuel XE_KB {
            let ps = x3_sq[j4];
            if ps < 256 && srq_rc[ps] == 0 {
                xfe_flag(x3_srec(x3_sref[j4]), XR_F_SENDER);
            }
            j4 = j4 + 1;
        }
    }
    // pass 4: replay hashes, then seen keys
    m = 0;
    let j5 = 0;
    while j5 < c && j5 < XE_KB fuel XE_KB {
        let x5 = x3_srec(x3_sref[j5]);
        let pn = x3_spn[j5];
        x3_src[j5] = 0;
        let jp = j5 + 8;
        if jp < c && jp < XE_KB {
            xrc_spf(mem_sl(x3_stsl(jp), XFE_SLS, XFS_R, 32));
        }
        if pn != 0 && (xr_flags(x5) & XR_F_SENDER) != 0 && pn <= XFE_PBS - 20 && m < XE_KB && xrc_get(mem_sl(x3_stsl(j5), XFE_SLS, XFS_R, 32), mem_sl(x3_stsl(j5), XFE_SLS, XFS_S, 32), x5) == 1 {
            x3_src[j5] = 1;              // both hashes the sender workers' (xe_idx.tl xrc_get)
        } else if pn != 0 && (xr_flags(x5) & XR_F_SENDER) != 0 && pn <= XFE_PBS - 20 && m < XE_KB {
            let pb = x3_stpb(j5);
            hd_copy(mem_sl(pb, XFE_PBS, pn, 20), mem_sl(x5, XR_SZ, XR_SENDER, 20), 20);
            xe_kput(m, pb, pn + 20, x5 + XR_REPLAY);
            m = m + 1;
        }
        j5 = j5 + 1;
    }
    xe_kmany(m);
    m = 0;
    let j6 = 0;
    while j6 < c && j6 < XE_KB fuel XE_KB {
        let x6 = x3_srec(x3_sref[j6]);
        if x3_spn[j6] != 0 && (xr_flags(x6) & XR_F_SENDER) != 0 && m < XE_KB && x3_src[j6] == 0 {
            let sl6 = x3_stsl(j6);
            hd_copy(mem_sl(sl6, XFE_SLS, XFS_SEEN, 32), x6 + XR_REPLAY, 32);
            hd_u64_32(mem_sl(sl6, XFE_SLS, XFS_SEEN + 32, 32), HD_SEEN);
            xe_kput(m, sl6 + XFS_SEEN, 64, x6 + XR_SEEN);
            m = m + 1;
        }
        j6 = j6 + 1;
    }
    xe_kmany(m);
    return x3_prep5(k0, c, hf);
}

// x3_prep's pass 5 over its c slots: indexes, columns, flags, marks; returns c.
// Each slot's index lookups started ahead, as the lanes' pass 5 does
// (x3_p5pf: table slots 8 ahead, records 4 ahead).
fn x3_prep5(k0: u64, c: u64, hf: u64) -> u64 {
    let j7 = 0;
    while j7 < c && j7 < XE_KB fuel XE_KB {
        let ja = j7 + 8;
        if ja < c && ja < XE_KB {
            x3_p5pf(x3_sref[ja], 0);
        }
        let jb = j7 + 4;
        if jb < c && jb < XE_KB {
            x3_p5pf(x3_sref[jb], 1);
        }
        x3_p5one(wadd(k0, j7), x3_sref[j7], x3_spn[j7], x3_sadm[j7], hf);
        j7 = j7 + 1;
    }
    return c;
}

// Pass 5 for position p7 (its record's ref, signing payload length and
// admission bit): its reason, and for a hot one its indexes, columns,
// flags and mark.
// Ref's sender and recipient index lookups (x3_p5one's xi_get) started
// ahead: stage 0 their table slots, stage 1 their records.
fn x3_p5pf(ref: u64, st: u64) -> u64 {
    let x = x3_srec(ref);
    if (xr_flags(x) & XR_F_SENDER) != 0 {
        xi_pf(x + XR_SENDER, st);
    }
    xi_pf(x + XR_TO, st);
    return 0;
}

fn x3_p5one(p7: u64, ref: u64, spn: u64, adm: u64, hf: u64) -> u64 {
    let x7 = x3_srec(ref);
    if (spn == 0 && adm != 1) || p7 >= PR_MAXTX {
        return 0;
    }
    let f7 = xr_flags(x7);
    if (f7 & XR_F_SENDER) == 0 {
        x3_rsn[p7] = x3_nohot(x7, hf, X3_W_SENDER);
    } else if adm == 1 && xi_ax == 1 {
        // admission's indexes and columns are the kernel's
        // (xe_idx.tl xi_ax): kept as they are, the accounts' and
        // tokens' records made on first sight; its fee column is
        // pathUSD's (an admitted record names that fee token)
        if xi_ax_acc(xr_sender_idx(x7), x7 + XR_SENDER) == 1 && xi_ax_acc(xr_recip_idx(x7), x7 + XR_TO) == 1 && xi_ax_tok(xr_token_col(x7), x7 + XR_TOKEN) == 1 && xi_ax_tok(xr_fee_col(x7), xi_fixa(XFA_PATH) + 12) == 1 {
            x3_rsn[p7] = 0;
        } else {
            x3_rsn[p7] = x3_nohot(x7, hf, X3_W_IDX);
        }
    } else {
        let si = xi_get(x7 + XR_SENDER);
        let ti = xi_get(x7 + XR_TO);
        let tok = xi_tokid(x7 + XR_TOKEN);
        let ftk = tok;           // no fee token named: the call's (user_tokens[sender] zero: x3_hot checks it every block)
        if (x3_mark(x7) & X3_MNOFT) == 0 {
            ftk = xi_tokid(xi_fixa(XFA_PATH) + 12);
        }
        if si < XI_MAX && ti < XI_MAX && tok < XE_NTOK && ftk < XE_NTOK {
            xr_set_idx(x7, si, ti);
            xr_set_colf(x7, tok, ftk, f7 | XR_F_ADMIT);
            x3_set_mark(x7, (wadd(hf, 1) << 16) | (x3_mark(x7) & X3_MNOFT) | 2);
            x3_rsn[p7] = 0;
        } else {
            x3_rsn[p7] = x3_nohot(x7, hf, X3_W_IDX);
        }
    }
    return 0;
}

// Position c's walk: ref's raw bytes through xfe_t76 into the scratch
// record (a 0x76 naming no fee token taken too: the call's token pays,
// marked X3_MNOFT), its hot fields copied into ref's record (its v0
// fields, the sender among them, kept), its signing payload and signature
// staged in slot c. 0 when it is a hot transfer or transferWithMemo, else
// x3_why's reason (marked not hot).
// Slot c's walk left to the lanes (xe_rl.tl xrl_wk) after its length and
// type checks (x3_walk's): 0 then, else the reason.
@pre(c < XE_KB) fn x3_wpre(c: u64, ref: u64, hf: u64) -> u64 {
    let x = x3_srec(ref);
    let n = xr_raw_len(x);
    if n < 2 || n > XFE_MAXRAW || n > XSV_RAWC {
        return x3_nohot(x, hf, X3_W_RAW);
    }
    let raw = x3_sraw(ref, n);
    if load8(raw) != 0x76 {
        return x3_nohot(x, hf, X3_W_TYPE);
    }
    x3_swk[c] = 1;
    x3_swn[c] = n;
    return 0;
}

// The walks x3_wpre left to the lanes, here (the lanes did not take the
// batch): each slot's x3_walk and reason.
fn x3_wrest(k0: u64, c: u64, hf: u64) -> u64 {
    let j = 0;
    while j < c && j < XE_KB fuel XE_KB {
        if x3_swk[j] == 1 {
            x3_swk[j] = 0;
            let why = x3_walk(j, x3_sref[j], hf);
            let p1 = wadd(k0, j);
            if p1 < PR_MAXTX {
                x3_rsn[p1] = why;
            }
        }
        j = j + 1;
    }
    return 0;
}

// Slot j's walk by the lanes (bank b's entry e, position p1), as x3_walk
// leaves it: the hot fields and mark, or the reason (x3_rsn); its payload
// length into xq_bspn.
@span(x, XR_SZ, w, 160) @pre(b < 2 && j < XE_KB) fn x3_wapply(x: u64, w: u64, b: u64, j: u64, p1: u64, hf: u64) -> u64 {
    let why = load64(w);
    let pn = load64(w + 24);
    if why == 0 && (pn == 0 || pn > XFE_PBS - 20) {
        why = X3_W_SIG;
    }
    if why != 0 {
        if why > 255 {
            why = X3_W_WALK;
        }
        why = x3_nohot(x, hf, why);
    } else {
        let nf = 0;
        if load64(w + 8) == 1 {
            nf = X3_MNOFT;
        }
        x3_set_mark(x, (wadd(hf, 1) << 16) | nf);
        store64(x + XR_GAS, load64(w + 40));
        store64(x + XR_VB, load64(w + 48));
        store64(x + XR_MAXFEE, load64(w + 56));
        store64(x + XR_PRIO, load64(w + 64));
        store64(x + XR_AMT, load64(w + 72));
        store64(x + XR_AMT + 8, load64(w + 80));
        store64(x + XR_VA, load64(w + 88));
        hd_copy(mem_sl(x, XR_SZ, XR_TO, 20), mem_sl(w, 160, 104, 20), 20);
        hd_copy(mem_sl(x, XR_SZ, XR_TOKEN, 20), mem_sl(w, 160, 124, 20), 20);
        xr_set_len(x, xr_raw_len(x), load64(w + 96));
        xr_set_colf(x, XR_NOCOL, XR_NOCOL, load64(w + 16) | (xr_flags(x) & XR_F_SENDER));
        xq_bspn[256 * b + j] = pn;
    }
    if p1 < PR_MAXTX {
        x3_rsn[p1] = why;
    }
    return why;
}

@insns(79500) @pre(c < XE_KB) fn x3_walk(c: u64, ref: u64, hf: u64) -> u64 {
    let x = x3_srec(ref);
    let n = xr_raw_len(x);
    if n < 2 || n > XFE_MAXRAW || n > XSV_RAWC {
        return x3_nohot(x, hf, X3_W_RAW);
    }
    let raw = x3_sraw(ref, n);
    if load8(raw) != 0x76 {
        return x3_nohot(x, hf, X3_W_TYPE);
    }
    let t = x3_tmpm();
    let pb = x3_stpb(c);
    xfe_okft = 1;
    let wr = xfe_t76(raw, n, t, pb, x3_stsl(c));
    xfe_okft = 0;
    if wr != 0 {
        return x3_nohot(x, hf, X3_W_WALK);
    }
    let tf = xr_flags(t);
    let kind = (tf >> XR_K_SHIFT) & 15;
    let pn = xfe_pn_set;
    if (tf & XR_F_HOT) == 0 {
        return x3_nohot(x, hf, X3_W_SHAPE);
    }
    if kind != XR_K_TRANSFER && kind != XR_K_MEMO {
        return x3_nohot(x, hf, X3_W_KIND);
    }
    if pn == 0 || pn > XFE_PBS - 20 || xfe_par_set > 1 {
        return x3_nohot(x, hf, X3_W_SIG);
    }
    let nf = 0;
    if xfe_noft == 1 {
        nf = X3_MNOFT;
    }
    x3_set_mark(x, (wadd(hf, 1) << 16) | nf);
    store64(x + XR_GAS, load64(t + XR_GAS));
    store64(x + XR_VB, load64(t + XR_VB));
    store64(x + XR_MAXFEE, load64(t + XR_MAXFEE));
    store64(x + XR_PRIO, load64(t + XR_PRIO));
    store64(x + XR_AMT, load64(t + XR_AMT));
    store64(x + XR_AMT + 8, load64(t + XR_AMT + 8));
    store64(x + XR_VA, load64(t + XR_VA));
    hd_copy(x + XR_TO, t + XR_TO, 20);
    hd_copy(x + XR_TOKEN, t + XR_TOKEN, 20);
    xr_set_len(x, n, xr_igas(t));
    // the flags: the walk's (hot, kind, calldata offset) and the sender bit the feed set
    xr_set_colf(x, XR_NOCOL, XR_NOCOL, tf | (xr_flags(x) & XR_F_SENDER));
    x3_spn[c] = pn;
    x3_spar[c] = xfe_par_set;
    return 0;
}

// ---- the reverse map: a balance, receive-policy or user-token slot key -> its account ----

// The reverse map's mask: 8 x the account cap - 1 (xe_idx.tl xi_cap, read
// once xi_init ran), so its resident part follows TL_XE_ACCTS.
fn x3_rm_mask() -> u64 {
    if x3_rmask == 0 {
        let m = wsub(wmul(xi_cap(), 8), 1);
        if m >= X3_RMN {
            m = X3_RMN - 1;
        }
        x3_rmask = m;
    }
    return x3_rmask;
}

// Account i under slot key k32 (one of its keys). A cell already naming i
// on the key's probe path serves it too (x3_rm_find compares every key of
// the account a cell names). 1, else 0 when the map is full.
@span(k32, 32) fn x3_rm_put(k32: u64, i: u64) -> u64 {
    let tb = x3_rmm();
    let mk = x3_rm_mask();
    let j = load64(k32) & mk;
    let n = 0;
    while n < X3_RMN fuel X3_RMN {
        let c = mem_sl(tb, X3_RMB, 4 * (j & (X3_RMN - 1)), 4);
        let v = xe_ld32(c);
        if v == 0 {
            xe_st32(c, wadd(i, 1) & 4294967295);
            return 1;
        }
        if v == wadd(i, 1) {
            return 1;
        }
        j = (j + 1) & mk;
        n = n + 1;
    }
    return 0;
}

// The account whose balance or receive-policy key is k32, else XI_MAX.
@span(k32, 32) fn x3_rm_find(k32: u64) -> u64 {
    let tb = x3_rmm();
    let mk = x3_rm_mask();
    let j = load64(k32) & mk;
    let n = 0;
    while n < X3_RMN fuel X3_RMN {
        let v = xe_ld32(mem_sl(tb, X3_RMB, 4 * (j & (X3_RMN - 1)), 4));
        if v == 0 {
            return XI_MAX;
        }
        let i = v - 1;
        if i < XI_MAX {
            let r = xi_rec(i);
            if xe_eq32(r + XA_BKEY, k32) == 1 || xe_eq32(r + XA_PKEY, k32) == 1 || xe_eq32(r + XA_UKEY, k32) == 1 {
                return i;
            }
        }
        j = (j + 1) & mk;
        n = n + 1;
    }
    return XI_MAX;
}

// The index of the address at a20 when it has one (no insert), else XI_MAX.
@span(a20, 20) fn x3_find(a20: u64) -> u64 {
    return xi_find(a20);
}

// ---- fills -------------------------------------------------------------------

// Account i's facts (xe_nb.tl xe_acc's: its static flags, XF_SLOW for code or
// an existing account with nonce 0, from T14 for a configuration
// commitment, XF_POLICY for a receive policy) into its
// kernel flags byte, once an epoch; its balances are then filled again (a
// balance fill ORs XF_WIDE into the byte). 1 when the state answered.
@pre(i < XI_MAX) fn x3_acc(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AFE) == x3_ep {
        return 1;
    }
    let fl = x3_acc_fl(i);
    if fl == XE_U64 {
        return 0;
    }
    store8(xe_flg(i), fl & 255);
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        store64(a + X3_ABE + 8 * t, 0);
        t = t + 1;
    }
    store64(a + X3_AUE, 0);
    let r = xi_rec(i);
    if load64(a + X3_ARM) == 0 {
        if x3_rm_put(r + XA_BKEY, i) == 0 || x3_rm_put(r + XA_PKEY, i) == 0 || x3_rm_put(r + XA_UKEY, i) == 0 {
            rt_fatal(99);
            return 0;
        }
        store64(a + X3_ARM, 1);
    }
    store64(a + X3_AFE, x3_ep);
    x3_l_fill = wadd(x3_l_fill, 1);
    return 1;
}

// TL_XE_S's undo (xe_x4.tl x4s_restore), account i's record or receive
// policy shipped back over L's tables: its facts read again as x3_acc
// reads them, its balance cells kept. x3_acc's refill would drop them all,
// and L's tables lag S's for the balances hot segments wrote, which only
// the cells hold: a cell filled from them again would be stale. Nothing
// to do when its facts are not this epoch's. 1, else 0 (the state did not
// answer: its facts dropped, and the caller drops the cache).
@pre(i < XI_MAX) fn x3_acc_again(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AFE) != x3_ep {
        return 1;
    }
    let fl = x3_acc_fl(i);
    if fl == XE_U64 {
        store64(a + X3_AFE, 0);
        return 0;
    }
    let f = xe_flg(i);
    store8(f, (fl & 255) | (load8(f) & XF_WIDE));
    store64(a + X3_AUE, 0);
    x3_n_again = wadd(x3_n_again, 1);
    return 1;
}
var x3_n_again: u64;               // x3_acc_again's refills

// Account i's facts byte by x3_acc's rule (its static flags, else read
// from the state), XE_U64 when the state did not answer.
@pre(i < XI_MAX) fn x3_acc_fl(i: u64) -> u64 {
    let r = xi_rec(i);
    let fl = load64(r + XA_SFL) & 255;
    if fl == 0 {
        let cd = xn_acct(r + 12, mem_sl(x3_sbm(), X3_SB, X3_SACC, 64));
        if cd == XE_U64 {
            return XE_U64;
        }
        // code, or an existing empty account (nonce 0): the generic path's;
        // an account with no record (a storage-only holder) is the kernel's
        // (xe_nb.tl xe_acc's rule)
        if (cd & 1) != 0 {
            fl = XF_SLOW;
        } else if (cd >> 1) == 0 && xn_exists(r + 12) == 1 {
            fl = XF_SLOW;
        }
        let v = x3_s(X3_SV);
        let h = load64(r + XA_HP);
        if h == 0 {
            h = xn_find(xi_fixa(XFA_REG) + 12, r + XA_PKEY);
            store64(r + XA_HP, h);
        }
        if xn_rd(xi_fixa(XFA_REG) + 12, r + XA_PKEY, h, v) == 0 {
            return XE_U64;
        }
        if load8(v + 31) != 0 {
            fl = fl | XF_POLICY;
        }
        // from T14 an account with a configuration commitment has its root
        // key retired (xe_nb.tl xe_acc's): the generic path's
        if fork_at(x3_fk, Fork.T14) {
            if xn_cc(r + 12, v) == 0 {
                return XE_U64;
            }
            if std_bytes_is_zero32(v) == 0 {
                fl = fl | XF_SLOW;
            }
        }
    }
    return fl;
}


// x3v_hot's fill of position i (x3_acc's and x3_bal's reads) started ahead:
// stage 0 the sender's and recipient's index records and kernel rows, stage 1
// the balance records their cached handles name (XA_HB). Hints only.
@pre(i < PR_MAXTX) fn x3_fpf(i: u64, st: u64) -> u64 {
    if x3_rsn[i] != 0 {
        return 0;
    }
    let r = x3_rec(i);
    let s = xr_sender_idx(r);
    let d = xr_recip_idx(r);
    let tk = xr_token_col(r);
    let fc = xr_fee_col(r);
    if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
        return 0;
    }
    let rs = xi_rec(s);
    let rd = xi_rec(d);
    if st == 0 {
        prefetch(rs + XA_HB);
        prefetch(rd + XA_HB);
        prefetch(x3_ar(s));
        prefetch(x3_ar(d));
        return 0;
    }
    if st == 1 {
        xn_hpf(load64(rs + XA_HB + 8 * fc));
        xn_hpf(load64(rs + XA_HB + 8 * tk));
        xn_hpf(load64(rd + XA_HB + 8 * tk));
    }
    x3_bpf(fc, s, st);
    x3_bpf(tk, s, st);
    x3_bpf(tk, d, st);
    return 0;
}

// x3_bal(t, i)'s first lookup started ahead when account i has no balance
// handle yet and its cell is not this epoch's: stage 1 the state table's
// cell, stage 2 the records it names. Hints only.
@pre(t < XE_NTOK && i < XI_MAX) fn x3_bpf(t: u64, i: u64, st: u64) -> u64 {
    let r = xi_rec(i);
    if i == xi_fm || load64(r + XA_HB + 8 * t) != 0 {
        return 0;
    }
    if load64(x3_ar(i) + X3_ABE + 8 * t) == x3_ep {
        return 0;
    }
    let sg = 0;
    if st == 2 {
        sg = 1;
    }
    xn_spfb(xi_trec(t) + 12, r + XA_BKEY, sg);
    return 0;
}
// Account i's balance in token t into its kernel cell, once an epoch (after
// x3_acc(i)): 2^128 or more marks it XF_WIDE (the generic path). The fee
// manager's are xe_fee's, every block. 1 when the state answered.
@pre(t < XE_NTOK && i < XI_MAX) fn x3_bal(t: u64, i: u64) -> u64 {
    if i == xi_fm {
        return 1;
    }
    let a = x3_ar(i);
    if load64(a + X3_ABE + 8 * t) == x3_ep {
        return 1;
    }
    let r = xi_rec(i);
    let tr = xi_trec(t);
    let v = x3_s(X3_SV);
    let h = load64(r + XA_HB + 8 * t);
    if h == 0 {
        h = xn_find(tr + 12, r + XA_BKEY);
        store64(r + XA_HB + 8 * t, h);
    }
    if xn_rd(tr + 12, r + XA_BKEY, h, v) == 0 {
        return 0;
    }
    let lo = bswap(load64(v + 24));
    let hi = bswap(load64(v + 16));
    if (load64(v) | load64(v + 8)) != 0 {
        lo = 0;
        hi = 0;
        let f = xe_flg(i);
        store8(f, load8(f) | XF_WIDE);
    }
    let c = xe_cell(t, i);
    store64(c, lo);
    store64(c + 8, hi);
    store64(a + X3_ABE + 8 * t, x3_ep);
    x3_l_fill = wadd(x3_l_fill, 1);
    return 1;
}

// FeeManager user_tokens[account i] is zero (a transaction naming no fee
// token pays in its call's token), read once an epoch (after x3_acc(i)):
// 1, else 0 (or the state did not answer).
@pre(i < XI_MAX) fn x3_utok(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AUE) != x3_ep {
        let r = xi_rec(i);
        let v = x3_s(X3_SV);
        let fma = xi_fixa(XFA_FM) + 12;
        let h = load64(r + XA_HU);
        if h == 0 {
            h = xn_find(fma, r + XA_UKEY);
            store64(r + XA_HU, h);
        }
        if xn_rd(fma, r + XA_UKEY, h, v) == 0 {
            return 0;
        }
        store64(a + X3_AUN, 1 - std_bytes_is_zero32(v));
        store64(a + X3_AUE, x3_ep);
        x3_l_fill = wadd(x3_l_fill, 1);
    }
    if load64(a + X3_AUN) != 0 {
        return 0;
    }
    return 1;
}

// Account i's balance cell in token t after journal entry j wrote its slot
// (the general segment): refreshed in place from the slot record's value
// now when the cell is cached (no read through the state).
@pre(t < XE_NTOK && i < XI_MAX) fn x3_bal_sync(t: u64, i: u64, j: u64) -> u64 {
    if wadd(t, 1) == xsb_tid1 && i < XE_MAXA {
        // not the kernel's alone: admission reads it (xe_pipe.tl xsb_bal)
        store64(xsb_cell(wadd(xsb_seq, 1), i) + 16, 0);
    }
    if i == xi_fm {
        return 0;                    // the fee manager's are read every block (xe_fee)
    }
    let a = x3_ar(i);
    if load64(a + X3_ABE + 8 * t) != x3_ep {
        return 0;
    }
    let v = x3_s(X3_SV);
    if xn_jval(j, v) == 0 {
        return 0;
    }
    let lo = bswap(load64(v + 24));
    let hi = bswap(load64(v + 16));
    if (load64(v) | load64(v + 8)) != 0 {
        lo = 0;
        hi = 0;
        let f = xe_flg(i);
        store8(f, load8(f) | XF_WIDE);
    }
    let c = xe_cell(t, i);
    if load64(c) != lo || load64(c + 8) != hi {
        store64(c, lo);
        store64(c + 8, hi);
        x3_l_inv = wadd(x3_l_inv, 1);
    }
    return 0;
}

// ---- prefetch ----------------------------------------------------------------

// The block's cold keys queued for a backend that batches (xn_pf_on) and
// issued at once (xn_pf_flush) ahead of the fills (x3_hot), which then read
// them in place: per candidate of the selection (x3_rsn 0; with
// TL_XE3_ARRIVAL=1 the leading run) whatever x3_acc, x3_utok and x3_bal
// would read of its sender and recipient this epoch, each account's keys
// once (X3_APF). The keys queued.
fn x3_pf_block(n: u64) -> u64 {
    return x3_pf_at(0, n);
}

// x3_pf_block over positions k0 .. n (a streamed block's chunk, xe_x3v.tl
// xe_sv_chunk).
fn x3_pf_at(k0: u64, n: u64) -> u64 {
    x3_pfs = wadd(x3_pfs, 1);
    if x3_pfs >= 72057594037927936 {
        x3_pfs = 1;
    }
    let q = 0;
    let i = k0;
    while i < n && i < PR_MAXTX fuel PR_MAXTX {
        if x3_rsn[i] != 0 {
            if x3_arr == 1 {
                break;
            }
        } else {
            let r = x3_rec(i);
            let s = xr_sender_idx(r);
            let d = xr_recip_idx(r);
            let tk = xr_token_col(r);
            let fc = xr_fee_col(r);
            if s < XI_MAX && d < XI_MAX && tk < XE_NTOK && fc < XE_NTOK {
                let u = 0;
                if (x3_mark(r) & X3_MNOFT) != 0 {
                    u = 1;
                }
                q = wadd(q, x3_pf_acc(s, fc, tk, u));
                q = wadd(q, x3_pf_acc(d, tk, tk, 0));
            }
        }
        i = i + 1;
    }
    if q > 0 {
        xn_pf_flush();
    }
    x3_l_pfq = wadd(x3_l_pfq, q);
    x3_n_pfq = wadd(x3_n_pfq, q);
    return q;
}

// Account i's keys that this epoch's fills would read and this pass has not
// queued yet: its record and receive policy (x3_acc, unless its flags are
// static), its balances in tokens t1 and t2 (x3_bal; the fee manager's are
// read every block), with u 1 its user_tokens entry (x3_utok). Facts not of
// this epoch are filled again with every balance and the entry, so all of
// them are due. The keys queued.
@pre(i < XI_MAX && t1 < XE_NTOK && t2 < XE_NTOK) fn x3_pf_acc(i: u64, t1: u64, t2: u64, u: u64) -> u64 {
    let a = x3_ar(i);
    let r = xi_rec(i);
    let pv = load64(a + X3_APF);
    let bits = 0;
    if (pv >> 8) == x3_pfs {
        bits = pv & 255;
    }
    let fresh = 0;
    if load64(a + X3_AFE) == x3_ep {
        fresh = 1;
    }
    let q = 0;
    if fresh == 0 && (bits & 1) == 0 {
        bits = bits | 1;
        if (load64(r + XA_SFL) & 255) == 0 {
            xn_pf_acct(r + 12);
            xn_pf(xi_fixa(XFA_REG) + 12, r + XA_PKEY);
            q = q + 2;
        }
    }
    if i != xi_fm {
        let b1 = 2 << t1;
        if (bits & b1) == 0 && (fresh == 0 || load64(a + X3_ABE + 8 * t1) != x3_ep) {
            bits = bits | b1;
            xn_pf(xi_trec(t1) + 12, r + XA_BKEY);
            q = q + 1;
        }
        let b2 = 2 << t2;
        if (bits & b2) == 0 && (fresh == 0 || load64(a + X3_ABE + 8 * t2) != x3_ep) {
            bits = bits | b2;
            xn_pf(xi_trec(t2) + 12, r + XA_BKEY);
            q = q + 1;
        }
    }
    if u == 1 && (bits & 64) == 0 && (fresh == 0 || load64(a + X3_AUE) != x3_ep) {
        bits = bits | 64;
        xn_pf(xi_fixa(XFA_FM) + 12, r + XA_UKEY);
        q = q + 1;
    }
    store64(a + X3_APF, (x3_pfs << 8) | bits);
    return q;
}

// ---- the ring and the seen table ------------------------------------------------

// The NonceManager's u64 at slot key k32 (its top 24 bytes zero) into the
// scratch value; 1 when the state answered with a u64.
@span(k32, 32) fn x3_nm_u64(k32: u64) -> u64 {
    let v = x3_s(X3_SV);
    if xn_rd(xe_fixa_nm(), k32, 0, v) == 0 || hd_iszero(v, 24) == 0 {
        return 0;
    }
    return 1;
}

// x3_nm_u64 with the record handle at hp offered, and the record found
// left there (x3_hdl's cells).
@span(k32, 32, hp, 8) fn x3_nm_u64h(k32: u64, hp: u64) -> u64 {
    let v = x3_s(X3_SV);
    if xn_rdh(xe_fixa_nm(), k32, load64(hp), v) == 0 {
        return 0;
    }
    store64(hp, xn_lrec);
    if hd_iszero(v, 24) == 0 {
        return 0;
    }
    return 1;
}

// TL_XE_S (xe_x4.tl): while hot segments went to the state process, L's
// tables lag it (x4s_rd), and a slot this epoch holds holds the hot
// segments' hash (x3_rsl: the node's hash), which a read through L's
// tables would answer from before them. A whole-ring load then keeps every
// held slot (x3_ring_sync with Held) and reads only the others, which no
// hot segment wrote this epoch, so L's tables hold them: the epoch began on
// tables equal to the state process's (its first, before any hot post, or
// after x4s_predrop's shipment).
machine X3RsKeep {
    Off, Held;
    * -> Off;
    * -> Held;
}
var x3_rs_keep: X3RsKeep;
var x3_n_rskp: u64;                // whole-ring loads that kept held slots

// The cache's ring slots p0 .. p0 + cnt - 1 (mod XE_RN) set from the node's
// ring, oldest first (the general segment's: x3_after): the hash a slot
// held in the cache, when it held the slot this epoch, leaves the seen
// table (the node zeroed its seen entry when it evicted it), the node's
// hash takes the slot (held from here: x3_rsl) and, when its seen value is
// nonzero, a seen cell naming the slot. X3_RCH slots a step: their keys (keccak256_many, XE_KB
// at a time), the slots read, then the seen keys of the hashes they hold,
// the seen values read; on a backend that batches (xn_pf_on) each step's
// slot keys, then its seen keys, are queued and issued together (xn_pf,
// xn_pf_flush) ahead of their reads. 1, else 0 when a value did not read or
// fit. With x3_rs_keep (a whole-ring load under TL_XE_S: xe_x4.tl
// x4_ring_load, xe_x3r.tl x3r_mem) a slot held this epoch keeps its cell.
fn x3_ring_sync(p0: u64, cnt: u64) -> u64 {
    if p0 >= XE_RN || cnt > XE_RN {
        return 0;
    }
    let mm = xe_mm();
    let nm = xe_fixa_nm();
    let pf = xn_pf_on();
    let done = 0;
    let p = p0;
    let step = 0;
    while step < X3_RCHS && done < cnt fuel X3_RCHS {
        step = step + 1;
        let k = cnt - done;
        if k > X3_RCH {
            k = X3_RCH;
        }
        let j = 0;
        let q = p;
        let kb = 0;
        while j < k fuel X3_RCH {
            let x = x3_ysp(j);
            store64(x + X3_TPOS, q);
            hd_u64_32(x + X3_TPRE, q);
            hd_u64_32(x + X3_TPRE + 32, HD_RING);
            if kb < XE_KB {
                xe_kput(kb, x + X3_TPRE, 64, x + X3_TRK);
                kb = kb + 1;
            }
            if kb >= XE_KB {
                xe_kmany(XE_KB);
                kb = 0;
            }
            q = wadd(q, 1);
            if q >= XE_RN {
                q = 0;
            }
            j = j + 1;
        }
        if kb <= XE_KB {
            xe_kmany(kb);
        }
        if pf == 1 {
            let jq = 0;
            while jq < k fuel X3_RCH {
                xn_pf(nm, x3_ysp(jq) + X3_TRK);
                jq = jq + 1;
            }
            xn_pf_flush();
        }
        let m2 = 0;
        let ns = 0;
        let j2 = 0;
        while j2 < k fuel X3_RCH {
            let x2 = x3_ysp(j2);
            if xn_rd(nm, x2 + X3_TRK, 0, x2 + X3_TOLD) == 0 {
                return 0;
            }
            store64(x2 + X3_TFL, 0);
            if std_bytes_is_zero32(x2 + X3_TOLD) == 0 {
                store64(x2 + X3_TFL, 1);
                hd_copy(x2 + X3_TPRE, x2 + X3_TOLD, 32);
                hd_u64_32(x2 + X3_TPRE + 32, HD_SEEN);
                if m2 < XE_KB {
                    xe_kput(m2, x2 + X3_TPRE, 64, x2 + X3_TOK);
                    m2 = m2 + 1;
                }
                ns = 1;
                if m2 >= XE_KB {
                    xe_kmany(XE_KB);
                    m2 = 0;
                }
            }
            j2 = j2 + 1;
        }
        if m2 <= XE_KB {
            xe_kmany(m2);
        }
        if pf == 1 && ns > 0 {
            let jr = 0;
            while jr < k fuel X3_RCH {
                let xr = x3_ysp(jr);
                if load64(xr + X3_TFL) == 1 {
                    xn_pf(nm, xr + X3_TOK);
                }
                jr = jr + 1;
            }
            xn_pf_flush();
        }
        let j3 = 0;
        while j3 < k fuel X3_RCH {
            let x3 = x3_ysp(j3);
            let ps = load64(x3 + X3_TPOS);
            if ps >= XE_RN {
                return 0;
            }
            let rs = xe_ring(ps);
            let sl = x3_rsl(ps);
            let keep = 0;
            if x3_rs_keep == X3RsKeep.Held && load64(sl) == x3_ep {
                keep = 1;                // the hot segments' hash (the node's tables lag the state process's)
            }
            if keep == 0 && load64(sl) == x3_ep && std_bytes_is_zero32(rs) == 0 {
                let c = xe_seen_find(mm, rs);
                if c != 0 && c <= XE_SCAP {
                    xe_seen_del(mm, c - 1);
                }
            }
            if keep == 0 {
                hd_copy(rs, x3 + X3_TOLD, 32);
                x3_hold(ps);
            }
            x3_l_rfn = wadd(x3_l_rfn, 1);
            if keep == 0 && load64(x3 + X3_TFL) == 1 {
                if x3_nm_u64(x3 + X3_TOK) == 0 {
                    return 0;
                }
                x3_l_rfn = wadd(x3_l_rfn, 1);
                let e = bswap(load64(x3_s(X3_SV) + 24));
                if e != 0 {
                    xe_seen_put(mm, rs, ps, e);
                }
            }
            j3 = j3 + 1;
        }
        done = done + k;
        p = q;
    }
    return 1;
}

// The node's ring pointer, XE_RN when it did not read.
fn x3_node_ptr() -> u64 {
    let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
    let v = x3_s(X3_SV);
    if xn_rd(xe_fixa_nm(), kp, xe_hptr, v) == 0 || hd_iszero(v, 24) == 0 {
        return XE_RN;
    }
    xe_hptr = xn_find(xe_fixa_nm(), kp);
    let p = bswap(load64(v + 24));
    if p >= XE_RN {
        return XE_RN;
    }
    return p;
}

// The seen table emptied (a drop: its cells name ring slots held in the
// old epoch): each listed slot's hash's cell deleted (x3_hold's list: every
// cell names a listed slot holding its hash), or with more than X3_HLD of
// them the whole table zeroed, 1 MiB at a time.
fn x3_seen_clear() -> u64 {
    let mm = xe_mm();
    let n = x3_hln;
    x3_hln = 0;
    if n <= X3_HLD {
        let hl = x3_hlm();
        let i = 0;
        while i < n && i < X3_HLD fuel X3_HLD {
            let sp = xe_ld32(mem_sl(hl, X3_HLB, 4 * i, 4));
            if sp < XE_RN {
                let rs = xe_ring(sp);
                if std_bytes_is_zero32(rs) == 0 {
                    let c = xe_seen_find(mm, rs);
                    if c != 0 && c <= XE_SCAP {
                        xe_seen_del(mm, c - 1);
                    }
                }
            }
            i = i + 1;
        }
        return 0;
    }
    let o = 0;
    while o < 67108864 fuel 64 {
        hd_zero(mem_sl(mm, XE_BYTES, XE_SEEN + o, 1048576), 1048576);
        o = o + 1048576;
    }
    return 0;
}

// ---- the clean-genesis precondition ---------------------------------------------
// x3_ring_need reads each candidate's own seen entry (c) because a node
// entry with no cell may be live: a hash inserted before the epoch, or one
// the chain's genesis put there with no ring slot holding it (no expiry
// bound). And it reads each ring slot it reaches once an epoch (a), even
// one a fresh chain never wrote. Both reads are skipped only when this
// holds for the chain (docs/engine/xe_x3.md "When the reads are skipped"):
//   (P) every nonzero seen entry's hash is held by some ring slot, and a
//       ring slot no transaction wrote is empty.
// The precompile keeps (P): seen[h] becomes nonzero only by the insert
// that writes h into ring[ptr], and becomes zero only when that slot's hash
// is evicted; nothing else writes the NonceManager's seen, ring or pointer.
// So (P) holds for a chain whose genesis holds no NonceManager storage, and
// for every state descending from one. A GenesisClean is minted only by
// x3_gclean, at the cache's first epoch, when either
//   - the genesis state this process sealed held none (node/state_full.tl
//     sf_gnm, checked on the loaded alloc and state files when the genesis
//     load ends: every state the node runs on descends from it by blocks,
//     however many blocks used the ring before the cache's first epoch), or
//   - the state that epoch starts on holds none at all (state_has_storage:
//     no nonzero slot; so no seen entry, no ring slot, pointer 0). A state
//     with none has ancestors with none (a nonzero slot of the NonceManager
//     never goes back to zero but for an evicted seen entry, whose ring
//     slot keeps a hash), so genesis had none.
// (P) then holds for every state x3 meets later on this chain, rewinds and
// forks included. Any other state (a genesis or datadir that holds
// NonceManager storage, a disk3 node started from a datadir past blocks
// that used it, a snapshot) gets no token, and the reads stay.
// TL_XE3_CANARY=3 mints the token without the check (a test: on a genesis
// holding a live seen entry outside the ring the chain must then differ).
sealed GenesisClean = x3_gclean;
const X3_RN0 = 300000;             // the ring's capacity before T11 (examples/precompiles/nonce.tl PRE_T11_CAPACITY)
var x3_gc: GenesisClean;           // the token, once minted (0: none)
var x3_gtry: u64;                  // 1: x3_gclean ran (once a process)
var x3_et: u64;                    // with the token: the node's ring slots from here to XE_RN were empty when the epoch began (XE_RN: not known)

// The token: the genesis this process sealed, or the node state the
// cache's first epoch starts on, holds no NonceManager storage. 0
// otherwise.
fn x3_gclean() -> GenesisClean {
    if tcx_x3() == 3 {
        return 1;                    // the canary: minted without the check
    }
    if xn_gnm() == 1 {
        return 1;                    // the sealed genesis held none
    }
    if state_has_storage(xe_fixa_nm()) != 0 {
        return 0;
    }
    return 1;
}

// The node's ring slot p: 1 empty (a zero hash), 0 a hash, 2 it did not
// read. One read (a drop's, not counted in x3_rfill_n).
@pre(p < XE_RN) fn x3_slot_empty(p: u64) -> u64 {
    let pre = mem_sl(x3_sbm(), X3_SB, X3_SP, 64);
    let k = x3_s(X3_SK2);
    let v = x3_s(X3_SV);
    hd_u64_32(pre, p);
    hd_u64_32(pre + 32, HD_RING);
    xe_kput(0, pre, 64, k);
    xe_kmany(1);
    if xn_rd(xe_fixa_nm(), k, 0, v) == 0 {
        return 2;
    }
    if hd_iszero(v, 32) == 1 {
        return 1;
    }
    return 0;
}

// x3_et for an epoch that starts with the node's pointer at np, on a chain
// with (P): 0 when the state was just checked to hold no NonceManager
// storage (fresh: every slot empty), else np when the ring never wrapped
// (every slot from np on empty), else XE_RN. Under (P) a slot is written
// only at the pointer, which moves by one and wraps at X3_RN0 before T11
// and XE_RN from T11 (forks only move forward), and a written slot holds a
// nonzero replay hash (a keccak256). A wrap at XE_RN writes slot XE_RN - 1
// first; one at X3_RN0, or a pointer past it, writes slot X3_RN0 - 1. So
// slot XE_RN - 1 empty, and slot X3_RN0 - 1 empty when np < X3_RN0, mean
// no wrap: the pointer only moved up from 0, and no slot from np on was
// written. Two reads at most.
fn x3_ring_tail(gc: GenesisClean, np: u64, fresh: u64) -> u64 {
    if np >= XE_RN {
        return XE_RN;
    }
    if fresh == 1 {
        if np == 0 {
            return 0;
        }
        return XE_RN;
    }
    if x3_slot_empty(XE_RN - 1) != 1 {
        return XE_RN;
    }
    if np < X3_RN0 && x3_slot_empty(X3_RN0 - 1) != 1 {
        return XE_RN;
    }
    return np;
}

// 1 when, with the token, every ring slot that may hold a hash is held this
// epoch: the ring was empty when the epoch began (x3_et 0), or every slot
// has been held since (x3_hln counts them, once each). Then a hash with a
// nonzero seen entry has a cell (it is in a slot, held: when the slot was
// held its hash's seen value was read and a cell put, or the kernel or
// x3_ring_sync wrote it with one; after that the entry changes only by an
// insert, which puts or renames the cell, or an eviction, which deletes
// both), and a slot not held is empty.
@total fn x3_ring_cov(gc: GenesisClean) -> u64 {
    if x3_et == 0 || x3_hln >= XE_RN {
        return 1;
    }
    return 0;
}

// x3_ring_need's answer when the ring is covered (x3_ring_cov): no read.
// Each of the nc slots from the kernel's pointer p0 not held is empty: held
// with a zero hash (no cell names it). Every candidate kept: one whose hash
// has a cell is the kernel's to refuse, one with none has seen value 0.
// No key left for x3_keys to reuse (x3_rkp, x3_okp).
fn x3_ring_skip_at(gc: GenesisClean, j0: u64, nc: u64, p0: u64) -> u64 {
    let p = p0;
    let j = j0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        x3_rkp[j] = 0;
        x3_okp[j] = 0;
        if p >= XE_RN {
            return XE_U64;
        }
        store64(x3_tsp(j) + X3_TPOS, p);
        if load64(x3_rsl(p)) != x3_ep {
            hd_zero(xe_ring(p), 32);
            x3_hold(p);
            x3_n_esk = wadd(x3_n_esk, 1);
        }
        p = wadd(p, 1);
        if p >= XE_RN {
            p = 0;
        }
        j = j + 1;
    }
    x3_n_cov = wadd(x3_n_cov, 1);
    return wsub(nc, j0);
}

// ---- the expired-genesis precondition --------------------------------------------
// A genesis whose ring is full of hashes (a state-bloat dump's: every slot
// a hash, its seen entry 1) gets no GenesisClean, and x3_ring_need reads
// three node values a candidate: its ring slot (a), the seen entry of the
// hash the slot holds (b) and the candidate's own (c). (b) and (c) are
// skipped for a hash with no cell when this holds instead:
//   (E) every seen value the genesis holds is at most T (node/state_full.tl
//       sf_gx 1, T its sf_gxt), and T is at or below the block time.
// The precompile (node/handler_ft.tl hd_ftn_mark) refuses only on a
// stored value above now, at (c) a replay and at (b) a full ring; a value
// at or below now reads as 0 does: the candidate's insert writes its seen
// entry and ring slot, and the eviction zeroes the old hash's entry
// whatever it held (x3_put_nonce writes that zero for every evicted hash,
// read or not, so the state and its root are the same). A seen value above
// T is an insert's (vb > now >= T) of a transaction since genesis, and
// stays above 0 only while some ring slot that insert wrote holds the
// hash (an eviction zeroes it). So under (E), with every slot written
// since genesis held this epoch (x3_gx_hold: each held slot's hash with a
// nonzero entry has a cell, as x3_ring_cov says for GenesisClean), a hash
// with no cell has a seen value at most T <= now, and (b) and (c) answer 0
// unread; (a) stays (the slot's hash is the one the eviction zeroes). A
// GenesisExpired is minted only by x3_gexp, at the cache's first ring
// fill, when the genesis this process sealed passed sf_gx_scan and T is
// at or below that block's time; x3_gx_cov checks T against each block's
// time again (a rewind's block may be older).
// TL_XE3_CANARY=4 mints the token and takes (E) without either check (on a
// genesis holding a seen entry above every block time the chain must then
// differ: tests/node/xe_x3 gsn); TL_XE3_CANARY=2 also skips the epoch's
// hold of the slots written since genesis (x3_gx_hold).
sealed GenesisExpired = x3_gexp;
const X3_GXP = 65536;              // slots written since genesis an epoch holds at most (x3_gx_hold), else that epoch reads
var x3_n_rnc: u64;                 // candidates x3_ring_need was given, every epoch
var x3_gx: GenesisExpired;         // the token, once minted (0: none)
enum X3Gx {
    NotRun,
    Ran, // x3_gexp ran (once a process)
}
var x3_gxtry: X3Gx;
var x3_gxe: u64;                   // x3_ep + 1 of the epoch x3_gx_hold ran for (0: none)
var x3_gxc: u64;                   // 1: this epoch holds every slot written since genesis
var x3_n_gxc: u64;                 // epochs that did (x3_gx_hold)
var x3_n_gxp: u64;                 // slots they held (two reads each, in x3_rfill_n)
var x3_n_gxn: u64;                 // candidates whose (b) and (c) were not read (x3_gx_cov)

// The token: the sealed genesis's seen values are all at most xn_gxt, at or
// below this block's time. 0 otherwise.
fn x3_gexp() -> GenesisExpired {
    if tcx_x3() == 4 {
        return 1;                    // the canary: minted without the check
    }
    if xn_gx() == 1 && xn_gxt() <= x3_now {
        return 1;
    }
    return 0;
}

// The node's ring slot p holds the 32 bytes at g: 1, 0 not, 2 it did not
// read. One read (counted in x3_rfill_n).
@pre(p < XE_RN) @span(g, 32) fn x3_slot_is(p: u64, g: u64) -> u64 {
    let pre = mem_sl(x3_sbm(), X3_SB, X3_SP, 64);
    let k = x3_s(X3_SK2);
    let v = x3_s(X3_SV);
    hd_u64_32(pre, p);
    hd_u64_32(pre + 32, HD_RING);
    xe_kput(0, pre, 64, k);
    xe_kmany(1);
    if xn_rd(xe_fixa_nm(), k, 0, v) == 0 {
        return 2;
    }
    x3_l_rfn = wadd(x3_l_rfn, 1);
    if mem_eq(v, g, 32) == 1 {
        return 1;
    }
    return 0;
}

// 1 when ring slot s is on the arc of n slots from the genesis pointer gp
// (mod XE_RN).
@total fn x3_gx_arc(s: u64, gp: u64, n: u64) -> u64 {
    let d = wsub(s, gp);
    if s < gp {
        d = wsub(wadd(s, XE_RN), gp);
    }
    if d < n {
        return 1;
    }
    return 0;
}

// This epoch holds every ring slot written since genesis: 1, else 0 (the
// epoch reads as without the token). The kernel's pointer p0 (the node's)
// and the genesis pointer gp bound the arc from gp to p0 (n slots, mod
// XE_RN); every slot written since genesis is on it unless the pointer came
// round, which writes one of the slots gp - 1 (mod XE_RN), X3_RN0 - 1 (a
// wrap before T11) and XE_RN - 1 (one from T11) before any slot twice or
// any slot off the arc (docs/engine/xe_x3.md "The expired-genesis token").
// So each of them off the arc must still hold its genesis word (xn_gxv: a
// written slot holds a transaction's replay hash, never the genesis's
// word), at most three reads, and then the arc's slots are read and held
// with their hashes' seen values (x3_ring_sync, two reads a slot), at most
// X3_GXP of them, the epoch's first block's nc candidates the fill is for.
fn x3_gx_hold(gx: GenesisExpired, nc: u64) -> u64 {
    let p0 = load64(xe_misc() + XM_PTR);
    let gp = xn_gxp();
    if p0 >= XE_RN || gp >= XE_RN {
        return 0;
    }
    let n = wsub(p0, gp);
    if p0 < gp {
        n = wsub(wadd(p0, XE_RN), gp);
    }
    if n > X3_GXP {
        return 0;
    }
    // after a drop, only when the hold costs no more than the reads it
    // saves: two a slot held, two a candidate saved, in this block (its nc
    // candidates) or an average epoch before it (x3_n_rnc over them). A
    // cost rule only: an epoch that does not hold reads as without the
    // token.
    let ne = x3_n_ep;
    if ne > 1 && n > nc && wmul(n, wsub(ne, 1)) > x3_n_rnc {
        return 0;
    }
    let gv = xn_gxv();
    let s0 = XE_RN - 1;
    if gp > 0 {
        s0 = gp - 1;
    }
    if x3_gx_arc(s0, gp, n) == 0 && x3_slot_is(s0, mem_sl(gv, 96, 0, 32)) != 1 {
        return 0;
    }
    if x3_gx_arc(X3_RN0 - 1, gp, n) == 0 && x3_slot_is(X3_RN0 - 1, mem_sl(gv, 96, 32, 32)) != 1 {
        return 0;
    }
    if x3_gx_arc(XE_RN - 1, gp, n) == 0 && x3_slot_is(XE_RN - 1, mem_sl(gv, 96, 64, 32)) != 1 {
        return 0;
    }
    if n > 0 && tcx_x3() != 2 {
        if x3_ring_sync(gp, n) == 0 {
            return 0;
        }
    }
    x3_n_gxc = wadd(x3_n_gxc, 1);
    x3_n_gxp = wadd(x3_n_gxp, n);
    return 1;
}

// 1 when this block's ring fill takes (E): the token (minted at the first
// fill), this epoch holding every slot written since genesis (x3_gx_hold,
// once an epoch, at its first fill) and its time at or past xn_gxt. Never
// with GenesisClean (its own skips) or TL_XE=4's coverage.
fn x3_gx_cov(nc: u64) -> u64 {
    if x3_gc != 0 {
        return 0;
    }
    if x3_gxtry == X3Gx.NotRun {
        x3_gxtry = X3Gx.Ran;
        x3_gx = x3_gexp();
    }
    let gx = x3_gx;
    if gx == 0 {
        return 0;
    }
    let e = wadd(x3_ep, 1);
    if x3_gxe != e {
        x3_gxe = e;
        x3_gxc = x3_gx_hold(gx, nc);
    }
    if x3_gxc == 0 {
        return 0;
    }
    if xn_gxt() > x3_now && tcx_x3() != 4 {
        return 0;
    }
    return 1;
}

// The cache dropped: a new epoch (every account's cells and every ring
// slot stale: x3_ar, x3_rsl), the seen table emptied, the kernel's ring
// pointer the node's. Nothing else is read: each block fills the ring
// slots and seen entries it can reach before its kernel runs
// (x3_ring_need). 1, else 0 (the node's pointer did not read).
fn x3_drop() -> u64 {
    x4s_predrop();                   // TL_XE_S: L's tables made S's first (xe_x4.tl)
    return x3_drop_now();
}

// x3_drop without TL_XE_S's step (xe_x4.tl x4s_rollback's own drop).
fn x3_drop_now() -> u64 {
    let t0 = imp_now_us();
    x3_seen_clear();                 // (by the old epoch's list of held slots)
    x3_ep = wadd(x3_ep, 1);
    x3_n_ep = wadd(x3_n_ep, 1);
    if x3_n_ep > 1 {
        x3_n_drop = wadd(x3_n_drop, 1);
    }
    let ok = 0;
    let np = x3_node_ptr();
    x3_et = XE_RN;
    if np < XE_RN {
        store64(xe_misc() + XM_PTR, np);
        ok = 1;
        // the clean-genesis token, once (x3_gclean), and what the ring's
        // empty slots are this epoch (x3_ring_tail)
        let fresh = 0;
        if x3_gtry == 0 {
            x3_gtry = 1;
            x3_gc = x3_gclean();
            if state_has_storage(xe_fixa_nm()) == 0 {
                fresh = 1;           // (no slot written yet, whatever minted the token)
            }
        }
        let gc = x3_gc;
        if gc != 0 {
            x3_et = x3_ring_tail(gc, np, fresh);
        }
    }
    let t1 = imp_now_us();
    if t1 > t0 {
        x3_l_rfus = wadd(x3_l_rfus, t1 - t0);
        x3_u_rf = wadd(x3_u_rf, t1 - t0);
    }
    return ok;
}

// Before the kernel runs over the block's nc candidates (x3_cand, in the
// order it runs them), the ring and seen cells it can read, filled from the
// node state (docs/engine/xe_x3.md "The ring and the seen table"):
//   the ring slots it can write, nc from the kernel's pointer (mod XE_RN):
//     each one the cache does not hold this epoch (x3_rsl) read (its hash,
//     the one a transaction there evicts) and held from here;
//   each hash those slots hold that the seen table has no cell for: its
//     seen value (a cell naming the slot when nonzero);
//   each candidate's replay hash that the table has no cell for: its seen
//     value (XR_SEEN is its key: no hash). A candidate whose value is
//     still live (above the block time) is a replay of a transaction the
//     cache never saw; it is refused here (x3_rsn: the kernel's
//     XeStat.InvReplay), and with TL_XE3_ARRIVAL=1 the candidates after it
//     go to the general segment too (X3_W_AFTER). A value at or below the
//     block time reads as no cell does: the kernel's own insert sets it.
// On a backend that batches (xn_pf_on) the keys are queued and issued
// together in two rounds: the slots not held, the seen entries of the held
// slots' hashes and the candidates' entries; then the seen entries of the
// hashes the slots read held. TL_XE3_CANARY=2 skips the candidates'
// entries (a test: the chain must then differ). The candidates kept
// (x3_cand compacted), or XE_U64 when a value did not read or fit.
// Cache prefetches for the loops over a block's cold nonce slots (xe_nst.tl
// xn_spf: the slots table's cell X3_PFD keys ahead, the record it names
// X3_PFD / 2 ahead), so their reads and writes do not wait on memory one
// key at a time; the line holding the key itself (x3_tsp's, a record's
// XR_SEEN) X3_PFK ahead, since a pass's prefetch at X3_PFD otherwise waits
// on it (both were last touched a pass or more before). Hints only.
const X3_PFD = 32;
const X3_PFK = 48;

// A prefetch ahead of the read or write of position x's slot whose
// handle cell is hp (x3_hdl) and key k32: the handle's record when there
// is one (stage 0 only: its lines a read uses, or with w 1 every line a
// write touches, xn_hpfw), else the key's table cell and record (xn_spf).
@span(hp, 8, k32, 32) fn x3_spf_h(hp: u64, nm: u64, k32: u64, stage: u64, w: u64) -> u64 {
    let h = load64(hp);
    if h != 0 {
        if stage == 0 {
            if w == 1 {
                xn_hpfw(h);
            } else {
                xn_hpf(h);
            }
        }
        return 0;
    }
    return xn_spfb(nm, k32, stage);
}

// The guessed record of candidate j's ring slot (x3_gr's), 0 for none.
fn x3_gslot(j: u64) -> u64 {
    if x3_gok == 0 || x3_gr == 0 || j <= x3_gj {
        return 0;
    }
    return wadd(x3_gr, wmul(wsub(j, x3_gj), x3_gs));
}

// The guessed seen record of the hash ring slot record r holds, 0 for none.
@total fn x3_gseen(r: u64) -> u64 {
    if x3_gook == 0 || r == 0 {
        return 0;
    }
    return wadd(r, x3_go);
}

// x3_ring_need's ring slots read (X3_TFL 1: their keys at X3_TRK).
fn x3_spf_ring(j: u64, n: u64, nm: u64) -> u64 {
    let c = wadd(j, X3_PFK);
    if c < n && c < PR_MAXTX {
        prefetch(x3_tsp(c) + X3_TRK);
    }
    let a = wadd(j, X3_PFD);
    if a < n && a < PR_MAXTX && load64(x3_tsp(a) + X3_TFL) == 1 {
        let pa = load64(x3_tsp(a) + X3_TPOS);
        if pa < XE_RN {
            let ga = 0;
            if load64(x3_hdl(pa)) == 0 {
                ga = x3_gslot(a);
            }
            if ga != 0 {
                xn_hpf(ga);
            } else {
                x3_spf_h(x3_hdl(pa), nm, x3_tsp(a) + X3_TRK, 0, 0);
            }
        }
    }
    let b = wadd(j, X3_PFD / 2);
    if b < n && b < PR_MAXTX && load64(x3_tsp(b) + X3_TFL) == 1 {
        let pb = load64(x3_tsp(b) + X3_TPOS);
        if pb < XE_RN && (load64(x3_hdl(pb)) != 0 || x3_gslot(b) == 0) {
            x3_spf_h(x3_hdl(pb), nm, x3_tsp(b) + X3_TRK, 1, 0);
        }
    }
    return 0;
}

// x3_ring_need's seen entries of the slots' hashes read (X3_TFL f, their
// keys at X3_TOK); w 1 for x3_put_nonce's writes of them.
fn x3_spf_tok(j: u64, n: u64, nm: u64, f: u64, w: u64) -> u64 {
    let c = wadd(j, X3_PFK);
    if c < n && c < PR_MAXTX {
        prefetch(x3_tsp(c) + X3_TOK);
    }
    let a = wadd(j, X3_PFD);
    if a < n && a < PR_MAXTX && load64(x3_tsp(a) + X3_TFL) == f {
        let pa = load64(x3_tsp(a) + X3_TPOS);
        if pa < XE_RN {
            let ga = 0;
            if f == 3 && load64(x3_hdl(pa) + 8) == 0 {
                ga = x3_gseen(load64(x3_hdl(pa)));
            }
            if ga != 0 {
                xn_hpf(ga);
            } else {
                x3_spf_h(x3_hdl(pa) + 8, nm, x3_tsp(a) + X3_TOK, 0, w);
            }
        }
    }
    let b = wadd(j, X3_PFD / 2);
    if b < n && b < PR_MAXTX && load64(x3_tsp(b) + X3_TFL) == f {
        let pb = load64(x3_tsp(b) + X3_TPOS);
        if pb < XE_RN && (f != 3 || load64(x3_hdl(pb) + 8) != 0 || x3_gseen(load64(x3_hdl(pb))) == 0) {
            x3_spf_h(x3_hdl(pb) + 8, nm, x3_tsp(b) + X3_TOK, 1, w);
        }
    }
    return 0;
}

// x3_ring_need's candidates' seen entries read (X3_TCF 1).
fn x3_spf_seen(j: u64, n: u64, nm: u64) -> u64 {
    let c = wadd(j, X3_PFK);
    if c < n && c < PR_MAXTX && load64(x3_tsp(c) + X3_TCF) == 1 && x3_cand[c] < PR_MAXTX {
        prefetch(x3_rec(x3_cand[c]) + XR_SEEN);
    }
    let a = wadd(j, X3_PFD);
    if a < n && a < PR_MAXTX && load64(x3_tsp(a) + X3_TCF) == 1 && x3_cand[a] < PR_MAXTX {
        xn_spf(nm, x3_rec(x3_cand[a]) + XR_SEEN, 0);
    }
    let b = wadd(j, X3_PFD / 2);
    if b < n && b < PR_MAXTX && load64(x3_tsp(b) + X3_TCF) == 1 && x3_cand[b] < PR_MAXTX {
        xn_spf(nm, x3_rec(x3_cand[b]) + XR_SEEN, 1);
    }
    return 0;
}

// x3_put_nonce's evicted hashes' seen entries (X3_TFL 1: zeroed).
fn x3_spf_old(i: u64, h: u64, nm: u64) -> u64 {
    return x3_spf_tok(i, h, nm, 1, 1);
}

// x3_put_nonce's slot hashes: each new seen entry and empty ring slot
// hashed once, at its stage-0 prefetch (x3_spf_new), and the hash kept by
// position mod X3_HVN for its stage-1 prefetch and its write
// (xe_nst.tl xn_shv): the pass and position + 1 it is for (x3_hv_t, an
// entry of another pass or position is not taken), the NonceManager's
// record it was made under (x3_hv_a: 0 none, the write then hashes), the
// seen entry's and the ring slot's hashes (x3_hv_s, x3_hv_r: the ring's 0
// when its slot has a record handle, which the write takes instead).
const X3_HVN = 64;                 // > X3_PFD: a position's entry outlives its write
var x3_hv_g: u64;                  // the pass (x3_put_nonce_at's call)
var x3_pw: u64;                    // 1: this pass's existing records written by the parties (xe_pw.tl pw_post, pw_join)
var x3_hv_t: [u64; 64];
var x3_hv_a: [u64; 64];
var x3_hv_s: [u64; 64];
var x3_hv_r: [u64; 64];

// Position p's entry index when the entry is this pass's for p, else X3_HVN.
@total fn x3_hv_at(p: u64) -> u64 {
    let j = p & (X3_HVN - 1);
    if x3_hv_t[j] != wadd(wmul(x3_hv_g, 1048576), wadd(p, 1)) || x3_hv_a[j] == 0 {
        return X3_HVN;
    }
    return j;
}

// x3_put_nonce's new seen entries and ring slots.
fn x3_spf_new(i: u64, h: u64, nm: u64) -> u64 {
    let c = wadd(i, X3_PFK);
    if c < h && c < PR_MAXTX {
        prefetch(x3_rec(c) + XR_SEEN);
        prefetch(x3_tsp(c) + X3_TRK);
        prefetch(x3_tsp(c) + X3_TPOS);
    }
    let a = wadd(i, X3_PFD);
    if a < h && a < PR_MAXTX {
        let j = a & (X3_HVN - 1);
        let ac = xn_sha(nm);
        x3_hv_t[j] = wadd(wmul(x3_hv_g, 1048576), wadd(a, 1));
        x3_hv_a[j] = ac;
        x3_hv_r[j] = 0;
        if ac != 0 {
            let hs = xn_shv(ac, x3_rec(a) + XR_SEEN);
            x3_hv_s[j] = hs;
            xn_spfh(hs, 0, 1);
        } else {
            x3_hv_s[j] = 0;
            xn_spf(nm, x3_rec(a) + XR_SEEN, 0);
        }
        let pa = load64(x3_tsp(a) + X3_TPOS);
        if pa < XE_RN && (x3_pw == 0 || load64(x3_tsp(a) + X3_TFL) == 0) {
            if ac != 0 && load64(x3_hdl(pa)) == 0 {
                let hr = xn_shv(ac, x3_tsp(a) + X3_TRK);
                x3_hv_r[j] = hr;
                xn_spfh(hr, 0, 0);
            } else {
                x3_spf_h(x3_hdl(pa), nm, x3_tsp(a) + X3_TRK, 0, 1);
            }
        }
    }
    let b = wadd(i, X3_PFD / 2);
    if b < h && b < PR_MAXTX {
        let jb = x3_hv_at(b);
        if jb < X3_HVN {
            xn_spfh(x3_hv_s[jb], 1, 1);
        } else {
            xn_spf(nm, x3_rec(b) + XR_SEEN, 1);
        }
        let pb = load64(x3_tsp(b) + X3_TPOS);
        if pb < XE_RN && (x3_pw == 0 || load64(x3_tsp(b) + X3_TFL) == 0) {
            if jb < X3_HVN && x3_hv_r[jb] != 0 && load64(x3_hdl(pb)) == 0 {
                xn_spfh(x3_hv_r[jb], 1, 0);
            } else {
                x3_spf_h(x3_hdl(pb), nm, x3_tsp(b) + X3_TRK, 1, 1);
            }
        }
    }
    return 0;
}

fn x3_ring_need(nc: u64) -> u64 {
    return x3_ring_need_at(0, nc);
}

// x3_ring_need over positions j0 .. j0 + nn of x3_cand and x3_tsp (a
// streamed block's chunk, xe_x3v.tl xe_sv_chunk: positions 0 .. j0 ran
// already, so the kernel's pointer is the one candidate j0 writes at),
// the candidates kept compacted from j0: their count, XE_U64 when a
// value did not read.
fn x3_ring_need_at(j0: u64, nn: u64) -> u64 {
    if nn > PR_MAXTX || j0 > PR_MAXTX - nn {
        return XE_U64;
    }
    let nc = j0 + nn;               // the end: positions j0 .. nc
    if x4_covered() == 1 {
        // TL_XE=4: the ring and seen table exact in the arenas (xe_x4.tl),
        // for a streamed chunk too (positions j0 .. nc: the kernel's runs
        // of the earlier chunks kept them exact, as its own segment does)
        return x4_ring_skip(j0, nc);
    }
    x3r_need_reads();                // TL_X3_STRICT=1: a covered epoch reads nothing here (xe_x3r.tl)
    let mm = xe_mm();
    let nm = xe_fixa_nm();
    let pf = xn_pf_on();
    let p0 = load64(xe_misc() + XM_PTR);
    if p0 >= XE_RN {
        return XE_U64;
    }
    // with the clean-genesis token: no read when the ring is covered, and
    // a slot not held from x3_et on is empty (x3_ring_tail)
    let tl = XE_RN;
    let gc = x3_gc;
    if gc != 0 {
        if x3_ring_cov(gc) == 1 {
            return x3_ring_skip_at(gc, j0, nc, p0);
        }
        tl = x3_et;
    }
    // with the expired-genesis token: a hash with no cell has a seen value
    // at or below the block time, so no seen entry is read (x3_gx_cov)
    let gx = x3_gx_cov(nn);
    if gx == 1 {
        x3_n_gxn = wadd(x3_n_gxn, nn);
    }
    x3_n_rnc = wadd(x3_n_rnc, nn);
    // round 1's keys: X3_TFL 1 the slot (not held), 2 its hash's seen
    // entry (held, the hash has no cell), 0 nothing (or a slot not held
    // from tl on: held as empty, no read)
    let q = 0;
    let nf = 0;                      // positions with a round-1 key (X3_TFL 1 or 2)
    let kb = 0;
    let p = p0;
    let j = j0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        let x = x3_tsp(j);
        store64(x + X3_TPOS, p);
        let fl = 0;
        let rs = xe_ring(p);
        if load64(x3_rsl(p)) != x3_ep && p >= tl {
            hd_zero(rs, 32);
            x3_hold(p);
            x3_n_esk = wadd(x3_n_esk, 1);
        } else if load64(x3_rsl(p)) != x3_ep {
            fl = 1;
            hd_u64_32(x + X3_TPRE, p);
            hd_u64_32(x + X3_TPRE + 32, HD_RING);
        } else if gx == 0 && std_bytes_is_zero32(rs) == 0 && xe_seen_find(mm, rs) == 0 {
            fl = 2;
            hd_copy(x + X3_TPRE, rs, 32);
            hd_u64_32(x + X3_TPRE + 32, HD_SEEN);
        }
        store64(x + X3_TFL, fl);
        store64(x + X3_TCF, 0);
        x3_rkp[j] = 0;
        x3_okp[j] = 0;
        if fl != 0 {
            nf = nf + 1;
        }
        if fl != 0 && kb < XE_KB {
            if fl == 1 {
                xe_kput(kb, x + X3_TPRE, 64, x + X3_TRK);
                x3_rkp[j] = wadd(p, 1);
            } else {
                xe_kput(kb, x + X3_TPRE, 64, x + X3_TOK);
                x3_okp[j] = wadd(p, 1);
            }
            kb = kb + 1;
        }
        if kb >= XE_KB {
            xe_kmany(XE_KB);
            kb = 0;
        }
        p = wadd(p, 1);
        if p >= XE_RN {
            p = 0;
        }
        j = j + 1;
    }
    if kb <= XE_KB {
        xe_kmany(kb);
    }
    // with the expired-genesis token and every slot held (TL_XE=4's ring
    // load): no slot read and no seen entry read (the candidates' too: gx),
    // so the pass below would only clear X3_TCF (done above) and count
    // q 0. The same answer without it.
    if gx == 1 && nf == 0 {
        return nn;
    }
    let jq = j0;
    while jq < nc && jq < PR_MAXTX fuel PR_MAXTX {
        let xq = x3_tsp(jq);
        let fq = load64(xq + X3_TFL);
        if fq == 1 {
            q = wadd(q, 1);
            if pf == 1 {
                xn_pf(nm, xq + X3_TRK);
            }
        } else if fq == 2 {
            q = wadd(q, 1);
            if pf == 1 {
                xn_pf(nm, xq + X3_TOK);
            }
        }
        store64(xq + X3_TCF, 0);
        let jg = wadd(jq, X3_PFK);
        if jg < nc && jg < PR_MAXTX && x3_cand[jg] < PR_MAXTX {
            prefetch(x3_rec(x3_cand[jg]) + XR_REPLAY);
        }
        let jf = wadd(jq, X3_PFD);
        if jf < nc && jf < PR_MAXTX && x3_cand[jf] < PR_MAXTX {
            xe_pf_seen(mm, load64(x3_rec(x3_cand[jf]) + XR_REPLAY));
        }
        let pk = x3_cand[jq];
        if pk < PR_MAXTX && tcx_x3() != 2 && gx == 0 {
            let rc = x3_rec(pk);
            if xe_seen_find(mm, rc + XR_REPLAY) == 0 {
                store64(xq + X3_TCF, 1);
                q = wadd(q, 1);
                if pf == 1 {
                    xn_pf(nm, rc + XR_SEEN);
                }
            }
        }
        jq = jq + 1;
    }
    if q == 0 {
        return nn;
    }
    let hk = xn_hk_on();
    if hk == 1 {
        x3_hk_r1_at(j0, nc);
    }
    let sp = xn_sp_on();
    if pf == 1 {
        xn_pf_flush();
    }
    // round 1's reads: the slots (X3_TFL 4: read, its hash's cell not yet
    // looked for; the kernel table's cell prefetched), the held slots'
    // entries; then each hash read with no cell (X3_TFL 3: its seen entry
    // due, its key hashed for round 2). Each read offers the slot's record
    // handle (x3_hdl) and keeps the record it found.
    let rd = 0;
    let n2 = 0;
    let m2 = 0;
    let gon = xn_guess_on();
    x3_gr = 0;
    x3_gj = 0;
    let j1 = j0;
    while j1 < nc && j1 < PR_MAXTX fuel PR_MAXTX {
        x3_spf_ring(j1, nc, nm);
        x3_spf_tok(j1, nc, nm, 2, 0);
        let x1 = x3_tsp(j1);
        let ps = load64(x1 + X3_TPOS);
        if ps >= XE_RN {
            return XE_U64;
        }
        let f1 = load64(x1 + X3_TFL);
        let rs1 = xe_ring(ps);
        if f1 == 1 {
            let hd1 = x3_hdl(ps);
            let h1 = load64(hd1);
            let g1 = 0;
            if h1 == 0 && gon == 1 {
                g1 = x3_gslot(j1);
                h1 = g1;
            }
            if hk == 1 {
                xn_hk_hint(x1 + X3_TRK, x3_hkrp(j1));
            }
            if xn_ring_rd(ps, nm, x1 + X3_TRK, h1, x1 + X3_TOLD) == 0 {
                return XE_U64;
            }
            store64(hd1, xn_lrec);
            if g1 != 0 {
                x3_gn = wadd(x3_gn, 1);
                if xn_lrec == g1 {
                    x3_gh = wadd(x3_gh, 1);
                }
            }
            if gon == 1 {
                // the stride from the last slot read, when it was the
                // previous candidate's: guessing while two agree
                if xn_lrec != 0 && x3_gr != 0 && j1 == wadd(x3_gj, 1) {
                    let st1 = wsub(xn_lrec, x3_gr);
                    x3_gok = 0;
                    if st1 == x3_gs {
                        x3_gok = 1;
                    }
                    x3_gs = st1;
                } else {
                    x3_gok = 0;
                }
                x3_gr = xn_lrec;
                x3_gj = j1;
            }
            rd = wadd(rd, 1);
            hd_copy(rs1, x1 + X3_TOLD, 32);   // (no cell names a slot not held)
            x3_hold(ps);
            store64(x1 + X3_TFL, 4);
            if std_bytes_is_zero32(rs1) == 0 {
                xe_pf_seen(mm, load64(rs1));
            }
        } else if f1 == 2 {
            if hk == 1 {
                xn_hk_hint(x1 + X3_TOK, x3_hkrp(j1));
            }
            if sp == 1 {
                xn_sp_hint(x1 + X3_TOK, rs1);   // X3_TOK is keccak(rs1 . HD_SEEN)
            }
            if x3_nm_u64h(x1 + X3_TOK, x3_hdl(ps) + 8) == 0 {
                return XE_U64;
            }
            rd = wadd(rd, 1);
            let e1 = bswap(load64(x3_s(X3_SV) + 24));
            if e1 != 0 {
                xe_seen_put(mm, rs1, ps, e1);
            }
            store64(x1 + X3_TFL, 0);
        }
        j1 = j1 + 1;
    }
    let j4 = j0;
    while j4 < nc && j4 < PR_MAXTX fuel PR_MAXTX {
        let j5 = wadd(j4, X3_PFD);
        if j5 < nc && j5 < PR_MAXTX {
            let x5 = x3_tsp(j5);
            let p5 = load64(x5 + X3_TPOS);
            if load64(x5 + X3_TFL) == 4 && p5 < XE_RN && std_bytes_is_zero32(xe_ring(p5)) == 0 {
                xe_pf_seen(mm, load64(xe_ring(p5)));
            }
        }
        let x4 = x3_tsp(j4);
        let p4 = load64(x4 + X3_TPOS);
        if load64(x4 + X3_TFL) == 4 && p4 < XE_RN {
            let rs4 = xe_ring(p4);
            store64(x4 + X3_TFL, 0);
            if gx == 0 && std_bytes_is_zero32(rs4) == 0 && xe_seen_find(mm, rs4) == 0 {
                store64(x4 + X3_TFL, 3);
                hd_copy(x4 + X3_TPRE, rs4, 32);
                hd_u64_32(x4 + X3_TPRE + 32, HD_SEEN);
                if m2 < XE_KB {
                    xe_kput(m2, x4 + X3_TPRE, 64, x4 + X3_TOK);
                    x3_okp[j4] = wadd(p4, 1);
                    m2 = m2 + 1;
                }
                n2 = wadd(n2, 1);
                if m2 >= XE_KB {
                    xe_kmany(XE_KB);
                    m2 = 0;
                }
            }
        }
        j4 = j4 + 1;
    }
    if m2 <= XE_KB {
        xe_kmany(m2);
    }
    if hk == 1 && n2 > 0 {
        x3_hk_r2_at(j0, nc);
    }
    // round 2: the seen entries of the hashes the slots read held (one a
    // cell put meanwhile already names is skipped: the same node value)
    if n2 > 0 {
        if pf == 1 {
            let jr = j0;
            while jr < nc && jr < PR_MAXTX fuel PR_MAXTX {
                let xr = x3_tsp(jr);
                if load64(xr + X3_TFL) == 3 {
                    xn_pf(nm, xr + X3_TOK);
                }
                jr = jr + 1;
            }
            xn_pf_flush();
        }
        let j2 = j0;
        while j2 < nc && j2 < PR_MAXTX fuel PR_MAXTX {
            x3_spf_tok(j2, nc, nm, 3, 0);
            let j3 = wadd(j2, X3_PFD);
            if j3 < nc && j3 < PR_MAXTX {
                let x5 = x3_tsp(j3);
                let p5 = load64(x5 + X3_TPOS);
                if load64(x5 + X3_TFL) == 3 && p5 < XE_RN {
                    xe_pf_seen(mm, load64(xe_ring(p5)));
                }
            }
            let x2 = x3_tsp(j2);
            let p2 = load64(x2 + X3_TPOS);
            if load64(x2 + X3_TFL) == 3 && p2 < XE_RN {
                let rs2 = xe_ring(p2);
                if xe_seen_find(mm, rs2) == 0 {
                    let hs2 = x3_hdl(p2);
                    let g2 = 0;
                    if gon == 1 && load64(hs2 + 8) == 0 {
                        g2 = x3_gseen(load64(hs2));
                        store64(hs2 + 8, g2);   // (offered, then the record found)
                    }
                    if hk == 1 {
                        xn_hk_hint(x2 + X3_TOK, x3_hkrp(j2));
                    }
                    if sp == 1 {
                        xn_sp_hint(x2 + X3_TOK, rs2);   // X3_TOK is keccak(rs2 . HD_SEEN)
                    }
                    let nz2 = x3_nm_u64h(x2 + X3_TOK, hs2 + 8);
                    if gon == 1 {
                        let r2 = load64(hs2);
                        let s2 = load64(hs2 + 8);
                        if g2 != 0 {
                            x3_gn = wadd(x3_gn, 1);
                            if s2 == g2 {
                                x3_gh = wadd(x3_gh, 1);
                            }
                        }
                        if r2 != 0 && s2 != 0 {
                            let o2 = wsub(s2, r2);
                            x3_gook = 0;
                            if o2 == x3_go {
                                x3_gook = 1;
                            }
                            x3_go = o2;
                        }
                    }
                    if nz2 == 0 {
                        return XE_U64;
                    }
                    rd = wadd(rd, 1);
                    let e2 = bswap(load64(x3_s(X3_SV) + 24));
                    if e2 != 0 {
                        xe_seen_put(mm, rs2, p2, e2);
                    }
                }
            }
            store64(x2 + X3_TFL, 0);
            j2 = j2 + 1;
        }
    }
    // the candidates' entries: a live one refuses its candidate
    let k = j0;
    let stop = 0;
    let jc = j0;
    while jc < nc && jc < PR_MAXTX fuel PR_MAXTX {
        x3_spf_seen(jc, nc, nm);
        let xc = x3_tsp(jc);
        let pc = x3_cand[jc];
        if pc >= PR_MAXTX {
            return XE_U64;
        }
        let live = 0;
        if load64(xc + X3_TCF) == 1 {
            let v = xc + X3_TSTR;
            xn_seen_note(x3_rec(pc) + XR_SEEN);
            if xn_hk_on() == 1 {
                xn_hk_hint(x3_rec(pc) + XR_SEEN, x3_hkcp(jc));
            }
            if xn_sp_on() == 1 {
                xn_sp_hint(x3_rec(pc) + XR_SEEN, x3_rec(pc) + XR_REPLAY);   // XR_SEEN is keccak(XR_REPLAY . HD_SEEN)
            }
            if xn_rd(nm, x3_rec(pc) + XR_SEEN, 0, v) == 0 {
                return XE_U64;
            }
            rd = wadd(rd, 1);
            if hd_iszero(v, 24) == 0 || bswap(load64(v + 24)) > x3_now {
                live = 1;
            }
        }
        if stop == 1 {
            x3_rsn[pc] = X3_W_AFTER;
        } else if live == 1 {
            x3_rsn[pc] = xe_kwhy(XeStat.InvReplay, 0);
            if x3_arr == 1 {
                stop = 1;
            }
        } else if k < PR_MAXTX {
            x3_cand[k] = pc;
            k = k + 1;
        }
        jc = jc + 1;
    }
    x3_l_rfn = wadd(x3_l_rfn, rd);
    return wsub(k, j0);
}

// The us of this proposal's execution that the selection does not learn
// (xe_pipe.tl xg_propose) and its deadline leaves out (xpp_exec_once): the
// cold account fills past X3_FILL_SS a candidate, a cost of a cache filled
// from nothing rather than of the block's size (the ring and seen fills,
// x3_ring_need, are the block's own work and are learned).
@total fn x3_once_us() -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    return x3_l_once;
}

// ---- the block -----------------------------------------------------------------

// This block's facts in the kernel's misc words and the coinbase's keys
// (xe_nb.tl xe_block_begin's), the per-block reads (token configs, fee
// sides) due again.
fn x3_blk(ts: Timestamp) -> u64 {
    let cn = x3_s(X3_SCN);
    hd_zero(cn, 32);
    if vt_fee_recipient != 0 {
        mem_copy(cn + 12, vt_fee_recipient, 20);
    }
    return x3_blk_at(ts, imp_next_base_fee(ts), imp_p_gas_limit);
}

// The same with the coinbase already in x3_s(X3_SCN) (a 32-byte word),
// base fee bf and gas limit gl: the leader's (x3_blk) or a peer header's
// (xe_x3v.tl).
fn x3_blk_at(ts: Timestamp, bf: u64, gl: u64) -> u64 {
    let s = xe_sbm();
    let cb = mem_sl(s, XE_SB, XB_CB, 32);
    let cn = x3_s(X3_SCN);
    if xi_eqw(cn, cb) == 0 || xe_hvt == 0 {
        hd_copy(cb, cn, 32);
        xi_map(mem_sl(s, XE_SB, XB_VTK, 32), cb, HD_FM_VALIDATOR);
        xi_map(mem_sl(s, XE_SB, XB_CK, 32), cb, HD_FM_COLLECTED);
        xe_hvt = 0;
        let t = 0;
        while t < XE_NTOK fuel XE_NTOK {
            store64(xi_trec(t) + XT_CBOK, 0);
            t = t + 1;
        }
    }
    x3_now = ts;
    x3_bf = bf;
    x3_gl = gl;
    let mi = xe_misc();
    store64(mi + XM_NOW, x3_now);
    store64(mi + XM_BASEFEE, x3_bf);
    store64(mi + XM_GASLIM, x3_gl);
    xe_run = wadd(xe_run, 1);
    xe_gn = 0;
    return 0;
}

// Tokens tok and ftk usable this block (their configs and the fee token's
// side read, once a block): 1, else 0.
@pre(tok < XE_NTOK && ftk < XE_NTOK) fn x3_toks(tok: u64, ftk: u64) -> u64 {
    xe_tcfg(tok);
    xe_tcfg(ftk);
    return xe_fee(ftk);
}

// Cell (t, i) written by the segment: listed once a block.
@insns(920) @pre(t < XE_NTOK && i < XI_MAX) fn x3_dirty(t: u64, i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_ADS + 8 * t) == x3_ser {
        return 0;
    }
    store64(a + X3_ADS + 8 * t, x3_ser);
    let n = x3_dn;
    if n >= X3_DLN {
        rt_fatal(99);
        return 0;
    }
    store64(mem_sl(x3_dlm(), X3_DLB, 8 * n, 8), t | (i << 8));
    x3_dn = n + 1;
    return 0;
}

// A reverted transaction (record r, its result cell c, the write set its
// xe_tx call left at w, its position's scratch x) taken back out of the
// arenas: its seen cell, the ring slot's hash and expiry, the pointer, and
// its fee (the payer's fee-token balance, the fee manager's, collected
// fees). The evicted hash gets its cell back with the expiry the slot had
// (at most now: the kernel refuses to evict a live one; a hash with no
// cell then has one that is not live, which reads the same). 1, else 0
// (the cache must be dropped).
@refines(rx3_ref, rx3_abs) @span(r, XR_SZ, c, XE_RES, w, XE_WSB, x, X3_TS) fn x3_undo(r: u64, c: u64, w: u64, x: u64) -> u64 {
    let mm = xe_mm();
    let e0 = load64(w);
    let p = e0 >> 32;
    if (e0 & 255) != XwKind.Nonce || p >= XE_RN || p != load64(x + X3_TPOS) {
        return 0;
    }
    let hc = xe_seen_find(mm, r + XR_REPLAY);
    if hc != 0 && hc <= XE_SCAP {
        xe_seen_del(mm, hc - 1);
    }
    let rs = xe_ring(p);
    hd_copy(rs, x + X3_TOLD, 32);
    let ex = load64(x + X3_TEXP);
    if ((e0 >> 8) & 1) == 1 && ex != 0 {
        if ex > x3_now {
            return 0;
        }
        xe_seen_put(mm, rs, p, ex);
    }
    store64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8), ex);
    let mi = xe_misc();
    store64(mi + XM_PTR, p);
    let fee = xe_res_fee(mm, r, load64(c));
    let s = xr_sender_idx(r);
    let ftk = xr_fee_col(r);
    let fm = xi_fm;
    if s >= XE_MAXA || ftk >= XE_NTOK || fm >= XE_MAXA {
        return 0;
    }
    let pb = xe_cell(ftk, s);
    let lo = adc(load64(pb), fee, 0);
    let hi = adc(load64(pb + 8), 0, carry());
    store64(pb, lo);
    store64(pb + 8, hi);
    let fb = xe_cell(ftk, fm);
    let flo = sbb(load64(fb), fee, 0);
    let fhi = sbb(load64(fb + 8), 0, carry());
    store64(fb, flo);
    store64(fb + 8, fhi);
    let cl = mem_sl(mi, 512, XM_COLL + 16 * ftk, 16);
    let clo = sbb(load64(cl), fee, 0);
    let chi = sbb(load64(cl + 8), 0, carry());
    store64(cl, clo);
    store64(cl + 8, chi);
    return 1;
}

// The hot segment's keys for its writes: each position's ring slot key
// (keccak256(u(pos) . u(2))) and the evicted hash's seen key
// (keccak256(old . u(1))), XE_KB at a time.
fn x3_keys(h: u64) -> u64 {
    return x4k_keys(h);           // TL_X3_KW=1: the upper part on the key worker (xe_x4.tl), else x3_keys_at(0, h)
}

// x3_keys over positions h0 .. h (a streamed block's chunk).
const X3_TKPF = 12;                // x3_keys_at's prefetch distance for admission's trie keys (xe_src_tkpf)
var x3_n_atk: u64;                 // seen trie keys x3_keys_at took from admission (xe_src_tk)
fn x3_keys_at(h0: u64, h: u64) -> u64 {
    if h > PR_MAXTX || h0 > h {
        return 0;
    }
    let i = h0;
    let j = 0;
    while i < h fuel PR_MAXTX {
        if j >= XE_KB {
            xe_kmany(XE_KB);
            j = 0;
        }
        let x = x3_tsp(i);
        let pi = load64(x + X3_TPOS);
        let rc = x3_rkc(pi & (X3_RKW - 1));
        let got = 0;
        if x3_rkp[i] != wadd(pi, 1) && pi < XE_RN {
            let sc = x3_ksc(pi);
            if load64(sc + 96) == wadd(pi, 1) {
                hd_copy(x + X3_TRK, mem_sl(sc, X3_KSC, 64, 32), 32);
                got = 1;
            }
        }
        if x3_rkp[i] != wadd(pi, 1) && got == 0 {
            if load64(rc) == wadd(pi, 1) {
                hd_copy(x + X3_TRK, mem_sl(rc, X3_RKC, 8, 32), 32);
                x3_n_rkt = wadd(x3_n_rkt, 1);
            } else {
                hd_u64_32(x + X3_TPRE, pi);
                hd_u64_32(x + X3_TPRE + 32, HD_RING);
                xe_kput(j, x + X3_TPRE, 64, x + X3_TRK);
                j = j + 1;
            }
        }
        i = i + 1;
    }
    if j <= XE_KB {
        xe_kmany(j);
    }
    let i2 = h0;
    let j2 = 0;
    while i2 < h fuel PR_MAXTX {
        let x2 = x3_tsp(i2);
        store64(x2 + X3_TFL, 0);
        if std_bytes_is_zero32(x2 + X3_TOLD) == 0 {
            store64(x2 + X3_TFL, 1);
            let p2 = load64(x2 + X3_TPOS);
            let got2 = 0;
            if x3_okp[i2] == wadd(p2, 1) {
                got2 = 1;
            }
            if got2 == 0 && p2 < XE_RN {
                let sc2 = x3_ksc(p2);
                if mem_eq(mem_sl(sc2, X3_KSC, 0, 32), x2 + X3_TOLD, 32) == 1 {
                    hd_copy(x2 + X3_TOK, mem_sl(sc2, X3_KSC, 32, 32), 32);
                    got2 = 1;
                }
            }
            if got2 == 0 {
                if j2 >= XE_KB {
                    xe_kmany(XE_KB);
                    j2 = 0;
                }
                hd_copy(x2 + X3_TPRE, x2 + X3_TOLD, 32);
                hd_u64_32(x2 + X3_TPRE + 32, HD_SEEN);
                xe_kput(j2, x2 + X3_TPRE, 64, x2 + X3_TOK);
                j2 = j2 + 1;
            }
        }
        i2 = i2 + 1;
    }
    if j2 <= XE_KB {
        xe_kmany(j2);
    }
    // each slot's keys kept for its next turn (x3_rsc)
    let ia = h0;
    while ia < h fuel PR_MAXTX {
        let xa = x3_tsp(ia);
        let pa = load64(xa + X3_TPOS);
        if pa < XE_RN {
            let ca = x3_ksc(pa);
            let ra = x3_rec(ia);
            hd_copy(mem_sl(ca, X3_KSC, 0, 32), ra + XR_REPLAY, 32);
            hd_copy(mem_sl(ca, X3_KSC, 32, 32), ra + XR_SEEN, 32);
            if load64(ca + 96) != wadd(pa, 1) {
                hd_copy(mem_sl(ca, X3_KSC, 64, 32), xa + X3_TRK, 32);
                store64(ca + 96, wadd(pa, 1));
            }
        }
        ia = ia + 1;
    }
    // the trie keys of the records the writes make (xe_nb.tl xe_gnonce's:
    // each seen entry's, and the ring slot's where it was empty), offered
    // to the state at the write (xn_offer) so it hashes none of them alone;
    // none over a state that takes no trie key at a write (xn_tkeys_on)
    if xn_tkeys_on() == 0 {
        return 0;
    }
    let i3 = h0;
    let j3 = 0;
    while i3 < h fuel PR_MAXTX {
        if j3 >= XE_KB - 1 {
            xe_kmany(j3);
            j3 = 0;
        }
        let ip3 = wadd(i3, X3_TKPF);
        if ip3 < h && ip3 < PR_MAXTX && x3_vm == 0 {
            xe_src_tkpf(x3_ref(ip3));
        }
        let x3 = x3_tsp(i3);
        let r3 = x3_rec(i3);
        let si = x3_mki(r3);
        let hit = 0;
        if si < X3_MKT {
            let st = x3_stc(si);
            if mem_eq(mem_sl(st, 64, 0, 32), r3 + XR_SEEN, 32) == 1 {
                hd_copy(x3 + X3_TSTR, mem_sl(st, 64, 32, 32), 32);
                x3_n_stk = wadd(x3_n_stk, 1);
                hit = 1;
            }
        }
        if hit == 0 && x3_vm == 0 {
            if xe_src_tk(x3_ref(i3), r3, x3 + X3_TSTR) == 1 {
                x3_n_atk = wadd(x3_n_atk, 1);
                hit = 1;
            }
        }
        if hit == 0 {
            xe_kput(j3, r3 + XR_SEEN, 32, x3 + X3_TSTR);
            j3 = j3 + 1;
        }
        if load64(x3 + X3_TFL) == 0 && j3 < XE_KB {
            let p3 = load64(x3 + X3_TPOS);
            let rc3 = x3_rkc(p3 & (X3_RKW - 1));
            if load64(rc3) == wadd(p3, 1) {
                hd_copy(x3 + X3_TRTR, mem_sl(rc3, X3_RKC, 40, 32), 32);
            } else {
                xe_kput(j3, x3 + X3_TRK, 32, x3 + X3_TRTR);
                j3 = j3 + 1;
            }
        }
        i3 = i3 + 1;
    }
    if j3 <= XE_KB {
        xe_kmany(j3);
    }
    return 0;
}

// A proposal with no hot segment (every position general, or none: an
// empty block) on the block the cache reflects: the cache is kept rather
// than dropped. Live with a segment of 0, so the import's xe_hot_put sets
// the journal's mark (x3_jm) at the block's start, x3_after follows the
// general segment's ring slots (x3_ring_sync) and refreshes every account
// cell its journal shows written (x3_inv), and x3_sealed tags the cache
// with the block: the next hot segment on it starts warm, and under TL_XE=4
// the ring and seen table stay exact (x4_covered). Every position runs in
// selection order (x3_base 0). x3_n_keep counts these blocks.
@state(x3_live, X3Live.Off)
fn x3_keep0(n: u64, t0: u64) -> u64 {
    let i = 0;
    while i < n && i < PR_MAXTX fuel PR_MAXTX {
        x3_why(x3_rsn[i]);
        i = i + 1;
    }
    x3_h = 0;
    x3_m = 0;
    x3_live = X3Live.Live;
    x3_ptr0 = load64(xe_misc() + XM_PTR);
    x3_ptr1 = x3_ptr0;
    x3_n_keep = wadd(x3_n_keep, 1);
    x3_l_fus = wsub(imp_now_us(), t0);
    x3_l_once = 0;
    return 0;
}

// The proposal on parent (its selection in xpp_refs, xpp_n) at ts_ms: the
// cache checked against parent, the leading hot segment completed, filled
// and run on the kernel (x3_h transactions, their results in xpp_res; a gas
// cut ends the block there, its rest back to the queue's head), and the
// next import armed to write it. Nothing with TL_XE other than 3.
// budget: fill 300 ns/tx with a warm cache, kernel 250 ns/tx (5 shared vCPUs, direction only)
@refines(rx3_ref, rx3_abs) @span(parent, 32) fn x3_hot(parent: u64, ts_ms: Millis) -> u64 {
    x3_h = 0;
    x3_m = 0;
    x3_cut = 0;
    x3_gas = 0;
    x3_arm = X3Arm.Off;
    x3_live = X3Live.Off;
    x3_jset = X3Jset.Off;
    x3_l_hot = 0;
    x3_l_gen = 0;
    x3_l_fill = 0;
    x3_l_inv = 0;
    x3_l_ring = 0;
    x3_l_pus = 0;
    x3_l_fus = 0;
    x3_l_kus = 0;
    x3_l_eus = 0;
    x3_l_rus = 0;
    x3_l_xus = 0;
    x3_l_rfus = 0;
    x3_l_rfn = 0;
    x3_l_once = 0;
    x3_l_t2 = 0;
    x3_l_aus = 0;
    x3_l_ius = 0;
    x3_l_afus = 0;
    x3_l_r3s = 0;
    x3_l_r3w = 0;
    x3_l_r3s0 = xn_r3_us(4);
    x3_l_r3w0 = xn_r3_us(5);
    x3_l_pfq = 0;
    let c0 = 0;
    while c0 < X3_WN fuel X3_WN {
        x3_lwhy[c0] = 0;
        c0 = c0 + 1;
    }
    xe_init();                       // TL_XE read first: a validator's first proposal comes before any import's xe_block_begin
    if xe_mode != 3 {
        return 0;
    }
    x3_init();
    x4s_at(1);                       // TL_XE_S: the state process at the parent (xe_x4.tl), before the cache is used
    let ok = 0;
    if x3_valid == 1 && mem_eq(bufaddr(x3_tag), parent, 32) == 1 {
        ok = 1;
    }
    x3_valid = 0;                    // the arenas change from here until a seal
    let n = xpp_n;
    if n > PR_MAXTX {
        return 0;
    }
    let t0 = imp_now_us();
    let ts: u64 = ts_ms / 1000;
    let hf = imp_hf_at(ts);
    let fk = na_tempo(hf);
    if imp_px_w != 0 || imp_pa_on != 0 || fork_before(fk, Fork.T12) || fork_after(fk, Fork.T15) || gas_zone != 0 || hf_num(hf) >= 4294967296 {
        // (TL_PAR workers would read the state before the segment's writes)
        x3_lwhy[X3_W_OFF] = n;
        return 0;
    }
    if x3_coldk < x3_coldn {
        x3_coldk = wadd(x3_coldk, 1);    // TL_XE3_COLD
        x3_lwhy[X3_W_OFF] = n;
        return 0;
    }
    if fork_isnt(fk, x3_fk) {
        ok = 0;                      // the facts depend on the fork (T14's root-key retirement)
        x3_fk = fk;
    }
    gas_set_fork(FORK_OSAKA, fk);
    xe_fe_cfg(imp_chain, gp(GP_TX), gp(GP_TX_DATA_ZERO), gp(GP_TX_FLOOR_PER_TOKEN), HD_EXP_GAS);
    x3_blk(ts);
    x3_ser = wadd(x3_ser, 1);
    x3_dn = 0;
    let t = 0;
    while t < 4 fuel 4 {
        x3_fu[t] = 0;
        t = t + 1;
    }
    // the records, every position (x3_rsn: 0 the kernel's shape)
    let k = 0;
    let step = 0;
    while step < 257 && k < n fuel 257 {
        step = step + 1;
        let c = x3_prep(k, n, hf);
        if c == 0 {
            break;
        }
        k = wadd(k, c);
    }
    xq_flush();
    // their tokens' configs and fee sides (once a block)
    let m = 0;
    let i = 0;
    while i < n && i < PR_MAXTX fuel PR_MAXTX {
        if x3_rsn[i] == 0 {
            let xc = x3_rec(i);
            let tok = xr_token_col(xc);
            let ftk = xr_fee_col(xc);
            if tok >= XE_NTOK || ftk >= XE_NTOK {
                x3_rsn[i] = X3_W_IDX;
            } else if x3_toks(tok, ftk) == 0 {
                x3_rsn[i] = X3_W_FEE;
            } else {
                m = wadd(m, 1);
            }
        }
        i = i + 1;
    }
    x3_l_pus = wsub(imp_now_us(), t0);
    if m > 0 && ok == 0 {
        ok = x3_drop();
    }
    if m > 0 && ok == 1 && x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        // (never: the cache follows the node's ring) dropped and filled again
        ok = x3_drop();
    }
    if m == 0 && ok == 1 && x3_node_ptr() == load64(xe_misc() + XM_PTR) {
        return x3_keep0(n, t0);      // no hot segment (an empty block among them): the cache follows the block
    }
    if ok == 0 || m == 0 {
        // no hot segment: the seam runs every transaction in arrival order
        let i0 = 0;
        while i0 < n && i0 < PR_MAXTX fuel PR_MAXTX {
            let w0 = x3_rsn[i0];
            if w0 == 0 {
                w0 = X3_W_CACHE;
            }
            x3_why(w0);
            i0 = i0 + 1;
        }
        x3_l_fus = wsub(imp_now_us(), t0);
        x3_l_once = 0;
        return 0;
    }
    x3_live = X3Live.Live;
    // the cold keys of the block queued and issued together (a backend
    // that batches: xn_pf_on), then the fills below read them in place
    if xn_pf_on() == 1 {
        x3_pf_block(n);
    }
    // the cold cells of each candidate; with TL_XE3_ARRIVAL=1 only the
    // leading run (the rest X3_W_AFTER)
    let stop = 0;
    let nc = 0;
    let i1 = 0;
    while i1 < n && i1 < PR_MAXTX fuel PR_MAXTX {
        if x3_rsn[i1] == 0 && stop == 1 {
            x3_rsn[i1] = X3_W_AFTER;
        }
        if x3_rsn[i1] == 0 {
            let r = x3_rec(i1);
            let s = xr_sender_idx(r);
            let d = xr_recip_idx(r);
            let tk = xr_token_col(r);
            let fc = xr_fee_col(r);
            let w = 0;
            if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
                w = X3_W_IDX;
            } else if x3_acc(s) == 0 || x3_acc(d) == 0 {
                w = X3_W_READ;
            } else if (x3_mark(r) & X3_MNOFT) != 0 && x3_utok(s) == 0 {
                w = X3_W_UTOK;           // a stored fee token preference: the generic path's
            } else if x3_bal(fc, s) == 0 || x3_bal(tk, s) == 0 || x3_bal(tk, d) == 0 {
                w = X3_W_READ;
            }
            x3_rsn[i1] = w;
            if w == 0 && nc < PR_MAXTX {
                x3_cand[nc] = i1;
                nc = wadd(nc, 1);
            }
        }
        if x3_rsn[i1] != 0 && x3_arr == 1 {
            stop = 1;
        }
        i1 = i1 + 1;
    }
    // the ring slots and seen entries the candidates can reach, from the
    // node (x3_ring_need); a live replay hash refuses its candidate
    let lus = 0;
    if nc > 0 && xe_x4 == 1 && x4_loaded == 0 {
        x4_ring_load();              // TL_XE=4: the whole ring once (xe_x4.tl), a one-time cost
        lus = x4_l_lus;
    }
    if nc > 0 {
        x3r_step();                  // TL_X3_COV=1: the ring loaded off L's reads (xe_x3r.tl), a one-time cost
        lus = wadd(lus, x3r_l_us);
    }
    if nc > 0 {
        let tr0 = imp_now_us();
        let nk = x3_ring_need(nc);
        let tr1 = imp_now_us();
        if tr1 > tr0 {
            x3_l_rfus = wadd(x3_l_rfus, tr1 - tr0);
            x3_u_rf = wadd(x3_u_rf, tr1 - tr0);
        }
        if nk == XE_U64 {
            // a value did not read: no hot segment (the cache, consistent
            // but unusual, dropped next time)
            x3_live = X3Live.Off;
            let jz = 0;
            while jz < nc && jz < PR_MAXTX fuel PR_MAXTX {
                if x3_cand[jz] < PR_MAXTX {
                    x3_rsn[x3_cand[jz]] = X3_W_READ;
                }
                jz = jz + 1;
            }
            nc = 0;
        } else {
            nc = nk;
        }
    }
    x3_n_rfn = wadd(x3_n_rfn, x3_l_rfn);
    x3_m = nc;
    let t1 = imp_now_us();
    // one-time costs (x3_once_us): the cold account fills past X3_FILL_SS
    // a candidate (a cache filled from nothing: the first proposal, a
    // drop); the ring and seen fills are the block's
    x3_l_once = 0;
    let el = 0;
    if t1 > t0 {
        el = t1 - t0;
    }
    let ch = wadd(wadd(x3_l_pus, x3_l_rfus), lus);
    if el > ch {
        let cold = el - ch;
        let ss = wmul(nc, X3_FILL_SS);
        if cold > ss {
            x3_l_once = wadd(x3_l_once, cold - ss);
        }
    }
    x3_l_once = wadd(x3_l_once, lus);    // TL_XE=4's ring load
    x3_u_once = wadd(x3_u_once, x3_l_once);
    // the kernel over the candidates in selection order; one it does not
    // run to a plain success (XeStat.Slow, invalid, a revert, undone) goes to
    // the general segment, the next runs (TL_XE3_ARRIVAL=1: the segment
    // ends there); a gas limit that no longer fits ends the block
    // (imp_execute1's gas cut: the rest back to the queue)
    let mm = xe_mm();
    let wsb = xe_wsm();
    let gl = imp_p_gas_limit;
    let shared = gl / 10;
    if hf_at(hf, Hardfork.T4) {
        shared = 0;
    }
    let left = wsub(gl, shared);
    x3_ptr0 = load64(xe_misc() + XM_PTR);
    let cov = x4_covered();
    let gc = x3_gc;
    if gc != 0 {
        if x3_ring_cov(gc) == 1 {
            cov = 1;
        }
    }
    let gas = 0;
    let h = 0;
    let j = 0;
    stop = 0;
    while j < nc && j < PR_MAXTX && h <= j fuel PR_MAXTX {
        let pk = x3_cand[j];
        if pk >= PR_MAXTX {
            rt_fatal(98);
            return 0;
        }
        let r2 = x3_rec(pk);
        if x3_cut == 1 {
            x3_rsn[pk] = X3_W_CUT;
        } else if stop == 1 {
            x3_rsn[pk] = X3_W_AFTER;
        } else if load64(r2 + XR_GAS) > left {
            x3_cut = 1;
            x3_rsn[pk] = X3_W_CUT;
        } else {
            let j1 = wadd(j, 8);
            if j1 < nc && j1 < PR_MAXTX && x3_cand[j1] < PR_MAXTX {
                xe_pf_tx(mm, x3_rec(x3_cand[j1]));
            }
            let j2 = wadd(j, 24);
            if j2 < nc && j2 < PR_MAXTX && x3_cand[j2] < PR_MAXTX {
                xe_pf_rec(x3_rec(x3_cand[j2]));
            }
            let p = load64(xe_misc() + XM_PTR);
            if p >= XE_RN {
                rt_fatal(92);
                return 0;
            }
            let pq = p + 8;
            if pq >= XE_RN {
                pq = pq - XE_RN;
            }
            if pq < XE_RN {
                xe_pf_ring(mm, pq);
            }
            let x = x3_tsp(h);
            hd_copy(x + X3_TOLD, xe_ring(p), 32);
            store64(x + X3_TEXP, load64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8)));
            store64(x + X3_TPOS, p);
            let sz = 0;
            if cov == 1 {
                let kf = xe_seen_kfind(mm, r2 + XR_REPLAY);
                if kf > XE_SCAP && kf != XE_SRUN {
                    sz = 1;
                }
            }
            store64(x + X3_TCF, sz);
            let cl = x3_cell(h);
            xe_tx1(mm, r2, cl, wsb, 0);
            let cw = load64(cl);
            let st = XeStat(cw & 255);
            if st != XeStat.Ok {
                if st == XeStat.Revert {
                    x3_n_rev = wadd(x3_n_rev, 1);
                    if x3_undo(r2, cl, wsb, x) == 0 {
                        x3_live = X3Live.Off;     // the arenas are not the node's: dropped next time
                        let i9 = 0;
                        while i9 < n && i9 < PR_MAXTX fuel PR_MAXTX {
                            x3_why(X3_W_CACHE);
                            i9 = i9 + 1;
                        }
                        return 0;
                    }
                }
                x3_rsn[pk] = x3_kwhy(r2, st, cw >> 8);
                if x3_arr == 1 {
                    stop = 1;
                }
            } else {
                let used = cw >> 8;
                left = wsub(left, used);
                gas = wadd(gas, used);
                let s2 = xr_sender_idx(r2);
                let d2 = xr_recip_idx(r2);
                let tk2 = xr_token_col(r2);
                let fc2 = xr_fee_col(r2);
                if s2 < XI_MAX && d2 < XI_MAX && tk2 < XE_NTOK && fc2 < XE_NTOK {
                    x3_dirty(fc2, s2);
                    x3_dirty(tk2, d2);
                    if tk2 != fc2 {
                        x3_dirty(tk2, s2);
                    }
                    x3_fu[fc2] = 1;
                }
                if h < PR_MAXTX {
                    x3_cand[h] = pk;     // (h <= j: a candidate already taken)
                }
                h = wadd(h, 1);
                if (h & 2047) == 0 {
                    xbp_hot_run(h);      // TL_SVER=1: the segment's first h are final: out as the kernel runs
                }
            }
        }
        j = j + 1;
    }
    if tcx_bal() == 1 && h > 0 && x3_cand[0] < PR_MAXTX {
        // TL_XE_CANARY: the first recipient's balance one higher
        let r3 = x3_rec(x3_cand[0]);
        let ti = xr_recip_idx(r3);
        let tok3 = xr_token_col(r3);
        if ti < XE_MAXA && tok3 < XE_NTOK {
            let cc = xe_cell(tok3, ti);
            store64(cc, wadd(load64(cc), 1));
            tcx_bal_spent();
        }
    }
    x3_h = h;
    x3_gas = gas;
    x3_ptr1 = load64(xe_misc() + XM_PTR);
    // the block: [the hot segment][the rest in selection order]; after a
    // gas cut the hot segment alone, the rest back to the queue's head
    x3_order(n);
    xbp_hot(h);                      // TL_SVER=1: those h are final, their part goes out (xe_glue.tl)
    let q = 0;
    while q < h && q < PR_MAXTX fuel PR_MAXTX {
        xpp_res[q] = 1 | (((load64(x3_cell(q)) >> 8) & X3_U32) << 32);
        q = q + 1;
    }
    x3_keys(h);
    // TL_XE_S: the hot segment to the state process now, its positions,
    // keys and cells final (xe_x4.tl x4s_hot), not at the import's write
    // (xe_hot_put): the child writes and streams to r3 while L finishes
    if x4s_on() == 1 && x3_vm == 0 && x3s_on == X3sOn.Off && h > 0 {
        x4s_hot(0, h);
        x4s_early = X4sEarly.On;
    }
    let t2 = imp_now_us();
    x3_l_t2 = t2;
    x3_l_hot = h;
    x3_l_fus = wsub(t1, t0);
    x3_l_kus = wsub(t2, t1);
    x3_u_fill = wadd(x3_u_fill, x3_l_fus);
    x3_u_prep = wadd(x3_u_prep, x3_l_pus);
    x3_u_k = wadd(x3_u_k, x3_l_kus);
    x3_n_hot = wadd(x3_n_hot, h);
    if h > 0 {
        x3_n_blk = wadd(x3_n_blk, 1);
    }
    x3_n_fill = wadd(x3_n_fill, x3_l_fill);
    if xe_x4 == 1 {
        // TL_XE=4: the hot segment's receipts to the sealer (xe_x4.tl)
        let t4 = imp_now_us();
        x4_hot(h, xpp_n);
        x3_l_t2 = imp_now_us();
        x3_l_rus = wsub(wsub(x3_l_t2, t4), x4_l_once);
        x3_l_once = wadd(x3_l_once, x4_l_once);    // the sealer's fork, once: not learned
        x3_u_once = wadd(x3_u_once, x4_l_once);
    }
    return h;
}

// The selection's n refs reordered as the block runs them: the positions
// whose x3_rsn is 0 (the kernel ran them, in that order: x3_cand) first,
// then the others in selection order, each counted in x3_why; after a gas
// cut (x3_cut) the others go back to the queue's head instead, last first.
@refines(rx3_ref, rx3_abs) fn x3_order(n: u64) -> u64 {
    let h = x3_h;
    if n > PR_MAXTX || h > n {
        rt_fatal(98);
        return 0;
    }
    let rb = bufaddr(xpp_refs);
    let tb = bufaddr(x3_rtmp);
    mem_copy(tb, rb, wmul(n, 4));
    let o = 0;
    while o < h && o < PR_MAXTX fuel PR_MAXTX {
        let pk = x3_cand[o];
        if pk >= n {
            rt_fatal(98);
            return 0;
        }
        xe_st32(mem_sl(rb, XPP_REFB, wmul(o, 4), 4), xe_ld32(mem_sl(tb, XPP_REFB, wmul(pk, 4), 4)));
        o = o + 1;
    }
    if x3_cut == 1 {
        let z = n;
        while z > 0 && z <= PR_MAXTX fuel PR_MAXTX {
            z = z - 1;
            if x3_rsn[z] != 0 {
                x3_why(x3_rsn[z]);
                xe_src_requeue(xe_ld32(mem_sl(tb, XPP_REFB, wmul(z, 4), 4)));
                xpp_l_cut = wadd(xpp_l_cut, 1);
            }
        }
        xpp_n = h;
        x3_n_cut = wadd(x3_n_cut, 1);
        return 0;
    }
    let i = 0;
    while i < n && i < PR_MAXTX && o < n fuel PR_MAXTX {
        if x3_rsn[i] != 0 {
            x3_why(x3_rsn[i]);
            xe_st32(mem_sl(rb, XPP_REFB, wmul(o, 4), 4), xe_ld32(mem_sl(tb, XPP_REFB, wmul(i, 4), 4)));
            o = wadd(o, 1);
        }
        i = i + 1;
    }
    if o != n {
        rt_fatal(98);                // every ref placed once
    }
    return 0;
}

// The x3_why reason of a kernel status st (with its XeStat.Slow case sub, the
// record's cases 1, 6 and 10 resolved as xe_nb.tl xe_slow_case does).
@insns(2600) @span(r, XR_SZ) fn x3_kwhy(r: u64, st: XeStat, sub: u64) -> u64 {
    let c = sub;
    if st == XeStat.Slow && (sub == 1 || sub == 6 || sub == 10) {
        let a0 = load64(r + XR_IDX);
        let s = a0 & 4294967295;
        let d = a0 >> 32;
        let a1 = load64(r + XR_COLF);
        let tok = a1 & 65535;
        let ftk = (a1 >> 16) & 65535;
        let xf = a1 >> 32;
        if sub == 1 {
            c = xe_slow_rec(s, d, tok, ftk, xf, (xf >> XR_K_SHIFT) & 15);
        } else if s < XE_MAXA && d < XE_MAXA && tok < XE_NTOK && ftk < XE_NTOK {
            let mi = xe_misc();
            let fs = load8(xe_flg(s));
            if sub == 10 {
                c = xe_slow_xfer(load64(mi + XM_CFG + 8 * tok), load8(xe_flg(d)), fs);
            } else {
                let gl = load64(r + XR_GAS);
                let maxf = load64(r + XR_MAXFEE);
                let prio = load64(r + XR_PRIO);
                let bf = load64(mi + XM_BASEFEE);
                let price = maxf;
                if prio <= maxf && bf <= maxf - prio {
                    price = bf + prio;
                }
                c = xe_slow_fee(xe_spend(gl, maxf), xe_spend(gl, price), load64(mi + XM_CFG + 8 * ftk), fs);
            }
        }
    }
    let w = xe_kwhy(st, c);
    if w >= X3_WN {
        return X3_W_SHAPE;
    }
    return w;
}

// One more transaction of the proposal's x3_why for reason w.
fn x3_why(w: u64) -> u64 {
    if w < X3_WN {
        x3_lwhy[w] = wadd(x3_lwhy[w], 1);
    }
    return 0;
}

// The hot transactions ahead of the general segment (xe_pipe.tl assembles
// and executes the block from this position on).
@total fn x3_base() -> u64 {
    if x3_live == X3Live.Live {
        return x3_h;
    }
    return 0;
}

// Around the general segment's import (xpp_exec_once): its xe_hot_put
// writes the segment (armed while the cache is live, a segment of 0 too:
// the journal's mark is set there).
fn x3_arm_on() -> u64 {
    if x3_l_t2 != 0 {
        x3_l_aus = wsub(imp_now_us(), x3_l_t2);
        x3_l_t2 = 0;
    }
    if x3_live == X3Live.Live {
        x3_arm = X3Arm.Armed;
    } else {
        x3_arm = X3Arm.Off;
    }
    x3_hb = 0;
    x3_jset = X3Jset.Off;
    return 0;
}

fn x3_arm_off(us: u64) -> u64 {
    x3_l_ius = wadd(x3_l_ius, us);
    x3_arm = X3Arm.Off;
    x3_hb = 0;
    return 0;
}

// ---- the segment into the node state -----------------------------------------------

// With the early r3 stream on (x3_r3e), n more writes of the segment into
// the node state: every x3_r3n of them the records written so far go to
// r3 (xn_root_early: store/state_r3.tl sr3_early), so its workers apply and
// hash them while the rest of the segment is written, not only after it.
// Any point between two writes is safe: a write is whole when xn_wr
// returns, and a record written again is marked and streamed again.
fn x3_r3_tick(n: u64) -> u64 {
    if x3_r3e == 0 {
        return 0;
    }
    x3_r3c = wadd(x3_r3c, n);
    if x3_r3c < x3_r3n {
        return 0;
    }
    x3_r3c = 0;
    xn_root_early();
    return 0;
}

// Every balance cell the segment wrote, its final value, then the fee
// manager's balance and collected_fees[coinbase] in each fee token it paid
// in.
@unspecced("writes each balance into its store record through xn_wr: no term names a store record") @cell(balance) fn x3_put_bal() -> u64 {
    let v = x3_s(X3_SV);
    let n = x3_dn;
    // pathUSD's token id + 1 while admission takes the run's balances from
    // the kernel's cells (xe_src_adm.tl xsa_sbal): each one written here is
    // stamped with the run (xe_pipe.tl xsb_cell); 0: none, nothing stamped
    let sbt = XE_NTOK;
    if xsb_tid1 != 0 && x3_vm == 0 {
        sbt = wsub(xsb_tid1, 1);
    }
    let q = 0;
    while q < n fuel X3_DLN {
        // the account's xi record (its key and handles) 16 ahead, then the
        // handle's record and the kernel's cell 8 ahead
        let qb = wadd(q, 16);
        if qb < n {
            let eb = load64(mem_sl(x3_dlm(), X3_DLB, 8 * qb, 8));
            let tb = eb & 255;
            let ib = eb >> 8;
            if tb < XE_NTOK && ib < XI_MAX {
                prefetch(xi_rec(ib) + XA_BKEY);
                prefetch(xi_rec(ib) + XA_HB + 8 * tb);
            }
        }
        let qa = wadd(q, 8);
        if qa < n {
            let ea = load64(mem_sl(x3_dlm(), X3_DLB, 8 * qa, 8));
            let ta = ea & 255;
            let ia = ea >> 8;
            if ta < XE_NTOK && ia < XI_MAX {
                xn_hpfw(load64(xi_rec(ia) + XA_HB + 8 * ta));
                if ia < XE_MAXA {
                    prefetch(xe_cell(ta, ia));
                }
            }
        }
        let e = load64(mem_sl(x3_dlm(), X3_DLB, 8 * q, 8));
        let t = e & 255;
        let i = e >> 8;
        if t < XE_NTOK && i < XI_MAX {
            let c = xe_cell(t, i);
            let r = xi_rec(i);
            xe_put128(v, load64(c), load64(c + 8));
            let h = xn_wr(xi_trec(t) + 12, r + XA_BKEY, load64(r + XA_HB + 8 * t), v);
            if h == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(r + XA_HB + 8 * t, h);
            x3_r3_tick(1);
        }
        q = q + 1;
    }
    // the stamps (xe_pipe.tl xsb_cell) in their own pass, off the writes' loop
    if sbt < XE_NTOK {
        let sr = wadd(xsb_seq, 1);
        let q3 = 0;
        while q3 < n fuel X3_DLN {
            let qs = wadd(q3, 8);
            if qs < n {
                let es = load64(mem_sl(x3_dlm(), X3_DLB, 8 * qs, 8));
                let is = es >> 8;
                if (es & 255) == sbt && is < XE_MAXA {
                    prefetch(xsb_cell(sr, is));
                    prefetch(xi_rec(is) + XA_SBR);
                }
            }
            let e3 = load64(mem_sl(x3_dlm(), X3_DLB, 8 * q3, 8));
            let i3 = e3 >> 8;
            if (e3 & 255) == sbt && i3 < XE_MAXA {
                let r3 = xi_rec(i3);
                let c3 = xe_cell(sbt, i3);
                if load64(r3 + XA_SBR) == 0 {
                    store64(r3 + XA_SBR, sr);
                }
                let sc = xsb_cell(sr, i3);
                store64(sc, load64(c3));
                store64(sc + 8, load64(c3 + 8));
                store64(sc + 16, sr);
            }
            q3 = q3 + 1;
        }
    }
    let fm = xi_fm;
    let fma = xi_fixa(XFA_FM) + 12;
    let t2 = 0;
    while t2 < XE_NTOK fuel XE_NTOK {
        if x3_fu[t2] == 1 && fm < XI_MAX {
            let tr = xi_trec(t2);
            let c2 = xe_cell(t2, fm);
            let fr = xi_rec(fm);
            xe_put128(v, load64(c2), load64(c2 + 8));
            let h2 = xn_wr(tr + 12, fr + XA_BKEY, load64(fr + XA_HB + 8 * t2), v);
            if h2 == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(fr + XA_HB + 8 * t2, h2);
            let cl = mem_sl(xe_misc(), 512, XM_COLL + 16 * t2, 16);
            xe_put128(v, load64(cl), load64(cl + 8));
            let h3 = xn_wr(fma, tr + XT_COLL, load64(tr + XT_HCOLL), v);
            if h3 == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(tr + XT_HCOLL, h3);
        }
        t2 = t2 + 1;
    }
    return 0;
}

// The segment's nonces: every evicted hash's seen entry zeroed, then each
// transaction's seen entry (its valid_before) and ring slot, then the ring
// pointer (xe_nb.tl xe_wb's order: evictions before inserts).
// (over positions h0 .. h: a streamed block's chunk, the pointer written
// x3_ptr1, the kernel's after position h - 1)
@unspecced("writes the nonce entries into store records through xn_wr: no term names a store record") @cell(nonce) fn x3_put_nonce_at(h0: u64, h: u64) -> u64 {
    if h > PR_MAXTX || h0 > h {
        return 0;
    }
    let nm = xe_fixa_nm();
    // TL_PW: the writes of existing records (the evicted hashes' seen
    // entries, the held ring slots) on the helpers and here at once
    // (xe_pw.tl pw_post, pw_join); the loops below then write the rest
    let pw = XE_U64;
    if pw_post(h0, h, nm) == 0 {
        pw = pw_join();
    }
    x3_pw = 0;
    let i = h0;
    if pw != XE_U64 {
        x3_pw = 1;
        x3_r3_tick(pw);
        i = h;
    }
    let v = x3_s(X3_SV);
    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    while i < h fuel PR_MAXTX {
        x3_spf_old(i, h, nm);
        let x = x3_tsp(i);
        let p = load64(x + X3_TPOS);
        if p >= XE_RN {
            rt_fatal(99);
            return 0;
        }
        if load64(x + X3_TFL) == 1 {
            if xn_wr(nm, x + X3_TOK, load64(x3_hdl(p) + 8), z) == 0 {
                rt_fatal(99);
                return 0;
            }
            x3_r3_tick(1);
        }
        i = i + 1;
    }
    // a new pass: no hash kept from an earlier one is taken (x3_hv_at)
    x3_hv_g = wadd(x3_hv_g, 1) & 0xFFFFFFFFFFF;
    let i2 = h0;
    while i2 < h fuel PR_MAXTX {
        x3_spf_new(i2, h, nm);
        let x2 = x3_tsp(i2);
        let r = x3_rec(i2);
        let p2 = load64(x2 + X3_TPOS);
        if p2 >= XE_RN {
            rt_fatal(99);
            return 0;
        }
        let hd = x3_hdl(p2);
        hd_u64_32(v, load64(r + XR_VB));
        let j2 = x3_hv_at(i2);
        let ha = 0;
        let hs = 0;
        let hr = 0;
        if j2 < X3_HVN {
            ha = x3_hv_a[j2];
            hs = x3_hv_s[j2];
            hr = x3_hv_r[j2];
        }
        let ws = xn_wr_hv(nm, r + XR_SEEN, x2 + X3_TSTR, v, load64(x2 + X3_TCF) & 1, ha, hs);
        if ws == 0 {
            rt_fatal(99);
            return 0;
        }
        store64(hd + 8, ws);
        let wr = 0;
        if load64(x2 + X3_TFL) == 0 {
            if hr == 0 {
                ha = 0;
            }
            wr = xn_wr_hv(nm, x2 + X3_TRK, x2 + X3_TRTR, r + XR_REPLAY, 1, ha, hr);
        } else if x3_pw == 1 {
            wr = load64(hd);         // written by the parties (xe_pw.tl)
        } else {
            wr = xn_ring_wr(p2, nm, x2 + X3_TRK, load64(hd), r + XR_REPLAY);
        }
        if wr == 0 {
            rt_fatal(99);
            return 0;
        }
        store64(hd, wr);
        x3_r3_tick(2 - x3_pw);
        i2 = i2 + 1;
    }
    if h > h0 {
        hd_u64_32(v, x3_ptr1);
        let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
        let hp = xn_wr(nm, kp, xe_hptr, v);
        if hp == 0 {
            rt_fatal(99);
            return 0;
        }
        xe_hptr = hp;
    }
    return 0;
}

// Hot transaction i's receipt tail in xe_rt (transferWithMemo's in
// xe_rt2), from xe_seal.tl's hot receipt encoder (xsl_htail, the bytes the
// TL_XE=4 sealer's x4_zhot and xsl_block's receipts have): the bloom, its
// fixed bits xe_bltp's copy, then Transfer(from, to, amount) by the token,
// TransferWithMemo(from, to, amount, memo) by the token for
// transferWithMemo (its memo the 32 bytes at the calldata's offset + 68 of
// the raw bytes), Transfer(payer, fee manager, fee) by the fee token; and
// exec's outputs (if_success, if_gas_used, if_logs) for the RPC's kept
// receipt. The tail's address: an 8-byte length, then the bytes.
// x3_tail's two account index lines (the blooms) of position i on their
// way (the receipts loops call it X3_TPF positions ahead): they are cold
// by the receipts, the block's prep having walked every record since.
const X3_TPF = 16;
fn x3_tpf(i: u64, h: u64) -> u64 {
    if i >= h || i >= PR_MAXTX {
        return 0;
    }
    let r = x3_rec(i);
    let si = xr_sender_idx(r);
    let ti = xr_recip_idx(r);
    if si < XI_MAX && ti < XI_MAX {
        prefetch(xi_rec(si) + XA_BLOOM);
        prefetch(xi_rec(ti) + XA_BLOOM);
    }
    return 0;
}

// The receipt x3_tail just encoded, its bloom ORed into the block's bl:
// its template once a block (the 256 bytes every receipt of that template
// shares), then its accounts' and memo's bits: the bits ORing its tail's
// 256 bytes sets. 1 (nothing ORed) when x3_tj names no template, which
// the callers take as a receipt that did not encode.
@span(bl, 256) fn x3_bl_or(bl: u64) -> u64 {
    let j = x3_tj;
    if j >= 32 {
        return 1;
    }
    if x3_bor[j] != x3_bor_ep {
        xsl_bor(bl, mem_sl(xe_bltm(), XE_BLTB, 256 * j, 256));
        x3_bor[j] = x3_bor_ep;
    }
    xsl_bits(bl, x3_tms);
    xsl_bits(bl, x3_tmr);
    if (j & 1) == 1 {
        xsl_bits(bl, x3_tmm);
    }
    return 0;
}

@pre(i < PR_MAXTX) fn x3_tail(i: u64) -> u64 {
    let ref = x3_ref(i);
    let r = x3_srec(ref);
    let cw = load64(x3_cell(i));
    let si = xr_sender_idx(r);
    let ti = xr_recip_idx(r);
    let tok = xr_token_col(r);
    let ftk = xr_fee_col(r);
    let fm = xi_fm;
    if si >= XI_MAX || ti >= XI_MAX || tok >= XE_NTOK || ftk >= XE_NTOK || fm >= XI_MAX {
        rt_fatal(98);
        return 0;
    }
    let ms = load64(xi_rec(si) + XA_BLOOM);
    let mr = load64(xi_rec(ti) + XA_BLOOM);
    x3_tms = ms;
    x3_tmr = mr;
    let ta = mem_sl(xi_trec(tok), XT_REC, 12, 20);
    let fa = mem_sl(xi_trec(ftk), XT_REC, 12, 20);
    let fee = xe_res_fee(xe_mm(), r, cw);
    let fl = xr_flags(r);
    // one exit for a receipt the encoder refused or a memo not in place
    // (x3_adm and x3_prep's walk run a memo transfer hot only with it)
    let e = 0;
    let out = 0;
    if ((fl >> XR_K_SHIFT) & 15) == XR_K_MEMO {
        let n = xr_raw_len(r);
        let mo = 0;
        if n <= XSV_RAWC {
            mo = xsl_memo_at(r, x3_sraw(ref, n), n);
        }
        if mo != 0 && n <= XSV_RAWC {
            let memo = mem_sl(x3_sraw(ref, n), n, mo, 32);
            let md = x3_s(X3_SK2);
            keccak256(memo, 32, md);
            let b2 = xe_rt2m();
            let q2 = mem_sl(b2, XE_RT2, 8, XE_RT2 - 8);
            rlp_copy_s(mem_sl(q2, XE_RT2 - 8, 3, 256), xe_bltp(tok, ftk, 1, fm), 256);
            x3_tj = (XE_NTOK * tok + ftk) * 2 + 1;
            x3_tmm = xe_bl3(md);
            e = xsl_htail(q2, XE_RT2 - 8, XSL_H_OK | XSL_H_MEMO | XSL_H_FEE, (x3_rtw >> 1) & 1, ms, mr, xe_bl3(md), r, ta, memo, fa, fee);
            x3_rtw = x3_rtw | 2;
            if_logs = b2 + 267;
            if_logs_len = XE_RT2 - 267;
            out = b2;
        }
    } else {
        let b = xe_rtm();
        let q = mem_sl(b, XE_RT, 8, XE_RT - 8);
        rlp_copy_s(mem_sl(q, XE_RT - 8, 3, 256), xe_bltp(tok, ftk, 0, fm), 256);
        x3_tj = (XE_NTOK * tok + ftk) * 2;
        e = xsl_htail(q, XE_RT - 8, XSL_H_OK | XSL_H_FEE, x3_rtw & 1, ms, mr, 0, r, ta, x3_s(X3_SK2), fa, fee);
        x3_rtw = x3_rtw | 1;
        if_logs = b + 267;
        if_logs_len = XE_RT - 267;
        out = b;
    }
    if e == 0 {
        rt_fatal(98);
        return 0;
    }
    if_success = 1;
    if_gas_used = cw >> 8;
    return out;
}

// node/import.tl imp_execute1 (xe_nb.tl xe_block_begin with TL_XE=3),
// after exec_block_begin with the receipts trie open and the lanes begun
// (ok: 1 in the plain build branch): when
// armed, the hot segment's writes into the node state, its receipts into
// the trie (keys 0 .. h - 1), its gas into the lanes and imp_gas_sum, its
// kept receipts; returns h, the general segment's first receipt index.
// 0 when not armed.
// budget: emit 900 ns/tx (5 shared vCPUs, direction only)
@unspecced("calls x3_put_bal and x3_put_nonce_at, whose cells are store records no term names") @span(env, BE_SIZE) fn xe_hot_put(ok: u64, env: u64) -> u64 {
    if x3s_on == X3sOn.On {
        // a streamed chunk (xe_x3v.tl xe_sv_chunk): positions x3s_k0 .. x3_h
        // written into the open block (each cell the chunk dirtied, the fee
        // manager's, the nonce entries and the ring pointer) and their
        // receipts put (keys k0 .. h - 1, the cumulative gas carried in
        // x3s_cum); h, or XE_U64 when it could not (the stream ends)
        let k0 = x3s_k0;
        let h = x3_h;
        if h > PR_MAXTX || k0 > h {
            return XE_U64;           // (never: xe_sv_chunk ran k0 .. h) the stream ends
        }
        if x4s_on() == 1 {
            x4s_hot(k0, h);              // TL_XE_S: written by the state process (xe_x4.tl)
        } else {
            x3_put_bal();
        }
        x3_ser = wadd(x3_ser, 1);        // the next chunk lists its cells again
        x3_dn = 0;
        if x4s_on() == 0 {
            x3_put_nonce_at(k0, h);
        }
        let bl = imp_bloom_m();
        let b = xe_rtm();
        let b2 = xe_rt2m();
        let cum = x3s_cum;
        // TL_SV_RDIRECT: the receipts straight into xe_seal.tl's region
        // (xsl_ldput), none into the open receipts trie; set at the
        // stream's first chunk, kept to its end (x3s_rd)
        if k0 == 0 {
            x3s_rd = X3sRd.Trie;
            if x3s_rdon() == 1 && xsl_lid != 0 && enc_fault == 0 {
                x3s_rd = X3sRd.Direct;
            }
        }
        let q = k0;
        while q < h && q < PR_MAXTX fuel PR_MAXTX {
            x3_tpf(wadd(q, X3_TPF), h);
            let g = load64(x3_cell(q)) >> 8;
            cum = wadd(cum, g);
            let e = 0;
            if q == 0 {
                x3_bor_ep = wadd(x3_bor_ep, 1);   // a block's first receipt: its bloom starts empty
            }
            let rt = x3_tail(q);
            let bo = x3_bl_or(bl);
            if x3s_rd == X3sRd.Direct {
                let tn = XE_RT - 8;
                if rt != xe_rtm() {
                    tn = XE_RT2 - 8;
                }
                let kl = imp_r76_head(q, cum, tn);
                let hl = wsub(wp, kl);
                if hl > 40 || kl > 40 - hl {
                    return XE_U64;
                }
                if rt == xe_rtm() {
                    e = xsl_ldput(q, enc_at(kl, hl), hl, mem_sl(b, XE_RT, 8, XE_RT - 8), XE_RT - 8);
                } else {
                    e = xsl_ldput(q, enc_at(kl, hl), hl, mem_sl(b2, XE_RT2, 8, XE_RT2 - 8), XE_RT2 - 8);
                }
            } else if rt == xe_rtm() {
                e = imp_receipt_t76(q, cum, mem_sl(b, XE_RT, 8, XE_RT - 8), XE_RT - 8);
            } else {
                e = imp_receipt_t76(q, cum, mem_sl(b2, XE_RT2, 8, XE_RT2 - 8), XE_RT2 - 8);
            }
            if e != 0 || bo != 0 {
                return XE_U64;       // a receipt that did not encode: the stream ends
            }
            imp_lanes_tx(1, g);
            if imp_keep == 1 {
                imp_gas_sum = cum;
                imp_keep_tx(q);
            }
            if q < IMP_MAX_TX {
                mem_copy(imp_sender_at(q), mem_sl(x3_rec(q), XR_SZ, XR_SENDER, 20), 20);
            }
            q = q + 1;
        }
        imp_gas_sum = cum;
        x3s_cum = cum;
        // the chunk's receipts to xe_seal.tl's helper too (the receipts trie
        // the innermost open one, its entries in key order: else nothing
        // goes there and the finish roots the trie on L)
        if x3s_rd == X3sRd.Direct {
            if xsl_lbell() != 0 {
                return XE_U64;           // (never: xsl_ldput kept the stream) the stream ends
            }
        } else if sti_depth > 0 {
            xsl_lput(sti_marks[sti_depth - 1], k0, h);
        }
        return h;
    }
    x3_hb = 0;
    x3_vskip = 0;
    if x3_arm == X3Arm.Off {
        return 0;
    }
    x3_arm = X3Arm.Off;
    let h = x3_h;
    if h > PR_MAXTX {
        rt_fatal(98);
        return 0;
    }
    let facts = 1;
    if load64(env + BE_TIMESTAMP) != x3_now || load64(env + BE_BASE_FEE) != x3_bf || load64(env + BE_GAS_LIMIT) != x3_gl {
        facts = 0;
    }
    if x3_vm == 1 {
        // verifying a peer's block (xe_x3v.tl): its import's plain branch
        // (ok 2) on the header the segment ran on, else nothing written:
        // the import runs every transaction and the cache is dropped
        if ok != 2 || facts == 0 {
            x3_live = X3Live.Off;
            return 0;
        }
    } else if h > 0 && (ok != 1 || facts == 0) {
        rt_fatal(98);                // the segment ran on other block facts, or the import is not the plain build
        return 0;
    }
    let t0 = imp_now_us();
    x3_r3c = 0;
    if h > 0 && x4s_on() == 1 {
        if x4s_early == X4sEarly.Off {
            x4s_hot(0, h);               // TL_XE_S: written by the state process (xe_x4.tl)
        }
        x4s_early = X4sEarly.Off;
        x3_dn = 0;
    } else if h > 0 {
        x3_put_bal();
        x3_put_nonce_at(0, h);
        // exec's per-block cache reads the node state again (tempo.tl
        // tp_cache_bound's reset; it is empty here)
        let tm = tp_miss;
        tp_miss = 0;
        sx_reset();
        tp_miss = tm;
        // the segment's records to the root engine now (r3: its workers
        // hash them during the receipts, the general segment and the
        // receipts root rather than after the block's close)
        if x3_r3e == 1 {
            xn_root_early();
        }
    }
    // the journal from here on: a new epoch, so a record the segment wrote
    // is journaled again when the general segment or exec's batched
    // write-back writes it (state.tl journals a record once an epoch)
    x3_jm = xn_jmark();
    // (once an arm: every arm clears it)
    if x3_jset == X3Jset.Off {
        x3_jset = X3Jset.Set;
    }
    let t1 = imp_now_us();
    if xe_x4 == 1 && x4_on == 1 && x3_vm == 0 {
        // TL_XE=4: no receipt on L: the sealer builds them (xe_x4.tl)
        x4_put(h);
        x3_hb = h;
        let t3 = imp_now_us();
        x3_l_eus = wadd(x3_l_eus, wsub(t3, t0));
        x3_l_rus = wadd(x3_l_rus, wsub(t3, t1));
        return h;
    }
    if xsl_ready == XslReady.Unset {
        xsl_init();                  // x3_tail's encoder's constants (xe_seal.tl)
    }
    let bl = imp_bloom_m();
    let b = xe_rtm();
    let b2 = xe_rt2m();
    let cum = 0;
    let i = 0;
    while i < h fuel PR_MAXTX {
        x3_tpf(wadd(i, X3_TPF), h);
        let g = load64(x3_cell(i)) >> 8;
        cum = wadd(cum, g);
        let e = 0;
        if i == 0 {
            x3_bor_ep = wadd(x3_bor_ep, 1);   // a block's first receipt: its bloom starts empty
        }
        let rt = x3_tail(i);
        let bo = x3_bl_or(bl);
        if rt == xe_rtm() {
            e = imp_receipt_t76(i, cum, mem_sl(b, XE_RT, 8, XE_RT - 8), XE_RT - 8);
        } else {
            e = imp_receipt_t76(i, cum, mem_sl(b2, XE_RT2, 8, XE_RT2 - 8), XE_RT2 - 8);
        }
        if e != 0 || bo != 0 {
            rt_fatal(98);
            return 0;
        }
        imp_lanes_tx(1, g);
        if imp_keep == 1 {
            imp_gas_sum = cum;
            imp_keep_tx(i);
        }
        i = i + 1;
    }
    imp_gas_sum = cum;
    x3_hb = h;
    if x3_vm == 1 {
        x3_vskip = h;                // the import starts at block position h
    }
    let t2 = imp_now_us();
    x3_l_eus = wadd(x3_l_eus, wsub(t2, t0));
    x3_l_rus = wadd(x3_l_rus, wsub(t2, t1));
    return h;
}

// The receipts xe_hot_put put ahead of the import's own (its kept receipt
// index base).
@total fn xe_hot_base() -> u64 {
    return x3_hb;
}

// The block's leading transactions xe_hot_put wrote that the import's own
// loop skips: a peer's block verified through xe (its block holds them,
// xe_x3v.tl); 0 on the leader, whose import's block is the general
// segment alone.
@total fn xe_hot_skip() -> u64 {
    return x3_vskip;
}

// ---- after the execution ---------------------------------------------------------

// The open block's journal from the segment's writes on: an account record
// written, or a balance slot of a token xe knows, a receive-policy slot or
// a user_tokens slot, stales its account's cells.
fn x3_inv() -> u64 {
    let jn = xn_jn();
    let a = mem_sl(x3_sbm(), X3_SB, X3_SA, 20);
    let k = x3_s(X3_SK2);
    let reg = xi_fixa(XFA_REG) + 12;
    let fma = xi_fixa(XFA_FM) + 12;
    let j = x3_jm;
    while j < jn fuel 4194304 {
        let kind = xn_jent(j, a, k);
        if kind == 1 {
            let i = x3_find(a);
            if i < XI_MAX {
                x3_facts_sync(i, j);
            }
        } else if kind == 2 {
            let i2 = x3_rm_find(k);
            if i2 < XI_MAX {
                let r = xi_rec(i2);
                let ar = x3_ar(i2);
                if xe_eq32(r + XA_BKEY, k) == 1 {
                    let t = 0;
                    while t < XE_NTOK fuel XE_NTOK {
                        let tr = xi_trec(t);
                        if load64(tr + XT_USED) == 1 && hd_eqs(a, tr + 12, 20) == 1 {
                            x3_bal_sync(t, i2, j);
                        }
                        t = t + 1;
                    }
                } else if xe_eq32(r + XA_PKEY, k) == 1 && hd_eqs(a, reg, 20) == 1 {
                    if load64(ar + X3_AFE) == x3_ep && (load64(r + XA_SFL) & 255) == 0 {
                        let v = x3_s(X3_SV);
                        if xn_jval(j, v) == 1 {
                            let f = xe_flg(i2);
                            let o = load8(f);
                            let nf = o & (255 - XF_POLICY);
                            if load8(v + 31) != 0 {
                                nf = nf | XF_POLICY;
                            }
                            if nf != o {
                                store8(f, nf);
                                x3_l_inv = wadd(x3_l_inv, 1);
                            }
                        }
                    }
                } else if xe_eq32(r + XA_UKEY, k) == 1 && hd_eqs(a, fma, 20) == 1 {
                    if load64(ar + X3_AUE) == x3_ep {
                        let v2 = x3_s(X3_SV);
                        if xn_jval(j, v2) == 1 {
                            let nz = 1 - std_bytes_is_zero32(v2);
                            if nz != load64(ar + X3_AUN) {
                                store64(ar + X3_AUN, nz);
                                x3_l_inv = wadd(x3_l_inv, 1);
                            }
                        }
                    }
                }
            }
        }
        j = j + 1;
    }
    return 0;
}

// Account i's facts after journal entry j wrote its record: its flags
// byte's XF_SLOW from the record as it is now (code, an existing account
// with nonce 0, from T14 a configuration commitment: x3_acc's rule), its
// XF_POLICY and XF_WIDE kept.
@pre(i < XI_MAX) fn x3_facts_sync(i: u64, j: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AFE) != x3_ep || (load64(xi_rec(i) + XA_SFL) & 255) != 0 {
        return 0;
    }
    let v = xn_jacct(j);
    if v == XE_U64 {
        return 0;
    }
    let slow = 0;
    if (v & 2) != 0 || (v & 5) == 5 {
        slow = XF_SLOW;
    }
    if fork_at(x3_fk, Fork.T14) && (v & 8) != 0 {
        slow = XF_SLOW;
    }
    let f = xe_flg(i);
    let o = load8(f);
    let nf = (o & (XF_POLICY | XF_WIDE)) | slow;
    if nf != o {
        store8(f, nf);
        x3_l_inv = wadd(x3_l_inv, 1);
    }
    return 0;
}

// The execution done (ok 1, its state final; 0: it failed): the cache
// follows the general segment's ring slots and loses every account it
// wrote; then it is the parent's post-state plus this block's, valid once
// the block is sealed (x3_sealed).
@refines(rx3_ref, rx3_abs) fn x3_after(ok: u64) -> u64 {
    let t0 = imp_now_us();
    if ok == 1 && x3_live == X3Live.Live && x3_jset == X3Jset.Set {
        x3_senders();
    }
    let t4 = x4_fin(ok);             // TL_XE=4: the general receipts to the sealer
    x3_after1(ok);
    xn_block_close(wadd(imp_p_number, 1), ok);   // the block's close (xe_nst*.tl): disk3's write set ends here
    x4_take_or_defer(t4);            // TL_XE=4: the sealer's receipts root and bloom into the import's (or at the seal: TL_XE4_RDEF)
    x3_l_afus = wsub(imp_now_us(), t0);
    return 0;
}

// The block's senders by position for the RPC (node/import.tl imp_senders,
// which vt_rx_save keeps with the kept receipts and node/rpc.tl's store
// reads as each transaction's from and fee payer): the import executed the
// general segment alone, so its senders are at 0 .. g - 1 while its kept
// receipts start at h (xe_hot_put); they move to h .. h + g - 1, and the
// hot segment's, from its records (XR_SENDER: the kernel ran only records
// with XR_F_SENDER), go to 0 .. h - 1. Only when the receipts are kept
// (imp_keep: the RPC on).
fn x3_senders() -> u64 {
    let h = x3_h;
    let n = xpp_n;
    if imp_keep == 0 || x4_kforced == 1 || h == 0 || h > n || n > PR_MAXTX {
        return 0;
    }
    let m = imp_senders_m();
    // last first: entry k goes to k + h, past every entry not yet moved
    let k = n - h;
    while k > 0 fuel PR_MAXTX {
        k = k - 1;
        let s = mem_sl(m, IMP_KEPT_REC, k * 32, 32);
        let d = mem_sl(m, IMP_KEPT_REC, wmul(wadd(k, h), 32), 32);
        store64(d, load64(s));
        store64(d + 8, load64(s + 8));
        store64(d + 16, load64(s + 16));
        store64(d + 24, load64(s + 24));
    }
    let i = 0;
    while i < h && i < PR_MAXTX fuel PR_MAXTX {
        std_bytes_cp20(mem_sl(m, IMP_KEPT_REC, wmul(i, 32), 20), mem_sl(x3_rec(i), XR_SZ, XR_SENDER, 20));
        i = i + 1;
    }
    return h;
}

fn x3_after1(ok: u64) -> u64 {
    if x3_live == X3Live.Off {
        return 0;
    }
    if ok == 0 || x3_jset == X3Jset.Off {
        x3_live = X3Live.Off;
        return 0;
    }
    let np = x3_node_ptr();
    let p = load64(xe_misc() + XM_PTR);
    if np >= XE_RN || p >= XE_RN {
        x3_live = X3Live.Off;
        return 0;
    }
    if np != p {
        let cnt = wsub(wadd(np, XE_RN), p);
        if np >= p {
            cnt = np - p;
        }
        let rn0 = x3_l_rfn;
        let sy = x3_ring_sync(p, cnt);
        x3_n_rfn = wadd(x3_n_rfn, wsub(x3_l_rfn, rn0));
        if sy == 0 {
            x3_live = X3Live.Off;
            return 0;
        }
        store64(xe_misc() + XM_PTR, np);
        x3_l_ring = cnt;
        x3_n_ring = wadd(x3_n_ring, cnt);
    }
    if tcx_x3() != 1 {
        x3_inv();
    }
    x3_n_inv = wadd(x3_n_inv, x3_l_inv);
    return 0;
}

// The execution took exe us in all (xe_pipe.tl xe_exec_run's clock): the
// general segment's time is what the hot segment's phases (records and
// fill, kernel, emit) and the block's roots (the P line's root_us, every
// execution's) leave of it.
fn x3_done(exe: u64) -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    x3_l_xus = wsub(wsub(wsub(wsub(exe, x3_l_fus), x3_l_kus), x3_l_eus), pr_stg[PR_G_ROOT]);
    if x3_l_xus > exe {
        x3_l_xus = 0;
    }
    x3_l_r3s = wsub(xn_r3_us(4), x3_l_r3s0);
    x3_l_r3w = wsub(xn_r3_us(5), x3_l_r3w0);
    x3_u_rest = wadd(x3_u_rest, x3_l_xus);
    x3_u_xblk = wadd(x3_u_xblk, 1);
    x3_u_e = wadd(x3_u_e, x3_l_eus);
    x3_u_r = wadd(x3_u_r, x3_l_rus);
    x3_u_x = wadd(x3_u_x, exe);
    return 0;
}

// The pipelined build's conflict counter (docs/engine/build_before_notarize.md,
// step 1): per account index, the last block (x3_cf_seq, counted from 1) whose
// hot segment wrote it as a sender or a recipient, marked as each block is
// sealed here (x3_sealed) or verified (x3v_end); a proposal's hot records are
// counted against the block marked last (its parent, when that one ran here
// hot) before it is marked: x3_cf_l = its hot transactions, those whose sender,
// whose recipient, and whose sender or recipient that block wrote (the XP
// line's cf_n, cf_s, cf_r, cf_a). The fee recipient's credit commutes and is
// not counted. TL_XE_CF=1 turns it on (default 0: two passes over a block's
// records on the seal's and the verdict's path; n4's load, 1,000 senders
// for ~30k transactions a block, measured 100%).
var x3_cf_k: [u8; 16] = "TL_XE_CF=";
enum X3Cf {
    Unread,
    Off,
    On,
}
var x3_cf_on: X3Cf;
var x3_cf_m: [u64; XI_MAX];
var x3_cf_seq: u64;
var x3_cf_l: [u64; 4];

// TL_XE_CF, read once: 1 when the counter runs.
fn x3_cf() -> u64 {
    if x3_cf_on == X3Cf.Unread {
        x3_cf_on = X3Cf.Off;
        if imp_env(bufaddr(x3_cf_k), 9, 0) != 0 {
            x3_cf_on = X3Cf.On;
        }
    }
    if x3_cf_on == X3Cf.On {
        return 1;
    }
    return 0;
}

// Records 0..h (x3_rec) of the block just sealed or verified: marked as block x3_cf_seq + 1.
fn x3_cf_mark(h: u64) -> u64 {
    x3_cf_seq = wadd(x3_cf_seq, 1);
    let i = 0;
    while i < h && i < PR_MAXTX fuel PR_MAXTX {
        let x = x3_rec(i);
        let s = xr_sender_idx(x);
        let t = xr_recip_idx(x);
        if s < XI_MAX {
            x3_cf_m[s] = x3_cf_seq;
        }
        if t < XI_MAX {
            x3_cf_m[t] = x3_cf_seq;
        }
        i = i + 1;
    }
    return 0;
}

// The proposal's hot records 0..h against the block marked last (x3_cf_l).
fn x3_cf_count(h: u64) -> u64 {
    let p = x3_cf_seq;
    let ns = 0;
    let nr = 0;
    let na = 0;
    let i = 0;
    while p != 0 && i < h && i < PR_MAXTX fuel PR_MAXTX {
        let x = x3_rec(i);
        let s = xr_sender_idx(x);
        let t = xr_recip_idx(x);
        let a = 0;
        if s < XI_MAX && x3_cf_m[s] == p {
            ns = wadd(ns, 1);
            a = 1;
        }
        if t < XI_MAX && x3_cf_m[t] == p {
            nr = wadd(nr, 1);
            a = 1;
        }
        na = wadd(na, a);
        i = i + 1;
    }
    x3_cf_l[0] = h;
    x3_cf_l[1] = ns;
    x3_cf_l[2] = nr;
    x3_cf_l[3] = na;
    return 0;
}

// The proposal sealed (ok 1, digest out) or not.
@after(x3_after) @span(out, 32) fn x3_sealed(ok: u64, out: u64) -> u64 {
    if xe_mode == 3 && ok == 1 && x3_live == X3Live.Live && x3_cf() == 1 {
        x3_cf_count(x3_h);
        x3_cf_mark(x3_h);
    }
    x4_sealed(ok, bufaddr(xpp_txr));  // TL_XE4_TXR=1: the sealer's transactions root is the seal's
    if x3_live == X3Live.Live && ok == 1 {
        mem_copy(bufaddr(x3_tag), out, 32);
        x3_valid = 1;
    }
    if xe_mode == 3 && ok == 1 {
        x3_l_gen = wsub(xpp_n, x3_base());
        x3_n_gen = wadd(x3_n_gen, x3_l_gen);
        let c = 0;
        while c < X3_WN fuel X3_WN {
            x3_twhy[c] = wadd(x3_twhy[c], x3_lwhy[c]);
            c = c + 1;
        }
    }
    let pure = 0;
    if xe_mode == 3 && ok == 1 && x3_vm == 0 && x3_live == X3Live.Live {
        pure = 1;
    }
    xsb_note(ok, pure, out);
    x3_live = X3Live.Off;
    return 0;
}

// ---- counters ----------------------------------------------------------------------

var x3_w: [u8; 384] = "x3_hot x3_gen x3_fill x3_inv x3_ring x3_drop x3_rev x3_cut x3_fill_ns x3_k_ns x3_emit_ns x3_rest_us x3_prep_ns x3_rcpt_ns x3_blk x3_rfill_us x3_once_us x3_pf xpp_xns xpp_xs_max x3_rfill_n x3_asm_us x3_imp_us x3_aft_us x3_r3s_us x3_r3w_us x3_root_us x3_gn x3_gh x3_cov x3_esk x3_gclean x3_gexp x3_gxc x3_gxp x3_gxn x3_keep x3_hk x3_hkt x3_sp x3_spl x3_stk x3_rkt x3_atk ";

// Word k of x3_w, then "=" v.
fn x3_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 384 && w <= k fuel 384 {
        let c = x3_w[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The XP line's (the last proposal): hot and general transactions, cells
// filled from the node state, cells the general segment changed (refreshed
// in place), ring slots caught up, cache drops (total), reverts undone
// (total), the gas cut, and L's ns a transaction in each phase, from
// xe_exec_run's clock: fill (the records' completion and the cold cells; of
// it x3_prep_ns the records') and kernel (with the segment's keys) a hot
// transaction, emit (the segment's writes and receipts; of it x3_rcpt_ns
// the receipts) a hot transaction, general (the execution less those
// three and the roots) a general one; the ring and seen fills' us
// (x3_ring_need, the drops), the one-time us the selection does not learn
// (x3_once_us), the keys queued for prefetch, the selection's learned ns a
// transaction (xe_pipe.tl xpp_xns) and the values the ring and seen fills
// read (x3_rfill_n); then x3_why, why each of the rest did not run hot.
fn x3_summary() -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    let h = x3_l_hot;
    let g = x3_l_gen;
    x3_kv(0, h);
    x3_kv(1, g);
    x3_kv(2, x3_l_fill);
    x3_kv(3, x3_l_inv);
    x3_kv(4, x3_l_ring);
    x3_kv(5, x3_n_drop);
    x3_kv(6, x3_n_rev);
    x3_kv(7, x3_cut);
    x3_kv(8, xe_per(x3_l_fus, 1000, h));
    x3_kv(9, xe_per(x3_l_kus, 1000, h));
    x3_kv(10, xe_per(x3_l_eus, 1000, h));
    x3_kv(11, x3_l_xus);
    x3_kv(12, xe_per(x3_l_pus, 1000, h));
    x3_kv(13, xe_per(x3_l_rus, 1000, h));
    x3_kv(15, x3_l_rfus);
    x3_kv(16, x3_l_once);
    x3_kv(17, x3_l_pfq);
    x3_kv(18, xpp_xns);
    x3_kv(20, x3_l_rfn);
    x3_kv(21, x3_l_aus);
    x3_kv(22, wsub(wsub(x3_l_ius, x3_l_eus), pr_stg[PR_G_ROOT]));
    x3_kv(23, x3_l_afus);
    x3_kv(24, x3_l_r3s);
    x3_kv(25, x3_l_r3w);
    x3_kv(26, pr_stg[PR_G_ROOT]);
    x3_kv(27, x3_gn);
    x3_kv(28, x3_gh);
    let gx = x3_gx;
    let ge = 0;
    if gx != 0 {
        ge = 1;
    }
    x3_kv(32, ge);
    x3_kv(36, x3_n_keep);
    x3_kv(37, x3_n_hk);
    x3_kv(38, xn_hk_taken());
    x3_kv(39, xn_sp_taken());
    x3_kv(40, xn_sp_late());
    x3_wprint(0);
    x4_print(0);
    x3r_print(0);
    xn_p2_print();
    return 0;
}

// " x3_why=<reason>:<count>,..." of the proposal (t 0) or the run (t 1),
// "-" when every transaction ran hot.
fn x3_wprint(t: u64) -> u64 {
    put(' ');
    put('x');
    put('3');
    put('_');
    put('w');
    put('h');
    put('y');
    put('=');
    let any = 0;
    let c = 0;
    while c < X3_WN fuel X3_WN {
        let v = x3_lwhy[c];
        if t == 1 {
            v = x3_twhy[c];
        }
        if v != 0 {
            if any == 1 {
                put(',');
            }
            put_num(c);
            put(':');
            put_num(v);
            any = 1;
        }
        c = c + 1;
    }
    if any == 0 {
        put('-');
    }
    return 0;
}

// The builder's RESULT line: the run's totals, the phases' ns a transaction,
// the final xpp_xns and the largest sample it learned (xpp_xs_max).
fn x3_result() -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    let h = x3_n_hot;
    let g = x3_n_gen;
    x3_kv(0, h);
    x3_kv(1, g);
    x3_kv(2, x3_n_fill);
    x3_kv(3, x3_n_inv);
    x3_kv(4, x3_n_ring);
    x3_kv(5, x3_n_drop);
    x3_kv(6, x3_n_rev);
    x3_kv(7, x3_n_cut);
    x3_kv(8, xe_per(x3_u_fill, 1000, h));
    x3_kv(9, xe_per(x3_u_k, 1000, h));
    x3_kv(10, xe_per(x3_u_e, 1000, h));
    x3_kv(11, xe_per(x3_u_rest, 1, x3_u_xblk));
    x3_kv(12, xe_per(x3_u_prep, 1000, h));
    x3_kv(13, xe_per(x3_u_r, 1000, h));
    x3_kv(14, x3_n_blk);
    x3_kv(15, x3_u_rf);
    x3_kv(16, x3_u_once);
    x3_kv(17, x3_n_pfq);
    x3_kv(18, xpp_xns);
    x3_kv(19, xpp_xs_max);
    x3_kv(20, x3_n_rfn);
    x3_kv(27, x3_gn);
    x3_kv(28, x3_gh);
    x3_kv(29, x3_n_cov);
    x3_kv(30, x3_n_esk);
    let gc = x3_gc;
    let g = 0;
    if gc != 0 {
        g = 1;
    }
    x3_kv(31, g);
    let gx = x3_gx;
    let ge = 0;
    if gx != 0 {
        ge = 1;
    }
    x3_kv(32, ge);
    x3_kv(33, x3_n_gxc);
    x3_kv(34, x3_n_gxp);
    x3_kv(35, x3_n_gxn);
    x3_kv(36, x3_n_keep);
    x3_kv(37, x3_n_hk);
    x3_kv(38, xn_hk_taken());
    x3_kv(39, xn_sp_taken());
    x3_kv(40, xn_sp_late());
    x3_kv(41, x3_n_stk);
    x3_kv(42, x3_n_rkt);
    x3_kv(43, x3_n_atk);
    x3_wprint(1);
    x4_print(1);
    x3r_print(1);
    return 0;
}
unitless x3_arm_off "disarms the next import (arm off): us is the microseconds the import waited and its result a status (0), not an offset";
unitless x3_put_nonce "writes the hot segment's seen (nonce) entries: h is a transaction count and its result a status (0), neither one a nonce";
unitless xq_pput "stages payload bytes into the recovery lanes' bank: off is a byte position in that shared mapping, not a state or journal offset";
unitless xq_rput "stages raw transaction bytes into the recovery lanes' bank: off is a byte position in that shared mapping, not a state or journal offset";


// ---- prep lanes ---------------------------------------------------------------
// x3_prep's passes 2-4 on the recovery lanes (xe_rl.tl), pipelined: the
// batch just walked is staged in the next bank (each slot's descriptor and
// payload) and posted as a round, its slots' refs, payload lengths and
// admission bits kept with the bank (xq_bref, xq_bspn, xq_badm, entries ->
// slot xq_bix), and x3_prep returns to walk the next batch while the lanes
// work; the round is joined (xq_fin: its results written into the records,
// then pass 5) before the round after it posts, and after the last batch
// (xq_flush). Pass 5 runs in batch order, so the indexes it hands out are
// the sequential passes'. Each output is a function of its entry's bytes
// alone, so the records are the sequential passes'.
var xq_bref: [u64; 512];            // bank b's slot j (256 b + j): its record's ref
var xq_bspn: [u64; 512];            // its signing payload length (0: none)
var xq_bwk: [u64; 512];             // its walk was the lanes' (x3_swk)
var xq_badm: [u64; 512];            // its admission bit (x3_sadm)
var xq_bix: [u64; 512];             // bank b's entry e -> its slot
var xq_bk0: [u64; 2];               // bank b's first position
var xq_brp: [u64; 2];               // bank b's first ring position + 1 its lanes hash keys for (0 none: x3_rk_next)
var xq_bc: [u64; 2];                // its slots
var xq_bne: [u64; 2];                // its entries
var xq_prd: u64;                    // the round posted and not yet joined (0: none)
var xq_phf: u64;                    // its hardfork
// Slot j's n staged payload bytes into bank b's data at off (staged as
// xq_stage's), when they fit below the results.
@pre(b < 2 && j < XE_KB && n <= XFE_PBS) fn xq_pput(b: u64, off: u64, j: u64, n: u64) {
    if xrl_sh == 0 {
        return;
    }
    let sh = xrl_sh;
    if off <= XRL_R - n {
        hd_copy(mem_sl(sh, XRL_SH, XRL_BK * b + off, n), mem_sl(x3_stpb(j), XFE_PBS, 0, n), n);
    }
}

// The n raw bytes of ref into bank b's data at off (staged as xq_stage's),
// when they fit below the results.
@pre(b < 2 && n <= XSV_RAWC) fn xq_rput(b: u64, off: u64, ref: u64, n: u64) {
    if xrl_sh == 0 {
        return;
    }
    let sh = xrl_sh;
    if n <= XRL_R && off <= XRL_R - n {
        hd_copy(mem_sl(sh, XRL_SH, XRL_BK * b + off, n), x3_sraw(ref, n), n);
    }
}


// Stages and posts the c slots x3_prep just walked (positions k0 ..): 1
// when posted (the round pending in xq_prd), else 0 with nothing posted:
// x3_prep then runs passes 2-4 itself (no lanes, another process, a small
// batch or an oversized payload).
fn xq_stage(k0: u64, c: u64, hf: u64) -> u64 {
    if srq_n != 0 || c > XE_KB || xrl_on() == 0 {
        return 0;
    }
    let n = 0;
    let j = 0;
    while j < c && j < XE_KB fuel XE_KB {
        let pn = x3_spn[j];
        if pn != 0 {
            if pn > XFE_PBS - 20 {
                return 0;
            }
            n = n + 1;
        } else if x3_swk[j] == 1 {
            n = n + 1;
        }
        j = j + 1;
    }
    if n < XRL_MIN {
        return 0;
    }
    if xrl_sh == 0 {
        return 0;
    }
    let sh = xrl_sh;
    let b = xrl_nextb();
    if b >= 2 {
        return 0;
    }
    let bo = XRL_BK * b;
    let off = XRL_DATA;
    let e = 0;
    j = 0;
    while j < c && j < XE_KB && e < EB_MAX fuel XE_KB {
        let pn = x3_spn[j];
        let wk = x3_swk[j];
        if wk == 1 {
            pn = x3_swn[j];
        }
        let st = 0;
        if wk == 0 && pn != 0 && pn <= XFE_PBS - 20 {
            st = 1;
        }
        if wk == 1 && pn <= XSV_RAWC {
            st = 1;
        }
        if st == 1 {
            if pn > XRL_R {
                return 0;
            }
            if off > XRL_R - pn {
                return 0;
            }
            let x = x3_srec(x3_sref[j]);
            let sl = x3_stsl(j);
            let d = xrl_desc(sh, b, e);
            store64(d, off);
            store64(d + 8, pn);
            store64(d + 16, x3_spar[j]);
            store64(d + 120, wk);
            if (xr_flags(x) & XR_F_SENDER) != 0 {
                store64(d + 24, 1);
                hd_copy(mem_sl(d, 128, 96, 20), mem_sl(x, XR_SZ, XR_SENDER, 20), 20);
            } else if wk == 1 {
                store64(d + 24, 0);
            } else {
                if x3_spar[j] > 1 {
                    store64(d + 24, 2);
                } else {
                    store64(d + 24, 0);
                }
                hd_copy(mem_sl(d, 128, 32, 32), mem_sl(sl, XFE_SLS, XFS_R, 32), 32);
                hd_copy(mem_sl(d, 128, 64, 32), mem_sl(sl, XFE_SLS, XFS_S, 32), 32);
            }
            if wk == 1 && pn <= XSV_RAWC {
                xq_rput(b, off, x3_sref[j], pn);
            } else if pn <= XFE_PBS - 20 {
                xq_pput(b, off, j, pn);
            }
            off = wadd(off, (pn + 7) & 0xfffffffffffffff8);
            xq_bix[256 * b + e] = j;
            e = e + 1;
        }
        j = j + 1;
    }
    j = 0;
    while j < c && j < XE_KB fuel XE_KB {
        xq_bref[256 * b + j] = x3_sref[j];
        xq_bspn[256 * b + j] = x3_spn[j];
        xq_badm[256 * b + j] = x3_sadm[j];
        xq_bwk[256 * b + j] = x3_swk[j];
        j = j + 1;
    }
    xq_bk0[b] = k0;
    xq_bc[b] = c;
    xq_bne[b] = e;
    // posted before the round before is joined (two rounds live, one a
    // bank): the lanes work on through that join and its pass 5
    let hf0 = xq_phf;
    xrl_rpn = x3_rk_next(e);
    xq_brp[b] = xrl_rpn;
    let rd = xrl_go(e);
    if rd == 0 || (rd & 1) != b {
        // (never: xrl_on held) the batch by itself: passes 2-4 here
        xq_flush();
        return 0;
    }
    xq_flush0(xq_prd, hf0);
    xq_prd = rd;
    xq_phf = hf;
    return 1;
}

// Joins the pending round (if any, xq_flush0): its results into the records (sender,
// flag, replay hash, seen key), then its pass 5. A round the lanes did not
// run leaves its records without a sender: pass 5 then sends them to the
// general tier (X3_W_SENDER).
fn xq_flush() -> u64 {
    let rd = xq_prd;
    xq_prd = 0;
    return xq_flush0(rd, xq_phf);
}

// Round rd's join, write-back and pass 5 (hf its hardfork); nothing for 0.
fn xq_flush0(rd: u64, hf: u64) -> u64 {
    if rd == 0 {
        return 0;
    }
    let b = rd & 1;
    if b >= 2 || xrl_sh == 0 {
        return 0;
    }
    let n = xq_bne[b];
    let c = xq_bc[b];
    if n > EB_MAX || c > XE_KB {
        return 0;
    }
    let sh = xrl_sh;
    let k0 = xq_bk0[b];
    if xrl_join(rd, n) == 1 {
        let e = 0;
        while e < n && e < EB_MAX fuel EB_MAX {
            let j = xq_bix[256 * b + e];
            if j < XE_KB {
                let x = x3_srec(xq_bref[256 * b + j]);
                let d = xrl_desc(sh, b, e);
                let o = xrl_out(sh, b, e);
                if xq_bwk[256 * b + j] == 1 {
                    x3_wapply(x, xrl_wout(sh, b, e), b, j, wadd(k0, j), hf);
                }
                if load64(o) == 1 && xq_bspn[256 * b + j] != 0 {
                    if load64(d + 24) != 1 {
                        hd_copy(mem_sl(x, XR_SZ, XR_SENDER, 20), mem_sl(o, 128, 40, 20), 20);
                        xfe_flag(x, XR_F_SENDER);
                    }
                    hd_copy(mem_sl(x, XR_SZ, XR_REPLAY, 32), mem_sl(o, 128, 64, 32), 32);
                    hd_copy(mem_sl(x, XR_SZ, XR_SEEN, 32), mem_sl(o, 128, 96, 32), 32);
                    let si = x3_mki(x);
                    if si < X3_MKT {
                        let st = x3_stc(si);
                        hd_copy(mem_sl(st, 64, 0, 32), mem_sl(o, 128, 96, 32), 32);
                        hd_copy(mem_sl(st, 64, 32, 32), xrl_tkout(sh, b, e), 32);
                    }
                }
            }
            e = e + 1;
        }
        x3_rk_take(sh, b, xq_brp[b], n);
    } else {
        // (never: the round was posted) the lanes' walks undone
        let j = 0;
        while j < c && j < XE_KB fuel XE_KB {
            if xq_bwk[256 * b + j] == 1 {
                let r = x3_nohot(x3_srec(xq_bref[256 * b + j]), hf, X3_W_WALK);
                let p1 = wadd(k0, j);
                if p1 < PR_MAXTX {
                    x3_rsn[p1] = r;
                }
            }
            j = j + 1;
        }
    }
    let j7 = 0;
    while j7 < c && j7 < XE_KB fuel XE_KB {
        let ja = j7 + 8;
        if ja < c && ja < XE_KB {
            x3_p5pf(xq_bref[256 * b + ja], 0);
        }
        let jb = j7 + 4;
        if jb < c && jb < XE_KB {
            x3_p5pf(xq_bref[256 * b + jb], 1);
        }
        x3_p5one(wadd(k0, j7), xq_bref[256 * b + j7], xq_bspn[256 * b + j7], xq_badm[256 * b + j7], hf);
        j7 = j7 + 1;
    }
    return 1;
}
