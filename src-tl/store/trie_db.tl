// trie_db.tl: persisted Merkle-Patricia tries in the reth style, over the
// tdb_* seam (tdb_mem.tl in memory, tdb_kv.tl on kv.tl). Prefix td_.
// Build after store/keccak.tl, store/rlp.tl, store/mpt.tl, store/mpt_mem.tl
// (mm_hp) and a tdb_* backend.
//
// Tables (kv's numbering):
//   1 HashedAccounts  key keccak(address) (32) -> nonce (8, big-endian) |
//                     balance (32) | storage root (32) | code hash (32),
//                     then a TIP-1108 config commitment (32) when non-zero:
//                     the leaf's fifth (extension) item 0x00 || commitment
//   2 HashedStorages  key keccak(address) | keccak(slot) (64) -> value (32,
//                     non-zero; a zero slot is deleted)
//   3 AccountsTrie    key nibble path -> branch node
//   4 StoragesTrie    key keccak(address) | nibble path -> branch node
//   5-9               not trie_db's: state_kv.tl keeps code (5, 6),
//                     preimages (7) and Meta (9) there
// A nibble path is stored one byte per nibble as nibble + 1, so zero
// padding sorts a path before its extensions (paths are at most 32
// nibbles: deeper branches need 2^128 keys).
//
// Branch node (BranchNodeCompact), stored for every branch node of a
// trie at the path where it sits:
//   +0 state_mask (u16 little-endian: children present)
//   +2 tree_mask  (children whose subtree holds a stored branch: a branch
//                 child, or an extension over one)
//   +4 hash_mask  (children that are branch nodes exactly one nibble
//                 below: their hashes follow, in nibble order)
//   +6 the node's own hash (32), then 32 per hash_mask bit.
// Leaf and extension children are not stored: they are rebuilt from the
// leaves (a leaf child has one key; an extension child's branch is found
// with one seek, see below).
//
// Root of one trie, incrementally (td_trie_root): the caller gives the
// trie's changed leaves since the last commit as a sorted overlay (key 32
// bytes, new leaf value, vlen 0 = deleted); the overlay keys are the
// prefix set. td_region walks prefixes from the root, emitting a sorted
// stream of items into td_items: for a prefix no overlay key starts with,
// one item standing for its whole subtree: the stored hash of the branch
// at (or, below an extension, under) it, or its single leaf; for a changed
// prefix, the stored branch's 16 children recursively, or (no branch at
// the prefix but one deeper, the extension case) the new keys before that
// branch, the branch's region, the new keys after it, or (no stored
// branch under the prefix at all, so at most one old key) the merge of the
// old leaves with the overlay. td_build then folds the stream into the
// MPT (a hash item at path r is a branch node at r: valid because an
// unchanged subtree keeps its branch at the same path with the same
// hash), writing every branch it builds back as a node update; every
// stored node met under a changed prefix is deleted first, so nodes that
// no longer exist go away. td_stage stages the deletes, then the puts, in
// the caller's commit batch with the leaves, so leaves and trie nodes
// commit atomically.

const TD_EMPTY = 0;    // region hint: no old keys at all
const TD_NONE = 1;     // no stored branch in the region (<= 1 old key)
const TD_UNK = 2;      // look it up
const TD_BRANCH = 3;   // a stored branch exactly here, hash known
const TD_IT = 128;     // item: kind, nlen, vlen, val, nibbles 64, hash 32
// One trie's root items and one batch's node updates live in buffers that
// grow (td_grow: mremap, doubling) instead of having a cap: a changed key
// costs about 15 items a level of its path, so a block of n TIP-20
// transfers (2n new Nonce precompile slots in one trie) takes ~100 n items,
// and a fixed cap halted the node on a big enough block (262,144 items at
// ~2,900 transfers on the 10 GiB real-state load, exit 94; 2,097,152 would
// at ~20,000). What bounds them now is what bounds a block's writes: the
// block gas limit, and store/eng.tl's staged batch caps (exit 9 before a
// root is computed). Only an mremap that fails (no memory) exits (94).
// Initial sizes: 32 MiB of items, 8 MiB of puts, 2 MiB of deletes.
const TD_ICAP0 = 262144;
const TD_SCR = 33554432;    // leaf values one root copies (td_alloc, exit 93
                            // past it): at most store/eng.tl's staged caps,
                            // 65,536 accounts and 131,072 slots of at most
                            // 144 and 40 bytes, 14.7 MB (exit 9 before then)
const TD_UCAP0 = 8388608;
const TD_NS = 640;     // node stack slot per depth
const TD_BS = 2048;    // builder stack slot per depth
const TD_XS = 640;

var td_ready: u64;
var td_items: u64;     // the items the builder reads: td_ibuf, or td_sb_use's
var td_ibuf: u64;      // td_trie_root's items, td_icap of them (td_item grows it)
var td_icap: u64;
var td_ni: u64;
var td_scr: u64;
var td_sp: u64;
var td_path: u64;
var td_kbuf: u64;
var td_dbk: u64;
var td_nbuf: u64;
var td_nstk: u64;
var td_bstk: u64;
var td_xstk: u64;
var td_ov: u64;
var td_on: u64;
var td_tt: u64;
var td_lt: u64;
var td_pre: u64;
var td_wiped: u64;
var td_dels: u64;      // td_dcap bytes
var td_dl: u64;
var td_dcap: u64;
var td_puts: u64;      // td_pcap bytes
var td_pl: u64;
var td_pcap: u64;
var td_bk: u64;
var td_bt: u64;
var td_eroot: u64;
var td_tmp: u64;
// DST only (0 in production): 1 a changed branch's stored hash is reused,
// 2 node deletes are dropped, 4 no node updates are written.
var td_canary: u64;
// stats
var td_n_roots: u64;
var td_n_gets: u64;
var td_n_seeks: u64;
var td_n_hitems: u64;
var td_n_litems: u64;
var td_n_puts: u64;
var td_n_dels: u64;
var td_n_dels_saved: u64;  // deletes td_stage left out (the node is put)

