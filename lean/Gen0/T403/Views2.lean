/-
  gen0's tip403_registry policy_data and set_receive_policy refine their ledger ops (as
  Gen0/T403/Views.lean's ops).
-/
import Gen0.T403.Views

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- policy_data as the ledger runs it. -/
def pdRes (S : Ledger.Store) (A0 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 1 then
    (if 2 ≤ A0 then
      (if A0 < S.get (0, 0, 0) then
        (if S.get (1, A0, 0) ≤ 1 then (.ok, (S.set (18, 0, 0) (S.get (1, A0, 0))).set (19, 0, 0) (S.get (2, A0, 0)))
        else (.stop (.revert "UnderOverflow"), S))
      else (.stop (.revert "PolicyNotFound"), S))
    else
      (if S.get (1, A0, 0) ≤ 1 then (.ok, (S.set (18, 0, 0) (S.get (1, A0, 0))).set (19, 0, 0) (S.get (2, A0, 0)))
      else (.stop (.revert "UnderOverflow"), S)))
  else if A0 < 2 then (.ok, (S.set (18, 0, 0) A0).set (19, 0, 0) 0)
  else
    if S.get (1, A0, 0) = 0 then
      if S.get (2, A0, 0) = 0 then
        if A0 < S.get (0, 0, 0) then
          (if S.get (1, A0, 0) ≤ 2 then (.ok, (S.set (18, 0, 0) (S.get (1, A0, 0))).set (19, 0, 0) (S.get (2, A0, 0)))
          else (.stop (.revert "InvalidPolicyType"), S))
        else (.stop (.revert "PolicyNotFound"), S)
      else
        (if S.get (1, A0, 0) ≤ 2 then (.ok, (S.set (18, 0, 0) (S.get (1, A0, 0))).set (19, 0, 0) (S.get (2, A0, 0)))
        else (.stop (.revert "InvalidPolicyType"), S))
    else
      (if S.get (1, A0, 0) ≤ 2 then (.ok, (S.set (18, 0, 0) (S.get (1, A0, 0))).set (19, 0, 0) (S.get (2, A0, 0)))
      else (.stop (.revert "InvalidPolicyType"), S))

theorem policy_data_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_policy_data args arrs S = pdRes S (args 0) := by
  rw [t4_runOp]; simp only [op_policy_data, pdRes]
  t4_run

set_option maxHeartbeats 2000000 in
theorem policy_data_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_policy_data" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_policy_data (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [policy_data_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.policy_data rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_policy_data, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 25, w, w); lr_set(w + 1088, 1); lr_cmp == 1: before T2
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m3, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m3 (M.wb + 1088) = 1 := by simpa using hW1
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
  by_cases hp : S.get (25, 0, 0) = 1
  case pos =>
    simp only [t4_cmp_eq_one, hp, ite_true]
    clear hW hW1
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a, w + 1056) != 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m4 (M.wb + 1056) = 2 := by simpa using hW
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
    rw [t4_arg0 hG hj1, a01, hW]
    by_cases h2 : 2 ≤ W σ.mem a.toNat
    case neg =>
      simp only [t4_cmp_ne_zero, h2, ite_false]
      clear hW
      repeat sx_step
      -- get(w + 1056, 1, a, w); lr_set(w + 1088, 1); lr_cmp != 2
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
      g0_norm hW
      g0_norm hF
      simp only [Post.bind_ok']
      rw [hw] at hW hF
      rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
      replace hG := t4_ag hG hF (by decide)
      clear hF
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, m11, _, rfl, hW1, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW1
      g0_norm hF
      rw [hw] at hW1 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW1 : W m11 (M.wb + 1088) = 1 := by simpa using hW1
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
      by_cases ht : S.get (1, W σ.mem a.toNat, 0) ≤ 1
      case neg =>
        simp only [t4_cmp_ne_two, ht, ite_false]
        repeat sx_step
        exact ⟨2, _, _, rfl, rfl, by rw [pdRes, if_pos hp, if_neg h2, if_neg ht]; exact ⟨rfl, hR⟩⟩
      simp only [t4_cmp_ne_two, ht, ite_true]
      clear hW1
      repeat sx_step
      -- put(18, w, w, w + 1056); get(w + 1056, 2, a, w); put(19, w, w, w + 1056)
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, hW] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
      g0_norm hW
      g0_norm hF
      simp only [Post.bind_ok']
      rw [hw] at hW hF
      rw [t4_arg0 hG hj1, a01, t4_z hG, hz1, Ledger.Store.get_set, if_neg (by simp)] at hW
      replace hG := t4_ag hG hF (by decide)
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, hW] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_pos hp, if_neg h2, if_pos ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_zero, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 0, w, w); lr_cmp(a, w + 1056) == 0
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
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
    rw [t4_arg0 hG hj1, a01, hW]
    by_cases h3 : W σ.mem a.toNat < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, h3, ite_false]
      repeat sx_step
      exact ⟨4, _, _, rfl, rfl, by rw [pdRes, if_pos hp, if_pos h2, if_neg h3]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, h3, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 1, a, w); lr_set(w + 1088, 1); lr_cmp != 2
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m11, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m11 (M.wb + 1088) = 1 := by simpa using hW1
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
    by_cases ht : S.get (1, W σ.mem a.toNat, 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      exact ⟨2, _, _, rfl, rfl, by rw [pdRes, if_pos hp, if_pos h2, if_pos h3, if_neg ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW1
    repeat sx_step
    -- put(18, w, w, w + 1056); get(w + 1056, 2, a, w); put(19, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1, Ledger.Store.get_set, if_neg (by simp)] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_pos hp, if_pos h2, if_pos h3, if_pos ht]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hp, ite_false]
  clear hW hW1
  repeat sx_step
  -- lr_set(w + 1056, 2); lr_cmp(a, w + 1056) == 0: a builtin
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m4 (M.wb + 1056) = 2 := by simpa using hW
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
  rw [t4_arg0 hG hj1, a01, hW]
  by_cases h2 : W σ.mem a.toNat < 2
  case pos =>
    simp only [t4_cmp_eq_zero, h2, ite_true]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, t4_arg0 hG hj1, a01] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_pos h2]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h2, ite_false]
  clear hW
  repeat sx_step
  -- get(w + 1056, 1, a, w); lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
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
  by_cases h3 : S.get (1, W σ.mem a.toNat, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, h3, ite_false]
    clear hW
    repeat sx_step
    -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp != 2
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m11, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m11 (M.wb + 1088) = 2 := by simpa using hW1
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
    by_cases ht : S.get (1, W σ.mem a.toNat, 0) ≤ 2
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      exact ⟨7, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_neg h3, if_neg ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW1
    repeat sx_step
    -- put(18, w, w, w + 1056); get(w + 1056, 2, a, w); put(19, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1, Ledger.Store.get_set, if_neg (by simp)] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_neg h3, if_pos ht]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h3, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1088, 2, a, w); lr_cmp(w + 1088, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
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
  by_cases h4 : S.get (2, W σ.mem a.toNat, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, h4, ite_false]
    clear hW
    repeat sx_step
    -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp != 2
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m11, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m11 (M.wb + 1088) = 2 := by simpa using hW1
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
    by_cases ht : S.get (1, W σ.mem a.toNat, 0) ≤ 2
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      exact ⟨7, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_pos h3, if_neg h4, if_neg ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    clear hW1
    repeat sx_step
    -- put(18, w, w, w + 1056); get(w + 1056, 2, a, w); put(19, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1, Ledger.Store.get_set, if_neg (by simp)] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_pos h3, if_neg h4, if_pos ht]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h4, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 0, w, w); lr_cmp(a, w + 1056) == 0
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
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
  rw [t4_arg0 hG hj1, a01, hW]
  by_cases h5 : W σ.mem a.toNat < S.get (0, 0, 0)
  case neg =>
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_pos h3, if_pos h4, if_neg h5]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h5, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp != 2
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m11, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m11 (M.wb + 1088) = 2 := by simpa using hW1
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
  by_cases ht : S.get (1, W σ.mem a.toNat, 0) ≤ 2
  case neg =>
    simp only [t4_cmp_ne_two, ht, ite_false]
    repeat sx_step
    exact ⟨7, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_pos h3, if_pos h4, if_pos h5, if_neg ht]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_two, ht, ite_true]
  clear hW1
  repeat sx_step
  -- put(18, w, w, w + 1056); get(w + 1056, 2, a, w); put(19, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1, Ledger.Store.get_set, if_neg (by simp)] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by rw [pdRes, if_neg hp, if_neg h2, if_pos h3, if_pos h4, if_pos h5, if_pos ht]; exact ⟨rfl, hR⟩⟩


