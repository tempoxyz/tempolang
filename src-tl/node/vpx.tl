// Persistent TL_PAR workers for the validator's verification (node lane,
// drivers/sx_validator.tl through node/val_glue.tl).
//
// With TL_PAR=<n> each block of TL_PAR_MIN transactions or more ran in n
// workers forked for that block (node/import.tl imp_px_start): the fork
// copied the validator's page tables and every page a worker or the
// verifier then wrote was copied again (on a 15,000-transfer block, three
// workers took some 100,000 page faults and the fork 9 ms). Here the n
// workers are forked once, at the first block they can take, and kept on
// the verifier's state:
//
//   mirror  state_full.tl logs every overlay the verifier seals (its write
//           set, ovl_dump's), commits or drops to a shared ring
//           (ovl_mirror); each worker replays the ring over its own copy
//           (ovl_open the parent, ovl_load the write set, ovl_seal; then
//           ovl_commit and ovl_drop), so it holds the same overlays and
//           committed head as the verifier without executing anything.
//   hand    a block to verify whose parent is the committed head or a kept
//           overlay goes to the workers as soon as the validator holds it
//           (vpx_hand: node_block, and node_verify / the commit if it was
//           not handed yet): the verifier clears the transaction headers,
//           makes the senders' hints (voter.tl vt_mempool_hints) and logs
//           the block's bytes and hints. A worker positions its copy at the
//           parent, runs node/import.tl's imp_execute1 with imp_px_role set
//           up to where the per-block workers were forked (senders, pre-
//           execution, the block's env), then does a forked worker's part
//           (imp_px_child: senders due, its transactions recorded), drops
//           the open block and writes its done word. The verifier imports
//           the block as before: imp_px_start takes the handed block
//           instead of forking, imp_px_exec replays each record whose reads
//           still match its own state and runs everything else, so roots,
//           receipts and verdicts are the sequential ones whatever a worker
//           did. Handing a block at its arrival lets the workers start
//           while the validator still finalizes the parent, votes or serves
//           the RPC.
//
// A worker's BLOCKHASH ring is emptied before each block, so every BLOCKHASH
// it records is a state read (the EIP-2935 history slot) the verifier
// checks. The sharded commit stays off (its marks assume the forked
// worker's exact state). The verifier forks the workers again when the
// mirror missed an operation (a code change, which a write set does not
// carry, or a full ring: ovl_mirror_bad), a worker died, or the workers did
// not finish the block handed before within VPX_WAIT_MS. TL_VPX=0 keeps the
// per-block forks; TL_VPX_CANARY=1 (tests) has the workers skip the
// mirror, which must break a chain. Not in a forked process that builds (propose.tl
// pr_fx_child: imp_px_own and ovl_mirror(0) there).
//
// Control page (shared): 0 the ring's logged length (state_full.tl writes
// it), 64 + 8 w worker w's replayed length; done words in import.tl's
// mapping (imp_px_slots() + PX_DONE_OFF + 8 w: 2 * generation + 1 when it stopped
// short). Ring entry 4 (a block): generation u64, raw length u64, hints
// u64 (0 or the block's transaction count), the raw block padded to 8, the
// hints (21 bytes a transaction).

@deterministic;

const VPX_LOG = 536870912;       // mirror ring bytes (shared, touched as used)
const VPX_BUF = 268435456;       // an entry's payload scratch
const VPX_WAIT_MS = 400;         // the block handed before must be done by then
const VPX_HDR = 88;              // state_full.tl SF_MLE
var vpx_ppid: u64;               // the validator's pid: the workers die with it
var vpx_bfork: u64;              // the mailbox's build generation when vpx_start forked the workers
var vpx_on: u64;                 // 1 while the workers live
var vpx_cool: u64;        // blocks left before the workers may start again (a hot block stopped them)
var vpx_ctl: u64;
var vpx_log: u64;
var vpx_n: u64;
var vpx_gen: u64;                // the last generation handed
var vpx_hd: [u8; 32];            // and its block
var vpx_rd: u64;                 // worker: its replayed length
var vpx_buf: u64;                // worker: an entry's payload
var vpx_eh: u64;                 // worker: an entry's header
var vpx_stale: u64;              // worker: its copy no longer follows the verifier's
var vpx_ts: [u8; 16];
var vpx_pay: u64;                // verifier: a block entry's payload scratch
// Over disk3's record table (if_par_veto with workers reserved,
// node/import.tl imp_pw_veto): no write-set mirror. vpx_hand logs the block
// entry itself (vpx_d3_put), each worker claims its reader slot once
// (state_pw_claim) and per block waits for the hand its import posts
// (import.tl imp_pw_post), opens its block on that hand's base
// (state_pw_begin) and drops it after (state_pw_end).
var vpx_d3: u64;
// Counters (val_glue's stats line).
var vpx_forks: u64;
var vpx_hands: u64;
var vpx_early: u64;              // handed from node_block
var vpx_waits: u64;              // hands that waited for the block before
var vpx_restarts: u64;
var vpx_r_bad: u64;              // of those, the mirror missed an operation

