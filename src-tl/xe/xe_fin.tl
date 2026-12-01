// xe_fin.tl: finalization's per-transaction work off the leader, prefix
// xfw_ (TL_XE_FIN_W=1 in a STATE_FILES=xe validator; default off). Each
// block the voter commits goes to the JSON-RPC's store (node/val_rpc.tl
// vt_committed -> node/rpc.tl rpc_after_block): the block decoded, its
// transactions' hashes copied (or hashed), its receipt fields, sender and
// fee payer laid out, its logs encoded (node/rpc_logz.tl), and the record
// filed. On the leader's thread that is the largest part of the F line's
// fin_us (the logs' encoding then waits for its idle loop, node/
// rpc_logz.tl lz_pend_step). With TL_XE_FIN_W=1 a filer
// process, forked once at node_start (xfw_start, after the front workers
// and xe's intake), does all but the filing:
//
//   leader  vt_committed -> xfw_post: the block's bytes and the receipts
//           its execution kept (imp_senders, imp_kept, the fee payers
//           imp_kept_fp, imp_kept_logs) copied once into the job ring.
//           Nothing decoded, hashed, recovered or encoded.
//   filer   xfw_loop: each job's receipts back where rpc_after_block reads
//           them, node/rpc.tl rs_prep (the decode, the receipts flag) and
//           rs_fill (the record: header, raw block, logs, one RS_TX entry
//           per transaction with its hash) written straight into the
//           record ring, then its lists encoded there (node/rpc_logz.tl
//           lz_rec_enc, lz_rec_put), so the leader never marks it pending
//           (no lz_pend_step for it).
//   leader  xfw_drain (node/val_rpc.tl vr_poll and vr_poll_until, between
//           network polls, and while a post waits for room): each record filed in
//           order by node/rpc.tl rs_put (the copy into the store's ring,
//           the tx and block hash tables, the slot, the head, the RPC pool
//           and the subscriptions), as rpc_after_block files one.
//
// So the store's head (eth_blockNumber) moves only once the whole record,
// receipts included, is in the store: a block is readable with its
// receipts before the RPC reports it, as before; the RPC reports it a poll
// later than the commit. The store holds only finalized blocks, filed in
// commit order (a fork switch or rollback never reaches it; a re-sent
// block or a reorg is rs_put's, as it is rpc_after_block's). The state
// (ovl_commit, the history) stays the leader's: only the RPC's copy of
// each block moves.
//
// The block's transaction hashes: rs_fill copies them from the pool's one
// mp_hx slot when that holds this block's (node/val_rpc.tl rs_hx_has;
// xe_pipe.tl xe_fin_hx refills it from the block's records at its
// finalization) and hashes them all otherwise. The filer's copy of the
// pool is the fork's, so the leader puts the slot's hashes in the job
// when they are this block's (xfh_load), and the filer's rs_fill takes
// them from there (xfh_has, xfh_get). Every XFW_SAY_MS the leader prints
//   node: xfh hashes pool/job/hashed <blocks>/<blocks>/<blocks>
// (blocks filed with the pool's hashes, the job's, and hashed in the
// store; the filer's counted in the control page).
//
// The log encoder's dictionary (node/rpc_logz.tl lz_dict: values appended,
// never moved) is shared with its count (lz_nw, the word in its last
// page): node/rpc.tl rpc_init maps it shared under TL_XE_FIN_W=1, before
// any process forks; the filer appends, then publishes each record's new
// values (lz_publish: the values, a fence, the count) before the record,
// and every reader, the leader and any forked RPC process, checks ids
// against the shared count (lz_cnt). After the fork only the filer
// encodes (every vt_committed and vr_anchor goes to it): the leader marks
// nothing pending (lz_noenc).
//
// The rings (each XFW_RN bytes, populated at the start in both processes)
// are net/bstore.tl's writer ring's kind (xfw_post runs under
// the voter's commit, where nothing may map memory, so xe_ring.tl's
// lazily mapped fence is out of reach): one shared byte ring each way, an
// entry a 16-byte head (its length, U64_ALL a skip to the ring's start)
// and its bytes, never split (an entry that would pass a largest entry's
// room before the end starts the next lap), every word written by one
// side, x86 keeping each side's stores in order (payload, then head). The
// filer sleeps on the job ring's head (futex, 1 ms at most) and the leader
// wakes it after each post; a full ring makes its writer nap 20 us at a
// time (the leader filing what the filer returned meanwhile, so neither
// waits on the other).
//
// The filer reads no state (forked as the front workers are, without the
// state's range: node/val_harness.tl vh_fork_idle), dies with the
// consensus process (PR_SET_PDEATHSIG), and the leader stops the node when
// it died (xfw_alive, once a second). Every XFW_SAY_MS the leader prints
//   node: xfw posted/filed/stored <n>/<n>/<n> lag <blocks> post_us=<us a block> put_us=<us a block>
//     post_max_us=<us> put_max_us=<us> filer_us=<us a block> jdrop=<n> rdrop=<n> waits=<n>
// (post_us: the copy into the job ring; put_us: rs_put; the largest of
// each; filer_us: the filer's rs_prep, rs_fill and encoding; jdrop: blocks past a largest job, not
// stored; rdrop: jobs the filer stored nothing for; waits: naps for room).

