// kv.tl: a crash-consistent key-value store for Tempo state, on simdisk:
// a copy-on-write B+tree of 4 KiB pages under a write-ahead log and a
// double superblock.
//
// Data model
// ----------
// A key is a 1-byte table id (1 HashedAccounts, 2 HashedStorages,
// 3 AccountsTrie, 4 StoragesTrie, ...) and 0..64 key bytes; values are
// 0..1024 bytes. kv_putk / kv_delk stage records in a batch; kv_commit
// (block) makes the whole batch durable atomically, or not at all, and
// only then applies it to the tree. kv_getk and the ordered cursor
// (kv_seekk / kv_next / kv_cur_key / kv_cur_val) read committed state;
// any commit invalidates an open cursor. kv_put, kv_del, kv_get and
// kv_seek are the 32-byte-key forms. Keys sort by table, then by the key
// bytes lexicographically, a key that is a prefix of another first.
//
// Keys inside the tree ("fixed key", 80 bytes): word0 table, word1 klen,
// words 2..9 the key bytes as big-endian words, zero padded. kv_cmp
// compares the table, then min(klen) bytes word by word, then klen: the
// zero padding makes that exactly lexicographic order.
//
// Pages (in memory and on disk, 4096 bytes)
// -----------------------------------------
//   word0 kind (1 leaf, 2 internal) | n << 8; word1 checksum (disk only);
//   word2 the page's own page number; word3 a leaf's heap start; word4
//   the gen of the checkpoint that wrote it. Entries from byte 40.
//   The checksum covers the page with word1 = 0, seeded by (page number,
//   gen), and the parent's entry (or the superblock, for the root) holds
//   the child's checksum: a page that holds anything but exactly what its
//   parent pointed at (a lost write, an older version, a misdirected
//   write, rot) fails to load.
//   Leaf: a slotted page: n u16 offsets at 40.. (sorted by key), entries
//   packed downward from the end: word0 table, word1 klen | vlen << 8,
//   the key's big-endian words (round8(klen) bytes), the value padded to
//   8 bytes. A max entry (64-byte key, 1024-byte value) is 1104 bytes, so
//   a leaf holds 3; a full leaf is compacted, or split by bytes.
//   Internal: n entries of 96 bytes at 40 + 96 i: child word, child
//   checksum, fixed key; child i holds keys >= key i (key 0 is ignored),
//   so at most 42 children. In memory the child word is the child's pool
//   slot; on disk it is the child's page number.
// Nodes are cached in a pool of 4 KiB slots (kv_pool_n); each slot knows
// its last durable page number (0 = never written), that page's checksum,
// a dirty bit and its parent slot. A change marks its whole root-to-leaf
// path dirty, so a clean node has only clean descendants. In memory an
// internal entry's child word is slot | KV_RES for a resident child, else
// the child's page number (and the entry's checksum word is the child's).
// A child is read and verified (checksum = the entry's, page number, gen,
// layout) when first reached; clean nodes without resident children are
// evicted (CLOCK) when the pool is full. kv_tune(budget, lazy): a commit
// that leaves more than budget dirty nodes (default half the pool)
// checkpoints; lazy = 1 skips the open-time scan.
//
// Disk layout (byte offsets): 0 superblock slot 0, 512 slot 1, 4096 the
// write-ahead log (kv_log_size bytes), then pages 1.. (page p at
// kv_pg_off + (p - 1) * 4096). The log's first sector is the gen marker
// (magic, gen, superblock checksum, its checksum); commits start at log
// offset 512. kv_config(disk, log, pool) sets the sizes before kv_init.
//
// Log record: word0 = op | table << 8 | klen << 16 | vlen << 24 (op 1
// put, 2 delete), the key bytes padded to 8, then for a put the value
// padded to 8. The log after the marker is two mirrored halves of
// kv_half bytes; each commit is written to both, at the same offset, as a
// run of whole sectors on a fresh sector, each sector 504 payload bytes and
// an 8-byte tag (a hash of the commit checksum and the sector index, so a
// copy whose every tag matches was written whole). The payload is
// a 128-byte header (magic, gen, seq, block, body bytes, record count,
// checksum, the checksum of the superblock it was written under, the
// checksum of the previous commit (the superblock's for the first commit
// of a gen), zeros) and the records; the checksum covers the header
// (with its own word 0) and the body. kv_commit writes the run, fsyncs,
// and only then applies the batch and returns (acknowledges). One copy
// damaged (rot, a misdirected write) recovers exactly from the other.
//
// Checkpoint (copy-on-write): every dirty node is written, children
// first, to a page taken from the free stack (the free pages below the
// high-water mark, lowest first, then the high-water mark itself), never
// one reachable from the last durable superblock; then the free list:
// every page below the high-water mark that is free once this superblock
// is durable (the free stack, the pages this checkpoint frees and the
// previous list's pages), as extents (u32 first page, u32 length,
// ascending) in chained pages of kind 3 (from byte 48, word3 the next
// page, word5 its checksum). Then fsync, then the superblock of gen + 1
// (root page, height, live count, seq and block covered, geometry, root
// checksum, free list head and its checksum, high-water mark, free count,
// its checksum at 120) to slot (gen + 1) % 2, fsync, then the gen
// marker of gen + 1, fsync; only then do pending pages become free, and
// the log restarts at offset 512 under the new gen. kv_defer_on (the node)
// leaves a checkpoint that a commit's dirty budget started in flight after
// its pages and free list are written: the tail from the first fsync on
// runs on filedisk's syncer process (or, on simdisk, when the checkpoint
// ends), and the next commit or checkpoint ends it before writing
// anything (session KvCkpt below). The device sees the same writes in the
// same order as a synchronous checkpoint, so the format and recovery do
// not change; the commit that started it was durable before it began.
//
// Recovery (kv_open): take the valid superblock with the highest gen
// (none: an empty tree, gen 0), scan the tree from its root on disk,
// checking every page (checksum against the parent's, own page number,
// gen, kind, layout, key order, no page reached twice, live count), load
// the free list (checksums, ascending extents below the high-water mark,
// no page in the tree or listed twice) and check that tree, list and list pages cover
// every page below the high-water mark; any failure is error 2 (lazy: only
// the free list is checked; the root alone is loaded, and a page the
// replay reaches that fails its checks is error 2). A valid gen marker newer than that superblock (or
// of its gen with another superblock checksum) means the newest
// superblock was lost: error 3. Then replay commits from log offset 512
// while copy A, else copy B, has every sector tag, the magic, the gen,
// seq = last + 1, the loaded superblock's checksum, the previous commit's
// checksum, fits, and the checksum holds. If at the stop point a copy is
// that next commit written whole (all tags) but its checksum fails, it was
// damaged after being written and may have been acknowledged: error 4. Any
// valid commit at or past the stop point of a newer
// gen, or of this gen with a later seq, proves an acknowledged commit was
// lost: error 3. Else zero the sector at the stop point if it is not
// zero, and rewrite the gen marker if it is not this superblock's.
// Every replayed commit whose copies are not both intact is rewritten in
// both halves (fsync) before kv_open returns. Recovery is idempotent. Errors: 2 tree corrupt, 3 a newer superblock or
// commit was lost, 4 the newest commit damaged in every copy.
//
// Guarantee: after a crash, the store holds exactly the commits 1..k for
// some k >= the number of acknowledged commits (at most one more: the
// commit in flight), with block = the block of commit k; or, after media
// corruption, it reports error 2 or 3 (or a correct earlier state, for
// the cases kv_dst documents as undetectable).
//
// kv_canary (DST only) injects bugs the DST must catch: 1 commit without
// fsync, 2 recovery replays a commit whose checksum fails, 3 superblock
// written before the checkpoint's pages, 5 a freed page is reused at
// once, 6 recovery skips the scan for valid commits past its stop point
// and the previous-commit checksum check (the two defences against a
// rolled-back suffix being resurrected),
// 7 recovery skips page checksum verification, 8 recovery ignores the gen
// marker (a lost newest superblock), 9 a commit written whole but damaged
// in every copy is taken for a torn one (a silent rollback).

const KV_KEY = 32;
const KV_KMAX = 64;
const KV_VMAX = 1024;
const KV_PAGE = 4096;
const KV_PH = 40;
const KV_KS = 80;
const KV_IE = 96;
const KV_IMAX = 42;
const KV_MAXH = 16;
const KV_HDR = 128;
const KV_LOG_OFF = 4096;
const KV_LOG_DATA = 512;
const KV_REC_MAX = 1096;
const KV_DISK = 4194304;
const KV_LOG_DEF = 524288;
const KV_POOL_DEF = 2048;
const KV_BAD = 0xFFFFFFFFFFFFFFFF;
const KV_MAGIC_SB = 0x54454D504F53423F;
const KV_MAGIC_C = 0x54454D504F434D54;
const KV_MAGIC_MK = 0x54454D504F474E4D;
const KV_CS_SEED = 0x6A09E667F3BCC909;
const KV_FUEL = 1073741824;
// kv_evict: slots looked at past the first dirty candidate for a clean one.
const KV_ELOOK = 16;
const KV_SP = 504;
const KV_RES = 0x8000000000000000;
const KV_FLH = 48;
const KV_FLE = 1012;
const KV_SBC = 120;
const KV_CDN = 64;
const KV_RUN = 64;
const KV_FLX = 506;

var kv_disk: u64;
var kv_log_size: u64;
var kv_pool_n: u64;
var kv_batch_cap: u64;
var kv_pg_off: u64;
var kv_npages: u64;
var kv_pool: u64;
var kv_spg: u64;
var kv_scs: u64;
var kv_sdirty: u64;
var kv_sfree: u64;
var kv_nsfree: u64;
var kv_fstk: u64;
var kv_nfree: u64;
var kv_pend: u64;
var kv_npend: u64;
var kv_used: u64;
var kv_root: u64;
@capacity(KV_MAXH, fatal) var kv_height: u64;
var kv_ent: u64;
var kv_sk: u64;
var kv_pk: u64;     // kv_pf's key
var kv_n_pf: u64;   // leaf reads kv_pf started
var kv_pf_tables: u64;  // bit t: kv_commit prefetches table t's records (kv_pf_on)
var kv_sep: u64;
var kv_ient: u64;
var kv_scr: u64;
var kv_wbuf: u64;
var kv_cbuf: u64;
var kv_batch: u64;
var kv_sbuf: u64;
var kv_mbuf: u64;
var kv_cur_s: u64;
var kv_cur_i: u64;
var kv_cur_tid: u64;
var kv_cur_ok: u64;
var kv_found: u64;
var kv_live: u64;
var kv_batch_len: u64;
var kv_batch_n: u64;
var kv_gen: u64;
var kv_wgen: u64;
var kv_sbcs: u64;
var kv_prev: u64;
var kv_seq: u64;
var kv_block: u64;
var kv_tail: u64;
var kv_canary: u64;
var kv_half: u64;
var kv_lend: u64;
var kv_lbuf: u64;
var kv_lbuf2: u64;
var kv_dsec: u64;
var kv_n_merged: u64;
var kv_n_remirror: u64;
var kv_n_mirror: u64;
var kv_n_damaged: u64;
var kv_spar: u64;
var kv_stouch: u64;
var kv_sref: u64;
var kv_sused: u64;
var kv_spin: u64;
var kv_epoch: u64;
var kv_hand: u64;
var kv_ndirty: u64;
var kv_dbudget: u64;
var kv_lazy: u64;
var kv_hw: u64;
var kv_flpg: u64;
var kv_nfl: u64;
var kv_scanb: u64;
var kv_vprev: u64;
var kv_fcs: u64;
var kv_flc: u64;
var kv_n_evict: u64;
var kv_n_loads: u64;
var kv_n_budget_ckpts: u64;
var kv_n_flpages: u64;
var kv_n_commits: u64;
var kv_n_checkpoints: u64;
var kv_n_truncates: u64;
var kv_n_markers: u64;
var kv_n_pages: u64;
var kv_n_ckpt_max: u64;
var kv_n_wal_bytes: u64;
var kv_vcount: u64;
var kv_dbuf: u64;
var kv_dpg: u64;
@capacity(KV_CDN, drop) var kv_dn: u64;
var kv_soft: u64;
var kv_runb: u64;
var kv_run_pg: u64;
@capacity(KV_RUN, fatal) var kv_run_n: u64;
var kv_n_runs: u64;
var kv_pcs: u64;
var kv_pinf: u64;
var kv_n_spills: u64;
var kv_n_esteps: u64;
var kv_genok: u64;
var kv_ftmp: u64;
var kv_fi: u64;
var kv_fj: u64;
var kv_bad: u64;
// Deferred checkpoints (kv_defer_on): the in-flight one parked here (session
// KvCkpt), its gen and superblock checksum, and whether the device's
// syncer runs its tail.
var kv_defer: u64;
var kv_ck_park: [u64; 1];
var kv_ck_ng: u64;
var kv_ck_sbcs: u64;
var kv_ck_async: u64;
var kv_n_deferred: u64;

// Sizes for kv_init (bytes, bytes, slots); call before kv_init/kv_open.
// The dirty-node budget above which a commit checkpoints (0: half the
// pool), and lazy = 1 to skip kv_open's full scan of the tree and free
// list (pages are then verified when first read; a bad one stops the
// process, exit 83, except while kv_open replays the log: it then
// returns error 2). Call before kv_open.
@total fn kv_tune(budget: u64, lazy: u64) -> u64 {
    kv_dbudget = budget;
    kv_lazy = lazy;
    return 0;
}

// The pool is a cache of nodes: it must hold the dirty budget plus what
// one commit dirties, and the tree's height; clean nodes are evicted.
@total fn kv_config(disk: u64, log: u64, pool: u64) -> u64 {
    if kv_pool != 0 {
        exit(80);
    }
    kv_disk = disk;
    kv_log_size = log;
    kv_pool_n = pool;
    return 0;
}

fn kv_init() -> u64 {
    if kv_pool == 0 {
        if kv_disk == 0 {
            kv_disk = KV_DISK;
            kv_log_size = KV_LOG_DEF;
            kv_pool_n = KV_POOL_DEF;
        }
        if kv_log_size % KV_PAGE != 0 || kv_disk % KV_PAGE != 0 || kv_log_size < 2 * KV_PAGE
            || KV_LOG_OFF + kv_log_size + 4 * KV_PAGE > kv_disk || kv_pool_n < 16 {
            exit(81);
        }
        kv_pg_off = KV_LOG_OFF + kv_log_size;
        kv_npages = (kv_disk - kv_pg_off) / KV_PAGE + 1;
        // The log after the gen marker is two mirrored halves.
        kv_half = (kv_log_size - KV_LOG_DATA) / 2 / 512 * 512;
        kv_lend = KV_LOG_DATA + kv_half;
        kv_batch_cap = kv_half / 512 * KV_SP - KV_PAGE;
        kv_pool = arena_alloc(kv_pool_n * KV_PAGE + 8);
        kv_spg = arena_alloc(kv_pool_n * 8);
        kv_scs = arena_alloc(kv_pool_n * 8);
        kv_spar = arena_alloc(kv_pool_n * 8);
        kv_stouch = arena_alloc(kv_pool_n * 8);
        kv_sref = arena_alloc(kv_pool_n * 8);
        kv_sused = arena_alloc(kv_pool_n * 8);
        kv_spin = arena_alloc(kv_pool_n * 8);
        kv_flpg = arena_alloc((kv_npages / KV_FLE + 2) * 8);
        kv_scanb = arena_alloc((KV_MAXH + 1) * KV_PAGE);
        kv_vprev = arena_alloc(KV_KS + 8);
        kv_sdirty = arena_alloc(kv_pool_n * 8);
        kv_sfree = arena_alloc(kv_pool_n * 8);
        kv_fstk = arena_alloc(kv_npages * 8);
        kv_pend = arena_alloc(kv_npages * 8);
        kv_ftmp = arena_alloc(kv_npages * 8);
        kv_used = arena_alloc(kv_round(kv_npages, 8) + 8);
        kv_ent = arena_alloc(KV_KS + KV_VMAX + 64);
        kv_sk = arena_alloc(KV_KS + 16);
        kv_pk = arena_alloc(KV_KS + 16);
        kv_sep = arena_alloc(KV_KS + 16);
        kv_ient = arena_alloc(KV_IE + 16);
        kv_scr = arena_alloc(KV_PAGE + 8);
        kv_wbuf = arena_alloc(KV_PAGE);
        kv_cbuf = arena_alloc(kv_half + 1024);
        kv_lbuf = arena_alloc(kv_half + 1024);
        kv_lbuf2 = arena_alloc(kv_half + 1024);
        kv_dsec = arena_alloc(64);
        kv_batch = kv_cbuf + KV_HDR;
        kv_sbuf = arena_alloc(512);
        kv_mbuf = arena_alloc(512);
        kv_cur_s = arena_alloc(KV_MAXH * 8);
        kv_cur_i = arena_alloc(KV_MAXH * 8);
        // Canary 3's held-back pages (DST only; allocated here so that no
        // checkpoint allocates).
        kv_dbuf = arena_alloc(KV_CDN * KV_PAGE);
        kv_runb = arena_alloc(KV_RUN * KV_PAGE);
        kv_pcs = arena_alloc(kv_npages * 8);
        kv_pinf = arena_alloc(kv_npages * 8);
        kv_dpg = arena_alloc(KV_CDN * 8);
    }
    return 0;
}

@total fn kv_mix(h: u64) -> u64 {
    let z = h;
    z = wmul(z ^ (z >> 33), 0xFF51AFD7ED558CCD);
    z = wmul(z ^ (z >> 33), 0xC4CEB9FE1A85EC53);
    return z ^ (z >> 33);
}

// Checksum of n bytes (n a multiple of 8) at a, chained from h.
fn kv_csum(a: u64, n: u64, h: u64) -> u64 {
    let i = 0;
    let x = h;
    while i < n fuel KV_FUEL {
        x = wmul(x ^ load64(a + i), 0x9E3779B97F4A7C15);
        x = x ^ (x >> 29);
        i = i + 8;
    }
    return kv_mix(x ^ n);
}

