// eng.tl: the state engine API v0 (prefix eng_): a small, stable seam the
// datadir backend and later the node call, over kv.tl + trie_db.tl with
// state_kv.tl's tables and encodings. v0 keeps no state in RAM (no state.tl
// slabs): reads go to kv, roots come from td_trie_root over sorted overlays
// of the staged changes (as st_persist_root does). docs/STORAGE.md's disk
// engine replaces the internals behind the same API later.
//
// Build after crypto/keccak.tl, crypto/keccak_f.tl, rlp.tl, store/mpt.tl,
// store/mpt_mem.tl, store/kv_rng.tl, a disk (store/simdisk.tl or
// store/filedisk.tl), store/kv.tl, store/tdb_kv.tl, store/trie_db.tl, and
// the matching device glue (store/eng_sim.tl or store/eng_file.tl).
//
// Pointers are arena addresses; byte strings are big-endian 32-byte words
// unless noted. Return 0 = ok unless noted. Error codes:
//   2 corrupt (kv recovery found a bad tree, or a bad header checksum)
//   3 kv recovery proves an acknowledged commit was lost
//   4 the newest commit was written whole and then damaged
//   5 an import (eng_bulk_begin) never finished on this datadir
//   6 busy: the datadir is locked by another process, or already open
//   7 bad path or not an engine datadir (header magic), or device too small
//   8 storage slots for an account that does not exist after the batch
//   9 a staging cap is full (ENG_ACAP accounts, ENG_SCAP slots, ENG_CCAP
//     codes / ENG_CBUF code bytes per batch): commit first
//  10 the batch does not fit kv's batch cap (log half): raise eng_config's
//     log size, or commit smaller batches
//  11 kv geometry differs from this process's first open (kv_config is
//     once per process)
//  12 not open / wrong mode (bulk calls outside eng_bulk_begin, or the
//     staged path during a bulk import)
//
// Datadir layout: one fixed-size file (or simdisk device). kv owns bytes
// 0..1024 (superblocks) and 4096.. (log, pages). The engine header is the
// sector at 1024: magic, version, disk bytes, log bytes, flags (bit 0:
// import in progress), checksum. Tables (kv composite keys, as
// state_kv.tl):
//   1 HashedAccounts  keccak(addr) -> nonce BE8 | balance | storage root |
//                     code hash (104 B) [| config commitment (136 B)]
//   2 HashedStorages  keccak(addr) | keccak(slot) (64) -> value 32 (non-zero)
//   3 AccountsTrie, 4 StoragesTrie: trie_db.tl's branch nodes
//   5 Code            code hash -> len LE8 | code[0..120)
//   6 CodeChunks      keccak(code hash || be64(i)), i >= 1 -> 1024 B chunks
//   7 Preimages       keccak(x) -> x (address 20 B, slot 32 B)
//   9 Meta            key 0^32: block LE8 | root 32 (state_kv.tl's); key
//                     0^31 01: len LE8 | opaque meta bytes (<= 256)
//  10, 11             import scratch (eng_bulk_*): 10 keccak(addr) |
//                     keccak(slot) -> value | slot; 11 keccak(addr) -> addr
//                     20 | nonce LE8 | balance | code hash | commitment.
//                     Empty once eng_bulk_finish returns 0.
//
// Limits (v0): a staged batch holds up to ENG_ACAP (65,536) accounts,
// ENG_SCAP (131,072) slot writes, ENG_CCAP (4,096) codes in ENG_CBUF
// (16 MiB) (else 9); its kv records must fit kv_batch_cap, about half the
// log (else 10, checked before anything is staged); one trie's root may
// touch up to trie_db.tl's TD_ICAP (262,144) items (exit 94 past it). The
// datadir file is sized once, at creation: eng_config's disk size, or for
// an import ENG_BPE (1,024) bytes per expected entry + the log + 8 MiB,
// sparse; it does not grow. Meta is at most 256 bytes. Imports run 65,536
// slots per storage chunk and 4,096 accounts per account-trie chunk (less
// with a small log), one kv commit each.
//
// API (signatures; see each function):
//   eng_config(disk_mib, log_mib)   before eng_open / eng_bulk_begin
//   eng_config_ram(mib)             kv pool for eng_bulk_begin (default 1024)
//   eng_forget() -> 0               drop the handle with no I/O (tests'
//                                   simulated power loss)
//   eng_open(path, ram_budget_mib) -> rc      path: NUL-terminated; kv
//     geometry (disk, log, pool) is fixed by the first open of a process
//     (kv_config is once per process): later opens must match (else 11)
//   eng_close() -> 0                checkpoint (outside an import) + close
//   eng_root(out32), eng_block() -> n, eng_meta(dst) -> len,
//   eng_set_meta(ptr, len) -> rc    staged, lands with the next commit
//   eng_account(addr20, dst) -> 1 found / 0 absent; dst (136 B): +0 nonce
//     (u64, native), +8 balance 32, +40 code hash 32, +72 storage root 32,
//     +104 config commitment 32 (zero when none)
//   eng_slot(addr20, slot32, out32) -> 1 / 0 (absent: out zero)
//   eng_code(hash32, dst, cap) -> len + 1, or 0 when absent (an empty code
//     returns 1); when len > cap nothing is copied and len + 1 is still
//     returned, so the caller can retry with a larger buffer
//   eng_accounts_iter(); eng_next_account(addr_out20, acct_out) -> 1 / 0:
//     every account in hashed-address order, the address from Preimages,
//     acct_out in eng_account's layout
//   eng_slots_iter(addr20); eng_next(key_out32, val_out32) -> 1 / 0: raw
//     slot keys (Preimages) and values in hashed-slot order
//   eng_put_account(addr20, nonce, bal32, codehash32, cc32_or_0) -> rc
//   eng_put_slot(addr20, slot32, val32) -> rc   (zero value: delete)
//   eng_put_code(hash32, ptr, len) -> rc        (hash not verified)
//   eng_del_account(addr20) -> rc   the account and all its storage
//   eng_root_pending(out32) -> rc   committed + staged; cached until a put
//   eng_commit(block) -> rc         one kv_commit: atomic, durable on return
//   eng_abort() -> 0
//   eng_bulk_begin(path, expected_entries) -> rc   fresh datadir, marker
//   eng_bulk_account(addr20, nonce, bal32, codehash32, cc32_or_0) -> rc
//   eng_bulk_slot(addr20, slot32, val32) -> rc     (zero values skipped;
//     a repeated (addr, slot) or account keeps the LAST value: reth keeps
//     the numerically larger; generated dumps never repeat keys; the v1
//     sort-based loader will keep the max)
//   eng_bulk_code(hash32, ptr, len) -> rc
//   eng_bulk_progress() -> entries so far
//   eng_bulk_finish(meta_ptr, meta_len, root_out32) -> rc
//
// Reads (eng_account, eng_slot, eng_code, eng_slots_iter, eng_root,
// eng_block, eng_meta) see the last commit, never staged changes.
//
// Staged batch: per touched account an entry (its committed record loaded
// on first touch) with its slots in a list in write order; a delete
// (eng_del_account) clears the list and marks the account wiped. The root
// (eng_compute): per account with slots or wiped, td_trie_root over table 2
// / 4 and the sorted slot overlay (wiped: stored storage ignored); then the
// account trie over all touched accounts' leaves. Commit stages, in order:
// td_wipe of every wiped account (its slots and storage-trie nodes, in
// O(its slots + nodes)), account puts/deletes + address preimages, slot
// puts/deletes + slot preimages, td_stage (node deletes, then puts), new
// code, Meta; then one kv_commit(block). kv applies a batch in order, so a
// wipe's deletes come before the re-created account's puts.
//
// Import: phase 1 (eng_bulk_*) writes entries as they come into the
// scratch tables 10 / 11 (code straight to 5 / 6), committing whenever the
// batch is near kv's cap. eng_bulk_finish walks table 11 in hashed-address
// order; per account it moves its table-10 slots in hashed-slot chunks
// (eng_bulk_chunk) into table 2 / 7 and builds the storage trie
// incrementally (td_trie_root over the stored nodes plus the chunk, one
// kv_commit per chunk); accounts go to table 1 / 7 and the account trie in
// chunks of eng_bulk_ach. The last commit carries Meta; then the header's
// import flag is cleared. A crash before that last commit leaves the flag
// and no Meta: eng_open returns 5. RAM: one chunk, not the entries.

