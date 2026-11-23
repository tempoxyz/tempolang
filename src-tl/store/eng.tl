// eng.tl: the state engine API v0 (prefix eng_): a small, stable seam the
// datadir backend and later the node call, over kv.tl + trie_db.tl with
// state_kv.tl's tables and encodings. v0 keeps no state in RAM (no state.tl
// slabs): reads go to kv, roots come from td_trie_root over sorted overlays
// of the staged changes (as st_persist_root does). docs/STORAGE.md's disk
// engine replaces the internals behind the same API later.
//
// Build after crypto/keccak.tl, crypto/keccak_f.tl, rlp.tl, store/mpt.tl,
// store/mpt_mem.tl, store/kv_rng.tl, a disk (store/simdisk.tl or
// store/filedisk.tl), store/kv.tl, store/trie_db.tl, store/eng.tl,
// store/eng_layers.tl (the block layers and the tdb_* seam, in place of
// store/tdb_kv.tl), and the matching device glue (store/eng_sim.tl or
// store/eng_file.tl).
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
//     codes / ENG_CBUF code bytes in the open batch, i.e. one block with
//     layers), or the block layers' pool (eng_layers.tl's LY_SHARE of the
//     RAM budget) is full: commit (finalize) first
//  10 the batch does not fit kv's batch cap (log half): raise eng_config's
//     log size, or commit smaller batches
//  11 kv geometry differs from this process's first open (kv_config is
//     once per process)
//  12 not open / wrong mode (bulk calls outside eng_bulk_begin, or the
//     staged path during a bulk import)
//  13 bad block for the layers: eng_stage_end's block is not above the
//     newest layer (or the last commit), or eng_commit's block is neither a
//     layer's nor above the newest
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
//  10, 11             unused (earlier imports' scratch); never written.
//
// Limits (v0): a staged batch holds up to ENG_ACAP (65,536) accounts,
// ENG_SCAP (131,072) slot writes, ENG_CCAP (4,096) codes in ENG_CBUF
// (16 MiB) (else 9); its kv records must fit kv_batch_cap, about half the
// log (else 10, checked before anything is staged); one trie's root may
// touch any number of items (trie_db.tl's buffers grow; td_grow). The
// datadir file is sized once, at creation: eng_config's disk size, or for
// an import ENG_BPE (1,024) bytes per expected entry + the log + 8 MiB,
// sparse; kv never grows it. An import's sorted runs go past that size
// (the file grows while importing) and are cut off when it finishes. Meta
// is at most 256 bytes. An import's sorters take about 768 bytes per
// expected entry, at most half of eng_config_ram's budget (at least
// 256 KiB).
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
//   eng_commit(block) -> rc         one kv_commit: atomic, durable on return.
//     With no layers: commits the staged batch as block. With layers: every
//     layer <= block in one kv_commit (Meta names block and its layer's
//     root; a pending eng_set_meta lands with it); newer layers and the
//     open batch stay. A block above the newest layer is eng_stage_end
//     (block) first, then that commit. 10 when the layers <= block do not
//     fit kv's batch cap (nothing changes: commit an older layer first)
//   eng_abort() -> 0                drops the open staged batch only
//
// Unfinalized block layers (eng_layers.tl; RAM only, dropped by
// eng_close, a crash or a reopen):
//   eng_stage_end(block) -> rc      freezes the staged batch as layer
//     block over the newest layer (or the committed state) and computes
//     its root over that view: O(the block's writes) trie reads, not
//     O(since finalization). Blocks increase (else 13). 9: the layers'
//     pool is full (the partial layer is dropped, the batch stays staged)
//   eng_root_at(block, out32) -> 1 / 0      a layer's root, or the
//     committed root when block is the committed block; 0 otherwise
//   eng_account_at(block, addr20, dst) -> 1 / 0    eng_account through
//     layers <= block, then the committed state
//   eng_slot_at(block, addr20, slot32, out32) -> 1 / 0
//   eng_code_at(block, hash32, dst, cap) -> eng_code's result
//   eng_has_slots(addr20) -> 1 / 0  the committed account's storage root
//     is not the empty trie's (no scan); eng_has_slots_at(block, addr20)
//   eng_drop_after(block) -> 0      drops layers > block (a reorg) and
//     the open staged batch when a layer was dropped
//   eng_layers() -> count; eng_layer_tip() -> newest layer's block (0: none)
//   eng_config_layers(mib)          the layers' pool (MiB) before the
//     process's first eng_open (default: a quarter of its RAM budget)
//   Staging with layers reads through the newest layer: eng_root_pending
//   is that layer's root plus the batch. A pending eng_set_meta is frozen
//   into the layer eng_stage_end makes: it lands with eng_commit of that
//   layer (or a newer one) and is dropped with it.
//   eng_bulk_begin(path, expected_entries) -> rc   fresh datadir, marker
//   eng_bulk_account(addr20, nonce, bal32, codehash32, cc32_or_0) -> rc
//   eng_bulk_slot(addr20, slot32, val32) -> rc     (zero values skipped;
//     a repeated (addr, slot) keeps the numerically larger value, reth's
//     rule, whatever the order; a repeated account keeps the larger record
//     (nonce big-endian, then balance, code hash, commitment); a repeated
//     code is one code)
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
// Import (sort-based): phase 1 (eng_bulk_account / eng_bulk_slot) hashes
// each entry and appends it to RAM sorters (kv.tl's kv_xs_*: accounts and
// slots keyed like table 2, an account's hashed address sorting just
// before its slots; preimages keyed like table 7); a full sorter radix-
// sorts and writes one sorted run to the end of the file, past kv's disk,
// in large sequential writes. Codes go through kv's batch to tables 5 / 6
// as before. eng_bulk_finish merges each sorter's runs, keeps the larger
// value of equal keys, and builds the whole tree with kv's bulk build
// (kv_bulk_*: leaves filled in key order and written once, internal pages
// bottom-up, each table its own stream): tables 1 and 2 stream in while
// each storage trie, then the account trie, is built bottom-up over its
// sorted leaves (trie_db.tl's td_sb_*); the trie nodes (tables 3 / 4,
// produced in post-order) go through two more sorters, then tables 3, 4, 7
// and Meta stream in, and one superblock lands the tree (codes copied over
// from the phase-1 tree). Then the header's import flag is cleared and the
// runs are cut off. A crash before the superblock leaves the phase-1 tree
// without Meta and the flag: eng_open returns 5. RAM: the sorters and
// fixed buffers, not the entries.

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
var eng_canary: u64;     // 1: skip td_wipe on delete; 2: storage root of a deleted-then-recreated account over the stale storage; 4: an import keeps the smaller of equal keys; 8: a new slot of a stored account gets no preimage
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
var eng_bulk_mem: u64;    // import sorter memory in bytes (0: from expected entries and RAM); the DST sets it small
var eng_bk_mem: u64;      // the sorters' block, eng_bk_memn bytes
var eng_bk_memn: u64;
var eng_bk_ent0: u64;
var eng_bk_ent1: u64;
var eng_bk_wk: u64;
var eng_bk_last: u64;
var eng_bk_lastok: u64;
var eng_bk_acct: u64;     // 1 while an imported account's storage trie is open
var eng_n_commits: u64;
var eng_n_wiped: u64;
var eng_n_kvc: u64;
var eng_hdisk: u64;
var eng_hlog: u64;
var eng_hflags: u64;
var eng_cfg_ram: u64;
var eng_cfg_dirty: u64;     // kv's dirty-page budget for the next kv geometry (0: kv's default, half the pool)
var eng_cfg_pf: u64;        // kv tables whose commit records kv_commit prefetches (kv_pf_on)
var eng_cfg_defer: u64;     // 1: budget checkpoints end at the next write (kv_defer_on), their tail on filedisk's syncer

var eng_ai_key: u64;
var eng_ai_on: u64;
var eng_ai_first: u64;

// --- checked seams --------------------------------------------------------------
//
// eng.tl is checked code. kv.tl, trie_db.tl, mpt.tl and the disks are still
// `@legacy;`, so every call into them goes through one of the small
// @trusted forwarders below, which state the bytes the callee touches and
// halt with ENG_HALT where a value falls outside them (only where the v0 code
// would have trapped or written past a buffer). The arena blocks eng_init
// makes are reached through @trusted getters that carry their sizes as
// spans; the byte strings in them are then proven by the checker.

const ENG_HALT = 97;
const ENG_U64 = 18446744073709551615;
// eng_buf: 4096 bytes of scratch, plus room for a KV_VMAX-byte value read
// at any offset up to +4096 (kv_getk copies the whole value)
const ENG_BUFN = 5120;
// an account entry's leaf encoding: A_ENC up to A_HTI
const ENG_ENCN = 192;
// no buffer is longer than the 2^47-byte user address space
const ENG_LMAX = 140737488355328;
// chunks after a code's first 120 bytes: at most ENG_LMAX / KV_VMAX
const ENG_CHMAX = 137438953472;
const ENG_CHFUEL = 137438953473;
// the word blocks of eng_ht, eng_ov and eng_sov, and eng_mbuf (length word and meta)
const ENG_HTN = 2097152;
const ENG_OVN = 524288;
const ENG_SOVN = 1048576;
const ENG_MBN = 264;

@total fn eng_halt(code: u64) -> u64 {
    exit(code);
    return 0;
}

// a + b, halting where the v0 code's + trapped.
@total fn eng_add(a: u64, b: u64) -> u64 {
    if a > ENG_U64 - b {
        eng_halt(ENG_HALT);
        return 0;
    }
    return wadd(a, b);
}

// a * b, halting where the v0 code's * trapped.
@total fn eng_mul(a: u64, b: u64) -> u64 {
    if b != 0 && a > ENG_U64 / b {
        eng_halt(ENG_HALT);
        return 0;
    }
    return wmul(a, b);
}

@trusted("arena_alloc halts when the arena is full") @span(return, n) fn eng_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

// base[off..off + k), inside base[0..n): halts unless off + k <= n.
@trusted("off + k <= n, checked: the k bytes at base + off lie inside base's n; halts otherwise") @span(base, n, return, k) fn eng_sub(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off {
        eng_halt(ENG_HALT);
    }
    return base + off;
}

// n bytes from s[soff..] (inside s[0..sn)) to d[doff..] (inside d[0..dn)).
@trusted("doff + n <= dn and soff + n <= sn, checked (the checker does not relate an offset and a length); halts otherwise") @span(d, dn, s, sn) fn eng_cpo(d: u64, dn: u64, doff: u64, s: u64, sn: u64, soff: u64, n: u64) -> u64 {
    if doff > dn || n > dn - doff || soff > sn || n > sn - soff {
        eng_halt(ENG_HALT);
    }
    rlp_copy(d + doff, s + soff, n);
    return 0;
}

// The arena blocks of eng_init (each global's only assignment, so each is 0
// or the block of its size; the getters halt on 0).

@trusted("eng_accts is 0 or eng_init's ENG_ACAP entries of ENG_AE bytes; halts on 0 or i >= ENG_ACAP") @span(return, ENG_AE) fn eng_ae(i: u64) -> u64 {
    if eng_accts == 0 || i >= ENG_ACAP {
        eng_halt(ENG_HALT);
    }
    return eng_accts + ENG_AE * i;
}

