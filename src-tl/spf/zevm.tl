// SPF zone EVM: one zone block (zones crates/spf/src/execution/evm.rs
// execute_zone_block over ZoneBlockExecutor (crates/evm/src/executor.rs),
// alloy-evm 0.39 EthBlockExecutor and TempoEvmConfig::next_evm_env), the
// results block assembly needs, and the block's state diff for the state root.
//
// The zone state lives in state.tl for the whole batch (zevm_batch_begin);
// zevm_execute_block runs, in order: decode + recover every user tx, the
// parent block hash, the EVM env, pre-execution system calls, the
// advanceTempo / advanceTempoHeaders system tx, the user txs, the optional
// finalizeWithdrawalBatch system tx, then ZoneBlockExecutor::finish and
// EthBlockExecutor::finish. Errors go through spf_fail (out.tl) with the
// Rust's precedence: a missing Tempo read, else the block's first database
// error, else the variant of the step that failed. Prefix zv_ (zevm_ for
// the exported API).

const ZV_MAXTX = 65536;
const ZV_HEAP = 268435456;            // tx encodings + receipt logs of one block
const ZV_EXECUTING = 1;
const ZV_CHECKPOINT = 2;
const ZV_FINALIZED = 3;

var zv_inited: u64;
var zv_t: u64;
var zv_heap: u64;
var zv_hp: u64;
var zv_ntx: u64;
var zv_tx_a: [u64; ZV_MAXTX];
var zv_tx_l: [u64; ZV_MAXTX];
var zv_rc_type: [u64; ZV_MAXTX];
var zv_rc_ok: [u8; ZV_MAXTX];
var zv_rc_cum: [u64; ZV_MAXTX];
var zv_rc_la: [u64; ZV_MAXTX];
var zv_rc_ll: [u64; ZV_MAXTX];
var zv_cum: u64;                      // cumulative_tx_gas_used
var zv_phase: u64;
var zv_nreq: u64;
var zv_req_a: [u64; 4];
var zv_req_l: [u64; 4];
var zv_blk: u64;                      // input block record (spi_blk)
var zv_bi: u64;
// block env (TempoEvmConfig::next_evm_env + the zone base fee policy)
var zv_number: u64;
var zv_timestamp: u64;
var zv_millis: u64;
var zv_gas_limit: u64;
var zv_beneficiary: u64;              // 20 bytes
var zv_zero32: u64;
var zv_spec: Hardfork;                // TempoHardfork (Genesis .. T14)
var zv_tempo: Fork;                   // gas.tl Fork
var zv_chain_id: u64;
var zv_prague: u64;
var zv_cancun: u64;
var zv_shanghai: u64;
var zv_paris: u64;
// state diff of the last block: snapshots are taken at zevm_block_snapshot
var zv_snap_na: u64;                  // account slots that existed at the block start
var zv_snap_ns: u64;                  // storage entries that existed at the block start
var zv_wiped: [u8; 65536];

fn zevm_init() -> u64 {
    if zv_inited == 1 {
        return 0;
    }
    zv_inited = 1;
    exec_init();
    zx_init();
    zy_init();
    zpc_init();
    ztx_init();
    zh_init();
    zv_t = arena_alloc(32 * 16);
    zv_heap = arena_alloc(ZV_HEAP);
    zv_beneficiary = arena_alloc(32);
    zv_zero32 = arena_alloc(32);
    return 0;
}

fn zv_tw(k: u64) -> u64 {
    return zv_t + 32 * k;
}

fn zv_alloc(n: u64) -> u64 {
    let p = zv_heap + zv_hp;
    if zv_hp + n + 8 > ZV_HEAP {
        rt_fatal(97);
    }
    zv_hp = (zv_hp + n + 7) / 8 * 8;
    return p;
}

// The batch starts from the parent state: an empty cache that loads lazily.
fn zevm_batch_begin() -> u64 {
    tp_miss = 0;
    sx_reset();
    tp_miss = 1;
    zx_bh_n = 0;
    zx_t403_i = 0;
    zx_t403_n = 0;
    zx_dummy_i = 0;
    zv_snap_na = 0;
    zv_snap_ns = 0;
    return 0;
}

// ---- config (SPFW config TLV, docs/ARCHITECTURE.md, SPFW v1) ----

// Address of the value of tag, its length in zv_cfg_len; 0 when absent.
var zv_cfg_len: u64;

fn zv_cfg(tag: u64) -> u64 {
    let p = spi_cfg;
    let e = spi_cfg + spi_cfg_len;
    while p + 16 <= e fuel 1048576 {
        let t = load64(p);
        let n = load64(p + 8);
        if t == tag {
            zv_cfg_len = n;
            return p + 16;
        }
        p = p + 16 + n;
    }
    zv_cfg_len = 0;
    return 0;
}

