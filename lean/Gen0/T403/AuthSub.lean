/-
  gen0's is_authorized_as: the repeated sub-policy blocks against their closed forms (as iaGood):
  the membership tail iaSC (iaSetR), the sub-policy check iaXB (iaSubR) and its let-local variant
  iaXL, and the pre-T2 recipient read iaYB (iaYR) with its writes iaYT (iaYTail).
-/
import Gen0.T403.AuthGd

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

theorem ia_good_eq {E : Env} {M : Mod E} {a : Word} {H : Host E (Own M.wb M.fl a.toNat)} {σ : State} {m1 : Mem}
    {T : Ledger.Store} {Q : Post Flow} {r r' : Ledger.Outcome × Ledger.Store} (h : iaGood M H σ m1 T Q r) (e : r = r') :
    iaGood M H σ m1 T Q r' := e ▸ h

theorem ia_bm_ok {E : Env} {O : Nat → Prop} {H : Host E O} {T T' : Ledger.Store} {m : Mem} (h : H.Rel m T') :
    iaBM H T (.ok, T') .normal m := ⟨rfl, h⟩

theorem ia_bm_rev {E : Env} {O : Nat → Prop} {H : Host E O} {T X : Ledger.Store} {m : Mem} {n : String} {v : Word}
    (he : errCode n = some v) (h : H.Rel m T) : iaBM H T (.stop (.revert n), X) (.ret v) m := ⟨v, rfl, he, h⟩

/-- A completed exit. -/
theorem ia_fin {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}
    {T : Ledger.Store} {Q : Post Flow} {r : Ledger.Outcome × Ledger.Store} (hQ : iaGood M H σ m1 T Q r)
    {m : Mem} {cv : Word} {cr : Bool} (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (hB : iaBM H T r .normal m) :
    Wp E (.stmts []) (bst σ M.w a cv m cr) Q :=
  (wp_nil E _ _).2 (hQ _ _ _ _ hG hB)

/-- A return. -/
theorem ia_ret {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}
    {T : Ledger.Store} {Q : Post Flow} {r : Ledger.Outcome × Ledger.Store} (hQ : iaGood M H σ m1 T Q r)
    {m : Mem} {cv : Word} {cr : Bool} {v : Word} (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (hB : iaBM H T r (.ret v) m) :
    Q (.ok (.ret v)) (bst σ M.w a cv m cr) :=
  hQ _ _ _ _ hG hB

section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}

set_option maxHeartbeats 1000000 in
/-- Membership in the sub-policy at cell k. -/
theorem ia_SC (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (k : Nat) (hk : k < 2 ^ 64) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaSetR T (T.get (k, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts (iaSC k)) (bst σ M.w a cv m cr) Q := by
  simp only [iaSC]
  refine ia_nil (ia_Mem M H hA z1 hdep hR hG k hk ?_ ?_)
  · intro hm m2 c2 hR2 hG2
    refine ia_nil (ia_Ty M H hA z1 hdep hR2 hG2 k hk ?_ ?_)
    · intro hty m3 c3 hR3 hG3
      refine ia_sp1 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp only [iaSetR, hm, hty, ite_true, iaO]
    · intro hty m3 c3 hR3 hG3
      refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp only [iaSetR, hm, hty, ite_true, ite_false, iaO]
  · intro hm m2 c2 hR2 hG2
    refine ia_nil (ia_Ty M H hA z1 hdep hR2 hG2 k hk ?_ ?_)
    · intro hty m3 c3 hR3 hG3
      refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp only [iaSetR, hm, hty, ite_true, ite_false, iaO]
    · intro hty m3 c3 hR3 hG3
      refine ia_sp1 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp only [iaSetR, hm, hty, ite_true, ite_false, iaO]

set_option maxHeartbeats 1000000 in
/-- The sub-policy check of cell k. -/
theorem ia_XB (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (k : Nat) (hk : k < 2 ^ 64) (pf : Bool) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaSubR T (T.get (k, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts (iaXB k pf)) (bst σ M.w a cv m cr) Q := by
  simp only [iaXB]
  refine ia_nil (ia_E M H hdep hR hG k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG) (ia_vw M z1 hG)
    1 (by decide) ?_ ?_)
  · intro h1 m2 c2 hR2 hG2
    refine ia_sp1 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG3 (ia_bm_ok hR3)
    simp only [iaSubR, h1, ite_true, iaO]
  · intro h1 m2 c2 hR2 hG2
    refine ia_nil (ia_Z M H z1 hdep hR2 hG2 k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG2)
      (ia_vw M z1 hG2) ?_ ?_)
    · intro h0 m3 c3 hR3 hG3
      refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp [iaSubR, h1, h0, iaO]
    · intro h0 m3 c3 hR3 hG3
      rw [List.append_assoc]
      refine ia_GR M H hA z1 hdep hR3 hG3 k hk pf ?_ ?_
      · intro hg m4 c4 hR4 hG4
        refine ia_ret M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_rev (n := "PolicyNotFound") (X := T) (by rfl) hR4)
        simp only [iaSubR, h1, h0, hg, ite_true, ite_false, iaNF]
      · intro hg m4 c4 cv4 hR4 hG4
        refine ia_SC M H hA z1 hdep hR4 hG4 k hk (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
        simp only [iaSubR, h1, h0, hg, ite_true, ite_false]

set_option maxHeartbeats 1000000 in
/-- The recipient check with its type in the let-local at w + L. -/
theorem ia_XL (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (L : Nat) (hL : 32 ≤ L ∧ L + 32 ≤ 544) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaSubR T (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts (iaXL L)) (bst σ M.w a cv m cr) Q := by
  simp only [iaXL]
  refine ia_nil (ia_E M H hdep hR hG 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG)
    (ia_vw M z1 hG) 1 (by decide) ?_ ?_)
  · intro h1 m2 c2 hR2 hG2
    refine ia_sp1 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG3 (ia_bm_ok hR3)
    simp only [iaSubR, h1, ite_true, iaO]
  · intro h1 m2 c2 hR2 hG2
    refine ia_nil (ia_Z M H z1 hdep hR2 hG2 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG2)
      (ia_vw M z1 hG2) ?_ ?_)
    · intro h0 m3 c3 hR3 hG3
      refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
      simp [iaSubR, h1, h0, iaO]
    · intro h0 m3 c3 hR3 hG3
      rw [List.append_assoc]
      refine ia_GLR M H hA z1 hdep hR3 hG3 L hL ?_ ?_
      · intro hg m4 c4 hR4 hG4
        refine ia_ret M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_rev (n := "PolicyNotFound") (X := T) (by rfl) hR4)
        simp only [iaSubR, h1, h0, hg, ite_true, ite_false, iaNF]
      · intro hg m4 c4 cv4 hR4 hG4
        refine ia_SC M H hA z1 hdep hR4 hG4 5 (by decide) (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
        simp only [iaSubR, h1, h0, hg, ite_true, ite_false]

set_option maxHeartbeats 1000000 in
/-- The pre-T2 recipient read's writes. -/
theorem ia_YT (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaYTail T (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaYT) (bst σ M.w a cv m cr) Q := by
  simp only [iaYT]
  refine ia_sp0 M H z1 hdep hR hG fun m2 c2 hR2 hG2 _ => ?_
  refine ia_Ty M H hA z1 hdep hR2 hG2 5 (by decide) ?_ ?_
  · intro hty m3 c3 hR3 hG3
    simp only [Ledger.Store.get_set, Prod.mk.injEq] at hty
    simp (config := { decide := true }) only [ite_false, and_false, false_and] at hty
    refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
    simp only [bst]
    ia_steps
    refine ia_nil (ia_Mem M H hA z1 hdep hR4 hG4 5 (by decide) ?_ ?_)
    · intro hm m5 c5 hR5 hG5
      refine ia_sp0 M H z1 hdep hR5 hG5 fun m6 c6 hR6 hG6 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG6 (ia_bm_ok hR6)
      simp only [Ledger.Store.get_set, Prod.mk.injEq] at hm
      simp (config := { decide := true }) only [ite_false, and_false, false_and] at hm
      simp only [iaYTail, hm, hty, ite_true]
    · intro hm m5 c5 hR5 hG5
      ia_steps
      refine ia_fin M H (ia_good_eq hQ ?_) hG5 (ia_bm_ok hR5)
      simp only [Ledger.Store.get_set, Prod.mk.injEq] at hm
      simp (config := { decide := true }) only [ite_false, and_false, false_and] at hm
      simp only [iaYTail, hm, hty, ite_true, ite_false]
  · intro hty m3 c3 hR3 hG3
    simp only [Ledger.Store.get_set, Prod.mk.injEq] at hty
    simp (config := { decide := true }) only [ite_false, and_false, false_and] at hty
    simp only [bst]
    ia_steps
    refine ia_nil (ia_Mem M H hA z1 hdep hR3 hG3 5 (by decide) ?_ ?_)
    · intro hm m5 c5 hR5 hG5
      refine ia_sp0 M H z1 hdep hR5 hG5 fun m6 c6 hR6 hG6 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG6 (ia_bm_ok hR6)
      simp only [Ledger.Store.get_set, Prod.mk.injEq] at hm
      simp (config := { decide := true }) only [ite_false, and_false, false_and] at hm
      simp only [iaYTail, hm, hty, ite_true, ite_false]
    · intro hm m5 c5 hR5 hG5
      ia_steps
      refine ia_fin M H (ia_good_eq hQ ?_) hG5 (ia_bm_ok hR5)
      simp only [Ledger.Store.get_set, Prod.mk.injEq] at hm
      simp (config := { decide := true }) only [ite_false, and_false, false_and] at hm
      simp only [iaYTail, hm, hty, ite_true, ite_false]

end

end Gen0.T403

