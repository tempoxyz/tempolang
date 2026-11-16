// The validator's JSON-RPC (node lane): the follower's node/rpc*.tl served
// by a validator (drivers/sx_validator.tl over node/val_glue.tl, or a
// voter driver), with node/rpc_pool.tl's transactions handed to the block
// builder's mempool (node/mempool.tl), so a raw transaction sent to a tl
// validator lands in the blocks it proposes.
//
//   vr_listen(port)       "H <port> [<bytes>]" on the node input: keeps every
//                         committed block for the RPC (in a ring of that
//                         many bytes, default node/rpc.tl's RS_CAP, 6 GiB)
//                         and listens on 127.0.0.1:port
//                         (0: the store only). 0 ok, 1 the port is taken.
//   vr_poll()             serves the requests and WebSocket frames that are
//                         ready, without waiting (the validator's loop
//                         between its network polls); 2 or 1 while the
//                         RPC is busy, so the loop's next network wait is
//                         0 or 1 ms instead of 20.
//   vr_anchor(raw, n)     the anchor block (genesis): the RPC's first block.
//   vt_committed(s)       node/voter.tl, for each block node_finalized
//                         commits (slot s, state committed, imp_kept its
//                         receipts): the RPC's head moves to it, and its
//                         pool drops what it included and offers the rest
//                         again (rpool_on_block). So every RPC read is the
//                         finalized tip's state, never a candidate overlay.
//   pl_sink_add(p, n, h)  node/rpc_pool.tl: a transaction that turned
//                         pending (complete nonce chain, fee cap at the base
//                         fee) goes to the mempool unless it is there or was
//                         included already; a queued one never does, so the
//                         builder spends no build on a nonce gap.
//   pl_sink_del(h)        a pooled transaction replaced by a higher-priced
//                         one leaves the mempool, so the builder takes the
//                         replacement, as tempo's pool does.
//   vr_pool_has(h32), vr_pool_raw(h32)   the pool's transaction by hash
//                         (devp2p's NewPooledTransactionHashes and
//                         GetPooledTransactions, node/val_glue.tl)
//   vr_gossip_in(p, n)    a transaction a peer gossiped (channel 6, node/
//                         val_glue.tl node_tx_in): admitted to the pool as
//                         eth_sendRawTransaction admits it; 1 admitted.
//   vr_gossip_in_job(p, n, jp)   the same with the sender a recovery job
//                         found (node/val_glue.tl's intake queue).
//   vr_poll_until(end)    vr_poll for at most until the clock passes end
//                         (us): node/val_glue.tl node_intake.
// With TL_RPCW=<k> in the environment (default 2; 0: none) k front worker
// processes (node/rpc_workers.tl rfr_*) own the listener: they read the
// HTTP, parse the JSON and decode, hash and recover the sender of each
// eth_sendRawTransaction call, and post the calls on their rings; vr_poll
// and vr_poll_until admit them (vr_fr_drain: pl_admit with the worker's
// sender, through pl_rec_take) before serving what the workers handed over
// (other methods, WebSocket upgrades).
// Each transaction pl_sink_add hands to the mempool, unless it came from
// a peer, is also gossiped to the validator's tempolang peers
// (node_gossip_tx) and announced to its devp2p peers (dw_announce), so the
// next proposer has it whoever it was sent to.
// The mempool keeps its own rules (arrival order, nonce lanes, strikes,
// time to live) and its other sources (the "M" file); a transaction it
// drops comes back after the next block while the RPC pool holds it.
// Builds without RPC link node/vt_commit_none.tl instead. Names vr_.

var vr_on: u64;
var vr_n_sink: u64;          // handed to the mempool
var vr_n_reoffer: u64;       // of which offered again after a block (not gossiped again)
var vr_n_del: u64;           // replaced, taken out of the mempool
var vr_n_blk: u64;           // committed blocks given to the RPC
var vr_n_req: u64;           // connections and frames served
var vr_gin: u64;             // 1 while a gossiped transaction is admitted

var vr_k_rpcw: [u8; 16] = "TL_RPCW=";
fn vr_listen(port: u64) -> u64 {
    mp_enable();
    if rh_listen(port) != 0 {
        return 1;
    }
    vr_on = 1;
    vr_fr_n = rfr_start(imp_env(bufaddr(vr_k_rpcw), 8, 2));
    return 0;
}

