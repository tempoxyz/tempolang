// node pc_chan.tl: TIP-1034 TIP20ChannelReserve 0x4d50500000.. at the node
// level. Reference: tempoxyz/tempo
// crates/precompiles/src/tip20_channel_reserve/{mod.rs,dispatch.rs},
// tip20/mod.rs channel_reserve_transfer, storage_credits/mod.rs.
//
// open, topUp, requestClose, settle, close and withdraw on every fork
// (pre-T12: ensure_authorized_as role checks, system_transfer_from into the
// reserve and TIP20 transfer out of it, with the state write or delete
// before the transfer; T12+: channel_reserve_transfer, state committed after
// delivery), with the handler-seeded open context hash (handler.tl
// hd_chctx), and the views, getChannelStatesBatch and getVoucherDigest
// included.
//
// Layout: channel_states 0 (mapping bytes32 -> PackedChannelState: settled
// u96 bytes 20..32, deposit u96 bytes 8..20, close_requested_at u32 bytes
// 4..8, uses_logical_receive_policy_sender byte 3), channel_storage_credits
// 1 (mapping address -> u64), transient opened_this_tx 2 (mapping bytes32 ->
// bool) and channel_open_context_hash 3. StorageCredits 0x1060..: balance slot =
// account word (persistent), TransientState at the same key (transient:
// limbs [mode, budget, 0, pending_refunds]).

const CH_GRACE = 900;
const CH_E_NOT_FOUND = 0x1e07dd94;
const CH_E_NOT_PAYER = 0x1435e357;
const CH_E_NOT_PAYEE_OP = 0x626a2a3d;
const CH_E_INVALID_SIG = 0x8baa579f;
const CH_E_EXCEEDS = 0xbd0d7138;
const CH_E_NOT_INCREASING = 0x32d2c1a3;
const CH_E_CAPTURE = 0xc91833a1;
const CH_E_NOT_READY = 0x02b81e29;
const CH_E_OVERFLOW = 0x1132981b;
const CH_E_INVALID_TOKEN = 0xc1ab6dc1;   // TIP20Error::InvalidToken()
const CH_E_ROOT_RETIRED = 0x5eb7b977;    // RootKeyRetired(address)

var ch_inited: u64;
var ch_a: u64;           // 0x4d50.. (20 bytes)
var ch_cred: u64;        // 0x1060.. (20 bytes)
var ch_b: u64;           // 1024 scratch bytes
var ch_id: u64;          // channel id (32)
var ch_sk: u64;          // channel state slot (32)
var ch_st: u64;          // channel state value (32)
var ch_t_topup: u64;
var ch_t_cancel: u64;
var ch_t_closereq: u64;
var ch_t_settled: u64;
var ch_t_closed: u64;
var ch_dom_main: u64;
var ch_dom_test: u64;
var ch_vth: u64;
var ch_pt: u64;          // resolved payee of open / topUp (20)
var ch_dom_buf: u64;     // domain_separator_inner's ABI encoding (160)

@once fn ch_init() -> u64 {
    if ch_inited == 1 {
        return 0;
    }
    ch_inited = 1;
    ch_a = np_c20(0x4d505000);
    ch_cred = np_c20(0x10600000);
    ch_b = nd_alloc(1024);
    ch_id = nd_alloc(32);
    ch_sk = nd_alloc(32);
    ch_st = nd_alloc(32);
    ch_t_topup = np_c32(0x2a96f534665f3150, 0x977dd4c35d91373c, 0x74030288edbb3cf8, 0x3c527dd25012364f);
    ch_t_cancel = np_c32(0x6bbcbc59913c43e5, 0x67847487b95410b0, 0xb65cf253531b1c65, 0x05b21f8359c838fe);
    ch_t_closereq = np_c32(0xf5a36fc00a96cbb9, 0xcf1f8f59299165e1, 0xd8ffffe94396d829, 0x04b4da524d16bbce);
    ch_t_settled = np_c32(0x11c4e4c79ad88024, 0x31b44c15047ed1dd, 0xb82fbfc1abd452c7, 0x65f7ee3990df1399);
    ch_t_closed = np_c32(0x5613aed96d5bf39f, 0x928408dbe1d41434, 0x90b9bb5957eac2dd, 0x8e69b5dc4b2206e6);
    ch_dom_main = np_c32(0x6465ffa0b0c1e7cf, 0xc1a894ba54d79615, 0xbc06fd7cc9cfec55, 0x8f3df82189d17367);
    ch_dom_test = np_c32(0xa3aa475070603a80, 0x823360e5a4a0d3b4, 0xfe2cd4e82a109ee3, 0xc21a4640a199688d);
    ch_t_opened = np_c32(0xdebaba36f0e9c797, 0x8f536fed432d9360, 0xb1f9646d7ca88531, 0xc34c3eae43f154a7);
    ch_ow = nd_alloc(416);
    ch_vth = np_c32(0x4730b4b2fe8de522, 0x475e80e010877c5b, 0x58ad10eb07fd0436, 0x615ee123f743bbe8);
    // EIP712_DOMAIN_TYPEHASH, NAME_HASH ("TIP20 Channel Reserve"), VERSION_HASH ("1")
    ch_pt = nd_alloc(32);
    ch_dom_buf = nd_alloc(160);
    hd_copy(ch_dom_buf, np_c32(0x8b73c3c69bb8fe3d, 0x512ecc4cf759cc79, 0x239f7b179b0ffaca, 0xa9a75d522b39400f), 32);
    hd_copy(ch_dom_buf + 32, np_c32(0x131992c67b15deae, 0x2fea2ee6e0448ff6, 0x217787c4722ce1b4, 0x6fba946132054433), 32);
    hd_copy(ch_dom_buf + 64, np_c32(0xc89efdaa54c0f20c, 0x7adf612882df0950, 0xf5a951637e0307cd, 0xcb4c672f298b8bc6), 32);
    hd_zero(ch_dom_buf + 96, 64);
    hd_copy(ch_dom_buf + 140, ch_a, 20);
    return 0;
}

@trusted("word k of ch_b, its init: arena_alloc(1024); k <= 31; before the init ch_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 31) fn ch_bw(k: u64) -> u64 {
    return ch_b + 32 * k;      // k < 32
}

