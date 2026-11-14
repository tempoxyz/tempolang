// The node's state seam (src-tl/node/iface.tl: state_*) over tl-store, in
// tl0. Prefix st_ (and the iface's state_* names). Build after
// store/keccak.tl, store/rlp.tl, store/mpt.tl, store/mpt_mem.tl,
// store/state_root.tl and after a file declaring IF_OK, IF_UNAVAILABLE,
// IF_INVALID, if_nonce, if_code and if_code_len (node/iface.tl minus its
// state_* stubs, or a driver's shim); then either store/state_kv.tl (the
// persisted path, with store/trie_db.tl) or drivers/state_kv_stub.tl.
//
// Hashed state in memory, like reth's HashedAccounts / HashedStorages:
//   accounts: open addressing on the address -> account record
//   slots:    open addressing on (account record, slot) -> slot record
//   code:     open addressing on code hash -> (arena addr, len)
// Records also hold keccak(address) / keccak(slot), the trie keys of
// reth's HashedAccounts / HashedStorages, computed once when a record is
// created, so reads and repeat writes never hash (keccak is the dominant
// cost in tl0). Raw keys are as attacker-chosen as hashed ones (grinding
// either to collide in the low bits costs the same), so nothing is lost.
// Writes push undo records on one journal; state_checkpoint() is the
// journal length and state_revert(cp) undoes back to it (nested freely).
// A block's journal starts empty at state_begin_block, so state_abort() is
// state_revert(0) and state_commit() just forgets the journal.
//
// Memory: st_config(accounts, slots, codes, code_bytes) (before st_init;
// 0 keeps a default) sizes fixed slabs that st_init() reserves once (mmap,
// touched lazily): record slabs, hash tables at twice the record count
// (never rehashed), the code byte slab, the journal and dirty lists.
// Nothing is allocated after st_init: a write that needs a record, code
// entry or code bytes past its slab gets IF_UNAVAILABLE (FULL) and changes
// nothing. st_init must be called once before any state_* call (state_open
// calls it); until then every state_* returns IF_UNAVAILABLE.
//
// State root. Memory mode (drivers/state_kv_stub.tl, or before
// state_open): an account trie and one storage trie per account
// (mpt_mem.tl nodes, kept across blocks; mm_root_node is swapped to the
// trie being edited). Every written or reverted record goes on a dirty
// list; state_root() replays only dirty slots into their storage tries,
// then dirty accounts (their storage root recomputed from cached child
// references) into the account trie. A revert or abort marks the restored
// records dirty, so the tries converge back without any trie undo: tries
// are canonical, so the root depends only on the current key/value set.
// Persisted mode (st_pmode = 1, set by state_kv.tl's state_open): no
// in-memory tries; state_root() is st_persist_root(), trie_db.tl's
// incremental root over the stored trie and this block's journal, and
// state_commit stages that walk's leaves and branch nodes in the block's
// one kv commit. state_root_full() recomputes the same root from scratch
// (state_root.tl) over the tables, as a cross-check, in either mode.
//
// Semantics:
//   - an account exists once state_set_account, state_set_code or
//     state_sstore touches it, and stays (also when nonce 0, balance 0,
//     empty code: it is in the trie) until state_destroy /
//     state_delete_account, or a revert/abort of its creation.
//   - state_destroy(addr) (SELFDESTRUCT) removes the account and every
//     slot (journaled: a revert restores all of it). The account is marked
//     wiped for the rest of the block: re-created in the same block, it
//     starts with empty storage, no old slot readable or in its storage
//     root; at commit the persisted path deletes its stored storage
//     (trie_db's td_wipe) before writing the new slots.
//   - EIP-161: state_delete_account(addr) is state_destroy for a touched
//     empty account; with st_eip161 = 1, state_set_account writing nonce 0,
//     balance 0 and the empty code hash deletes the account instead (the
//     executor writes back every touched account at the end of each tx, so
//     that is the per-tx rule). st_eip161 = 0 (default): empty accounts
//     are kept (pre-Spurious Dragon, and genesis loading).
//   - state_sstore and state_set_code on a missing account create it
//     (nonce 0, balance 0); state_set_code also sets the code hash to
//     keccak(code) and keeps nonce and balance.
//   - zero slots are kept as records but left out of the storage trie.
//   - code is content addressed and never undone (an aborted block's code
//     stays readable by hash; harmless, it is not in the root).
//   - state_begin_block checks parent_root32 against the current root
//     unless parent_root32 is 0 (genesis); IF_INVALID on mismatch or when a
//     block is already open.
// st_canary (DST only, 0 in production) injects bugs the DST must catch:
// 1 revert forgets slot records, 2 abort keeps the newest write, 3 a slot
// change does not propagate the storage root into the account leaf, 4
// state_destroy leaves the slots readable.

