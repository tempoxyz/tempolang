// mc_voter: the voter's sender workers (src-tl/node/voter.tl, "the sender
// workers") under the model checker (src-tl/tests/mc.tl). The validator's
// thread posts jobs into a shared ring (vs_post: the job's bytes, length,
// code and hash, then its position + 1 last), wakes the workers on the
// ring's eventcount (vs_wake: the count bumped, then FUTEX_WAKE) and takes
// a done job's sender (vs_take: the done word, then the code and sender);
// worker w takes positions w, w + W, ... (vs_worker: the count read before
// the job's posted word, the futex compares it), recovers each sender
// (queued, srq_arm; one srq_flush a batch), stores the code and then the
// done word, after the job's keys-cache and replay-cache entries (TL_XK).
// tests/conc/voter.files keeps the real vs_job, vs_wakew, vs_worker,
// vs_one, vs_recip_xk, vs_rc_make, vs_post, vs_wake, vs_xic_ahead and
// vs_take of that file at their own lines, node/rlp.tl's mem_copy,
// lib/mem.tl's mem_sl and mem_eq and node/import.tl's imp_px_futex; the
// stubs below stand for what the protocol does not own (the transaction's
// decode, the sender's recovery and its batch queue, the clock, getppid, and
// the keys-cache and replay-cache entries' contents).
//
//   mc_voter W B J PB RUNS TOUT SW MID WAIT EMPTY DIE NOQ XK
//     the poster (participant 0) posts B blocks of J transactions (vs_post
//     each, as vt_vs_block does: one not posted because its slot is still
//     with its worker is left out), wakes the workers at each block's end
//     (vs_wake) and takes every posted job's sender (vs_take, its deadline
//     WAIT clock reads away: a job not done by then is late, as in the
//     node); W workers (participants 1..W) run vs_worker. MID: vs_post's
//     mid-block wake every MID posts (0: 32, the node's). EMPTY 1: before each
//     block a block with nothing to post (its vs_wake wakes the workers
//     with no new job). DIE 1: the poster dies after its first post, before
//     any wake: the workers must leave on their own (vs_worker's parent
//     check after 64 idle waits, past their 50 ms timeouts: TOUT 1). DIE 2:
//     the last worker dies in its first job's decode: the poster must not
//     wait for it, and nobody may take a sender it did not store. NOQ 1:
//     the recovery is not queued (TL_SIGBATCH off: vs_worker stores the
//     code itself). XK 1: TL_XK=1, the node's default (the keys-cache
//     and replay-cache entries made and handed on; their stand-ins
//     below). SW 1: every shared word has one writer (the done word
//     only its worker's, when W divides the ring's VS_N; vs_post reset it
//     too until that was found here: tests/conc/cases vs_done_writers).
//
// Checks: the length, the transaction's bytes and its hash are data, the
// code and sender data whose writer changes hands (the worker, then the
// next post into the slot; a slot's worker changes when W does not divide
// VS_N), so a job read before its post or a result read before its done
// word is a race; check 1: a worker decoded a job that is not one whole
// posted transaction; check 2: vs_take gave a sender that is not its
// transaction's; check 3: vs_take gave the sender of a transaction whose
// recovery failed. With TOUT 0 no futex wait times out, so a lost wake is a
// deadlock (a worker asleep with its next job posted). The node's workers
// never end; here a worker about to sleep for a position past the poster's
// last leaves (mvs_end), so every other sleep must be woken.

const MVS_TL = 16;              // bytes a transaction
var mvs_w: u64;
var mvs_b: u64;
var mvs_j: u64;
var mvs_mid: u64;
var mvs_wait: u64;
var mvs_empty: u64;
var mvs_die: u64;
var mvs_noq: u64;
var mvs_hp: u64;                // the harness page (quiet): 0 the poster's last position + 1 (unbounded until set)
var mvs_clk: u64;
var mvs_tx: [u8; 64];           // the poster's transaction bytes (private)
var mvs_h: [u8; 32];            // and its hash
var mvs_out: [u8; 32];          // a sender vs_take gave
var mvs_p1: [u64; 16];          // per job of the block: vs_post's answer
var mvs_kk: [u64; 16];          // and its transaction

