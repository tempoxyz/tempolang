// Asynchronous verification of peers' proposals (node lane,
// drivers/sx_validator.tl through node/val_glue.tl).
//
// node_verify executed a proposal on the validator's one thread: with
// TL_PAR the persistent workers (node/vpx.tl) ran its transactions from its
// arrival, but the verifier still replayed their records, ran the rest and
// computed the roots there, so votes, the RPC and gossip waited behind
// every block (most of the main loop's turns over 200 ms at 10k offered).
// Here node_verify forks a child that verifies the block on its copy of
// the state, as the forked builder builds (node/propose.tl pr_fork), and
// answers 2 (pending) at once; the validator keeps handling messages. The
// child leaves in a shared mapping its verdict, the block's overlay as a
// write set (state_full ovl_dump) and the receipts the RPC takes from its
// execution (voter.tl vt_rx_*). When the child is done, node_idle asks the
// voter again (sx_on_timeout): node_verify seals the overlay from the
// write set (ovl_load) without executing the block, marks it verified and
// the voter casts its notarize vote. An invalid block needs no write set.
// The child verifies with the TL_PAR workers the block was handed to (it
// takes their records as the verifier would: the hand comes first, and no
// other block is handed while it runs); it logs nothing to their overlay
// mirror, which gets the overlay when the validator seals it.
//
// Only a block whose parent is the committed tip or a kept overlay (one
// block to execute) and that carries at least TL_AVF_MIN transactions
// (default AVF_MIN) goes to a child; anything else, and a child that
// failed, could not dump its write set (a code change: ovl_dump carries no
// code) or ran past AVF_WAIT_MS, is verified here as before. One child at
// a time: a proposal asked for while it runs is pending until it is done.
// node_finalized, node_propose and node_certify of the child's block (or a
// descendant) wait for it (avf_settle) instead of executing the block a
// second time. TL_AVF=0 verifies on the thread as before. The validator's
// run turns it on (val_glue node_start, after the catch-up); TL_AVF_CU=1
// (tests) has the catch-up verify every block through a child first.
// TL_AVF_CANARY=1 (tests): the validator seals the parent's state as the
// block's overlay, without the write set, which must break a chain.
//
// Mapping header: 0 generation, 8 state (1 verifying, 2 done, 3 failed:
// verify here), 16 verdict, 24 import code, 32 write set length, 40 the
// block's vt_apply us, 48 its transactions, 56 receipts kept (1), 64 their
// block number, 72 transactions, 80 log bytes, 88 how far the execution
// got, 96 TL_PAR blocks, 104 records replayed, 112 txs run alone, 120 the
// child's ms; the digest at 128; the write set at AVF_HDR, the receipts
// (senders, receipts, logs) at AVF_WS.

const AVF_SZ = 536870912;        // shared, touched as used
const AVF_HDR = 4096;
const AVF_WS = 268435456;
const AVF_MIN = 256;
const AVF_WAIT_MS = 3000;
var avf_on: u64;                 // 1: the validator's run (node_start)
var avf_min: u64;
var avf_can: u64;
var avf_cu: u64;                 // TL_AVF_CU=1 (tests): the catch-up verifies through children
var avf_m: u64;                  // the shared mapping, 0 none
var avf_pid: u64;                // the child (running or exited), 0 none
var avf_gen: u64;
var avf_t0: u64;
var avf_dig: [u8; 32];           // its block
var avf_par: [u8; 32];           // and that block's parent
var avf_told: u64;               // its end was reported to node_idle
var avf_ts: [u8; 16];
var avf_k1: [u8; 8] = "TL_AVF=";
var avf_k2: [u8; 16] = "TL_AVF_MIN=";
var avf_k3: [u8; 16] = "TL_AVF_CANARY=";
var avf_k4: [u8; 16] = "TL_AVF_CU=";
// Counters (val_glue's stats line).
var avf_n_fork: u64;             // children started
var avf_n_took: u64;             // verdicts taken from them
var avf_n_bad: u64;              // of those, invalid blocks
var avf_n_lost: u64;             // children failed or past AVF_WAIT_MS: verified here
var avf_n_busy: u64;             // asks answered pending while another child ran
var avf_n_settle: u64;           // waits for a child (finalize, propose, certify)
var avf_ms_max: u64;             // the longest child (ms)

