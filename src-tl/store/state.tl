// The node's state seam (src-tl/node/iface.tl: state_*) over tl-store, in
// tl0. Prefix st_ (and the iface's state_* names). Build after
// store/keccak.tl, store/rlp.tl, store/mpt.tl, store/mpt_mem.tl,
// store/state_root.tl and after a file declaring IF_OK, IF_INVALID, if_nonce,
// if_code and if_code_len (node/iface.tl minus its state_* stubs, or a
// driver's shim).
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
// State root, incrementally: an account trie and one storage trie per
// account (mpt_mem.tl nodes, kept across blocks; mm_root_node is swapped to
// the trie being edited). Every written or reverted record goes on a dirty
// list; state_root() replays only dirty slots into their storage tries,
// then dirty accounts (their storage root recomputed from cached child
// references) into the account trie. A revert or abort marks the restored
// records dirty, so the tries converge back without any trie undo: tries
// are canonical, so the root depends only on the current key/value set.
// state_root_full() recomputes the same root from scratch (state_root.tl)
// over the tables, as a cross-check.
//
// Semantics (the iface has no destroy and says nothing of EIP-161, so):
//   - an account exists once state_set_account, state_set_code or
//     state_sstore touches it, and stays (also when nonce 0, balance 0,
//     empty code: it is in the trie); only a revert/abort removes it.
//     EIP-161 empty-account clearing and SELFDESTRUCT are the executor's
//     call through a future state_destroy, not implemented here.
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
// change does not propagate the storage root into the account leaf.

const ST_A_ADDR = 0;      // table key: the address, zero padded to 32
const ST_A_HKEY = 32;     // 32: keccak(address), the account trie key
const ST_A_EXISTS = 64;
const ST_A_NONCE = 72;
const ST_A_SNODE = 80;    // storage trie (mpt_mem node)
const ST_A_DIRTY = 88;
const ST_A_SLOTS = 96;    // slot record list head
const ST_A_BAL = 104;     // 32
const ST_A_CH = 136;      // 32
const ST_A_SIZE = 168;

const ST_S_ACCT = 0;      // table key (40 bytes): account record, slot
const ST_S_RAW = 8;       // 32: the slot itself
const ST_S_HSLOT = 40;    // 32: keccak(slot), the storage trie key
const ST_S_VAL = 72;      // 32
const ST_S_DIRTY = 104;
const ST_S_NEXT = 112;
const ST_S_SIZE = 120;

const ST_C_SIZE = 48;     // hash 32, addr, len

const ST_J_REC = 96;      // kind, rec, nonce, exists, 32 bytes, 32 bytes
const ST_J_CAP = 524288;
const ST_D_CAP = 1048576;

var st_ready: u64;
var st_canary: u64;
var st_atab: u64;
var st_acap: u64;
var st_an: u64;
var st_stab: u64;
var st_scap: u64;
var st_sn: u64;
var st_ctab: u64;
var st_ccap: u64;
var st_cn: u64;
var st_j: u64;
var st_jn: u64;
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

fn st_init() -> u64 {
    if st_ready == 1 {
        return 0;
    }
    mpt_init();
    mm_reset();
    st_acap = 16384;
    st_atab = st_zalloc(8 * st_acap);
    st_scap = 65536;
    st_stab = st_zalloc(8 * st_scap);
    st_ccap = 1024;
    st_ctab = st_zalloc(8 * st_ccap);
    st_j = arena_alloc(ST_J_REC * ST_J_CAP);
    st_da = arena_alloc(8 * ST_D_CAP);
    st_ds = arena_alloc(8 * ST_D_CAP);
    st_tmp = arena_alloc(4096);
    st_kempty = arena_alloc(32);
    st_root = arena_alloc(32);
    st_nib = arena_alloc(64);
    st_keccak256(st_tmp, 0, st_kempty);
    st_atrie = 0;
    st_root_ok = 0;
    st_ready = 1;
    return 0;
}

fn st_zalloc(n: u64) -> u64 {
    let p = arena_alloc(n);
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(p + i, 0);
        i = i + 8;
    }
    return p;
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

// Index of key's record in tab, or of the empty cell where it belongs.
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

