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
@capacity(STI_DEPTH, fatal) var sti_depth: u64;

// Roots of the last STI_MEMO one-entry tries, by their key and value bytes
// (at most STI_MEMO_MAX together): a block's receipts root, one receipt
// with no logs, is the same block after block, and its keccak is the cost.
// A trie of one entry has a root that is a function of those bytes alone.
const STI_MEMO = 4;
const STI_MEMO_MAX = 1024;
var sti_mkl: [u64; STI_MEMO];
var sti_mvl: [u64; STI_MEMO];
var sti_mbuf: u64;
var sti_mroot: u64;
var sti_mnext: u64;

// Startup only (mpt_init; a second call is a no-op).
fn trie_init() -> u64 {
    if sti_mbuf == 0 {
        sti_mbuf = arena_alloc(STI_MEMO * STI_MEMO_MAX);
        sti_mroot = arena_alloc(STI_MEMO * 32);
    }
    return mpt_init();
}

fn sti_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 128 {
        if load64(a + i) != load64(b + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < n fuel 8 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The memo slot holding entry e's key and value, or STI_MEMO.
fn sti_find(k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    let j = 0;
    while j < STI_MEMO fuel STI_MEMO {
        if sti_mkl[j] == kl && sti_mvl[j] == vl {
            let b = sti_mbuf + j * STI_MEMO_MAX;
            if sti_eq(b, k, kl) == 1 && sti_eq(b + kl, v, vl) == 1 {
                return j;
            }
        }
        j = j + 1;
    }
    return STI_MEMO;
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
    if mpt_n == m + 1 && sti_mbuf != 0 {
        let k = load64(mpt_key + 8 * m);
        let kl = load64(mpt_klen + 8 * m);
        let v = load64(mpt_val + 8 * m);
        let vl = load64(mpt_vlen + 8 * m);
        if kl + vl <= STI_MEMO_MAX {
            let j = sti_find(k, kl, v, vl);
            if j == STI_MEMO {
                j = sti_mnext;
                sti_mnext = (sti_mnext + 1) % STI_MEMO;
                mpt_root(m, sti_mroot + 32 * j);
                let b = sti_mbuf + j * STI_MEMO_MAX;
                rlp_copy(b, k, kl);
                rlp_copy(b + kl, v, vl);
                sti_mkl[j] = kl;
                sti_mvl[j] = vl;
            }
            rlp_copy(out32, sti_mroot + 32 * j, 32);
            mpt_truncate(m);
            return 0;
        }
    }
    mpt_root(m, out32);
    mpt_truncate(m);
    return 0;
}

@legacy;