const ST_A_ADDR = 0;      // table key: the address, zero padded to 32
const ST_A_HKEY = 32;     // 32: keccak(address), the account trie key
const ST_A_EXISTS = 64;
const ST_A_NONCE = 72;
const ST_A_SNODE = 80;    // storage trie (mpt_mem node, memory mode)
const ST_A_DIRTY = 88;
const ST_A_SLOTS = 96;    // slot record list head
const ST_A_BAL = 104;     // 32
const ST_A_CH = 136;      // 32
const ST_A_PSEQ = 168;    // persist pass that last listed it (state_kv.tl)
const ST_A_WIPED = 176;   // destroyed this block (journaled)
const ST_A_DSL = 184;     // persist pass: changed slot list head
const ST_A_PRE = 192;     // address preimage persisted (state_kv.tl)
const ST_A_SROOT = 200;   // 32: committed storage root (persisted mode)
const ST_A_SRNEW = 232;   // 32: storage root as of the last persist pass
const ST_A_CC = 264;      // 32: TIP-1108 config commitment, zero when none
const ST_A_SIZE = 296;

const ST_S_ACCT = 0;      // table key (40 bytes): account record, slot
const ST_S_RAW = 8;       // 32: the slot itself
const ST_S_HSLOT = 40;    // 32: keccak(slot), the storage trie key
const ST_S_VAL = 72;      // 32
const ST_S_DIRTY = 104;
const ST_S_NEXT = 112;
const ST_S_PSEQ = 120;    // persist pass that last listed it (state_kv.tl)
const ST_S_DNEXT = 128;   // persist pass: next on the account's DSL list
const ST_S_PRE = 136;     // slot preimage persisted (state_kv.tl)
const ST_S_SIZE = 144;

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
var st_cfg_acc: u64;
var st_cfg_slots: u64;
var st_cfg_codes: u64;
var st_cfg_cbytes: u64;
var st_atab: u64;
var st_acap: u64;
var st_an: u64;
var st_aslab: u64;
var st_stab: u64;
var st_scap: u64;
var st_sn: u64;
var st_sslab: u64;
var st_ctab: u64;
var st_ccap: u64;
var st_cn: u64;
var st_cslab: u64;
var st_cbytes: u64;   // code byte slab
var st_cbn: u64;      // bytes used
var st_j: u64;
var st_jn: u64;
var st_jmax: u64;             // the longest journal a block reached (stats)
var st_da: u64;       // dirty accounts
var st_dan: u64;
var st_ds: u64;       // dirty slots
var st_dsn: u64;
var st_tmp: u64;      // scratch
var st_kempty: u64;   // keccak("")
var st_atrie: u64;    // account trie root node
var st_root: u64;     // cached root (32)
var st_root_ok: u64;
var st_in_block: u64;
var st_number: u64;
var st_nib: u64;
var st_cnew: u64;     // code entries created since the last commit
var st_cnewn: u64;
var st_nwiped: u64;   // state_destroy calls this block
var st_n_full: u64;   // writes refused for a full slab
var st_srt: u64;      // st_compact: an account's slot records
var st_srt2: u64;     // the same grouped by trie key (st_put_slots)
var st_scnt: u64;     // 65536 counts
// st_track_begin: records written since (bit i of st_trk_a / st_trk_s for
// account / slot record i), and the code entries from st_trk_cn on: what
// a delta snapshot (node/snap.tl) holds
var st_trk: u64;
var st_trk_a: u64;
var st_trk_s: u64;
var st_trk_cn: u64;

// Slab sizes for st_init (0 keeps the default); call before st_init.
fn st_config(accounts: u64, slots: u64, codes: u64, code_bytes: u64) -> u64 {
    st_cfg_acc = accounts;
    st_cfg_slots = slots;
    st_cfg_codes = codes;
    st_cfg_cbytes = code_bytes;
    return 0;
}