const ENG_ACAP = 65536;
const ENG_SCAP = 131072;
const ENG_HCAP = 262144;
const ENG_CCAP = 4096;
const ENG_CBUF = 16777216;
const ENG_AE = 464;
const ENG_SE = 176;
const ENG_CE = 48;
const ENG_MMAX = 256;
const ENG_HDR = 1024;
const ENG_MAGIC = 0x54454D504F454E47;
const ENG_VER = 1;
const ENG_BPE = 1024;
const ENG_FUEL = 1099511627776;
const ENG_REC = 1096;
const ENG_MIB = 1048576;

// account entry
const A_HK = 0;
const A_VLEN = 32;
const A_VADDR = 40;
const A_ADDR = 48;
const A_EXISTS = 72;
const A_WIPED = 80;
const A_NONCE = 88;
const A_BAL = 96;
const A_CH = 128;
const A_CC = 160;
const A_SROOT = 192;
const A_HEAD = 224;
const A_TAIL = 232;
const A_CNT = 240;
const A_ENC = 256;
const A_HTI = 448;
const A_WAS = 456;
// slot entry
const S_HS = 0;
const S_VLEN = 32;
const S_VADDR = 40;
const S_NEXT = 48;
const S_VAL = 64;
const S_RAW = 96;
const S_ENC = 128;

var eng_ready: u64;
var eng_isopen: u64;
var eng_bulk: u64;
var eng_canary: u64;     // 1: skip td_wipe on delete; 2: storage root of a deleted-then-recreated account over the stale storage
var eng_cfg_disk: u64;
var eng_cfg_log: u64;
var eng_accts: u64;
@capacity(ENG_ACAP, drop) var eng_na: u64;
var eng_slots: u64;
@capacity(ENG_SCAP, drop) var eng_ns: u64;
var eng_ht: u64;
var eng_ov: u64;
var eng_sov: u64;
var eng_codes: u64;
@capacity(ENG_CCAP, drop) var eng_nc: u64;
var eng_cbuf: u64;
var eng_cused: u64;
var eng_mbuf: u64;
var eng_mlen: u64;
var eng_mpend: u64;
var eng_clean: u64;
var eng_proot: u64;
var eng_eroot: u64;
var eng_zero: u64;
var eng_mkey: u64;
var eng_buf: u64;
var eng_hdr: u64;
var eng_hk: u64;
var eng_key: u64;
var eng_it_key: u64;
var eng_it_on: u64;
var eng_it_first: u64;
var eng_bulk_n: u64;
var eng_bulk_since: u64;
var eng_bulk_chunk: u64;  // slots per storage chunk in eng_bulk_finish (0: from the log size)
var eng_bulk_ach: u64;    // accounts per account-trie chunk (0: from the log size)
var eng_bulk_p1: u64;     // phase-1 entries per commit (0: only the batch cap)
var eng_n_commits: u64;
var eng_n_wiped: u64;
var eng_n_kvc: u64;
var eng_hdisk: u64;
var eng_hlog: u64;
var eng_hflags: u64;
var eng_cfg_ram: u64;

fn eng_init() -> u64 {
    if eng_ready == 1 {
        return 0;
    }
    td_init();
    eng_accts = arena_alloc(ENG_AE * ENG_ACAP);
    eng_slots = arena_alloc(ENG_SE * ENG_SCAP);
    eng_ht = arena_alloc(8 * ENG_HCAP);
    eng_ov = arena_alloc(8 * ENG_ACAP);
    eng_sov = arena_alloc(8 * ENG_SCAP);
    eng_codes = arena_alloc(ENG_CE * ENG_CCAP);
    eng_cbuf = arena_alloc(ENG_CBUF);
    eng_mbuf = arena_alloc(ENG_MMAX + 8);
    eng_proot = arena_alloc(32);
    eng_eroot = arena_alloc(32);
    eng_zero = arena_alloc(64);
    eng_mkey = arena_alloc(32);
    eng_buf = arena_alloc(4096);
    eng_hdr = arena_alloc(512);
    eng_hk = arena_alloc(64);
    eng_key = arena_alloc(128);
    eng_it_key = arena_alloc(64);
    store8(eng_mkey + 31, 1);
    store8(eng_buf, 0x80);
    st_keccak256(eng_buf, 1, eng_eroot);
    if eng_cfg_disk == 0 {
        eng_cfg_disk = 4096 * ENG_MIB;
    }
    if eng_cfg_log == 0 {
        eng_cfg_log = 256 * ENG_MIB;
    }
    eng_ready = 1;
    return 0;
}

