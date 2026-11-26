// Sparse Merkle Patricia trie over witness nodes, for
// the stateless state root: trie nodes arrive as RLP (vector W lines from
// eth_getProof at the parent block) into a content-addressed table; a trie
// is a node id whose unresolved children are hash nodes, resolved from the
// table on demand. put / del are functional (new nodes along the path, the
// rest shared), del collapses a branch left with one child (which needs
// that child's node in the witness), and wt_root rehashes only new nodes:
// a node decoded from hash H keeps H as its reference.
// Prefix wt_. Needs keccak256(src, n, dst), arena_alloc, mem_copy, mem_eq.

const WT_MAXN = 4194304;      // nodes per block
const WT_DATA = 268435456;    // per-block bytes (paths, values, child arrays)
const WT_TCAP = 4194304;      // witness table slots (power of two)
const WT_TDATA = 1073741824;  // witness node bytes, kept across blocks
const WT_SCR = 16777216;      // encoding scratch

const WK_EMPTY = 0;
const WK_LEAF = 1;
const WK_EXT = 2;
const WK_BRANCH = 3;
const WK_HASH = 4;

var wt_ready: u64;
@capacity(WT_MAXN, fatal) var wn_n: u64;
var wn_kind: [u8; WT_MAXN];
var wn_a: [u64; WT_MAXN];     // leaf/ext: path (one nibble per byte); branch: 16 child ids; hash: 32 bytes
var wn_b: [u64; WT_MAXN];     // leaf/ext: path length
var wn_c: [u64; WT_MAXN];     // leaf/branch: value; ext: child id
var wn_d: [u64; WT_MAXN];     // leaf/branch: value length
var wn_h: [u64; WT_MAXN];     // the node's hash when known (decoded from a hash node), else 0
var wt_data: u64;
var wt_dp: u64;
var wt_scr: u64;
var wt_sp: u64;
var wt_tkey: u64;             // per slot: address of the 32-byte hash, 0 = free
var wt_tval: u64;             // per slot: rlp address
var wt_tlen: u64;             // per slot: rlp length
var wt_tdata: u64;
var wt_tdp: u64;
var wt_tn: u64;
var wt_missing: u64;          // a needed node was not in the witness
var wt_empty_root: u64;       // keccak(0x80)
const WT_NEEDS = 256;         // missing collapse siblings kept per block
var wt_need: u64;             // WT_NEEDS x 64 nibbles: paths of the missing collapse siblings
var wt_need_l: [u64; WT_NEEDS];   // their path lengths
var wt_need_t: [u64; WT_NEEDS];   // a tag the caller sets (state_store: account index * 2 + storage)
var wt_need_len: u64;         // the last one's path length (at wt_need + 64 * (wt_need_n - 1))
@capacity(WT_NEEDS, trusted) var wt_need_n: u64;           // missing collapse siblings this block (may exceed WT_NEEDS) // trusted: counts misses past WT_NEEDS on purpose; only the first WT_NEEDS get a slot, guarded at the store
var wt_debug: u64;
var wt_gv: u64;               // wt_get result value
var wt_gvl: u64;

fn wt_init() -> u64 {
    if wt_ready == 1 {
        return 0;
    }
    wt_data = arena_alloc(WT_DATA);
    wt_scr = arena_alloc(WT_SCR);
    wt_tkey = arena_alloc(8 * WT_TCAP);
    wt_tval = arena_alloc(8 * WT_TCAP);
    wt_tlen = arena_alloc(8 * WT_TCAP);
    wt_tdata = arena_alloc(WT_TDATA);
    wt_tdp = wt_tdata;
    wt_need = arena_alloc(64 * WT_NEEDS);
    wt_empty_root = arena_alloc(32);
    store8(wt_empty_root, 0x80);
    keccak256(wt_empty_root, 1, wt_empty_root);
    wt_ready = 1;
    wt_reset();
    return 0;
}

// Drops every node (a new block); the witness table stays.
@total fn wt_reset() -> u64 {
    wn_n = 1;                 // node 0 = the empty trie
    wn_kind[0] = WK_EMPTY;
    wn_h[0] = 0;
    wt_dp = wt_data;
    wt_sp = wt_scr;
    wt_missing = 0;
    wt_need_n = 0;
    return 0;
}

