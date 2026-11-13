// Account keychain (access keys, spending limits, call scopes) as a
// tl-ledger program: the state-changing surface of Tempo's reference node,
// crates/precompiles/src/account_keychain/{mod,dispatch}.rs in
// tempoxyz/tempo at 18679029 (latest fork: T14+, so TIP-1137 applies: no
// new admin keys, stored admin keys load as plain access keys; T7's
// periodic zero sentinel and T3's periodic limits apply).
//
// Ops and their reference functions:
//   authorize_key               -> mod.rs:authorize_key_internal via
//                                  authorize_key (ABI authorizeKey_1, T3+)
//   authorize_key_with_witness  -> the same with Some(witness) (authorizeKey_2, T5+)
//   apply_limit                 -> mod.rs:apply_key_authorization_restrictions,
//                                  one TokenLimit of the authorizing call (T3 row)
//   burn_key_authorization_witness -> mod.rs:burn_key_authorization_witness
//   revoke_key                  -> mod.rs:revoke_key
//   update_spending_limit       -> mod.rs:update_spending_limit (T3 row)
//   set_allowed_calls           -> mod.rs:set_allowed_calls, one CallScope
//   remove_allowed_calls        -> mod.rs:remove_allowed_calls / remove_target_scope
//   authorize_transfer          -> mod.rs:authorize_transfer +
//                                  verify_and_update_spending (the TIP-20
//                                  transfer path's spending-limit consume)
//   authorize_approve           -> mod.rs:authorize_approve +
//                                  verify_and_update_spending (amount: the
//                                  approval's increase, skipped when none)
//   refund_spending_limit       -> mod.rs:refund_spending_limit
//   set_transaction_key, set_tx_origin -> mod.rs (handler-seeded transient words)
//
// Conventions (as in examples/tip20.tl): sender is msg.sender; checks in the
// reference's order with its error names; events are not state.
//
// Modelling:
//   - AuthorizedKey is one map per field: key_sig_type, key_expiry,
//     key_enforce, key_revoked, key_admin (keys[account][key_id]).
//   - SpendingLimitState is one map per field keyed like the reference,
//     spending_limits[limit_key][token] with limit_key =
//     keccak256(account ++ key_id). tl has no hashing, so ops take limit_key
//     as a WITNESS parameter that the caller computes; nothing in tl checks
//     it (a needed feature: hash-derived or three-key map keys).
//   - KeyScope: is_scoped[limit_key] and the target set as
//     scope_target[limit_key][target]; the nested selector and recipient
//     sets (Set<FixedBytes<4>>, Set<Address>) and their rule validation are
//     not state here: validate_call_scopes is the extern verdict
//     scope_invalid[target].
//   - Arrays in calls (limits, allowedCalls, scopes) have no tl type: their
//     whole-array checks (duplicate tokens, allow-any with scopes) are extern
//     verdicts, and their per-element writes are one op per element
//     (apply_limit, set_allowed_calls), so the reference's all-or-nothing
//     over the array is not modelled.
//   - The transient transaction_key and tx_origin are address cells, set by
//     set_transaction_key and set_tx_origin. ensure_admin_caller at T14 is:
//     a nonzero transaction_key must be the caller's own (unretired) root
//     key, since is_admin_key loads stored admin keys as plain keys
//     (TIP-1137); then tx_origin must be nonzero and equal the caller.
//   - The reference's update_spending_limit writes enforce_limits before
//     t3_spending_limit_cap can fail (it relies on the revert); here the cap
//     check comes first. Same result.
//   - expiry and next_end are u64s in the ABI; u256 parameters here, so
//     random tests can draw them near the block timestamp.
//   - compute_next_period_end divides and multiplies, which tl cannot: the
//     rollover's new period_end is a WITNESS next_end, required to be the
//     first boundary after now, (now, now + period] (WitnessMismatch);
//     alignment to period_end + k * period is not checked.
//
// set_transaction_key and set_tx_origin are the handler's writes of the
// transient words (mod.rs:set_transaction_key, set_tx_origin).
//
// Left out: authorizeKey_0 (T3+: always LegacyAuthorizeKeySelectorChanged)
// and authorizeAdminKey (unscheduled at T14; InvalidKeyId): revert-only at
// this fork; clearing nested selector/recipient rows (loops over sets); views; gas.

ledger account_keychain;

const U64_MAX: u256 = 18446744073709551615;
// StoredSignatureType::ConfigurableAccount.
const CONFIGURABLE_ACCOUNT: u256 = 3;

