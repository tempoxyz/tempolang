// node pc_guard.tl: ReceivePolicyGuard (TIP-1028) at 0xB10C.. (T6+).
// Reference: tempoxyz/tempo crates/precompiles/src/receive_policy_guard/
// {mod.rs,dispatch.rs}, tip20/mod.rs validate_inbound_or_block and
// release_blocked_funds, crates/contracts/src/precompiles/
// receive_policy_guard.rs (ClaimReceiptV1, events, errors).
// Layout: nonce u64 slot 0, balances mapping(bytes32 => uint256) slot 1,
// keyed by keccak(abi_encode(ClaimReceiptV1)), the 10-word static struct
// (version 1, token, recoveryAuthority, originator, recipient, blockedAt,
// blockedNonce, blockedReason, kind, memo), metered 30 + 6 per word.
//
// A blocked inbound TIP-20 transfer or mint (pc_tip20.tl np_t20_inbound,
// T6+) leaves gd_pend set with the originator, receiver, reason and
// recovery authority; the transfer or mint then moves the funds to the
// guard and calls gd_store (store_blocked: next nonce, receipt balance,
// TransferBlocked).
//
// Also TIP-403 setReceivePolicy, receivePolicy and validateReceivePolicy
// (the policies the guard enforces; see the end).
//
// Modelled: balanceOf, claim (resume and reroute), burnBlockedReceipt,
// virtual recipients, receipts with dirty ABI words.

const GD_E_INVALID_RECEIPT = 0xc0098aac;
const GD_E_INVALID_CLAIM_ADDR = 0x1f842a90;
const GD_E_UNAUTHORIZED = 0x5c4aa7dc;

var gd_inited: u64;
var gd_b: u64;           // 1024 scratch bytes
var gd_rc: u64;          // receipt, 320 bytes
var gd_t_blocked: u64;
var gd_t_claimed: u64;
var gd_t_burned: u64;
var gd_pend: u64;        // 1: an inbound was blocked and waits for gd_store
var gd_orig: u64;        // 20
var gd_to: u64;          // 20
var gd_rec: u64;         // 20, recovery authority
var gd_virt: u64;        // 20, the virtual recipient of a blocked inbound (gd_hasv = 1)
var gd_hasv: u64;
var gd_recv: u64;        // 32, the receipt's receiver after resolve_recipient
var gd_reason: u64;

@once fn gd_init() -> u64 {
    if gd_inited == 1 {
        return 0;
    }
    gd_inited = 1;
    gd_b = nd_alloc(1024);
    gd_rc = nd_alloc(320);
    gd_orig = nd_alloc(32);
    gd_to = nd_alloc(32);
    gd_rec = nd_alloc(32);
    gd_virt = nd_alloc(32);
    gd_recv = nd_alloc(32);
    gd_t_blocked = np_c32(0x361d86e46fd139dc, 0x3eac4148f16b5359, 0x7f0f8ddd9aba772a, 0xae0034bda5531b1c);
    gd_t_claimed = np_c32(0xdfa88f3774430fdb, 0x1d282219332a6632, 0x36ccc8035ba8b9e0, 0xdf856b374a5db085);
    gd_t_burned = np_c32(0x61d14663748cd685, 0xc80a8434fc260ea4, 0xf4b27e213768b943, 0x75aa33b3985bf952);
    return 0;
}

@trusted("word k of gd_b, gd_init: arena_alloc(1024); k <= 15; before the init gd_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 15) fn gd_bw(k: u64) -> u64 {
    return gd_b + 32 * k;      // k < 16 (gd_b + 512.. is event data)
}

// check_receive_policy blocked orig20 -> to20: np_recv_reason, np_recv_mode
// and, in third-party mode, the recovery word np_recv_policy left at np_pb(57).
fn gd_block(orig20: u64, to20: u64) -> u64 {
    gd_init();
    gd_pend = 1;
    hd_copy(gd_orig, orig20, 20);
    hd_copy(gd_to, to20, 20);
    gd_hasv = 0;
    if np_rv && to20 == np_rv_m {
        gd_hasv = 1;                 // the receipt names the virtual address
        hd_copy(gd_virt, np_rv_v, 20);
    }
    gd_reason = np_recv_reason;
    hd_zero(gd_rec, 20);
    if np_recv_mode == 1 {
        hd_copy(gd_rec, to20, 20);
    }
    if np_recv_mode == 2 {
        hd_copy(gd_rec, np_pb(57) + 12, 20);
    }
    return NP_OK;
}

