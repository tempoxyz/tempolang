# tl-oracle: tip20_core.tl against Tempo's Rust TIP-20

A differential oracle. It runs random TIP-20 operation sequences through
two implementations and compares them after every operation:

- **tl**: the tl-ledger interpreter (`tempolang::interp`, the executable spec)
  on [examples/tip20_core.tl](../examples/tip20_core.tl).
- **reference**: Tempo's own Rust TIP-20 precompile, `tempo-precompiles` from
  tempoxyz/tempo pinned at `123d4f714102cbb252cc390c3990be59e04320a2`, used
  as a real cargo git dependency (not vendored). It runs the way its own unit
  tests run it: `HashMapStorageProvider` + `StorageCtx::enter`, a token
  created through the TIP20Factory by `test_util::TIP20Setup`, and the public
  entry points `transfer`, `approve`, `transfer_from`, `mint`, `burn` and
  `set_supply_cap`. Each call runs under a storage checkpoint that is reverted
  when it fails, as the precompile's EVM call frame would be.

This replaces zempo (the Zig port) as ground truth for tl's TIP-20 program.

It is its own cargo workspace, outside tlc: tlc stays std-only with zero
dependencies, and only this crate pulls the reference (alloy, evm2, commonware
and the rest). `Cargo.lock` started from tempo's own lockfile at that commit
so the reference builds with the versions it is tested with.

## What it compares

After every operation: success or revert; the revert reason (tl's error
name against the reference's `TIP20Error` variant or `Panic` kind); every
balance and every allowance of the actor pool; `total_supply`; `supply_cap`;
tl's own invariants; and on the reference, TEMPO-TIP1/2/7 from
tips/verify/test/invariants/TIP20.t.sol (sum of balances equals supply,
supply within cap, cap within max_u128).

Operations are drawn from a pool of 4 actors, so aliasing (`from == to`,
`owner == spender`, `spender == from`, ...) is frequent, with amounts at the
edges: 0, 1, the exact balance, allowance or cap room and each +-1, max_u128,
max_u128 + 1, max_u256, max_u256 - 1 and random 64, 128 and 256-bit values;
approvals of max_u256 (infinite allowance) a quarter of the time; supply cap
changes below, at and above the supply and max_u128. Both forks that change
the code path run: T7 (`_transfer`'s pre-T8 read-compare-write) and T15 (the
latest, `sdec` on the balance slot). After a divergence tl is reset to the
reference's state, so each divergence is counted once, at its cause.

## Run

    cargo test --release -j2                       # 6 tests, a few seconds
    cargo run --release -j2                        # 16 seeds x 4000 ops x {T7, T15}
    ORACLE_SEEDS=32 ORACLE_OPS=20000 cargo run --release
    ORACLE_SEED=0x5eed0003 cargo run --release     # replay one seed
    ORACLE_PROBE=1 cargo run --release             # add out-of-model recipients

The CLI prints divergences grouped by class with the first example of each and
exits 1 if there is any.

## Results

1,280,000 ops (32 seeds x 20,000 x 2 forks; 601,430 succeeded, 678,570
reverted): **no outcome, state or invariant divergence**. 1,265,934 ops match
in every respect. The other 14,066 all fall in one known class:

- **mint past 2^256** (`KNOWN_MINT_OVERFLOW`): when `total_supply + amount`
  overflows u256, the reference's `_mint` does `checked_add` first and fails
  with `Panic(0x11)`, while tl's `require amount <= supply_cap - total_supply`
  reverts `SupplyCapExceeded`. Both revert with no write; only the revert data
  differ. tl has no Panic reason yet (README, Next 2).

The probe (`ORACLE_PROBE=1`, adding the zero address and pathUSD to the pool)
finds the **recipient-validation gap**: the reference refuses a transfer,
transfer_from or mint to the zero address or a TIP-20 token address with
`InvalidRecipient`, checked before balance, allowance and cap, while
tip20_core.tl credits them. tip20_core.tl leaves this out on purpose in v0; a
drop-in would need it.

`oracle_catches_checker_accepted_mutant` shows the oracle catches what the
checker cannot: removing the infinite-allowance rule from transfer_from keeps
every invariant (the checker accepts it) but diverges from the reference.

## Not covered

Roles (every actor holds ISSUER_ROLE; unauthorized calls are not generated),
pause, TIP-403 and TIP-1028 policies (the default allow-all policy), virtual
addresses, access-key spending limits, rewards (nobody opts in), memos,
permit, events and gas. Revert data are compared by error name, not by the
ABI-encoded arguments.



# The full surface: tip20.tl, three implementations

[src/full.rs](src/full.rs) runs all 26 operations of
[examples/tip20.tl](../examples/tip20.tl) (transfers and memo variants,
approve, permit, mint and burn with memos, burnBlocked, burnAt, setSupplyCap,
pause, unpause, changeTransferPolicyId, setLogoURI, setNextQuoteToken,
completeQuoteTokenUpdate, distributeReward, setRewardRecipient, claimRewards,
grantRole, revokeRole, renounceRole, setRoleAdmin) through three
implementations in one loop:

- **interp**: tl's interpreter on tip20.tl;
- **native**: tl's own x86-64 code for tip20.tl (tempolang::exec), on a pool
  store holding every cell of the key universe;
- **reference**: the precompile's public entry points (as tip20/dispatch.rs
  calls them, burnBlocked with check_protected) with the real TIP-403 registry.

