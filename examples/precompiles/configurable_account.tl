// Configurable account (TIP-1113) as a tl-ledger program: the state-changing
// surface of Tempo's reference node, crates/precompiles/src/
// configurable_account/{mod,dispatch}.rs in tempoxyz/tempo at 18679029
// (latest fork, T14+).
//
// Ops and their reference functions:
//   update_config   -> mod.rs:ConfigurableAccount::update_config (ABI updateConfig)
//   upgrade_account -> mod.rs:ConfigurableAccount::upgrade_account (ABI upgradeAccount)
//   register        -> mod.rs:ConfigurableAccount::register (internal: the
//                      handler registers a derived account at its first config)
//
// Conventions (as in examples/tip20.tl): sender is msg.sender; checks in the
// reference's order with its error names; events are not state.
//
// Modelling. The state this precompile changes is the account's
// configuration commitment, kept in account state (set_config_commitment).
// A commitment is keccak256 of the config's preimage (salt, version,
// threshold, owners); tl stores no bytes32 under an address key yet, so it
// is two cells: configurable[account] (the commitment is nonzero) and
// config_version[account] (the version in its preimage, the one number the
// reference does arithmetic on: update_config's checked_add). Verdicts on
// hashes, code and caller-supplied configs are extern, as they stand when
// the op runs (the transient context is state: tx_origin,
// directly_authorized_account and upgrade_eligibility, 0
// HasAuthorizationList, 1 NotPrimitiveRoot, 2 PrimitiveRoot):
//   - current_matches[sender]: keccak256 of the caller's 'current' config
//     equals the stored commitment (current.version is a parameter, so the
//     match also pins it to config_version);
//   - next_config_invalid[sender]: validate_for_account rejects the new
//     config (upgrade_account maps that to InvalidConfig; update_config
//     returns validate's own variant, so next_bad_owner and the five after
//     it say which); next_hash_invalid[sender]: its commitment hashes to 0;
//   - invalid_code[sender]: sender has code that is not valid_account_code.
//
// set_authority -> mod.rs:ConfigurableAccount::set_authority (the handler
// seeds the three transient words before execution).
//
// Left out: deriveAccount and getConfigCommitment (views); gas.

ledger configurable_account;

const U64_MAX: u256 = 18446744073709551615;
const HAS_AUTHORIZATION_LIST: u256 = 0;
const PRIMITIVE_ROOT: u256 = 2;

state configurable: map[address] bool;
state config_version: map[address] u256;
// Transient transaction context.
state tx_origin: address;
state directly_authorized_account: address;
state upgrade_eligibility: u256;

extern current_matches: map[address] bool;
extern next_config_invalid: map[address] bool;
// update_config passes validate_for_account's own error through
// (From<ConfigurableAccountConfigError>): which variant the next config hits.
extern next_bad_owner: map[address] bool;       // InvalidConfigurableAccountOwner
extern next_too_many_owners: map[address] bool; // TooManyOwners
extern next_bad_threshold: map[address] bool;   // InvalidThreshold
extern next_bad_weight: map[address] bool;      // InvalidWeight
extern next_duplicate_owner: map[address] bool; // DuplicateOwner
extern next_bad_order: map[address] bool;       // InvalidOwnerOrder
extern next_hash_invalid: map[address] bool;
extern invalid_code: map[address] bool;
// Step invariants (docs/PROPERTIES.md): hold across every op.
invariant configurable_once[a: address]: configurable[a] when old(configurable[a]);

op update_config(sender: address, current_version: u64) {
    require sender != 0 && directly_authorized_account == sender else UnauthorizedConfigurableAccountCaller;
    require configurable[sender] && current_matches[sender] && current_version == config_version[sender] else InvalidConfig;
    require current_version < U64_MAX else InvalidConfig;
    require !next_bad_owner[sender] else InvalidConfigurableAccountOwner;
    require !next_too_many_owners[sender] else TooManyOwners;
    require !next_bad_threshold[sender] else InvalidThreshold;
    require !next_bad_weight[sender] else InvalidWeight;
    require !next_duplicate_owner[sender] else DuplicateOwner;
    require !next_bad_order[sender] else InvalidOwnerOrder;
    require !next_hash_invalid[sender] else InvalidConfig;
    config_version[sender] += 1;
}

op set_authority(origin: address, directly_authorized: address, eligibility: u64) {
    tx_origin = origin;
    directly_authorized_account = directly_authorized;
    upgrade_eligibility = eligibility;
}

// Returns the new commitment (not state).
op upgrade_account(sender: address) {
    require tx_origin == sender else UpgradeMustBeDirectCall;
    require upgrade_eligibility != HAS_AUTHORIZATION_LIST else UpgradeMustBeDirectCall;
    require upgrade_eligibility == PRIMITIVE_ROOT else PrimitiveRootRequired;
    require !invalid_code[sender] else AccountHasCode;
    require !configurable[sender] else AccountAlreadyConfigurable;
    require !next_config_invalid[sender] else InvalidConfig;
    require !next_hash_invalid[sender] else InvalidConfig;
    configurable[sender] = true;
    config_version[sender] = 1;
}

// A no-op for an account that already has a commitment.
op register(account: address, version: u64) {
    if !configurable[account] {
        configurable[account] = true;
        config_version[account] = version;
    }
}
