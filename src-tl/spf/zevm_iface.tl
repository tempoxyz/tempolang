// SPF zone EVM: build seams. In the SPF core this file replaces
// src-tl/exec/tempo_iface_stub.tl: it answers the seams tempo.tl / evm.tl /
// state.tl call (IF_* status codes, if_pc_* precompile results, state_*
// lazy loads) over the zone witness database (zone_db.tl, input lane), the
// Tempo witness (tempo_db.tl) and the zone precompiles (zpc_*.tl).
//
// Reference: zones crates/evm (L1OverlayDB database.rs, ZoneEvm zone_evm/,
// contract_creation.rs) and crates/spf/src/execution (WitnessDatabase,
// State<WitnessDatabase>) at d62366c5, over revm 43's State / Journal.
//
// State model: state.tl's account / storage cache (one per batch, never
// reset between blocks) is revm's State cache plus the per-tx journal.
// First sight of an account or slot loads it here from the witness:
//   - an account read that fails records the database error (first wins),
//     except under zx_soft: revm warms the beneficiary, the built-in
//     precompiles and access-list addresses, and calls system contracts from
//     SYSTEM_ADDRESS / the system tx sender, WITHOUT loading those accounts,
//     so their witness paths may be absent. A failed soft load sets
//     tempo.tl's tp_load_failed: the account stays absent and its next
//     access outside warm-set building (state.tl hit -> tp_hit_acct) retries
//     the read, which then reports the error, as revm reads the database at
//     its first real access. evm.tl skips a cold account / slot read when
//     the gas left cannot pay the cold surcharge (revm skip_cold_load).
//   - the same holds for storage slots revm only warms (access-list keys).
//   - code is fetched with the account (state.tl has no lazy code); a code
//     hash missing from the bytecode pool gives placeholder code [0xfe]
//     (zx_codesoft, tempo.tl tp_cmiss) and MissingCode where revm loads code:
//     tx caller, top-level call targets (zx_need_code), CALL family,
//     EXTCODESIZE, EXTCODECOPY (tempo.tl tp_code_load); EXTCODEHASH uses the
//     account's code hash.
//   - an EIP-161-empty account that is in the trie is live (a touch deletes
//     it at the end of the tx, as revm's commit does).
//   - TIP-403 registry slots are overlaid from Tempo state at the active
//     anchor (database.rs L1OverlayDB::storage), re-read every transaction.
// Errors: zx_first records the block's first error: a database error
// (zx_dberr, a WitnessDatabase inner code from zone_db: the block fails with
// it, like EVMError::Database) or any other EVMError (the running
// transaction fails with its block-level error variant).

const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
const IF_NOT_PRECOMPILE = 3;

var if_pc_success: u64;   // 1 success, 0 revert, 2 halt
var if_pc_out: u64;
var if_pc_out_len: u64;
var if_pc_gas: u64;
var if_nonce: u64;
var if_rec: u64;
var if_code: u64;
var if_code_len: u64;

const ZX_MAXA = 65536;    // state.tl SX_MAXA
const ZX_MAXS = 524288;   // state.tl SX_MAXS
const ZX_MAXBH = 1024;

var zx_inited: u64;
var zx_first: u64;        // first error of the block: 0 none, 1 database (zx_dberr), 2 any other EVMError
var zx_dberr: u64;        // that database error (zdb / smt code)
var zx_in_pc: u64;        // inside precompile storage code: a database error there is PrecompileError::Fatal
var zx_soft: u64;
var zx_t: u64;            // scratch words zx_t + 32k, k < 16
var zx_b: u64;            // 256 scratch bytes
var zx_ovk: u64;          // zx_overlay_read's copy of its key: account 20, slot 32
var zx_empty_ch: u64;     // keccak256("") as 32 bytes
var zx_ph: u64;           // placeholder code [0xfe] for code missing from the bytecode pool
var zx_codeerr: u64;      // zone_db code of the last missing bytecode
// Per account slot (index i of state.tl): state at the start of the
// current block (or at load, for accounts first seen in it).
var zx_bexist: [u8; ZX_MAXA];
var zx_codesoft: [u8; ZX_MAXA];
var zx_bnonce: [u64; ZX_MAXA];
var zx_bbal: u64;         // 32 * ZX_MAXA: balance words
var zx_bch: u64;          // 32 * ZX_MAXA: code hash bytes
var zx_lch: u64;          // 32 * ZX_MAXA: code hash from the witness (for zx_codesoft)
var zx_borig: u64;        // 32 * ZX_MAXS: storage words at block start / load
// TIP-403 overlay
var zx_t403_i: u64;       // 1 + account slot of the TIP-403 registry once seen
var zx_dummy_i: u64;      // 1 + an unreachable account slot that parks stale overlay entries
var zx_t403_e: [u64; ZX_MAXS];
var zx_t403_n: u64;
// State.block_hashes
var zx_bh_num: [u64; ZX_MAXBH];
var zx_bh: u64;           // 32 * ZX_MAXBH hash bytes
@capacity(ZX_MAXBH, trusted) var zx_bh_n: u64;   // trusted: full is rt_fatal(97), which traps (spf has no exit)

