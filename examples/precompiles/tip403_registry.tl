// TIP-403 transfer policy registry as a tl-ledger program: the state-changing
// surface of crates/precompiles/src/tip403_registry/{mod,dispatch}.rs in
// tempoxyz/tempo at 18679029 (latest fork: T12+, so the T2+ typed errors,
// the T3+ virtual-address checks, T6+ receive policies and the T9+
// registry-owned token bindings apply).
//
// Ops -> reference (mod.rs):
//   create_policy                 TIP403Registry::create_policy
//   create_policy_with_accounts   create_policy_with_accounts, for a one-account list
//   set_policy_admin              set_policy_admin
//   modify_policy_whitelist       modify_policy_whitelist
//   modify_policy_blacklist       modify_policy_blacklist
//   create_compound_policy        create_compound_policy
//   set_receive_policy            set_receive_policy (TIP-1028)
//   migrate_transfer_policy_id    one iteration of migrate_transfer_policy_ids' loop
//   set_token_transfer_policy     set_token_transfer_policy (pub(crate): TIP-20's
//                                 change_transfer_policy_id and initialize call it)
//
// Conventions (as tip20.tl): sender is msg.sender; checks in the reference's
// order; events are not state; extern state is read-only input the registry
// does not own, as it stands when the op runs.
//
// Layout (the reference's storage, cell for field): policy_records[id].base
// is the packed PolicyData word, policy_type[id] (byte 0) and the admin
// policy_admin[id] (bytes 1..21); policy_records[id].compound the next word;
// receive_policies[a] is the packed ReceivePolicyConfig word (has, sender
// id and type, token filter id and type, recovery mode) and the recovery
// address after it; token_transfer_policies[t] one packed word. The counter
// is the stored policy_id_counter; the effective one is max(stored, 2), so
// "id exists" is id < 2 || id < policy_id_counter. Builtin policies 0 and 1
// have no record: their admin reads address(0), as the reference's.
//
// A new policy's id is max(policy_id_counter, 2): creates key its record by
// the counter cell itself (FIRST_POLICY_ID while the stored counter is below 2).
//
// Left out:
//   - the batch loops: create_policy_with_accounts takes one account (the
//     empty list is create_policy), migrate_transfer_policy_ids is one op per
//     token (its return value, the count, is not state);
//   - delete_legacy_transfer_policy_id (a write to the token's own storage,
//     tip20.tl's transfer_policy_id);
//   - pre-T2 behaviour of creation and receive policies (types stored as
//     255): InvalidPolicyType is still checked, for such legacy records;
//     the administration ops take the fork as extern pre_t2
//     (get_policy_data's T2+ existence check, PolicyType's pre-T2
//     Panic(0x11) as UnderOverflow);
//   - ABI bools (allowed, restricted) arrive as u256: 0 is false, else true.

ledger tip403_registry;

const ZERO: address = 0;
const FIRST_POLICY_ID: u64 = 2;
const U64_MAX: u256 = 18446744073709551615;
// ITIP403Registry.PolicyType.
const WHITELIST: u256 = 0;
const BLACKLIST: u256 = 1;
const COMPOUND: u256 = 2;
// receive_policy_guard::RecoveryMode.
const MODE_ORIGINATOR: u256 = 0;
const MODE_RECEIVER: u256 = 1;
const MODE_THIRD_PARTY: u256 = 2;

state policy_id_counter: u256;
state policy_type: map[u64] u256;
state policy_admin: map[u64] address;
state policy_set: map[u64][address] bool;
// policy_records[id].compound (TIP-1015).
state compound_sender: map[u64] u256;
state compound_recipient: map[u64] u256;
state compound_mint_recipient: map[u64] u256;
// receive_policies[a].config (TIP-1028).
state has_receive_policy: map[address] bool;
state recv_sender_policy_id: map[address] u256;
state recv_sender_policy_type: map[address] u256;
state recv_token_filter_id: map[address] u256;
state recv_token_filter_type: map[address] u256;
state recv_recovery_mode: map[address] u256;
state recv_recovery_address: map[address] address;
// token_transfer_policies[token] (T9+).
state binding_policy_id: map[address] u256;
state binding_is_set: map[address] bool;

