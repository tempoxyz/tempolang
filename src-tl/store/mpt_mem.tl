// An in-memory Merkle Patricia Trie with in-place insert and delete and
// cached child references (the incremental shape a node keeps between
// blocks), in tl0. Prefix mm_. Needs crypto/keccak.tl, crypto/keccak_f.tl,
// rlp.tl and mpt.tl (for mpt_wrap and the scratch stack) before it.
// mm_init() once at startup maps the node pool; mm_reset() (no allocation)
// empties it and may run any time after.
//
// Nodes are word blocks in a pool (mm_reset() frees all of them), each on
// a 64-byte line whose first line holds what a parent's encoding reads:
//   0 type (MM_LEAF, MM_EXT, MM_BRANCH)   1 dirty   2 ref len
//   3..7 ref bytes (up to 33, the cached reference)
//   8 path nibbles   9 path addr   10 value addr   11 value len
//   12 ext child   13..28 branch children
//   29 branch: a mask of the children that may be dirty (bit i for child i)
// A leaf or extension takes 128 bytes, a branch 256.
// Keys are nibble arrays (one nibble per byte). Every node on the path of
// an insert or delete is marked dirty; mm_root re-encodes only dirty nodes.
// A dirty child's bit is always set in its branch's mask (a set bit on a
// clean child is harmless), so the flush walks only the changed paths and
// never loads a clean child's line; encoding a branch clears its mask. The
// mask only orders work: a dirty child it missed would still be encoded,
// by mm_ref from its parent's encoding, so roots never depend on it.
// Deletes keep the trie canonical: no branch with fewer than two members,
// no extension pointing at a leaf or extension.

const MM_LEAF = 1;
const MM_EXT = 2;
const MM_BRANCH = 3;
// node words (above)
const MM_DIRTY = 1;
const MM_RL = 2;
const MM_REF = 3;
const MM_PL = 8;
const MM_PA = 9;
const MM_VA = 10;
const MM_VL = 11;
const MM_XC = 12;
const MM_CH = 13;
const MM_DM = 29;
// 8 GiB reserved (only touched pages cost memory): mainnet's state outgrew
// 256 MiB near block 9,897,000, where state_root's compaction stopped
// freeing enough and mm_alloc ran out (exit 80).
const MM_POOL = 8589934592;

var mm_pool: u64;
var mm_pp: u64;
var mm_root_node: u64;
var mm_hw: u64;        // the highest pool address ever allocated (zero above)
// The pool is mapped twice MM_POOL (MAP_NORESERVE: untouched pages cost
// nothing) so a parallel build (store/state.tl st_compact_par) can leave
// gaps between its workers' regions: mm_gap counts them, and the
// compaction trigger (state_root) counts only the bytes in use.
const MM_MAP = 17179869184;
var mm_mapv: u64;      // the mapping's size (0: MM_MAP; mm_set_pool)
// The pool's mapping (twice its size), MM_MAP unless mm_set_pool changed it.
@total fn mm_map() -> u64 {
    if mm_mapv == 0 {
        return MM_MAP;
    }
    return mm_mapv;
}
// The pool size in bytes (MM_POOL unless mm_set_pool changed it).
@total fn mm_pool_size() -> u64 {
    return mm_map() / 2;
}
// Startup, before mm_init: a pool of bytes (at least MM_POOL; the mapping
// is twice that, MAP_NORESERVE, so only touched pages cost memory), for
// states larger than mainnet's (a state-bloat dump, node/state_full.tl).
@total fn mm_set_pool(bytes: u64) -> u64 {
    if mm_pool != 0 || bytes <= MM_POOL || bytes > 1099511627776 {
        return 0;
    }
    mm_mapv = (bytes + 1073741823) / 1073741824 * 2147483648;
    return 0;
}
var mm_lim: u64;       // allocations stop here (a worker: its region's end)
var mm_gap: u64;       // unused bytes below mm_pp (a parallel build's gaps)
var mm_fix_at: u64;    // mm_init maps the pool here when it can (0: anywhere)
var mm_cow_lim: u64;   // path copying below this address (mm_cow_mark; 0: off)
var mm_cow_pd: u64;    // path copying: pool pages below this one are populated

fn mm_alloc(n: u64) -> u64 {
    let p = mm_pp;
    let n8 = (n + 7) / 8 * 8;
    if mm_pp + n8 > mm_lim {
        exit(80);
    }
    mm_pp = mm_pp + n8;
    if mm_pp > mm_hw {
        mm_hw = mm_pp;
    }
    if mm_pp > mm_cow_pd && mm_cow_lim != 0 {
        mm_cow_pop();
    }
    return p;
}

