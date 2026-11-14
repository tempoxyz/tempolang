// An in-memory Merkle Patricia Trie with in-place insert and delete and
// cached child references (the incremental shape a node keeps between
// blocks), in tl0. Prefix mm_. Needs crypto/keccak.tl, crypto/keccak_f.tl,
// rlp.tl and mpt.tl (for mpt_wrap and the scratch stack) before it.
// mm_init() once at startup maps the node pool; mm_reset() (no allocation)
// empties it and may run any time after.
//
// Nodes are 32-word blocks in a pool (mm_reset() frees all of them):
//   0 type (MM_LEAF, MM_EXT, MM_BRANCH)   1 path nibbles   2 path addr
//   3 value addr   4 value len   5 ext child   6..21 branch children
//   22 dirty   23 ref len   24.. ref bytes (up to 33, the cached reference)
// Keys are nibble arrays (one nibble per byte). Every node on the path of
// an insert or delete is marked dirty; mm_root re-encodes only dirty nodes.
// Deletes keep the trie canonical: no branch with fewer than two members,
// no extension pointing at a leaf or extension.

const MM_LEAF = 1;
const MM_EXT = 2;
const MM_BRANCH = 3;
// 8 GiB reserved (only touched pages cost memory): mainnet's state outgrew
// 256 MiB near block 9,897,000, where state_root's compaction stopped
// freeing enough and mm_alloc ran out (exit 80).
const MM_POOL = 8589934592;

var mm_pool: u64;
var mm_pp: u64;
var mm_root_node: u64;

fn mm_alloc(n: u64) -> u64 {
    let p = mm_pp;
    let n8 = (n + 7) / 8 * 8;
    if mm_pp + n8 > mm_pool + MM_POOL {
        exit(80);
    }
    mm_pp = mm_pp + n8;
    return p;
}

// Startup only: maps the node pool once (a second call is a no-op).
fn mm_init() -> u64 {
    if mm_pool == 0 {
        mm_pool = mmap(MM_POOL);
    }
    mm_pp = mm_pool;
    mm_root_node = 0;
    return 0;
}

// Frees every node; never allocates (exit 81 before mm_init).
fn mm_reset() -> u64 {
    if mm_pool == 0 {
        exit(81);
    }
    mm_pp = mm_pool;
    mm_root_node = 0;
    return 0;
}

fn mm_w(n: u64, i: u64) -> u64 {
    return load64(n + 8 * i);
}

fn mm_set(n: u64, i: u64, v: u64) -> u64 {
    store64(n + 8 * i, v);
    return 0;
}

fn mm_node(t: u64) -> u64 {
    let n = mm_alloc(256);
    let i = 0;
    while i < 32 fuel 32 {
        mm_set(n, i, 0);
        i = i + 1;
    }
    mm_set(n, 0, t);
    mm_set(n, 22, 1);
    return n;
}

// Copy nibbles a[0..n) (and optionally a prefix nibble pre < 16 first).
fn mm_path(n: u64, pre: u64, a: u64, len: u64) -> u64 {
    let extra = 0;
    if pre < 16 {
        extra = 1;
    }
    let p = mm_alloc(len + extra + 1);
    if extra == 1 {
        store8(p, pre);
    }
    rlp_copy(p + extra, a, len);
    mm_set(n, 1, len + extra);
    mm_set(n, 2, p);
    return 0;
}

fn mm_leaf(pre: u64, a: u64, len: u64, v: u64, vl: u64) -> u64 {
    let n = mm_node(MM_LEAF);
    mm_path(n, pre, a, len);
    let vp = mm_alloc(vl + 1);
    rlp_copy(vp, v, vl);
    mm_set(n, 3, vp);
    mm_set(n, 4, vl);
    return n;
}

fn mm_ext(pre: u64, a: u64, len: u64, child: u64) -> u64 {
    let n = mm_node(MM_EXT);
    mm_path(n, pre, a, len);
    mm_set(n, 5, child);
    return n;
}

fn mm_common(a: u64, al: u64, b: u64, bl: u64) -> u64 {
    let c = 0;
    while c < al && c < bl fuel 1099511627776 {
        if load8(a + c) != load8(b + c) {
            break;
        }
        c = c + 1;
    }
    return c;
}

