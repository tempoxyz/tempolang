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
// A final part may carry flags BP_F_FINAL | BP_F_SK: after its digest and
// count, the sealed block's header bytes (length u64 LE, its RLP item) and
// the bytes after its transaction list (length u64 LE, the bytes), both
// together at most BP_SKMAX (bpd_pre, bpd_post), so a tempolang follower
// rebuilds the block from its stream (node/val_glue.tl vgb_bp_skbuild).
// Anything else (bytes after the end, a length past it, a zero-length
// transaction, both flags) is malformed.
//
// BP_TAG: channel 6's tags 0xf5 (streamed selection), 0xf6 (gossip batch),
// 0xf7 and 0xf8 (sub-blocks, early seeds) are taken, and a peer's single
// raw transaction may come untagged: 0xfb as its first byte would be a
// legacy transaction of 16 MiB or more (a list with a 4-byte length).
//
// Receiving (bps_*, bpx_*): two stream slots, for the node's current view
// and the next one (a leader may stream view v + 1's block while v's is
// still being notarized; bp_cur tells the slots the node's epoch, view and
// finalized view). bp_dec checks a part; bp_rx picks its slot (bp_pick)
// and loads it into bps_*, where bp_seq places it by the stream's rules.
// Part 0 of view v opens a stream when v is the node's view or the next
// (part 0 of any other view is dropped: BpWhy.View; a slot whose stream is
// of neither is reused, an open one aborted: BpWhy.Newer); every later part
// must come from the same peer, of the same epoch and view, with the next
// index (else BpWhy.Order: a gap, a duplicate, a part out of order); a part
// of a view no slot holds is dropped (BP_A_STALE when a slot holds a later
// view); a part from a peer the caller says does not lead the view aborts
// its stream (BpWhy.Leader); a malformed one too (BpWhy.Malformed: the
// stream of its view, or with its header unread the sender's open stream);
// a final part whose count differs from the transactions streamed
// (BpWhy.Count); the leader's abort part (BpWhy.Peer). A stream of a view
// the node has not entered never times out; once it has, an open stream
// with no part for BP_TMO_MS since the view started or since its last
// part, whichever is later, is aborted (bp_due, then bp_tick:
// BpWhy.Timeout). The final part ends the stream (bps_st 2) with its digest,
// until the view's channel 3 block arrives, the view is finalized or
// BP_KEEP_MS pass after it (bp_cur), or a newer stream reuses its slot. The
// glue adds BpWhy.Block (the block came before the final part), BpWhy.Verify
// (the verifier gave up) and BpWhy.Leader for a stream whose part 0 came
// before its view's leader was known (provisional) once that leader is
// known and is not the stream's peer.

@deterministic;

const BP_TAG = 0xfb;
const BP_VER = 1;
const BP_VER2 = 2;              // short-id parts (below, "Version 2")
const BP_F_FINAL = 1;
const BP_F_SK = 32;              // version 1, with BP_F_FINAL only: the block's header and trailer bytes follow
const BP_F_ABORT = 2;
const BP_F_HELLO = 4;           // version 2 only, alone: the sender reads version 2
const BP_F_REQ = 8;             // version 2 only, alone: a receiver asks a part's transactions of its leader
const BP_F_RSP = 16;            // version 2 only, alone: the leader's answer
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
const BP_TMO_MS = 1000;         // an open stream of an entered view with no part this long is aborted
const BP_KEEP_MS = 10000;       // an ended stream waits this long for its block at most
const BP_NS = 2;                // stream slots: the node's view and the next
const BP_SKMAX = 131072;        // version 2's final part: the block's header and trailer bytes at most
const BP2_FCAP = 2097152;       // version 2: a part's full entries' records at most (the encoder's)
const BP2_HELLO = 29;           // a HELLO: the header, versions (u8) and id kinds (u8)

// Errors of bp_dec.
enum BpErr {
    None,           // read
    Short,          // shorter than the header
    Tag,            // another tag or version
    Flags,          // unknown flags, or final and abort both
    Abort,          // an abort part with bytes after its header
    Env,            // part 0 shorter than its env record
    Extra,          // the extra data past BP_XMAX or the part
    Count,          // no count, or over BP_TXS
    Tx,             // a transaction of length 0 or past the part
    Fin,            // a final part without its digest and count
    Trail,          // bytes after the part's end
}

// Abort reasons (the glue's counters are indexed by them).
enum BpWhy {
    None,           // none (a stream gone with its block)
    Malformed,
    Leader,
    Order,
    Timeout,
    Newer,
    Peer,
    Count,
    Block,
    Verify,
    View,           // a drop reason only: part 0 of a view neither the node's nor the next
}
const BP_NR = 10;               // the abort reasons are below this (the glue's counters)

// bp_seq's actions (bits).
const BP_A_BEGIN = 1;           // a stream opened: its env at bpd_env
const BP_A_TXS = 2;             // the part's transactions (bpd_k at bpd_tx)
const BP_A_END = 4;             // the stream ended: digest at bpd_dig
const BP_A_ABORT = 8;           // the open stream was aborted (bps_why)
const BP_A_STALE = 16;          // dropped: a part of an older view
const BP_A_DROP = 32;           // dropped: bad, with no stream to abort (bps_why)

// The last part bp_dec read (offsets into it).
var bpd_flags: u64;
var bpd_epoch: Epoch;
var bpd_view: View;
var bpd_idx: u64;
var bpd_env: u64;               // part 0: its env record's offset (BP_HDR), else 0
var bpd_xn: u64;                // part 0: the extra data's length
var bpd_k: u64;                 // transactions
var bpd_tx: u64;                // the first one's record
var bpd_txn: u64;               // the records' bytes
var bpd_dig: u64;               // final: the digest's offset
var bpd_total: u64;             // final: the stream's transaction count
var bpd_ver: u64;               // BP_VER or BP_VER2
enum BpSk {
    No,
    Yes,
}
var bpd_sk: BpSk;               // version 1's final part: Yes when it carries the block's bytes (bpd_pre, bpd_post)
// version 2 (bpd_ver == BP_VER2): bpd_k entries, bpd_tx/bpd_txn the full
// entries' records (bpd_nf of them), and:
var bpd_bm: u64;                // the bitmap's offset (bit i set: entry i is full)
var bpd_ids: u64;               // the ids' offset (8 bytes each, entry order)
var bpd_nf: u64;                // full entries
var bpd_pre: u64;               // final: the block's header bytes (offset, length),
var bpd_pren: u64;
var bpd_post: u64;              // its bytes after the transaction list,
var bpd_postn: u64;
var bpd_ldig: u64;              // and the list digest's offset