// keys[account][transaction_key]: AuthorizedKey.
state key_sig_type: map[address][address] u256;
state key_expiry: map[address][address] u256;
state key_enforce: map[address][address] bool;
state key_revoked: map[address][address] bool;
state key_admin: map[address][address] bool;
// spending_limits[limit_key][token]: SpendingLimitState.
state limit_remaining: map[bytes32][address] u256;
state limit_max: map[bytes32][address] u256;
state limit_period: map[bytes32][address] u256;
state limit_period_end: map[bytes32][address] u256;
// key_scopes[limit_key]: is_scoped and the targets set.
state is_scoped: map[bytes32] bool;
state scope_target: map[bytes32][address] bool;
// key_authorization_witnesses[account][witness].
state witnesses: map[address][bytes32] bool;
// Transient: the transaction's access key (0 for the root key) and tx.origin.
state transaction_key: address;
state tx_origin: address;

// T14: the caller has a nonzero commitment but code that does not match it.
extern invalid_parent: map[address] bool;
// A ConfigurableAccount delegate: valid_account with matching code.
extern valid_delegate: map[address] bool;
// storage.is_retired_root(key_id) (TIP-1111).
extern retired_root: map[address] bool;
// Whole-array verdicts on the authorizing call's KeyRestrictions.
extern invalid_duplicate_tokens: bool;
extern invalid_allow_any_with_scopes: bool;
// validate_call_scope for a scope on this target.
extern scope_invalid: map[address] bool;
extern block_timestamp: u256;

// Only the root key (or the transaction's admin key) manages keys.
guard admin_caller: tx_origin == sender before key_sig_type, key_expiry, key_revoked, key_admin, witnesses, is_scoped, scope_target;

op authorize_key(sender: address, key_id: address, sig_type: u256, expiry: u256, enforce: u256) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !invalid_parent[sender] else InvalidKeyId;
    require key_id != 0 else ZeroPublicKey;
    // A T14 delegate grant (ConfigurableAccount) skips the retired-root check.
    if sig_type == CONFIGURABLE_ACCOUNT {
        require key_id != sender else InvalidKeyId;
        require valid_delegate[key_id] else InvalidKeyId;
        require expiry > block_timestamp else ExpiryInPast;
        require key_expiry[sender][key_id] == 0 else KeyAlreadyExists;
        require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
    } else {
        require expiry > block_timestamp else ExpiryInPast;
        require key_expiry[sender][key_id] == 0 else KeyAlreadyExists;
        require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
        require !retired_root[key_id] else InvalidSignatureType;
        require sig_type <= CONFIGURABLE_ACCOUNT else InvalidSignatureType;
    }
    require !invalid_duplicate_tokens else InvalidSpendingLimit;
    require !invalid_allow_any_with_scopes else InvalidCallScope;
    key_sig_type[sender][key_id] = sig_type;
    key_expiry[sender][key_id] = expiry;
    if enforce != 0 {
        key_enforce[sender][key_id] = true;
    } else {
        key_enforce[sender][key_id] = false;
    }
    key_revoked[sender][key_id] = false;
    key_admin[sender][key_id] = false;
}

op authorize_key_with_witness(sender: address, key_id: address, sig_type: u256, expiry: u256, enforce: u256, witness: bytes32) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !invalid_parent[sender] else InvalidKeyId;
    require key_id != 0 else ZeroPublicKey;
    // A T14 delegate grant (ConfigurableAccount) skips the retired-root check.
    if sig_type == CONFIGURABLE_ACCOUNT {
        require key_id != sender else InvalidKeyId;
        require valid_delegate[key_id] else InvalidKeyId;
        require expiry > block_timestamp else ExpiryInPast;
        require key_expiry[sender][key_id] == 0 else KeyAlreadyExists;
        require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
    } else {
        require expiry > block_timestamp else ExpiryInPast;
        require key_expiry[sender][key_id] == 0 else KeyAlreadyExists;
        require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
        require !retired_root[key_id] else InvalidSignatureType;
        require sig_type <= CONFIGURABLE_ACCOUNT else InvalidSignatureType;
    }
    require !invalid_duplicate_tokens else InvalidSpendingLimit;
    require !invalid_allow_any_with_scopes else InvalidCallScope;
    require !witnesses[sender][witness] else KeyAuthorizationWitnessAlreadyBurned;
    key_sig_type[sender][key_id] = sig_type;
    key_expiry[sender][key_id] = expiry;
    if enforce != 0 {
        key_enforce[sender][key_id] = true;
    } else {
        key_enforce[sender][key_id] = false;
    }
    key_revoked[sender][key_id] = false;
    key_admin[sender][key_id] = false;
}