// The front workers' calls waiting on their rings, admitted in order
// (worker by worker) until the clock passes end (us; at least one; 0: at
// most VR_FR_MAX): how many.
const VR_FR_MAX = 256;
var vr_fr_n: u64;                  // front workers
var vr_fr_e: u64;                  // the entry pl_admit is admitting
var vr_n_fr: u64;                  // calls admitted from the rings
var vr_n_fr_rec: u64;              // of which with the worker's sender
var vr_rpc_us: u64;                // time vr_poll and vr_poll_until spent (us)
// Arrival order at admission, per sender (the first 8 bytes of the address
// the worker recovered, direct-mapped): calls whose protocol nonce is below
// one already admitted for that sender (late), of which delivered by
// another front worker than that higher one (late across workers), and
// calls past the next nonce after the highest admitted (ahead: a gap at
// arrival).
const VR_RO_N = 8192;
const VR_NONCE_MAX = 4611686018427387904;
// 1 when entry e carries its sender and a protocol nonce below 2^62
fn vr_ordered(e: u64) -> u64 {
    if (load64(e + 8) & 3) != 3 || load64(e + RFR_ENONCE) >= VR_NONCE_MAX {
        return 0;
    }
    return 1;
}
var vr_ro_k: [u64; 8192];
var vr_ro_hi: [u64; 8192];
var vr_ro_w: [u64; 8192];
var vr_n_late: u64;
var vr_n_late_xw: u64;
var vr_n_ahead: u64;
fn vr_ro_note(e: u64, w: u64) -> u64 {
    if vr_ordered(e) == 0 {
        return 0;
    }
    let k = load64(e + 48) | 1;
    let n = load64(e + RFR_ENONCE);
    let i = (k ^ (k >> 17)) & (VR_RO_N - 1);
    if vr_ro_k[i] != k {
        vr_ro_k[i] = k;
        vr_ro_hi[i] = n;
        vr_ro_w[i] = w;
        return 0;
    }
    if n < vr_ro_hi[i] {
        vr_n_late = vr_n_late + 1;
        if vr_ro_w[i] != w {
            vr_n_late_xw = vr_n_late_xw + 1;
        }
        return 0;
    }
    if n > vr_ro_hi[i] + 1 {
        vr_n_ahead = vr_n_ahead + 1;
    }
    vr_ro_hi[i] = n;
    vr_ro_w[i] = w;
    return 0;
}

fn vr_fr_one(e: u64) -> u64 {
    pl_init();
    let n = load64(e);
    mem_copy(pl_buf, e + RFR_EBYTES, n);
    rpc_eneg = 0;
    rpc_ecode = 0;
    rpc_edata_on = 0;
    vr_fr_e = e;
    let r = pl_admit(n);
    vr_fr_e = 0;
    store64(e + 72, r);
    store64(e + 8, load64(e + 8) | 4);
    if r != 0 {
        store64(e + 80, rpc_eneg);
        store64(e + 88, rpc_ecode);
        let mn = rpc_emsg_n;
        if mn > 4096 {
            mn = 4096;
        }
        store64(e + 96, mn);
        mem_copy(e + RFR_EMSG, rpc_emsg, mn);
        store64(e + 104, rpc_edata_on);
        store64(e + 112, rpc_edata_str);
        let dn = 0;
        if rpc_edata_on == 1 {
            dn = rpc_edata_n;
            if dn > 4096 {
                dn = 4096;
            }
            mem_copy(e + RFR_EDATA, rpc_edata, dn);
        }
        store64(e + 120, dn);
    }
    vr_n_fr = vr_n_fr + 1;
    return 0;
}

