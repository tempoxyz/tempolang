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

// ---- checked access: the mappings' spans, the raw syscalls ----

@trusted("vpx_ctl is 0 or the 4096-byte shared control page vpx_init maps with vpx_mmap_shared (its only assignment; never unmapped); halts on 0") @span(return, 4096) fn vpx_ctlp() -> u64 {
    if vpx_ctl == 0 { rt_fatal(70); return 0; }
    return vpx_ctl;
}
@trusted("vpx_log is 0 or the VPX_LOG-byte shared ring vpx_init maps with vpx_mmap_shared (its only assignment; never unmapped); halts on 0") @span(return, VPX_LOG) fn vpx_logp() -> u64 {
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
@trusted("imp_wm_box is 0 or the 4096-byte shared mailbox vpx_init maps with vpx_mmap_shared (its only nonzero assignment; never unmapped); halts on 0") @span(return, 4096) fn vpx_boxp() -> u64 {
    if imp_wm_box == 0 { rt_fatal(70); return 0; }
    return imp_wm_box;
}
@trusted("imp_wm_pay is the WM_PAY-byte shared payload vpx_init maps with vpx_mmap_shared (its only assignment; imp_wm_box stays 0 unless both mapped; never unmapped); halts on 0") @span(return, WM_PAY) fn vpx_wpayp() -> u64 {
    if imp_wm_pay == 0 { rt_fatal(70); return 0; }
    return imp_wm_pay;
}
@trusted("pr_fx is 0 or the PR_FX_SZ-byte shared mapping node/propose.tl's pr_fork made (its only assignment, never unmapped); halts on 0") @span(return, PR_FX_SZ) fn vpx_fxp() -> u64 {
    if pr_fx == 0 { rt_fatal(70); return 0; }
    return pr_fx;
}
@trusted("imp_px_mem is 0 or the shared mapping of PX_HDR * IMP_MAX_TX + imp_px_w * PX_WREG + 4096 bytes node/import.tl's imp_px_init (or imp_px_own) maps, never unmapped while it holds it with imp_px_w != 0; its first PX_HDR * IMP_MAX_TX bytes are the transaction headers; halts on 0") @span(return, PX_HDR * IMP_MAX_TX) fn vpx_hdrs() -> u64 {
    if imp_px_mem == 0 || imp_px_w == 0 { rt_fatal(70); return 0; }
    return imp_px_mem;
}
@trusted("imp_px_mem as for vpx_hdrs: node/import.tl's imp_px_slots() is its last 4096-byte page (past the headers and the imp_px_w worker regions); halts on 0") @span(return, 4096) fn vpx_slots() -> u64 {
    if imp_px_mem == 0 || imp_px_w == 0 { rt_fatal(70); return 0; }
    return imp_px_slots();
}
@trusted("imp_px_ht is 0 or the 8 * PX_HTN-byte private mapping node/import.tl's imp_px_init made (its only assignment, never unmapped); halts on 0") @span(return, PX_HTN * 8) fn vpx_htp() -> u64 {
    if imp_px_ht == 0 { rt_fatal(70); return 0; }
    return imp_px_ht;
}
@trusted("vt_dig is the VT_N * 32-byte arena block node/voter.tl's vt_init allocated (its only assignment; the arena never frees); halts on 0 and on s >= VT_N") @span(return, 32) fn vpx_vdig(s: u64) -> u64 {
    if vt_dig == 0 || s >= VT_N { rt_fatal(70); return 0; }
    return vt_dig + s * 32;
}
@trusted("vt_par is the VT_N * 32-byte arena block node/voter.tl's vt_init allocated (its only assignment; the arena never frees); halts on 0 and on s >= VT_N") @span(return, 32) fn vpx_vpar(s: u64) -> u64 {
    if vt_par == 0 || s >= VT_N { rt_fatal(70); return 0; }
    return vt_par + s * 32;
}
// lib/mem.tl's span accessors, here for the builds that do not link it
// (scripts/node-build/build.sh)
@trusted("raw load; @pre and a halting check keep word i inside the n-word span") @span(base, n * 8) @pre(i < n) fn vpx_ld64(base: u64, n: u64, i: u64) -> u64 {
    if i >= n { rt_fatal(70); return 0; }
    return load64(base + i * 8);
}
@trusted("raw store; @pre and a halting check keep word i inside the n-word span") @span(base, n * 8) @pre(i < n) fn vpx_st64(base: u64, n: u64, i: u64, v: u64) -> u64 {
    if i >= n { rt_fatal(70); return 0; }
    store64(base + i * 8, v);
    return 0;
}
@trusted("base maps n bytes (its declared span); off <= n and k <= n - off are checked (halts otherwise), so base + off maps k bytes") @span(base, n, return, k) fn vpx_sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off { rt_fatal(70); return 0; }
    return base + off;
}
@trusted("address inside a span of n bytes; @pre and a halting check keep i within it") @span(base, n) @pre(i <= n) fn vpx_at(base: u64, n: u64, i: u64) -> u64 {
    if i > n { rt_fatal(70); return 0; }
    return base + i;
}
@trusted("mmap (tl's builtin) of n private bytes, at start-up only (vpx_init)") fn vpx_mmap(n: u64) -> u64 { return mmap(n); }
@trusted("arena_alloc (tl's builtin) of n zeroed bytes, at start-up only (vpx_init)") fn vpx_alloc(n: u64) -> u64 { return arena_alloc(n); }
@trusted("getpid(2)") fn vpx_getpid() -> u64 { return syscall6(39, 0, 0, 0, 0, 0, 0); }
@trusted("getppid(2)") fn vpx_getppid() -> u64 { return syscall6(110, 0, 0, 0, 0, 0, 0); }
@trusted("fork(2): 0 in the child, the child's pid (or -errno) in the parent") fn vpx_fork() -> u64 { return syscall6(57, 0, 0, 0, 0, 0, 0); }
@trusted("exit(2) of this process with status c: does not return") fn vpx_exit(c: u64) -> u64 { return syscall6(60, c, 0, 0, 0, 0, 0); }
@trusted("sched_yield(2)") fn vpx_yield() -> u64 { return syscall6(24, 0, 0, 0, 0, 0, 0); }
@trusted("kill(2) SIGKILL to the worker pid, then wait4(2) for it, its status into the 16-byte imp_px_st, again while wait4 returns -EINTR") fn vpx_reap(pid: u64) -> u64 {
    syscall6(62, pid, 9, 0, 0, 0, 0);
    while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
    }
    return 0;
}

