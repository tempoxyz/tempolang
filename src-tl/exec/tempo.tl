// tl-exec tempo.tl: Tempo semantics on top of the Ethereum EVM (evm.tl,
// tx.tl), gated on the Tempo hardfork (gas.tl's TEMPO_x; TEMPO_NONE is plain
// Ethereum, which the state tests run). Reference: tempoxyz/tempo at 123d4f7
// (evm2 66687c18). evm.tl calls into this file from a few one-line hooks:
//   ev_env_op   0x4f MILLIS_TIMESTAMP          -> tp_op_millis()
//   ev_step     0xef configurable account       -> tp_op_ef()
//   ev_sstore   TIP-1060 storage credits (T7+)  -> tp_sstore_credits(owner, cur, new)
//   ev_is_precompile / ev_precompile            -> tp_is_precompile(a) / tp_precompile(...)
// tx.tl calls tp_settle_credits() after execution (T7+).
//
// Seams to other lanes (signatures match node/iface.tl; the exec build gets
// stubs from tempo_iface_stub.tl, the node build from iface.tl):
//   tempo_precompile_call(addr20, caller20, value32, inp, in_len, gas, env)
//   tempo_account_call(account20, inp, in_len, gas, env)     (0xef shim, T14+)
// both answering IF_OK / IF_UNAVAILABLE / IF_NOT_PRECOMPILE with if_pc_*.

// Block-env record (same offsets as node/iface.tl's BE_*).
const TPE_NUMBER = 0;
const TPE_TIMESTAMP = 8;
const TPE_MILLIS = 16;
const TPE_GAS_LIMIT = 24;
const TPE_BASE_FEE = 32;
const TPE_CHAIN_ID = 56;
const TPE_HARDFORK = 64;
const TPE_COINBASE = 72;
const TPE_PARENT_HASH = 136;   // 32 bytes (BE_PARENT_HASH)
const TPE_SIZE = 200;

const TP_CREDIT_VALUE = 245000;   // STORAGE_CREDIT_VALUE = SSTORE_CREATE_COST - SSTORE_SET_COST
const TP_MAX = 18446744073709551615;

var tp_inited: u64;
var tp_millis: u64;       // header timestamp_millis_part (0..999)
@range(140737488355328) var tp_t: u64;            // scratch words tp_t + 32k, k < 16
@range(140737488355328) var tp_env: u64;          // TPE record handed to the precompile seams
var tp_env_ext: u64;      // nonzero: a caller-owned env record (node adapter)
@range(140737488355328) var tp_cred: u64;         // STORAGE_CREDITS_ADDRESS 0x1060..00 as a word
var tp_reg: [u8; 65536];  // configurable-account registration per account slot (SX_MAXA)
@range(140737488355328) var tp_cc: u64;           // 32 * SX_MAXA: the slot's TIP-1108 config commitment as loaded (node build)
var tp_ccd: [u8; 65536];  // the slot's commitment was written (tp_cc_set) since it was loaded or written back
var tp_cc_bad: u64;       // the node could not give a loaded account's commitment (state_config_commitment's
                          // status, sticky until tempo_cc_reset): the embedder makes the block unavailable
var tp_caller: u64;       // 1 + account slot of the caller for a top-level precompile call, else 0
var tp_unsup: u64;        // count of seam calls answered IF_UNAVAILABLE
var tp_miss: u64;         // 1: state.tl misses load from state_* (node adapter)
@range(140737488355328) var tp_mb: u64;           // 128 scratch bytes for the miss hooks
// Lazy-load retries (SPF zone EVM; other ifaces never set tp_load_failed):
// an iface sets tp_load_failed when a load it was asked to make softly (a
// warm-only address) failed; the entry then stays absent and every later
// access outside tp_warming retries the load, as revm reads the database
// at its first real access. tp_live_empty: the iface found the account in
// the state (an EIP-161-empty account that exists is live, so a touch
// deletes it). tp_cur: the slot / entry the iface is asked to load.
@range(1) var tp_load_failed: u64;
var tp_live_empty: u64;
var tp_warming: u64;
var tp_blobfee_fixed: u64;   // 1: ev_blobfee is set per block by the embedder (tx.tl keeps it)
var tp_cur: u64;
var tp_apend: [u8; 65536];   // SX_MAXA
var tp_cmiss: [u8; 65536];   // the account's code was missing (the iface set tp_load_failed in state_code)
@range(140737488355328) var tp_cmiss_h: u64;         // 32 * SX_MAXA: its code hash
// The code hash the node gave with slot i's account (tp_miss_acct), while
// the slot still holds the code loaded with it (same buffer and length;
// exec never changes a code buffer in place, it points the slot at a new
// one): tp_write_back reuses it instead of hashing the code again.
var tp_chv: [u8; 65536];     // valid
var tp_chp: [u64; 65536];    // the code buffer it describes
var tp_chl: [u64; 65536];    // its length
@range(140737488355328) var tp_chh: u64;             // 32 * SX_MAXA: the hash
var tp_code_retry: u64;      // 1 while tp_code_load asks the iface to report the missing code
// What tp_write_back last wrote for slot i (valid while tp_wbv[i] is 1:
// cleared when the slot is made or reused, tp_miss_acct, and when the
// account goes): an account a later tx of the block did not change is not
// written again. state.tl's cache lives for the block, so before this every
// tx wrote back every account the block had touched so far, which made a
// block's node journal grow with the square of its transactions.
var tp_wbv: [u8; 65536];
var tp_wbn: [u64; 65536];    // nonce
var tp_wbc: [u64; 65536];    // code buffer
var tp_wbl: [u64; 65536];    // code length
@range(140737488355328) var tp_wbb: u64;             // 32 * SX_MAXA: balance (word)
var tp_n_wb_skip: u64;       // accounts not written again (stats)
var tp_spend: [u8; 524288];  // SX_MAXS

fn tp_init() -> u64 {
    if tp_inited == 1 {
        return 0;
    }
    tp_inited = 1;
    tp_t = arena_alloc(32 * 16);
    tp_env = arena_alloc(TPE_SIZE);
    tp_mb = arena_alloc(128);
    tp_cred = arena_alloc(32);
    w_zero(tp_cred);
    store64(tp_cred + 16, 0x10600000);
    ev_io(0x4f, 0x4f, 0, 1);
    ev_io(0xef, 0xef, 0, 0);
    return 0;
}

