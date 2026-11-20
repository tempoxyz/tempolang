// node np_tip20.tl: the TIP-20 token precompile (0x20c0 prefix) for the
// node (lane node2, child "pc"; storage context in node/pc.tl). Semantics
// follow examples/tip20.tl (the checked TIP-20 ledger: each op's checks in
// the reference's order) and tempoxyz/tempo 123d4f7
// crates/precompiles/src/tip20/{dispatch,mod,roles}.rs for what the ledger
// leaves out: storage reads that cost gas, events, keychain spending limits,
// the TIP-403 and TIP-1028 reads. Both balance paths: pre-T8 _transfer
// (with handle_rewards_on_transfer) and T8+.
// Layout (#[contract], tip20/mod.rs:77): roles 0, role_admins 1, name 2,
// symbol 3, currency 4, logo_uri 5, quote_token 6, next_quote_token 7
// (| transfer_policy_id u64 at offset 20), total_supply 8, balances 9,
// allowances 10, permit_nonces 11, paused 12, supply_cap 13.

const T20_ROLES = 0;
const T20_ROLE_ADMINS = 1;
const T20_TOTAL = 8;
const T20_BAL = 9;
const T20_ALLOW = 10;
const T20_NONCES = 11;
const T20_PAUSED = 12;
const T20_CAP = 13;

// Error selectors (tempo-contracts precompiles/tip20.rs).
const E_INSUFFICIENT_BALANCE = 0x832f98b5;
const E_INSUFFICIENT_ALLOWANCE = 0x13be252b;
const E_SUPPLY_CAP = 0xf58f733a;
const E_POLICY_FORBIDS = 0x54cfe659;
const E_INVALID_RECIPIENT = 0x9c8d2cd2;
const E_PAUSED = 0xab35696f;
const E_UNAUTHORIZED = 0x82b42900;
const E_UNINITIALIZED = 0x1c72fad4;
const E_ADDRESS_RESERVED = 0x98387502;

var np_t20_ops: [u64; 64];   // executed op counts by np_t20_opi

@trusted("word k of np_b, np_init: arena_alloc(4096); k <= 31 keeps the word in bytes 2048..3072; before the init np_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 31) fn np_tb(k: u64) -> u64 {
    return np_b + 2048 + 32 * k;   // k < 32 (np_pb is np_sys.tl's)
}

// Slot of a plain field (u64 index) into k32.
@total @span(k32, 32) fn np_slot(k32: u64, s: u64) -> u64 {
    return np_u64_32(k32, s);
}