fn zx_init() -> u64 {
    if zx_inited == 1 {
        return 0;
    }
    zx_inited = 1;
    zx_t = arena_alloc(32 * 16);
    zx_b = arena_alloc(256);
    zx_ovk = arena_alloc(64);
    zx_empty_ch = arena_alloc(32);
    zx_ph = arena_alloc(8);
    store8(zx_ph, 0xfe);
    keccak256(zx_empty_ch, 0, zx_empty_ch);
    zx_bbal = arena_alloc(32 * ZX_MAXA);
    zx_bch = arena_alloc(32 * ZX_MAXA);
    zx_lch = arena_alloc(32 * ZX_MAXA);
    zx_borig = arena_alloc(32 * ZX_MAXS);
    zx_bh = arena_alloc(32 * ZX_MAXBH);
    return 0;
}

fn zx_tw(k: u64) -> u64 {
    return zx_t + 32 * k;
}

// A failing witness read: EVMError::Database, aborting the block with that
// error, unless it happens inside precompile storage code, where tempo-
// precompiles turns it into PrecompileError::Fatal (an EVMError::Custom).
fn zx_db_fail(code: u64) -> u64 {
    if zx_in_pc != 0 {
        return zx_tx_fail();
    }
    if zx_first == 0 {
        zx_first = 1;
        zx_dberr = code;
    }
    return 0;
}

// Any other EVMError of the running transaction (invalid transaction,
// precompile Fatal, L1 overlay failure, ...).
fn zx_tx_fail() -> u64 {
    if zx_first == 0 {
        zx_first = 2;
    }
    return 0;
}

fn zx_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn zx_eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Address word of the 20 big-endian bytes at a20, in scratch word k.
fn zx_aw(a20: u64, k: u64) -> u64 {
    let w = zx_tw(k);
    w_from_be(w, a20, 0, 20);
    return w;
}

// 20 big-endian bytes of address word w at zx_b + 32 * k (k < 8).
fn zx_a20(w: u64, k: u64) -> u64 {
    let b = zx_b + 32 * k;
    w_to_be(b, 0, w);
    return b + 12;
}

// Address word for a constant: limb2 (bytes 0..3), limb1 (bytes 4..11), limb0 (bytes 12..19).
fn zx_addr(d: u64, l2: u64, l1: u64, l0: u64) -> u64 {
    w_zero(d);
    store64(d, l0);
    store64(d + 8, l1);
    store64(d + 16, l2);
    return d;
}

// ---- precompile set and calls (zone_precompiles, zones precompiles/src/lib.rs) ----

fn tempo_precompile_set(a: u64) -> u64 {
    return zpc_is_precompile(a);
}

// tempo.tl tp_precompile -> zpc_call. A DELEGATECALL / CALLCODE into a zone
// precompile is the precompile's own business (execution.rs call rules), so
// it is passed through as is_direct = 0.
fn tempo_precompile_call(addr20: u64, caller20: u64, value32: u64, inp: u64, in_len: u64, gas: u64, env: u64) -> u64 {
    let a = zx_aw(addr20, 0);
    let c = zx_aw(caller20, 1);
    let direct = 1;
    if ev_pc_delegate == 1 {
        direct = 0;
    }
    zx_in_pc = 1;
    let st = zpc_call(a, c, inp, in_len, gas, ev_pc_static, direct);
    zx_in_pc = 0;
    if_pc_out = zpc_out;
    if_pc_out_len = zpc_out_len;
    if_pc_gas = zpc_gas_used;
    if st == 0 {
        if_pc_success = 1;
        if zpc_refund != 0 {
            sx_refund_add(zpc_refund);
        }
    } else if st == 1 {
        if_pc_success = 0;
    } else {
        if_pc_success = 2;
        if st == 3 {
            zx_tx_fail();
        }
    }
    if if_pc_gas > gas {
        if_pc_gas = gas;
    }
    return IF_OK;
}