fn st_pow2(n: u64) -> u64 {
    let c = 16;
    while c < n fuel 64 {
        c = 2 * c;
    }
    return c;
}

// Every allocation of state.tl, once.
fn st_init() -> u64 {
    if st_ready == 1 {
        return 0;
    }
    mpt_init();
    mm_init();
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
    st_acap = st_pow2(2 * st_cfg_acc);
    st_atab = mmap(8 * st_acap);
    st_aslab = mmap(ST_A_SIZE * st_cfg_acc + 8);
    st_scap = st_pow2(2 * st_cfg_slots);
    st_stab = mmap(8 * st_scap);
    st_sslab = mmap(ST_S_SIZE * st_cfg_slots + 8);
    // the hash tables are probed at random: huge pages where the kernel
    // has them (madvise MADV_HUGEPAGE; ignored without)
    syscall6(28, st_atab, 8 * st_acap, 14, 0, 0, 0);
    syscall6(28, st_aslab, ST_A_SIZE * st_cfg_acc + 8, 14, 0, 0, 0);
    syscall6(28, st_stab, 8 * st_scap, 14, 0, 0, 0);
    syscall6(28, st_sslab, ST_S_SIZE * st_cfg_slots + 8, 14, 0, 0, 0);
    st_ccap = st_pow2(2 * st_cfg_codes);
    st_ctab = mmap(8 * st_ccap);
    st_cslab = mmap(ST_C_SIZE * st_cfg_codes + 8);
    st_cbytes = mmap(st_cfg_cbytes + 8);
    st_j = mmap(ST_J_REC * ST_J_CAP);
    st_da = mmap(8 * ST_D_CAP);
    st_ds = mmap(8 * ST_D_CAP);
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

fn st_zero32(p: u64) -> u64 {
    store64(p, 0);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    return 0;
}

fn st_cp32(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    return 0;
}

fn st_is_zero32(p: u64) -> u64 {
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
// (tables stay at most half full, so an empty cell always exists).
fn st_probe(tab: u64, cap: u64, key: u64, kl: u64) -> u64 {
    let m = cap - 1;
    let h = st_hidx(key, kl) & m;
    let n = 0;
    while n < cap fuel 1099511627776 {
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
    st_zero32(st_tmp);
    rlp_copy(st_tmp, addr20, 20);
    return 0;
}

fn st_aget(addr20: u64) -> u64 {
    st_akey(addr20);
    return load64(st_atab + 8 * st_probe(st_atab, st_acap, st_tmp, 32));
}

// A zeroed account record from the slab for the key at st_tmp, entered at
// cell h; ST_FULL when the slab is used up.
fn st_anew(h: u64) -> u64 {
    if st_an >= st_cfg_acc {
        st_n_full = st_n_full + 1;
        return ST_FULL;
    }
    let e = st_aslab + ST_A_SIZE * st_an;
    st_zero(e, ST_A_SIZE);
    st_cp32(e + ST_A_ADDR, st_tmp);
    st_cp32(e + ST_A_CH, st_kempty);
    st_cp32(e + ST_A_SROOT, mpt_eroot);
    store64(st_atab + 8 * h, e);
    st_an = st_an + 1;
    return e;
}

// The account record of addr20, created (not existing, defaults) if new;
// ST_FULL when there is no room.
fn st_amk(addr20: u64) -> u64 {
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    let e = load64(st_atab + 8 * h);
    if e != 0 {
        return e;
    }
    e = st_anew(h);
    if e != ST_FULL {
        st_keccak256(addr20, 20, e + ST_A_HKEY);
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
    return load64(st_stab + 8 * st_probe(st_stab, st_scap, k, 40));
}

// A zeroed slot record of account a for slot32 at cell h; ST_FULL when the
// slab is used up.
fn st_snew(a: u64, slot32: u64, h: u64) -> u64 {
    if st_sn >= st_cfg_slots {
        st_n_full = st_n_full + 1;
        return ST_FULL;
    }
    let e = st_sslab + ST_S_SIZE * st_sn;
    st_zero(e, ST_S_SIZE);
    store64(e + ST_S_ACCT, a);
    st_cp32(e + ST_S_RAW, slot32);
    store64(e + ST_S_NEXT, load64(a + ST_A_SLOTS));
    store64(a + ST_A_SLOTS, e);
    store64(st_stab + 8 * h, e);
    st_sn = st_sn + 1;
    return e;
}

fn st_smk(a: u64, slot32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let h = st_probe(st_stab, st_scap, k, 40);
    let e = load64(st_stab + 8 * h);
    if e != 0 {
        return e;
    }
    e = st_snew(a, slot32, h);
    if e != ST_FULL {
        st_keccak256(slot32, 32, e + ST_S_HSLOT);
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
    store64(st_ctab + 8 * h, e);
    st_cn = st_cn + 1;
    return e;
}

fn st_dirty_a(a: u64) -> u64 {
    st_root_ok = 0;
    if st_pmode == 1 {
        return 0;
    }
    if st_trk == 1 {
        st_bit_set(st_trk_a, (a - st_aslab) / ST_A_SIZE);
    }
    if load64(a + ST_A_DIRTY) == 0 {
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
        return 0;
    }
    if st_trk == 1 {
        st_bit_set(st_trk_s, (s - st_sslab) / ST_S_SIZE);
    }
    if load64(s + ST_S_DIRTY) == 0 {
        if st_dsn == ST_D_CAP {
            exit(83);
        }
        store64(s + ST_S_DIRTY, 1);
        store64(st_ds + 8 * st_dsn, s);
        st_dsn = st_dsn + 1;
    }
    return 0;
}

fn st_jrec() -> u64 {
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

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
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
    st_nwiped = 0;
    return IF_OK;
}

fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_aget(addr20);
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

fn state_set_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_eip161 == 1 && nonce == 0 && st_is_zero32(bal32) == 1 && st_eq(codehash32, st_kempty, 32) == 1 {
        return state_delete_account(addr20);
    }
    let a = st_amk(addr20);
    if a == ST_FULL {
        return IF_UNAVAILABLE;
    }
    st_jacct(a);
    store64(a + ST_A_EXISTS, 1);
    store64(a + ST_A_NONCE, nonce);
    st_cp32(a + ST_A_BAL, bal32);
    st_cp32(a + ST_A_CH, codehash32);
    st_dirty_a(a);
    return IF_OK;
}

fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_aget(addr20);
    if a == 0 {
        st_zero32(out32);
        return IF_OK;
    }
    let s = st_sget(a, slot32);
    if s == 0 {
        st_zero32(out32);
        return IF_OK;
    }
    st_cp32(out32, s + ST_S_VAL);
    return IF_OK;
}

fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    let a = st_amk(addr20);
    if a == ST_FULL {
        return IF_UNAVAILABLE;
    }
    let s = st_smk(a, slot32);
    if s == ST_FULL {
        return IF_UNAVAILABLE;
    }
    st_touch(a);
    st_jslot(s);
    st_cp32(s + ST_S_VAL, val32);
    st_dirty_s(s);
    return IF_OK;
}

fn state_code(codehash32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_eq(codehash32, st_kempty, 32) == 1 {
        if_code = st_kempty;
        if_code_len = 0;
        return IF_OK;
    }
    let e = load64(st_ctab + 8 * st_probe(st_ctab, st_ccap, codehash32, 32));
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
    let e = load64(st_ctab + 8 * h);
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

fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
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
        if load64(st_ctab + 8 * h) == 0 {
            let e = st_cnew_ent(ch, code_len, h);
            if e == ST_FULL {
                return IF_UNAVAILABLE;
            }
            rlp_copy(load64(e + 32), code, code_len);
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
fn state_config_commitment(addr20: u64, out32: u64) -> u64 {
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

fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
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
fn state_destroy(addr20: u64) -> u64 {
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
    return state_destroy(addr20);
}

fn state_checkpoint() -> u64 {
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
    return IF_OK;
}

fn state_root(out32: u64) -> u64 {
    if st_ready == 0 {
        return IF_UNAVAILABLE;
    }
    if st_root_ok == 0 {
        if st_pmode == 1 {
            st_persist_root(st_root);
        } else {
            if mm_pp - mm_pool > MM_POOL / 4 * 3 {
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

fn state_commit() -> u64 {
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
    st_in_block = 0;
    return IF_OK;
}

fn state_abort() -> u64 {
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
    let w = rlp_put_uint_be(v, s + ST_S_VAL, 32);
    if w == 1 && load8(v) == 0x80 {
        w = 0;
    }
    mm_root_node = load64(a + ST_A_SNODE);
    mm_put(st_nibbles(s + ST_S_HSLOT), 64, v, w);
    store64(a + ST_A_SNODE, mm_root_node);
    return 0;
}

// The account leaf of existing record a at acc; returns its length. Its
// storage root comes from the storage trie root's cached reference, so an
// account whose storage did not change re-encodes nothing there.
fn st_acct_enc(a: u64, acc: u64) -> u64 {
    let sroot = st_tmp + 1024;
    let pay = st_tmp + 1088;
    mm_root_at(load64(a + ST_A_SNODE), sroot);
    let p = pay;
    p = p + rlp_put_u64(p, load64(a + ST_A_NONCE));
    p = p + rlp_put_uint_be(p, a + ST_A_BAL, 32);
    p = p + rlp_put_bytes(p, sroot, 32);
    p = p + rlp_put_bytes(p, a + ST_A_CH, 32);
    p = p + st_put_ext(p, a + ST_A_CC);
    return mpt_wrap(acc, pay, p - pay);
}

// Account record a into the account trie (missing deletes).
fn st_put_acct(a: u64) -> u64 {
    let acc = st_tmp + 1280;
    if load64(a + ST_A_EXISTS) == 1 {
        let l = st_acct_enc(a, acc);
        mm_root_node = st_atrie;
        mm_put(st_nibbles(a + ST_A_HKEY), 64, acc, l);
    } else {
        mm_root_node = st_atrie;
        mm_put(st_nibbles(a + ST_A_HKEY), 64, acc, 0);
    }
    st_atrie = mm_root_node;
    return 0;
}

fn st_sync() -> u64 {
    let i = 0;
    while i < st_dsn fuel 1099511627776 {
        let s = load64(st_ds + 8 * i);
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
    while i < st_dan fuel 1099511627776 {
        let a = load64(st_da + 8 * i);
        store64(a + ST_A_DIRTY, 0);
        st_put_acct(a);
        i = i + 1;
    }
    st_dan = 0;
    return 0;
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
    let saved = mpt_node_max;
    mpt_node_max = 1024;
    mm_reset();
    st_atrie = 0;
    st_dan = 0;
    st_dsn = 0;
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
fn st_stats_accounts() -> u64 { return st_an; }
fn st_stats_slots() -> u64 { return st_sn; }
fn st_stats_full() -> u64 { return st_n_full; }


// --- persistence hooks (state_kv.tl; drivers/state_kv_stub.tl is the
// memory-only no-op) ---------------------------------------------------------
// st_persist_root(out32): the root in persisted mode (state_root calls it
// whenever a write happened since the last one). st_persist_block():
// state_commit calls it while the journal still lists every record the
// block changed and st_ds / WIPED are still set; it writes the block's net
// changes as one kv commit. st_persist_abort(): state_abort calls it after
// the revert. st_cnew lists the code entries created since the last commit
// (also by aborted blocks: code is never undone), so the next commit
// persists them; past ST_CN_CAP the rest stay memory-only (logged by
// state_kv.tl).

// Clear the cell of table tab (cap) holding record e (key kl bytes at e +
// ko): scans from its home cell without stopping at holes, so cells can be
// cleared in any order.
fn st_unlink(tab: u64, cap: u64, e: u64, ko: u64, kl: u64) -> u64 {
    let m = cap - 1;
    let h = st_hidx(e + ko, kl) & m;
    let n = 0;
    while n < cap fuel 1099511627776 {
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
fn st_reset() -> u64 {
    if st_ready == 0 {
        return st_init();
    }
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
    st_dan = 0;
    st_dsn = 0;
    st_cnewn = 0;
    st_nwiped = 0;
    mm_reset();
    st_atrie = 0;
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
    let e = load64(st_atab + 8 * h);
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
    let h = st_probe(st_stab, st_scap, k, 40);
    let e = load64(st_stab + 8 * h);
    if e == 0 {
        e = st_snew(a, slot32, h);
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
    let e = load64(st_ctab + 8 * h);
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
    st_in_block = 0;
    if st_pmode == 0 {
        st_compact();
    }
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

fn st_bit(m: u64, i: u64) -> u64 {
    return (load64(m + 8 * (i >> 6)) >> (i & 63)) & 1;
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
@legacy;
