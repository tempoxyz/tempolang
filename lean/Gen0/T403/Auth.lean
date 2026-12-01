/-
  gen0's is_authorized_as refines the ledger's (is_authorized_as_refines): the simple policy
  (iaSimple: existence check, membership, type check by fork), the built-ins and the policy's type
  (iaTopE), then the receive-policy guard and the call (t4_entry, ia_cbody). The ledger side is the
  closed form iaRes (is_authorized_as_run, Gen0/T403/AuthRun.lean); the blocks are proved once over
  their keys (Gen0/T403/AuthBlk.lean, AuthGd.lean, AuthSub.lean, AuthComp.lean).
-/
import Gen0.T403.AuthComp

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}

set_option maxHeartbeats 1000000 in
/-- A simple policy's type check by fork: at most 1, else UnderOverflow (2) before T2,
InvalidPolicyType (7) from it. -/
theorem ia_Rg (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {rest : List Stmt} {Q : Post Flow}
    (hbad2 : T.get (25, 0, 0) = 1 → ¬ T.get (1, W m1 a.toNat, 0) ≤ 1 → ∀ m' cr', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Q (.ok (.ret 2)) (bst σ M.w a 0 m' cr'))
    (hbad7 : T.get (25, 0, 0) ≠ 1 → ¬ T.get (1, W m1 a.toNat, 0) ≤ 1 → ∀ m' cr', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Q (.ok (.ret 7)) (bst σ M.w a 0 m' cr'))
    (hok : T.get (1, W m1 a.toNat, 0) ≤ 1 → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaRg ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaRg]
  refine ia_E M H hdep hR hG 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a) (ia_vw M z1 hG)
    (ia_vw M z1 hG) 1 (by decide) ?_ ?_
  · intro h25 m2 c2 hR2 hG2
    refine ia_nil (ia_K M H hA z1 hdep hR2 hG2 2 ?_ ?_)
    · intro hb m3 c3 hR3 hG3
      exact hbad2 h25 hb m3 c3 hR3 hG3
    · intro hb m3 c3 cv3 hR3 hG3
      simp only [bst]
      ia_steps
      exact hok hb m3 c3 _ hR3 hG3
  · intro h25 m2 c2 hR2 hG2
    refine ia_nil (ia_K M H hA z1 hdep hR2 hG2 7 ?_ ?_)
    · intro hb m3 c3 hR3 hG3
      exact hbad7 h25 hb m3 c3 hR3 hG3
    · intro hb m3 c3 cv3 hR3 hG3
      simp only [bst]
      ia_steps
      exact hok hb m3 c3 _ hR3 hG3

/-- A simple policy past its existence check, as the ledger runs it. -/
def iaSMR (T : Ledger.Store) (A0 A1 : Nat) : Ledger.Outcome × Ledger.Store :=
  if T.get (3, A0, A1) = 1 then (if T.get (1, A0, 0) = 0 then iaO T 1 else iaRgR T A0 (iaO T 0))
  else (if T.get (1, A0, 0) = 0 then iaO T 0 else iaRgR T A0 (iaO T 1))

set_option maxHeartbeats 1000000 in
/-- The type check, then auth_out = v. -/
theorem ia_RgP (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (v : Nat) (hv : v = 0 ∨ v = 1) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaRgR T (W m1 a.toNat) (iaO T v))) :
    Wp E (.stmts (iaRg ++ (if v = 0 then [iaP0] else iaP1))) (bst σ M.w a cv m cr) Q := by
  refine ia_Rg M H hA z1 hdep hR hG ?_ ?_ ?_
  · intro h25 hb m2 c2 hR2 hG2
    refine ia_ret M H (ia_good_eq hQ ?_) hG2 (ia_bm_rev (n := "UnderOverflow") (X := T) (by rfl) hR2)
    simp only [iaRgR, h25, hb, ite_true, ite_false]
  · intro h25 hb m2 c2 hR2 hG2
    refine ia_ret M H (ia_good_eq hQ ?_) hG2 (ia_bm_rev (n := "InvalidPolicyType") (X := T) (by rfl) hR2)
    simp only [iaRgR, h25, hb, ite_true, ite_false]
  · intro hb m2 c2 cv2 hR2 hG2
    rcases hv with rfl | rfl
    · simp only [ite_true]
      refine ia_sp0 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 _ => ?_
      refine ia_fin M H (ia_good_eq hQ ?_) hG3 (ia_bm_ok hR3)
      by_cases h25 : T.get (25, 0, 0) = 1 <;> simp [iaRgR, h25, hb, iaO]
    · simp only [Nat.one_ne_zero, ite_false]
      refine ia_sp1 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 => ?_
      refine ia_fin M H (ia_good_eq hQ ?_) hG3 (ia_bm_ok hR3)
      by_cases h25 : T.get (25, 0, 0) = 1 <;> simp [iaRgR, h25, hb, iaO]