// TempoAddressExt::is_virtual (TIP-1022), from T3 (before it no address is
// treated as virtual).
extern is_virtual: map[address] bool;
// set_receive_policy: the recovery authority is a precompile or virtual.
extern invalid_recovery_authority: map[address] bool;
// TIP20Factory.is_tip20 and the token's legacy transfer_policy_id.
extern factory_is_tip20: map[address] bool;
extern legacy_transfer_policy_id: map[address] u256;
// The fork (the reference's spec): before T2.
extern pre_t2: bool;

invariant counter_bound: policy_id_counter <= 18446744073709551615;

// Virtual addresses are never policy members (T3+) and never set a receive policy.
guard members: !is_virtual[account] before policy_set;
guard receivers: !is_virtual[sender] before has_receive_policy, recv_sender_policy_id, recv_sender_policy_type, recv_token_filter_id, recv_token_filter_type, recv_recovery_mode, recv_recovery_address;

// --- policy creation ------------------------------------------------------------

op create_policy(sender: address, admin: address, requested_type: u256) {
    require requested_type <= BLACKLIST else IncompatiblePolicyType;
    if policy_id_counter < FIRST_POLICY_ID {
        policy_type[FIRST_POLICY_ID] = requested_type;
        policy_admin[FIRST_POLICY_ID] = admin;
        policy_id_counter = 3;
    } else {
        require policy_id_counter < U64_MAX else UnderOverflow;
        policy_type[policy_id_counter] = requested_type;
        policy_admin[policy_id_counter] = admin;
        policy_id_counter += 1;
    }
}

op create_policy_with_accounts(sender: address, admin: address, requested_type: u256, account: address) {
    require requested_type <= BLACKLIST else IncompatiblePolicyType;
    require !is_virtual[account] else VirtualAddressNotAllowed;
    if policy_id_counter < FIRST_POLICY_ID {
        policy_type[FIRST_POLICY_ID] = requested_type;
        policy_admin[FIRST_POLICY_ID] = admin;
        policy_set[FIRST_POLICY_ID][account] = true;
        policy_id_counter = 3;
    } else {
        require policy_id_counter < U64_MAX else UnderOverflow;
        policy_type[policy_id_counter] = requested_type;
        policy_admin[policy_id_counter] = admin;
        policy_set[policy_id_counter][account] = true;
        policy_id_counter += 1;
    }
}

// validate_simple_policy for each sub-policy, then a COMPOUND record with no admin.
op create_compound_policy(sender: address, sender_policy_id: u64, recipient_policy_id: u64, mint_recipient_policy_id: u64) {
    if sender_policy_id >= FIRST_POLICY_ID {
        require sender_policy_id < policy_id_counter else PolicyNotFound;
        require policy_type[sender_policy_id] <= BLACKLIST else PolicyNotSimple;
    }
    if recipient_policy_id >= FIRST_POLICY_ID {
        require recipient_policy_id < policy_id_counter else PolicyNotFound;
        require policy_type[recipient_policy_id] <= BLACKLIST else PolicyNotSimple;
    }
    if mint_recipient_policy_id >= FIRST_POLICY_ID {
        require mint_recipient_policy_id < policy_id_counter else PolicyNotFound;
        require policy_type[mint_recipient_policy_id] <= BLACKLIST else PolicyNotSimple;
    }
    if policy_id_counter < FIRST_POLICY_ID {
        policy_type[FIRST_POLICY_ID] = COMPOUND;
        policy_admin[FIRST_POLICY_ID] = ZERO;
        compound_sender[FIRST_POLICY_ID] = sender_policy_id;
        compound_recipient[FIRST_POLICY_ID] = recipient_policy_id;
        compound_mint_recipient[FIRST_POLICY_ID] = mint_recipient_policy_id;
        policy_id_counter = 3;
    } else {
        require policy_id_counter < U64_MAX else UnderOverflow;
        policy_type[policy_id_counter] = COMPOUND;
        policy_admin[policy_id_counter] = ZERO;
        compound_sender[policy_id_counter] = sender_policy_id;
        compound_recipient[policy_id_counter] = recipient_policy_id;
        compound_mint_recipient[policy_id_counter] = mint_recipient_policy_id;
        policy_id_counter += 1;
    }
}