// receipt_key: storage.keccak256 of the receipt at gd_rc, as the balances
// slot into out32.
fn gd_key(out32: u64) -> u64 {
    let r = np_use(30 + 6 * 10);
    if r != NP_OK {
        return r;
    }
    let h = gd_bw(15);
    keccak256(gd_rc, 320, h);
    hd_map(out32, h, 32, 1);
    return NP_OK;
}

// store_blocked(token, originator, to, recovery, amount word, reason, kind,
// memo32 or 0) for the pending block.
fn gd_store(tok: u64, amount: u64, kind: u64, memo32: u64) -> u64 {
    gd_pend = 0;
    let k = gd_bw(0);
    let v = gd_bw(1);
    np_u64_32(k, 0);
    let r = np_sload(np_a_guard, k, v);
    if r != NP_OK {
        return r;
    }
    let nonce = np_be(v + 24, 8);
    if nonce == 0 {
        nonce = 1;
    }
    if nonce == 0xffffffffffffffff {
        return fe_panic();
    }
    np_u64_32(v, nonce + 1);
    r = np_sstore(np_a_guard, k, v);
    if r != NP_OK {
        return r;
    }
    let at = load64(np_env + BE_TIMESTAMP);
    let rc = gd_rc;
    hd_zero(rc, 320);
    store8(rc + 31, 1);
    hd_copy(rc + 44, tok, 20);
    hd_copy(rc + 76, gd_rec, 20);
    hd_copy(rc + 108, gd_orig, 20);
    if gd_hasv {
        hd_copy(rc + 140, gd_virt, 20);
    } else {
        hd_copy(rc + 140, gd_to, 20);
    }
    hd_put64be(rc + 184, at);
    hd_put64be(rc + 216, nonce);
    store8(rc + 255, gd_reason);
    store8(rc + 287, kind);
    if memo32 != 0 {
        hd_copy(rc + 288, memo32, 32);
    }
    let key = gd_bw(2);
    r = gd_key(key);
    if r != NP_OK {
        return r;
    }
    let av = gd_bw(3);
    w_to_be(av, 0, amount);
    r = np_sstore(np_a_guard, key, av);
    if r != NP_OK {
        return r;
    }
    // TransferBlocked(token indexed, receiver indexed, blockedNonce indexed,
    // amount, receiptVersion, receipt)
    let tp = gd_bw(4);
    hd_copy(tp, gd_t_blocked, 32);
    hd_zero(tp + 32, 96);
    hd_copy(tp + 44, tok, 20);
    hd_copy(tp + 76, gd_to, 20);
    hd_put64be(tp + 120, nonce);
    let d = gd_b + 512;
    hd_copy(d, av, 32);
    np_u64_32(d + 32, 1);
    np_u64_32(d + 64, 96);
    np_u64_32(d + 96, 320);
    hd_copy(d + 128, rc, 320);
    return np_emit(np_a_guard, 4, tp, d, 448);
}

// ClaimReceiptV1::try_from(bytes at np_dp/np_dn) into gd_rc: InvalidReceipt
// when short. SolType::abi_decode does not validate on any fork: version
// and blockedReason keep their low byte, the addresses their low 20 bytes,
// blockedAt and blockedNonce their low 8, a kind past MINT is __Invalid
// (255), and bytes past the 10 words are ignored. gd_rc holds the canonical
// re-encoding, which the key and the events use.
fn gd_receipt() -> u64 {
    if np_dn < 320 {
        return np_rev(GD_E_INVALID_RECEIPT);
    }
    let p = np_dp;
    let rc = gd_rc;
    hd_copy(rc, p, 320);
    hd_zero(rc, 31);
    let i = 1;
    while i < 5 fuel 4 {
        hd_zero(rc + 32 * i, 12);
        i = i + 1;
    }
    hd_zero(rc + 160, 24);
    hd_zero(rc + 192, 24);
    hd_zero(rc + 224, 31);
    hd_zero(rc + 256, 31);
    if load8(rc + 287) > 1 {
        store8(rc + 287, 0xff);
    }
    return NP_OK;
}

