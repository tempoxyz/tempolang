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

## Implemented: aara

Status: implemented on branch hillclimb/aara (section 3.3's resource types for
tl-ledger, over storage). `tlc cost` prints, after check.tl's worst-path line,
each op's cost vector as a linear function of its list and walk sizes, and
`tlc cost` and `tlc check` refuse a stated vector clause below it. The code
is [src-tl/aara.tl](../src-tl/aara.tl) (checked by default: 54 functions,
523 trap sites, all proven, none `@trusted`), called from tlc.tl's cost and
check commands; it changes no code generation.

### Syntax

- A sized list parameter: `accounts: list[address; <= 524288]`. It is the
  array parameter `accounts: address[524288]` with the bound in the type
  (same elements, 1 <= N <= 1048576, same parse tables), so the interpreter,
  gen.tl, gen0 and the oracle treat both alike. `for a in accounts { .. }`
  is parse.tl's existing loop, reused.
- A vector clause after the op's parameters (and `rollback`):

      op create_policy_with_accounts(.., accounts: list[address; <= 524288]) rollback
          cost (sload 6 + len(accounts), sstore 5 + len(accounts), keccak 2 + 2 * len(accounts), log 2 + len(accounts)) {

  Each entry is a resource (`sload`, `sstore`, `keccak`, `log`, `ops`)
  and terms `N`, `K * len(X)` or `len(X)` joined by `+`, X a list
  parameter or a walk's cursor. Resources it leaves out are not claimed. The
  scalar `cost N` is unchanged (and still refused on an op with a loop,
  parse.tl's 72).

### What is counted

The resources follow check.tl's cost_stmt, so they agree with the existing
counts: sload is a read of a non-extern cell (in an expression, a condition,
a key, and the read of `+=`/`-=`), sstore a write, keccak one map-key hash per
map level of every storage access (`m[a]` one, `m[a][b]` two), log one per
`node event OP` declaration (`each XS` one per element; the declarations of
one `when P` parameter at most one value's), ops sload + sstore on one path
(the unit of `cost N`). These are the spec's cells: gen0's ghosts and packed
words make the node's real SLOADs fewer, so the bound is an upper bound for
the node too. Host code (`node hook`, `emit` and `input` hosts) is outside;
an op with an emit host prints `log N + host` and may not state a log bound.

### Inference and trust

Every typing rule emits linear rows over potential annotations: one variable
per program point that joins paths (the op's entry, the join after an if, a
loop's continuation and its body's entry, the op's end) and one per size,
P_x, the potential per element:

| construct | rows (for each resource) |
|---|---|
| straight-line code | entry >= next + its cost (a tick) |
| if C A B | cur >= A's start + cost(C), cur >= B's start + cost(C); each branch's end >= the join |
| for x in xs { B } | cur >= I + cost, I the potential after the loop; B judged from its entry pi down to 0; P_xs >= the sum of xs's loops' pi |
| walk v from H next N { B } | a for over a size of its own, \|v\| (no input bounds it), H's read before it and N's read in each pass |
| node events | after the body: plain ones tick log 1; `each XS` a loop over XS; a `when P` group a branch per value |

The bound is B(n) = v_entry + sum P_x * |x|. Every row has only positive
terms and no cycle, so a least solution exists; the solver (aa_solve,
untrusted) finds it by Kleene iteration. Two checks decide what is printed:
every row holds at the solution in exact arithmetic (aa_primal: that alone
makes B sound, by AARA's soundness for this rule set), and, for an op with at
most 63 variables, prover.tl's Fourier-Motzkin proves from the rows alone
that every annotation has v_entry and each P_x at least the solution's
(aa_certify: the bound is the least this rule set allows). An op past 63
variables prints "not certified least (N variables)". A stated clause is
checked by the same prover: S(n) - B(n) >= 0 for every 0 <= |x| <= N (a
walk's |v| >= 0), with a witness size when it fails. Linear potential
suffices: tl-ledger loops are at an op's top level and never nest
(parse.tl), so no bound is quadratic.

### Error numbers (error[cost]: E170 .. E178)

| E | meaning |
|---|---|
| 170 | a malformed clause |
| 171 | an unknown resource |
| 172 | `len(X)` of a name that is not a sized list or walk of the op |
| 173 | a stated bound below the inferred one (the check) |
| 174 | a resource stated twice |
| 175 | a log bound on an op whose logs a host emits |
| 176 | a limit of the analysis (tables, nesting) |
| 177 | the inferred ops below check.tl's worst path (an AARA bug; tlc cost's cross-check) |
| 178 | a solution its own certificate check refuses (a solver bug) |

### Tests

- tests/aara: ok_list, ok_array, ok_when, ok_walk and reject_below,
  reject_below_const, reject_walk, reject_resource, reject_len,
  reject_twice, reject_syntax, reject_host, reject_list_type, each through
  `tlc cost` and `tlc check` (26 runs, goldens in tests/aara/golden), plus
  `tlc cost` over examples/ (20 fast files in src-tl/tests/aara.run, the 6
  whose check takes minutes, tip403_registry among them, in aara.heavy for
  TL_HEAVY=1): src-tl/tests/aara.run has 46 runs, all passing.
- tests/aara/agree.py over those goldens: of the 243 ops of the 26 example
  programs, the 240 without a loop all infer exactly check.tl's worst-path
  ops, and 236 of them its reads and writes too (the other 4 take the worst
  sload and the worst sstore from different paths, each still a sound bound).
  Every op is certified least but tip403's is_authorized_as (76 variables).
- tests/aara/fuzz.sh: random programs with list parameters, loops, walks,
  branches, map2 cells, map-keyed keys and event declarations; each call's
  storage reads, writes and hashes counted by the interpreter (a counting
  copy of interp.tl, edited by the script only) and its logs from its
  arguments, against the bound at the call's sizes. 1,000 programs and
  24,000 calls (seeds 0xaa7a1000 .. 0xaa7a4000): no bound exceeded, 6,543
  calls met a bound exactly. scripts/test.sh runs 40 programs in core.
- tests/aara/fuzz.sh mutants: 7 unsound edits of aara.tl (a loop's
  per-element cost dropped, map2 keys hashed once, an else branch skipped,
  the read of `+=` dropped, a walk's next read dropped, an each event
  counted once, the solver halving its costs): all 7 killed, the first six
  by the fuzz and the last by the certificate check (E178). TL_HEAVY=1.

### Measured

- examples/precompiles/tip403_registry.tl now states its loops' costs:
  create_policy_with_accounts `sload 6 + 1*|accounts|, sstore 5 +
  1*|accounts|, keccak 2 + 2*|accounts|, log 2 + 1*|accounts|` (check.tl's
  line said 11 storage operations, without the loops), and
  migrate_transfer_policy_ids `sload 3*|tokens|, sstore 1 + 4*|tokens|,
  keccak 5*|tokens|`; the DEX's get_tick_level walk prints `sload 5 +
  14*|v|`.
- No code changes: gen0 regenerates all 18 committed src-tl/node/pc_lg_*.tl
  modules byte for byte from the edited parse.tl and the annotated
  tip403_registry.tl; the compiler reaches a fixed point (stage1 == stage2
  == stage3, 1,762,318 bytes); the validator and follower ELFs built by the
  base tlc and by this branch's tlc are identical: validator
  (scripts/node-devnet/build-validator.sh) 7,377,661 bytes, sha256
  10d7698d..fe0, follower (STATE_FILES=full scripts/node-follow/build.sh)
  6,573,317 bytes, sha256 9a73ef6a..9e9. tlc cost's time is the checker's: AARA adds tens of
  milliseconds (FM certification) per program.

### Left out, and why

- Resources beyond storage (ecrecover, log bytes, memory, microseconds):
  tl-ledger ops have no such operations; the vector extends by a column.
- Admission evaluating the bound before execution (no metering inside) is
  the node's side and is not wired; the bound is printed and checked.
- Paths are not pruned by feasibility: the agreement above shows check.tl's
  worst feasible path was never below the syntactic one on examples/.
- The interpreter holds 6 arguments (interp.tl IS_ARG .. IS_LOC) while the
  parser allows 12 parameters and loop variables, so an op with more fails
  in `tlc run` with "error limit 0"; the fuzz keeps under it.
- No bugrev case: docs/BUGS.md's six unbounded-cost bugs are all in tl0
  node code, none in a tl-ledger op, so no past bug goes back into a spec
  that an upper bound refuses.

## Implemented: facts

Status: move 1 (section 8) in the tl-ledger checker, on branch
hillclimb/facts. `tlc facts FILE` prints, per op, the facts of
sections 3.1, 3.2 and 3.6 (widths) and a cost bound, derived from check.tl's
own parse tree, alias cases and path facts; an op's `facts { ... }` clause
states them and `tlc check` proves it, failing with error[facts]. Nothing
else reads the clause: parse.tl keeps only its token span (op_fx0, op_fx1),
so gen0, the interpreter, the backends and every driver see the program as
before (gen0 regenerates src-tl/node/pc_lg_tip20_core.tl byte for byte from
the annotated examples/tip20_core.tl). The recording runs only with fx_on
(`tlc facts`, or `tlc check` of a program with a clause), so every other
command checks exactly as before: `tlc check` prints the same bytes as the seed
on all 26 programs (same ops, alias cases, paths and proof obligations;
the width proofs restore the counters and limits they touch).

The compiler sources use none of it, and the committed seed still
bootstraps them (seed -> stage1 -> stage2 == stage3). The seed itself is
not updated here, so `seed/tlc check examples/tip20.tl` (and tip20_core) reads
the new clauses as a syntax error until the seed is regenerated; every test
builds tlc and its drivers from src-tl and is unaffected.

### Syntax

    op transfer(from: address, to: address, amount: u256)
        facts {
            footprint depth 0: balance[from], balance[to], invalid_recipient[to];
            algebra balance[from] delta window amount;
            algebra balance[to] delta;
            cost sload 3, sstore 2, keccak 2;
            width balance u128;
        }
    {
        ...
    }

The clause comes right after the parameter list, before the zone, rollback,
cost, ensures and modifies clauses (flow.tl and gen0 look for the body's
'{' from op_bt, after the zone clauses, so the clause must precede them).
Items, each ending in ';', in any order and number:

- `footprint [depth N | depth unbounded] [: CELL, ...]`
- `algebra CELL read|delta|order|exact [window E | cap E], ...` (windows comma
  separated: a window's bound runs to the next ',' or ';', so a parameter
  named cap or window is still a bound)
- `cost sload N, sstore N, keccak N` (any of the three)
- `width STATE u64|u128|u256`

A CELL is written as in the body (`roles[sender][role_admins[role]]`,
constants by name); a bound E is an expression of the op's parameters,
locals, cells and constants. `tlc facts` prints each op in exactly this syntax,
so its output pasted back is a clause that checks (facts_fuzz's roundtrip).

### What is derived, and how

All of it is recorded inside check.tl's symbolic execution (fx_stmt at each
statement of each live path, fx_width at each write), not from the text:

- Terms (3.1). A term is a cell the op accesses: state and KeyRef keys
  (parameters, constants, scalar and map cells as keys, nested to the
  parser's 3 levels), the inner cells of a key included. The footprint is
  the terms some feasible path reaches: a term only on paths every alias
  case proves dead (from == to after require from != to) is listed apart as
  not reached. Externs are terms (inputs admission must supply) but have no
  class; node ghosts (`node ghost CELL`, a word of the generated module) are not
  storage and are listed apart.
- Depth (3.1). A parameter or constant key is depth 0; a stored cell used as
  a key is its own key's depth plus one; an extern is an input, so its key's
  depth; a for loop's element is calldata (0); a walk's cursor is read link
  after link from state (unbounded). An op's depth is its deepest term's.
- Classes (3.2). Each access marks every term whose keys have the same
  representatives in the current alias case (so in transfer's case from ==
  to a value read of balance[to] marks balance[from] too), with one of:
  used as a key, value read (an expression, an if condition, a comparison
  that is no monotone guard), guard read, = of an expression, = of a
  literal, += or -= of an expression, += or -= of a literal. A term is
  read when nothing writes it; exact when written with = of an expression,
  or written and read by value or as a key unless every write is a literal
  bump or reset (then order: a counter whose value is used, a
  serialization point), or written with = of a literal; delta otherwise
  (only += and -=, read only in guards).
- Windows (3.2). A guard read is an atom of a require, before any write of
  its state on that path (nor in a loop body that writes the state or a
  rollback op's loop), of one of the shapes `small <= c` (c's window: c >= small),
  `c <= big` (cap: c <= big), `small <= E - c` (cap E - small), `c + E <= big` (cap big - E),
  strict forms one past, where the rest of the atom does not read c's state.
  A window belongs to the term it names; the committer joins the windows of
  the terms that meet at one runtime key. A read term read only in guards
  prints its windows too (`algebra total_supply read cap cap` in set_supply_cap):
  it commutes with deltas under them, where a value read commutes with no
  write.
- Cost (3.3, the part this move needs). The worst feasible path's storage
  reads and writes, counted as `tlc cost` counts them but without ghosts and with
  the paths that end at a require proven to revert, and its slot hashes (the
  map terms it touches, one per key level). Not derived for ops with loops.
- Widths (3.6). At every write of a numeric state, on every path of every
  alias case of every op, the prover is asked whether the stored value is at
  most max_u128 and max_u64 from the path's facts (the invariants assumed at
  the entry, the requires, the sum rows). A state whose every write is
  proven to fit (from the all-zero genesis) only ever holds such values:
  tip20's cap_bound, supply_bound and conserve give balance and
  total_supply u128 this way, at the credit in transfer (balance[to] +
  amount <= balance[from] + balance[to] <= sum(balance) == total_supply <=
  supply_cap <= max_u128). Widths are printed only when every op checks.

### Checking a clause

- footprint: every reached term is listed, and the op is no deeper than
  stated (extra cells are allowed: an over-approximation is still sound).
- algebra: the cell is a reached term; its class is at most the stated one
  in read < delta < order < exact, except that a value-read cell is never a
  delta (nor a read with windows); a stated delta's windows (or a read's,
  when stated) are exactly the derived ones, compared as text with
  constants and numbers as values and no spaces.
- cost: each stated bound is at least the worst path's count.
- width: the state is numeric and every write is proven to fit.

Each failure is one error[facts] line at the clause item's line, naming the
op, the cell and the access that breaks it:

    m.tl:21: error[facts]: op `transfer`: `balance[to]` is exact (value read at line 27), stated delta
    m.tl:14: error[facts]: op `mark`: `ring_ptr` is order (used as a key at line 18), stated delta
    m.tl:12: error[facts]: op `grant_role`: footprint depth 1 (`roles[sender][role_admins[role]]` at line 15), stated depth 0
    m.tl:20: error[facts]: op `transfer`: `balance[from]` has windows {window amount}, stated {window amount + 1}
    m.tl:18: error[facts]: op `transfer`: width balance is not u64: the write at line 23 in op `transfer` is not proven to fit

Error numbers: the new diagnostic kind is `error[facts]` (tlc.tl's fx_clauses,
counted with check.tl's and flow.tl's diagnostics; no check.tl DK_ number:
like flow.tl it runs after check()), and parse message 82 (tlc_pm,
`error[syntax]: op 'NAME': its facts { ... } clause has no closing '}'`, the
next free id). No tl0c error number is added.

Stated in source: examples/tip20_core.tl and examples/tip20.tl state the
facts of transfer, transfer_from, mint and burn, and `tlc check` proves them.

### Tests

src-tl/tests/hillclimb_facts.{files,run,heavy} (the drivers group; tlc
built from src-tl/tlc.files), goldens in tests/hillclimb/facts/:

- `tlc facts` over every spec in examples/ (26 programs; account_keychain and
  tip403_registry, minutes each, in .heavy for TL_HEAVY=1).
- ok cases (tlc check accepts, and their tlc facts printout):
  facts_ok_ring (move 1's acceptance test: a new op that bumps a counter
  used as a key prints it as order, the expiring_nonce_ring_ptr shape;
  nonce.tl's own check_and_mark_expiring_nonce prints
  `algebra expiring_nonce_ring_ptr order`), facts_ok_holder_cap (a per-holder
  cap is a capped delta, constants stated by name), facts_ok_alias (a value
  read in a branch the alias case from == to kills leaves balance[from] a
  delta; a branch every case kills is not in the footprint), facts_ok_loops
  (for: depth 0; walk: depth unbounded), facts_ok_flow (a clause beside
  zone labels), facts_ok_shapes (a product window, a value read inside a
  sum, a key two cells deep: depth 2).
- reject cases (error[facts], stdout then stderr): facts_reject_value_read
  (a value read of balance[to] in transfer breaks the stated deltas of
  balance[to] and, through from == to, balance[from]), facts_reject_ring
  (the ring pointer stated delta: order, used as a key), facts_reject_depth
  (grant_role's role_admins key: depth 1 and a missing cell),
  facts_reject_width (balance stated u64), facts_reject_misc (eleven ways:
  missing cells, a wrong window, = stated delta, a value-read cell stated
  delta, cost, a cell never touched, a width on a bool, unreadable facts),
  facts_reject_unclosed (parse message 82), facts_reject_flow (flow.tl
  still sees the body behind a clause).
- Existing goldens updated for new text, not new behaviour:
  tests/golden-tl/canaries.out (tip20_core.tl's line numbers moved by the
  clauses), tests/golden-tl/lang2/front_usage.out (the usage line names
  tlc cost and tlc facts), and one canary in src-tl/tests/lib/canary_table.tl
  ("burn checks total_supply", whose find began at burn's ") {" and now at
  its body's "{"; it passes on the old and the new tip20_core.tl).

### Fuzzing

tests/hillclimb/facts_fuzz.py (python3 -I, outside the build; it runs tlc):

- roundtrip: each program's printed facts, spliced back as its clauses,
  check.
- mutants: every fact of every op weakened one way at a time (a cell
  dropped, the depth lowered, a class lowered, a window dropped, changed or
  added, a cost component or a width lowered) must be error[facts] on that
  op.
- commute: the semantic check of the classes. For random op pairs on states
  the interpreter's own generator reaches (`tlc run`, `g`), when the facts
  clear the pair (on every shared state both are delta or guard-only reads,
  or neither writes it) and both orders complete, A;B and B;A must leave
  equal states. Pairs the facts do not clear are the oracle's control.
- garble: random edits inside facts clauses: tlc check exits 0 or 1 with a
  kind on every diagnostic, never on a signal.

Results (tlc of this branch; seeds 11 to 15, 20 trials per program where
not noted): roundtrip passes on 30 programs (24 of the 26 examples, all
but account_keychain and tip403_registry, whose checks take minutes, and
the 6 ok cases); 1,328 clause mutants over 21 of them (not fees,
stablecoin_dex, tip20_channel_reserve and validator_config_v2, whose
checks take 10 to 70 s each), all killed, none survived; 4,290 op pairs
the facts clear, both orders completing, commuted every time (0
counterexamples), while 763 of the 2,212 pairs they do not clear left
different states, so the oracle can tell; 1,600 garbled programs all
exited 0 or 1 with kinds. The fuzzer found one bug on its first run, a
parameter named cap read as the cap keyword in a window's bound (the
windows are comma separated since).

tests/hillclimb/facts_mutate.py mutates the facts code itself (check.tl's
recording, tlc.tl's printing and checks: operators swapped, literals moved,
conditions forced, statements dropped), rebuilds tlc per mutant and runs the
goldens of the fast programs and facts_fuzz. 30 sampled sites (seed 1) of 2,143: 19 killed. The first run's
survivors included three real gaps (a product in a window's bound, a
value read inside a sum, a key two cells deep), which facts_ok_shapes now
pins; of the 11 left, check.tl:6923 (a guard whose other side reads the
same state inside a sum) is killed by facts_ok_shapes' split since (checked
by hand), and the rest are equivalent or bounds-only: a fuel counter or
table bound moved by one, > for >= on a running maximum, fx_any forced on
(facts recorded for every check, same output), a literal-width test on
bounds past 2^64.

### Measured

Over the 26 programs (243 ops), from the goldens:

| | tlc facts | derive.py (regex prototype) |
|---|---|---|
| ops at depth 0 | 203 | 203 "calldata" |
| depth 1 / 2 / unbounded | 38 / 1 / 1 | - |
| (op, state) pairs read | 341 | 341 |
| delta | 94 | 87 |
| order | 27 | 27 |
| exact | 314 | 364 |
| numeric states u64 / u128 / u256 | 101 / 21 / 38 | - |

Every difference, by cause (an op's class of a state is the join of its
terms'):

- 43 pairs are node ghosts (`node ghost CELL`: fee_manager_node's step,
  stablecoin_dex_node's o_* and lv_*, tip20_node's kc_old, kc_new, reg_pid
  and nq_set, validator_config_v2_node's at, step, old_addr and others,
  receive_policy_guard's escrowed, zone_verifier's verdict): words of the
  generated module, not storage, so not in a footprint. derive.py drops
  only names matching *_out. (41 were exact, 2 delta.)
- 9 exact -> delta: an upper guard is a cap, not a value read. Mint's
  `amount <= max_u256 - total_supply` and `amount <= supply_cap - total_supply`
  give `algebra total_supply delta cap max_u256 - amount, cap supply_cap - amount`
  (tip20_core, tip20 mint and mint_with_memo: the capped window TL_PARX keeps
  by hand); likewise fees' collect_fee_post_tx reserve_user, the DEX's
  ask_total and bid_total in the four place_*, the channel reserve's mint
  held. Section 2's caveat about mint's total_supply is closed this way.
- 2 order -> delta: a literal bump whose only read is a monotone guard
  commutes (tip20 permit's permit_nonces; nonce.tl's increment_nonce under
  `nonces < U64_MAX`, cap 18446744073709551614). Exact for the spec, which
  is only as good as its externs: permit's signature check is the extern
  permit_signature_ok, which in the node depends on the nonce's value; a
  spec that hides a state read in an extern hides it from the facts too.
- 2 delta -> order: storage_credits' sstore_create and the channel
  reserve's open read the credit balance in an if (`credits[owner] > 0`).
  derive.py takes an if's comparison as a monotone guard, which is unsound
  (the else branch runs exactly when the guard fails), so the literal debit
  with that value read is an order point.
- 2 exact -> order: literal decrements whose value is read are counters
  (sstore_create's budget, validator_config_v2 deactivate_validator's
  active_count); derive.py counts only += of a literal as a bump.
- 2 order -> exact: fees' mint bumps lp_supply by a literal and also adds
  an expression to it (not a pure counter), and validator_config_v2
  migrate_validator's cfg is two terms, cfg[SKIPPED] order and
  cfg[V1_COUNT] exact (derive.py classes a state, not a cell).
- 2 depths: receive_policy_guard's store_blocked reads the extern
  receipt_key[nonce], whose key is a state cell (depth 1: admission must
  read nonce to know which input to supply; derive.py ignores extern keys),
  and tip403's migrate_transfer_policy_ids keys by a for loop's element,
  which is calldata (depth 0; derive.py could not read the loop).

On these programs no class differs from derive.py because of an alias
case or a dead path (their ops read no cell by value on a path only one
alias case reaches); facts_ok_alias shows the analysis using both. The
design's section 5 numbers hold for tip20_core's transfer: depth 0, both
balances delta (the debit's window amount), cost sload 3, sstore 2,
keccak 2, balance u128 (hillclimb/examples/tip20_facts.tl's sload 1 is
wrong: the guard, the debit and the credit each read).

Byte identity: the bootstrap reaches a fixed point (stage1 == stage2 ==
stage3, 1,787,659 bytes; the committed seed builds src-tl). The node built
by the seed and by this branch's fixed point is the same: validator
(scripts/node-devnet/build-validator.sh) 7,377,661 bytes, sha256
10d7698d40a01c77..., follower (STATE_FILES=full scripts/node-follow/build.sh)
6,573,317 bytes, sha256 9a73ef6a3966052f..., byte-identical. gen0 built from
this branch regenerates src-tl/node/pc_lg_tip20_core.tl byte for byte from
the annotated examples/tip20_core.tl. tlc check of a program without a
clause never records facts; on all 26 programs it prints what the seed
prints (the annotated tip20.tl and tip20_core.tl print their goldens'
counts: 26 ops, 56 alias cases, 68 paths, 1783 obligations; 6, 12, 17,
69).

Cost of the analysis: with the lock held (/home/hand/heavy.lock, two runs each, seconds):
fees 17.8 seed check / 18.1 this check / 18.4 tlc facts; stablecoin_dex
22.3 / 23.0 / 26.0; tip20_channel_reserve 10.9 / 11.0 / 11.7; tip20 0.37
check / 0.40 facts. tlc check without a clause costs what it did (within
noise: the parser's skip and fx_on tests); tlc facts adds 2 to 17%, most
of it the width proofs (one prover call per write per path, two until a
state first fails u64). Unlocked under load, tip403_registry was 396 s
check and 437 s facts.

### Not done, and why

- The committed seed is not regenerated (the lead does it after merging),
  so `seed/tlc check examples/tip20.tl` (and tip20_core.tl) stops at the
  clause until then, and scripts/bootstrap.sh's seed == stage1 check fails
  as for any src-tl change; the tests build tlc from src-tl.
- Cost is the part of 3.3 this move needs (sload, sstore and keccak bounds
  from the checker's own counts); the resource vector, sizes and AARA are
  not here, and ops with loops have no cost.
- The design's table says a read "commutes with everything"; that holds
  only against other readers. A value read conflicts with any write of the
  cell, so a stated delta rejects a value-read cell; a read used only in
  guards prints its windows and commutes with deltas under them.
- No bugrev case: no fixed bug in docs/BUGS.md is a facts violation of a
  spec (#546's ring pointer is a throughput finding, which facts_ok_ring
  and nonce.tl's golden flag as an order point).
- Externs are taken as functions of their keys (depth from their keys, no
  class); see the permit caveat above.

## Implemented: gens

Status: sections 3.4 and 3.5 (first move 3) in tl0c, on branch
hillclimb/gens: generations, @pure_in functions, generation-indexed values,
@cache globals, binding-time stages and per-generation memos, applied to
exec/state.tl's entry tables and node/handler_ft.tl's entry cache. The
checks live in src-tl/tl0c/gens.tl (with hooks in units.tl, parse.tl,
safety.tl and gen.tl); the compiler's own sources use none of the new
syntax, so the committed seed still builds it (seed/FILES gains
tl0c/gens.tl; the seed binary is to be regenerated).

### Syntax

    gen Sx ends by sx_reset counter sx_gen grows by sx_init, sx_slot, sx_slookup
        protects sx_n, sx_sn, sx_shead, sx_snext, sx_shmax, sx_aslot, sx_ahash,
                 sx_shash, sx_addr, sx_ah_set, sx_sh_set
        reads sx_sto;                    (one line in exec/state.tl)
    unit SxEnt@Sx;                       a value indexed by generation Sx
    @pure_in(Sx) fn f(...) -> SxEnt      pure in the generation
    @pure_in(Sx, keccak256) fn ...       and these helpers are trusted pure
    @cache(Sx) var c: [SxEnt; 6];        a cache of the generation's values
    @stage(chain) const K = ...;  @stage(block) var g: u64;
    @stage(c0: block, return: block) fn f(c0: u64) -> u64
                                          const < fork < chain < block < tx < dynamic

A gen item names the ender, an optional counter (only the ender may write
it), the growers (the other functions that may write the generation's data:
they make the tables and add to them; they are the audit list, as @grant
functions are for effects), the protected data (globals, and writer
accessor functions: calling one is a write) and a read list (data pure
functions may read whose writes are not checked).

### Checks and error numbers (150-157, unused before)

| error | rule |
|---|---|
| 150 | a malformed or unresolved gen, unit U@G, @pure_in or @cache (unknown generation, ender not a function, a protected name that is neither a global nor a function, a @cache over 64 words) |
| 151 | a write of a generation's protected data outside its ender, its growers and helpers called only by them: an assignment to a protected global or element, a store64/store8 whose address derives from a protected pointer or array, a call to a protected writer, or passing such an address to a parameter the callee writes through (per-function summaries over the call graph); an assignment to the counter outside the ender |
| 152 | a @pure_in(G) function with an effect: it may reach G's ender, assigns a global other than its scratch (a global only G's pure functions name), stores to memory not derived from that scratch, does I/O, or calls a function that is not @pure_in(G), not a listed helper and not quiet (no stores, no I/O but exit, transitively) |
| 153 | a @pure_in(G) function, or a quiet function it calls, reads a mutable global that is not G's data, read list or scratch (a global no function assigns is immutable and allowed) |
| 154 | a G-indexed value (a local or parameter of unit U@G) read after a call that may reach G's ender (call-graph reachability, by the calls earlier in the function's text, a loop whose body may reach it making it stale at entry, as 118 does for forks) without a new value since |
| 155 | a G-indexed value stored into a global, a global array element or memory (store64/store8) that is not a @cache(G) |
| 156 | a value of a stage flowing where an earlier stage is declared: an argument for a staged parameter, a store into a staged global, a return from a function with a declared result stage. A value's stage is the latest of what it names (literals and consts: const; staged globals and parameters; locals joined over their assignments; a call with a declared result stage: that stage); unstaged values are unknown and go anywhere, as plain u64 does for units |
| 157 | a memoised function that loads through a parameter or declares a @span (its key would be a pointer, not the bytes), or a @pure_in function whose parameters are all staged at block or earlier but number more than three |

Attribute syntax errors stay 60. check0 prints "gens: G generations, P
pure, M memoised, C caches, S staged, N stage sites".

### Memoisation (code generation)

A @pure_in(G) function whose parameters are all staged at block or earlier
(at most three: they arrive in rax, rcx, rdx) is memoised: its entry is a
stub (gen.tl gen_func, gens.tl gn_emit_memo) that returns the kept result
when it is non-zero and every argument register equals its slot, and
otherwise calls the body and keeps its non-zero result and arguments. The
slots are hidden words laid out first in the data (disp32 operands; a hit
is one load, a test and one compare per argument). A result of 0 is never
kept: in a generation that grows, "not found yet" is not stable, while a
found entry is. The ender empties every memo and @cache of its generation
as it returns (gn_emit_clear: one store per word; the ender is then never
inlined). This is equivalent to keying the slots by the counter: only the
ender ends a generation (151 makes sure nothing else writes its data or
counter) and no pure function can reach the ender (152), so no counter load
is needed on a hit. Programs with no memo and no cache compile byte for
byte as before.

### Applied to the node

- exec/state.tl declares gen Sx and unit SxEnt@Sx. 151 over the validator
  and follower builds found no other writer of the index tables: sx_ah_set
  and sx_sh_set are called only by sx_slot, sx_slookup and sx_reset, and
  sx_addr's rows are written only through sx_slot's sx_wcopy.
- node/handler_ft.tl: the ring pointer (NonceManager slot 3) and the fee
  manager's validator_tokens[coinbase] no longer have hand-kept slots.
  hd_ftg_ring() and hd_ftg_vt(c0, c1, c2) (the coinbase's address word,
  @stage block; the consts @stage chain) are @pure_in(Sx) find-only lookups
  over the tables (sx_lookup's and sx_slookup's probes without the create,
  through state.tl's own accessors, a private scratch and keccak256 as the
  one helper), memoised by the compiler. On a miss (0) the lane calls
  hd_ent as before.
- The token-keyed slots (transaction stage, so not memoised) stay a hand
  cache, but hd_ftc_e, hd_fts_e, the group flags and the fee lane's kept
  entries (hd_ftf_eb, _ec, _ev, _ef) are @cache(Sx) SxEnt values: sx_reset
  empties them, so the sx_gen stamps, hd_ftc_sync and the fork stamp are
  gone, and an entry kept in any other global is 155.
- A kept or memoised entry is taken with the hooks hd_ent's lookup of an
  existing entry runs (hd_ftg_hit: tp_hit_acct, then sx_h_hit_slot's soft
  load retry and px_touch), so the lookup alone is skipped. The design's
  hd_ent cannot itself be @pure_in: it creates and loads entries on a miss
  and runs those hooks on a hit, which is exactly what the purity check
  rejects. The old comment's three-point argument is now: point 1 is 151,
  point 2 is the memo's key (its arguments) plus the token check before each
  hand-cache read, point 3 is gone (the hooks always run).

What stays trusted: the growers only add (the audit list); sx_sto's
account and key fields are written only by sx_slookup (the read list is not
write-checked: other code writes the rows' values and flags); a helper on a
@pure_in list (keccak256) is pure; a pure function writes the scratch bytes
it reads; a value passed to an unannotated parameter or returned as plain
leaves the checks, as units do; data reached through a pointer stored in
memory is not tracked.

### Tests

- tests/gens (src-tl/tests/gens.run, run by scripts/test.sh's drivers
  group): 17 reject programs, one per rule and form (60 a malformed
  @stage; 150 an unknown generation; 151 a direct write and a write through a pointer helper;
  152 an effect and an ender call; 153 a mutable read; 154 the stale-read
  shape and its loop form; 155 a global and memory; 156 a parameter, a
  global, a return and a staged call's result; 157 four arguments and a pointer key), and 5 ok
  programs that scripts/test.sh also runs to exit 0 (ok_memo shows the memo
  hit by a grower that breaks its contract, ok_cache the ender emptying
  caches, ok_scratch a private scratch and helper, ok_fresh, ok_stage):
  27 PASS (22 builds, 5 runs).
- bugrev/ftc_entry_kept (docs/BUGS.md, "Planted generation bugs"): the fee
  lane's kept balances[holder] entry put back in a plain global is 155 at
  hd_fts_e = e + 1.
- tests/gens/fuzz_memo.py: random programs over a grow-only table with
  memoised lookups of 0 to 3 arguments (nested, in loops, across the ender)
  and @cache stores, each built with the annotations and with them stripped
  (the ender then clears the caches by hand): the exit checksums must
  agree.
- scripts/mutate.sh gains a gens area (gens.tl mutated; tests/gens builds,
  runs and the fuzz).

### Measured

- Zero cost without memos: the compiler alone (1117e4e) builds the
  validator, the follower and the offline builder byte for byte as the seed
  does (sha256 10d7698d..., 5d945614..., 41fb177f...), and with exec/state.tl's
  gen Sx and unit SxEnt@Sx (no memo, no cache) the validator and follower
  are still those bytes. tlc builds itself to a fixed point (stage1 ==
  stage2 == stage3); the analysis adds well under a second to the
  validator's compile (phase timer: 0.4 s).
- With the memos and caches: the validator is 7,373,605 bytes (7,377,661
  before). Offline builder bench (scripts/node-build/bench.sh TXG=1
  ACCOUNTS=1000 PER=48 FEED=4000 VALID=25 TASKSET=4, 48,000 transfers,
  40,000 in blocks 2-11), under the shared lock on the Hand: whole-run
  instructions:u 24,070.36M -> 24,061.64M (-8.7M, -0.036%, about -218 a
  transaction; identical across 3 runs each); execution us/tx over blocks
  2-11, interleaved: before 9.74, 10.50, 10.89 -> after 9.76, 10.28, 10.25
  (noise: the Hand is shared). The first version, which always called both
  hit hooks, cost +17.8M instructions (+444 a transaction); hd_ftg_hit now
  calls a hook only when its own first test would not return at once.
  The chains the two builders print are identical (CHECK runs).
- tests/node/ft/run.sh (the lanes' blocks imported by an HD_FT=0
  validator, three mixes: all_ok=1; difffuzz 6 seeds, 78 blocks, every
  mode including TL_PARX: 0 divergences), tests/node/run.sh (node vectors:
  4753 lines match), tests/node/check0 (validator and follower: 0
  violations), bugrev/ftc_entry_kept and bugrev/table pass;
  scripts/scorecard.sh --check is ok.
- tests/gens/fuzz_memo.py: 0 differences over 90 programs (seed 1: 60, seed 2: 30).
  Hand mutants of the memo code it kills: no ender clear of memos (9 of 40
  differ), of caches (5 of 40), a wrong argument slot (2 of 40);
  equivalent ones it cannot: keeping a 0 result (0 is the empty marker)
  and dropping the alignment push (no tl0 code relies on stack alignment).
- scripts/mutate.sh run gens 24 1: 21 mutants of gens.tl built, 15 killed
  at first; of the 6 survivors, a deleted result-stage join (gn_estage)
  was a test gap, now reject_stage_call (killed on a rerun of those
  sites); the other 5 are equivalent (a loop bound one off at 64 or 256
  iterations, a scan one token past a body's brace, an ignored return
  value, and gn_attr's early check of "@stage()", which gn_fstage_of and
  gn_stage1 also refuse with 60, now pinned by reject_attr_malformed).
  tests/gens: 17 reject and 5 ok programs.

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


## Results on the integration branch (hillclimb/all)

All four pieces merged (aara, facts, gens, footprint), seed rebuilt to a
fixed point. Measured Nov 28 on bench boxes (box-server, FRA2):

- Tests: scripts/test.sh on an m4-metal-large (BUILD_JOBS=24): 1,447 passed,
  3 failed; the 3 (two build lists missing aara.tl / tl0c/gens.tl, and
  bugc's tip20_reward_finalise golden whose line moved 41 lines with the
  facts clauses) are fixed in the commit that adds this section and pass
  rerun alone (mutant_check 2/0, gens 27/0, hillclimb_facts 43/0, aara
  46/0). The hosted Hand cannot run the whole suite (ulimit -u 276).
- Replay A/B (ab.sh MODES=replay, synth 200 x 16,000, 16 cores, TL_PARX=15),
  base 8226266 vs hillclimb/all, N=4: every block all_ok in every run;
  13,694 ±7 vs 13,603 ±12 Mgas/s, -0.66% (95% CI [-0.75%, -0.58%]), a loss.
  hillclimb/all with TL_PX_FP=0 vs =1, N=3: +0.54% (CI [-0.03%, +1.1%],
  noise): the generated phase-1 footprints account for most of it. The
  win footprints are for (exact admission prefetch, conflict groups before
  execution) is not in this replay, whose keys the hand-written phase 1
  already predicts; TL_PX_FP should default to 0 until a workload shows a
  gain.
- Moderato sync from genesis (scripts/node-replay/run.sh NET=moderato, the
  hillclimb build, f4-metal-small): every block through the last summary matched state root, receipts, bloom and gas (last=367999 rcpt_ok=367999 state_ok=367999 all_ok=368000 txs_total=9623502 wall_ms=3915944 boundary_ok=17 0). The public RPC limits it to
  ~94 blocks/s, so the 46.3M-block chain needs a block archive, not RPC.
- Not measured: the gens memoisation on the validator's landed path (the
  builder bench in the gens section measured -0.036% instructions).

## Implemented: modes (OxCaml and vox)

Status: on branch hillclimb/modes, in tl0c. OxCaml's mode axes (locality,
uniqueness, contention, linearity), its zero_alloc checker and the vox
fork's ghosts, refinements and disjoint sub-spans, checked locally, relied
on at every call and, where the fact allows better code, consumed by the
code generator. The pass is src-tl/tl0c/modes.tl (checked: no @legacy, no
@trusted; every one of its trap sites proven), with hooks in safety.tl
(attributes, the call-site refinement proof, sf_md_refine), gens.tl (the
stage axis, items and attribute binding), parse.tl (one hunk: the items)
and gen.tl (erased ghosts, refined parameters' bounds, kept loads of unique
spans). The compiler's own sources use none of the new syntax, and the seed
is rebuilt to a fixed point (stage1 == stage2 == stage3, 2,038,827 bytes,
sha256 9564efc4...).

### The framework

A mode is a property of a value's use, not of its type: every value stays
a u64. Each binding (parameter, let, global, result) carries one mode per
axis; each axis is a lattice; a value flows only where its mode is at most
what the destination allows (submoding, actual <= expected). Modes are
inferred inside bodies (a let's mode is the join of everything assigned to
it, to a fixed point, as gens.tl did for stages) and declared at signatures,
so a caller relies on the callee's @mode without looking inside it. All
axes are bit sets in one word (md_ev): join is OR, actual <= expected is
(actual & ~expected) == 0, a chain a < b < c is the down-closed masks
1 < 3 < 7. Locality also carries, per value, the parameters it derives from
(md_ep), from which the per-function escape summaries are computed over the
call graph.

gens.tl's @stage is now the framework's stage axis (bits 0..5, const <
fork < chain < block < tx < dynamic): md_stage_flow replaces gn_stages and
gn_estage with the same sinks, the same join rules and the same error 156
(tests/gens: 27 of 27 unchanged; tests/modes/fuzz_stage.py: 600 random
staged programs, of which 458 are rejected, give the same exit, error and
line under the seed's gens.tl and under modes.tl).

### Syntax and errors (190-198; 156 stays the stage axis's)

    region Tx allocs by tx_alloc ends by tx_reset;      a scoped arena
    @mode(p: local, q: unique, r: contended, t: once, return: local) fn ...
    @mode(contended) var g;  @mode(shared) var g;       memory shared across forks
    @atomic fn ...                                      a contended memory accessor
    @zero_alloc fn ...   @zero_alloc(strict) fn ...
    @ghost(cap) fn f(..., cap: u64)    let m = ghost(n + 1);
    type Idx = u64 where self < N;     (<, <=, >, >= joined by &&)

| error | rule |
|---|---|
| 190 | a malformed mode, region, type or ghost list: an unknown word, two modes of one axis, unique on a parameter without a @span, once on a parameter that is not a linear session token or many on one, a region naming no function, an empty refinement |
| 191 | locality: a value local to a region (from its allocator, or a parameter declared local) stored in a global or in memory, returned from a function not declared to return local, or passed to a parameter that lets it escape (declared global, or inferred: the escape summaries) |
| 192 | locality: a local value read after a call that may reach its region's ender (text order; a loop whose body may reach it makes a value from before the loop stale throughout it), or passed to a call that may reach the ender unless the parameter is declared local |
| 193 | uniqueness: at a call, a unique span argument may overlap another span argument (proven only from distinct roots, a global array or a fresh allocation, the caller's own unique parameter, or offsets that end before the other begins: f(p, k, p + k, m)) |
| 194 | contention: a load or store through a contended address (or a store through a shared one), an element of a contended global array, or a contended address given to a syscall or call2, outside an @atomic function |
| 195 | contention: a contended value into an uncontended global, parameter, result or memory |
| 196 | zero_alloc: an allocation (arena_alloc, arena_reserve, mmap, syscall6 mmap/brk/mremap or a non-constant number, call2) reachable from the function, on any path (strict) or on a path that does not end in a call that never returns (relaxed) |
| 197 | a ghost in real code (a branch, an address, a store, a real argument), a ghost argument or ghost let that could have an effect (a call that is not pure arithmetic, a load), a ghost let's name declared again |
| 198 | an argument for a refined parameter not proven in range by the interval prover, in any function, checked or @legacy |

### Table

| OxCaml/vox feature | tl0 syntax | local check | global guarantee | codegen it unlocks | status |
|---|---|---|---|---|---|
| modes: lattices, submoding, inference in bodies, modes at signatures | modes.tl's engine (md_begin, md_expr) | joins over a body's assignments; sinks against declarations | a callee's declared mode holds at every call | (per axis below) | done |
| binding times (gens' @stage) | @stage(...) | 156 | as before | memoisation (gens) | re-hosted as the stage axis, behaviour unchanged |
| locality (local/global, regions) | region R allocs by f ends by e; @mode(p: local, return: local) | 191, 192 with per-function escape summaries | no pointer into R is live when e returns | e resets R with one store; allocation is a bump with no growth path | checked and tested; not applied in the node (below) |
| uniqueness (unique/aliased) | @mode(p: unique) on a @span parameter | 193 at every call | p's bytes overlap no other span argument | loads through p kept in registers across stores through the other spans | done; micro-benchmark -10.5% instructions |
| contention (uncontended/shared/contended) | @mode(contended) var, @mode(shared) var, @atomic fn | 194, 195 | shared memory is touched only by its declared accessors | (none: x86 word accesses are already atomic; the accessors are the audit list) | done on exec/par_ahead.tl's shared table |
| linearity (once/many) | @mode(t: once) | 190: once only on a linear session token | tl0c/session.tl's tokens (120-127) are the linear values | none | mapped onto sessions, not duplicated |
| zero_alloc (strict, relaxed) | @zero_alloc, @zero_alloc(strict) | 196, summaries over the call graph | nothing reachable allocates | none (a check) | done; applied to word arithmetic and the fast lane's lookups |
| vox ghost mode | @ghost(p) parameters, let x = ghost(e) | 197 (a ghost is never a local of the generated code) | ghosts feed @pre and other ghosts only | erased: no register, slot or argument; same bytes as without | done |
| vox refinement types | type Idx = u64 where self < N | 198 at every call, assumed in the body | the parameter is in range wherever it is used | the parameter starts with its bound: a[i] with N <= len(a) has no bounds check | done; applied to handler_ft.tl |
| vox borrows and slices | split_at as f(p, k, p + k, m) with a unique span | 193 proves the two halves disjoint | parallel use of disjoint sub-spans | as uniqueness | partial (below) |
| layouts (void kind, unboxed pairs) | | | | | skipped (below) |

### Locality

A region item names its allocators and its ender. A value is local to R
when it comes from an allocator of R (or a function declared to return
local, from local arguments); a parameter declared local is local to every
region inside its function. Memory never holds a local pointer (a store of
one is 191), so a loaded word is always global and the analysis needs no
heap model. The escape summaries (md_summaries) find, for every function,
the parameters that may reach a global, memory, a non-local result or an
escaping parameter of a callee, to a fixed point over the call graph, so a
helper that only reads a buffer needs no annotation to take a local one.
Together with 192 this is the invariant a bump arena needs: when the ender
returns no pointer into the region is live, so the reset is a single store
of the bump pointer and nothing is ever freed piecemeal
(tests/modes/ok_region.tl's tx_reset). Not applied in the node: the
transaction handler's scratch (hd_w, hd_b, hd_x, ...) is fixed buffers
allocated once and reused, not an arena that a transaction fills and resets,
so there is no region to declare without first redesigning that scratch.

### Uniqueness and the kept loads

At every call of a function with a unique span parameter the argument is
proven disjoint from every other span argument (md_unique_call): distinct
global arrays, a fresh allocation (arena_alloc, mmap, a region's
allocator) against anything else, the caller's own unique parameter
against its other span parameters, or one root with offsets that end
before the other starts (constants, or the split f(p, k, p + k, m)). The
code generator relies on it (md_cse_*, gen.tl gen_call): in such a function
each load64(P) or load64(P + C) inside P's constant span that the body names
twice gets a hidden local; the first load keeps its value there and a later
one reads it back, unless a call, a store to a global, a syscall, call2 or
read, a store that is not provably inside another span parameter's bytes,
a store through P, or a label (a join) came since. Only the noalias fact
makes the stores through the other spans harmless.

tests/modes/ok_unique_mac.tl, a 4-word schoolbook multiply-accumulate into d
written plainly (each word of a and b loaded where it is used): with
@mode(a: unique, b: unique) mac4 is 323 instructions, without (the same
body) 361, -38 (-10.5%); the code is straight-line, so that is also the
count executed per call, and both give the same sums. On the node's own hot
word and field routines (exec/word.tl's w_add_c_s, w_sub_s, w_mul, the
crypto field code) the kept loads find nothing to keep: their authors
already load every word once into a let, which is the transformation the
noalias fact makes safe, and a scan of src-tl for functions that load the
same span word twice around a store found none on a hot path. So no node
function is annotated unique and no production code changes.

### Contention

exec/par_ahead.tl's shared mapping (MAP_SHARED, forked into the TL_PARX
workers) is @mode(contended) var pax_tab. Its word accessors (pax_g_tab,
pax_tld, pax_tst, pax_hld, pax_hst, pax_sld, pax_sst) are @atomic: on x86
each is one aligned 8-byte access, single-copy atomic under TSO, and they
are the audit list for the control page and the headers. The four places
that hand a worker or the committer a slice it owns by partition (a
worker's record region and its senders' slots, written only by the worker
g % n == w; the headers worker 0 groups between the phase-1 barrier and
PAX_SCHED; import.tl's imp_pa_tab and imp_pa_hdr, the committer's view of
published headers) go through pax_own, an @atomic accessor whose declared
uncontended result is that claim. Any other plain load or store through
pax_tab is now 194, and the address flowing anywhere else is 195. The
follower's check0: 8 atomic accessors, 0 violations. Not covered:
import.tl's own loads through imp_pa_hdr (they are behind pax_own's claim),
store/r3.tl's rings and store/v3_rt.tl's record table (their writers are
already units minted by MADV_WIPEONFORK handles, 118).

### zero_alloc

As OxCaml's checker: a per-function summary, composed over the call graph
to a fixed point, strict (any path) or relaxed (paths that do not end in a
call that never returns, as OxCaml's relaxed meaning exempts paths that
raise; never-returning functions come from safety.tl's divergence facts).
tlc check0 lists every offending call of an annotated function, not only
the first. Applied: @zero_alloc(strict) on exec/word.tl's w_add_c_s,
w_sub_s, w_mul, w_divcore_s, w_shl and w_shr_fill (the EVM's word
arithmetic), @zero_alloc on handler_ft.tl's hd_ftg_find, hd_ftg_ring,
hd_ftg_limb (the memoised lookups) and hd_ftp_parse. Found, and left
unannotated: the TIP-20 fast lane's entries (hd_ftf_pre, hd_ftf_post,
hd_ftt_call) are not allocation-free. Every scratch getter allocates on
first use (hd_ftfb, hd_fttb, hd_ftcb, hd_ftb behind hd_map, hd_fp_init,
np_init, np_noncred_init: if g == 0 { g = nd_alloc(..) }), a new state entry
grows the tables (hd_ftf_ent, hd_ftt_ent), a log grows its buffer
(hd_lg_add), and keccak256 (hd_ftk_hh, hd_ftk_seen, hd_ftn_seen_slot)
allocates in its own setup. The first-use allocations happen once per
process; making the lane zero_alloc means moving them to init or to static
arrays and pre-sizing the entry tables.

### Ghosts

@ghost(p) marks parameters and let x = ghost(e) marks lets that exist only
for proofs: @pre, other ghosts, ghost arguments. The code generator erases
them (no register, no frame slot, no argument pushed or passed; a call
evaluates no ghost argument, an inlined call binds none), so ghostliness is
checked where the code generator resolves names: a ghost named in real code
has no place to load from and is 197. Because the argument is not
evaluated, a ghost argument or initializer must be effect-free and total
(pure arithmetic, no call, no load: 197). tests/modes/ok_ghost.tl and
ghost_plain.tl (the same program with the ghosts removed) compile to the
same bytes, inlined calls included (scripts/test.sh checks it). Struct
fields are not done: tl0 has one struct, and node records are pv/fld arrays
typed at their accessors.

### Refinements

type Idx = u64 where self < N declares a refined u64 (to the units pass a
unit, so it does not mix with other units; a plain u64 or literal flows in
when proven). An argument for a parameter of type Idx is proven in range at
every call by safety.tl's interval prover (md_ty_site, from the call's
argument intervals), in every function, checked or @legacy: unlike @pre,
whose unproven sites in unchecked code are only counted, a refinement is a
hard error, because the code generator relies on it. The body assumes it
(sf_md_refine) and gen.tl starts the parameter (and an inlined copy's) with
the bound, so the existing bound marks drop the a[i] check. Applied:
handler_ft.tl's kept-slot index (type FtcIx = u64 where self < HD_FTC_N on
hd_ftc_get, hd_ftc_put, hd_ftc_drop, replacing their @pre) and lane counter
(type FtLane = u64 where self < 4 on hd_ft_count, hd_ft_take).

### Borrows and slices

Partial. A split is proven, not trusted: f(p, k, p + k, m) passes the two
halves of a span to a function whose @mode(a: unique) parameter takes one
of them, and 193 proves [p, p + k) and [p + k, p + k + m) disjoint from the
offsets (tests/modes/ok_unique.tl's split, reject_unique_split.tl). The
parent is frozen while the children live because the children exist only
for the call; there is no borrow that outlives a call, no rejoin operation
and no ghost model of the contents (vox's Slice.current/final). The
parallel workers' slices of the shared buffer (a worker's record region at
PAX_REG0 + w * PAX_WREG) are disjoint across processes, by w, which a
call-site proof cannot see; they stay behind pax_own's audited claim.

### Layouts (skipped)

A void kind: ghosts already have no layout (no register, slot or argument),
which is the use the task names. Session tokens are not zero-size in tl0:
a token is a handle or flag whose 0 means the step failed (127 checks it),
so erasing them would change the protocol's code. Unboxed two-word results
in rax:rdx: tl0c returns one word in rax at every call site, inlined bodies
included (il_call's return slots), and the language has no pair type or
two-value let; adding them touches the parser, both calling conventions
(stack and register arguments), the inliner and the safety walk's return
intervals, which is more than a cheap change, so it is left out.

### Tests

- tests/modes (src-tl/tests/modes.run, scripts/test.sh's drivers group):
  43 reject programs, one per rule and form (190 malformed words, axes,
  unique without a span, once and many, a region naming no function, an
  empty refinement, an unknown ghost; 191 global, memory, return, inferred
  escaping parameter, declared local parameter, a local result from
  elsewhere; 192 read after the ender, in a loop, through a callee, a local
  parameter; 193 same array, overlap, two plain parameters, a wrong split;
  194 load, shared store, contended array; 195 escape to a parameter, a
  shared global, a result; 196 direct, through callees, strict, raw mmap
  syscall, a loop; 197 branch, store, real value, effectful argument,
  loading ghost let; 198 unproven, one past the bound, below the lower
  bound; 156 through an unstaged helper), and 9 ok programs that also run
  to exit 0 (ok_region, ok_contended, ok_unique, ok_unique_mac,
  ok_unique_kept, ok_once, ok_zero_alloc, ok_ghost, ok_refine, and
  ghost_plain); scripts/test.sh also checks that ok_ghost.tl and
  ghost_plain.tl compile to the same bytes.
- tests/gens: 27 of 27 with the stage axis re-hosted.
- tests/modes/fuzz_stage.py: random staged programs against the seed's
  gens.tl stage check (REF): 600 programs (seeds 1 and 2), 458 rejected
  with 156, 0 differences in exit, error or line.
- tests/modes/mutants.py, hand mutants of modes.tl and gen.tl's hooks,
  each built and run against tests/modes, tests/gens, the ghost erasure
  and the stage fuzz: 23 mutants, 22 killed (subsumption always true, the
  escape check and its summaries, the loop and call forms of 192, shared
  stores, contended loads, the disjointness of one root and of two
  parameters, the adjacency bound, both refinement bounds, both ghost purity
  checks, the exit-path rule, the mmap syscall, strict read as relaxed, the
  kept load across a store through the span itself, across a join, across
  a store to a global, the stage join through unstaged calls, the inliner
  evaluating a ghost argument, the clobber at a call). The kept loads'
  mutants first survived because the test's calls were inlined (the hits
  were in bodies nobody called) and because gen_func's rewound first pass
  left a stale bind that made later hits miss; ok_unique_kept.tl now puts
  main first, and md_cse_begin binds a label so every hit is decided on
  the pass that emits it.
- scripts/mutate.sh gains a modes area; its schemata cannot run on a
  checked file yet (a dropped loop step breaks the fuel proof, so every
  build fails at that line), which is why the mutants above are by hand.

### Measured

- The compiler: tlc builds itself to a fixed point with modes.tl (seed
  9564efc4..., 2,038,827 bytes; stage1 == stage2).
- Zero cost where nothing is declared: the integration branch's tree
  (e8af3de) built by the old seed and by this branch's seed gives the same
  bytes: validator (scripts/node-devnet/build-validator.sh) sha256
  a909eb1e..., follower (STATE_FILES=full scripts/node-follow/build.sh)
  34f0803b.... The stage axis's re-hosting changed no gens behaviour.
- With this branch's annotations (par_ahead.tl's contention, the
  refinements and zero_alloc in handler_ft.tl and word.tl) the validator is
  8f849ad2... (same size; code segment 1,643,171 to 1,643,161 instructions,
  conditional jumps to the trap 132,249 to 132,244: five bounds checks gone
  with the refined FtcIx and FtLane parameters) and the follower bb2d9e59...
  (1,463,252 to 1,463,134 instructions, 120,725 to 120,722 trap jumps: the
  refinements and pax_own's slices). The @atomic, @mode, @zero_alloc
  attributes themselves change no code.
- Behaviour with the annotations: tests/node/run.sh (node vectors) 4753
  lines match; tests/node/ft/run.sh (the fast lanes' blocks imported by an
  HD_FT=0 validator, three mixes) all_ok=1 each, and its difffuzz (3 seeds,
  39 blocks, 701 transactions, modes seq, 2, 4, 8, builder, parx2, parx4,
  evprof, ysenders and an HD_FT=0 follower) 0 divergences, so the parallel
  replay through pax_own and the refined lane indexes agree with the
  sequential path.
- scripts/test.sh on the Hand (BUILD_JOBS=2): GROUP=drivers 1,278 passed,
  0 failed (tests/modes, tests/gens, safety, units, tlc and the rest);
  GROUP=core 303 passed, 0 failed (bootstrap, the build lists, the meter
  at 53.7% checked, the tl0 programs) before the job hit the Hand's
  two-hour limit in the DST mutants. scripts/scorecard.sh --check is ok
  (proven lines 22,424 to 24,361 with the checked modes.tl, hand-written
  lines 39,537 to 39,521; docs/scorecard.txt tightened to both).
- Kept loads (uniqueness): tests/modes/ok_unique_mac.tl's 4-word
  multiply-accumulate, 361 to 323 instructions per call (-10.5%), straight
  line; tests/modes/ok_unique.tl's addto 112 to 108. No node function is
  annotated unique (see Uniqueness), so no production code changes and no
  box run was made.