@total @pre(k < 16) fn tp_tw(k: u64) -> u64 {
    return tp_t + 32 * k;
}

@total fn tempo_set_millis(m: u64) -> u64 {
    tp_millis = m;
    return 0;
}

// Marks the account at addr_w as a registered configurable account (its
// account extension carries a non-zero config commitment), or clears it.
fn tempo_set_registered(addr_w: u64, on: u64) -> u64 {
    tp_reg[sx_slot(addr_w)] = on;
    return 0;
}

// 1 when the account at addr_w (loaded into state.tl if new) is a
// registered configurable account: from T14 on, its root key is retired
// (TIP-1113). The node fills tp_reg from the account's config commitment
// when exec first loads it (tp_miss_acct); precompiles ask here.
fn tempo_registered(addr_w: u64) -> u64 {
    return tp_reg[sx_slot(addr_w)];
}

// Starts a block: forgets an earlier block's unavailable commitment.
@total fn tempo_cc_reset() -> u64 {
    tp_cc_bad = 0;
    return 0;
}

// The TIP-1108 config commitment of account slot i (32 bytes, zero when
// it has none): as loaded by tp_cc_load, or as tp_cc_set last wrote it.
fn tp_cc_ptr(i: u64) -> u64 {
    tp_cc_alloc();
    return tp_cc + 32 * i;
}

// The lazily allocated per-slot tables (32 * SX_MAXA bytes each, kept
// below 2^47 by arena_alloc): each allocates on first use.
@trusted("arena allocation on first use") fn tp_cc_alloc() -> u64 {
    if tp_cc == 0 {
        tp_cc = arena_alloc(32 * 65536);
    }
    return 0;
}
@trusted("arena allocation on first use") fn tp_chh_alloc() -> u64 {
    if tp_chh == 0 {
        tp_chh = arena_alloc(32 * 65536);
    }
    return 0;
}
@trusted("arena allocation on first use") fn tp_cmiss_alloc() -> u64 {
    if tp_cmiss_h == 0 {
        tp_cmiss_h = arena_alloc(32 * 65536);
    }
    return 0;
}

// The node's state interface (node/iface.tl), as the embedder links it:
// tempo_iface_stub.tl in exec builds, the node's state in node builds.
// It is outside this build's checked code; these are its only callers
// in the lazy-load hooks.
@trusted("node state interface: the embedder's state_account") fn tp_if_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    return state_account(addr20, bal32, codehash32);
}
@trusted("node state interface: the embedder's state_sload") fn tp_if_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    return state_sload(addr20, slot32, out32);
}
@trusted("node state interface: the embedder's state_code") fn tp_if_code(codehash32: u64) -> u64 {
    return state_code(codehash32);
}
@trusted("node state interface: the embedder's state_config_commitment") fn tp_if_cc(addr20: u64, out32: u64) -> u64 {
    return state_config_commitment(addr20, out32);
}
@trusted("node state interface: the embedder's state_exists") fn tp_if_exists(addr20: u64) -> u64 {
    return state_exists(addr20);
}
@trusted("node state interface: the embedder's state_has_storage") fn tp_if_has_storage(addr20: u64) -> u64 {
    return state_has_storage(addr20);
}

