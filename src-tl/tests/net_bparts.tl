// net/bparts.tl checks (no arguments): block parts encoded and decoded
// back (a three-part stream with extra data, an empty block in one final
// part 0), every malformed part bp_dec refuses with its error and the open
// stream it aborts, and the receiver's sequencing: a gap, a duplicate, a
// part out of order or without part 0, from another peer or another epoch,
// from a peer that does not lead the view, a final count that differs, the
// leader's abort part, a newer view's part 0, a stale part, a timeout and a
// part after the final one; then the two slots (the node's view and the
// next): a next view's stream beside an ended one, the block's hit with
// the next view's stream left open, the two interleaved, the next view's
// stream not timed out until the node enters it, then timed from the
// view's start or its last part, ended streams dropped when finalized or
// BP_KEEP_MS later, part 0 of any other view dropped, a provisional
// stream's leader confirmed or not, a slot reused and malformed parts.

var tb_lab: [u8; 16] = "net_bparts";
const TB_CAP = 65536;
var tb_b: [u8; 65536];
var tb_env: [u8; 132];
var tb_x: [u8; 8] = "extra";
var tb_d: [u8; 32];
var tb_t: [u8; 4096];
const TB_MAX = 1000000;
@capacity(TB_MAX, drop) var tb_pass: u64;
@capacity(TB_MAX, drop) var tb_fail: u64;

@span(a, 16) fn tb_puts(a: u64) -> u64 {
    let i = 0;
    while i < 16 && load8(a + i) != 0 fuel 16 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn tb_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        if tb_pass < TB_MAX {
            tb_pass = tb_pass + 1;
        }
        return 0;
    }
    if tb_fail < TB_MAX {
        tb_fail = tb_fail + 1;
    }
    tb_puts(bufaddr(tb_lab));
    put(' ');
    put('F');
    put('A');
    put('I');
    put('L');
    put(' ');
    put_num(id);
    put('\n');
    flush();
    return 0;
}

// Transaction j's length (1..40) and first byte offset in tb_t.
@total fn tb_len(j: u64) -> u64 {
    return 1 + (j % 4096 * 7) % 40;
}
@total fn tb_off(j: u64) -> u64 {
    return (j % 4096 * 13) % 2048;
}

// Part idx of a stream into tb_b: k transactions from j0 on, flags, the
// final count total. Its length (0: did not fit).
fn tb_mk(epoch: u64, view: u64, idx: u64, flags: u64, j0: u64, k: u64, total: u64) -> u64 {
    let b = bufaddr(tb_b);
    let xn = 0;
    if idx == 0 {
        xn = 5;
    }
    let o = bp_tx_at(idx, xn);
    let j = 0;
    while j < k fuel 4096 {
        let m = tb_len(j0 + j);
        o = bp_put_tx(b, TB_CAP, o, mem_sl(bufaddr(tb_t), 4096, tb_off(j0 + j), m), m);
        if o == 0 {
            return 0;
        }
        j = j + 1;
    }
    return bp_put_part(b, TB_CAP, o, flags, epoch, view, idx, bufaddr(tb_env), bufaddr(tb_x), xn, k, bufaddr(tb_d), total);
}

// The transactions bp_dec read from tb_b are j0.. (bytes and lengths).
fn tb_txs_are(j0: u64) -> u64 {
    let b = bufaddr(tb_b);
    let o = bpd_tx;
    let k = bpd_k;
    if k > 4096 || o > TB_CAP || j0 > 4096 {
        return 0;
    }
    let j = 0;
    while j < k fuel 4096 {
        if o > TB_CAP {
            return 0;
        }
        let m = load64(mem_sl(b, TB_CAP, o, 8));
        if m != tb_len(j0 + j) || m > 64 {
            return 0;
        }
        if mem_eq(mem_sl(b, TB_CAP, o + 8, m), mem_sl(bufaddr(tb_t), 4096, tb_off(j0 + j), m), m) == 0 {
            return 0;
        }
        o = o + 8 + m;
        j = j + 1;
    }
    return bpd_txn <= TB_CAP && o == bpd_tx + bpd_txn;
}

// bp_dec over tb_b's first n bytes.
fn tb_dec(n: u64) -> BpErr {
    return bp_dec(mem_sl(bufaddr(tb_b), TB_CAP, 0, n), n);
}

// bp_seq over tb_b's first n bytes (e: bp_dec's result).
fn tb_sq(n: u64, e: u64, from: u64, lok: u64, now: u64) -> u64 {
    return bp_seq(mem_sl(bufaddr(tb_b), TB_CAP, 0, n), n, e, from, lok, now);
}

// Decodes and places tb_b's first n bytes as peer from's part (leader ok
// lok) at now: bp_seq's actions.
fn tb_rx(n: u64, from: u64, lok: u64, now: u64) -> u64 {
    let b = mem_sl(bufaddr(tb_b), TB_CAP, 0, n);
    let e = bp_dec(b, n);
    return bp_seq(b, n, e, from, lok, now);
}

// A fresh receiver with view's stream open from peer 1 (part 0, 2 txs).
fn tb_open(view: u64) -> u64 {
    bps_st = 0;
    let n = tb_mk(7, view, 0, 0, 0, 2, 0);
    return tb_rx(n, 1, 1, 1000);
}