@once fn td_init() -> u64 {
    if td_ready == 1 {
        return 0;
    }
    mpt_init();
    td_icap = TD_ICAP0;
    td_ibuf = mmap(TD_IT * TD_ICAP0);
    td_items = td_ibuf;
    td_scr = arena_alloc(TD_SCR);
    td_sp = td_scr;
    td_path = arena_alloc(128);
    td_kbuf = arena_alloc(128);
    td_dbk = arena_alloc(128);
    td_nbuf = arena_alloc(1024);
    td_nstk = arena_alloc(TD_NS * 66);
    td_bstk = arena_alloc(TD_BS * 66);
    td_xstk = arena_alloc(TD_XS * 66);
    td_dcap = TD_UCAP0 / 4;
    td_dels = mmap(TD_UCAP0 / 4);
    td_pcap = TD_UCAP0;
    td_puts = mmap(TD_UCAP0);
    td_eroot = arena_alloc(32);
    td_tmp = arena_alloc(256);
    store8(td_tmp, 0x80);
    st_keccak256(td_tmp, 1, td_eroot);
    td_ready = 1;
    return 0;
}

// Forget pending node updates (start of a state root computation).
fn td_begin() -> u64 {
    td_init();
    td_dl = 0;
    td_pl = 0;
    return 0;
}

fn td_u16(p: u64) -> u64 {
    return load8(p) | (load8(p + 1) << 8);
}

fn td_set16(p: u64, v: u64) -> u64 {
    store8(p, v & 255);
    store8(p + 1, (v >> 8) & 255);
    return 0;
}

fn td_alloc(n: u64) -> u64 {
    let p = td_sp;
    td_sp = td_sp + ((n + 7) / 8) * 8;
    if td_sp > td_scr + TD_SCR {
        exit(93);
    }
    return p;
}

// Nibble i of a 32-byte key.
fn td_nib(k: u64, i: u64) -> u64 {
    let b = load8(k + i / 2);
    if i % 2 == 0 {
        return b >> 4;
    }
    return b & 15;
}

// Key k's first plen nibbles vs td_path[0..plen): 0 less, 1 equal, 2 greater.
// Two nibbles at a time: a key byte against the byte of path nibbles i,
// i + 1 orders exactly as the two nibbles do.
fn td_cmpk(k: u64, plen: u64) -> u64 {
    let i = 0;
    while i + 1 < plen fuel 33 {
        let a = load8(k + i / 2);
        let b = (load8(td_path + i) << 4) | load8(td_path + i + 1);
        if a != b {
            if a < b {
                return 0;
            }
            return 2;
        }
        i = i + 2;
    }
    if i < plen {
        let a = load8(k + i / 2) >> 4;
        let b = load8(td_path + i);
        if a != b {
            if a < b {
                return 0;
            }
            return 2;
        }
    }
    return 1;
}

fn td_cmp32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            if x < y {
                return 0;
            }
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

fn td_ovk(i: u64) -> u64 {
    return load64(td_ov + 8 * i);
}

// The node key of td_path[0..plen) (or of nibbles at nib) into td_kbuf.
fn td_nkey_of(nib: u64, plen: u64) -> u64 {
    if plen > 32 {
        exit(91);
    }
    let i = 0;
    while i < 64 fuel 8 {
        store64(td_kbuf + i, 0);
        i = i + 8;
    }
    let base = 0;
    if td_pre != 0 {
        store64(td_kbuf, load64(td_pre));
        store64(td_kbuf + 8, load64(td_pre + 8));
        store64(td_kbuf + 16, load64(td_pre + 16));
        store64(td_kbuf + 24, load64(td_pre + 24));
        base = 32;
    }
    i = 0;
    while i < plen fuel 64 {
        store8(td_kbuf + base + i, load8(nib + i) + 1);
        i = i + 1;
    }
    return base + plen;
}

fn td_get_node(plen: u64) -> u64 {
    let kl = td_nkey_of(td_path, plen);
    td_n_gets = td_n_gets + 1;
    if tdb_get(td_tt, td_kbuf, kl, td_nbuf) == 0 {
        return 0;
    }
    return 1;
}

// The first stored node strictly under td_path[0..plen): its path is
// written to td_path[plen..m), its value to td_nbuf; returns m, or 0.
fn td_seek_node(plen: u64) -> u64 {
    let kl = td_nkey_of(td_path, plen);
    td_n_seeks = td_n_seeks + 1;
    if tdb_seek(td_tt, td_kbuf, kl) == 0 {
        return 0;
    }
    tdb_key(td_dbk);
    let i = 0;
    while i < kl fuel 128 {
        if load8(td_dbk + i) != load8(td_kbuf + i) {
            return 0;
        }
        i = i + 1;
    }
    let base = kl - plen;
    let m = plen;
    while base + m < 64 fuel 64 {
        let c = load8(td_dbk + base + m);
        if c == 0 {
            break;
        }
        store8(td_path + m, c - 1);
        m = m + 1;
    }
    if m == plen {
        return 0;
    }
    tdb_val(td_nbuf);
    return m;
}

// The mapping p of n bytes grown to m (its contents kept; it may move):
// the new address. An mremap that fails (no memory) exits 94.
fn td_grow(p: u64, n: u64, m: u64) -> u64 {
    let r = syscall6(25, p, n, m, 1, 0, 0);     // mremap, MREMAP_MAYMOVE
    if r > 18446744073709547520 {
        exit(94);
    }
    return r;
}

// The next item of td_trie_root's stream (td_items is td_ibuf here): the
// buffer doubles when full, so no block's root runs out of items.
fn td_item(kind: u64) -> u64 {
    if td_icap < td_ni + 1 {
        td_ibuf = td_grow(td_ibuf, TD_IT * td_icap, 2 * TD_IT * td_icap);
        td_icap = 2 * td_icap;
        td_items = td_ibuf;
    }
    let it = td_items + TD_IT * td_ni;
    td_ni = td_ni + 1;
    store64(it, kind);
    return it;
}

