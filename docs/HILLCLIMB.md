# Hillclimb: types that make fast code the compiler's job

tempolang already shows that Tempo's invariants can be compiler checks. This
document argues for the next step: put into the type system the facts the
node's *fast* code relies on, so the compiler derives that code from the
high-level spec instead of people writing it by hand and defending it in
comments. The analogy is Rust's lifetimes. A borrow is checked inside one
function against signatures, and every caller relies on it without looking
inside. Here a footprint, a commutativity class, a resource bound, a binding
time or a cache generation is checked locally, then relied on globally by
admission, the scheduler, the committer and the code generator.

Once those facts are types, the remaining choice (how many lanes, which
batch width, which keys go to which worker, what to specialise) is a
*schedule*. A wrong schedule is a type error, not a consensus bug, so an
agent can hill-climb over schedules against the bench box, and anything it
finds is correct by construction. Nobody has to solve generalisation: the
spec stays general, and the agent searches for the fastest schedule the
types allow.

Status: design, on branch hillclimb/vision. The only code is
[hillclimb/derive.py](../hillclimb/derive.py), a prototype that reads the
existing tl-ledger specs and prints what the compiler could already derive
from them ([hillclimb/facts.md](../hillclimb/facts.md)). The
[hillclimb/examples/](../hillclimb/examples) files use proposed syntax and
do not compile.

## 1. Where the speed comes from today

ENGINE.md's budget is 80 µs of CPU and 10 µs of serial work per
transaction at 100k tx/s. The ledger operation of a TIP-20 transfer takes
3.1-4.9 ns. The transaction around it (decode, nonce, fee, gas, receipts,
overlay) took 18.2 µs in memory before the W5 fast lanes, which cut it to
5.44 µs (ENGINE.md section 4). So more than 99.9% of the cost is the
*envelope*, and every recent win came from a mechanism that specialises the
envelope to what the spec already implies. Each one is hand-written, and
its soundness is argued in prose:

| mechanism | where | what the prose argues | the type that would own it |
|---|---|---|---|
| Fast lanes for the 0x76 TIP-20 transfer | node/handler_ft.tl | same reads, writes, warm marks, gas and logs as hd_aa for one tx shape | binding-time specialisation of hd_aa (section 3.4) |
| The lanes' entry cache | handler_ft.tl HD_FTC_* | a three-point argument that within one sx_gen, hd_ent(a, k) returns the same entry, so the index can be kept across transactions | a generation type: Entry@Sx, valid until sx_reset (section 3.5) |
| Delta windows | exec/tempo.tl px_pval, px_ucheck | a credit commutes with other credits; a debit commutes while the balance covers "the smallest balance the transaction needed" | cell algebra: delta and window classes (section 3.2) |
| Packed and capped deltas | the fee AMM pool, total_supply under supply_cap | which checks pass the same way for every value in the window | window refinements derived from the op's requires (section 3.2) |
| TL_PX_SCHED predicted keys | node/import.tl phase 1 | which keys a transaction will touch, exact or additive, guessed before it runs | footprint types (section 3.1) |
| Admission prefetch | ENGINE.md item 2 | "admission knows every key a tip20 transfer will touch" | footprint types, depth 0 (section 3.1) |
| Expiring-nonce ring pointer guessed per worker | #546 | one pointer serialises every 0x76 transaction | the analysis flags it as an order point (section 2) |
| One producer for r3 | store/r3.tl R3Prod, MADV_WIPEONFORK | a forked child of the producer must never publish | a linear producer capability (section 3.7) |
| Batched keccak and sender recovery | keccak_jit.tl, 8-lane IFMA | items are independent; order is restored after | a pure-batch effect with an ordered collect (section 3.6) |

