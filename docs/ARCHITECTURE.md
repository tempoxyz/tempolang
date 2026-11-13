# tempolang architecture

## Goal

A Tempo node written entirely in tempolang: one small language per layer of the
node, each built so that Tempo's own invariants are checked by its compiler, and
the compiler itself written in tempolang.

## Principles

1. **Decidable by design.** No unbounded loops or general recursion in the
   checked languages, bounded integers, fixed-size state and explicit effects.
   The properties that matter become compiler checks, not hand proofs.
2. **The spec is the code.** One source gives an interpreter (the executable
   spec, used as the oracle) and native code. A model can't drift from code
   that is compiled from it.
3. **Deterministic by construction.** Time, I/O and randomness go only through
   the runtime, so every run replays from a seed and simulation covers the
   whole program.
4. **Compilation is checked, not trusted.** Generated code is checked against
   its source by translation validation: the native code must agree with the
   interpreter.

## Languages by layer

| Layer | Language | What its compiler checks |
|---|---|---|
| Payment and token state (TIP-20, fee manager) | tl-ledger | totality, no overflow or underflow, invariants such as conservation of supply, atomic reverts, two-state specs |
| EVM execution and gas | tl-exec | every path terminates and is charged gas per the fork's schedule |
| Consensus | tl-proto | safety invariants of the protocol's state machines over bounded instances; handlers never block |
| Storage | tl-store | crash consistency under a fault model, bounded memory |
| Crypto | tl0 today, generated later | functional correctness against reference vectors; constant time, by a lint on the source of `ct_` and `ct-entry` functions and a check of the machine code emitted for `ct_` functions |
| Systems code (the compiler, runtime, drivers) | tl0 | names and types resolve; overflow, bounds, loop fuel and recursion depth trap at run time |

### tl-ledger

A program declares state (scalars and maps), extern inputs, invariants and
operations. Operations have no loops, recursion or calls. The checker rejects
a program unless, for every operation, every aliasing of its address
parameters (`from == to`, `from != to`, ...) and every path:

- each `-` stays >= 0 and each `+` stays <= max_u256, proved from the path's
  requires and the invariants by a small sound prover over the integers that
  rejects when unsure;
- every invariant is preserved, including conservation (`sum(balance) ==
  total_supply`);
- no `require` follows a state write, so reverts are atomic;
- `ensures` and `modifies` clauses hold (in the deleted Rust checker only;
  check.tl does not have them yet);
- every invariant holds in the all-zero genesis state.

Errors name the operation, the invariant, the alias case and the path.
What tl-ledger expresses beyond scalars, maps and linear arithmetic:

- Value types: u256, u128 (bounded on every write), bool, and opaque
  address and bytes32 values in scalars and maps (map2 values too), compared
  only with `==`/`!=` against values of their type or 0. Externs may also
  hold u64, and a u64 extern keys a u64 map with no fit proof.
- Map keys: parameters, constants, scalar cells, and map cells up to three
  levels deep (`seen[ring[ptr]]`, `slot[index_of[a]]`). A key is read at its
  pre-state value, and a u256 cell keying a u64 map carries a proof that it
  fits.
- Arithmetic: `+`, `-`, and `*`/`/` by constants (floor). A quotient gets
  floor facts, so a rounding direction can be proved.
- Invariants: linear facts over scalars and `sum(m)`, conservation, and keyed
  invariants `invariant N[t: address]: ...` over `m[t]` and `sum(m[t])`,
  which state per-entry bounds and per-token conservation.
- Guards: `guard g: cond before states;` must hold on every path that writes
  those states, discharged by the path's facts, including `!=` on opaque
  values. A path whose opaque facts contradict each other is dead.
- Bounds: 32 states, 12 parameters (u256, u128, u64, address, bytes32), 16
  key terms per operation; the prover works with up to 64 symbolic values and
  256 facts per path.

With lang3:

- Checked `var * var` and `var / var`: the product must be proved not to
  overflow and the divisor nonzero; constants past 2^64 may be Mul/Div
  operands; a rejection prints a counterexample.
- `cost N` on an operation bounds the storage reads and writes of its
  worst path (`tlc cost` prints each op's count).
- Zones: states and parameters may be labeled `secret(Z)`, and an op marked
  `zone(Z)` or `declassifier(Z)`. `src-tl/flow.tl` checks information
  flow over the lattice public <= secret(Z): an op reads only its own zone's
  secrets; no secret value, map key or branch condition reaches a public
  write; an op that can revert on a secret condition writes nothing public;
  and only a declassifier lowers a label, with `declassify(...)`. Programs
  without labels check as before.

Tests for these are `scripts/lang2-test.sh` (`tests/lang2/` against
`tests/golden-tl/lang2/`), run by `scripts/test.sh`.

The native backend emits x86-64 machine code itself, with no assembler, LLVM or
libc: one straight-line function per operation over pointers to the cells it
touches. u256 arithmetic is carry chains that trap on the overflow the checker
proved impossible.

### tl0

tl0 is the smallest systems subset of tempolang that can express a compiler:
u64 values, u8 storage, fixed arrays and structs, functions, `while ... fuel N`
loops, one bump arena, and intrinsics for Linux syscalls. It compiles straight
to a static x86-64 ELF. What it can't prove statically it checks at run time
and traps: arithmetic overflow, out-of-bounds indexing, exhausted loop fuel and
recursion deeper than a fixed limit.

A program is several files concatenated in order (no imports), each followed
by the separator byte 0x1c; `priv` before an item (fn, var, const, struct)
keeps its name private to its file. Intrinsic names (the syscalls, the arena,
`mulhi`, `adc`, `sbb`, `carry`, `rotl`, `rotr`, `not`, ...) are
reserved. An argument naming a global array or struct passes its address.
tl0c keeps each function's nine hottest locals in registers (rbx, r12-r15,
r8-r11), weighted by loop depth, and the adc/sbb carry in r11.

#### tl0 safety: past bug classes as compile errors

Attributes on a function turn on checks that run after the program compiles
(`src-tl/tl0c/safety.tl`; `tlc check0` reports costs, trap sites and
allocation), so a program without them compiles as before:

- `@run` (a run-phase entry: nothing it reaches allocates) and `@init`;
- `@bound(N)`: worst-case steps, callees included, at most N (loops count
  by fuel or a proven iteration bound);
