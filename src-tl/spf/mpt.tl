// The stateless sparse trie of zones' crates/spf/src/mpt.rs in tl0: a flat
// witness node pool indexed by keccak, revealed from a root into a sparse
// trie exactly as reth-trie-sparse 42fa3c5 does it (DecodedMultiProofV2::
// from_witness, ProofTrieNodeV2::from_sorted_trie_nodes, the arena trie's
// set_root / reveal_nodes / find_leaf / get_leaf_value / update_leaves /
// root), with the errors StatelessSparseTrieError raises. Prefix smt_.
// Needs rlp.tl, spf/rlp.tl and crypto/keccak*.tl.
//
// Semantics kept from reth (release build, debug_assertions off):
// - nodes decode like alloy-trie's TrieNode::decode (not exact: trailing
//   bytes after a node are ignored; a node is a hash child iff its raw item
//   is 33 bytes long);
// - a revealed node keeps the RLP its parent referenced it by as its cached
//   RLP; only modified (dirty) nodes and the never-cached root are encoded
//   again, so the root check is against the root node's re-encoding;
// - a root that encodes to less than 32 bytes, a missing root node or an
//   unrevealable trie is InvalidSparseTrie (reth panics or returns Blind);
// - updates: leaves sorted by path; a walk that hits a blinded node, or a
//   removal that would collapse a branch onto a single blinded sibling,
//   leaves the update pending (IncompleteStateUpdate); the upper trie /
//   subtrie split (subtrie roots at path length 2) is modelled because it
//   changes which removals need a proof (check_subtrie_collapse_needs_proof,
//   and a subtrie root leaf is removed without the parent check).
//
// API (b32 = 32 big-endian bytes at an arena address):
//   smt_pool(tbl, n) -> pool handle, smt_err = SMT_E_DUPLICATE_NODE_HASH on
//     a duplicate (tbl: n (addr, len) pairs, as spi_ tables)
//   smt_new() -> trie; smt_build(t, root_b32, pool) -> 0 / smt code
//   smt_account(t, addr20) -> 0 / code; smt_acc_exists, smt_acc_nonce,
//     smt_acc_balance (b32), smt_acc_sroot (b32), smt_acc_code_hash (b32)
//   smt_storage(t, addr20, slot_b32, out_b32) -> 0 / code
//   smt_upd_begin(t); smt_upd_account(t, addr20, exists, nonce, balance_b32,
//     code_hash_b32); smt_upd_storage(t, addr20, slot_b32, value_b32);
//     smt_upd_root(t, out_b32) -> 0 / code  (calculate_state_root)

const SMT_E_DUPLICATE_NODE_HASH = 1;
const SMT_E_INVALID_NODE_ENCODING = 2;
const SMT_E_MISSING_STATE_ROOT_NODE = 3;
const SMT_E_INVALID_SPARSE_TRIE = 4;
const SMT_E_STATE_ROOT_MISMATCH = 5;
const SMT_E_INCOMPLETE_ACCOUNT_PROOF = 6;
const SMT_E_INVALID_ACCOUNT_VALUE = 7;
const SMT_E_INCOMPLETE_STORAGE_PROOF = 8;
const SMT_E_INVALID_STORAGE_VALUE = 9;
const SMT_E_INCOMPLETE_STATE_UPDATE = 10;

// ---- trie nodes (arena) ----
const SMT_T_EMPTY = 1;
const SMT_T_LEAF = 2;
const SMT_T_BRANCH = 3;
const SMT_T_BLIND = 4;
const SMT_S_REVEALED = 0;
const SMT_S_CACHED = 1;
const SMT_S_DIRTY = 2;

const SMN_TYPE = 0;
const SMN_STATE = 8;
const SMN_RLEN = 16;
const SMN_RLP = 24;     // 33 bytes
const SMN_KLEN = 64;
const SMN_KEY = 72;     // up to SMT_KMAX nibbles
const SMN_VAL = 200;
const SMN_VLEN = 208;
const SMN_CH = 224;     // 16 child pointers
const SMN_SUB = 352;    // 1 when this node is the root of an arena subtrie
const SMN_SUBPL = 360;  // that subtrie's recorded path (ArenaSparseSubtrie::path)
const SMN_SUBP = 368;   // 72 bytes
const SMN_SIZE = 440;
const SMT_KMAX = 128;

var smt_err: u64;
var smt_consts: u64;    // EMPTY_ROOT_HASH at +0, KECCAK_EMPTY at +32
var smt_scr: u64;       // 4 KB scratch for encodings

fn smt_init() -> u64 {
    if smt_consts == 0 {
        smt_consts = arena_alloc(64);
        smt_scr = arena_alloc(4096);
        store8(smt_scr, 0x80);
        keccak256(smt_scr, 1, smt_consts);
        keccak256(smt_scr, 0, smt_consts + 32);
    }
    return 0;
}

fn smt_empty_root() -> u64 {
    smt_init();
    return smt_consts;
}

fn smt_keccak_empty() -> u64 {
    smt_init();
    return smt_consts + 32;
}

fn smt_w(n: u64, off: u64) -> u64 {
    return load64(n + off);
}

fn smt_set(n: u64, off: u64, v: u64) -> u64 {
    store64(n + off, v);
    return 0;
}

fn smt_node(t: u64) -> u64 {
    let n = arena_alloc(SMN_SIZE);
    store64(n + SMN_TYPE, t);
    return n;
}

fn smt_child(n: u64, i: u64) -> u64 {
    return load64(n + SMN_CH + 8 * i);
}

fn smt_set_child(n: u64, i: u64, c: u64) -> u64 {
    store64(n + SMN_CH + 8 * i, c);
    return 0;
}

fn smt_count(n: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < 16 fuel 16 {
        if smt_child(n, i) != 0 {
            c = c + 1;
        }
        i = i + 1;
    }
    return c;
}

// The only child nibble of a one-child branch (or the first).
fn smt_first_child(n: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        if smt_child(n, i) != 0 {
            return i;
        }
        i = i + 1;
    }
    return 16;
}

fn smt_set_key(n: u64, src: u64, len: u64) -> u64 {
    if len > SMT_KMAX {
        smt_err = SMT_E_INVALID_SPARSE_TRIE;
        len = SMT_KMAX;
    }
    srlp_cpy(n + SMN_KEY, src, len);
    store64(n + SMN_KLEN, len);
    return 0;
}

// A blinded child holding its parent's raw reference (<= 33 bytes).
fn smt_blind(raw: u64, len: u64) -> u64 {
    let n = smt_node(SMT_T_BLIND);
    srlp_cpy(n + SMN_RLP, raw, len);
    store64(n + SMN_RLEN, len);
    return n;
}

// Make n a subtrie root with recorded path p[0..pl).
fn smt_wrap(n: u64, p: u64, pl: u64) -> u64 {
    store64(n + SMN_SUB, 1);
    store64(n + SMN_SUBPL, pl);
    srlp_cpy(n + SMN_SUBP, p, pl);
    return 0;
}

// maybe_wrap_in_subtrie: only a branch or leaf at path length 2.
fn smt_maybe_wrap(n: u64, p: u64, pl: u64) -> u64 {
    if pl != 2 || load64(n + SMN_SUB) == 1 {
        return 0;
    }
    let t = load64(n + SMN_TYPE);
    if t == SMT_T_LEAF || t == SMT_T_BRANCH {
        smt_wrap(n, p, pl);
    }
    return 0;
}

fn smt_dirty(n: u64) -> u64 {
    store64(n + SMN_STATE, SMT_S_DIRTY);
    return 0;
}

// ---- nibbles ----

// Unpack 32 bytes into 64 nibbles at out.
fn smt_unpack32(src: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(src + i);
        store8(out + 2 * i, b >> 4);
        store8(out + 2 * i + 1, b & 15);
        i = i + 1;
    }
    return 0;
}

fn smt_pack32(src: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, (load8(src + 2 * i) << 4) | load8(src + 2 * i + 1));
        i = i + 1;
    }
    return 0;
}

fn smt_common(a: u64, la: u64, b: u64, lb: u64) -> u64 {
    let i = 0;
    while i < la && i < lb fuel 1099511627776 {
        if load8(a + i) != load8(b + i) {
            return i;
        }
        i = i + 1;
    }
    return i;
}

// ---- RLP encodings of nodes ----

// The compact (hex-prefix) path of key[0..len) as an RLP string at buf[off..]
// (buf[0..cap) the span).
fn smt_put_path(buf: u64, cap: u64, off: u64, key: u64, len: u64, leaf: u64) -> u64 {
    let s = smt_scr + 3000;
    let odd = len % 2;
    let flag = 0;
    if leaf == 1 {
        flag = 0x20;
    }
    let i = 0;
    let o = 1;
    if odd == 1 {
        store8(s, flag | 0x10 | load8(key));
        i = 1;
    } else {
        store8(s, flag);
    }
    while i < len fuel 1099511627776 {
        store8(s + o, (load8(key + i) << 4) | load8(key + i + 1));
        o = o + 1;
        i = i + 2;
    }
    return rlp_put_bytes_s(buf, cap, off, s, o);
}