@deterministic;

const XFW_RN = 134217728;        // each ring's bytes (128 MiB, every page present from the start)
const XFW_MB = 268439552;        // the shared mapping: the control page, then the two rings
const XFW_EMAX = 67108864;       // an entry's bytes at most (64 MiB)
const XFW_SPAN = 67108880;       // an entry's span: its head and XFW_EMAX
const XFW_EH = 16;               // an entry's head: length, sequence
const XFW_JH = 64;               // a job's header (spv_post_block's, then the hashes' count and block number)
const XFW_SAY_MS = 10000;
const XFW_NAP = 20000;           // ns a full ring's writer naps
// control page words, each written by one side
const XFW_C_JH = 0;              // job bytes published (leader)
const XFW_C_JT = 64;             // job bytes released (filer)
const XFW_C_RH = 128;            // record bytes published (filer)
const XFW_C_RT = 192;            // record bytes released (leader)
const XFW_C_FILED = 256;         // filer: jobs taken, records written, its us in rs_prep and rs_fill,
const XFW_C_REC = 264;           // jobs it stored nothing for,
const XFW_C_US = 272;
const XFW_C_RDROP = 280;         // naps for room in the record ring
const XFW_C_WAIT = 296;
const XFW_C_HPOOL = 304;         // filer: blocks filed with the pool's hashes, a job's, hashed
const XFW_C_HREC = 312;
const XFW_C_HHASH = 320;

// The committed block's transaction hashes (xfh_load), for rs_fill.
const XFH_B = 2097152;           // IMP_MAX_TX * 32
const XFH_NONE = 18446744073709551615;
var xfh_h: [u8; XFH_B];
var xfh_n: u64;                  // their count, XFH_NONE none
var xfh_num: u64;                // the block's number
var xfh_slot: u64;               // the mp_hx slot holding them (node/mempool.tl mp_hx_find)
var xfh_n_pool: u64;             // blocks filed with mp_hx's hashes,
var xfh_n_rec: u64;              // with a job's, hashed in the store
var xfh_n_kec: u64;

// Which side of the filer this process is.
enum XfwRole {
    Off, // no filer
    Leader, // the leader, with its filer
    Filer, // the filer
}
// Whether the filer met a record that cannot be (xfw_alive stops the node).
enum XfwRec {
    Ok,
    Bad,
}
var xfw_on: XfwRole;                 // 0 off; 1 the leader with its filer; 2 the filer
var xfw_pid: u64;
var xfw_m: u64;                  // the shared mapping (XFW_MB bytes: the control page, the job ring, the record ring) or 0
var xfw_jhd: u64;                // leader: the job ring's head; record ring's tail
var xfw_rtl: u64;
var xfw_jtl: u64;                // filer: the job ring's tail; record ring's head
var xfw_rhd: u64;
var xfw_k: [u8; 16] = "TL_XE_FIN_W=";
var xfw_kx: [u8; 8] = "TL_XE=";
var xfw_n_post: u64;             // the leader's: blocks posted, records taken, stored by rs_put
var xfw_n_filed: u64;
var xfw_n_put: u64;
var xfw_n_jdrop: u64;            // blocks past a largest job (not stored)
var xfw_n_wait: u64;             // naps for room in the job ring
var xfw_post_us: u64;
var xfw_put_us: u64;
var xfw_post_max: u64;           // the largest post's and rs_put's us
var xfw_put_max: u64;
var xfw_said: u64;               // the next stats line (ms)
var xfw_alive_due: u64;          // the next liveness check (imp_now_ms)
var xfw_bad: XfwRec;                // 1: a record that cannot be (the node stops: xfw_alive)
var xfw_m_line: [u8; 40] = "node: xfw posted/filed/stored ";
var xfw_m_lag: [u8; 8] = " lag ";
var xfw_k_post: [u8; 8] = "post_us";
var xfw_k_put: [u8; 8] = "put_us";
var xfw_k_fil: [u8; 16] = "filer_us";
var xfw_k_pom: [u8; 16] = "post_max_us";
var xfw_k_pum: [u8; 16] = "put_max_us";
var xfw_k_jd: [u8; 8] = "jdrop";
var xfw_k_rd: [u8; 8] = "rdrop";
var xfw_k_w: [u8; 8] = "waits";
var xfw_m_dead: [u8; 48] = "node: xfw filer process died, status ";
var xfw_m_on: [u8; 40] = "node: xfw filer process ";
var xfw_m_lzw: [u8; 8] = " lzw ";      // then node/rpc_logz.tl lzw_pid: 0, no encoder process (rpc_init)