- `@total`: every trap site in it is proven unreachable and it calls only
  `@total` functions; `@consensus` is `@run` and `@total`;
- `@must`: its result is never dropped, overwritten unread or shadowed;
- `@rec(N)`: recursion whose first parameter drops at every call, depth at
  most N, with a cost bound through it;
- `@pre(...)`: preconditions assumed in the body and proven at each call;
  `@range(N)` on a var: every store is proven to keep it at most N;
- `@trusted`: audited primitives (`src-tl/lib/mem.tl`'s typed arena
  accessors) that `@total` code may call.

u256.tl's limb functions carry `@total`/`@bound` contracts.

### Consensus (src-tl/consensus, src-tl/proto)

Tempo runs commonware-consensus 2026.10.0 Simplex per epoch
(bls12381_threshold::vrf over MinSig, namespace TEMPO, n = 3f + 1).

- **Model**: proto/simplex.tl is the voting core as an I/O automaton, checked
  by the model checker (proto_mc, proto_mc_sym: safety over bounded views, 9
  of 10 planted bugs caught) and the DST. 2f+1 finalize votes count as a
  notarization, as in commonware.
- **Voter**: consensus/simplex.tl runs the same rules over 32-byte digests and
  u64 views: journal before broadcast, crash replay, passive observer mode,
  non-blocking handlers (sx_on_vote, sx_on_cert, sx_on_seed, sx_on_block,
  sx_on_timeout). Leaders come from commonware's elector::Random<Sha256>: V0
  before T12, V1 from T12; view 1 is (epoch + 1) mod n; view v + 1 is the
  seed signature of view v's certificate mod n (hashed with SHA-256 in V1),
  where the seed signature is the certificate's last 48 bytes.
  simplex_dst runs four voters against the model (differential, crash,
  byzantine node, pending hooks).
- **Wire and signatures**: consensus/codec.tl (Vote and Certificate codec) and
  consensus/verify.tl (BLS vote and seed signatures; certificates against the
  network identity) are tested byte for byte against commonware's own output
  (simplex_codec, simplex_codec_bls, simplex_elect). Those fixtures are
  generated by small commonware programs that are not kept in the tree.
- **Live replay**: simplex_devnet replays 260 finalization certificates from a
  4-of-5 validator devnet (tempo v1.18.3, T13) through the observer with BLS:
  every finalized digest is the block hash, the eth 'finalized' block matches,
  and every leader elected for a following view is the validator that mined
  its block. The certificates were fetched over RPC (consensus_getFinalization,
  whose certificate is a Finalization without its Certificate tag; each line
  stores the block hash and miner beside it). Only the captured data is in the
  tree; the fixtures are plain text read at run time.
