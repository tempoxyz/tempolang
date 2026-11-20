// eng_layers.tl: eng.tl's unfinalized block layers (prefix ly_), and the
// trie store's tdb_* seam over kv.tl with those layers read through. Build
// it in eng.tl's builds right after store/eng.tl, in place of
// store/tdb_kv.tl (it calls eng.tl's checked kv forwarders).
//
// A layer is one block's frozen writes (eng_stage_end): exactly the kv
// records eng_commit would have staged for that block (accounts and
// preimages, slots, trie node puts and deletes from td_stage, code), plus
// one wipe marker per eng_del_account. Every record is a version of its
// (table, key), tagged with the layer's block:
//
//   key node (LY_KN bytes, one per distinct (table, key) in any layer), in
//   one skip list ordered as kv orders keys (table, then the key bytes, a
//   prefix first): +0 table, +8 klen, +16 key (64, zero padded), +80
//   newest version, +88 levels, +96 next[LY_LV], +224 commit stamp, +232
//   work-list link. Table 0 (never a kv table) holds the wipe markers,
//   keyed by hashed address.
//   version (LY_VH-byte header, then the value): +0 block, +8 vlen, +16
//   next older version of the key, +24 key node, +32 next record of the
//   same layer, +40 kind (LY_PUT, LY_DEL, or LY_DEAD: replaced within its
//   own layer), +48 size class. A key's versions are newest first.
//
// The view at block v (layers <= v over the committed state): a key's
// newest version with block <= v; none: kv. Tables 2 and 4 (storage
// leaves and nodes, keyed by hashed address first) also honour wipes:
// when the account's newest wipe marker <= v is at block w, its versions
// older than w and every kv record under the account are hidden. Ordered
// reads (tdb_seek / tdb_next, what td_trie_root walks) merge kv's cursor
// with the skip list, the layer winning on equal keys, deletes and hidden
// records skipped; a kv cursor under a wiped account jumps past it with
// one seek. So td_trie_root over the view of the newest layer computes
// the next layer's root with the same trie reads a commit-per-block
// engine makes (O(the block's writes) of them, each O(log records) in the
// skip list): the trie nodes of layer N - 1 are its records, read
// through, never copied.
//
// Memory: one pool carved once per process from the arena, LY_SHARE of
// eng_open's RAM budget (a quarter of ram_mib, at least 1 MiB;
// eng_config_layers overrides it; kv's page pool takes half), in five
// size classes (64, 128, 256, 640, 1088 bytes) with free lists. A write
// that finds the pool full sets ly_oom; eng_stage_end then drops the
// partial layer and returns 9. Layers live in RAM only: eng_close, a crash
// or a restart drops them (the committed state stays).

const LY_KN = 256;
const LY_VH = 56;
const LY_LV = 16;
const LY_LE = 48;
const LY_LMAX = 65536;
const LY_PUT = 0;
const LY_DEL = 1;
const LY_DEAD = 2;
const LY_VMAX = 1032;
const LY_SHARE = 4;

var ly_pool: u64;   // the pool's first byte, 0 before ly_init
var ly_pend: u64;   // one past its last byte
var ly_bump: u64;
var ly_fl: [u64; 5];
var ly_head: u64;   // the skip list's head node
var ly_rng: u64;
// LY_LMAX layers of LY_LE bytes, oldest first: +0 block, +8 newest record,
// +16 root (32)
var ly_lay: [u8; 3145728];
var ly_nl: u64;
var ly_upd: [u64; 16];
var ly_kb: [u8; 64];   // a written or read key, zero padded
var ly_kn: [u8; 64];   // a key for ly_remove's and ly_wipe_at's searches
var ly_kk: [u8; 64];   // the kv cursor's key, zero padded
var ly_kx: [u8; 64];   // ly_kv_past's seek key
var ly_cfg: u64;       // eng_config_layers (MiB), 0: ram_mib / LY_SHARE
// writes: 1 routes eng.tl's staged records and td_stage into the newest layer
var ly_won: u64;
var ly_oom: u64;
// reads: 1 routes tdb_* reads through the view at ly_vb
var ly_von: u64;
var ly_vb: u64;
// the ordered cursor: ly_cm 0 kv only, 1 merged; ly_cs the current key's
// source (1 kv, 2 the layer record ly_cr), ly_ceq: kv is at the same key
var ly_cm: u64;
var ly_ct: u64;
var ly_kok: u64;
var ly_kkl: u64;
var ly_ovn: u64;
var ly_cs: u64;
var ly_cr: u64;
var ly_ceq: u64;
var ly_stamp: u64;
var ly_wl: u64;
// DST only (0 in production): 6 a view reads through the layers' deletes
// (a deleted key shows its older value), 7 a view ignores wipe markers
var ly_canary: u64;
// stats
var ly_used: u64;
var ly_hi: u64;
var ly_n_recs: u64;
var ly_n_reads: u64;