fn tb_roundtrip() -> u64 {
    // env: every word distinct, a digest
    let i = 0;
    while i < 132 fuel 132 {
        store8(bufaddr(tb_env) + i, (i * 31 + 5) % 256);
        i = i + 1;
    }
    i = 0;
    while i < 32 fuel 32 {
        store8(bufaddr(tb_d) + i, 200 - i);
        i = i + 1;
    }
    i = 0;
    while i < 4096 fuel 4096 {
        store8(bufaddr(tb_t) + i, (i * 11 + 3) % 256);
        i = i + 1;
    }
    bps_st = 0;
    let b = bufaddr(tb_b);
    // part 0: env, extra, 2 txs
    let n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(n > 0, 1);
    let e = tb_dec(n);
    tb_check(e == BpErr.None, 2);
    tb_check(bpd_epoch == 7 && bpd_view == 42 && bpd_idx == 0 && bpd_flags == 0 && bpd_k == 2, 3);
    tb_check(bpd_env == BP_HDR && bpd_xn == 5, 4);
    // the env record as given, its length word set to the extra data's
    tb_check(mem_eq(mem_sl(b, TB_CAP, BP_HDR, 124), bufaddr(tb_env), 124) == 1 && load64(b + BP_HDR + 124) == 5, 5);
    tb_check(mem_eq(mem_sl(b, TB_CAP, BP_HDR + BP_ENV, 5), bufaddr(tb_x), 5) == 1, 6);
    tb_check(tb_txs_are(0) == 1, 7);
    tb_check(tb_sq(n, e, 1, 1, 1000) == (BP_A_BEGIN | BP_A_TXS), 8);
    tb_check(bps_st == 1 && bps_view == 42 && bps_epoch == 7 && bps_next == 1 && bps_n == 2, 9);
    // part 1: 3 txs
    n = tb_mk(7, 42, 1, 0, 2, 3, 0);
    e = tb_dec(n);
    tb_check(e == BpErr.None && bpd_idx == 1 && bpd_k == 3 && bpd_env == 0 && bpd_tx == BP_HDR + 8, 10);
    tb_check(tb_txs_are(2) == 1, 11);
    tb_check(tb_sq(n, e, 1, 1, 1100) == BP_A_TXS, 12);
    // part 2, final: 1 tx, the digest, 6 in all
    n = tb_mk(7, 42, 2, BP_F_FINAL, 5, 1, 6);
    e = tb_dec(n);
    tb_check(e == BpErr.None && bpd_flags == BP_F_FINAL && bpd_total == 6 && bpd_k == 1, 13);
    tb_check(tb_txs_are(5) == 1 && mem_eq(mem_sl(b, TB_CAP, bpd_dig, 32), bufaddr(tb_d), 32) == 1, 14);
    tb_check(tb_sq(n, e, 1, 1, 1200) == (BP_A_TXS | BP_A_END), 15);
    tb_check(bps_st == 2 && bps_n == 6 && mem_eq(bufaddr(bps_dig), bufaddr(tb_d), 32) == 1, 16);
    // an ended stream does not time out
    tb_check(bp_tick(100000) == 0 && bps_st == 2, 17);
    // an empty block: part 0 final with no transaction
    bps_st = 0;
    n = tb_mk(8, 50, 0, BP_F_FINAL, 0, 0, 0);
    e = tb_dec(n);
    tb_check(e == BpErr.None && bpd_k == 0 && bpd_total == 0 && n == BP_HDR + BP_ENV + 5 + 8 + BP_FIN, 18);
    tb_check(tb_sq(n, e, 3, 1, 1000) == (BP_A_BEGIN | BP_A_TXS | BP_A_END) && bps_st == 2 && bps_from == 3, 19);
    // an abort part
    n = bp_put_abort(b, TB_CAP, 8, 51, 4);
    e = tb_dec(n);
    tb_check(n == BP_HDR && e == BpErr.None && bpd_flags == BP_F_ABORT && bpd_view == 51 && bpd_idx == 4, 20);
    // a batch at the sender's caps fits a part
    let o = bp_tx_at(1, 0);
    let j = 0;
    while j < 1000 && o != 0 fuel 1000 {
        o = bp_put_tx(b, TB_CAP, o, mem_sl(bufaddr(tb_t), 4096, 0, 40), 40);
        j = j + 1;
    }
    tb_check(o == BP_HDR + 8 + 1000 * 48, 21);
    // a transaction past the buffer does not fit, nor one of length 0
    tb_check(bp_put_tx(b, TB_CAP, TB_CAP - 60, mem_sl(bufaddr(tb_t), 4096, 0, 40), 40) == 0, 22);
    tb_check(bp_put_tx(b, TB_CAP, 100, bufaddr(tb_t), 0) == 0, 23);
    tb_check(bp_put_part(b, TB_CAP, 10, 0, 7, 42, 0, bufaddr(tb_env), bufaddr(tb_x), 5, 0, bufaddr(tb_d), 0) == 0, 24);
    return 0;
}

// A malformed part (tb_b's first n bytes) refused with error want, and it
// aborts an open stream (BpWhy.Malformed); with none open it is dropped.
fn tb_bad(n: u64, want: BpErr, id: u64) -> u64 {
    let b = mem_sl(bufaddr(tb_b), TB_CAP, 0, n);
    let e = bp_dec(b, n);
    tb_check(e == want, id);
    bps_st = 1;
    bps_view = 42;
    bps_epoch = 7;
    bps_from = 1;
    bps_next = 1;
    tb_check(bp_seq(b, n, e, 1, 1, 1000) == BP_A_ABORT && bps_st == 0 && bps_why == BpWhy.Malformed, id + 1);
    tb_check(bp_seq(b, n, e, 1, 1, 1000) == BP_A_DROP, id + 2);
    return 0;
}

