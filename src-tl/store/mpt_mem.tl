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

// Root hash into out[0..32).
fn mm_root(out: u64) -> u64 {
    if mm_root_node == 0 {
        store8(out, 0x80);
        st_keccak256(out, 1, out);
        return 0;
    }
    let save = mpt_sp;
    let e = mpt_alloc(mm_bound(mm_root_node));
    let el = mm_enc(mm_root_node, e);
    st_keccak256(e, el, out);
    mpt_sp = save;
    return 0;
}