// RlpNode::from_rlp of enc[0..n) into node c's cache: the bytes when under
// 32, else 0xa0 || keccak.
fn smt_cache_rlp(c: u64, enc: u64, n: u64) -> u64 {
    if n < 32 {
        srlp_cpy(c + SMN_RLP, enc, n);
        store64(c + SMN_RLEN, n);
    } else {
        store8(c + SMN_RLP, 0xa0);
        keccak256(enc, n, c + SMN_RLP + 1);
        store64(c + SMN_RLEN, 33);
    }
    store64(c + SMN_STATE, SMT_S_CACHED);
    return 0;
}

// Wrap payload p[0..n) (already written at buf + 9, buf[0..cap) the span) in a
// list header and return the encoding's start; length in smt_enc_len.
var smt_enc_len: u64;

fn smt_list_wrap(buf: u64, cap: u64, n: u64) -> u64 {
    let hl = rlp_put_hdr_len(n);
    rlp_put_hdr_s(buf, cap, 9 - hl, 0xc0, n);
    smt_enc_len = hl + n;
    return buf + 9 - hl;
}

fn smt_enc_leaf(n: u64) -> u64 {
    let vlen = load64(n + SMN_VLEN);
    let cap = 9 + 80 + vlen + 16;
    let buf = arena_alloc(cap);
    let o = 9;
    o = o + smt_put_path(buf, cap, o, n + SMN_KEY, load64(n + SMN_KLEN), 1);
    o = o + rlp_put_bytes_s(buf, cap, o, load64(n + SMN_VAL), vlen);
    let st = smt_list_wrap(buf, cap, o - 9);
    smt_cache_rlp(n, st, smt_enc_len);
    return 0;
}

// Encode node n (recursively encoding dirty or never-cached descendants);
// leaves its RlpNode in n's cache. 0, or SMT_E_INVALID_SPARSE_TRIE.
fn smt_hash(n: u64) -> u64 {
    let t = load64(n + SMN_TYPE);
    if t == SMT_T_BLIND {
        return 0;
    }
    if load64(n + SMN_STATE) == SMT_S_CACHED {
        return 0;
    }
    if t == SMT_T_EMPTY {
        store8(n + SMN_RLP, 0xa0);
        srlp_cpy(n + SMN_RLP + 1, smt_empty_root(), 32);
        store64(n + SMN_RLEN, 33);
        store64(n + SMN_STATE, SMT_S_CACHED);
        return 0;
    }
    if t == SMT_T_LEAF {
        return smt_enc_leaf(n);
    }
    // branch
    let i = 0;
    while i < 16 fuel 16 {
        let c = smt_child(n, i);
        if c != 0 {
            let ct = load64(c + SMN_TYPE);
            if ct == SMT_T_EMPTY {
                return SMT_E_INVALID_SPARSE_TRIE;
            }
            let e = smt_hash(c);
            if e != 0 {
                return e;
            }
        }
        i = i + 1;
    }
    let bcap = 9 + 16 * 33 + 8;
    let buf = arena_alloc(bcap);
    let o = buf + 9;
    i = 0;
    while i < 16 fuel 16 {
        let c = smt_child(n, i);
        if c == 0 {
            store8(o, 0x80);
            o = o + 1;
        } else {
            let l = load64(c + SMN_RLEN);
            srlp_cpy(o, c + SMN_RLP, l);
            o = o + l;
        }
        i = i + 1;
    }
    store8(o, 0x80);
    o = o + 1;
    let st = smt_list_wrap(buf, bcap, o - buf - 9);
    smt_cache_rlp(n, st, smt_enc_len);
    let kl = load64(n + SMN_KLEN);
    if kl > 0 {
        let cap2 = 9 + 80 + 40;
        let buf2 = arena_alloc(cap2);
        let o2 = 9;
        o2 = o2 + smt_put_path(buf2, cap2, o2, n + SMN_KEY, kl, 0);
        let rl = load64(n + SMN_RLEN);
        srlp_cpy(buf2 + o2, n + SMN_RLP, rl);
        o2 = o2 + rl;
        let st2 = smt_list_wrap(buf2, cap2, o2 - 9);
        smt_cache_rlp(n, st2, smt_enc_len);
    }
    return 0;
}

// The root hash of the trie rooted at n into out32 (root(): the RlpNode
// must be a hash). 0 or SMT_E_INVALID_SPARSE_TRIE.
fn smt_root_hash(n: u64, out32: u64) -> u64 {
    if n == 0 {
        return SMT_E_INVALID_SPARSE_TRIE;
    }
    smt_err = 0;
    if load64(n + SMN_SUB) == 1 {
        return SMT_E_INVALID_SPARSE_TRIE;
    }
    let e = smt_hash(n);
    if e != 0 {
        return e;
    }
    if load64(n + SMN_RLEN) != 33 {
        return SMT_E_INVALID_SPARSE_TRIE;
    }
    srlp_cpy(out32, n + SMN_RLP + 1, 32);
    return 0;
}

// ---- pool ----

// keccak -> (addr, len) over n (addr, len) pairs; smt_err is
// SMT_E_DUPLICATE_NODE_HASH when two nodes share a hash.
fn smt_pool(tbl: u64, n: u64) -> u64 {
    smt_init();
    let h = shm_new(n);
    let k = arena_alloc(32);
    smt_err = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let a = load64(tbl + 16 * i);
        let l = load64(tbl + 16 * i + 8);
        keccak256(a, l, k);
        let e = shm_insert(h, k);
        if shm_was_new == 0 {
            smt_err = SMT_E_DUPLICATE_NODE_HASH;
        }
        store64(e + 8, a);
        store64(e + 16, l);
        i = i + 1;
    }
    return h;
}

// ---- decoded proof nodes (from_witness) ----
const SMT_D_EMPTY = 1;
const SMT_D_LEAF = 2;
const SMT_D_BRANCH = 3;
const SMT_D_EXT = 4;

const DN_TYPE = 0;
const DN_PLEN = 8;
const DN_PATH = 16;     // 64 nibbles
const DN_KLEN = 80;
const DN_KEY = 88;      // up to 65 nibbles (80 bytes)
const DN_VAL = 168;     // leaf value / ext child raw
const DN_VLEN = 176;
const DN_CH = 184;      // 16 (addr, len) raw children
const DN_ACCT = 440;    // 1 when in a storage trie
const DN_HADDR = 448;   // 32 bytes, the storage trie's hashed address
const DN_BKLEN = 480;   // V2 branch key (an extension merged in)
const DN_BKEY = 488;    // 80
const DN_BRLP = 568;    // V2 branch_rlp_node (addr, len)
const DN_BRLEN = 576;
const DN_SIZE = 584;

// TrieNode::decode of the node at p (bytes until lim) into a fresh record;
// 0 on an error (smt_dec_panic set when reth would panic instead).
var smt_dec_panic: u64;

fn smt_dec(p: u64, lim: u64) -> u64 {
    let e = rlp_hdr(p, lim);
    if e != 0 {
        return 0;
    }
    let d = arena_alloc(DN_SIZE);
    if rd_list == 0 {
        if rd_len == 0 {
            store64(d + DN_TYPE, SMT_D_EMPTY);
            return d;
        }
        return 0;
    }
    let q = rd_off;
    let end = rd_end;
    let st = arena_alloc(8 * 18);
    let en = arena_alloc(8 * 18);
    let cnt = 0;
    while q < end fuel 1099511627776 {
        if cnt == 18 {
            return 0;
        }
        e = rlp_hdr(q, end);
        if e != 0 {
            return 0;
        }
        store64(st + 8 * cnt, q);
        store64(en + 8 * cnt, rd_end);
        q = rd_end;
        cnt = cnt + 1;
    }
    if cnt == 17 {
        let s16 = load64(st + 128);
        if load64(en + 128) - s16 != 1 || load8(s16) != 0x80 {
            return 0;
        }
        store64(d + DN_TYPE, SMT_D_BRANCH);
        let i = 0;
        while i < 16 fuel 16 {
            let s = load64(st + 8 * i);
            let l = load64(en + 8 * i) - s;
            if l == 1 && load8(s) == 0x80 {
                // empty slot
            } else {
                if l > 33 {
                    return 0;
                }
                store64(d + DN_CH + 16 * i, s);
                store64(d + DN_CH + 16 * i + 8, l);
            }
            i = i + 1;
        }
        return d;
    }
    if cnt != 2 {
        return 0;
    }
    e = rlp_hdr(load64(st), load64(en));
    if e != 0 || rd_list != 0 || rd_len == 0 {
        return 0;
    }
    let kp = rd_off;
    let kn = rd_len;
    let b0 = load8(kp);
    let flag = b0 & 0xf0;
    let odd = 0;
    let leaf = 0;
    if flag == 0x00 {
        odd = 0;
    } else if flag == 0x10 {
        odd = 1;
    } else if flag == 0x20 {
        leaf = 1;
    } else if flag == 0x30 {
        leaf = 1;
        odd = 1;
    } else {
        return 0;
    }
    // Nibbles hold at most 64 nibbles: a longer key panics in reth's decode
    // (InvalidSparseTrie through guarded), it is not a decode error
    let klen = 2 * (kn - 1) + odd;
    if klen > 64 {
        smt_dec_panic = 1;
        return 0;
    }
    let o = 0;
    if odd == 1 {
        store8(d + DN_KEY, b0 & 15);
        o = 1;
    }
    let i = 1;
    while i < kn fuel 64 {
        let b = load8(kp + i);
        store8(d + DN_KEY + o, b >> 4);
        store8(d + DN_KEY + o + 1, b & 15);
        o = o + 2;
        i = i + 1;
    }
    store64(d + DN_KLEN, klen);
    let s1 = load64(st + 8);
    let e1 = load64(en + 8);
    if leaf == 1 {
        e = rlp_hdr(s1, e1);
        if e != 0 || rd_list != 0 {
            return 0;
        }
        store64(d + DN_TYPE, SMT_D_LEAF);
        store64(d + DN_VAL, rd_off);
        store64(d + DN_VLEN, rd_len);
        return d;
    }
    if e1 - s1 > 33 {
        return 0;
    }
    store64(d + DN_TYPE, SMT_D_EXT);
    store64(d + DN_VAL, s1);
    store64(d + DN_VLEN, e1 - s1);
    return d;
}