fn zv_cfg_u64(tag: u64) -> u64 {
    let v = zv_cfg(tag);
    if v == 0 {
        return 0;
    }
    return load64(v);
}

// ForkCondition::active_at_timestamp: kind 2 with t >= timestamp.
fn zv_fork_ts(tag: u64, t: u64) -> u64 {
    let v = zv_cfg(tag);
    if v == 0 {
        return 0;
    }
    return load64(v) == 2 && t >= load64(v + 8);
}

// ForkCondition::active_at_block: kind 1 with n >= block, kind 3 with n >= activation block.
fn zv_fork_block(tag: u64, n: u64) -> u64 {
    let v = zv_cfg(tag);
    if v == 0 {
        return 0;
    }
    let k = load64(v);
    if k == 1 || k == 3 {
        return n >= load64(v + 8);
    }
    return 0;
}

// TempoHardfork::VARIANTS of the SPFW v1 config (tags 0x200 + i): the tempo-chainspec the
// zones pin builds on, which ends at T14. A variant added here (a zones bump to a tempo
// with T15) adds its tag to spf.tl SCFG_NTEMPO and must name its Fork in zv_tempo_of,
// whose match has no _ arm (error 80 until it does).
enum Hardfork {
    Genesis,
    T0,
    T1,
    T1A,
    T1B,
    T1C,
    T2,
    T3,
    T4,
    T5,
    T6,
    T7,
    T8,
    T9,
    T10,
    T11,
    T12,
    T13,
    T14,
}

// tempo_hardfork_at(t): the last TempoHardfork active at t, else Genesis.
fn zv_tempo_hardfork_at(t: u64) -> Hardfork {
    let i = Hardfork.count - 1;
    while i > 0 fuel Hardfork.count {
        if zv_fork_ts(0x200 + i, t) {
            return Hardfork(i);
        }
        i = i - 1;
    }
    return Hardfork.Genesis;
}

// gas.tl's Tempo fork for a TempoHardfork: the same names from T0; Genesis runs T0's
// rules (as the node adapter).
fn zv_tempo_of(h: Hardfork) -> Fork {
    let f = Fork.T0;
    match h {
        Hardfork.Genesis | Hardfork.T0 => {
            f = Fork.T0;
        }
        Hardfork.T1 => {
            f = Fork.T1;
        }
        Hardfork.T1A => {
            f = Fork.T1A;
        }
        Hardfork.T1B => {
            f = Fork.T1B;
        }
        Hardfork.T1C => {
            f = Fork.T1C;
        }
        Hardfork.T2 => {
            f = Fork.T2;
        }
        Hardfork.T3 => {
            f = Fork.T3;
        }
        Hardfork.T4 => {
            f = Fork.T4;
        }
        Hardfork.T5 => {
            f = Fork.T5;
        }
        Hardfork.T6 => {
            f = Fork.T6;
        }
        Hardfork.T7 => {
            f = Fork.T7;
        }
        Hardfork.T8 => {
            f = Fork.T8;
        }
        Hardfork.T9 => {
            f = Fork.T9;
        }
        Hardfork.T10 => {
            f = Fork.T10;
        }
        Hardfork.T11 => {
            f = Fork.T11;
        }
        Hardfork.T12 => {
            f = Fork.T12;
        }
        Hardfork.T13 => {
            f = Fork.T13;
        }
        Hardfork.T14 => {
            f = Fork.T14;
        }
    }
    return f;
}

// ---- results ----

fn zevm_ntx() -> u64 {
    return zv_ntx;
}

fn zevm_tx(k: u64) -> u64 {
    return zv_tx_a[k];
}

fn zevm_tx_addr(k: u64) -> u64 {
    return zv_tx_a[k];
}

fn zevm_tx_len(k: u64) -> u64 {
    return zv_tx_l[k];
}

fn zevm_rcpt_type(k: u64) -> u64 {
    return zv_rc_type[k];
}

fn zevm_rcpt_success(k: u64) -> u64 {
    return zv_rc_ok[k];
}

fn zevm_rcpt_cumgas(k: u64) -> u64 {
    return zv_rc_cum[k];
}

fn zevm_rcpt_logs_addr(k: u64) -> u64 {
    return zv_rc_la[k];
}

fn zevm_rcpt_logs_len(k: u64) -> u64 {
    return zv_rc_ll[k];
}

fn zevm_gas_used() -> u64 {
    return zv_cum;
}

fn zevm_blob_gas_used() -> u64 {
    return 0;
}

fn zevm_nreq() -> u64 {
    return zv_nreq;
}

fn zevm_req_addr(k: u64) -> u64 {
    return zv_req_a[k];
}

fn zevm_req_len(k: u64) -> u64 {
    return zv_req_l[k];
}

fn zevm_env_number() -> u64 {
    return zv_number;
}

fn zevm_env_timestamp() -> u64 {
    return zv_timestamp;
}

fn zevm_env_millis() -> u64 {
    return zv_millis;
}

