/-
  gen0's tip20_node views refine their ledger ops.
-/
import Gen0.T20N.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

theorem balance_of_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_balance_of" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_balance_of (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.balance_of rfl (by omega)
  simp only [g0_tlg_tip20_node_balance_of]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have f1 : W m1 a.toNat = F0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hF]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, balances, a, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, f1, z1] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_balance_of]
  n0_close

end Gen0.T20N