// Decode a child reference raw[0..len): a 33-byte item is a hash looked up
// in the pool (missing: returns 1 with smt_dn = 0), else an inline node.
// Returns 0 on a decode error, 1 otherwise (smt_dn the record or 0).
var smt_dn: u64;

fn smt_dec_ref(pool: u64, raw: u64, len: u64) -> u64 {
    smt_dn = 0;
    if len == 33 {
        let e = shm_find(pool, raw + 1);
        if e == 0 {
            return 1;
        }
        let a = load64(e + 8);
        smt_dn = smt_dec(a, a + load64(e + 16));
    } else {
        smt_dn = smt_dec(raw, raw + len);
    }
    if smt_dn == 0 {
        return 0;
    }
    return 1;
}

// ---- growable pointer vectors: [ptr, len, cap] ----

fn smv_new() -> u64 {
    let v = arena_alloc(24);
    store64(v, arena_alloc(8 * 16));
    store64(v + 16, 16);
    return v;
}

fn smv_len(v: u64) -> u64 {
    return load64(v + 8);
}

fn smv_get(v: u64, i: u64) -> u64 {
    return load64(load64(v) + 8 * i);
}

fn smv_put(v: u64, i: u64, x: u64) -> u64 {
    store64(load64(v) + 8 * i, x);
    return 0;
}

fn smv_push(v: u64, x: u64) -> u64 {
    let n = load64(v + 8);
    let cap = load64(v + 16);
    if n == cap {
        let np = arena_alloc(16 * cap);
        srlp_cpy(np, load64(v), 8 * n);
        store64(v, np);
        store64(v + 16, 2 * cap);
    }
    store64(load64(v) + 8 * n, x);
    store64(v + 8, n + 1);
    return 0;
}

// ---- ordering of decoded nodes by path ----

// 0 less, 1 equal, 2 greater: Nibbles' Ord (lexicographic, prefix first).
fn smt_cmp_lex(a: u64, b: u64) -> u64 {
    let la = load64(a + DN_PLEN);
    let lb = load64(b + DN_PLEN);
    let c = smt_common(a + DN_PATH, la, b + DN_PATH, lb);
    if c < la && c < lb {
        if load8(a + DN_PATH + c) < load8(b + DN_PATH + c) {
            return 0;
        }
        return 2;
    }
    if la < lb {
        return 0;
    }
    if la > lb {
        return 2;
    }
    return 1;
}

// reth_trie_common::depth_first_cmp: descendants before ancestors.
fn smt_cmp_df(a: u64, b: u64) -> u64 {
    let la = load64(a + DN_PLEN);
    let lb = load64(b + DN_PLEN);
    if la == lb {
        return smt_cmp_lex(a, b);
    }
    let c = smt_common(a + DN_PATH, la, b + DN_PATH, lb);
    if la == c {
        return 2;
    }
    if lb == c {
        return 0;
    }
    if load8(a + DN_PATH + c) < load8(b + DN_PATH + c) {
        return 0;
    }
    return 2;
}

fn smt_cmp(kind: u64, a: u64, b: u64) -> u64 {
    if kind == 0 {
        return smt_cmp_lex(a, b);
    }
    return smt_cmp_df(a, b);
}

// Stable bottom-up merge sort of vector v by smt_cmp(kind).
fn smt_sort(v: u64, kind: u64) -> u64 {
    let n = smv_len(v);
    if n < 2 {
        return 0;
    }
    let a = load64(v);
    let b = arena_alloc(8 * n);
    let w = 1;
    while w < n fuel 64 {
        let lo = 0;
        while lo < n fuel 1099511627776 {
            let mid = lo + w;
            if mid > n {
                mid = n;
            }
            let hi = lo + 2 * w;
            if hi > n {
                hi = n;
            }
            let i = lo;
            let j = mid;
            let k = lo;
            while k < hi fuel 1099511627776 {
                if i < mid && (j >= hi || smt_cmp(kind, load64(a + 8 * i), load64(a + 8 * j)) != 2) {
                    store64(b + 8 * k, load64(a + 8 * i));
                    i = i + 1;
                } else {
                    store64(b + 8 * k, load64(a + 8 * j));
                    j = j + 1;
                }
                k = k + 1;
            }
            lo = hi;
        }
        let t = a;
        a = b;
        b = t;
        w = w * 2;
    }
    store64(v, a);
    store64(v + 16, n);
    return 0;
}

// ProofTrieNodeV2::from_sorted_trie_nodes over a depth-first sorted vector.
fn smt_merge_v2(v: u64) -> u64 {
    let r = smv_new();
    let n = smv_len(v);
    let i = 0;
    while i < n fuel 1099511627776 {
        let d = smv_get(v, i);
        let t = load64(d + DN_TYPE);
        if t == SMT_D_EXT {
            let m = smv_len(r);
            if m > 0 {
                let last = smv_get(r, m - 1);
                let pl = load64(d + DN_PLEN);
                let kl = load64(d + DN_KLEN);
                if load64(last + DN_TYPE) == SMT_D_BRANCH && load64(last + DN_PLEN) == pl + kl {
                    if srlp_eq(last + DN_PATH, d + DN_PATH, pl) == 1 && srlp_eq(last + DN_PATH + pl, d + DN_KEY, kl) == 1 {
                        srlp_cpy(last + DN_BKEY, d + DN_KEY, kl);
                        store64(last + DN_BKLEN, kl);
                        store64(last + DN_BRLP, load64(d + DN_VAL));
                        store64(last + DN_BRLEN, load64(d + DN_VLEN));
                        store64(last + DN_PLEN, pl);
                    }
                }
            }
        } else {
            smv_push(r, d);
        }
        i = i + 1;
    }
    return r;
}

// ---- the trie object ----
// [0] account root (0 = blind), [8] storage map handle: hashed address ->
// v1 storage root node, v2 1 when the trie is present.

fn smt_new() -> u64 {
    smt_init();
    let t = arena_alloc(16);
    store64(t + 8, shm_new(64));
    return t;
}

// An arena node from a decoded proof node; children blinded.
fn smt_from_proof(d: u64) -> u64 {
    let t = load64(d + DN_TYPE);
    if t == SMT_D_LEAF {
        let n = smt_node(SMT_T_LEAF);
        smt_set_key(n, d + DN_KEY, load64(d + DN_KLEN));
        store64(n + SMN_VAL, load64(d + DN_VAL));
        store64(n + SMN_VLEN, load64(d + DN_VLEN));
        return n;
    }
    if t == SMT_D_BRANCH {
        let n = smt_node(SMT_T_BRANCH);
        smt_set_key(n, d + DN_BKEY, load64(d + DN_BKLEN));
        let i = 0;
        while i < 16 fuel 16 {
            let l = load64(d + DN_CH + 16 * i + 8);
            if l != 0 {
                smt_set_child(n, i, smt_blind(load64(d + DN_CH + 16 * i), l));
            }
            i = i + 1;
        }
        return n;
    }
    return smt_node(SMT_T_EMPTY);
}

// RevealableSparseTrie::reveal_v2_proof_nodes on a blind trie: the root
// node, then every other node whose walk from the root ends at a blinded
// child (in path order). 0 when there is no root node (Blind).
fn smt_reveal(v: u64) -> u64 {
    let n = smv_len(v);
    let root = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let d = smv_get(v, i);
        if load64(d + DN_PLEN) == 0 {
            root = smt_from_proof(d);
            break;
        }
        i = i + 1;
    }
    if root == 0 {
        return 0;
    }
    if load64(root + SMN_TYPE) == SMT_T_EMPTY {
        return root;
    }
    smt_sort(v, 0);
    i = 0;
    if load64(smv_get(v, 0) + DN_PLEN) == 0 {
        i = 1;
    }
    while i < n fuel 1099511627776 {
        i = smt_reveal_upper(root, v, i);
    }
    return root;
}