// ---- checked access: the mappings' spans, the raw syscalls ----

@trusted("vpx_ctl is 0 or the 4096-byte shared control page vpx_init maps with nd_shm (its only assignment; never unmapped); halts on 0") @span(return, 4096) fn vpx_ctlp() -> u64 {
    if vpx_ctl == 0 { rt_fatal(70); return 0; }
    return vpx_ctl;
}
@trusted("vpx_log is 0 or the VPX_LOG-byte shared ring vpx_init maps with nd_shm (its only assignment; never unmapped); halts on 0") @span(return, VPX_LOG) fn vpx_logp() -> u64 {
    if vpx_log == 0 { rt_fatal(70); return 0; }
    return vpx_log;
}
@trusted("vpx_pay is 0 or the VPX_BUF-byte block vpx_init maps with mmap (its only assignment; never unmapped); halts on 0") @span(return, VPX_BUF) fn vpx_payp() -> u64 {
    if vpx_pay == 0 { rt_fatal(70); return 0; }
    return vpx_pay;
}
@trusted("vpx_buf is 0 or the VPX_BUF-byte block vpx_init maps with mmap (its only assignment; never unmapped); halts on 0") @span(return, VPX_BUF) fn vpx_bufp() -> u64 {
    if vpx_buf == 0 { rt_fatal(70); return 0; }
    return vpx_buf;
}
@trusted("vpx_eh is 0 or the VPX_HDR-byte arena block vpx_init allocates (its only assignment; the arena never frees); halts on 0") @span(return, VPX_HDR) fn vpx_ehp() -> u64 {
    if vpx_eh == 0 { rt_fatal(70); return 0; }
    return vpx_eh;
}
// The warm-build mailbox. @effect(wmbox): its readers and writers are a
// list of grants, so a forked worker cannot read the mailbox on its own.
// #629: vpx_worker read the build generation itself after the fork, could
// run after the builder's first post, took that build as seen and left
// its transactions to nobody; vpx_start reads it before forking
// (bugrev/vpx_bseen_629).
@effect(wmbox) @span(return, 4096) fn vpx_boxp() -> u64 {
    return imp_wm_bx();
}
@span(return, WM_PAY) fn vpx_wpayp() -> u64 {
    return imp_wm_py();
}
@span(return, PX_HDR * IMP_MAX_TX) fn vpx_hdrs() -> u64 {
    if imp_px_w == 0 { rt_fatal(70); }
    return ipx_mem();
}
@span(return, 4096) fn vpx_slots() -> u64 {
    if imp_px_w == 0 { rt_fatal(70); }
    return imp_px_slots();
}
@span(return, PX_HTN * 8) fn vpx_htp() -> u64 {
    return ipx_htm();
}
@span(return, 32) fn vpx_vdig(s: u64) -> u64 {
    if s >= VT_N {
        rt_fatal(70);
    }
    return mem_sl(bufaddr(vt_dig), VT_N * 32, s * 32, 32);
}
@span(return, 32) fn vpx_vpar(s: u64) -> u64 {
    if s >= VT_N {
        rt_fatal(70);
    }
    return mem_sl(bufaddr(vt_par), VT_N * 32, s * 32, 32);
}
// lib/mem.tl's span accessors, here for the builds that do not link it
// (scripts/node-build/build.sh)
@halts("unreviewed") @span(base, n * 8) @pre(i < n) fn vpx_ld64(base: u64, n: u64, i: u64) -> u64 {
    if i >= n { rt_fatal(70); return 0; }
    return load64(base + i * 8);
}
@halts("unreviewed") @span(base, n * 8) @pre(i < n) fn vpx_st64(base: u64, n: u64, i: u64, v: u64) -> u64 {
    if i >= n { rt_fatal(70); return 0; }
    store64(base + i * 8, v);
    return 0;
}
@trusted("base maps n bytes (its declared span); off <= n and k <= n - off are checked (halts otherwise), so base + off maps k bytes") @span(base, n, return, k) fn vpx_sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off { rt_fatal(70); return 0; }
    return base + off;
}
@halts("unreviewed") @span(base, n) @pre(i <= n) fn vpx_at(base: u64, n: u64, i: u64) -> u64 {
    if i > n { rt_fatal(70); return 0; }
    return base + i;
}
@trusted("mmap (tl's builtin) of n private bytes, at start-up only (vpx_init)") fn vpx_mmap(n: u64) -> u64 { return mmap(n); }
@trusted("arena_alloc (tl's builtin) of n zeroed bytes, at start-up only (vpx_init)") fn vpx_alloc(n: u64) -> u64 { return arena_alloc(n); }
@halts("halt primitive: stops the process") fn vpx_exit(c: u64) -> ! { return syscall6(60, c, 0, 0, 0, 0, 0); }