fn zevm_env_beneficiary() -> u64 {
    return zv_beneficiary;
}

fn zevm_env_basefee() -> u64 {
    return 0;
}

fn zevm_env_gas_limit() -> u64 {
    return zv_gas_limit;
}

// prev_randao: Some(0) after Paris (always on Tempo), else None (0).
fn zevm_env_prevrandao() -> u64 {
    if zv_paris {
        return zv_zero32;
    }
    return 0;
}

fn zevm_env_difficulty() -> u64 {
    return zv_zero32;
}

fn zevm_env_spec() -> u64 {
    return zv_spec;
}

// Records tx k's envelope (raw EIP-2718 bytes at a).
fn zevm_add_tx(a: u64, n: u64) -> u64 {
    if zv_ntx == ZV_MAXTX {
        rt_fatal(97);
    }
    zv_tx_a[zv_ntx] = a;
    zv_tx_l[zv_ntx] = n;
    return 0;
}

// The receipt of the tx just recorded with zevm_add_tx (TempoReceiptBuilder):
// type, success, cumulative gas, and the logs logs.tl holds now.
fn zevm_add_receipt(ty: u64, ok: u64, gas_used: u64) -> u64 {
    let k = zv_ntx;
    zv_cum = zv_cum + gas_used;
    zv_rc_type[k] = ty;
    zv_rc_ok[k] = ok;
    zv_rc_cum[k] = zv_cum;
    let n = lg_rlp();
    let a = zv_alloc(n);
    zx_cp(a, lg_o(), n);
    zv_rc_la[k] = a;
    zv_rc_ll[k] = n;
    zv_ntx = k + 1;
    return 0;
}

// An EIP-7685 request of type ty with data out[0..n) (empty: none).
fn zevm_add_request(ty: u64, out: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let a = zv_alloc(n + 1);
    store8(a, ty);
    zx_cp(a + 1, out, n);
    zv_req_a[zv_nreq] = a;
    zv_req_l[zv_nreq] = n + 1;
    zv_nreq = zv_nreq + 1;
    return 0;
}

// ---- system tx envelope ----

// The integer v at p in the span a[0..cap); returns the address after it.
fn zv_rlp_uint(a: u64, cap: u64, p: u64, v: u64) -> u64 {
    return p + rlp_put_u64_s(a, cap, p - a, v);
}

// A header (base 0x80 or 0xc0) for n bytes at p in the span a[0..cap); returns
// the address after it.
fn zv_rlp_hdr(a: u64, cap: u64, p: u64, base: u64, n: u64) -> u64 {
    return p + rlp_put_hdr_s(a, cap, p - a, base, n);
}

fn zv_rlp_hdr_len(n: u64) -> u64 {
    if n < 56 {
        return 1;
    }
    return 1 + rlp_be_len(n);
}

// TempoTxEnvelope::Legacy(Signed(TxLegacy{chain_id: Some(zv_chain_id),
// nonce 0, gas_price 0, gas_limit 0, to, value 0, input}, TEMPO_SYSTEM_TX_SIGNATURE)):
// rlp [0, 0, 0, to, 0, input, chain_id * 2 + 35, 0, 0]. Recorded as the next tx;
// returns its index.
fn zevm_encode_system_tx(to_w: u64, data: u64, n: u64) -> u64 {
    let v = zv_chain_id * 2 + 35;
    let dh = 1;
    if n == 1 && load8(data) < 128 {
        dh = 0;
    } else {
        dh = zv_rlp_hdr_len(n);
    }
    let payload = 3 + 21 + 1 + dh + n + 1 + rlp_be_len(v) + 2;
    if v < 128 {
        payload = payload - rlp_be_len(v);
    }
    let total = zv_rlp_hdr_len(payload) + payload;
    let a = zv_alloc(total);
    let p = zv_rlp_hdr(a, total, a, 0xc0, payload);
    store8(p, 0x80);
    store8(p + 1, 0x80);
    store8(p + 2, 0x80);
    store8(p + 3, 0x94);
    w_to_be(zv_tw(0), 0, to_w);
    zx_cp(p + 4, zv_tw(0) + 12, 20);
    p = p + 24;
    store8(p, 0x80);
    p = p + 1;
    if dh == 0 {
        store8(p, load8(data));
        p = p + 1;
    } else {
        p = zv_rlp_hdr(a, total, p, 0x80, n);
        zx_cp(p, data, n);
        p = p + n;
    }
    p = zv_rlp_uint(a, total, p, v);
    store8(p, 0x80);
    store8(p + 1, 0x80);
    p = p + 2;
    if p != a + total {
        rt_fatal(98);
    }
    zevm_add_tx(a, total);
    return zv_ntx;
}

// ---- errors ----