- **Signing**: consensus/sign.tl evaluates the DKG public polynomial (genesis
  extraData, t compressed G2 coefficients) at x = i + 1 for participant i's
  share key and signs votes with a share (vote and seed partial signatures,
  as commonware's partial_sign_message). verify.tl checks an attestation's
  two signatures in one two-pairing check (e(s1 + r s2, g2) = e(H1 + r H2,
  pk), r from sha256 of both).
- **Validator**: drivers/sx_validator.tl is a voting member of a Tempo
  validator set: it listens on the member's registered address, every
  member dials it (net/peers.tl), and it runs consensus/simplex.tl actively
  (passive until its first finalization). A vote counts only for its
  authenticated sender; votes are BLS-checked when the loop is idle (a
  failure marks the sender faulty); certificates are BLS-checked before the
  voter sees them; each view's seed is recovered from t votes' partial seeds
  (threshold_recover_bytes) so the next leader is known without a
  certificate. Own votes are journaled (fdatasync) before they are sent.
  node_verify checks the proposed block from the broadcaster channel (hash =
  digest, parent hash, TempoConsensusContext = epoch, view, parent view,
  leader key); it proposes nothing yet (no execution in the driver), so
  views it leads are nullified. On the local 5-validator devnet (tempo
  v1.18.3, quorum 4) as participant 4: with all four Rust validators up, 72
  of 74 views it saw finalized include its finalize vote; with one Rust
  validator paused (SIGSTOP) for 60 s the chain finalized 32 more blocks
  (63 notarize, 17 nullify, 30 finalize votes sent; 379 of 379 incoming
  votes BLS-verified), while the same pause without the tl validator stopped
  finalization (one block in 60 s).

Node interface (frozen; the voter calls the node):

| Hook | Meaning |
|---|---|
| node_propose(parent, view, ts_ms, out) | build a child of parent, write its 32-byte digest to out; 1 or 0 |
| node_verify(parent, digest) | 1 valid, 0 invalid, 2 pending: asked again on the next event |
| node_certify(digest) | 1 ok, 0 nullify the view, 2 pending |
| node_block(digest, bytes, len) | block bytes for digest arrived (sx_on_block); 0 |
| node_finalized(digest, epoch, view, cert, certlen) | finalized, in order; cert = 0 when the node must fetch the certificate |

Before each node_verify, node_certify and node_propose call the voter sets
sx_hook_epoch, sx_hook_view, sx_hook_parent_view and sx_hook_leader (the
view's leader as a participant index; the voter itself when proposing).
sx_participant_pk(i, out) gives participant i's 32-byte ed25519 key from the
table installed per epoch with sx_participants(inst, pks, n), in commonware's
participant order (sorted keys). A block is valid only if its header's
TempoConsensusContext equals (sx_hook_epoch, sx_hook_view,
sx_hook_parent_view, key of sx_hook_leader), as tempo's verify_header checks.

Block bytes and digest. The consensus Block on the wire is exactly the RLP of
the execution block (no prefix, at most reth's MAX_RLP_BLOCK_SIZE):
rlp([header, transactions, ommers, withdrawals]). The header is TempoHeader:
rlp([general_gas_limit, shared_gas_limit, timestamp_millis_part, <Ethereum
header as a nested list>, consensus_context]), with
consensus_context = rlp([epoch, view, parent_view, proposer]), where proposer
is a 32-byte ed25519 key. consensus_context is a trailing field, omitted on
pre-fork blocks. The block must not commit to a block access list, and its
body must match the header's roots. The digest is the block hash,
keccak256(rlp(header)), the same hash eth_getBlockByNumber reports, and the
voter treats it as opaque.

## Bootstrap

- **tlc** (`src-tl/`, the files `src-tl/tlc.files` lists) is the whole
  toolchain in tl0: the tl-ledger lexer, parser, checker, prover,
  interpreter, x86-64 code generator and ELF writer, plus tl0's own compiler
  (`src-tl/tl0c/`). It provides `check`, `gen`, `run`, `dst` and
  `build0` (tl0 source on stdin, a static ELF on stdout).
- **The seed** (`seed/tlc`, pinned by `seed/SHA256`) is tlc built by
  itself. `scripts/bootstrap.sh` checks seed == stage1 == stage2: the seed
  compiles `seed/FILES` to stage1, which compiles them to stage2, byte for
  byte. tl0c's output depends only on the source bytes. After a change to
  `src-tl/`, `scripts/bootstrap.sh --update` rebuilds until a fixed point
  and the new seed is committed with the change.
- There is no Rust in the build. The Rust stage0 and the Rust tlc are in git
  history only: the seed's ancestry starts from a tl0c that the Rust stage0
  built, and was checked byte-identical with it before Rust was deleted
  (diverse double-compiling remains possible from that commit).
- **Tests** are `scripts/test.sh`: every src-tl program built by the seed;
  goldens frozen from the deleted Rust differentials
  (`tests/golden/<driver>.tar.gz`, `scripts/golden.sh`); tl0 programs with
  `// expect:` headers (`tests/tl0/`); the tl test drivers in
  `src-tl/tests/` with their goldens in `tests/golden-tl/`; DST mutants;
  translation validation; and the bootstrap. The one Rust crate left is
  `oracle/`, a thin shim around Tempo's own Rust precompiles.

## Node

`src-tl/node/` is a Tempo node in tl0: block import with Tempo's header and
body rules, sender recovery, the Tempo transaction handler (0x76 fee token and
FeeAMM, 2D nonces, keychain, key authorizations), the node-level precompiles
(TIP-20 and its factory, TIP-403, fee manager, nonce, keychain, DEX, channel
reserve, zone verifier), state roots, the validator hooks (`voter.tl`,
`propose.tl`) and a live follower that BLS-verifies finalization certificates
(`fin.tl`). Execution is tl-exec (`src-tl/exec`, through
`node_adapter.tl`); `node/rlp.tl` keeps only the stream encoder over the
shared `src-tl/rlp.tl` decoder. `node/sources.sh` picks the files for every
build (crypto, store, exec, precompile, state and handler seams, with stubs when
a lane is absent).

State has two forms. `STATE_FILES=full` (`state_full.tl` over tl-store's
`state.tl`) loads the genesis alloc and keeps the whole state, so a range
replays from genesis with no prestate or proofs and every block's root must
match. The follower snapshots that state (`snap.tl`; a `P <every> <path>`
line): every account, nonzero slot and code entry plus the parent fields the
next block's header checks and the fin identities, written to `<path>.tmp`
and renamed; `U <path>` resumes from one instead of genesis, re-hashing every
key and code and checking the rebuilt root against the snapshot's
(`snapshot_root=ok|bad`). `SNAP=<file> scripts/node-replay/run.sh` writes
one every `SNAP_EVERY` blocks and resumes from it on the next start. Without it the node is stateless: each block's parent state is the sparse
trie of its `W` lines (eth_getProof nodes at N-1, `witness.tl`), reads that
miss a witness node see empty state, and only a node the write-back needs makes
the root unavailable; a wrong root is a reject.

Vectors are text lines: `fetch.sh` writes `B/T/F/R` (and with PRE=1 the
prestate `A/S`), `genesis.sh` the chain and genesis alloc (`C/G/A/S`),
`fetch_witness.sh` adds `W`, `fetch_state.sh` the post-state `H/X/Y/Z`
and `fetch_witness_fix.sh` proofs for created contracts, precompile-written
slots and branch-collapse siblings (`scripts/node-witness/fetch-recent.sh`
runs all three inside the RPC's proof window, about 4500 blocks behind head on
rpc.tempo.xyz). PROOF_BATCH sets the eth_getProof calls per batch request
(default 40) and PROOF_JOBS the requests in flight (default 4).
Ranges longer than the proof window are fetched while the chain produces them
(`scripts/node-witness/fetch-rolling.sh`), and the live follower fetches the same
witnesses per batch with `WITNESS=1 scripts/node-follow/run.sh`, so it checks
state roots. The fix pass repeats until no block lists a collapse sibling (a
fetched sibling can unmask a deeper one).
`tests/node/vectors/` pins presto and moderato blocks across the T1, T4 and T7
forks, genesis ranges, an EIP-7702 block and TIP20ChannelReserve opens before
T7, between T7 and T12 and from T12.

Tests, each from the repository root with the tl0 compiler: `tests/node/run.sh`
(every driver over every vector plus gap, reorder, genesis and capacity
canaries, compared line by line with `expected.txt`), `fee`, `pc`,
`state`, `state_full` (genesis roots, overlay canaries and, given a
`genesis.sh` + `fetch.sh` range, a from-genesis replay), `snap`
(snapshot, resume, equal end roots and corruption canaries), `fin`
(certificates across an epoch boundary) and `paths` (factory, roles, FeeAMM
and fee distribution checked for gas, receipts and post-state). Set
`WS_DEBUG = 1` in `state_store.tl` to print a block's write set and witness
misses when a root differs.

## Mixed devnet

`scripts/mixnet/` runs one Tempo devnet whose validators and followers are
three clients: tempo (the Rust reference), the tempolang node and zempo
(tempoxyz/zempo, the Zig node, built outside this repository). It is plain
shell.

- **genesis.sh**: a generate-localnet directory for any validator count,
  base port, seed, hardfork and epoch length, built by tempo-xtask in a
  box (or locally). Genesis carries the epoch-0 DKG outcome in its extraData
  (public polynomial and players); each slot has an age-encrypted ed25519
  key, its BLS share and its execution p2p key. Validators reshare at every
  epoch boundary, and `--epoch-length` sets how often.
- **up.sh / down.sh / node.sh**: `VALS="tempo tempo tempo tl tl zempo zempo"`
  gives slot i to the i-th client, and `FOLS="tempo tl zempo"` adds a
  follower of each. Every node goes into a registry
  (`MIXNET/run/<name>/{kind,role,rpc,ports,log,cmd,pid}`), and node.sh
  starts and stops each one as a process group. Rust followers run
  `tempo node --follow ws://<validator>`. The tl follower
  (`tl-follow.sh`) loads the genesis alloc into the full state
  (`STATE_FILES=full`) and checks every finalized block from block 1: hash,
  execution, receipts, the BLS finalization certificate and the state root.
  A tl validator slot runs the full-state validator
  (`scripts/node-devnet/tl-validator-full.sh`: it executes every block,
  checks its roots, votes and proposes; `TL_VAL=stub` runs the header-only
  `tl-validator.sh`). Its history comes from a tempo validator's RPC and is
  cached next to its vote journal, so a restart fetches only the blocks
  finalized since. zempo runs a validator with `tempo node` and a follower
  with `zempo-dev devnet-follow` (`zempo-node.sh`).
- node.sh records the pid of each node's session leader (setsid forks when
  its caller leads a process group, so `$!` can be a parent that already
  left, and a second start would run a second signer with the same share)
  and sends its signals from a session of its own.
- **check.sh**: one round reads every node's finalized head and compares the
  block hash and state root at each height against the majority of the RPC
  nodes. It also reads the tl follower's verdicts and maps the tl
  validator's `F <view> <digest>` lines to heights. It counts mismatches,
  unchecked heights and stalls into `MIXNET/metrics`.
- **fault.sh / soak.sh**: kill, restart, pause, partition, isolate, delay
  and loss for any registered node. Partitions put each node in its own
  cgroup v2 and drop its traffic in an iptables chain. Delay and loss use
  netem on lo. soak.sh runs a seeded random schedule and never takes down
  more than f validators. quorum-test.sh shows that finalization depends on
  a given validator: it watches a tempo validator that it does not stop
  (a follower's head lags behind a stall) and times how long finality takes
  to resume after the critical validator restarts.

On a 7-slot devnet with 5 tempo and 2 tl validators, a tempo follower and a
tl follower, every node agreed on every finalized hash and state root. With
2 tempo validators stopped, the chain finalized only while both tl
validators voted, and it stalled when one of them stopped. Known gaps:

- sx_validator proposes nothing, so the views it leads are nullified.
- It runs epoch 0 only.
- After a restart it waits passively for a finalization, which deadlocks
  when its own vote is needed for one.
- The tl follower rebuilds its state from genesis on every restart.

## Verification

- **Checker**: proof obligations per operation, alias case and path, plus
  mutation canaries: known bugs (a dropped require, a double credit, a check
  after a write, ...) that must each be rejected with the expected error.
- **DST**: a seeded generator draws long random operation sequences with
  aliased addresses and edge values. Each operation runs through the
  interpreter and the native code side by side, and outcomes, every state cell
  and every invariant must agree after each one. A seed replays a run. The DST
  is written in tl0.
- **Native fuzzing**: random programs go through the checker, and for each
  accepted operation the native code must match the interpreter from random
  and extreme states. Checker fuzzing and prover property tests cover the
  checker itself.
- **Oracle**: every operation of tip20.tl, fees.tl and the precompile
  programs, in the interpreter and as native code, against Tempo's own Rust
  precompiles (below).
- **Crypto**: each primitive in `src-tl/crypto/` is checked against reference
  test vectors: the published sets (RFC, NIST, Wycheproof, EIP) and random
  vectors frozen from reference libraries under `tests/crypto/*/frozen/`
  (gzipped when large), run by `scripts/test.sh` through
  `src-tl/tests/crypto_*.tl` and by `tests/crypto/run.sh`, including the
  x86_jit.tl generated code paths (keccak, sha256, SHA-NI, blake2b).
  `tests/crypto/bench.sh` prints hash rates in CPU time. Constant time is
  checked twice. `ctlint.tl` checks the source: `ct_` functions have no
  branch, early return, secret loop bound, secret index or address, secret
  division or call outside `ct_`; `// ct-entry` functions (the public
  shells of signing, key agreement, AEAD and HMAC) may branch only on public
  values; an argument passed where the callee's parameter is `ct-public`
  must be public; and `tests/crypto/ctlint/required.tl` lists the secret
  entry points that must stay checked. `ctx86.tl` runs tl0c's own passes on
  every program that links the library (the crypto drivers, the validator,
  the transport) and checks the emitted code of each `ct_` function: every
  conditional jump goes to the trap or is a loop exit, and every call goes
  to a `ct_` function, so neither the source nor the compiler's lowering
  can add a data-dependent branch unseen.
  BLS12-381 (`bls12381_*.tl`) keeps Fp on six 64-bit limbs (Montgomery
  2^384, mulhi/adc), the tower lazily reduced with straight-line wide
  products, and checks MinSig signatures as one two-pair Miller loop over
  precomputed G2 lines with a shared final exponentiation; its vectors (RFC
  9380, frozen py_ecc, commonware MinSig, EIP-2537 and go-ethereum) run
  without Python (`tests/crypto/bls`, `tests/crypto/eip2537`), and
  `tests/crypto/bls/bench.sh` measures its throughput on process CPU time.
- **Consensus**: `src-tl/consensus/` holds a Simplex voter (`simplex.tl`),
  the commonware Vote/Certificate wire codec (`codec.tl`) and BLS
  verification of votes and certificates (`verify.tl`). `simplex_dst` runs
  the voter under DST with a byzantine node and differentially against
  `proto/simplex.tl`; `simplex_codec` decodes, checks and re-encodes golden
  bytes printed by commonware (`consensus/fixtures/`). The passive observer
  (`drivers/simplex_observe.tl`) replays a capture of channel 0 (votes) and 1
  (certificates) payloads as `0 <hex>` / `1 <hex>` lines, plus `I <identity>`
  and `P <i> <share pk>`, and prints finalized digests in order. Watching a
  live network also needs the commonware stream handshake and framed
  transport, and a peer slot in the validators' tracked set.

## Oracle

The oracle runs tempolang programs against Tempo's own Rust precompiles and
compares outcome, revert reason and every state cell after every operation,
on both tl sides: interp.tl and gen.tl's native code. Its only Rust is the
reference shim; everything that draws, compares, records, replays and mutates
sessions is tl0.

| Program | tl program | Reference | Forks |
|---|---|---|---|
| tip20 | examples/tip20.tl | TIP20Token and TIP403Registry | 7, 15 |
| fee_manager | examples/fees.tl | TipFeeManager over real TIP-20 tokens and a TIP-403 blacklist | 12 (fees.tl models T12 on) |
| tip403_registry | examples/precompiles/tip403_registry.tl | TIP403Registry | 15 |
| nonce | examples/precompiles/nonce.tl | NonceManager | 15 |
| validator_config | examples/precompiles/validator_config.tl | ValidatorConfig | 15 |
| stablecoin_dex | examples/precompiles/stablecoin_dex.tl | StablecoinDEX over real TIP-20 tokens and TIP-403 blacklists | 15 |
| account_keychain | examples/precompiles/account_keychain.tl | AccountKeychain | 15 |
| tip20_factory | examples/precompiles/tip20_factory.tl | TIP20Factory | 15 |
| address_registry | examples/precompiles/address_registry.tl | AddressRegistry | 15 |
| receive_policy_guard | examples/precompiles/receive_policy_guard.tl | ReceivePolicyGuard over pathUSD and TIP-403 receive policies | 15 |
| configurable_account | examples/precompiles/configurable_account.tl | ConfigurableAccount (ABI dispatch for its private entry points) | 15 |
| current_committee | examples/precompiles/current_committee.tl | CurrentCommittee | 15 |
| zone_factory | examples/precompiles/zone_factory.tl | ZoneFactory over TIP-20 tokens and TIP-403 bindings | 15 |
| validator_config_v2 | examples/precompiles/validator_config_v2.tl | ValidatorConfigV2, migrating from ValidatorConfig | 15 |
| storage_credits | examples/precompiles/storage_credits.tl | StorageCredits and the TIP-1060 SSTORE hook | 15 |
| tip20_channel_reserve | examples/precompiles/tip20_channel_reserve.tl | TIP20ChannelReserve over a real TIP-20 token, TIP-403 and TIP-1060 | 15 |

### Pieces

- **tl-ref** (`oracle/`, its own cargo workspace, depending on nothing in the
  tree): `tempo-precompiles` from tempoxyz/tempo pinned as a cargo git
  dependency, behind the wire protocol below on stdin/stdout. `full.rs` is
  TIP-20 (a token from the TIP20Factory on a `HashMapStorageProvider`, every
  op through the entry point `tip20/dispatch.rs` calls, under a checkpoint
  reverted on error; it answers tip20.tl's externs from its own state, edits
  the registry as policy admin, signs permits and sets the block time).
  `fees.rs` and `precompiles/` serve the other programs, `proto.rs` and
  `proto_programs.rs` the frames, and `meta.rs`/`tables.rs` hold each
  program's state, op and key names as static tables: the shim never parses
  tl, and a frame naming something its table lacks gets ERROR.
- **live driver** (`src-tl/oracle/live.tl`, `src-tl/drivers/oracle_live.tl`,
  and one generator per program, `src-tl/oracle/gen_<program>.tl`): spawns
  tl-ref, draws a session from a seed (ops by weight over a universe of
  actors, probes and tokens, amounts at the edges, policy edits, clock moves,
  permits signed validly or not, edge states such as a nonce at 2^64 - 1 or a
  policy counter near 2^64), runs each op on both tl sides and compares, and
  can record the session as a trace.
- **replay driver** (`src-tl/oracle/replay.tl`, `src-tl/oracle/native.tl`,
  `src-tl/drivers/oracle_replay.tl`): replays a trace the same way.
  `--native-mutant OP N` flips the N-th conditional jump of OP's native code;
  `--scan` counts a trace's frames.
- **trace mutator** (`src-tl/drivers/oracle_mutate.tl`): `oracle_mutate IN
  OUT FLIP CELL INDEX [HEAD]` flips one OP outcome and one compared cell so a
  replay reports exactly those two divergences; `-` turns either off and HEAD
  cuts the trace. It always writes v3, so `oracle_mutate IN OUT - - -`
  compacts a trace.
- `src-tl/oracle/trc.tl`: the v3 delta codec the three drivers share.

### Wire protocol

All integers little-endian. `frame := u32 tag | u32 n | n x word`, a word
being a u256 as four u64 limbs, least significant first. A name (op, state,
extern, revert reason, env kind) is ASCII packed into one word, byte i of the
name in byte i of the word. A request's tag says what it is; a reply's tag is
its status: 0 OK, 1 REVERT (words: the reason name), 2 ERROR (words: the
message).

| Tag | Request | Words | OK reply |
|---|---|---|---|
| 1 | NEW | fork, actors, [program name, seed] | tip20: token, then the universe's addresses; others: the program's address, then the addresses |
| 2 | OP | op name, its arguments in parameter order, [context words] | none |
| 3 | CELLS | (state, k0, k1) x m; m = 0 repeats the previous list | value x m |
| 4 | EXTERNS | none | (extern, key, value) x m, every one-key extern cell over the universe |
| 5 | ENV | kind, a, b, c | none |
| 6 | REGRANT | none | none (DEFAULT_ADMIN_ROLE back to actor 0) |
| 7 | COUNTER | none | the TIP-403 policy id counter |
| 8 | TIME | timestamp | none |
| 9 | PERMIT | owner, spender, value, deadline, mode, v | none |
| 10 | UNIVERSE | none | six counts (actors, addresses, roles, logo URIs, policy ids, simple policies), then those keys |
| 16 | EXTERNS2 | none, or the coming OP's words | (extern, k0, k1, value) x m, two-key externs included |
| 17 | EDIT | the edit, as text | none (only in traces of the former Rust recorder) |
| 18 | WITNESS | an OP's words | the same words with each WITNESS argument filled by the reference |

- Revert reasons are the reference's variant names (TIP20Error,
  RolesAuthError, the inner variant of the other precompiles' errors);
  Panic(0x11) is UnderOverflow. Cell values: amounts as u256, bools 0 or 1,
  addresses and bytes32 as their u256, logo_uri as keccak256 of the URI.
- A cell list over the universe is every non-extern state's cells over the
  domains of its key types.
- tip20 ENV kinds, as the policy admin: create (a = 1 whitelist, 0
  blacklist), compound (sender, recipient and mint-recipient policy ids),
  modify (policy id, account, 1 add or restrict / 0 remove). PERMIT modes:
  valid, wrong_key, wrong_nonce, wrong_deadline, bad_v (v = the sixth word),
  flip_v; the next EXTERNS answers permit_signature_ok by recovering that
  signature and the next OP permit passes it to the precompile.
- fee_manager: collect_fee_pre_tx's context word is the block's beneficiary;
  EXTERNS2 with the OP's words prices it (amounts out, LP minted, burn
  shares, on the state before the call). ENV kinds: blacklist (account, 1/0),
  pause (token, 1/0), endtx (transient storage clears, as the handler does
  after collect_fee_post_tx or a failed collect_fee_pre_tx). The fee manager
  is a holder: FEE_MANAGER is in every address domain, is_fee_manager[a] is a
  == FEE_MANAGER, and the reference's balanceOf(t, FEE_MANAGER) is split as
  fees.tl does, fm_balance[t] (its obligations: pool reserves, collected
  fees, open escrow) plus balance[t][FEE_MANAGER] (the rest). FEE_MANAGER as
  a payer is refused ahead of the precompile by the handler's caller
  contract (REVERT FeeManagerPays or FeeAccounting). The ghosts fee_escrow
  and token_supply read 0 and the sum of all balances.
- Precompile programs: TIME sets the block timestamp; ENV kinds are edge
  states set in the reference's raw storage (nonce: ring_ptr, nonce;
  validator_config: genesis; tip403_registry: genesis, counter), whose effect
  the next CELLS and EXTERNS2 carry. WITNESS arguments are those a program
  pins with a require to a cell the language can't key by yet (marked
  "// WITNESS"): the driver sends WITNESS and runs the op with the reply.
  A name longer than 32 bytes (KeyAuthorizationWitnessAlreadyBurned)
  travels as its first 32 bytes and is compared so.
