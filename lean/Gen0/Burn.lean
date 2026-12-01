/-
  gen0's tlg_tip20_core_burn refines tip20_core.tl's burn.
-/
import Gen0.Transfer

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

theorem burn_refines {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 64)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 64) (hdisj : a.toNat + 64 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_burn" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opBurn (argv σ.mem a.toNat) arrs S)) := by
  rw [burn_run]
  have hw := M.w_toNat
  have hwd : InData E M.wb 1152 := M.data
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  rw [A0, A1]
  generalize hF : W σ.mem a.toNat = F
  generalize hV : W σ.mem (a.toNat + 32) = V
  have hA0 := Ag.refl (Own M.wb a.toNat 64) M.wb σ.mem
  apply sx_call M.burn rfl (by omega)
  simp only [g0_tlg_tip20_core_burn]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- get(w + 1056, balance, a, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  simp only [Post.bind_ok']
  have hA2 := Ag.word hA0 hF2 (by g0_side)
  rw [hw, hF, hz] at hW2
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by g0_ag), hz]
  have f2 : W m2 a.toNat = F := by rw [hA2.W (by g0_ag), hF]
  have v2 : W m2 (a.toNat + 32) = V := by rw [hA2.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 32, w + 1056) != 2: the amount is at most the balance
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, v2]
  by_cases h1 : V ≤ S.get (0, F, 0)
  case neg =>
    simp only [cmpCode_ne_two, h1, ite_false]
    repeat sx_step
    exact ⟨2, m2, c2, rfl, rfl, by simp [Matches, burnL, h1, errCode, hR2]⟩
  simp only [cmpCode_ne_two, h1, ite_true]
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
  have v3 : W m3 (a.toNat + 32) = V := by rw [hA3.W (by g0_ag), hV]
  repeat sx_step
  -- lr_sub(w + 1088, w + 1056, a + 32): borrows nothing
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
  rw [sub_mod_of_le hb3 h1] at hW4
  simp only [show ¬ S.get (0, F, 0) < V by omega, decide_false]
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
  have v5 : W m5 (a.toNat + 32) = V := by rw [hA5.W (by g0_ag), hV]
  generalize hS1 : S.set (0, F, 0) (S.get (0, F, 0) - V) = S1 at hR5
  repeat sx_step
  -- get(w + 1056, total_supply, w, w)
  refine (H.get _ S1 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR5
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  simp only [Post.bind_ok']
  have hA6 := Ag.word hA5 hF6 (by g0_side)
  rw [hw, z5] at hW6
  have z6 : W m6 M.wb = 0 := by rw [hA6.W (by g0_ag), hz]
  have v6 : W m6 (a.toNat + 32) = V := by rw [hA6.W (by g0_ag), hV]
  repeat sx_step
  -- lr_sub(w + 1088, w + 1056, a + 32): the borrow is the ledger's underflow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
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
  by_cases h2 : V ≤ S1.get (2, 0, 0)
  case neg =>
    simp only [show S1.get (2, 0, 0) < V by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m7, c7, rfl, rfl, ?_⟩
    rw [← hS1] at h2
    simp [Matches, burnL, h1, h2]
  simp only [show ¬ S1.get (2, 0, 0) < V by omega, decide_false]
  have hb6 : S1.get (2, 0, 0) < 2 ^ 256 := hW6 ▸ W_lt m6 _
  rw [sub_mod_of_le hb6 h2] at hW7
  have hA7 := Ag.word hA6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S1 := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have z7 : W m7 M.wb = 0 := by rw [hA7.W (by g0_ag), hz]
  repeat sx_step
  -- put(total_supply, w, w, w + 1088)
  refine (H.put _ S1 _ _ _ _ ?_ ?_).mono ?_
  · exact hR7
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hR8
  rw [hw, z7, hW7] at hR8
  repeat sx_step
  refine ⟨0, m8, c8, rfl, rfl, ?_⟩
  rw [← hS1] at h2 hR8
  simp [Matches, burnL, h1, h2, hR8]

end Gen0
