# spf-oracle

Writes the SPF test fixtures (`tests/spf/fixtures/<name>.spfw` + `<name>.expected`) by running the
Rust reference `zone_spf::prove_zone_batch` from tempoxyz/zones at
d62366c520053a72eabe272bbc2826419335152b. Formats: `docs/spf/DESIGN.md` (SPFW v1, expected line) and
`docs/spf/CONFIG_TAGS.md` (config TLV). Test tooling only: nothing here is linked into the core.

## Regenerate every fixture

    cd oracle/spf && cargo run -j3 -- ../../tests/spf/fixtures && ../../tests/spf/pack-fixtures.sh

It deletes the old `*.spfw`/`*.expected` in that directory, writes all of them, prints the count per
category, the number of `ok` lines and the `zone_spf::Error` variants with no fixture, and exits non-zero
if a scenario that must succeed does not. Output is deterministic (fixed keys, fixed timestamps,
deterministic ECDSA/P-256/ECIES/Chaum-Pedersen, sorted node pools): two runs produce identical bytes.
A second argument limits the run to one category (`unit`, `node`, `scenario`, `mut`, `malformed`)
and leaves the directory's other files alone.

Faster local build against an existing zones checkout (same commit), reusing its target directory:

    cat > /tmp/zones-patch.toml <<EOF
    [patch."https://github.com/tempoxyz/zones"]
    zone-spf = { path = "<zones>/crates/spf" }
    zone-chainspec = { path = "<zones>/crates/chainspec" }
    zone-primitives = { path = "<zones>/crates/primitives" }
    zone-precompiles = { path = "<zones>/crates/precompiles" }
    tempo-zone-contracts = { path = "<zones>/crates/contracts" }
    EOF
    CARGO_TARGET_DIR=<zones>/target cargo --config /tmp/zones-patch.toml run -j3 -- ../../tests/spf/fixtures

(The patched run rewrites the zones entries of `Cargo.lock` to path sources; restore it with `git checkout oracle/spf/Cargo.lock` before committing.) `Cargo.lock` is zones' lock at that commit (pruned), so every tempo/reth/alloy/revm version matches.

## Categories

- `unit_*` (src/unit.rs): the witnesses of zone-spf's unit tests (crates/spf/src/lib.rs), plus SPF-level
  versions of the tests that call internal validators (timestamps, batch shape, portal capacity, system
  inputs, chain ids, block numbers). Moderato parent schedule.
- `node_*` (src/scenarios.rs `node`): the three batches of crates/node/tests/it/spf.rs (same genesis, Tempo
  headers and transactions; fixed timestamps instead of the node's wall clock; the migrated-policy one with a
  production-style partial witness).
- `scenario_*`: valid batches from the zone dev genesis (parent chain 1337 = Tempo DEV schedule, every
  Tempo fork at timestamp 0, so T14), a fabricated Tempo chain whose blocks carry real state tries (portal
  queue hash, token enablement hash, enabled tokens, encryption key, sequencer role, TIP-403 policies), and
  signed transactions: TIP-20 transfers in legacy/2930/1559/AA, AA with secp256k1, P-256 and WebAuthn
  signatures, access keys (key authorization + keychain signatures for all three key types), 2D nonces, a
  fee payer, encrypted deposits with decryptions (and bounce-backs), token enablement, fees in an enabled
  token, withdrawals with plain and encrypted senders, TIP-403 reject policy, contract calls (code in
  genesis; zones reject contract creation), Multicall3, block-environment opcodes, checkpoint-only imports
  (up to 64 headers), ancestry anchoring, a parent after genesis, a T12 Moderato-parent batch and a batch
  where T13/T14 activate mid-batch. State witnesses are minimal (what execution reads) unless the name says
  full_witness. Parent hashes and the expected withdrawal batch index come from the Rust SPF itself.
- `mut_*` (src/mutate.rs): corruptions of valid scenarios aimed at each reachable error variant, plus
  node-drop sweeps (remove one trie node or bytecode at a time, keep the first fixture per distinct line).
- `malformed_*`: SPFW encodings the Rust types cannot represent; expected `err MalformedInput`.

The fixtures are committed as tests/spf/fixtures.tar.xz (tests/spf/pack-fixtures.sh); tests/spf/run.sh unpacks it unless tests/spf/fixtures/ exists.