// Datadir size and kv log size for a new datadir (MiB; 0 keeps the
// default: 4096 MiB sparse file, 256 MiB log = a 126 MiB batch cap).
fn eng_config(disk_mib: u64, log_mib: u64) -> u64 {
    if disk_mib != 0 {
        eng_cfg_disk = disk_mib * ENG_MIB;
    }
    if log_mib != 0 {
        eng_cfg_log = log_mib * ENG_MIB;
    }
    return 0;
}

// --- small helpers ------------------------------------------------------------

fn eng_cp(d: u64, s: u64, n: u64) -> u64 {
    rlp_copy(d, s, n);
    return 0;
}

fn eng_z(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ENG_FUEL {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

fn eng_is0(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ENG_FUEL {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn eng_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ENG_FUEL {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn eng_r8(n: u64) -> u64 {
    return ((n + 7) / 8) * 8;
}

fn eng_wbe8(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn eng_rbe8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// Room for b more batch bytes (each kv_stage needs ENG_REC of slack).
fn eng_fits(b: u64) -> u64 {
    if kv_batch_len + b + 2 * ENG_REC > kv_batch_cap {
        return 0;
    }
    return 1;
}

// --- header -------------------------------------------------------------------

fn eng_hsum(h: u64) -> u64 {
    let s = 0x6A09E667F3BCC909;
    let i = 0;
    while i < 40 fuel 8 {
        s = kv_mix(s ^ load64(h + i));
        i = i + 8;
    }
    return s;
}

fn eng_hwrite(disk: u64, log: u64, flags: u64) -> u64 {
    let h = eng_hdr;
    eng_z(h, 512);
    store64(h, ENG_MAGIC);
    store64(h + 8, ENG_VER);
    store64(h + 16, disk);
    store64(h + 24, log);
    store64(h + 32, flags);
    store64(h + 40, eng_hsum(h));
    sd_write(ENG_HDR, h, 512);
    sd_fsync();
    eng_hdisk = disk;
    eng_hlog = log;
    eng_hflags = flags;
    return 0;
}

// 0 valid, 1 blank (all zero), 2 bad checksum, 7 not an engine header.
fn eng_hread() -> u64 {
    let h = eng_hdr;
    sd_read(ENG_HDR, h, 512);
    if eng_is0(h, 512) == 1 {
        return 1;
    }
    if load64(h) != ENG_MAGIC || load64(h + 8) != ENG_VER {
        return 7;
    }
    if load64(h + 40) != eng_hsum(h) {
        return 2;
    }
    eng_hdisk = load64(h + 16);
    eng_hlog = load64(h + 24);
    eng_hflags = load64(h + 32);
    return 0;
}

// kv geometry for this process (kv_config runs once per process).
fn eng_kv_geom(disk: u64, log: u64, ram_mib: u64) -> u64 {
    if kv_pool == 0 {
        let pool = ram_mib * 128;
        if pool < 256 {
            pool = 256;
        }
        kv_config(disk, log, pool);
        kv_tune(0, 1);
        return 0;
    }
    if kv_disk != disk || kv_log_size != log {
        return 11;
    }
    return 0;
}

fn eng_kv_open() -> u64 {
    td_begin();
    let rc = kv_open();
    if rc == 0 {
        return 0;
    }
    if rc == 3 || rc == 4 {
        return rc;
    }
    return 2;
}

// --- staging --------------------------------------------------------------------

fn eng_reset() -> u64 {
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        store64(eng_ht + 8 * load64(eng_accts + ENG_AE * i + A_HTI), 0);
        i = i + 1;
    }
    eng_na = 0;
    eng_ns = 0;
    eng_nc = 0;
    eng_cused = 0;
    eng_mpend = 0;
    eng_clean = 0;
    td_begin();
    return 0;
}

// Load account entry a's committed record (table 1), or mark it absent.
fn eng_load_acct(a: u64) -> u64 {
    let b = eng_buf;
    let r = kv_getk(1, a + A_HK, 32, b);
    eng_z(a + A_NONCE, A_HEAD - A_NONCE);
    store64(a + A_HEAD, 0);
    store64(a + A_TAIL, 0);
    store64(a + A_CNT, 0);
    store64(a + A_WIPED, 0);
    if r == 0 {
        store64(a + A_EXISTS, 0);
        store64(a + A_WAS, 0);
        eng_cp(a + A_SROOT, eng_eroot, 32);
        return 0;
    }
    store64(a + A_EXISTS, 1);
    store64(a + A_WAS, 1);
    store64(a + A_NONCE, eng_rbe8(b));
    eng_cp(a + A_BAL, b + 8, 32);
    eng_cp(a + A_SROOT, b + 40, 32);
    eng_cp(a + A_CH, b + 72, 32);
    if r == 137 {
        eng_cp(a + A_CC, b + 104, 32);
    }
    return 0;
}

// The staged entry of addr (created on first touch); 0 when full.
fn eng_touch(addr: u64) -> u64 {
    st_keccak256(addr, 20, eng_hk);
    let j = load64(eng_hk) & (ENG_HCAP - 1);
    while load64(eng_ht + 8 * j) != 0 fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * (load64(eng_ht + 8 * j) - 1);
        if eng_eq(a + A_HK, eng_hk, 32) == 1 {
            return a;
        }
        j = (j + 1) & (ENG_HCAP - 1);
    }
    if eng_na == ENG_ACAP {
        return 0;
    }
    let a = eng_accts + ENG_AE * eng_na;
    eng_na = eng_na + 1;
    store64(eng_ht + 8 * j, eng_na);
    store64(a + A_HTI, j);
    eng_cp(a + A_HK, eng_hk, 32);
    eng_cp(a + A_ADDR, addr, 20);
    eng_load_acct(a);
    return a;
}

fn eng_staged_ok() -> u64 {
    if eng_isopen == 0 || eng_bulk == 1 {
        return 12;
    }
    return 0;
}

fn eng_put_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let a = eng_touch(addr);
    if a == 0 {
        return 9;
    }
    store64(a + A_EXISTS, 1);
    store64(a + A_NONCE, nonce);
    eng_cp(a + A_BAL, bal, 32);
    eng_cp(a + A_CH, ch, 32);
    if cc == 0 {
        eng_z(a + A_CC, 32);
    } else {
        eng_cp(a + A_CC, cc, 32);
    }
    eng_clean = 0;
    return 0;
}

fn eng_put_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let a = eng_touch(addr);
    if a == 0 {
        return 9;
    }
    if eng_ns >= ENG_SCAP {
        return 9;
    }
    let s = eng_slots + ENG_SE * eng_ns;
    eng_ns = eng_ns + 1;
    st_keccak256(slot, 32, s + S_HS);
    eng_cp(s + S_RAW, slot, 32);
    eng_cp(s + S_VAL, val, 32);
    store64(s + S_VADDR, s + S_ENC);
    if eng_is0(val, 32) == 1 {
        store64(s + S_VLEN, 0);
    } else {
        store64(s + S_VLEN, rlp_put_uint_be_s(s + S_ENC, 40, 0, val, 32));
    }
    store64(s + S_NEXT, 0);
    if load64(a + A_TAIL) == 0 {
        store64(a + A_HEAD, eng_ns);
    } else {
        store64(eng_slots + ENG_SE * (load64(a + A_TAIL) - 1) + S_NEXT, eng_ns);
    }
    store64(a + A_TAIL, eng_ns);
    store64(a + A_CNT, load64(a + A_CNT) + 1);
    eng_clean = 0;
    return 0;
}

fn eng_del_account(addr: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let a = eng_touch(addr);
    if a == 0 {
        return 9;
    }
    eng_z(a + A_NONCE, A_HEAD - A_NONCE);
    eng_cp(a + A_SROOT, eng_eroot, 32);
    store64(a + A_EXISTS, 0);
    store64(a + A_WIPED, 1);
    store64(a + A_HEAD, 0);
    store64(a + A_TAIL, 0);
    store64(a + A_CNT, 0);
    eng_clean = 0;
    return 0;
}

fn eng_put_code(hash: u64, p: u64, len: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if eng_nc == ENG_CCAP || eng_cused + len > ENG_CBUF {
        return 9;
    }
    let c = eng_codes + ENG_CE * eng_nc;
    eng_nc = eng_nc + 1;
    eng_cp(c, hash, 32);
    store64(c + 32, eng_cbuf + eng_cused);
    store64(c + 40, len);
    eng_cp(eng_cbuf + eng_cused, p, len);
    eng_cused = eng_cused + len;
    return 0;
}

fn eng_set_meta(p: u64, len: u64) -> u64 {
    if eng_isopen == 0 {
        return 12;
    }
    if len > ENG_MMAX {
        return 9;
    }
    store64(eng_mbuf, len);
    eng_cp(eng_mbuf + 8, p, len);
    eng_mlen = len;
    eng_mpend = 1;
    return 0;
}

fn eng_abort() -> u64 {
    if eng_isopen == 1 && eng_bulk == 0 {
        eng_reset();
    }
    return 0;
}

// --- root -----------------------------------------------------------------------

// Account a's leaf (trie_db.tl's td_db_leaf encoding) into a + A_ENC.
fn eng_leaf(a: u64) -> u64 {
    let pay = eng_buf + 512;
    let nb = eng_buf + 1024;
    eng_wbe8(nb, load64(a + A_NONCE));
    let o = 0;
    o = o + rlp_put_uint_be_s(pay, 512, o, nb, 8);
    o = o + rlp_put_uint_be_s(pay, 512, o, a + A_BAL, 32);
    o = o + rlp_put_bytes_s(pay, 512, o, a + A_SROOT, 32);
    o = o + rlp_put_bytes_s(pay, 512, o, a + A_CH, 32);
    let p = pay + o;
    if eng_is0(a + A_CC, 32) == 0 {
        store8(p, 0xa1);
        store8(p + 1, 0);
        eng_cp(p + 2, a + A_CC, 32);
        p = p + 34;
    }
    store64(a + A_VLEN, mpt_wrap(a + A_ENC, pay, p - pay));
    store64(a + A_VADDR, a + A_ENC);
    return 0;
}

// Account a's table-1 record into dst; its length.
fn eng_arec(a: u64, dst: u64) -> u64 {
    eng_wbe8(dst, load64(a + A_NONCE));
    eng_cp(dst + 8, a + A_BAL, 32);
    eng_cp(dst + 40, a + A_SROOT, 32);
    eng_cp(dst + 72, a + A_CH, 32);
    if eng_is0(a + A_CC, 32) == 1 {
        return 104;
    }
    eng_cp(dst + 104, a + A_CC, 32);
    return 136;
}

// Storage root of staged account a over its slot list.
fn eng_sroot(a: u64) -> u64 {
    let n = 0;
    let k = load64(a + A_HEAD);
    while k != 0 fuel ENG_FUEL {
        let s = eng_slots + ENG_SE * (k - 1);
        store64(eng_sov + 8 * n, s);
        n = n + 1;
        k = load64(s + S_NEXT);
    }
    n = td_sort(eng_sov, n);
    let w = load64(a + A_WIPED);
    if w == 1 {
        // a wiped trie starts empty: drop deletes (after td_sort's
        // last-write-wins dedup)
        let m = 0;
        let i = 0;
        while i < n fuel ENG_FUEL {
            let e = load64(eng_sov + 8 * i);
            if load64(e + S_VLEN) != 0 {
                store64(eng_sov + 8 * m, e);
                m = m + 1;
            }
            i = i + 1;
        }
        n = m;
    }
    if eng_canary == 2 {
        w = 0;
    }
    td_trie_root(4, 2, a + A_HK, eng_sov, n, w, a + A_SROOT);
    return 0;
}

fn eng_compute() -> u64 {
    td_begin();
    let i = 0;
    let n = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * i;
        let skip = 0;
        if load64(a + A_EXISTS) == 0 {
            if load64(a + A_CNT) != 0 {
                return 8;
            }
            // absent before and after: no trie change (td_trie_root's
            // deletes are for stored keys)
            skip = 1 - load64(a + A_WAS);
            store64(a + A_VLEN, 0);
            store64(a + A_VADDR, a + A_ENC);
        } else {
            if load64(a + A_WIPED) == 1 || load64(a + A_CNT) != 0 {
                eng_sroot(a);
            }
            eng_leaf(a);
        }
        if skip == 0 {
            store64(eng_ov + 8 * n, a);
            n = n + 1;
        }
        i = i + 1;
    }
    n = td_sort(eng_ov, n);
    td_trie_root(3, 1, 0, eng_ov, n, 0, eng_proot);
    eng_clean = 1;
    return 0;
}

fn eng_root_pending(out: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if eng_na == 0 {
        eng_root(out);
        return 0;
    }
    if eng_clean == 0 {
        let rc = eng_compute();
        if rc != 0 {
            return rc;
        }
    }
    eng_cp(out, eng_proot, 32);
    return 0;
}

// --- commit ---------------------------------------------------------------------

// Entries under the 32-byte prefix hk in table t.
fn eng_count(t: u64, hk: u64) -> u64 {
    eng_z(eng_key, 64);
    eng_cp(eng_key, hk, 32);
    let n = 0;
    let ok = kv_seekk(t, eng_key, 32);
    while ok == 1 fuel ENG_FUEL {
        kv_cur_key(eng_key + 64);
        if eng_eq(eng_key + 64, hk, 32) == 0 {
            break;
        }
        n = n + 1;
        ok = kv_next();
    }
    return n;
}

fn eng_ckey(ch: u64, i: u64, dst: u64) -> u64 {
    let k = eng_buf + 2048;
    eng_cp(k, ch, 32);
    eng_wbe8(k + 32, i);
    st_keccak256(k, 40, dst);
    return dst;
}

// Batch bytes of code c (pointer, len).
fn eng_code_bytes(len: u64) -> u64 {
    let n0 = len;
    if n0 > 120 {
        n0 = 120;
    }
    let b = 8 + 32 + eng_r8(8 + n0);
    let off = 120;
    while off < len fuel ENG_FUEL {
        let n = len - off;
        if n > KV_VMAX {
            n = KV_VMAX;
        }
        b = b + 8 + 32 + eng_r8(n);
        off = off + n;
    }
    return b;
}

fn eng_stage_code(ch: u64, c: u64, len: u64) -> u64 {
    let b = eng_buf + 2560;
    store64(b, len);
    let n0 = len;
    if n0 > 120 {
        n0 = 120;
    }
    eng_cp(b + 8, c, n0);
    kv_putk(5, ch, 32, b, 8 + n0);
    let off = 120;
    let i = 1;
    while off < len fuel ENG_FUEL {
        let n = len - off;
        if n > KV_VMAX {
            n = KV_VMAX;
        }
        kv_putk(6, eng_ckey(ch, i, eng_buf + 2112), 32, c + off, n);
        off = off + n;
        i = i + 1;
    }
    return 0;
}

fn eng_stage_meta(block: u64, root: u64) -> u64 {
    let mb = eng_buf + 3584;
    store64(mb, block);
    eng_cp(mb + 8, root, 32);
    kv_putk(9, eng_zero, 32, mb, 40);
    if eng_mpend == 1 {
        kv_putk(9, eng_mkey, 32, eng_mbuf, 8 + eng_mlen);
        eng_mpend = 0;
    }
    return 0;
}

fn eng_commit(block: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if eng_clean == 0 {
        if eng_na == 0 {
            eng_root(eng_proot);
            td_begin();
        } else {
            let rc = eng_compute();
            if rc != 0 {
                return rc;
            }
        }
    }
    // the batch's size, bounded from above, before anything is staged
    let est = td_pl + td_dl + 8 + 32 + 40 + 8 + 32 + 8 + ENG_MMAX;
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * i;
        est = est + 8 + 32 + 136 + 8 + 32 + 24;
        if load64(a + A_WIPED) == 1 {
            est = est + 72 * (eng_count(2, a + A_HK) + eng_count(4, a + A_HK));
        }
        est = est + load64(a + A_CNT) * (104 + 72);
        i = i + 1;
    }
    i = 0;
    while i < eng_nc fuel ENG_FUEL {
        est = est + eng_code_bytes(load64(eng_codes + ENG_CE * i + 40));
        i = i + 1;
    }
    if eng_fits(est) == 0 {
        return 10;
    }
    i = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * i;
        if load64(a + A_WIPED) == 1 && eng_canary != 1 {
            td_wipe(a + A_HK);
            eng_n_wiped = eng_n_wiped + 1;
        }
        i = i + 1;
    }
    let k = eng_buf + 3072;
    i = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * i;
        if load64(a + A_EXISTS) == 0 {
            kv_delk(1, a + A_HK, 32);
        } else {
            let rl = eng_arec(a, eng_buf + 256);
            kv_putk(1, a + A_HK, 32, eng_buf + 256, rl);
            kv_putk(7, a + A_HK, 32, a + A_ADDR, 20);
            eng_cp(k, a + A_HK, 32);
            let j = load64(a + A_HEAD);
            while j != 0 fuel ENG_FUEL {
                let s = eng_slots + ENG_SE * (j - 1);
                eng_cp(k + 32, s + S_HS, 32);
                if load64(s + S_VLEN) == 0 {
                    kv_delk(2, k, 64);
                } else {
                    kv_putk(2, k, 64, s + S_VAL, 32);
                    kv_putk(7, s + S_HS, 32, s + S_RAW, 32);
                }
                j = load64(s + S_NEXT);
            }
        }
        i = i + 1;
    }
    td_stage();
    i = 0;
    while i < eng_nc fuel ENG_FUEL {
        let c = eng_codes + ENG_CE * i;
        eng_stage_code(c, load64(c + 32), load64(c + 40));
        i = i + 1;
    }
    eng_stage_meta(block, eng_proot);
    kv_commit(block);
    eng_n_commits = eng_n_commits + 1;
    eng_reset();
    return 0;
}

