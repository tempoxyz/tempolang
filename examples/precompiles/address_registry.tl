// TIP-1022 virtual address registry as a tl-ledger program: the
// state-changing surface of crates/precompiles/src/address_registry/
// {mod,dispatch}.rs in tempoxyz/tempo at 18679029 (T3+).
//
// Ops -> reference (mod.rs):
//   register_virtual_master   AddressRegistry::register_virtual_master (+ write_master)
//
// Layout: master[master_id] is RegistryData's master_address, the low 20
// bytes of the packed slot data[master_id] (Mapping<MasterId, RegistryData>
// at slot 0); its write stores the whole slot, the reserved bytes and the
// type tag zero. A master id is its 4 bytes read big-endian, so the bytes4
// mapping key (left-padded) is the u64's word. A zero master is an
// unregistered id, and registration is write-once (the guard once proves
// it).
//
// Conventions (as tip20.tl): sender is msg.sender; checks in the reference's
// order; the hash verdicts are extern.
//
// WITNESS: masterId is bytes [4:8] of keccak256(abi.encodePacked(sender,
// salt)), which the ledger cannot compute; the op takes it as master_id and
// checks it against the extern master_id_of with WitnessMismatch, a variant
// the reference never returns.
//
// Left out: register_virtual_master_unchecked (test-utils only), getMaster,
// resolve_* and the other views (node/pc_reg.tl).

ledger address_registry;

state master: map[u64] address;

// TempoAddressExt::is_valid_master: not zero, not virtual, not TIP-20.
extern valid_master: map[address] bool;
// The registration hash keccak256(abi.encodePacked(sender, salt)): its first
// 4 bytes are zero (32-bit proof of work), and its bytes [4:8].
extern pow_ok: map[address][bytes32] bool;
extern master_id_of: map[address][bytes32] u64;

guard valid: valid_master[sender] before master;
guard work: pow_ok[sender][salt] before master;
guard once: master[master_id] == 0 before master;

op register_virtual_master(sender: address, salt: bytes32, master_id: u64) {
    require valid_master[sender] else InvalidMasterAddress;
    require pow_ok[sender][salt] else ProofOfWorkFailed;
    require master_id == master_id_of[sender][salt] else WitnessMismatch; // WITNESS
    require master[master_id] == 0 else MasterIdCollision;
    master[master_id] = sender;
}

// How the node runs it (gen0's node bindings, node/pc_lg_address_registry.tl):
// registerVirtualMaster(bytes32 salt) -> bytes4 over metered storage, the
// externs from pc_reg.tl's host function, MasterRegistered(bytes4 indexed
// masterId, address indexed masterAddress) after it; the other selectors
// are pc_reg.tl's views.
node account np_a_fdc0;
node slot master = 0 field 12 20;
node input valid_master;
node input pow_ok;
node input master_id_of;
node event register_virtual_master = 0xb5c59136d5edcbb78af73e696fa65a73a2856c847f832a8d7be05cff85629015 (master_id bytes4, sender);
node abi_group PA_REG else np_registry_views;
node abi register_virtual_master = 0x5c559d20 caller sender witness master_id = master_id_of mut host returns master_id bytes4;
node revert InvalidMasterAddress = 0x8a3563c0;
node revert ProofOfWorkFailed = 0x981d64be;
node revert MasterIdCollision = 0xd36e8de2 (master master_id);
