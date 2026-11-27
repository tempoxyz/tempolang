// The node's state seam (src-tl/node/iface.tl: state_*) over tl-store, in
// tl0. Prefix st_ (and the iface's state_* names). Build after
// store/keccak.tl, store/rlp.tl, store/mpt.tl, store/mpt_mem.tl,
// store/state_root.tl and after a file declaring IF_OK, IF_UNAVAILABLE,
// IF_INVALID, if_nonce, if_code and if_code_len (node/iface.tl minus its
// state_* stubs, or a driver's shim); then either store/state_kv.tl (the
// persisted path, with store/trie_db.tl) or drivers/state_kv_stub.tl.
//
// Tables, journal, root and semantics: docs/ARCHITECTURE.md, "State
// tables (store/state.tl)".

// hot fields first: a read touches bytes 0..112
const ST_A_ADDR = 0;      // table key: the address, zero padded to 32
const ST_A_EXISTS = 32;
const ST_A_NONCE = 40;
const ST_A_BAL = 48;      // 32
const ST_A_CH = 80;       // 32
const ST_A_CC = 112;      // 32: TIP-1108 config commitment, zero when none
const ST_A_HKEY = 144;    // 32: keccak(address), the account trie key
const ST_A_SNODE = 176;   // storage trie (mpt_mem node, memory mode)
const ST_A_DIRTY = 184;
const ST_A_SLOTS = 192;   // slot record list head
const ST_A_PSEQ = 200;    // persist pass that last listed it (state_kv.tl)
const ST_A_WIPED = 208;   // destroyed this block (journaled)
const ST_A_DSL = 216;     // persist pass: changed slot list head
const ST_A_PRE = 224;     // address preimage persisted (state_kv.tl)
const ST_A_JEP = 232;     // journal epoch of its last journal entry
const ST_A_SROOT = 240;   // 32: committed storage root (persisted mode)
const ST_A_SRNEW = 272;   // 32: storage root as of the last persist pass
const ST_A_SIZE = 304;

// key and value adjacent: a read touches two cache lines
const ST_S_ACCT = 0;      // table key (40 bytes): account record, slot
const ST_S_RAW = 8;       // 32: the slot itself
const ST_S_VAL = 40;      // 32
const ST_S_HSLOT = 72;    // 32: keccak(slot), the storage trie key
const ST_S_DIRTY = 104;
const ST_S_NEXT = 112;
const ST_S_PSEQ = 120;    // persist pass that last listed it (state_kv.tl)
const ST_S_DNEXT = 128;   // persist pass: next on the account's DSL list
const ST_S_PRE = 136;     // slot preimage persisted (state_kv.tl)
const ST_S_JEP = 144;     // journal epoch of its last journal entry
const ST_S_SIZE = 152;

const ST_C_SIZE = 48;     // hash 32, addr, len

const ST_J_REC = 128;     // kind, rec, nonce, exists|wiped<<1, 32, 32, commitment 32
const ST_J_CAP = 4194304;
const ST_D_CAP = 4194304;
const ST_CN_CAP = 65536;  // code entries created since the last commit
const ST_FULL = 0;        // record allocators: slab full

var st_ready: u64;
var st_canary: u64;
var st_eip161: u64;
var st_pmode: u64;    // 1: the root comes from st_persist_root
// 1: the tables are a cache over a disk store (node/state_disk.tl): a miss
// asks st_back (ST_BK_*) for the record, writes and new code are reported
// to it. 0 (memory mode, state_kv.tl): st_back is never called.
var st_fetch: u64;
// Forked readers of a persisted store (node/state_disk.tl): 0 none, 1 the
// store serves them, 3 in the split mempool process forked over it
// (node/spv.tl), which reads it as one.
var st_fork_rd: u64;
const ST_BK_ACCT = 1;     // (addr20, cell): the account's record, created from the store
const ST_BK_SLOT = 2;     // (a, e): fill new slot record e from the store
const ST_BK_LOADALL = 3;  // (a, wipe): every stored slot of a into the tables
const ST_BK_CODE = 4;     // (ch32, cell): the code entry from the store, or 0
const ST_BK_DIRTY_A = 5;  // (a): account record a was written
const ST_BK_DIRTY_S = 6;  // (s): slot record s was written
const ST_BK_NEWCODE = 7;  // (e): code entry e was created by a write
const ST_BK_FINAL = 8;    // (block): the state as it stands is final: commit it
const ST_BK_BLOCK = 9;    // (): the store's last committed block
const ST_BK_WARM = 10;    // (out, 0, 0) a reader's entries taken; (0, p, n) the owner keeps them (store/warm.tl)
const ST_BK_IDLE = 11;    // (): a commit is over (st_commit_one, node/state_full.tl ovl_commit): disk2 may empty the tables
// The table caps (st_acap, st_scap, st_ccap: powers of two at least twice
// their slab's records) stay below ST_CAP_MAX, so the configured record
// counts stay at most ST_CFG_MAX (st_init halts with exit 84 otherwise).
// Each cap is set once, in st_init, before its table is mapped, so the
// table is a span of 8 * cap bytes (docs/ARCHITECTURE.md, Runtime-sized
// span globals).
const ST_CAP_MAX = 1099511627776;   // 2^40
const ST_CAP_MASK = 1099511627775;
const ST_CFG_MAX = 274877906944;    // 2^38

var st_cfg_acc: u64;
var st_cfg_slots: u64;
var st_cfg_codes: u64;
var st_cfg_cbytes: u64;
var st_atab: u64;
@range(ST_CAP_MAX) var st_acap: u64;
var st_an: u64;
var st_aslab: u64;
var st_stab: u64;
@range(ST_CAP_MAX) var st_scap: u64;
var st_sn: u64;
var st_sslab: u64;
var st_ctab: u64;
@range(ST_CAP_MAX) var st_ccap: u64;
var st_cn: u64;
var st_cslab: u64;
var st_cbytes: u64;   // code byte slab
var st_cbn: u64;      // bytes used
var st_j: u64;
@capacity(ST_J_CAP, fatal) var st_jn: u64;
var st_jmax: u64;             // the longest journal a block reached (stats)
var st_da: u64;       // dirty accounts
@capacity(ST_D_CAP, fatal) var st_dan: u64;
var st_ds: u64;       // dirty slots
@capacity(ST_D_CAP, fatal) var st_dsn: u64;
var st_tmp: u64;      // scratch
var st_kempty: u64;   // keccak("")
var st_atrie: u64;    // account trie root node
var st_root: u64;     // cached root (32)
var st_root_ok: u64;
var st_tgen: u64;     // bumped whenever the tries change (node/state_full.tl sf_tpos)
var st_in_block: u64;
var st_number: u64;
var st_nib: u64;
var st_cnew: u64;     // code entries created since the last commit
@capacity(ST_CN_CAP, drop) var st_cnewn: u64;
var st_nwiped: u64;   // bk_state_destroy calls this block
var st_n_full: u64;   // writes refused for a full slab
var st_srt: u64;      // st_compact: an account's slot records
var st_srt2: u64;     // the same grouped by trie key (st_put_slots)
var st_scnt: u64;     // 65536 counts
var st_dsrt: u64;     // st_sync: the dirty records ordered by trie key
// st_track_begin: records written since (bit i of st_trk_a / st_trk_s for
// account / slot record i), and the code entries from st_trk_cn on: what
// a delta snapshot (node/snap.tl) holds
var st_trk: u64;
var st_trk_a: u64;
var st_trk_s: u64;
var st_trk_cn: u64;
var st_jep: u64;      // journal epoch
var st_nojr: u64;     // 1 while a TL_PARX worker replays the committer's log (exec/par_ahead.tl pax_follow): its writes are never undone, so neither journaled nor marked dirty
// last account looked up and its address words
var st_mem_a: u64;
var st_mem_k0: u64;
var st_mem_k1: u64;
var st_mem_k2: u64;

// Slab sizes for st_init (0 keeps the default); call before st_init.
@total fn st_config(accounts: u64, slots: u64, codes: u64, code_bytes: u64) -> u64 {
    st_cfg_acc = accounts;
    st_cfg_slots = slots;
    st_cfg_codes = codes;
    st_cfg_cbytes = code_bytes;
    return 0;
}

@total @pre(n <= ST_CAP_MAX) fn st_pow2(n: u64) -> u64 {
    let c = 16;
    let k = 0;
    while c < n && k < 64 fuel 64 {
        c = 2 * c;
        k = k + 1;
    }
    return c;
}

// --- fixed addresses (memory images) -----------------------------------------
// st_init maps the node pool at ST_FIX and the tables and slabs after it,
// each on a 1 GiB boundary (MAP_FIXED_NOREPLACE), so every pointer they
// hold means the same in every process of the same layout and the clean
// state is its own memory image (st_img_*, node/snap.tl's I and U lines).
// Where the kernel refuses an address, st_fix is 0 and there are no images.
const ST_FIX = 35184372088832;    // 0x200000000000
const ST_FIX_AL = 1073741824;
var st_fix: u64;
var st_fixp: u64;

// n zeroed bytes (MAP_NORESERVE) at address a, else anywhere.
@trusted("mmap(2) of n read-write private anonymous MAP_NORESERVE bytes at a with MAP_FIXED_NOREPLACE (never over an existing mapping; one the kernel placed elsewhere is unmapped), else the mmap builtin, which halts when the mapping fails: maps at least n bytes") @span(return, n) fn st_mapat(a: u64, n: u64) -> u64 {
    let p = syscall6(9, a, n, 3, 0x104022, wsub(0, 1), 0);
    if p == a {
        return p;
    }
    if slt(p, 0) == 0 {
        syscall6(11, p, n, 0, 0, 0, 0);
    }
    return mmap(n);
}

// n zeroed bytes at the next fixed address, else anywhere (st_fix cleared).
@total @span(return, n) fn st_fmap(n: u64) -> u64 {
    if st_fix == 0 {
        return st_mapat(0, n);
    }
    let p = st_mapat(st_fixp, n);
    if p == st_fixp {
        st_fixp = wadd(p, wmul(wadd(n, ST_FIX_AL - 1) / ST_FIX_AL, ST_FIX_AL));
    } else {
        st_fix = 0;
    }
    return p;
}

// Every allocation of state.tl, once.
@once fn st_init() -> u64 {
    if st_ready == 1 {
        return 0;
    }
    mpt_init();
    // every slab, table and the node pool at fixed addresses (st_fmap)
    st_fix = 1;
    st_fixp = ST_FIX + mm_map();
    if mm_pool == 0 {
        mm_fix_at = ST_FIX;
    }
    mm_init();
    if mm_pool != ST_FIX {
        st_fix = 0;
    }
    sr_init();
    if st_cfg_acc == 0 {
        st_cfg_acc = 4194304;
    }
    if st_cfg_slots == 0 {
        st_cfg_slots = 16777216;
    }
    if st_cfg_codes == 0 {
        st_cfg_codes = 262144;
    }
    if st_cfg_cbytes == 0 {
        st_cfg_cbytes = 1073741824;
    }
    if st_cfg_acc > ST_CFG_MAX || st_cfg_slots > ST_CFG_MAX || st_cfg_codes > ST_CFG_MAX {
        exit(84);
    }
    // st_pow2 of at most 2^39 is below 2^40: the mask keeps the value and bounds it for tl0c.
    st_acap = st_pow2(2 * st_cfg_acc) & ST_CAP_MASK;
    st_atab = st_fmap(8 * st_acap);
    st_aslab = st_fmap(ST_A_SIZE * st_cfg_acc + 8);
    st_scap = st_pow2(2 * st_cfg_slots) & ST_CAP_MASK;
    st_stab = st_fmap(8 * st_scap);
    st_sslab = st_fmap(ST_S_SIZE * st_cfg_slots + 8);
    // the hash tables are probed at random: huge pages where the kernel
    // has them (madvise MADV_HUGEPAGE; ignored without)
    syscall6(28, st_atab, 8 * st_acap, 14, 0, 0, 0);
    syscall6(28, st_aslab, ST_A_SIZE * st_cfg_acc + 8, 14, 0, 0, 0);
    syscall6(28, st_stab, 8 * st_scap, 14, 0, 0, 0);
    syscall6(28, st_sslab, ST_S_SIZE * st_cfg_slots + 8, 14, 0, 0, 0);
    st_ccap = st_pow2(2 * st_cfg_codes) & ST_CAP_MASK;
    st_ctab = st_fmap(8 * st_ccap);
    st_cslab = st_fmap(ST_C_SIZE * st_cfg_codes + 8);
    st_cbytes = st_fmap(st_cfg_cbytes + 8);
    st_j = mmap(ST_J_REC * ST_J_CAP);
    st_da = mmap(8 * ST_D_CAP);
    st_qmem = mmap(16 * ST_QCAP + 16 * ST_QMAX);
    st_ds = mmap(8 * ST_D_CAP);
    st_dsrt = mmap(8 * ST_D_CAP);
    st_tmp = arena_alloc(4096);
    st_kempty = arena_alloc(32);
    st_root = arena_alloc(32);
    st_nib = arena_alloc(64);
    st_cnew = arena_alloc(8 * ST_CN_CAP);
    st_cnewn = 0;
    // st_compact's slot lists (virtual until a long one touches them)
    st_srt = mmap(8 * st_cfg_slots + 8);
    st_srt2 = mmap(8 * st_cfg_slots + 8);
    st_scnt = mmap(8 * 65536);
    st_keccak256(st_tmp, 0, st_kempty);
    st_atrie = 0;
    st_root_ok = 0;
    st_jep = 1;
    st_mem_a = 0;
    st_ready = 1;
    return 0;
}