@trusted("mmap(2) of n read-write shared anonymous bytes (MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE); 0 when it fails") fn vpx_mmap_shared(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}

@trusted("nanosleep(2) of us microseconds (callers pass 50), its timespec the 16-byte vpx_ts") fn vpx_nap(us: u64) -> u64 {
    store64(bufaddr(vpx_ts), 0);
    store64(bufaddr(vpx_ts) + 8, us * 1000);
    syscall6(35, bufaddr(vpx_ts), 0, 0, 0, 0, 0);
    return 0;
}

// Worker w's done word (w < imp_px_w <= PX_MAXW).
fn vpx_done_st(w: u64, v: u64) -> u64 {
    if w >= PX_MAXW { rt_fatal(70); return 0; }
    return vpx_st64(vpx_slots(), 512, PX_DONE_OFF / 8 + w, v);
}

// The block's transaction count (pl[fld(0, B_TXS)]).
fn vpx_txs() -> u64 {
    let k = vpl_fld(0, B_TXS);
    if k >= POOL { rt_fatal(70); return 0; }
    return pl[k];
}

// The mappings, once at start-up (with TL_PAR, unless TL_VPX=0): nothing
// is allocated while the validator runs.
fn vpx_init() -> u64 {
    if imp_px_w == 0 || imp_px_mem == 0 || imp_px_vpx == 0 || vpx_ctl != 0 {
        return 0;
    }
    vpx_ctl = vpx_mmap_shared(4096);
    vpx_log = vpx_mmap_shared(VPX_LOG);
    vpx_pay = vpx_mmap(VPX_BUF);
    vpx_buf = vpx_mmap(VPX_BUF);
    vpx_eh = vpx_alloc(VPX_HDR);
    vpl_ovl_mirror_init();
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
        vpx_gen = vpx_ld64(vpx_boxp(), 512, 0);
    }
    return vpx_gen;
}