fn td_item_leaf(k: u64, v: u64, vl: u64) -> u64 {
    let it = td_item(1);
    store64(it + 8, 64);
    store64(it + 16, vl);
    let c = td_alloc(vl);
    rlp_copy(c, v, vl);
    store64(it + 24, c);
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(k + i);
        store8(it + 32 + 2 * i, b >> 4);
        store8(it + 33 + 2 * i, b & 15);
        i = i + 1;
    }
    td_n_litems = td_n_litems + 1;
    return 0;
}

fn td_item_hash(rl: u64, h: u64) -> u64 {
    let it = td_item(2);
    store64(it + 8, rl);
    rlp_copy(it + 32, td_path, rl);
    rlp_copy(it + 96, h, 32);
    td_n_hitems = td_n_hitems + 1;
    return 0;
}

// Leaf value of a stored leaf (the cursor's value) at td_tmp.
fn td_db_leaf(k: u64) -> u64 {
    let v = td_nbuf;
    let vl = tdb_val(v);
    let out = td_tmp;
    if td_lt == 1 {
        let pay = td_nbuf + 256;
        let o = 0;
        o = o + rlp_put_uint_be_s(pay, 768, o, v, 8);
        o = o + rlp_put_uint_be_s(pay, 768, o, v + 8, 32);
        o = o + rlp_put_bytes_s(pay, 768, o, v + 40, 32);
        o = o + rlp_put_bytes_s(pay, 768, o, v + 72, 32);
        let p = pay + o;
        if vl == 136 {
            // a config commitment: the leaf's extension item (state_kv.tl)
            store8(p, 0xa1);
            store8(p + 1, 0);
            rlp_copy(p + 2, v + 104, 32);
            p = p + 34;
        }
        let l = mpt_wrap_s(out, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
        td_item_leaf(k, out, l);
        return 0;
    }
    let w = rlp_put_uint_be_s(out, 256, 0, v, vl);
    td_item_leaf(k, out, w);
    return 0;
}

fn td_emit_ov(i: u64) -> u64 {
    let e = td_ovk(i);
    if load64(e + 32) > 0 {
        td_item_leaf(e, load64(e + 40), load64(e + 32));
    }
    return 0;
}

// Is the leaf cursor still under td_pre | td_path[0..plen)? (key to td_dbk)
fn td_dbcur_in(plen: u64) -> u64 {
    tdb_key(td_dbk);
    let base = 0;
    if td_pre != 0 {
        let i = 0;
        while i < 32 fuel 32 {
            if load8(td_dbk + i) != load8(td_pre + i) {
                return 0;
            }
            i = i + 1;
        }
        base = 32;
    }
    if td_cmpk(td_dbk + base, plen) == 1 {
        return 1;
    }
    return 0;
}

// Items for every leaf under td_path[0..plen): the overlay entries
// [olo, ohi) (exactly those whose keys start with td_path[0..plen))
// merged with the stored leaves (usedb = 1, unless the trie is wiped),
// overlay winning.
fn td_emit_leaves(plen: u64, usedb: u64, olo: u64, ohi: u64) -> u64 {
    let i = olo;
    let dbok = 0;
    let base = 0;
    if td_pre != 0 {
        base = 32;
    }
    if usedb == 1 && td_wiped == 0 {
        let j = 0;
        while j < 64 fuel 64 {
            store8(td_kbuf + j, 0);
            j = j + 1;
        }
        if td_pre != 0 {
            rlp_copy(td_kbuf, td_pre, 32);
        }
        j = 0;
        while j < plen fuel 64 {
            let q = td_kbuf + base + j / 2;
            if j % 2 == 0 {
                store8(q, load8(q) | (load8(td_path + j) << 4));
            } else {
                store8(q, load8(q) | load8(td_path + j));
            }
            j = j + 1;
        }
        td_n_seeks = td_n_seeks + 1;
        dbok = tdb_seek(td_lt, td_kbuf, base + 32);
        if dbok == 1 {
            dbok = td_dbcur_in(plen);
        }
    }
    while 1 == 1 fuel 1099511627776 {
        let oin = 0;
        if i < ohi {
            oin = 1;
        }
        if oin == 0 && dbok == 0 {
            break;
        }
        if oin == 1 && dbok == 1 {
            let c = td_cmp32(td_ovk(i), td_dbk + base);
            if c == 0 {
                td_emit_ov(i);
                i = i + 1;
            } else if c == 1 {
                td_emit_ov(i);
                i = i + 1;
                dbok = tdb_next();
                if dbok == 1 {
                    dbok = td_dbcur_in(plen);
                }
            } else {
                td_db_leaf(td_dbk + base);
                dbok = tdb_next();
                if dbok == 1 {
                    dbok = td_dbcur_in(plen);
                }
            }
        } else if oin == 1 {
            td_emit_ov(i);
            i = i + 1;
        } else {
            td_db_leaf(td_dbk + base);
            dbok = tdb_next();
            if dbok == 1 {
                dbok = td_dbcur_in(plen);
            }
        }
    }
    return 0;
}

// Record a delete (op 2) or put (op 1) of a trie node key td_kbuf[0..kl).
fn td_upd(op: u64, kl: u64, v: u64, vl: u64) -> u64 {
    let need = 104 + ((vl + 7) / 8) * 8;
    // a buffer that would overflow doubles first (a node update is at most
    // 104 + 6 + 32 * 17 bytes, far below either initial size)
    if td_pcap < td_pl + need {
        td_puts = td_grow(td_puts, td_pcap, 2 * td_pcap);
        td_pcap = 2 * td_pcap;
    }
    if td_dcap < td_dl + need {
        td_dels = td_grow(td_dels, td_dcap, 2 * td_dcap);
        td_dcap = 2 * td_dcap;
    }
    let b = td_puts;
    let o = td_pl;
    if op == 2 {
        b = td_dels;
        o = td_dl;
    }
    let r = b + o;
    store64(r, td_tt);
    store64(r + 8, kl);
    store64(r + 16, vl);
    store64(r + 24, 0);
    rlp_copy(r + 32, td_kbuf, 64);
    rlp_copy(r + 96, v, vl);
    if op == 2 {
        td_dl = td_dl + need;
        td_n_dels = td_n_dels + 1;
    } else {
        td_pl = td_pl + need;
        td_n_puts = td_n_puts + 1;
    }
    return 0;
}

// Child c's hint and hash from the node copy at s.
fn td_child_hash(s: u64, c: u64) -> u64 {
    let hm = td_u16(s + 4);
    let k = 0;
    let j = 0;
    while j < c fuel 16 {
        if ((hm >> j) & 1) == 1 {
            k = k + 1;
        }
        j = j + 1;
    }
    return s + 38 + 32 * k;
}

fn td_region(plen: u64, hint: u64, hh: u64, olo: u64, ohi: u64) -> u64 {
    if olo >= ohi {
        if hint == TD_EMPTY {
            return 0;
        }
        if hint == TD_BRANCH {
            td_item_hash(plen, hh);
            return 0;
        }
        if hint == TD_NONE {
            td_emit_leaves(plen, 1, olo, olo);
            return 0;
        }
        if td_get_node(plen) == 1 {
            td_item_hash(plen, td_nbuf + 6);
            return 0;
        }
        let rl = td_seek_node(plen);
        if rl > 0 {
            td_item_hash(rl, td_nbuf + 6);
            return 0;
        }
        td_emit_leaves(plen, 1, olo, olo);
        return 0;
    }
    if hint == TD_EMPTY {
        td_emit_leaves(plen, 0, olo, ohi);
        return 0;
    }
    if hint == TD_NONE {
        td_emit_leaves(plen, 1, olo, ohi);
        return 0;
    }
    if hint == TD_BRANCH && td_canary == 1 {
        td_item_hash(plen, hh);
        return 0;
    }
    let s = td_nstk + TD_NS * plen;
    if td_get_node(plen) == 1 {
        td_upd(2, td_nkey_of(td_path, plen), 0, 0);
        rlp_copy(s, td_nbuf, 6 + 32 * 17);
        let sm = td_u16(s);
        let tm = td_u16(s + 2);
        let hm = td_u16(s + 4);
        let c = 0;
        let oi = olo;
        while c < 16 fuel 16 {
            store8(td_path + plen, c);
            // the entries under child c: the sorted range's next run
            // with nibble plen = c
            let oj = oi;
            while oj < ohi fuel 1099511627776 {
                if td_nib(td_ovk(oj), plen) != c {
                    break;
                }
                oj = oj + 1;
            }
            let h = TD_EMPTY;
            if ((sm >> c) & 1) == 1 {
                if ((hm >> c) & 1) == 1 {
                    h = TD_BRANCH;
                } else if ((tm >> c) & 1) == 1 {
                    h = TD_UNK;
                } else {
                    h = TD_NONE;
                }
            }
            td_region(plen + 1, h, td_child_hash(s, c), oi, oj);
            oi = oj;
            c = c + 1;
        }
        return 0;
    }
    if hint == TD_BRANCH {
        exit(92);
    }
    let rl = td_seek_node(plen);
    if rl > 0 {
        rlp_copy(s, td_nbuf + 6, 32);
        // [olo, ohi) all start with td_path[0..plen): those before the
        // branch's path td_path[0..rl), those under it, those after it
        let i = olo;
        while i < ohi fuel 1099511627776 {
            if td_cmpk(td_ovk(i), rl) != 0 {
                break;
            }
            td_emit_ov(i);
            i = i + 1;
        }
        let m = i;
        while m < ohi fuel 1099511627776 {
            if td_cmpk(td_ovk(m), rl) != 1 {
                break;
            }
            m = m + 1;
        }
        td_region(rl, TD_BRANCH, s, i, m);
        i = m;
        while i < ohi fuel 1099511627776 {
            td_emit_ov(i);
            i = i + 1;
        }
        return 0;
    }
    td_emit_leaves(plen, 1, olo, ohi);
    return 0;
}

fn td_inib(i: u64, d: u64) -> u64 {
    return load8(td_items + TD_IT * i + 32 + d);
}

// The branch at depth d over items [lo, hi): its reference (33 bytes) at
// out; records it as a node update.
fn td_branch(lo: u64, hi: u64, d: u64, out: u64) -> u64 {
    if d > 63 {
        exit(96);
    }
    let a = td_bstk + TD_BS * d;
    let sm = 0;
    let tm = 0;
    let hm = 0;
    let i = lo;
    let c = 0;
    while c < 16 fuel 16 {
        let j = i;
        while j < hi fuel 1099511627776 {
            if td_inib(j, d) != c {
                break;
            }
            j = j + 1;
        }
        let rl = 0;
        if j > i {
            rl = td_build(i, j, d + 1, a + 40 * c);
            sm = sm | (1 << c);
            if td_bt == 1 {
                tm = tm | (1 << c);
            }
            if td_bk == 3 && rl == 33 {
                hm = hm | (1 << c);
            }
        }
        store64(a + 640 + 8 * c, rl);
        i = j;
        c = c + 1;
    }
    let pay = a + 768;
    let p = pay;
    c = 0;
    while c < 16 fuel 16 {
        let rl = load64(a + 640 + 8 * c);
        if rl == 0 {
            store8(p, 0x80);
            p = p + 1;
        } else {
            rlp_copy(p, a + 40 * c, rl);
            p = p + rl;
        }
        c = c + 1;
    }
    store8(p, 0x80);
    p = p + 1;
    let enc = a + 1320;
    let el = mpt_wrap_s(enc, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
    if el < 32 {
        exit(90);
    }
    store8(out, 0xa0);
    st_keccak256(enc, el, out + 1);
    // the node update: masks, own hash, child hashes
    let v = pay;
    td_set16(v, sm);
    td_set16(v + 2, tm);
    td_set16(v + 4, hm);
    rlp_copy(v + 6, out + 1, 32);
    let vl = 38;
    c = 0;
    while c < 16 fuel 16 {
        if ((hm >> c) & 1) == 1 {
            rlp_copy(v + vl, a + 40 * c + 1, 32);
            vl = vl + 32;
        }
        c = c + 1;
    }
    let kl = td_nkey_of(td_items + TD_IT * lo + 32, d);
    td_upd(1, kl, v, vl);
    td_bk = 3;
    td_bt = 1;
    return 33;
}

// The node for items [lo, hi), which share their first d nibbles: its
// reference at out (returns its length); td_bk its kind (1 leaf, 2
// extension, 3 branch), td_bt whether its subtree holds a stored branch.
fn td_build(lo: u64, hi: u64, d: u64, out: u64) -> u64 {
    let x = td_xstk + TD_XS * d;
    let pay = x;
    let enc = x + 256;
    let cref = x + 560;
    if hi - lo == 1 {
        let it = td_items + TD_IT * lo;
        let nl = load64(it + 8);
        if load64(it) == 1 {
            let p = pay;
            p = p + mm_hp(pay, 256, p - pay, it + 32 + d, 64 - d, 1);
            p = p + rlp_put_bytes_s(pay, 256, p - pay, load64(it + 24), load64(it + 16));
            let el = mpt_wrap_s(enc, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
            td_bk = 1;
            td_bt = 0;
            return mpt_ref(out, enc, el);
        }
        if nl == d {
            store8(out, 0xa0);
            rlp_copy(out + 1, it + 96, 32);
            td_bk = 3;
            td_bt = 1;
            return 33;
        }
        store8(cref, 0xa0);
        rlp_copy(cref + 1, it + 96, 32);
        let p = pay;
        p = p + mm_hp(pay, 256, p - pay, it + 32 + d, nl - d, 0);
        p = p + rlp_copy(p, cref, 33);
        let el = mpt_wrap_s(enc, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
        td_bk = 2;
        td_bt = 1;
        return mpt_ref(out, enc, el);
    }
    let a = td_items + TD_IT * lo + 32;
    let b = td_items + TD_IT * (hi - 1) + 32;
    let ml = load64(td_items + TD_IT * lo + 8);
    let mb = load64(td_items + TD_IT * (hi - 1) + 8);
    if mb < ml {
        ml = mb;
    }
    let l = d;
    while l < ml fuel 64 {
        if load8(a + l) != load8(b + l) {
            break;
        }
        l = l + 1;
    }
    if l == d {
        return td_branch(lo, hi, d, out);
    }
    td_branch(lo, hi, l, cref);
    let p = pay;
    p = p + mm_hp(pay, 256, p - pay, a + d, l - d, 0);
    p = p + rlp_copy(p, cref, 33);
    let el = mpt_wrap_s(enc, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
    td_bk = 2;
    td_bt = 1;
    return mpt_ref(out, enc, el);
}

// Sort n overlay entry pointers at ov by their 32-byte keys (a stable
// merge sort), then drop all but the last entry of each key (the latest
// write wins); returns the new count.
fn td_sort(ov: u64, n: u64) -> u64 {
    if n < 2 {
        return n;
    }
    td_init();
    let save = td_sp;
    let t = td_alloc(8 * n);
    let w = 1;
    let src = ov;
    let dst = t;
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
                if j >= hi || (i < mid && td_cmp32(load64(src + 8 * i), load64(src + 8 * j)) != 2) {
                    store64(dst + 8 * k, load64(src + 8 * i));
                    i = i + 1;
                } else {
                    store64(dst + 8 * k, load64(src + 8 * j));
                    j = j + 1;
                }
                k = k + 1;
            }
            lo = hi;
        }
        let tt = src;
        src = dst;
        dst = tt;
        w = 2 * w;
    }
    let m = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let e = load64(src + 8 * i);
        if i + 1 < n {
            if td_cmp32(e, load64(src + 8 * (i + 1))) == 1 {
                i = i + 1;
                continue;
            }
        }
        store64(ov + 8 * m, e);
        m = m + 1;
        i = i + 1;
    }
    td_sp = save;
    return m;
}

// Root of one trie (tables tt / lt, key prefix pre: the hashed address of
// a storage trie, 0 for the account trie) after the sorted overlay ov[0..n)
// (pointers to entries: key 32, vlen at +32, value address at +40).
// wiped = 1: the stored leaves and nodes are ignored (the caller deletes
// them with td_wipe). Appends node updates for td_stage.
fn td_trie_root(tt: u64, lt: u64, pre: u64, ov: u64, n: u64, wiped: u64, out32: u64) -> u64 {
    td_init();
    td_tt = tt;
    td_lt = lt;
    td_pre = pre;
    td_ov = ov;
    td_on = n;
    td_wiped = wiped;
    td_ni = 0;
    let save = td_sp;
    td_n_roots = td_n_roots + 1;
    if wiped == 1 {
        td_emit_leaves(0, 0, 0, n);
    } else {
        td_region(0, TD_UNK, 0, 0, n);
    }
    if td_ni == 0 {
        rlp_copy(out32, td_eroot, 32);
    } else {
        let ref = td_tmp + 64;
        let rl = td_build(0, td_ni, 0, ref);
        if rl == 33 {
            rlp_copy(out32, ref + 1, 32);
        } else {
            st_keccak256(ref, rl, out32);
        }
    }
    td_sp = save;
    return 0;
}

// Stage deletes of every stored leaf and node of the storage trie of
// hashed address hk32 (a wiped account).
fn td_wipe(hk32: u64) -> u64 {
    td_init();
    let t = 2;
    while t <= 4 fuel 3 {
        let k = td_kbuf;
        let i = 0;
        while i < 64 fuel 64 {
            store8(k + i, 0);
            i = i + 1;
        }
        rlp_copy(k, hk32, 32);
        // collect first: staging does not move the cursor, but keep the
        // keys apart from td_kbuf
        let ok = tdb_seek(t, k, 32);
        while ok == 1 fuel 1099511627776 {
            let kl = tdb_key(td_dbk);
            if td_cmp32(td_dbk, hk32) != 1 {
                break;
            }
            tdb_del(t, td_dbk, kl);
            ok = tdb_next();
        }
        t = t + 2;
    }
    return 0;
}

@total fn td_mix(h: u64) -> u64 {
    let z = wmul(h ^ (h >> 31), 0x7FB5D329728EA185);
    z = wmul(z ^ (z >> 27), 0x81DADEF4BC2DD44D);
    return z ^ (z >> 33);
}

// Hash of a node update record's (table, key length, key).
fn td_rhash(r: u64) -> u64 {
    let h = td_mix(load64(r) ^ (load64(r + 8) << 8));
    let i = 0;
    while i < 64 fuel 8 {
        h = td_mix(h ^ load64(r + 32 + i));
        i = i + 8;
    }
    return h;
}

// 1 when records a and b name the same node (table, length, key).
fn td_rsame(a: u64, b: u64) -> u64 {
    if load64(a) != load64(b) || load64(a + 8) != load64(b + 8) {
        return 0;
    }
    let i = 0;
    while i < 64 fuel 8 {
        if load64(a + 32 + i) != load64(b + 32 + i) {
            return 0;
        }
        i = i + 8;
    }
    return 1;
}

// Stage the pending node updates: deletes first, then puts. A delete of a
// node that is put again (a changed branch rebuilt at the same path, the
// common case) is left out: the put replaces it, so the batch, the log and
// the tree each do one operation instead of two.
fn td_stage() -> u64 {
    td_init();
    if td_canary == 2 {
        td_dl = 0;
    }
    if td_canary == 4 {
        td_dl = 0;
        td_pl = 0;
    }
    let save = td_sp;
    let np = 0;
    let o = 0;
    while o < td_pl fuel 1099511627776 {
        np = np + 1;
        o = o + 104 + ((load64(td_puts + o + 16) + 7) / 8) * 8;
    }
    let cap = 16;
    while cap < 2 * np fuel 64 {
        cap = 2 * cap;
    }
    let tab = td_alloc(8 * cap);
    let z = 0;
    while z < cap fuel 1099511627776 {
        store64(tab + 8 * z, 0);
        z = z + 1;
    }
    o = 0;
    while o < td_pl fuel 1099511627776 {
        let r = td_puts + o;
        let j = td_rhash(r) & (cap - 1);
        while load64(tab + 8 * j) != 0 fuel 1099511627776 {
            j = (j + 1) & (cap - 1);
        }
        store64(tab + 8 * j, r);
        o = o + 104 + ((load64(r + 16) + 7) / 8) * 8;
    }
    o = 0;
    while o < td_dl fuel 1099511627776 {
        let r = td_dels + o;
        let j = td_rhash(r) & (cap - 1);
        let put = 0;
        while load64(tab + 8 * j) != 0 fuel 1099511627776 {
            if td_rsame(load64(tab + 8 * j), r) == 1 {
                put = 1;
                break;
            }
            j = (j + 1) & (cap - 1);
        }
        if put == 0 {
            tdb_del(load64(r), r + 32, load64(r + 8));
        } else {
            td_n_dels_saved = td_n_dels_saved + 1;
        }
        o = o + 104;
    }
    td_sp = save;
    o = 0;
    while o < td_pl fuel 1099511627776 {
        let r = td_puts + o;
        let vl = load64(r + 16);
        tdb_put(load64(r), r + 32, load64(r + 8), r + 96, vl);
        o = o + 104 + ((vl + 7) / 8) * 8;
    }
    td_dl = 0;
    td_pl = 0;
    return 0;
}

// --- full recompute from the stored leaves (the DST's cross-check) ----------

var td_fbad: u64;    // accounts whose stored storage root is wrong
var td_vbad: u64;    // stored trie node problems (td_verify_trie, orphans)
var td_vnb: u64;     // nodes the last td_verify_trie expected
var td_vnl: u64;     // leaves it saw

// Rebuild every branch node of one trie from its stored leaves alone and
// compare with the stored nodes: each must be stored with exactly that
// value, and the trie (prefix pre) must hold no other node. Returns the
// number of problems.
fn td_verify_trie(tt: u64, lt: u64, pre: u64) -> u64 {
    let pl0 = td_pl;
    let save = td_sp;
    td_tt = tt;
    td_lt = lt;
    td_pre = pre;
    td_on = 0;
    td_wiped = 0;
    td_ni = 0;
    td_emit_leaves(0, 1, 0, td_on);
    td_vnl = td_ni;
    if td_ni > 0 {
        td_build(0, td_ni, 0, td_tmp + 64);
    }
    let bad = 0;
    let nb = 0;
    let o = pl0;
    while o < td_pl fuel 1099511627776 {
        let r = td_puts + o;
        let vl = load64(r + 16);
        nb = nb + 1;
        let g = tdb_get(tt, r + 32, load64(r + 8), td_nbuf);
        if g != vl + 1 {
            bad = bad + 1;
        } else {
            let i = 0;
            while i < vl fuel 1024 {
                if load8(td_nbuf + i) != load8(r + 96 + i) {
                    bad = bad + 1;
                    break;
                }
                i = i + 1;
            }
        }
        o = o + 104 + ((vl + 7) / 8) * 8;
    }
    td_pl = pl0;
    td_sp = save;
    td_n_puts = td_n_puts - nb;
    let base = 0;
    let i = 0;
    while i < 64 fuel 64 {
        store8(td_kbuf + i, 0);
        i = i + 1;
    }
    if pre != 0 {
        rlp_copy(td_kbuf, pre, 32);
        base = 32;
    }
    let cnt = 0;
    let ok = tdb_seek(tt, td_kbuf, base);
    while ok == 1 fuel 1099511627776 {
        tdb_key(td_dbk);
        if pre != 0 {
            if td_cmp32(td_dbk, pre) != 1 {
                break;
            }
        }
        cnt = cnt + 1;
        ok = tdb_next();
    }
    if cnt != nb {
        bad = bad + 1;
    }
    td_vnb = nb;
    return bad;
}

fn td_count(t: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        store8(td_kbuf + i, 0);
        i = i + 1;
    }
    let n = 0;
    let ok = tdb_seek(t, td_kbuf, 0);
    while ok == 1 fuel 1099511627776 {
        n = n + 1;
        ok = tdb_next();
    }
    return n;
}

