// xe_rl.tl: x3_prep's recovery lanes, work-stealing (prefix xrl_).
//
// x3_prep's per-signature work after the walk (the signing hash, the
// sender's recovery, the replay hash keccak256(payload || sender) and the
// seen key keccak256(replay || u(1)): ~5 us a transaction, most of the
// leader's prep) runs on XRL lanes: worker processes forked once at startup
// (xrl_start, without the node's large private mappings: xe_x4.tl
// x4_fork_skip) that share one mapping with the leader.
//
// A round: the leader (xe_x3.tl xq_stage) stages each entry in the mapping
// (its descriptor and payload: written by the leader only, never by a
// lane), then posts the round's number and entry count to every worker.
// The entries are cut into pieces of XRL_PC signatures (a full batch for
// the 8-way keccak and IFMA recovery). Every party (the leader is party 0,
// worker w party w + 1) walks the pieces once, worker w from its own
// starting piece, and takes each piece whose claim word does not hold the
// round yet: it stores the round there and runs the piece. Two parties may
// race to one piece and both run it; each writes only its own results.
//
// Results are lane-private and round-tagged: party q writes piece p's
// results into its own area (XRL_R + XRL_RQ q) and then, after a fence,
// the round into its own tag word for p. The leader reads a piece's results
// from a party whose tag for it holds the round, so it never reads a
// result another round, or a late worker, wrote: a party writes its area
// only for pieces it runs, a tag only after the data, and never runs a
// piece twice in one round. A piece no party answered for within
// XRL_WAIT_NS after the leader's own walk the leader runs again itself
// into its own area; its descriptors and payloads are the leader's and no
// lane writes them, so a stalled worker can never change what the leader
// reads, and the lanes stay on. A worker that reads a round's inputs while
// the leader already stages the next one (a stalled worker) computes
// garbage into its own area under the old round's tag, which nobody reads:
// it checks every offset and length it reads before using it, and stops
// its walk as soon as its control word moves on.
//
// Every output is a function of its entry's bytes alone (keccak256_many,
// ecrecover_address_batch with srq_flush's validity rule: ok and low s), so
// the results are the sequential passes'. A forked child of the leader
// (another pid) and small batches run the passes themselves (xe_x3.tl). An
// idle worker spins XRL_SPIN pauses, then sleeps on its control word
// (futex).

@deterministic;

const XRL_MAXW = 31;                // workers at most (TL_XRL_N=<n>: up to n)
const XRL_DEFW = 23;                // workers at most without TL_XRL_N (prep best at 23 on 96 CPUs)
const XRL_NQ = 32;                  // parties: the leader and XRL_MAXW workers
const XRL_SH = 8388608;             // the shared mapping: two banks
const XRL_BK = 4194304;             // bank b (round rd's: rd & 1) at XRL_BK b, its offsets below
const XRL_H = 2048;                 // a bank's header (XRL_HN bytes): 0 its round, 8 its entries, 16-48 xe_fe_cfg's five values, 64 + 8 w worker w's first piece
const XRL_HN = 320;                 // 64 + 8 XRL_MAXW, rounded up
const XRL_C = 64;                   // worker w's control line at XRL_C * w (in bank 0's first XRL_H bytes): 0 the last round posted, 8 1 while it sleeps, 16 the workers posted to
const XRL_PC = 8;                   // signatures a piece
const XRL_NP = 32;                  // pieces at most (EB_MAX / XRL_PC)
const XRL_D = 4096;                 // entry e's descriptor at XRL_D + 128 e: 0 data offset, 8 payload length, 16 parity, 24 kind (0 recover, 1 sender known, 2 invalid parity), 32 r, 64 s, 96 the known sender, 120 walk (1: the data are the raw bytes, x3_walk's walk is the lane's: xrl_wk)
const XRL_CL = 36864;               // piece p's claim word at XRL_CL + 8 p: the last round a party took it in
const XRL_T = 40960;                // party q's tag for piece p at XRL_T + 256 q + 8 p: the round its results are of
const XRL_DATA = 49152;             // the payloads (each at an 8-aligned offset)
const XRL_R = 1048576;              // party q's results: entry e's at XRL_R + XRL_RQ q + 128 e: 0 has a sender, 8 signing hash, 40 sender, 64 replay hash, 96 seen key
const XRL_RQ = 32768;               // EB_MAX * 128
const XRL_W = 2097152;              // party q's walk lines: entry e's at XRL_W + XRL_WQ q + 160 e (xrl_wk)
const XRL_WQ = 40960;               // EB_MAX * 160
const XRL_TK = 3407872;            // party q's trie keys: entry e's seen key's keccak256 at XRL_TK + XRL_TKQ q + 32 e
const XRL_TKQ = 8192;               // EB_MAX * 32
const XRL_RK = 3670016;             // party q's ring keys: entry e's at XRL_RK + XRL_RKQ q + 64 e: ring slot (rp - 1 + e) mod XE_RN's key keccak256(u(pos) . u(2)), then that key's trie key
const XRL_RKQ = 16384;              // EB_MAX * 64
const XRL_MIN = 32;                 // smaller batches stay sequential
const XRL_WAIT_NS = 1000000;        // the leader's wait for a claimed piece before it runs it itself
const XRL_SPIN = 1024;              // a worker's pauses before it sleeps (futex) between rounds
const XRL_PBN = 2112;               // a private payload buffer (XFE_PBS: the payload and 20 bytes for the sender)