// Insert key k[d..kl) -> value into the subtrie n; returns the new subtrie.
fn mm_ins(n: u64, k: u64, kl: u64, d: u64, v: u64, vl: u64) -> u64 {
    if n == 0 {
        return mm_leaf(16, k + d, kl - d, v, vl);
    }
    let t = mm_w(n, 0);
    mm_set(n, 22, 1);
    if t == MM_BRANCH {
        if d == kl {
            let vp = mm_alloc(vl + 1);
            rlp_copy(vp, v, vl);
            mm_set(n, 3, vp);
            mm_set(n, 4, vl);
            return n;
        }
        let nb = load8(k + d);
        mm_set(n, 6 + nb, mm_ins(mm_w(n, 6 + nb), k, kl, d + 1, v, vl));
        return n;
    }
    let p = mm_w(n, 2);
    let pl = mm_w(n, 1);
    let c = mm_common(p, pl, k + d, kl - d);
    if t == MM_LEAF && c == pl && c == kl - d {
        let vp = mm_alloc(vl + 1);
        rlp_copy(vp, v, vl);
        mm_set(n, 3, vp);
        mm_set(n, 4, vl);
        return n;
    }
    if t == MM_EXT && c == pl {
        mm_set(n, 5, mm_ins(mm_w(n, 5), k, kl, d + c, v, vl));
        return n;
    }
    // split at c into a branch
    let b = mm_node(MM_BRANCH);
    if t == MM_LEAF {
        if pl == c {
            mm_set(b, 3, mm_w(n, 3));
            mm_set(b, 4, mm_w(n, 4));
        } else {
            mm_set(b, 6 + load8(p + c), mm_leaf(16, p + c + 1, pl - c - 1, mm_w(n, 3), mm_w(n, 4)));
        }
    } else {
        // extension: pl > c
        if pl - c == 1 {
            mm_set(b, 6 + load8(p + c), mm_w(n, 5));
        } else {
            mm_set(b, 6 + load8(p + c), mm_ext(16, p + c + 1, pl - c - 1, mm_w(n, 5)));
        }
    }
    b = mm_ins(b, k, kl, d + c, v, vl);
    if c > 0 {
        return mm_ext(16, p, c, b);
    }
    return b;
}

// Merge nibble prefix (pre < 16 or none) + path a[0..al) onto child c.
fn mm_join(pre: u64, a: u64, al: u64, c: u64) -> u64 {
    let ct = mm_w(c, 0);
    let save = mpt_sp;
    let buf = mpt_alloc(al + mm_w(c, 1) + 2);
    let o = 0;
    if pre < 16 {
        store8(buf, pre);
        o = 1;
    }
    rlp_copy(buf + o, a, al);
    o = o + al;
    let r = 0;
    if ct == MM_LEAF {
        rlp_copy(buf + o, mm_w(c, 2), mm_w(c, 1));
        r = mm_leaf(16, buf, o + mm_w(c, 1), mm_w(c, 3), mm_w(c, 4));
    } else if ct == MM_EXT {
        rlp_copy(buf + o, mm_w(c, 2), mm_w(c, 1));
        r = mm_ext(16, buf, o + mm_w(c, 1), mm_w(c, 5));
    } else {
        r = mm_ext(16, buf, o, c);
    }
    mpt_sp = save;
    return r;
}

fn mm_del(n: u64, k: u64, kl: u64, d: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let t = mm_w(n, 0);
    mm_set(n, 22, 1);
    if t == MM_LEAF {
        let p = mm_w(n, 2);
        let pl = mm_w(n, 1);
        if pl == kl - d && mm_common(p, pl, k + d, kl - d) == pl {
            return 0;
        }
        return n;
    }
    if t == MM_EXT {
        let p = mm_w(n, 2);
        let pl = mm_w(n, 1);
        if mm_common(p, pl, k + d, kl - d) != pl {
            return n;
        }
        let c = mm_del(mm_w(n, 5), k, kl, d + pl);
        if c == 0 {
            return 0;
        }
        if mm_w(c, 0) == MM_BRANCH {
            mm_set(n, 5, c);
            return n;
        }
        return mm_join(16, p, pl, c);
    }
    if d == kl {
        mm_set(n, 4, 0);
    } else {
        let nb = load8(k + d);
        mm_set(n, 6 + nb, mm_del(mm_w(n, 6 + nb), k, kl, d + 1));
    }
    let cnt = 0;
    let last = 0;
    let i = 0;
    while i < 16 fuel 16 {
        if mm_w(n, 6 + i) != 0 {
            cnt = cnt + 1;
            last = i;
        }
        i = i + 1;
    }
    let hv = 0;
    if mm_w(n, 4) > 0 {
        hv = 1;
    }
    if cnt == 0 && hv == 0 {
        return 0;
    }
    if cnt == 0 {
        return mm_leaf(16, 0, 0, mm_w(n, 3), mm_w(n, 4));
    }
    if cnt == 1 && hv == 0 {
        return mm_join(last, 0, 0, mm_w(n, 6 + last));
    }
    return n;
}

