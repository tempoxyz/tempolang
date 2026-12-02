// xe_r3p_mem.tl: the r3 root engine's provider (store/r3.tl's seam,
// docs/engine/r3.md "The provider seam") over the in-memory node's tries,
// prefix xpm_. xe's cold tier over the node's memory store
// (xe/xe_cold_mem.tl) links it with r3, so the workers reveal from the
// store's own tries and xe keeps no second copy of them.
//
// The tries are store/state.tl's: the account trie (st_atrie) and each
// account record's storage trie (ST_A_SNODE), store/mpt_mem.tl tries whose
// nodes cache their references once state_root has run. r3_start forks the
// workers right after state_root, so the tries are r3's base. The node pool
// that holds them is MAP_SHARED (a memfd: store/state_r3.tl sr3_share), so
// the workers read the caller's own pages, not a snapshot: the caller
// writes the tries only after it stopped the workers (state_r3.tl's
// catch-up, rebuild and loads), and r3 asks only about prefixes it never
// wrote, so the shared base answers every question. The pool's generation
// word (state_r3.tl sr3_pool_w; xpm_gen_map) checks that: a forked worker
// halts with the provider's error when it moved since the worker's base
// (xpm_gen_ok). An
// inline engine (r3_start inline 1) runs the provider in the caller at each
// close and reads the live tries: a later state, which r3's consistency
// rule allows only while it holds no write r3 has not applied, so the
// caller closes each block before state_root takes the block's writes (a
// close after it reveals paths whose leaves the store already changed).
//
// Preconditions (the store's side, at r3_start): state_root has just run
// (every node on a walked path is clean; a dirty one halts the worker with
// R3Err.Prov); the node pool is mapped in the workers (shared,
// state_r3.tl sr3_share, or a private copy-on-write snapshot when sharing
// failed) and nothing writes it while they run (the generation word above);
// the hashed-owner index is built right before the fork (xpm_ix_build),
// since the account slab is left out of the workers (state_r3.tl
// sr3_fork_skip); st_fetch is 0 (the tables are the whole state).
//
// Answers, for the first d nibbles of key (st 0: the account trie, st 1:
// the storage trie of the hashed owner), walking from the trie's root
// along the key's nibbles through extensions:
//   - the path leaves the trie: EMPTY;
//   - a leaf under the prefix: LEAF (its key and value bytes: the slot
//     value's RLP, or the account's RLP as state.tl encoded it);
//   - a branch at depth b >= d, or an extension whose branch is at b: NODE
//     (a sample key with the branch's first b nibbles, b, and the branch's
//     cached reference 0xa0 || hash);
//   - such a branch whose encoding is under 32 bytes (a deep cluster of
//     tiny leaves): its reference is the encoding itself, not a hash, which
//     a NODE answer cannot carry, so LEAVES (r3p_leaves lists them; a
//     subtrie that small holds a few leaves).
// No bucket records (r3p_depth 0).
//
// Hashed owner to storage trie. r3 names an owner by keccak(address); the
// account records hold it at ST_A_HKEY. Each process that answers (a
// worker, or the inline caller) builds a private index of the accounts with
// a storage trie at its first storage question: open addressing over
// XPM_IXCAP cells of BSS (untouched cells cost nothing), a cell holding the
// entry number + 1 and 24 more bits of the hashed key; an entry (xpm_dk,
// xpm_dn, xpm_dr: the hashed key, the storage trie's root node and the
// account record's number) is copied from the account record when the
// index is built, so a worker's question reads no account record
// (store/state_r3.tl builds the index in the node right before it forks the
// workers, xpm_ix_build, and forks them without the account slab). The
// index is of the base: an owner it lacks had no storage at the base, so
// every prefix r3 asks about there is EMPTY. Cost: two passes over the
// account slab (xpm_stat 6, 7).
//
// The inline engine reads the live tries, whose root nodes move: mpt_mem
// inserts and deletes in place, but a split or collapse at a trie's top
// gives it another root node (the old one then lies inside the trie, or
// elsewhere), and a rebuild (state.tl st_compact, mm_reset) reuses the whole
// pool. state_root moves them in a test that roots through mpt_mem;
// store/state_r3.tl's catch-up (sr3_catchup) and rebuild move them in the
// node. So inline, a storage trie's root is read from its account record at
// each question (xpm_live: ST_A_SNODE now), never the index's copy from
// the build, which a walk from the old node would follow into the wrong
// subtrie (xe_r3p's inline seeds 2..5 did, from block 4). Records keep their
// numbers (state.tl appends them; a load, which renumbers, halts an inline
// engine: state_r3.tl sr3_rebase).

@deterministic;

const XPM_IXCAP = 268435456;      // index cells (2 GiB of BSS, touched as used)
const XPM_IXLOW = 1099511627775;  // a cell's low 40 bits: entry number + 1
const XPM_DCAP = 16777216;        // index entries at most (accounts with a storage trie)
const XPM_LVB = 917504;           // R3_LVCAP * R3_LE
const XPM_REC = 140;              // r3p_leaves' recursion: a level per nibble and per extension

var xpm_ix: [u64; 268435456];
var xpm_dk: [u64; 67108864];      // entry e's hashed key: words 4e..4e+3 (BSS, touched as used)
var xpm_dn: [u64; 16777216];      // entry e's storage trie root node at the base
var xpm_dr: [u64; 16777216];      // entry e's account record number (the inline engine's live root: xpm_live)
var xpm_ixm: u64;                 // the built index's cells - 1
var xpm_ixon: u64;                // 1: built (in this process; see xpm_ix_ok)
var xpm_ixw: u64;                 // 1: built in a forked worker
var xpm_nb: [u8; 64];             // the key being answered, a nibble a byte
var xpm_fd: u64;                  // xpm_find: the depth its node starts at
var xpm_lvn: u64;                 // r3p_leaves: entries written
// The last walk (a reveal asks about the 16 children of one branch in a
// row, each from the trie's root): its trie (root node, st_tgen when taken:
// the inline caller's tries change at each state_root), its key and the
// deepest branch it passed above d, so the next walk under the same prefix
// starts there. xpm_cst: the trie's st, xpm_cown its owner (the root
// lookup's cache).
// A memory trie node's id (store/mpt_mem.tl's, mm_at's argument): here a
// trie's root node, never the address of a 32-byte root hash.
unit XpmNode;
var xpm_croot: XpmNode;
var xpm_cgen: u64;
var xpm_cok: u64;             // 1: the walk cache is set
var xpm_cn: u64;              // the branch
var xpm_cp: u64;              // its depth
var xpm_ck: [u8; 64];         // the key it was reached by, a nibble a byte
var xpm_rok: u64;             // 1: the root cache is set
var xpm_rst: u64;
var xpm_rgen: u64;
var xpm_rroot: XpmNode;
var xpm_rown: [u64; 4];
var xpm_genp: u64;                // the pool's generation: a shared page, its word 0 (xpm_gen_map; 0: none)
var xpm_g0: u64;                  // its value at this base (xpm_ix_build)
var xpm_canary: u64;              // tests: 1 a NODE answer's reference off by a bit, 2 a small branch answered as NODE (keccak of its inline encoding), 3 a NODE answer from the copy off by a bit (xpm_cx_sum)
var xpm_de: u64;                  // the index's entries (xpm_ix_build): storage tries at the base
// counters of this process: 0 sums, 1 NODE answers, 2 LEAF, 3 EMPTY,
// 4 LEAVES answers, 5 leaves listed, 6 index entries, 7 index build ns
var xpm_n: [u64; 8];