// TIP-1022 virtual address: bytes 4..14 are 0xfd.
@total @span(a20, 14) fn np_is_virtual(a20: u64) -> u64 {
    let i = 4;
    while i < 14 fuel 14 {
        if load8(a20 + i) != 0xfd {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// balances[holder] slot into k32.
fn np_bal_slot(k32: u64, holder20: u64) -> u64 {
    return hd_map(k32, holder20, 20, T20_BAL);
}

// allowances[owner][spender] slot into k32.
fn np_allow_slot(k32: u64, owner20: u64, spender20: u64) -> u64 {
    let k1 = np_tb(31);
    hd_map(k1, owner20, 20, T20_ALLOW);
    return hd_map2(k32, spender20, 20, k1);
}

// np_flag = paused (check_not_paused reads it).
fn np_t20_paused(tok: Tip20Addr) -> u64 {
    let k = np_tb(0);
    let v = np_tb(1);
    np_slot(k, T20_PAUSED);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    np_flag = load8(v + 31) != 0;
    return NP_OK;
}

// check_role(account, role32).
fn np_t20_role(tok: Tip20Addr, acct20: u64, role32: u64) -> u64 {
    let k1 = np_tb(2);
    hd_map(k1, acct20, 20, T20_ROLES);
    let k2 = np_tb(3);
    hd_map2(k2, role32, 32, k1);
    let v = np_tb(4);
    let r = np_sload(tok, k2, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 31) == 0 {
        return np_rev(E_UNAUTHORIZED);
    }
    return NP_OK;
}

// validate_inbound_or_block (T6+): a block leaves gd_pend set (pc_guard.tl);
// the transfer or mint then moves the funds to the guard and calls gd_store.
fn np_t20_inbound(tok: Tip20Addr, orig20: u64, to20: u64) -> u64 {
    gd_pend = 0;
    if gas_tempo < Fork.T6 {
        return NP_OK;
    }
    if hd_eq(to20, np_a_guard, 20) {
        return np_rev(E_ADDRESS_RESERVED);
    }
    let r = tlg_tip403_registry_do_check_receive_policy(tok, orig20, to20);
    if r != NP_OK {
        return r;
    }
    if tlg_tip403_registry_rd_view_out != 0 {
        return gd_block(orig20, to20);
    }
    return NP_OK;
}

// Recipient::resolve (TIP-1022, T3+): a virtual recipient resolves to its
// registered master through AddressRegistry.data[masterId] (a metered SLOAD
// of 0xfdc0..), VirtualAddressUnregistered() when there is none. np_rv = 1
// then, with the master in np_rv_m (the Recipient's target: balances,
// policies, receive policy) and the virtual address in np_rv_v (events:
// Transfer(from, virtual), then the hop Transfer(virtual, master)).
// np_t20_rto(to20) is the target to use after the call.
var np_rv: u64;
var np_rv_m: u64;
var np_rv_v: u64;

// np_rv_m and the buffers made with it, on first use.
@total @once fn np_rv_m_once() -> u64 {
    if np_rv_m == 0 {
        np_rv_m = nd_alloc(32);
        np_rv_v = nd_alloc(32);
    }
    return 0;
}

fn np_t20_recipient(to20: u64) -> u64 {
    np_rv = 0;
    if gas_tempo >= Fork.T3 && np_is_virtual(to20) {
        np_rv_m_once();
        hd_copy(np_rv_v, to20, 20);
        let r = tlg_address_registry_read_master(np_be(np_rv_v, 4), np_rv_m);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(np_rv_m, 20) {
            return np_rev(RG_E_UNREG);
        }
        np_rv = 1;
    }
    return NP_OK;
}

// The Recipient's target after np_t20_recipient(to20).
@total fn np_t20_rto(to20: u64) -> u64 {
    if np_rv {
        return np_rv_m;
    }
    return to20;
}

// The Transfer event's recipient for a credit to to20: the virtual address
// when to20 is the resolved master buffer.
@total fn np_t20_evto(to20: u64) -> u64 {
    if np_rv && to20 == np_rv_m {
        return np_rv_v;
    }
    return to20;
}

// The forwarding Transfer(virtual, master, amount) of a virtual recipient.
fn np_t20_hop(tok: Tip20Addr, amount: u64) -> u64 {
    if np_rv == 0 {
        return NP_OK;
    }
    return np_t20_ev(tok, np_t_transfer, np_rv_v, np_rv_m, 2, amount);
}

@total @span(to20, 20) fn np_t20_valid_to(to20: u64) -> u64 {
    if hd_iszero(to20, 20) || np_is_tip20(to20) {
        return np_rev(E_INVALID_RECIPIENT);
    }
    return NP_OK;
}

// validate_transfer(spender or 0, from, to, amount word).
fn np_t20_validate(tok: Tip20Addr, spender20: u64, from20: u64, to0: u64, amount: u64) -> u64 {
    let r = np_t20_recipient(to0);
    if r != NP_OK {
        return r;
    }
    let to20 = np_t20_rto(to0);
    r = np_t20_paused(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return np_rev(E_PAUSED);
    }
    r = np_t20_valid_to(to20);
    if r != NP_OK {
        return r;
    }
    r = tlg_tip403_registry_do_token_policy_id(tok);
    if r != NP_OK {
        return r;
    }
    let pid = tlg_tip403_registry_rd_view_out;
    r = tlg_tip403_registry_do_is_authorized_as(pid, from20, np_auth_role(NP_ROLE_SENDER));
    if r != NP_OK {
        return r;
    }
    let s = tlg_tip403_registry_rd_auth_out;
    if gas_tempo >= Fork.T2 && s == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    r = tlg_tip403_registry_do_is_authorized_as(pid, to20, np_auth_role(NP_ROLE_RECIPIENT));
    if r != NP_OK {
        return r;
    }
    if s == 0 || tlg_tip403_registry_rd_auth_out == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    if spender20 != 0 {
        r = np_t20_consume(tok, from20, spender20, amount);
    } else {
        r = np_kc_authorize(from20, tok, amount);
    }
    if r != NP_OK {
        return r;
    }
    return np_t20_inbound(tok, from20, to20);
}

// consume_allowance(owner, spender, amount).
fn np_t20_consume(tok: Tip20Addr, owner20: u64, spender20: u64, amount: u64) -> u64 {
    let k = np_tb(5);
    np_allow_slot(k, owner20, spender20);
    let v = np_tb(6);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let aw = np_tw(0);
    w_from_be(aw, v, 0, 32);
    if w_gt(amount, aw) {
        return np_rev(E_INSUFFICIENT_ALLOWANCE);
    }
    if hd_is_max32(v) {
        return NP_OK;
    }
    w_sub(aw, aw, amount);
    w_to_be(v, 0, aw);
    return np_sstore(tok, k, v);
}

// balances[holder] -= amount (sdec); InsufficientBalance(current, amount, token).
// Both are delta windows (exec/tempo.tl px_dval).
fn np_t20_debit(tok: Tip20Addr, holder20: u64, amount: u64) -> u64 {
    let pf = px_fee;
    px_fee = 2;
    px_fee_amt(amount);
    let r = np_t20_debit_w(tok, holder20, amount);
    px_fee = pf;
    return r;
}

fn np_t20_debit_w(tok: Tip20Addr, holder20: u64, amount: u64) -> u64 {
    let k = np_tb(7);
    np_bal_slot(k, holder20);
    let v = np_tb(8);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let bw = np_tw(1);
    w_from_be(bw, v, 0, 32);
    px_dval(tok, k, bw);
    if w_lt(bw, amount) {
        px_dfail(tok, k);
        np_rev(E_INSUFFICIENT_BALANCE);
        let npo1 = np_o();
        hd_copy(npo1 + 4, v, 32);
        w_to_be(npo1, 36, amount);
        hd_zero(npo1 + 68, 12);
        hd_copy(npo1 + 80, tok, 20);
        np_out_len = 100;
        return NP_REV;
    }
    w_sub(bw, bw, amount);
    px_dval(tok, k, bw);
    w_to_be(v, 0, bw);
    return np_sstore(tok, k, v);
}

// balances[holder] += amount (sinc); overflow is SupplyCapExceeded.
fn np_t20_credit(tok: Tip20Addr, holder20: u64, amount: u64) -> u64 {
    let pf = px_fee;
    px_fee = 2;
    px_fee_amt(amount);
    let r = np_t20_credit_w(tok, holder20, amount);
    px_fee = pf;
    return r;
}

fn np_t20_credit_w(tok: Tip20Addr, holder20: u64, amount: u64) -> u64 {
    let k = np_tb(9);
    np_bal_slot(k, holder20);
    let v = np_tb(10);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let bw = np_tw(2);
    w_from_be(bw, v, 0, 32);
    px_dval(tok, k, bw);
    let nw = np_tw(3);
    w_add(nw, bw, amount);
    if w_lt(nw, bw) {
        px_dfail(tok, k);
        return np_rev(E_SUPPLY_CAP);
    }
    px_dval(tok, k, nw);
    w_to_be(v, 0, nw);
    return np_sstore(tok, k, v);
}

// Event with indexed addresses a and b (b = 0 for one topic) and an amount.
fn np_t20_ev(tok: Tip20Addr, topic: u64, a20: u64, b20: u64, nadr: u64, amount: u64) -> u64 {
    let tp = np_ev;
    hd_copy(tp, topic, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, a20, 20);
    if nadr == 2 {
        hd_copy(tp + 76, b20, 20);
    }
    w_to_be(np_evd, 0, amount);
    return np_emit(tok, 1 + nadr, tp, np_evd, 32);
}

// TransferWithMemo(from indexed, to indexed, amount, memo indexed).
fn np_t20_ev_memo(tok: Tip20Addr, from20: u64, to20: u64, amount: u64, memo32: u64) -> u64 {
    let tp = np_ev;
    hd_copy(tp, np_t_memo, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, from20, 20);
    hd_copy(tp + 76, to20, 20);
    hd_copy(tp + 96, memo32, 32);
    w_to_be(np_evd, 0, amount);
    return np_emit(tok, 4, tp, np_evd, 32);
}

// _transfer(from, to, amount), post-T8 path.
fn np_t20_move(tok: Tip20Addr, from20: u64, to20: u64, amount: u64) -> u64 {
    if gas_tempo < Fork.T8 {
        return np_t20_move_pre_t8(tok, from20, to20, amount);
    }
    if hd_iszero(to20, 20) == 0 {
        return np_lg_transfer(tok, from20, to20, amount);
    }
    let r = np_t20_debit(tok, from20, amount);
    if r != NP_OK {
        return r;
    }
    return np_t20_ev(tok, np_t_transfer, from20, to20, 2, amount);
}

fn np_ret_true() -> u64 {
    return np_ret64(1);
}

// ---- the checked ledger (examples/tip20_core.tl, node/pc_lg_tip20_core.tl)
// From T8, _transfer to a nonzero address, mint and burn run gen0's module
// of tip20_core.tl after the metered checks above; its balance, supply and
// cap cells are metered SLOADs/SSTOREs (balances in a fee window with delta
// values), kept from a read until written; invalid_recipient reads passed.
// np_lg_err keeps a failed step (out of gas); later steps do nothing.
const NP_LG_N = 4;
var np_lg_tok: u64;
var np_lg_err: u64;
var np_lg_b: u64;        // 4 key and value buffers, then NP_LG_N cache rows
var np_lg_c: [u64; 4];   // cache row states (+1), 0 free
var np_lg_bv: u64;       // the last balance or supply word loaded (BE, 32 bytes)

@total fn np_lg_init(tok: Tip20Addr) -> u64 {
    if np_lg_b == 0 {
        np_lg_b = nd_alloc(32 * 4 + 96 * NP_LG_N + 32);
    }
    np_lg_bv = np_lg_b + 128 + 96 * NP_LG_N;
    np_lg_tok = tok;
    np_lg_err = NP_OK;
    let i = 0;
    while i < NP_LG_N fuel 4 {
        np_lg_c[i] = 0;
        i = i + 1;
    }
    return 0;
}

@total @pre(i <= 3) fn np_lg_row(i: u64) -> u64 {
    return np_lg_b + 128 + 96 * i;
}

// The cache row of cell (s, k0) (k1 is unused by the cells kept), or NP_LG_N.
fn np_lg_find(s: u64, k0: u64) -> u64 {
    let i = 0;
    while i < NP_LG_N fuel 4 {
        if np_lg_c[i] == s + 1 && lr_cmp(np_lg_row(i), k0) == 1 {
            return i;
        }
        i = i + 1;
    }
    return NP_LG_N;
}

// The slot of cell (s, k0) into k32: balances[k0], total_supply, supply_cap.
fn np_lg_slot(k32: u64, s: u64, k0: u64) -> u64 {
    if s == tlg_tip20_core_S_balance {
        let ks = np_lg_b + 64;
        w_to_be(ks, 0, k0);
        return np_bal_slot(k32, ks + 12);
    }
    if s == tlg_tip20_core_S_total_supply {
        return np_slot(k32, T20_TOTAL);
    }
    return np_slot(k32, T20_CAP);
}

@total fn np_lg_kept(s: u64) -> u64 {
    return s == tlg_tip20_core_S_balance || s == tlg_tip20_core_S_total_supply || s == tlg_tip20_core_S_supply_cap;
}

// Seed the cache with a cell the hand-written checks already loaded.
fn np_lg_seed(s: u64, k0: u64, v: u64) -> u64 {
    let i = 0;
    while i < NP_LG_N fuel 4 {
        if np_lg_c[i] == 0 {
            np_lg_c[i] = s + 1;
            lr_copy(np_lg_row(i), k0);
            lr_copy(np_lg_row(i) + 32, v);
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn tlg_tip20_core_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if np_lg_kept(s) == 0 {
        return lr_zero(d);
    }
    let i = np_lg_find(s, k0);
    if i < NP_LG_N {
        return lr_copy(d, np_lg_row(i) + 32);
    }
    lr_zero(d);
    if np_lg_err != NP_OK {
        return 0;
    }
    let k = np_lg_b;
    np_lg_slot(k, s, k0);
    let pf = px_fee;
    let dw = 0;
    if s == tlg_tip20_core_S_balance || (s == tlg_tip20_core_S_total_supply && np_lg_bw == 1) {
        px_fee = 2;
        dw = 1;
    }
    let r = np_sload(np_lg_tok, k, np_lg_bv);
    if r != NP_OK {
        px_fee = pf;
        np_lg_err = r;
        return 0;
    }
    w_from_be(d, np_lg_bv, 0, 32);
    if dw == 1 {
        px_dval(np_lg_tok, k, d);
    }
    px_fee = pf;
    np_lg_seed(s, k0, d);
    return 0;
}

fn tlg_tip20_core_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    let i = np_lg_find(s, k0);
    if i < NP_LG_N {
        np_lg_c[i] = 0;
    }
    if np_lg_err != NP_OK || np_lg_kept(s) == 0 {
        return 0;
    }
    let k = np_lg_b;
    np_lg_slot(k, s, k0);
    let pf = px_fee;
    if s == tlg_tip20_core_S_balance || (s == tlg_tip20_core_S_total_supply && np_lg_bw == 1) {
        px_fee = 2;
        px_dval(np_lg_tok, k, v);
    } else if s == tlg_tip20_core_S_total_supply && np_lg_mw == 1 {
        px_fee = 2;
    }
    let vb = np_lg_b + 32;
    w_to_be(vb, 0, v);
    let r = np_sstore(np_lg_tok, k, vb);
    px_fee = pf;
    if r != NP_OK {
        np_lg_err = r;
    }
    return 0;
}

// InsufficientBalance(current, amount, token): current the BE word at v32.
fn np_lg_insufficient(tok: Tip20Addr, v32: u64, amount: u64) -> u64 {
    np_rev(E_INSUFFICIENT_BALANCE);
    hd_copy(np_out + 4, v32, 32);
    w_to_be(np_out, 36, amount);
    hd_zero(np_out + 68, 12);
    hd_copy(np_out + 80, tok, 20);
    np_out_len = 100;
    return NP_REV;
}

// The module's argument words: up to 3.
var np_lg_a: u64;

@total fn np_lg_args() -> u64 {
    if np_lg_a == 0 {
        np_lg_a = nd_alloc(32 * 3);
    }
    return np_lg_a;
}

fn np_lg_addr(d: u64, a20: u64) -> u64 {
    let ks = np_lg_b + 96;
    hd_zero(ks, 12);
    hd_copy(ks + 12, a20, 20);
    return w_from_be(d, ks, 0, 32);
}

// _transfer(from, to, amount) from T8, to nonzero: the module's transfer.
fn np_lg_transfer(tok: Tip20Addr, from20: u64, to20: u64, amount: u64) -> u64 {
    px_fee_amt(amount);
    np_lg_init(tok);
    let a = np_lg_args();
    np_lg_addr(a, from20);
    np_lg_addr(a + 32, to20);
    w_copy(a + 64, amount);
    let e = tlg_tip20_core_transfer(a);
    if np_lg_err != NP_OK {
        return np_lg_err;
    }
    if e == tlg_tip20_core_E_InsufficientBalance {
        let k = np_lg_b;
        np_lg_slot(k, tlg_tip20_core_S_balance, a);
        px_dfail(tok, k);
        return np_lg_insufficient(tok, np_lg_bv, amount);
    }
    if e == LR_FAULT {
        // the credit's overflow (a valid chain's supply is at most u128)
        let k = np_lg_b;
        np_lg_slot(k, tlg_tip20_core_S_balance, a + 32);
        px_dfail(tok, k);
        return np_rev(E_SUPPLY_CAP);
    }
    if e != 0 {
        return NP_UNS;
    }
    return np_t20_ev(tok, np_t_transfer, from20, np_t20_evto(to20), 2, amount);
}

// _mint's checks and writes from T8 after validate_mint: total_supply (ts,
// loaded by validate_mint) seeds the cache; the module checks the overflow,
// loads supply_cap, writes total_supply and credits to. total_supply is a
// capped delta window (exec/tempo.tl px_ucheck): only added to here, its
// checks against the supply cap the module read.
var np_lg_mw: u64;       // 1: in np_lg_mint (total_supply written in its window)
var np_tsk: [u8; 32];    // the total_supply slot (pre-T8 mint's window)

fn np_lg_mint(tok: Tip20Addr, to20: u64, amount: u64, ts: u64) -> u64 {
    px_fee_amt(amount);
    np_lg_init(tok);
    let a = np_lg_args();
    lr_zero(a);
    np_lg_seed(tlg_tip20_core_S_total_supply, a, ts);
    np_lg_addr(a, to20);
    w_copy(a + 32, amount);
    np_lg_mw = 1;
    let e = tlg_tip20_core_mint(a);
    np_lg_mw = 0;
    let k = np_lg_b;
    np_slot(k, T20_TOTAL);
    let ci = 0;
    while ci < NP_LG_N && np_lg_c[ci] != tlg_tip20_core_S_supply_cap + 1 fuel 4 {
        ci = ci + 1;
    }
    if e == 0 && np_lg_err == NP_OK && ci < NP_LG_N {
        px_ucheck(tok, k, ts, amount, np_lg_row(ci) + 32);
    } else {
        px_ufail(tok, k);
    }
    if np_lg_err != NP_OK {
        return np_lg_err;
    }
    if e == tlg_tip20_core_E_UnderOverflow {
        return np_t20_ovf();
    }
    if e == tlg_tip20_core_E_SupplyCapExceeded {
        return np_rev(E_SUPPLY_CAP);
    }
    if e == LR_FAULT {
        let k = np_lg_b;
        np_lg_slot(k, tlg_tip20_core_S_balance, a);
        px_dfail(tok, k);
        return np_rev(E_SUPPLY_CAP);
    }
    if e != 0 {
        return NP_UNS;
    }
    return NP_OK;
}

// burn from T8 after its paused and ISSUER_ROLE checks: the module's burn
// (debit, then total_supply -= amount), then Transfer(sender, 0).
// total_supply is a delta window here (exec/tempo.tl px_dval): checked
// against the amount and written back less it, nothing else.
var np_lg_bw: u64;       // 1: in np_lg_burn (total_supply read and written in a delta window)

fn np_lg_burn(tok: Tip20Addr, sender20: u64, amount: u64) -> u64 {
    px_fee_amt(amount);
    np_lg_init(tok);
    let a = np_lg_args();
    np_lg_addr(a, sender20);
    w_copy(a + 32, amount);
    np_lg_bw = 1;
    let e = tlg_tip20_core_burn(a);
    np_lg_bw = 0;
    if e == LR_FAULT || np_lg_err != NP_OK {
        // total_supply (or the balance) below the amount, or out of gas: exact
        let k = np_lg_b;
        np_slot(k, T20_TOTAL);
        px_dfail(tok, k);
    }
    if np_lg_err != NP_OK {
        return np_lg_err;
    }
    if e == tlg_tip20_core_E_InsufficientBalance {
        let k = np_lg_b;
        np_lg_slot(k, tlg_tip20_core_S_balance, a);
        px_dfail(tok, k);
        return np_lg_insufficient(tok, np_lg_bv, amount);
    }
    if e == LR_FAULT {
        // total_supply below the burn (sum(balance) == total_supply holds on a valid chain)
        return np_lg_insufficient(tok, np_lg_bv, amount);
    }
    if e != 0 {
        return NP_UNS;
    }
    let z = np_tb(16);
    hd_zero(z, 32);
    return np_t20_ev(tok, np_t_transfer, sender20, z, 2, amount);
}

// ---- ops ---------------------------------------------------------------------

fn np_t20_transfer(tok: Tip20Addr, from20: u64, spender20: u64, to20: u64, amount: u64, memo32: u64, ret: u64) -> u64 {
    let r = np_t20_validate(tok, spender20, from20, to20, amount);
    if r != NP_OK {
        return r;
    }
    if gd_pend {
        r = np_t20_move(tok, from20, np_a_guard, amount);
        if r != NP_OK {
            return r;
        }
        r = gd_store(tok, amount, 0, memo32);
        if r != NP_OK {
            return r;
        }
        if ret {
            return np_ret_true();
        }
        np_out_len = 0;
        return NP_OK;
    }
    r = np_t20_move(tok, from20, np_t20_rto(to20), amount);
    if r != NP_OK {
        return r;
    }
    if memo32 != 0 {
        r = np_t20_ev_memo(tok, from20, to20, amount, memo32);
        if r != NP_OK {
            return r;
        }
    }
    r = np_t20_hop(tok, amount);
    if r != NP_OK {
        return r;
    }
    if ret {
        return np_ret_true();
    }
    np_out_len = 0;
    return NP_OK;
}

fn np_t20_approve(tok: Tip20Addr, owner20: u64, spender20: u64, amount: u64) -> u64 {
    let k = np_tb(11);
    np_allow_slot(k, owner20, spender20);
    let v = np_tb(12);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let old = np_tw(4);
    w_from_be(old, v, 0, 32);
    r = np_kc_approve(owner20, tok, old, amount);
    if r != NP_OK {
        return r;
    }
    w_to_be(v, 0, amount);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    r = np_t20_ev(tok, np_t_approval, owner20, spender20, 2, amount);
    if r != NP_OK {
        return r;
    }
    return np_ret_true();
}

fn np_t20_mint(tok: Tip20Addr, sender20: u64, to0: u64, amount: u64, memo32: u64) -> u64 {
    // validate_mint
    let r = np_t20_recipient(to0);
    if r != NP_OK {
        return r;
    }
    let to20 = np_t20_rto(to0);
    r = np_t20_role(tok, sender20, np_r_issuer);
    if r != NP_OK {
        return r;
    }
    let k = np_tb(13);
    let v = np_tb(14);
    np_slot(k, T20_TOTAL);
    let pf = px_fee;
    px_fee = 2;                  // a capped delta window (np_lg_mint, below before T8)
    r = np_sload(tok, k, v);
    px_fee = pf;
    if r != NP_OK {
        return r;
    }
    let ts = np_tw(5);
    w_from_be(ts, v, 0, 32);
    if gas_tempo >= Fork.T3 {
        r = np_t20_paused(tok);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(E_PAUSED);
        }
        r = np_t20_valid_to(to20);
        if r != NP_OK {
            return r;
        }
    }
    r = tlg_tip403_registry_do_token_policy_id(tok);
    if r != NP_OK {
        return r;
    }
    r = tlg_tip403_registry_do_is_authorized_as(tlg_tip403_registry_rd_view_out, to20, np_auth_role(NP_ROLE_MINT));
    if r != NP_OK {
        return r;
    }
    if tlg_tip403_registry_rd_auth_out == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    r = np_t20_inbound(tok, sender20, to20);
    if r != NP_OK {
        return r;
    }
    // a blocked mint goes to the guard: Transfer(0, guard), Mint(guard), TransferBlocked
    let blk = gd_pend;
    let mto = to20;
    let mmemo = memo32;
    if blk {
        mto = np_a_guard;
        mmemo = 0;
    }
    // _mint
    if gas_tempo >= Fork.T8 {
        r = np_lg_mint(tok, mto, amount, ts);
        if r != NP_OK {
            return r;
        }
    } else {
    let tk = bufaddr(np_tsk);
    np_slot(tk, T20_TOTAL);
    let ns = np_tw(6);
    w_add(ns, ts, amount);
    if w_lt(ns, ts) {
        px_ufail(tok, tk);
        return np_t20_ovf();
    }
    let cv = np_tb(15);
    np_slot(k, T20_CAP);
    r = np_sload(tok, k, cv);
    if r != NP_OK {
        px_ufail(tok, tk);
        return r;
    }
    let cw = np_tw(7);
    w_from_be(cw, cv, 0, 32);
    if w_gt(ns, cw) {
        px_ufail(tok, tk);
        return np_rev(E_SUPPLY_CAP);
    }
    r = np_t20_rewards_mint(tok, mto, amount);
    if r != NP_OK {
        px_ufail(tok, tk);
        return r;
    }
    np_slot(k, T20_TOTAL);
    w_to_be(v, 0, ns);
    px_fee = 2;
    r = np_sstore(tok, k, v);
    px_fee = pf;
    if r != NP_OK {
        px_ufail(tok, tk);
        return r;
    }
    px_ucheck(tok, tk, ts, amount, cw);
    r = np_t20_credit(tok, mto, amount);
    if r != NP_OK {
        return r;
    }
    }
    let z = np_tb(16);
    hd_zero(z, 32);
    r = np_t20_ev(tok, np_t_transfer, z, np_t20_evto(mto), 2, amount);
    if r != NP_OK {
        return r;
    }
    if mmemo != 0 {
        r = np_t20_ev_memo(tok, z, to0, amount, mmemo);
        if r != NP_OK {
            return r;
        }
    }
    let mev = to0;
    if blk {
        mev = np_a_guard;
    }
    r = np_t20_ev(tok, np_t_mint, mev, 0, 1, amount);
    if r != NP_OK {
        return r;
    }
    if blk == 0 {
        r = np_t20_hop(tok, amount);
        if r != NP_OK {
            return r;
        }
    }
    if blk {
        r = gd_store(tok, amount, 1, memo32);
        if r != NP_OK {
            return r;
        }
    }
    np_out_len = 0;
    return NP_OK;
}

fn np_t20_burn(tok: Tip20Addr, sender20: u64, amount: u64, memo32: u64) -> u64 {
    let r = NP_OK;
    if gas_tempo >= Fork.T3 {
        r = np_t20_paused(tok);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(E_PAUSED);
        }
    }
    r = np_t20_role(tok, sender20, np_r_issuer);
    if r != NP_OK {
        return r;
    }
    let z = np_tb(16);
    hd_zero(z, 32);
    if gas_tempo >= Fork.T8 {
        r = np_lg_burn(tok, sender20, amount);
        if r != NP_OK {
            return r;
        }
        return np_t20_burn_evs(tok, sender20, amount, memo32);
    }
    r = np_t20_move(tok, sender20, z, amount);
    if r != NP_OK {
        return r;
    }
    let k = np_tb(13);
    let v = np_tb(14);
    np_slot(k, T20_TOTAL);
    r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let ts = np_tw(5);
    w_from_be(ts, v, 0, 32);
    if w_lt(ts, amount) {
        np_rev(E_INSUFFICIENT_BALANCE);
        let npo1 = np_o();
        hd_copy(npo1 + 4, v, 32);
        w_to_be(npo1, 36, amount);
        hd_zero(npo1 + 68, 12);
        hd_copy(npo1 + 80, tok, 20);
        np_out_len = 100;
        return NP_REV;
    }
    w_sub(ts, ts, amount);
    w_to_be(v, 0, ts);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    return np_t20_burn_evs(tok, sender20, amount, memo32);
}

// burn's TransferWithMemo (with a memo) and Burn events.
fn np_t20_burn_evs(tok: Tip20Addr, sender20: u64, amount: u64, memo32: u64) -> u64 {
    let z = np_tb(16);
    hd_zero(z, 32);
    if memo32 != 0 {
        let r = np_t20_ev_memo(tok, sender20, z, amount, memo32);
        if r != NP_OK {
            return r;
        }
    }
    let r2 = np_t20_ev(tok, np_t_burn, sender20, 0, 1, amount);
    if r2 != NP_OK {
        return r2;
    }
    np_out_len = 0;
    return NP_OK;
}

// A view of one plain slot, returned as the whole word.
fn np_t20_view_slot(tok: Tip20Addr, s: u64) -> u64 {
    let k = np_tb(17);
    let v = np_tb(18);
    np_slot(k, s);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    return np_ret32(v);
}

// ---- string fields (storage/types/bytes_like.rs load_bytes_like) ----------

const NP_STR_MAX = 16777088;             // NP_OUTCAP - 128: longest string read
const NP_STR_MAXW = 524284;              // its data words
var np_sl: u64;                           // length of the last np_t20_load_str
var np_ls: u64;                           // its scratch: key, value, 2 words, 1 chunk
var np_sbuf: u64;                         // NP_OUTCAP bytes for a whole string

// load_bytes_like of the string at slot s of tok: the base SLOAD, then for a
// long string ceil(len / 32) chunk SLOADs at keccak(slot) + i (each metered,
// whatever the caller keeps). The first cap bytes (cap a multiple of 32, or
// at least len) land at dst; the length goes to np_sl. A long length past
// u32::MAX reverts Panic(0x11) (calc_string_length); one past NP_STR_MAX
// (storing it takes 500k SSTOREs) is metered without being kept, which
// runs out of gas first. Not reachable on a valid chain, so NP_UNS: a
// short length past 31 (tampered state, Rust's Fatal) and more than
// NP_STR_MAXW chunk reads (52M gas at 100 each).
@once fn np_t20_load_str(tok: Tip20Addr, s: u64, dst: u64, cap: u64) -> u64 {
    if np_ls == 0 {
        np_ls = nd_alloc(32 * 5);
    }
    let k = np_ls;
    let v = np_ls + 32;
    np_slot(k, s);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let last = load8(v + 31);
    if (last & 1) == 0 {
        let sn = last / 2;
        if sn > 31 {
            return np_uns(13);           // unreachable: tampered state only (Rust: Fatal)
        }
        np_sl = sn;
        if sn > cap {
            sn = cap;
        }
        hd_copy(dst, v, sn);
        return NP_OK;
    }
    let lw = np_ls + 64;
    w_from_be(lw, v, 0, 32);
    if w_fits64(lw) == 0 || wsub(w_low64(lw), 1) / 2 > 0xffffffff {
        return np_t20_ovf();
    }
    let n = wsub(w_low64(lw), 1) / 2;
    if n > NP_STR_MAX {
        cap = 0;                             // metered until out of gas, kept nowhere
    }
    let bw = np_ls + 96;
    keccak256(k, 32, v);
    w_from_be(bw, v, 0, 32);
    let one = np_ls + 64;
    w_set64(one, 1);
    let words = (n + 31) / 32;
    let lim = words;
    if lim > NP_STR_MAXW {
        lim = NP_STR_MAXW;
    }
    let i = 0;
    while i < lim fuel NP_STR_MAXW {
        w_to_be(k, 0, bw);
        let at = v;
        if 32 * i < cap {
            at = dst + 32 * i;
        }
        r = np_sload(tok, k, at);
        if r != NP_OK {
            return r;
        }
        w_add(bw, bw, one);
        i = i + 1;
    }
    if words > lim {
        return np_uns(14);                   // unreachable: more than 52M gas of SLOADs
    }
    np_sl = n;
    return NP_OK;
}

// A string field (Solidity short / long string layout), ABI-encoded.
fn np_t20_view_string(tok: Tip20Addr, s: u64) -> u64 {
    let npo1 = np_o();
    hd_zero(npo1, 64);
    store8(npo1 + 31, 32);
    let r = np_t20_load_str(tok, s, npo1 + 64, NP_OUTCAP - 64);
    if r != NP_OK {
        return r;
    }
    let n = np_sl;
    hd_put64be(npo1 + 56, n);
    let w = (n + 31) / 32 * 32;
    hd_zero(npo1 + 64 + n, w - n);
    np_out_len = 64 + w;
    return NP_OK;
}

// Calldata shorter than the call's static arguments, or a call whose
// decode failed (np_abi_ok, pc_abi.tl): alloy's decode fails -> empty revert.
fn np_need(n: u64, nargs: u64) -> u64 {
    return np_abi_bad == 0 && n >= 4 + 32 * nargs;
}

@total fn np_t20_opi(sel: u64) -> u64 {
    if sel == 0xa9059cbb { return 0; }
    if sel == 0x23b872dd { return 1; }
    if sel == 0x95777d59 { return 2; }
    if sel == 0x929c2539 { return 3; }
    if sel == 0x095ea7b3 { return 4; }
    if sel == 0x40c10f19 { return 5; }
    if sel == 0xe44f0b12 { return 6; }
    if sel == 0x42966c68 { return 7; }
    if sel == 0x38f23b0b { return 8; }
    if sel == 0x70a08231 { return 9; }
    if sel == 0xdd62ed3e { return 10; }
    if sel == 0x18160ddd { return 11; }
    if sel == 0x8f770ad0 { return 12; }
    if sel == 0x5c975abb { return 13; }
    if sel == 0x9c4bad29 { return 14; }
    if sel == 0x313ce567 { return 15; }
    if sel == 0x06fdde03 { return 16; }
    if sel == 0x95d89b41 { return 17; }
    if sel == 0xe5a6b10f { return 18; }
    if sel == 0x217a4b70 { return 19; }
    if sel == 0x7d0819b7 { return 20; }
    if sel == 0x7ecebe00 { return 21; }
    if sel == 0xac4ab3fb { return 22; }
    if sel == 0x248a9ca3 { return 23; }
    if sel == 0x2f2ff15d { return 24; }
    if sel == 0xd547741f { return 25; }
    if sel == 0x8bb9c5bf { return 26; }
    if sel == 0x1e4e0091 { return 27; }
    if sel == 0xfd5e9420 { return 28; }
    if sel == 0xb6a3f59a { return 29; }
    if sel == 0x8456cb59 { return 30; }
    if sel == 0x3f4ba83a { return 31; }
    if sel == 0xec0cf3dc { return 32; }
    if sel == 0x389ed267 { return 33; }
    if sel == 0x309756fb { return 34; }
    if sel == 0x82aefa24 { return 35; }
    if sel == 0x32ad9be8 { return 36; }
    if sel == 0xc6990381 { return 37; }
    if sel == 0x9803f216 { return 38; }
    if sel == 0x6bb38b28 { return 39; }
    if sel == 0xc30ff6df { return 40; }
    if sel == 0x4593223f { return 41; }
    if sel == 0x638bc4a3 { return 42; }
    if sel == 0xd505accf { return 43; }
    if sel == 0x3644e515 { return 44; }
    if sel == 0x940a4e45 { return 45; }
    if sel == 0xe521136f { return 46; }
    if sel == 0x372500ab { return 47; }
    if sel == 0x8ef39dce { return 48; }
    if sel == 0x726ce324 { return 49; }
    if sel == 0x360b8ed9 { return 50; }
    if sel == 0xf6ed2017 { return 51; }
    return 63;
}

// The fork an op's selector is dispatched from (dispatch.rs #[schedule(since
// = ..)]); before it the selector is unknown. 0: every fork.
@total fn np_t20_since(op: u64) -> u64 {
    if op == 21 || op == 43 || op == 44 { return Fork.T2; }
    if op == 39 || op == 40 { return Fork.T5; }
    if op == 37 || op == 38 { return Fork.T12; }
    return 0;
}

// UnknownFunctionSelector(bytes4 selector) (dispatch.rs unknown_selector_result).
fn np_unknown_sel(sel: u64) -> u64 {
    np_rev(0xaa4bc69a);
    let npo1 = np_o();
    hd_zero(npo1 + 4, 32);
    store8(npo1 + 4, (sel >> 24) & 255);
    store8(npo1 + 5, (sel >> 16) & 255);
    store8(npo1 + 6, (sel >> 8) & 255);
    store8(npo1 + 7, sel & 255);
    np_out_len = 36;
    return NP_REV;
}

fn np_tip20(tok: Tip20Addr, caller20: u64, inp: u64, n: u64) -> u64 {
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    r = np_acct_code(tok);
    if r != NP_OK {
        // tip20/dispatch.rs: before T4 a failed is_initialized (too little
        // gas for the account read) counts as an uninitialized token: a
        // revert that keeps the rest of the gas, not a halt
        if r == NP_OOG && gas_tempo < Fork.T4 {
            return np_rev(E_UNINITIALIZED);
        }
        return r;
    }
    if np_flag == 0 {
        return np_rev(E_UNINITIALIZED);
    }
    if n < 4 {
        if gas_tempo >= Fork.T1 {
            return np_rev_empty();
        }
        return NP_OOG;
    }
    let sel = np_be(inp, 4);
    let op = np_t20_opi(sel);
    np_t20_ops[op] = wadd(np_t20_ops[op], 1);
    if op == 63 || gas_tempo < np_t20_since(op) {
        return np_unknown_sel(sel);
    }
    if np_abi_ok(PA_TIP20, inp, n) == 0 {
        return np_rev_empty();
    }
    let am = np_tw(11);
    if op == 0 || op == 2 {
        // transfer(to, amount) / transferWithMemo(to, amount, memo)
        let na = 2 + (op == 2);
        if np_need(n, na) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 1), 0, 32);
        let memo = 0;
        if op == 2 {
            memo = np_arg(inp, 2);
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_transfer(tok, caller20, 0, np_arg_addr(inp, 0), am, memo, op == 0);
    }
    if op == 1 || op == 3 {
        // transferFrom(from, to, amount) / transferFromWithMemo(from, to, amount, memo)
        let nb = 3 + (op == 3);
        if np_need(n, nb) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 2), 0, 32);
        let memo2 = 0;
        if op == 3 {
            memo2 = np_arg(inp, 3);
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_transfer(tok, np_arg_addr(inp, 0), caller20, np_arg_addr(inp, 1), am, memo2, 1);
    }
    if op == 4 {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 1), 0, 32);
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_approve(tok, caller20, np_arg_addr(inp, 0), am);
    }
    if op == 5 || op == 6 {
        let nc = 2 + (op == 6);
        if np_need(n, nc) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 1), 0, 32);
        let memo3 = 0;
        if op == 6 {
            memo3 = np_arg(inp, 2);
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_mint(tok, caller20, np_arg_addr(inp, 0), am, memo3);
    }
    if op == 7 || op == 8 {
        let nd = 1 + (op == 8);
        if np_need(n, nd) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 0), 0, 32);
        let memo4 = 0;
        if op == 8 {
            memo4 = np_arg(inp, 1);
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_burn(tok, caller20, am, memo4);
    }
    let k = np_tb(20);
    let v = np_tb(21);
    if op == 9 {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        np_bal_slot(k, np_arg_addr(inp, 0));
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if op == 10 {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        np_allow_slot(k, np_arg_addr(inp, 0), np_arg_addr(inp, 1));
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if op == 11 {
        return np_t20_view_slot(tok, T20_TOTAL);
    }
    if op == 12 {
        return np_t20_view_slot(tok, T20_CAP);
    }
    if op == 13 {
        np_slot(k, T20_PAUSED);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret64(load8(v + 31) != 0);
    }
    if op == 14 {
        r = tlg_tip403_registry_do_token_policy_id(tok);
        if r != NP_OK {
            return r;
        }
        return np_ret64(tlg_tip403_registry_rd_view_out);
    }
    if op == 15 {
        return np_ret64(6);
    }
    if op == 16 {
        return np_t20_view_string(tok, 2);
    }
    if op == 17 {
        return np_t20_view_string(tok, 3);
    }
    if op == 18 {
        return np_t20_view_string(tok, 4);
    }
    if op == 19 {
        np_slot(k, 6);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(v + 12);
    }
    if op == 20 {
        np_slot(k, 7);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(v + 12);
    }
    if op == 21 {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        hd_map(k, np_arg_addr(inp, 0), 20, T20_NONCES);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if op == 22 {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let k1 = np_tb(22);
        hd_map(k1, np_arg_addr(inp, 0), 20, T20_ROLES);
        hd_map2(k, np_arg(inp, 1), 32, k1);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret64(load8(v + 31) != 0);
    }
    if op == 23 {
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        hd_map(k, np_arg(inp, 0), 32, T20_ROLE_ADMINS);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if op >= 24 && op <= 27 {
        return np_t20_roles(tok, caller20, op, inp, n);
    }
    if op == 28 {
        // changeTransferPolicyId(uint64): before T11 alloy keeps the low 8 bytes
        if np_need(n, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0), 24) == 0) {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_policy(tok, caller20, np_be(wadd(np_arg(inp, 0), 24), 8));
    }
    if op == 29 {
        // setSupplyCap(uint256)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_cap(tok, caller20, np_arg(inp, 0));
    }
    if op == 30 || op == 31 {
        // pause() / unpause()
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_paused(tok, caller20, op == 30);
    }
    if op == 32 || op == 38 {
        // burnBlocked(from, amount) / burnAt(from, amount)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 1), 0, 32);
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        if op == 38 {
            return np_t20_burn_at(tok, caller20, np_arg_addr(inp, 0), am);
        }
        return np_t20_burn_blocked(tok, caller20, np_arg_addr(inp, 0), am);
    }
    if op >= 33 && op <= 37 {
        // PAUSE_ROLE() UNPAUSE_ROLE() ISSUER_ROLE() BURN_BLOCKED_ROLE() BURN_AT_ROLE()
        np_t20_role_consts();
        if op == 33 { return np_ret32(np_t_prole); }
        if op == 34 { return np_ret32(np_t_urole); }
        if op == 35 { return np_ret32(np_r_issuer); }
        if op == 36 { return np_ret32(np_r_bblocked); }
        return np_ret32(np_r_burnat);
    }
    if op == 39 {
        return np_t20_view_string(tok, 5);   // logoURI()
    }
    if op == 40 {
        // setLogoURI(string)
        tf_init();
        let sc = 0;
        if np_need(n, 1) == 1 {
            sc = tf_str(inp, n, 0);
        }
        if sc == 0 {
            return np_rev_empty();           // decode error
        }
        if sc == 2 {
            return np_uns(19);               // unreachable: pc_abi.tl rejects these first, or past TF_MAXL (tf_str)
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_logo(tok, caller20, tf_sp, tf_sl);
    }
    if op == 41 {
        // setNextQuoteToken(address)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_next_quote(tok, caller20, np_arg_addr(inp, 0));
    }
    if op == 42 || op == 47 {
        // completeQuoteTokenUpdate() / claimRewards()
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        if op == 42 {
            return np_t20_complete_quote(tok, caller20);
        }
        return np_t20_claim(tok, caller20);
    }
    if op == 43 {
        // permit(owner, spender, value, deadline, uint8 v, r, s): before T11
        // v is the word's low byte
        if np_need(n, 7) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 4), 31) == 0) {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_permit(tok, inp);
    }
    if op == 44 {
        r = np_t20_domain(tok, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if op == 45 {
        // distributeReward(uint256)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        w_from_be(am, np_arg(inp, 0), 0, 32);
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_distribute(tok, caller20, am);
    }
    if op == 46 {
        // setRewardRecipient(address)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return np_t20_set_rr(tok, caller20, np_arg_addr(inp, 0));
    }
    if op == 48 {
        return np_t20_view_opted(tok);
    }
    if op == 49 {
        return np_t20_view_slot(tok, T20_GRPT);
    }
    if op == 50 || op == 51 {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        if op == 50 {
            return np_t20_view_uri(tok, np_arg_addr(inp, 0));
        }
        return np_t20_view_pending(tok, np_arg_addr(inp, 0));
    }
    return np_uns(2);                        // unreachable: every ITIP20 selector has a branch above
}


// ---- pre-T8 rewards (rewards.rs update_rewards / handle_rewards_on_*) ------
// user_reward_info 17: { reward_recipient (+0), reward_per_token (+1),
// reward_balance (+2) }, global_reward_per_token 15, opted_in_supply 16.

const T20_GRPT = 15;
const T20_OPTED = 16;
const T20_URI = 17;

var np_deleg: u64;          // 32 bytes: the delegate update_rewards returned

// k32 = base32 + i.
@total fn np_slot_add(k32: u64, base32: u64, i: u64) -> u64 {
    let w = np_tw(12);
    w_from_be(w, base32, 0, 32);
    let a = np_tw(13);
    w_set64(a, i);
    w_add(w, w, a);
    w_to_be(k32, 0, w);
    return 0;
}

// update_rewards(holder): delegate (20 bytes) into out20.
fn np_t20_update(tok: Tip20Addr, holder20: u64, out20: u64) -> u64 {
    let base = np_tb(23);
    hd_map(base, holder20, 20, T20_URI);
    let k = np_tb(24);
    let rr = np_tb(25);
    let rpt = np_tb(26);
    let rb = np_tb(27);
    let r = np_sload(tok, base, rr);
    if r != NP_OK { return r; }
    np_slot_add(k, base, 1);
    r = np_sload(tok, k, rpt);
    if r != NP_OK { return r; }
    np_slot_add(k, base, 2);
    r = np_sload(tok, k, rb);
    if r != NP_OK { return r; }
    hd_copy(out20, rr + 12, 20);
    let g = np_tb(28);
    np_slot(k, T20_GRPT);
    r = np_sload(tok, k, g);
    if r != NP_OK { return r; }
    let gw = np_tw(14);
    w_from_be(gw, g, 0, 32);
    let uw = np_tw(15);
    w_from_be(uw, rpt, 0, 32);
    if w_lt(gw, uw) {
        return np_t20_ovf();
    }
    let dw = np_tw(16);
    w_sub(dw, gw, uw);
    if w_is_zero(dw) {
        return NP_OK;
    }
    if hd_iszero(out20, 20) == 0 {
        let bk = np_tb(29);
        np_bal_slot(bk, holder20);
        let bv = np_tb(30);
        r = np_sload(tok, bk, bv);
        if r != NP_OK { return r; }
        let bw = np_tw(17);
        w_from_be(bw, bv, 0, 32);
        // reward = balance * delta / 1e18, checked
        if w_is_zero(bw) == 0 && w_is_zero(dw) == 0 {
            let q = np_tw(18);
            w_mul(q, bw, dw);
            let back = np_tw(19);
            w_div(back, q, dw);
            if w_eq(back, bw) == 0 {
                return np_t20_ovf();
            }
            w_copy(bw, q);
        } else {
            w_zero(bw);
        }
        let pw = np_tw(20);
        w_set64(pw, 1000000000000000000);
        w_div(bw, bw, pw);
        if hd_eq(out20, holder20, 20) {
            let rw = np_tw(21);
            w_from_be(rw, rb, 0, 32);
            let s2 = np_tw(22);
            w_add(s2, rw, bw);
            if w_lt(s2, rw) {
                return np_t20_ovf();
            }
            w_to_be(rb, 0, s2);
        } else {
            let db = np_tb(31);
            hd_map(db, out20, 20, T20_URI);
            let dv = np_tb(29);
            let dk = np_tb(30);
            // read the delegate's struct (3 slots), write it back
            let d0 = np_pb(16);
            let d1 = np_pb(17);
            let d2 = np_pb(18);
            r = np_sload(tok, db, d0);
            if r != NP_OK { return r; }
            np_slot_add(dk, db, 1);
            r = np_sload(tok, dk, d1);
            if r != NP_OK { return r; }
            np_slot_add(dk, db, 2);
            r = np_sload(tok, dk, d2);
            if r != NP_OK { return r; }
            let rw2 = np_tw(21);
            w_from_be(rw2, d2, 0, 32);
            let s3 = np_tw(22);
            w_add(s3, rw2, bw);
            if w_lt(s3, rw2) {
                return np_t20_ovf();
            }
            w_to_be(d2, 0, s3);
            r = np_group_load(tok, db);
            if r != NP_OK { return r; }
            r = np_sstore(tok, db, d0);
            if r != NP_OK { return r; }
            np_slot_add(dk, db, 1);
            r = np_sstore(tok, dk, d1);
            if r != NP_OK { return r; }
            np_slot_add(dk, db, 2);
            r = np_sstore(tok, dk, d2);
            if r != NP_OK { return r; }
            hd_copy(dv, dv, 0);
        }
    }
    hd_copy(rpt, g, 32);
    r = np_group_load(tok, base);
    if r != NP_OK { return r; }
    r = np_sstore(tok, base, rr);
    if r != NP_OK { return r; }
    np_slot_add(k, base, 1);
    r = np_sstore(tok, k, rpt);
    if r != NP_OK { return r; }
    np_slot_add(k, base, 2);
    return np_sstore(tok, k, rb);
}

// opted_in_supply += amount (add = 1) or -= amount, u128 checked.
fn np_t20_opted(tok: Tip20Addr, amount: u64, add: u64) -> u64 {
    let k = np_tb(24);
    let v = np_tb(25);
    np_slot(k, T20_OPTED);
    let r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    let w = np_tw(23);
    w_zero(w);
    w_from_be(w, v, 16, 16);
    let n = np_tw(24);
    if add == 1 {
        w_add(n, w, amount);
        if w_lt(n, w) { return np_t20_ovf(); }
    } else {
        if w_lt(w, amount) { return np_t20_ovf(); }
        w_sub(n, w, amount);
    }
    let t = np_tb(26);
    w_to_be(t, 0, n);
    if hd_iszero(t, 16) == 0 {
        return np_t20_ovf();
    }
    return np_sstore(tok, k, t);
}

// handle_rewards_on_transfer(from, to, amount), pre-T8.
fn np_t20_rewards_xfer(tok: Tip20Addr, from20: u64, to20: u64, amount: u64) -> u64 {
    let fd = np_pb(19);
    let td = np_pb(20);
    let r = np_t20_update(tok, from20, fd);
    if r != NP_OK { return r; }
    r = np_t20_update(tok, to20, td);
    if r != NP_OK { return r; }
    if hd_iszero(fd, 20) == 0 {
        if hd_iszero(td, 20) {
            return np_t20_opted(tok, amount, 0);
        }
        return NP_OK;
    }
    if hd_iszero(td, 20) == 0 {
        return np_t20_opted(tok, amount, 1);
    }
    return NP_OK;
}

// handle_rewards_on_mint(to, amount), pre-T8.
fn np_t20_rewards_mint(tok: Tip20Addr, to20: u64, amount: u64) -> u64 {
    let td = np_pb(20);
    let r = np_t20_update(tok, to20, td);
    if r != NP_OK { return r; }
    if hd_iszero(td, 20) == 0 {
        return np_t20_opted(tok, amount, 1);
    }
    return NP_OK;
}

// _transfer before T8: read-compare, rewards, write, credit, event.
fn np_t20_move_pre_t8(tok: Tip20Addr, from20: u64, to20: u64, amount: u64) -> u64 {
    let k = np_tb(7);
    np_bal_slot(k, from20);
    let v = np_tb(8);
    let r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    let bw = np_tw(1);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, amount) {
        np_rev(E_INSUFFICIENT_BALANCE);
        let npo1 = np_o();
        hd_copy(npo1 + 4, v, 32);
        w_to_be(npo1, 36, amount);
        hd_zero(npo1 + 68, 12);
        hd_copy(npo1 + 80, tok, 20);
        np_out_len = 100;
        return NP_REV;
    }
    r = np_t20_rewards_xfer(tok, from20, to20, amount);
    if r != NP_OK { return r; }
    w_from_be(bw, v, 0, 32);
    w_sub(bw, bw, amount);
    let nv = np_tb(22);
    w_to_be(nv, 0, bw);
    np_bal_slot(k, from20);
    r = np_sstore(tok, k, nv);
    if r != NP_OK { return r; }
    if hd_iszero(to20, 20) == 0 {
        r = np_t20_credit(tok, to20, amount);
        if r != NP_OK { return r; }
    }
    return np_t20_ev(tok, np_t_transfer, from20, np_t20_evto(to20), 2, amount);
}


// ---- roles (tip20/roles.rs grant_role, revoke_role, renounce_role,
// set_role_admin) ---------------------------------------------------------------

var np_t_rmu: u64;       // RoleMembershipUpdated(role, account, sender indexed, hasRole)
var np_t_rau: u64;       // RoleAdminUpdated(role, newAdminRole, sender indexed)

// np_t_rmu and the constants made with it, on first use.
@once fn np_t_rmu_once() -> u64 {
    if np_t_rmu == 0 {
        np_t_rmu = np_c32(0x4811f35680ba814b, 0xed6b0b926a2949c8, 0xa1000f4f2443cfe9, 0x978745d46a251aec);
        
    }
    return 0;
}

// roles[acct][role32] = has (bool), then RoleMembershipUpdated.
fn np_t20_set_role(tok: Tip20Addr, acct20: u64, role32: u64, sender20: u64, has: u64) -> u64 {
    let k1 = np_tb(2);
    hd_map(k1, acct20, 20, T20_ROLES);
    let k2 = np_tb(3);
    hd_map2(k2, role32, 32, k1);
    let v = np_tb(4);
    np_u64_32(v, has);
    let r = np_sstore(tok, k2, v);
    if r != NP_OK {
        return r;
    }
    np_t_rmu_once();
    let tp = np_ev;
    hd_copy(tp, np_t_rmu, 32);
    hd_copy(tp + 32, role32, 32);
    hd_zero(tp + 64, 64);
    hd_copy(tp + 76, acct20, 20);
    hd_copy(tp + 108, sender20, 20);
    np_u64_32(np_evd, has);
    np_out_len = 0;
    return np_emit(tok, 4, tp, np_evd, 32);
}

// op 24 grantRole, 25 revokeRole, 26 renounceRole, 27 setRoleAdmin.
// changeTransferPolicyId (tip20/mod.rs change_transfer_policy_id): the
// caller holds DEFAULT_ADMIN_ROLE; the policy exists (built-in 0 and 1, or
// below TIP-403's policy_id_counter), else InvalidTransferPolicyId; T9+ the
// registry's token_transfer_policies[token] = { pid, is_set }, before T9 the
// token's slot 7 offset 20 (read-modify-write); TransferPolicyUpdate(updater
// indexed, newPolicyId indexed). Mainnet block 2354501 is the first.
const E_INVALID_POLICY = 0x7b94a16b;
var np_t_tpu: u64;

// np_t_tpu and the constants made with it, on first use.
@once fn np_t_tpu_once() -> u64 {
    if np_t_tpu == 0 {
        np_t_tpu = np_c32(0xa870ab07b4f8e8e9, 0x2e8876245ea0ec66, 0x6bc09ccf6814a1fb, 0x6a8e6984b1932cce);
        
    }
    return 0;
}

fn np_t20_set_policy(tok: Tip20Addr, caller20: u64, pid: u64) -> u64 {
    let z = np_tb(5);
    hd_zero(z, 32);
    let r = np_t20_role(tok, caller20, z);
    if r != NP_OK {
        return r;
    }
    if pid >= 2 {
        r = tlg_tip403_registry_do_get_policy_id_counter();
        if r != NP_OK {
            return r;
        }
        if pid >= tlg_tip403_registry_rd_view_out {
            return np_rev(E_INVALID_POLICY);
        }
    }
    let k = np_tb(6);
    let v = np_tb(7);
    if gas_tempo >= Fork.T9 {
        hd_map(k, tok, 20, 4);
        np_u64_32(v, pid);
        store8(v + 23, 1);
        r = np_sstore(np_a_403, k, v);
    } else {
        np_u64_32(k, 7);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        let w = np_tb(8);
        np_u64_32(w, pid);
        hd_copy(v + 4, w + 24, 8);
        r = np_sstore(tok, k, v);
    }
    if r != NP_OK {
        return r;
    }
    np_t_tpu_once();
    let tp = np_ev;
    hd_copy(tp, np_t_tpu, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    np_u64_32(tp + 64, pid);
    np_out_len = 0;
    return np_emit(tok, 3, tp, np_evd, 0);
}

// setSupplyCap (tip20/mod.rs set_supply_cap): DEFAULT_ADMIN_ROLE; a cap
// below total_supply is InvalidSupplyCap, above u128 max SupplyCapExceeded;
// supply_cap 13 written; SupplyCapUpdate(updater indexed, cap indexed).
// Mainnet block 2357271 is the first.
const E_INVALID_CAP = 0xc0d76d92;
var np_t_scu: u64;
var np_t_psu: u64;
var np_t_prole: u64;
var np_t_urole: u64;

// np_t_scu and the constants made with it, on first use.
@once fn np_t_scu_once() -> u64 {
    if np_t_scu == 0 {
        np_t_scu = np_c32(0x6d7e6630766134be, 0x7e051b11b8882e6f, 0x47926ddd2fd1268b, 0xebd168c30f055c4f);
        
    }
    return 0;
}

fn np_t20_set_cap(tok: Tip20Addr, caller20: u64, cap32: u64) -> u64 {
    let z = np_tb(5);
    hd_zero(z, 32);
    let r = np_t20_role(tok, caller20, z);
    if r != NP_OK {
        return r;
    }
    let k = np_tb(6);
    let v = np_tb(7);
    np_slot(k, T20_TOTAL);
    r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let tw = np_tw(11);
    w_from_be(tw, v, 0, 32);
    let cw = np_tw(12);
    w_from_be(cw, cap32, 0, 32);
    if w_lt(cw, tw) {
        return np_rev(E_INVALID_CAP);
    }
    if hd_iszero(cap32, 16) == 0 {
        return np_rev(E_SUPPLY_CAP);
    }
    np_slot(k, T20_CAP);
    hd_copy(v, cap32, 32);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    np_t_scu_once();
    let tp = np_ev;
    hd_copy(tp, np_t_scu, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 64, cap32, 32);
    np_out_len = 0;
    return np_emit(tok, 3, tp, np_evd, 0);
}

// pause / unpause (tip20/mod.rs): PAUSE_ROLE / UNPAUSE_ROLE; paused 12
// written; PauseStateUpdate(updater indexed, bool isPaused).
var np_r_bblocked: u64;  // BURN_BLOCKED_ROLE
var np_r_burnat: u64;    // BURN_AT_ROLE

// The role and event constants, made once.
@once fn np_t20_role_consts() -> u64 {
    if np_t_psu == 0 {
        np_t_psu = np_c32(0xf79595a776ff7135, 0x6be9e7ff196226a1, 0x6d0f4d637ff39031, 0x256c0eafd7af6b5e);
        np_t_prole = np_c32(0x139c2898040ef169, 0x10dc9f44dc697df7, 0x9363da767d8bc92f, 0x2e310312b816e46d);
        np_t_urole = np_c32(0x265b220c5a8891ef, 0xdd9e1b1b7fa72f25, 0x7bd5169f8d87e319, 0xcf3dad6ff52b94ae);
        np_r_bblocked = np_c32(0x7408fdc0d31c7bcb, 0x349eab611f5d1168, 0xacd4303574993f8c, 0xdc98b1cd18c41cae);
        np_r_burnat = np_c32(0x39f6ee57cf2acaf8, 0xeab1056c2dcc3068, 0xf1f3d6a61e4777cf, 0x2bfdad7b1df90a27);
    }
    return 0;
}

fn np_t20_set_paused(tok: Tip20Addr, caller20: u64, on: u64) -> u64 {
    np_t20_role_consts();
    let role = np_t_urole;
    if on == 1 {
        role = np_t_prole;
    }
    let r = np_t20_role(tok, caller20, role);
    if r != NP_OK {
        return r;
    }
    let k = np_tb(6);
    let v = np_tb(7);
    np_slot(k, T20_PAUSED);
    np_u64_32(v, on);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let tp = np_ev;
    hd_copy(tp, np_t_psu, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    np_u64_32(np_evd, on);
    np_out_len = 0;
    return np_emit(tok, 2, tp, np_evd, 32);
}

// np_t_rau and the constants made with it, on first use.
@once fn np_t_rau_once() -> u64 {
    if np_t_rau == 0 {
        np_t_rau = np_c32(0x70d85637458e639f, 0x63e6106179309ead, 0xde21dacce320d954, 0x9168d49d0a9d6982);
        
    }
    return 0;
}

fn np_t20_roles(tok: Tip20Addr, caller20: u64, op: u64, inp: u64, n: u64) -> u64 {
    let na = 2;
    if op == 26 {
        na = 1;
    }
    if np_need(n, na) == 0 {
        return np_rev_empty();
    }
    if (op == 24 || op == 25) && np_arg_addr_ok(inp, 1) == 0 {
        return np_rev_empty();
    }
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    let role = np_tb(23);
    hd_copy(role, np_arg(inp, 0), 32);
    if op == 26 {
        r = np_t20_role(tok, caller20, role);
        if r != NP_OK {
            return r;
        }
        return np_t20_set_role(tok, caller20, role, caller20, 0);
    }
    let k = np_tb(24);
    hd_map(k, role, 32, T20_ROLE_ADMINS);
    let adm = np_tb(25);
    r = np_sload(tok, k, adm);
    if r != NP_OK {
        return r;
    }
    r = np_t20_role(tok, caller20, adm);
    if r != NP_OK {
        return r;
    }
    if op == 24 || op == 25 {
        return np_t20_set_role(tok, np_arg_addr(inp, 1), role, caller20, op == 24);
    }
    let na32 = np_tb(26);
    hd_copy(na32, np_arg(inp, 1), 32);
    r = np_sstore(tok, k, na32);
    if r != NP_OK {
        return r;
    }
    np_t_rau_once();
    let tp = np_ev;
    hd_copy(tp, np_t_rau, 32);
    hd_copy(tp + 32, role, 32);
    hd_copy(tp + 64, na32, 32);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, caller20, 20);
    np_out_len = 0;
    return np_emit(tok, 4, tp, np_evd, 0);
}


// ---- burnBlocked / burnAt (tip20/mod.rs burn_blocked, burn_at,
// check_burn_address) ------------------------------------------------------------
// burnBlocked: T3+ not paused; BURN_BLOCKED_ROLE; from not protected; from
// NOT authorized as a sender under the token's policy (else PolicyForbids);
// _transfer(from, 0, amount); total_supply -= amount (InsufficientBalance);
// BurnBlocked(from indexed, amount). Mainnet block 3348675 is the first.

const E_PROTECTED = 0xe1320079;          // ProtectedAddress()
var np_t_bblk: u64;                       // BurnBlocked(address,uint256)

// check_burn_address: PROTECTED (fee manager, DEX; T5 the channel reserve;
// T6 the receive-policy guard), T5 the token itself, T12 a zone portal.
@total @span(from20, 20) fn np_t20_burn_addr(tok: Tip20Addr, from20: u64) -> u64 {
    let hi = np_be(from20, 4);
    let low0 = hd_iszero(from20 + 4, 16);
    let prot = 0;
    if low0 && (hi == 0xfeec0000 || hi == 0xdec00000) { prot = 1; }
    if gas_tempo >= Fork.T5 && low0 && hi == 0x4d505000 { prot = 1; }
    if gas_tempo >= Fork.T6 && hd_eq(from20, np_a_guard, 20) { prot = 1; }
    if gas_tempo >= Fork.T5 && hd_eq(from20, tok, 20) { prot = 1; }
    if gas_tempo >= Fork.T12 && hi == 0x5ad00000 && hd_iszero(from20 + 4, 8) { prot = 1; }
    if prot {
        return np_rev(E_PROTECTED);
    }
    return NP_OK;
}

// total_supply -= amount, or InsufficientBalance(total, amount, token).
fn np_t20_supply_sub(tok: Tip20Addr, amount: u64) -> u64 {
    let k = np_tb(13);
    let v = np_tb(14);
    np_slot(k, T20_TOTAL);
    let r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let ts = np_tw(5);
    w_from_be(ts, v, 0, 32);
    if w_lt(ts, amount) {
        np_rev(E_INSUFFICIENT_BALANCE);
        let npo1 = np_o();
        hd_copy(npo1 + 4, v, 32);
        w_to_be(npo1, 36, amount);
        hd_zero(npo1 + 68, 12);
        hd_copy(npo1 + 80, tok, 20);
        np_out_len = 100;
        return NP_REV;
    }
    w_sub(ts, ts, amount);
    w_to_be(v, 0, ts);
    return np_sstore(tok, k, v);
}

fn np_t20_burn_blocked(tok: Tip20Addr, sender20: u64, from20: u64, amount: u64) -> u64 {
    return np_t20_burn_blocked_x(tok, sender20, from20, amount, 1);
}

// np_t_bblk and the constants made with it, on first use.
@once fn np_t_bblk_once() -> u64 {
    if np_t_bblk == 0 {
        np_t_bblk = np_c32(0xeff07194896bfa62, 0x54e521809f217f70, 0xdbdd9cefa6b894f5, 0x326af3ce8402c320);
        
    }
    return 0;
}

// burn_blocked(msg_sender, owner, amount, check_protected): without the
// check (ReceivePolicyGuard burnBlockedReceipt) the funds burn from the guard.
fn np_t20_burn_blocked_x(tok: Tip20Addr, sender20: u64, from20: u64, amount: u64, chk: u64) -> u64 {
    let r = NP_OK;
    if gas_tempo >= Fork.T3 {
        r = np_t20_paused(tok);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(E_PAUSED);
        }
    }
    np_t20_role_consts();
    r = np_t20_role(tok, sender20, np_r_bblocked);
    if r != NP_OK {
        return r;
    }
    if chk {
        r = np_t20_burn_addr(tok, from20);
        if r != NP_OK {
            return r;
        }
    }
    r = tlg_tip403_registry_do_token_policy_id(tok);
    if r != NP_OK {
        return r;
    }
    r = tlg_tip403_registry_do_is_authorized_as(tlg_tip403_registry_rd_view_out, from20, np_auth_role(NP_ROLE_SENDER));
    if r != NP_OK {
        return r;
    }
    if tlg_tip403_registry_rd_auth_out {
        return np_rev(E_POLICY_FORBIDS);
    }
    let z = np_tb(16);
    hd_zero(z, 32);
    let bf = from20;
    if chk == 0 {
        bf = np_a_guard;
    }
    r = np_t20_move(tok, bf, z, amount);
    if r != NP_OK {
        return r;
    }
    r = np_t20_supply_sub(tok, amount);
    if r != NP_OK {
        return r;
    }
    np_t_bblk_once();
    np_out_len = 0;
    return np_t20_ev(tok, np_t_bblk, from20, 0, 1, amount);
}

// ---- rewards (tip20/rewards.rs distribute_reward, set_reward_recipient,
// claim_rewards and the views) ----------------------------------------------------
// distributeReward and setRewardRecipient are no-ops from T7; update_rewards
// is one from T8 (zero delegate, no reads). Mainnet: claimRewards 10129394,
// setRewardRecipient 10130301, distributeReward 10301482.

const E_INVALID_AMOUNT = 0x2c5211c6;     // InvalidAmount()
const E_NO_OPTED = 0xe845980e;           // NoOptedInSupply()
var np_rwa: u64;
var np_t_rdist: u64;                      // RewardDistributed(address,uint256)
var np_t_rrset: u64;                      // RewardRecipientSet(address,address)

// Scratch words / buffers of these ops, k < 32.
@once @trusted("word k of np_rwa, allocated here on first use (nd_alloc(32 * 32)); k <= 31") @span(return, 32) @pre(k <= 31) fn np_rx(k: u64) -> u64 {
    if np_rwa == 0 {
        np_rwa = nd_alloc(32 * 32);
    }
    return np_rwa + 32 * k;
}

// update_rewards with its T8 gate: the delegate into out20.
fn np_t20_upd(tok: Tip20Addr, holder20: u64, out20: u64) -> u64 {
    if gas_tempo >= Fork.T8 {
        hd_zero(out20, 20);
        return NP_OK;
    }
    return np_t20_update(tok, holder20, out20);
}

// user_reward_info[a] (3 slots) into b, b + 32, b + 64; its base key into kb.
fn np_t20_uri_rd(tok: Tip20Addr, a20: u64, kb: u64, b: u64) -> u64 {
    hd_map(kb, a20, 20, T20_URI);
    let k = np_rx(1);
    let r = np_sload(tok, kb, b);
    if r != NP_OK { return r; }
    np_slot_add(k, kb, 1);
    r = np_sload(tok, k, b + 32);
    if r != NP_OK { return r; }
    np_slot_add(k, kb, 2);
    return np_sload(tok, k, b + 64);
}

// user_reward_info write of b, b + 32, b + 64 at base key kb.
fn np_t20_uri_wr(tok: Tip20Addr, kb: u64, b: u64) -> u64 {
    let k = np_rx(1);
    let r = np_group_load(tok, kb);
    if r != NP_OK { return r; }
    r = np_sstore(tok, kb, b);
    if r != NP_OK { return r; }
    np_slot_add(k, kb, 1);
    r = np_sstore(tok, k, b + 32);
    if r != NP_OK { return r; }
    np_slot_add(k, kb, 2);
    return np_sstore(tok, k, b + 64);
}

fn np_t20_bal_rd(tok: Tip20Addr, a20: u64, out32: u64) -> u64 {
    let k = np_rx(2);
    np_bal_slot(k, a20);
    return np_sload(tok, k, out32);
}

fn np_t20_bal_wr(tok: Tip20Addr, a20: u64, v32: u64) -> u64 {
    let k = np_rx(2);
    np_bal_slot(k, a20);
    return np_sstore(tok, k, v32);
}

fn np_t20_not_paused(tok: Tip20Addr) -> u64 {
    let r = np_t20_paused(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return np_rev(E_PAUSED);
    }
    return NP_OK;
}

// claimRewards() -> uint256.
fn np_t20_claim(tok: Tip20Addr, sender20: u64) -> u64 {
    let r = np_t20_not_paused(tok);
    if r != NP_OK { return r; }
    r = ch_xfer_auth(tok, tok, sender20);
    if r != NP_OK { return r; }
    let rr = np_rx(0);
    r = np_t20_upd(tok, sender20, rr);
    if r != NP_OK { return r; }
    let kb = np_rx(3);
    let b = np_rx(4);                    // 4, 5, 6
    r = np_t20_uri_rd(tok, sender20, kb, b);
    if r != NP_OK { return r; }
    let aw = np_rx(7);
    w_from_be(aw, b + 64, 0, 32);
    let cb = np_rx(8);
    r = np_t20_bal_rd(tok, tok, cb);
    if r != NP_OK { return r; }
    let cw = np_rx(9);
    w_from_be(cw, cb, 0, 32);
    let mx = np_rx(10);
    if w_lt(aw, cw) {
        w_copy(mx, aw);
    } else {
        w_copy(mx, cw);
    }
    let nw = np_rx(11);
    w_sub(nw, aw, mx);
    w_to_be(b + 64, 0, nw);
    r = np_t20_uri_wr(tok, kb, b);
    if r != NP_OK { return r; }
    if w_is_zero(mx) == 0 {
        w_sub(nw, cw, mx);
        let v = np_rx(12);
        w_to_be(v, 0, nw);
        r = np_t20_bal_wr(tok, tok, v);
        if r != NP_OK { return r; }
        r = np_t20_bal_rd(tok, sender20, v);
        if r != NP_OK { return r; }
        let sw = np_rx(13);
        w_from_be(sw, v, 0, 32);
        w_add(nw, sw, mx);
        if w_lt(nw, sw) {
            return np_t20_ovf();
        }
        w_to_be(v, 0, nw);
        r = np_t20_bal_wr(tok, sender20, v);
        if r != NP_OK { return r; }
        if hd_iszero(rr, 20) == 0 {
            r = np_t20_opted(tok, mx, 1);
            if r != NP_OK { return r; }
        }
        r = np_t20_ev(tok, np_t_transfer, tok, sender20, 2, mx);
        if r != NP_OK { return r; }
    }
    w_to_be(np_o(), 0, mx);
    np_out_len = 32;
    return NP_OK;
}

// np_t_rrset and the constants made with it, on first use.
@once fn np_t_rrset_once() -> u64 {
    if np_t_rrset == 0 {
        np_t_rrset = np_c32(0xbbf8c20751167a65, 0xb38d4dd87c3eba00, 0xbfae01d85fb809a8, 0x9eee1ba842673b98);
        
    }
    return 0;
}

// setRewardRecipient(recipient).
fn np_t20_set_rr(tok: Tip20Addr, sender20: u64, rcpt20: u64) -> u64 {
    np_out_len = 0;
    if gas_tempo >= Fork.T7 {
        return NP_OK;
    }
    let r = np_t20_not_paused(tok);
    if r != NP_OK { return r; }
    if gas_tempo >= Fork.T3 && np_is_virtual(rcpt20) {
        return np_rev(E_INVALID_RECIPIENT);
    }
    let rz = hd_iszero(rcpt20, 20);
    if rz == 0 {
        r = ch_xfer_auth(tok, sender20, rcpt20);
        if r != NP_OK { return r; }
    }
    let fd = np_rx(0);
    r = np_t20_upd(tok, sender20, fd);
    if r != NP_OK { return r; }
    let hb = np_rx(8);
    r = np_t20_bal_rd(tok, sender20, hb);
    if r != NP_OK { return r; }
    let hw = np_rx(9);
    w_from_be(hw, hb, 0, 32);
    if hd_iszero(fd, 20) == 0 {
        if rz {
            r = np_t20_opted(tok, hw, 0);
            if r != NP_OK { return r; }
        }
    } else if rz == 0 {
        r = np_t20_opted(tok, hw, 1);
        if r != NP_OK { return r; }
    }
    let kb = np_rx(3);
    let b = np_rx(4);
    r = np_t20_uri_rd(tok, sender20, kb, b);
    if r != NP_OK { return r; }
    hd_zero(b, 12);
    hd_copy(b + 12, rcpt20, 20);
    r = np_t20_uri_wr(tok, kb, b);
    if r != NP_OK { return r; }
    np_t_rrset_once();
    let tp = np_ev;
    hd_copy(tp, np_t_rrset, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, sender20, 20);
    hd_copy(tp + 76, rcpt20, 20);
    np_out_len = 0;
    return np_emit(tok, 3, tp, np_evd, 0);
}

// np_t_rdist and the constants made with it, on first use.
@once fn np_t_rdist_once() -> u64 {
    if np_t_rdist == 0 {
        np_t_rdist = np_c32(0xe34918ff1c708497, 0x0068b53fd71ad6d8, 0xb04e9f15d3886cbf, 0x006443e6cdc52ea6);
        
    }
    return 0;
}

// distributeReward(amount).
fn np_t20_distribute(tok: Tip20Addr, sender20: u64, amount: u64) -> u64 {
    np_out_len = 0;
    if gas_tempo >= Fork.T7 {
        return NP_OK;
    }
    let r = np_t20_not_paused(tok);
    if r != NP_OK { return r; }
    if w_is_zero(amount) {
        return np_rev(E_INVALID_AMOUNT);
    }
    r = ch_xfer_auth(tok, sender20, tok);
    if r != NP_OK { return r; }
    r = np_kc_authorize(sender20, tok, amount);
    if r != NP_OK { return r; }
    r = np_t20_move(tok, sender20, tok, amount);
    if r != NP_OK { return r; }
    let k = np_rx(1);
    let v = np_rx(8);
    np_slot(k, T20_OPTED);
    r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    let ow = np_rx(9);
    w_zero(ow);
    w_from_be(ow, v, 16, 16);
    if w_is_zero(ow) {
        return np_rev(E_NO_OPTED);
    }
    // delta = amount * 1e18 / opted, checked
    let pw = np_rx(10);
    w_set64(pw, 1000000000000000000);
    let q = np_rx(11);
    w_mul(q, amount, pw);
    let back = np_rx(12);
    w_div(back, q, pw);
    if w_eq(back, amount) == 0 {
        return np_t20_ovf();
    }
    w_div(q, q, ow);
    np_slot(k, T20_GRPT);
    r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    let gw = np_rx(13);
    w_from_be(gw, v, 0, 32);
    let nw = np_rx(14);
    w_add(nw, gw, q);
    if w_lt(nw, gw) {
        return np_t20_ovf();
    }
    w_to_be(v, 0, nw);
    r = np_sstore(tok, k, v);
    if r != NP_OK { return r; }
    np_t_rdist_once();
    np_out_len = 0;
    return np_t20_ev(tok, np_t_rdist, sender20, 0, 1, amount);
}

// optedInSupply() -> uint128.
fn np_t20_view_opted(tok: Tip20Addr) -> u64 {
    let k = np_rx(1);
    let v = np_rx(8);
    np_slot(k, T20_OPTED);
    let r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    hd_zero(v, 16);
    return np_ret32(v);
}

// userRewardInfo(account) -> (address, uint256, uint256).
fn np_t20_view_uri(tok: Tip20Addr, a20: u64) -> u64 {
    let kb = np_rx(3);
    let b = np_rx(4);
    let r = np_t20_uri_rd(tok, a20, kb, b);
    if r != NP_OK { return r; }
    let npo1 = np_o();
    hd_zero(npo1, 12);
    hd_copy(npo1 + 12, b + 12, 20);
    hd_copy(npo1 + 32, b + 32, 64);
    np_out_len = 96;
    return NP_OK;
}

// getPendingRewards(account) -> uint128.
fn np_t20_view_pending(tok: Tip20Addr, a20: u64) -> u64 {
    let kb = np_rx(3);
    let b = np_rx(4);
    let r = np_t20_uri_rd(tok, a20, kb, b);
    if r != NP_OK { return r; }
    let pw = np_rx(7);
    w_from_be(pw, b + 64, 0, 32);
    if gas_tempo < Fork.T8 && hd_eq(b + 12, a20, 20) {
        let hb = np_rx(8);
        r = np_t20_bal_rd(tok, a20, hb);
        if r != NP_OK { return r; }
        let hw = np_rx(9);
        w_from_be(hw, hb, 0, 32);
        if w_is_zero(hw) == 0 {
            let k = np_rx(1);
            let g = np_rx(10);
            np_slot(k, T20_GRPT);
            r = np_sload(tok, k, g);
            if r != NP_OK { return r; }
            let gw = np_rx(11);
            w_from_be(gw, g, 0, 32);
            let uw = np_rx(12);
            w_from_be(uw, b + 32, 0, 32);
            if w_lt(gw, uw) {
                return np_t20_ovf();
            }
            let dw = np_rx(13);
            w_sub(dw, gw, uw);
            if w_is_zero(dw) == 0 {
                let q = np_rx(14);
                w_mul(q, hw, dw);
                let back = np_rx(15);
                w_div(back, q, dw);
                if w_eq(back, hw) == 0 {
                    return np_t20_ovf();
                }
                let e18 = np_rx(16);
                w_set64(e18, 1000000000000000000);
                w_div(q, q, e18);
                let s = np_rx(17);
                w_add(s, pw, q);
                if w_lt(s, pw) {
                    return np_t20_ovf();
                }
                w_copy(pw, s);
            }
        }
    }
    let o = np_rx(18);
    w_to_be(o, 0, pw);
    if hd_iszero(o, 16) == 0 {
        return np_t20_ovf();
    }
    return np_ret32(o);
}

// ---- quote token (tip20/mod.rs set_next_quote_token,
// complete_quote_token_update) -----------------------------------------------------
// Mainnet: both first revert Unauthorized at 10277232 / 10277731; first
// succeed at 41850367 / 41964524.

const E_INVALID_QUOTE = 0xd15b4fe2;      // InvalidQuoteToken()
const E_INVALID_TOKEN = 0xc1ab6dc1;      // InvalidToken()
var np_t_nqts: u64;                       // NextQuoteTokenSet(address,address)
var np_t_qtu: u64;                        // QuoteTokenUpdate(address,address)

// currency() == "USD" of tok into np_flag: the whole string read (every
// chunk of a long one metered), then compared. Also the fee manager's and
// the DEX's validate_usd_currency.
@once fn np_t20_is_usd(tok: Tip20Addr) -> u64 {
    if np_ls == 0 {
        np_ls = nd_alloc(32 * 5);
    }
    let c = np_ls + 128;
    let r = np_t20_load_str(tok, 4, c, 32);
    if r != NP_OK { return r; }
    np_flag = np_sl == 3 && load8(c) == 0x55 && load8(c + 1) == 0x53 && load8(c + 2) == 0x44;
    return NP_OK;
}

// An address event with two indexed addresses and no data.
fn np_t20_ev_aa(tok: Tip20Addr, topic: u64, a20: u64, b20: u64) -> u64 {
    let tp = np_ev;
    hd_copy(tp, topic, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, a20, 20);
    hd_copy(tp + 76, b20, 20);
    np_out_len = 0;
    return np_emit(tok, 3, tp, np_evd, 0);
}

// np_t_nqts and the constants made with it, on first use.
@once fn np_t_nqts_once() -> u64 {
    if np_t_nqts == 0 {
        np_t_nqts = np_c32(0x509c22f85ddeb1f3, 0xa347c45d225acd96, 0xafb87104e38b781e, 0x22a9376f0842a83a);
        
    }
    return 0;
}

fn np_t20_set_next_quote(tok: Tip20Addr, caller20: u64, q20: u64) -> u64 {
    let z = np_rx(5);
    hd_zero(z, 32);
    let r = np_t20_role(tok, caller20, z);
    if r != NP_OK { return r; }
    if np_be(tok, 4) == 0x20c00000 && hd_iszero(tok + 4, 16) {
        return np_rev(E_INVALID_QUOTE);      // pathUSD
    }
    if np_is_tip20(q20) == 0 {
        return np_rev(E_INVALID_QUOTE);
    }
    r = np_acct_code(q20);
    if r != NP_OK { return r; }
    if np_flag == 0 {
        return np_rev(E_INVALID_QUOTE);
    }
    r = np_t20_is_usd(tok);
    if r != NP_OK { return r; }
    if np_flag {
        r = np_t20_is_usd(q20);
        if r != NP_OK { return r; }
        if np_flag == 0 {
            return np_rev(E_INVALID_QUOTE);
        }
    }
    let k = np_rx(1);
    let v = np_rx(8);
    np_slot(k, 7);
    r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    hd_copy(v + 12, q20, 20);
    r = np_sstore(tok, k, v);
    if r != NP_OK { return r; }
    np_t_nqts_once();
    return np_t20_ev_aa(tok, np_t_nqts, caller20, q20);
}

// np_t_qtu and the constants made with it, on first use.
@once fn np_t_qtu_once() -> u64 {
    if np_t_qtu == 0 {
        np_t_qtu = np_c32(0xa2bc96949c0ac82a, 0x2c9b213d46c45d74, 0x5e1e2567d1496b5e, 0x117d9c808ef004f3);
        
    }
    return 0;
}

fn np_t20_complete_quote(tok: Tip20Addr, caller20: u64) -> u64 {
    let z = np_rx(5);
    hd_zero(z, 32);
    let r = np_t20_role(tok, caller20, z);
    if r != NP_OK { return r; }
    let k = np_rx(1);
    let v = np_rx(8);
    np_slot(k, 7);
    r = np_sload(tok, k, v);
    if r != NP_OK { return r; }
    let nx = np_rx(9);
    hd_zero(nx, 32);
    hd_copy(nx, v + 12, 20);
    let cur = np_rx(10);
    hd_zero(cur, 32);
    hd_copy(cur, nx, 20);
    let i = 0;
    while (np_be(cur, 4) == 0x20c00000 && hd_iszero(cur + 4, 16)) == 0 fuel 4096 {
        if hd_eq(cur, tok, 20) {
            return np_rev(E_INVALID_QUOTE);
        }
        if np_is_tip20(cur) == 0 {
            return np_rev(E_INVALID_TOKEN);
        }
        np_slot(k, 6);
        r = np_sload(cur, k, v);
        if r != NP_OK { return r; }
        hd_copy(cur, v + 12, 20);
        i = i + 1;
    }
    np_slot(k, 6);
    hd_zero(v, 12);
    hd_copy(v + 12, nx, 20);
    r = np_sstore(tok, k, v);
    if r != NP_OK { return r; }
    np_t_qtu_once();
    return np_t20_ev_aa(tok, np_t_qtu, caller20, nx);
}

// ---- EIP-2612 (tip20/mod.rs domain_separator, permit; T2+) -------------------
// Mainnet: permit first at 12295027 (pathUSD).

const E_PERMIT_EXPIRED = 0x1a15a3cc;     // PermitExpired()
const E_INVALID_SIG = 0x8baa579f;        // InvalidSignature()
const E_ROOT_RETIRED = 0x5eb7b977;       // RootKeyRetired(address)

// storage.keccak256: 30 + 6 per word, then the hash.
fn np_t20_keccak(p: u64, n: u64, out32: u64) -> u64 {
    let r = np_use(30 + 6 * ((n + 31) / 32));
    if r != NP_OK {
        return r;
    }
    keccak256(p, n, out32);
    return NP_OK;
}

// domain_separator() into out32: name() (the whole string) hashed, then
// the 5-word EIP-712 domain.
@once fn np_t20_domain(tok: Tip20Addr, out32: u64) -> u64 {
    if np_sbuf == 0 {
        np_sbuf = nd_mmap(NP_OUTCAP);
    }
    let r = np_t20_load_str(tok, 2, np_sbuf, NP_OUTCAP);
    if r != NP_OK { return r; }
    let b = np_rx(20);                       // 20..24
    r = np_t20_keccak(np_sbuf, np_sl, b + 32);
    if r != NP_OK { return r; }
    hd_put64be(b, 0x8b73c3c69bb8fe3d);
    hd_put64be(b + 8, 0x512ecc4cf759cc79);
    hd_put64be(b + 16, 0x239f7b179b0ffaca);
    hd_put64be(b + 24, 0xa9a75d522b39400f);
    hd_put64be(b + 64, 0xc89efdaa54c0f20c);
    hd_put64be(b + 72, 0x7adf612882df0950);
    hd_put64be(b + 80, 0xf5a951637e0307cd);
    hd_put64be(b + 88, 0xcb4c672f298b8bc6);
    np_u64_32(b + 96, load64(np_env + BE_CHAIN_ID));
    hd_zero(b + 128, 12);
    hd_copy(b + 140, tok, 20);
    return np_t20_keccak(b, 160, out32);
}

// permit(owner, spender, value, deadline, v, r, s).
fn np_t20_permit(tok: Tip20Addr, inp: u64) -> u64 {
    let owner = np_arg_addr(inp, 0);
    let spender = np_arg_addr(inp, 1);
    let dl = np_rx(25);
    w_from_be(dl, np_arg(inp, 3), 0, 32);
    let now = np_rx(26);
    w_set64(now, load64(np_env + BE_TIMESTAMP));
    if w_gt(now, dl) {
        return np_rev(E_PERMIT_EXPIRED);
    }
    let nk = np_rx(27);
    hd_map(nk, owner, 20, T20_NONCES);
    let nv = np_rx(28);
    let r = np_sload(tok, nk, nv);
    if r != NP_OK { return r; }
    let b = np_tb(16);                       // scratch 16..21 (192 bytes)
    hd_put64be(b, 0x6e71edae12b1b97f);
    hd_put64be(b + 8, 0x4d1f60370fef1010);
    hd_put64be(b + 16, 0x5fa2faae0126114a);
    hd_put64be(b + 24, 0x169c64845d6126c9);
    hd_zero(b + 32, 12);
    hd_copy(b + 44, owner, 20);
    hd_zero(b + 64, 12);
    hd_copy(b + 76, spender, 20);
    hd_copy(b + 96, np_arg(inp, 2), 32);
    hd_copy(b + 128, nv, 32);
    hd_copy(b + 160, np_arg(inp, 3), 32);
    let sh = np_rx(29);
    r = np_t20_keccak(b, 192, sh);
    if r != NP_OK { return r; }
    let d = np_tb(22);                       // 22..24 (66 bytes)
    store8(d, 0x19);
    store8(d + 1, 0x01);
    r = np_t20_domain(tok, d + 2);
    if r != NP_OK { return r; }
    hd_copy(d + 34, sh, 32);
    let dg = np_rx(30);
    r = np_t20_keccak(d, 66, dg);
    if r != NP_OK { return r; }
    r = np_use(3000);
    if r != NP_OK { return r; }
    let vv = load8(wadd(np_arg(inp, 4), 31));
    if vv != 27 && vv != 28 {
        return np_rev(E_INVALID_SIG);
    }
    let sp = np_arg(inp, 6);
    // low s: s <= n/2
    let sw = np_rx(25);
    w_from_be(sw, sp, 0, 32);
    let hn = np_rx(26);
    let hb = np_rx(31);
    hd_put64be(hb, 0x7fffffffffffffff);
    hd_put64be(hb + 8, 0xffffffffffffffff);
    hd_put64be(hb + 16, 0x5d576e7357a4501d);
    hd_put64be(hb + 24, 0xdfe92f46681b20a0);
    w_from_be(hn, hb, 0, 32);
    if w_gt(sw, hn) {
        return np_rev(E_INVALID_SIG);
    }
    let rec = np_rx(31);
    hd_zero(rec, 32);
    if secp256k1_recover(dg, vv - 27, np_arg(inp, 5), sp, rec) != 0 {
        return np_rev(E_INVALID_SIG);
    }
    if hd_iszero(rec, 20) || hd_eq(rec, owner, 20) == 0 {
        return np_rev(E_INVALID_SIG);
    }
    // the signature proves the owner's root key: from T14 it must not be retired
    r = np_retired_root(owner);
    if r != NP_OK { return r; }
    if np_flag {
        return np_rev_addr(E_ROOT_RETIRED, owner);
    }
    let w = np_rx(25);
    w_from_be(w, nv, 0, 32);
    let one = np_rx(26);
    w_set64(one, 1);
    let w2 = np_rx(29);
    w_add(w2, w, one);
    if w_lt(w2, w) {
        return np_t20_ovf();
    }
    w_to_be(nv, 0, w2);
    r = np_sstore(tok, nk, nv);
    if r != NP_OK { return r; }
    let ak = np_rx(27);
    np_allow_slot(ak, owner, spender);
    r = np_sstore(tok, ak, np_arg(inp, 2));
    if r != NP_OK { return r; }
    let am = np_rx(28);
    w_from_be(am, np_arg(inp, 2), 0, 32);
    r = np_t20_ev(tok, np_t_approval, owner, spender, 2, am);
    if r != NP_OK { return r; }
    np_out_len = 0;
    return NP_OK;
}

// ---- TIP-1026 logo URI (tip20/mod.rs set_logo_uri; T5+) ----------------------
// Mainnet: setLogoURI first at 24543827.

const E_LOGO_LONG = 0x8d2727af;          // LogoURITooLong()
const E_LOGO_BAD = 0xbc2579ba;           // InvalidLogoURI()
var np_t_logo: u64;                       // LogoURIUpdated(address,string)

@total fn np_lc(c: u64) -> u64 {
    if c >= 0x41 && c <= 0x5a {
        return c + 32;
    }
    return c;
}

// is_allowed_logo_uri(p, l): scheme before the first ':' is ALPHA *(ALNUM /
// + - .) and one of https, http, ipfs, data (ASCII case-insensitive).
fn np_logo_ok(p: u64, l: u64) -> u64 {
    let i = 0;
    while i < l && load8(p + i) != 0x3a fuel 16384 {
        i = i + 1;
    }
    if i == l || i == 0 {
        return 0;
    }
    let c0 = np_lc(load8(p));
    if c0 < 0x61 || c0 > 0x7a {
        return 0;
    }
    let j = 1;
    while j < i fuel 16384 {
        let c = np_lc(load8(p + j));
        let ok = (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x2b || c == 0x2d || c == 0x2e;
        if ok == 0 {
            return 0;
        }
        j = j + 1;
    }
    // https 68 74 74 70 73, http, ipfs 69 70 66 73, data 64 61 74 61
    if i == 5 && np_lc(load8(p)) == 0x68 && np_lc(load8(p + 1)) == 0x74 && np_lc(load8(p + 2)) == 0x74 && np_lc(load8(p + 3)) == 0x70 && np_lc(load8(p + 4)) == 0x73 {
        return 1;
    }
    if i == 4 && np_lc(load8(p)) == 0x68 && np_lc(load8(p + 1)) == 0x74 && np_lc(load8(p + 2)) == 0x74 && np_lc(load8(p + 3)) == 0x70 {
        return 1;
    }
    if i == 4 && np_lc(load8(p)) == 0x69 && np_lc(load8(p + 1)) == 0x70 && np_lc(load8(p + 2)) == 0x66 && np_lc(load8(p + 3)) == 0x73 {
        return 1;
    }
    if i == 4 && np_lc(load8(p)) == 0x64 && np_lc(load8(p + 1)) == 0x61 && np_lc(load8(p + 2)) == 0x74 && np_lc(load8(p + 3)) == 0x61 {
        return 1;
    }
    return 0;
}

// setLogoURI(string): tf_sp / tf_sl hold the decoded argument.
fn np_t20_set_logo(tok: Tip20Addr, caller20: u64, p: u64, l: u64) -> u64 {
    let z = np_rx(5);
    hd_zero(z, 32);
    let r = np_t20_role(tok, caller20, z);
    if r != NP_OK { return r; }
    if l > 256 {
        return np_rev(E_LOGO_LONG);
    }
    if l > 0 && np_logo_ok(p, l) == 0 {
        return np_rev(E_LOGO_BAD);
    }
    return np_t20_write_logo(tok, caller20, p, l);
}

// np_t_logo and the constants made with it, on first use.
@once fn np_t_logo_once() -> u64 {
    if np_t_logo == 0 {
        np_t_logo = np_c32(0x85e241dac85a2158, 0x68931b91ac54f59c, 0xbac1b80f05dbc678, 0xb4376e4f2ce4c835);
        
    }
    return 0;
}

// write_logo_uri after validate_logo_uri: store the string, emit
// LogoURIUpdated(updater, newLogoURI).
fn np_t20_write_logo(tok: Tip20Addr, caller20: u64, p: u64, l: u64) -> u64 {
    let r = tf_store_str(tok, 5, p, l);
    if r != NP_OK { return r; }
    np_t_logo_once();
    let tp = np_ev;
    hd_copy(tp, np_t_logo, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    // data: offset 32, length, bytes padded (l <= 256: fits tf_d)
    let dd = tf_d;
    np_u64_32(dd, 32);
    np_u64_32(dd + 32, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(dd + 64, w);
    hd_copy(dd + 64, p, l);
    np_out_len = 0;
    return np_emit(tok, 2, tp, dd, 64 + w);
}

// burnAt(from, amount) (T12+): not paused, BURN_AT_ROLE, from not protected,
// the keychain spending limit of from, _transfer to 0, total supply, BurnAt.
var np_t_bat: u64;                        // BurnAt(address,address,uint256)

// np_t_bat and the constants made with it, on first use.
@once fn np_t_bat_once() -> u64 {
    if np_t_bat == 0 {
        np_t_bat = np_c32(0x9272a54543b703f7, 0x620d2c151ff14b83, 0x0f777d251b5f5667, 0x8d191a9009ee9f35);
        
    }
    return 0;
}

fn np_t20_burn_at(tok: Tip20Addr, sender20: u64, from20: u64, amount: u64) -> u64 {
    let r = np_t20_not_paused(tok);
    if r != NP_OK { return r; }
    np_t20_role_consts();
    r = np_t20_role(tok, sender20, np_r_burnat);
    if r != NP_OK { return r; }
    r = np_t20_burn_addr(tok, from20);
    if r != NP_OK { return r; }
    r = np_kc_authorize(from20, tok, amount);
    if r != NP_OK { return r; }
    let z = np_tb(16);
    hd_zero(z, 32);
    r = np_t20_move(tok, from20, z, amount);
    if r != NP_OK { return r; }
    r = np_t20_supply_sub(tok, amount);
    if r != NP_OK { return r; }
    np_t_bat_once();
    let tp = np_ev;
    hd_copy(tp, np_t_bat, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, sender20, 20);
    hd_copy(tp + 76, from20, 20);
    w_to_be(tp + 96, 0, amount);
    np_out_len = 0;
    return np_emit(tok, 4, tp, np_evd, 0);
}

// TempoPrecompileError::under_overflow(): Panic(0x11).
fn np_t20_ovf() -> u64 {
    np_rev(0x4e487b71);
    hd_zero(np_out + 4, 32);
    store8(np_out + 35, 0x11);
    np_out_len = 36;
    return NP_REV;
}
@legacy;
