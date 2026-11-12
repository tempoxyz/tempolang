# Two-state specs: ensures and modifies

The checker proves that each operation keeps the declared invariants. Those
are single-state facts: linear conditions over scalars and sum(map) ==
scalar. They say nothing about how an operation relates its pre-state to its
post-state, so a ledger can keep every invariant and still do the wrong thing.
Three TIP-20 mutations of examples/tip20_core.tl show the gap (the allowance
blind spot); each keeps supply conserved and was accepted:

1. transfer_from decrements only an infinite allowance (`!= max_u256` flipped
   to `== max_u256`): a finite allowance is never spent.
2. approve writes the reverse pair (`allowance[spender][owner] = amount`).
3. transfer_from credits the sender back (`balance[from] += amount` instead
   of `balance[to]`): the transfer is a no-op that still reports success.

Per-operation `ensures` and `modifies` clauses close all three. They are
specs, not code: the interpreter and the x86-64 backend ignore them, and a
program's machine code is identical with or without them.

## Syntax

Clauses sit between an operation's parameter list and its body, in any order
and number:

    op transfer_from(spender: address, from: address, to: address, amount: u256)
        modifies allowance[from][spender], balance[from], balance[to];
        ensures allowance[from][spender] == old(allowance[from][spender]) - amount
            when old(allowance[from][spender]) != max_u256;
        ensures allowance[from][spender] == max_u256
            when old(allowance[from][spender]) == max_u256;
        ensures balance[from] == old(balance[from]) - amount when from != to;
        ensures balance[to] == old(balance[to]) + amount when from != to;
        ensures balance[from] == old(balance[from]) when from == to;
    {
        ...
    }

    clause := "modifies" loc ("," loc)* ";"
            | "ensures" cond ["when" cond] ";"
    loc    := state | map "[" key "]" ["[" key "]"]

- `cond` is the language's usual conjunction of atoms: comparisons of
  expressions, or `==` / `!=` between address parameters.
- In a clause, a state read means its post-state value; `old(e)` reads `e` in
  the pre-state. Parameters are the same in both. Lets are not in scope (the
  clauses come before the body).
- `ensures G when H` means H implies G. A disjunction `A || B` is written
  `B when not-A`, which keeps every clause a conjunction.
- `modifies` lists the locations the operation may change: a scalar, one map
  entry keyed by address parameters, or a bare map name for any entry of it.
  Without a `modifies` clause no frame is checked (existing programs keep
  their meaning).
- `modifies`, `ensures` and `old` are reserved words; `when` is a word only
  after an ensures condition.

## Semantics

A clause holds when, for every pre-state that satisfies the invariants and
every argument tuple on which the operation succeeds, the guard implies the
goal over the pre- and post-state. Reverting paths have no post-state and
owe nothing. Expressions are read as mathematical integers, like invariants:
`old(a) - amount` is never wrapped or clamped.

`modifies L` holds when every cell outside L has the same value after a
successful run as before. A write that provably stores the old value (say
`x += 0`) is not a change.

## How the checker proves them

The checker already runs each operation symbolically, for each alias case of
its address parameters (a set partition: same class, same address) and each
path through its branches. On a path, every pre-state cell it touches is a
symbolic atom in [0, max_u256], and every post-state cell is a linear form
over atoms: the pre-state value plus the path's deltas. The path's facts are
its requires and branch conditions, the invariants on the pre-state and the
conservation bounds.

At the end of every success path, after the invariants:

1. **ensures.** `old(cell)` is the cell's atom and `cell` its post-state
   form; untouched cells get a fresh atom, which is both. Address atoms
   decide statically in the alias case: a false guard makes the clause
   vacuous there, a false goal fails it. The guard's comparisons become extra
   facts, and the goal's comparisons become obligations `form >= 0` for the
   existing Fourier-Motzkin prover. `!=` is not linear, so the path's `!=`
   conditions (`if a != max_u256` on the then branch) and the guard's are split
   into `<` or `>` (at most 6 splits, 64 cases); a case whose facts are
   contradictory is skipped, and every other case must prove the goal. A goal
   `l != r` is proved by proving `l < r` or `l > r`.
2. **modifies.** Every state scalar and every touched map entry outside the
   listed locations, matched under the alias case, must have post == pre.

An unproven clause is `error[ensures]` (or `error[modifies]`) with the
operation, the clause, the alias case and the path, like other checker
diagnostics. The prover is unchanged and stays sound: it gives up (rejects)
rather than guess. The split of `!=` is used only by ensures proofs, so the
checker's counts and verdicts for programs without clauses do not change.

## What each closes

| Blind spot | Clause that rejects it | Where |
| --- | --- | --- |
| 1. decrements only an infinite allowance | `allowance == max_u256 when old(allowance) == max_u256` | the infinite path: `max - amount != max` |
| 2. approve writes the reverse pair | `ensures allowance[owner][spender] == amount` (or `modifies allowance[owner][spender]` alone) | alias case owner != spender |
| 3. credits the sender back | `balance[from] == old(balance[from]) - amount when from != to` | alias case from != to |

tests/ensures.rs holds tip20_core.tl with clauses on every operation
(accepted), the three mutations (each rejected with error[ensures]), unit
cases for aliasing and the infinite-allowance path, and a random run through
the interpreter that evaluates every clause on real pre- and post-states, so
the clauses are observed to hold where they are proved and observed to break
under each mutation.

## Limits and next steps

- Clauses are per operation; there is no two-state invariant shared by all
  operations (an `ensures` on each is the workaround).
- No quantifiers: a frame over "every other entry" is `modifies`, not an
  ensures clause. Map entries are only those keyed by parameters.
- The native backend does not check clauses at run time; the differential
  fuzzers could evaluate them on each step, as tests/ensures.rs does for the
  interpreter.