// 0xef: tempo 446e948 (the zone's revm) has no configurable accounts, so
// 0xef is an undefined opcode at every fork (tempo.tl tp_op_ef halts: no
// account is registered on a zone). Never reached.
fn tempo_account_call(account20: u64, inp: u64, in_len: u64, gas: u64, env: u64) -> u64 {
    if_pc_success = 2;
    if_pc_out_len = 0;
    if_pc_gas = gas;
    return IF_OK;
}

// zones contract_creation.rs: CREATE / CREATE2 halt NotActivated unless the
// executing address is in CONTRACT_DEPLOYER_ALLOWLIST, which is empty.
fn tempo_create_allowed(self_i: u64) -> u64 {
    return 0;
}

// ---- BLOCKHASH: revm State::block_hash (block_hashes, then the database) ----

fn zx_bh_find(n: u64) -> u64 {
    let k = 0;
    while k < zx_bh_n fuel ZX_MAXBH {
        if zx_bh_num[k] == n {
            return k + 1;
        }
        k = k + 1;
    }
    return 0;
}

// State.block_hashes.insert(n, hash32) (evm.rs execute_zone_block); returns
// 1 when n was already there with a different hash (ConflictingBlockHash).
fn zx_bh_insert(n: u64, h32: u64) -> u64 {
    let f = zx_bh_find(n);
    if f != 0 {
        if zx_eqb(zx_bh + 32 * (f - 1), h32, 32) == 0 {
            return 1;
        }
        return 0;
    }
    if zx_bh_n == ZX_MAXBH {
        rt_fatal(97);
    }
    zx_bh_num[zx_bh_n] = n;
    zx_cp(zx_bh + 32 * zx_bh_n, h32, 32);
    zx_bh_n = zx_bh_n + 1;
    return 0;
}

fn tempo_blockhash(d: u64, n: u64) -> u64 {
    let f = zx_bh_find(n);
    if f != 0 {
        w_from_be(d, zx_bh + 32 * (f - 1), 0, 32);
        return 1;
    }
    let b = zx_b + 128;
    let r = zdb_block_hash(n, b);
    if r != 0 {
        zx_db_fail(r);
        w_zero(d);
        return 1;
    }
    zx_bh_insert(n, b);
    w_from_be(d, b, 0, 32);
    return 1;
}

// ---- lazy loads (tempo.tl tp_miss_acct / tp_miss_slot) ----

// tp_miss_acct(i) calls this for the account slot just created (i = sx_n - 1).
fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    let i = tp_cur;
    zx_bexist[i] = 0;
    zx_codesoft[i] = 0;
    zx_bnonce[i] = 0;
    w_zero(zx_bbal + 32 * i);
    zx_cp(zx_bch + 32 * i, zx_empty_ch, 32);
    zx_cp(zx_lch + 32 * i, zx_empty_ch, 32);
    if zx_soft == 2 {
        return IF_UNAVAILABLE;
    }
    let r = zdb_basic(addr20);
    if r != 0 {
        if zx_soft == 0 {
            zx_db_fail(r);
        } else {
            tp_load_failed = 1;      // revm reads it at its first real access (tempo.tl tp_hit_acct)
        }
        return IF_UNAVAILABLE;
    }
    if zdb_exists == 0 {
        return IF_UNAVAILABLE;
    }
    zx_cp(bal32, zdb_balance, 32);
    zx_cp(codehash32, zdb_code_hash, 32);
    if_nonce = zdb_nonce;
    // An EIP-161-empty account that is in the trie exists (revm loads it
    // as Loaded, and a touch deletes it at commit): live in state.tl too.
    zx_bexist[i] = 1;
    tp_live_empty = 1;
    zx_bnonce[i] = zdb_nonce;
    w_from_be(zx_bbal + 32 * i, zdb_balance, 0, 32);
    zx_cp(zx_bch + 32 * i, zdb_code_hash, 32);
    zx_cp(zx_lch + 32 * i, zdb_code_hash, 32);
    return IF_OK;
}