set_option maxRecDepth 8000 in
set_option maxHeartbeats 1000000 in
/-- A simple policy past its existence check: membership, then the type. -/
theorem ia_SM (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaSMR T (W m1 a.toNat) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaSM) (bst σ M.w a cv m cr) Q := by
  have hb := H.bools m T hR 3 (W m1 a.toNat) (W m1 (a.toNat + 32)) (Or.inl rfl)
  simp only [iaSM, iaC, iaIfC, List.cons_append, List.nil_append]
  ia_steps
  refine ia_sget M H hdep hR hG 1056 (by omega) 3 (by decide) (iaKE_a E σ M.w a) (iaKE_Am M hA 32 (by omega))
    (ia_va M hA hG) (ia_vA M hA hG 32 (by omega)) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_sbool M H hdep hR2 hG2 1056 (by omega) ?_
  intro m3 c3 hR3 hG3 hW3 _
  rw [hW2] at hW3
  refine ia_sset M H hdep hR3 hG3 1088 (by omega) 1 (by decide) ?_
  intro m4 c4 hR4 hG4 hW4 hF4
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dW M 1056 (by omega)) (ia_dW M 1088 (by omega))
    (by rw [ia_vW M 1056 (by omega), hF4 1056 (by omega) (by omega), hW3])
    (by rw [ia_vW M 1088 (by omega), hW4]) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    have hm : T.get (3, W m1 a.toNat, W m1 (a.toNat + 32)) = 1 := by
      by_cases hn : T.get (3, W m1 a.toNat, W m1 (a.toNat + 32)) = 0
      · simp [hn] at hc
      · omega
    ia_steps
    refine ia_nil (ia_Z M H z1 hdep hR4 hG4 1 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG4)
      (ia_vw M z1 hG4) ?_ ?_)
    · intro hty m5 c5 hR5 hG5
      refine ia_sp1 M H z1 hdep hR5 hG5 fun m6 c6 hR6 hG6 => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG6 (ia_bm_ok hR6)
      simp only [iaSMR, hm, hty, ite_true, iaO]
    · intro hty m5 c5 hR5 hG5
      have e := ia_RgP M H hA z1 hdep hR5 hG5 0 (Or.inl rfl) (cv := 0) (cr := c5)
        (ia_good_eq (ia_good_B (ia_good_B hQ)) (by simp only [iaSMR, hm, hty, ite_true, ite_false]))
      simpa only [ite_true] using e
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    have hm : T.get (3, W m1 a.toNat, W m1 (a.toNat + 32)) ≠ 1 := by
      intro hn; simp [hn] at hc
    ia_steps
    refine ia_nil (ia_Z M H z1 hdep hR4 hG4 1 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_va M hA hG4)
      (ia_vw M z1 hG4) ?_ ?_)
    · intro hty m5 c5 hR5 hG5
      refine ia_sp0 M H z1 hdep hR5 hG5 fun m6 c6 hR6 hG6 _ => ?_
      refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG6 (ia_bm_ok hR6)
      simp only [iaSMR, hm, hty, ite_true, ite_false, iaO]
    · intro hty m5 c5 hR5 hG5
      have e := ia_RgP M H hA z1 hdep hR5 hG5 1 (Or.inr rfl) (cv := 0) (cr := c5)
        (ia_good_eq (ia_good_B (ia_good_B hQ)) (by simp only [iaSMR, hm, hty, ite_true, ite_false]))
      simpa only [Nat.one_ne_zero, ite_false] using e

