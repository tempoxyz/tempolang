// TIP-1022 virtual address registry as a tl-ledger program: the
// state-changing surface of crates/precompiles/src/address_registry/
// {mod,dispatch}.rs in tempoxyz/tempo at 18679029 (T3+).
//
// Ops -> reference (mod.rs):
//   register_virtual_master   AddressRegistry::register_virtual_master (+ write_master)
//
// Layout: data[master_id].master_address is the relation master_of[id][a]
// (map values cannot be addresses) plus registered[id] (master_address !=
// address(0)). Registration is write-once (the guard once proves it), so the
// relation holds exactly one master per registered id.
//
// Conventions (as tip20.tl): sender is msg.sender; checks in the reference's
// order; events are not state; the hash verdicts are extern.
//
// WITNESS: masterId is bytes [4:8] of keccak256(abi.encodePacked(sender,
// salt)), which the ledger cannot compute; the op takes it as master_id and
// checks it against the extern master_id_of with WitnessMismatch, a variant
// the reference never returns.
//
// Left out: register_virtual_master_unchecked (test-utils only), the reserved
// bytes and type tag (always zero), resolve_* (views).

ledger address_registry;

state registered: map[u64] bool;
state master_of: map[u64][address] bool;

// TempoAddressExt::is_valid_master: not zero, not virtual, not TIP-20.
extern valid_master: map[address] bool;
// The registration hash keccak256(abi.encodePacked(sender, salt)): its first
// 4 bytes are zero (32-bit proof of work), and its bytes [4:8].
extern pow_ok: map[address][bytes32] bool;
extern master_id_of: map[address][bytes32] u256;

guard valid: valid_master[sender] before registered, master_of;
guard work: pow_ok[sender][salt] before registered, master_of;
guard once: !registered[master_id] before registered, master_of;

op register_virtual_master(sender: address, salt: bytes32, master_id: u64) {
    require valid_master[sender] else InvalidMasterAddress;
    require pow_ok[sender][salt] else ProofOfWorkFailed;
    require master_id == master_id_of[sender][salt] else WitnessMismatch; // WITNESS
    require !registered[master_id] else MasterIdCollision;
    master_of[master_id][sender] = true;
    registered[master_id] = true;
}