// The control page and the rings, in one shared mapping: a span global
// whose only assignment is xfw_start's nd_shm(XFW_MB), which sets xfw_on
// only once it is mapped (every caller runs with xfw_on set); halts on 0.
@span(return, XFW_MB) fn xfw_mem() -> u64 {
    if xfw_m == 0 {
        exit(70);
    }
    return xfw_m;
}

@span(return, 4096) fn xfw_cp() -> u64 {
    return mem_sl(xfw_mem(), XFW_MB, 0, 4096);
}

@span(return, XFW_RN) fn xfw_jrg() -> u64 {
    return mem_sl(xfw_mem(), XFW_MB, 4096, XFW_RN);
}

@span(return, XFW_RN) fn xfw_rrg() -> u64 {
    return mem_sl(xfw_mem(), XFW_MB, 4096 + XFW_RN, XFW_RN);
}

// Control word k (a multiple of 8 below 4096).
@pre(k < 4096) fn xfw_cr(k: u64) -> u64 {
    return mem_ld64(xfw_cp(), 512, k / 8);
}

@pre(k < 4096) fn xfw_cw(k: u64, v: u64) -> u64 {
    mem_st64(xfw_cp(), 512, k / 8, v);
    return 0;
}

@pre(k < 4096) fn xfw_cadd(k: u64, v: u64) -> u64 {
    return xfw_cw(k, wadd(xfw_cr(k), v));
}

// Control word k as a futex word.
@pre(k <= 4088) @span(return, 8) fn xfw_cword(k: u64) -> u64 {
    return mem_sl(xfw_cp(), 4096, k, 8);
}

// The entry slot at pos of a ring (a largest entry's room before its end;
// mem_sl halts past it).
@span(r, XFW_RN, return, XFW_SPAN) fn xfw_slot(r: u64, pos: u64) -> u64 {
    return mem_sl(r, XFW_RN, pos, XFW_SPAN);
}

// The ring bytes an entry of nb bytes takes.
@pre(nb <= XFW_EMAX) fn xfw_need(nb: u64) -> u64 {
    return (XFW_EH + nb + 63) & 18446744073709551552;
}

// A writer at head hd of a ring whose reader released up to word tk:
// until n more bytes fit (naps of XFW_NAP; the leader, drain 1, files
// returned records between them and counts its naps, the filer counts its
// own at XFW_C_WAIT).
// The leader checks the filer is alive between naps (xfw_alive: the node
// stops when it died); the filer dies with the leader (PR_SET_PDEATHSIG).
@pre(tk <= 4088) fn xfw_room(hd: u64, n: u64, tk: u64, drain: u64) -> u64 {
    let k = 0;
    while wsub(wadd(hd, n), xfw_cr(tk)) > XFW_RN && k < 1099511627776 fuel 1099511627776 {
        if drain == 1 {
            xfw_n_wait = wadd(xfw_n_wait, 1);
            xfw_take();
            xfw_alive();
        } else {
            xfw_cadd(XFW_C_WAIT, 1);
        }
        xo_wait(xfw_cword(tk), xfw_cr(tk), XFW_NAP);
        k = k + 1;
    }
    return 0;
}

