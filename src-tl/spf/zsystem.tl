// SPF zone EVM: system work of a zone block (zones crates/spf/src/execution/
// evm.rs execute_advance_tempo / execute_advance_tempo_headers /
// execute_finalize_withdrawal_batch, alloy-evm 0.39 system_calls for
// EIP-2935 / EIP-4788 / EIP-7002 / EIP-7251, zones crates/evm executor.rs).
//
// A system transaction is TempoTxEnvelope::Legacy(TxLegacy{chain_id, nonce 0,
// gas_price 0, gas_limit 0, to, value 0, input}, TEMPO_SYSTEM_TX_SIGNATURE)
// from Address::ZERO. TempoEvm::transact_raw runs it as revm's
// system_call_with_caller (TempoEvmHandler::run_system_call: no validation,
// no pre-execution warming, no fees or nonce, gas limit SYSTEM_CALL_GAS_LIMIT
// = 30M), requires Success (anything else is
// TempoInvalidTransaction::SystemTransactionFailed, an EVMError) and reports
// zero gas. alloy-evm's block system calls (Evm::transact_system_call from
// SYSTEM_ADDRESS) are the same run without the Success requirement.
// Prefix zy_.

const ZY_SYS_GAS = 250000000;         // tempo-revm exec.rs SYSTEM_CALL_GAS_LIMIT (system_call_one_with_caller)
const ZY_CD_CAP = 33554432;           // calldata buffer

var zy_inited: u64;
var zy_t: u64;                        // scratch words zy_t + 32k, k < 16
var zy_cd: u64;                       // calldata buffer
var zy_cd_len: u64;
var zy_status: u64;                   // frame status of the last zy_call

fn zy_init() -> u64 {
    if zy_inited == 1 {
        return 0;
    }
    zy_inited = 1;
    zy_t = arena_alloc(32 * 16);
    zy_cd = arena_alloc(ZY_CD_CAP);
    return 0;
}

fn zy_tw(k: u64) -> u64 {
    return zy_t + 32 * k;
}

// ---- addresses (word: limb2 = bytes 0..3, limb1 = bytes 4..11, limb0 = bytes 12..19) ----

fn zy_zone_inbox(d: u64) -> u64 {
    return zx_addr(d, 0x1c000000, 0, 1);
}

fn zy_zone_outbox(d: u64) -> u64 {
    return zx_addr(d, 0x1c000000, 0, 2);
}

// SYSTEM_ADDRESS 0xfffffffffffffffffffffffffffffffffffffffe (EIP-4788 / 2935 / 7002 / 7251)
fn zy_system_address(d: u64) -> u64 {
    return zx_addr(d, 0xffffffff, 0xffffffffffffffff, 0xfffffffffffffffe);
}

// HISTORY_STORAGE_ADDRESS 0x0000F90827F1C53a10cb7A02335B175320002935
fn zy_history(d: u64) -> u64 {
    return zx_addr(d, 0x0000F908, 0x27F1C53a10cb7A02, 0x335B175320002935);
}

// BEACON_ROOTS_ADDRESS 0x000F3df6D732807Ef1319fB7B8bB8522d0Beac02
fn zy_beacon_roots(d: u64) -> u64 {
    return zx_addr(d, 0x000F3df6, 0xD732807Ef1319fB7, 0xB8bB8522d0Beac02);
}

// WITHDRAWAL_REQUEST_PREDEPLOY_ADDRESS 0x00000961Ef480Eb55e80D19ad83579A64c007002
fn zy_eip7002(d: u64) -> u64 {
    return zx_addr(d, 0x00000961, 0xEf480Eb55e80D19a, 0xd83579A64c007002);
}

// CONSOLIDATION_REQUEST_PREDEPLOY_ADDRESS 0x0000BBdDc7CE488642fb579F8B00f3a590007251
fn zy_eip7251(d: u64) -> u64 {
    return zx_addr(d, 0x0000BBdD, 0xc7CE488642fb579F, 0x8B00f3a590007251);
}

// ---- ABI calldata ----