// --- policy administration (get_policy_data, then the admin check) ---------------
// get_policy_data reads the base word, and only when it is all zero (T2+)
// the counter: a missing id is PolicyNotFound.

op set_policy_admin(sender: address, policy_id: u64, admin: address) {
    if !pre_t2 && policy_type[policy_id] == WHITELIST && policy_admin[policy_id] == ZERO && policy_id >= FIRST_POLICY_ID {
        require policy_id < policy_id_counter else PolicyNotFound;
    }
    require policy_admin[policy_id] == sender else Unauthorized;
    policy_admin[policy_id] = admin;
}

op modify_policy_whitelist(sender: address, policy_id: u64, account: address, allowed: u256) {
    require !is_virtual[account] else VirtualAddressNotAllowed;
    if !pre_t2 && policy_type[policy_id] == WHITELIST && policy_admin[policy_id] == ZERO && policy_id >= FIRST_POLICY_ID {
        require policy_id < policy_id_counter else PolicyNotFound;
    }
    require policy_admin[policy_id] == sender else Unauthorized;
    if pre_t2 {
        require policy_type[policy_id] <= BLACKLIST else UnderOverflow;
    } else {
        require policy_type[policy_id] <= COMPOUND else InvalidPolicyType;
    }
    require policy_type[policy_id] == WHITELIST else IncompatiblePolicyType;
    if allowed == 0 {
        policy_set[policy_id][account] = false;
    } else {
        policy_set[policy_id][account] = true;
    }
}

op modify_policy_blacklist(sender: address, policy_id: u64, account: address, restricted: u256) {
    require !is_virtual[account] else VirtualAddressNotAllowed;
    if !pre_t2 && policy_type[policy_id] == WHITELIST && policy_admin[policy_id] == ZERO && policy_id >= FIRST_POLICY_ID {
        require policy_id < policy_id_counter else PolicyNotFound;
    }
    require policy_admin[policy_id] == sender else Unauthorized;
    if pre_t2 {
        require policy_type[policy_id] <= BLACKLIST else UnderOverflow;
    } else {
        require policy_type[policy_id] <= COMPOUND else InvalidPolicyType;
    }
    require policy_type[policy_id] == BLACKLIST else IncompatiblePolicyType;
    if restricted == 0 {
        policy_set[policy_id][account] = false;
    } else {
        policy_set[policy_id][account] = true;
    }
}

// --- receive policies (TIP-1028, T6+) ---------------------------------------------

// validate_receive_policy_id for both ids: built-in 0/1 store their id as the
// type; others must exist and be simple.
op set_receive_policy(sender: address, sender_policy_id: u64, token_filter_id: u64, recovery_authority: address) {
    require !is_virtual[sender] else VirtualAddressNotAllowed;
    require !invalid_recovery_authority[recovery_authority] else InvalidRecoveryAuthority;
    if sender_policy_id >= FIRST_POLICY_ID {
        require sender_policy_id < policy_id_counter else PolicyNotFound;
        require policy_type[sender_policy_id] <= BLACKLIST else InvalidReceivePolicyType;
    }
    if token_filter_id >= FIRST_POLICY_ID {
        require token_filter_id < policy_id_counter else PolicyNotFound;
        require policy_type[token_filter_id] <= BLACKLIST else InvalidReceivePolicyType;
    }
    has_receive_policy[sender] = true;
    recv_sender_policy_id[sender] = sender_policy_id;
    if sender_policy_id >= FIRST_POLICY_ID {
        recv_sender_policy_type[sender] = policy_type[sender_policy_id];
    } else {
        recv_sender_policy_type[sender] = sender_policy_id;
    }
    recv_token_filter_id[sender] = token_filter_id;
    if token_filter_id >= FIRST_POLICY_ID {
        recv_token_filter_type[sender] = policy_type[token_filter_id];
    } else {
        recv_token_filter_type[sender] = token_filter_id;
    }
    // RecoveryMode::encode: only a third party's address is stored.
    if recovery_authority == 0 {
        recv_recovery_mode[sender] = MODE_ORIGINATOR;
        recv_recovery_address[sender] = ZERO;
    } else if recovery_authority == sender {
        recv_recovery_mode[sender] = MODE_RECEIVER;
        recv_recovery_address[sender] = ZERO;
    } else {
        recv_recovery_mode[sender] = MODE_THIRD_PARTY;
        recv_recovery_address[sender] = recovery_authority;
    }
}