- stablecoin_dex (`precompiles/stablecoin_dex.rs`): genesis has pathUSD
  (QUOTE) and tokens at the factory addresses 0x20c0..01 (BASE), ..02 and
  ..03, BASE and pathUSD in the actors' wallets, each with a TIP-403
  blacklist. UNIVERSE: actors, the DEX, the tokens, zero; bytes32 book words
  0..4 (BOOK = 1, BASE against pathUSD); u64 order keys, tick ids (tick +
  32768) and 2^64 - 1. Cells are the reference's (internal balances, orders,
  book keys) except bid_escrow, a shim ghost: base_to_quote(amount, tick, Up)
  at placement less each fill's quote paid out. EXTERNS2 takes the coming
  OP's words: base/quote_wallet_short say the op pulls more from the
  sender's wallet than it holds; base_ok/quote_ok are two-key
  (ensure_transfer_authorized(from, to)). WITNESS fills the book of
  create_pair, a bid's quote amount, a cancel's refund and maker, and the
  head order (maker, id, amount) of a swap's best bid or ask. Modelling
  bounds: a swap that would walk past the head order answers MultiOrderWalk,
  a full fill of a flip order FlipNotModelled, without calling the
  reference; a swap into an empty side is WitnessMismatch. swap_exact_out
  fills (paying the ask's maker) before the taker pays, so a maker taking its
  own ask pays from that credit; swap_exact_in takes the taker's input first.
  ENV kinds: genesis, pause (token, 1/0), blacklist (token, account, 1/0).
- account_keychain (`precompiles/account_keychain.rs`): UNIVERSE: actors,
  zero, two key addresses; bytes32 words 0, three key-authorization
  witnesses, then spending_limit_key(a, k) for every address pair; u64 limit
  periods. Cells are the reference's raw storage (key rows, spending limits,
  the scope tree's is_scoped and targets, burned witnesses, the transient
  transaction_key and tx_origin). WITNESS fills limit_key (from sender and
  key_id, or account and transaction_key) and a rollover's next period end.
  apply_limit runs the reference's authorize_key with one TokenLimit on a
  blank row under a reverted checkpoint and keeps only the limit's slots.
  The verdict externs (invalid_parent, retired_root, valid_delegate,
  scope_invalid) are probed on the reference; invalid_duplicate_tokens holds
  only when the authorize enforces limits. ENV kinds: genesis, restrictions
  (a = 1: the next authorize carries a duplicate token limit; b = 1: a scope
  beside allow-any).