fn tb_malformed() -> u64 {
    let b = bufaddr(tb_b);
    let n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    if n < 150 || n > 400 {
        tb_check(0, 99);
        return 0;
    }
    tb_bad(BP_HDR - 1, BpErr.Short, 100);
    tb_bad(0, BpErr.Short, 103);
    store8(b, 0xfa);
    tb_bad(n, BpErr.Tag, 106);
    store8(b, BP_TAG);
    store8(b + 1, 2);
    tb_bad(n, BpErr.Tag, 109);
    store8(b + 1, BP_VER);
    store8(b + 2, 3);
    tb_bad(n, BpErr.Flags, 112);
    store8(b + 2, 4);
    tb_bad(n, BpErr.Flags, 115);
    store8(b + 2, 0);
    tb_check(tb_dec(n) == BpErr.None, 118);
    // truncated: the env record, the extra data, the count, a transaction
    tb_bad(BP_HDR + BP_ENV - 1, BpErr.Env, 120);
    tb_bad(BP_HDR + BP_ENV + 4, BpErr.Extra, 123);
    tb_bad(BP_HDR + BP_ENV + 5 + 7, BpErr.Count, 126);
    tb_bad(n - 1, BpErr.Tx, 129);
    tb_bad(BP_HDR + BP_ENV + 5 + 8, BpErr.Tx, 132);
    // bytes after the end
    tb_bad(n + 1, BpErr.Trail, 135);
    // extra data longer than BP_XMAX
    store64(b + BP_HDR + 124, BP_XMAX + 1);
    tb_bad(n, BpErr.Extra, 138);
    store64(b + BP_HDR + 124, 5);
    // a count over BP_TXS, a count of more than the part holds
    let co = BP_HDR + BP_ENV + 5;
    store64(b + co, BP_TXS + 1);
    tb_bad(n, BpErr.Count, 141);
    store64(b + co, 3);
    tb_bad(n, BpErr.Tx, 144);
    store64(b + co, 1);
    tb_bad(n, BpErr.Trail, 147);
    store64(b + co, 2);
    // a transaction of length 0, one longer than the part
    let lo = load64(b + co + 8);
    store64(b + co + 8, 0);
    tb_bad(n, BpErr.Tx, 150);
    store64(b + co + 8, 100000);
    tb_bad(n, BpErr.Tx, 153);
    store64(b + co + 8, lo);
    tb_check(tb_dec(n) == BpErr.None, 156);
    // a final part without its trailer, or a short one
    let f = tb_mk(7, 42, 1, BP_F_FINAL, 2, 3, 5);
    if f < 100 || f > 400 {
        tb_check(0, 156);
        return 0;
    }
    tb_check(tb_dec(f) == BpErr.None, 157);
    tb_bad(f - BP_FIN, BpErr.Fin, 158);
    tb_bad(f - 1, BpErr.Fin, 161);
    // an abort part with a byte more
    let a = bp_put_abort(b, TB_CAP, 7, 42, 1);
    tb_bad(a + 1, BpErr.Abort, 164);
    return 0;
}

// The count cap: a part of BP_TXS transactions (the sender's batch) decodes;
// one more is refused by the encoder and, with its record there, by bp_dec.
fn tb_count_cap() -> u64 {
    let b = bufaddr(tb_b);
    bps_st = 0;
    let n = tb_mk(7, 42, 1, 0, 0, BP_TXS, 0);
    tb_check(n > BP_HDR && n <= TB_CAP - 9, 170);
    if n <= BP_HDR || n > TB_CAP - 9 {
        return 0;
    }
    let e = tb_dec(n);
    tb_check(e == BpErr.None && bpd_k == BP_TXS && tb_txs_are(0) == 1, 171);
    tb_check(tb_mk(7, 42, 1, 0, 0, BP_TXS + 1, 0) == 0, 172);
    // the same part with one record more and its count one more
    n = tb_mk(7, 42, 1, 0, 0, BP_TXS, 0);
    if n <= BP_HDR || n > TB_CAP - 9 {
        tb_check(0, 173);
        return 0;
    }
    store64(mem_sl(b, TB_CAP, n, 8), 1);
    store8(mem_sl(b, TB_CAP, n + 8, 1), 0x42);
    store64(b + BP_HDR, BP_TXS + 1);
    tb_bad(n + 9, BpErr.Count, 174);
    // with the count BP_TXS the record is a trailing byte run
    store64(b + BP_HDR, BP_TXS);
    tb_bad(n + 9, BpErr.Trail, 177);
    return 0;
}

fn tb_sequence() -> u64 {
    let n = 0;
    // a gap: part 0, then part 2
    tb_open(42);
    n = tb_mk(7, 42, 2, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order && bps_st == 0, 200);
    // a duplicate: part 1 twice
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_TXS, 201);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order, 202);
    // part 0 twice
    tb_open(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order && bps_st == 0, 203);
    // without part 0: dropped, nothing open
    bps_st = 0;
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_DROP && bps_why == BpWhy.Order && bps_st == 0, 204);
    // a later view's part 1 while view 42 is open
    tb_open(42);
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order, 205);
    // from another peer, of another epoch
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 2, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order, 206);
    tb_open(42);
    n = tb_mk(8, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Order, 207);
    // from a peer that does not lead the view: part 0, a later part
    bps_st = 0;
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_rx(n, 1, 0, 1000) == BP_A_DROP && bps_why == BpWhy.Leader && bps_st == 0, 208);
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 0, 1100) == BP_A_ABORT && bps_why == BpWhy.Leader, 209);
    // a final count that differs: 2 + 1 streamed, 4 said; part 0 final too
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 4);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Count, 210);
    bps_st = 0;
    n = tb_mk(7, 42, 0, BP_F_FINAL, 0, 2, 3);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_DROP && bps_why == BpWhy.Count && bps_st == 0, 211);
    // the leader's abort part ends it; another peer's does not
    tb_open(42);
    n = bp_put_abort(bufaddr(tb_b), TB_CAP, 7, 42, 1);
    tb_check(tb_rx(n, 2, 1, 1100) == BP_A_DROP && bps_st == 1, 212);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Peer && bps_st == 0, 213);
    // a newer view's part 0 aborts the open stream and opens its own
    tb_open(42);
    n = tb_mk(7, 44, 0, 0, 0, 3, 0);
    tb_check(tb_rx(n, 2, 1, 1100) == (BP_A_ABORT | BP_A_BEGIN | BP_A_TXS) && bps_why == BpWhy.Newer, 214);
    tb_check(bps_st == 1 && bps_view == 44 && bps_from == 2 && bps_n == 3, 215);
    // ... and an older view's part is stale: dropped, the stream stays
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1200) == BP_A_STALE && bps_st == 1 && bps_view == 44, 216);
    n = tb_mk(7, 43, 0, 0, 0, 1, 0);
    tb_check(tb_rx(n, 3, 1, 1200) == BP_A_STALE && bps_st == 1 && bps_view == 44, 217);
    // a timeout: no part for BP_TMO_MS
    tb_open(42);
    tb_check(bp_tick(1000 + BP_TMO_MS) == 0 && bps_st == 1, 218);
    tb_check(bp_tick(1001 + BP_TMO_MS) == 1 && bps_st == 0 && bps_why == BpWhy.Timeout, 219);
    tb_check(bp_tick(5000) == 0, 220);
    // a part after the final one, from its leader: the ended stream goes
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 3);
    tb_check(tb_rx(n, 1, 1, 1100) == (BP_A_TXS | BP_A_END) && bps_st == 2, 221);
    n = tb_mk(7, 42, 2, 0, 3, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1200) == BP_A_ABORT && bps_why == BpWhy.Order && bps_st == 0, 222);
    // an ended stream stays when another peer sends garbage
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 3);
    tb_rx(n, 1, 1, 1100);
    tb_check(tb_rx(BP_HDR - 1, 2, 1, 1200) == BP_A_DROP && bps_st == 2, 223);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 2, 0, 1200) == BP_A_DROP && bps_st == 2, 224);
    return 0;
}