// Zeroed arena memory (drivers' and init-time use only).
fn st_zalloc(n: u64) -> u64 {
    let p = arena_alloc(n);
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(p + i, 0);
        i = i + 8;
    }
    return p;
}

fn st_zero(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(p + i, 0);
        i = i + 8;
    }
    return 0;
}

@total @span(p, 32) fn st_zero32(p: u64) -> u64 {
    store64(p, 0);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    return 0;
}

@total @span(d, 32, s, 32) fn st_cp32(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    return 0;
}

@total @span(p, 32) fn st_is_zero32(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16) | load64(p + 24)) == 0 {
        return 1;
    }
    return 0;
}

// n bytes equal (n a multiple of 8)
fn st_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load64(a + i) != load64(b + i) {
            return 0;
        }
        i = i + 8;
    }
    return 1;
}

// The address of cell h of the accounts / slots table (0 past it), for
// prefetches (store/trie_async.tl ta_apply).
@total fn st_acell(h: u64) -> u64 {
    if st_atab == 0 || h >= st_acap {
        return 0;
    }
    return st_atab + 8 * h;
}

// The record in cell h of the accounts table (0: empty, or h past it).
@total fn st_aent(h: u64) -> u64 {
    if st_atab == 0 || h >= st_acap {
        return 0;
    }
    return load64(st_atab + 8 * h);
}

// The record in cell h of the slots / codes table (0: empty, or h past it).
@total fn st_sent(h: u64) -> u64 {
    if st_stab == 0 || h >= st_scap {
        return 0;
    }
    return load64(st_stab + 8 * h);
}

@total fn st_cent(h: u64) -> u64 {
    if st_ctab == 0 || h >= st_ccap {
        return 0;
    }
    return load64(st_ctab + 8 * h);
}

// Cell h of the accounts / codes table := record e (no store past it).
@total fn st_aput(h: u64, e: u64) -> u64 {
    if st_atab == 0 || h >= st_acap {
        return 0;
    }
    store64(st_atab + 8 * h, e);
    return 0;
}

@total fn st_cput(h: u64, e: u64) -> u64 {
    if st_ctab == 0 || h >= st_ccap {
        return 0;
    }
    store64(st_ctab + 8 * h, e);
    return 0;
}

@total fn st_scell(h: u64) -> u64 {
    if st_stab == 0 || h >= st_scap {
        return 0;
    }
    return st_stab + 8 * h;
}

fn st_hidx(key: u64, kl: u64) -> u64 {
    let h = 0x6A09E667F3BCC908;
    let i = 0;
    while i < kl fuel 64 {
        h = wmul(h ^ load64(key + i), 0x9E3779B97F4A7C15);
        h = h ^ (h >> 29);
        i = i + 8;
    }
    return h;
}

// Index of key's record in tab, or of the empty cell where it belongs
// (tables stay at most half full, so an empty cell always exists). The
// 32- and 40-byte keys (accounts, codes; slots) hash and compare as
// unrolled words held in registers: st_hidx's hash, st_eq's test.
@span(tab, cap * 8) fn st_probe(tab: u64, cap: u64, key: u64, kl: u64) -> u64 {
    let m = cap - 1;
    if kl != 32 && kl != 40 {
        return st_probe_n(tab, cap, key, kl);
    }
    let k0 = load64(key);
    let k1 = load64(key + 8);
    let k2 = load64(key + 16);
    let k3 = load64(key + 24);
    let h = wmul(0x6A09E667F3BCC908 ^ k0, 0x9E3779B97F4A7C15);
    h = h ^ (h >> 29);
    h = wmul(h ^ k1, 0x9E3779B97F4A7C15);
    h = h ^ (h >> 29);
    h = wmul(h ^ k2, 0x9E3779B97F4A7C15);
    h = h ^ (h >> 29);
    h = wmul(h ^ k3, 0x9E3779B97F4A7C15);
    h = h ^ (h >> 29);
    let k4 = 0;
    if kl == 40 {
        k4 = load64(key + 32);
        h = wmul(h ^ k4, 0x9E3779B97F4A7C15);
        h = h ^ (h >> 29);
    }
    h = h & m;
    let n = 0;
    while n < cap fuel 1099511627776 {
        if h >= cap {
            exit(81);
        }
        let e = load64(tab + 8 * h);
        if e == 0 {
            return h;
        }
        if load64(e) == k0 && load64(e + 8) == k1 && load64(e + 16) == k2 && load64(e + 24) == k3 {
            if kl == 32 || load64(e + 32) == k4 {
                return h;
            }
        }
        h = (h + 1) & m;
        n = n + 1;
    }
    exit(81);
    return 0;
}

// st_probe for other key lengths (a multiple of 8, at most 64).
@span(tab, cap * 8) fn st_probe_n(tab: u64, cap: u64, key: u64, kl: u64) -> u64 {
    let m = cap - 1;
    let h = st_hidx(key, kl) & m;
    let n = 0;
    while n < cap fuel 1099511627776 {
        if h >= cap {
            exit(81);
        }
        let e = load64(tab + 8 * h);
        if e == 0 {
            return h;
        }
        if st_eq(e, key, kl) == 1 {
            return h;
        }
        h = (h + 1) & m;
        n = n + 1;
    }
    exit(81);
    return 0;
}

fn st_akey(addr20: u64) -> u64 {
    store64(st_tmp, load64(addr20));
    store64(st_tmp + 8, load64(addr20 + 8));
    store64(st_tmp + 16, load64(addr20 + 12) >> 32);
    store64(st_tmp + 24, 0);
    return 0;
}

@total @span(addr20, 20) fn st_mem_hit(addr20: u64) -> u64 {
    if st_mem_a != 0 && load64(addr20) == st_mem_k0 && load64(addr20 + 8) == st_mem_k1 && (load64(addr20 + 12) >> 32) == st_mem_k2 {
        return 1;
    }
    return 0;
}

fn st_mem_set(a: u64) -> u64 {
    st_mem_k0 = load64(st_tmp);
    st_mem_k1 = load64(st_tmp + 8);
    st_mem_k2 = load64(st_tmp + 16);
    st_mem_a = a;
    return 0;
}

// ---- record hints (node/handler.tl px_hints) -----------------------------
// A parallel worker notes, in its record of each account or slot read, the
// address of the record its own tables gave for the key (state_hint_find).
// Workers are forks of the committer, so a record that existed at the fork
// sits at the same address in both; the committer offers that address
// (state_hint_set) to its next bk_state_account, bk_state_sload, bk_state_set_account
// or bk_state_sstore, which takes it
// when it is a record of its own slab holding that very key, without the
// table probes. Records are never freed or moved (st_tab_reset clears the
// counts, so its old records fall outside the slab's range), and a key has
// one record, so a record holding the key is the one the probe would find;
// any other address (a record made after the fork, at an address where the
// committer keeps another key) is refused and the probe runs as before.
var st_want: u64;     // the record offered to the next read (0: none)
var st_hint_n: u64;   // offers taken

// 1 when a is an account record of the slab whose key is addr20.
fn st_hint_acct(a: u64, addr20: u64) -> u64 {
    if a < st_aslab || a >= st_aslab + ST_A_SIZE * st_an {
        return 0;
    }
    if (a - st_aslab) % ST_A_SIZE != 0 {
        return 0;
    }
    if load64(a) != load64(addr20) || load64(a + 8) != load64(addr20 + 8) || load64(a + 16) != (load64(addr20 + 12) >> 32) {
        return 0;
    }
    return 1;
}

// 1 when s is a slot record of the slab whose key is (addr20's account, slot32).
fn st_hint_slot(s: u64, addr20: u64, slot32: u64) -> u64 {
    if s < st_sslab || s >= st_sslab + ST_S_SIZE * st_sn {
        return 0;
    }
    if (s - st_sslab) % ST_S_SIZE != 0 {
        return 0;
    }
    if load64(s + 8) != load64(slot32) || load64(s + 16) != load64(slot32 + 8) || load64(s + 24) != load64(slot32 + 16) || load64(s + 32) != load64(slot32 + 24) {
        return 0;
    }
    return st_hint_acct(load64(s), addr20);
}

// The last account looked up is a (st_aget's cache), its key at a.
fn st_mem_rec(a: u64) -> u64 {
    st_mem_k0 = load64(a);
    st_mem_k1 = load64(a + 8);
    st_mem_k2 = load64(a + 16);
    st_mem_a = a;
    return 0;
}

// The record of addr20's account (slot32 0) or of its slot slot32; 0 when
// there is none.
fn state_hint_find(addr20: u64, slot32: u64) -> u64 {
    if st_ready == 0 {
        return 0;
    }
    let a = st_aget(addr20);
    if a == 0 || slot32 == 0 {
        return a;
    }
    return st_sget(a, slot32);
}

// Offers record h to the next bk_state_account / bk_state_sload.
@total fn state_hint_set(h: u64) -> u64 {
    st_want = h;
    return 0;
}

// A new slot record's trie key, offered by the write-back (exec/tempo.tl
// tp_hk, which hashes a block's new slots eight at once): the key
// (st_hs_b 0..32) and its keccak (32..64), which st_hslot_o takes for that
// very key instead of hashing it. A memo, never cleared: the key it holds
// always maps to its own hash.
var st_hs_b: [u8; 64];
var st_hs_v: u64;      // 1: st_hs_b holds an offer
var st_hs_n: u64;      // stats: offers taken

// A prefetch for a coming write of slot32 of the account whose record is a
// (state_hint_find's, node/handler_pm.tl pm_apply a few writes ahead),
// changing nothing: stage 0 the slots table's cell where st_smk's probe
// starts (st_probe's hash of st_skey's key: the record, then the slot),
// stage 1 the record that cell holds, if any. 1 when it prefetched.
@total @span(slot32, 32) fn bk_state_sprefetch(a: u64, slot32: u64, stage: u64) -> u64 {
    if a == 0 || st_stab == 0 || st_scap == 0 {
        return 0;
    }
    let g = wmul(0x6A09E667F3BCC908 ^ a, 0x9E3779B97F4A7C15);
    g = g ^ (g >> 29);
    g = wmul(g ^ load64(slot32), 0x9E3779B97F4A7C15);
    g = g ^ (g >> 29);
    g = wmul(g ^ load64(slot32 + 8), 0x9E3779B97F4A7C15);
    g = g ^ (g >> 29);
    g = wmul(g ^ load64(slot32 + 16), 0x9E3779B97F4A7C15);
    g = g ^ (g >> 29);
    g = wmul(g ^ load64(slot32 + 24), 0x9E3779B97F4A7C15);
    g = g ^ (g >> 29);
    let h = g & (st_scap - 1);
    if stage == 0 {
        let c = st_scell(h);
        if c != 0 {
            prefetch(c);
        }
        return 1;
    }
    let r = st_sent(h);
    if r != 0 {
        prefetch(r);
        prefetch(wadd(r, 64));
    }
    return 1;
}

@total @span(k32, 32, h32, 32) fn bk_state_hslot_offer(k32: u64, h32: u64) -> u64 {
    let b = bufaddr(st_hs_b);
    store64(b, load64(k32));
    store64(b + 8, load64(k32 + 8));
    store64(b + 16, load64(k32 + 16));
    store64(b + 24, load64(k32 + 24));
    store64(b + 32, load64(h32));
    store64(b + 40, load64(h32 + 8));
    store64(b + 48, load64(h32 + 16));
    store64(b + 56, load64(h32 + 24));
    st_hs_v = 1;
    return 1;
}

// st_hslot (the trie key of slot32 into dst), from the offer when it is
// slot32's.
@total @span(slot32, 32, dst, 32) fn st_hslot_o(slot32: u64, dst: u64) -> u64 {
    if st_hlazy == 1 {
        return 0;
    }
    let b = bufaddr(st_hs_b);
    if st_hs_v == 1 && load64(b) == load64(slot32) && load64(b + 8) == load64(slot32 + 8) && load64(b + 16) == load64(slot32 + 16) && load64(b + 24) == load64(slot32 + 24) {
        store64(dst, load64(b + 32));
        store64(dst + 8, load64(b + 40));
        store64(dst + 16, load64(b + 48));
        store64(dst + 24, load64(b + 56));
        st_hs_n = wadd(st_hs_n, 1);
        return 0;
    }
    return st_hslot(slot32, dst);
}