fn vpx_gen_set(g: u64) -> u64 {
    vpx_gen = g;
    if imp_wm_box != 0 {
        vpx_st64(vpx_boxp(), 512, 0, g);
    }
    return 0;
}

// 1 while this verifier's forked speculative builder may run a warm build
// on the workers: no block is handed to them meanwhile.
fn vpx_wm_busy() -> u64 {
    if imp_wm_box == 0 || pr_fx_pid == 0 || pr_fx == 0 {
        return 0;
    }
    if vpx_ld64(vpx_fxp(), PR_FX_SZ / 8, 1) == 1 {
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
            vpx_reap(pid);
            imp_px_pid[w] = 0;
        }
        w = w + 1;
    }
    vpl_ovl_mirror(0, 0, 0, 0, 0);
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
    vpx_ppid = vpx_getpid();
    w = 0;
    while w < vpx_n fuel 64 {
        let pid = vpx_fork();
        if pid == 0 {
            vpl_imp_pdeath(vpx_ppid);
            vpx_worker(w);
        }
        if slt(pid, 0) == 1 {
            break;
        }
        imp_px_pid[w] = pid;
        w = w + 1;
    }
    vpx_forks = wadd(vpx_forks, 1);
    if w < vpx_n {
        vpx_n = w;
        vpx_stop();
        imp_px_vpx = 0;
        return 0;
    }
    vpl_ovl_mirror(vpx_log, VPX_LOG, vpx_ctl, vpx_at(c, 4096, 64), vpx_n);
    imp_px_pool = 1;
    vpx_on = 1;
    return 1;
}