### Traces

A trace is a magic word ("TLORTRC1", "TLORTRC2" or "TLORTRC3") and then
request and reply frames in pairs, exactly as exchanged. A v1 trace (the
former Rust recorder) is NEW, the genesis CELLS, then per step ENV or
EXTERNS, OP and CELLS, with REGRANT every 512 steps. A v2 trace (the live
driver) adds per seed UNIVERSE and TIME, and per step optional COUNTER, TIME,
PERMIT, EXTERNS2 and WITNESS; one trace may hold several seeds.

v3 is v2 with compaction: an OK reply to CELLS, EXTERNS or EXTERNS2 whose
words mostly repeat the previous OK reply to the same request may be written
with status 3, DELTA, as (index, value) pairs patching that previous reply.
Replies to those requests are the whole state or every extern cell, so this
takes the fee manager's 3,788-op session from 411 MB to 2.8 MB (142 KB
gzipped). tl-ref never sends DELTA.

Replaying: CELLS after an OP are compared with the tl side's state after
running that op with the preceding EXTERNS or EXTERNS2 loaded (outcome first,
then every cell); CELLS after anything else are loaded. A mismatch prints one
"divergence" line and loads the reference's value, so it counts once. The
summary is "cover: n/N ops ok and checked", then "replay: N ops, M matched, D
divergences (C cells)" and the same "native:" line.