// Root of every committed leaf of tables 1 and 2 from scratch (mpt.tl),
// ignoring the stored trie nodes; td_fbad counts accounts whose stored
// storage root differs from their recomputed one.
fn td_full_root(out32: u64) -> u64 {
    td_init();
    td_fbad = 0;
    td_vbad = 0;
    let sl = 0;
    let sn = 0;
    let save = td_sp;
    let n = 0;
    let z = td_tmp + 128;
    let i = 0;
    while i < 64 fuel 64 {
        store8(z + i, 0);
        i = i + 1;
    }
    let ok = tdb_seek(1, z, 32);
    let first = td_sp;
    while ok == 1 fuel 1099511627776 {
        let e = td_alloc(176);
        tdb_key(td_dbk);
        rlp_copy(e, td_dbk, 32);
        store64(e + 168, tdb_val(e + 32));
        n = n + 1;
        ok = tdb_next();
    }
    let m = mpt_mark();
    let pay = td_nbuf;
    let acc = td_nbuf + 512;
    let sroot = td_tmp + 192;
    i = 0;
    while i < n fuel 1099511627776 {
        let e = first + 176 * i;
        let sm = mpt_mark();
        let k = td_kbuf;
        let j = 0;
        while j < 64 fuel 64 {
            store8(k + j, 0);
            j = j + 1;
        }
        rlp_copy(k, e, 32);
        let sok = tdb_seek(2, k, 32);
        while sok == 1 fuel 1099511627776 {
            tdb_key(td_dbk);
            if td_cmp32(td_dbk, e) != 1 {
                break;
            }
            let vl = tdb_val(td_tmp);
            let w = rlp_put_uint_be_s(td_tmp, 256, 64, td_tmp, vl);
            mpt_put(td_dbk + 32, 32, td_tmp + 64, w);
            sok = tdb_next();
        }
        mpt_root(sm, sroot);
        mpt_truncate(sm);
        if td_cmp32(sroot, e + 72) != 1 {
            td_fbad = td_fbad + 1;
        }
        td_vbad = td_vbad + td_verify_trie(4, 2, e);
        sl = sl + td_vnl;
        sn = sn + td_vnb;
        let o = 0;
        o = o + rlp_put_uint_be_s(pay, 512, o, e + 32, 8);
        o = o + rlp_put_uint_be_s(pay, 512, o, e + 40, 32);
        o = o + rlp_put_bytes_s(pay, 512, o, sroot, 32);
        o = o + rlp_put_bytes_s(pay, 512, o, e + 104, 32);
        let p = pay + o;
        if load64(e + 168) == 136 {
            // a TIP-1108 config commitment (state_kv.tl's 136-byte value):
            // the leaf's extension item 0x00 || commitment
            store8(p, 0xa1);
            store8(p + 1, 0);
            rlp_copy(p + 2, e + 136, 32);
            p = p + 34;
        }
        let l = mpt_wrap_s(acc, rlp_hlen(p - pay) + (p - pay), 0, pay, p - pay);
        mpt_put(e, 32, acc, l);
        i = i + 1;
    }
    mpt_root(m, out32);
    mpt_truncate(m);
    td_vbad = td_vbad + td_verify_trie(3, 1, 0);
    if td_count(2) != sl || td_count(4) != sn {
        td_vbad = td_vbad + 1;
    }
    td_sp = save;
    return n;
}

