// tl-exec node_adapter.tl: the execution seam of node/iface.tl
// (na_exec_tx, called by node handler.tl's exec_tx / exec_block_begin / exec_block_end) over tl-exec's tx.tl.
// Node build only: rt, node codec (rlp, codec, tempo, sig, sighash),
// node/iface.tl without its exec_* stubs, the tl-exec lists without
// tempo_iface_stub.tl, then this file.
//
// State: tl-exec runs on its in-memory state (state.tl), filled lazily:
// with tp_miss on, state.tl's first sight of an account or storage slot
// loads it from state_account / state_code / state_sload (tempo.tl
// tp_miss_*). After each tx every live account and every changed storage
// slot goes back through state_set_account / state_set_code / state_sstore;
// accounts deleted in the tx go first through state_destroy (tempo.tl
// tp_write_back). The EIP-7610 collision check asks state_has_storage for
// addresses whose slots were never loaded.

var na_inited: u64;
var na_full_state: u64;    // 1 when the node answers account absence authoritatively (full state or witness):
                           // enables the EIP-2935 skip and the fork-marker deploys
var na_genesis_fork: u64;  // Fork of the chain's genesis timestamp, set by the node; 0 (unknown)
                           // counts as pre-T13, so Zone runtime upgrades apply whenever live
@range(140737488355328) var na_w: u64;            // scratch words na_w + 32k, k < 16
@range(140737488355328) var na_b: u64;            // 64 scratch bytes
@range(140737488355328) var na_logs: u64;         // 8 bytes: the empty log list
var na_pre: u64;          // accounts preloaded this block (count)
var na_txerr: u64;        // tx.tl's TXERR_* of the last na_exec_tx that was not includable (0 otherwise)

fn na_init() -> u64 {
    if na_inited == 1 {
        return 0;
    }
    na_inited = 1;
    exec_init();                     // every tl-exec one-time allocation (init.tl)
    sx_dl_on();                      // state.tl: per-tx dirty lists
    tx_reset();
    na_w = arena_alloc(32 * 16);
    na_b = arena_alloc(64);
    na_logs = arena_alloc(8);
    return 0;
}

fn na_tw(k: u64) -> u64 {
    return na_w + 32 * k;
}

// Word d from the big-endian span of codec slot f (K_UINT / K_FIX).
fn na_span(d: u64, f: u64) -> u64 {
    w_zero(d);
    if pl[f] != 0 {
        w_from_be(d, po[f], 0, pl[f]);
    }
    return d;
}

// Address word d from 20 bytes at a.
@total fn na_addr(d: u64, a: u64) -> u64 {
    w_from_be(d, a, 0, 20);
    return d;
}

// Node hardfork ordinal (Genesis, T0, T1, T1A, ..., T13) to gas.tl Fork:
// the same numbering from T0; Genesis runs T0 rules.
@total fn na_tempo(hf: u64) -> Fork {
    if hf == 0 {
        return Fork.T0;
    }
    return Fork(hf);       // a hardfork ordinal past Genesis is the Fork of the same number
}

fn exec_block_begin(env: u64) -> u64 {
    tx_reset();
    let w = na_tw(0);
    w_set64(w, load64(env + TPE_NUMBER));
    env_set(ENV_NUMBER, w);
    w_set64(w, load64(env + TPE_TIMESTAMP));
    env_set(ENV_TIMESTAMP, w);
    w_set64(w, load64(env + TPE_GAS_LIMIT));
    env_set(ENV_GASLIMIT, w);
    w_set64(w, load64(env + TPE_BASE_FEE));
    env_set(ENV_BASEFEE, w);
    w_set64(w, load64(env + TPE_CHAIN_ID));
    env_set(ENV_CHAINID, w);
    w_from_be(w, env, TPE_COINBASE, 20);
    env_set(ENV_COINBASE, w);
    w_from_be(w, env, 104, 32);      // BE_PREVRANDAO
    env_set(ENV_PREVRANDAO, w);
    tx_set_fork(FORK_OSAKA);
    tx_set_tempo(na_tempo(load64(env + TPE_HARDFORK)));
    gas_genesis = 0;
    if load64(env + TPE_HARDFORK) == 0 {
        gas_genesis = 1;
    }
    tempo_set_millis(load64(env + TPE_MILLIS));
    tp_env_ext = env;
    tempo_cc_reset();
    tp_miss = 0;
    sx_reset();
    tp_miss = 1;                     // every first access loads from state_*
    na_eip2935(env);
    na_bh_note(env);
    na_fork_markers();
    return IF_OK;
}