// Each sender's calls are admitted in nonce order whichever front worker
// delivered them. A client pipelining batches over several connections
// (lane/loadgen: 2 connections, 2 requests in flight on each) has them
// staged by both workers at once, so a sender's later batch often reaches
// the rings before the one below it; admitted as it came, it parked in the
// queued subpool, which filled past its cap, and the evictions left gaps
// that node/rpc_pool.tl's lane shedding then refused whole. A call whose
// nonce is past the sender's next (the pool's next nonce after the highest
// admitted, checked against the state and the pool) waits unanswered, up
// to TL_RORD ms (default 20; 0: off), for the calls below it: admitting
// nonce n releases the waiting n + 1 at once. A ring's cursor (what its
// worker reads answers up to) passes only answered entries (flag 4), and
// the rings are scanned past the waiting ones. At most VR_DF_N wait; when
// full, or the wait ran out, the call is admitted as it is (and queued).
const VR_DF_N = 4096;              // waiting calls (a power of two)
const VR_DH_N = 16384;             // their index by (sender, nonce)
const VR_DH_DEAD = 18446744073709551615;
var vr_k_rord: [u8; 16] = "TL_RORD=";
var vr_rord_us: u64;               // the longest wait (us; 0: off)
var vr_rord_set: u64;
var vr_df_e: [u64; 4096];          // the waiting entry (0: released)
var vr_df_k: [u64; 4096];
var vr_df_n: [u64; 4096];
var vr_df_t: [u64; 4096];          // deadline (us)
var vr_df_h: u64;                  // next slot (a count)
var vr_df_tl: u64;                 // oldest slot not yet passed
var vr_df_live: u64;
var vr_dh: [u64; 16384];           // slot + 1, VR_DH_DEAD, 0: empty
var vr_sc: [u64; 64];              // per ring: the next entry to scan
var vr_nx_k: [u64; 8192];          // per sender: its key
var vr_nx_n: [u64; 8192];          // the nonce after its highest admitted
var vr_z32: [u8; 32];
var vr_n_wait: u64;                // calls that waited
var vr_n_rel: u64;                 // of which released by the nonce below
var vr_n_exp: u64;                 // of which admitted when the wait ran out

fn vr_dh_home(k: u64, n: u64) -> u64 {
    let x = k ^ ((n & 4294967295) * 2654435761) ^ (n >> 32);
    return (x ^ (x >> 29)) & (VR_DH_N - 1);
}

// The waiting slot of (k, n), or VR_DF_N.
fn vr_dh_find(k: u64, n: u64) -> u64 {
    let i = vr_dh_home(k, n);
    while vr_dh[i] != 0 fuel VR_DH_N {
        let v = vr_dh[i];
        if v != VR_DH_DEAD {
            let d = (v - 1) & (VR_DF_N - 1);
            if vr_df_e[d] != 0 && vr_df_k[d] == k && vr_df_n[d] == n {
                vr_dh[i] = VR_DH_DEAD;
                return d;
            }
        }
        i = (i + 1) & (VR_DH_N - 1);
    }
    return VR_DF_N;
}

fn vr_dh_put(k: u64, n: u64, d: u64) -> u64 {
    let i = vr_dh_home(k, n);
    while vr_dh[i] != 0 && vr_dh[i] != VR_DH_DEAD fuel VR_DH_N {
        i = (i + 1) & (VR_DH_N - 1);
    }
    vr_dh[i] = d + 1;
    return 0;
}

fn vr_nx_slot(k: u64) -> u64 {
    return (k ^ (k >> 17) ^ (k >> 41)) & (VR_RO_N - 1);
}

// Entry e admitted; then the waiting calls behind it, in nonce order: how
// many were admitted.
fn vr_admit_run(e: u64) -> u64 {
    let c = 0;
    while e != 0 fuel 1000000 {
        vr_fr_one(e);
        c = c + 1;
        let nxt = 0;
        if vr_ordered(e) == 1 {
            let k = load64(e + 48) | 1;
            let n = load64(e + RFR_ENONCE);
            let i = vr_nx_slot(k);
            if load64(e + 72) == 0 && (vr_nx_k[i] != k || vr_nx_n[i] < n + 1) {
                vr_nx_k[i] = k;
                vr_nx_n[i] = n + 1;
            }
            // refused or admitted, n + 1 waits no longer: refused, the gap
            // is real and node/rpc_pool.tl's lane shedding answers it
            if vr_df_live != 0 {
                let d = vr_dh_find(k, n + 1);
                if d != VR_DF_N {
                    nxt = vr_df_e[d];
                    vr_df_e[d] = 0;
                    vr_df_live = vr_df_live - 1;
                    vr_n_rel = vr_n_rel + 1;
                }
            }
        }
        e = nxt;
    }
    return c;
}