### The gate

`tests/oracle/run.sh` (no cargo; `TL0C=seed/tlc` builds the drivers) replays
the checked-in traces of `tests/oracle/traces.txt` (gzipped v3, recorded from
the reference) and expects every op matched on both sides and the listed
cover; checks the mutator; and requires every planted bug of
`tests/oracle/mutants.txt` to be caught: source edits of each program, and
flipped jumps in native code that only the native side may report. TL_HEAVY=1
replays the programs' traces whole (by default their first 400 ops); TL_REF
adds live sessions and the live-only mutants (a permit nonce that never
moves needs a permit that succeeds). FRONT names another tl0 front end: the
precompile programs need lane lang2's, and are skipped with a message by a
front end that rejects them.

    (cd oracle && cargo build --release --bin tl-ref -j2)
    TL_REF=oracle/target/release/tl-ref TL_HEAVY=1 tests/oracle/run.sh
    oracle_live examples/tip20.tl oracle/target/release/tl-ref 15 1 5000 4 out.trc
    oracle_replay examples/tip20.tl out.trc

`oracle_live PROGRAM TL-REF FORK SEED STEPS [SEEDS [TRACE]]` prints a
divergence line per mismatch and a summary per seed, and exits 1 on any
divergence. The program is named by its file: tip20, fees, tip403_registry,
nonce, validator_config, stablecoin_dex, account_keychain, tip20_factory,
address_registry, receive_policy_guard, configurable_account,
current_committee, zone_factory, validator_config_v2, storage_credits,
tip20_channel_reserve.

