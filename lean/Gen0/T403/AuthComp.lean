/-
  gen0's is_authorized_as: the pre-T2 recipient read (iaYB), a compound policy asked as Transfer
  (iaTS, iaTr) or for another role (iaRoles), the compound policy (iaComp) and the simple policy
  (iaSimple, with its type check iaRg), each against its closed form.
-/
import Gen0.T403.AuthSub

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}

set_option maxHeartbeats 1000000 in
/-- The pre-T2 recipient read after a failed sender. -/
theorem ia_YB (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaYR T (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaYB) (bst σ M.w a cv m cr) Q := by
  simp only [iaYB]
  refine ia_nil (ia_E M H hdep hR hG 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a) (ia_vw M z1 hG)
    (ia_vw M z1 hG) 1 (by decide) ?_ ?_)
  case refine_2 =>
    intro h25 m2 c2 hR2 hG2
    refine ia_sp0 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 _ => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG3 (ia_bm_ok hR3)
    simp [iaYR, h25, iaO]
  intro h25 m2 c2 hR2 hG2
  refine ia_nil (ia_E M H hdep hR2 hG2 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG2)
    (ia_vw M z1 hG2) 1 (by decide) ?_ ?_)
  · intro h1 m3 c3 hR3 hG3
    refine ia_sp0 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 _ => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4 (ia_bm_ok hR4)
    simp [iaYR, h25, h1, iaO]
  intro h1 m3 c3 hR3 hG3
  refine ia_nil (ia_Z M H z1 hdep hR3 hG3 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG3)
    (ia_vw M z1 hG3) ?_ ?_)
  · intro h0 m4 c4 hR4 hG4
    refine ia_sp0 M H z1 hdep hR4 hG4 fun m5 c5 hR5 hG5 _ => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B (ia_good_B hQ))) ?_) hG5 (ia_bm_ok hR5)
    simp [iaYR, h25, h1, h0, iaO]
  intro h0 m4 c4 hR4 hG4
  rw [List.append_assoc]
  refine ia_GR M H hA z1 hdep hR4 hG4 5 (by decide) false ?_ ?_
  · intro hg m5 c5 hR5 hG5
    refine ia_ret M H (ia_good_eq (ia_good_B (ia_good_B (ia_good_B hQ))) ?_) hG5
      (ia_bm_rev (n := "PolicyNotFound") (X := T) (by rfl) hR5)
    simp [iaYR, h25, h1, h0, hg, iaNF]
  · intro hg m5 c5 cv5 hR5 hG5
    refine ia_YT M H hA z1 hdep hR5 hG5 (ia_good_eq (ia_good_B (ia_good_B (ia_good_B hQ))) ?_)
    simp [iaYR, h25, h1, h0, hg]

/-- A transfer once its sender passed the existence check, as the ledger runs it. -/
def iaTSR (T : Ledger.Store) (s r u : Nat) : Ledger.Outcome × Ledger.Store :=
  if T.get (3, s, u) = 1 then (if T.get (1, s, 0) = 0 then iaSubR T r u else iaYR T r u)
  else (if T.get (1, s, 0) = 0 then iaYR T r u else iaSubR T r u)