// 1 when entry e should wait (its nonce is past its sender's next).
fn vr_ahead(e: u64) -> u64 {
    if vr_rord_us == 0 || vr_ordered(e) == 0 {
        return 0;
    }
    if vr_df_h - vr_df_tl >= VR_DF_N {
        return 0;
    }
    let k = load64(e + 48) | 1;
    let n = load64(e + RFR_ENONCE);
    let i = vr_nx_slot(k);
    if vr_nx_k[i] != k || n <= vr_nx_n[i] {
        return 0;
    }
    // the exact next: past the state's nonce and what the pool holds
    pl_init();
    let m = vr_nx_n[i];
    let sn = pl_state_nonce(e + 48, PL_KPROTO, bufaddr(vr_z32));
    if sn > m {
        m = sn;
    }
    while m < n && pl_has_nonce(e + 48, PL_KPROTO, bufaddr(vr_z32), m) == 1 fuel 65536 {
        m = m + 1;
    }
    vr_nx_n[i] = m;
    if n <= m {
        return 0;
    }
    let d = vr_df_h & (VR_DF_N - 1);
    vr_df_h = vr_df_h + 1;
    vr_df_e[d] = e;
    vr_df_k[d] = k;
    vr_df_n[d] = n;
    vr_df_t[d] = imp_now_us() + vr_rord_us;
    vr_df_live = vr_df_live + 1;
    vr_dh_put(k, n, d);
    vr_n_wait = vr_n_wait + 1;
    return 1;
}

// The waits that ran out admitted (oldest first), released slots passed:
// how many were admitted.
fn vr_df_expire() -> u64 {
    let c = 0;
    let now = 0;
    while vr_df_tl < vr_df_h fuel VR_DF_N {
        let d = vr_df_tl & (VR_DF_N - 1);
        if vr_df_e[d] != 0 {
            if now == 0 {
                now = imp_now_us();
            }
            if vr_df_t[d] > now {
                return c;
            }
            let e = vr_df_e[d];
            vr_dh_find(vr_df_k[d], vr_df_n[d]);
            vr_df_e[d] = 0;
            vr_df_live = vr_df_live - 1;
            vr_n_exp = vr_n_exp + 1;
            c = c + vr_admit_run(e);
        }
        vr_df_tl = vr_df_tl + 1;
    }
    if vr_df_live == 0 {
        // nothing waits: the index starts clean (its tombstones dropped)
        let i = 0;
        while i < VR_DH_N fuel VR_DH_N {
            vr_dh[i] = 0;
            i = i + 1;
        }
    }
    return c;
}

fn vr_fr_drain(end: u64) -> u64 {
    if vr_fr_n == 0 {
        return 0;
    }
    if vr_rord_set == 0 {
        vr_rord_set = 1;
        vr_rord_us = imp_env(bufaddr(vr_k_rord), 8, 20) * 1000;
    }
    let k = 0;
    if vr_df_live != 0 {
        k = vr_df_expire();
    }
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_pid[s] != 0 {
            let h = rfr_hdr(s);
            let d = load64(h + 64);
            if vr_sc[s] < d {
                vr_sc[s] = d;
            }
            let stop = 0;
            while vr_sc[s] < load64(h) && stop == 0 fuel RFR_N {
                let e = rfr_ent(s, vr_sc[s]);
                vr_ro_note(e, s);
                vr_sc[s] = vr_sc[s] + 1;
                if vr_ahead(e) == 0 {
                    k = k + vr_admit_run(e);
                }
                if end == 0 && k >= VR_FR_MAX {
                    stop = 1;
                }
                if end != 0 && imp_now_us() >= end {
                    stop = 1;
                }
            }
            if stop == 1 {
                vr_fr_pass();
                return k;
            }
        }
        s = s + 1;
    }
    vr_fr_pass();
    return k;
}

