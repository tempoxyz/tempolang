/-
  gen0's nonce ops (increment_nonce, get_nonce, check_and_mark_expiring_nonce)
  refine their ledger ops.
-/
import Gen0.Nonce.Base

set_option linter.unusedSimpArgs false

namespace Gen0.Nonce
open Tl0

set_option maxHeartbeats 400000 in
theorem get_nonce_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_nonce_get_nonce" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.nonce op_get_nonce (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.get_nonce rfl (by omega)
  simp only [g0_tlg_nonce_get_nonce]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_cmp(a + 32, w) != 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a11, z1, Gen0.cmpCode_zero]
  by_cases h1 : A1 = 0
  case pos =>
    simp only [h1, ite_true]
    repeat sx_step
    refine ⟨7, m1, σ.carry, rfl, rfl, ?_⟩
    simp only [op_get_nonce]
    nc_close
  simp only [h1, ite_false]
  repeat sx_step
  -- get(w + 1056, nonces, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, a11] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by nc_ag), z1]
  repeat sx_step
  -- put(nonce_out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_nonce]
  nc_close

/-- lr_cmp(x, y) == 0 is x < y. -/
theorem ops_cmpCode_eq_zero (x y : Nat) : Gen0.cmpCode x y = 0#64 ↔ x < y := by
  unfold Gen0.cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

/-- lr_cmp(x, y) == 1 is x = y. -/
theorem ops_cmpCode_eq_one (x y : Nat) : Gen0.cmpCode x y = 1#64 ↔ x = y := by
  unfold Gen0.cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

/-- lr_cmp(x, y) == 2 is y < x. -/
theorem ops_cmpCode_eq_two (x y : Nat) : Gen0.cmpCode x y = 2#64 ↔ y < x := by
  unfold Gen0.cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

set_option maxHeartbeats 400000 in
theorem increment_nonce_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_nonce_increment_nonce" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.nonce op_increment_nonce (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.increment_nonce rfl (by omega)
  simp only [g0_tlg_nonce_increment_nonce]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_cmp(a + 32, w) != 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a11, z1, Gen0.cmpCode_zero]
  by_cases h1 : A1 = 0
  case pos =>
    simp only [h1, ite_true]
    repeat sx_step
    refine ⟨1, m1, σ.carry, rfl, rfl, ?_⟩
    simp only [op_increment_nonce]
    nc_close
  simp only [h1, ite_false]
  repeat sx_step
  -- get(w + 1056, nonces, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, a11] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by nc_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by nc_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by nc_ag), a11]
  generalize hN : S.get (0, A0, A1) = N at hW2
  repeat sx_step
  -- lr_set(w + 1088, U64_MAX)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  replace hW3 : W m3 (M.wb + 1088) = 18446744073709551615 := by simpa using hW3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by nc_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by nc_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by nc_ag), a11]
  have n3 : W m3 (M.wb + 1056) = N := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) == 0
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, n3, hW3]
  by_cases h2 : N < 18446744073709551615
  case neg =>
    simp only [ops_cmpCode_eq_zero, h2, ite_false]
    repeat sx_step
    refine ⟨2, m3, c3, rfl, rfl, ?_⟩
    simp only [op_increment_nonce]
    nc_close
  simp only [ops_cmpCode_eq_zero, h2, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  replace hW4 : W m4 (M.wb + 1056) = 1 := by simpa using hW4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  have a04 : W m4 a.toNat = A0 := by rw [hG4.W (by nc_ag), a01]
  have a14 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by nc_ag), a11]
  repeat sx_step
  -- get(w + 1088, nonces, a, a + 32)
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, a04, a14, hN] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have a05 : W m5 a.toNat = A0 := by rw [hG5.W (by nc_ag), a01]
  have a15 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by nc_ag), a11]
  have o5 : W m5 (M.wb + 1056) = 1 := by
    rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), hW4]
  repeat sx_step
  -- lr_add(w + 1120, w + 1088, w + 1056)
  refine (Gen0.lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  g0_norm_goal
  rw [hw, hW5, o5] at hW6
  rw [hw] at hF6
  rw [hw, hW5, o5]
  rw [Nat.mod_eq_of_lt (by omega)] at hW6
  simp only [show ¬ 2 ^ 256 ≤ N + 1 by omega, decide_false]
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have a06 : W m6 a.toNat = A0 := by rw [hG6.W (by nc_ag), a01]
  have a16 : W m6 (a.toNat + 32) = A1 := by rw [hG6.W (by nc_ag), a11]
  repeat sx_step
  -- put(nonces, a, a + 32, w + 1120)
  refine (H.put _ S _ _ _ _ hR6 ?_).mono ?_
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hR7
  rw [hw, a06, a16, hW6] at hR7
  repeat sx_step
  refine ⟨0, m7, c7, rfl, rfl, ?_⟩
  have hlt : N + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
  simp only [op_increment_nonce]
  nc_close

/-- Close a case: the ledger's run (with the op's body unfolded) against the code's result. -/
syntax "ops_close" : tactic
macro_rules
  | `(tactic| ops_close) => `(tactic| simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_nonce, Ledger.W256, Gen0.argv, bind, Except.bind, Ledger.Store.get_set,
      op_check_and_mark_expiring_nonce, List.drop, *])

