// Zone verifier (TIP-1098) as a tl-ledger program: the surface of Tempo's
// reference node, crates/precompiles/src/zone_verifier/{mod,dispatch}.rs in
// tempoxyz/tempo at 123d4f71 (latest fork, T15).
//
// Ops and their reference functions:
//   verify -> mod.rs:ZoneVerifier::verify (ABI verify; a view, msg.sender is
//             the portal)
//
// Conventions (as in examples/tip20.tl): sender is msg.sender.
//
// Modelling. verify changes no state and never reverts on a decoded call,
// so it writes its bool to the ghost cell verdict (0 or 1), and the shim
// reads the reference's return value there. The batch's fields are fixed
// but for the zone id; the verifier configuration and the proof are u64 ids
// of byte strings of the shim's universe. Extern: portal_of[zone]
// (zone_factory::portal_address), config_nitro[c] / config_no_proof[c] (the
// configuration is NITRO_VERIFIER_CONFIG_V1 / NO_PROOF_FALLBACK_VERIFIER),
// proof_empty[p], and attested[zone][p]: the Nitro checks of a non-empty
// proof under the Nitro configuration (the attestation verified against
// AWS's root at the block's time, the approved PCRs of the fork, its
// timestamp at most 300 s ahead, and its user data the batch's EIP-712
// commitment), which tl cannot compute.
//
// Left out: the calldata cap (a proof past MAX_DOCUMENT_SIZE answers false
// before decoding, as the Nitro checks would); gas.

ledger zone_verifier;

state verdict: u256;

extern portal_of: map[u64] address;
extern config_nitro: map[u64] bool;
extern config_no_proof: map[u64] bool;
extern proof_empty: map[u64] bool;
extern attested: map[u64][u64] bool;

op verify(sender: address, zone_id: u64, config: u64, proof: u64) {
    verdict = 0;
    if sender == portal_of[zone_id] {
        if config_nitro[config] && !proof_empty[proof] {
            if attested[zone_id][proof] {
                verdict = 1;
            }
        } else {
            if config_no_proof[config] && proof_empty[proof] {
                verdict = 1;
            }
        }
    }
}