// The receiver's stream: the slot bp_load loaded (bps_s; BP_NS: none, an
// empty stream), where bp_seq and bp_tick work.
var bps_s: u64;
var bps_st: u64;                // 0 none, 1 open, 2 ended (waits for its block)
var bps_view: View;
var bps_epoch: Epoch;
var bps_from: u64;              // the peer that sent part 0
var bps_next: u64;              // the next part's index
var bps_n: u64;                 // transactions so far
var bps_t: u64;                 // the last part's time, or the view's start when later (ms)
var bps_why: BpWhy;              // the last abort or drop reason
var bps_dig: [u8; 32];          // ended: the header digest

// The slots (bps_* each, and what bp_rx and bp_cur keep beside).
var bpx_st: [u64; BP_NS];
var bpx_view: [View; BP_NS];
var bpx_epoch: [Epoch; BP_NS];
var bpx_from: [u64; BP_NS];
var bpx_next: [u64; BP_NS];
var bpx_n: [u64; BP_NS];
var bpx_t: [u64; BP_NS];
var bpx_dig: [u8; 64];          // slot s's digest at 32 * s
var bpx_ent: [u64; BP_NS];      // 1: the node has entered its view (it may time out)
var bpx_nx: [u64; BP_NS];       // 1: part 0 came before the node entered its view
var bpx_pv: [u64; BP_NS];       // 1: provisional, its view's leader unknown at part 0
// The node's epoch and view (bp_cur).
var bp_ce: u64;
var bp_cv: u64;
var bps_h: u64;                 // bp_blk: the slot of the block's view's ended stream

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

// Part p (n bytes) checked and read into bpd_*: BpErr.None, or the error.
// Budget: today's static bound, ratchets down (a part's header, then
// bp_walk over at most BP_TXS records; target ~20k).
@insns(57544)
@span(p, n) fn bp_dec(p: u64, n: u64) -> BpErr {
    bpd_env = 0;
    bpd_xn = 0;
    bpd_k = 0;
    bpd_tx = 0;
    bpd_txn = 0;
    bpd_dig = 0;
    bpd_total = 0;
    bpd_ver = BP_VER;
    bpd_sk = BpSk.No;
    bpd_pre = 0;
    bpd_pren = 0;
    bpd_post = 0;
    bpd_postn = 0;
    if n < BP_HDR || n > BP_PMAX {
        return BpErr.Short;
    }
    let h = mem_sl(p, n, 0, BP_HDR);
    if load8(h) != BP_TAG || load8(h + 1) != BP_VER {
        return BpErr.Tag;
    }
    let f = load8(h + 2);
    if f >= 3 {
        if f != BP_F_FINAL + BP_F_SK {
            return BpErr.Flags;
        }
        bpd_sk = BpSk.Yes;
        f = BP_F_FINAL;
    }
    bpd_flags = f;
    bpd_epoch = load64(h + 3);
    bpd_view = load64(h + 11);
    bpd_idx = load64(h + 19);
    if f == BP_F_ABORT {
        if n != BP_HDR {
            return BpErr.Abort;
        }
        return BpErr.None;
    }
    let o = BP_HDR;
    if bpd_idx == 0 {
        if n < BP_HDR + BP_ENV {
            return BpErr.Env;
        }
        let xn = load64(mem_sl(p, n, BP_HDR + 124, 8));
        bpd_env = BP_HDR;
        if xn > BP_XMAX || xn > n - (BP_HDR + BP_ENV) {
            return BpErr.Extra;
        }
        bpd_xn = xn;
        o = BP_HDR + BP_ENV + xn;
    }
    if o > n {
        return BpErr.Count;
    }
    let r0 = n - o;
    if r0 < 8 {
        return BpErr.Count;
    }
    let k = load64(mem_sl(p, n, o, 8));
    if k > BP_TXS {
        return BpErr.Count;
    }
    let t0 = o + 8;
    let q = bp_walk(p, n, t0, k);
    if q < t0 || q > n {
        return BpErr.Tx;
    }
    bpd_tx = t0;
    bpd_k = k;
    bpd_txn = q - t0;
    let e = q;
    if f == BP_F_FINAL {
        let r = n - q;
        if r < BP_FIN {
            return BpErr.Fin;
        }
        bpd_dig = q;
        bpd_total = load64(mem_sl(p, n, q + 32, 8));
        e = q + BP_FIN;
        if bpd_sk == BpSk.Yes {
            if e > n {
                return BpErr.Fin;
            }
            let ra = n - e;
            if ra < 8 {
                return BpErr.Fin;
            }
            let a = load64(mem_sl(p, n, e, 8));
            if a > BP_SKMAX {
                return BpErr.Fin;
            }
            if a > ra - 8 {
                return BpErr.Fin;
            }
            bpd_pre = e + 8;
            bpd_pren = a;
            e = e + 8 + a;
            if e > n {
                return BpErr.Fin;
            }
            let rc = n - e;
            if rc < 8 {
                return BpErr.Fin;
            }
            let c = load64(mem_sl(p, n, e, 8));
            if c > BP_SKMAX - a {
                return BpErr.Fin;
            }
            if c > rc - 8 {
                return BpErr.Fin;
            }
            bpd_post = e + 8;
            bpd_postn = c;
            e = e + 8 + c;
        }
    }
    if e != n {
        return BpErr.Trail;
    }
    return BpErr.None;
}

