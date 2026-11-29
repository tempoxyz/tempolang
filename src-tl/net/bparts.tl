// net/bparts.tl: block parts, the transport of streamed execution between
// tempolang validators (node/val_glue.tl's vg_bp_* section sends and
// receives them): the parts' encoding, their decoding with every check, and
// the receiver's stream sequencing. No I/O.
//
// A view's leader sends its block as parts, each its own channel 6 message
// (so its own sealed record), to its tempolang gossip peers only (the "G"
// lines; tempo and zempo register no channel 6). Every part: tag BP_TAG,
// version BP_VER, flags (u8: BP_F_FINAL, BP_F_ABORT), then epoch, view and
// the part's index (u64 LE): BP_HDR bytes. Part 0 next carries what
// executing the block needs before its first transaction, BP_ENV bytes (the
// env record, the layout vgb_sx_begin hands on) and the extra data:
//   0 parent view, 8 number, 16 timestamp (ms), 24 gas limit, 32 base fee
//   (u64 LE), 40 parent digest (32), 72 leader key (32: the consensus
//   context's), 104 fee recipient (20), 124 the extra data's length (u64 LE)
// Every part but an abort then carries transactions in execution order:
// their count (u64 LE, at most BP_TXS), then per transaction its length
// (u64 LE, at least 1) and raw bytes (EIP-2718: a typed one's type byte and
// payload, a legacy one's RLP list). The final part (BP_F_FINAL; part 0 may
// be final too) ends with the header digest (32: the digest the channel 3
// proposal will have) and the stream's transaction count (u64 LE). An abort part
// (BP_F_ABORT) is the BP_HDR bytes alone and cancels the view's stream.
// Anything else (bytes after the end, a length past it, a zero-length
// transaction, both flags) is malformed.
//
// BP_TAG: channel 6's tags 0xf5 (streamed selection), 0xf6 (gossip batch),
// 0xf7 and 0xf8 (sub-blocks, early seeds) are taken, and a peer's single
// raw transaction may come untagged: 0xfb as its first byte would be a
// legacy transaction of 16 MiB or more (a list with a 4-byte length).
//
// Receiving (bps_*): one stream at a time. bp_dec checks a part; bp_seq
// then places it. Part 0 of view v opens a stream (a stream of an older
// view still open is aborted: BP_R_NEWER); every later part must come from
// the same peer, of the same epoch and view, with the next index (else
// BP_R_ORDER: a gap, a duplicate, a part out of order or without part 0);
// a part from a peer the caller says does not lead the view aborts it
// (BP_R_LEADER); a malformed one too (BP_R_MALFORMED); a final part whose
// count differs from the transactions streamed (BP_R_COUNT); the leader's
// abort part (BP_R_PEER); no part for BP_TMO_MS (bp_tick: BP_R_TIMEOUT).
// The final part ends the stream (bps_st 2) with its digest, until the
// view's channel 3 block arrives or a newer stream replaces it. A part of a
// view older than the stream's is dropped (BP_A_STALE). The glue adds
// BP_R_BLOCK (the block came before the final part) and BP_R_VERIFY (the
// verifier gave up).

const BP_TAG = 0xfb;
const BP_VER = 1;
const BP_F_FINAL = 1;
const BP_F_ABORT = 2;
const BP_HDR = 27;              // tag, version, flags, epoch, view, index
const BP_ENV = 132;             // part 0's env record (before the extra data)
const BP_FIN = 40;              // the final part's digest and count
const BP_XMAX = 65536;          // extra data (a DKG log or outcome) at most
const BP_PMAX = 16777216;       // a part's bytes at most (a channel 6 message)
const BP_PMAX32 = 524288;       // BP_PMAX / 32: bp_copy's 32-byte steps at most
// The sender's batches: BP_TXS transactions or BP_BYTES bytes, whichever
// comes first (a transaction larger than that goes alone). BP_TXS is also
// the most a part may carry: the encoder and bp_dec refuse more.
const BP_TXS = 2048;
const BP_BYTES = 262144;
const BP_TMO_MS = 1000;         // an open stream with no part this long is aborted

// Errors of bp_dec.
const BP_E_SHORT = 1;           // shorter than the header
const BP_E_TAG = 2;             // another tag or version
const BP_E_FLAGS = 3;           // unknown flags, or final and abort both
const BP_E_ABORT = 4;           // an abort part with bytes after its header
const BP_E_ENV = 5;             // part 0 shorter than its env record
const BP_E_EXTRA = 6;           // the extra data past BP_XMAX or the part
const BP_E_COUNT = 7;           // no count, or over BP_TXS
const BP_E_TX = 8;              // a transaction of length 0 or past the part
const BP_E_FIN = 9;             // a final part without its digest and count
const BP_E_TRAIL = 10;          // bytes after the part's end

