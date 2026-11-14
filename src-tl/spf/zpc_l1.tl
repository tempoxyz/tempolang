// SPF zone precompiles: L1State (zones crates/precompiles/src/storage.rs),
// shared by the L1-backed precompiles and the zone database overlay
// (crates/evm/src/database.rs), and typed reads of the ZonePortal's
// storage on Tempo (tempo-precompiles zone_factory/portal.rs layout).
//
// Per transaction: the anchor (the Tempo block every L1 read of the tx is
// pinned to) and the access set of (account, slot) pairs read through the
// metered path. The provider is the Tempo witness database (tempo_db.tl:
// tdb_read_storage).
//
// Portal layout (slot: field @byte offset): 0 admin, 1 zone_gas_rate @0
// withdrawal_batch_index @16, 2 block_hash, 3 current_deposit_queue_hash,
// 4 deposit_count .. bounceback_gas, 5 encryption_keys (Vec of {x; y_parity
// @0, activation_block @1}, 2 slots each), 6 token_configs[address]
// {enabled @0, deposits_active @1}, 7 enabled_tokens (Vec<address>),
// 8 refunds, 9-11 withdrawal_queue, 12 rpc_url, 13 pending_admin,
// 14 reentrancy, 15 zone_id/messenger, 16 verifier.., 17 zone_height,
// 18 sequencers, 19 reserved, 20 role[address] u8, 21 is_access_enforced @0
// is_gateway_enforced @1, 22 max_tempo_gas_rate u128, 23 leader, 24-25
// counters (pause_expiry @8 of 25), 26 token_enablement_hash.

const ZL_CAP = 8192;      // access set capacity (power of two)

const ZPR_NONE = 0;
const ZPR_SEQUENCER = 1;
const ZPR_ACCOUNT = 2;
const ZPR_CALLBACK_GATEWAY = 3;

var zl_portal: u64;       // portal address word
var zl_anchor: u64;       // 0 = None, else 1 + block
var zl_gen: u64;          // access-set generation (bumped per tx)
var zl_tab: u64;          // ZL_CAP entries of 72 bytes: gen, account word, slot word
var zl_cnt: u64;
var zl_w: u64;            // scratch words (8)
var zl_b: u64;            // 128 scratch bytes

fn zl_init() -> u64 {
    zl_portal = arena_alloc(32);
    zl_tab = arena_alloc(72 * ZL_CAP);
    zl_w = arena_alloc(32 * 8);
    zl_b = arena_alloc(128);
    zl_gen = 1;
    return 0;
}

fn zl_tw(k: u64) -> u64 {
    return zl_w + 32 * k;
}

// The zone's portal address on Tempo (ZoneChainSpec / SPFW config).
fn zpc_l1_set_portal(portal20: u64) -> u64 {
    return zc_addr_load(zl_portal, portal20);
}

// reset_transaction_state: anchor None, access set empty.
fn zpc_l1_reset() -> u64 {
    zl_anchor = 0;
    zl_gen = zl_gen + 1;
    zl_cnt = 0;
    return 0;
}

fn zpc_l1_anchor_get() -> u64 {
    return zl_anchor;
}

// set_anchor(new): 0 ok, 1 AnchorConflict.
fn zl_set_anchor(b: u64) -> u64 {
    if zl_anchor == 0 {
        zl_anchor = b + 1;
        return 0;
    }
    if zl_anchor == b + 1 {
        return 0;
    }
    return 1;
}

// read_l1_storage_unmetered(account, slot, block): 0 ok (out32 = value,
// 32 big-endian bytes), 1 AnchorConflict, 2 StorageUnavailable.
// Once the block has an error (zevm_iface.tl zx_first: the running tx has
// already failed, e.g. a zone account proof missing under a precompile's
// SLOAD of the TIP-403 registry, which revm's load_account reports before
// L1OverlayDB::storage runs) Rust has stopped executing, so tl's further
// reads must not reach the witness: a read there would record a missing
// Tempo slot (MissingTempoStorage) that the Rust SPF never reads.
fn zpc_l1_read_unmetered(account20: u64, slot32: u64, block: u64, out32: u64) -> u64 {
    if zx_first != 0 {
        zc_bzero(out32, 32);
        return 2;
    }
    if zl_set_anchor(block) != 0 {
        return 1;
    }
    if tdb_read_storage(account20, slot32, block, out32) != 0 {
        return 2;
    }
    return 0;
}