fn smt_dn_starts(d: u64, p: u64, pl: u64) -> u64 {
    if load64(d + DN_PLEN) < pl {
        return 0;
    }
    return srlp_eq(d + DN_PATH, p, pl);
}

// One step of the upper reveal walk for node i: reveals it, or the whole
// group of nodes under a subtrie the walk enters; returns the next index.
fn smt_reveal_upper(root: u64, v: u64, i: u64) -> u64 {
    let n = smv_len(v);
    let d = smv_get(v, i);
    let path = d + DN_PATH;
    let plen = load64(d + DN_PLEN);
    let cur = root;
    let pos = 0;
    while 1 fuel 1024 {
        if cur != root && load64(cur + SMN_SUB) == 1 {
            let j = i;
            while j < n && smt_dn_starts(smv_get(v, j), path, pos) == 1 fuel 1099511627776 {
                j = j + 1;
            }
            let sp = cur + SMN_SUBP;
            let spl = load64(cur + SMN_SUBPL);
            let k = i;
            while k < j fuel 1099511627776 {
                let dk = smv_get(v, k);
                if smt_dn_starts(dk, sp, spl) == 1 {
                    smt_reveal_from(cur, spl, dk);
                }
                k = k + 1;
            }
            return j;
        }
        let r = smt_reveal_step(cur, pos, path, plen);
        if r == 0 {
            return i + 1;
        }
        if r == 1 {
            let nn = smt_reveal_put(cur, pos, path, d);
            smt_maybe_wrap(nn, path, plen);
            return i + 1;
        }
        pos = pos + load64(cur + SMN_KLEN) + 1;
        cur = smt_child(cur, load8(path + pos - 1));
    }
    return i + 1;
}

// At branch cur (path length pos): 0 skip, 1 the child slot is blinded,
// 2 descend into the revealed child.
fn smt_reveal_step(cur: u64, pos: u64, path: u64, plen: u64) -> u64 {
    if load64(cur + SMN_TYPE) != SMT_T_BRANCH {
        return 0;
    }
    let kl = load64(cur + SMN_KLEN);
    let logical = pos + kl;
    if plen <= logical {
        return 0;
    }
    if kl > 0 && srlp_eq(path + pos, cur + SMN_KEY, kl) == 0 {
        return 0;
    }
    let c = smt_child(cur, load8(path + logical));
    if c == 0 {
        return 0;
    }
    if load64(c + SMN_TYPE) == SMT_T_BLIND {
        return 1;
    }
    return 2;
}

fn smt_reveal_put(cur: u64, pos: u64, path: u64, d: u64) -> u64 {
    let nib = load8(path + pos + load64(cur + SMN_KLEN));
    let c = smt_child(cur, nib);
    let nn = smt_from_proof(d);
    srlp_cpy(nn + SMN_RLP, c + SMN_RLP, 33);
    store64(nn + SMN_RLEN, load64(c + SMN_RLEN));
    store64(nn + SMN_STATE, SMT_S_CACHED);
    smt_set_child(cur, nib, nn);
    return nn;
}

// The reveal walk inside a subtrie, from its root at path length base.
fn smt_reveal_from(start: u64, base: u64, d: u64) -> u64 {
    let path = d + DN_PATH;
    let plen = load64(d + DN_PLEN);
    let cur = start;
    let pos = base;
    while 1 fuel 1024 {
        let r = smt_reveal_step(cur, pos, path, plen);
        if r == 0 {
            return 0;
        }
        if r == 1 {
            smt_reveal_put(cur, pos, path, d);
            return 1;
        }
        pos = pos + load64(cur + SMN_KLEN) + 1;
        cur = smt_child(cur, load8(path + pos - 1));
    }
    return 0;
}


// TrieAccount (nonce, balance, storage_root, code_hash) at p..lim; exact
// requires the list to end at lim. Fields into smt_acc_*.
var smt_acc_exists: u64;
var smt_acc_nonce: u64;
var smt_acc_balance: u64;
var smt_acc_sroot: u64;
var smt_acc_code_hash: u64;

fn smt_acc_bufs() -> u64 {
    if smt_acc_balance == 0 {
        smt_acc_balance = arena_alloc(32);
        smt_acc_sroot = arena_alloc(32);
        smt_acc_code_hash = arena_alloc(32);
    }
    return 0;
}

fn smt_dec_account(p: u64, lim: u64, exact: u64) -> u64 {
    smt_acc_bufs();
    let e = rlp_list(p, lim);
    if e != 0 {
        return e;
    }
    let end = rd_end;
    if exact == 1 && end != lim {
        return RLP_E_TRAILING;
    }
    let q = rd_off;
    e = rlp_u64(q, end);
    if e != 0 {
        return e;
    }
    smt_acc_nonce = rd_val;
    q = rd_end;
    e = srlp_u256(q, end, smt_acc_balance);
    if e != 0 {
        return e;
    }
    q = rd_end;
    e = rlp_fixed(q, end, 32);
    if e != 0 {
        return e;
    }
    srlp_cpy(smt_acc_sroot, rd_off, 32);
    q = rd_end;
    e = rlp_fixed(q, end, 32);
    if e != 0 {
        return e;
    }
    srlp_cpy(smt_acc_code_hash, rd_off, 32);
    q = rd_end;
    if q != end {
        return RLP_E_LENGTH;
    }
    return 0;
}

// The storage list for hashed address h (created on first use).
fn smt_slist(map: u64, h: u64) -> u64 {
    let e = shm_insert(map, h);
    if load64(e + 8) == 0 {
        store64(e + 8, smv_new());
    }
    return load64(e + 8);
}

fn smt_dec_fail() -> u64 {
    if smt_dec_panic == 1 {
        return SMT_E_INVALID_SPARSE_TRIE;
    }
    return SMT_E_INVALID_NODE_ENCODING;
}

// StatelessSparseTrie::new over an indexed pool (smt_pool's handle).
fn smt_build(t: u64, root32: u64, pool: u64) -> u64 {
    smt_init();
    store64(t, 0);
    store64(t + 8, shm_new(64));
    if srlp_eq(root32, smt_empty_root(), 32) == 1 {
        store64(t, smt_node(SMT_T_EMPTY));
        return 0;
    }
    let re = shm_find(pool, root32);
    if re == 0 {
        return SMT_E_MISSING_STATE_ROOT_NODE;
    }
    // from_witness: breadth-first from the root
    let ra = load64(re + 8);
    smt_dec_panic = 0;
    let rn = smt_dec(ra, ra + load64(re + 16));
    if rn == 0 {
        return smt_dec_fail();
    }
    let queue = smv_new();
    smv_push(queue, rn);
    let accts = smv_new();
    let smap = shm_new(16);
    let fullp = arena_alloc(64);
    let haddr = arena_alloc(32);
    let qi = 0;
    while qi < smv_len(queue) fuel 1099511627776 {
        let d = smv_get(queue, qi);
        qi = qi + 1;
        let ty = load64(d + DN_TYPE);
        let pl = load64(d + DN_PLEN);
        let skip = 0;
        if ty == SMT_D_BRANCH {
            if pl >= 64 {
                return SMT_E_INVALID_NODE_ENCODING;
            }
            let i = 0;
            while i < 16 fuel 16 {
                let l = load64(d + DN_CH + 16 * i + 8);
                if l != 0 {
                    if smt_dec_ref(pool, load64(d + DN_CH + 16 * i), l) == 0 {
                        return smt_dec_fail();
                    }
                    if smt_dn != 0 {
                        srlp_cpy(smt_dn + DN_PATH, d + DN_PATH, pl);
                        store8(smt_dn + DN_PATH + pl, i);
                        store64(smt_dn + DN_PLEN, pl + 1);
                        store64(smt_dn + DN_ACCT, load64(d + DN_ACCT));
                        srlp_cpy(smt_dn + DN_HADDR, d + DN_HADDR, 32);
                        smv_push(queue, smt_dn);
                    }
                }
                i = i + 1;
            }
        } else if ty == SMT_D_EXT {
            let kl = load64(d + DN_KLEN);
            if pl + kl > 64 {
                return SMT_E_INVALID_NODE_ENCODING;
            }
            if smt_dec_ref(pool, load64(d + DN_VAL), load64(d + DN_VLEN)) == 0 {
                return smt_dec_fail();
            }
            if smt_dn == 0 {
                skip = 1;
            } else {
                srlp_cpy(smt_dn + DN_PATH, d + DN_PATH, pl);
                srlp_cpy(smt_dn + DN_PATH + pl, d + DN_KEY, kl);
                store64(smt_dn + DN_PLEN, pl + kl);
                store64(smt_dn + DN_ACCT, load64(d + DN_ACCT));
                srlp_cpy(smt_dn + DN_HADDR, d + DN_HADDR, 32);
                smv_push(queue, smt_dn);
            }
        } else if ty == SMT_D_LEAF {
            let kl = load64(d + DN_KLEN);
            if pl + kl != 64 {
                return SMT_E_INVALID_NODE_ENCODING;
            }
            if load64(d + DN_ACCT) == 0 {
                srlp_cpy(fullp, d + DN_PATH, pl);
                srlp_cpy(fullp + pl, d + DN_KEY, kl);
                smt_pack32(fullp, haddr);
                let va = load64(d + DN_VAL);
                if smt_dec_account(va, va + load64(d + DN_VLEN), 0) != 0 {
                    return SMT_E_INVALID_NODE_ENCODING;
                }
                if srlp_eq(smt_acc_sroot, smt_empty_root(), 32) == 0 {
                    let se = shm_find(pool, smt_acc_sroot);
                    if se != 0 {
                        let sa = load64(se + 8);
                        let sd = smt_dec(sa, sa + load64(se + 16));
                        if sd == 0 {
                            return smt_dec_fail();
                        }
                        store64(sd + DN_ACCT, 1);
                        srlp_cpy(sd + DN_HADDR, haddr, 32);
                        smv_push(queue, sd);
                    }
                }
            }
        }
        if skip == 0 {
            if load64(d + DN_ACCT) == 1 {
                smv_push(smt_slist(smap, d + DN_HADDR), d);
            } else {
                smv_push(accts, d);
            }
        }
    }
    // account trie
    smt_err = 0;
    let bad = 0;
    if smv_len(accts) > 0 {
        smt_sort(accts, 1);
        let av = smt_merge_v2(accts);
        let ar = smt_reveal(av);
        if ar == 0 {
            bad = 1;
        }
        store64(t, ar);
    }
    // storage tries
    let smv = load64(t + 8);
    let cap = shm_cap(smap);
    let i = 0;
    while i < cap fuel 1099511627776 {
        let e = shm_entry(smap, i);
        if e != 0 {
            let l = load64(e + 8);
            smt_sort(l, 1);
            let sv = smt_merge_v2(l);
            let sr = smt_reveal(sv);
            if sr == 0 {
                bad = 1;
            }
            let te = shm_insert(smv, e + 24);
            store64(te + 8, sr);
            store64(te + 16, 1);
        }
        i = i + 1;
    }
    if bad == 1 || smt_err != 0 {
        return SMT_E_INVALID_SPARSE_TRIE;
    }
    let got = arena_alloc(32);
    let e2 = smt_root_hash(load64(t), got);
    if e2 != 0 {
        return e2;
    }
    if srlp_eq(got, root32, 32) == 0 {
        return SMT_E_STATE_ROOT_MISMATCH;
    }
    return 0;
}