/-- set_receive_policy's writes: the config word (sender policy and type T1, token filter and type
T2) and the recovery authority. -/
def srpTail (S : Ledger.Store) (A0 A1 T1 A2 T2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if A3 = 0 then
    (.ok, ((((((S.set (7, A0, 0) 1).set (8, A0, 0) A1).set (9, A0, 0) T1).set (10, A0, 0) A2).set
      (11, A0, 0) T2).set (12, A0, 0) 0).set (13, A0, 0) 0)
  else if A3 = A0 then
    (.ok, ((((((S.set (7, A0, 0) 1).set (8, A0, 0) A1).set (9, A0, 0) T1).set (10, A0, 0) A2).set
      (11, A0, 0) T2).set (12, A0, 0) 1).set (13, A0, 0) 0)
  else
    (.ok, ((((((S.set (7, A0, 0) 1).set (8, A0, 0) A1).set (9, A0, 0) T1).set (10, A0, 0) A2).set
      (11, A0, 0) T2).set (12, A0, 0) 2).set (13, A0, 0) A3)

/-- set_receive_policy as the ledger runs it. -/
def srpRes (S : Ledger.Store) (A0 A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (21, A0, 0) = 0 then
    if S.get (22, A3, 0) = 0 then
      if 2 ≤ A1 then
        if A1 < S.get (0, 0, 0) then
          if S.get (1, A1, 0) ≤ 1 then
            if 2 ≤ A2 then
              if A2 < S.get (0, 0, 0) then
                if S.get (1, A2, 0) ≤ 1 then srpTail S A0 A1 (S.get (1, A1, 0)) A2 (S.get (1, A2, 0)) A3
                else (.stop (.revert "InvalidReceivePolicyType"), S)
              else (.stop (.revert "PolicyNotFound"), S)
            else srpTail S A0 A1 (S.get (1, A1, 0)) A2 A2 A3
          else (.stop (.revert "InvalidReceivePolicyType"), S)
        else (.stop (.revert "PolicyNotFound"), S)
      else
        if 2 ≤ A2 then
          if A2 < S.get (0, 0, 0) then
            if S.get (1, A2, 0) ≤ 1 then srpTail S A0 A1 A1 A2 (S.get (1, A2, 0)) A3
            else (.stop (.revert "InvalidReceivePolicyType"), S)
          else (.stop (.revert "PolicyNotFound"), S)
        else srpTail S A0 A1 A1 A2 A2 A3
    else (.stop (.revert "InvalidRecoveryAuthority"), S)
  else (.stop (.revert "VirtualAddressNotAllowed"), S)

theorem set_receive_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_set_receive_policy args arrs S =
      srpRes S (args 0) (args 1) (args 2) (args 3) := by
  rw [t4_runOp]; simp only [op_set_receive_policy, srpRes, srpTail]
  t4_run

set_option maxHeartbeats 2000000 in
theorem set_receive_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_set_receive_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_set_receive_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [set_receive_policy_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.set_receive_policy rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_set_receive_policy, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 21, a, w): not virtual
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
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
  by_cases hv : S.get (21, W σ.mem a.toNat, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, hv, ite_false]
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, by rw [srpRes, if_neg hv]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hv, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 22, a + 96, w): a valid recovery authority
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
  by_cases hi : S.get (22, W σ.mem (a.toNat + 96), 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, hi, ite_false]
    repeat sx_step
    exact ⟨8, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_neg hi]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hi, ite_true]
  clear hW
  repeat sx_step
  -- lr_set(w + 1056, 2); lr_cmp(a + 32, w + 1056) != 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m4 (M.wb + 1056) = 2 := by simpa using hW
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
  by_cases h1 : 2 ≤ W σ.mem (a.toNat + 32)
  case pos =>
    simp only [t4_cmp_ne_zero, h1, ite_true]
    clear hW
    repeat sx_step
    -- pfresh; get(w + 1056, 0, w, w); lr_cmp(a + 32, w + 1056) == 0
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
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
    by_cases h2 : W σ.mem (a.toNat + 32) < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, h2, ite_false]
      repeat sx_step
      exact ⟨4, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_neg h2]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 1, a + 32, w); lr_copy(w + 32, w + 1056); lr_set(w + 1056, 1); lr_cmp != 2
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
    refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m8, _, rfl, hT1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hT1
    g0_norm hF
    rw [hw] at hT1 hF
    rw [hW] at hT1
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m9 (M.wb + 1056) = 1 := by simpa using hW
    replace hT1 := (t4_Wf hF (by decide)).trans hT1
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
    rw [hT1, hW]
    by_cases h3 : S.get (1, W σ.mem (a.toNat + 32), 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, h3, ite_false]
      repeat sx_step
      exact ⟨9, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_neg h3]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, h3, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a + 64, w + 1056) != 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m10 (M.wb + 1056) = 2 := by simpa using hW
    replace hT1 := (t4_Wf hF (by decide)).trans hT1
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
    by_cases h4 : 2 ≤ W σ.mem (a.toNat + 64)
    case neg =>
      simp only [t4_cmp_ne_zero, h4, ite_false]
      repeat sx_step
      -- lr_set(w + 1056, 1); the config word's puts (7 .. 11)
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, p0, _, rfl, hW1, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW1
      g0_norm hF
      rw [hw] at hW1 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW1 : W p0 (M.wb + 1056) = 1 := by simpa using hW1
      replace hT1 := (t4_Wf hF (by decide)).trans hT1
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro _
        g0_norm_goal
        rw [hw, hW1]
        exact Nat.le_refl 1
      rintro o τ ⟨⟨r, rfl⟩, p1, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW1] at hR
      replace hT1 := (t4_Wk hF (by decide)).trans hT1
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, p2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
      replace hT1 := (t4_Wk hF (by decide)).trans hT1
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, p3, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hT1] at hR
      replace hT1 := (t4_Wk hF (by decide)).trans hT1
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, p4, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hT1 := (t4_Wk hF (by decide)).trans hT1
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, p5, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hT1 := (t4_Wk hF (by decide)).trans hT1
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      -- the recovery authority: none, the sender or a third party
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
      by_cases h7 : W σ.mem (a.toNat + 96) = 0
      case pos =>
        rw [if_pos ((t4_cmp_eq_one _ _).2 h7)]
        repeat sx_step
        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
        · t4_side
        · intro h; simp [BoolSt] at h
        rintro o τ ⟨⟨r, rfl⟩, n1, _, rfl, hR, hF⟩
        g0_norm hR
        simp only [Post.bind_ok']
        rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
        replace hG := hG.keep hF
        clear hF
        repeat sx_step
        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
        · t4_side
        · intro h; simp [BoolSt] at h
        rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
        g0_norm hR
        simp only [Post.bind_ok']
        rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
        replace hG := hG.keep hF
        clear hF
        repeat sx_step
        exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_neg h4, srpTail, if_pos h7]; exact ⟨rfl, hR⟩⟩
      rw [if_neg (fun h => h7 ((t4_cmp_eq_one _ _).1 h))]
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [t4_arg hG hj1 96 (by decide), a31, t4_arg0 hG hj1, a01]
      by_cases h8 : W σ.mem (a.toNat + 96) = W σ.mem a.toNat
      case pos =>
        rw [if_pos ((t4_cmp_eq_one _ _).2 h8)]
        repeat sx_step
        refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
        · t4_side
        · t4_side
        rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
        simp only [Post.bind_ok']
        g0_norm hW
        g0_norm hF
        rw [hw] at hW hF
        replace hR := t4_rel H hR hF (by decide)
        replace hG := t4_agf hG hF (by decide)
        replace hW : W n1 (M.wb + 1056) = 1 := by simpa using hW
        clear hF
        repeat sx_step
        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
        · t4_side
        · intro h; simp [BoolSt] at h
        rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
        g0_norm hR
        simp only [Post.bind_ok']
        rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
        replace hG := hG.keep hF
        clear hF
        repeat sx_step
        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
        · t4_side
        · intro h; simp [BoolSt] at h
        rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
        g0_norm hR
        simp only [Post.bind_ok']
        rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
        replace hG := hG.keep hF
        clear hF
        repeat sx_step
        exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_neg h4, srpTail, if_neg h7, if_pos h8]; exact ⟨rfl, hR⟩⟩
      rw [if_neg (fun h => h8 ((t4_cmp_eq_one _ _).1 h))]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW : W n1 (M.wb + 1056) = 2 := by simpa using hW
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_neg h4, srpTail, if_neg h7, if_neg h8]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_zero, h4, ite_true]
    repeat sx_step
    refine (H.pfresh _ _ hR ?_).mono ?_
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hT1 := (t4_Wo hF (by decide) (by decide)).trans hT1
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
    by_cases h5 : W σ.mem (a.toNat + 64) < S.get (0, 0, 0)
    case neg =>
      simp only [t4_cmp_eq_zero, h5, ite_false]
      repeat sx_step
      exact ⟨4, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_pos h4, if_neg h5]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_zero, h5, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hW
    replace hT1 := (t4_Wo hF (by decide) (by decide)).trans hT1
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m14, _, rfl, hT2, hF⟩
    simp only [Post.bind_ok']
    g0_norm hT2
    g0_norm hF
    rw [hw] at hT2 hF
    rw [hW] at hT2
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hT1 := (t4_Wf hF (by decide)).trans hT1
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m15 (M.wb + 1056) = 1 := by simpa using hW
    replace hT1 := (t4_Wf hF (by decide)).trans hT1
    replace hT2 := (t4_Wf hF (by decide)).trans hT2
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
    rw [hT2, hW]
    by_cases h6 : S.get (1, W σ.mem (a.toNat + 64), 0) ≤ 1
    case neg =>
      simp only [t4_cmp_ne_two, h6, ite_false]
      repeat sx_step
      exact ⟨9, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_pos h4, if_pos h5, if_neg h6]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, h6, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 1); the config word's puts (7 .. 11)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, p0, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W p0 (M.wb + 1056) = 1 := by simpa using hW1
    replace hT1 := (t4_Wf hF (by decide)).trans hT1
    replace hT2 := (t4_Wf hF (by decide)).trans hT2
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro _
      g0_norm_goal
      rw [hw, hW1]
      exact Nat.le_refl 1
    rintro o τ ⟨⟨r, rfl⟩, p1, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW1] at hR
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hT2 := (t4_Wk hF (by decide)).trans hT2
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hT2 := (t4_Wk hF (by decide)).trans hT2
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p3, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hT1] at hR
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hT2 := (t4_Wk hF (by decide)).trans hT2
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p4, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hT2 := (t4_Wk hF (by decide)).trans hT2
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p5, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hT2] at hR
    replace hT1 := (t4_Wk hF (by decide)).trans hT1
    replace hT2 := (t4_Wk hF (by decide)).trans hT2
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- the recovery authority: none, the sender or a third party
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
    by_cases h7 : W σ.mem (a.toNat + 96) = 0
    case pos =>
      rw [if_pos ((t4_cmp_eq_one _ _).2 h7)]
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n1, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_pos h4, if_pos h5, if_pos h6, srpTail, if_pos h7]; exact ⟨rfl, hR⟩⟩
    rw [if_neg (fun h => h7 ((t4_cmp_eq_one _ _).1 h))]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, t4_arg0 hG hj1, a01]
    by_cases h8 : W σ.mem (a.toNat + 96) = W σ.mem a.toNat
    case pos =>
      rw [if_pos ((t4_cmp_eq_one _ _).2 h8)]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW : W n1 (M.wb + 1056) = 1 := by simpa using hW
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_pos h4, if_pos h5, if_pos h6, srpTail, if_neg h7, if_pos h8]; exact ⟨rfl, hR⟩⟩
    rw [if_neg (fun h => h8 ((t4_cmp_eq_one _ _).1 h))]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W n1 (M.wb + 1056) = 2 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_pos h1, if_pos h2, if_pos h3, if_pos h4, if_pos h5, if_pos h6, srpTail, if_neg h7, if_neg h8]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_zero, h1, ite_false]
  clear hW
  repeat sx_step
  -- lr_set(w + 1056, 2); lr_cmp(a + 64, w + 1056) != 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m10 (M.wb + 1056) = 2 := by simpa using hW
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
  by_cases h4 : 2 ≤ W σ.mem (a.toNat + 64)
  case neg =>
    simp only [t4_cmp_ne_zero, h4, ite_false]
    repeat sx_step
    -- lr_set(w + 1056, 1); the config word's puts (7 .. 11)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, p0, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W p0 (M.wb + 1056) = 1 := by simpa using hW1
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro _
      g0_norm_goal
      rw [hw, hW1]
      exact Nat.le_refl 1
    rintro o τ ⟨⟨r, rfl⟩, p1, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p3, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p4, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, p5, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- the recovery authority: none, the sender or a third party
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
    by_cases h7 : W σ.mem (a.toNat + 96) = 0
    case pos =>
      rw [if_pos ((t4_cmp_eq_one _ _).2 h7)]
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n1, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_neg h4, srpTail, if_pos h7]; exact ⟨rfl, hR⟩⟩
    rw [if_neg (fun h => h7 ((t4_cmp_eq_one _ _).1 h))]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 96 (by decide), a31, t4_arg0 hG hj1, a01]
    by_cases h8 : W σ.mem (a.toNat + 96) = W σ.mem a.toNat
    case pos =>
      rw [if_pos ((t4_cmp_eq_one _ _).2 h8)]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW : W n1 (M.wb + 1056) = 1 := by simpa using hW
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_neg h4, srpTail, if_neg h7, if_pos h8]; exact ⟨rfl, hR⟩⟩
    rw [if_neg (fun h => h8 ((t4_cmp_eq_one _ _).1 h))]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W n1 (M.wb + 1056) = 2 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_neg h4, srpTail, if_neg h7, if_neg h8]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_zero, h4, ite_true]
  repeat sx_step
  refine (H.pfresh _ _ hR ?_).mono ?_
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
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
  by_cases h5 : W σ.mem (a.toNat + 64) < S.get (0, 0, 0)
  case neg =>
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_pos h4, if_neg h5]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h5, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m14, _, rfl, hT2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hT2
  g0_norm hF
  rw [hw] at hT2 hF
  rw [hW] at hT2
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m15 (M.wb + 1056) = 1 := by simpa using hW
  replace hT2 := (t4_Wf hF (by decide)).trans hT2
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
  rw [hT2, hW]
  by_cases h6 : S.get (1, W σ.mem (a.toNat + 64), 0) ≤ 1
  case neg =>
    simp only [t4_cmp_ne_two, h6, ite_false]
    repeat sx_step
    exact ⟨9, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_pos h4, if_pos h5, if_neg h6]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_two, h6, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1); the config word's puts (7 .. 11)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, p0, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W p0 (M.wb + 1056) = 1 := by simpa using hW1
  replace hT2 := (t4_Wf hF (by decide)).trans hT2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW1]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, p1, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW1] at hR
  replace hT2 := (t4_Wk hF (by decide)).trans hT2
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, p2, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
  replace hT2 := (t4_Wk hF (by decide)).trans hT2
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, p3, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
  replace hT2 := (t4_Wk hF (by decide)).trans hT2
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, p4, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
  replace hT2 := (t4_Wk hF (by decide)).trans hT2
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, p5, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hT2] at hR
  replace hT2 := (t4_Wk hF (by decide)).trans hT2
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- the recovery authority: none, the sender or a third party
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
  by_cases h7 : W σ.mem (a.toNat + 96) = 0
  case pos =>
    rw [if_pos ((t4_cmp_eq_one _ _).2 h7)]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n1, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_pos h4, if_pos h5, if_pos h6, srpTail, if_pos h7]; exact ⟨rfl, hR⟩⟩
  rw [if_neg (fun h => h7 ((t4_cmp_eq_one _ _).1 h))]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 96 (by decide), a31, t4_arg0 hG hj1, a01]
  by_cases h8 : W σ.mem (a.toNat + 96) = W σ.mem a.toNat
  case pos =>
    rw [if_pos ((t4_cmp_eq_one _ _).2 h8)]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W n1 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_pos h4, if_pos h5, if_pos h6, srpTail, if_neg h7, if_pos h8]; exact ⟨rfl, hR⟩⟩
  rw [if_neg (fun h => h8 ((t4_cmp_eq_one _ _).1 h))]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, n1, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W n1 (M.wb + 1056) = 2 := by simpa using hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, n2, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, n3, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, hz1, t4_arg hG hj1 96 (by decide), a31] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by rw [srpRes, if_pos hv, if_pos hi, if_neg h1, if_pos h4, if_pos h5, if_pos h6, srpTail, if_neg h7, if_neg h8]; exact ⟨rfl, hR⟩⟩

end Gen0.T403