// Abort reasons (the glue's counters are indexed by them).
const BP_R_MALFORMED = 1;
const BP_R_LEADER = 2;
const BP_R_ORDER = 3;
const BP_R_TIMEOUT = 4;
const BP_R_NEWER = 5;
const BP_R_PEER = 6;
const BP_R_COUNT = 7;
const BP_R_BLOCK = 8;
const BP_R_VERIFY = 9;
const BP_NR = 10;

// bp_seq's actions (bits).
const BP_A_BEGIN = 1;           // a stream opened: its env at bpd_env
const BP_A_TXS = 2;             // the part's transactions (bpd_k at bpd_tx)
const BP_A_END = 4;             // the stream ended: digest at bpd_dig
const BP_A_ABORT = 8;           // the open stream was aborted (bps_why)
const BP_A_STALE = 16;          // dropped: a part of an older view
const BP_A_DROP = 32;           // dropped: bad, with no stream to abort (bps_why)

// The last part bp_dec read (offsets into it).
var bpd_flags: u64;
var bpd_epoch: u64;
var bpd_view: u64;
var bpd_idx: u64;
var bpd_env: u64;               // part 0: its env record's offset (BP_HDR), else 0
var bpd_xn: u64;                // part 0: the extra data's length
var bpd_k: u64;                 // transactions
var bpd_tx: u64;                // the first one's record
var bpd_txn: u64;               // the records' bytes
var bpd_dig: u64;               // final: the digest's offset
var bpd_total: u64;             // final: the stream's transaction count

// The receiver's stream.
var bps_st: u64;                // 0 none, 1 open, 2 ended (waits for its block)
var bps_view: u64;
var bps_epoch: u64;
var bps_from: u64;              // the peer that sent part 0
var bps_next: u64;              // the next part's index
var bps_n: u64;                 // transactions so far
var bps_t: u64;                 // the last part's time (ms)
var bps_why: u64;               // the last abort or drop reason
var bps_dig: [u8; 32];          // ended: the header digest

// The k transaction records (length word, bytes) from offset q0 of part p
// (n bytes): where they end, or 0 when one is empty or runs past the part.
// wsub(n - q, 8) and wadd(q + 8, m) cannot wrap: q + 8 <= n is known, and
// m is at most n - q - 8.
// Budget: today's static bound, ratchets down (BP_TXS records, 28
// instructions each in the validator builds).
@insns(57368)
@span(p, n) @pre(k <= BP_TXS) fn bp_walk(p: u64, n: u64, q0: u64, k: u64) -> u64 {
    let q = q0;
    let i = 0;
    while i < k fuel BP_TXS {
        if q > n || n - q < 8 {
            return 0;
        }
        let m = load64(p + q);
        if m == 0 || m > wsub(n - q, 8) {
            return 0;
        }
        q = wadd(q + 8, m);
        i = i + 1;
    }
    return q;
}

// Part p (n bytes) checked and read into bpd_*: 0, or a BP_E_* error.
// Budget: today's static bound, ratchets down (a part's header, then
// bp_walk over at most BP_TXS records; target ~20k).
@insns(57544)
@span(p, n) fn bp_dec(p: u64, n: u64) -> u64 {
    bpd_env = 0;
    bpd_xn = 0;
    bpd_k = 0;
    bpd_tx = 0;
    bpd_txn = 0;
    bpd_dig = 0;
    bpd_total = 0;
    if n < BP_HDR || n > BP_PMAX {
        return BP_E_SHORT;
    }
    let h = mem_sl(p, n, 0, BP_HDR);
    if load8(h) != BP_TAG || load8(h + 1) != BP_VER {
        return BP_E_TAG;
    }
    let f = load8(h + 2);
    if f >= 3 {
        return BP_E_FLAGS;
    }
    bpd_flags = f;
    bpd_epoch = load64(h + 3);
    bpd_view = load64(h + 11);
    bpd_idx = load64(h + 19);
    if f == BP_F_ABORT {
        if n != BP_HDR {
            return BP_E_ABORT;
        }
        return 0;
    }
    let o = BP_HDR;
    if bpd_idx == 0 {
        if n < BP_HDR + BP_ENV {
            return BP_E_ENV;
        }
        let xn = load64(mem_sl(p, n, BP_HDR + 124, 8));
        bpd_env = BP_HDR;
        if xn > BP_XMAX || xn > n - (BP_HDR + BP_ENV) {
            return BP_E_EXTRA;
        }
        bpd_xn = xn;
        o = BP_HDR + BP_ENV + xn;
    }
    if o > n {
        return BP_E_COUNT;
    }
    let r0 = n - o;
    if r0 < 8 {
        return BP_E_COUNT;
    }
    let k = load64(mem_sl(p, n, o, 8));
    if k > BP_TXS {
        return BP_E_COUNT;
    }
    let t0 = o + 8;
    let q = bp_walk(p, n, t0, k);
    if q < t0 || q > n {
        return BP_E_TX;
    }
    bpd_tx = t0;
    bpd_k = k;
    bpd_txn = q - t0;
    let e = q;
    if f == BP_F_FINAL {
        let r = n - q;
        if r < BP_FIN {
            return BP_E_FIN;
        }
        bpd_dig = q;
        bpd_total = load64(mem_sl(p, n, q + 32, 8));
        e = q + BP_FIN;
    }
    if e != n {
        return BP_E_TRAIL;
    }
    return 0;
}