// ensure_transfer_authorized(from, to) under the token's policy (T2+
// short-circuit on the sender).
fn gd_xfer_auth(tok: u64, from20: u64, to20: u64) -> u64 {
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

// resolve_receipt: the receipt into gd_rc and its RecoveryMode into gd_mode
// (0 originator, 1 receiver, 2 third party).
var gd_mode: u64;

fn gd_resolve() -> u64 {
    let r = gd_receipt();
    if r != NP_OK {
        return r;
    }
    let rauth = gd_rc + 76;
    // resolve_recipient(receipt.recipient): a virtual recipient's master, an
    // unregistered one InvalidClaimAddress
    let recv = gd_recv;
    hd_zero(recv, 32);
    if gas_tempo >= Fork.T3 && np_is_virtual(gd_rc + 140) {
        r = np_reg_master(gd_rc + 140, recv + 12);
        if r == NP_OOG {
            // resolve_recipient(..).map_err(|_| invalid_claim_address()):
            // running out of gas at the registry read is a revert too,
            // keeping what the read already charged
            return np_rev(GD_E_INVALID_CLAIM_ADDR);
        }
        if r != NP_OK {
            return r;
        }
        if hd_iszero(recv + 12, 20) {
            return np_rev(GD_E_INVALID_CLAIM_ADDR);
        }
    } else {
        hd_copy(recv + 12, gd_rc + 140, 20);
    }
    recv = recv + 12;
    gd_mode = 2;
    if hd_iszero(rauth, 20) {
        gd_mode = 0;
    } else if hd_eq(rauth, recv, 20) {
        gd_mode = 1;
    }
    return NP_OK;
}

// burnBlockedReceipt(receipt).
fn gd_burn(caller20: u64) -> u64 {
    let r = gd_resolve();
    if r != NP_OK {
        return r;
    }
    let rc = gd_rc;
    let tok = rc + 44;
    let key = gd_bw(2);
    r = gd_key(key);
    if r != NP_OK {
        return r;
    }
    let av = gd_bw(3);
    r = np_sload(np_a_guard, key, av);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(av, 32) {
        return np_rev(GD_E_INVALID_RECEIPT);
    }
    let owner = gd_recv + 12;
    if gd_mode == 0 {
        owner = rc + 108;
    }
    if np_is_tip20(tok) == 0 {
        return np_uns(152);             // unreachable: a receipt of a non-TIP-20 has balance 0 (InvalidReceipt above)
    }
    let amount = np_tw(50);
    w_from_be(amount, av, 0, 32);
    r = np_t20_burn_blocked_x(tok, caller20, owner, amount, 0);
    if r != NP_OK {
        return r;
    }
    let z = gd_bw(5);
    hd_zero(z, 32);
    r = np_sstore(np_a_guard, key, z);
    if r != NP_OK {
        return r;
    }
    // ReceiptBurned(token, receiver, blockedNonce indexed; blockedAt,
    // receiptVersion, originator, recipient, recoveryAuthority, caller, amount)
    let tp = gd_bw(4);
    hd_copy(tp, gd_t_burned, 32);
    hd_copy(tp + 32, rc + 32, 32);
    hd_copy(tp + 64, gd_recv, 32);          // receiver (resolved)
    hd_copy(tp + 96, rc + 192, 32);
    let d = gd_b + 512;
    hd_copy(d, rc + 160, 32);
    hd_copy(d + 32, rc, 32);
    hd_copy(d + 64, rc + 96, 32);
    hd_copy(d + 96, rc + 128, 32);
    hd_copy(d + 128, rc + 64, 32);
    hd_zero(d + 160, 32);
    hd_copy(d + 172, caller20, 20);
    hd_copy(d + 192, av, 32);
    r = np_emit(np_a_guard, 4, tp, d, 224);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// claim(to, receipt).
fn gd_claim(caller20: u64, to20: u64) -> u64 {
    if hd_eq(to20, np_a_guard, 20) {
        return np_rev(GD_E_INVALID_CLAIM_ADDR);
    }
    let r = gd_resolve();
    if r != NP_OK {
        return r;
    }
    let rc = gd_rc;
    let tok = rc + 44;
    let rauth = rc + 76;
    let orig = rc + 108;
    let recv = gd_recv + 12;
    let mode = gd_mode;
    let auth = rauth;
    if mode == 0 {
        auth = orig;
    }
    if hd_eq(auth, caller20, 20) == 0 {
        return np_rev(GD_E_UNAUTHORIZED);
    }
    let key = gd_bw(2);
    r = gd_key(key);
    if r != NP_OK {
        return r;
    }
    let av = gd_bw(3);
    r = np_sload(np_a_guard, key, av);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(av, 32) {
        return np_rev(GD_E_INVALID_RECEIPT);
    }
    let z = gd_bw(5);
    hd_zero(z, 32);
    r = np_sstore(np_a_guard, key, z);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(tok) == 0 {
        return np_uns(152);             // unreachable: a receipt of a non-TIP-20 has balance 0 (InvalidReceipt above)
    }
    let amount = np_tw(50);
    w_from_be(amount, av, 0, 32);
    // release_blocked_funds
    r = np_t20_paused(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return np_rev(E_PAUSED);
    }
    // destination = Recipient::resolve(to): balances and policies use its
    // target, the reroute test the claim's own to
    r = np_t20_recipient(to20);
    if r != NP_OK {
        return r;
    }
    let dst = np_t20_rto(to20);
    r = np_t20_valid_to(dst);
    if r != NP_OK {
        return r;
    }
    if mode == 0 || hd_eq(to20, recv, 20) == 0 {
        let subj = recv;
        if mode == 0 {
            subj = orig;
        }
        r = gd_xfer_auth(tok, subj, dst);
        if r != NP_OK {
            return r;
        }
        r = np_recv_policy(tok, subj, dst);
        if r != NP_OK {
            return r;
        }
        if np_recv_reason != 0 {
            return np_rev(E_POLICY_FORBIDS);
        }
        if mode != 2 {
            r = np_kc_authorize(auth, tok, amount);
            if r != NP_OK {
                return r;
            }
        }
    } else {
        r = np_policy_id(tok);
        if r != NP_OK {
            return r;
        }
        r = np_auth_as(np_pid, dst, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(E_POLICY_FORBIDS);
        }
    }
    r = np_t20_move(tok, np_a_guard, dst, amount);
    if r != NP_OK {
        return r;
    }
    r = np_t20_hop(tok, amount);
    if r != NP_OK {
        return r;
    }
    // ReceiptClaimed(token, receiver, blockedNonce indexed; blockedAt,
    // receiptVersion, originator, recipient, recoveryAuthority, caller, to, amount)
    let tp = gd_bw(4);
    hd_copy(tp, gd_t_claimed, 32);
    hd_copy(tp + 32, rc + 32, 32);
    hd_copy(tp + 64, gd_recv, 32);          // receiver (resolved)
    hd_copy(tp + 96, rc + 192, 32);
    let d = gd_b + 512;
    hd_copy(d, rc + 160, 32);
    hd_copy(d + 32, rc, 32);
    hd_copy(d + 64, rc + 96, 32);
    hd_copy(d + 96, rc + 128, 32);
    hd_copy(d + 128, rc + 64, 32);
    hd_zero(d + 160, 64);
    hd_copy(d + 172, caller20, 20);
    hd_copy(d + 204, to20, 20);
    hd_copy(d + 224, av, 32);
    r = np_emit(np_a_guard, 4, tp, d, 256);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

fn np_guard(caller20: u64, inp: u64, n: u64) -> u64 {
    gd_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_GUARD, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel == 0x78415365 {
        // balanceOf(bytes receipt)
        if np_need(n, 1) == 0 || np_arg_bytes(inp, n, 0) == 0 {
            return np_rev_empty();
        }
        r = gd_receipt();
        if r != NP_OK {
            return r;
        }
        let key = gd_bw(2);
        r = gd_key(key);
        if r != NP_OK {
            return r;
        }
        let v = gd_bw(3);
        r = np_sload(np_a_guard, key, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if sel == 0xbb1757cf {
        // claim(address to, bytes receipt)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_bytes(inp, n, 1) == 0 {
            return np_rev_empty();
        }
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return gd_claim(caller20, np_arg_addr(inp, 0));
    }
    if sel == 0x96c1264c {
        // burnBlockedReceipt(bytes receipt)
        if np_need(n, 1) == 0 || np_arg_bytes(inp, n, 0) == 0 {
            return np_rev_empty();
        }
        let ms2 = np_mut();
        if ms2 != NP_OK {
            return ms2;
        }
        return gd_burn(caller20);
    }
    return np_unknown_sel(sel);
}

// ---- TIP-403 receive policies (tip403_registry/mod.rs set_receive_policy,
// receive_policy, validate_receive_policy; T6+) ----------------------------------
// receive_policies[account] at keccak(account . 3): config +0 (has byte 0,
// sender_policy_id u64 at 1, sender_policy_type 9, token_filter_id u64 at
// 10, token_filter_type 18, recovery_mode 19), recovery_address +1.
// Dispatched from pc_sys.tl np_tip403.

var gd_t_rpu: u64;       // ReceivePolicyUpdated(address,uint64,uint64,address)

// validate_receive_policy_id(pid): its policy type into np_pid, or a revert.
fn gd_recv_id(pid: u64) -> u64 {
    if pid < 2 {
        np_pid = pid;
        return NP_OK;
    }
    let r = np_403_counter();
    if r != NP_OK {
        return r;
    }
    if pid >= np_pid {
        return np_rev(0x720caa4f);           // PolicyNotFound()
    }
    let d = gd_bw(6);
    r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    if load8(d + 31) > 1 {
        return np_rev(0x83fbd1c6);           // InvalidReceivePolicyType()
    }
    np_pid = load8(d + 31);
    return NP_OK;
}

// gd_t_rpu and the constants made with it, on first use.
@once fn gd_t_rpu_once() -> u64 {
    if gd_t_rpu == 0 {
        gd_t_rpu = np_c32(0xf0d46e7e04f2bf4c, 0xc56ea683299f4145, 0xc2650ef690e276e0, 0x69bc2b806d68b2ea);
        
    }
    return 0;
}

// setReceivePolicy(senderPolicyId, tokenFilterId, recoveryAuthority).
fn gd_set_recv(caller20: u64, inp: u64, n: u64) -> u64 {
    gd_init();
    if np_need(n, 3) == 0 || np_arg_u64(inp, 0) == 0 || np_arg_u64(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 {
        return np_rev_empty();
    }
    let spid = np_be(wadd(np_arg(inp, 0), 24), 8);
    let tfid = np_be(wadd(np_arg(inp, 1), 24), 8);
    let ra = np_arg_addr(inp, 2);
    let ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    if np_is_virtual(caller20) {
        return np_rev(0x83d22f77);           // VirtualAddressNotAllowed()
    }
    let mode = 2;
    if hd_iszero(ra, 20) {
        mode = 0;
    } else if hd_eq(ra, caller20, 20) {
        mode = 1;
    }
    let aw = np_tw(51);
    w_from_be(aw, ra, 0, 20);
    if tp_is_precompile(aw) || np_is_virtual(ra) {
        return np_rev(0x9f78d2e3);           // InvalidRecoveryAuthority()
    }
    let r = gd_recv_id(spid);
    if r != NP_OK {
        return r;
    }
    let spt = np_pid;
    r = gd_recv_id(tfid);
    if r != NP_OK {
        return r;
    }
    let tft = np_pid;
    let c = gd_bw(7);
    hd_zero(c, 32);
    store8(c + 31, 1);
    hd_put64be(c + 23, spid);
    store8(c + 22, spt & 255);           // np_pid <= 1 after gd_recv_id's NP_OK
    hd_put64be(c + 14, tfid);
    store8(c + 13, tft & 255);
    store8(c + 12, mode);
    let k = gd_bw(8);
    hd_map(k, caller20, 20, 3);
    r = np_sstore(np_a_403, k, c);
    if r != NP_OK {
        return r;
    }
    let kw = np_tw(52);
    w_from_be(kw, k, 0, 32);
    let one = np_tw(53);
    w_set64(one, 1);
    w_add(kw, kw, one);
    w_to_be(k, 0, kw);
    let rv = gd_bw(9);
    hd_zero(rv, 32);
    if mode == 2 {
        hd_copy(rv + 12, ra, 20);
    }
    r = np_sstore(np_a_403, k, rv);
    if r != NP_OK {
        return r;
    }
    gd_t_rpu_once();
    let tp = gd_bw(4);
    hd_copy(tp, gd_t_rpu, 32);
    hd_zero(tp + 32, 32);
    hd_copy(tp + 44, caller20, 20);
    let d = gd_b + 512;
    np_u64_32(d, spid);
    np_u64_32(d + 32, tfid);
    hd_zero(d + 64, 32);
    hd_copy(d + 76, ra, 20);
    r = np_emit(np_a_403, 2, tp, d, 96);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// receivePolicy(account) -> (hasReceivePolicy, senderPolicyId,
// senderPolicyType, tokenFilterId, tokenFilterType, recoveryAuthority).
fn gd_recv_view(inp: u64, n: u64) -> u64 {
    gd_init();
    if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
        return np_rev_empty();
    }
    let acct = np_arg_addr(inp, 0);
    let k = gd_bw(8);
    hd_map(k, acct, 20, 3);
    let c = gd_bw(7);
    let r = np_sload(np_a_403, k, c);
    if r != NP_OK {
        return r;
    }
    if load8(c + 22) > 2 || load8(c + 13) > 2 {
        return np_rev(0x83fbd1c6);           // InvalidReceivePolicyType()
    }
    let mode = load8(c + 12);
    let rv = gd_bw(9);
    hd_zero(rv, 32);
    if mode == 1 {
        hd_copy(rv + 12, acct, 20);
    } else if mode == 2 {
        let kw = np_tw(52);
        w_from_be(kw, k, 0, 32);
        let one = np_tw(53);
        w_set64(one, 1);
        w_add(kw, kw, one);
        w_to_be(k, 0, kw);
        r = np_sload(np_a_403, k, rv);
        if r != NP_OK {
            return r;
        }
        hd_zero(rv, 12);
    } else if mode > 2 {
        return np_uns(154);             // unreachable: setReceivePolicy writes modes 0..2 (Rust: Panic(0x21))
    }
    let npo1 = np_o();
    hd_zero(npo1, 192);
    store8(npo1 + 31, load8(c + 31) != 0);
    hd_copy(npo1 + 56, c + 23, 8);
    store8(npo1 + 95, load8(c + 22));
    hd_copy(npo1 + 120, c + 14, 8);
    store8(npo1 + 159, load8(c + 13));
    hd_copy(npo1 + 160, rv, 32);
    np_out_len = 192;
    return NP_OK;
}

// validateReceivePolicy(token, sender, receiver) -> (authorized, blockedReason).
fn gd_validate_view(inp: u64, n: u64) -> u64 {
    if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 {
        return np_rev_empty();
    }
    let r = np_recv_policy(np_arg_addr(inp, 0), np_arg_addr(inp, 1), np_arg_addr(inp, 2));
    if r != NP_OK {
        return r;
    }
    let npo1 = np_o();
    hd_zero(npo1, 64);
    store8(npo1 + 31, np_recv_reason == 0);
    store8(npo1 + 63, np_recv_reason);
    np_out_len = 64;
    return NP_OK;
}
@legacy;