// The settings and the mapping, once (val_glue node_start).
fn avf_init() -> u64 {
    if avf_m != 0 {
        return 0;
    }
    let cap = 1048576;
    let b = mmap(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(imp_px_env), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 0 {
        while n < cap fuel 1024 {
            let r = syscall6(0, fd, b + n, cap - n, 0, 0, 0);
            if slt(r, 1) == 1 {
                break;
            }
            n = n + r;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    let on = imp_px_getenv(b, n, bufaddr(avf_k1), 7, 1);
    avf_min = imp_px_getenv(b, n, bufaddr(avf_k2), 11, AVF_MIN);
    avf_can = imp_px_getenv(b, n, bufaddr(avf_k3), 14, 0);
    avf_cu = imp_px_getenv(b, n, bufaddr(avf_k4), 10, 0);
    syscall6(11, b, cap, 0, 0, 0, 0);
    if avf_min == 0 {
        avf_min = 1;
    }
    if on == 0 || ovl_on() == 0 {
        avf_cu = 0;
        return 0;
    }
    let m = syscall6(9, 0, AVF_SZ, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        avf_cu = 0;
        return 0;
    }
    avf_m = m;
    return 0;
}

// 1 while a child verifies.
fn avf_busy() -> u64 {
    if avf_pid == 0 {
        return 0;
    }
    if load64(avf_m) != avf_gen || load64(avf_m + 8) != 1 {
        return 0;
    }
    return 1;
}

// 1 when a child verifies (or verified, not taken yet) the block of d.
fn avf_has(d: u64) -> u64 {
    if avf_pid == 0 || mem_eq(bufaddr(avf_dig), d, 32) == 0 {
        return 0;
    }
    return 1;
}

// 1 once, when the child's work ended (node_idle then asks the voter
// again); a child past AVF_WAIT_MS is reported too (and stopped then).
fn avf_ready() -> u64 {
    if avf_pid == 0 || avf_told == 1 {
        return 0;
    }
    if avf_busy() == 1 && imp_now_ms() < avf_t0 + AVF_WAIT_MS {
        return 0;
    }
    avf_told = 1;
    return 1;
}

fn avf_reap() -> u64 {
    if avf_pid != 0 {
        if avf_busy() == 1 {
            syscall6(62, avf_pid, 9, 0, 0, 0, 0);    // kill, SIGKILL
        }
        syscall6(61, avf_pid, 0, 0, 0, 0, 0);        // wait4
        avf_pid = 0;
    }
    return 0;
}

// The child: verifies and reports, then exits.
fn avf_child(parent: u64, digest: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);                 // PR_SET_PDEATHSIG, SIGKILL
    ovl_mirror(0, 0, 0, 0, 0);                       // the validator mirrors the overlay it seals
    rcw_ro = 1;                                      // the recovery ring's posts are the validator's
    let h = avf_m;
    let t0 = imp_now_ms();
    let pb = imp_px_blocks;
    let pp = imp_px_rep;
    let pn = imp_px_run;
    let vx0 = vt_vx_n;
    let r = vt_node_verify(parent, digest);
    let st = 3;
    store64(h + 16, r);
    store64(h + 24, vt_last_code);
    store64(h + 96, imp_px_blocks - pb);
    store64(h + 104, imp_px_rep - pp);
    store64(h + 112, imp_px_run - pn);
    if vt_vx_n > vx0 {
        store64(h + 40, vt_vx_last);
        store64(h + 48, vt_vx_ltx);
    }
    if r == 0 {
        st = 2;
    } else if r == 1 {
        let w = ovl_dump(digest, h + AVF_HDR, AVF_WS - AVF_HDR);
        if w != 18446744073709551615 {
            store64(h + 32, w);
            store64(h + 56, 0);
            if vt_rx_load(digest) == 1 && imp_kept_n * 64 + imp_kept_used <= AVF_SZ - AVF_WS {
                let x = h + AVF_WS;
                let n = imp_kept_n;
                mem_copy(x, imp_senders, n * 32);
                mem_copy(x + n * 32, imp_kept, n * 32);
                mem_copy(x + n * 64, imp_kept_logs, imp_kept_used);
                store64(h + 64, imp_kept_num);
                store64(h + 72, n);
                store64(h + 80, imp_kept_used);
                store64(h + 88, imp_exec_reached);
                store64(h + 56, 1);
            }
            st = 2;
        }
    }
    store64(h + 120, imp_now_ms() - t0);
    store64(h + 8, st);
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Starts a child on the block of digest on parent; 1 started.
fn avf_start(parent: u64, digest: u64) -> u64 {
    avf_reap();
    let h = avf_m;
    avf_gen = avf_gen + 1;
    store64(h, avf_gen);
    store64(h + 8, 1);
    store64(h + 40, 0);
    store64(h + 48, 0);
    mem_copy(h + 128, digest, 32);
    mem_copy(bufaddr(avf_dig), digest, 32);
    mem_copy(bufaddr(avf_par), parent, 32);
    flush();
    avf_t0 = imp_now_ms();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        avf_child(bufaddr(avf_par), bufaddr(avf_dig));
    }
    if pid > 18446744073709547520 {
        return 0;
    }
    avf_pid = pid;
    avf_told = 0;
    avf_n_fork = avf_n_fork + 1;
    return 1;
}

// The finished child's work for slot s: 1 the block is verified and kept
// as its overlay (its receipts kept for the RPC), 0 invalid, 3 not taken
// (verify it here).
fn avf_take(s: u64) -> u64 {
    let h = avf_m;
    let st = load64(h + 8);
    if load64(h) != avf_gen {
        st = 3;
    }
    let ms = imp_now_ms() - avf_t0;
    avf_reap();
    if ms > avf_ms_max {
        avf_ms_max = ms;
    }
    if st != 2 || mem_eq(vt_dig + s * 32, bufaddr(avf_dig), 32) == 0 {
        avf_n_lost = avf_n_lost + 1;
        return 3;
    }
    imp_px_blocks = imp_px_blocks + load64(h + 96);  // the child's TL_PAR counts
    imp_px_rep = imp_px_rep + load64(h + 104);
    imp_px_run = imp_px_run + load64(h + 112);
    if load64(h + 48) > 0 || load64(h + 40) > 0 {
        vt_vx_n = vt_vx_n + 1;
        vt_vx_us = vt_vx_us + load64(h + 40);
        vt_vx_tx = vt_vx_tx + load64(h + 48);
        vt_vx_last = load64(h + 40);
        vt_vx_ltx = load64(h + 48);
    }
    vt_n_exec = vt_n_exec + 1;
    let r = load64(h + 16);
    if r == 0 {
        vt_st[s] = VT_INVALID;
        vt_code[s] = load64(h + 24);
        vt_last_code = vt_code[s];
        avf_n_took = avf_n_took + 1;
        avf_n_bad = avf_n_bad + 1;
        return 0;
    }
    if vt_st[s] == VT_VALID || ovl_has(bufaddr(avf_dig)) == 1 {
        avf_n_took = avf_n_took + 1;
        return 1;
    }
    // the overlay on the parent's: the parent may have become the tip meanwhile
    let par = bufaddr(avf_par);
    let at = par;
    if vt_have_tip == 1 && mem_eq(par, vt_tip, 32) == 1 {
        at = vt_tip;
    } else if ovl_has(par) == 0 {
        avf_n_lost = avf_n_lost + 1;
        return 3;
    }
    state_abort();
    let ok = 0;
    if ovl_open(at) == IF_OK && state_begin_block(vt_num[s], 0) == IF_OK {
        let wn = load64(h + 32);
        if avf_can == 1 {
            wn = 0;
        }
        if ovl_load(h + AVF_HDR, wn) == IF_OK && ovl_seal(bufaddr(avf_dig)) == IF_OK {
            ok = 1;
        }
    }
    vt_rewind();
    if ok == 0 {
        avf_n_lost = avf_n_lost + 1;
        return 3;
    }
    vt_st[s] = VT_VALID;
    vt_code[s] = 0;
    if load64(h + 56) == 1 {
        let n = load64(h + 72);
        let x = h + AVF_WS;
        mem_copy(imp_senders, x, n * 32);
        mem_copy(imp_kept, x + n * 32, n * 32);
        mem_copy(imp_kept_logs, x + n * 64, load64(h + 80));
        imp_kept_num = load64(h + 64);
        imp_kept_n = n;
        imp_kept_used = load64(h + 80);
        imp_kept_over = 0;
        imp_exec_reached = load64(h + 88);
        vt_rx_save(bufaddr(avf_dig), imp_exec_reached);
    }
    avf_n_took = avf_n_took + 1;
    return 1;
}

// node_verify of digest on parent (the glue set the consensus context and
// handed the block to the TL_PAR workers): 0, 1 or 2 as node_verify, or 3
// when it is verified on this thread as before.
fn avf_verify(parent: u64, digest: u64) -> u64 {
    if avf_on == 0 || avf_m == 0 {
        return 3;
    }
    let s = vt_find(digest);
    if s == VT_NONE {
        return 3;
    }
    if avf_pid != 0 && mem_eq(bufaddr(avf_dig), digest, 32) == 1 {
        if avf_busy() == 1 {
            if imp_now_ms() < avf_t0 + AVF_WAIT_MS {
                return 2;
            }
            avf_reap();
            avf_n_lost = avf_n_lost + 1;
            return 3;
        }
        if mem_eq(vt_par + s * 32, bufaddr(avf_par), 32) == 0 || mem_eq(parent, bufaddr(avf_par), 32) == 0 {
            avf_reap();
            return 3;
        }
        if avf_take(s) == 3 {
            return 3;
        }
        // the consensus context against the voter's (the block executed)
        return vt_node_verify(parent, digest);
    }
    if vt_st[s] != VT_HAVE || ovl_has(digest) == 1 || mem_eq(vt_par + s * 32, parent, 32) == 0 {
        return 3;
    }
    if (vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0) && ovl_has(parent) == 0 {
        return 3;
    }
    if avf_busy() == 1 {
        if imp_now_ms() < avf_t0 + AVF_WAIT_MS {
            avf_n_busy = avf_n_busy + 1;
            return 2;
        }
        avf_reap();
        avf_n_lost = avf_n_lost + 1;
    }
    if vt_decode(vt_raw[s], vt_len[s]) != 0 {
        return 3;
    }
    if pl[fld(0, B_TXS)] < avf_min {
        return 3;
    }
    // a finished child's block that nobody asked for since: kept if it can be
    avf_settle_done();
    if avf_start(parent, digest) == 0 {
        return 3;
    }
    return 2;
}

// The finished child's block, when the validator still holds it unverified,
// is taken (its overlay sealed) rather than lost.
fn avf_settle_done() -> u64 {
    if avf_pid == 0 || avf_busy() == 1 {
        return 0;
    }
    let s = vt_find(bufaddr(avf_dig));
    if s == VT_NONE || vt_st[s] != VT_HAVE || mem_eq(vt_par + s * 32, bufaddr(avf_par), 32) == 0 {
        avf_reap();
        return 0;
    }
    avf_take(s);
    return 1;
}

// Before the validator executes the block of digest d or a descendant of it
// (finalizing, building on it, certifying it): when a child verifies d or
// one of d's unfinalized ancestors, its work is waited for and taken.
fn avf_settle(d: u64) -> u64 {
    if avf_pid == 0 {
        return 0;
    }
    let cur = d;
    let k = 0;
    let hit = 0;
    while k < VT_DEPTH fuel VT_DEPTH {
        if mem_eq(cur, bufaddr(avf_dig), 32) == 1 {
            hit = 1;
            break;
        }
        if vt_have_tip == 1 && mem_eq(cur, vt_tip, 32) == 1 {
            break;
        }
        let s = vt_find(cur);
        if s == VT_NONE {
            break;
        }
        cur = vt_par + s * 32;
        k = k + 1;
    }
    if hit == 0 {
        return 0;
    }
    if avf_busy() == 1 {
        avf_n_settle = avf_n_settle + 1;
        while avf_busy() == 1 && imp_now_ms() < avf_t0 + AVF_WAIT_MS fuel 100000000 {
            store64(bufaddr(avf_ts), 0);
            store64(bufaddr(avf_ts) + 8, 200000);    // 0.2 ms
            syscall6(35, bufaddr(avf_ts), 0, 0, 0, 0, 0);
        }
        if avf_busy() == 1 {
            avf_reap();
            avf_n_lost = avf_n_lost + 1;
            return 0;
        }
    }
    avf_told = 1;
    return avf_settle_done();
}

// The catch-up's block (TL_AVF_CU=1, tests): verified through a child,
// waited for, its overlay sealed, before vg_commit commits it.
fn avf_catchup(digest: u64) -> u64 {
    if avf_cu == 0 || avf_m == 0 {
        return 0;
    }
    let s = vt_find(digest);
    if s == VT_NONE || vt_st[s] != VT_HAVE || ovl_has(digest) == 1 {
        return 0;
    }
    let par = vt_par + s * 32;
    if vt_have_tip == 0 || mem_eq(par, vt_tip, 32) == 0 {
        return 0;
    }
    if vt_decode(vt_raw[s], vt_len[s]) != 0 || pl[fld(0, B_TXS)] < avf_min {
        return 0;
    }
    vpx_want(digest, 0);
    mem_copy(bufaddr(avf_par), par, 32);
    if avf_start(bufaddr(avf_par), digest) == 0 {
        return 0;
    }
    return avf_settle(digest);
}

@legacy;