enum IfRes {
    Ok,
    Unavailable,
    Invalid,
    NotPrecompile,
}

// ---- stubs for what the kept functions call ----

@trusted("mc harness: nd_mmap_shared's stand-in: mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE), shared with the participants forked after it; halts when it fails") @span(return, n) fn mvs_shm(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        exit(96);
    }
    return p;
}

// The worker, about to sleep for position p (it read the count, then found
// p not posted), leaves when p is past the poster's last position: the
// poster sets that count (quiet, at once) before its last block's bump and
// wake, so a worker that still reads it unbounded here read the count
// before that bump and is woken by its wake; one that leaves had no job to
// come (it would sleep until the next block). Its end is the participant's.
@trusted("mc harness: the harness page's first word (quiet, mapped before the fork)") fn mvs_end(p: u64) -> u64 {
    if p >= load64(mvs_hp) {
        mch_exit(0);
    }
    return 0;
}

// vs_worker's exit: the participant's end, as mc_part ends one.
@trusted("mc harness: a participant's exit as its end, as mc_part ends one") fn mch_exit(code: u64) -> ! {
    if mc_me != 0 {
        let p = mc_me - 1;
        mc_ev(p, ME_EXIT, 0, 0, 0);
        pws(p, PS_STATE, MCP_DONE);
        mc_sched(p);
        mc_me = 0;
    }
    return mc_exit_now(code);
}

// getppid: the poster's pid while it runs, init's once it died or ended.
@trusted("mc harness: getppid from the MC page's process blocks") fn nd_getppid() -> u64 {
    if mc_me != 0 && mc_alive(0) == 0 {
        return 1;
    }
    return vs_ppid;
}

// vs_post's mid-block wake: every MID posts (vs_p % 32 == 0 in the node).
@trusted("mc harness: mvs_mid is never 0 (main)") fn mvs_midw(p: u64) -> u64 {
    if mvs_mid != 0 && p % mvs_mid == 0 {
        return 1;
    }
    return 0;
}

// The monotonic clock in us: one tick a read (vs_take's deadline is WAIT
// reads away).
@trusted("mc harness: imp_now_us's stand-in, a private counter") fn imp_now_us() -> u64 {
    mvs_clk = wadd(mvs_clk, 1);
    return mvs_clk;
}

// Transaction k's bytes: byte 0 is k (below 128: a typed transaction, so
// vs_post puts it inside a string header), byte i its own function of k.
@trusted("mc harness") fn mvs_byte(k: u64, i: u64) -> u64 {
    if i == 0 {
        return k & 127;
    }
    return wadd(wmul(k, 7), i) & 255;
}

@trusted("mc harness: transaction k's bytes and hash into the poster's private buffers") fn mvs_mk(k: u64) -> u64 {
    let i = 0;
    while i < MVS_TL fuel MVS_TL {
        store8(bufaddr(mvs_tx) + i, mvs_byte(k, i));
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        store64(bufaddr(mvs_h) + 8 * i, mc_mix(wadd(wmul(k, 4), i)));
        i = i + 1;
    }
    return 0;
}

// The worker's decode of the job's item (vt_decode_tx's stand-in): the
// header and every byte read (data), check 1 when they are not one
// transaction's; the transaction (its k) as the decoded one.
@trusted("mc harness: vt_decode_tx's stand-in over the job's item (data words)") fn vt_decode_tx(p: u64, len: u64) -> u64 {
    if mvs_die == 2 && mc_me == mvs_w + 1 {
        mc_die();
    }
    let h = mc_ld(0, p, 1);
    if len != MVS_TL + 1 || h != 128 + MVS_TL {
        mc_fail(1, h, len);
        return 0;
    }
    let k = mc_ld(0, p + 1, 1);
    let i = 1;
    while i < MVS_TL fuel MVS_TL {
        let b = mc_ld(0, p + 1 + i, 1);
        if b != mvs_byte(k, i) {
            mc_fail(1, k, i);
        }
        i = i + 1;
    }
    if k == 0 {
        mc_fail(1, 0, 0);
    }
    return k;
}

