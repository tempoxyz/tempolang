// CurrentCommittee (TIP-1070) as a tl-ledger program: the state-changing
// surface of Tempo's reference node, crates/precompiles/src/current_committee/
// mod.rs in tempoxyz/tempo at 18679029.
//
// Ops:
//   set_committee_members   mod.rs:set_committee_members (system only)
//
// Conventions (as in tip20.tl): a parameter named sender is msg.sender;
// error names are CurrentCommitteeError's. The committee's public keys
// (ids: Vec<B256>) are opaque: ids is the keccak of the list.
// Left out:
// set_tip1060_storage_credits(false) (storage-credit accounting, not this
// contract's state).

ledger current_committee;

state epoch: u256;
state ids: bytes32;

invariant epoch_bound: epoch <= 18446744073709551615;

guard system_only: sender == 0 before epoch, ids;

op set_committee_members(sender: address, new_epoch: u64, public_keys: bytes32) {
    require sender == 0 else Unauthorized;
    epoch = new_epoch;
    ids = public_keys;
}

// The node's binding (gen0, src-tl/node/pc_lg_current_committee.tl). ids
// is the Vec<bytes32> at slot 1: a list cell, so ids = public_keys copies
// the keys (the node entry's, from the block header; the call's, an ABI
// bytes32[]). getCommitteeMembers has no op: a view of both cells. A call
// from the zero address is the system's, not modelled: unsupported.
node account np_a_cc;
node slot epoch = 0;
node slot ids = 1 list;
node entry set_committee_members raw;
node abi_group PA_COMMITTEE;
node view epoch u64 ids = 0xb2a275f9;
node abi set_committee_members = 0x229bdd9c caller sender arg public_keys list mut system 153;
node revert Unauthorized = 0x82b42900;