// World seam (tl0c/det.tl): the sleep.
world vpx_os { clock: vpx_nap; }
// nanosleep(2) of us microseconds (callers pass 50), its timespec the
// 16-byte vpx_ts (checked: tl0c/safety.tl sf_sys_ok).
@total fn vpx_nap(us: u64) -> u64 {
    store64(bufaddr(vpx_ts), 0);
    store64(bufaddr(vpx_ts) + 8, wmul(us, 1000));
    syscall6(35, bufaddr(vpx_ts), 0, 0, 0, 0, 0);
    return 0;
}

// trie_root's output when a worker closes its trie frame (the root is not used)
var vpl_root_out: [u8; 32];

// Worker w's done word (w < imp_px_w <= PX_MAXW).
fn vpx_done_st(w: u64, v: u64) -> u64 {
    if w >= PX_MAXW { rt_fatal(70); return 0; }
    return vpx_st64(vpx_slots(), 512, PX_DONE_OFF / 8 + w, v);
}

// The block's transaction count (pl[fld(0, B_TXS)]).
fn vpx_txs() -> u64 {
    let k = fld(0, B_TXS);
    if k >= POOL { rt_fatal(70); return 0; }
    return pl[k];
}

// The mappings, once at start-up (with TL_PAR, unless TL_VPX=0): nothing
// is allocated while the validator runs.
fn vpx_init() -> u64 {
    if imp_px_w == 0 || imp_px_mem == 0 || imp_px_vpx == 0 || vpx_ctl != 0 {
        return 0;
    }
    vpx_ctl = nd_shm(4096);
    vpx_log = nd_shm(VPX_LOG);
    vpx_pay = vpx_mmap(VPX_BUF);
    vpx_buf = vpx_mmap(VPX_BUF);
    vpx_eh = vpx_alloc(VPX_HDR);
    ovl_mirror_init();
    if vpx_ctl == 0 || vpx_log == 0 {
        imp_px_vpx = 0;
    }
    if imp_wm == 1 && imp_px_vpx == 1 {
        // warm builds' mailbox (node/import.tl imp_wm_hand)
        imp_wm_map();                 // halts when it cannot map
    }
    return 0;
}

// The generation counter, shared with warm builders (imp_wm_box word 0).
@grant(wmbox) fn vpx_gen_sync() -> u64 {
    if imp_wm_box != 0 {
        vpx_gen = vpx_ld64(vpx_boxp(), 512, 0);
    }
    return vpx_gen;
}

@grant(wmbox) fn vpx_gen_set(g: u64) -> u64 {
    vpx_gen = g;
    if imp_wm_box != 0 {
        vpx_st64(vpx_boxp(), 512, 0, g);
    }
    return 0;
}

// 1 while this verifier's forked speculative builder may run a warm build
// on the workers: no block is handed to them meanwhile.
fn vpx_wm_busy() -> u64 {
    if imp_wm_box == 0 || pr_fx_pid[0] == 0 || pr_fx == 0 {
        return 0;
    }
    if vpx_ld64(pr_fxm(), PR_FX_SZ / 8, 1) == 1 {
        return 1;
    }
    return 0;
}

// Warm builds (TL_WARM_BUILD=1): the workers running and idle before a
// build (drivers/node_build.tl, val_glue's speculative build): 1 they are.
fn vpx_wm_tick() -> u64 {
    if imp_wm == 0 || imp_px_w == 0 || imp_px_vpx == 0 || vpx_ctl == 0 {
        return 0;
    }
    if vpx_on == 1 && vpx_d3 == 0 && ovl_mirror_bad() == 1 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
        vpx_r_bad = wadd(vpx_r_bad, 1);
    }
    if vpx_on == 0 && vpx_cool == 0 && vpx_start() == 0 {
        return 0;
    }
    return vpx_on;
}

// Ends the workers.
fn vpx_stop() -> u64 {
    let w = 0;
    while w < vpx_n fuel 64 {
        let pid = imp_px_pid[w];
        if pid != 0 {
            nd_reap(pid, bufaddr(imp_px_st));
            px_gone(w);
        }
        if vpx_d3 == 1 {
            state_pw_reaped(w);
        }
        w = w + 1;
    }
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_pool = 0;
    imp_px_pub = 0;
    vpx_on = 0;
    return 0;
}

