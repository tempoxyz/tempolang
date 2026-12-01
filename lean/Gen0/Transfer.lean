/-
  gen0's tlg_tip20_core_transfer refines tip20_core.tl's transfer.
-/
import Gen0.Host

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- The value an op returns for a revert, as gen0 numbers the spec's errors. -/
def errCode : String → Option Word
  | "InvalidRecipient" => some 1
  | "InsufficientBalance" => some 2
  | "UnderOverflow" => some 3
  | "SupplyCapExceeded" => some 4
  | "InsufficientAllowance" => some 5
  | "InvalidSupplyCap" => some 6
  | _ => none

/-- node/pc_lg.tl's LR_FAULT: an arithmetic fault; the caller rolls the op back. -/
def LR_FAULT : Word := 4294967295

/-- The op's return value ret and memory m match the ledger's outcome r from store S: 0 and the
store after the op on success, the error's number and the store as it was on a revert, LR_FAULT
on an overflow or underflow. -/
def Matches {E : Env} {O : Nat → Prop} (H : Host E O) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (ret : Word) (m : Mem) : Prop :=
  match r with
  | (.ok, S') => ret = 0 ∧ H.Rel m S'
  | (.stop (.revert n), _) => errCode n = some ret ∧ H.Rel m S
  | (.stop .overflow, _) => ret = LR_FAULT
  | (.stop .underflow, _) => ret = LR_FAULT
  | (.stop .divzero, _) => False

/-- The op's arguments: the 32-byte words at a. -/
def argv (m : Mem) (a : Nat) : Nat → Nat := fun i => W m (a + 32 * i)

/-- The call returns normally, changes only memory and the carry, and matches r. -/
def OpPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) :
    Post Word := fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧ Matches H S r ret m

/-- Discharge a side condition of a call: an address in range, a word owned or a depth bound. -/
syntax "g0_side" : tactic
macro_rules
  | `(tactic| g0_side) => `(tactic| first
    | (dsimp only; omega)
    | (intro x hx1 hx2
       simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, Own, Scr] at hx1 hx2 ⊢
       omega)
    | (simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, InData]
       omega))

/-- Normalize the addresses in a hypothesis: w + n and a + n as numbers. -/
syntax "g0_norm" ident : tactic
macro_rules
  | `(tactic| g0_norm $h) => `(tactic|
    simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat] at $h:ident)

/-- Normalize the addresses in the goal. -/
syntax "g0_norm_goal" : tactic
macro_rules
  | `(tactic| g0_norm_goal) => `(tactic|
    simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat])

/-- An owned word outside the scratch words. -/
syntax "g0_ag" : tactic
macro_rules
  | `(tactic| g0_ag) => `(tactic| (intro x hx1 hx2; simp only [Own, Scr]; omega))

theorem cmpCode_zero (v : Nat) : cmpCode v 0 = if v = 0 then 1 else 2 := by
  unfold cmpCode; by_cases h : v = 0 <;> simp [h]

/-- lr_cmp(x, y) != 2 is x <= y. -/
theorem cmpCode_ne_two (x y : Nat) : cmpCode x y ≠ 2#64 ↔ x ≤ y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem bool_ne_zero (p : Bool) : Tl0.bool p ≠ 0 ↔ p = true := by cases p <;> decide