// The block failed at a step whose own error is (code, with block_index):
// execute_zone_block's error, or MissingTempoStorage when a Tempo read was
// missing (lib.rs checks that first), or the first database error.
fn zv_fail(code: u64) -> u64 {
    if twd_missing != 0 {
        spf_fail(SE_MissingTempoStorage, SI_NONE, SPF_NOIDX);
        return 1;
    }
    // alloy-evm's block system calls (EIP-2935 / 4788 / 7002 / 7251) turn every EVM error,
    // database errors included, into a BlockValidationError, which map_block_execution_error
    // cannot downcast: the step's own variant wins.
    if code == SE_BlockPreExecution || code == SE_BlockPostExecution {
        spf_fail(code, SI_NONE, zv_bi);
        return 1;
    }
    if zx_first == 1 {
        let c = zx_dberr;
        if c < 256 {
            spf_fail(SE_MptValidation, SI_DuplicateNodeHash - 1 + c, SPF_NOIDX);
        } else if c < 512 {
            spf_fail(SE_WitnessDatabase, SI_Mpt, SPF_NOIDX);
        } else {
            spf_fail(SE_WitnessDatabase, SI_MissingCode + c - 513, SPF_NOIDX);
        }
        return 1;
    }
    spf_fail(code, SI_NONE, zv_bi);
    return 1;
}

// ---- block execution ----

fn zv_block_reset() -> u64 {
    zx_first = 0;
    zx_dberr = 0;
    zx_in_pc = 0;
    zv_ntx = 0;
    zv_cum = 0;
    zv_hp = 0;
    zv_nreq = 0;
    zv_phase = 0;
    return 0;
}

// Block-start snapshots for the state diff (accounts and storage loaded
// later in the block snapshot themselves at load, zevm_iface.tl).
// Block-level: every cached account and entry (cachescan).
@grant(cachescan) fn zv_snapshot() -> u64 {
    let i = 0;
    while i < acct_count() fuel 65536 {
        zx_bexist[i] = sx_live[i];
        zx_bnonce[i] = sx_nonce[i];
        w_copy(zx_bbal + 32 * i, sx_bal + 32 * i);
        zv_code_hash(i, zx_bch + 32 * i);
        zv_wiped[i] = 0;
        sx_gone[i] = 0;
        i = i + 1;
    }
    let e = 0;
    while e < sto_count() fuel 524288 {
        w_copy(zx_borig + 32 * e, sx_ent(e) + 40);
        e = e + 1;
    }
    zv_snap_na = acct_count();
    zv_snap_ns = sto_count();
    return 0;
}

// Current code hash of account slot i (bytes at out).
fn zv_code_hash(i: u64, out: u64) -> u64 {
    if zx_code_is_placeholder(i) {
        zx_cp(out, zx_lch + 32 * i, 32);
        return 0;
    }
    if sx_clen[i] == 0 {
        if zx_codesoft[i] == 1 && sx_live[i] == 1 {
            zx_cp(out, zx_lch + 32 * i, 32);
        } else {
            zx_cp(out, zx_empty_ch, 32);
        }
        return 0;
    }
    keccak256(sx_code[i], sx_clen[i], out);
    return 0;
}

// Block env: TempoEvmConfig::next_evm_env(parent, attributes) with the zone's
// zero base fee (ZoneEvmConfig::next_evm_env).
fn zv_env(ph: u64) -> u64 {
    let blk = zv_blk;
    zv_number = load64(blk + 8 * SPI_B_NUMBER);
    zv_timestamp = load64(blk + 8 * SPI_B_TIMESTAMP);
    zv_millis = load64(blk + 8 * SPI_B_MILLIS);
    zv_gas_limit = load64(ph + SH_GAS_LIMIT);
    zx_cp(zv_beneficiary, load64(blk + 8 * SPI_B_BENEFICIARY), 20);
    zv_chain_id = zv_cfg_u64(0x01);
    zv_spec = zv_tempo_hardfork_at(zv_timestamp);
    zv_tempo = zv_tempo_of(zv_spec);
    zv_shanghai = zv_fork_ts(0x100 + 15, zv_timestamp);
    zv_cancun = zv_fork_ts(0x100 + 16, zv_timestamp);
    zv_prague = zv_fork_ts(0x100 + 17, zv_timestamp);
    zv_paris = zv_fork_block(0x100 + 14, zv_number);
    let w = zv_tw(1);
    w_set64(w, zv_number);
    env_set(ENV_NUMBER, w);
    w_set64(w, zv_timestamp);
    env_set(ENV_TIMESTAMP, w);
    w_set64(w, zv_gas_limit);
    env_set(ENV_GASLIMIT, w);
    w_zero(w);
    env_set(ENV_BASEFEE, w);
    env_set(ENV_PREVRANDAO, w);
    env_set(ENV_DIFFICULTY, w);
    w_set64(w, zv_chain_id);
    env_set(ENV_CHAINID, w);
    w_from_be(w, zv_beneficiary, 0, 20);
    env_set(ENV_COINBASE, w);
    zv_blob_env(ph);
    tx_set_fork(FORK_OSAKA);
    tx_set_tempo(zv_tempo);
    gas_set_fork(FORK_OSAKA, zv_tempo);
    // Genesis runs as Fork.T0 but is_t0() fails (tempo_is_t0, #104)
    gas_genesis = 0;
    if zv_spec == Hardfork.Genesis {
        gas_genesis = 1;
    }
    ev_fork = FORK_OSAKA;
    tempo_set_millis(zv_millis);
    zpc_set_millis(zv_millis);
    let portal = zv_cfg(0x03);       // SpfConfig::portal(): the L1OverlayDB / zone precompiles' portal
    if portal != 0 {
        zpc_l1_set_portal(portal);
    }
    return 0;
}

