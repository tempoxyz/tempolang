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
  everything else read-only during the op. A memory-protection property for free,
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