// Each ring's cursor moved past its answered entries; its worker woken
// when it moved (node/rpc_workers.tl rfr_nap).
fn vr_fr_pass() -> u64 {
    let s = 0;
    while s < RWP_MAX fuel RWP_MAX {
        if rwp_pid[s] != 0 {
            let h = rfr_hdr(s);
            let d = load64(h + 64);
            let d0 = d;
            while d < vr_sc[s] && (load64(rfr_ent(s, d) + 8) & 4) != 0 fuel RFR_N {
                d = d + 1;
            }
            if d != d0 {
                store64(h + 64, d);
                rfr_wake(s);
            }
        }
        s = s + 1;
    }
    return 0;
}

// How soon the validator's loop should poll again (its network wait,
// drivers/sx_validator.tl): 2 at once (the 16 served may have left more
// ready), 1 within a millisecond (the RPC served something in the last
// VR_HOT_MS), 0 at its own pace. A network wait of 20 ms between polls
// left a client's next request waiting there while the loop slept.
const VR_HOT_MS = 50;
var vr_hot: u64;                   // ms until which the RPC counts as busy
fn vr_poll() -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    let k = vr_fr_drain(0) + rh_serve_ready(16);
    vr_rpc_us = vr_rpc_us + (imp_now_us() - t0);
    vr_n_req = vr_n_req + k;
    if k == 0 {
        // calls waiting on a lower nonce (vr_ahead): their wait runs out
        if vr_df_live != 0 {
            return 1;
        }
        if vr_hot != 0 && imp_now_ms() < vr_hot {
            return 1;
        }
        return 0;
    }
    vr_hot = imp_now_ms() + VR_HOT_MS;
    if k >= 16 {
        return 2;
    }
    return 1;
}

// vr_poll for node_intake (node/val_glue.tl): requests served one at a
// time until the clock passes end (us; at least one) or 16 were; 2 when
// it stopped with more possibly ready.
fn vr_poll_until(end: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    let k = 0;
    let more = 0;
    // the front workers' calls first; then what reached the validator
    // (at least one poll of it, so a hand-over never waits on the rings)
    let fr = vr_fr_drain(end);
    if fr != 0 && imp_now_us() >= end {
        more = 1;
    }
    while k < 16 fuel 16 {
        if rh_serve_ready(1) == 0 {
            break;
        }
        k = k + 1;
        if imp_now_us() >= end {
            more = 1;
            break;
        }
    }
    vr_rpc_us = vr_rpc_us + (imp_now_us() - t0);
    if fr != 0 && k == 0 {
        k = 1;
    }
    vr_n_req = vr_n_req + k;
    if k == 0 {
        if vr_hot != 0 && imp_now_ms() < vr_hot {
            return 1;
        }
        return 0;
    }
    vr_hot = imp_now_ms() + VR_HOT_MS;
    if k >= 16 || more == 1 {
        return 2;
    }
    return 1;
}

fn vr_anchor(raw: u64, n: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    return rpc_after_block(raw, n, 0, 0);
}

// 1 when each committed block's receipts must come from its own
// execution on the committed state (node/voter.tl vt_fin_ovl).
@total fn vt_wants_receipts() -> u64 {
    return vr_on;
}

@effect(final) fn vt_committed(s: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    vr_n_blk = vr_n_blk + 1;
    return rpc_after_block(vt_raw[s], vt_len[s], 0, 0);
}

fn pl_sink_add(p: u64, n: u64, h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    // gossiped and announced once, as it first turns pending, whether the
    // mempool takes it or not; not when the pool offers it again after a
    // block (rpool_on_block), nor when a peer sent it
    if pl_sink_new == 1 && vr_gin == 0 {
        node_gossip_tx(p, n);
        dw_announce(p, n, h32);
    }
    if mp_find(h32) != MP_NONE || mp_was_included(h32) == 1 {
        return 0;
    }
    if mp_add(p, n) == 1 {
        vr_n_sink = vr_n_sink + 1;
        if pl_sink_new == 0 {
            vr_n_reoffer = vr_n_reoffer + 1;
        }
        // the recovery job admission took its sender from serves the
        // builder's classification too (node/propose.tl rcw_state)
        if vr_rec_jp != 0 && mem_eq(rcw_job(vr_rec_jp - 1) + 96, h32, 32) == 1 {
            rcw_jp[mp_slot(mp_tail - 1)] = vr_rec_jp;
        }
        return 1;
    }
    return 0;
}

