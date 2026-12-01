/-
  gen0's tip403_registry ops without loops or array arguments refine their ledger ops: the views
  (get_policy_id_counter, policy_exists, token_policy_id, token_transfer_policy_id) and the plain
  setters (set_token_transfer_policy, migrate_transfer_policy_id). The ledger side of each op is a
  closed form (<op>_run), proved apart from the code statement by statement (t4_run); the code
  side starts from t4_entry (ws() and the two decls).
-/
import Gen0.T403.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-! The ledger, statement by statement (as Gen0/FMN/Rollback.lean's rb_ rules). -/

def t4_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem t4_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : t4_res S (.ok c) = (.ok, c.store) := rfl
theorem t4_res_err (S : Ledger.Store) (e : Ledger.Stop) : t4_res S (.error e) = (.stop e, S) := rfl
theorem t4_res_ite (S : Ledger.Store) (p : Prop) [Decidable p] (x y : Except Ledger.Stop Ledger.Ctx) :
    t4_res S (if p then x else y) = if p then t4_res S x else t4_res S y := by
  split <;> rfl
theorem t4_bind_ite {ε α β : Type} (p : Prop) [Decidable p] (x y : Except ε α) (f : α → Except ε β) :
    Except.bind (if p then x else y) f = if p then Except.bind x f else Except.bind y f := by
  split <;> rfl

theorem t4_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      t4_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [t4_res, Except.bind]

theorem t4_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem t4_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem t4_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem t4_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem t4_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem t4_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem t4_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem t4_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem t4_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl
theorem t4_ite_bind {ε α β : Type} (p : Prop) [Decidable p] (x y : Except ε α) (f : α → Except ε β) :
    ((if p then x else y) >>= f) = if p then x >>= f else y >>= f := by
  split <;> rfl

/-- The ledger's run, evaluated statement by statement. -/
syntax "t4_run" : tactic
macro_rules
  | `(tactic| t4_run) => `(tactic| simp [t4_res_ok, t4_res_err, ↓t4_step, ↓t4_stop, t4_err,
      t4_req, t4_letL, t4_asg, t4_ite, t4_bind_ok', t4_bind_err', t4_ite_bind, t4_res_ite, t4_bind_ite,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_tip403_registry, Ledger.W256, Ledger.Store.get_set, *])

/-- t4_run, then up to two splits on what it leaves (a condition through a bind). -/
syntax "t4_runs" : tactic
macro_rules
  | `(tactic| t4_runs) => `(tactic| ((try t4_run) <;> (try (split <;> try t4_run)) <;> (try (split <;> try t4_run))))

/-! Word bookkeeping. -/

theorem t4_cmp_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem t4_cmp_eq_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h1, h2]
    · simp [h1, h2]

theorem t4_cmp_eq_two (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem t4_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1216) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem t4_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem t4_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1216) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem t4_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem t4_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem t4_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem t4_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem t4_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- An op body's state: c = cv, memory m, carry cr (locals c, w, a). -/
def bst (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-- An op's call up to its body after ws() and the decls of w and c: the memory m1 then holds the
store, the zero word and the arguments as before. -/
theorem t4_entry {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {name : String} {fn : Fn}
    (hf : E.fn? name = some fn) (hp : fn.params = ["a"]) (rest : List Stmt)
    (hb : fn.body = .decl "w" (.call "tlg_tip403_registry_ws" []) :: .decl "c" (.num 0) :: rest)
    (σ : State) (S : Ledger.Store) (hA : Args M a.toNat) (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem)
    (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) (P : Post Word)
    (h : ∀ m1, H.Rel m1 S → W m1 M.wb = 0 → (∀ j, j + 32 ≤ 256 → W m1 (a.toNat + j) = W σ.mem (a.toNat + j)) →
      Consts m1 M.wb → Wp E (.stmts rest) (bst σ M.w a 0 m1 σ.carry) (Post.leave σ P)) :
    Wp E (.call name [a]) σ P := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call hf (by rw [hp]; rfl) (by omega)
  rw [hb]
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
  have ha : ∀ j, j + 32 ≤ 256 → W m1 (a.toNat + j) = W σ.mem (a.toNat + j) := fun j hj =>
    W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  apply sx_decl'; sx_red
  exact h m1 hR1 z1 ha hC1

/-! The ops. -/

theorem set_token_transfer_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_set_token_transfer_policy args arrs S =
      (.ok, (S.set (14, args 0, 0) (args 1)).set (15, args 0, 0) 1) := by
  rw [t4_runOp]; simp only [op_set_token_transfer_policy]; t4_run

set_option maxHeartbeats 1000000 in
theorem set_token_transfer_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_set_token_transfer_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_set_token_transfer_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [set_token_transfer_policy_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.set_token_transfer_policy rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 z1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 := ha 32 (by decide)
  generalize W σ.mem a.toNat = A0 at a01 ⊢
  generalize W σ.mem (a.toNat + 32) = A1 at a11 ⊢
  simp only [g0_tlg_tip403_registry_set_token_transfer_policy, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- put(14, a, w, a + 32)
  refine (H.put _ _ _ _ _ _ hR1 ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, a01, z1, a11] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1056, 1); put(15, a, w, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m3 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg0 hG hj1, a01, t4_z hG, z1, hW] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, rfl, hR⟩


theorem t4_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1216) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem get_policy_id_counter_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_get_policy_id_counter args arrs S =
      if S.get (0, 0, 0) < 2 then (.ok, (S.set (18, 0, 0) (S.get (0, 0, 0))).set (18, 0, 0) 2)
      else (.ok, S.set (18, 0, 0) (S.get (0, 0, 0))) := by
  rw [t4_runOp]; simp only [op_get_policy_id_counter]
  by_cases h : S.get (0, 0, 0) < 2 <;> t4_run

set_option maxHeartbeats 1000000 in
theorem get_policy_id_counter_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_get_policy_id_counter" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_get_policy_id_counter (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [get_policy_id_counter_run]
  refine t4_entry M H F.get_policy_id_counter rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 z1 _ _
  simp only [g0_tlg_tip403_registry_get_policy_id_counter, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 0, w, w)
  refine (H.get _ _ _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [z1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  generalize S.get (0, 0, 0) = C at hW ⊢
  repeat sx_step
  -- put(18, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, z1, hW] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- get(w + 1056, 18, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW2, hF⟩
  g0_norm hW2
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF
  rw [t4_z hG, z1, Ledger.Store.get_set, if_pos rfl] at hW2
  replace hG := t4_ag hG hF (by decide)
  clear hF hW
  repeat sx_step
  -- lr_set(w + 1088, 2)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW3, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF
  rw [hw] at hW3 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW3 : W m5 (M.wb + 1088) = 2 := by simpa using hW3
  replace hW2 := (t4_Wf hF (by decide)).trans hW2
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
  rw [hW2, hW3]
  by_cases h1 : C < 2
  case neg =>
    simp only [t4_cmp_eq_zero, h1, ite_false]
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1088, 2); put(18, w, w, w + 1088)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m6, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m6 (M.wb + 1088) = 2 := by simpa using hW4
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, z1, hW4] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false]); exact ⟨rfl, hR⟩⟩

theorem policy_exists_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_policy_exists args arrs S =
      if args 0 < 2 then (.ok, S.set (18, 0, 0) 1)
      else if args 0 < S.get (0, 0, 0) then (.ok, S.set (18, 0, 0) 1) else (.ok, S.set (18, 0, 0) 0) := by
  rw [t4_runOp]; simp only [op_policy_exists]
  by_cases h1 : args 0 < 2 <;> by_cases h2 : args 0 < S.get (0, 0, 0) <;> t4_run

set_option maxHeartbeats 1000000 in
theorem policy_exists_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_policy_exists" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_policy_exists (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [policy_exists_run, argv, Nat.mul_zero, Nat.add_zero]
  refine t4_entry M H F.policy_exists rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 z1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  simp only [g0_tlg_tip403_registry_policy_exists, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_set(w + 1056, 2); lr_cmp(a, w + 1056) == 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m2, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR1 hF (by decide)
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
  rw [t4_arg0 hG hj1, a01, hW]
  by_cases h1 : W σ.mem a.toNat < 2
  case pos =>
    simp only [t4_cmp_eq_zero, h1, ite_true]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m3 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, z1, hW] at hR
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h1, ite_false]
  repeat sx_step
  -- get(w + 1056, 0, w, w); lr_cmp(a, w + 1056) == 0
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_z hG, z1] at hW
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
  by_cases h2 : W σ.mem a.toNat < S.get (0, 0, 0)
  case pos =>
    simp only [t4_cmp_eq_zero, h2, ite_true]
    repeat sx_step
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
    replace hW : W m4 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, z1, hW] at hR
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h2, ite_false]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, z1] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false]); exact ⟨rfl, hR⟩⟩

