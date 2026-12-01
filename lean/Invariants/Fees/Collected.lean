/-
  Collected fees, over the Lean semantics of examples/fees.tl:

  - only distribute_fees lowers a validator's collected fees in a token
    (collect_fee_post_tx credits them with +=; no other op writes them),
    and distribute_fees never raises them (it sets the cell to 0);
  - in every state where solvent holds per token (Fees/Custody.lean), each
    collected_fees[v][t], and their sum over validators, is at most the
    fee manager's backing in t;
  - so distribute_fees' balance check (collected_fees[validator][token] <=
    fm_balance[token], InsufficientBalance) never fails in a state where
    solvent holds per token and fm_balance has no cell off its map1 key 0,
    and both conditions are kept by every op: the claim fees.tl's header
    makes ("no such check can fail in any state reachable from genesis").
-/
import Invariants.Fees.Custody

open Ledger Ledger.Specs

namespace Ledger

/-- A write to state v either subtracts or sets the literal 0. -/
def zeroTest (v : Nat) : WriteTest := fun st _ _ aop e => st != v || aop == .sub || (aop == .set && e == .lit 0)

theorem zero_assign (v : Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', zeroTest v st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (antiRel v).R c c' := by
  intro st k0 k1 aop e c c' hp h a' b'
  obtain ⟨x, a, b, nv, hx, _, _, hnv, _, rfl⟩ := assignStep_ok h
  simp only [Store.get_set]
  split
  · rename_i he
    cases he
    simp only [zeroTest, bne_self_eq_false, Bool.false_or, Bool.or_eq_true, Bool.and_eq_true, beq_iff_eq] at hp
    rcases hp with rfl | ⟨rfl, rfl⟩
    · simp only [AOp.apply] at hnv
      split at hnv
      · simp only [Except.ok.injEq] at hnv; omega
      · cases hnv
    · simp only [Ctx.eval, evalE, Except.ok.injEq] at hx
      simp only [AOp.apply, Except.ok.injEq] at hnv
      omega
  · exact Nat.le_refl _

theorem zero_step (sp : Spec) (o : Op) (v : Nat) (hok : okB (zeroTest v) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) :
    (step sp o args arrs s).get (v, a, b) ≤ s.get (v, a, b) :=
  rel_step (antiRel v) (fun s s' => ∀ a b, s'.get (v, a, b) ≤ s.get (v, a, b))
    (fun _ _ h => h) (fun _ _ _ => Nat.le_refl _) sp o (zeroTest v) (zero_assign v sp.u128) hok args arrs s a b

/-- The cells of state v whose second key is not 0 never change. -/
def offRel (v : Nat) : StepRel where
  R c c' := ∀ a b, b ≠ 0 → c'.store.get (v, a, b) = c.store.get (v, a, b)
  refl _ := by intros; rfl
  trans h1 h2 := by intro a b hb; rw [h2 a b hb, h1 a b hb]
  locs _ _ _ := by intros; rfl
  args _ _ _ := by intros; rfl

/-- Every write to state v has the literal 0 as its second key (a map1). -/
def offTest (v : Nat) : WriteTest := fun st _ k1 _ _ => st != v || k1 == .lit 0

theorem off_assign (v : Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', offTest v st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (offRel v).R c c' := by
  intro st k0 k1 aop e c c' hp h a' b' hb'
  obtain ⟨x, a, b, nv, _, _, hb, _, _, rfl⟩ := assignStep_ok h
  simp only [Store.get_set]
  split
  · rename_i he
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl⟩ := he
    simp only [offTest, bne_self_eq_false, Bool.false_or, beq_iff_eq] at hp
    subst hp
    simp only [Ctx.eval, evalE, Except.ok.injEq] at hb
    omega
  · rfl

theorem off_step (sp : Spec) (o : Op) (v : Nat) (hok : okB (offTest v) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) (hb : b ≠ 0) :
    (step sp o args arrs s).get (v, a, b) = s.get (v, a, b) :=
  rel_step (offRel v) (fun s s' => ∀ a b, b ≠ 0 → s'.get (v, a, b) = s.get (v, a, b))
    (fun _ _ h => h) (fun _ _ _ _ => rfl) sp o (offTest v) (off_assign v sp.u128) hok args arrs s a b hb

/-- A cell a sum selects is at most the sum. -/
theorem get_le_sumP (s : Store) (p : Cell → Bool) (c : Cell) (hc : p c = true) : s.get c ≤ sumP p s.cells := by
  have := sumP_eraseC p c s.cells s.nodup
  simp only [hc, ite_true] at this
  simp only [Store.get]; omega

theorem lookupC_of_keyFree (c : Cell) : ∀ (l : List (Cell × Nat)), keyFree c l → lookupC c l = 0
  | [], _ => rfl
  | (d, _) :: t, h => by
    simp only [keyFree] at h
    simp only [lookupC, if_neg h.1]
    exact lookupC_of_keyFree c t h.2

/-- A sum whose every selected cell is 0 is 0. -/
theorem sumP_zero (p : Cell → Bool) :
    ∀ (l : List (Cell × Nat)), NodupK l → (∀ d, p d = true → lookupC d l = 0) → sumP p l = 0
  | [], _, _ => rfl
  | (d, w) :: t, hl, h0 => by
    simp only [NodupK] at hl
    have ht : ∀ e, p e = true → lookupC e t = 0 := by
      intro e he
      by_cases hed : d = e
      · subst hed; exact lookupC_of_keyFree d t hl.1
      · have := h0 e he; simp only [lookupC, if_neg hed] at this; exact this
    have hw : (if p d = true then w else 0) = 0 := by
      split
      · rename_i hpd; have := h0 d hpd; simp only [lookupC, ite_true] at this; exact this
      · rfl
    simp only [sumP, hw, sumP_zero p t hl.2 ht]

/-- With every other cell of the sum 0, the sum is that cell. -/
theorem sumP_eq_get (p : Cell → Bool) (c : Cell) :
    ∀ (l : List (Cell × Nat)), NodupK l → p c = true → (∀ d, p d = true → d ≠ c → lookupC d l = 0) →
      sumP p l = lookupC c l
  | [], _, _, _ => rfl
  | (d, w) :: t, hl, hc, h0 => by
    simp only [NodupK] at hl
    by_cases hdc : d = c
    · subst hdc
      have ht : ∀ e, p e = true → lookupC e t = 0 := by
        intro e he
        by_cases hed : d = e
        · subst hed; exact lookupC_of_keyFree d t hl.1
        · have := h0 e he (Ne.symm hed); simp only [lookupC, if_neg hed] at this; exact this
      simp only [sumP, lookupC, ite_true, hc, sumP_zero p t hl.2 ht, Nat.add_zero]
    · have ht : ∀ e, p e = true → e ≠ c → lookupC e t = 0 := by
        intro e he hne
        by_cases hed : d = e
        · subst hed; exact lookupC_of_keyFree d t hl.1
        · have := h0 e he hne; simp only [lookupC, if_neg hed] at this; exact this
      have hw : (if p d = true then w else 0) = 0 := by
        split
        · rename_i hpd; have := h0 d hpd hdc; simp only [lookupC, ite_true] at this; exact this
        · rfl
      simp only [sumP, lookupC, if_neg hdc, hw, sumP_eq_get p c t hl.2 hc ht, Nat.zero_add]

end Ledger

namespace Invariants.Fees

/-- distribute_fees is the only op that lowers any collected_fees[v][t]: every other op only adds to it. -/
theorem fees_collected_mono :
    ∀ o ∈ fees.ops, o.name ≠ "distribute_fees" →
      ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (v t : Nat),
        s.get (2, v, t) ≤ (step fees o args arrs s).get (2, v, t) := by
  have h : fees.ops.all (fun o => o.name == "distribute_fees" || okB (monoTest 2) o.body) = true := by
    decide +kernel
  intro o ho hn args arrs s v t
  have := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true, beq_iff_eq, hn, false_or] at this
  exact mono_step fees o 2 this args arrs s v t

/-- distribute_fees never raises collected fees (it pays a validator's whole balance and sets it to 0). -/
theorem fees_distribute_collected_anti :
    ∀ o ∈ fees.ops, o.name = "distribute_fees" →
      ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (v t : Nat),
        (step fees o args arrs s).get (2, v, t) ≤ s.get (2, v, t) := by
  have h : fees.ops.all (fun o => o.name != "distribute_fees" || okB (zeroTest 2) o.body) = true := by
    decide +kernel
  intro o ho hn args arrs s v t
  have := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, hn, not_true_eq_false, false_or] at this
  exact zero_step fees o 2 this args arrs s v t

/-- Collected fees in t, summed over validators, are covered by the fee
manager's backing in t, in every state where solvent holds per token. -/
theorem fees_collected_sum_covered (s : Store) (hs : ∀ t, owed s t = backing s t) (t : Nat) :
    s.keySum ⟨2, 1, none⟩ t ≤ backing s t := by
  have := hs t; simp only [owed] at this; omega

/-- Each validator's collected fees in t are covered by the backing in t. -/
theorem fees_collected_covered (s : Store) (hs : ∀ t, owed s t = backing s t) (v t : Nat) :
    s.get (2, v, t) ≤ backing s t := by
  have h1 := fees_collected_sum_covered s hs t
  have h2 : s.get (2, v, t) ≤ s.keySum ⟨2, 1, none⟩ t :=
    get_le_sumP s _ (2, v, t) (by simp [KItem.sel, keyPos, fixOk])
  omega

/-- fm_balance is a map1: no op writes a cell of it off key 0. -/
theorem fees_fm_balance_off :
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (t b : Nat), b ≠ 0 →
      (step fees o args arrs s).get (11, t, b) = s.get (11, t, b) := by
  have h : fees.ops.all (fun o => okB (offTest 11) o.body) = true := by decide +kernel
  intro o ho args arrs s t b hb
  exact off_step fees o 11 (List.all_eq_true.mp h o ho) args arrs s t b hb

/-- The states distribute_fees' balance check is about: solvent per token,
and fm_balance only at its map1 key (every state reachable from the
empty store). -/
def Covered (s : Store) : Prop := (∀ t, owed s t = backing s t) ∧ ∀ t b, b ≠ 0 → s.get (11, t, b) = 0

theorem fees_covered_kept : Kept fees Covered := by
  intro o ho args arrs s ⟨h1, h2⟩
  refine ⟨fees_solvent_per_token o ho args arrs s h1, fun t b hb => ?_⟩
  rw [fees_fm_balance_off o ho args arrs s t b hb]; exact h2 t b hb

theorem covered_empty : Covered Store.empty := by
  refine ⟨fun t => ?_, fun t b _ => rfl⟩
  simp [owed, backing, Store.keySum, Store.empty, sumP]

/-- distribute_fees' balance check never fails in a Covered state: every
validator's collected fees in t are at most fm_balance[t]. -/
theorem fees_distribute_check (s : Store) (hs : Covered s) (v t : Nat) :
    s.get (2, v, t) ≤ s.get (11, t, 0) := by
  have h1 := fees_collected_covered s hs.1 v t
  have h2 : backing s t = s.get (11, t, 0) := by
    simp only [backing, Store.keySum, Store.get]
    apply sumP_eq_get _ _ _ s.nodup (by simp [KItem.sel, keyPos, fixOk])
    intro d hd hne
    obtain ⟨st, a, b⟩ := d
    simp only [KItem.sel, keyPos, fixOk, ite_true, Bool.and_eq_true, beq_iff_eq] at hd
    have : b ≠ 0 := by
      intro hb; apply hne; simp_all
    have := hs.2 a b this
    simp_all [Store.get]
  omega

end Invariants.Fees