fn vr_gossip_in(p: u64, n: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    vr_gin = 1;
    let r = rpool_gossip_in(p, n);
    vr_gin = 0;
    return r;
}

// A peer's transaction from node/val_glue.tl's intake queue, admitted as
// vr_gossip_in admits it, with the sender of recovery job jp (its position
// + 1, done, holding these bytes' hash; 0: none, recovered here).
fn vr_gossip_in_job(p: u64, n: u64, jp: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    vr_pf_cur = rcw_post;
    vr_pf_hi = rcw_post;
    if jp != 0 && rcw_n != 0 && jp <= rcw_post {
        vr_pf_cur = jp - 1;
        vr_pf_hi = jp;
    }
    let r = vr_gossip_in(p, n);
    vr_pf_cur = rcw_post;
    vr_pf_hi = rcw_post;
    return r;
}

// The RPC pool's transaction with hash h32 (net/dpeers.tl's lookups):
// vr_pool_has 1 when held; vr_pool_raw its length (vr_rawp its bytes), 0.
var vr_rawp: u64;
fn vr_pool_has(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    return rpool_raw(h32) != 0;
}

fn vr_pool_raw(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let n = rpool_raw(h32);
    vr_rawp = rpool_rawp;
    return n;
}

// The validator's sender recovery workers (node/propose.tl rcw_*) for
// the RPC pool: rpool_prefetch posts a batch's raw transactions to their
// ring (pl_rec_post) before the batch is answered, and pl_admit takes each
// sender from its job (pl_rec_take: by hash, spinning briefly for its
// worker) instead of recovering it on the validator's thread; 99 when
// there is none, it is not done yet or it is a keychain signature's, and
// pl_admit recovers it itself. The job then serves the mempool entry's classification too.
var vr_pf_cur: u64;                // the batch's next job position
var vr_pf_hi: u64;                 // and the end of its jobs
var vr_rec_jp: u64;                // the job pl_rec_take last used + 1
var vr_n_rec: u64;                 // senders taken from jobs
var vr_n_rec_wait: u64;            // of which spun for
var vr_n_rec_miss: u64;            // jobs not done in time: recovered here
const VR_SPIN = 20000;             // reads of a job's done word (some 20 us)
fn pl_rec_on() -> u64 {
    // never from a front worker (node/rpc_workers.tl): the ring is the validator's
    if vr_on == 1 && rcw_n != 0 && rwp_role == 0 {
        return 1;
    }
    return 0;
}

fn pl_rec_batch() -> u64 {
    vr_pf_cur = rcw_post;
    vr_pf_hi = rcw_post;
    vr_rec_jp = 0;
    return 0;
}

// Posts n raw bytes at p (hash h32) as a job: its position + 1, 0 when the
// ring has no free job.
fn pl_rec_post(p: u64, n: u64, h32: u64) -> u64 {
    if vr_on == 0 || rcw_n == 0 || rcw_ro == 1 || n > RCW_PAY || rwp_role == 1 {
        return 0;
    }
    let pos = rcw_post;
    let j = rcw_job(pos);
    if pos >= RCW_N && load64(j + 8) != pos - RCW_N + 1 {
        vt_n_rcw_full = vt_n_rcw_full + 1;
        return 0;
    }
    store64(j + 8, 0);
    mem_copy(j + RCW_HDR, p, n);
    store64(j + 16, n);
    mem_copy(j + 96, h32, 32);
    store64(j, pos + 1);
    rcw_post = pos + 1;
    vr_pf_hi = pos + 1;
    vt_n_rcw_post = vt_n_rcw_post + 1;
    return pos + 1;
}