machine XrlReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var xrl_ready: XrlReady;            // xrl_start ran (its @once guard)
@span(XRL_SH) var xrl_sh: u64;                    // the shared mapping (0: none)
var xrl_n: u64;                     // workers (0: the lanes are off)
var xrl_pid: u64;                   // the leader's pid
var xrl_n_wake: u64;                // xrl_go's futex wakes (workers found asleep)
var xrl_gen: u64;                   // the leader's last round
var xrl_who: [u64; 64];             // bank b's piece p (32 b + p) -> the party whose results the leader reads
var xrl_nb: u64;                    // rounds the lanes ran
var xrl_redo: u64;                  // pieces the leader ran again after a wait
var xrl_mine: u64;                  // pieces the leader ran in its own walk

// A party's private buffers (each process has its own copy after the fork):
// keccak256_many's arrays, the payload || sender preimages and the seen key
// preimages of one piece.
var xrl_ka: [u8; 192];
var xrl_pb: [u8; 16896];            // XRL_PC * XRL_PBN
var xrl_sp: [u8; 512];              // XRL_PC * 64
var xrl_rpp: [u8; 512];             // ring slot key preimages: XRL_PC * 64
var xrl_rpn: u64;                   // the next round's first ring position + 1 (0: no ring keys), xrl_go's header word 56
var xrl_okv: [u64; 8];              // entry of the piece -> its payload was usable
var xrl_pnv: [u64; 8];              // its payload length, parity, kind (the descriptor's, or its walk's)
var xrl_parv: [u64; 8];
var xrl_kdv: [u64; 8];
var xrl_rs: [u8; 512];              // its signature (r, s)
var xrl_t: [u8; 256];               // a walk's record (XR_SZ) and small area (XFE_SLS)
var xrl_sl: [u8; 256];

@pre(j < XRL_PC) fn xrl_kput(j: u64, src: u64, n: u64, dst: u64) -> u64 {
    let a = mem_sl(bufaddr(xrl_ka), 192, 0, 192);
    store64(mem_sl(a, 192, 8 * j, 8), src);
    store64(mem_sl(a, 192, 8 * (XRL_PC + j), 8), n);
    store64(mem_sl(a, 192, 8 * (2 * XRL_PC + j), 8), dst);
    return 0;
}

@pre(m <= XRL_PC) fn xrl_kmany(m: u64) -> u64 {
    if m == 0 {
        return 0;
    }
    let a = mem_sl(bufaddr(xrl_ka), 192, 0, 192);
    keccak256_many(m, a, a + 8 * XRL_PC, a + 16 * XRL_PC);
    return 0;
}

// Party q's result line for bank b's entry e.
@span(sh, XRL_SH, return, 128) @pre(b < 2 && q < XRL_NQ && e < EB_MAX) fn xrl_res(sh: u64, b: u64, q: u64, e: u64) -> u64 {
    return mem_sl(sh, XRL_SH, XRL_BK * b + XRL_R + XRL_RQ * q + 128 * e, 128);
}

// Party q's trie key line for bank b's entry e: keccak256 of its seen key
// (xe_x3.tl x3_keys_at's X3_TSTR), for an entry with a sender.
@span(sh, XRL_SH, return, 32) @pre(b < 2 && q < XRL_NQ && e < EB_MAX) fn xrl_tkres(sh: u64, b: u64, q: u64, e: u64) -> u64 {
    return mem_sl(sh, XRL_SH, XRL_BK * b + XRL_TK + XRL_TKQ * q + 32 * e, 32);
}