// ---- blob base fee (alloy-evm EvmEnvInput::for_next + EvmEnv::for_eth) ----
// params = blob_params_at_timestamp(t) (spf.tl scfg_blob_params: 64-byte
// record target u64, max u64, update_fraction u128, min_blob_fee u128,
// max_blobs_per_tx u64, blob_base_cost u64). None: BLOBBASEFEE is 0.
// Some: excess = parent.next_block_excess_blob_gas(params) (needs the
// parent's excess_blob_gas, blob_gas_used and base fee, else 0) and the
// price is params.calc_blob_fee(excess). u64 arithmetic wraps (release).

fn zv_blob_env(ph: u64) -> u64 {
    let bp = scfg_blob_params(zv_timestamp);
    let price = zv_tw(15);
    w_zero(price);
    tp_blobfee_fixed = 1;
    if bp == 0 {
        w_zero(ev_blobfee);
        env_set(ENV_EXCESS_BLOB_GAS, price);
        return 0;
    }
    let ex = 0;
    let fl = load64(ph + SH_FLAGS);
    if (fl & SH_HAS_EXCESS_BLOB_GAS) != 0 && (fl & SH_HAS_BLOB_GAS_USED) != 0 && (fl & SH_HAS_BASE_FEE) != 0 {
        ex = sa_next_excess(bp, load64(ph + SH_EXCESS_BLOB_GAS), load64(ph + SH_BLOB_GAS_USED), load64(ph + SH_BASE_FEE));
    }
    sa_blob_fee(bp, ex);             // assemble.tl: calc_blob_fee, saturating at u128::MAX
    w_zero(price);
    store64(price, sa_fee_lo);
    store64(price + 8, sa_fee_hi);
    w_copy(ev_blobfee, price);
    w_set64(price, ex);
    env_set(ENV_EXCESS_BLOB_GAS, price);
    return 0;
}

// Executes zone block bi on top of parent header record ph (header.tl).
// Returns 0, or 1 after spf_fail.
fn zevm_execute_block(bi: u64, ph: u64) -> u64 {
    zv_block_reset();
    zv_bi = bi;
    zv_blk = spi_blk(bi);
    let blk = zv_blk;
    zv_snapshot();
    // decode_user_transactions: decode, reject system txs, recover senders
    let ntx = load64(blk + 8 * SPI_B_NTXS);
    let tt = load64(blk + 8 * SPI_B_TXS);
    let k = 0;
    while k < ntx fuel 16777216 {
        let r = ztx_decode(load64(tt + 16 * k), load64(tt + 16 * k + 8));
        if r == 1 {
            return zv_fail(SE_TransactionDecoding);
        }
        if r == 2 {
            return zv_fail(SE_SystemTransactionInUserList);
        }
        if ztx_recover() != 0 {
            return zv_fail(SE_TransactionSignature);
        }
        k = k + 1;
    }
    let number = load64(blk + 8 * SPI_B_NUMBER);
    if number == 0 {
        spf_fail(SE_BlockNumberOverflow, SI_NONE, SPF_NOIDX);
        return 1;
    }
    if zx_bh_insert(number - 1, load64(blk + 8 * SPI_B_PARENT_HASH)) != 0 {
        spf_fail(SE_WitnessDatabase, SI_ConflictingBlockHash, SPF_NOIDX);
        return 1;
    }
    if (load64(ph + SH_FLAGS) & SH_HAS_BASE_FEE) == 0 {
        spf_fail(SE_MissingParentBaseFee, SI_NONE, bi);
        return 1;
    }
    zv_env(ph);
    // apply_pre_execution_changes (withdrawals are Some(empty) or None: allowed)
    if zy_pre_block(number, load64(blk + 8 * SPI_B_PARENT_HASH), zv_prague, zv_cancun) != 0 {
        return zv_fail(SE_BlockPreExecution);
    }
    // the opening system transaction
    let inbox = zy_zone_inbox(zv_tw(2));
    if load64(blk + 8 * SPI_B_KIND) == 0 {
        zy_cd_advance(blk);
        zv_phase = ZV_EXECUTING;
    } else {
        zy_cd_headers(blk);
        zv_phase = ZV_CHECKPOINT;
    }
    if zy_system_tx(inbox) != 0 {
        return zv_fail(SE_AdvanceTempoExecution);
    }
    // user transactions
    k = 0;
    while k < ntx fuel 16777216 {
        let a = load64(tt + 16 * k);
        let n = load64(tt + 16 * k + 8);
        ztx_decode(a, n);
        ztx_recover();
        zevm_add_tx(a, n);
        if zv_phase != ZV_EXECUTING || zh_exec_user() != 0 {
            return zv_fail(SE_TransactionExecution);
        }
        k = k + 1;
    }
    // finalizeWithdrawalBatch
    if load64(blk + 8 * SPI_B_HAS_FINALIZE) == 1 {
        if zv_phase != ZV_EXECUTING {
            return zv_fail(SE_FinalizeWithdrawalBatchExecution);
        }
        zy_cd_finalize(blk);
        if zy_system_tx(zy_zone_outbox(zv_tw(3))) != 0 {
            return zv_fail(SE_FinalizeWithdrawalBatchExecution);
        }
        zv_phase = ZV_FINALIZED;
    }
    // ZoneBlockExecutor::finish
    if zv_phase != ZV_FINALIZED {
        if zv_logs_have_withdrawal_request() {
            return zv_fail(SE_BlockPostExecution);
        }
        if zv_tempo >= Fork.T13 && zv_logs_have_processed_deposit() {
            return zv_fail(SE_BlockPostExecution);
        }
    }
    // EthBlockExecutor::finish
    if zv_prague {
        if zv_deposit_requests() != 0 {
            return zv_fail(SE_BlockPostExecution);
        }
        if zy_post_block() != 0 {
            return zv_fail(SE_BlockPostExecution);
        }
    }
    return 0;
}