fn pl_rec_take(h32: u64, out20: u64) -> u64 {
    vr_rec_jp = 0;
    // a front worker's call (vr_fr_one): the sender it recovered
    if vr_fr_e != 0 {
        if (load64(vr_fr_e + 8) & 1) == 1 && mem_eq(vr_fr_e + 16, h32, 32) == 1 {
            mem_copy(out20, vr_fr_e + 48, 20);
            vr_n_fr_rec = vr_n_fr_rec + 1;
            return IF_OK;
        }
        return 99;
    }
    if vr_on == 0 || rcw_n == 0 || vr_pf_cur >= vr_pf_hi || vr_pf_hi > rcw_post {
        return 99;
    }
    // the batch's next job, as a rule; else a few after it
    let p = vr_pf_cur;
    let found = 0;
    while p < vr_pf_hi && p < vr_pf_cur + 64 fuel 64 {
        let jj = rcw_job(p);
        if load64(jj) == p + 1 && mem_eq(jj + 96, h32, 32) == 1 {
            found = 1;
            break;
        }
        p = p + 1;
    }
    if found == 0 {
        return 99;
    }
    vr_pf_cur = p + 1;
    let j = rcw_job(p);
    // a job its worker has not finished is waited for only briefly (a
    // spin, no sleep: a sleep's wake-up costs more than recovering here),
    // then recovered on this thread while the workers go on ahead
    if load64(j + 8) != p + 1 {
        let k = 0;
        while load64(j + 8) != p + 1 && k < VR_SPIN fuel VR_SPIN {
            k = k + 1;
        }
        if load64(j + 8) != p + 1 {
            vr_n_rec_miss = vr_n_rec_miss + 1;
            return 99;
        }
        vr_n_rec_wait = vr_n_rec_wait + 1;
    }
    if load8(j + 56) != 0 {
        return 99;
    }
    mem_copy(out20, j + 32, 20);
    vr_rec_jp = p + 1;
    vr_n_rec = vr_n_rec + 1;
    return load64(j + 24);
}

// A peer's transaction from the intake queue with the sender its pool
// recovered (node/val_glue.tl, channel 6 batches of version 2): pl_admit
// takes it (IF_OK) instead of recovering, else 99. It is the pool's alone:
// it never reaches the builder's sender cache, and the recovery job posted
// for the transaction (vr_claim_jp, linked to its mempool entry) gives the
// builder the sender it recovers itself, before the block takes it.
var vr_claim20: u64;
var vr_claim_jp: u64;
var vr_n_claim: u64;
fn pl_claim_take(h32: u64, out20: u64) -> u64 {
    vr_rec_jp = 0;
    if vr_claim20 == 0 {
        return 99;
    }
    mem_copy(out20, vr_claim20, 20);
    if vr_claim_jp != 0 && vr_claim_jp <= rcw_post && mem_eq(rcw_job(vr_claim_jp - 1) + 96, h32, 32) == 1 {
        vr_rec_jp = vr_claim_jp;
    }
    vr_n_claim = vr_n_claim + 1;
    return IF_OK;
}

// The builder's sender cache (node/mempool.tl sc_*) for pl_admit: the
// sender it holds for hash h32 into out20 (IF_OK), else 99; and a sender
// pl_admit found for decoded tx t (with the keychain fields recover_sender
// left, for a 0x76 one), kept for the mempool entry's classification.
fn pl_sc_take(h32: u64, out20: u64) -> u64 {
    let e = sc_get(h32);
    if e == 0 {
        return 99;
    }
    mem_copy(out20, e + 32, 20);
    return IF_OK;
}

fn pl_sc_note(t: u64, h32: u64, from20: u64) -> u64 {
    let kc = 0;
    if TxType(po[t]) == TxType.Tempo && sg_user != 0 {
        kc = 1;
    }
    return sc_put(h32, from20, kc, sg_prim, sh_buf + 64);
}

// 1 when the mempool dropped or refused a transaction since the last call
// (strikes, time to live, a full ring, one it could not decode): node/
// rpc_pool.tl then offers its pending entries again after the block.
var vr_lost: u64;
fn pl_sink_lost() -> u64 {
    let d = mp_n_strike + mp_n_old + mp_n_full + mp_n_refuse + mp_n_bad + 1;
    if d == vr_lost {
        return 0;
    }
    vr_lost = d;
    return 1;
}

fn pl_sink_del(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let s = mp_find(h32);
    if s != MP_NONE {
        mp_drop(s);
        vr_n_del = vr_n_del + 1;
    }
    return 0;
}

@legacy;