// Transaction k's sender into out20 (its recovery fails, code 2, for every
// fifth one): two words and four bytes.
@trusted("mc harness: a sender's 20 bytes stored through the hooks") fn mvs_recover(k: u64, out20: u64) -> u64 {
    if k % 5 == 0 {
        return 2;
    }
    mc_hst(out20, mc_mix(wadd(k, 1000)));
    mc_hst(out20 + 8, mc_mix(wadd(k, 2000)));
    let i = 0;
    while i < 4 fuel 4 {
        mc_st(0, out20 + 16 + i, wadd(k, i) & 255, 1);
        i = i + 1;
    }
    return 0;
}

// crypto/hooks.tl's batch queue: srq_arm arms it for a destination, the
// next recovery into exactly that destination is queued (answers 0 at once,
// srq_n grows), srq_flush recovers the queue, writes each valid sender and
// leaves each code in srq_rc.
var srq_on: u64;
var srq_dst: u64;
var srq_n: u64;
var srq_out: [u64; 256];
var srq_k: [u64; 256];
var srq_rc: [u64; 256];

@trusted("mc harness: crypto/hooks.tl's srq_arm") fn srq_arm(dst: u64) -> u64 {
    srq_on = 1;
    srq_dst = dst;
    return srq_n;
}

@trusted("mc harness: crypto/hooks.tl's srq_disarm") fn srq_disarm() -> u64 {
    srq_on = 0;
    srq_dst = 0;
    return 0;
}

@trusted("mc harness: recover_sender's stand-in: queued when armed for out20 (NOQ 0), else at once") fn recover_sender(t: u64, out20: u64) -> u64 {
    if mvs_noq == 0 && srq_on == 1 && srq_dst == out20 && srq_n < 256 {
        srq_out[srq_n] = out20;
        srq_k[srq_n] = t;
        srq_n = srq_n + 1;
        return 0;
    }
    return mvs_recover(t, out20);
}

@trusted("mc harness: crypto/hooks.tl's srq_flush over the stand-in's recovery") fn srq_flush() -> u64 {
    let n = srq_n;
    srq_n = 0;
    let i = 0;
    while i < n && i < 256 fuel 256 {
        srq_rc[i] = mvs_recover(srq_k[i], srq_out[i]);
        i = i + 1;
    }
    return n;
}

// The keys-cache and replay-cache entries the workers make (xe/xe_idx.tl
// xic_make, xrc_make; TL_XK=1, the node's default, set in mch_setup) and
// vs_take hands on (xic_put, xrc_put, xic_pf/xrc_pf through vs_xic_ahead):
// one word of the entry written by its job's worker (data, before the done
// word) and read by the poster (after it), so an entry read before its job
// is done is a race. vs_rc_keep's stand-in keeps an 8-byte payload past the
// job's item and its length at VS_RC + 88, as the node's does for a 0x76
// transaction, so the real vs_rc_make builds the replay entry from it.
const XIC_E = 128;              // xe/xe_idx.tl's
const XRC_E = 160;              // xe/xe_idx.tl's
@trusted("mc harness: xe_idx.tl's xic_make, one entry word through the hooks") fn xic_make(a20: u64, e: u64) -> u64 {
    mc_hst(e, mc_ld(0, a20, 8));
    return 0;
}
@trusted("mc harness: xe_idx.tl's xic_put, the entry's word read through the hooks") fn xic_put(e: u64) -> u64 {
    mc_hld(e);
    return 0;
}
@trusted("mc harness: xe_idx.tl's xic_pf, the entry's word read through the hooks") fn xic_pf(e: u64) -> u64 {
    mc_hld(e);
    return 0;
}
@trusted("mc harness: xe_idx.tl's xrc_make, one entry word (the payload's first) through the hooks") fn xrc_make(e: u64, p: u64, n: u64) -> u64 {
    mc_hst(e, wadd(mc_hld(p), n));
    return 0;
}
@trusted("mc harness: xe_idx.tl's xrc_put, the entry's word read through the hooks") fn xrc_put(e: u64) -> u64 {
    mc_hld(e);
    return 0;
}
@trusted("mc harness: xe_idx.tl's xrc_pf, the entry's word read through the hooks") fn xrc_pf(e: u64) -> u64 {
    mc_hld(e);
    return 0;
}
@trusted("mc harness: vs_rc_keep's stand-in: an 8-byte payload past the job's item, its length at VS_RC + 88") fn vs_rc_keep(j: u64, t: u64, len: u64) -> u64 {
    if len > VS_ROOM - 28 {
        return 0;
    }
    mc_hst(j + VS_ITEM + len, mc_mix(wadd(t, 3000)));
    mc_hst(j + VS_RC + 88, 8);
    return 1;
}
@trusted("mc harness: node/hex.tl's hd_copy, its first word through the hooks (the rest is not the protocol's)") fn hd_copy(d: u64, s: u64, n: u64) -> u64 {
    if n >= 8 {
        mc_hst(d, mc_hld(s));
    }
    return 0;
}