// ---- reads ----

// get_leaf_value: the leaf at the 64-nibble path, smt_val/smt_vlen; 0 when
// absent or behind a blinded node.
var smt_val: u64;
var smt_vlen: u64;

fn smt_get_leaf(root: u64, path: u64) -> u64 {
    let cur = root;
    let pos = 0;
    while cur != 0 fuel 1024 {
        let t = load64(cur + SMN_TYPE);
        if t == SMT_T_LEAF {
            let kl = load64(cur + SMN_KLEN);
            if pos + kl != 64 || srlp_eq(path + pos, cur + SMN_KEY, kl) == 0 {
                return 0;
            }
            smt_val = load64(cur + SMN_VAL);
            smt_vlen = load64(cur + SMN_VLEN);
            return 1;
        }
        if t != SMT_T_BRANCH {
            return 0;
        }
        let kl = load64(cur + SMN_KLEN);
        let logical = pos + kl;
        if 64 <= logical {
            return 0;
        }
        if kl > 0 && srlp_eq(path + pos, cur + SMN_KEY, kl) == 0 {
            return 0;
        }
        let c = smt_child(cur, load8(path + logical));
        if c == 0 {
            return 0;
        }
        if load64(c + SMN_TYPE) == SMT_T_BLIND {
            return 0;
        }
        cur = c;
        pos = logical + 1;
    }
    return 0;
}

// find_leaf(..).is_ok(): 1 unless the walk meets a blinded node.
fn smt_find_ok(root: u64, path: u64) -> u64 {
    let cur = root;
    let pos = 0;
    while cur != 0 fuel 1024 {
        let t = load64(cur + SMN_TYPE);
        if t != SMT_T_BRANCH {
            return 1;
        }
        let kl = load64(cur + SMN_KLEN);
        let logical = pos + kl;
        if 64 <= logical {
            return 1;
        }
        if srlp_eq(path + pos, cur + SMN_KEY, kl) == 0 {
            return 1;
        }
        let c = smt_child(cur, load8(path + logical));
        if c == 0 {
            return 1;
        }
        if load64(c + SMN_TYPE) == SMT_T_BLIND {
            return 0;
        }
        cur = c;
        pos = logical + 1;
    }
    return 1;
}

var smt_hbuf: u64;   // 32 hashed address, +32 hashed slot, +64 path 64, +128 path 64, +192 32 scratch

fn smt_bufs() -> u64 {
    if smt_hbuf == 0 {
        smt_hbuf = arena_alloc(256);
    }
    return smt_hbuf;
}

fn smt_storage_root_node(t: u64, h: u64) -> u64 {
    let e = shm_find(load64(t + 8), h);
    if e == 0 || load64(e + 16) == 0 {
        return 0;
    }
    return load64(e + 8);
}

// account(address): smt_acc_exists 0 (complete non-membership) or 1 with
// the fields. 0 or an smt code.
fn smt_account(t: u64, addr20: u64) -> u64 {
    let b = smt_bufs();
    keccak256(addr20, 20, b);
    return smt_account_h(t, b);
}

fn smt_account_h(t: u64, h: u64) -> u64 {
    let b = smt_bufs();
    smt_unpack32(h, b + 64);
    smt_acc_exists = 0;
    let root = load64(t);
    if root != 0 && smt_get_leaf(root, b + 64) == 1 {
        if smt_dec_account(smt_val, smt_val + smt_vlen, 1) != 0 {
            return SMT_E_INVALID_ACCOUNT_VALUE;
        }
        smt_acc_exists = 1;
        return 0;
    }
    if root == 0 || smt_find_ok(root, b + 64) == 0 {
        return SMT_E_INCOMPLETE_ACCOUNT_PROOF;
    }
    return 0;
}

// storage(address, slot) into out32.
fn smt_storage(t: u64, addr20: u64, slot32: u64, out32: u64) -> u64 {
    let b = smt_bufs();
    let ha = arena_alloc(32);
    let hs = arena_alloc(32);
    keccak256(addr20, 20, ha);
    keccak256(slot32, 32, hs);
    let sp = arena_alloc(64);
    smt_unpack32(hs, sp);
    let sr = smt_storage_root_node(t, ha);
    if sr != 0 && smt_get_leaf(sr, sp) == 1 {
        let e = srlp_u256(smt_val, smt_val + smt_vlen, out32);
        if e != 0 || rd_end != smt_val + smt_vlen {
            return SMT_E_INVALID_STORAGE_VALUE;
        }
        return 0;
    }
    srlp_zero(out32, 32);
    let e2 = smt_account_h(t, ha);
    if e2 != 0 {
        return e2;
    }
    if smt_acc_exists == 0 {
        return 0;
    }
    if srlp_eq(smt_acc_sroot, smt_empty_root(), 32) == 0 {
        if sr == 0 || smt_find_ok(sr, sp) == 0 {
            return SMT_E_INCOMPLETE_STORAGE_PROOF;
        }
    }
    return 0;
}

// ---- updates (update_leaves) ----

const SK_EMPTY = 1;
const SK_LEAF = 2;
const SK_DIVERGED = 3;
const SK_NOCHILD = 4;
const SK_BLINDED = 5;
const SK_SUBTRIE = 6;

var smt_stk: u64;    // stack of nodes on the walk
var smt_stp: u64;    // their path lengths
var smt_sd: u64;     // depth
var smt_sk_nib: u64;
var smt_ustk: u64;   // saved upper stack
var smt_ustp: u64;
var smt_usd: u64;

fn smt_stacks() -> u64 {
    if smt_stk == 0 {
        smt_stk = arena_alloc(8 * 512);
        smt_stp = arena_alloc(8 * 512);
        smt_ustk = arena_alloc(8 * 512);
        smt_ustp = arena_alloc(8 * 512);
    }
    return 0;
}

fn smt_push(n: u64, p: u64) -> u64 {
    if smt_sd >= 500 {
        smt_err = SMT_E_INVALID_SPARSE_TRIE;
        return 0;
    }
    store64(smt_stk + 8 * smt_sd, n);
    store64(smt_stp + 8 * smt_sd, p);
    smt_sd = smt_sd + 1;
    return 0;
}

fn smt_sn(i: u64) -> u64 {
    return load64(smt_stk + 8 * i);
}

fn smt_sp(i: u64) -> u64 {
    return load64(smt_stp + 8 * i);
}