// A writer at head hd of ring r: the position its next entry of nb bytes
// starts at (a skip written first when a largest entry would not fit
// before the end), room waited for; the head past the skip in xfw_hd.
var xfw_hd: u64;
@span(r, XFW_RN) @pre(nb <= XFW_EMAX && tk <= 4088) fn xfw_at(r: u64, hd: u64, nb: u64, tk: u64, drain: u64) -> u64 {
    let need = xfw_need(nb);
    let pos = hd % XFW_RN;
    let h = hd;
    if pos > XFW_RN - XFW_SPAN {
        let skip = XFW_RN - pos;
        xfw_room(h, wadd(skip, need), tk, drain);
        let s = mem_sl(r, XFW_RN, pos, 8);
        store64(s, U64_ALL);
        h = wadd(h, skip);
        pos = 0;
    } else {
        xfw_room(h, need, tk, drain);
    }
    xfw_hd = h;
    return pos;
}

// node/val_rpc.tl vt_committed, with the filer: committed block d32
// (number num)'s transaction hashes go in its job (xfw_post copies them
// from mp_hx) when the pool's slot holds this block's (rs_hx_has), else
// none (the filer hashes them).
@span(d32, 32) fn xfh_load(d32: u64, num: u64) -> u64 {
    xfh_n = XFH_NONE;
    if xfw_on != XfwRole.Leader {
        return 0;
    }
    let f = mp_hx_find(d32);
    if f >= MP_HXR {
        return 0;
    }
    let hn = mp_hx_n[f & 7];
    if hn > IMP_MAX_TX || hn > MP_HXN || rs_hx_has(d32, hn) == 0 {
        return 0;
    }
    xfh_n = hn;
    xfh_slot = f & 7;
    xfh_num = num;
    return 1;
}

// None kept (node/val_rpc.tl vr_anchor).
fn xfh_clear() -> u64 {
    xfh_n = XFH_NONE;
    return 0;
}

// node/rpc.tl rs_fill: 1 when xfh_load kept block num's ntx hashes (on
// the filer, its job's), else 0.
fn xfh_has(num: u64, ntx: u64) -> u64 {
    if xfh_n != ntx || xfh_num != num || ntx > IMP_MAX_TX {
        return 0;
    }
    return 1;
}

// node/rpc.tl rs_fill: where a block's hashes came from (1 the pool's
// mp_hx, 2 its job's, 0 hashed), for the stats line; the filer counts in
// the control page.
fn xfh_note(kept: u64) -> u64 {
    let k = XFW_C_HHASH;
    if kept == 1 {
        k = XFW_C_HPOOL;
    } else if kept == 2 {
        k = XFW_C_HREC;
    }
    if xfw_on == XfwRole.Filer {
        xfw_cadd(k, 1);
        return 0;
    }
    if kept == 1 {
        xfh_n_pool = wadd(xfh_n_pool, 1);
    } else if kept == 2 {
        xfh_n_rec = wadd(xfh_n_rec, 1);
    } else {
        xfh_n_kec = wadd(xfh_n_kec, 1);
    }
    return 0;
}

// node/rpc.tl rs_fill: block num's transaction k (of ntx) hash into out32
// when xfh_load kept that block's: 1, else 0.
@span(out32, 32) fn xfh_get(num: u64, ntx: u64, k: u64, out32: u64) -> u64 {
    if xfh_n != ntx || xfh_num != num || k >= ntx || k >= IMP_MAX_TX {
        return 0;
    }
    mem_copy(out32, mem_sl(bufaddr(xfh_h), XFH_B, k * 32, 32), 32);
    return 1;
}