// The open stream aborted for reason r: BP_A_ABORT, or BP_A_DROP when none
// was open (an ended stream stays).
@total fn bp_kill(r: BpWhy) -> u64 {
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
        return bp_kill(BpWhy.Malformed);
    }
    let v = bpd_view;
    let same = 0;
    if bps_st != 0 && v == bps_view && bpd_epoch == bps_epoch && from == bps_from {
        same = 1;
    }
    if bpd_flags == BP_F_ABORT {
        bps_why = BpWhy.Peer;
        if same == 1 {
            bps_st = 0;
            return BP_A_ABORT;
        }
        return BP_A_DROP;
    }
    if lok == 0 {
        return bp_kill(BpWhy.Leader);
    }
    if bps_st != 0 && v < bps_view {
        return BP_A_STALE;
    }
    let a = 0;
    if bpd_idx == 0 {
        if bps_st != 0 && v == bps_view {
            // a second part 0 for the view: an ended stream goes too
            bps_st = 0;
            bps_why = BpWhy.Order;
            return BP_A_ABORT;
        }
        if bpd_flags == BP_F_FINAL && bpd_total != bpd_k {
            return bp_kill(BpWhy.Count);
        }
        if bps_st == 1 {
            bps_why = BpWhy.Newer;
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
                bps_why = BpWhy.Order;
                return BP_A_ABORT;
            }
            return bp_kill(BpWhy.Order);
        }
        if bpd_flags == BP_F_FINAL && bpd_total != wadd(bps_n, bpd_k) {
            return bp_kill(BpWhy.Count);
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

// The loaded open stream with neither a part nor its view's start since
// BP_TMO_MS before now (bps_t): aborted (BpWhy.Timeout), 1. Only for a
// stream of a view the node has entered (bp_due loads it).
// Budget: today's static bound, ratchets down (a timeout compare).
@insns(25)
@total fn bp_tick(now: u64) -> u64 {
    if bps_st != 1 || now < bps_t || now - bps_t <= BP_TMO_MS {
        return 0;
    }
    bps_st = 0;
    bps_why = BpWhy.Timeout;
    return 1;
}

// ---- slots -----------------------------------------------------------------

// Slot s's stream into bps_* (an empty stream for s >= BP_NS); bps_s = s
// (or BP_NS).
@total fn bp_load(s: u64) -> u64 {
    bps_s = BP_NS;
    bps_st = 0;
    if s >= BP_NS {
        return 0;
    }
    bps_s = s;
    bps_st = bpx_st[s];
    bps_view = bpx_view[s];
    bps_epoch = bpx_epoch[s];
    bps_from = bpx_from[s];
    bps_next = bpx_next[s];
    bps_n = bpx_n[s];
    bps_t = bpx_t[s];
    if bps_st == 2 {
        bp_cp32(bufaddr(bps_dig), mem_sl(bufaddr(bpx_dig), 64, s * 32, 32));
    }
    return 1;
}

// bps_* back into slot s.
@total fn bp_store(s: u64) -> u64 {
    if s >= BP_NS {
        return 0;
    }
    bpx_st[s] = bps_st;
    bpx_view[s] = bps_view;
    bpx_epoch[s] = bps_epoch;
    bpx_from[s] = bps_from;
    bpx_next[s] = bps_next;
    bpx_n[s] = bps_n;
    bpx_t[s] = bps_t;
    if bps_st == 2 {
        bp_cp32(mem_sl(bufaddr(bpx_dig), 64, s * 32, 32), bufaddr(bps_dig));
    }
    return 1;
}

// The slot for the part bp_dec just read (e: its result) from peer from
// (lok: bp_seq's): the slot holding its view's stream; for a good part 0
// of the node's view or the next, from its leader, a free slot or one
// whose stream is of neither (the older first); with its header unread,
// the sender's open stream (the older first). BP_NS: none (bp_seq places
// it in an empty stream: dropped), BP_NS + 1: part 0 of another view
// (BpWhy.View), BP_NS + 2: a part older than a slot's stream (BP_A_STALE).
// Budget: today's static bound, ratchets down (compares over both slots).
@insns(95)
@total fn bp_pick(e: BpErr, from: u64, lok: u64) -> u64 {
    let v = bpd_view;
    let st0 = bpx_st[0];
    let st1 = bpx_st[1];
    let v0 = bpx_view[0];
    let v1 = bpx_view[1];
    if e != BpErr.None && e < BpErr.Abort {
        let o = BP_NS;
        if st0 == 1 && bpx_from[0] == from {
            o = 0;
        }
        if st1 == 1 && bpx_from[1] == from && (o == BP_NS || v1 < v0) {
            o = 1;
        }
        return o;
    }
    if st0 != 0 && v0 == v {
        return 0;
    }
    if st1 != 0 && v1 == v {
        return 1;
    }
    if e == BpErr.None && lok != 0 && bpd_idx == 0 && bpd_flags != BP_F_ABORT {
        if bpd_epoch != bp_ce || v < bp_cv || v - bp_cv > 1 {
            return BP_NS + 1;
        }
        if bpd_flags == BP_F_FINAL && bpd_total != bpd_k {
            return BP_NS;
        }
        if st0 == 0 {
            return 0;
        }
        if st1 == 0 {
            return 1;
        }
        // neither of the node's view nor the next: older epochs, older views
        let x0 = 0;
        let x1 = 0;
        if bpx_epoch[0] != bp_ce || v0 < bp_cv {
            x0 = 1;
        }
        if bpx_epoch[1] != bp_ce || v1 < bp_cv {
            x1 = 1;
        }
        if x0 == 1 && (x1 == 0 || v0 <= v1) {
            return 0;
        }
        if x1 == 1 {
            return 1;
        }
        return BP_NS + 1;
    }
    if (st0 != 0 && v < v0) || (st1 != 0 && v < v1) {
        return BP_NS + 2;
    }
    return BP_NS;
}

// Places the part p (n bytes) bp_dec just read (e: its result) that peer
// from sent at now (ms) in its slot (bp_pick, then bp_seq on it); lok: 0
// when it does not come from its view's leader, 2 when the leader is not
// known yet (the stream is provisional until a part with lok 1 or the
// glue confirms it). bp_seq's BP_A_* actions (an abort of the stream a new
// one replaced: BP_A_ABORT, BpWhy.Newer); bps_s is the slot (BP_NS: none)
// and bps_* its stream.
// Budget: today's static bound, ratchets down (bp_pick, the slot's load
// and store and bp_seq).
@insns(477)
@span(p, n) fn bp_rx(p: u64, n: u64, e: BpErr, from: u64, lok: u64, now: u64) -> u64 {
    let s = bp_pick(e, from, lok);
    if s == BP_NS + 1 {
        bps_s = BP_NS;
        bps_why = BpWhy.View;
        return BP_A_DROP;
    }
    if s == BP_NS + 2 {
        bps_s = BP_NS;
        return BP_A_STALE;
    }
    let ev = 0;
    if e == BpErr.None && s < BP_NS && bpx_st[s] != 0 && bpx_view[s] != bpd_view {
        // a new stream reuses the slot
        if bpx_st[s] == 1 {
            ev = BP_A_ABORT;
            bps_why = BpWhy.Newer;
        }
        bpx_st[s] = 0;
    }
    bp_load(s);
    let a = bp_seq(p, n, e, from, lok, now) | ev;
    if s >= BP_NS {
        return a;
    }
    if (a & BP_A_BEGIN) != 0 {
        bpx_ent[s] = 0;
        bpx_nx[s] = 1;
        if bpd_epoch == bp_ce && bpd_view <= bp_cv {
            bpx_ent[s] = 1;
            bpx_nx[s] = 0;
        }
        bpx_pv[s] = 0;
        if lok == 2 {
            bpx_pv[s] = 1;
        }
    } else if lok == 1 {
        bpx_pv[s] = 0;
    }
    bp_store(s);
    return a;
}

// The node is in view (epoch), finv its last finalized view, at now (ms):
// on a new view, a slot whose view the node now entered starts its
// timeout clock (bps_t) now. An ended stream of a finalized view, or one
// BP_KEEP_MS after its last part or its view's start, goes. The slots it
// emptied (bit s).
// Budget: today's static bound, ratchets down (compares over both slots).
@insns(124)
@total fn bp_cur(epoch: Epoch, view: View, finv: u64, now: u64) -> u64 {
    if epoch != bp_ce || view != bp_cv {
        bp_ce = epoch;
        bp_cv = view;
        let s = 0;
        while s < BP_NS fuel BP_NS {
            if bpx_st[s] != 0 && bpx_ent[s] == 0 && (bpx_epoch[s] != epoch || bpx_view[s] <= view) {
                bpx_ent[s] = 1;
                if bpx_t[s] < now {
                    bpx_t[s] = now;
                }
            }
            s = s + 1;
        }
    }
    let d = 0;
    let i = 0;
    while i < BP_NS fuel BP_NS {
        if bpx_st[i] == 2 {
            let t = bpx_t[i];
            if (bpx_epoch[i] == epoch && bpx_view[i] <= finv) || (now > t && now - t > BP_KEEP_MS) {
                bpx_st[i] = 0;
                d = d | (1 << i);
            }
        }
        i = i + 1;
    }
    return d;
}

// Slot s's open stream of a view the node has entered, loaded for bp_tick
// (then bp_store): 1; else 0.
@total fn bp_due(s: u64) -> u64 {
    if s >= BP_NS || bpx_st[s] != 1 || bpx_ent[s] == 0 {
        return 0;
    }
    return bp_load(s);
}

// Slot s's provisional stream once its view's leader is known: ok 1 (the
// leader is the stream's peer) confirms it; ok 0 aborts it, ended or not
// (BpWhy.Leader): BP_A_ABORT, bps_s = s. 0 otherwise.
@total fn bp_conf(s: u64, ok: u64) -> u64 {
    if s >= BP_NS || bpx_st[s] == 0 || bpx_pv[s] == 0 {
        return 0;
    }
    if ok == 1 {
        bpx_pv[s] = 0;
        return 0;
    }
    bpx_st[s] = 0;
    bps_s = s;
    bps_why = BpWhy.Leader;
    return BP_A_ABORT;
}

// The channel 3 block of view v (epoch) arrived: a stream still open for v
// or an earlier view goes (bit s: aborted, BpWhy.Block), an ended one of an
// earlier view too (bit BP_NS + s: its block never came); bps_h is the
// slot whose stream of v ended (its digest to compare; the glue empties it,
// bp_drop), BP_NS when none. A later view's stream stays.
// Budget: today's static bound, ratchets down (compares over both slots).
@insns(92)
@total fn bp_blk(epoch: Epoch, v: View) -> u64 {
    bps_h = BP_NS;
    let d = 0;
    let s = 0;
    while s < BP_NS fuel BP_NS {
        let st = bpx_st[s];
        let w = bpx_view[s];
        if st == 1 && v >= w {
            bpx_st[s] = 0;
            d = d | (1 << s);
        }
        if st == 2 && w < v {
            bpx_st[s] = 0;
            d = d | (1 << (BP_NS + s));
        }
        if st == 2 && w == v && bpx_epoch[s] == epoch {
            bps_h = s;
        }
        s = s + 1;
    }
    return d;
}

// Slot s emptied.
@total fn bp_drop(s: u64) -> u64 {
    if s < BP_NS {
        bpx_st[s] = 0;
    }
    return 0;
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
@span(b, cap, env, BP_ENV, x, xn, d, 32) fn bp_put_part(b: u64, cap: u64, o: u64, flags: u64, epoch: Epoch, view: View, idx: u64, env: u64, x: u64, xn: u64, k: u64, d: u64, total: u64) -> u64 {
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

// The final part at b (cap bytes, e of them, bp_put_part's) given the
// block's header bytes (pre, pn) and those after its transaction list
// (post, qn): flags BP_F_FINAL | BP_F_SK and the two appended. The part's
// new length, or 0 when it is not a final part or they do not fit.
@span(b, cap, pre, pn, post, qn) @pre(cap <= BP_PMAX) fn bp_put_skel(b: u64, cap: u64, e: u64, pre: u64, pn: u64, post: u64, qn: u64) -> u64 {
    if cap < BP_HDR || e < BP_HDR || e > cap || pn > BP_SKMAX || qn > BP_SKMAX - pn {
        return 0;
    }
    let h = mem_sl(b, cap, 0, BP_HDR);
    if load8(h + 2) != BP_F_FINAL {
        return 0;
    }
    let r = cap - e;
    if r < 16 {
        return 0;
    }
    let room = r - 16;
    if pn > room || qn > room - pn {
        return 0;
    }
    store64(mem_sl(b, cap, e, 8), pn);
    if pn > 0 {
        bp_copy(mem_sl(b, cap, e + 8, pn), pre, pn);
    }
    let o = e + 8 + pn;
    store64(mem_sl(b, cap, o, 8), qn);
    if qn > 0 {
        bp_copy(mem_sl(b, cap, o + 8, qn), post, qn);
    }
    store8(h + 2, BP_F_FINAL + BP_F_SK);
    return o + 8 + qn;
}

// An abort part for view at b (cap bytes): BP_HDR.
@span(b, cap) fn bp_put_abort(b: u64, cap: u64, epoch: Epoch, view: View, idx: u64) -> u64 {
    let h = mem_sl(b, cap, 0, BP_HDR);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER);
    store8(h + 2, BP_F_ABORT);
    store64(h + 3, epoch);
    store64(h + 11, view);
    store64(h + 19, idx);
    return BP_HDR;
}


// ---- version 2: short ids ---------------------------------------------------
//
// A version 2 part (docs/engine/bparts_shortid.md) keeps version 1's header,
// part 0's env record and extra data and the stream rules; its entries are
// either an 8-byte short id (the first 8 bytes of the transaction's hash, as
// node/mempool.tl keys its tables: the receiver holds that transaction from
// gossip) or a full entry (version 1's record: u64 LE length, raw bytes):
//   k        u64 LE   entries, at most BP_TXS
//   idkind   u8       0 (the hash's first 8 bytes; others reserved)
//   bitmap   (k + 7) / 8 bytes, bit i (byte i / 8, bit i % 8) set: entry i is full;
//            bits past k are 0
//   ids      8 bytes per id entry, in entry order
//   fulls    per full entry, in entry order: length u64 LE (>= 1), raw bytes
// The final part then carries what rebuilds the block from its transactions:
//   the header's bytes: length u64 LE (<= BP_SKMAX), the header's RLP;
//   the block's bytes after its transaction list: length u64 LE, bytes;
//   the list digest (32: keccak256 of the transactions' 32-byte hashes, in
//   order, so a receiver that resolved an id to another transaction of the
//   same 8 bytes finds out before it uses the block), the header digest
//   (32) and the stream's transaction count (u64 LE).
// A HELLO (flags BP_F_HELLO alone, BP2_HELLO bytes: the header, a versions
// byte, bit 1 version 2, and an id kinds byte, bit 0 kind 0) says its sender
// reads version 2. A version 1 receiver refuses every version 2 message
// (BpErr.Tag).
// A REQ (flags BP_F_REQ alone; epoch, view and index name a part of the
// stream) asks the stream's leader for some of that part's transactions:
//   m        u64 LE   positions, 1..BP_TXS
//   then m positions within the part, u16 LE each, ascending, below BP_TXS.
// Its RSP (flags BP_F_RSP alone, the REQ's epoch, view and index) answers:
//   m        u64 LE   entries, 1..BP_TXS
//   then per entry, ascending by position: the position (u16 LE), the
//   length (u64 LE; 0: the leader no longer holds it) and the raw bytes.

// Part p (n bytes) of version 2 (its second byte BP_VER2) checked and read
// into bpd_* as bp_dec reads version 1's: BpErr.None, or the error. A HELLO
// reads as BpErr.None with bpd_flags BP_F_HELLO.
@span(p, n) fn bp2_dec(p: u64, n: u64) -> BpErr {
    bpd_env = 0;
    bpd_xn = 0;
    bpd_k = 0;
    bpd_tx = 0;
    bpd_txn = 0;
    bpd_dig = 0;
    bpd_total = 0;
    bpd_ver = BP_VER2;
    bpd_bm = 0;
    bpd_ids = 0;
    bpd_nf = 0;
    bpd_pre = 0;
    bpd_pren = 0;
    bpd_post = 0;
    bpd_postn = 0;
    bpd_ldig = 0;
    if n < BP_HDR || n > BP_PMAX {
        return BpErr.Short;
    }
    let h = mem_sl(p, n, 0, BP_HDR);
    if load8(h) != BP_TAG || load8(h + 1) != BP_VER2 {
        return BpErr.Tag;
    }
    let f = load8(h + 2);
    bpd_flags = f;
    bpd_epoch = load64(h + 3);
    bpd_view = load64(h + 11);
    bpd_idx = load64(h + 19);
    if f == BP_F_HELLO {
        if n != BP2_HELLO {
            return BpErr.Abort;
        }
        return BpErr.None;
    }
    if f == BP_F_REQ || f == BP_F_RSP {
        return bp2_fdec(p, n, f);
    }
    if f >= 3 {
        return BpErr.Flags;
    }
    if f == BP_F_ABORT {
        if n != BP_HDR {
            return BpErr.Abort;
        }
        return BpErr.None;
    }
    let o = BP_HDR;
    if bpd_idx == 0 {
        if n < BP_HDR + BP_ENV {
            return BpErr.Env;
        }
        let xn = load64(mem_sl(p, n, BP_HDR + 124, 8));
        bpd_env = BP_HDR;
        if xn > BP_XMAX || xn > n - (BP_HDR + BP_ENV) {
            return BpErr.Extra;
        }
        bpd_xn = xn;
        o = BP_HDR + BP_ENV + xn;
    }
    return bp2_body(p, n, o, f);
}

// Version 2's entries from offset o of part p (n bytes; flags f): bpd_*.
// Budget: today's static bound, ratchets down (the bitmap's count, then
// bp_walk over the full entries).
@span(p, n) @pre(n <= BP_PMAX) fn bp2_body(p: u64, n: u64, o: u64, f: u64) -> BpErr {
    if o > n || n - o < 9 {
        return BpErr.Count;
    }
    let k = load64(mem_sl(p, n, o, 8));
    if k > BP_TXS {
        return BpErr.Count;
    }
    if load8(mem_sl(p, n, o + 8, 1)) != 0 {
        return BpErr.Count;
    }
    let bm = o + 9;
    let bml = (k + 7) / 8;
    if bm > n || bml > n - bm {
        return BpErr.Count;
    }
    let nf = bp2_pop(p, n, bm, k);
    if nf > k {
        return BpErr.Count;
    }
    let nid = k - nf;
    let io = bm + bml;
    if io > n || 8 * nid > n - io {
        return BpErr.Tx;
    }
    let fo = io + 8 * nid;
    let q = bp_walk(p, n, fo, nf);
    if q < fo || q > n {
        return BpErr.Tx;
    }
    bpd_k = k;
    bpd_bm = bm;
    bpd_ids = io;
    bpd_nf = nf;
    bpd_tx = fo;
    bpd_txn = q - fo;
    let e = q;
    if f == BP_F_FINAL {
        if e > n || n - e < 8 {
            return BpErr.Fin;
        }
        let a = load64(mem_sl(p, n, e, 8));
        let ra = n - e;
        if ra < 8 || a > BP_SKMAX {
            return BpErr.Fin;
        }
        if a > ra - 8 {
            return BpErr.Fin;
        }
        bpd_pre = e + 8;
        bpd_pren = a;
        e = e + 8 + a;
        if e > n || n - e < 8 {
            return BpErr.Fin;
        }
        let c = load64(mem_sl(p, n, e, 8));
        let rc = n - e;
        if rc < 8 || c > BP_SKMAX || a > BP_SKMAX {
            return BpErr.Fin;
        }
        if c > rc - 8 || a + c > BP_SKMAX {
            return BpErr.Fin;
        }
        bpd_post = e + 8;
        bpd_postn = c;
        e = e + 8 + c;
        if e > n || n - e < 72 {
            return BpErr.Fin;
        }
        bpd_ldig = e;
        bpd_dig = e + 32;
        bpd_total = load64(mem_sl(p, n, e + 64, 8));
        e = e + 72;
    }
    if e != n {
        return BpErr.Trail;
    }
    return BpErr.None;
}

// The set bits among the first k of the bitmap at offset bm of p (n bytes,
// (k + 7) / 8 of them there): their count, or k + 1 when a bit past k is set.
@span(p, n) @pre(k <= BP_TXS) fn bp2_pop(p: u64, n: u64, bm: u64, k: u64) -> u64 {
    let bml = (k + 7) / 8;
    if bm > n || bml > n - bm {
        return k + 1;
    }
    let c = 0;
    let j = 0;
    while j < bml fuel 256 {
        let x = load8(mem_sl(p, n, bm + j, 1));
        let b = 0;
        while b < 8 fuel 8 {
            if ((x >> b) & 1) == 1 {
                if 8 * j + b >= k {
                    return k + 1;
                }
                c = wadd(c, 1);
            }
            b = b + 1;
        }
        j = j + 1;
    }
    return c;
}

// Walking the part bp_dec just read (version 2): bp2_it0, then bp2_next per
// entry: 1 an id (bpw_id), 2 a full entry (its raw bytes at offset bpw_t,
// bpw_m of them), 0 past the last.
var bpw_i: u64;
var bpw_k: u64;
var bpw_bm: u64;
var bpw_io: u64;
var bpw_fo: u64;
var bpw_id: u64;
var bpw_t: u64;
var bpw_m: u64;
@total fn bp2_it0() -> u64 {
    bpw_i = 0;
    bpw_k = bpd_k;
    bpw_bm = bpd_bm;
    bpw_io = bpd_ids;
    bpw_fo = bpd_tx;
    return 0;
}

@span(p, n) fn bp2_next(p: u64, n: u64) -> u64 {
    let i = bpw_i;
    if i >= bpw_k || i >= BP_TXS {
        return 0;
    }
    bpw_i = i + 1;
    let x = load8(mem_sl(p, n, bpw_bm + i / 8, 1));
    if ((x >> (i & 7)) & 1) == 1 {
        let o = bpw_fo;
        if o > n || n - o < 8 {
            return 0;
        }
        let m = load64(mem_sl(p, n, o, 8));
        let r = n - o;
        if r < 8 || m == 0 {
            return 0;
        }
        if m > r - 8 {
            return 0;
        }
        bpw_t = o + 8;
        bpw_m = m;
        bpw_fo = o + 8 + m;
        return 2;
    }
    let io = bpw_io;
    bpw_id = load64(mem_sl(p, n, io, 8));
    bpw_io = wadd(io, 8);
    return 1;
}

// The encoder: bp2_reset, then bp2_add_id / bp2_add_full per entry (each 1
// added, 0 when the part is full: BP_TXS entries, or the full entry does
// not fit BP2_FCAP), bp2_skel before the final part, then bp2_put.
var bpe_k: u64;
var bpe_nid: u64;
var bpe_fn: u64;
var bpe_bm: [u8; 256];
var bpe_ids: [u8; 16384];
var bpe_fu: [u8; BP2_FCAP];
var bpe_sk: [u8; BP_SKMAX];
var bpe_pren: u64;
var bpe_postn: u64;
var bpe_ld: [u8; 32];

@total fn bp2_reset() -> u64 {
    let b = bufaddr(bpe_bm);
    let j = 0;
    while j < 32 fuel 32 {
        store64(b + 8 * j, 0);
        j = j + 1;
    }
    bpe_k = 0;
    bpe_nid = 0;
    bpe_fn = 0;
    return 0;
}

@total fn bp2_add_id(id: u64) -> u64 {
    let k = bpe_k;
    let j = bpe_nid;
    if k >= BP_TXS || j >= BP_TXS {
        return 0;
    }
    store64(mem_sl(bufaddr(bpe_ids), 16384, 8 * j, 8), id);
    bpe_nid = j + 1;
    bpe_k = k + 1;
    return 1;
}

@span(t, m) fn bp2_add_full(t: u64, m: u64) -> u64 {
    let k = bpe_k;
    let o = bpe_fn;
    if k >= BP_TXS || m == 0 || o > BP2_FCAP {
        return 0;
    }
    let r = BP2_FCAP - o;
    if r < 8 || m > r - 8 {
        return 0;
    }
    let fu = bufaddr(bpe_fu);
    store64(mem_sl(fu, BP2_FCAP, o, 8), m);
    bp_copy(mem_sl(fu, BP2_FCAP, o + 8, m), t, m);
    bpe_fn = o + 8 + m;
    let bb = mem_sl(bufaddr(bpe_bm), 256, k / 8, 1);
    store8(bb, load8(bb) | (1 << (k & 7)));
    bpe_k = k + 1;
    return 1;
}

// The final part's block bytes: the header's (pre, pn) and those after the
// transaction list (post, qn), and the list digest ld. 1, 0 too long.
@span(pre, pn, post, qn, ld, 32) fn bp2_skel(pre: u64, pn: u64, post: u64, qn: u64, ld: u64) -> u64 {
    if pn > BP_SKMAX || qn > BP_SKMAX - pn {
        return 0;
    }
    let sk = bufaddr(bpe_sk);
    if pn > 0 {
        bp_copy(mem_sl(sk, BP_SKMAX, 0, pn), pre, pn);
    }
    if qn > 0 {
        bp_copy(mem_sl(sk, BP_SKMAX, pn, qn), post, qn);
    }
    bpe_pren = pn;
    bpe_postn = qn;
    bp_cp32(bufaddr(bpe_ld), ld);
    return 1;
}

// The part the encoder holds, at b (cap bytes): the header (flags, epoch,
// view, idx), part 0's env record and extra data (as version 1), the
// entries and, final, the block bytes bp2_skel kept, the list digest, the
// header digest d and the stream's count total. Its length, 0 when it does
// not fit.
@span(b, cap, env, BP_ENV, x, xn, d, 32) fn bp2_put(b: u64, cap: u64, flags: u64, epoch: Epoch, view: View, idx: u64, env: u64, x: u64, xn: u64, d: u64, total: u64) -> u64 {
    let k = bpe_k;
    let nid = bpe_nid;
    let fl = bpe_fn;
    if xn > BP_XMAX || k > BP_TXS || flags >= 3 || fl > BP2_FCAP || cap > BP_PMAX {
        return 0;
    }
    if nid > BP_TXS {
        return 0;
    }
    if nid > k {
        return 0;
    }
    let pn = bpe_pren;
    let qn = bpe_postn;
    if pn > BP_SKMAX || qn > BP_SKMAX - pn {
        return 0;
    }
    let bml = (k + 7) / 8;
    let o = BP_HDR;
    if idx == 0 {
        o = BP_HDR + BP_ENV + xn;
    }
    let need = o + 9 + bml + 8 * nid + fl;
    if flags == BP_F_FINAL {
        need = need + 16 + pn + qn + 72;
    }
    if need > cap {
        return 0;
    }
    let h = mem_sl(b, cap, 0, BP_HDR);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER2);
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
    store64(mem_sl(b, cap, o, 8), k);
    store8(mem_sl(b, cap, o + 8, 1), 0);
    o = o + 9;
    if bml > 0 {
        bp_copy(mem_sl(b, cap, o, bml), bufaddr(bpe_bm), bml);
    }
    o = o + bml;
    let ni = nid * 8;
    if ni > 16384 {
        return 0;
    }
    if ni > 0 {
        bp_copy(mem_sl(b, cap, o, ni), mem_sl(bufaddr(bpe_ids), 16384, 0, ni), ni);
    }
    o = o + ni;
    if fl > 0 {
        bp_copy(mem_sl(b, cap, o, fl), bufaddr(bpe_fu), fl);
    }
    o = o + fl;
    if flags == BP_F_FINAL {
        let sk = bufaddr(bpe_sk);
        store64(mem_sl(b, cap, o, 8), pn);
        if pn > 0 {
            bp_copy(mem_sl(b, cap, o + 8, pn), sk, pn);
        }
        o = o + 8 + pn;
        store64(mem_sl(b, cap, o, 8), qn);
        if qn > 0 {
            bp_copy(mem_sl(b, cap, o + 8, qn), mem_sl(sk, BP_SKMAX, pn, qn), qn);
        }
        o = o + 8 + qn;
        bp_cp32(mem_sl(b, cap, o, 32), bufaddr(bpe_ld));
        bp_cp32(mem_sl(b, cap, o + 32, 32), d);
        store64(mem_sl(b, cap, o + 64, 8), total);
        o = o + 72;
    }
    return o;
}

// A HELLO at b (cap bytes): BP2_HELLO.
@span(b, cap) fn bp2_hello(b: u64, cap: u64) -> u64 {
    let h = mem_sl(b, cap, 0, BP2_HELLO);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER2);
    store8(h + 2, BP_F_HELLO);
    store64(h + 3, 0);
    store64(h + 11, 0);
    store64(h + 19, 0);
    store8(h + 27, 3);
    store8(h + 28, 1);
    return BP2_HELLO;
}