### Factory, registry, guard and configurable accounts

**tip20_factory** (`oracle/src/precompiles/tip20_factory.rs`,
`gen_tip20_factory.tl`). Genesis: an initialized TIP-403 registry and
factory, no tokens; ENV genesis restarts it (one in 150 steps), since every
derived id is created once. UNIVERSE: four actors; five salts, the currencies
"USD", "EUR" and "" and four logo URIs as bytes32 words (their keccak256;
the shim maps them back to strings); u64 ids 0, 1, 2, 3, 1023, 1024,
2^64 - 1 and the derived id of every (actor, salt). WITNESS: token_id of the
create ops (compute_tip20_address). ENV mode picks the quote token's address
(prefixed, unprefixed, zero) and the reserved target's, which the externs
quote_has_prefix, quote_is_zero and target_has_prefix report. Bound:
create_token's AddressReserved needs a salt whose derived id is below 1024
(a 2^-54 search), so sessions never reach it.

**address_registry** (`address_registry.rs`, `gen_address_registry.tl`).
Genesis: an empty registry. A registration needs a 32-bit proof of work, so
the only registering pair is the one the reference mined (test_util's
VIRTUAL_MASTER, actor 0, with VIRTUAL_SALT); it registers once per genesis
and then collides. UNIVERSE: the actors, address(0), a virtual and a TIP-20
address; the mined salt, 0 and two other words; the mined master id, 0, 1.
WITNESS: master_id. ENV squat registers the mined id to another address
(register_virtual_master_unchecked), so a collision can name another master.

**receive_policy_guard** (`receive_policy_guard.rs`,
`gen_receive_policy_guard.tl`). Genesis: pathUSD (actor 0 issuer, pauser,
admin; actor 1 BURN_BLOCKED_ROLE) under a blacklist transfer policy, the
address registry with VIRTUAL_MASTER registered, the guard and the keychain.
store_blocked is pub(crate), so the shim drives it as TIP-20 does: per
receipt nonce and kind a fixed inbound (originator, recipient, recovery
authority, memo) whose recipient's receive policy blocks the token (reason
1) or the sender (reason 2), sent by transfer_with_memo or mint_with_memo
with the token unpaused and its transfer policy allow-all for that call.
Receipt keys hash the block time, which this program keeps fixed, so the
bytes32 domain holds every receipt key of nonces 1..=10 and 2^64 - 2 (by
reason and kind) and the shim keeps their receipts for claim and burn.
WITNESS: store_blocked's key. ENV nonce moves the nonce back into that
window (the driver never re-stores an unclaimed receipt); ENV pause and
black edit the token. Bounds: invalid reasons and kinds cannot reach the
guard through TIP-20, receiver_invalid needs a master to unregister, and
spending_limit_exceeded needs an access key: never drawn.

**configurable_account** (`configurable_account.rs`,
`gen_configurable_account.tl`). Genesis: the precompile alone. update_config
and upgrade_account are private, so the shim encodes their ABI calls and runs
Precompile::call; set_authority and register are called directly. The
shim keeps the config it installed per account and reads config_version by
hashing it against the stored commitment. UNIVERSE: four actors and
address(0). ENV mode makes the next config invalid in one of nine ways (each
maps to its own update_config error, the externs next_bad_owner and the five
after it) or the current config stale; ENV code gives an account code.

**current_committee** (examples/precompiles/current_committee.tl against
CurrentCommittee, TIP-1070; oracle/src/precompiles/current_committee.rs,
src-tl/oracle/gen_current_committee.tl). Genesis is the empty committee at
epoch 0. UNIVERSE: four actors and the zero address; bytes32 words are the
ids of a few committees (0 for the empty list, else keccak256 of the keys'
concatenation; ids is read through getCommitteeMembers and hashed the same
way); u64 ids are epochs at the edges. Half the calls come from the zero
address (the system). No witnesses or ENV. The only check, sender == 0, is
also the program's guard, so dropping it is rejected by the checker before
the oracle sees it.