set_option maxHeartbeats 1000000 in
/-- A simple policy. -/
theorem ia_Simple (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaSimpleR T (W m1 a.toNat) (W m1 (a.toNat + 32)))) :
    Wp E (.stmts iaSimple) (bst σ M.w a cv m cr) Q := by
  simp only [iaSimple]
  refine ia_SG M H hA z1 hdep hR hG ?_ ?_
  · intro hg m2 c2 hR2 hG2
    refine ia_ret M H (ia_good_eq hQ ?_) hG2 (ia_bm_rev (n := "PolicyNotFound") (X := T) (by rfl) hR2)
    simp only [iaSimpleR, hg, ite_true, iaNF]
  · intro hg m2 c2 cv2 hR2 hG2
    refine ia_SM M H hA z1 hdep hR2 hG2 (ia_good_eq hQ ?_)
    simp only [iaSimpleR, iaSMR, hg, ite_false]

end


section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}

/-- is_authorized_as past the receive-policy guard, as the ledger runs it. -/
def iaRes1 (T : Ledger.Store) (A0 A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if A0 = 1 then iaO T 1
  else if A0 = 0 then iaO T 0
  else if T.get (1, A0, 0) = 2 then iaCompR T A0 A1 A2
  else iaSimpleR T A0 A1

set_option maxRecDepth 8000 in
set_option maxHeartbeats 1000000 in
/-- The built-ins 1 and 0, then the policy's type. -/
theorem ia_TopE (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (hQ : iaGood M H σ m1 T Q (iaRes1 T (W m1 a.toNat) (W m1 (a.toNat + 32)) (W m1 (a.toNat + 64)))) :
    Wp E (.stmts iaTopE) (bst σ M.w a cv m cr) Q := by
  simp only [iaTopE, iaC, iaIfC, List.cons_append, List.nil_append]
  ia_steps
  refine ia_sset M H hdep hR hG 1056 (by omega) 1 (by decide) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_a E σ M.w a) (iaKE_Wm M 1056 (by omega)) (ia_da M hA)
    (ia_dW M 1056 (by omega)) (ia_va M hA hG2) (by rw [ia_vW M 1056 (by omega), hW2]) 1 ?_ ?_
  · intro h1
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h1
    ia_steps
    refine ia_sp1 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B hQ) ?_) hG3 (ia_bm_ok hR3)
    simp only [iaRes1, h1, ite_true, iaO]
  intro h1
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h1
  ia_steps
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a) (ia_da M hA) (ia_dw M)
    (ia_va M hA hG2) (ia_vw M z1 hG2) 1 ?_ ?_
  · intro h0
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h0
    ia_steps
    refine ia_sp0 M H z1 hdep hR2 hG2 fun m3 c3 hR3 hG3 _ => ?_
    refine ia_fin M H (ia_good_eq (ia_good_B (ia_good_B hQ)) ?_) hG3 (ia_bm_ok hR3)
    simp [iaRes1, h1, h0, iaO]
  intro h0
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h0
  ia_steps
  refine ia_spf M H hdep hR2 hG2 (iaKE_a E σ M.w a) ?_
  intro m3 c3 hR3 hG3 _
  refine ia_sget M H hdep hR3 hG3 1056 (by omega) 1 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG3) (ia_vw M z1 hG3) ?_
  intro m4 c4 hR4 hG4 hW4 _
  refine ia_sset M H hdep hR4 hG4 1088 (by omega) 2 (by decide) ?_
  intro m5 c5 hR5 hG5 hW5 hF5
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dW M 1056 (by omega)) (ia_dW M 1088 (by omega))
    (by rw [ia_vW M 1056 (by omega), hF5 1056 (by omega) (by omega), hW4])
    (by rw [ia_vW M 1088 (by omega), hW5]) 1 ?_ ?_
  · intro h2
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h2
    ia_steps
    refine ia_Comp M H hA z1 hdep hR5 hG5 (ia_good_eq (ia_good_B (ia_good_B (ia_good_B hQ))) ?_)
    simp [iaRes1, h1, h0, h2]
  · intro h2
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h2
    ia_steps
    refine ia_Simple M H hA z1 hdep hR5 hG5 (ia_good_eq (ia_good_B (ia_good_B (ia_good_B hQ))) ?_)
    simp [iaRes1, h1, h0, h2]