// ---- streaming builder (eng.tl's sort-based import) --------------------
//
// One trie built from its leaves in ascending key order with a bounded
// stack: td_sb_begin, td_sb_add per leaf, td_sb_end for the root. When a
// new key leaves the subtree of the previous one at nibble c, every item
// under the previous key's first c + 1 nibbles is complete: two or more of
// them are folded (td_branch at their common prefix l, which stages the
// branch and every branch under it as node updates in td_puts) into one
// hash item at l, which td_build treats as the stored branch it is. Items
// on the stack share strictly fewer nibbles with each next one, at most
// 16 a depth, so TD_SBN bounds it. The nodes and the root are those
// td_trie_root builds from the same leaves (wiped), in post-order; the
// caller drains td_puts (td_pl) after each call. Two builders (id 0, 1)
// keep their own stacks: storage tries nest inside the account trie.
const TD_SBN = 2048;
const TD_SBV = 256;
var td_sb_it: u64;    // per id: TD_SBN items
var td_sb_val: u64;   // per id: TD_SBN values of TD_SBV bytes
var td_sb_n: u64;     // per id: items
var td_sb_last: u64;  // per id: last key (32)
var td_sb_pre: u64;   // per id: prefix (32)
var td_sb_hp: u64;    // per id: 1 when it has a prefix
var td_sb_tt: u64;    // per id: node table