// The offers taken so far (i 0); the slot slab's base (1) and its
// records' end (2) in memory mode, where a record stays at its address
// for good (0 under a disk store: st_back's tables may be emptied).
@total fn state_hint_info(i: u64) -> u64 {
    if i == 0 {
        return st_hint_n;
    }
    if st_ready == 0 || st_fetch != 0 || i > 2 {
        return 0;
    }
    if i == 1 {
        return st_sslab;
    }
    return wadd(st_sslab, wmul(ST_S_SIZE, st_sn));
}

fn st_aget(addr20: u64) -> u64 {
    if st_mem_hit(addr20) == 1 {
        return st_mem_a;
    }
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    let e = st_aent(h);
    if e == 0 && st_fetch == 1 {
        e = st_back(ST_BK_ACCT, addr20, h, 0);
    }
    if e != 0 {
        st_mem_set(e);
    }
    return e;
}

// A zeroed account record from the slab for the key at st_tmp, entered at
// cell h; ST_FULL when the slab is used up.
// The slabs' pages ahead of the next record are faulted in by one
// MADV_POPULATE_WRITE per ST_POP bytes instead of one fault per page.
// The advice leaves the contents as they are (a page still absent reads
// as zero, a page shared with a forked process gets its private copy), so
// a kernel without it, or a slab remapped since, only faults as before.
const ST_POP = 2097152;
var st_apopd: u64;          // the account slab is populated below this address
var st_spopd: u64;          // the slot slab's

fn st_pop_ahead(e: u64, popd: u64, lim: u64) -> u64 {
    let lo = e & 18446744073709547520;
    if popd > lo {
        lo = popd;
    }
    let hi = (e + ST_POP) & 18446744073709547520;
    if hi > (lim & 18446744073709547520) {
        hi = lim & 18446744073709547520;
    }
    if hi <= lo {
        return popd;
    }
    syscall6(28, lo, hi - lo, 23, 0, 0, 0);
    return hi;
}

// A TL_PAR pool worker (node/fpx.tl), once after its fork: both hash
// tables faulted in by one MADV_POPULATE_WRITE each. The worker replays
// every insert of the committer at the same random slots, so it touches
// most of their pages anyway, each first write a fault of its own.
fn st_pop_tabs() -> u64 {
    if st_atab != 0 {
        syscall6(28, st_atab, 8 * st_acap, 23, 0, 0, 0);
    }
    if st_stab != 0 {
        syscall6(28, st_stab, 8 * st_scap, 23, 0, 0, 0);
    }
    return 0;
}

// The committer after it forked the TL_PAR pool (node/fpx.tl fpx_start):
// every page of its hash tables and of the slabs' populated tails is now
// shared with the workers, so its first write to each is a write fault of
// its own. st_pop_step, called while the committer waits on a worker
// (node/import.tl), takes those pages in ST_PSTEP batches of
// MADV_POPULATE_WRITE instead, with the slabs' ahead marks moved back to
// where their records end.
const ST_PSTEP = 262144;
var st_cpop: u64;           // the committer's next table byte to populate, 0 when none
var st_cpop_end: u64;       // 8 * st_acap + 8 * st_scap

@total fn st_pop_arm() -> u64 {
    if st_atab == 0 || st_stab == 0 {
        return 0;
    }
    st_cpop = 1;
    st_cpop_end = wadd(wadd(wmul(8, st_acap), wmul(8, st_scap)), 1);
    st_apopd = wadd(st_aslab, wmul(ST_A_SIZE, st_an)) & 18446744073709547520;
    st_spopd = wadd(st_sslab, wmul(ST_S_SIZE, st_sn)) & 18446744073709547520;
    return 1;
}

// One batch of st_pop_arm's tables; 0 once both are done.
fn st_pop_step() -> u64 {
    if st_cpop == 0 {
        return 0;
    }
    let o = st_cpop - 1;
    let n = ST_PSTEP;
    let ae = 8 * st_acap;
    if o < ae {
        if o + n > ae {
            n = ae - o;
        }
        syscall6(28, st_atab + o, n, 23, 0, 0, 0);
    } else {
        let so = o - ae;
        if so + n > 8 * st_scap {
            n = 8 * st_scap - so;
        }
        syscall6(28, st_stab + so, n, 23, 0, 0, 0);
    }
    st_cpop = st_cpop + n;
    if st_cpop >= st_cpop_end {
        st_cpop = 0;
    }
    return 1;
}

fn st_anew(h: u64) -> u64 {
    if st_an >= st_cfg_acc {
        st_n_full = st_n_full + 1;
        return ST_FULL;
    }
    st_apc = st_ahead(st_aslab, ST_A_SIZE * st_cfg_acc, ST_A_SIZE * st_an + ST_A_SIZE - 8, st_apc);
    let e = st_aslab + ST_A_SIZE * st_an;
    if e + ST_A_SIZE > st_apopd {
        st_apopd = st_pop_ahead(e, st_apopd, st_aslab + ST_A_SIZE * st_cfg_acc);
    }
    st_zero(e, ST_A_SIZE);
    st_cp32(e + ST_A_ADDR, st_tmp);
    st_cp32(e + ST_A_CH, st_kempty);
    st_cp32(e + ST_A_SROOT, mpt_eroot);
    st_aput(h, e);
    st_an = st_an + 1;
    return e;
}

// The account record of addr20, created (not existing, defaults) if new;
// ST_FULL when there is no room.
fn st_amk(addr20: u64) -> u64 {
    if st_mem_hit(addr20) == 1 {
        return st_mem_a;
    }
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    let e = st_aent(h);
    if e == 0 && st_fetch == 1 {
        e = st_back(ST_BK_ACCT, addr20, h, 0);
    }
    if e != 0 {
        st_mem_set(e);
        return e;
    }
    e = st_anew(h);
    if e != ST_FULL {
        st_keccak256(addr20, 20, e + ST_A_HKEY);
        st_mem_set(e);
    }
    return e;
}

fn st_skey(a: u64, slot32: u64) -> u64 {
    store64(st_tmp + 64, a);
    st_cp32(st_tmp + 72, slot32);
    return st_tmp + 64;
}

fn st_sget(a: u64, slot32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let e = load64(st_sfind(k, 0));
    if e == 0 && st_fetch == 1 && load64(a + ST_A_PSEQ) == 0 {
        // not cached and the account's stored slots are not all here
        e = st_smk(a, slot32);
    }
    return e;
}

// The overlay for long-lived forks (TL_NOCOW; st_x_on below).
const ST_XCAP = 4194304;   // cells (32 MiB, populated after the fork)
const ST_XMAX = 2097152;   // entries (half full at most)
var st_nocow: u64;         // TL_NOCOW (import.tl imp_init): 1 unless 0; 2: canary, overlay entries never found
var st_xmem: u64;
var st_xon: u64;           // 1: new entries go in the overlay
@capacity(ST_XMAX, drop) var st_xn: u64;   // its entries (past ST_XMAX: the big table)

// The slots table's overlay (TL_PAR). Forked workers share the big table's
// pages copy-on-write, so a new entry there costs a page fault and a 4 KiB
// copy, on a random page each time. While a parallel block runs, its new
// entries go in a small table instead (st_qmem, two of them), whose few
// pages fault once. At the next block's fork the new table becomes the old
// one, which every process still reads after the big table, and the
// committer moves the old table's entries into the big table while it
// waits for the workers (st_q_step), off the commit path. Entries never
// move between slabs: a cell holds the same entry in either table.
const ST_QCAP = 65536;     // cells of each small table
const ST_QMAX = 32768;     // entries of each (half full at most)
var st_qmem: u64;          // two tables, then two logs of their used cells
var st_qon: u64;           // 1: new entries go in the new table
var st_qo: u64;            // which table is the old one (0 or 1)
var st_qm: u64;            // old table's log entries already moved
var st_qn: [u64; 2];       // log entries of each table

@total fn st_q_tab(t: u64) -> u64 {
    return wadd(st_qmem, wmul(8 * ST_QCAP, t));
}

@total fn st_q_log(t: u64) -> u64 {
    return wadd(wadd(st_qmem, 16 * ST_QCAP), wmul(8 * ST_QMAX, t));
}

// The cell of slot key k: its entry's in the big table or a small one,
// else (mk 1) where a new entry goes.
fn st_sfind(k: u64, mk: u64) -> u64 {
    let c = st_stab + 8 * st_probe(st_stab, st_scap, k, 40);
    if load64(c) != 0 || (st_qmem == 0 && st_xon == 0) {
        return c;
    }
    if st_xon == 1 {
        let x = st_xmem + 8 * st_probe(st_xmem, ST_XCAP, k, 40);
        if load64(x) != 0 && st_nocow != 2 {
            return x;
        }
        if mk == 1 && st_xn < ST_XMAX && st_qn[0] == 0 && st_qn[1] == 0 {
            st_xn = st_xn + 1;
            return x;
        }
        if st_qmem == 0 {
            return c;
        }
    }
    let t = 0;
    while t < 2 fuel 2 {
        if st_qn[t] != 0 && (st_canary != 5 || t != st_qo) {
            let q = st_q_tab(t) + 8 * st_probe(st_q_tab(t), ST_QCAP, k, 40);
            if load64(q) != 0 {
                return q;
            }
        }
        t = t + 1;
    }
    t = 1 - st_qo;
    if mk == 1 && st_qon == 1 && st_qn[t] < ST_QMAX {
        let q = st_q_tab(t) + 8 * st_probe(st_q_tab(t), ST_QCAP, k, 40);
        store64(st_q_log(t) + 8 * st_qn[t], q);
        st_qn[t] = st_qn[t] + 1;
        return q;
    }
    return c;
}

// Moves up to n of the old table's entries into the big table; how many
// it looked at (0: none left).
fn st_q_step(n: u64) -> u64 {
    if st_qmem == 0 {
        return 0;
    }
    let t = st_qo;
    let j = 0;
    while j < n && st_qm < st_qn[t] fuel ST_QMAX {
        let e = load64(load64(st_q_log(t) + 8 * st_qm));
        if e != 0 {
            let c = st_stab + 8 * st_probe(st_stab, st_scap, e, 40);
            if load64(c) == 0 {
                store64(c, e);
            }
        }
        st_qm = st_qm + 1;
        j = j + 1;
    }
    return j;
}

// The old table's entries all in the big table, and the old table empty.
fn st_q_drain() -> u64 {
    let t = st_qo;
    st_q_step(ST_QMAX);
    let i = 0;
    while i < st_qn[t] fuel ST_QMAX {
        store64(load64(st_q_log(t) + 8 * i), 0);
        i = i + 1;
    }
    st_qn[t] = 0;
    st_qm = 0;
    return 0;
}

// Before a parallel block's fork: the new table becomes the old one, and
// the block's new entries go in the emptied one.
fn st_q_turn() -> u64 {
    if st_qmem == 0 {
        return 0;                // mapped by st_init (a @run path maps nothing)
    }
    st_q_drain();
    st_qo = 1 - st_qo;
    st_qon = 1;
    return 0;
}

// The slots table's overlay under long-lived forks (TL_NOCOW, default on):
// the follower's root verifier and its TL_PARX workers are forked once and
// live for the whole replay, so every new slot entry in the big table
// would cost its process a copy-on-write fault on a random page of it (one
// per entry: about one in two transactions on Moderato). From st_x_on
// (called before those forks) new entries go in an overlay table of fresh
// pages instead, each process its own, read after the big table, and stay
// there until st_q_flush moves them (before the big table is read whole or
// reset). Up to ST_XMAX entries; past them the big table again. While the
// TL_PAR small tables hold entries the overlay takes none, so a key has
// one cell.
// (st_xmem: declared with the TL_PAR tables above)

@total fn st_nocow_set(on: u64) -> u64 {
    st_nocow = on;
    return 0;
}

// Before forking processes that live on: new slot entries in the overlay.
fn st_x_on() -> u64 {
    if st_nocow == 0 || st_ready == 0 || st_xon == 1 {
        return 0;
    }
    if st_xmem == 0 {
        st_xmem = mmap(8 * ST_XCAP);
    }
    st_xon = 1;
    return 0;
}

// Right after the TL_PARX workers' fork (in the committer and each worker):
// the overlay's pages present and this process's own in one call (madvise
// MADV_POPULATE_WRITE), not a read and a write fault per page as probes and
// new entries first touch them at random.
fn st_x_fresh() -> u64 {
    if st_xon == 1 {
        syscall6(28, st_xmem, 8 * ST_XCAP, 23, 0, 0, 0);
        syscall6(28, st_aslab, (ST_A_SIZE * st_an + 4095) / 4096 * 4096, 23, 0, 0, 0);   // and the records so far:
        syscall6(28, st_sslab, (ST_S_SIZE * st_sn + 4095) / 4096 * 4096, 23, 0, 0, 0);   // no copy-on-write fault as journals first write them
    }
    return 0;
}

@total fn st_x_count() -> u64 {
    return st_xn;
}