// ArenaCursor::seek from start (at path length base) along the 64-nibble
// path. upper: report SK_SUBTRIE on entering a revealed node at length 2.
fn smt_seek(start: u64, base: u64, path: u64, upper: u64) -> u64 {
    smt_sd = 0;
    smt_push(start, base);
    if upper == 1 && load64(start + SMN_SUB) == 1 {
        // a collapse made a subtrie the trie's root
        return SK_SUBTRIE;
    }
    if upper == 0 && load64(start + SMN_SUB) == 1 {
        // a subtrie's cursor starts at its recorded path
        if base > 64 || srlp_eq(path, start + SMN_SUBP, base) == 0 {
            return SK_DIVERGED;
        }
    }
    while smt_err == 0 fuel 1024 {
        let n = smt_sn(smt_sd - 1);
        let pos = smt_sp(smt_sd - 1);
        let t = load64(n + SMN_TYPE);
        if t == SMT_T_EMPTY {
            return SK_EMPTY;
        }
        let kl = load64(n + SMN_KLEN);
        if t == SMT_T_LEAF {
            if pos + kl == 64 && srlp_eq(path + pos, n + SMN_KEY, kl) == 1 {
                return SK_LEAF;
            }
            return SK_DIVERGED;
        }
        if t != SMT_T_BRANCH {
            smt_err = SMT_E_INVALID_SPARSE_TRIE;
            return SK_DIVERGED;
        }
        let logical = pos + kl;
        if 64 <= logical {
            return SK_DIVERGED;
        }
        if kl > 0 && srlp_eq(path + pos, n + SMN_KEY, kl) == 0 {
            return SK_DIVERGED;
        }
        let nib = load8(path + logical);
        let c = smt_child(n, nib);
        if c == 0 {
            smt_sk_nib = nib;
            return SK_NOCHILD;
        }
        let ct = load64(c + SMN_TYPE);
        if ct == SMT_T_BLIND {
            return SK_BLINDED;
        }
        smt_push(c, logical + 1);
        if upper == 1 && load64(c + SMN_SUB) == 1 {
            return SK_SUBTRIE;
        }
    }
    return SK_DIVERGED;
}

fn smt_mark_stack(upto: u64) -> u64 {
    let i = 0;
    while i < upto fuel 1024 {
        smt_dirty(smt_sn(i));
        i = i + 1;
    }
    return 0;
}

// Point the slot of stack entry d (the holder for d == 0) at node nn.
fn smt_replace(holder: u64, path: u64, d: u64, nn: u64) -> u64 {
    if d == 0 {
        let old = smt_sn(0);
        if old != nn && load64(old + SMN_SUB) == 1 {
            smt_wrap(nn, old + SMN_SUBP, load64(old + SMN_SUBPL));
            store64(old + SMN_SUB, 0);
        }
        store64(holder, nn);
    } else {
        smt_set_child(smt_sn(d - 1), load8(path + smt_sp(d) - 1), nn);
    }
    store64(smt_stk + 8 * d, nn);
    return 0;
}

fn smt_new_leaf(key: u64, kl: u64, val: u64, vl: u64) -> u64 {
    let l = smt_node(SMT_T_LEAF);
    smt_set_key(l, key, kl);
    store64(l + SMN_VAL, val);
    store64(l + SMN_VLEN, vl);
    smt_dirty(l);
    return l;
}

// upsert_leaf after a seek (not SK_BLINDED / SK_SUBTRIE).
fn smt_upsert(holder: u64, path: u64, res: u64, val: u64, vl: u64) -> u64 {
    let d = smt_sd - 1;
    let x = smt_sn(d);
    let pos = smt_sp(d);
    if res == SK_EMPTY {
        store64(x + SMN_TYPE, SMT_T_LEAF);
        smt_set_key(x, path + pos, 64 - pos);
        store64(x + SMN_VAL, val);
        store64(x + SMN_VLEN, vl);
        smt_mark_stack(smt_sd);
        return 0;
    }
    if res == SK_LEAF {
        store64(x + SMN_VAL, val);
        store64(x + SMN_VLEN, vl);
        smt_mark_stack(smt_sd);
        return 0;
    }
    if res == SK_NOCHILD {
        let logical = pos + load64(x + SMN_KLEN);
        let l = smt_new_leaf(path + logical + 1, 64 - logical - 1, val, vl);
        smt_set_child(x, smt_sk_nib, l);
        smt_mark_stack(smt_sd);
        return 0;
    }
    // SK_DIVERGED: split x
    let np = path + pos;
    let nl = 64 - pos;
    let ok = x + SMN_KEY;
    let ol = load64(x + SMN_KLEN);
    let dv = smt_common(np, nl, ok, ol);
    if dv >= ol || dv >= nl {
        smt_err = SMT_E_INVALID_SPARSE_TRIE;
        return 0;
    }
    let onib = load8(ok + dv);
    let nnib = load8(np + dv);
    let b = smt_node(SMT_T_BRANCH);
    smt_set_key(b, np, dv);
    let l = smt_new_leaf(np + dv + 1, nl - dv - 1, val, vl);
    srlp_cpy(ok, ok + dv + 1, ol - dv - 1);
    store64(x + SMN_KLEN, ol - dv - 1);
    smt_dirty(x);
    smt_set_child(b, onib, x);
    smt_set_child(b, nnib, l);
    smt_dirty(b);
    smt_replace(holder, path, d, b);
    smt_mark_stack(smt_sd);
    return 0;
}

// collapse_branch: the branch at stack entry d has one revealed child,
// which takes its place with the branch's key and nibble prefixed.
fn smt_collapse(holder: u64, path: u64, d: u64) -> u64 {
    let b = smt_sn(d);
    let rn = smt_first_child(b);
    let c = smt_child(b, rn);
    let ct = load64(c + SMN_TYPE);
    if ct != SMT_T_LEAF && ct != SMT_T_BRANCH {
        smt_err = SMT_E_INVALID_SPARSE_TRIE;
        return 0;
    }
    let bl = load64(b + SMN_KLEN);
    let cl = load64(c + SMN_KLEN);
    if bl + 1 + cl > SMT_KMAX {
        smt_err = SMT_E_INVALID_SPARSE_TRIE;
        return 0;
    }
    let tmp = smt_bufs() + 192;
    let nk = arena_alloc(SMT_KMAX + 8);
    srlp_cpy(nk, b + SMN_KEY, bl);
    store8(nk + bl, rn);
    srlp_cpy(nk + bl + 1, c + SMN_KEY, cl);
    smt_set_key(c, nk, bl + 1 + cl);
    smt_dirty(c);
    if load64(c + SMN_SUB) == 1 && load64(b + SMN_SUB) == 0 {
        smt_wrap(c, path, smt_sp(d));
    }
    smt_replace(holder, path, d, c);
    return tmp - tmp;
}

// remove_leaf after a seek: 0 removed or not found, 1 needs a proof.
fn smt_remove(holder: u64, path: u64, res: u64) -> u64 {
    if res != SK_LEAF {
        return 0;
    }
    let d = smt_sd - 1;
    if d >= 1 {
        let p = smt_sn(d - 1);
        let nib = load8(path + smt_sp(d) - 1);
        if smt_count(p) == 2 {
            let i = 0;
            while i < 16 fuel 16 {
                let c = smt_child(p, i);
                if i != nib && c != 0 && load64(c + SMN_TYPE) == SMT_T_BLIND {
                    return 1;
                }
                i = i + 1;
            }
        }
    }
    let l = smt_sn(d);
    if d == 0 {
        store64(l + SMN_TYPE, SMT_T_EMPTY);
        store64(l + SMN_KLEN, 0);
        smt_dirty(l);
        return 0;
    }
    let p2 = smt_sn(d - 1);
    smt_set_child(p2, load8(path + smt_sp(d) - 1), 0);
    smt_dirty(p2);
    smt_sd = d;
    if smt_count(p2) == 1 {
        smt_collapse(holder, path, d - 1);
    }
    smt_mark_stack(smt_sd);
    return 0;
}

// maybe_collapse_or_remove_branch on the upper stack entry d.
fn smt_collapse_or_remove(holder: u64, path: u64, d: u64) -> u64 {
    while smt_err == 0 fuel 1024 {
        let b = smt_sn(d);
        if load64(b + SMN_TYPE) != SMT_T_BRANCH {
            return 0;
        }
        let cnt = smt_count(b);
        if cnt >= 2 {
            return 0;
        }
        if cnt == 0 {
            if d == 0 {
                store64(b + SMN_TYPE, SMT_T_EMPTY);
                store64(b + SMN_KLEN, 0);
                smt_dirty(b);
                return 0;
            }
            let p = smt_sn(d - 1);
            smt_set_child(p, load8(path + smt_sp(d) - 1), 0);
            smt_dirty(p);
            d = d - 1;
            continue;
        }
        let rn = smt_first_child(b);
        let c = smt_child(b, rn);
        let ct = load64(c + SMN_TYPE);
        if ct == SMT_T_BLIND {
            return 0;
        }
        if ct == SMT_T_EMPTY {
            smt_set_child(b, rn, 0);
            smt_dirty(b);
            continue;
        }
        smt_collapse(holder, path, d);
        let hc = smt_sn(d);
        if load64(hc + SMN_SUB) == 1 {
            store64(hc + SMN_SUB, 0);
            smt_sd = d + 1;
            smt_wrap_children(path);
        }
        return 0;
    }
    return 0;
}