// --- reads ------------------------------------------------------------------------

fn eng_root(out: u64) -> u64 {
    let b = eng_buf + 3584;
    if kv_getk(9, eng_zero, 32, b) == 41 {
        eng_cp(out, b + 8, 32);
        return 0;
    }
    eng_cp(out, eng_eroot, 32);
    return 0;
}

fn eng_block() -> u64 {
    let b = eng_buf + 3584;
    if kv_getk(9, eng_zero, 32, b) == 41 {
        return load64(b);
    }
    return 0;
}

fn eng_meta(dst: u64) -> u64 {
    let b = eng_buf + 3072;
    let r = kv_getk(9, eng_mkey, 32, b);
    if r < 9 {
        return 0;
    }
    let n = load64(b);
    eng_cp(dst, b + 8, n);
    return n;
}

fn eng_account(addr: u64, dst: u64) -> u64 {
    st_keccak256(addr, 20, eng_hk);
    let b = eng_buf;
    let r = kv_getk(1, eng_hk, 32, b);
    if r == 0 {
        return 0;
    }
    store64(dst, eng_rbe8(b));
    eng_cp(dst + 8, b + 8, 32);
    eng_cp(dst + 40, b + 72, 32);
    eng_cp(dst + 72, b + 40, 32);
    if r == 137 {
        eng_cp(dst + 104, b + 104, 32);
    } else {
        eng_z(dst + 104, 32);
    }
    return 1;
}