// Party q's ring key line for bank b's entry e (XRL_RK).
@span(sh, XRL_SH, return, 64) @pre(b < 2 && q < XRL_NQ && e < EB_MAX) fn xrl_rkres(sh: u64, b: u64, q: u64, e: u64) -> u64 {
    return mem_sl(sh, XRL_SH, XRL_BK * b + XRL_RK + XRL_RKQ * q + 64 * e, 64);
}

// Party q's walk line for bank b's entry e: 0 the reason (x3_walk's, 0 the
// hot shape), then the walk's fields: 8 no fee token, 16 flags, 24 payload
// length, 32 parity, 40 gas, 48 value bound, 56 max fee, 64 priority fee,
// 72 amount (16), 88 valid after, 96 intrinsic gas, 104 to, 124 token.
@span(sh, XRL_SH, return, 160) @pre(b < 2 && q < XRL_NQ && e < EB_MAX) fn xrl_wres(sh: u64, b: u64, q: u64, e: u64) -> u64 {
    return mem_sl(sh, XRL_SH, XRL_BK * b + XRL_W + XRL_WQ * q + 160 * e, 160);
}

// Entry e's walk by party q (xe_x3.tl x3_walk's, after its length and type
// checks: xfe_t76 over the rn raw bytes at bank offset po, the shape, kind
// and signature checks) into q's walk line, the payload into slot i of
// this party's buffers: 1 when hot (its length, parity and signature in
// slot i), else 0 with the reason in the line.
@span(sh, XRL_SH) @pre(b < 2 && q < XRL_NQ && e < EB_MAX && i < XRL_PC) fn xrl_wk(sh: u64, b: u64, q: u64, e: u64, i: u64, po: u64, rn: u64) -> u64 {
    let w = xrl_wres(sh, b, q, e);
    store64(w, X3_W_WALK);
    if rn > XSV_RAWC || po < XRL_DATA || po > XRL_R || rn > XRL_R - po {
        return 0;
    }
    let raw = mem_sl(sh, XRL_SH, XRL_BK * b + po, rn);
    let t = mem_sl(bufaddr(xrl_t), 256, 0, XR_SZ);
    let pb = mem_sl(bufaddr(xrl_pb), 16896, XRL_PBN * i, XRL_PBN);
    let sl = mem_sl(bufaddr(xrl_sl), 256, 0, XFE_SLS);
    xfe_okft = 1;
    let wr = xfe_t76(raw, rn, t, pb, sl);
    xfe_okft = 0;
    if wr != 0 {
        return 0;
    }
    let tf = xr_flags(t);
    let kind = (tf >> XR_K_SHIFT) & 15;
    let pn = xfe_pn_set;
    if (tf & XR_F_HOT) == 0 {
        store64(w, X3_W_SHAPE);
        return 0;
    }
    if kind != XR_K_TRANSFER && kind != XR_K_MEMO {
        store64(w, X3_W_KIND);
        return 0;
    }
    if pn == 0 || pn > XRL_PBN - 20 || xfe_par_set > 1 {
        store64(w, X3_W_SIG);
        return 0;
    }
    store64(w + 8, xfe_noft);
    store64(w + 16, tf);
    store64(w + 24, pn);
    store64(w + 32, xfe_par_set);
    store64(w + 40, load64(t + XR_GAS));
    store64(w + 48, load64(t + XR_VB));
    store64(w + 56, load64(t + XR_MAXFEE));
    store64(w + 64, load64(t + XR_PRIO));
    store64(w + 72, load64(t + XR_AMT));
    store64(w + 80, load64(t + XR_AMT + 8));
    store64(w + 88, load64(t + XR_VA));
    store64(w + 96, xr_igas(t));
    hd_copy(mem_sl(w, 160, 104, 20), mem_sl(t, XR_SZ, XR_TO, 20), 20);
    hd_copy(mem_sl(w, 160, 124, 20), mem_sl(t, XR_SZ, XR_TOKEN, 20), 20);
    hd_copy(mem_sl(bufaddr(xrl_rs), 512, 64 * i, 64), mem_sl(sl, XFE_SLS, XFS_R, 64), 64);
    xrl_pnv[i] = pn;
    xrl_parv[i] = xfe_par_set;
    store64(w, 0);
    return 1;
}

// Bank b's entry e's descriptor.
@span(sh, XRL_SH, return, 128) @pre(b < 2 && e < EB_MAX) fn xrl_desc(sh: u64, b: u64, e: u64) -> u64 {
    return mem_sl(sh, XRL_SH, XRL_BK * b + XRL_D + 128 * e, 128);
}

