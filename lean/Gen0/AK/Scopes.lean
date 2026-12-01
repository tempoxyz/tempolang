/-
  gen0's account_keychain scope ops (set_allowed_calls, remove_allowed_calls) refine their ledger ops.
  Both start with the admin check (Gen0/AK/Admin.lean, adminB_spec); after it come the key checks
  (not revoked, found, not expired), then set_allowed_calls' scope check and its two writes, or
  remove_allowed_calls' write when the key is scoped. The ledger side after the admin check is a
  closed form (set_tail, remove_tail), proved apart from the code statement by statement (sc_run).
-/
import Gen0.AK.Admin

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-! The ledger, statement by statement (as Gen0/FMN/Rollback.lean's rb_ rules). -/

def sc_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem sc_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : sc_res S (.ok c) = (.ok, c.store) := rfl
theorem sc_res_err (S : Ledger.Store) (e : Ledger.Stop) : sc_res S (.error e) = (.stop e, S) := rfl

theorem sc_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      sc_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [sc_res, Except.bind]

theorem sc_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem sc_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem sc_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem sc_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem sc_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem sc_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem sc_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem sc_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

/-- The ledger's run, evaluated statement by statement. -/
syntax "sc_run" : tactic
macro_rules
  | `(tactic| sc_run) => `(tactic| simp [sc_res_ok, sc_res_err, ↓sc_step, ↓sc_stop, sc_err,
      sc_req, sc_asg, sc_ite, sc_bind_ok', sc_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, *])

/-- set_allowed_calls after the admin check. -/
def setRes (S : Ledger.Store) (A0 A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (8, A0, A1) = 0 then
    if S.get (6, A0, A1) ≠ 0 then
      if S.get (25, 0, 0) < S.get (6, A0, A1) then
        if S.get (24, A3, 0) = 0 then (.ok, (S.set (15, A2, A3) 1).set (14, A2, 0) 1)
        else (.stop (.revert "InvalidCallScope"), S)
      else (.stop (.revert "KeyExpired"), S)
    else (.stop (.revert "KeyNotFound"), S)
  else (.stop (.revert "KeyAlreadyRevoked"), S)

/-- remove_allowed_calls after the admin check. -/
def remRes (S : Ledger.Store) (A0 A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (8, A0, A1) = 0 then
    if S.get (6, A0, A1) ≠ 0 then
      if S.get (25, 0, 0) < S.get (6, A0, A1) then
        if S.get (14, A2, 0) = 1 then (.ok, S.set (15, A2, A3) 0) else (.ok, S)
      else (.stop (.revert "KeyExpired"), S)
    else (.stop (.revert "KeyNotFound"), S)
  else (.stop (.revert "KeyAlreadyRevoked"), S)

theorem set_tail (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain { op_set_allowed_calls with body := op_set_allowed_calls.body.drop 2 }
      args arrs S = setRes S (args 0) (args 1) (args 2) (args 3) := by
  rw [sc_runOp]
  simp only [op_set_allowed_calls, List.drop_succ_cons, List.drop_zero]
  unfold setRes
  by_cases h1 : S.get (8, args 0, args 1) = 0 <;> by_cases h2 : S.get (6, args 0, args 1) = 0 <;>
    by_cases h3 : S.get (25, 0, 0) < S.get (6, args 0, args 1) <;> by_cases h4 : S.get (24, args 3, 0) = 0 <;>
    sc_run

theorem remove_tail (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain { op_remove_allowed_calls with body := op_remove_allowed_calls.body.drop 2 }
      args arrs S = remRes S (args 0) (args 1) (args 2) (args 3) := by
  rw [sc_runOp]
  simp only [op_remove_allowed_calls, List.drop_succ_cons, List.drop_zero]
  unfold remRes
  by_cases h1 : S.get (8, args 0, args 1) = 0 <;> by_cases h2 : S.get (6, args 0, args 1) = 0 <;>
    by_cases h3 : S.get (25, 0, 0) < S.get (6, args 0, args 1) <;> by_cases h4 : S.get (14, args 2, 0) = 1 <;>
    sc_run


/-! Word bookkeeping for one step, at workspace offsets given as numbers. -/

theorem sc_cmp_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem sc_cmp_eq_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h1, h2]
    · simp [h1, h2]

theorem sc_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1344) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem sc_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem sc_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1344) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem sc_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1344) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem sc_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem sc_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

/-! The code after the admin check. -/

set_option maxHeartbeats 4000000 in
theorem set_rest {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    {m1 : Mem} {A0 A1 A2 A3 : Nat} (z1 : W m1 M.wb = 0) (a01 : W m1 a.toNat = A0)
    (a11 : W m1 (a.toNat + 32) = A1) (a21 : W m1 (a.toNat + 64) = A2) (a31 : W m1 (a.toNat + 96) = A3)
    (m : Mem) (cr : Bool) (cv : Word) (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) :
    Wp E (.stmts restB_set_allowed_calls) (bst σ M.w a cv m cr)
      (Post.leave σ (OpPost H σ S (setRes S A0 A1 A2 A3))) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  simp only [restB_set_allowed_calls, g0_tlg_account_keychain_set_allowed_calls, List.drop_succ_cons,
    List.drop_zero, bst]
  repeat sx_step
  -- pforget(8, a, a + 32)
  refine (H.pforget _ S _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- get(w + 1056, 8, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- lr_bool(w + 1056)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m4, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  rw [hW] at hW'
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW', ag_z hG, z1]
  by_cases h1 : S.get (8, A0, A1) = 0
  case neg =>
    simp only [h1, ite_false, sc_cmp_eq_one, Nat.one_ne_zero]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    rw [setRes, if_neg h1]
    exact ⟨rfl, hR⟩
  simp only [h1, ite_true, sc_cmp_eq_one]
  clear hW'
  repeat sx_step
  -- get(w + 1056, 6, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, ag_z hG, z1]
  by_cases h2 : S.get (6, A0, A1) = 0
  case pos =>
    simp only [h2, sc_cmp_eq_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨11, _, _, rfl, rfl, ?_⟩
    rw [setRes, if_pos h1, if_neg (fun h => h h2)]
    exact ⟨rfl, hR⟩
  simp only [h2, sc_cmp_eq_one, ne_eq, not_false_eq_true, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 25, w, w); get(w + 1088, 6, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, z1] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW2, hF⟩
  g0_norm hW2
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW2
  replace hW := (sc_Wo hF (by decide) (by decide)).trans hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW2]
  by_cases h3 : S.get (25, 0, 0) < S.get (6, A0, A1)
  case neg =>
    simp only [h3, sc_cmp_eq_zero, ite_false]
    repeat sx_step
    refine ⟨12, _, _, rfl, rfl, ?_⟩
    rw [setRes, if_pos h1, if_pos h2, if_neg h3]
    exact ⟨rfl, hR⟩
  simp only [h3, sc_cmp_eq_zero, ite_true]
  clear hW hW2
  repeat sx_step
  -- get(w + 1056, 24, a + 96, w)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg hG hj1 96 (by decide), a31, ag_z hG, z1] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, ag_z hG, z1]
  by_cases h4 : S.get (24, A3, 0) = 0
  case neg =>
    simp only [h4, sc_cmp_eq_one, ite_false]
    repeat sx_step
    refine ⟨9, _, _, rfl, rfl, ?_⟩
    rw [setRes, if_pos h1, if_pos h2, if_pos h3, if_neg h4]
    exact ⟨rfl, hR⟩
  simp only [h4, sc_cmp_eq_one, ite_true]
  clear hW
  repeat sx_step
  -- lr_set(w + 1056, 1); put(15, a + 64, a + 96, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  replace hW : W m9 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    g0_norm_goal
    rw [hw, hW]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31, hW] at hR
  replace hG := hG.keep hF
  clear hF hW
  repeat sx_step
  -- lr_set(w + 1056, 1); put(14, a + 64, w, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  replace hW : W m11 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    g0_norm_goal
    rw [hw, hW]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg hG hj1 64 (by decide), a21, ag_z hG, z1, hW] at hR
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  rw [setRes, if_pos h1, if_pos h2, if_pos h3, if_pos h4]
  exact ⟨rfl, hR⟩

set_option maxHeartbeats 1000000 in
theorem set_allowed_calls_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_set_allowed_calls" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_set_allowed_calls (argv σ.mem a.toNat) arrs S)) := by
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have hx0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp only [argv, Nat.mul_zero, Nat.add_zero]
  have hx1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp only [argv]
  have hx2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := by simp only [argv]
  have hx3 : argv σ.mem a.toNat 3 = W σ.mem (a.toNat + 96) := by simp only [argv]
  have hp : g0_tlg_account_keychain_set_allowed_calls.params = ["a"] := rfl
  apply sx_call F.set_allowed_calls rfl (by omega)
  rw [body_set_allowed_calls]
  simp only [State.enter, hp]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = W σ.mem a.toNat := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  apply sx_decl'; sx_red
  refine adminB_spec M H hA σ S m1 m1 0 σ.carry (W σ.mem a.toNat) hR1 (Ag.refl _ _ _) z1 a01 hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_set_allowed_calls hR' (by rw [hx0]; exact hn)
  · intro m' cr cv hR' hG' hok
    rw [runOp_admin_ok opbody_set_allowed_calls _ _ _ (by rw [hx0]; exact hok), set_tail, hx0, hx1, hx2, hx3]
    exact set_rest M H σ S hA hdep z1 a01 a11 a21 a31 m' cr cv hR' hG'

set_option maxHeartbeats 4000000 in
theorem remove_rest {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    {m1 : Mem} {A0 A1 A2 A3 : Nat} (z1 : W m1 M.wb = 0) (a01 : W m1 a.toNat = A0)
    (a11 : W m1 (a.toNat + 32) = A1) (a21 : W m1 (a.toNat + 64) = A2) (a31 : W m1 (a.toNat + 96) = A3)
    (m : Mem) (cr : Bool) (cv : Word) (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) :
    Wp E (.stmts restB_remove_allowed_calls) (bst σ M.w a cv m cr)
      (Post.leave σ (OpPost H σ S (remRes S A0 A1 A2 A3))) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  simp only [restB_remove_allowed_calls, g0_tlg_account_keychain_remove_allowed_calls, List.drop_succ_cons,
    List.drop_zero, bst]
  repeat sx_step
  -- pforget(8, a, a + 32)
  refine (H.pforget _ S _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- get(w + 1056, 8, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- lr_bool(w + 1056)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m4, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  rw [hW] at hW'
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW', ag_z hG, z1]
  by_cases h1 : S.get (8, A0, A1) = 0
  case neg =>
    simp only [h1, ite_false, sc_cmp_eq_one, Nat.one_ne_zero]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    rw [remRes, if_neg h1]
    exact ⟨rfl, hR⟩
  simp only [h1, ite_true, sc_cmp_eq_one]
  clear hW'
  repeat sx_step
  -- get(w + 1056, 6, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, ag_z hG, z1]
  by_cases h2 : S.get (6, A0, A1) = 0
  case pos =>
    simp only [h2, sc_cmp_eq_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨11, _, _, rfl, rfl, ?_⟩
    rw [remRes, if_pos h1, if_neg (fun h => h h2)]
    exact ⟨rfl, hR⟩
  simp only [h2, sc_cmp_eq_one, ne_eq, not_false_eq_true, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 25, w, w); get(w + 1088, 6, a, a + 32)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, z1] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW2, hF⟩
  g0_norm hW2
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW2
  replace hW := (sc_Wo hF (by decide) (by decide)).trans hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW2]
  by_cases h3 : S.get (25, 0, 0) < S.get (6, A0, A1)
  case neg =>
    simp only [h3, sc_cmp_eq_zero, ite_false]
    repeat sx_step
    refine ⟨12, _, _, rfl, rfl, ?_⟩
    rw [remRes, if_pos h1, if_pos h2, if_neg h3]
    exact ⟨rfl, hR⟩
  simp only [h3, sc_cmp_eq_zero, ite_true]
  clear hW hW2
  repeat sx_step
  -- get(w + 1056, 14, a + 64, w); lr_bool(w + 1056); lr_set(w + 1088, 1)
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg hG hj1 64 (by decide), a21, ag_z hG, z1] at hW
  replace hG := sc_ag hG hF (by decide)
  clear hF
  have hb : S.get (14, A2, 0) ≤ 1 := H.bools _ _ hR 14 A2 0 (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inl rfl))))))
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m9, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  rw [hW] at hW'
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sc_rel H hR hF (by decide)
  replace hG := sc_agf hG hF (by decide)
  replace hW : W m10 (M.wb + 1088) = 1 := by simpa using hW
  replace hW' := (sc_Wf hF (by decide)).trans hW'
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW', hW]
  by_cases h4 : S.get (14, A2, 0) = 1
  case neg =>
    have h0 : S.get (14, A2, 0) = 0 := by omega
    simp only [h0, ite_true, sc_cmp_eq_one, Nat.zero_ne_one, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    rw [remRes, if_pos h1, if_pos h2, if_pos h3, if_neg h4]
    exact ⟨rfl, hR⟩
  simp only [h4, Nat.one_ne_zero, ite_false, sc_cmp_eq_one, ite_true]
  repeat sx_step
  -- put(15, a + 64, a + 96, w)
  refine (H.put _ S _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    rw [hw, ag_z hG, z1]
    exact Nat.zero_le 1
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31, ag_z hG, z1] at hR
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  rw [remRes, if_pos h1, if_pos h2, if_pos h3, if_pos h4]
  exact ⟨rfl, hR⟩

set_option maxHeartbeats 1000000 in
theorem remove_allowed_calls_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_remove_allowed_calls" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_remove_allowed_calls (argv σ.mem a.toNat) arrs S)) := by
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have hx0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp only [argv, Nat.mul_zero, Nat.add_zero]
  have hx1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp only [argv]
  have hx2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := by simp only [argv]
  have hx3 : argv σ.mem a.toNat 3 = W σ.mem (a.toNat + 96) := by simp only [argv]
  have hp : g0_tlg_account_keychain_remove_allowed_calls.params = ["a"] := rfl
  apply sx_call F.remove_allowed_calls rfl (by omega)
  rw [body_remove_allowed_calls]
  simp only [State.enter, hp]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = W σ.mem a.toNat := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  apply sx_decl'; sx_red
  refine adminB_spec M H hA σ S m1 m1 0 σ.carry (W σ.mem a.toNat) hR1 (Ag.refl _ _ _) z1 a01 hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_remove_allowed_calls hR' (by rw [hx0]; exact hn)
  · intro m' cr cv hR' hG' hok
    rw [runOp_admin_ok opbody_remove_allowed_calls _ _ _ (by rw [hx0]; exact hok), remove_tail, hx0, hx1, hx2, hx3]
    exact remove_rest M H σ S hA hdep z1 a01 a11 a21 a31 m' cr cv hR' hG'

end Gen0.AK