fn zy_put_word64(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        store8(p + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(p + 31 - i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return p + 32;
}

fn zy_put_sel(p: u64, sel: u64) -> u64 {
    store8(p, (sel >> 24) & 255);
    store8(p + 1, (sel >> 16) & 255);
    store8(p + 2, (sel >> 8) & 255);
    store8(p + 3, sel & 255);
    return p + 4;
}

fn zy_pad32(n: u64) -> u64 {
    return (n + 31) / 32 * 32;
}

// ABI tail of one bytes value at p: length word, data, zero padding.
fn zy_put_bytes(p: u64, a: u64, n: u64) -> u64 {
    if p + 32 + zy_pad32(n) > zy_cd + ZY_CD_CAP {
        rt_fatal(97);
    }
    let q = zy_put_word64(p, n);
    zx_cp(q, a, n);
    let i = n;
    while i < zy_pad32(n) fuel 32 {
        store8(q + i, 0);
        i = i + 1;
    }
    return q + zy_pad32(n);
}

// ABI tail of bytes[] from a pair table (k-th item: addr at tbl + 16k, len at +8).
fn zy_put_bytes_array(p: u64, tbl: u64, cnt: u64) -> u64 {
    let q = zy_put_word64(p, cnt);
    let heads = q;
    let off = 32 * cnt;
    if q + off > zy_cd + ZY_CD_CAP {
        rt_fatal(97);
    }
    let k = 0;
    while k < cnt fuel 16777216 {
        zy_put_word64(heads + 32 * k, off);
        off = off + 32 + zy_pad32(load64(tbl + 16 * k + 8));
        k = k + 1;
    }
    q = heads + 32 * cnt;
    k = 0;
    while k < cnt fuel 16777216 {
        q = zy_put_bytes(q, load64(tbl + 16 * k), load64(tbl + 16 * k + 8));
        k = k + 1;
    }
    return q;
}

// Tail of an abi.encode(T[]) list as SPFW carries it: everything after its
// leading offset word (0x20); the array encoding is position-independent.
fn zy_put_list(p: u64, a: u64, n: u64) -> u64 {
    if n < 32 {
        return p;                    // never for well-formed input (zx_abi_check_lists)
    }
    if p + n - 32 > zy_cd + ZY_CD_CAP {
        rt_fatal(97);
    }
    zx_cp(p, a + 32, n - 32);
    return p + n - 32;
}

fn zy_list_tail_len(n: u64) -> u64 {
    if n < 32 {
        return 0;
    }
    return n - 32;
}

// IZoneInbox.advanceTempo(bytes header, QueuedDeposit[] deposits,
// DecryptionData[] decryptions, EnabledToken[] enabledTokens): 0x86516ec0.
fn zy_cd_advance(blk: u64) -> u64 {
    let htbl = load64(blk + 8 * SPI_B_HEADERS);
    let ha = load64(htbl);
    let hn = load64(htbl + 8);
    let da = load64(blk + 8 * SPI_B_DEPOSITS);
    let dn = load64(blk + 8 * (SPI_B_DEPOSITS + 1));
    let ca = load64(blk + 8 * SPI_B_DECRYPTIONS);
    let cn = load64(blk + 8 * (SPI_B_DECRYPTIONS + 1));
    let ea = load64(blk + 8 * SPI_B_ENABLED_TOKENS);
    let en = load64(blk + 8 * (SPI_B_ENABLED_TOKENS + 1));
    let p = zy_put_sel(zy_cd, 0x86516ec0);
    let o0 = 128;
    let o1 = o0 + 32 + zy_pad32(hn);
    let o2 = o1 + zy_list_tail_len(dn);
    let o3 = o2 + zy_list_tail_len(cn);
    p = zy_put_word64(p, o0);
    p = zy_put_word64(p, o1);
    p = zy_put_word64(p, o2);
    p = zy_put_word64(p, o3);
    p = zy_put_bytes(p, ha, hn);
    p = zy_put_list(p, da, dn);
    p = zy_put_list(p, ca, cn);
    p = zy_put_list(p, ea, en);
    zy_cd_len = p - zy_cd;
    return zy_cd_len;
}

// IZoneInbox.advanceTempoHeaders(bytes[] headers): 0xae58328d.
fn zy_cd_headers(blk: u64) -> u64 {
    let p = zy_put_sel(zy_cd, 0xae58328d);
    p = zy_put_word64(p, 32);
    p = zy_put_bytes_array(p, load64(blk + 8 * SPI_B_HEADERS), load64(blk + 8 * SPI_B_NHEADERS));
    zy_cd_len = p - zy_cd;
    return zy_cd_len;
}

// IZoneOutbox.finalizeWithdrawalBatch(uint256 count, uint64 blockNumber,
// bytes[] encryptedSenders): 0xce7025e9.
fn zy_cd_finalize(blk: u64) -> u64 {
    let p = zy_put_sel(zy_cd, 0xce7025e9);
    zx_cp(p, load64(blk + 8 * SPI_B_FINALIZE_COUNT), 32);
    p = p + 32;
    p = zy_put_word64(p, load64(blk + 8 * SPI_B_NUMBER));
    p = zy_put_word64(p, 96);
    p = zy_put_bytes_array(p, load64(blk + 8 * SPI_B_SENDERS), load64(blk + 8 * SPI_B_NSENDERS));
    zy_cd_len = p - zy_cd;
    return zy_cd_len;
}

// ---- system frames ----

// One top-level call from caller_w to to_w with data[0..n) and gas, inside
// the current transaction (sx_tx_begin done): revm create_init_frame +
// make_call_frame for a zero-value call (the target is loaded, warmed and
// touched; a precompile runs through zpc; empty code stops). Returns the
// frame status; ev_r_gas is the gas left. The caller account is never loaded
// by revm here, so it is created softly.
fn zy_call(caller_w: u64, to_w: u64, data: u64, n: u64, gas: u64) -> u64 {
    zx_soft = 1;
    let c = sx_slot(caller_w);
    zx_soft = 0;
    let t = sx_slot(to_w);
    sx_warm_acct(t);
    if zx_need_code(t) {
        ev_r_gas = 0;
        zy_status = EV_ERR;
        return EV_ERR;
    }
    ev_origin = c;
    ev_ftop = 0;
    let codei = t;
    let dl = ev_delegate(t);
    if dl != 0 {
        codei = dl - 1;
        sx_warm_acct(codei);
    }
    let snap = jr_n;
    let pre = ev_is_precompile(t);
    let st = EV_OK;
    let zero = zy_tw(0);
    w_zero(zero);
    ev_r_gas = gas;
    ev_r_out = 0;
    ev_r_len = 0;
    zy_status = EV_OK;
    if sx_live[t] == 0 && pre == 0 {
        return EV_OK;
    }
    sx_make_live(t);
    sx_touch_j(t);
    if pre {
        tp_caller = c + 1;
        st = ev_precompile(t, data, n, gas);
        tp_caller = 0;
    } else if sx_clen[codei] != 0 {
        st = ev_exec_frame(EV_REC, sx_code[codei], sx_clen[codei], t, c, zero, data, n, 0, gas, 0);
    }
    if st != EV_OK {
        jr_revert(snap);
    }
    zy_status = st;
    return st;
}

// A whole system call as its own transaction (state committed at the end
// whatever the frame did): returns the frame status. Database and other
// EVM-level errors land in zx_first (zevm_iface.tl).
fn zy_run(caller_w: u64, to_w: u64, data: u64, n: u64) -> u64 {
    lg_reset();
    sx_tx_begin();
    zpc_l1_reset();
    zx_overlay_new_tx();
    zx_t403_begin();
    w_zero(ev_price);
    let st = zy_call(caller_w, to_w, data, n, ZY_SYS_GAS);
    if zx_t403_changed() {
        zx_tx_fail();                // sanitize_state: L1Write
    }
    lg_sync();
    sx_tx_end();
    zpc_l1_reset();
    return st;
}

// EIP-2935 (Prague, block number > 0) and EIP-4788 (Cancun; the zone's
// parent beacon block root is Some(0)): EthBlockExecutor::
// apply_pre_execution_changes. Returns 0, or 1 when an EVMError aborts the
// block (BlockPreExecution unless a database error).
fn zy_pre_block(number: u64, parent_hash32: u64, prague: u64, cancun: u64) -> u64 {
    let sys = zy_system_address(zy_tw(1));
    if prague && number != 0 {
        zy_run(sys, zy_history(zy_tw(2)), parent_hash32, 32);
        if zx_first != 0 {
            return 1;
        }
    }
    if cancun && number != 0 {
        let root = zy_tw(3);
        let i = 0;
        while i < 32 fuel 32 {
            store8(root + i, 0);
            i = i + 1;
        }
        zy_run(sys, zy_beacon_roots(zy_tw(2)), root, 32);
        if zx_first != 0 {
            return 1;
        }
    }
    return 0;
}

// EIP-7002 then EIP-7251 (Prague): system calls that must succeed; their
// non-empty outputs become requests 0x01 / 0x02 (zevm.tl keeps them).
// Returns 0, or 1 (BlockPostExecution unless a database error).
fn zy_post_block() -> u64 {
    let sys = zy_system_address(zy_tw(1));
    let st = zy_run(sys, zy_eip7002(zy_tw(2)), zy_cd, 0);
    if zx_first != 0 || st != EV_OK {
        return 1;
    }
    zevm_add_request(1, ev_r_out, ev_r_len);
    st = zy_run(sys, zy_eip7251(zy_tw(2)), zy_cd, 0);
    if zx_first != 0 || st != EV_OK {
        return 1;
    }
    zevm_add_request(2, ev_r_out, ev_r_len);
    return 0;
}

// A system transaction to to_w with calldata zy_cd[0..zy_cd_len): runs it,
// records its envelope and receipt (zero gas). Returns 0, or 1 when it failed
// (any EVMError, including a non-Success result).
fn zy_system_tx(to_w: u64) -> u64 {
    let enc = zevm_encode_system_tx(to_w, zy_cd, zy_cd_len);
    let h = zy_tw(4);
    keccak256(zevm_tx(enc), zevm_tx_len(enc), h);
    let zero = zy_tw(5);
    w_zero(zero);
    zpc_set_tx(h, zero);
    let st = zy_run(zero, to_w, zy_cd, zy_cd_len);
    zpc_clear_tx();
    if zx_first != 0 || st != EV_OK {
        return 1;
    }
    zevm_add_receipt(0, 1, 0);
    return 0;
}
@legacy;
