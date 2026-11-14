// TempoWitnessDatabase (zones crates/spf/src/execution/database.rs) in tl0:
// the Tempo checkpoint header, its state trie over the shared Tempo node
// pool when the pool holds its root, and the L1StorageReader reads with the
// missing-read record. Prefixes twd_ and tdb_read_storage. Needs
// spf/header.tl, spf/mpt.tl and spf/zone_db.tl (error codes).

var twd_pool: u64;
var twd_pool_err: u64;
var twd_trie: u64;
var twd_active: u64;
var twd_number: u64;
var twd_hash: u64;
var twd_rec: u64;
var twd_missing: u64;
var twd_missing_account: u64;
var twd_missing_slot: u64;
var twd_missing_block: u64;

// checkpoint_state: 0, ZDB_E_INVALID_TEMPO_HEADER or an smt code.
fn twd_checkpoint(hdr: u64, hl: u64) -> u64 {
    if twd_rec == 0 {
        twd_rec = sh_new();
        twd_hash = arena_alloc(32);
        twd_missing_account = arena_alloc(32);
        twd_missing_slot = arena_alloc(32);
    }
    if sh_decode(hdr, hl, twd_rec) != 0 {
        return ZDB_E_INVALID_TEMPO_HEADER;
    }
    if twd_pool_err != 0 {
        return twd_pool_err;
    }
    let t = smt_new();
    let e = smt_build(t, twd_rec + SH_STATE_ROOT, twd_pool);
    if e == SMT_E_MISSING_STATE_ROOT_NODE {
        twd_active = 0;
        twd_trie = 0;
    } else if e != 0 {
        return e;
    } else {
        twd_active = 1;
        twd_trie = t;
    }
    keccak256(hdr, hl, twd_hash);
    twd_number = load64(twd_rec + SH_NUMBER);
    return 0;
}

// from_tempo_state_witness.
fn twd_init(hdr: u64, hl: u64, nodes: u64, nn: u64) -> u64 {
    twd_pool = smt_pool(nodes, nn);
    twd_pool_err = smt_err;
    twd_missing = 0;
    return twd_checkpoint(hdr, hl);
}

// with_imported_checkpoint.
fn twd_import(hdr: u64, hl: u64) -> u64 {
    return twd_checkpoint(hdr, hl);
}

fn twd_record_missing(account20: u64, slot32: u64, block: u64) -> u64 {
    if twd_missing == 0 {
        twd_missing = 1;
        srlp_cpy(twd_missing_account, account20, 20);
        srlp_cpy(twd_missing_slot, slot32, 32);
        twd_missing_block = block;
    }
    return 0;
}

// L1StorageReader::read_l1_storage: 0 (value at out32) or 1
// (L1StateError::StorageUnavailable).
fn tdb_read_storage(account20: u64, slot32: u64, block: u64, out32: u64) -> u64 {
    if block != twd_number {
        return 1;
    }
    if twd_active == 0 {
        twd_record_missing(account20, slot32, block);
        return 1;
    }
    let e = smt_storage(twd_trie, account20, slot32, out32);
    if e == 0 {
        return 0;
    }
    if e == SMT_E_INCOMPLETE_ACCOUNT_PROOF || e == SMT_E_INCOMPLETE_STORAGE_PROOF {
        twd_record_missing(account20, slot32, block);
    }
    return 1;
}

@legacy;