// ---- version 2: fetching single transactions (REQ, RSP) ----

// A u16 LE at offset o of p (n bytes); 65536 past the end.
@span(p, n) fn bp2_ld16(p: u64, n: u64, o: u64) -> u64 {
    if o > n || n - o < 2 {
        return 65536;
    }
    return load8(mem_sl(p, n, o, 1)) | (load8(mem_sl(p, n, o + 1, 1)) << 8);
}

// A REQ or RSP (flags f) of p (n bytes) checked: bpd_k its count, bpd_ids
// (a REQ) its first position or bpd_tx (an RSP) its first entry, bpd_txn
// the entries' bytes.
@span(p, n) @pre(n <= BP_PMAX) fn bp2_fdec(p: u64, n: u64, f: u64) -> BpErr {
    if n < BP_HDR + 8 {
        return BpErr.Count;
    }
    let m = load64(mem_sl(p, n, BP_HDR, 8));
    if m == 0 || m > BP_TXS {
        return BpErr.Count;
    }
    let o = BP_HDR + 8;
    let j = 0;
    let last = 0;
    if f == BP_F_REQ {
        if n - o != 2 * m {
            return BpErr.Trail;
        }
        while j < m fuel BP_TXS {
            let q = bp2_ld16(p, n, o + 2 * j);
            if q >= BP_TXS || (j > 0 && q <= last) {
                return BpErr.Tx;
            }
            last = q;
            j = j + 1;
        }
        bpd_k = m;
        bpd_ids = o;
        bpd_tx = o;
        bpd_txn = n - o;
        return BpErr.None;
    }
    while j < m fuel BP_TXS {
        if o > n || n - o < 10 {
            return BpErr.Tx;
        }
        let q = bp2_ld16(p, n, o);
        let len = load64(mem_sl(p, n, o + 2, 8));
        if q >= BP_TXS || (j > 0 && q <= last) {
            return BpErr.Tx;
        }
        let r = n - o;
        if r < 10 || len > r - 10 {
            return BpErr.Tx;
        }
        o = o + 10 + len;
        last = q;
        j = j + 1;
    }
    if o != n {
        return BpErr.Trail;
    }
    bpd_k = m;
    bpd_tx = BP_HDR + 8;
    bpd_txn = n - (BP_HDR + 8);
    return BpErr.None;
}