fn eng_slot(addr: u64, slot: u64, out: u64) -> u64 {
    let k = eng_key;
    st_keccak256(addr, 20, k);
    st_keccak256(slot, 32, k + 32);
    if kv_getk(2, k, 64, eng_buf) == 33 {
        eng_cp(out, eng_buf, 32);
        return 1;
    }
    eng_z(out, 32);
    return 0;
}

fn eng_code(hash: u64, dst: u64, cap: u64) -> u64 {
    let b = eng_buf + 2560;
    if kv_getk(5, hash, 32, b) == 0 {
        return 0;
    }
    let len = load64(b);
    if len > cap {
        return len + 1;
    }
    let n0 = len;
    if n0 > 120 {
        n0 = 120;
    }
    eng_cp(dst, b + 8, n0);
    let off = 120;
    let i = 1;
    while off < len fuel ENG_FUEL {
        let n = len - off;
        if n > KV_VMAX {
            n = KV_VMAX;
        }
        if kv_getk(6, eng_ckey(hash, i, eng_buf + 2112), 32, dst + off) != n + 1 {
            return 0;
        }
        off = off + n;
        i = i + 1;
    }
    return len + 1;
}

fn eng_slots_iter(addr: u64) -> u64 {
    st_keccak256(addr, 20, eng_it_key);
    eng_z(eng_it_key + 32, 32);
    eng_it_on = 1;
    eng_it_first = 1;
    return 0;
}