// --- token bindings (T9+) -----------------------------------------------------------

// Invalid and already-registered tokens are skipped, not refused.
op migrate_transfer_policy_id(sender: address, token: address) {
    if factory_is_tip20[token] && !binding_is_set[token] {
        binding_policy_id[token] = legacy_transfer_policy_id[token];
        binding_is_set[token] = true;
    }
}

// Called by the token itself (its address is token), with no checks of its own.
op set_token_transfer_policy(token: address, policy_id: u64) {
    binding_policy_id[token] = policy_id;
    binding_is_set[token] = true;
}

// ---- node bindings (gen0 -> src-tl/node/pc_lg_tip403_registry.tl) ----
// The registry's administration selectors run from the generated
// tlg_tip403_registry_abi; its other selectors fall through to pc_sys.tl's
// np_tip403_rest. The base word of policy_records[id] (slot 1) packs the
// type (byte 0) and the admin (bytes 1..21); the compound word is the next
// slot; receive_policies[a] (slot 3) packs the config word, the recovery
// address the next; token_transfer_policies[t] (slot 4) the binding.
// is_virtual comes from np_403_host (the account argument, from T3).
node account np_a_403;
node slot policy_id_counter = 0;
node slot policy_type = 1 field 31 1;
node slot policy_admin = 1 field 11 20;
node slot policy_set = 2;
node slot compound_sender = 1 word 1 field 24 8;
node slot compound_recipient = 1 word 1 field 16 8;
node slot compound_mint_recipient = 1 word 1 field 8 8;
node slot has_receive_policy = 3 field 31 1;
node slot recv_sender_policy_id = 3 field 23 8;
node slot recv_sender_policy_type = 3 field 22 1;
node slot recv_token_filter_id = 3 field 14 8;
node slot recv_token_filter_type = 3 field 13 1;
node slot recv_recovery_mode = 3 field 12 1;
node slot recv_recovery_address = 3 word 1 field 12 20;
node slot binding_policy_id = 4 field 24 8;
node slot binding_is_set = 4 field 23 1;
node input is_virtual;
node input invalid_recovery_authority;
node input factory_is_tip20;
node input legacy_transfer_policy_id;
node fork_before pre_t2 = T2;
node event set_policy_admin = 0x98925cfb1bc09c5b43dd0dd56d3d95aa04fb3300927580cc588c3f5dd58c15e1 (policy_id, sender, admin);
node event modify_policy_whitelist = 0xb15f514df899cf1b4ef0dc78f930c10d98883756fa3a1a8853a98132e7f4c5a6 (policy_id, sender, account) allowed;
node event modify_policy_blacklist = 0x94c23f8f319426f2da63b46b024acbc55fe44a5c59dc4c00d11b792515083c54 (policy_id, sender, account) restricted;
node abi_group PA_TIP403 else np_tip403_rest;
node abi set_policy_admin = 0x25f7d376 caller sender mut;
node abi modify_policy_whitelist = 0x71ec67a3 caller sender arg allowed bool mut host np_403_host;
node abi modify_policy_blacklist = 0xc62b27d4 caller sender arg restricted bool mut host np_403_host;
node revert PolicyNotFound = 0x720caa4f;
node revert Unauthorized = 0x82b42900;
node revert VirtualAddressNotAllowed = 0x83d22f77;
node revert InvalidPolicyType = 0xcb9f942f;
node revert IncompatiblePolicyType = 0xf1011ef5;
node revert PolicyNotSimple = 0x7d1fd1a1;
node revert InvalidReceivePolicyType = 0x83fbd1c6;
node revert InvalidRecoveryAuthority = 0x9f78d2e3;
node revert UnderOverflow = panic 0x11;
