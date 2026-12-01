/-
  gen0's is_authorized_as: the existence checks (iaGd, iaGL and the simple policy's iaSG, each with
  its return 4), the simple policy's type check (iaRg), and the outcome a block's exit must match
  (iaGood: a completed run leaves the closed form's store, a revert returns its error number).
-/
import Gen0.T403.AuthBlk

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- A block's exit flow and memory against the ledger's outcome r from T. -/
def iaBM {E : Env} {O : Nat → Prop} (H : Host E O) (T : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (fl : Flow) (m : Mem) : Prop :=
  match r with
  | (.ok, T') => fl = .normal ∧ H.Rel m T'
  | (.stop (.revert n), _) => ∃ v : Word, fl = .ret v ∧ errCode n = some v ∧ H.Rel m T
  | _ => False

/-- Q holds at every exit that matches r. -/
def iaGood {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (σ : State) (m1 : Mem)
    (T : Ledger.Store) (Q : Post Flow) (r : Ledger.Outcome × Ledger.Store) : Prop :=
  ∀ fl m cv cr, Ag (Own M.wb M.fl a.toNat) M.wb m1 m → iaBM H T r fl m → Q (.ok fl) (bst σ M.w a cv m cr)

theorem ia_good_B {E : Env} {M : Mod E} {a : Word} {H : Host E (Own M.wb M.fl a.toNat)} {σ : State} {m1 : Mem}
    {T : Ledger.Store} {Q : Post Flow} {r : Ledger.Outcome × Ledger.Store} (h : iaGood M H σ m1 T Q r) :
    iaGood M H σ m1 T (IaB E [] Q) r := by
  intro fl m cv cr hG hB
  have hq := h fl m cv cr hG hB
  cases fl with
  | normal => exact (wp_nil E _ _).2 hq
  | _ => exact hq

/-- Unfold the state and step through the plain statements. -/
syntax "ia_steps" : tactic
macro_rules
  | `(tactic| ia_steps) => `(tactic| ((try simp only [bst]); repeat sx_step))

theorem ia_nil {E : Env} {L : List Stmt} {s : State} {Q : Post Flow} (h : Wp E (.stmts (L ++ [])) s Q) :
    Wp E (.stmts L) s Q := by
  simpa only [List.append_nil] using h

section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- The return when the existence check's condition held (c = 1). -/
theorem ia_R4 (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (k : Nat) (hk : k < 2 ^ 64) {rest : List Stmt} {Q : Post Flow}
    (hret : ¬ T.get (k, W m1 a.toNat, 0) < T.get (0, 0, 0) → ∀ m' cr', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Q (.ok (.ret 4)) (bst σ M.w a 0 m' cr'))
    (hcont : T.get (k, W m1 a.toNat, 0) < T.get (0, 0, 0) → ∀ m' cr' cv', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaR4 k ++ rest)) (bst σ M.w a 1 m cr) Q := by
  simp only [iaR4, iaC, iaIfC, iaRet, List.cons_append, List.nil_append]
  simp only [bst] at hret hcont ⊢
  ia_steps
  refine ia_sget M H hdep hR hG 1056 (by omega) k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG) (ia_vw M z1 hG) ?_
  intro m5 c5 hR5 hG5 hW5 _
  refine ia_sget M H hdep hR5 hG5 1088 (by omega) 0 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG5) (ia_vw M z1 hG5) ?_
  intro m6 c6 hR6 hG6 hW6 hF6
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dW M 1056 (by omega)) (ia_dW M 1088 (by omega))
    (by rw [ia_vW M 1056 (by omega), hF6 1056 (by omega) (by omega), hW5])
    (by rw [ia_vW M 1088 (by omega), hW6]) 0 ?_ ?_
  · intro hc3
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_zero] at hc3
    ia_steps
    exact hcont hc3 m6 c6 _ hR6 hG6
  · intro hc3
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_zero] at hc3
    ia_steps
    exact hret hc3 m6 c6 hR6 hG6

set_option maxRecDepth 8000 in
/-- No return when the condition failed (c = 0). -/
theorem ia_R4z {m : Mem} {cr : Bool} (k : Nat) {rest : List Stmt} {Q : Post Flow}
    (h : Wp E (.stmts rest) (bst σ M.w a 0 m cr) Q) :
    Wp E (.stmts (iaR4 k ++ rest)) (bst σ M.w a 0 m cr) Q := by
  simp only [iaR4, iaC, iaIfC, iaRet, List.cons_append, List.nil_append]
  simp only [bst] at h ⊢
  ia_steps
  exact h

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- The existence check's condition after the sub-policy x's read into w + 1088, then its return. -/
theorem ia_GRi (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (k : Nat) (hk : k < 2 ^ 64) (h25 : T.get (25, 0, 0) = 0) (hW : W m (M.wb + 1088) = T.get (k, W m1 a.toNat, 0))
    {rest : List Stmt} {Q : Post Flow}
    (hret : iaGF T (T.get (k, W m1 a.toNat, 0)) → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret 4)) (bst σ M.w a 0 m' cr'))
    (hcont : ¬ iaGF T (T.get (k, W m1 a.toNat, 0)) → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaGdIn k)) (bst σ M.w a 0 m cr) (IaB E (iaR4 k ++ rest) Q) := by
  simp only [iaGdIn, iaC, iaIfC, List.cons_append, List.nil_append]
  refine ia_sget M H hdep hR hG 1120 (by omega) 1 (by decide) (iaKE_Wm M 1088 (by omega)) (iaKE_w E σ M.w a)
    (by rw [ia_vW M 1088 (by omega), hW]) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1120 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1120 (by omega)) (ia_dw M) (by rw [ia_vW M 1120 (by omega), hW2]) (ia_vw M z1 hG2) 1 ?_ ?_
  case refine_2 =>
    intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    ia_steps
    exact ia_R4z M (k := k) (hcont (by simp only [iaGF]; omega) m2 c2 _ hR2 hG2)
  intro hc
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
  refine ia_sget M H hdep hR2 hG2 1152 (by omega) k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG2) (ia_vw M z1 hG2) ?_
  intro m3 c3 hR3 hG3 hW3 _
  refine ia_sget M H hdep hR3 hG3 1184 (by omega) 2 (by decide) (iaKE_Wm M 1152 (by omega)) (iaKE_w E σ M.w a)
    (by rw [ia_vW M 1152 (by omega), hW3]) (ia_vw M z1 hG3) ?_
  intro m4 c4 hR4 hG4 hW4 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1184 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1184 (by omega)) (ia_dw M) (by rw [ia_vW M 1184 (by omega), hW4]) (ia_vw M z1 hG4) 1 ?_ ?_
  case refine_2 =>
    intro hc2
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
    ia_steps
    exact ia_R4z M (k := k) (hcont (by simp only [iaGF]; omega) m4 c4 _ hR4 hG4)
  intro hc2
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
  ia_steps
  refine ia_R4 M H hA z1 hdep hR4 hG4 k hk ?_ ?_
  · intro hc3 m' cr' hR' hG'
    exact hret ⟨h25, hc, hc2, hc3⟩ m' cr' hR' hG'
  · intro hc3 m' cr' cv' hR' hG'
    exact hcont (by simp only [iaGF]; omega) m' cr' cv' hR' hG'

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- The existence check of the sub-policy at cell k, then its return. -/
theorem ia_GR (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (k : Nat) (hk : k < 2 ^ 64) (pf : Bool) {rest : List Stmt} {Q : Post Flow}
    (hret : iaGF T (T.get (k, W m1 a.toNat, 0)) → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret 4)) (bst σ M.w a 0 m' cr'))
    (hcont : ¬ iaGF T (T.get (k, W m1 a.toNat, 0)) → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaGd k pf ++ (iaR4 k ++ rest))) (bst σ M.w a cv m cr) Q := by
  simp only [iaGd, iaC, List.cons_append, List.nil_append]
  simp only [bst] at hret hcont ⊢
  ia_steps
  refine ia_sget M H hdep hR hG 1056 (by omega) 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1056 (by omega)) (ia_dw M) (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vw M z1 hG2) 1 ?_ ?_
  case refine_2 =>
    intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    ia_steps
    exact ia_R4z M (k := k) (hcont (by simp only [iaGF]; omega) m2 c2 _ hR2 hG2)
  intro hc
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
  try simp only [List.cons_append]
  refine ia_sget M H hdep hR2 hG2 1088 (by omega) k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG2) (ia_vw M z1 hG2) ?_
  intro m3 c3 hR3 hG3 hW3 _
  cases pf
  · simp only [Bool.false_eq_true, ite_false, List.nil_append]
    exact ia_GRi M H hA z1 hdep hR3 hG3 k hk hc hW3 hret hcont
  · simp only [ite_true, List.cons_append, List.nil_append]
    refine ia_spf M H hdep hR3 hG3 (iaKE_Wm M 1088 (by omega)) ?_
    intro m4 c4 hR4 hG4 hF4
    exact ia_GRi M H hA z1 hdep hR4 hG4 k hk hc (by rw [hF4 1088 (by omega), hW3]) hret hcont

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- The recipient's existence check with its type in the let-local at w + L, then its return. -/
theorem ia_GLR (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (L : Nat) (hL : 32 ≤ L ∧ L + 32 ≤ 544) {rest : List Stmt} {Q : Post Flow}
    (hret : iaGF T (T.get (5, W m1 a.toNat, 0)) → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret 4)) (bst σ M.w a 0 m' cr'))
    (hcont : ¬ iaGF T (T.get (5, W m1 a.toNat, 0)) → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaGL L ++ (iaR4 5 ++ rest))) (bst σ M.w a cv m cr) Q := by
  simp only [iaGL, iaC, List.cons_append, List.nil_append]
  simp only [bst] at hret hcont ⊢
  refine ia_sget M H hdep hR hG 1056 (by omega) 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_spf M H hdep hR2 hG2 (iaKE_Wm M 1056 (by omega)) ?_
  intro m3 c3 hR3 hG3 hF3
  refine ia_sget M H hdep hR3 hG3 1088 (by omega) 1 (by decide) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (by rw [ia_vW M 1056 (by omega), hF3 1056 (by omega), hW2]) (ia_vw M z1 hG3) ?_
  intro m4 c4 hR4 hG4 hW4 _
  refine ia_scopy M H hdep hR4 hG4 L hL 1088 (by omega) ?_
  intro m5 c5 hR5 hG5 hW5 _
  rw [hW4] at hW5
  ia_steps
  refine ia_sget M H hdep hR5 hG5 1056 (by omega) 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG5) (ia_vw M z1 hG5) ?_
  intro m6 c6 hR6 hG6 hW6 hF6
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1056 (by omega)) (ia_dw M) (by rw [ia_vW M 1056 (by omega), hW6]) (ia_vw M z1 hG6) 1 ?_ ?_
  case refine_2 =>
    intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    ia_steps
    exact ia_R4z M (k := 5) (hcont (by simp only [iaGF]; omega) m6 c6 _ hR6 hG6)
  intro hc
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M L (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M L (by omega)) (ia_dw M) (by rw [ia_vW M L (by omega), hF6 L (by omega) (by omega), hW5])
    (ia_vw M z1 hG6) 1 ?_ ?_
  case refine_2 =>
    intro hc1
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc1
    ia_steps
    exact ia_R4z M (k := 5) (hcont (by simp only [iaGF]; omega) m6 c6 _ hR6 hG6)
  intro hc1
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc1
  refine ia_sget M H hdep hR6 hG6 1088 (by omega) 5 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG6) (ia_vw M z1 hG6) ?_
  intro m7 c7 hR7 hG7 hW7 _
  refine ia_sget M H hdep hR7 hG7 1120 (by omega) 2 (by decide) (iaKE_Wm M 1088 (by omega)) (iaKE_w E σ M.w a)
    (by rw [ia_vW M 1088 (by omega), hW7]) (ia_vw M z1 hG7) ?_
  intro m8 c8 hR8 hG8 hW8 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1120 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1120 (by omega)) (ia_dw M) (by rw [ia_vW M 1120 (by omega), hW8]) (ia_vw M z1 hG8) 1 ?_ ?_
  case refine_2 =>
    intro hc2
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
    ia_steps
    exact ia_R4z M (k := 5) (hcont (by simp only [iaGF]; omega) m8 c8 _ hR8 hG8)
  intro hc2
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
  ia_steps
  refine ia_R4 M H hA z1 hdep hR8 hG8 5 (by decide) ?_ ?_
  · intro hc3 m' cr' hR' hG'
    exact hret ⟨hc, hc1, hc2, hc3⟩ m' cr' hR' hG'
  · intro hc3 m' cr' cv' hR' hG'
    exact hcont (by simp only [iaGF]; omega) m' cr' cv' hR' hG'

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- A simple policy's existence check, with its return. -/
theorem ia_SG (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {rest : List Stmt} {Q : Post Flow}
    (hret : iaGF T (W m1 a.toNat) → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret 4)) (bst σ M.w a 0 m' cr'))
    (hcont : ¬ iaGF T (W m1 a.toNat) → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaSG ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaSG, iaC, iaIfC, iaRet, List.cons_append, List.nil_append]
  simp only [bst] at hret hcont ⊢
  ia_steps
  refine ia_sget M H hdep hR hG 1056 (by omega) 25 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1056 (by omega)) (ia_dw M) (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vw M z1 hG2) 1 ?_ ?_
  case refine_2 =>
    intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    ia_steps
    exact hcont (by simp only [iaGF]; omega) m2 c2 _ hR2 hG2
  intro hc
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
  refine ia_sget M H hdep hR2 hG2 1088 (by omega) 1 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG2) (ia_vw M z1 hG2) ?_
  intro m3 c3 hR3 hG3 hW3 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1088 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1088 (by omega)) (ia_dw M) (by rw [ia_vW M 1088 (by omega), hW3]) (ia_vw M z1 hG3) 1 ?_ ?_
  case refine_2 =>
    intro hc1
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc1
    ia_steps
    exact hcont (by simp only [iaGF]; omega) m3 c3 _ hR3 hG3
  intro hc1
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc1
  refine ia_sget M H hdep hR3 hG3 1120 (by omega) 2 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG3) (ia_vw M z1 hG3) ?_
  intro m4 c4 hR4 hG4 hW4 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1120 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1120 (by omega)) (ia_dw M) (by rw [ia_vW M 1120 (by omega), hW4]) (ia_vw M z1 hG4) 1 ?_ ?_
  case refine_2 =>
    intro hc2
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
    ia_steps
    exact hcont (by simp only [iaGF]; omega) m4 c4 _ hR4 hG4
  intro hc2
  simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc2
  ia_steps
  refine ia_sget M H hdep hR4 hG4 1056 (by omega) 0 (by decide) (iaKE_w E σ M.w a) (iaKE_w E σ M.w a)
    (ia_vw M z1 hG4) (ia_vw M z1 hG4) ?_
  intro m5 c5 hR5 hG5 hW5 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_a E σ M.w a) (iaKE_Wm M 1056 (by omega))
    (ia_da M hA) (ia_dW M 1056 (by omega)) (ia_va M hA hG5) (by rw [ia_vW M 1056 (by omega), hW5]) 0 ?_ ?_
  · intro hc3
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_zero] at hc3
    ia_steps
    exact hcont (by simp only [iaGF]; omega) m5 c5 _ hR5 hG5
  · intro hc3
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_zero] at hc3
    ia_steps
    exact hret ⟨hc, hc1, hc2, hc3⟩ m5 c5 hR5 hG5