fn st_rehash(tab: u64, cap: u64, kl: u64) -> u64 {
    let nt = st_zalloc(16 * cap);
    let i = 0;
    while i < cap fuel 1099511627776 {
        let e = load64(tab + 8 * i);
        if e != 0 {
            store64(nt + 8 * st_probe(nt, 2 * cap, e, kl), e);
        }
        i = i + 1;
    }
    return nt;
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

// The account record of addr20, created (not existing, defaults) if new.
fn st_amk(addr20: u64) -> u64 {
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    let e = load64(st_atab + 8 * h);
    if e != 0 {
        return e;
    }
    e = st_zalloc(ST_A_SIZE);
    st_cp32(e + ST_A_ADDR, st_tmp);
    st_keccak256(addr20, 20, e + ST_A_HKEY);
    st_cp32(e + ST_A_CH, st_kempty);
    store64(st_atab + 8 * h, e);
    st_an = st_an + 1;
    if 2 * st_an >= st_acap {
        st_atab = st_rehash(st_atab, st_acap, 32);
        st_acap = 2 * st_acap;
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

fn st_smk(a: u64, slot32: u64) -> u64 {
    let k = st_skey(a, slot32);
    let h = st_probe(st_stab, st_scap, k, 40);
    let e = load64(st_stab + 8 * h);
    if e != 0 {
        return e;
    }
    e = st_zalloc(ST_S_SIZE);
    store64(e + ST_S_ACCT, a);
    st_cp32(e + ST_S_RAW, slot32);
    st_keccak256(slot32, 32, e + ST_S_HSLOT);
    store64(e + ST_S_NEXT, load64(a + ST_A_SLOTS));
    store64(a + ST_A_SLOTS, e);
    store64(st_stab + 8 * h, e);
    st_sn = st_sn + 1;
    if 2 * st_sn >= st_scap {
        st_stab = st_rehash(st_stab, st_scap, 40);
        st_scap = 2 * st_scap;
    }
    return e;
}

fn st_dirty_a(a: u64) -> u64 {
    st_root_ok = 0;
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
    return r;
}

fn st_jacct(a: u64) -> u64 {
    let r = st_jrec();
    store64(r, 1);
    store64(r + 8, a);
    store64(r + 16, load64(a + ST_A_NONCE));
    store64(r + 24, load64(a + ST_A_EXISTS));
    st_cp32(r + 32, a + ST_A_BAL);
    st_cp32(r + 64, a + ST_A_CH);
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
        store64(e + ST_A_EXISTS, load64(r + 24));
        st_cp32(e + ST_A_BAL, r + 32);
        st_cp32(e + ST_A_CH, r + 64);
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
    st_dirty_a(a);
    return 0;
}

// --- the iface ------------------------------------------------------------

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
    st_init();
    if st_in_block == 1 {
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
    return IF_OK;
}

fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    st_init();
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
    st_init();
    let a = st_amk(addr20);
    st_jacct(a);
    store64(a + ST_A_EXISTS, 1);
    store64(a + ST_A_NONCE, nonce);
    st_cp32(a + ST_A_BAL, bal32);
    st_cp32(a + ST_A_CH, codehash32);
    st_dirty_a(a);
    return IF_OK;
}

fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    st_init();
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
    st_init();
    let a = st_amk(addr20);
    st_touch(a);
    let s = st_smk(a, slot32);
    st_jslot(s);
    st_cp32(s + ST_S_VAL, val32);
    st_dirty_s(s);
    return IF_OK;
}

fn state_code(codehash32: u64) -> u64 {
    st_init();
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

fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    st_init();
    let ch = st_tmp + 320;
    st_keccak256(code, code_len, ch);
    if code_len > 0 {
        let h = st_probe(st_ctab, st_ccap, ch, 32);
        if load64(st_ctab + 8 * h) == 0 {
            let e = st_zalloc(ST_C_SIZE);
            st_cp32(e, ch);
            let c = arena_alloc(code_len + 8);
            rlp_copy(c, code, code_len);
            store64(e + 32, c);
            store64(e + 40, code_len);
            store64(st_ctab + 8 * h, e);
            st_cn = st_cn + 1;
            if 2 * st_cn >= st_ccap {
                st_ctab = st_rehash(st_ctab, st_ccap, 32);
                st_ccap = 2 * st_ccap;
            }
        }
    }
    let a = st_amk(addr20);
    st_touch(a);
    st_jacct(a);
    st_cp32(a + ST_A_CH, ch);
    st_dirty_a(a);
    return IF_OK;
}

fn state_checkpoint() -> u64 {
    st_init();
    return st_jn;
}

fn state_revert(cp: u64) -> u64 {
    st_init();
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
    st_init();
    if st_root_ok == 0 {
        if mm_pp - mm_pool > MM_POOL / 4 * 3 {
            st_compact();
        }
        let saved = mpt_node_max;
        mpt_node_max = 1024;
        st_sync();
        mm_root_node = st_atrie;
        mm_root(st_root);
        mpt_node_max = saved;
        st_root_ok = 1;
    }
    st_cp32(out32, st_root);
    return IF_OK;
}

fn state_commit() -> u64 {
    st_init();
    st_jn = 0;
    st_in_block = 0;
    return IF_OK;
}

fn state_abort() -> u64 {
    st_init();
    if st_canary == 2 && st_jn > 0 {
        st_jn = st_jn - 1;
    }
    state_revert(0);
    st_in_block = 0;
    return IF_OK;
}

// --- incremental root ------------------------------------------------------

// 32 bytes at p as 64 nibbles at st_nib.
fn st_nibbles(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(p + i);
        store8(st_nib + 2 * i, b >> 4);
        store8(st_nib + 2 * i + 1, b & 15);
        i = i + 1;
    }
    return st_nib;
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

// Account record a into the account trie (missing deletes), its storage
// root recomputed from the storage trie's cached references.
fn st_put_acct(a: u64) -> u64 {
    let sroot = st_tmp + 1024;
    let pay = st_tmp + 1088;
    let acc = st_tmp + 1280;
    if load64(a + ST_A_EXISTS) == 1 {
        mm_root_node = load64(a + ST_A_SNODE);
        mm_root(sroot);
        let p = pay;
        p = p + rlp_put_u64(p, load64(a + ST_A_NONCE));
        p = p + rlp_put_uint_be(p, a + ST_A_BAL, 32);
        p = p + rlp_put_bytes(p, sroot, 32);
        p = p + rlp_put_bytes(p, a + ST_A_CH, 32);
        let l = mpt_wrap(acc, pay, p - pay);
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

// Rebuild every trie from the tables in a fresh mpt_mem pool (mpt_mem never
// frees: replaced values and nodes stay allocated). Safe at any point, also
// mid-block: the journal holds records, not trie nodes. state_root calls it
// when the pool is three quarters full.
fn st_compact() -> u64 {
    st_init();
    let saved = mpt_node_max;
    mpt_node_max = 1024;
    mm_reset();
    st_atrie = 0;
    st_dan = 0;
    st_dsn = 0;
    let i = 0;
    while i < st_acap fuel 1099511627776 {
        let a = load64(st_atab + 8 * i);
        if a != 0 {
            store64(a + ST_A_DIRTY, 0);
            store64(a + ST_A_SNODE, 0);
            let s = load64(a + ST_A_SLOTS);
            while s != 0 fuel 1099511627776 {
                store64(s + ST_S_DIRTY, 0);
                if load64(a + ST_A_EXISTS) == 1 {
                    st_put_slot(s);
                }
                s = load64(s + ST_S_NEXT);
            }
            if load64(a + ST_A_EXISTS) == 1 {
                st_put_acct(a);
            }
        }
        i = i + 1;
    }
    mpt_node_max = saved;
    st_root_ok = 0;
    return 0;
}

// The same root recomputed from scratch over the tables (state_root.tl).
fn state_root_full(out32: u64) -> u64 {
    st_init();
    sr_begin();
    let i = 0;
    while i < st_acap fuel 1099511627776 {
        let a = load64(st_atab + 8 * i);
        if a != 0 {
            if load64(a + ST_A_EXISTS) == 1 {
                sr_account(a + ST_A_ADDR, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH);
                let s = load64(a + ST_A_SLOTS);
                while s != 0 fuel 1099511627776 {
                    sr_slot(s + ST_S_RAW, s + ST_S_VAL);
                    s = load64(s + ST_S_NEXT);
                }
            }
        }
        i = i + 1;
    }
    sr_root(out32);
    return IF_OK;
}

// Counts for reports: accounts and slot records held, journal length.
fn st_stats_accounts() -> u64 { return st_an; }
fn st_stats_slots() -> u64 { return st_sn; }

