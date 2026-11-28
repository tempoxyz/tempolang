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