// Entry i's payload (data offset po, length pn) into this party's private
// buffer i, when they lie in the bank's data.
@span(sh, XRL_SH) @pre(b < 2 && i < XRL_PC) fn xrl_cp(sh: u64, b: u64, i: u64, po: u64, pn: u64) {
    if pn <= XRL_PBN - 20 && po >= XRL_DATA && po <= XRL_R && pn <= XRL_R - po {
        let pb = mem_sl(bufaddr(xrl_pb), 16896, XRL_PBN * i, XRL_PBN);
        hd_copy(mem_sl(pb, XRL_PBN, 0, pn), mem_sl(sh, XRL_SH, XRL_BK * b + po, pn), pn);
    }
}


// Piece p of round rd (entries 8 p .. min(8 p + 8, n) - 1) by party q: the
// signing hashes (kinds 0 and 2), the senders (kind 0 recovered in one
// batch, valid only when ok with a low s as srq_flush), then for those with
// a sender the replay hashes and seen keys, into q's own results; then q's
// tag for p. Reads the descriptors and payloads (the leader's) and writes
// only q's results and tag, and this process's own buffers and ecb_*.
@span(sh, XRL_SH) @pre(b < 2 && q < XRL_NQ && p < XRL_NP) fn xrl_piece(sh: u64, b: u64, q: u64, p: u64, n: u64, rd: u64) -> u64 {
    let lo = XRL_PC * p;
    let hi = n;
    if hi > lo + XRL_PC {
        hi = lo + XRL_PC;
    }
    if hi > EB_MAX {
        hi = EB_MAX;
    }
    // the payloads into this party's own buffers (offsets and lengths
    // checked: a stalled worker may read a descriptor the leader rewrites)
    let m = 0;
    let cnt = 0;
    if hi > lo {
        cnt = hi - lo;
    }
    let i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let d = xrl_desc(sh, b, e);
        let o = xrl_res(sh, b, q, e);
        let kd = load64(d + 24);
        let wk = load64(d + 120);
        let ok = 0;
        let po = load64(d);
        let pn = load64(d + 8);
        if wk == 1 && i < XRL_PC {
            ok = xrl_wk(sh, b, q, e, i, po, pn);
        } else if i < XRL_PC && pn <= XRL_PBN - 20 && po >= XRL_DATA && po <= XRL_R && pn <= XRL_R - po {
            xrl_cp(sh, b, i, po, pn);
            xrl_pnv[i] = pn;
            xrl_parv[i] = load64(d + 16);
            hd_copy(mem_sl(bufaddr(xrl_rs), 512, 64 * i, 64), mem_sl(d, 128, 32, 64), 64);
            ok = 1;
        }
        if i < XRL_PC {
            xrl_okv[i] = ok;
            xrl_kdv[i] = kd;
            let pn1 = xrl_pnv[i];
            if ok == 1 && kd != 1 && m < XRL_PC && pn1 <= XRL_PBN - 20 {
                let pb = mem_sl(bufaddr(xrl_pb), 16896, XRL_PBN * i, XRL_PBN);
                xrl_kput(m, pb, pn1, mem_sl(o, 128, 8, 32));
                m = m + 1;
            }
        }
        i = i + 1;
    }
    xrl_kmany(m);
    let nr = 0;
    i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let d = xrl_desc(sh, b, e);
        let o = xrl_res(sh, b, q, e);
        if i < XRL_PC && xrl_okv[i] == 1 && xrl_kdv[i] == 0 && nr < XRL_PC {
            let bi = mem_sl(bufaddr(ecb_in), 24832, 97 * nr, 97);
            hd_copy(mem_sl(bi, 97, 0, 32), mem_sl(o, 128, 8, 32), 32);
            hd_copy(mem_sl(bi, 97, 32, 64), mem_sl(bufaddr(xrl_rs), 512, 64 * i, 64), 64);
            store8(bi + 96, xrl_parv[i] & 1);
            nr = nr + 1;
        }
        i = i + 1;
    }
    if nr > 0 {
        ecrecover_address_batch(nr);
    }
    let k = 0;
    i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let d = xrl_desc(sh, b, e);
        let o = xrl_res(sh, b, q, e);
        let kd = 3;
        if i < XRL_PC {
            kd = xrl_kdv[i];
        }
        let ok = 0;
        if i < XRL_PC && xrl_okv[i] == 1 {
            if kd == 0 {
                if k < EB_MAX && ecb_ok[k] == 1 && ecb_lows[k] == 1 {
                    hd_copy(mem_sl(o, 128, 40, 20), mem_sl(bufaddr(ecb_addr), 5120, 20 * k, 20), 20);
                    ok = 1;
                }
                k = k + 1;
            } else if kd == 1 {
                hd_copy(mem_sl(o, 128, 40, 20), mem_sl(d, 128, 96, 20), 20);
                ok = 1;
            }
        }
        store64(o, ok);
        i = i + 1;
    }
    // replay hashes: keccak256(payload || sender), the payload in this
    // party's own buffer
    m = 0;
    i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let d = xrl_desc(sh, b, e);
        let o = xrl_res(sh, b, q, e);
        let pn = XRL_PBN;
        if i < XRL_PC {
            pn = xrl_pnv[i];
        }
        if i < XRL_PC && xrl_okv[i] == 1 && load64(o) == 1 && pn <= XRL_PBN - 20 && m < XRL_PC {
            let pl = pn + 20;
            let pb = mem_sl(bufaddr(xrl_pb), 16896, XRL_PBN * i, XRL_PBN);
            hd_copy(mem_sl(pb, XRL_PBN, pn, 20), mem_sl(o, 128, 40, 20), 20);
            xrl_kput(m, pb, pl, mem_sl(o, 128, 64, 32));
            m = m + 1;
        }
        i = i + 1;
    }
    xrl_kmany(m);
    // seen keys: keccak256(replay || u(1))
    m = 0;
    i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let o = xrl_res(sh, b, q, e);
        if i < XRL_PC && load64(o) == 1 && m < XRL_PC {
            let sp = mem_sl(bufaddr(xrl_sp), 512, 64 * i, 64);
            hd_copy(mem_sl(sp, 64, 0, 32), mem_sl(o, 128, 64, 32), 32);
            hd_u64_32(mem_sl(sp, 64, 32, 32), HD_SEEN);
            xrl_kput(m, sp, 64, mem_sl(o, 128, 96, 32));
            m = m + 1;
        }
        i = i + 1;
    }
    xrl_kmany(m);
    // the seen keys' trie keys: keccak256(seen key)
    m = 0;
    i = 0;
    while i < cnt && i < XRL_PC fuel XRL_PC {
        let e = lo + i;
        if e >= EB_MAX {
            break;
        }
        let o = xrl_res(sh, b, q, e);
        if load64(o) == 1 && m < XRL_PC {
            xrl_kput(m, mem_sl(o, 128, 96, 32), 32, xrl_tkres(sh, b, q, e));
            m = m + 1;
        }
        i = i + 1;
    }
    xrl_kmany(m);
    // the round's ring slots (header word 56: the first position + 1, 0
    // none), one an entry: each slot's key keccak256(u(pos) . u(2)), then
    // its trie key (xe_x3.tl x3_keys_at's X3_TRK and X3_TRTR)
    let rp = load64(mem_sl(sh, XRL_SH, XRL_BK * b + XRL_H + 56, 8));
    if rp != 0 && rp <= XE_RN {
        m = 0;
        i = 0;
        while i < cnt && i < XRL_PC fuel XRL_PC {
            let e = lo + i;
            if e >= EB_MAX {
                break;
            }
            let pos = (rp - 1 + e) % XE_RN;
            let pp = mem_sl(bufaddr(xrl_rpp), 512, 64 * i, 64);
            hd_u64_32(mem_sl(pp, 64, 0, 32), pos);
            hd_u64_32(mem_sl(pp, 64, 32, 32), HD_RING);
            if m < XRL_PC {
                xrl_kput(m, pp, 64, xrl_rkres(sh, b, q, e));
                m = m + 1;
            }
            i = i + 1;
        }
        xrl_kmany(m);
        m = 0;
        i = 0;
        while i < cnt && i < XRL_PC fuel XRL_PC {
            let e = lo + i;
            if e >= EB_MAX {
                break;
            }
            let rk = xrl_rkres(sh, b, q, e);
            if m < XRL_PC {
                xrl_kput(m, mem_sl(rk, 64, 0, 32), 32, mem_sl(rk, 64, 32, 32));
                m = m + 1;
            }
            i = i + 1;
        }
        xrl_kmany(m);
    }
    xo_fence();
    store64(mem_sl(sh, XRL_SH, XRL_BK * b + XRL_T + 256 * q + 8 * p, 8), rd);
    return 0;
}

