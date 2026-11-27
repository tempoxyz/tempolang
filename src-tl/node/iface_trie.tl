// Stub ordered-trie hooks for node/import.tl (see node/iface.tl for the
// conventions). Drop this file from the build when tl-store's
// store/trie_iface.tl (over store/mpt.tl) is in it.

// --- ordered tries (mpt_* in store/mpt.tl) --------
// Root of an ordered list, as for transactions_root, receipts_root and
// withdrawals_root: trie_begin(), then trie_put(key, klen, val, vlen) per
// item (key = RLP of its index, val = its EIP-2718 bytes), then
// trie_root(out32). Maps onto mpt_mark / mpt_put / mpt_root(mark, out).
// Startup (store/trie_iface.tl: mpt_init); nothing to set up here.
@total fn trie_init() -> u64 {
    return 0;
}

@total fn trie_begin() -> u64 {
    return IF_UNAVAILABLE;
}

@total fn trie_put(key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    return IF_UNAVAILABLE;
}

@total fn trie_put2(key: u64, klen: u64, hd: u64, hl: u64, val: u64, vlen: u64) -> u64 {
    return IF_UNAVAILABLE;
}

@total fn trie_root(out32: u64) -> u64 {
    return IF_UNAVAILABLE;
}
@legacy;
