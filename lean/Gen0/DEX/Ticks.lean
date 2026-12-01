/-
  gen0's stablecoin_dex_node ops tick_to_price and price_to_tick refine their ledger ops.

  The ledger side of each op is a closed form (tk_*_run), proved apart from the code by evaluating
  the op statement by statement (tk_run), so the code proofs only rewrite it one check at a time.
  Where the code's branches join, tk_join carries an invariant over the join.
-/
import Gen0.DEX.Base

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec)

/-- A fact kept out of omega's sight. -/
def tk_Opaque (p : Prop) : Prop := p

theorem tk_cmpCode_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem tk_u128_49 : Ledger.Specs.stablecoin_dex_node.u128 49 = false := by
  rw [u128_stablecoin_dex_node]; decide

theorem tk_if_pos {c : Prop} [Decidable c] {α : Sort _} {x y : α} (h : c) : (if c then x else y) = x := by
  simp only [h, ite_true]

theorem tk_if_neg {c : Prop} [Decidable c] {α : Sort _} {x y : α} (h : ¬ c) : (if c then x else y) = y := by
  simp only [h, ite_false]

/-! Closing an op: its outcome against the ledger's. -/

theorem tk_rev {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    (n : String) {ret : Word} {m : Mem} (h : r = (.stop (.revert n), S)) (he : errCode n = some ret)
    (hR : H.Rel m S) : Matches H S r ret m := by
  subst h
  exact ⟨he, hR⟩

theorem tk_fault {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    {m : Mem} (h : r.1 = .stop .overflow) : Matches H S r Gen0.LR_FAULT m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  rfl

theorem tk_ok {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    {m : Mem} {S' : Ledger.Store} (h : r = (.ok, S')) (hR : H.Rel m S') : Matches H S r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem tk_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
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

/-! The ledger's statements as rewrite steps that never leave execB applied to a context. -/

def tk_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem tk_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : tk_res S (.ok c) = (.ok, c.store) := rfl
theorem tk_res_err (S : Ledger.Store) (e : Ledger.Stop) : tk_res S (.error e) = (.stop e, S) := rfl

theorem tk_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      tk_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [tk_res, Except.bind]

theorem tk_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem tk_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem tk_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem tk_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem tk_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem tk_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem tk_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem tk_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem tk_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

/-- The ledger's run, evaluated statement by statement. -/
syntax "tk_run" : tactic
macro_rules
  | `(tactic| tk_run) => `(tactic| simp [tk_runOp, tk_res_ok, tk_res_err, op_tick_to_price, op_price_to_tick,
      ↓tk_step, ↓tk_stop, tk_err, tk_req, tk_letL, tk_asg, tk_ite, tk_bind_ok', tk_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, tk_u128_49, Ledger.W256, *])

/-- The same, with 2^256 kept as Ledger.W256. -/
syntax "tk_run'" : tactic
macro_rules
  | `(tactic| tk_run') => `(tactic| simp [tk_runOp, tk_res_ok, tk_res_err, op_tick_to_price, op_price_to_tick,
      ↓tk_step, ↓tk_stop, tk_err, tk_req, tk_letL, tk_asg, tk_ite, tk_bind_ok', tk_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, tk_u128_49, *])

/-! Word bookkeeping. -/

theorem tk_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1216) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem tk_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem tk_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1216) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem tk_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1216) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem tk_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem tk_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem tk_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem tk_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem tk_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- An op body's state with c = cv, memory m and carry cr (a join's state). -/
def tk_st (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-! tick_to_price -/

/-- From T2, the tick passes its spacing check. -/
def tk_ttp_ok (T : Nat) : Prop := if 32768 ≤ T then T - 32766 = (T - 32766) / 10 * 10 else T = T / 10 * 10

instance (T : Nat) : Decidable (tk_ttp_ok T) := by unfold tk_ttp_ok; infer_instance

/-- The ledger's tick_to_price past its spacing check. -/
def tk_ttp_tail (S : Ledger.Store) (T : Nat) : Ledger.Outcome × Ledger.Store :=
  if 32768 ≤ T then
    (if T + 34464 < Ledger.W256 then
      (.ok, S.set (49, 0, 0) (T + 34464)) else (.stop .overflow, S))
  else (.ok, S.set (49, 0, 0) (T + 100000))

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 200000 in
/-- The ledger's tick_to_price. -/
theorem tk_ttp_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (T : Nat)
    (hx0 : args 0 = T) (hT : T < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_tick_to_price args arrs S =
      if S.get (55, 0, 0) = 0 ∧ ¬ tk_ttp_ok T then (.stop (.revert "InvalidTick"), S) else tk_ttp_tail S T := by
  have hW : Ledger.W256 = 2 ^ 256 := rfl
  have hm1 : (T - 32766) / 10 * 10 < Ledger.W256 := by rw [hW] at hT ⊢; omega
  have hm2 : T / 10 * 10 < Ledger.W256 := by rw [hW] at hT ⊢; omega
  clear hW
  by_cases hge : 32768 ≤ T
  · have hs : 32766 ≤ T := by omega
    by_cases hd : T - 32766 = (T - 32766) / 10 * 10
    · have hd' := iff_true_intro hd
      clear hd
      by_cases ho : T + 34464 < Ledger.W256
      · by_cases h55 : S.get (55, 0, 0) = 0
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
      · by_cases h55 : S.get (55, 0, 0) = 0
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
    · have hd' := iff_false_intro hd
      clear hd
      by_cases ho : T + 34464 < Ledger.W256
      · by_cases h55 : S.get (55, 0, 0) = 0
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
      · by_cases h55 : S.get (55, 0, 0) = 0
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
        · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_true]; tk_run'
  · have ho : T + 100000 < Ledger.W256 := by
      have hW : Ledger.W256 = 2 ^ 256 := rfl
      rw [hW] at hT ⊢; omega
    by_cases hd : T = T / 10 * 10
    · have hd' := iff_true_intro hd
      clear hd
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_false]; tk_run'
      · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_false]; tk_run'
    · have hd' := iff_false_intro hd
      clear hd
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_false]; tk_run'
      · simp only [tk_ttp_ok, tk_ttp_tail, hge, hd', ho, h55, ite_false]; tk_run'


/-- Close a return inside a join's first part. -/
syntax "tk_ret " term : tactic
macro_rules
  | `(tactic| tk_ret $t) => `(tactic| first
    | exact $t
    | exact Or.inr ⟨by simp, $t⟩)

/-- Close a join's fall-through with its invariant. -/
syntax "tk_inv " term : tactic
macro_rules
  | `(tactic| tk_inv $t) => `(tactic| first
    | exact Or.inl $t
    | exact Or.inl ⟨rfl, $t⟩)

set_option maxHeartbeats 4000000 in
theorem tick_to_price_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_tick_to_price" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_tick_to_price (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = T
  have hTlt : T < 2 ^ 256 := hA0 ▸ W_lt _ _
  have hx0 : argv σ.mem a.toNat 0 = T := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hrun := tk_ttp_run (argv σ.mem a.toNat) arrs S T hx0 hTlt
  apply sx_call F.tick_to_price rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_tick_to_price]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = T := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  clear hX1 hC1 hF1 hA0 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 55, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [z1] at hW
  replace hG := tk_ag hG hF (by decide)
  have v1056 : W m2 (M.wb + 1056) = S.get (55, 0, 0) := hW
  clear hF hW
  -- the spacing check, joined
  refine tk_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = tk_st σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ tk_Opaque (¬ (S.get (55, 0, 0) = 0 ∧ ¬ tk_ttp_ok T))) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, tk_z hG, z1]
    by_cases h55 : S.get (55, 0, 0) = 0
    case neg =>
      simp only [tk_cmpCode_eq_one, h55, ite_false]
      repeat sx_step
      tk_inv ⟨_, _, _, rfl, hR, hG, by simp [tk_Opaque, h55]⟩
    simp only [tk_cmpCode_eq_one, h55, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 32768)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    replace v1056 : W m3 (M.wb + 1056) = 32768 := by simpa using hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, tk_arg0 hG hj1, a01]
    by_cases hge : 32768 ≤ T
    · simp only [cmpCode_ne_zero, hge, ite_true]
      repeat sx_step
      -- lr_set(w + 1056, 32766)
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := tk_rel H hR hF (by decide)
      replace hG := tk_agf hG hF (by decide)
      replace v1056 : W m4 (M.wb + 1056) = 32766 := by simpa using hW
      clear hF hW
      repeat sx_step
      -- lr_sub(w + 1088, a, w + 1056): no borrow
      refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      rw [v1056, tk_arg0 hG hj1, a01] at hW
      try rw [hw]
      rw [v1056, tk_arg0 hG hj1, a01]
      rw [sub_mod_of_le hTlt (by omega)] at hW
      simp only [show ¬ T < 32766 by omega, decide_false]
      replace hR := tk_rel H hR hF (by decide)
      replace hG := tk_agf hG hF (by decide)
      have v1088 : W m5 (M.wb + 1088) = T - 32766 := hW
      clear hF hW
      repeat sx_step
      -- lr_copy(w + 32, w + 1088)
      refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, m6, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := tk_rel H hR hF (by decide)
      replace hG := tk_agf hG hF (by decide)
      have v32 : W m6 (M.wb + 32) = T - 32766 := hW.trans v1088
      clear hF hW v1088
      repeat sx_step
      -- lr_divc(w + 1056, w + 32, 10)
      refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · decide
      · dx_side
      rintro o τ ⟨rfl, m7, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [v32] at hW
      replace hG := tk_ag hG hF (by decide)
      replace v32 : W m7 (M.wb + 32) = T - 32766 := (tk_Wo hF (by decide) (by decide)).trans v32
      replace v1056 : W m7 (M.wb + 1056) = (T - 32766) / 10 := hW
      clear hF hW
      repeat sx_step
      -- lr_mulc(w + 1088, w + 1056, 10): fits
      refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨m8, _, rfl, hR, hF, hM⟩
      g0_norm hM
      g0_norm hF
      rw [hw] at hF hM
      rw [v1056] at hM
      rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
      case inr => exfalso; simp only [Nat.reducePow] at hov hTlt; omega
      simp only [Post.bind_ok']
      rw [tk_if_neg (by decide)]
      replace hG := tk_ag hG hF (by decide)
      replace v32 : W m8 (M.wb + 32) = T - 32766 := (tk_Wo hF (by decide) (by decide)).trans v32
      have v1088 : W m8 (M.wb + 1088) = (T - 32766) / 10 * 10 := hW
      clear hF hW
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [v32, v1088]
      by_cases hd : T - 32766 = (T - 32766) / 10 * 10
      case neg =>
        simp only [tk_cmpCode_eq_one, hd, ite_false]
        repeat sx_step
        tk_ret ⟨6, _, _, rfl, rfl, tk_rev "InvalidTick" (by rw [hrun, tk_if_pos ⟨h55, by simp only [tk_ttp_ok, tk_if_pos hge]; exact hd⟩]) rfl hR⟩
      simp only [tk_cmpCode_eq_one, iff_true_intro hd, ite_true]
      repeat sx_step
      tk_inv ⟨_, _, _, rfl, hR, hG, by unfold tk_Opaque; rw [tk_ttp_ok, tk_if_pos hge]; first | exact fun h => h hd | exact fun h => h.2 hd⟩
    · simp only [cmpCode_ne_zero, hge, ite_false]
      repeat sx_step
      -- lr_divc(w + 1056, a, 10)
      refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · decide
      · dx_side
      rintro o τ ⟨rfl, m7, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [tk_arg0 hG hj1, a01] at hW
      replace hG := tk_ag hG hF (by decide)
      replace v1056 : W m7 (M.wb + 1056) = T / 10 := hW
      clear hF hW
      repeat sx_step
      -- lr_mulc(w + 1088, w + 1056, 10): fits
      refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨m8, _, rfl, hR, hF, hM⟩
      g0_norm hM
      g0_norm hF
      rw [hw] at hF hM
      rw [v1056] at hM
      rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
      case inr => exfalso; simp only [Nat.reducePow] at hov hTlt; omega
      simp only [Post.bind_ok']
      rw [tk_if_neg (by decide)]
      replace hG := tk_ag hG hF (by decide)
      have v1088 : W m8 (M.wb + 1088) = T / 10 * 10 := hW
      clear hF hW
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [tk_arg0 hG hj1, a01, v1088]
      by_cases hd : T = T / 10 * 10
      case neg =>
        simp only [tk_cmpCode_eq_one, hd, ite_false]
        repeat sx_step
        tk_ret ⟨6, _, _, rfl, rfl, tk_rev "InvalidTick" (by rw [hrun, tk_if_pos ⟨h55, by simp only [tk_ttp_ok, tk_if_neg hge]; exact hd⟩]) rfl hR⟩
      simp only [tk_cmpCode_eq_one, iff_true_intro hd, ite_true]
      repeat sx_step
      tk_inv ⟨_, _, _, rfl, hR, hG, by unfold tk_Opaque; rw [tk_ttp_ok, tk_if_neg hge]; first | exact fun h => h hd | exact fun h => h.2 hd⟩
  rintro s ⟨m9, _, _, rfl, hR, hG, hok⟩
  simp only [tk_st]
  rw [tk_if_neg hok] at hrun
  clear hok v1056
  repeat sx_step
  -- lr_set(w + 1056, 32768)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1056 : W m10 (M.wb + 1056) = 32768 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, tk_arg0 hG hj1, a01]
  by_cases hge : 32768 ≤ T
  · simp only [cmpCode_ne_zero, hge, ite_true]
    have hsplit := Nat.lt_or_ge (T + 34464) Ledger.W256
    repeat sx_step
    -- lr_set(w + 1056, 34464)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    replace v1056 : W m11 (M.wb + 1056) = 34464 := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_add(w + 1088, a, w + 1056)
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m12, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    rw [v1056, tk_arg0 hG hj1, a01] at hW
    try rw [hw]
    rw [v1056, tk_arg0 hG hj1, a01]
    generalize hb : decide (2 ^ 256 ≤ T + 34464) = b
    generalize hWv : (T + 34464) % 2 ^ 256 = Wv at hW
    rcases hsplit with ho | ho
    case inr =>
      replace ho : ¬ T + 34464 < Ledger.W256 := Nat.not_lt.mpr ho
      have ho' : ¬ T + 34464 < 2 ^ 256 := ho
      rw [← hb]
      simp only [show 2 ^ 256 ≤ T + 34464 by omega, decide_true]
      repeat sx_step
      refine ⟨Gen0.LR_FAULT, _, _, rfl, rfl, ?_⟩
      exact tk_fault (by rw [hrun]; simp only [tk_ttp_tail, tk_if_pos hge, tk_if_neg ho])
    have ho' : T + 34464 < 2 ^ 256 := ho
    rw [← hb]
    simp only [show ¬ 2 ^ 256 ≤ T + 34464 by omega, decide_false]
    rw [← hWv, Nat.mod_eq_of_lt ho'] at hW
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    clear hF
    repeat sx_step
    -- put(49, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, tk_z hG, z1, hW] at hR
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact tk_ok (by rw [hrun]; simp only [tk_ttp_tail, tk_if_pos hge, tk_if_pos ho]) hR
  · simp only [cmpCode_ne_zero, hge, ite_false]
    repeat sx_step
    -- lr_set(w + 1056, 100000)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    replace v1056 : W m11 (M.wb + 1056) = 100000 := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_add(w + 1088, a, w + 1056): no carry
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m12, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    rw [v1056, tk_arg0 hG hj1, a01] at hW
    try rw [hw]
    rw [v1056, tk_arg0 hG hj1, a01]
    have ho : T + 100000 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
    simp only [show ¬ 2 ^ 256 ≤ T + 100000 by omega, decide_false]
    rw [Nat.mod_eq_of_lt ho] at hW
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    clear hF
    repeat sx_step
    -- put(49, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, tk_z hG, z1, hW] at hR
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact tk_ok (by rw [hrun]; simp only [tk_ttp_tail, tk_if_neg hge]) hR


/-! price_to_tick -/

/-- The ledger's price_to_tick past its checks. -/
def tk_ptt_tail (S : Ledger.Store) (P : Nat) : Ledger.Outcome × Ledger.Store :=
  if 100000 ≤ P then (.ok, S.set (49, 0, 0) (P - 100000))
  else (.ok, S.set (49, 0, 0)
    (P + 115792089237316195423570985008687907853269984665640564039457584007913129539936))

/-- op_price_to_tick with its two large constants as K1 and K2, so that evaluating it never multiplies
or adds by a large literal (the kernel would unfold that arithmetic). -/
def tk_ptt_op (K1 K2 : Nat) : Ledger.Op :=
  { name := "price_to_tick",
    params := [{ name := "price", ty := 2, role := 0 }],
    body := [Ledger.Stmt.letL 0 (Ledger.Expr.add (Ledger.Expr.arg 0) (Ledger.Expr.lit 31072)),
             Ledger.Stmt.letL 1
               (Ledger.Expr.sub (Ledger.Expr.loc 0)
                 (Ledger.Expr.mul (Ledger.Expr.div (Ledger.Expr.loc 0) (Ledger.Expr.lit 65536)) (Ledger.Expr.lit 65536))),
             Ledger.Stmt.letL 2
               (Ledger.Expr.add (Ledger.Expr.loc 1)
                 (Ledger.Expr.mul (Ledger.Expr.div (Ledger.Expr.loc 1) (Ledger.Expr.lit 32768)) (Ledger.Expr.lit K1))),
             Ledger.Stmt.require [{ op := Ledger.Cmp.ge, l := Ledger.Expr.arg 0, r := Ledger.Expr.lit 98000 }]
               "TickOutOfBounds",
             Ledger.Stmt.require [{ op := Ledger.Cmp.le, l := Ledger.Expr.arg 0, r := Ledger.Expr.lit 102000 }]
               "TickOutOfBounds",
             Ledger.Stmt.ite
               [{ op := Ledger.Cmp.eq, l := Ledger.Expr.cell 55 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0),
                  r := Ledger.Expr.lit 0 }]
               [Ledger.Stmt.require
                  [{ op := Ledger.Cmp.eq, l := Ledger.Expr.arg 0,
                     r := Ledger.Expr.mul (Ledger.Expr.div (Ledger.Expr.arg 0) (Ledger.Expr.lit 10)) (Ledger.Expr.lit 10) }]
                  "InvalidTick"]
               [],
             Ledger.Stmt.ite [{ op := Ledger.Cmp.ge, l := Ledger.Expr.arg 0, r := Ledger.Expr.lit 100000 }]
               [Ledger.Stmt.assign 49 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0) (Ledger.AOp.set)
                  (Ledger.Expr.sub (Ledger.Expr.arg 0) (Ledger.Expr.lit 100000))]
               [Ledger.Stmt.assign 49 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0) (Ledger.AOp.set)
                  (Ledger.Expr.add (Ledger.Expr.arg 0) (Ledger.Expr.lit K2))]] }