// Every overlay entry in the big table, the overlay empty and off.
fn st_x_flush() -> u64 {
    if st_xon == 0 {
        return 0;
    }
    let i = 0;
    while i < ST_XCAP && st_xn > 0 fuel ST_XCAP {
        let e = load64(st_xmem + 8 * i);
        if e != 0 {
            let c = st_stab + 8 * st_probe(st_stab, st_scap, e, 40);
            if load64(c) == 0 {
                store64(c, e);
            }
            store64(st_xmem + 8 * i, 0);
        }
        i = i + 1;
    }
    st_xn = 0;
    st_xon = 0;
    return 0;
}

// TL_NOCOW: the 2 MiB chunk of [base, base + cap) holding byte off made
// present and writable in one call (madvise MADV_POPULATE_WRITE) when off
// left chunk pc - 1, so a region written in order takes one call per 2 MiB
// instead of a fault per 4 KiB page; the chunk + 1 (pc unchanged when off).
fn st_ahead(base: u64, cap: u64, off: u64, pc: u64) -> u64 {
    if st_nocow == 0 || off >= cap {
        return pc;
    }
    let c = off / ST_AHEAD;
    if c + 1 == pc {
        return pc;
    }
    let n = ST_AHEAD;
    if n > cap - ST_AHEAD * c {
        n = cap - ST_AHEAD * c;
    }
    syscall6(28, base + ST_AHEAD * c, (n + 4095) / 4096 * 4096, 23, 0, 0, 0);
    return c + 1;
}
const ST_AHEAD = 2097152;
var st_apc: u64;           // st_ahead's chunks: account slab, slot slab
var st_spc: u64;

// Every entry in the big table (before it is read whole or reset).
fn st_q_flush() -> u64 {
    st_x_flush();
    if st_qmem != 0 {
        st_q_drain();
        st_qo = 1 - st_qo;
        st_q_drain();
    }
    return 0;
}

// A zeroed slot record of account a for slot32 at table cell c; ST_FULL
// when the slab is used up.
fn st_snew(a: u64, slot32: u64, c: u64) -> u64 {
    if st_sn >= st_cfg_slots {
        st_n_full = st_n_full + 1;
        return ST_FULL;
    }
    st_spc = st_ahead(st_sslab, ST_S_SIZE * st_cfg_slots, ST_S_SIZE * st_sn + ST_S_SIZE - 8, st_spc);
    let e = st_sslab + ST_S_SIZE * st_sn;
    if e + ST_S_SIZE > st_spopd {
        st_spopd = st_pop_ahead(e, st_spopd, st_sslab + ST_S_SIZE * st_cfg_slots);
    }
    st_zero(e, ST_S_SIZE);
    store64(e + ST_S_ACCT, a);
    st_cp32(e + ST_S_RAW, slot32);
    store64(e + ST_S_NEXT, load64(a + ST_A_SLOTS));
    store64(a + ST_A_SLOTS, e);
    store64(c, e);
    st_sn = st_sn + 1;
    return e;
}

fn st_smk(a: u64, slot32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let c = st_sfind(k, 1);
    let e = load64(c);
    if e != 0 {
        return e;
    }
    e = st_snew(a, slot32, c);
    if e != ST_FULL {
        st_hslot_o(slot32, e + ST_S_HSLOT);
        if st_fetch == 1 && load64(a + ST_A_PSEQ) == 0 {
            st_back(ST_BK_SLOT, a, e, 0);
        }
    }
    return e;
}

// st_smk with the slot's trie key hslot32 given (not hashed again).
fn st_smk_h(a: u64, slot32: u64, hslot32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let c = st_sfind(k, 1);
    let e = load64(c);
    if e != 0 {
        return e;
    }
    e = st_snew(a, slot32, c);
    if e != ST_FULL {
        st_cp32(e + ST_S_HSLOT, hslot32);
        if st_fetch == 1 && load64(a + ST_A_PSEQ) == 0 {
            st_back(ST_BK_SLOT, a, e, 0);
        }
    }
    return e;
}

// A code entry for hash ch32 with room for len bytes, entered at cell h;
// ST_FULL when the code slabs are used up.
fn st_cnew_ent(ch32: u64, len: u64, h: u64) -> u64 {
    let n8 = ((len + 7) / 8) * 8;
    if st_cn >= st_cfg_codes || st_cbn + n8 > st_cfg_cbytes {
        st_n_full = st_n_full + 1;
        return ST_FULL;
    }
    let e = st_cslab + ST_C_SIZE * st_cn;
    st_cp32(e, ch32);
    store64(e + 32, st_cbytes + st_cbn);
    store64(e + 40, len);
    st_cbn = st_cbn + n8;
    st_cput(h, e);
    st_cn = st_cn + 1;
    return e;
}

fn st_dirty_a(a: u64) -> u64 {
    st_root_ok = 0;
    if st_pmode == 1 {
        if st_fetch == 1 {
            st_back(ST_BK_DIRTY_A, a, 0, 0);
        }
        return 0;
    }
    if st_trk == 1 {
        st_bit_set(st_trk_a, (a - st_aslab) / ST_A_SIZE);
    }
    if load64(a + ST_A_DIRTY) == 0 && st_nojr == 0 {
        if st_dan == ST_D_CAP {
            exit(83);
        }
        store64(a + ST_A_DIRTY, 1);
        store64(st_da + 8 * st_dan, a);
        st_dan = st_dan + 1;
    }
    return 0;
}

fn st_dirty_s(s: u64) -> u64 {
    st_root_ok = 0;
    if st_pmode == 1 {
        if st_fetch == 1 {
            st_back(ST_BK_DIRTY_S, s, 0, 0);
        }
        return 0;
    }
    if st_trk == 1 {
        st_bit_set(st_trk_s, (s - st_sslab) / ST_S_SIZE);
    }
    if load64(s + ST_S_DIRTY) == 0 && st_nojr == 0 {
        if st_dsn == ST_D_CAP {
            exit(83);
        }
        store64(s + ST_S_DIRTY, 1);
        store64(st_ds + 8 * st_dsn, s);
        st_dsn = st_dsn + 1;
    }
    return 0;
}

@total fn st_jrec() -> u64 {
    if st_jn == ST_J_CAP {
        exit(82);
    }
    let r = st_j + ST_J_REC * st_jn;
    st_jn = st_jn + 1;
    if st_jn > st_jmax {
        st_jmax = st_jn;
    }
    return r;
}

fn st_jacct(a: u64) -> u64 {
    if load64(a + ST_A_JEP) == st_jep || st_nojr == 1 {
        return 0;
    }
    store64(a + ST_A_JEP, st_jep);
    let r = st_jrec();
    store64(r, 1);
    store64(r + 8, a);
    store64(r + 16, load64(a + ST_A_NONCE));
    store64(r + 24, load64(a + ST_A_EXISTS) | (load64(a + ST_A_WIPED) << 1));
    st_cp32(r + 32, a + ST_A_BAL);
    st_cp32(r + 64, a + ST_A_CH);
    st_cp32(r + 96, a + ST_A_CC);
    return 0;
}

fn st_jslot(s: u64) -> u64 {
    if load64(s + ST_S_JEP) == st_jep || st_nojr == 1 {
        return 0;
    }
    store64(s + ST_S_JEP, st_jep);
    let r = st_jrec();
    store64(r, 2);
    store64(r + 8, s);
    st_cp32(r + 32, s + ST_S_VAL);
    return 0;
}

fn st_undo(r: u64) -> u64 {
    let e = load64(r + 8);
    if load64(r) == 1 {
        store64(e + ST_A_NONCE, load64(r + 16));
        store64(e + ST_A_EXISTS, load64(r + 24) & 1);
        store64(e + ST_A_WIPED, load64(r + 24) >> 1);
        st_cp32(e + ST_A_BAL, r + 32);
        st_cp32(e + ST_A_CH, r + 64);
        st_cp32(e + ST_A_CC, r + 96);
        st_dirty_a(e);
    } else {
        if st_canary == 1 {
            return 0;
        }
        st_cp32(e + ST_S_VAL, r + 32);
        st_dirty_s(e);
    }
    return 0;
}

// Make a missing account exist (journaled), with default fields.
fn st_touch(a: u64) -> u64 {
    if load64(a + ST_A_EXISTS) == 1 {
        return 0;
    }
    st_jacct(a);
    store64(a + ST_A_EXISTS, 1);
    store64(a + ST_A_NONCE, 0);
    st_zero32(a + ST_A_BAL);
    st_cp32(a + ST_A_CH, st_kempty);
    st_zero32(a + ST_A_CC);
    st_dirty_a(a);
    return 0;
}

// --- the iface ------------------------------------------------------------

fn st_begin_one(number: u64, parent_root32: u64) -> u64 {
    if st_ready == 0 || st_in_block == 1 {
        return IF_INVALID;
    }
    if parent_root32 != 0 {
        state_root(st_tmp + 256);
        if st_eq(st_tmp + 256, parent_root32, 32) == 0 {
            return IF_INVALID;
        }
    }
    st_in_block = 1;
    st_number = number;
    st_jn = 0;
    st_jep = st_jep + 1;
    st_nwiped = 0;
    return IF_OK;
}

fn bk_state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = 0;
    if st_want != 0 && st_hint_acct(st_want, addr20) == 1 {
        a = st_want;
        st_mem_rec(a);
        st_hint_n = st_hint_n + 1;
    } else {
        a = st_aget(addr20);
    }
    st_want = 0;
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        if_nonce = 0;
        st_zero32(bal32);
        st_cp32(codehash32, st_kempty);
        return IF_OK;
    }
    if_nonce = load64(a + ST_A_NONCE);
    st_cp32(bal32, a + ST_A_BAL);
    st_cp32(codehash32, a + ST_A_CH);
    return IF_OK;
}

fn bk_state_set_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let h = st_want;
    st_want = 0;
    if st_eip161 == 1 && nonce == 0 && st_is_zero32(bal32) == 1 && st_eq(codehash32, st_kempty, 32) == 1 {
        return state_delete_account(addr20);
    }
    if h != 0 && st_hint_acct(h, addr20) == 1 {
        if_rec = h;
        st_mem_rec(if_rec);
        st_hint_n = st_hint_n + 1;
    } else {
        if_rec = st_amk(addr20);
    }
    if if_rec == ST_FULL {
        return IF_UNAVAILABLE;
    }
    st_jacct(if_rec);
    store64(if_rec + ST_A_EXISTS, 1);
    store64(if_rec + ST_A_NONCE, nonce);
    st_cp32(if_rec + ST_A_BAL, bal32);
    st_cp32(if_rec + ST_A_CH, codehash32);
    st_dirty_a(if_rec);
    return IF_OK;
}

fn bk_state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let s = 0;
    if st_want != 0 && st_hint_slot(st_want, addr20, slot32) == 1 {
        s = st_want;
        st_mem_rec(load64(s));
        st_hint_n = st_hint_n + 1;
        st_want = 0;
    } else {
        st_want = 0;
        let a = st_aget(addr20);
        if a == 0 {
            st_zero32(out32);
            return IF_OK;
        }
        s = st_sget(a, slot32);
    }
    if s == 0 {
        st_zero32(out32);
        return IF_OK;
    }
    st_cp32(out32, s + ST_S_VAL);
    return IF_OK;
}

fn bk_state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let h = st_want;
    st_want = 0;
    let a = 0;
    if h != 0 && st_hint_slot(h, addr20, slot32) == 1 {
        if_rec = h;
        a = load64(if_rec);
        st_mem_rec(a);
        st_hint_n = st_hint_n + 1;
    } else {
        a = st_amk(addr20);
        if a == ST_FULL {
            return IF_UNAVAILABLE;
        }
        if_rec = st_smk(a, slot32);
        if if_rec == ST_FULL {
            return IF_UNAVAILABLE;
        }
    }
    if load64(a + ST_A_EXISTS) == 1 && st_eq(if_rec + ST_S_VAL, val32, 32) == 1 {
        return IF_OK;
    }
    st_touch(a);
    st_jslot(if_rec);
    st_cp32(if_rec + ST_S_VAL, val32);
    st_dirty_s(if_rec);
    return IF_OK;
}

fn bk_state_code(codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_eq(codehash32, st_kempty, 32) == 1 {
        if_code = st_kempty;
        if_code_len = 0;
        return IF_OK;
    }
    let ch = st_probe(st_ctab, st_ccap, codehash32, 32);
    let e = st_cent(ch);
    if e == 0 && st_fetch == 1 {
        e = st_back(ST_BK_CODE, codehash32, ch, 0);
    }
    if e == 0 {
        if_code = 0;
        if_code_len = 0;
        return IF_INVALID;
    }
    if_code = load64(e + 32);
    if_code_len = load64(e + 40);
    return IF_OK;
}