// Forks the workers over the verifier's state now (between hooks: the
// committed head, every kept overlay); 1 started.
@grant(wmbox) fn vpx_start() -> u64 {
    // nor for warm builds (vpx_wm_tick: disk3's speculative build forked
    // and reaped them at every view it led next)
    if imp_px_w == 0 || imp_px_mem == 0 || imp_px_vpx == 0 || vpx_ctl == 0 || vpl_imp_pw_veto() == 1 {
        return 0;
    }
    vpx_d3 = 0;
    if if_par_veto == 1 {
        vpx_d3 = 1;
    }
    vpx_n = imp_px_w;
    vpx_gen_sync();
    let c = vpx_ctlp();
    let i = 0;
    while i < 512 fuel 512 {
        vpx_st64(c, 512, i, 0);
        i = i + 1;
    }
    let w = 0;
    while w < vpx_n fuel 64 {
        vpx_done_st(w, wmul(2, vpx_gen));
        w = w + 1;
    }
    imp_px_pgen = vpx_gen;
    imp_px_kmem = 0;                 // no sharded commit
    flush();
    vpx_ppid = nd_getpid();
    // the build generation the workers start from, read before the forks:
    // a worker reading it itself could run after the builder posted its
    // first build (vpx_wm_tick returns once the forks are done), take that
    // build for seen and leave its txs to nobody, the other workers then
    // waiting on them forever
    vpx_bfork = 0;
    if imp_wm_box != 0 {
        vpx_bfork = vpx_ld64(vpx_boxp(), 512, 1);
    }
    w = 0;
    while w < vpx_n fuel 64 {
        if vpx_d3 == 1 && state_pw_arm(0, w) == 0 {
            break;
        }
        let pid = nd_fork();
        if pid == 0 {
            vpx_worker(w, imp_pdeath(vpx_ppid));
        }
        if slt(pid, 0) == 1 {
            if vpx_d3 == 1 {
                state_pw_reaped(w);
            }
            break;
        }
        px_set(w, pid);
        if vpx_d3 == 1 {
            state_pw_pid(w, pid);
        }
        w = w + 1;
    }
    vpx_forks = wadd(vpx_forks, 1);
    if w < vpx_n {
        vpx_n = w;
        vpx_stop();
        imp_px_vpx = 0;
        return 0;
    }
    ovl_mirror(vpx_log, VPX_LOG, vpx_ctl, vpx_at(c, 4096, 64), vpx_n);
    imp_px_pool = 1;
    vpx_on = 1;
    return 1;
}

// 1 when every worker finished the block handed last, waiting at most
// VPX_WAIT_MS; 0 when one is still on it or died.
fn vpx_idle() -> u64 {
    imp_px_pgen = vpx_gen_sync();
    let t0 = imp_now_ms();
    let waited = 0;
    let w = 0;
    let i = 0;
    while w < vpx_n fuel 18446744073709551615 {
        imp_px_bad = 0;
        if vpl_imp_px_pdone(w) == 1 {
            if imp_px_bad == 1 && imp_px_pid[w] == 0 {
                return 0;
            }
            w = w + 1;
            continue;
        }
        if waited == 0 {
            waited = 1;
            vpx_waits = wadd(vpx_waits, 1);
        }
        i = wadd(i, 1);
        if (i & 63) == 0 {
            if imp_now_ms() > wadd(t0, VPX_WAIT_MS) {
                return 0;
            }
            vpx_nap(50);
        } else {
            nd_yield();
        }
    }
    imp_px_bad = 0;
    return 1;
}