set_option maxRecDepth 8000 in
set_option maxHeartbeats 2000000 in
/-- A simple policy's type is at most 1, else return n. -/
theorem ia_K (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store}
    {m : Mem} {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (n : Nat) {rest : List Stmt} {Q : Post Flow}
    (hbad : ¬ T.get (1, W m1 a.toNat, 0) ≤ 1 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret (BitVec.ofNat 64 n))) (bst σ M.w a 0 m' cr'))
    (hok : T.get (1, W m1 a.toNat, 0) ≤ 1 → ∀ m' cr' cv', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (iaK n ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaK, iaC, iaIfC, iaRet, List.cons_append, List.nil_append]
  simp only [bst] at hbad hok ⊢
  ia_steps
  refine ia_sget M H hdep hR hG 1056 (by omega) 1 (by decide) (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_sset M H hdep hR2 hG2 1088 (by omega) 1 (by decide) ?_
  intro m3 c3 hR3 hG3 hW3 hF3
  refine ia_scmp M hdep .ne (Or.inr rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dW M 1056 (by omega)) (ia_dW M 1088 (by omega))
    (by rw [ia_vW M 1056 (by omega), hF3 1056 (by omega) (by omega), hW2])
    (by rw [ia_vW M 1088 (by omega), hW3]) 2 ?_ ?_
  · intro hc
    simp only [reduceCtorEq, ite_false, BitVec.reduceOfNat, t4_cmp_ne_two] at hc
    ia_steps
    exact hok hc m3 c3 _ hR3 hG3
  · intro hc
    simp only [reduceCtorEq, ite_false, BitVec.reduceOfNat, t4_cmp_ne_two] at hc
    ia_steps
    exact hbad hc m3 c3 hR3 hG3

end

end Gen0.T403