op set_transaction_key(key_id: address) {
    transaction_key = key_id;
}

op set_tx_origin(origin: address) {
    tx_origin = origin;
}

// One TokenLimit of the authorizing call (T3): runs after the key row is
// written, inside the same call.
op apply_limit(limit_key: bytes32, token: address, amount: u256, period: u64) {
    require amount <= max_u128 else InvalidSpendingLimit;
    limit_remaining[limit_key][token] = amount;
    limit_max[limit_key][token] = amount;
    limit_period[limit_key][token] = period;
    if period == 0 {
        limit_period_end[limit_key][token] = 0;
    } else {
        if block_timestamp <= U64_MAX - period {
            limit_period_end[limit_key][token] = block_timestamp + period;
        } else {
            limit_period_end[limit_key][token] = U64_MAX;
        }
    }
}

op burn_key_authorization_witness(sender: address, witness: bytes32) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !witnesses[sender][witness] else KeyAuthorizationWitnessAlreadyBurned;
    witnesses[sender][witness] = true;
}

op revoke_key(sender: address, key_id: address) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require key_expiry[sender][key_id] != 0 else KeyNotFound;
    key_sig_type[sender][key_id] = 0;
    key_expiry[sender][key_id] = 0;
    key_enforce[sender][key_id] = false;
    key_revoked[sender][key_id] = true;
    key_admin[sender][key_id] = false;
}

op update_spending_limit(sender: address, key_id: address, limit_key: bytes32, token: address, new_limit: u256) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
    require key_expiry[sender][key_id] != 0 else KeyNotFound;
    require block_timestamp < key_expiry[sender][key_id] else KeyExpired;
    require new_limit <= max_u128 else InvalidSpendingLimit;
    key_enforce[sender][key_id] = true;
    limit_remaining[limit_key][token] = new_limit;
    limit_max[limit_key][token] = new_limit;
}

op set_allowed_calls(sender: address, key_id: address, limit_key: bytes32, target: address) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
    require key_expiry[sender][key_id] != 0 else KeyNotFound;
    require block_timestamp < key_expiry[sender][key_id] else KeyExpired;
    require !scope_invalid[target] else InvalidCallScope;
    scope_target[limit_key][target] = true;
    is_scoped[limit_key] = true;
}

op remove_allowed_calls(sender: address, key_id: address, limit_key: bytes32, target: address) {
    if transaction_key != 0 {
        require transaction_key == sender && !retired_root[sender] else UnauthorizedCaller;
    }
    require tx_origin != 0 && tx_origin == sender else UnauthorizedCaller;
    require !key_revoked[sender][key_id] else KeyAlreadyRevoked;
    require key_expiry[sender][key_id] != 0 else KeyNotFound;
    require block_timestamp < key_expiry[sender][key_id] else KeyExpired;
    if is_scoped[limit_key] {
        scope_target[limit_key][target] = false;
    }
}

// TIP-20 transfer path: a no-op for the root key or a non-origin account.
op authorize_transfer(account: address, limit_key: bytes32, token: address, amount: u256, next_end: u256) {
    if transaction_key != 0 && account == tx_origin {
        require !key_revoked[account][transaction_key] else KeyAlreadyRevoked;
        require key_expiry[account][transaction_key] != 0 else KeyNotFound;
        require block_timestamp < key_expiry[account][transaction_key] else KeyExpired;
        if key_enforce[account][transaction_key] {
            if limit_period[limit_key][token] != 0 {
                if block_timestamp >= limit_period_end[limit_key][token] {
                    // WITNESS: next_end is compute_next_period_end(now).
                    require next_end > block_timestamp else WitnessMismatch;
                    require next_end - block_timestamp <= limit_period[limit_key][token] else WitnessMismatch;
                    require amount <= limit_max[limit_key][token] else SpendingLimitExceeded;
                    let rest = limit_max[limit_key][token] - amount;
                    if rest == 0 {
                        limit_remaining[limit_key][token] = max_u256;
                    } else {
                        limit_remaining[limit_key][token] = rest;
                    }
                    limit_period_end[limit_key][token] = next_end;
                } else {
                    if limit_remaining[limit_key][token] == max_u256 {
                        // The T7 sentinel: nothing left this period.
                        require amount == 0 else SpendingLimitExceeded;
                    } else {
                        require amount <= limit_remaining[limit_key][token] else SpendingLimitExceeded;
                        let left = limit_remaining[limit_key][token] - amount;
                        if left == 0 {
                            limit_remaining[limit_key][token] = max_u256;
                        } else {
                            limit_remaining[limit_key][token] = left;
                        }
                    }
                }
            } else {
                require amount <= limit_remaining[limit_key][token] else SpendingLimitExceeded;
                limit_remaining[limit_key][token] -= amount;
            }
        }
    }
}