theorem token_policy_id_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_token_policy_id args arrs S =
      if S.get (27, 0, 0) = 0 ∧ S.get (15, args 0, 0) = 1 then (.ok, S.set (18, 0, 0) (S.get (14, args 0, 0)))
      else (.ok, S.set (18, 0, 0) (S.get (16, args 0, 0))) := by
  rw [t4_runOp]; simp only [op_token_policy_id]
  by_cases h1 : S.get (27, 0, 0) = 0 <;> by_cases h2 : S.get (15, args 0, 0) = 1 <;> t4_run

set_option maxHeartbeats 2000000 in
theorem token_policy_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_token_policy_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_token_policy_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [token_policy_id_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.token_policy_id rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_token_policy_id, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 27, w, w); lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [hz1] at hW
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
  by_cases h1 : S.get (27, 0, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    repeat sx_step
    -- get(w + 1056, 16, a, w); put(18, w, w, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  repeat sx_step
  -- get(w + 1088, 15, a, w); lr_bool; lr_set(w + 1120, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hB, hF⟩
  g0_norm hB
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hB hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hB
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  have hb := H.bools _ _ hR 15 (W σ.mem a.toNat) 0 (Or.inr (Or.inr (Or.inl rfl)))
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m4, _, rfl, hB', hF⟩
  simp only [Post.bind_ok']
  g0_norm hB'
  g0_norm hF
  rw [hw] at hB' hF
  rw [hB] at hB'
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  clear hF hB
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
  replace hW1 : W m5 (M.wb + 1120) = 1 := by simpa using hW1
  replace hB' := (t4_Wf hF (by decide)).trans hB'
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
  rw [hB', hW1]
  by_cases h2 : S.get (15, W σ.mem a.toNat, 0) = 1
  case neg =>
    have h0 : S.get (15, W σ.mem a.toNat, 0) = 0 := by omega
    simp only [h0, ite_true, t4_cmp_eq_one, Nat.zero_ne_one, ite_false]
    repeat sx_step
    -- get(w + 1056, 16, a, w); put(18, w, w, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  have h0 : ¬ S.get (15, W σ.mem a.toNat, 0) = 0 := by omega
  simp only [h0, ite_false, t4_cmp_eq_one, ite_true]
  repeat sx_step
  -- get(w + 1056, 14, a, w); put(18, w, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩

theorem token_transfer_policy_id_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_token_transfer_policy_id args arrs S =
      if S.get (23, args 0, 0) = 1 then
        (if S.get (15, args 0, 0) = 1 then (.ok, (S.set (17, 0, 0) 1).set (18, 0, 0) (S.get (14, args 0, 0)))
        else (.ok, (S.set (17, 0, 0) 0).set (18, 0, 0) (S.get (16, args 0, 0))))
      else (.stop (.revert "InvalidToken"), S) := by
  rw [t4_runOp]; simp only [op_token_transfer_policy_id]
  by_cases h1 : S.get (23, args 0, 0) = 1 <;> by_cases h2 : S.get (15, args 0, 0) = 1 <;> t4_run

set_option maxHeartbeats 2000000 in
theorem token_transfer_policy_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_token_transfer_policy_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_token_transfer_policy_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [token_transfer_policy_id_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.token_transfer_policy_id rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_token_transfer_policy_id, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 23, a, w); lr_set(w + 1088, 1); lr_cmp == 1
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
  by_cases h1 : S.get (23, W σ.mem a.toNat, 0) = 1
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    repeat sx_step
    exact ⟨10, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  clear hW hW1
  repeat sx_step
  -- get(w + 1056, 15, a, w); lr_bool; lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hB, hF⟩
  g0_norm hB
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hB hF
  rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hB
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  have hb := H.bools _ _ hR 15 (W σ.mem a.toNat) 0 (Or.inr (Or.inr (Or.inl rfl)))
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hB', hF⟩
  simp only [Post.bind_ok']
  g0_norm hB'
  g0_norm hF
  rw [hw] at hB' hF
  rw [hB] at hB'
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  clear hF hB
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
  replace hB' := (t4_Wf hF (by decide)).trans hB'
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
  rw [hB', hW1]
  by_cases h2 : S.get (15, W σ.mem a.toNat, 0) = 1
  case neg =>
    have h0 : S.get (15, W σ.mem a.toNat, 0) = 0 := by omega
    simp only [h0, ite_true, t4_cmp_eq_one, Nat.zero_ne_one, ite_false]
    repeat sx_step
    -- put(17, w, w, w)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro _
      g0_norm_goal
      rw [hw, t4_z hG, hz1]
      exact Nat.zero_le 1
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- get(w + 1056, 16, a, w); put(18, w, w, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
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
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  have h0 : ¬ S.get (15, W σ.mem a.toNat, 0) = 0 := by omega
  simp only [h0, ite_false, t4_cmp_eq_one, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1); put(17, w, w, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m7, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m7 (M.wb + 1056) = 1 := by simpa using hW2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW2]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m7b, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW2] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- get(w + 1056, 14, a, w); put(18, w, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩

theorem migrate_transfer_policy_id_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_migrate_transfer_policy_id args arrs S =
      if S.get (23, args 1, 0) = 1 ∧ S.get (15, args 1, 0) = 0 then
        (.ok, ((S.set (14, args 1, 0) (S.get (16, args 1, 0))).set (15, args 1, 0) 1).set (16, args 1, 0) 0)
      else (.ok, S) := by
  rw [t4_runOp]; simp only [op_migrate_transfer_policy_id]
  by_cases h1 : S.get (23, args 1, 0) = 1 <;> by_cases h2 : S.get (15, args 1, 0) = 0 <;> t4_run

set_option maxHeartbeats 2000000 in
theorem migrate_transfer_policy_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_migrate_transfer_policy_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_migrate_transfer_policy_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [migrate_transfer_policy_id_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.migrate_transfer_policy_id rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_migrate_transfer_policy_id, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 23, a + 32, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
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
  by_cases h1 : S.get (23, W σ.mem (a.toNat + 32), 0) = 1
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  clear hW hW1
  repeat sx_step
  -- get(w + 1120, 15, a + 32, w); lr_bool; lr_cmp(w + 1120, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hB, hF⟩
  g0_norm hB
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hB hF
  rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hB
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hB', hF⟩
  simp only [Post.bind_ok']
  g0_norm hB'
  g0_norm hF
  rw [hw] at hB' hF
  rw [hB] at hB'
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  clear hF hB
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hB', t4_z hG, hz1]
  by_cases h2 : S.get (15, W σ.mem (a.toNat + 32), 0) = 0
  case neg =>
    simp only [h2, ite_false, t4_cmp_eq_one, Nat.one_ne_zero]
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [h2, ite_true, t4_cmp_eq_one]
  repeat sx_step
  -- get(w + 1056, 16, a + 32, w); put(14, a + 32, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1056, 1); put(15, a + 32, w, w + 1056); put(16, a + 32, w, w)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m8, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m8 (M.wb + 1056) = 1 := by simpa using hW2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW2]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1, hW2] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩

theorem t4_cmp_ne_two (x y : Nat) : cmpCode x y ≠ 2#64 ↔ x ≤ y := by
  rw [ne_eq, t4_cmp_eq_two]; omega

theorem t4_cmp_ne_zero (x y : Nat) : cmpCode x y ≠ 0#64 ↔ y ≤ x := by
  rw [ne_eq, t4_cmp_eq_zero]; omega

theorem t4_cmp_ne_one (x y : Nat) : cmpCode x y ≠ 1#64 ↔ x ≠ y := by
  rw [ne_eq, t4_cmp_eq_one]

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem t4_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
    (h1 : Wp E (.stmts pre) σ (fun fl s => (fl = .ok .normal ∧ I s) ∨ (fl ≠ .ok .normal ∧ Q fl s)))
    (h2 : ∀ s, I s → Wp E (.stmts rest) s Q) : Wp E (.stmts (pre ++ rest)) σ Q := by
  induction pre generalizing σ with
  | nil =>
    rw [wp_nil] at h1
    rcases h1 with ⟨-, h⟩ | ⟨h, -⟩
    · exact h2 _ h
    · exact absurd rfl h
  | cons st pre ih =>
    rw [List.cons_append, wp_seq]
    rw [wp_seq] at h1
    refine h1.mono fun o s ho => ?_
    rcases o with fl | x
    · cases fl with
      | normal => exact ih ho
      | _ =>
        simp only [Post.seq, Post.bind] at ho ⊢
        rcases ho with ⟨h, -⟩ | ⟨-, h⟩
        · exact absurd h (by simp)
        · exact h
    · simp only [Post.seq, Post.bind] at ho ⊢
      rcases ho with ⟨h, -⟩ | ⟨-, h⟩
      · exact absurd h (by simp)
      · exact h

/-- Close a join's fall-through with its invariant, or a return inside it. -/
syntax "t4_inv " term : tactic
macro_rules
  | `(tactic| t4_inv $t) => `(tactic| first
    | exact Or.inl ⟨rfl, $t⟩
    | exact Or.inl $t
    | exact $t)
syntax "t4_ret " term : tactic
macro_rules
  | `(tactic| t4_ret $t) => `(tactic| first
    | exact Or.inr ⟨by simp, $t⟩
    | exact $t)

/-- set_policy_admin's existence check fails: an all-zero record past the counter, from T2. -/
def spaFail (S : Ledger.Store) (A1 : Nat) : Prop :=
  S.get (25, 0, 0) = 0 ∧ S.get (1, A1, 0) = 0 ∧ S.get (2, A1, 0) = 0 ∧ S.get (0, 0, 0) ≤ A1 ∧ ¬ A1 < 2

instance (S : Ledger.Store) (A1 : Nat) : Decidable (spaFail S A1) := by unfold spaFail; infer_instance

theorem set_policy_admin_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_set_policy_admin args arrs S =
      if spaFail S (args 1) then (.stop (.revert "PolicyNotFound"), S)
      else if S.get (2, args 1, 0) = args 0 then (.ok, S.set (2, args 1, 0) (args 2))
      else (.stop (.revert "Unauthorized"), S) := by
  rw [t4_runOp]; simp only [op_set_policy_admin, spaFail]
  by_cases h1 : S.get (25, 0, 0) = 0 <;> by_cases h2 : S.get (1, args 1, 0) = 0 <;>
    by_cases h3 : S.get (2, args 1, 0) = 0 <;> by_cases h4 : S.get (0, 0, 0) ≤ args 1 <;>
    by_cases h5 : args 1 < 2 <;> t4_runs

set_option maxHeartbeats 2000000 in
theorem set_policy_admin_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_set_policy_admin" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_set_policy_admin (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [set_policy_admin_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.set_policy_admin rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_set_policy_admin, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ ¬ spaFail S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 25, w, w); lr_cmp(w + 1056, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [hz1] at hW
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
    by_cases h1 : S.get (25, 0, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h1, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h1, false_and, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h1, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1088, 1, a + 32, w); lr_cmp(w + 1088, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    by_cases h2 : S.get (1, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h2, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h2, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1120, 2, a + 32, w); lr_cmp(w + 1120, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
    by_cases h3 : S.get (2, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h3, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h3, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h3, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 0, w, w); lr_cmp(a + 32, w + 1056) != 0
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
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    by_cases h4 : S.get (0, 0, 0) ≤ W σ.mem (a.toNat + 32)
    case neg =>
      simp only [t4_cmp_ne_zero, h4, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h4, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_ne_zero, h4, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a + 32, w + 1056) == 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m6 (M.wb + 1056) = 2 := by simpa using hW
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
    by_cases h5 : W σ.mem (a.toNat + 32) < 2
    case pos =>
      simp only [t4_cmp_eq_zero, h5, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h5, not_true_eq_false, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    have hf : spaFail S (W σ.mem (a.toNat + 32)) := ⟨h1, h2, h3, h4, h5⟩
    t4_ret ⟨4, _, _, rfl, rfl, by rw [if_pos hf]; exact ⟨rfl, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hnf⟩
  simp only [bst]
  rw [if_neg hnf]
  repeat sx_step
  -- get(w + 1056, 2, a + 32, w); lr_cmp(w + 1056, a) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
  rw [hW, t4_arg0 hG hj1, a01]
  by_cases h6 : S.get (2, W σ.mem (a.toNat + 32), 0) = W σ.mem a.toNat
  case neg =>
    simp only [t4_cmp_eq_one, h6, ite_false]
    repeat sx_step
    exact ⟨6, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h6, ite_true]
  repeat sx_step
  -- put(2, a + 32, w, a + 64)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [t4_arg hG hj1 32 (by decide), a11, hw, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩

theorem receive_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_receive_policy args arrs S =
      if S.get (9, args 0, 0) ≤ 2 then
        if S.get (11, args 0, 0) ≤ 2 then
          if S.get (12, args 0, 0) = 1 then (.ok, S.set (19, 0, 0) (args 0))
          else if S.get (12, args 0, 0) = 2 then (.ok, S.set (19, 0, 0) (S.get (13, args 0, 0)))
          else (.ok, S.set (19, 0, 0) 0)
        else (.stop (.revert "InvalidReceivePolicyType"), S)
      else (.stop (.revert "InvalidReceivePolicyType"), S) := by
  rw [t4_runOp]; simp only [op_receive_policy]
  by_cases h1 : S.get (9, args 0, 0) ≤ 2 <;> by_cases h2 : S.get (11, args 0, 0) ≤ 2 <;>
    by_cases h3 : S.get (12, args 0, 0) = 1 <;> by_cases h4 : S.get (12, args 0, 0) = 2 <;> t4_run

set_option maxHeartbeats 2000000 in
theorem receive_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_receive_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_receive_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [receive_policy_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.receive_policy rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha _
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_receive_policy, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 9, a, w); lr_set(w + 1088, 2); lr_cmp != 2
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
  replace hW1 : W m3 (M.wb + 1088) = 2 := by simpa using hW1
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
  by_cases h1 : S.get (9, W σ.mem a.toNat, 0) ≤ 2
  case neg =>
    simp only [t4_cmp_ne_two, h1, ite_false]
    repeat sx_step
    exact ⟨9, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_two, h1, ite_true]
  clear hW hW1
  repeat sx_step
  -- get(w + 1056, 11, a, w); lr_set(w + 1088, 2); lr_cmp != 2
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
  by_cases h2 : S.get (11, W σ.mem a.toNat, 0) ≤ 2
  case neg =>
    simp only [t4_cmp_ne_two, h2, ite_false]
    repeat sx_step
    exact ⟨9, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_two, h2, ite_true]
  clear hW hW1
  repeat sx_step
  -- get(w + 1056, 12, a, w); lr_set(w + 1088, 1); lr_cmp == 1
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
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m7, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m7 (M.wb + 1088) = 1 := by simpa using hW1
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
  by_cases h3 : S.get (12, W σ.mem a.toNat, 0) = 1
  case pos =>
    simp only [t4_cmp_eq_one, h3, ite_true]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, t4_arg0 hG hj1, a01] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h3, ite_false]
  clear hW hW1
  repeat sx_step
  -- get(w + 1056, 12, a, w); lr_set(w + 1088, 2); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m9, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m9 (M.wb + 1088) = 2 := by simpa using hW1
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
  by_cases h4 : S.get (12, W σ.mem a.toNat, 0) = 2
  case pos =>
    simp only [t4_cmp_eq_one, h4, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW2, hF⟩
    g0_norm hW2
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW2 hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW2
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW2] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, h4, ite_false]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by (try simp only [*, ite_true, ite_false, true_and, and_true, false_and, and_false, and_self, not_false_eq_true, not_true_eq_false]); exact ⟨rfl, hR⟩⟩

/-- The existence check of set_policy_admin and modify_policy_*: an all-zero record past the
counter, from T2, is PolicyNotFound; otherwise the op goes on as X. -/
def exB (S : Ledger.Store) (A1 : Nat) (X : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 0 then
    if S.get (1, A1, 0) = 0 then
      if S.get (2, A1, 0) = 0 then
        if S.get (0, 0, 0) ≤ A1 then (if A1 < 2 then X else (.stop (.revert "PolicyNotFound"), S)) else X
      else X
    else X
  else X

theorem exB_ok {S : Ledger.Store} {A1 : Nat} (X : Ledger.Outcome × Ledger.Store) (h : ¬ spaFail S A1) : exB S A1 X = X := by
  unfold exB
  by_cases h1 : S.get (25, 0, 0) = 0
  · by_cases h2 : S.get (1, A1, 0) = 0
    · by_cases h3 : S.get (2, A1, 0) = 0
      · by_cases h4 : S.get (0, 0, 0) ≤ A1
        · have h5 : A1 < 2 := Decidable.byContradiction fun h5 => h ⟨h1, h2, h3, h4, h5⟩
          simp only [h1, h2, h3, h4, h5, ite_true]
        · simp only [h1, h2, h3, h4, ite_true, ite_false]
      · simp only [h1, h2, h3, ite_true, ite_false]
    · simp only [h1, h2, ite_true, ite_false]
  · simp only [h1, ite_false]

theorem exB_fail {S : Ledger.Store} {A1 : Nat} (X : Ledger.Outcome × Ledger.Store) (h : spaFail S A1) :
    exB S A1 X = (.stop (.revert "PolicyNotFound"), S) := by
  obtain ⟨h1, h2, h3, h4, h5⟩ := h
  simp only [exB, h1, h2, h3, h4, h5, ite_true, ite_false]

/-- modify_policy_whitelist (K = 0) and modify_policy_blacklist (K = 1), as the ledger runs them. -/
def mpRes (K : Nat) (S : Ledger.Store) (A0 A1 A2 A3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (21, A2, 0) = 0 then
    exB S A1
      (if S.get (2, A1, 0) = A0 then
        (if S.get (25, 0, 0) = 1 then
          (if S.get (1, A1, 0) ≤ 1 then
            (if S.get (1, A1, 0) = K then (if A3 = 0 then (.ok, S.set (3, A1, A2) 0) else (.ok, S.set (3, A1, A2) 1))
            else (.stop (.revert "IncompatiblePolicyType"), S))
          else (.stop (.revert "UnderOverflow"), S))
        else
          (if S.get (1, A1, 0) ≤ 2 then
            (if S.get (1, A1, 0) = K then (if A3 = 0 then (.ok, S.set (3, A1, A2) 0) else (.ok, S.set (3, A1, A2) 1))
            else (.stop (.revert "IncompatiblePolicyType"), S))
          else (.stop (.revert "InvalidPolicyType"), S)))
      else (.stop (.revert "Unauthorized"), S))
  else (.stop (.revert "VirtualAddressNotAllowed"), S)

theorem modify_policy_whitelist_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_modify_policy_whitelist args arrs S =
      mpRes 0 S (args 0) (args 1) (args 2) (args 3) := by
  rw [t4_runOp]; simp only [op_modify_policy_whitelist, mpRes, exB]
  t4_run

theorem modify_policy_blacklist_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_modify_policy_blacklist args arrs S =
      mpRes 1 S (args 0) (args 1) (args 2) (args 3) := by
  rw [t4_runOp]; simp only [op_modify_policy_blacklist, mpRes, exB]
  t4_run


/-- The admin is the sender (kept apart from simp in a join's invariant). -/
def adminIs (S : Ledger.Store) (A1 A0 : Nat) : Prop := S.get (2, A1, 0) = A0

/-- The policy type is in range for the fork. -/
def mwRange (S : Ledger.Store) (A1 : Nat) : Prop :=
  if S.get (25, 0, 0) = 1 then S.get (1, A1, 0) ≤ 1 else S.get (1, A1, 0) ≤ 2

theorem mwRange_ite {S : Ledger.Store} {A1 : Nat} (h : mwRange S A1) (X : Ledger.Outcome × Ledger.Store) :
    (if S.get (25, 0, 0) = 1 then
      (if S.get (1, A1, 0) ≤ 1 then X else (.stop (.revert "UnderOverflow"), S))
      else (if S.get (1, A1, 0) ≤ 2 then X else (.stop (.revert "InvalidPolicyType"), S))) = X := by
  unfold mwRange at h
  by_cases hp : S.get (25, 0, 0) = 1
  · rw [if_pos hp] at h ⊢; rw [if_pos h]
  · rw [if_neg hp] at h ⊢; rw [if_pos h]

set_option maxHeartbeats 2000000 in
theorem modify_policy_whitelist_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_modify_policy_whitelist" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_modify_policy_whitelist (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [modify_policy_whitelist_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.modify_policy_whitelist rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_modify_policy_whitelist, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 21, a + 64, w); lr_cmp(w + 1056, w) == 1: not virtual
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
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
  by_cases hv : S.get (21, W σ.mem (a.toNat + 64), 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, hv, ite_false]
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, by rw [mpRes, if_neg hv]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hv, ite_true]
  clear hW
  iterate 4 sx_step
  -- the existence check
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ ¬ spaFail S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 25, w, w); lr_cmp(w + 1056, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m2b, _, rfl, hR, hW, hF⟩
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
    rw [hW, t4_z hG, hz1]
    by_cases h1 : S.get (25, 0, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h1, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h1, false_and, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h1, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1088, 1, a + 32, w); lr_cmp(w + 1088, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    by_cases h2 : S.get (1, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h2, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h2, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1120, 2, a + 32, w); lr_cmp(w + 1120, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
    by_cases h3 : S.get (2, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h3, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h3, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h3, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 0, w, w); lr_cmp(a + 32, w + 1056) != 0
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
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    by_cases h4 : S.get (0, 0, 0) ≤ W σ.mem (a.toNat + 32)
    case neg =>
      simp only [t4_cmp_ne_zero, h4, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h4, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_ne_zero, h4, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a + 32, w + 1056) == 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m6 (M.wb + 1056) = 2 := by simpa using hW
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
    by_cases h5 : W σ.mem (a.toNat + 32) < 2
    case pos =>
      simp only [t4_cmp_eq_zero, h5, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h5, not_true_eq_false, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    have hf : spaFail S (W σ.mem (a.toNat + 32)) := ⟨h1, h2, h3, h4, h5⟩
    t4_ret ⟨4, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_fail _ hf]; exact ⟨rfl, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hnf⟩
  simp only [bst]
  -- the admin check and the type's range
  refine t4_join (pre := [_, _, _, _, _, _, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ adminIs S (W σ.mem (a.toNat + 32)) (W σ.mem a.toNat) ∧ mwRange S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 2, a + 32, w); lr_cmp(w + 1056, a) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    rw [hW, t4_arg0 hG hj1, a01]
    by_cases h6 : S.get (2, W σ.mem (a.toNat + 32), 0) = W σ.mem a.toNat
    case neg =>
      simp only [t4_cmp_eq_one, h6, ite_false]
      repeat sx_step
      t4_ret ⟨6, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_neg h6]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_one, h6, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 25, w, w); lr_set(w + 1088, 1); lr_cmp == 1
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
    replace hW1 : W m5 (M.wb + 1088) = 1 := by simpa using hW1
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
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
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
      rintro o τ ⟨rfl, m7, _, rfl, hW1, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW1
      g0_norm hF
      rw [hw] at hW1 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW1 : W m7 (M.wb + 1088) = 1 := by simpa using hW1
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
        t4_ret ⟨2, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6, if_pos hp, if_neg ht]; exact ⟨rfl, hR⟩⟩
      simp only [t4_cmp_ne_two, ht, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, h6, by unfold mwRange; rw [if_pos hp]; exact ht⟩
    simp only [t4_cmp_eq_one, hp, ite_false]
    clear hW hW1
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
    rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m7, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m7 (M.wb + 1088) = 2 := by simpa using hW1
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
    by_cases ht : S.get (1, W σ.mem (a.toNat + 32), 0) ≤ 2
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      t4_ret ⟨7, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6, if_neg hp, if_neg ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    repeat sx_step
    t4_inv ⟨_, _, _, rfl, hR, hG, h6, by unfold mwRange; rw [if_neg hp]; exact ht⟩
  rintro s ⟨m3, cr, cv, rfl, hR, hG, h6, hr⟩
  have h6' : S.get (2, W σ.mem (a.toNat + 32), 0) = W σ.mem a.toNat := h6
  simp only [bst]
  repeat sx_step
  -- get(w + 1056, 1, a + 32, w); the type is 0
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
  by_cases hk : S.get (1, W σ.mem (a.toNat + 32), 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, hk, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_neg hk]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hk, ite_true]
  repeat sx_step
  -- lr_cmp(a + 96, w) == 1: the flag is 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
  by_cases ha3 : W σ.mem (a.toNat + 96) = 0
  case pos =>
    simp only [t4_cmp_eq_one, ha3, ite_true]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro _
      g0_norm_goal
      rw [hw, t4_z hG, hz1]
      exact Nat.zero_le 1
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_pos hk]; simp only [ha3, ite_true, ite_false, eq_self_iff_true, ↓reduceIte]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, ha3, ite_false]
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
  replace hW2 : W m6 (M.wb + 1056) = 1 := by simpa using hW2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW2]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_arg hG hj1 64 (by decide), a21, hW2] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_pos hk]; simp only [ha3, ite_true, ite_false, eq_self_iff_true, ↓reduceIte]; exact ⟨rfl, hR⟩⟩

set_option maxHeartbeats 2000000 in
theorem modify_policy_blacklist_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_modify_policy_blacklist" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_modify_policy_blacklist (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [modify_policy_blacklist_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.modify_policy_blacklist rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_modify_policy_blacklist, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 21, a + 64, w); lr_cmp(w + 1056, w) == 1: not virtual
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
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
  by_cases hv : S.get (21, W σ.mem (a.toNat + 64), 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, hv, ite_false]
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, by rw [mpRes, if_neg hv]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hv, ite_true]
  clear hW
  iterate 4 sx_step
  -- the existence check
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ ¬ spaFail S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 25, w, w); lr_cmp(w + 1056, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m2b, _, rfl, hR, hW, hF⟩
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
    rw [hW, t4_z hG, hz1]
    by_cases h1 : S.get (25, 0, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h1, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h1, false_and, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h1, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1088, 1, a + 32, w); lr_cmp(w + 1088, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    by_cases h2 : S.get (1, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h2, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h2, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1120, 2, a + 32, w); lr_cmp(w + 1120, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
    by_cases h3 : S.get (2, W σ.mem (a.toNat + 32), 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h3, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h3, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h3, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 0, w, w); lr_cmp(a + 32, w + 1056) != 0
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
    rw [t4_arg hG hj1 32 (by decide), a11, hW]
    by_cases h4 : S.get (0, 0, 0) ≤ W σ.mem (a.toNat + 32)
    case neg =>
      simp only [t4_cmp_ne_zero, h4, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h4, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_ne_zero, h4, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a + 32, w + 1056) == 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m6, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m6 (M.wb + 1056) = 2 := by simpa using hW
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
    by_cases h5 : W σ.mem (a.toNat + 32) < 2
    case pos =>
      simp only [t4_cmp_eq_zero, h5, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [spaFail, h5, not_true_eq_false, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    have hf : spaFail S (W σ.mem (a.toNat + 32)) := ⟨h1, h2, h3, h4, h5⟩
    t4_ret ⟨4, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_fail _ hf]; exact ⟨rfl, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hnf⟩
  simp only [bst]
  -- the admin check and the type's range
  refine t4_join (pre := [_, _, _, _, _, _, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ adminIs S (W σ.mem (a.toNat + 32)) (W σ.mem a.toNat) ∧ mwRange S (W σ.mem (a.toNat + 32))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 2, a + 32, w); lr_cmp(w + 1056, a) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    rw [hW, t4_arg0 hG hj1, a01]
    by_cases h6 : S.get (2, W σ.mem (a.toNat + 32), 0) = W σ.mem a.toNat
    case neg =>
      simp only [t4_cmp_eq_one, h6, ite_false]
      repeat sx_step
      t4_ret ⟨6, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_neg h6]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_eq_one, h6, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 25, w, w); lr_set(w + 1088, 1); lr_cmp == 1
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
    replace hW1 : W m5 (M.wb + 1088) = 1 := by simpa using hW1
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
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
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
      rintro o τ ⟨rfl, m7, _, rfl, hW1, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW1
      g0_norm hF
      rw [hw] at hW1 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW1 : W m7 (M.wb + 1088) = 1 := by simpa using hW1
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
        t4_ret ⟨2, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6, if_pos hp, if_neg ht]; exact ⟨rfl, hR⟩⟩
      simp only [t4_cmp_ne_two, ht, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, h6, by unfold mwRange; rw [if_pos hp]; exact ht⟩
    simp only [t4_cmp_eq_one, hp, ite_false]
    clear hW hW1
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
    rw [t4_arg hG hj1 32 (by decide), a11, t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m7, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m7 (M.wb + 1088) = 2 := by simpa using hW1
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
    by_cases ht : S.get (1, W σ.mem (a.toNat + 32), 0) ≤ 2
    case neg =>
      simp only [t4_cmp_ne_two, ht, ite_false]
      repeat sx_step
      t4_ret ⟨7, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6, if_neg hp, if_neg ht]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, ht, ite_true]
    repeat sx_step
    t4_inv ⟨_, _, _, rfl, hR, hG, h6, by unfold mwRange; rw [if_neg hp]; exact ht⟩
  rintro s ⟨m3, cr, cv, rfl, hR, hG, h6, hr⟩
  have h6' : S.get (2, W σ.mem (a.toNat + 32), 0) = W σ.mem a.toNat := h6
  simp only [bst]
  repeat sx_step
  -- get(w + 1056, 1, a + 32, w); the type is 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m5, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m5 (M.wb + 1088) = 1 := by simpa using hW1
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
  by_cases hk : S.get (1, W σ.mem (a.toNat + 32), 0) = 1
  case neg =>
    simp only [t4_cmp_eq_one, hk, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_neg hk]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, hk, ite_true]
  repeat sx_step
  -- lr_cmp(a + 96, w) == 1: the flag is 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 96 (by decide), a31, t4_z hG, hz1]
  by_cases ha3 : W σ.mem (a.toNat + 96) = 0
  case pos =>
    simp only [t4_cmp_eq_one, ha3, ite_true]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro _
      g0_norm_goal
      rw [hw, t4_z hG, hz1]
      exact Nat.zero_le 1
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_arg hG hj1 64 (by decide), a21, t4_z hG, hz1] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_pos hk]; simp only [ha3, ite_true, ite_false, eq_self_iff_true, ↓reduceIte]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_one, ha3, ite_false]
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
  replace hW2 : W m6 (M.wb + 1056) = 1 := by simpa using hW2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW2]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 32 (by decide), a11, t4_arg hG hj1 64 (by decide), a21, hW2] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, by rw [mpRes, if_pos hv, exB_ok _ hnf, if_pos h6', mwRange_ite hr, if_pos hk]; simp only [ha3, ite_true, ite_false, eq_self_iff_true, ↓reduceIte]; exact ⟨rfl, hR⟩⟩

/-- compound_policy_data's first check: an all-zero record past the counter is PolicyNotFound. -/
def exC (S : Ledger.Store) (A0 : Nat) (X : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (1, A0, 0) = 0 then
    if S.get (2, A0, 0) = 0 then
      if S.get (0, 0, 0) ≤ A0 then (if A0 < 2 then X else (.stop (.revert "PolicyNotFound"), S)) else X
    else X
  else X

def cpdFail (S : Ledger.Store) (A0 : Nat) : Prop :=
  S.get (1, A0, 0) = 0 ∧ S.get (2, A0, 0) = 0 ∧ S.get (0, 0, 0) ≤ A0 ∧ ¬ A0 < 2

theorem exC_ok {S : Ledger.Store} {A0 : Nat} (X : Ledger.Outcome × Ledger.Store) (h : ¬ cpdFail S A0) : exC S A0 X = X := by
  unfold exC
  by_cases h2 : S.get (1, A0, 0) = 0
  · by_cases h3 : S.get (2, A0, 0) = 0
    · by_cases h4 : S.get (0, 0, 0) ≤ A0
      · have h5 : A0 < 2 := Decidable.byContradiction fun h5 => h ⟨h2, h3, h4, h5⟩
        simp only [h2, h3, h4, h5, ite_true]
      · simp only [h2, h3, h4, ite_true, ite_false]
    · simp only [h2, h3, ite_true, ite_false]
  · simp only [h2, ite_false]

theorem exC_fail {S : Ledger.Store} {A0 : Nat} (X : Ledger.Outcome × Ledger.Store) (h : cpdFail S A0) :
    exC S A0 X = (.stop (.revert "PolicyNotFound"), S) := by
  obtain ⟨h2, h3, h4, h5⟩ := h
  simp only [exC, h2, h3, h4, h5, ite_true, ite_false]

/-- compound_policy_data as the ledger runs it. -/
def cpdRes (S : Ledger.Store) (A0 : Nat) : Ledger.Outcome × Ledger.Store :=
  exC S A0
    (if S.get (1, A0, 0) = 2 then (.ok, S.set (18, 0, 0) (S.get (4, A0, 0)))
    else if 2 ≤ A0 then
      (if A0 < S.get (0, 0, 0) then
        (if S.get (1, A0, 0) = 2 then (.ok, S.set (18, 0, 0) (S.get (4, A0, 0)))
        else (.stop (.revert "IncompatiblePolicyType"), S))
      else (.stop (.revert "PolicyNotFound"), S))
    else
      (if S.get (1, A0, 0) = 2 then (.ok, S.set (18, 0, 0) (S.get (4, A0, 0)))
      else (.stop (.revert "IncompatiblePolicyType"), S)))

theorem compound_policy_data_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_compound_policy_data args arrs S = cpdRes S (args 0) := by
  rw [t4_runOp]; simp only [op_compound_policy_data, cpdRes, exC]
  t4_run

set_option maxHeartbeats 2000000 in
theorem compound_policy_data_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_compound_policy_data" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_compound_policy_data (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [compound_policy_data_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.compound_policy_data rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_compound_policy_data, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ ¬ cpdFail S (W σ.mem a.toNat)) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 1, a, w); lr_cmp(w + 1056, w) == 1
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
    by_cases h2 : S.get (1, W σ.mem a.toNat, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h2, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [cpdFail, h2, false_and, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h2, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1088, 2, a, w); lr_cmp(w + 1088, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
    by_cases h3 : S.get (2, W σ.mem a.toNat, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, h3, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [cpdFail, h3, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_one, h3, ite_true]
    clear hW
    repeat sx_step
    -- get(w + 1056, 0, w, w); lr_cmp(a, w + 1056) != 0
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
    rw [t4_arg0 hG hj1, a01, hW]
    by_cases h4 : S.get (0, 0, 0) ≤ W σ.mem a.toNat
    case neg =>
      simp only [t4_cmp_ne_zero, h4, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [cpdFail, h4, false_and, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_ne_zero, h4, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 2); lr_cmp(a, w + 1056) == 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m5 (M.wb + 1056) = 2 := by simpa using hW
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
    by_cases h5 : W σ.mem a.toNat < 2
    case pos =>
      simp only [t4_cmp_eq_zero, h5, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp only [cpdFail, h5, not_true_eq_false, and_false, not_false_eq_true]⟩
    simp only [t4_cmp_eq_zero, h5, ite_false]
    repeat sx_step
    have hf : cpdFail S (W σ.mem a.toNat) := ⟨h2, h3, h4, h5⟩
    t4_ret ⟨4, _, _, rfl, rfl, by rw [cpdRes, exC_fail _ hf]; exact ⟨rfl, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hnf⟩
  simp only [bst]
  repeat sx_step
  -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp != 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m4, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m4 (M.wb + 1088) = 2 := by simpa using hW1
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
  by_cases hT : S.get (1, W σ.mem a.toNat, 0) = 2
  case pos =>
    simp only [t4_cmp_ne_one, hT, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    -- get(w + 1056, 4, a, w); put(18, w, w, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW2, hF⟩
    g0_norm hW2
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW2 hF
    rw [t4_arg0 hG hj1, a01, t4_z hG, hz1] at hW2
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW2] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [cpdRes, exC_ok _ hnf, if_pos hT]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_one, hT, ne_eq, not_false_eq_true, ite_true]
  clear hW hW1
  repeat sx_step
  -- lr_set(w + 1056, 2); lr_cmp(a, w + 1056) != 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW : W m5 (M.wb + 1056) = 2 := by simpa using hW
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
  by_cases h6 : 2 ≤ W σ.mem a.toNat
  case neg =>
    simp only [t4_cmp_ne_zero, h6, ite_false]
    repeat sx_step
    -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp == 1: the type is compound (never here)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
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
    rintro o τ ⟨rfl, m9, _, rfl, hW1, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW1
    g0_norm hF
    rw [hw] at hW1 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW1 : W m9 (M.wb + 1088) = 2 := by simpa using hW1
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
    simp only [t4_cmp_eq_one, hT, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, by rw [cpdRes, exC_ok _ hnf, if_neg hT, if_neg h6, if_neg hT]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_zero, h6, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 0, w, w); lr_cmp(a, w + 1056) == 0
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
  rw [t4_arg0 hG hj1, a01, hW]
  by_cases h7 : W σ.mem a.toNat < S.get (0, 0, 0)
  case neg =>
    simp only [t4_cmp_eq_zero, h7, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, by rw [cpdRes, exC_ok _ hnf, if_neg hT, if_pos h6, if_neg h7]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, h7, ite_true]
  clear hW
  repeat sx_step
  -- get(w + 1056, 1, a, w); lr_set(w + 1088, 2); lr_cmp == 1: the type is compound (never here)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m9, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m9 (M.wb + 1088) = 2 := by simpa using hW1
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
  simp only [t4_cmp_eq_one, hT, ite_false]
  repeat sx_step
  exact ⟨1, _, _, rfl, rfl, by rw [cpdRes, exC_ok _ hnf, if_neg hT, if_pos h6, if_pos h7, if_neg hT]; exact ⟨rfl, hR⟩⟩

theorem t4_cst {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (j : Nat) (hj : 544 ≤ j ∧ j + 32 ≤ 1056) :
    W m (wb + j) = W m0 (wb + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- create_policy once the type check passed (as the ledger runs it). -/
def cpY (S : Ledger.Store) (A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (0, 0, 0) < 2 then
    (if A2 ≤ 1 then (.ok, (((((S.set (20, 0, 0) 2).set (18, 0, 0) A2).set (1, 2, 0) A2).set (2, 2, 0) A1).set (0, 0, 0) 3))
    else (.ok, (((((S.set (20, 0, 0) 2).set (18, 0, 0) 255).set (1, 2, 0) 255).set (2, 2, 0) A1).set (0, 0, 0) 3)))
  else if S.get (0, 0, 0) < 18446744073709551615 then
    (if S.get (0, 0, 0) + 1 < 2 ^ 256 then
      (if A2 ≤ 1 then
        (.ok, (((((S.set (20, 0, 0) (S.get (0, 0, 0))).set (18, 0, 0) A2).set (1, S.get (0, 0, 0), 0) A2).set
          (2, S.get (0, 0, 0), 0) A1).set (0, 0, 0) (S.get (0, 0, 0) + 1)))
      else
        (.ok, (((((S.set (20, 0, 0) (S.get (0, 0, 0))).set (18, 0, 0) 255).set (1, S.get (0, 0, 0), 0) 255).set
          (2, S.get (0, 0, 0), 0) A1).set (0, 0, 0) (S.get (0, 0, 0) + 1))))
    else (.stop .overflow, S))
  else (.stop (.revert "UnderOverflow"), S)

/-- create_policy as the ledger runs it. -/
def cpRes (S : Ledger.Store) (A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 0 then (if A2 ≤ 1 then cpY S A1 A2 else (.stop (.revert "IncompatiblePolicyType"), S))
  else cpY S A1 A2

theorem create_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_create_policy args arrs S = cpRes S (args 1) (args 2) := by
  rw [t4_runOp]; simp only [op_create_policy, cpRes, cpY]
  by_cases h : S.get (0, 0, 0) + 1 < 2 ^ 256 <;> t4_run

/-- From T2 the requested type is simple. -/
def cpPre (S : Ledger.Store) (A2 : Nat) : Prop := S.get (25, 0, 0) = 0 → A2 ≤ 1

theorem cpRes_pre {S : Ledger.Store} {A1 A2 : Nat} (h : cpPre S A2) : cpRes S A1 A2 = cpY S A1 A2 := by
  unfold cpRes
  by_cases hp : S.get (25, 0, 0) = 0
  · rw [if_pos hp, if_pos (h hp)]
  · rw [if_neg hp]

set_option maxHeartbeats 2000000 in
theorem create_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_create_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_create_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [create_policy_run, argv, Nat.mul_zero, Nat.add_zero, Nat.mul_one, Nat.reduceMul]
  refine t4_entry M H F.create_policy rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a01 : W m1 a.toNat = W σ.mem a.toNat := by simpa using ha 0 (by decide)
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  have a31 : W m1 (a.toNat + 96) = W σ.mem (a.toNat + 96) := ha 96 (by decide)
  simp only [g0_tlg_tip403_registry_create_policy, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have k576 : W m1 (M.wb + 576) = 2 := by
    have := hC 1 (by decide)
    simpa [cval, cw, Nat.add_assoc] using this
  -- the type check from T2
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ cpPre S (W σ.mem (a.toNat + 64))) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 25, w, w); lr_cmp(w + 1056, w) == 1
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
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases hp : S.get (25, 0, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, hp, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, fun h => absurd h hp⟩
    simp only [t4_cmp_eq_one, hp, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 1); lr_cmp(a + 64, w + 1056) != 2
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m3 (M.wb + 1056) = 1 := by simpa using hW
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
    by_cases hr : W σ.mem (a.toNat + 64) ≤ 1
    case pos =>
      simp only [t4_cmp_ne_two, hr, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, fun _ => hr⟩
    simp only [t4_cmp_ne_two, hr, ite_false]
    repeat sx_step
    t4_ret ⟨1, _, _, rfl, rfl, by rw [cpRes, if_pos hp, if_neg hr]; exact ⟨rfl, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR, hG, hpre⟩
  simp only [bst]
  repeat sx_step
  -- get(w + 1056, 0, w, w); lr_set(w + 1088, 2); lr_cmp == 0
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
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
  rintro o τ ⟨rfl, m4, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m4 (M.wb + 1088) = 2 := by simpa using hW1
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
    -- lr_set(w + 1088, 2); put(20, w, w, w + 1088)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m5, _, rfl, hW2, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW2
    g0_norm hF
    rw [hw] at hW2 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW2 : W m5 (M.wb + 1088) = 2 := by simpa using hW2
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW2] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- lr_set(w + 1088, 1); lr_cmp(a + 64, w + 1088) != 2
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m7, _, rfl, hW3, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW3
    g0_norm hF
    rw [hw] at hW3 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW3 : W m7 (M.wb + 1088) = 1 := by simpa using hW3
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
    rw [t4_arg hG hj1 64 (by decide), a21, hW3]
    by_cases hr : W σ.mem (a.toNat + 64) ≤ 1
    case pos =>
      simp only [t4_cmp_ne_two, hr, ite_true]
      repeat sx_step
      -- put(18, w, w, a + 64); put(1, w + 576, w, a + 64)
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      -- put(2, w + 576, w, a + 32); lr_set(w + 1088, 3); put(0, w, w, w + 1088)
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW4
      g0_norm hF
      rw [hw] at hW4 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW4 : W m13 (M.wb + 1088) = 3 := by simpa using hW4
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, hW4] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, by rw [cpRes_pre hpre, cpY, if_pos hc, if_pos hr]; exact ⟨rfl, hR⟩⟩
    simp only [t4_cmp_ne_two, hr, ite_false]
    repeat sx_step
    -- lr_set(w + 1088, 255); put(18, w, w, w + 1088); lr_set(w + 1088, 255); put(1, w + 576, w, w + 1088)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m8, _, rfl, hW5, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW5
    g0_norm hF
    rw [hw] at hW5 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW5 : W m8 (M.wb + 1088) = 255 := by simpa using hW5
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW5] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m10, _, rfl, hW6, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW6
    g0_norm hF
    rw [hw] at hW6 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW6 : W m10 (M.wb + 1088) = 255 := by simpa using hW6
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, hW6] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- put(2, w + 576, w, a + 32); lr_set(w + 1088, 3); put(0, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF
    rw [hw] at hW4 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW4 : W m13 (M.wb + 1088) = 3 := by simpa using hW4
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW4] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [cpRes_pre hpre, cpY, if_pos hc, if_neg hr]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, hc, ite_false]
  clear hW1
  repeat sx_step
  -- lr_set(w + 1088, U64_MAX); lr_cmp(w + 1056, w + 1088) == 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m5 (M.wb + 1088) = 18446744073709551615 := by simpa using hW2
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
    exact ⟨2, _, _, rfl, rfl, by rw [cpRes_pre hpre, cpY, if_neg hc, if_neg hu]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_eq_zero, hu, ite_true]
  clear hW2
  repeat sx_step
  -- put(20, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1088, 1); lr_cmp(a + 64, w + 1088) != 2
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m7, _, rfl, hW3, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF
  rw [hw] at hW3 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW3 : W m7 (M.wb + 1088) = 1 := by simpa using hW3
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
  rw [t4_arg hG hj1 64 (by decide), a21, hW3]
  by_cases hr : W σ.mem (a.toNat + 64) ≤ 1
  case pos =>
    simp only [t4_cmp_ne_two, hr, ite_true]
    repeat sx_step
    -- put(18, w, w, a + 64); put(1, w + 1056, w, a + 64)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- put(2, w + 1056, w, a + 32); lr_set(w + 1088, 1); lr_add(w + 1120, w + 1056, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF
    rw [hw] at hW4 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW4 : W m13 (M.wb + 1088) = 1 := by simpa using hW4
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
    exact ⟨0, _, _, rfl, rfl, by rw [cpRes_pre hpre, cpY, if_neg hc, if_pos hu, if_pos (by omega), if_pos hr]; exact ⟨rfl, hR⟩⟩
  simp only [t4_cmp_ne_two, hr, ite_false]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m8, _, rfl, hW5, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF
  rw [hw] at hW5 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW5 : W m8 (M.wb + 1088) = 255 := by simpa using hW5
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW5] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m10, _, rfl, hW6, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF
  rw [hw] at hW6 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW6 : W m10 (M.wb + 1088) = 255 := by simpa using hW6
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, hW6] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- put(2, w + 1056, w, a + 32); lr_set(w + 1088, 1); lr_add(w + 1120, w + 1056, w + 1088)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m13 (M.wb + 1088) = 1 := by simpa using hW4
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
  exact ⟨0, _, _, rfl, rfl, by rw [cpRes_pre hpre, cpY, if_neg hc, if_pos hu, if_pos (by omega), if_neg hr]; exact ⟨rfl, hR⟩⟩

end Gen0.T403
