// net/bstore_none.tl: the block store's ack (net/bstore.tl bs_await) for
// the builds that link disk3's state files (node/state_disk3*.tl, whose
// finalizations are @after(bs_await)) without the block store: the store's
// tests, drivers and benches, through src-tl/node/sources.sh's disk3 list.
// There is no store to wait for. scripts/node-devnet/build-validator.sh,
// which links net/bstore.tl, leaves this file out.

@deterministic;

@total fn bs_await(h: u64) -> u64 {
    return 0;
}