// Hands block slot s (its parent the committed head or a kept overlay, at
// least TL_PAR_MIN transactions) to the workers; 1 handed (now or before).
// early 1: from node_block.
@grant(decode) fn vpx_hand(s: u64, early: u64) -> u64 {
    // Not over a backend whose node reads stay in this process
    // (node/iface.tl if_par_veto: disk3's one-writer record table, which
    // has no write-set mirror either, node/state_disk3_stub.tl): with
    // workers configured (the validator's default on 8 CPUs or more) every
    // block of imp_px_min txs or more forked them here and in node_verify's
    // vpx_want, found the mirror missing and reaped them, on the thread
    // between the block's arrival and its verdict (bugrev/d3_vpx_churn).
    if imp_px_w == 0 || imp_px_vpx == 0 || vpx_ctl == 0 || s == VT_NONE || vpl_imp_pw_veto() == 1 {
        return 0;
    }
    if vpx_wm_busy() == 1 {
        return 0;                // the speculative builder has the workers
    }
    vpx_gen_sync();
    if s >= VT_N {
        rt_fatal(70);            // not a slot (vt_st[s] traps)
        return 0;
    }
    let d = vpx_vdig(s);
    if vpx_on == 1 && imp_px_pub == 1 && mem_eq(d, bufaddr(vpx_hd), 32) == 1 {
        return 1;
    }
    if vt_st[s] != VtSt.Have || vtx_ovl_has(d) == 1 {
        return 0;
    }
    let pd = vpx_vpar(s);
    if (vt_have_tip == 0 || mem_eq(pd, bufaddr(vt_tip), 32) == 0) && vtx_ovl_has(pd) == 0 {
        return 0;
    }
    if vt_decode_kept(vt_raw[s], vt_len[s], vpx_vdig(s)) != 0 {
        return 0;               // (vt_node_block's decode when it is still kept)
    }
    vt_dc_arm(vt_raw[s], vt_len[s]);   // for vt_apply's decode: nothing below writes pool slot 0
    let n = vpx_txs();
    if n < imp_px_min || n > IMP_MAX_TX || n == 0 {
        return 0;
    }
    let hot = vpl_imp_px_hot(fld(0, B_TXS), n);
    if hot == 2 {
        return 0;                // system txs only: serial (node/import.tl)
    }
    if hot == 1 {
        // the workers' state mirror costs the committer page faults on
        // every commit: stop them, and start them again only after 8
        // blocks in a row that are not hot
        if vpx_on == 1 {
            vpx_stop();
        }
        vpx_cool = 8;
        return 0;                // one chain: run serially (node/import.tl)
    }
    if vpx_cool > 0 {
        vpx_cool = vpx_cool - 1;
        return 0;
    }
    if vpx_on == 1 && vpx_d3 == 0 && ovl_mirror_bad() == 1 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
        vpx_r_bad = wadd(vpx_r_bad, 1);
    }
    if vpx_on == 1 && vpx_d3 == 1 {
        vpl_imp_pw_release(vpx_gen);  // the block handed before, if its import never came
    }
    if vpx_on == 1 && vpx_idle() == 0 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
    }
    if vpx_on == 0 && vpx_start() == 0 {
        return 0;
    }
    // the hints, as vt_apply would make them (kept for it: vt_hint_d), from
    // the decode above: nothing since (imp_px_hot, vpx_stop, vpx_start, the
    // forks) writes pool slot 0
    imp_hint_n = 0;
    vt_mempool_hints(fld(0, 0));
    let nh = 0;
    if imp_hint_n == n {
        nh = n;
    }
    let hd = vpx_hdrs();
    let k = 0;
    while k < n fuel IMP_MAX_TX {
        let h = PX_HDR / 8 * k;
        vpx_st64(hd, PX_HDR / 8 * IMP_MAX_TX, h, 0);
        vpx_st64(hd, PX_HDR / 8 * IMP_MAX_TX, h + 3, 0);
        vpx_st64(hd, PX_HDR / 8 * IMP_MAX_TX, h + 6, 0);
        vpx_st64(hd, PX_HDR / 8 * IMP_MAX_TX, h + 7, 0);
        vpx_st64(hd, PX_HDR / 8 * IMP_MAX_TX, h + 8, 0);
        k = k + 1;
    }
    let rl = vt_len[s];
    if rl > VPX_BUF {
        return 0;                // as pn > VPX_BUF below
    }
    let pad = (rl + 7) / 8 * 8;
    let pn = 24 + pad + 21 * nh + PX_CGB;
    if pn > VPX_BUF {
        return 0;
    }
    let g = wadd(vpx_gen, 1);
    let py = vpx_payp();
    vpx_st64(py, VPX_BUF / 8, 0, g);
    vpx_st64(py, VPX_BUF / 8, 1, rl);
    vpx_st64(py, VPX_BUF / 8, 2, nh);
    mem_copy(vpx_sl(py, VPX_BUF, 24, rl), vt_raw[s], rl);
    if nh > 0 {
        mem_copy(vpx_sl(py, VPX_BUF, 24 + pad, 21 * nh), imp_hint, 21 * nh);
    }
    imp_px_cg_put(vpx_sl(py, VPX_BUF, 24 + pad + 21 * nh, PX_CGB));
    let logged = 0;
    if vpx_d3 == 1 {
        logged = vpx_d3_put(d, pd, vt_num[s], py, pn);
    } else {
        logged = sf_ml_op(4, d, pd, vt_num[s], py, pn);
    }
    if logged == 0 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
        return 0;
    }
    vpx_gen_set(g);
    imp_px_pgen = g;
    mem_copy(bufaddr(vpx_hd), d, 32);
    mem_copy(bufaddr(imp_px_pdig), d, 32);
    imp_px_pub = 1;
    vpx_hands = wadd(vpx_hands, 1);
    if early == 1 {
        vpx_early = wadd(vpx_early, 1);
    }
    return 1;
}

// Hands the block of digest d (vpx_hand) when the validator holds it.
@span(d, 32) fn vpx_want(d: u64, early: u64) -> u64 {
    if imp_px_w == 0 || imp_px_vpx == 0 {
        return 0;
    }
    let s = vt_find(d);
    if s == VT_NONE {
        return 0;
    }
    return vpx_hand(s, early);
}

// n bytes at src into the ring at position p (vpx_get's inverse).
@span(src, n) fn vpx_put(p: u64, src: u64, n: u64) -> u64 {
    let o = p % VPX_LOG;
    let a = n;
    if a > VPX_LOG - o {
        a = VPX_LOG - o;
    }
    mem_copy(vpx_sl(vpx_logp(), VPX_LOG, o, a), src, a);
    if a < n {
        mem_copy(vpx_logp(), vpx_sl(src, n, a, n - a), n - a);
    }
    return 0;
}

// Over disk3: a block entry (op 4, payload py of pn bytes) logged to the
// ring as state_full.tl's sf_ml_put1 logs it; 1 logged, 0 when the
// workers are a ring behind.
@span(d, 32, pd, 32, py, pn) fn vpx_d3_put(d: u64, pd: u64, num: u64, py: u64, pn: u64) -> u64 {
    let c = vpx_ctlp();
    let wl = vpx_ld64(c, 512, 0);
    let lo = wl;
    let w = 0;
    while w < vpx_n && w < 64 fuel 64 {
        let x = vpx_ld64(c, 512, 8 + w);
        if x < lo {
            lo = x;
        }
        w = w + 1;
    }
    let len = wadd(VPX_HDR, pn);
    if wadd(wsub(wl, lo), len) > VPX_LOG {
        return 0;
    }
    let e = vpx_ehp();
    vpx_st64(e, VPX_HDR / 8, 0, len);
    vpx_st64(e, VPX_HDR / 8, 1, 4);
    mem_copy(vpx_sl(e, VPX_HDR, 16, 32), d, 32);
    mem_copy(vpx_sl(e, VPX_HDR, 48, 32), pd, 32);
    vpx_st64(e, VPX_HDR / 8, 10, num);
    vpx_put(wl, e, VPX_HDR);
    vpx_put(wadd(wl, VPX_HDR), py, pn);
    vpx_st64(c, 512, 0, wadd(wl, len));
    return 1;
}