// A code hash missing from the bytecode pool: the account gets the 1-byte
// placeholder code [0xfe] (so it stays a non-empty account with code, as its
// code hash says) and zx_codesoft; a top-level call target or tx caller with
// placeholder code is revm's MissingCode (zx_need_code).
fn state_code(codehash32: u64) -> u64 {
    let i = tp_cur;
    let r = zdb_code_by_hash(codehash32);
    if r != 0 && tp_code_retry == 1 {
        zx_db_fail(r);               // revm loads this code now (tempo.tl tp_code_load)
        return IF_OK;
    }
    if r != 0 {
        tp_load_failed = 1;
        zx_codesoft[i] = 1;
        zx_codeerr = r;
        if_code = zx_ph;
        if_code_len = 1;
        return IF_OK;
    }
    if_code = zdb_code;
    if_code_len = zdb_code_len;
    return IF_OK;
}

// 1 when account slot i has a non-empty code hash (TIP-20 is_initialized),
// counting code the bytecode pool did not carry.
fn zx_has_code(i: u64) -> u64 {
    return sx_clen[i] != 0;
}

fn zx_code_is_placeholder(i: u64) -> u64 {
    return zx_codesoft[i] == 1 && sx_clen[i] == 1 && load8(sx_code[i]) == 0xfe;
}

// revm load_account_with_code for account slot i (tx caller, top-level call
// target): placeholder code is the bytecode pool's MissingCode. Returns 1 then.
fn zx_need_code(i: u64) -> u64 {
    if zx_code_is_placeholder(i) {
        zx_db_fail(zx_codeerr);
        return 1;
    }
    return 0;
}

fn zx_is_tip403(w: u64) -> u64 {
    // TIP403_REGISTRY_ADDRESS 0x403c000000000000000000000000000000000000
    return load64(w + 24) == 0 && load64(w + 16) == 0x403C0000 && load64(w + 8) == 0 && load64(w) == 0;
}

fn zx_tempo_state_w(d: u64) -> u64 {
    return zx_addr(d, 0x1c000000, 0, 0);    // TEMPO_STATE_ADDRESS 0x1c00..00
}

// tp_miss_slot(e) calls this for the storage entry just created (e = sx_sn - 1).
fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    let e = tp_cur;
    let a = sx_ent(e);
    let i = load64(a);
    if zx_t403_i == 0 && zx_is_tip403(acct_addr(i)) {
        zx_t403_i = i + 1;
    }
    if zx_t403_i == i + 1 {
        zx_t403_e[zx_t403_n] = e;
        zx_t403_n = zx_t403_n + 1;
        zx_overlay_read(addr20, slot32, out32);
        return IF_OK;
    }
    let r = zdb_storage(addr20, slot32, out32);
    if r != 0 {
        if zx_soft == 0 {
            zx_db_fail(r);
        } else {
            tp_load_failed = 1;      // read at the first real access (tempo.tl tp_hit_slot)
        }
        zx_zero32(out32);
    }
    w_from_be(zx_borig + 32 * e, out32, 0, 32);
    return IF_OK;
}

fn zx_is_zero32(b: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        if load8(b + k) != 0 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

fn zx_zero32(b: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        store8(b + k, 0);
        k = k + 1;
    }
    return 0;
}

// sx_sfind(0, ti, k, 1) - 1 for the overlay's TempoState read, with the
// node hooks called here: state_sload reaches this, so the entry lookup is
// the hook-free sx_slookup and state.tl's lookup never re-enters itself.
fn zx_sfind_tempo(ti: u64, k: u64) -> u64 {
    let r = sx_slookup(ti, k, 1);
    if r >= SX_NEW {
        let n = r - SX_NEW;
        tp_miss_slot(n);
        if ti < SX_MAXA && sx_cmask[ti] == 1 {
            sx_mask_ent(n);
        }
        return n;
    }
    tp_hit_slot(r - 1);
    return r - 1;
}

// L1OverlayDB::storage for the TIP-403 registry: the anchor is the L1
// state's (set by this tx's advanceTempo), else TempoState's block number
// in the committed zone state; a failing read is a non-database EVMError.
// addr20 and slot32 are tempo.tl's scratch (tp_miss_slot), which loading
// TempoState's slot here reuses: the key is kept aside and put back.
fn zx_overlay_read(addr20: u64, slot32: u64, out32: u64) -> u64 {
    zx_zero32(out32);
    let anchor = 0;
    let v = zpc_l1_anchor_get();
    if v != 0 {
        anchor = v - 1;
    } else {
        let ts = zx_tempo_state_w(zx_tw(2));
        let ti = sx_slot(ts);
        let k = zx_tw(3);
        w_set64(k, 1);              // TempoState.tempo_block_number (slot 1)
        zx_cp(zx_ovk, addr20, 20);
        zx_cp(zx_ovk + 20, slot32, 32);
        let cur = tp_cur;
        let te = zx_sfind_tempo(ti, k);
        tp_cur = cur;               // a failed TempoState load stays this read's (tp_load_failed)
        zx_cp(addr20, zx_ovk, 20);
        zx_cp(slot32, zx_ovk + 20, 32);
        let ow = sx_ent(te) + 72;   // value at the start of this tx (State, not the journal)
        if w_fits64(ow) == 0 {
            zx_tx_fail();           // ZoneDbError::AnchorOverflow
            return 0;
        }
        anchor = w_low64(ow);
    }
    let r = zpc_l1_read_unmetered(addr20, slot32, anchor, out32);
    if r != 0 {
        zx_tx_fail();               // ZoneDbError::L1State
        zx_zero32(out32);
    }
    return 0;
}