// 1 when account record a already has exactly this code: empty code under
// the empty code hash, or the code table's entry for its code hash holding
// these bytes (every entry is stored under its bytes' keccak).
fn st_code_same(a: u64, code: u64, code_len: u64) -> u64 {
    if load64(a + ST_A_EXISTS) == 0 {
        return 0;
    }
    if code_len == 0 {
        return st_eq(a + ST_A_CH, st_kempty, 32);
    }
    let h = st_probe(st_ctab, st_ccap, a + ST_A_CH, 32);
    let e = st_cent(h);
    if e == 0 || load64(e + 40) != code_len {
        return 0;
    }
    let c = load64(e + 32);
    let i = 0;
    while i + 8 <= code_len fuel 1099511627776 {
        if load64(c + i) != load64(code + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < code_len fuel 8 {
        if load8(c + i) != load8(code + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bk_state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_amk(addr20);
    if a == ST_FULL {
        return IF_UNAVAILABLE;
    }
    let ch = st_tmp + 320;
    if st_code_same(a, code, code_len) == 1 {
        // the account's code again (exec writes back every account it
        // loaded): its hash, without hashing the code again
        st_cp32(ch, a + ST_A_CH);
    } else {
        st_keccak256(code, code_len, ch);
    }
    if code_len > 0 {
        let h = st_probe(st_ctab, st_ccap, ch, 32);
        if st_cent(h) == 0 {
            let e = st_cnew_ent(ch, code_len, h);
            if e == ST_FULL {
                return IF_UNAVAILABLE;
            }
            rlp_copy(load64(e + 32), code, code_len);
            if st_fetch == 1 {
                st_back(ST_BK_NEWCODE, e, 0, 0);
            }
            if st_cnewn < ST_CN_CAP {
                store64(st_cnew + 8 * st_cnewn, e);
                st_cnewn = st_cnewn + 1;
            }
        }
    }
    st_touch(a);
    st_jacct(a);
    st_cp32(a + ST_A_CH, ch);
    st_dirty_a(a);
    return IF_OK;
}

// TIP-1108 config commitment (node/iface.tl): zero for a missing account.
// The tables only hold what this node wrote, so there is nothing to
// validate here (the extension rule applies where a leaf is decoded).
fn bk_state_config_commitment(addr20: u64, out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_aget(addr20);
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        st_zero32(out32);
        return IF_OK;
    }
    st_cp32(out32, a + ST_A_CC);
    return IF_OK;
}

fn bk_state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_amk(addr20);
    if a == ST_FULL {
        return IF_UNAVAILABLE;
    }
    st_touch(a);
    st_jacct(a);
    st_cp32(a + ST_A_CC, h32);
    st_dirty_a(a);
    return IF_OK;
}

// The account leaf's extension item (alloy-trie account-ext, Tempo's
// encode_config_commitment): nothing for a zero commitment, else the RLP
// string 0x00 || cc32 (0xa1, 0x00, 32 bytes). Returns the bytes written.
fn st_put_ext(p: u64, cc32: u64) -> u64 {
    if st_is_zero32(cc32) == 1 {
        return 0;
    }
    store8(p, 0xa1);
    store8(p + 1, 0);
    st_cp32(p + 2, cc32);
    return 34;
}

// SELFDESTRUCT: remove addr20's account and all of its storage (see the
// header). A missing account is left alone.
fn bk_state_destroy(addr20: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_aget(addr20);
    if a == 0 {
        return IF_OK;
    }
    if load64(a + ST_A_EXISTS) == 0 {
        return IF_OK;
    }
    if st_fetch == 1 {
        // the stored slots first, so the loop below clears every one
        st_back(ST_BK_LOADALL, a, 1, 0);
    }
    st_jacct(a);
    store64(a + ST_A_EXISTS, 0);
    store64(a + ST_A_WIPED, 1);
    store64(a + ST_A_NONCE, 0);
    st_zero32(a + ST_A_BAL);
    st_cp32(a + ST_A_CH, st_kempty);
    st_zero32(a + ST_A_CC);
    st_dirty_a(a);
    st_nwiped = st_nwiped + 1;
    if st_canary == 4 {
        return IF_OK;
    }
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_is_zero32(s + ST_S_VAL) == 0 {
            st_jslot(s);
            st_zero32(s + ST_S_VAL);
            st_dirty_s(s);
        }
        s = load64(s + ST_S_NEXT);
    }
    return IF_OK;
}

// EIP-161: delete a touched empty account (and anything in its storage).
fn state_delete_account(addr20: u64) -> u64 {
    return bk_state_destroy(addr20);
}

@total fn state_checkpoint() -> u64 {
    st_jep = wadd(st_jep, 1);
    return st_jn;
}

fn state_revert(cp: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if cp > st_jn {
        return IF_INVALID;
    }
    while st_jn > cp fuel 1099511627776 {
        st_jn = st_jn - 1;
        st_undo(st_j + ST_J_REC * st_jn);
    }
    st_jep = st_jep + 1;
    return IF_OK;
}

// Around the forks of workers that never touch the tries (node/import.tl
// imp_px_start): store/mpt_mem.tl mm_fork_skip. The other state backends
// have no trie pool and do nothing.
fn state_fork_skip(on: u64) -> u64 {
    return mm_fork_skip(on);
}

// A forked builder (node/propose.tl pr_fx_child): its trie inserts copy
// the paths they change into fresh pages instead of writing the ones it
// shares with its parent (store/mpt_mem.tl mm_cow_mark), and its new slot
// entries go in the overlay (st_x_on): each in the big table cost the
// builder a copy-on-write fault and a 4 KiB copy on a random page of it
// (one a new slot, ~8% of a build's time at 60k tx/s offered).
fn state_cow_own() -> u64 { st_x_on(); return mm_cow_mark(); }

fn state_root(out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_root_ok == 0 {
        if st_pmode == 1 {
            st_persist_root(st_root);
        } else {
            if mm_pp - mm_pool - mm_gap > mm_pool_size() / 4 * 3 {
                st_compact();
            }
            let saved = mpt_node_max;
            mpt_node_max = 1024;
            st_sync();
            mm_root_node = st_atrie;
            mm_root(st_root);
            mpt_node_max = saved;
        }
        st_root_ok = 1;
    }
    st_cp32(out32, st_root);
    return IF_OK;
}

fn st_commit_one() -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    st_persist_block();
    if st_nwiped > 0 {
        let j = 0;
        while j < st_jn fuel 1099511627776 {
            let r = st_j + ST_J_REC * j;
            if load64(r) == 1 {
                store64(load64(r + 8) + ST_A_WIPED, 0);
            }
            j = j + 1;
        }
    }
    st_nwiped = 0;
    st_cnewn = 0;
    st_jn = 0;
    st_jep = st_jep + 1;
    st_in_block = 0;
    if st_fetch == 1 { st_back(ST_BK_IDLE, 0, 0, 0); }
    return IF_OK;
}

fn bk_state_abort() -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_canary == 2 && st_jn > 0 {
        st_jn = st_jn - 1;
    }
    state_revert(0);
    st_persist_abort();
    st_nwiped = 0;
    st_in_block = 0;
    return IF_OK;
}

// --- incremental root (memory mode) -----------------------------------------

// 32 bytes at p as 64 nibbles at st_nib.
// Four bytes at a time: each byte spread to a 16-bit lane, then its high
// nibble into the lane's low byte and its low nibble into the high byte.
fn st_nibbles(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 4 {
        let w = load64(p + i);
        st_nib4(st_nib + 2 * i, w & 0xffffffff);
        st_nib4(st_nib + 2 * i + 8, w >> 32);
        i = i + 8;
    }
    return st_nib;
}

fn st_nib4(out: u64, x: u64) -> u64 {
    x = (x | (x << 16)) & 0x0000ffff0000ffff;
    x = (x | (x << 8)) & 0x00ff00ff00ff00ff;
    store64(out, ((x >> 4) & 0x000f000f000f000f) | ((x & 0x000f000f000f000f) << 8));
    return 0;
}

// Slot record s into its account's storage trie (zero deletes).
fn st_put_slot(s: u64) -> u64 {
    let v = st_tmp + 512;
    let a = load64(s + ST_S_ACCT);
    let w = rlp_put_uint_be_s(st_tmp, 1024, 512, s + ST_S_VAL, 32);
    if w == 1 && load8(v) == 0x80 {
        w = 0;
    }
    mm_root_node = load64(a + ST_A_SNODE);
    mm_put(st_nibbles(s + ST_S_HSLOT), 64, v, w);
    store64(a + ST_A_SNODE, mm_root_node);
    return 0;
}

// The account leaf of existing record a at buf[off..] of the span
// buf[0..cap); returns its length. Its
// storage root comes from the storage trie root's cached reference, so an
// account whose storage did not change re-encodes nothing there.
fn st_acct_enc(a: u64, buf: u64, cap: u64, off: u64) -> u64 {
    let sroot = st_tmp + 1024;
    let pay = st_tmp + 1088;
    mm_root_at(load64(a + ST_A_SNODE), sroot);
    // the payload in st_tmp[1088..1280)
    let p = pay;
    p = p + rlp_put_u64_s(st_tmp, 1280, p - st_tmp, load64(a + ST_A_NONCE));
    p = p + rlp_put_uint_be_s(st_tmp, 1280, p - st_tmp, a + ST_A_BAL, 32);
    p = p + rlp_put_bytes_s(st_tmp, 1280, p - st_tmp, sroot, 32);
    p = p + rlp_put_bytes_s(st_tmp, 1280, p - st_tmp, a + ST_A_CH, 32);
    p = p + st_put_ext(p, a + ST_A_CC);
    return mpt_wrap_s(buf, cap, off, pay, p - pay);
}

// Account record a into the account trie (missing deletes).
fn st_put_acct(a: u64) -> u64 {
    let acc = st_tmp + 1280;
    if load64(a + ST_A_EXISTS) == 1 {
        let l = st_acct_enc(a, st_tmp, 1536, 1280);
        mm_root_node = st_atrie;
        mm_put(st_nibbles(a + ST_A_HKEY), 64, acc, l);
    } else {
        mm_root_node = st_atrie;
        mm_put(st_nibbles(a + ST_A_HKEY), 64, acc, 0);
    }
    st_atrie = mm_root_node;
    return 0;
}

fn st_pw_slot(s: u64) -> u64 {
    return mm_pw_add(load64(load64(s + ST_S_ACCT) + ST_A_SNODE), s + ST_S_HSLOT);
}

const ST_SYNC_POP = 256;      // pool bytes an insert may take (a new leaf)
fn st_sync() -> u64 {
    st_tgen = st_tgen + 1;
    let i = 0;
    let ds = st_sync_order(st_ds, st_dsn, ST_S_HSLOT);
    // the pool pages the inserts below may take, faulted in at once
    mm_prefault(ST_SYNC_POP * (st_dsn + st_dan));
    // prefetch walks MM_PW_D - 1 inserts ahead (mm_pw_add)
    mm_pw_reset();
    while i + 1 < MM_PW_D && i < st_dsn fuel MM_PW_D {
        st_pw_slot(load64(ds + 8 * i));
        i = i + 1;
    }
    i = 0;
    while i < st_dsn fuel 1099511627776 {
        if i + MM_PW_D - 1 < st_dsn {
            st_pw_slot(load64(ds + 8 * (i + MM_PW_D - 1)));
        }
        let s = load64(ds + 8 * i);
        store64(s + ST_S_DIRTY, 0);
        st_put_slot(s);
        if st_canary != 3 {
            st_dirty_a(load64(s + ST_S_ACCT));
        }
        i = i + 1;
    }
    st_dsn = 0;
    // every changed storage trie's dirty nodes, hashed together
    mm_flush_begin();
    i = 0;
    while i < st_dan fuel 1099511627776 {
        let a = load64(st_da + 8 * i);
        if load64(a + ST_A_EXISTS) == 1 {
            mm_flush_add(load64(a + ST_A_SNODE));
        }
        i = i + 1;
    }
    mm_flush_run();
    i = 0;
    let da = st_sync_order(st_da, st_dan, ST_A_HKEY);
    mm_pw_reset();
    while i + 1 < MM_PW_D && i < st_dan fuel MM_PW_D {
        mm_pw_add(st_atrie, load64(da + 8 * i) + ST_A_HKEY);
        i = i + 1;
    }
    i = 0;
    while i < st_dan fuel 1099511627776 {
        if i + MM_PW_D - 1 < st_dan {
            mm_pw_add(st_atrie, load64(da + 8 * (i + MM_PW_D - 1)) + ST_A_HKEY);
        }
        let a = load64(da + 8 * i);
        store64(a + ST_A_DIRTY, 0);
        st_put_acct(a);
        i = i + 1;
    }
    st_dan = 0;
    return 0;
}

// The paths of slot records l[i..i + MM_PFW) (at most n) in their storage
// tries, and of account records into the account trie, walked together
// ahead of their inserts (mpt_mem.tl mm_pfw_go): prefetches only (the
// split-root processes' inserts, store/trie_async.tl).
fn st_pf_slots(l: u64, i: u64, n: u64) -> u64 {
    let j = i;
    while j < n && j < i + MM_PFW fuel MM_PFW {
        let s = load64(l + 8 * j);
        mm_pfw_add(load64(load64(s + ST_S_ACCT) + ST_A_SNODE), s + ST_S_HSLOT);
        j = j + 1;
    }
    mm_pfw_go();
    return 0;
}

