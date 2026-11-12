# tl-ref wire protocol (v1)

The reference (Tempo's TIP-20 precompile and TIP-403 registry, Rust) is the
only non-tempolang code of the oracle. A driver written in tempolang (tl0)
reaches it two ways, over the same binary frames:

- live: spawn `tl-ref` (oracle/src/bin/tl-ref.rs), write request frames to
  its stdin, read one reply frame per request from its stdout;
- replay: read a recorded trace (`tl-oracle record`), which is the same frames
  written to a file.

## Frames

All integers little-endian.

    frame := u32 tag | u32 n | n x word
    word  := 32 bytes: a u256 as four u64 limbs, least significant first
             (the in-memory layout of tl's U256 and of tl0's u256)

A **name** (op, state, extern, revert reason, env kind) is ASCII packed into
one word: byte i of the name is byte i of the word, zero padded, at most 32
bytes. So "mint" is the word whose lowest limb is 0x746e696d.

A request's tag says what it is; a reply's tag is its status: 0 OK, 1
REVERT, 2 ERROR (words: the message, packed 32 bytes per word).

## Requests

| tag | request | words | OK reply words |
|---|---|---|---|
| 1 | NEW | fork (7 or 15), actors | token, then every address of the universe: actors, probes, token |
| 2 | OP | op name, then its arguments in tip20.tl's parameter order | none; REVERT: reason name |
| 3 | CELLS | (state name, k0, k1) x m; m = 0 repeats the previous list | value x m |
| 4 | EXTERNS | none | (extern name, key, value) x m: every extern cell the shim sources, over the universe; scalars use key 0 |
| 5 | ENV | kind name, a, b, c | none; REVERT: reason name |
| 6 | REGRANT | none | none |
| 7 | COUNTER | none | the TIP-403 policy id counter |

ENV kinds, all as the policy admin: `create` (a = 1 whitelist, 0 blacklist),
`compound` (a, b, c = sender, recipient and mint-recipient policy ids),
`modify` (a = policy id, b = account address, c = 1 add or restrict, 0 remove).
REGRANT gives DEFAULT_ADMIN_ROLE back to actor 0.

Revert reasons are the reference's variant names (TIP20Error,
RolesAuthError, the inner variant of other precompiles' errors);
Panic(0x11) is UnderOverflow, tl's name for it. A tl error name equals the
reference's when the two implementations agree.

Cell values: balances and amounts as u256; bools 0 or 1; addresses and
bytes32 as their u256; logo_uri as keccak256 of the URI (0 when empty).

## Traces

    trace := "TLORTRC1" | (request frame | reply frame)*

A recorded run is NEW, then CELLS of every cell of tip20.tl's own state over
the universe (the genesis state), then per step either

- ENV, CELLS (m = 0), or
- EXTERNS, OP, CELLS (m = 0),

and every 512 steps REGRANT, CELLS (m = 0).

Replaying: CELLS after OP are compared with the driver's state after
running that op with the preceding EXTERNS loaded (outcome against OP's
reply, then every cell); CELLS after anything else are loaded as the new
state.