// ---- receipt log scans ----

// 32-byte BE topic constant check: t (32 bytes) == the 4 limbs (BE order l3..l0).
fn zv_topic_is(t: u64, l3: u64, l2: u64, l1: u64, l0: u64) -> u64 {
    let w = zv_tw(5);
    w_from_be(w, t, 0, 32);
    return load64(w + 24) == l3 && load64(w + 16) == l2 && load64(w + 8) == l1 && load64(w) == l0;
}

// RLP log list walker over receipt k's logs: returns the number of logs and
// lets zv_log_at(k, j) fill zv_lg_addr (20 bytes ptr), zv_lg_ntop,
// zv_lg_topics (ptr), zv_lg_data, zv_lg_dlen.
var zv_lg_addr: u64;
var zv_lg_ntop: u64;
var zv_lg_topics: u64;
var zv_lg_data: u64;
var zv_lg_dlen: u64;

fn zv_rlp_item(p: u64, lim: u64) -> u64 {
    // returns payload start; zv_ri_len payload length, zv_ri_end end
    let b = load8(p);
    if b < 0x80 {
        zv_ri_len = 1;
        zv_ri_end = p + 1;
        return p;
    }
    if b < 0xb8 {
        zv_ri_len = b - 0x80;
        zv_ri_end = p + 1 + zv_ri_len;
        return p + 1;
    }
    if b < 0xc0 {
        let k = b - 0xb7;
        zv_ri_len = zv_be(p + 1, k);
        zv_ri_end = p + 1 + k + zv_ri_len;
        return p + 1 + k;
    }
    if b < 0xf8 {
        zv_ri_len = b - 0xc0;
        zv_ri_end = p + 1 + zv_ri_len;
        return p + 1;
    }
    let k = b - 0xf7;
    zv_ri_len = zv_be(p + 1, k);
    zv_ri_end = p + 1 + k + zv_ri_len;
    return p + 1 + k;
}

var zv_ri_len: u64;
var zv_ri_end: u64;