// ---- two slots: the node's view and the next ----

// A fresh receiver: both slots empty, the node in view (epoch 7) since 1000.
fn tb_fresh(view: u64) -> u64 {
    bpx_st[0] = 0;
    bpx_st[1] = 0;
    bp_ce = 0;
    bp_cv = 0;
    bp_cur(7, view, 0, 1000);
    return 0;
}

// bp_rx over tb_b's first n bytes as peer from's part (lok) at now.
fn tb_px(n: u64, from: u64, lok: u64, now: u64) -> u64 {
    let b = mem_sl(bufaddr(tb_b), TB_CAP, 0, n);
    let e = bp_dec(b, n);
    return bp_rx(b, n, e, from, lok, now);
}

// Each slot's open stream of a view the node has entered timed at now: the
// slots that timed out (bit s).
fn tb_tick(now: u64) -> u64 {
    let r = 0;
    let s = 0;
    while s < BP_NS fuel BP_NS {
        if bp_due(s) == 1 {
            if bp_tick(now) == 1 {
                r = r | (1 << s);
            }
            bp_store(s);
        }
        s = s + 1;
    }
    return r;
}

fn tb_slots() -> u64 {
    let n = 0;
    let bt = BP_A_BEGIN | BP_A_TXS;
    let te = BP_A_TXS | BP_A_END;
    // v's stream ended, then v + 1's part 0 (its leader streams the build
    // while v is notarized; its leader not known yet): both kept
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 1, 1, 1000) == bt && bps_s == 0 && bpx_ent[0] == 1 && bpx_nx[0] == 0 && bpx_pv[0] == 0, 300);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 3);
    tb_check(tb_px(n, 1, 1, 1100) == te && bps_s == 0 && bpx_st[0] == 2, 301);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 2, 2, 1200) == bt && bps_s == 1, 302);
    tb_check(bpx_st[0] == 2 && bpx_view[0] == 42 && bpx_st[1] == 1 && bpx_view[1] == 43 && bpx_from[1] == 2, 303);
    tb_check(bpx_nx[1] == 1 && bpx_ent[1] == 0 && bpx_pv[1] == 1, 304);
    tb_check(mem_eq(mem_sl(bufaddr(bpx_dig), 64, 0, 32), bufaddr(tb_d), 32) == 1, 305);
    // v's block: a hit on v's stream, v + 1's still open
    tb_check(bp_blk(7, 42) == 0 && bps_h == 0 && bpx_st[1] == 1, 306);
    bp_drop(bps_h);
    // v + 1's next part with its leader known (lok 1) confirms it; the
    // node enters v + 1 (v finalized): its clock starts then
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_px(n, 2, 1, 1300) == BP_A_TXS && bps_s == 1 && bpx_pv[1] == 0 && bpx_next[1] == 2 && bpx_n[1] == 3, 307);
    tb_check(bp_cur(7, 43, 42, 1400) == 0 && bpx_st[0] == 0 && bpx_ent[1] == 1 && bpx_t[1] == 1400, 308);
    // ... and its block, the other slot empty: a hit
    n = tb_mk(7, 43, 2, BP_F_FINAL, 3, 0, 3);
    tb_check(tb_px(n, 2, 1, 1500) == te && bps_s == 1, 309);
    tb_check(bp_blk(7, 43) == 0 && bps_h == 1, 310);
    bp_drop(bps_h);

    // interleaved: v's and v + 1's parts in turns, each to its own stream
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 1, 1, 1000) == bt && bps_s == 0, 311);
    n = tb_mk(7, 43, 0, 0, 0, 1, 0);
    tb_check(tb_px(n, 2, 2, 1010) == bt && bps_s == 1, 312);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_px(n, 1, 1, 1020) == BP_A_TXS && bps_s == 0, 313);
    n = tb_mk(7, 43, 1, 0, 1, 2, 0);
    tb_check(tb_px(n, 2, 2, 1030) == BP_A_TXS && bps_s == 1, 314);
    n = tb_mk(7, 43, 2, BP_F_FINAL, 3, 1, 4);
    tb_check(tb_px(n, 2, 2, 1040) == te && bps_s == 1 && bpx_st[1] == 2 && bpx_st[0] == 1, 315);
    n = tb_mk(7, 42, 2, BP_F_FINAL, 3, 1, 4);
    tb_check(tb_px(n, 1, 1, 1050) == te && bps_s == 0 && bpx_st[0] == 2, 316);
    tb_check(bpx_n[0] == 4 && bpx_n[1] == 4 && bpx_next[0] == 3 && bpx_next[1] == 3, 317);
    // another peer's part of v + 1: dropped, both ended streams stay
    n = tb_mk(7, 43, 3, 0, 4, 1, 0);
    tb_check(tb_px(n, 1, 1, 1060) == BP_A_DROP && bpx_st[0] == 2 && bpx_st[1] == 2, 318);
    // a second part 0 for v + 1: its stream goes (BpWhy.Order), v's stays
    n = tb_mk(7, 43, 0, 0, 0, 1, 0);
    tb_check(tb_px(n, 2, 1, 1070) == BP_A_ABORT && bps_why == BpWhy.Order && bps_s == 1 && bpx_st[1] == 0 && bpx_st[0] == 2, 319);

    // v + 1's stream pauses 2 s before the node enters v + 1 (a
    // notarization): not timed out, however long
    tb_fresh(42);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 2, 2, 1000) == bt && bps_s == 0 && bpx_ent[0] == 0, 320);
    tb_check(bp_cur(7, 42, 41, 3000) == 0 && tb_tick(3000) == 0 && bpx_st[0] == 1, 321);
    tb_check(tb_tick(1000000) == 0 && bpx_st[0] == 1, 322);
    // the node enters v + 1 at 3000: a stall of BP_TMO_MS from then times it out
    tb_check(bp_cur(7, 43, 42, 3000) == 0 && bpx_ent[0] == 1 && bpx_t[0] == 3000, 323);
    tb_check(tb_tick(3000 + BP_TMO_MS) == 0 && bpx_st[0] == 1, 324);
    tb_check(tb_tick(3001 + BP_TMO_MS) == 1 && bpx_st[0] == 0 && bps_why == BpWhy.Timeout && bps_s == 0, 325);
    // a stream of the node's view: from its last part when later than the view's start
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 1, 1, 1500) == bt && bps_s == 0 && bpx_t[0] == 1500, 326);
    tb_check(tb_tick(1500 + BP_TMO_MS) == 0 && tb_tick(1501 + BP_TMO_MS) == 1, 327);

    // ended streams: no timeout; v's goes once v is finalized, v + 1's
    // BP_KEEP_MS after the node entered v + 1
    tb_fresh(42);
    n = tb_mk(7, 42, 0, BP_F_FINAL, 0, 2, 2);
    tb_check(tb_px(n, 1, 1, 1000) == (bt | BP_A_END) && bps_s == 0, 330);
    n = tb_mk(7, 43, 0, BP_F_FINAL, 0, 1, 1);
    tb_check(tb_px(n, 2, 1, 1000) == (bt | BP_A_END) && bps_s == 1, 331);
    tb_check(tb_tick(5000) == 0 && bpx_st[0] == 2 && bpx_st[1] == 2, 332);
    tb_check(bp_cur(7, 43, 42, 1100) == 1 && bpx_st[0] == 0 && bpx_st[1] == 2, 333);
    tb_check(bp_cur(7, 43, 42, 1100 + BP_KEEP_MS) == 0 && bpx_st[1] == 2, 334);
    tb_check(bp_cur(7, 43, 42, 1101 + BP_KEEP_MS) == 2 && bpx_st[1] == 0, 335);
    // an ended stream whose block never came: the next view's block drops it
    n = tb_mk(7, 43, 0, BP_F_FINAL, 0, 1, 1);
    tb_check(tb_px(n, 2, 1, 1000) == (bt | BP_A_END) && bps_s == 0, 336);
    n = tb_mk(7, 44, 0, 0, 0, 1, 0);
    tb_check(tb_px(n, 3, 1, 1000) == bt && bps_s == 1, 337);
    tb_check(bp_blk(7, 44) == 6 && bps_h == BP_NS && bpx_st[0] == 0 && bpx_st[1] == 0, 338);

    // part 0 of v + 2, of an older view, of another epoch: dropped
    // (BpWhy.View), the streams stay
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 44, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 3, 1, 1000) == BP_A_DROP && bps_why == BpWhy.View && bps_s == BP_NS && bpx_st[0] == 1 && bpx_st[1] == 0, 340);
    n = tb_mk(7, 41, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 3, 1, 1000) == BP_A_DROP && bps_why == BpWhy.View && bpx_st[0] == 1 && bpx_st[1] == 0, 341);
    n = tb_mk(8, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 3, 1, 1000) == BP_A_DROP && bps_why == BpWhy.View && bpx_st[0] == 1 && bpx_st[1] == 0, 342);
    // a later part of a view no slot holds: dropped; of an older one: stale
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_px(n, 3, 1, 1000) == BP_A_DROP && bps_why == BpWhy.Order && bpx_st[0] == 1, 343);
    n = tb_mk(7, 41, 1, 0, 2, 1, 0);
    tb_check(tb_px(n, 3, 1, 1000) == BP_A_STALE && bpx_st[0] == 1, 344);
    // a non-leader's part 0 of v + 1 opens nothing
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 3, 0, 1000) == BP_A_DROP && bps_why == BpWhy.Leader && bpx_st[0] == 1 && bpx_st[1] == 0, 345);

    // the leader of v + 1 known and not its stream's peer: v + 1's stream
    // aborted (a part with lok 0, or the glue's bp_conf), v's stays
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 2, 2, 1000) == bt && bps_s == 1 && bpx_pv[1] == 1, 350);
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_px(n, 2, 0, 1100) == BP_A_ABORT && bps_why == BpWhy.Leader && bps_s == 1 && bpx_st[1] == 0 && bpx_st[0] == 1, 351);
    n = tb_mk(7, 43, 0, BP_F_FINAL, 0, 2, 2);
    tb_check(tb_px(n, 2, 2, 1200) == (bt | BP_A_END) && bps_s == 1 && bpx_pv[1] == 1, 352);
    tb_check(bp_conf(1, 0) == BP_A_ABORT && bps_why == BpWhy.Leader && bps_s == 1 && bpx_st[1] == 0 && bpx_st[0] == 1, 353);
    // ... and when it is the peer: confirmed, judged no more
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_check(tb_px(n, 2, 2, 1300) == bt && bps_s == 1 && bpx_pv[1] == 1, 354);
    tb_check(bp_conf(1, 1) == 0 && bpx_pv[1] == 0 && bpx_st[1] == 1, 355);
    tb_check(bp_conf(1, 0) == 0 && bpx_st[1] == 1 && bp_conf(0, 0) == 0 && bpx_st[0] == 1, 356);

    // the node in v + 1: v's slot taken by v + 2's part 0 (v's ended
    // stream quietly, an open one aborted: BpWhy.Newer), v + 1's stays
    tb_fresh(42);
    n = tb_mk(7, 42, 0, BP_F_FINAL, 0, 2, 2);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_px(n, 2, 1, 1000);
    tb_check(bp_cur(7, 43, 41, 1100) == 0 && bpx_st[0] == 2 && bpx_st[1] == 1, 360);
    n = tb_mk(7, 44, 0, 0, 0, 1, 0);
    tb_check(tb_px(n, 3, 1, 1200) == bt && bps_s == 0 && bpx_view[0] == 44 && bpx_nx[0] == 1 && bpx_st[1] == 1, 361);
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_px(n, 2, 1, 1000);
    bp_cur(7, 43, 41, 1100);
    // a final part 0 whose count differs takes no slot
    n = tb_mk(7, 44, 0, BP_F_FINAL, 0, 2, 3);
    tb_check(tb_px(n, 3, 1, 1200) == BP_A_DROP && bps_why == BpWhy.Count && bpx_st[0] == 1 && bpx_view[0] == 42, 362);
    n = tb_mk(7, 44, 0, 0, 0, 1, 0);
    tb_check(tb_px(n, 3, 1, 1200) == (BP_A_ABORT | bt) && bps_why == BpWhy.Newer && bps_s == 0 && bpx_view[0] == 44 && bpx_st[1] == 1, 363);

    // malformed: a part of v + 1 (its header read) aborts v + 1's stream;
    // one too short for a header, the sender's open stream
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_px(n, 2, 1, 1000);
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_px(n + 1, 2, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Malformed && bps_s == 1 && bpx_st[1] == 0 && bpx_st[0] == 1, 370);
    tb_check(tb_px(BP_HDR - 1, 3, 1, 1100) == BP_A_DROP && bpx_st[0] == 1, 371);
    tb_check(tb_px(BP_HDR - 1, 1, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Malformed && bps_s == 0 && bpx_st[0] == 0, 372);
    // the leader's abort part ends its stream only
    tb_fresh(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_px(n, 1, 1, 1000);
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_px(n, 2, 1, 1000);
    n = bp_put_abort(bufaddr(tb_b), TB_CAP, 7, 43, 1);
    tb_check(tb_px(n, 2, 1, 1100) == BP_A_ABORT && bps_why == BpWhy.Peer && bps_s == 1 && bpx_st[1] == 0 && bpx_st[0] == 1, 373);
    // a block of v + 1 aborts v's open stream and v + 1's
    n = tb_mk(7, 43, 0, 0, 0, 2, 0);
    tb_px(n, 2, 1, 1000);
    tb_check(bp_blk(7, 43) == 3 && bps_h == BP_NS && bpx_st[0] == 0 && bpx_st[1] == 0, 374);
    return 0;
}

// ---- version 2 -----------------------------------------------------------

var tb_pre: [u8; 64];
var tb_post: [u8; 8] = "post";
var tb_ld: [u8; 32];

// A version 2 part into tb_b: k entries from j0 on, entry j full when
// (j0 + j) % 3 == 0, else the id 1000 + j0 + j; flags, total. Its length.
fn tb_mk2(view: u64, idx: u64, flags: u64, j0: u64, k: u64, total: u64) -> u64 {
    bp2_reset();
    let xn = 0;
    if idx == 0 {
        xn = 5;
    }
    let j = 0;
    while j < k fuel 4096 {
        let q = j0 + j;
        if q % 3 == 0 {
            let m = tb_len(q);
            if bp2_add_full(mem_sl(bufaddr(tb_t), 4096, tb_off(q), m), m) == 0 {
                return 0;
            }
        } else if bp2_add_id(1000 + q) == 0 {
            return 0;
        }
        j = j + 1;
    }
    if flags == BP_F_FINAL {
        bp2_skel(bufaddr(tb_pre), 64, bufaddr(tb_post), 4, bufaddr(tb_ld));
    }
    return bp2_put(bufaddr(tb_b), TB_CAP, flags, 7, view, idx, bufaddr(tb_env), bufaddr(tb_x), xn, bufaddr(tb_d), total);
}

fn tb_dec2(n: u64) -> BpErr {
    return bp2_dec(mem_sl(bufaddr(tb_b), TB_CAP, 0, n), n);
}

// The entries bp2_dec read are j0.. (ids and full entries, in order).
fn tb_ents_are(j0: u64, k: u64) -> u64 {
    let b = bufaddr(tb_b);
    bp2_it0();
    let j = 0;
    while j < k fuel 4096 {
        let q = j0 + j;
        let w = bp2_next(b, TB_CAP);
        if q % 3 == 0 {
            let m = bpw_m;
            let t = bpw_t;
            if w != 2 || m != tb_len(q) || m > 64 || t > TB_CAP - 64 {
                return 0;
            }
            if mem_eq(mem_sl(b, TB_CAP, t, m), mem_sl(bufaddr(tb_t), 4096, tb_off(q), m), m) == 0 {
                return 0;
            }
        } else if w != 1 || bpw_id != 1000 + q {
            return 0;
        }
        j = j + 1;
    }
    return bp2_next(b, TB_CAP) == 0;
}

fn tb_v2() -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        store8(bufaddr(tb_pre) + i, i + 1);
        i = i + 1;
    }
    i = 0;
    while i < 32 fuel 32 {
        store8(bufaddr(tb_ld) + i, 90 + i);
        i = i + 1;
    }
    let b = bufaddr(tb_b);
    bps_st = 0;
    // part 0: env, extra, 5 entries (2 full)
    let n = tb_mk2(60, 0, 0, 0, 5, 0);
    tb_check(n == BP_HDR + BP_ENV + 5 + 9 + 1 + 8 * 3 + (16 + tb_len(0) + tb_len(3)), 400);
    let e = tb_dec2(n);
    tb_check(e == BpErr.None && bpd_ver == BP_VER2 && bpd_k == 5 && bpd_nf == 2 && bpd_xn == 5 && bpd_env == BP_HDR, 401);
    tb_check(tb_ents_are(0, 5) == 1, 402);
    tb_check(mem_eq(mem_sl(b, TB_CAP, BP_HDR, 124), bufaddr(tb_env), 124) == 1, 403);
    // version 1's decoder refuses it, and the sequencer takes it as version 1's
    tb_check(tb_dec(n) == BpErr.Tag, 404);
    e = tb_dec2(n);
    tb_check(tb_sq(n, e, 1, 1, 1000) == (BP_A_BEGIN | BP_A_TXS) && bps_n == 5, 405);
    // part 1: 9 entries
    n = tb_mk2(60, 1, 0, 5, 9, 0);
    e = tb_dec2(n);
    tb_check(e == BpErr.None && bpd_k == 9 && bpd_nf == 3 && bpd_env == 0, 406);
    tb_check(tb_ents_are(5, 9) == 1, 407);
    tb_check(tb_sq(n, e, 1, 1, 1100) == BP_A_TXS, 408);
    // the final part: 2 entries, the block's bytes, list digest, digest, 16
    n = tb_mk2(60, 2, BP_F_FINAL, 14, 2, 16);
    e = tb_dec2(n);
    tb_check(e == BpErr.None && bpd_k == 2 && bpd_total == 16 && bpd_pren == 64 && bpd_postn == 4, 409);
    tb_check(tb_ents_are(14, 2) == 1, 410);
    tb_check(mem_eq(mem_sl(b, TB_CAP, bpd_pre, 64), bufaddr(tb_pre), 64) == 1 && mem_eq(mem_sl(b, TB_CAP, bpd_post, 4), bufaddr(tb_post), 4) == 1, 411);
    tb_check(mem_eq(mem_sl(b, TB_CAP, bpd_ldig, 32), bufaddr(tb_ld), 32) == 1 && mem_eq(mem_sl(b, TB_CAP, bpd_dig, 32), bufaddr(tb_d), 32) == 1, 412);
    let a = tb_sq(n, e, 1, 1, 1200);
    tb_check(a == (BP_A_TXS | BP_A_END) && bps_st == 2 && bps_n == 16, 413);
    if a != (BP_A_TXS | BP_A_END) {
        put_num(a);
        put(32);
        put_num(bps_why);
        put(32);
        put_num(bps_n);
        put(10);
    }
    // an empty block: part 0 final, no entry
    n = tb_mk2(61, 0, BP_F_FINAL, 0, 0, 0);
    e = tb_dec2(n);
    tb_check(e == BpErr.None && bpd_k == 0 && bpd_nf == 0 && bpd_total == 0 && n == BP_HDR + BP_ENV + 5 + 9 + 16 + 68 + 72, 414);
    // a HELLO; a version 1 part refused by bp2_dec
    n = bp2_hello(b, TB_CAP);
    tb_check(n == BP2_HELLO && tb_dec2(n) == BpErr.None && bpd_flags == BP_F_HELLO, 415);
    tb_check(tb_dec2(n - 1) == BpErr.Abort && tb_dec(n) == BpErr.Tag, 416);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_dec2(n) == BpErr.Tag, 417);
    // malformed: a bit past k, another id kind, a short id list, a short
    // final trailer, bytes after the end, both flags
    n = tb_mk2(62, 1, 0, 0, 4, 0);
    tb_check(tb_dec2(n) == BpErr.None, 418);
    let bm = BP_HDR + 9;
    store8(b + bm, load8(b + bm) | 128);
    tb_check(tb_dec2(n) == BpErr.Count, 419);
    store8(b + bm, load8(b + bm) & 127);
    store8(b + BP_HDR + 8, 1);
    tb_check(tb_dec2(n) == BpErr.Count, 420);
    store8(b + BP_HDR + 8, 0);
    tb_check(n > 40 && n < 1000, 427);
    if n > 40 && n < 1000 {
        tb_check(tb_dec2(n + 1) == BpErr.Trail && tb_dec2(n - 1) == BpErr.Tx, 421);
    }
    n = tb_mk2(62, 1, BP_F_FINAL, 1, 2, 9);
    tb_check(n > 100 && n < 1000, 428);
    if n > 100 && n < 1000 {
        tb_check(tb_dec2(n) == BpErr.None && tb_dec2(n - 1) == BpErr.Fin, 422);
    }
    store8(b + 2, 3);
    tb_check(tb_dec2(n) == BpErr.Flags, 423);
    // the encoder's caps: BP_TXS entries, then no more
    bp2_reset();
    i = 0;
    let ok = 1;
    while i < BP_TXS fuel BP_TXS {
        if bp2_add_id(i + 1) == 0 {
            ok = 0;
        }
        i = i + 1;
    }
    tb_check(ok == 1 && bp2_add_id(9) == 0 && bp2_add_full(bufaddr(tb_t), 4) == 0, 424);
    n = bp2_put(b, TB_CAP, 0, 7, 63, 1, bufaddr(tb_env), bufaddr(tb_x), 0, bufaddr(tb_d), 0);
    tb_check(n == BP_HDR + 9 + 256 + 8 * BP_TXS && tb_dec2(n) == BpErr.None && bpd_k == BP_TXS && bpd_nf == 0, 425);
    tb_check(bp2_put(b, 1000, 0, 7, 63, 1, bufaddr(tb_env), bufaddr(tb_x), 0, bufaddr(tb_d), 0) == 0, 426);
    tb_fetch();
    return 0;
}