// The checksum seed of page pg written by the checkpoint of gen g.
@total fn kv_page_seed(pg: u64, g: u64) -> u64 {
    return kv_mix(KV_CS_SEED ^ wmul(pg, 0x9E3779B97F4A7C15) ^ wmul(g, 0xC2B2AE3D27D4EB4F));
}

fn kv_round(n: u64, a: u64) -> u64 {
    return (n + a - 1) / a * a;
}

// ---- keys -------------------------------------------------------------

fn kv_be(a: u64) -> u64 {
    return (load8(a) << 56) | (load8(a + 1) << 48) | (load8(a + 2) << 40) | (load8(a + 3) << 32)
        | (load8(a + 4) << 24) | (load8(a + 5) << 16) | (load8(a + 6) << 8) | load8(a + 7);
}

// The klen key bytes at key as big-endian words at dst (round8(klen)
// bytes, the last one zero padded).
fn kv_mkw(dst: u64, key: u64, klen: u64) -> u64 {
    let w = 0;
    while w < klen fuel 9 {
        if w + 8 <= klen {
            store64(dst + w, kv_be(key + w));
        } else {
            let v = 0;
            let b = 0;
            while w + b < klen fuel 9 {
                v = v | (load8(key + w + b) << (56 - b * 8));
                b = b + 1;
            }
            store64(dst + w, v);
        }
        w = w + 8;
    }
    return 0;
}

// The fixed tree key of (table, key, klen) at dst.
fn kv_mk(dst: u64, table: u64, key: u64, klen: u64) -> u64 {
    if klen > KV_KMAX || table > 255 {
        exit(76);
    }
    store64(dst, table);
    store64(dst + 8, klen);
    sd_zero(dst + 16, KV_KMAX);
    kv_mkw(dst + 16, key, klen);
    return 0;
}

fn kv_klen(e: u64) -> u64 { return load64(e + 8) & 255; }
fn kv_vlen(e: u64) -> u64 { return load64(e + 8) >> 8; }
fn kv_val(e: u64) -> u64 { return e + 16 + kv_round(kv_klen(e), 8); }

// The fixed key of leaf entry e, to dst.
fn kv_ekey(dst: u64, e: u64) -> u64 {
    let kl = kv_klen(e);
    store64(dst, load64(e));
    store64(dst + 8, kl);
    sd_zero(dst + 16, KV_KMAX);
    sd_copy(dst + 16, e + 16, kv_round(kl, 8));
    return 0;
}