// Party q's walk over round rd's np pieces (bank b) from piece p0: each
// piece whose claim word does not hold rd yet is claimed and run. A worker
// (q != 0, worker q - 1) stops once its control word is two rounds past rd
// (the leader may restage bank b). Returns the pieces it ran.
@span(sh, XRL_SH) @pre(b < 2 && q < XRL_NQ && np <= XRL_NP) fn xrl_walk(sh: u64, b: u64, q: u64, rd: u64, n: u64, np: u64, p0: u64) -> u64 {
    let ran = 0;
    let k = 0;
    while k < np fuel XRL_NP {
        if q != 0 && wsub(load64(mem_sl(sh, XRL_SH, XRL_C * (q - 1), 8)), rd) >= 2 {
            break;
        }
        let p = (p0 + k) % np;
        if p >= XRL_NP {
            break;
        }
        let cl = mem_sl(sh, XRL_SH, XRL_BK * b + XRL_CL + 8 * p, 8);
        if load64(cl) != rd {
            store64(cl, rd);
            xrl_piece(sh, b, q, p, n, rd);
            ran = ran + 1;
        }
        k = k + 1;
    }
    return ran;
}

// Worker w's walk of round rd, as its bank's header gives it (nothing when
// the header holds another round: a round already restaged).
@span(sh, XRL_SH) @pre(w < XRL_MAXW) fn xrl_do(sh: u64, w: u64, rd: u64) -> u64 {
    let b = rd & 1;
    let h = mem_sl(sh, XRL_SH, XRL_BK * b + XRL_H, XRL_HN);
    if load64(h) != rd {
        return 0;
    }
    xo_fence();
    let n = load64(h + 8);
    let p0 = load64(mem_sl(h, XRL_HN, 64 + 8 * w, 8));
    xe_fe_cfg(load64(h + 16), load64(h + 24), load64(h + 32), load64(h + 40), load64(h + 48));
    if n > EB_MAX {
        return 0;
    }
    let np = (n + XRL_PC - 1) / XRL_PC;
    if np > XRL_NP || p0 >= XRL_NP || b >= 2 {
        return 0;
    }
    return xrl_walk(sh, b, w + 1, rd, n, np, p0);
}

