// r3_nostore.tl: the r3 provider (store/r3.tl's seam) of an empty base
// state: every prefix of every trie is empty. For benchmarks that build
// their tries through the engine from nothing.

@span(owner, 32, key, 32, out, 288) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    return 0;
}

@span(owner, 32, key, 32, buf, 917504) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    return 0;
}

// No v2 tries: no bucket records.
@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    return 0;
}

@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    return 0;
}
