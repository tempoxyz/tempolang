// state_disk3_r3.tl: STATE_FILES=disk3's roots through W2's streaming root
// engine (store/r3.tl, docs/engine/r3.md) instead of v2_root_pending, prefix
// d3s_ (docs/engine/disk3.md section 4). On by default (TL_D3_R3=0 turns it off); with TL_D3_R3=0
// every wrapper below is the store/v3_rt.tl call it wraps and
// node/state_disk3.tl roots through v2 (with its kept layers) as before.
//
// r3 holds one state; this file keeps it equal to the record table's state
// at r3's POSITION (d3s_p: the overlay slots from the committed head to
// d3s_top, the open block included), and moves that position to the
// node's current one (d3_top) before every write it streams and every root:
//   - a write in the open block (the d3s_aput / d3s_sput / d3s_akill
//     wrappers) streams the key's new visible value at once (hashed keys
//     from the table's caches: v3t_ahk, v3t_shs; an account as r3_acct of
//     its fields, an absent one as r3_delacct; a destroy as r3_delacct),
//     so the workers apply and hash while the block executes;
//   - a move (ovl_open on another parent, a seal and a new block, home):
//     d3s_sync streams the visible value at the new position of every key
//     the slots off the common prefix wrote, accounts first (a wipe in the
//     new slots as r3_delacct then r3_acct), then slots; tries are
//     canonical, so the order of keys does not matter;
//   - a revert (d3s_revert), an abort (d3s_abort): the keys the undone
//     writes named (the journal's records from the checkpoint, the open
//     slot's lists) are captured before the table forgets them and streamed
//     at their restored values after;
//   - a drop (d3s_drop) of a slot on the current path positions the table
//     at its parent first, so the sync sees the dropped slots' lists; a
//     commit (d3s_commit1) of r3's bottom slot only shortens d3s_p (its
//     writes are the store's now, the state is the same), another fork's
//     syncs to it first;
//   - a wipe undone (a destroy's slot dropped or reverted): r3 forgot the
//     account's storage at the wipe, so the account is rebuilt: r3_delacct,
//     r3_acct, every committed slot from the store (v2_slots_iter, by hashed
//     key) when no visible wipe hides them, then every slot of the account
//     the current path wrote, at its visible value (d3s_rebuild).
// d3_close's root is then "close and wait" (d3s_root). At store open the
// store switches to given roots (store/v2_wal.tl v2_given_begin: every
// layer merged, so v2's summaries are the pages' state, and v2 roots
// nothing on the block path any more); r3's workers fork over
// store/v3_r3p.tl, the provider over the pages alone, each on a
// generation-only reader epoch reserved here. Every TL_D3_R3_EPOCH
// finalizations (default 256; at an adoption with few layers left, or past
// twice that) r3 restarts over the pages as they are then, the finalized
// layers above them streamed first (v3p_catchup), so the pinned pages go
// back to the store (docs/engine/r3.md: no eviction yet).
// Finalization takes r3's root: a sealed slot whose close was r3's last,
// over the kept chain and without a destroy, is staged and kept at its seal
// with r3's storage roots of the accounts it changed (d3s_keep: r3_sroot_get
// into v2g_sroot, v2_keep_given) and finalized from the kept layer (no
// root); any other slot is finalized from staging (d3s_fin): r3 closed at
// the head and then at the slot, so the second close's export names every
// account the slot changed, its root checked against the one the slot was
// sealed with (exit 73), then v2_finalize_given. v2 checks the given roots
// itself at every merge (the merged state's root, exit 116) and at every
// recovery (the WAL replays with v2's roots).
// Knobs: TL_D3_R3 (1, the default: r3; 0: v2's roots), TL_D3_R3_W (workers, 0: inline in this process;
// default 4), TL_D3_R3_FLUSH (writes per worker between hash-ahead passes,
// default 4096; 0: hash only at the close), TL_D3_R3_EPOCH, TL_D3_R3_STATS (an r3: line
// of root timings every N roots), TL_D3_R3_WARM (the warm-up's wait at open in
// ms, default 30000; 0: no warm-up; d3s_warm), TL_D3_WARM_BG (1: the open
// posts the warm-up and goes on; default 0), TL_D3_R3_PROV (the provider's
// v3p_pmode: 3, the default, the provider before kept buckets; 0 kept
// buckets and branch answers, off by default: docs/engine/r3.md; 4 and 5
// move it from 3 to 0 once: d3s_pv_move), TL_D3_R3_MIB and TL_D3_R3_SHARE
// (r3's budget a worker: d3s_mib_def), TL_D3_R3_RVA (1: the block-begin
// prefetch's keys go to r3 as reveal-only hints, d3s_rva_*; 0, the default: none).
// Exits: 74 an r3 call failed (a worker died or halted), 73 a root r3 gave
// differs from v2's for the same finalized block, 95 the capture is full.

@deterministic;

const D3S_CAP = 16777216;          // captured entries (an abort's or a revert's)
const D3S_SLOT = 9223372036854775808; // bit 63: a slot entry
const D3S_RB = 4611686018427387904;   // bit 62: an account to rebuild
const D3S_E = 4611686018427387903;    // the entry
// r3_prod's sites: which of this file's functions streamed (its exit 100
// message names one when a process other than r3's producer gets there)
enum D3sProd {
    Acct = 1,              // d3s_acct_e
    Slot,              // d3s_slot_e
    Rebuild,           // d3s_rebuild
    Sync,              // d3s_acct_sync
    Close,             // d3s_post
    Stop,              // d3s_stop
    Warm = 8,              // d3s_warm
    Xcatch,            // d3s_xcatch
    Evict,             // d3s_evict
    Feed,              // d3sf_send
    Prof,              // d3s_post (TL_D3_R3_PROF)
    Hint,              // d3s_rva_acct, d3s_rva_slot, d3s_rva_batch
    Pmode,             // d3s_pv_move (TL_D3_R3_PROV=4)
}

var d3s_on: u64;
// R3 runs and roots.
machine D3sUp {
    Down, Up;
    * -> Down;
    * -> Up;
}
var d3s_up: D3sUp;                   // 1: r3 runs and roots
var d3s_nw: u64;
var d3s_inl: u64;
var d3s_flush: u64;
var d3s_epoch: Len;
var d3s_fins: u64;                 // finalizations since r3 (re)started
var d3s_bn: R3Close;                   // r3's next close
var d3s_top: u64;                  // r3's position: its top slot (V3T_NONE: the head)
var d3s_p: [u64; 1040];            // the path to it, oldest first
@range(1041) var d3s_np: u64;
var d3s_c: [u64; 1040];            // the current path (d3s_sync's scratch)
@range(1041) var d3s_nc: u64;
var d3s_cap: [u64; 16777216];
@range(16777217) var d3s_ncap: u64;
var d3s_b: [u8; 112];
var d3s_v: [u8; 32];
var d3s_k: [u8; 32];
var d3s_hs: [u8; 32];
var d3s_rt: [u8; 32];
var d3s_k_on: [u8; 16] = "TL_D3_R3=";
var d3s_k_w: [u8; 16] = "TL_D3_R3_W=";
var d3s_k_fl: [u8; 16] = "TL_D3_R3_FLUSH=";
var d3s_k_ep: [u8; 16] = "TL_D3_R3_EPOCH=";
// Under the stager r3 restarts once a worker's resident tries pass
// TL_D3_R3_MIB MiB (default d3s_mib_def's; 0: never): the stager forks the
// new workers (d3s_xrestart; docs/engine/r3_bound.md). TL_D3_R3_SHARE=P:
// that default is P percent of the process's memory shared by the workers
// (default 25; 1 to 100, else 25); an explicit TL_D3_R3_MIB wins.
var d3s_k_mib: [u8; 16] = "TL_D3_R3_MIB=";
var d3s_k_share: [u8; 16] = "TL_D3_R3_SHARE=";
var d3s_mib: u64;
var d3s_k_xu: [u8; 16] = "TL_D3_R3_XU=";
// TL_D3_R3_PF=1: r3's workers read ahead the pages their reveals will ask
// for, in one batch a drain (store/r3.tl r3_pf_scan, store/v3_r3p.tl
// r3p_prefetch); 0, the default: each reveal reads its pages one at a time
var d3s_k_pf: [u8; 16] = "TL_D3_R3_PF=";
var d3s_k_spl: [u8; 16] = "TL_D3_R3_SPLIT=";
var d3s_spl: u64;                  // 1: writes routed by r3's regions (TL_D3_R3_SPLIT)
// TL_D3_R3_TAIL=T: r3's late hash-ahead passes (store/r3.tl r3_config_tail,
// docs/engine/r3.md "The close's timeline and the late passes"): T > 1 one
// pass a block once its records reach the previous block's less T, 1 the
// adaptive passes; 0, the default: off. TL_D3_R3_TAILH=1: those passes hash
// the hot leaves too (default 0)
var d3s_k_tail: [u8; 16] = "TL_D3_R3_TAIL=";
var d3s_k_tailh: [u8; 16] = "TL_D3_R3_TAILH=";
// r3's eviction under the stager (d3s_evict): TL_D3_R3_EVICT=K the idle
// closes (0, the default: off), TL_D3_R3_EVALL=1 (tests) at every new
// generation rather than past three quarters of the budget,
// TL_D3_R3_EVCAN=1 (tests) the canary: the newest close named instead of
// the generation's block's, so a trie written after the view is freed
var d3s_evk: u64;
var d3s_evall: u64;
var d3s_evcan: u64;
var d3s_evgen: u64;                // the generation + 1 of the last eviction
var d3s_n_evict: u64;              // evictions asked
var d3s_k_evk: [u8; 16] = "TL_D3_R3_EVICT=";
// TL_D3_R3_EVD=D: the eviction also makes stubs of cold clean subtrees at
// nibble depth D or more inside the tries it keeps (store/r3.tl
// r3_evict_sub); default 5, 0: whole tries only
var d3s_evd: u64;
var d3s_k_evd: [u8; 16] = "TL_D3_R3_EVD=";
// TL_D3_R3_EVT=P: the eviction inside tries stops once a worker's live
// units are P percent of TL_D3_R3_MIB or fewer, freeing the oldest cold
// subtrees first (store/r3.tl r3_evict_sub's target); 0, the default:
// every cold subtree
var d3s_evt: u64;
var d3s_k_evt: [u8; 16] = "TL_D3_R3_EVT=";
// TL_D3_R3_EVTU=U (tests): the target in live units instead
var d3s_evtu: u64;
var d3s_k_evtu: [u8; 16] = "TL_D3_R3_EVTU=";
// TL_D3_R3_EVNEAR=P (1..99): the eviction starts once some worker's pool
// footprint passes P percent of TL_D3_R3_MIB, the restart's budget
// (d3s_over), rather than three quarters of it; 0, the default: 75
var d3s_evnear: u64;
var d3s_k_evnear: [u8; 24] = "TL_D3_R3_EVNEAR=";
var d3s_k_eva: [u8; 16] = "TL_D3_R3_EVALL=";
var d3s_m_ev0: [u8; 32] = "state_disk3: r3 evictions ";
// TL_D3_R3_PROF=N (measurement): every N closes the workers print a
// profile of their tries (store/r3.tl r3_prof, "r3prof" lines; each walks
// its whole pool, so a profiled close waits for it). 0: never.
var d3s_prof: u64;
var d3s_k_prof: [u8; 16] = "TL_D3_R3_PROF=";
var d3s_m_ev1: [u8; 8] = " tries ";
var d3s_m_ev2: [u8; 16] = " refused ";
var d3s_m_ev3: [u8; 24] = "state_disk3: r3 evict ";
var d3s_m_ev4: [u8; 16] = " subtrees ";
var d3s_m_ev5: [u8; 16] = " freed MiB ";
var d3s_xu: u64;                   // tests: the budget in live units instead (0: TL_D3_R3_MIB's)
var d3s_n_xrest: u64;              // restarts forked by the stager
var d3s_n_xdefer: u64;             // idles past the budget whose restart waited (xe's seam: node/state_disk3_xe.tl d3e_xrs)
var d3s_n_xcatch: u64;             // records the catch-ups streamed
var d3s_xo: [u8; 192];             // a catch-up op
var d3s_xh: [u8; 128];             // its entry's header
var d3s_k_st: [u8; 16] = "TL_D3_R3_STATS=";
var d3s_xow: [u8; 32];             // keccak of the Nonce precompile's address (r3_config_xown)
var d3s_k_wm: [u8; 16] = "TL_D3_R3_WARM=";
var d3s_wm: u64;                   // the warm-up: 0 off, else ms the store's open waits for it (TL_D3_R3_WARM)
var d3s_wo: [u8; 32];              // the Nonce precompile's hashed address
var d3s_wok: u64;                  // stats: 1 the open's warm-up finished in time
var d3s_k_wbg: [u8; 16] = "TL_D3_WARM_BG=";
// The provider under r3 (store/v3_r3p.tl v3p_pmode): 3 (default) keeps no
// bucket and answers below a bucket with the leaves (r3 inserts and hashes
// every one); 0 each worker keeps the bucket it read and answers below a
// bucket with the branch of its leaves (bit 0 keeps none, bit 1 answers with
// the leaves). 0 was the default from #934 to here, and cost xe over disk3
// 42% at 10 GiB on the bench box (docs/engine/r3.md "Cold buckets"), so it
// is off until an N=3 bench-box A/B on the row config wins.
var d3s_k_prov: [u8; 16] = "TL_D3_R3_PROV=";
// TL_D3_R3_PROV=4 and 5 (off by default; docs/engine/r3.md "Cold buckets"):
// the provider starts at 3 and moves to 0 once, for the rest of the
// process. 0 wins where r3's workers would pass their budget (each reveal's
// leaves inserted and hashed in r3 fill the pool, and the restart past it,
// d3s_over, costs a settle), 3 where they stay under it with few reveals.
//   - 4 (Rate): in place at a close (r3_pmode: every worker takes it
//     between that close and the next block's first record, so no
//     restart), at the first of: the reveals per close (the r3: line's rv=,
//     r3_wstat 6 summed over the workers) averaging TL_D3_R3_PVRV (default
//     1000) or more over a window of TL_D3_R3_PVN closes (default 32),
//     counted from TL_D3_R3_PVSK closes (default 64) after r3 starts and
//     once its warm-up is done; or some worker's footprint (as d3s_over
//     reads it) at TL_D3_R3_PVFP percent of its budget or more (default
//     90; 0: never). Else at the first restart past the budget, as 5.
//   - 5 (Restart): at the first restart past the budget only
//     (d3s_xrestart): the new workers fork at 0.
//   - 6 (Rate, by restart): 4's triggers, but the move is a restart at the
//     next restart point (d3s_pv_due): 4 moved in place keeps the leaves
//     mode 3 inserted (~1.7 GiB of a 4 GiB pool 25 s in, bloat10gf), so its
//     pool reached the restart past the budget ~170 blocks before 0's.
// The mode changes how the provider answers, never what it answers (every
// answer is its worker's view's), so roots are the same either way. One
// line when it moves: "state_disk3: r3 provider auto -> 0 at block N
// (reveals|footprint|restart)".
machine D3sPauto {
    Off, Rate, Restart, Moved, RateRs, Due;
    Off -> Rate | Restart | RateRs;
    Rate -> Moved;
    Restart -> Moved;
    RateRs -> Due | Moved;
    Due -> Moved;
    * -> Off;
}
var d3s_pauto: D3sPauto;
var d3s_k_pvrv: [u8; 16] = "TL_D3_R3_PVRV=";
var d3s_k_pvn: [u8; 16] = "TL_D3_R3_PVN=";
var d3s_k_pvsk: [u8; 16] = "TL_D3_R3_PVSK=";
var d3s_k_pvfp: [u8; 16] = "TL_D3_R3_PVFP=";
var d3s_pvrv: u64;                 // reveals a close the window must average
var d3s_pvn: u64;                  // the window's closes
var d3s_pvsk: u64;                 // closes after r3 starts before a window counts
var d3s_pvfp: u64;                 // percent of the budget a footprint moves it at
var d3s_pv_up: u64;                // closes since r3 (re)started
var d3s_pv_nc: u64;                // closes in the window
var d3s_pv_rv: u64;                // reveals in it
var d3s_pv_last: u64;              // the workers' reveals at the last close
var d3s_pv_num: BlockNum;          // the last close's block
var d3s_m_pv: [u8; 48] = "state_disk3: r3 provider auto -> 0 at block ";
var d3s_m_pv1: [u8; 16] = " (reveals)\n";
var d3s_m_pv2: [u8; 16] = " (footprint)\n";
var d3s_m_pv3: [u8; 16] = " (restart)\n";
var d3s_wbg: u64;                  // 1: the open posts the warm-up and does not wait (TL_D3_WARM_BG)
// A background warm-up: none pending, or posted and not seen done yet
// (d3s_warm_poll).
machine D3sWarm {
    Idle, Pending;
    Idle -> Pending | Idle;
    Pending -> Idle | Pending;
}
var d3s_wpend: D3sWarm;
var d3s_wt0: u64;                  // when it was posted (ns)
var d3s_m_wbg: [u8; 48] = "state_disk3: r3 warm-up in the background\n";
var d3s_m_wbd: [u8; 48] = "state_disk3: r3 warm-up done (background) ms ";
var d3s_m_wm: [u8; 40] = "state_disk3: r3 warm-up done ms ";
var d3s_m_on: [u8; 40] = "state_disk3: r3 roots, workers ";
var d3s_m_mib: [u8; 24] = " restart MiB a worker ";
var d3s_m_err: [u8; 40] = "\nstate_disk3: r3 failed, error ";
var d3s_m_fin: [u8; 64] = "\nstate_disk3: r3's root differs from the sealed one at block ";
// counters
var d3s_n_roots: Len;
var d3s_n_live: u64;
var d3s_n_sync: u64;
var d3s_n_skeys: u64;
var d3s_n_rebuild: u64;
var d3s_n_restart: u64;
var d3s_n_fin: u64;
var d3s_n_keep: u64;
var d3s_n_krefused: u64;
var d3s_ns: u64;
var d3s_srs: [u8; 75497472];       // storage roots for v2 (V2G_SRCAP records of V2G_SRE bytes: r3_sroot_get's layout)
var d3s_ctop: u64;                 // the position at r3's last close (d3_top then)
var d3s_cbn: R3Close;                  // that close's number
var d3s_m_sr: [u8; 80] = "\nstate_disk3: r3's storage roots disagree with the store at block ";