fn wt_alloc(n: u64) -> u64 {
    let p = wt_dp;
    wt_dp = wt_dp + ((n + 7) / 8) * 8;
    if wt_dp > wt_data + WT_DATA {
        exit(81);
    }
    return p;
}

fn wt_salloc(n: u64) -> u64 {
    let p = wt_sp;
    wt_sp = wt_sp + ((n + 7) / 8) * 8;
    if wt_sp > wt_scr + WT_SCR {
        exit(82);
    }
    return p;
}

fn wt_node(k: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    if wn_n >= WT_MAXN {
        exit(83);
    }
    let i = wn_n;
    wn_kind[i] = k;
    wn_a[i] = a;
    wn_b[i] = b;
    wn_c[i] = c;
    wn_d[i] = d;
    wn_h[i] = 0;
    wn_n = wn_n + 1;
    return i;
}

// ---- witness table ----

fn wt_slot(h32: u64) -> u64 {
    let s = load64(h32) & (WT_TCAP - 1);
    while 1 fuel WT_TCAP {
        let k = load64(wt_tkey + 8 * s);
        if k == 0 {
            return s;
        }
        if mem_eq(k, h32, 32) == 1 {
            return s;
        }
        s = (s + 1) & (WT_TCAP - 1);
    }
    exit(84);
    return 0;
}

// Adds an RLP trie node (n bytes at p) to the table under its keccak.
fn wt_add(p: u64, n: u64) -> u64 {
    wt_init();
    if wt_tdp + n + 40 > wt_tdata + WT_TDATA {
        exit(85);
    }
    let h = wt_tdp;
    keccak256(p, n, h);
    let s = wt_slot(h);
    if load64(wt_tkey + 8 * s) != 0 {
        return h;
    }
    if wt_tn * 2 > WT_TCAP {
        exit(86);
    }
    mem_copy(h + 32, p, n);
    store64(wt_tkey + 8 * s, h);
    store64(wt_tval + 8 * s, h + 32);
    store64(wt_tlen + 8 * s, n);
    wt_tdp = wt_tdp + ((n + 32 + 7) / 8) * 8;
    wt_tn = wt_tn + 1;
    return h;
}

// ---- RLP ----

var wt_ip: u64;   // rlp item payload start
var wt_il: u64;   // payload length
var wt_ilist: u64; // 1 when the item is a list

// Parses the item at p (bounded by end); returns the address past it.
fn wt_item(p: u64, end: u64) -> u64 {
    let b = load8(p);
    if b < 0x80 {
        wt_ip = p;
        wt_il = 1;
        wt_ilist = 0;
        return p + 1;
    }
    if b < 0xb8 {
        wt_ip = p + 1;
        wt_il = b - 0x80;
        wt_ilist = 0;
        return wt_ip + wt_il;
    }
    if b < 0xc0 {
        let ll = b - 0xb7;
        wt_il = wt_be(p + 1, ll);
        wt_ip = p + 1 + ll;
        wt_ilist = 0;
        return wt_ip + wt_il;
    }
    if b < 0xf8 {
        wt_ip = p + 1;
        wt_il = b - 0xc0;
        wt_ilist = 1;
        return wt_ip + wt_il;
    }
    let ll = b - 0xf7;
    wt_il = wt_be(p + 1, ll);
    wt_ip = p + 1 + ll;
    wt_ilist = 1;
    return wt_ip + wt_il;
}

fn wt_be(p: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n fuel 8 {
        v = v * 256 + load8(p + i);
        i = i + 1;
    }
    return v;
}

// RLP header for a payload of len bytes (base 0x80 string, 0xc0 list) at out.
fn wt_hdr(out: u64, base: u64, len: u64) -> u64 {
    if len < 56 {
        store8(out, base + len);
        return 1;
    }
    let n = 0;
    let t = len;
    while t > 0 fuel 9 {
        n = n + 1;
        t = t / 256;
    }
    store8(out, base + 55 + n);
    let i = 0;
    while i < n fuel 9 {
        store8(out + n - i, (len >> (8 * i)) & 255);
        i = i + 1;
    }
    return 1 + n;
}

