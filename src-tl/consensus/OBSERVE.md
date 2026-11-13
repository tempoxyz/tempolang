# Simplex driver: observing a Tempo devnet

Status of the tl Simplex driver (lane/tl-proto2-driver) and how to point it at
a real 4-validator Tempo network.

## What runs today

| Piece | File | Check |
|---|---|---|
| Voter (n = 3f + 1, 32-byte digests, u64 views, journal before broadcast, crash replay, passive mode) | consensus/simplex.tl | simplex_dst (DST + differential vs proto/simplex.tl) |
| Wire codec for commonware 2026.10.0 Vote / Certificate (bls12381_threshold::vrf, MinSig) | consensus/codec.tl | simplex_codec (golden bytes from commonware) |
| BLS verification of votes (vote + seed partials) and certificates | consensus/verify.tl | simplex_codec with drivers/simplex_cwv_on.tl and lane/crypto |
| Passive observer over a channel capture | drivers/simplex_observe.tl | fixture replay: 7/7 finalized digests |

Build lines (from src-tl/; crypto files from lane/crypto aa5b68f until it lands):

    tlc build0 rt.tl consensus/simplex.tl consensus/codec.tl consensus/cw_fixtures.tl \
      drivers/simplex_cwv_off.tl drivers/simplex_codec.tl -o simplex_codec      # golden, no BLS
    C=crypto; tlc build0 rt.tl $C/sha256.tl $C/bls12381_consts.tl $C/bls12381_h2c_consts.tl \
      $C/bls12381_fp.tl $C/bls12381_fpmul.tl $C/bls12381_tower.tl $C/bls12381_curve.tl \
      $C/bls12381_codec.tl $C/bls12381_pairing.tl $C/bls12381_h2c.tl $C/bls12381_fr.tl \
      consensus/simplex.tl consensus/codec.tl consensus/verify.tl consensus/cw_fixtures.tl \
      drivers/simplex_cwv_on.tl drivers/simplex_codec.tl -o simplex_codec_bls   # golden + BLS
    (same crypto prefix) consensus/simplex.tl consensus/codec.tl consensus/verify.tl \
      drivers/simplex_cwv_on.tl drivers/simplex_observe.tl -o simplex_observe   # observer

The verifying codec test is not registered in src-tl/tests yet because
src-tl/crypto is not on this branch; register it (as simplex_codec_bls.files,
.heavy) once lane/crypto lands.

## Fixtures

consensus/fixtures/cw_simplex_2026_10_0.txt is printed by a short program
against commonware-consensus 2026.10.0 (source kept as
fixtures/cwfix_main.rs.txt, not built by tempolang). Build it outside the tree
with Cargo deps commonware-{consensus,cryptography} (features mocks),
commonware-{codec,utils,parallel} = 2026.10.0, then regenerate the tl copy
with python3 consensus/fixtures/gen_tl.py.

## Running a 4-validator Rust devnet (tempoxyz/tempo main, commonware 2026.10.0)

From tempoxyz/tempo (bench-e2e.nu does exactly this):

    cargo build --release --bin tempo
    cargo run -p tempo-xtask --release -- generate-localnet -o /tmp/localnet \
      --accounts 10 --validators 127.0.0.1:8000,127.0.0.1:8100,127.0.0.1:8200,127.0.0.1:8300 \
      --seed 1 --force
    # each /tmp/localnet/<ip:port>/ holds signing.key, signing.share, enode.key, enode.identity
    PEERS=$(for d in /tmp/localnet/127.0.0.1:*; do p=${d##*:}; \
      echo -n "enode://$(cat $d/enode.identity)@127.0.0.1:$((p+1)),"; done)
    for d in /tmp/localnet/127.0.0.1:*; do p=${d##*:}; \
      ./target/release/tempo init --chain /tmp/localnet/genesis.json --datadir $d/data; \
      ./target/release/tempo node --chain /tmp/localnet/genesis.json --datadir $d/data \
        --consensus.signing-key $d/signing.key --consensus.signing-share $d/signing.share \
        --consensus.listen-address 127.0.0.1:$p --consensus.metrics-address 127.0.0.1:$((p+2)) \
        --trusted-peers ${PEERS%,} --port $((p+1)) --discovery.port $((p+1)) \
        --discovery.v5.port $((p+4)) --p2p-secret-key $d/enode.key --authrpc.port $((p+3)) \
        --http --http.port $((p+5)) --consensus.use-local-defaults --consensus.bypass-ip-check & done

(Encrypted signing keys need --consensus.secret, see bench-e2e.nu; the genesis
file name is whatever generate-localnet wrote.) Finalized block hashes to
cross-check: eth_getBlockByNumber("finalized") on each node's RPC; the
consensus payload digest is the block hash.

Building tempo needs a large box (reth): use the boxctl runner (agent 68), not
the shared Hand.

## What is missing for live observation

1. src-tl/net/: commonware-stream 2026.10.0 handshake (x25519 key agreement,
   ed25519-signed hello with namespace and timestamps, HKDF-SHA256 key
   derivation) and ChaCha20-Poly1305 framed transport, then commonware-p2p
   authenticated's peer handshake and channel multiplexing (channels 0 =
   votes, 1 = certificates). lane/crypto has SHA-256 but no ed25519, x25519,
   SHA-512, ChaCha20-Poly1305 or HKDF yet.
2. A peer slot: Tempo validators accept only peers in their tracked set
   (lookup mode, set from the on-chain validator config), so an observer
   must be registered as a peer (or run behind a validator's key on a
   devnet) before a validator will talk to it.
3. Until then, a capture can be produced by a Rust peer that logs channel
   0/1 payloads as "0 <hex>" / "1 <hex>" lines; drivers/simplex_observe.tl
   reads exactly that, plus "I <identity>" (the DKG group key in the epoch's
   outcome) and "P <i> <share pk>" lines.

## Measurements (shared Hand, tl-proto2's tlc build0)

- Golden codec: 48 votes and 12 certificates decode, check and re-encode byte
  for byte; 60 malformed variants rejected; under 1 s.
- BLS: all 60 golden messages verify (vote and seed signatures, 120 MinSig
  checks) and 6 tampered ones fail; with the 64-message replay verified too,
  about 260 MinSig checks take 71 s, about 3.7 checks/s (two per message).
  A live observer should verify certificates only (two checks per view);
  verifying every vote of a 4-validator network at one block per second
  needs about 26 checks/s.
- Replay: the recorded run (views 1..8, view 4 nullified, view 6's
  finalization lost) finalizes 7/7 expected digests in order, ancestors
  first.
- DST: 2000 seeds x 5 views with a byzantine node 3 and 1000 seeds x 4 views
  with four honest voters: 0 safety or differential failures; all 5 voter
  mutants caught.
