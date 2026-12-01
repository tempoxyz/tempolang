/-
  TIP-20 supply and allowances, for every op of examples/tip20.tl (the
  parser bridge's AST Ledger.Specs.tip20, bound to the source by its
  sha256), on every argument and from every state.

  - Supply: only mint, burn, their memo variants, burn_blocked and burn_at
    write total_supply (tip20_supply_writers), and each moves it by exactly
    its amount (tip20_supply_exact); a mint stays within the supply cap
    (tip20_mint_within_cap). With Invariants.tip20_supply_conservation
    (sum(balance) and total_supply move together) and tip20_supply_cap
    (total_supply <= supply_cap is kept) this is TIP-20 supply conservation
    per op.
  - Balances: only the transfers, mints, burns and claim_rewards write a
    balance (tip20_balance_writers).
  - Allowances: allowance[a][b] changes only when a sets it (approve, or a
    permit for owner a, to the op's amount) or when b spends it through
    transfer_from or transfer_from_with_memo with from = a, and then it
    falls by exactly the amount, never from u256::MAX
    (tip20_allowance_changes). So an infinite allowance stays infinite until
    its owner resets it (tip20_infinite_allowance), and no one but the
    owner raises an allowance (tip20_allowance_raise_owner).
-/
import Invariants.Tip20.Ops

open Ledger Ledger.Specs

namespace Invariants.Tip20

/-- The ops that write total_supply. -/
def supplyOps : List String := ["mint", "mint_with_memo", "burn", "burn_with_memo", "burn_blocked", "burn_at"]

/-- The ops that write a balance. -/
def balanceOps : List String :=
  ["transfer", "transfer_with_memo", "transfer_from", "transfer_from_with_memo", "mint", "mint_with_memo", "burn",
    "burn_with_memo", "burn_blocked", "burn_at", "claim_rewards"]

/-- Only mint, mint_with_memo, burn, burn_with_memo, burn_blocked and
burn_at write total_supply. -/
theorem tip20_supply_writers : ∀ o ∈ tip20.ops, o.name ∉ supplyOps →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20 o args arrs s).get (2, a, b) = s.get (2, a, b) :=
  writers_sound tip20 2 _ (by decide +kernel)

/-- Only the transfers, the mints, the burns and claim_rewards write a balance. -/
theorem tip20_balance_writers : ∀ o ∈ tip20.ops, o.name ∉ balanceOps →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20 o args arrs s).get (0, a, b) = s.get (0, a, b) :=
  writers_sound tip20 0 _ (by decide +kernel)

/-- What a completed op named n does to total_supply t: a mint adds its
amount, a burn takes its amount off, every other op leaves it. -/
def supplyAfter (n : String) (args : Nat → Nat) (t : Nat) : Nat :=
  if n = "mint" ∨ n = "mint_with_memo" then t + args 2
  else if n = "burn" ∨ n = "burn_with_memo" then t - args 1
  else if n = "burn_blocked" ∨ n = "burn_at" then t - args 2
  else t

/-- An op of tip20.tl named n, when n is one of them. -/
theorem tip20_has (n : String) (h : tip20.ops.any (·.name == n) = true) : ∃ o ∈ tip20.ops, o.name = n := by
  obtain ⟨o, ho, he⟩ := List.any_eq_true.mp h
  exact ⟨o, ho, by simpa using he⟩

/-- Ops that run alike step alike. -/
theorem step_of_run {o o' : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    (h : runOp tip20 o args arrs s = runOp tip20 o' args arrs s) : step tip20 o args arrs s = step tip20 o' args arrs s := by
  unfold step; rw [h]