**zone_factory** (examples/precompiles/zone_factory.tl against ZoneFactory,
TIP-1091; zone_factory.rs, gen_zone_factory.tl). Genesis is the protocol's
slot 0 (initial_zone_factory_config: next_zone_id 1, owner actor0) over
pathUSD and three TIP-20 tokens: one bound to a TIP-403 policy, one created
under T8 (no binding: tokens from T9 on are bound at creation), one bound
with a name past 31 bytes. A config word is the id of one of the shim's
createZone parameter sets (the token apart); zone_config[id] reads zones(id)
and names the set whose modes, admin, sequencers, threshold and rpc URL the
record holds (with its zoneId, portal and verifier checked). Externs: is_tip20
and transfer_policy_set from the factory and the registry's getters; the
metadata, closed-loop and sequencer-set verdicts are the reference's own
(createZone on a scratch genesis with a passing partner). ENV genesis and
ENV next_zone_id (the u32 counter's end); the counter only moves up within a
genesis, since a zone id created twice answers AlreadyInitialized from portal
storage the program leaves out. Not modelled: the portal's storage and code.

**validator_config_v2** (examples/precompiles/validator_config_v2.tl
against ValidatorConfigV2, with ValidatorConfig V1 in the same storage as
the migration's source; validator_config_v2.rs, gen_validator_config_v2.tl).
ENV genesis gives a fresh, uninitialized V2 over a V1 with 0..6 records the
shim draws from a seed (keys mostly valid Ed25519, now and then a non-point
or a repeat; ingresses mostly valid, now and then a hostname or a repeat; a
quarter inactive); with none the driver initializes V2 at once, else it
migrates. ENV block moves the block number (never 0). UNIVERSE: eight actors
and the zero address; bytes32 words are ten Ed25519 public keys the shim
holds the private keys of (it signs each add and rotate message), keys with
a bad signature, a malformed signature and a non-point, the ingress keys of
thirteen endpoints (the reference's keccak of the socket address; invalid
ones by their string) and five egress strings. Endpoint and signature
verdicts are the reference's (addValidator on a scratch genesis). Cells come
from the getters (active_idx from getActiveValidators' order), ingress_holder
checked against the raw active_ingress_ips, and the packed migration
counters from config's slot. WITNESS: a record's address, the record in the
last active slot, and V1 record idx's address, key and ingress key. Left out
(read 0): a rotation snapshot's key, ingress, egress and fee recipient, and
a migrated record's egress. A name word holds 32 bytes, so
set_network_identity_rotation_epoch travels as its first 32 and tl-ref
matches it by that prefix.

### storage_credits

Genesis is an initialized StorageCredits on a T15 provider whose
NonCreditableSlots name actor 0 as fee payer of pathUSD with a keychain fee
key. UNIVERSE: the four actors, the precompile, the fee token and the
keychain; bytes32 words are storage slots: 0, 1, 0x33, each actor's pathUSD
balance slot and each actor's keychain spending-limit slot (the two kinds of
non-creditable slot). credits is the persistent word at uint256(account);
credit_mode, budget and pending_refunds are limbs 0, 1 and 3 of the transient
word there. sstore_clear and sstore_create are real SSTOREs through the
provider, which runs sstore_storage_credits after each: the slot is set up
(nonzero, or a zero scratch slot) and restored with accounting off, and only
the write that crosses zero runs with it on. end_budget is with_budget(owner,
1) around nothing: its reset to Preserve. Externs are the provider's
verdicts (is_non_creditable_slot, the minting switch, which the provider
keeps on). ENV: feectx (fee payer, keychain key or none, no fee token),
credits and pending (raw edits to 2^64 - 1 and its neighbours, so the
saturating adds are reached), endtx (transient storage clears). Not modelled:
gas, so out-of-gas halts; a corrupt balance word (Fatal).

### tip20_channel_reserve

Genesis: pathUSD, the channel token TOKEN (0x20c0..01) from the factory with a
TIP-403 blacklist as transfer policy, each actor minted 10^12; actors 0 and 2
hold a TIP-1028 receive policy whose sender policy is a second blacklist;
StorageCredits and the reserve initialized. NEW's first word is TOKEN (the
replay driver sets the program's TOKEN constant from it). UNIVERSE: actors
(key-derived: they sign vouchers), zero, TOKEN, the reserve, the receive
policy guard and two signer keys; the bytes32 words are sixteen channel ids
of fixed descriptors (channel i: payer actor i / 4, payee, operator,
authorized signer and salt by i % 4, the same expiring-nonce hash), which
the generator derives from the index as the shim does. Every op runs as the
dispatcher runs it (preserve_storage_credits first, under a checkpoint),
with the context hash seeded before each open unless open_context_unset.
balance[reserve] reads 0 (the reserve's balance is reserve_balance); held is
the supply less it; the channel cells come from getChannelState (escrow =
deposit - settled, headroom = 2^96 - 1 - deposit while open); storage_credits
is storageCredits(payer), which real TIP-1060 accounting moves through
with_budget and track_minted_credits. voucher_ok and capture_above_voucher
are priced on the coming OP (EXTERNS2): the shim signs the op's voucher
(valid, another key or malformed, by ENV voucher, which also sets close's
cumulative amount) and checks it with SignatureVerifier::recover. Other ENV
kinds: pause, blacklist, rblock (the receive policies' sender blacklist),
retire (a configuration commitment), newtx (transient storage clears, so a
closed id reopens), context, credits (raw channel credits, with the
reserve's own TIP-1060 balance kept backing them). Not modelled: virtual
addresses (Recipient::resolve is the identity), mints to the reserve and
payees that are the reserve, mints a receive policy diverts to the guard.

## Next

- Two-state specs (`ensures`, `modifies`) in check.tl.
- tl-ledger for the rest of the payment state (TIP-403, the fee manager).
- tl-exec, tl-proto and tl-store, each with its checker, interpreter and
  native backend.
- The oracle extended to each new language, and to the remaining
  precompiles.

## Networking (src-tl/net)

src-tl/net is a minimal commonware 2026.10.0 transport in tl0. It uses
syscall6 sockets and needs no new intrinsics. A tl observer uses it to join
a Tempo validator's consensus p2p network.

- **stream.tl**: the SAKE handshake (V0 and V1, dialer and listener) and
  the CUPS record layer (V0 and V1) over ChaCha20-Poly1305.
- **conn.tl, sock.tl**: blocking TCP connections.
- **p2p.tl**: authenticated::lookup messages (Data and Ping) and the
  epoch-mux prefix.
- **drivers/net_observe.tl**: the live observer.
- **drivers/net_devnet.tl**: devnet tooling. It reads the identity from
  genesis, checks finalizations against JSON-RPC, and runs the BLS replay
  gate.

Tempo's settings:

- SAKE V0 and CUPS V0.
- Handshake namespace union_unique("TEMPO", "_P2P") followed by "_STREAM".
- Channels: 0 votes, 1 certificates, 2 resolver, 3 broadcaster, 4 marshal,
  5 dkg. Votes, certificates and resolver carry a varint(epoch) mux prefix.

Validators accept only tracked peers, which are the DKG players and next
players. An observer therefore runs under a tracked key, such as a devnet's
spare validator slot. It listens on that slot's registered address and lets
the validators dial in, because a lookup listener can drop the observer's
own dial during its reservation cooldown.

Gates, all Rust-free and run from the repository root:

- **net_stream**: the key schedule against
  tests/crypto/transcript/fixed.txt, plus commonware golden vectors in
  tests/net/stream_vectors.txt for both roles and all version
  combinations.
- **net_p2p** and **net_tcp**: message framing, and loopback TCP between tl
  peers.
- **net_devnet**: a live p2p capture of a Tempo v1.18.3 devnet. Its
  certificates are BLS-verified against the genesis identity, and its
  finalizations match the chain.

tests/net/interop.sh runs against real commonware peers through net-shim/,
a test-only Rust oracle with its own cargo workspace. The script skips when
cargo is absent.

- **peers.tl**: the validator's peer set: one listening socket, one
  authenticated connection per committee member (a newer one replaces the
  older), polled together, pings every 5 s, send and broadcast with the
  epoch prefix on the muxed channels.

net_devnet's capture also carries the genesis polynomial ("P"), so the
replay gate BLS-checks every captured vote against its signer's share key
(19 of 19) and a vote signed by sign.tl. 'net_devnet share GENESIS SHARE'
checks a validator's share file against the polynomial.