// Startup only: maps the node pool once (a second call is a no-op).
@once fn mm_init() -> u64 {
    if mm_pool == 0 {
        // MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, at mm_fix_at when
        // given (MAP_FIXED_NOREPLACE), else (or refused there) anywhere
        let fl = 0x4022;
        if mm_fix_at != 0 {
            fl = 0x104022;
        }
        mm_pool = syscall6(9, mm_fix_at, mm_map(), 3, fl, wsub(0, 1), 0);
        if slt(mm_pool, 0) == 1 && mm_fix_at != 0 {
            mm_pool = syscall6(9, 0, mm_map(), 3, 0x4022, wsub(0, 1), 0);
        }
        if slt(mm_pool, 0) == 1 {
            exit(80);
        }
        // huge pages where the kernel has them (MADV_HUGEPAGE)
        syscall6(28, mm_pool, mm_map(), 14, 0, 0, 0);
        mm_pf_build();
    }
    mm_lim = mm_pool + mm_map();
    mm_gap = 0;
    mm_pp = mm_pool;
    mm_root_node = 0;
    // the pool is reused from its start: no path copying after it
    mm_cow_lim = 0;
    return 0;
}

// Frees every node; never allocates (exit 81 before mm_init).
fn mm_reset() -> u64 {
    if mm_pool == 0 {
        exit(81);
    }
    mm_lim = mm_pool + mm_map();
    mm_gap = 0;
    mm_pp = mm_pool;
    mm_root_node = 0;
    // a rebuild reuses the pool from its start: no path copying after it
    mm_cow_lim = 0;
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
    // on a line of its own; its words zeroed but the reference bytes
    // (written before they are read), and the pool past its high-water
    // mark is still zero from mmap
    let sz = 128;
    if t == MM_BRANCH {
        sz = 256;
    }
    mm_pp = (mm_pp + 63) / 64 * 64;
    let fresh = 0;
    if mm_pp >= mm_hw {
        fresh = 1;
    }
    let n = mm_alloc(sz);
    if fresh == 0 {
        mm_set(n, MM_RL, 0);
        let i = MM_PL;
        while i < sz / 8 fuel 32 {
            mm_set(n, i, 0);
            i = i + 1;
        }
    }
    mm_set(n, 0, t);
    mm_set(n, MM_DIRTY, 1);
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
    mm_set(n, MM_PL, len + extra);
    mm_set(n, MM_PA, p);
    return 0;
}

fn mm_leaf(pre: u64, a: u64, len: u64, v: u64, vl: u64) -> u64 {
    let n = mm_node(MM_LEAF);
    mm_path(n, pre, a, len);
    let vp = mm_alloc(vl + 1);
    rlp_copy(vp, v, vl);
    mm_set(n, MM_VA, vp);
    mm_set(n, MM_VL, vl);
    return n;
}

fn mm_ext(pre: u64, a: u64, len: u64, child: u64) -> u64 {
    let n = mm_node(MM_EXT);
    mm_path(n, pre, a, len);
    mm_set(n, MM_XC, child);
    return n;
}

// Length of the common prefix of nibble arrays a[0..al) and b[0..bl):
// eight nibbles a word while both have them, then nibble by nibble.
fn mm_common(a: u64, al: u64, b: u64, bl: u64) -> u64 {
    let c = 0;
    while c + 8 <= al && c + 8 <= bl fuel 1099511627776 {
        if load64(a + c) != load64(b + c) {
            break;
        }
        c = c + 8;
    }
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
    n = mm_own(n);
    let t = mm_w(n, 0);
    mm_set(n, MM_DIRTY, 1);
    if t == MM_BRANCH {
        if d == kl {
            let vp = mm_alloc(vl + 1);
            rlp_copy(vp, v, vl);
            mm_set(n, MM_VA, vp);
            mm_set(n, MM_VL, vl);
            return n;
        }
        let nb = load8(k + d);
        mm_set(n, MM_CH + nb, mm_ins(mm_w(n, MM_CH + nb), k, kl, d + 1, v, vl));
        mm_set(n, MM_DM, mm_w(n, MM_DM) | (1 << nb));
        return n;
    }
    let p = mm_w(n, MM_PA);
    let pl = mm_w(n, MM_PL);
    let c = mm_common(p, pl, k + d, kl - d);
    if t == MM_LEAF && c == pl && c == kl - d {
        // a new value of an existing leaf goes in its old buffer when it
        // fits there (mm_alloc rounded that to whole words): only this
        // leaf points at it, so updates take no fresh pool memory (but
        // not below mm_cow_lim: that buffer's page is shared)
        let vp = mm_w(n, MM_VA);
        if (vl + 8) / 8 > (mm_w(n, MM_VL) + 8) / 8 || vp < mm_cow_lim {
            vp = mm_alloc(vl + 1);
        }
        rlp_copy(vp, v, vl);
        mm_set(n, MM_VA, vp);
        mm_set(n, MM_VL, vl);
        return n;
    }
    if t == MM_EXT && c == pl {
        mm_set(n, MM_XC, mm_ins(mm_w(n, MM_XC), k, kl, d + c, v, vl));
        return n;
    }
    // split at c into a branch. Path bytes are never written after they
    // are made, so the old node keeps its own path's tail (p + c + 1) and
    // its value, and a new extension takes the head (p, c), with nothing
    // allocated or copied for either.
    let b = mm_node(MM_BRANCH);
    if t == MM_LEAF {
        if pl == c {
            mm_set(b, MM_VA, mm_w(n, MM_VA));
            mm_set(b, MM_VL, mm_w(n, MM_VL));
        } else {
            mm_set(n, MM_PL, pl - c - 1);
            mm_set(n, MM_PA, p + c + 1);
            mm_set(b, MM_CH + load8(p + c), n);
            mm_set(b, MM_DM, 1 << load8(p + c));
        }
    } else {
        // extension: pl > c
        if pl - c == 1 {
            mm_set(b, MM_CH + load8(p + c), mm_w(n, MM_XC));
        } else {
            mm_set(n, MM_PL, pl - c - 1);
            mm_set(n, MM_PA, p + c + 1);
            mm_set(b, MM_CH + load8(p + c), n);
        }
        mm_set(b, MM_DM, 1 << load8(p + c));
    }
    b = mm_ins(b, k, kl, d + c, v, vl);
    if c > 0 {
        let e = mm_node(MM_EXT);
        mm_set(e, MM_PL, c);
        mm_set(e, MM_PA, p);
        mm_set(e, MM_XC, b);
        return e;
    }
    return b;
}

