// node/witness.tl's backing store: none. The witness table holds only the
// W lines' nodes, wt_fault finds nothing and wt_fresh keeps nothing. An
// embedder links its own pair in place of this file (tempoflare's
// src-tl/cf/sx.tl: trie nodes in the Durable Object's SQLite).

@deterministic;

// A node the table lacks, by its hash: 1 when it was added (wt_add).
@total @span(h32, 32) fn wt_fault(h32: u64) -> u64 {
    return 0;
}

// A node the trie hashed: its n bytes of RLP at p (a buffer of cap bytes;
// n <= cap) and their keccak at h32.
@total @span(p, cap, h32, 32) fn wt_fresh(p: u64, cap: u64, n: u64, h32: u64) -> u64 {
    return 0;
}