Externs come from the reference before every step. may_send, may_receive and
may_mint_to are TIP403Registry::is_authorized_as under the token's effective
policy (so they follow the registry, compound policies and its
always-authorized addresses); policy_exists is the registry's answer; and
reserved_recipient, when the program declares it, is the receive-policy guard
from T6. Recipient::validate and check_burn_address are pub(crate) in the
reference, so invalid_recipient and protected are rebuilt from the public
constants they read.

The other externs:

- **block_timestamp**: the storage provider's timestamp
  (HashMapStorageProvider::set_timestamp). Each seed starts at T0 plus a
  seed-dependent offset; one op in four moves it forward by 0..39 seconds.
- **permit_signature_ok**: actors are key-derived (full::actor_key, k256 0.13.4,
  already in the graph through alloy-consensus). Before each permit the
  harness signs the EIP-712 digest (PERMIT_TYPEHASH and domain_separator are
  public) with the owner's key: half the time correctly, otherwise with
  another actor's key, over nonce + 1, over deadline + 1, with v of 0, 1 or
  29, or with the parity flipped (Reference::prepare_permit). The extern is
  whether k256 recovery (v 27/28 only) yields the owner. Half the deadlines are
  the current timestamp -1, +0, +1 or +3600.
- **root_key_retired**: StorageCtx::is_retired_root (public). From T14 the setup
  writes a configuration commitment for actor 3, so its correctly signed
  permits revert RootKeyRetired at T15.
- **logo_uri_too_long, logo_uri_invalid**: tl's URI is keccak256 of the string
  (0 for empty). The generator draws from full::logo_uris (each allowed scheme,
  upper case, empty, javascript:, ftp:, no scheme, empty scheme, bad first or
  inner character, exactly 256 and 257 bytes, over-long with a bad scheme);
  validate_logo_uri is pub(crate), so the verdicts are rebuilt from
  MAX_LOGO_URI_BYTES and ALLOWED_LOGO_URI_SCHEMES. The bytes32 key domain is
  the role ids and the URI ids.
- **valid_quote_token**: not pathUSD, TIP20Factory::is_tip20, and for a USD
  token a USD candidate (the checks set_next_quote_token makes after the role
  check). The setup creates three more factory tokens: a USD token quoted in
  pathUSD, a USD token quoted in this token, and a EUR token.
- **quote_update_cycles**: complete_quote_token_update's walk from
  next_quote_token over the public quote_token getters. Completing to this
  token or to the token quoted in it cycles.

Rewards: from T7 distributeReward and setRewardRecipient return at once, so
the setup runs a short T6 interlude (set_spec): mint, opt actor 2 in to itself
and actor 3 to actor 0, distribute 777,777 and settle both holders, then
returns to the fork under test. claimRewards then pays actor 2 and actor 0
their frozen reward_balance out of the token's own balance. Actor 1 stays at
zero balance (tests/shim.rs relies on it).

Setup: a factory token with admin actor 0, ISSUER for actors 0 and 1, PAUSE
for 1, UNPAUSE and BURN_BLOCKED for 2, BURN_AT for 3; a whitelist, a blacklist
and a compound policy. One step in eight is a registry edit by the policy
admin (create a simple or compound policy, add or remove a member), which tl
sees only through its externs. Senders are actor 0 a third of the time; one
address in eight is a probe: zero, pathUSD, the fee manager, the receive-policy
guard, a zone portal, the token itself. Every 512 steps the harness gives
DEFAULT_ADMIN_ROLE back to actor 0 on all sides, so long runs keep exercising
role-gated ops.

Compared after every op: interp against reference (outcome, reason, every
cell of balance, allowance, total_supply, supply_cap, paused,
transfer_policy_id, roles, role_admins, permit_nonces, logo_uri,
next_quote_token, quote_token and reward_balance over the universe, and
invariants)
and native against interp (the same). Reference reasons are variant names;
Panic(0x11) is tl's UnderOverflow.

    ORACLE_PROGRAM=full cargo run --release -j2           # 16 seeds x 4000 ops x {T7, T15}
    ORACLE_PROGRAM=full ORACLE_VERBOSE=1 cargo run --release   # + per-op counts and reverts seen
    ORACLE_SOAK=200 cargo run --release                    # fresh seeds; prints every failing seed
    ORACLE_SOAK=200 ORACLE_BASE=0x1234 cargo run --release # the same soak again