// Worker w, its control line moved on: its children in the wake tree
// (2w + 1, 2w + 2) woken when they sleep (their lines the leader posted
// before it woke worker 0: xrl_go), so the leader pays one wake a round.
@span(sh, XRL_SH) @pre(w < XRL_MAXW) fn xrl_kids(sh: u64, w: u64) -> u64 {
    let nw = load64(mem_sl(sh, XRL_SH, XRL_C * w + 16, 8));
    let k = 1;
    while k <= 2 fuel 2 {
        let v = wadd(wmul(2, w), k);
        if v < XRL_MAXW && v < nw {
            let c = mem_sl(sh, XRL_SH, XRL_C * v, 16);
            if load64(c + 8) != 0 {
                xo_wake(c, 1);
            }
        }
        k = k + 1;
    }
    return 0;
}

// Worker w: serves its control line until the leader dies (xo_pdeath).
// Two rounds may be live (the leader posts round rd + 1 before it joins
// rd): the older one not yet walked first.
@span(sh, XRL_SH) @pre(w < XRL_MAXW) fn xrl_serve(sh: u64, w: u64, ppid: u64) -> u64 {
    xo_pdeath(ppid);
    ly_child();
    let c = mem_sl(sh, XRL_SH, XRL_C * w, XRL_C);
    let last = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let g = load64(c);
        if g == last {
            let sp = 0;
            while sp < XRL_SPIN && load64(c) == last fuel XRL_SPIN {
                xo_pause();
                sp = sp + 1;
            }
            // asleep flagged (8 into the line) before the last look, so
            // the leader's xrl_go, which posts and then looks at the flag,
            // either is seen here or sees it and wakes this worker
            store64(c + 8, 1);
            xo_fence();
            if load64(c) == last {
                xo_wait(c, last, 100000000);
            }
            store64(c + 8, 0);
        } else {
            xo_fence();
            xrl_kids(sh, w);
            let r = g;
            if g > 1 && wsub(g, 1) != last && wsub(g, last) == 2 {
                r = wsub(g, 1);
            }
            xrl_do(sh, w, r);
            last = r;
        }
    }
    return 0;
}

