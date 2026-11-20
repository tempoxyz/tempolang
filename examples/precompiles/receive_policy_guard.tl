// TIP-1028 ReceivePolicyGuard as a tl-ledger program: the state-changing
// surface of crates/precompiles/src/receive_policy_guard/{mod,dispatch}.rs in
// tempoxyz/tempo at 18679029 (T6+), for the receipts of one token.
//
// Ops -> reference (mod.rs):
//   store_blocked          ReceivePolicyGuard::store_blocked (+ next_receipt_nonce,
//                          receipt_key; pub(crate): TIP-20 calls it when a
//                          receive policy blocks an inbound transfer or mint)
//   claim                  claim (+ resolve_receipt, TIP20Token::release_blocked_funds)
//   burn_blocked_receipt   burn_blocked_receipt (+ TIP20Token::burn_blocked)
//
// Layout: nonce and balances[receipt key] are the reference's storage. A
// receipt is its key, keccak256(receipt.abi_encode()), a content hash over
// every field (token, recovery authority, originator, recipient, blocked_at,
// blocked_nonce, reason, kind, memo). escrowed is the guard's own balance of
// the token (balance[RECEIVE_POLICY_GUARD_ADDRESS] in tip20.tl): the token
// credits it in the same call that stores a receipt and debits it when a
// receipt is claimed or burned, so sum(balances) == escrowed is the guard's
// solvency, proved for every op.
//
// Conventions (as tip20.tl): sender is msg.sender; checks in the reference's
// order; events are not state; extern state is read-only input the guard
// does not own, as it stands when the op runs: this call's receipt decoding
// and recipient resolution, and the token's verdicts in release_blocked_funds
// and burn_blocked (pause, roles, TIP-403 and receive policies, access-key
// spending limits).
//
// WITNESS: the receipt's key is a hash of the receipt built with nonce
// max(nonce, 1); store_blocked takes it as key and checks it against the
// extern receipt_key[nonce] with WitnessMismatch, a variant the reference
// never returns. The key is fresh because the nonce is in it: the second
// witness check, balances[key] == 0, states that.
//
// Left out: the token's own ledger effects (tip20.tl's balance and
// total_supply moves); the escrow credit's overflow check stands for the
// token's (its supply is at most u128::MAX, so it never fires).

ledger receive_policy_guard;

const FIRST_NONCE: u64 = 1;
const RECEIVE_POLICY_GUARD_ADDRESS: address = 0xB10C000000000000000000000000000000000000;
const U64_MAX: u256 = 18446744073709551615;
// ITIP403Registry.BlockedReason: NONE 0, TOKEN_FILTER 1, RECEIVE_POLICY 2;
// IReceivePolicyGuard.InboundKind: TRANSFER 0, MINT 1.
const REASON_MIN: u256 = 1;
const REASON_MAX: u256 = 2;
const KIND_MAX: u256 = 1;

state nonce: u256;
state balances: map[bytes32] u256;
state escrowed: u256;

// keccak256 of the receipt this store_blocked call builds with blocked_nonce n.
extern receipt_key: map[u64] bytes32;
// resolve_receipt: ClaimReceiptV1::abi_decode fails; the receipt's recipient
// is a virtual address with no registered master (resolve_recipient fails).
extern receipt_invalid: bool;
extern receiver_invalid: bool;
// RecoveryMode::authority(receipt) == sender.
extern is_recovery_authority: map[address] bool;
// The token, as release_blocked_funds and burn_blocked find it.
extern token_paused: bool;
extern virtual_destination_invalid: map[address] bool; // Recipient::resolve(to): unregistered
extern destination_invalid: map[address] bool;       // Recipient::validate
extern release_forbidden: map[address] bool;         // TIP-403 or receive policy, by to
extern spending_limit_exceeded: bool;                // AccountKeychain limit (reroutes)
extern may_burn_blocked: map[address] bool;          // BURN_BLOCKED_ROLE
extern owner_may_send: bool;                         // policy subject is authorized to send

invariant nonce_bound: nonce <= 18446744073709551615;
invariant solvent: sum(balances) == escrowed;
// Step invariants (docs/PROPERTIES.md): hold across every op.
invariant nonce_mono: old(nonce) <= nonce;

op store_blocked(key: bytes32, amount: u256, reason: u256, kind: u256) {
    require reason >= REASON_MIN && reason <= REASON_MAX && kind <= KIND_MAX else InvalidReceipt;
    if nonce < FIRST_NONCE {
        require key == receipt_key[FIRST_NONCE] else WitnessMismatch; // WITNESS
    } else {
        require nonce < U64_MAX else UnderOverflow;
        require key == receipt_key[nonce] else WitnessMismatch; // WITNESS
    }
    require balances[key] == 0 else WitnessMismatch; // WITNESS: fresh key
    require amount <= max_u256 - escrowed else UnderOverflow;
    if nonce < FIRST_NONCE {
        nonce = 2;
    } else {
        nonce += 1;
    }
    balances[key] += amount;
    escrowed += amount;
}

op claim(sender: address, to: address, key: bytes32) {
    require to != RECEIVE_POLICY_GUARD_ADDRESS else InvalidClaimAddress;
    require !receipt_invalid else InvalidReceipt;
    require !receiver_invalid else InvalidClaimAddress;
    require is_recovery_authority[sender] else UnauthorizedClaimer;
    require balances[key] > 0 else InvalidReceipt;
    require !token_paused else ContractPaused;
    require !virtual_destination_invalid[to] else VirtualAddressUnregistered;
    require !destination_invalid[to] else InvalidRecipient;
    require !release_forbidden[to] else PolicyForbids;
    require !spending_limit_exceeded else SpendingLimitExceeded;
    let amount = balances[key];
    balances[key] -= amount;
    escrowed -= amount;
}

op burn_blocked_receipt(sender: address, key: bytes32) {
    require !receipt_invalid else InvalidReceipt;
    require !receiver_invalid else InvalidClaimAddress;
    require balances[key] > 0 else InvalidReceipt;
    require !token_paused else ContractPaused;
    require may_burn_blocked[sender] else Unauthorized;
    require !owner_may_send else PolicyForbids;
    let amount = balances[key];
    balances[key] -= amount;
    escrowed -= amount;
}