// ---- tl-exec build seams (tempo_iface_stub.tl's, answered for the node) ----
// BLOCKHASH: the node's ring of the last 256 block hashes (node/iface.tl
// if_bh_*: import.tl puts each imported head, exec_block_begin block n - 1's
// hash from the header), else the EIP-2935 history contract's slot n % 8191
// in the node state (a resumed replay's first 256 blocks). A hash neither
// holds sets if_bh_miss (the block is unavailable, never executed with a
// made-up hash): evm.tl's state-test stand-in is never used by the node.
fn na_bh_note(env: u64) -> u64 {
    let n = load64(env + TPE_NUMBER);
    if n == 0 {
        return 0;
    }
    return if_bh_put(n - 1, env + TPE_PARENT_HASH);
}

fn tempo_blockhash(d: u64, n: u64) -> u64 {
    let h = na_tw(7);
    if if_bh_get(n, h) == 1 {
        w_from_be(d, h, 0, 32);
        return 1;
    }
    if na_full_state == 1 {
        let a = na_tw(5);
        let k = na_tw(6);
        let v = na_tw(7);
        let i = 0;
        while i < 32 fuel 4 {
            store64(a + i, 0);
            store64(k + i, 0);
            store64(v + i, 0);
            i = i + 8;
        }
        store8(a + 2, 0xf9); store8(a + 3, 0x08); store8(a + 4, 0x27); store8(a + 5, 0xf1);
        store8(a + 6, 0xc5); store8(a + 7, 0x3a); store8(a + 8, 0x10); store8(a + 9, 0xcb);
        store8(a + 10, 0x7a); store8(a + 11, 0x02); store8(a + 12, 0x33); store8(a + 13, 0x5b);
        store8(a + 14, 0x17); store8(a + 15, 0x53); store8(a + 16, 0x20); store8(a + 17, 0x00);
        store8(a + 18, 0x29); store8(a + 19, 0x35);
        let slot = n % 8191;
        i = 0;
        while i < 8 fuel 8 {
            store8(k + 31 - i, (slot >> (8 * i)) & 255);
            i = i + 1;
        }
        if state_sload(a, k, v) == IF_OK && hd_iszero(v, 32) == 0 {
            w_from_be(d, v, 0, 32);
            return 1;
        }
    }
    if_bh_miss = 1;
    w_zero(d);
    return 1;
}

@total fn tempo_precompile_set(addr_w: u64) -> u64 {
    return 2;                      // the L1 list (tempo.tl)
}

@total fn tempo_create_allowed(self_i: u64) -> u64 {
    return 1;
}

// EIP-2935 system write before the txs (reth runs it as a system call; on
// Tempo it is the only state change of an empty block): history contract
// 0x0000F90827F1C53a10cb7A02335B175320002935, slot (number - 1) % 8191 :=
// parent hash. The system address is not touched. Written straight to the
// node state, before any tx can load that slot into state.tl.
fn na_eip2935(env: u64) -> u64 {
    let n = load64(env + TPE_NUMBER);
    if n == 0 {
        return 0;
    }
    let a = na_tw(1);
    let k = na_tw(2);
    let i = 0;
    while i < 32 fuel 4 {
        store64(a + i, 0);
        store64(k + i, 0);
        i = i + 8;
    }
    // 20-byte address 00 00 f9 08 27 f1 c5 3a 10 cb 7a 02 33 5b 17 53 20 00 29 35
    store8(a + 2, 0xf9); store8(a + 3, 0x08); store8(a + 4, 0x27); store8(a + 5, 0xf1);
    store8(a + 6, 0xc5); store8(a + 7, 0x3a); store8(a + 8, 0x10); store8(a + 9, 0xcb);
    store8(a + 10, 0x7a); store8(a + 11, 0x02); store8(a + 12, 0x33); store8(a + 13, 0x5b);
    store8(a + 14, 0x17); store8(a + 15, 0x53); store8(a + 16, 0x20); store8(a + 17, 0x00);
    store8(a + 18, 0x29); store8(a + 19, 0x35);
    let slot = (n - 1) % 8191;
    i = 0;
    while i < 8 fuel 8 {
        store8(k + 31 - i, (slot >> (8 * i)) & 255);
        i = i + 1;
    }
    // The system call changes nothing when the history contract has no code
    // (alloy-evm apply_blockhashes_contract_call; presto's early blocks).
    // Only a node with the full state (na_full_state = 1, set by the node
    // before exec_block_begin) can say the contract is absent; a prestate
    // table answers 'empty' for anything it lacks, so there exec writes and
    // the node reports the root as unavailable.
    if na_full_state == 1 {
        let bal = na_tw(3);
        let ch = na_tw(4);
        if state_account(a, bal, ch) == IF_OK {
            if tp_empty_hash_at(ch) == 1 {
                return 0;
            }
        }
    }
    state_sstore(a, k, env + TPE_PARENT_HASH);
    return 0;
}