// 1 when the n bytes at a and b are equal.
fn tp_beq(a: u64, b: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 4096 {
        if load8(a + k) != load8(b + k) {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// A slot state.tl first sees without the node's lazy loads: no commitment.
@total fn tp_cc_fresh(i: u64) -> u64 {
    if i >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    tp_ccd[i] = 0;
    if tp_cc != 0 {
        w_store4(tp_cc + 32 * i, 0, 0, 0, 0);
    }
    return 0;
}

// Journaled commitment write (storage/evm.rs set_config_commitment's
// set_extension): slot i's commitment := h32 (32 bytes), its registration
// follows; a revert restores both (state.tl J_CC). tp_write_back gives it
// to the node (state_set_config_commitment).
fn tp_cc_set(i: u64, h32: u64) -> u64 {
    let c = tp_cc_ptr(i);
    let jw = jr_push(J_CC, i, tp_reg[i]);
    ev_move(jw, c, 32);
    ev_move(c, h32, 32);
    let on = 0;
    let k = 0;
    while k < 32 fuel 32 {
        if load8(c + k) != 0 {
            on = 1;
        }
        k = k + 1;
    }
    tp_reg[i] = on;
    tp_ccd[i] = 1;
    return 0;
}

@total fn tp_cc_undo(i: u64, reg: u64, w: u64) -> u64 {
    if i >= SX_MAXA || reg > 1 {
        rt_fatal(99); return 0;
    }
    tp_cc_alloc();
    w_copy(tp_cc + 32 * i, w);
    tp_reg[i] = reg;
    return 0;
}

// Slot i's registration from the node's config commitment (addr20, the
// account's 20 bytes): before T14 no account has one, so the node is not
// asked. The commitment is the account extension of Tempo's state
// (node/iface.tl state_config_commitment); a status other than IF_OK
// leaves the account unregistered and sets tp_cc_bad.
@total fn tp_cc_load(i: u64, addr20: u64) -> u64 {
    if i >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    tp_reg[i] = 0;
    tp_ccd[i] = 0;
    if tz_tempo < TEMPO_T14 {
        return 0;
    }
    tp_cc_alloc();
    let c = tp_cc + 32 * i;
    let st = tp_if_cc(addr20, c);
    if st != IF_OK {
        if tp_cc_bad == 0 {
            tp_cc_bad = st;
        }
        w_store4(c, 0, 0, 0, 0);
        return 0;
    }
    if w_is_zero(c) == 0 {
        tp_reg[i] = 1;
    }
    return 0;
}

// ---- 0x4f MILLIS_TIMESTAMP (T0..T1B; gas.tl gates op_valid) -------------
// crates/evm/src/instructions.rs:24 millis_timestamp: gas 2 (op_gas), push
// timestamp * 1000 + timestamp_millis_part, saturating
// (crates/primitives/src/block.rs:35).
fn tp_op_millis() -> u64 {
    let d = tp_tw(0);
    let m = tp_tw(1);
    let ovf = tz_mul64(d, ev_env + 32 * ENV_TIMESTAMP, 1000);
    w_set64(m, tp_millis);
    if ovf == 0 {
        ovf = tz_addc(d, d, m);
    }
    if ovf != 0 {
        store64(d, TP_MAX);
        store64(d + 8, TP_MAX);
        store64(d + 16, TP_MAX);
        store64(d + 24, TP_MAX);
    }
    return ev_pushw(d) + EV_CONT;
}

// ---- TIP-1060 storage credits (T7+) --------------------------------------
// crates/precompiles/src/storage_credits/accounting.rs:110
// sstore_storage_credits, run by the SSTORE override
// (crates/evm/src/instructions.rs:84) after the slot write is journaled.
// owner is the storage account slot, cur/val the slot's present and new
// values (read before the write). Returns 1, or 0 when out of gas (the
// frame halts; the journal undoes the credit writes).
fn tp_sstore_credits(owner: u64, cur: u64, val: u64) -> u64 {
    let pz = w_is_zero(cur);
    let nz = w_is_zero(val);
    if pz == nz {
        return 1;
    }
    if w_eq(acct_addr(owner), tp_cred) {
        return 1;
    }
    if ev_use(gp(GP_WARM)) == 0 {
        return 0;
    }
    let ci = sx_slot(tp_cred);
    let key = tp_tw(2);
    w_copy(key, acct_addr(owner));   // StorageCredits::slot(owner) = left-padded address
    let e = sx_sfind(0, ci, key, 1) - 1;
    if sx_warm_slot(e) {
        if ev_use(gp(GP_COLD_SLOAD) - gp(GP_WARM)) == 0 {
            return 0;
        }
    }
    let cw = sx_ent(e) + 40;
    if w_fits64(cw) == 0 {
        evm_unsupported = 30;        // invalid storage credits state: fatal in the reference
        return 0;
    }
    let credit = w_low64(cw);
    let changed = 0;
    if pz == 0 {
        // x -> 0 mints a credit (opcode path: minting on, no non-creditable key).
        if credit != TP_MAX {
            credit = credit + 1;
        }
        changed = 1;
    } else {
        let te = sx_sfind(1, ci, key, 1) - 1;
        let tw = sx_tent(te) + 40;
        let mode = load64(tw) & 255;
        let budget = load64(tw + 8);
        let pend = load64(tw + 24);
        if mode > 2 {
            evm_unsupported = 31;
            return 0;
        }
        if mode == 2 && credit > 0 && budget > 0 {
            credit = credit - 1;     // Direct: spend a credit for the 245k portion
            changed = 1;
            if budget != TP_MAX {
                tp_tstate(te, mode, budget - 1, pend);
            }
        } else if mode == 0 {
            if ev_use(TP_CREDIT_VALUE) == 0 {   // Refund: pay now, settle at the end
                return 0;
            }
            if pend != TP_MAX {
                pend = pend + 1;
            }
            tp_tstate(te, mode, budget, pend);
        } else {
            if ev_use(TP_CREDIT_VALUE) == 0 {   // Preserve, or Direct without credits
                return 0;
            }
        }
    }
    if changed {
        let nw = tp_tw(3);
        w_set64(nw, credit);
        let orig = sx_ent(e) + 72;
        let clean = w_eq(cw, nw) == 0 && w_eq(orig, cw);
        if w_eq(cw, nw) == 0 {
            sx_sto_write(e, nw);
        }
        if clean {
            // SstoreResetWithoutColdLoadCost = WARM_SSTORE_RESET - WARM_STORAGE_READ
            // = 2800 (evm2 version/mod.rs:740): SstoreStatic's 100 is not paid here.
            if ev_use(gp(GP_SSTORE_RESET) - gp(GP_WARM)) == 0 {
                return 0;
            }
        }
    }
    return 1;
}

// TransientState word: limbs [mode, budget, 0, pending_refunds]
// (storage_credits/mod.rs:103).
fn tp_tstate(te: u64, mode: u64, budget: u64, pend: u64) -> u64 {
    let w = tp_tw(4);
    store64(w, mode);
    store64(w + 8, budget);
    store64(w + 16, 0);
    store64(w + 24, pend);
    sx_t_write(te, w);
    return 0;
}

// End-of-transaction settlement of Refund-mode creations
// (crates/evm/src/handler/config.rs:445 settle_storage_credit_refunds): on
// success, for every transient credit state of the credits account with
// pending refunds, burn min(pending, balance) credits and refund 245k gas
// each. Returns the gas refunded (already added to sx_refund).
fn tp_settle_credits(success: u64) -> u64 {
    if gas_tempo < TEMPO_T7 || success == 0 {
        return 0;
    }
    let f = sx_lookup(tp_cred);
    if f == 0 {
        return 0;
    }
    let ci = f - 1;
    let settled = 0;
    let e = 0;
    while e < sx_tn fuel SX_MAXT {   // sx_tn <= SX_MAXT (state.tl)
        let a = sx_tent(e);
        if load64(a) == ci {
            let pend = load64(a + 40 + 24);
            if pend != 0 {
                let se = sx_sfind(0, ci, a + 8, 1) - 1;
                let bw = sx_ent(se) + 40;
                if w_fits64(bw) == 0 {
                    evm_unsupported = 32;
                    return settled;
                }
                let bal = w_low64(bw);
                let c = pend;
                if bal < c {
                    c = bal;
                }
                if c != 0 {
                    let nw = tp_tw(5);
                    w_set64(nw, bal - c);
                    sx_sto_write(se, nw);
                    settled = settled + c;
                }
            }
        }
        e = e + 1;
    }
    if settled != 0 {
        sx_refund_add(settled * TP_CREDIT_VALUE);
    }
    return settled * TP_CREDIT_VALUE;
}

// ---- 0xef configurable account (T14+; TIP-1114) --------------------------
// crates/evm/src/instructions.rs:140 configurable_account: only when the
// running code is exactly [0xef] and its code address is registered; else
// OpcodeNotFound. Runs the account shim on the frame's input; its output is
// the frame's return (or revert) data. tl has no separate code address, so
// the registered check uses the frame's own account (CALL / STATICCALL).
fn tp_op_ef() -> u64 {
    if gas_tempo < TEMPO_T14 || cf_clen != 1 || load8(cf_code) != 0xef {
        return EV_ERR;
    }
    // cf_code is the interpreter's padded copy (perf lane), so match on the
    // frame's account: registered with code exactly [0xef]. A DELEGATECALL
    // into a configurable account (code address != destination) is refused.
    if tp_reg[cf_self] == 0 || sx_clen[cf_self] != 1 || load8(sx_code[cf_self]) != 0xef {
        return EV_ERR;
    }
    let a20 = tp_addr20(acct_addr(cf_self), 0);
    let r = tempo_account_call(a20, cf_data, cf_dlen, cf_gas, tp_env_rec());
    if r != IF_OK {
        tp_unsup = tp_unsup + 1;
        evm_unsupported = 33;
        return EV_ERR;
    }
    if if_pc_gas > cf_gas {
        return EV_ERR;
    }
    cf_gas = cf_gas - if_pc_gas;
    if if_pc_success == 2 {
        return EV_ERR;               // halt (PrecompileError)
    }
    cf_oaddr = if_pc_out;
    cf_olen = if_pc_out_len;
    if if_pc_success == 1 {
        return EV_OK;
    }
    return EV_REVERT;
}

// ---- Tempo precompile addresses ------------------------------------------
// crates/primitives/src/address.rs:141 is_precompile: the TIP-20 prefix
// 0x20C0 0000 0000 0000 0000 0000 (address.rs:6), or a SYSTEM_PRECOMPILES
// entry active at the fork (crates/contracts/src/precompiles/mod.rs:71).
// a is an address word: limb 2 holds bytes 0..3, limb 1 bytes 4..11, limb 0
// bytes 12..19.
fn tp_is_precompile(a: u64) -> u64 {
    let t = gas_tempo;
    if t == TEMPO_NONE || load64(a + 24) != 0 {
        return 0;
    }
    let ext = tempo_precompile_set(a);   // seam: 0 / 1 decided by the build (zone EVM), 2 the L1 list below
    if ext != 2 {
        return ext;
    }
    return tp_l1_precompile(a, t);
}

// Tempo L1's is_precompile(spec) for address word a at Tempo fork t,
// whatever the build's precompile set (zones use it for account namespaces).
fn tp_l1_precompile(a: u64, t: u64) -> u64 {
    if load64(a + 24) != 0 {
        return 0;
    }
    let hi = load64(a + 16);
    let mid = load64(a + 8);
    let lo = load64(a);
    if hi == 0x20C00000 && mid == 0 {
        return 1;                    // TIP-20 token
    }
    if hi == 0x4E4F4E43 && mid == 0x4500000000000000 && lo == 0 {
        return 1;                    // nonce 0x4E4F4E4345
    }
    if mid != 0 {
        return 0;
    }
    if lo == 1 {
        return hi == 0xCCCCCCCC;     // validator config v2
    }
    if lo != 0 {
        return 0;
    }
    if hi == 0x403C0000 || hi == 0xFEEC0000 || hi == 0xDEC00000 || hi == 0xAAAAAAAA || hi == 0xCCCCCCCC || hi == 0x20FC0000 {
        return 1;                    // Genesis
    }
    if t >= TEMPO_T3 && (hi == 0xFDC00000 || hi == 0x51653000) {
        return 1;
    }
    if t >= TEMPO_T5 && hi == 0x4D505000 {
        return 1;
    }
    if t >= TEMPO_T6 && hi == 0xB10C0000 {
        return 1;
    }
    if t >= TEMPO_T7 && hi == 0x10600000 {
        return 1;
    }
    if t >= TEMPO_T8 && hi == 0xC077E000 {
        return 1;
    }
    if t >= TEMPO_T10 && hi == 0x5AF20000 {
        return 1;
    }
    if t >= TEMPO_T13 && hi == 0x5A560000 {
        return 1;
    }
    if t >= TEMPO_T14 && hi == 0xAACC0000 {
        return 1;
    }
    return 0;
}

// chainspec native_account.rs is_valid_native_account(a, t): not zero, not
// a TIP-1022 virtual address (bytes 4..13 = 0xFD), not a Tempo precompile,
// not an Ethereum base precompile (Osaka's set: Tempo forks map to Osaka),
// not a zone portal id (0x5AD0 0000 0000 0000 0000 0000 prefix, id != 0).
fn tp_valid_native_account(a: u64, t: u64) -> u64 {
    if load64(a + 24) != 0 {
        return 1;
    }
    let hi = load64(a + 16);
    let mid = load64(a + 8);
    let lo = load64(a);
    if hi == 0 && mid == 0 && lo == 0 {
        return 0;
    }
    if mid == 0xFDFDFDFDFDFDFDFD && (lo >> 48) == 0xFDFD {
        return 0;
    }
    if tp_l1_precompile(a, t) {
        return 0;
    }
    if hi == 0 && mid == 0 {
        let pf = pc_fork;
        let base = pc_is_precompile(lo, FORK_OSAKA);
        pc_fork = pf;
        if base {
            return 0;
        }
    }
    if hi == 0x5AD00000 && mid == 0 && lo != 0 {
        return 0;
    }
    return 1;
}

// TIP-1154 zone_commitment_reads_gas (configurable_account/mod.rs:268), part
// of every zone tx's intrinsic gas from T14 (validate_state, for 0x76 and
// the other types alike): a full cold account access for the sender, plus
// L1_COMMITMENT_READ_GAS for the first call's target unless it is the
// sender, not a valid native account, or one of the build's precompiles.
// 0 on Tempo L1 (gas_zone 0) and before T14. Opt-in helper for a zone
// build's intrinsic seam; tx.tl does not call it.
fn tp_zone_reads_gas(sender_w: u64, to_w: u64, has_to: u64) -> u64 {
    if gas_zone == 0 || gas_tempo < TEMPO_T14 {
        return 0;
    }
    let g = gp(GP_COLD_ACCOUNT);
    if has_to == 0 || w_eq(to_w, sender_w) {
        return g;
    }
    if tp_valid_native_account(to_w, gas_tempo) && tp_is_precompile(to_w) == 0 {
        g = g + L1_COMMITMENT_READ_GAS;
    }
    return g;
}

// 20 big-endian bytes of address word w in tp scratch k (0 or 1).
@total @pre(k <= 1) fn tp_addr20(w: u64, k: u64) -> u64 {
    let b = tp_t + 32 * (8 + 2 * k);
    w_store_be32(b, w);
    return b + 12;
}

fn tp_env_rec() -> u64 {
    if tp_env_ext != 0 {
        return tp_env_ext;
    }
    let e = tp_env;
    store64(e + TPE_NUMBER, w_low64(ev_env + 32 * ENV_NUMBER));
    store64(e + TPE_TIMESTAMP, w_low64(ev_env + 32 * ENV_TIMESTAMP));
    store64(e + TPE_MILLIS, tp_millis);
    store64(e + TPE_GAS_LIMIT, w_low64(ev_env + 32 * ENV_GASLIMIT));
    store64(e + TPE_BASE_FEE, w_low64(ev_env + 32 * ENV_BASEFEE));
    store64(e + TPE_CHAIN_ID, w_low64(ev_env + 32 * ENV_CHAINID));
    store64(e + TPE_HARDFORK, gas_tempo);
    w_to_be(e, TPE_COINBASE - 12, ev_env + 32 * ENV_COINBASE);
    return e;
}

// A call to Tempo precompile account i with in[0..n) and gas: a frame status
// with ev_r_* set, like ev_precompile. The caller is the running frame's
// account (tp_caller for a top-level call); native value is always zero on
// Tempo (no native balances), so value32 is zero. A DELEGATECALL/CALLCODE
// into a precompile reverts in the reference (precompiles/src/lib.rs:288):
// the seam sees caller = the delegating frame.
// Call context for the node's tempo_precompile_call (globals, so the seam's
// signature stays): tp_pc_is_static() is 1 inside STATICCALL (the
// reference's mutate() rejects TIP-20 writes there), tp_pc_is_delegate() is
// 1 for DELEGATECALL / CALLCODE into a precompile (DelegateCallNotAllowed).
// A top-level tx call has both 0.
@total fn tp_pc_is_static() -> u64 {
    return ev_pc_static;
}

@total fn tp_pc_is_delegate() -> u64 {
    return ev_pc_delegate;
}

// The reference's storage access (sload_journal / sstore) warms the account
// whose storage it touches, so a later CALL to it costs 100. The node calls
// this for every account its precompile code touches storage of (addr20 =
// 20 big-endian bytes at an arena address).
fn tp_warm_addr20(addr20: u64) -> u64 {
    let w = tp_tw(15);
    w_from_be(w, addr20, 0, 20);
    sx_warm_acct(sx_slot(w));
    return 0;
}

fn tp_precompile(i: u64, inp: u64, n: u64, gas: Gas) -> u64 {
    let caller = cf_self;
    if tp_caller != 0 {
        caller = tp_caller - 1;
    }
    let a20 = tp_addr20(acct_addr(i), 0);
    let c20 = tp_addr20(acct_addr(caller), 1);
    let v = tp_tw(12);
    w_zero(v);
    let r = tempo_precompile_call(a20, c20, v, inp, n, gas, tp_env_rec());
    ev_r_out = 0;
    ev_r_len = 0;
    ev_r_gas = 0;
    if r != IF_OK {
        tp_unsup = tp_unsup + 1;
        evm_unsupported = 34;
        return EV_ERR;
    }
    if if_pc_gas > gas || if_pc_success == 2 {
        return EV_ERR;
    }
    ev_r_gas = gas - if_pc_gas;
    ev_r_len = if_pc_out_len;
    ev_r_out = ev_alloc_nz(if_pc_out_len);
    ev_move(ev_r_out, if_pc_out, if_pc_out_len);
    if if_pc_success == 1 {
        return EV_OK;
    }
    return EV_REVERT;
}

// ---- Ethereum built-in precompiles under Tempo ---------------------------
// crates/precompiles/src/lib.rs:186 TempoPrecompiles::new: "Tempo used
// Prague's built-ins before T1C and follows its configured EVM fork after
// it" (Osaka: adds 0x100 P256VERIFY, EIP-7883 MODEXP pricing / EIP-7823
// limits). The same set is the tx's precompile warm set (evm2
// ethereum/mod.rs:478 warm_base_accounts -> warm_precompiles ->
// TempoPrecompiles::warm_addresses = base only, lib.rs:260): Tempo
// precompile addresses (TIP-20, fee manager, ...) are NOT prewarmed.
// Returns the fork whose built-in precompile set and pricing apply.
@total fn tp_pc_fork(fork: u64) -> u64 {
    if gas_tempo != TEMPO_NONE && gas_tempo < TEMPO_T1C && fork > FORK_PRAGUE {
        return FORK_PRAGUE;
    }
    return fork;
}

// Warms the built-in precompiles of the tx (fork = the EVM fork, Osaka on
// Tempo): 1..pc_count, plus 0x100 when the base set has it. For the node
// handler's 0x76 path (warm_aa_accounts, handler.rs:1644) too.
fn tp_warm_precompiles(fork: u64) -> u64 {
    let f = tp_pc_fork(fork);
    let pw = tp_tw(14);
    let p = 1;
    while p <= pc_count(f) fuel 64 {
        w_set64(pw, p);
        sx_warm_acct(sx_slot(pw));
        p = p + 1;
    }
    if pc_is_precompile(256, f) {
        w_set64(pw, 256);
        sx_warm_acct(sx_slot(pw));
    }
    pc_count(f);                     // leave pc_fork at the base fork
    return 0;
}

// ---- T14 root-key retirement (TIP-1113) ----------------------------------
// handler/configurable_account/mod.rs:414 validate_root_keys, run from
// validate_state (mod.rs:171) by adjust_intrinsic_gas (config.rs:198) for
// non-AA txs and by the 0x76 handler: at T14+, an account with a nonzero
// config commitment (tempo_set_registered) can no longer sign with its bare
// primitive key -> RootKeyRetired (tx invalid). The sender's check charges
// no gas; on Tempo L1 zone_commitment_reads_gas is 0, and non-AA txs have no
// configurable roles, so a non-AA tx's validation gas is always 0 and only
// the validity check is observable.
@total @pre(i < SX_MAXA) fn tp_root_key_retired(i: u64) -> u64 {
    if gas_tempo < TEMPO_T14 {
        return 0;
    }
    return tp_reg[i] != 0;
}

// 0x76 role check for a non-caller account slot i (key-authorization signer,
// fee payer, access key; mod.rs:426): loads and warms it, and charges one
// account access (100 warm / 2600 cold) unless it is the caller or
// already charged (the caller dedups; pass charged = 1). Returns the gas, or
// TP_MAX when the account's root key is retired (tx invalid).
fn tp_root_key_gas(i: u64, caller: u64, charged: u64) -> u64 {
    if gas_tempo < TEMPO_T14 {
        return 0;
    }
    let cold = sx_warm_acct(i);
    if tp_reg[i] != 0 {
        return TP_MAX;
    }
    if i == caller || charged != 0 {
        return 0;
    }
    if cold {
        return gp(GP_COLD_ACCOUNT);
    }
    return gp(GP_WARM);
}

// ---- T14 AA prewarm set (handler.rs warm_aa_accounts) --------------------
// From T14 intrinsic_gas reads evm2's prewarm set (state().prewarm_set()),
// not the journal: the caller, the first call's target, the base
// precompiles (tp_warm_precompiles' set) and the access-list addresses.
// Accounts validate_state loads (fee payer, keys) are warm in the journal
// but not in that set, and the beneficiary is warmed only after intrinsic
// gas. tp_pw_reset arms an explicit list for the next tp_aa_access_gas
// call (one-shot), so a caller can compute intrinsic gas before it builds
// the journal's warm set; unarmed, tp_aa_access_gas reads sx_warm.
const TP_PW_MAX = 8194;          // caller, first target, access list (TZ_MAXAL)
@range(140737488355328) var tp_pw: u64;                  // TP_PW_MAX words
@capacity(TP_PW_MAX, drop) var tp_pw_n: u64;
var tp_pw_on: u64;

fn tp_pw_reset() -> u64 {
    if tp_pw == 0 {
        tp_pw = arena_alloc(32 * TP_PW_MAX);
    }
    tp_pw_n = 0;
    tp_pw_on = 1;
    return 0;
}

// Adds the 20-byte big-endian address at a20.
fn tp_pw_add20(a20: u64) -> u64 {
    if tp_pw_n < TP_PW_MAX {
        w_from_be(tp_pw + 32 * tp_pw_n, a20, 0, 20);
        tp_pw_n = tp_pw_n + 1;
    }
    return 0;
}

// Adds the address word w.
fn tp_pw_addw(w: u64) -> u64 {
    if tp_pw_n < TP_PW_MAX {
        w_copy(tp_pw + 32 * tp_pw_n, w);
        tp_pw_n = tp_pw_n + 1;
    }
    return 0;
}

// 1 when address word t is in the armed prewarm set.
fn tp_pw_has(t: u64) -> u64 {
    let f = tp_pc_fork(FORK_OSAKA);
    let pw = tp_tw(14);
    let p = 1;
    while p <= pc_count(f) fuel 64 {
        w_set64(pw, p);
        if w_eq(t, pw) {
            return 1;
        }
        p = p + 1;
    }
    if pc_is_precompile(256, f) {
        w_set64(pw, 256);
        if w_eq(t, pw) {
            return 1;
        }
    }
    let k = 0;
    while k < tp_pw_n fuel TP_PW_MAX {
        if w_eq(t, tp_pw + 32 * k) {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// ---- Tempo 0x76 (AA) intrinsic gas: per-call account access --------------
// crates/evm/src/handler.rs:304 intrinsic_gas step 3. The 21k base covers
// the first call's target. Pre-T14: COLD_ACCOUNT_ACCESS (2600) per further
// call. T14+: per further call, WARM (100) when its target is the first
// call's, in the tx prewarm set (armed tp_pw_* list, else sx_warm) or
// already counted, else cold once. targets: ncalls address words;
// creates[k] = 1 for a CREATE call (no target, no access charge).
fn tp_aa_access_gas(targets: u64, creates: u64, ncalls: u64) -> u64 {
    let armed = tp_pw_on;
    tp_pw_on = 0;
    if ncalls <= 1 {
        return 0;
    }
    let cold = gp(GP_COLD_ACCOUNT);
    let warm = gp(GP_WARM);
    if gas_tempo < TEMPO_T14 {
        return cold * (ncalls - 1);
    }
    let g = 0;
    let k = 1;
    while k < ncalls fuel 65536 {
        if load8(creates + k) == 0 {
            let t = targets + 32 * k;
            let same = 0;
            if load8(creates) == 0 && w_eq(t, targets) {
                same = 1;
            }
            let j = 1;
            while same == 0 && j < k fuel 65536 {
                if load8(creates + j) == 0 && w_eq(t, targets + 32 * j) {
                    same = 1;
                }
                j = j + 1;
            }
            if same == 0 {
                if armed == 1 {
                    same = tp_pw_has(t);
                } else {
                    same = sx_warm[sx_slot(t)] == 1;
                }
            }
            if same == 1 {
                g = g + warm;
            } else {
                g = g + cold;
            }
        }
        k = k + 1;
    }
    return g;
}

// Remaining AA intrinsic terms (handler.rs:304 steps 1, 2, 4, 6, 5-6):
// base + signature gas + access + calldata tokens * 4 + creates (CREATE +
// initcode words) + access list + EIP-7702 per-auth (+ NEW_ACCOUNT for
// nonce 0 from T1). Calldata of call k is datas[k] (addr) / dlens[k] bytes.
// Value must be zero (caller checks). Returns the regular gas.
fn tp_aa_intrinsic(sig_gas: u64, targets: u64, creates: u64, datas: u64, dlens: u64, ncalls: u64, nal: u64, nkeys: u64, nauth_gas: u64) -> u64 {
    let g = gp(GP_TX) + sig_gas + tp_aa_access_gas(targets, creates, ncalls);
    let tokens = 0;
    let k = 0;
    while k < ncalls fuel 65536 {
        let d = load64(datas + 8 * k);
        let n = load64(dlens + 8 * k);
        let i = 0;
        while i < n fuel 16777216 {
            if load8(d + i) == 0 {
                tokens = tokens + 1;
            } else {
                tokens = tokens + 4;
            }
            i = i + 1;
        }
        if load8(creates + k) == 1 {
            g = g + gp(GP_CREATE) + gp(GP_INITCODE_WORD) * ev_words(n);
        }
        k = k + 1;
    }
    g = g + tokens * gp(GP_TX_DATA_ZERO);
    g = g + gp(GP_TX_ACCESS_ADDR) * nal + gp(GP_TX_ACCESS_KEY) * nkeys;
    return g + nauth_gas;
}

// ---- lazy state (node build) ---------------------------------------------
// state.tl calls these when it first sees an account slot or a storage
// entry. With tp_miss on (node_adapter.tl), they fill it from the node's
// state_account / state_code / state_sload, unjournaled, as pre-tx state.
// An account with nonce 0, balance 0 and no code stays not live (EIP-161).
@total fn tp_miss_acct(i: u64) -> u64 {
    if i >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    tp_chv[i] = 0;
    tp_wbv[i] = 0;
    if tp_miss == 0 {
        tp_cc_fresh(i);
        return 0;
    }
    let b = tp_mb;
    w_store_be32(b, sx_addr + 32 * i);
    tp_cc_load(i, b + 12);
    tp_load_failed = 0;
    tp_live_empty = 0;
    tp_cur = i;
    let st = tp_if_account(b + 12, b + 32, b + 64);
    tp_apend[i] = tp_load_failed;
    if st != IF_OK {
        return 0;
    }
    let bw = sx_bal + 32 * i;
    w_load_be32(bw, b + 32);
    sx_nonce[i] = if_nonce;
    let empty = tp_empty_hash_at(b + 64);
    tp_cmiss[i] = 0;
    tp_load_failed = 0;
    if empty == 0 && tp_if_code(b + 64) == IF_OK && if_code_len != 0 {
        // the analysed copy kept by code hash (evm.tl ev_pac_get), else a
        // copy on the state heap for this transaction
        let c = ev_pac_get(b + 64, if_code, if_code_len);
        if c == 0 {
            c = sx_halloc(if_code_len);
            sx_bytes_copy(c, if_code, if_code_len);
        }
        sx_code[i] = c;
        sx_clen[i] = if_code_len;
    }
    if tp_load_failed == 0 && tp_apend[i] == 0 && (empty == 1 || sx_clen[i] != 0) {
        tp_chh_alloc();
        w_copy(tp_chh + 32 * i, b + 64);
        tp_chp[i] = sx_code[i];
        tp_chl[i] = sx_clen[i];
        tp_chv[i] = 1;
    }
    if tp_load_failed == 1 {
        tp_cmiss_alloc();
        tp_cmiss[i] = 1;
        w_copy(tp_cmiss_h + 32 * i, b + 64);
    }
    if if_nonce != 0 || w_is_zero(bw) == 0 || sx_clen[i] != 0 || tp_live_empty == 1 {
        sx_live[i] = 1;
    } else if tp_if_exists(b + 12) == 1 {
        // An existing empty account (EIP-161): live, so EXTCODEHASH answers
        // keccak("") and a touch deletes it (state_destroy at write-back).
        sx_live[i] = 1;
    }
    return 0;
}

// The EVM loads account i's code (CALL family, EXTCODESIZE, EXTCODECOPY):
// code a lazy witness lacked is reported by the iface (revm code_by_hash).
@pre(i < SX_MAXA) fn tp_code_load(i: u64) -> u64 {
    if tp_cmiss[i] == 0 || tp_miss == 0 {
        return 0;
    }
    tp_code_retry = 1;
    tp_cur = i;
    state_code(tp_cmiss_h + 32 * i);
    tp_code_retry = 0;
    return 0;
}

// EXTCODEHASH of account i when its code was missing: the account's code
// hash (revm reads no code for it). Returns 1 with d set, else 0.
@pre(i < SX_MAXA) fn tp_code_hash(i: u64, d: u64) -> u64 {
    if tp_cmiss[i] == 0 {
        return 0;
    }
    w_from_be(d, tp_cmiss_h + 32 * i, 0, 32);
    return 1;
}

// state.tl: account slot i was found already there. A soft load of it that
// failed is retried (the iface reports the database error unless soft).
@total fn tp_hit_acct(i: u64) -> u64 {
    if i >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    if tp_apend[i] == 0 || tp_warming == 1 || tp_miss == 0 {
        return 0;
    }
    let b = tp_mb;
    w_store_be32(b, sx_addr + 32 * i);
    tp_load_failed = 0;
    tp_cur = i;
    tp_if_account(b + 12, b + 32, b + 64);
    tp_apend[i] = tp_load_failed;
    return 0;
}

// state.tl: storage entry e was found already there (same retry rule).
fn tp_hit_slot(e: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(99); return 0;
    }
    if tp_spend[e] == 0 || tp_warming == 1 || tp_miss == 0 {
        return 0;
    }
    let a = sx_sto + SX_SE * e;
    let ai = sx_ef(e, 0);
    if ai >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    let b = tp_mb;
    w_store_be32(b, sx_addr + 32 * ai);
    w_store_be32(b + 32, a + 8);
    tp_load_failed = 0;
    tp_cur = e;
    tp_if_sload(b + 12, b + 32, b + 64);
    tp_spend[e] = tp_load_failed;
    return 0;
}

// keccak256("") = c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
// 1 when the 32 bytes at p are keccak256(""): its words as load64 reads them.
@trusted("raw limb access: its argument is a 32-byte cell") fn tp_empty_hash_at(p: u64) -> u64 {
    if load64(p) != 0x3c23f7860146d2c5 || load64(p + 8) != 0xc003c7dcb27d7e92 {
        return 0;
    }
    if load64(p + 16) != 0x3b2782ca53b600e5 || load64(p + 24) != 0x70a4855d04d8fa7b {
        return 0;
    }
    return 1;
}

fn tp_empty_hash_byte(k: u64) -> u64 {
    let w = tp_tw(13);
    store64(w + 24, 0xc5d2460186f7233c);
    store64(w + 16, 0x927e7db2dcc703c0);
    store64(w + 8, 0xe500b653ca82273b);
    store64(w, 0x7bfad8045d85a470);
    return (load64(w + 8 * (3 - k / 8)) >> (8 * (7 - k % 8))) & 255;
}

fn tp_miss_slot(e: u64) -> u64 {
    if tp_miss == 0 {
        return 0;
    }
    if e >= SX_MAXS {
        rt_fatal(99); return 0;
    }
    let a = sx_sto + SX_SE * e;
    let ai = sx_ef(e, 0);
    if ai >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    let b = tp_mb;
    w_store_be32(b, sx_addr + 32 * ai);
    w_store_be32(b + 32, a + 8);
    tp_load_failed = 0;
    tp_cur = e;
    let st = tp_if_sload(b + 12, b + 32, b + 64);
    tp_spend[e] = tp_load_failed;
    if st != IF_OK {
        return 0;
    }
    w_load_be32(a + 40, b + 64);
    w_copy(a + 72, a + 40);
    return 0;
}

// EIP-7610 collision check for account i once state.tl's cached slots show
// no non-zero storage: with tp_miss on, slots never loaded are in the node
// state (state_has_storage: storage root != empty). An account deleted
// earlier in the block was already destroyed there. Known gap: slots the
// running tx zeroed that the node still holds read as storage (the node is
// written back only after the tx).
@total fn tp_miss_has_storage(i: u64) -> u64 {
    if tp_miss == 0 {
        return 0;
    }
    if i >= SX_MAXA {
        rt_fatal(99); return 0;
    }
    if tp_if_has_storage(tp_addr20(sx_addr + 32 * i, 0)) == 1 {
        return 1;
    }
    return 0;
}

// After a tx (node build: node_adapter.tl na_write_back; tempotest with the
// stub's node state): accounts the tx deleted (EIP-6780 selfdestruct,
// EIP-161 touched empty) are destroyed in the node state first (account and
// all its storage, loaded or not), then every live account (balance, nonce,
// code) and every storage slot whose value changed in the tx are written.
fn tp_write_back() -> u64 {
    let i = 0;
    while i < acct_count() fuel SX_MAXA {
        if acct_gone(i) == 1 {
            if state_destroy(tp_addr20(acct_addr(i), 0)) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
            acct_clear_gone(i);
            tp_chv[i] = 0;
            tp_wbv[i] = 0;
        }
        i = i + 1;
    }
    let bal = tp_mb;
    let ch = tp_mb + 32;
    i = 0;
    if tp_wbb == 0 {
        tp_wbb = arena_alloc(32 * 65536);
    }
    while i < acct_count() fuel SX_MAXA {
        if acct_live(i) == 0 {
            tp_wbv[i] = 0;
        } else if tp_wbv[i] == 1 && tp_wbn[i] == acct_nonce(i) && tp_wbc[i] == acct_code(i) && tp_wbl[i] == acct_code_len(i) && w_eq(tp_wbb + 32 * i, acct_balance(i)) == 1 {
            tp_n_wb_skip = tp_n_wb_skip + 1;
        } else {
            let a20 = tp_addr20(acct_addr(i), 0);
            w_to_be(bal, 0, acct_balance(i));
            if tp_chv[i] == 1 && tp_chp[i] == acct_code(i) && tp_chl[i] == acct_code_len(i) {
                // the code the node gave for this hash, or the one this
                // block already wrote: the node has it, and the account's
                // hash is all that is written
                ev_move(ch, tp_chh + 32 * i, 32);
            } else {
                keccak256(acct_code(i), acct_code_len(i), ch);
                if state_set_code(a20, acct_code(i), acct_code_len(i)) == IF_UNAVAILABLE {
                    return IF_UNAVAILABLE;
                }
                if tp_chh == 0 {
                    tp_chh = arena_alloc(32 * 65536);
                }
                ev_move(tp_chh + 32 * i, ch, 32);
                tp_chp[i] = acct_code(i);
                tp_chl[i] = acct_code_len(i);
                tp_chv[i] = 1;
            }
            state_set_account(a20, acct_nonce(i), bal, ch);
            tp_wbv[i] = 1;
            tp_wbn[i] = acct_nonce(i);
            tp_wbc[i] = acct_code(i);
            tp_wbl[i] = acct_code_len(i);
            w_copy(tp_wbb + 32 * i, acct_balance(i));
        }
        i = i + 1;
    }
    // TIP-1108 commitments the tx wrote, after the accounts (so each exists
    // first); a write the journal undid back to the node's value is not
    // written again.
    i = 0;
    while i < acct_count() fuel SX_MAXA {
        if tp_ccd[i] == 1 {
            tp_ccd[i] = 0;
            let a20 = tp_addr20(acct_addr(i), 0);
            let cur = tp_mb + 64;
            let st = state_config_commitment(a20, cur);
            if st != IF_OK || tp_beq(cur, tp_cc_ptr(i), 32) == 0 {
                if state_set_config_commitment(a20, tp_cc_ptr(i)) == IF_UNAVAILABLE {
                    return IF_UNAVAILABLE;
                }
            }
        }
        i = i + 1;
    }
    let k32 = tp_mb + 64;
    let v32 = tp_mb + 96;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if w_eq(a + 40, a + 72) == 0 {
            w_to_be(k32, 0, a + 8);
            w_to_be(v32, 0, a + 40);
            state_sstore(tp_addr20(acct_addr(load64(a)), 0), k32, v32);
        }
        e = e + 1;
    }
    tp_cache_bound();
    return IF_OK;
}

// state.tl's cache lives for a block (node_adapter exec_block_begin resets
// it) and only grows, while a 500M-gas block can touch far more accounts
// (2400 gas each through access lists) than its tables hold, which ended
// the process (exit 96/97) on a valid block. Once the tx is written back
// the node state holds everything the cache does, so over half of any
// table the cache starts over and later txs load from the node state again.
// A tx alone stays far below half: the tx gas cap bounds it.
@total fn tp_cache_bound() -> u64 {
    if sx_over_half() == 0 {
        return 0;
    }
    let m = tp_miss;
    tp_miss = 0;
    sx_reset();
    tp_miss = m;
    return 0;
}
@legacy;