// RLP string of the hex-prefix encoding of nibbles a[0..n).
fn mm_hp(out: u64, a: u64, n: u64, leaf: u64) -> u64 {
    let save = mpt_sp;
    let hp = mpt_alloc(n / 2 + 2);
    let flag = 0;
    if leaf == 1 {
        flag = 2;
    }
    let i = 0;
    let o = 1;
    if n % 2 == 1 {
        store8(hp, ((flag + 1) << 4) | load8(a));
        i = 1;
    } else {
        store8(hp, flag << 4);
    }
    while i < n fuel 1099511627776 {
        store8(hp + o, (load8(a + i) << 4) | load8(a + i + 1));
        o = o + 1;
        i = i + 2;
    }
    let w = rlp_put_bytes(out, hp, o);
    mpt_sp = save;
    return w;
}

// An upper bound on node n's encoding: 16 references of 33 bytes, its
// value and path, and headers. Independent of mpt_node_max.
fn mm_bound(n: u64) -> u64 {
    return 640 + mm_w(n, 4) + mm_w(n, 1);
}

// Encode node n at out (which must hold mm_bound(n) bytes).
fn mm_enc(n: u64, out: u64) -> u64 {
    let save = mpt_sp;
    let pay = mpt_alloc(mm_bound(n));
    let p = pay;
    let t = mm_w(n, 0);
    if t == MM_LEAF {
        p = p + mm_hp(p, mm_w(n, 2), mm_w(n, 1), 1);
        p = p + rlp_put_bytes(p, mm_w(n, 3), mm_w(n, 4));
    } else if t == MM_EXT {
        p = p + mm_hp(p, mm_w(n, 2), mm_w(n, 1), 0);
        p = p + mm_ref(p, mm_w(n, 5));
    } else {
        let i = 0;
        while i < 16 fuel 16 {
            let c = mm_w(n, 6 + i);
            if c == 0 {
                store8(p, 0x80);
                p = p + 1;
            } else {
                p = p + mm_ref(p, c);
            }
            i = i + 1;
        }
        if mm_w(n, 4) > 0 {
            p = p + rlp_put_bytes(p, mm_w(n, 3), mm_w(n, 4));
        } else {
            store8(p, 0x80);
            p = p + 1;
        }
    }
    let w = mpt_wrap(out, pay, p - pay);
    mpt_sp = save;
    return w;
}

// The reference to child n written at out, from its cache unless dirty.
fn mm_ref(out: u64, n: u64) -> u64 {
    if mm_w(n, 22) == 1 {
        let save = mpt_sp;
        let e = mpt_alloc(mm_bound(n));
        let el = mm_enc(n, e);
        let rl = mpt_ref(n + 8 * 24, e, el);
        mm_set(n, 23, rl);
        mm_set(n, 22, 0);
        mpt_sp = save;
    }
    return rlp_copy(out, n + 8 * 24, mm_w(n, 23));
}

fn mm_put(k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    if vl == 0 {
        mm_root_node = mm_del(mm_root_node, k, kl, 0);
    } else {
        mm_root_node = mm_ins(mm_root_node, k, kl, 0, v, vl);
    }
    return 0;
}

// Root hash into out[0..32): the dirty nodes are flushed (mm_flush_run),
// then the root's cached reference gives the hash.
fn mm_root(out: u64) -> u64 {
    return mm_root_at(mm_root_node, out);
}

// The same for the trie at node n.
fn mm_root_at(n: u64, out: u64) -> u64 {
    if n != 0 && mm_w(n, 22) == 1 {
        mm_flush_begin();
        mm_flush_add(n);
        mm_flush_run();
    }
    return mm_root_of(n, out);
}