// advance_anchor(from, to): 0 ok, else a fatal (L1StateError) status.
fn zl_advance(from: u64, to: u64) -> u64 {
    if to <= from {
        return zq_fatal_set(62);
    }
    if zl_anchor != 0 {
        return zq_fatal_set(61);
    }
    zl_anchor = to + 1;
    return 0;
}

// Access-set probe: returns 1 when (a, k) was already read this tx; with
// insert, adds it.
fn zl_seen(a: u64, k: u64, insert: u64) -> u64 {
    let h = (load64(a) ^ wmul(load64(a + 16), 0x9E3779B97F4A7C15) ^ wmul(load64(k), 0xC2B2AE3D27D4EB4F) ^ load64(k + 8) ^ wmul(load64(k + 24), 0x165667B19E3779F9)) & (ZL_CAP - 1);
    while 1 fuel ZL_CAP {
        let e = zl_tab + 72 * h;
        if load64(e) != zl_gen {
            if insert {
                if zl_cnt + 1 >= ZL_CAP {
                    rt_fatal(96);
                }
                store64(e, zl_gen);
                w_copy(e + 8, a);
                w_copy(e + 40, k);
                zl_cnt = zl_cnt + 1;
            }
            return 0;
        }
        if w_eq(e + 8, a) && w_eq(e + 40, k) {
            return 1;
        }
        h = (h + 1) & (ZL_CAP - 1);
    }
    return 0;
}

// Metered L1 read (L1Storage::load + read_l1_storage): the anchor is the
// tx's, else TempoState.tempo_block_number (a metered zone SLOAD); charges
// warm 100 / cold 2100 per (account, slot) of the access set, then reads.
fn zl_read(a: u64, k: u64, out: u64) -> u64 {
    let anchor = 0;
    if zl_anchor != 0 {
        anchor = zl_anchor - 1;
    } else {
        let ts = zl_tw(0);
        zc_addr3(ts, 0x1c000000, 0, 0);
        let v = zl_tw(1);
        let r = zs_sload64(ts, 1, v);
        if r != 0 {
            return r;
        }
        if w_fits64(v) == 0 {
            return zq_overflow();
        }
        anchor = load64(v);
    }
    let cost = gp(GP_COLD_SLOAD);
    if zl_seen(a, k, 0) {
        cost = gp(GP_WARM);
    }
    let r1 = zc_use(cost);
    if r1 != 0 {
        return r1;
    }
    let a20 = zl_b;
    zc_addr_store(a20, a);
    let k32 = zl_b + 32;
    w_to_be(k32, 0, k);
    let o32 = zl_b + 64;
    let r2 = zpc_l1_read_unmetered(a20, k32, anchor, o32);
    if r2 == 1 {
        return zq_fatal_set(61);
    }
    if r2 == 2 {
        return zq_fatal_set(60);
    }
    zl_seen(a, k, 1);
    return w_from_be(out, o32, 0, 32);
}

// read_portal of the full slot s (u64 slot number).
fn zl_portal_slot(s: u64, out: u64) -> u64 {
    let k = zl_tw(2);
    w_set64(k, s);
    return zl_read(zl_portal, k, out);
}

fn zl_portal_read(k: u64, out: u64) -> u64 {
    return zl_read(zl_portal, k, out);
}

// has_portal_role(account, role): role[account] == role (u8 from a full slot).
var zl_res: u64;

fn zl_has_role(acct: u64, role: u64) -> u64 {
    let k = zl_tw(3);
    zc_map64(k, acct, 20);
    let v = zl_tw(4);
    let r = zl_read(zl_portal, k, v);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(v, 8) == 0 {
        return zq_overflow();
    }
    zl_res = load64(v) == role;
    return 0;
}

// read_portal_vec_len(select): the Vec's length slot as usize.
fn zl_vec_len(s: u64, out: u64) -> u64 {
    let v = zl_tw(5);
    let r = zl_portal_slot(s, v);
    if r != 0 {
        return r;
    }
    if w_fits64(v) == 0 {
        return zq_overflow();
    }
    store64(out, load64(v));
    return 0;
}
@legacy;
