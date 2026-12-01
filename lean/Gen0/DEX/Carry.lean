/-
  The stablecoin_dex_node invariants carry over to gen0's code. As for
  fee_manager_node and account_keychain (Gen0/FMN/Carry.lean,
  Gen0/AK/Carry.lean), over the embedder's journal for the rollback ops
  (Gen0/DEX/Journal.lean): every relation each of the spec's ops satisfies
  between the store before and after holds of the dispatcher
  tlg_stablecoin_dex_node_call. Carried: the book count fits a u32
  (call_books_bound), books are only added (call_books_mono), and the node
  module's ops never raise a DEX balance (call_balance_down).
-/
import Gen0.DEX.Call
import Invariants.stablecoin_dex_node
import Invariants.Steps
import Invariants.Dex.Orders

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0

def StepPostJ {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (σ : State) (S : Ledger.Store)
    (R : Ledger.Store → Ledger.Store → Prop) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧
    (ret ≠ Gen0.LR_FAULT → ∃ S', R S S' ∧ (H.Rel m S' ∨ (ret ≠ 0 ∧ H.Rel (J.undo m) S')))

theorem errCode_ne_zero {n : String} {ret : Word} (h : errCode n = some ret) : ret ≠ 0 := by
  intro h0; subst h0; revert h; unfold errCode; split <;> simp

theorem call_steps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk"))
    {R : Ledger.Store → Ledger.Store → Prop} (hrefl : R S S)
    (hstep : ∀ o ∈ Ledger.Specs.stablecoin_dex_node.ops,
      R S (Ledger.step Ledger.Specs.stablecoin_dex_node o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ (StepPostJ H J σ S R) := by
  refine (call_refines M F (H.withJournal J S) σ S arrs hA hz hI ⟨hR, hJ⟩ hdep hwalk).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.stablecoin_dex_node.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    split at h
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := OpPostRB.journal h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold MatchesJ
      rcases Ledger.runOp Ledger.Specs.stablecoin_dex_node od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
      · exact fun hs ⟨_, hR'⟩ => ⟨S', hs, Or.inl hR'⟩
      · rcases x with n | _ | _ | _
        · exact fun _ ⟨he, hR'⟩ => ⟨S, hrefl, Or.inr ⟨errCode_ne_zero he, hR'⟩⟩
        · exact fun _ h => absurd h hne
        · exact fun _ h => absurd h hne
        · exact fun _ h => h.elim
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold Matches
      rcases Ledger.runOp Ledger.Specs.stablecoin_dex_node od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
      · exact fun hs ⟨_, hR'⟩ => ⟨S', hs, Or.inl hR'.1⟩
      · rcases x with n | _ | _ | _
        · exact fun _ ⟨_, hR'⟩ => ⟨S, hrefl, Or.inl hR'.1⟩
        · exact fun _ h => absurd h hne
        · exact fun _ h => absurd h hne
        · exact fun _ h => h.elim
  | none =>
    simp only [CallPost, hod] at h
    obtain ⟨h1, h2⟩ := h
    exact ⟨Gen0.LR_FAULT, τ.mem, τ.carry, h1, by rw [h2], fun hne => absurd rfl hne⟩

/-- Every predicate the spec's ops keep, kept by the dispatcher over the journal. -/
theorem call_keeps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk"))
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.stablecoin_dex_node P) (hP : P S) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ (StepPostJ H J σ S fun _ S' => P S') :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hwalk hP fun o ho => hK o ho _ arrs S hP


/-- The book count fits a u32 (Invariants.stablecoin_dex_node_books_bound). -/
theorem call_books_bound {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk")) (hS : (Ledger.Specs.stablecoin_dex_node.inv "books_bound").holds S = true) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ
      (StepPostJ H J σ S fun _ S' => (Ledger.Specs.stablecoin_dex_node.inv "books_bound").holds S' = true) :=
  call_keeps M F H J σ S arrs hA hz hI hR hJ hdep hwalk Invariants.stablecoin_dex_node_books_bound hS

/-- Books are only added: book_keys_len never goes down (Invariants.stablecoin_dex_node_books_mono). -/
theorem call_books_mono {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk")) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => S.get (5, 0, 0) ≤ S'.get (5, 0, 0)) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hwalk (Nat.le_refl _)
    fun o ho => Invariants.stablecoin_dex_node_books_mono.2 o ho _ arrs S

/-- The node module's ops never raise a DEX balance (Invariants.Dex.stablecoin_dex_node_balance_down). -/
theorem call_balance_down {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk")) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ u t, S'.get (3, u, t) ≤ S.get (3, u, t)) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hwalk (fun _ _ => Nat.le_refl _)
    fun o ho u t => Invariants.Dex.stablecoin_dex_node_balance_down o ho _ arrs S u t

end Gen0.DEX