fn zv_be(p: u64, k: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < k fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// Calls zv_scan_one on every log of every receipt with mode m; returns 1 when any matched.
fn zv_scan(m: u64) -> u64 {
    let k = 0;
    while k < zv_ntx fuel 65536 {
        let la = zv_rc_la[k];
        let p = zv_rlp_item(la, 0);
        let end = zv_ri_end;
        while p < end fuel 1048576 {
            let lp = zv_rlp_item(p, 0);
            let lend = zv_ri_end;
            let ap = zv_rlp_item(lp, 0);
            zv_lg_addr = ap;
            let tp = zv_rlp_item(zv_ri_end, 0);
            let tend = zv_ri_end;
            zv_lg_topics = tp;
            zv_lg_ntop = (tend - tp) / 33;
            let dp = zv_rlp_item(tend, 0);
            zv_lg_data = dp;
            zv_lg_dlen = zv_ri_len;
            if zv_scan_one(m) {
                return 1;
            }
            p = lend;
        }
        k = k + 1;
    }
    return 0;
}

fn zv_addr_is(a20: u64, w: u64) -> u64 {
    let t = zv_tw(6);
    w_from_be(t, a20, 0, 20);
    return w_eq(t, w);
}

fn zv_topic0(i: u64) -> u64 {
    return zv_lg_topics + 33 * i + 1;   // each topic is 0xa0 || 32 bytes
}

fn zv_scan_one(m: u64) -> u64 {
    if zv_lg_ntop == 0 {
        return 0;
    }
    if m == 1 {
        // IZoneOutbox.WithdrawalRequested from ZONE_OUTBOX_ADDRESS
        return zv_addr_is(zv_lg_addr, zy_zone_outbox(zv_tw(7))) && zv_topic_is(zv_topic0(0), 0x34ca953f3eed1415, 0x7d2f660c7e92a5bd, 0x9c05be0d61a18883, 0x0f3bf1cb7d094f96);
    }
    if m == 2 {
        // TempoAdvanced (T13 form) from ZONE_INBOX_ADDRESS with depositsProcessed != 0
        if zv_addr_is(zv_lg_addr, zy_zone_inbox(zv_tw(7))) == 0 {
            return 0;
        }
        if zv_topic_is(zv_topic0(0), 0xe151f843761162dd, 0xff023b5ebcac5d3d, 0x6e09194fe58cf6da, 0xdb9eea872b54fb78) == 0 {
            return 0;
        }
        if zv_lg_ntop != 3 || zv_lg_dlen != 128 {
            return 0;                // TempoAdvanced::decode_log fails
        }
        let i = 0;
        while i < 32 fuel 32 {
            if load8(zv_lg_data + i) != 0 {
                return 1;
            }
            i = i + 1;
        }
        return 0;
    }
    // m == 3: EIP-6110 DepositEvent from the configured deposit contract
    let dc = zv_cfg(0x05);
    if dc == 0 {
        return 0;
    }
    if zx_eqb(zv_lg_addr, dc, 20) == 0 {
        return 0;
    }
    // keccak("DepositEvent(bytes,bytes,bytes,bytes,bytes)")
    if zv_topic_is(zv_topic0(0), 0x649bbc62d0e31342, 0xafea4e5cd82d4049, 0xe7e1ee912fc0889a, 0xa790803be39038c5) == 0 {
        return 0;
    }
    return zv_dep_log();
}

fn zv_logs_have_withdrawal_request() -> u64 {
    return zv_scan(1);
}

fn zv_logs_have_processed_deposit() -> u64 {
    return zv_scan(2);
}

// EIP-6110 (alloy-evm eth/eip6110.rs parse_deposits_from_receipts): every
// log of the deposit contract whose first topic is DepositEvent's signature
// must decode as DepositEvent (exactly one topic; data = abi.decode of five
// dynamic bytes, alloy-sol-types 1.7 non-validating decoder); the five byte
// strings of every such log, in receipt and log order, concatenated, are the
// type-0 request when non-empty. Returns 0, or 1 on a decode error
// (BlockValidationError::DepositRequestDecode).
var zv_dep_n: u64;          // bytes of the request so far
var zv_dep_buf: u64;        // destination (second pass) or 0 (first pass)

fn zv_deposit_requests() -> u64 {
    zv_dep_buf = 0;
    zv_dep_n = 0;
    if zv_scan(3) {
        return 1;
    }
    if zv_dep_n == 0 {
        return 0;
    }
    let total = zv_dep_n;
    let a = zv_alloc(total + 1);
    store8(a, 0);
    zv_dep_buf = a + 1;
    zv_dep_n = 0;
    zv_scan(3);
    zv_req_a[zv_nreq] = a;
    zv_req_l[zv_nreq] = total + 1;
    zv_nreq = zv_nreq + 1;
    zv_dep_buf = 0;
    return 0;
}

// as_offset: a 32-byte BE word whose first 24 bytes are zero; its low 8 bytes
// in zv_dep_w. Returns 1 when it is a valid usize.
var zv_dep_w: u64;

fn zv_dep_word(p: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    zv_dep_w = zv_be(p + 24, 8);
    return 1;
}

// One DepositEvent log (zv_lg_*): 1 on a decode error, else 0 (its bytes
// counted, or copied in the second pass).
fn zv_dep_log() -> u64 {
    if zv_lg_ntop != 1 {
        return 1;                    // topic list length mismatch
    }
    let d = zv_lg_data;
    let n = zv_lg_dlen;
    let k = 0;
    while k < 5 fuel 5 {
        let h = 32 * k;
        if h + 32 > n {
            return 1;                // Overrun
        }
        if zv_dep_word(d + h) == 0 {
            return 1;
        }
        let off = zv_dep_w;
        if off > n || n - off < 32 {
            return 1;
        }
        if zv_dep_word(d + off) == 0 {
            return 1;
        }
        let len = zv_dep_w;
        if len > n - off - 32 {
            return 1;
        }
        if zv_dep_buf != 0 {
            zx_cp(zv_dep_buf + zv_dep_n, d + off + 32, len);
        }
        zv_dep_n = zv_dep_n + len;
        k = k + 1;
    }
    return 0;
}

// ---- state diff (WitnessDatabase::state_root input) ----

// 0 unchanged / 1 updated / 2 deleted, for account slot i in the last block.
// Visits every cached storage entry for account i: called only from the
// block-level root below (cachescan).
@grant(cachescan) fn zevm_acct_changed(i: u64) -> u64 {
    if zx_dummy_i == i + 1 || zx_t403_i == i + 1 {
        return 0;                    // sanitize_state drops the registry's transition
    }
    let live = sx_live[i];
    let was = zx_bexist[i];
    if live == 0 {
        if was == 1 {
            return 2;
        }
        return 0;
    }
    if was == 0 || zv_wiped[i] == 1 || sx_gone[i] == 1 {
        return 1;
    }
    if sx_nonce[i] != zx_bnonce[i] || w_eq(sx_bal + 32 * i, zx_bbal + 32 * i) == 0 {
        return 1;
    }
    let ch = zv_tw(8);
    zv_code_hash(i, ch);
    if zx_eqb(ch, zx_bch + 32 * i, 32) == 0 {
        return 1;
    }
    let e = 0;
    while e < sto_count() fuel 524288 {
        let a = sx_ent(e);
        if load64(a) == i && w_eq(a + 40, zx_borig + 32 * e) == 0 {
            return 1;
        }
        e = e + 1;
    }
    return 0;
}

// 1 when slot e changed in the last block (or its account was wiped and it is non-zero).
fn zevm_slot_changed(e: u64) -> u64 {
    let a = sx_ent(e);
    let i = load64(a);
    if zx_dummy_i == i + 1 || zx_t403_i == i + 1 {
        return 0;
    }
    if sx_gone[i] == 1 {
        return w_is_zero(a + 40) == 0;
    }
    return w_eq(a + 40, zx_borig + 32 * e) == 0;
}

// WitnessDatabase::state_root(take_bundle()) for the block just executed,
// through zone_db's diff API. out32 gets the root. Returns 0, or 1 after spf_fail.
// Block-level: the zone's state root over the whole cache (cachescan).
@grant(cachescan) fn zst_state_root(out32: u64) -> u64 {
    zdb_diff_begin();
    let a20 = zv_tw(9);
    let bal = zv_tw(10);
    let ch = zv_tw(11);
    let key = zv_tw(12);
    let val = zv_tw(13);
    let i = 0;
    while i < acct_count() fuel 65536 {
        let c = zevm_acct_changed(i);
        if c != 0 {
            w_to_be(a20, 0, acct_addr(i));
            w_to_be(bal, 0, sx_bal + 32 * i);
            zv_code_hash(i, ch);
            let exists = 0;
            if c == 1 {
                exists = 1;
            }
            zdb_diff_account(a20 + 12, exists, sx_nonce[i], bal, ch, sx_gone[i]);
            let e = 0;
            while e < sto_count() fuel 524288 {
                let a = sx_ent(e);
                if load64(a) == i && zevm_slot_changed(e) {
                    w_to_be(key, 0, a + 8);
                    w_to_be(val, 0, a + 40);
                    zdb_diff_storage(a20 + 12, key, val);
                }
                e = e + 1;
            }
        }
        i = i + 1;
    }
    let r = zdb_state_root(out32);
    if r != 0 {
        if r < 256 {
            spf_fail(SE_MptValidation, SI_DuplicateNodeHash - 1 + r, SPF_NOIDX);
        } else {
            spf_fail(SE_WitnessDatabase, SI_Mpt, SPF_NOIDX);
        }
        return 1;
    }
    return 0;
}

// read_zone_storage (lib.rs) through the state cache: out32 = big-endian
// value of slot32 of addr20 now. Returns 0, or 1 after spf_fail (the read's
// database error).
@grant(rawstate) fn zst_storage(addr20: u64, slot32: u64, out32: u64) -> u64 {
    zx_first = 0;
    let aw = zv_tw(14);
    w_from_be(aw, addr20, 0, 20);
    let kw = zv_tw(15);
    w_from_be(kw, slot32, 0, 32);
    let i = sx_slot(aw);
    let e = sx_sfind(0, i, kw, 1) - 1;
    if zx_first == 1 {
        let c = zx_dberr;
        if c < 256 {
            spf_fail(SE_MptValidation, SI_DuplicateNodeHash - 1 + c, SPF_NOIDX);
        } else if c < 512 {
            spf_fail(SE_WitnessDatabase, SI_Mpt, SPF_NOIDX);
        } else {
            spf_fail(SE_WitnessDatabase, SI_MissingCode + c - 513, SPF_NOIDX);
        }
        return 1;
    }
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}
@legacy;