// node/val_glue.tl node_start, after the front workers and xe's intake:
// with TL_XE_FIN_W=1 and the RPC on, the shared page and rings, then the
// filer forked. 1 when it runs.
fn xfw_start() -> u64 {
    if xfw_on != XfwRole.Off || vr_on == 0 || spv_role != SpvRole.Off || rpc_on == RpcOn.Off {
        return 0;
    }
    if imp_env(bufaddr(xfw_k), 12, 0) != 1 || lz_n > LZ_DCAP {
        return 0;
    }
    if imp_env(bufaddr(xfw_kx), 6, 0) == 4 {
        // TL_XE=4 maps imp_kept and imp_kept_logs shared with its sealer
        // (xe_x4.tl), which the filer's copies of each job's receipts would
        // overwrite: no filer there (the RPC store's stage is TL_XE=4's own)
        return 0;
    }
    xfw_m = nd_shm(XFW_MB);
    if xfw_m == 0 {
        return 0;
    }
    // every ring page present now, not faulted in by a post's or a
    // record's first lap (on the leader's commit path)
    xo_populate(xfw_jrg(), XFW_RN);
    xo_populate(xfw_rrg(), XFW_RN);
    // the dictionary and its count are shared already (node/rpc.tl
    // rpc_init under TL_XE_FIN_W=1)
    if lz_nw == LzDict.Private {
        return 0;
    }
    let pp = xo_getpid();
    flush();
    na_eflush();
    // it reads no state: forked without it
    vh_fork_idle(1);
    let pid = xo_fork();
    if pid == 0 {
        xfw_child(pp);
        exit(0);
    }
    vh_fork_idle(0);
    if pid > 18446744073709547520 {
        // no filer: this process keeps filing (the dictionary shared with nobody)
        return 0;
    }
    xfw_pid = pid;
    xfw_on = XfwRole.Leader;
    // the filer is the dictionary's one writer from here (node/rpc_logz.tl)
    lz_noenc = LzEnc.Filer;
    vga_puts(bufaddr(xfw_m_on), 40);
    put_num(pid);
    vga_puts(bufaddr(xfw_m_lzw), 8);
    put_num(lzw_pid);
    put(10);
    flush();
    return 1;
}

// The filer after its fork: it dies with the consensus process and files
// until then.
fn xfw_child(pp: u64) -> u64 {
    xo_pdeath(pp);
    // its own page tables over the rings (a fork copies none of a shared
    // mapping's): no fault in its loop
    xo_populate(xfw_jrg(), XFW_RN);
    xo_populate(xfw_rrg(), XFW_RN);
    xfw_on = XfwRole.Filer;
    xfw_loop();
    return 0;
}

// The filer's loop: the job ring's entries in order.
fn xfw_loop() -> u64 {
    let r = xfw_jrg();
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        let hd = xfw_cr(XFW_C_JH);
        if hd == xfw_jtl {
            xo_wait(xfw_cword(XFW_C_JH), hd, 1000000);
        } else {
            let pos = xfw_jtl % XFW_RN;
            let len = load64(mem_sl(r, XFW_RN, pos, 8));
            if len == U64_ALL {
                xfw_jtl = wadd(xfw_jtl, XFW_RN - pos);
            } else {
                if len > XFW_EMAX {
                    // never (xfw_post writes at most XFW_EMAX): the filer
                    // stops, and the leader stops the node (xfw_alive)
                    return 0;
                }
                let s = xfw_slot(r, pos);
                xfw_file(mem_sl(s, XFW_SPAN, XFW_EH, len), len);
                xfw_jtl = wadd(xfw_jtl, xfw_need(len));
            }
            xfw_cw(XFW_C_JT, xfw_jtl);
            xo_wake(xfw_cword(XFW_C_JT), 1);
        }
    }
    return 0;
}