@total fn xpm_count(i: u64, k: u64) -> u64 {
    if i < 8 {
        xpm_n[i] = wadd(xpm_n[i], k);
    }
    return 0;
}

@total fn xpm_stat(i: u64) -> u64 {
    if i < 8 {
        return xpm_n[i];
    }
    return 0;
}

@total fn xpm_config(canary: u64) -> u64 {
    xpm_canary = canary;
    return 0;
}

// A question the store cannot answer (a dirty node, a malformed trie): the
// worker stops with r3's provider error.
@halts("halt primitive: stops the process") fn xpm_bad() -> ! {
    r3_err = R3Err.Prov;
    return r3_halt(R3_HALT + R3Err.Prov);
}

// The pool's generation (store/state_r3.tl sr3_pool_w): a word in a page
// shared with every process forked after xpm_gen_map, which
// store/state_r3.tl's sr3_cfg calls once at startup. Without it (tests of
// the provider alone) nothing is checked.
@once fn xpm_gen_map() -> u64 {
    if xpm_genp == 0 {
        xpm_genp = os_shm(4096, 0, R3S_HALT);
    }
    return 0;
}

// The tries are about to change (sr3_pool_w): one more generation.
@total fn xpm_gen_bump() -> u64 {
    if xpm_genp == 0 {
        return 0;
    }
    store64(xpm_genp, wadd(load64(xpm_genp), 1));
    return 0;
}

// The generation now (0 without the page).
@total fn xpm_gen() -> u64 {
    if xpm_genp == 0 {
        return 0;
    }
    return load64(xpm_genp);
}

// A forked worker's base still the pool's: halts (the provider's error)
// when the generation moved since xpm_ix_build took it. Not checked inline
// (the caller's tries move at each state_root, after each close) or
// without the page.
fn xpm_gen_ok() -> u64 {
    if xpm_genp == 0 || r3_inline == 1 {
        return 0;
    }
    if xpm_gen() != xpm_g0 {
        return xpm_bad();
    }
    return 0;
}

// ---- the hashed-owner index ----

// The index answers in this process: built here, and in a worker only by
// the worker itself (an index an inline engine built in the parent before
// a fork is of another base).
@total fn xpm_ix_ok() -> u64 {
    if xpm_ixon == 0 {
        return 0;
    }
    if r3_inline == 0 && xpm_ixw == 0 {
        return 0;
    }
    return 1;
}

// Account record i has a storage trie at the base.
fn xpm_has(i: u64) -> u64 {
    let a = st_arec(i);
    if load64(a + ST_A_EXISTS) == 1 && load64(a + ST_A_SNODE) != 0 {
        return 1;
    }
    return 0;
}

fn xpm_ix_build() -> u64 {
    let t0 = r3s_now();
    xpm_g0 = xpm_gen();
    let n = st_an;
    let c = 0;
    let i = 0;
    while i < n && i < ST_LIST_MAX fuel ST_LIST_MAX {
        c = wadd(c, xpm_has(i));
        i = i + 1;
    }
    let cap = 16;
    let c2 = wmul(c, 2);
    let g = 0;
    while cap < c2 && cap < XPM_IXCAP && g < 64 fuel 64 {
        cap = wmul(cap, 2);
        g = g + 1;
    }
    if c2 > cap || c > XPM_DCAP {
        return xpm_bad();
    }
    let m = wsub(cap, 1);
    i = 0;
    while i < cap && i < XPM_IXCAP fuel XPM_IXCAP {
        xpm_ix[i] = 0;
        i = i + 1;
    }
    let e = 0;
    i = 0;
    while i < n && i < ST_LIST_MAX fuel ST_LIST_MAX {
        if xpm_has(i) == 1 && e < XPM_DCAP {
            let a = st_arec(i);
            let k0 = load64(a + ST_A_HKEY);
            xpm_dk[4 * e] = k0;
            xpm_dk[4 * e + 1] = load64(a + ST_A_HKEY + 8);
            xpm_dk[4 * e + 2] = load64(a + ST_A_HKEY + 16);
            xpm_dk[4 * e + 3] = load64(a + ST_A_HKEY + 24);
            xpm_dn[e] = load64(a + ST_A_SNODE);
            xpm_dr[e] = i;
            let h = k0 & m;
            let cell = wadd(e, 1) | ((k0 >> 40) << 40);
            let it = 0;
            while it < cap && it < XPM_IXCAP && h < XPM_IXCAP fuel XPM_IXCAP {
                if xpm_ix[h] == 0 {
                    xpm_ix[h] = cell;
                    break;
                }
                h = (h + 1) & m;
                it = it + 1;
            }
            e = e + 1;
        }
        i = i + 1;
    }
    xpm_ixm = m;
    xpm_de = e;
    xpm_ixon = 1;
    xpm_ixw = 1 - (r3_inline & 1);
    xpm_count(6, c);
    xpm_count(7, wsub(r3s_now(), t0));
    return 0;
}

// The index, built unless this process has it (xpm_ix_ok). The build walks
// the account slab twice, once per process (its first storage question):
// not a per-question cost, so a question prices this call at its check.
@cost(40, "the index check (xpm_ix_ok); the build behind it runs once per process, on its first storage question, two passes over the account slab, not per question") fn xpm_ix_need() -> u64 {
    if xpm_ix_ok() == 0 {
        xpm_ix_build();
    }
    return 0;
}

// The account record whose hashed key is owner and that had a storage trie
// at the base, or 0.
// Budget: the static bound today; target 60 (est.): one index probe at the
// base's load (at most a half), where the bound counts every cell.
@insns(28454158425) @span(owner, 32) fn xpm_owner(owner: u64) -> u64 {
    xpm_ix_need();
    let m = xpm_ixm;
    let k0 = load64(owner);
    let h = k0 & m;
    let tag = k0 >> 40;
    let it = 0;
    while it <= m && it < XPM_IXCAP && h < XPM_IXCAP fuel XPM_IXCAP {
        let cell = xpm_ix[h];
        if cell == 0 {
            return 0;
        }
        if (cell >> 40) == tag {
            let e = wsub(cell & XPM_IXLOW, 1);
            if e < XPM_DCAP && xpm_dk[4 * e] == k0 && xpm_dk[4 * e + 1] == load64(owner + 8) && xpm_dk[4 * e + 2] == load64(owner + 16) && xpm_dk[4 * e + 3] == load64(owner + 24) {
                return wadd(e, 1);
            }
        }
        h = (h + 1) & m;
        it = it + 1;
    }
    return 0;
}

