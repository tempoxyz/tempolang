// Test-only stand-ins for the seams the zone EVM lane needs from other lanes
// (input/header/zone_db/tempo_db, zone precompiles, ztx). Never in the core.
// prefix zt_ for private helpers.
const SPI_B_NUMBER = 0;
const SPI_B_PARENT_HASH = 1;
const SPI_B_TIMESTAMP = 2;
const SPI_B_MILLIS = 3;
const SPI_B_BENEFICIARY = 4;
const SPI_B_KIND = 5;
const SPI_B_DEPOSITS = 6;
const SPI_B_DECRYPTIONS = 8;
const SPI_B_ENABLED_TOKENS = 10;
const SPI_B_NHEADERS = 12;
const SPI_B_HEADERS = 13;
const SPI_B_HAS_FINALIZE = 14;
const SPI_B_FINALIZE_COUNT = 15;
const SPI_B_NSENDERS = 16;
const SPI_B_SENDERS = 17;
const SPI_B_NTXS = 18;
const SPI_B_TXS = 19;
const SH_GAS_LIMIT = 32;
const SH_FLAGS = 56;
const SH_BASE_FEE = 64;
const SH_BLOB_GAS_USED = 72;
const SH_EXCESS_BLOB_GAS = 80;
const SH_SIZE = 808;
const SH_HAS_BASE_FEE = 1;
const SH_HAS_BLOB_GAS_USED = 4;
const SH_HAS_EXCESS_BLOB_GAS = 8;

var spi_cfg: u64;
// No blob schedule (reth's None), so zevm never prices blobs: assemble.tl's
// blob fee helpers are never reached.
fn scfg_blob_params(t: u64) -> u64 {
    return 0;
}
var sa_fee_lo: u64;
var sa_fee_hi: u64;
fn sa_next_excess(bp: u64, excess: u64, used: u64, base_fee: u64) -> u64 {
    return 0;
}
fn sa_blob_fee(bp: u64, excess: u64) -> u64 {
    return 0;
}
var spi_cfg_len: u64;
var zt_blk: u64;
fn spi_blk(i: u64) -> u64 {
    return zt_blk;
}
var twd_missing: u64;

// ---- zone db: up to 64 accounts, 256 slots (addr20 keyed) ----
var zdb_exists: u64;
var zdb_nonce: u64;
var zdb_balance: u64;
var zdb_code_hash: u64;
var zdb_code: u64;
var zdb_code_len: u64;
var zt_a: u64;        // 64 records of 128: addr(32) nonce(8) code ptr(8) code len(8) hash(32)
var zt_na: u64;
var zt_s: u64;        // 256 records of 96: addr(32) key(32) val(32)
var zt_ns: u64;
var zt_fail_addr: u64; // 20 bytes; reads of it fail when zt_fail_on
var zt_fail_on: u64;
var zt_reads: u64;
var zt_diff_n: u64;
var zt_diff_s: u64;

fn zt_init() -> u64 {
    zt_a = arena_alloc(128 * 64);
    zt_s = arena_alloc(96 * 256);
    zdb_balance = arena_alloc(32);
    zdb_code_hash = arena_alloc(32);
    zt_fail_addr = arena_alloc(32);
    return 0;
}