// One job (q, nb bytes: xfw_post's): its receipts back where
// rpc_after_block reads them, its record written into the record ring and
// published. A job it stores nothing for goes out as an empty record
// (counted), so the leader's count holds.
@span(q, nb) fn xfw_file(q: u64, nb: u64) -> u64 {
    let t0 = imp_now_us();
    xfw_cadd(XFW_C_FILED, 1);
    if nb < XFW_JH {
        return xfw_rnone();
    }
    let n = load64(q);
    let kn = load64(q + 16);
    let used = load64(q + 24);
    if n > XFW_EMAX || kn > IMP_MAX_TX || used > IMP_KEPT_CAP {
        return xfw_rnone();          // never: xfw_post's bounds
    }
    let pad = (n + 7) & 18446744073709551608;
    let k = kn * 32;
    let o = XFW_JH + pad;
    let ko = o + k;
    let fo = ko + k;
    let lo = fo + k;
    let lu = lo + used;
    if lu > nb || XFW_JH + n > nb {
        return xfw_rnone();          // never: xfw_post sized it
    }
    if (load64(q + 40) & 1) == 1 {
        if k > 0 {
            vt_copy(mem_sl(imp_senders_m(), IMP_KEPT_REC, 0, k), mem_sl(q, nb, o, k), k, k);
            vt_copy(mem_sl(imp_kept_m(), IMP_KEPT_REC, 0, k), mem_sl(q, nb, ko, k), k, k);
            if imp_kept_fp != ImpFp.Off {
                vt_copy(mem_sl(bufaddr(imp_kept_fpb), IMP_KEPT_REC, 0, k), mem_sl(q, nb, fo, k), k, k);
            }
        }
        if used > 0 {
            vt_copy(mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, 0, used), mem_sl(q, nb, lo, used), used, used);
        }
        imp_kept_num = load64(q + 8);
        imp_kept_n = kn;
        imp_kept_used = used;
        imp_kept_over = 0;
        imp_reach_set(load64(q + 32));
    } else {
        imp_kept_n = 0;
        imp_kept_num = 0;
        imp_kept_over = 1;
        imp_exec_reached = ImpReach.None;
    }
    // the block's hashes (xfh_load's on the leader), after the logs
    xfh_n = XFH_NONE;
    let hn = load64(q + 48);
    if hn > 0 && hn <= IMP_MAX_TX {
        let hb = hn * 32;
        let room = nb - lu;
        if hb <= room {
            vt_copy(mem_sl(bufaddr(xfh_h), XFH_B, 0, hb), mem_sl(q, nb, lu, hb), hb, hb);
            xfh_n = hn;
            xfh_num = load64(q + 56);
        }
    }
    let raw = mem_sl(q, nb, XFW_JH, n);
    let total = rs_prep(raw, n, 0, 0);
    let rc = rs_p_rc;
    let logs = rs_p_logs;
    if total == RS_NONE {
        return xfw_rnone();
    }
    if total > XFW_EMAX {
        rs_p_end();
        return xfw_rnone();
    }
    let r = xfw_rrg();
    let pos = xfw_at(r, xfw_rhd, total, XFW_C_RT, 0);
    let hd = xfw_hd;
    let s = xfw_slot(r, pos);
    let rec = mem_sl(s, XFW_SPAN, XFW_EH, total);
    if rs_fill(rec, total, raw, n, raw, 0) != 0 {
        return xfw_rnone();          // never: rs_prep sized it
    }
    // its lists encoded here (node/rpc_logz.tl lz_rec_enc, lz_rec_put: what
    // lz_pend_step does on the leader's idle loop otherwise), the record
    // shorter by what they saved; left raw if one would not fit (never)
    let fin = total;
    if total < RS_HDR {
        return xfw_rnone();          // never: rs_fill wrote the header
    }
    if rc != 0 && logs > 0 {
        let ntx = load64(rec + 8);
        if lz_rec_enc(rec, total, ntx, 0, 0, IMP_MAX_TX) == ntx {
            let nl = lz_rec_put(rec, total, ntx, lz_rec_u);
            if nl != 0 && nl <= total {
                fin = nl;
            }
        }
    }
    // the values its lists name visible before the record is: their
    // bytes, a fence, the count (node/rpc_logz.tl lz_publish)
    xo_fence();
    lz_publish();
    xfw_cadd(XFW_C_REC, 1);
    xfw_cadd(XFW_C_US, wsub(imp_now_us(), t0));
    return xfw_rpub(s, hd, fin);
}

// The record entry at s (its bytes written) published at head hd.
@span(s, XFW_SPAN) @pre(total <= XFW_EMAX) fn xfw_rpub(s: u64, hd: u64, total: u64) -> u64 {
    store64(s, total);
    store64(s + 8, 0);
    xfw_rhd = wadd(hd, xfw_need(total));
    xfw_cw(XFW_C_RH, xfw_rhd);
    return 1;
}

// A job the filer stores nothing for: an empty record (length 0).
fn xfw_rnone() -> u64 {
    xfw_cadd(XFW_C_RDROP, 1);
    let r = xfw_rrg();
    let pos = xfw_at(r, xfw_rhd, 0, XFW_C_RT, 0);
    return xfw_rpub(xfw_slot(r, pos), xfw_hd, 0);
}

// ---- the leader ----

