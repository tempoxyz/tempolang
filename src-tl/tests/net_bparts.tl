// net/bparts.tl checks (no arguments): block parts encoded and decoded
// back (a three-part stream with extra data, an empty block in one final
// part 0), every malformed part bp_dec refuses with its error and the open
// stream it aborts, and the receiver's sequencing: a gap, a duplicate, a
// part out of order or without part 0, from another peer or another epoch,
// from a peer that does not lead the view, a final count that differs, the
// leader's abort part, a newer view's part 0, a stale part, a timeout and a
// part after the final one.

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
fn tb_dec(n: u64) -> u64 {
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
    tb_check(e == 0, 2);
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
    tb_check(e == 0 && bpd_idx == 1 && bpd_k == 3 && bpd_env == 0 && bpd_tx == BP_HDR + 8, 10);
    tb_check(tb_txs_are(2) == 1, 11);
    tb_check(tb_sq(n, e, 1, 1, 1100) == BP_A_TXS, 12);
    // part 2, final: 1 tx, the digest, 6 in all
    n = tb_mk(7, 42, 2, BP_F_FINAL, 5, 1, 6);
    e = tb_dec(n);
    tb_check(e == 0 && bpd_flags == BP_F_FINAL && bpd_total == 6 && bpd_k == 1, 13);
    tb_check(tb_txs_are(5) == 1 && mem_eq(mem_sl(b, TB_CAP, bpd_dig, 32), bufaddr(tb_d), 32) == 1, 14);
    tb_check(tb_sq(n, e, 1, 1, 1200) == (BP_A_TXS | BP_A_END), 15);
    tb_check(bps_st == 2 && bps_n == 6 && mem_eq(bufaddr(bps_dig), bufaddr(tb_d), 32) == 1, 16);
    // an ended stream does not time out
    tb_check(bp_tick(100000) == 0 && bps_st == 2, 17);
    // an empty block: part 0 final with no transaction
    bps_st = 0;
    n = tb_mk(8, 50, 0, BP_F_FINAL, 0, 0, 0);
    e = tb_dec(n);
    tb_check(e == 0 && bpd_k == 0 && bpd_total == 0 && n == BP_HDR + BP_ENV + 5 + 8 + BP_FIN, 18);
    tb_check(tb_sq(n, e, 3, 1, 1000) == (BP_A_BEGIN | BP_A_TXS | BP_A_END) && bps_st == 2 && bps_from == 3, 19);
    // an abort part
    n = bp_put_abort(b, TB_CAP, 8, 51, 4);
    e = tb_dec(n);
    tb_check(n == BP_HDR && e == 0 && bpd_flags == BP_F_ABORT && bpd_view == 51 && bpd_idx == 4, 20);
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
// aborts an open stream (BP_R_MALFORMED); with none open it is dropped.
fn tb_bad(n: u64, want: u64, id: u64) -> u64 {
    let b = mem_sl(bufaddr(tb_b), TB_CAP, 0, n);
    let e = bp_dec(b, n);
    tb_check(e == want, id);
    bps_st = 1;
    bps_view = 42;
    bps_epoch = 7;
    bps_from = 1;
    bps_next = 1;
    tb_check(bp_seq(b, n, e, 1, 1, 1000) == BP_A_ABORT && bps_st == 0 && bps_why == BP_R_MALFORMED, id + 1);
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
    tb_bad(BP_HDR - 1, BP_E_SHORT, 100);
    tb_bad(0, BP_E_SHORT, 103);
    store8(b, 0xfa);
    tb_bad(n, BP_E_TAG, 106);
    store8(b, BP_TAG);
    store8(b + 1, 2);
    tb_bad(n, BP_E_TAG, 109);
    store8(b + 1, BP_VER);
    store8(b + 2, 3);
    tb_bad(n, BP_E_FLAGS, 112);
    store8(b + 2, 4);
    tb_bad(n, BP_E_FLAGS, 115);
    store8(b + 2, 0);
    tb_check(tb_dec(n) == 0, 118);
    // truncated: the env record, the extra data, the count, a transaction
    tb_bad(BP_HDR + BP_ENV - 1, BP_E_ENV, 120);
    tb_bad(BP_HDR + BP_ENV + 4, BP_E_EXTRA, 123);
    tb_bad(BP_HDR + BP_ENV + 5 + 7, BP_E_COUNT, 126);
    tb_bad(n - 1, BP_E_TX, 129);
    tb_bad(BP_HDR + BP_ENV + 5 + 8, BP_E_TX, 132);
    // bytes after the end
    tb_bad(n + 1, BP_E_TRAIL, 135);
    // extra data longer than BP_XMAX
    store64(b + BP_HDR + 124, BP_XMAX + 1);
    tb_bad(n, BP_E_EXTRA, 138);
    store64(b + BP_HDR + 124, 5);
    // a count over BP_TXS, a count of more than the part holds
    let co = BP_HDR + BP_ENV + 5;
    store64(b + co, BP_TXS + 1);
    tb_bad(n, BP_E_COUNT, 141);
    store64(b + co, 3);
    tb_bad(n, BP_E_TX, 144);
    store64(b + co, 1);
    tb_bad(n, BP_E_TRAIL, 147);
    store64(b + co, 2);
    // a transaction of length 0, one longer than the part
    let lo = load64(b + co + 8);
    store64(b + co + 8, 0);
    tb_bad(n, BP_E_TX, 150);
    store64(b + co + 8, 100000);
    tb_bad(n, BP_E_TX, 153);
    store64(b + co + 8, lo);
    tb_check(tb_dec(n) == 0, 156);
    // a final part without its trailer, or a short one
    let f = tb_mk(7, 42, 1, BP_F_FINAL, 2, 3, 5);
    if f < 100 || f > 400 {
        tb_check(0, 156);
        return 0;
    }
    tb_check(tb_dec(f) == 0, 157);
    tb_bad(f - BP_FIN, BP_E_FIN, 158);
    tb_bad(f - 1, BP_E_FIN, 161);
    // an abort part with a byte more
    let a = bp_put_abort(b, TB_CAP, 7, 42, 1);
    tb_bad(a + 1, BP_E_ABORT, 164);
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
    tb_check(e == 0 && bpd_k == BP_TXS && tb_txs_are(0) == 1, 171);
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
    tb_bad(n + 9, BP_E_COUNT, 174);
    // with the count BP_TXS the record is a trailing byte run
    store64(b + BP_HDR, BP_TXS);
    tb_bad(n + 9, BP_E_TRAIL, 177);
    return 0;
}

fn tb_sequence() -> u64 {
    let n = 0;
    // a gap: part 0, then part 2
    tb_open(42);
    n = tb_mk(7, 42, 2, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER && bps_st == 0, 200);
    // a duplicate: part 1 twice
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_TXS, 201);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER, 202);
    // part 0 twice
    tb_open(42);
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER && bps_st == 0, 203);
    // without part 0: dropped, nothing open
    bps_st = 0;
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_DROP && bps_why == BP_R_ORDER && bps_st == 0, 204);
    // a later view's part 1 while view 42 is open
    tb_open(42);
    n = tb_mk(7, 43, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER, 205);
    // from another peer, of another epoch
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 2, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER, 206);
    tb_open(42);
    n = tb_mk(8, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_ORDER, 207);
    // from a peer that does not lead the view: part 0, a later part
    bps_st = 0;
    n = tb_mk(7, 42, 0, 0, 0, 2, 0);
    tb_check(tb_rx(n, 1, 0, 1000) == BP_A_DROP && bps_why == BP_R_LEADER && bps_st == 0, 208);
    tb_open(42);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 0, 1100) == BP_A_ABORT && bps_why == BP_R_LEADER, 209);
    // a final count that differs: 2 + 1 streamed, 4 said; part 0 final too
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 4);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_COUNT, 210);
    bps_st = 0;
    n = tb_mk(7, 42, 0, BP_F_FINAL, 0, 2, 3);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_DROP && bps_why == BP_R_COUNT && bps_st == 0, 211);
    // the leader's abort part ends it; another peer's does not
    tb_open(42);
    n = bp_put_abort(bufaddr(tb_b), TB_CAP, 7, 42, 1);
    tb_check(tb_rx(n, 2, 1, 1100) == BP_A_DROP && bps_st == 1, 212);
    tb_check(tb_rx(n, 1, 1, 1100) == BP_A_ABORT && bps_why == BP_R_PEER && bps_st == 0, 213);
    // a newer view's part 0 aborts the open stream and opens its own
    tb_open(42);
    n = tb_mk(7, 44, 0, 0, 0, 3, 0);
    tb_check(tb_rx(n, 2, 1, 1100) == (BP_A_ABORT | BP_A_BEGIN | BP_A_TXS) && bps_why == BP_R_NEWER, 214);
    tb_check(bps_st == 1 && bps_view == 44 && bps_from == 2 && bps_n == 3, 215);
    // ... and an older view's part is stale: dropped, the stream stays
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1200) == BP_A_STALE && bps_st == 1 && bps_view == 44, 216);
    n = tb_mk(7, 43, 0, 0, 0, 1, 0);
    tb_check(tb_rx(n, 3, 1, 1200) == BP_A_STALE && bps_st == 1 && bps_view == 44, 217);
    // a timeout: no part for BP_TMO_MS
    tb_open(42);
    tb_check(bp_tick(1000 + BP_TMO_MS) == 0 && bps_st == 1, 218);
    tb_check(bp_tick(1001 + BP_TMO_MS) == 1 && bps_st == 0 && bps_why == BP_R_TIMEOUT, 219);
    tb_check(bp_tick(5000) == 0, 220);
    // a part after the final one, from its leader: the ended stream goes
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 3);
    tb_check(tb_rx(n, 1, 1, 1100) == (BP_A_TXS | BP_A_END) && bps_st == 2, 221);
    n = tb_mk(7, 42, 2, 0, 3, 1, 0);
    tb_check(tb_rx(n, 1, 1, 1200) == BP_A_ABORT && bps_why == BP_R_ORDER && bps_st == 0, 222);
    // an ended stream stays when another peer sends garbage
    tb_open(42);
    n = tb_mk(7, 42, 1, BP_F_FINAL, 2, 1, 3);
    tb_rx(n, 1, 1, 1100);
    tb_check(tb_rx(BP_HDR - 1, 2, 1, 1200) == BP_A_DROP && bps_st == 2, 223);
    n = tb_mk(7, 42, 1, 0, 2, 1, 0);
    tb_check(tb_rx(n, 2, 0, 1200) == BP_A_DROP && bps_st == 2, 224);
    return 0;
}

fn main() -> u64 {
    tb_roundtrip();
    tb_malformed();
    tb_count_cap();
    tb_sequence();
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
