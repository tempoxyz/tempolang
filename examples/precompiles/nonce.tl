// Nonce (2D nonces and expiring-nonce replay protection) as a tl-ledger
// program: the state-changing surface of Tempo's reference node,
// crates/precompiles/src/nonce/mod.rs in tempoxyz/tempo at 18679029 (latest
// fork: T11+, so the expiring-nonce window is 300 s and the ring holds
// 3,000,000 entries).
//
// The precompile's ABI (dispatch.rs) has only a view, getNonce. Both state
// changes are internal, called by the node's transaction handler:
//   increment_nonce                -> mod.rs:NonceManager::increment_nonce
//   check_and_mark_expiring_nonce  -> mod.rs:NonceManager::check_and_mark_expiring_nonce
//   get_nonce                      -> mod.rs:NonceManager::get_nonce (ABI getNonce)
//
// Conventions (as in examples/tip20.tl): each op lists its checks in the
// reference's order, so the first failing check names the reference's error
// variant; events (NonceIncremented) are not state.
//
// Modelling:
//   - nonces[account][nonce_key] is u64 in the reference; here a u256 cell
//     whose increment carries the reference's checked_add as an explicit
//     'require ... < U64_MAX else NonceOverflow'. The nonce key is a U256 in
//     the reference; a 32-byte word (bytes32) here.
//   - valid_before is a u64 in the ABI; a u256 here (the window check
//     bounds it near now), so random tests can draw it near the timestamp.
//   - 'now' is the block timestamp (extern). The reference's window check
//     'valid_before <= now || valid_before > now.saturating_add(MAX)' is two
//     requires naming the same error (conditions are conjunctions); with
//     valid_before > now first, valid_before - now <= MAX is the same test,
//     saturation included, since valid_before is a u64.
//   - 'seen != 0 && seen > now' is 'seen > now' (now >= 0).
//   - the ring slot is expiring_nonce_ring[expiring_nonce_ring_ptr], read at
//     the pointer's pre-state value; the pointer moves after the writes. The
//     evicted hash's expiry, seen[ring[ptr]], is a key two cells deep, which
//     tl keys only by a parameter: the op takes the slot as a WITNESS idx
//     and requires idx == expiring_nonce_ring_ptr (WitnessMismatch, which
//     the reference never returns).

//   - forks: pre_t11 (extern, the block's fork is before T11) selects the
//     earlier window and capacity (30 s, 300,000 entries; mod.rs
//     expiring_nonce_max_expiry_secs and expiring_nonce_set_capacity). The
//     pre-T11 window is a require of its own ahead of the T11 one, which it
//     implies; the ring pointer wraps at the fork's capacity, both below
//     ptr_bound.

//   - get_nonce is a view: it writes what it returns to the ghost cell
//     nonce_out (as examples/precompiles/signature_verifier.tl's views do),
//     which the node keeps in memory, not storage. Key 0 is the protocol
//     nonce, kept in the account, which the precompile does not serve.

// Left out: initialize (storage layout only); gas.

ledger nonce;

const U64_MAX: u256 = 18446744073709551615;
// expiring_nonce_max_expiry_secs() and expiring_nonce_set_capacity() at T11+.
const MAX_EXPIRY_SECS: u256 = 300;
const CAPACITY: u256 = 3000000;
// The same before T11.
const PRE_T11_MAX_EXPIRY_SECS: u256 = 30;
const PRE_T11_CAPACITY: u256 = 300000;

state nonces: map[address][bytes32] u256;
state expiring_nonce_seen: map[bytes32] u256;
state expiring_nonce_ring: map[u64] bytes32;
state expiring_nonce_ring_ptr: u256;
// What the last get_nonce returned (a ghost cell).
state nonce_out: u256;

// self.storage.timestamp(), as the op runs.
extern block_timestamp: u256;
// The block's fork is before T11 (the node's gas_tempo < T11).
extern pre_t11: bool;

