/-
  TEMPO-FEE5 and TEMPO-FEE5-STEP per token, and TEMPO-AMM14 per pool
  (without the MIN_LIQUIDITY margin, which fees.tl cannot state: it keys LP
  state by a caller-computed pool id with no tie to the pair), over the Lean
  semantics of examples/fees.tl (Ledger.Specs.fees, bound by sha256 as in
  lean/Invariants/fees.lean). The per-key forms are decided by the keyed
  checker (Invariants/Fees/KeyLin.lean); every theorem holds for every op,
  on every argument, and for every token or pool at once.

  fees.tl's own invariants sum over all tokens (solvent, moves) and pools
  (lp): Invariants.fees_solvent and friends. Here each holds per key, as
  crates/invariants checks it (fee_amm/checks.rs FEE_CUSTODY, CUSTODY_STEP,
  LP_SUPPLY).

  Cells: fees.tl's map1 states (fm_balance) use key 1 = 0 in every read and
  write, so Store.keySum of one at token t is the cell fm_balance[t] in any
  state reachable from the empty store; the theorems hold from every state.
-/
import Invariants.Fees.KeyLin
import Ledger.Kept
import Ledger.Specs.fees

open Ledger Ledger.Specs

namespace Invariants.Fees

/-- fees.tl's FEE_MANAGER address. -/
def FEE_MANAGER : Nat := 0xfeec000000000000000000000000000000000000

/-- The state indices the statements below use. -/
theorem fees_states :
    fees.stateIdx "collected_fees" = 2 ∧ fees.stateIdx "reserve_user" = 3 ∧
    fees.stateIdx "reserve_validator" = 4 ∧ fees.stateIdx "lp_supply" = 5 ∧
    fees.stateIdx "lp_balance" = 6 ∧ fees.stateIdx "balance" = 10 ∧
    fees.stateIdx "fm_balance" = 11 ∧ fees.stateIdx "fee_escrow" = 12 ∧
    fees.stateIdx "is_fee_manager" = 24 := by decide +kernel

/-- The fee manager's obligations in token t: pool reserves in t (the user
token's reserve of pools whose user token is t, the validator reserve of
pools whose validator token is t), fees collected in t for any validator,
and fees escrowed in t between collect_fee_pre_tx and collect_fee_post_tx. -/
def owed (s : Store) (t : Nat) : Nat :=
  s.keySum ⟨3, 0, none⟩ t + s.keySum ⟨4, 1, none⟩ t + s.keySum ⟨2, 1, none⟩ t + s.keySum ⟨12, 0, none⟩ t

/-- The same without the escrow: what crates/invariants counts between
transactions (reserves and collected fees). -/
def owedR (s : Store) (t : Nat) : Nat :=
  s.keySum ⟨3, 0, none⟩ t + s.keySum ⟨4, 1, none⟩ t + s.keySum ⟨2, 1, none⟩ t

/-- fm_balance[t]: the fee manager's holdings of t that back its obligations. -/
def backing (s : Store) (t : Nat) : Nat := s.keySum ⟨11, 0, none⟩ t

/-- balance[t][FEE_MANAGER]: its surplus (an obligation's backing once a
transfer from the fee manager to itself paid it off). -/
def surplus (s : Store) (t : Nat) : Nat := s.keySum ⟨10, 0, some FEE_MANAGER⟩ t

/-- Every holder's balance of t, the fee manager's surplus included. -/
def held (s : Store) (t : Nat) : Nat := s.keySum ⟨10, 0, none⟩ t

def solventK : KLin := [(1, ⟨3, 0, none⟩), (1, ⟨4, 1, none⟩), (1, ⟨2, 1, none⟩), (1, ⟨12, 0, none⟩), (-1, ⟨11, 0, none⟩)]
def movesK : KLin := [(1, ⟨10, 0, none⟩), (1, ⟨11, 0, none⟩)]
def lpK : KLin := [(1, ⟨6, 0, none⟩), (-1, ⟨5, 0, none⟩)]
def surplusK : KLin := [(1, ⟨10, 0, some FEE_MANAGER⟩)]

theorem solventK_val (s : Store) (t : Nat) : klinVal s t solventK = (owed s t : Int) - backing s t := by
  simp only [klinVal, solventK, owed, backing]; omega

theorem movesK_val (s : Store) (t : Nat) : klinVal s t movesK = (held s t : Int) + backing s t := by
  simp only [klinVal, movesK, held, backing]; omega

theorem lpK_val (s : Store) (p : Nat) :
    klinVal s p lpK = (s.keySum ⟨6, 0, none⟩ p : Int) - s.keySum ⟨5, 0, none⟩ p := by
  simp only [klinVal, lpK]; omega

theorem surplusK_val (s : Store) (t : Nat) : klinVal s t surplusK = (surplus s t : Int) := by
  simp only [klinVal, surplusK, surplus]; omega

/-- TEMPO-FEE5-STEP, exact, per token: every op changes the fee manager's
backing in each token t by exactly the change of its obligations in t,
from every state (escrow counted). The summed form is
Invariants.fees_escrow_conservation. -/
theorem fees_escrow_conservation_per_token :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (t : Nat),
      (owed (step fees o args arrs s) t : Int) - backing (step fees o args arrs s) t = owed s t - backing s t := by
  intro o ho args arrs s t
  have h := kept_klin fees solventK .eq none (by decide +kernel) o ho args arrs s (exOk_none _) t
  simp only [KMode.rel, solventK_val] at h; omega