// RLP string of n bytes at src, at out; returns its length.
fn wt_str(out: u64, src: u64, n: u64) -> u64 {
    if n == 1 && load8(src) < 0x80 {
        store8(out, load8(src));
        return 1;
    }
    let h = wt_hdr(out, 0x80, n);
    mem_copy(out + h, src, n);
    return h + n;
}

// ---- decoding nodes ----

// A child reference item (wt_ip/wt_il/wt_ilist set) to a node id.
fn wt_child() -> u64 {
    if wt_ilist == 1 {
        return wt_decode(wt_ip - wt_hl(wt_il), wt_hl(wt_il) + wt_il);
    }
    if wt_il == 0 {
        return 0;
    }
    if wt_il == 32 {
        let h = wt_alloc(32);
        mem_copy(h, wt_ip, 32);
        return wt_node(WK_HASH, h, 0, 0, 0);
    }
    exit(87);
    return 0;
}

// Header length of a list whose payload is n bytes.
@total fn wt_hl(n: u64) -> u64 {
    if n < 56 {
        return 1;
    }
    // a u64 has at most 8 bytes: t reaches 0 by k = 9
    let k = 1;
    let t = n;
    while k < 10 && t > 0 fuel 9 {
        k = k + 1;
        t = t / 256;
    }
    return k;
}

// Decodes the RLP node (n bytes at p) into a node id.
fn wt_decode(p: u64, n: u64) -> u64 {
    let end = p + n;
    wt_item(p, end);
    if wt_ilist == 0 {
        exit(88);
    }
    let q = wt_ip;
    let qend = wt_ip + wt_il;
    // count items
    let cnt = 0;
    let r = q;
    while r < qend fuel 32 {
        r = wt_item(r, qend);
        cnt = cnt + 1;
    }
    if cnt == 17 {
        let ch = wt_alloc(16 * 8);
        let k = 0;
        r = q;
        while k < 16 fuel 16 {
            let nx = wt_item(r, qend);
            store64(ch + 8 * k, wt_child());
            r = nx;
            k = k + 1;
        }
        wt_item(r, qend);
        let v = 0;
        let vl = wt_il;
        if vl > 0 {
            v = wt_alloc(vl);
            mem_copy(v, wt_ip, vl);
        }
        return wt_node(WK_BRANCH, ch, 0, v, vl);
    }
    if cnt != 2 {
        exit(89);
    }
    let nx = wt_item(q, qend);
    let hp = wt_ip;
    let hpl = wt_il;
    let f = load8(hp) >> 4;
    let odd = f & 1;
    let leaf = f >> 1;
    let pl = (hpl - 1) * 2 + odd;
    let path = wt_alloc(pl + 1);
    let i = 0;
    if odd == 1 {
        store8(path, load8(hp) & 15);
        i = 1;
    }
    let j = 1;
    while j < hpl fuel 64 {
        store8(path + i, load8(hp + j) >> 4);
        store8(path + i + 1, load8(hp + j) & 15);
        i = i + 2;
        j = j + 1;
    }
    wt_item(nx, qend);
    if leaf == 1 {
        let v = wt_alloc(wt_il + 1);
        mem_copy(v, wt_ip, wt_il);
        return wt_node(WK_LEAF, path, pl, v, wt_il);
    }
    let c = wt_child();
    return wt_node(WK_EXT, path, pl, c, 0);
}