// --- batched flush of dirty nodes -------------------------------------------
// mm_flush_begin(); mm_flush_add(root) for each trie; mm_flush_run() encodes
// every dirty node under the added roots and caches its reference, the
// deepest first: a node's height is the number of dirty levels below it, so
// all nodes of one height have clean children and are encoded together and
// hashed as one batch (mm_hash_batch). The result is the same as mm_ref's
// recursion; only the order of the hashing changes. Lists past MM_FL_CAP
// nodes fall back to that recursion.
const MM_FL_CAP = 33554432;      // nodes per flush (mmap, touched as used)
const MM_FL_H = 256;             // heights (a 64-nibble key has at most 65 levels)
const MM_FL_SCR = 67108864;      // encodings of one batch
const MM_FL_ROOTS = 1048576;
var mm_fl_n: u64;                // nodes collected
var mm_fl_node: u64;             // 8 per node, collection order
var mm_fl_ht: u64;               // 1 per node: its height
var mm_fl_sorted: u64;           // 8 per node, by height
var mm_fl_cnt: [u64; 257];
var mm_fl_over: u64;             // collection overflowed MM_FL_CAP
var mm_fl_maxh: u64;
var mm_fl_scr: u64;
var mm_fl_roots: u64;            // 8 per added root
var mm_fl_nr: u64;
var mm_hb_n: u64;                // queued hashes: src, len, dst
var mm_hb_src: u64;
var mm_hb_len: u64;
var mm_hb_dst: u64;
const MM_HB_CAP = 65536;

fn mm_flush_begin() -> u64 {
    if mm_fl_node == 0 {
        mm_fl_node = mmap(8 * MM_FL_CAP);
        mm_fl_ht = mmap(MM_FL_CAP);
        mm_fl_sorted = mmap(8 * MM_FL_CAP);
        mm_fl_scr = mmap(MM_FL_SCR);
        mm_fl_roots = mmap(8 * MM_FL_ROOTS);
        mm_hb_src = mmap(8 * MM_HB_CAP);
        mm_hb_len = mmap(8 * MM_HB_CAP);
        mm_hb_dst = mmap(8 * MM_HB_CAP);
    }
    mm_fl_n = 0;
    mm_fl_over = 0;
    mm_fl_maxh = 0;
    mm_fl_nr = 0;
    let i = 0;
    while i < MM_FL_H fuel MM_FL_H {
        mm_fl_cnt[i] = 0;
        i = i + 1;
    }
    return 0;
}

// Collects dirty node n and its dirty descendants; returns 1 + its height,
// or 0 when n is clean or empty.
fn mm_col(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    if mm_w(n, 22) == 0 {
        return 0;
    }
    let t = mm_w(n, 0);
    let h = 0;
    if t == MM_EXT {
        h = mm_col(mm_w(n, 5));
    } else if t == MM_BRANCH {
        let i = 0;
        while i < 16 fuel 16 {
            let c = mm_w(n, 6 + i);
            if c != 0 {
                let ch = mm_col(c);
                if ch > h {
                    h = ch;
                }
            }
            i = i + 1;
        }
    }
    if mm_fl_n == MM_FL_CAP || h >= MM_FL_H {
        mm_fl_over = 1;
        return h + 1;
    }
    store64(mm_fl_node + 8 * mm_fl_n, n);
    store8(mm_fl_ht + mm_fl_n, h);
    mm_fl_n = mm_fl_n + 1;
    mm_fl_cnt[h] = mm_fl_cnt[h] + 1;
    if h > mm_fl_maxh {
        mm_fl_maxh = h;
    }
    return h + 1;
}

fn mm_flush_add(root: u64) -> u64 {
    if root == 0 || mm_fl_over == 1 {
        return 0;
    }
    if mm_w(root, 22) == 0 {
        return 0;
    }
    if mm_fl_nr == MM_FL_ROOTS {
        mm_fl_over = 1;
        return 0;
    }
    store64(mm_fl_roots + 8 * mm_fl_nr, root);
    mm_fl_nr = mm_fl_nr + 1;
    mm_col(root);
    return 0;
}

// Hashes the queued encodings into their nodes' reference caches: two or
// more at once through crypto/keccak.tl's keccak256_many (8 messages per
// pass on AVX-512, else one keccak256 each).
fn mm_hash_batch() -> u64 {
    if mm_hb_n == 1 {
        st_keccak256(load64(mm_hb_src), load64(mm_hb_len), load64(mm_hb_dst));
    } else if mm_hb_n > 1 {
        keccak256_many(mm_hb_n, mm_hb_src, mm_hb_len, mm_hb_dst);
    }
    mm_hb_n = 0;
    return 0;
}