fn td_sb_ld(a: u64, id: u64) -> u64 {
    return load64(a + id * 8);
}

fn td_sb_use(id: u64) -> u64 {
    td_items = td_sb_it + id * TD_SBN * TD_IT;
    td_tt = td_sb_ld(td_sb_tt, id);
    td_pre = 0;
    if td_sb_ld(td_sb_hp, id) == 1 {
        td_pre = td_sb_pre + id * 32;
    }
    return 0;
}

// Builder id starts a trie whose nodes go to table tt under prefix pre
// (32 bytes, or 0).
fn td_sb_done() -> u64 {
    td_items = td_ibuf;
    td_pre = 0;
    return 0;
}

fn td_sb_begin(id: u64, tt: u64, pre: u64) -> u64 {
    td_init();
    if id > 1 {
        exit(97);
    }
    if td_sb_it == 0 {
        td_sb_it = arena_alloc(2 * TD_SBN * TD_IT);
        td_sb_val = arena_alloc(2 * TD_SBN * TD_SBV);
        td_sb_n = arena_alloc(16);
        td_sb_last = arena_alloc(64);
        td_sb_pre = arena_alloc(64);
        td_sb_hp = arena_alloc(16);
        td_sb_tt = arena_alloc(16);
    }
    store64(td_sb_n + id * 8, 0);
    store64(td_sb_tt + id * 8, tt);
    store64(td_sb_hp + id * 8, 0);
    if pre != 0 {
        rlp_copy(td_sb_pre + id * 32, pre, 32);
        store64(td_sb_hp + id * 8, 1);
    }
    return 0;
}

