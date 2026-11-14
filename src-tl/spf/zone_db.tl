// WitnessDatabase (zones crates/spf/src/execution/database.rs) in tl0: the
// zone state trie (spf/mpt.tl) with REVM's database interface and the same
// read caches. Prefix zdb_. Needs spf/rlp.tl and spf/mpt.tl.
//
// Errors: smt codes (1..10) are Error::MptValidation(<name>); zdb codes are
// Error::WitnessDatabase(<name>): ZDB_E_MPT + smt code is WitnessDatabase
// Mpt, ZDB_E_MISSING_CODE MissingCode, ZDB_E_DUPLICATE_BYTECODE_HASH
// DuplicateBytecodeHash, ZDB_E_INVALID_TEMPO_HEADER InvalidTempoHeader.

const ZDB_E_MPT = 256;
const ZDB_E_MISSING_CODE = 513;
const ZDB_E_DUPLICATE_BYTECODE_HASH = 514;
const ZDB_E_CONFLICTING_BLOCK_HASH = 515;
const ZDB_E_INVALID_TEMPO_HEADER = 516;

// EIP-2935
const ZDB_HISTORY_SERVE_WINDOW = 8191;

var zdb_trie: u64;
var zdb_codes: u64;     // code hash -> (addr, len)
var zdb_acache: u64;    // address (20 bytes, zero padded) -> account record
var zdb_scache: u64;    // address -> slot map handle
var zdb_key: u64;       // 32-byte key scratch
var zdb_hist: u64;      // HISTORY_STORAGE_ADDRESS

var zdb_exists: u64;
var zdb_nonce: u64;
var zdb_balance: u64;
var zdb_code_hash: u64;
var zdb_code: u64;
var zdb_code_len: u64;

fn smt_err_is_mpt(code: u64) -> u64 {
    if code < 256 {
        return 1;
    }
    return 0;
}

fn zdb_setup() -> u64 {
    if zdb_key == 0 {
        zdb_key = arena_alloc(64);
        zdb_balance = arena_alloc(32);
        zdb_code_hash = arena_alloc(32);
        zdb_hist = arena_alloc(32);
        // 0x0000F90827F1C53a10cb7A02335B175320002935
        store8(zdb_hist + 0, 0x00);
        store8(zdb_hist + 1, 0x00);
        store8(zdb_hist + 2, 0xf9);
        store8(zdb_hist + 3, 0x08);
        store8(zdb_hist + 4, 0x27);
        store8(zdb_hist + 5, 0xf1);
        store8(zdb_hist + 6, 0xc5);
        store8(zdb_hist + 7, 0x3a);
        store8(zdb_hist + 8, 0x10);
        store8(zdb_hist + 9, 0xcb);
        store8(zdb_hist + 10, 0x7a);
        store8(zdb_hist + 11, 0x02);
        store8(zdb_hist + 12, 0x33);
        store8(zdb_hist + 13, 0x5b);
        store8(zdb_hist + 14, 0x17);
        store8(zdb_hist + 15, 0x53);
        store8(zdb_hist + 16, 0x20);
        store8(zdb_hist + 17, 0x00);
        store8(zdb_hist + 18, 0x29);
        store8(zdb_hist + 19, 0x35);
    }
    return 0;
}

fn zdb_akey(addr20: u64) -> u64 {
    srlp_zero(zdb_key, 32);
    srlp_cpy(zdb_key, addr20, 20);
    return zdb_key;
}

// from_zone_state_witness: 0, an smt code (MptValidation) or
// ZDB_E_DUPLICATE_BYTECODE_HASH.
fn zdb_init(root32: u64, nodes: u64, nn: u64, codes: u64, nc: u64) -> u64 {
    zdb_setup();
    let pool = smt_pool(nodes, nn);
    if smt_err != 0 {
        return smt_err;
    }
    zdb_trie = smt_new();
    let e = smt_build(zdb_trie, root32, pool);
    if e != 0 {
        return e;
    }
    zdb_codes = shm_new(nc);
    let h = arena_alloc(32);
    let i = 0;
    while i < nc fuel 1099511627776 {
        let a = load64(codes + 16 * i);
        let l = load64(codes + 16 * i + 8);
        keccak256(a, l, h);
        let ce = shm_insert(zdb_codes, h);
        if shm_was_new == 0 {
            return ZDB_E_DUPLICATE_BYTECODE_HASH;
        }
        store64(ce + 8, a);
        store64(ce + 16, l);
        i = i + 1;
    }
    zdb_acache = shm_new(64);
    zdb_scache = shm_new(64);
    return 0;
}

// Account record: [0] exists, [8] nonce, [16] balance b32, [48] code hash b32.
fn zdb_out_rec(r: u64) -> u64 {
    zdb_exists = load64(r);
    zdb_nonce = load64(r + 8);
    srlp_cpy(zdb_balance, r + 16, 32);
    srlp_cpy(zdb_code_hash, r + 48, 32);
    return 0;
}

// Database::basic: 0 (zdb_exists, zdb_nonce, zdb_balance, zdb_code_hash) or
// ZDB_E_MPT + smt code.
fn zdb_basic(addr20: u64) -> u64 {
    zdb_setup();
    let e = shm_find(zdb_acache, zdb_akey(addr20));
    if e != 0 {
        return zdb_out_rec(load64(e + 8));
    }
    let c = smt_account(zdb_trie, addr20);
    if c != 0 {
        return ZDB_E_MPT + c;
    }
    let r = arena_alloc(80);
    if smt_acc_exists == 1 {
        store64(r, 1);
        store64(r + 8, smt_acc_nonce);
        srlp_cpy(r + 16, smt_acc_balance, 32);
        srlp_cpy(r + 48, smt_acc_code_hash, 32);
    }
    let ne = shm_insert(zdb_acache, zdb_akey(addr20));
    store64(ne + 8, r);
    return zdb_out_rec(r);
}