fn mm_flush_run() -> u64 {
    if mm_fl_over == 1 {
        // too many: the recursion (every collected node is still dirty)
        let save = mpt_sp;
        let e = mpt_alloc(64);
        let r = 0;
        while r < mm_fl_nr fuel MM_FL_ROOTS {
            mm_ref(e, load64(mm_fl_roots + 8 * r));
            r = r + 1;
        }
        mpt_sp = save;
        mm_flush_begin();
        return 0;
    }
    // counting sort by height
    let h = 0;
    let acc = 0;
    while h <= mm_fl_maxh fuel MM_FL_H {
        let c = mm_fl_cnt[h];
        mm_fl_cnt[h] = acc;
        acc = acc + c;
        h = h + 1;
    }
    let i = 0;
    while i < mm_fl_n fuel MM_FL_CAP {
        let ht = load8(mm_fl_ht + i);
        store64(mm_fl_sorted + 8 * mm_fl_cnt[ht], load64(mm_fl_node + 8 * i));
        mm_fl_cnt[ht] = mm_fl_cnt[ht] + 1;
        i = i + 1;
    }
    // height by height: encode into the batch scratch, hash, mark clean
    let lo = 0;
    h = 0;
    while h <= mm_fl_maxh fuel MM_FL_H {
        let hi = mm_fl_cnt[h];
        let sp = mm_fl_scr;
        let j = lo;
        while j < hi fuel MM_FL_CAP {
            let n = load64(mm_fl_sorted + 8 * j);
            let b = mm_bound(n);
            if sp + b > mm_fl_scr + MM_FL_SCR || mm_hb_n == MM_HB_CAP {
                mm_hash_batch();
                sp = mm_fl_scr;
            }
            let el = mm_enc(n, sp);
            if el < 32 {
                rlp_copy(n + 8 * 24, sp, el);
                mm_set(n, 23, el);
            } else {
                store8(n + 8 * 24, 0xa0);
                mm_set(n, 23, 33);
                store64(mm_hb_src + 8 * mm_hb_n, sp);
                store64(mm_hb_len + 8 * mm_hb_n, el);
                store64(mm_hb_dst + 8 * mm_hb_n, n + 8 * 24 + 1);
                mm_hb_n = mm_hb_n + 1;
                sp = sp + (el + 7) / 8 * 8;
            }
            mm_set(n, 22, 0);
            j = j + 1;
        }
        mm_hash_batch();
        lo = hi;
        h = h + 1;
    }
    mm_flush_begin();
    return 0;
}

// The root hash of the trie at node n into out[0..32) from its cached
// reference (n flushed: not dirty).
fn mm_root_of(n: u64, out: u64) -> u64 {
    if n == 0 {
        store8(out, 0x80);
        st_keccak256(out, 1, out);
        return 0;
    }
    let rl = mm_w(n, 23);
    if rl == 33 {
        rlp_copy(out, n + 8 * 24 + 1, 32);
        return 0;
    }
    st_keccak256(n + 8 * 24, rl, out);
    return 0;
}


// --- bulk build from sorted keys --------------------------------------------
// mm_bld(n) builds the trie of n entries (key i: 32 bytes at
// load64(mm_bk + 8 i), value load64(mm_bv + 8 i), length load64(mm_bl + 8 i),
// keys distinct) and returns its root node, every node dirty: the trie
// mm_put would leave after inserting the same entries one by one (tries are
// canonical). mm_bsort(n) sorts the entries by key first. Callers fill the
// arrays after mm_bulk_init(), at most MM_BCAP entries.
const MM_BCAP = 33554432;
var mm_bk: u64;
var mm_bv: u64;
var mm_bl: u64;
var mm_bt: u64;                  // merge sort scratch (3 words per entry)
var mm_bnib: u64;                // 64-nibble path scratch
var mm_bvs: u64;                 // callers' value scratch (48 bytes per entry)

fn mm_bulk_init() -> u64 {
    if mm_bk == 0 {
        mm_bk = mmap(8 * MM_BCAP);
        mm_bv = mmap(8 * MM_BCAP);
        mm_bl = mmap(8 * MM_BCAP);
        mm_bt = mmap(24 * MM_BCAP);
        mm_bnib = mmap(4096);
        mm_bvs = mmap(48 * MM_BCAP);
    }
    return 0;
}