// Next slot of the eng_slots_iter account: raw key and value; 1, or 0 at
// the end. Seeks again each call (other reads may run in between).
fn eng_next(kout: u64, vout: u64) -> u64 {
    if eng_it_on == 0 {
        return 0;
    }
    let ok = kv_seekk(2, eng_it_key, 64);
    let k = eng_key + 64;
    if ok == 1 && eng_it_first == 0 {
        kv_cur_key(k);
        if eng_eq(k, eng_it_key, 64) == 1 {
            ok = kv_next();
        }
    }
    if ok == 1 {
        kv_cur_key(k);
        if eng_eq(k, eng_it_key, 32) == 0 {
            ok = 0;
        }
    }
    if ok == 0 {
        eng_it_on = 0;
        return 0;
    }
    kv_cur_val(vout);
    eng_cp(eng_it_key + 32, k + 32, 32);
    eng_it_first = 0;
    if kv_getk(7, k + 32, 32, eng_buf + 1536) != 33 {
        eng_z(kout, 32);
        return 1;
    }
    eng_cp(kout, eng_buf + 1536, 32);
    return 1;
}

var eng_ai_key: u64;
var eng_ai_on: u64;
var eng_ai_first: u64;

fn eng_accounts_iter() -> u64 {
    eng_init();
    if eng_ai_key == 0 {
        eng_ai_key = arena_alloc(64);
    }
    eng_z(eng_ai_key, 32);
    eng_ai_on = 1;
    eng_ai_first = 1;
    return 0;
}

// Next account in hashed-address order: its address (Preimages) and its
// record in eng_account's layout; 1, or 0 at the end. Seeks again each call.
fn eng_next_account(aout: u64, dst: u64) -> u64 {
    if eng_ai_on == 0 {
        return 0;
    }
    let k = eng_key + 64;
    let ok = kv_seekk(1, eng_ai_key, 32);
    if ok == 1 && eng_ai_first == 0 {
        kv_cur_key(k);
        if eng_eq(k, eng_ai_key, 32) == 1 {
            ok = kv_next();
        }
    }
    if ok == 0 {
        eng_ai_on = 0;
        return 0;
    }
    kv_cur_key(k);
    let b = eng_buf + 1024;
    let r = kv_cur_val(b);
    eng_cp(eng_ai_key, k, 32);
    eng_ai_first = 0;
    store64(dst, eng_rbe8(b));
    eng_cp(dst + 8, b + 8, 32);
    eng_cp(dst + 40, b + 72, 32);
    eng_cp(dst + 72, b + 40, 32);
    if r == 136 {
        eng_cp(dst + 104, b + 104, 32);
    } else {
        eng_z(dst + 104, 32);
    }
    if kv_getk(7, k, 32, eng_buf + 1536) != 21 {
        eng_z(aout, 20);
    } else {
        eng_cp(aout, eng_buf + 1536, 20);
    }
    return 1;
}

// --- open / close ---------------------------------------------------------------