theorem tk_ptt_op_eq : op_price_to_tick = tk_ptt_op 115792089237316195423570985008687907853269984665640564039457584007913129574400 115792089237316195423570985008687907853269984665640564039457584007913129539936 := rfl

/-- tk_run' for tk_ptt_op. -/
syntax "tk_runK" : tactic
macro_rules
  | `(tactic| tk_runK) => `(tactic| simp [tk_runOp, tk_res_ok, tk_res_err, tk_ptt_op, ↓tk_step, ↓tk_stop, tk_err,
      tk_req, tk_letL, tk_asg, tk_ite, tk_bind_ok', tk_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, tk_u128_49, *])

/-- The ledger's price_to_tick past its checks. -/
def tk_ptt_tail' (K2 : Nat) (S : Ledger.Store) (P : Nat) : Ledger.Outcome × Ledger.Store :=
  if 100000 ≤ P then (.ok, S.set (49, 0, 0) (P - 100000)) else (.ok, S.set (49, 0, 0) (P + K2))

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 200000 in
theorem tk_ptt_run' (K1 K2 : Nat) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (P : Nat)
    (hx0 : args 0 = P) (hP : P < Ledger.W256) (hK1 : ∀ x, x < 2 → x * K1 < Ledger.W256 ∧ x + 32768 * x * 0 < 1 + 1)
    (hK1' : ∀ y, y < 65536 → y + y / 32768 * K1 < Ledger.W256) (hK2 : P < 100000 → P + K2 < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node (tk_ptt_op K1 K2) args arrs S =
      if P + 31072 < Ledger.W256 then
        (if 98000 ≤ P ∧ P ≤ 102000 then
          (if S.get (55, 0, 0) = 0 ∧ ¬ P = P / 10 * 10 then (.stop (.revert "InvalidTick"), S)
           else tk_ptt_tail' K2 S P)
         else (.stop (.revert "TickOutOfBounds"), S))
      else (.stop .overflow, S) := by
  by_cases ho : P + 31072 < Ledger.W256
  case neg =>
    simp only [ho, ite_false]
    clear hK1 hK1' hK2
    tk_runK
  have hW : Ledger.W256 = 2 ^ 256 := rfl
  obtain ⟨L1, hL1⟩ : ∃ L1, P + 31072 - (P + 31072) / 65536 * 65536 = L1 := ⟨_, rfl⟩
  have hL1lt : L1 < 65536 := by omega
  have hm1 : (P + 31072) / 65536 * 65536 < Ledger.W256 := by rw [hW] at ho ⊢; omega
  have hs1 : (P + 31072) / 65536 * 65536 ≤ P + 31072 := by omega
  have hm2 : L1 / 32768 * K1 < Ledger.W256 := (hK1 _ (by omega)).1
  have ha2 : L1 + L1 / 32768 * K1 < Ledger.W256 := hK1' _ hL1lt
  have hm3 : P / 10 * 10 < Ledger.W256 := by rw [hW] at hP ⊢; omega
  clear hW hK1 hK1'
  by_cases h1 : 98000 ≤ P
  case neg =>
    simp only [ho, h1, false_and, ite_true, ite_false]
    clear hK2
    tk_runK
  by_cases h2 : P ≤ 102000
  case neg =>
    simp only [ho, h1, h2, and_false, true_and, ite_true, ite_false]
    clear hK2
    tk_runK
  by_cases hd : P = P / 10 * 10
  · have hd' := iff_true_intro hd
    clear hd
    by_cases h3 : 100000 ≤ P
    · clear hK2
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_true_eq_false, and_false,
          ite_true, ite_false]
        tk_runK
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_true_eq_false, and_false,
          false_and, ite_true, ite_false]
        tk_runK
    · have hn := hK2 (by omega)
      clear hK2
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_true_eq_false, and_false,
          ite_true, ite_false]
        tk_runK
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_true_eq_false, and_false,
          false_and, ite_true, ite_false]
        tk_runK
  · have hd' := iff_false_intro hd
    clear hd
    by_cases h3 : 100000 ≤ P
    · clear hK2
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_false_eq_true,
          ite_true, ite_false]
        tk_runK
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_false_eq_true, false_and,
          ite_true, ite_false]
        tk_runK
    · have hn := hK2 (by omega)
      clear hK2
      by_cases h55 : S.get (55, 0, 0) = 0
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_false_eq_true,
          ite_true, ite_false]
        tk_runK
      · simp only [tk_ptt_tail', ho, h1, h2, h3, hd', h55, and_true, true_and, not_false_eq_true, false_and,
          ite_true, ite_false]
        tk_runK