// storage.keccak256: 30 + 6 per word, then the hash.
fn ch_keccak(p: u64, n: u64, out32: u64) -> u64 {
    let r = np_use(30 + 6 * ((n + 31) / 32));
    if r != NP_OK {
        return r;
    }
    keccak256(p, n, out32);
    return NP_OK;
}

// TSTORE of v32 to a20 at k32 (100).
@total fn ch_tstore(a20: u64, k32: u64, v32: u64) -> u64 {
    if tp_pc_is_static() == 1 {
        return NP_OOG;                       // ensure_not_static: halt
    }
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    let aw = np_tw(62);
    w_from_be(aw, a20, 0, 20);
    let kw = np_tw(61);
    w_from_be(kw, k32, 0, 32);
    let t1 = sx_sfind(1, sx_slot(aw), kw, 1);
    if t1 == 0 {
        rt_fatal(95); return NP_OOG;
    }
    if t1 > SX_MAXT {
        rt_fatal(95); return NP_OOG;
    }
    let te = t1 - 1;
    let vw = np_tw(60);
    w_from_be(vw, v32, 0, 32);
    sx_t_write(te, vw);
    return NP_OK;
}

// StorageCredits write_mode_with_budget(owner, mode, budget): tload, tstore
// keeping pending_refunds (TransientState word, big-endian bytes: limb k at
// bytes 24 - 8k).
fn ch_credit_mode(owner20: u64, mode: u64, budget: u64) -> u64 {
    let k = ch_bw(20);
    hd_zero(k, 12);
    hd_copy(k + 12, owner20, 20);
    let v = ch_bw(21);
    let r = np_tload(ch_cred, k, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 31) > 2 {
        return np_uns(81);  // InvalidMode in the reference; unreachable: only valid modes are written
    }
    hd_zero(v + 8, 24);
    hd_put64be(v + 16, budget);
    hd_put64be(v + 24, mode);
    return ch_tstore(ch_cred, k, v);
}

