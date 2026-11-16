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

const VPX_LOG = 536870912;       // mirror ring bytes (shared, touched as used)
const VPX_BUF = 268435456;       // an entry's payload scratch
const VPX_WAIT_MS = 400;         // the block handed before must be done by then
const VPX_HDR = 88;              // state_full.tl SF_MLE
var vpx_ppid: u64;               // the validator's pid: the workers die with it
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
// Counters (val_glue's stats line).
var vpx_forks: u64;
var vpx_hands: u64;
var vpx_early: u64;              // handed from node_block
var vpx_waits: u64;              // hands that waited for the block before
var vpx_restarts: u64;
var vpx_r_bad: u64;              // of those, the mirror missed an operation

fn vpx_mmap_shared(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}

fn vpx_nap(us: u64) -> u64 {
    store64(bufaddr(vpx_ts), 0);
    store64(bufaddr(vpx_ts) + 8, us * 1000);
    syscall6(35, bufaddr(vpx_ts), 0, 0, 0, 0, 0);
    return 0;
}

fn vpx_done_w(w: u64) -> u64 {
    return imp_px_slots() + PX_DONE_OFF + 8 * w;
}

// The mappings, once at start-up (with TL_PAR, unless TL_VPX=0): nothing
// is allocated while the validator runs.
fn vpx_init() -> u64 {
    if imp_px_w == 0 || imp_px_mem == 0 || imp_px_vpx == 0 || vpx_ctl != 0 {
        return 0;
    }
    vpx_ctl = vpx_mmap_shared(4096);
    vpx_log = vpx_mmap_shared(VPX_LOG);
    vpx_pay = mmap(VPX_BUF);
    vpx_buf = mmap(VPX_BUF);
    vpx_eh = arena_alloc(VPX_HDR);
    ovl_mirror_init();
    if vpx_ctl == 0 || vpx_log == 0 {
        imp_px_vpx = 0;
    }
    if imp_wm == 1 && imp_px_vpx == 1 {
        // warm builds' mailbox (node/import.tl imp_wm_hand)
        imp_wm_box = vpx_mmap_shared(4096);
        imp_wm_pay = vpx_mmap_shared(WM_PAY);
        if imp_wm_box == 0 || imp_wm_pay == 0 {
            imp_wm_box = 0;
        }
    }
    return 0;
}

// The generation counter, shared with warm builders (imp_wm_box word 0).
fn vpx_gen_sync() -> u64 {
    if imp_wm_box != 0 {
        vpx_gen = load64(imp_wm_box);
    }
    return vpx_gen;
}

fn vpx_gen_set(g: u64) -> u64 {
    vpx_gen = g;
    if imp_wm_box != 0 {
        store64(imp_wm_box, g);
    }
    return 0;
}

// 1 while this verifier's forked speculative builder may run a warm build
// on the workers: no block is handed to them meanwhile.
// Another forked builder's state word (node/val_glue.tl vg_ml_*, TL_MP's
// next lane): 1 while it builds; 0 none.
var vpx_wm_oth: u64;

