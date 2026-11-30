// The ordered-trie seam (node/iface.tl: trie_begin, trie_put, trie_root)
// as a backend that returns codes instead of exiting: every call but
// trie_init is IfRes.Unavailable (1). Linked in place of store/trie_iface.tl by
// tests/node/body_trie/run.sh.

fn trie_init() -> u64 {
    return 0;
}

fn trie_begin() -> u64 {
    return 1;                    // IfRes.Unavailable
}

@span(key, klen, val, vlen) fn trie_put(key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    return 1;                    // IfRes.Unavailable
}

@span(key, klen, hd, hl, val, vlen) fn trie_put2(key: u64, klen: u64, hd: u64, hl: u64, val: u64, vlen: u64) -> u64 {
    return 1;                    // IfRes.Unavailable
}

@span(out32, 32) fn trie_root(out32: u64) -> u64 {
    return 1;                    // IfRes.Unavailable
}