fn eng_open(path: u64, ram_mib: u64) -> u64 {
    eng_init();
    if eng_isopen == 1 {
        return 6;
    }
    let rc = eng_dev_open(path);
    if rc > 1 {
        return rc;
    }
    if rc == 1 {
        rc = eng_dev_resize(eng_cfg_disk);
        if rc != 0 {
            eng_dev_close();
            return rc;
        }
    }
    if eng_dev_size() < 4096 {
        eng_dev_close();
        return 7;
    }
    let h = eng_hread();
    if h == 1 {
        if eng_dev_size() < eng_cfg_disk {
            rc = eng_dev_resize(eng_cfg_disk);
            if rc != 0 {
                eng_dev_close();
                return rc;
            }
        }
        eng_hwrite(eng_cfg_disk, eng_cfg_log, 0);
    } else if h != 0 {
        eng_dev_close();
        return h;
    }
    if eng_hdisk > eng_dev_size() {
        eng_dev_close();
        return 7;
    }
    rc = eng_kv_geom(eng_hdisk, eng_hlog, ram_mib);
    if rc != 0 {
        eng_dev_close();
        return rc;
    }
    rc = eng_kv_open();
    if rc != 0 {
        eng_dev_close();
        return rc;
    }
    if (eng_hflags & 1) == 1 {
        if kv_getk(9, eng_zero, 32, eng_buf) != 41 {
            eng_dev_close();
            return 5;
        }
        // the import's last commit landed; only the flag was left
        eng_hwrite(eng_hdisk, eng_hlog, 0);
    }
    eng_isopen = 1;
    eng_bulk = 0;
    eng_na = 0;
    eng_reset();
    return 0;
}

fn eng_close() -> u64 {
    if eng_isopen == 0 {
        return 0;
    }
    if eng_bulk == 0 {
        eng_reset();
        kv_checkpoint();
    }
    eng_dev_close();
    eng_isopen = 0;
    eng_bulk = 0;
    return 0;
}

// Drop the open datadir without any I/O (a test's simulated power loss:
// the process "died"; the next eng_open recovers).
fn eng_forget() -> u64 {
    if eng_ready == 1 {
        eng_reset();
    }
    eng_isopen = 0;
    eng_bulk = 0;
    return 0;
}

// kv pool size (MiB) for eng_bulk_begin (eng_open takes its own).
fn eng_config_ram(mib: u64) -> u64 {
    eng_cfg_ram = mib;
    return 0;
}

// --- bulk import ------------------------------------------------------------------

fn eng_bulk_begin(path: u64, expected: u64) -> u64 {
    eng_init();
    if eng_isopen == 1 {
        return 6;
    }
    let log = eng_cfg_log;
    let disk = eng_cfg_disk;
    let need = ((expected * ENG_BPE + log + 8 * ENG_MIB) / ENG_MIB + 1) * ENG_MIB;
    if need > disk {
        disk = need;
    }
    if kv_pool != 0 {
        if need > kv_disk {
            return 11;
        }
        disk = kv_disk;
        log = kv_log_size;
    }
    let rc = eng_dev_create(path, disk);
    if rc != 0 {
        return rc;
    }
    eng_hwrite(disk, log, 1);
    let ram = eng_cfg_ram;
    if ram == 0 {
        ram = 1024;
    }
    rc = eng_kv_geom(disk, log, ram);
    if rc != 0 {
        eng_dev_close();
        return rc;
    }
    rc = eng_kv_open();
    if rc != 0 {
        eng_dev_close();
        return rc;
    }
    eng_na = 0;
    eng_reset();
    eng_isopen = 1;
    eng_bulk = 1;
    eng_bulk_n = 0;
    eng_bulk_since = 0;
    return 0;
}

fn eng_bulk_tick() -> u64 {
    eng_bulk_n = eng_bulk_n + 1;
    eng_bulk_since = eng_bulk_since + 1;
    if eng_fits(2 * ENG_REC) == 0 || (eng_bulk_p1 != 0 && eng_bulk_since >= eng_bulk_p1) {
        kv_commit(0);
        eng_n_kvc = eng_n_kvc + 1;
        eng_bulk_since = 0;
    }
    return 0;
}

fn eng_bulk_ok() -> u64 {
    if eng_isopen == 0 || eng_bulk == 0 {
        return 12;
    }
    return 0;
}

fn eng_bulk_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    st_keccak256(addr, 20, eng_hk);
    let r = eng_buf;
    eng_cp(r, addr, 20);
    store64(r + 20, nonce);
    eng_cp(r + 28, bal, 32);
    eng_cp(r + 60, ch, 32);
    if cc == 0 {
        eng_z(r + 92, 32);
    } else {
        eng_cp(r + 92, cc, 32);
    }
    kv_putk(11, eng_hk, 32, r, 124);
    eng_bulk_tick();
    return 0;
}

fn eng_bulk_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    if eng_is0(val, 32) == 1 {
        return 0;
    }
    let k = eng_key;
    st_keccak256(addr, 20, k);
    st_keccak256(slot, 32, k + 32);
    let v = eng_buf;
    eng_cp(v, val, 32);
    eng_cp(v + 32, slot, 32);
    kv_putk(10, k, 64, v, 64);
    eng_bulk_tick();
    return 0;
}

fn eng_bulk_code(hash: u64, p: u64, len: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    let b = eng_code_bytes(len);
    if eng_fits(b) == 0 {
        kv_commit(0);
        eng_n_kvc = eng_n_kvc + 1;
        eng_bulk_since = 0;
        if eng_fits(b) == 0 {
            return 10;
        }
    }
    eng_stage_code(hash, p, len);
    eng_bulk_tick();
    return 0;
}

fn eng_bulk_progress() -> u64 {
    return eng_bulk_n;
}

// Chunk sizes from kv's batch cap (about 300 B of batch per slot, 600 per
// account with their trie nodes), unless set.
fn eng_bulk_sizes() -> u64 {
    if eng_bulk_chunk == 0 {
        eng_bulk_chunk = kv_batch_cap / 640;
        if eng_bulk_chunk > 65536 {
            eng_bulk_chunk = 65536;
        }
    }
    if eng_bulk_ach == 0 {
        eng_bulk_ach = kv_batch_cap / 1280;
        if eng_bulk_ach > 4096 {
            eng_bulk_ach = 4096;
        }
    }
    if eng_bulk_chunk > ENG_SCAP {
        eng_bulk_chunk = ENG_SCAP;
    }
    if eng_bulk_ach > ENG_ACAP {
        eng_bulk_ach = ENG_ACAP;
    }
    if eng_bulk_chunk == 0 {
        eng_bulk_chunk = 1;
    }
    if eng_bulk_ach == 0 {
        eng_bulk_ach = 1;
    }
    return 0;
}