fn vpx_wm_busy() -> u64 {
    if imp_wm_box != 0 && vpx_wm_oth != 0 && load64(vpx_wm_oth) == 1 {
        return 1;
    }
    if imp_wm_box == 0 || pr_fx_pid == 0 || pr_fx == 0 {
        return 0;
    }
    if load64(pr_fx + 8) == 1 {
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
    if vpx_on == 1 && ovl_mirror_bad() == 1 {
        vpx_stop();
        vpx_restarts = vpx_restarts + 1;
        vpx_r_bad = vpx_r_bad + 1;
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
            syscall6(62, pid, 9, 0, 0, 0, 0);
            while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            imp_px_pid[w] = 0;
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
fn vpx_start() -> u64 {
    if imp_px_w == 0 || imp_px_mem == 0 || imp_px_vpx == 0 || vpx_ctl == 0 {
        return 0;
    }
    vpx_n = imp_px_w;
    vpx_gen_sync();
    let i = 0;
    while i < 512 fuel 512 {
        store64(vpx_ctl + 8 * i, 0);
        i = i + 1;
    }
    let w = 0;
    while w < vpx_n fuel 64 {
        store64(vpx_done_w(w), 2 * vpx_gen);
        w = w + 1;
    }
    imp_px_pgen = vpx_gen;
    imp_px_kmem = 0;                 // no sharded commit
    flush();
    vpx_ppid = syscall6(39, 0, 0, 0, 0, 0, 0);
    w = 0;
    while w < vpx_n fuel 64 {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            imp_pdeath(vpx_ppid);
            vpx_worker(w);
        }
        if slt(pid, 0) == 1 {
            break;
        }
        imp_px_pid[w] = pid;
        w = w + 1;
    }
    vpx_forks = vpx_forks + 1;
    if w < vpx_n {
        vpx_n = w;
        vpx_stop();
        imp_px_vpx = 0;
        return 0;
    }
    ovl_mirror(vpx_log, VPX_LOG, vpx_ctl, vpx_ctl + 64, vpx_n);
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
        if imp_px_pdone(w) == 1 {
            if imp_px_bad == 1 && imp_px_pid[w] == 0 {
                return 0;
            }
            w = w + 1;
            continue;
        }
        if waited == 0 {
            waited = 1;
            vpx_waits = vpx_waits + 1;
        }
        i = i + 1;
        if (i & 63) == 0 {
            if imp_now_ms() > t0 + VPX_WAIT_MS {
                return 0;
            }
            vpx_nap(50);
        } else {
            syscall6(24, 0, 0, 0, 0, 0, 0);
        }
    }
    imp_px_bad = 0;
    return 1;
}

// Hands block slot s (its parent the committed head or a kept overlay, at
// least TL_PAR_MIN transactions) to the workers; 1 handed (now or before).
// early 1: from node_block.
fn vpx_hand(s: u64, early: u64) -> u64 {
    if imp_px_w == 0 || imp_px_vpx == 0 || vpx_ctl == 0 || s == VT_NONE {
        return 0;
    }
    if vpx_wm_busy() == 1 {
        return 0;                // the speculative builder has the workers
    }
    vpx_gen_sync();
    let d = vt_dig + s * 32;
    if vpx_on == 1 && imp_px_pub == 1 && mem_eq(d, bufaddr(vpx_hd), 32) == 1 {
        return 1;
    }
    if vt_st[s] != VT_HAVE || ovl_has(d) == 1 {
        return 0;
    }
    let pd = vt_par + s * 32;
    if (vt_have_tip == 0 || mem_eq(pd, vt_tip, 32) == 0) && ovl_has(pd) == 0 {
        return 0;
    }
    if vt_decode(vt_raw[s], vt_len[s]) != 0 {
        return 0;
    }
    let n = pl[fld(0, B_TXS)];
    if n < imp_px_min || n > IMP_MAX_TX || n == 0 {
        return 0;
    }
    let hot = imp_px_hot(fld(0, B_TXS), n);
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
    if vpx_on == 1 && ovl_mirror_bad() == 1 {
        vpx_stop();
        vpx_restarts = vpx_restarts + 1;
        vpx_r_bad = vpx_r_bad + 1;
    }
    if vpx_on == 1 && vpx_idle() == 0 {
        vpx_stop();
        vpx_restarts = vpx_restarts + 1;
    }
    if vpx_on == 0 && vpx_start() == 0 {
        return 0;
    }
    // the hints, as vt_apply would make them (kept for it: vt_hint_d)
    if vt_decode(vt_raw[s], vt_len[s]) != 0 {
        return 0;
    }
    imp_hint_n = 0;
    vt_mempool_hints(fld(0, 0));
    let nh = 0;
    if imp_hint_n == n {
        nh = n;
    }
    let k = 0;
    while k < n fuel IMP_MAX_TX {
        let h = imp_px_mem + PX_HDR * k;
        store64(h, 0);
        store64(h + 24, 0);
        store64(h + 48, 0);
        store64(h + 56, 0);
        store64(h + 64, 0);
        k = k + 1;
    }
    let rl = vt_len[s];
    let pad = (rl + 7) / 8 * 8;
    let pn = 24 + pad + 21 * nh;
    if pn > VPX_BUF {
        return 0;
    }
    let g = vpx_gen + 1;
    store64(vpx_pay, g);
    store64(vpx_pay + 8, rl);
    store64(vpx_pay + 16, nh);
    mem_copy(vpx_pay + 24, vt_raw[s], rl);
    if nh > 0 {
        mem_copy(vpx_pay + 24 + pad, imp_hint, 21 * nh);
    }
    if sf_ml_op(4, d, pd, vt_num[s], vpx_pay, pn) == 0 {
        vpx_stop();
        vpx_restarts = vpx_restarts + 1;
        return 0;
    }
    vpx_gen_set(g);
    imp_px_pgen = g;
    mem_copy(bufaddr(vpx_hd), d, 32);
    mem_copy(bufaddr(imp_px_pdig), d, 32);
    imp_px_pub = 1;
    vpx_hands = vpx_hands + 1;
    if early == 1 {
        vpx_early = vpx_early + 1;
    }
    return 1;
}

// Hands the block of digest d (vpx_hand) when the validator holds it.
fn vpx_want(d: u64, early: u64) -> u64 {
    if imp_px_w == 0 || imp_px_vpx == 0 {
        return 0;
    }
    let s = vt_find(d);
    if s == VT_NONE {
        return 0;
    }
    return vpx_hand(s, early);
}

// ---- worker ----

// n bytes of the ring at position p into dst.
fn vpx_get(p: u64, dst: u64, n: u64) -> u64 {
    let o = p % VPX_LOG;
    let a = n;
    if o + a > VPX_LOG {
        a = VPX_LOG - o;
    }
    mem_copy(dst, vpx_log + o, a);
    if a < n {
        mem_copy(dst + a, vpx_log, n - a);
    }
    return 0;
}

// A sealed overlay of the verifier's: the same overlay here; 0 done.
fn vpx_w_seal(wn: u64) -> u64 {
    let e = vpx_eh;
    if ovl_open(e + 48) != IF_OK {
        return 1;
    }
    if state_begin_block(load64(e + 80), 0) != IF_OK {
        ovl_drop(0);
        return 1;
    }
    if ovl_load(vpx_buf, wn) != IF_OK || ovl_seal(e + 16) != IF_OK {
        ovl_drop(0);
        return 1;
    }
    state_par_settle();
    return 0;
}

// Its part of a handed block: 0 done, 1 stopped short.
fn vpx_w_exec(w: u64) -> u64 {
    let p = vpx_buf;
    let rl = load64(p + 8);
    let nh = load64(p + 16);
    let pad = (rl + 7) / 8 * 8;
    if ovl_open(vpx_eh + 48) != IF_OK && (imp_px_vcan == 0 || ovl_open(0) != IF_OK) {
        return 1;
    }
    if vt_decode(p + 24, rl) != 0 {
        ovl_drop(0);
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == pl[fld(0, B_TXS)] {
        mem_copy(imp_hint, p + 24 + pad, 21 * nh);
        imp_hint_n = nh;
    }
    let i = 0;
    while i < 256 fuel 256 {
        if_bh_num[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < PX_HTN && imp_px_ht != 0 fuel PX_HTN {
        store64(imp_px_ht + 8 * j, 0);
        j = j + 1;
    }
    j = 0;
    while j < PX_MAXW fuel PX_MAXW {
        imp_px_cnt[j] = 0;
        j = j + 1;
    }
    let rd = imp_root_deferred;
    imp_root_deferred = 1;           // no parent root check: a worker has no tries
    imp_build = 0;
    let e = imp_execute(0);
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        trie_root(imp_tmp);
        imp_trie_open = 0;
    }
    ovl_drop(0);
    state_par_settle();
    if e == U_PXW {
        return 0;
    }
    return 1;
}

// Its part of a warm build (imp_wm_pay): 0 done, 1 stopped short.
fn vpx_w_build(w: u64) -> u64 {
    let t0 = imp_now_us();
    let p = imp_wm_pay;
    let g = load64(p);
    let rl = load64(p + 8);
    let nh = load64(p + 16);
    let pad = (rl + 7) / 8 * 8;
    if ovl_open(p + 40) != IF_OK {
        return 1;
    }
    if vt_decode(p + WM_RAW, rl) != 0 {
        ovl_drop(0);
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == pl[fld(0, B_TXS)] {
        mem_copy(imp_hint, p + WM_RAW + pad, 21 * nh);
        imp_hint_n = nh;
    }
    let i = 0;
    while i < 256 fuel 256 {
        if_bh_num[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < PX_HTN && imp_px_ht != 0 fuel PX_HTN {
        store64(imp_px_ht + 8 * j, 0);
        j = j + 1;
    }
    j = 0;
    while j < PX_MAXW fuel PX_MAXW {
        imp_px_cnt[j] = 0;
        j = j + 1;
    }
    let rd = imp_root_deferred;
    imp_root_deferred = 1;
    imp_build = 1;
    imp_b_skip = 1;
    imp_b_deadline = 0;
    imp_b_maxtx = 0;
    imp_b_defer = load64(p + 24);
    imp_b_preal = 0;
    if load64(p + 32) == 1 {
        imp_b_preal = p + 72;
    }
    imp_wm_cur = g;
    let t1 = imp_now_us();
    let e = imp_execute(0);
    imp_wm_cur = 0;
    if w < PX_MAXW {
        let q = imp_wm_box + 1024 + 32 * w;
        store64(q, load64(q) + t0 - load64(imp_wm_box + 24));
        store64(q + 8, load64(q + 8) + t1 - t0);
        store64(q + 16, load64(q + 16) + imp_now_us() - t1);
        store64(q + 24, load64(q + 24) + 1);
    }
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_defer = 0;
    imp_b_preal = 0;
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        trie_root(imp_tmp);
        imp_trie_open = 0;
    }
    ovl_drop(0);
    state_par_settle();
    if e == U_PXW {
        return 0;
    }
    return 1;
}

fn vpx_worker(w: u64) -> u64 {
    if_txquiet = 1;
    ovl_mirror(0, 0, 0, 0, 0);
    imp_px_role = w + 1;
    imp_px_pool = 0;
    vpx_rd = 0;
    vpx_stale = 0;
    let bseen = 0;
    if imp_wm_box != 0 {
        bseen = load64(imp_wm_box + 8);
    }
    let idle = 0;
    while 1 fuel 18446744073709551615 {
        // the build's generation before the ring's level: a builder posts
        // after the seal of its parent is in the ring
        let bg = bseen;
        if imp_wm_box != 0 {
            bg = load64(imp_wm_box + 8);
        }
        let wl = load64(vpx_ctl);
        if wl == vpx_rd && bg != bseen {
            // a warm build, once the mirror is replayed (its parent's seal
            // is ahead of it there)
            idle = 0;
            bseen = bg;
            let f = 1;
            if vpx_stale == 0 && imp_px_vcan == 0 {
                f = vpx_w_build(w);
            }
            store64(vpx_done_w(w), 2 * bseen + f);
            continue;
        }
        if wl == vpx_rd {
            idle = idle + 1;
            if idle < 64 {
                syscall6(24, 0, 0, 0, 0, 0, 0);
            } else {
                if (idle & 4095) == 0 && syscall6(110, 0, 0, 0, 0, 0, 0) != vpx_ppid {
                    syscall6(60, 0, 0, 0, 0, 0, 0);
                }
                vpx_nap(50);
            }
            continue;
        }
        idle = 0;
        vpx_get(vpx_rd, vpx_eh, VPX_HDR);
        let len = load64(vpx_eh);
        let op = load64(vpx_eh + 8);
        if len < VPX_HDR || len - VPX_HDR > VPX_BUF {
            syscall6(60, 9, 0, 0, 0, 0, 0);
        }
        let pn = len - VPX_HDR;
        if pn > 0 {
            vpx_get(vpx_rd + VPX_HDR, vpx_buf, pn);
        }
        if op == 1 {
            // TL_VPX_CANARY=1 (tests): the seals are skipped, the worker
            // staying on its old state
            if vpx_stale == 0 && imp_px_vcan == 0 && vpx_w_seal(pn) != 0 {
                vpx_stale = 1;
            }
        } else if op == 2 && imp_px_vcan == 0 {
            if vpx_stale == 0 {
                if ovl_commit(vpx_eh + 16) != IF_OK {
                    vpx_stale = 1;
                }
                state_par_settle();
            }
        } else if op == 3 && imp_px_vcan == 0 {
            if vpx_stale == 0 {
                if ovl_drop(vpx_eh + 16) != IF_OK {
                    vpx_stale = 1;
                }
                state_par_settle();
            }
        } else if op == 4 {
            let g = load64(vpx_buf);
            let f = 1;
            if vpx_stale == 0 {
                f = vpx_w_exec(w);
            }
            store64(vpx_done_w(w), 2 * g + f);
        }
        vpx_rd = vpx_rd + len;
        store64(vpx_ctl + 64 + 8 * w, vpx_rd);
    }
    return 0;
}

@legacy;
