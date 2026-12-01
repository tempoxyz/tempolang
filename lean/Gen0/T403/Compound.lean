/-
  gen0's tip403_registry create_compound_policy refines its ledger op (as Gen0/T403/Views.lean's
  ops): each of its three policy ids is checked (vB), then the policy is written at the counter.
-/
import Gen0.T403.Views

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- One policy id's check: a builtin (below 2) passes; otherwise it exists and is simple. -/
def vB (S : Ledger.Store) (p : Nat) (X : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if 2 ≤ p then
    if p < S.get (0, 0, 0) then
      if S.get (1, p, 0) ≤ 1 then
        if S.get (1, p, 0) = 0 then
          if S.get (2, p, 0) = 0 then (if p < S.get (0, 0, 0) then X else (.stop (.revert "PolicyNotFound"), S)) else X
        else X
      else (.stop (.revert "PolicyNotSimple"), S)
    else (.stop (.revert "PolicyNotFound"), S)
  else X

/-- The check passes. -/
def vOK (S : Ledger.Store) (p : Nat) : Prop := 2 ≤ p → p < S.get (0, 0, 0) ∧ S.get (1, p, 0) ≤ 1

theorem vB_ok {S : Ledger.Store} {p : Nat} (X : Ledger.Outcome × Ledger.Store) (h : vOK S p) : vB S p X = X := by
  unfold vB
  by_cases hq : 2 ≤ p
  · obtain ⟨hc, ht⟩ := h hq
    by_cases h0 : S.get (1, p, 0) = 0 <;> by_cases hd : S.get (2, p, 0) = 0 <;>
      simp only [hq, hc, ht, h0, hd, Nat.zero_le, ite_true, ite_false]
  · simp only [hq, ite_false]

theorem vB_nf {S : Ledger.Store} {p : Nat} (X : Ledger.Outcome × Ledger.Store) (hq : 2 ≤ p) (hc : ¬ p < S.get (0, 0, 0)) :
    vB S p X = (.stop (.revert "PolicyNotFound"), S) := by
  simp only [vB, hq, hc, ite_true, ite_false]

theorem vB_ns {S : Ledger.Store} {p : Nat} (X : Ledger.Outcome × Ledger.Store) (hq : 2 ≤ p) (hc : p < S.get (0, 0, 0))
    (ht : ¬ S.get (1, p, 0) ≤ 1) : vB S p X = (.stop (.revert "PolicyNotSimple"), S) := by
  simp only [vB, hq, hc, ht, ite_true, ite_false]

/-- The writes: the compound policy at FIRST_POLICY_ID or at the counter. -/
def ccTail (S : Ledger.Store) (A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (0, 0, 0) < 2 then
    (.ok, ((((((S.set (0, 0, 0) 3).set (1, 2, 0) 2).set (2, 2, 0) 0).set (4, 2, 0) A1).set (5, 2, 0) A2).set
      (6, 2, 0) A3).set (20, 0, 0) 2)
  else if S.get (0, 0, 0) < 18446744073709551615 then
    (if S.get (0, 0, 0) + 1 < 2 ^ 256 then
      (.ok, ((((((S.set (20, 0, 0) (S.get (0, 0, 0))).set (1, S.get (0, 0, 0), 0) 2).set (2, S.get (0, 0, 0), 0) 0).set
        (4, S.get (0, 0, 0), 0) A1).set (5, S.get (0, 0, 0), 0) A2).set (6, S.get (0, 0, 0), 0) A3).set (0, 0, 0)
        (S.get (0, 0, 0) + 1))
    else (.stop .overflow, S))
  else (.stop (.revert "UnderOverflow"), S)

/-- create_compound_policy as the ledger runs it. -/
def ccRes (S : Ledger.Store) (A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  vB S A1 (vB S A2 (vB S A3 (ccTail S A1 A2 A3)))

theorem create_compound_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_create_compound_policy args arrs S =
      ccRes S (args 1) (args 2) (args 3) := by
  rw [t4_runOp]; simp only [op_create_compound_policy, ccRes, vB, ccTail]
  by_cases h : S.get (0, 0, 0) + 1 < 2 ^ 256 <;> t4_run

set_option maxHeartbeats 2000000 in
theorem create_compound_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_create_compound_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_create_compound_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [create_compound_policy_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.create_compound_policy rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_create_compound_policy, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have k576 : W m1 (M.wb + 576) = 2 := by
    have := hC 1 (by decide)
    simpa [cval, cw, Nat.add_assoc] using this
  -- policy 1: an existing simple policy (when not builtin)
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ vOK S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m2, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m2 (M.wb + 1056) = 2 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    by_cases hq : 2 ≤ W σ.mem (a.toNat + 32)
    case neg =>
      simp only [t4_cmp_ne_zero, hq, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, fun h => absurd h hq⟩
    simp only [t4_cmp_ne_zero, hq, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    by_cases hc : W σ.mem (a.toNat + 32) < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, hc, ite_false]
      repeat sx_step
      t4_ret ⟨4, _, _, rfl, rfl, by rw [ccRes, vB_nf _ hq hc]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, hc, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m6 (M.wb + 1088) = 1 := by simpa using hW1
    replace hW := (t4_Wf hF (by decide)).trans hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, hW1]
    by_cases ht : S.get (1, W σ.mem (a.toNat + 32), 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      t4_ret ⟨5, _, _, rfl, rfl, by rw [ccRes, vB_ns _ hq hc ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW hW1
    repeat sx_step
    have hok : vOK S (W σ.mem (a.toNat + 32)) := fun _ => ⟨hc, ht⟩
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases h0 : S.get (1, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h0, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, h0, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases hd : S.get (2, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, hd, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, hd, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    simp only [t4_cmp_eq_zero, hc, ite_true]
    repeat sx_step
    t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hv1⟩
  simp only [bst]
  -- policy 2: an existing simple policy (when not builtin)
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ vOK S (W σ.mem (a.toNat + 64))) ?_ ?_
  · repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m2, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m2 (M.wb + 1056) = 2 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 64 (by decide), a21, hW]
    by_cases hq : 2 ≤ W σ.mem (a.toNat + 64)
    case neg =>
      simp only [t4_cmp_ne_zero, hq, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, fun h => absurd h hq⟩
    simp only [t4_cmp_ne_zero, hq, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 64 (by decide), a21, hW]
    by_cases hc : W σ.mem (a.toNat + 64) < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, hc, ite_false]
      repeat sx_step
      t4_ret ⟨4, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_nf _ hq hc]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, hc, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m6 (M.wb + 1088) = 1 := by simpa using hW1
    replace hW := (t4_Wf hF (by decide)).trans hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, hW1]
    by_cases ht : S.get (1, W σ.mem (a.toNat + 64), 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      t4_ret ⟨5, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ns _ hq hc ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW hW1
    repeat sx_step
    have hok : vOK S (W σ.mem (a.toNat + 64)) := fun _ => ⟨hc, ht⟩
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases h0 : S.get (1, W σ.mem (a.toNat + 64), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h0, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, h0, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases hd : S.get (2, W σ.mem (a.toNat + 64), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, hd, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, hd, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 64 (by decide), a21, hW]
    simp only [t4_cmp_eq_zero, hc, ite_true]
    repeat sx_step
    t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hv2⟩
  simp only [bst]
  -- policy 3: an existing simple policy (when not builtin)
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ vOK S (W σ.mem (a.toNat + 96))) ?_ ?_
  · repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m2, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m2 (M.wb + 1056) = 2 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, hW]
    by_cases hq : 2 ≤ W σ.mem (a.toNat + 96)
    case neg =>
      simp only [t4_cmp_ne_zero, hq, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, fun h => absurd h hq⟩
    simp only [t4_cmp_ne_zero, hq, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, hW]
    by_cases hc : W σ.mem (a.toNat + 96) < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, hc, ite_false]
      repeat sx_step
      t4_ret ⟨4, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ok _ hv2, vB_nf _ hq hc]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, hc, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m6 (M.wb + 1088) = 1 := by simpa using hW1
    replace hW := (t4_Wf hF (by decide)).trans hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, hW1]
    by_cases ht : S.get (1, W σ.mem (a.toNat + 96), 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      t4_ret ⟨5, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ok _ hv2, vB_ns _ hq hc ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW hW1
    repeat sx_step
    have hok : vOK S (W σ.mem (a.toNat + 96)) := fun _ => ⟨hc, ht⟩
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases h0 : S.get (1, W σ.mem (a.toNat + 96), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h0, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, h0, ite_true]
    clear hW
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases hd : S.get (2, W σ.mem (a.toNat + 96), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, hd, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
    simp only [t4_cmp_eq_one, hd, ite_true]
    clear hW
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, hW]
    simp only [t4_cmp_eq_zero, hc, ite_true]
    repeat sx_step
    t4_inv ⟨_, _, _, rfl, hR, hG, hok⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hv3⟩
  simp only [bst]
  repeat sx_step
  -- pfresh; get(w + 1056, 0, w, w); lr_set(w + 1088, 2); lr_cmp == 0
  refine (H.pfresh _ _ hR ?_).mono ?_
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m5 (M.wb + 1088) = 2 := by simpa using hW1
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW1]
  by_cases hc : S.get (0, 0, 0) < 2
  case pos =>
    simp only [t4_cmp_eq_zero, hc, ite_true]
    clear hW1
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW2, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW2
    g0_norm hF
    rw [hw] at hW2 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW2 : W m6 (M.wb + 1088) = 3 := by simpa using hW2
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW2] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m8, _, rfl, hW3, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW3
    g0_norm hF
    rw [hw] at hW3 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW3 : W m8 (M.wb + 1088) = 2 := by simpa using hW3
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, hW3] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m14, _, rfl, hW4, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF
    rw [hw] at hW4 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW4 : W m14 (M.wb + 1088) = 2 := by simpa using hW4
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m15, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW4] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ok _ hv2, vB_ok _ hv3, ccTail, if_pos hc]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, hc, ite_false]
  clear hW1
  repeat sx_step
  -- lr_set(w + 1088, U64_MAX); lr_cmp == 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m6, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m6 (M.wb + 1088) = 18446744073709551615 := by simpa using hW2
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW2]
  by_cases hu : S.get (0, 0, 0) < 18446744073709551615
  case neg =>
    simp only [t4_cmp_eq_zero, hu, ite_false]
    repeat sx_step
    exact ⟨2, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ok _ hv2, vB_ok _ hv3, ccTail, if_neg hc, if_neg hu]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, hu, ite_true]
  clear hW2
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m8, _, rfl, hW3, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF
  rw [hw] at hW3 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW3 : W m8 (M.wb + 1088) = 2 := by simpa using hW3
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, hW3] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m13b, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m13b (M.wb + 1088) = 1 := by simpa using hW4
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m14, _, rfl, hWa, hF⟩
  simp only [Post.bind_ok']
  g0_norm hWa
  g0_norm hF
  rw [hw] at hWa hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  g0_norm_goal
  rw [hw, hW, hW4]
  have hlt : ¬ 2 ^ 256 ≤ S.get (0, 0, 0) + 1 := by omega
  rw [hW, hW4, Nat.mod_eq_of_lt (by omega)] at hWa
  simp only [hlt, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, eq_self_iff_true, not_true_eq_false]
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m15, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hWa] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by rw [ccRes, vB_ok _ hv1, vB_ok _ hv2, vB_ok _ hv3, ccTail, if_neg hc, if_pos hu, if_pos (by omega)]; exact ⟨rfl, hR⟩⟩

end Gen0.T403