fn st_pf_accts(l: u64, i: u64, n: u64) -> u64 {
    let j = i;
    while j < n && j < i + MM_PFW fuel MM_PFW {
        mm_pfw_add(st_atrie, load64(l + 8 * j) + ST_A_HKEY);
        j = j + 1;
    }
    mm_pfw_go();
    return 0;
}

// The n records at src in the order of their trie keys' first 12 bits (the
// key at offset off of each record), at st_dsrt, or src itself when n is
// small. Consecutive inserts then walk the trie's shared top levels while
// they are in the cache and its lower levels in address order (a trie
// loaded or compacted from sorted keys keeps neighbours close); the trie is
// the same in any order.
const ST_SYNC_SORT = 512;
fn st_sync_order(src: u64, n: u64, off: u64) -> u64 {
    if n < ST_SYNC_SORT {
        return src;
    }
    st_zero(st_scnt, 8 * 4096);
    let j = 0;
    while j < n fuel 1099511627776 {
        let r = load64(src + 8 * j) + off;
        let b = (load8(r) << 4) | (load8(r + 1) >> 4);
        store64(st_scnt + 8 * b, load64(st_scnt + 8 * b) + 1);
        j = j + 1;
    }
    let acc = 0;
    j = 0;
    while j < 4096 fuel 4096 {
        let c = load64(st_scnt + 8 * j);
        store64(st_scnt + 8 * j, acc);
        acc = acc + c;
        j = j + 1;
    }
    j = 0;
    while j < n fuel 1099511627776 {
        let e = load64(src + 8 * j);
        let r = e + off;
        let b = (load8(r) << 4) | (load8(r + 1) >> 4);
        let at = load64(st_scnt + 8 * b);
        store64(st_dsrt + 8 * at, e);
        store64(st_scnt + 8 * b, at + 1);
        j = j + 1;
    }
    return st_dsrt;
}

// The n slot records at st_srt into their account's storage trie. A large
// trie takes them grouped by the first 16 bits of their trie key (a
// counting sort), so the inserts of a group walk the same nodes below the
// top levels while those are in the cache; the trie is the same in any
// order.
const ST_SORT_MIN = 4096;
fn st_put_slots(n: u64) -> u64 {
    let j = 0;
    if n < ST_SORT_MIN {
        while j < n fuel 1099511627776 {
            st_put_slot(load64(st_srt + 8 * j));
            j = j + 1;
        }
        return 0;
    }
    st_zero(st_scnt, 8 * 65536);
    while j < n fuel 1099511627776 {
        let s = load64(st_srt + 8 * j);
        let b = (load8(s + ST_S_HSLOT) << 8) | load8(s + ST_S_HSLOT + 1);
        store64(st_scnt + 8 * b, load64(st_scnt + 8 * b) + 1);
        j = j + 1;
    }
    let acc = 0;
    j = 0;
    while j < 65536 fuel 65536 {
        let c = load64(st_scnt + 8 * j);
        store64(st_scnt + 8 * j, acc);
        acc = acc + c;
        j = j + 1;
    }
    j = 0;
    while j < n fuel 1099511627776 {
        let s = load64(st_srt + 8 * j);
        let b = (load8(s + ST_S_HSLOT) << 8) | load8(s + ST_S_HSLOT + 1);
        let at = load64(st_scnt + 8 * b);
        store64(st_srt2 + 8 * at, s);
        store64(st_scnt + 8 * b, at + 1);
        j = j + 1;
    }
    j = 0;
    while j < n fuel 1099511627776 {
        st_put_slot(load64(st_srt2 + 8 * j));
        j = j + 1;
    }
    return 0;
}

// Rebuild every trie from the tables in a fresh mpt_mem pool (mpt_mem never
// frees: replaced values and nodes stay allocated). Safe at any point, also
// mid-block: the journal holds records, not trie nodes. state_root calls it
// when the pool is three quarters full. Memory mode only.
fn st_compact() -> u64 {
    st_tgen = st_tgen + 1;
    let saved = mpt_node_max;
    mpt_node_max = 1024;
    mm_reset();
    st_atrie = 0;
    st_dan = 0;
    st_dsn = 0;
    if st_need_hash == 1 {
        if st_par_w < 2 || st_sfd == 0 || st_par_hash(st_par_w) != 0 {
            st_hash_range(0, st_sn);
        }
        st_need_hash = 0;
    }
    if st_par_w > 1 && st_pcnt != 0 && st_compact_par() == 0 {
        let j = 0;
        while j < st_an fuel 1099511627776 {
            let a = st_aslab + ST_A_SIZE * j;
            if load64(a + ST_A_EXISTS) == 1 {
                st_put_acct(a);
            }
            j = j + 1;
        }
        mpt_node_max = saved;
        st_root_ok = 0;
        return 0;
    }
    mm_reset();
    // every storage trie first, then all of their dirty nodes hashed as
    // one flush (8 at a time across tries), then the accounts
    mm_flush_begin();
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        store64(a + ST_A_DIRTY, 0);
        store64(a + ST_A_SNODE, 0);
        let s = load64(a + ST_A_SLOTS);
        let n = 0;
        while s != 0 fuel 1099511627776 {
            store64(s + ST_S_DIRTY, 0);
            store64(st_srt + 8 * n, s);
            n = n + 1;
            s = load64(s + ST_S_NEXT);
        }
        if load64(a + ST_A_EXISTS) == 1 {
            st_put_slots(n);
            mm_flush_add(load64(a + ST_A_SNODE));
        }
        i = i + 1;
    }
    mm_flush_run();
    i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        if load64(a + ST_A_EXISTS) == 1 {
            st_put_acct(a);
        }
        i = i + 1;
    }
    mpt_node_max = saved;
    st_root_ok = 0;
    return 0;
}

// --- parallel rebuild (memory mode, a snapshot load) ------------------------
// st_par_w > 1 workers (set by a loader that gave every account's slot count
// with st_load_count) make the next st_compact build the storage tries in
// forked processes: the node pool is mapped shared (a memfd) over
// [mm_pool, mm_pool + the regions) while they run, each worker inserts and
// hashes its tasks' tries in a region of its own, and the parent then maps
// the same pages private again (copy on write from here on, as for the
// forked replay chunks) and takes each trie's root from a shared result.
// A task is one account's trie, or one of the 16 subtries under the root
// branch of an account with ST_PAR_SPLIT slots or more (its keys without
// their first nibble: the same nodes as in the whole trie, whose root the
// parent makes as a branch over them), handed to the least loaded worker.
// The account trie is built after them in the parent. A failed worker (a
// full region) falls back to the serial build; the tries are the same.
const ST_PAR_SPLIT = 65536;
var st_par_split: u64;      // the split size (0: ST_PAR_SPLIT; tests use small ones)
const ST_PAR_MAX = 64;
const ST_PAR_BPS = 640;     // pool bytes per slot a region gets (about 2x)
var st_par_w: u64;
var st_pcnt: u64;           // 8 per account record: its slot count
var st_tk: u64;             // shared: 4 words per task: account, nibble (16: whole), owner, root
var st_tkn: u64;
var st_preg: [u64; 64];     // region starts, then (shared st_pres) bytes used
var st_plen: [u64; 64];
var st_ppid: [u64; 64];
var st_pload: [u64; 64];  // slots per worker
var st_pres: u64;           // shared: 8 per worker, bytes used + 1 (0: failed)

// A loader that leaves the slots' trie keys unhashed (st_need_hash, the
// parallel path) has them hashed by st_compact first: in st_par_w forked
// workers over contiguous ranges of the slot slab, which st_share_slab
// maps shared (a memfd) before the load's first slot, or here in one
// process. The slab is mapped private again after the rebuild.
var st_need_hash: u64;
var st_sfd: u64;            // the slab's memfd while shared (0: private)
var st_slen: u64;
var st_hsrc: u64;           // 8 x SN-sized batches of keccak256_many
var st_hlen: u64;
var st_hdst: u64;
const ST_HB = 4096;

// 0: the slot slab is shared until st_unshare_slab; 1: not (left private).
fn st_share_slab() -> u64 {
    if st_sfd != 0 || st_sn != 0 {
        return 1;
    }
    let len = (ST_S_SIZE * st_cfg_slots + 8 + 4095) / 4096 * 4096;
    let nm = st_tmp + 1536;
    store64(nm, 0x62616c7374736c74);
    store64(nm + 8, 0);
    let fd = syscall6(319, nm, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 1;
    }
    if syscall6(77, fd, len, 0, 0, 0, 0) != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 1;
    }
    // MAP_SHARED | MAP_FIXED
    if syscall6(9, st_sslab, len, 3, 0x11, fd, 0) != st_sslab {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 1;
    }
    st_sfd = fd;
    st_slen = len;
    return 0;
}

fn st_unshare_slab() -> u64 {
    if st_sfd == 0 {
        return 0;
    }
    // MAP_PRIVATE | MAP_FIXED | MAP_NORESERVE: the same pages, copy on write
    syscall6(9, st_sslab, st_slen, 3, 0x4012, st_sfd, 0);
    syscall6(3, st_sfd, 0, 0, 0, 0, 0);
    syscall6(28, st_sslab, st_slen, 14, 0, 0, 0);
    if st_nocow == 1 && st_sn > 0 {
        // TL_NOCOW: every loaded record's page mapped now (MADV_POPULATE_READ), not one fault per
        // 64 KiB as blocks first read them, and one page written so the mapping has its anonymous
        // side and forks copy its page tables: the root verifier and TL_PARX workers fault none in
        syscall6(28, st_sslab, (ST_S_SIZE * st_sn + 4095) / 4096 * 4096, 22, 0, 0, 0);
        store64(st_sslab + ST_S_NEXT, load64(st_sslab + ST_S_NEXT));
    }
    st_sfd = 0;
    return 0;
}

// keccak(slot) into the slot records lo..hi of the slab.
@once fn st_hash_range(lo: u64, hi: u64) -> u64 {
    if st_hsrc == 0 {
        st_hsrc = mmap(24 * ST_HB);
        st_hlen = st_hsrc + 8 * ST_HB;
        st_hdst = st_hlen + 8 * ST_HB;
    }
    let i = lo;
    while i < hi fuel 1099511627776 {
        let m = hi - i;
        if m > ST_HB {
            m = ST_HB;
        }
        let q = 0;
        while q < m fuel ST_HB {
            let s = st_sslab + ST_S_SIZE * (i + q);
            store64(st_hsrc + 8 * q, s + ST_S_RAW);
            store64(st_hlen + 8 * q, 32);
            store64(st_hdst + 8 * q, s + ST_S_HSLOT);
            q = q + 1;
        }
        keccak256_many(m, st_hsrc, st_hlen, st_hdst);
        i = i + m;
    }
    return 0;
}

// In a forked hashing worker, first: SIGKILL when its parent pp dies
// (PR_SET_PDEATHSIG), and exit when pp died before the prctl.
fn st_pdeath(pp: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    if syscall6(110, 0, 0, 0, 0, 0, 0) != pp {
        syscall6(231, 9, 0, 0, 0, 0, 0);
    }
    return 0;
}

// 0: every slot hashed by nw workers.
fn st_par_hash(nw: u64) -> u64 {
    if nw > ST_PAR_MAX {
        nw = ST_PAR_MAX;
    }
    let ok = 1;
    let w = 0;
    let me = syscall6(39, 0, 0, 0, 0, 0, 0);
    while w < nw fuel ST_PAR_MAX {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            st_pdeath(me);
            st_hash_range(st_sn * w / nw, st_sn * (w + 1) / nw);
            syscall6(231, 0, 0, 0, 0, 0, 0);
        }
        if slt(pid, 0) == 1 {
            ok = 0;
            st_ppid[w] = 0;
        } else {
            st_ppid[w] = pid;
        }
        w = w + 1;
    }
    let st = st_tmp + 1600;
    w = 0;
    while w < nw fuel ST_PAR_MAX {
        if st_ppid[w] != 0 {
            store64(st, 0);
            while syscall6(61, st_ppid[w], st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            if (load64(st) & 65535) != 0 {
                ok = 0;
            }
        }
        w = w + 1;
    }
    return 1 - ok;
}

fn st_load_count(a: u64, k: u64) -> u64 {
    if st_pcnt == 0 {
        st_pcnt = mmap(8 * st_cfg_acc + 8);
    }
    store64(st_pcnt + 8 * ((a - st_aslab) / ST_A_SIZE), k);
    return 0;
}