// StorageCredits balance_of(owner) (metered sload) into the u64 result.
var ch_bal: u64;
fn ch_credit_balance(owner20: u64) -> u64 {
    let k = ch_bw(22);
    hd_zero(k, 12);
    hd_copy(k + 12, owner20, 20);
    let v = ch_bw(23);
    let r = np_sload(ch_cred, k, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 {
        return np_uns(82);   // unreachable: credit balances are u64 values
    }
    ch_bal = np_be(v + 24, 8);
    return NP_OK;
}

// ---- descriptor (7 static words at argument 0) ------------------------------

@total fn ch_d(inp: u64, i: u64) -> u64 {
    return np_arg(inp, i);
}

@total fn ch_payer(inp: u64) -> u64 { return np_arg_addr(inp, 0); }
@total fn ch_payee(inp: u64) -> u64 { return np_arg_addr(inp, 1); }
@total fn ch_oper(inp: u64) -> u64 { return np_arg_addr(inp, 2); }
@total fn ch_token(inp: u64) -> u64 { return np_arg_addr(inp, 3); }
@total fn ch_signer(inp: u64) -> u64 { return np_arg_addr(inp, 5); }

// ABI checks of the descriptor's address words.
@total fn ch_desc_ok(inp: u64) -> u64 {
    return np_arg_addr_ok(inp, 0) && np_arg_addr_ok(inp, 1) && np_arg_addr_ok(inp, 2) && np_arg_addr_ok(inp, 3) && np_arg_addr_ok(inp, 5);
}

// A uint96 argument word: upper 20 bytes zero (from T11; before it the
// word was truncated by ch_canon).
@total fn ch_u96_ok(inp: u64, i: u64) -> u64 {
    if gas_tempo < Fork.T11 {
        return 1;
    }
    return hd_iszero(np_arg(inp, i), 20);
}

// Before T11 alloy decodes without validation: an address keeps its low 20
// bytes and a uint96 its low 12, and Rust re-encodes them clean into the
// channel-id preimage, the digest, events, storage and echoed descriptors.
// The static head words of sel are copied to ch_cin with those high bytes
// zeroed (bit i of am: address word i, of um: uint96 word i), so every
// raw-word use reads the decoded value; dynamic bytes stay at ch_raw.
var ch_cin: u64;
var ch_raw: u64;

// ch_cin and the buffers made with it, on first use.
@total @once fn ch_cin_once() -> u64 {
    if ch_cin == 0 {
        ch_cin = nd_alloc(4 + 32 * 10);
    }
    return 0;
}

fn ch_canon(inp: u64, n: u64, sel: u64) -> u64 {
    ch_raw = inp;
    let nw = 0;
    let am = 0;
    let um = 0;
    if sel == 0xdc48471e || sel == 0x675402e5 || sel == 0x97fb5104 || sel == 0x73b57f74 || sel == 0x41e2c664 || sel == 0xeef95313 || sel == 0x185eeeac {
        nw = 7;
        am = 0x2f;                             // payer, payee, operator, token, signer
        if sel == 0xdc48471e { nw = 8; um = 0x80; }
        if sel == 0x97fb5104 { nw = 8; um = 0x80; }
        if sel == 0x73b57f74 { nw = 9; um = 0x180; }
    } else if sel == 0xedc53b00 {
        nw = 6;
        am = 0x27;                             // payee, operator, token, signer
        um = 0x08;                             // deposit
    } else if sel == 0xf3b349e8 {
        nw = 2;
        um = 0x02;
    }
    if nw == 0 || gas_tempo >= Fork.T11 || n < 4 + 32 * nw {
        return inp;
    }
    ch_cin_once();
    hd_copy(ch_cin, inp, 4 + 32 * nw);
    let i = 0;
    while i < nw fuel 10 {
        if (am >> i) & 1 {
            hd_zero(ch_cin + 4 + 32 * i, 12);
        }
        if (um >> i) & 1 {
            hd_zero(ch_cin + 4 + 32 * i, 20);
        }
        i = i + 1;
    }
    return ch_cin;
}

// compute_channel_id_inner over 7 words at w7 into ch_id.
fn ch_compute_id(w7: u64) -> u64 {
    let b = ch_b + 512;
    hd_copy(b, w7, 224);
    hd_zero(b + 224, 12);
    hd_copy(b + 236, ch_a, 20);
    hd_zero(b + 256, 24);
    hd_put64be(b + 280, load64(np_env + BE_CHAIN_ID));
    return ch_keccak(b, 288, ch_id);
}

// channel_states[ch_id] into ch_st (slot ch_sk).
fn ch_load() -> u64 {
    hd_map(ch_sk, ch_id, 32, 0);
    return np_sload(ch_a, ch_sk, ch_st);
}

fn ch_exists() -> u64 {
    return hd_iszero(ch_st + 8, 12) == 0;
}

// Field words (u96 as a word) of ch_st.
@total fn ch_settled(d: u64) -> u64 {
    w_zero(d);
    w_from_be(d, ch_st, 20, 12);
    return 0;
}

@total fn ch_deposit(d: u64) -> u64 {
    w_zero(d);
    w_from_be(d, ch_st, 8, 12);
    return 0;
}

fn ch_close_at() -> u64 {
    return np_be(ch_st + 4, 4);
}

// Stores word w (< 2^96) into ch_st bytes off..off+12.
fn ch_put96(off: u64, w: u64) -> u64 {
    let t = ch_bw(24);
    w_to_be(t, 0, w);
    hd_copy(ch_st + off, t + 20, 12);
    return 0;
}

@total fn ch_fits96(w: u64) -> u64 {
    let t = ch_bw(24);
    w_to_be(t, 0, w);
    return hd_iszero(t, 20);
}

// preserve_storage_credits(self) (T7+).
fn ch_preserve() -> u64 {
    if gas_tempo < Fork.T7 {
        return NP_OK;
    }
    return ch_credit_mode(ch_a, 1, 0);
}

// TIP20Token::from_address prefix check.
@total @span(tok, 12) fn ch_tok_ok(tok: u64) -> u64 {
    if np_is_tip20(tok) == 0 {
        return np_rev(CH_E_INVALID_TOKEN);
    }
    return NP_OK;
}

// ensure_transfer_authorized(from, to) (is_transfer_authorized).
fn ch_xfer_auth(tok: u64, from20: u64, to20: u64) -> u64 {
    let r = np_policy_id(tok);
    if r != NP_OK {
        return r;
    }
    let pid = np_pid;
    r = np_auth_as(pid, from20, NP_ROLE_SENDER);
    if r != NP_OK {
        return r;
    }
    let s = np_flag;
    if gas_tempo >= Fork.T2 && s == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    r = np_auth_as(pid, to20, NP_ROLE_RECIPIENT);
    if r != NP_OK {
        return r;
    }
    if s == 0 || np_flag == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// ensure_receive_policy_authorized(sender, receiver).
fn ch_recv_auth(tok: u64, sender20: u64, recv20: u64) -> u64 {
    let r = np_recv_policy(tok, sender20, recv20);
    if r != NP_OK {
        return r;
    }
    if np_recv_reason != 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// TIP20 channel_reserve_transfer(from, to, amount word, receive_policy_sender).
fn ch_crt(tok: u64, from20: u64, to20: u64, amount: u64, rps20: u64) -> u64 {
    let r = np_t20_paused(tok);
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
    r = np_kc_authorize(from20, tok, amount);
    if r != NP_OK {
        return r;
    }
    if hd_eq(to20, np_a_guard, 20) {
        return np_rev(E_ADDRESS_RESERVED);
    }
    r = ch_recv_auth(tok, rps20, to20);
    if r != NP_OK {
        return r;
    }
    return np_t20_move(tok, from20, to20, amount);
}

// Recipient::resolve(a20).target for the admission checks of open and
// topUp (no transfer goes to it): the master of a registered virtual
// address (copied out), else a20.
fn ch_target(a20: u64) -> u64 {
    if np_rv == 0 {
        return a20;
    }
    np_rv = 0;
    hd_copy(ch_pt, np_rv_m, 20);
    return ch_pt;
}

// A T12 payout from the reserve: Recipient::resolve(to), with auth20
// ensure_transfer_authorized(auth20, target), channel_reserve_transfer to
// the target (its Transfer names a virtual to), then the forwarding
// Transfer(virtual, master).
fn ch_payout(tok: u64, to20: u64, amount: u64, rps20: u64, auth20: u64) -> u64 {
    let r = np_t20_recipient(to20);
    if r != NP_OK {
        return r;
    }
    let t = np_t20_rto(to20);
    if auth20 != 0 {
        r = ch_xfer_auth(tok, auth20, t);
    }
    if r == NP_OK {
        r = ch_crt(tok, ch_a, t, amount, rps20);
    }
    if r == NP_OK {
        r = np_t20_hop(tok, amount);
    }
    np_rv = 0;
    return r;
}

// receive_policy_sender of ch_st for payer.
fn ch_rps(payer20: u64) -> u64 {
    if load8(ch_st + 3) != 0 {
        return payer20;
    }
    return ch_a;
}

// Event with topics (sig, ch_id, payer, payee) and n data bytes at data.
fn ch_emit(sig: u64, payer20: u64, payee20: u64, data: u64, n: u64) -> u64 {
    let tp = ch_b + 768;
    hd_copy(tp, sig, 32);
    hd_copy(tp + 32, ch_id, 32);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, payer20, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, payee20, 20);
    return np_emit(ch_a, 4, tp, data, n);
}

// The domain separator for the env's chain into out32.
fn ch_domain(out32: u64) -> u64 {
    let c = load64(np_env + BE_CHAIN_ID);
    if c == 4217 {
        hd_copy(out32, ch_dom_main, 32);
        return NP_OK;
    }
    if c == 42431 {
        hd_copy(out32, ch_dom_test, 32);
        return NP_OK;
    }
    // domain_separator_inner(chain_id): keccak(abi_encode(typehash, name,
    // version, chain_id, address)), unmetered.
    hd_put64be(ch_dom_buf + 120, c);
    keccak256(ch_dom_buf, 160, out32);
    return NP_OK;
}

// get_voucher_digest_inner(ch_id-like id32, cumulative word at cum32) into out32.
fn ch_digest(id32: u64, cum32: u64, out32: u64) -> u64 {
    let b = ch_b + 512;
    hd_copy(b, ch_vth, 32);
    hd_copy(b + 32, id32, 32);
    hd_copy(b + 64, cum32, 32);
    let sh = ch_bw(25);
    let r = ch_keccak(b, 96, sh);
    if r != NP_OK {
        return r;
    }
    store8(b, 0x19);
    store8(b + 1, 0x01);
    r = ch_domain(b + 2);
    if r != NP_OK {
        return r;
    }
    hd_copy(b + 34, sh, 32);
    return ch_keccak(b, 66, out32);
}

// validate_voucher: the signature (bytes argument at head index si) over
// (ch_id, cum32) must recover the expected signer.
fn ch_voucher(inp: u64, n: u64, si: u64, cum32: u64) -> u64 {
    if np_arg_bytes(ch_raw, n, si) == 0 {
        return np_rev_empty();
    }
    let dg = ch_bw(26);
    let r = ch_digest(ch_id, cum32, dg);
    if r != NP_OK {
        return r;
    }
    let who = ch_bw(27);
    r = np_sig_recover(dg, np_dp, np_dn, who);
    // recover's errors all map to InvalidSignature, OutOfGas from its
    // base verification charge included (np_use spends nothing on failure,
    // as GasTracker::deduct_gas)
    if r == NP_REV || r == NP_OOG {
        return np_rev(CH_E_INVALID_SIG);
    }
    if r != NP_OK {
        return r;
    }
    let exp = ch_signer(inp);
    if hd_iszero(exp, 20) {
        exp = ch_payer(inp);
    }
    if hd_eq(who, exp, 20) == 0 {
        return np_rev(CH_E_INVALID_SIG);
    }
    return NP_OK;
}

// ensure_payee_or_operator(caller).
fn ch_payee_or_op(inp: u64, caller20: u64) -> u64 {
    if hd_eq(caller20, ch_payee(inp), 20) {
        return NP_OK;
    }
    if hd_iszero(ch_oper(inp), 20) == 0 && hd_eq(caller20, ch_oper(inp), 20) {
        return NP_OK;
    }
    return np_rev(CH_E_NOT_PAYEE_OP);
}

// credit_channel_storage_slots(payer, slots).
fn ch_credit_slots(payer20: u64, slots: u64) -> u64 {
    if slots == 0 {
        return NP_OK;
    }
    let k = ch_bw(28);
    hd_map(k, payer20, 20, 1);
    let v = ch_bw(29);
    let r = np_sload(ch_a, k, v);
    if r != NP_OK {
        return r;
    }
    let cur = np_be(v + 24, 8);
    let up = wadd(cur, slots);
    if up < cur {
        up = TP_MAX;
    }
    hd_zero(v, 24);
    hd_put64be(v + 24, up);
    if cur != 0 {
        return np_sstore(ch_a, k, v);
    }
    // with_budget(self, 1, write): Direct with budget 1, measure, back to Preserve
    r = ch_credit_mode(ch_a, 2, 1);
    if r != NP_OK {
        return r;
    }
    r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    let before = ch_bal;
    r = np_sstore(ch_a, k, v);
    if r != NP_OK {
        return r;
    }
    r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    let after = ch_bal;
    r = ch_credit_mode(ch_a, 1, 0);
    if r != NP_OK {
        return r;
    }
    if before != wadd(after, 1) {      // after + 1 cannot wrap: the clear minted 1
        return np_uns(84);  // Fatal in the reference; unreachable: the clear minted 1, the write spends 1
    }
    return NP_OK;
}

// delete_channel_state_and_credit_payer(ch_id, payer).
fn ch_delete(payer20: u64) -> u64 {
    let z = ch_bw(30);
    hd_zero(z, 32);
    if gas_tempo < Fork.T7 {
        return np_sstore(ch_a, ch_sk, z);
    }
    let r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    let before = ch_bal;
    r = np_sstore(ch_a, ch_sk, z);
    if r != NP_OK {
        return r;
    }
    r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    if ch_bal < before {
        return np_uns(85);   // Fatal in the reference; unreachable: a clear only mints
    }
    return ch_credit_slots(payer20, ch_bal - before);
}

// ---- operations ---------------------------------------------------------------
// T12+ moves tokens with channel_reserve_transfer after the policy checks;
// before T12 each operation keeps its legacy order: ensure_authorized_as,
// the state write or delete, then TIP20 transfer(self, ...) (settle, close,
// withdraw) or system_transfer_from (topUp).

// ensure_authorized_as([(who, role)]) on token tok.
fn ch_auth_as(tok: u64, who20: u64, role: u64) -> u64 {
    let r = np_policy_id(tok);
    if r != NP_OK {
        return r;
    }
    r = np_auth_as(np_pid, who20, role);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// TIP20 transfer(self, {to, amount}): the reserve sends amount word.
fn ch_send(tok: u64, to20: u64, amount: u64) -> u64 {
    return np_t20_transfer(tok, ch_a, 0, to20, amount, 0, 0);
}

// Common prologue: preserve, channel id, existing state.
fn ch_prologue(inp: u64) -> u64 {
    let r = ch_preserve();
    if r != NP_OK {
        return r;
    }
    r = ch_compute_id(ch_d(inp, 0));
    if r != NP_OK {
        return r;
    }
    r = ch_load();
    if r != NP_OK {
        return r;
    }
    if ch_exists() == 0 {
        return np_rev(CH_E_NOT_FOUND);
    }
    return NP_OK;
}

fn ch_top_up(caller20: u64, inp: u64) -> u64 {
    let r = ch_prologue(inp);
    if r != NP_OK {
        return r;
    }
    let payer = ch_payer(inp);
    if hd_eq(caller20, payer, 20) == 0 {
        return np_rev(CH_E_NOT_PAYER);
    }
    let add = np_tw(50);
    w_from_be(add, np_arg(inp, 7), 0, 32);
    let had = ch_close_at() != 0;
    if w_is_zero(add) && had == 0 {
        np_out_len = 0;
        return NP_OK;
    }
    let dep = np_tw(51);
    ch_deposit(dep);
    if w_is_zero(add) == 0 {
        // ensure_voucher_signer_active(expected_signer(descriptor))
        let sg = ch_signer(inp);
        if hd_iszero(sg, 20) {
            sg = payer;
        }
        r = np_retired_root(sg);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev_addr(CH_E_ROOT_RETIRED, sg);
        }
        w_add(dep, dep, add);
        if ch_fits96(dep) == 0 {
            return np_rev(CH_E_OVERFLOW);
        }
        ch_put96(8, dep);
        let tok = ch_token(inp);
        r = ch_tok_ok(tok);
        if r != NP_OK {
            return r;
        }
        r = np_t20_recipient(ch_payee(inp));             // Recipient::resolve(payee)
        if r != NP_OK {
            return r;
        }
        let payee = ch_target(ch_payee(inp));
        if gas_tempo >= Fork.T12 {
            r = ch_xfer_auth(tok, caller20, payee);
            if r != NP_OK {
                return r;
            }
            r = ch_recv_auth(tok, ch_rps(caller20), payee);
            if r != NP_OK {
                return r;
            }
            r = ch_crt(tok, caller20, ch_a, add, caller20);
            if r != NP_OK {
                return r;
            }
        } else {
            r = ch_auth_as(tok, payee, NP_ROLE_RECIPIENT);
            if r != NP_OK {
                return r;
            }
            // system_transfer_from(self, payer, additional)
            r = np_t20_validate(tok, 0, caller20, ch_a, add);
            if r != NP_OK {
                return r;
            }
            r = np_t20_move(tok, caller20, ch_a, add);
            if r != NP_OK {
                return r;
            }
        }
    }
    if had {
        hd_zero(ch_st + 4, 4);
    }
    r = np_sstore(ch_a, ch_sk, ch_st);
    if r != NP_OK {
        return r;
    }
    if had {
        r = ch_emit(ch_t_cancel, payer, ch_payee(inp), ch_b, 0);
        if r != NP_OK {
            return r;
        }
    }
    let d = ch_b + 640;
    w_to_be(d, 0, add);
    w_to_be(d, 32, dep);
    r = ch_emit(ch_t_topup, payer, ch_payee(inp), d, 64);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

fn ch_request_close(caller20: u64, inp: u64) -> u64 {
    let r = ch_prologue(inp);
    if r != NP_OK {
        return r;
    }
    let payer = ch_payer(inp);
    if hd_eq(caller20, payer, 20) == 0 {
        return np_rev(CH_E_NOT_PAYER);
    }
    np_out_len = 0;
    if ch_close_at() != 0 {
        return NP_OK;
    }
    let now = load64(np_env + BE_TIMESTAMP);
    let n32 = now;
    if n32 > 4294967295 {
        n32 = 4294967295;
    }
    store8(ch_st + 4, (n32 >> 24) & 255);
    store8(ch_st + 5, (n32 >> 16) & 255);
    store8(ch_st + 6, (n32 >> 8) & 255);
    store8(ch_st + 7, n32 & 255);
    r = np_sstore(ch_a, ch_sk, ch_st);
    if r != NP_OK {
        return r;
    }
    let d = ch_b + 640;
    hd_zero(d, 24);
    hd_put64be(d + 24, now + CH_GRACE);
    r = ch_emit(ch_t_closereq, payer, ch_payee(inp), d, 32);
    np_out_len = 0;
    return r;
}

fn ch_settle(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = ch_prologue(inp);
    if r != NP_OK {
        return r;
    }
    r = ch_payee_or_op(inp, caller20);
    if r != NP_OK {
        return r;
    }
    let cum = np_tw(50);
    w_from_be(cum, np_arg(inp, 7), 0, 32);
    let dep = np_tw(51);
    ch_deposit(dep);
    let set = np_tw(52);
    ch_settled(set);
    if w_gt(cum, dep) {
        return np_rev(CH_E_EXCEEDS);
    }
    if w_gt(cum, set) == 0 {
        return np_rev(CH_E_NOT_INCREASING);
    }
    r = ch_voucher(inp, n, 8, np_arg(inp, 7));
    if r != NP_OK {
        return r;
    }
    let delta = np_tw(53);
    w_sub(delta, cum, set);
    let tok = ch_token(inp);
    r = ch_tok_ok(tok);
    if r != NP_OK {
        return r;
    }
    let payer = ch_payer(inp);
    let payee = ch_payee(inp);
    if gas_tempo >= Fork.T12 {
        r = ch_payout(tok, payee, delta, ch_rps(payer), payer);
        if r != NP_OK {
            return r;
        }
        ch_put96(20, cum);
        r = np_sstore(ch_a, ch_sk, ch_st);
        if r != NP_OK {
            return r;
        }
    } else {
        r = ch_auth_as(tok, payer, NP_ROLE_SENDER);
        if r != NP_OK {
            return r;
        }
        ch_put96(20, cum);
        r = np_sstore(ch_a, ch_sk, ch_st);
        if r != NP_OK {
            return r;
        }
        r = ch_send(tok, payee, delta);
        if r != NP_OK {
            return r;
        }
    }
    let d = ch_b + 640;
    w_to_be(d, 0, cum);
    w_to_be(d, 32, delta);
    w_to_be(d, 64, cum);
    r = ch_emit(ch_t_settled, payer, payee, d, 96);
    np_out_len = 0;
    return r;
}

fn ch_close(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = ch_prologue(inp);
    if r != NP_OK {
        return r;
    }
    r = ch_payee_or_op(inp, caller20);
    if r != NP_OK {
        return r;
    }
    let cum = np_tw(50);
    w_from_be(cum, np_arg(inp, 7), 0, 32);
    let cap = np_tw(54);
    w_from_be(cap, np_arg(inp, 8), 0, 32);
    let dep = np_tw(51);
    ch_deposit(dep);
    let set = np_tw(52);
    ch_settled(set);
    if w_lt(cap, set) || w_gt(cap, cum) {
        return np_rev(CH_E_CAPTURE);
    }
    if w_gt(cap, dep) {
        return np_rev(CH_E_EXCEEDS);
    }
    if w_gt(cap, set) {
        r = ch_voucher(inp, n, 9, np_arg(inp, 7));
        if r != NP_OK {
            return r;
        }
    }
    let delta = np_tw(53);
    w_sub(delta, cap, set);
    let refund = np_tw(55);
    w_sub(refund, dep, cap);
    let tok = ch_token(inp);
    let payer = ch_payer(inp);
    let payee = ch_payee(inp);
    if gas_tempo < Fork.T12 {
        r = ch_delete(payer);
        if r != NP_OK {
            return r;
        }
        r = ch_tok_ok(tok);
        if r != NP_OK {
            return r;
        }
        if w_is_zero(delta) == 0 {
            r = ch_auth_as(tok, payer, NP_ROLE_SENDER);
            if r != NP_OK {
                return r;
            }
            r = ch_send(tok, payee, delta);
            if r != NP_OK {
                return r;
            }
        }
        if w_is_zero(refund) == 0 {
            r = ch_send(tok, payer, refund);
            if r != NP_OK {
                return r;
            }
        }
        return ch_closed_ev(payer, payee, cap, refund);
    }
    r = ch_tok_ok(tok);
    if r != NP_OK {
        return r;
    }
    if w_is_zero(delta) == 0 {
        r = ch_payout(tok, payee, delta, ch_rps(payer), payer);
        if r != NP_OK {
            return r;
        }
    }
    if w_is_zero(refund) == 0 {
        r = ch_payout(tok, payer, refund, ch_a, 0);
        if r != NP_OK {
            return r;
        }
    }
    r = ch_delete(payer);
    if r != NP_OK {
        return r;
    }
    return ch_closed_ev(payer, payee, cap, refund);
}

// ChannelClosed(id, payer, payee; settledToPayee, refundedToPayer).
fn ch_closed_ev(payer20: u64, payee20: u64, settled: u64, refund: u64) -> u64 {
    let d = ch_b + 640;
    w_to_be(d, 0, settled);
    w_to_be(d, 32, refund);
    let r = ch_emit(ch_t_closed, payer20, payee20, d, 64);
    np_out_len = 0;
    return r;
}

fn ch_withdraw(caller20: u64, inp: u64) -> u64 {
    let r = ch_prologue(inp);
    if r != NP_OK {
        return r;
    }
    let payer = ch_payer(inp);
    if hd_eq(caller20, payer, 20) == 0 {
        return np_rev(CH_E_NOT_PAYER);
    }
    let at = ch_close_at();
    if at == 0 || load64(np_env + BE_TIMESTAMP) < at + CH_GRACE {
        return np_rev(CH_E_NOT_READY);
    }
    let dep = np_tw(51);
    ch_deposit(dep);
    let set = np_tw(52);
    ch_settled(set);
    let refund = np_tw(55);
    w_sub(refund, dep, set);
    if gas_tempo < Fork.T12 {
        r = ch_delete(payer);
        if r != NP_OK {
            return r;
        }
        if w_is_zero(refund) == 0 {
            let t = ch_token(inp);
            r = ch_tok_ok(t);
            if r != NP_OK {
                return r;
            }
            r = ch_send(t, payer, refund);
            if r != NP_OK {
                return r;
            }
        }
        return ch_closed_ev(payer, ch_payee(inp), set, refund);
    }
    if w_is_zero(refund) == 0 {
        let tok = ch_token(inp);
        r = ch_tok_ok(tok);
        if r != NP_OK {
            return r;
        }
        r = ch_payout(tok, payer, refund, ch_a, 0);
        if r != NP_OK {
            return r;
        }
    }
    r = ch_delete(payer);
    if r != NP_OK {
        return r;
    }
    return ch_closed_ev(payer, ch_payee(inp), set, refund);
}

// State words (settled, deposit, closeRequestedAt) of ch_st at out.
fn ch_state_out(out: u64) -> u64 {
    hd_zero(out, 96);
    hd_copy(out + 20, ch_st + 20, 12);
    hd_copy(out + 52, ch_st + 8, 12);
    hd_copy(out + 92, ch_st + 4, 4);
    return 0;
}

// ---- open ----------------------------------------------------------------------

// Handler-seeded open context (channel_open_context_hash, transient slot 3):
// keccak256(encode_for_signing || sender) of the current transaction from
// handler.tl hd_chctx_get. Only open reads it, so the node keeps it outside
// the transient journal and charges the t_read here.

const CH_E_INVALID_PAYEE = 0xb387a238;
const CH_E_ZERO_DEPOSIT = 0x56316e87;
const CH_E_NO_CTX = 0x102f04a9;
const CH_E_EXISTS = 0x0ec0f149;
const CH_CODEBUG = 0;     // 1: CO/COR lines per open (tests/node/chan)

var ch_t_opened: u64;
var ch_ow: u64;          // 7 id words (224) + event data (192)

// write_channel_state_spending_credit(payer, ch_id slot ch_sk, ch_st).
fn ch_write_spending(payer20: u64) -> u64 {
    if gas_tempo < Fork.T7 {
        return np_sstore(ch_a, ch_sk, ch_st);
    }
    let k = ch_bw(18);
    hd_map(k, payer20, 20, 1);
    let v = ch_bw(19);
    let r = np_sload(ch_a, k, v);
    if r != NP_OK {
        return r;
    }
    let cur = np_be(v + 24, 8);
    if cur == 0 {
        return np_sstore(ch_a, ch_sk, ch_st);
    }
    hd_zero(v, 32);
    r = np_sstore(ch_a, k, v);
    if r != NP_OK {
        return r;
    }
    // with_budget(self, cur, write): Direct with budget cur, measure, Preserve
    r = ch_credit_mode(ch_a, 2, cur);
    if r != NP_OK {
        return r;
    }
    r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    let before = ch_bal;
    let wr = np_sstore(ch_a, ch_sk, ch_st);
    if wr == NP_OOG {
        return wr;
    }
    r = ch_credit_balance(ch_a);
    if r != NP_OK {
        return r;
    }
    let after = ch_bal;
    r = ch_credit_mode(ch_a, 1, 0);
    if r != NP_OK {
        return r;
    }
    if wr != NP_OK {
        return wr;
    }
    let spent = 0;
    if after < before {
        spent = before - after;
    }
    if spent != 1 {
        return np_uns(89);  // Fatal in the reference; unreachable: a fresh slot spends exactly 1
    }
    return ch_credit_slots(payer20, cur - spent);
}

// open(payee, operator, token, uint96 deposit, bytes32 salt, authorizedSigner).
fn ch_open(caller20: u64, inp: u64) -> u64 {
    let r = ch_preserve();
    if r != NP_OK {
        return r;
    }
    let payee = np_arg_addr(inp, 0);
    let oper = np_arg_addr(inp, 1);
    let tok = np_arg_addr(inp, 2);
    let signer = np_arg_addr(inp, 5);
    if hd_iszero(payee, 20) || np_is_tip20(payee) || (np_is_virtual(payee) && (hd_iszero(oper, 20) || np_is_virtual(oper))) {
        return np_rev(CH_E_INVALID_PAYEE);
    }
    r = ch_tok_ok(tok);
    if r != NP_OK {
        return r;
    }
    let dep = np_tw(51);
    w_from_be(dep, np_arg(inp, 3), 0, 32);
    if w_is_zero(dep) {
        return np_rev(CH_E_ZERO_DEPOSIT);
    }
    // ensure_voucher_signer_active(authorizedSigner, else msg_sender)
    let sg = signer;
    if hd_iszero(sg, 20) {
        sg = caller20;
    }
    r = np_retired_root(sg);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return np_rev_addr(CH_E_ROOT_RETIRED, sg);
    }
    // enclosing_channel_open_context_hash: t_read of slot 3
    r = np_use(gp(GP_WARM));
    if r != NP_OK {
        return r;
    }
    let ctx = hd_chctx_get();
    if hd_iszero(ctx, 32) {
        return np_rev(CH_E_NO_CTX);
    }
    let w = ch_ow;
    hd_zero(w, 12);
    hd_copy(w + 12, caller20, 20);
    hd_copy(w + 32, np_arg(inp, 0), 32);
    hd_copy(w + 64, np_arg(inp, 1), 32);
    hd_copy(w + 96, np_arg(inp, 2), 32);
    hd_copy(w + 128, np_arg(inp, 4), 32);
    hd_copy(w + 160, np_arg(inp, 5), 32);
    hd_copy(w + 192, ctx, 32);
    r = ch_compute_id(w);
    if r != NP_OK {
        return r;
    }
    r = ch_load();
    if r != NP_OK {
        return r;
    }
    if CH_CODEBUG == 1 {
        // "CO <block> <token> <payer> <state slot> <balance slot> <deposit>
        // <payer balance now>" (unmetered read)
        let bk = ch_bw(15);
        np_bal_slot(bk, caller20);
        let bv = ch_bw(14);
        w_to_be(bv, 0, sx_ent(hd_ent(tok, bk)) + 40);
        put(67); put(79); put(32); put_num(load64(np_env + BE_NUMBER)); put(32);
        hd_phex(tok, 20); put(32); hd_phex(caller20, 20); put(32);
        hd_phex(ch_sk, 32); put(32); hd_phex(bk, 32); put(32);
        hd_phex(np_arg(inp, 3), 32); put(32); hd_phex(bv, 32); put(10);
    }
    if ch_exists() {
        return np_rev(CH_E_EXISTS);
    }
    let tk = ch_bw(16);
    hd_map(tk, ch_id, 32, 2);
    let tv = ch_bw(17);
    r = np_tload(ch_a, tk, tv);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(tv, 32) == 0 {
        return np_rev(CH_E_EXISTS);
    }
    r = np_t20_recipient(payee);                       // Recipient::resolve(payee)
    if r != NP_OK {
        return r;
    }
    let pt = ch_target(payee);
    if gas_tempo >= Fork.T12 {
        r = ch_xfer_auth(tok, caller20, pt);
        if r != NP_OK {
            return r;
        }
        r = ch_recv_auth(tok, caller20, pt);
        if r != NP_OK {
            return r;
        }
        r = ch_crt(tok, caller20, ch_a, dep, caller20);
        if r != NP_OK {
            return r;
        }
    } else {
        // ensure_authorized_as([(payee, Recipient)])
        r = np_policy_id(tok);
        if r != NP_OK {
            return r;
        }
        r = np_auth_as(np_pid, pt, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(E_POLICY_FORBIDS);
        }
        // system_transfer_from(self, payer, deposit); the reserve is on the
        // T5+ implicit approval list
        r = np_t20_validate(tok, 0, caller20, ch_a, dep);
        if r != NP_OK {
            return r;
        }
        r = np_t20_move(tok, caller20, ch_a, dep);
        if r != NP_OK {
            return r;
        }
    }
    hd_zero(ch_st, 32);
    ch_put96(8, dep);
    if gas_tempo >= Fork.T12 {
        store8(ch_st + 3, 1);
    }
    r = ch_write_spending(caller20);
    if r != NP_OK {
        return r;
    }
    hd_zero(tv, 31);
    store8(tv + 31, 1);
    r = ch_tstore(ch_a, tk, tv);
    if r != NP_OK {
        return r;
    }
    // ChannelOpened(id, payer, payee; operator, token, signer, salt, hash, deposit)
    let d = ch_ow + 224;
    hd_copy(d, np_arg(inp, 1), 32);
    hd_copy(d + 32, np_arg(inp, 2), 32);
    hd_copy(d + 64, np_arg(inp, 5), 32);
    hd_copy(d + 96, np_arg(inp, 4), 32);
    hd_copy(d + 128, ctx, 32);
    hd_copy(d + 160, np_arg(inp, 3), 32);
    r = ch_emit(ch_t_opened, caller20, payee, d, 192);
    if r != NP_OK {
        return r;
    }
    return np_ret32(ch_id);
}

// ---- dispatch ------------------------------------------------------------------

fn np_chan(caller20: u64, inp: u64, n: u64) -> u64 {
    ch_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_CHAN, inp, n) == 0 {
        return np_rev_empty();
    }
    inp = ch_canon(inp, n, sel);
    if sel == 0xdc48471e || sel == 0x675402e5 || sel == 0x97fb5104 || sel == 0x73b57f74 || sel == 0x41e2c664 {
        let na = 7;
        if sel == 0xdc48471e { na = 8; }
        if sel == 0x97fb5104 { na = 9; }
        if sel == 0x73b57f74 { na = 10; }
        if np_need(n, na) == 0 || ch_desc_ok(inp) == 0 {
            return np_rev_empty();
        }
        if na >= 8 && ch_u96_ok(inp, 7) == 0 {
            return np_rev_empty();
        }
        if sel == 0x73b57f74 && ch_u96_ok(inp, 8) == 0 {
            return np_rev_empty();
        }
        // the whole call decodes before anything runs: the voucher
        // signature's bytes (settle head 8, close head 9) too, even when
        // close skips the voucher
        if sel == 0x97fb5104 && np_arg_bytes(ch_raw, n, 8) == 0 {
            return np_rev_empty();
        }
        if sel == 0x73b57f74 && np_arg_bytes(ch_raw, n, 9) == 0 {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        if sel == 0xdc48471e { return ch_top_up(caller20, inp); }
        if sel == 0x675402e5 { return ch_request_close(caller20, inp); }
        if sel == 0x97fb5104 { return ch_settle(caller20, inp, n); }
        if sel == 0x73b57f74 { return ch_close(caller20, inp, n); }
        return ch_withdraw(caller20, inp);
    }
    if sel == 0xedc53b00 {
        // open(payee, operator, token, deposit, salt, authorizedSigner), all forks
        if np_need(n, 6) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 || np_arg_addr_ok(inp, 5) == 0 || ch_u96_ok(inp, 3) == 0 {
            return np_rev_empty();
        }
        r = np_mut();                           // mutate: static calls rejected
        if r != NP_OK {
            return r;
        }
        r = ch_open(caller20, inp);
        if CH_CODEBUG == 1 && r == NP_REV {
            // "COR <block> <revert selector>" (tests/node/chan)
            put(67); put(79); put(82); put(32); put_num(load64(np_env + BE_NUMBER)); put(32);
            hd_phex(np_o(), 4); put(10);
        }
        return r;
    }
    if sel == 0xd18da8b1 {
        // getChannelState(bytes32)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        hd_copy(ch_id, np_arg(inp, 0), 32);
        r = ch_load();
        if r != NP_OK {
            return r;
        }
        ch_state_out(np_o());
        np_out_len = 96;
        return NP_OK;
    }
    if sel == 0xeef95313 {
        // getChannel(descriptor)
        if np_need(n, 7) == 0 || ch_desc_ok(inp) == 0 {
            return np_rev_empty();
        }
        r = ch_compute_id(ch_d(inp, 0));
        if r != NP_OK {
            return r;
        }
        r = ch_load();
        if r != NP_OK {
            return r;
        }
        let npo1 = np_o();
        hd_copy(npo1, ch_d(inp, 0), 224);
        ch_state_out(npo1 + 224);
        np_out_len = 320;
        return NP_OK;
    }
    if sel == 0x4d65338b && gas_tempo >= Fork.T7 {
        // storageCredits(address)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let k = ch_bw(28);
        hd_map(k, np_arg_addr(inp, 0), 20, 1);
        r = np_sload(ch_a, k, ch_bw(29));
        if r != NP_OK {
            return r;
        }
        return np_ret32(ch_bw(29));
    }
    if sel == 0x185eeeac {
        // computeChannelId(payer, payee, operator, token, salt, signer, nonceHash)
        if np_need(n, 7) == 0 || ch_desc_ok(inp) == 0 {
            return np_rev_empty();
        }
        r = ch_compute_id(ch_d(inp, 0));
        if r != NP_OK {
            return r;
        }
        return np_ret32(ch_id);
    }
    if sel == 0xf698da25 {
        // domainSeparator()
        r = ch_domain(ch_bw(31));
        if r != NP_OK {
            return r;
        }
        return np_ret32(ch_bw(31));
    }
    if sel == 0x956c8327 {
        return np_ret64(900);                   // CLOSE_GRACE_PERIOD()
    }
    if sel == 0x94739e87 {
        return np_ret32(ch_vth);                // VOUCHER_TYPEHASH()
    }
    if sel == 0xf3b349e8 {
        // getVoucherDigest(bytes32 channelId, uint96 cumulativeAmount)
        if np_need(n, 2) == 0 || ch_u96_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = ch_digest(np_arg(inp, 0), np_arg(inp, 1), ch_bw(31));
        if r != NP_OK {
            return r;
        }
        return np_ret32(ch_bw(31));
    }
    if sel == 0xd1f4cda2 {
        // getChannelStatesBatch(bytes32[]) -> ChannelState[] (3 words each)
        if np_need(n, 1) == 0 || hd_iszero(np_arg(inp, 0), 24) == 0 {
            return np_rev_empty();
        }
        let off = np_be(np_arg(inp, 0) + 24, 8);
        if off > n - 4 || n - 4 - off < 32 || hd_iszero(inp + 4 + off, 24) == 0 {
            return np_rev_empty();
        }
        let cnt = np_be(inp + 4 + off + 24, 8);
        if cnt > (n - 4 - off - 32) / 32 {
            return np_rev_empty();
        }
        if 64 + 96 * cnt > NP_OUTCAP {
            // past the output buffer: unreachable, 174763+ ids need ~5.6 MB
            // of calldata and 17M+ gas of warm SLOADs, above the per-tx gas cap
            return np_uns(88);
        }
        let i = 0;
        while i < cnt fuel 174763 {             // NP_OUTCAP / 96 + 1
            hd_copy(ch_id, inp + 4 + off + 32 + 32 * i, 32);
            r = ch_load();
            if r != NP_OK {
                return r;
            }
            ch_state_out(np_o() + 64 + 96 * i);
            i = i + 1;
        }
        let npo2 = np_o();
        hd_zero(npo2, 64);
        store8(npo2 + 31, 32);
        hd_put64be(npo2 + 56, cnt);
        np_out_len = 64 + 96 * cnt;
        return NP_OK;
    }
    return np_unknown_sel(sel);
}

@legacy;