set_option maxHeartbeats 1000000 in
/-- The op's last segment (from the ring write): the writes and the pointer's move. -/
theorem ops_cm_t2 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S S2 : Ledger.Store) (arrs : Nat → List Nat) (wr : Nat) (R : Ledger.Outcome × Ledger.Store)
    (m : Mem) (c : Bool) (cv : Word) (A0 A1 : Nat) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hz : W m M.wb = 0) (a0 : W m a.toNat = A0) (a1 : W m (a.toNat + 32) = A1) (hR : H.Rel m S2)
    (hA0 : W σ.mem a.toNat = A0) (hA1 : W σ.mem (a.toNat + 32) = A1)
    (hRun : R = match Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 6)
        { store := S2, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs := arrs, writes := wr } with
      | .ok c => (.ok, c.store) | .error e => (.stop e, S)) :
    Wp E (.stmts (g0_tlg_nonce_check_and_mark_expiring_nonce.body.drop 31))
      { mem := m, locals := [("c", cv), ("w", M.w), ("a", a)], carry := c, arenaCur := σ.arenaCur,
        depth := σ.depth + 1, events := σ.events }
      (Post.leave σ (OpPost H σ S R)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have hG0 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m
  simp only [g0_tlg_nonce_check_and_mark_expiring_nonce, List.drop]
  repeat sx_step
  -- get(w + 1056, ptr, w, w)
  refine (H.get _ S2 _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hW1, hF1⟩
  g0_norm hW1
  g0_norm hF1
  simp only [Post.bind_ok']
  rw [hw, hz] at hW1
  rw [hw] at hF1
  have hG1 := Ag.word hG0 hF1 (by omega)
  have z1 : W m1 M.wb = 0 := by rw [hG1.W (by nc_ag), hz]
  have a01 : W m1 a.toNat = A0 := by rw [hG1.W (by nc_ag), a0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [hG1.W (by nc_ag), a1]
  generalize hP : S2.get (3, 0, 0) = P at hW1
  repeat sx_step
  -- put(ring, w + 1056, w, a)
  refine (H.put _ S2 _ _ _ _ hR1 ?_).mono ?_
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hR2
  rw [hw, z1, hW1, a01] at hR2
  have hG2 := Ag.keep hG1 hF2
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by nc_ag), hz]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by nc_ag), a0]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by nc_ag), a1]
  repeat sx_step
  -- put(seen, a, w, a + 32)
  refine (H.put _ _ _ _ _ _ hR2 ?_).mono ?_
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, a02, a12] at hR3
  have hG3 := Ag.keep hG2 hF3
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by nc_ag), hz]
  generalize hS4 : (S2.set (2, P, 0) A0).set (1, A0, 0) A1 = S4 at hR3
  have g6 : S4.get (6, 0, 0) = S2.get (6, 0, 0) := by rw [← hS4]; simp [Ledger.Store.get_set]
  have g3 : S4.get (3, 0, 0) = P := by rw [← hS4]; simp [Ledger.Store.get_set, hP]
  repeat sx_step
  -- get(w + 1056, pre_t11, w, w)
  refine (H.get _ S4 _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, z3, g6] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by nc_ag), hz]
  generalize hPR : S2.get (6, 0, 0) = PR at hW4
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  replace hW5 : W m5 (M.wb + 1088) = 1 := by simpa using hW5
  have hR5 : H.Rel m5 S4 := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by nc_ag), hz]
  have n5 : W m5 (M.wb + 1056) = PR := by rw [W_congr fun x h1 h2 => hF5 x (by omega), hW4]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) == 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, n5, hW5]
  by_cases hpre : PR = 1
  · subst hpre
    simp only [ops_cmpCode_eq_one, ite_true]
    repeat sx_step
    -- get(w + 1056, ptr, w, w)
    refine (H.get _ S4 _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
    g0_norm hW6
    g0_norm hF6
    simp only [Post.bind_ok']
    rw [hw, z5, g3] at hW6
    rw [hw] at hF6
    have hG6 := Ag.word hG5 hF6 (by omega)
    have z6 : W m6 M.wb = 0 := by rw [hG6.W (by nc_ag), hz]
    repeat sx_step
    -- lr_set(w + 1088, 1)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hW7
    g0_norm hF7
    rw [hw] at hW7 hF7
    replace hW7 : W m7 (M.wb + 1088) = 1 := by simpa using hW7
    have hR7 : H.Rel m7 S4 := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
    have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
    have n7 : W m7 (M.wb + 1056) = P := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
    repeat sx_step
    -- lr_add(w + 1120, w + 1056, w + 1088)
    refine (Gen0.lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
    simp only [Post.bind_ok']
    g0_norm hW8
    g0_norm hF8
    g0_norm_goal
    rw [hw, n7, hW7] at hW8
    rw [hw] at hF8
    rw [hw, n7, hW7]
    by_cases hov : 2 ^ 256 ≤ P + 1
    · simp only [hov, decide_true]
      repeat sx_step
      refine ⟨Gen0.LR_FAULT, m8, c8, rfl, rfl, ?_⟩
      have hov' : ¬ P + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
      rw [hRun]
      ops_close
    simp only [hov, decide_false]
    rw [Nat.mod_eq_of_lt (by omega)] at hW8
    have hov' : P + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
    have hR8 : H.Rel m8 S4 := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
    have hG8 := Ag.word hG7 (fun x _ hx => hF8 x hx) (by omega)
    repeat sx_step
    -- lr_set(w + 1152, 300000)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
    simp only [Post.bind_ok']
    g0_norm hW9
    g0_norm hF9
    rw [hw] at hW9 hF9
    replace hW9 : W m9 (M.wb + 1152) = 300000 := by simpa using hW9
    have hR9 : H.Rel m9 S4 := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
    have hG9 := Ag.word hG8 (fun x _ hx => hF9 x hx) (by omega)
    have n9 : W m9 (M.wb + 1120) = P + 1 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), hW8]
    have z9 : W m9 M.wb = 0 := by rw [hG9.W (by nc_ag), hz]
    repeat sx_step
    -- lr_cmp(w + 1120, w + 1152) == 0
    refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, n9, hW9]
    by_cases hlt : P + 1 < 300000
    case neg =>
      simp only [ops_cmpCode_eq_zero, hlt, ite_false]
      repeat sx_step
      -- put(ptr, w, w, w)
      refine (H.put _ S4 _ _ _ _ hR9 ?_).mono ?_
      · nc_side
      rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
      simp only [Post.bind_ok']
      g0_norm hR10
      rw [hw, z9] at hR10
      repeat sx_step
      refine ⟨0, m10, c10, rfl, rfl, ?_⟩
      rw [hRun]
      ops_close
    simp only [ops_cmpCode_eq_zero, hlt, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 1)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hW10
    g0_norm hF10
    rw [hw] at hW10 hF10
    replace hW10 : W m10 (M.wb + 1056) = 1 := by simpa using hW10
    have hR10 : H.Rel m10 S4 := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
    have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
    have z10 : W m10 M.wb = 0 := by rw [hG10.W (by nc_ag), hz]
    repeat sx_step
    -- get(w + 1088, ptr, w, w)
    refine (H.get _ S4 _ _ _ _ hR10 ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
    g0_norm hW11
    g0_norm hF11
    simp only [Post.bind_ok']
    rw [hw, z10, g3] at hW11
    rw [hw] at hF11
    have hG11 := Ag.word hG10 hF11 (by omega)
    have o11 : W m11 (M.wb + 1056) = 1 := by
      rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
    repeat sx_step
    -- lr_add(w + 1120, w + 1088, w + 1056)
    refine (Gen0.lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hW12
    g0_norm hF12
    g0_norm_goal
    rw [hw, hW11, o11] at hW12
    rw [hw] at hF12
    rw [hw, hW11, o11]
    rw [Nat.mod_eq_of_lt (by omega)] at hW12
    simp only [hov, decide_false]
    have hR12 : H.Rel m12 S4 := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
    have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
    have z12 : W m12 M.wb = 0 := by rw [hG12.W (by nc_ag), hz]
    repeat sx_step
    -- put(ptr, w, w, w + 1120)
    refine (H.put _ S4 _ _ _ _ hR12 ?_).mono ?_
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m13, c13, rfl, hR13, hF13⟩
    simp only [Post.bind_ok']
    g0_norm hR13
    rw [hw, z12, hW12] at hR13
    repeat sx_step
    refine ⟨0, m13, c13, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
  · simp only [ops_cmpCode_eq_one, hpre, ite_false]
    repeat sx_step
    -- get(w + 1056, ptr, w, w)
    refine (H.get _ S4 _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
    g0_norm hW6
    g0_norm hF6
    simp only [Post.bind_ok']
    rw [hw, z5, g3] at hW6
    rw [hw] at hF6
    have hG6 := Ag.word hG5 hF6 (by omega)
    have z6 : W m6 M.wb = 0 := by rw [hG6.W (by nc_ag), hz]
    repeat sx_step
    -- lr_set(w + 1088, 1)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hW7
    g0_norm hF7
    rw [hw] at hW7 hF7
    replace hW7 : W m7 (M.wb + 1088) = 1 := by simpa using hW7
    have hR7 : H.Rel m7 S4 := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
    have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
    have n7 : W m7 (M.wb + 1056) = P := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
    repeat sx_step
    -- lr_add(w + 1120, w + 1056, w + 1088)
    refine (Gen0.lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
    simp only [Post.bind_ok']
    g0_norm hW8
    g0_norm hF8
    g0_norm_goal
    rw [hw, n7, hW7] at hW8
    rw [hw] at hF8
    rw [hw, n7, hW7]
    by_cases hov : 2 ^ 256 ≤ P + 1
    · simp only [hov, decide_true]
      repeat sx_step
      refine ⟨Gen0.LR_FAULT, m8, c8, rfl, rfl, ?_⟩
      have hov' : ¬ P + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
      rw [hRun]
      ops_close
    simp only [hov, decide_false]
    rw [Nat.mod_eq_of_lt (by omega)] at hW8
    have hov' : P + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
    have hR8 : H.Rel m8 S4 := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
    have hG8 := Ag.word hG7 (fun x _ hx => hF8 x hx) (by omega)
    repeat sx_step
    -- lr_set(w + 1152, 3000000)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
    simp only [Post.bind_ok']
    g0_norm hW9
    g0_norm hF9
    rw [hw] at hW9 hF9
    replace hW9 : W m9 (M.wb + 1152) = 3000000 := by simpa using hW9
    have hR9 : H.Rel m9 S4 := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
    have hG9 := Ag.word hG8 (fun x _ hx => hF9 x hx) (by omega)
    have n9 : W m9 (M.wb + 1120) = P + 1 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), hW8]
    have z9 : W m9 M.wb = 0 := by rw [hG9.W (by nc_ag), hz]
    repeat sx_step
    -- lr_cmp(w + 1120, w + 1152) == 0
    refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, n9, hW9]
    by_cases hlt : P + 1 < 3000000
    case neg =>
      simp only [ops_cmpCode_eq_zero, hlt, ite_false]
      repeat sx_step
      -- put(ptr, w, w, w)
      refine (H.put _ S4 _ _ _ _ hR9 ?_).mono ?_
      · nc_side
      rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
      simp only [Post.bind_ok']
      g0_norm hR10
      rw [hw, z9] at hR10
      repeat sx_step
      refine ⟨0, m10, c10, rfl, rfl, ?_⟩
      rw [hRun]
      ops_close
    simp only [ops_cmpCode_eq_zero, hlt, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 1)
    refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hW10
    g0_norm hF10
    rw [hw] at hW10 hF10
    replace hW10 : W m10 (M.wb + 1056) = 1 := by simpa using hW10
    have hR10 : H.Rel m10 S4 := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
    have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
    have z10 : W m10 M.wb = 0 := by rw [hG10.W (by nc_ag), hz]
    repeat sx_step
    -- get(w + 1088, ptr, w, w)
    refine (H.get _ S4 _ _ _ _ hR10 ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
    g0_norm hW11
    g0_norm hF11
    simp only [Post.bind_ok']
    rw [hw, z10, g3] at hW11
    rw [hw] at hF11
    have hG11 := Ag.word hG10 hF11 (by omega)
    have o11 : W m11 (M.wb + 1056) = 1 := by
      rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
    repeat sx_step
    -- lr_add(w + 1120, w + 1088, w + 1056)
    refine (Gen0.lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · nc_side
    · nc_side
    · nc_side
    · nc_side
    rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hW12
    g0_norm hF12
    g0_norm_goal
    rw [hw, hW11, o11] at hW12
    rw [hw] at hF12
    rw [hw, hW11, o11]
    rw [Nat.mod_eq_of_lt (by omega)] at hW12
    simp only [hov, decide_false]
    have hR12 : H.Rel m12 S4 := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
    have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
    have z12 : W m12 M.wb = 0 := by rw [hG12.W (by nc_ag), hz]
    repeat sx_step
    -- put(ptr, w, w, w + 1120)
    refine (H.put _ S4 _ _ _ _ hR12 ?_).mono ?_
    · nc_side
    rintro o τ ⟨⟨r, rfl⟩, m13, c13, rfl, hR13, hF13⟩
    simp only [Post.bind_ok']
    g0_norm hR13
    rw [hw, z12, hW12] at hR13
    repeat sx_step
    refine ⟨0, m13, c13, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
theorem ops_cm_run02 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (h0 : S.get (5, 0, 0) < args 1) (h1 : S.get (6, 0, 0) = 1 → args 1 - S.get (5, 0, 0) ≤ 30) :
    Ledger.execB Ledger.Specs.nonce.u128 op_check_and_mark_expiring_nonce.body
        { store := S, args := args, locs := fun _ => 0, arrs := arrs, writes := 0 } =
      Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
        { store := S, args := args, locs := fun _ => 0, arrs := arrs, writes := 0 } := by
  by_cases hp : S.get (6, 0, 0) = 1
  · have h2 := h1 hp
    simp [op_check_and_mark_expiring_nonce, List.drop, Ledger.execB, Ledger.execS, Ledger.evalCond,
      Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind, h0, hp, h2, Nat.le_of_lt h0]
  · simp [op_check_and_mark_expiring_nonce, List.drop, Ledger.execB, Ledger.execS, Ledger.evalCond,
      Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind, h0, hp]

theorem ops_cm_run26 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (wr : Nat)
    (h0 : S.get (5, 0, 0) ≤ args 1) (h1 : args 1 - S.get (5, 0, 0) ≤ 300)
    (h2 : S.get (1, args 0, 0) ≤ S.get (5, 0, 0)) (h3 : args 2 = S.get (3, 0, 0))
    (h4 : S.get (2, S.get (3, 0, 0), 0) = 0) :
    Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
        { store := S, args := args, locs := fun _ => 0, arrs := arrs, writes := wr } =
      Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 6)
        { store := S, args := args, locs := fun _ => 0, arrs := arrs, writes := wr } := by
  simp [op_check_and_mark_expiring_nonce, List.drop, Ledger.execB, Ledger.execS, Ledger.evalCond,
    Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind, h0, h1, h2, h3, h4]

theorem ops_cm_run26' (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (wr : Nat)
    (h0 : S.get (5, 0, 0) ≤ args 1) (h1 : args 1 - S.get (5, 0, 0) ≤ 300)
    (h2 : S.get (1, args 0, 0) ≤ S.get (5, 0, 0)) (h3 : args 2 = S.get (3, 0, 0))
    (h4 : S.get (2, S.get (3, 0, 0), 0) ≠ 0) (h5 : S.get (1, S.get (2, S.get (3, 0, 0), 0), 0) ≤ S.get (5, 0, 0)) :
    Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
        { store := S, args := args, locs := fun _ => 0, arrs := arrs, writes := wr } =
      Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 6)
        { store := S.set (1, S.get (2, S.get (3, 0, 0), 0), 0) 0, args := args, locs := fun _ => 0, arrs := arrs,
          writes := wr + 1 } := by
  simp [op_check_and_mark_expiring_nonce, List.drop, Ledger.execB, Ledger.execS, Ledger.evalCond,
    Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind, Ledger.assignStep, Ledger.AOp.apply,
    u128_nonce, h0, h1, h2, h3, h4, h5]


set_option maxHeartbeats 2000000 in
/-- The op's middle segment (after the window checks): the 300 s window, replay, witness and the evicted hash. -/
theorem ops_cm_t1 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (R : Ledger.Outcome × Ledger.Store)
    (m : Mem) (c : Bool) (cv : Word) (A0 A1 A2 : Nat) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hz : W m M.wb = 0) (a0 : W m a.toNat = A0) (a1 : W m (a.toNat + 32) = A1) (a2 : W m (a.toNat + 64) = A2)
    (hR : H.Rel m S) (hv : S.get (5, 0, 0) < A1)
    (hA0 : W σ.mem a.toNat = A0) (hA1 : W σ.mem (a.toNat + 32) = A1) (hA2 : W σ.mem (a.toNat + 64) = A2)
    (hRun : R = match Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
        { store := S, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs := arrs, writes := 0 } with
      | .ok c => (.ok, c.store) | .error e => (.stop e, S)) :
    Wp E (.stmts (g0_tlg_nonce_check_and_mark_expiring_nonce.body.drop 11))
      { mem := m, locals := [("c", cv), ("w", M.w), ("a", a)], carry := c, arenaCur := σ.arenaCur,
        depth := σ.depth + 1, events := σ.events }
      (Post.leave σ (OpPost H σ S R)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have e0 : argv σ.mem a.toNat 0 = A0 := by simp [Gen0.argv, hA0]
  have e1 : argv σ.mem a.toNat 1 = A1 := by simp [Gen0.argv, hA1]
  have e2 : argv σ.mem a.toNat 2 = A2 := by simp [Gen0.argv, hA2]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m
  simp only [g0_tlg_nonce_check_and_mark_expiring_nonce, List.drop]
  repeat sx_step
  -- get(w + 1056, timestamp, w, w)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hW1, hF1⟩
  g0_norm hW1
  g0_norm hF1
  simp only [Post.bind_ok']
  rw [hw, hz] at hW1
  rw [hw] at hF1
  have hG1 := Ag.word hG hF1 (by omega)
  have z_1 : W m1 M.wb = 0 := by rw [hG1.W (by nc_ag), hz]
  have a1_1 : W m1 (a.toNat + 32) = A1 := by rw [hG1.W (by nc_ag), a1]
  repeat sx_step
  generalize hTS : S.get (5, 0, 0) = TS at hW1 hv
  -- lr_sub(w + 1088, a + 32, w + 1056) != 0
  refine (Gen0.lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  g0_norm_goal
  rw [hw, a1_1, hW1] at hW2
  rw [hw] at hF2
  rw [hw, a1_1, hW1]
  rw [Gen0.sub_mod_of_le (a1_1 ▸ W_lt m1 _) (by omega)] at hW2
  simp only [show ¬ A1 < TS by omega, decide_false]
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have hG2 := Ag.word hG1 (fun x _ hx => hF2 x hx) (by omega)
  repeat sx_step
  -- lr_set(w + 1120, 300)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  replace hW3 : W m3 (M.wb + 1120) = 300 := by simpa using hW3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have z_3 : W m3 M.wb = 0 := by rw [hG3.W (by nc_ag), hz]
  have a0_3 : W m3 a.toNat = A0 := by rw [hG3.W (by nc_ag), a0]
  have s3_1088 : W m3 (M.wb + 1088) = A1 - TS := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  repeat sx_step
  -- lr_cmp(w + 1088, w + 1120) != 2
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s3_1088, hW3]
  by_cases h300 : A1 - TS ≤ 300
  case neg =>
    simp only [Gen0.cmpCode_ne_two, h300, ite_false]
    repeat sx_step
    have hle : TS ≤ A1 := by omega
    refine ⟨3, m3, c3, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
  simp only [Gen0.cmpCode_ne_two, h300, ite_true]
  repeat sx_step
  -- get(w + 1056, seen, a, w)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, z_3, a0_3] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have z_4 : W m4 M.wb = 0 := by rw [hG4.W (by nc_ag), hz]
  have a0_4 : W m4 a.toNat = A0 := by rw [hG4.W (by nc_ag), a0]
  have a1_4 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by nc_ag), a1]
  have a2_4 : W m4 (a.toNat + 64) = A2 := by rw [hG4.W (by nc_ag), a2]
  repeat sx_step
  generalize hSN : S.get (1, A0, 0) = SN at hW4
  -- get(w + 1088, timestamp, w, w)
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, z_4, hTS] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have z_5 : W m5 M.wb = 0 := by rw [hG5.W (by nc_ag), hz]
  have a0_5 : W m5 a.toNat = A0 := by rw [hG5.W (by nc_ag), a0]
  have a1_5 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by nc_ag), a1]
  have a2_5 : W m5 (a.toNat + 64) = A2 := by rw [hG5.W (by nc_ag), a2]
  have s5_1056 : W m5 (M.wb + 1056) = SN := by
    rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), hW4]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) != 2
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s5_1056, hW5]
  by_cases hsn : SN ≤ TS
  case neg =>
    simp only [Gen0.cmpCode_ne_two, hsn, ite_false]
    repeat sx_step
    have hle : TS ≤ A1 := by omega
    refine ⟨4, m5, c5, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
  simp only [Gen0.cmpCode_ne_two, hsn, ite_true]
  repeat sx_step
  -- get(w + 1056, ptr, w, w)
  refine (H.get _ S _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw, z_5] at hW6
  rw [hw] at hF6
  have hG6 := Ag.word hG5 hF6 (by omega)
  have z_6 : W m6 M.wb = 0 := by rw [hG6.W (by nc_ag), hz]
  have a0_6 : W m6 a.toNat = A0 := by rw [hG6.W (by nc_ag), a0]
  have a1_6 : W m6 (a.toNat + 32) = A1 := by rw [hG6.W (by nc_ag), a1]
  have a2_6 : W m6 (a.toNat + 64) = A2 := by rw [hG6.W (by nc_ag), a2]
  repeat sx_step
  generalize hP : S.get (3, 0, 0) = P at hW6
  -- lr_cmp(a + 64, w + 1056) == 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a2_6, hW6]
  by_cases hip : A2 = P
  case neg =>
    simp only [ops_cmpCode_eq_one, hip, ite_false]
    repeat sx_step
    have hle : TS ≤ A1 := by omega
    refine ⟨5, m6, c6, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
  simp only [ops_cmpCode_eq_one, hip, ite_true]
  subst hip
  repeat sx_step
  -- get(w + 1056, ptr, w, w)
  refine (H.get _ S _ _ _ _ hR6 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw, z_6, hP] at hW7
  rw [hw] at hF7
  have hG7 := Ag.word hG6 hF7 (by omega)
  have z_7 : W m7 M.wb = 0 := by rw [hG7.W (by nc_ag), hz]
  have a0_7 : W m7 a.toNat = A0 := by rw [hG7.W (by nc_ag), a0]
  have a1_7 : W m7 (a.toNat + 32) = A1 := by rw [hG7.W (by nc_ag), a1]
  have a2_7 : W m7 (a.toNat + 64) = A2 := by rw [hG7.W (by nc_ag), a2]
  repeat sx_step
  -- get(w + 1088, ring, w + 1056, w)
  refine (H.get _ S _ _ _ _ hR7 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
  g0_norm hW8
  g0_norm hF8
  simp only [Post.bind_ok']
  rw [hw, z_7, hW7] at hW8
  rw [hw] at hF8
  have hG8 := Ag.word hG7 hF8 (by omega)
  have z_8 : W m8 M.wb = 0 := by rw [hG8.W (by nc_ag), hz]
  have a0_8 : W m8 a.toNat = A0 := by rw [hG8.W (by nc_ag), a0]
  have a1_8 : W m8 (a.toNat + 32) = A1 := by rw [hG8.W (by nc_ag), a1]
  have a2_8 : W m8 (a.toNat + 64) = A2 := by rw [hG8.W (by nc_ag), a2]
  repeat sx_step
  generalize hRG : S.get (2, A2, 0) = RG at hW8
  -- lr_cmp(w + 1088, w) != 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW8, z_8, Gen0.cmpCode_zero]
  have hle : TS ≤ A1 := by omega
  by_cases hrg : RG = 0
  · simp only [hrg, ite_true]
    iterate 3 sx_step
    have hRun2 := hRun
    rw [ops_cm_run26 _ arrs S 0 (by rw [e1, hTS]; omega) (by rw [e1, hTS]; omega) (by rw [e0, hTS, hSN]; omega)
      (by rw [e2, hP]) (by rw [hP, hRG, hrg])] at hRun2
    exact ops_cm_t2 M H σ S S arrs 0 R m8 c8 _ A0 A1 ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ hdep z_8 a0_8 a1_8 hR8 hA0 hA1 hRun2
  simp only [hrg, ite_false]
  repeat sx_step
  -- get(w + 1056, ring, a + 64, w)
  refine (H.get _ S _ _ _ _ hR8 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hW9, hF9⟩
  g0_norm hW9
  g0_norm hF9
  simp only [Post.bind_ok']
  rw [hw, z_8, a2_8, hRG] at hW9
  rw [hw] at hF9
  have hG9 := Ag.word hG8 hF9 (by omega)
  have z_9 : W m9 M.wb = 0 := by rw [hG9.W (by nc_ag), hz]
  have a0_9 : W m9 a.toNat = A0 := by rw [hG9.W (by nc_ag), a0]
  have a1_9 : W m9 (a.toNat + 32) = A1 := by rw [hG9.W (by nc_ag), a1]
  have a2_9 : W m9 (a.toNat + 64) = A2 := by rw [hG9.W (by nc_ag), a2]
  repeat sx_step
  -- get(w + 1088, seen, w + 1056, w)
  refine (H.get _ S _ _ _ _ hR9 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hW10, hF10⟩
  g0_norm hW10
  g0_norm hF10
  simp only [Post.bind_ok']
  rw [hw, z_9, hW9] at hW10
  rw [hw] at hF10
  have hG10 := Ag.word hG9 hF10 (by omega)
  have z_10 : W m10 M.wb = 0 := by rw [hG10.W (by nc_ag), hz]
  have a0_10 : W m10 a.toNat = A0 := by rw [hG10.W (by nc_ag), a0]
  have a1_10 : W m10 (a.toNat + 32) = A1 := by rw [hG10.W (by nc_ag), a1]
  have a2_10 : W m10 (a.toNat + 64) = A2 := by rw [hG10.W (by nc_ag), a2]
  generalize hSR : S.get (1, RG, 0) = SR at hW10
  repeat sx_step
  -- get(w + 1120, timestamp, w, w)
  refine (H.get _ S _ _ _ _ hR10 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
  g0_norm hW11
  g0_norm hF11
  simp only [Post.bind_ok']
  rw [hw, z_10, hTS] at hW11
  rw [hw] at hF11
  have hG11 := Ag.word hG10 hF11 (by omega)
  have z_11 : W m11 M.wb = 0 := by rw [hG11.W (by nc_ag), hz]
  have a0_11 : W m11 a.toNat = A0 := by rw [hG11.W (by nc_ag), a0]
  have a1_11 : W m11 (a.toNat + 32) = A1 := by rw [hG11.W (by nc_ag), a1]
  have a2_11 : W m11 (a.toNat + 64) = A2 := by rw [hG11.W (by nc_ag), a2]
  have s11_1088 : W m11 (M.wb + 1088) = SR := by
    rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
  repeat sx_step
  -- lr_cmp(w + 1088, w + 1120) != 2
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s11_1088, hW11]
  by_cases hsr : SR ≤ TS
  case neg =>
    simp only [Gen0.cmpCode_ne_two, hsr, ite_false]
    repeat sx_step
    refine ⟨6, m11, c11, rfl, rfl, ?_⟩
    rw [hRun]
    ops_close
  simp only [Gen0.cmpCode_ne_two, hsr, ite_true]
  repeat sx_step
  -- get(w + 1056, ring, a + 64, w)
  refine (H.get _ S _ _ _ _ hR11 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m12, c12, rfl, hR12, hW12, hF12⟩
  g0_norm hW12
  g0_norm hF12
  simp only [Post.bind_ok']
  rw [hw, z_11, a2_11, hRG] at hW12
  rw [hw] at hF12
  have hG12 := Ag.word hG11 hF12 (by omega)
  have z_12 : W m12 M.wb = 0 := by rw [hG12.W (by nc_ag), hz]
  have a0_12 : W m12 a.toNat = A0 := by rw [hG12.W (by nc_ag), a0]
  have a1_12 : W m12 (a.toNat + 32) = A1 := by rw [hG12.W (by nc_ag), a1]
  have a2_12 : W m12 (a.toNat + 64) = A2 := by rw [hG12.W (by nc_ag), a2]
  repeat sx_step
  -- put(seen, w + 1056, w, w)
  refine (H.put _ S _ _ _ _ hR12 ?_).mono ?_
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m13, c13, rfl, hR13, hF13⟩
  simp only [Post.bind_ok']
  g0_norm hR13
  rw [hw, z_12, hW12] at hR13
  have hG13 := Ag.keep hG12 hF13
  have z_13 : W m13 M.wb = 0 := by rw [hG13.W (by nc_ag), hz]
  have a0_13 : W m13 a.toNat = A0 := by rw [hG13.W (by nc_ag), a0]
  have a1_13 : W m13 (a.toNat + 32) = A1 := by rw [hG13.W (by nc_ag), a1]
  iterate 1 sx_step
  have hRun2 := hRun
  rw [ops_cm_run26' _ arrs S 0 (by rw [e1, hTS]; omega) (by rw [e1, hTS]; omega) (by rw [e0, hTS, hSN]; omega)
    (by rw [e2, hP]) (by rw [hP, hRG]; exact hrg) (by rw [hP, hRG, hSR, hTS]; exact hsr)] at hRun2
  rw [hP, hRG] at hRun2
  exact ops_cm_t2 M H σ S _ arrs _ R m13 c13 _ A0 A1 ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ hdep z_13 a0_13 a1_13 hR13 hA0 hA1 hRun2

set_option maxHeartbeats 1000000 in
theorem check_and_mark_expiring_nonce_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_nonce_check_and_mark_expiring_nonce" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.nonce op_check_and_mark_expiring_nonce (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  have e1 : argv σ.mem a.toNat 1 = A1 := by simp [Gen0.argv, hA1]
  apply sx_call F.check_and_mark_expiring_nonce rfl (by omega)
  simp only [g0_tlg_nonce_check_and_mark_expiring_nonce]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, timestamp, w, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z_2 : W m2 M.wb = 0 := by rw [hG2.W (by nc_ag), z1]
  have a0_2 : W m2 a.toNat = A0 := by rw [hG2.W (by nc_ag), a01]
  have a1_2 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by nc_ag), a11]
  have a2_2 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by nc_ag), a21]
  generalize hTS : S.get (5, 0, 0) = TS at hW2
  repeat sx_step
  -- lr_cmp(a + 32, w + 1056) == 2
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a1_2, hW2]
  by_cases hv : TS < A1
  case neg =>
    simp only [ops_cmpCode_eq_two, hv, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    ops_close
  simp only [ops_cmpCode_eq_two, hv, ite_true]
  repeat sx_step
  -- get(w + 1056, pre_t11, w, w)
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, z_2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z_3 : W m3 M.wb = 0 := by rw [hG3.W (by nc_ag), z1]
  have a0_3 : W m3 a.toNat = A0 := by rw [hG3.W (by nc_ag), a01]
  have a1_3 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by nc_ag), a11]
  have a2_3 : W m3 (a.toNat + 64) = A2 := by rw [hG3.W (by nc_ag), a21]
  generalize hPR : S.get (6, 0, 0) = PR at hW3
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  replace hW4 : W m4 (M.wb + 1088) = 1 := by simpa using hW4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  have z_4 : W m4 M.wb = 0 := by rw [hG4.W (by nc_ag), z1]
  have a0_4 : W m4 a.toNat = A0 := by rw [hG4.W (by nc_ag), a01]
  have a1_4 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by nc_ag), a11]
  have a2_4 : W m4 (a.toNat + 64) = A2 := by rw [hG4.W (by nc_ag), a21]
  have s4_1056 : W m4 (M.wb + 1056) = PR := by rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) == 1
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s4_1056, hW4]
  by_cases hpre : PR = 1
  case neg =>
    simp only [ops_cmpCode_eq_one, hpre, ite_false]
    iterate 3 sx_step
    have hRun : Ledger.runOp Ledger.Specs.nonce op_check_and_mark_expiring_nonce (argv σ.mem a.toNat) arrs S =
        match Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
          { store := S, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs := arrs, writes := 0 } with
        | .ok c => (.ok, c.store) | .error e => (.stop e, S) := by
      simp only [Ledger.runOp]
      rw [ops_cm_run02 _ arrs S (by rw [e1, hTS]; exact hv) (fun h => absurd (hPR ▸ h) hpre)]
      rfl
    exact ops_cm_t1 M H σ S arrs _ m4 c4 _ A0 A1 A2 hA' hdep z_4 a0_4 a1_4 a2_4 hR4 (hTS ▸ hv) hA0 hA1 hA2 hRun
  subst hpre
  simp only [ops_cmpCode_eq_one, ite_true]
  repeat sx_step
  -- get(w + 1056, timestamp, w, w)
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, z_4, hTS] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have z_5 : W m5 M.wb = 0 := by rw [hG5.W (by nc_ag), z1]
  have a0_5 : W m5 a.toNat = A0 := by rw [hG5.W (by nc_ag), a01]
  have a1_5 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by nc_ag), a11]
  have a2_5 : W m5 (a.toNat + 64) = A2 := by rw [hG5.W (by nc_ag), a21]
  repeat sx_step
  -- lr_sub(w + 1088, a + 32, w + 1056) != 0
  refine (Gen0.lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  g0_norm_goal
  rw [hw, a1_5, hW5] at hW6
  rw [hw] at hF6
  rw [hw, a1_5, hW5]
  rw [Gen0.sub_mod_of_le (a1_5 ▸ W_lt m5 _) (by omega)] at hW6
  simp only [show ¬ A1 < TS by omega, decide_false]
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  repeat sx_step
  -- lr_set(w + 1120, 30)
  refine (Gen0.lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hW7
  g0_norm hF7
  rw [hw] at hW7 hF7
  replace hW7 : W m7 (M.wb + 1120) = 30 := by simpa using hW7
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
  have z_7 : W m7 M.wb = 0 := by rw [hG7.W (by nc_ag), z1]
  have a0_7 : W m7 a.toNat = A0 := by rw [hG7.W (by nc_ag), a01]
  have a1_7 : W m7 (a.toNat + 32) = A1 := by rw [hG7.W (by nc_ag), a11]
  have a2_7 : W m7 (a.toNat + 64) = A2 := by rw [hG7.W (by nc_ag), a21]
  have s7_1088 : W m7 (M.wb + 1088) = A1 - TS := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
  repeat sx_step
  -- lr_cmp(w + 1088, w + 1120) != 2
  refine (Gen0.lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · nc_side
  · nc_side
  · nc_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s7_1088, hW7]
  have hle : TS ≤ A1 := by omega
  by_cases h30 : A1 - TS ≤ 30
  case neg =>
    simp only [Gen0.cmpCode_ne_two, h30, ite_false]
    repeat sx_step
    refine ⟨3, m7, c7, rfl, rfl, ?_⟩
    ops_close
  simp only [Gen0.cmpCode_ne_two, h30, ite_true]
  iterate 5 sx_step
  have hRun : Ledger.runOp Ledger.Specs.nonce op_check_and_mark_expiring_nonce (argv σ.mem a.toNat) arrs S =
      match Ledger.execB Ledger.Specs.nonce.u128 (op_check_and_mark_expiring_nonce.body.drop 2)
        { store := S, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs := arrs, writes := 0 } with
      | .ok c => (.ok, c.store) | .error e => (.stop e, S) := by
    simp only [Ledger.runOp]
    rw [ops_cm_run02 _ arrs S (by rw [e1, hTS]; exact hv) (fun _ => by rw [e1, hTS]; exact h30)]
    rfl
  exact ops_cm_t1 M H σ S arrs _ m7 c7 _ A0 A1 A2 hA' hdep z_7 a0_7 a1_7 a2_7 hR7 (hTS ▸ hv) hA0 hA1 hA2 hRun

end Gen0.Nonce