// The number after key (kn bytes, its '=' included) in the environment
// d3_env_read left in d3_envb (n bytes), else def. A kn that does not end
// the key at its '=' (past 16 bytes, or a miscount) halts (exit 99) rather
// than read the knob as unset.
@span(key, 16) fn d3s_env(key: u64, kn: u64, n: u64, def: u64) -> u64 {
    if kn > 16 || kn == 0 {
        exit(99);
        return def;
    }
    if load8(key + kn - 1) != '=' {
        exit(99);
        return def;
    }
    if n > D3_ENVB {
        return def;
    }
    let i = 0;
    let prev = 0;
    while i < n && i < D3_ENVB fuel 131073 {
        if prev == 0 {
            let k = 0;
            let ok = 1;
            while k < kn && k < 16 && ok == 1 fuel 16 {
                let q = i + k;
                if q >= n || q >= D3_ENVB || d3_envb[q] != load8(key + k) {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 {
                let v = 0;
                let got = 0;
                let q2 = i + kn;
                let it = 0;
                while it < 10 fuel 10 {
                    it = it + 1;
                    if q2 >= n || q2 >= D3_ENVB || v > 100000000 {
                        break;
                    }
                    let c = d3_envb[q2];
                    if c < '0' || c > '9' {
                        break;
                    }
                    v = v * 10 + (c - '0');
                    got = 1;
                    q2 = q2 + 1;
                }
                if got == 1 {
                    return v;
                }
                return def;
            }
        }
        prev = d3_envb[i];
        i = i + 1;
    }
    return def;
}

@halts("halt primitive: stops the process") fn d3s_fail(e: u64) -> ! {
    flush();
    d3_say(bufaddr(d3s_m_err), 40);
    put_num(e);
    d3x_diag();
    put(10);
    flush();
    exit(74);
    return 0;
}

// The workers' reader epochs reserved (they fork with the store as it is),
// r3's position the committed head: what r3 needs before its workers fork.
fn d3s_pins() -> u64 {
    v2_abort();
    let r = d3s_nw;
    let inl = 0;
    if r == 0 {
        r = 1;
        inl = 1;
    }
    d3s_inl = inl;
    let w = 0;
    while w < 16 fuel 16 {
        v3p_slot[w] = 0;
        if inl == 0 && w < r {
            // the provider reads the pages alone: no delta layer is pinned
            v3p_slot[w] = v2e_reserve_gen();
        }
        w = w + 1;
    }
    d3n_rebase();
    d3s_np = 0;
    d3s_top = V3T_NONE;
    d3s_fins = 0;
    d3s_loads = v2g_stat(11);
    return r;
}

// The warm-up (store/r3.tl r3_warm): r3's workers reveal and hash the
// Nonce precompile's storage trie (the expiring-nonce ring and seen set,
// whose writes land at random over millions of slots, so every bucket is
// touched within a few blocks) in their idle time after every start. At the
// store's open the node waits for it, at most d3s_wm ms, so the first
// blocks do not pay for it; after a restart between blocks it runs alongside
// them. TL_D3_R3_WARM=0 turns it off.
fn d3s_warm(wait: u64) -> u64 {
    if d3s_wm == 0 || d3s_inl == 1 {
        return 0;
    }
    st_keccak256(bufaddr(d3h_naddr), 20, bufaddr(d3s_wo));
    r3_warm(r3_prod(D3sProd.Warm), bufaddr(d3s_wo));
    if wait == 1 && d3s_wbg == 1 {
        // TL_D3_WARM_BG=1: the open goes on; the workers warm in their
        // idle time between records (it never touches the root block, so
        // the first closes need not wait for it) and d3s_warm_poll says when
        // it finished
        d3s_wt0 = r3s_now();
        d3s_wpend = D3sWarm.Pending;
        d3_say(bufaddr(d3s_m_wbg), 42);
        flush();
        return 0;
    }
    if wait == 1 {
        let t0 = r3s_now();
        d3s_wok = r3_warm_wait(d3s_wm);
        d3_say(bufaddr(d3s_m_wm), 40);
        put_num(wsub(r3s_now(), t0) / 1000000);
        put(10);
        flush();
    }
    return 0;
}

// Between blocks (state_disk3.tl d3_idle): a background warm-up's end
// reported once (its time from the open's post).
fn d3s_warm_poll() -> u64 {
    if d3s_wpend != D3sWarm.Pending || d3s_up != D3sUp.Up {
        return 0;
    }
    if r3_warm_done() == 0 {
        return 0;
    }
    d3s_wpend = D3sWarm.Idle;
    d3s_wok = 1;
    d3_say(bufaddr(d3s_m_wbd), 46);
    put_num(wsub(r3s_now(), d3s_wt0) / 1000000);
    put(10);
    return flush();
}

// r3 started at store open (r3_start: its mapping and the JIT keccak).
fn d3s_go() -> u64 {
    let r = d3s_pins();
    if r3_start(r, d3s_inl, d3s_flush) != 0 {
        return d3s_fail(R3Err.Dead);
    }
    d3s_up = D3sUp.Up;
    v3p_catchup(v2l_fcount());
    d3s_warm(1);
    return 0;
}

// r3 restarted between blocks (the block path: r3_respawn allocates nothing).
fn d3s_regp() -> u64 {
    let r = d3s_pins();
    if r3_respawn(r, d3s_inl, d3s_flush) != 0 {
        return d3s_fail(R3Err.Dead);
    }
    d3s_up = D3sUp.Up;
    // the new workers' counters start at 0
    d3s_pv_reset();
    // over the pages: the finalized layers above them first (the kept ones
    // are slots above the head, which the next sync streams)
    if d3t_nocatch() == 0 {
        v3p_catchup(v2l_fcount());
    }
    d3s_warm(0);
    return 0;
}

fn d3s_stop() -> u64 {
    d3sf_lost();
    r3_stop(r3_prod(D3sProd.Stop));
    let w = 0;
    while w < 16 fuel 16 {
        // under the stager the slots are its to release (d3x_r3_fork)
        if v3p_slot[w] != 0 && d3x_on != D3xRole.Leader {
            v2e_release(v3p_slot[w]);
            v3p_slot[w] = 0;
        }
        w = w + 1;
    }
    return 0;
}

// TL_D3_R3_MIB's default, a worker's resident budget (its pool footprint):
// pc percent (TL_D3_R3_SHARE, default 25: a quarter) of the memory the
// process has (cg MiB: its memory cgroup's limit or the machine's RAM, the
// smaller, lib/layout.tl ly_mib) shared by the nw workers, at least 384:
// 1536 at a 24 GiB cap and 4 workers at 25, the
// live budget the 10 GiB cold-heavy load ran with (3072 was OOM-killed in
// its warm phase). The 75 GiB 150k load holds each worker at a 1,280 MiB
// footprint, under it; a restart every few blocks there (a 768 MiB budget)
// stopped the chain (docs/engine/r3_bound.md).
fn d3s_mib_def(cg: u64, nw: u64, pc: u64) -> u64 {
    let p = pc;
    if p == 0 || p > 100 {
        p = 25;
    }
    let dv = wmul(nw, 100);
    if cg == 0 || dv == 0 || cg > 1099511627776 {
        return 1536;
    }
    let m = wmul(cg, p) / dv;
    if m < 384 {
        return 384;
    }
    return m;
}

// At store open (sb_store_load): r3 on unless TL_D3_R3=0 (finalization takes
// r3's root and keeps layers since aff31a7e: docs/engine/disk3.md 4).
fn d3s_start() -> u64 {
    if d3s_up == D3sUp.Up || d3_store == D3Store.Closed {
        return 0;
    }
    let n = d3_env_read();
    d3s_on = d3s_env(bufaddr(d3s_k_on), 9, n, 1);
    if d3s_on != 1 {
        return 0;
    }
    d3s_nw = d3s_env(bufaddr(d3s_k_w), 11, n, ly_count(LY_R3D3));
    if d3s_nw > R3_WMAX {
        d3s_nw = R3_WMAX;
    }
    ly_use(LY_R3D3, d3s_nw);
    d3s_flush = d3s_env(bufaddr(d3s_k_fl), 15, n, 256);
    let pv = d3s_env(bufaddr(d3s_k_prov), 14, n, 3);
    d3s_pauto = D3sPauto.Off;
    if pv == 4 {
        d3s_pauto = D3sPauto.Rate;
        pv = 3;
    } else if pv == 5 {
        d3s_pauto = D3sPauto.Restart;
        pv = 3;
    } else if pv == 6 {
        d3s_pauto = D3sPauto.RateRs;
        pv = 3;
    }
    v3p_pmode = pv & 3;
    d3s_pvrv = d3s_env(bufaddr(d3s_k_pvrv), 14, n, 1000);
    d3s_pvn = d3s_env(bufaddr(d3s_k_pvn), 13, n, 32);
    d3s_pvsk = d3s_env(bufaddr(d3s_k_pvsk), 14, n, 64);
    d3s_pvfp = d3s_env(bufaddr(d3s_k_pvfp), 14, n, 90);
    d3s_pv_reset();
    d3s_epoch = d3s_env(bufaddr(d3s_k_ep), 15, n, 256);
    d3s_mib = d3s_env(bufaddr(d3s_k_mib), 13, n, d3s_mib_def(ly_mib(), d3s_nw, d3s_env(bufaddr(d3s_k_share), 15, n, 25)));
    d3s_xu = d3s_env(bufaddr(d3s_k_xu), 12, n, 0);
    // before r3 starts: its workers inherit it
    r3_config_pf(d3s_env(bufaddr(d3s_k_pf), 12, n, 1));
    if d3s_inl == 0 && ly_cpus() <= wadd(d3s_nw, 1) {
        r3_config(0, 64);
    }
    // TL_D3_R3_SPLIT=1: load-based regions (store/r3.tl r3_config_split),
    // planned over the stager's workers; off by default. Before r3_start,
    // which maps the split table and the overlay the workers inherit
    d3s_spl = d3s_env(bufaddr(d3s_k_spl), 15, n, 0) & 1;
    if d3s_spl == 1 {
        r3_config_split(1, 4096);
        r3_config_split_remote(1);
    }
    r3_config_tail(d3s_env(bufaddr(d3s_k_tail), 14, n, 0), d3s_env(bufaddr(d3s_k_tailh), 15, n, 0));
    d3s_rva = d3s_env(bufaddr(d3s_k_rva), 13, n, 0) & 1;
    d3s_evk = d3s_env(bufaddr(d3s_k_evk), 15, n, 0);
    d3sf_on = d3s_env(bufaddr(d3sf_k), 8, n, 0);
    d3s_evall = d3s_env(bufaddr(d3s_k_eva), 15, n, 0);
    d3s_evd = d3s_env(bufaddr(d3s_k_evd), 13, n, 5);
    d3s_evt = d3s_env(bufaddr(d3s_k_evt), 13, n, 0);
    d3s_evtu = d3s_env(bufaddr(d3s_k_evtu), 14, n, 0);
    d3s_evnear = d3s_env(bufaddr(d3s_k_evnear), 16, n, 0);
    d3s_prof = d3s_env(bufaddr(d3s_k_prof), 14, n, 0);
    // the test builds' canary (tests/d3_canary.tl d3t_r3_evcan)
    d3s_evcan = d3t_r3_evcan();
    // the test builds' canary knobs (tests/d3_canary.tl; a no-op in a node:
    // node/state_disk3_canary_none.tl)
    d3t_env(n);
    d3sf_can = d3t_sf_can();
    // an "r3:" line of root timings every that many roots (0: none)
    r3_stat_every = d3s_env(bufaddr(d3s_k_st), 15, n, 0);
    // with it, the Nonce precompile's storage trie's share of the workers'
    // work on that line (nx=; store/r3.tl r3_config_xown), before r3 starts
    // (mode 1, Stat; mode 2, Ext, is NDB's: docs/engine/ndb.md)
    st_keccak256(bufaddr(d3h_naddr), 20, bufaddr(d3s_xow));
    let xmode = 0;
    if r3_stat_every != 0 {
        xmode = 1;
    }
    r3_config_xown(xmode, bufaddr(d3s_xow));
    // the warm-up's wait at open, ms (0: no warm-up)
    d3s_wm = d3s_env(bufaddr(d3s_k_wm), 14, n, 30000);
    // 1: the open does not wait for it (default 1: warm up asynchronously)
    d3s_wbg = d3s_env(bufaddr(d3s_k_wbg), 14, n, 1);
    // given roots: every layer merged (pages and summaries agree), v2 roots
    // nothing from here on
    d3_rc(v2_given_settle(), 8);
    // the bucket records' arena (once: a run path maps nothing)
    d3s_bk_init();
    // TL_D3_NDB=1: the Nonce precompile's database and its root worker, and
    // r3 told its storage is external (node/state_disk3_ndb.tl), before r3
    // forks
    d3_rc(d3n_open(bufaddr(d3_path)), 40);
    d3s_go();
    d3_say(bufaddr(d3s_m_on), 40);
    put_num(d3s_nw);
    d3_say(bufaddr(d3s_m_mib), 24);
    put_num(d3s_mib);
    put(10);
    return 0;
}

// --- reveal ahead (TL_D3_R3_RVA; off by default) ----------------------------------
// The keys the block-begin prefetch selects (node/state_disk3_pfb.tl
// d3_prefetch: every key v3k derived, held by the table or read, and each
// read slot's owner) go to r3 as reveal-only hints (store/r3.tl r3_hint)
// before the block runs, so r3's workers reveal their paths, and read the
// provider's pages for them, while it executes rather than when its
// records arrive. A hint changes no value and no root at any position r3
// holds (a reveal only expands a stub into the base's content, which a
// prefix r3 never wrote still has), so it needs no sync, no capture and no
// feed rule (D3sFeed counts the bytes it forwards, not ring records); only
// r3's producer sends them, with forked workers (a forked child's
// prefetch, d3pf_rd_txs, sends none), and a full ring drops them rather
// than wait. The hashed keys come from the table's caches (v3t_ahk,
// v3t_shs) for held keys and from the batch's own hashing (v3p_hkp,
// v3p_hsp) for the rest: no keccak of its own beyond the caches' misses.
var d3s_k_rva: [u8; 16] = "TL_D3_R3_RVA=";
var d3s_rva: u64;                  // TL_D3_R3_RVA (0, the default: no hints)
var d3s_hz: [u8; 32];              // an account hint's owner (unused: zero)
var d3s_hda: [u64; 64];            // owners hinted in this prefetch call: account entry + 1, at entry % 64
var d3s_hdg: [u64; 64];            //   and the call (d3s_hgen) that hinted it
var d3s_hgen: u64;                 // prefetch calls that sent hints

// 1 when this prefetch call sends hints (a new call for the owners' dedupe).
fn d3s_rva_begin() -> u64 {
    if d3s_rva != 1 || d3s_up != D3sUp.Up || d3s_inl == 1 || r3_isprod() == 0 {
        return 0;
    }
    d3s_hgen = wadd(d3s_hgen, 1);
    return 1;
}

// Held account entry e's path (once a call).
fn d3s_rva_acct(e: u64) -> u64 {
    if e == 0 {
        return 0;
    }
    let i = e & 63;
    if d3s_hda[i] == wadd(e, 1) && d3s_hdg[i] == d3s_hgen {
        return 0;
    }
    d3s_hda[i] = wadd(e, 1);
    d3s_hdg[i] = d3s_hgen;
    return r3_hint(r3_prod(D3sProd.Hint), 0, bufaddr(d3s_hz), v3t_ahk(e));
}

// Held slot entry s's path, and its owner's.
fn d3s_rva_slot(s: u64) -> u64 {
    let a = v3t_sacct(s);
    if a == 0 {
        return 0;
    }
    d3s_rva_acct(a);
    return r3_hint(r3_prod(D3sProd.Hint), 1, v3t_ahk(a), v3t_shs(s));
}

// The prefetch batch's keys j < m (store/v3_pf.tl; its run hashed them).
fn d3s_rva_batch(m: u64) -> u64 {
    let p = r3_prod(D3sProd.Hint);
    let j = 0;
    while j < m && j < V3P_CAP fuel V3P_CAP {
        let k = v3p_kind(j);
        if k == V3pKey.Acct {
            r3_hint(p, 0, bufaddr(d3s_hz), v3p_hkp(j));
        } else if k == V3pKey.Slot {
            r3_hint(p, 1, v3p_hkp(j), v3p_hsp(j));
        }
        j = j + 1;
    }
    return 0;
}

// --- streaming -------------------------------------------------------------------

// Account entry e at its visible state: r3_acct of its fields, or
// r3_delacct when it does not exist.
fn d3s_acct_e(e: u64) -> u64 {
    let p = r3_prod(D3sProd.Acct);
    let b = bufaddr(d3s_b);
    v3t_aget(e, b);
    let hk = v3t_ahk(e);
    if v3t_r(b, 112, 0) == 0 {
        return r3_delacct(p, hk);
    }
    return r3_acct(p, hk, v3t_r(b, 112, 8), mpt_sl(b, 112, 16, 32), mpt_sl(b, 112, 48, 32), mpt_sl(b, 112, 80, 32));
}

// A storage write into r3: routed by its regions with TL_D3_R3_SPLIT on.
@span(h, 32, s, 32, v, 32) fn d3s_r3slot(p: R3Prod, h: u64, s: u64, v: u64) -> u64 {
    if d3s_spl == 1 {
        return r3_slot_sp(p, h, s, v);
    }
    return r3_slot(p, h, s, v);
}

// Slot entry s at its visible value, when its account exists (an absent
// account's storage went with its r3_delacct).
fn d3s_slot_e(s: u64) -> u64 {
    let a = v3t_sacct(s);
    if v3t_aexists(a) == 0 && d3_xe_nm_own(v3t_aaddr(a)) == 0 {
        // (the channel's account is xe's: node/state_disk3_xe.tl TL_XE_D3P2_NM)
        return 0;
    }
    let p = r3_prod(D3sProd.Slot);
    let v = bufaddr(d3s_v);
    v3t_sget(s, v);
    return d3s_r3slot(p, v3t_ahk(a), v3t_shs(s), v);
}

// Account entry e rebuilt at its visible state (a wipe r3 applied was
// undone): gone, then made again with its storage.
fn d3s_rebuild(e: u64) -> u64 {
    d3s_n_rebuild = wadd(d3s_n_rebuild, 1);
    let p = r3_prod(D3sProd.Rebuild);
    let hk = v3t_ahk(e);
    r3_delacct(p, hk);
    if v3t_aexists(e) == 0 {
        return 0;
    }
    d3s_acct_e(e);
    if v3t_awipe(e) == 0 {
        // the store's slots by hashed key: the finalized ones and the kept
        // layers on the path (another fork's popped first), whose slots the
        // path's writes below stream again
        d3_kpop_to(d3_kprefix());
        // the stager's store at the committed head (node/state_disk3_stx.tl)
        d3x_sync();
        if d3n_is(v3t_aaddr(e)) == 1 {
            // the Nonce precompile's slots are its own database's (TL_D3_NDB)
            d3n_rebuild(p, hk);
        } else {
            let t = v2_slots_iter(v3t_aaddr(e));
            let k = bufaddr(d3s_k);
            let v = bufaddr(d3s_v);
            let hs = bufaddr(d3s_hs);
            let it = 0;
            while it < 4294967296 && v2_next(t, k, v) == 1 fuel 4294967296 {
                v2_next_hs(hs);
                d3s_r3slot(p, hk, hs, v);
                it = it + 1;
            }
            v2_slots_end(t);
        }
    }
    // and every slot of it the current path wrote, at its visible value
    let ep = v3t_stamp_new();
    let c = d3_top();
    let n = 0;
    while c < D3_OV && n < D3_OV fuel D3_OV {
        let u = v3t_ov_slist(c);
        let k2 = 0;
        while u != 0 && k2 < V3T_SVMAX fuel V3T_SVMAX {
            let s = v3t_sv_ent(u);
            if v3t_sacct(s) == e && v3t_stamp(v3t_own(D3Site.Stamp), 2, s, ep) == 1 {
                d3s_slot_e(s);
            }
            u = v3t_sv_next(u);
            k2 = k2 + 1;
        }
        c = v3t_par(c);
        n = n + 1;
    }
    return 0;
}

// 1 when account entry e has a wipe in slots d3s_p[k ..] (old 1) or
// d3s_c[k ..] (old 0).
fn d3s_wiped(e: u64, k: u64, old: u64) -> u64 {
    let n = d3s_nc;
    if old == 1 {
        n = d3s_np;
    }
    let i = k;
    while i < n && i < D3_OV fuel D3_OV {
        let x = d3s_c[i];
        if old == 1 {
            x = d3s_p[i];
        }
        if v3t_awipe_in(e, x) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Account entry e at the current position after a move whose paths share
// their first k slots.
fn d3s_acct_sync(e: u64, k: u64) -> u64 {
    if d3s_wiped(e, k, 1) == 1 {
        return d3s_rebuild(e);
    }
    if d3s_wiped(e, k, 0) == 1 && v3t_aexists(e) == 1 {
        // destroyed and made again on the new slots: its storage starts
        // empty there
        r3_delacct(r3_prod(D3sProd.Sync), v3t_ahk(e));
    }
    return d3s_acct_e(e);
}

// The accounts (then the slots) the slots d3s_p[k ..] and d3s_c[k ..]
// wrote, streamed at the current position, every key once.
fn d3s_stream(k: u64) -> u64 {
    let ep = v3t_stamp_new();
    let side = 0;
    while side < 2 fuel 2 {
        let n = d3s_np;
        if side == 1 {
            n = d3s_nc;
        }
        let i = k;
        while i < n && i < D3_OV fuel D3_OV {
            let x = d3s_p[i];
            if side == 1 {
                x = d3s_c[i];
            }
            let v = v3t_ov_alist(x);
            let j = 0;
            while v != 0 && j < V3T_AVMAX fuel V3T_AVMAX {
                let e = v3t_av_ent(v);
                if v3t_stamp(v3t_own(D3Site.Stamp), 1, e, ep) == 1 {
                    d3s_acct_sync(e, k);
                    d3s_n_skeys = wadd(d3s_n_skeys, 1);
                }
                v = v3t_av_next(v);
                j = j + 1;
            }
            i = i + 1;
        }
        side = side + 1;
    }
    let ep2 = v3t_stamp_new();
    side = 0;
    while side < 2 fuel 2 {
        let n2 = d3s_np;
        if side == 1 {
            n2 = d3s_nc;
        }
        let i2 = k;
        while i2 < n2 && i2 < D3_OV fuel D3_OV {
            let x2 = d3s_p[i2];
            if side == 1 {
                x2 = d3s_c[i2];
            }
            let u = v3t_ov_slist(x2);
            let j2 = 0;
            while u != 0 && j2 < V3T_SVMAX fuel V3T_SVMAX {
                let s = v3t_sv_ent(u);
                if v3t_stamp(v3t_own(D3Site.Stamp), 2, s, ep2) == 1 {
                    d3s_slot_e(s);
                    d3s_n_skeys = wadd(d3s_n_skeys, 1);
                }
                u = v3t_sv_next(u);
                j2 = j2 + 1;
            }
            i2 = i2 + 1;
        }
        side = side + 1;
    }
    return 0;
}

// r3's position moved to the current one (d3_top), streaming what differs.
fn d3s_sync() -> u64 {
    if d3s_up == D3sUp.Down {
        return 0;
    }
    let top = d3_top();
    if top == d3s_top {
        return 0;
    }
    // r3's rings have one producer: a forked copy of the node halts (93)
    d3_owner();
    d3s_n_sync = wadd(d3s_n_sync, 1);
    // the current path, oldest first: its length, then filled from the top
    let n = 0;
    let c = top;
    while c < D3_OV && n < D3_OV fuel D3_OV {
        n = n + 1;
        c = v3t_par(c);
    }
    let i = n;
    c = top;
    while c < D3_OV && i > 0 && i <= D3_OV fuel D3_OV {
        i = i - 1;
        d3s_c[i] = c;
        c = v3t_par(c);
    }
    d3s_nc = n;
    let k = 0;
    while k < d3s_np && k < n && k < D3_OV && d3s_p[k] == d3s_c[k] fuel D3_OV {
        k = k + 1;
    }
    d3s_stream(k);
    i = 0;
    while i < n && i < D3_OV fuel D3_OV {
        d3s_p[i] = d3s_c[i];
        i = i + 1;
    }
    d3s_np = n;
    d3s_top = top;
    // a live feed was on the old position (node/state_disk3_r3.tl D3sFeed)
    d3sf_void(D3SF_W_MOVED);
    return 0;
}

// 1 when a write in the open block streams on its own (r3 is at the current
// position); else r3 was synced, which streamed the write with the rest.
fn d3s_live() -> u64 {
    if d3s_up == D3sUp.Down {
        return 0;
    }
    if d3sf_adgen != 0 {
        // the take adopts what the feed sent (d3sf_load): nothing streams
        if d3s_top != d3_top() {
            d3sf_rbad = wadd(d3sf_rbad, 1);
        }
        return 0;
    }
    if d3s_top != d3_top() {
        d3s_sync();
        return 0;
    }
    d3s_n_live = wadd(d3s_n_live, 1);
    return 1;
}

// --- the record table's writes and moves, wrapped -----------------------------------

// The record table and r3's rings have one writer: the process that opened
// the store and started r3 (node/state_disk3.tl d3_owner, store/r3.tl
// r3_prod). With r3 up every wrapper below checks r3's handle first, one
// load (0 in every forked child: a MADV_WIPEONFORK page), so a forked
// process halts (93) before it changes the shared table, not only at
// begin_block, ovl_open and the commits: TL_PAR's per-block workers, forked
// with the block open, executed their share of it through bk_state_* and
// wrote the parent's open slot, then r3's rings.
fn d3s_own() -> u64 {
    if d3s_up == D3sUp.Up && r3_isprod() == 0 {
        return d3_die(93);
    }
    d3_wv = wadd(d3_wv, 1);
    return 0;
}

@span(bal, 32, ch, 32, cc, 32) fn d3s_aput(e: u64, exists: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    d3s_own();
    let rc = v3t_aput(v3t_own(D3Site.Aput), e, exists, nonce, bal, ch, cc);
    if d3s_live() == 1 {
        d3s_acct_e(e);
    }
    return rc;
}

@span(val, 32) fn d3s_sput(s: u64, val: u64) -> u64 {
    d3s_own();
    let rc = v3t_sput(v3t_own(D3Site.Sput), s, val);
    if d3s_live() == 1 {
        d3s_slot_e(s);
    }
    return rc;
}

@span(ch, 32) fn d3s_akill(e: u64, ch: u64) -> u64 {
    d3s_own();
    let rc = v3t_akill(v3t_own(D3Site.Akill), e, ch);
    if d3s_live() == 1 {
        d3s_acct_e(e);
    }
    return rc;
}

fn d3s_push(w: u64) -> u64 {
    if d3s_ncap >= D3S_CAP {
        return d3_die(95);
    }
    d3s_cap[d3s_ncap] = w;
    d3s_ncap = d3s_ncap + 1;
    return 0;
}

// Account entry e captured (to rebuild when slot x wiped it).
fn d3s_push_a(e: u64, x: u64) -> u64 {
    let w = e & D3S_E;
    if v3t_awipe_in(e, x) != 0 {
        w = w | D3S_RB;
    }
    return d3s_push(w);
}

// The captured entries streamed at the current position: accounts first.
fn d3s_flush_cap() -> u64 {
    let n = d3s_ncap;
    let ep = v3t_stamp_new();
    let i = 0;
    while i < n && i < D3S_CAP fuel D3S_CAP {
        let w = d3s_cap[i];
        if (w & D3S_SLOT) == 0 && v3t_stamp(v3t_own(D3Site.Stamp), 1, w & D3S_E, ep) == 1 {
            if (w & D3S_RB) != 0 {
                d3s_rebuild(w & D3S_E);
            } else {
                d3s_acct_e(w & D3S_E);
            }
        }
        i = i + 1;
    }
    let ep2 = v3t_stamp_new();
    i = 0;
    while i < n && i < D3S_CAP fuel D3S_CAP {
        let w2 = d3s_cap[i];
        if (w2 & D3S_SLOT) != 0 && v3t_stamp(v3t_own(D3Site.Stamp), 2, w2 & D3S_E, ep2) == 1 {
            d3s_slot_e(w2 & D3S_E);
        }
        i = i + 1;
    }
    d3s_ncap = 0;
    return 0;
}

// state_revert's v3t_revert: the journal's records from cp name the keys
// the undone writes touched; each is streamed at its restored value.
fn d3s_revert(cp: u64) -> u64 {
    d3s_own();
    let ow = v3t_own(D3Site.Revert);
    if d3s_up == D3sUp.Down || cp > v3t_jn {
        return v3t_revert(ow, cp);
    }
    d3s_sync();
    let o = v3t_open_slot();
    d3s_ncap = 0;
    let i = cp;
    let n = v3t_jn;
    while i < n && i < V3T_JMAX fuel V3T_JMAX {
        let jr = v3t_j(i);
        let kind = v3t_r(jr, V3T_JE, 0);
        let v = v3t_r(jr, V3T_JE, 8);
        if kind == 1 || kind == 3 {
            d3s_push_a(v3t_av_ent(v), o);
        } else if kind == 2 || kind == 4 {
            d3s_push((v3t_sv_ent(v) & D3S_E) | D3S_SLOT);
        }
        i = i + 1;
    }
    let rc = v3t_revert(ow, cp);
    d3s_flush_cap();
    return rc;
}

// The open slot's list of writes captured (before it is freed).
fn d3s_cap_slot(x: u64) -> u64 {
    let v = v3t_ov_alist(x);
    let j = 0;
    while v != 0 && j < V3T_AVMAX fuel V3T_AVMAX {
        d3s_push_a(v3t_av_ent(v), x);
        v = v3t_av_next(v);
        j = j + 1;
    }
    let u = v3t_ov_slist(x);
    let j2 = 0;
    while u != 0 && j2 < V3T_SVMAX fuel V3T_SVMAX {
        d3s_push((v3t_sv_ent(u) & D3S_E) | D3S_SLOT);
        u = v3t_sv_next(u);
        j2 = j2 + 1;
    }
    return 0;
}

// bk_state_abort's v3t_abort: the open block's keys back to the tip's
// values.
fn d3s_abort() -> u64 {
    d3s_own();
    let ow = v3t_own(D3Site.Abort);
    let o = v3t_open_slot();
    if d3s_up == D3sUp.Down || o >= D3_OV {
        return v3t_abort(ow);
    }
    d3s_sync();
    d3s_ncap = 0;
    d3s_cap_slot(o);
    let rc = v3t_abort(ow);
    if d3s_np > 0 && d3s_p[d3s_np - 1] == o {
        d3s_np = d3s_np - 1;
    }
    d3s_top = V3T_NONE;
    if d3s_np > 0 {
        d3s_top = d3s_p[d3s_np - 1];
    }
    d3s_flush_cap();
    return rc;
}

// ovl_drop's v3t_drop: a position under x moves to x's parent first (as
// v3t_drop would), so r3 follows while x's slots still list their writes.
fn d3s_drop(x: u64) -> u64 {
    d3s_own();
    let ow = v3t_own(D3Site.Drop);
    if d3s_up == D3sUp.Up && x < D3_OV && v3t_state(x) == 2 && v3t_open_slot() == V3T_NONE {
        let t = v3t_tip_slot();
        if t < D3_OV && v3t_under(t, x) == 1 {
            v3t_position(v3t_par(x));
        }
        d3s_sync();
    }
    return v3t_drop(ow, x);
}

// d3_commit1's v3t_commit1 (the table positioned at x): r3's bottom slot
// becomes the head (nothing changes for r3); another fork's position is
// synced to x first.
fn d3s_commit1(h: FinHot, x: u64) -> u64 {
    let t0 = r3s_now();
    let rc = d3s_commit10(x);
    d3_lt(3, t0);
    return rc;
}

fn d3s_commit10(x: u64) -> u64 {
    d3s_own();
    let ow = v3t_own(D3Site.Commit);
    if d3s_up == D3sUp.Down {
        return v3t_commit1(ow, x);
    }
    if d3s_np == 0 || d3s_p[0] != x {
        d3s_sync();
    }
    let rc = v3t_commit1(ow, x);
    if rc == 0 && d3s_np > 0 && d3s_p[0] == x {
        if d3s_np == 1 {
            d3sf_committed(x);
        }
        let n = d3s_np;
        let i = 1;
        while i < n && i < D3_OV fuel D3_OV {
            d3s_p[i - 1] = d3s_p[i];
            i = i + 1;
        }
        d3s_np = n - 1;
        if d3s_np == 0 {
            d3s_top = V3T_NONE;
        }
    }
    d3s_fins = wadd(d3s_fins, 1);
    return rc;
}

// --- the build worker's feed (D3sFeed, docs/engine/disk3_states.md machine 38) ---
//
// The persistent build worker (W, node/state_disk3_fx.tl) publishes its
// block's write set in chunks while it executes: whole records (ovl_load's
// kinds, and 5, 6, 7 with their hashed keys), cut at transaction
// boundaries, and after them D3B_WEND, the bytes published (W its only
// writer, forward only within a job). This process, r3's only producer
// (d3s_own), forwards them into r3 as they appear (d3sf_feed, at its wait
// points), so at the take r3 has hashed all but the tail; the take's load
// (d3sf_load) gives the table the same records in the same order and r3
// nothing again. While a feed is live r3 holds its base slot's state plus
// what was fed, so it lives only while r3 is at the base: d3s_top and
// d3_top the base, no close and no restart since the arm. Anything that
// would move r3 ends it first (d3sf_moved: a move of the table's position,
// d3s_sync; a close, d3s_post; a void the build worker's glue reports,
// d3sf_void), which sends the fed keys again at their visible values
// (d3s_flush_cap's capture, as a revert's); a restart forgets it (r3 starts
// again from the table). The token waits in d3sf_tok between L's steps.
session D3sFeed {
    -> SfArmed by d3sf_arm;
    SfArmed -> SfFeeding by d3sf_start;
    SfFeeding: d3sf_fwd;
    SfFeeding -> by d3sf_park;
    -> SfFeeding by d3sf_unpark;
    SfFeeding -> by d3sf_adopt;
    SfFeeding -> by d3sf_undo;
    SfFeeding -> by d3sf_forget;
    parks d3sf_tok;
}

const D3SF_H0 = 0xCBF29CE484222325;
// why a feed ended (d3sf_n's index)
const D3SF_W_MOVED = 6;           // the table's position moved (d3s_sync)
const D3SF_W_CLOSE = 7;           // a close (d3s_post)
const D3SF_W_VOID = 8;            // the glue's void (taint, kill, a cut below the base, refused, abandoned)
const D3SF_W_TAKE = 9;            // the take found r3 off the base, another job, or a bad record
const D3SF_W_BAD = 10;            // a forward past the area or inside a record
const D3SF_W_MISM = 11;           // the load replayed other bytes than were fed
const D3SF_W_LOST = 12;           // r3 restarted (forgotten, nothing sent)

var d3sf_tok: [u64; 1];
var d3sf_k: [u8; 16] = "TL_D3SF=";
var d3sf_on: u64;                 // TL_D3SF (0: d3sf_feed arms nothing)
var d3sf_can: u64;                // the tests' canary (TL_D3SF_CAN, src-tl/tests/d3_canary.tl d3t_sf_can; 0 in a node): 1 a fed value off by a bit, which the load finds; 2 the same, its check skipped; 3 an undo that sends nothing again; 4 a close that undoes after r3_close
var d3sf_ws: u64;                 // the job's write-set area (W's)
var d3sf_cap: u64;                // its bytes
var d3sf_gen: u64;                // the job's generation (the token's value)
var d3sf_base: u64;               // the slot it builds on (V3T_NONE: the head)
var d3sf_rs: u64;                 // r3's restarts at the arm
var d3sf_bn: R3Close;             // r3's next close at the arm
var d3sf_fed: u64;                // bytes forwarded
var d3sf_h: u64;                  // their running hash
var d3sf_adgen: u64;              // the job ovl_load is adopting (0: none): writes stream nothing
var d3sf_rh: u64;                 // the bytes it replayed: their hash, their end
var d3sf_rn: u64;
var d3sf_rbad: u64;               // writes while adopting with r3 off the open slot
var d3sf_cn: u64;                 // slot records fed since the arm (the canary's)
var d3sf_hk: [u8; 32];
var d3sf_hs: [u8; 32];
var d3sf_cv: [u8; 32];
// counters: 0 arms, 1 forwards, 2 records, 3 bytes, 4 adopted, 5 keys sent
// again, 6..12 ends by why (D3SF_W_*), 13 forward ns, 14 arms refused (r3
// not at the base)
var d3sf_n: [u64; 16];

fn d3sf_cnt(i: u64, v: u64) -> u64 {
    if i < 16 {
        d3sf_n[i] = wadd(d3sf_n[i], v);
    }
    return 0;
}

@total fn d3sf_stat(i: u64) -> u64 {
    if i >= 16 {
        return 0;
    }
    return d3sf_n[i];
}

// 1 when r3 is still where the live feed armed: its base, nothing closed or
// restarted since.
fn d3sf_ok() -> u64 {
    if d3s_up != D3sUp.Up || d3s_top != d3sf_base || d3s_bn != d3sf_bn || d3s_stat(6) != d3sf_rs {
        return 0;
    }
    return 1;
}

fn d3sf_arm(ws: u64, cap: u64, base: u64, gen: u64) -> SfArmed {
    if gen == 0 || ws == 0 || cap == 0 || d3sf_on != 1 || d3s_up != D3sUp.Up {
        return 0;
    }
    // r3 at the base, no block open (a base is sealed only after its
    // root's close, so records from here are past it: r3's rings keep
    // their order)
    if d3s_top != base || d3_top() != base || v3t_open_slot() != V3T_NONE {
        d3sf_cnt(14, 1);
        return 0;
    }
    d3sf_ws = ws;
    d3sf_cap = cap;
    d3sf_base = base;
    d3sf_gen = gen;
    d3sf_rs = d3s_stat(6);
    d3sf_bn = d3s_bn;
    d3sf_fed = 0;
    d3sf_h = D3SF_H0;
    d3sf_cn = 0;
    d3sf_cnt(0, 1);
    return gen;
}

fn d3sf_start(a: SfArmed) -> SfFeeding {
    return a;
}

fn d3sf_park(f: SfFeeding) -> u64 {
    d3sf_tok[0] = f;
    return 0;
}

fn d3sf_unpark() -> SfFeeding {
    let t = d3sf_tok[0];
    d3sf_tok[0] = 0;
    return t;
}

// A record's bytes at w (left of them in the area): 0 when it is not one
// (an unknown kind, or past left).
@span(q, n) fn d3sf_rsz(q: u64, n: u64, w: u64, left: u64) -> u64 {
    if left < 8 {
        return 0;
    }
    let kind = pf_r64(q, n, w);
    let sz = 0;
    if kind == 1 {
        sz = 144;
    } else if kind == 2 {
        sz = 96;
    } else if kind == 4 {
        sz = 32;
    } else if kind == 5 {
        sz = 176;
    } else if kind == 6 {
        sz = 160;
    } else if kind == 7 {
        sz = 64;
    } else if kind == 3 && left >= 48 {
        let len = pf_r64(q, n, wadd(w, 40));
        if len > D3_CODE_CAP {
            return 0;
        }
        sz = wadd(48, wmul(wadd(len, 7) / 8, 8));
    }
    if sz > left {
        return 0;
    }
    return sz;
}

// h with the sz bytes at w mixed in (sz a multiple of 8: every record's is).
@span(q, n) fn d3sf_mix(h: u64, q: u64, n: u64, w: u64, sz: u64) -> u64 {
    let x = h;
    if n < 8 {
        return x;
    }
    let lim = n - 8;
    let i = 0;
    while i < sz && i < 8388608 fuel 1048576 {
        let o = wadd(w, i);
        if o > lim {
            break;
        }
        x = wmul(x ^ pf_r64(q, n, o), 0x9E3779B97F4A7C15);
        x = x ^ (x >> 31);
        i = i + 8;
    }
    return x;
}

// ovl_load's replay of the bytes [w0, w) while it adopts (its check that
// they are the bytes fed).
@span(q, n) fn d3sf_replayed(q: u64, n: u64, w0: u64, w: u64) -> u64 {
    if w < w0 {
        return 0;
    }
    d3sf_rh = d3sf_mix(d3sf_rh, q, n, w0, w - w0);
    d3sf_rn = w;
    return 0;
}

// The record at w into r3 (its hashed keys taken from it, or made here for
// ovl_dump's kinds 1, 2 and 4): 1 when the canary sent a value off by a bit.
@span(q, n) fn d3sf_send(q: u64, n: u64, w: u64, kind: u64) -> u64 {
    let p = r3_prod(D3sProd.Feed);
    let hk = bufaddr(d3sf_hk);
    let hs = bufaddr(d3sf_hs);
    if kind == 4 || kind == 7 || kind == 1 || kind == 5 {
        if kind == 7 {
            v3t_cp32(hk, 32, 0, mpt_sl(q, n, wadd(w, 32), 32), 32, 0);
        } else if kind == 5 {
            v3t_cp32(hk, 32, 0, mpt_sl(q, n, wadd(w, 144), 32), 32, 0);
        } else {
            st_keccak256(mpt_sl(q, n, wadd(w, 8), 20), 20, hk);
        }
        if kind == 4 || kind == 7 || pf_r64(q, n, wadd(w, 40)) == 0 {
            r3_delacct(p, hk);
            return 0;
        }
        r3_acct(p, hk, pf_r64(q, n, wadd(w, 32)), mpt_sl(q, n, wadd(w, 48), 32), mpt_sl(q, n, wadd(w, 80), 32), mpt_sl(q, n, wadd(w, 112), 32));
        return 0;
    }
    if kind == 2 || kind == 6 {
        if kind == 6 {
            v3t_cp32(hk, 32, 0, mpt_sl(q, n, wadd(w, 96), 32), 32, 0);
            v3t_cp32(hs, 32, 0, mpt_sl(q, n, wadd(w, 128), 32), 32, 0);
        } else {
            st_keccak256(mpt_sl(q, n, wadd(w, 8), 20), 20, hk);
            st_keccak256(mpt_sl(q, n, wadd(w, 32), 32), 32, hs);
        }
        let val = mpt_sl(q, n, wadd(w, 64), 32);
        d3sf_cn = wadd(d3sf_cn, 1);
        if d3sf_can != 0 && d3sf_can != 3 && d3sf_cn == 1 {
            // the canary: a fed value off by a bit, its bytes unchanged
            let cv = bufaddr(d3sf_cv);
            v3t_cp32(cv, 32, 0, val, 32, 0);
            pf_w8(cv, 32, 31, pf_r8(cv, 32, 31) ^ 1);
            d3s_r3slot(p, hk, hs, cv);
            return 1;
        }
        d3s_r3slot(p, hk, hs, val);
    }
    return 0;
}

// The area's records [d3sf_fed, end) forwarded into r3: 0, or 1 when end is
// past the area or inside a record.
fn d3sf_fwd(f: SfFeeding, end: u64) -> u64 {
    if end < d3sf_fed || end > d3sf_cap {
        return 1;
    }
    let t0 = r3s_now();
    let n = d3sf_cap;
    let q = d3_raw(d3sf_ws, n);
    let w = d3sf_fed;
    let h = d3sf_h;
    let k = 0;
    while w < end && k < 4294967296 fuel 4294967296 {
        let sz = d3sf_rsz(q, n, w, end - w);
        if sz == 0 {
            d3sf_fed = w;
            d3sf_h = h;
            return 1;
        }
        if d3sf_send(q, n, w, pf_r64(q, n, w)) == 1 && d3sf_can == 1 {
            // what was sent is not what the bytes say: the hash says so too
            h = h ^ 1;
        }
        h = d3sf_mix(h, q, n, w, sz);
        d3sf_cnt(2, 1);
        w = wadd(w, sz);
        k = k + 1;
    }
    d3sf_cnt(3, wsub(w, d3sf_fed));
    d3sf_fed = w;
    d3sf_h = h;
    d3sf_cnt(1, 1);
    d3sf_cnt(13, wsub(r3s_now(), t0));
    return 0;
}

// The keys of the records fed sent again at their visible values (the
// accounts a record destroyed rebuilt first, so their storage is the
// store's again), through d3s_flush_cap.
fn d3sf_resend() -> u64 {
    if d3s_up != D3sUp.Up {
        return 0;
    }
    if d3s_ncap != 0 {
        d3s_flush_cap();
    }
    let n = d3sf_cap;
    let q = d3_raw(d3sf_ws, n);
    let pass = 0;
    while pass < 2 fuel 2 {
        let w = 0;
        let k = 0;
        while w < d3sf_fed && w < n && k < 4294967296 fuel 4294967296 {
            let sz = d3sf_rsz(q, n, w, d3sf_fed - w);
            if sz == 0 {
                break;
            }
            let kind = pf_r64(q, n, w);
            let x = 0;
            if kind == 4 || kind == 7 || ((kind == 1 || kind == 5) && pf_r64(q, n, wadd(w, 40)) == 0) {
                if pass == 0 {
                    x = (d3_acct(mpt_sl(q, n, wadd(w, 8), 20)) & D3S_E) | D3S_RB;
                }
            } else if pass == 1 && (kind == 1 || kind == 5) {
                x = d3_acct(mpt_sl(q, n, wadd(w, 8), 20)) & D3S_E;
            } else if pass == 1 && (kind == 2 || kind == 6) {
                x = (d3_slot(mpt_sl(q, n, wadd(w, 8), 20), mpt_sl(q, n, wadd(w, 32), 32)) & D3S_E) | D3S_SLOT;
            }
            if x != 0 {
                if d3s_ncap >= D3S_CAP {
                    d3s_flush_cap();
                }
                d3s_push(x);
                d3sf_cnt(5, 1);
            }
            w = wadd(w, sz);
            k = k + 1;
        }
        // a destroyed account rebuilt before the writes that follow it
        d3s_flush_cap();
        pass = pass + 1;
    }
    return 0;
}

fn d3sf_clear() -> u64 {
    d3sf_ws = 0;
    d3sf_cap = 0;
    d3sf_gen = 0;
    d3sf_fed = 0;
    return 0;
}

// A feed ended: what it fed sent again at the current position.
fn d3sf_undo(f: SfFeeding, why: u64) -> u64 {
    d3sf_cnt(why, 1);
    if d3sf_can != 3 {
        d3sf_resend();
    }
    return d3sf_clear();
}

// A feed r3 forgot (a restart: the new workers start from the table).
fn d3sf_forget(f: SfFeeding) -> u64 {
    d3sf_cnt(D3SF_W_LOST, 1);
    return d3sf_clear();
}

fn d3sf_adopt(f: SfFeeding) -> u64 {
    d3sf_cnt(4, 1);
    return d3sf_clear();
}

// L's wait points (the build worker's glue, between its own steps): job gen's
// records published up to end (D3B_WEND, read before them) in the area ws
// (cap bytes), the job building on slot base, forwarded into r3. The bytes
// fed so far (0: none, r3 not at the base yet, or the feed off).
fn d3sf_feed(ws: u64, cap: u64, end: u64, base: u64, gen: u64) -> u64 {
    let f = d3sf_unpark();
    if f == 0 {
        return d3sf_begin(ws, cap, end, base, gen);
    }
    if gen != d3sf_gen || ws != d3sf_ws || cap != d3sf_cap {
        return d3sf_undo(f, D3SF_W_VOID);
    }
    if d3sf_ok() == 0 {
        return d3sf_undo(f, D3SF_W_MOVED);
    }
    if d3sf_fwd(f, end) != 0 {
        return d3sf_undo(f, D3SF_W_BAD);
    }
    d3sf_park(f);
    return d3sf_fed;
}

// d3sf_feed with the job's base named by its block's digest (32 bytes at
// d32): the sealed slot that holds it, or the head once it is committed. A
// job posted while its base is still open or unsealed (the network's early
// fork: L posts N + 1 while it verifies N) arms once N is sealed there and r3
// stands on it; until then nothing is fed.
@span(d32, 32) fn d3sf_feed_d(ws: u64, cap: u64, end: u64, d32: u64, gen: u64) -> u64 {
    if d3sf_tok[0] != 0 {
        return d3sf_feed(ws, cap, end, d3sf_base, gen);
    }
    let base = d3_find(d32);
    if base == D3_NONE {
        if v3t_eq32(bufaddr(d3_head), 32, 0, d32, 32, 0) == 0 {
            d3sf_cnt(14, 1);
            return 0;
        }
        base = V3T_NONE;
    }
    return d3sf_feed(ws, cap, end, base, gen);
}

fn d3sf_begin(ws: u64, cap: u64, end: u64, base: u64, gen: u64) -> u64 {
    let a = d3sf_arm(ws, cap, base, gen);
    if a == 0 {
        return 0;
    }
    let f = d3sf_start(a);
    if f == 0 {
        return 0;
    }
    if d3sf_fwd(f, end) != 0 {
        return d3sf_undo(f, D3SF_W_BAD);
    }
    d3sf_park(f);
    return d3sf_fed;
}

// The live feed ended by why (the glue's void, or this file's moves):
// what it fed sent again.
fn d3sf_void(why: u64) -> u64 {
    if d3sf_adgen != 0 {
        return 0;
    }
    let f = d3sf_unpark();
    if f == 0 {
        return 0;
    }
    return d3sf_undo(f, why);
}

// r3 restarted (d3s_stop, d3s_xrestart): the live feed forgotten.
fn d3sf_lost() -> u64 {
    let f = d3sf_unpark();
    if f == 0 {
        return 0;
    }
    return d3sf_forget(f);
}

// d3s_commit10 made slot x the head: a feed on x is on the head now.
fn d3sf_committed(x: u64) -> u64 {
    if d3sf_tok[0] != 0 && d3sf_base == x {
        d3sf_base = V3T_NONE;
    }
    return 0;
}

// The take: write set gen (n bytes at p) loaded into the open block (opened on
// the feed's base, nothing written in it yet). With the feed live there, its
// tail forwarded, the load adopts what r3 was fed: the table's writes stream
// nothing, and r3's position is the open slot. Else the plain load (a live
// feed ended first). ovl_load's result.
fn d3sf_load(p: u64, n: u64, gen: u64) -> u64 {
    let f = d3sf_unpark();
    if f == 0 {
        return ovl_load(p, n);
    }
    let o = v3t_open_slot();
    if gen != d3sf_gen || p != d3sf_ws || n > d3sf_cap || d3sf_ok() == 0 || o >= D3_OV || v3t_par(o) != d3sf_base || v3t_ov_alist(o) != 0 || v3t_ov_slist(o) != 0 || d3s_np >= D3_OV {
        d3sf_undo(f, D3SF_W_TAKE);
        return ovl_load(p, n);
    }
    if d3sf_fwd(f, n) != 0 {
        d3sf_undo(f, D3SF_W_BAD);
        return ovl_load(p, n);
    }
    // r3 at the open slot (d3s_sync's bookkeeping, nothing streamed)
    let np = d3s_np;
    if np >= D3_OV {
        d3sf_undo(f, D3SF_W_TAKE);
        return ovl_load(p, n);
    }
    d3s_p[np] = o;
    d3s_np = np + 1;
    d3s_top = o;
    d3sf_rh = D3SF_H0;
    d3sf_rn = 0;
    d3sf_rbad = 0;
    d3sf_adgen = gen;
    let rc = ovl_load(p, n);
    d3sf_adgen = 0;
    if rc == IfRes.Ok && d3sf_rn == n && n == d3sf_fed && d3sf_rbad == 0 && (d3sf_rh == d3sf_h || d3sf_can == 2) {
        d3sf_adopt(f);
        return rc;
    }
    // not the records fed: the fed keys and the slot's sent again
    d3sf_undo(f, D3SF_W_MISM);
    if d3s_up == D3sUp.Up && v3t_open_slot() == o {
        d3s_ncap = 0;
        d3s_cap_slot(o);
        d3s_flush_cap();
    }
    return rc;
}

// The first record boundary at or past t in the n bytes at p (n when none):
// tests cut a write set into slices with it.
fn d3sf_cut(p: u64, n: u64, t: u64) -> u64 {
    let q = d3_raw(p, n);
    let w = 0;
    let k = 0;
    while w < t && w < n && k < 4294967296 fuel 4294967296 {
        let sz = d3sf_rsz(q, n, w, n - w);
        if sz == 0 {
            return n;
        }
        w = wadd(w, sz);
        k = k + 1;
    }
    return w;
}

// --- roots ----------------------------------------------------------------------------

// 1 when a worker's resident tries passed TL_D3_R3_MIB: its pool footprint
// in units of 128 bytes (r3_wstat 23, store/r3.tl r3_foot: what its pages
// hold, free lists and the prefaulted step included), as of its last close.
// At 75 GiB, 150k offered, a worker's footprint (1,280 MiB) matched its
// private dirty memory (1,324 MiB); the rest of its RSS (884 MiB) was pages
// shared with the stager and its siblings, counted once. TL_D3_R3_XU
// (tests) counts live units (r3_wstat 7) instead.
fn d3s_over() -> u64 {
    if d3s_mib == 0 && d3s_xu == 0 {
        return 0;
    }
    let lim = wmul(d3s_mib, 8192);
    let k = 23;
    if d3s_xu != 0 {
        lim = d3s_xu;
        k = 7;
    }
    let w = 0;
    while w < d3s_nw && w < 16 fuel 16 {
        if r3_wstat(w, k) > lim {
            return 1;
        }
        w = w + 1;
    }
    return 0;
}

// A trigger of TL_D3_R3_PROV=4 or 6 fired after the close of block num (why
// 1 the reveals, 2 a footprint): 4 moves the provider in place; 6 marks a
// restart due instead, which the next restart point takes as it takes a
// pool past its budget (d3s_pv_rs), so the workers that held mode 3's
// inserted leaves stop and the new ones fork at 0 with an empty pool.
fn d3s_pv_due(num: BlockNum, why: u64) -> u64 {
    if d3s_pauto == D3sPauto.RateRs {
        d3s_pauto = D3sPauto.Due;
        return 0;
    }
    return d3s_pv_move(num, why, 1);
}
unitless d3s_pv_due.why "which trigger fired (1 reveals, 2 a footprint), passed on";

// 1 when r3 should restart at a restart point: some worker past its budget
// (d3s_over), or TL_D3_R3_PROV=6's move due (d3s_pv_due).
fn d3s_pv_rs() -> u64 {
    if d3s_pauto == D3sPauto.Due {
        return 1;
    }
    return d3s_over();
}

// TL_D3_R3_PROV=4 and 5 (above): the window and r3's start counted afresh
// (at the open and at every restart: new workers count from 0).
fn d3s_pv_reset() -> u64 {
    d3s_pv_up = 0;
    d3s_pv_nc = 0;
    d3s_pv_rv = 0;
    d3s_pv_last = 0;
    return 0;
}

// The provider moved from 3 to 0 (TL_D3_R3_PROV=4 or 5 not moved yet; why 1
// the reveals, 2 a footprint, 3 a restart), at block num: with rec 1 every
// worker takes it at this point of its stream (r3_pmode, right after a
// close), and this process's own mode is 0 for the workers it forks from
// here on (d3s_regp) and the ones the stager forks (d3x_r3_request).
fn d3s_pv_move(num: BlockNum, why: u64, rec: u64) -> u64 {
    if d3s_pauto == D3sPauto.Off || d3s_pauto == D3sPauto.Moved {
        return 0;
    }
    d3s_pauto = D3sPauto.Moved;
    if rec == 1 {
        r3_pmode(r3_prod(D3sProd.Pmode), 0);
    }
    r3p_mode(0);
    d3_say(bufaddr(d3s_m_pv), 48);
    put_num(num);
    if why == 1 {
        d3_say(bufaddr(d3s_m_pv1), 16);
    } else if why == 2 {
        d3_say(bufaddr(d3s_m_pv2), 16);
    } else {
        d3_say(bufaddr(d3s_m_pv3), 16);
    }
    return flush();
}
unitless d3s_pv_move.why "which trigger moved it (1 reveals, 2 a footprint, 3 a restart), printed";
unitless d3s_pv_move.rec "a switch (1: the workers told by a record), not a quantity";

// 1 when some worker's footprint is d3s_pvfp percent of its budget or more
// (as d3s_over reads them: TL_D3_R3_XU's live units in tests).
fn d3s_pv_foot() -> u64 {
    if d3s_pvfp == 0 || (d3s_mib == 0 && d3s_xu == 0) {
        return 0;
    }
    let lim = wmul(d3s_mib, 8192);
    let k = 23;
    if d3s_xu != 0 {
        lim = d3s_xu;
        k = 7;
    }
    let at = wmul(lim / 100, d3s_pvfp);
    if lim < 100 {
        at = wmul(lim, d3s_pvfp) / 100;
    }
    let w = 0;
    while w < d3s_nw && w < 16 fuel 16 {
        if r3_wstat(w, k) >= at {
            return 1;
        }
        w = w + 1;
    }
    return 0;
}

// After r3's close of block num (d3s_post, node/state_disk3_xe.tl
// d3_xe_close): under TL_D3_R3_PROV=4 not moved yet, the footprint and the
// reveals' window read, and the provider moved in place when either says
// so. The workers' counters are as of their last close.
fn d3s_pv_close(num: BlockNum) -> u64 {
    d3s_pv_num = num;
    if (d3s_pauto != D3sPauto.Rate && d3s_pauto != D3sPauto.RateRs) || d3s_up != D3sUp.Up {
        return 0;
    }
    if d3s_pv_foot() == 1 {
        return d3s_pv_due(num, 2);
    }
    let r = d3s_nw;
    if d3s_inl == 1 {
        r = 1;
    }
    let sum = 0;
    let w = 0;
    while w < r && w < 16 fuel 16 {
        sum = wadd(sum, r3_wstat(w, 6));
        w = w + 1;
    }
    let d = sum;
    if sum >= d3s_pv_last {
        d = sum - d3s_pv_last;
    }
    d3s_pv_last = sum;
    d3s_pv_up = wadd(d3s_pv_up, 1);
    if d3s_pvn == 0 || d3s_pv_up <= d3s_pvsk || r3_warm_done() == 0 {
        // not counted: r3 just started, or its warm-up (whose reveals are
        // its own) still runs
        d3s_pv_nc = 0;
        d3s_pv_rv = 0;
        return 0;
    }
    d3s_pv_nc = wadd(d3s_pv_nc, 1);
    d3s_pv_rv = wadd(d3s_pv_rv, d);
    if d3s_pv_nc < d3s_pvn {
        return 0;
    }
    if d3s_pv_rv >= wmul(d3s_pvrv, d3s_pvn) {
        return d3s_pv_due(num, 1);
    }
    d3s_pv_nc = 0;
    d3s_pv_rv = 0;
    return 0;
}

// 1 when no published entry the stager has not taken is an xe block: xe's
// seam restarts r3 itself between blocks (node/state_disk3_xe.tl d3e_xrs),
// where it knows which of its pending blocks r3 holds above the head.
fn d3s_xe_free() -> u64 {
    let q0 = d3x_cr(D3X_TAKEN);
    let h = bufaddr(d3s_xh);
    let n = 0;
    while n < 1024 && wadd(q0, n) < d3x_nput() fuel 1024 {
        d3x_get_at(d3x_er(wadd(q0, n), 0), h, 128, 0, 128);
        if (pf_r64(h, 128, 48) & D3X_FXE) != 0 {
            return 0;
        }
        n = n + 1;
    }
    return 1;
}

// The published entries [a, b) streamed into r3 as its records: account
// deletes and puts, slots by hashed key (codes are not r3's); an xe
// block's from xe's ring (node/state_disk3_xe.tl d3e_xcatch).
fn d3s_xcatch(a: u64, b: u64) -> u64 {
    let p = r3_prod(D3sProd.Xcatch);
    let h = bufaddr(d3s_xh);
    let o = bufaddr(d3s_xo);
    let m = 0;
    let bad = 0;
    let k = 0;
    while k < 1024 && wadd(a, k) < b fuel 1024 {
        let q = wadd(a, k);
        let pos = d3x_er(q, 0);
        d3x_get_at(pos, h, 128, 0, 128);
        let nops = pf_r64(h, 128, 16);
        let at = wadd(pos, 128);
        let i = 0;
        while i < nops && i < 4294967296 fuel 4294967296 {
            d3x_get_at(at, o, 192, 0, 16);
            let kind = pf_r64(o, 192, 0);
            let n = pf_r64(o, 192, 8);
            if n < 16 || n > 192 {
                bad = 1;
                break;
            }
            d3x_get_at(wadd(at, 16), o, 192, 16, n - 16);
            // the test builds' canary: no record (tests/d3_canary.tl)
            kind = d3t_s_kind(kind);
            if kind == D3xOp.Del {
                r3_delacct(p, mpt_sl(o, 192, 40, 32));
                m = wadd(m, 1);
            } else if kind == D3xOp.Put {
                r3_acct(p, mpt_sl(o, 192, 40, 32), pf_r64(o, 192, 72), mpt_sl(o, 192, 80, 32), mpt_sl(o, 192, 112, 32), mpt_sl(o, 192, 144, 32));
                m = wadd(m, 1);
            } else if kind == D3xOp.Slot {
                d3s_r3slot(p, mpt_sl(o, 192, 40, 32), mpt_sl(o, 192, 104, 32), mpt_sl(o, 192, 136, 32));
                m = wadd(m, 1);
            }
            at = wadd(at, n);
            i = i + 1;
        }
        if bad == 0 && (pf_r64(h, 128, 48) & D3X_FXE) != 0 && d3t_s_noxe() == 0 {
            let c = d3e_xcatch(p, pf_r64(h, 128, 96), pf_r64(h, 128, 104));
            if c == 18446744073709551615 {
                bad = 1;
            } else {
                m = wadd(m, c);
            }
        }
        if bad == 1 {
            break;
        }
        k = k + 1;
    }
    if bad == 1 {
        return d3s_fail(D3S_E_XOP);
    }
    d3s_n_xcatch = wadd(d3s_n_xcatch, m);
    return m;
}

// The catch-up's canaries live in the test builds only
// (tests/d3_canary.tl d3t_s_*, d3t_x_ro).
// a restart under the stager that failed (the error line's number; exit 74):
// a catch-up entry's op of a size no op has (or an xe block's range wider
// than xe's ring), r3_rings_reset refused, no ack from the stager, xe's
// pending blocks below r3's position not on a path to the head
const D3S_E_XOP = 120;
const D3S_E_XRESET = 121;
const D3S_E_XACK = 122;
const D3S_E_XPATH = 123;
const D3S_E_XVIEW = 124;           // TL_D3X_SETTLE=stream: the validator's view is not the store the workers forked over

// r3 restarted under the stager between blocks: the workers stopped, the
// rings reset, the stager forks the new ones over its store (every layer
// merged into its pages, so they read the pages alone at entry P; with
// TL_D3X_SETTLE=stream over the pages as they are, and the finalized
// layers above them stream in first), and the published entries from P
// stream in, then xe's pending blocks below r3's position
// (node/state_disk3_xe.tl d3e_xpath); the kept slots and the path stream
// at the next sync, as after any restart.
fn d3s_xrestart() -> u64 {
    d3sf_lost();
    r3_stop(r3_prod(D3sProd.Stop));
    // TL_D3_R3_PROV=4 or 5 still at 3: the new workers fork at 0 (the
    // stager's, d3x_r3_request; no record: the old ones stopped)
    d3s_pv_move(d3s_pv_num, 3, 0);
    d3s_pv_reset();
    // the first step that failed (one exit for them all)
    let e = 0;
    if r3_rings_reset(d3s_nw, d3s_flush) != 0 {
        e = D3S_E_XRESET;
    }
    let pq = D3X_NONE;
    if e == 0 {
        // the slots the validator reserved at open: the stager releases them
        let w = 0;
        while w < 16 fuel 16 {
            if v3p_slot[w] != 0 {
                r3_shw(1024 * w + R3_C_SLOT, v3p_slot[w]);
                v3p_slot[w] = 0;
            }
            w = w + 1;
        }
        pq = d3x_r3_request(d3s_nw, d3s_flush);
        if pq == D3X_NONE {
            e = D3S_E_XACK;
        }
    }
    if e == 0 {
        // the test builds' canary: one entry late (tests/d3_canary.tl)
        pq = d3t_s_pq(pq);
        d3s_up = D3sUp.Up;
        // r3 holds nothing above the entries: the next sync streams the
        // whole kept path (as d3s_pins resets it for a restart over the
        // pages)
        d3n_rebase();
        d3s_np = 0;
        d3s_top = V3T_NONE;
        d3s_fins = 0;
        if d3x_stream == 1 {
            // the workers read the pages as the stager had them: its
            // finalized layers above them first (node/state_disk3_stx.tl
            // d3x_r3_layers)
            let lm = d3x_r3_layers();
            if lm == D3X_NONE {
                e = D3S_E_XVIEW;
            } else {
                d3s_n_xcatch = wadd(d3s_n_xcatch, lm);
            }
        }
    }
    if e == 0 {
        d3s_xcatch(pq, d3x_nput());
        let xp = d3e_xpath(r3_prod(D3sProd.Xcatch));
        if xp == 18446744073709551615 {
            e = D3S_E_XPATH;
        } else {
            d3s_n_xcatch = wadd(d3s_n_xcatch, xp);
        }
    }
    if e != 0 {
        return d3s_fail(e);
    }
    d3s_warm(0);
    d3s_n_xrest = wadd(d3s_n_xrest, 1);
    d3s_n_restart = wadd(d3s_n_restart, 1);
    // one line a restart (its number, the close it follows, the entries
    // caught up, the idles past the budget whose restart waited so far: xe's
    // seam, d3e_xrs), for the merges' history in a node log
    d3_say(bufaddr(d3s_m_xr), 32);
    put_num(d3s_n_xrest);
    put(32);
    put_num(d3s_bn);
    put(32);
    put_num(wsub(d3x_nput(), pq));
    put(32);
    put_num(d3s_n_xdefer);
    put(10);
    flush();
    return 0;
}

var d3s_m_xr: [u8; 32] = "state_disk3: r3 restart ";

// d3_close with r3 on: the state at the current position, closed and rooted.
@span(out32, 32) fn d3s_root(out32: u64) -> u64 {
    let bn = d3s_post();
    d3s_take(bn, out32);
    d3s_ns = wadd(d3s_ns, wsub(r3s_now(), d3s_pt0));
    return 0;
}

// The root of close bn made early (node/state_disk3.tl state_root_pre).
@span(out32, 32) fn d3s_take_pre(bn: R3Close, out32: u64) -> u64 {
    d3s_take(bn, out32);
    d3s_ns = wadd(d3s_ns, wsub(r3s_now(), d3s_pt0));
    return 0;
}

// The state at the current position closed in r3, its root not waited for
// (the pipelined node's deferral, node/state_disk3_pipe.tl): the close's
// number, for d3s_take. A root the pipeline deferred is collected first
// when r3 restarts (a restart forgets its roots) or the close is 32 past
// it (r3 keeps the last 64).
fn d3s_post() -> R3Close {
    d3_owner();
    // a close holds no fed records (the take's adopted them, else they go
    // first: an undo after r3_close would leave them in this close's root;
    // TL_D3SF_CAN=4 does that, which tests must catch)
    if d3sf_can != 4 {
        d3sf_void(D3SF_W_CLOSE);
    }
    let dch = 0;
    if d3x_on == D3xRole.Leader {
        // the stager's store: r3 is not restarted (its workers would read
        // this process's summaries), its records stop after a depth change
        d3x_depth_moved();
    } else if d3s_inl == 0 && v2g_stat(11) != d3s_loads {
        // an adoption loaded a trie at a new depth: r3 learns depths at a start
        dch = 1;
        d3s_n_drest = wadd(d3s_n_drest, 1);
    }
    let rs = 0;
    if d3x_on != D3xRole.Leader && d3s_inl == 0 && (dch == 1 || (d3s_epoch > 0 && d3s_fins >= d3s_epoch && (v2l_fcount() <= 8 || d3s_fins >= wmul(d3s_epoch, 2)))) {
        rs = 1;
    }
    if d3x_on == D3xRole.Leader && d3s_inl == 0 && d3s_pv_rs() == 1 && d3s_xe_free() == 1 {
        rs = 2;
    }
    if d3p_blk != 0 && (rs != 0 || wsub(d3s_bn, d3p_bn) >= 32) {
        d3p_settle(0);
    }
    if rs == 2 {
        d3s_xrestart();
    }
    if rs == 1 {
        // rebase on the store: the workers' pinned views go back
        d3s_stop();
        d3s_regp();
        d3s_n_restart = wadd(d3s_n_restart, 1);
    }
    d3s_sync();
    d3s_pt0 = r3s_now();
    d3s_ctop = d3_top();
    d3s_cbn = d3s_bn;
    r3_close(r3_prod(D3sProd.Close), d3s_bn);
    d3s_pv_close(d3_number);
    if d3sf_can == 4 {
        d3sf_void(D3SF_W_CLOSE);
    }
    let bn = d3s_bn;
    d3s_bn = wadd(d3s_bn, 1);
    d3s_evict();
    if d3s_prof != 0 && d3s_inl == 0 && d3s_bn % d3s_prof == 0 {
        r3_prof(r3_prod(D3sProd.Prof), d3s_bn);
    }
    return bn;
}

// After a close, under the stager with TL_D3_R3_EVICT=K: when the stager
// published a generation newer than the last eviction's (node/
// state_disk3_stx.tl d3x_gen_note: with the r3 close of the block its pages
// hold) and some worker's pool footprint passed three quarters of its
// budget (TL_D3_R3_EVNEAR=P: P percent; TL_D3_R3_EVALL=1: always), every worker moves its view to that
// generation and frees the storage tries untouched since that close and
// for K closes (store/r3.tl r3_evict). A worker that cannot move refuses
// (r3_wstat 25). The restart past the budget (d3s_over) stays the fallback.
fn d3s_evict() -> u64 {
    if d3s_evk == 0 || d3x_on != D3xRole.Leader || d3s_inl == 1 || d3s_up != D3sUp.Up {
        return 0;
    }
    d3x_gen_read();
    if d3x_ggen == 0 || d3x_gcl == 0 || d3x_ggen == d3s_evgen {
        return 0;
    }
    if d3s_evall != 1 && d3s_near() == 0 {
        return 0;
    }
    let e = wsub(d3x_gcl, 1);
    if d3s_evcan == 1 {
        e = wsub(d3s_bn, 1);
    }
    if e >= d3s_bn {
        return 0;
    }
    let tu = 0;
    if d3s_evt != 0 && d3s_evt < 100 {
        tu = wmul(d3s_mib, 8192) / 100 * d3s_evt;
    }
    if d3s_evtu != 0 {
        tu = d3s_evtu;
    }
    r3_evict(r3_prod(D3sProd.Evict), e, d3s_bn, d3s_evk, wsub(d3x_ggen, 1), d3s_evd, tu);
    d3s_evgen = d3x_ggen;
    d3s_n_evict = wadd(d3s_n_evict, 1);
    // one line an eviction (at most one a generation): its number, the
    // close it names, the generation, the tries freed and refused so far
    d3_say(bufaddr(d3s_m_ev3), 24);
    put_num(d3s_n_evict);
    put(32);
    put_num(e);
    put(32);
    put_num(wsub(d3x_ggen, 1));
    put(32);
    put_num(d3s_evstat(1));
    put(32);
    put_num(d3s_evstat(2));
    put(32);
    put_num(d3s_evstat(3));
    put(32);
    put_num(d3s_evstat(4) / 8192);
    put(10);
    flush();
    return 0;
}

// 1 when some worker's pool footprint passed three quarters of
// TL_D3_R3_MIB (TL_D3_R3_EVNEAR=P: P percent of it).
fn d3s_near() -> u64 {
    if d3s_mib == 0 {
        return 0;
    }
    let lim = wmul(d3s_mib, 6144);
    if d3s_evnear != 0 && d3s_evnear < 100 {
        lim = wmul(d3s_mib, 8192) / 100 * d3s_evnear;
    }
    let w = 0;
    while w < d3s_nw && w < 16 fuel 16 {
        if r3_wstat(w, 23) > lim {
            return 1;
        }
        w = w + 1;
    }
    return 0;
}

// Evictions asked, tries the workers freed, evictions a worker refused,
// subtrees made stubs and the units they freed (store/r3.tl r3_wstat 24..27).
fn d3s_evstat(i: u64) -> u64 {
    if i == 0 {
        return d3s_n_evict;
    }
    let s = 0;
    let w = 0;
    while w < d3s_nw && w < 16 fuel 16 {
        s = wadd(s, r3_wstat(w, 23 + i));
        w = w + 1;
    }
    return s;
}

// Root bn (a close d3s_post made) into out32, waiting while r3's workers
// root it; r3 failed: exit 74.
@span(out32, 32) fn d3s_take(bn: R3Close, out32: u64) -> u64 {
    let e = r3_root(bn, out32);
    if e != 0 {
        return d3s_fail(e);
    }
    d3s_n_roots = wadd(d3s_n_roots, 1);
    return 0;
}

var d3s_pt0: u64;                  // d3s_post's close time (ns)

// r3's storage roots of close bn (every account its writes changed since
// the close before) into d3s_srs as v2 takes them (store/v2_wal.tl
// v2_finalize_given's srs: hashed owner | storage root | exists): their
// bytes, or D3_NONE when the export is gone or overflowed.
fn d3s_give(bn: R3Close) -> u64 {
    let n = r3_sroot_n(bn);
    if n == R3_SR_NONE || n > V2G_SRCAP {
        return D3_NONE;
    }
    let k = 0;
    while k < n && k < V2G_SRCAP fuel V2G_SRCAP {
        let o = wmul(k, V2G_SRE);
        if o > 75497472 - V2G_SRE {
            return D3_NONE;
        }
        let ex = r3_sroot_get(bn, k, mpt_sl(bufaddr(d3s_srs), 75497472, o, 32), mpt_sl(bufaddr(d3s_srs), 75497472, wadd(o, 32), 32));
        v3t_w(bufaddr(d3s_srs), 75497472, wadd(o, 64), ex);
        k = k + 1;
    }
    return wmul(n, V2G_SRE);
}

// A store call that says r3's state and the batch disagree (19: an account
// exists in one and not the other) stops the node (exit 73).
fn d3s_agree(rc: u64, num: u64) -> u64 {
    if rc == 19 {
        flush();
        d3_say(bufaddr(d3s_m_sr), 80);
        put_num(num);
        put(10);
        flush();
        exit(73);
    }
    return rc;
}

// d3_keep with r3: sealed slot x kept as v2's next unfinalized layer with
// the root it was sealed with (r3's, from r3's last close, at x) and the
// storage roots r3 exported for that close, when the slots below it are the
// kept chain (another fork's kept slots popped first) and it destroys
// nothing (v2 keeps no wipe). Its finalization then writes the kept layer
// (v2_finalize_kept): nothing roots again.
fn d3s_keep(x: u64) -> u64 {
    if x >= D3_OV || v3t_ov_wipes(x) != 0 || d3_oroot_ok[x] != 1 {
        return 0;
    }
    d3_kpop_to(d3_kprefix());
    if d3_nk >= 64 {
        return 0;
    }
    let p = v3t_par(x);
    if p == V3T_NONE {
        if d3_nk != 0 {
            return 0;
        }
    } else if d3_nk == 0 || d3_kept[d3_nk - 1] != p {
        return 0;
    }
    let w = v3t_ov_count(x);
    // a slot that wrote something: r3's last close was at it (the export
    // names every account it changed)
    if w != 0 && (d3s_ctop != x || wadd(d3s_cbn, 1) != d3s_bn) {
        d3s_n_krefused = wadd(d3s_n_krefused, 1);
        return 0;
    }
    let srn = 0;
    if w != 0 {
        srn = d3s_give(d3s_cbn);
        if srn > 75497472 {
            d3s_n_krefused = wadd(d3s_n_krefused, 1);
            return 0;
        }
    }
    if d3x_on == D3xRole.Leader {
        // the stager's entry built now, published at the commit
        // (node/state_disk3_stx.tl): no v2 layer here
        let rec = 0;
        if w != 0 {
            rec = 1;
        }
        let k0 = d3_nk;
        if k0 >= 64 {
            return 0;
        }
        // TL_D3X_SEALNB=1: an entry that might wait for the stager's ring
        // is not built here; the slot is not kept, so its commit roots it
        // again and builds its entry from staging (d3s_fin), as a refused
        // keep does (node/state_disk3_stx.tl d3x_snb_fits)
        if d3x_snb_fits(x, srn, rec, d3s_cbn) == 0 {
            d3x_kq[x] = D3X_NONE;
            d3x_n_snbref = wadd(d3x_n_snbref, 1);
            d3s_n_krefused = wadd(d3s_n_krefused, 1);
            return 0;
        }
        let w0 = d3x_wns;
        d3x_at = D3xAt.Seal;
        d3x_kq[x] = d3x_build(d3x_pub(3), x, d3s_cbn, srn, rec, d3_orootp(x));
        d3x_at = D3xAt.Other;
        d3x_sealed(w0);
        d3_kept[k0] = x;
        d3_nk = k0 + 1;
        d3_n_keeps = wadd(d3_n_keeps, 1);
        d3s_n_keep = wadd(d3s_n_keep, 1);
        return 0;
    }
    v2_abort();
    if w != 0 {
        d3_stage_path(x, p);
    }
    d3s_bk_keep(x, d3s_cbn, w);
    // the admission side table's write horizon (store/v3_pf.tl)
    v3p_note_staged();
    let sn = srn;
    if sn > 75497472 {
        return 0;
    }
    let rc = d3s_agree(v2_keep_given(d3_onum[x], d3_orootp(x), mpt_sl(bufaddr(d3s_srs), 75497472, 0, sn), sn), d3_onum[x]);
    if rc != 0 {
        v2_abort();
        d3s_n_krefused = wadd(d3s_n_krefused, 1);
        return 0;
    }
    let k = d3_nk;
    if k >= 64 {
        return 0;
    }
    d3_kept[k] = x;
    d3_nk = k + 1;
    d3_n_keeps = wadd(d3_n_keeps, 1);
    d3s_n_keep = wadd(d3s_n_keep, 1);
    return 0;
}

// d3_commit1 with r3 for slot x not kept (a child of the head, the table
// positioned at x, no kept layer left): r3 closed at the head, then at x, so
// the second close's export names every account x changed over the head;
// its root must be the one x was sealed with (exit 73); x's writes staged,
// given those storage roots and finalized with that root.
fn d3s_fin(x: u64) -> u64 {
    let r = bufaddr(d3s_rt);
    let srn = D3_NONE;
    let tries = 0;
    while tries < 3 && srn == D3_NONE fuel 3 {
        tries = tries + 1;
        v3t_position(V3T_NONE);
        d3s_root(r);
        v3t_position(x);
        d3s_root(bufaddr(d3s_fr));
        // a restart in between streams more than x: its export may
        // overflow, then the pair runs again
        srn = d3s_give(d3s_cbn);
    }
    if srn > 75497472 {
        return d3s_fail(R3Err.Export);
    }
    // the second close's bucket records (no kept layer is left: the arena's
    // start is free)
    let bkn = 0;
    if d3_nk == 0 && d3x_on != D3xRole.Leader {
        bkn = d3s_bk_copy(d3s_cbn, 0, D3S_BKA);
    }
    if d3_oroot_ok[x] == 1 && v3t_eq32(bufaddr(d3s_fr), 32, 0, d3_orootp(x), 32, 0) != 1 {
        flush();
        d3_say(bufaddr(d3s_m_fin), 64);
        put_num(d3_onum[x]);
        put(10);
        flush();
        exit(73);
    }
    if d3x_on != D3xRole.Leader {
        d3_stage_path(x, V3T_NONE);
    }
    d3s_n_fin = wadd(d3s_n_fin, 1);
    // the test builds' canary: a root off by a bit (tests/d3_canary.tl)
    d3t_fin(d3s_n_fin, bufaddr(d3s_fr));
    if d3x_on == D3xRole.Leader {
        // the stager stages and finalizes it (node/state_disk3_stx.tl)
        v3t_store_ahead(v3t_own(D3Site.Store));
        let xp = d3x_pub(4);
        d3x_at = D3xAt.Commit;
        let q = d3x_build(xp, x, d3s_cbn, srn, 1, bufaddr(d3s_fr));
        d3x_at = D3xAt.Other;
        d3x_publish(xp, q, wadd(v3t_epoch, 1), bufaddr(d3s_fr));
        d3x_n_fpub = wadd(d3x_n_fpub, 1);
        return 0;
    }
    v3t_store_ahead(v3t_own(D3Site.Store));
    d3s_bk_hand(d3_onum[x], 0, bkn);
    v3p_note_staged();
    let sn = srn;
    if sn > 75497472 {
        return d3s_fail(R3Err.Export);
    }
    let rc = d3s_agree(v2_finalize_given(d3_onum[x], bufaddr(d3s_fr), mpt_sl(bufaddr(d3s_srs), 75497472, 0, sn), sn), d3_onum[x]);
    d3_rc(rc, 6);
    return 0;
}

var d3s_fr: [u8; 32];

// --- r3's bucket records (store/v2_merge.tl v2g_buckets) ---------------------------
// After a close r3 exports, per bucket of a v2 trie (D >= 1) the close's
// writes touched, that bucket's summary at the close's state (r3_bk_n /
// r3_bk_get, D3S_BKE bytes each, gone once block bn + 2 closes). v2 takes a
// finalized block's records right before its finalization and its merges
// install them instead of rebuilding those buckets from their leaves
// (store/v2_root.tl's v2f_ section). They follow the storage roots'
// freshness rule: a kept slot's are copied at its keep, from the close at
// that slot (d3s_keep), and handed to v2 at its kept finalization
// (d3s_bk_kept); a finalization from staging copies the second close's
// (d3s_fin). A record set that is gone or does not fit is none: v2 then
// rebuilds the block's buckets, so records are only ever an optimization;
// a merge's root check still holds every installed hash, and every
// TL_V2_RECHECK-th merge (16) rebuilds and compares them. Records of
// several close states may cover more buckets than the block changed;
// each describes the slot's own state, which is what v2 keeps. r3 learns a
// trie's depth once per start, so after an adoption that loaded a trie at
// a new depth (v2g_stat 11 moved) r3 restarts at its next root.
const D3S_BKA = 268435456;         // the records' arena (NORESERVE): kept slots' as a ring, a finalization's at 0
const D3S_BKE = 296;               // one record (r3's R3_BKE, v2's V2F_RE)
var d3s_bka: u64;
// Per kept slot: its records' position in the kept ring and their bytes (0:
// none). Positions are absolute (64-bit, from 0 at an empty chain; the
// offset in the arena is the position modulo the ring's size, d3s_bkring),
// so the chain's span from its bottom slot's position to its top's end is a
// difference at full width: a full ring (span = size) and an empty one
// (span 0) never meet at one offset.
var d3s_kbo: [u64; 1040];
var d3s_kbn: [u64; 1040];
var d3s_bkcap: u64;                // the kept ring's bytes: D3S_BKA (the test builds: TL_D3S_BKR records, tests/d3_canary.tl)
var d3s_n_bkwrap: u64;             // keeps placed at the ring's start (the end had no room)
var d3s_n_bkfull: u64;             // keeps that filled the ring exactly
var d3s_loads: u64;                // v2's trie loads (v2g_stat 11) at r3's (re)start
var d3s_n_bk: u64;                 // records handed to v2
var d3s_n_bkx: u64;                // finalizations with none (gone, overflowed or no room)
var d3s_n_drest: u64;              // restarts for a depth change

// The bucket buffers are set up.
machine D3sBkReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var d3s_bkready: D3sBkReady;

@once fn d3s_bk_init() -> u64 {
    if d3s_bkready == D3sBkReady.Ready {
        return 0;
    }
    d3s_bka = mpt_block(D3S_BKA, 1);
    d3s_bkready = D3sBkReady.Ready;
    return 0;
}

@span(return, n) fn d3s_bkat(off: u64, n: u64) -> u64 {
    if d3s_bka == 0 || off > D3S_BKA || n > D3S_BKA - off {
        exit(95);
    }
    return mpt_sl(d3s_bka, D3S_BKA, off, n);
}

// r3's records of close bn into the arena at off, when they fit in room
// bytes: their bytes, or 0 (gone, overflowed, or no room).
fn d3s_bk_copy(bn: R3Close, off: u64, room: u64) -> u64 {
    if d3s_bka == 0 {
        return 0;
    }
    let n = r3_bk_n(bn);
    if n == R3_SR_NONE || n > V2F_PCAP {
        return 0;
    }
    let bytes = wmul(n, D3S_BKE);
    if bytes > room || off > D3S_BKA || bytes > D3S_BKA - off {
        return 0;
    }
    let k = 0;
    while k < n && k < V2F_PCAP fuel V2F_PCAP {
        r3_bk_get(bn, k, d3s_bkat(wadd(off, wmul(k, D3S_BKE)), D3S_BKE));
        k = k + 1;
    }
    // the test builds' canary: the first record's leaf count off by one
    // (tests/d3_canary.tl)
    d3t_bk(off, n);
    return bytes;
}

// Block's records (n bytes at off in the arena) pending for its next
// finalization; n 0 clears any left pending.
fn d3s_bk_hand(block: BlockNum, off: u64, n: Len) -> u64 {
    if n == 0 || d3s_bka == 0 || off > D3S_BKA || n > D3S_BKA - off {
        d3s_n_bkx = wadd(d3s_n_bkx, 1);
        return v2g_buckets(block, bufaddr(d3s_k), 0);
    }
    if v2g_buckets(block, d3s_bkat(off, n), n) != 0 {
        d3s_n_bkx = wadd(d3s_n_bkx, 1);
        return 0;
    }
    d3s_n_bk = wadd(d3s_n_bk, n / D3S_BKE);
    return 0;
}

// The kept ring's size in bytes: D3S_BKA, or the test size (TL_D3S_BKR).
@total fn d3s_bkring() -> u64 {
    if d3s_bkcap < D3S_BKE || d3s_bkcap > D3S_BKA {
        return D3S_BKA;
    }
    return d3s_bkcap;
}

const D3S_NOPOS = 18446744073709551615;

// Where bytes of records go in a kept ring of cap bytes after the chain
// [b0, e) (absolute positions, e - b0 at most cap): e when they fit
// between the chain's end and the ring's end (or up to the bottom slot's
// records, when the chain wrapped), else the ring's next start when they
// fit there below the bottom slot's records, else D3S_NOPOS. Every byte
// placed is outside [b0, e) modulo cap: the span from b0 to the placed
// end is at most cap.
@total fn d3s_bk_place(e: u64, b0: u64, cap: u64, bytes: u64) -> u64 {
    if cap == 0 || e < b0 || wsub(e, b0) > cap || bytes == 0 || bytes > cap {
        return D3S_NOPOS;
    }
    let free = wsub(cap, wsub(e, b0));
    let off = e % cap;
    let room = wsub(cap, off);
    if room > free {
        room = free;
    }
    if bytes <= room {
        return e;
    }
    if off > 0 && free > wsub(cap, off) && bytes <= wsub(free, wsub(cap, off)) {
        return wadd(e, wsub(cap, off));
    }
    return D3S_NOPOS;
}

// The bytes of r3's records of close bn, or 0 (gone or overflowed).
fn d3s_bk_bytes(bn: R3Close) -> u64 {
    let n = r3_bk_n(bn);
    if n == R3_SR_NONE || n > V2F_PCAP {
        return 0;
    }
    return wmul(n, D3S_BKE);
}

// Kept slot x's records copied from close bn into the arena's ring, after
// the kept chain's (x not yet on it; w 0: none), where d3s_bk_place puts
// them.
fn d3s_bk_keep(x: u64, bn: R3Close, w: u64) -> u64 {
    if x >= D3_OV {
        return 0;
    }
    let cap = d3s_bkring();
    let e = 0;
    let b0 = 0;
    if d3_nk > 0 && d3_nk <= 64 {
        let top = d3_kept[d3_nk - 1];
        let bot = d3_kept[0];
        if top < D3_OV && bot < D3_OV {
            e = wadd(d3s_kbo[top], d3s_kbn[top]);
            b0 = d3s_kbo[bot];
        }
    }
    d3s_kbo[x] = e;
    d3s_kbn[x] = 0;
    if w == 0 || d3s_bka == 0 {
        return 0;
    }
    let bytes = d3s_bk_bytes(bn);
    let pos = d3s_bk_place(e, b0, cap, bytes);
    if pos == D3S_NOPOS {
        return 0;
    }
    let n = d3s_bk_copy(bn, pos % cap, bytes);
    if n == 0 {
        return 0;
    }
    d3s_kbo[x] = pos;
    d3s_kbn[x] = n;
    if pos != e {
        d3s_n_bkwrap = wadd(d3s_n_bkwrap, 1);
    }
    if wsub(wadd(pos, n), b0) == cap {
        d3s_n_bkfull = wadd(d3s_n_bkfull, 1);
    }
    return 0;
}

// node/state_disk3.tl d3_commit1, right before v2_finalize_kept of kept
// slot x: its records pending.
fn d3s_bk_kept(x: u64) -> u64 {
    if d3s_up == D3sUp.Down || x >= D3_OV {
        return 0;
    }
    return d3s_bk_hand(d3_onum[x], d3s_kbo[x] % d3s_bkring(), d3s_kbn[x]);
}

// "r3 roots= live= syncs= synced= rebuilt= restarts= finchecked= rootns="
// (tests: tests/node/state_disk3/run.sh reads it).
var d3s_words: [u8; 192] = "r3 roots=| live=| syncs=| synced=| rebuilt=| restarts=| finchecked=| rootns=| kept=| keeprefused=| bkrec=| bknone=| depthrestarts=| bkinst=| bkcmp=| bkwrap=| bkfull=|";

fn d3s_report() -> u64 {
    let k = 0;
    let i = 0;
    while k < 17 fuel 17 {
        while i < 192 && d3s_words[i] != '|' fuel 192 {
            put(d3s_words[i]);
            i = i + 1;
        }
        if i < 192 {
            i = i + 1;
        }
        put_num(d3s_stat(k + 1));
        k = k + 1;
    }
    put(10);
    flush();
    if d3s_evk != 0 {
        // "state_disk3: r3 evictions N tries T refused F"
        d3_say(bufaddr(d3s_m_ev0), 32);
        put_num(d3s_evstat(0));
        d3_say(bufaddr(d3s_m_ev1), 8);
        put_num(d3s_evstat(1));
        d3_say(bufaddr(d3s_m_ev2), 16);
        put_num(d3s_evstat(2));
        d3_say(bufaddr(d3s_m_ev4), 16);
        put_num(d3s_evstat(3));
        d3_say(bufaddr(d3s_m_ev5), 16);
        put_num(d3s_evstat(4) / 8192);
        put(10);
        flush();
    }
    // the stager's (node/state_disk3_stx.tl)
    return d3x_report();
}

// Counters: 0 r3 on, 1 roots, 2 writes streamed live, 3 moves synced, 4
// keys streamed by moves, 5 accounts rebuilt, 6 restarts, 7 finalizations
// from staging (each root checked against the sealed one), 8 ns from close
// to root, 9 slots kept with r3's root, 10 keeps refused, 11 bucket records
// handed to v2, 12 finalizations handed none, 13 restarts for a depth
// change, 14 records v2's merges installed, 15 records they checked, 16
// keeps placed at the kept ring's start, 17 keeps that filled it exactly.
@total fn d3s_stat(i: u64) -> u64 {
    if i == 0 {
        return d3s_up == D3sUp.Up;
    }
    if i == 1 {
        return d3s_n_roots;
    }
    if i == 2 {
        return d3s_n_live;
    }
    if i == 3 {
        return d3s_n_sync;
    }
    if i == 4 {
        return d3s_n_skeys;
    }
    if i == 5 {
        return d3s_n_rebuild;
    }
    if i == 6 {
        return d3s_n_restart;
    }
    if i == 7 {
        return d3s_n_fin;
    }
    if i == 9 {
        return d3s_n_keep;
    }
    if i == 11 {
        return d3s_n_bk;
    }
    if i == 12 {
        return d3s_n_bkx;
    }
    if i == 13 {
        return d3s_n_drest;
    }
    if i == 14 {
        return v2f_stat(0);
    }
    if i == 15 {
        return v2f_stat(1);
    }
    if i == 10 {
        return d3s_n_krefused;
    }
    if i == 16 {
        return d3s_n_bkwrap;
    }
    if i == 17 {
        return d3s_n_bkfull;
    }
    return d3s_ns;
}

unitless d3s_aput.nonce "the account nonce, kept u64: callers pass the literal 0 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
unitless d3s_bkat.off "an arena offset, kept u64: callers pass 0 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
unitless d3s_bk_copy.off "an arena offset, kept u64: callers pass 0 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
unitless d3s_bk_hand.off "an arena offset, kept u64: callers pass 0 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