// 0 when a < b, 1 when equal, 2 when a > b (fixed keys or leaf entries).
fn kv_cmp(a: u64, b: u64) -> u64 {
    let x = load64(a);
    let y = load64(b);
    if x < y {
        return 0;
    }
    if x > y {
        return 2;
    }
    let la = load64(a + 8) & 255;
    let lb = load64(b + 8) & 255;
    let n = la;
    if lb < n {
        n = lb;
    }
    let i = 0;
    while i < n fuel 9 {
        x = load64(a + 16 + i);
        y = load64(b + 16 + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 8;
    }
    if la < lb {
        return 0;
    }
    if la > lb {
        return 2;
    }
    return 1;
}

// ---- pages ------------------------------------------------------------

fn kv_pg(s: u64) -> u64 { return kv_pool + s * KV_PAGE; }
fn kv_pgoff(p: u64) -> u64 { return kv_pg_off + (p - 1) * KV_PAGE; }
fn kv_n(p: u64) -> u64 { return (load64(p) >> 8) & 0xFFFF; }
fn kv_set_n(p: u64, n: u64) -> u64 { store64(p, (load64(p) & 255) | (n << 8)); return 0; }
fn kv_heap(p: u64) -> u64 { return load64(p + 24); }
fn kv_dir(p: u64, i: u64) -> u64 { return load64(p + KV_PH + 2 * i) & 0xFFFF; }
fn kv_set_dir(p: u64, i: u64, v: u64) -> u64 {
    store8(p + KV_PH + 2 * i, v & 255);
    store8(p + KV_PH + 2 * i + 1, v >> 8);
    return 0;
}
fn kv_esize(e: u64) -> u64 { return 16 + kv_round(kv_klen(e), 8) + kv_round(kv_vlen(e), 8); }
fn kv_child(p: u64, i: u64) -> u64 { return load64(p + KV_PH + i * KV_IE); }
fn kv_ikey(p: u64, i: u64) -> u64 { return p + KV_PH + i * KV_IE + 16; }
fn kv_dirty(s: u64) -> u64 {
    if load64(kv_sdirty + s * 8) == 0 {
        store64(kv_sdirty + s * 8, 1);
        kv_ndirty = kv_ndirty + 1;
    }
    return 0;
}

// ---- node cache -----------------------------------------------------------
//
// In memory an internal node's child word is the child's slot | KV_RES
// when the child is resident, else its page number (with the child's
// checksum in the entry's next word, as on disk). The resident nodes form
// a subtree holding the root: a node is evicted only when it is clean, has
// no resident children, is not on the open cursor's path, not pinned
// (kv_spin, the verifier's walk) and not touched in the current operation
// (kv_stouch = kv_epoch; each public operation starts a new epoch); its
// parent's entry then gets back its page number and checksum. A CLOCK
// hand picks victims. Slot 0 is never used (0 means "no new sibling").

// 1 when node s may leave the pool once clean: in use, not the root, not
// touched in the current operation, pinned or on the open cursor's path,
// and no resident children (a leaf, or its children are on disk). A
// dirty one is written out first (kv_spill).
fn kv_movable(s: u64) -> u64 {
    if load64(kv_sused + s * 8) == 0 || s == kv_root
        || load64(kv_stouch + s * 8) == kv_epoch || load64(kv_spin + s * 8) != 0 {
        return 0;
    }
    if kv_cur_ok == 1 {
        let l = 0;
        while l < kv_height fuel 17 {
            if load64(kv_cur_s + l * 8) == s {
                return 0;
            }
            l = l + 1;
        }
    }
    let p = kv_pg(s);
    if (load64(p) & 255) == 2 {
        let n = kv_n(p);
        let i = 0;
        while i < n fuel 128 {
            if (load64(p + KV_PH + i * KV_IE) & KV_RES) != 0 {
                return 0;
            }
            i = i + 1;
        }
    }
    return 1;
}

// Writes dirty node s (no resident children) to a fresh page now, as the
// next checkpoint would, so it becomes clean and evictable: a commit (or a
// replay) that dirties more nodes than the pool holds goes on. The page
// comes from the free stack, so no durable superblock reaches it and a
// crash loses nothing; the next checkpoint's tree reaches it through s's
// dirty parent, which now records its page and checksum. Its gen is the
// next checkpoint's (kv_gen + 1), which runtime loads accept.
fn kv_spill(s: u64) -> u64 {
    sd_copy(kv_wbuf, kv_pg(s), KV_PAGE);
    kv_page_gone(load64(kv_spg + s * 8));
    let pg = kv_palloc();
    store64(kv_spg + s * 8, pg);
    kv_wgen = kv_gen + 1;
    kv_wpage1(pg);
    store64(kv_scs + s * 8, kv_fcs);
    store64(kv_sdirty + s * 8, 0);
    kv_ndirty = kv_ndirty - 1;
    kv_n_spills = kv_n_spills + 1;
    return 0;
}

// Frees clean movable node s: its parent's entry gets back s's page
// number and checksum.
fn kv_drop(s: u64) -> u64 {
    let ps = load64(kv_spar + s * 8);
    if ps >= kv_pool_n || load64(kv_sused + ps * 8) == 0 {
        exit(85);
    }
    let pp = kv_pg(ps);
    let n = kv_n(pp);
    let i = 0;
    while i < n fuel 128 {
        let a = pp + KV_PH + i * KV_IE;
        if load64(a) == (s | KV_RES) {
            store64(a, load64(kv_spg + s * 8));
            store64(a + 8, load64(kv_scs + s * 8));
            break;
        }
        i = i + 1;
    }
    if i == n {
        exit(84);
    }
    store64(kv_sused + s * 8, 0);
    store64(kv_sfree + kv_nsfree * 8, s);
    kv_nsfree = kv_nsfree + 1;
    kv_n_evict = kv_n_evict + 1;
    return 0;
}

// Evicts one node (CLOCK). A clean movable node with its reference bit
// set gets the bit cleared (a second chance); one without is the victim.
// A dirty movable node is a fallback (spilled, then evicted, whatever its
// bit): from the first one the hand passes, it looks at most KV_ELOOK
// more slots for a clean victim. So a pool full of dirty nodes (a batch
// larger than the pool) costs O(KV_ELOOK) steps per eviction, not two
// sweeps of the pool. exit 79 when no node is movable.
fn kv_evict() -> u64 {
    let tries = 0;
    let lim = 2 * kv_pool_n + 2;
    let cand = 0;
    while tries < lim fuel KV_FUEL {
        let s = kv_hand;
        kv_hand = kv_hand + 1;
        if kv_hand == kv_pool_n {
            kv_hand = 1;
        }
        tries = tries + 1;
        kv_n_esteps = kv_n_esteps + 1;
        if kv_movable(s) == 1 {
            if load64(kv_sdirty + s * 8) != 0 {
                if cand == 0 {
                    cand = s;
                    if tries + KV_ELOOK < lim {
                        lim = tries + KV_ELOOK;
                    }
                }
            } else if load64(kv_sref + s * 8) != 0 {
                store64(kv_sref + s * 8, 0);
            } else {
                return kv_drop(s);
            }
        }
    }
    if cand == 0 {
        exit(79);
    }
    kv_spill(cand);
    return kv_drop(cand);
}

// A free pool slot (evicting when the pool is full), touched.
fn kv_salloc() -> u64 {
    if kv_nsfree == 0 {
        kv_evict();
    }
    kv_nsfree = kv_nsfree - 1;
    let s = load64(kv_sfree + kv_nsfree * 8);
    store64(kv_sused + s * 8, 1);
    store64(kv_stouch + s * 8, kv_epoch);
    store64(kv_sref + s * 8, 1);
    store64(kv_spar + s * 8, KV_BAD);
    store64(kv_spin + s * 8, 0);
    return s;
}

// 0 when the image at p is page pg, a well-formed node of height h whose
// checksum is ecs (the parent's record) and matches its contents, written
// in a gen <= kv_gen (canary 7: no checksum checks); 1 if not. In
// internal nodes, child words must be page numbers. Word1 is zeroed.
fn kv_chk_page(p: u64, pg: u64, ecs: u64, h: u64) -> u64 {
    let cs = load64(p + 8);
    store64(p + 8, 0);
    let pgen = load64(p + 32);
    if kv_canary != 7 {
        if cs != ecs || cs != kv_csum(p, KV_PAGE, kv_page_seed(pg, pgen)) {
            return 1;
        }
    }
    if load64(p + 16) != pg || pgen == 0 || pgen > kv_gen + kv_genok {
        return 1;
    }
    let n = kv_n(p);
    let kind = load64(p) & 255;
    if (load64(p) >> 24) != 0 {
        return 1;
    }
    let i = 0;
    if h == 1 {
        let heap = kv_heap(p);
        if kind != 1 || KV_PH + 2 * n > heap || heap > KV_PAGE {
            return 1;
        }
        let tot = 0;
        while i < n fuel KV_PAGE {
            let off = kv_dir(p, i);
            if off < heap || off + 16 > KV_PAGE {
                return 1;
            }
            let e = p + off;
            if load64(e) > 255 || kv_klen(e) > KV_KMAX || kv_vlen(e) > KV_VMAX
                || off + kv_esize(e) > KV_PAGE {
                return 1;
            }
            // The entries fit the heap as if disjoint, so inserts, splits
            // and compaction stay inside the page even when a page that
            // skipped its checksum (canary 7) has overlapping entries.
            tot = tot + kv_esize(e);
            if tot > KV_PAGE - heap {
                return 1;
            }
            if i > 0 {
                if kv_cmp(p + kv_dir(p, i - 1), e) != 0 {
                    return 1;
                }
            }
            i = i + 1;
        }
        return 0;
    }
    if kind != 2 || n == 0 || n > KV_IMAX {
        return 1;
    }
    while i < n fuel 128 {
        let k = kv_ikey(p, i);
        let w = kv_child(p, i);
        if load64(k) > 255 || load64(k + 8) > KV_KMAX || w == 0 || w >= kv_npages {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The slot of child i (height hc) of internal node s, read from disk and
// verified when it is not resident.
fn kv_cslot(s: u64, i: u64, hc: u64) -> u64 {
    store64(kv_stouch + s * 8, kv_epoch);
    let a = kv_pg(s) + KV_PH + i * KV_IE;
    let w = load64(a);
    if (w & KV_RES) != 0 {
        let c = w ^ KV_RES;
        store64(kv_stouch + c * 8, kv_epoch);
        store64(kv_sref + c * 8, 1);
        return c;
    }
    let ecs = load64(a + 8);
    let c = kv_salloc();
    let p = kv_pg(c);
    let cs = ecs;
    if w == 0 || w >= kv_npages {
        if kv_soft == 0 && kv_reader == 0 {
            exit(83);
        }
        kv_bad = 1;
        kv_stand_in(p, hc, kv_npages - 1, ecs);
    } else {
        sd_read(kv_pgoff(w), p, KV_PAGE);
        cs = load64(p + 8);
        // A page spilled since the last checkpoint has gen kv_gen + 1.
        kv_genok = 1;
        let bad = kv_chk_page(p, w, ecs, hc);
        kv_genok = 0;
        if bad != 0 {
            if kv_soft == 0 && kv_reader == 0 {
                exit(83);
            }
            // Inside kv_open (lazy replay): note it and go on with a
            // stand-in, so kv_open returns error 2 instead of the process
            // stopping. In a reader (kv_reader_on) the owner reused the
            // page since: the caller refreshes and reads again.
            kv_bad = 1;
            kv_stand_in(p, hc, w, ecs);
            cs = ecs;
        }
    }
    store64(kv_spg + c * 8, w);
    store64(kv_scs + c * 8, cs);
    store64(kv_sdirty + c * 8, 0);
    store64(kv_spar + c * 8, s);
    store64(a, c | KV_RES);
    kv_n_loads = kv_n_loads + 1;
    return c;
}

// A stand-in for a page that failed to load (kv_soft): an empty leaf, or
// an internal node whose one child is the same page (which fails again one
// level down), so the operation runs to its end on well-formed nodes.
fn kv_stand_in(p: u64, h: u64, w: u64, ecs: u64) -> u64 {
    sd_zero(p, KV_PAGE);
    if h == 1 {
        store64(p, 1);
        store64(p + 24, KV_PAGE);
        return 0;
    }
    store64(p, 2 | (1 << 8));
    store64(p + KV_PH, w);
    store64(p + KV_PH + 8, ecs);
    return 0;
}

fn kv_leaf_reinit(p: u64) -> u64 {
    store64(p, 1);
    store64(p + 24, KV_PAGE);
    return 0;
}

// A fresh dirty node of kind (1 leaf, 2 internal) with no entries.
// A fresh dirty node of kind (1 leaf, 2 internal) with no entries.
fn kv_snew(kind: u64) -> u64 {
    let s = kv_salloc();
    let p = kv_pg(s);
    store64(p, kind);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, KV_PAGE);
    store64(p + 32, 0);
    store64(kv_spg + s * 8, 0);
    store64(kv_scs + s * 8, 0);
    store64(kv_sdirty + s * 8, 1);
    kv_ndirty = kv_ndirty + 1;
    return s;
}

// A page that left the tree: free only once a superblock without it is
// durable (canary 5: at once).
fn kv_page_gone(pg: u64) -> u64 {
    if kv_ck_flying() == 1 { kv_ck_drain(89); }
    if pg != 0 {
        if kv_canary == 5 {
            kv_fpush(pg);
        } else {
            store64(kv_pend + kv_npend * 8, pg);
            kv_npend = kv_npend + 1;
        }
    }
    return 0;
}

fn kv_free_node(s: u64) -> u64 {
    kv_page_gone(load64(kv_spg + s * 8));
    if load64(kv_sdirty + s * 8) != 0 {
        store64(kv_sdirty + s * 8, 0);
        kv_ndirty = kv_ndirty - 1;
    }
    store64(kv_sused + s * 8, 0);
    store64(kv_sfree + kv_nsfree * 8, s);
    kv_nsfree = kv_nsfree + 1;
    return 0;
}

// First index whose key is >= sk; kv_found = 1 when it is equal.
fn kv_leaf_lb(p: u64, sk: u64) -> u64 {
    let lo = 0;
    let n = (load64(p) >> 8) & 0xFFFF;
    let hi = n;
    let d = p + KV_PH;
    while lo < hi fuel 64 {
        let mid = (lo + hi) / 2;
        if kv_cmp(p + (load64(d + 2 * mid) & 0xFFFF), sk) == 0 {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    kv_found = 0;
    if lo < n {
        if kv_cmp(p + kv_dir(p, lo), sk) == 1 {
            kv_found = 1;
        }
    }
    return lo;
}

// The child of internal page p whose range holds sk.
fn kv_int_ix(p: u64, sk: u64) -> u64 {
    let lo = 1;
    let hi = (load64(p) >> 8) & 0xFFFF;
    let k0 = p + KV_PH + 16;
    while lo < hi fuel 64 {
        let mid = (lo + hi) / 2;
        if kv_cmp(k0 + mid * KV_IE, sk) == 2 {
            hi = mid;
        } else {
            lo = mid + 1;
        }
    }
    return lo - 1;
}

fn kv_leaf_app(p: u64, e: u64) -> u64 {
    let sz = kv_esize(e);
    let n = kv_n(p);
    let heap = kv_heap(p) - sz;
    sd_copy(p + heap, e, sz);
    kv_set_dir(p, n, heap);
    kv_set_n(p, n + 1);
    store64(p + 24, heap);
    return 0;
}

// Entry j of the n + 1 entries of kv_scr (a leaf copy) with src at pos.
fn kv_vent(j: u64, pos: u64, src: u64) -> u64 {
    if j < pos {
        return kv_scr + kv_dir(kv_scr, j);
    }
    if j == pos {
        return src;
    }
    return kv_scr + kv_dir(kv_scr, j - 1);
}

// Inserts entry src at pos of leaf s; returns 0, or the new right sibling
// after a split (its first key in kv_sep). Entries are at most 1104 + 2
// bytes, a third of a page, so each half of a split by bytes fits.
fn kv_leaf_ins(s: u64, pos: u64, src: u64) -> u64 {
    let p = kv_pg(s);
    let n = kv_n(p);
    let sz = kv_esize(src);
    let heap = kv_heap(p);
    if heap >= KV_PH + 2 * n + 2 + sz {
        heap = heap - sz;
        sd_copy(p + heap, src, sz);
        let i = n;
        while i > pos fuel KV_PAGE {
            kv_set_dir(p, i, kv_dir(p, i - 1));
            i = i - 1;
        }
        kv_set_dir(p, pos, heap);
        kv_set_n(p, n + 1);
        store64(p + 24, heap);
        return 0;
    }
    sd_copy(kv_scr, p, KV_PAGE);
    let total = 0;
    let j = 0;
    while j <= n fuel KV_PAGE {
        total = total + kv_esize(kv_vent(j, pos, src)) + 2;
        j = j + 1;
    }
    kv_leaf_reinit(p);
    if total <= KV_PAGE - KV_PH {
        j = 0;
        while j <= n fuel KV_PAGE {
            kv_leaf_app(p, kv_vent(j, pos, src));
            j = j + 1;
        }
        return 0;
    }
    let m = 0;
    let acc = 0;
    while m < n fuel KV_PAGE {
        let add = kv_esize(kv_vent(m, pos, src)) + 2;
        if m > 0 && acc + add > total / 2 {
            break;
        }
        acc = acc + add;
        m = m + 1;
    }
    let r = kv_snew(1);
    let rp = kv_pg(r);
    j = 0;
    while j <= n fuel KV_PAGE {
        if j < m {
            kv_leaf_app(p, kv_vent(j, pos, src));
        } else {
            kv_leaf_app(rp, kv_vent(j, pos, src));
        }
        j = j + 1;
    }
    kv_ekey(kv_sep, rp + kv_dir(rp, 0));
    return r;
}

fn kv_leaf_rm(p: u64, pos: u64) -> u64 {
    let n = kv_n(p);
    let i = pos;
    while i + 1 < n fuel KV_PAGE {
        kv_set_dir(p, i, kv_dir(p, i + 1));
        i = i + 1;
    }
    kv_set_n(p, n - 1);
    return 0;
}

// Inserts (kv_sep, child r) at pos of internal node s; returns 0 or the
// new right sibling (its first key in kv_sep).
fn kv_int_ins(s: u64, pos: u64, r: u64) -> u64 {
    store64(kv_ient, r | KV_RES);
    store64(kv_spar + r * 8, s);
    store64(kv_ient + 8, 0);
    sd_copy(kv_ient + 16, kv_sep, KV_KS);
    let p = kv_pg(s);
    let n = kv_n(p);
    if n < KV_IMAX {
        let i = n;
        while i > pos fuel 128 {
            sd_copy(p + KV_PH + i * KV_IE, p + KV_PH + (i - 1) * KV_IE, KV_IE);
            i = i - 1;
        }
        sd_copy(p + KV_PH + pos * KV_IE, kv_ient, KV_IE);
        kv_set_n(p, n + 1);
        return 0;
    }
    // Allocate first: kv_snew may evict a child of s, rewriting its entry.
    let q = kv_snew(2);
    let qp = kv_pg(q);
    sd_copy(kv_scr, p, KV_PAGE);
    let m = (n + 1) / 2;
    let j = 0;
    while j <= n fuel 128 {
        let e = kv_ient;
        if j < pos {
            e = kv_scr + KV_PH + j * KV_IE;
        } else if j > pos {
            e = kv_scr + KV_PH + (j - 1) * KV_IE;
        }
        if j < m {
            sd_copy(p + KV_PH + j * KV_IE, e, KV_IE);
        } else {
            sd_copy(qp + KV_PH + (j - m) * KV_IE, e, KV_IE);
        }
        j = j + 1;
    }
    kv_set_n(p, m);
    kv_set_n(qp, n + 1 - m);
    j = 0;
    while j < n + 1 - m fuel 128 {
        let w = kv_child(qp, j);
        if (w & KV_RES) != 0 {
            store64(kv_spar + (w ^ KV_RES) * 8, q);
        }
        j = j + 1;
    }
    sd_copy(kv_sep, kv_ikey(qp, 0), KV_KS);
    return q;
}

fn kv_int_rm(p: u64, pos: u64) -> u64 {
    let n = kv_n(p);
    let i = pos;
    while i + 1 < n fuel 128 {
        sd_copy(p + KV_PH + i * KV_IE, p + KV_PH + (i + 1) * KV_IE, KV_IE);
        i = i + 1;
    }
    kv_set_n(p, n - 1);
    return 0;
}

// Puts kv_ent under node s of height h; 0 or a new right sibling.
fn kv_t_put(s: u64, h: u64) -> u64 {
    kv_dirty(s);
    let p = kv_pg(s);
    if h == 1 {
        let pos = kv_leaf_lb(p, kv_ent);
        if kv_found == 1 {
            let e = p + kv_dir(p, pos);
            if kv_esize(e) == kv_esize(kv_ent) {
                sd_copy(e + 8, kv_ent + 8, kv_esize(kv_ent) - 8);
                return 0;
            }
            kv_leaf_rm(p, pos);
            kv_live = kv_live - 1;
        }
        kv_live = kv_live + 1;
        return kv_leaf_ins(s, pos, kv_ent);
    }
    let i = kv_int_ix(p, kv_ent);
    let r = kv_t_put(kv_cslot(s, i, h - 1), h - 1);
    if r == 0 {
        return 0;
    }
    return kv_int_ins(s, i + 1, r);
}

// Deletes kv_ent's key under s: 0 absent, 1 removed, 2 removed and s is
// now empty.
fn kv_t_del(s: u64, h: u64) -> u64 {
    let p = kv_pg(s);
    if h == 1 {
        let pos = kv_leaf_lb(p, kv_ent);
        if kv_found == 0 {
            return 0;
        }
        kv_dirty(s);
        kv_leaf_rm(p, pos);
        kv_live = kv_live - 1;
        if kv_n(p) == 0 {
            return 2;
        }
        return 1;
    }
    let i = kv_int_ix(p, kv_ent);
    let c = kv_cslot(s, i, h - 1);
    let r = kv_t_del(c, h - 1);
    if r == 0 {
        return 0;
    }
    kv_dirty(s);
    if r == 2 {
        kv_free_node(c);
        kv_int_rm(p, i);
        if kv_n(p) == 0 {
            return 2;
        }
    }
    return 1;
}

fn kv_ix_put(table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    kv_epoch = kv_epoch + 1;
    if kv_canary == 2 && kv_ndirty + 2 * kv_height + 4 >= kv_pool_n {
        // Garbage replay (canary 2) can dirty more than the pool holds.
        return 1;
    }
    kv_mk(kv_ent, table, key, klen);
    store64(kv_ent + 8, klen | (vlen << 8));
    let v = kv_val(kv_ent);
    let pv = kv_round(vlen, 8);
    if pv != 0 {
        store64(v + pv - 8, 0);
    }
    sd_copy(v, val, vlen);
    let r = kv_t_put(kv_root, kv_height);
    if r != 0 {
        let nr = kv_snew(2);
        let p = kv_pg(nr);
        store64(p + KV_PH, kv_root | KV_RES);
        sd_zero(p + KV_PH + 8, KV_IE - 8);
        store64(p + KV_PH + KV_IE, r | KV_RES);
        store64(kv_spar + kv_root * 8, nr);
        store64(kv_spar + r * 8, nr);
        store64(p + KV_PH + KV_IE + 8, 0);
        sd_copy(kv_ikey(p, 1), kv_sep, KV_KS);
        kv_set_n(p, 2);
        kv_root = nr;
        if kv_height == KV_MAXH {
            exit(82);
        }
        kv_height = kv_height + 1;
    }
    return 0;
}

fn kv_ix_del(table: u64, key: u64, klen: u64) -> u64 {
    kv_epoch = kv_epoch + 1;
    kv_mk(kv_ent, table, key, klen);
    let r = kv_t_del(kv_root, kv_height);
    if r == 2 && kv_height > 1 {
        kv_free_node(kv_root);
        kv_root = kv_snew(1);
        kv_height = 1;
    }
    while kv_height > 1 && kv_n(kv_pg(kv_root)) == 1 fuel KV_MAXH {
        let c = kv_cslot(kv_root, 0, kv_height - 1);
        kv_free_node(kv_root);
        kv_root = c;
        store64(kv_spar + c * 8, KV_BAD);
        kv_height = kv_height - 1;
    }
    return 0;
}

// Copies the value of (table, key of klen bytes) to dst: 0 when absent,
// else vlen + 1.
fn kv_getk(table: u64, key: u64, klen: u64, dst: u64) -> u64 {
    kv_epoch = kv_epoch + 1;
    kv_mk(kv_sk, table, key, klen);
    let s = kv_root;
    let h = kv_height;
    while h > 1 fuel KV_MAXH {
        s = kv_cslot(s, kv_int_ix(kv_pg(s), kv_sk), h - 1);
        h = h - 1;
    }
    let lp = kv_pg(s);
    let pos = kv_leaf_lb(lp, kv_sk);
    if kv_found == 0 {
        return 0;
    }
    let e = lp + kv_dir(lp, pos);
    let vlen = kv_vlen(e);
    sd_copy(dst, kv_val(e), vlen);
    return vlen + 1;
}

// Starts reading the leaf that holds (table, key) when it is not in the
// pool: the internal nodes above it load as a get loads them, the leaf's
// page gets sd_willneed (the kernel reads it into its cache in the
// background), so the get or put that needs it later finds it there.
fn kv_pf(table: u64, key: u64, klen: u64) -> u64 {
    kv_epoch = kv_epoch + 1;
    kv_mk(kv_pk, table, key, klen);
    let s = kv_root;
    let h = kv_height;
    while h > 2 fuel KV_MAXH { s = kv_cslot(s, kv_int_ix(kv_pg(s), kv_pk), h - 1); h = h - 1; }
    if h < 2 { return 0; }
    let w = load64(kv_pg(s) + KV_PH + kv_int_ix(kv_pg(s), kv_pk) * KV_IE);
    if (w & KV_RES) != 0 || w == 0 || w >= kv_npages { return 0; }
    sd_willneed(kv_pgoff(w), KV_PAGE);
    kv_n_pf = kv_n_pf + 1;
    return 1;
}

fn kv_get(table: u64, key: u64, dst: u64) -> u64 {
    return kv_getk(table, key, KV_KEY, dst);
}

// ---- ordered cursor ---------------------------------------------------

fn kv_cur_ent() -> u64 {
    let l = kv_height - 1;
    let p = kv_pg(load64(kv_cur_s + l * 8));
    return p + kv_dir(p, load64(kv_cur_i + l * 8));
}

fn kv_cur_chk() -> u64 {
    if load64(kv_cur_ent()) != kv_cur_tid {
        kv_cur_ok = 0;
        return 0;
    }
    return 1;
}

// Moves to the first entry of the next leaf; 0 at the end of the tree.
// Moves to the first entry of the next leaf; 0 at the end of the tree.
fn kv_cur_adv() -> u64 {
    let l = kv_height - 1;
    let lv = l;
    while lv > 0 fuel KV_MAXH {
        lv = lv - 1;
        let ps = load64(kv_cur_s + lv * 8);
        let i = load64(kv_cur_i + lv * 8) + 1;
        if i < kv_n(kv_pg(ps)) {
            store64(kv_cur_i + lv * 8, i);
            let s = kv_cslot(ps, i, l - lv);
            let d = lv + 1;
            while d < l fuel KV_MAXH {
                store64(kv_cur_s + d * 8, s);
                store64(kv_cur_i + d * 8, 0);
                s = kv_cslot(s, 0, l - d);
                d = d + 1;
            }
            store64(kv_cur_s + l * 8, s);
            store64(kv_cur_i + l * 8, 0);
            return 1;
        }
    }
    kv_cur_ok = 0;
    return 0;
}

// Positions the cursor at the first key >= (key, klen) in table; 1 when
// there is one in that table, 0 otherwise.
fn kv_seekk(table: u64, key: u64, klen: u64) -> u64 {
    kv_epoch = kv_epoch + 1;
    kv_mk(kv_sk, table, key, klen);
    kv_cur_tid = table;
    kv_cur_ok = 0;
    let s = kv_root;
    let h = kv_height;
    let l = 0;
    while h > 1 fuel KV_MAXH {
        let i = kv_int_ix(kv_pg(s), kv_sk);
        store64(kv_cur_s + l * 8, s);
        store64(kv_cur_i + l * 8, i);
        s = kv_cslot(s, i, h - 1);
        l = l + 1;
        h = h - 1;
    }
    let pos = kv_leaf_lb(kv_pg(s), kv_sk);
    store64(kv_cur_s + l * 8, s);
    store64(kv_cur_i + l * 8, pos);
    kv_cur_ok = 1;
    if pos >= kv_n(kv_pg(s)) {
        if kv_cur_adv() == 0 {
            return 0;
        }
    }
    return kv_cur_chk();
}

fn kv_seek(table: u64, key: u64) -> u64 {
    return kv_seekk(table, key, KV_KEY);
}

// Advances to the next key of the cursor's table; 0 at its end.
fn kv_next() -> u64 {
    if kv_cur_ok == 0 {
        return 0;
    }
    kv_epoch = kv_epoch + 1;
    let l = kv_height - 1;
    let i = load64(kv_cur_i + l * 8) + 1;
    store64(kv_cur_i + l * 8, i);
    if i >= kv_n(kv_pg(load64(kv_cur_s + l * 8))) {
        if kv_cur_adv() == 0 {
            return 0;
        }
    }
    return kv_cur_chk();
}

// The cursor's key length.
fn kv_cur_klen() -> u64 {
    return kv_klen(kv_cur_ent());
}

// The cursor's key bytes, to dst (32 for kv_put's keys); returns klen.
fn kv_cur_key(dst: u64) -> u64 {
    let e = kv_cur_ent();
    let kl = kv_klen(e);
    let b = 0;
    // Whole words: the big-endian word's bytes, most significant first.
    while b + 8 <= kl fuel 9 {
        let x = load64(e + 16 + b);
        x = ((x >> 8) & 0x00FF00FF00FF00FF) | ((x & 0x00FF00FF00FF00FF) << 8);
        x = ((x >> 16) & 0x0000FFFF0000FFFF) | ((x & 0x0000FFFF0000FFFF) << 16);
        store64(dst + b, (x >> 32) | (x << 32));
        b = b + 8;
    }
    while b < kl fuel 65 {
        store8(dst + b, (load64(e + 16 + (b & 0xF8)) >> (56 - (b & 7) * 8)) & 255);
        b = b + 1;
    }
    return kl;
}

// The cursor's value, to dst; returns its length.
fn kv_cur_val(dst: u64) -> u64 {
    let e = kv_cur_ent();
    let vlen = kv_vlen(e);
    sd_copy(dst, kv_val(e), vlen);
    return vlen;
}

// ---- log ----------------------------------------------------------------

// Writes a record at dst; returns its size.
fn kv_rec(dst: u64, op: u64, table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    if table > 255 || vlen > KV_VMAX || klen > KV_KMAX {
        exit(76);
    }
    store64(dst, op | (table << 8) | (klen << 16) | (vlen << 24));
    let kp = kv_round(klen, 8);
    if kp != 0 {
        store64(dst + kp, 0);
    }
    sd_copy(dst + 8, key, klen);
    let sz = 8 + kp;
    if op == 1 {
        let p = kv_round(vlen, 8);
        if p != 0 {
            store64(dst + sz + p - 8, 0);
        }
        sd_copy(dst + sz, val, vlen);
        return sz + p;
    }
    return sz;
}

fn kv_stage(op: u64, table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    if kv_batch_len + KV_REC_MAX > kv_batch_cap {
        exit(77);
    }
    kv_batch_len = kv_batch_len + kv_rec(kv_batch + kv_batch_len, op, table, key, klen, val, vlen);
    kv_batch_n = kv_batch_n + 1;
    return 0;
}

fn kv_putk(table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    return kv_stage(1, table, key, klen, val, vlen);
}

fn kv_delk(table: u64, key: u64, klen: u64) -> u64 {
    return kv_stage(2, table, key, klen, 0, 0);
}

fn kv_put(table: u64, key: u64, val: u64, vlen: u64) -> u64 {
    return kv_stage(1, table, key, KV_KEY, val, vlen);
}

fn kv_del(table: u64, key: u64) -> u64 {
    return kv_stage(2, table, key, KV_KEY, 0, 0);
}

// Checks n records in n_bytes at a (apply = 0) or applies them (1).
// Returns 0 when well formed, 1 at the first malformed record.
fn kv_recs(a: u64, nbytes: u64, n: u64, apply: u64) -> u64 {
    let off = 0;
    let r = 0;
    while r < n fuel KV_FUEL {
        if off + 8 > nbytes {
            return 1;
        }
        let w = load64(a + off);
        let op = w & 255;
        let table = (w >> 8) & 255;
        let klen = (w >> 16) & 255;
        let vlen = w >> 24;
        if vlen > KV_VMAX || klen > KV_KMAX || (op != 1 && op != 2) || (op == 2 && vlen != 0) {
            return 1;
        }
        let sz = 8 + kv_round(klen, 8);
        if op == 1 {
            sz = sz + kv_round(vlen, 8);
        }
        if off + sz > nbytes {
            return 1;
        }
        if apply == 1 {
            if op == 1 {
                kv_ix_put(table, a + off + 8, klen, a + off + 8 + kv_round(klen, 8), vlen);
            } else {
                kv_ix_del(table, a + off + 8, klen);
            }
        }
        off = off + sz;
        r = r + 1;
    }
    if off != nbytes {
        return 1;
    }
    return 0;
}

fn kv_write_run(off: u64, src: u64, n: u64) -> u64 {
    let o = 0;
    while o < n fuel KV_FUEL {
        let c = n - o;
        if c > 65536 {
            c = 65536;
        }
        sd_write(off + o, src + o, c);
        o = o + c;
    }
    return 0;
}

// The checksum of the commit at h (header with word 6 taken as 0, and
// blen body bytes).
fn kv_commit_cs(h: u64, blen: u64) -> u64 {
    let c = load64(h + 48);
    store64(h + 48, 0);
    let x = kv_csum(h + KV_HDR, blen, kv_csum(h, KV_HDR, KV_CS_SEED));
    store64(h + 48, c);
    return x;
}

// ---- checkpoint ---------------------------------------------------------

// Writes dirty node s (height h) and its dirty descendants to fresh
// pages; returns s's page number (its checksum in kv_scs).
// A page for a checkpoint write, from the free stack.
// The free stack holds the free pages below the high-water mark kv_hw,
// sorted with the lowest on top, so a checkpoint's pages come out in
// ascending runs (contiguous writes); pages from kv_hw up are free
// implicitly and are taken when the stack is empty.
fn kv_palloc() -> u64 {
    if kv_nfree == 0 {
        if kv_hw >= kv_npages {
            exit(78);
        }
        kv_hw = kv_hw + 1;
        return kv_hw - 1;
    }
    kv_nfree = kv_nfree - 1;
    return load64(kv_fstk + kv_nfree * 8);
}

// Sorts n u64 at a ascending (heapsort: in place, O(n log n)).
fn kv_sift(a: u64, i: u64, n: u64) -> u64 {
    let r = i;
    while 2 * r + 1 < n fuel 64 {
        let c = 2 * r + 1;
        if c + 1 < n && load64(a + (c + 1) * 8) > load64(a + c * 8) {
            c = c + 1;
        }
        if load64(a + r * 8) >= load64(a + c * 8) {
            return 0;
        }
        let t = load64(a + r * 8);
        store64(a + r * 8, load64(a + c * 8));
        store64(a + c * 8, t);
        r = c;
    }
    return 0;
}

fn kv_sort(a: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let i = n / 2;
    while i > 0 fuel KV_FUEL {
        i = i - 1;
        kv_sift(a, i, n);
    }
    let e = n - 1;
    while e > 0 fuel KV_FUEL {
        let t = load64(a);
        store64(a, load64(a + e * 8));
        store64(a + e * 8, t);
        kv_sift(a, 0, e);
        e = e - 1;
    }
    return 0;
}

// Pushes free page pg onto the free stack at its sorted place (canary 5).
fn kv_fpush(pg: u64) -> u64 {
    let i = kv_nfree;
    while i > 0 && load64(kv_fstk + (i - 1) * 8) < pg fuel KV_FUEL {
        store64(kv_fstk + i * 8, load64(kv_fstk + (i - 1) * 8));
        i = i - 1;
    }
    store64(kv_fstk + i * 8, pg);
    kv_nfree = kv_nfree + 1;
    return 0;
}

// Merges the pending pages (sorted ascending) into the free stack (lowest
// on top), through kv_ftmp.
fn kv_fmerge() -> u64 {
    kv_sort(kv_pend, kv_npend);
    let i = kv_nfree;
    let j = kv_npend;
    let k = 0;
    // Descending output: the stack bottom is its highest page.
    while i > 0 || j > 0 fuel KV_FUEL {
        let take_s = j == 0 || (i > 0 && load64(kv_fstk + (kv_nfree - i) * 8) > load64(kv_pend + (j - 1) * 8));
        if take_s {
            store64(kv_ftmp + k * 8, load64(kv_fstk + (kv_nfree - i) * 8));
            i = i - 1;
        } else {
            store64(kv_ftmp + k * 8, load64(kv_pend + (j - 1) * 8));
            j = j - 1;
        }
        k = k + 1;
    }
    sd_copy(kv_fstk, kv_ftmp, k * 8);
    kv_nfree = k;
    kv_npend = 0;
    return 0;
}

// Ascending iteration over the union of the free stack and the pending
// pages (sorted): kv_fi stack entries and kv_fj pending entries left;
// returns the next page, 0 at the end.
fn kv_fnext() -> u64 {
    if kv_fi == 0 && kv_fj == kv_npend {
        return 0;
    }
    if kv_fj == kv_npend || (kv_fi > 0 && load64(kv_fstk + (kv_fi - 1) * 8) < load64(kv_pend + kv_fj * 8)) {
        kv_fi = kv_fi - 1;
        return load64(kv_fstk + kv_fi * 8);
    }
    kv_fj = kv_fj + 1;
    return load64(kv_pend + (kv_fj - 1) * 8);
}

// The number of extents (runs of consecutive pages) of the union.
fn kv_fextents() -> u64 {
    kv_fi = kv_nfree;
    kv_fj = 0;
    let n = 0;
    let last = 0;
    let pg = kv_fnext();
    while pg != 0 fuel KV_FUEL {
        if pg != last + 1 || n == 0 {
            n = n + 1;
        }
        last = pg;
        pg = kv_fnext();
    }
    return n;
}

// Writes the image in kv_wbuf as page pg of gen kv_wgen (or holds it back
// until after the superblock, canary 3); its checksum to kv_fcs.
fn kv_wpage1(pg: u64) -> u64 {
    store64(kv_wbuf + 8, 0);
    store64(kv_wbuf + 16, pg);
    store64(kv_wbuf + 32, kv_wgen);
    kv_fcs = kv_csum(kv_wbuf, KV_PAGE, kv_page_seed(pg, kv_wgen));
    store64(kv_wbuf + 8, kv_fcs);
    sd_write(kv_pgoff(pg), kv_wbuf, KV_PAGE);
    kv_n_pages = kv_n_pages + 1;
    return 0;
}

fn kv_wpage(pg: u64) -> u64 {
    store64(kv_wbuf + 8, 0);
    store64(kv_wbuf + 16, pg);
    store64(kv_wbuf + 32, kv_wgen);
    kv_fcs = kv_csum(kv_wbuf, KV_PAGE, kv_page_seed(pg, kv_wgen));
    store64(kv_wbuf + 8, kv_fcs);
    if kv_canary == 3 && kv_dn < KV_CDN {
        // Canary: hold the page back until after the superblock write.
        sd_copy(kv_dbuf + kv_dn * KV_PAGE, kv_wbuf, KV_PAGE);
        store64(kv_dpg + kv_dn * 8, pg);
        kv_dn = kv_dn + 1;
    } else {
        kv_wout(pg);
    }
    kv_n_pages = kv_n_pages + 1;
    return 0;
}

// Checkpoint pages go out in runs: the image in kv_wbuf joins the run in
// kv_runb when it is the next page of the run (the free stack hands out
// ascending pages), else the run is written as one sd_write first.
fn kv_wout(pg: u64) -> u64 {
    if kv_run_n != 0 && (pg != kv_run_pg + kv_run_n || kv_run_n == KV_RUN) {
        kv_wflush();
    }
    if kv_run_n == 0 {
        kv_run_pg = pg;
    }
    if kv_run_n == KV_RUN {
        exit(88);
    }
    sd_copy(kv_runb + kv_run_n * KV_PAGE, kv_wbuf, KV_PAGE);
    kv_run_n = kv_run_n + 1;
    return 0;
}

fn kv_wflush() -> u64 {
    if kv_run_n != 0 {
        sd_write(kv_pgoff(kv_run_pg), kv_runb, kv_run_n * KV_PAGE);
        kv_n_runs = kv_n_runs + 1;
        kv_run_n = 0;
    }
    return 0;
}

// Writes dirty node s (height h) and its dirty descendants to fresh
// pages; returns s's page number (its checksum in kv_scs).
fn kv_flush(s: u64, h: u64) -> u64 {
    if load64(kv_sdirty + s * 8) == 0 {
        return load64(kv_spg + s * 8);
    }
    let p = kv_pg(s);
    let n = kv_n(p);
    let i = 0;
    if h > 1 {
        while i < n fuel 128 {
            let w = kv_child(p, i);
            if (w & KV_RES) != 0 {
                kv_flush(w ^ KV_RES, h - 1);
            }
            i = i + 1;
        }
    }
    sd_copy(kv_wbuf, p, KV_PAGE);
    if h > 1 {
        i = 0;
        while i < n fuel 128 {
            let w = kv_child(p, i);
            if (w & KV_RES) != 0 {
                let c = w ^ KV_RES;
                store64(kv_wbuf + KV_PH + i * KV_IE, load64(kv_spg + c * 8));
                store64(kv_wbuf + KV_PH + i * KV_IE + 8, load64(kv_scs + c * 8));
            }
            i = i + 1;
        }
    }
    kv_page_gone(load64(kv_spg + s * 8));
    let pg = kv_palloc();
    store64(kv_spg + s * 8, pg);
    kv_wpage(pg);
    store64(kv_scs + s * 8, kv_fcs);
    store64(kv_sdirty + s * 8, 0);
    kv_ndirty = kv_ndirty - 1;
    return pg;
}

// Writes the free list of the superblock of gen kv_wgen: every page below
// the high-water mark that is free once that superblock is durable (the
// free stack and the pending pages, which include the previous list's
// pages), as extents (u32 first page, u32 length, ascending) in chained
// pages (kind 3, n extents from byte 48, word3 the next page, word5 its
// checksum) taken from the free stack and written last first. The work is
// O(f log f) in the free pages below the high-water mark, never in the
// disk size. Returns the head page (0: none), its checksum in kv_fcs, the
// page count in kv_flc; kv_flpg holds the new list's pages.
fn kv_write_fl() -> u64 {
    kv_sort(kv_pend, kv_npend);
    // Taking k list pages off the stack can split one extent each.
    let e0 = kv_fextents();
    let k = (e0 + KV_FLX - 1) / KV_FLX;
    while (e0 + k + KV_FLX - 1) / KV_FLX > k fuel KV_FUEL {
        k = k + 1;
    }
    if e0 == 0 {
        k = 0;
    }
    let i = 0;
    while i < k fuel KV_FUEL {
        store64(kv_flpg + i * 8, kv_palloc());
        i = i + 1;
    }
    kv_nfl = k;
    // The extents, in kv_ftmp as (first, length) pairs.
    kv_fi = kv_nfree;
    kv_fj = 0;
    let ne = 0;
    let total = 0;
    let pg = kv_fnext();
    while pg != 0 fuel KV_FUEL {
        if ne > 0 && load64(kv_ftmp + (ne - 1) * 16) + load64(kv_ftmp + (ne - 1) * 16 + 8) == pg {
            store64(kv_ftmp + (ne - 1) * 16 + 8, load64(kv_ftmp + (ne - 1) * 16 + 8) + 1);
        } else {
            store64(kv_ftmp + ne * 16, pg);
            store64(kv_ftmp + ne * 16 + 8, 1);
            ne = ne + 1;
        }
        total = total + 1;
        pg = kv_fnext();
    }
    if ne > k * KV_FLX {
        exit(86);
    }
    kv_flc = total;
    let next = 0;
    let ncs = 0;
    let j = k;
    while j > 0 fuel KV_FUEL {
        j = j - 1;
        sd_zero(kv_wbuf, KV_PAGE);
        let first = j * KV_FLX;
        let n = 0;
        if ne > first {
            n = ne - first;
        }
        if n > KV_FLX {
            n = KV_FLX;
        }
        let e = 0;
        while e < n fuel 507 {
            let x = kv_ftmp + (first + e) * 16;
            store64(kv_wbuf + KV_FLH + e * 8, load64(x) | (load64(x + 8) << 32));
            e = e + 1;
        }
        store64(kv_wbuf, 3 | (n << 8));
        store64(kv_wbuf + 24, next);
        store64(kv_wbuf + 40, ncs);
        next = load64(kv_flpg + j * 8);
        kv_wpage(next);
        ncs = kv_fcs;
    }
    kv_n_flpages = kv_n_flpages + k;
    kv_fcs = ncs;
    return next;
}

// The gen marker (gen g under superblock checksum cs) in kv_mbuf; 1 when
// kv_mbuf holds a valid one (after a read).
fn kv_marker_set(g: u64, cs: u64) -> u64 {
    sd_zero(kv_mbuf, 512);
    store64(kv_mbuf, KV_MAGIC_MK);
    store64(kv_mbuf + 8, g);
    store64(kv_mbuf + 16, cs);
    store64(kv_mbuf + 24, kv_csum(kv_mbuf, 24, KV_CS_SEED));
    return 0;
}

fn kv_marker_ok() -> u64 {
    if load64(kv_mbuf) != KV_MAGIC_MK || load64(kv_mbuf + 24) != kv_csum(kv_mbuf, 24, KV_CS_SEED) {
        return 0;
    }
    return 1;
}

// A checkpoint in two steps. kv_ck_begin writes every dirty node and the
// free list (sd_write: this process reads them back like any page) and
// builds the superblock of gen + 1 and its gen marker; kv_ck_end runs the
// durability tail (fsync, the superblock, fsync, the marker, fsync), or
// waits for the device's syncer to have run it (sd_tail_send: filedisk's
// forked syncer, off this thread), then frees the pages that superblock
// released and restarts the log under the new gen. kv_checkpoint does both
// at once. With kv_defer_on, a commit over the dirty budget parks the
// checkpoint in flight (kv_ck_park) and returns; the store is then read,
// and written by nothing but the tail: kv_quiet ends it before any commit
// or checkpoint writes, so the device sees the synchronous checkpoint's
// writes in the same order and recovery is unchanged (a crash leaves gen
// kv_gen with its log, every acknowledged commit, or gen + 1). Nothing
// frees a page while one is in flight (only a commit's apply and spills
// do; kv_page_gone halts, exit 89, if one did), so the pages kv_ck_end
// frees are exactly the ones its superblock lists as free once durable.
// A KvQuiet (made only by kv_quiet, once no checkpoint is in flight) lets
// its holder write the log; starting a checkpoint consumes it, so nothing
// writes the log while that checkpoint (a KvCkFly) is in flight.
session KvCkpt {
    -> KvQuiet by kv_quiet;
    KvQuiet: kv_log_append;
    KvQuiet -> KvCkFly by kv_ck_begin;
    KvQuiet -> by kv_quiet_end;
    KvCkFly -> by kv_ck_park1;
    -> KvCkFly by kv_ck_unpark;
    KvCkFly -> by kv_ck_end;
    KvCkFly -> by kv_ck_lost;
    parks kv_ck_park;
    drain kv_ck_drain;
    outlives;
}

// Commits over the dirty budget leave their checkpoint in flight (the node).
fn kv_pf_on(tables: u64) -> u64 { kv_pf_tables = tables; return 0; }
fn kv_defer_on() -> u64 { kv_defer = 1; return sd_syncer_start(); }
fn kv_quiet() -> KvQuiet { let t = kv_ck_unpark(0); if t != 0 { kv_ck_end(t); } return 1; }

@total fn kv_quiet_end(q: KvQuiet) -> u64 { return 0; }
// A crash took the in-flight checkpoint (DST: kv_open in the same process).
@total fn kv_ck_lost(t: KvCkFly) -> u64 { return 0; }
fn kv_ck_park1(i: u64, t: KvCkFly) -> u64 { kv_ck_park[i] = t; return 0; }
@total fn kv_ck_flying() -> u64 { if kv_ck_park[0] != 0 { return 1; } return 0; }
fn kv_ck_unpark(i: u64) -> KvCkFly { let t = kv_ck_park[i]; kv_ck_park[i] = 0; return t; }

// Ends the in-flight checkpoint, then exits with code.
fn kv_ck_drain(code: u64) -> u64 {
    let i = 0;
    while i < 1 fuel 1 { let t = kv_ck_unpark(i); if t != 0 { kv_ck_end(t); } i = i + 1; }
    return kv_exit(code);
}
@total fn kv_exit(code: u64) -> u64 { exit(code); return 0; }

fn kv_checkpoint() -> u64 { let q = kv_quiet(); let t = kv_ck_begin(q); kv_ck_end(t); return 0; }

fn kv_ck_begin(q: KvQuiet) -> KvCkFly {
    let ng = kv_gen + 1;
    kv_wgen = ng;
    let before = kv_n_pages;
    kv_dn = 0;
    let rp = kv_flush(kv_root, kv_height);
    // The previous free list's pages are free once this superblock is.
    let fj = 0;
    while fj < kv_nfl fuel KV_FUEL {
        kv_page_gone(load64(kv_flpg + fj * 8));
        fj = fj + 1;
    }
    let flh = kv_write_fl();
    let flcs = kv_fcs;
    if kv_n_pages - before > kv_n_ckpt_max {
        kv_n_ckpt_max = kv_n_pages - before;
    }
    kv_wflush();
    sd_zero(kv_sbuf, 512);
    store64(kv_sbuf, KV_MAGIC_SB);
    store64(kv_sbuf + 8, ng);
    store64(kv_sbuf + 16, ng % 2);
    store64(kv_sbuf + 24, rp);
    store64(kv_sbuf + 32, kv_height);
    store64(kv_sbuf + 40, kv_live);
    store64(kv_sbuf + 48, kv_seq);
    store64(kv_sbuf + 56, kv_block);
    store64(kv_sbuf + 64, kv_npages);
    store64(kv_sbuf + 72, kv_log_size);
    store64(kv_sbuf + 80, load64(kv_scs + kv_root * 8));
    store64(kv_sbuf + 88, flh);
    store64(kv_sbuf + 96, flcs);
    store64(kv_sbuf + 104, kv_hw);
    store64(kv_sbuf + 112, kv_flc);
    let sbcs = kv_csum(kv_sbuf, KV_SBC, KV_CS_SEED);
    store64(kv_sbuf + KV_SBC, sbcs);
    // The durable record of the newest gen, apart from the superblock.
    kv_marker_set(ng, sbcs);
    kv_ck_ng = ng;
    kv_ck_sbcs = sbcs;
    kv_ck_async = 0;
    if kv_canary != 3 {
        kv_ck_async = sd_tail_send((ng % 2) * 512, kv_sbuf, KV_LOG_OFF, kv_mbuf);
    }
    return 1;
}

fn kv_ck_end(t: KvCkFly) -> u64 {
    let ng = kv_ck_ng;
    if kv_ck_async != 0 {
        sd_tail_wait();
    } else {
        if kv_canary != 3 {
            sd_fsync();
        }
        sd_write((ng % 2) * 512, kv_sbuf, 512);
        if kv_canary == 3 {
            let d = 0;
            while d < kv_dn fuel 65 {
                sd_write(kv_pgoff(load64(kv_dpg + d * 8)), kv_dbuf + d * KV_PAGE, KV_PAGE);
                d = d + 1;
            }
        }
        sd_fsync();
        sd_write(KV_LOG_OFF, kv_mbuf, 512);
        sd_fsync();
    }
    kv_fmerge();
    kv_gen = ng;
    kv_sbcs = kv_ck_sbcs;
    kv_prev = kv_ck_sbcs;
    kv_tail = KV_LOG_DATA;
    kv_n_checkpoints = kv_n_checkpoints + 1;
    return 0;
}

// A commit's log on its way to the media: with kv_defer_on the log's fsync
// runs on the device's syncer (sd_sync_send) while the commit applies its
// batch in memory, and kv_log_wait, which the commit calls before it
// returns or starts a checkpoint, waits for it: an acknowledged commit is
// durable as before (kv_log_async: 1 while the syncer has it).
var kv_log_async: u64;
session KvLog {
    -> KvLogFly by kv_log_append;
    KvLogFly -> by kv_log_wait;
}

// Writes a commit's sectors to both log halves at log offset off, then
// fsyncs them, here or on the syncer (canary 1: no fsync).
fn kv_log_append(q: KvQuiet, off: u64, region: u64) -> KvLogFly {
    kv_write_run(KV_LOG_OFF + off, kv_lbuf, region);
    kv_write_run(KV_LOG_OFF + kv_half + off, kv_lbuf, region);
    kv_log_async = 0;
    if kv_canary != 1 {
        if kv_defer != 0 { kv_log_async = sd_sync_send(); }
        if kv_log_async == 0 { sd_fsync(); }
    }
    return 1;
}

fn kv_log_wait(t: KvLogFly) -> u64 { if kv_log_async == 1 { kv_log_async = 0; sd_tail_wait(); } return 0; }

fn kv_commit(block: u64) -> u64 {
    let nsec = (KV_HDR + kv_batch_len + KV_SP - 1) / KV_SP;
    let region = nsec * 512;
    let q = kv_quiet();
    if kv_tail + region > kv_lend { let t0 = kv_ck_begin(q); kv_ck_end(t0); q = kv_quiet(); }
    let h = kv_cbuf;
    store64(h, KV_MAGIC_C);
    store64(h + 8, kv_gen);
    store64(h + 16, kv_seq + 1);
    store64(h + 24, block);
    store64(h + 32, kv_batch_len);
    store64(h + 40, kv_batch_n);
    store64(h + 48, 0);
    store64(h + 56, kv_sbcs);
    store64(h + 64, kv_prev);
    sd_zero(h + 72, KV_HDR - 72);
    sd_zero(h + KV_HDR + kv_batch_len, nsec * KV_SP - KV_HDR - kv_batch_len);
    let cs = kv_commit_cs(h, kv_batch_len);
    store64(h + 48, cs);
    // Sectors of 504 payload bytes and a tag binding (checksum, index):
    // a copy whose every sector has its tag was written whole.
    let i = 0;
    while i < nsec fuel KV_FUEL {
        sd_copy(kv_lbuf + i * 512, h + i * KV_SP, KV_SP);
        store64(kv_lbuf + i * 512 + KV_SP, kv_tag(cs, i));
        i = i + 1;
    }
    // The leaves the batch lands in start loading while the log is written.
    let pf = 0;
    let pr = 0;
    while kv_pf_tables != 0 && pr < kv_batch_n && pf + 8 <= kv_batch_len fuel KV_FUEL {
        let w = load64(kv_batch + pf);
        let t = (w >> 8) & 255;
        if t < 64 && ((kv_pf_tables >> t) & 1) == 1 { kv_pf(t, kv_batch + pf + 8, (w >> 16) & 255); }
        pf = pf + 8 + kv_round((w >> 16) & 255, 8);
        if (w & 255) == 1 { pf = pf + kv_round(w >> 24, 8); }
        pr = pr + 1;
    }
    let lf = kv_log_append(q, kv_tail, region);
    // Applying the batch splits, merges and frees nodes: an open cursor's
    // path would name stale pool slots (kv_next would read, and load
    // children into, slots now holding other nodes).
    kv_cur_ok = 0;
    kv_recs(kv_batch, kv_batch_len, kv_batch_n, 1);
    kv_log_wait(lf);
    kv_seq = kv_seq + 1;
    kv_block = block;
    kv_prev = cs;
    kv_tail = kv_tail + region;
    kv_n_wal_bytes = kv_n_wal_bytes + 2 * region;
    kv_batch_len = 0;
    kv_batch_n = 0;
    kv_n_commits = kv_n_commits + 1;
    let budget = kv_dbudget;
    if budget == 0 {
        budget = kv_pool_n / 2;
    }
    if kv_ndirty > budget {
        // Dirty-page budget: the commit is durable; write the tree now
        // (kv_defer: its tail in flight until the next write).
        let t = kv_ck_begin(q);
        if kv_defer != 0 { kv_ck_park1(0, t); kv_n_deferred = kv_n_deferred + 1; } else { kv_ck_end(t); }
        kv_n_budget_ckpts = kv_n_budget_ckpts + 1;
    } else {
        kv_quiet_end(q);
    }
    return 1;
}

// The tag of sector i of a commit with checksum cs (its last 8 bytes).
fn kv_tag(cs: u64, i: u64) -> u64 {
    return kv_mix(cs ^ wmul(i + 1, 0x9E3779B97F4A7C15) ^ KV_MAGIC_C);
}

// Reads the commit copy at abs (log offset off of its half) into kv_cbuf,
// tags stripped: 1 when it has the magic, sane sizes, fits, and every
// sector carries its tag (canary 2: tags not checked), else 0. The
// checksum is not checked.
fn kv_rd(abs: u64, off: u64) -> u64 {
    let h = kv_cbuf;
    sd_read(abs, kv_lbuf, 512);
    sd_copy(h, kv_lbuf, KV_HDR);
    let blen = load64(h + 32);
    if load64(h) != KV_MAGIC_C || blen > kv_batch_cap || load64(h + 40) > blen {
        return 0;
    }
    let nsec = (KV_HDR + blen + KV_SP - 1) / KV_SP;
    if off + nsec * 512 > kv_lend {
        return 0;
    }
    if nsec > 1 {
        sd_read(abs + 512, kv_lbuf + 512, nsec * 512 - 512);
    }
    let cs = load64(h + 48);
    let i = 0;
    while i < nsec fuel KV_FUEL {
        if load64(kv_lbuf + i * 512 + KV_SP) != kv_tag(cs, i) && kv_canary != 2 {
            return 0;
        }
        sd_copy(h + i * KV_SP, kv_lbuf + i * 512, KV_SP);
        i = i + 1;
    }
    return 1;
}

// The copy at abs (offset off): 1 when it is the next commit to replay
// (gen, seq, superblock and previous-commit checksums, checksum, records;
// canary 2: no checksum or record check), in kv_cbuf; 2 when it is that
// commit written whole (every sector tagged) but its checksum fails:
// media damage, not a torn write; else 0.
fn kv_try(abs: u64, off: u64) -> u64 {
    if kv_rd(abs, off) == 0 {
        return 0;
    }
    let h = kv_cbuf;
    if load64(h + 8) != kv_gen || load64(h + 16) != kv_seq + 1 {
        return 0;
    }
    if kv_canary == 2 {
        return 1;
    }
    let blen = load64(h + 32);
    if kv_commit_cs(h, blen) != load64(h + 48) {
        return 2;
    }
    if load64(h + 56) != kv_sbcs || (load64(h + 64) != kv_prev && kv_canary != 6)
        || kv_recs(h + KV_HDR, blen, load64(h + 40), 0) != 0 {
        return 0;
    }
    return 1;
}

// ---- recovery -----------------------------------------------------------

// A valid superblock in slot i is loaded into kv_sbuf; returns its gen,
// or 0 when the slot holds none.
fn kv_sb_read(i: u64) -> u64 {
    sd_read(i * 512, kv_sbuf, 512);
    if load64(kv_sbuf) != KV_MAGIC_SB || load64(kv_sbuf + KV_SBC) != kv_csum(kv_sbuf, KV_SBC, KV_CS_SEED)
        || load64(kv_sbuf + 104) == 0 || load64(kv_sbuf + 104) > kv_npages {
        return 0;
    }
    let g = load64(kv_sbuf + 8);
    let h = load64(kv_sbuf + 32);
    if g == 0 || load64(kv_sbuf + 16) != g % 2 || i != g % 2 || h == 0 || h > KV_MAXH
        || load64(kv_sbuf + 64) != kv_npages || load64(kv_sbuf + 72) != kv_log_size {
        return 0;
    }
    return g;
}

// Loads page pg (a node of height h whose parent recorded checksum ecs)
// and its subtree; returns its slot, or KV_BAD when any page fails its
// checks.
// Scans the durable subtree of page pg (height h, checksum ecs) on disk,
// verifying every page (kv_chk_page) and that none is reached twice (marks
// kv_used 1); adds its keys to kv_live. 0 ok, 1 corrupt.
// Reads pages 1 .. kv_hw - 1 in order, KV_RUN at a time (sequential I/O),
// and checks each on its own (kv_chk_page against its stored checksum,
// as a leaf or an internal node by its kind): kv_pcs gets its checksum,
// kv_pinf 1 | kind << 1 | n << 8 when it checks, else 0. Free pages may
// hold anything; only pages the tree walk reaches matter.
fn kv_prescan() -> u64 {
    let pg = 1;
    while pg < kv_hw fuel KV_FUEL {
        let c = kv_hw - pg;
        if c > KV_RUN {
            c = KV_RUN;
        }
        sd_read(kv_pgoff(pg), kv_runb, c * KV_PAGE);
        let j = 0;
        while j < c fuel 65 {
            let b = kv_runb + j * KV_PAGE;
            let cs = load64(b + 8);
            let kind = load64(b) & 255;
            let h = 2;
            if kind == 1 {
                h = 1;
            }
            store64(kv_pcs + (pg + j) * 8, cs);
            store64(kv_pinf + (pg + j) * 8, 0);
            if (kind == 1 || kind == 2) && kv_chk_page(b, pg + j, cs, h) == 0 {
                store64(kv_pinf + (pg + j) * 8, 1 | (kind << 1) | (kv_n(b) << 8));
            }
            j = j + 1;
        }
        pg = pg + c;
    }
    return 0;
}

// The tree walk over kv_prescan's results: page pg must have checked, have
// checksum ecs (the parent's record; canary 7: not compared), be of the
// kind height h needs and be reached once; internal pages are read again
// for their children. Adds leaf counts to kv_live. 0 ok, 1 corrupt.
fn kv_scan2(pg: u64, h: u64, ecs: u64, lvl: u64) -> u64 {
    if pg == 0 || pg >= kv_hw || lvl > KV_MAXH {
        return 1;
    }
    if load8(kv_used + pg) != 0 {
        return 1;
    }
    store8(kv_used + pg, 1);
    let inf = load64(kv_pinf + pg * 8);
    if (inf & 1) == 0 || (load64(kv_pcs + pg * 8) != ecs && kv_canary != 7) {
        return 1;
    }
    let kind = (inf >> 1) & 127;
    if h == 1 {
        if kind != 1 {
            return 1;
        }
        kv_live = kv_live + (inf >> 8);
        return 0;
    }
    if kind != 2 {
        return 1;
    }
    let b = kv_scanb + lvl * KV_PAGE;
    sd_read(kv_pgoff(pg), b, KV_PAGE);
    if kv_chk_page(b, pg, ecs, h) != 0 {
        return 1;
    }
    let n = kv_n(b);
    let i = 0;
    while i < n fuel 128 {
        if kv_scan2(kv_child(b, i), h - 1, load64(b + KV_PH + i * KV_IE + 8), lvl + 1) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn kv_scan(pg: u64, h: u64, ecs: u64, lvl: u64) -> u64 {
    if pg == 0 || pg >= kv_hw || lvl > KV_MAXH {
        return 1;
    }
    if load8(kv_used + pg) != 0 {
        return 1;
    }
    store8(kv_used + pg, 1);
    let b = kv_scanb + lvl * KV_PAGE;
    sd_read(kv_pgoff(pg), b, KV_PAGE);
    if kv_chk_page(b, pg, ecs, h) != 0 {
        return 1;
    }
    let n = kv_n(b);
    if h == 1 {
        kv_live = kv_live + n;
        return 0;
    }
    let i = 0;
    while i < n fuel 128 {
        if kv_scan(kv_child(b, i), h - 1, load64(b + KV_PH + i * KV_IE + 8), lvl + 1) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Loads the free list of the superblock in kv_sbuf: verifies each list
// page (checksum = the record before it, page number, gen, kind 3, count)
// and that its extents ascend, are non-empty, end at or below the
// high-water mark and hold no page used or listed twice (marks list pages
// 3, entries 2 in kv_used), and fills the free stack (lowest on top).
// 0 ok, 1 corrupt.
fn kv_load_fl() -> u64 {
    let pg = load64(kv_sbuf + 88);
    let ecs = load64(kv_sbuf + 96);
    let want = load64(kv_sbuf + 112);
    let total = 0;
    let last = 0;
    kv_nfl = 0;
    if want >= kv_hw {
        return 1;
    }
    while pg != 0 fuel KV_FUEL {
        if pg >= kv_hw || load8(kv_used + pg) != 0 || kv_nfl > kv_npages / KV_FLE {
            return 1;
        }
        store8(kv_used + pg, 3);
        store64(kv_flpg + kv_nfl * 8, pg);
        kv_nfl = kv_nfl + 1;
        let p = kv_scr;
        sd_read(kv_pgoff(pg), p, KV_PAGE);
        let cs = load64(p + 8);
        store64(p + 8, 0);
        let pgen = load64(p + 32);
        if kv_canary != 7 {
            if cs != ecs || cs != kv_csum(p, KV_PAGE, kv_page_seed(pg, pgen)) {
                return 1;
            }
        }
        let n = kv_n(p);
        if load64(p + 16) != pg || pgen == 0 || pgen > kv_gen || (load64(p) & 255) != 3
            || (load64(p) >> 24) != 0 || n > KV_FLX {
            return 1;
        }
        let i = 0;
        while i < n fuel 507 {
            let w = load64(p + KV_FLH + i * 8);
            let first = w & 0xFFFFFFFF;
            let len = w >> 32;
            if first <= last || len == 0 || first + len > kv_hw || total + len > want {
                return 1;
            }
            let e = first;
            while e < first + len fuel KV_FUEL {
                if load8(kv_used + e) != 0 {
                    return 1;
                }
                store8(kv_used + e, 2);
                store64(kv_ftmp + total * 8, e);
                total = total + 1;
                e = e + 1;
            }
            last = first + len - 1;
            i = i + 1;
        }
        pg = load64(p + 24);
        ecs = load64(p + 40);
    }
    if total != want {
        return 1;
    }
    // Ascending in kv_ftmp; the stack wants the lowest on top.
    let j = 0;
    while j < total fuel KV_FUEL {
        store64(kv_fstk + j * 8, load64(kv_ftmp + (total - 1 - j) * 8));
        j = j + 1;
    }
    kv_nfree = total;
    return 0;
}

// 1 when the log sector at off starts a valid commit of a newer gen, or of
// this or an older gen with a seq beyond what replay reached. Commits are
// written one at a time and fsynced before the next starts, so such a commit
// proves that a durable, acknowledged commit before it was lost (bit rot, a
// misdirected write, or a rotted newest superblock): recovery must report
// corruption, not roll back silently, and must not truncate (a later commit
// would otherwise line up with the stale suffix and resurrect it). An older
// gen's commit is covered by every superblock of a later gen (a checkpoint
// covers every commit before it), so its seq is at most the superblock's;
// one beyond it means the superblock is stale: e.g. recovery fell back past
// a damaged newest superblock whose marker was never written, the store
// went on committing under the older gen, and the damaged slot later
// reverted to its once-valid contents.
fn kv_stale_ahead(abs: u64, off: u64) -> u64 {
    if kv_rd(abs, off) == 0 {
        return 0;
    }
    let h = kv_cbuf;
    let g = load64(h + 8);
    if g <= kv_gen && load64(h + 16) <= kv_seq {
        return 0;
    }
    if kv_commit_cs(h, load64(h + 32)) != load64(h + 48) {
        return 0;
    }
    return 1;
}

// Inverse of kv_mix (murmur3's fmix64 is a bijection), so a sector tag
// names the checksum it was made for: kv_untag(kv_tag(cs, i), i) == cs.
@total fn kv_unmix(h: u64) -> u64 {
    let z = h ^ (h >> 33);
    z = wmul(z, 0x9CB4B2F8129337DB);
    z = z ^ (z >> 33);
    z = wmul(z, 0x4F74430C22A54005);
    return z ^ (z >> 33);
}

fn kv_untag(t: u64, i: u64) -> u64 {
    return kv_unmix(t) ^ wmul(i + 1, 0x9E3779B97F4A7C15) ^ KV_MAGIC_C;
}

// 1 when x is within 3 bits of t: a sector tag hit by rot still names its
// commit, while a tag from any other write (an older commit, a page,
// garbage) differs in about 32 bits (a false match is ~2^-50).
fn kv_near(x: u64, t: u64) -> u64 {
    let v = x ^ t;
    v = v - ((v >> 1) & 0x5555555555555555);
    v = (v & 0x3333333333333333) + ((v >> 2) & 0x3333333333333333);
    v = (v + (v >> 4)) & 0x0F0F0F0F0F0F0F0F;
    return (wmul(v, 0x0101010101010101) >> 56) <= 3;
}

// Writes the header fields recovery already knows for the next commit
// (magic, gen, seq, superblock and previous-commit checksums, the zero
// tail; canary 6 keeps the stored previous checksum) and the candidate
// checksum and length into the image in kv_cbuf. The checksum covers every
// one of them, so this repairs rot in them and cannot make any other
// commit pass.
fn kv_fixhdr(cs: u64, blen: u64) -> u64 {
    let h = kv_cbuf;
    store64(h, KV_MAGIC_C);
    store64(h + 8, kv_gen);
    store64(h + 16, kv_seq + 1);
    store64(h + 32, blen);
    store64(h + 48, cs);
    store64(h + 56, kv_sbcs);
    if kv_canary != 6 {
        store64(h + 64, kv_prev);
    }
    sd_zero(h + 72, KV_HDR - 72);
    return 0;
}

// Builds commit (checksum cs, blen body bytes) at log offset off in kv_cbuf
// from the two copies (raw in kv_lbuf, kv_lbuf2): each sector from a copy
// whose tag (nearly, kv_near) matches (cs, index); where both do but their
// words differ (rot in one), every combination of up to 6 such words is
// tried, with the known header fields restored (kv_fixhdr). 0 when some
// sector is in neither copy (a torn write) or the copies do not fit; 1
// when a combination has checksum cs (canary 2: the first, unchecked); 2
// when every sector is present but none checks (damaged after being
// written whole).
fn kv_merge(off: u64, cs: u64, blen: u64) -> u64 {
    if blen > kv_batch_cap {
        return 0;
    }
    let nsec = (KV_HDR + blen + KV_SP - 1) / KV_SP;
    if off + nsec * 512 > kv_lend {
        return 0;
    }
    sd_read(KV_LOG_OFF + off, kv_lbuf, nsec * 512);
    sd_read(KV_LOG_OFF + kv_half + off, kv_lbuf2, nsec * 512);
    let h = kv_cbuf;
    let d = 0;
    let i = 0;
    while i < nsec fuel KV_FUEL {
        let t = kv_tag(cs, i);
        let a = kv_lbuf + i * 512;
        let b = kv_lbuf2 + i * 512;
        let ta = kv_near(load64(a + KV_SP), t);
        let tb = kv_near(load64(b + KV_SP), t);
        if ta {
            sd_copy(h + i * KV_SP, a, KV_SP);
            if tb {
                let j = 0;
                while j < KV_SP fuel 64 {
                    if load64(a + j) != load64(b + j) {
                        if d < 6 {
                            store64(kv_dsec + d * 8, i * 512 + j);
                        }
                        d = d + 1;
                    }
                    j = j + 8;
                }
            }
        } else if tb {
            sd_copy(h + i * KV_SP, b, KV_SP);
        } else if kv_canary != 2 {
            return 0;
        }
        i = i + 1;
    }
    if kv_canary == 2 {
        return 1;
    }
    if d > 6 {
        d = 6;
    }
    let m = 0;
    while m < (1 << d) fuel 65 {
        let k = 0;
        while k < d fuel 7 {
            let x = load64(kv_dsec + k * 8);
            let src = kv_lbuf;
            if ((m >> k) & 1) == 1 {
                src = kv_lbuf2;
            }
            store64(h + (x / 512) * KV_SP + x % 512, load64(src + x));
            k = k + 1;
        }
        kv_fixhdr(cs, blen);
        if kv_commit_cs(h, blen) == cs {
            if m != 0 {
                kv_n_merged = kv_n_merged + 1;
            }
            return 1;
        }
        m = m + 1;
    }
    return 2;
}

// The body length of the commit (checksum cs) at log offset off implied by
// walking cnt records from its first body byte, sectors taken from a copy
// whose tag (nearly) matches; KV_BAD when a sector is missing or a record
// is malformed. Recovers the length when it rotted in both copies.
fn kv_parse_blen(off: u64, cs: u64, cnt: u64) -> u64 {
    if cnt > kv_batch_cap / 8 {
        return KV_BAD;
    }
    let h = kv_cbuf;
    let have = 0;
    let pos = KV_HDR;
    let r = 0;
    while r <= cnt fuel KV_FUEL {
        // Sectors through the one holding the record word at pos (or, at
        // the end, the last byte).
        let need = (pos + 8 + KV_SP - 1) / KV_SP;
        if r == cnt {
            need = (pos + KV_SP - 1) / KV_SP;
        }
        while have < need fuel KV_FUEL {
            if KV_LOG_DATA + (have + 1) * 512 > kv_lend || off + (have + 1) * 512 > kv_lend {
                return KV_BAD;
            }
            let t = kv_tag(cs, have);
            sd_read(KV_LOG_OFF + off + have * 512, kv_lbuf, 512);
            if kv_near(load64(kv_lbuf + KV_SP), t) == 0 {
                sd_read(KV_LOG_OFF + kv_half + off + have * 512, kv_lbuf, 512);
                if kv_near(load64(kv_lbuf + KV_SP), t) == 0 {
                    return KV_BAD;
                }
            }
            sd_copy(h + have * KV_SP, kv_lbuf, KV_SP);
            have = have + 1;
        }
        if r == cnt {
            break;
        }
        let w = load64(h + pos);
        let op = w & 255;
        let klen = (w >> 16) & 255;
        let vlen = w >> 24;
        if vlen > KV_VMAX || klen > KV_KMAX || (op != 1 && op != 2) || (op == 2 && vlen != 0) {
            return KV_BAD;
        }
        pos = pos + 8 + kv_round(klen, 8);
        if op == 1 {
            pos = pos + kv_round(vlen, 8);
        }
        if pos - KV_HDR > kv_batch_cap {
            return KV_BAD;
        }
        r = r + 1;
    }
    return pos - KV_HDR;
}

// Tries commit (cs, blen) at off: 1 replayable (in kv_cbuf), 2 written
// whole but damaged, 0 absent or torn.
fn kv_cand(off: u64, cs: u64, blen: u64) -> u64 {
    if blen > kv_batch_cap {
        return 0;
    }
    let r = kv_merge(off, cs, blen);
    if r == 1 {
        let h = kv_cbuf;
        if kv_canary == 2 {
            return 1;
        }
        if load64(h + 56) == kv_sbcs && (load64(h + 64) == kv_prev || kv_canary == 6)
            && kv_recs(h + KV_HDR, blen, load64(h + 40), 0) == 0 {
            return 1;
        }
        return 0;
    }
    return r;
}

// The next commit at log offset off, from both copies: 1 replayable (in
// kv_cbuf), 2 written whole but damaged, 0 absent or torn. Candidate
// checksums: the one each copy's first-sector tag names (kv_untag; a
// checksum field that rotted in every copy does not hide the commit), and
// each copy's checksum field. A copy belongs to a candidate when its
// checksum field equals it or its first tag (nearly) matches it; lengths
// come only from copies that belong (so a stale older commit in one copy
// cannot lend its length to a torn newer one), else from walking the
// records. Damage is reported when a candidate's copies, field by field,
// name this commit: at least 4 of the magic, this gen, the next seq, this
// superblock's checksum and the previous commit's (rot may hit one field
// in every copy; a zeroed or stale sector matches at most 3: gen 0's first
// commit is mostly zeros).
fn kv_next_commit(off: u64) -> u64 {
    sd_read(KV_LOG_OFF + off, kv_lbuf, 512);
    sd_read(KV_LOG_OFF + kv_half + off, kv_lbuf2, 512);
    let ma0 = load64(kv_lbuf);
    let mb0 = load64(kv_lbuf2);
    let csa = load64(kv_lbuf + 48);
    let bla = load64(kv_lbuf + 32);
    let ga = load64(kv_lbuf + 8);
    let qa = load64(kv_lbuf + 16);
    let sa = load64(kv_lbuf + 56);
    let pa = load64(kv_lbuf + 64);
    let na = load64(kv_lbuf + 40);
    let ta = load64(kv_lbuf + KV_SP);
    let csb = load64(kv_lbuf2 + 48);
    let blb = load64(kv_lbuf2 + 32);
    let gb = load64(kv_lbuf2 + 8);
    let qb = load64(kv_lbuf2 + 16);
    let sb = load64(kv_lbuf2 + 56);
    let pb = load64(kv_lbuf2 + 64);
    let nb = load64(kv_lbuf2 + 40);
    let tb = load64(kv_lbuf2 + KV_SP);
    let da = kv_untag(ta, 0);
    let db = kv_untag(tb, 0);
    let res = 0;
    let ci = 0;
    while ci < 4 fuel 5 {
        let cs = da;
        if ci == 1 {
            cs = db;
        } else if ci == 2 {
            cs = csa;
        } else if ci == 3 {
            cs = csb;
        }
        let dup = (ci >= 1 && cs == da) || (ci >= 2 && cs == db) || (ci == 3 && cs == csa);
        let t0 = kv_tag(cs, 0);
        let ma = csa == cs || kv_near(ta, t0);
        let mb = csb == cs || kv_near(tb, t0);
        if dup == 0 && (kv_near(ta, t0) || kv_near(tb, t0)) {
            let fm = (ma && ma0 == KV_MAGIC_C) || (mb && mb0 == KV_MAGIC_C);
            let fg = (ma && ga == kv_gen) || (mb && gb == kv_gen);
            let fq = (ma && qa == kv_seq + 1) || (mb && qb == kv_seq + 1);
            let fs = (ma && sa == kv_sbcs) || (mb && sb == kv_sbcs);
            let fp = (ma && pa == kv_prev) || (mb && pb == kv_prev);
            let named = fm + fg + fq + fs + fp >= 4;
            let bi = 0;
            while bi < 4 fuel 5 {
                let blen = KV_BAD;
                if bi == 0 && ma {
                    blen = bla;
                } else if bi == 1 && mb && (ma == 0 || blb != bla) {
                    blen = blb;
                } else if bi >= 2 && named && kv_canary != 2 {
                    // Both stored lengths failed: walk the records.
                    let cnt = na;
                    if bi == 3 {
                        cnt = nb;
                    }
                    if (bi == 2 && ma) || (bi == 3 && mb && (ma == 0 || nb != na)) {
                        blen = kv_parse_blen(off, cs, cnt);
                        if blen == bla || blen == blb {
                            blen = KV_BAD;
                        }
                    }
                }
                if blen != KV_BAD {
                    let r = kv_cand(off, cs, blen);
                    if r == 1 {
                        return 1;
                    }
                    if r == 2 && named {
                        res = 2;
                    }
                }
                bi = bi + 1;
            }
        }
        ci = ci + 1;
    }
    return res;
}


// Restores both copies of the replayed commit in kv_cbuf (blen body
// bytes) at log offset off: each copy whose sectors differ from the tagged
// image is rewritten. Returns 1 when it wrote. A commit recovered from one
// copy (the other torn by the crash, or damaged) would otherwise have a
// single durable copy, and the next media fault could lose it after it
// counts as acknowledged.
fn kv_remirror(off: u64, blen: u64) -> u64 {
    let h = kv_cbuf;
    let cs = load64(h + 48);
    let nsec = (KV_HDR + blen + KV_SP - 1) / KV_SP;
    let i = 0;
    while i < nsec fuel KV_FUEL {
        sd_copy(kv_lbuf + i * 512, h + i * KV_SP, KV_SP);
        store64(kv_lbuf + i * 512 + KV_SP, kv_tag(cs, i));
        i = i + 1;
    }
    let wrote = 0;
    let c = 0;
    while c < 2 fuel 3 {
        let abs = KV_LOG_OFF + c * kv_half + off;
        sd_read(abs, kv_lbuf2, nsec * 512);
        let same = 1;
        let j = 0;
        while j < nsec * 512 fuel KV_FUEL {
            if load64(kv_lbuf + j) != load64(kv_lbuf2 + j) {
                same = 0;
                break;
            }
            j = j + 8;
        }
        if same == 0 {
            kv_write_run(abs, kv_lbuf, nsec * 512);
            wrote = 1;
        }
        c = c + 1;
    }
    if wrote == 1 {
        kv_n_remirror = kv_n_remirror + 1;
    }
    return wrote;
}

// Zeroes the 512-byte log sector at abs when it is not zero (fsync).
fn kv_zero_sector(abs: u64) -> u64 {
    sd_read(abs, kv_sbuf, 512);
    let nz = 0;
    let i = 0;
    while i < 512 fuel 513 {
        nz = nz | load64(kv_sbuf + i);
        i = i + 8;
    }
    if nz != 0 {
        sd_zero(kv_sbuf, 512);
        sd_write(abs, kv_sbuf, 512);
        sd_fsync();
        kv_n_truncates = kv_n_truncates + 1;
    }
    return 0;
}

// Recovery. 0 ok, 2 the newest superblock's tree is corrupt.
// 3 the log proves an acknowledged commit or the newest superblock was lost.
fn kv_open() -> u64 {
    let lost = kv_ck_unpark(0);
    if lost != 0 { kv_ck_lost(lost); }
    kv_soft = 1;
    kv_bad = 0;
    let rc = kv_open1();
    kv_soft = 0;
    if rc == 0 && kv_bad != 0 {
        return 2;
    }
    return rc;
}

// Every pool slot free, nothing dirty (kv_open1, kv_reader_refresh). Slot
// 0 is never used: 0 means "no new sibling" in kv_t_put.
fn kv_pool_reset() -> u64 {
    let i = 0;
    while i < kv_pool_n - 1 fuel KV_FUEL {
        store64(kv_sfree + i * 8, kv_pool_n - 1 - i);
        i = i + 1;
    }
    i = 0;
    while i < kv_pool_n fuel KV_FUEL {
        store64(kv_sused + i * 8, 0);
        store64(kv_sdirty + i * 8, 0);
        i = i + 1;
    }
    kv_nsfree = kv_pool_n - 1;
    kv_ndirty = 0;
    kv_hand = 1;
    kv_epoch = kv_epoch + 1;
    return 0;
}

// The newer valid superblock loaded into kv_sbuf: its gen, 0 when neither
// slot holds one.
fn kv_sb_best() -> u64 {
    let g0 = kv_sb_read(0);
    let g1 = kv_sb_read(1);
    if g0 > g1 {
        kv_sb_read(0);
        return g0;
    }
    if g1 != 0 {
        kv_sb_read(1);
        return g1;
    }
    return 0;
}

// ---- reader -------------------------------------------------------------
//
// A reader (kv_reader_on) is a process forked from the store's owner that
// shares its file and only reads: the split mempool process over a disk
// store (node/spv.tl, node/state_disk.tl). It keeps none of the owner's
// nodes: kv_reader_refresh forgets the pool (clean and dirty nodes alike:
// a reader writes nothing, so nothing is lost) and loads the root of the
// newest valid superblock, without the log (the commits after it are the
// owner's; node/state_disk.tl's reader holds what they wrote in its tables).
// The owner frees pages at a checkpoint and may reuse them once its
// superblock is durable, so a reader's tree can reach a page that holds
// something else by then: kv_chk_page finds a checksum, gen or page number
// that is not the parent's record (the seed mixes page and gen), and
// kv_cslot sets kv_bad and goes on over a stand-in (an operation through
// one finds nothing) instead of stopping the process (exit 83). The caller
// then refreshes and runs the operation again (store/eng.tl eng_vget). A
// reader's device refuses every write (sd_ro: exit 68), and its pool holds
// at most pages nodes (store/eng.tl keeps it in 16 .. 131,072).
var kv_reader: u64;
var kv_n_refresh: u64;

fn kv_reader_on(pages: u64) -> u64 {
    kv_reader = 1;
    sd_ro = 1;
    if kv_pool_n > pages {
        kv_pool_n = pages;
    }
    return kv_reader_refresh();
}

// A reader's view (kv_reader_on first): the newest valid superblock's
// tree, with an empty pool: 0, or 1 when there is none or its root page
// fails its checks (an empty tree then: every read finds nothing, and
// kv_bad is set).
fn kv_reader_refresh() -> u64 {
    kv_n_refresh = kv_n_refresh + 1;
    kv_pool_reset();
    kv_cur_ok = 0;
    let best = kv_sb_best();
    let rs = kv_salloc();
    let rp = kv_pg(rs);
    kv_root = rs;
    let rpg = load64(kv_sbuf + 24);
    let hgt = load64(kv_sbuf + 32);
    if best != 0 && rpg != 0 && rpg < kv_npages && hgt <= KV_MAXH {
        kv_gen = best;
        sd_read(kv_pgoff(rpg), rp, KV_PAGE);
        if kv_chk_page(rp, rpg, load64(kv_sbuf + 80), hgt) == 0 {
            store64(kv_spg + rs * 8, rpg);
            store64(kv_scs + rs * 8, load64(kv_sbuf + 80));
            kv_height = hgt;
            kv_block = load64(kv_sbuf + 56);
            return 0;
        }
    }
    kv_stand_in(rp, 1, 0, 0);
    kv_height = 1;
    kv_bad = 1;
    return 1;
}

fn kv_open1() -> u64 {
    kv_init();
    kv_pool_reset();
    let i = 0;
    kv_nfl = 0;
    kv_hw = 1;
    sd_zero(kv_used, kv_round(kv_npages, 8));
    kv_nfree = 0;
    kv_npend = 0;
    kv_live = 0;
    kv_batch_len = 0;
    kv_batch_n = 0;
    kv_gen = 0;
    kv_sbcs = 0;
    kv_seq = 0;
    kv_block = 0;
    kv_cur_ok = 0;
    let best = kv_sb_best();
    if best != 0 {
        kv_gen = best;
        let hgt = load64(kv_sbuf + 32);
        if hgt > KV_MAXH { exit(82); }
        kv_height = hgt;
        kv_hw = load64(kv_sbuf + 104);
        let rpg = load64(kv_sbuf + 24);
        let rcs = load64(kv_sbuf + 80);
        if rpg == 0 || rpg >= kv_hw { return 2; }
        if kv_lazy == 0 {
            kv_prescan();
            if kv_scan2(rpg, kv_height, rcs, 0) != 0 || kv_live != load64(kv_sbuf + 40) { return 2; }
        }
        kv_live = load64(kv_sbuf + 40);
        if kv_load_fl() != 0 { return 2; }
        if kv_lazy == 0 {
            // Every page below the high-water mark is in the tree, the
            // free list or the list's own pages.
            i = 1;
            while i < kv_hw fuel KV_FUEL {
                if load8(kv_used + i) == 0 { return 2; }
                i = i + 1;
            }
        }
        let rs = kv_salloc();
        let rp = kv_pg(rs);
        sd_read(kv_pgoff(rpg), rp, KV_PAGE);
        if kv_chk_page(rp, rpg, rcs, kv_height) != 0 { return 2; }
        store64(kv_spg + rs * 8, rpg);
        store64(kv_scs + rs * 8, rcs);
        kv_root = rs;
        kv_sbcs = load64(kv_sbuf + KV_SBC);
        kv_seq = load64(kv_sbuf + 48);
        kv_block = load64(kv_sbuf + 56);
    } else {
        kv_root = kv_snew(1);
        kv_height = 1;
    }
    // The gen marker: a newer gen than the superblock we found means the
    // newest superblock was lost.
    sd_read(KV_LOG_OFF, kv_mbuf, 512);
    let mok = 0;
    if kv_marker_ok() == 1 && kv_canary != 8 {
        let mg = load64(kv_mbuf + 8);
        if mg > kv_gen || (mg == kv_gen && load64(kv_mbuf + 16) != kv_sbcs) { return 3; }
        if mg == kv_gen {
            mok = 1;
        }
    }
    kv_prev = kv_sbcs;
    let off = KV_LOG_DATA;
    let h = kv_cbuf;
    let rewrote = 0;
    while off + 512 <= kv_lend fuel KV_FUEL {
        // Each commit is mirrored in both halves: replay copy A, else B,
        // else a sector-wise merge of the two.
        let ta = kv_try(KV_LOG_OFF + off, off);
        if ta != 1 {
            let tb = kv_try(KV_LOG_OFF + kv_half + off, off);
            if tb == 1 {
                kv_n_mirror = kv_n_mirror + 1;
            } else {
                tb = kv_next_commit(off);
            }
            if tb != 1 {
                if (ta == 2 || tb == 2) && kv_canary != 9 {
                    // The next commit was written whole and then damaged
                    // in every copy: it may have been acknowledged.
                    kv_n_damaged = kv_n_damaged + 1;
                    return 4;
                }
                break;
            }
        }
        let blen = load64(h + 32);
        kv_recs(h + KV_HDR, blen, load64(h + 40), 1);
        if kv_bad != 0 {
            // A page the replay reached failed its checks (lazy open).
            return 2;
        }
        kv_seq = kv_seq + 1;
        kv_block = load64(h + 24);
        kv_prev = load64(h + 48);
        if kv_canary != 2 {
            rewrote = rewrote | kv_remirror(off, blen);
        }
        off = off + (KV_HDR + blen + KV_SP - 1) / KV_SP * 512;
    }
    if rewrote == 1 {
        sd_fsync();
    }
    kv_tail = off;
    if kv_canary != 6 && off + 512 <= kv_lend {
        // The rest of each half in one read (sequential I/O); only sectors
        // that start with the commit magic are examined further.
        let c = 0;
        while c < 2 fuel 3 {
            sd_read(KV_LOG_OFF + c * kv_half + off, kv_lbuf2, kv_lend - off);
            let so = off;
            while so + 512 <= kv_lend fuel KV_FUEL {
                if load64(kv_lbuf2 + so - off) == KV_MAGIC_C
                    && kv_stale_ahead(KV_LOG_OFF + c * kv_half + so, so) == 1 {
                    return 3;
                }
                so = so + 512;
            }
            c = c + 1;
        }
    }
    if off + 512 <= kv_lend {
        kv_zero_sector(KV_LOG_OFF + off);
        kv_zero_sector(KV_LOG_OFF + kv_half + off);
    }
    if mok == 0 && kv_gen != 0 {
        kv_marker_set(kv_gen, kv_sbcs);
        sd_write(KV_LOG_OFF, kv_mbuf, 512);
        sd_fsync();
        kv_n_markers = kv_n_markers + 1;
    }
    return 0;
}

// ---- invariants ---------------------------------------------------------

// Checks the subtree of s (height h): keys sorted and inside [lo, hi) (0 =
// unbounded), uniform height, no empty non-root node, a clean node has
// clean children with pages. Counts keys in kv_vcount. 0 ok.
fn kv_vfy(s: u64, h: u64, lo: u64, hi: u64, isroot: u64) -> u64 {
    store64(kv_spin + s * 8, load64(kv_spin + s * 8) + 1);
    let r = kv_vfy1(s, h, lo, hi, isroot);
    store64(kv_spin + s * 8, load64(kv_spin + s * 8) - 1);
    return r;
}

fn kv_vfy1(s: u64, h: u64, lo: u64, hi: u64, isroot: u64) -> u64 {
    let p = kv_pg(s);
    let n = kv_n(p);
    let clean = load64(kv_sdirty + s * 8) == 0;
    if clean && load64(kv_spg + s * 8) == 0 { return 4; }
    let i = 0;
    if h == 1 {
        if (load64(p) & 255) != 1 || (n == 0 && isroot == 0) { return 3; }
        while i < n fuel KV_PAGE {
            let e = p + kv_dir(p, i);
            if lo != 0 {
                if kv_cmp(e, lo) == 0 { return 1; }
            }
            if hi != 0 {
                if kv_cmp(e, hi) != 0 { return 1; }
            }
            if i > 0 {
                if kv_cmp(p + kv_dir(p, i - 1), e) != 0 { return 1; }
            }
            i = i + 1;
        }
        kv_vcount = kv_vcount + n;
        return 0;
    }
    if (load64(p) & 255) != 2 || n == 0 || n > KV_IMAX || (isroot == 1 && n < 2) { return 3; }
    while i < n fuel 128 {
        let w = kv_child(p, i);
        if (w & KV_RES) != 0 {
            if clean && load64(kv_sdirty + (w ^ KV_RES) * 8) != 0 { return 4; }
            if load64(kv_spar + (w ^ KV_RES) * 8) != s { return 4; }
        }
        let clo = lo;
        if i > 0 {
            clo = kv_ikey(p, i);
            if lo != 0 {
                if kv_cmp(clo, lo) == 0 { return 1; }
            }
            if i > 1 {
                if kv_cmp(kv_ikey(p, i - 1), clo) != 0 { return 1; }
            }
        }
        let chi = hi;
        if i + 1 < n {
            chi = kv_ikey(p, i + 1);
        }
        kv_epoch = kv_epoch + 1;
        let r = kv_vfy(kv_cslot(s, i, h - 1), h - 1, clo, chi, 0);
        if r != 0 { return r; }
        i = i + 1;
    }
    return 0;
}

// The tree's invariants and a full cursor walk of every table. 0 ok; 1
// order, 2 live count, 3 structure, 4 dirty/page bookkeeping, 5 cursor.
fn kv_verify() -> u64 {
    kv_vcount = 0;
    let r = kv_vfy(kv_root, kv_height, 0, 0, 1);
    if r != 0 { return r; }
    if kv_vcount != kv_live { return 2; }
    let dn = 0;
    let si = 0;
    while si < kv_pool_n fuel KV_FUEL {
        if load64(kv_sused + si * 8) != 0 && load64(kv_sdirty + si * 8) != 0 {
            dn = dn + 1;
        }
        si = si + 1;
    }
    if dn != kv_ndirty { return 4; }
    sd_zero(kv_ient, 64);
    let cnt = 0;
    let t = 0;
    while t < 256 fuel 257 {
        let ok = kv_seekk(t, kv_ient, 0);
        let have = 0;
        while ok == 1 fuel KV_FUEL {
            let e = kv_cur_ent();
            if have != 0 {
                if kv_cmp(kv_vprev, e) != 0 { return 5; }
            }
            kv_ekey(kv_vprev, e);
            have = 1;
            cnt = cnt + 1;
            ok = kv_next();
        }
        t = t + 1;
    }
    if cnt != kv_live { return 5; }
    return 0;
}
// ---- bulk build (eng.tl's sort-based import) ---------------------------
//
// kv_bulk_begin, then kv_bulk_put / kv_bulk_adde per record, each table's
// records in strictly ascending key order (tables may interleave: each
// table is its own stream), then kv_bulk_end. Leaves are filled in order
// and written as soon as full; each table keeps one partial internal page
// per height, written when full (KV_IMAX children), so pages go out
// bottom-up in ascending page runs (kv_wout) with their checksums held by
// their parents, and RAM is (1 + KV_MAXH) pages per table. kv_bulk_end
// closes every stream, pads lower tables' tops with one-child internal
// pages to the tallest table's height, puts a root over the tops (a single
// table's top is the root itself), frees the pages of the tree
// kv_bulk_begin found (free once the new superblock is durable), writes the
// superblock in one kv_checkpoint and reloads with kv_open. The new tree
// holds exactly the records added (eng.tl copies the old tree's tables 5 /
// 6 in first). A crash before kv_bulk_end's superblock leaves the old tree:
// new pages come from the free stack and above the high-water mark, never
// from the old tree. The batch must be empty (exit 74); a key not above its
// table's last exits 73.

const KV_BT = 16;
var kv_bk: u64;       // per table: leaf page, then KV_MAXH internal pages
var kv_bk_last: u64;  // per table: last key (KV_KS)
var kv_bk_cnt: u64;   // per table: records
var kv_bk_lv: u64;    // per table: internal levels in use
var kv_bk_top: u64;   // per table: pg, cs, height, then first key (KV_KS)
var kv_bk_pk: u64;    // per level: a promoted first key (KV_KS)
var kv_bk_ent: u64;   // kv_bulk_put's entry
var kv_bk_k: u64;     // scratch key
var kv_bk_root: u64;
var kv_bk_old: u64;
var kv_bk_oldh: u64;
var kv_bk_n: u64;
var kv_bk_canary: u64; // DST: 1 drops each table's last partial leaf

fn kv_bk_pg(t: u64, l: u64) -> u64 {
    return kv_bk + (t * (KV_MAXH + 1) + l) * KV_PAGE;
}

fn kv_ld(a: u64, t: u64) -> u64 {
    return load64(a + t * 8);
}

fn kv_bulk_begin() -> u64 {
    if kv_batch_len != 0 { exit(74); }
    if kv_bk == 0 {
        kv_bk = arena_alloc(KV_BT * (KV_MAXH + 1) * KV_PAGE);
        kv_bk_last = arena_alloc(KV_BT * KV_KS);
        kv_bk_cnt = arena_alloc(KV_BT * 8);
        kv_bk_lv = arena_alloc(KV_BT * 8);
        kv_bk_top = arena_alloc(KV_BT * 128);
        kv_bk_pk = arena_alloc((KV_MAXH + 2) * KV_KS);
        kv_bk_ent = arena_alloc(16 + KV_KMAX + KV_VMAX + 8);
        kv_bk_k = arena_alloc(2 * KV_KS);
        kv_bk_root = arena_alloc(KV_PAGE);
    }
    kv_checkpoint();
    kv_bk_old = load64(kv_spg + kv_root * 8);
    kv_bk_oldh = kv_height;
    let t = 0;
    while t < KV_BT fuel KV_BT {
        store64(kv_bk_cnt + t * 8, 0);
        store64(kv_bk_lv + t * 8, 0);
        sd_zero(kv_bk_pg(t, 0), KV_PAGE);
        kv_leaf_reinit(kv_bk_pg(t, 0));
        t = t + 1;
    }
    kv_bk_n = 0;
    kv_wgen = kv_gen + 1;
    kv_run_n = 0;
    return 0;
}

// Page image p to a fresh page; its page number, its checksum in kv_fcs.
fn kv_bk_write(p: u64) -> u64 {
    sd_copy(kv_wbuf, p, KV_PAGE);
    let pg = kv_palloc();
    kv_wpage(pg);
    return pg;
}

// Child (pg, cs, first key k) into table t's internal level l (height
// l + 1), writing the level's page first when it is full.
fn kv_bk_push(t: u64, l: u64, pg: u64, cs: u64, k: u64) -> u64 {
    if l >= KV_MAXH {
        exit(82);
    }
    let p = kv_bk_pg(t, l);
    if kv_ld(kv_bk_lv, t) < l {
        store64(kv_bk_lv + t * 8, l);
        sd_zero(p, KV_PAGE);
        store64(p, 2);
    }
    let n = kv_n(p);
    if n == KV_IMAX {
        let pk = kv_bk_pk + l * KV_KS;
        sd_copy(pk, kv_ikey(p, 0), KV_KS);
        let wpg = kv_bk_write(p);
        kv_bk_push(t, l + 1, wpg, kv_fcs, pk);
        store64(p, 2);
        n = 0;
    }
    let e = p + KV_PH + n * KV_IE;
    store64(e, pg);
    store64(e + 8, cs);
    sd_copy(e + 16, k, KV_KS);
    kv_set_n(p, n + 1);
    return 0;
}

// Table t's leaf page to disk, its first key up to level 1.
fn kv_bk_leaf_out(t: u64) -> u64 {
    let p = kv_bk_pg(t, 0);
    let k = kv_bk_pk;
    kv_ekey(k, p + kv_dir(p, 0));
    let pg = kv_bk_write(p);
    kv_bk_push(t, 1, pg, kv_fcs, k);
    kv_leaf_reinit(p);
    return 0;
}

// Leaf entry e (table word, klen | vlen << 8, key words, value) appended
// to its table's stream.
fn kv_bulk_adde(e: u64) -> u64 {
    let t = load64(e);
    if t >= KV_BT || kv_klen(e) > KV_KMAX || kv_vlen(e) > KV_VMAX {
        exit(76);
    }
    let k = kv_bk_k;
    kv_ekey(k, e);
    let last = kv_bk_last + t * KV_KS;
    if kv_ld(kv_bk_cnt, t) > 0 {
        if kv_cmp(last, k) != 0 {
            exit(73);
        }
    }
    sd_copy(last, k, KV_KS);
    let p = kv_bk_pg(t, 0);
    if kv_heap(p) < KV_PH + 2 * kv_n(p) + 2 + kv_esize(e) {
        kv_bk_leaf_out(t);
    }
    kv_leaf_app(p, e);
    store64(kv_bk_cnt + t * 8, kv_ld(kv_bk_cnt, t) + 1);
    kv_bk_n = kv_bk_n + 1;
    return 0;
}

// (table, key bytes, value bytes) appended to the table's stream.
fn kv_bulk_put(table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    if klen > KV_KMAX || vlen > KV_VMAX {
        exit(76);
    }
    let e = kv_bk_ent;
    store64(e, table);
    store64(e + 8, klen | (vlen << 8));
    sd_zero(e + 16, KV_KMAX + KV_VMAX + 8);
    kv_mkw(e + 16, key, klen);
    sd_copy(e + 16 + kv_round(klen, 8), val, vlen);
    return kv_bulk_adde(e);
}

// Table t's stream closed: its top (pg, cs, height, first key).
fn kv_bk_close(t: u64) -> u64 {
    let top = kv_bk_top + t * 128;
    let p = kv_bk_pg(t, 0);
    if kv_n(p) > 0 && kv_bk_canary != 1 {
        kv_bk_leaf_out(t);
    }
    let lv = kv_ld(kv_bk_lv, t);
    let l = 1;
    while l < lv fuel KV_MAXH {
        let q = kv_bk_pg(t, l);
        if kv_n(q) > 0 {
            let pk = kv_bk_pk + l * KV_KS;
            sd_copy(pk, kv_ikey(q, 0), KV_KS);
            let wpg = kv_bk_write(q);
            kv_bk_push(t, l + 1, wpg, kv_fcs, pk);
            store64(q, 2);
        }
        l = l + 1;
    }
    // the top level's page; a single child is the top itself
    let q = kv_bk_pg(t, lv);
    if kv_n(q) == 1 {
        store64(top, kv_child(q, 0));
        store64(top + 8, load64(q + KV_PH + 8));
        store64(top + 16, lv);
    } else {
        store64(top, kv_bk_write(q));
        store64(top + 8, kv_fcs);
        store64(top + 16, lv + 1);
    }
    sd_copy(top + 24, kv_ikey(q, 0), KV_KS);
    return 0;
}

// Pages of the on-disk subtree at pg (height h) become free with the next
// superblock.
fn kv_bk_free(pg: u64, h: u64, lvl: u64) -> u64 {
    if pg == 0 || lvl > KV_MAXH {
        exit(82);
    }
    kv_page_gone(pg);
    if h > 1 {
        let b = kv_scanb + lvl * KV_PAGE;
        sd_read(kv_pgoff(pg), b, KV_PAGE);
        let n = kv_n(b);
        let i = 0;
        while i < n fuel 128 {
            kv_bk_free(kv_child(b, i), h - 1, lvl + 1);
            i = i + 1;
        }
    }
    return 0;
}

// Closes every stream, writes the root and the superblock, reloads:
// kv_open's rc (0 ok).
fn kv_bulk_end() -> u64 {
    let hmax = 0;
    let nt = 0;
    let t = 0;
    while t < KV_BT fuel KV_BT {
        if kv_ld(kv_bk_cnt, t) > 0 {
            if kv_bk_canary == 1 && kv_ld(kv_bk_lv, t) == 0 {
                // the canary drops a lone partial leaf: the table is gone
                kv_bk_n = kv_bk_n - kv_ld(kv_bk_cnt, t);
                store64(kv_bk_cnt + t * 8, 0);
            } else {
                kv_bk_close(t);
                let h = load64(kv_bk_top + t * 128 + 16);
                if h > hmax {
                    hmax = h;
                }
                nt = nt + 1;
            }
        }
        t = t + 1;
    }
    let root = kv_bk_root;
    sd_zero(root, KV_PAGE);
    let rh = 1;
    let rcs = 0;
    let rpg = 0;
    if nt == 0 {
        kv_leaf_reinit(root);
        rpg = kv_bk_write(root);
        rcs = kv_fcs;
    } else {
        // pad every top to hmax, then one root over them (or the only top)
        store64(root, 2);
        t = 0;
        while t < KV_BT fuel KV_BT {
            if kv_ld(kv_bk_cnt, t) > 0 {
                let top = kv_bk_top + t * 128;
                while load64(top + 16) < hmax fuel KV_MAXH {
                    sd_zero(kv_wbuf, KV_PAGE);
                    store64(kv_wbuf, 2 | (1 << 8));
                    store64(kv_wbuf + KV_PH, load64(top));
                    store64(kv_wbuf + KV_PH + 8, load64(top + 8));
                    sd_copy(kv_wbuf + KV_PH + 16, top + 24, KV_KS);
                    let pg = kv_palloc();
                    kv_wpage(pg);
                    store64(top, pg);
                    store64(top + 8, kv_fcs);
                    store64(top + 16, load64(top + 16) + 1);
                }
                let n = kv_n(root);
                let e = root + KV_PH + n * KV_IE;
                store64(e, load64(top));
                store64(e + 8, load64(top + 8));
                sd_copy(e + 16, top + 24, KV_KS);
                kv_set_n(root, n + 1);
                rpg = load64(top);
                rcs = load64(top + 8);
            }
            t = t + 1;
        }
        rh = hmax;
        if nt > 1 {
            rpg = kv_bk_write(root);
            rcs = kv_fcs;
            rh = hmax + 1;
        }
    }
    kv_wflush();
    if kv_bk_old != 0 {
        kv_bk_free(kv_bk_old, kv_bk_oldh, 0);
    }
    if load64(kv_sdirty + kv_root * 8) != 0 {
        exit(74);
    }
    store64(kv_spg + kv_root * 8, rpg);
    store64(kv_scs + kv_root * 8, rcs);
    if rh > KV_MAXH {
        exit(82);
    }
    kv_height = rh;
    kv_live = kv_bk_n;
    kv_checkpoint();
    return kv_open();
}

// ---- external sort (eng.tl's sort-based import) -------------------------
//
// KV_XS_N sorters of kv leaf entries (table word, klen | vlen << 8, key
// words, value: kv_bulk_adde's format), each in a caller's RAM region:
// entries grow up from the region's base, 24-byte items (first key word,
// the key word at byte kb or 0, offset) down from its top. A full region
// is sorted (LSD radix, 16-bit digits, on the first word and the top half
// of the second; runs of equal digits by the full key) and spilled as one
// sorted run to the spool, a device area past kv's disk that the caller
// grows (kv_xs_need) and trims. kv_xs_done then reads the entries back in
// key order: from RAM when nothing was spilled, else by merging the runs,
// each through a buffer carved from the region. Equal keys all come back
// (the caller resolves them). Sorting never writes kv's pages.

const KV_XS_N = 4;
const KV_XS_RMAX = 256;
const KV_XS_WB = 1048576;
const KV_XS_EMAX = 1112;
var kv_xs_st: u64;    // per id: 16 words (see kv_xs_g)
var kv_xs_rs: u64;    // per id, run: start offset
var kv_xs_re: u64;    // per id, run: end offset
var kv_xs_mb: u64;    // per id, run: merge buffer
var kv_xs_ml: u64;    // per id, run: bytes in the buffer
var kv_xs_mp: u64;    // per id, run: position in the buffer
var kv_xs_mf: u64;    // per id, run: next offset to read
var kv_xs_hist: u64;
var kv_xs_wb: u64;
var kv_xs_wpos: u64;
var kv_xs_woff: u64;
var kv_xs_ka: u64;
var kv_xs_kb: u64;
var kv_xs_spool: u64; // next free spool offset
var kv_xs_spilled: u64; // bytes spilled, all sorters

// words: 0 base, 1 size, 2 entry bytes, 3 items, 4 kb, 5 runs, 6 mode
// (0 adding, 1 RAM, 2 merge), 7 RAM cursor, 8 merge buffer bytes,
// 9 run to advance + 1, 10 entries added
fn kv_xs_g(id: u64, k: u64) -> u64 {
    return load64(kv_xs_st + (id * 16 + k) * 8);
}

fn kv_xs_s(id: u64, k: u64, v: u64) -> u64 {
    store64(kv_xs_st + (id * 16 + k) * 8, v);
    return 0;
}

fn kv_xs_ra(a: u64, id: u64, r: u64) -> u64 {
    return a + (id * KV_XS_RMAX + r) * 8;
}

// The spool starts at device offset off (512-aligned).
fn kv_xs_init(off: u64) -> u64 {
    if kv_xs_st == 0 {
        kv_xs_st = arena_alloc(KV_XS_N * 16 * 8);
        kv_xs_rs = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_re = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_mb = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_ml = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_mp = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_mf = arena_alloc(KV_XS_N * KV_XS_RMAX * 8);
        kv_xs_hist = arena_alloc(65536 * 8);
        kv_xs_wb = arena_alloc(KV_XS_WB);
        kv_xs_ka = arena_alloc(KV_KS);
        kv_xs_kb = arena_alloc(KV_KS);
    }
    if off % 512 != 0 {
        exit(86);
    }
    kv_xs_spool = off;
    kv_xs_spilled = 0;
    return 0;
}

// Sorter id over the region [base, base + size), secondary key word at
// key byte kb (a multiple of 8).
fn kv_xs_open(id: u64, base: u64, size: u64, kb: u64) -> u64 {
    if id >= KV_XS_N || size < 4 * KV_XS_EMAX + 1024 || kb % 8 != 0 || base % 8 != 0 {
        exit(86);
    }
    let k = 0;
    while k < 16 fuel 16 {
        kv_xs_s(id, k, 0);
        k = k + 1;
    }
    kv_xs_s(id, 0, base);
    kv_xs_s(id, 1, size / 8 * 8);
    kv_xs_s(id, 4, kb);
    return 0;
}

// 1 when an entry of esz bytes fits without a spill.
fn kv_xs_room(id: u64, esz: u64) -> u64 {
    let need = kv_xs_g(id, 2) + esz + 48 * (kv_xs_g(id, 3) + 1) + 64;
    if need <= kv_xs_g(id, 1) {
        return 1;
    }
    return 0;
}

fn kv_xs_item(id: u64, i: u64) -> u64 {
    return kv_xs_g(id, 0) + kv_xs_g(id, 1) - 24 * kv_xs_g(id, 3) + 24 * i;
}

// Appends entry e (call kv_xs_room first: exits 86 when full).
fn kv_xs_add(id: u64, e: u64) -> u64 {
    if kv_xs_g(id, 6) != 0 {
        exit(86);
    }
    let esz = kv_esize(e);
    if kv_xs_room(id, esz) == 0 {
        exit(86);
    }
    let base = kv_xs_g(id, 0);
    let used = kv_xs_g(id, 2);
    sd_copy(base + used, e, esz);
    let kl = kv_klen(e);
    let w1 = 0;
    if kl > 0 {
        w1 = load64(e + 16);
    }
    let kb = kv_xs_g(id, 4);
    let w2 = 0;
    if kb < kl {
        w2 = load64(e + 16 + kb);
    }
    let n = kv_xs_g(id, 3);
    let it = base + kv_xs_g(id, 1) - 24 * (n + 1);
    store64(it, w1);
    store64(it + 8, w2);
    store64(it + 16, used);
    kv_xs_s(id, 2, used + esz);
    kv_xs_s(id, 3, n + 1);
    kv_xs_s(id, 10, kv_xs_g(id, 10) + 1);
    return 0;
}

// Entries a and b: 0 a < b, 1 equal keys, 2 a > b.
fn kv_xs_ecmp(a: u64, b: u64) -> u64 {
    kv_ekey(kv_xs_ka, a);
    kv_ekey(kv_xs_kb, b);
    return kv_cmp(kv_xs_ka, kv_xs_kb);
}

// Sorts sorter id's items in place by key.
fn kv_xs_sort(id: u64) -> u64 {
    let n = kv_xs_g(id, 3);
    if n < 2 {
        return 0;
    }
    let base = kv_xs_g(id, 0);
    let a = kv_xs_item(id, 0);
    let t = base + kv_round(kv_xs_g(id, 2), 8);
    let src = a;
    let dst = t;
    let pass = 0;
    while pass < 6 fuel 6 {
        // w2 bits 32..63, then w1 bits 0..63
        let wo = 8;
        let sh = 32 + 16 * pass;
        if pass >= 2 {
            wo = 0;
            sh = 16 * (pass - 2);
        }
        sd_zero(kv_xs_hist, 65536 * 8);
        let i = 0;
        while i < n fuel KV_FUEL {
            let d = (load64(src + 24 * i + wo) >> sh) & 65535;
            store64(kv_xs_hist + d * 8, load64(kv_xs_hist + d * 8) + 1);
            i = i + 1;
        }
        let d0 = (load64(src + wo) >> sh) & 65535;
        if load64(kv_xs_hist + d0 * 8) != n {
            let sum = 0;
            let d = 0;
            while d < 65536 fuel 65536 {
                let c = load64(kv_xs_hist + d * 8);
                store64(kv_xs_hist + d * 8, sum);
                sum = sum + c;
                d = d + 1;
            }
            i = 0;
            while i < n fuel KV_FUEL {
                let s = src + 24 * i;
                let dd = (load64(s + wo) >> sh) & 65535;
                let j = load64(kv_xs_hist + dd * 8);
                store64(kv_xs_hist + dd * 8, j + 1);
                let q = dst + 24 * j;
                store64(q, load64(s));
                store64(q + 8, load64(s + 8));
                store64(q + 16, load64(s + 16));
                i = i + 1;
            }
            let tmp = src;
            src = dst;
            dst = tmp;
        }
        pass = pass + 1;
    }
    if src != a {
        sd_copy(a, src, 24 * n);
    }
    // runs of equal (w1, top of w2): insertion sort by the full key
    let i = 0;
    while i < n fuel KV_FUEL {
        let j = i + 1;
        while j < n fuel KV_FUEL {
            let p = a + 24 * i;
            let q = a + 24 * j;
            if load64(p) != load64(q) || (load64(p + 8) >> 32) != (load64(q + 8) >> 32) {
                break;
            }
            j = j + 1;
        }
        if j - i > 1 {
            let x = i + 1;
            while x < j fuel KV_FUEL {
                let y = x;
                while y > i fuel KV_FUEL {
                    let p = a + 24 * (y - 1);
                    let q = a + 24 * y;
                    if kv_xs_ecmp(base + load64(q + 16), base + load64(p + 16)) != 0 {
                        break;
                    }
                    let w0 = load64(p);
                    let w1 = load64(p + 8);
                    let w2 = load64(p + 16);
                    store64(p, load64(q));
                    store64(p + 8, load64(q + 8));
                    store64(p + 16, load64(q + 16));
                    store64(q, w0);
                    store64(q + 8, w1);
                    store64(q + 16, w2);
                    y = y - 1;
                }
                x = x + 1;
            }
        }
        i = j;
    }
    return 0;
}

// Device bytes the spool needs before sorter id spills.
fn kv_xs_need(id: u64) -> u64 {
    return kv_xs_spool + kv_round(kv_xs_g(id, 2), 512);
}

fn kv_xs_wput(src: u64, n: u64) -> u64 {
    let o = 0;
    while o < n fuel KV_FUEL {
        let c = n - o;
        if c > KV_XS_WB - kv_xs_wpos {
            c = KV_XS_WB - kv_xs_wpos;
        }
        sd_copy(kv_xs_wb + kv_xs_wpos, src + o, c);
        kv_xs_wpos = kv_xs_wpos + c;
        o = o + c;
        if kv_xs_wpos == KV_XS_WB {
            sd_write(kv_xs_woff, kv_xs_wb, KV_XS_WB);
            kv_xs_woff = kv_xs_woff + KV_XS_WB;
            kv_xs_wpos = 0;
        }
    }
    return 0;
}

// Sorts sorter id's entries and writes them to the spool as one run.
fn kv_xs_spill(id: u64) -> u64 {
    let n = kv_xs_g(id, 3);
    if n == 0 {
        return 0;
    }
    let r = kv_xs_g(id, 5);
    if r >= KV_XS_RMAX {
        exit(86);
    }
    kv_xs_sort(id);
    let base = kv_xs_g(id, 0);
    let a = kv_xs_item(id, 0);
    let start = kv_xs_spool;
    kv_xs_woff = start;
    kv_xs_wpos = 0;
    let bytes = 0;
    let i = 0;
    while i < n fuel KV_FUEL {
        let e = base + load64(a + 24 * i + 16);
        let sz = kv_esize(e);
        kv_xs_wput(e, sz);
        bytes = bytes + sz;
        i = i + 1;
    }
    if kv_xs_wpos > 0 {
        let pad = kv_round(kv_xs_wpos, 512);
        sd_zero(kv_xs_wb + kv_xs_wpos, pad - kv_xs_wpos);
        sd_write(kv_xs_woff, kv_xs_wb, pad);
    }
    store64(kv_xs_ra(kv_xs_rs, id, r), start);
    store64(kv_xs_ra(kv_xs_re, id, r), start + bytes);
    kv_xs_spool = kv_round(start + bytes, 512);
    kv_xs_spilled = kv_xs_spilled + bytes;
    kv_xs_s(id, 5, r + 1);
    kv_xs_s(id, 2, 0);
    kv_xs_s(id, 3, 0);
    return 0;
}

// No more entries: start reading sorter id back in key order. When it
// spilled, the caller spilled its last entries too (exits 86 otherwise).
fn kv_xs_done(id: u64) -> u64 {
    let nr = kv_xs_g(id, 5);
    if nr == 0 {
        kv_xs_sort(id);
        kv_xs_s(id, 6, 1);
        kv_xs_s(id, 7, 0);
        return 0;
    }
    if kv_xs_g(id, 3) != 0 {
        exit(86);
    }
    let bsz = kv_xs_g(id, 1) / nr / 512 * 512;
    if bsz < 2 * KV_XS_EMAX + 512 {
        exit(87);
    }
    let r = 0;
    while r < nr fuel KV_XS_RMAX {
        store64(kv_xs_ra(kv_xs_mb, id, r), kv_xs_g(id, 0) + r * bsz);
        store64(kv_xs_ra(kv_xs_ml, id, r), 0);
        store64(kv_xs_ra(kv_xs_mp, id, r), 0);
        store64(kv_xs_ra(kv_xs_mf, id, r), load64(kv_xs_ra(kv_xs_rs, id, r)));
        r = r + 1;
    }
    kv_xs_s(id, 8, bsz);
    kv_xs_s(id, 9, 0);
    kv_xs_s(id, 6, 2);
    return 0;
}

// 1 when run r of sorter id has a whole entry at its position (reading
// more of the run as needed), 0 when the run is done.
fn kv_xs_fill(id: u64, r: u64) -> u64 {
    let b = load64(kv_xs_ra(kv_xs_mb, id, r));
    let l = load64(kv_xs_ra(kv_xs_ml, id, r));
    let p = load64(kv_xs_ra(kv_xs_mp, id, r));
    if l - p >= 16 {
        if l - p >= kv_esize(b + p) {
            return 1;
        }
    }
    let f = load64(kv_xs_ra(kv_xs_mf, id, r));
    let end = load64(kv_xs_ra(kv_xs_re, id, r));
    if f >= end {
        if p != l {
            exit(88);
        }
        return 0;
    }
    let rem = l - p;
    if rem > 0 {
        sd_copy(b, b + p, rem);
    }
    let c = kv_xs_g(id, 8) - rem;
    if c > end - f {
        c = end - f;
    }
    sd_read(f, b + rem, c);
    store64(kv_xs_ra(kv_xs_mf, id, r), f + c);
    store64(kv_xs_ra(kv_xs_ml, id, r), rem + c);
    store64(kv_xs_ra(kv_xs_mp, id, r), 0);
    if rem + c < 16 || rem + c < kv_esize(b) {
        exit(88);
    }
    return 1;
}

// The next entry in key order (valid until the next call), or 0.
fn kv_xs_next(id: u64) -> u64 {
    let mode = kv_xs_g(id, 6);
    if mode == 1 {
        let i = kv_xs_g(id, 7);
        if i >= kv_xs_g(id, 3) {
            return 0;
        }
        kv_xs_s(id, 7, i + 1);
        return kv_xs_g(id, 0) + load64(kv_xs_item(id, i) + 16);
    }
    if mode != 2 {
        exit(86);
    }
    let adv = kv_xs_g(id, 9);
    if adv != 0 {
        let r = adv - 1;
        let p = load64(kv_xs_ra(kv_xs_mp, id, r));
        let b = load64(kv_xs_ra(kv_xs_mb, id, r));
        store64(kv_xs_ra(kv_xs_mp, id, r), p + kv_esize(b + p));
        kv_xs_s(id, 9, 0);
    }
    let best = 0;
    let be = 0;
    let nr = kv_xs_g(id, 5);
    let r = 0;
    while r < nr fuel KV_XS_RMAX {
        if kv_xs_fill(id, r) == 1 {
            let e = load64(kv_xs_ra(kv_xs_mb, id, r)) + load64(kv_xs_ra(kv_xs_mp, id, r));
            if be == 0 {
                be = e;
                best = r;
            } else {
                let x = load64(e + 16);
                let y = load64(be + 16);
                if x < y || (x == y && kv_xs_ecmp(e, be) == 0) {
                    be = e;
                    best = r;
                }
            }
        }
        r = r + 1;
    }
    if be == 0 {
        return 0;
    }
    kv_xs_s(id, 9, best + 1);
    return be;
}

// Room for cnt entries of bytes in all without a spill.
fn kv_xs_roomn(id: u64, bytes: u64, cnt: u64) -> u64 {
    let need = kv_xs_g(id, 2) + bytes + 48 * (kv_xs_g(id, 3) + cnt) + 64;
    if need <= kv_xs_g(id, 1) {
        return 1;
    }
    return 0;
}

// Every entry of the current tree's table t into the bulk build (its
// stream must not have started).
fn kv_bulk_copy(t: u64) -> u64 {
    sd_zero(kv_bk_k, KV_KS);
    let ok = kv_seekk(t, kv_bk_k, 0);
    while ok == 1 fuel KV_FUEL {
        kv_bulk_adde(kv_cur_ent());
        ok = kv_next();
    }
    return 0;
}

@legacy;