// --- pool -----------------------------------------------------------------------

@trusted("ly_pool..ly_pend is ly_init's arena block (eng_alloc); p + n is checked to lie inside it; halts otherwise") @span(return, n) fn ly_at(p: u64, n: u64) -> u64 {
    if ly_pool == 0 || p < ly_pool || p > ly_pend || n > ly_pend - p {
        eng_halt(ENG_HALT);
    }
    return p;
}

@span(return, LY_KN) fn ly_nd(p: u64) -> u64 {
    return ly_at(p, LY_KN);
}

@span(return, LY_VH) fn ly_vr(p: u64) -> u64 {
    return ly_at(p, LY_VH);
}

@span(return, LY_LE) fn ly_le(i: u64) -> u64 {
    if i >= LY_LMAX {
        eng_halt(ENG_HALT);
        return bufaddr(ly_lay);
    }
    return bufaddr(ly_lay) + LY_LE * i;
}

@total fn ly_cls(vl: u64) -> u64 {
    if vl <= 8 {
        return 0;
    }
    if vl <= 72 {
        return 1;
    }
    if vl <= 200 {
        return 2;
    }
    if vl <= 584 {
        return 3;
    }
    return 4;
}

@total fn ly_csz(c: u64) -> u64 {
    if c == 0 {
        return 64;
    }
    if c == 1 {
        return 128;
    }
    if c == 2 {
        return 256;
    }
    if c == 3 {
        return 640;
    }
    return 1088;
}

// A block of class c, or 0 (ly_oom set) when the pool is full.
fn ly_alloc(c: u64) -> u64 {
    if c > 4 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let sz = ly_csz(c);
    let f = ly_fl[c];
    if f != 0 {
        let fp = ly_at(f, 8);
        ly_fl[c] = load64(fp);
        ly_used = wadd(ly_used, sz);
        if ly_used > ly_hi {
            ly_hi = ly_used;
        }
        return f;
    }
    let b = ly_bump;
    if b < ly_pool || b > ly_pend || sz > ly_pend - b {
        ly_oom = 1;
        return 0;
    }
    ly_bump = b + sz;
    ly_used = wadd(ly_used, sz);
    if ly_used > ly_hi {
        ly_hi = ly_used;
    }
    return b;
}

fn ly_free(p: u64, c: u64) -> u64 {
    if c > 4 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let q = ly_at(p, 8);
    store64(q, ly_fl[c]);
    ly_fl[c] = p;
    let sz = ly_csz(c);
    if ly_used >= sz {
        ly_used = ly_used - sz;
    }
    return 0;
}

// The pool, once per process: ram_mib / LY_SHARE MiB (or eng_config_layers'),
// at least 1 MiB.
fn ly_init(ram_mib: u64) -> u64 {
    if ly_pool != 0 {
        return 0;
    }
    let mib = ram_mib / LY_SHARE;
    if ly_cfg != 0 {
        mib = ly_cfg;
    }
    if mib < 1 {
        mib = 1;
    }
    if mib > 1048576 {
        mib = 1048576;
    }
    let n = mib * 1048576;
    let p = eng_alloc(n);
    ly_pool = p;
    ly_pend = wadd(p, n);
    ly_reset();
    return 0;
}