// Start of every transaction attempt (also system calls): overlay slots read
// by earlier transactions are parked on an unreachable account so the next
// access re-reads them at the then-current anchor (revm drops the journal).
fn zx_overlay_new_tx() -> u64 {
    if zx_t403_n == 0 {
        return 0;
    }
    if zx_dummy_i == 0 {
        let d = zx_tw(4);
        w_zero(d);
        store64(d + 24, 1);         // not an address: never reached by the EVM
        let soft = zx_soft;
        zx_soft = 2;                // no witness read at all (zevm state_account)
        zx_dummy_i = sx_slot(d) + 1;
        zx_soft = soft;
    }
    let k = 0;
    while k < zx_t403_n fuel ZX_MAXS {
        store64(sx_ent(zx_t403_e[k]), zx_dummy_i - 1);
        k = k + 1;
    }
    zx_t403_n = 0;
    return 0;
}

// ZoneEvm sanitize_state: a transition that changes the TIP-403 registry
// (account info or any slot) is a non-database EVMError (L1Write).
var zx_t403_nonce: u64;
var zx_t403_clen: u64;
var zx_t403_code: u64;
var zx_t403_had: u64;      // 1 + account slot when the registry account was in the cache at tx start

fn zx_t403_w(d: u64) -> u64 {
    return zx_addr(d, 0x403C0000, 0, 0);
}

fn zx_t403_begin() -> u64 {
    zx_t403_had = sx_lookup(zx_t403_w(zx_tw(5)));
    if zx_t403_had != 0 {
        let i = zx_t403_had - 1;
        zx_t403_nonce = sx_nonce[i];
        zx_t403_clen = sx_clen[i];
        zx_t403_code = sx_code[i];
    }
    return 0;
}

fn zx_t403_changed() -> u64 {
    let f = sx_lookup(zx_t403_w(zx_tw(5)));
    if f != 0 {
        let i = f - 1;
        if zx_t403_had != 0 {
            if sx_nonce[i] != zx_t403_nonce || sx_clen[i] != zx_t403_clen || sx_code[i] != zx_t403_code {
                return 1;
            }
        } else if sx_nonce[i] != zx_bnonce[i] {
            return 1;                // loaded in this tx: compare with the witness
        }
    }
    let k = 0;
    while k < zx_t403_n fuel ZX_MAXS {
        let a = sx_ent(zx_t403_e[k]);
        if w_eq(a + 40, a + 72) == 0 {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// node/iface.tl existence probe (tempo.tl tp_miss_acct, for an empty account after
// state_account answered IF_OK): never reached here, since state_account sets
// tp_live_empty for every account it finds; 0 as in tempo_iface_stub.tl.
fn state_exists(addr20: u64) -> u64 {
    return 0;
}

// TIP-1108 config commitment (tempo.tl tp_cc_load, T14+ only): zone
// accounts carry no account extension, so zero.
fn state_config_commitment(addr20: u64, out32: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out32 + i, 0);
        i = i + 1;
    }
    return IF_OK;
}

fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
    return IF_OK;
}

// EIP-7610 collision probe: creation is disabled on zones (no CREATE reaches it).
fn state_has_storage(addr20: u64) -> u64 {
    return 0;
}

// Node write-back seams (tempo.tl tp_write_back): unused, the zone state
// stays in state.tl for the whole batch.
fn state_set_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    return IF_OK;
}

fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    return IF_OK;
}

fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    return IF_OK;
}

// The write-back's trie-key offer (exec/tempo.tl tp_hk): not taken here.
@total @span(k32, 32, h32, 32) fn state_hslot_offer(k32: u64, h32: u64) -> u64 {
    return 0;
}

fn state_destroy(addr20: u64) -> u64 {
    return IF_OK;
}
@legacy;