// The party whose tag for bank b's piece p holds round rd, the leader
// first; XRL_NQ when none.
@span(sh, XRL_SH) @pre(b < 2 && p < XRL_NP) fn xrl_tagged(sh: u64, b: u64, p: u64, rd: u64) -> u64 {
    let q = 0;
    while q < XRL_NQ && q <= xrl_n fuel XRL_NQ {
        if load64(mem_sl(sh, XRL_SH, XRL_BK * b + XRL_T + 256 * q + 8 * p, 8)) == rd {
            return q;
        }
        q = q + 1;
    }
    return XRL_NQ;
}

// Forks the workers once, at startup under TL_XE=3 or 4 (xe_x4.tl x4_warm
// in the validator, drivers/node_build_xe.tl's first proposal): one fewer
// than the pool's CPUs (lib/layout.tl ly_pool), at most TL_XRL_N when that is set
// (not 0) and XRL_MAXW, else at most XRL_DEFW. 1 when at least
// one runs; else xrl_n stays 0 and x3_prep runs its passes itself.
var xrl_kn: [u8; 16] = "TL_XRL_N=";
@once fn xrl_start() -> u64 {
    if xrl_ready == XrlReady.Ready {
        return 0;
    }
    xrl_ready = XrlReady.Ready;
    let m = xe_getenv(bufaddr(xe_k1), 6);
    if m != 3 && m != 4 {
        return 0;
    }
    // the pool's CPUs (lib/layout.tl): the validator's leader pinned itself
    // to its own core before this runs, so its affinity names one CPU and
    // the lanes never started there; each lane narrows itself to the
    // pool's (xrl_serve's ly_child)
    let a = ly_pool();
    if a < 2 {
        return 0;
    }
    let n = a - 1;
    if n > XRL_MAXW {
        n = XRL_MAXW;
    }
    let cap = xe_getenv(bufaddr(xrl_kn), 9);
    if cap != 0 {
        if cap < n {
            n = cap;
        }
    } else if n > XRL_DEFW {
        n = XRL_DEFW;
    }
    xrl_sh = xo_map(XRL_SH, 0);
    if xrl_sh == 0 {
        return 0;
    }
    let sh = xrl_sh;
    let me = xo_getpid();
    flush();
    x4_fork_skip(1);
    let got = 0;
    let i = 0;
    while i < n && i < XRL_MAXW fuel XRL_MAXW {
        let pid = xo_fork();
        if pid == 0 {
            xrl_serve(sh, i, me);
            xo_exit(0);
        }
        if sk_bad(pid) == 1 {
            break;
        }
        got = got + 1;
        i = i + 1;
    }
    x4_fork_skip(0);
    xrl_pid = me;
    xrl_gen = 0;
    xrl_n = got;
    if got == 0 {
        return 0;
    }
    return 1;
}

// Whether this process may run a round now: the lanes are on and this is
// the leader that forked them.
fn xrl_on() -> u64 {
    if xrl_n == 0 || xrl_sh == 0 || xo_getpid() != xrl_pid {
        return 0;
    }
    return 1;
}

// The bank the next round stages into (descriptors at XRL_D, payloads in
// [XRL_DATA, XRL_R) of bank xrl_nextb()): the one of the round before the
// last, which the leader joined already.
fn xrl_nextb() -> u64 {
    return wadd(xrl_gen, 1) & 1;
}

// Posts the next round over the n entries the leader staged in bank
// xrl_nextb(): its header (entries, each worker's first piece, then the
// round, written last), then every worker's control word and a wake.
// Returns the round, 0 (nothing posted) when the lanes are off.
@pre(n <= EB_MAX) fn xrl_go(n: u64) -> u64 {
    if n == 0 || xrl_sh == 0 {
        return 0;
    }
    let sh = xrl_sh;
    let np = (n + XRL_PC - 1) / XRL_PC;
    if np > XRL_NP {
        return 0;
    }
    let nw = xrl_n;
    if nw > XRL_MAXW {
        nw = XRL_MAXW;
    }
    if nw == 0 {
        return 0;
    }
    let rd = wadd(xrl_gen, 1);
    let b = rd & 1;
    let h = mem_sl(sh, XRL_SH, XRL_BK * b + XRL_H, XRL_HN);
    store64(h + 8, n);
    store64(h + 16, xfe_chain);
    store64(h + 24, xfe_gtx);
    store64(h + 32, xfe_gzero);
    store64(h + 40, xfe_gfloor);
    store64(h + 48, xfe_gexp);
    store64(h + 56, xrl_rpn);
    // (the leader joins later: the workers split every piece between them)
    let w = 0;
    while w < nw fuel XRL_MAXW {
        store64(mem_sl(h, XRL_HN, 64 + 8 * w, 8), (w * np) / nw);
        w = w + 1;
    }
    xo_fence();
    store64(h, rd);
    xo_fence();
    w = 0;
    while w < nw fuel XRL_MAXW {
        let cw = mem_sl(sh, XRL_SH, XRL_C * w, 24);
        store64(cw + 16, nw);        // the workers' count, for xrl_kids
        store64(cw, rd);
        w = w + 1;
    }
    // the leader wakes worker 0 alone, and only when it sleeps (xrl_serve's
    // flag); each worker woken wakes its two children (xrl_kids) the same
    // way: a futex wake from here for every worker every round was 2% of
    // the consensus thread, in the kernel (perf n4 at 270k, Dec 13 2026)
    xo_fence();
    let c0 = mem_sl(sh, XRL_SH, 0, 16);
    if load64(c0 + 8) != 0 {
        xo_wake(c0, 1);
        xrl_n_wake = wadd(xrl_n_wake, 1);
    }
    xrl_gen = rd;
    return rd;
}

