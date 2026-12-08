// node/vr_hold.tl: the RPC hold counts the transactions waiting for a block
// (the ready ring's records not taken plus the builder's mempool entries no
// unfinalized block holds), never the pending subpool's entries already in
// blocks, and backs it with a hold near the pool's own caps. Cases:
//   lag:   a publication the reader has not seen yet (records taken since
//          still count on the ring; a block selected since still counts in
//          bw) only counts high; a reader that never saw one counts every
//          record put;
//   finalization: a finalized block's entries leave mp_live and the
//          in-flight count together, so the count does not move; a block
//          selected or unfinalized never counts;
//   clamp: the pool's hold engages within a 16th of the count or byte cap
//          and releases an 8th below both, or at TL_RPC_HOLD_PEND with the
//          waiting hold's hysteresis;
//   hysteresis of the waiting hold (at n, released below 3n/4).
// Canaries: the whole pending subpool as the count (what the hold counted
// before) holds in the lag and finalization cases where the waiting count
// does not, and a count that subtracted the selection twice would release
// early. Exit 0 when every case holds, else 1 with the failing case.

fn vh_case(k: u64, got: u64, want: u64) -> u64 {
    if got != want {
        put_num(k);
        put(' ');
        put_num(got);
        put(' ');
        put_num(want);
        put('\n');
        flush();
        return k;
    }
    return 0;
}

fn main() -> u64 {
    let n = 58000;
    // the builder's waiting entries: 60,000 live, 31,000 in an unfinalized
    // block, 27,000 selected by the build under way -> 2,000 waiting
    let e = vh_case(1, vrh_bwait(60000, 31000, 27000), 2000);
    // more held than live (a peer's block with transactions this node never
    // had) counts nothing, never wraps
    if e == 0 { e = vh_case(2, vrh_bwait(30000, 31000, 0), 0); }
    // the count: 10,000 records put, 4,000 taken (published), 2,000 waiting in the builder
    if e == 0 { e = vh_case(3, vrh_wait(10000, 4000, 2000), 8000); }
    // lag: 3,000 more taken since the publication: the reader still counts
    // them on the ring (8,000, not the true 8,000 - 0): a take never vanishes
    if e == 0 { e = vh_case(4, vrh_wait(10000, 4000, 2000), vrh_wait(10000, 7000, 2000 + 3000)); }
    // lag: a block took 2,000 since the publication: still counted (high)
    if e == 0 { e = vh_case(5, vrh_wait(10000, 4000, 2000) >= vrh_wait(10000, 4000, 0), 1); }
    // never published: every record put counts
    if e == 0 { e = vh_case(6, vrh_wait(70000, 0, 0), 70000); }
    // takes ahead of puts (the reader read its own puts first): no wrap
    if e == 0 { e = vh_case(7, vrh_wait(100, 120, 5), 5); }
    // finalization: 31,000 entries leave mp_live and the in-flight count
    // together: the waiting count is the same before and after
    if e == 0 { e = vh_case(8, vrh_bwait(60000, 31000, 27000), vrh_bwait(29000, 0, 27000)); }
    // the empty-block case: 58,000 pending entries, all in blocks (31,000
    // unfinalized or finalized and not yet replayed, 27,000 just selected),
    // nothing on the ring: the waiting count is 0 and the RPC does not hold
    if e == 0 { e = vh_case(9, vrh_want(vrh_wait(50000, 50000, vrh_bwait(58000, 31000, 27000)), n, 0), 0); }
    // canary: the pending subpool as the count holds there
    if e == 0 { e = vh_case(10, vrh_want(58000, n, 0), 1); }
    // the pool cannot drain: 70,000 waiting holds, released below 43,500
    if e == 0 { e = vh_case(11, vrh_want(vrh_wait(90000, 30000, 10000), n, 0), 1); }
    if e == 0 { e = vh_case(12, vrh_want(43500, n, 1), 1); }
    if e == 0 { e = vh_case(13, vrh_want(43499, n, 1), 0); }
    if e == 0 { e = vh_case(14, vrh_want(57999, n, 0), 0); }
    // TL_RPC_HOLD=0: no waiting hold
    if e == 0 { e = vh_case(15, vrh_want(1000000, 0, 0), 0); }
    // canary: a selection subtracted twice (bw less sel again) releases at
    // 40,000 waiting where the count holds
    if e == 0 { e = vh_case(16, vrh_want(vrh_bwait(80000, 0, 20000), n, 1), 1); }
    if e == 0 { e = vh_case(17, vrh_want(vrh_bwait(80000, 20000, 20000), n, 1), 0); }
    // clamp: count cap 64,512 (TL_POOL_PENDING's clamp), byte cap 64 MiB
    let cn = 64512;
    let cb = 67108864;
    // within a 16th of the count cap (60,480): holds; one short: not
    if e == 0 { e = vh_case(18, vrh_back(60480, 0, cn, cb, 0, 0), 1); }
    if e == 0 { e = vh_case(19, vrh_back(60479, 0, cn, cb, 0, 0), 0); }
    // within a 16th of the byte cap: holds whatever the count
    if e == 0 { e = vh_case(20, vrh_back(1000, cb - cb / 16, cn, cb, 0, 0), 1); }
    // released only an 8th below both caps (56,448 entries, 56 MiB)
    if e == 0 { e = vh_case(21, vrh_back(56448, 0, cn, cb, 0, 1), 1); }
    if e == 0 { e = vh_case(22, vrh_back(56447, cb - cb / 8, cn, cb, 0, 1), 1); }
    if e == 0 { e = vh_case(23, vrh_back(56447, cb - cb / 8 - 1, cn, cb, 0, 1), 0); }
    // TL_RPC_HOLD_PEND=48,000 (the harness's network setting): the pending
    // subpool at 48,000, released below 46,500 (pn - pn/32), whatever the caps
    if e == 0 { e = vh_case(24, vrh_back(48000, 0, cn, cb, 48000, 0), 1); }
    if e == 0 { e = vh_case(25, vrh_back(47999, cb, cn, cb, 48000, 0), 0); }
    if e == 0 { e = vh_case(26, vrh_back(46500, 0, cn, cb, 48000, 1), 1); }
    if e == 0 { e = vh_case(27, vrh_back(46499, 0, cn, cb, 48000, 1), 0); }
    if e != 0 {
        return 1;
    }
    put('o');
    put('k');
    put('\n');
    flush();
    return 0;
}