Every row is correct today because someone was careful, and every row is a
place a refactor can silently break correctness or quietly lose the
speedup. The bug table agrees: 15 bugs were out-of-order state, 5 were
stale reads of a cached value (the entry cache's class), 8 were capacity
and 6 unbounded cost (docs/BUGS.md).

## 2. What the specs already say

The tl-ledger programs (examples/tip20*.tl, fees.tl, precompiles/*.tl:
26 programs, 243 ops) already contain everything needed to derive the
footprint and algebra of each op. hillclimb/derive.py scans them:

    programs 26, ops 243
    ops whose whole footprint is a function of calldata: 203 (84%)
    (op, state) pairs read : 341 (42%)
    (op, state) pairs delta: 87 (11%)
    (op, state) pairs order: 27 (3%)
    (op, state) pairs exact: 364 (44%)

What that means:

- **84% of ops have a footprint that is a function of calldata alone.**
  For those, admission can compute every storage key before execution,
  with no access list from the user and no guessing: prefetch, conflict
  groups and the scheduler's placement become exact. TIP-20's whole
  balance-moving surface is in that set (transfer, transfer_from, mint,
  burn and the memo forms).
- **The rest need one or two state reads first.** grant_role touches
  roles[sender][role_admins[role]]: depth 1. collect_fee_post_tx goes
  through hop[fee_token]: depth 1. The DEX's place_* key their orders by
  order_seq. A footprint *depth* (how many dependent reads before the set
  is known) is itself a derivable type, and it tells admission how many
  prefetch rounds it needs.
- **Delta cells fall out of the syntax.** TIP-20 balances in transfer and
  burn, fee-manager balances, DEX internal balances on withdraw and cancel:
  written only by += and -=, read only in a guard amount <= cell. These are
  exactly the cells TL_PARX turned into delta windows by hand.
- **Order points are named.** expiring_nonce_ring_ptr (the 0x76
  serialiser that #546 works around), order_seq and book_keys_len in the
  DEX, permit_nonces, the nonce manager's nonces. A compiler that prints
  "this op is serialised by expiring_nonce_ring_ptr" is a design review for
  free. hankie's fees-and-nonces.md replaces the ring with a time-bounded
  cache keyed by keccak(sender || signing hash), which turns that cell's
  key into a function of calldata and removes the order point. The
  analysis says why it parallelises.
- **Bounded loops already exist.** tip403's create_policy_with_accounts
  (for a in accounts), migrate_transfer_policy_ids (for token in tokens)
  and the DEX's tick walk (walk v from lv_first next lv_next). These are
  where a resource bound stops being a constant and becomes a function of
  input size (section 3.3).

The scanner is conservative (mint's total_supply reads as exact because
its require is written max_u256 - total_supply, which the hand-written
capped window covers). A checker built into check.tl would use its alias
cases and path facts and be both exact and sound.

## 3. Seven facts to put in types

Each subsection gives the fact, its local check, what it guarantees
globally and the code it lets the compiler generate.

### 3.1 Footprints

The set of cells an op may touch, as symbolic keys over its inputs.
Move has the coarse version (acquires lists resource *types*); Solana's
Sealevel makes users declare accounts; Block-STM discovers them at run
time. Here the compiler derives them from the spec, and they are exact.

    Γ ⊢ e : τ ! F,d

F is a set of key terms (balance[from], roles[sender][role_admins[role]])
and d is the footprint depth. A read whose key is a function of the
parameters adds that key at depth 0; a read whose key uses a cell read at
depth k adds it at depth k+1. Sequencing takes the union and the maximum
depth. The local check: every access in the body is covered by F, which
modifies already half does for writes (PROPERTIES.md).

What it buys:

- **Admission prefetch** for depth 0, and d rounds for depth d, batched
  through io_uring before selection (ENGINE.md item 2). A miss at
  execution time becomes impossible for spec-defined ops, not a counted
  event.
- **Conflict groups at admission.** TL_PX_SCHED's phase 1 (predicted keys
  in a side table, union-find per slice) becomes a function the compiler
  emits per op: footprint(calldata) -> keys, with each key tagged by its
  algebra (3.2).
- **Generated access lists.** hankie's 0x76 footprints need "an RPC that
  returns a transaction's footprint early, or nobody can build
  transactions" (docs/execution.md). For spec-defined ops the compiler
  emits that function, so eth_footprint is generated, not maintained.
  Mitten measured 5% undeclared accesses costing 30% of throughput and
  25% costing 60%; derived footprints make that rate zero for every
  precompile call.
- **Write protection outside the footprint.** Firedancer flips an x86
  protection key (wrpkru, no syscall) so untrusted execution cannot write
  the accounts DB. With a static footprint the executor can map
  everything else read-only during the op. A security property for free,
  checked by hardware.

### 3.2 Cell algebra: commutativity as a type

Each (op, cell) pair gets a class:

| class | written by | read by | commutes with | example |
|---|---|---|---|---|
| read | nothing | anything | everything | paused, invalid_recipient |
| delta | += and -= only | monotone guards (amount <= cell) | other deltas, under a window | balance in transfer |
| order | a literal bump (+= 1) | as a key or exact compare | nothing: a serialisation point | expiring_nonce_ring_ptr, order_seq |
| exact | = or value reads | anything | nothing on the same key | allowance in transfer_from |

The window is the key idea, and it is AARA's idea. A delta cell carries
*potential*: its value is credit that guarded debits spend. transfer's
require amount <= balance[from] is a potential check, and the delta window
TL_PARX records ("the smallest balance the transaction needed") is that
potential, written down. So the committer's acceptance test ("the current
balance covers the need") is the potential check of section 3.3 evaluated
against the committed state instead of the speculative one. The typing
rule:

    Γ ⊢ require a <= c[k] ; c[k] -= a ; c[j] += a   :   c ↦ delta, window(c[k]) >= a

Two ops whose classes on a shared key are both delta commute when their
windows are satisfied in either order, which the committer checks with one
comparison per key. Conservation (sum(balance) == total_supply) is what
makes the reordering safe, and check.tl already proves it.

What it buys: TL_PARX's record kinds (exact read, delta, packed delta,
capped delta) are generated per op from the classes, the committer's check
is generated from the windows, and sharding the committer by key prefix
(PERF.md backlog #6) is legal exactly where no order or exact class
crosses the shard. A new precompile gets parallel execution without
anyone writing a window.

### 3.3 Resource types (AARA)

Automatic Amortized Resource Analysis (Hofmann and Jost, POPL 2003;
multivariate, Hoffmann, Aehlig and Hofmann, TOPLAS 2012; Resource Aware
ML, Hoffmann, Das and Weng, POPL 2017) types a program with potential
annotations and infers bounds by linear programming: every typing rule
emits linear constraints, an LP solver minimises the initial potential,
and a well-typed program started with its bound never runs out. Bounds
are polynomials in input sizes (binomial basis, so the shift at a pattern
match stays linear). Nomos (Das, Balzer, Hoffmann, Pfenning, Santurkar,
CSF 2021) puts AARA potential on session types for digital contracts:
each protocol step states the gas it needs.

tempolang already has the degenerate case: cost N bounds an op's storage
accesses, tlc cost prints them, and tl0's @bound(N) bounds a root's cost.
The proposal makes the bound a vector over named resources and lets it
depend on declared sizes:

    Σ; Γ ⊢ e : τ | q⃗ → q⃗'        q⃗ ∈ (sload, sstore, keccak, ecrecover, log_bytes, mem, µs)
    Σ; Γ ⊢ tick(c⃗) : unit | q⃗ + c⃗ → q⃗
    for x in xs : list[T; <= N] { e }   with e : | p⃗ → p⃗   gives   | q⃗ + |xs|·p⃗ → q⃗

Sizes come from types: list[address; <= 256] is the bound commonware's
codec takes as a RangeCfg at decode time, lifted into the type, so decode
rejects an oversized input before allocating and the bound becomes the
size variable of the LP. Pattern matching on sized data uses the
multivariate shift; degree 2 covers everything in the specs today.

What it buys:

- **One check at entry, no metering inside.** An op's bound B(sizes) is
  evaluated once against the gas limit at admission; the body then runs
  without per-access gas checks. Gas stays what the reference charges (the
  spec's ensures read(...) rules already pin which reads are charged);
  the bound proves the charge cannot exceed the limit mid-op, so the
  generated body has no out-of-gas path.
- **Arenas sized at compile time.** The mem component gives a scratch
  size per op; the executor gets one bump region, no growth path, and
  tl0's rule that a @run path may not reach mmap becomes a consequence.
- **Pricing and packing.** Admission evaluates the vector before
  execution, so a builder fills a block as a knapsack over the vector
  rather than discovering cost by running transactions.
- **A per-stage time budget as a type.** The µs component is calibrated
  (Hybrid AARA, Pham, Saad and Hoffmann, PLDI 2024, fits coefficients from measurements; it
  is for tuning, never for enforcement). ENGINE.md's 10 µs serial budget
  becomes a bound on the executor's entry point that the build reports
  per op.

Trust: the LP solver is untrusted. It returns the dual certificate, and
the checker verifies it with the Fourier-Motzkin prover tempolang already
has, so only a linear-arithmetic check is in the trusted base.

### 3.4 Binding times: specialisation by type

A lattice of stages, checked like OxCaml's modes (lattice subsumption,
inferred inside bodies, annotated at interfaces):

    const ⊑ fork ⊑ chain ⊑ block ⊑ tx ⊑ dynamic

A value at stage s may depend only on values at stages ⊑ s. Fork,
chain id, the fee manager's address and the TIP-20 slot numbers are fork
or chain stage; coinbase, base fee and the validator's token are block
stage; the token, sender and amount are tx stage.

What it buys: the compiler specialises hd_aa on its fork- and block-stage
inputs and on the transaction's shape (a 0x76 transfer of a TIP-20 token
on an expiring nonce, fee in the validator's token) and guards the
specialised copy with one test of those inputs. That is handler_ft.tl,
generated. The lanes' contract ("the same reads, writes, warm marks, gas
and logs as the generic code") is then true by construction, because the
lane is the generic code partially evaluated, and translation validation
against the interpreter (principle 4) still checks it. ENGINE.md item 4's
"consts folded, gen0-generated precompile code, fixed slot-key
derivations" is this, in general: a slot key keccak(pad(fee_manager) . 9)
is fork-stage, so it is computed once.

### 3.5 Generations: lifetimes for caches

handler_ft.tl keeps state.tl entry indexes across transactions and spends
50 lines of comments proving it safe: within one sx_gen, hd_ent(a, k)
returns the same entry, because entries are only added, never moved, and
only sx_reset (which bumps sx_gen) removes them. That is a lifetime.

    gen Sx ends by sx_reset;
    @pure_in(Sx) fn hd_ent(a: Addr, k: Key) -> Entry@Sx;

An Entry@Sx is valid until the generation ends. The local check is the
one the comment does by hand: no function but sx_reset removes or moves
entries (the table is priv to state.tl, which units and effects can
already state), and @pure_in(Sx) functions read only Sx-stable data. The
global use: any call of a @pure_in(Sx) function whose arguments are
block-stage (3.4) is memoised across transactions automatically, and an
Entry@Sx used after a possible sx_reset is a compile error. That removes
the hand-written entry cache and the stale-read class (5 bugs, #677) in
the same rule. The three exceptions the comment lists (soft-load retries,
px_touch marks) become effects the purity check rejects, so the memo is
used exactly where it is valid.

### 3.6 Representation kinds

Facts about representation that let the backend pick narrower, wider or
vector code:

- **Widths from invariants.** tip20.tl proves supply_cap <= max_u128,
  total_supply <= supply_cap and sum(balance) == total_supply. So every
  balance fits in 128 bits, and the node's 4-limb u256 arithmetic on
  balances can be 2-limb arithmetic with no overflow branch. The compiler
  derives width(balance) = u128 from the invariants it already proves.
- **Pod layouts for shared memory.** Flux's ByteStable and Firedancer's
  fd_frag_meta_t rely on "no padding, every bit pattern valid or
  validated, fixed size" by convention, with a layout hash pinned in
  source (flux's type_hash_lock). A Pod kind checked by the compiler,
  with the layout hash in the type, makes a torn seqlock read harmless and
  lets a ring entry be one aligned 16 or 32-byte store.
- **Lane ranges for crypto.** Firedancer's AVX-512 ed25519 keeps field
  elements as six radix-2^43 limbs and delays reduction based on a limb
  bound analysis written in comments (fd_r43x6.h). tl0's @range extended
  to vector lanes lets the compiler place reductions itself, which the
  IFMA secp256k1 and BLS code would use.
- **Constant time as a mode.** flow.tl has secret(Z); ctlint and ctx86
  check source and machine code after the fact. A secret mode on values
  (OxCaml-style: secret values may not reach a branch condition, an
  address or a variable-time instruction) makes the backend choose cmov
  and masked loads by construction, and ctx86 becomes a check of the
  backend rather than of each program.
- **Zero-size evidence.** Session tokens and sealed values are already
  zero-cost (the ELF is unchanged). Vox's ghost mode (a void layout, no
  register, no slot) is the same idea, and footprint and window evidence
  should erase the same way.

### 3.7 Places and channels

tl0 has no threads: stages are processes with shared mappings, and every
hand-off is a cross-process cache-line transfer (ENGINE.md risk 3). The
types for that:

- **A linear producer.** Producer<Q> is a unique capability. Flux and
  Firedancer publish with a plain store because there is one writer, kept
  by topology wiring and review; with a linear producer the plain-store
  publish is what the compiler emits, and a shared producer gets the
  atomic form only when it asks. R3Prod is this already, for one ring.
- **Seqlock typestate.** A consumer cursor is Empty, then Reading(v),
  then Validated or SpedPast; using the bytes before Validated is a
  compile error. tempolang's session types express it today.
- **Credits.** Firedancer's STEM_BURST promise (a callback publishes at
  most N fragments, so the hot loop has no credit test) becomes a linear
  Credits<N> in the callback's type.
- **Placement.** Pinned<core> on a process and its regions, checking that
  no two processes share a mutable cache line and generating 128-byte
  padding (the adjacent-line prefetcher pair Firedancer pads for).
- **Generated sandboxes.** tempolang's typed syscalls already know every
  syscall each function can make. The compiler can emit each process's
  seccomp allowlist from the call graph, as Firedancer writes its
  .seccomppolicy files by hand.

## 4. Spec and schedule

Halide separates the algorithm (what) from the schedule (how), and Exo
lets users rewrite the schedule with checked transformations. The
proposal for tempolang:

- **The spec** is tl-ledger plus tl0, as today: the ops, invariants,
  ensures, sessions. It is the interpreter, the oracle and the proof
  target.
- **The facts** of section 3 are derived from the spec and checked. They
  are printed by tlc facts and can be stated in source, where a stated
  fact that the spec does not satisfy is a compile error (a regression
  test for performance assumptions).
- **The schedule** (hillclimb/examples/validator.sched) says how the node
  runs the spec: which ops get specialised lanes, prefetch depth and batch,
  how many workers, how conflict groups are placed, lane widths for
  keccak and recovery, which cells use windows, process placement. Every
  directive is checked against the facts. Grouping by footprint is legal
  only where the footprint is calldata-determined; a window only on a
  delta cell; a memo only on a @pure_in function with block-stage
  arguments.

The hill-climb loop then needs no human judgement on correctness:

    loop:
      the agent proposes a schedule change
      tlc checks it against the facts           (illegal: rejected, nothing runs)
      build; DST interpreter vs native; oracle  (as today)
      scripts/bench-box/ab.sh, N >= 3           (the fitness: 95% interval above zero)
      keep or revert

Today a TL_PARX or fast-lane change needs a person to argue its
soundness, so each experiment is expensive and the search is narrow. With
the facts in types, an experiment is a schedule edit, and the search can
be wide. This is the point of the whole proposal: correctness moves into
the types, so speed becomes a search problem.

## 5. One transfer, end to end

    ┌ spec ─────────────────────────────┐   ┌ derived facts (tlc facts) ───────────────┐
    │ op transfer(from, to, amount)     │   │ footprint depth 0:                        │
    │   require !invalid_recipient[to]  │──▶│   balance[from] delta  window >= amount   │
    │   require amount <= balance[from] │   │   balance[to]   delta                     │
    │   balance[from] -= amount         │   │   paused read                             │
    │   balance[to]   += amount         │   │ cost (sload 3, sstore 2, keccak 2, log 1)  │
    │ invariant cap_bound, conserve ... │   │ width(balance) = u128                     │
    └───────────────────────────────────┘   └───────────────────────────────────────────┘
                                                          │ checked against
                                                          ▼
    ┌ schedule ───────────────────────────────────────────────────────────────────────┐
    │ lane tip20.transfer for tx shape 0x76/expiring/fee-in-validator-token           │
    │ admit: footprint prefetch, io_uring batch 64; recover: secp256k1 8 lanes (IFMA) │
    │ exec: group by exact keys, windows on delta keys, 13 workers                     │
    │ roots: keccak 8 lanes, 3 processes pinned 16-23                                  │
    └─────────────────────────────────────────────────────────────────────────────────┘
                                                          │ generates
                                                          ▼
    admission: keys = (keccak(pad(from).9), keccak(pad(to).9)) at token; prefetch both; price by cost
    worker:    2-limb balance math; records two deltas and one window; no gas checks inside
    committer: accept iff balance[from] >= window; add deltas; else re-run
    eth_footprint(tx) and the access list for hankie's 0x76: the same key function

Everything below the schedule box is generated, and translation
validation plus the oracle still check it against the spec. Today the
same pipeline exists, written by hand across handler_ft.tl, tempo.tl's px_*
records, import.tl's phase 1 and the committer.

## 6. How it fits hankie, mitten and commonware

- **hankie** defers execution behind Multimmit's N producer chains, and a
  producer "reads no state but its own chain's tanks". Footprints and
  windows are what a stateless producer can check: whether a
  transaction's footprint is calldata-determined (so it can be scheduled
  before execution) and whether a tank covers the pending fees, which is
  a potential check over a linear resource (the tank), with the pending
  max_inclusion_fee as the window. The tank rules in fees-and-nonces.md
  (only inclusion fees spend it, renew and reclaim) are a session type
  with a linear balance, which tl0 can state today.
- **mitten** measured the cost of undeclared accesses (5% -> -30%
  throughput). Derived footprints remove them for spec-defined ops, and
  the remaining EVM-contract traffic keeps hankie's priced fallback.
- **commonware** is bounded everywhere: codec RangeCfg on every
  variable-size decode, bounded mailboxes, a deterministic runtime. Those
  are runtime parameters today. As types they are the sizes AARA needs
  (3.3), the capacities @capacity checks, and tempolang's principle 3.
  Marshal's ready prefix and checkpoint order (a checkpoint is synced only
  after its batch's index and history) is a session with an ordering rule,
  the same shape as TxJournal or Build.

## 7. Soundness and what stays trusted

- Footprints, algebra, binding times and generations are syntactic
  analyses over checked code, decidable, and their rules fit check.tl's
  per-path symbolic execution and tl0c's existing passes (session.tl,
  effects.tl, region.tl).
- Resource bounds come from an untrusted LP solver whose certificate the
  existing Fourier-Motzkin prover checks.
- Vox (julesjacobs/oxcaml, branch vox) shows the cost of the other road:
  refinement types discharged by Z3 or a 5,800-line in-tree SMT engine,
  and checks that still run at run time because nothing consumes the
  proofs. tempolang should keep its facts in decidable fragments and make
  the code generator consume them.
- Generated code is still checked the way it is today: translation
  validation against the interpreter, DST, the oracle against Tempo's Rust
  precompiles, and mixnet runs against tempo. The types remove the
  hand-written fast paths, not the checks.

## 8. First three moves

Each lands with a bugrev case or a box A/B, as the repository's rules ask.

1. **tlc facts.** Footprint, depth and algebra per op from check.tl, with
   facts.md's table as its golden output. Then a stated footprint or
   class that the spec breaks is an error. The acceptance test: putting
   #546's ring pointer into a new op prints it as an order point.
2. **Generated phase 1.** Emit footprint(calldata) per op from gen0 and
   replace TL_PX_SCHED's hand-written key prediction for spec-defined
   ops. Box A/B on the synth replay; refused records must not rise.
3. **Generations.** gen ... ends by ... and @pure_in in tl0c, applied to
   state.tl's entries; delete handler_ft.tl's entry cache in favour of
   compiler memoisation. bugrev/stale_read_677 must fail to compile, and
   the replay must not slow down.

## Sources

- tempolang: docs/ENGINE.md (budget, cost model), PERF.md (backlog,
  borrowed ideas), ARCHITECTURE.md ("In-block parallel execution", delta
  windows, TL_PX_SCHED), PROPERTIES.md, TYPESTATE.md, BUGS.md,
  src-tl/node/handler_ft.tl.
- hankie: docs/architecture.md, execution.md (access lists),
  fees-and-nonces.md (tanks, expiring nonces). mitten: README, the
  vendored commonware snapshot (docs/blogs/so-you-wanna-go-fast.md,
  multimmit.md, clearing.md).
- gattaca-com/flux (seqlock queue, dcache, ByteStable, type_hash_lock),
  gattaca-com/helix; firedancer-io/firedancer (tango mcache/fseq, stem,
  wksp, sandbox and pkeys, ballet ed25519 AVX-512 fd_r43x6.h, accdb,
  fd_pack).
- OxCaml (modes, kinds and layouts, zero_alloc, flambda2) and
  julesjacobs/oxcaml branch vox (refinements, ghost erasure, borrows and
  slices).
- Hofmann and Jost, POPL 2003; Hoffmann, Aehlig and Hofmann, TOPLAS 2012;
  Hoffmann, Das and Weng, POPL 2017 (RaML); Hoffmann and Jost, MSCS 2022
  (survey); Das, Balzer, Hoffmann, Pfenning and Santurkar, CSF 2021
  (Nomos); Pham, Saad and Hoffmann, PLDI 2024 (Hybrid AARA); Carbonneaux, Hoffmann and
  Shao, PLDI 2015; Knoth et al., PLDI 2019 (ReSyn); Albert et al.,
  TACAS 2020 (GASOL); Gelashvili et al., PPoPP 2023 (Block-STM);
  Blackshear et al. 2019 (Move); Ragan-Kelley et al., PLDI 2013 (Halide);
  Ikarashi et al., PLDI 2022 (Exo); Henriksen et al., PLDI 2017 (Futhark);
  Protzenko et al., ICFP 2017 (Low*).

## Implemented: footprint

Status: section 3.1, first move 2, on branch hillclimb/footprint. gen0
emits every node-bound op's depth-0 footprint with its algebra, the
TL_PARX scheduler's phase 1 takes its keys from it for the TIP-20 calls
that run spec-defined ops, and admission can ask for the exact slots. No
new syntax and no new checker or tl0c diagnostic: the footprint is derived
from the checked program, not stated, so a stated footprint the spec breaks
(the error the design names) is the facts piece's.

### What gen0 emits

For every op of a program with node bindings (17 of the 18 generated
modules; dex_price_kernel has none), inside the node bindings after
P_slot (so the oracle's native side, which drops the bindings, is
unchanged):

    const P_FPD_OP = d;
    fn P_fp_OP(c20, a, out, sl) -> n      // op OP's entries at out
    fn P_fp(op, c20, a, out, sl) -> n     // the dispatcher, every op
    fn P_fpd(op) -> d
    const P_FP_MAX = m;                   // out holds 128 * m bytes

Ops with the same entries share the first one's P_fp_OP (so the
scorecard's duplicate bodies do not grow), and an op with no entries has
no function (P_fp answers 0). a is the op's arguments as P_call takes them, c20 the account the program
runs at (a parameter rather than P_acct(), so admission can ask about any
token). An entry is 128 bytes: the 32-byte slot (P_slot's, the node's
exact key, when sl != 0; phase 1 passes 0 and pays no keccak), the 20-byte
account (an account cell's is its key's), a flags word at 56, and the two
key words, big-endian, at 64 and 96. Flags:

| bits | meaning |
|---|---|
| 0..1 | class of the (op, cell) pair: 1 read (the op writes the cell nowhere), 2 additive, 3 exact |
| 2 / 5 (4 / 32) | a require reads it monotonically: needs it at least (lower window) / at most (upper window) something |
| 3 (8) | written |
| 4 (16) | the binding goes through the node's host (node slot C = N host LD ST), where the node keeps delta windows |
| 6 / 7 (64 / 128) | the first / second key is an address |
| 8..15, 16..23 | each key's parameter + 1 (0: a constant or none) |
| 32..63 | the binding's word id (one per storage word; packed cells share it) |

Additive means written only by += and -= and read only by monotone
requires: lhs <= rhs, <, >= or > whose sides are sums, differences,
products and quotients the cell enters in one direction (gen0 g0_fpm,
g0_fpadir; values are unsigned and the checker proved no step wraps).
Anything else is exact: a write by =, a read in a let, an if, a value or a
key, an equality or a two-sided require, or a field of a packed word
written (its write stores the word). A slot named by several entries (cells
packed in one word) takes the strongest class. The depth is 0 when the
entries are every key the op may touch, d when some key needs d cell reads
first (those keys are left out: set_role's roles[sender][role_admins[role]]
is depth 1), 255 when no fixed number reaches them (a loop's element, a
walk's cursor, record, string, list and model cells, more than 48 keys).
Transient cells, ghosts and inputs have no entries (not storage the op
owns). Over the 167 node-bound ops: 133 depth 0, 21 depth 1, 13 depth 255;
of their 335 entries 198 are read, 9 additive and 128 exact.
examples/tip20_core.tl gives, for example:

    transfer(from, to, amount)        balance[from] add+lower+host+written, balance[to] add+host+written
    mint(to, amount)                  total_supply add+upper+host+written, supply_cap read+lower, balance[to] add
    burn(from, amount)                balance[from] add+lower, total_supply add (no require reads it)
    transfer_from(spender, from, to)  allowance[from][spender] exact (an if reads it), balances add

The one new rejection is gen0's exit 4 for an op of a node-bound program
named fp_X (its P_fp_ name could be op X's footprint function), with the
message "op `fp_X` is named as the footprint function of another op"
(tests/gen0/bad_op_fp.tl). No numbered error was added.

### Phase 1 and admission (node/import.tl)

From T8, imp_pxs_call takes a TIP-20 call's keys from imp_pxf_call
(TL_PX_FP, default 1; 0 the hand-written cases, which also stay for blocks
before T8, whose rewards step reads balances as values): the selector maps
to the op it runs (transfer and its memo form, transferFrom and its memo
form, mint, burn and their memo forms, burnBlocked and burnAt to
tip20_core's transfer, transfer_from, mint and burn; approve to
tip20_core's approve, whose cell is tip20_node's approve's, allowances at
slot 10) and the footprint's entries become side-table key
words: read entries none; exact ones (and additive ones the node reads
directly) PXS_E; additive ones behind a host PXS_A, and when keyed by an
address, that holder's account word, as the hand-written cases and the
sender's balance key are (a contract a later call runs may read its own
balance as a value, which that call's exact account word then joins).
Other words are a hash of the slot with no keccak: a linear sum (mod 2^59)
of the account's, the word id's and the key words' hashes, mixed. Phase 1
runs before the sender is recovered, so a key at the caller's parameter
(the spender, approve's owner) is stored as PXS_C (low bits 3, the sum
without the caller's share) and worker 0 adds the sender's share in
imp_px_sched's pass 1 (imp_pxf_word); allowance[owner][spender] is then one word whether
approve or transferFrom named it (the hand-written path keyed transferFrom
by its owner's address and approve by nothing).

imp_fp_call(c20, snd, inp, n, out) is the admission and prefetch entry: a
spec-defined TIP-20 call's entries with their exact slots (the caller's
key set from the sender), at every fork; PXS_NONE for any other call. It
covers the op's keys (balances, allowance, supply, cap), not the call's
prelude (the token's paused, policy and reward words). It is not wired
into the validator's admission.

### Tests

- tests/gen0/fp.sh (in tests/gen0/run.sh, GROUP=oracle): fp.tl (one op
  per class rule), fp2.tl (packed fields, account cells) and
  examples/tip20_core.tl: every op's flags and depth as fp.golden, and
  tip20_core's slots for transfer_from and mint equal to the reference
  layout's (cast index: balances at 9, allowances at 10, total_supply 8,
  supply_cap 13); then a fuzz over a recording stub with keccak slots
  (fz.tl): cover (every slot an op reads or writes is an entry's, a
  written one marked written and not read), window (the op succeeds again
  with a windowed or unread additive cell moved the safe way, and adds the
  same amounts) and commute (two ops whose shared slots are additive or
  read in both end in the same state in either order). 30,000 trials each:
  fp cover 24,112, window 11,044, commute 5,460; fp2 30,000 / 17,880 /
  12,672; tip20_core 30,000 / 23,131 / 8,733; no failure.
- FP_MUT=1 tests/gen0/fp.sh: 11 mutants of gen0's analysis (a write by =
  counted additive, a value read ignored, an equality counted monotone, a
  difference's direction kept, a <= window flipped, a non-monotone require
  read as a guard, an if read as a require, a constant key dropped, an
  account cell at the program's account, a key node at depth 0, an access
  left out): 11 of 11 killed (9 by the fuzz, 2 by the golden).
- tests/gen0/run.sh: 177 checks pass (bad_op_fp.tl and fp.sh new).

### Measured

- Correctness. The synthetic chain (scripts/node-replay/synth.sh,
  BLOCKS=40 TXS=16000: 656,000 transactions, 37.18 Ggas) replayed at
  TL_PARX=3 with every root checked: all_ok=40, state, receipts, bloom and
  gas all 40, in every run (17 runs over the three binaries below). The
  mixed devnet run as a Y file (tests/node/par/sched.sh's): blk lines
  identical to the sequential import, all_ok=1201, at TL_PARX=2 and 3.
  tests/node/par/sched.sh passes; tests/node/par/run.sh passes every check
  but "crit d=1: path within 2% of the wall time", a timing check of the
  critical-path tracer that failed under load 10+; rerun under the lock it
  missed once for main and once for this branch out of three each, so it
  is load, not this change.
- Refused records. With the committer waiting for every record
  (TL_PARX_WAIT=1, so the count depends on the schedule alone) the synth
  replay refuses 1,004 records with main, with TL_PX_FP=1 and with
  TL_PX_FP=0, with the same groups (parx_sgrp 23,489, parx_smax 43): on
  this mix (transfers, memos, mints, burns) the generated keys group
  exactly as the hand-written ones. The mixed devnet run: parx_inv 136
  (TL_PARX=2) and 161 (3) for both; keyed by the slot's own word instead
  of the holder's account word (TL_PX_FP=2) it refuses 146 and 183, which
  is why additive balance keys use the account word. Without waiting the
  count follows the late records (timing): main 2,341 / 2,497 / 2,526,
  this branch 2,630 / 2,401 / 2,567.
- Speed. Synth replay at TL_PARX=3 on the 5-core Hand under the heavy
  lock, interleaved, 3 rounds (Mgas/s): main 3,816.5 / 3,806.0 / 3,470.5
  (median 3,806), TL_PX_FP=1 3,784.2 / 3,505.7 / 3,904.6 (median 3,784),
  TL_PX_FP=0 on the same binary 3,812.0 / 3,408.4 / 3,581.7. Within the
  noise: phase 1 hashes the generated keys without keccak (workers' summed
  phase-1 time, TL_PAR_TIME=1: main 9.67 / 11.27 s, this branch 9.28 /
  10.60 s). A box A/B is the lead's.
- Binaries. Not byte-identical, by construction: every node-bound module
  gains its footprint functions and import.tl the phase-1 glue. Follower
  (STATE_FILES=full scripts/node-follow/build.sh) 6,573,317 -> 6,647,061
  bytes, validator (scripts/node-devnet/build-validator.sh) 7,377,661 ->
  7,447,309. The validator calls none of it (phase 1 is TL_PARX's,
  imp_fp_call is not wired), and the replay's roots and blk lines above
  are unchanged; the follower's behaviour differs only in which worker
  phase 1 places a TIP-20 call on.
- Scorecard (scripts/scorecard.sh --check): ok. hand_written_lines
  39,537 -> 39,521 (the glue is @total, and so are imp_pxs_hash and
  imp_pxs_put now), proven_lines 22,424 -> 24,361, trusted and duplicate
  counts unchanged (dup_bodies 12: ops of one footprint share a function).
  docs/scorecard.txt is left for the lead to lower after merging.
- sh scripts/bootstrap.sh: fixed point (gen0.tl and import.tl are not in
  tlc; the compiler sources use no new syntax).

### Left out

- The validator's admission prefetch is not wired (imp_fp_call is there
  for it); the depth-1 footprints (d prefetch rounds) are not emitted.
- The hand-written prediction stays for blocks before T8 and for calls
  that are no spec-defined op (other TIP-20 selectors, contracts).
- A stated footprint or class that the spec breaks is the facts piece
  (tlc facts); this piece derives, it does not check a statement.
- gen0's word id hashes the binding, so the same slot named through two
  bindings (a program's cell and another's account cell) gets two
  scheduler words: a missed join, never a wrong root.