/-- TIP-20 supply, per op: every op of tip20.tl leaves total_supply at
exactly supplyAfter of its name when it completes, and unchanged when it
reverts or faults. -/
theorem tip20_supply_exact : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    (step tip20 o args arrs s).get (2, 0, 0) =
      if (runOp tip20 o args arrs s).1 = .ok then supplyAfter o.name args (s.get (2, 0, 0)) else s.get (2, 0, 0) := by
  intro o ho args arrs s
  by_cases hok : (runOp tip20 o args arrs s).1 = .ok
  · simp only [hok, ↓reduceIte]
    by_cases hm : o.name ∈ supplyOps
    · simp only [supplyOps, List.mem_cons, List.not_mem_nil, or_false] at hm
      rcases hm with hn | hn | hn | hn | hn | hn
      · rw [(tip20_mint o ho hn args arrs s).2 hok]; simp [Store.get_set, supplyAfter, hn]
      · obtain ⟨o', ho', hn'⟩ := tip20_has "mint" (by decide +kernel)
        have hr := tip20_mint_with_memo o ho hn o' ho' hn' args arrs s
        rw [step_of_run hr, (tip20_mint o' ho' hn' args arrs s).2 (hr ▸ hok)]
        simp [Store.get_set, supplyAfter, hn]
      · rw [(tip20_burn o ho hn args arrs s).2 hok]; simp [Store.get_set, supplyAfter, hn]
      · obtain ⟨o', ho', hn'⟩ := tip20_has "burn" (by decide +kernel)
        have hr := tip20_burn_with_memo o ho hn o' ho' hn' args arrs s
        rw [step_of_run hr, (tip20_burn o' ho' hn' args arrs s).2 (hr ▸ hok)]
        simp [Store.get_set, supplyAfter, hn]
      · rw [(tip20_burn_blocked o ho hn args arrs s).2 hok]; simp [Store.get_set, supplyAfter, hn]
      · rw [(tip20_burn_at o ho hn args arrs s).2 hok]; simp [Store.get_set, supplyAfter, hn]
    · rw [tip20_supply_writers o ho hm args arrs s 0 0]
      simp only [supplyOps, List.mem_cons, List.not_mem_nil, or_false, not_or] at hm
      simp [supplyAfter, hm]
  · simp only [hok, ↓reduceIte]
    rw [step_of_stop tip20 o args arrs s hok]

/-- A mint (or mint_with_memo) that completes leaves total_supply within
the supply cap, and credits exactly its amount to its recipient. -/
theorem tip20_mint_within_cap : ∀ o ∈ tip20.ops, o.name = "mint" ∨ o.name = "mint_with_memo" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), (runOp tip20 o args arrs s).1 = .ok →
      (step tip20 o args arrs s).get (2, 0, 0) = s.get (2, 0, 0) + args 2 ∧
      (step tip20 o args arrs s).get (2, 0, 0) ≤ s.get (3, 0, 0) ∧
      (step tip20 o args arrs s).get (0, args 1, 0) = s.get (0, args 1, 0) + args 2 := by
  intro o ho hn args arrs s hok
  obtain ⟨o', ho', hn'⟩ := tip20_has "mint" (by decide +kernel)
  have hr : runOp tip20 o args arrs s = runOp tip20 o' args arrs s := by
    rcases hn with hn | hn
    · obtain rfl : o = o' := Option.some.inj ((tip20_op ho hn).symm.trans (tip20_op ho' hn'))
      rfl
    · exact tip20_mint_with_memo o ho hn o' ho' hn' args arrs s
  have hok' : (runOp tip20 o' args arrs s).1 = .ok := hr ▸ hok
  have hc := (tip20_mint o' ho' hn' args arrs s).1.mp hok'
  rw [step_of_run hr, (tip20_mint o' ho' hn' args arrs s).2 hok']
  simp only [Store.get_set]
  simp
  omega

/-- TIP-20 allowances: allowance[a][b] changes only (1) when a sets it,
by approve or by a permit for owner a, to the op's amount, or (2) when b
spends it, by transfer_from or transfer_from_with_memo from a, and then it
was not u256::MAX, it held at least the amount, and it falls by exactly
the amount. -/
theorem tip20_allowance_changes : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    (step tip20 o args arrs s).get (1, a, b) ≠ s.get (1, a, b) →
      ((o.name = "approve" ∨ o.name = "permit") ∧ args 0 = a ∧ args 1 = b ∧
        (step tip20 o args arrs s).get (1, a, b) = args 2) ∨
      ((o.name = "transfer_from" ∨ o.name = "transfer_from_with_memo") ∧ args 1 = a ∧ args 0 = b ∧
        s.get (1, a, b) ≠ MAX_U256 ∧ args 3 ≤ s.get (1, a, b) ∧
        (step tip20 o args arrs s).get (1, a, b) = s.get (1, a, b) - args 3) := by
  intro o ho args arrs s a b hne
  have hok : (runOp tip20 o args arrs s).1 = .ok := runOp_ok_of_ne tip20 o args arrs s (by
    intro he; rw [he] at hne; exact hne rfl)
  by_cases hw : o.name ∈ ["transfer_from", "transfer_from_with_memo", "approve", "permit"]
  · simp only [List.mem_cons, List.not_mem_nil, or_false] at hw
    -- transfer_from and its memo variant step as transfer_from
    have tf : ∀ o' ∈ tip20.ops, o'.name = "transfer_from" → runOp tip20 o args arrs s = runOp tip20 o' args arrs s →
        s.get (1, a, b) ≠ MAX_U256 ∧ args 1 = a ∧ args 0 = b ∧ args 3 ≤ s.get (1, a, b) ∧
          (step tip20 o args arrs s).get (1, a, b) = s.get (1, a, b) - args 3 := by
      intro o' ho' hn' hr
      have hok' : (runOp tip20 o' args arrs s).1 = .ok := hr ▸ hok
      have hc := (tip20_transfer_from o' ho' hn' args arrs s).1.mp hok'
      have hs := (tip20_transfer_from o' ho' hn' args arrs s).2 hok'
      rw [step_of_run hr, hs] at hne ⊢
      by_cases hm : s.get (1, args 1, args 0) = MAX_U256
      · simp only [hm, ite_true, Store.get_set] at hne
        simp at hne
      · simp only [hm, ite_false, Store.get_set] at hne ⊢
        by_cases hab : a = args 1 ∧ b = args 0
        · obtain ⟨rfl, rfl⟩ := hab
          simp_all
        · simp_all
    rcases hw with hn | hn | hn | hn
    · obtain ⟨h1, h2, h3, h4, h5⟩ := tf o ho hn rfl
      exact Or.inr ⟨Or.inl hn, h2, h3, h1, h4, h5⟩
    · obtain ⟨o', ho', hn'⟩ := tip20_has "transfer_from" (by decide +kernel)
      obtain ⟨h1, h2, h3, h4, h5⟩ := tf o' ho' hn' (tip20_transfer_from_with_memo o ho hn o' ho' hn' args arrs s)
      exact Or.inr ⟨Or.inr hn, h2, h3, h1, h4, h5⟩
    · have hs := (tip20_approve o ho hn args arrs s).2
      rw [hs] at hne ⊢
      simp only [Store.get_set] at hne ⊢
      by_cases hab : a = args 0 ∧ b = args 1
      · obtain ⟨rfl, rfl⟩ := hab
        simp [hn]
      · simp_all
    · have hs := (tip20_permit o ho hn args arrs s).2 hok
      rw [hs] at hne ⊢
      simp only [Store.get_set] at hne ⊢
      by_cases hab : a = args 0 ∧ b = args 1
      · obtain ⟨rfl, rfl⟩ := hab
        simp [hn]
      · simp_all
  · exact absurd (tip20_allowance_writers o ho hw args arrs s a b) hne

/-- No one but its owner raises an allowance: an op that raises
allowance[a][b] is an approve or a permit for owner a. -/
theorem tip20_allowance_raise_owner : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    s.get (1, a, b) < (step tip20 o args arrs s).get (1, a, b) →
      (o.name = "approve" ∨ o.name = "permit") ∧ args 0 = a := by
  intro o ho args arrs s a b hlt
  rcases tip20_allowance_changes o ho args arrs s a b (Nat.ne_of_gt hlt) with ⟨h1, h2, -⟩ | ⟨-, -, -, -, -, h⟩
  · exact ⟨h1, h2⟩
  · omega

/-- An infinite (u256::MAX) allowance is never spent: it changes only when
its owner sets it, by approve or a permit. -/
theorem tip20_infinite_allowance : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    s.get (1, a, b) = MAX_U256 → (step tip20 o args arrs s).get (1, a, b) ≠ MAX_U256 →
      (o.name = "approve" ∨ o.name = "permit") ∧ args 0 = a := by
  intro o ho args arrs s a b hm hne
  rcases tip20_allowance_changes o ho args arrs s a b (by rw [hm]; exact hne) with ⟨h1, h2, -⟩ | ⟨-, -, -, h, -⟩
  · exact ⟨h1, h2⟩
  · exact absurd hm h

end Invariants.Tip20