@trusted("eng_slots is 0 or eng_init's ENG_SCAP entries of ENG_SE bytes; halts on 0 or i >= ENG_SCAP") @span(return, ENG_SE) fn eng_se(i: u64) -> u64 {
    if eng_slots == 0 || i >= ENG_SCAP {
        eng_halt(ENG_HALT);
    }
    return eng_slots + ENG_SE * i;
}

@trusted("eng_codes is 0 or eng_init's ENG_CCAP entries of ENG_CE bytes; halts on 0 or i >= ENG_CCAP") @span(return, ENG_CE) fn eng_ce(i: u64) -> u64 {
    if eng_codes == 0 || i >= ENG_CCAP {
        eng_halt(ENG_HALT);
    }
    return eng_codes + ENG_CE * i;
}

@trusted("eng_ht is 0 or eng_init's ENG_HCAP-word block; halts on 0") @span(return, ENG_HTN) fn eng_htp() -> u64 {
    if eng_ht == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_ht;
}

@trusted("eng_ov is 0 or eng_init's ENG_ACAP-word block; halts on 0") @span(return, ENG_OVN) fn eng_ovp() -> u64 {
    if eng_ov == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_ov;
}

@trusted("eng_sov is 0 or eng_init's ENG_SCAP-word block; halts on 0") @span(return, ENG_SOVN) fn eng_sovp() -> u64 {
    if eng_sov == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_sov;
}

@trusted("eng_cbuf is 0 or eng_init's ENG_CBUF-byte block; halts on 0") @span(return, ENG_CBUF) fn eng_cbufp() -> u64 {
    if eng_cbuf == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_cbuf;
}

@trusted("eng_mbuf is 0 or eng_init's ENG_MMAX + 8-byte block; halts on 0") @span(return, ENG_MBN) fn eng_mbufp() -> u64 {
    if eng_mbuf == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_mbuf;
}

@trusted("eng_buf is 0 or eng_init's ENG_BUFN-byte block; halts on 0") @span(return, ENG_BUFN) fn eng_bufp() -> u64 {
    if eng_buf == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_buf;
}

@trusted("eng_hdr is 0 or eng_init's 512-byte block; halts on 0") @span(return, 512) fn eng_hdrp() -> u64 {
    if eng_hdr == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_hdr;
}

@trusted("eng_proot is 0 or eng_init's 32-byte block; halts on 0") @span(return, 32) fn eng_prootp() -> u64 {
    if eng_proot == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_proot;
}

@trusted("eng_eroot is 0 or eng_init's 32-byte block; halts on 0") @span(return, 32) fn eng_erootp() -> u64 {
    if eng_eroot == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_eroot;
}

@trusted("eng_zero is 0 or eng_init's 64-byte block; halts on 0") @span(return, 64) fn eng_zerop() -> u64 {
    if eng_zero == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_zero;
}

@trusted("eng_mkey is 0 or eng_init's 32-byte block; halts on 0") @span(return, 32) fn eng_mkeyp() -> u64 {
    if eng_mkey == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_mkey;
}

@trusted("eng_hk is 0 or eng_init's 64-byte block; halts on 0") @span(return, 64) fn eng_hkp() -> u64 {
    if eng_hk == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_hk;
}

@trusted("eng_key is 0 or eng_init's 128-byte block; halts on 0") @span(return, 128) fn eng_keyp() -> u64 {
    if eng_key == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_key;
}

@trusted("eng_it_key is 0 or eng_init's 64-byte block; halts on 0") @span(return, 64) fn eng_itkp() -> u64 {
    if eng_it_key == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_it_key;
}

@trusted("eng_ai_key is 0 or eng_accounts_iter's 64-byte block; halts on 0") @span(return, 64) fn eng_aikp() -> u64 {
    if eng_ai_key == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_ai_key;
}

// Forwarders into the @legacy stores.

@trusted("trie_db.tl's td_init (@legacy): allocates its own blocks once") fn eng_td_init() -> u64 {
    td_init();
    return 0;
}

@trusted("trie_db.tl's td_begin (@legacy): clears its staged node lists") fn eng_td_begin() -> u64 {
    td_begin();
    return 0;
}

@trusted("trie_db.tl's td_stage (@legacy): stages its node lists into kv's batch") fn eng_td_stage() -> u64 {
    td_stage();
    return 0;
}

@trusted("td_sort (@legacy) sorts the n entry pointers at ov[0..8n) in place, keeping the last of equal keys; returns their new count, at most n") @span(ov, n * 8) fn eng_td_sort(ov: u64, n: u64) -> u64 {
    return td_sort(ov, n);
}

@trusted("td_trie_root (@legacy) reads the n entry pointers at ov (eng_ae or eng_se entries: key 32, vlen at +32, value address at +40), pre's 32 bytes when pre is not 0, and writes out32's 32") @span(ov, n * 8, out32, 32) fn eng_td_root(tt: u64, lt: u64, pre: u64, ov: u64, n: u64, wiped: u64, out32: u64) -> u64 {
    td_trie_root(tt, lt, pre, ov, n, wiped, out32);
    return 0;
}

@trusted("td_wipe (@legacy) reads hk32's 32 bytes and stages deletes") @span(hk32, 32) fn eng_td_wipe(hk32: u64) -> u64 {
    td_wipe(hk32);
    return 0;
}

@span(out, ENG_ENCN, p, pl) fn eng_wrap(out: u64, p: u64, pl: u64) -> u64 {
    if pl > ENG_ENCN || rlp_hlen(pl) + pl > ENG_ENCN {
        eng_halt(ENG_HALT);
    }
    return mpt_wrap_s(out, ENG_ENCN, 0, p, pl);
}

@trusted("kv_mix (@legacy kv.tl): a pure 64-bit mix") fn eng_mix(h: u64) -> u64 {
    return kv_mix(h);
}

@trusted("kv_getk (@legacy) reads key's klen bytes and copies the value, at most KV_VMAX bytes (kv_rec's limit), to dst") @span(key, klen, dst, KV_VMAX) fn eng_kv_get(table: u64, key: u64, klen: u64, dst: u64) -> u64 {
    return kv_getk(table, key, klen, dst);
}

// A read through the block layers' view when one is on (ly_von, during a
// staged root or an eng_*_at read), else kv's committed state.
@span(key, klen, dst, KV_VMAX) fn eng_vget(table: u64, key: u64, klen: u64, dst: u64) -> u64 {
    if ly_view() == 1 {
        return ly_get(ly_vb, table, key, klen, dst);
    }
    if eng_rd == 0 {
        return eng_kv_get(table, key, klen, dst);
    }
    let t = 0;
    while t <= ENG_RD_TRIES fuel ENG_RD_FUEL {
        let r = eng_kv_get(table, key, klen, dst);
        if eng_kv_bad() == 0 || eng_rd_canary == 1 {
            return r;
        }
        eng_rd_again(t);
        t = t + 1;
    }
    return 0;
}

// --- a reader ---------------------------------------------------------------------
//
// eng_reader_on(pages): this process, forked from the store's owner, only
// reads from now on: the newest durable superblock's committed state, in
// a kv pool of at most pages nodes (16 .. ENG_RD_POOL, else ENG_RD_POOL:
// 512 MiB), and its device
// refuses writes (kv.tl kv_reader_on; node/state_disk.tl's split mempool
// process). Its staged batch and block layers are dropped. A read that
// crossed a page the owner reused since (kv_bad) refreshes to the newest
// superblock and runs again (eng_vget, eng_next), up to ENG_RD_TRIES times
// in a row; past that the tree is corrupt, not moved on: halt
// ENG_HALT_RD. eng_rd_epoch() counts the refreshes, so a caller that reads
// in several calls can tell its view moved between them.
const ENG_RD_TRIES = 64;
const ENG_RD_POOL = 131072;
const ENG_RD_FUEL = 65;
const ENG_HALT_RD = 67;
var eng_rd: u64;
var eng_rd_gen: u64;
var eng_rd_sv: [u8; 64];
var eng_rd_canary: u64;           // tests/store/eng_reader.sh: 1 skips the read again

@trusted("kv_reader_on (@legacy): caps kv's pool at pages nodes, then its first refresh (reads only; the device refuses writes from then on)") fn eng_kv_reader_on(pages: u64) -> u64 {
    return kv_reader_on(pages);
}

@trusted("kv_reader_refresh (@legacy): reads the superblocks and the root page into kv's pool") fn eng_kv_refresh() -> u64 {
    return kv_reader_refresh();
}

@trusted("kv.tl's kv_bad word, read and cleared") fn eng_kv_bad() -> u64 {
    let b = kv_bad;
    kv_bad = 0;
    return b;
}

fn eng_reader_on(pages: u64) -> u64 {
    if eng_isopen == 0 {
        return 12;
    }
    let n = pages;
    if n < 16 || n > ENG_RD_POOL {
        n = ENG_RD_POOL;
    }
    eng_reset();
    ly_reset();
    eng_rd = 1;
    eng_kv_reader_on(n);
    eng_kv_bad();
    return 0;
}

@total fn eng_rd_epoch() -> u64 {
    return eng_rd_gen;
}

// The t-th refresh in a row of one read; halts past ENG_RD_TRIES.
fn eng_rd_again(t: u64) -> u64 {
    if t >= ENG_RD_TRIES {
        eng_halt(ENG_HALT_RD);
    }
    eng_kv_refresh();
    eng_kv_bad();
    eng_rd_gen = eng_add(eng_rd_gen, 1);
    return 0;
}

// The staged writes: into kv's batch, or (ly_won, during eng_stage_end)
// into the newest block layer.
@trusted("kv_putk (@legacy) copies key's klen and val's vlen bytes into kv's batch (kv_rec exits past KV_KMAX or KV_VMAX); ly_put reads the same spans") @span(key, klen, val, vlen) fn eng_kv_put(table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    if ly_won == 1 {
        return ly_put(table, key, klen, val, vlen);
    }
    kv_putk(table, key, klen, val, vlen);
    return 0;
}

@trusted("kv_putk (@legacy) of the n value bytes at v + voff, inside v[0..vn): voff + n <= vn, checked; halts otherwise") @span(key, klen, v, vn) fn eng_kv_puto(table: u64, key: u64, klen: u64, v: u64, vn: u64, voff: u64, n: u64) -> u64 {
    if voff > vn || n > vn - voff {
        eng_halt(ENG_HALT);
    }
    if ly_won == 1 {
        return ly_put(table, key, klen, v + voff, n);
    }
    kv_putk(table, key, klen, v + voff, n);
    return 0;
}

@trusted("kv_delk (@legacy) copies key's klen bytes into kv's batch; ly_del reads the same span") @span(key, klen) fn eng_kv_del(table: u64, key: u64, klen: u64) -> u64 {
    if ly_won == 1 {
        return ly_del(table, key, klen);
    }
    kv_delk(table, key, klen);
    return 0;
}

@trusted("kv_seekk (@legacy) reads key's klen bytes") @span(key, klen) fn eng_kv_seek(table: u64, key: u64, klen: u64) -> u64 {
    return kv_seekk(table, key, klen);
}