// Folds the items of builder id (selected) under the last key's first
// d nibbles into one hash item, when there are two or more.
fn td_sb_fold(id: u64, d: u64) -> u64 {
    let n = td_sb_ld(td_sb_n, id);
    let last = td_sb_last + id * 32;
    let j = n;
    while j > 0 fuel 2049 {
        let it = td_items + TD_IT * (j - 1);
        if load64(it + 8) < d {
            break;
        }
        let same = 1;
        let i = 0;
        while i < d fuel 65 {
            if load8(it + 32 + i) != td_nib(last, i) {
                same = 0;
                break;
            }
            i = i + 1;
        }
        if same == 0 {
            break;
        }
        j = j - 1;
    }
    if n - j < 2 {
        return 0;
    }
    let a = td_items + TD_IT * j + 32;
    let b = td_items + TD_IT * (n - 1) + 32;
    let ml = load64(td_items + TD_IT * j + 8);
    let mb = load64(td_items + TD_IT * (n - 1) + 8);
    if mb < ml {
        ml = mb;
    }
    let l = d;
    while l < ml fuel 65 {
        if load8(a + l) != load8(b + l) {
            break;
        }
        l = l + 1;
    }
    let ref = td_tmp + 128;
    td_branch(j, n, l, ref);
    let it = td_items + TD_IT * j;
    store64(it, 2);
    store64(it + 8, l);
    store64(it + 16, 0);
    rlp_copy(it + 96, ref + 1, 32);
    store64(td_sb_n + id * 8, j + 1);
    td_n_hitems = td_n_hitems + 1;
    return 0;
}