// node/val_rpc.tl vt_committed (and vr_anchor): the committed block's
// bytes (raw, n) and its kept receipts (rx 1, as spv_post_block takes
// them) to the filer. 1 when the filer takes it (the caller files
// nothing), 0 when there is no filer.
@span(raw, n) fn xfw_post(raw: u64, n: u64, rx: u64) -> u64 {
    if xfw_on != XfwRole.Leader {
        return 0;
    }
    let t0 = imp_now_us();
    let kn0 = 0;
    let used0 = 0;
    let fl = 0;
    if rx == 1 && imp_kept_over == 0 && (imp_exec_reached == ImpReach.Executed || imp_exec_reached == ImpReach.Rooted) && imp_kept_n <= IMP_MAX_TX && imp_kept_used <= IMP_KEPT_CAP {
        kn0 = imp_kept_n;
        used0 = imp_kept_used;
        fl = 1;
    }
    let kn = kn0;
    let used = used0;
    if n > XFW_EMAX || kn > IMP_MAX_TX || used > IMP_KEPT_CAP {
        xfw_n_jdrop = wadd(xfw_n_jdrop, 1);
        return 1;
    }
    let pad = (n + 7) & 18446744073709551608;
    let k = kn * 32;
    let o = XFW_JH + pad;
    let ko = o + k;
    let fo = ko + k;
    let lo = fo + k;
    let hn0 = 0;
    if xfh_n != XFH_NONE && xfh_n <= IMP_MAX_TX {
        hn0 = xfh_n;
    }
    let hn = hn0;
    if hn > IMP_MAX_TX {
        return 1;                    // never: hn0's bound
    }
    let hb = hn * 32;
    let tot = lo + used + hb;
    if tot > XFW_EMAX {
        // never at xe's block caps: not stored (counted)
        xfw_n_jdrop = wadd(xfw_n_jdrop, 1);
        return 1;
    }
    let r = xfw_jrg();
    let pos = xfw_at(r, xfw_jhd, tot, XFW_C_JT, 1);
    let hd = xfw_hd;
    let s = xfw_slot(r, pos);
    let q = mem_sl(s, XFW_SPAN, XFW_EH, tot);
    store64(q, n);
    let kum: u64 = imp_kept_num;
    store64(q + 8, kum);
    store64(q + 16, kn);
    store64(q + 24, used);
    store64(q + 32, imp_reach_word());
    store64(q + 40, fl);
    store64(q + 48, hn);
    store64(q + 56, xfh_num);
    vt_copy(mem_sl(q, tot, XFW_JH, n), raw, n, n);
    if k > 0 {
        vt_copy(mem_sl(q, tot, o, k), imp_senders_m(), IMP_KEPT_REC, k);
        vt_copy(mem_sl(q, tot, ko, k), imp_kept_m(), IMP_KEPT_REC, k);
        if imp_kept_fp != ImpFp.Off {
            vt_copy(mem_sl(q, tot, fo, k), bufaddr(imp_kept_fpb), IMP_KEPT_REC, k);
        }
    }
    if used > 0 {
        vt_copy(mem_sl(q, tot, lo, used), imp_kept_logs_m(), IMP_KEPT_CAP, used);
    }
    if hb > 0 {
        vt_copy(mem_sl(q, tot, lo + used, hb), mem_sl(bufaddr(mp_hx), MP_HXALL, (xfh_slot & 7) * MP_HXBYTES, MP_HXBYTES), MP_HXBYTES, hb);
    }
    store64(s, tot);
    store64(s + 8, xfw_n_post);
    // the entry's bytes are stored before the head (x86 keeps stores in order)
    xfw_jhd = wadd(hd, xfw_need(tot));
    xfw_cw(XFW_C_JH, xfw_jhd);
    xo_wake(xfw_cword(XFW_C_JH), 1);
    xfw_n_post = wadd(xfw_n_post, 1);
    let dt = wsub(imp_now_us(), t0);
    xfw_post_us = wadd(xfw_post_us, dt);
    if dt > xfw_post_max {
        xfw_post_max = dt;
    }
    return 1;
}

// The records the filer returned, filed in order (node/rpc.tl rs_put):
// how many.
fn xfw_take() -> u64 {
    if xfw_on != XfwRole.Leader {
        return 0;
    }
    let r = xfw_rrg();
    let k = 0;
    let it = 0;
    while it < 4096 fuel 4096 {
        it = it + 1;
        let hd = xfw_cr(XFW_C_RH);
        if hd == xfw_rtl {
            break;
        }
        let pos = xfw_rtl % XFW_RN;
        let len = load64(mem_sl(r, XFW_RN, pos, 8));
        if len == U64_ALL {
            xfw_rtl = wadd(xfw_rtl, XFW_RN - pos);
        } else {
            if len > XFW_EMAX {
                // never (the filer writes at most XFW_EMAX): the node
                // stops at the next liveness check (xfw_alive)
                xfw_bad = XfwRec.Bad;
                return k;
            }
            xfw_n_filed = wadd(xfw_n_filed, 1);
            if len > 0 {
                let t0 = imp_now_us();
                let s = xfw_slot(r, pos);
                if rs_put(mem_sl(s, XFW_SPAN, XFW_EH, len), len) == 1 {
                    xfw_n_put = wadd(xfw_n_put, 1);
                    // general admission's process (xe/xe_gadm_glue.tl,
                    // TL_XE_GADM=1) follows each head filed
                    if spv_gp == SpvGp.Lead {
                        spv_ghead_post();
                    }
                }
                let dt = wsub(imp_now_us(), t0);
                xfw_put_us = wadd(xfw_put_us, dt);
                if dt > xfw_put_max {
                    xfw_put_max = dt;
                }
            }
            xfw_rtl = wadd(xfw_rtl, xfw_need(len));
            k = wadd(k, 1);
        }
        xfw_cw(XFW_C_RT, xfw_rtl);
        xo_wake(xfw_cword(XFW_C_RT), 1);
    }
    return k;
}