// Slots of account a whose trie key's first nibble is in mask (bit g) into
// subtries keyed by the other 63 nibbles; task t0 + g gets subtrie g's root.
fn st_put_sub(a: u64, mask: u64, t0: u64) -> u64 {
    let n = 0;
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if ((mask >> (load8(s + ST_S_HSLOT) >> 4)) & 1) == 1 {
            store64(st_srt + 8 * n, s);
            n = n + 1;
        }
        s = load64(s + ST_S_NEXT);
    }
    // grouped by the first 16 bits of the key (so by the first nibble)
    st_zero(st_scnt, 8 * 65536);
    let j = 0;
    while j < n fuel 1099511627776 {
        let s2 = load64(st_srt + 8 * j);
        let b = (load8(s2 + ST_S_HSLOT) << 8) | load8(s2 + ST_S_HSLOT + 1);
        store64(st_scnt + 8 * b, load64(st_scnt + 8 * b) + 1);
        j = j + 1;
    }
    let acc = 0;
    j = 0;
    while j < 65536 fuel 65536 {
        let c = load64(st_scnt + 8 * j);
        store64(st_scnt + 8 * j, acc);
        acc = acc + c;
        j = j + 1;
    }
    j = 0;
    while j < n fuel 1099511627776 {
        let s2 = load64(st_srt + 8 * j);
        let b = (load8(s2 + ST_S_HSLOT) << 8) | load8(s2 + ST_S_HSLOT + 1);
        let at = load64(st_scnt + 8 * b);
        store64(st_srt2 + 8 * at, s2);
        store64(st_scnt + 8 * b, at + 1);
        j = j + 1;
    }
    let v = st_tmp + 512;
    let cur = 16;
    mm_root_node = 0;
    j = 0;
    while j < n fuel 1099511627776 {
        let s2 = load64(st_srt2 + 8 * j);
        let g = load8(s2 + ST_S_HSLOT) >> 4;
        if g != cur {
            if cur != 16 {
                store64(st_tk + 32 * (t0 + cur) + 24, mm_root_node);
            }
            cur = g;
            mm_root_node = 0;
        }
        let w = rlp_put_uint_be_s(st_tmp, 1024, 512, s2 + ST_S_VAL, 32);
        if w == 1 && load8(v) == 0x80 {
            w = 0;
        }
        mm_put(st_nibbles(s2 + ST_S_HSLOT) + 1, 63, v, w);
        j = j + 1;
    }
    if cur != 16 {
        store64(st_tk + 32 * (t0 + cur) + 24, mm_root_node);
    }
    return 0;
}

// Worker w: its tasks' tries in its region, hashed in one flush.
fn st_par_work(w: u64) -> u64 {
    mm_pp = st_preg[w];
    mm_hw = mm_pp;
    mm_lim = mm_pp + st_plen[w];
    mm_flush_begin();
    let t = 0;
    while t < st_tkn fuel 1099511627776 {
        let e = st_tk + 32 * t;
        let a = load64(e);
        if load64(e + 8) == 16 {
            if load64(e + 16) == w {
                store64(a + ST_A_SNODE, 0);
                let s = load64(a + ST_A_SLOTS);
                let n = 0;
                while s != 0 fuel 1099511627776 {
                    store64(st_srt + 8 * n, s);
                    n = n + 1;
                    s = load64(s + ST_S_NEXT);
                }
                st_put_slots(n);
                store64(e + 24, load64(a + ST_A_SNODE));
                mm_flush_add(load64(a + ST_A_SNODE));
            }
            t = t + 1;
        } else {
            // the 16 tasks of a split account, together
            let mask = 0;
            let g = 0;
            while g < 16 fuel 16 {
                if load64(st_tk + 32 * (t + g) + 16) == w {
                    mask = mask | (1 << g);
                }
                g = g + 1;
            }
            if mask != 0 {
                st_put_sub(a, mask, t);
                g = 0;
                while g < 16 fuel 16 {
                    let r = load64(st_tk + 32 * (t + g) + 24);
                    if ((mask >> g) & 1) == 1 && r != 0 {
                        mm_flush_add(r);
                    }
                    g = g + 1;
                }
            }
            t = t + 16;
        }
    }
    mm_flush_run();
    store64(st_pres + 8 * w, mm_pp - st_preg[w] + 1);
    return 0;
}

// 0 done; 1 not done (nothing changed that st_compact does not redo).
fn st_compact_par() -> u64 {
    let nw = st_par_w;
    if nw > ST_PAR_MAX {
        nw = ST_PAR_MAX;
    }
    let split = st_par_split;
    if split == 0 {
        split = ST_PAR_SPLIT;
    }
    // the tasks
    let nt = 0;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        let k = load64(st_pcnt + 8 * i);
        store64(a + ST_A_DIRTY, 0);
        store64(a + ST_A_SNODE, 0);
        if load64(a + ST_A_EXISTS) == 1 && k > 0 {
            if k >= split {
                nt = nt + 16;
            } else {
                nt = nt + 1;
            }
        }
        i = i + 1;
    }
    // MAP_SHARED | MAP_ANONYMOUS
    let tsz = 32 * nt + 8 * ST_PAR_MAX + 64;
    st_tk = syscall6(9, 0, tsz, 3, 0x21, wsub(0, 1), 0);
    if slt(st_tk, 0) == 1 {
        return 1;
    }
    st_pres = st_tk + 32 * nt;
    let w = 0;
    while w < nw fuel ST_PAR_MAX {
        st_pload[w] = 0;
        w = w + 1;
    }
    // each task to the least loaded worker, in record order
    st_tkn = 0;
    i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        let k = load64(st_pcnt + 8 * i);
        if load64(a + ST_A_EXISTS) == 1 && k > 0 {
            let parts = 1;
            if k >= split {
                parts = 16;
            }
            let g = 0;
            while g < parts fuel 16 {
                let best = 0;
                w = 1;
                while w < nw fuel ST_PAR_MAX {
                    if st_pload[w] < st_pload[best] {
                        best = w;
                    }
                    w = w + 1;
                }
                st_pload[best] = st_pload[best] + k / parts + 1;
                let e = st_tk + 32 * st_tkn;
                store64(e, a);
                if parts == 1 {
                    store64(e + 8, 16);
                } else {
                    store64(e + 8, g);
                }
                store64(e + 16, best);
                store64(e + 24, 0);
                st_tkn = st_tkn + 1;
                g = g + 1;
            }
        }
        i = i + 1;
    }
    // the regions, at most the pool (mm_pool_size) in all
    let tot = 0;
    w = 0;
    while w < nw fuel ST_PAR_MAX {
        st_preg[w] = mm_pool + tot;
        let len = (st_pload[w] * ST_PAR_BPS + 16777216) / 2097152 * 2097152;
        st_plen[w] = len;
        tot = tot + len;
        w = w + 1;
    }
    if tot > mm_pool_size() {
        syscall6(11, st_tk, tsz, 0, 0, 0, 0);
        return 1;
    }
    // memfd_create, ftruncate, then mapped shared over the pool's start
    let nm = st_tmp + 1536;
    store64(nm, 0x6c6f6f706d6d6c74);
    store64(nm + 8, 0);
    let fd = syscall6(319, nm, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        syscall6(11, st_tk, tsz, 0, 0, 0, 0);
        return 1;
    }
    syscall6(77, fd, tot, 0, 0, 0, 0);
    // MAP_SHARED | MAP_FIXED
    syscall6(9, mm_pool, tot, 3, 0x11, fd, 0);
    let ok = 1;
    w = 0;
    let me = syscall6(39, 0, 0, 0, 0, 0, 0);
    while w < nw fuel ST_PAR_MAX {
        let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            st_pdeath(me);
            st_par_work(w);
            syscall6(231, 0, 0, 0, 0, 0, 0);
        }
        if slt(pid, 0) == 1 {
            ok = 0;
            st_ppid[w] = 0;
        } else {
            st_ppid[w] = pid;
        }
        w = w + 1;
    }
    let st = st_tmp + 1600;
    w = 0;
    while w < nw fuel ST_PAR_MAX {
        if st_ppid[w] != 0 {
            store64(st, 0);
            while syscall6(61, st_ppid[w], st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            if (load64(st) & 65535) != 0 || load64(st_pres + 8 * w) == 0 {
                ok = 0;
            }
        }
        w = w + 1;
    }
    // the same pages private again: MAP_PRIVATE | MAP_FIXED | MAP_NORESERVE
    syscall6(9, mm_pool, tot, 3, 0x4012, fd, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    syscall6(28, mm_pool, tot, 14, 0, 0, 0);
    if ok == 0 {
        // the pool past tot is untouched; mm_reset in st_compact starts over
        mm_hw = mm_pool + tot;
        syscall6(11, st_tk, tsz, 0, 0, 0, 0);
        return 1;
    }
    // the parent's allocations after the last region's used bytes
    let gap = 0;
    w = 0;
    while w + 1 < nw fuel ST_PAR_MAX {
        gap = gap + st_plen[w] - (load64(st_pres + 8 * w) - 1);
        w = w + 1;
    }
    mm_pp = st_preg[nw - 1] + load64(st_pres + 8 * (nw - 1)) - 1;
    mm_gap = gap;
    if st_nocow == 1 {
        // TL_NOCOW: the regions' nodes mapped now (MADV_POPULATE_READ), as
        // for the slot slab (st_unshare_slab): otherwise this process and
        // every one it forks (the root processes, store/trie_async.tl)
        // fault each 64 KiB of the memfd's pages in as a flush first reads
        // them; one word written gives the mapping its anonymous side, so
        // forks copy these page tables
        w = 0;
        while w < nw fuel ST_PAR_MAX {
            let u = (load64(st_pres + 8 * w) - 1 + 4095) / 4096 * 4096;
            if u > 0 {
                syscall6(28, st_preg[w], u, 22, 0, 0, 0);
            }
            w = w + 1;
        }
        store64(mm_pool, load64(mm_pool));
    }
    if mm_hw < mm_pool + tot {
        mm_hw = mm_pool + tot;
    }
    // every storage trie's root: a whole trie's, or a branch over 16 subtries
    mm_flush_begin();
    let t = 0;
    while t < st_tkn fuel 1099511627776 {
        let e = st_tk + 32 * t;
        let a = load64(e);
        if load64(e + 8) == 16 {
            store64(a + ST_A_SNODE, load64(e + 24));
            t = t + 1;
        } else {
            let all = 1;
            let g = 0;
            while g < 16 fuel 16 {
                if load64(st_tk + 32 * (t + g) + 24) == 0 {
                    all = 0;
                }
                g = g + 1;
            }
            if all == 1 {
                let b = mm_node(MM_BRANCH);
                g = 0;
                while g < 16 fuel 16 {
                    mm_set(b, MM_CH + g, load64(st_tk + 32 * (t + g) + 24));
                    g = g + 1;
                }
                mm_set(b, MM_DM, 65535);
                store64(a + ST_A_SNODE, b);
            } else {
                // a nibble with no slot: the whole trie here
                store64(a + ST_A_SNODE, 0);
                let s = load64(a + ST_A_SLOTS);
                let n = 0;
                while s != 0 fuel 1099511627776 {
                    store64(st_srt + 8 * n, s);
                    n = n + 1;
                    s = load64(s + ST_S_NEXT);
                }
                st_put_slots(n);
            }
            mm_flush_add(load64(a + ST_A_SNODE));
            t = t + 16;
        }
    }
    mm_flush_run();
    syscall6(11, st_tk, tsz, 0, 0, 0, 0);
    st_tk = 0;
    return 0;
}

// The same root recomputed from scratch over the tables (state_root.tl).
fn state_root_full(out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    sr_begin();
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        if load64(a + ST_A_EXISTS) == 1 {
            sr_account(a + ST_A_ADDR, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH);
            sr_account_ext(a + ST_A_CC);
            let s = load64(a + ST_A_SLOTS);
            while s != 0 fuel 1099511627776 {
                sr_slot(s + ST_S_RAW, s + ST_S_VAL);
                s = load64(s + ST_S_NEXT);
            }
        }
        i = i + 1;
    }
    sr_root(out32);
    return IF_OK;
}

// Counts for reports: accounts and slot records held, writes refused.
@total fn st_stats_accounts() -> u64 { return st_an; }
@total fn st_stats_slots() -> u64 { return st_sn; }
@total fn st_stats_full() -> u64 { return st_n_full; }


// --- persistence hooks (state_kv.tl; drivers/state_kv_stub.tl is the
// memory-only no-op) ---------------------------------------------------------
// st_persist_root(out32): the root in persisted mode (state_root calls it
// whenever a write happened since the last one). st_persist_block():
// st_commit_one calls it while the journal still lists every record the
// block changed and st_ds / WIPED are still set; it writes the block's net
// changes as one kv commit. st_persist_abort(): bk_state_abort calls it after
// the revert. st_cnew lists the code entries created since the last commit
// (also by aborted blocks: code is never undone), so the next commit
// persists them; past ST_CN_CAP the rest stay memory-only (logged by
// state_kv.tl).