theorem transfer_refines {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 96)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 96) (hdisj : a.toNat + 96 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_transfer" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opTransfer (argv σ.mem a.toNat) arrs S)) := by
  rw [transfer_run]
  have hw := M.w_toNat
  have hwd : InData E M.wb 1152 := M.data
  have ha' := ha
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  have A2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := by simp [argv]
  rw [A0, A1, A2]
  generalize hF : W σ.mem a.toNat = F
  generalize hT : W σ.mem (a.toNat + 32) = T
  generalize hV : W σ.mem (a.toNat + 64) = V
  have hA0 := Ag.refl (Own M.wb a.toNat 96) M.wb σ.mem
  apply sx_call M.transfer rfl (by omega)
  simp only [g0_tlg_tip20_core_transfer]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- get(w + 1056, invalid_recipient, a + 32, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hW1, hF1⟩
  g0_norm hW1
  simp only [Post.bind_ok']
  have hA1 := Ag.word hA0 hF1 (by g0_side)
  rw [hw, hT, hz] at hW1
  have z1 : W m1 M.wb = 0 := by rw [hA1.W (by intro x h1 h2; simp only [Own, Scr]; omega), hz]
  repeat sx_step
  -- lr_cmp(w + 1056, w) == 1: the recipient is not invalid
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW1, z1, cmpCode_zero]
  by_cases h1 : S.get (4, T, 0) = 0
  case neg =>
    simp only [h1, ite_false, reduceCtorEq]
    repeat sx_step
    exact ⟨1, m1, c1, rfl, rfl, by simp [Matches, transferL, h1, errCode, hR1]⟩
  simp only [h1, ite_true]
  repeat sx_step
  -- get(w + 1056, balance, a, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR1
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  simp only [Post.bind_ok']
  have hA2 := Ag.word hA1 hF2 (by g0_side)
  have f1 : W m1 a.toNat = F := by rw [hA1.W (by g0_ag), hF]
  rw [hw, f1, z1] at hW2
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by g0_ag), hz]
  have f2 : W m2 a.toNat = F := by rw [hA2.W (by g0_ag), hF]
  have v2 : W m2 (a.toNat + 64) = V := by rw [hA2.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 64, w + 1056) != 2: the amount is at most the balance
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, v2]
  by_cases h2 : V ≤ S.get (0, F, 0)
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false, reduceCtorEq]
    repeat sx_step
    exact ⟨2, m2, c2, rfl, rfl, by simp [Matches, transferL, h1, h2, errCode, hR2]⟩
  simp only [cmpCode_ne_two, h2, ite_true]
  repeat sx_step
  -- get(w + 1056, balance, a, w), again
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR2
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  simp only [Post.bind_ok']
  have hA3 := Ag.word hA2 hF3 (by g0_side)
  rw [hw, f2, z2] at hW3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by g0_ag), hz]
  have f3 : W m3 a.toNat = F := by rw [hA3.W (by g0_ag), hF]
  have v3 : W m3 (a.toNat + 64) = V := by rw [hA3.W (by g0_ag), hV]
  repeat sx_step
  -- lr_sub(w + 1088, w + 1056, a + 64): borrows nothing
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  g0_norm_goal
  rw [hw, hW3, v3] at hW4
  rw [hw] at hF4
  rw [hw, hW3, v3]
  have hb3 : S.get (0, F, 0) < 2 ^ 256 := hW3 ▸ W_lt m3 _
  rw [sub_mod_of_le hb3 h2] at hW4
  simp only [show ¬ S.get (0, F, 0) < V by omega, decide_false, bool_ne_zero, ite_false, reduceCtorEq]
  have hA4 := Ag.word hA3 (fun x _ hx => hF4 x hx) (by omega)
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by g0_ag), hz]
  have f4 : W m4 a.toNat = F := by rw [hA4.W (by g0_ag), hF]
  repeat sx_step
  -- put(balance, a, w, w + 1088)
  refine (H.put _ S _ _ _ _ ?_ ?_).mono ?_
  · exact hR4
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, f4, z4, hW4] at hR5
  have hA5 := Ag.keep hA4 hF5
  have z5 : W m5 M.wb = 0 := by rw [hA5.W (by g0_ag), hz]
  have t5 : W m5 (a.toNat + 32) = T := by rw [hA5.W (by g0_ag), hT]
  have v5 : W m5 (a.toNat + 64) = V := by rw [hA5.W (by g0_ag), hV]
  generalize hS1 : S.set (0, F, 0) (S.get (0, F, 0) - V) = S1 at hR5
  repeat sx_step
  -- get(w + 1056, balance, a + 32, w)
  refine (H.get _ S1 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR5
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  simp only [Post.bind_ok']
  have hA6 := Ag.word hA5 hF6 (by g0_side)
  rw [hw, t5, z5] at hW6
  have z6 : W m6 M.wb = 0 := by rw [hA6.W (by g0_ag), hz]
  have v6 : W m6 (a.toNat + 64) = V := by rw [hA6.W (by g0_ag), hV]
  repeat sx_step
  -- lr_add(w + 1088, w + 1056, a + 64): the carry is the ledger's overflow
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hW7
  g0_norm hF7
  g0_norm_goal
  rw [hw, hW6, v6] at hW7
  rw [hw] at hF7
  rw [hw, hW6, v6]
  by_cases h3 : S1.get (0, T, 0) + V < 2 ^ 256
  case neg =>
    simp only [show 2 ^ 256 ≤ S1.get (0, T, 0) + V by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m7, c7, rfl, rfl, ?_⟩
    rw [← hS1] at h3
    simp only [Nat.reducePow] at h3
    simp [Matches, transferL, h1, h2, h3]
  simp only [show ¬ 2 ^ 256 ≤ S1.get (0, T, 0) + V by omega, decide_false, bool_ne_zero, ite_false, reduceCtorEq]
  rw [Nat.mod_eq_of_lt h3] at hW7
  have hA7 := Ag.word hA6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S1 := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have z7 : W m7 M.wb = 0 := by rw [hA7.W (by g0_ag), hz]
  have t7 : W m7 (a.toNat + 32) = T := by rw [hA7.W (by g0_ag), hT]
  repeat sx_step
  -- put(balance, a + 32, w, w + 1088)
  refine (H.put _ S1 _ _ _ _ ?_ ?_).mono ?_
  · exact hR7
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hR8
  rw [hw, t7, z7, hW7] at hR8
  repeat sx_step
  refine ⟨0, m8, c8, rfl, rfl, ?_⟩
  rw [← hS1] at h3 hR8
  simp only [Nat.reducePow] at h3
  simp [Matches, transferL, h1, h2, h3, hR8]

end Gen0