fn smt_count_leaves(n: u64) -> u64 {
    let t = load64(n + SMN_TYPE);
    if t == SMT_T_LEAF {
        return 1;
    }
    if t != SMT_T_BRANCH {
        return 0;
    }
    let s = 0;
    let i = 0;
    while i < 16 fuel 16 {
        let c = smt_child(n, i);
        if c != 0 {
            s = s + smt_count_leaves(c);
        }
        i = i + 1;
    }
    return s;
}

// Update list: n entries of [path addr (64 nibbles), value addr, value len]
// (value len 0 = removal), sorted by path.
fn smt_up_path(ups: u64, i: u64) -> u64 {
    return load64(ups + 24 * i);
}

// check_subtrie_collapse_needs_proof for updates [i, j) aimed at the
// subtrie at the top of the (upper) stack.
fn smt_sub_needs_proof(ups: u64, i: u64, j: u64) -> u64 {
    let rem = 0;
    let k = i;
    while k < j fuel 1099511627776 {
        if load64(ups + 24 * k + 16) == 0 {
            rem = rem + 1;
        }
        k = k + 1;
    }
    if rem == 0 || rem != j - i {
        return 0;
    }
    let s = smt_sn(smt_sd - 1);
    if rem < smt_count_leaves(s) {
        return 0;
    }
    if smt_sd < 2 {
        return 0;
    }
    let p = smt_sn(smt_sd - 2);
    if smt_count(p) != 2 {
        return 0;
    }
    let nib = load8(smt_up_path(ups, i) + smt_sp(smt_sd - 1) - 1);
    let x = 0;
    while x < 16 fuel 16 {
        let c = smt_child(p, x);
        if x != nib && c != 0 && load64(c + SMN_TYPE) == SMT_T_BLIND {
            return 1;
        }
        x = x + 1;
    }
    return 0;
}

fn smt_save_upper() -> u64 {
    srlp_cpy(smt_ustk, smt_stk, 8 * smt_sd);
    srlp_cpy(smt_ustp, smt_stp, 8 * smt_sd);
    smt_usd = smt_sd;
    return 0;
}

fn smt_restore_upper() -> u64 {
    srlp_cpy(smt_stk, smt_ustk, 8 * smt_usd);
    srlp_cpy(smt_stp, smt_ustp, 8 * smt_usd);
    smt_sd = smt_usd;
    return 0;
}

// One update inside a subtrie whose root sits in slot sh (path length 2).
// Returns 1 when the update stays pending.
fn smt_apply_one(holder: u64, base: u64, ups: u64, k: u64) -> u64 {
    let path = smt_up_path(ups, k);
    let val = load64(ups + 24 * k + 8);
    let vl = load64(ups + 24 * k + 16);
    let res = smt_seek(load64(holder), base, path, 0);
    if res == SK_BLINDED {
        return 1;
    }
    if vl != 0 {
        smt_upsert(holder, path, res, val, vl);
        return 0;
    }
    return smt_remove(holder, path, res);
}

// update_leaves over a revealed trie whose root is in *holder; returns the
// number of updates left pending (smt_err set on a reth panic).
fn smt_apply(holder: u64, ups: u64, n: u64) -> u64 {
    smt_stacks();
    let pending = 0;
    let i = 0;
    while i < n && smt_err == 0 fuel 1099511627776 {
        let path = smt_up_path(ups, i);
        let val = load64(ups + 24 * i + 8);
        let vl = load64(ups + 24 * i + 16);
        let res = smt_seek(load64(holder), 0, path, 1);
        if res == SK_BLINDED {
            pending = pending + 1;
            i = i + 1;
            continue;
        }
        if res == SK_SUBTRIE {
            let spos = smt_sp(smt_sd - 1);
            let j = i;
            while j < n fuel 1099511627776 {
                if srlp_eq(smt_up_path(ups, j), path, spos) == 0 {
                    break;
                }
                j = j + 1;
            }
            if smt_sub_needs_proof(ups, i, j) == 1 {
                pending = pending + (j - i);
                i = j;
                continue;
            }
            smt_save_upper();
            let pidx = 0;
            let par = 0;
            let nib = 0;
            let sh = holder;
            if smt_usd >= 2 {
                pidx = smt_usd - 2;
                par = smt_sn(pidx);
                nib = load8(path + spos - 1);
                sh = par + SMN_CH + 8 * nib;
            }
            let k = i;
            while k < j && smt_err == 0 fuel 1099511627776 {
                pending = pending + smt_apply_one(sh, load64(load64(sh) + SMN_SUBPL), ups, k);
                k = k + 1;
            }
            smt_restore_upper();
            let sroot = load64(sh);
            if load64(sroot + SMN_STATE) == SMT_S_DIRTY {
                smt_mark_stack(smt_sd - 1);
            }
            if load64(sroot + SMN_TYPE) == SMT_T_EMPTY && par == 0 {
                smt_err = SMT_E_INVALID_SPARSE_TRIE;
            } else if load64(sroot + SMN_TYPE) == SMT_T_EMPTY {
                smt_set_child(par, nib, 0);
                smt_dirty(par);
                smt_collapse_or_remove(holder, path, pidx);
            }
            i = j;
            continue;
        }
        if vl != 0 {
            let depth0 = smt_sd - 1;
            smt_upsert(holder, path, res, val, vl);
            smt_upper_wrap_after_upsert(path, res, depth0);
        } else {
            let p0 = smt_remove(holder, path, res);
            pending = pending + p0;
            if p0 == 0 && res == SK_LEAF {
                smt_upper_after_remove(holder, path);
            }
        }
        i = i + 1;
    }
    return pending;
}

// maybe_wrap_branch_children on the stack head.
fn smt_wrap_children(path: u64) -> u64 {
    let h = smt_sn(smt_sd - 1);
    if load64(h + SMN_TYPE) != SMT_T_BRANCH {
        return 0;
    }
    let hp = smt_sp(smt_sd - 1);
    let kl = load64(h + SMN_KLEN);
    let cp = smt_bufs() + 128;
    if hp + kl + 1 > 64 {
        return 0;
    }
    srlp_cpy(cp, path, hp);
    srlp_cpy(cp + hp, h + SMN_KEY, kl);
    let i = 0;
    while i < 16 fuel 16 {
        let c = smt_child(h, i);
        if c != 0 && load64(c + SMN_TYPE) != SMT_T_BLIND {
            store8(cp + hp + kl, i);
            smt_maybe_wrap(c, cp, hp + kl + 1);
        }
        i = i + 1;
    }
    return 0;
}

// The wrapping update_leaves does after an upsert in the upper trie.
fn smt_upper_wrap_after_upsert(path: u64, res: u64, depth0: u64) -> u64 {
    if res == SK_LEAF {
        return 0;
    }
    let newchild = 0;
    if res == SK_NOCHILD {
        newchild = 1;
        // the cursor re-seeks onto the new leaf
        let h = smt_sn(smt_sd - 1);
        let hp = smt_sp(smt_sd - 1);
        let c = smt_child(h, smt_sk_nib);
        smt_push(c, hp + load64(h + SMN_KLEN) + 1);
    }
    if res == SK_DIVERGED && depth0 >= 1 {
        newchild = 1;
    }
    if newchild == 1 && smt_sp(smt_sd - 1) == 2 {
        smt_maybe_wrap(smt_sn(smt_sd - 1), path, 2);
        return 0;
    }
    return smt_wrap_children(path);
}

// After a removal in the upper trie: maybe_collapse_or_remove_branch on the
// head (only a branch with fewer than 2 children acts), then wrap the head.
fn smt_upper_after_remove(holder: u64, path: u64) -> u64 {
    let h = smt_sn(smt_sd - 1);
    if load64(h + SMN_TYPE) == SMT_T_BRANCH && smt_count(h) < 2 {
        smt_collapse_or_remove(holder, path, smt_sd - 1);
    }
    let hp = smt_sp(smt_sd - 1);
    smt_maybe_wrap(smt_sn(smt_sd - 1), path, hp);
    return 0;
}

// ---- calculate_state_root ----
// Diff records (per hashed address, in a map): [0] has_account, [8] exists,
// [16] nonce, [24] balance b32, [56] code hash b32, [88] slots vector
// (entries: hashed slot 32 then value b32), [96] has_sroot, [104] sroot b32,
// [136] hashed address 32.
const SMD_SIZE = 176;

var smt_diff: u64;

fn smt_upd_begin(t: u64) -> u64 {
    smt_init();
    smt_diff = shm_new(64);
    return 0;
}

fn smt_diff_rec(addr20: u64) -> u64 {
    let h = smt_bufs();
    keccak256(addr20, 20, h);
    let e = shm_insert(smt_diff, h);
    if load64(e + 8) == 0 {
        let r = arena_alloc(SMD_SIZE);
        store64(r + 88, smv_new());
        srlp_cpy(r + 136, h, 32);
        store64(e + 8, r);
    }
    return load64(e + 8);
}