A soak prints FAIL seed=... with the replay command for each (seed, fork)
with an unknown divergence, and exits 1 if there was one.

## Results

tip20.tl at lane/tip20 293443e (19 ops): 1,121,424 ops and 158,576 registry
steps (32 seeds x 20,000 steps x {T7, T15}; 190,180 ops succeeded, 931,244
reverted): 1,120,050 ops matched on all three implementations. Native against
interp: no divergence of any kind. Interp against reference: one class, every
member an op whose recipient is the receive-policy guard: from T6 the
reference's validate_inbound_or_block refuses it with AddressReserved, after
the allowance and spending-limit checks and before the balance and supply
checks, and tip20.tl did not model it.

tip20.tl at lane/tip20-3 ab97728 (reserved_recipient added): no divergence
on the 19 ops.

All 26 ops with real extern sources: ORACLE_PROGRAM=full ORACLE_SEEDS=16 ran
111,990 ops and 16,010 registry steps (30,357 ok, 81,633 reverted), and
ORACLE_SOAK=24 ran 168,206 ops (48 (seed, fork) runs, 0 failing): every op
matched on all three implementations, with no divergence of any kind. Every
new op both succeeds and reverts (distributeReward and setRewardRecipient
cannot revert from T7), and the reverts seen include PermitExpired,
InvalidSignature, RootKeyRetired (T15), LogoURITooLong, InvalidLogoURI and
InvalidQuoteToken from both quote-token ops.

# tl-ref: the reference behind a pipe

The oracle's driver, generator and comparison are moving to tempolang (tl0);
Tempo's precompile stays the only Rust. [PROTOCOL.md](PROTOCOL.md) defines
the binary wire protocol (v1) between them, implemented in
[src/proto.rs](src/proto.rs):

- [src/bin/tl-ref.rs](src/bin/tl-ref.rs) serves the reference (token, roles,
  registry, externs, cell reads) on stdin/stdout, one reply frame per request;
- `tl-oracle record <path> [T7|T15]` writes one seed (ORACLE_SEED, ORACLE_OPS
  steps) as a trace of the same frames;
- `tl-oracle replay <path>` replays a trace through tl's interpreter, the
  executable statement of the replay rules that the tl0 driver follows.

tests/shim.rs drives a live tl-ref session as a child process and replays a
freshly recorded trace (every op matches; a flipped cell is caught). Traces
of 1,000 steps on T7 and T15 (868 and 877 ops) replay with no divergence.

# tl0 replay driver

The first piece of the oracle in tempolang: [src-tl/oracle/replay.tl](../src-tl/oracle/replay.tl)
with its driver [src-tl/drivers/oracle_replay.tl](../src-tl/drivers/oracle_replay.tl), a tl0
program that replays a trace of the wire protocol ([PROTOCOL.md](PROTOCOL.md), v1)
through the tl0 parser, checker and interpreter (src-tl/parse.tl, check.tl,
interp.tl). Build and run:

    tlc build0 src-tl/{rt,u256,lex,parse,num,prover,check,interp,sys}.tl \
        src-tl/oracle/replay.tl src-tl/drivers/oracle_replay.tl -o oracle_replay
    oracle_replay examples/tip20.tl trace.trc   # replay
    oracle_replay --scan trace.trc              # framing and counts only

The genesis CELLS reply is loaded as the state; each EXTERNS reply writes the
extern cells; each OP runs the op by name and its outcome is compared with
the reply (OK, or REVERT with the same reason name); the CELLS after it are
compared cell by cell (m = 0 reuses the list). A mismatch prints
`divergence step S op NAME outcome|cell ... tl V ref W` and the reference's
values are loaded, so each divergence counts once. CELLS after ENV, REGRANT
and NEW are loaded silently. The last line is
`replay: N ops, M matched, D divergences (C cells)`; exit 1 on any
divergence, 2 on a malformed trace, a program the checker rejects or a trace
naming a state the program lacks. The trace streams through a fixed 1 MiB
buffer; the cell list holds up to 65,536 cells.

tests/selfhost_oracle.rs writes traces from tlc's Rust interpreter (genesis,
then EXTERNS, OP and CELLS per step, an ENV step every 50) and requires 0
divergences on faithful ones and exactly the two planted ones (a flipped
outcome, a changed cell) on a mutated one. The tl0 parser does not take
tip20.tl's bool, extern, bytes32, u64-key, constant and guard declarations
yet, so those tests run on the pre-extern tip20_core.tl
(src-tl/oracle/testdata/tip20_core_v0.tl); the tip20.tl and recorded-trace
tests replay once the parser does, and meanwhile check the recorded traces'
framing with --scan.