// ---- the harness ----

@trusted("mc harness: the run root's setup: the ring as vt_vs_start maps it, then the regions") fn mch_setup() -> u64 {
    vs_ring = mvs_shm(VS_RING);
    vs_n = mvs_w;
    vs_ppid = 4242;
    vs_p = 0;
    mvs_hp = mvs_shm(4096);
    store64(mvs_hp, 18446744073709551615);
    mc_shared(vs_ring, VS_RING);
    let s = 0;
    while s < VS_N fuel VS_N {
        let j = vs_ring + s * VS_JOB;
        mc_data(j + 16, 8);
        mc_handoff(j + 24, 32);
        mc_data(j + 64, VS_JOB - 64);
        s = s + 1;
    }
    mc_quiet(mvs_hp, 4096);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 1 + mvs_w;
}

@trusted("mc harness: the poster's blocks on the real vs_post, vs_wake and vs_take") fn mvs_poster() -> u64 {
    let k = 1;
    let b = 0;
    while b < mvs_b && b < 8 fuel 8 {
        if mvs_empty == 1 {
            vs_wake();
        }
        let j = 0;
        while j < mvs_j && j < 16 fuel 16 {
            mvs_mk(k);
            mvs_p1[j] = vs_post(bufaddr(mvs_h), bufaddr(mvs_tx), MVS_TL);
            mvs_kk[j] = k;
            if mvs_die == 1 {
                mc_die();
            }
            k = k + 1;
            j = j + 1;
        }
        if b + 1 == mvs_b {
            store64(mvs_hp, vs_p);
        }
        vs_wake();
        j = 0;
        while j < mvs_j && j < 16 fuel 16 {
            let p1 = mvs_p1[j];
            if p1 != 0 {
                let kk = mvs_kk[j];
                mvs_mk(kk);
                let got = vs_take(p1, bufaddr(mvs_h), bufaddr(mvs_out), wadd(imp_now_us(), mvs_wait));
                if got == 1 {
                    if kk % 5 == 0 {
                        mc_fail(3, kk, p1);
                    }
                    if load64(bufaddr(mvs_out)) != mc_mix(wadd(kk, 1000)) || load64(bufaddr(mvs_out) + 8) != mc_mix(wadd(kk, 2000)) || load8(bufaddr(mvs_out) + 19) != (wadd(kk, 3) & 255) {
                        mc_fail(2, kk, p1);
                    }
                }
            }
            j = j + 1;
        }
        b = b + 1;
    }
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mvs_poster();
    }
    vs_worker(p - 1, mvs_w, 0);
    return 0;
}

fn main() -> u64 {
    mvs_w = mv_argnum(1, 1);
    mvs_b = mv_argnum(2, 1);
    mvs_j = mv_argnum(3, 2);
    let pb = mv_argnum(4, 2);
    let runs = mv_argnum(5, 1000000);
    let tout = mv_argnum(6, 0);
    let sw = mv_argnum(7, 0);
    mvs_mid = mv_argnum(8, 32);
    mvs_wait = mv_argnum(9, 0);
    mvs_empty = mv_argnum(10, 0);
    mvs_die = mv_argnum(11, 0);
    mvs_noq = mv_argnum(12, 0);
    vs_xk = mv_argnum(13, 0);
    if mvs_mid == 0 {
        mvs_mid = 32;
    }
    if mvs_w == 0 || mvs_w > 3 || mvs_b == 0 || mvs_b > 8 || mvs_j == 0 || mvs_j > 16 {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, sw);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(4);
    }
    return r;
}