/-- TEMPO-FEE5 per token, as an equality: from a state where, in every
token, the fee manager's backing equals its obligations, every op keeps it
so. -/
theorem fees_solvent_per_token : Kept fees (fun s => ∀ t, owed s t = backing s t) := by
  intro o ho args arrs s hs t
  have := fees_escrow_conservation_per_token o ho args arrs s t
  have := hs t
  omega

/-- TEMPO-FEE5 as crates/invariants states it, per token: the fee manager's
balanceOf (backing plus surplus) covers its pool reserves and collected
fees, in every state where solvent holds per token. -/
theorem fees_custody (s : Store) (hs : ∀ t, owed s t = backing s t) (t : Nat) :
    owedR s t ≤ backing s t + surplus s t := by
  have := hs t; simp only [owed, owedR] at *; omega

/-- No op mints or burns any token: per token, the holders' balances plus the
fee manager's backing never change, from every state. -/
theorem fees_moves_per_token :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (t : Nat),
      held (step fees o args arrs s) t + backing (step fees o args arrs s) t = held s t + backing s t := by
  intro o ho args arrs s t
  have h := kept_klin fees movesK .eq none (by decide +kernel) o ho args arrs s (exOk_none _) t
  simp only [KMode.rel, movesK_val] at h; omega

/-- TEMPO-AMM14 per pool, without the MIN_LIQUIDITY margin: no op raises
Σ_h lp_balance[p][h] - lp_supply[p], for any pool p, from any state; so
LP tokens held never exceed a pool's supply. -/
theorem fees_lp_per_pool :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (p : Nat),
      ((step fees o args arrs s).keySum ⟨6, 0, none⟩ p : Int) - (step fees o args arrs s).keySum ⟨5, 0, none⟩ p ≤
        (s.keySum ⟨6, 0, none⟩ p : Int) - s.keySum ⟨5, 0, none⟩ p := by
  intro o ho args arrs s p
  have h := kept_klin fees lpK .le none (by decide +kernel) o ho args arrs s (exOk_none _) p
  simp only [KMode.rel, lpK_val] at h; omega

theorem fees_lp_per_pool_kept :
    Kept fees (fun s => ∀ p, s.keySum ⟨6, 0, none⟩ p ≤ s.keySum ⟨5, 0, none⟩ p) := by
  intro o ho args arrs s hs p
  have := fees_lp_per_pool o ho args arrs s p
  have := hs p
  omega

/-- is_fee_manager is an extern no op writes. -/
theorem fees_is_fee_manager_cells :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step fees o args arrs s).get (24, a, b) = s.get (24, a, b) :=
  kept_cells fees 24 (by decide +kernel) (by decide +kernel)

/-- Nothing spends the surplus: when the driver's is_fee_manager flag holds
at FEE_MANAGER (it is supplied exactly: a == FEE_MANAGER), no op lowers
balance[t][FEE_MANAGER] for any token t. Every op that debits a payer
first requires !is_fee_manager[payer] (fees.tl's caller contract), so a
payer is never the fee manager. Without the premise it fails: mint,
rebalance_swap and collect_fee_pre_tx would debit it. -/
theorem fees_surplus_mono :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (24, FEE_MANAGER, 0) ≠ 0 → ∀ t, surplus s t ≤ surplus (step fees o args arrs s) t := by
  intro o ho args arrs s hfm t
  have hex : ExOk (some (24, [FEE_MANAGER])) (step fees o args arrs s) := by
    intro e fs h f hf
    simp only [Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    simp only [List.mem_singleton] at hf; subst hf
    rw [fees_is_fee_manager_cells o ho args arrs s]; exact hfm
  have h := kept_klin fees surplusK .ge (some (24, [FEE_MANAGER])) (by decide +kernel) o ho args arrs s hex t
  simp only [KMode.rel, surplusK_val] at h; omega

/-- TEMPO-FEE5-STEP per token (crates/invariants: held_after + owed_before
>= held_before + owed_after, held = balanceOf(fee manager)), with the
escrow counted as owed: under the is_fee_manager premise, for every op and
token t, the fee manager's holdings never fall by more than its
obligations fall. -/
theorem fees_custody_step :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (24, FEE_MANAGER, 0) ≠ 0 → ∀ t,
        backing s t + surplus s t + owed (step fees o args arrs s) t ≤
          backing (step fees o args arrs s) t + surplus (step fees o args arrs s) t + owed s t := by
  intro o ho args arrs s hfm t
  have h1 := fees_escrow_conservation_per_token o ho args arrs s t
  have h2 := fees_surplus_mono o ho args arrs s hfm t
  omega

/-- The same in crates/invariants' exact terms (reserves and collected fees,
no escrow), for every op that leaves the token's escrow as it was: every
op but the pre_tx / post_tx hooks, and the pair of them over a
transaction, where the handler refunds and spends the whole escrow. -/
theorem fees_custody_step_rust :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (24, FEE_MANAGER, 0) ≠ 0 → ∀ t,
        (step fees o args arrs s).keySum ⟨12, 0, none⟩ t = s.keySum ⟨12, 0, none⟩ t →
        backing s t + surplus s t + owedR (step fees o args arrs s) t ≤
          backing (step fees o args arrs s) t + surplus (step fees o args arrs s) t + owedR s t := by
  intro o ho args arrs s hfm t he
  have := fees_custody_step o ho args arrs s hfm t
  simp only [owed, owedR] at *; omega

end Invariants.Fees