// Drop every layer: the pool is empty again.
fn ly_reset() -> u64 {
    ly_nl = 0;
    ly_won = 0;
    ly_von = 0;
    ly_oom = 0;
    ly_cm = 0;
    ly_used = 0;
    ly_n_recs = 0;
    ly_wl = 0;
    let c = 0;
    while c < 5 fuel 5 {
        ly_fl[c] = 0;
        c = c + 1;
    }
    ly_head = 0;
    if ly_pool == 0 {
        return 0;
    }
    ly_bump = ly_pool;
    ly_rng = 0x9E3779B97F4A7C15;
    let h = ly_alloc(2);
    if h == 0 {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_z(ly_nd(h), LY_KN);
    ly_head = h;
    return 0;
}

// --- skip list --------------------------------------------------------------------

// Node n against (t, k[0..kl)) in kv's order: 0 n first, 1 equal, 2 n after.
@span(n, LY_KN, k, 64) fn ly_cmp(n: u64, t: u64, k: u64, kl: u64) -> u64 {
    let nt = load64(n);
    if nt < t {
        return 0;
    }
    if nt > t {
        return 2;
    }
    let nl = load64(n + 8);
    let m = nl;
    if kl < m {
        m = kl;
    }
    let i = 0;
    while i < m && i < 64 fuel 64 {
        let a = load8(n + 16 + i);
        let b = load8(k + i);
        if a != b {
            if a < b {
                return 0;
            }
            return 2;
        }
        i = i + 1;
    }
    if nl < kl {
        return 0;
    }
    if nl > kl {
        return 2;
    }
    return 1;
}

// The first node >= (t, k, kl), or 0; ly_upd[l] is the last node before it
// at level l.
@span(k, 64) fn ly_search(t: u64, k: u64, kl: u64) -> u64 {
    let x = ly_head;
    let l = LY_LV;
    let lc1 = 0;
    while l > 0 && lc1 < LY_LV fuel LY_LV {
        lc1 = lc1 + 1;
        l = l - 1;
        let s = 0;
        while s < ENG_FUEL fuel ENG_FUEL {
            let nx = 0;
            if l < LY_LV {
                nx = load64(ly_nd(x) + 96 + 8 * l);
            }
            if nx == 0 {
                break;
            }
            if ly_cmp(ly_nd(nx), t, k, kl) != 0 {
                break;
            }
            x = nx;
            s = s + 1;
        }
        if l < LY_LV {
            ly_upd[l] = x;
        }
    }
    return load64(ly_nd(x) + 96);
}

// The node of exactly (t, k, kl), or 0.
@span(k, 64) fn ly_find(t: u64, k: u64, kl: u64) -> u64 {
    let n = ly_search(t, k, kl);
    if n == 0 {
        return 0;
    }
    if ly_cmp(ly_nd(n), t, k, kl) != 1 {
        return 0;
    }
    return n;
}

// 1 + the number of 1-in-4 draws that come up in a row (at most LY_LV).
fn ly_level() -> u64 {
    let x = ly_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    ly_rng = x;
    let lv = 1;
    while lv < LY_LV && (x & 3) == 0 fuel LY_LV {
        lv = lv + 1;
        x = x >> 2;
    }
    return lv;
}

// A new node for (t, k, kl) after ly_search(t, k, kl); 0 when the pool is
// full.
@span(k, 64) fn ly_insert(t: u64, k: u64, kl: u64) -> u64 {
    let p = ly_alloc(2);
    if p == 0 {
        return 0;
    }
    let n = ly_nd(p);
    eng_z(n, LY_KN);
    store64(n, t);
    store64(n + 8, kl);
    eng_cp(n + 16, k, 64);
    let lv = ly_level();
    store64(n + 88, lv);
    let i = 0;
    while i < lv && i < LY_LV fuel LY_LV {
        let u = ly_nd(ly_upd[i]);
        store64(n + 96 + 8 * i, load64(u + 96 + 8 * i));
        store64(u + 96 + 8 * i, p);
        i = i + 1;
    }
    return p;
}

// Unlink node p (no versions left) and free it.
fn ly_remove(p: u64) -> u64 {
    let n = ly_nd(p);
    let kn = bufaddr(ly_kn);
    eng_cp(kn, n + 16, 64);
    let f = ly_search(load64(n), kn, load64(n + 8));
    if f != p {
        eng_halt(ENG_HALT);
        return 0;
    }
    let lv = load64(n + 88);
    let i = 0;
    while i < lv && i < LY_LV fuel LY_LV {
        let u = ly_nd(ly_upd[i]);
        if load64(u + 96 + 8 * i) == p {
            store64(u + 96 + 8 * i, load64(n + 96 + 8 * i));
        }
        i = i + 1;
    }
    ly_free(p, 2);
    return 0;
}

// --- versions ---------------------------------------------------------------------

// Node n's newest version at block <= v, or 0; with w != 0 (the account's
// wipe block), 0 when that version is older than w.
fn ly_vis(n: u64, v: u64, w: u64) -> u64 {
    let r = load64(ly_nd(n) + 80);
    let found = 0;
    let lc2 = 0;
    while r != 0 && found == 0 && lc2 < ENG_FUEL fuel ENG_FUEL {
        lc2 = lc2 + 1;
        let rp = ly_vr(r);
        let rb = load64(rp);
        let rk = load64(rp + 40);
        let nx = load64(rp + 16);
        if rb <= v && (ly_canary != 6 || rk != LY_DEL) {
            found = r;
        } else {
            r = nx;
        }
    }
    if found != 0 && w != 0 {
        if load64(ly_vr(found)) < w {
            return 0;
        }
    }
    return found;
}

// The newest wipe block <= v of the account whose hashed address is k's
// first 32 bytes, or 0.
@span(k, 64) fn ly_wipe_at(k: u64, v: u64) -> u64 {
    if ly_canary == 7 {
        return 0;
    }
    let kb = bufaddr(ly_kn);
    eng_cp(kb, k, 32);
    eng_z(kb + 32, 32);
    let n = ly_find(0, kb, 32);
    if n == 0 {
        return 0;
    }
    let r = ly_vis(n, v, 0);
    if r == 0 {
        return 0;
    }
    return load64(ly_vr(r));
}

// Is (t, k) keyed by a hashed address (storage leaves and nodes)?
@total fn ly_stor(t: u64, kl: u64) -> u64 {
    if (t == 2 || t == 4) && kl >= 32 {
        return 1;
    }
    return 0;
}

@span(v, vl) fn ly_wval(r: u64, v: u64, vl: u64) -> u64 {
    if vl == 0 {
        return 0;
    }
    let d = ly_at(wadd(r, LY_VH), vl);
    eng_cp(d, v, vl);
    return 0;
}

// A put (del 0) or delete (del 1) of (t, k[0..kl)) into the newest layer,
// as a version at its block; 0, or 9 (ly_oom) when the pool is full.
@span(k, 64, v, vl) fn ly_write(t: u64, k: u64, kl: u64, v: u64, vl: u64, del: u64) -> u64 {
    let nl = ly_nl;
    if nl == 0 || vl > LY_VMAX || kl > 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let le = ly_le(nl - 1);
    let ver = load64(le);
    let n = ly_find(t, k, kl);
    if n == 0 {
        ly_search(t, k, kl);
        n = ly_insert(t, k, kl);
        if n == 0 {
            ly_oom = 1;
            return 9;
        }
    }
    let c = 0;
    if del == 0 {
        c = ly_cls(vl);
    }
    let np = ly_nd(n);
    let h = load64(np + 80);
    if h != 0 {
        let hp = ly_vr(h);
        if load64(hp) == ver {
            if load64(hp + 48) == c {
                store64(hp + 8, vl);
                store64(hp + 40, del);
                ly_wval(h, v, vl);
                return 0;
            }
            // replaced within its layer: off the key's chain, freed with
            // the layer
            store64(hp + 40, LY_DEAD);
            store64(np + 80, load64(hp + 16));
            if ly_n_recs > 0 {
                ly_n_recs = ly_n_recs - 1;
            }
        }
    }
    let r = ly_alloc(c);
    if r == 0 {
        if load64(np + 80) == 0 {
            ly_remove(n);
        }
        ly_oom = 1;
        return 9;
    }
    let rp = ly_vr(r);
    store64(rp, ver);
    store64(rp + 8, vl);
    store64(rp + 16, load64(np + 80));
    store64(rp + 24, n);
    store64(rp + 32, load64(le + 8));
    store64(rp + 40, del);
    store64(rp + 48, c);
    store64(le + 8, r);
    store64(np + 80, r);
    ly_wval(r, v, vl);
    ly_n_recs = wadd(ly_n_recs, 1);
    return 0;
}

// eng.tl's staged writes in layer mode (ly_won): the key k[0..kl) copied
// zero padded.
@span(k, kl, v, vl) fn ly_put(t: u64, k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    if kl > 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let kb = bufaddr(ly_kb);
    eng_z(kb, 64);
    eng_cp(kb, k, kl);
    return ly_write(t, kb, kl, v, vl, LY_PUT);
}

@span(k, kl) fn ly_del(t: u64, k: u64, kl: u64) -> u64 {
    if kl > 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let kb = bufaddr(ly_kb);
    eng_z(kb, 64);
    eng_cp(kb, k, kl);
    return ly_write(t, kb, kl, kb, 0, LY_DEL);
}

// A wipe marker for the account with hashed address hk32.
@span(hk32, 32) fn ly_wipe(hk32: u64) -> u64 {
    let kb = bufaddr(ly_kb);
    eng_z(kb, 64);
    eng_cp(kb, hk32, 32);
    return ly_write(0, kb, 32, kb, 0, LY_PUT);
}

// --- layers -------------------------------------------------------------------------

// A new newest layer for block with root32 (eng_stage_end checked the
// order and the count).
@span(root32, 32) fn ly_push(block: u64, root32: u64) -> u64 {
    let nl = ly_nl;
    if nl >= LY_LMAX {
        eng_halt(ENG_HALT);
        return 0;
    }
    let le = ly_le(nl);
    store64(le, block);
    store64(le + 8, 0);
    eng_cp(le + 16, root32, 32);
    ly_nl = nl + 1;
    return 0;
}

// Drop the newest layer: each of its live records is its key's newest
// version.
fn ly_drop_top() -> u64 {
    let nl = ly_nl;
    if nl == 0 {
        return 0;
    }
    let le = ly_le(nl - 1);
    let r = load64(le + 8);
    let lc3 = 0;
    while r != 0 && lc3 < ENG_FUEL fuel ENG_FUEL {
        lc3 = lc3 + 1;
        let rp = ly_vr(r);
        let nxt = load64(rp + 32);
        let c = load64(rp + 48);
        if load64(rp + 40) != LY_DEAD {
            let n = load64(rp + 24);
            let np = ly_nd(n);
            if load64(np + 80) != r {
                eng_halt(ENG_HALT);
                return 0;
            }
            store64(np + 80, load64(rp + 16));
            if load64(np + 80) == 0 {
                ly_remove(n);
            }
            if ly_n_recs > 0 {
                ly_n_recs = ly_n_recs - 1;
            }
        }
        ly_free(r, c);
        r = nxt;
    }
    store64(le + 8, 0);
    ly_nl = nl - 1;
    return 0;
}

// The newest layer's block (0 with none).
fn ly_tip() -> u64 {
    let nl = ly_nl;
    if nl == 0 {
        return 0;
    }
    return load64(ly_le(nl - 1));
}

// The newest layer's root into out.
@span(out, 32) fn ly_tip_root(out: u64) -> u64 {
    let nl = ly_nl;
    if nl == 0 {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_cp(out, ly_le(nl - 1) + 16, 32);
    return 0;
}

// The index + 1 of the layer of block, or 0 (blocks increase: a binary
// search).
fn ly_index(block: u64) -> u64 {
    let lo = 0;
    let hi = ly_nl;
    if hi > LY_LMAX {
        hi = LY_LMAX;
    }
    let steps = 0;
    while lo < hi && lo < LY_LMAX && hi <= LY_LMAX && steps < 64 fuel 64 {
        steps = steps + 1;
        let mid = lo + (hi - lo) / 2;
        let b = load64(ly_le(mid));
        if b == block {
            return mid + 1;
        }
        if b < block {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return 0;
}

// Layer i's root into out.
@span(out, 32) fn ly_root(i: u64, out: u64) -> u64 {
    eng_cp(out, ly_le(i) + 16, 32);
    return 0;
}

// The work list (ly_wl, linked through +232) of every key with a live
// version in the oldest m layers, each once.
fn ly_collect(m: u64) -> u64 {
    ly_stamp = wadd(ly_stamp, 1);
    ly_wl = 0;
    let i = 0;
    while i < m && i < LY_LMAX fuel LY_LMAX {
        let r = load64(ly_le(i) + 8);
        let lc5 = 0;
        while r != 0 && lc5 < ENG_FUEL fuel ENG_FUEL {
            lc5 = lc5 + 1;
            let rp = ly_vr(r);
            if load64(rp + 40) != LY_DEAD {
                let n = load64(rp + 24);
                let np = ly_nd(n);
                if load64(np + 224) != ly_stamp {
                    store64(np + 224, ly_stamp);
                    store64(np + 232, ly_wl);
                    ly_wl = n;
                }
            }
            r = load64(rp + 32);
        }
        i = i + 1;
    }
    return 0;
}

// After the oldest m layers (blocks <= k) were committed: free their
// records and the nodes left with no version, and move the rest down.
fn ly_prune(m: u64, k: u64) -> u64 {
    let i = 0;
    while i < m && i < LY_LMAX fuel LY_LMAX {
        let r1 = load64(ly_le(i) + 8);
        let lc6 = 0;
        while r1 != 0 && lc6 < ENG_FUEL fuel ENG_FUEL {
            lc6 = lc6 + 1;
            let rp1 = ly_vr(r1);
            let nxt = load64(rp1 + 32);
            if load64(rp1 + 40) == LY_DEAD {
                ly_free(r1, load64(rp1 + 48));
            }
            r1 = nxt;
        }
        i = i + 1;
    }
    let n = ly_wl;
    let lc7 = 0;
    while n != 0 && lc7 < ENG_FUEL fuel ENG_FUEL {
        lc7 = lc7 + 1;
        let np = ly_nd(n);
        let nn = load64(np + 232);
        let prev = 0;
        let r2 = load64(np + 80);
        let lc8 = 0;
        while r2 != 0 && lc8 < ENG_FUEL fuel ENG_FUEL {
            lc8 = lc8 + 1;
            let rp2 = ly_vr(r2);
            if load64(rp2) <= k {
                break;
            }
            prev = r2;
            r2 = load64(rp2 + 16);
        }
        if prev == 0 {
            store64(np + 80, 0);
        } else {
            store64(ly_vr(prev) + 16, 0);
        }
        let lc9 = 0;
        while r2 != 0 && lc9 < ENG_FUEL fuel ENG_FUEL {
            lc9 = lc9 + 1;
            let rp3 = ly_vr(r2);
            let o = load64(rp3 + 16);
            ly_free(r2, load64(rp3 + 48));
            if ly_n_recs > 0 {
                ly_n_recs = ly_n_recs - 1;
            }
            r2 = o;
        }
        if load64(np + 80) == 0 {
            ly_remove(n);
        }
        n = nn;
    }
    ly_wl = 0;
    let nl = ly_nl;
    if m > nl {
        eng_halt(ENG_HALT);
        return 0;
    }
    let rest = nl - m;
    let j = 0;
    while j < rest && j < LY_LMAX && m < LY_LMAX fuel LY_LMAX {
        eng_cp(ly_le(j), ly_le(j + m), LY_LE);
        j = j + 1;
    }
    ly_nl = rest;
    return 0;
}

// --- view reads -------------------------------------------------------------------

// The value of (t, k[0..kl)), k zero padded, in the view at v, into dst:
// vlen + 1, or 0 when absent (kv_getk's contract).
@span(k, 64, dst, KV_VMAX) fn ly_vget(v: u64, t: u64, k: u64, kl: u64, dst: u64) -> u64 {
    ly_n_reads = wadd(ly_n_reads, 1);
    let w = 0;
    if ly_stor(t, kl) == 1 {
        w = ly_wipe_at(k, v);
    }
    let n = ly_find(t, k, kl);
    if n != 0 {
        let r = ly_vis(n, v, w);
        if r != 0 {
            let rp = ly_vr(r);
            if load64(rp + 40) == LY_DEL {
                return 0;
            }
            let vl = load64(rp + 8);
            if vl > KV_VMAX {
                eng_halt(ENG_HALT);
                return 0;
            }
            eng_cp(dst, ly_at(wadd(r, LY_VH), vl), vl);
            return vl + 1;
        }
    }
    if w != 0 {
        return 0;
    }
    return eng_kv_get(t, k, kl, dst);
}

// ly_vget for a caller's key k[0..kl) (eng.tl's reads at a block).
@span(k, kl, dst, KV_VMAX) fn ly_get(v: u64, t: u64, k: u64, kl: u64, dst: u64) -> u64 {
    if kl > 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let kb = bufaddr(ly_kb);
    eng_z(kb, 64);
    eng_cp(kb, k, kl);
    return ly_vget(v, t, kb, kl, dst);
}

// The kv cursor's key into ly_kk, zero padded; ly_kkl its length.
fn ly_kload() -> u64 {
    let kk = bufaddr(ly_kk);
    let kl = eng_kv_ckey(kk);
    let i = kl;
    while i < 64 fuel 64 {
        store8(kk + i, 0);
        i = i + 1;
    }
    ly_kkl = kl;
    return 0;
}

// Move the kv cursor past every key under the hashed address ly_kk starts
// with (a seek to that address + 1); 1 if it is still in the table.
fn ly_kv_past() -> u64 {
    let kx = bufaddr(ly_kx);
    eng_cp(kx, bufaddr(ly_kk), 32);
    eng_z(kx + 32, 32);
    let i = 32;
    let carry = 1;
    let lc10 = 0;
    while i > 0 && carry == 1 && lc10 < 32 fuel 32 {
        lc10 = lc10 + 1;
        i = i - 1;
        let b = load8(kx + i);
        if b == 255 {
            store8(kx + i, 0);
        } else {
            store8(kx + i, b + 1);
            carry = 0;
        }
    }
    if carry == 1 {
        return 0;
    }
    return eng_kv_seek(ly_ct, kx, 32);
}

fn ly_kv_adv() -> u64 {
    ly_kok = eng_kv_next();
    if ly_kok == 1 {
        ly_kload();
    }
    return 0;
}

fn ly_ov_adv() -> u64 {
    let n = ly_ovn;
    ly_ovn = 0;
    if n == 0 {
        return 0;
    }
    let nx = load64(ly_nd(n) + 96);
    if nx != 0 {
        if load64(ly_nd(nx)) == ly_ct {
            ly_ovn = nx;
        }
    }
    return 0;
}

// Settle the merged cursor on its next visible key: 1, or 0 at the end.
fn ly_settle() -> u64 {
    let v = ly_vb;
    let kk = bufaddr(ly_kk);
    let steps = 0;
    while steps < ENG_FUEL fuel ENG_FUEL {
        steps = steps + 1;
        ly_n_reads = wadd(ly_n_reads, 1);
        let skip = 0;
        if ly_kok == 1 && ly_stor(ly_ct, ly_kkl) == 1 {
            if ly_wipe_at(kk, v) != 0 {
                // a wiped account's committed records: jump past them
                ly_kok = ly_kv_past();
                if ly_kok == 1 {
                    ly_kload();
                }
                skip = 1;
            }
        }
        let r = 0;
        if skip == 0 && ly_ovn != 0 {
            let np = ly_nd(ly_ovn);
            let w = 0;
            if ly_stor(ly_ct, load64(np + 8)) == 1 {
                w = ly_wipe_at(np + 16, v);
            }
            r = ly_vis(ly_ovn, v, w);
            if r == 0 {
                // no version in this view: kv shows through
                ly_ov_adv();
                skip = 1;
            }
        }
        if skip == 0 {
            if ly_kok == 0 && ly_ovn == 0 {
                ly_cs = 0;
                return 0;
            }
            // c: 0 the layer key first, 1 equal, 2 the kv key first
            let c = 0;
            if ly_kok == 1 && ly_ovn != 0 {
                c = ly_cmp(ly_nd(ly_ovn), ly_ct, kk, ly_kkl);
            } else if ly_kok == 1 {
                c = 2;
            }
            if c == 2 {
                ly_cs = 1;
                return 1;
            }
            if load64(ly_vr(r) + 40) == LY_DEL {
                if c == 1 {
                    ly_kv_adv();
                }
                ly_ov_adv();
            } else {
                ly_cs = 2;
                ly_cr = r;
                ly_ceq = 0;
                if c == 1 {
                    ly_ceq = 1;
                }
                return 1;
            }
        }
    }
    eng_halt(ENG_HALT);
    return 0;
}

// --- the tdb_* seam (trie_db.tl's backend) ----------------------------------------

fn ly_view() -> u64 {
    if ly_von == 1 && ly_nl > 0 {
        return 1;
    }
    return 0;
}

@span(k, kl, v, vl) fn tdb_put(t: u64, k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    if ly_won == 1 {
        return ly_put(t, k, kl, v, vl);
    }
    eng_kv_put(t, k, kl, v, vl);
    return 0;
}

@span(k, kl) fn tdb_del(t: u64, k: u64, kl: u64) -> u64 {
    if ly_won == 1 {
        return ly_del(t, k, kl);
    }
    eng_kv_del(t, k, kl);
    return 0;
}

@span(k, kl, dst, KV_VMAX) fn tdb_get(t: u64, k: u64, kl: u64, dst: u64) -> u64 {
    if ly_view() == 0 {
        return eng_kv_get(t, k, kl, dst);
    }
    return ly_get(ly_vb, t, k, kl, dst);
}

@span(k, kl) fn tdb_seek(t: u64, k: u64, kl: u64) -> u64 {
    if ly_view() == 0 {
        ly_cm = 0;
        return eng_kv_seek(t, k, kl);
    }
    if kl > 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    ly_cm = 1;
    ly_ct = t;
    let kb = bufaddr(ly_kb);
    eng_z(kb, 64);
    eng_cp(kb, k, kl);
    ly_kok = eng_kv_seek(t, kb, kl);
    if ly_kok == 1 {
        ly_kload();
    }
    ly_ovn = ly_search(t, kb, kl);
    if ly_ovn != 0 {
        if load64(ly_nd(ly_ovn)) != t {
            ly_ovn = 0;
        }
    }
    return ly_settle();
}

fn tdb_next() -> u64 {
    if ly_cm == 0 {
        return eng_kv_next();
    }
    if ly_cs == 1 {
        ly_kv_adv();
    } else if ly_cs == 2 {
        if ly_ceq == 1 {
            ly_kv_adv();
        }
        ly_ov_adv();
    } else {
        return 0;
    }
    return ly_settle();
}

// The cursor's key, zero padded to 64 bytes (trie_db.tl reads nibble-path
// lengths from the padding); its length.
@span(dst, 64) fn tdb_key(dst: u64) -> u64 {
    if ly_cm == 1 && ly_cs == 2 {
        let np = ly_nd(ly_ovn);
        eng_cp(dst, np + 16, 64);
        return load64(np + 8);
    }
    if ly_cm == 1 {
        eng_cp(dst, bufaddr(ly_kk), 64);
        return ly_kkl;
    }
    let kl = eng_kv_ckey(dst);
    let i = kl;
    while i < 64 fuel 64 {
        store8(dst + i, 0);
        i = i + 1;
    }
    return kl;
}

@span(dst, KV_VMAX) fn tdb_val(dst: u64) -> u64 {
    if ly_cm == 0 || ly_cs != 2 {
        return eng_kv_cval(dst, KV_VMAX);
    }
    let r = ly_cr;
    let vl = load64(ly_vr(r) + 8);
    if vl > KV_VMAX {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_cp(dst, ly_at(wadd(r, LY_VH), vl), vl);
    return vl;
}

fn tdb_commit(block: u64) -> u64 {
    eng_kv_commit(block);
    return 0;
}

// Recovery (kv_open): 0 ok, else kv's error code.
fn tdb_open() -> u64 {
    return eng_kv_open1();
}

@total fn tdb_entries() -> u64 {
    return 0;
}