@trusted("kv_next (@legacy): moves kv's cursor") fn eng_kv_next() -> u64 {
    return kv_next();
}

@trusted("kv_cur_key (@legacy) writes the cursor's key, kv_cur_klen() bytes, checked against KV_KMAX; halts otherwise") @span(dst, KV_KMAX) fn eng_kv_ckey(dst: u64) -> u64 {
    if kv_cur_klen() > KV_KMAX {
        eng_halt(ENG_HALT);
    }
    return kv_cur_key(dst);
}

@trusted("kv_cur_val (@legacy) writes the cursor's value, kv_vlen(kv_cur_ent()) bytes, checked against cap; halts otherwise") @span(dst, cap) fn eng_kv_cval(dst: u64, cap: u64) -> u64 {
    if kv_vlen(kv_cur_ent()) > cap {
        eng_halt(ENG_HALT);
    }
    return kv_cur_val(dst);
}

@trusted("kv_commit (@legacy): writes kv's batch") fn eng_kv_commit(block: u64) -> u64 {
    kv_commit(block);
    return 0;
}

@trusted("kv_checkpoint (@legacy)") fn eng_kv_ckpt() -> u64 {
    kv_checkpoint();
    return 0;
}

@trusted("kv_open (@legacy): recovery over the attached disk") fn eng_kv_open1() -> u64 {
    return kv_open();
}

@trusted("kv_config, kv_tune, kv_defer_on and kv_pf_on (@legacy): kv's geometry, checkpoint mode and commit prefetch, once per process") fn eng_kv_config(disk: u64, log: u64, pool: u64, dirty: u64, defer: u64, pf: u64) -> u64 {
    kv_config(disk, log, pool);
    kv_tune(dirty, 1);
    kv_pf_on(pf);
    if defer != 0 {
        kv_defer_on();
    }
    return 0;
}

@trusted("sd_read (@legacy disk) writes dst's n bytes") @span(dst, n) fn eng_sd_read(off: u64, dst: u64, n: u64) -> u64 {
    sd_read(off, dst, n);
    return 0;
}

@trusted("sd_write and sd_fsync (@legacy disk): reads src's n bytes") @span(src, n) fn eng_sd_write(off: u64, src: u64, n: u64) -> u64 {
    sd_write(off, src, n);
    sd_fsync();
    return 0;
}

// --- bulk-import seams (eng_bulk_*): the external sorter, kv's bulk build
// and the streaming trie builder, all @legacy in kv.tl / trie_db.tl.

@trusted("eng_bk_ent0 is 0 or eng_bulk_begin's ENG_EN-byte block; halts on 0") @span(return, ENG_EN) fn eng_bkep() -> u64 {
    if eng_bk_ent0 == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_bk_ent0;
}

@trusted("eng_bk_ent1 is 0 or eng_bulk_begin's ENG_EN-byte block; halts on 0") @span(return, ENG_EN) fn eng_bkpp() -> u64 {
    if eng_bk_ent1 == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_bk_ent1;
}

@trusted("eng_bk_wk is 0 or eng_bulk_begin's 256-byte block; halts on 0") @span(return, 256) fn eng_bkwp() -> u64 {
    if eng_bk_wk == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_bk_wk;
}

@trusted("eng_bk_last is 0 or eng_bulk_begin's 64-byte block; halts on 0") @span(return, 64) fn eng_bklp() -> u64 {
    if eng_bk_last == 0 {
        eng_halt(ENG_HALT);
    }
    return eng_bk_last;
}

@trusted("kv_xs_init (@legacy kv.tl): the spool starts at device offset off") fn eng_xs_init(off: u64) -> u64 {
    kv_xs_init(off);
    return 0;
}

@trusted("kv_xs_open (@legacy): sorter id over size bytes of eng_bk_mem, eng_bulk_begin's block of eng_bk_memn bytes; halts past it") fn eng_xs_open(id: u64, off: u64, size: u64, kb: u64) -> u64 {
    if off + size > eng_bk_memn {
        eng_halt(ENG_HALT);
    }
    kv_xs_open(id, eng_bk_mem + off, size, kb);
    return 0;
}

@trusted("kv_xs_room (@legacy)") fn eng_xs_room(id: u64, esz: u64) -> u64 {
    return kv_xs_room(id, esz);
}

@trusted("kv_xs_add (@legacy) copies e's kv_esize(e) bytes, checked against ENG_EN; halts otherwise") @span(e, ENG_EN) fn eng_xs_add(id: u64, e: u64) -> u64 {
    if kv_esize(e) > ENG_EN {
        eng_halt(ENG_HALT);
    }
    kv_xs_add(id, e);
    return 0;
}

@trusted("kv_xs_need (@legacy)") fn eng_xs_need(id: u64) -> u64 {
    return kv_xs_need(id);
}

@trusted("kv_xs_spill (@legacy): sorts and writes one run to the spool past kv's disk") fn eng_xs_spill(id: u64) -> u64 {
    kv_xs_spill(id);
    return 0;
}

@trusted("kv_xs_g (@legacy): runs written") fn eng_xs_runs(id: u64) -> u64 {
    return kv_xs_g(id, 5);
}

@trusted("kv_xs_done (@legacy)") fn eng_xs_done(id: u64) -> u64 {
    kv_xs_done(id);
    return 0;
}

@trusted("kv_xs_next (@legacy) copies the next entry, kv_esize bytes checked against ENG_EN, to dst; its size, 0 at the end; halts otherwise") @span(dst, ENG_EN) fn eng_xs_next(id: u64, dst: u64) -> u64 {
    let e = kv_xs_next(id);
    if e == 0 {
        return 0;
    }
    let n = kv_esize(e);
    if n > ENG_EN {
        eng_halt(ENG_HALT);
    }
    sd_copy(dst, e, n);
    return n;
}

@trusted("kv_mkw (@legacy kv.tl) writes round8(n) bytes at d, n <= 64 checked; halts otherwise") @span(d, 64, s, n) fn eng_kvw(d: u64, s: u64, n: u64) -> u64 {
    if n > 64 {
        eng_halt(ENG_HALT);
    }
    kv_mkw(d, s, n);
    return 0;
}

@trusted("kv_bulk_begin (@legacy): checkpoints, then starts a bulk build") fn eng_bk_begin() -> u64 {
    kv_bulk_begin();
    return 0;
}

@trusted("kv_bulk_copy (@legacy): the old tree's table t into the bulk build") fn eng_bk_copy(t: u64) -> u64 {
    kv_bulk_copy(t);
    return 0;
}

@trusted("kv_bulk_adde (@legacy) reads e's kv_esize(e) bytes, checked against ENG_EN; halts otherwise") @span(e, ENG_EN) fn eng_bk_adde(e: u64) -> u64 {
    if kv_esize(e) > ENG_EN {
        eng_halt(ENG_HALT);
    }
    kv_bulk_adde(e);
    return 0;
}

@trusted("kv_bulk_put (@legacy) reads key's klen and val's vlen bytes") @span(key, klen, val, vlen) fn eng_bk_put(table: u64, key: u64, klen: u64, val: u64, vlen: u64) -> u64 {
    kv_bulk_put(table, key, klen, val, vlen);
    return 0;
}

@trusted("kv_bulk_end (@legacy): the root, one superblock, kv_open's rc") fn eng_bk_end() -> u64 {
    return kv_bulk_end();
}

@trusted("td_sb_begin (@legacy trie_db.tl) copies pre's 32 bytes") @span(pre, 32) fn eng_sb_begin(id: u64, tt: u64, pre: u64) -> u64 {
    td_sb_begin(id, tt, pre);
    return 0;
}

@trusted("td_sb_begin (@legacy) without a prefix") fn eng_sb_begin0(id: u64, tt: u64) -> u64 {
    td_sb_begin(id, tt, 0);
    return 0;
}

@trusted("td_sb_add (@legacy) copies k's 32 and v's vl bytes") @span(k, 32, v, vl) fn eng_sb_add(id: u64, k: u64, v: u64, vl: u64) -> u64 {
    td_sb_add(id, k, v, vl);
    return 0;
}

@trusted("td_sb_end (@legacy) writes out's 32 bytes") @span(out, 32) fn eng_sb_end(id: u64, out: u64) -> u64 {
    td_sb_end(id, out);
    return 0;
}

@trusted("td_sb_drain (@legacy): the staged trie nodes into sorters ENG_S3 / ENG_S4; 0, or the sorter + 1 that must spill first") fn eng_sb_drain() -> u64 {
    return td_sb_drain(ENG_S3, ENG_S4);
}

// --- init -------------------------------------------------------------------------