// Position j of the REQ bp2_dec just read (p, n bytes); 65536 past them.
@span(p, n) fn bp2_req_at(p: u64, n: u64, j: u64) -> u64 {
    if j >= bpd_k || j >= BP_TXS {
        return 65536;
    }
    return bp2_ld16(p, n, wadd(bpd_ids, 2 * j));
}

// Walking the RSP bp2_dec just read: bp2_rit0, then bp2_rnext per entry: 1
// with its position bpw_q and its bytes at offset bpw_t, bpw_m of them (0:
// not held), 0 past the last.
var bpw_q: u64;
@total fn bp2_rit0() -> u64 {
    bpw_i = 0;
    bpw_k = bpd_k;
    bpw_fo = bpd_tx;
    return 0;
}

@span(p, n) fn bp2_rnext(p: u64, n: u64) -> u64 {
    let i = bpw_i;
    if i >= bpw_k || i >= BP_TXS {
        return 0;
    }
    bpw_i = i + 1;
    let o = bpw_fo;
    if o > n || n - o < 10 {
        return 0;
    }
    let len = load64(mem_sl(p, n, o + 2, 8));
    let r = n - o;
    if r < 10 || len > r - 10 {
        return 0;
    }
    bpw_q = bp2_ld16(p, n, o);
    bpw_t = o + 10;
    bpw_m = len;
    bpw_fo = o + 10 + len;
    return 1;
}

