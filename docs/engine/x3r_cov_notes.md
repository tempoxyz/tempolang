# x3r coverage: build-path cost and next steps (WIP notes)

Branch is the perf/x3r-cov-offbuild change (xn_ring_wr, always-on x3r counters) plus this note. No lap guard and no pointer sync were written.

## Measured (4 validators, xe over disk3, ring filled by 3M txs then restarted, TL_XE=3 TL_XE_SRC=0, 70k offered)
- TL_X3_COV=1 on main 46ccd63: leader build 9.61 us/tx vs 5.64 off; x3_emit_ns 7.6 vs 2.0; store reads L waited for 0.495/tx (3.25 us/tx); landed 38,293 vs 44,980 tx/s. Cause: with the ring covered x3's fill reads no ring slot, so x3_put_nonce's ring-slot write missed the record table and went to the store (no index offered).
- With xn_ring_wr (N=3, 40 s): store reads 0.0002/tx; build 8.10/7.36/6.78 on vs 5.87/6.05/5.94 off; landed 41.4k/42.3k/44.4k on vs 42.8k/44.8k/44.1k off; verify p50 191/181/181 on vs 208/208/201 ms off.
- On a plain (clean) genesis the dump never runs (x3r_ins 0): no difference.

## Left
1. Remaining 1-2 us/tx emit gap: the record-table fills the batched reads did now happen one by one at the writes. Try hashing the ring-slot and evicted-seen trie keys in x3_keys with keccak256_many and offering them (xn_hk_hint) before each write when coverage is on (the state takes a hint only when the slot bytes match, so a stale buffer cannot give a wrong key); also a batched prefetch of the write keys.
2. Lap guard: x3r_take must refuse an answer more than one ring lap behind the tip (the tables' P stays at the start epoch under xe over disk3, syncs 0); then raise X3R_WMAX. Add a test that forces a drop after a lap with TL_X3_STRICT=1 TL_X3R_CHECK=1 (x3r_bad=0).
3. Make the dump's P follow commits (sync the nonce tables between blocks), so coverage comes from the dump early (here: first cov at 3-9 hot blocks, but 47 blocks / 23.6 s when the feeder lags).