// The open stream aborted for reason r: BP_A_ABORT, or BP_A_DROP when none
// was open (an ended stream stays).
@total fn bp_kill(r: u64) -> u64 {
    bps_why = r;
    if bps_st == 1 {
        bps_st = 0;
        return BP_A_ABORT;
    }
    return BP_A_DROP;
}

// Places the part p (n bytes) bp_dec just read (e: its result) that peer
// from sent at now (ms); lok: 0 when it does not come from its view's
// leader. The BP_A_* actions taken; an ended stream's digest is copied to
// bps_dig.
// Budget: today's static bound, ratchets down (compares and the 32-byte
// digest copy).
@insns(159)
@span(p, n) fn bp_seq(p: u64, n: u64, e: u64, from: u64, lok: u64, now: u64) -> u64 {
    if e != 0 {
        return bp_kill(BP_R_MALFORMED);
    }
    let v = bpd_view;
    let same = 0;
    if bps_st != 0 && v == bps_view && bpd_epoch == bps_epoch && from == bps_from {
        same = 1;
    }
    if bpd_flags == BP_F_ABORT {
        bps_why = BP_R_PEER;
        if same == 1 {
            bps_st = 0;
            return BP_A_ABORT;
        }
        return BP_A_DROP;
    }
    if lok == 0 {
        return bp_kill(BP_R_LEADER);
    }
    if bps_st != 0 && v < bps_view {
        return BP_A_STALE;
    }
    let a = 0;
    if bpd_idx == 0 {
        if bps_st != 0 && v == bps_view {
            // a second part 0 for the view: an ended stream goes too
            bps_st = 0;
            bps_why = BP_R_ORDER;
            return BP_A_ABORT;
        }
        if bpd_flags == BP_F_FINAL && bpd_total != bpd_k {
            return bp_kill(BP_R_COUNT);
        }
        if bps_st == 1 {
            bps_why = BP_R_NEWER;
            a = BP_A_ABORT;
        }
        bps_st = 1;
        bps_view = v;
        bps_epoch = bpd_epoch;
        bps_from = from;
        bps_next = 1;
        bps_n = bpd_k;
        bps_t = now;
        a = a | BP_A_BEGIN | BP_A_TXS;
    } else {
        if bps_st != 1 || same == 0 || bpd_idx != bps_next {
            // after the final part, from the stream's own leader: it goes too
            if bps_st == 2 && same == 1 {
                bps_st = 0;
                bps_why = BP_R_ORDER;
                return BP_A_ABORT;
            }
            return bp_kill(BP_R_ORDER);
        }
        if bpd_flags == BP_F_FINAL && bpd_total != wadd(bps_n, bpd_k) {
            return bp_kill(BP_R_COUNT);
        }
        bps_next = wadd(bps_next, 1);
        bps_n = wadd(bps_n, bpd_k);
        bps_t = now;
        a = BP_A_TXS;
    }
    if bpd_flags == BP_F_FINAL {
        bps_st = 2;
        bp_cp32(bufaddr(bps_dig), mem_sl(p, n, bpd_dig, 32));
        a = a | BP_A_END;
    }
    return a;
}

// An open stream with no part since BP_TMO_MS before now: aborted
// (BP_R_TIMEOUT), 1.
// Budget: today's static bound, ratchets down (a timeout compare).
@insns(25)
@total fn bp_tick(now: u64) -> u64 {
    if bps_st != 1 || now < bps_t || now - bps_t <= BP_TMO_MS {
        return 0;
    }
    bps_st = 0;
    bps_why = BP_R_TIMEOUT;
    return 1;
}

// ---- copies -----------------------------------------------------------------
// Bounded by what a part holds, so the codec's static bounds (tl0c/cost.tl)
// are the parts' sizes, not rlp_copy_s's address-space fuel.

// dst[0..32] = src[0..32], four words.
@total @span(dst, 32, src, 32) fn bp_cp32(dst: u64, src: u64) -> u64 {
    let a = load64(src);
    let b = load64(src + 8);
    let c = load64(src + 16);
    let d = load64(src + 24);
    store64(dst, a);
    store64(dst + 8, b);
    store64(dst + 16, c);
    store64(dst + 24, d);
    return 0;
}