// Merge nibble prefix (pre < 16 or none) + path a[0..al) onto child c.
fn mm_join(pre: u64, a: u64, al: u64, c: u64) -> u64 {
    let ct = mm_w(c, 0);
    let save = mpt_sp;
    let buf = mpt_alloc(al + mm_w(c, MM_PL) + 2);
    let o = 0;
    if pre < 16 {
        store8(buf, pre);
        o = 1;
    }
    rlp_copy(buf + o, a, al);
    o = o + al;
    let r = 0;
    if ct == MM_LEAF {
        rlp_copy(buf + o, mm_w(c, MM_PA), mm_w(c, MM_PL));
        r = mm_leaf(16, buf, o + mm_w(c, MM_PL), mm_w(c, MM_VA), mm_w(c, MM_VL));
    } else if ct == MM_EXT {
        rlp_copy(buf + o, mm_w(c, MM_PA), mm_w(c, MM_PL));
        r = mm_ext(16, buf, o + mm_w(c, MM_PL), mm_w(c, MM_XC));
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
    n = mm_own(n);
    let t = mm_w(n, 0);
    mm_set(n, MM_DIRTY, 1);
    if t == MM_LEAF {
        let p = mm_w(n, MM_PA);
        let pl = mm_w(n, MM_PL);
        if pl == kl - d && mm_common(p, pl, k + d, kl - d) == pl {
            return 0;
        }
        return n;
    }
    if t == MM_EXT {
        let p = mm_w(n, MM_PA);
        let pl = mm_w(n, MM_PL);
        if mm_common(p, pl, k + d, kl - d) != pl {
            return n;
        }
        let c = mm_del(mm_w(n, MM_XC), k, kl, d + pl);
        if c == 0 {
            return 0;
        }
        if mm_w(c, 0) == MM_BRANCH {
            mm_set(n, MM_XC, c);
            return n;
        }
        return mm_join(16, p, pl, c);
    }
    if d == kl {
        mm_set(n, MM_VL, 0);
    } else {
        let nb = load8(k + d);
        mm_set(n, MM_CH + nb, mm_del(mm_w(n, MM_CH + nb), k, kl, d + 1));
        mm_set(n, MM_DM, mm_w(n, MM_DM) | (1 << nb));
    }
    let cnt = 0;
    let last = 0;
    let i = 0;
    while i < 16 fuel 16 {
        if mm_w(n, MM_CH + i) != 0 {
            cnt = cnt + 1;
            last = i;
        }
        i = i + 1;
    }
    let hv = 0;
    if mm_w(n, MM_VL) > 0 {
        hv = 1;
    }
    if cnt == 0 && hv == 0 {
        return 0;
    }
    if cnt == 0 {
        return mm_leaf(16, 0, 0, mm_w(n, MM_VA), mm_w(n, MM_VL));
    }
    if cnt == 1 && hv == 0 {
        return mm_join(last, 0, 0, mm_w(n, MM_CH + last));
    }
    return n;
}

// RLP string of the hex-prefix encoding of nibbles a[0..n), encoded in
// place: the bytes at out + 1 and the one-byte header before them (a path
// of at most 108 nibbles is at most 55 bytes); longer paths go through
// scratch. Writes up to 8 bytes past its result (mm_bound's slack).
fn mm_hp(out: u64, a: u64, n: u64, leaf: u64) -> u64 {
    if n > 108 {
        return mm_hp_long(out, a, n, leaf);
    }
    let hp = out + 1;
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
    while i + 8 <= n fuel 16 {
        let x = load64(a + i);
        x = ((x << 4) | (x >> 8)) & 0x00ff00ff00ff00ff;
        x = (x | (x >> 8)) & 0x0000ffff0000ffff;
        x = (x | (x >> 16)) & 0xffffffff;
        store64(hp + o, x);
        o = o + 4;
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(hp + o, (load8(a + i) << 4) | load8(a + i + 1));
        o = o + 1;
        i = i + 2;
    }
    if o == 1 && load8(hp) < 0x80 {
        store8(out, load8(hp));
        return 1;
    }
    store8(out, 0x80 + o);
    return o + 1;
}

fn mm_hp_long(out: u64, a: u64, n: u64, leaf: u64) -> u64 {
    let save = mpt_sp;
    let hp = mpt_alloc(n / 2 + 10);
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
    // eight nibbles (one per byte) to four bytes at a time
    while i + 8 <= n fuel 1099511627776 {
        let x = load64(a + i);
        x = ((x << 4) | (x >> 8)) & 0x00ff00ff00ff00ff;
        x = (x | (x >> 8)) & 0x0000ffff0000ffff;
        x = (x | (x >> 16)) & 0xffffffff;
        store64(hp + o, x);
        o = o + 4;
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(hp + o, (load8(a + i) << 4) | load8(a + i + 1));
        o = o + 1;
        i = i + 2;
    }
    // out holds the string (mm_hp's contract): its header and o bytes
    let w = rlp_put_bytes_s(out, rlp_hlen(o) + o, 0, hp, o);
    mpt_sp = save;
    return w;
}

// An upper bound on node n's encoding: 16 references of 33 bytes, its
// value and path, and headers. Independent of mpt_node_max.
fn mm_bound(n: u64) -> u64 {
    return 640 + mm_w(n, MM_VL) + mm_w(n, MM_PL);
}

// Encode node n at out (which must hold mm_bound(n) bytes).
fn mm_enc(n: u64, out: u64) -> u64 {
    let w = mm_enc_in(n, out);
    if mm_eo != 0 {
        rlp_copy(out, out + mm_eo, w);
    }
    return w;
}

// mm_enc_in's encoding starts at out + mm_eo (0 to 2).
var mm_eo: u64;

// Encode node n into out[0..mm_bound(n)) in place: the payload is written
// at out + 3 and its list header just before it, so the encoding starts at
// out + mm_eo; returns its length. Nothing is copied.
fn mm_enc_in(n: u64, out: u64) -> u64 {
    let cap = mm_bound(n);
    let pay = out + 3;
    let p = pay;
    let t = mm_w(n, 0);
    if t == MM_LEAF {
        p = p + mm_hp(p, mm_w(n, MM_PA), mm_w(n, MM_PL), 1);
        p = p + rlp_put_bytes_s(out, cap, p - out, mm_w(n, MM_VA), mm_w(n, MM_VL));
    } else if t == MM_EXT {
        p = p + mm_hp(p, mm_w(n, MM_PA), mm_w(n, MM_PL), 0);
        p = p + mm_ref(p, mm_w(n, MM_XC));
    } else {
        // the children's lines, loaded together first so their misses
        // overlap
        let i = 0;
        let touch = 0;
        while i < 16 fuel 16 {
            let c = load64(n + 8 * (MM_CH + i));
            if c != 0 {
                touch = touch + load64(c + 8 * MM_RL);
            }
            i = i + 1;
        }
        i = touch & 0;
        while i < 16 fuel 16 {
            let c = load64(n + 8 * (MM_CH + i));
            if c == 0 {
                store8(p, 0x80);
                p = p + 1;
            } else if load64(c + 8 * MM_DIRTY) == 0 && load64(c + 8 * MM_RL) == 33 {
                // a clean hashed child: its 33-byte reference copied inline
                let r = c + 8 * MM_REF;
                store64(p, load64(r));
                store64(p + 8, load64(r + 8));
                store64(p + 16, load64(r + 16));
                store64(p + 24, load64(r + 24));
                store8(p + 32, load8(r + 32));
                p = p + 33;
            } else {
                p = p + mm_ref(p, c);
            }
            i = i + 1;
        }
        if mm_w(n, MM_VL) > 0 {
            p = p + rlp_put_bytes_s(out, cap, p - out, mm_w(n, MM_VA), mm_w(n, MM_VL));
        } else {
            store8(p, 0x80);
            p = p + 1;
        }
        mm_set(n, MM_DM, 0);
    }
    let pl = p - pay;
    let h = rlp_put_hdr_len(pl);
    mm_eo = 3 - h;
    rlp_put_hdr_s(out, cap, mm_eo, 0xc0, pl);
    return h + pl;
}

// The reference to child n written at out, from its cache unless dirty.
fn mm_ref(out: u64, n: u64) -> u64 {
    if mm_w(n, MM_DIRTY) == 1 {
        let save = mpt_sp;
        let e = mpt_alloc(mm_bound(n));
        let el = mm_enc_in(n, e);
        let rl = mpt_ref(n + 8 * MM_REF, e + mm_eo, el);
        mm_set(n, MM_RL, rl);
        mm_set(n, MM_DIRTY, 0);
        mpt_sp = save;
    }
    return rlp_copy(out, n + 8 * MM_REF, mm_w(n, MM_RL));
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
    if n != 0 && mm_w(n, MM_DIRTY) == 1 {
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
// recursion; only the order of the hashing changes. Leaves are encoded as
// mm_col reaches them (they are in the cache then) and hashed in batches
// before the first height. Lists past MM_FL_CAP nodes fall back to that
// recursion.
const MM_FL_CAP = 33554432;      // nodes per flush (mmap, touched as used)
const MM_FL_H = 256;             // heights (a 64-nibble key has at most 65 levels)
const MM_FL_SCR = 67108864;      // encodings of one batch
const MM_FL_ROOTS = 1048576;
@capacity(MM_FL_CAP, drop) var mm_fl_n: u64;                // nodes collected
var mm_fl_node: u64;             // 8 per node, collection order
var mm_fl_ht: u64;               // 1 per node: its height
var mm_fl_sorted: u64;           // 8 per node, by height
var mm_fl_cnt: [u64; 257];
var mm_fl_over: u64;             // collection overflowed MM_FL_CAP
var mm_fl_maxh: u64;
var mm_fl_scr: u64;
var mm_fl_roots: u64;            // 8 per added root
@capacity(MM_FL_ROOTS, drop) var mm_fl_nr: u64;
var mm_fl_sp: u64;               // next free byte of mm_fl_scr
@capacity(MM_HB_CAP, fatal) var mm_hb_n: u64;                // queued hashes: src, len, dst
var mm_hb_src: u64;
var mm_hb_len: u64;
var mm_hb_dst: u64;
const MM_HB_CAP = 65536;

@once fn mm_flush_begin() -> u64 {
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
    mm_hash_batch();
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
    if mm_w(n, MM_DIRTY) == 0 {
        return 0;
    }
    let t = mm_w(n, 0);
    if t == MM_LEAF {
        // a leaf needs no child's hash: encoded now, while it is in the
        // cache, and its hash queued
        mm_fl_queue(n);
        return 1;
    }
    let h = 0;
    if t == MM_EXT {
        h = mm_col(mm_w(n, MM_XC));
    } else if t == MM_BRANCH {
        let m = mm_w(n, MM_DM);
        let i = 0;
        let more = 0;
        if m != 0 {
            more = m & (m - 1);
        }
        if more != 0 && mm_pf_code != 0 {
            // two or more to walk: the later ones' lines are on their way
            // while the first one's subtrie is walked
            while i < 16 fuel 16 {
                if (m >> i) & 1 == 1 {
                    let c = mm_w(n, MM_CH + i);
                    if c != 0 {
                        call2(mm_pf_code, c, 0);
                    }
                }
                i = i + 1;
            }
            i = 0;
        }
        while m != 0 && i < 16 fuel 16 {
            let c = 0;
            if (m >> i) & 1 == 1 {
                c = mm_w(n, MM_CH + i);
            }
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
    if mm_w(root, MM_DIRTY) == 0 {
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
    mm_fl_sp = mm_fl_scr;
    return 0;
}

// Encodes node n (its children's references cached) into the batch
// scratch and caches its reference: inline when under 32 bytes, else its
// hash is queued for the next mm_hash_batch. n is clean afterwards.
fn mm_fl_queue(n: u64) -> u64 {
    if mm_fl_sp + mm_bound(n) > mm_fl_scr + MM_FL_SCR || mm_hb_n == MM_HB_CAP {
        mm_hash_batch();
    }
    let el = mm_enc_in(n, mm_fl_sp);
    let sp = mm_fl_sp + mm_eo;
    if el < 32 {
        rlp_copy(n + 8 * MM_REF, sp, el);
        mm_set(n, MM_RL, el);
    } else {
        store8(n + 8 * MM_REF, 0xa0);
        mm_set(n, MM_RL, 33);
        if mm_hb_n == MM_HB_CAP {
            exit(89);
        }
        store64(mm_hb_src + 8 * mm_hb_n, sp);
        store64(mm_hb_len + 8 * mm_hb_n, el);
        store64(mm_hb_dst + 8 * mm_hb_n, n + 8 * MM_REF + 1);
        mm_hb_n = mm_hb_n + 1;
        mm_fl_sp = (sp + el + 7) / 8 * 8;
    }
    mm_set(n, MM_DIRTY, 0);
    return 0;
}

// Prefetches (prefetcht0) ahead of the flush: two stubs mm_pf_build puts
// in a page of their own, called with call2. mm_pf_code + 0 (node n) asks
// for n's four lines; mm_pf_code + 64 (branch n) for the reference line of
// each of n's children. A prefetch never faults and writes nothing, so no
// root depends on them; mm_pf_code 0 (not built) skips them.
const MM_PF_NODE = 8;            // mm_flush_run: lines of the node 8 ahead
const MM_PF_KIDS = 4;            // and children of the one 4 ahead
var mm_pf_code: u64;

fn mm_pf_b(at: u64, b: u64) -> u64 {
    store8(mm_pf_code + at, b);
    return at + 1;
}

// Around the forks of workers that never touch the trie (node/import.tl
// imp_px_start): on 1 makes the pool MADV_DONTFORK, so the fork copies no
// page table of it and leaves its pages writable in the parent (a fork
// that kept them would make the parent's first write to every pool page
// in state_root a copy-on-write fault); on 0 makes it MADV_DOFORK again.
// The regions mm_fork_add registered (other memory only the committer
// touches, such as node/state_full.tl's capture set) go with it.
var mm_fk_at: [u64; 4];
var mm_fk_len: [u64; 4];
var mm_fk_n: u64;

@total fn mm_fork_add(at: u64, len: u64) -> u64 {
    if mm_fk_n < 4 {
        mm_fk_at[mm_fk_n] = at;
        mm_fk_len[mm_fk_n] = len;
        mm_fk_n = mm_fk_n + 1;
    }
    return 0;
}

fn mm_fork_skip(on: u64) -> u64 {
    let adv = 11;
    if on == 1 {
        adv = 10;
    }
    let i = 0;
    while i < mm_fk_n fuel 4 {
        syscall6(28, mm_fk_at[i], mm_fk_len[i], adv, 0, 0, 0);
        i = i + 1;
    }
    if mm_pool == 0 {
        return 0;
    }
    if on == 1 {
        syscall6(28, mm_pool, mm_map(), 10, 0, 0, 0);
    } else {
        syscall6(28, mm_pool, mm_map(), 11, 0, 0, 0);
    }
    return 0;
}

// Before a batch of inserts that may allocate up to n bytes: the pool
// pages from the high-water mark to n past it are faulted in by one
// MADV_POPULATE_WRITE, at least MM_POP_MIN at a time, instead of one
// fault for each page that an insert first touches. They stay zero, as
// mm_node expects above mm_hw; a kernel without the advice leaves them
// to fault one by one as before.
const MM_POP_MIN = 2097152;
var mm_popd: u64;      // pool pages below this one are populated

// Path copying, for a process forked with the pool (store/trie_async.tl's
// state root processes): every pool page it had touched is shared with
// the parent (and with siblings forked beside it), so writing a node there
// costs a copy-on-write fault and a 4 KiB copy of its page. mm_cow_mark(),
// called in each such process after the fork, moves allocation past all of
// those pages (mm_cow_lim); mm_ins and mm_del then copy a node below
// mm_cow_lim into a fresh one before they change it (mm_own: the parent's
// pointer is replaced by their result, as for any subtrie they return),
// and a leaf's new value takes a fresh buffer there instead of its old one.
// So such a process never writes a page it shares: only the nodes on the
// paths it changes are copied, each once, into pages populated MM_POP_MIN
// at a time (mm_cow_pop) instead of faulted one by one. The roots are the
// same: a copy has the same words, and the old node is no longer reached.
fn mm_cow_mark() -> u64 {
    if mm_pool == 0 || mm_lim != mm_pool + mm_map() {
        return 0;
    }
    let lim = mm_pp;
    if mm_hw > lim {
        lim = mm_hw;
    }
    if mm_popd > lim {
        lim = mm_popd;
    }
    lim = (lim + 4095) / 4096 * 4096;
    if lim + MM_POP_MIN > mm_lim {
        return 0;
    }
    // the skipped bytes are a gap (as a parallel build's): compaction
    // counts only the bytes in use
    mm_gap = mm_gap + (lim - mm_pp);
    mm_pp = lim;
    mm_hw = lim;
    mm_popd = lim;
    mm_cow_pd = lim;
    mm_cow_lim = lim;
    return 0;
}

// Node n, or its fresh copy when n is below mm_cow_lim (see above).
fn mm_own(n: u64) -> u64 {
    if n >= mm_cow_lim {
        return n;
    }
    let sz = 128;
    if mm_w(n, 0) == MM_BRANCH {
        sz = 256;
    }
    mm_pp = (mm_pp + 63) / 64 * 64;
    let c = mm_alloc(sz);
    let i = 0;
    while i < sz / 8 fuel 32 {
        mm_set(c, i, mm_w(n, i));
        i = i + 1;
    }
    return c;
}

// Path copying's allocations past mm_cow_pd: the pages up to MM_POP_MIN
// past the high-water mark populated by one MADV_POPULATE_WRITE (they stay
// zero, as mm_node expects above mm_hw).
fn mm_cow_pop() -> u64 {
    // mm_prefault (st_sync) may have populated past mm_cow_pd already
    let lo = mm_cow_pd;
    if mm_popd > lo {
        lo = mm_popd;
    }
    let hi = (mm_hw + MM_POP_MIN + 4095) / 4096 * 4096;
    if hi > mm_lim {
        hi = mm_lim;
    }
    if hi > lo {
        syscall6(28, lo, hi - lo, 23, 0, 0, 0);
        lo = hi;
    }
    mm_cow_pd = lo;
    mm_popd = lo;
    return 0;
}
fn mm_prefault(n: u64) -> u64 {
    if mm_pool == 0 || mm_lim != mm_pool + mm_map() {
        return 0;
    }
    let want = mm_hw + n;
    if want <= mm_popd {
        return 0;
    }
    let lo = (mm_hw + 4095) / 4096 * 4096;
    if mm_popd > lo {
        lo = mm_popd;
    }
    let hi = (want + MM_POP_MIN + 4095) / 4096 * 4096;
    if hi > mm_lim {
        hi = mm_lim;
    }
    if hi <= lo {
        return 0;
    }
    syscall6(28, lo, hi - lo, 23, 0, 0, 0);
    mm_popd = hi;
    return 0;
}


fn mm_pf_w(at: u64, w: u64) -> u64 {
    store64(mm_pf_code + at, w);
    return 0;
}

fn mm_pf_build() -> u64 {
    if mm_pf_code != 0 {
        return 0;
    }
    mm_pf_code = mmap(4096);
    // prefetcht0 [rdi], [rdi+64], [rdi+128], [rdi+192]; ret
    let at = 0;
    let k = 0;
    while k < 4 fuel 4 {
        at = mm_pf_b(at, 0x0f);
        at = mm_pf_b(at, 0x18);
        if k == 0 {
            at = mm_pf_b(at, 0x0f);
        } else if k == 1 {
            at = mm_pf_b(at, 0x4f);
            at = mm_pf_b(at, 64);
        } else {
            at = mm_pf_b(at, 0x8f);
            at = mm_pf_b(at, 64 * k);
            at = mm_pf_b(at, 0);
            at = mm_pf_b(at, 0);
            at = mm_pf_b(at, 0);
        }
        k = k + 1;
    }
    mm_pf_b(at, 0xc3);
    // 16 times: mov rax, [rdi + 8 (MM_CH + i)]; prefetcht0 [rax + 8 MM_RL]
    at = 64;
    k = 0;
    while k < 16 fuel 16 {
        at = mm_pf_b(at, 0x48);
        at = mm_pf_b(at, 0x8b);
        at = mm_pf_b(at, 0x87);
        at = mm_pf_b(at, 8 * (MM_CH + k));
        at = mm_pf_b(at, 0);
        at = mm_pf_b(at, 0);
        at = mm_pf_b(at, 0);
        at = mm_pf_b(at, 0x0f);
        at = mm_pf_b(at, 0x18);
        at = mm_pf_b(at, 0x48);
        at = mm_pf_b(at, 8 * MM_RL);
        k = k + 1;
    }
    mm_pf_b(at, 0xc3);
    // mm_pf_code + 512 (cursor c, steps s): mm_pw_add's walk, s times:
    //   n = [c]; if n == 0: done; d = [c + 8]
    //   branch: if d >= 64: n = 0, else nib = nibble d of key [c + 16],
    //           n = [n + 8 (MM_CH + nib)], d += 1
    //   extension: d += [n + 8 MM_PL]; n = [n + 8 MM_XC]
    //   leaf: prefetcht0 [[n + 8 MM_PA]] (its path); n = 0
    //   [c] = n; [c + 8] = d; if n != 0: prefetcht0 n's four lines
    // (assembled; it reads only node words and writes only the cursor)
    mm_pf_w(512, 0x000083840ff68548);
    mm_pf_w(520, 0x74c08548078b4800);
    mm_pf_w(528, 0x08578b48088b487b);
    mm_pf_w(536, 0x83482c7503f98348);
    mm_pf_w(544, 0x10478b4c3d7340fa);
    mm_pf_w(552, 0x0f47e9d149d18949);
    mm_pf_w(560, 0x047501c2f60814b6);
    mm_pf_w(568, 0x0fe2834104eac141);
    mm_pf_w(576, 0xc2ff4868d0448b4a);
    mm_pf_w(584, 0x0a7502f9834819eb);
    mm_pf_w(592, 0x60408b4840500348);
    mm_pf_w(600, 0x180f48408b4809eb);
    mm_pf_w(608, 0x8948078948c03108);
    mm_pf_w(616, 0x0f1d74c085480857);
    mm_pf_w(624, 0x180f4048180f0818);
    mm_pf_w(632, 0x88180f0000008088);
    mm_pf_w(640, 0xe9ceff48000000c0);
    mm_pf_w(648, 0x000000c3ffffff74);
    mprotect(mm_pf_code, 4096, 5);
    mm_pw = mmap(4096);
    return 0;
}

// Prefetch node n's lines / branch n's children's reference lines.
fn mm_pf_node(n: u64) -> u64 {
    if mm_pf_code != 0 {
        call2(mm_pf_code, n, 0);
    }
    return 0;
}

// Prefetch walks ahead of a run of inserts in key order (store/state.tl
// st_sync): mm_pw_add(root, key) starts a cursor for an insert that comes
// MM_PW_D - 1 inserts later. It walks MM_PW_HOT levels at once (the top
// of the trie, which the inserts before it keep in the cache) and then,
// at every later mm_pw_add, each live cursor goes one level deeper and
// prefetches the node it reached, whose line the prefetch one call before
// brought in. A cursor reads only node words (child, path length and
// address), skips extension paths without comparing them, and a cursor an
// insert made stale still walks nodes, since no node is freed during a
// run: the walk changes nothing, so no root depends on it. key is the
// 32-byte key (two nibbles a byte); mm_pw 0 (not built) skips it all.
const MM_PW_D = 4;               // cursors (a power of two)
const MM_PW_HOT = 2;             // levels a new cursor walks at once (3 measured 10% slower)
var mm_pw: u64;                  // MM_PW_D cursors: node, nibble depth, key
var mm_pw_i: u64;

fn mm_pw_reset() -> u64 {
    if mm_pw == 0 {
        return 0;
    }
    let j = 0;
    while j < MM_PW_D fuel MM_PW_D {
        store64(mm_pw + 24 * j, 0);
        j = j + 1;
    }
    mm_pw_i = 0;
    return 0;
}

// The walk is the stub at mm_pf_code + 512 (mm_pf_build).
fn mm_pw_add(root: u64, key: u64) -> u64 {
    if mm_pw == 0 {
        return 0;
    }
    let j = 0;
    while j < MM_PW_D fuel MM_PW_D {
        call2(mm_pf_code + 512, mm_pw + 24 * j, 1);
        j = j + 1;
    }
    let c = mm_pw + 24 * mm_pw_i;
    store64(c, root);
    store64(c + 8, 0);
    store64(c + 16, key);
    call2(mm_pf_code + 512, c, MM_PW_HOT);
    mm_pw_i = (mm_pw_i + 1) & (MM_PW_D - 1);
    return 0;
}

fn mm_pf_kids(n: u64) -> u64 {
    if mm_pf_code != 0 && load64(n) == MM_BRANCH {
        call2(mm_pf_code + 64, n, 0);
    }
    return 0;
}

fn mm_flush_run() -> u64 {
    // the leaves mm_col encoded
    mm_hash_batch();
    if mm_fl_over == 1 {
        // too many: the recursion (every collected node but the leaves,
        // hashed above, is still dirty)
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
        let j = lo;
        while j < hi fuel MM_FL_CAP {
            if j + MM_PF_NODE < hi {
                mm_pf_node(load64(mm_fl_sorted + 8 * (j + MM_PF_NODE)));
            }
            if j + MM_PF_KIDS < hi {
                mm_pf_kids(load64(mm_fl_sorted + 8 * (j + MM_PF_KIDS)));
            }
            mm_fl_queue(load64(mm_fl_sorted + 8 * j));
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
    let rl = mm_w(n, MM_RL);
    if rl == 33 {
        rlp_copy(out, n + 8 * MM_REF + 1, 32);
        return 0;
    }
    st_keccak256(n + 8 * MM_REF, rl, out);
    return 0;
}


// --- prefetched descents ------------------------------------------------------
// mm_pfw_add(root, key32) queues a descent of trie root along the 64 nibbles
// of the 32-byte key key32 (up to MM_PFW at once; more are dropped) and
// mm_pfw_go() walks them together, a level at a time: each round reads
// every walk's node (asked for in the previous round) and asks for the
// child its key's nibble names, so the cache misses of up to MM_PFW paths
// overlap instead of coming one after another when the inserts reach them.
// Read only (extensions are skipped by length, not compared): the tries
// and their roots never depend on it; mm_pf_code 0 skips it.
const MM_PFW = 16;
var mm_pfw_n: [u64; 16];         // a walk's node (0: done)
var mm_pfw_k: [u64; 16];         // its key
var mm_pfw_d: [u64; 16];         // its depth in nibbles
@capacity(MM_PFW, drop) var mm_pfwn: u64;

fn mm_pfw_add(root: u64, key32: u64) -> u64 {
    if root == 0 || mm_pf_code == 0 {
        return 0;
    }
    if mm_pfwn < MM_PFW {
        mm_pfw_n[mm_pfwn] = root;
        mm_pfw_k[mm_pfwn] = key32;
        mm_pfw_d[mm_pfwn] = 0;
        mm_pfwn = mm_pfwn + 1;
        call2(mm_pf_code, root, 0);
    }
    return 0;
}

fn mm_pfw_go() -> u64 {
    let more = 1;
    let lvl = 0;
    while more == 1 && lvl < 66 fuel 66 {
        more = 0;
        let c = 0;
        while c < mm_pfwn fuel MM_PFW {
            let n = mm_pfw_n[c];
            if n != 0 {
                let t = mm_w(n, 0);
                let d = mm_pfw_d[c];
                let ch = 0;
                if t == MM_EXT {
                    d = d + mm_w(n, MM_PL);
                    ch = mm_w(n, MM_XC);
                } else if t == MM_BRANCH && d < 64 {
                    let b = load8(mm_pfw_k[c] + d / 2);
                    if d % 2 == 0 {
                        b = b >> 4;
                    }
                    ch = mm_w(n, MM_CH + (b & 15));
                    d = d + 1;
                }
                mm_pfw_n[c] = ch;
                mm_pfw_d[c] = d;
                if ch != 0 {
                    call2(mm_pf_code, ch, 0);
                    more = 1;
                }
            }
            c = c + 1;
        }
        lvl = lvl + 1;
    }
    mm_pfwn = 0;
    return 0;
}
@legacy;