/-- The ledger's price_to_tick. -/
theorem tk_ptt_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (P : Nat)
    (hx0 : args 0 = P) (hP : P < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_price_to_tick args arrs S =
      if P + 31072 < Ledger.W256 then
        (if 98000 ≤ P ∧ P ≤ 102000 then
          (if S.get (55, 0, 0) = 0 ∧ ¬ P = P / 10 * 10 then (.stop (.revert "InvalidTick"), S)
           else tk_ptt_tail S P)
         else (.stop (.revert "TickOutOfBounds"), S))
      else (.stop .overflow, S) := by
  have hW : Ledger.W256 = 2 ^ 256 := rfl
  rw [tk_ptt_op_eq]
  exact tk_ptt_run' _ _ args arrs S P hx0 hP (fun x hx => ⟨by rw [hW]; omega, by omega⟩) (fun y hy => by rw [hW]; omega)
    (fun h => by rw [hW] at hP ⊢; omega)


theorem tk_rv_toNat {E : Env} (M : Mod E) : (BitVec.ofNat 64 M.rvI.addr).toNat = M.rvI.addr := by
  have := M.dataR
  simp only [BitVec.toNat_ofNat, InData] at *
  exact Nat.mod_eq_of_lt (by omega)

set_option maxHeartbeats 8000000 in
theorem price_to_tick_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_price_to_tick" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_price_to_tick (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hrvN := tk_rv_toNat M
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = P
  have hPlt : P < 2 ^ 256 := hA0 ▸ W_lt _ _
  have hx0 : argv σ.mem a.toNat 0 = P := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hrun := tk_ptt_run (argv σ.mem a.toNat) arrs S P hx0 hPlt
  generalize Ledger.runOp Ledger.Specs.stablecoin_dex_node op_price_to_tick (argv σ.mem a.toNat) arrs S = R at hrun ⊢
  have hsplit := Nat.lt_or_ge (P + 31072) Ledger.W256
  apply sx_call F.price_to_tick rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_price_to_tick]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = P := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  clear hX1 hC1 hF1 hA0 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_set(w + 1056, 31072)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1056 : W m2 (M.wb + 1056) = 31072 := by simpa using hW
  clear hF hW
  repeat sx_step
  -- lr_add(w + 1088, a, w + 1056)
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  rw [v1056, tk_arg0 hG hj1, a01] at hW
  try rw [hw]
  rw [v1056, tk_arg0 hG hj1, a01]
  generalize hb : decide (2 ^ 256 ≤ P + 31072) = b
  generalize hWv : (P + 31072) % 2 ^ 256 = Wv at hW
  rcases hsplit with ho | ho
  case inr =>
    replace ho : ¬ P + 31072 < Ledger.W256 := Nat.not_lt.mpr ho
    have ho' : ¬ P + 31072 < 2 ^ 256 := ho
    rw [← hb]
    simp only [show 2 ^ 256 ≤ P + 31072 by omega, decide_true]
    repeat sx_step
    refine ⟨Gen0.LR_FAULT, _, _, rfl, rfl, ?_⟩
    exact tk_fault (by simp only [hrun, tk_if_neg ho])
  have ho' : P + 31072 < 2 ^ 256 := ho
  rw [← hb]
  simp only [show ¬ 2 ^ 256 ≤ P + 31072 by omega, decide_false]
  rw [← hWv, Nat.mod_eq_of_lt ho'] at hW
  rw [tk_if_pos ho] at hrun
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1088 : W m3 (M.wb + 1088) = P + 31072 := hW
  clear hF hW hb hWv
  repeat sx_step
  -- lr_copy(w + 32, w + 1088)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v32 : W m4 (M.wb + 32) = P + 31072 := hW.trans v1088
  clear hF hW v1088
  repeat sx_step
  -- lr_divc(w + 1056, w + 32, 65536)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m5, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v32] at hW
  replace hG := tk_ag hG hF (by decide)
  replace v32 : W m5 (M.wb + 32) = P + 31072 := (tk_Wo hF (by decide) (by decide)).trans v32
  replace v1056 : W m5 (M.wb + 1056) = (P + 31072) / 65536 := hW
  clear hF hW
  repeat sx_step
  -- lr_mulc(w + 1088, w + 1056, 65536): fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m6, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [v1056] at hM
  rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov ho'; omega
  simp only [Post.bind_ok']
  rw [tk_if_neg (by decide)]
  replace hG := tk_ag hG hF (by decide)
  replace v32 : W m6 (M.wb + 32) = P + 31072 := (tk_Wo hF (by decide) (by decide)).trans v32
  have v1088 : W m6 (M.wb + 1088) = (P + 31072) / 65536 * 65536 := hW
  clear hF hW v1056
  repeat sx_step
  -- lr_sub(w + 1120, w + 32, w + 1088): no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m7, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  rw [v32, v1088] at hW
  try rw [hw]
  rw [v32, v1088]
  have hs1 : (P + 31072) / 65536 * 65536 ≤ P + 31072 := Nat.div_mul_le_self _ _
  rw [sub_mod_of_le ho' hs1] at hW
  simp only [Nat.not_lt.mpr hs1, decide_false]
  generalize hL1 : P + 31072 - (P + 31072) / 65536 * 65536 = L1 at hW
  have hL1lt : L1 < 65536 := by omega
  clear hL1
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1120 : W m7 (M.wb + 1120) = L1 := hW
  clear hF hW v32 v1088
  repeat sx_step
  -- lr_copy(w + 64, w + 1120)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m8, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v64 : W m8 (M.wb + 64) = L1 := hW.trans v1120
  clear hF hW v1120
  repeat sx_step
  -- lr_divc(w + 1056, w + 64, 32768)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m9, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v64] at hW
  replace hG := tk_ag hG hF (by decide)
  replace v64 : W m9 (M.wb + 64) = L1 := (tk_Wo hF (by decide) (by decide)).trans v64
  have v1056 : W m9 (M.wb + 1056) = L1 / 32768 := hW
  clear hF hW
  repeat sx_step
  -- lr_set(w + 1088, NEG16)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  replace v64 : W m10 (M.wb + 64) = L1 := (tk_Wf hF (by decide)).trans v64
  replace v1056 : W m10 (M.wb + 1056) = L1 / 32768 := (tk_Wf hF (by decide)).trans v1056
  have v1088 : W m10 (M.wb + 1088) = 115792089237316195423570985008687907853269984665640564039457584007913129574400 := by simpa using hW
  clear hF hW
  repeat sx_step
  -- lr_mul(w + 1120, w + 1056, w + 1088): fits
  refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m11, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [v1056, v1088] at hM
  rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  rw [tk_if_neg (by decide)]
  replace hG := tk_ag hG hF (by decide)
  replace v64 : W m11 (M.wb + 64) = L1 := (tk_Wo hF (by decide) (by decide)).trans v64
  have v1120 : W m11 (M.wb + 1120) = L1 / 32768 * 115792089237316195423570985008687907853269984665640564039457584007913129574400 := hW
  clear hF hW v1056 v1088
  repeat sx_step
  -- lr_add(w + 1152, w + 64, w + 1120): no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m12, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hF
  g0_norm_goal
  rw [hw] at hF
  try rw [hw]
  rw [v64, v1120]
  simp only [show ¬ 2 ^ 256 ≤ L1 + L1 / 32768 * 115792089237316195423570985008687907853269984665640564039457584007913129574400 by omega, decide_false]
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  clear hF hW v64 v1120
  repeat sx_step
  -- lr_copy(w + 96, w + 1152)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hF
  rw [hw] at hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  -- lr_set(w + 1056, 98000)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m14, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1056 : W m14 (M.wb + 1056) = 98000 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, tk_arg0 hG hj1, a01]
  by_cases h1 : 98000 ≤ P
  case neg =>
    simp only [cmpCode_ne_zero, h1, ite_false]
    repeat sx_step
    try (simp only [pes, pe, M.globR]; sx_red)
    -- lr_copy(rv, w + 96)
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · rw [hrvN]; exact M.dataR
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    rw [hrvN] at hF
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    exact tk_rev "TickOutOfBounds" (by simp only [hrun, tk_if_neg (show ¬ (98000 ≤ P ∧ P ≤ 102000) from fun h => h1 h.1)]) rfl
      (H.rv M.rvI M.globR _ _ _ hR (fun x _ hx => hF x hx))
  simp only [cmpCode_ne_zero, h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 102000)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  replace v1056 : W m15 (M.wb + 1056) = 102000 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, tk_arg0 hG hj1, a01]
  by_cases h2 : P ≤ 102000
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false]
    repeat sx_step
    try (simp only [pes, pe, M.globR]; sx_red)
    -- lr_copy(rv, w + 96)
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · rw [hrvN]; exact M.dataR
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m16, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    rw [hrvN] at hF
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    exact tk_rev "TickOutOfBounds" (by simp only [hrun, tk_if_neg (show ¬ (98000 ≤ P ∧ P ≤ 102000) from fun h => h2 h.2)]) rfl
      (H.rv M.rvI M.globR _ _ _ hR (fun x _ hx => hF x hx))
  simp only [cmpCode_ne_two, h2, ite_true]
  rw [tk_if_pos ⟨h1, h2⟩] at hrun
  repeat sx_step
  -- get(w + 1056, 55, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [tk_z hG, z1] at hW
  replace hG := tk_ag hG hF (by decide)
  replace v1056 : W m16 (M.wb + 1056) = S.get (55, 0, 0) := hW
  clear hF hW
  -- the spacing check, joined
  refine tk_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = tk_st σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧
      tk_Opaque (¬ (S.get (55, 0, 0) = 0 ∧ ¬ P = P / 10 * 10))) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, tk_z hG, z1]
    by_cases h55 : S.get (55, 0, 0) = 0
    case neg =>
      simp only [tk_cmpCode_eq_one, h55, ite_false]
      repeat sx_step
      tk_inv ⟨_, _, _, rfl, hR, hG, by unfold tk_Opaque; simp [h55]⟩
    simp only [tk_cmpCode_eq_one, h55, ite_true]
    repeat sx_step
    -- lr_divc(w + 1056, a, 10)
    refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · decide
    · dx_side
    rintro o τ ⟨rfl, m17, _, rfl, hR, hF, hW⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    rw [tk_arg0 hG hj1, a01] at hW
    replace hG := tk_ag hG hF (by decide)
    replace v1056 : W m17 (M.wb + 1056) = P / 10 := hW
    clear hF hW
    repeat sx_step
    -- lr_mulc(w + 1088, w + 1056, 10): fits
    refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨m18, _, rfl, hR, hF, hM⟩
    g0_norm hM
    g0_norm hF
    rw [hw] at hF hM
    rw [v1056] at hM
    rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
    case inr => exfalso; simp only [Nat.reducePow] at hov hPlt; omega
    simp only [Post.bind_ok']
    rw [tk_if_neg (by decide)]
    replace hG := tk_ag hG hF (by decide)
    have v1088 : W m18 (M.wb + 1088) = P / 10 * 10 := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [tk_arg0 hG hj1, a01, v1088]
    by_cases hd : P = P / 10 * 10
    case neg =>
      simp only [tk_cmpCode_eq_one, hd, ite_false]
      repeat sx_step
      tk_ret ⟨6, _, _, rfl, rfl, tk_rev "InvalidTick" (by simp only [hrun, tk_if_pos (show S.get (55, 0, 0) = 0 ∧ ¬ P = P / 10 * 10 from ⟨h55, hd⟩)]) rfl hR⟩
    simp only [tk_cmpCode_eq_one, iff_true_intro hd, ite_true]
    repeat sx_step
    tk_inv ⟨_, _, _, rfl, hR, hG, by unfold tk_Opaque; simp [iff_true_intro hd]⟩
  rintro s ⟨m19, _, _, rfl, hR, hG, hok⟩
  simp only [tk_st]
  rw [tk_if_neg hok] at hrun
  clear hok v1056
  repeat sx_step
  -- lr_set(w + 1056, 100000)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m20, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := tk_rel H hR hF (by decide)
  replace hG := tk_agf hG hF (by decide)
  have v1056 : W m20 (M.wb + 1056) = 100000 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, tk_arg0 hG hj1, a01]
  by_cases h3 : 100000 ≤ P
  · simp only [cmpCode_ne_zero, h3, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 100000)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m21, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    replace v1056 : W m21 (M.wb + 1056) = 100000 := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_sub(w + 1088, a, w + 1056): no borrow
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    rw [v1056, tk_arg0 hG hj1, a01] at hW
    try rw [hw]
    rw [v1056, tk_arg0 hG hj1, a01]
    rw [sub_mod_of_le hPlt h3] at hW
    simp only [Nat.not_lt.mpr h3, decide_false]
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    clear hF
    repeat sx_step
    -- put(49, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, tk_z hG, z1, hW] at hR
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact tk_ok (by simp only [hrun, tk_ptt_tail, tk_if_pos h3]) hR
  · simp only [cmpCode_ne_zero, h3, ite_false]
    repeat sx_step
    -- lr_set(w + 1056, NEG_SCALE)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m21, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    replace v1056 : W m21 (M.wb + 1056) = 115792089237316195423570985008687907853269984665640564039457584007913129539936 := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_add(w + 1088, a, w + 1056): no carry
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    rw [v1056, tk_arg0 hG hj1, a01] at hW
    try rw [hw]
    rw [v1056, tk_arg0 hG hj1, a01]
    have hn : P + 115792089237316195423570985008687907853269984665640564039457584007913129539936 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
    simp only [show ¬ 2 ^ 256 ≤ P + 115792089237316195423570985008687907853269984665640564039457584007913129539936 by omega, decide_false]
    rw [Nat.mod_eq_of_lt hn] at hW
    replace hR := tk_rel H hR hF (by decide)
    replace hG := tk_agf hG hF (by decide)
    clear hF
    repeat sx_step
    -- put(49, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, tk_z hG, z1, hW] at hR
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact tk_ok (by simp only [hrun, tk_ptt_tail, tk_if_neg h3]) hR

end Gen0.DEX
