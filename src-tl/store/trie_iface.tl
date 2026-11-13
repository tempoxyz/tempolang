// The node's ordered-trie seam (src-tl/node/iface.tl: trie_begin, trie_put,
// trie_root) over mpt.tl, for transactions_root, receipts_root and
// withdrawals_root. Build after crypto/keccak.tl, crypto/keccak_f.tl,
// rlp.tl, store/mpt.tl, in place of iface.tl's trie_* stubs. Call
// trie_init() once at startup (it allocates); trie_begin exits 73 before it. Returns 0 (IF_OK). trie_put copies key
// and value (mpt_put does), so callers may reuse their buffers. Values must
// be non-empty (an empty value is a delete in mpt.tl). Calls nest like marks:
// each trie_begin starts a trie that the next trie_root closes.

const STI_DEPTH = 64;
var sti_marks: [u64; STI_DEPTH];
var sti_depth: u64;

// Startup only (mpt_init; a second call is a no-op).
fn trie_init() -> u64 {
    return mpt_init();
}

fn trie_begin() -> u64 {
    if mpt_ready == 0 {
        exit(73);
    }
    if sti_depth == STI_DEPTH {
        exit(74);
    }
    sti_marks[sti_depth] = mpt_mark();
    sti_depth = sti_depth + 1;
    return 0;
}

fn trie_put(key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    if vlen == 0 {
        exit(75);
    }
    mpt_put(key, klen, val, vlen);
    return 0;
}

fn trie_root(out32: u64) -> u64 {
    if sti_depth == 0 {
        exit(76);
    }
    sti_depth = sti_depth - 1;
    let m = sti_marks[sti_depth];
    mpt_root(m, out32);
    mpt_truncate(m);
    return 0;
}