// TIP-20 approve path: only an approval's increase spends the limit.
op authorize_approve(account: address, limit_key: bytes32, token: address, old_approval: u256, new_approval: u256, next_end: u256) {
    if transaction_key != 0 && account == tx_origin && new_approval > old_approval {
        let increase = new_approval - old_approval;
        require !key_revoked[account][transaction_key] else KeyAlreadyRevoked;
        require key_expiry[account][transaction_key] != 0 else KeyNotFound;
        require block_timestamp < key_expiry[account][transaction_key] else KeyExpired;
        if key_enforce[account][transaction_key] {
            if limit_period[limit_key][token] != 0 {
                if block_timestamp >= limit_period_end[limit_key][token] {
                    // WITNESS: next_end is compute_next_period_end(now).
                    require next_end > block_timestamp else WitnessMismatch;
                    require next_end - block_timestamp <= limit_period[limit_key][token] else WitnessMismatch;
                    require increase <= limit_max[limit_key][token] else SpendingLimitExceeded;
                    let rest = limit_max[limit_key][token] - increase;
                    if rest == 0 {
                        limit_remaining[limit_key][token] = max_u256;
                    } else {
                        limit_remaining[limit_key][token] = rest;
                    }
                    limit_period_end[limit_key][token] = next_end;
                } else {
                    if limit_remaining[limit_key][token] == max_u256 {
                        // The T7 sentinel: nothing left this period.
                        require increase == 0 else SpendingLimitExceeded;
                    } else {
                        require increase <= limit_remaining[limit_key][token] else SpendingLimitExceeded;
                        let left = limit_remaining[limit_key][token] - increase;
                        if left == 0 {
                            limit_remaining[limit_key][token] = max_u256;
                        } else {
                            limit_remaining[limit_key][token] = left;
                        }
                    }
                }
            } else {
                require increase <= limit_remaining[limit_key][token] else SpendingLimitExceeded;
                limit_remaining[limit_key][token] -= increase;
            }
        }
    }
}

// Restores a fee refund; silently skips an inactive or unlimited key.
op refund_spending_limit(account: address, limit_key: bytes32, token: address, amount: u256) {
    if transaction_key != 0 && account == tx_origin {
        if !key_revoked[account][transaction_key] && key_expiry[account][transaction_key] != 0 && block_timestamp < key_expiry[account][transaction_key] && key_enforce[account][transaction_key] {
            if limit_period[limit_key][token] != 0 && limit_remaining[limit_key][token] == max_u256 {
                if limit_max[limit_key][token] == 0 {
                    limit_remaining[limit_key][token] = amount;
                } else {
                    if amount <= limit_max[limit_key][token] {
                        limit_remaining[limit_key][token] = amount;
                    } else {
                        limit_remaining[limit_key][token] = limit_max[limit_key][token];
                    }
                }
            } else {
                if amount <= max_u256 - limit_remaining[limit_key][token] {
                    let refunded = limit_remaining[limit_key][token] + amount;
                    if limit_max[limit_key][token] == 0 {
                        limit_remaining[limit_key][token] = refunded;
                    } else {
                        if refunded <= limit_max[limit_key][token] {
                            limit_remaining[limit_key][token] = refunded;
                        } else {
                            limit_remaining[limit_key][token] = limit_max[limit_key][token];
                        }
                    }
                } else {
                    if limit_max[limit_key][token] == 0 {
                        limit_remaining[limit_key][token] = max_u256;
                    } else {
                        if max_u256 <= limit_max[limit_key][token] {
                            limit_remaining[limit_key][token] = max_u256;
                        } else {
                            limit_remaining[limit_key][token] = limit_max[limit_key][token];
                        }
                    }
                }
            }
        }
    }
}