set_option maxHeartbeats 1000000 in
/-- The transfer's sender passed its existence check. -/
theorem ia_TS (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaTSR T (T.get (4, W m1 a.toNat, 0)) (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaTS) (bst σ M.w a cv m cr) Q := by
  simp only [iaTS]
  refine ia_nil (ia_Mem M H hA z1 hdep hR hG 4 (by decide) ?_ ?_)
  · intro hm m2 c2 hR2 hG2
    refine ia_nil (ia_Ty M H hA z1 hdep hR2 hG2 4 (by decide) ?_ ?_)
    · intro hty m3 c3 hR3 hG3
      refine ia_XL M H hA z1 hdep hR3 hG3 32 (by omega) (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
      simp only [iaTSR, hm, hty, ite_true]
    · intro hty m3 c3 hR3 hG3
      refine ia_YB M H hA z1 hdep hR3 hG3 (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
      simp only [iaTSR, hm, hty, ite_true, ite_false]
  · intro hm m2 c2 hR2 hG2
    refine ia_nil (ia_Ty M H hA z1 hdep hR2 hG2 4 (by decide) ?_ ?_)
    · intro hty m3 c3 hR3 hG3
      refine ia_YB M H hA z1 hdep hR3 hG3 (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
      simp only [iaTSR, hm, hty, ite_true, ite_false]
    · intro hty m3 c3 hR3 hG3
      refine ia_XL M H hA z1 hdep hR3 hG3 64 (by omega) (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
      simp only [iaTSR, hm, hty, ite_true, ite_false]

set_option maxHeartbeats 1000000 in
/-- A compound policy asked as Transfer. -/
theorem ia_Tr (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaTrR T (T.get (4, W m1 a.toNat, 0)) (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaTr) (bst σ M.w a cv m cr) Q := by
  simp only [iaTr]
  refine ia_nil (ia_E M H hdep hR hG 4 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG)
    (ia_vw M z1 hG) 1 (by decide) ?_ ?_)
  · intro h1 m2 c2 hR2 hG2
    refine ia_XB M H hA z1 hdep hR2 hG2 5 (by decide) false (ia_good_eq (ia_good_B hQ) ?_)
    simp only [iaTrR, h1, ite_true]
  intro h1 m2 c2 hR2 hG2
  refine ia_nil (ia_Z M H z1 hdep hR2 hG2 4 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG2)
    (ia_vw M z1 hG2) ?_ ?_)
  · intro h0 m3 c3 hR3 hG3
    refine ia_YB M H hA z1 hdep hR3 hG3 (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
    simp [iaTrR, h1, h0]
  intro h0 m3 c3 hR3 hG3
  rw [List.append_assoc]
  refine ia_GR M H hA z1 hdep hR3 hG3 4 (by decide) false ?_ ?_
  · intro hg m4 c4 hR4 hG4
    refine ia_ret M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG4
      (ia_bm_rev (n := "PolicyNotFound") (X := T) (by rfl) hR4)
    simp [iaTrR, h1, h0, hg, iaNF]
  · intro hg m4 c4 cv4 hR4 hG4
    refine ia_TS M H hA z1 hdep hR4 hG4 (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
    simp [iaTrR, iaTSR, h1, h0, hg]

set_option maxHeartbeats 1000000 in
/-- A compound policy asked for another role from T2. -/
theorem ia_Roles (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (if W m1 (a.toNat + 64) = 2 then iaSubR T (T.get (5, W m1 a.toNat, 0)) (W m1 (a.toNat + 32))
      else if W m1 (a.toNat + 64) = 3 then iaSubR T (T.get (6, W m1 a.toNat, 0)) (W m1 (a.toNat + 32))
      else iaSubR T (T.get (4, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaRoles) (bst σ M.w a cv m cr) Q := by
  simp only [iaRoles]
  refine ia_nil (ia_V M H hA hdep hR hG 2 (by decide) ?_ ?_)
  · intro h2 m2 c2 hR2 hG2
    refine ia_XB M H hA z1 hdep hR2 hG2 5 (by decide) true (ia_good_eq (ia_good_B hQ) ?_)
    simp only [h2, ite_true]
  intro h2 m2 c2 hR2 hG2
  refine ia_nil (ia_V M H hA hdep hR2 hG2 3 (by decide) ?_ ?_)
  · intro h3 m3 c3 hR3 hG3
    refine ia_XB M H hA z1 hdep hR3 hG3 6 (by decide) true (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
    simp [h2, h3]
  · intro h3 m3 c3 hR3 hG3
    refine ia_XB M H hA z1 hdep hR3 hG3 4 (by decide) true (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_)
    simp [h2, h3]

set_option maxRecDepth 8000 in
set_option maxHeartbeats 1000000 in
/-- A compound policy. -/
theorem ia_Comp (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaCompR T (W m1 a.toNat) (W m1 (a.toNat + 32)) (W m1 (a.toNat + 64)))) :
    Wp E (.stmts iaComp) (bst σ M.w a cv m cr) Q := by
  simp only [iaComp, iaC, iaIfC, List.cons_append, List.nil_append]
  ia_steps
  refine ia_sset M H hdep hR hG 1056 (by omega) 4 (by decide) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .ne (Or.inr rfl) (iaKE_Am M hA 64 (by omega)) (iaKE_Wm M 1056 (by omega))
    (ia_dA M hA 64 (by omega)) (ia_dW M 1056 (by omega)) (ia_vA M hA hG2 64 (by omega))
    (by rw [ia_vW M 1056 (by omega), hW2]) 1 ?_ ?_
  case refine_2 =>
    intro hc
    simp only [reduceCtorEq, ite_false, BitVec.reduceOfNat, t4_cmp_ne_one, Classical.not_not] at hc
    ia_steps
    refine ia_Tr M H hA z1 hdep hR2 hG2 (ia_good_eq (ia_good_B hQ) ?_)
    simp [iaCompR, hc]
  intro hc
  simp only [reduceCtorEq, ite_false, BitVec.reduceOfNat, t4_cmp_ne_one] at hc
  refine ia_sget M H hdep hR2 hG2 1088 (by omega) 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG2) (ia_vw M z1 hG2) ?_
  intro m3 c3 hR3 hG3 hW3 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1088 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1088 (by omega)) (ia_dw M) (by rw [ia_vW M 1088 (by omega), hW3]) (ia_vw M z1 hG3) 1 ?_ ?_
  · intro h25
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h25
    ia_steps
    refine ia_Roles M H hA z1 hdep hR3 hG3 (ia_good_eq (ia_good_B hQ) ?_)
    simp only [iaCompR, hc, h25, ne_eq, not_false_eq_true, and_self, ite_true]
  · intro h25
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h25
    ia_steps
    refine ia_Tr M H hA z1 hdep hR3 hG3 (ia_good_eq (ia_good_B hQ) ?_)
    simp [iaCompR, h25]

end

end Gen0.T403