// dst[0..n] = src[0..n] for n at most a part (no overlap): rlp_copy_s's
// 32-byte words, then at most 31 bytes. n.
@span(dst, n, src, n) @pre(n <= BP_PMAX) fn bp_copy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel BP_PMAX32 {
        if n - i < 32 {
            break;
        }
        let a = load64(src + i);
        let b = load64(src + i + 8);
        let c = load64(src + i + 16);
        let d = load64(src + i + 24);
        store64(dst + i, a);
        store64(dst + i + 8, b);
        store64(dst + i + 16, c);
        store64(dst + i + 24, d);
        i = i + 32;
    }
    // n - i < 32 here: the loop stops at n or with fewer than 32 left
    let t = 0;
    while i < n && t < 31 fuel 31 {
        store8(dst + i, load8(src + i));
        i = i + 1;
        t = t + 1;
    }
    return n;
}

// ---- encoding ---------------------------------------------------------------

// Where part idx's transaction records start (part 0: after its env record,
// xn bytes of extra data and the count; else after the header and count).
@total fn bp_tx_at(idx: u64, xn: u64) -> u64 {
    if xn > BP_XMAX {
        return 0;
    }
    if idx == 0 {
        return BP_HDR + BP_ENV + xn + 8;
    }
    return BP_HDR + 8;
}

// Appends one transaction (raw bytes t, m of them) at offset o of b (cap
// bytes, at most a part): the offset after it, or 0 when it does not fit
// with the final part's trailer after it.
// Budget: today's static bound, ratchets down (bp_copy of a transaction
// as large as a part).
@insns(31982264)
@span(b, cap, t, m) @pre(cap <= BP_PMAX) fn bp_put_tx(b: u64, cap: u64, o: u64, t: u64, m: u64) -> u64 {
    if m == 0 || o > cap {
        return 0;
    }
    let r = cap - o;
    if r < BP_FIN + 8 {
        return 0;
    }
    let room = r - (BP_FIN + 8);
    if m > room {
        return 0;
    }
    store64(mem_sl(b, cap, o, 8), m);
    bp_copy(mem_sl(b, cap, o + 8, m), t, m);
    return o + 8 + m;
}

// Finishes the part at b (cap bytes) whose k transaction records end at o:
// the header (flags, epoch, view, idx), for part 0 the env record (env,
// BP_ENV bytes; its length word is set to xn) and the extra data (x, xn
// bytes), the count, and for a final part the digest (d, 32 bytes) and the
// stream's count total. The part's length, or 0 when it does not fit.
// Budget: today's static bound, ratchets down (bp_copy of the env record
// and up to BP_XMAX bytes of extra data, linear in their lengths).
@insns(5319407)
@span(b, cap, env, BP_ENV, x, xn, d, 32) fn bp_put_part(b: u64, cap: u64, o: u64, flags: u64, epoch: u64, view: u64, idx: u64, env: u64, x: u64, xn: u64, k: u64, d: u64, total: u64) -> u64 {
    if xn > BP_XMAX || k > BP_TXS || flags >= 3 {
        return 0;
    }
    let t0 = bp_tx_at(idx, xn);
    if t0 < BP_HDR + 8 || o < t0 || o > cap || cap - o < BP_FIN {
        return 0;
    }
    let h = mem_sl(b, cap, 0, BP_HDR);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER);
    store8(h + 2, flags);
    store64(h + 3, epoch);
    store64(h + 11, view);
    store64(h + 19, idx);
    if idx == 0 {
        bp_copy(mem_sl(b, cap, BP_HDR, BP_ENV), env, BP_ENV);
        store64(mem_sl(b, cap, BP_HDR + 124, 8), xn);
        if xn > 0 {
            bp_copy(mem_sl(b, cap, BP_HDR + BP_ENV, xn), x, xn);
        }
    }
    store64(mem_sl(b, cap, t0 - 8, 8), k);
    let e = o;
    if flags == BP_F_FINAL {
        bp_cp32(mem_sl(b, cap, e, 32), d);
        store64(mem_sl(b, cap, e + 32, 8), total);
        e = e + BP_FIN;
    }
    return e;
}

// An abort part for view at b (cap bytes): BP_HDR.
@span(b, cap) fn bp_put_abort(b: u64, cap: u64, epoch: u64, view: u64, idx: u64) -> u64 {
    let h = mem_sl(b, cap, 0, BP_HDR);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER);
    store8(h + 2, BP_F_ABORT);
    store64(h + 3, epoch);
    store64(h + 11, view);
    store64(h + 19, idx);
    return BP_HDR;
}