// Fork-boundary writes (forks.tl tempo_fork_markers: 0xef markers, the T10
// zone factory, Zone runtime upgrades), every block. Chains starting at a
// fork (devnets) need them on block 1. Absence must be authoritative, so
// only with na_full_state. The fork is tz_tempo (tx_set_tempo of this
// block); gas_tempo is only set when the first tx starts.
fn na_fork_markers() -> u64 {
    if na_full_state == 0 {
        return 0;
    }
    tempo_fork_markers(tz_tempo, na_genesis_fork);
    return 0;
}

// Tempo's end-of-block work arrives as system transactions in the body,
// except, from T8, the CurrentCommittee system call after the transactions
// of every block whose number + 1 is a multiple of the epoch length
// (block.rs apply_current_committee_system_call): setCommitteeMembers(epoch,
// players) from the OnchainDkgOutcome in the header's extra data.
fn exec_block_end(env: u64) -> u64 {
    // the block's batched write-back first (tempo.tl tp_bat_end)
    if tp_bat_end() != IF_OK {
        return IF_UNAVAILABLE;
    }
    return na_committee(env);
}

var na_cp: u64;                    // na_leb: read position
var na_ce: u64;                    // na_leb: end
var na_cerr: u64;

// Commonware UInt (LEB128) at na_cp of buf, below 2^bits.
fn na_leb(buf: u64, bits: u64) -> u64 {
    let v = 0;
    let sh = 0;
    let i = 0;
    while i < 10 fuel 10 {
        if na_cp >= na_ce {
            na_cerr = 1;
            return 0;
        }
        let b = load8(buf + na_cp);
        na_cp = na_cp + 1;
        if sh + 7 > bits && (b >> (bits - sh)) != 0 {
            na_cerr = 1;
            return 0;
        }
        v = v | ((b & 127) << sh);
        if (b & 128) == 0 {
            return v;
        }
        sh = sh + 7;
        i = i + 1;
    }
    na_cerr = 1;
    return 0;
}

// Skips an ordered set of 32-byte keys; returns its length.
fn na_keyset(buf: u64) -> u64 {
    let n = na_leb(buf, 32);
    if na_cerr == 0 && na_cp + 32 * n <= na_ce {
        na_cp = na_cp + 32 * n;
        return n;
    }
    na_cerr = 1;
    return 0;
}

fn na_committee(env: u64) -> u64 {
    if tz_tempo < Fork.T8 {
        return IF_OK;
    }
    let el = if_epoch_len;
    if el == 0 {
        el = 21600;
    }
    let n = load64(env + TPE_NUMBER);
    if (n + 1) % el != 0 {
        return IF_OK;
    }
    // OnchainDkgOutcome: UInt epoch, Output (32-byte summary, sharing: mode
    // byte (v0), u32 total, UInt coefficient count, 96 bytes each; then the
    // dealers, players and revealed sets), next players, full-DKG bool.
    let a = if_extra;
    na_cp = 0;
    na_ce = if_extra_len;
    na_cerr = 0;
    let epoch = na_leb(a, 64);
    na_cp = na_cp + 32 + 5;
    let c = na_leb(a, 32);
    na_cp = na_cp + 96 * c;
    if na_cerr != 0 || na_cp > na_ce {
        return IF_UNAVAILABLE;
    }
    na_keyset(a);
    let np = na_keyset(a);
    if na_cerr != 0 {
        return IF_UNAVAILABLE;
    }
    np_init();
    np_committee_set(epoch, a + na_cp - 32 * np, np);
    return na_write_back();
}

// Loads addr (word) from the node state into state.tl unless already there.
@total fn na_load(aw: u64) -> u64 {
    sx_slot(aw);                     // tp_miss_acct loads it on first sight
    return IF_OK;
}

fn sto_set_balance(i: u64, w: u64) -> u64 {
    w_copy(acct_balance(i), w);
    return 0;
}