// The inline engine's storage trie root of account record i, whose hashed
// key is owner: its root node now (0: none, or the account is gone).
@span(owner, 32) fn xpm_live(i: u64, owner: u64) -> u64 {
    if i >= st_an {
        return xpm_bad();
    }
    let a = st_arec(i);
    if load64(a + ST_A_HKEY) != load64(owner) || load64(a + ST_A_HKEY + 8) != load64(owner + 8) || load64(a + ST_A_HKEY + 16) != load64(owner + 16) || load64(a + ST_A_HKEY + 24) != load64(owner + 24) {
        return xpm_bad();
    }
    if load64(a + ST_A_EXISTS) != 1 {
        return 0;
    }
    return load64(a + ST_A_SNODE);
}

// The root node of the trie asked about (0: empty).
// Budget: the static bound today; target 60 (est.): the last owner again,
// else xpm_owner.
@insns(28454158597) @span(owner, 32) fn xpm_root(st: u64, owner: u64) -> u64 {
    if st == 0 {
        return st_atrie;
    }
    if xpm_rok == 1 && xpm_rst == st && xpm_rgen == st_tgen && xpm_rown[0] == load64(owner) && xpm_rown[1] == load64(owner + 8) && xpm_rown[2] == load64(owner + 16) && xpm_rown[3] == load64(owner + 24) {
        return xpm_rroot;
    }
    let e = xpm_owner(owner);
    let n = 0;
    if e != 0 && e <= XPM_DCAP {
        n = xpm_dn[e - 1];
        if r3_inline == 1 {
            n = xpm_live(xpm_dr[e - 1], owner);
        }
    }
    xpm_rok = 1;
    xpm_rst = st;
    xpm_rgen = st_tgen;
    xpm_rroot = n;
    xpm_rown[0] = load64(owner);
    xpm_rown[1] = load64(owner + 8);
    xpm_rown[2] = load64(owner + 16);
    xpm_rown[3] = load64(owner + 24);
    return n;
}

// ---- keys as nibbles ----

@span(key, 32) fn xpm_unpack(key: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(key + i);
        xpm_nb[2 * i] = b >> 4;
        xpm_nb[2 * i + 1] = b & 15;
        i = i + 1;
    }
    return 0;
}

// xpm_nb as 32 key bytes at out[off..off + 32) of the span out[0..n).
@span(out, n) fn xpm_pack(out: u64, n: u64, off: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        pf_w8(out, n, wadd(off, i), (xpm_nb[2 * i] << 4) | (xpm_nb[2 * i + 1] & 15));
        i = i + 1;
    }
    return 0;
}

// 1 when the first m nibbles of the path p[0..pl) equal xpm_nb[pos..].
@span(p, pl) fn xpm_same(p: u64, pl: u64, pos: u64, m: u64) -> u64 {
    let j = 0;
    while j < m && j < pl && j < 64 fuel 64 {
        let q = wadd(pos, j);
        if q >= 64 || load8(p + j) != xpm_nb[q] {
            return 0;
        }
        j = j + 1;
    }
    if j < m {
        return 0;
    }
    return 1;
}

// The path p[0..pl) as xpm_nb[pos..pos + pl).
@span(p, pl) fn xpm_set(p: u64, pl: u64, pos: u64) -> u64 {
    if pl > 64 || pos > 64 - pl {
        return xpm_bad();
    }
    let j = 0;
    while j < pl && j < 64 fuel 64 {
        let q = wadd(pos, j);
        if q < 64 {
            xpm_nb[q] = load8(p + j) & 15;
        }
        j = j + 1;
    }
    return 0;
}

// Node n's bytes (MM_NB), clean (a dirty node's cached reference is stale:
// the store is not at a root).
@span(return, MM_NB) fn xpm_node(n: u64) -> u64 {
    let s = mm_at(n, MM_NB);
    if load64(s + 8 * MM_DIRTY) != 0 {
        xpm_bad();
    }
    return s;
}

var xpm_kn: u64;
var xpm_kp: u64;

// The node whose subtrie holds exactly the leaves under the first d nibbles
// of xpm_nb, walking from root n: a leaf, an extension (its branch at or
// below d) or a branch at depth d, starting at nibble depth xpm_fd; 0 when
// no key has the prefix.
// Budget: the static bound today; target 400 (est.): a walk of about ten
// nodes from the root or the cached branch.
// The last branch it passed is xpm_kn at depth xpm_kp (0: none), which the
// caller keeps for the walk cache (xpm_kept) once the walk ends.
// (Budgets in this file are the largest bound over the builds that link
// it: the xe tests', the in-memory node's and the xe node's with FULL_R3=1,
// whose link orders inline different helpers.)
@insns(325213) fn xpm_find(n: u64, d: u64) -> u64 {
    let root = n;
    let pos = 0;
    if xpm_cok == 1 && xpm_croot == root && xpm_cgen == st_tgen && xpm_cp < d && xpm_lcp(xpm_cp) == 1 {
        // the last walk passed this branch along the same first nibbles
        n = xpm_cn;
        pos = xpm_cp;
    }
    let it = 0;
    while n != 0 && it < 130 fuel 130 {
        it = it + 1;
        let s = xpm_node(n);
        let t = MmKind(load64(s));
        if t == MmKind.Branch {
            if pos >= d {
                xpm_fd = pos;
                return n;
            }
            if pos >= 64 {
                return xpm_bad();
            }
            xpm_kn = n;
            xpm_kp = pos;
            n = load64(s + 8 * (MM_CH + xpm_nb[pos]));
            pos = pos + 1;
        } else {
            let pl = load64(s + 8 * MM_PL);
            if pl > 64 || pos > 64 - pl {
                return xpm_bad();
            }
            let p = mm_at(load64(s + 8 * MM_PA), pl);
            let m = wsub(d, pos);
            if m > pl {
                m = pl;
            }
            if xpm_same(p, pl, pos, m) == 0 {
                return 0;
            }
            if t == MmKind.Leaf || wadd(pos, pl) >= d {
                xpm_fd = pos;
                return n;
            }
            if t != MmKind.Ext {
                return xpm_bad();
            }
            n = load64(s + 8 * MM_XC);
            pos = wadd(pos, pl);
        }
    }
    if n != 0 {
        return xpm_bad();
    }
    return 0;
}