// 1 when every worker finished the block handed last, waiting at most
// VPX_WAIT_MS; 0 when one is still on it or died.
fn vpx_idle() -> u64 {
    imp_px_pgen = vpx_gen_sync();
    let t0 = vpl_imp_now_ms();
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
            if vpl_imp_now_ms() > wadd(t0, VPX_WAIT_MS) {
                return 0;
            }
            vpx_nap(50);
        } else {
            vpx_yield();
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
    if s >= VT_N {
        rt_fatal(70);            // not a slot (vt_st[s] traps)
        return 0;
    }
    let d = vpx_vdig(s);
    if vpx_on == 1 && imp_px_pub == 1 && mem_eq(d, bufaddr(vpx_hd), 32) == 1 {
        return 1;
    }
    if vt_st[s] != VT_HAVE || vpl_ovl_has(d) == 1 {
        return 0;
    }
    let pd = vpx_vpar(s);
    if (vt_have_tip == 0 || mem_eq(pd, vt_tip, 32) == 0) && vpl_ovl_has(pd) == 0 {
        return 0;
    }
    if vpl_vt_decode(vt_raw[s], vt_len[s]) != 0 {
        return 0;
    }
    let n = vpx_txs();
    if n < imp_px_min || n > IMP_MAX_TX || n == 0 {
        return 0;
    }
    let hot = vpl_imp_px_hot(vpl_fld(0, B_TXS), n);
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
        vpx_restarts = wadd(vpx_restarts, 1);
        vpx_r_bad = wadd(vpx_r_bad, 1);
    }
    if vpx_on == 1 && vpx_idle() == 0 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
    }
    if vpx_on == 0 && vpx_start() == 0 {
        return 0;
    }
    // the hints, as vt_apply would make them (kept for it: vt_hint_d)
    if vpl_vt_decode(vt_raw[s], vt_len[s]) != 0 {
        return 0;
    }
    imp_hint_n = 0;
    vpl_vt_mempool_hints(vpl_fld(0, 0));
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
    let pn = 24 + pad + 21 * nh;
    if pn > VPX_BUF {
        return 0;
    }
    let g = wadd(vpx_gen, 1);
    let py = vpx_payp();
    vpx_st64(py, VPX_BUF / 8, 0, g);
    vpx_st64(py, VPX_BUF / 8, 1, rl);
    vpx_st64(py, VPX_BUF / 8, 2, nh);
    vpl_mem_copy(vpx_sl(py, VPX_BUF, 24, rl), vt_raw[s], rl);
    if nh > 0 {
        vpl_mem_copy(vpx_sl(py, VPX_BUF, 24 + pad, 21 * nh), imp_hint, 21 * nh);
    }
    if vpl_sf_ml_op(4, d, pd, vt_num[s], py, pn) == 0 {
        vpx_stop();
        vpx_restarts = wadd(vpx_restarts, 1);
        return 0;
    }
    vpx_gen_set(g);
    imp_px_pgen = g;
    vpl_mem_copy(bufaddr(vpx_hd), d, 32);
    vpl_mem_copy(bufaddr(imp_px_pdig), d, 32);
    imp_px_pub = 1;
    vpx_hands = wadd(vpx_hands, 1);
    if early == 1 {
        vpx_early = wadd(vpx_early, 1);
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
@span(dst, n) fn vpx_get(p: u64, dst: u64, n: u64) -> u64 {
    let o = p % VPX_LOG;
    let a = n;
    if a > VPX_LOG - o {
        a = VPX_LOG - o;
    }
    vpl_mem_copy(dst, vpx_sl(vpx_logp(), VPX_LOG, o, a), a);
    if a < n {
        vpl_mem_copy(vpx_sl(dst, n, a, n - a), vpx_logp(), n - a);
    }
    return 0;
}

// A sealed overlay of the verifier's: the same overlay here; 0 done.
fn vpx_w_seal(wn: u64) -> u64 {
    let e = vpx_ehp();
    if vpl_ovl_open(vpx_at(e, VPX_HDR, 48)) != IF_OK {
        return 1;
    }
    if vpl_state_begin_block(vpx_ld64(e, VPX_HDR / 8, 10), 0) != IF_OK {
        vpl_ovl_drop(0);
        return 1;
    }
    if vpl_ovl_load(vpx_bufp(), wn) != IF_OK || vpl_ovl_seal(vpx_at(e, VPX_HDR, 16)) != IF_OK {
        vpl_ovl_drop(0);
        return 1;
    }
    vpl_state_par_settle();
    return 0;
}

// Its part of a handed block: 0 done, 1 stopped short.
fn vpx_w_exec(w: u64) -> u64 {
    let p = vpx_bufp();
    let rl = vpx_ld64(p, VPX_BUF / 8, 1);
    let nh = vpx_ld64(p, VPX_BUF / 8, 2);
    if rl > VPX_BUF || nh > IMP_MAX_TX {
        return 1;                // not an entry vpx_hand wrote (24 + rl + hints <= VPX_BUF)
    }
    let pad = (rl + 7) / 8 * 8;
    if vpl_ovl_open(vpx_at(vpx_ehp(), VPX_HDR, 48)) != IF_OK && (imp_px_vcan == 0 || vpl_ovl_open(0) != IF_OK) {
        return 1;
    }
    if vpl_vt_decode(vpx_at(p, VPX_BUF, 24), rl) != 0 {
        vpl_ovl_drop(0);
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == vpx_txs() {
        vpl_mem_copy(imp_hint, vpx_sl(p, VPX_BUF, 24 + pad, 21 * nh), 21 * nh);
        imp_hint_n = nh;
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
    let rd = imp_root_deferred;
    imp_root_deferred = 1;           // no parent root check: a worker has no tries
    imp_build = 0;
    let e = vpl_imp_execute(0);
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        vpl_trie_root(imp_tmp);
        imp_trie_open = 0;
    }
    vpl_ovl_drop(0);
    vpl_state_par_settle();
    if e == U_PXW {
        return 0;
    }
    return 1;
}

// Its part of a warm build (imp_wm_pay): 0 done, 1 stopped short.
fn vpx_w_build(w: u64) -> u64 {
    let t0 = vpl_imp_now_us();
    let p = vpx_wpayp();
    let g = vpx_ld64(p, WM_PAY / 8, 0);
    let rl = vpx_ld64(p, WM_PAY / 8, 1);
    let nh = vpx_ld64(p, WM_PAY / 8, 2);
    if rl > WM_PAY || nh > IMP_MAX_TX {
        return 1;                // not a payload node/import.tl's imp_wm_hand wrote
    }
    let pad = (rl + 7) / 8 * 8;
    if vpl_ovl_open(vpx_at(p, WM_PAY, 40)) != IF_OK {
        return 1;
    }
    if vpl_vt_decode(vpx_at(p, WM_PAY, WM_RAW), rl) != 0 {
        vpl_ovl_drop(0);
        return 1;
    }
    imp_hint_n = 0;
    if nh > 0 && nh == vpx_txs() {
        vpl_mem_copy(imp_hint, vpx_sl(p, WM_PAY, WM_RAW + pad, 21 * nh), 21 * nh);
        imp_hint_n = nh;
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
    let t1 = vpl_imp_now_us();
    let e = vpl_imp_execute(0);
    imp_wm_cur = 0;
    if w < PX_MAXW {
        // worker w's timings at imp_wm_box + 1024 + 32 w (word 128 + 4 w)
        let bx = vpx_boxp();
        let q = 128 + 4 * w;
        vpx_st64(bx, 512, q, wsub(wadd(vpx_ld64(bx, 512, q), t0), vpx_ld64(bx, 512, 3)));
        vpx_st64(bx, 512, q + 1, wadd(vpx_ld64(bx, 512, q + 1), wsub(t1, t0)));
        vpx_st64(bx, 512, q + 2, wadd(vpx_ld64(bx, 512, q + 2), wsub(vpl_imp_now_us(), t1)));
        vpx_st64(bx, 512, q + 3, wadd(vpx_ld64(bx, 512, q + 3), 1));
    }
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_defer = 0;
    imp_b_preal = 0;
    imp_root_deferred = rd;
    exec_par_keep(0);
    if imp_trie_open == 1 {
        vpl_trie_root(imp_tmp);
        imp_trie_open = 0;
    }
    vpl_ovl_drop(0);
    vpl_state_par_settle();
    if e == U_PXW {
        return 0;
    }
    return 1;
}

fn vpx_worker(w: u64) -> u64 {
    if_txquiet = 1;
    vpl_ovl_mirror(0, 0, 0, 0, 0);
    imp_px_role = w + 1;
    imp_px_pool = 0;
    vpx_rd = 0;
    vpx_stale = 0;
    let bseen = 0;
    if imp_wm_box != 0 {
        bseen = vpx_ld64(vpx_boxp(), 512, 1);
    }
    let idle = 0;
    while 1 fuel 18446744073709551615 {
        // the build's generation before the ring's level: a builder posts
        // after the seal of its parent is in the ring
        let bg = bseen;
        if imp_wm_box != 0 {
            bg = vpx_ld64(vpx_boxp(), 512, 1);
        }
        let wl = vpx_ld64(vpx_ctlp(), 512, 0);
        if wl == vpx_rd && bg != bseen {
            // a warm build, once the mirror is replayed (its parent's seal
            // is ahead of it there)
            idle = 0;
            bseen = bg;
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
                vpx_yield();
            } else {
                if (idle & 4095) == 0 && vpx_getppid() != vpx_ppid {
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
                if vpl_ovl_commit(vpx_at(eh, VPX_HDR, 16)) != IF_OK {
                    vpx_stale = 1;
                }
                vpl_state_par_settle();
            }
        } else if op == 3 && imp_px_vcan == 0 {
            if vpx_stale == 0 {
                if vpl_ovl_drop(vpx_at(eh, VPX_HDR, 16)) != IF_OK {
                    vpx_stale = 1;
                }
                vpl_state_par_settle();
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
    }
    return 0;
}

// ---- calls into files not checked yet ----
@trusted("node/state_full.tl's ovl_mirror_init (@legacy, not checked yet)") fn vpl_ovl_mirror_init() -> u64 { return ovl_mirror_init(); }
@trusted("node/state_full.tl's ovl_mirror (@legacy, not checked yet)") fn vpl_ovl_mirror(base: u64, cap: u64, w: u64, a: u64, nw: u64) -> u64 { return ovl_mirror(base, cap, w, a, nw); }
@trusted("node/state_full.tl's ovl_has (@legacy, not checked yet)") fn vpl_ovl_has(d32: u64) -> u64 { return ovl_has(d32); }
@trusted("node/state_full.tl's ovl_open (@legacy, not checked yet)") fn vpl_ovl_open(d32: u64) -> u64 { return ovl_open(d32); }
@trusted("node/state_full.tl's ovl_drop (@legacy, not checked yet)") fn vpl_ovl_drop(d32: u64) -> u64 { return ovl_drop(d32); }
@trusted("node/state_full.tl's ovl_load (@legacy, not checked yet)") fn vpl_ovl_load(p: u64, n: u64) -> u64 { return ovl_load(p, n); }
@trusted("node/state_full.tl's ovl_seal (@legacy, not checked yet)") fn vpl_ovl_seal(d32: u64) -> u64 { return ovl_seal(d32); }
@trusted("node/state_full.tl's ovl_commit (@legacy, not checked yet)") fn vpl_ovl_commit(d32: u64) -> u64 { return ovl_commit(d32); }
@trusted("node/state_full.tl's state_begin_block (@legacy, not checked yet)") fn vpl_state_begin_block(number: u64, parent_root32: u64) -> u64 { return state_begin_block(number, parent_root32); }
@trusted("node/state_full.tl's state_par_settle (@legacy, not checked yet)") fn vpl_state_par_settle() -> u64 { return state_par_settle(); }
@trusted("node/state_full.tl's sf_ml_op (@legacy, not checked yet)") fn vpl_sf_ml_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 { return sf_ml_op(op, d32, par32, num, src, wn); }
@trusted("node/import.tl's imp_px_pdone (@legacy, not checked yet)") fn vpl_imp_px_pdone(w: u64) -> u64 { return imp_px_pdone(w); }
@trusted("node/import.tl's imp_pdeath (@legacy, not checked yet)") fn vpl_imp_pdeath(pp: u64) -> u64 { return imp_pdeath(pp); }
@trusted("node/import.tl's imp_now_ms (@legacy, not checked yet)") fn vpl_imp_now_ms() -> Millis { return imp_now_ms(); }
@trusted("node/import.tl's imp_now_us (@legacy, not checked yet)") fn vpl_imp_now_us() -> u64 { return imp_now_us(); }
@trusted("node/import.tl's imp_px_hot (@legacy, not checked yet)") fn vpl_imp_px_hot(txs: u64, n: u64) -> u64 { return imp_px_hot(txs, n); }
@trusted("node/import.tl's imp_execute (@legacy, not checked yet)") fn vpl_imp_execute(blk: u64) -> u64 { return imp_execute(blk); }
@trusted("node/voter.tl's vt_decode (@legacy, not checked yet)") fn vpl_vt_decode(p: u64, n: u64) -> u64 { return vt_decode(p, n); }
@trusted("node/voter.tl's vt_mempool_hints (@legacy, not checked yet)") fn vpl_vt_mempool_hints(hdr: u64) -> u64 { return vt_mempool_hints(hdr); }
@trusted("node/codec.tl's fld (@legacy, not checked yet)") fn vpl_fld(i: u64, k: u64) -> u64 { return fld(i, k); }
@trusted("node/rlp.tl's mem_copy (@legacy, not checked yet)") fn vpl_mem_copy(dst: u64, src: u64, n: u64) -> u64 { return mem_copy(dst, src, n); }
@trusted("store/trie_iface.tl's trie_root (@legacy, not checked yet)") fn vpl_trie_root(out32: u64) -> u64 { return trie_root(out32); }