// Field positions per type: nonce, gas price / max fee, max priority, gas
// limit, to, value, data, access list (or 99 when absent), auth list.
fn na_exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    let ty = TxType(po[tx]);
    let s = pv[tx];
    if ty == TxType.Tempo {
        return IF_UNAVAILABLE;       // 0x76 batches: tp_aa_intrinsic exists, the call loop does not
    }
    let fn_ = 0;
    let fgp = 1;
    let fmp = 99;
    let fgl = 2;
    let fto = 3;
    let fv = 4;
    let fd = 5;
    let fal = 99;
    let fau = 99;
    if ty == TxType.Eip2930 {
        fn_ = 1; fgp = 2; fgl = 3; fto = 4; fv = 5; fd = 6; fal = 7;
    } else if ty == TxType.Eip1559 || ty == TxType.Eip7702 {
        fn_ = 1; fmp = 2; fgp = 3; fgl = 4; fto = 5; fv = 6; fd = 7; fal = 8;
        if ty == TxType.Eip7702 {
            fau = 9;
        }
    }
    tx_reset();
    // cleared before the tx's lists are added, so a list past tx.tl's
    // capacity (tx_add_access / tx_add_auth set it) reaches the caller
    evm_unsupported = 0;
    let w = na_tw(0);
    let sw = na_addr(na_tw(1), sender);
    na_load(sw);
    tx_set(TX_SENDER, sw);
    w_set64(w, pv[fld(s, fn_)]);
    tx_set(TX_NONCE, w);
    w_set64(w, pv[fld(s, fgl)]);
    tx_set(TX_GASLIMIT, w);
    na_span(w, fld(s, fgp));
    if ty >= TxType.Eip1559 {
        tx_set(TX_MAX_FEE, w);
        na_span(w, fld(s, fmp));
        tx_set(TX_MAX_PRIORITY, w);
    } else {
        tx_set(TX_GASPRICE, w);
    }
    let tf = fld(s, fto);
    if ty != TxType.Eip7702 && pp[tf] == 0 {
        w_set64(w, 1);
        tx_set(TX_IS_CREATE, w);
    } else {
        let tw = na_addr(na_tw(2), po[tf]);
        na_load(tw);
        tx_set(TX_TO, tw);
    }
    tx_set(TX_VALUE, na_span(w, fld(s, fv)));
    let df = fld(s, fd);
    tx_set_data(po[df], 0, pl[df]);
    // the chain id: typed field 0; legacy v = 35 + 2 * chain + parity (EIP-155), else none
    let hc = 1;
    if ty == TxType.Legacy {
        let v = pv[fld(s, 6)];
        w_zero(w);
        hc = 0;
        if v >= 35 {
            hc = 1;
            w_set64(w, (v - 35) / 2);
        }
    } else {
        w_set64(w, pv[fld(s, 0)]);
    }
    tx_set(TX_CHAIN, w);
    w_set64(w, hc);
    tx_set(TX_HAS_CHAIN, w);
    w_set64(w, ty);
    tx_set(TX_TYPE, w);
    if fal != 99 {
        let al = fld(s, fal);
        let k = 0;
        while k < pl[al] fuel 65536 {
            let it = fld(al, k);
            let aw = na_addr(na_tw(3), po[fld(it, 0)]);
            na_load(aw);
            let j = tx_add_access(aw);
            let ks = fld(it, 1);
            let q = 0;
            while q < pl[ks] fuel 65536 {
                tx_add_access_key(j, na_span(na_tw(4), fld(ks, q)));
                q = q + 1;
            }
            k = k + 1;
        }
    }
    if fau != 99 {
        let au = fld(s, fau);
        let k = 0;
        while k < pl[au] fuel 16384 {
            let it = fld(au, k);
            let nw = na_tw(5);
            w_set64(nw, pv[fld(it, 2)]);
            tx_add_auth(na_span(na_tw(6), fld(it, 0)), na_addr(na_tw(7), po[fld(it, 1)]), nw, na_span(na_tw(8), fld(it, 3)), na_span(na_tw(9), fld(it, 4)), na_span(na_tw(13), fld(it, 5)));
            k = k + 1;
        }
    }
    na_load(ev_env + 32 * ENV_COINBASE);
    let r = tx_run();
    if evm_unsupported != 0 {
        return IF_UNAVAILABLE;
    }
    na_txerr = r;
    if r != 0 {
        return IF_INVALID;
    }
    if_success = tz_status == EV_OK;
    if_gas_used = tz_gas_used;
    // Receipt-form RLP log list (logs.tl; tx_run already ran lg_sync).
    if_logs_len = lg_rlp();
    if_logs = lg_out;
    return na_write_back();
}

// Writes the tx's effects back to the node state: tempo.tl tp_write_back
// (deletions via state_destroy first, then live accounts and changed slots).
fn na_write_back() -> u64 {
    return tp_write_back();
}
@legacy;