// Round rd's (posted by xrl_go over n entries) results: the leader's own
// walk of the pieces left, then every piece's results found (xrl_who) or,
// after XRL_WAIT_NS, run again by the leader. Afterwards xrl_out(sh, rd & 1, e)
// is entry e's result line. 0 when nothing was run.
@pre(n <= EB_MAX) fn xrl_join(rd: u64, n: u64) -> u64 {
    if n == 0 || xrl_sh == 0 || rd == 0 || wsub(xrl_gen, rd) >= 2 {
        return 0;
    }
    let sh = xrl_sh;
    let np = (n + XRL_PC - 1) / XRL_PC;
    if np > XRL_NP {
        return 0;
    }
    let b = rd & 1;
    xrl_mine = wadd(xrl_mine, xrl_walk(sh, b, 0, rd, n, np, 0));
    let p = 0;
    while p < np && p < XRL_NP fuel XRL_NP {
        let q = xrl_tagged(sh, b, p, rd);
        if q == XRL_NQ {
            let t0 = xo_now();
            let k = 0;
            while q == XRL_NQ fuel 18446744073709551615 {
                xo_pause();
                q = xrl_tagged(sh, b, p, rd);
                k = wadd(k, 1);
                if q == XRL_NQ && (k & 255) == 0 && wsub(xo_now(), t0) > XRL_WAIT_NS {
                    break;
                }
            }
            if q == XRL_NQ {
                xrl_piece(sh, b, 0, p, n, rd);
                xrl_redo = wadd(xrl_redo, 1);
                q = 0;
            }
        }
        xo_fence();
        xrl_who[32 * b + p] = q;
        p = p + 1;
    }
    xrl_nb = wadd(xrl_nb, 1);
    return 1;
}

// Bank b's entry e's walk line after xrl_join (the party's of xrl_out).
@span(sh, XRL_SH, return, 160) @pre(b < 2 && e < EB_MAX) fn xrl_wout(sh: u64, b: u64, e: u64) -> u64 {
    let q = xrl_who[32 * b + e / XRL_PC];
    if q >= XRL_NQ {
        q = 0;
    }
    return xrl_wres(sh, b, q, e);
}

// Bank b's entry e's trie key line after xrl_join (the party's of xrl_out).
@span(sh, XRL_SH, return, 32) @pre(b < 2 && e < EB_MAX) fn xrl_tkout(sh: u64, b: u64, e: u64) -> u64 {
    let q = xrl_who[32 * b + e / XRL_PC];
    if q >= XRL_NQ {
        q = 0;
    }
    return xrl_tkres(sh, b, q, e);
}

// Bank b's entry e's ring key line after xrl_join (the party's of xrl_out).
@span(sh, XRL_SH, return, 64) @pre(b < 2 && e < EB_MAX) fn xrl_rkout(sh: u64, b: u64, e: u64) -> u64 {
    let q = xrl_who[32 * b + e / XRL_PC];
    if q >= XRL_NQ {
        q = 0;
    }
    return xrl_rkres(sh, b, q, e);
}

// Bank b's entry e's result line after xrl_join: in the area of the party
// whose tag for e's piece held the round.
@span(sh, XRL_SH, return, 128) @pre(b < 2 && e < EB_MAX) fn xrl_out(sh: u64, b: u64, e: u64) -> u64 {
    let q = xrl_who[32 * b + e / XRL_PC];
    if q >= XRL_NQ {
        q = 0;
    }
    return xrl_res(sh, b, q, e);
}