set_option maxRecDepth 8000 in
/-- The function's end: return 0 after a completed run; a return passes its number. -/
theorem ia_good_top {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store} :
    iaGood M H σ m1 S (IaB E [.ret (some (.num 0#64))] (Post.leave σ (OpPost H σ S r))) r := by
  intro fl m cv cr hG hB
  rcases r with ⟨o, S'⟩
  cases o with
  | ok =>
    obtain ⟨rfl, hR'⟩ := hB
    simp only [IaB, Post.scope_ok, Post.seq_normal]
    simp only [bst, State.trim]
    sx_step
    exact ⟨0, m, cr, rfl, rfl, rfl, hR'⟩
  | stop e =>
    cases e with
    | revert n =>
      obtain ⟨v, rfl, he, hR'⟩ := hB
      simp only [IaB, Post.scope_ok, Post.seq_ret, Post.leave_ok]
      exact ⟨v, m, cr, rfl, rfl, he, hR'⟩
    | _ => exact hB.elim

end

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
theorem is_authorized_as_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_is_authorized_as" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_is_authorized_as (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  rw [is_authorized_as_run]
  simp only [argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.is_authorized_as rfl _ ia_cbody σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 z1 ha _
  have a0 : W σ.mem a.toNat = W m1 a.toNat := by simpa using (ha 0 (by decide)).symm
  have a1 : W σ.mem (a.toNat + 32) = W m1 (a.toNat + 32) := (ha 32 (by decide)).symm
  have a2 : W σ.mem (a.toNat + 64) = W m1 (a.toNat + 64) := (ha 64 (by decide)).symm
  rw [a0, a1, a2]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have hQ := ia_good_top M H (σ := σ) (m1 := m1) (S := S)
    (r := iaRes S (W m1 a.toNat) (W m1 (a.toNat + 32)) (W m1 (a.toNat + 64)))
  simp only [iaTop, iaC, iaIfC, List.cons_append, List.nil_append]
  ia_steps
  refine ia_sget M H hdep hR1 hG 1056 (by omega) 26 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1056 (by omega)) (ia_dw M) (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vw M z1 hG2) 1 ?_ ?_
  case refine_2 =>
    intro h26
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h26
    ia_steps
    refine ia_TopE M H hA z1 hdep hR2 hG2 (ia_good_eq hQ ?_)
    simp [iaRes, iaRes1, h26]
  intro h26
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at h26
  have hdt := ia_wtoNat M 1088 (by omega)
  simp only [bst, iaW]
  apply sx_expr_call'
  sx_red
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ (by dsimp only; omega)).mono ?_
  · simp only [InData]; rw [hdt]; omega
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  rw [hdt] at hW3 hF3
  simp only [Post.bind_ok']
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 fun x hx => hF3 x (by simp only [Own] at hx; omega)
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have hg3 : W m3 (M.wb + 1088) = iaGuard := by rw [hW3]; rfl
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Am M hA 32 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dA M hA 32 (by omega)) (ia_dW M 1088 (by omega)) (ia_vA M hA hG3 32 (by omega))
    (by rw [ia_vW M 1088 (by omega), hg3]) 1 ?_ ?_
  · intro hg
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hg
    ia_steps
    refine ia_sp1 M H z1 hdep hR3 hG3 fun m4 c4 hR4 hG4 => ?_
    refine ia_fin M H (ia_good_eq hQ ?_) hG4 (ia_bm_ok hR4)
    simp only [iaRes, h26, hg, and_self, ite_true, iaO]
  · intro hg
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hg
    ia_steps
    refine ia_TopE M H hA z1 hdep hR3 hG3 (ia_good_eq hQ ?_)
    simp [iaRes, iaRes1, hg]

end Gen0.T403