// node/val_rpc.tl vr_poll and vr_poll_until: the records the filer
// returned filed, the filer's liveness once a second, the stats line when
// due.
fn xfw_drain() -> u64 {
    let k = xfw_take();
    let now = imp_now_ms();
    if xfw_on == XfwRole.Leader && now >= xfw_alive_due {
        xfw_alive_due = wadd(now, 1000);
        xfw_alive();
    }
    if now >= xfw_said {
        if xfw_said != 0 {
            if xfw_on == XfwRole.Leader {
                xfw_line();
            }
            xfh_line();
        }
        xfw_said = wadd(now, XFW_SAY_MS);
    }
    return k;
}

// The filer still runs (it is this process's child); the node stops when
// it died, its RPC store's filing gone.
fn xfw_alive() -> u64 {
    if xfw_pid == 0 {
        return 0;
    }
    if xfw_bad == XfwRec.Bad || xo_wait4(xfw_pid, 1) == xfw_pid {
        na_eputs(bufaddr(xfw_m_dead), 37);
        na_enum(xo_wstat);
        na_eput(10);
        na_eflush();
        rt_fatal(97);
    }
    return 0;
}

fn xfw_line() -> u64 {
    vga_puts(bufaddr(xfw_m_line), 40);
    put_num(xfw_n_post);
    put('/');
    put_num(xfw_n_filed);
    put('/');
    put_num(xfw_n_put);
    vga_puts(bufaddr(xfw_m_lag), 8);
    put_num(wsub(xfw_n_post, xfw_n_filed));
    let b = xfw_n_post;
    if b == 0 {
        b = 1;
    }
    let r = xfw_cr(XFW_C_REC);
    if r == 0 {
        r = 1;
    }
    vg_kv(bufaddr(xfw_k_post), 8, xfw_post_us / b);
    vg_kv(bufaddr(xfw_k_put), 8, xfw_put_us / b);
    vg_kv(bufaddr(xfw_k_pom), 16, xfw_post_max);
    vg_kv(bufaddr(xfw_k_pum), 16, xfw_put_max);
    vg_kv(bufaddr(xfw_k_fil), 16, xfw_cr(XFW_C_US) / r);
    vg_kv(bufaddr(xfw_k_jd), 8, xfw_n_jdrop);
    vg_kv(bufaddr(xfw_k_rd), 8, xfw_cr(XFW_C_RDROP));
    vg_kv(bufaddr(xfw_k_w), 8, wadd(xfw_n_wait, xfw_cr(XFW_C_WAIT)));
    put(10);
    flush();
    return 0;
}

// The hashes' line (with or without the filer):
//   node: xfh hashes pool/job/hashed <blocks>/<blocks>/<blocks>
var xfh_m_line: [u8; 40] = "node: xfh hashes pool/job/hashed ";
fn xfh_line() -> u64 {
    let hp = xfh_n_pool;
    let hr = xfh_n_rec;
    let hh = xfh_n_kec;
    if xfw_on == XfwRole.Leader {
        hp = wadd(hp, xfw_cr(XFW_C_HPOOL));
        hr = wadd(hr, xfw_cr(XFW_C_HREC));
        hh = wadd(hh, xfw_cr(XFW_C_HHASH));
    }
    vga_puts(bufaddr(xfh_m_line), 40);
    put_num(hp);
    put('/');
    put_num(hr);
    put('/');
    put_num(hh);
    put(10);
    flush();
    return 0;
}