// Move account a's scratch slots (table 10) into table 2 / 7 chunk by
// chunk, building its storage trie; its root to a + A_SROOT.
fn eng_bulk_storage(a: u64) -> u64 {
    let last = eng_it_key;
    eng_z(last, 64);
    eng_cp(last, a + A_HK, 32);
    eng_cp(a + A_SROOT, eng_eroot, 32);
    let first = 1;
    let k = eng_key + 64;
    while 1 == 1 fuel ENG_FUEL {
        let n = 0;
        let ok = kv_seekk(10, last, 64);
        if ok == 1 && first == 0 {
            kv_cur_key(k);
            if eng_eq(k, last, 64) == 1 {
                ok = kv_next();
            }
        }
        while ok == 1 && n < eng_bulk_chunk fuel ENG_FUEL {
            kv_cur_key(k);
            if eng_eq(k, a + A_HK, 32) == 0 {
                break;
            }
            let s = eng_slots + ENG_SE * n;
            eng_cp(s + S_HS, k + 32, 32);
            kv_cur_val(eng_buf);
            eng_cp(s + S_VAL, eng_buf, 32);
            eng_cp(s + S_RAW, eng_buf + 32, 32);
            store64(s + S_VADDR, s + S_ENC);
            store64(s + S_VLEN, rlp_put_uint_be_s(s + S_ENC, 40, 0, s + S_VAL, 32));
            store64(eng_sov + 8 * n, s);
            eng_cp(last, k, 64);
            n = n + 1;
            ok = kv_next();
        }
        if n == 0 {
            return 0;
        }
        first = 0;
        td_begin();
        td_trie_root(4, 2, a + A_HK, eng_sov, n, 0, a + A_SROOT);
        let kb = eng_buf + 3072;
        eng_cp(kb, a + A_HK, 32);
        let i = 0;
        while i < n fuel ENG_FUEL {
            let s = eng_slots + ENG_SE * i;
            eng_cp(kb + 32, s + S_HS, 32);
            kv_putk(2, kb, 64, s + S_VAL, 32);
            kv_putk(7, s + S_HS, 32, s + S_RAW, 32);
            kv_delk(10, kb, 64);
            i = i + 1;
        }
        if eng_fits(td_pl + td_dl) == 0 {
            return 10;
        }
        td_stage();
        kv_commit(0);
        eng_n_kvc = eng_n_kvc + 1;
    }
    return 0;
}

// Accounts eng_accts[0..eng_na) into tables 1 / 7 and the account trie;
// final: with Meta.
fn eng_bulk_flush(final: u64) -> u64 {
    td_begin();
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        store64(eng_ov + 8 * i, eng_accts + ENG_AE * i);
        i = i + 1;
    }
    let n = td_sort(eng_ov, eng_na);
    td_trie_root(3, 1, 0, eng_ov, n, 0, eng_proot);
    i = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_accts + ENG_AE * i;
        let rl = eng_arec(a, eng_buf + 256);
        kv_putk(1, a + A_HK, 32, eng_buf + 256, rl);
        kv_putk(7, a + A_HK, 32, a + A_ADDR, 20);
        kv_delk(11, a + A_HK, 32);
        i = i + 1;
    }
    if eng_fits(td_pl + td_dl + 1024) == 0 {
        return 10;
    }
    td_stage();
    if final == 1 {
        eng_stage_meta(0, eng_proot);
    }
    kv_commit(0);
    eng_n_kvc = eng_n_kvc + 1;
    eng_na = 0;
    return 0;
}

fn eng_bulk_finish(meta: u64, mlen: u64, root_out: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    if mlen > ENG_MMAX {
        return 9;
    }
    if kv_batch_len > 0 {
        kv_commit(0);
        eng_n_kvc = eng_n_kvc + 1;
    }
    eng_bulk_sizes();
    eng_na = 0;
    let last = eng_buf + 3840;
    eng_z(last, 32);
    let first = 1;
    let k = eng_key + 64;
    while 1 == 1 fuel ENG_FUEL {
        let ok = kv_seekk(11, last, 32);
        if ok == 1 && first == 0 {
            kv_cur_key(k);
            if eng_eq(k, last, 32) == 1 {
                ok = kv_next();
            }
        }
        if ok == 0 {
            break;
        }
        first = 0;
        if eng_na >= ENG_ACAP {
            return 9;
        }
        let a = eng_accts + ENG_AE * eng_na;
        kv_cur_key(a + A_HK);
        kv_cur_val(eng_buf + 1536);
        let r = eng_buf + 1536;
        eng_cp(last, a + A_HK, 32);
        eng_cp(a + A_ADDR, r, 20);
        store64(a + A_EXISTS, 1);
        store64(a + A_WIPED, 0);
        store64(a + A_NONCE, load64(r + 20));
        eng_cp(a + A_BAL, r + 28, 32);
        eng_cp(a + A_CH, r + 60, 32);
        eng_cp(a + A_CC, r + 92, 32);
        eng_na = eng_na + 1;
        let rc = eng_bulk_storage(a);
        if rc != 0 {
            return rc;
        }
        eng_leaf(a);
        if eng_na == eng_bulk_ach {
            rc = eng_bulk_flush(0);
            if rc != 0 {
                return rc;
            }
        }
    }
    // slots whose account never came
    eng_z(eng_key, 64);
    if kv_seekk(10, eng_key, 0) == 1 {
        return 8;
    }
    if mlen > 0 {
        store64(eng_mbuf, mlen);
        eng_cp(eng_mbuf + 8, meta, mlen);
        eng_mlen = mlen;
        eng_mpend = 1;
    }
    let rc = eng_bulk_flush(1);
    if rc != 0 {
        return rc;
    }
    eng_hwrite(eng_hdisk, eng_hlog, 0);
    eng_bulk = 0;
    eng_reset();
    eng_cp(root_out, eng_proot, 32);
    return 0;
}
@legacy;