fn smt_upd_account(t: u64, addr20: u64, exists: u64, nonce: u64, bal32: u64, ch32: u64) -> u64 {
    let r = smt_diff_rec(addr20);
    store64(r, 1);
    store64(r + 8, exists);
    store64(r + 16, nonce);
    if exists == 1 {
        srlp_cpy(r + 24, bal32, 32);
        srlp_cpy(r + 56, ch32, 32);
    }
    return 0;
}

fn smt_upd_storage(t: u64, addr20: u64, slot32: u64, val32: u64) -> u64 {
    let r = smt_diff_rec(addr20);
    let s = arena_alloc(64);
    keccak256(slot32, 32, s);
    srlp_cpy(s + 32, val32, 32);
    smv_push(load64(r + 88), s);
    return 0;
}

// Sorted update list from a vector of keys (32-byte hashed keys at +0) and
// values: kind 0 storage (value b32 at +32 -> RLP U256, zero = removal),
// kind 1 accounts (value addr at +32, len at +40). Duplicate keys: last wins.
var smt_ups_n: u64;

fn smt_mk_ups(v: u64, kind: u64) -> u64 {
    let n = smv_len(v);
    // dedupe (last wins) through a map
    let m = shm_new(n);
    let i = 0;
    while i < n fuel 1099511627776 {
        let s = smv_get(v, i);
        let e = shm_insert(m, s);
        store64(e + 8, s);
        i = i + 1;
    }
    let keys = smv_new();
    let cap = shm_cap(m);
    i = 0;
    while i < cap fuel 1099511627776 {
        let e = shm_entry(m, i);
        if e != 0 {
            let s = load64(e + 8);
            let d = arena_alloc(DN_SIZE);
            smt_unpack32(s, d + DN_PATH);
            store64(d + DN_PLEN, 64);
            store64(d + DN_VAL, s);
            smv_push(keys, d);
        }
        i = i + 1;
    }
    smt_sort(keys, 0);
    let k = smv_len(keys);
    let ups = arena_alloc(24 * k + 8);
    i = 0;
    while i < k fuel 1099511627776 {
        let d = smv_get(keys, i);
        let s = load64(d + DN_VAL);
        store64(ups + 24 * i, d + DN_PATH);
        if kind == 0 {
            if srlp_iszero(s + 32, 32) == 1 {
                store64(ups + 24 * i + 8, 0);
                store64(ups + 24 * i + 16, 0);
            } else {
                let enc = arena_alloc(40);
                let l = srlp_put_u256(enc, 40, 0, s + 32);
                store64(ups + 24 * i + 8, enc);
                store64(ups + 24 * i + 16, l);
            }
        } else {
            store64(ups + 24 * i + 8, load64(s + 32));
            store64(ups + 24 * i + 16, load64(s + 40));
        }
        i = i + 1;
    }
    smt_ups_n = k;
    return ups;
}

// trie_account(hashed): smt_acc_exists and fields; 0 or SMT_E_INVALID_SPARSE_TRIE.
fn smt_trie_account(t: u64, h: u64) -> u64 {
    let b = arena_alloc(64);
    smt_unpack32(h, b);
    smt_acc_exists = 0;
    let root = load64(t);
    if root != 0 && smt_get_leaf(root, b) == 1 {
        if smt_dec_account(smt_val, smt_val + smt_vlen, 1) != 0 {
            return SMT_E_INVALID_SPARSE_TRIE;
        }
        smt_acc_exists = 1;
    }
    return 0;
}

// alloy_rlp::encode(TrieAccount) into a fresh buffer; length in smt_enc_len.
fn smt_enc_account(nonce: u64, bal32: u64, sroot32: u64, ch32: u64) -> u64 {
    let cap = 9 + 120;
    let buf = arena_alloc(cap);
    let o = 9;
    o = o + rlp_put_u64_s(buf, cap, o, nonce);
    o = o + srlp_put_u256(buf, cap, o, bal32);
    o = o + rlp_put_bytes_s(buf, cap, o, sroot32, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, ch32, 32);
    return smt_list_wrap(buf, cap, o - 9);
}

fn smt_cmp_h(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + 136 + i);
        let y = load8(b + 136 + i);
        if x < y {
            return 1;
        }
        if x > y {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

// StatelessSparseTrie::calculate_state_root over the diff recorded since
// smt_upd_begin. 0 (root at out32) or an smt code.
fn smt_upd_root(t: u64, out32: u64) -> u64 {
    smt_err = 0;
    // records with storage changes, sorted by hashed address (insertion sort)
    let recs = smv_new();
    let cap = shm_cap(smt_diff);
    let i = 0;
    while i < cap fuel 1099511627776 {
        let e = shm_entry(smt_diff, i);
        if e != 0 {
            smv_push(recs, load64(e + 8));
        }
        i = i + 1;
    }
    let nr = smv_len(recs);
    i = 1;
    while i < nr fuel 1099511627776 {
        let x = smv_get(recs, i);
        let j = i;
        while j > 0 && smt_cmp_h(x, smv_get(recs, j - 1)) == 1 fuel 1099511627776 {
            smv_put(recs, j, smv_get(recs, j - 1));
            j = j - 1;
        }
        smv_put(recs, j, x);
        i = i + 1;
    }
    let smap = load64(t + 8);
    i = 0;
    while i < nr fuel 1099511627776 {
        let r = smv_get(recs, i);
        let sl = load64(r + 88);
        if smv_len(sl) > 0 {
            let h = r + 136;
            let e = smt_trie_account(t, h);
            if e != 0 {
                return e;
            }
            let se = shm_find(smap, h);
            let has_rev = 0;
            if se != 0 && load64(se + 16) == 1 {
                has_rev = 1;
            }
            if smt_acc_exists == 1 && srlp_eq(smt_acc_sroot, smt_empty_root(), 32) == 0 && has_rev == 0 {
                return SMT_E_INCOMPLETE_STATE_UPDATE;
            }
            let holder = arena_alloc(8);
            if has_rev == 1 {
                store64(holder, load64(se + 8));
                store64(se + 16, 0);
            } else {
                store64(holder, smt_node(SMT_T_EMPTY));
            }
            let ups = smt_mk_ups(sl, 0);
            let pend = smt_apply(holder, ups, smt_ups_n);
            if smt_err != 0 {
                return SMT_E_INVALID_SPARSE_TRIE;
            }
            if pend != 0 {
                return SMT_E_INCOMPLETE_STATE_UPDATE;
            }
            let e2 = smt_root_hash(load64(holder), r + 104);
            if e2 != 0 {
                return e2;
            }
            let te = shm_insert(smap, h);
            store64(te + 8, load64(holder));
            store64(te + 16, 1);
            store64(r + 96, 1);
        }
        i = i + 1;
    }
    // account updates
    let av = smv_new();
    i = 0;
    while i < nr fuel 1099511627776 {
        let r = smv_get(recs, i);
        if load64(r) == 1 {
            let h = r + 136;
            let s = arena_alloc(48);
            srlp_cpy(s, h, 32);
            if load64(r + 8) == 1 {
                let e = smt_trie_account(t, h);
                if e != 0 {
                    return e;
                }
                let sroot = smt_empty_root();
                if smt_acc_exists == 1 {
                    sroot = arena_alloc(32);
                    srlp_cpy(sroot, smt_acc_sroot, 32);
                }
                if load64(r + 96) == 1 {
                    sroot = r + 104;
                    store64(r + 96, 0);
                }
                let enc = smt_enc_account(load64(r + 16), r + 24, sroot, r + 56);
                store64(s + 32, enc);
                store64(s + 40, smt_enc_len);
            } else {
                store64(r + 96, 0);
            }
            smv_push(av, s);
        }
        i = i + 1;
    }
    // storage roots without an account entry
    i = 0;
    while i < nr fuel 1099511627776 {
        let r = smv_get(recs, i);
        if load64(r + 96) == 1 {
            let h = r + 136;
            let e = smt_trie_account(t, h);
            if e != 0 {
                return e;
            }
            if smt_acc_exists == 0 {
                return SMT_E_INCOMPLETE_STATE_UPDATE;
            }
            let s = arena_alloc(48);
            srlp_cpy(s, h, 32);
            let enc = smt_enc_account(smt_acc_nonce, smt_acc_balance, r + 104, smt_acc_code_hash);
            store64(s + 32, enc);
            store64(s + 40, smt_enc_len);
            smv_push(av, s);
        }
        i = i + 1;
    }
    if smv_len(av) > 0 {
        if load64(t) == 0 {
            return SMT_E_INCOMPLETE_STATE_UPDATE;
        }
        let ups = smt_mk_ups(av, 1);
        let pend = smt_apply(t, ups, smt_ups_n);
        if smt_err != 0 {
            return SMT_E_INVALID_SPARSE_TRIE;
        }
        if pend != 0 {
            return SMT_E_INCOMPLETE_STATE_UPDATE;
        }
    }
    return smt_root_hash(load64(t), out32);
}
@legacy;
