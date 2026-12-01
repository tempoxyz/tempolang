// The RPC store's tx hash table (node/rpc_store.tl rs_tx_put,
// rs_tx_by_hash) for one block whose transactions' hashes collide within
// the probe run. rpc_after_block indexes each transaction (rs_tx_put)
// before it publishes the block's slot (rs_num), so while the block is
// filed its own cells look like a block the store does not hold: an insert
// must not take them, or the earlier transaction is lost (by hash it
// answers null while the block lists it). The block is filed in that
// order: the record in the ring (rs_alloc), every transaction put, then
// the slot published; each hash is then looked up. 16 transactions fill
// one probe run: 12 share a home cell and 4 start 8 cells later, inside
// the 12's run; 4 more land far from it. Prints the checks and failures.
var tt_failed: u64;
var tt_checks: u64;

fn tt_want(id: u64, got: u64, want: u64) -> u64 {
    tt_checks = tt_checks + 1;
    if got != want {
        tt_failed = tt_failed + 1;
        put_num(id); put(32); put_num(got); put(32); put_num(want); put(10);
    }
    return 0;
}

// Transaction x's hash at h: its first 8 bytes (little-endian, as rs_key
// reads them) put its home cell at home and differ from every other's in
// their low byte; the other 24 bytes number it.
fn tt_hash(h: u64, home: u64, x: u64) -> u64 {
    store64(h, (home << 8) | (x * 2 + 1));
    store64(h + 8, x + 1);
    store64(h + 16, 7);
    store64(h + 24, 9);
    return 0;
}

fn main() -> u64 {
    rpc_init();
    let base = 1000;
    tt_want(1, rs_txht > base + 3000, 1);
    let num = 5;
    let ntx = 20;
    let total = RS_HDR + ntx * RS_TX;
    let o = rs_alloc(total);
    tt_want(2, o != RS_NONE, 1);
    if tt_failed != 0 { put_num(tt_checks); put(32); put_num(tt_failed); put(10); flush(); return 1; }
    let rec = mem_sl(rs_mem, RS_MAX, o, total);
    store64(rec, num);
    store64(rec + 8, ntx);
    let x = 0;
    while x < ntx fuel 20 {
        let home = base;
        if x >= 12 { home = base + 8; }
        if x >= 16 { home = base + 1000 * (x - 15); }
        tt_hash(rec + RS_HDR + x * RS_TX + 32, home, x);
        x = x + 1;
    }
    x = 0;
    while x < ntx fuel 20 {
        rs_tx_put(rec + RS_HDR + x * RS_TX + 32, num, x);
        x = x + 1;
    }
    let s = num % RS_SLOTS;
    rs_num[s] = num + 1;
    rs_off[s] = o;
    rs_len[s] = total;
    rs_fifo_push(s, o);
    rs_head = num;
    rs_have = RsHave.Stored;
    x = 0;
    while x < ntx fuel 20 {
        rs_found_idx = 99999;
        let got = rs_tx_by_hash(rec + RS_HDR + x * RS_TX + 32);
        tt_want(100 + x, got, s);
        tt_want(200 + x, rs_found_idx, x);
        x = x + 1;
    }
    put_num(tt_checks); put(32); put_num(tt_failed); put(10);
    flush();
    return tt_failed != 0;
}

// Test setup (a record written in place, the slot published by hand) and
// the assertion counters are not production proofs.
@legacy;