// Database::code_by_hash: 0 (zdb_code, zdb_code_len: the raw bytecode) or
// ZDB_E_MISSING_CODE.
fn zdb_code_by_hash(hash32: u64) -> u64 {
    let e = shm_find(zdb_codes, hash32);
    if e == 0 {
        return ZDB_E_MISSING_CODE;
    }
    zdb_code = load64(e + 8);
    zdb_code_len = load64(e + 16);
    return 0;
}

fn zdb_slot_map(addr20: u64, create: u64) -> u64 {
    let e = shm_find(zdb_scache, zdb_akey(addr20));
    if e != 0 && load64(e + 16) == 1 {
        return load64(e + 8);
    }
    if create == 0 {
        return 0;
    }
    let ne = shm_insert(zdb_scache, zdb_akey(addr20));
    store64(ne + 8, shm_new(16));
    store64(ne + 16, 1);
    return load64(ne + 8);
}

fn zdb_cache_slot(addr20: u64, slot32: u64, val32: u64) -> u64 {
    let m = zdb_slot_map(addr20, 1);
    let e = shm_insert(m, slot32);
    if load64(e + 8) == 0 {
        store64(e + 8, arena_alloc(32));
    }
    srlp_cpy(load64(e + 8), val32, 32);
    return 0;
}

// Database::storage into out32: 0 or ZDB_E_MPT + smt code.
fn zdb_storage(addr20: u64, slot32: u64, out32: u64) -> u64 {
    zdb_setup();
    let m = zdb_slot_map(addr20, 0);
    if m != 0 {
        let e = shm_find(m, slot32);
        if e != 0 {
            srlp_cpy(out32, load64(e + 8), 32);
            return 0;
        }
    }
    let c = smt_storage(zdb_trie, addr20, slot32, out32);
    if c != 0 {
        return ZDB_E_MPT + c;
    }
    zdb_cache_slot(addr20, slot32, out32);
    return 0;
}

// Database::block_hash: the EIP-2935 history slot number % 8191.
fn zdb_block_hash(number: u64, out32: u64) -> u64 {
    zdb_setup();
    let s = arena_alloc(32);
    srlp_w32_u64(s, number % ZDB_HISTORY_SERVE_WINDOW);
    return zdb_storage(zdb_hist, s, out32);
}

// ---- state_root(bundle) ----
// Diff records: [0] addr20 copy addr, [8] exists, [16] nonce, [24] balance
// b32 addr, [32] code hash b32 addr, [40] storage_known, [48] slots vector
// (entries: slot b32 at +0, value b32 at +32).
var zdb_drecs: u64;

fn zdb_diff_begin() -> u64 {
    smt_upd_begin(zdb_trie);
    zdb_drecs = smv_new();
    return 0;
}

fn zdb_diff_account(addr20: u64, exists: u64, nonce: u64, bal32: u64, ch32: u64, storage_known: u64) -> u64 {
    smt_upd_account(zdb_trie, addr20, exists, nonce, bal32, ch32);
    let r = arena_alloc(56);
    store64(r, srlp_dup(addr20, 20));
    store64(r + 8, exists);
    store64(r + 16, nonce);
    store64(r + 24, srlp_dup(bal32, 32));
    store64(r + 32, srlp_dup(ch32, 32));
    store64(r + 40, storage_known);
    store64(r + 48, smv_new());
    smv_push(zdb_drecs, r);
    return 0;
}

fn zdb_diff_storage(addr20: u64, slot32: u64, val32: u64) -> u64 {
    smt_upd_storage(zdb_trie, addr20, slot32, val32);
    let i = smv_len(zdb_drecs);
    while i > 0 fuel 1099511627776 {
        let r = smv_get(zdb_drecs, i - 1);
        if srlp_eq(load64(r), addr20, 20) == 1 {
            let s = arena_alloc(64);
            srlp_cpy(s, slot32, 32);
            srlp_cpy(s + 32, val32, 32);
            smv_push(load64(r + 48), s);
            return 0;
        }
        i = i - 1;
    }
    return 0;
}

// WitnessDatabase::state_root: the post-block root at out32, then the read
// caches refreshed from the diff. 0 or an smt code (Error::MptValidation).
fn zdb_state_root(out32: u64) -> u64 {
    let e = smt_upd_root(zdb_trie, out32);
    if e != 0 {
        return e;
    }
    let n = smv_len(zdb_drecs);
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = smv_get(zdb_drecs, i);
        let a = load64(r);
        let ar = arena_alloc(80);
        if load64(r + 8) == 1 {
            store64(ar, 1);
            store64(ar + 8, load64(r + 16));
            srlp_cpy(ar + 16, load64(r + 24), 32);
            srlp_cpy(ar + 48, load64(r + 32), 32);
        }
        let ae = shm_insert(zdb_acache, zdb_akey(a));
        store64(ae + 8, ar);
        if load64(r + 40) == 1 {
            let se = shm_find(zdb_scache, zdb_akey(a));
            if se != 0 {
                store64(se + 16, 0);
            }
        }
        zdb_slot_map(a, 1);
        let sl = load64(r + 48);
        let k = 0;
        while k < smv_len(sl) fuel 1099511627776 {
            let s = smv_get(sl, k);
            zdb_cache_slot(a, s, s + 32);
            k = k + 1;
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