// A REQ or RSP's header (flags f) at b (cap bytes), its count 0: the
// offset of its first position or entry, 0 when cap is too small.
@span(b, cap) fn bp2_fput(b: u64, cap: u64, f: u64, epoch: Epoch, view: View, idx: u64) -> u64 {
    if cap < BP_HDR + 8 {
        return 0;
    }
    let h = mem_sl(b, cap, 0, BP_HDR + 8);
    store8(h, BP_TAG);
    store8(h + 1, BP_VER2);
    store8(h + 2, f);
    store64(h + 3, epoch);
    store64(h + 11, view);
    store64(h + 19, idx);
    store64(h + 27, 0);
    return BP_HDR + 8;
}

// Position q added to the REQ at b (cap bytes) at offset o, its count
// raised: the next offset, 0 when it does not fit.
@span(b, cap) fn bp2_req_add(b: u64, cap: u64, o: u64, q: u64) -> u64 {
    if cap < BP_HDR + 8 || o > cap || cap - o < 2 || q >= BP_TXS {
        return 0;
    }
    store8(mem_sl(b, cap, o, 1), q & 255);
    store8(mem_sl(b, cap, o + 1, 1), q >> 8);
    let c = mem_sl(b, cap, BP_HDR, 8);
    store64(c, wadd(load64(c), 1));
    return o + 2;
}

// Entry q (m bytes at t; m 0: not held) added to the RSP at b (cap bytes)
// at offset o, its count raised: the next offset, 0 when it does not fit.
@span(b, cap, t, m) fn bp2_rsp_add(b: u64, cap: u64, o: u64, q: u64, t: u64, m: u64) -> u64 {
    if cap < BP_HDR + 8 || o > cap || cap - o < 10 || q >= BP_TXS {
        return 0;
    }
    let r = cap - o;
    if r < 10 || m > r - 10 || m > BP_PMAX {
        return 0;
    }
    store8(mem_sl(b, cap, o, 1), q & 255);
    store8(mem_sl(b, cap, o + 1, 1), q >> 8);
    store64(mem_sl(b, cap, o + 2, 8), m);
    if m > 0 {
        bp_copy(mem_sl(b, cap, o + 10, m), t, m);
    }
    let c = mem_sl(b, cap, BP_HDR, 8);
    store64(c, wadd(load64(c), 1));
    return o + 10 + m;
}