// The ring pointer stays in [0, CAPACITY) (it wraps at CAPACITY, not u32::MAX).
invariant ptr_bound: expiring_nonce_ring_ptr < 3000000;

// (A guard 'nonce_key != 0 before nonces' is not provable yet: the checker
// does not carry a bytes32 != 0 require as a fact for guards.)
// Only an in-window expiring nonce marks or evicts anything.
guard in_window: valid_before > block_timestamp before expiring_nonce_seen, expiring_nonce_ring, expiring_nonce_ring_ptr;

op increment_nonce(account: address, nonce_key: bytes32)
    modifies nonces[account][nonce_key]
    ensures nonces[account][nonce_key] == old(nonces[account][nonce_key]) + 1
{
    require nonce_key != 0 else InvalidNonceKey;
    require nonces[account][nonce_key] < U64_MAX else NonceOverflow;
    nonces[account][nonce_key] += 1;
}

op check_and_mark_expiring_nonce(hash: bytes32, valid_before: u256, idx: u64) {
    require valid_before > block_timestamp else InvalidExpiringNonceExpiry;
    if pre_t11 {
        require valid_before - block_timestamp <= PRE_T11_MAX_EXPIRY_SECS else InvalidExpiringNonceExpiry;
    }
    require valid_before - block_timestamp <= MAX_EXPIRY_SECS else InvalidExpiringNonceExpiry;
    require expiring_nonce_seen[hash] <= block_timestamp else ExpiringNonceReplay;
    // WITNESS: idx is the ring pointer (only for the nested key below).
    require idx == expiring_nonce_ring_ptr else WitnessMismatch;
    if expiring_nonce_ring[expiring_nonce_ring_ptr] != 0 {
        require expiring_nonce_seen[expiring_nonce_ring[idx]] <= block_timestamp else ExpiringNonceSetFull;
        expiring_nonce_seen[expiring_nonce_ring[idx]] = 0;
    }
    expiring_nonce_ring[expiring_nonce_ring_ptr] = hash;
    expiring_nonce_seen[hash] = valid_before;
    if pre_t11 {
        if expiring_nonce_ring_ptr + 1 < PRE_T11_CAPACITY {
            expiring_nonce_ring_ptr += 1;
        } else {
            expiring_nonce_ring_ptr = 0;
        }
    } else {
        if expiring_nonce_ring_ptr + 1 < CAPACITY {
            expiring_nonce_ring_ptr += 1;
        } else {
            expiring_nonce_ring_ptr = 0;
        }
    }
}

op get_nonce(account: address, nonce_key: bytes32)
    modifies nonce_out
    ensures nonce_out == nonces[account][nonce_key]
{
    require nonce_key != 0 else ProtocolNonceNotSupported;
    nonce_out = nonces[account][nonce_key];
}

// How the node runs this program (gen0's node bindings): the cells on the
// NonceManager account at mod.rs's slots, the externs from the block and
// the fork, the handler's entries and NonceIncremented log, and the
// precompile's getNonce view (dispatch.rs).
node account hd_a_nonce;
node slot nonces = 0 checked 8;
node slot expiring_nonce_seen = 1 checked 8;
node slot expiring_nonce_ring = 2;
node slot expiring_nonce_ring_ptr = 3 checked 4;
node ghost nonce_out;
// block_timestamp is a u256 the host sets from the block header's u64
// timestamp (handler.tl), so a u64 var holds all of it.
node input block_timestamp u64;
node fork_before pre_t11 = T11;
node entry increment_nonce;
node event increment_nonce = 0x42d98041765078b1557c6a9fe7e4a27230ca413fc141df57d89acd6cc68ffb45 (account, nonce_key) nonces;
node entry check_and_mark_expiring_nonce idx = expiring_nonce_ring_ptr;
node abi_group PA_NONCE;
node abi get_nonce = 0x89535803 returns nonce_out;
node revert ProtocolNonceNotSupported = 0x1bc81ca9;