fn eng_init() -> u64 {
    if eng_ready == 1 {
        return 0;
    }
    eng_td_init();
    eng_accts = eng_alloc(ENG_AE * ENG_ACAP);
    eng_slots = eng_alloc(ENG_SE * ENG_SCAP);
    eng_ht = eng_alloc(ENG_HTN);
    eng_ov = eng_alloc(ENG_OVN);
    eng_sov = eng_alloc(ENG_SOVN);
    eng_codes = eng_alloc(ENG_CE * ENG_CCAP);
    eng_cbuf = eng_alloc(ENG_CBUF);
    eng_mbuf = eng_alloc(ENG_MBN);
    eng_proot = eng_alloc(32);
    eng_eroot = eng_alloc(32);
    eng_zero = eng_alloc(64);
    eng_mkey = eng_alloc(32);
    eng_buf = eng_alloc(ENG_BUFN);
    eng_hdr = eng_alloc(512);
    eng_hk = eng_alloc(64);
    eng_key = eng_alloc(128);
    eng_it_key = eng_alloc(64);
    store8(eng_mkeyp() + 31, 1);
    let b = eng_bufp();
    store8(b, 0x80);
    st_keccak256(b, 1, eng_erootp());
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
@total fn eng_config(disk_mib: u64, log_mib: u64) -> u64 {
    if disk_mib != 0 {
        eng_cfg_disk = eng_mul(disk_mib, ENG_MIB);
    }
    if log_mib != 0 {
        eng_cfg_log = eng_mul(log_mib, ENG_MIB);
    }
    return 0;
}

// --- small helpers ------------------------------------------------------------

@total @span(d, n, s, n) fn eng_cp(d: u64, s: u64, n: u64) -> u64 {
    rlp_copy(d, s, n);
    return 0;
}

@total @span(d, n) @pre(n <= 512) fn eng_z(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 512 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

@total @span(p, n) @pre(n <= 512) fn eng_is0(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 512 {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(a, n, b, n) @pre(n <= 64) fn eng_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @pre(n <= 2048) fn eng_r8(n: u64) -> u64 {
    return ((n + 7) / 8) * 8;
}

// The 8-byte big-endian encoding of v at p.
@total @span(p, 8) fn eng_wbe8(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

@total @span(p, 8) fn eng_rbe8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// Room for b more batch bytes (each kv_stage needs ENG_REC of slack):
// kv_batch_len + b + 2 * ENG_REC <= kv_batch_cap.
fn eng_fits(b: u64) -> u64 {
    let l = kv_batch_len;
    let c = kv_batch_cap;
    if l > c {
        return 0;
    }
    let room = c - l;
    if b > room {
        return 0;
    }
    room = room - b;
    if 2 * ENG_REC > room {
        return 0;
    }
    return 1;
}

// --- header -------------------------------------------------------------------

// The checksum of the header's first five words (magic, version, disk, log,
// flags), stored as its sixth.
@span(h, 48) fn eng_hsum(h: u64) -> u64 {
    let s = 0x6A09E667F3BCC909;
    let i = 0;
    while i < 40 fuel 8 {
        s = eng_mix(s ^ load64(h + i));
        i = i + 8;
    }
    return s;
}

fn eng_hwrite(disk: u64, log: u64, flags: u64) -> u64 {
    let h = eng_hdrp();
    eng_z(h, 512);
    store64(h, ENG_MAGIC);
    store64(h + 8, ENG_VER);
    store64(h + 16, disk);
    store64(h + 24, log);
    store64(h + 32, flags);
    store64(h + 40, eng_hsum(h));
    eng_sd_write(ENG_HDR, h, 512);
    eng_hdisk = disk;
    eng_hlog = log;
    eng_hflags = flags;
    return 0;
}

// 0 valid, 1 blank (all zero), 2 bad checksum, 7 not an engine header.
fn eng_hread() -> u64 {
    let h = eng_hdrp();
    eng_sd_read(ENG_HDR, h, 512);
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
        let pool = eng_mul(ram_mib, 128);
        if pool < 256 {
            pool = 256;
        }
        eng_kv_config(disk, log, pool, eng_cfg_dirty, eng_cfg_defer, eng_cfg_pf);
        return 0;
    }
    if kv_disk != disk || kv_log_size != log {
        return 11;
    }
    return 0;
}

fn eng_kv_open() -> u64 {
    eng_td_begin();
    let rc = eng_kv_open1();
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
    let ht = eng_htp();
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        // A_HTI holds the masked probe index eng_touch stored
        store64(ht + 8 * (load64(eng_ae(i) + A_HTI) & (ENG_HCAP - 1)), 0);
        i = i + 1;
    }
    eng_na = 0;
    eng_ns = 0;
    eng_nc = 0;
    eng_cused = 0;
    eng_mpend = 0;
    eng_clean = 0;
    eng_td_begin();
    return 0;
}

// Load account entry a's committed record (table 1), or mark it absent.
@span(a, ENG_AE) fn eng_load_acct(a: u64) -> u64 {
    let b = eng_bufp();
    let r = 0;
    if ly_nl > 0 {
        // staging sits on the newest block layer
        r = ly_get(ly_tip(), 1, a + A_HK, 32, b);
    } else {
        r = eng_kv_get(1, a + A_HK, 32, b);
    }
    eng_z(a + A_NONCE, A_HEAD - A_NONCE);
    store64(a + A_HEAD, 0);
    store64(a + A_TAIL, 0);
    store64(a + A_CNT, 0);
    store64(a + A_WIPED, 0);
    if r == 0 {
        store64(a + A_EXISTS, 0);
        store64(a + A_WAS, 0);
        eng_cp(a + A_SROOT, eng_erootp(), 32);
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

// The staged entry of addr (created on first touch): its index + 1 (the
// entry is eng_ae(index)); 0 when full.
@span(addr, 20) fn eng_touch(addr: u64) -> u64 {
    let hk = eng_hkp();
    let ht = eng_htp();
    st_keccak256(addr, 20, hk);
    let j = load64(hk) & (ENG_HCAP - 1);
    // linear probing over ENG_HCAP slots, at most ENG_ACAP of them used:
    // an empty slot always comes within ENG_HCAP probes
    let p = 0;
    while p < ENG_HCAP fuel ENG_HCAP {
        let v = load64(ht + 8 * j);
        if v == 0 {
            break;
        }
        let e = eng_ae(v - 1);
        if eng_eq(e + A_HK, hk, 32) == 1 {
            return v;
        }
        j = (j + 1) & (ENG_HCAP - 1);
        p = p + 1;
    }
    if p == ENG_HCAP {
        eng_halt(ENG_HALT);
        return 0;
    }
    if eng_na == ENG_ACAP {
        return 0;
    }
    let a = eng_ae(eng_na);
    eng_na = eng_na + 1;
    let t = eng_na;
    store64(ht + 8 * j, t);
    store64(a + A_HTI, j);
    eng_cp(a + A_HK, hk, 32);
    eng_cp(a + A_ADDR, addr, 20);
    eng_load_acct(a);
    return t;
}

@total fn eng_staged_ok() -> u64 {
    if eng_isopen == 0 || eng_bulk == 1 {
        return 12;
    }
    return 0;
}

// a's code hash: cc's 32 bytes, or zero when cc is 0 (no code hash).
@trusted("cc is 0 or a caller's 32-byte code hash (eng_put_account's contract)") @span(a, ENG_AE) fn eng_set_cc(a: u64, cc: u64) -> u64 {
    if cc == 0 {
        eng_z(a + A_CC, 32);
    } else {
        eng_cp(a + A_CC, cc, 32);
    }
    return 0;
}

@span(addr, 20, bal, 32, ch, 32) fn eng_put_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let t = eng_touch(addr);
    if t == 0 {
        return 9;
    }
    let a = eng_ae(t - 1);
    store64(a + A_EXISTS, 1);
    store64(a + A_NONCE, nonce);
    eng_cp(a + A_BAL, bal, 32);
    eng_cp(a + A_CH, ch, 32);
    eng_set_cc(a, cc);
    eng_clean = 0;
    return 0;
}

@span(addr, 20, slot, 32, val, 32) fn eng_put_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let t = eng_touch(addr);
    if t == 0 {
        return 9;
    }
    let a = eng_ae(t - 1);
    if eng_ns >= ENG_SCAP {
        return 9;
    }
    let s = eng_se(eng_ns);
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
    let tl = load64(a + A_TAIL);
    if tl == 0 {
        store64(a + A_HEAD, eng_ns);
    } else {
        store64(eng_se(tl - 1) + S_NEXT, eng_ns);
    }
    store64(a + A_TAIL, eng_ns);
    let cnt = load64(a + A_CNT);
    store64(a + A_CNT, eng_add(cnt, 1));
    eng_clean = 0;
    return 0;
}

@span(addr, 20) fn eng_del_account(addr: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    let t = eng_touch(addr);
    if t == 0 {
        return 9;
    }
    let a = eng_ae(t - 1);
    eng_z(a + A_NONCE, A_HEAD - A_NONCE);
    eng_cp(a + A_SROOT, eng_erootp(), 32);
    store64(a + A_EXISTS, 0);
    store64(a + A_WIPED, 1);
    store64(a + A_HEAD, 0);
    store64(a + A_TAIL, 0);
    store64(a + A_CNT, 0);
    eng_clean = 0;
    return 0;
}

@span(hash, 32, p, len) fn eng_put_code(hash: u64, p: u64, len: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    // eng_cused + len > ENG_CBUF, without the sum's overflow (eng_cused
    // never passes ENG_CBUF)
    let used = eng_cused;
    if eng_nc == ENG_CCAP || used > ENG_CBUF || len > ENG_CBUF - used {
        return 9;
    }
    let c = eng_ce(eng_nc);
    eng_nc = eng_nc + 1;
    let cb = eng_cbufp();
    let d = eng_sub(cb, ENG_CBUF, used, len);
    eng_cp(c, hash, 32);
    store64(c + 32, d);
    store64(c + 40, len);
    eng_cp(d, p, len);
    eng_cused = used + len;
    return 0;
}

@span(p, len) fn eng_set_meta(p: u64, len: u64) -> u64 {
    if eng_isopen == 0 {
        return 12;
    }
    if len > ENG_MMAX {
        return 9;
    }
    let mb = eng_mbufp();
    store64(mb, len);
    eng_cp(mb + 8, p, len);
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
@span(a, ENG_AE) fn eng_leaf(a: u64) -> u64 {
    let b = eng_bufp();
    let pay = b + 512;
    let nb = b + 1024;
    eng_wbe8(nb, load64(a + A_NONCE));
    let o = 0;
    o = o + rlp_put_uint_be_s(pay, 512, o, nb, 8);
    o = o + rlp_put_uint_be_s(pay, 512, o, a + A_BAL, 32);
    o = o + rlp_put_bytes_s(pay, 512, o, a + A_SROOT, 32);
    o = o + rlp_put_bytes_s(pay, 512, o, a + A_CH, 32);
    // the four items take at most 9 + 33 + 33 + 33 bytes
    if o > 512 - 34 {
        eng_halt(ENG_HALT);
        return 0;
    }
    if eng_is0(a + A_CC, 32) == 0 {
        store8(pay + o, 0xa1);
        store8(pay + o + 1, 0);
        eng_cp(pay + o + 2, a + A_CC, 32);
        o = o + 34;
    }
    store64(a + A_VLEN, eng_wrap(a + A_ENC, pay, o));
    store64(a + A_VADDR, a + A_ENC);
    return 0;
}

// Account a's table-1 record into dst; its length (104, or 136 with a code
// hash).
@total @span(a, ENG_AE, dst, 136) fn eng_arec(a: u64, dst: u64) -> u64 {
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

// The index of the slot entry at address e (eng_sov holds only eng_se
// entries): halts unless e is one.
fn eng_se_idx(e: u64) -> u64 {
    let base = eng_se(0);
    if e < base || (e - base) % ENG_SE != 0 {
        eng_halt(ENG_HALT);
        return 0;
    }
    return (e - base) / ENG_SE;
}

// Storage root of staged account a over its slot list.
@span(a, ENG_AE) fn eng_sroot(a: u64) -> u64 {
    let sov = eng_sovp();
    let n = 0;
    let k = load64(a + A_HEAD);
    // the list holds at most eng_ns <= ENG_SCAP entries
    while k != 0 && n < ENG_SCAP fuel ENG_SCAP {
        let s = eng_se(k - 1);
        store64(sov + 8 * n, s);
        n = n + 1;
        k = load64(s + S_NEXT);
    }
    if k != 0 {
        eng_halt(ENG_HALT);
        return 0;
    }
    n = eng_td_sort(sov, n);
    if n > ENG_SCAP {
        eng_halt(ENG_HALT);
        return 0;
    }
    let w = load64(a + A_WIPED);
    if w == 1 {
        // a wiped trie starts empty: drop deletes (after td_sort's
        // last-write-wins dedup)
        let m = 0;
        let i = 0;
        while i < n fuel ENG_SCAP {
            let e = load64(sov + 8 * i);
            let se = eng_se(eng_se_idx(e));
            if load64(se + S_VLEN) != 0 {
                if m >= ENG_SCAP {
                    eng_halt(ENG_HALT);
                    return 0;
                }
                store64(sov + 8 * m, e);
                m = m + 1;
            }
            i = i + 1;
        }
        n = m;
    }
    if eng_canary == 2 {
        w = 0;
    }
    eng_td_root(4, 2, a + A_HK, sov, n, w, a + A_SROOT);
    return 0;
}

// The staged root over the newest layer's view (the committed state with
// no layers).
fn eng_compute() -> u64 {
    ly_vb = ly_tip();
    ly_von = 1;
    let rc = eng_compute0();
    ly_von = 0;
    return rc;
}

fn eng_compute0() -> u64 {
    eng_td_begin();
    let ov = eng_ovp();
    let i = 0;
    let n = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_ae(i);
        let skip = 0;
        if load64(a + A_EXISTS) == 0 {
            if load64(a + A_CNT) != 0 {
                return 8;
            }
            // absent before and after (A_WAS 0): no trie change
            // (td_trie_root's deletes are for stored keys)
            if load64(a + A_WAS) == 0 {
                skip = 1;
            }
            store64(a + A_VLEN, 0);
            store64(a + A_VADDR, a + A_ENC);
        } else {
            if load64(a + A_WIPED) == 1 || load64(a + A_CNT) != 0 {
                eng_sroot(a);
            }
            eng_leaf(a);
        }
        if skip == 0 {
            if n >= ENG_ACAP {
                eng_halt(ENG_HALT);
                return 0;
            }
            store64(ov + 8 * n, a);
            n = n + 1;
        }
        i = i + 1;
    }
    n = eng_td_sort(ov, n);
    if n > ENG_ACAP {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_td_root(3, 1, 0, ov, n, 0, eng_prootp());
    eng_clean = 1;
    return 0;
}

@span(out, 32) fn eng_root_pending(out: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if eng_na == 0 {
        if ly_nl > 0 {
            ly_tip_root(out);
        } else {
            eng_root(out);
        }
        return 0;
    }
    if eng_clean == 0 {
        let rc = eng_compute();
        if rc != 0 {
            return rc;
        }
    }
    eng_cp(out, eng_prootp(), 32);
    return 0;
}

// --- commit ---------------------------------------------------------------------

// Entries under the 32-byte prefix hk in table t.
@span(hk, 32) fn eng_count(t: u64, hk: u64) -> u64 {
    let key = eng_keyp();
    eng_z(key, 64);
    eng_cp(key, hk, 32);
    let n = 0;
    let ok = eng_kv_seek(t, key, 32);
    while ok == 1 && n < ENG_FUEL fuel ENG_FUEL {
        eng_kv_ckey(key + 64);
        if eng_eq(key + 64, hk, 32) == 0 {
            break;
        }
        n = n + 1;
        ok = eng_kv_next();
    }
    if ok == 1 && n == ENG_FUEL {
        eng_halt(ENG_HALT);
        return 0;
    }
    return n;
}

// The key of chunk i of the code with hash ch: keccak256(ch ++ be64(i)),
// into dst.
@span(ch, 32, dst, 32) fn eng_ckey(ch: u64, i: u64, dst: u64) -> u64 {
    let k = eng_bufp() + 2048;
    eng_cp(k, ch, 32);
    eng_wbe8(k + 32, i);
    st_keccak256(k, 40, dst);
    return 0;
}

// Batch bytes of a code of len bytes: its head record (8-byte length and
// the first 120 bytes) and one record per KV_VMAX-byte chunk after them.
@total fn eng_code_bytes(len: u64) -> u64 {
    if len > ENG_LMAX {
        eng_halt(ENG_HALT);
        return 0;
    }
    let n0 = 120;
    if len < 120 {
        n0 = len;
    }
    let b = 8 + 32 + eng_r8(8 + n0);
    if len > 120 {
        let rest = len - 120;
        b = b + (rest / KV_VMAX) * (8 + 32 + KV_VMAX);
        let t = rest % KV_VMAX;
        if t != 0 {
            b = b + 8 + 32 + eng_r8(t);
        }
    }
    return b;
}

// Chunks after a code's first 120 bytes, KV_VMAX bytes each (the last one
// shorter).
@total fn eng_nchunks(len: u64) -> u64 {
    if len > ENG_LMAX {
        eng_halt(ENG_HALT);
        return 0;
    }
    if len <= 120 {
        return 0;
    }
    return (len - 120 + KV_VMAX - 1) / KV_VMAX;
}

@span(ch, 32, c, len) fn eng_stage_code(ch: u64, c: u64, len: u64) -> u64 {
    let nch = eng_nchunks(len);
    let b = eng_bufp() + 2560;
    store64(b, len);
    let n0 = 120;
    if len < 120 {
        n0 = len;
    }
    eng_cpo(b, 2560, 8, c, len, 0, n0);
    eng_kv_put(5, ch, 32, b, 8 + n0);
    let key = eng_bufp() + 2112;
    let i = 1;
    while i <= nch fuel ENG_CHFUEL {
        let off = 120 + (i - 1) * KV_VMAX;
        if off >= len {
            eng_halt(ENG_HALT);
            return 0;
        }
        let n = KV_VMAX;
        if len - off < KV_VMAX {
            n = len - off;
        }
        eng_ckey(ch, i, key);
        eng_kv_puto(6, key, 32, c, len, off, n);
        i = i + 1;
    }
    return 0;
}

@span(root, 32) fn eng_stage_meta(block: u64, root: u64) -> u64 {
    let mb = eng_bufp() + 3584;
    store64(mb, block);
    eng_cp(mb + 8, root, 32);
    eng_kv_put(9, eng_zerop(), 32, mb, 40);
    let ml = eng_mlen;
    if eng_mpend == 1 && ml <= ENG_MMAX {
        eng_kv_put(9, eng_mkeyp(), 32, eng_mbufp(), 8 + ml);
        eng_mpend = 0;
    }
    return 0;
}

fn eng_commit(block: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if ly_nl > 0 {
        let ix = ly_index(block);
        if ix == 0 {
            if block <= ly_tip() {
                return 13;
            }
            let rc = eng_stage_end(block);
            if rc != 0 {
                return rc;
            }
            ix = ly_nl;
        }
        return eng_commit_layers(ix, block);
    }
    return eng_commit0(block);
}

// The staged batch committed as block (no layers): v0's commit.
fn eng_commit0(block: u64) -> u64 {
    if eng_clean == 0 {
        if eng_na == 0 {
            eng_root(eng_prootp());
            eng_td_begin();
        } else {
            let rc = eng_compute();
            if rc != 0 {
                return rc;
            }
        }
    }
    // the batch's size, bounded from above, before anything is staged
    let est = eng_add(eng_add(td_pl, td_dl), 8 + 32 + 40 + 8 + 32 + 8 + ENG_MMAX);
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        let a = eng_ae(i);
        est = eng_add(est, 8 + 32 + 136 + 8 + 32 + 24);
        if load64(a + A_WIPED) == 1 {
            est = eng_add(est, eng_mul(72, eng_add(eng_count(2, a + A_HK), eng_count(4, a + A_HK))));
        }
        est = eng_add(est, eng_mul(load64(a + A_CNT), 104 + 72));
        i = i + 1;
    }
    i = 0;
    while i < eng_nc fuel ENG_FUEL {
        est = eng_add(est, eng_code_bytes(load64(eng_ce(i) + 40)));
        i = i + 1;
    }
    if eng_fits(est) == 0 {
        return 10;
    }
    eng_stage_recs(0);
    eng_stage_meta(block, eng_prootp());
    eng_kv_commit(block);
    eng_n_commits = wadd(eng_n_commits, 1);
    eng_reset();
    return 0;
}

// The staged batch's records, in commit order: wipes, accounts and
// preimages, slots, td_stage's trie nodes, codes. layer 0: into kv's batch
// (td_wipe stages the wiped accounts' deletes); layer 1 (eng_stage_end,
// ly_won on): into the newest block layer, a wipe as one marker.
fn eng_stage_recs(layer: u64) -> u64 {
    let i = 0;
    while i < eng_na fuel ENG_FUEL {
        let aw = eng_ae(i);
        if load64(aw + A_WIPED) == 1 && eng_canary != 1 {
            if layer == 1 {
                ly_wipe(aw + A_HK);
            } else {
                eng_td_wipe(aw + A_HK);
            }
            eng_n_wiped = wadd(eng_n_wiped, 1);
        }
        i = i + 1;
    }
    let b = eng_bufp();
    let k = b + 3072;
    let vb = eng_sub(b, ENG_BUFN, 4096, KV_VMAX);
    i = 0;
    while i < eng_na fuel ENG_FUEL {
        let ac = eng_ae(i);
        if load64(ac + A_EXISTS) == 0 {
            eng_kv_del(1, ac + A_HK, 32);
        } else {
            let rl = eng_arec(ac, b + 256);
            eng_kv_put(1, ac + A_HK, 32, b + 256, rl);
            // A preimage is keccak(x) -> x, put with every account and slot
            // record and never deleted: a record stored before this batch
            // (A_WAS, or the slot's table-2 entry in the view this batch
            // stages over) already has it, so putting it again would write
            // the same bytes and only dirty a Preimages leaf.
            if load64(ac + A_WAS) == 0 {
                eng_kv_put(7, ac + A_HK, 32, ac + A_ADDR, 20);
            }
            eng_cp(k, ac + A_HK, 32);
            let j = load64(ac + A_HEAD);
            let cnt = 0;
            while j != 0 && cnt < ENG_SCAP fuel ENG_SCAP {
                let s = eng_se(j - 1);
                eng_cp(k + 32, s + S_HS, 32);
                if load64(s + S_VLEN) == 0 {
                    eng_kv_del(2, k, 64);
                } else {
                    let had = 0;
                    if load64(ac + A_WAS) == 1 {
                        had = eng_vget(2, k, 64, vb);
                        if eng_canary == 8 {
                            // canary: every slot of a stored account taken
                            // for stored, so a new slot gets no preimage
                            had = 1;
                        }
                    }
                    eng_kv_put(2, k, 64, s + S_VAL, 32);
                    if had == 0 {
                        eng_kv_put(7, s + S_HS, 32, s + S_RAW, 32);
                    }
                }
                j = load64(s + S_NEXT);
                cnt = cnt + 1;
            }
            if j != 0 {
                eng_halt(ENG_HALT);
                return 0;
            }
        }
        i = i + 1;
    }
    eng_td_stage();
    let cb = eng_cbufp();
    i = 0;
    while i < eng_nc fuel ENG_FUEL {
        let ce = eng_ce(i);
        // eng_put_code stored the code's address in eng_cbuf and its length
        let p = load64(ce + 32);
        let len = load64(ce + 40);
        if p < cb {
            eng_halt(ENG_HALT);
            return 0;
        }
        let code = eng_sub(cb, ENG_CBUF, p - cb, len);
        eng_stage_code(ce, code, len);
        i = i + 1;
    }
    return 0;
}

// --- block layers (eng_layers.tl) ----------------------------------------------

// Freeze the staged batch as layer block (see the API above).
fn eng_stage_end(block: u64) -> u64 {
    if eng_staged_ok() != 0 {
        return 12;
    }
    if ly_nl > 0 {
        if block <= ly_tip() {
            return 13;
        }
    } else {
        let cb = eng_block();
        if block <= cb && cb != 0 {
            return 13;
        }
    }
    if ly_nl >= LY_LMAX {
        return 9;
    }
    if eng_clean == 0 || eng_na == 0 {
        if eng_na == 0 {
            if ly_nl > 0 {
                ly_tip_root(eng_prootp());
            } else {
                eng_root(eng_prootp());
            }
            eng_td_begin();
        } else {
            let rc = eng_compute();
            if rc != 0 {
                return rc;
            }
        }
    }
    ly_push(block, eng_prootp());
    ly_oom = 0;
    ly_won = 1;
    eng_stage_recs(1);
    // a pending eng_set_meta belongs to this block: it lands with the
    // commit of this layer, and a drop of it drops it
    let ml = eng_mlen;
    if eng_mpend == 1 && ml <= ENG_MMAX {
        eng_kv_put(9, eng_mkeyp(), 32, eng_mbufp(), 8 + ml);
    }
    ly_won = 0;
    if ly_oom == 1 {
        ly_drop_top();
        ly_oom = 0;
        // td_stage consumed its node lists: recompute on the next try
        eng_clean = 0;
        return 9;
    }
    eng_reset();
    return 0;
}

// Commit the oldest m layers (blocks <= k, the newest of them k) in one
// kv_commit: per key its newest version <= k, after one td_wipe per account
// wiped in them (kv applies a batch in order).
fn eng_commit_layers(m: u64, k: u64) -> u64 {
    if m == 0 || m > ly_nl {
        eng_halt(ENG_HALT);
        return 0;
    }
    ly_von = 0;
    ly_won = 0;
    ly_collect(m);
    let key = eng_keyp();
    let est = 8 + 32 + 40 + 8 + 32 + 8 + ENG_MMAX;
    let n = ly_wl;
    let lc1 = 0;
    while n != 0 && lc1 < ENG_FUEL fuel ENG_FUEL {
        lc1 = lc1 + 1;
        let np1 = ly_nd(n);
        let t1 = load64(np1);
        if t1 == 0 {
            if ly_vis(n, k, 0) != 0 {
                eng_cp(key, np1 + 16, 32);
                est = eng_add(est, eng_mul(72, eng_add(eng_count(2, key), eng_count(4, key))));
            }
        } else {
            // kv_rec's size: 8 + the key and the value rounded up to words
            let kb = load64(np1 + 8);
            let vb = 0;
            let rv = ly_vis(n, k, 0);
            if rv != 0 {
                vb = load64(ly_vr(rv) + 8);
            }
            if kb > 64 || vb > KV_VMAX {
                eng_halt(ENG_HALT);
                return 0;
            }
            est = eng_add(est, 8 + (kb + 7) / 8 * 8 + (vb + 7) / 8 * 8);
        }
        n = load64(np1 + 232);
    }
    if eng_fits(est) == 0 {
        ly_wl = 0;
        return 10;
    }
    n = ly_wl;
    let lc2 = 0;
    while n != 0 && lc2 < ENG_FUEL fuel ENG_FUEL {
        lc2 = lc2 + 1;
        let np2 = ly_nd(n);
        if load64(np2) == 0 && ly_vis(n, k, 0) != 0 {
            eng_cp(key, np2 + 16, 32);
            eng_td_wipe(key);
        }
        n = load64(np2 + 232);
    }
    n = ly_wl;
    let lc3 = 0;
    while n != 0 && lc3 < ENG_FUEL fuel ENG_FUEL {
        lc3 = lc3 + 1;
        let np3 = ly_nd(n);
        let t2 = load64(np3);
        let kl = load64(np3 + 8);
        if kl > 64 {
            eng_halt(ENG_HALT);
            return 0;
        }
        if t2 != 0 {
            let w = 0;
            if ly_stor(t2, kl) == 1 {
                w = ly_wipe_at(np3 + 16, k);
            }
            let r = ly_vis(n, k, w);
            if r != 0 {
                let rp = ly_vr(r);
                eng_cp(key, np3 + 16, 64);
                if load64(rp + 40) == LY_DEL {
                    eng_kv_del(t2, key, kl);
                } else {
                    let vl = load64(rp + 8);
                    if vl > KV_VMAX {
                        eng_halt(ENG_HALT);
                        return 0;
                    }
                    eng_kv_put(t2, key, kl, ly_at(wadd(r, LY_VH), vl), vl);
                }
            }
        }
        n = load64(np3 + 232);
    }
    let root = eng_bufp() + 3840;
    ly_root(m - 1, root);
    // the layers carry their own meta records; the open batch's stays
    // pending
    let mp = eng_mpend;
    eng_mpend = 0;
    eng_stage_meta(k, root);
    eng_mpend = mp;
    eng_kv_commit(k);
    eng_n_commits = wadd(eng_n_commits, 1);
    ly_prune(m, k);
    return 0;
}

@span(out, 32) fn eng_root_at(block: u64, out: u64) -> u64 {
    let ix = ly_index(block);
    if ix != 0 {
        ly_root(ix - 1, out);
        return 1;
    }
    if eng_isopen == 1 && block == eng_block() {
        eng_root(out);
        return 1;
    }
    return 0;
}

@span(addr, 20, dst, 136) fn eng_account_at(block: u64, addr: u64, dst: u64) -> u64 {
    ly_vb = block;
    ly_von = 1;
    let r = eng_acct_rd(addr, dst);
    ly_von = 0;
    return r;
}

@span(addr, 20, slot, 32, out, 32) fn eng_slot_at(block: u64, addr: u64, slot: u64, out: u64) -> u64 {
    ly_vb = block;
    ly_von = 1;
    let r = eng_slot_rd(addr, slot, out);
    ly_von = 0;
    return r;
}

@span(hash, 32, dst, cap) fn eng_code_at(block: u64, hash: u64, dst: u64, cap: u64) -> u64 {
    ly_vb = block;
    ly_von = 1;
    let r = eng_code_rd(hash, dst, cap);
    ly_von = 0;
    return r;
}

var eng_hsb: [u8; 136];

@span(addr, 20) fn eng_has_slots(addr: u64) -> u64 {
    let d = bufaddr(eng_hsb);
    if eng_account(addr, d) == 0 {
        return 0;
    }
    if eng_eq(d + 72, eng_erootp(), 32) == 1 {
        return 0;
    }
    return 1;
}

@span(addr, 20) fn eng_has_slots_at(block: u64, addr: u64) -> u64 {
    let d = bufaddr(eng_hsb);
    if eng_account_at(block, addr, d) == 0 {
        return 0;
    }
    if eng_eq(d + 72, eng_erootp(), 32) == 1 {
        return 0;
    }
    return 1;
}

fn eng_drop_after(block: u64) -> u64 {
    let dropped = 0;
    let lc4 = 0;
    while ly_nl > 0 && ly_tip() > block && lc4 < LY_LMAX fuel LY_LMAX {
        lc4 = lc4 + 1;
        ly_drop_top();
        dropped = 1;
    }
    if dropped == 1 && eng_isopen == 1 && eng_bulk == 0 {
        eng_reset();
    }
    return 0;
}

fn eng_layers() -> u64 {
    return ly_nl;
}

fn eng_layer_tip() -> u64 {
    return ly_tip();
}

@total fn eng_config_layers(mib: u64) -> u64 {
    ly_cfg = mib;
    return 0;
}

// --- reads ------------------------------------------------------------------------

@span(out, 32) fn eng_root(out: u64) -> u64 {
    let b = eng_bufp() + 3584;
    if eng_kv_get(9, eng_zerop(), 32, b) == 41 {
        eng_cp(out, b + 8, 32);
        return 0;
    }
    eng_cp(out, eng_erootp(), 32);
    return 0;
}

fn eng_block() -> u64 {
    let b = eng_bufp() + 3584;
    if eng_kv_get(9, eng_zerop(), 32, b) == 41 {
        return load64(b);
    }
    return 0;
}

// The meta bytes (eng_set_meta) into dst, which holds ENG_MMAX bytes; their
// length.
@span(dst, ENG_MMAX) fn eng_meta(dst: u64) -> u64 {
    let b = eng_bufp() + 3072;
    let r = eng_kv_get(9, eng_mkeyp(), 32, b);
    if r < 9 {
        return 0;
    }
    let n = load64(b);
    // eng_set_meta and eng_bulk_finish store at most ENG_MMAX
    if n > ENG_MMAX {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_cp(dst, b + 8, n);
    return n;
}

// The committed account of addr in dst (nonce word, balance, code hash,
// storage root, code-hash-or-zero: 136 bytes); 1, or 0 when absent.
@span(addr, 20, dst, 136) fn eng_account(addr: u64, dst: u64) -> u64 {
    ly_von = 0;
    return eng_acct_rd(addr, dst);
}

// eng_account's read, through the layers' view when ly_von is on.
@span(addr, 20, dst, 136) fn eng_acct_rd(addr: u64, dst: u64) -> u64 {
    let hk = eng_hkp();
    st_keccak256(addr, 20, hk);
    let b = eng_bufp();
    let r = eng_vget(1, hk, 32, b);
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

@span(addr, 20, slot, 32, out, 32) fn eng_slot(addr: u64, slot: u64, out: u64) -> u64 {
    ly_von = 0;
    return eng_slot_rd(addr, slot, out);
}

@span(addr, 20, slot, 32, out, 32) fn eng_slot_rd(addr: u64, slot: u64, out: u64) -> u64 {
    let k = eng_keyp();
    st_keccak256(addr, 20, k);
    st_keccak256(slot, 32, k + 32);
    let b = eng_bufp();
    if eng_vget(2, k, 64, b) == 33 {
        eng_cp(out, b, 32);
        return 1;
    }
    eng_z(out, 32);
    return 0;
}

// The code with hash into dst[0..cap): len + 1, or 0 when absent (or a
// chunk is missing); len + 1 with nothing copied when len > cap.
@span(hash, 32, dst, cap) fn eng_code(hash: u64, dst: u64, cap: u64) -> u64 {
    ly_von = 0;
    return eng_code_rd(hash, dst, cap);
}

@span(hash, 32, dst, cap) fn eng_code_rd(hash: u64, dst: u64, cap: u64) -> u64 {
    let b = eng_bufp() + 2560;
    if eng_vget(5, hash, 32, b) == 0 {
        return 0;
    }
    let len = load64(b);
    if len > cap {
        return eng_add(len, 1);
    }
    let nch = eng_nchunks(len);
    let n0 = 120;
    if len < 120 {
        n0 = len;
    }
    eng_cpo(dst, cap, 0, b + 8, 2552, 0, n0);
    let key = eng_bufp() + 2112;
    // each chunk is read here, then copied to dst
    let v = eng_bufp() + 3072;
    let i = 1;
    while i <= nch fuel ENG_CHFUEL {
        let off = 120 + (i - 1) * KV_VMAX;
        if off >= len {
            eng_halt(ENG_HALT);
            return 0;
        }
        let n = KV_VMAX;
        if len - off < KV_VMAX {
            n = len - off;
        }
        eng_ckey(hash, i, key);
        if eng_vget(6, key, 32, v) != n + 1 {
            return 0;
        }
        eng_cpo(dst, cap, off, v, KV_VMAX, 0, n);
        i = i + 1;
    }
    return len + 1;
}

@span(addr, 20) fn eng_slots_iter(addr: u64) -> u64 {
    let ik = eng_itkp();
    st_keccak256(addr, 20, ik);
    eng_z(ik + 32, 32);
    eng_it_on = 1;
    eng_it_first = 1;
    return 0;
}

// Next slot of the eng_slots_iter account: raw key and value; 1, or 0 at
// the end. Seeks again each call (other reads may run in between).
@span(kout, 32, vout, 32) fn eng_next(kout: u64, vout: u64) -> u64 {
    if eng_rd == 0 {
        return eng_next1(kout, vout);
    }
    // a reader: a step that crossed a moved page runs again from the same
    // position after the refresh (each step seeks again anyway)
    let ik = eng_itkp();
    let on = eng_it_on;
    let first = eng_it_first;
    eng_cp(bufaddr(eng_rd_sv), ik, 64);
    let t = 0;
    while t <= ENG_RD_TRIES fuel ENG_RD_FUEL {
        let r = eng_next1(kout, vout);
        if eng_kv_bad() == 0 {
            return r;
        }
        eng_cp(ik, bufaddr(eng_rd_sv), 64);
        eng_it_on = on;
        eng_it_first = first;
        eng_rd_again(t);
        t = t + 1;
    }
    return 0;
}

@span(kout, 32, vout, 32) fn eng_next1(kout: u64, vout: u64) -> u64 {
    if eng_it_on == 0 {
        return 0;
    }
    let ik = eng_itkp();
    let ok = eng_kv_seek(2, ik, 64);
    let k = eng_keyp() + 64;
    if ok == 1 && eng_it_first == 0 {
        eng_kv_ckey(k);
        if eng_eq(k, ik, 64) == 1 {
            ok = eng_kv_next();
        }
    }
    if ok == 1 {
        eng_kv_ckey(k);
        if eng_eq(k, ik, 32) == 0 {
            ok = 0;
        }
    }
    if ok == 0 {
        eng_it_on = 0;
        return 0;
    }
    eng_kv_cval(vout, 32);
    eng_cp(ik + 32, k + 32, 32);
    eng_it_first = 0;
    let p = eng_bufp() + 1536;
    if eng_kv_get(7, k + 32, 32, p) != 33 {
        eng_z(kout, 32);
        return 1;
    }
    eng_cp(kout, p, 32);
    return 1;
}

fn eng_accounts_iter() -> u64 {
    eng_init();
    if eng_ai_key == 0 {
        eng_ai_key = eng_alloc(64);
    }
    eng_z(eng_aikp(), 32);
    eng_ai_on = 1;
    eng_ai_first = 1;
    return 0;
}

// Next account in hashed-address order: its address (Preimages) and its
// record in eng_account's layout; 1, or 0 at the end. Seeks again each call.
@span(aout, 20, dst, 136) fn eng_next_account(aout: u64, dst: u64) -> u64 {
    if eng_ai_on == 0 {
        return 0;
    }
    let ak = eng_aikp();
    let k = eng_keyp() + 64;
    let ok = eng_kv_seek(1, ak, 32);
    if ok == 1 && eng_ai_first == 0 {
        eng_kv_ckey(k);
        if eng_eq(k, ak, 32) == 1 {
            ok = eng_kv_next();
        }
    }
    if ok == 0 {
        eng_ai_on = 0;
        return 0;
    }
    eng_kv_ckey(k);
    let b = eng_bufp() + 1024;
    let r = eng_kv_cval(b, KV_VMAX);
    eng_cp(ak, k, 32);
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
    let p = eng_bufp() + 1536;
    if eng_kv_get(7, k, 32, p) != 21 {
        eng_z(aout, 20);
    } else {
        eng_cp(aout, p, 20);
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
        if eng_kv_get(9, eng_zerop(), 32, eng_bufp()) != 41 {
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
    ly_init(ram_mib);
    ly_reset();
    return 0;
}

fn eng_close() -> u64 {
    if eng_isopen == 0 {
        return 0;
    }
    if eng_bulk == 0 {
        eng_reset();
        eng_kv_ckpt();
    }
    ly_reset();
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
    ly_reset();
    eng_isopen = 0;
    eng_bulk = 0;
    return 0;
}

// kv pool size (MiB) for eng_bulk_begin (eng_open takes its own).
@total fn eng_config_ram(mib: u64) -> u64 {
    eng_cfg_ram = mib;
    return 0;
}

// kv's dirty-page budget for the process's kv geometry (eng_open; before
// the first one): a commit that leaves more dirty pages checkpoints. 0
// keeps kv's default, half the pool (the import's).
@total fn eng_config_dirty(pages: u64) -> u64 {
    eng_cfg_dirty = pages;
    return 0;
}

// Budget checkpoints left in flight until the next commit (kv.tl's
// kv_defer_on), for the next kv geometry: the node's.
@total fn eng_config_defer(on: u64) -> u64 {
    eng_cfg_defer = on;
    return 0;
}

// The tables (bit t: table t) whose records kv_commit starts reading
// before it writes the log (kv_pf), for the next kv geometry: the node's
// Preimages (7), keyed by hashes, so a block's new slots land on leaves no
// read before the commit touched.
@total fn eng_config_prefetch(tables: u64) -> u64 {
    eng_cfg_pf = tables;
    return 0;
}

// --- bulk import ------------------------------------------------------------------
//
// Phase 1 appends each entry to RAM sorters (kv.tl's kv_xs_*): accounts and
// slots as table-2-ordered entries (an account's key is its hashed address,
// so it sorts just before its slots), preimages as table-7 entries. A full
// sorter writes one sorted run to the spool, past kv's disk. Codes go
// through kv's batch as before (tables 5 / 6). eng_bulk_finish reads the
// sorted entries back, keeps the larger value of equal keys, and streams
// tables 1 and 2 into kv's bulk build while the storage tries and then the
// account trie are built bottom-up (trie_db.tl's td_sb_*); their nodes go
// through two more sorters (key order is not build order), then tables 3,
// 4 and 7 stream in, Meta last, and one kv superblock lands the tree. The
// header's flag is cleared after that, and the spool is cut off.

const ENG_EN = 1152;
const ENG_SX = 0;
const ENG_S3 = 1;
const ENG_S4 = 2;
const ENG_S7 = 3;
const ENG_SMIN = 262144;

fn eng_bulk_begin(path: u64, expected: u64) -> u64 {
    eng_init();
    if eng_isopen == 1 {
        return 6;
    }
    let log = eng_cfg_log;
    let disk = eng_cfg_disk;
    // ((expected * ENG_BPE + log + 8 MiB) / ENG_MIB + 1) * ENG_MIB
    let need = eng_mul(eng_add(eng_add(eng_mul(expected, ENG_BPE), log), 8 * ENG_MIB) / ENG_MIB + 1, ENG_MIB);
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
    eng_bulk_sorters(expected, ram);
    eng_na = 0;
    eng_reset();
    eng_isopen = 1;
    eng_bulk = 1;
    eng_bulk_n = 0;
    return 0;
}

// Sorter memory: about 768 bytes per expected entry (every entry in one
// run), at most half of the RAM budget, at least ENG_SMIN; eng_bulk_mem
// (the DST's) when set. Accounts and slots get half, preimages a quarter,
// storage-trie nodes 3/16, account-trie nodes 1/16.
fn eng_bulk_sorters(expected: u64, ram: u64) -> u64 {
    let m = eng_mul(expected, 768);
    let cap = eng_mul(ram, ENG_MIB / 2);
    if m > cap {
        m = cap;
    }
    if m < ENG_SMIN {
        m = ENG_SMIN;
    }
    if eng_bulk_mem != 0 {
        // the DST's: each sorter gets eng_bulk_mem bytes
        m = eng_mul(eng_bulk_mem / 4096, 16384);
    }
    m = eng_mul(m / 16384, 16384);
    if eng_bk_ent0 == 0 {
        eng_bk_ent0 = eng_alloc(ENG_EN);
        eng_bk_ent1 = eng_alloc(ENG_EN);
        eng_bk_wk = eng_alloc(256);
        eng_bk_last = eng_alloc(64);
    }
    if m > eng_bk_memn {
        eng_bk_mem = eng_alloc(m);
        eng_bk_memn = m;
    }
    eng_xs_init(eng_hdisk);
    if eng_bulk_mem != 0 {
        let e = m / 4;
        eng_xs_open(ENG_SX, 0, e, 32);
        eng_xs_open(ENG_S7, e, e, 8);
        eng_xs_open(ENG_S4, eng_mul(e, 2), e, 32);
        eng_xs_open(ENG_S3, eng_mul(e, 3), e, 8);
    } else {
        let q = m / 16;
        eng_xs_open(ENG_SX, 0, eng_mul(q, 8), 32);
        eng_xs_open(ENG_S7, eng_mul(q, 8), eng_mul(q, 4), 8);
        eng_xs_open(ENG_S4, eng_mul(q, 12), eng_mul(q, 3), 32);
        eng_xs_open(ENG_S3, eng_mul(q, 15), q, 8);
    }
    eng_bk_lastok = 0;
    eng_bk_acct = 0;
    return 0;
}

@total fn eng_bulk_ok() -> u64 {
    if eng_isopen == 0 || eng_bulk == 0 {
        return 12;
    }
    return 0;
}

// Spill sorter id: grow the device for its run first (64 MiB at a time,
// else exactly). 10 when the device cannot grow.
fn eng_xspill(id: u64) -> u64 {
    let need = eng_xs_need(id);
    if need > eng_dev_size() {
        let want = eng_mul(need / (64 * ENG_MIB) + 1, 64 * ENG_MIB);
        if eng_dev_resize(want) != 0 {
            if eng_dev_resize(need) != 0 {
                return 10;
            }
        }
    }
    eng_xs_spill(id);
    return 0;
}

// Entry e (esz bytes) into sorter id, spilling it first when full.
@span(e, ENG_EN) fn eng_xadd(id: u64, e: u64, esz: u64) -> u64 {
    if eng_xs_room(id, esz) == 0 {
        let rc = eng_xspill(id);
        if rc != 0 {
            return rc;
        }
        if eng_xs_room(id, esz) == 0 {
            return 10;
        }
    }
    eng_xs_add(id, e);
    return 0;
}

// Sorter id gets no more entries: spill its rest when it spilled before.
fn eng_xfinal(id: u64) -> u64 {
    if eng_xs_runs(id) > 0 {
        let rc = eng_xspill(id);
        if rc != 0 {
            return rc;
        }
    }
    eng_xs_done(id);
    return 0;
}

// The hashed address of addr at eng_bklp() + 32 (the last one is kept:
// a dump's slots come grouped by address).
@span(addr, 20) fn eng_bk_hash(addr: u64) -> u64 {
    let lp = eng_bklp();
    if eng_bk_lastok == 1 && eng_eq(lp, addr, 20) == 1 {
        return 0;
    }
    eng_cp(lp, addr, 20);
    st_keccak256(addr, 20, lp + 32);
    eng_bk_lastok = 1;
    return 0;
}

// Phase 1 of an import: the account (nonce big-endian, balance, code hash,
// code-hash-or-zero, address: 124 bytes) under its hashed address, and the
// address's preimage.
@span(addr, 20, bal, 32, ch, 32) fn eng_bulk_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    eng_bk_hash(addr);
    let lp = eng_bklp();
    let e = eng_bkep();
    eng_z(e, 176);
    store64(e, 2);
    store64(e + 8, 32 | (124 << 8));
    eng_kvw(e + 16, lp + 32, 32);
    eng_wbe8(e + 48, nonce);
    eng_cp(e + 56, bal, 32);
    eng_cp(e + 88, ch, 32);
    eng_bulk_cc(e + 120, cc);
    eng_cp(e + 152, addr, 20);
    let rc = eng_xadd(ENG_SX, e, 176);
    if rc != 0 {
        return rc;
    }
    eng_z(e, 72);
    store64(e, 7);
    store64(e + 8, 32 | (20 << 8));
    eng_kvw(e + 16, lp + 32, 32);
    eng_cp(e + 48, addr, 20);
    rc = eng_xadd(ENG_S7, e, 72);
    eng_bulk_n = wadd(eng_bulk_n, 1);
    return rc;
}

// d's 32 bytes: cc's, or zero when cc is 0 (no code hash).
@trusted("cc is 0 or a caller's 32-byte code hash (eng_bulk_account's contract)") @span(d, 32) fn eng_bulk_cc(d: u64, cc: u64) -> u64 {
    if cc == 0 {
        eng_z(d, 32);
    } else {
        eng_cp(d, cc, 32);
    }
    return 0;
}

// Phase 1: the slot under (hashed address, hashed slot), and the slot's
// preimage. Zero values are skipped.
@span(addr, 20, slot, 32, val, 32) fn eng_bulk_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    if eng_is0(val, 32) == 1 {
        return 0;
    }
    eng_bk_hash(addr);
    let lp = eng_bklp();
    let w = eng_bkwp();
    st_keccak256(slot, 32, w);
    let e = eng_bkep();
    store64(e, 2);
    store64(e + 8, 64 | (32 << 8));
    eng_kvw(e + 16, lp + 32, 32);
    eng_kvw(e + 48, w, 32);
    eng_cp(e + 80, val, 32);
    let rc = eng_xadd(ENG_SX, e, 112);
    if rc != 0 {
        return rc;
    }
    store64(e, 7);
    store64(e + 8, 32 | (32 << 8));
    eng_kvw(e + 16, w, 32);
    eng_cp(e + 48, slot, 32);
    rc = eng_xadd(ENG_S7, e, 80);
    eng_bulk_n = wadd(eng_bulk_n, 1);
    return rc;
}

@span(hash, 32, p, len) fn eng_bulk_code(hash: u64, p: u64, len: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    let b = eng_code_bytes(len);
    if eng_fits(b) == 0 {
        eng_kv_commit(0);
        eng_n_kvc = wadd(eng_n_kvc, 1);
        if eng_fits(b) == 0 {
            return 10;
        }
    }
    eng_stage_code(hash, p, len);
    eng_bulk_n = wadd(eng_bulk_n, 1);
    return 0;
}

@total fn eng_bulk_progress() -> u64 {
    return eng_bulk_n;
}

// The n raw bytes of the big-endian key words at s (kv_mkw's inverse).
@span(d, n, s, n) @pre(n <= 64) fn eng_kvunw(d: u64, s: u64, n: u64) -> u64 {
    let w = 0;
    while w < 64 && w + 8 <= n fuel 8 {
        eng_wbe8(d + w, load64(s + w));
        w = w + 8;
    }
    return 0;
}

// Entry e's size (kv_esize), halting past ENG_EN.
@span(e, ENG_EN) fn eng_esz(e: u64) -> u64 {
    let w = load64(e + 8);
    let n = 16 + eng_r8(w & 255) + eng_r8((w >> 8) & 1023);
    if n > ENG_EN {
        eng_halt(ENG_HALT);
        return 0;
    }
    return n;
}

// 1 when entries a and b have the same table and key.
@span(a, ENG_EN, b, ENG_EN) fn eng_samekey(a: u64, b: u64) -> u64 {
    if load64(a) != load64(b) {
        return 0;
    }
    let kl = load64(a + 8) & 255;
    if kl != (load64(b + 8) & 255) {
        return 0;
    }
    let r = (kl + 7) / 8 * 8;
    if r > 64 {
        return 0;
    }
    return eng_eq(a + 16, b + 16, r);
}

// 1 when entry a's value is numerically larger than entry b's (same key:
// the values are big-endian, compared byte by byte, a longer one larger).
@span(a, ENG_EN, b, ENG_EN) fn eng_vgt(a: u64, b: u64) -> u64 {
    let kl = load64(a + 8) & 255;
    let la = (load64(a + 8) >> 8) & 1023;
    let lb = (load64(b + 8) >> 8) & 1023;
    if kl > 64 {
        return 0;
    }
    let o = 16 + (kl + 7) / 8 * 8;
    let n = la;
    if lb < n {
        n = lb;
    }
    let i = 0;
    while i < n && i < 1024 fuel 1024 {
        if o + i >= ENG_EN {
            return 0;
        }
        let x = load8(a + o + i);
        let y = load8(b + o + i);
        if x != y {
            if x > y {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    if la > lb {
        return 1;
    }
    return 0;
}

// Drains the trie builder's nodes into their sorters (spilling as needed).
fn eng_sbdrain() -> u64 {
    let it = 0;
    while it < 4 fuel 4 {
        let x = eng_sb_drain();
        if x == 0 {
            return 0;
        }
        let rc = eng_xspill(x - 1);
        if rc != 0 {
            return rc;
        }
        it = it + 1;
    }
    return 10;
}

// The open account (eng_ae(0)): its storage root, its leaf into the
// account trie, its table-1 record.
fn eng_bk_close() -> u64 {
    if eng_bk_acct == 0 {
        return 0;
    }
    eng_bk_acct = 0;
    let a = eng_ae(0);
    eng_sb_end(0, a + A_SROOT);
    let rc = eng_sbdrain();
    if rc != 0 {
        return rc;
    }
    eng_leaf(a);
    let vl = load64(a + A_VLEN);
    if vl > ENG_AE - A_ENC - 16 {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_sb_add(1, a + A_HK, a + A_ENC, vl);
    rc = eng_sbdrain();
    if rc != 0 {
        return rc;
    }
    let b = eng_bkwp();
    let rl = eng_arec(a, b);
    if rl > 136 {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_bk_put(1, a + A_HK, 32, b, rl);
    return 0;
}

// One sorted, deduplicated table-2-ordered entry: an account opens (the
// previous one closes), a slot goes to table 2 and the open storage trie
// (8: a slot whose account never came).
@span(e, ENG_EN) fn eng_bk_rec(e: u64) -> u64 {
    let kl = load64(e + 8) & 255;
    let a = eng_ae(0);
    if kl == 32 {
        let rc = eng_bk_close();
        if rc != 0 {
            return rc;
        }
        eng_kvunw(a + A_HK, e + 16, 32);
        store64(a + A_NONCE, eng_rbe8(e + 48));
        eng_cp(a + A_BAL, e + 56, 32);
        eng_cp(a + A_CH, e + 88, 32);
        eng_cp(a + A_CC, e + 120, 32);
        eng_cp(a + A_ADDR, e + 152, 20);
        store64(a + A_EXISTS, 1);
        store64(a + A_WIPED, 0);
        eng_sb_begin(0, 4, a + A_HK);
        eng_bk_acct = 1;
        return 0;
    }
    if kl != 64 {
        eng_halt(ENG_HALT);
        return 0;
    }
    let w = eng_bkwp();
    eng_kvunw(w, e + 16, 64);
    if eng_bk_acct == 0 || eng_eq(w, a + A_HK, 32) == 0 {
        return 8;
    }
    eng_bk_adde(e);
    let n = rlp_put_uint_be_s(w + 64, 40, 0, e + 80, 32);
    if n > 40 {
        eng_halt(ENG_HALT);
        return 0;
    }
    eng_sb_add(0, w + 32, w + 64, n);
    return eng_sbdrain();
}

// Reads sorter id back in key order, keeping the larger value of equal
// keys: each entry to eng_bk_rec (x = 1) or straight to kv's bulk build.
fn eng_bk_drain(id: u64, x: u64) -> u64 {
    let rc = eng_xfinal(id);
    if rc != 0 {
        return rc;
    }
    let p = eng_bkpp();
    let e = eng_bkep();
    let have = 0;
    let it = 0;
    while it < ENG_FUEL fuel ENG_FUEL {
        it = it + 1;
        if eng_xs_next(id, e) == 0 {
            break;
        }
        if have == 1 && eng_samekey(e, p) == 1 {
            let gt = eng_vgt(e, p);
            if eng_canary == 4 {
                // canary: the smaller value wins
                gt = eng_vgt(p, e);
            }
            if gt == 1 {
                eng_cp(p, e, eng_esz(e));
            }
            continue;
        }
        if have == 1 {
            if x == 1 {
                rc = eng_bk_rec(p);
                if rc != 0 {
                    return rc;
                }
            } else {
                eng_bk_adde(p);
            }
        }
        eng_cp(p, e, eng_esz(e));
        have = 1;
    }
    if have == 1 {
        if x == 1 {
            return eng_bk_rec(p);
        }
        eng_bk_adde(p);
    }
    return 0;
}

// store/datadir_import.tl's hook: 0, this engine takes the dump pair by
// pair (eng_bulk_slot); datadir v2's store/v2_eng.tl imports it itself.
@total fn eng_bulk_dump(fd: u64, size: u64) -> u64 {
    return 0;
}

@total fn eng_bulk_entries() -> u64 {
    return 0;
}

@span(meta, mlen, root_out, 32) fn eng_bulk_finish(meta: u64, mlen: u64, root_out: u64) -> u64 {
    if eng_bulk_ok() != 0 {
        return 12;
    }
    if mlen > ENG_MMAX {
        return 9;
    }
    if kv_batch_len > 0 {
        eng_kv_commit(0);
        eng_n_kvc = wadd(eng_n_kvc, 1);
    }
    eng_na = 0;
    eng_bk_begin();
    eng_bk_copy(5);
    eng_bk_copy(6);
    eng_sb_begin0(1, 3);
    eng_bk_acct = 0;
    let rc = eng_bk_drain(ENG_SX, 1);
    if rc != 0 {
        return rc;
    }
    rc = eng_bk_close();
    if rc != 0 {
        return rc;
    }
    let root = eng_prootp();
    eng_sb_end(1, root);
    rc = eng_sbdrain();
    if rc != 0 {
        return rc;
    }
    rc = eng_bk_drain(ENG_S3, 0);
    if rc == 0 {
        rc = eng_bk_drain(ENG_S4, 0);
    }
    if rc == 0 {
        rc = eng_bk_drain(ENG_S7, 0);
    }
    if rc != 0 {
        return rc;
    }
    // Meta: block 0 and the root, then the caller's meta
    let mb = eng_bkwp();
    store64(mb, 0);
    eng_cp(mb + 8, root, 32);
    eng_bk_put(9, eng_zerop(), 32, mb, 40);
    eng_mpend = 0;
    if mlen > 0 {
        let m = eng_mbufp();
        store64(m, mlen);
        eng_cp(m + 8, meta, mlen);
        eng_mlen = mlen;
        eng_bk_put(9, eng_mkeyp(), 32, m, 8 + mlen);
    }
    if eng_bk_end() != 0 {
        return 2;
    }
    eng_n_kvc = wadd(eng_n_kvc, 1);
    // the tree is durable (kv_checkpoint's fsyncs): now the flag
    eng_hwrite(eng_hdisk, eng_hlog, 0);
    eng_dev_trim(eng_hdisk);
    eng_bulk = 0;
    eng_reset();
    eng_cp(root_out, root, 32);
    return 0;
}