// REQ and RSP: encoded and read back, and every malformed one refused.
fn tb_fetch() -> u64 {
    let b = bufaddr(tb_b);
    // a REQ for part 3 of view 64: positions 1, 5, 2047
    let o = bp2_fput(b, TB_CAP, BP_F_REQ, 7, 64, 3);
    o = bp2_req_add(b, TB_CAP, o, 1);
    o = bp2_req_add(b, TB_CAP, o, 5);
    o = bp2_req_add(b, TB_CAP, o, 2047);
    tb_check(o == BP_HDR + 14 && bp2_req_add(b, TB_CAP, o, BP_TXS) == 0, 430);
    if o != BP_HDR + 14 {
        return 0;
    }
    let n = BP_HDR + 14;
    let e = tb_dec2(n);
    tb_check(e == BpErr.None && bpd_flags == BP_F_REQ && bpd_epoch == 7 && bpd_view == 64 && bpd_idx == 3 && bpd_k == 3, 431);
    let p = mem_sl(b, TB_CAP, 0, n);
    tb_check(bp2_req_at(p, n, 0) == 1 && bp2_req_at(p, n, 1) == 5 && bp2_req_at(p, n, 2) == 2047 && bp2_req_at(p, n, 3) == 65536, 432);
    // malformed: a trailing byte, a short one, positions not ascending, a zero count, too many
    tb_check(tb_dec2(n + 1) == BpErr.Trail && tb_dec2(n - 1) == BpErr.Trail && tb_dec2(BP_HDR + 4) == BpErr.Count, 433);
    store8(b + BP_HDR + 10, 1);
    tb_check(tb_dec2(n) == BpErr.Tx, 434);
    store8(b + BP_HDR + 10, 5);
    store64(b + BP_HDR, 0);
    tb_check(tb_dec2(n) == BpErr.Count, 435);
    store64(b + BP_HDR, BP_TXS + 1);
    tb_check(tb_dec2(n) == BpErr.Count, 436);
    // an RSP: position 1 with 7 bytes, position 9 not held
    o = bp2_fput(b, TB_CAP, BP_F_RSP, 7, 64, 3);
    o = bp2_rsp_add(b, TB_CAP, o, 1, bufaddr(tb_t), 7);
    o = bp2_rsp_add(b, TB_CAP, o, 9, bufaddr(tb_t), 0);
    tb_check(o == BP_HDR + 35, 437);
    if o != BP_HDR + 35 {
        return 0;
    }
    let m = BP_HDR + 35;
    e = tb_dec2(m);
    tb_check(e == BpErr.None && bpd_flags == BP_F_RSP && bpd_k == 2 && bpd_idx == 3, 438);
    let q = mem_sl(b, TB_CAP, 0, m);
    bp2_rit0();
    let w1 = bp2_rnext(q, m);
    let q1 = bpw_q;
    let m1 = bpw_m;
    let t1 = bpw_t;
    tb_check(w1 == 1 && q1 == 1 && m1 == 7 && t1 == BP_HDR + 18, 439);
    tb_check(mem_eq(mem_sl(b, TB_CAP, BP_HDR + 18, 7), bufaddr(tb_t), 7) == 1, 440);
    let w2 = bp2_rnext(q, m);
    tb_check(w2 == 1 && bpw_q == 9 && bpw_m == 0 && bp2_rnext(q, m) == 0, 441);
    // malformed: a length past the end, a trailing byte, positions not ascending, a cap too small
    tb_check(tb_dec2(m + 1) == BpErr.Trail && tb_dec2(m - 1) == BpErr.Tx, 442);
    store8(b + BP_HDR + 25, 1);
    tb_check(tb_dec2(m) == BpErr.Tx, 443);
    store8(b + BP_HDR + 25, 9);
    tb_check(tb_dec2(m) == BpErr.None, 444);
    tb_check(bp2_rsp_add(b, BP_HDR + 20, BP_HDR + 8, 1, bufaddr(tb_t), 7) == 0 && bp2_fput(b, 20, BP_F_RSP, 7, 64, 3) == 0, 445);
    // a version 1 receiver refuses both
    tb_check(tb_dec(m) == BpErr.Tag, 446);
    return 0;
}