// 1 when the first p nibbles of xpm_nb are the cached walk's.
fn xpm_lcp(p: u64) -> u64 {
    let j = 0;
    while j < p && j < 64 fuel 64 {
        if xpm_nb[j] != xpm_ck[j] {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Branch n (its bytes s) at depth p on the walk from root: the walk cache.
// A new branch's 16 children are loaded together once, so the misses of
// the questions about them that follow overlap here.
@span(s, MM_NB) fn xpm_keep(root: XpmNode, n: u64, p: u64, s: u64) -> u64 {
    if xpm_cok == 1 && xpm_cn == n && xpm_cgen == st_tgen {
        return 0;
    }
    xpm_cok = 1;
    xpm_croot = root;
    xpm_cgen = st_tgen;
    xpm_cn = n;
    xpm_cp = p;
    let j = 0;
    while j < 64 fuel 64 {
        xpm_ck[j] = xpm_nb[j];
        j = j + 1;
    }
    let i = 0;
    let touch = 0;
    while i < 16 fuel 16 {
        let c = load64(s + 8 * (MM_CH + i));
        if c != 0 {
            touch = wadd(touch, load64(mm_at(c, MM_NB)));
        }
        i = i + 1;
    }
    return touch & 0;
}

// The walk cache after xpm_find(root, ..): the last branch it passed.
fn xpm_kept(root: XpmNode) -> u64 {
    if xpm_kn != 0 {
        xpm_keep(root, xpm_kn, xpm_kp, xpm_node(xpm_kn));
        xpm_kn = 0;
    }
    return 0;
}

// d[0..n) = s[0..n) for a leaf value (n <= R3_VMAX): 8 bytes a step, then
// the last 8 again (n >= 8), or byte by byte (n < 8).
// Budget: the static bound today; target 30 (est.): a leaf value of 33 to
// 110 bytes.
@insns(744) @span(d, n, s, n) @pre(n <= R3_VMAX) fn xpm_vcopy(d: u64, s: u64, n: u64) -> u64 {
    if n < 8 {
        let j = 0;
        while j < n && j < 8 fuel 8 {
            store8(d + j, load8(s + j));
            j = j + 1;
        }
        return n;
    }
    let i = 0;
    while i < n && i < R3_VMAX fuel 22 {
        if n - i < 8 {
            break;
        }
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    let e = n - 8;
    store64(mpt_sl(d, n, e, 8), load64(mpt_sl(s, n, e, 8)));
    return n;
}

// keccak256 of the n <= 33 bytes at a into h (canary 2's careless
// reference only): st_keccak256 runs keccak_jit's generated code through
// call2, which tl0c's count cannot follow.
@cost(350, "st_keccak256 of at most 33 bytes: one block, one Keccak-f[1600] permutation in keccak_jit's generated code, reached through call2; canary 2's path only") @span(a, n, h, 32) @pre(n <= 33) fn xpm_k(a: u64, n: u64, h: u64) -> u64 {
    st_keccak256(a, n, h);
    return 0;
}

// Leaf node s (its path from depth pos) as a LEAF answer.
// Budget: the static bound today; target 200 (est.): a LEAF answer: its key
// and value.
@insns(4501) @span(s, MM_NB, out, R3_SB) fn xpm_leaf_out(s: u64, pos: u64, out: u64) -> R3Sum {
    let pl = load64(s + 8 * MM_PL);
    if pl > 64 || wadd(pos, pl) != 64 {
        return R3Sum(xpm_bad());
    }
    xpm_set(mm_at(load64(s + 8 * MM_PA), pl), pl, pos);
    let vl = load64(s + 8 * MM_VL);
    if vl == 0 || vl > R3_VMAX {
        return R3Sum(xpm_bad());
    }
    xpm_pack(out, R3_SB, 0);
    pf_w64(out, R3_SB, 88, vl);
    xpm_vcopy(mpt_sl(out, R3_SB, 96, vl), mm_at(load64(s + 8 * MM_VA), vl), vl);
    xpm_count(2, 1);
    return R3Sum.Leaf;
}

// Budget: the static bound today; target 700 (est.): one question: the
// root, the key's nibbles, the walk and the answer.
@insns(28454481574) @span(owner, 32, key, 32, out, 288) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> R3Sum {
    xpm_count(0, 1);
    xpm_gen_ok();
    let ca = R3Sum.Empty;
    if d >= 1 && d <= 64 {
        if xpm_cxon == 1 && r3_inline == 0 {
            // from the copy: an inconsistency it met (xpm_cxbad) halts below
            ca = xpm_cx_sum(st, owner, key, d, out);
        } else {
            ca = xpm_tr_sum(st, owner, key, d, out);
        }
    }
    if d == 0 || d > 64 || xpm_cxbad != 0 {
        return R3Sum(xpm_bad());
    }
    return ca;
}

// r3p_sum from the tries (1 <= d <= 64): the walk from the trie's root.
@span(owner, 32, key, 32, out, 288) fn xpm_tr_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> R3Sum {
    let root = xpm_root(st, owner);
    xpm_unpack(key);
    let n = xpm_find(root, d);
    xpm_kept(root);
    if n == 0 {
        xpm_count(3, 1);
        return R3Sum.Empty;
    }
    let s = xpm_node(n);
    let t = MmKind(load64(s));
    let pos = xpm_fd;
    if t == MmKind.Leaf {
        return xpm_leaf_out(s, pos, out);
    }
    let c = n;
    let b = pos;
    if t == MmKind.Ext {
        // the sample takes the extension's nibbles; its branch is below
        let pl = load64(s + 8 * MM_PL);
        if pl > 64 {
            return R3Sum(xpm_bad());
        }
        xpm_set(mm_at(load64(s + 8 * MM_PA), pl), pl, pos);
        b = wadd(pos, pl);
        c = load64(s + 8 * MM_XC);
    }
    let cs = xpm_node(c);
    if load64(cs) != MmKind.Branch || b < d || b >= 64 {
        return R3Sum(xpm_bad());
    }
    let rl = load64(cs + 8 * MM_RL);
    if rl != 33 && xpm_canary != 2 {
        // an inline branch: its leaves, so r3 makes the reference itself
        xpm_count(4, 1);
        return R3Sum.Leaves;
    }
    xpm_pack(out, R3_SB, 0);
    pf_w64(out, R3_SB, 32, b);
    pf_w64(out, R3_SB, 40, 33);
    if rl == 33 {
        // the 33-byte reference as five words: the answer's bref field is 40 bytes
        let rd = mpt_sl(out, R3_SB, 48, 40);
        let rs = mpt_sl(cs, MM_NB, 8 * MM_REF, 40);
        store64(rd, load64(rs));
        store64(rd + 8, load64(rs + 8));
        store64(rd + 16, load64(rs + 16));
        store64(rd + 24, load64(rs + 24));
        store64(rd + 32, load64(rs + 32));
    } else {
        // canary 2: a hash of the inline encoding, as a careless store might
        if rl == 0 || rl > 33 {
            return R3Sum(xpm_bad());
        }
        pf_w8(out, R3_SB, 48, 0xa0);
        xpm_k(mpt_sl(cs, MM_NB, 8 * MM_REF, rl), rl, mpt_sl(out, R3_SB, 49, 32));
    }
    if xpm_canary == 1 {
        pf_w8(out, R3_SB, 49, pf_r8(out, R3_SB, 49) ^ 1);
    }
    xpm_count(1, 1);
    return R3Sum.Node;
}

// Every leaf under node n (its path starting at depth pos) into buf's
// entries from xpm_lvn on (key @0, value length @32, value @40).
@rec(XPM_REC) @span(buf, XPM_LVB) fn xpm_lv_r(r: u64, n: u64, pos: u64, buf: u64, cap: u64) -> u64 {
    if r == 0 || n == 0 {
        return xpm_bad();
    }
    let s = xpm_node(n);
    let t = MmKind(load64(s));
    if t == MmKind.Branch {
        if pos >= 64 {
            return xpm_bad();
        }
        let i = 0;
        while i < 16 fuel 16 {
            let c = load64(s + 8 * (MM_CH + i));
            if c != 0 {
                xpm_nb[pos] = i;
                xpm_lv_r(r - 1, c, pos + 1, buf, cap);
            }
            i = i + 1;
        }
        return 0;
    }
    let pl = load64(s + 8 * MM_PL);
    if pl > 64 {
        return xpm_bad();
    }
    xpm_set(mm_at(load64(s + 8 * MM_PA), pl), pl, pos);
    if t == MmKind.Ext {
        return xpm_lv_r(r - 1, load64(s + 8 * MM_XC), wadd(pos, pl), buf, cap);
    }
    if t != MmKind.Leaf || wadd(pos, pl) != 64 {
        return xpm_bad();
    }
    let k = xpm_lvn;
    if k >= cap || k >= R3_LVCAP {
        return xpm_bad();
    }
    let vl = load64(s + 8 * MM_VL);
    if vl == 0 || vl > R3_VMAX {
        return xpm_bad();
    }
    let e = k * R3_LE;
    xpm_pack(buf, XPM_LVB, e);
    pf_w64(buf, XPM_LVB, e + 32, vl);
    rlp_copy_from(buf, XPM_LVB, e + 40, mm_at(load64(s + 8 * MM_VA), vl), vl, 0, vl);
    xpm_lvn = k + 1;
    return 0;
}

@span(owner, 32, key, 32, buf, 917504) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    xpm_gen_ok();
    let cx = 0;
    let cn = 0;
    if d >= 1 && d <= 64 && xpm_cxon == 1 && r3_inline == 0 {
        cn = xpm_cx_leaves(st, owner, key, d, buf, cap);
        cx = 1;
    }
    if d == 0 || d > 64 || xpm_cxbad != 0 {
        return xpm_bad();
    }
    if cx == 1 {
        return cn;
    }
    let root = xpm_root(st, owner);
    xpm_unpack(key);
    let n = xpm_find(root, d);
    xpm_kept(root);
    xpm_lvn = 0;
    if n != 0 {
        xpm_lv_r(XPM_REC, n, xpm_fd, buf, cap);
    }
    xpm_count(5, xpm_lvn);
    return xpm_lvn;
}

// No v2 tries under the memory store: no bucket records.
@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    return 0;
}

@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    return 0;
}
unitless xpm_pack.off "a byte offset into out, left plain: its callers pass the literal 0 and tl0c folds that constant into the inlined body only for a u64 parameter, so an Off here changes the ELF";

// r3's eviction (store/r3.tl r3_evict): this provider keeps one view, so
// it refuses to move it and nothing is evicted.
@total fn r3p_advance(view: u64) -> u64 {
    return 1;
}
unitless r3p_advance.view "the provider's own view token (disk3: a store generation; the test driver: a slot index), not a quantity";

// r3's provider mode (store/r3.tl r3_pmode): this provider answers one
// way, so a mode changes nothing.
@total fn r3p_mode(m: u64) -> u64 {
    return 0;
}

// r3's read-ahead (store/r3.tl r3_pf_scan): this provider reads no device,
// so hints do nothing.
@total fn r3p_pf_open() -> u64 {
    return 0;
}

@total @span(h, 81920) fn r3p_prefetch(h: u64, n: u64) -> u64 {
    return 0;
}

// ---- the copy (TL_FULL_R3_DROP=1: store/state_r3.tl sr3_pool_drop) ----
// What the provider answers from, copied out of the tries right before r3's
// workers fork (xpm_cx_build), so the node pool's pages can be freed while
// they run: every trie's leaves in key order (keys, and value bytes behind
// an offset per leaf), its branches in pre-order (the trie's first leaf
// under the branch, the branch's depth, a bit for an inline encoding, and
// the 40 bytes at its cached reference, 33 of them the reference) and, for
// a trie of XPM_CXDIR leaves or more, a directory by its keys' first k
// nibbles (16^k + 1 entries: the first leaf and the first branch at or after
// each prefix). One region, mapped shared once at startup (xpm_cx_map), so
// the workers read the caller's pages; the caller writes it only before a
// fork. Tries: 0 the account trie, e + 1 the index's entry e.
// A question about the first d nibbles of key takes the trie's leaves under
// that prefix (the directory, then a binary search): none EMPTY, one LEAF,
// more the branch where their keys part (depth b, the common prefix of the
// first and the last), found by its first leaf and b: NODE with its
// reference, or LEAVES when its encoding is inline: as the walk answers
// (the sample key is the question's with nibbles d..b the branch's path).
// Header, 8 words a trie: 0 first leaf (global), 1 leaves, 2 first branch
// (global), 3 branches, 4 its directory's offset, 5 k (0: none). Every
// access is a checked slice of the region (mpt_sl). An inconsistency
// counts in xpm_cxbad instead of halting where it is found: the build then
// keeps no copy (the provider answers from the tries), and r3p_sum and
// r3p_leaves halt with the provider's error after an answer that met one.
const XPM_CXDIR = 64;             // leaves from which a trie has a directory
const XPM_CXB = 34359738368;      // the region's bytes (32 GiB of address space, untouched pages free)
const XPM_LMAX = 1099511627776;   // leaves, branches or directory entries at most (a loop's fuel)
var xpm_cxp: u64;                 // the region (0: none; xpm_cx_map)
var xpm_cxon: u64;                // 1: this process answers from the copy (forked workers only)
var xpm_cxnt: u64;                // tries copied
var xpm_cxk: u64;                 // offsets: keys, 32 bytes a leaf
var xpm_cxv: u64;                 // value offsets, a word a leaf and the end
var xpm_cxb: u64;                 // value bytes
var xpm_cxr: u64;                 // branches, 48 bytes each
var xpm_cxsz: u64;                // bytes the last build used
var xpm_cxns: u64;                // its ns
var xpm_cxn: u64;                 // builds
var xpm_cxbad: u64;               // inconsistencies the copy met (a build's: no copy; an answer's: r3p_sum and r3p_leaves halt)
// the build's cursors: leaves, branches and value bytes so far (global),
// and the trie's first leaf
var xpm_cl: u64;
var xpm_cb: u64;
var xpm_cv: u64;
var xpm_cl0: u64;
var xpm_clo: u64;                 // xpm_cx_range: the leaves [xpm_clo, xpm_chi) of the trie
var xpm_chi: u64;

// The region, once at startup (store/state_r3.tl sr3_cfg; tests): shared,
// untouched pages free.
@once fn xpm_cx_map() -> u64 {
    if xpm_cxp == 0 {
        xpm_cxp = os_shm(XPM_CXB, 0, R3S_HALT);
    }
    return 0;
}

// k bytes of the region from byte i (halts past its end). Without the
// region (never: the build and the answers run only once it is mapped) an
// inconsistency, and k bytes of a scratch block.
var xpm_cxz: [u8; 256];
@span(return, k) fn xpm_cx_at(i: u64, k: u64) -> u64 {
    if xpm_cxp == 0 {
        xpm_cx_err();
        return mpt_sl(bufaddr(xpm_cxz), 256, 0, k);
    }
    return mpt_sl(xpm_cxp, XPM_CXB, i, k);
}

// Answers from the tries again (the caller keeps them: state_r3.tl's
// Sr3Tries.Kept).
@total fn xpm_cx_none() -> u64 {
    xpm_cxon = 0;
    return 0;
}

// 1 when the processes forked from now on answer from the copy.
@total fn xpm_cx_on() -> u64 {
    return xpm_cxon;
}

// One inconsistency met (xpm_cxbad).
@total fn xpm_cx_err() -> u64 {
    xpm_cxbad = wadd(xpm_cxbad, 1);
    return 0;
}

// Tests: 1 to answer from the copy in this process (after xpm_cx_build).
@total fn xpm_cx_use(on: u64) -> u64 {
    xpm_cxon = on & 1;
    return 0;
}

// The copy's counters: 0 bytes used, 1 build ns, 2 builds, 3 tries.
@total fn xpm_cx_stat(i: u64) -> u64 {
    if i == 0 { return xpm_cxsz; }
    if i == 1 { return xpm_cxns; }
    if i == 2 { return xpm_cxn; }
    if i == 3 { return xpm_cxnt; }
    return 0;
}

// Trie t's root node at the base (0: empty).
fn xpm_cx_root(t: u64) -> u64 {
    if t == 0 {
        return st_atrie;
    }
    if t > XPM_DCAP {
        return xpm_cx_err();
    }
    return xpm_dn[t - 1];
}

// A directory's k for a trie of n leaves (0: none): about four leaves a
// prefix, at most 6 nibbles.
@total fn xpm_cx_kof(n: u64) -> u64 {
    if n < XPM_CXDIR {
        return 0;
    }
    let k = 1;
    let w = 64;
    while k < 6 && wmul(w, 16) <= n fuel 6 {
        w = wmul(w, 16);
        k = k + 1;
    }
    return k;
}

// The first k <= 6 nibbles of the 32-byte key at p.
@span(p, 32) fn xpm_cx_pre(p: u64, k: u64) -> u64 {
    if k > 6 {
        return 0;
    }
    let v = (load8(p) << 16) | (load8(p + 1) << 8) | load8(p + 2);
    return v >> (24 - 4 * k);
}

// Leaf i's key (global numbering).
@span(return, 32) fn xpm_cx_key(i: u64) -> u64 {
    return xpm_cx_at(wadd(xpm_cxk, wmul(i, 32)), 32);
}

// Header word w of trie t (the account trie 0).
fn xpm_cx_h(t: u64, w: u64) -> u64 {
    return load64(xpm_cx_at(wadd(wmul(t, 64), wmul(w & 7, 8)), 8));
}

@total fn xpm_cx_hset(t: u64, w: u64, v: u64) -> u64 {
    if xpm_cxp == 0 {
        return 0;
    }
    store64(xpm_cx_at(wadd(wmul(t, 64), wmul(w & 7, 8)), 8), v);
    return 0;
}

// Node n's subtrie (its path from depth pos) counted (w 0: leaves, branches
// and value bytes into the cursors) or copied (w 1).
@rec(XPM_REC) fn xpm_cx_r(r: u64, n: u64, pos: u64, w: u64) -> u64 {
    if r == 0 || n == 0 {
        return xpm_cx_err();
    }
    let s = xpm_node(n);
    let t = MmKind(load64(s));
    if t == MmKind.Branch {
        if pos >= 64 {
            return xpm_cx_err();
        }
        if w == 1 {
            let q = xpm_cx_at(wadd(xpm_cxr, wmul(xpm_cb, 48)), 48);
            let inl = 0;
            if load64(s + 8 * MM_RL) != 33 {
                inl = 64;
            }
            store64(q, (wsub(xpm_cl, xpm_cl0) << 8) | inl | pos);
            let rs = mpt_sl(s, MM_NB, 8 * MM_REF, 40);
            store64(q + 8, load64(rs));
            store64(q + 16, load64(rs + 8));
            store64(q + 24, load64(rs + 16));
            store64(q + 32, load64(rs + 24));
            store64(q + 40, load64(rs + 32));
        }
        xpm_cb = wadd(xpm_cb, 1);
        let i = 0;
        while i < 16 fuel 16 {
            let c = load64(s + 8 * (MM_CH + i));
            if c != 0 {
                xpm_nb[pos] = i;
                xpm_cx_r(r - 1, c, pos + 1, w);
            }
            i = i + 1;
        }
        return 0;
    }
    let pl = load64(s + 8 * MM_PL);
    if pl > 64 || pos > 64 - pl {
        return xpm_cx_err();
    }
    if t == MmKind.Ext {
        if w == 1 {
            xpm_set(mm_at(load64(s + 8 * MM_PA), pl), pl, pos);
        }
        return xpm_cx_r(r - 1, load64(s + 8 * MM_XC), wadd(pos, pl), w);
    }
    if t != MmKind.Leaf || wadd(pos, pl) != 64 {
        return xpm_cx_err();
    }
    let vl = load64(s + 8 * MM_VL);
    if vl == 0 || vl > R3_VMAX {
        return xpm_cx_err();
    }
    if w == 1 {
        xpm_set(mm_at(load64(s + 8 * MM_PA), pl), pl, pos);
        let kp = xpm_cx_key(xpm_cl);
        let j = 0;
        while j < 32 fuel 32 {
            store8(kp + j, (xpm_nb[2 * j] << 4) | (xpm_nb[2 * j + 1] & 15));
            j = j + 1;
        }
        store64(xpm_cx_at(wadd(xpm_cxv, wmul(xpm_cl, 8)), 8), xpm_cv);
        let va = mm_at(load64(s + 8 * MM_VA), vl);
        let vd = xpm_cx_at(wadd(xpm_cxb, xpm_cv), vl);
        let k = 0;
        while k < vl && k < R3_VMAX fuel 176 {
            store8(vd + k, load8(va + k));
            k = k + 1;
        }
    }
    xpm_cl = wadd(xpm_cl, 1);
    xpm_cv = wadd(xpm_cv, vl);
    return 0;
}

// Directory entry p of the directory at offset dir: its first leaf (w 0)
// or first branch (w 1).
fn xpm_cx_d(dir: u64, p: u64, w: u64) -> u64 {
    return load64(xpm_cx_at(wadd(dir, wadd(wmul(p, 16), wmul(w & 1, 8))), 8));
}

// Trie t's directory from its copied leaves and branches.
fn xpm_cx_dir(t: u64) -> u64 {
    let k = xpm_cx_h(t, 5);
    if k == 0 || k > 6 {
        return 0;
    }
    let nb = 1 << (4 * k);
    let l0 = xpm_cx_h(t, 0);
    let n = xpm_cx_h(t, 1);
    let nbr = xpm_cx_h(t, 3);
    let rb = wadd(xpm_cxr, wmul(xpm_cx_h(t, 2), 48));
    let dir = xpm_cx_h(t, 4);
    let li = 0;
    let bi = 0;
    let p = 0;
    while p <= nb && p <= 16777216 fuel 16777217 {
        while li < n && li < XPM_LMAX fuel XPM_LMAX {
            if p < nb {
                let kl = xpm_cx_key(wadd(l0, li));
                if xpm_cx_pre(kl, k) >= p {
                    break;
                }
            }
            li = li + 1;
        }
        while bi < nbr && bi < XPM_LMAX fuel XPM_LMAX {
            let qb = xpm_cx_at(wadd(rb, wmul(bi, 48)), 8);
            if (load64(qb) >> 8) >= li {
                break;
            }
            bi = bi + 1;
        }
        let e = xpm_cx_at(wadd(dir, wmul(p, 16)), 16);
        store64(e, li);
        store64(e + 8, bi);
        p = p + 1;
    }
    return 0;
}

// The copy of the tries at this base (the index just built: xpm_ix_build),
// into the region: 0, or 1 when there is none or it does not fit (the
// provider then answers from the tries). Answers from it in every process
// forked after (xpm_cxon), not in this one's inline engine.
fn xpm_cx_build() -> u64 {
    xpm_cxon = 0;
    xpm_cxbad = 0;
    if xpm_cxp == 0 {
        return 1;
    }
    let t0 = r3s_now();
    let nt = wadd(xpm_de, 1);
    let hsz = wmul(nt, 64);
    if nt > XPM_DCAP || hsz > XPM_CXB {
        return 1;
    }
    // the counts, a trie at a time
    let nl = 0;
    let nbr = 0;
    let nv = 0;
    let nd = 0;
    let t = 0;
    while t < nt && t <= XPM_DCAP fuel 16777217 {
        xpm_cl = 0;
        xpm_cb = 0;
        xpm_cv = 0;
        let n = xpm_cx_root(t);
        if n != 0 {
            xpm_cx_r(XPM_REC, n, 0, 0);
        }
        let k = xpm_cx_kof(xpm_cl);
        xpm_cx_hset(t, 0, nl);
        xpm_cx_hset(t, 1, xpm_cl);
        xpm_cx_hset(t, 2, nbr);
        xpm_cx_hset(t, 3, xpm_cb);
        xpm_cx_hset(t, 4, nd);
        xpm_cx_hset(t, 5, k);
        if k > 0 && k <= 6 {
            nd = wadd(nd, wmul(wadd(1 << (4 * k), 1), 16));
        }
        nl = wadd(nl, xpm_cl);
        nbr = wadd(nbr, xpm_cb);
        nv = wadd(nv, xpm_cv);
        t = t + 1;
    }
    let ko = hsz;
    let vo = wadd(ko, wmul(nl, 32));
    let bo = wadd(vo, wmul(wadd(nl, 1), 8));
    let ro = wadd(bo, wadd(nv & 18446744073709551608, 16));
    let dob = wadd(ro, wmul(nbr, 48));
    let end = wadd(dob, nd);
    if nl > XPM_LMAX || nbr > XPM_LMAX || nv > XPM_LMAX || nd > XPM_LMAX || end > XPM_CXB {
        return 1;
    }
    xpm_cxk = ko;
    xpm_cxv = vo;
    xpm_cxb = bo;
    xpm_cxr = ro;
    // the copy, a trie at a time, then its directory
    xpm_cl = 0;
    xpm_cb = 0;
    xpm_cv = 0;
    t = 0;
    while t < nt && t <= XPM_DCAP fuel 16777217 {
        xpm_cl0 = xpm_cl;
        let n = xpm_cx_root(t);
        if n != 0 {
            xpm_cx_r(XPM_REC, n, 0, 1);
        }
        if xpm_cxbad != 0 || xpm_cl != wadd(xpm_cx_h(t, 0), xpm_cx_h(t, 1)) {
            xpm_cxbad = 0;
            return 1;
        }
        xpm_cx_hset(t, 4, wadd(dob, xpm_cx_h(t, 4)));
        xpm_cx_dir(t);
        t = t + 1;
    }
    store64(xpm_cx_at(wadd(vo, wmul(nl, 8)), 8), xpm_cv);
    if xpm_cxbad != 0 {
        xpm_cxbad = 0;
        return 1;
    }
    xpm_cxnt = nt;
    xpm_cxsz = end;
    xpm_cxns = wsub(r3s_now(), t0);
    xpm_cxn = wadd(xpm_cxn, 1);
    xpm_cxon = 1;
    return 0;
}

// The first d nibbles of the 32-byte key at p against xpm_nb's: 0 below, 1
// equal, 2 above.
@span(p, 32) fn xpm_cx_cmp(p: u64, d: u64) -> u64 {
    let j = 0;
    while j < d && j < 64 fuel 64 {
        let b = load8(p + j / 2);
        let x = b >> 4;
        if j % 2 == 1 {
            x = b & 15;
        }
        let y = xpm_nb[j];
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        j = j + 1;
    }
    return 1;
}

// Trie t's leaves under the first d nibbles of xpm_nb: [xpm_clo, xpm_chi)
// (the trie's own numbering); their count.
fn xpm_cx_range(t: u64, d: u64) -> u64 {
    let l0 = xpm_cx_h(t, 0);
    let n = xpm_cx_h(t, 1);
    let k = xpm_cx_h(t, 5);
    let a = 0;
    let b = n;
    if k > 0 && k <= 6 {
        let dir = xpm_cx_h(t, 4);
        let m = d;
        if m > k {
            m = k;
        }
        let p = 0;
        let j = 0;
        while j < m && j < 6 fuel 6 {
            p = (p << 4) | (xpm_nb[j] & 15);
            j = j + 1;
        }
        let pa = p;
        let pb = wadd(p, 1);
        let i = m;
        while i < k && i < 6 fuel 6 {
            pa = wmul(pa, 16);
            pb = wmul(pb, 16);
            i = i + 1;
        }
        a = xpm_cx_d(dir, pa, 0);
        b = xpm_cx_d(dir, pb, 0);
        if d <= k {
            xpm_clo = a;
            xpm_chi = b;
            return wsub(b, a);
        }
    }
    // the first leaf not below the prefix, then the first above it
    let s = xpm_cx_lb(l0, a, b, d, 0);
    let z = xpm_cx_lb(l0, s, b, d, 1);
    xpm_clo = s;
    xpm_chi = z;
    return wsub(z, s);
}

// The first leaf in [a, b) of the trie whose leaves start at l0 (global)
// whose first d nibbles compare above want (xpm_cx_cmp: 0 below, 1 equal),
// or b.
fn xpm_cx_lb(l0: u64, a: u64, b: u64, d: u64, want: u64) -> u64 {
    let lo = a;
    let hi = b;
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let km = xpm_cx_key(wadd(l0, mid));
        if xpm_cx_cmp(km, d) <= want {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
        it = it + 1;
    }
    return lo;
}

// The nibble depth where the 32-byte keys at p and q part (64: equal).
@span(p, 32, q, 32) fn xpm_cx_lcp(p: u64, q: u64) -> u64 {
    let j = 0;
    while j < 32 fuel 32 {
        let x = load8(p + j);
        let y = load8(q + j);
        if x != y {
            if (x >> 4) != (y >> 4) {
                return 2 * j;
            }
            return 2 * j + 1;
        }
        j = j + 1;
    }
    return 64;
}

// Trie t's branch over its leaves from lo at depth b: its 48-byte record
// (halts when there is none).
@span(return, 48) fn xpm_cx_br(t: u64, lo: u64, b: u64) -> u64 {
    let nbr = xpm_cx_h(t, 3);
    let rb = wadd(xpm_cxr, wmul(xpm_cx_h(t, 2), 48));
    let k = xpm_cx_h(t, 5);
    let a = 0;
    let z = nbr;
    if k > 0 && k <= 6 {
        let kl = xpm_cx_key(wadd(xpm_cx_h(t, 0), lo));
        let p = xpm_cx_pre(kl, k);
        let dir = xpm_cx_h(t, 4);
        a = xpm_cx_d(dir, p, 1);
        z = xpm_cx_d(dir, wadd(p, 1), 1);
    }
    let hi = z;
    let it = 0;
    while a < hi && it < 64 fuel 64 {
        let mid = wadd(a, wsub(hi, a) / 2);
        let qm = xpm_cx_at(wadd(rb, wmul(mid, 48)), 8);
        if (load64(qm) >> 8) < lo {
            a = wadd(mid, 1);
        } else {
            hi = mid;
        }
        it = it + 1;
    }
    it = 0;
    while a < z && it < 64 fuel 64 {
        let q = xpm_cx_at(wadd(rb, wmul(a, 48)), 48);
        let w = load64(q);
        if (w >> 8) != lo {
            break;
        }
        if (w & 63) == b {
            return q;
        }
        a = wadd(a, 1);
        it = it + 1;
    }
    xpm_cx_err();
    return xpm_cx_at(0, 48);
}

// The trie asked about, as its number + 1 (0: an owner without storage at
// the base).
@span(owner, 32) fn xpm_cx_tr(st: u64, owner: u64) -> u64 {
    if st == 0 {
        return 1;
    }
    let e = xpm_owner(owner);
    if e == 0 {
        return 0;
    }
    if e >= xpm_cxnt {
        xpm_cx_err();
        return 0;
    }
    return wadd(e, 1);
}

// Leaf g's value (global numbering): its offset into xpm_cxb's bytes, its
// length in xpm_cvl.
var xpm_cvl: u64;
fn xpm_cx_val(g: u64) -> u64 {
    let v = xpm_cx_at(wadd(xpm_cxv, wmul(g, 8)), 16);
    let v0 = load64(v);
    let vl = wsub(load64(v + 8), v0);
    xpm_cvl = vl;
    if vl == 0 || vl > R3_VMAX {
        xpm_cvl = 1;
        xpm_cx_err();
    }
    return wadd(xpm_cxb, v0);
}

// r3p_sum from the copy (xpm_cxon): the same answer as the walk's.
@span(owner, 32, key, 32, out, 288) fn xpm_cx_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> R3Sum {
    let t1 = xpm_cx_tr(st, owner);
    xpm_unpack(key);
    if t1 == 0 {
        xpm_count(3, 1);
        return R3Sum.Empty;
    }
    let t = t1 - 1;
    let c = xpm_cx_range(t, d);
    if c == 0 {
        xpm_count(3, 1);
        return R3Sum.Empty;
    }
    let g = wadd(xpm_cx_h(t, 0), xpm_clo);
    let kp = xpm_cx_key(g);
    if c == 1 {
        let vo = xpm_cx_val(g);
        let vl = xpm_cvl;
        if vl == 0 || vl > R3_VMAX {
            xpm_cx_err();
            return R3Sum.Empty;
        }
        pf_w64(out, R3_SB, 0, load64(kp));
        pf_w64(out, R3_SB, 8, load64(kp + 8));
        pf_w64(out, R3_SB, 16, load64(kp + 16));
        pf_w64(out, R3_SB, 24, load64(kp + 24));
        pf_w64(out, R3_SB, 88, vl);
        let vs = xpm_cx_at(vo, vl);
        let j = 0;
        while j < vl && j < R3_VMAX fuel 176 {
            pf_w8(out, R3_SB, 96 + j, load8(vs + j));
            j = j + 1;
        }
        xpm_count(2, 1);
        return R3Sum.Leaf;
    }
    let kz = xpm_cx_key(wadd(g, wsub(c, 1)));
    let b = xpm_cx_lcp(kp, kz);
    if b < d || b >= 64 {
        xpm_cx_err();
        return R3Sum.Empty;
    }
    let q = xpm_cx_br(t, xpm_clo, b);
    if ((load64(q) >> 6) & 1) == 1 && xpm_canary != 2 {
        xpm_count(4, 1);
        return R3Sum.Leaves;
    }
    // the sample: the question's key with nibbles d..b the branch's path
    let j = d;
    while j < b && j < 64 fuel 64 {
        let x = load8(kp + j / 2);
        if j % 2 == 0 {
            xpm_nb[j] = x >> 4;
        } else {
            xpm_nb[j] = x & 15;
        }
        j = j + 1;
    }
    xpm_pack(out, R3_SB, 0);
    pf_w64(out, R3_SB, 32, b);
    pf_w64(out, R3_SB, 40, 33);
    pf_w64(out, R3_SB, 48, load64(q + 8));
    pf_w64(out, R3_SB, 56, load64(q + 16));
    pf_w64(out, R3_SB, 64, load64(q + 24));
    pf_w64(out, R3_SB, 72, load64(q + 32));
    pf_w64(out, R3_SB, 80, load64(q + 40));
    if xpm_canary == 1 || xpm_canary == 3 {
        pf_w8(out, R3_SB, 49, pf_r8(out, R3_SB, 49) ^ 1);
    }
    xpm_count(1, 1);
    return R3Sum.Node;
}

// r3p_leaves from the copy: the leaves under the prefix in key order.
@span(owner, 32, key, 32, buf, 917504) fn xpm_cx_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    let t1 = xpm_cx_tr(st, owner);
    xpm_unpack(key);
    xpm_lvn = 0;
    if t1 != 0 {
        let t = t1 - 1;
        xpm_cx_range(t, d);
        let l0 = xpm_cx_h(t, 0);
        let i = xpm_clo;
        let it = 0;
        while i < xpm_chi && it <= R3_LVCAP fuel 4097 {
            it = it + 1;
            let k = xpm_lvn;
            if k >= cap || k >= R3_LVCAP {
                return xpm_cx_err();
            }
            let g = wadd(l0, i);
            let kp = xpm_cx_key(g);
            let vo = xpm_cx_val(g);
            let vl = xpm_cvl;
            if vl == 0 || vl > R3_VMAX {
                return xpm_cx_err();
            }
            let e = k * R3_LE;
            pf_w64(buf, XPM_LVB, e, load64(kp));
            pf_w64(buf, XPM_LVB, e + 8, load64(kp + 8));
            pf_w64(buf, XPM_LVB, e + 16, load64(kp + 16));
            pf_w64(buf, XPM_LVB, e + 24, load64(kp + 24));
            pf_w64(buf, XPM_LVB, e + 32, vl);
            let vs = xpm_cx_at(vo, vl);
            let j = 0;
            while j < vl && j < R3_VMAX fuel 176 {
                pf_w8(buf, XPM_LVB, e + 40 + j, load8(vs + j));
                j = j + 1;
            }
            xpm_lvn = k + 1;
            i = wadd(i, 1);
        }
    }
    xpm_count(5, xpm_lvn);
    return xpm_lvn;
}