// Clear the cell of table tab (cap) holding record e (key kl bytes at e +
// ko): scans from its home cell without stopping at holes, so cells can be
// cleared in any order.
@span(tab, cap * 8) fn st_unlink(tab: u64, cap: u64, e: u64, ko: u64, kl: u64) -> u64 {
    let m = cap - 1;
    let h = st_hidx(e + ko, kl) & m;
    let n = 0;
    while n < cap fuel 1099511627776 {
        if h >= cap {
            return 0;
        }
        if load64(tab + 8 * h) == e {
            store64(tab + 8 * h, 0);
            return 0;
        }
        h = (h + 1) & m;
        n = n + 1;
    }
    return 0;
}

// Back to an empty state, reusing every slab and table (a store reopened
// in the same process, as the crash DST does after each power loss):
// clears only the table cells the records use.
fn st_tab_reset() -> u64 {
    if st_ready == 0 {
        return st_init();
    }
    st_q_flush();
    let i = 0;
    while i < st_an fuel 1099511627776 {
        st_unlink(st_atab, st_acap, st_aslab + ST_A_SIZE * i, 0, 32);
        i = i + 1;
    }
    i = 0;
    while i < st_sn fuel 1099511627776 {
        st_unlink(st_stab, st_scap, st_sslab + ST_S_SIZE * i, 0, 40);
        i = i + 1;
    }
    i = 0;
    while i < st_cn fuel 1099511627776 {
        st_unlink(st_ctab, st_ccap, st_cslab + ST_C_SIZE * i, 0, 32);
        i = i + 1;
    }
    st_an = 0;
    st_sn = 0;
    st_cn = 0;
    st_cbn = 0;
    st_jn = 0;
    st_jep = st_jep + 1;
    st_mem_a = 0;
    st_dan = 0;
    st_dsn = 0;
    st_cnewn = 0;
    st_nwiped = 0;
    mm_reset();
    st_atrie = 0;
    st_tgen = st_tgen + 1;
    st_root_ok = 0;
    st_in_block = 0;
    st_number = 0;
    st_pmode = 0;
    return 0;
}

// Loaders for state_open: an existing account (its trie key already known,
// so no hashing), a slot of account record a, a code blob. No journal, no
// dirty marks: the caller runs st_load_done() once everything is loaded.
// Each returns ST_FULL (0) when its slab is used up.
fn st_load_acct(addr20: u64, hkey32: u64, nonce: u64, bal32: u64, ch32: u64) -> u64 {
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    let e = st_aent(h);
    if e == 0 {
        e = st_anew(h);
        if e == ST_FULL {
            return ST_FULL;
        }
    }
    st_cp32(e + ST_A_HKEY, hkey32);
    store64(e + ST_A_EXISTS, 1);
    store64(e + ST_A_NONCE, nonce);
    st_cp32(e + ST_A_BAL, bal32);
    st_cp32(e + ST_A_CH, ch32);
    st_zero32(e + ST_A_CC);
    return e;
}

// The config commitment of a record st_load_acct returned (loaders only:
// no journal, no dirty mark).
fn st_load_cc(e: u64, cc32: u64) -> u64 {
    st_cp32(e + ST_A_CC, cc32);
    return 0;
}

fn st_load_slot(a: u64, slot32: u64, hslot32: u64, val32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let c = st_sfind(k, 1);
    let e = load64(c);
    if e == 0 {
        e = st_snew(a, slot32, c);
        if e == ST_FULL {
            return ST_FULL;
        }
    }
    st_cp32(e + ST_S_HSLOT, hslot32);
    st_cp32(e + ST_S_VAL, val32);
    return e;
}

// A code entry of len bytes for hash ch32; returns where to copy the code,
// 0 when full.
fn st_load_code(ch32: u64, len: u64) -> u64 {
    let h = st_probe(st_ctab, st_ccap, ch32, 32);
    let e = st_cent(h);
    if e != 0 {
        return load64(e + 32);
    }
    e = st_cnew_ent(ch32, len, h);
    if e == ST_FULL {
        return 0;
    }
    return load64(e + 32);
}

// Loading done: block number; memory mode rebuilds every trie.
fn st_load_done(number: u64) -> u64 {
    st_number = number;
    st_jn = 0;
    st_jep = st_jep + 1;
    st_in_block = 0;
    if st_pmode == 0 {
        st_compact();
    }
    st_unshare_slab();
    st_root_ok = 0;
    return 0;
}

// --- deltas (memory mode): what changed since a point --------------------
// st_track_begin() starts recording every account and slot record a write
// or revert marks dirty (st_dirty_a / st_dirty_s) and the code entries
// created from now on; node/snap.tl writes them as a delta snapshot, and
// st_delta_acct / st_delta_slot apply one over the same base state, as
// writes the next state_root folds into the tries.

fn st_bit_set(m: u64, i: u64) -> u64 {
    let w = m + 8 * (i >> 6);
    store64(w, load64(w) | (1 << (i & 63)));
    return 0;
}

fn st_track_begin() -> u64 {
    if st_trk_a == 0 {
        st_trk_a = mmap(st_cfg_acc / 8 + 16);
        st_trk_s = mmap(st_cfg_slots / 8 + 16);
    }
    st_trk = 1;
    st_trk_cn = st_cn;
    return 0;
}

// Account addr20's fields as given (exists 0: missing), marked dirty; the
// record, 0 when the slab is full.
fn st_delta_acct(addr20: u64, exists: u64, nonce: u64, bal32: u64, ch32: u64, cc32: u64) -> u64 {
    let a = st_amk(addr20);
    if a == ST_FULL {
        return 0;
    }
    store64(a + ST_A_EXISTS, exists);
    store64(a + ST_A_NONCE, nonce);
    st_cp32(a + ST_A_BAL, bal32);
    st_cp32(a + ST_A_CH, ch32);
    st_cp32(a + ST_A_CC, cc32);
    st_dirty_a(a);
    return a;
}

// Slot slot32 of account record a set to val32 (zero: out of the trie),
// marked dirty; 0 when the slab is full.
fn st_delta_slot(a: u64, slot32: u64, val32: u64) -> u64 {
    let s = st_smk(a, slot32);
    if s == ST_FULL {
        return 0;
    }
    st_cp32(s + ST_S_VAL, val32);
    st_dirty_s(s);
    st_dirty_a(a);
    return s;
}

// --- memory images (memory mode) ---------------------------------------------
// With st_fix, the state between blocks is its regions' used bytes plus a
// few words: st_img_words(w) writes ST_IMG_W words at w (the layout's
// fingerprint, the globals, then each region's address and used bytes),
// node/snap.tl writes the regions after them; a process whose fingerprint
// matches (st_img_same) reads or maps (st_img_mapped) the regions back
// over its own and st_img_take sets the globals. Nothing is parsed, hashed or rebuilt: the tries come
// back with their cached references, and the state root the caller then
// asks for is the account trie root's. ST_IMG_VER changes with the meaning
// of any record or node word (the sizes alone are in the fingerprint).
const ST_IMG_VER = 1;
const ST_IMG_FP = 16;     // fingerprint words
const ST_IMG_G = 16;      // globals
const ST_IMG_R = 8;       // regions: account and slot tables and slabs, code table, slab and bytes, node pool
const ST_IMG_W = 64;      // ST_IMG_FP + ST_IMG_G + 2 * ST_IMG_R

// 1 for the regions an image load maps (copy on write, faulted in from
// the page cache as blocks touch them) instead of reading: the slot slab
// and the node pool, the bulk of it; the tables, probed at random, are
// read into their huge-page memory.
@total fn st_img_mapped(r: u64) -> u64 {
    if r == 3 || r == 7 {
        return 1;
    }
    return 0;
}

// 1 when the state can be imaged now: fixed addresses, memory mode,
// between blocks, every trie hashed and nothing dirty.
@total fn st_img_ready() -> u64 {
    if st_ready == 0 || st_fix == 0 || st_pmode != 0 || st_in_block != 0 || st_sfd != 0 {
        return 0;
    }
    if st_jn != 0 || st_dan != 0 || st_dsn != 0 || st_root_ok == 0 {
        return 0;
    }
    return 1;
}

fn st_img_fp(w: u64) -> u64 {
    store64(w, ST_IMG_VER);
    store64(w + 8, ST_A_SIZE);
    store64(w + 16, ST_S_SIZE);
    store64(w + 24, ST_C_SIZE);
    store64(w + 32, st_acap);
    store64(w + 40, st_scap);
    store64(w + 48, st_ccap);
    store64(w + 56, st_cfg_acc);
    store64(w + 64, st_cfg_slots);
    store64(w + 72, st_cfg_codes);
    store64(w + 80, st_cfg_cbytes);
    store64(w + 88, mm_map());
    store64(w + 96, ST_FIX);
    store64(w + 104, st_fix);
    store64(w + 112, 0);
    store64(w + 120, 0);
    return 0;
}

fn st_img_words(w: u64) -> u64 {
    st_q_flush();
    st_img_fp(w);
    let g = w + 8 * ST_IMG_FP;
    store64(g, st_an);
    store64(g + 8, st_sn);
    store64(g + 16, st_cn);
    store64(g + 24, st_cbn);
    store64(g + 32, st_atrie);
    store64(g + 40, st_number);
    store64(g + 48, st_jep);
    store64(g + 56, mm_pp);
    // the pool past mm_pp is written as zero (mm_node reads a fresh node
    // there as zeroed), so the image ends at mm_pp
    store64(g + 64, mm_pp);
    store64(g + 72, mm_gap);
    st_cp32(g + 80, st_root);
    store64(g + 112, 0);
    store64(g + 120, 0);
    let r = g + 8 * ST_IMG_G;
    store64(r, st_atab);
    store64(r + 8, 8 * st_acap);
    store64(r + 16, st_aslab);
    store64(r + 24, ST_A_SIZE * st_an);
    store64(r + 32, st_stab);
    store64(r + 40, 8 * st_scap);
    store64(r + 48, st_sslab);
    store64(r + 56, ST_S_SIZE * st_sn);
    store64(r + 64, st_ctab);
    store64(r + 72, 8 * st_ccap);
    store64(r + 80, st_cslab);
    store64(r + 88, ST_C_SIZE * st_cn);
    store64(r + 96, st_cbytes);
    store64(r + 104, st_cbn);
    store64(r + 112, mm_pool);
    store64(r + 120, 0);
    if mm_pp > mm_pool {
        store64(r + 120, mm_pp - mm_pool);
    }
    return 0;
}

// 0 when the words at w were written by this layout, into an empty state
// whose regions are where they say and big enough; 1 otherwise.
fn st_img_same(w: u64) -> u64 {
    if st_ready == 0 || st_fix == 0 || st_an != 0 || st_sn != 0 || st_cn != 0 {
        return 1;
    }
    let mine = st_tmp + 2048;
    st_img_words(mine);
    let i = 0;
    while i < ST_IMG_FP fuel ST_IMG_FP {
        if load64(w + 8 * i) != load64(mine + 8 * i) {
            return 1;
        }
        i = i + 1;
    }
    let r = 8 * (ST_IMG_FP + ST_IMG_G);
    i = 0;
    while i < ST_IMG_R fuel ST_IMG_R {
        if load64(w + r + 16 * i) != load64(mine + r + 16 * i) {
            return 1;
        }
        i = i + 1;
    }
    let g = w + 8 * ST_IMG_FP;
    if load64(g) > st_cfg_acc || load64(g + 8) > st_cfg_slots || load64(g + 16) > st_cfg_codes || load64(g + 24) > st_cfg_cbytes {
        return 1;
    }
    if load64(g + 56) < mm_pool || load64(g + 64) < load64(g + 56) || load64(g + 64) > mm_pool + mm_map() {
        return 1;
    }
    return 0;
}

// The globals of the words at w (st_img_same 0), once the regions are
// mapped; the root is computed again by the next state_root.
fn st_img_take(w: u64) -> u64 {
    let g = w + 8 * ST_IMG_FP;
    st_an = load64(g);
    st_sn = load64(g + 8);
    st_cn = load64(g + 16);
    st_cbn = load64(g + 24);
    st_atrie = load64(g + 32);
    st_tgen = st_tgen + 1;
    st_number = load64(g + 40);
    st_jep = load64(g + 48) + 1;
    mm_pp = load64(g + 56);
    mm_hw = load64(g + 64);
    mm_gap = load64(g + 72);
    mm_lim = mm_pool + mm_map();
    mm_root_node = 0;
    // the rest of mm_pp's page came from the image: zero, as past mm_hw
    let z = mm_pp;
    while (z & 4095) != 0 fuel 4096 {
        store8(z, 0);
        z = z + 1;
    }
    st_mem_a = 0;
    st_jn = 0;
    st_dan = 0;
    st_dsn = 0;
    st_cnewn = 0;
    st_nwiped = 0;
    st_in_block = 0;
    st_root_ok = 0;
    return 0;
}

// st_delta_slot with the slot's trie key hslot32 given.
fn st_delta_slot_h(a: u64, slot32: u64, hslot32: u64, val32: u64) -> u64 {
    let s = st_smk_h(a, slot32, hslot32);
    if s == ST_FULL {
        return 0;
    }
    st_cp32(s + ST_S_VAL, val32);
    st_dirty_s(s);
    st_dirty_a(a);
    return s;
}
@legacy;
