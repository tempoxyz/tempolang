// Validator Config V2, node-bound (gen0): the selectors of Tempo's
// ValidatorConfigV2 (crates/precompiles/src/validator_config_v2/{mod,
// dispatch}.rs) that the node runs from this program, over the
// reference's real storage layout, one slice at a time; node/pc_vc2.tl
// keeps the rest (node abi_group PA_VC2 else np_vc2_rest) and pc.tl's seam
// keeps the pre-T2 empty contract (every call succeeds with empty output).
// examples/precompiles/validator_config_v2.tl is the model of the
// state-changing surface the oracle checks; this program binds storage,
// so its cells are the reference's fields (#[contract] ValidatorConfigV2):
//   slot 0 config (one packed word, big-endian byte indexes): owner
//          bytes 12..31, is_init byte 11, init_at_height bytes 3..10,
//          migration_skipped_count byte 2, v1_validator_count byte 1,
//          byte 0 unused
//   slot 1 validators: Vec<ValidatorRecord>, its length (the count)
//   slot 4 next_network_identity_rotation_epoch: u64
// Slice 1: the views owner(), isInitialized() (a nonzero byte is true),
// getInitializedAtHeight() (fields of slot 0, one metered SLOAD each), validatorCount() (the Vec's
// length, Panic(0x11) past u32) and getNextNetworkIdentityRotationEpoch()
// (a u64 read with from_word: Panic(0x11) above it); transferOwnership
// (mod.rs transfer_ownership: InvalidOwner for zero, then config.read(),
// require_init, require_owner, config.write with the new owner (the
// struct stored whole: a nonzero is_init byte stored back as 1), and
// OwnershipTransferred(old owner, which is the caller, new owner)) and
// setNetworkIdentityRotationEpoch (mod.rs: config.read(), require_init,
// require_owner, the epoch read and written, and
// NetworkIdentityRotationEpochSet(previous, next)).
ledger validator_config_v2_node;

state owner: address;
state is_init: u256;
state init_at_height: u256;
state skipped: u256;
state v1_count: u256;
state validator_count: u256;
state next_epoch: u256;
// the previous epoch, for the event, and a view's word (ghosts, not
// storage)
state prev_epoch: u256;
state out: u256;

// isInitialized(): the is_init byte as a bool (nonzero is true)
op is_initialized() {
    if is_init != 0 {
        out = 1;
    } else {
        out = 0;
    }
}

op transfer_ownership(sender: address, new_owner: address) {
    require new_owner != 0 else InvalidOwner;
    require is_init != 0 else NotInitialized;
    require owner == sender else Unauthorized;
    owner = new_owner;
    // config.write stores the struct whole: is_init, a bool, as 1
    is_init = 1;
}

op set_epoch(sender: address, epoch: u64) {
    require is_init != 0 else NotInitialized;
    require owner == sender else Unauthorized;
    prev_epoch = next_epoch;
    next_epoch = epoch;
}

node account np_a_vc2;
node slot owner = 0 field 12 20;
node slot is_init = 0 field 11 1;
node slot init_at_height = 0 field 3 8;
node slot skipped = 0 field 2 1;
node slot v1_count = 0 field 1 1;
node pad 0 field 0 1 whole;
node slot validator_count = 1 checked 4;
node slot next_epoch = 4 checked 8;
node ghost prev_epoch;
node abi_group PA_VC2 else np_vc2_rest;
node view owner = 0x8da5cb5b;
node ghost out;
node abi is_initialized = 0x392e53cd returns out word;
node view init_at_height = 0xf926b083;
node view validator_count = 0x0f43a677;
node view next_epoch = 0x42739f79;
node abi transfer_ownership = 0xf2fde38b caller sender mut;
node event transfer_ownership = 0x8be0079c531659141344cd1fd0a4f28419497f9722a3daafe3b4186f6b6457e0 (sender, new_owner);
node abi set_epoch = 0xcb8425d2 caller sender mut;
node event set_epoch = 0x713bea732fe97c115b54c1b99ac96d7439806000ff4970322cc60f240180e3d0 (prev_epoch, epoch);
node revert InvalidOwner = 0x49e27cff;
node revert NotInitialized = 0x87138d5c;
node revert Unauthorized = 0x82b42900;