fn zt_find(a20: u64) -> u64 {
    let i = 0;
    while i < zt_na fuel 64 {
        if zx_eqb(zt_a + 128 * i, a20, 20) {
            return i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn zt_add_account(a20: u64, nonce: u64, code: u64, clen: u64) -> u64 {
    let r = zt_a + 128 * zt_na;
    zx_cp(r, a20, 20);
    store64(r + 32, nonce);
    store64(r + 40, code);
    store64(r + 48, clen);
    keccak256(code, clen, r + 56);
    zt_na = zt_na + 1;
    return 0;
}

fn zt_add_slot(a20: u64, k: u64, v: u64) -> u64 {
    let r = zt_s + 96 * zt_ns;
    zx_cp(r, a20, 20);
    zy_put_word64(r + 32, k);
    zy_put_word64(r + 64, v);
    zt_ns = zt_ns + 1;
    return 0;
}

fn zdb_basic(a20: u64) -> u64 {
    zt_reads = zt_reads + 1;
    if zt_fail_on && zx_eqb(a20, zt_fail_addr, 20) {
        return 256 + 6;
    }
    let f = zt_find(a20);
    let i = 0;
    while i < 32 fuel 32 {
        store8(zdb_balance + i, 0);
        i = i + 1;
    }
    if f == 0 {
        zdb_exists = 0;
        return 0;
    }
    let r = zt_a + 128 * (f - 1);
    zdb_exists = 1;
    zdb_nonce = load64(r + 32);
    zx_cp(zdb_code_hash, r + 56, 32);
    return 0;
}

fn zdb_code_by_hash(h: u64) -> u64 {
    let i = 0;
    while i < zt_na fuel 64 {
        let r = zt_a + 128 * i;
        if zx_eqb(r + 56, h, 32) {
            zdb_code = load64(r + 40);
            zdb_code_len = load64(r + 48);
            return 0;
        }
        i = i + 1;
    }
    return 513;
}

fn zdb_storage(a20: u64, k32: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < zt_ns fuel 256 {
        let r = zt_s + 96 * i;
        if zx_eqb(r, a20, 20) && zx_eqb(r + 32, k32, 32) {
            zx_cp(out, r + 64, 32);
        }
        i = i + 1;
    }
    return 0;
}

fn zdb_block_hash(n: u64, out: u64) -> u64 {
    zy_put_word64(out, 0xbbbb0000 + n);
    return 0;
}

fn zdb_diff_begin() -> u64 {
    zt_diff_n = 0;
    zt_diff_s = 0;
    return 0;
}

fn zdb_diff_account(a20: u64, exists: u64, nonce: u64, bal: u64, ch: u64, known: u64) -> u64 {
    zt_diff_n = zt_diff_n + 1;
    put('A'); put(' '); zt_hex(a20, 20); put(' '); put_num(exists); put(' '); put_num(nonce); put(' '); zt_hex(ch, 4); put(' '); put_num(known); put(10);
    return 0;
}

fn zdb_diff_storage(a20: u64, k: u64, v: u64) -> u64 {
    zt_diff_s = zt_diff_s + 1;
    put('S'); put(' '); zt_hex(a20, 20); put(' '); zt_hex(k + 24, 8); put(' '); zt_hex(v + 24, 8); put(10);
    return 0;
}

fn zdb_state_root(out: u64) -> u64 {
    return 0;
}

fn zt_hex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { put('0' + h); } else { put('a' + h - 10); }
        if l < 10 { put('0' + l); } else { put('a' + l - 10); }
        i = i + 1;
    }
    return 0;
}

// ---- zone precompiles: ZoneInbox / ZoneOutbox answer success, no gas ----
var zpc_out: u64;
var zpc_out_len: u64;
var zpc_gas_used: u64;
var zpc_refund: u64;
var zt_pc_calls: u64;
var zt_pc_fail: u64;

fn zpc_init() -> u64 {
    return 0;
}

fn zpc_is_precompile(a: u64) -> u64 {
    if load64(a + 24) == 0 && load64(a + 16) == 0x1c000000 && load64(a + 8) == 0 && load64(a) < 3 {
        return 1;
    }
    return 0;
}

fn zpc_call(a: u64, c: u64, inp: u64, n: u64, gas: u64, st: u64, direct: u64) -> u64 {
    zt_pc_calls = zt_pc_calls + 1;
    zpc_out = inp;
    zpc_out_len = 0;
    zpc_gas_used = 0;
    zpc_refund = 0;
    return zt_pc_fail;
}

fn zpc_l1_reset() -> u64 { return 0; }
fn zpc_l1_anchor_get() -> u64 { return 0; }
fn zpc_l1_read_unmetered(a20: u64, s32: u64, b: u64, out: u64) -> u64 { return 0; }
fn zpc_set_tx(h: u64, p: u64) -> u64 { return 0; }
fn zpc_clear_tx() -> u64 { return 0; }
fn zpc_set_millis(m: u64) -> u64 { return 0; }
fn zpc_keychain_set_tx_origin(w: u64) -> u64 { return 0; }
fn zpc_fm_default_fee_token(out: u64) -> u64 {
    zx_addr(out, 0x20C00000, 0, 0);
    return 0;
}
fn zpc_tip20_is_initialized(w: u64) -> u64 { return 1; }
fn zpc_tip20_balance_slot(holder: u64, out: u64) -> u64 {
    w_copy(out, holder);
    return 0;
}
fn zpc_fm_collect_pre(p: u64, t: u64, amt: u64, b: u64) -> u64 { return 0; }
fn zpc_fm_collect_post(p: u64, t: u64, a: u64, r: u64, b: u64) -> u64 { return 0; }
fn zpc_nc_init(p: u64, t: u64, hk: u64, k: u64) -> u64 { return 0; }

fn zpc_nonce_get(a: u64, k: u64, out: u64) -> u64 { w_zero(out); return 0; }
fn zpc_nonce_increment(a: u64, k: u64) -> u64 { return 0; }
fn zpc_expiring_nonce_check(h: u64, vb: u64) -> u64 { return 0; }
fn zpc_noncred_clear() -> u64 { return 0; }
fn zpc_noncred_set(p: u64, t: u64, hk: u64, k: u64) -> u64 { return 0; }
fn zpc_l1_set_portal(p: u64) -> u64 { return 0; }
var zpc_kc_is_admin: u64;
var zpc_kc_expiry: u64;
var zpc_kc_enforce: u64;
var zpc_kc_sig_type: u64;
var zpc_kc_gas_used: u64;
fn zpc_keychain_validate(u: u64, k: u64, ts: u64, st: u64) -> u64 { return 0; }
fn zpc_keychain_set_tx_key(k: u64) -> u64 { return 0; }
fn zpc_keychain_authorize(c: u64, g: u64) -> u64 { return 0; }
fn zpc_keychain_authorize_transfer(p: u64, t: u64, a: u64) -> u64 { return 0; }
fn zpc_keychain_call_scopes(u: u64, k: u64, g: u64) -> u64 { zpc_kc_gas_used = 0; return 0; }
@legacy;
