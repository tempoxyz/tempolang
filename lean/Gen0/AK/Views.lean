/-
  gen0's account_keychain setters of the transient words (set_transaction_key, set_tx_origin) and
  the view get_transaction_key refine their ledger ops; the helpers the other view files share
  (comparisons, joins, word bookkeeping, the ledger evaluated statement by statement).
-/
import Gen0.AK.Base

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-- put's bool-cell precondition for a cell that is not a bool. -/
syntax "ak_nb" : tactic
macro_rules
  | `(tactic| ak_nb) => `(tactic| (intro hb; simp [BoolSt] at hb))

theorem set_transaction_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_set_transaction_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_set_transaction_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.set_transaction_key rfl (by omega)
  simp only [g0_tlg_account_keychain_set_transaction_key]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have ar1 : ∀ j, j + 32 ≤ 256 → W m1 (a.toNat + j) = W σ.mem (a.toNat + j) := fun j hj =>
    W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have ar0 : W m1 a.toNat = W σ.mem a.toNat := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR1 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z1, ar0] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_set_transaction_key]
  ak_close

theorem set_tx_origin_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_set_tx_origin" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_set_tx_origin (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.set_tx_origin rfl (by omega)
  simp only [g0_tlg_account_keychain_set_tx_origin]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have ar1 : ∀ j, j + 32 ≤ 256 → W m1 (a.toNat + j) = W σ.mem (a.toNat + j) := fun j hj =>
    W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have ar0 : W m1 a.toNat = W σ.mem a.toNat := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR1 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z1, ar0] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_set_tx_origin]
  ak_close

theorem get_transaction_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_get_transaction_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_get_transaction_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.get_transaction_key rfl (by omega)
  simp only [g0_tlg_account_keychain_get_transaction_key]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have ar1 : ∀ j, j + 32 ≤ 256 → W m1 (a.toNat + j) = W σ.mem (a.toNat + j) := fun j hj =>
    W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  have ar0 : W m1 a.toNat = W σ.mem a.toNat := W_congr fun x h1 h2 => hX1 x (by omega) (by omega)
  repeat sx_step
  -- get(w + 1056, transaction_key, w, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by ak_ag), z1]
  repeat sx_step
  -- put(out_addr, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_transaction_key]
  ak_close


/-! Helpers for the branching views: comparisons, joins, word bookkeeping and the ledger's run. -/

theorem av_cmp1 (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem av_cmp0 (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem av_cmp2 (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem av_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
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

/-- A join after one statement. -/
theorem av_cut {E : Env} {st : Stmt} {rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
    (h1 : Wp E (.stmts [st]) σ (fun fl s => (fl = .ok .normal ∧ I s) ∨ (fl ≠ .ok .normal ∧ Q fl s)))
    (h2 : ∀ s, I s → Wp E (.stmts rest) s Q) : Wp E (.stmts (st :: rest)) σ Q :=
  av_join (pre := [st]) I h1 h2

theorem av_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1344) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem av_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem av_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1344) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem av_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem av_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem av_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem av_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem av_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem av_lm {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (c : Nat) (hc : c < 3) :
    W m (wb + 544 + 32 * c) = W m0 (wb + 544 + 32 * c) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- runOp's last step, kept out of simp's match reduction. -/
def av_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem av_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : av_res S (.ok c) = (.ok, c.store) := rfl
theorem av_res_err (S : Ledger.Store) (e : Ledger.Stop) : av_res S (.error e) = (.stop e, S) := rfl

theorem av_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      av_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [av_res, Except.bind]

theorem av_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem av_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem av_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem av_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem av_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem av_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem av_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem av_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem av_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

/-- The ledger's run of op o, evaluated statement by statement. -/
macro "av_run " o:ident : tactic => `(tactic| simp [av_runOp, av_res_ok, av_res_err, $o:ident, ↓av_step, ↓av_stop,
      av_err, av_req, av_letL, av_asg, av_ite, av_bind_ok', av_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, Ledger.Store.get_set, *])

/-- The arguments' words. -/
theorem av_argv (m : Mem) (a i : Nat) : Gen0.argv m a i = W m (a + 32 * i) := rfl


/-- An op body's state with c = cv, memory m and carry cr (a join's state). -/
def av_st (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-- Close a join's fall-through with its invariant. -/
syntax "av_inv " term : tactic
macro_rules
  | `(tactic| av_inv $t) => `(tactic| first
    | exact Or.inl $t
    | exact Or.inl ⟨rfl, $t⟩)


theorem av_if_pos {c : Prop} [Decidable c] (h : c) {α : Sort _} (t e : α) : (if c then t else e) = t := by
  simp [h]
theorem av_if_neg {c : Prop} [Decidable c] (h : ¬ c) {α : Sort _} (t e : α) : (if c then t else e) = e := by
  simp [h]

theorem av_eq1 {x y : Nat} (h : x = y) : cmpCode x y = 1#64 := (av_cmp1 x y).2 h
theorem av_eq1' {x y : Nat} (h : ¬ x = y) : ¬ cmpCode x y = 1#64 := fun e => h ((av_cmp1 x y).1 e)
theorem av_ne1 {x y : Nat} (h : ¬ x = y) : cmpCode x y ≠ 1#64 := av_eq1' h
theorem av_ne1' {x y : Nat} (h : x = y) : ¬ cmpCode x y ≠ 1#64 := fun e => e (av_eq1 h)
theorem av_eq0 {x y : Nat} (h : x < y) : cmpCode x y = 0#64 := (av_cmp0 x y).2 h
theorem av_eq0' {x y : Nat} (h : ¬ x < y) : ¬ cmpCode x y = 0#64 := fun e => h ((av_cmp0 x y).1 e)
theorem av_ne2 {x y : Nat} (h : ¬ y < x) : cmpCode x y ≠ 2#64 := fun e => h ((av_cmp2 x y).1 e)
theorem av_ne2' {x y : Nat} (h : y < x) : ¬ cmpCode x y ≠ 2#64 := fun e => e ((av_cmp2 x y).2 h)


/-- Name the postcondition, so nested scopes don't copy it. -/
theorem av_gen {E : Env} {c : Code Flow} {σ : State} {Q : Post Flow} (h : ∀ Q', Q' = Q → Wp E c σ Q') : Wp E c σ Q :=
  h Q rfl

end Gen0.AK