// ---- worker ----

// Over disk3: the hand the verifier posted for generation g (node/import.tl
// imp_pw_put), or 0: none (refused), a later generation posted (this block
// never reached its import), or, for a build (b 1), the build left.
@grant(wmbox) fn vpx_d3_wait(g: u64, b: u64) -> u64 {
    let s = vpx_slots();
    let i = 0;
    while 1 fuel 18446744073709551615 {
        let hg = vpx_ld64(s, 512, PX_D3H_OFF / 8);
        if hg == g {
            let id = vpx_ld64(s, 512, PX_D3H_OFF / 8 + 1);
            if vpx_ld64(s, 512, PX_D3H_OFF / 8) == g {
                return id;
            }
        } else if hg > g {
            return 0;
        }
        if b == 1 && imp_wm_box != 0 && vpx_ld64(vpx_boxp(), 512, 2) == g {
            return 0;
        }
        i = wadd(i, 1);
        if i < 64 {
            nd_yield();
        } else {
            if (i & 4095) == 0 && nd_getppid() != vpx_ppid {
                vpx_exit(0);
            }
            vpx_nap(20);
        }
    }
    return 0;
}

// n bytes of the ring at position p into dst.
@span(dst, n) fn vpx_get(p: u64, dst: u64, n: u64) -> u64 {
    let o = p % VPX_LOG;
    let a = n;
    if a > VPX_LOG - o {
        a = VPX_LOG - o;
    }
    mem_copy(dst, vpx_sl(vpx_logp(), VPX_LOG, o, a), a);
    if a < n {
        mem_copy(vpx_sl(dst, n, a, n - a), vpx_logp(), n - a);
    }
    return 0;
}

// A sealed overlay of the verifier's: the same overlay here; 0 done.
fn vpx_w_seal(wn: u64) -> u64 {
    let e = vpx_ehp();
    if vtx_ovl_open(vpx_at(e, VPX_HDR, 48)) != IfRes.Ok {
        return 1;
    }
    if vpl_state_begin_block(vpx_ld64(e, VPX_HDR / 8, 10), 0) != IfRes.Ok {
        vtx_ovl_drop(0);
        return 1;
    }
    if ovl_load(vpx_bufp(), wn) != IfRes.Ok || vtx_ovl_seal(vpx_at(e, VPX_HDR, 16)) != IfRes.Ok {
        vtx_ovl_drop(0);
        return 1;
    }
    state_par_settle();
    return 0;
}

// Its part of a handed block: 0 done, 1 stopped short.
@run(report) @grant(decode) fn vpx_w_exec(w: u64) -> u64 {
    let p = vpx_bufp();
    let rl = vpx_ld64(p, VPX_BUF / 8, 1);
    let nh = vpx_ld64(p, VPX_BUF / 8, 2);
    if rl > VPX_BUF || nh > IMP_MAX_TX {
        return 1;                // not an entry vpx_hand wrote (24 + rl + hints <= VPX_BUF)
    }
    let pad = (rl + 7) / 8 * 8;
    if vpx_d3 == 0 && vtx_ovl_open(vpx_at(vpx_ehp(), VPX_HDR, 48)) != IfRes.Ok && (imp_px_vcan == 0 || vtx_ovl_open(0) != IfRes.Ok) {
        return 1;
    }
    if vt_decode(vpx_at(p, VPX_BUF, 24), rl) != 0 {
        if vpx_d3 == 0 {
            vtx_ovl_drop(0);
        }
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == vpx_txs() {
        mem_copy(imp_hint, vpx_sl(p, VPX_BUF, 24 + pad, 21 * nh), 21 * nh);
        imp_hint_n = nh;
    }
    if 24 + pad + 21 * nh + PX_CGB <= VPX_BUF {
        imp_px_cg_get(vpx_sl(p, VPX_BUF, 24 + pad + 21 * nh, PX_CGB));   // the hander's hot contracts
    }
    let i = 0;
    while i < 256 fuel 256 {
        if_bh_num[i] = 0;
        i = i + 1;
    }
    let j = 0;
    if imp_px_ht != 0 {
        let ht = vpx_htp();
        while j < PX_HTN fuel PX_HTN {
            vpx_st64(ht, PX_HTN, j, 0);
            j = j + 1;
        }
    }
    j = 0;
    while j < PX_MAXW fuel PX_MAXW {
        imp_px_cnt[j] = 0;
        j = j + 1;
    }
    if vpx_d3 == 1 && vpx_w_base(vpx_ld64(p, VPX_BUF / 8, 0), 0) == 0 {
        return 1;
    }
    let rd = imp_root_deferred;
    imp_root_deferred = 1;           // no parent root check: a worker has no tries
    imp_build = 0;
    let e = imp_execute(0);
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        trie_root(bufaddr(vpl_root_out));
        imp_trie_open = 0;
    }
    if vpx_w_drop() == 1 && e == ImpErr.UnavPxw {
        return 0;
    }
    return 1;
}