// A hash node's id resolved to its decoded node (from the witness table),
// or the id itself (other kinds, or wt_missing set when not in the table).
fn wt_resolve(id: u64) -> u64 {
    if wn_kind[id] != WK_HASH {
        return id;
    }
    let h = wn_a[id];
    let s = wt_slot(h);
    if load64(wt_tkey + 8 * s) == 0 {
        wt_missing = wt_missing + 1;
        if wt_debug == 1 {
            put('?');
            let z = 0;
            while z < 8 fuel 8 {
                put_num(load8(h + z));
                put('.');
                z = z + 1;
            }
            put('
');
        }
        return id;
    }
    let d = wt_decode(load64(wt_tval + 8 * s), load64(wt_tlen + 8 * s));
    wn_h[d] = load64(wt_tkey + 8 * s);
    return d;
}

// A trie by its root hash (the empty root gives node 0).
fn wt_trie(root32: u64) -> u64 {
    wt_init();
    if mem_eq(root32, wt_empty_root, 32) == 1 {
        return 0;
    }
    let h = wt_alloc(32);
    mem_copy(h, root32, 32);
    return wt_node(WK_HASH, h, 0, 0, 0);
}

// ---- lookup ----

// Value at key (kl nibbles at key, from pos): 1 found (wt_gv, wt_gvl),
// 0 absent, 2 a node on the path is missing from the witness.
fn wt_get(id: u64, key: u64, kl: u64, pos: u64) -> u64 {
    let n = wt_resolve(id);
    let k = wn_kind[n];
    if k == WK_EMPTY {
        return 0;
    }
    if k == WK_HASH {
        return 2;
    }
    if k == WK_LEAF {
        if wn_b[n] == kl - pos && mem_eq(wn_a[n], key + pos, kl - pos) == 1 {
            wt_gv = wn_c[n];
            wt_gvl = wn_d[n];
            return 1;
        }
        return 0;
    }
    if k == WK_EXT {
        let pl = wn_b[n];
        if pl > kl - pos || mem_eq(wn_a[n], key + pos, pl) == 0 {
            return 0;
        }
        return wt_get(wn_c[n], key, kl, pos + pl);
    }
    if pos == kl {
        if wn_d[n] == 0 {
            return 0;
        }
        wt_gv = wn_c[n];
        wt_gvl = wn_d[n];
        return 1;
    }
    return wt_get(load64(wn_a[n] + 8 * load8(key + pos)), key, kl, pos + 1);
}

// ---- update ----

fn wt_path(src: u64, n: u64) -> u64 {
    let p = wt_alloc(n + 1);
    mem_copy(p, src, n);
    return p;
}

fn wt_leaf(path: u64, pl: u64, v: u64, vl: u64) -> u64 {
    let vv = wt_alloc(vl + 1);
    mem_copy(vv, v, vl);
    return wt_node(WK_LEAF, wt_path(path, pl), pl, vv, vl);
}

// Two nibble paths' common prefix length; b is the rest of a 64-nibble key.
@total @span(a, al, b, bl) @pre(bl <= 64) fn wt_common(a: u64, al: u64, b: u64, bl: u64) -> u64 {
    let i = 0;
    while i < al && i < bl fuel 128 {
        if load8(a + i) != load8(b + i) {
            return i;
        }
        i = i + 1;
    }
    return i;
}

fn wt_branch0() -> u64 {
    let ch = wt_alloc(16 * 8);
    let k = 0;
    while k < 16 fuel 16 {
        store64(ch + 8 * k, 0);
        k = k + 1;
    }
    return wt_node(WK_BRANCH, ch, 0, 0, 0);
}

// The ext over path (pl nibbles) to child c, merged with c when c is a leaf
// or an extension (resolving a hash child from the witness).
fn wt_mkext(path: u64, pl: u64, c: u64) -> u64 {
    if pl == 0 {
        return c;
    }
    let r = wt_resolve(c);
    let k = wn_kind[r];
    if k == WK_LEAF || k == WK_EXT {
        let np = wt_alloc(pl + wn_b[r] + 1);
        mem_copy(np, path, pl);
        mem_copy(np + pl, wn_a[r], wn_b[r]);
        return wt_node(k, np, pl + wn_b[r], wn_c[r], wn_d[r]);
    }
    return wt_node(WK_EXT, wt_path(path, pl), pl, c, 0);
}

// A node holding rest (rl nibbles at rp) -> value, for a branch slot.
fn wt_put(id: u64, key: u64, kl: u64, pos: u64, v: u64, vl: u64) -> u64 {
    let n = wt_resolve(id);
    let k = wn_kind[n];
    if k == WK_EMPTY {
        return wt_leaf(key + pos, kl - pos, v, vl);
    }
    if k == WK_HASH {
        return id;
    }
    if k == WK_BRANCH {
        let ch = wt_alloc(16 * 8);
        mem_copy(ch, wn_a[n], 16 * 8);
        if pos == kl {
            let vv = wt_alloc(vl + 1);
            mem_copy(vv, v, vl);
            return wt_node(WK_BRANCH, ch, 0, vv, vl);
        }
        let nib = load8(key + pos);
        store64(ch + 8 * nib, wt_put(load64(ch + 8 * nib), key, kl, pos + 1, v, vl));
        return wt_node(WK_BRANCH, ch, 0, wn_c[n], wn_d[n]);
    }
    let path = wn_a[n];
    let pl = wn_b[n];
    let c = wt_common(path, pl, key + pos, kl - pos);
    if k == WK_LEAF && c == pl && c == kl - pos {
        return wt_leaf(path, pl, v, vl);
    }
    if k == WK_EXT && c == pl {
        return wt_node(WK_EXT, path, pl, wt_put(wn_c[n], key, kl, pos + pl, v, vl), 0);
    }
    // split at c: a branch with the old node's rest and the new leaf
    let b = wt_branch0();
    let ch = wn_a[b];
    if k == WK_LEAF {
        if c == pl {
            wn_c[b] = wn_c[n];
            wn_d[b] = wn_d[n];
        } else {
            store64(ch + 8 * load8(path + c), wt_leaf(path + c + 1, pl - c - 1, wn_c[n], wn_d[n]));
        }
    } else {
        if pl - c - 1 == 0 {
            store64(ch + 8 * load8(path + c), wn_c[n]);
        } else {
            store64(ch + 8 * load8(path + c), wt_node(WK_EXT, wt_path(path + c + 1, pl - c - 1), pl - c - 1, wn_c[n], 0));
        }
    }
    if pos + c == kl {
        let vv = wt_alloc(vl + 1);
        mem_copy(vv, v, vl);
        wn_c[b] = vv;
        wn_d[b] = vl;
    } else {
        store64(ch + 8 * load8(key + pos + c), wt_leaf(key + pos + c + 1, kl - pos - c - 1, v, vl));
    }
    if c == 0 {
        return b;
    }
    return wt_node(WK_EXT, wt_path(path, c), c, b, 0);
}

// Deletes key; returns the new node id (0 for an empty trie).
fn wt_del(id: u64, key: u64, kl: u64, pos: u64) -> u64 {
    let n = wt_resolve(id);
    let k = wn_kind[n];
    if k == WK_EMPTY || k == WK_HASH {
        return id;
    }
    if k == WK_LEAF {
        if wn_b[n] == kl - pos && mem_eq(wn_a[n], key + pos, kl - pos) == 1 {
            return 0;
        }
        return n;
    }
    if k == WK_EXT {
        let pl = wn_b[n];
        if pl > kl - pos || mem_eq(wn_a[n], key + pos, pl) == 0 {
            return n;
        }
        let nc = wt_del(wn_c[n], key, kl, pos + pl);
        if nc == wn_c[n] {
            return n;
        }
        if nc == 0 {
            return 0;
        }
        return wt_mkext(wn_a[n], pl, nc);
    }
    let ch = wt_alloc(16 * 8);
    mem_copy(ch, wn_a[n], 16 * 8);
    let vv = wn_c[n];
    let vl = wn_d[n];
    if pos == kl {
        if vl == 0 {
            return n;
        }
        vv = 0;
        vl = 0;
    } else {
        let nib = load8(key + pos);
        let old = load64(ch + 8 * nib);
        let nc = wt_del(old, key, kl, pos + 1);
        if nc == old {
            return n;
        }
        store64(ch + 8 * nib, nc);
    }
    let cnt = 0;
    let last = 0;
    let j = 0;
    while j < 16 fuel 16 {
        if load64(ch + 8 * j) != 0 {
            cnt = cnt + 1;
            last = j;
        }
        j = j + 1;
    }
    if cnt + (vl > 0) >= 2 {
        return wt_node(WK_BRANCH, ch, 0, vv, vl);
    }
    if cnt == 0 {
        if vl == 0 {
            return 0;
        }
        return wt_node(WK_LEAF, wt_alloc(1), 0, vv, vl);
    }
    let p1 = wt_alloc(1);
    store8(p1, last);
    let only = load64(ch + 8 * last);
    let m0 = wt_missing;
    let r = wt_mkext(p1, 1, only);
    if wt_missing > m0 {
        // the sibling left alone is not witnessed: remember its path
        if wt_need_n < WT_NEEDS {
            let np = wt_need + 64 * wt_need_n;
            mem_copy(np, key, pos);
            store8(np + pos, last);
            wt_need_l[wt_need_n] = pos + 1;
            wt_need_t[wt_need_n] = 0;
        }
        wt_need_len = pos + 1;
        wt_need_n = wt_need_n + 1;
    }
    return r;
}

// ---- hashing ----

// HP-encoded path (pl nibbles at path) as an RLP string at out.
fn wt_hp(out: u64, path: u64, pl: u64, leaf: u64) -> u64 {
    let t = wt_salloc(40);
    let f = leaf * 2;
    let i = 0;
    let n = 0;
    if pl % 2 == 1 {
        store8(t, (f + 1) * 16 + load8(path));
        i = 1;
    } else {
        store8(t, f * 16);
    }
    n = 1;
    while i < pl fuel 64 {
        store8(t + n, load8(path + i) * 16 + load8(path + i + 1));
        n = n + 1;
        i = i + 2;
    }
    return wt_str(out, t, n);
}

// The node's RLP at out; returns its length.
fn wt_enc(id: u64, out: u64) -> u64 {
    let save = wt_sp;
    let pay = wt_salloc(1200);
    let p = pay;
    let k = wn_kind[id];
    if k == WK_LEAF {
        p = p + wt_hp(p, wn_a[id], wn_b[id], 1);
        p = p + wt_str(p, wn_c[id], wn_d[id]);
    } else if k == WK_EXT {
        p = p + wt_hp(p, wn_a[id], wn_b[id], 0);
        p = p + wt_ref(wn_c[id], p);
    } else if k == WK_BRANCH {
        let j = 0;
        while j < 16 fuel 16 {
            p = p + wt_ref(load64(wn_a[id] + 8 * j), p);
            j = j + 1;
        }
        p = p + wt_str(p, wn_c[id], wn_d[id]);
    } else {
        exit(90);
    }
    let h = wt_hdr(out, 0xc0, p - pay);
    mem_copy(out + h, pay, p - pay);
    wt_sp = save;
    return h + p - pay;
}

// The reference to node id (embedded RLP under 32 bytes, else 0xa0 ++ keccak)
// at out; returns its length. 0x80 for the empty node.
fn wt_ref(id: u64, out: u64) -> u64 {
    let k = wn_kind[id];
    if k == WK_EMPTY {
        store8(out, 0x80);
        return 1;
    }
    if k == WK_HASH {
        store8(out, 0xa0);
        mem_copy(out + 1, wn_a[id], 32);
        return 33;
    }
    if wn_h[id] != 0 {
        store8(out, 0xa0);
        mem_copy(out + 1, wn_h[id], 32);
        return 33;
    }
    let save = wt_sp;
    let e = wt_salloc(1300);
    let n = wt_enc(id, e);
    if n < 32 {
        mem_copy(out, e, n);
        wt_sp = save;
        return n;
    }
    store8(out, 0xa0);
    let h = wt_alloc(32);
    keccak256(e, n, h);
    wn_h[id] = h;
    mem_copy(out + 1, h, 32);
    wt_sp = save;
    return 33;
}

// The root hash of trie id into out32.
fn wt_root(id: u64, out32: u64) -> u64 {
    let k = wn_kind[id];
    if k == WK_EMPTY {
        mem_copy(out32, wt_empty_root, 32);
        return 0;
    }
    if k == WK_HASH {
        mem_copy(out32, wn_a[id], 32);
        return 0;
    }
    if wn_h[id] != 0 {
        mem_copy(out32, wn_h[id], 32);
        return 0;
    }
    let save = wt_sp;
    let e = wt_salloc(1300);
    let n = wt_enc(id, e);
    keccak256(e, n, out32);
    wt_sp = save;
    return 0;
}

// The 64 nibbles of keccak(n bytes at src) into out64.
fn wt_hkey(src: u64, n: u64, out64: u64) -> u64 {
    let h = wt_salloc(32);
    keccak256(src, n, h);
    let i = 0;
    while i < 32 fuel 32 {
        store8(out64 + 2 * i, load8(h + i) >> 4);
        store8(out64 + 2 * i + 1, load8(h + i) & 15);
        i = i + 1;
    }
    wt_sp = wt_sp - 32;
    return 0;
}

@legacy;
