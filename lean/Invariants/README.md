# Invariants: tempo's protocol invariants as Lean theorems

tempo checks protocol invariants at run time (crates/invariants: supply,
balances, fees, nonces, policies, accounts). Here they are theorems: the
tl-ledger specs tempolang's node is written in (examples/*.tl) get a Lean
semantics (lean/Ledger/), and the invariants are proved over it, for every op,
every argument and every state. CATALOGUE.md maps each of tempo's 47 checks
(and the nonce invariants) to the spec code it concerns, a target level and
the theorem that proves it, if any; MANIFEST.tsv binds each theorem to its
spec file and that file's sha256.

    lean/
      Ledger/Syntax.lean     tl-ledger's op language as interp.tl runs it
      Ledger/Store.lean      the state: finite maps (state, key0, key1) -> u256
      Ledger/Semantics.lean  an op as a deterministic step: ok, or revert/fault
                             with the state rolled back (interp.tl's rules)
      Ledger/Parse.lean      the parser bridge: a spec's source to its AST
      Ledger/Inv.lean        invariants as tlc run evaluates them; the digest
      Ledger/Gen.lean        random commands for the differential fuzzer
      Ledger/Frame.lean      what writes can do: frame, monotone, antitone, once
      Ledger/Conserve.lean   the verified linear-invariant checker (chk_sound)
      Ledger/LinInv.lean     invariants as linear forms (inv_kept)
      Ledger/Kept.lean       the theorems' statements (Kept, kept_*)
      Ledger/Typed.lean      KeptT: on arguments that fit their parameters' types
      Ledger/Contract.lean   per-op contracts: leading requires, keyed frames
      Ledger/Clause.lean     ensures / modifies clauses as statements; mod_step
      Ledger/Specs/*.lean    each spec's AST, generated, with its sha256
      Ledger/Clauses/*.lean  each spec's ensures and modifies clauses, generated
      Invariants/Clauses/*.lean  the clauses the tactics prove, generated
                             (SUMMARY.tsv: per op, proved and open)
      Invariants/*.lean      the theorems, per spec; Headline.lean; Controls.lean
      Invariants/Policy/Chk.lean  a checker that steps over loops and guards writes by key
      Invariants/Policy/*.lean    TIP-403 registry: ids only grow, records written once
      Invariants/Dex/*.lean       DEX: placed orders only drain, book_once, balance_down
      Invariants/Fees/*.lean      fee manager and fee AMM per token and per pool:
                                  keyed forms (KeyLin), cell bounds (Bounds),
                                  custody, reserves, LP and collected fees
      Invariants/Tip20/*.lean  TIP-20 per op: guards (Guard), role and pause
                             authorization (Authz), each op's exact step (Ops),
                             supply and allowances (Supply)
      LedgerAxioms.lean      #print axioms of every theorem
      LedgerMain.lean        ledgerlean: ast, lean, replay, gen, check

    scripts/ledger-specs.sh [--check]   regenerate (check) the spec ASTs and clauses
    scripts/ledger-clauses.sh [NAME]    regenerate the clause theorems (minutes, many cores)
    scripts/ledger-axioms.sh            axioms allowlist, no sorry, ASTs current
    scripts/ledger-diff.sh [N] [SEED]   Lean semantics vs tlc run on every spec

## The semantics

State is a finite map from cells (state variable, key 0, key 1) to u256
values, absent cells 0 (interp.tl's table). An op runs its body statement by
statement: require (a conjunction, short-circuiting; false reverts with the
require's name), let, assignment (= += -=: right side, keys, current value,
checked arithmetic, the u128 bound, then the write lands at once, so aliases
see it), if/else, for over an array argument, walk over a linked list
(2^24 links at most, then it stops, as gen0's loop does). Expressions are
checked u256: + and * fault past 2^256 - 1, - below 0, / by 0. A revert or a
fault rolls the op back. This is interp.tl's semantics, read from its source.

## Checked against tlc run

scripts/ledger-diff.sh runs each spec (all 26 under examples/) both ways:
tlc run's own generator (g SEED N) replayed by ledgerlean, and ledgerlean's
generator (writes to every state, arrays, edge amounts) run by tlc run. Every
op's outcome (ok, revert NAME, fault KIND), nonzero-cell count, state hash
and first failing invariant must agree, and the final state dump. At landing:
seed 1 x 300 ops and seeds 2-4 x 2000 ops, both generators, every spec: about
320,000 ops compared, no divergence. The parser bridge is checked by the
same runs: an op parsed differently runs differently.

## The proofs

Kept sp P (Ledger/Kept.lean) says P holds after every op of sp, on every
argument, from every state where it held; by kept_run it then holds after
any sequence of ops. The theorems rest on three proved procedures, each run
on a spec's AST by the kernel (decide +kernel), never trusted:

- the write tests (Frame.lean): every write of a state is += (its cells never
  fall), -= (never rise), absent (never change) or sets the constant k (a
  cell holding k keeps it). rel_step proves each for whole ops.
- the linear-invariant checker (Conserve.lean): symbolic execution of every
  path, with fresh symbols for cell reads (cached until their state is
  written, so a let of a cell and a later write of it agree), adding up what
  each write does to the invariant's linear form (coefficient times new
  minus old value). A path passes when the change is 0 (for ==) or the form
  after it is at most 0 (for <=), shown from the path's facts (its requires,
  the conditions of the ifs it took, the negation of a one-comparison if it
  did not take, and that every subtraction it evaluated did not underflow)
  and, for <=, the invariant before the op, combining at most two facts.
  chk_sound proves a passing op keeps the form.
- invLin / inv_kept (LinInv.lean): the spec's own declared invariant (sum(m)
  == x, or one comparison of sums, scalar cells and constants) as a form,
  exactly when tlc run's evaluation of it holds.

Controls.lean holds the mutation controls (broken specs the checks refuse)
and non-vacuity runs (states where the premises hold and the ops complete).

## The specs' own clauses

Each op's ensures and modifies clauses are Lean statements too. The parser
bridge reads them (Ledger/Clauses/NAME.lean, generated beside the AST and
bound to the same sha256; scripts/ledger-specs.sh --check), and
Ledger/Clause.lean gives them their meaning as check.tl reads them: an
ensures C when P holds on every completed run, P read before the op, C
after it and its old(..) before; a modifies list keeps every cell it does
not cover. scripts/ledger-clauses.sh states each clause as a theorem
(Invariants/Clauses/NAME/OP.lean: OP_ens_J and OP_modifies) and keeps the
ones the existing tactics prove within 60 seconds: ensures by ok_of_wp and
sym_wp over the op's body, modifies by mod_step, a decided check that every
write names a covered cell by literal keys or arguments no loop rebinds.

Of 151 ops with clauses in the 21 specs: 332 of 494 stated ensures and 139
of 146 modifies clauses are proved this way, and 111 ops have every stated
clause proved. 22 ensures are not stated (read(..) goals: read sets, not
state). Invariants/Clauses/SUMMARY.tsv lists, per op, what is proved and
what is open; the open ones are mostly ops with loops (sym_wp has no loop rule), nonlinear arithmetic
(price and share math that omega does not take) or more paths than 60
seconds of sym_wp allow, and they stay hand-written contracts (Contract.lean,
the Keychain and Nonce files) or check.tl's. Clause arithmetic is over the
naturals (- truncates), so a clause whose u256 arithmetic check.tl would
treat differently is stated in that weaker or stronger form.

## From these theorems to the node

The theorems are about each spec's ops under the Lean semantics. The node
does not run that semantics; what links them, and what is missing:

    examples/X.tl --(1)--> Ledger.Specs.X --(2)--> Lean theorems
         |                                                  
         | gen0 --(3)--> src-tl/node/pc_lg_X.tl (tl0) --(4)--> x86-64 (tl0c)
         |
         +-- hand-written tl0 node code (pc_tip20.tl, pc_fee.tl, pc_dex.tl, pc_ca.tl) --(5)

1. Source to AST: the parser bridge, a Lean reimplementation of parse.tl's
   grammar for op bodies. Not proved equal to parse.tl; checked by the
   differential fuzzer above (with interp.tl, which runs parse.tl's AST) and
   bound by sha256 (ledger-specs.sh --check). Specs in the Rust-style sugar
   (tip20_node, validator_config, validator_config_v2_node) are read through
   tlc desugar, which is trusted here.
2. Proved: over the Lean semantics, axioms propext, Quot.sound,
   Classical.choice. The Lean semantics is not proved equal to interp.tl;
   the fuzzer is the evidence that it is.
3. Spec to tl0: gen0 translates a spec to the tl0 module the node links.
   tv0 (scripts/tv0.sh) validates each linked module op by op against the
   spec, outside Lean; a theorem here reaches pc_lg_X.tl only through tv0's
   verdict on X. The specs with linked modules whose theorems this covers:
   tip20_core, tip20_node, fee_manager_node, nonce, receive_policy_guard,
   stablecoin_dex_node, storage_credits, tip20_channel_reserve_node,
   account_keychain, tip403_registry, validator_config,
   validator_config_v2_node. Closing it in Lean needs tv0's obligations (or
   gen0's rules) stated over this semantics and lean/Tl0's.
4. tl0 to x86-64: tl0c compiles the module. tl0tv validates tl0c's machine
   code against tl0's semantics function by function (exec/word.tl and std/
   today, not the pc_lg modules), and lean/Tl0 is tl0's semantics in Lean,
   fuzzed against tl0c's output. The pc_lg modules need tl0tv runs (and the
   refinement layer, lean/Tl0 WP, to state what they establish).
5. Reference-only specs: tip20.tl, fees.tl, stablecoin_dex.tl,
   tip20_channel_reserve.tl, tip20_factory.tl, configurable_account.tl and
   validator_config_v2.tl have no gen0 module; the node's code for them is
   hand-written tl0. Their theorems say the reference model keeps the
   invariant; for the node, a refinement proof between that tl0 and the spec
   op is needed (the WP layer's job), or a gen0 module.

TIP-20's value-moving ops reach gen0's tl0 in Lean, past (3): every
ensures and modifies clause of tip20_core's transfer, transfer_from and
approve and of tip20_node's approve holds of the functions the node links
(Gen0/Spec.lean: transfer_spec, transfer_from_spec, approve_spec,
node_approve_spec), composing gen0's refinement proofs (lean/README.md,
"gen0's output refines the ops") with the clause proofs
(Invariants/Tip20/Clauses.lean, which also proves every clause of
tip20.tl's transfer, transfer_with_memo, transfer_from,
transfer_from_with_memo and approve at the spec level). The call returns
0 exactly when the op's requires hold and its arithmetic fits u256, and
then the store its memory represents meets every clause; otherwise it
returns the revert's error number with the store unchanged, or LR_FAULT.
Assumed: the refines theorems' hypotheses (the extract is gen0's output,
checked at build time; the storage hosts meet their get/put contracts;
the arguments lie in the data segment apart from the workspace; a depth
bound) and tl0's Lean semantics, (4) as above. Not covered: the node's
hand-written glue around the calls in full (pc_tip20.tl np_t20_xfer_em
and np_t20_transfer as compositions; np_t20_move and
gen0's wrapper tlg_tip20_core_do_transfer, which decodes the 20/20/32-byte
big-endian inputs and encodes the revert), the keychain hooks, the
Transfer and Approval events, and tl0c's x86-64 for these functions.
CATALOGUE.md lists each clause with its two theorems.

validate_transfer's checks, which is where the node enforces tip20.tl's
paused, invalid_recipient, may_send, may_receive and reserved_recipient
clauses, are proved from their source in Glue/ (extracts bound verbatim to
pc_tip20.tl, pc.tl, pc_guard.tl and pc_lg_tip403_registry.tl by #guard and
by scripts/ledger-axioms.sh): Glue.V.vpol_spec (np_t20_vpol returns Ok
exactly when the token is not paused, the recipient is valid and both
policy checks pass, else the spec's revert of the first failing check, in
the spec's order; at every fork), Glue.V.valid_to_spec and
Glue.V.inbound_spec (the reserved-recipient revert; from T6). Assumed, as
host contracts (Glue.V.Hosts, PolHosts): the paused word, the TIP-403
policy id and is_authorized_as reads related to the store's cells, the
byte tests, no virtual recipient (np_rv = 0), and that the receive-policy
host sets the escrow flag. Differences from tip20.tl the proofs make
explicit: before T6 the node makes no reserved-recipient check (tip20.tl
models T12+); a T3+ virtual recipient is resolved before the paused check;
a TIP-1028 receive-policy block escrows the transfer (Ok, gd_pend = 1)
instead of reverting.

np_t20_consume, transferFrom's allowance spend, is proved from its source
with every word helper it runs executed (w_from_be's 32-byte path, w_gt
and w_lt as the 256-bit comparison, w_sub as the difference mod 2^256,
w_to_be, hd_is_max32): Glue.consume_spec (Ok only when amount <= the
allowance, and the slot then holds allowance - amount, or is unchanged at
2^256 - 1; amount above the allowance is never Ok) and Glue.consume_ens
(tip20.tl transfer_from's allowance clauses ens 0 and 1 hold for the
node's code). Assumed, as host contracts (Glue.Hosts): np_allow_slot,
np_sload and np_sstore relate the slot to the store's allowance cell, and
np_rev returns a non-Ok status. Composing validate_transfer, the spend and
np_t20_move into one theorem about np_t20_transfer is open.

Level (c) invariants (CATALOGUE.md: events, signatures, receipts, markers,
cross-transaction authority, block gas) are about node behaviour across
transactions and blocks; no single-op ledger semantics states them.

## What remains

- Per-key forms: TEMPO-FEE5 per token, TEMPO-AMM14/AMM30 per pool, the keyed
  u128/u64 bounds: the checker's linear forms are sums over whole maps and
  scalar cells; a form keyed by a universally quantified key is next.
- Loops in the linear checker (it fails an op with a for or walk that writes
  the form's states; such ops are proved only when they leave the form alone).
- Declared invariants the checker does not prove (CATALOGUE.md lists
  them): every keyed bound and the step invariants whose writes are
  not all += / -= / a constant. check.tl proves them. (Bounds that follow from a
  parameter's type are proved in Invariants/Typed.lean, on arguments that
  fit their types; every other theorem assumes nothing about arguments.)
- Steps 1, 3, 4 above in Lean; the open ensures clauses (Clauses/SUMMARY.tsv).