// Over disk3, before the block runs: the hand its import posted for
// generation g taken and a block opened on its base (b 1: a build); 1, or
// 0 (its share dropped). Elsewhere 1: the mirror's overlay is open already.
@grant(wmbox) fn vpx_w_base(g: u64, b: u64) -> u64 {
    if vpx_d3 == 0 {
        return 1;
    }
    let id = vpx_d3_wait(g, b);
    if id == 0 {
        return 0;
    }
    return state_pw_begin(id);
}

// After it: the block dropped (over disk3 its base too); 1 when its
// records stand (disk3: the hand held to the end).
fn vpx_w_drop() -> u64 {
    if vpx_d3 == 1 {
        return state_pw_end();
    }
    vtx_ovl_drop(0);
    state_par_settle();
    return 1;
}

// vpx_w_build's decode of the warm build's payload, under the decode
// effect's grant (vpx_w_build holds wmbox's).
@grant(decode) fn vpx_w_decode(p: u64, n: u64) -> u64 {
    return vt_decode(p, n);
}

// Its part of a warm build (imp_wm_pay): 0 done, 1 stopped short.
@run(report) @grant(wmbox) fn vpx_w_build(w: u64) -> u64 {
    let t0 = imp_now_us();
    let p = vpx_wpayp();
    let g = vpx_ld64(p, WM_PAY / 8, 0);
    let rl = vpx_ld64(p, WM_PAY / 8, 1);
    let nh = vpx_ld64(p, WM_PAY / 8, 2);
    if rl > WM_PAY || nh > IMP_MAX_TX {
        return 1;                // not a payload node/import.tl's imp_wm_hand wrote
    }
    let pad = (rl + 7) / 8 * 8;
    if vpx_d3 == 0 && vtx_ovl_open(vpx_at(p, WM_PAY, 40)) != IfRes.Ok {
        return 1;
    }
    if vpx_w_decode(vpx_at(p, WM_PAY, WM_RAW), rl) != 0 {
        if vpx_d3 == 0 {
            vtx_ovl_drop(0);
        }
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == vpx_txs() {
        mem_copy(imp_hint, vpx_sl(p, WM_PAY, WM_RAW + pad, 21 * nh), 21 * nh);
        imp_hint_n = nh;
    }
    if WM_RAW + pad + 21 * nh + PX_CGB <= WM_PAY {
        imp_px_cg_get(vpx_sl(p, WM_PAY, WM_RAW + pad + 21 * nh, PX_CGB));   // the builder's hot contracts
    }
    let i = 0;
    while i < 256 fuel 256 {
        if_bh_num[i] = 0;
        i = i + 1;
    }
    let j = 0;
    if imp_px_ht != 0 {
        let ht = vpx_htp();
        while j < PX_HTN fuel PX_HTN {
            vpx_st64(ht, PX_HTN, j, 0);
            j = j + 1;
        }
    }
    j = 0;
    while j < PX_MAXW fuel PX_MAXW {
        imp_px_cnt[j] = 0;
        j = j + 1;
    }
    if vpx_d3 == 1 && vpx_w_base(g, 1) == 0 {
        return 1;
    }
    let rd = imp_root_deferred;
    imp_root_deferred = 1;
    imp_build = 1;
    imp_b_skip = 1;
    imp_b_deadline = 0;
    imp_b_maxtx = 0;
    imp_b_defer = vpx_ld64(p, WM_PAY / 8, 3);
    imp_b_preal = 0;
    if vpx_ld64(p, WM_PAY / 8, 4) == 1 {
        imp_b_preal = vpx_at(p, WM_PAY, 72);
    }
    imp_wm_cur = g;
    let t1 = imp_now_us();
    let e = imp_execute(0);
    imp_wm_cur = 0;
    if w < PX_MAXW {
        // worker w's timings at imp_wm_box + 1024 + 32 w (word 128 + 4 w)
        let bx = vpx_boxp();
        let q = 128 + 4 * w;
        vpx_st64(bx, 512, q, wsub(wadd(vpx_ld64(bx, 512, q), t0), vpx_ld64(bx, 512, 3)));
        vpx_st64(bx, 512, q + 1, wadd(vpx_ld64(bx, 512, q + 1), wsub(t1, t0)));
        vpx_st64(bx, 512, q + 2, wadd(vpx_ld64(bx, 512, q + 2), wsub(imp_now_us(), t1)));
        vpx_st64(bx, 512, q + 3, wadd(vpx_ld64(bx, 512, q + 3), 1));
    }
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_defer = 0;
    imp_b_preal = 0;
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        trie_root(bufaddr(vpl_root_out));
        imp_trie_open = 0;
    }
    if vpx_w_drop() == 1 && e == ImpErr.UnavPxw {
        return 0;
    }
    return 1;
}