// TL_BP_SK's final part: the block's header and trailer bytes after the
// digest and count (flags BP_F_FINAL | BP_F_SK), each length checked.
fn tb_skel() -> u64 {
    let b = bufaddr(tb_b);
    let n = tb_mk(7, 42, 2, BP_F_FINAL, 5, 1, 6);
    let t = bufaddr(tb_t);
    let n2 = bp_put_skel(b, TB_CAP, n, mem_sl(t, 4096, 0, 10), 10, mem_sl(t, 4096, 100, 3), 3);
    tb_check(n2 == n + 16 + 13 && load8(b + 2) == BP_F_FINAL + BP_F_SK, 901);
    let e = tb_dec(n2);
    tb_check(e == BpErr.None && bpd_sk == BpSk.Yes && bpd_flags == BP_F_FINAL && bpd_total == 6 && bpd_k == 1, 902);
    tb_check(bpd_pren == 10 && bpd_postn == 3 && bpd_pre == n + 8 && bpd_post == n + 26, 903);
    tb_check(mem_eq(mem_sl(b, TB_CAP, bpd_pre, 10), mem_sl(t, 4096, 0, 10), 10) == 1 && mem_eq(mem_sl(b, TB_CAP, bpd_post, 3), mem_sl(t, 4096, 100, 3), 3) == 1, 904);
    tb_check(mem_eq(mem_sl(b, TB_CAP, bpd_dig, 32), bufaddr(tb_d), 32) == 1, 905);
    // cut short, one byte past the end, or no bytes after the count
    tb_check(tb_dec(wsub(n2, 1)) == BpErr.Fin, 906);
    tb_check(tb_dec(wadd(n2, 1)) == BpErr.Trail, 907);
    tb_check(tb_dec(n) == BpErr.Fin, 908);
    // a plain final part decodes without them; a part that is not final takes none
    let n3 = tb_mk(7, 42, 2, BP_F_FINAL, 5, 1, 6);
    tb_check(tb_dec(n3) == BpErr.None && bpd_sk == BpSk.No && bpd_pren == 0, 909);
    let n4 = tb_mk(7, 42, 1, 0, 2, 3, 0);
    tb_check(bp_put_skel(b, TB_CAP, n4, t, 10, t, 3) == 0, 910);
    // past the buffer
    let n5 = tb_mk(7, 42, 2, BP_F_FINAL, 5, 1, 6);
    tb_check(n5 > 0 && bp_put_skel(b, TB_CAP, TB_CAP - 20, t, 10, t, 3) == 0, 911);
    return 0;
}

fn main() -> u64 {
    tb_roundtrip();
    tb_malformed();
    tb_count_cap();
    tb_sequence();
    tb_slots();
    tb_v2();
    tb_skel();
    tb_puts(bufaddr(tb_lab));
    put(' ');
    put_num(tb_pass);
    put('/');
    put_num(tb_pass + tb_fail);
    put('\n');
    flush();
    if tb_fail != 0 {
        return 1;
    }
    return 0;
}