// 1 when 32-byte key a sorts before or equals b.
fn mm_ble(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            if x < y {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn mm_bsort(n: u64) -> u64 {
    // insertion sort runs of 16, then bottom-up merges through mm_bt
    let lo = 0;
    while lo < n fuel MM_BCAP {
        let hi = lo + 16;
        if hi > n {
            hi = n;
        }
        let i = lo + 1;
        while i < hi fuel 16 {
            let k = load64(mm_bk + 8 * i);
            let v = load64(mm_bv + 8 * i);
            let l = load64(mm_bl + 8 * i);
            let j = i;
            while j > lo fuel 16 {
                if mm_ble(load64(mm_bk + 8 * (j - 1)), k) == 1 {
                    break;
                }
                store64(mm_bk + 8 * j, load64(mm_bk + 8 * (j - 1)));
                store64(mm_bv + 8 * j, load64(mm_bv + 8 * (j - 1)));
                store64(mm_bl + 8 * j, load64(mm_bl + 8 * (j - 1)));
                j = j - 1;
            }
            store64(mm_bk + 8 * j, k);
            store64(mm_bv + 8 * j, v);
            store64(mm_bl + 8 * j, l);
            i = i + 1;
        }
        lo = hi;
    }
    let w = 16;
    while w < n fuel 64 {
        let a = 0;
        while a < n fuel MM_BCAP {
            let m = a + w;
            if m > n {
                m = n;
            }
            let e = m + w;
            if e > n {
                e = n;
            }
            let i = a;
            let j = m;
            let o = 0;
            while i < m || j < e fuel MM_BCAP {
                let s = 0;
                if j >= e {
                    s = i;
                    i = i + 1;
                } else if i >= m {
                    s = j;
                    j = j + 1;
                } else if mm_ble(load64(mm_bk + 8 * i), load64(mm_bk + 8 * j)) == 1 {
                    s = i;
                    i = i + 1;
                } else {
                    s = j;
                    j = j + 1;
                }
                store64(mm_bt + 24 * o, load64(mm_bk + 8 * s));
                store64(mm_bt + 24 * o + 8, load64(mm_bv + 8 * s));
                store64(mm_bt + 24 * o + 16, load64(mm_bl + 8 * s));
                o = o + 1;
            }
            let q = 0;
            while q < o fuel MM_BCAP {
                store64(mm_bk + 8 * (a + q), load64(mm_bt + 24 * q));
                store64(mm_bv + 8 * (a + q), load64(mm_bt + 24 * q + 8));
                store64(mm_bl + 8 * (a + q), load64(mm_bt + 24 * q + 16));
                q = q + 1;
            }
            a = e;
        }
        w = w * 2;
    }
    return 0;
}

fn mm_knib(k: u64, i: u64) -> u64 {
    let b = load8(k + i / 2);
    if i % 2 == 0 {
        return b >> 4;
    }
    return b & 15;
}

// Nibbles d..e of key k into mm_bnib.
fn mm_bpath(k: u64, d: u64, e: u64) -> u64 {
    let i = d;
    while i < e fuel 64 {
        store8(mm_bnib + i - d, mm_knib(k, i));
        i = i + 1;
    }
    return mm_bnib;
}

fn mm_bld_r(lo: u64, hi: u64, d: u64) -> u64 {
    let k0 = load64(mm_bk + 8 * lo);
    if hi - lo == 1 {
        mm_bpath(k0, d, 64);
        return mm_leaf(16, mm_bnib, 64 - d, load64(mm_bv + 8 * lo), load64(mm_bl + 8 * lo));
    }
    let k1 = load64(mm_bk + 8 * (hi - 1));
    let c = d;
    while c < 63 fuel 64 {
        if mm_knib(k0, c) != mm_knib(k1, c) {
            break;
        }
        c = c + 1;
    }
    if c > d {
        let child = mm_bld_r(lo, hi, c);
        mm_bpath(k0, d, c);
        return mm_ext(16, mm_bnib, c - d, child);
    }
    let b = mm_node(MM_BRANCH);
    let i = lo;
    while i < hi fuel 16 {
        let nb = mm_knib(load64(mm_bk + 8 * i), d);
        let j = i + 1;
        while j < hi fuel MM_BCAP {
            if mm_knib(load64(mm_bk + 8 * j), d) != nb {
                break;
            }
            j = j + 1;
        }
        mm_set(b, 6 + nb, mm_bld_r(i, j, d + 1));
        i = j;
    }
    return b;
}

fn mm_bld(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return mm_bld_r(0, n, 0);
}