// A worker's poll of the mailbox's build generation: compared with the
// one it saw (vpx_bfork, read before the fork, then each build it took),
// never taken as seen without a build.
@grant(wmbox) fn vpx_bpoll(bseen: u64) -> u64 {
    if imp_wm_box != 0 {
        return vpx_ld64(vpx_boxp(), 512, 1);
    }
    return bseen;
}

fn vpx_worker(w: u64, armed: PdArmed) -> u64 {
    if vpx_d3 == 1 {
        state_pw_claim(w, 0);        // its reader slot, armed before the fork (vpx_start)
    }
    if_txquiet = 1;
    if_nohist = 1;                   // no RPC here: no older blocks' proofs to file
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_role = w + 1;
    imp_px_pool = 0;
    vpx_rd = 0;
    vpx_stale = 0;
    let bseen = vpx_bfork;
    let idle = 0;
    while 1 fuel 18446744073709551615 {
        // the build's generation before the ring's level: a builder posts
        // after the seal of its parent is in the ring
        let bg = vpx_bpoll(bseen);
        let wl = vpx_ld64(vpx_ctlp(), 512, 0);
        if wl == vpx_rd && bg != bseen {
            // a warm build, once the mirror is replayed (its parent's seal
            // is ahead of it there)
            idle = 0;
            bseen = bg;
            imp_px_beat(w);          // node/import.tl: the committer's wait sees progress
            let f = 1;
            if vpx_stale == 0 && imp_px_vcan == 0 {
                f = vpx_w_build(w);
            }
            vpx_done_st(w, wadd(wmul(2, bseen), f));
            continue;
        }
        if wl == vpx_rd {
            idle = wadd(idle, 1);
            if idle < 64 {
                nd_yield();
            } else {
                if (idle & 4095) == 0 && nd_getppid() != vpx_ppid {
                    vpx_exit(0);
                }
                vpx_nap(50);
            }
            continue;
        }
        idle = 0;
        let eh = vpx_ehp();
        vpx_get(vpx_rd, eh, VPX_HDR);
        let len = vpx_ld64(eh, VPX_HDR / 8, 0);
        let op = vpx_ld64(eh, VPX_HDR / 8, 1);
        if len < VPX_HDR {
            vpx_exit(9);
            return 0;                // not reached: exit(2) does not return
        }
        let pn = len - VPX_HDR;
        if pn > VPX_BUF {
            vpx_exit(9);
            return 0;
        }
        if pn > 0 {
            vpx_get(wadd(vpx_rd, VPX_HDR), vpx_bufp(), pn);
        }
        if op == 1 {
            // TL_VPX_CANARY=1 (tests): the seals are skipped, the worker
            // staying on its old state
            if vpx_stale == 0 && imp_px_vcan == 0 && vpx_w_seal(pn) != 0 {
                vpx_stale = 1;
            }
        } else if op == 2 && imp_px_vcan == 0 {
            if vpx_stale == 0 {
                if vtx_ovl_commit(vpx_at(eh, VPX_HDR, 16)) != IfRes.Ok {
                    vpx_stale = 1;
                }
                state_par_settle();
            }
        } else if op == 3 && imp_px_vcan == 0 {
            if vpx_stale == 0 {
                if vtx_ovl_drop(vpx_at(eh, VPX_HDR, 16)) != IfRes.Ok {
                    vpx_stale = 1;
                }
                state_par_settle();
            }
        } else if op == 4 {
            let g = vpx_ld64(vpx_bufp(), VPX_BUF / 8, 0);
            let f = 1;
            if vpx_stale == 0 {
                f = vpx_w_exec(w);
            }
            vpx_done_st(w, wadd(wmul(2, g), f));
        }
        vpx_rd = wadd(vpx_rd, len);
        vpx_st64(vpx_ctlp(), 512, 8 + w, vpx_rd);
        imp_px_beat(w);
    }
    return 0;
}

// ---- calls into files not checked yet ----
@trusted("the state front's state_begin_block with parent root 0 (none), which its @span(parent_root32, 32) cannot state") fn vpl_state_begin_block(number: BlockNum, parent_root32: u64) -> u64 { return state_begin_block(number, parent_root32); }
fn vpl_imp_px_pdone(w: u64) -> u64 { return imp_px_pdone(w); }
fn vpl_imp_px_hot(txs: u64, n: u64) -> u64 { return imp_px_hot(txs, n); }
fn vpl_imp_pw_veto() -> u64 { return imp_pw_veto(); }
fn vpl_imp_pw_release(g: u64) -> u64 { return imp_pw_release(g); }

unitless vpx_sl.off "a byte offset in a span, kept u64: callers pass 24 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
unitless vpl_state_begin_block.parent_root32 "the parent state root, kept u64: callers pass 0 (none) and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