// Leaf (k 32 bytes, value v of vl <= TD_SBV bytes) after every earlier one.
fn td_sb_add(id: u64, k: u64, v: u64, vl: u64) -> u64 {
    if vl > TD_SBV {
        exit(97);
    }
    td_sb_use(id);
    let n = td_sb_ld(td_sb_n, id);
    let last = td_sb_last + id * 32;
    if n > 0 {
        if td_cmp32(last, k) != 0 {
            exit(98);
        }
        let c = 0;
        while c < 64 fuel 65 {
            if td_nib(last, c) != td_nib(k, c) {
                break;
            }
            c = c + 1;
        }
        td_sb_fold(id, c + 1);
        n = td_sb_ld(td_sb_n, id);
    }
    if n >= TD_SBN {
        exit(94);
    }
    let it = td_items + TD_IT * n;
    let vp = td_sb_val + (id * TD_SBN + n) * TD_SBV;
    rlp_copy(vp, v, vl);
    store64(it, 1);
    store64(it + 8, 64);
    store64(it + 16, vl);
    store64(it + 24, vp);
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(k + i);
        store8(it + 32 + 2 * i, b >> 4);
        store8(it + 33 + 2 * i, b & 15);
        i = i + 1;
    }
    store64(td_sb_n + id * 8, n + 1);
    rlp_copy(last, k, 32);
    td_n_litems = td_n_litems + 1;
    td_sb_done();
    return 0;
}

// The root of builder id's trie to out32; its last nodes go to td_puts.
fn td_sb_end(id: u64, out32: u64) -> u64 {
    td_sb_use(id);
    let n = td_sb_ld(td_sb_n, id);
    if n == 0 {
        rlp_copy(out32, td_eroot, 32);
        td_sb_done();
        return 0;
    }
    let ref = td_tmp + 128;
    let rl = td_build(0, n, 0, ref);
    if rl == 33 {
        rlp_copy(out32, ref + 1, 32);
    } else {
        st_keccak256(ref, rl, out32);
    }
    store64(td_sb_n + id * 8, 0);
    td_n_roots = td_n_roots + 1;
    td_sb_done();
    return 0;
}

var td_sb_ent: u64;

// Moves the staged node puts (td_puts) into sorters x3 (table 3) and x4
// (table 4) as kv entries: 0, or x + 1 for a sorter without room for its
// share (nothing moved; the caller spills it and calls again).
fn td_sb_drain(x3: u64, x4: u64) -> u64 {
    let b3 = 0;
    let n3 = 0;
    let b4 = 0;
    let n4 = 0;
    let o = 0;
    while o < td_pl fuel 1099511627776 {
        let r = td_puts + o;
        let vl = load64(r + 16);
        let sz = 16 + kv_round(load64(r + 8), 8) + kv_round(vl, 8);
        if load64(r) == 3 {
            b3 = b3 + sz;
            n3 = n3 + 1;
        } else {
            b4 = b4 + sz;
            n4 = n4 + 1;
        }
        o = o + 104 + ((vl + 7) / 8) * 8;
    }
    if n3 > 0 && kv_xs_roomn(x3, b3, n3) == 0 {
        return x3 + 1;
    }
    if n4 > 0 && kv_xs_roomn(x4, b4, n4) == 0 {
        return x4 + 1;
    }
    if td_sb_ent == 0 {
        td_sb_ent = arena_alloc(16 + KV_KMAX + KV_VMAX + 16);
    }
    o = 0;
    while o < td_pl fuel 1099511627776 {
        let r = td_puts + o;
        let kl = load64(r + 8);
        let vl = load64(r + 16);
        if kl > KV_KMAX || vl > KV_VMAX {
            exit(97);
        }
        let e = td_sb_ent;
        store64(e, load64(r));
        store64(e + 8, kl | (vl << 8));
        sd_zero(e + 16, KV_KMAX + KV_VMAX + 8);
        kv_mkw(e + 16, r + 32, kl);
        sd_copy(e + 16 + kv_round(kl, 8), r + 96, vl);
        if load64(r) == 3 {
            kv_xs_add(x3, e);
        } else {
            kv_xs_add(x4, e);
        }
        o = o + 104 + ((vl + 7) / 8) * 8;
    }
    td_pl = 0;
    return 0;
}

@legacy;
